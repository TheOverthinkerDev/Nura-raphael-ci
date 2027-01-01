# nura-raphael-ci

给小米 Redmi K20 Pro / Mi 9T Pro（`xiaomi-raphael`）打包 [Nura](https://nura.eco)
镜像。apk 已经是构建好的，这里只做安装和打包，不编译。

## 用法

Actions 里手动跑 `Build Nura image for xiaomi-raphael`。

| 参数 | 默认 | |
|---|---|---|
| `version` | `7.3` | `packages/` 下的目录名 |
| `ui` | `phosh` | 桌面环境 |
| `locale` | `zh_CN.UTF-8` | |
| `timezone` | `Asia/Shanghai` | |
| `use_tuna_mirror` | 开 | 关掉用官方源 |
| `extra_packages` | `none` | 逗号分隔 |
| `user_name` | `user` | |
| `user_password` | `1234` | |
| `publish_release` | 开 | |
| `packages_release` | empty | tag of a package set built by the package workflow; empty uses `packages/<version>`. With a set, `version` is not used: the image is named after the set's kernel |
| `defs_ref` | empty | branch or tag of the definitions repository; empty is its default branch |
| `touch_firmware` | `disable` | `keep` leaves the touch firmware file in the image |
| `wifi_regdom` | empty | two capital letters, e.g. `VN`; empty keeps the packaged `CN` |
| `ssh_password_login` | `usb` | `all` accepts passwords on every interface |
| `ssh_public_key` | empty | one public key line for the login user. An image with a key in it is never published as a release, only kept as a workflow artifact |
| `sudo_nopasswd` | `false` | development images only: the login user gets root through `sudo` without a password. Never published as a release |
| `screen_mirror` | `false` | adds a screen mirror for a computer on the USB cable, see [Screen mirror](#screen-mirror) |

### UI 选项

`ui` 是下拉框，可选值就是 pmaports 里的 `postmarketos-ui-*`（去掉前缀）。

尽量选择主流的 UI。列表里的 UI 并不是没有 bug，详细参考 [Nura Wiki](https://wiki.nura.eco/wiki/Category:Interface)

| 值 | 说明 |
|---|---|
| `phosh` | GNOME 组件的手机界面（默认） |
| `gnome-mobile` | 适配手机的 GNOME Shell |
| `plasma-mobile` | KDE Plasma 手机版 |
| `sxmo-de-sway` / `sxmo-de-dwm` / `sxmo-de-i3` / `sxmo-de-river` | SXMO 极简移动环境 |
| `catacomb` | 低端硬件上的轻量界面 |
| `lomiri` | UBports 的融合桌面 |
| `gnome` | GNOME Shell |
| `plasma-desktop` | KDE Plasma 桌面版 |
| `cosmic` | System76 的 COSMIC |
| `sway` / `niri` | Wayland 合成器 |
| `xfce4` / `lxqt` / `mate` | 轻量 X11 桌面 |
| `i3wm` | X11 窗口管理器（需键盘） |
| `console` | 纯控制台 |
| `buffyboard` / `fbkeyboard` | 带触屏键盘的 framebuffer 控制台 |

## Building the packages

`Build device packages for xiaomi-raphael` builds `linux-`, `device-` and
`firmware-xiaomi-raphael` from the definitions repository that sits next to
this one (`<owner>/Nura-xiaomi-raphael`) instead of using the apks committed
under `packages/`. That is what makes kernel and packaging changes possible.

| Input | Default | |
|---|---|---|
| `packages` | `all` | `userland` rebuilds only the device and firmware packages (a few minutes) and completes the set with the kernel apk from `packages/<base_version>` |
| `base_version` | `7.4` | see above |
| `defs_ref` | empty | branch or tag of the definitions repository |
| `release_tag` | empty | publish the set as a release with this tag |

The result has the layout of a `packages/<version>` directory: the apks,
`APKINDEX.tar.gz` and the public keys the signatures refer to. Each run signs
with a key generated for that run, so a phone installs these apks with
`apk add --allow-untrusted`, exactly like the ones in `packages/`.

To build an image from a published set, run the image workflow with
`packages_release=<tag>`.

## Image fixes

The image is assembled from the prebuilt apks in `packages/`, so a few things
those packages get wrong are corrected in the finished rootfs by
[`scripts/fix-image.sh`](scripts/fix-image.sh) before it is compressed.
`boot.img` is not touched.

- **Touch firmware.** The `goodix_gtx8` driver writes
  `goodix_gt9886_fw_f11.bin` into the touch controller whenever the controller
  reports a different version, and the old firmware cannot be read back first.
  On a replacement screen that is a one-way change, so by default the file is
  renamed to `.disabled` and the driver skips the update. Reinstalling
  `firmware-xiaomi-raphael` 1-r0 on the phone puts the file back; from 1-r1
  on the file lives in `firmware-xiaomi-raphael-touch`, which is not installed
  unless it is asked for, and this step has nothing left to do.
- **`/etc/resolv.conf`.** The build host's file, search domain included, ended
  up in the image. It is now the usual symlink to the systemd-resolved stub.
- **Wi-Fi regulatory domain.** `wifi_regdom` masks the `CN` that
  `device-xiaomi-raphael` hard-codes.
- **SSH passwords.** With `ssh_password_login=usb`, sshd accepts a password
  only from the USB network (`172.16.42.0/24`) and wants a key everywhere
  else. The default password is public, and sshd listens on Wi-Fi too.
- **First-boot resize.** The filesystem is checked with `e2fsck -f` after the
  edits; without that the initramfs refuses to grow it on first boot.

To run the script on an image by hand (as root, on Linux):

```bash
TOUCH_FIRMWARE=disable WIFI_REGDOM=VN sh scripts/fix-image.sh xiaomi-raphael.img
```

## Screen mirror

`screen_mirror=true` is for a phone whose own screen is hard to use. It adds
`wayvnc`, `novnc` and `busybox-extras` to the image and two systemd user
services that start with the graphical session: `nura-mirror` (the session
over VNC on port 5900 and over WebSocket on 5901) and `nura-mirror-web` (the
noVNC page on 6080). All three ports listen on `127.0.0.1` only. sshd keeps
forwarding off, except that a client on the USB network may forward to those
three ports, so the mirror is reached through an SSH tunnel and needs an SSH
login:

```bash
ssh -N -L 6080:127.0.0.1:6080 -L 5901:127.0.0.1:5901 user@172.16.42.1
# then open http://localhost:6080/vnc.html?host=localhost&port=5901&autoconnect=1&resize=scale
```

A native VNC viewer works too: forward 5900 and connect to `localhost:5900`.
wayvnc asks for no password of its own, so every process on the phone can
reach the screen. The `novnc` package pulls in `websockify` and `numpy`
(about 55 MiB) although only its static page is used.

## 产物

```
xiaomi-raphael-7.3-phosh.img.gz
boot.img
device-xiaomi-raphael-1-r0.apk
firmware-xiaomi-raphael-1-r0.apk
linux-xiaomi-raphael-7.3-r0.apk
```

刷机：

```bash
gunzip xiaomi-raphael-7.3-phosh.img.gz    # 解出 xiaomi-raphael.img
fastboot erase dtbo
fastboot flash boot boot.img
fastboot flash userdata xiaomi-raphael.img
fastboot reboot
```

## 内核更新方法

```bash
sudo apk add --allow-untrusted ./linux-xiaomi-raphael-7.4-r0.apk
```

`device-xiaomi-raphael-1-r0.apk` 和 `firmware-xiaomi-raphael-1-r0.apk` 版本号无变化，无需更新。
