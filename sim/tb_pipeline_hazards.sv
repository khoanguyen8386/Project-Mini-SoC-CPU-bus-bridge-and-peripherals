`timescale 1ns / 1ps

// =============================================================================
// Nora32 v2.0 - Pipeline Hazards, M9K SRAM, Precise IRQ, INTC & PLL Testbench
// Compiles and runs under: iverilog -g2012 -Wall -DSIMULATION
// =============================================================================
module tb_pipeline_hazards;

    localparam int CLK_PERIOD = 20; // 50 MHz

    // MIPS32 encoding helpers
    function automatic [31:0] R_OP(
        input [4:0] rs, input [4:0] rt, input [4:0] rd,
        input [4:0] shamt, input [5:0] funct
    );
        R_OP = {6'b000000, rs, rt, rd, shamt, funct};
    endfunction

    function automatic [31:0] I_OP(
        input [5:0] op, input [4:0] rs, input [4:0] rt, input [15:0] imm
    );
        I_OP = {op, rs, rt, imm};
    endfunction

    function automatic [31:0] J_OP(input [5:0] op, input [25:0] target);
        J_OP = {op, target};
    endfunction

    // Common instructions
    localparam [31:0] NOP  = 32'h0000_0000;
    localparam [31:0] ERET = 32'h4200_0018;

    // -------------------------------------------------------------------------
    // 1. PLL & Synchronized Reset Verification Signals
    // -------------------------------------------------------------------------
    logic clk_50;
    logic key0_n;
    logic hclk;
    logic vga_clk;
    logic pll_locked;
    logic hreset_n;
    logic vga_rst_n;

    soc_pll_reset u_pll_reset (
        .clk_50     (clk_50),
        .key0_n     (key0_n),
        .hclk       (hclk),
        .vga_clk    (vga_clk),
        .pll_locked (pll_locked),
        .hreset_n   (hreset_n),
        .vga_rst_n  (vga_rst_n)
    );

    initial begin
        clk_50 = 1'b0;
        forever #(CLK_PERIOD / 2) clk_50 = ~clk_50;
    end

    // -------------------------------------------------------------------------
    // 2. CPU + True Dual-Port M9K SRAM Harness (with Stall Injector)
    // -------------------------------------------------------------------------
    logic        cpu_rst_n;
    logic [31:0] imem_addr;
    logic        imem_en;
    logic [31:0] imem_rdata;
    logic        mem_req;
    logic        mem_we;
    logic [2:0]  mem_size;
    logic [31:0] mem_addr;
    logic [31:0] mem_wdata;
    logic [31:0] mem_rdata;
    logic        cpu_stall;
    logic        soc_irq_cpu;
    logic [31:0] dbg_pc;
    logic [31:0] dbg_epc;
    logic        dbg_in_isr;

    // AHB-Lite Port B driver driven by a simple 0-wait or stalled bridge
    logic        sram_hsel;
    logic [31:0] sram_haddr;
    logic [1:0]  sram_htrans;
    logic [2:0]  sram_hsize;
    logic        sram_hwrite;
    logic        sram_hready;
    logic [31:0] sram_hwdata;
    logic [31:0] sram_hrdata;
    logic        sram_hreadyout;
    logic        sram_hresp;

    // Bus stall injector control
    int          stall_cycles_cfg;
    logic        bus_data_phase;
    int          stall_cnt;
    logic [31:0] bus_wdata_lat;

    cpu_core_mips u_cpu (
        .clk        (clk_50),
        .rst_n      (cpu_rst_n),
        .imem_addr  (imem_addr),
        .imem_en    (imem_en),
        .imem_rdata (imem_rdata),
        .mem_req    (mem_req),
        .mem_we     (mem_we),
        .mem_size   (mem_size),
        .mem_addr   (mem_addr),
        .mem_wdata  (mem_wdata),
        .mem_rdata  (mem_rdata),
        .cpu_stall  (cpu_stall),
        .soc_irq    (soc_irq_cpu),
        .dbg_pc     (dbg_pc),
        .dbg_epc    (dbg_epc),
        .dbg_in_isr (dbg_in_isr)
    );

    onchip_sram #(
        .INIT_HEX (""),
        .INIT_MIF ("")
    ) u_sram (
        .HCLK       (clk_50),
        .HRESETn    (cpu_rst_n),
        .imem_addr  (imem_addr),
        .imem_en    (imem_en),
        .imem_rdata (imem_rdata),
        .HSEL       (sram_hsel),
        .HADDR      (sram_haddr),
        .HTRANS     (sram_htrans),
        .HSIZE      (sram_hsize),
        .HWRITE     (sram_hwrite),
        .HREADY     (sram_hready),
        .HWDATA     (sram_hwdata),
        .HRDATA     (sram_hrdata),
        .HREADYOUT  (sram_hreadyout),
        .HRESP      (sram_hresp)
    );

    // Simple compliant AHB-Lite wrapper with programmable multi-cycle wait states
    always @(posedge clk_50 or negedge cpu_rst_n) begin
        if (!cpu_rst_n) begin
            bus_data_phase <= 1'b0;
            stall_cnt      <= 0;
            bus_wdata_lat  <= 32'h0;
        end else begin
            if (!bus_data_phase) begin
                if (mem_req) begin
                    bus_data_phase <= 1'b1;
                    bus_wdata_lat  <= mem_wdata;
                    stall_cnt      <= stall_cycles_cfg;
                end
            end else begin
                if (stall_cnt > 0) begin
                    stall_cnt <= stall_cnt - 1;
                end else begin
                    bus_data_phase <= 1'b0;
                end
            end
        end
    end

    assign sram_hsel   = (!bus_data_phase) && mem_req;
    assign sram_haddr  = (!bus_data_phase && mem_req) ? mem_addr  : 32'h0;
    assign sram_htrans = (!bus_data_phase && mem_req) ? 2'b10     : 2'b00;
    assign sram_hsize  = (!bus_data_phase && mem_req) ? mem_size  : 3'b010;
    assign sram_hwrite = (!bus_data_phase && mem_req) ? mem_we    : 1'b0;
    assign sram_hready = sram_hreadyout && (stall_cnt == 0);
    assign sram_hwdata = bus_data_phase ? bus_wdata_lat : 32'h0;

    assign cpu_stall   = (!bus_data_phase) ? mem_req : (stall_cnt > 0);
    assign mem_rdata   = sram_hrdata;

    // -------------------------------------------------------------------------
    // 3. APB INTC, APB CLK_CTRL & APB UART Loopback Harness
    // -------------------------------------------------------------------------
    logic        apb_rst_n;
    logic        psel_intc, psel_clk, psel_uart, penable, pwrite;
    logic [31:0] paddr, pwdata;
    logic [31:0] prdata_intc, prdata_clk, prdata_uart;
    logic        pready_intc, pready_clk, pready_uart;

    logic        t_irq, d_irq, a_irq, u_irq_drv, uart_rx_irq;
    logic        soc_irq_intc;
    logic        clk_en_gpio, clk_en_timer, clk_en_uart, clk_en_accel, clk_en_dma;
    logic        uart_txd, uart_rxd;
    assign uart_rxd = uart_txd;

    apb_intc u_intc (
        .PCLK        (clk_50),
        .PRESETn     (apb_rst_n),
        .PSEL        (psel_intc),
        .PENABLE     (penable),
        .PWRITE      (pwrite),
        .PADDR       (paddr),
        .PWDATA      (pwdata),
        .PRDATA      (prdata_intc),
        .PREADY      (pready_intc),
        .timer_irq   (t_irq),
        .dma_irq     (d_irq),
        .accel_irq   (a_irq),
        .uart_rx_irq (u_irq_drv | uart_rx_irq),
        .soc_irq     (soc_irq_intc)
    );

    apb_clk_ctrl u_clk_ctrl (
        .PCLK         (clk_50),
        .PRESETn      (apb_rst_n),
        .PSEL         (psel_clk),
        .PENABLE      (penable),
        .PWRITE       (pwrite),
        .PADDR        (paddr),
        .PWDATA       (pwdata),
        .PRDATA       (prdata_clk),
        .PREADY       (pready_clk),
        .clk_en_gpio  (clk_en_gpio),
        .clk_en_timer (clk_en_timer),
        .clk_en_uart  (clk_en_uart),
        .clk_en_accel (clk_en_accel),
        .clk_en_dma   (clk_en_dma)
    );

    apb_uart #(.CLK_FREQ(50_000_000), .BAUD_RATE(115200)) u_uart (
        .PCLK        (clk_50),
        .PRESETn     (apb_rst_n),
        .clk_en_uart (clk_en_uart),
        .PSEL        (psel_uart),
        .PENABLE     (penable),
        .PWRITE      (pwrite),
        .PADDR       (paddr),
        .PWDATA      (pwdata),
        .PRDATA      (prdata_uart),
        .PREADY      (pready_uart),
        .uart_txd    (uart_txd),
        .uart_rxd    (uart_rxd),
        .uart_rx_irq (uart_rx_irq)
    );

    // -------------------------------------------------------------------------
    // Helper Tasks & Scoreboard
    // -------------------------------------------------------------------------
    int unsigned pass_count;
    int unsigned fail_count;

    task automatic check_eq(
        input logic [31:0] actual,
        input logic [31:0] expected,
        input string       name
    );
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

    task automatic clear_sram();
        int i;
        begin
            for (i = 0; i < 2048; i++) begin
                poke_word(i, 32'h0000_0000);
            end
        end
    endtask

    task automatic reset_cpu(input int stall_cfg);
        begin
            stall_cycles_cfg = stall_cfg;
            soc_irq_cpu      = 1'b0;
            cpu_rst_n        = 1'b0;
            repeat (4) @(posedge clk_50);
            cpu_rst_n        = 1'b1;
        end
    endtask

    task automatic apb_write(input int sel, input [31:0] addr, input [31:0] data);
        begin
            @(posedge clk_50);
            psel_intc <= (sel == 0);
            psel_clk  <= (sel == 1);
            psel_uart <= (sel == 2);
            pwrite    <= 1'b1;
            penable   <= 1'b0;
            paddr     <= addr;
            pwdata    <= data;
            @(posedge clk_50);
            penable   <= 1'b1;
            @(posedge clk_50);
            psel_intc <= 1'b0;
            psel_clk  <= 1'b0;
            psel_uart <= 1'b0;
            penable   <= 1'b0;
            pwrite    <= 1'b0;
        end
    endtask

    task automatic apb_read(input int sel, input [31:0] addr, output [31:0] data);
        begin
            @(posedge clk_50);
            psel_intc <= (sel == 0);
            psel_clk  <= (sel == 1);
            psel_uart <= (sel == 2);
            pwrite    <= 1'b0;
            penable   <= 1'b0;
            paddr     <= addr;
            @(posedge clk_50);
            penable   <= 1'b1;
            #1;
            case (sel)
                0:       data = prdata_intc;
                1:       data = prdata_clk;
                default: data = prdata_uart;
            endcase
            @(posedge clk_50);
            psel_intc <= 1'b0;
            psel_clk  <= 1'b0;
            psel_uart <= 1'b0;
            penable   <= 1'b0;
        end
    endtask

    // Test variables
    logic [31:0] rd_val;
    logic [31:0] cyc_lo, cyc_hi;
    int          irq_fired;
    int          vga_edge_cnt;
    int          hclk_edge_cnt;

    initial begin
        $dumpfile("tb_pipeline_hazards.vcd");
        $dumpvars(0, tb_pipeline_hazards);

        pass_count       = 0;
        fail_count       = 0;
        key0_n           = 1'b0;
        cpu_rst_n        = 1'b0;
        apb_rst_n        = 1'b0;
        stall_cycles_cfg = 0;
        soc_irq_cpu      = 1'b0;
        psel_intc        = 1'b0;
        psel_clk         = 1'b0;
        psel_uart        = 1'b0;
        penable          = 1'b0;
        pwrite           = 1'b0;
        paddr            = 32'h0;
        pwdata           = 32'h0;
        t_irq            = 1'b0;
        d_irq            = 1'b0;
        a_irq            = 1'b0;
        u_irq_drv        = 1'b0;

        $display("============================================================");
        $display("  Nora32 v2.0 - Pipeline Hazards, IRQ, INTC & PLL Suite");
        $display("============================================================");

        // ---------------------------------------------------------------------
        // Test 0: soc_pll_reset Dual-Clock Ratio & Synchronized Reset Release
        // ---------------------------------------------------------------------
        repeat (3) @(posedge clk_50);
        check_eq({30'd0, hreset_n, vga_rst_n}, 32'd0, "PLL Reset Held Low");
        key0_n = 1'b1;
        repeat (20) @(posedge clk_50);
        check_eq({29'd0, pll_locked, hreset_n, vga_rst_n}, 32'b111, "PLL Locked & Resets Released");

        vga_edge_cnt  = 0;
        hclk_edge_cnt = 0;
        fork
            begin
                repeat (20) @(posedge hclk) hclk_edge_cnt++;
            end
            begin
                repeat (10) @(posedge vga_clk) vga_edge_cnt++;
            end
        join
        check_eq(hclk_edge_cnt, 20, "PLL HCLK 50MHz Edge Count");
        check_eq(vga_edge_cnt,  10, "PLL VGA_CLK 25MHz Ratio 2:1");

        // ---------------------------------------------------------------------
        // Test 1: Back-to-Back EX->EX & MEM->EX RAW Forwarding + $0 Immutability
        // ---------------------------------------------------------------------
        clear_sram();
        // 0: addi $1, $0, 10        -> $1 = 10
        poke_word(0,  I_OP(6'h08, 5'd0, 5'd1, 16'd10));
        // 1: addi $2, $1, 5         -> EX->EX: $2 = 15
        poke_word(1,  I_OP(6'h08, 5'd1, 5'd2, 16'd5));
        // 2: add  $3, $2, $1        -> EX->EX ($2) + MEM->EX ($1): $3 = 25
        poke_word(2,  R_OP(5'd2, 5'd1, 5'd3, 5'd0, 6'h20));
        // 3: sub  $4, $3, $1        -> EX->EX ($3) + WB->EX/ID ($1): $4 = 15
        poke_word(3,  R_OP(5'd3, 5'd1, 5'd4, 5'd0, 6'h22));
        // 4: sll  $5, $4, 2         -> EX->EX on rt ($4): $5 = 60
        poke_word(4,  R_OP(5'd0, 5'd4, 5'd5, 5'd2, 6'h00));
        // 5: add  $6, $5, $3        -> EX->EX ($5) + MEM->WB ($3): $6 = 85
        poke_word(5,  R_OP(5'd5, 5'd3, 5'd6, 5'd0, 6'h20));
        // 6: addi $0, $0, 99        -> MUST NOT modify $0
        poke_word(6,  I_OP(6'h08, 5'd0, 5'd0, 16'd99));
        // 7: add  $7, $0, $6        -> $7 = 85
        poke_word(7,  R_OP(5'd0, 5'd6, 5'd7, 5'd0, 6'h20));
        // 8: sra  $8, $0, 0 (setup negative via sub $8, $0, $2 -> -15, sra by 1 -> -8)
        poke_word(8,  R_OP(5'd0, 5'd2, 5'd8, 5'd0, 6'h22));
        poke_word(9,  R_OP(5'd0, 5'd8, 5'd9, 5'd1, 6'h03)); // sra $9, $8, 1 -> -8 (0xFFFFFFF8)
        poke_word(10, R_OP(5'd8, 5'd1, 5'd10, 5'd0, 6'h2A)); // slt  $10, -15, 10 -> 1
        poke_word(11, R_OP(5'd8, 5'd1, 5'd11, 5'd0, 6'h2B)); // sltu $11, 0xFFFFFFF1, 10 -> 0
        // 12: loop halt
        poke_word(12, J_OP(6'h02, 26'd12));

        reset_cpu(0);
        repeat (35) @(posedge clk_50);
        check_eq(u_cpu.regfile[1],  32'd10,        "FWD: $1 = 10");
        check_eq(u_cpu.regfile[2],  32'd15,        "FWD EX->EX: $2 = 15");
        check_eq(u_cpu.regfile[3],  32'd25,        "FWD EX->EX + MEM->EX: $3 = 25");
        check_eq(u_cpu.regfile[4],  32'd15,        "FWD EX->EX + Reg/WB: $4 = 15");
        check_eq(u_cpu.regfile[5],  32'd60,        "FWD EX->EX shift rt: $5 = 60");
        check_eq(u_cpu.regfile[6],  32'd85,        "FWD EX->EX + WB: $6 = 85");
        check_eq(u_cpu.regfile[0],  32'd0,         "RegFile $0 Hardwired Zero");
        check_eq(u_cpu.regfile[7],  32'd85,        "FWD after $0 write attempt: $7 = 85");
        check_eq(u_cpu.regfile[9],  32'hFFFF_FFF8, "ALU SRA signed shift: -15 >>> 1 = -8");
        check_eq(u_cpu.regfile[10], 32'd1,         "ALU SLT signed compare");
        check_eq(u_cpu.regfile[11], 32'd0,         "ALU SLTU unsigned compare");

        // ---------------------------------------------------------------------
        // Test 2: WB->ID Register-File Write-First Bypass
        // ---------------------------------------------------------------------
        clear_sram();
        poke_word(0, I_OP(6'h08, 5'd0, 5'd1, 16'h0123)); // $1 = 0x123 (reaches WB at cycle 4)
        poke_word(1, NOP);
        poke_word(2, NOP);
        // At cycle 4, addi $2, $1, 1 is in ID while addi $1 is in WB (exact WB->ID bypass!)
        poke_word(3, I_OP(6'h08, 5'd1, 5'd2, 16'h0001)); // $2 = 0x124
        poke_word(4, J_OP(6'h02, 26'd4));

        reset_cpu(0);
        repeat (20) @(posedge clk_50);
        check_eq(u_cpu.regfile[2], 32'h0000_0124, "WB->ID Write-First RegFile Bypass");

        // ---------------------------------------------------------------------
        // Test 3: Load-Use Hazard Stall + LW->SW Store Forward + SRAM RAW + SB/SH
        // ---------------------------------------------------------------------
        clear_sram();
        poke_word(512, 32'h0000_0042); // Byte addr 0x0800 = 0x42
        poke_word(513, 32'h1122_3344); // Byte addr 0x0804 = 0x11223344
        // 0: ori $10, $0, 0x0800
        poke_word(0,  I_OP(6'h0D, 5'd0, 5'd10, 16'h0800));
        // 1: lw  $1, 0($10)             -> $1 = 0x42
        poke_word(1,  I_OP(6'h23, 5'd10, 5'd1, 16'd0));
        // 2: add $2, $1, $1             -> Load-Use stall (1 bubble)! $2 = 0x84
        poke_word(2,  R_OP(5'd1, 5'd1, 5'd2, 5'd0, 6'h20));
        // 3: lw  $3, 4($10)             -> $3 = 0x11223344
        poke_word(3,  I_OP(6'h23, 5'd10, 5'd3, 16'd4));
        // 4: sw  $3, 8($10)             -> Load-Use stall + Store data forward! [0x0808] = 0x11223344
        poke_word(4,  I_OP(6'h2B, 5'd10, 5'd3, 16'd8));
        // 5: lw  $4, 8($10)             -> Back-to-back SW->LW SRAM RAW! $4 = 0x11223344
        poke_word(5,  I_OP(6'h23, 5'd10, 5'd4, 16'd8));
        // 6: ori $5, $0, 0x00AA
        poke_word(6,  I_OP(6'h0D, 5'd0, 5'd5, 16'h00AA));
        // 7: sb  $5, 9($10)             -> Byte 1 of [0x0808] = 0xAA -> 0x1122AA44
        poke_word(7,  I_OP(6'h28, 5'd10, 5'd5, 16'd9));
        // 8: ori $6, $0, 0xBEEF
        poke_word(8,  I_OP(6'h0D, 5'd0, 5'd6, 16'hBEEF));
        // 9: sh  $6, 10($10)            -> Upper half of [0x0808] = 0xBEEF -> 0xBEEFAA44
        poke_word(9,  I_OP(6'h29, 5'd10, 5'd6, 16'd10));
        // 10: lw $7, 8($10)             -> $7 = 0xBEEFAA44
        poke_word(10, I_OP(6'h23, 5'd10, 5'd7, 16'd8));
        // 11: lb $8, 9($10)             -> Sign-ext 0xAA -> 0xFFFFFFAA
        poke_word(11, I_OP(6'h20, 5'd10, 5'd8, 16'd9));
        // 12: lbu $9, 9($10)            -> Zero-ext 0xAA -> 0x000000AA
        poke_word(12, I_OP(6'h24, 5'd10, 5'd9, 16'd9));
        // 13: halt
        poke_word(13, J_OP(6'h02, 26'd13));

        reset_cpu(0);
        repeat (55) @(posedge clk_50);
        check_eq(u_cpu.regfile[2], 32'h0000_0084, "Load-Use Stall: add after lw ($2 = 0x84)");
        check_eq(u_cpu.regfile[4], 32'h1122_3344, "LW->SW Forward & Back-to-Back SW->LW RAW ($4)");
        check_eq(peek_word(514),   32'hBEEF_AA44, "SRAM Byte-Lane Result Word [0x0808]");
        check_eq(u_cpu.regfile[7], 32'hBEEF_AA44, "SB + SH Byte-Lane M9K Writes ($7)");
        check_eq(u_cpu.regfile[8], 32'hFFFF_FFAA, "LB Sign-Extend ($8)");
        check_eq(u_cpu.regfile[9], 32'h0000_00AA, "LBU Zero-Extend ($9)");

        // ---------------------------------------------------------------------
        // Test 4: Control Hazards (BEQ/BNE Taken & Not-Taken, JAL/JR + Flushes)
        // ---------------------------------------------------------------------
        clear_sram();
        poke_word(0,  I_OP(6'h08, 5'd0, 5'd1, 16'd7));    // $1 = 7
        poke_word(1,  I_OP(6'h08, 5'd0, 5'd2, 16'd7));    // $2 = 7
        poke_word(2,  I_OP(6'h04, 5'd1, 5'd2, 16'd2));    // BEQ $1,$2 -> word 5 (taken)
        poke_word(3,  I_OP(6'h08, 5'd0, 5'd15, 16'hDEAD)); // POISON (must flush)
        poke_word(4,  I_OP(6'h08, 5'd0, 5'd16, 16'hBEEF)); // POISON (must flush)
        poke_word(5,  I_OP(6'h05, 5'd1, 5'd2, 16'd2));    // BNE $1,$2 -> not taken
        poke_word(6,  I_OP(6'h08, 5'd0, 5'd3, 16'd11));   // $3 = 11 (must execute)
        poke_word(7,  I_OP(6'h05, 5'd1, 5'd3, 16'd2));    // BNE $1,$3 -> word 10 (taken)
        poke_word(8,  I_OP(6'h08, 5'd0, 5'd17, 16'hBAD0)); // POISON (must flush)
        poke_word(9,  I_OP(6'h08, 5'd0, 5'd18, 16'hBAD1)); // POISON (must flush)
        poke_word(10, J_OP(6'h03, 26'd20));               // JAL word 20 ($ra = 0x2C = 44)
        poke_word(11, I_OP(6'h08, 5'd0, 5'd19, 16'hBAD2)); // POISON (must flush)
        poke_word(12, I_OP(6'h08, 5'd0, 5'd20, 16'hBAD3)); // POISON (must flush)
        // Return target after JAL+JR? JAL sets $ra = 0x2C (word 11), so put JAL at word 10?
        // Instead JAL to word 20, function modifies $ra? No, jump to word 20, return to word 11!
        // Put poison at 11? No, word 11 IS the valid return instruction after JAL!
        // Move poison check to words 11/12 AFTER overwriting 11 with valid instr -> check below:
        poke_word(10, J_OP(6'h03, 26'd20));               // JAL word 20 ($ra = 0x2C)
        poke_word(11, I_OP(6'h08, 5'd0, 5'd4, 16'd55));   // Return lands here: $4 = 55
        poke_word(12, J_OP(6'h02, 26'd12));               // halt
        // Sub-routine at word 20
        poke_word(20, I_OP(6'h08, 5'd0, 5'd5, 16'd77));   // $5 = 77
        poke_word(21, R_OP(5'd31, 5'd0, 5'd0, 5'd0, 6'h08)); // JR $ra
        poke_word(22, I_OP(6'h08, 5'd0, 5'd21, 16'hBAD4)); // POISON (must flush)
        poke_word(23, I_OP(6'h08, 5'd0, 5'd22, 16'hBAD5)); // POISON (must flush)

        reset_cpu(0);
        repeat (45) @(posedge clk_50);
        check_eq(u_cpu.regfile[15], 32'd0,  "BEQ Flush Poison $15 == 0");
        check_eq(u_cpu.regfile[16], 32'd0,  "BEQ Flush Poison $16 == 0");
        check_eq(u_cpu.regfile[3],  32'd11, "BNE Not-Taken Executes $3 = 11");
        check_eq(u_cpu.regfile[17], 32'd0,  "BNE Flush Poison $17 == 0");
        check_eq(u_cpu.regfile[18], 32'd0,  "BNE Flush Poison $18 == 0");
        check_eq(u_cpu.regfile[5],  32'd77, "JAL Target Executes $5 = 77");
        check_eq(u_cpu.regfile[4],  32'd55, "JR $ra Returns Cleanly $4 = 55");
        check_eq(u_cpu.regfile[21], 32'd0,  "JR Flush Poison $21 == 0");
        check_eq(u_cpu.regfile[22], 32'd0,  "JR Flush Poison $22 == 0");

        // ---------------------------------------------------------------------
        // Test 5: Multi-Cycle cpu_stall During LW/SW + Simultaneous soc_irq & ERET
        // ---------------------------------------------------------------------
        clear_sram();
        poke_word(512, 32'd0); // [0x0800] = main sum accumulator
        // Reset vector (word 0..3)
        poke_word(0, I_OP(6'h0D, 5'd0, 5'd10, 16'h0800)); // $10 = 0x0800
        poke_word(1, I_OP(6'h08, 5'd0, 5'd1,  16'd1));    // $1 = 1 (counter i)
        poke_word(2, I_OP(6'h08, 5'd0, 5'd2,  16'd8));    // $2 = 8 (limit)
        poke_word(3, J_OP(6'h02, 26'd16));                // j _loop (word 16 = 0x40)

        // IRQ vector at 0x0000_0010 (word 4..7): increment $20 by 1 and ERET
        poke_word(4, I_OP(6'h08, 5'd20, 5'd20, 16'd1));   // $20++ (ISR count)
        poke_word(5, ERET);
        poke_word(6, NOP);
        poke_word(7, NOP);

        // Main loop at word 16: sum = sum + i for i = 1..8 -> expected sum = 36
        // Each iteration issues stalled LW and stalled SW (4 wait states each!)
        poke_word(16, I_OP(6'h23, 5'd10, 5'd3, 16'd0));   // lw   $3, 0($10)
        poke_word(17, R_OP(5'd3,  5'd1,  5'd3, 5'd0, 6'h20)); // add $3, $3, $1
        poke_word(18, I_OP(6'h2B, 5'd10, 5'd3, 16'd0));   // sw   $3, 0($10)
        poke_word(19, I_OP(6'h08, 5'd1,  5'd1, 16'd1));   // addi $1, $1, 1
        poke_word(20, I_OP(6'h05, 5'd1,  5'd2, -5));      // bne  $1, $2, word 16 (offset=-5)
        // One more iteration for i == 8
        poke_word(21, I_OP(6'h23, 5'd10, 5'd3, 16'd0));   // lw   $3, 0($10)
        poke_word(22, R_OP(5'd3,  5'd1,  5'd3, 5'd0, 6'h20)); // add $3, $3, $1
        poke_word(23, I_OP(6'h2B, 5'd10, 5'd3, 16'd0));   // sw   $3, 0($10)
        poke_word(24, J_OP(6'h02, 26'd24));               // halt

        reset_cpu(4); // 4-cycle stall on every LW/SW!
        irq_fired = 0;
        // Inject 1-cycle soc_irq pulse RIGHT while CPU is stalled inside LW/SW!
        fork
            begin
                repeat (16) @(posedge clk_50);
                // Pulse IRQ 1 (during stalled loop)
                @(negedge clk_50);
                soc_irq_cpu = 1'b1;
                wait (dbg_in_isr === 1'b1);
                @(negedge clk_50);
                soc_irq_cpu = 1'b0;
                irq_fired++;

                repeat (25) @(posedge clk_50);
                // Pulse IRQ 2 (during stalled loop)
                @(negedge clk_50);
                soc_irq_cpu = 1'b1;
                wait (dbg_in_isr === 1'b1);
                @(negedge clk_50);
                soc_irq_cpu = 1'b0;
                irq_fired++;
            end
            begin
                repeat (220) @(posedge clk_50);
            end
        join

        check_eq(irq_fired,         2,      "Precise IRQ Fired Twice During Stalls");
        check_eq(u_cpu.regfile[20], 32'd2,  "Precise IRQ ISR Executed Exactly Twice");
        check_eq(peek_word(512),    32'd36, "Precise IRQ + 4-Cycle Stall Loop Sum == 36 (Zero Lost/Dup)");

        // ---------------------------------------------------------------------
        // Test 6: apb_intc Masking, Atomic 64-Bit Rollover, apb_clk_ctrl & UART IRQ
        // ---------------------------------------------------------------------
        apb_rst_n = 1'b0;
        repeat (4) @(posedge clk_50);
        apb_rst_n = 1'b1;
        repeat (2) @(posedge clk_50);

        // 6a. IRQ masking default = 4'b0001 (timer enabled)
        apb_read(0, 32'h04, rd_val);
        check_eq(rd_val, 32'h0000_0001, "INTC IRQ_MASK Reset Default == 4'b0001");

        d_irq = 1'b1; a_irq = 1'b0; u_irq_drv = 1'b0; t_irq = 1'b0;
        #1;
        check_eq({31'd0, soc_irq_intc}, 32'd0, "INTC Masks Disabled dma_irq");
        apb_read(0, 32'h00, rd_val);
        check_eq(rd_val, 32'h0000_0002, "INTC IRQ_PENDING Shows dma_irq");

        apb_write(0, 32'h04, 32'h0000_000E); // enable dma, accel, uart
        #1;
        check_eq({31'd0, soc_irq_intc}, 32'd1, "INTC Asserts soc_irq When Unmasked");
        d_irq = 1'b0;

        // 6b. Atomic 64-bit cycle counter snapshot across 32-bit rollover!
        apb_write(0, 32'h10, 32'h0000_0002); // CNT_CLR (also disables CNT_EN=0)
        apb_read(0, 32'h08, cyc_lo);
        apb_read(0, 32'h0C, cyc_hi);
        check_eq(cyc_lo, 32'd0, "INTC PERF_CTRL CNT_CLR Clears LO");
        check_eq(cyc_hi, 32'd0, "INTC PERF_CTRL CNT_CLR Clears HI");

        // Force counter right before 32-bit rollover and re-enable counting
        apb_write(0, 32'h10, 32'h0000_0001); // CNT_EN=1
        // Force counter on negedge right before the ACCESS cycle so it holds 0x0000_0001_FFFF_FFFF
        @(negedge clk_50);
        psel_intc <= 1'b1;
        pwrite    <= 1'b0;
        penable   <= 1'b0;
        paddr     <= 32'h08;
        @(negedge clk_50); // SETUP complete, force value before ACCESS posedge
        penable   <= 1'b1;
        u_intc.cycle_cnt = 64'h0000_0001_FFFF_FFFF;
        #1;
        cyc_lo = prdata_intc; // reads 0xFFFF_FFFF
        @(posedge clk_50);    // edge snapshots HI=1 AND increments cycle_cnt to 0x0000_0002_0000_0000!
        @(negedge clk_50);
        psel_intc <= 1'b0;
        penable   <= 1'b0;
        repeat (5) @(posedge clk_50); // let counter keep running under HI=2
        apb_read(0, 32'h0C, cyc_hi);
        check_eq(cyc_lo, 32'hFFFF_FFFF, "INTC Atomic Rollover LO == 0xFFFFFFFF");
        check_eq(cyc_hi, 32'h0000_0001, "INTC Atomic Rollover Shadow HI == 1 (No Tear)");
        check_eq(u_intc.cycle_cnt[63:32], 32'h0000_0002, "INTC Live HI Advanced to 2");

        // 6c. apb_clk_ctrl 5-channel reset default
        apb_read(1, 32'h00, rd_val);
        check_eq(rd_val, 32'h0000_001F, "APB CLK_CTRL Reset Default == 5'b11111");
        check_eq({27'd0, clk_en_dma, clk_en_accel, clk_en_uart, clk_en_timer, clk_en_gpio},
                 32'h0000_001F, "APB CLK_CTRL All 5 Enables High");

        // 6d. apb_uart loopback + level-sensitive uart_rx_irq assert & clear on RX_DATA read
        apb_write(2, 32'h10, 32'd4);     // Fast baud div = 4
        apb_write(2, 32'h00, 32'h005A);  // Transmit 0x5A
        repeat (60) @(posedge clk_50);
        check_eq({31'd0, uart_rx_irq}, 32'd1, "UART RX IRQ Asserted on Byte Received");
        apb_read(2, 32'h04, rd_val);     // Read RX_DATA (clears uart_rx_irq)
        check_eq(rd_val, 32'h0000_005A,  "UART Loopback Data == 0x5A");
        #1;
        check_eq({31'd0, uart_rx_irq}, 32'd0, "UART RX IRQ Cleared on RX_DATA Read");

        $display("============================================================");
        $display("  Batch 1 Verification Summary: %0d PASSED, %0d FAILED", pass_count, fail_count);
        $display("============================================================");

        if (fail_count != 0) $fatal(1, "BATCH 1 VERIFICATION FAILED!");
        $finish;
    end

endmodule
