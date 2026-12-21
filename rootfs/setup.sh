#!/bin/sh
# Runs inside the arm64 chroot (under qemu) from build.sh. Inputs are in /tmp/sv06.
set -eu
IN=/tmp/sv06
H=/home/sovol
: "${SV06_PASSWORD:=sovol}"
: "${KLIPPER_REPO:=https://github.com/Klipper3d/klipper}"
: "${KLIPPER_REF:=master}"
: "${MOONRAKER_REPO:=https://github.com/Arksine/moonraker}"
: "${MOONRAKER_REF:=master}"
: "${CROWSNEST_REF:=v5}"
: "${USTREAMER_REF:=$(git ls-remote --tags --refs https://github.com/pikvm/ustreamer | sed 's#.*refs/tags/##' | sort -V | tail -n1)}"
: "${MAINSAIL_URL:=https://github.com/mainsail-crew/mainsail/releases/latest/download/mainsail.zip}"
export DEBIAN_FRONTEND=noninteractive LC_ALL=C.UTF-8 PIP_DISABLE_PIP_VERSION_CHECK=1

as_sovol() { runuser -u sovol -- env HOME=$H "$@"; }
log() { echo "=== $*"; }

log locale, time zone
sed -i 's/^# *en_US.UTF-8/en_US.UTF-8/' /etc/locale.gen
locale-gen >/dev/null
echo 'LANG=en_US.UTF-8' > /etc/default/locale
ln -sf /usr/share/zoneinfo/Etc/UTC /etc/localtime

log user sovol
groupadd -f moonraker-admin
useradd -m -s /bin/bash -G sudo,tty,dialout,video,input,netdev,plugdev,moonraker-admin sovol
echo "sovol:$SV06_PASSWORD" | chpasswd
chmod 755 $H                      # nginx (www-data) serves ~/mainsail
passwd -l root >/dev/null

log kernel modules
# build-wifi.sh's archive holds only <release>/. /lib is a symlink to usr/lib here
# (merged /usr): an archive with a top-level lib/ extracted at / replaces that
# link with a directory, and every program then fails to find its loader. The
# Wi-Fi driver (updates/8189fs.ko) is the only network on this board.
tar -tzf $IN/modules.tar.gz | grep -qvE '^[^/]+-sv06[^/]*(/|$)' &&
	{ echo "modules.tar.gz: entries outside <release>/; use build-wifi.sh's archive" >&2; exit 1; }
tar -tzf $IN/modules.tar.gz | grep -qE '^[^/]+/updates/8189fs\.ko$' ||
	{ echo "modules.tar.gz: no updates/8189fs.ko; run build-wifi.sh" >&2; exit 1; }
mkdir -p /usr/lib/modules
tar -C /usr/lib/modules -xzf $IN/modules.tar.gz
for v in /usr/lib/modules/*/; do depmod -a "$(basename "$v")"; done

log printer_data
as_sovol mkdir -p $H/printer_data/config $H/printer_data/logs $H/printer_data/gcodes \
	$H/printer_data/systemd $H/printer_data/comms $H/printer_data/database \
	$H/printer_data/certs $H/printer_data/misc $H/printer_data/backup \
	$H/printer_data/build $H/printer_data/timelapse
cp -a $IN/sovol/config/. $H/printer_data/config/
cp -a $IN/sovol/access $H/access
# Sovol's printer.cfg, ported to upstream Klipper; the UI's factory reset copies
# FactoryConfig/ over the config, so it gets the same file.
install -m 644 $IN/printer.cfg $H/printer_data/config/printer.cfg
install -m 644 $IN/printer.cfg $H/access/FactoryConfig/printer.cfg
# END_PRINT and CANCEL_PRINT reset the Z offset with MOVE=1 after M84, which
# fails ("Must home axis first") whenever Z was adjusted during the print.
# CLEAN_NOZZLE drops to Z0.3 over the back edge of the plate (with the mesh
# cleared and a purge blob on the nozzle) before sliding into the brush, which
# scrapes the plate. Stay at Z1 over the plate and descend while entering the brush.
# It also lowers to Z0 at Y222 (on the plate) before moving back to the purge
# spot at Y230: move back first, then lower.
sed -i -e 's/SET_GCODE_OFFSET Z=0 MOVE=1/SET_GCODE_OFFSET Z=0/' \
	-e '/^    G1 X160 F15000$/{n;N;s/^\(    G1 Z0\)\n\(    G1 Y230 F15000\)$/\2\n\1/}' \
	-e 's/G1 X50 Y220 Z0.3 F9000/G1 X50 Y220 Z1 F9000/' \
	-e 's/G1 X25 Y220 Z0.3$/G1 X25 Y220 Z1/' \
	-e 's/G1 Y231 F3000/G1 Y231 Z0.3 F3000/' \
	$H/printer_data/config/Macro.cfg $H/access/FactoryConfig/Macro.cfg
for f in $H/printer_data/config/Macro.cfg $H/access/FactoryConfig/Macro.cfg; do
	grep -qE 'SET_GCODE_OFFSET Z=0 MOVE=1|Y220 Z0\.3' $f && { echo "$f patch failed" >&2; exit 1; }
	[ "$(grep -c 'G1 Y231 Z0.3 F3000' $f)" = 2 ] || { echo "$f patch failed" >&2; exit 1; }
	grep -A1 '^    G1 Y230 F15000$' $f | grep -q '^    G1 Z0$' || { echo "$f patch failed" >&2; exit 1; }
done
install -m 755 $IN/mksclient $H/printer_data/build/mksclient
install -m 755 $IN/start.sh $H/printer_data/start.sh
cat > $H/printer_data/systemd/klipper.env <<'EOF'
KLIPPER_ARGS="/home/sovol/klipper/klippy/klippy.py /home/sovol/printer_data/config/printer.cfg -I /home/sovol/printer_data/comms/klippy.serial -l /home/sovol/printer_data/logs/klippy.log -a /home/sovol/printer_data/comms/klippy.sock"
EOF
cat > $H/printer_data/systemd/moonraker.env <<'EOF'
MOONRAKER_ARGS="/home/sovol/moonraker/moonraker/moonraker.py -d /home/sovol/printer_data"
EOF
printf '%s\n' klipper_mcu webcamd MoonCord KlipperScreen moonraker-telegram-bot moonraker-obico \
	sonar crowsnest octoeverywhere ratos-configurator > $H/printer_data/moonraker.asvc
chown -R sovol:sovol $H

log "Klipper ($KLIPPER_REF)"
as_sovol git clone -q -b "$KLIPPER_REF" "$KLIPPER_REPO" $H/klipper
as_sovol python3 -m venv $H/klippy-env
as_sovol $H/klippy-env/bin/pip install -q -r $IN/klippy-requirements.txt
as_sovol $H/klippy-env/bin/python -c "import sys; sys.path.insert(0, '$H/klipper/klippy'); import chelper; chelper.get_ffi()"
KLIPPER_VERSION=$(as_sovol git -C $H/klipper describe --always --tags --long --dirty)

log "MCU firmware ($KLIPPER_VERSION)"
# Built from the same tree as the host, so every board reports the host's version
# and sv06-mcu-update can tell when one needs flashing. A root-owned copy, so git
# can read the version.
apt-get install -y -q --no-install-recommends gcc-arm-none-eabi binutils-arm-none-eabi \
	libnewlib-arm-none-eabi >/dev/null
FW=/usr/local/share/sv06/firmware
mkdir -p $FW /usr/local/lib/sv06
build_fw() {    # build_fw <config> -> /tmp/kfw/out
	rm -rf /tmp/kfw && cp -r $H/klipper /tmp/kfw
	cp "$1" /tmp/kfw/.config
	make -C /tmp/kfw olddefconfig >/dev/null
	make -C /tmp/kfw -j"$(nproc)" >/tmp/kfw.log 2>&1 || { tail -30 /tmp/kfw.log; exit 1; }
	v=$(python3 -c 'import json; print(json.load(open("/tmp/kfw/out/klipper.dict"))["version"])')
	[ "$v" = "$KLIPPER_VERSION" ] || { echo "firmware reports $v, host is $KLIPPER_VERSION"; exit 1; }
}
for b in main toolhead; do
	build_fw $IN/mcu-$b.config
	install -m 644 /tmp/kfw/out/klipper.bin $FW/$b.bin
	install -m 644 /tmp/kfw/.config $FW/$b.config
	echo "$KLIPPER_VERSION" > $FW/$b.version
	echo "$b: $(stat -c %s $FW/$b.bin) bytes"
done
build_fw $IN/linux-mcu.config
install -m 755 /tmp/kfw/out/klipper.elf /usr/local/bin/klipper_mcu
rm -rf /tmp/kfw /tmp/kfw.log
apt-get purge -y -q gcc-arm-none-eabi binutils-arm-none-eabi libnewlib-arm-none-eabi >/dev/null
apt-get autoremove -y -q --purge >/dev/null
install -m 644 $IN/mksflash.py /usr/local/lib/sv06/mksflash.py

log "Moonraker ($MOONRAKER_REF)"
as_sovol git clone -q -b "$MOONRAKER_REF" "$MOONRAKER_REPO" $H/moonraker
as_sovol python3 -m venv $H/moonraker-env
as_sovol $H/moonraker-env/bin/pip install -q -r $H/moonraker/scripts/moonraker-requirements.txt

log Mainsail
as_sovol mkdir -p $H/mainsail
curl -fsSL -o /tmp/mainsail.zip "$MAINSAIL_URL"
as_sovol unzip -q /tmp/mainsail.zip -d $H/mainsail
rm /tmp/mainsail.zip
as_sovol git clone -q https://github.com/mainsail-crew/mainsail-config $H/mainsail-config
as_sovol ln -sf $H/mainsail-config/client.cfg $H/printer_data/config/mainsail.cfg
rm -f /etc/nginx/sites-enabled/default
ln -sf /etc/nginx/sites-available/mainsail /etc/nginx/sites-enabled/mainsail

log moonraker-timelapse
as_sovol git clone -q https://github.com/mainsail-crew/moonraker-timelapse $H/moonraker-timelapse
as_sovol ln -sf $H/moonraker-timelapse/component/timelapse.py $H/moonraker/moonraker/components/timelapse.py
as_sovol ln -sf $H/moonraker-timelapse/klipper_macro/timelapse.cfg $H/printer_data/config/timelapse.cfg
# keep moonraker's tree clean for its update manager
echo 'moonraker/components/timelapse.py' >> $H/moonraker/.git/info/exclude

log "moonraker-obico (not linked to an account)"
as_sovol git clone -q https://github.com/TheSpaghettiDetective/moonraker-obico $H/moonraker-obico
as_sovol python3 -m venv $H/moonraker-obico-env
as_sovol $H/moonraker-obico-env/bin/pip install -q -r $H/moonraker-obico/requirements.txt
# Sovol's printer.cfg includes these macros, so Klipper won't start without them
as_sovol ln -sf $H/moonraker-obico/include_cfgs/moonraker_obico_macros.cfg \
	$H/printer_data/config/moonraker_obico_macros.cfg
test -e $H/printer_data/config/moonraker_obico_macros.cfg

log crowsnest
# v5 is plain Python (no pip packages). Its installer pulls streamers from
# Mainsail's apt repo; Debian's own ustreamer (5.4) is too old, so build it into
# bin/ustreamer, which crowsnest searches before $PATH.
as_sovol git clone -q -b "$CROWSNEST_REF" https://github.com/mainsail-crew/crowsnest $H/crowsnest
as_sovol python3 -m venv $H/crowsnest-env
as_sovol git clone -q -b "$USTREAMER_REF" https://github.com/pikvm/ustreamer $H/crowsnest/bin/ustreamer
as_sovol make -C $H/crowsnest/bin/ustreamer -j"$(nproc)" >/dev/null
test -x $H/crowsnest/bin/ustreamer/ustreamer
echo "bin/" >> $H/crowsnest/.git/info/exclude
echo 'CROWSNEST_ARGS="-m crowsnest -c /home/sovol/printer_data/config/crowsnest.conf -l /home/sovol/printer_data/logs/crowsnest.log -s 5"' \
	> $H/printer_data/systemd/crowsnest.env
# Sovol's camera settings in v5's format
cat > $H/printer_data/config/crowsnest.conf <<'EOF'
[crowsnest]
log_level: verbose                      # quiet/verbose/debug
rollover_on_start: false                # back up and clear the log on every start
no_proxy: false

[cam 1]
mode: ustreamer
port: 8080                              # HTTP/MJPG stream/snapshot port
device: /dev/video0
resolution: 640x480                     # <width>x<height>
max_fps: 15
EOF
cat >> $H/printer_data/config/moonraker.conf <<'EOF'

[webcam sv06]
service: mjpegstreamer-adaptive
stream_url: /webcam/?action=stream
snapshot_url: /webcam/?action=snapshot
EOF
chown sovol:sovol $H/printer_data/systemd/crowsnest.env $H/printer_data/config/moonraker.conf \
	$H/printer_data/config/crowsnest.conf

log services
systemctl enable systemd-networkd systemd-resolved systemd-timesyncd wpa_supplicant@wlan0 \
	ssh sv06-ssh-keygen sv06-growroot avahi-daemon nginx \
	sv06-mcu-update sv06-mcu-id klipper-mcu klipper moonraker moonraker-obico makerbase-client \
	crowsnest >/dev/null 2>&1
systemctl disable wpa_supplicant >/dev/null 2>&1 || true
systemctl mask apt-daily.timer apt-daily-upgrade.timer >/dev/null 2>&1
systemctl mask getty@tty1 >/dev/null 2>&1    # the LCD belongs to the UI; log in over SSH or serial

log release manifest
git() { as_sovol git "$@"; }      # root can't read sovol's repos ("dubious ownership")
{
	echo "built=$(date -u +%Y-%m-%dT%H:%MZ)"
	echo "klipper=$(git -C $H/klipper rev-parse HEAD) ($KLIPPER_VERSION)"
	echo "moonraker=$(git -C $H/moonraker rev-parse HEAD)"
	echo "mainsail=$(cat $H/mainsail/.version 2>/dev/null || echo unknown)"
	echo "mainsail-config=$(git -C $H/mainsail-config rev-parse HEAD)"
	echo "moonraker-timelapse=$(git -C $H/moonraker-timelapse rev-parse HEAD)"
	echo "moonraker-obico=$(git -C $H/moonraker-obico rev-parse HEAD)"
	echo "crowsnest=$(git -C $H/crowsnest rev-parse HEAD) (ustreamer $USTREAMER_REF)"
	echo "kernel=$(ls /lib/modules)"
} > /etc/sv06-release
cat /etc/sv06-release

log cleanup
apt-get clean
rm -rf /var/lib/apt/lists/* $H/.cache /root/.cache /tmp/sv06
