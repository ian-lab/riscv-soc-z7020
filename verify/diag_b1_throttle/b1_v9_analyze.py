#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Analyze v9 forensics dumps (anchor snapshot#0 vs snapshot#1).

Usage: python3 b1_v9_analyze.py <dump_text_file> [<dump_text_file2>]

Parses xsdb forensics output sections:
  scalars  "name = addr:   VALUE" lines
  arrays   "--- NAME (n) ---" followed by "    ADDR:   VALUE" lines
Reports:
  - progress scalars (step/micro/chunk/bc/alive/self_delta)
  - PM_MICRO delta stats: nominal per-micro = 312500 iters x ~90 cyc ~= 28.1M
    cycles; counts micros at/near nominal vs short vs zero
  - KEY_HIST per-micro quadruples [0xF8000100, 0xF8000108, 0xF800010C(PLL_STATUS),
    0xF8000168]: transition list over completed micros (esp. PLL_STATUS bit0)
  - down-window delta between two dumps (micro index advance, cycle sums)
Py3.6 compat, ASCII output.
"""
import re
import sys

NOMINAL_MICRO_CYCLES = 312500 * 90  # ~28.125M; tolerance band below

def parse(text):
    scalars = {}
    arrays = {}
    cur = None
    for line in text.splitlines():
        m = re.match(r'^(\w+) = ([0-9A-Fa-f]{8}):\s+([0-9A-Fa-f]{8})', line.strip())
        if m:
            scalars[m.group(1)] = int(m.group(3), 16)
            continue
        m = re.match(r'^--- (\w+) \((\d+)\) ---', line.strip())
        if m:
            cur = m.group(1)
            arrays[cur] = []
            continue
        m = re.match(r'^\s+[0-9A-Fa-f]{4}:\s+([0-9A-Fa-f]{8})\s*$', line)
        if m and cur:
            arrays[cur].append(int(m.group(1), 16))
            continue
        if line.strip() == '' :
            pass
    return scalars, arrays

def report(tag, sc, ar):
    print("===== %s =====" % tag)
    keys = ['g_result','g_errs','g_pm_self_delta','g_hb_t0','g_mb_step',
            'g_mb_micro','g_mb_chunk','g_mb_bc','g_pmcc_alive','g_sctlr']
    for k in keys:
        if k in sc:
            print("  %-16s = 0x%08X (%d)" % (k, sc[k], sc[k]))
    pm = ar.get('PM_MICRO', [])
    nz = [v for v in pm if v != 0]
    full = sum(1 for v in nz if abs(v - NOMINAL_MICRO_CYCLES) < NOMINAL_MICRO_CYCLES * 0.25)
    short = len(nz) - full
    zeros = len(pm) - len(nz)
    print("  PM_MICRO: n=%d nonzero=%d nominal(+/-25%%)=%d short=%d zero=%d sum=0x%X"
          % (len(pm), len(nz), full, short, zeros, sum(pm)))
    if nz:
        print("           first_nz_idx=%d last_nz_idx=%d min=0x%X max=0x%X"
              % (next(i for i,v in enumerate(pm) if v), max(i for i,v in enumerate(pm) if v),
                 min(nz), max(nz)))
    kh = ar.get('KEY_HIST', [])
    if kh:
        nmicro = len(kh) // 4
        print("  KEY_HIST: micros_sampled=%d" % nmicro)
        prev = None
        trans = 0
        for i in range(nmicro):
            q = kh[i*4:(i+1)*4]
            sig = tuple(q)
            if prev is not None and sig != prev:
                trans += 1
                if trans <= 20:
                    print("    micro %3d changed: ctrl=0x%08X fdiv=0x%08X pll_status=0x%08X div=0x%08X"
                          % (i, q[0], q[1], q[2], q[3]))
            prev = sig
        print("    total_quadruple_transitions=%d" % trans)
        st = set(kh[i*4+2] for i in range(nmicro))
        print("    PLL_STATUS distinct values: %s" % ", ".join("0x%08X" % v for v in sorted(st)))
        c0 = set(kh[i*4+0] for i in range(nmicro))
        print("    ARMPLL_CTRL distinct: %s" % ", ".join("0x%08X" % v for v in sorted(c0)))
    ck = ar.get('CHUNK_KEY', [])
    if ck:
        nchunk = len(ck) // 4
        print("  CHUNK_KEY: chunks_sampled=%d" % nchunk)
        prev = None
        for i in range(nchunk):
            q = ck[i*4:(i+1)*4]
            mark = ''
            if prev is not None and tuple(q) != prev:
                mark = '  <-- CHANGED'
            print("    chunk %2d: ctrl=0x%08X fdiv=0x%08X pll_status=0x%08X div=0x%08X%s"
                  % (i, q[0], q[1], q[2], q[3], mark))
            prev = q
        st = set(ck[i*4+2] for i in range(nchunk))
        print("    PLL_STATUS distinct: %s" % ", ".join("0x%08X" % v for v in sorted(st)))
    win = ar.get('SLCR_WIN', [])
    if win:
        print("  SLCR_WIN(end-of-safety): %s" % " ".join("%08X" % v for v in win))

def main():
    if len(sys.argv) < 2:
        print("USAGE: b1_v9_analyze.py <dump1> [dump2]")
        sys.exit(1)
    dumps = []
    for p in sys.argv[1:]:
        with open(p, 'r') as f:
            dumps.append(f.read())
    parsed = [parse(t) for t in dumps]
    tags = ["SNAPSHOT#0" if i == 0 else ("SNAPSHOT#1" if i == 1 else "DUMP#%d" % i)
            for i in range(len(parsed))]
    for tag, (sc, ar) in zip(tags, parsed):
        report(tag, sc, ar)
    if len(parsed) == 2:
        s0, a0 = parsed[0]
        s1, a1 = parsed[1]
        m0 = s0.get('g_mb_micro', -1)
        m1 = s1.get('g_mb_micro', -1)
        print("===== DOWN-WINDOW DELTA =====")
        print("  micro advance: %d -> %d (delta %d of 96)" % (m0, m1, m1 - m0))
        d0 = sum(a0.get('PM_MICRO', []))
        d1 = sum(a1.get('PM_MICRO', []))
        print("  PM_MICRO cycle sum: 0x%X -> 0x%X (delta 0x%X = %d cycles)"
              % (d0, d1, d1 - d0, d1 - d0))
        if m1 > m0:
            print("  => progress DURING hw_server-down window: %d micros executed" % (m1 - m0))
        elif m1 == m0:
            print("  => NO progress during down window (frozen at micro %d)" % m0)

if __name__ == "__main__":
    main()