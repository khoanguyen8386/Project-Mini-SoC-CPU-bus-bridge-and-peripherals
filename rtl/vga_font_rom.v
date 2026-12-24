`timescale 1ns / 1ps

// =============================================================================
// Nora32 v2.0 - 8x16 ASCII Bitmap Font ROM (128 chars x 16 rows x 8 bits = 2 KB)
// Infers Intel Cyclone IV E M9K Block RAM cleanly with synchronous read.
// =============================================================================
module vga_font_rom #(
    parameter FONT_HEX = "../sw/vga_font.hex",
    parameter FONT_MIF = "../sw/vga_font.mif"
)(
    input  wire        clk,
    input  wire [10:0] addr,
    output reg  [7:0]  data
);

    (* ramstyle = "M9K", ram_init_file = FONT_MIF *)
    reg [7:0] rom [0:2047];

`ifdef SIMULATION
    integer k;
    initial begin
        for (k = 0; k < 2048; k = k + 1) begin
            rom[k] = 8'h00;
        end
        if (FONT_HEX != "") begin
            $readmemh(FONT_HEX, rom);
        end
        data = 8'h00;
    end
`endif

    // Synchronous registered read (no async reset for clean M9K inference)
    always @(posedge clk) begin
        data <= rom[addr];
    end

endmodule
