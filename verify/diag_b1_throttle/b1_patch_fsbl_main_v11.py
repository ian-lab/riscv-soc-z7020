#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Patch v11-lineage FSBL main.c with B1 v11 DIAGNOSTIC block.

Usage: python3 b1_patch_fsbl_main_v11.py <path-to-main.c>

v11 = v9 + per-instrumented-chunk SLCR key sampling:
  - Safety phase: 96 micro-chunks x 312,500 iters, per-micro PMCCNTR delta
    (g_pm_micro[]) + 4 key SLCR regs (g_key_hist[m*4+r]: 0xF8000100 CTRL,
    0xF8000108 FDIV, 0xF800010C PLL_STATUS, 0xF8000168 DIV).
  - NEW: instrumented chunk loop also samples the same 4 keys per chunk into
    g_chunk_key[k*4+r] (48 words) -> register evidence covers the whole run,
    not just the first ~4.2 s of safety micros.
  - Full 17-reg window once at end of safety; telemetry/broadcast tail as v9.
Line-PREFIX regex insertions, exact-count asserts, atomic write. Py3.6 compat.
"""
import io
import os
import re
import sys

DEFINES_BLOCK = u"""
/* B1 READY broadcast (PS-side GP0 view; protocol frozen in docs §5 v1) */
#define MB_BASE_PS       0x40000000u   /* GP0 aperture segment SEG_gp0_mailbox */
#define MB_CMD_DDR_READY 0xC0DE0100u   /* PS_CMD: DDR ready broadcast code */
#define MB_CMD_DIAG_BASE 0xC0DE0200u   /* PS_CMD: per-chunk telemetry doorbell */
#define SLCR_WIN_N       17u           /* full-window regs @ 0xF8000100..0x140 */
#define SLCR_MICRO_N     96            /* micro-chunks in safety phase */
"""

GLOBALS_BLOCK = u"""volatile unsigned g_mb_bc       = 0;            /* 1=READY broadcast done (B1) */
volatile unsigned g_mb_seq_sent = 0;            /* seq value sent (v1: always 1) */
volatile unsigned g_mb_step     = 0;            /* 1..7 progress marker */
volatile unsigned g_mb_chunk    = 0;            /* instrumented chunks completed 1..12 */
volatile unsigned g_mb_micro    = 0;            /* safety micro-chunks completed 0..96 */
volatile unsigned g_pmcc_alive  = 0;            /* 1=PMCCNTR alive after arm */
volatile unsigned g_pmnc_r0     = 0xFFFFFFFFu;  /* PMNC read before enable writes */
volatile unsigned g_pmnc_r1     = 0xFFFFFFFFu;  /* PMNC readback after arm */
volatile unsigned g_pmcntr_raw  = 0xFFFFFFFFu;  /* raw PMCNTR sample (self-check gap) */
volatile unsigned g_pm_self_delta = 0xFFFFFFFFu;/* self-check counter delta */
volatile unsigned g_hb_t0       = 0xFFFFFFFFu;  /* first HB sample (post safety settle) */
volatile unsigned g_chunk_hb[12];               /* absolute HB stamp after each chunk */
volatile unsigned g_chunk_dt[12];               /* HB delta since previous stamp */
volatile unsigned g_chunk_pm[12];               /* PMCCNTR delta per chunk (cycles) */
volatile unsigned g_chunk_gpl[12];              /* unused (kept for layout) */
volatile unsigned g_chunk_key[48];              /* NEW: 4 key SLCR regs per chunk */
volatile unsigned g_pm_micro[96];               /* PMCCNTR delta per safety micro */
volatile unsigned g_key_hist[384];              /* per-micro SLCR key samples (96x4) */
volatile unsigned g_slcr_win[17];               /* full window once, end of safety */
volatile unsigned g_slcr_108    = 0xFFFFFFFFu;  /* early readback 0xF8000108 */
volatile unsigned g_slcr_168    = 0xFFFFFFFFu;  /* early readback 0xF8000168 */
volatile unsigned g_slcr_170    = 0xFFFFFFFFu;  /* early readback 0xF8000170 */
volatile unsigned g_slcr_l108   = 0xFFFFFFFFu;  /* late readback 0xF8000108 */
volatile unsigned g_slcr_l168   = 0xFFFFFFFFu;  /* late readback 0xF8000168 */
volatile unsigned g_slcr_l170   = 0xFFFFFFFFu;  /* late readback 0xF8000170 */
volatile unsigned g_sctlr       = 0xFFFFFFFFu;  /* CP15 c0 captured at probe time */
volatile unsigned g_mb_rb_id    = 0xFFFFFFFFu;  /* MB_ID readback (expect 0x4D423100) */
volatile unsigned g_mb_rb0      = 0xFFFFFFFFu;  /* SEQ_W readback  (expect 1) */
volatile unsigned g_mb_rb1      = 0xFFFFFFFFu;  /* CMD readback    (expect 0xC0DE0100) */
volatile unsigned g_mb_rb2      = 0xFFFFFFFFu;  /* PAYLOAD readback(expect 0x00010000|ddr_ok) */
"""

BCAST_BLOCK = u"""
    /* ---- B1 v11 DIAGNOSTIC block (micro + per-chunk PLL forensics) ---- */
    {
        int k, r, m;
        unsigned sc, pmnc, pma, pmb, pm_prev, hb_prev, hb_now, dt;
        /* PMCCNTR arm (v7+ sequence: E|C bits + CNTENSSET bit31) */
        __asm__ volatile ("mrc p15, 0, %0, c9, c12, 0" : "=r" (pmnc));
        g_pmnc_r0 = pmnc;
        pmnc |= (1u << 0) | (1u << 2);
        __asm__ volatile ("mcr p15, 0, %0, c9, c12, 0" :: "r" (pmnc));
        __asm__ volatile ("mcr p15, 0, %0, c9, c12, 1" :: "r" (1u << 31));
        __asm__ volatile ("mrc p15, 0, %0, c9, c12, 0" : "=r" (pmnc));
        g_pmnc_r1 = pmnc;
        __asm__ volatile ("mrc p15, 0, %0, c9, c13, 0" : "=r" (pma));
        delay_loop(100000u);
        __asm__ volatile ("mrc p15, 0, %0, c9, c13, 0" : "=r" (pmb));
        g_pmcntr_raw = pmb;
        g_pm_self_delta = pmb - pma;
        g_pmcc_alive = (pmb != pma) ? 1u : 0u;
        pm_prev = pmb;

        g_mb_step = 1;
        for (m = 0; m < (int)SLCR_MICRO_N; m++) {   /* safety: 96 x 312.5K */
            delay_loop(312500u);
            __asm__ volatile ("mrc p15, 0, %0, c9, c13, 0" : "=r" (pma));
            g_pm_micro[m] = pma - pm_prev;
            pm_prev = pma;
            g_key_hist[m * 4 + 0] = *(volatile unsigned *)0xF8000100u;
            g_key_hist[m * 4 + 1] = *(volatile unsigned *)0xF8000108u;
            g_key_hist[m * 4 + 2] = *(volatile unsigned *)0xF800010Cu;
            g_key_hist[m * 4 + 3] = *(volatile unsigned *)0xF8000168u;
            g_mb_micro = (unsigned)(m + 1);
        }
        for (r = 0; r < (int)SLCR_WIN_N; r++)       /* full window once */
            g_slcr_win[r] = *(volatile unsigned *)(0xF8000100u + 4u * (unsigned)r);
        g_mb_step = 2;
        g_hb_t0 = *(volatile unsigned *)(MB_BASE_PS + 0x1Cu);
        g_slcr_108 = *(volatile unsigned *)0xF8000108u;
        g_slcr_168 = *(volatile unsigned *)0xF8000168u;
        g_slcr_170 = *(volatile unsigned *)0xF8000170u;
        __asm__ volatile ("mrc p15, 0, %0, c1, c0, 0" : "=r" (sc));
        g_sctlr = sc;
        hb_prev = g_hb_t0;
        for (k = 0; k < 12; k++) {
            delay_loop(5000000u);
            __asm__ volatile ("mrc p15, 0, %0, c9, c13, 0" : "=r" (pma));
            g_chunk_pm[k] = pma - pm_prev;
            pm_prev = pma;
            g_chunk_key[k * 4 + 0] = *(volatile unsigned *)0xF8000100u;
            g_chunk_key[k * 4 + 1] = *(volatile unsigned *)0xF8000108u;
            g_chunk_key[k * 4 + 2] = *(volatile unsigned *)0xF800010Cu;
            g_chunk_key[k * 4 + 3] = *(volatile unsigned *)0xF8000168u;
            hb_now = *(volatile unsigned *)(MB_BASE_PS + 0x1Cu);
            g_chunk_hb[k] = hb_now;
            dt = hb_now - hb_prev;                   /* wrap-safe < 85.9 s */
            g_chunk_dt[k] = dt;
            hb_prev = hb_now;
            /* telemetry: PAYLOAD first, CMD doorbell second */
            *(volatile unsigned *)(MB_BASE_PS + 0x08u) = dt;
            *(volatile unsigned *)(MB_BASE_PS + 0x04u) = MB_CMD_DIAG_BASE | (unsigned)k;
            g_mb_chunk = (unsigned)(k + 1);
        }
        g_mb_step = 3;
        g_mb_rb_id = *(volatile unsigned *)(MB_BASE_PS + 0x18u);
        g_mb_step = 4;
        *(volatile unsigned *)(MB_BASE_PS + 0x00u) = 1u;
        *(volatile unsigned *)(MB_BASE_PS + 0x04u) = MB_CMD_DDR_READY;
        *(volatile unsigned *)(MB_BASE_PS + 0x08u) =
            0x00010000u | ((errs == 0u) ? 1u : 0u);
        g_mb_step = 5;
        g_mb_rb0 = *(volatile unsigned *)(MB_BASE_PS + 0x00u);
        g_mb_rb1 = *(volatile unsigned *)(MB_BASE_PS + 0x04u);
        g_mb_rb2 = *(volatile unsigned *)(MB_BASE_PS + 0x08u);
        g_mb_step = 6;
        g_mb_seq_sent = 1u;
        g_mb_bc = 1u;
        g_slcr_l108 = *(volatile unsigned *)0xF8000108u;
        g_slcr_l168 = *(volatile unsigned *)0xF8000168u;
        g_slcr_l170 = *(volatile unsigned *)0xF8000170u;
        g_mb_step = 7;                               /* complete */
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
        print("USAGE: b1_patch_fsbl_main_v11.py <main.c>")
        sys.exit(1)
    path = sys.argv[1]
    with io.open(path, "r", encoding="utf-8") as f:
        lines = f.read().splitlines(True)

    patch_line_after(lines, r'^\s*g_soc_start = 1;', BCAST_BLOCK, "soc_start_assign")
    patch_line_after(lines, r'^volatile unsigned g_soc_start', GLOBALS_BLOCK, "globals")
    patch_line_after(lines, r'^#define T2', DEFINES_BLOCK, "defines_T2")

    out = u"".join(lines)
    tmp = path + u".tmp_b1v11"
    with io.open(tmp, "w", encoding="utf-8") as f:
        f.write(out)
    os.rename(tmp, path)
    print("FSBL_MAIN_PATCHED_V11")

if __name__ == "__main__":
    main()