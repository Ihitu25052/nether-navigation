"""An empty ARM ELF whose entry point (0x10000201, the app's vector table) gives GDB a return address for `call`
on the QEMU watch. Usage: python make_dummy_elf.py dummy.elf"""
import struct, sys
eh = b'\x7fELF' + bytes([1, 1, 1, 0]) + bytes(8)
eh += struct.pack('<HHIIIIIHHHHHH', 2, 40, 1, 0x10000201, 52, 0, 0x05000400, 52, 32, 1, 40, 0, 0)
ph = struct.pack('<IIIIIIII', 1, 0, 0x10000000, 0x10000000, 0, 0, 5, 4)
open(sys.argv[1], 'wb').write(eh + ph)
