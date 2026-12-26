#!/usr/bin/env python3
"""gen_cnn_tb_hex_fashion.py - P8 Fashion-MNIST 黄金数据生成器

生成 tb/accel/golden_fashion/*.hex（供 tb_cnn.v 在 +define+FASHION_MODEL 下 $readmemh）：
  * weights_blob.hex : fashion 权重 blob（布局同 docs/P6_CNN_PLAN.md §3.3，共 9,200 字节）
  * test_px.hex      : cnn_test_f.h 的 10 张自测图原始像素（消费端负责 >>1 预移位，同固件纪律）
  * golden_logits.hex: 100 个 int32 —— FASHION_MODEL RTL 算术的逐位模拟输出
                       （截断输入 px>>1、移位 9/7/7/2、舍入右移、conv 钳位 [0,127]、FC 不钳位）

溯源锚点（脚本内断言，失败即退出）：
  A. T9 以旧硬件配置 (9/9/7/2) 模拟 == 2026-12-13 板级实测 logits
     （根因证据：rv_cnn SH_C2 硬编码 9 对 fashion 应为 7，见 P8 会话记录）
  B. 正确配置 (9/7/7/2) 模拟 argmax == cnn_test_label，10/10

用法：python3 scripts/gen_cnn_tb_hex_fashion.py [repo_root]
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
wsrc = open(os.path.join(app_dir, "cnn_weights_f.h"), encoding="utf-8").read()
tsrc = open(os.path.join(app_dir, "cnn_test_f.h"), encoding="utf-8").read()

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

qw1, qw2, qw3 = w1, w2, w3
qb1, qb2, qb3 = b1, b2, b3

# ---- 权重 blob（布局偏移与 rv_cnn.v localparam 严格一致，同 MNIST 生成器）----
blob = bytearray()
blob += bytes(v & 0xFF for v in w1)                                  # 0x0000, 72 B
blob += b"".join(struct.pack("<i", v) for v in b1)                   # 0x0048, 32 B
blob += bytes(v & 0xFF for v in w2)                                  # 0x0068, 1152 B
blob += b"".join(struct.pack("<i", v) for v in b2)                   # 0x04E8, 64 B
blob += bytes(v & 0xFF for v in w3)                                  # 0x0528, 7840 B
blob += b"".join(struct.pack("<i", v) for v in b3)                   # 0x23C8, 40 B
if len(blob) != 9200:
    die("blob length %d != 9200" % len(blob))


def rnd_shift(acc, s):
    """舍入右移：(acc + 2^(s-1)) >> s，算术移位向下取整（同 Verilog >>> 与固件/Python 参考纪律）"""
    return (acc + (1 << (s - 1))) >> s


def sim(px_flat, sh_c1, sh_c2, sh_c3, sh_p=2, rnd_in=False):
    """rv_cnn FASHION_MODEL 数据通路的逐位 Python 模拟（单图）。
    rnd_in=True 时输入预移位为舍入 ((v+1)>>1)；固件/TB 纪律为截断 (v>>1)。"""
    x = [((v + 1) >> 1) if rnd_in else (v >> 1) for v in px_flat]
    xp = [[0] * 30 for _ in range(30)]
    for y in range(28):
        for xx in range(28):
            xp[y + 1][xx + 1] = x[y * 28 + xx]
    a1 = []
    for f in range(8):
        plane = []
        for oy in range(28):
            row = []
            for ox in range(28):
                acc = qb1[f]
                for ky in range(3):
                    for kx in range(3):
                        acc += qw1[f * 9 + ky * 3 + kx] * xp[oy + ky][ox + kx]
                row.append(max(0, min(127, rnd_shift(acc, sh_c1))))
            plane.append(row)
        a1.append(plane)
    p1 = []
    for f in range(8):
        pl = []
        for oy in range(14):
            row = []
            for ox in range(14):
                ssum = sum(a1[f][2 * oy + dy][2 * ox + dx] for dy in (0, 1) for dx in (0, 1))
                row.append(rnd_shift(ssum, sh_p))
            pl.append(row)
        p1.append(pl)
    p1p = [[[0] * 16 for _ in range(16)] for _ in range(8)]
    for c in range(8):
        for y in range(14):
            for xx in range(14):
                p1p[c][y + 1][xx + 1] = p1[c][y][xx]
    a2 = []
    for f in range(16):
        plane = []
        for oy in range(14):
            row = []
            for ox in range(14):
                acc = qb2[f]
                base = f * 72
                for c in range(8):
                    for ky in range(3):
                        for kx in range(3):
                            acc += qw2[base + (c * 3 + ky) * 3 + kx] * p1p[c][oy + ky][ox + kx]
                row.append(max(0, min(127, rnd_shift(acc, sh_c2))))
            plane.append(row)
        a2.append(plane)
    p2 = []
    for f in range(16):
        pl = []
        for oy in range(7):
            row = []
            for ox in range(7):
                ssum = sum(a2[f][2 * oy + dy][2 * ox + dx] for dy in (0, 1) for dx in (0, 1))
                row.append(rnd_shift(ssum, sh_p))
            pl.append(row)
        p2.append(pl)
    vec = [p2[f][y][xx] for f in range(16) for y in range(7) for xx in range(7)]
    logits = []
    for f in range(10):
        acc = qb3[f]
        base = f * 784
        for i in range(784):
            acc += qw3[base + i] * vec[i]
        logits.append(rnd_shift(acc, sh_c3))
    return logits


# ---- 锚点 A：旧硬件配置 (9/9/7/2) 复现 2026-12-13 板级 T9 实测 ----
BOARD_T9_HWCFG = [-12, -16, 2, -20, 2, -30, 0, -40, -16, -34]
t9_hwcfg = sim(px[9 * 784:10 * 784], 9, 9, 7, 2)
if t9_hwcfg != BOARD_T9_HWCFG:
    die("anchor A failed: HW-config sim %s != board capture %s" % (t9_hwcfg, BOARD_T9_HWCFG))
print("OK anchor A: HW-config sim == board T9 capture (bit-exact)")

# ---- 黄金 logits：FASHION_MODEL 语义 (9/7/7/2, 截断输入) ----
gold = []
maxdev_ref = 0
for i in range(10):
    lg = sim(px[i * 784:(i + 1) * 784], 9, 7, 7, 2)
    am = lg.index(max(lg))
    if am != lab[i]:
        die("anchor B failed: vec %d argmax=%d label=%d logits=%s" % (i, am, lab[i], lg))
    gold.extend(lg)
    for k in range(10):
        maxdev_ref = max(maxdev_ref, abs(lg[k] - pyref[i * 10 + k]))
print("OK anchor B: correct-shift argmax == labels (10/10)")
print("INFO: truncated-input sim vs header reference (rounded input) max deviation = %d" % maxdev_ref)

# ---- 输出 ----
out_dir = os.path.normpath(os.path.join(repo, "tb/accel/golden_fashion"))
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
print("OK: out dir =", out_dir)
