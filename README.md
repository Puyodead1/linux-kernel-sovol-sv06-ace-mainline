# Mainline Linux for the SV06 ACE

Board: Makerbase-built Rockchip **RK3308B-S**, 512 MB, eMMC, 480×272 RGB panel, GT911 touch,
RTL8189FS SDIO Wi-Fi. Stock firmware runs Rockchip BSP 5.10.160; Sovol refused the kernel source.
Everything here is built from mainline plus the device tree shipped in the factory image.

| File | What |
|---|---|
| `dts/rk3308-sovol-sv06-ace.dts` | Board device tree (derived from the vendor DT, laid out like `rk3308-rock-pi-s.dts`) |
| `sv06-ace.config` | Config fragment on top of arm64 `defconfig` (other SoC families off) |
| `build.sh` | Builds kernel, DTB, modules in WSL → `~/sv06-build/` |
| `build-wifi.sh` | Builds the out-of-tree RTL8189FS driver against that kernel |
| `mkbootimg_rk.py` | Packs a boot image the vendor U-Boot accepts (`--selftest` rebuilds the factory one byte for byte) |
| `patches/kernel/` | Kernel patches, applied by `build.sh` (skipped if already applied) |
| `debug.config` | Extra debug options, merged only with `SV06_DEBUG=1` |
| `slim.config` | Turns off drivers the board can't use, so the image fits the 8 MB boot partition |
| `tools/regdump.py` | Read-only GRF/CRU register dump, for diffing stock against mainline |
| `tools/uart2sw.py`, `tools/vopdclk.py` | Live checks for the fixes in patches 0004 and 0006 |

## Status

Tested on **v7.4-rc7**, booted from the recovery partition:

- **Works:**
  - Display: `/dev/fb0`. The DT binds `rockchip,px30-vop-lit`, whose registers match the RK3308 VOP for
    everything mainline touches.
  - Touch: GT911. Mainline needs reset `GPIO_ACTIVE_HIGH`; the vendor's ACTIVE_LOW holds the chip in reset.
  - Thermal: patch 0001 adds an RK3308B-S tsadc table.
  - Legacy sysfs `gpio67`, which the stock UI used for the light. Patch 0002 gives each GPIO bank a fixed base.
  - The v1 GPIO chardev ABI (`CONFIG_GPIO_CDEV_V1`), which Klipper's host MCU needs for the light,
    `[output_pin caselight]` on `rpi:gpiochip2/gpio3`.
  - USB, eMMC, Klipper's MCU link, and `/dev/spidev1.0` for Klipper's `rpi` MCU (accelerometer). Patch
    0005 lets spidev bind the vendor's `rockchip,spidev` compatible.
  - RTL8189FS Wi-Fi (out-of-tree driver, built by `build.sh`).
  - The stock `mksclient` UI.
- **Fixed:**
  - Intermittent early-boot crash (WARN in `expire_timers`, then a write to rodata) on about half of
    boots. The inno-usb2 PHY freed its OTG work with the timer still armed after a failed probe.
    Patch 0003.
  - Wi-Fi CMD53 reading `0xffffffff`: the RK3308 GRF hands the SD card's D2/D3 pins to UART2 when no
    card is detected. Patch 0004 turns that off, as the vendor kernel does.
  - Unreadable text on the LCD: the VOP drove pixel data on the edge the panel samples on. Patch 0006
    takes the clock polarity from the panel's `pixelclk-active`.
- **Limits:**
  - No CPU frequency scaling (no RK3308B-S OPP table).
  - eMMC runs in high-speed mode only.
  - `slim.config` (merged by default; `SV06_SLIM=0` to skip) drops drivers this board can't use. The
    image is about 7.2 MB, so it fits the 8 MB boot partition as well as recovery.

## Building (WSL)

```
sh mainline/build.sh          # ~/linux-mainline by default
sh mainline/build-wifi.sh
python3 mainline/mkbootimg_rk.py --kernel ~/sv06-build/Image.lz4 \
    --dtb ~/sv06-build/rk3308-sovol-sv06-ace.dtb --max-size 20971520 -o ~/sv06-build/recovery-mainline.img
```

Vendor U-Boot details the packer reproduces: Android header v0 (page 2048, no ramdisk, empty cmdline:
bootargs come from the DTB's `/chosen`), kernel as an **LZ4 frame** (the kernel's own `Image.lz4` is
the legacy format and won't load), DTB inside a Rockchip `RSCE` resource with per-entry SHA-1, header
id = SHA-1 over kernel/ramdisk/second and their sizes.

## Testing without risking the stock boot

Rockchip U-Boot boots the **recovery** partition (20 MB) instead of **boot** when the OS reboots with
`reboot recovery`. That request is a value in a SoC register (GRF +0x500 = `0x5242c303`) which U-Boot
clears after reading and which a power cycle wipes. So:

- the mainline image goes into **recovery**; **boot** (stock 5.10) is never touched;
- `sudo systemctl reboot recovery` boots mainline **once**;
- if it hangs or misbehaves, **power-cycle**: the printer comes back up on stock. A plain reboot from
  mainline also returns to stock.

The factory recovery partition only holds Rockchip's updater; a copy is also in the factory image
(`factory-image/parts/recovery.img`). Back it up anyway.

On the printer, under stock firmware:

```
# 1. back up the recovery partition
sudo dd if=/dev/disk/by-partlabel/recovery of=~/recovery-stock.img bs=1M
# 2. install the mainline modules + Wi-Fi driver (separate directory, stock 5.10 is unaffected)
sudo tar -C /lib/modules -xzf ~/sv06-mainline-modules.tar.gz
# 3. write the mainline image into recovery and boot it once
sudo dd if=~/recovery-mainline.img of=/dev/disk/by-partlabel/recovery bs=1M conv=fsync
sudo systemctl reboot recovery
```

What to look for: kernel messages on the LCD (`console=tty0`), then the stock UI if `/dev/fb0` works.
If Wi-Fi comes up, SSH in and grab `dmesg` (`sudo dmesg > ~/mainline-dmesg.txt`), then
`sudo reboot` to return to stock.

To undo: `sudo dd if=~/recovery-stock.img of=/dev/disk/by-partlabel/recovery bs=1M conv=fsync`.

A serial console is on UART3 (m1 pins) at 1,500,000 baud if you ever want one; it isn't needed for this test.

## Making mainline the default

Once mainline works from recovery, swap the two: stock goes into **recovery** as the fallback and
mainline into **boot**. The image built with `--max-size 20971520` is the same file whether it's packed
for 8 or 20 MB, as long as it's under 8 MB (the slim build is about 7.2 MB). Stock is proven in
recovery before boot is touched, so until the last step a power cycle still comes up on stock.

```
# 1. back up stock boot and copy it off the printer
sudo dd if=/dev/disk/by-partlabel/boot of=~/boot-stock.img bs=1M
# 2. put stock into recovery, then check it boots from there (uname -r: 5.10.160)
sudo dd if=~/boot-stock.img of=/dev/disk/by-partlabel/recovery bs=1M conv=fsync
sudo systemctl reboot recovery
# 3. back on stock: put mainline into boot and verify the write
sudo dd if=~/recovery-mainline.img of=/dev/disk/by-partlabel/boot bs=1M conv=fsync
sudo cmp -n $(stat -c%s ~/recovery-mainline.img) ~/recovery-mainline.img /dev/disk/by-partlabel/boot && echo OK
```

Power-cycle: it now comes up on mainline every time.

- **Stock once:** `sudo systemctl reboot recovery`.
- **Back to stock for good:** from stock (booted via recovery),
  `sudo dd if=~/boot-stock.img of=/dev/disk/by-partlabel/boot bs=1M conv=fsync`.
- **Mainline doesn't boot at all:** there's no way to ask for recovery without a running OS, so use the
  serial console (Ctrl+C at power-on for the U-Boot prompt; not yet tried on this board) or rewrite boot
  over USB with Rockchip's tools. Have a serial adapter ready before flashing a new kernel to boot.
