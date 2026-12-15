#!/usr/bin/env python3
"""Dump RK3308 GRF and CRU registers (read-only) plus the Wi-Fi SDIO bus state.

Run the same script under the vendor kernel and under mainline, then diff the two
outputs. Only always-clocked blocks are read (GRF, CRU), so it cannot hang the bus.

    sudo python3 regdump.py > regs-$(uname -r).txt
"""
import mmap
import os
import struct
import sys

REGIONS = [
    ("GRF", 0xFF000000, 0x1000),   # iomux, pull, drive, schmitt, SOC_CON, io-domain
    ("CRU", 0xFF500000, 0x600),    # PLLs, dividers, gates, SDMMC drive/sample phase
]


def dump(name, base, size, fd):
    m = mmap.mmap(fd, size, mmap.MAP_SHARED, mmap.PROT_READ, offset=base)
    try:
        for off in range(0, size, 4):
            (v,) = struct.unpack_from("<I", m, off)
            print(f"{name} 0x{base + off:08x} +0x{off:03x} = 0x{v:08x}")
    finally:
        m.close()


def main():
    print("# kernel", os.uname().release)
    fd = os.open("/dev/mem", os.O_RDONLY | os.O_SYNC)
    try:
        for r in REGIONS:
            dump(*r, fd)
    finally:
        os.close(fd)
    for p in ("/sys/kernel/debug/mmc1/ios", "/sys/kernel/debug/mmc0/ios"):
        if os.path.exists(p):
            print(f"# {p}")
            sys.stdout.write("".join("# " + l for l in open(p)))


if __name__ == "__main__":
    main()
