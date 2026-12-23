# Nora32 v2.0 — Memory Map & Register Reference

**Architecture:** 32-Bit Little-Endian Pipelined MIPS32 / AMBA 3 AHB-Lite (Multi-Master) & APB3 SoC  
**System Clocks:** `HCLK = 50 MHz`, `VGA_CLK = 25 MHz`  
**Companion Document:** [ARCHITECTURE.md](ARCHITECTURE.md)

---

## 1. Frozen System Memory Map

The 32-bit address space (`0x0000_0000 - 0xFFFF_FFFF`) is decoded by `ahb_lite_interconnect.v` (primary AHB-Lite tier) and `ahb_to_apb_bridge.v` (secondary APB3 tier):

| Bus Tier | Select Signal | Address Range | Size | Decode Equation | Target IP |
| :--- | :--- | :--- | :--- | :--- | :--- |
| AHB-Lite | `HSEL_SRAM` | `0x0000_0000 - 0x0000_1FFF` | 8 KB | `HADDR[31:13] == 19'h00000` | `onchip_sram` (Dual-Port M9K) |
| AHB-Lite | `HSEL_ACCEL` | `0x1000_0000 - 0x1000_0FFF` | 4 KB | `HADDR[31:12] == 20'h10000` | `ahb_mac_accel` (9-DSP 3×3 MAC) |
| AHB-Lite | `HSEL_VGA` | `0x2000_0000 - 0x2000_7FFF` | 32 KB | `HADDR[31:15] == 17'h04000` | `ahb_vga_ctrl` (VRAM + Tiles + Regs) |
| AHB-Lite | `HSEL_APB` | `0x4000_0000 - 0x4000_7FFF` | 32 KB | `HADDR[31:15] == 17'h08000` | `ahb_to_apb_bridge` (`PADDR[14:12]`) |
| ↳ APB3 | `PSEL_GPIO` | `0x4000_0000 - 0x4000_0FFF` | 4 KB | `PADDR[14:12] == 3'b000` | `apb_gpio` (`SW[17:0]`, `LEDR[17:0]`) |
| ↳ APB3 | `PSEL_TIMER` | `0x4000_1000 - 0x4000_1FFF` | 4 KB | `PADDR[14:12] == 3'b001` | `apb_timer` (32-bit auto-reload + W1C IRQ) |
| ↳ APB3 | `PSEL_UART` | `0x4000_2000 - 0x4000_2FFF` | 4 KB | `PADDR[14:12] == 3'b010` | `apb_uart` (115200 8N1 + `uart_rx_irq`) |
| ↳ APB3 | `PSEL_CLK` | `0x4000_3000 - 0x4000_3FFF` | 4 KB | `PADDR[14:12] == 3'b011` | `apb_clk_ctrl` (`gpio`/`timer`/`uart`/`accel`/`dma`) |
| ↳ APB3 | `PSEL_DMA` | `0x4000_4000 - 0x4000_4FFF` | 4 KB | `PADDR[14:12] == 3'b100` | `ahb_dma_ctrl` (APB config port) |
| ↳ APB3 | `PSEL_INTC` | `0x4000_5000 - 0x4000_5FFF` | 4 KB | `PADDR[14:12] == 3'b101` | `apb_intc` (Multi-IRQ + 64-bit Cycle Cnt) |
| ↳ APB3 | *(Reserved)* | `0x4000_6000 - 0x4000_7FFF` | 8 KB | `PADDR[14:12] inside {3'b110, 3'b111}` | RAZ/WI, `PREADY = 1'b1` |
| AHB-Lite | `HSEL_DEF` | All remaining unmapped space | — | `!(SRAM \| ACCEL \| VGA \| APB)` | Default Slave (2-cycle `ERROR` on `NONSEQ`/`SEQ`, 0-wait `OKAY` on `IDLE`/`BUSY`) |

---

## 2. 8 KB On-Chip SRAM Layout (`0x0000_0000 - 0x0000_1FFF`)

| Address Range | Symbol / Region | Purpose |
| :--- | :--- | :--- |
| `0x0000_0000 - 0x0000_000F` | `_reset_vec` | CPU reset entry (`PC = 0x0000_0000`) |
| `0x0000_0010 - 0x0000_003F` | `_irq_vec` | Unified external interrupt handler (`ext_irq` from `apb_intc`) |
| `0x0000_0040 - 0x0000_0FFF` | `.text` / `.rodata` | Firmware instructions & read-only constants (~4 KB) |
| `0x0000_1000 - 0x0000_1EFF` | `.data` / `.bss` | DMA buffers, 64×64 image scratch space, telemetry state |
| `0x0000_1FFC` | `_stack_top` | Initial stack pointer (`$sp`), descending |

---

## 3. MIPS32 ISA & CP0 Register Reference

### 3.1 Supported Instructions (No Branch Delay Slot)
| Group | Mnemonics | Encoding Notes |
| :--- | :--- | :--- |
| **v1.0 Baseline R-Type** | `ADD`, `ADDU`, `SUB`, `SUBU`, `AND`, `OR`, `XOR`, `NOR`, `SLT`, `SLL`, `SRL`, `JR` | `opcode = 6'b000000` |
| **v1.0 Baseline I/J-Type** | `ADDI`, `ADDIU`, `SLTI`, `ANDI`, `ORI`, `XORI`, `LUI`, `LW`, `SW`, `BEQ`, `BNE`, `J`, `JAL` | Standard MIPS32 opcodes |
| **v2.0 ALU Additions** | `SRA`, `SLTU`, `SLTIU` | `SRA`: `funct = 0x03`; `SLTU`: `funct = 0x2B`; `SLTIU`: `opcode = 0x0B` |
| **v2.0 Sub-word Mem** | `LB`, `LH`, `LBU`, `LHU`, `SB`, `SH` | `opcodes = 0x20, 0x21, 0x24, 0x25, 0x28, 0x29` (little-endian byte lanes) |
| **CP0 System** | `ERET`, `MFC0`, `MTC0` | `ERET`: `0x42000018`; `MFC0`: `op=0x10, rs=0x00`; `MTC0`: `op=0x10, rs=0x04` |

### 3.2 CP0 Registers
| Reg # | Name | Bits / Access | Reset | Description |
| :---: | :--- | :--- | :---: | :--- |
| `12` | `STATUS` | `[0] IE` (R/W), `[1] EXL` (R/W) | `0x0000_0001` | Global interrupt enable (`IE`) and exception level (`EXL`). Cleared/set on IRQ entry; restored by `ERET`. |
| `14` | `EPC` | `[31:0]` (R/W) | `0x0000_0000` | Exception Program Counter latched at EX/MEM boundary on precise IRQ entry. |

---

## 4. AHB-Lite Peripheral Registers

### 4.1 9-DSP MAC / 3×3 Convolution Accelerator (`ahb_mac_accel.v`)
**Base Address:** `0x1000_0000` (`HSEL_ACCEL`) | **Clock Enable:** `CLK_EN_REG[3]` | **IRQ:** `apb_intc[2]`

| Offset | Name | Access | Reset | Description |
| :--- | :--- | :---: | :--- | :--- |
| `0x00` | `ACCEL_CTRL` | RW | `0x0000_0010` | `[0]=START` (W1P), `[1]=CLEAR_ACC` (W1P), `[2]=AUTO_START_ON_X8`, `[3]=IRQ_EN`, `[4]=SIGNED_MODE` (`1`), `[5]=ACC_EN` |
| `0x04` | `ACCEL_STATUS` | RO/W1C | `0x0000_0000` | `[0]=BUSY` (RO), `[1]=DONE_IF` (W1C) |
| `0x08` | `ACCEL_RESULT` | RO | `0x0000_0000` | 32-bit signed/unsigned MAC or accumulated output |
| `0x0C` | `ACCEL_BATCH_CNT` | RW | `0x0000_0000` | `[15:0]` batch countdown (`0`=IRQ every compute; `>0`=decrement & IRQ at 0) |
| `0x10..0x30` | `K0..K8` | RW | `0x0000_0000` | 9 × 16-bit kernel weights (stride 4 B) |
| `0x40..0x60` | `X0..X8` | RW | `0x0000_0000` | 9 × 16-bit input window taps (stride 4 B; writing `X8` auto-starts if `[2]=1`) |
| `0x70` | `ACCEL_STREAM_X` | WO | — | Shift-window input (`X0..X7 <= X1..X8; X8 <= HWDATA[15:0]`) |

---

### 4.2 Dual-Clock VGA Telemetry Controller (`ahb_vga_ctrl.v`)
**Base Address:** `0x2000_0000 - 0x2000_7FFF` (`HSEL_VGA`, 32 KB) | **Video:** 640×480 @ 60 Hz (`VGA_CLK = 25 MHz`)

#### Sub-Window Map
| Address Range | Size | Backing Storage | Description |
| :--- | :---: | :--- | :--- |
| `0x2000_0000 - 0x2000_3FFF` | 16 KB | Dual-Clock M9K | Character VRAM (`80×30 = 2400` word-aligned cells, `[7:0]=ASCII`, `[11:8]=FG_COLOR`, `[15:12]=BG_COLOR`, WO on AHB) |
| `0x2000_4000 - 0x2000_4FFF` | 4 KB | Dual-Clock M9K | **Tile Buffer A** — Original 64×64 grayscale image (1024 × 32-bit, 4 px/word, byte-writable) |
| `0x2000_5000 - 0x2000_5FFF` | 4 KB | Dual-Clock M9K | **Tile Buffer B** — 3×3 Filtered 64×64 grayscale output (1024 × 32-bit, 4 px/word, byte-writable) |
| `0x2000_6000 - 0x2000_603F` | 64 B | Flip-Flops + VSYNC CDC | Telemetry Control Registers (readable & writable on `HCLK`) |

#### Telemetry Control Registers (`0x2000_6000`)
| Offset | Name | Access | Reset | Bit Fields / Description |
| :--- | :--- | :---: | :--- | :--- |
| `0x00` | `VGA_CTRL` | RW | `0x0000_0007` | `[0]=ENABLE`, `[1]=SHOW_IMAGES`, `[2]=SHOW_BARCHART` |
| `0x04` | `SW_CYCLES_REG` | RW | `0x0000_0000` | 32-bit cycle count for Software benchmark (Red Bar) |
| `0x08` | `HW_CYCLES_REG` | RW | `0x0000_0000` | 32-bit cycle count for HW+DMA benchmark (Green Bar) |
| `0x0C` | `BAR_SCALE_SHIFT` | RW | `0x0000_0000` | `[4:0]` right-shift scale factor fitting bars inside 400 px width |
| `0x10` | `STATUS_FLAGS` | RW | `0x0000_0000` | Live status word (`clk_en` states, active mode, IRQ counts) |

#### 4-Bit Text Color Palette (16 Colors)
| Index | Color | RGB (`24-bit`) | Index | Color | RGB (`24-bit`) |
| :---: | :--- | :--- | :---: | :--- | :--- |
| `0x0` | Black | `0x000000` | `0x8` | Dark Gray | `0x555555` |
| `0x1` | Blue | `0x0000AA` | `0x9` | Bright Blue | `0x5555FF` |
| `0x2` | Green | `0x00AA00` | `0xA` | Bright Green | `0x55FF55` |
| `0x3` | Cyan | `0x00AAAA` | `0xB` | Bright Cyan | `0x55FFFF` |
| `0x4` | Red | `0xAA0000` | `0xC` | Bright Red | `0xFF5555` |
| `0x5` | Magenta | `0xAA00AA` | `0xD` | Bright Magenta | `0xFF55FF` |
| `0x6` | Brown / Amber | `0xAA5500` | `0xE` | Yellow | `0xFFFF55` |
| `0x7` | Light Gray | `0xAAAAAA` | `0xF` | White | `0xFFFFFF` |

**Overlay Priority:** `Tile 0 / Tile 1 Boxes > Bar-Chart Panel > Character Text Grid`.

---

## 5. APB3 Peripheral Registers

### 5.1 GPIO Controller (`apb_gpio.v`)
**Base Address:** `0x4000_0000` (`PSEL_GPIO`) | **Clock Enable:** `CLK_EN_REG[0]`

| Offset | Name | Access | Reset | Bit Fields / Description |
| :--- | :--- | :---: | :--- | :--- |
| `0x00` | `GPIO_SW_IN` | RO | `0x0000_0000` | `[17:0]` 2-FF synchronized DE2-115 `SW[17:0]` |
| `0x04` | `GPIO_LEDR_OUT` | R/W | `0x0000_0000` | `[17:0]` output data driven onto `LEDR[17:0]` |
| `0x08` | `GPIO_DIR` | R/W | `0x0003_FFFF` | `[17:0]` output-enable mask (`LEDR = LEDR_OUT & DIR`) |

### 5.2 32-Bit Hardware Timer (`apb_timer.v`)
**Base Address:** `0x4000_1000` (`PSEL_TIMER`) | **Clock Enable:** `CLK_EN_REG[1]` | **IRQ:** `apb_intc[0]`

| Offset | Name | Access | Reset | Bit Fields / Description |
| :--- | :--- | :---: | :--- | :--- |
| `0x00` | `TIMER_CTRL` | R/W | `0x0000_0000` | `[0] ENABLE`, `[1] IRQ_EN`, `[2] AUTO_RELOAD` |
| `0x04` | `TIMER_STATUS` | R/W1C | `0x0000_0000` | `[0] TIMEOUT_IF` (write `1` to clear) |
| `0x08` | `TIMER_RELOAD` | R/W | `0x02FA_F080` | 32-bit reload value (`50,000,000` = 1.0 s @ 50 MHz) |
| `0x0C` | `TIMER_COUNT` | RO | `0x02FA_F080` | Current 32-bit down-counter value |

### 5.3 UART Controller (`apb_uart.v`)
**Base Address:** `0x4000_2000` (`PSEL_UART`) | **Clock Enable:** `CLK_EN_REG[2]` | **IRQ:** `apb_intc[3]`

| Offset | Name | Access | Reset | Bit Fields / Description |
| :--- | :--- | :---: | :--- | :--- |
| `0x00` | `UART_TXDATA` | WO | `0x0000_0000` | `[7:0]` write initiates 8N1 TX frame |
| `0x04` | `UART_RXDATA` | RO | `0x0000_0000` | `[7:0]` received byte (read clears `RX_VALID`) |
| `0x08` | `UART_STATUS` | RO / W1C | `0x0000_0004` | `[2] TX_READY` (RO), `[1] RX_VALID` (W1C), `[0] TX_BUSY` (RO) |
| `0x0C` | `UART_CTRL` | R/W | `0x0000_0003` | `[0] TX_EN` (`1`), `[1] RX_EN` (`1`), **`[2] RX_IRQ_EN` (`0`, v2.0 addition)** |
| `0x10` | `UART_BAUDDIV` | R/W | `0x0000_01B2` | `[15:0]` clock cycles per bit (`434` = 50 MHz / 115200 bps, min `4`) |

### 5.4 Clock-Enable Controller (`apb_clk_ctrl.v`)
**Base Address:** `0x4000_3000` (`PSEL_CLK`) | *Always clocked.*

| Offset | Name | Access | Reset | Description |
| :--- | :--- | :---: | :--- | :--- |
| `0x00` | `CLK_EN_REG` | R/W | `0x0000_001F` | Synchronous clock-enable vector (active-HIGH) |

**`CLK_EN_REG` (`0x4000_3000`) Bit Fields:** `[0] GPIO_CLK_EN` (`1`), `[1] TIMER_CLK_EN` (`1`), `[2] UART_CLK_EN` (`1`), `[3] ACCEL_CLK_EN` (`1`), `[4] DMA_CLK_EN` (`1`), `[31:5] RESERVED` (`0`).

### 5.5 DMA Controller Config Port (`ahb_dma_ctrl.v`)
**Base Address:** `0x4000_4000` (`PSEL_DMA`) | **Clock Enable:** `CLK_EN_REG[4]` | **IRQ:** `apb_intc[1]`

| Offset | Name | Access | Reset | Description |
| :--- | :--- | :---: | :--- | :--- |
| `0x00` | `DMA_SRC` | RW | `0x0000_0000` | 32-bit word-aligned source address |
| `0x04` | `DMA_DST` | RW | `0x0000_0000` | 32-bit word-aligned destination address |
| `0x08` | `DMA_LEN` | RW | `0x0000_0000` | `[12:0]` word count (`1..4096`) |
| `0x0C` | `DMA_CTRL` | RW | `0x0000_0006` | `[0]=START` (W1P), `[1]=SRC_INC` (`1`), `[2]=DST_INC` (`1`), `[3]=IRQ_EN`, `[4]=BURST4_EN` |
| `0x10` | `DMA_STATUS` | RO/W1C | `0x0000_0000` | `[0]=BUSY` (RO), `[1]=DONE_IF` (W1C), `[15:4]=WORDS_DONE` (RO) |

### 5.6 Interrupt Controller & 64-Bit Cycle Counter (`apb_intc.v`)
**Base Address:** `0x4000_5000` (`PSEL_INTC`) | *Always clocked.*

| Offset | Name | Access | Reset | Bit Fields / Description |
| :--- | :--- | :---: | :--- | :--- |
| `0x00` | `IRQ_PENDING` | RO | Live | `[0]=timer_irq`, `[1]=dma_irq`, `[2]=accel_irq`, `[3]=uart_rx_irq` |
| `0x04` | `IRQ_MASK` | RW | `0x0000_0001` | `[3:0]` IRQ mask (`timer_irq` enabled by default) |
| `0x08` | `CYCLE_CNT_LO` | RO | `0x0000_0000` | Lower 32 bits of 64-bit cycle counter (read atomically snapshots upper 32 bits into `cycle_hi_shadow`) |
| `0x0C` | `CYCLE_CNT_HI` | RO | `0x0000_0000` | Returns `cycle_hi_shadow` (prevents 64-bit tear) |
| `0x10` | `PERF_CTRL` | RW | `0x0000_0001` | `[0]=CNT_EN` (reset `1'b1`), `[1]=CNT_CLR` (self-clearing pulse resetting counter to 0) |

Output: `soc_irq = |(irq_pending & irq_mask_reg)`.

---

## 6. Canonical Firmware Sequences

- **Atomic 64-Bit Cycle Read:** Read `CYCLE_CNT_LO` (`0x4000_5008`) first to capture `[63:32]` into `cycle_hi_shadow`, then read `CYCLE_CNT_HI` (`0x4000_500C`).
- **DMA `INCR4` Block Transfer:** Write `DMA_SRC_ADDR`, `DMA_DST_ADDR`, `DMA_LEN`, then `DMA_CTRL = (BURST_EN | DST_INC | SRC_INC | IRQ_EN | START)`. Poll `DMA_STATUS.DONE_IF` (or handle `dma_irq`) and W1C `DMA_STATUS[1]`.
- **3×3 Convolution + Dual-Tile VGA Update:** Program `ACCEL_K0..K8`, set `ACCEL_CTRL` (`AUTO_START`, `SHIFT_AMT`, optional `ABS_EN`, `STREAM_MODE`), DMA-stream the 64×64 source tile to `VGA_TILE0` (`0x2000_4000`) and to `ACCEL_STREAM_IN` (`0x1000_0068`), write filtered packed outputs to `VGA_TILE1` (`0x2000_5000`), and publish measured SW vs. HW+DMA cycle counts to `VGA_BAR_SW_CYC` / `VGA_BAR_HW_CYC`.
- **Multi-Source ISR Dispatch (`0x0000_0010`):** Read `IRQ_PENDING` (`0x4000_5000`) and `IRQ_MASK` (`0x4000_5004`); service active sources (`[0]` Timer, `[1]` DMA, `[2]` Accel, `[3]` UART RX), clear each W1C status flag (or read `UART_RXDATA`), and execute `ERET`.
