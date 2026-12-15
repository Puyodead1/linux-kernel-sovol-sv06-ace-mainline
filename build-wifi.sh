#!/bin/sh
# Build the out-of-tree RTL8189FS driver against the kernel from build.sh and add it to the
# staged modules, then tar the modules for the printer.
#   sh build-wifi.sh [driver-src] [linux-tree]
set -eu
W=${1:-$HOME/rtl8189fs}
L=${2:-$HOME/linux-mainline}
O=$HOME/sv06-build
KO=$O/kbuild
export ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu-
KREL=$(cat "$KO/include/config/kernel.release")

make -C "$KO" M="$W" -j"$(nproc)" CONFIG_RTL8189FS=m modules
D=$O/modules/lib/modules/$KREL/updates
mkdir -p "$D"
aarch64-linux-gnu-strip --strip-debug -o "$D/8189fs.ko" "$W/8189fs.ko"
/sbin/depmod -b "$O/modules" "$KREL"
# Archive only <release>/ so it is extracted with -C /lib/modules. Never ship a top-level lib/:
# on merged-/usr Debian /lib is a symlink and tar would replace it with a real directory.
tar -C "$O/modules/lib/modules" --owner=0 --group=0 -czf "$O/sv06-mainline-modules.tar.gz" "$KREL"
ls -l "$D/8189fs.ko" "$O/sv06-mainline-modules.tar.gz"
