#!/usr/bin/env python3
# bin2hex.py - 把裸二进制转成 $readmemh 可用的 32 位小端字列表
#
# 用法: bin2hex.py <input.bin> <output.hex> [pad_words]
#   pad_words 把输出补齐到固定字数（BRAM 深度），避免仿真中读到 X
import sys

src = sys.argv[1]
dst = sys.argv[2]
pad = int(sys.argv[3]) if len(sys.argv) > 3 else 0

data = bytearray(open(src, 'rb').read())
while len(data) % 4:
    data.append(0)

words = []
for i in range(0, len(data), 4):
    words.append(data[i] | (data[i+1] << 8) | (data[i+2] << 16) | (data[i+3] << 24))

if pad and pad > len(words):
    words.extend([0] * (pad - len(words)))

with open(dst, 'w') as f:
    for w in words:
        f.write('%08x\n' % w)

print('words=%d (pad=%d) -> %s' % (len(words), pad, dst))
