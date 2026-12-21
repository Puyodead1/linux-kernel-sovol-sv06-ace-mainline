#!/bin/sh
# Builds the SV06 ACE Debian 13 (trixie) arm64 root filesystem. Run as root in WSL/Linux
# with mmdebstrap, qemu-user-static (binfmt registered) and debian-archive-keyring.
#
#   sudo MODULES=~/sv06-build/sv06-mainline-modules.tar.gz \
#        MKSCLIENT=/path/to/mksclient SOVOL_DATA=/path/to/sovol-data sh rootfs/build.sh
#
# SOVOL_DATA holds Sovol's runtime files from a v19 printer: access/ (UI pictures and
# factory-reset configs) and config/ (default printer_data/config).
# Output: $OUT/root (the tree), then mkimage.sh turns it into images.
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
OUT=${OUT:-/root/sv06-rootfs}
SUITE=${SUITE:-trixie}
MIRROR=${MIRROR:-http://deb.debian.org/debian}
: "${MODULES:?path to sv06-mainline-modules.tar.gz}"
: "${MKSCLIENT:?path to the mksclient binary}"
: "${SOVOL_DATA:?directory with Sovol access/ and config/}"
for f in "$MODULES" "$MKSCLIENT" "$SOVOL_DATA/access" "$SOVOL_DATA/config"; do
	[ -e "$f" ] || { echo "missing: $f" >&2; exit 1; }
done
if grep -rlI "$(printf '\r')" "$HERE/overlay" "$HERE/setup.sh" "$HERE/files" "$HERE/klipper" >/dev/null 2>&1; then
	echo "CRLF line endings in rootfs/ files; check out with LF" >&2; exit 1
fi

PKGS="systemd-sysv udev dbus kmod systemd-resolved systemd-timesyncd polkitd
 wpasupplicant iw wireless-regdb openssh-server sudo nginx avahi-daemon libnss-mdns
 ca-certificates curl wget git unzip rsync less nano procps psmisc iproute2 iputils-ping
 locales tzdata usbutils v4l-utils e2fsprogs logrotate cloud-guest-utils fdisk
 python3 python3-venv python3-dev build-essential libffi-dev libcurl4 zlib1g-dev libjpeg-dev
 libsodium-dev liblmdb-dev libopenjp2-7 ffmpeg
 libevent-dev libbsd-dev pkgconf"

STAGE=$OUT/stage
rm -rf "$OUT/root" "$STAGE"
mkdir -p "$STAGE/sovol"
umask 022
# --no-preserve: files under /mnt/c all read as mode 777
CP="cp -r --no-preserve=mode,ownership"
$CP "$MODULES" "$STAGE/modules.tar.gz"
$CP "$MKSCLIENT" "$STAGE/mksclient"
$CP "$SOVOL_DATA/access" "$SOVOL_DATA/config" "$STAGE/sovol/"
$CP "$HERE/overlay" "$STAGE/overlay"
chmod 755 "$STAGE/overlay/usr/local/sbin/sv06-mcu-id" "$STAGE/overlay/usr/local/sbin/sv06-automount" \
	"$STAGE/overlay/usr/local/sbin/sv06-mcu-update" "$STAGE/overlay/usr/local/sbin/sv06-growroot" \
	"$STAGE/overlay/usr/local/bin/sv06-install-helixscreen"
chmod 440 "$STAGE/overlay/etc/sudoers.d/sovol"
# per-unit state that mustn't ship: the toolhead serial is filled in at boot
sed -i 's|^serial:.*|serial:|' "$STAGE/sovol/config/MCU_ID.cfg" 2>/dev/null || true
$CP "$HERE/klipper/"* "$HERE/files/start.sh" "$HERE/setup.sh" "$HERE/../tools/mksflash.py" "$STAGE/"
[ -f "$SOVOL_DATA/config/Macro.cfg" ] && [ -f "$SOVOL_DATA/access/FactoryConfig/Macro.cfg" ] ||
	{ echo "SOVOL_DATA lacks Macro.cfg (printer.cfg includes it)" >&2; exit 1; }

mmdebstrap --mode=root --architectures=arm64 --variant=apt \
	--components=main,non-free-firmware \
	--include="$(echo $PKGS | tr ' ' ',')" \
	--customize-hook="cp -a '$STAGE/overlay/.' \"\$1/\"" \
	--customize-hook="cp -a '$STAGE' \"\$1/tmp/sv06\"" \
	--customize-hook="chroot \"\$1\" env SV06_PASSWORD='${SV06_PASSWORD:-sovol}' sh /tmp/sv06/setup.sh" \
	--customize-hook="echo sovol > \"\$1/etc/hostname\"" \
	--customize-hook="printf '127.0.0.1\tlocalhost\n127.0.1.1\tsovol\n::1\tlocalhost ip6-localhost ip6-loopback\n' > \"\$1/etc/hosts\"" \
	--customize-hook="ln -sf ../run/systemd/resolve/stub-resolv.conf \"\$1/etc/resolv.conf\"" \
	--customize-hook="rm -f \"\$1\"/etc/ssh/ssh_host_*" \
	--customize-hook="truncate -s0 \"\$1/etc/machine-id\"; rm -f \"\$1/var/lib/dbus/machine-id\"" \
	"$SUITE" "$OUT/root" "$MIRROR"

rm -rf "$STAGE"
echo "rootfs: $OUT/root ($(du -sh "$OUT/root" | cut -f1))"
