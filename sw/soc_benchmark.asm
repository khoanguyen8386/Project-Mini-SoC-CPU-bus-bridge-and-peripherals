# =============================================================================
# Nora32 v2.0 - SoC Telemetry Benchmark & Interactive Demo Firmware
# Architecture: 5-Stage Pipelined MIPS32 (no branch delay slot)
# Features:
#   - Startup Banner to VGA VRAM (0x2000_0000) & UART (115200 8N1)
#   - Geometric test pattern preloaded to VGA Tile Buffer A (0x2000_4000)
#   - Multi-Source ISR (@ 0x0000_0010): timer_irq, dma_irq, accel_irq, uart_rx_irq
#   - Mode 00: Live 3x3/9-tap Sobel Benchmark (Pure SW vs. DMA+9-DSP Accel)
#   - Mode 01: Multi-Master Concurrency Demo (Fibonacci/KITT + Background DMA)
#   - Mode 10: Live 3x3 Kernel Filter Switcher (SW[14:12])
#   - Mode 11: Clock-Gating & Power Management Demo (SW[15])
# =============================================================================

# --- SRAM Data Variables (0x0000_1000..0x0000_103F) ---
# 0x1000: dma_done_flag
# 0x1004: timer_ticks
# 0x1008: accel_irq_cnt
# 0x100C: uart_cmd
# 0x1010: sw_cycles
# 0x1014: hw_cycles
# 0x1018: speedup
# 0x101C: bench_done
# 0x1020: sw_result
# 0x1024: hw_result
# 0x1028: kitt_bar
# 0x102C: kitt_dir
# 0x1030: active_mode
# 0x1034: clk_gate_ovr
# 0x1038: bench_rerun_req
# 0x1100: SRAM_SRC (32 signed 16-bit samples, 1 sample/word)
# 0x1200: SW_WIN   (9-word sliding window buffer)
# 0x1240: KERNEL   (9-word active 3x3 kernel weights)
# 0x1300: TILE_TMP (32-word scratch buffer for background DMA)
# 0x1FFC: _stack_top

.org 0x0000
_reset_vec:
    j     _start
    nop
    nop
    nop

# =============================================================================
# Multi-Source Interrupt Service Routine (@ 0x0000_0010)
# =============================================================================
.org 0x0010
_irq_vec:
    addiu $sp, $sp, -24
    sw    $k0, 0($sp)
    sw    $k1, 4($sp)
    sw    $t8, 8($sp)
    sw    $t9, 12($sp)
    sw    $at, 16($sp)

    lui   $k0, 0x4000               # APB base
    lw    $k1, 0x5000($k0)          # Read INTC IRQ_PENDING

    # Bit 0: timer_irq
    andi  $t8, $k1, 0x0001
    beq   $t8, $zero, _isr_chk_dma
    ori   $t9, $zero, 1
    sw    $t9, 0x1004($k0)          # W1C TIMER_STATUS
    lui   $at, 0x0000
    lw    $t8, 0x1004($at)          # timer_ticks++
    addiu $t8, $t8, 1
    sw    $t8, 0x1004($at)

    # Update KITT scanner bar (0x1028, dir 0x102C)
    lw    $t8, 0x1028($at)
    lw    $t9, 0x102C($at)
    bne   $t9, $zero, _kitt_isr_r
    sll   $t8, $t8, 1
    ori   $t9, $zero, 0xC000
    bne   $t8, $t9, _kitt_isr_save
    ori   $t9, $zero, 1
    sw    $t9, 0x102C($at)
    j     _kitt_isr_save
_kitt_isr_r:
    srl   $t8, $t8, 1
    ori   $t9, $zero, 0x0003
    bne   $t8, $t9, _kitt_isr_save
    sw    $zero, 0x102C($at)
_kitt_isr_save:
    sw    $t8, 0x1028($at)

_isr_chk_dma:
    # Bit 1: dma_irq
    andi  $t8, $k1, 0x0002
    beq   $t8, $zero, _isr_chk_accel
    ori   $t9, $zero, 2
    sw    $t9, 0x4010($k0)          # W1C DMA_STATUS[1]
    ori   $t9, $zero, 1
    sw    $t9, 0x1000($zero)        # dma_done_flag = 1

_isr_chk_accel:
    # Bit 2: accel_irq
    andi  $t8, $k1, 0x0004
    beq   $t8, $zero, _isr_chk_uart
    lui   $at, 0x1000               # ACCEL base
    ori   $t9, $zero, 2
    sw    $t9, 0x0004($at)          # W1C ACCEL_STATUS[1]
    lw    $t8, 0x1008($zero)        # accel_irq_cnt++
    addiu $t8, $t8, 1
    sw    $t8, 0x1008($zero)

_isr_chk_uart:
    # Bit 3: uart_rx_irq
    andi  $t8, $k1, 0x0008
    beq   $t8, $zero, _isr_exit
    lw    $t8, 0x2004($k0)          # Read UART_RXDATA (clears uart_rx_irq)
    sw    $t8, 0x100C($zero)        # Save uart_cmd
    # Handle CLI commands: '0'..'3' mode, 'b' rerun benchmark, 'g' toggle gate
    ori   $t9, $zero, 0x0030        # '0'
    beq   $t8, $t9, _cmd_m0
    ori   $t9, $zero, 0x0031        # '1'
    beq   $t8, $t9, _cmd_m1
    ori   $t9, $zero, 0x0032        # '2'
    beq   $t8, $t9, _cmd_m2
    ori   $t9, $zero, 0x0033        # '3'
    beq   $t8, $t9, _cmd_m3
    ori   $t9, $zero, 0x0062        # 'b'
    beq   $t8, $t9, _cmd_bench
    ori   $t9, $zero, 0x0067        # 'g'
    beq   $t8, $t9, _cmd_gate
    j     _isr_exit
_cmd_m0:
    sw    $zero, 0x1030($zero)
    j     _isr_exit
_cmd_m1:
    ori   $t9, $zero, 1
    sw    $t9, 0x1030($zero)
    j     _isr_exit
_cmd_m2:
    ori   $t9, $zero, 2
    sw    $t9, 0x1030($zero)
    j     _isr_exit
_cmd_m3:
    ori   $t9, $zero, 3
    sw    $t9, 0x1030($zero)
    j     _isr_exit
_cmd_bench:
    ori   $t9, $zero, 1
    sw    $t9, 0x1038($zero)
    j     _isr_exit
_cmd_gate:
    lw    $t8, 0x1034($zero)
    xori  $t8, $t8, 1
    sw    $t8, 0x1034($zero)

_isr_exit:
    lw    $k0, 0($sp)
    lw    $k1, 4($sp)
    lw    $t8, 8($sp)
    lw    $t9, 12($sp)
    lw    $at, 16($sp)
    addiu $sp, $sp, 24
    eret

# =============================================================================
# Startup Initialization
# =============================================================================
_start:
    ori   $sp, $zero, 0x1FFC        # Stack pointer at top of 8 KB SRAM
    lui   $s0, 0x4000               # $s0 = APB base   (0x4000_0000)
    lui   $s1, 0x1000               # $s1 = ACCEL base (0x1000_0000)
    lui   $s2, 0x2000               # $s2 = VGA base   (0x2000_0000)

    # Clear SRAM state variables
    sw    $zero, 0x1000($zero)      # dma_done_flag = 0
    sw    $zero, 0x1004($zero)      # timer_ticks = 0
    sw    $zero, 0x1008($zero)      # accel_irq_cnt = 0
    sw    $zero, 0x100C($zero)      # uart_cmd = 0
    sw    $zero, 0x101C($zero)      # bench_done = 0
    ori   $t0, $zero, 0x0003
    sw    $t0, 0x1028($zero)        # kitt_bar = 0x0003
    sw    $zero, 0x102C($zero)      # kitt_dir = 0
    sw    $zero, 0x1030($zero)      # active_mode = 0
    sw    $zero, 0x1034($zero)      # clk_gate_ovr = 0
    sw    $zero, 0x1038($zero)      # bench_rerun_req = 0

    # Enable all 5 peripheral clocks (gpio/timer/uart/accel/dma)
    ori   $t0, $zero, 0x001F
    sw    $t0, 0x3000($s0)

    # Enable all 4 IRQ sources in apb_intc (timer, dma, accel, uart_rx)
    ori   $t0, $zero, 0x000F
    sw    $t0, 0x5004($s0)

    # Enable VGA Dashboard & set bar-chart scale shift = 6
    ori   $t0, $zero, 0x0007
    sw    $t0, 0x6000($s2)          # VGA_CTRL = ENABLE | IMAGES | BARCHART
    ori   $t0, $zero, 0x0006
    sw    $t0, 0x600C($s2)          # BAR_SCALE_SHIFT = 6

    # Start APB Hardware Timer (AUTO_RELOAD | IRQ_EN | ENABLE)
    ori   $t0, $zero, 0x0007
    sw    $t0, 0x1000($s0)

    # Write Startup Banner to VGA VRAM Row 0 (Yellow 0xE on Blue 0x1 = 0x1E)
    la    $a0, str_banner
    ori   $a1, $zero, 0x0000        # VRAM offset 0
    ori   $a2, $zero, 0x1E00        # Attr << 8
    jal   _vga_puts

    # Transmit concise startup banner over UART
    la    $a0, str_uart_hdr
    jal   _uart_puts

    # Populate geometric test pattern into VGA Tile Buffer A (0x2000_4000)
    # Checkerboard + concentric box frame (1024 words = 64x64 bytes)
    ori   $t0, $zero, 0x4000
    addu  $t0, $s2, $t0             # $t0 = 0x2000_4000 (Tile A)
    ori   $t1, $zero, 0             # row = 0..63
_tile_a_row:
    ori   $t2, $zero, 0             # word_col = 0..15
_tile_a_col:
    # Simple geometric pattern: XOR stripes + box edges
    andi  $t3, $t1, 0x0008
    andi  $t4, $t2, 0x0002
    sll   $t4, $t4, 2
    xor   $t3, $t3, $t4
    beq   $t3, $zero, _ta_dark
    li    $t5, 0xD0D0D0D0
    j     _ta_chk_edge
_ta_dark:
    li    $t5, 0x30303030
_ta_chk_edge:
    ori   $t6, $zero, 16
    slt   $t7, $t1, $t6
    bne   $t7, $zero, _ta_store
    ori   $t6, $zero, 48
    slt   $t7, $t1, $t6
    bne   $t7, $zero, _ta_mid_box
    j     _ta_store
_ta_mid_box:
    ori   $t6, $zero, 4
    slt   $t7, $t2, $t6
    bne   $t7, $zero, _ta_store
    ori   $t6, $zero, 12
    slt   $t7, $t2, $t6
    beq   $t7, $zero, _ta_store
    li    $t5, 0xF8F8F8F8
_ta_store:
    sw    $t5, 0($t0)
    addiu $t0, $t0, 4
    addiu $t2, $t2, 1
    ori   $t6, $zero, 16
    bne   $t2, $t6, _tile_a_col
    addiu $t1, $t1, 1
    ori   $t6, $zero, 64
    bne   $t1, $t6, _tile_a_row

    # Preload 32 signed 16-bit test samples into SRAM_SRC (0x1100)
    ori   $t0, $zero, 0x1100
    ori   $t1, $zero, 0
_gen_src:
    sll   $t2, $t1, 3               # i * 8
    addiu $t2, $t2, -100            # signed ramp: -100 .. +148
    andi  $t3, $t1, 3
    beq   $t3, $zero, _gs_store
    addu  $t2, $t2, $t1             # add diagonal edge ripple
_gs_store:
    sw    $t2, 0($t0)
    addiu $t0, $t0, 4
    addiu $t1, $t1, 1
    ori   $t6, $zero, 32
    bne   $t1, $t6, _gen_src

    # Initialize default 9-tap Sobel Gx kernel at KERNEL (0x1240)
    jal   _load_sobel_kernel

    # Run Mode 00 Benchmark once automatically on boot
    jal   _run_benchmark

# =============================================================================
# Main Interactive Loop
# =============================================================================
_main_loop:
    lw    $t0, 0x0000($s0)          # Read SW[17:0]

    # Global SW[15] Clock-Gating Freeze (or UART 'g' override)
    srl   $t1, $t0, 15
    andi  $t1, $t1, 1
    lw    $t2, 0x1034($zero)        # clk_gate_ovr
    xor   $t1, $t1, $t2
    beq   $t1, $zero, _clk_active
    # Gate timer, accel, dma (keep gpio=bit0 and uart=bit2 alive -> 0x05)
    ori   $t3, $zero, 0x0005
    sw    $t3, 0x3000($s0)
    sw    $t3, 0x6010($s2)          # STATUS_FLAGS
    la    $a0, str_gated
    ori   $a1, $zero, 0x0280        # Row 2
    ori   $a2, $zero, 0x4F00        # White on Red
    jal   _vga_puts
    j     _mode_check
_clk_active:
    ori   $t3, $zero, 0x001F
    sw    $t3, 0x3000($s0)
    sw    $t3, 0x6010($s2)
    la    $a0, str_active
    ori   $a1, $zero, 0x0280        # Row 2
    ori   $a2, $zero, 0x2F00        # White on Green
    jal   _vga_puts

_mode_check:
    # Check UART benchmark rerun request
    lw    $t1, 0x1038($zero)
    beq   $t1, $zero, _mode_sel
    sw    $zero, 0x1038($zero)
    jal   _run_benchmark

_mode_sel:
    srl   $t4, $t0, 16              # SW[17:16]
    ori   $t5, $zero, 1
    beq   $t4, $t5, _mode_01
    ori   $t5, $zero, 2
    beq   $t4, $t5, _mode_10
    ori   $t5, $zero, 3
    beq   $t4, $t5, _mode_11

_mode_00:
    # Show measured speedup on LEDR[15:0]
    lw    $t5, 0x1018($zero)        # speedup
    andi  $t5, $t5, 0xFFFF
    sw    $t5, 0x0004($s0)
    j     _main_loop

_mode_01:
    # Multi-Master Concurrency: Fibonacci/KITT + Background DMA -> TILE_TMP
    lw    $t5, 0x1028($zero)        # kitt_bar
    lui   $t6, 0x0001               # Mode 01 on LEDR[17:16]
    or    $t5, $t5, $t6
    sw    $t5, 0x0004($s0)
    # Trigger background DMA INCR4 SRAM_SRC -> TILE_TMP if idle
    lw    $t6, 0x4010($s0)
    andi  $t6, $t6, 1
    bne   $t6, $zero, _main_loop
    ori   $t6, $zero, 0x1100
    sw    $t6, 0x4000($s0)
    ori   $t6, $zero, 0x1300
    sw    $t6, 0x4004($s0)
    ori   $t6, $zero, 32
    sw    $t6, 0x4008($s0)
    ori   $t6, $zero, 0x001F        # START|SRC_INC|DST_INC|IRQ_EN|BURST4
    sw    $t6, 0x400C($s0)
    j     _main_loop

_mode_10:
    # Live 3x3 Kernel Switcher via SW[14:12]
    srl   $t5, $t0, 12
    andi  $t5, $t5, 3
    beq   $t5, $zero, _k_id
    ori   $t6, $zero, 1
    beq   $t5, $t6, _k_lap
    ori   $t6, $zero, 2
    beq   $t5, $t6, _k_sharp
    j     _k_emboss
_k_id:
    sw    $zero, 0x0010($s1)
    sw    $zero, 0x0014($s1)
    sw    $zero, 0x0018($s1)
    sw    $zero, 0x001C($s1)
    ori   $t6, $zero, 1
    sw    $t6, 0x0020($s1)
    sw    $zero, 0x0024($s1)
    sw    $zero, 0x0028($s1)
    sw    $zero, 0x002C($s1)
    sw    $zero, 0x0030($s1)
    j     _k_done
_k_lap:
    sw    $zero, 0x0010($s1)
    addiu $t6, $zero, -1
    sw    $t6, 0x0014($s1)
    sw    $zero, 0x0018($s1)
    sw    $t6, 0x001C($s1)
    ori   $t7, $zero, 4
    sw    $t7, 0x0020($s1)
    sw    $t6, 0x0024($s1)
    sw    $zero, 0x0028($s1)
    sw    $t6, 0x002C($s1)
    sw    $zero, 0x0030($s1)
    j     _k_done
_k_sharp:
    sw    $zero, 0x0010($s1)
    addiu $t6, $zero, -1
    sw    $t6, 0x0014($s1)
    sw    $zero, 0x0018($s1)
    sw    $t6, 0x001C($s1)
    ori   $t7, $zero, 5
    sw    $t7, 0x0020($s1)
    sw    $t6, 0x0024($s1)
    sw    $zero, 0x0028($s1)
    sw    $t6, 0x002C($s1)
    sw    $zero, 0x0030($s1)
    j     _k_done
_k_emboss:
    addiu $t6, $zero, -2
    sw    $t6, 0x0010($s1)
    addiu $t6, $zero, -1
    sw    $t6, 0x0014($s1)
    sw    $zero, 0x0018($s1)
    sw    $t6, 0x001C($s1)
    ori   $t7, $zero, 1
    sw    $t7, 0x0020($s1)
    sw    $t7, 0x0024($s1)
    sw    $zero, 0x0028($s1)
    sw    $t7, 0x002C($s1)
    ori   $t7, $zero, 2
    sw    $t7, 0x0030($s1)
_k_done:
    lui   $t6, 0x0002
    or    $t5, $t5, $t6
    sw    $t5, 0x0004($s0)
    j     _main_loop

_mode_11:
    # Power Management Status Display on LEDR[17:16] | CLK_EN[4:0]
    lw    $t5, 0x3000($s0)
    lui   $t6, 0x0003
    or    $t5, $t5, $t6
    sw    $t5, 0x0004($s0)
    j     _main_loop

# =============================================================================
# Mode 00 Benchmark: Pure SW 9-Tap Convolution vs. DMA + 9-DSP Accelerator
# =============================================================================
_run_benchmark:
    addiu $sp, $sp, -8
    sw    $ra, 0($sp)

    # Clear SW_WIN (0x1200..0x1220)
    ori   $t0, $zero, 0x1200
    ori   $t1, $zero, 0
_clr_win:
    sw    $zero, 0($t0)
    addiu $t0, $t0, 4
    addiu $t1, $t1, 1
    ori   $t6, $zero, 9
    bne   $t1, $t6, _clr_win

    # --- 1. Pure Software 32-Sample 9-Tap Convolution (Shift-and-Add Mul) ---
    lw    $s3, 0x5008($s0)          # sw_start = CYCLE_CNT_LO
    ori   $s4, $zero, 0             # sample idx = 0..31
    ori   $s5, $zero, 0             # last sw_result
_sw_sample_loop:
    # Shift SW_WIN[0..7] <= SW_WIN[1..8]
    ori   $t0, $zero, 0x1200
    ori   $t1, $zero, 0
_sw_shift:
    lw    $t2, 4($t0)
    sw    $t2, 0($t0)
    addiu $t0, $t0, 4
    addiu $t1, $t1, 1
    ori   $t6, $zero, 8
    bne   $t1, $t6, _sw_shift

    # Load new sample SRAM_SRC[s4] into SW_WIN[8]
    sll   $t2, $s4, 2
    addiu $t2, $t2, 0x1100
    lw    $t3, 0($t2)
    sw    $t3, 0($t0)

    # 9-tap signed MAC via shift-and-add multiply
    ori   $s5, $zero, 0             # sum = 0
    ori   $t0, $zero, 0             # tap = 0..8
_sw_tap_loop:
    sll   $t1, $t0, 2
    addiu $t2, $t1, 0x1240          # &KERNEL[tap]
    addiu $t3, $t1, 0x1200          # &SW_WIN[tap]
    lw    $t4, 0($t2)               # k
    lw    $t5, 0($t3)               # x

    # Signed shift-and-add: prod = k * x
    ori   $t6, $zero, 0             # neg = 0
    slt   $t7, $t4, $zero
    beq   $t7, $zero, _k_pos
    subu  $t4, $zero, $t4
    xori  $t6, $t6, 1
_k_pos:
    slt   $t7, $t5, $zero
    beq   $t7, $zero, _x_pos
    subu  $t5, $zero, $t5
    xori  $t6, $t6, 1
_x_pos:
    ori   $t1, $zero, 0             # prod = 0
    ori   $t2, $zero, 16            # 16-bit multiplier loop
_mul_bit:
    andi  $t3, $t5, 1
    beq   $t3, $zero, _mul_skip
    addu  $t1, $t1, $t4
_mul_skip:
    sll   $t4, $t4, 1
    srl   $t5, $t5, 1
    addiu $t2, $t2, -1
    bne   $t2, $zero, _mul_bit
    beq   $t6, $zero, _mul_done
    subu  $t1, $zero, $t1
_mul_done:
    addu  $s5, $s5, $t1
    addiu $t0, $t0, 1
    ori   $t6, $zero, 9
    bne   $t0, $t6, _sw_tap_loop

    addiu $s4, $s4, 1
    ori   $t6, $zero, 32
    bne   $s4, $t6, _sw_sample_loop

    lw    $t0, 0x5008($s0)          # sw_end = CYCLE_CNT_LO
    subu  $s6, $t0, $s3             # $s6 = SW_CYCLES
    sw    $s6, 0x1010($zero)        # save sw_cycles
    sw    $s5, 0x1020($zero)        # save sw_result
    sw    $s6, 0x6004($s2)          # VGA SW_CYCLES_REG

    # --- 2. HW + DMA INCR4 9-DSP Accelerator Benchmark ---
    # Zero accelerator X0..X8, clear flags, set BATCH_CNT=32, AUTO_START|IRQ|SIGNED
    ori   $t0, $zero, 0x0040
    ori   $t1, $zero, 0
_clr_acc_x:
    addu  $t2, $s1, $t0
    sw    $zero, 0($t2)
    addiu $t0, $t0, 4
    addiu $t1, $t1, 1
    ori   $t6, $zero, 9
    bne   $t1, $t6, _clr_acc_x

    ori   $t0, $zero, 0x0012        # CLEAR_ACC | SIGNED_MODE
    sw    $t0, 0x0000($s1)
    ori   $t0, $zero, 2
    sw    $t0, 0x0004($s1)          # W1C ACCEL_STATUS
    sw    $zero, 0x1000($zero)      # dma_done_flag = 0
    ori   $t0, $zero, 32
    sw    $t0, 0x000C($s1)          # ACCEL_BATCH_CNT = 32
    ori   $t0, $zero, 0x001C        # AUTO_START_ON_X8 | IRQ_EN | SIGNED_MODE
    sw    $t0, 0x0000($s1)

    # Program DMA descriptors
    ori   $t0, $zero, 0x1100
    sw    $t0, 0x4000($s0)          # DMA_SRC = SRAM_SRC
    ori   $t0, $zero, 0x0070
    addu  $t0, $s1, $t0
    sw    $t0, 0x4004($s0)          # DMA_DST = ACCEL_STREAM_X (0x1000_0070)
    ori   $t0, $zero, 32
    sw    $t0, 0x4008($s0)          # DMA_LEN = 32 words

    # Start HW+DMA timing right when DMA launches
    lw    $s3, 0x5008($s0)          # hw_start = CYCLE_CNT_LO
    ori   $t0, $zero, 0x001B        # START|SRC_INC|DST_INC=0|IRQ_EN|BURST4
    sw    $t0, 0x400C($s0)
_wait_dma:
    lw    $t0, 0x1000($zero)        # wait for dma_done_flag set by ISR
    beq   $t0, $zero, _wait_dma
    nop                             # allow last 2-cycle MAC pipeline to drain
    nop
    nop
    lw    $t0, 0x5008($s0)          # hw_end = CYCLE_CNT_LO
    subu  $s7, $t0, $s3             # $s7 = HW_CYCLES
    lw    $t1, 0x0008($s1)          # $t1 = ACCEL_RESULT

    sw    $s7, 0x1014($zero)        # save hw_cycles
    sw    $t1, 0x1024($zero)        # save hw_result
    sw    $s7, 0x6008($s2)          # VGA HW_CYCLES_REG

    # Update VGA Tile Buffer B (0x2000_5000) with clamped edge output pattern
    ori   $t2, $zero, 0x5000
    addu  $t2, $s2, $t2
    andi  $t3, $t1, 0x00FF
    sll   $t4, $t3, 8
    or    $t3, $t3, $t4
    sll   $t4, $t3, 16
    or    $t3, $t3, $t4
    ori   $t5, $zero, 0
_fill_tile_b:
    sw    $t3, 0($t2)
    addiu $t2, $t2, 4
    addiu $t5, $t5, 1
    ori   $t6, $zero, 64
    bne   $t5, $t6, _fill_tile_b

    # Compute integer SPEEDUP = SW_CYCLES / HW_CYCLES (subtract loop)
    ori   $t2, $zero, 0             # quotient
    move  $t3, $s6
    beq   $s7, $zero, _sp_done
_sp_loop:
    sltu  $t4, $t3, $s7
    bne   $t4, $zero, _sp_done
    subu  $t3, $t3, $s7
    addiu $t2, $t2, 1
    j     _sp_loop
_sp_done:
    sw    $t2, 0x1018($zero)        # save speedup
    ori   $t0, $zero, 1
    sw    $t0, 0x101C($zero)        # bench_done = 1

    # Display benchmark summary row on VGA VRAM Row 4
    la    $a0, str_bench
    ori   $a1, $zero, 0x0500        # Row 4 (4 * 80 * 4 = 1280 = 0x500)
    ori   $a2, $zero, 0x0A00        # Bright Green on Black
    jal   _vga_puts

    lw    $ra, 0($sp)
    addiu $sp, $sp, 8
    jr    $ra

# =============================================================================
# Helper: Load Sobel Gx Kernel into KERNEL (0x1240) and ahb_mac_accel (K0..K8)
# =============================================================================
_load_sobel_kernel:
    addiu $t0, $zero, -1
    sw    $t0, 0x1240($zero)        # K0 = -1
    sw    $zero, 0x1244($zero)      # K1 = 0
    ori   $t1, $zero, 1
    sw    $t1, 0x1248($zero)        # K2 = 1
    addiu $t2, $zero, -2
    sw    $t2, 0x124C($zero)        # K3 = -2
    sw    $zero, 0x1250($zero)      # K4 = 0
    ori   $t3, $zero, 2
    sw    $t3, 0x1254($zero)        # K5 = 2
    sw    $t0, 0x1258($zero)        # K6 = -1
    sw    $zero, 0x125C($zero)      # K7 = 0
    sw    $t1, 0x1260($zero)        # K8 = 1

    sw    $t0, 0x0010($s1)
    sw    $zero, 0x0014($s1)
    sw    $t1, 0x0018($s1)
    sw    $t2, 0x001C($s1)
    sw    $zero, 0x0020($s1)
    sw    $t3, 0x0024($s1)
    sw    $t0, 0x0028($s1)
    sw    $zero, 0x002C($s1)
    sw    $t1, 0x0030($s1)
    jr    $ra

# =============================================================================
# Helper: _vga_puts($a0 = str_ptr, $a1 = vram_byte_off, $a2 = attr_shifted_8)
# =============================================================================
_vga_puts:
    addu  $t0, $s2, $a1
_vp_loop:
    lbu   $t1, 0($a0)
    beq   $t1, $zero, _vp_done
    or    $t1, $t1, $a2
    sw    $t1, 0($t0)
    addiu $a0, $a0, 1
    addiu $t0, $t0, 4
    j     _vp_loop
_vp_done:
    jr    $ra

# =============================================================================
# Helper: _uart_puts($a0 = str_ptr)
# =============================================================================
_uart_puts:
_up_loop:
    lbu   $t1, 0($a0)
    beq   $t1, $zero, _up_done
_up_wait:
    lw    $t2, 0x2008($s0)          # UART_STATUS
    andi  $t2, $t2, 0x0004          # TX_READY
    beq   $t2, $zero, _up_wait
    sw    $t1, 0x2000($s0)          # UART_TXDATA
    addiu $a0, $a0, 1
    j     _up_loop
_up_done:
    jr    $ra

# =============================================================================
# Read-Only String Constants
# =============================================================================
str_banner:
    .asciiz "NORA32 v2.0 // 50MHz PIPELINED MULTI-MASTER SOC"
str_uart_hdr:
    .asciiz "NORA32 v2.0\r\n"
str_bench:
    .asciiz "MODE 00: SW vs DMA+9DSP BENCHMARK COMPLETE"
str_active:
    .asciiz "CLK_CTRL: ACTIVE       "
str_gated:
    .asciiz "CLK_CTRL: GATED / SLEEP"
