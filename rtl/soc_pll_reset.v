`timescale 1ns / 1ps

// =============================================================================
// Nora32 v2.0 - Dual-Clock ALTPLL & Synchronized Reset Manager
// Target: Intel Cyclone IV E (EP4CE115F29C7)
// Outputs: hclk = 50.0 MHz (c0), vga_clk = 25.0 MHz (c1),
//          pll_locked, hreset_n (synced to hclk), vga_rst_n (synced to vga_clk)
// =============================================================================
module soc_pll_reset (
    input  wire clk_50,
    input  wire key0_n,
    output wire hclk,
    output wire vga_clk,
    output wire pll_locked,
    output wire hreset_n,
    output wire vga_rst_n
);

`ifdef SIMULATION
    // Behavioral PLL fallback for Icarus Verilog simulation
    reg       vga_clk_reg    = 1'b0;
    reg [2:0] lock_cnt       = 3'd0;
    reg       pll_locked_reg = 1'b0;

    assign hclk       = clk_50;
    assign vga_clk    = vga_clk_reg;
    assign pll_locked = pll_locked_reg;

    always @(posedge clk_50 or negedge key0_n) begin
        if (!key0_n) begin
            vga_clk_reg    <= 1'b0;
            lock_cnt       <= 3'd0;
            pll_locked_reg <= 1'b0;
        end else begin
            vga_clk_reg <= ~vga_clk_reg;
            if (!pll_locked_reg) begin
                if (lock_cnt == 3'd3) begin
                    pll_locked_reg <= 1'b1;
                end else begin
                    lock_cnt <= lock_cnt + 3'd1;
                end
            end
        end
    end
`else
    // Intel Cyclone IV E ALTPLL Hard Block
    wire [4:0] pll_clks;

    altpll #(
        .bandwidth_type          ("AUTO"),
        .clk0_divide_by          (1),
        .clk0_duty_cycle         (50),
        .clk0_multiply_by        (1),
        .clk0_phase_shift        ("0"),
        .clk1_divide_by          (2),
        .clk1_duty_cycle         (50),
        .clk1_multiply_by        (1),
        .clk1_phase_shift        ("0"),
        .compensate_clock        ("CLK0"),
        .inclk0_input_frequency  (20000),
        .intended_device_family  ("Cyclone IV E"),
        .lpm_hint                ("CBX_MODULE_PREFIX=soc_pll_reset"),
        .lpm_type                ("altpll"),
        .operation_mode          ("NORMAL"),
        .pll_type                ("AUTO"),
        .port_areset             ("PORT_USED"),
        .port_inclk0             ("PORT_USED"),
        .port_locked             ("PORT_USED"),
        .port_clk0               ("PORT_USED"),
        .port_clk1               ("PORT_USED"),
        .self_reset_on_loss_lock ("OFF"),
        .width_clock             (5)
    ) u_pll (
        .areset   (~key0_n),
        .inclk    ({1'b0, clk_50}),
        .clk      (pll_clks),
        .locked   (pll_locked)
    );

    assign hclk    = pll_clks[0];
    assign vga_clk = pll_clks[1];
`endif

    // Independent 2-FF async-assert / sync-deassert reset synchronizers
    wire rst_async_n = key0_n & pll_locked;

    reg [1:0] hreset_sync = 2'b00;
    always @(posedge hclk or negedge rst_async_n) begin
        if (!rst_async_n) begin
            hreset_sync <= 2'b00;
        end else begin
            hreset_sync <= {hreset_sync[0], 1'b1};
        end
    end
    assign hreset_n = hreset_sync[1];

    reg [1:0] vga_rst_sync = 2'b00;
    always @(posedge vga_clk or negedge rst_async_n) begin
        if (!rst_async_n) begin
            vga_rst_sync <= 2'b00;
        end else begin
            vga_rst_sync <= {vga_rst_sync[0], 1'b1};
        end
    end
    assign vga_rst_n = vga_rst_sync[1];

endmodule
