#!/bin/sh
# Turns build.sh's tree into images. Run as root.
#   $OUT/rootfs.ext4         the root filesystem (for the eMMC rootfs partition / update.img)
#   $OUT/usb-test.img        a whole-disk image of it for a USB stick, partition PARTUUID 5f06ace0-01
#   $OUT/recovery-usb.img    kernel image that mounts root from that stick (write to recovery)
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
OUT=${OUT:-/root/sv06-rootfs}
KB=${KB:-$HOME/sv06-build}
ROOT=$OUT/root
USB_DISKID=0x5f06ace0
USB_PARTUUID=5f06ace0-01

# size: contents + 25% + 256 MiB, in MiB; first boot grows it to fill the partition
used=$(du -sm "$ROOT" | cut -f1)
size=$(( used * 125 / 100 + 256 ))
rm -f "$OUT/rootfs.ext4"
mkfs.ext4 -q -L rootfs -O ^metadata_csum_seed -E root_owner=0:0 -d "$ROOT" "$OUT/rootfs.ext4" "${size}M"
e2fsck -fn "$OUT/rootfs.ext4" >/dev/null
echo "rootfs.ext4: ${size} MiB (contents ${used} MiB)"

# USB stick image: MBR, one partition from 1 MiB, the filesystem in it
rm -f "$OUT/usb-test.img"
truncate -s $(( size + 2 ))M "$OUT/usb-test.img"
printf 'label: dos\nlabel-id: %s\nstart=2048, type=83\n' "$USB_DISKID" | sfdisk -q "$OUT/usb-test.img"
dd if="$OUT/rootfs.ext4" of="$OUT/usb-test.img" bs=1M seek=1 conv=notrunc status=none
echo "usb-test.img: root PARTUUID=$USB_PARTUUID"

# kernel image for it: same kernel, DTB bootargs pointing root= at the stick
cp "$KB/rk3308-sovol-sv06-ace.dtb" "$OUT/usb.dtb"
args=$(fdtget "$OUT/usb.dtb" /chosen bootargs | sed "s|root=PARTUUID=[^ ]*|root=PARTUUID=$USB_PARTUUID|")
fdtput -t s "$OUT/usb.dtb" /chosen bootargs "$args"
python3 "$HERE/../mkbootimg_rk.py" --kernel "$KB/Image.lz4" --dtb "$OUT/usb.dtb" \
	--max-size 20971520 -o "$OUT/recovery-usb.img"
echo "recovery-usb.img bootargs: $args"

cd "$OUT"
zstd -q -f -T0 -10 usb-test.img
sha256sum rootfs.ext4 usb-test.img.zst recovery-usb.img > SHA256SUMS
ls -l rootfs.ext4 usb-test.img.zst recovery-usb.img
