// mb_coremark_gate.c - B3 coexistence form: core-side pre-gate for the
// production CoreMark image (magic gate -> mailbox READY broadcast -> ACK).
//
// Logic is a verbatim reuse of sw/apps/mb_handshake.c (B1/B2 board-proven);
// the UART marker strings are kept byte-identical so acceptance orchestration
// expected strings carry over unchanged. Safety property: any gate failure
// hangs in place (HS:NO_MAGIC / HS:NO_READY) - the DDR workload never starts
// without FSBL-confirmed DDR readiness AND PS-side READY confirmation.
// Protocol definition: docs/gp0_mailbox_protocol.md section 4.
#include "soc.h"

#define MB_CMD_DDR_READY     0xC0DE0100u   /* PS_CMD: READY broadcast command code */
#define HS_PAY_VER_MASK  0xFFFF0000u
#define HS_PAY_V1        0x00010000u   /* PAYLOAD high halfword: protocol version 1.x */
#define HS_ACK_VAL       0x41434B31u   /* PL_PAYLOAD: "ACK1" */

static void delay_sec(uint32_t s)
{
    uint32_t t0 = CLINT_MTIME_LO;
    uint32_t span = s * 50000000u;   /* mtime = 50 MHz */
    while ((uint32_t)(CLINT_MTIME_LO - t0) < span)
        ;
}

void mb_coremark_gate(void)
{
    uint32_t v, cmd, seq, pay, hb0, hb1, sr, sp, st;
    int i;

    printf("HS:BOOT\r\n");

    /* Gate #1: production magic word (unchanged P3-1 accepted path). */
    v = 0;
    for (i = 0; i < 60; i++) {
        v = *(volatile uint32_t *)0x400000F0u;
        if (v == 0x600DCAFEu) break;
        delay_sec(1);
    }
    if (v != 0x600DCAFEu) {
        printf("HS:NO_MAGIC %08x\r\n", v);
        for (;;)
            ;
    }
    printf("HS:MAGIC_OK\r\n");

    /* Gate #2: GP0 mailbox READY broadcast, 150 s window (proven budget:
     * settle-first-block anomaly was measured at ~85-100 s in v3 era; the
     * production v12 FSBL tail lands READY ~9 s after MAGIC_OK). Every 10th
     * poll prints HS:POLL as UART liveness evidence. */
    cmd = 0;
    for (i = 0; i < 150; i++) {
        cmd = mb_read(MB_O_PS_CMD);
        if (cmd == MB_CMD_DDR_READY) break;
        if ((i % 10) == 9) printf("HS:POLL %d cmd=%08x\r\n", i + 1, (unsigned)cmd);
        delay_sec(1);
    }
    if (cmd != MB_CMD_DDR_READY) {
        printf("HS:NO_READY %08x\r\n", cmd);
        for (;;)
            ;
    }
    seq = mb_read(MB_O_PS_SEQ_W);
    pay = mb_read(MB_O_PS_PAYLOAD);
    printf("HS:READY seq=%08x pay=%08x %s ddr_ok=%u\r\n", seq, pay,
           ((pay & HS_PAY_VER_MASK) == HS_PAY_V1) ? "VER_OK" : "VER_BAD",
           (unsigned)(pay & 1u));

    /* ACK: busy set -> echo seq + ACK constant -> busy clear -> readback. */
    mb_write(MB_O_PL_STATUS, 0x1u);
    mb_write(MB_O_PL_SEQ_R, seq);
    mb_write(MB_O_PL_PAYLOAD, HS_ACK_VAL);
    mb_write(MB_O_PL_STATUS, 0x0u);
    sr = mb_read(MB_O_PL_SEQ_R);
    sp = mb_read(MB_O_PL_PAYLOAD);
    st = mb_read(MB_O_PL_STATUS);
    printf("HS:ACK seq_r=%08x pay=%08x status=%08x %s\r\n", sr, sp, st,
           (sr == seq && sp == HS_ACK_VAL && (st & 1u) == 0u) ? "OK" : "BAD");

    /* Heartbeat sanity (free-run @ clk). */
    hb0 = mb_read(MB_O_HEARTBEAT);
    delay_sec(1);
    hb1 = mb_read(MB_O_HEARTBEAT);
    printf("HS:HB %08x->%08x %s\r\n", hb0, hb1, (hb0 != hb1) ? "LIVE" : "FROZEN");

    printf("HS:DONE\r\n");
    printf("MB:PHASE_COREMARK\r\n");
}
