#!/usr/bin/env python3
"""Flash Klipper onto the SV06 ACE boards through their MKS bootloaders.

The bootloaders speak the protocol of Makerbase's hid-flash v2.4.2c
(/root/hid-flash on stock), which despite the name runs over a serial port:

    frame   A5 <type> <len_hi> <len_lo> <payload> <crc_hi> <crc_lo>
            crc = CRC-16/USB (0x8005 reflected, init FFFF, inverted) over type..payload
    basic   type 0, 01 00                     -> bootloader answers type 0
    start   type 1, 01 00 <size u32 BE>       -> type 1
    page    type 2, <index u32 BE> <len u16 BE> <up to 1024 bytes>
                                              -> type 2, payload[6]: 1 ok, 2 resend
    end     type 1, 02 01   (abort: 02 02, which leaves the board without firmware)

Getting there differs per board; both start from a running Klipper:

  toolhead  STM32F103 on USB. Klipper's reset command restarts it into the
            bootloader, which shows up as a 0483:5740 serial port for a few seconds.
            Opening that port in its first moments leaves the bootloader deaf, so
            wait 0.8 s after it appears.
  main      GD32F425 on the host's UART (/dev/ttyS1). After a reset the bootloader
            listens at 115200 for a moment only, and anything else it hears first
            (a second reset frame, a pause after its answer) leaves it deaf until a
            power cycle. So: one reset at the sequence number Klipper expects, switch
            to 115200, knock at once, and go straight on to the image.

Sovol's own update script runs hid-flash on a board that is still running Klipper,
which never reaches the bootloader.

Usage:
    mksflash.py identify PORT                  print the firmware version Klipper reports
    mksflash.py flash main IMAGE [--port /dev/ttyS1]
    mksflash.py flash toolhead IMAGE [--port /dev/serial/by-id/usb-Klipper_...]
    mksflash.py flash toolhead IMAGE --wait    board already in its bootloader (or
                                               about to be: plug it in)
"""
import argparse, json, sys, time, zlib
import serial
from serial.tools import list_ports

BL_VIDPID = (0x0483, 0x5740)
KLIPPER_BAUD = 250000
BL_BAUD = 115200

def log(*a):
    print(*a, flush=True)

# ---------------------------------------------------------------- Klipper protocol

def kcrc(buf):
    crc = 0xffff
    for d in buf:
        d ^= crc & 0xff
        d ^= (d & 0x0f) << 4
        crc = (((d << 8) | (crc >> 8)) ^ (d >> 4) ^ (d << 3)) & 0xffff
    return [crc >> 8, crc & 0xff]

def vlq(v):
    out = []
    if v >= 0xc000000 or v < -0x4000000: out.append((v >> 28) & 0x7f | 0x80)
    if v >= 0x180000 or v < -0x80000: out.append((v >> 21) & 0x7f | 0x80)
    if v >= 0x3000 or v < -0x1000: out.append((v >> 14) & 0x7f | 0x80)
    if v >= 0x60 or v < -0x20: out.append((v >> 7) & 0x7f | 0x80)
    out.append(v & 0x7f)
    return out

def parse_vlq(d, p):
    c = d[p]; p += 1
    v = c & 0x7f
    if (c & 0x60) == 0x60:
        v |= -0x20
    while c & 0x80:
        c = d[p]; p += 1
        v = (v << 7) | (c & 0x7f)
    return v, p

def kmsg(seq, payload):
    blk = [5 + len(payload), 0x10 | (seq & 0x0f)] + payload
    return bytes(blk + kcrc(blk) + [0x7e])

def kframes(buf):
    out = []
    while len(buf) >= 5:
        n = buf[0]
        if n < 5 or n > 64:
            buf = buf[1:]; continue
        if len(buf) < n:
            break
        blk = buf[:n]
        if blk[-1] == 0x7e and list(blk[-3:-1]) == kcrc(list(blk[:-3])):
            out.append((blk[1] & 0x0f, bytes(blk[2:-3]))); buf = buf[n:]
        else:
            buf = buf[1:]
    return out, buf

def identify(port, timeout=3.0):
    """Fetch a running Klipper MCU's data dictionary. Never touches 1200 baud."""
    s = serial.Serial(port, KLIPPER_BAUD, timeout=0.1)
    try:
        s.write(b"\x7e" * 8); time.sleep(0.1); s.reset_input_buffer()
        seq, data, rx = 0, b"", b""
        while True:
            s.write(kmsg(seq, [1] + vlq(len(data)) + [40])); seq += 1
            got, resend, t0 = None, False, time.time()
            while got is None and not resend and time.time() - t0 < timeout:
                rx += s.read(256)
                msgs, rx = kframes(rx)
                for mseq, m in msgs:
                    if not m:                      # ack/nak: carries the seq it expects
                        if mseq != seq & 0x0f:
                            seq = mseq; resend = True
                        continue
                    mid, p = parse_vlq(m, 0)
                    if mid != 0:
                        continue
                    off, p = parse_vlq(m, p)
                    if off == len(data):
                        got = m[p + 1:p + 1 + m[p]]
            if resend:
                continue
            if got is None:
                return None
            if not got:
                return json.loads(zlib.decompress(data))
            data += got
    finally:
        s.close()

# ------------------------------------------------------------- bootloader protocol

def crc16_usb(data):
    crc = 0xffff
    for b in data:
        crc ^= b
        for _ in range(8):
            crc = (crc >> 1) ^ 0xa001 if crc & 1 else crc >> 1
    return (~crc) & 0xffff

def frame(ftype, payload):
    body = bytes([ftype, len(payload) >> 8, len(payload) & 0xff]) + bytes(payload)
    c = crc16_usb(body)
    return b"\xa5" + body + bytes([c >> 8, c & 0xff])

HELLO = frame(0, [0x01, 0x00])

class FlashError(Exception):
    pass

class Link:
    def __init__(self, s):
        self.s, self.rx = s, b""

    def reply(self, timeout):
        """Next valid frame as (type, payload), skipping any text the bootloader prints."""
        end = time.time() + timeout
        while time.time() < end:
            self.rx += self.s.read(256)
            while True:
                i = self.rx.find(b"\xa5")
                if i < 0:
                    self.rx = b""; break
                self.rx = self.rx[i:]
                if len(self.rx) < 6:
                    break
                n = (self.rx[2] << 8) | self.rx[3]
                if len(self.rx) < n + 6:
                    break
                f, self.rx = self.rx[:n + 6], self.rx[n + 6:]
                if crc16_usb(f[1:n + 4]) == (f[n + 4] << 8 | f[n + 5]):
                    return f[1], f[4:n + 4]
                self.rx = f[1:] + self.rx          # bad CRC: resync after this A5
        return None

    def command(self, ftype, payload, want, timeout=5.0, tries=2):
        for _ in range(tries):
            self.s.write(frame(ftype, payload))
            r = self.reply(timeout)
            if r and r[0] == want:
                return r[1]
        raise FlashError(f"no answer to type {ftype} command")

    def knock(self, window, pace):
        t0 = time.time()
        while time.time() - t0 < window:
            self.s.write(HELLO)
            r = self.reply(pace)
            if r and r[0] == 0:
                return time.time() - t0
        return None

    def write_image(self, img, progress=True):
        n = len(img)
        self.command(1, [0x01, 0x00, n >> 24 & 0xff, n >> 16 & 0xff, n >> 8 & 0xff, n & 0xff], want=1)
        pages = (n + 1023) // 1024
        for i in range(pages):
            chunk = img[i * 1024:(i + 1) * 1024]
            payload = list(i.to_bytes(4, "big")) + [len(chunk) >> 8, len(chunk) & 0xff] + list(chunk)
            for _ in range(4):
                self.s.write(frame(2, payload))
                r = self.reply(10.0)
                if r and r[0] == 2 and len(r[1]) > 6 and r[1][6] == 1:
                    break
            else:
                raise FlashError(f"page {i} not accepted; the bootloader still holds, retry the flash")
            if progress and (i + 1 == pages or i % 8 == 7):
                log(f"  {(i + 1) * 100 // pages:3d}%  page {i + 1}/{pages}")
        self.command(1, [0x02, 0x01], want=1)

def check_image(img):
    if len(img) < 8 or not (0x08000000 <= int.from_bytes(img[4:8], "little") < 0x08100000):
        raise FlashError("doesn't look like an STM32 Klipper image (reset vector not in flash)")

def klipper_seq(s):
    """Ask a running Klipper which sequence number it expects (an empty message gets an ack)."""
    s.write(b"\x7e" * 4); time.sleep(0.1); s.reset_input_buffer()
    s.write(kmsg(0, [])); time.sleep(0.1)
    r = s.read(64)
    if len(r) < 5 or r[0] != 5 or r[4] != 0x7e:
        return None
    return r[1] & 0x0f

# ------------------------------------------------------------------------- boards

def flash_main(img, port="/dev/ttyS1"):
    check_image(img)
    d = identify(port)
    s = serial.Serial(port, BL_BAUD, timeout=0.05)
    link = Link(s)
    try:
        if d is None:
            # Not running Klipper: perhaps a bootloader left waiting by an
            # earlier, interrupted flash.
            log("no Klipper on", port, "- trying the bootloader directly")
            if link.knock(2.0, 0.1) is None:
                raise FlashError("neither Klipper nor the bootloader answers; "
                                 "power-cycle the printer and retry")
        else:
            log("running", d.get("version"))
            s.baudrate = KLIPPER_BAUD
            seq = klipper_seq(s)
            if seq is None:
                raise FlashError("Klipper didn't ack; not resetting")
            s.reset_input_buffer()
            s.write(kmsg(seq, vlq(d["commands"]["reset"]))); s.flush()
            s.baudrate = BL_BAUD
            t = link.knock(3.0, 0.03)
            if t is None:
                raise FlashError("bootloader didn't answer after the reset; "
                                 "power-cycle the printer and retry")
            log(f"bootloader answered {t:.2f}s after the reset")
        link.write_image(img)
    finally:
        s.close()

def find_usb(vidpid):
    for p in list_ports.comports():
        if (p.vid, p.pid) == vidpid:
            return p.device
    return None

def toolhead_port():
    for p in list_ports.comports():
        if p.vid == 0x1d50 and p.pid == 0x614e and "f103" in (p.product or "") + (p.description or ""):
            return p.device
    for p in list_ports.comports():
        if p.vid == 0x1d50 and p.pid == 0x614e:
            return p.device
    return None

def flash_toolhead(img, port=None, wait=None):
    check_image(img)
    if wait is None:
        port = port or toolhead_port()
        if port is None:
            raise FlashError("toolhead board not found")
        d = identify(port)
        if d is None:
            raise FlashError(f"no Klipper answer on {port}")
        log("running", d.get("version"))
        s = serial.Serial(port, KLIPPER_BAUD, timeout=0.1)
        seq = klipper_seq(s)
        if seq is None:
            s.close()
            raise FlashError("Klipper didn't ack; not resetting")
        try:
            s.write(kmsg(seq, vlq(d["commands"]["reset"]))); s.flush()
            s.close()
        except (serial.SerialException, OSError):
            pass                                   # the port vanished: it reset
        wait = 15.0
    end = time.time() + wait
    bl = None
    while time.time() < end and bl is None:
        bl = find_usb(BL_VIDPID)
        time.sleep(0.02)
    if bl is None:
        raise FlashError("toolhead bootloader port (0483:5740) didn't appear")
    log("bootloader on", bl)
    time.sleep(0.8)
    s = None
    for _ in range(50):
        try:
            s = serial.Serial(bl, BL_BAUD, timeout=0.05); break
        except (serial.SerialException, OSError):
            time.sleep(0.02)
    if s is None:
        raise FlashError(f"can't open {bl}")
    link = Link(s)
    try:
        time.sleep(0.3); s.reset_input_buffer()
        t = link.knock(6.0, 0.5)
        if t is None:
            raise FlashError("toolhead bootloader didn't answer; it will boot its old firmware, retry")
        link.write_image(img)
    finally:
        try:
            s.close()
        except Exception:
            pass

def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    a = sub.add_parser("identify"); a.add_argument("port")
    a = sub.add_parser("flash")
    a.add_argument("board", choices=["main", "toolhead"])
    a.add_argument("image")
    a.add_argument("--port")
    a.add_argument("--wait", type=float, nargs="?", const=120.0,
                   help="toolhead: wait this long for its bootloader port instead of resetting it")
    args = ap.parse_args()
    try:
        if args.cmd == "identify":
            d = identify(args.port)
            if d is None:
                sys.exit("no Klipper answer")
            print(d.get("version"))
            return
        img = open(args.image, "rb").read()
        if args.board == "main":
            flash_main(img, args.port or "/dev/ttyS1")
        else:
            flash_toolhead(img, args.port, args.wait)
        log("done")
    except FlashError as e:
        sys.exit(f"error: {e}")

if __name__ == "__main__":
    main()
