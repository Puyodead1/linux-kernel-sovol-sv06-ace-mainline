#!/usr/bin/env python3
"""RK3308: show / clear GRF_SOC_CON13 bit 12 ("uart2 auto switching").

With the bit set, SDMMC D2/D3 are switched to UART2 m1 while no SD card is
detected; SDIO Wi-Fi has no card detect, so 4-bit data transfers fail.
The Rockchip BSP clears it at boot (drivers/soc/rockchip/grf.c).

  sudo python3 uart2sw.py           # show
  sudo python3 uart2sw.py --clear   # clear (write-masked, other bits untouched)
"""
import mmap, os, struct, sys

GRF = 0xFF000000
SOC_CON13 = 0x608

fd = os.open("/dev/mem", os.O_RDWR | os.O_SYNC)
m = mmap.mmap(fd, 0x1000, mmap.MAP_SHARED, mmap.PROT_READ | mmap.PROT_WRITE, offset=GRF)

def rd():
    return struct.unpack_from("<I", m, SOC_CON13)[0]

v = rd()
print(f"GRF_SOC_CON13 = {v:#010x}  uart2 auto switching = {(v >> 12) & 1}")
if "--clear" in sys.argv:
    struct.pack_into("<I", m, SOC_CON13, 1 << (12 + 16))  # mask bit 28, value bit 12 = 0
    v = rd()
    print(f"GRF_SOC_CON13 = {v:#010x}  uart2 auto switching = {(v >> 12) & 1}")
