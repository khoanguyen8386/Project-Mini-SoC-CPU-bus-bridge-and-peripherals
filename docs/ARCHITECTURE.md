# Nora32 v2.0 — System Architecture Specification

**Project Codename:** Nora32 (`nora32-soc`, version `v2.0`)  
**Target Silicon:** Intel Cyclone IV E `EP4CE115F29C7` (Terasic DE2-115)  
**Toolchain:** Quartus Prime 20.1.1 Lite Edition (Synthesis / Fitter / TimeQuest / SignalTap II), Icarus Verilog (`iverilog -g2012` / `vvp`), GTKWave  
**Design Policy:** 100% custom synthesizable Verilog-2001 / SystemVerilog RTL. No Qsys / Platform Designer interconnects or soft CPUs. Only Cyclone IV `altpll` and M9K-inferable RAM templates are permitted for FPGA hard blocks.  
**Display Banners:**  
- HD44780 16×2 LCD Line 1: `NORA32 SOC V2.0`  
- VGA 640×480 Telemetry Header: `NORA32 v2.0 // 50MHz PIPELINED MULTI-MASTER SOC`

---

## 1. v1.0 Baseline vs. v2.0 Architecture Evolution (PPA Summary)

| Metric / Feature | Nora32 v1.0 Baseline | Nora32 v2.0 Architecture |
| :--- | :--- | :--- |
| **CPU Microarchitecture** | Single-cycle MIPS32 | 5-stage pipeline (`IF-ID-EX-MEM-WB`), 2-level forwarding, load-use stall, write-first regfile, precise IRQs |
| **Setup Slack @ 50 MHz (Slow 85C)** | `-7.579 ns` (failing) | **Target `> 0 ns`** across Slow 85C, Slow 0C, and Fast 0C |
| **Hold Slack (All Corners)** | Baseline | **Target `> 0 ns`** across Slow 85C, Slow 0C, and Fast 0C |
| **On-Chip SRAM** | 64-word register array (0% Memory Bits) | **8 KB (`2048 × 32-bit`) True Dual-Port M9K SRAM** (sync reads, byte-enable Port B) |
| **Bus Fabric** | Single-master AMBA 3 AHB-Lite (3 slaves) | **Multi-master AHB-Lite** (M0 CPU, M1 DMA), `grant_addr`/`grant_data` retiming, 5 slaves + 2-cycle `ERROR` default slave |
| **DMA Engine** | None | `ahb_dma_ctrl` (APB3 config, AHB-Lite M1, `SINGLE` & 4-beat `INCR4` bursts) |
| **DSP Accelerator** | None | `ahb_mac_accel` (`9 × 16×16` parallel DSP MAC, 3-level balanced adder tree, 2-cycle latency, **>50×–150× speedup** vs. SW) |
| **Interrupt Controller** | Single `timer_irq` wire | `apb_intc` (4 IRQs: `timer_irq`, `dma_irq`, `accel_irq`, `uart_rx_irq` + atomic 64-bit cycle counter) |
| **Clocking & Display** | Single 50 MHz clock, 16×2 LCD / HEX | `soc_pll_reset` (`altpll`: 50 MHz `HCLK`, 25 MHz `VGA_CLK`) + `ahb_vga_ctrl` (640×480@60 Hz, 80×30 VRAM, Font ROM, dual 64×64 tile buffers, HW bar chart) |
| **Block RAM / DSP / PLL Usage** | 0 M9K / 0 mult / 0 PLL | ~26 M9K (~6.0%) / 18 9-bit mult (~3.4%) / 1 PLL (25%) |

---

## 2. System Block Hierarchy & Repository Map

### 2.1 Hardware Block Diagram

```mermaid
flowchart TB
    subgraph BOARD["nora32_de2_115_top (DE2-115 Board Wrapper)"]
        PLL["soc_pll_reset (altpll: 50MHz HCLK, 25MHz VGA_CLK + Dual 2-FF Reset Sync)"]
        UI["Board I/O: HEX7..0, LCD 16x2 (NORA32 SOC V2.0), SW, LEDR, UART, ADV7123 VGA"]
        subgraph SOC["nora32_soc_top"]
            CPU["cpu_core_mips (5-Stage IF-ID-EX-MEM-WB)"]
            WRAP["cpu_ahb_wrapper (AHB M0)"]
            DMA["ahb_dma_ctrl (AHB M1 / APB Slave)"]
            ARB["ahb_arbiter (grant_addr / retimed grant_data)"]
            IC["ahb_lite_interconnect (5-Slave Decode + 2-Cycle ERROR DefSlave)"]
            SRAM["onchip_sram (8KB True Dual-Port M9K)"]
            ACCEL["ahb_mac_accel (9-DSP 3x3 MAC, 2-Cycle Pipeline)"]
            VGA["ahb_vga_ctrl (Dual-Clock M9K VRAM + Tile0/1 + BarChart)"]
            BRG["ahb_to_apb_bridge (PADDR 14:12)"]
            GPIO["apb_gpio"]
            TMR["apb_timer"]
            UART["apb_uart (+uart_rx_irq)"]
            CLK["apb_clk_ctrl (5-bit clk_en)"]
            INTC["apb_intc (4-IRQ + 64-bit Cycle Cnt)"]
        end
    end

    PLL -->|HCLK / HRESETn| SOC
    PLL -->|VGA_CLK / VGA_RESETn| VGA
    CPU -->|Port A IMEM| SRAM
    CPU --> WRAP
    WRAP -->|M0| ARB
    DMA -->|M1| ARB
    ARB --> IC
    IC -->|HSEL_SRAM| SRAM
    IC -->|HSEL_ACCEL| ACCEL
    IC -->|HSEL_VGA| VGA
    IC -->|HSEL_APB| BRG
    BRG --> GPIO
    BRG --> TMR
    BRG --> UART
    BRG --> CLK
    BRG --> DMA
    BRG --> INTC
    INTC -->|ext_irq| CPU
    TMR -->|timer_irq| INTC
    DMA -->|dma_irq| INTC
    ACCEL -->|accel_irq| INTC
    UART -->|uart_rx_irq| INTC
    VGA --> UI
```

### 2.2 Planned v2.0 Repository Inventory

| Directory | Planned Files |
| :--- | :--- |
| `rtl/` | `nora32_de2_115_top.v`, `nora32_soc_top.v`, `soc_pll_reset.v`, `cpu_core_mips.v`, `cpu_ahb_wrapper.v`, `onchip_sram.v`, `ahb_arbiter.v`, `ahb_lite_interconnect.v`, `ahb_to_apb_bridge.v`, `ahb_dma_ctrl.v`, `ahb_mac_accel.v`, `ahb_vga_ctrl.v`, `apb_gpio.v`, `apb_timer.v`, `apb_uart.v`, `apb_clk_ctrl.v`, `apb_intc.v` |
| `sw/` | `nora32_asm.py`, `gen_vga_font.py`, `soc_benchmark.asm`, generated `firmware.hex` / `firmware.mif` / `vga_font.hex` / `vga_font.mif` |
| `sim/` | `ahb_protocol_checker.sv`, `tb_pipeline_hazards.sv`, `tb_dma_arbiter.sv`, `tb_accel_golden.sv`, `tb_vga_ctrl.sv`, `tb_soc_top.sv`, `run_regression.bat`, `run_regression.sh` |
| `docs/` | `ARCHITECTURE.md`, `REGISTER_MAP.md`, `VERIFICATION.md` |
| `fpga/` | Quartus project files (`.qpf`, `.qsf`, `.sdc`) targeting `EP4CE115F29C7` |

---

## 3. Clock, Reset & CDC Architecture

### 3.1 PLL & Dual-Domain Reset (`soc_pll_reset.v`)
- Synthesizes an Intel Cyclone IV `altpll` instance (`operation_mode = "NORMAL"`):
  - `inclk0`: `CLOCK_50` (`PIN_Y2`, 50.000 MHz)
  - `areset`: `~ext_rst_n` (`~KEY[0]`, active-HIGH)
  - `c0`: `hclk` (50.000 MHz, 0° phase) — CPU, AHB-Lite, APB3, SRAM, DMA, MAC, INTC
  - `c1`: `vga_clk` (25.000 MHz, 0° phase) — VGA timing & ADV7123 pixel pipeline
  - `locked`: PLL lock indicator (active-HIGH)
- Includes an `` `ifdef SIMULATION `` behavioral clock divider generating `50 MHz` / `25 MHz` and releasing `pll_locked` after reset stabilization.
- Independent 2-FF **async-assert / sync-deassert** reset synchronizers driven by `rst_raw_n = ext_rst_n & pll_locked` produce `hresetn` (in `hclk`) and `vga_resetn` (in `vga_clk`).

### 3.2 Clock-Domain Crossing (CDC) Policy

| Crossing | Signals / Data | Synchronizer Mechanism |
| :--- | :--- | :--- |
| `HCLK → VGA_CLK` | Character VRAM (`80×30×16b`) | Dual-Clock Simple Dual-Port M9K RAM (Port A write @ `HCLK`, Port B read @ `VGA_CLK`) |
| `HCLK → VGA_CLK` | Tile 0 Original (`64×64×8b`) & Tile 1 Filtered (`64×64×8b`) | Dual-Clock Simple Dual-Port M9K RAMs (byte-enabled write @ `HCLK`, read @ `VGA_CLK`) |
| `HCLK → VGA_CLK` | Control, Bar-Chart Cycles/Scale, Tile/Bar Position Registers | 2-FF toggle-handshake / VSYNC shadow register latch (coherent multi-bit bundle transfer) |
| `VGA_CLK → HCLK` | `vsync_active`, `frame_toggle` | Independent 2-FF synchronizers in `HCLK` |

### 3.3 TimeQuest SDC Constraints Plan
```tcl
create_clock -name CLOCK_50 -period 20.000 [get_ports {CLOCK_50}]
derive_pll_clocks -create_base_clocks
derive_clock_uncertainty
set_clock_groups -asynchronous -group [get_clocks {*pll*|clk[0]}] -group [get_clocks {*pll*|clk[1]}]
```
Asynchronous board inputs (`KEY[*]`, `SW[*]`, `UART_RXD`) and registered ADV7123 outputs are constrained with false-path / output-delay exceptions as appropriate so TimeQuest analyzes all core `HCLK` and `VGA_CLK` paths rigorously.

---

## 4. Module Microarchitecture & Port Interfaces

> **Universal RTL Guardrails:** Explicit defaults at the top of every `always @(*)` block (zero latches); synchronous clock-enables (`if (clk_en_x)`) everywhere (zero combinational clock gating); no async `for`-loop resets on M9K RAM arrays; `HTRANS = 2'b00 (IDLE)` and `HREADYOUT = 1'b1` during `!HRESETn`.

### 4.1 `soc_pll_reset.v`
| Port | Dir | Width | Description |
| :--- | :---: | :---: | :--- |
| `clk_50` | In | 1 | Board 50 MHz oscillator (`CLOCK_50`) |
| `key0_n` | In | 1 | Active-LOW external reset push-button (`KEY[0]`) |
| `hclk` | Out | 1 | 50.0 MHz system clock (`altpll c0`) |
| `vga_clk` | Out | 1 | 25.0 MHz VGA pixel clock (`altpll c1`) |
| `pll_locked` | Out | 1 | PLL lock status indicator |
| `hreset_n` | Out | 1 | 2-FF synchronized active-LOW reset for `hclk` domain |
| `vga_rst_n` | Out | 1 | 2-FF synchronized active-LOW reset for `vga_clk` domain |

### 4.2 `onchip_sram.v` (8 KB True Dual-Port M9K SRAM)
**Parameters:** `INIT_HEX = "../sw/firmware.hex"`, `INIT_MIF = "firmware.mif"`

| Port | Dir | Width | Description |
| :--- | :---: | :---: | :--- |
| `HCLK` | In | 1 | 50 MHz system clock |
| `HRESETn` | In | 1 | Active-LOW reset |
| `imem_addr` | In | 32 | Port A instruction fetch byte address (`[12:2]` word index) |
| `imem_en` | In | 1 | Port A pipeline advance enable (`1` = update word, `0` = hold skid reg) |
| `imem_rdata` | Out | 32 | Port A synchronous instruction word |
| `HSEL` | In | 1 | `HSEL_SRAM` select (`0x0000_0000 - 0x0000_1FFF`) |
| `HADDR` | In | 32 | Port B AHB byte address (`[12:2]` word index, `[1:0]` byte offset) |
| `HTRANS` | In | 2 | AHB transfer type (`[1]` valid for `NONSEQ`/`SEQ`) |
| `HSIZE` | In | 3 | Transfer size (`000`=B, `001`=H, `010`=W) |
| `HWRITE` | In | 1 | Write enable |
| `HREADY` | In | 1 | Shared bus ready |
| `HWDATA` | In | 32 | Write data |
| `HRDATA` | Out | 32 | Read data (with byte-lane RAW forwarding) |
| `HREADYOUT` | Out | 1 | Tied `1'b1` (0-wait SRAM) |
| `HRESP` | Out | 1 | Tied `1'b0` (`OKAY`) |

**Microarchitecture:** 2048 × 32-bit implemented as 4 byte-lane `reg [7:0]` M9K arrays (no async reset on RAM or read output registers; initialized via `$readmemh` / `(* ram_init_file = ... *)`). Port A performs unconditional synchronous reads into a 1-word stall skid register gated by `imem_en`. Port B uses a 1-entry write-posting buffer with byte-level RAW forwarding so back-to-back Write→Read and `INCR4` bursts run at 0 wait states (`HREADYOUT = 1'b1`).

### 4.3 `cpu_core_mips.v` (5-Stage Pipelined MIPS32)
| Port | Dir | Width | Description |
| :--- | :---: | :---: | :--- |
| `clk` | In | 1 | 50 MHz system clock (`HCLK`) |
| `rst_n` | In | 1 | Active-LOW reset (`HRESETn`) |
| `imem_addr` | Out | 32 | IF-stage instruction fetch PC |
| `imem_en` | Out | 1 | `!(cpu_stall \| load_use_stall)` |
| `imem_rdata` | In | 32 | Synchronous instruction word from `onchip_sram` Port A |
| `mem_req` | Out | 1 | MEM-stage data memory request |
| `mem_we` | Out | 1 | MEM-stage write enable |
| `mem_size` | Out | 3 | Transfer size (`000`=B, `001`=H, `010`=W) |
| `mem_addr` | Out | 32 | Data byte address (MEM-stage ALU output) |
| `mem_wdata` | Out | 32 | Byte-lane-aligned store data |
| `mem_rdata` | In | 32 | Load read data from `cpu_ahb_wrapper` |
| `cpu_stall` | In | 1 | Bus stall signal from `cpu_ahb_wrapper` |
| `soc_irq` | In | 1 | Aggregated active-HIGH IRQ from `apb_intc` |
| `dbg_pc` | Out | 32 | Current IF-stage PC |
| `dbg_epc` | Out | 32 | Exception PC (`epc_reg`) |
| `dbg_in_isr` | Out | 1 | Active-HIGH when executing inside ISR |

**Microarchitecture:**
- **Stages:** `IF → ID → EX → MEM → WB` with **no branch delay slot** (preserves compatibility with v1.0 assembly).
- **Control Hazards:** `BEQ`, `BNE`, `J`, `JAL`, `JR` resolve in **EX** and flush `IF/ID` & `ID/EX` (2-cycle taken penalty).
- **Data Hazards:** 2-level forwarding (`EX/MEM → EX` priority 1, `MEM/WB → EX` priority 2), write-first register file (`WB → ID` same-cycle bypass), and 1-cycle load-use interlock stall.
- **Global Bus Stall:** `cpu_stall = 1'b1` freezes all pipeline registers and holds `imem_en = 1'b0`.
- **Precise Interrupts:** Vector `0x0000_0010`. Sampled at the **MEM stage boundary** when `soc_irq && irq_en_reg && !in_isr_reg && !cpu_stall` on a valid non-`ERET` instruction; latches `epc_reg <= ex_mem_pc_next`, clears `irq_en_reg`, sets `in_isr_reg`, completes the MEM instruction, flushes `IF/ID`, `ID/EX`, and `EX/MEM`, and redirects PC to `0x0000_0010`. `ERET` at MEM restores `PC <= epc_reg`, sets `irq_en_reg`, clears `in_isr_reg`, and flushes younger stages.

### 4.4 `cpu_ahb_wrapper.v` (AHB-Lite Master 0)
| Port | Dir | Width | Description |
| :--- | :---: | :---: | :--- |
| `HCLK`, `HRESETn` | In | 1 | System clock and active-LOW reset |
| `mem_req`, `mem_we` | In | 1 | CPU MEM-stage request and write enable |
| `mem_size` | In | 3 | CPU transfer size |
| `mem_addr`, `mem_wdata` | In | 32 | CPU address and write data |
| `mem_rdata` | Out | 32 | Read data returned to CPU MEM stage |
| `cpu_stall` | Out | 1 | Global CPU stall while waiting for grant / `HREADY` |
| `HBUSREQ` | Out | 1 | Bus request to `ahb_arbiter` (M0) |
| `HGRANT` | In | 1 | Bus grant from `ahb_arbiter` (M0) |
| `HADDR`, `HWDATA` | Out | 32 | AHB M0 address and write data |
| `HBURST`, `HSIZE` | Out | 3 | Burst (`3'b000` SINGLE) and size |
| `HPROT` | Out | 4 | Protection (`4'b0011`) |
| `HTRANS` | Out | 2 | Transfer type (`IDLE` when `!HRESETn` or `!HGRANT`) |
| `HMASTLOCK`, `HWRITE` | Out | 1 | Lock (`1'b0`) and write enable |
| `HRDATA` | In | 32 | Shared AHB read data |
| `HREADY_SYS`, `HRESP` | In | 1 | Shared AHB ready and error response |

### 4.5 `ahb_arbiter.v` (2-Master AHB-Lite Arbiter)
| Port | Dir | Width | Description |
| :--- | :---: | :---: | :--- |
| `HCLK`, `HRESETn` | In | 1 | System clock and active-LOW reset |
| `HBUSREQ_M0`, `HBUSREQ_M1` | In | 1 ea | Master 0 (CPU) and Master 1 (DMA) bus requests |
| `HGRANT_M0`, `HGRANT_M1` | Out | 1 ea | One-hot registered address-phase grants |
| `HADDR_M0`, `HADDR_M1` | In | 32 ea | Per-master address buses |
| `HBURST_M0`, `HBURST_M1` | In | 3 ea | Per-master burst types |
| `HMASTLOCK_M0`, `HMASTLOCK_M1` | In | 1 ea | Per-master burst/lock hold signals |
| `HPROT_M0`, `HPROT_M1` | In | 4 ea | Per-master protection signals |
| `HSIZE_M0`, `HSIZE_M1` | In | 3 ea | Per-master transfer sizes |
| `HTRANS_M0`, `HTRANS_M1` | In | 2 ea | Per-master transfer types |
| `HWDATA_M0`, `HWDATA_M1` | In | 32 ea | Per-master write data buses |
| `HWRITE_M0`, `HWRITE_M1` | In | 1 ea | Per-master write enables |
| `HADDR`, `HWDATA` | Out | 32 ea | Shared AHB muxed address / retimed write data |
| `HBURST`, `HSIZE` | Out | 3 ea | Shared AHB muxed burst / size |
| `HPROT` | Out | 4 | Shared AHB muxed protection |
| `HTRANS` | Out | 2 | Shared AHB muxed transfer type |
| `HMASTLOCK`, `HWRITE` | Out | 1 ea | Shared AHB muxed lock / write enable |
| `HREADY_SYS` | In | 1 | Shared bus ready (gates grant switch and `grant_data`) |
| `grant_addr`, `grant_data` | Out | 1 ea | Registered address-phase & retimed data-phase owner |

**Arbitration Policy:** Registered `grant_addr` resets to `M0` (CPU park). Switches occur only when `HREADY == 1'b1` and the active master does not assert `HMASTLOCK` (protecting multi-beat `INCR4` bursts). Ties break via round-robin (`last_winner`). Data-phase muxing strictly uses retimed `grant_data` updated via `if (HREADY) grant_data <= grant_addr;`.

### 4.6 `ahb_lite_interconnect.v` (5-Slave Decoder & Default Slave)
| Port | Dir | Width | Description |
| :--- | :---: | :---: | :--- |
| `HCLK`, `HRESETn` | In | 1 | System clock and active-LOW reset |
| `HADDR` | In | 32 | Shared AHB address |
| `HTRANS` | In | 2 | Shared AHB transfer type |
| `HSEL_SRAM`, `HSEL_ACCEL`, `HSEL_VGA`, `HSEL_APB`, `HSEL_DEF` | Out | 1 ea | One-hot combinational slave selects |
| `HRDATA_{SRAM,ACCEL,VGA,APB}` | In | 32 ea | Slave read data buses |
| `HREADYOUT_{SRAM,ACCEL,VGA,APB}` | In | 1 ea | Slave ready outputs |
| `HRESP_{SRAM,ACCEL,VGA,APB}` | In | 1 ea | Slave response outputs |
| `HRDATA` | Out | 32 | Muxed shared read data |
| `HREADY` | Out | 1 | Muxed shared ready |
| `HRESP` | Out | 1 | Muxed shared response |

`hsel_data_phase[2:0]` resets to `SRAM` and updates strictly on `posedge HCLK` gated by `if (HREADY)`. The Default Slave returns exact 2-cycle `ERROR` (`HREADYOUT=0, HRESP=1` then `HREADYOUT=1, HRESP=1`) on `HSEL_DEF && HREADY && HTRANS[1]`, and 0-wait `OKAY` on `IDLE`/`BUSY`.

### 4.7 `ahb_to_apb_bridge.v` (6-Slave APB3 Bridge)
| Port | Dir | Width | Description |
| :--- | :---: | :---: | :--- |
| `HCLK`, `HRESETn` | In | 1 | System clock and active-LOW reset |
| `HSEL`, `HWRITE`, `HREADY` | In | 1 ea | AHB slave control (`HSEL_APB`) |
| `HADDR`, `HWDATA` | In | 32 ea | AHB address and write data |
| `HTRANS` | In | 2 | AHB transfer type |
| `HSIZE` | In | 3 | AHB transfer size |
| `HRDATA` | Out | 32 | AHB read data |
| `HREADYOUT` | Out | 1 | AHB ready output |
| `HRESP` | Out | 1 | Tied `1'b0` (`OKAY`) |
| `PADDR`, `PWDATA` | Out | 32 ea | Shared APB3 address and write data |
| `PENABLE`, `PWRITE` | Out | 1 ea | Shared APB3 enable and write strobe |
| `PSEL_{GPIO,TIMER,UART,CLK,DMA,INTC}` | Out | 1 ea | One-hot APB3 selects decoded via `PADDR[14:12]` |
| `PRDATA_{GPIO,TIMER,UART,CLK,DMA,INTC}` | In | 32 ea | APB3 slave read data |
| `PREADY_{GPIO,TIMER,UART,CLK,DMA,INTC}` | In | 1 ea | APB3 slave ready (unmapped slots `3'b110/111` return RAZ/WI, `PREADY=1`) |

### 4.8 `ahb_dma_ctrl.v` (APB3 Config + AHB-Lite Master 1 DMA)
| Port | Dir | Width | Description |
| :--- | :---: | :---: | :--- |
| `HCLK`, `HRESETn` | In | 1 | System clock and active-LOW reset |
| `clk_en_dma` | In | 1 | Synchronous clock enable from `apb_clk_ctrl` |
| `PSEL`, `PENABLE`, `PWRITE` | In | 1 ea | APB3 slave control (`PSEL_DMA`) |
| `PADDR`, `PWDATA` | In | 32 ea | APB3 slave address and write data |
| `PRDATA` | Out | 32 | APB3 slave read data |
| `PREADY` | Out | 1 | Tied `1'b1` |
| `HREQ` | Out | 1 | Bus request to `ahb_arbiter` (M1) |
| `HGRANT` | In | 1 | Bus grant from `ahb_arbiter` (M1) |
| `HADDR`, `HWDATA` | Out | 32 ea | AHB M1 address and write data |
| `HBURST`, `HSIZE` | Out | 3 ea | `SINGLE` (`3'b000`) / `INCR4` (`3'b011`); word size (`3'b010`) |
| `HPROT` | Out | 4 | Protection (`4'b0011`) |
| `HTRANS` | Out | 2 | Transfer type (`IDLE`/`NONSEQ`/`SEQ`) |
| `HMASTLOCK`, `HWRITE` | Out | 1 ea | Burst lock (`1` on beats 0..2, `0` on beat 3) / write enable |
| `HRDATA` | In | 32 | Shared AHB read data |
| `HREADY`, `HRESP` | In | 1 ea | Shared AHB ready and error response |
| `dma_irq` | Out | 1 | Level-HIGH IRQ (`DONE_IF & IRQ_EN`) |

**Microarchitecture:** 4-word internal FIFO/buffer. Launches 4-beat `INCR4` bursts only when `BURST_EN == 1`, `rem >= 4`, `INC == 1`, and `addr[9:2] <= 8'hFC` (1 KB boundary guard); automatically falls back to `SINGLE` transfers otherwise.

### 4.9 `ahb_mac_accel.v` (9-DSP Parallel 3×3 Convolution / MAC Engine)
| Port | Dir | Width | Description |
| :--- | :---: | :---: | :--- |
| `HCLK`, `HRESETn` | In | 1 | System clock and active-LOW reset |
| `clk_en_accel` | In | 1 | Synchronous clock enable from `apb_clk_ctrl` |
| `HSEL`, `HWRITE`, `HREADY` | In | 1 ea | AHB-Lite slave control (`HSEL_ACCEL`) |
| `HADDR`, `HWDATA` | In | 32 ea | AHB-Lite slave address and write data |
| `HTRANS` | In | 2 | AHB-Lite transfer type |
| `HSIZE` | In | 3 | AHB-Lite transfer size |
| `HRDATA` | Out | 32 | AHB-Lite read data |
| `HREADYOUT` | Out | 1 | Tied `1'b1` (0-wait slave) |
| `HRESP` | Out | 1 | Tied `1'b0` (`OKAY`) |
| `accel_irq` | Out | 1 | Level-HIGH IRQ (`DONE_IF & IRQ_EN`) |

**2-Cycle DSP Pipeline (18 Cyclone IV 9-bit Embedded Multipliers):**
- **Stage 1 (Cycle 1):** 9 parallel signed `16×16 → 32-bit` DSP multipliers (`(* multstyle = "dsp" *)`) registered into `prod_r[0:8]`.
- **Stage 2 (Cycle 2):** Balanced 3-level 36-bit signed adder tree (`(p0+p1+p2) + (p3+p4+p5) + (p6+p7+p8)`), registered 32-bit `ACCEL_RESULT`, optional 40-bit accumulator (`ACC_EN`), optional `ABS` (`ABS_EN`), arithmetic right-shift (`SHIFT_AMT[4:0]`), `[0..255]` unsigned clamp (`ACCEL_CLAMP`), and 4-pixel output packer (`ACCEL_PACKED_CLAMP`). Peak throughput: **1 full 9-tap convolution per cycle**.

### 4.10 `apb_intc.v` (Multi-Source INTC & 64-Bit Cycle Counter)
*Always clocked (not subject to `apb_clk_ctrl` gating).*

| Port | Dir | Width | Description |
| :--- | :---: | :---: | :--- |
| `PCLK`, `PRESETn` | In | 1 ea | System clock and active-LOW reset |
| `PSEL`, `PENABLE`, `PWRITE` | In | 1 ea | APB3 slave control (`PSEL_INTC`) |
| `PADDR`, `PWDATA` | In | 32 ea | APB3 slave address and write data |
| `PRDATA` | Out | 32 | APB3 slave read data |
| `PREADY` | Out | 1 | Tied `1'b1` |
| `timer_irq` | In | 1 | Timer IRQ input (`[0]`) |
| `dma_irq` | In | 1 | DMA IRQ input (`[1]`) |
| `accel_irq` | In | 1 | Accelerator IRQ input (`[2]`) |
| `uart_rx_irq` | In | 1 | UART RX IRQ input (`[3]`) |
| `soc_irq` | Out | 1 | Aggregated active-HIGH IRQ to `cpu_core_mips.soc_irq` |

### 4.11 `ahb_vga_ctrl.v` (Dual-Clock VGA Live Telemetry Dashboard)
| Port | Dir | Width | Description |
| :--- | :---: | :---: | :--- |
| `HCLK`, `HRESETn` | In | 1 ea | 50 MHz AHB clock and reset |
| `VGA_CLK`, `VGA_RESETn` | In | 1 ea | 25 MHz pixel clock and reset |
| `HSEL`, `HWRITE`, `HREADY` | In | 1 ea | AHB-Lite slave control (`HSEL_VGA`, 32 KB window) |
| `HADDR`, `HWDATA` | In | 32 ea | AHB-Lite slave address and write data |
| `HTRANS` | In | 2 | AHB-Lite transfer type |
| `HSIZE` | In | 3 | Transfer size (`SB`/`SH`/`SW` supported on VRAM & Tile buffers) |
| `HRDATA` | Out | 32 | Read data (register block readable; VRAM/Tiles WO return `0`) |
| `HREADYOUT` | Out | 1 | Tied `1'b1` (0-wait AHB slave) |
| `HRESP` | Out | 1 | Tied `1'b0` (`OKAY`) |
| `vga_hs`, `vga_vs` | Out | 1 ea | Active-LOW HSYNC / VSYNC (640×480 @ 60 Hz) |
| `vga_blank_n`, `vga_sync_n` | Out | 1 ea | ADV7123 blanking & sync-on-green (`1'b0`) |
| `vga_r`, `vga_g`, `vga_b` | Out | 8 ea | 24-bit RGB output to ADV7123 DAC |

**Display Subsystem (800×525 total @ 25 MHz = 60 Hz):**
- **80×30 Character VRAM** (Dual-Clock M9K, 2400 × 16-bit `{bg[3:0], fg[3:0], ascii[7:0]}`) + **8×16 Font ROM** (M9K, 2048 × 8-bit) + 16-color palette.
- **Dual 64×64 Grayscale Tile Buffers** (two independent Dual-Clock M9K 4096 × 8-bit RAMs): **Tile 0 (Original)** vs. **Tile 1 (3×3 Filtered)**, rendered 2× scaled (`128×128` pixels each, side-by-side) with optional grayscale/heat-map colormap.
- **Hardware Bar-Chart Overlay** comparing SW baseline cycles vs. HW MAC+DMA cycles directly in pixel hardware.
- **Overlay Priority:** Tile 0 / Tile 1 Boxes > Bar-Chart Panel > Text Grid.

### 4.12 `apb_clk_ctrl.v`, `apb_uart.v`, `apb_gpio.v`, `apb_timer.v`
- **`apb_clk_ctrl.v` (`0x4000_3000`, always clocked):** APB3 slave (`PCLK`, `PRESETn`, `PSEL`, `PENABLE`, `PWRITE`, `PADDR[31:0]`, `PWDATA[31:0]`, `PRDATA[31:0]`, `PREADY`) + 5 synchronous clock-enable outputs: `clk_en_gpio`, `clk_en_timer`, `clk_en_uart`, `clk_en_accel`, `clk_en_dma`.
- **`apb_uart.v` (`0x4000_2000`, `clk_en_uart`):** Identical ports to v1.0 plus level-sensitive `output wire uart_rx_irq` (`rx_valid_reg`).
- **`apb_gpio.v` (`0x4000_0000`, `clk_en_gpio`) & `apb_timer.v` (`0x4000_1000`, `clk_en_timer`):** Unchanged ports and behavior from v1.0.

### 4.13 Top-Level Wrappers (`nora32_soc_top.v` & `nora32_de2_115_top.v`)
- **`nora32_soc_top.v`:** Parameters `CLK_FREQ = 50_000_000`, `UART_BAUD_RATE = 115200`, `TIMER_RELOAD = 32'd50_000_000`, `MEM_INIT_HEX = "../sw/firmware.hex"`, `MEM_INIT_MIF = "../sw/firmware.mif"`, `FONT_INIT_HEX = "../sw/vga_font.hex"`, `FONT_INIT_MIF = "../sw/vga_font.mif"`.
  - Inputs: `HCLK`, `HRESETn`, `VGA_CLK`, `VGA_RESETn`, `gpio_sw_in[17:0]`, `uart_rxd`.
  - Outputs: `gpio_ledr_out[17:0]`, `uart_txd`, `vga_hs`, `vga_vs`, `vga_blank_n`, `vga_sync_n`, `vga_r[7:0]`, `vga_g[7:0]`, `vga_b[7:0]`, `dbg_pc[31:0]`, `dbg_timer_irq`, `dbg_ext_irq`.
- **`nora32_de2_115_top.v`:** Instantiates `soc_pll_reset` + `nora32_soc_top` + 7-segment HEX7..0 decoder + HD44780 16×2 LCD controller (Line 1: `NORA32 SOC V2.0`). Ports match existing DE2-115 pin mappings in `fpga/de2_115_wrapper.qsf`: `CLOCK_50`, `KEY[0:0]`, `SW[17:0]`, `LEDR[17:0]`, `HEX0..HEX7[6:0]`, `LCD_ON`, `LCD_BLON`, `LCD_RW`, `LCD_EN`, `LCD_RS`, `LCD_DATA[7:0]`, `UART_TXD`, `UART_RXD`, `VGA_CLK`, `VGA_HS`, `VGA_VS`, `VGA_BLANK_N`, `VGA_SYNC_N`, `VGA_R[7:0]`, `VGA_G[7:0]`, `VGA_B[7:0]`.

---

## 5. Resource & Timing Budget (`EP4CE115F29C7`)

| Resource | Available | Estimated v2.0 Usage | Allocation Breakdown |
| :--- | :---: | :---: | :--- |
| M9K Block RAMs | 432 | ~26 (~6.0%) | 8 (`onchip_sram`) + 8 (`Char VRAM`) + 4 (`Tile 0`) + 4 (`Tile 1`) + 2 (`Font ROM`) |
| 9-bit Embedded Multipliers | 532 | 18 (~3.4%) | 9 parallel signed `16×16` multipliers in `ahb_mac_accel` |
| PLLs | 4 | 1 (25.0%) | `soc_pll_reset` (`50 MHz HCLK`, `25 MHz VGA_CLK`) |
| Logic Elements (LEs) | 114,480 | ~5,000–7,000 (~5–6%) | Pipelined CPU + arbiter + DMA + MAC control + VGA datapath |

**Timing Closure Strategy:** The v1.0 critical path (single-cycle Fetch → Decode → RegFile → ALU → Bus → RegFile) is broken into 5 balanced pipeline stages, `onchip_sram` uses native registered M9K reads, `ahb_mac_accel` splits multiply and 3-level adder tree across 2 registered cycles, and `ahb_vga_ctrl` isolates 25 MHz pixel logic via Dual-Clock M9K RAMs and 2-FF synchronizers.
