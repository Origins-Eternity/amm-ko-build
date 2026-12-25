#!/usr/bin/env python3
"""From a probe .ko (int rea_off_<field> = offsetof(struct task_struct, field);)
read the .data section and print each field's offset in hex."""
import struct, sys

d = open(sys.argv[1], 'rb').read()
shoff = struct.unpack_from('<Q', d, 0x28)[0]
shentsize, shnum, shstrndx = struct.unpack_from('<HHH', d, 0x3a)
sh = [struct.unpack_from('<IIQQQQIIQQ', d, shoff + i * shentsize) for i in range(shnum)]
shstr = sh[shstrndx]
strtab = d[shstr[4]:shstr[4] + shstr[5]]
sections = {strtab[s[0]:strtab.find(b'\0', s[0])].decode(): s for s in sh}
data = sections['.data']
raw = d[data[4]:data[4] + data[5]]
sym = sections['.symtab']
strs = d[sections['.strtab'][4]:sections['.strtab'][4] + sections['.strtab'][5]]
for i in range(sym[5] // 24):
    o = sym[4] + i * 24
    name = strs[struct.unpack_from('<I', d, o)[0]:]
    name = name[:name.find(b'\0')].decode()
    if not name.startswith('rea_off_'):
        continue
    val = struct.unpack_from('<Q', d, o + 8)[0]
    sz = struct.unpack_from('<Q', d, o + 16)[0]
    if sz == 4 and val + 4 <= len(raw):
        off = struct.unpack_from('<I', raw, val)[0]
        print(f'{name[8:]:24s} 0x{off:04x} ({off})')
