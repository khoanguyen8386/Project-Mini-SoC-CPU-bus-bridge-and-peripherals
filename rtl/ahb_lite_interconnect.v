`timescale 1ns / 1ps

// =============================================================================
// Nora32 v2.0 - 5-Slave AMBA 3 AHB-Lite Interconnect & Default Slave
// Frozen Memory Map:
//   HSEL_SRAM  : 0x0000_0000 - 0x0000_1FFF (8 KB)
//   HSEL_ACCEL : 0x1000_0000 - 0x1000_0FFF (4 KB)
//   HSEL_VGA   : 0x2000_0000 - 0x2000_7FFF (32 KB)
//   HSEL_APB   : 0x4000_0000 - 0x4000_7FFF (32 KB)
//   HSEL_DEF   : All remaining unmapped space (2-cycle HRESP=ERROR)
// =============================================================================
module ahb_lite_interconnect (
    input  wire        HCLK,
    input  wire        HRESETn,

    // Shared AHB Address / Control
    input  wire [31:0] HADDR,
    input  wire [1:0]  HTRANS,

    // Combinational Slave Selects
    output reg         HSEL_SRAM,
    output reg         HSEL_ACCEL,
    output reg         HSEL_VGA,
    output reg         HSEL_APB,
    output reg         HSEL_DEF,

    // Slave 0: SRAM
    input  wire [31:0] HRDATA_SRAM,
    input  wire        HREADYOUT_SRAM,
    input  wire        HRESP_SRAM,

    // Slave 1: MAC Accelerator
    input  wire [31:0] HRDATA_ACCEL,
    input  wire        HREADYOUT_ACCEL,
    input  wire        HRESP_ACCEL,

    // Slave 2: VGA Telemetry Controller
    input  wire [31:0] HRDATA_VGA,
    input  wire        HREADYOUT_VGA,
    input  wire        HRESP_VGA,

    // Slave 3: AHB-to-APB3 Bridge
    input  wire [31:0] HRDATA_APB,
    input  wire        HREADYOUT_APB,
    input  wire        HRESP_APB,

    // Muxed Shared Response Outputs
    output reg  [31:0] HRDATA,
    output reg         HREADY,
    output reg         HRESP
);

    // -------------------------------------------------------------------------
    // Primary Address Decoder (Frozen Memory Map)
    // -------------------------------------------------------------------------
    always @(*) begin
        HSEL_SRAM  = 1'b0;
        HSEL_ACCEL = 1'b0;
        HSEL_VGA   = 1'b0;
        HSEL_APB   = 1'b0;
        HSEL_DEF   = 1'b0;

        if (HADDR[31:13] == 19'h00000) begin
            HSEL_SRAM  = 1'b1;
        end else if (HADDR[31:12] == 20'h10000) begin
            HSEL_ACCEL = 1'b1;
        end else if (HADDR[31:15] == 17'h04000) begin
            HSEL_VGA   = 1'b1;
        end else if (HADDR[31:15] == 17'h08000) begin
            HSEL_APB   = 1'b1;
        end else begin
            HSEL_DEF   = 1'b1;
        end
    end

    // -------------------------------------------------------------------------
    // Default Slave: Exact 2-Cycle ERROR on NONSEQ/SEQ, 0-Wait OKAY on IDLE/BUSY
    // -------------------------------------------------------------------------
    localparam DEF_IDLE = 1'b0;
    localparam DEF_ERR2 = 1'b1;

    reg def_state;
    reg HREADYOUT_DEF;
    reg HRESP_DEF;

    wire def_valid_trans = HSEL_DEF && HREADY && HTRANS[1];

    always @(posedge HCLK or negedge HRESETn) begin
        if (!HRESETn) begin
            def_state     <= DEF_IDLE;
            HREADYOUT_DEF <= 1'b1;
            HRESP_DEF     <= 1'b0;
        end else begin
            case (def_state)
                DEF_IDLE: begin
                    if (def_valid_trans) begin
                        def_state     <= DEF_ERR2;
                        HREADYOUT_DEF <= 1'b0;
                        HRESP_DEF     <= 1'b1;
                    end else begin
                        HREADYOUT_DEF <= 1'b1;
                        HRESP_DEF     <= 1'b0;
                    end
                end
                DEF_ERR2: begin
                    def_state     <= DEF_IDLE;
                    HREADYOUT_DEF <= 1'b1;
                    HRESP_DEF     <= 1'b1;
                end
            endcase
        end
    end

    // -------------------------------------------------------------------------
    // Retimed Data-Phase Response MUX (Strictly gated by HREADY)
    // -------------------------------------------------------------------------
    localparam [2:0] MUX_SRAM  = 3'd0;
    localparam [2:0] MUX_ACCEL = 3'd1;
    localparam [2:0] MUX_VGA   = 3'd2;
    localparam [2:0] MUX_APB   = 3'd3;
    localparam [2:0] MUX_DEF   = 3'd4;

    reg [2:0] hsel_data_phase;

    always @(posedge HCLK or negedge HRESETn) begin
        if (!HRESETn) begin
            hsel_data_phase <= MUX_SRAM;
        end else if (HREADY) begin
            if (HSEL_SRAM)
                hsel_data_phase <= MUX_SRAM;
            else if (HSEL_ACCEL)
                hsel_data_phase <= MUX_ACCEL;
            else if (HSEL_VGA)
                hsel_data_phase <= MUX_VGA;
            else if (HSEL_APB)
                hsel_data_phase <= MUX_APB;
            else
                hsel_data_phase <= MUX_DEF;
        end
    end

    always @(*) begin
        HRDATA = 32'h0000_0000;
        HREADY = 1'b1;
        HRESP  = 1'b0;

        case (hsel_data_phase)
            MUX_SRAM: begin
                HRDATA = HRDATA_SRAM;
                HREADY = HREADYOUT_SRAM;
                HRESP  = HRESP_SRAM;
            end
            MUX_ACCEL: begin
                HRDATA = HRDATA_ACCEL;
                HREADY = HREADYOUT_ACCEL;
                HRESP  = HRESP_ACCEL;
            end
            MUX_VGA: begin
                HRDATA = HRDATA_VGA;
                HREADY = HREADYOUT_VGA;
                HRESP  = HRESP_VGA;
            end
            MUX_APB: begin
                HRDATA = HRDATA_APB;
                HREADY = HREADYOUT_APB;
                HRESP  = HRESP_APB;
            end
            default: begin
                HRDATA = 32'h0000_0000;
                HREADY = HREADYOUT_DEF;
                HRESP  = HRESP_DEF;
            end
        endcase
    end

endmodule
