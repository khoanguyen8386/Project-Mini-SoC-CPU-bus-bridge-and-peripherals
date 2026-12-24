`timescale 1ns / 1ps

// =============================================================================
// Nora32 v2.0 - Dual-Clock 640x480 @ 60 Hz VGA Live Telemetry Dashboard
// AHB-Lite Base: 0x2000_0000 - 0x2000_7FFF (32 KB, HSEL_VGA)
// Sub-Address Map (HADDR[14:12]):
//   0x2000_0000 - 0x2000_3FFF (HADDR[14]==0)    : Character VRAM (80x30 word-aligned)
//   0x2000_4000 - 0x2000_4FFF (HADDR[14:12]=100): Tile Buffer A (Original 64x64)
//   0x2000_5000 - 0x2000_5FFF (HADDR[14:12]=101): Tile Buffer B (Filtered 64x64)
//   0x2000_6000 - 0x2000_603F (HADDR[14:12]=110): Telemetry Control Registers
//     +0x00 VGA_CTRL        (RW, reset 3'b111): [0]=EN, [1]=IMAGES, [2]=BARCHART
//     +0x04 SW_CYCLES_REG   (RW): Red bar cycle count
//     +0x08 HW_CYCLES_REG   (RW): Green bar cycle count
//     +0x0C BAR_SCALE_SHIFT (RW): [4:0] right-shift scale factor
//     +0x10 STATUS_FLAGS    (RW): Live status word
// Strict CDC:
//   - VRAM & Tile Buffers A/B use Dual-Clock M9K RAM (wr=HCLK, rd=VGA_CLK).
//   - Telemetry registers cross via 2-FF toggle handshake latched during VSYNC.
// =============================================================================
module ahb_vga_ctrl #(
    parameter FONT_HEX = "../sw/vga_font.hex",
    parameter FONT_MIF = "../sw/vga_font.mif"
)(
    // AHB-Lite Slave Domain (50 MHz HCLK)
    input  wire        HCLK,
    input  wire        HRESETn,
    input  wire        HSEL,
    input  wire [31:0] HADDR,
    input  wire [1:0]  HTRANS,
    input  wire [2:0]  HSIZE,
    input  wire        HWRITE,
    input  wire        HREADY,
    input  wire [31:0] HWDATA,
    output reg  [31:0] HRDATA,
    output wire        HREADYOUT,
    output wire        HRESP,

    // VGA Scanout Domain (25 MHz VGA_CLK)
    input  wire        VGA_CLK,
    input  wire        VGA_RSTn,
    output reg         VGA_HS,
    output reg         VGA_VS,
    output reg         VGA_BLANK_N,
    output wire        VGA_SYNC_N,
    output reg  [7:0]  VGA_R,
    output reg  [7:0]  VGA_G,
    output reg  [7:0]  VGA_B
);

    // -------------------------------------------------------------------------
    // Dual-Clock M9K Memories (NO async reset on RAM arrays or M9K read regs)
    // -------------------------------------------------------------------------
    // Character VRAM: 80 x 30 = 2400 cells (word-aligned inside 4096-entry bank)
    // [7:0] = ASCII, [11:8] = FG_COLOR, [15:12] = BG_COLOR
    (* ramstyle = "M9K" *) reg [7:0] vram_lo [0:4095];
    (* ramstyle = "M9K" *) reg [7:0] vram_hi [0:4095];

    // Tile Buffer A (Original 64x64 grayscale = 1024 x 32-bit, byte-writable)
    (* ramstyle = "M9K" *) reg [7:0] tile_a_b0 [0:1023];
    (* ramstyle = "M9K" *) reg [7:0] tile_a_b1 [0:1023];
    (* ramstyle = "M9K" *) reg [7:0] tile_a_b2 [0:1023];
    (* ramstyle = "M9K" *) reg [7:0] tile_a_b3 [0:1023];

    // Tile Buffer B (3x3 Filtered 64x64 grayscale = 1024 x 32-bit, byte-writable)
    (* ramstyle = "M9K" *) reg [7:0] tile_b_b0 [0:1023];
    (* ramstyle = "M9K" *) reg [7:0] tile_b_b1 [0:1023];
    (* ramstyle = "M9K" *) reg [7:0] tile_b_b2 [0:1023];
    (* ramstyle = "M9K" *) reg [7:0] tile_b_b3 [0:1023];

`ifdef SIMULATION
    integer m;
    initial begin
        for (m = 0; m < 4096; m = m + 1) begin
            vram_lo[m] = 8'h20; // space
            vram_hi[m] = 8'h0F; // white on black
        end
        for (m = 0; m < 1024; m = m + 1) begin
            tile_a_b0[m] = 8'h00; tile_a_b1[m] = 8'h00;
            tile_a_b2[m] = 8'h00; tile_a_b3[m] = 8'h00;
            tile_b_b0[m] = 8'h00; tile_b_b1[m] = 8'h00;
            tile_b_b2[m] = 8'h00; tile_b_b3[m] = 8'h00;
        end
    end
`endif

    // -------------------------------------------------------------------------
    // HCLK Domain: AHB-Lite Address Tracking & Byte-Lane Write Enables
    // -------------------------------------------------------------------------
    wire ahb_valid_req = HSEL && HREADY && HTRANS[1];

    reg        ahb_wr_pending;
    reg [14:0] ahb_wr_addr;
    reg [2:0]  ahb_wr_size;
    reg [14:0] ahb_rd_addr;

    always @(posedge HCLK or negedge HRESETn) begin
        if (!HRESETn) begin
            ahb_wr_pending <= 1'b0;
            ahb_wr_addr    <= 15'd0;
            ahb_wr_size    <= 3'b010;
            ahb_rd_addr    <= 15'd0;
        end else if (ahb_valid_req) begin
            ahb_wr_pending <= HWRITE;
            if (HWRITE) begin
                ahb_wr_addr <= HADDR[14:0];
                ahb_wr_size <= HSIZE;
            end else begin
                ahb_rd_addr <= HADDR[14:0];
            end
        end else if (HREADY) begin
            ahb_wr_pending <= 1'b0;
        end
    end

    reg [3:0] wr_bwe;
    always @(*) begin
        wr_bwe = 4'b0000;
        if (ahb_wr_pending && HREADY) begin
            case (ahb_wr_size)
                3'b000: begin
                    case (ahb_wr_addr[1:0])
                        2'b00:   wr_bwe = 4'b0001;
                        2'b01:   wr_bwe = 4'b0010;
                        2'b10:   wr_bwe = 4'b0100;
                        default: wr_bwe = 4'b1000;
                    endcase
                end
                3'b001: begin
                    wr_bwe = ahb_wr_addr[1] ? 4'b1100 : 4'b0011;
                end
                default: begin
                    wr_bwe = 4'b1111;
                end
            endcase
        end
    end

    wire wr_vram  = ahb_wr_pending && HREADY && (ahb_wr_addr[14] == 1'b0);
    wire wr_tileA = ahb_wr_pending && HREADY && (ahb_wr_addr[14:12] == 3'b100);
    wire wr_tileB = ahb_wr_pending && HREADY && (ahb_wr_addr[14:12] == 3'b101);
    wire wr_regs  = ahb_wr_pending && HREADY && (ahb_wr_addr[14:12] == 3'b110);

    // Dual-Clock M9K Write Ports (HCLK domain, no async reset)
    wire [11:0] vram_wr_idx = ahb_wr_addr[13:2];
    wire [9:0]  tile_wr_idx = ahb_wr_addr[11:2];

    always @(posedge HCLK) begin
        if (wr_vram) begin
            if (wr_bwe[0]) vram_lo[vram_wr_idx] <= HWDATA[7:0];
            if (wr_bwe[1]) vram_hi[vram_wr_idx] <= HWDATA[15:8];
        end
        if (wr_tileA) begin
            if (wr_bwe[0]) tile_a_b0[tile_wr_idx] <= HWDATA[7:0];
            if (wr_bwe[1]) tile_a_b1[tile_wr_idx] <= HWDATA[15:8];
            if (wr_bwe[2]) tile_a_b2[tile_wr_idx] <= HWDATA[23:16];
            if (wr_bwe[3]) tile_a_b3[tile_wr_idx] <= HWDATA[31:24];
        end
        if (wr_tileB) begin
            if (wr_bwe[0]) tile_b_b0[tile_wr_idx] <= HWDATA[7:0];
            if (wr_bwe[1]) tile_b_b1[tile_wr_idx] <= HWDATA[15:8];
            if (wr_bwe[2]) tile_b_b2[tile_wr_idx] <= HWDATA[23:16];
            if (wr_bwe[3]) tile_b_b3[tile_wr_idx] <= HWDATA[31:24];
        end
    end

    // Telemetry Control Registers (HCLK domain) + CDC Toggle
    reg [2:0]  vga_ctrl_reg;
    reg [31:0] sw_cycles_reg;
    reg [31:0] hw_cycles_reg;
    reg [4:0]  bar_scale_shift_reg;
    reg [31:0] status_flags_reg;
    reg        cfg_toggle_hclk;

    always @(posedge HCLK or negedge HRESETn) begin
        if (!HRESETn) begin
            vga_ctrl_reg        <= 3'b111;
            sw_cycles_reg       <= 32'd0;
            hw_cycles_reg       <= 32'd0;
            bar_scale_shift_reg <= 5'd0;
            status_flags_reg    <= 32'd0;
            cfg_toggle_hclk     <= 1'b0;
        end else if (wr_regs) begin
            cfg_toggle_hclk <= ~cfg_toggle_hclk;
            case (ahb_wr_addr[5:0])
                6'h00:   vga_ctrl_reg        <= HWDATA[2:0];
                6'h04:   sw_cycles_reg       <= HWDATA;
                6'h08:   hw_cycles_reg       <= HWDATA;
                6'h0C:   bar_scale_shift_reg <= HWDATA[4:0];
                6'h10:   status_flags_reg    <= HWDATA;
                default: ;
            endcase
        end
    end

    // AHB-Lite Read Mux (Control Registers readable; Dual-Clock RAMs are WO on AHB)
    always @(*) begin
        HRDATA = 32'h0000_0000;
        if (ahb_rd_addr[14:12] == 3'b110) begin
            case (ahb_rd_addr[5:0])
                6'h00:   HRDATA = {29'd0, vga_ctrl_reg};
                6'h04:   HRDATA = sw_cycles_reg;
                6'h08:   HRDATA = hw_cycles_reg;
                6'h0C:   HRDATA = {27'd0, bar_scale_shift_reg};
                6'h10:   HRDATA = status_flags_reg;
                default: HRDATA = 32'h0000_0000;
            endcase
        end
    end

    assign HREADYOUT = 1'b1;
    assign HRESP     = 1'b0;

    // -------------------------------------------------------------------------
    // VGA_CLK Domain: 640x480 @ 60 Hz Timing Generator (800 x 525 @ 25 MHz)
    // -------------------------------------------------------------------------
    localparam [9:0] H_ACTIVE = 10'd640;
    localparam [9:0] H_SYNC_S = 10'd656;
    localparam [9:0] H_SYNC_E = 10'd752;
    localparam [9:0] H_TOTAL  = 10'd800;

    localparam [9:0] V_ACTIVE = 10'd480;
    localparam [9:0] V_SYNC_S = 10'd490;
    localparam [9:0] V_SYNC_E = 10'd492;
    localparam [9:0] V_TOTAL  = 10'd525;

    // Overlay geometry constants
    localparam [9:0] TILE_Y_S = 10'd232;
    localparam [9:0] TILE_Y_E = 10'd360;
    localparam [9:0] TA_X_S   = 10'd128;
    localparam [9:0] TA_X_E   = 10'd256;
    localparam [9:0] TB_X_S   = 10'd384;
    localparam [9:0] TB_X_E   = 10'd512;

    localparam [9:0] BAR_X_S  = 10'd120;
    localparam [9:0] BAR_X_E  = 10'd520;

    reg [9:0] h_cnt;
    reg [9:0] v_cnt;

    always @(posedge VGA_CLK or negedge VGA_RSTn) begin
        if (!VGA_RSTn) begin
            h_cnt <= 10'd0;
            v_cnt <= 10'd0;
        end else begin
            if (h_cnt == H_TOTAL - 10'd1) begin
                h_cnt <= 10'd0;
                if (v_cnt == V_TOTAL - 10'd1)
                    v_cnt <= 10'd0;
                else
                    v_cnt <= v_cnt + 10'd1;
            end else begin
                h_cnt <= h_cnt + 10'd1;
            end
        end
    end

    // CDC: 2-FF toggle synchronizer + VSYNC blanking shadow capture
    reg        cfg_sync1, cfg_sync2, cfg_prev, cfg_dirty;
    reg [2:0]  vga_ctrl_sh;
    reg [31:0] sw_cyc_sh;
    reg [31:0] hw_cyc_sh;
    reg [4:0]  bar_shift_sh;

    wire vsync_latch = (v_cnt == V_ACTIVE) && (h_cnt == 10'd0);

    always @(posedge VGA_CLK or negedge VGA_RSTn) begin
        if (!VGA_RSTn) begin
            cfg_sync1    <= 1'b0;
            cfg_sync2    <= 1'b0;
            cfg_prev     <= 1'b0;
            cfg_dirty    <= 1'b0;
            vga_ctrl_sh  <= 3'b111;
            sw_cyc_sh    <= 32'd0;
            hw_cyc_sh    <= 32'd0;
            bar_shift_sh <= 5'd0;
        end else begin
            cfg_sync1 <= cfg_toggle_hclk;
            cfg_sync2 <= cfg_sync1;
            cfg_prev  <= cfg_sync2;

            if (cfg_sync2 != cfg_prev) begin
                cfg_dirty <= 1'b1;
            end

            if (vsync_latch && (cfg_dirty || (cfg_sync2 != cfg_prev))) begin
                cfg_dirty    <= 1'b0;
                vga_ctrl_sh  <= vga_ctrl_reg;
                sw_cyc_sh    <= sw_cycles_reg;
                hw_cyc_sh    <= hw_cycles_reg;
                bar_shift_sh <= bar_scale_shift_reg;
            end
        end
    end

    // Pre-compute clamped bar lengths (0..400 pixels)
    wire [31:0] sw_scaled = sw_cyc_sh >> bar_shift_sh;
    wire [31:0] hw_scaled = hw_cyc_sh >> bar_shift_sh;
    wire [9:0]  sw_bar_len = (sw_scaled > 32'd400) ? 10'd400 : sw_scaled[9:0];
    wire [9:0]  hw_bar_len = (hw_scaled > 32'd400) ? 10'd400 : hw_scaled[9:0];

    // -------------------------------------------------------------------------
    // Stage 0 -> Stage 1: Dual-Clock M9K Synchronous Read (VRAM + Tile A + Tile B)
    // -------------------------------------------------------------------------
    wire       active_s0 = (h_cnt < H_ACTIVE) && (v_cnt < V_ACTIVE);
    wire       hs_s0     = ~((h_cnt >= H_SYNC_S) && (h_cnt < H_SYNC_E));
    wire       vs_s0     = ~((v_cnt >= V_SYNC_S) && (v_cnt < V_SYNC_E));

    wire [6:0] char_col  = h_cnt[9:3];
    wire [4:0] char_row  = v_cnt[8:4];
    wire [11:0] vram_rd_addr = ({2'b00, char_row, 6'b000000} +
                                {4'b0000, char_row, 4'b0000} +
                                {5'b00000, char_col});

    wire [9:0] ta_lx = h_cnt - TA_X_S;
    wire [9:0] tb_lx = h_cnt - TB_X_S;
    wire [9:0] t_ly  = v_cnt - TILE_Y_S;

    wire [9:0] tile_a_rd_addr = {t_ly[6:1], ta_lx[6:3]};
    wire [9:0] tile_b_rd_addr = {t_ly[6:1], tb_lx[6:3]};

    reg [7:0] vram_rd_lo, vram_rd_hi;
    reg [7:0] ta_rd_b0, ta_rd_b1, ta_rd_b2, ta_rd_b3;
    reg [7:0] tb_rd_b0, tb_rd_b1, tb_rd_b2, tb_rd_b3;

    // Dual-Clock M9K Read Port (NO async reset)
    always @(posedge VGA_CLK) begin
        vram_rd_lo <= vram_lo[vram_rd_addr];
        vram_rd_hi <= vram_hi[vram_rd_addr];

        ta_rd_b0   <= tile_a_b0[tile_a_rd_addr];
        ta_rd_b1   <= tile_a_b1[tile_a_rd_addr];
        ta_rd_b2   <= tile_a_b2[tile_a_rd_addr];
        ta_rd_b3   <= tile_a_b3[tile_a_rd_addr];

        tb_rd_b0   <= tile_b_b0[tile_b_rd_addr];
        tb_rd_b1   <= tile_b_b1[tile_b_rd_addr];
        tb_rd_b2   <= tile_b_b2[tile_b_rd_addr];
        tb_rd_b3   <= tile_b_b3[tile_b_rd_addr];
    end

    reg [9:0] h_s1, v_s1;
    reg       active_s1, hs_s1, vs_s1;
    reg [1:0] ta_byte_s1, tb_byte_s1;

    always @(posedge VGA_CLK or negedge VGA_RSTn) begin
        if (!VGA_RSTn) begin
            h_s1       <= 10'd0;
            v_s1       <= 10'd0;
            active_s1  <= 1'b0;
            hs_s1      <= 1'b1;
            vs_s1      <= 1'b1;
            ta_byte_s1 <= 2'd0;
            tb_byte_s1 <= 2'd0;
        end else begin
            h_s1       <= h_cnt;
            v_s1       <= v_cnt;
            active_s1  <= active_s0;
            hs_s1      <= hs_s0;
            vs_s1      <= vs_s0;
            ta_byte_s1 <= ta_lx[2:1];
            tb_byte_s1 <= tb_lx[2:1];
        end
    end

    // -------------------------------------------------------------------------
    // Stage 1 -> Stage 2: M9K 8x16 Font ROM Read & Tile Byte Extraction
    // -------------------------------------------------------------------------
    wire [10:0] font_addr = {vram_rd_lo[6:0], v_s1[3:0]};
    wire [7:0]  font_bits;

    vga_font_rom #(
        .FONT_HEX (FONT_HEX),
        .FONT_MIF (FONT_MIF)
    ) u_font_rom (
        .clk  (VGA_CLK),
        .addr (font_addr),
        .data (font_bits)
    );

    reg [7:0] ta_px_sel, tb_px_sel;
    always @(*) begin
        case (ta_byte_s1)
            2'b00:   ta_px_sel = ta_rd_b0;
            2'b01:   ta_px_sel = ta_rd_b1;
            2'b10:   ta_px_sel = ta_rd_b2;
            default: ta_px_sel = ta_rd_b3;
        endcase
        case (tb_byte_s1)
            2'b00:   tb_px_sel = tb_rd_b0;
            2'b01:   tb_px_sel = tb_rd_b1;
            2'b10:   tb_px_sel = tb_rd_b2;
            default: tb_px_sel = tb_rd_b3;
        endcase
    end

    reg [9:0] h_s2, v_s2;
    reg       active_s2, hs_s2, vs_s2;
    reg [3:0] fg_s2, bg_s2;
    reg [7:0] ta_px_s2, tb_px_s2;

    always @(posedge VGA_CLK or negedge VGA_RSTn) begin
        if (!VGA_RSTn) begin
            h_s2      <= 10'd0;
            v_s2      <= 10'd0;
            active_s2 <= 1'b0;
            hs_s2     <= 1'b1;
            vs_s2     <= 1'b1;
            fg_s2     <= 4'hF;
            bg_s2     <= 4'h0;
            ta_px_s2  <= 8'h00;
            tb_px_s2  <= 8'h00;
        end else begin
            h_s2      <= h_s1;
            v_s2      <= v_s1;
            active_s2 <= active_s1;
            hs_s2     <= hs_s1;
            vs_s2     <= vs_s1;
            fg_s2     <= vram_rd_hi[3:0];
            bg_s2     <= vram_rd_hi[7:4];
            ta_px_s2  <= ta_px_sel;
            tb_px_s2  <= tb_px_sel;
        end
    end

    // -------------------------------------------------------------------------
    // Stage 2 -> Output: 16-Color Palette & Overlay Compositor
    // Priority: Tile A / Tile B + Borders > Hardware Bar Chart > Text Grid
    // -------------------------------------------------------------------------
    function [23:0] palette_rgb (input [3:0] idx);
        case (idx)
            4'h0: palette_rgb = 24'h000000; // Black
            4'h1: palette_rgb = 24'h0000AA; // Blue
            4'h2: palette_rgb = 24'h00AA00; // Green
            4'h3: palette_rgb = 24'h00AAAA; // Cyan
            4'h4: palette_rgb = 24'hAA0000; // Red
            4'h5: palette_rgb = 24'hAA00AA; // Magenta
            4'h6: palette_rgb = 24'hAA5500; // Amber
            4'h7: palette_rgb = 24'hAAAAAA; // Light Gray
            4'h8: palette_rgb = 24'h555555; // Dark Gray
            4'h9: palette_rgb = 24'h5555FF; // Bright Blue
            4'hA: palette_rgb = 24'h55FF55; // Bright Green
            4'hB: palette_rgb = 24'h55FFFF; // Bright Cyan
            4'hC: palette_rgb = 24'hFF5555; // Bright Red
            4'hD: palette_rgb = 24'hFF55FF; // Bright Magenta
            4'hE: palette_rgb = 24'hFFFF55; // Yellow
            4'hF: palette_rgb = 24'hFFFFFF; // White
        endcase
    endfunction

    wire        in_ta_img    = (h_s2 >= TA_X_S) && (h_s2 < TA_X_E) &&
                               (v_s2 >= TILE_Y_S) && (v_s2 < TILE_Y_E);
    wire        in_ta_box    = (h_s2 >= TA_X_S - 10'd2) && (h_s2 < TA_X_E + 10'd2) &&
                               (v_s2 >= TILE_Y_S - 10'd2) && (v_s2 < TILE_Y_E + 10'd2);

    wire        in_tb_img    = (h_s2 >= TB_X_S) && (h_s2 < TB_X_E) &&
                               (v_s2 >= TILE_Y_S) && (v_s2 < TILE_Y_E);
    wire        in_tb_box    = (h_s2 >= TB_X_S - 10'd2) && (h_s2 < TB_X_E + 10'd2) &&
                               (v_s2 >= TILE_Y_S - 10'd2) && (v_s2 < TILE_Y_E + 10'd2);

    wire        in_bar_panel = (h_s2 >= BAR_X_S - 10'd1) && (h_s2 <= BAR_X_E) &&
                               (v_s2 >= 10'd398) && (v_s2 <= 10'd451);
    wire        in_bar_edge  = in_bar_panel &&
                               ((h_s2 == BAR_X_S - 10'd1) || (h_s2 == BAR_X_E) ||
                                (v_s2 == 10'd398) || (v_s2 == 10'd451));
    wire        in_sw_bar    = (h_s2 >= BAR_X_S) && (h_s2 < BAR_X_S + sw_bar_len) &&
                               (v_s2 >= 10'd400) && (v_s2 <= 10'd421);
    wire        in_hw_bar    = (h_s2 >= BAR_X_S) && (h_s2 < BAR_X_S + hw_bar_len) &&
                               (v_s2 >= 10'd428) && (v_s2 <= 10'd449);

    wire        font_pix     = font_bits[3'd7 - h_s2[2:0]];
    wire [23:0] text_rgb     = font_pix ? palette_rgb(fg_s2) : palette_rgb(bg_s2);

    reg [23:0] mux_rgb;
    always @(*) begin
        mux_rgb = text_rgb;

        if (vga_ctrl_sh[2] && in_bar_panel) begin
            if (in_bar_edge)
                mux_rgb = 24'hFFFFFF;
            else if (in_sw_bar)
                mux_rgb = 24'hFF3333; // Red: SW benchmark cycles
            else if (in_hw_bar)
                mux_rgb = 24'h22EE55; // Green: HW+DMA benchmark cycles
            else
                mux_rgb = 24'h181824; // Track background
        end

        if (vga_ctrl_sh[1]) begin
            if (in_ta_img)
                mux_rgb = {ta_px_s2, ta_px_s2, ta_px_s2};
            else if (in_ta_box)
                mux_rgb = 24'hFFFFFF;
            else if (in_tb_img)
                mux_rgb = {tb_px_s2, tb_px_s2, tb_px_s2};
            else if (in_tb_box)
                mux_rgb = 24'hFFFFFF;
        end
    end

    always @(posedge VGA_CLK or negedge VGA_RSTn) begin
        if (!VGA_RSTn) begin
            VGA_HS      <= 1'b1;
            VGA_VS      <= 1'b1;
            VGA_BLANK_N <= 1'b0;
            VGA_R       <= 8'h00;
            VGA_G       <= 8'h00;
            VGA_B       <= 8'h00;
        end else begin
            VGA_HS      <= hs_s2;
            VGA_VS      <= vs_s2;
            VGA_BLANK_N <= active_s2;
            if (active_s2 && vga_ctrl_sh[0]) begin
                VGA_R <= mux_rgb[23:16];
                VGA_G <= mux_rgb[15:8];
                VGA_B <= mux_rgb[7:0];
            end else begin
                VGA_R <= 8'h00;
                VGA_G <= 8'h00;
                VGA_B <= 8'h00;
            end
        end
    end

    assign VGA_SYNC_N = 1'b0;

endmodule
