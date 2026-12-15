#!/usr/bin/env python3
"""RK3308 VOP: show / flip the RGB pixel-clock polarity (DSP_CTRL0 bit 1).

Mainline's rockchip VOP driver always sets rgb_dclk_pol = 1 and ignores the panel's
pixelclk-active. If the panel latches data on the wrong edge, 1-pixel detail (text,
thin lines) breaks up while large shapes look fine. Flip it live to compare.

  sudo python3 vopdclk.py           # show
  sudo python3 vopdclk.py --flip    # invert, applied at the next frame
"""
import mmap, os, struct, sys

VOP = 0xFF2E0000
REG_CFG_DONE = 0x000
DSP_CTRL0 = 0x020

fd = os.open("/dev/mem", os.O_RDWR | os.O_SYNC)
m = mmap.mmap(fd, 0x1000, mmap.MAP_SHARED, mmap.PROT_READ | mmap.PROT_WRITE, offset=VOP)
rd = lambda o: struct.unpack_from("<I", m, o)[0]
wr = lambda o, v: struct.pack_into("<I", m, o, v)

v = rd(DSP_CTRL0)
print(f"DSP_CTRL0 = {v:#010x}  rgb_en={v & 1} rgb_dclk_pol={(v >> 1) & 1} rgb_pin_pol={(v >> 2) & 7:#x}")
if "--flip" in sys.argv:
    wr(DSP_CTRL0, v ^ 0x2)
    wr(REG_CFG_DONE, 1)
    v = rd(DSP_CTRL0)
    print(f"DSP_CTRL0 = {v:#010x}  rgb_dclk_pol={(v >> 1) & 1}")
