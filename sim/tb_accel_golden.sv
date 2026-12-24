`timescale 1ns / 1ps

// =============================================================================
// Nora32 v2.0 - 9-DSP MAC / 3x3 Convolution Accelerator Golden Testbench
// Tests:
//   1. 3x3 Sobel Gx & Gy edge kernels (signed +/- results, 2-cycle latency)
//   2. 3x3 Sharpen kernel
//   3. Signed & unsigned 16-bit dot products (extreme edge values)
//   4. AUTO_START_ON_X8 trigger & ACC_EN + CLEAR_ACC
//   5. ACCEL_STREAM_X sliding window + ACCEL_BATCH_CNT=8 + accel_irq W1C
//   6. clk_en_accel = 0 freeze check
//   7. Zero AHB-Lite protocol violations
// =============================================================================
module tb_accel_golden;

    localparam int CLK_PERIOD = 20;
    localparam [31:0] ACCEL_BASE = 32'h1000_0000;

    logic        HCLK;
    logic        HRESETn;
    logic        clk_en_accel;
    logic        HSEL;
    logic [31:0] HADDR;
    logic [1:0]  HTRANS;
    logic [2:0]  HSIZE;
    logic        HWRITE;
    logic        HREADY;
    logic [31:0] HWDATA;
    logic [31:0] HRDATA;
    logic        HREADYOUT;
    logic        HRESP;
    logic        accel_irq;

    assign HREADY = HREADYOUT;

    ahb_mac_accel dut (
        .HCLK         (HCLK),
        .HRESETn      (HRESETn),
        .clk_en_accel (clk_en_accel),
        .HSEL         (HSEL),
        .HADDR        (HADDR),
        .HTRANS       (HTRANS),
        .HSIZE        (HSIZE),
        .HWRITE       (HWRITE),
        .HREADY       (HREADY),
        .HWDATA       (HWDATA),
        .HRDATA       (HRDATA),
        .HREADYOUT    (HREADYOUT),
        .HRESP        (HRESP),
        .accel_irq    (accel_irq)
    );

    ahb_protocol_checker #(.NAME("ACCEL_AHB_MON")) u_ahb_mon (
        .HCLK       (HCLK),
        .HRESETn    (HRESETn),
        .grant_addr (1'b0),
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

    int unsigned pass_count;
    int unsigned fail_count;

    // Shared active kernel / window vectors (compatible with iverilog -g2012)
    int signed   k_cur [0:8];
    int signed   x_cur [0:8];
    logic [15:0] ku_cur [0:8];
    logic [15:0] xu_cur [0:8];
    int signed   stream_in [0:7];

    task automatic ahb_write(input [31:0] addr, input [31:0] data);
        begin
            @(negedge HCLK);
            HSEL   = 1'b1;
            HADDR  = addr;
            HTRANS = 2'b10;
            HSIZE  = 3'b010;
            HWRITE = 1'b1;
            @(posedge HCLK);
            @(negedge HCLK);
            HSEL   = 1'b0;
            HTRANS = 2'b00;
            HWRITE = 1'b0;
            HWDATA = data;
            @(posedge HCLK);
        end
    endtask

    task automatic ahb_read(input [31:0] addr, output [31:0] data);
        begin
            @(negedge HCLK);
            HSEL   = 1'b1;
            HADDR  = addr;
            HTRANS = 2'b10;
            HSIZE  = 3'b010;
            HWRITE = 1'b0;
            @(posedge HCLK);
            @(negedge HCLK);
            HSEL   = 1'b0;
            HTRANS = 2'b00;
            #1;
            data   = HRDATA;
            @(posedge HCLK);
        end
    endtask

    task automatic check_eq(input [31:0] actual, input [31:0] expected, input string name);
        begin
            if (actual === expected) begin
                $display("[PASS] %s | 0x%08X (%0d)", name, actual, $signed(actual));
                pass_count++;
            end else begin
                $display("[FAIL] %s | got 0x%08X (%0d), expected 0x%08X (%0d)",
                         name, actual, $signed(actual), expected, $signed(expected));
                fail_count++;
            end
        end
    endtask

    task automatic load_k_signed();
        int idx;
        begin
            for (idx = 0; idx < 9; idx++) begin
                ahb_write(ACCEL_BASE + 32'h10 + (idx * 4), {16'd0, k_cur[idx][15:0]});
            end
        end
    endtask

    task automatic load_x_signed();
        int idx;
        begin
            for (idx = 0; idx < 9; idx++) begin
                ahb_write(ACCEL_BASE + 32'h40 + (idx * 4), {16'd0, x_cur[idx][15:0]});
            end
        end
    endtask

    function automatic int signed calc_golden_signed();
        int signed s;
        int idx;
        begin
            s = 0;
            for (idx = 0; idx < 9; idx++) s = s + (k_cur[idx] * x_cur[idx]);
            calc_golden_signed = s;
        end
    endfunction

    function automatic logic [31:0] calc_golden_unsigned();
        logic [37:0] s;
        int idx;
        begin
            s = 0;
            for (idx = 0; idx < 9; idx++) s = s + (38'(ku_cur[idx]) * 38'(xu_cur[idx]));
            calc_golden_unsigned = s[31:0];
        end
    endfunction

    int signed   exp_s;
    logic [31:0] exp_u;
    logic [31:0] rdata;
    int          i, j;

    initial begin
        $dumpfile("tb_accel_golden.vcd");
        $dumpvars(0, tb_accel_golden);

        pass_count   = 0;
        fail_count   = 0;
        HRESETn      = 1'b0;
        clk_en_accel = 1'b1;
        HSEL         = 1'b0;
        HADDR        = 32'h0;
        HTRANS       = 2'b00;
        HSIZE        = 3'b010;
        HWRITE       = 1'b0;
        HWDATA       = 32'h0;

        repeat (4) @(posedge HCLK);
        HRESETn = 1'b1;
        repeat (2) @(posedge HCLK);

        $display("============================================================");
        $display("  Nora32 v2.0 - 9-DSP MAC Accelerator Golden Verification");
        $display("============================================================");

        // Test 1: Sobel Gx (negative edge response)
        k_cur[0] = -1; k_cur[1] =  0; k_cur[2] =  1;
        k_cur[3] = -2; k_cur[4] =  0; k_cur[5] =  2;
        k_cur[6] = -1; k_cur[7] =  0; k_cur[8] =  1;
        x_cur[0] = 200; x_cur[1] = 120; x_cur[2] = 10;
        x_cur[3] = 220; x_cur[4] = 100; x_cur[5] =  5;
        x_cur[6] = 210; x_cur[7] = 110; x_cur[8] =  0;
        load_k_signed();
        load_x_signed();
        // START=1, SIGNED_MODE=1, IRQ_EN=1 -> 0x19
        ahb_write(ACCEL_BASE + 32'h00, 32'h0000_0019);
        repeat (3) @(posedge HCLK);
        ahb_read(ACCEL_BASE + 32'h08, rdata);
        check_eq(rdata, calc_golden_signed(), "Sobel Gx Negative Edge");
        check_eq({31'd0, accel_irq}, 32'd1, "Accel IRQ Asserted (Batch=0)");
        ahb_write(ACCEL_BASE + 32'h04, 32'h0000_0002); // W1C DONE_IF
        #1;
        check_eq({31'd0, accel_irq}, 32'd0, "Accel IRQ Cleared (W1C)");

        // Test 2: Sobel Gy (positive edge response)
        k_cur[0] = -1; k_cur[1] = -2; k_cur[2] = -1;
        k_cur[3] =  0; k_cur[4] =  0; k_cur[5] =  0;
        k_cur[6] =  1; k_cur[7] =  2; k_cur[8] =  1;
        x_cur[0] =  10; x_cur[1] =  20; x_cur[2] =  30;
        x_cur[3] =  50; x_cur[4] =  60; x_cur[5] =  70;
        x_cur[6] = 240; x_cur[7] = 250; x_cur[8] = 255;
        load_k_signed();
        load_x_signed();
        ahb_write(ACCEL_BASE + 32'h00, 32'h0000_0019);
        repeat (3) @(posedge HCLK);
        ahb_read(ACCEL_BASE + 32'h08, rdata);
        check_eq(rdata, calc_golden_signed(), "Sobel Gy Positive Edge");
        ahb_write(ACCEL_BASE + 32'h04, 32'h0000_0002);

        // Test 3: 3x3 Sharpen kernel with AUTO_START_ON_X8
        k_cur[0] =  0; k_cur[1] = -1; k_cur[2] =  0;
        k_cur[3] = -1; k_cur[4] =  5; k_cur[5] = -1;
        k_cur[6] =  0; k_cur[7] = -1; k_cur[8] =  0;
        x_cur[0] = 10; x_cur[1] =  15; x_cur[2] = 10;
        x_cur[3] = 20; x_cur[4] = 180; x_cur[5] = 25;
        x_cur[6] = 12; x_cur[7] =  18; x_cur[8] = 14;
        load_k_signed();
        ahb_write(ACCEL_BASE + 32'h00, 32'h0000_001C); // AUTO_START=1, IRQ_EN=1, SIGNED=1
        load_x_signed(); // writing X8 auto-triggers
        repeat (3) @(posedge HCLK);
        ahb_read(ACCEL_BASE + 32'h08, rdata);
        check_eq(rdata, calc_golden_signed(), "Sharpen Kernel AUTO_START_ON_X8");
        ahb_write(ACCEL_BASE + 32'h04, 32'h0000_0002);

        // Test 4: Signed +/- extreme dot product + ACC_EN + CLEAR_ACC
        k_cur[0] = -1000; k_cur[1] = 2000; k_cur[2] = -3000;
        k_cur[3] =  4000; k_cur[4] = -5000; k_cur[5] = 6000;
        k_cur[6] = -7000; k_cur[7] = 8000; k_cur[8] = -9000;
        x_cur[0] =   100; x_cur[1] = -200; x_cur[2] =   300;
        x_cur[3] =  -400; x_cur[4] =  500; x_cur[5] =  -600;
        x_cur[6] =   700; x_cur[7] = -800; x_cur[8] =   900;
        load_k_signed();
        ahb_write(ACCEL_BASE + 32'h00, 32'h0000_0032); // CLEAR_ACC=1, SIGNED=1, ACC_EN=1
        load_x_signed();
        exp_s = calc_golden_signed();
        ahb_write(ACCEL_BASE + 32'h00, 32'h0000_0031); // START=1, SIGNED=1, ACC_EN=1
        repeat (3) @(posedge HCLK);
        ahb_read(ACCEL_BASE + 32'h08, rdata);
        check_eq(rdata, exp_s, "Signed Dot-Product #1");
        ahb_write(ACCEL_BASE + 32'h00, 32'h0000_0031); // START=1 again (accumulate)
        repeat (3) @(posedge HCLK);
        ahb_read(ACCEL_BASE + 32'h08, rdata);
        check_eq(rdata, exp_s * 2, "Signed Dot-Product Accumulated (2x)");
        ahb_write(ACCEL_BASE + 32'h00, 32'h0000_0032); // CLEAR_ACC
        ahb_read(ACCEL_BASE + 32'h08, rdata);
        check_eq(rdata, 32'd0, "ACCEL CLEAR_ACC Resets Result");

        // Test 5: Unsigned 16-bit dot product (SIGNED_MODE = 0)
        ku_cur[0] = 16'd1000; ku_cur[1] = 16'd2000; ku_cur[2] = 16'd3000;
        ku_cur[3] = 16'd4000; ku_cur[4] = 16'd5000; ku_cur[5] = 16'd6000;
        ku_cur[6] = 16'd7000; ku_cur[7] = 16'd8000; ku_cur[8] = 16'd9000;
        xu_cur[0] = 16'd10;   xu_cur[1] = 16'd20;   xu_cur[2] = 16'd30;
        xu_cur[3] = 16'd40;   xu_cur[4] = 16'd50;   xu_cur[5] = 16'd60;
        xu_cur[6] = 16'd70;   xu_cur[7] = 16'd80;   xu_cur[8] = 16'd40000;
        for (i = 0; i < 9; i++) begin
            ahb_write(ACCEL_BASE + 32'h10 + (i * 4), {16'd0, ku_cur[i]});
            ahb_write(ACCEL_BASE + 32'h40 + (i * 4), {16'd0, xu_cur[i]});
        end
        exp_u = calc_golden_unsigned();
        ahb_write(ACCEL_BASE + 32'h00, 32'h0000_0001); // START=1, SIGNED_MODE=0
        repeat (3) @(posedge HCLK);
        ahb_read(ACCEL_BASE + 32'h08, rdata);
        check_eq(rdata, exp_u, "Unsigned 16-bit Dot-Product (40000 > 32767)");

        // Test 6: ACCEL_STREAM_X + ACCEL_BATCH_CNT = 8 + IRQ after 8th sample
        k_cur[0] = -1; k_cur[1] =  0; k_cur[2] =  1;
        k_cur[3] = -2; k_cur[4] =  0; k_cur[5] =  2;
        k_cur[6] = -1; k_cur[7] =  0; k_cur[8] =  1;
        stream_in[0] = -10; stream_in[1] =  20; stream_in[2] = -30; stream_in[3] =  40;
        stream_in[4] = -50; stream_in[5] =  60; stream_in[6] = -70; stream_in[7] = 105;
        load_k_signed();
        for (i = 0; i < 9; i++) begin
            ahb_write(ACCEL_BASE + 32'h40 + (i * 4), 32'd0);
            x_cur[i] = 0;
        end
        ahb_write(ACCEL_BASE + 32'h04, 32'h0000_0002); // clear DONE_IF
        ahb_write(ACCEL_BASE + 32'h0C, 32'd8);         // BATCH_CNT = 8
        ahb_write(ACCEL_BASE + 32'h00, 32'h0000_001C); // AUTO_START=1, IRQ_EN=1, SIGNED=1

        for (i = 0; i < 8; i++) begin
            ahb_write(ACCEL_BASE + 32'h70, {16'd0, stream_in[i][15:0]});
            for (j = 0; j < 8; j++) x_cur[j] = x_cur[j + 1];
            x_cur[8] = stream_in[i];
            if (i == 6) begin
                repeat (3) @(posedge HCLK);
                check_eq({31'd0, accel_irq}, 32'd0, "Batch IRQ Low Before 8th Sample");
            end
        end
        repeat (3) @(posedge HCLK);
        check_eq({31'd0, accel_irq}, 32'd1, "Batch IRQ Asserted Exactly on 8th Sample");
        exp_s = calc_golden_signed();
        ahb_read(ACCEL_BASE + 32'h08, rdata);
        check_eq(rdata, exp_s, "STREAM_X 8-Sample Golden Match");
        ahb_write(ACCEL_BASE + 32'h04, 32'h0000_0002); // W1C

        // Test 7: clk_en_accel = 0 freeze check
        clk_en_accel = 1'b0;
        ahb_write(ACCEL_BASE + 32'h00, 32'h0000_0012); // attempt CLEAR_ACC while frozen
        ahb_write(ACCEL_BASE + 32'h70, 32'd9999);      // attempt STREAM_X while frozen
        repeat (4) @(posedge HCLK);
        ahb_read(ACCEL_BASE + 32'h08, rdata);
        check_eq(rdata, exp_s, "clk_en_accel == 0 Holds Result Frozen");
        clk_en_accel = 1'b1;
        ahb_write(ACCEL_BASE + 32'h00, 32'h0000_0012); // CLEAR_ACC now executes
        ahb_read(ACCEL_BASE + 32'h08, rdata);
        check_eq(rdata, 32'd0, "clk_en_accel == 1 Resumes Cleanly");

        // Test 8: AHB Protocol Checker
        check_eq(u_ahb_mon.violation_count, 0, "AHB Protocol Checker Zero Violations");

        $display("============================================================");
        $display("  Accel Golden Summary: %0d PASSED, %0d FAILED (%0d tx)",
                 pass_count, fail_count, u_ahb_mon.tx_count);
        $display("============================================================");

        if (fail_count != 0) $fatal(1, "ACCEL GOLDEN TESTBENCH FAILED!");
        $finish;
    end

endmodule
