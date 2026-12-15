"""Pack a boot.img the SV06 ACE's vendor (Rockchip) U-Boot will load.

Format, as found in the factory image (KLP_IMG V002.4):
  * Android boot image header v0, page size 2048, no ramdisk, empty cmdline
    (U-Boot takes bootargs from the DTB's /chosen).
  * kernel = arm64 Image compressed as an LZ4 *frame* (magic 04 22 4d 18).
  * second = Rockchip "RSCE" resource image holding rk-kernel.dtb (+ optional logos),
    each entry carrying a SHA-1 of its content.
  * header id = SHA-1 over kernel, kernel_size, ramdisk, ramdisk_size, second, second_size.

Usage:
  python -I mkbootimg_rk.py --kernel Image.lz4 --dtb board.dtb [--logo logo.bmp --logo-kernel logo_kernel.bmp]
                            [--max-size 8388608] -o boot.img
  python -I mkbootimg_rk.py --selftest factory-boot.img     # rebuild it from its parts, compare
"""
import argparse
import hashlib
import struct
import sys

PAGE = 2048
BLK = 512
KERNEL_ADDR, RAMDISK_ADDR, SECOND_ADDR, TAGS_ADDR = 0x10008000, 0x0, 0x10F00000, 0x10000100
BOOT_PART_SIZE = 0x4000 * 512  # parameter.txt: 0x00004000@0x0000E800(boot)


def pad(b, n):
    return b + b"\0" * (-len(b) % n)


def make_rsce(entries):
    """entries: list of (name, bytes). Mirrors the factory layout exactly."""
    n = len(entries)
    hdr = b"RSCE" + struct.pack("<HHBBBBI", 0, 0, 1, 1, 1, 0, n)
    out = pad(hdr, BLK)
    table, body = b"", b""
    off = 1 + n  # header block + one block per entry
    for name, data in entries:
        nb = name.encode()
        if len(nb) >= 220:
            sys.exit(f"resource name too long: {name}")
        h = hashlib.sha1(data).digest()
        e = b"ENTR" + nb.ljust(220, b"\0") + h.ljust(32, b"\0") + struct.pack("<III", len(h), off, len(data))
        table += pad(e, BLK)
        body += pad(data, BLK)
        off += (len(data) + BLK - 1) // BLK
    return out + table + body


def parse_rsce(data):
    n = struct.unpack_from("<I", data, 12)[0]
    res = []
    for i in range(n):
        e = (1 + i) * BLK
        name = data[e + 4:e + 224].split(b"\0")[0].decode()
        _, off, size = struct.unpack_from("<III", data, e + 256)
        res.append((name, data[off * BLK:off * BLK + size]))
    return res


def make_bootimg(kernel, second):
    sha = hashlib.sha1()
    for blob in (kernel, b"", second):
        sha.update(blob)
        sha.update(struct.pack("<I", len(blob)))
    hdr = b"ANDROID!" + struct.pack("<10I", len(kernel), KERNEL_ADDR, 0, RAMDISK_ADDR, len(second),
                                    SECOND_ADDR, TAGS_ADDR, PAGE, 0, 0)
    hdr += b"\0" * 16          # name
    hdr += b"\0" * 512         # cmdline
    hdr += sha.digest().ljust(32, b"\0")
    hdr += b"\0" * 1024        # extra_cmdline
    return pad(hdr, PAGE) + pad(kernel, PAGE) + pad(second, PAGE)


def parse_bootimg(data):
    ksz, _, rsz, _, ssz = struct.unpack_from("<5I", data, 8)
    k_off = PAGE
    s_off = k_off + (ksz + PAGE - 1) // PAGE * PAGE + (rsz + PAGE - 1) // PAGE * PAGE
    return data[k_off:k_off + ksz], data[s_off:s_off + ssz]


def selftest(path):
    orig = open(path, "rb").read()
    kernel, second = parse_bootimg(orig)
    rebuilt_second = make_rsce(parse_rsce(second))
    # Rockchip's resource_tool leaves stack garbage in the unused tail of each 32-byte hash
    # field (after the 20-byte SHA-1); U-Boot only reads hash_size bytes. Ignore it.
    def norm(b):
        b = bytearray(b)
        for i in range(struct.unpack_from("<I", b, 12)[0]):
            e = (1 + i) * BLK
            b[e + 244:e + 256] = bytes(12)
        return bytes(b)
    rsce_ok = norm(rebuilt_second) == norm(second)
    print(f"RSCE: {'identical (ignoring hash padding)' if rsce_ok else 'DIFFERENT'} ({len(second)} bytes)")
    # Pack with the factory's own RSCE so the header id can be compared byte for byte.
    rebuilt = make_bootimg(kernel, second)
    same = orig[:len(rebuilt)] == rebuilt and not any(orig[len(rebuilt):])
    print(f"boot.img: {'identical' if same else 'DIFFERENT'} (rebuilt {len(rebuilt)}, factory {len(orig)}, "
          f"factory tail beyond rebuilt is {'all zero' if not any(orig[len(rebuilt):]) else 'NON-zero'})")
    if not same:
        for i, (a, b) in enumerate(zip(orig, rebuilt)):
            if a != b:
                print(f"  first difference at 0x{i:x}: factory {orig[i:i+16].hex()} rebuilt {rebuilt[i:i+16].hex()}")
                break
    return same and rsce_ok


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--selftest")
    ap.add_argument("--kernel")
    ap.add_argument("--dtb")
    ap.add_argument("--logo")
    ap.add_argument("--logo-kernel")
    ap.add_argument("--max-size", type=int, default=BOOT_PART_SIZE)
    ap.add_argument("-o", "--output")
    a = ap.parse_args()
    if a.selftest:
        sys.exit(0 if selftest(a.selftest) else 1)
    if not (a.kernel and a.dtb and a.output):
        ap.error("--kernel, --dtb and -o are required")
    kernel = open(a.kernel, "rb").read()
    if kernel[:4] != b"\x04\x22\x4d\x18":
        sys.exit("kernel is not an LZ4 frame (use: lz4 -9 Image Image.lz4)")
    dtb = open(a.dtb, "rb").read()
    if dtb[:4] != b"\xd0\x0d\xfe\xed":
        sys.exit("dtb is not a flattened device tree")
    entries = [("rk-kernel.dtb", dtb)]
    if a.logo:
        entries.append(("logo.bmp", open(a.logo, "rb").read()))
    if a.logo_kernel:
        entries.append(("logo_kernel.bmp", open(a.logo_kernel, "rb").read()))
    img = make_bootimg(kernel, make_rsce(entries))
    print(f"boot.img {len(img)} bytes ({len(img) * 100 // a.max_size}% of the {a.max_size} byte partition)")
    if len(img) > a.max_size:
        sys.exit("TOO BIG for the boot partition")
    open(a.output, "wb").write(img)


if __name__ == "__main__":
    main()
