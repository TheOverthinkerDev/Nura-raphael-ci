#!/bin/sh
# Post-process a freshly built Nura image before it is compressed and published.
#
#   sudo scripts/fix-image.sh <xiaomi-raphael.img>
#
# pmbootstrap builds the image from the prebuilt apks in packages/, so anything
# those packages get wrong has to be corrected here until the packages
# themselves are rebuilt.  Every step is idempotent, and each one is controlled
# by an environment variable so the workflow can expose it as an input:
#
#   TOUCH_FIRMWARE      disable (default) | keep
#       The goodix_gtx8 driver writes goodix_gt9886_fw_f11.bin into the touch
#       controller whenever the controller reports a different version, and
#       there is no way to read the old firmware back first.  That is fine on
#       the panel the file was taken from and dangerous on a replacement
#       panel, so by default the file is renamed and the driver skips the
#       update ("fw update failed ... [ignore]").  The config file stays: the
#       driver has no built-in register map without it.  Package sets built
#       from definitions that split the file into firmware-xiaomi-raphael-touch
#       do not install it in the first place, and this step has nothing to do.
#
#   WIFI_REGDOM         two-letter country code, empty (default) = leave as is
#       device-xiaomi-raphael hard-codes ieee80211_regdom=CN.  A file of the
#       same name in /etc/modprobe.d masks the packaged one.
#
#   SSH_PASSWORD_LOGIN  usb (default) | all
#       The image ships with a well-known default password and sshd listening
#       on every interface.  "usb" keeps password logins for the USB network
#       (172.16.42.0/24), which is the recovery path when the screen does not
#       work, and requires a key everywhere else.
#
#   SSH_PUBLIC_KEY      one public key line, empty (default) = none
#       Installed as ~/.ssh/authorized_keys of LOGIN_USER.
#
#   SUDO_NOPASSWD       off (default) | on
#       "on" lets LOGIN_USER run anything as root without being asked for a
#       password, through /etc/sudoers.d/90-nura-nopasswd.  That is a
#       development convenience: every process of that user, and everybody who
#       can log in as that user, is then root.  "off" removes the file again.
#
#   SCREEN_MIRROR       off (default) | on
#       "on" makes the session's screen viewable and controllable from a
#       computer, for phones whose own screen is hard to use.  wayvnc serves
#       the Wayland session (5900 plain VNC, 5901 WebSocket) and busybox httpd
#       serves the noVNC page (6080), as systemd user services that start
#       with the graphical session.  All three listen on 127.0.0.1 only, and
#       sshd is told to allow local forwards to exactly those ports from the
#       USB network, so the only way in is an authenticated SSH tunnel:
#           ssh -N -L 6080:127.0.0.1:6080 -L 5901:127.0.0.1:5901 user@172.16.42.1
#           http://localhost:6080/vnc.html?host=localhost&port=5901&autoconnect=1
#       wayvnc itself asks for no password, so every local process can reach
#       the screen.  Needs the wayvnc, novnc and busybox-extras packages in
#       the image; the workflow adds them.  "off" removes the files again.
#
#   LOGIN_USER          account that receives SSH_PUBLIC_KEY and SUDO_NOPASSWD
#                       (default: user)
#   SECTOR_SIZE         logical sector size of the image (default: 4096)
#
# Two fixes are unconditional:
#
#   - /etc/resolv.conf.  pmbootstrap copies the build host's file into the
#     rootfs, so the image carries the CI runner's search domain.  Where
#     systemd-resolved is installed it is replaced by the usual symlink to the
#     stub resolver.
#
#   - e2fsck -f after the edits.  Mounting the filesystem makes its "last
#     mount" newer than its "last checked", and the initramfs' resize2fs then
#     refuses to grow it on first boot ("Please run 'e2fsck -f' first"), which
#     leaves a 2.5 GiB root on a 50 GiB partition.
set -eu

img="${1:?usage: fix-image.sh <image>}"
: "${TOUCH_FIRMWARE:=disable}"
: "${WIFI_REGDOM:=}"
: "${SSH_PASSWORD_LOGIN:=usb}"
: "${SSH_PUBLIC_KEY:=}"
: "${SUDO_NOPASSWD:=off}"
: "${SCREEN_MIRROR:=off}"
: "${LOGIN_USER:=user}"
: "${SECTOR_SIZE:=4096}"

die() { echo "fix-image: $*" >&2; exit 1; }

[ "$(id -u)" -eq 0 ] || die "must run as root"
[ -f "$img" ] || die "no such image: $img"
case "$TOUCH_FIRMWARE" in disable|keep) ;; *) die "TOUCH_FIRMWARE must be disable or keep" ;; esac
case "$SSH_PASSWORD_LOGIN" in usb|all) ;; *) die "SSH_PASSWORD_LOGIN must be usb or all" ;; esac
case "$WIFI_REGDOM" in
	""|[A-Z][A-Z]) ;;
	*) die "WIFI_REGDOM must be two capital letters, got '$WIFI_REGDOM'" ;;
esac
if [ -n "$SSH_PUBLIC_KEY" ]; then
	[ "$(printf '%s\n' "$SSH_PUBLIC_KEY" | wc -l)" -eq 1 ] \
		|| die "SSH_PUBLIC_KEY must be a single line"
	case "$SSH_PUBLIC_KEY" in
		ssh-ed25519\ *|ssh-rsa\ *|ecdsa-sha2-*\ *|sk-ssh-ed25519@openssh.com\ *|sk-ecdsa-sha2-*\ *) ;;
		*) die "SSH_PUBLIC_KEY does not look like a public key" ;;
	esac
fi
case "$LOGIN_USER" in *[!a-z0-9_-]*|"") die "bad LOGIN_USER" ;; esac
case "$SUDO_NOPASSWD" in off|on) ;; *) die "SUDO_NOPASSWD must be off or on" ;; esac
case "$SCREEN_MIRROR" in off|on) ;; *) die "SCREEN_MIRROR must be off or on" ;; esac

# pmbootstrap detaches its loop device when the install finishes; editing the
# image underneath a live one would corrupt it.
[ -z "$(losetup -j "$img")" ] || die "$img is still attached to a loop device"

mnt="$(mktemp -d)"
loop=""
mounted=0
initramfs_list=""
cleanup() {
	[ "$mounted" -eq 0 ] || umount "$mnt" 2>/dev/null || true
	[ -z "$loop" ] || losetup -d "$loop" 2>/dev/null || true
	rmdir "$mnt" 2>/dev/null || true
	rm -f "${initramfs_list:-}"
}
trap cleanup EXIT

loop="$(losetup -f --show -P -b "$SECTOR_SIZE" "$img")"
# The partition nodes appear asynchronously.
udevadm settle 2>/dev/null || sleep 1

root=""
boot=""
for part in "$loop"p*; do
	[ -b "$part" ] || continue
	case "$(blkid -o value -s LABEL "$part" 2>/dev/null || true)" in
		pmOS_root) root="$part" ;;
		pmOS_boot) boot="$part" ;;
	esac
done
[ -n "$root" ] || die "no pmOS_root partition in $img"
[ -n "$boot" ] || die "no pmOS_boot partition in $img"

# List what the initramfs carries.  Renaming the touch firmware in the rootfs
# only helps while the driver and its firmware are loaded from there.
initramfs_list="$(mktemp)"
mount -o ro "$boot" "$mnt"
mounted=1
for f in "$mnt"/initramfs*; do
	[ -f "$f" ] || continue
	{ zcat "$f" 2>/dev/null || zstdcat "$f" 2>/dev/null || xzcat "$f" 2>/dev/null; } \
		| cpio -t 2>/dev/null >> "$initramfs_list" || true
done
umount "$mnt"
mounted=0
[ -s "$initramfs_list" ] || die "could not read the initramfs on pmOS_boot"

mount "$root" "$mnt"
mounted=1

echo "== touch firmware ($TOUCH_FIRMWARE)"
fw="usr/lib/firmware/goodix_gt9886_fw_f11.bin"
if [ "$TOUCH_FIRMWARE" = disable ]; then
	if [ -f "$mnt/$fw" ]; then
		mv "$mnt/$fw" "$mnt/$fw.disabled"
		echo "renamed $fw -> $(basename "$fw").disabled"
	elif [ -f "$mnt/$fw.disabled" ]; then
		echo "already disabled"
	else
		# firmware-xiaomi-raphael 1-r1 and later keep the file in the
		# -touch subpackage, which nothing installs by default.
		echo "not in the image (the firmware package does not ship it)"
	fi
	# The driver is a module loaded from the rootfs.  If it, or the
	# firmware, ever moves into the initramfs this rename stops being
	# enough, and the build should say so rather than ship the image.
	if grep -q -E "goodix_gt9886_fw|goodix_gtx8" "$initramfs_list"; then
		die "the initramfs carries the touch driver or its firmware"
	fi
	echo "initramfs: $(wc -l < "$initramfs_list") files, no touch driver or firmware"
elif [ -f "$mnt/$fw" ]; then
	echo "left in place"
else
	echo "not in the image; add firmware-xiaomi-raphael-touch to extra_packages to get it"
fi

echo "== resolv.conf"
if [ -L "$mnt/etc/resolv.conf" ]; then
	echo "already a symlink -> $(readlink "$mnt/etc/resolv.conf")"
elif [ -x "$mnt/usr/lib/systemd/systemd-resolved" ]; then
	rm -f "$mnt/etc/resolv.conf"
	ln -s ../run/systemd/resolve/stub-resolv.conf "$mnt/etc/resolv.conf"
	echo "replaced the build host's file with the stub resolver symlink"
else
	: > "$mnt/etc/resolv.conf"
	echo "emptied (no systemd-resolved in this image)"
fi

echo "== Wi-Fi regulatory domain (${WIFI_REGDOM:-unchanged})"
if [ -n "$WIFI_REGDOM" ]; then
	mkdir -p "$mnt/etc/modprobe.d"
	cat > "$mnt/etc/modprobe.d/wifi.conf" <<EOF
# Written by scripts/fix-image.sh.  This file masks
# /usr/lib/modprobe.d/wifi.conf from device-xiaomi-raphael, which sets CN.
options cfg80211 ieee80211_regdom=$WIFI_REGDOM
EOF
	chmod 644 "$mnt/etc/modprobe.d/wifi.conf"
	grep -v '^#' "$mnt/etc/modprobe.d/wifi.conf"
fi

echo "== sshd password logins ($SSH_PASSWORD_LOGIN)"
# sshd uses the first value it reads for each keyword and sshd_config includes
# sshd_config.d/*.conf at its very top, so a low number wins over both the
# other drop-ins and the main file.
dropin="$mnt/etc/ssh/sshd_config.d/40-nura-password-usb-only.conf"
if [ ! -d "$mnt/etc/ssh/sshd_config.d" ]; then
	echo "no sshd_config.d in this image, nothing to do"
elif [ "$SSH_PASSWORD_LOGIN" = usb ]; then
	cat > "$dropin" <<'EOF'
# Written by scripts/fix-image.sh.
#
# Passwords are accepted only from the USB network, where the peer is whatever
# the phone is plugged into.  Everywhere else (Wi-Fi, mobile data) a key is
# required.  Remove this file to allow passwords on every interface again.
PasswordAuthentication no
KbdInteractiveAuthentication no

Match Address 172.16.42.0/24
	PasswordAuthentication yes
	KbdInteractiveAuthentication yes
EOF
	chmod 644 "$dropin"
	echo "wrote ${dropin#"$mnt"}"
else
	rm -f "$dropin"
	echo "passwords allowed on every interface"
fi

echo "== authorized key"
if [ -n "$SSH_PUBLIC_KEY" ]; then
	entry="$(grep "^$LOGIN_USER:" "$mnt/etc/passwd" || true)"
	[ -n "$entry" ] || die "no user '$LOGIN_USER' in the image"
	uid="$(printf '%s' "$entry" | cut -d: -f3)"
	gid="$(printf '%s' "$entry" | cut -d: -f4)"
	home="$(printf '%s' "$entry" | cut -d: -f6)"
	case "$home" in /*) ;; *) die "odd home directory for $LOGIN_USER: $home" ;; esac
	sshdir="$mnt$home/.ssh"
	mkdir -p "$sshdir"
	touch "$sshdir/authorized_keys"
	grep -qxF "$SSH_PUBLIC_KEY" "$sshdir/authorized_keys" \
		|| printf '%s\n' "$SSH_PUBLIC_KEY" >> "$sshdir/authorized_keys"
	chown -R "$uid:$gid" "$sshdir"
	chmod 700 "$sshdir"
	chmod 600 "$sshdir/authorized_keys"
	echo "installed for $LOGIN_USER ($(printf '%s' "$SSH_PUBLIC_KEY" | cut -d' ' -f1))"
else
	echo "none given"
fi

echo "== sudo without a password ($SUDO_NOPASSWD)"
dropin="$mnt/etc/sudoers.d/90-nura-nopasswd"
if [ "$SUDO_NOPASSWD" = on ]; then
	grep -q "^$LOGIN_USER:" "$mnt/etc/passwd" || die "no user '$LOGIN_USER' in the image"
	# The drop-in only counts if the main file reads the directory, and it
	# has to come after the %wheel rule there: the last match wins.
	grep -qE '^[#@]includedir[[:space:]]+/etc/sudoers\.d[[:space:]]*$' "$mnt/etc/sudoers" 2>/dev/null \
		|| die "/etc/sudoers does not include /etc/sudoers.d"
	printf '%s ALL=(ALL:ALL) NOPASSWD: ALL\n' "$LOGIN_USER" > "$dropin"
	chown 0:0 "$dropin"
	chmod 440 "$dropin"
	echo "$LOGIN_USER may run anything as root without a password"
elif [ -e "$dropin" ]; then
	rm -f "$dropin"
	echo "removed /etc/sudoers.d/90-nura-nopasswd"
else
	echo "not set"
fi

echo "== screen mirror ($SCREEN_MIRROR)"
units="$mnt/etc/systemd/user"
wants="$units/graphical-session.target.wants"
fwd="$mnt/etc/ssh/sshd_config.d/45-nura-mirror-forward.conf"
if [ "$SCREEN_MIRROR" = on ]; then
	[ -x "$mnt/usr/bin/wayvnc" ] \
		|| die "SCREEN_MIRROR=on needs the wayvnc package in the image"
	[ -f "$mnt/usr/share/novnc/vnc.html" ] \
		|| die "SCREEN_MIRROR=on needs the novnc package in the image"
	# Alpine builds the httpd applet into busybox-extras, not busybox.
	[ -e "$mnt/usr/bin/busybox-extras" ] \
		|| die "SCREEN_MIRROR=on needs the busybox-extras package in the image (httpd)"
	[ -d "$mnt/etc/ssh/sshd_config.d" ] \
		|| die "SCREEN_MIRROR=on needs sshd with an sshd_config.d directory"

	mkdir -p "$wants"
	cat > "$units/nura-mirror.service" <<'EOF'
# Written by scripts/fix-image.sh (SCREEN_MIRROR=on).
[Unit]
Description=Mirror this Wayland session over VNC (loopback only)
Documentation=man:wayvnc(1)
PartOf=graphical-session.target
After=graphical-session.target

[Service]
# Loopback only: reach it through an SSH tunnel.  5900 is plain VNC for a
# native viewer, 5901 is the same session over WebSocket for noVNC.
ExecStart=/usr/bin/wayvnc --render-cursor 127.0.0.1:5900 ws:127.0.0.1:5901
Restart=on-failure
RestartSec=3

[Install]
WantedBy=graphical-session.target
EOF
	cat > "$units/nura-mirror-web.service" <<'EOF'
# Written by scripts/fix-image.sh (SCREEN_MIRROR=on).
[Unit]
Description=Serve the noVNC page for nura-mirror (loopback only)
PartOf=graphical-session.target
After=graphical-session.target

[Service]
ExecStart=/usr/bin/busybox-extras httpd -f -p 127.0.0.1:6080 -h /usr/share/novnc
Restart=on-failure
RestartSec=3

[Install]
WantedBy=graphical-session.target
EOF
	chmod 644 "$units/nura-mirror.service" "$units/nura-mirror-web.service"
	# What "systemctl --global enable" would create: every user's session
	# starts them, the login screen's included.
	ln -sfn /etc/systemd/user/nura-mirror.service "$wants/nura-mirror.service"
	ln -sfn /etc/systemd/user/nura-mirror-web.service "$wants/nura-mirror-web.service"

	# A Match block overrides the "AllowTcpForwarding no" of the main file
	# whatever the order, and ends with this file.
	cat > "$fwd" <<'EOF'
# Written by scripts/fix-image.sh (SCREEN_MIRROR=on).
#
# The screen mirror (wayvnc + noVNC) listens on loopback only.  This lets an
# SSH client on the USB network forward to those three ports and nothing else.
# Everywhere else forwarding stays off.  Remove this file to turn it off again.
Match Address 172.16.42.0/24
	AllowTcpForwarding local
	PermitOpen 127.0.0.1:5900 127.0.0.1:5901 127.0.0.1:6080
EOF
	chmod 644 "$fwd"
	echo "wrote ${units#"$mnt"}/nura-mirror.service, nura-mirror-web.service (enabled for every session)"
	echo "wrote ${fwd#"$mnt"}"
else
	removed=0
	for f in "$wants/nura-mirror.service" "$wants/nura-mirror-web.service" \
		"$units/nura-mirror.service" "$units/nura-mirror-web.service" "$fwd"; do
		if [ -e "$f" ] || [ -L "$f" ]; then
			rm -f "$f"
			removed=$((removed + 1))
		fi
	done
	if [ "$removed" -gt 0 ]; then
		echo "removed $removed mirror files"
	else
		echo "not set"
	fi
fi

sync
umount "$mnt"
mounted=0

echo "== e2fsck"
rc=0
e2fsck -fy "$root" || rc=$?
# 1 means errors were found and corrected, which a clean unmount should never
# produce, but is not a reason to throw the image away.
[ "$rc" -le 1 ] || die "e2fsck failed with status $rc"

checked="$(dumpe2fs -h "$root" 2>/dev/null | sed -n 's/^Last checked: *//p')"
mounted_at="$(dumpe2fs -h "$root" 2>/dev/null | sed -n 's/^Last mount time: *//p')"
echo "last mount:   $mounted_at"
echo "last checked: $checked"
if [ "$(date -d "$checked" +%s)" -lt "$(date -d "$mounted_at" +%s)" ]; then
	die "filesystem would still be refused by resize2fs on first boot"
fi

losetup -d "$loop"
loop=""
echo "fix-image: done"
