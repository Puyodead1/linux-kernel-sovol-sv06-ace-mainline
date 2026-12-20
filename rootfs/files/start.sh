#!/bin/bash
# Started by makerbase-client.service, as on stock firmware (minus its apt cleanup lines).
echo "Start makerbase-client"
# Put the LCD's console into graphics mode (KDSETMODE, KD_GRAPHICS) so kernel or
# systemd text can't draw over the UI.
python3 -c 'import fcntl, os; fcntl.ioctl(os.open("/dev/tty1", os.O_RDWR), 0x4B3A, 1)' || true
exec /home/sovol/printer_data/build/mksclient
