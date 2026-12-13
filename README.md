![OpenWrt logo](include/logo.png)

OpenWrt Project is a Linux operating system targeting embedded devices. Instead
of trying to create a single, static firmware, OpenWrt provides a fully
writable filesystem with package management. This frees you from the
application selection and configuration provided by the vendor and allows you
to customize the device through the use of packages to suit any application.
For developers, OpenWrt is the framework to build an application without having
to build a complete firmware around it; for users this means the ability for
full customization, to use the device in ways never envisioned.

Sunshine!

## Download

Built firmware images are available for many architectures and come with a
package selection to be used as WiFi home router. To quickly find a factory
image usable to migrate from a vendor stock firmware to OpenWrt, try the
*Firmware Selector*.

* [OpenWrt Firmware Selector](https://firmware-selector.openwrt.org/)

If your device is supported, please follow the **Info** link to see install
instructions or consult the support resources listed below.

## 

An advanced user may require additional or specific package. (Toolchain, SDK, ...) For everything else than simple firmware download, try the wiki download page:

* [OpenWrt Wiki Download](https://openwrt.org/downloads)

## Development

To build your own firmware you need a GNU/Linux, BSD or macOS system (case
sensitive filesystem required). Cygwin is unsupported because of the lack of a
case sensitive file system.

### Requirements

Building this firmware requires the standard OpenWrt compilation tools, as well as additional utilities for unpacking and patching vendor components:

1. **OpenWrt Build System Prerequisites**: Follow the official [Build System Setup](https://openwrt.org/docs/guide-developer/build-system/install-buildsystem) guide to install distribution-specific packages.
2. **Squashfs Tools**: Install `squashfs-tools` (provides `unsquashfs`) via your system package manager.
3. **Python Modules**:
   * `pyelftools` — install via system package (`python3-pyelftools`) or `pip install pyelftools`.
   * `ubi_reader` — install from [onekey-sec/ubi_reader](https://github.com/onekey-sec/ubi_reader) (e.g. `pipx install ubi_reader` or `pip install --user ubi_reader`). Ensure the `ubireader_extract_images` binary is accessible in your `$PATH`.

### Quickstart

1. Place the stock firmware image `miwifi_rd15_firmware_*.bin` in the root directory.

2. Run `./vendor_scripts/prepare_feed.sh` to extract vendor kernel drivers, prebuilt kernel image, patch library dependencies, and generate `vendor_feed`.

3. Run `./scripts/feeds update -a` to obtain all the latest package definitions
   defined in feeds.conf / feeds.conf.default

4. Run `./vendor_scripts/patch_feeds.py` to apply compatibility patches to system feeds.

5. Run `./scripts/feeds install -a` to install symlinks for all obtained
   packages into package/feeds/

6. Run `./vendor_scripts/prepare_config.sh` to prepare the target configuration and apply `defconfig`.

7. Run `make menuconfig` to select your preferred configuration for the
   toolchain, target system & firmware packages.

8. Run `./vendor_scripts/build_kmod_toolchain.sh` to build the dedicated kernel module toolchain (GCC 7.5.0) required for binary compatibility with the stock Linux 5.4.213 kernel and prebuilt vendor proprietary drivers. *(This script will automatically compile required host tools if not already present).*

9. Run `make` to compile the toolchain, packages, and firmware images.

   The resulting UBI images will be generated at `bin/targets/ipq53xx/ipq53xx_32/`:
   * `openwrt-25.12-<YYYYMMDD>-ipq53xx-ipq53xx_32-xiaomi-rd15-squashfs-factory.ubi`
   * `openwrt-25.12-<YYYYMMDD>-ipq53xx-ipq53xx_32-xiaomi-rd15-squashfs-sysupgrade.bin`

### Additional LuCI Themes

Additional themes can be downloaded and installed separately on the router:

* **Argon**: [jerrykuku/luci-theme-argon Releases](https://github.com/jerrykuku/luci-theme-argon/releases)
* **Aurora**: [eamonxg/luci-theme-aurora Releases](https://github.com/eamonxg/luci-theme-aurora/releases) or [eamonxg package feed](https://openwrt.eamonxg.fun/)

### Related Repositories

The main repository uses multiple sub-repositories to manage packages of
different categories. All packages are installed via the OpenWrt package
manager called `opkg`. If you're looking to develop the web interface or port
packages to OpenWrt, please find the fitting repository below.

* [LuCI Web Interface](https://github.com/openwrt/luci): Modern and modular
  interface to control the device via a web browser.

* [OpenWrt Packages](https://github.com/openwrt/packages): Community repository
  of ported packages.

* [OpenWrt Routing](https://github.com/openwrt/routing): Packages specifically
  focused on (mesh) routing.

* [OpenWrt Video](https://github.com/openwrt/video): Packages specifically
  focused on display servers and clients (Xorg and Wayland).

## Support Information

For a list of supported devices see the [OpenWrt Hardware Database](https://openwrt.org/supported_devices)

### Documentation

* [Quick Start Guide](https://openwrt.org/docs/guide-quick-start/start)
* [User Guide](https://openwrt.org/docs/guide-user/start)
* [Developer Documentation](https://openwrt.org/docs/guide-developer/start)
* [Technical Reference](https://openwrt.org/docs/techref/start)

### Support Community

* [Forum](https://forum.openwrt.org): For usage, projects, discussions and hardware advise.
* [Support Chat](https://webchat.oftc.net/#openwrt): Channel `#openwrt` on **oftc.net**.

### Developer Community

* [Bug Reports](https://bugs.openwrt.org): Report bugs in OpenWrt
* [Dev Mailing List](https://lists.openwrt.org/mailman/listinfo/openwrt-devel): Send patches
* [Dev Chat](https://webchat.oftc.net/#openwrt-devel): Channel `#openwrt-devel` on **oftc.net**.

## License

OpenWrt is licensed under GPL-2.0
