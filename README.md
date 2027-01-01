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
| `touch_firmware` | `disable` | `keep` leaves the touch firmware file in the image |
| `wifi_regdom` | empty | two capital letters, e.g. `VN`; empty keeps the packaged `CN` |
| `ssh_password_login` | `usb` | `all` accepts passwords on every interface |
| `ssh_public_key` | empty | one public key line for the login user |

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
  `firmware-xiaomi-raphael` on the phone puts the file back.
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
