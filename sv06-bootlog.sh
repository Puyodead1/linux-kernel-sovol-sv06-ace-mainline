#!/bin/sh
# SV06 ACE mainline bring-up logger. Install on the printer as /usr/local/sbin/sv06-bootlog:
#   sudo install -m 755 sv06-bootlog.sh /usr/local/sbin/sv06-bootlog
# The mainline DTB boots with init=/usr/local/sbin/sv06-bootlog. This runs as PID 1 before
# systemd, starts a background loop that saves the kernel log (which also gets systemd's
# messages via systemd.log_target=kmsg) to /root/mainline-boot/ every 5 s for 10 minutes,
# then execs the real init. Stock (5.10) never uses it; if it somehow does, it just execs init.

case "$(uname -r)" in
5.10.*) exec /sbin/init "$@" ;;
esac

mount -t proc proc /proc 2>/dev/null
mount -t sysfs sysfs /sys 2>/dev/null
D=/root/mainline-boot
mkdir -p "$D"
date > "$D/started.txt"
uname -a >> "$D/started.txt"

(
	n=0
	while [ "$n" -lt 120 ]; do
		dmesg > "$D/dmesg.txt" 2>&1
		cat /proc/cmdline > "$D/cmdline.txt"
		ps -eo pid,stat,etime,wchan:24,args > "$D/ps.txt" 2>&1
		timeout 3 systemctl list-jobs --no-pager > "$D/jobs.txt" 2>&1
		timeout 3 systemctl --failed --no-pager > "$D/failed.txt" 2>&1
		echo "$n $(cat /proc/uptime)" > "$D/heartbeat.txt"
		sync
		sleep 5
		n=$((n + 1))
	done
) </dev/null >/dev/null 2>&1 &

exec /sbin/init "$@"
