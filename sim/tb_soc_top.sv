`timescale 1ns / 1ps

// =============================================================================
// Nora32 v2.0 - Full-System SoC Regression Testbench
// Instantiates: soc_pll_reset + nora32_soc_top + Multi-Master AHB Checker
// Verifies:
//   1. Reset & PLL lock sequence
//   2. Mode 00 SW vs. HW+DMA benchmark: bit-exact match AND SW_CYCLES > HW_CYCLES * 10
//   3. Multi-source IRQ handling (timer_irq, dma_irq, accel_irq)
//   4. Clock-gating freeze (SW[15]=1) and resume (SW[15]=0)
//   5. VGA VRAM banner writes and UART TX decoded ASCII output
//   6. Zero AMBA 3 Multi-Master AHB-Lite protocol violations
// =============================================================================
module tb_soc_top;

    localparam int CLK_PERIOD = 20;           // 50 MHz board oscillator
    localparam int FAST_BAUD  = 12_500_000;   // 4 clocks/bit for fast sim
    localparam int BIT_CLKS   = 50_000_000 / FAST_BAUD;

    logic        clk_50;
    logic        key0_n;
    logic        hclk, vga_clk, pll_locked, hreset_n, vga_rst_n;

    logic [17:0] gpio_sw_in;
    logic [17:0] gpio_ledr_out;
    logic        uart_txd;
    logic        uart_rxd;
    logic        vga_hs, vga_vs, vga_blank_n, vga_sync_n;
    logic [7:0]  vga_r, vga_g, vga_b;

    logic [31:0] dbg_pc;
    logic        dbg_soc_irq;
    logic        dbg_timer_irq;
    logic        dbg_dma_irq;
    logic        dbg_accel_irq;
    logic        dbg_uart_rx_irq;
    logic        dbg_grant_addr;

    soc_pll_reset u_pll_rst (
        .clk_50     (clk_50),
        .key0_n     (key0_n),
        .hclk       (hclk),
        .vga_clk    (vga_clk),
        .pll_locked (pll_locked),
        .hreset_n   (hreset_n),
        .vga_rst_n  (vga_rst_n)
    );

    nora32_soc_top #(
        .CLK_FREQ       (50_000_000),
        .UART_BAUD_RATE (FAST_BAUD),
        .TIMER_RELOAD   (32'd1500),
        .INIT_HEX       ("../sw/firmware.hex"),
        .INIT_MIF       ("../sw/firmware.mif"),
        .FONT_HEX       ("../sw/vga_font.hex"),
        .FONT_MIF       ("../sw/vga_font.mif")
    ) u_soc (
        .HCLK            (hclk),
        .HRESETn         (hreset_n),
        .VGA_CLK         (vga_clk),
        .VGA_RSTn        (vga_rst_n),
        .gpio_sw_in      (gpio_sw_in),
        .gpio_ledr_out   (gpio_ledr_out),
        .uart_txd        (uart_txd),
        .uart_rxd        (uart_rxd),
        .vga_hs          (vga_hs),
        .vga_vs          (vga_vs),
        .vga_blank_n     (vga_blank_n),
        .vga_sync_n      (vga_sync_n),
        .vga_r           (vga_r),
        .vga_g           (vga_g),
        .vga_b           (vga_b),
        .dbg_pc          (dbg_pc),
        .dbg_soc_irq     (dbg_soc_irq),
        .dbg_timer_irq   (dbg_timer_irq),
        .dbg_dma_irq     (dbg_dma_irq),
        .dbg_accel_irq   (dbg_accel_irq),
        .dbg_uart_rx_irq (dbg_uart_rx_irq),
        .dbg_grant_addr  (dbg_grant_addr)
    );

    ahb_protocol_checker #(.NAME("NORA32_SOC_MON")) u_ahb_mon (
        .HCLK       (u_soc.HCLK),
        .HRESETn    (u_soc.HRESETn),
        .grant_addr (u_soc.grant_addr),
        .HADDR      (u_soc.HADDR),
        .HTRANS     (u_soc.HTRANS),
        .HSIZE      (u_soc.HSIZE),
        .HWRITE     (u_soc.HWRITE),
        .HWDATA     (u_soc.HWDATA),
        .HRDATA     (u_soc.HRDATA),
        .HREADY     (u_soc.HREADY),
        .HRESP      (u_soc.HRESP)
    );

    initial begin
        clk_50 = 1'b0;
        forever #(CLK_PERIOD / 2) clk_50 = ~clk_50;
    end

    // Serial UART 8N1 Decoder capturing startup banner
    byte         uart_buf [0:31];
    int          uart_len = 0;
    logic [7:0]  rx_byte;

    initial begin : uart_dec
        @(posedge hreset_n);
        forever begin
            @(negedge uart_txd);
            repeat (BIT_CLKS / 2) @(posedge hclk);
            if (uart_txd === 1'b0) begin
                for (int b = 0; b < 8; b++) begin
                    repeat (BIT_CLKS) @(posedge hclk);
                    rx_byte[b] = uart_txd;
                end
                repeat (BIT_CLKS) @(posedge hclk);
                if (uart_len < 32) begin
                    uart_buf[uart_len] = rx_byte;
                    uart_len++;
                end
            end
        end
    end

    function automatic [31:0] peek_sram(input int byte_addr);
        int idx;
        begin
            idx = byte_addr >> 2;
            peek_sram = {u_soc.u_onchip_sram.mem_b3[idx],
                         u_soc.u_onchip_sram.mem_b2[idx],
                         u_soc.u_onchip_sram.mem_b1[idx],
                         u_soc.u_onchip_sram.mem_b0[idx]};
        end
    endfunction

    int unsigned pass_count;
    int unsigned fail_count;

    task automatic check_true(input logic cond, input string name);
        begin
            if (cond === 1'b1) begin
                $display("[PASS] %s", name);
                pass_count++;
            end else begin
                $display("[FAIL] %s", name);
                fail_count++;
            end
        end
    endtask

    logic [31:0] sw_cyc, hw_cyc, speedup_val, sw_res, hw_res;
    logic [31:0] dma_done, tmr_ticks, acc_irqs;
    logic [31:0] ticks_frozen_a, ticks_frozen_b, ticks_resumed;
    int          wait_cnt;
    string       uart_str;
    int          i;
    logic [47:0] vram_hdr;

    initial begin
        pass_count = 0;
        fail_count = 0;
        key0_n     = 1'b0;
        gpio_sw_in = 18'h00000;
        uart_rxd   = 1'b1;

        $display("============================================================");
        $display("  Nora32 v2.0 - Full-System SoC Regression Testbench");
        $display("============================================================");

        // 1. Reset & PLL lock sequence
        repeat (4) @(posedge clk_50);
        check_true(hreset_n === 1'b0 && vga_rst_n === 1'b0 && pll_locked === 1'b0,
                   "Reset & PLL Unlocked Initially");

        key0_n = 1'b1;
        repeat (20) @(posedge clk_50);
        check_true(pll_locked === 1'b1 && hreset_n === 1'b1 && vga_rst_n === 1'b1,
                   "PLL Locked & Dual Resets Released");

        // 2. Wait for Mode 00 Benchmark completion (bench_done at 0x101C == 1)
        wait_cnt = 0;
        while ((peek_sram(32'h101C) !== 32'd1) && (wait_cnt < 2500)) begin
            repeat (100) @(posedge hclk);
            wait_cnt++;
        end
        check_true(peek_sram(32'h101C) === 32'd1, "Mode 00 Benchmark Completed Within Timeout");

        sw_cyc      = peek_sram(32'h1010);
        hw_cyc      = peek_sram(32'h1014);
        speedup_val = peek_sram(32'h1018);
        sw_res      = peek_sram(32'h1020);
        hw_res      = peek_sram(32'h1024);
        dma_done    = peek_sram(32'h1000);
        tmr_ticks   = peek_sram(32'h1004);
        acc_irqs    = peek_sram(32'h1008);

        $display("  [BENCH] SW_CYCLES  = %0d", sw_cyc);
        $display("  [BENCH] HW_CYCLES  = %0d", hw_cyc);
        $display("  [BENCH] SPEEDUP    = %0dx", speedup_val);
        $display("  [BENCH] SW_RESULT  = 0x%08X (%0d)", sw_res, $signed(sw_res));
        $display("  [BENCH] HW_RESULT  = 0x%08X (%0d)", hw_res, $signed(hw_res));
        $display("  [IRQS]  timer=%0d, dma_done=%0d, accel=%0d", tmr_ticks, dma_done, acc_irqs);

        check_true(sw_res === hw_res, "SW vs HW+DMA Result Bit-Exact Match");
        check_true((hw_cyc > 0) && (sw_cyc > (hw_cyc * 10)),
                   "HW+DMA Speedup > 10x Over Pure Software");
        check_true(u_soc.u_vga_ctrl.sw_cycles_reg === sw_cyc &&
                   u_soc.u_vga_ctrl.hw_cycles_reg === hw_cyc,
                   "VGA Telemetry Registers Updated with Benchmark Cycles");

        // 3. Multi-source IRQ handling
        check_true(tmr_ticks > 0,     "Multi-Source ISR Serviced timer_irq");
        check_true(dma_done === 32'd1,"Multi-Source ISR Serviced dma_irq");
        check_true(acc_irqs > 0,      "Multi-Source ISR Serviced accel_irq");

        // 4. Clock-gating freeze (SW[15] = 1) and resume (SW[15] = 0)
        gpio_sw_in = 18'h08000; // SW[15] = 1 (Gate timer, accel, dma)
        repeat (1000) @(posedge hclk);
        check_true(u_soc.clk_en_timer === 1'b0 &&
                   u_soc.clk_en_accel === 1'b0 &&
                   u_soc.clk_en_dma   === 1'b0,
                   "Clock Gating Disabled Timer/Accel/DMA Enables (SW[15]=1)");
        ticks_frozen_a = peek_sram(32'h1004);
        repeat (4000) @(posedge hclk);
        ticks_frozen_b = peek_sram(32'h1004);
        check_true(ticks_frozen_a === ticks_frozen_b, "Timer Ticks Frozen While Clock-Gated");

        gpio_sw_in = 18'h00000; // Resume all clocks
        repeat (4000) @(posedge hclk);
        ticks_resumed = peek_sram(32'h1004);
        check_true(u_soc.clk_en_timer === 1'b1 &&
                   u_soc.clk_en_accel === 1'b1 &&
                   u_soc.clk_en_dma   === 1'b1,
                   "Clock Gating Restored All 5 Enables (SW[15]=0)");
        check_true(ticks_resumed > ticks_frozen_b, "Timer Ticks Resume Cleanly After Un-Gate");

        // 5. VGA VRAM Banner & UART TX ASCII Verification
        vram_hdr = {u_soc.u_vga_ctrl.vram_lo[0],
                    u_soc.u_vga_ctrl.vram_lo[1],
                    u_soc.u_vga_ctrl.vram_lo[2],
                    u_soc.u_vga_ctrl.vram_lo[3],
                    u_soc.u_vga_ctrl.vram_lo[4],
                    u_soc.u_vga_ctrl.vram_lo[5]};
        check_true(vram_hdr === "NORA32", "VGA Character VRAM Row 0 Starts With 'NORA32'");

        uart_str = "";
        for (i = 0; i < uart_len && i < 6; i++) begin
            uart_str = {uart_str, string'(uart_buf[i])};
        end
        $display("  [UART]  Decoded %0d bytes, prefix='%s'", uart_len, uart_str);
        check_true(uart_len >= 6 && uart_str == "NORA32", "UART TX Decoded 'NORA32' Banner");

        // 6. Multi-Master AMBA 3 AHB-Lite Protocol Checker
        check_true(u_ahb_mon.violation_count == 0, "AHB Multi-Master Protocol Checker Zero Violations");

        $display("============================================================");
        $display("  Nora32 Full-SoC Summary: %0d PASSED, %0d FAILED (%0d tx, %0d SEQ)",
                 pass_count, fail_count, u_ahb_mon.tx_count, u_ahb_mon.seq_count);
        $display("============================================================");

        if (fail_count != 0) $fatal(1, "FULL-SOC REGRESSION FAILED!");
        $finish;
    end

endmodule
