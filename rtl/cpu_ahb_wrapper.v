`timescale 1ns / 1ps

// =============================================================================
// Nora32 v2.0 - CPU AMBA 3 AHB-Lite Master 0 Wrapper
// Handshakes with ahb_arbiter via HBUSREQ / HGRANT / HREADY_SYS.
// Advances from address phase to data phase strictly on mem_req && HGRANT && HREADY_SYS.
// =============================================================================
module cpu_ahb_wrapper (
    input  wire        HCLK,
    input  wire        HRESETn,

    // CPU Core Data Memory Interface
    input  wire        mem_req,
    input  wire        mem_we,
    input  wire [2:0]  mem_size,
    input  wire [31:0] mem_addr,
    input  wire [31:0] mem_wdata,
    output wire [31:0] mem_rdata,
    output wire        cpu_stall,

    // Arbiter Handshake
    output wire        HBUSREQ,
    input  wire        HGRANT,

    // AHB-Lite Master 0 Bus Outputs
    output reg  [31:0] HADDR,
    output reg  [2:0]  HBURST,
    output reg         HMASTLOCK,
    output reg  [3:0]  HPROT,
    output reg  [2:0]  HSIZE,
    output reg  [1:0]  HTRANS,
    output reg  [31:0] HWDATA,
    output reg         HWRITE,

    // Shared System Bus Inputs
    input  wire [31:0] HRDATA,
    input  wire        HREADY_SYS,
    input  wire        HRESP
);

    localparam [1:0] HTRANS_IDLE   = 2'b00;
    localparam [1:0] HTRANS_NONSEQ = 2'b10;

    localparam ST_ADDR_PHASE = 1'b0;
    localparam ST_DATA_PHASE = 1'b1;

    reg        state;
    reg [31:0] wdata_latched;

    always @(posedge HCLK or negedge HRESETn) begin
        if (!HRESETn) begin
            state         <= ST_ADDR_PHASE;
            wdata_latched <= 32'h0000_0000;
        end else begin
            case (state)
                ST_ADDR_PHASE: begin
                    if (mem_req && HGRANT && HREADY_SYS) begin
                        state         <= ST_DATA_PHASE;
                        wdata_latched <= mem_wdata;
                    end
                end
                ST_DATA_PHASE: begin
                    if (HREADY_SYS) begin
                        state <= ST_ADDR_PHASE;
                    end
                end
            endcase
        end
    end

    always @(*) begin
        HADDR     = 32'h0000_0000;
        HBURST    = 3'b000;
        HMASTLOCK = 1'b0;
        HPROT     = 4'b0011;
        HSIZE     = 3'b010;
        HTRANS    = HTRANS_IDLE;
        HWDATA    = 32'h0000_0000;
        HWRITE    = 1'b0;

        if (!HRESETn) begin
            HTRANS = HTRANS_IDLE;
        end else if (state == ST_ADDR_PHASE) begin
            if (mem_req && HGRANT) begin
                HADDR  = mem_addr;
                HSIZE  = mem_size;
                HTRANS = HTRANS_NONSEQ;
                HWRITE = mem_we;
            end
        end else begin
            HTRANS = HTRANS_IDLE;
            HWDATA = wdata_latched;
        end
    end

    assign HBUSREQ   = mem_req || (state == ST_DATA_PHASE);
    assign cpu_stall = (state == ST_ADDR_PHASE) ? mem_req : ~HREADY_SYS;
    assign mem_rdata = HRDATA;

endmodule
