#!/bin/bash
# CoreMark 跑分与 CRC 校验
#   用法: run_coremark.sh [迭代次数] [是否重跑仿真]
# 判据：crclist/crcmatrix/crcstate 必须等于 2K performance run 的官方已知值
#       （0xe714 / 0x1fd7 / 0x8e3a），否则视为核计算错误。
set -e
unset PYTHONHOME PYTHONPATH LD_LIBRARY_PATH
ROOT=$HOME/projects/riscv-soc-z7020
ITER=${1:-1}
CPU_MHZ=50

# 迭代次数越多，仿真时间越长；给一个随规模放宽的超时
TIMEOUT_NS=$(( ITER * 3000000 ))
[ "$TIMEOUT_NS" -lt 300000000 ] && TIMEOUT_NS=300000000

LOG=/tmp/coremark_run.out

cd "$ROOT"
bash scripts/run_sim.sh soc APP=coremark \
     BUILDARGS="-DITERATIONS=$ITER" \
     SIMARGS="+timeout_ns=$TIMEOUT_NS" > "$LOG" 2>&1 || true

# 确认编译期迭代次数确实生效（防止被 make 的默认构建覆盖）
echo "================ CoreMark (ITERATIONS=$ITER) ================"
sed -n '/---- UART 输出/,/---- UART 结束/p' "$LOG" | sed 's/^/  /'
grep -E "RESULT|统计" "$LOG" | sed 's/^/  /'

if ! grep -q "^Iterations *: *$ITER$" "$LOG"; then
    echo "  !! 迭代次数未生效：期望 $ITER"
    sed -n '/Iterations       :/p' "$LOG" | sed 's/^/  /'
    exit 1
fi

# ---- CRC 校验 ----
fail=0
check() {
    local pat="$1" want="$2"
    if grep -q "$pat *: *$want" "$LOG"; then
        printf "  CRC %-10s = %s  OK\n" "$pat" "$want"
    else
        printf "  CRC %-10s 期望 %s —— 不匹配\n" "$pat" "$want"
        fail=1
    fi
}
check "crclist"   0xe714
check "crcmatrix" 0x1fd7
check "crcstate"  0x8e3a

# ---- 性能 ----
ticks=$(grep -o "Total ticks *: *[0-9]*" "$LOG" | grep -o "[0-9]*$" | head -1)
if [ -n "$ticks" ] && [ "$ticks" -gt 0 ]; then
    python3 - "$ticks" "$ITER" "$CPU_MHZ" <<'PY'
import sys
ticks = int(sys.argv[1]); it = int(sys.argv[2]); mhz = float(sys.argv[3])
secs = ticks / (mhz * 1e6)
print("  ticks=%d  = %.6f s @ %g MHz" % (ticks, secs, mhz))
print("  CoreMark/MHz = %.3f" % (it / secs / mhz))
PY
fi

[ "$fail" -eq 0 ] && echo "  ==> COREMARK CRC CHECK: PASS" || echo "  ==> COREMARK CRC CHECK: FAIL"
exit "$fail"
