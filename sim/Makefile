#=============================================================================
# sim/Makefile - VCS 仿真入口
#   make core     单核定向测试
#   make soc      SoC 级测试（AXI4-Lite 通路 + 协议断言）
#   make dump     单核 + 提交轨迹
#   make mb       GP0 mailbox 单元 TB（tb_gp0_mailbox.v）
#   make ddrpath  DDR slave 单元 TB（tb_ddr_path.v）
#   make dma      DMA 通路单元 TB（tb_dma.v）
#   make irqagg   IRQ 聚合器单元 TB（tb_irq_agg.v，P9）
#   make cnn      CNN 加速器单元 TB（tb_cnn.v）
#   make cnn_fashion  Fashion-MNIST golden TB (+define+FASHION_MODEL, P8)
#   make clean
#=============================================================================
ROOT   := $(abspath $(dir $(lastword $(MAKEFILE_LIST)))..)
RTL    := $(ROOT)/rtl
OUT    := $(ROOT)/out
SIM    := $(ROOT)/sim/build
APP    ?= test_basic

VCS    ?= vcs
VCSFLAGS := -full64 -sverilog -timescale=1ns/1ps +v2k -q \
            +incdir+$(RTL)/core -debug_access+all

CORE_SRCS := $(RTL)/core/riscv_defs.vh \
             $(RTL)/core/rv_regfile.v \
             $(RTL)/core/rv_decoder.v \
             $(RTL)/core/rv_alu.v \
             $(RTL)/core/rv_muldiv.v \
             $(RTL)/core/rv_csr.v \
             $(RTL)/core/riscv_core.v

BUS_SRCS  := $(RTL)/bus/rv_axi_lite_master.v \
             $(RTL)/bus/rv_axi_lite_demux.v \
             $(RTL)/bus/rv_axi_lite_bram_slv.v \
             $(RTL)/bus/rv_axi_lite_misc_slv.v \
             $(RTL)/bus/rv_axi_lite_csr_slv.v \
             $(RTL)/bus/rv_ddr_slv.v \
             $(RTL)/bus/rv_gp0_mailbox.v \
             $(RTL)/bus/rv_ddr_arb.v \
             $(RTL)/bus/rv_dma.v \
             $(RTL)/bus/rv_bram_port_mux.v

PERIPH_SRCS := $(RTL)/periph/rv_uart.v \
               $(RTL)/periph/rv_gpio.v \
               $(RTL)/periph/rv_clint.v \
               $(RTL)/periph/rv_irq_agg.v

SOC_SRCS  := $(RTL)/soc/rv_bram_dp.v \
             $(RTL)/soc/riscv_soc.v
ACCEL_SRCS := $(RTL)/accel/rv_cnn.v

DBG_SRCS  := $(RTL)/dbg/rv_jtag_dbg.v

.PHONY: core soc dump mb ddrpath dma clean build_sw cnn irqagg

build_sw:
	bash $(ROOT)/scripts/build_sw.sh $(APP) $(BUILDARGS)

$(SIM)/simv_core: $(CORE_SRCS) $(ROOT)/tb/core/tb_core.v
	mkdir -p $(SIM)
	cd $(SIM) && $(VCS) $(VCSFLAGS) $(CORE_SRCS) $(ROOT)/tb/core/tb_core.v \
	             -o simv_core -l compile_core.log

$(SIM)/simv_soc: $(CORE_SRCS) $(BUS_SRCS) $(PERIPH_SRCS) $(SOC_SRCS) $(ACCEL_SRCS) $(DBG_SRCS) \
                 $(ROOT)/tb/soc/tb_soc.v $(ROOT)/tb/bus/axi_lite_checker.v \
                 $(ROOT)/tb/dbg/bscane2_stub.v
	mkdir -p $(SIM)
	cd $(SIM) && $(VCS) $(VCSFLAGS) $(CORE_SRCS) $(BUS_SRCS) $(PERIPH_SRCS) $(SOC_SRCS) $(ACCEL_SRCS) $(DBG_SRCS) \
	             $(ROOT)/tb/soc/tb_soc.v $(ROOT)/tb/bus/axi_lite_checker.v \
	             $(ROOT)/tb/dbg/bscane2_stub.v \
	             -o simv_soc -l compile_soc.log

core: $(SIM)/simv_core build_sw
	cd $(SIM) && ./simv_core +prog=$(OUT)/$(APP).hex -l run_core.log \
	             -no_save -suppress=ASLR_DETECTED_INFO | tee run_core.out

soc: $(SIM)/simv_soc build_sw
	cp $(OUT)/$(APP).hex $(SIM)/prog.hex
	cd $(SIM) && ./simv_soc +prog=$(OUT)/$(APP).hex \
	             $(if $(filter test_basic,$(APP)),+chk_bram,) \
	             $(if $(filter test_periph,$(APP)),+chk_hi,) \
	             $(SIMARGS) \
	             -l run_soc.log -no_save -suppress=ASLR_DETECTED_INFO | tee run_soc.out

dump: $(SIM)/simv_core build_sw
	cd $(SIM) && ./simv_core +prog=$(OUT)/$(APP).hex +trace -l run_core.log \
	             -no_save -suppress=ASLR_DETECTED_INFO | tee run_core.out

clean:
	rm -rf $(SIM)
$(SIM)/simv_mb: $(RTL)/bus/rv_gp0_mailbox.v $(ROOT)/tb/bus/tb_gp0_mailbox.v \
                $(ROOT)/tb/bus/axi_lite_checker.v
	mkdir -p $(SIM)
	cd $(SIM) && $(VCS) $(VCSFLAGS) $(RTL)/bus/rv_gp0_mailbox.v \
	             $(ROOT)/tb/bus/tb_gp0_mailbox.v $(ROOT)/tb/bus/axi_lite_checker.v \
	             -o simv_mb -l compile_mb.log

mb: $(SIM)/simv_mb
	cd $(SIM) && ./simv_mb -l run_mb.log -no_save -suppress=ASLR_DETECTED_INFO | tee run_mb.out

$(SIM)/simv_ddr: $(RTL)/bus/rv_ddr_slv.v $(ROOT)/tb/bus/tb_ddr_path.v
	mkdir -p $(SIM)
	cd $(SIM) && $(VCS) $(VCSFLAGS) $(RTL)/bus/rv_ddr_slv.v \
	             $(ROOT)/tb/bus/tb_ddr_path.v \
	             -o simv_ddr -l compile_ddr.log

ddrpath: $(SIM)/simv_ddr
	cd $(SIM) && ./simv_ddr -l run_ddr.log -no_save -suppress=ASLR_DETECTED_INFO | tee run_ddr.out

$(SIM)/simv_dma: $(RTL)/bus/rv_ddr_arb.v $(RTL)/bus/rv_dma.v \
                $(RTL)/bus/rv_bram_port_mux.v $(RTL)/bus/rv_ddr_slv.v \
                $(RTL)/bus/rv_axi_lite_bram_slv.v $(ROOT)/tb/bus/tb_dma.v
	mkdir -p $(SIM)
	cd $(SIM) && $(VCS) $(VCSFLAGS) $(RTL)/bus/rv_ddr_arb.v \
	             $(RTL)/bus/rv_dma.v $(RTL)/bus/rv_bram_port_mux.v \
	             $(RTL)/bus/rv_ddr_slv.v $(RTL)/bus/rv_axi_lite_bram_slv.v \
	             $(ROOT)/tb/bus/tb_dma.v \
	             -o simv_dma -l compile_dma.log

dma: $(SIM)/simv_dma
	cd $(SIM) && ./simv_dma -l run_dma.log -no_save -suppress=ASLR_DETECTED_INFO | tee run_dma.out

$(SIM)/simv_irqagg: $(RTL)/periph/rv_irq_agg.v $(RTL)/bus/rv_axi_lite_csr_slv.v \
                $(ROOT)/tb/bus/tb_irq_agg.v \
                $(ROOT)/tb/bus/axi_lite_checker.v
	mkdir -p $(SIM)
	cd $(SIM) && $(VCS) $(VCSFLAGS) $(RTL)/periph/rv_irq_agg.v \
	             $(RTL)/bus/rv_axi_lite_csr_slv.v \
	             $(ROOT)/tb/bus/tb_irq_agg.v \
	             $(ROOT)/tb/bus/axi_lite_checker.v \
	             -o simv_irqagg -l compile_irqagg.log

irqagg: $(SIM)/simv_irqagg
	cd $(SIM) && ./simv_irqagg -l run_irqagg.log -no_save -suppress=ASLR_DETECTED_INFO | tee run_irqagg.out

$(SIM)/simv_cnn: $(RTL)/accel/rv_cnn.v $(ROOT)/tb/accel/tb_cnn.v
	mkdir -p $(SIM)
	cd $(SIM) && $(VCS) $(VCSFLAGS) $(RTL)/accel/rv_cnn.v \
	             $(ROOT)/tb/accel/tb_cnn.v \
	             -o simv_cnn -l compile_cnn.log

cnn: $(SIM)/simv_cnn
	mkdir -p $(SIM)/golden
	cp -f $(ROOT)/tb/accel/golden/*.hex $(SIM)/golden/
	cd $(SIM) && ./simv_cnn -l run_cnn.log -no_save -suppress=ASLR_DETECTED_INFO | tee run_cnn.out

$(SIM)/simv_cnn_fashion: $(RTL)/accel/rv_cnn.v $(ROOT)/tb/accel/tb_cnn.v
	mkdir -p $(SIM)
	cd $(SIM) && $(VCS) $(VCSFLAGS) +define+FASHION_MODEL $(RTL)/accel/rv_cnn.v \
	             $(ROOT)/tb/accel/tb_cnn.v \
             -o simv_cnn_fashion -l compile_cnn_fashion.log

cnn_fashion: $(SIM)/simv_cnn_fashion
	mkdir -p $(SIM)/golden
	cp -f $(ROOT)/tb/accel/golden_fashion/*.hex $(SIM)/golden/
	cd $(SIM) && ./simv_cnn_fashion -l run_cnn_fashion.log -no_save -suppress=ASLR_DETECTED_INFO | tee run_cnn_fashion.out
