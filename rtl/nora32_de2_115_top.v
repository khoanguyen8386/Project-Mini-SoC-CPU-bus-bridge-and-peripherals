`timescale 1ns / 1ps

// =============================================================================
// Nora32 v2.0 - Terasic DE2-115 Board Top-Level Wrapper (EP4CE115F29C7)
// Integrates: soc_pll_reset, nora32_soc_top, 8-digit HEX display driver,
//             HD44780 16x2 LCD driver ("NORA32 SOC V2.0"), UART, ADV7123 VGA.
// =============================================================================
module nora32_de2_115_top (
    input  wire        CLOCK_50,
    input  wire [3:0]  KEY,
    input  wire [17:0] SW,
    output wire [17:0] LEDR,
    output wire [6:0]  HEX0,
    output wire [6:0]  HEX1,
    output wire [6:0]  HEX2,
    output wire [6:0]  HEX3,
    output wire [6:0]  HEX4,
    output wire [6:0]  HEX5,
    output wire [6:0]  HEX6,
    output wire [6:0]  HEX7,
    output wire        LCD_ON,
    output wire        LCD_BLON,
    output wire        LCD_RW,
    output wire        LCD_EN,
    output reg         LCD_RS,
    output reg  [7:0]  LCD_DATA,
    output wire        UART_TXD,
    input  wire        UART_RXD,
    output wire        VGA_CLK,
    output wire        VGA_HS,
    output wire        VGA_VS,
    output wire        VGA_BLANK_N,
    output wire        VGA_SYNC_N,
    output wire [7:0]  VGA_R,
    output wire [7:0]  VGA_G,
    output wire [7:0]  VGA_B
);

    wire hclk;
    wire vga_clk_int;
    wire pll_locked;
    wire hreset_n;
    wire vga_rst_n;

    soc_pll_reset u_pll_rst (
        .clk_50     (CLOCK_50),
        .key0_n     (KEY[0]),
        .hclk       (hclk),
        .vga_clk    (vga_clk_int),
        .pll_locked (pll_locked),
        .hreset_n   (hreset_n),
        .vga_rst_n  (vga_rst_n)
    );

    assign VGA_CLK = vga_clk_int;

    wire [31:0] dbg_pc;
    wire        dbg_soc_irq;
    wire        dbg_timer_irq;
    wire        dbg_dma_irq;
    wire        dbg_accel_irq;
    wire        dbg_uart_rx_irq;
    wire        dbg_grant_addr;

    nora32_soc_top #(
        .CLK_FREQ       (50_000_000),
        .UART_BAUD_RATE (115200),
        .TIMER_RELOAD   (32'd50_000_000),
        .INIT_HEX       ("../sw/firmware.hex"),
        .INIT_MIF       ("../sw/firmware.mif"),
        .FONT_HEX       ("../sw/vga_font.hex"),
        .FONT_MIF       ("../sw/vga_font.mif")
    ) u_soc (
        .HCLK            (hclk),
        .HRESETn         (hreset_n),
        .VGA_CLK         (vga_clk_int),
        .VGA_RSTn        (vga_rst_n),
        .gpio_sw_in      (SW),
        .gpio_ledr_out   (LEDR),
        .uart_txd        (UART_TXD),
        .uart_rxd        (UART_RXD),
        .vga_hs          (VGA_HS),
        .vga_vs          (VGA_VS),
        .vga_blank_n     (VGA_BLANK_N),
        .vga_sync_n      (VGA_SYNC_N),
        .vga_r           (VGA_R),
        .vga_g           (VGA_G),
        .vga_b           (VGA_B),
        .dbg_pc          (dbg_pc),
        .dbg_soc_irq     (dbg_soc_irq),
        .dbg_timer_irq   (dbg_timer_irq),
        .dbg_dma_irq     (dbg_dma_irq),
        .dbg_accel_irq   (dbg_accel_irq),
        .dbg_uart_rx_irq (dbg_uart_rx_irq),
        .dbg_grant_addr  (dbg_grant_addr)
    );

    // -------------------------------------------------------------------------
    // 1. Registered 16-bit Binary to 5-Digit BCD Converter (Double-Dabble)
    //    Registered to keep HEX/LCD logic off the SoC timing critical path.
    // -------------------------------------------------------------------------
    wire [15:0] cpu_result  = LEDR[15:0];
    wire [1:0]  cpu_mode    = SW[17:16];
    wire        is_dec_mode = (cpu_mode == 2'b01) || (cpu_mode == 2'b10);

    reg [19:0] bcd_comb;
    reg [19:0] bcd_reg;
    integer    b;

    always @(*) begin
        bcd_comb = 20'd0;
        for (b = 15; b >= 0; b = b - 1) begin
            if (bcd_comb[3:0]   >= 4'd5) bcd_comb[3:0]   = bcd_comb[3:0]   + 4'd3;
            if (bcd_comb[7:4]   >= 4'd5) bcd_comb[7:4]   = bcd_comb[7:4]   + 4'd3;
            if (bcd_comb[11:8]  >= 4'd5) bcd_comb[11:8]  = bcd_comb[11:8]  + 4'd3;
            if (bcd_comb[15:12] >= 4'd5) bcd_comb[15:12] = bcd_comb[15:12] + 4'd3;
            if (bcd_comb[19:16] >= 4'd5) bcd_comb[19:16] = bcd_comb[19:16] + 4'd3;
            bcd_comb = {bcd_comb[18:0], cpu_result[b]};
        end
    end

    always @(posedge hclk or negedge hreset_n) begin
        if (!hreset_n)
            bcd_reg <= 20'd0;
        else
            bcd_reg <= bcd_comb;
    end

    // -------------------------------------------------------------------------
    // 2. 8-Digit 7-Segment Display Decoder (HEX7..HEX0, Active-Low)
    // -------------------------------------------------------------------------
    function [6:0] seg7 (input [3:0] nib);
        case (nib)
            4'h0: seg7 = 7'b1000000;
            4'h1: seg7 = 7'b1111001;
            4'h2: seg7 = 7'b0100100;
            4'h3: seg7 = 7'b0110000;
            4'h4: seg7 = 7'b0011001;
            4'h5: seg7 = 7'b0010010;
            4'h6: seg7 = 7'b0000010;
            4'h7: seg7 = 7'b1111000;
            4'h8: seg7 = 7'b0000000;
            4'h9: seg7 = 7'b0010000;
            4'hA: seg7 = 7'b0001000;
            4'hB: seg7 = 7'b0000011;
            4'hC: seg7 = 7'b1000110;
            4'hD: seg7 = 7'b0100001;
            4'hE: seg7 = 7'b0000110;
            4'hF: seg7 = 7'b0001110;
        endcase
    endfunction

    assign HEX0 = seg7(is_dec_mode ? bcd_reg[3:0]   : cpu_result[3:0]);
    assign HEX1 = seg7(is_dec_mode ? bcd_reg[7:4]   : cpu_result[7:4]);
    assign HEX2 = seg7(is_dec_mode ? bcd_reg[11:8]  : cpu_result[11:8]);
    assign HEX3 = seg7(is_dec_mode ? bcd_reg[15:12] : cpu_result[15:12]);
    assign HEX4 = is_dec_mode ? seg7(bcd_reg[19:16]) : 7'b1111111;
    assign HEX5 = seg7({2'b00, cpu_mode});
    assign HEX6 = seg7(dbg_pc[3:0]);
    assign HEX7 = seg7(dbg_pc[7:4]);

    // -------------------------------------------------------------------------
    // 3. HD44780 16x2 Character LCD Controller
    //    Line 1: "NORA32 SOC V2.0 "
    //    Line 2: Live Mode & Result/Speedup (e.g. "M1:CONV OUT:0123")
    // -------------------------------------------------------------------------
    assign LCD_ON   = 1'b1;
    assign LCD_BLON = 1'b1;
    assign LCD_RW   = 1'b0;

    function [7:0] hex_to_ascii (input [3:0] nib);
        hex_to_ascii = (nib < 4'd10) ? (8'h30 + {4'd0, nib}) : (8'h37 + {4'd0, nib});
    endfunction

    wire [7:0] d4_ascii = is_dec_mode ? hex_to_ascii(bcd_reg[19:16]) : " ";
    wire [7:0] d3_ascii = hex_to_ascii(is_dec_mode ? bcd_reg[15:12] : cpu_result[15:12]);
    wire [7:0] d2_ascii = hex_to_ascii(is_dec_mode ? bcd_reg[11:8]  : cpu_result[11:8]);
    wire [7:0] d1_ascii = hex_to_ascii(is_dec_mode ? bcd_reg[7:4]   : cpu_result[7:4]);
    wire [7:0] d0_ascii = hex_to_ascii(is_dec_mode ? bcd_reg[3:0]   : cpu_result[3:0]);

    reg [15:0] lcd_cnt;
    reg [5:0]  lcd_step;

    always @(posedge hclk or negedge hreset_n) begin
        if (!hreset_n) begin
            lcd_cnt  <= 16'd0;
            lcd_step <= 6'd0;
        end else begin
            lcd_cnt <= lcd_cnt + 16'd1;
            if (lcd_cnt == 16'hFFFF) begin
                if (lcd_step == 6'd38)
                    lcd_step <= 6'd5;
                else
                    lcd_step <= lcd_step + 6'd1;
            end
        end
    end

    assign LCD_EN = (lcd_cnt[15:14] == 2'b01);

    always @(*) begin
        LCD_RS   = 1'b1;
        LCD_DATA = " ";
        case (lcd_step)
            // Initialization
            6'd0:  begin LCD_RS = 1'b0; LCD_DATA = 8'h38; end
            6'd1:  begin LCD_RS = 1'b0; LCD_DATA = 8'h0C; end
            6'd2:  begin LCD_RS = 1'b0; LCD_DATA = 8'h01; end
            6'd3:  begin LCD_RS = 1'b0; LCD_DATA = 8'h06; end
            6'd4:  begin LCD_RS = 1'b0; LCD_DATA = 8'h06; end

            // Line 1: "NORA32 SOC V2.0 "
            6'd5:  begin LCD_RS = 1'b0; LCD_DATA = 8'h80; end
            6'd6:  LCD_DATA = "N";
            6'd7:  LCD_DATA = "O";
            6'd8:  LCD_DATA = "R";
            6'd9:  LCD_DATA = "A";
            6'd10: LCD_DATA = "3";
            6'd11: LCD_DATA = "2";
            6'd12: LCD_DATA = " ";
            6'd13: LCD_DATA = "S";
            6'd14: LCD_DATA = "O";
            6'd15: LCD_DATA = "C";
            6'd16: LCD_DATA = " ";
            6'd17: LCD_DATA = "V";
            6'd18: LCD_DATA = "2";
            6'd19: LCD_DATA = ".";
            6'd20: LCD_DATA = "0";
            6'd21: LCD_DATA = " ";

            // Line 2: Live Mode & Output / Speedup
            6'd22: begin LCD_RS = 1'b0; LCD_DATA = 8'hC0; end
            6'd23: LCD_DATA = SW[15] ? "P" : "M";
            6'd24: LCD_DATA = SW[15] ? "A" : (8'h30 + {6'd0, cpu_mode});
            6'd25: LCD_DATA = SW[15] ? "U" : ":";
            6'd26: LCD_DATA = SW[15] ? "S" : ((cpu_mode == 2'd0) ? "K" : (cpu_mode == 2'd1) ? "C" : (cpu_mode == 2'd2) ? "D" : "B");
            6'd27: LCD_DATA = SW[15] ? "E" : ((cpu_mode == 2'd0) ? "I" : (cpu_mode == 2'd1) ? "O" : (cpu_mode == 2'd2) ? "M" : "N");
            6'd28: LCD_DATA = SW[15] ? "D" : ((cpu_mode == 2'd0) ? "T" : (cpu_mode == 2'd1) ? "N" : (cpu_mode == 2'd2) ? "A" : "C");
            6'd29: LCD_DATA = SW[15] ? " " : ((cpu_mode == 2'd0) ? "T" : (cpu_mode == 2'd1) ? "V" : (cpu_mode == 2'd2) ? " " : "H");
            6'd30: LCD_DATA = " ";
            6'd31: LCD_DATA = "O";
            6'd32: LCD_DATA = "U";
            6'd33: LCD_DATA = "T";
            6'd34: LCD_DATA = is_dec_mode ? d4_ascii : ":";
            6'd35: LCD_DATA = d3_ascii;
            6'd36: LCD_DATA = d2_ascii;
            6'd37: LCD_DATA = d1_ascii;
            6'd38: LCD_DATA = d0_ascii;
            default: begin LCD_RS = 1'b0; LCD_DATA = 8'h80; end
        endcase
    end

endmodule
