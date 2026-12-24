#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"

RTL_DIR="../rtl"
FLAGS="-g2012 -DSIMULATION"

echo "============================================================"
echo "  Nora32 v2.0 - Full 5-Suite RTL Regression (Linux)"
echo "============================================================"

echo -e "\n[1/5] tb_pipeline_hazards.sv ..."
iverilog ${FLAGS} -Wall -o tb_pipeline_hazards.vvp -s tb_pipeline_hazards \
    "${RTL_DIR}/onchip_sram.v" "${RTL_DIR}/soc_pll_reset.v" "${RTL_DIR}/apb_intc.v" \
    "${RTL_DIR}/apb_clk_ctrl.v" "${RTL_DIR}/apb_uart.v" "${RTL_DIR}/cpu_core_mips.v" \
    tb_pipeline_hazards.sv
vvp tb_pipeline_hazards.vvp

echo -e "\n[2/5] tb_dma_arbiter.sv ..."
iverilog ${FLAGS} -o tb_dma_arbiter.vvp -s tb_dma_arbiter \
    "${RTL_DIR}/cpu_ahb_wrapper.v" "${RTL_DIR}/ahb_arbiter.v" "${RTL_DIR}/ahb_dma_ctrl.v" \
    "${RTL_DIR}/ahb_mac_accel.v" "${RTL_DIR}/ahb_lite_interconnect.v" "${RTL_DIR}/ahb_to_apb_bridge.v" \
    "${RTL_DIR}/apb_clk_ctrl.v" "${RTL_DIR}/onchip_sram.v" ahb_protocol_checker.sv tb_dma_arbiter.sv
vvp tb_dma_arbiter.vvp

echo -e "\n[3/5] tb_accel_golden.sv ..."
iverilog ${FLAGS} -o tb_accel_golden.vvp -s tb_accel_golden \
    "${RTL_DIR}/ahb_mac_accel.v" ahb_protocol_checker.sv tb_accel_golden.sv
vvp tb_accel_golden.vvp

echo -e "\n[4/5] tb_vga_ctrl.sv ..."
iverilog ${FLAGS} -o tb_vga_ctrl.vvp -s tb_vga_ctrl \
    "${RTL_DIR}/vga_font_rom.v" "${RTL_DIR}/ahb_vga_ctrl.v" ahb_protocol_checker.sv tb_vga_ctrl.sv
vvp tb_vga_ctrl.vvp

echo -e "\n[5/5] tb_soc_top.sv ..."
iverilog ${FLAGS} -o tb_soc_top.vvp -s tb_soc_top \
    "${RTL_DIR}/soc_pll_reset.v" "${RTL_DIR}/onchip_sram.v" "${RTL_DIR}/cpu_core_mips.v" \
    "${RTL_DIR}/cpu_ahb_wrapper.v" "${RTL_DIR}/ahb_arbiter.v" "${RTL_DIR}/ahb_dma_ctrl.v" \
    "${RTL_DIR}/ahb_mac_accel.v" "${RTL_DIR}/vga_font_rom.v" "${RTL_DIR}/ahb_vga_ctrl.v" \
    "${RTL_DIR}/ahb_lite_interconnect.v" "${RTL_DIR}/ahb_to_apb_bridge.v" "${RTL_DIR}/apb_gpio.v" \
    "${RTL_DIR}/apb_timer.v" "${RTL_DIR}/apb_uart.v" "${RTL_DIR}/apb_clk_ctrl.v" "${RTL_DIR}/apb_intc.v" \
    "${RTL_DIR}/nora32_soc_top.v" ahb_protocol_checker.sv tb_soc_top.sv
vvp tb_soc_top.vvp

echo -e "\n============================================================"
echo "  [PASS] ALL 5 NORA32 V2.0 REGRESSION SUITES PASSED!"
echo "============================================================"
