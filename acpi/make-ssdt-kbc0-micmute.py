#!/usr/bin/env python3
"""Builds SSDT-KBC0-MicMute.aml for ThinkBook 16p 2025 G6 ADR (AMD \_SB.PCI0.LPC0.KBC0) without iasl.

Equivalent ASL:
DefinitionBlock ("", "SSDT", 2, "TBTB", "KBC0MUTE", 0x00001000)
{
    External (_SB_.PCI0.LPC0.KBC0, DeviceObj)
    Name (_SB.PCI0.LPC0.KBC0.RMCF, Package ()
    {
        "Keyboard", Package ()
        {
            "Custom ADB Map", Package ()
            {
                Package () {},
                "e057=5a",      // Lenovo mic-mute key (F4) -> F20, handled by ThinkBook Toolbox
            },
        },
    })
}
"""
import struct, sys

def pkglen(n_body):
    for extra in range(4):
        total = n_body + 1 + extra
        if extra == 0 and total < 0x40:
            return bytes([total])
        if extra > 0 and total < (1 << (4 + 8 * extra)):
            b = [(extra << 6) | (total & 0x0F)]
            v = total >> 4
            for _ in range(extra):
                b.append(v & 0xFF); v >>= 8
            return bytes(b)
    raise ValueError("too long")

def string(s): return b"\x0D" + s.encode() + b"\x00"
def package(*elems):
    body = bytes([len(elems)]) + b"".join(elems)
    return b"\x12" + pkglen(len(body)) + body

def namepath(*segs):
    assert all(len(s) == 4 for s in segs)
    return b"\\" + b"\x2F" + bytes([len(segs)]) + b"".join(s.encode() for s in segs)

pkg = package(
    string("Keyboard"),
    package(
        string("Custom ADB Map"),
        package(package(), string("e057=5a")),
    ),
)
body = b"\x08" + namepath("_SB_", "PCI0", "LPC0", "KBC0", "RMCF") + pkg

header = bytearray(36)
header[0:4] = b"SSDT"
struct.pack_into("<I", header, 4, 36 + len(body))
header[8] = 2
header[10:16] = b"TBTB\x00\x00"
header[16:24] = b"KBC0MUTE"
struct.pack_into("<I", header, 24, 0x1000)
header[28:32] = b"INTL"
struct.pack_into("<I", header, 32, 0x20200925)
table = bytearray(header + body)
table[9] = (-sum(table)) & 0xFF
assert sum(table) & 0xFF == 0
out_path = sys.argv[1] if len(sys.argv) > 1 else "SSDT-KBC0-MicMute.aml"
open(out_path, "wb").write(table)
print(f"wrote {len(table)} bytes -> {out_path}")
