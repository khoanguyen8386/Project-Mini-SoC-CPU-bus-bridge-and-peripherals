`timescale 1ns / 1ps

// =============================================================================
// Nora32 v2.0 - 5-Channel Synchronous Clock-Enable Controller
// APB3 Base Address: 0x4000_3000 (PSEL_CLK, always clocked)
// CLK_EN_REG (+0x00, RW, reset 5'b11111):
//   [0] clk_en_gpio, [1] clk_en_timer, [2] clk_en_uart,
//   [3] clk_en_accel, [4] clk_en_dma
// =============================================================================
module apb_clk_ctrl (
    input  wire        PCLK,
    input  wire        PRESETn,
    input  wire        PSEL,
    input  wire        PENABLE,
    input  wire        PWRITE,
    input  wire [31:0] PADDR,
    input  wire [31:0] PWDATA,
    output reg  [31:0] PRDATA,
    output wire        PREADY,
    output wire        clk_en_gpio,
    output wire        clk_en_timer,
    output wire        clk_en_uart,
    output wire        clk_en_accel,
    output wire        clk_en_dma
);

    reg [4:0] clk_en_reg;
    wire      apb_write = PSEL && PENABLE && PWRITE;
    wire      apb_read  = PSEL && !PWRITE;

    always @(posedge PCLK or negedge PRESETn) begin
        if (!PRESETn) begin
            clk_en_reg <= 5'b11111;
        end else if (apb_write && (PADDR[7:0] == 8'h00)) begin
            clk_en_reg <= PWDATA[4:0];
        end
    end

    always @(*) begin
        PRDATA = 32'h0000_0000;
        if (apb_read && (PADDR[7:0] == 8'h00)) begin
            PRDATA = {27'h0, clk_en_reg};
        end
    end

    assign PREADY       = 1'b1;
    assign clk_en_gpio  = clk_en_reg[0];
    assign clk_en_timer = clk_en_reg[1];
    assign clk_en_uart  = clk_en_reg[2];
    assign clk_en_accel = clk_en_reg[3];
    assign clk_en_dma   = clk_en_reg[4];

endmodule
