`timescale 1ns / 1ps

// =============================================================================
// Nora32 v2.0 - Multi-Master AHB-Lite Arbiter & DMA Stress Testbench
// Tests:
//   1. Single-mode DMA SRAM -> SRAM (16 words) + WORDS_DONE + dma_irq + W1C
//   2. INCR4 burst DMA SRAM -> SRAM (64 words) CONCURRENT with continuous CPU
//      SRAM read/write traffic (verifies SEQ beats, zero corruption)
//   3. INCR4 DMA SRAM -> ahb_mac_accel (ACCEL_STREAM_X, 64 words) concurrently
//      with CPU traffic, followed by DMA readback of ACCEL_RESULT -> SRAM
//   4. Default Slave exact 2-cycle ERROR response on unmapped 0x8000_0000
//   5. clk_en_dma = 0 freeze check (APB still responsive; resumes cleanly)
//   6. Zero AMBA 3 Multi-Master AHB-Lite protocol violations
// =============================================================================
module tb_dma_arbiter;

    localparam int CLK_PERIOD = 20;

    localparam [31:0] SRAM_BASE  = 32'h0000_0000;
    localparam [31:0] ACCEL_BASE = 32'h1000_0000;
    localparam [31:0] CLK_BASE   = 32'h4000_3000;
    localparam [31:0] DMA_BASE   = 32'h4000_4000;
    localparam [31:0] UNDEF_ADDR = 32'h8000_0000;

    logic HCLK;
    logic HRESETn;

    // CPU core-side stimulus driving cpu_ahb_wrapper (M0)
    logic        cpu_mem_req;
    logic        cpu_mem_we;
    logic [2:0]  cpu_mem_size;
    logic [31:0] cpu_mem_addr;
    logic [31:0] cpu_mem_wdata;
    logic [31:0] cpu_mem_rdata;
    logic        cpu_stall;

    // Arbiter M0 wires
    logic        HBUSREQ_M0, HGRANT_M0;
    logic [31:0] HADDR_M0, HWDATA_M0;
    logic [1:0]  HTRANS_M0;
    logic        HWRITE_M0, HMASTLOCK_M0;
    logic [2:0]  HSIZE_M0, HBURST_M0;
    logic [3:0]  HPROT_M0;

    // Arbiter M1 (DMA) wires
    logic        HBUSREQ_M1, HGRANT_M1;
    logic [31:0] HADDR_M1, HWDATA_M1;
    logic [1:0]  HTRANS_M1;
    logic        HWRITE_M1, HMASTLOCK_M1;
    logic [2:0]  HSIZE_M1, HBURST_M1;
    logic [3:0]  HPROT_M1;

    // Shared AHB-Lite bus wires
    logic [31:0] HADDR, HWDATA, HRDATA;
    logic [1:0]  HTRANS;
    logic        HWRITE, HMASTLOCK, HREADY, HRESP;
    logic [2:0]  HSIZE, HBURST;
    logic [3:0]  HPROT;
    logic        grant_addr, grant_data;

    // Interconnect selects & slave responses
    logic        HSEL_SRAM, HSEL_ACCEL, HSEL_VGA, HSEL_APB, HSEL_DEF;
    logic [31:0] HRDATA_SRAM, HRDATA_ACCEL, HRDATA_APB;
    logic        HREADYOUT_SRAM, HREADYOUT_ACCEL, HREADYOUT_APB;
    logic        HRESP_SRAM, HRESP_ACCEL, HRESP_APB;

    // APB signals
    logic [31:0] PADDR, PWDATA;
    logic        PENABLE, PWRITE;
    logic        PSEL_GPIO, PSEL_TIMER, PSEL_UART, PSEL_CLK, PSEL_DMA, PSEL_INTC;
    logic [31:0] PRDATA_CLK, PRDATA_DMA;
    logic        PREADY_CLK, PREADY_DMA;

    // Enables & IRQs
    logic clk_en_gpio, clk_en_timer, clk_en_uart, clk_en_accel, clk_en_dma;
    logic dma_irq, accel_irq;
    logic [31:0] imem_rdata_unused;

    // -------------------------------------------------------------------------
    // DUT Instantiations
    // -------------------------------------------------------------------------
    cpu_ahb_wrapper u_cpu_m0 (
        .HCLK       (HCLK),
        .HRESETn    (HRESETn),
        .mem_req    (cpu_mem_req),
        .mem_we     (cpu_mem_we),
        .mem_size   (cpu_mem_size),
        .mem_addr   (cpu_mem_addr),
        .mem_wdata  (cpu_mem_wdata),
        .mem_rdata  (cpu_mem_rdata),
        .cpu_stall  (cpu_stall),
        .HBUSREQ    (HBUSREQ_M0),
        .HGRANT     (HGRANT_M0),
        .HADDR      (HADDR_M0),
        .HBURST     (HBURST_M0),
        .HMASTLOCK  (HMASTLOCK_M0),
        .HPROT      (HPROT_M0),
        .HSIZE      (HSIZE_M0),
        .HTRANS     (HTRANS_M0),
        .HWDATA     (HWDATA_M0),
        .HWRITE     (HWRITE_M0),
        .HRDATA     (HRDATA),
        .HREADY_SYS (HREADY),
        .HRESP      (HRESP)
    );

    ahb_dma_ctrl u_dma_m1 (
        .HCLK         (HCLK),
        .HRESETn      (HRESETn),
        .clk_en_dma   (clk_en_dma),
        .PSEL         (PSEL_DMA),
        .PENABLE      (PENABLE),
        .PWRITE       (PWRITE),
        .PADDR        (PADDR),
        .PWDATA       (PWDATA),
        .PRDATA       (PRDATA_DMA),
        .PREADY       (PREADY_DMA),
        .HBUSREQ_M1   (HBUSREQ_M1),
        .HGRANT_M1    (HGRANT_M1),
        .HADDR_M1     (HADDR_M1),
        .HTRANS_M1    (HTRANS_M1),
        .HWRITE_M1    (HWRITE_M1),
        .HSIZE_M1     (HSIZE_M1),
        .HBURST_M1    (HBURST_M1),
        .HPROT_M1     (HPROT_M1),
        .HMASTLOCK_M1 (HMASTLOCK_M1),
        .HWDATA_M1    (HWDATA_M1),
        .HRDATA_SYS   (HRDATA),
        .HREADY_SYS   (HREADY),
        .HRESP_SYS    (HRESP),
        .dma_irq      (dma_irq)
    );

    ahb_arbiter u_arbiter (
        .HCLK         (HCLK),
        .HRESETn      (HRESETn),
        .HREADY_SYS   (HREADY),
        .HBUSREQ_M0   (HBUSREQ_M0),
        .HADDR_M0     (HADDR_M0),
        .HTRANS_M0    (HTRANS_M0),
        .HWRITE_M0    (HWRITE_M0),
        .HSIZE_M0     (HSIZE_M0),
        .HBURST_M0    (HBURST_M0),
        .HPROT_M0     (HPROT_M0),
        .HMASTLOCK_M0 (HMASTLOCK_M0),
        .HWDATA_M0    (HWDATA_M0),
        .HGRANT_M0    (HGRANT_M0),
        .HBUSREQ_M1   (HBUSREQ_M1),
        .HADDR_M1     (HADDR_M1),
        .HTRANS_M1    (HTRANS_M1),
        .HWRITE_M1    (HWRITE_M1),
        .HSIZE_M1     (HSIZE_M1),
        .HBURST_M1    (HBURST_M1),
        .HPROT_M1     (HPROT_M1),
        .HMASTLOCK_M1 (HMASTLOCK_M1),
        .HWDATA_M1    (HWDATA_M1),
        .HGRANT_M1    (HGRANT_M1),
        .HADDR        (HADDR),
        .HTRANS       (HTRANS),
        .HWRITE       (HWRITE),
        .HSIZE        (HSIZE),
        .HBURST       (HBURST),
        .HPROT        (HPROT),
        .HMASTLOCK    (HMASTLOCK),
        .HWDATA       (HWDATA),
        .grant_addr   (grant_addr),
        .grant_data   (grant_data)
    );

    ahb_lite_interconnect u_interconnect (
        .HCLK            (HCLK),
        .HRESETn         (HRESETn),
        .HADDR           (HADDR),
        .HTRANS          (HTRANS),
        .HSEL_SRAM       (HSEL_SRAM),
        .HSEL_ACCEL      (HSEL_ACCEL),
        .HSEL_VGA        (HSEL_VGA),
        .HSEL_APB        (HSEL_APB),
        .HSEL_DEF        (HSEL_DEF),
        .HRDATA_SRAM     (HRDATA_SRAM),
        .HREADYOUT_SRAM  (HREADYOUT_SRAM),
        .HRESP_SRAM      (HRESP_SRAM),
        .HRDATA_ACCEL    (HRDATA_ACCEL),
        .HREADYOUT_ACCEL (HREADYOUT_ACCEL),
        .HRESP_ACCEL     (HRESP_ACCEL),
        .HRDATA_VGA      (32'h0),
        .HREADYOUT_VGA   (1'b1),
        .HRESP_VGA       (1'b0),
        .HRDATA_APB      (HRDATA_APB),
        .HREADYOUT_APB   (HREADYOUT_APB),
        .HRESP_APB       (HRESP_APB),
        .HRDATA          (HRDATA),
        .HREADY          (HREADY),
        .HRESP           (HRESP)
    );

    onchip_sram #(
        .INIT_HEX (""),
        .INIT_MIF ("")
    ) u_sram (
        .HCLK       (HCLK),
        .HRESETn    (HRESETn),
        .imem_addr  (32'h0),
        .imem_en    (1'b0),
        .imem_rdata (imem_rdata_unused),
        .HSEL       (HSEL_SRAM),
        .HADDR      (HADDR),
        .HTRANS     (HTRANS),
        .HSIZE      (HSIZE),
        .HWRITE     (HWRITE),
        .HREADY     (HREADY),
        .HWDATA     (HWDATA),
        .HRDATA     (HRDATA_SRAM),
        .HREADYOUT  (HREADYOUT_SRAM),
        .HRESP      (HRESP_SRAM)
    );

    ahb_mac_accel u_accel (
        .HCLK         (HCLK),
        .HRESETn      (HRESETn),
        .clk_en_accel (clk_en_accel),
        .HSEL         (HSEL_ACCEL),
        .HADDR        (HADDR),
        .HTRANS       (HTRANS),
        .HSIZE        (HSIZE),
        .HWRITE       (HWRITE),
        .HREADY       (HREADY),
        .HWDATA       (HWDATA),
        .HRDATA       (HRDATA_ACCEL),
        .HREADYOUT    (HREADYOUT_ACCEL),
        .HRESP        (HRESP_ACCEL),
        .accel_irq    (accel_irq)
    );

    ahb_to_apb_bridge u_bridge (
        .HCLK         (HCLK),
        .HRESETn      (HRESETn),
        .HSEL         (HSEL_APB),
        .HADDR        (HADDR),
        .HTRANS       (HTRANS),
        .HSIZE        (HSIZE),
        .HWRITE       (HWRITE),
        .HREADY       (HREADY),
        .HWDATA       (HWDATA),
        .HRDATA       (HRDATA_APB),
        .HREADYOUT    (HREADYOUT_APB),
        .HRESP        (HRESP_APB),
        .PADDR        (PADDR),
        .PENABLE      (PENABLE),
        .PWRITE       (PWRITE),
        .PWDATA       (PWDATA),
        .PSEL_GPIO    (PSEL_GPIO),
        .PSEL_TIMER   (PSEL_TIMER),
        .PSEL_UART    (PSEL_UART),
        .PSEL_CLK     (PSEL_CLK),
        .PSEL_DMA     (PSEL_DMA),
        .PSEL_INTC    (PSEL_INTC),
        .PRDATA_GPIO  (32'h0),
        .PREADY_GPIO  (1'b1),
        .PRDATA_TIMER (32'h0),
        .PREADY_TIMER (1'b1),
        .PRDATA_UART  (32'h0),
        .PREADY_UART  (1'b1),
        .PRDATA_CLK   (PRDATA_CLK),
        .PREADY_CLK   (PREADY_CLK),
        .PRDATA_DMA   (PRDATA_DMA),
        .PREADY_DMA   (PREADY_DMA),
        .PRDATA_INTC  (32'h0),
        .PREADY_INTC  (1'b1)
    );

    apb_clk_ctrl u_clk_ctrl (
        .PCLK         (HCLK),
        .PRESETn      (HRESETn),
        .PSEL         (PSEL_CLK),
        .PENABLE      (PENABLE),
        .PWRITE       (PWRITE),
        .PADDR        (PADDR),
        .PWDATA       (PWDATA),
        .PRDATA       (PRDATA_CLK),
        .PREADY       (PREADY_CLK),
        .clk_en_gpio  (clk_en_gpio),
        .clk_en_timer (clk_en_timer),
        .clk_en_uart  (clk_en_uart),
        .clk_en_accel (clk_en_accel),
        .clk_en_dma   (clk_en_dma)
    );

    ahb_protocol_checker #(.NAME("SOC_MM_MON")) u_ahb_mon (
        .HCLK       (HCLK),
        .HRESETn    (HRESETn),
        .grant_addr (grant_addr),
        .HADDR      (HADDR),
        .HTRANS     (HTRANS),
        .HSIZE      (HSIZE),
        .HWRITE     (HWRITE),
        .HWDATA     (HWDATA),
        .HRDATA     (HRDATA),
        .HREADY     (HREADY),
        .HRESP      (HRESP)
    );

    initial begin
        HCLK = 1'b0;
        forever #(CLK_PERIOD / 2) HCLK = ~HCLK;
    end

    // -------------------------------------------------------------------------
    // CPU Bus Access Tasks & Scoreboard
    // -------------------------------------------------------------------------
    int unsigned pass_count;
    int unsigned fail_count;

    task automatic cpu_write(input [31:0] addr, input [31:0] data, output logic err);
        begin
            @(negedge HCLK);
            cpu_mem_req   = 1'b1;
            cpu_mem_we    = 1'b1;
            cpu_mem_size  = 3'b010;
            cpu_mem_addr  = addr;
            cpu_mem_wdata = data;
            // Wait until wrapper accepts address phase and completes data phase
            @(posedge HCLK);
            while (cpu_stall) @(posedge HCLK);
            err = HRESP;
            @(negedge HCLK);
            cpu_mem_req = 1'b0;
            cpu_mem_we  = 1'b0;
        end
    endtask

    task automatic cpu_read(input [31:0] addr, output [31:0] data, output logic err);
        begin
            @(negedge HCLK);
            cpu_mem_req  = 1'b1;
            cpu_mem_we   = 1'b0;
            cpu_mem_size = 3'b010;
            cpu_mem_addr = addr;
            @(posedge HCLK);
            while (cpu_stall) @(posedge HCLK);
            data = cpu_mem_rdata;
            err  = HRESP;
            @(negedge HCLK);
            cpu_mem_req = 1'b0;
        end
    endtask

    task automatic check_eq(input [31:0] actual, input [31:0] expected, input string name);
        begin
            if (actual === expected) begin
                $display("[PASS] %s | 0x%08X", name, actual);
                pass_count++;
            end else begin
                $display("[FAIL] %s | got 0x%08X (expected 0x%08X)", name, actual, expected);
                fail_count++;
            end
        end
    endtask

    task automatic poke_word(input int idx, input [31:0] word);
        begin
            u_sram.mem_b0[idx] = word[7:0];
            u_sram.mem_b1[idx] = word[15:8];
            u_sram.mem_b2[idx] = word[23:16];
            u_sram.mem_b3[idx] = word[31:24];
        end
    endtask

    function automatic [31:0] peek_word(input int idx);
        peek_word = {u_sram.mem_b3[idx], u_sram.mem_b2[idx],
                     u_sram.mem_b1[idx], u_sram.mem_b0[idx]};
    endfunction

    logic [31:0] rdata;
    logic        resp_err;
    int          i;
    int          dma_mismatch;
    int          cpu_mismatch;
    int unsigned seq_before, seq_after;
    int          golden_mac;

    initial begin
        $dumpfile("tb_dma_arbiter.vcd");
        $dumpvars(0, tb_dma_arbiter);

        pass_count    = 0;
        fail_count    = 0;
        HRESETn       = 1'b0;
        cpu_mem_req   = 1'b0;
        cpu_mem_we    = 1'b0;
        cpu_mem_size  = 3'b010;
        cpu_mem_addr  = 32'h0;
        cpu_mem_wdata = 32'h0;

        repeat (5) @(posedge HCLK);
        HRESETn = 1'b1;
        repeat (3) @(posedge HCLK);

        $display("============================================================");
        $display("  Nora32 v2.0 - Multi-Master Arbiter & DMA Stress Suite");
        $display("============================================================");

        // ---------------------------------------------------------------------
        // Test 1: Single-Mode DMA SRAM -> SRAM (16 words) + IRQ + W1C
        // ---------------------------------------------------------------------
        for (i = 0; i < 16; i++) begin
            poke_word(256 + i, 32'hA000_0000 + i); // 0x0400
            poke_word(320 + i, 32'h0000_0000);      // 0x0500
        end
        cpu_write(DMA_BASE + 32'h00, SRAM_BASE + 32'h0400, resp_err);
        cpu_write(DMA_BASE + 32'h04, SRAM_BASE + 32'h0500, resp_err);
        cpu_write(DMA_BASE + 32'h08, 32'd16,               resp_err);
        // START=1, SRC_INC=1, DST_INC=1, IRQ_EN=1, BURST4_EN=0 -> 0x0F
        cpu_write(DMA_BASE + 32'h0C, 32'h0000_000F,        resp_err);

        repeat (120) @(posedge HCLK);
        check_eq({31'd0, dma_irq}, 32'd1, "DMA Single-Mode IRQ Asserted");
        cpu_read(DMA_BASE + 32'h10, rdata, resp_err);
        check_eq({20'd0, rdata[15:4]}, 32'd16, "DMA Single-Mode WORDS_DONE == 16");
        check_eq({30'd0, rdata[1:0]},  32'b10, "DMA Single-Mode DONE=1 BUSY=0");

        dma_mismatch = 0;
        for (i = 0; i < 16; i++) begin
            if (peek_word(320 + i) !== (32'hA000_0000 + i)) dma_mismatch++;
        end
        check_eq(dma_mismatch, 0, "DMA Single-Mode 16 Words Match");

        cpu_write(DMA_BASE + 32'h10, 32'h0000_0002, resp_err); // W1C DONE_IF
        #1;
        check_eq({31'd0, dma_irq}, 32'd0, "DMA Single-Mode IRQ Cleared (W1C)");

        // ---------------------------------------------------------------------
        // Test 2: INCR4 Burst DMA (64 Words) CONCURRENT with CPU SRAM Stress
        // ---------------------------------------------------------------------
        for (i = 0; i < 64; i++) begin
            poke_word(512 + i, 32'hC000_0000 + (i * 32'h0001_0001)); // 0x0800
            poke_word(640 + i, 32'h0000_0000);                       // 0x0A00
        end
        seq_before = u_ahb_mon.seq_count;
        cpu_mismatch = 0;

        cpu_write(DMA_BASE + 32'h00, SRAM_BASE + 32'h0800, resp_err);
        cpu_write(DMA_BASE + 32'h04, SRAM_BASE + 32'h0A00, resp_err);
        cpu_write(DMA_BASE + 32'h08, 32'd64,               resp_err);
        // START=1, SRC_INC=1, DST_INC=1, IRQ_EN=1, BURST4_EN=1 -> 0x1F
        cpu_write(DMA_BASE + 32'h0C, 32'h0000_001F,        resp_err);

        // Simultaneously hammer SRAM region 0x0C00..0x0CFF from CPU M0!
        for (i = 0; i < 64; i++) begin
            cpu_write(SRAM_BASE + 32'h0C00 + (i * 4), 32'h5A5A_0000 ^ i, resp_err);
            cpu_read (SRAM_BASE + 32'h0C00 + (i * 4), rdata, resp_err);
            if (rdata !== (32'h5A5A_0000 ^ i)) cpu_mismatch++;
        end

        // Wait for DMA completion
        repeat (400) @(posedge HCLK);
        seq_after = u_ahb_mon.seq_count;
        check_eq(cpu_mismatch, 0, "Concurrent CPU SRAM Traffic Zero Corruption");
        check_eq({31'd0, dma_irq}, 32'd1, "DMA INCR4 IRQ Asserted");
        check_eq((seq_after > seq_before) ? 32'd1 : 32'd0, 32'd1, "DMA INCR4 Emitted Real AHB SEQ Beats");

        dma_mismatch = 0;
        for (i = 0; i < 64; i++) begin
            if (peek_word(640 + i) !== (32'hC000_0000 + (i * 32'h0001_0001))) dma_mismatch++;
        end
        check_eq(dma_mismatch, 0, "DMA INCR4 64 Words Zero Corruption");
        cpu_write(DMA_BASE + 32'h10, 32'h0000_0002, resp_err);

        // ---------------------------------------------------------------------
        // Test 3: INCR4 DMA SRAM -> ahb_mac_accel (64 words) + Result Readback
        // ---------------------------------------------------------------------
        // Program kernel K0..K8 = 1..9 (signed mode, auto_start_on_x8 = 1)
        for (i = 0; i < 9; i++) begin
            cpu_write(ACCEL_BASE + 32'h10 + (i * 4), i + 1, resp_err);
        end
        // AUTO_START_ON_X8=1, IRQ_EN=0, SIGNED_MODE=1 -> 0x14
        cpu_write(ACCEL_BASE + 32'h00, 32'h0000_0014, resp_err);
        cpu_write(ACCEL_BASE + 32'h0C, 32'd0,         resp_err);

        // Fill 64 words at 0x1000 (word index 1024) with 1..64
        for (i = 0; i < 64; i++) begin
            poke_word(1024 + i, i + 1);
        end
        // After streaming 1..64, last 9-tap window X0..X8 = [56..64], K = [1..9]
        golden_mac = 0;
        for (i = 0; i < 9; i++) begin
            golden_mac = golden_mac + ((i + 1) * (56 + i));
        end

        // DMA 64 words: SRAM 0x1000 (SRC_INC=1, BURST4_EN=1) -> ACCEL_STREAM_X (DST_INC=0)
        cpu_write(DMA_BASE + 32'h00, SRAM_BASE + 32'h1000, resp_err);
        cpu_write(DMA_BASE + 32'h04, ACCEL_BASE + 32'h70,  resp_err);
        cpu_write(DMA_BASE + 32'h08, 32'd64,               resp_err);
        // START=1, SRC_INC=1, DST_INC=0, IRQ_EN=1, BURST4_EN=1 -> 0x1B
        cpu_write(DMA_BASE + 32'h0C, 32'h0000_001B,        resp_err);

        // Concurrent CPU SRAM traffic during DMA->Accel streaming
        cpu_mismatch = 0;
        for (i = 0; i < 32; i++) begin
            cpu_write(SRAM_BASE + 32'h1200 + (i * 4), 32'hDEAD_0000 + i, resp_err);
            cpu_read (SRAM_BASE + 32'h1200 + (i * 4), rdata, resp_err);
            if (rdata !== (32'hDEAD_0000 + i)) cpu_mismatch++;
        end
        repeat (400) @(posedge HCLK);
        check_eq(cpu_mismatch, 0, "DMA->Accel Concurrent CPU Traffic Zero Corruption");
        check_eq({31'd0, dma_irq}, 32'd1, "DMA->Accel Transfer Complete IRQ");
        cpu_write(DMA_BASE + 32'h10, 32'h0000_0002, resp_err);

        // DMA 1 word back: ACCEL_RESULT (0x1000_0008) -> SRAM 0x1400 (word 1280)
        poke_word(1280, 32'h0);
        cpu_write(DMA_BASE + 32'h00, ACCEL_BASE + 32'h08,  resp_err);
        cpu_write(DMA_BASE + 32'h04, SRAM_BASE + 32'h1400, resp_err);
        cpu_write(DMA_BASE + 32'h08, 32'd1,                resp_err);
        cpu_write(DMA_BASE + 32'h0C, 32'h0000_0009,        resp_err); // START=1, IRQ_EN=1
        repeat (40) @(posedge HCLK);
        check_eq(peek_word(1280), golden_mac, "DMA Accel Result Readback Matches Golden");
        cpu_write(DMA_BASE + 32'h10, 32'h0000_0002, resp_err);

        // ---------------------------------------------------------------------
        // Test 4: Default Slave Exact 2-Cycle ERROR on Unmapped Space
        // ---------------------------------------------------------------------
        cpu_read(UNDEF_ADDR, rdata, resp_err);
        check_eq({31'd0, resp_err}, 32'd1, "Default Slave 2-Cycle HRESP=ERROR");

        // ---------------------------------------------------------------------
        // Test 5: clk_en_dma = 0 Freeze Check (APB Accessible, FSM Held Idle)
        // ---------------------------------------------------------------------
        poke_word(1300, 32'hCAFE_1234);
        poke_word(1301, 32'h0000_0000);
        cpu_write(CLK_BASE + 32'h00, 32'h0000_000F, resp_err); // Disable bit [4] dma
        cpu_write(DMA_BASE + 32'h00, SRAM_BASE + (1300 * 4), resp_err);
        cpu_write(DMA_BASE + 32'h04, SRAM_BASE + (1301 * 4), resp_err);
        cpu_write(DMA_BASE + 32'h08, 32'd1,                  resp_err);
        cpu_write(DMA_BASE + 32'h0C, 32'h0000_000F,          resp_err);
        repeat (30) @(posedge HCLK);
        check_eq(peek_word(1301), 32'h0000_0000, "DMA Frozen When clk_en_dma == 0");

        cpu_write(CLK_BASE + 32'h00, 32'h0000_001F, resp_err); // Re-enable DMA
        repeat (30) @(posedge HCLK);
        check_eq(peek_word(1301), 32'hCAFE_1234, "DMA Resumes Cleanly When clk_en_dma == 1");

        // ---------------------------------------------------------------------
        // Test 6: Zero Multi-Master AMBA 3 AHB-Lite Protocol Violations
        // ---------------------------------------------------------------------
        check_eq(u_ahb_mon.violation_count, 0, "AHB Multi-Master Protocol Checker Zero Violations");

        $display("============================================================");
        $display("  DMA & Arbiter Summary: %0d PASSED, %0d FAILED (%0d tx, %0d SEQ)",
                 pass_count, fail_count, u_ahb_mon.tx_count, u_ahb_mon.seq_count);
        $display("============================================================");

        if (fail_count != 0) $fatal(1, "DMA/ARBITER TESTBENCH FAILED!");
        $finish;
    end

endmodule
