# Debian 13 root filesystem

A fresh Debian 13 (trixie) arm64 rootfs for the SV06 ACE on the mainline kernel, with the same
printer stack as stock firmware v19: the reconstructed `mksclient` UI, current upstream Klipper,
Moonraker, Mainsail, moonraker-timelapse, crowsnest (webcam) and moonraker-obico (not linked to an
account). Things you added yourself on stock, like OctoEverywhere or klipper-backup, aren't included;
reinstall them with their own installers.

| Path | What |
|---|---|
| `build.sh` | Builds the tree with `mmdebstrap`, then runs `setup.sh` inside it under qemu |
| `setup.sh` | User, kernel modules, Klipper + venv, MCU firmware, Moonraker, Mainsail, crowsnest, Obico, services |
| `mkimage.sh` | `rootfs.ext4`, a USB-stick image of it, and a kernel image that boots from the stick |
| `overlay/` | Files copied over the base system (units, nginx, Wi-Fi, polkit, fstab, helper scripts) |
| `klipper/printer.cfg` | Sovol's `printer.cfg` ported to upstream Klipper (see the top of the file) |
| `klipper/mcu-*.config` | Firmware build settings: mainboard, toolhead, and the host's `klipper_mcu` |
| `klipper/klippy-requirements.txt` | Klipper's Python packages, at versions that build on Python 3.13 |
| `klipper/sovol-v19.patch` | Sovol's Klipper changes in v19 (on Klipper `12cd1d9e`), for reference; not used |
| `../tools/mksflash.py` | Flashes either board through its MKS bootloader; `sv06-mcu-update` uses it |

## Differences from stock

- **Klipper** is current upstream (`KLIPPER_REF`, default `master`) without Sovol's patch or their
  closed toolhead firmware. The build compiles the mainboard and toolhead firmware from the same
  checkout, and at every boot `sv06-mcu-update` asks both boards for their version and flashes any
  board that differs, before Klipper starts (it waits up to 90 s for the mainboard, which can stay
  silent early in boot). The first boot therefore replaces Sovol's MCU firmware (about a minute);
  see "Going back to stock" below.
- **Probe**: the toolhead's load cell is a `[load_cell_probe]`, homing Z at 1.5 mm/s (the HX711's
  limit). `printer.cfg` ships with a calibration measured on one printer, so Z homes out of the box.
  To calibrate your own: put a kitchen scale under the nozzle, `LOAD_CELL_CALIBRATE`, `TARE`, lower
  Z onto the scale to about 500 g, `CALIBRATE GRAMS=<reading>`, `ACCEPT`, `SAVE_CONFIG` (Klipper's
  `docs/Load_Cell.md`). The other changes to Sovol's `printer.cfg` are listed at its top.
- **Network address**: a freshly flashed system has a new machine id, so the router may give it a
  new IP address.
- **Wi-Fi**: `wpa_supplicant@wlan0` with the same config file as stock
  (`/etc/wpa_supplicant/wpa_supplicant-wlan0.conf`, which the UI edits), DHCP from systemd-networkd.
- **First boot** generates SSH host keys and the machine id, `sv06-growroot` grows the root
  partition and filesystem to fill the disk, and `sv06-mcu-id` writes the toolhead board's serial
  into `MCU_ID.cfg`.
- **Wi-Fi MAC**: the chip's real address. Stock made one up, so your router will see a new device and
  may hand out a different IP.
- **USB sticks** (FAT32, exFAT or ext4) mount at `printer_data/gcodes/sda1` as on stock, through
  `sv06-automount` instead of Sovol's `makerbase-automount` script. A stick holding a Linux system,
  such as the rescue stick, is left unmounted.
- **Webcam**: crowsnest v5 (stock had v4) with ustreamer built from source, since Debian's is too old.
  Sovol's camera settings carried over to v5's `crowsnest.conf`, plus a `[webcam sv06]` entry in
  `moonraker.conf` so Mainsail shows it.
- **Light**: a Klipper pin, `[output_pin caselight]`, with `LIGHT_ON`, `LIGHT_OFF` and `LIGHT_TOGGLE`;
  Mainsail shows it as a switch, and the stock UI's light button sends `SET_PIN` for it.
- **HelixScreen** (optional): `sv06-install-helixscreen`, as `sovol`, runs HelixScreen's installer
  (which disables the stock UI) and then rotates it to match the panel and removes the touch
  calibration it seeds for Sovol's kernel, which leaves most of the screen untouchable here.
  `printer.cfg` carries a commented `[include helixscreen/sovol_sv06_ace.cfg]`: the installer
  otherwise appends that include after the `SAVE_CONFIG` block, and Klipper then ignores the saved
  calibration. `sv06-install-helixscreen --uninstall` brings the stock UI back.
- **Gone**: X11/lightdm, PulseAudio, VPN daemons, Rockchip BSP helpers, Sovol's made-up MAC, apt's
  automatic upgrades.
- **Login**: user `sovol`, password `sovol` (`SV06_PASSWORD` at build time). Change it.

## Building (WSL, as root)

```
apt install mmdebstrap qemu-user-static debian-archive-keyring arch-test
MODULES=~/sv06-build/sv06-mainline-modules.tar.gz MKSCLIENT=path/to/mksclient \
    SOVOL_DATA=path/to/sovol-data sh rootfs/build.sh
KB=~/sv06-build sh rootfs/mkimage.sh
```

`SOVOL_DATA` holds Sovol's runtime files: `access/` (UI pictures, factory-reset configs) and
`config/` (default `printer_data/config`).

## Trying it from a USB stick

Nothing on the eMMC changes. `usb-test.img` goes on a stick, and `recovery-usb.img` goes into the
recovery partition in place of the stock fallback (keep `boot-stock.img` to put it back).
`sudo systemctl reboot recovery` then boots the new system from the stick once. Any other reboot or
power cycle comes back up on the eMMC as before.

## Going back to stock

The new system flashes upstream Klipper onto both boards, and stock Klipper can't talk to it
(Klipper reports a protocol error). To use the stock system again, flash Sovol's firmware back from
it. Sovol's images are `/home/sovol/klipper.bin` (mainboard) and `/home/sovol/extra_mcu.bin`
(toolhead) on a stock printer, or in Sovol's SV06-ACE repository:

```
sudo systemctl stop klipper
sudo ~/klippy-env/bin/python mksflash.py flash main klipper.bin
sudo ~/klippy-env/bin/python mksflash.py flash toolhead extra_mcu.bin
sudo systemctl start klipper
```

If the mainboard's bootloader stops answering partway (`power-cycle the printer and retry`), its old
firmware is still there or the bootloader waits for a new one; power-cycle and run the same command.
