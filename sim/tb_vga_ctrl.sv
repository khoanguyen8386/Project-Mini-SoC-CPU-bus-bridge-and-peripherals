`timescale 1ns / 1ps

// =============================================================================
// Nora32 v2.0 - Dual-Clock VGA Telemetry Dashboard Verification Testbench
// Tests:
//   1. Telemetry control register R/W (0x2000_6000..0x2000_6010)
//   2. Dual-Clock Character VRAM write + M9K 8x16 Font ROM rendering
//   3. Dual-Clock Tile Buffer A & B writes (incl. byte-lane) + 2x render + border
//   4. Exact 800x525 frame timing (HS=96 clks, VS=2 lines, BLANK_N=0 blanks RGB)
//   5. VSYNC-latched CDC shadow update & HW Bar Chart pixel colors (Red / Green)
//   6. Zero AHB-Lite protocol violations
// =============================================================================
module tb_vga_ctrl;

    localparam int HCLK_PERIOD = 20; // 50 MHz
    localparam int VCLK_PERIOD = 40; // 25 MHz

    localparam [31:0] VRAM_BASE  = 32'h2000_0000;
    localparam [31:0] TILEA_BASE = 32'h2000_4000;
    localparam [31:0] TILEB_BASE = 32'h2000_5000;
    localparam [31:0] REG_BASE   = 32'h2000_6000;

    logic        HCLK, HRESETn;
    logic        VGA_CLK, VGA_RSTn;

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

    logic        VGA_HS, VGA_VS, VGA_BLANK_N, VGA_SYNC_N;
    logic [7:0]  VGA_R, VGA_G, VGA_B;

    assign HREADY = HREADYOUT;

    ahb_vga_ctrl #(
        .FONT_HEX ("../sw/vga_font.hex"),
        .FONT_MIF ("../sw/vga_font.mif")
    ) dut (
        .HCLK        (HCLK),
        .HRESETn     (HRESETn),
        .HSEL        (HSEL),
        .HADDR       (HADDR),
        .HTRANS      (HTRANS),
        .HSIZE       (HSIZE),
        .HWRITE      (HWRITE),
        .HREADY      (HREADY),
        .HWDATA      (HWDATA),
        .HRDATA      (HRDATA),
        .HREADYOUT   (HREADYOUT),
        .HRESP       (HRESP),
        .VGA_CLK     (VGA_CLK),
        .VGA_RSTn    (VGA_RSTn),
        .VGA_HS      (VGA_HS),
        .VGA_VS      (VGA_VS),
        .VGA_BLANK_N (VGA_BLANK_N),
        .VGA_SYNC_N  (VGA_SYNC_N),
        .VGA_R       (VGA_R),
        .VGA_G       (VGA_G),
        .VGA_B       (VGA_B)
    );

    ahb_protocol_checker #(.NAME("VGA_AHB_MON")) u_ahb_mon (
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
        forever #(HCLK_PERIOD / 2) HCLK = ~HCLK;
    end

    initial begin
        VGA_CLK = 1'b0;
        forever #(VCLK_PERIOD / 2) VGA_CLK = ~VGA_CLK;
    end

    int unsigned pass_count;
    int unsigned fail_count;

    task automatic ahb_write(input [31:0] addr, input [2:0] size, input [31:0] data);
        begin
            @(negedge HCLK);
            HSEL   = 1'b1;
            HADDR  = addr;
            HTRANS = 2'b10;
            HSIZE  = size;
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
                $display("[PASS] %s | 0x%08X", name, actual);
                pass_count++;
            end else begin
                $display("[FAIL] %s | got 0x%08X (expected 0x%08X)", name, actual, expected);
                fail_count++;
            end
        end
    endtask

    // Timing & Pixel Monitors
    int hsync_low_cnt;
    int hs_period_cnt;
    int vsync_low_lines;
    int vs_period_lines;
    int blank_rgb_err;

    int seen_ta_px;
    int seen_tb_px;
    int seen_border_px;
    int seen_sw_bar_px;
    int seen_hw_bar_px;
    int seen_text_fg_px;
    int seen_text_bg_px;

    logic [31:0] rdata;
    int          i;
    int          t_start, t_end;
    logic        hs_prev, vs_prev;
    int          cur_hs_low, cur_hs_period;
    int          line_cnt_vs;

    initial begin
        $dumpfile("tb_vga_ctrl.vcd");
        $dumpvars(1, tb_vga_ctrl);

        pass_count      = 0;
        fail_count      = 0;
        HRESETn         = 1'b0;
        VGA_RSTn        = 1'b0;
        HSEL            = 1'b0;
        HADDR           = 32'h0;
        HTRANS          = 2'b00;
        HSIZE           = 3'b010;
        HWRITE          = 1'b0;
        HWDATA          = 32'h0;

        repeat (6) @(posedge HCLK);
        HRESETn  = 1'b1;
        VGA_RSTn = 1'b1;
        repeat (4) @(posedge HCLK);

        $display("============================================================");
        $display("  Nora32 v2.0 - Dual-Clock VGA Telemetry Controller Suite");
        $display("============================================================");

        // 1. Telemetry Control Registers R/W
        ahb_write(REG_BASE + 32'h00, 3'b010, 32'h0000_0007); // ENABLE | IMAGES | BARCHART
        ahb_write(REG_BASE + 32'h04, 3'b010, 32'd300 << 4);  // SW bar = 300 px after >> 4
        ahb_write(REG_BASE + 32'h08, 3'b010, 32'd20  << 4);  // HW bar = 20 px after >> 4
        ahb_write(REG_BASE + 32'h0C, 3'b010, 32'd4);         // shift = 4
        ahb_write(REG_BASE + 32'h10, 3'b010, 32'h0000_001F); // STATUS_FLAGS

        ahb_read(REG_BASE + 32'h00, rdata); check_eq(rdata, 32'h0000_0007, "VGA_CTRL R/W");
        ahb_read(REG_BASE + 32'h04, rdata); check_eq(rdata, 32'd4800,      "SW_CYCLES_REG R/W");
        ahb_read(REG_BASE + 32'h08, rdata); check_eq(rdata, 32'd320,       "HW_CYCLES_REG R/W");
        ahb_read(REG_BASE + 32'h0C, rdata); check_eq(rdata, 32'd4,         "BAR_SCALE_SHIFT R/W");
        ahb_read(REG_BASE + 32'h10, rdata); check_eq(rdata, 32'h0000_001F, "STATUS_FLAGS R/W");
        check_eq({31'd0, VGA_SYNC_N}, 32'd0, "ADV7123 VGA_SYNC_N Tied Low");

        // 2. Write Character VRAM Row 0: "NORA" (Yellow 0xE on Blue 0x1 -> attr = 0x1E)
        ahb_write(VRAM_BASE + 32'h00, 3'b010, {16'h0, 8'h1E, 8'h4E}); // 'N'
        ahb_write(VRAM_BASE + 32'h04, 3'b010, {16'h0, 8'h1E, 8'h4F}); // 'O'
        ahb_write(VRAM_BASE + 32'h08, 3'b010, {16'h0, 8'h1E, 8'h52}); // 'R'
        ahb_write(VRAM_BASE + 32'h0C, 3'b010, {16'h0, 8'h1E, 8'h41}); // 'A'

        // 3. Write Tile Buffer A (0x80 grayscale, test byte-lane write on word 0!)
        ahb_write(TILEA_BASE + 32'h00, 3'b010, 32'h8080_8080);
        ahb_write(TILEA_BASE + 32'h01, 3'b000, 32'h0000_4400); // byte 1 -> 0x44
        // Write row 10 word 0 of Tile A (addr offset = (10*16 + 0)*4 = 0x280)
        ahb_write(TILEA_BASE + 32'h280, 3'b010, 32'h8080_8080);

        // Write Tile Buffer B (0xF0 grayscale on row 10 word 0)
        ahb_write(TILEB_BASE + 32'h280, 3'b010, 32'hF0F0_F0F0);
        #1; // allow non-blocking M9K write to settle before peeking array

        // Verify byte-lane write in Dual-Clock M9K Tile Buffer A & B
        check_eq({dut.tile_a_b3[0], dut.tile_a_b2[0], dut.tile_a_b1[0], dut.tile_a_b0[0]},
                 32'h8080_4480, "Tile A Byte-Lane M9K Write Integrity");
        check_eq({dut.tile_b_b3[160], dut.tile_b_b2[160], dut.tile_b_b1[160], dut.tile_b_b0[160]},
                 32'hF0F0_F0F0, "Tile B M9K Write Integrity");

        // 4. Wait until Frame 2 starts so VSYNC latches our CDC shadow registers
        wait (VGA_VS === 1'b0);
        wait (VGA_VS === 1'b1);
        // Now measure full frame 2 timing and sample pixels!
        hsync_low_cnt   = 0;
        hs_period_cnt   = 0;
        vsync_low_lines = 0;
        vs_period_lines = 0;
        blank_rgb_err   = 0;
        seen_ta_px      = 0;
        seen_tb_px      = 0;
        seen_border_px  = 0;
        seen_sw_bar_px  = 0;
        seen_hw_bar_px  = 0;
        seen_text_fg_px = 0;
        seen_text_bg_px = 0;

        // Measure one HSYNC period & low width directly (exact rising-edge cycle count)
        @(negedge VGA_HS);
        cur_hs_low = 1;
        cur_hs_period = 1;
        begin : hs_measure
            forever begin
                @(posedge VGA_CLK);
                #1;
                if (VGA_HS === 1'b0) begin
                    if (cur_hs_period > cur_hs_low) disable hs_measure;
                    cur_hs_low++;
                end
                cur_hs_period++;
            end
        end
        check_eq(cur_hs_low,    96,  "VGA HSYNC Low Pulse == 96 Clks");
        check_eq(cur_hs_period, 800, "VGA HSYNC Total Period == 800 Clks");

        // Measure one full frame (525 lines) and VSYNC low pulse (2 lines)
        // Align to start of VSYNC falling edge
        @(negedge VGA_VS);
        vs_prev = 1'b0;
        hs_prev = VGA_HS;
        vsync_low_lines = 0;
        vs_period_lines = 0;
        line_cnt_vs     = 0;

        // Count lines until next VSYNC falling edge
        begin : frame_loop
            int ticks;
            for (ticks = 0; ticks < (800 * 526); ticks++) begin
                @(posedge VGA_CLK);
                if (hs_prev === 1'b1 && VGA_HS === 1'b0) begin
                    line_cnt_vs++;
                    if (VGA_VS === 1'b0) vsync_low_lines++;
                end
                if (!VGA_BLANK_N && (VGA_R !== 8'h00 || VGA_G !== 8'h00 || VGA_B !== 8'h00)) begin
                    blank_rgb_err++;
                end
                // Sample pixels via pipeline coords h_s2, v_s2
                if (VGA_BLANK_N) begin
                    // Row 0 char 0 ('N', Yellow 0xFFFF55 on Blue 0x0000AA)
                    if (dut.v_s2 < 10'd16 && dut.h_s2 < 10'd8) begin
                        if ({VGA_R, VGA_G, VGA_B} == 24'hFFFF55) seen_text_fg_px++;
                        if ({VGA_R, VGA_G, VGA_B} == 24'h0000AA) seen_text_bg_px++;
                    end
                    // Tile A row 10 (y=252..253, x=128..135) -> 0x808080
                    if (dut.v_s2 == 10'd253 && dut.h_s2 == 10'd130 &&
                        {VGA_R, VGA_G, VGA_B} == 24'h808080) seen_ta_px++;
                    // Tile A white border
                    if (dut.v_s2 == 10'd232 && dut.h_s2 == 10'd128 &&
                        {VGA_R, VGA_G, VGA_B} == 24'hFFFFFF) seen_border_px++;
                    // Tile B row 10 -> 0xF0F0F0
                    if (dut.v_s2 == 10'd253 && dut.h_s2 == 10'd386 &&
                        {VGA_R, VGA_G, VGA_B} == 24'hF0F0F0) seen_tb_px++;
                    // Red SW bar (x=120..419, y=400..421)
                    if (dut.v_s2 == 10'd410 && dut.h_s2 == 10'd200 &&
                        {VGA_R, VGA_G, VGA_B} == 24'hFF3333) seen_sw_bar_px++;
                    // Green HW bar (x=120..139, y=428..449)
                    if (dut.v_s2 == 10'd438 && dut.h_s2 == 10'd130 &&
                        {VGA_R, VGA_G, VGA_B} == 24'h22EE55) seen_hw_bar_px++;
                end
                hs_prev = VGA_HS;
                if (vs_prev === 1'b1 && VGA_VS === 1'b0) begin
                    disable frame_loop;
                end
                vs_prev = VGA_VS;
            end
        end

        check_eq(vsync_low_lines, 2,   "VGA VSYNC Low Pulse == 2 Lines");
        check_eq(line_cnt_vs,     525, "VGA Total Frame Lines == 525");
        check_eq(blank_rgb_err,   0,   "VGA_BLANK_N Forces RGB == 0 During Blanking");
        check_eq((seen_text_fg_px > 0 && seen_text_bg_px > 0) ? 32'd1 : 32'd0, 32'd1,
                 "VRAM + M9K Font ROM Renders Yellow 'N' on Blue");
        check_eq(seen_ta_px > 0 ? 32'd1 : 32'd0,     32'd1, "Tile A (0x80 Grayscale) 2x Render");
        check_eq(seen_tb_px > 0 ? 32'd1 : 32'd0,     32'd1, "Tile B (0xF0 Grayscale) 2x Render");
        check_eq(seen_sw_bar_px > 0 ? 32'd1 : 32'd0, 32'd1, "HW Bar Chart Red SW Bar (VSYNC CDC)");
        check_eq(seen_hw_bar_px > 0 ? 32'd1 : 32'd0, 32'd1, "HW Bar Chart Green HW Bar (VSYNC CDC)");
        check_eq(u_ahb_mon.violation_count, 0, "AHB Protocol Checker Zero Violations");

        $display("============================================================");
        $display("  VGA Controller Summary: %0d PASSED, %0d FAILED (%0d tx)",
                 pass_count, fail_count, u_ahb_mon.tx_count);
        $display("============================================================");

        if (fail_count != 0) $fatal(1, "VGA CONTROLLER TESTBENCH FAILED!");
        $finish;
    end

endmodule
