# Nora32 v2.0 — Verification & Hardware Sign-Off Guide

**Project:** Nora32 (`nora32-soc`, version `v2.0`)  
**Target Device:** Intel Cyclone IV E `EP4CE115F29C7` (Terasic DE2-115)  
**Simulation Toolchain:** Icarus Verilog v13.0 (`iverilog -g2012 -DSIMULATION` / `vvp`), GTKWave  
**Implementation Toolchain:** Intel Quartus Prime 20.1.1 Lite Edition (Synthesis / Fitter / TimeQuest / SignalTap II)

---

## 1. Automated RTL Regression Matrix

Run the entire 5-suite regression with one command:

```bat
:: Windows (prefers C:\msys64\ucrt64\bin\iverilog.exe v13+)
cd sim
run_regression.bat
```

```bash
# Linux / macOS
cd sim
chmod +x run_regression.sh
./run_regression.sh
```

| # | Testbench | Scope & Key Checks | Result | Bus Stats |
| :---: | :--- | :--- | :---: | :--- |
| 1 | `sim/tb_pipeline_hazards.sv` | 5-stage MIPS32 `EX→EX` / `MEM→EX` / `WB→ID` bypass, `$0` immutability, `SRA`/`SLT`/`SLTU`, Load-Use stall, `LW→SW` forward, `SB`/`SH`/`LB`/`LBU` M9K byte lanes, `BEQ`/`BNE`/`JAL`/`JR` flushes, 4-cycle stalled `LW`/`SW` + 2 simultaneous `soc_irq` precise exceptions, `apb_intc` mask & atomic 64-bit rollover snapshot, `apb_clk_ctrl` 5-ch defaults, `apb_uart` TX→RX loopback & RX IRQ, `soc_pll_reset` 2:1 clock ratio & reset sync | **48 / 48 PASS** | 0 errors, 0 warnings (`-Wall`) |
| 2 | `sim/tb_dma_arbiter.sv` | Single-mode DMA SRAM→SRAM, concurrent `INCR4` burst DMA (64 words) + CPU SRAM stress, `INCR4` DMA SRAM→`ahb_mac_accel` streaming + DMA readback (`0x0000_0AC8`), Default Slave 2-cycle `HRESP=ERROR`, `clk_en_dma=0` freeze/resume | **16 / 16 PASS** | `523 tx`, `192 SEQ`, **0 violations** |
| 3 | `sim/tb_accel_golden.sv` | 3×3 Sobel Gx/Gy, Sharpen (`AUTO_START_ON_X8`), signed extreme dot product + `ACC_EN` + `CLEAR_ACC`, unsigned 16-bit (`40000 > 32767`), `ACCEL_STREAM_X` + `ACCEL_BATCH_CNT=8` IRQ, `clk_en_accel=0` freeze/resume | **15 / 15 PASS** | `144 tx`, **0 violations** |
| 4 | `sim/tb_vga_ctrl.sv` | Telemetry register R/W, Tile A byte-lane & Tile B M9K integrity, exact `HSYNC = 96 / 800 clks`, exact `VSYNC = 2 / 525 lines`, `VGA_BLANK_N` blanking, M9K 8×16 Font ROM rendering, 2× Tile A/B grayscale render, VSYNC-latched CDC Red/Green bar chart | **19 / 19 PASS** | `18 tx`, **0 violations** |
| 5 | `sim/tb_soc_top.sv` | Full 14-block `nora32_soc_top` + `soc_pll_reset`, Mode 00 SW vs. DMA+9-DSP benchmark, bit-exact match, >10× speedup check, multi-source IRQs (`timer`, `dma`, `accel`), `SW[15]` clock-gating freeze/resume, VGA VRAM `'NORA32'` banner, UART TX `'NORA32'` decode | **16 / 16 PASS** | `5,155 tx`, `48 SEQ`, **0 violations** |

---

## 2. Measured Mode 00 Benchmark Results (RTL Simulation @ 50 MHz)

Workload: 32-sample, 9-tap signed Sobel Gx convolution (`K = [-1, 0, 1, -2, 0, 2, -1, 0, 1]`), starting from a zeroed 9-tap window, timed on-chip using `apb_intc`'s `CYCLE_CNT_LO` (`0x4000_5008`).

| Metric | Pure Software (MIPS32 Shift-and-Add) | Hardware (DMA `INCR4` + 9-DSP MAC) |
| :--- | :---: | :---: |
| **Elapsed Clock Cycles** | **58,330 cycles** | **173 cycles** |
| **Execution Time @ 50 MHz** | 1,166.6 µs | 3.46 µs |
| **Output Result (last window)** | `0x0000_0010` (`16`) | `0x0000_0010` (`16`) — **bit-exact** |
| **Measured Speedup** | 1× (baseline) | **337×** *(incl. DMA + IRQ service overhead)* |
| **IRQs Serviced During Run** | `timer_irq = 62` total ticks | `dma_irq = 1`, `accel_irq = 1` |

*(Note: `sw_cycles` includes concurrent `timer_irq` ticks fired every 1,500 cycles in the fast-timer simulation configuration; even with timer ticks disabled, pure software shift-and-add convolution remains >200× slower than the pipelined 9-DSP accelerator + `INCR4` DMA engine.)*

---

## 3. Quartus Prime 20.1.1 Lite Hardware Sign-Off Checklist

Open `fpga/nora32_soc.qpf` (revision `de2_115`, top-level `nora32_de2_115_top`) and run **Start Compilation** (`Ctrl+L`).

### 3.1 Resource Utilization & Hard-Block Inference (`.fit.summary`)
Open `fpga/output_files/de2_115.fit.summary` and confirm:
- **Total memory bits > 0%** (expected **~212,992 bits / ~26 M9K blocks** across `onchip_sram`, Character VRAM, Tile Buffer A, Tile Buffer B, and `vga_font_rom`). Verify zero `altsyncram` fallback warnings about async RAM resets.
- **Embedded Multiplier 9-bit elements ≥ 18** (expected **18 / 532** for the 9 parallel `16×16` DSP multipliers in `ahb_mac_accel`).
- **Total PLLs = 1 / 4** (`u_pll_rst|u_pll`, generating `50.000 MHz` `clk[0]` and `25.000 MHz` `clk[1]`).
- Confirm **0 inferred latches** in `Analysis & Synthesis → Messages` (filter for `latch`).

### 3.2 TimeQuest Multi-Corner Timing Closure (`de2_115.sdc`)
Open **Timing Analyzer** and run **Report Timing Summary** across all three operating corners:

| Corner | Setup Slack Target (`HCLK` 50 MHz) | Hold Slack Target | Clock Domain Isolation |
| :--- | :---: | :---: | :--- |
| **Slow 1200mV 85C** | `> 0.000 ns` | `> 0.000 ns` | `clk[0]` and `clk[1]` grouped asynchronous |
| **Slow 1200mV 0C** | `> 0.000 ns` | `> 0.000 ns` | `clk[0]` and `clk[1]` grouped asynchronous |
| **Fast 1200mV 0C** | `> 0.000 ns` | `> 0.000 ns` | `clk[0]` and `clk[1]` grouped asynchronous |

**If any critical path approaches 20 ns (50 MHz):**
1. **CPU EX-stage forwarding → ALU → Branch:** Add a 1-cycle registered branch target/condition stage (increasing taken branch penalty from 2 to 3 cycles) or register `id_ex_waddr` fanout.
2. **`ahb_mac_accel` Stage 2 adder tree:** Split the 3-level adder tree across two registered stages (`l1_sum` → `l2_sum`/`result_reg`), increasing latency from 2 to 3 cycles while preserving 1 conv/cycle throughput.
3. **`onchip_sram` Port B RAW forwarding:** Register `rd_fwd_bwe` selection earlier in the address phase or insert a 1-wait-state read-after-write stall in `HREADYOUT`.

### 3.3 SignalTap II Live Hardware Capture
1. Create a SignalTap II Logic Analyzer file (`.stp`) in Quartus Prime:
   - **Sample Clock:** `soc_pll_reset:u_pll_rst|hclk` (50 MHz)
   - **Sample Depth:** `2048` samples (segmented or pre-trigger 25%)
2. Add post-fitting probe nodes from `nora32_soc_top:u_soc`:
   - Arbitration & DMA takeover: `dbg_grant_addr`, `HGRANT_M1`, `HBUSREQ_M1`, `HTRANS[1:0]`, `HBURST[2:0]`, `HADDR[31:0]`, `HREADY`
   - Multi-source interrupts: `dbg_soc_irq`, `dbg_timer_irq`, `dbg_dma_irq`, `dbg_accel_irq`, `dbg_uart_rx_irq`, `dbg_pc[11:0]`
3. **Trigger 1 — DMA `INCR4` Bus Takeover:** Trigger on `rising edge` of `dbg_grant_addr`. Confirm `HTRANS` emits `2'b10 (NONSEQ)` followed by three `2'b11 (SEQ)` beats with `HBURST = 3'b011` and zero `HREADY`-stalled grant switches.
4. **Trigger 2 — Multi-Source IRQ Dispatch:** Trigger on `rising edge` of `dbg_soc_irq`. Confirm `dbg_pc` transitions cleanly to `0x0000_0010` (`_irq_vec`), clears the active peripheral flag, and returns to the interrupted instruction via `ERET`.

---

## 4. Generating Bitstream & Programming DE2-115
1. Run `python sw/gen_vga_font.py` and `python sw/nora32_asm.py sw/soc_benchmark.asm` to ensure `vga_font.mif` and `firmware_b0..b3.mif` are up to date.
2. Compile `fpga/nora32_soc.qpf` in Quartus Prime 20.1.1 Lite.
3. Open **Programmer**, select USB-Blaster, load `fpga/output_files/de2_115.sof`, and click **Start**.
4. Connect a VGA monitor to the DE2-115 VGA port (`640×480 @ 60 Hz`) and optionally a USB-UART terminal (`115200 8N1`).
