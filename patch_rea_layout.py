#!/usr/bin/env python3
"""Align ACK 5.10.236 task_struct with REA-AN00 (5.10.236-android12-9-g3f22bda13048).

REA 真机反汇编实测偏移与 ACK 默认头文件对比：
  pid/tgid/real_parent/group_leader/thread_group/thread_node: +0x30
  real_cred/cred/comm/fs:                                   +0x38
故在 pid 前补 48 字节 vendor 字段占位，在 ptracer_cred 前补 8 字节占位。
这两个 pad 不改变任何已有字段的相对顺序，仅复现厂商内核新增字段的净偏移。
"""
import sys

p = sys.argv[1]
s = open(p).read()
a = "\tpid_t\t\t\t\tpid;\n"
b = "\t/* Tracer's credentials at attach: */\n"
assert s.count(a) == 1, 'pid anchor not unique'
assert s.count(b) == 1, 'ptracer_cred anchor not unique'
s = s.replace(a, "\tunsigned char\t\t\trea_vendor_pad1[48];\n" + a, 1)
s = s.replace(b, "\tunsigned char\t\t\trea_vendor_pad2[8];\n" + b, 1)
open(p, 'w').write(s)
print('patched REA task_struct layout: +0x30 before pid, +0x8 before ptracer_cred')
