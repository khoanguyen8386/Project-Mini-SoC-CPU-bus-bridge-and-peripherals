`timescale 1ns / 1ps

// =============================================================================
// Nora32 v2.0 - 6-Slave AHB-Lite to APB3 Bridge
// Secondary APB Decoder via PADDR[14:12]:
//   0: PSEL_GPIO  (0x4000_0000 - 0x4000_0FFF)
//   1: PSEL_TIMER (0x4000_1000 - 0x4000_1FFF)
//   2: PSEL_UART  (0x4000_2000 - 0x4000_2FFF)
//   3: PSEL_CLK   (0x4000_3000 - 0x4000_3FFF)
//   4: PSEL_DMA   (0x4000_4000 - 0x4000_4FFF)
//   5: PSEL_INTC  (0x4000_5000 - 0x4000_5FFF)
//   6..7: Unmapped (RAZ/WI, PREADY = 1'b1)
// =============================================================================
module ahb_to_apb_bridge (
    input  wire        HCLK,
    input  wire        HRESETn,

    // AHB-Lite Slave Interface (HSEL_APB)
    input  wire        HSEL,
    input  wire [31:0] HADDR,
    input  wire [1:0]  HTRANS,
    input  wire [2:0]  HSIZE,
    input  wire        HWRITE,
    input  wire        HREADY,
    input  wire [31:0] HWDATA,
    output reg  [31:0] HRDATA,
    output reg         HREADYOUT,
    output wire        HRESP,

    // Shared APB3 Master Outputs
    output reg  [31:0] PADDR,
    output reg         PENABLE,
    output reg         PWRITE,
    output reg  [31:0] PWDATA,

    // APB3 Slave Selects
    output reg         PSEL_GPIO,
    output reg         PSEL_TIMER,
    output reg         PSEL_UART,
    output reg         PSEL_CLK,
    output reg         PSEL_DMA,
    output reg         PSEL_INTC,

    // APB3 Slave Inputs
    input  wire [31:0] PRDATA_GPIO,
    input  wire        PREADY_GPIO,
    input  wire [31:0] PRDATA_TIMER,
    input  wire        PREADY_TIMER,
    input  wire [31:0] PRDATA_UART,
    input  wire        PREADY_UART,
    input  wire [31:0] PRDATA_CLK,
    input  wire        PREADY_CLK,
    input  wire [31:0] PRDATA_DMA,
    input  wire        PREADY_DMA,
    input  wire [31:0] PRDATA_INTC,
    input  wire        PREADY_INTC
);

    localparam [1:0] ST_IDLE   = 2'b00;
    localparam [1:0] ST_SETUP  = 2'b01;
    localparam [1:0] ST_ACCESS = 2'b10;

    reg  [1:0] state;
    wire       valid_ahb_req = HSEL && HREADY && HTRANS[1];
    wire [2:0] apb_slave_idx = PADDR[14:12];

    reg [31:0] prdata_mux;
    reg        pready_mux;

    always @(*) begin
        prdata_mux = 32'h0000_0000;
        pready_mux = 1'b1;

        case (apb_slave_idx)
            3'd0: begin
                prdata_mux = PRDATA_GPIO;
                pready_mux = PREADY_GPIO;
            end
            3'd1: begin
                prdata_mux = PRDATA_TIMER;
                pready_mux = PREADY_TIMER;
            end
            3'd2: begin
                prdata_mux = PRDATA_UART;
                pready_mux = PREADY_UART;
            end
            3'd3: begin
                prdata_mux = PRDATA_CLK;
                pready_mux = PREADY_CLK;
            end
            3'd4: begin
                prdata_mux = PRDATA_DMA;
                pready_mux = PREADY_DMA;
            end
            3'd5: begin
                prdata_mux = PRDATA_INTC;
                pready_mux = PREADY_INTC;
            end
            default: begin
                prdata_mux = 32'h0000_0000;
                pready_mux = 1'b1;
            end
        endcase
    end

    always @(posedge HCLK or negedge HRESETn) begin
        if (!HRESETn) begin
            state  <= ST_IDLE;
            PADDR  <= 32'h0000_0000;
            PWRITE <= 1'b0;
            PWDATA <= 32'h0000_0000;
        end else begin
            case (state)
                ST_IDLE: begin
                    if (valid_ahb_req) begin
                        state  <= ST_SETUP;
                        PADDR  <= HADDR;
                        PWRITE <= HWRITE;
                    end
                end
                ST_SETUP: begin
                    PWDATA <= HWDATA;
                    state  <= ST_ACCESS;
                end
                ST_ACCESS: begin
                    if (pready_mux) begin
                        state <= ST_IDLE;
                    end
                end
                default: state <= ST_IDLE;
            endcase
        end
    end

    always @(*) begin
        PSEL_GPIO  = 1'b0;
        PSEL_TIMER = 1'b0;
        PSEL_UART  = 1'b0;
        PSEL_CLK   = 1'b0;
        PSEL_DMA   = 1'b0;
        PSEL_INTC  = 1'b0;
        PENABLE    = 1'b0;
        HREADYOUT  = 1'b1;
        HRDATA     = prdata_mux;

        case (state)
            ST_IDLE: begin
                HREADYOUT = 1'b1;
            end
            ST_SETUP: begin
                HREADYOUT  = 1'b0;
                PENABLE    = 1'b0;
                PSEL_GPIO  = (apb_slave_idx == 3'd0);
                PSEL_TIMER = (apb_slave_idx == 3'd1);
                PSEL_UART  = (apb_slave_idx == 3'd2);
                PSEL_CLK   = (apb_slave_idx == 3'd3);
                PSEL_DMA   = (apb_slave_idx == 3'd4);
                PSEL_INTC  = (apb_slave_idx == 3'd5);
            end
            ST_ACCESS: begin
                HREADYOUT  = pready_mux;
                PENABLE    = 1'b1;
                PSEL_GPIO  = (apb_slave_idx == 3'd0);
                PSEL_TIMER = (apb_slave_idx == 3'd1);
                PSEL_UART  = (apb_slave_idx == 3'd2);
                PSEL_CLK   = (apb_slave_idx == 3'd3);
                PSEL_DMA   = (apb_slave_idx == 3'd4);
                PSEL_INTC  = (apb_slave_idx == 3'd5);
            end
            default: ;
        endcase
    end

    wire _unused_ok = &{1'b0, HSIZE};
    assign HRESP = 1'b0;

endmodule
