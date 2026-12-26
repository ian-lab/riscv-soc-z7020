#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Patch production FSBL main.c (v11 lineage) with the READY-broadcast tail.

Usage: python3 patch_fsbl_main_ready.py <path-to-main.c>   (in-place)

Adds the frozen protocol-v1 DDR_READY broadcast (docs/gp0_mailbox_protocol.md
§5) strictly AFTER the magic-number write / g_soc_start=1 point, so gate #1
(magic 0x600DCAFE -> phys 0x100000F0) timing is byte-identical. Settle budget:
12 x delay_loop(5M) ~= 60M iter * ~90 c/i ~= 5.4G cycles ~= 8.1 s @667 MHz
nominal (>=6 s wall-clock discipline retained, ~1.35x margin). Access
legality (§4): writes {00,04,08} only, reads {00,04,08,18} only; never touch
{0C,10,14} (cross-side write = SLVERR). No retry loop: failures freeze
step/chunk markers and mismatching rb* readbacks for OCM forensics.

Proven pattern: b1_patch_fsbl_main_v3.py (board FULL_HANDSHAKE_PASS).
Line-PREFIX regex insertions, exact-count asserts, atomic write. Py3.6 compat.
"""
import io
import os
import re
import sys

DEFINES_BLOCK = u"""
/* B2 READY broadcast (PS-side GP0 view; protocol frozen in docs §5 v1) */
#define MB_BASE_PS       0x40000000u   /* GP0 aperture segment SEG_gp0_mailbox */
#define MB_CMD_DDR_READY 0xC0DE0100u   /* PS_CMD: DDR ready broadcast code */
"""

GLOBALS_BLOCK = u"""volatile unsigned g_mb_bc       = 0;            /* 1=READY broadcast done */
volatile unsigned g_mb_seq_sent = 0;            /* seq value sent (v1: always 1) */
volatile unsigned g_mb_step     = 0;            /* 1..6 progress marker (see block) */
volatile unsigned g_mb_chunk    = 0;            /* settle chunks COMPLETED 1..12 */
volatile unsigned g_mb_rb_id    = 0xFFFFFFFFu;  /* MB_ID readback (expect 0x4D423100) */
volatile unsigned g_mb_rb0      = 0xFFFFFFFFu;  /* SEQ_W readback  (expect 1) */
volatile unsigned g_mb_rb1      = 0xFFFFFFFFu;  /* CMD readback    (expect 0xC0DE0100) */
volatile unsigned g_mb_rb2      = 0xFFFFFFFFu;  /* PAYLOAD readback(expect 0x00010000|ddr_ok) */
"""

BCAST_BLOCK = u"""
    /* ---- B2 READY broadcast (production tail; protocol v1 frozen, docs §5) ----
     * Settle budget: 12 x delay_loop(5M) ~= 60M iter * ~90 c/i ~= 5.4G cycles
     * ~= 8.1 s @667 MHz nominal (>=6 s wall-clock discipline, ~1.35x margin).
     * Access legality (§4): writes {00,04,08} only, reads {00,04,08,18} only;
     * never touch {0C,10,14} (cross-side write = SLVERR). Deterministic, no
     * retry loop: failures freeze step/chunk + mismatching rb* for forensics. */
    {
        int k;
        g_mb_step = 1;
        for (k = 0; k < 12; k++) {
            delay_loop(5000000u);
            g_mb_chunk = (unsigned)(k + 1);
        }
        g_mb_step = 2;                                  /* settle done */
        g_mb_rb_id = *(volatile unsigned *)(MB_BASE_PS + 0x18u);
        g_mb_step = 3;                                  /* MB_ID read done */
        *(volatile unsigned *)(MB_BASE_PS + 0x00u) = 1u;
        *(volatile unsigned *)(MB_BASE_PS + 0x04u) = MB_CMD_DDR_READY;
        *(volatile unsigned *)(MB_BASE_PS + 0x08u) =
            0x00010000u | ((errs == 0u) ? 1u : 0u);
        g_mb_step = 4;                                  /* writes issued */
        g_mb_rb0 = *(volatile unsigned *)(MB_BASE_PS + 0x00u);
        g_mb_rb1 = *(volatile unsigned *)(MB_BASE_PS + 0x04u);
        g_mb_rb2 = *(volatile unsigned *)(MB_BASE_PS + 0x08u);
        g_mb_step = 5;                                  /* readbacks done */
        g_mb_seq_sent = 1u;
        g_mb_bc = 1u;
        g_mb_step = 6;                                  /* complete */
    }
"""

def patch_line_after(src_lines, pattern, block, what):
    rx = re.compile(pattern)
    hits = [i for i, ln in enumerate(src_lines) if rx.match(ln)]
    if len(hits) != 1:
        print("ANCHOR_MISMATCH %s count=%d" % (what, len(hits)))
        sys.exit(1)
    idx = hits[0]
    src_lines[idx + 1:idx + 1] = block.splitlines(True)
    return idx

def main():
    if len(sys.argv) != 2:
        print("USAGE: patch_fsbl_main_ready.py <main.c>")
        sys.exit(1)
    path = sys.argv[1]
    with io.open(path, "r", encoding="utf-8") as f:
        lines = f.read().splitlines(True)

    joined = u"".join(lines)
    if u"MB_CMD_DDR_READY" in joined:
        print("ALREADY_PATCHED %s" % path)
        sys.exit(1)

    patch_line_after(lines, r'^\s*g_soc_start = 1;', BCAST_BLOCK, "soc_start_assign")
    patch_line_after(lines, r'^volatile unsigned g_soc_start', GLOBALS_BLOCK, "globals")
    patch_line_after(lines, r'^#define T2', DEFINES_BLOCK, "defines_T2")

    out = u"".join(lines)
    tmp = path + u".tmp_b2ready"
    with io.open(tmp, "w", encoding="utf-8") as f:
        f.write(out)
    os.rename(tmp, path)
    print("FSBL_MAIN_PATCHED_READY")

if __name__ == "__main__":
    main()