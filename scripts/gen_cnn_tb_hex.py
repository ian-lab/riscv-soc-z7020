#!/usr/bin/env python3
"""gen_cnn_tb_hex.py - P6 硬件 CNN 验证黄金数据生成器

从仓库现有资产解析并生成 tb/accel/golden/*.hex（供 tb_cnn.v $readmemh）：
  * weights_blob.hex : 权重 blob（按 docs/P6_CNN_PLAN.md §3.3 布局拼接，
                       int8 原样、int32 bias 小端），共 9,200 字节
  * test_px.hex      : 10 张 MNIST 测试图原始像素（7,840 字节；消费端负责 >>1 预移位）
  * golden_logits.hex: 100 个 int32 —— 取 P8b 板级实测 SW 输出
                       （docs/cnn_mnist_fpga.md §3），HW 复刻同一算法/顺序/舍入，
                       预期逐位一致；并与 cnn_test.h 的 Python 参考交叉校验（±1 纪律）

用法：python3 scripts/gen_cnn_tb_hex.py [repo_root]
"""
import re, struct, sys, os


def die(msg):
    print("ERROR: " + msg)
    sys.exit(1)


def split_top(body):
    """按深度 0 的逗号切分"""
    parts, depth, cur = [], 0, ""
    for ch in body:
        if ch == "{":
            depth += 1
            cur += ch
        elif ch == "}":
            depth -= 1
            cur += ch
        elif ch == "," and depth == 0:
            parts.append(cur)
            cur = ""
        else:
            cur += ch
    if cur.strip():
        parts.append(cur)
    return parts


def grab(text, name):
    """解析 static const T name[..][..] = {...}; 返回扁平整数列表"""
    pat = re.escape(name) + r"\s*\[[^\]]*\]\s*(?:\[[^\]]*\])?\s*=\s*\{"
    m = re.search(pat, text)
    if not m:
        die("cannot find declaration of " + name)
    i = text.index("{", m.start())
    depth = 0
    j = i
    while j < len(text):
        if text[j] == "{":
            depth += 1
        elif text[j] == "}":
            depth -= 1
            if depth == 0:
                break
        j += 1
    else:
        die("unbalanced braces for " + name)
    vals = []
    for p in split_top(text[i + 1:j]):
        q = p.strip()
        if q.startswith("{"):
            vals.extend(int(v.strip(), 0) for v in q[1:-1].split(",") if v.strip())
        else:
            vals.append(int(q, 0))
    return vals


repo = sys.argv[1] if len(sys.argv) > 1 else os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
app_dir = os.path.join(repo, "sw/apps")
wh_path = os.path.join(app_dir, "cnn_weights.h")
th_path = os.path.join(app_dir, "cnn_test.h")
doc_path = os.path.join(repo, "docs", "cnn_mnist_fpga.md")

wsrc = open(wh_path, encoding="utf-8").read()
tsrc = open(th_path, encoding="utf-8").read()
dsrc = open(doc_path, encoding="utf-8").read()

w1 = grab(wsrc, "cnn_w1"); b1 = grab(wsrc, "cnn_b1")
w2 = grab(wsrc, "cnn_w2"); b2 = grab(wsrc, "cnn_b2")
w3 = grab(wsrc, "cnn_w3"); b3 = grab(wsrc, "cnn_b3")
px = grab(tsrc, "cnn_test_px")
lab = grab(tsrc, "cnn_test_label")
pyref = grab(tsrc, "cnn_test_logits")

for name, arr, n in [("cnn_w1", w1, 72), ("cnn_b1", b1, 8), ("cnn_w2", w2, 1152),
                     ("cnn_b2", b2, 16), ("cnn_w3", w3, 7840), ("cnn_b3", b3, 10),
                     ("cnn_test_px", px, 7840), ("cnn_test_label", lab, 10),
                     ("cnn_test_logits", pyref, 100)]:
    if len(arr) != n:
        die("%s parsed %d values, expected %d" % (name, len(arr), n))

# ---- 权重 blob（布局偏移与 rv_cnn.v localparam 严格一致）----
blob = bytearray()
blob += bytes(v & 0xFF for v in w1)                                  # 0x0000, 72 B
blob += b"".join(struct.pack("<i", v) for v in b1)                   # 0x0048, 32 B
blob += bytes(v & 0xFF for v in w2)                                  # 0x0068, 1152 B
blob += b"".join(struct.pack("<i", v) for v in b2)                   # 0x04E8, 64 B
blob += bytes(v & 0xFF for v in w3)                                  # 0x0528, 7840 B
blob += b"".join(struct.pack("<i", v) for v in b3)                   # 0x23C8, 40 B
if len(blob) != 9200:
    die("blob length %d != 9200" % len(blob))
assert 0x48 == 72 and 0x48 + 32 == 0x68 and 0x68 + 1152 == 0x4E8
assert 0x4E8 + 64 == 0x528 and 0x528 + 7840 == 0x23C8 and 0x23C8 + 40 == 9200

# ---- 板级黄金 logits：解析 docs §3 的 case 行 ----
rows = re.findall(r"case\s+(\d+):\s*label=(\d+)\s+pred=(\d+)\s+\S+\s*\|\s*logits=([-\d ]+)", dsrc)
if len(rows) != 10:
    die("doc board-logits rows parsed %d, expected 10" % len(rows))
gold = []
maxdev = 0
for r_i, (ci, cl, cp, lg) in enumerate(rows):
    if int(ci) != r_i or int(cl) != lab[r_i] or int(cp) != int(cl):
        die("doc row %d inconsistent: idx=%s label=%s pred=%s" % (r_i, ci, cl, cp))
    vals = [int(v) for v in lg.split()]
    if len(vals) != 10:
        die("doc row %d has %d logits" % (r_i, len(vals)))
    gold.extend(vals)
    for k in range(10):
        maxdev = max(maxdev, abs(vals[k] - pyref[r_i * 10 + k]))
if maxdev > 1:
    die("board-vs-python max deviation %d > 1 (unexpected)" % maxdev)

# ---- 输出 ----
out_dir = os.path.normpath(os.path.join(repo, "tb/accel/golden"))
os.makedirs(out_dir, exist_ok=True)

with open(os.path.join(out_dir, "weights_blob.hex"), "w", encoding="utf-8") as f:
    for b in blob:
        f.write("%02X\n" % b)
with open(os.path.join(out_dir, "test_px.hex"), "w", encoding="utf-8") as f:
    for p in px:
        f.write("%02X\n" % p)
with open(os.path.join(out_dir, "golden_logits.hex"), "w", encoding="utf-8") as f:
    for v in gold:
        f.write("%08X\n" % (v & 0xFFFFFFFF))

print("OK: weights_blob.hex=9200B test_px.hex=7840B golden_logits.hex=100x i32")
print("OK: board-vs-python max logit deviation = %d (<=1 discipline)" % maxdev)
print("OK: out dir =", out_dir)
