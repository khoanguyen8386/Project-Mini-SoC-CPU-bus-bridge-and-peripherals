# Nora32 (`nora32-soc`) v2.0

**100% Custom Synthesizable 32-Bit Pipelined Multi-Master SoC**  
*AMBA 3 AHB-Lite + APB3 · 5-Stage MIPS32 · `INCR4` DMA Engine · 9-DSP 3×3 Convolution Accelerator · Dual-Clock VGA Telemetry Dashboard*  
*Target Silicon: Intel Cyclone IV E `EP4CE115F29C7` (Terasic DE2-115)*

---

## Architecture Overview

Nora32 is an independent open-source silicon engineering project written entirely in synthesizable Verilog-2001 / SystemVerilog RTL—no Qsys / Platform Designer auto-generated interconnects or soft CPUs. Only Cyclone IV `altpll` and M9K-inferable RAM templates are used for FPGA hard blocks.

### v2.0 Core Pillars
1. **5-Stage Pipelined MIPS32 CPU (`IF-ID-EX-MEM-WB`)** — Zero-wait synchronous M9K instruction fetch, 2-level EX forwarding (`EX/MEM → EX`, `MEM/WB → EX`), write-first `WB → ID` register file bypass, 1-cycle load-use interlock, EX-stage branch resolution (no delay slot), global `cpu_stall`, and precise MEM-stage interrupts (`soc_irq → 0x0000_0010`, `ERET`).
2. **8 KB True Dual-Port M9K SRAM** — 4 byte-lane `mem_b0..b3` arrays (`2048 × 32-bit`) with byte/halfword/word write enables, 1-entry write-posting buffer, byte-level RAW forwarding, and `HREADY`-gated hold.
3. **Multi-Master AMBA 3 AHB-Lite + DMA** — `ahb_arbiter` (M0: CPU, M1: DMA) with `HREADY_SYS`-gated `grant_addr`, retimed `grant_data`, and burst-lock fairness yield; `ahb_dma_ctrl` supporting `SINGLE` and 4-beat `INCR4` bursts.
4. **9-DSP Hardware MAC / 3×3 Convolution Accelerator** — 9 parallel `16×16` signed/unsigned DSP multipliers (`(* multstyle = "dsp" *)`) feeding a balanced 3-level adder tree (2-cycle latency, 1 conv/cycle throughput, `ACCEL_STREAM_X` shift window, batch IRQ).
5. **Multi-Source INTC & Atomic 64-Bit Cycle Counter** — `apb_intc` aggregates `timer_irq`, `dma_irq`, `accel_irq`, and `uart_rx_irq`, plus a tear-free 64-bit cycle counter (reading `CYCLE_CNT_LO` snapshots `CYCLE_CNT_HI`).
6. **Dual-Clock 640×480 @ 60 Hz VGA Live Telemetry Dashboard** — `soc_pll_reset` (`altpll`: `50 MHz HCLK`, `25 MHz VGA_CLK`) + `ahb_vga_ctrl` with Dual-Clock M9K 80×30 Character VRAM, M9K 8×16 Font ROM, dual 64×64 grayscale Tile Buffers (Original vs. 3×3 Filtered, 2× scaled), and VSYNC-CDC hardware benchmark bar chart.

---

## Block Diagram

```text
                       +---------------------------------------------------+
  CLOCK_50 / KEY[0] -->|  soc_pll_reset (altpll: 50MHz HCLK / 25MHz VGA)   |
                       +------------------+----------------+---------------+
                                          |                |
               +--------------------------v------+   +-----v---------------+
               |  cpu_core_mips (5-Stage MIPS32) |   |  ahb_vga_ctrl       |
               |  IF -> ID -> EX -> MEM -> WB    |   |  80x30 Char VRAM    |
               +-------+------------------+------+   |  8x16 Font ROM      |
                       | IMEM (Port A)    | M0       |  Tile A & Tile B    |
                       v                  v          |  HW Bar Chart (CDC) |
               +---------------+  +---------------+  +----------+----------+
               |  onchip_sram  |  |  ahb_arbiter  |             ^
               |  8 KB M9K TDP |  |  grant_addr/  |<-- M1 DMA --+--+
               +-------^-------+  |  grant_data   |             |  |
                       |          +-------+-------+             |  |
                       |                  | Shared AHB-Lite     |  |
                       +------------------+---------------------+  |
                                          |                        |
                          +---------------+---------------+        |
                          v               v               v        |
                   +-------------+ +-------------+ +------------+  |
                   |ahb_mac_accel| |ahb_to_apb_  | | Def Slave  |  |
                   | 9-DSP 3x3   | |   bridge    | |2-cyc ERROR |  |
                   +-------------+ +------+------+ +------------+  |
                                          | APB3 (PADDR[14:12])    |
                     +--------+-------+---+----+--------+--------+ |
                     v        v       v        v        v        v |
                   GPIO    TIMER    UART   CLK_CTRL   DMA_CFG  INTC
                                                     (M1 Ctrl) (4 IRQ + 64b Cnt)
```

---

## v1.0 Baseline vs. v2.0 Architecture (PPA Comparison)

| Metric | Nora32 v1.0 Baseline | Nora32 v2.0 Architecture |
| :--- | :---: | :---: |
| **CPU Core** | Single-cycle MIPS32 | 5-stage pipelined MIPS32 |
| **Setup Slack @ 50 MHz (Slow 85C)** | `-7.579 ns` | *[Pending Quartus Compile — Target `> 0 ns`]* |
| **Setup Slack @ 50 MHz (Slow 0C)** | — | *[Pending Quartus Compile — Target `> 0 ns`]* |
| **Hold Slack (All Corners)** | — | *[Pending Quartus Compile — Target `> 0 ns`]* |
| **Fmax (Slow 85C)** | ~36.2 MHz | *[Pending Quartus Compile — Target `> 50 MHz`]* |
| **M9K Block RAMs** | `0 / 432` (0%) | *[Pending Quartus — Est. ~26 / 432 (~6%)]* |
| **Embedded 9-bit Multipliers** | `0 / 532` (0%) | *[Pending Quartus — Est. 18 / 532 (~3.4%)]* |
| **PLLs** | `0 / 4` (0%) | *[Pending Quartus — Est. 1 / 4 (25%)]* |
| **Bus Architecture** | Single-master AHB-Lite (3 slaves) | Multi-master AHB-Lite (M0/M1, `INCR4`, 5 slaves) |
| **Video Output** | 16×2 LCD / 8× 7-seg HEX | 640×480@60 Hz VGA Dashboard + LCD + HEX |

---

## Verified Simulation & Benchmark Results

All 5 RTL verification suites compile and pass cleanly under **Icarus Verilog v13.0** (`-g2012 -DSIMULATION`):

- **Pipeline Hazards & Precise IRQ (`tb_pipeline_hazards.sv`)**: **48 / 48 PASS**
- **Multi-Master Arbiter & DMA (`tb_dma_arbiter.sv`)**: **16 / 16 PASS** (`523 tx`, `192 SEQ`, **0 AHB violations**)
- **9-DSP Accelerator Golden (`tb_accel_golden.sv`)**: **15 / 15 PASS** (`144 tx`, **0 AHB violations**)
- **Dual-Clock VGA Controller (`tb_vga_ctrl.sv`)**: **19 / 19 PASS** (`18 tx`, **0 AHB violations**)
- **Full-System SoC Regression (`tb_soc_top.sv`)**: **16 / 16 PASS** (`5,155 tx`, `48 SEQ`, **0 AHB violations**)

### Mode 00: 32-Sample 9-Tap Signed Sobel Benchmark (Simulation)
| Implementation | Cycles | Result | Speedup |
| :--- | :---: | :---: | :---: |
| Pure MIPS32 Software (shift-and-add) | `58,330` | `0x0000_0010` (`16`) | `1×` |
| `ahb_dma_ctrl` (`INCR4`) + `ahb_mac_accel` (9-DSP) | `173` | `0x0000_0010` (`16`) | **`337×`** |

---

## DE2-115 Interactive Controls & UART CLI

| Control | Function |
| :--- | :--- |
| `SW[17:16] = 00` | Mode 00 — Live 3×3/9-tap SW vs. HW+DMA benchmark (speedup on `HEX`/`LEDR`, bar chart on VGA) |
| `SW[17:16] = 01` | Mode 01 — Multi-master concurrency demo (KITT LEDs + background `INCR4` DMA) |
| `SW[17:16] = 10` | Mode 10 — Live 3×3 kernel switcher (`SW[14:12]`: Identity / Laplacian / Sharpen / Emboss) |
| `SW[17:16] = 11` | Mode 11 — Clock-gating & power-management telemetry |
| `SW[15]` | Global synchronous clock-gating freeze (`timer`, `accel`, `dma`) |
| `KEY[0]` | Active-LOW hardware reset |
| `UART 115200 8N1` | `'0'..'3'` switch mode · `'b'` rerun benchmark · `'g'` toggle clock gating |

---

## Quickstart

### 1. Generate Assets (Font ROM & Firmware)
```bash
python sw/gen_vga_font.py
python sw/nora32_asm.py sw/soc_benchmark.asm
```

### 2. Run Full 5-Suite RTL Regression
```bat
:: Windows
sim\run_regression.bat
```
```bash
# Linux
./sim/run_regression.sh
```

### 3. Build for Terasic DE2-115 (Quartus Prime 20.1.1 Lite)
Open `fpga/nora32_soc.qpf` (revision `de2_115`, top-level `nora32_de2_115_top`) and run **Start Compilation**. See [docs/VERIFICATION.md](docs/VERIFICATION.md) for TimeQuest multi-corner sign-off and SignalTap II capture guides.

---

## Documentation
- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) — System hierarchy, clock/CDC policy, module interfaces, and resource budget
- [docs/REGISTER_MAP.md](docs/REGISTER_MAP.md) — Frozen AHB/APB memory map and complete register bit-fields
- [docs/VERIFICATION.md](docs/VERIFICATION.md) — Simulation matrix, measured benchmark results, Quartus/TimeQuest/SignalTap II sign-off
