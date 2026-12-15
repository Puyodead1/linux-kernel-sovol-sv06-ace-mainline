#!/bin/sh
# Build a mainline kernel + DTB for the SV06 ACE inside WSL.
#   sh build.sh [linux-tree]       (default ~/linux-mainline)
# Output: ~/sv06-build/{Image,Image.lz4,rk3308-sovol-sv06-ace.dtb,modules/}
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
L=${1:-$HOME/linux-mainline}
O=$HOME/sv06-build
KO=$O/kbuild
mkdir -p "$KO"
export ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu-

# 0. kernel patches (skipped when already applied)
for p in "$HERE"/patches/kernel/*.patch; do
  [ -e "$p" ] || continue
  if git -C "$L" apply -R --check "$p" 2>/dev/null; then
    echo "patch already applied: $(basename "$p")"
  else
    git -C "$L" apply "$p" && echo "applied: $(basename "$p")"
  fi
done

# 1. board DTS into the tree
D=$L/arch/arm64/boot/dts/rockchip
cp "$HERE/dts/rk3308-sovol-sv06-ace.dts" "$D/"
grep -q rk3308-sovol-sv06-ace "$D/Makefile" ||
  sed -i '/rk3308-rock-pi-s.dtb/a dtb-$(CONFIG_ARCH_ROCKCHIP) += rk3308-sovol-sv06-ace.dtb' "$D/Makefile"

# 2. config: defconfig, every other SoC family off, then our fragment
make -C "$L" O="$KO" -s defconfig
for a in $(grep -oE '^CONFIG_ARCH_[A-Z0-9_]+=y' "$KO/.config" | cut -d= -f1); do
  case $a in
    CONFIG_ARCH_ROCKCHIP) ;;
    *) grep -qE "^config ${a#CONFIG_}\$" "$L/arch/arm64/Kconfig.platforms" && "$L/scripts/config" --file "$KO/.config" -d "${a#CONFIG_}" ;;
  esac
done
FRAGS="$HERE/sv06-ace.config"
# slim.config gets the LZ4 kernel under the 8 MB boot partition; SV06_SLIM=0 skips it
[ "${SV06_SLIM:-1}" = 1 ] && FRAGS="$FRAGS $HERE/slim.config"
[ "${SV06_DEBUG:-0}" = 1 ] && FRAGS="$FRAGS $HERE/debug.config" && echo "debug fragment enabled"
"$L/scripts/kconfig/merge_config.sh" -m -O "$KO" "$KO/.config" $FRAGS >/dev/null
make -C "$L" O="$KO" -s olddefconfig

# report fragment entries that didn't stick
cat $FRAGS | grep -E '^CONFIG_' | while IFS= read -r line; do
  k=${line%%=*}; v=${line#*=}
  got=$(grep -E "^$k=" "$KO/.config" | cut -d= -f2- || true)
  [ "$v" = n ] && { [ -z "$got" ] || echo "WARN: $k wanted n, got $got"; continue; }
  [ "$got" = "$v" ] || echo "WARN: $k wanted $v, got ${got:-unset}"
done

# 3. build
make -C "$L" O="$KO" -j"$(nproc)" -s Image dtbs modules
cp "$KO/arch/arm64/boot/Image" "$O/Image"
cp "$KO/arch/arm64/boot/dts/rockchip/rk3308-sovol-sv06-ace.dtb" "$O/"
rm -rf "$O/modules"
make -C "$L" O="$KO" -s INSTALL_MOD_PATH="$O/modules" INSTALL_MOD_STRIP=1 modules_install
# LZ4 *frame* format (what the vendor U-Boot expects), not the kernel's legacy Image.lz4
lz4 -12 -f -q "$O/Image" "$O/Image.lz4"
KREL=$(cat "$KO/include/config/kernel.release")
echo "kernel $KREL"
ls -l "$O/Image" "$O/Image.lz4" "$O/rk3308-sovol-sv06-ace.dtb"
du -sh "$O/modules"
