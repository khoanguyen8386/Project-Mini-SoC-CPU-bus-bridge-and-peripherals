@echo off
setlocal enabledelayedexpansion
pushd "%~dp0"

REM Prefer MSYS2 UCRT64 Icarus Verilog v13+ if installed
if exist "C:\msys64\ucrt64\bin\iverilog.exe" (
    set "PATH=C:\msys64\ucrt64\bin;%PATH%"
)

set RTL_DIR=..\rtl
set FLAGS=-g2012 -DSIMULATION

echo ============================================================
echo   Nora32 v2.0 - Full 5-Suite RTL Regression (Windows)
echo ============================================================

echo.
echo [1/5] tb_pipeline_hazards.sv ...
iverilog %FLAGS% -Wall -o tb_pipeline_hazards.vvp -s tb_pipeline_hazards ^
    %RTL_DIR%\onchip_sram.v %RTL_DIR%\soc_pll_reset.v %RTL_DIR%\apb_intc.v ^
    %RTL_DIR%\apb_clk_ctrl.v %RTL_DIR%\apb_uart.v %RTL_DIR%\cpu_core_mips.v ^
    tb_pipeline_hazards.sv || goto :fail
vvp tb_pipeline_hazards.vvp || goto :fail

echo.
echo [2/5] tb_dma_arbiter.sv ...
iverilog %FLAGS% -o tb_dma_arbiter.vvp -s tb_dma_arbiter ^
    %RTL_DIR%\cpu_ahb_wrapper.v %RTL_DIR%\ahb_arbiter.v %RTL_DIR%\ahb_dma_ctrl.v ^
    %RTL_DIR%\ahb_mac_accel.v %RTL_DIR%\ahb_lite_interconnect.v %RTL_DIR%\ahb_to_apb_bridge.v ^
    %RTL_DIR%\apb_clk_ctrl.v %RTL_DIR%\onchip_sram.v ahb_protocol_checker.sv tb_dma_arbiter.sv || goto :fail
vvp tb_dma_arbiter.vvp || goto :fail

echo.
echo [3/5] tb_accel_golden.sv ...
iverilog %FLAGS% -o tb_accel_golden.vvp -s tb_accel_golden ^
    %RTL_DIR%\ahb_mac_accel.v ahb_protocol_checker.sv tb_accel_golden.sv || goto :fail
vvp tb_accel_golden.vvp || goto :fail

echo.
echo [4/5] tb_vga_ctrl.sv ...
iverilog %FLAGS% -o tb_vga_ctrl.vvp -s tb_vga_ctrl ^
    %RTL_DIR%\vga_font_rom.v %RTL_DIR%\ahb_vga_ctrl.v ahb_protocol_checker.sv tb_vga_ctrl.sv || goto :fail
vvp tb_vga_ctrl.vvp || goto :fail

echo.
echo [5/5] tb_soc_top.sv ...
iverilog %FLAGS% -o tb_soc_top.vvp -s tb_soc_top ^
    %RTL_DIR%\soc_pll_reset.v %RTL_DIR%\onchip_sram.v %RTL_DIR%\cpu_core_mips.v ^
    %RTL_DIR%\cpu_ahb_wrapper.v %RTL_DIR%\ahb_arbiter.v %RTL_DIR%\ahb_dma_ctrl.v ^
    %RTL_DIR%\ahb_mac_accel.v %RTL_DIR%\vga_font_rom.v %RTL_DIR%\ahb_vga_ctrl.v ^
    %RTL_DIR%\ahb_lite_interconnect.v %RTL_DIR%\ahb_to_apb_bridge.v %RTL_DIR%\apb_gpio.v ^
    %RTL_DIR%\apb_timer.v %RTL_DIR%\apb_uart.v %RTL_DIR%\apb_clk_ctrl.v %RTL_DIR%\apb_intc.v ^
    %RTL_DIR%\nora32_soc_top.v ahb_protocol_checker.sv tb_soc_top.sv || goto :fail
vvp tb_soc_top.vvp || goto :fail

echo.
echo ============================================================
echo   [PASS] ALL 5 NORA32 V2.0 REGRESSION SUITES PASSED!
echo ============================================================
popd
exit /b 0

:fail
echo.
echo [FAIL] Regression aborted with errors!
popd
exit /b 1
