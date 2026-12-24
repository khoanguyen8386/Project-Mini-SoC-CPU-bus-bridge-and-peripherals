`timescale 1ns / 1ps

// =============================================================================
// Nora32 v2.0 - Multi-Master AMBA 3 AHB-Lite Arbiter (M0: CPU, M1: DMA)
// Policy: DMA priority (M1 > M0) with burst lock protection and fairness yield
//         so CPU is never starved during continuous DMA traffic.
// AMBA 3 Guardrail:
//   - grant_addr changes ONLY on posedge HCLK when HREADY_SYS == 1'b1
//     and the current master is not holding HMASTLOCK.
//   - grant_data is retimed strictly when HREADY_SYS == 1'b1:
//     if (HREADY_SYS) grant_data <= grant_addr;
//   - Address/control muxed with grant_addr; HWDATA muxed with grant_data.
// =============================================================================
module ahb_arbiter (
    input  wire        HCLK,
    input  wire        HRESETn,
    input  wire        HREADY_SYS,

    // Master 0: CPU
    input  wire        HBUSREQ_M0,
    input  wire [31:0] HADDR_M0,
    input  wire [1:0]  HTRANS_M0,
    input  wire        HWRITE_M0,
    input  wire [2:0]  HSIZE_M0,
    input  wire [2:0]  HBURST_M0,
    input  wire [3:0]  HPROT_M0,
    input  wire        HMASTLOCK_M0,
    input  wire [31:0] HWDATA_M0,
    output wire        HGRANT_M0,

    // Master 1: DMA
    input  wire        HBUSREQ_M1,
    input  wire [31:0] HADDR_M1,
    input  wire [1:0]  HTRANS_M1,
    input  wire        HWRITE_M1,
    input  wire [2:0]  HSIZE_M1,
    input  wire [2:0]  HBURST_M1,
    input  wire [3:0]  HPROT_M1,
    input  wire        HMASTLOCK_M1,
    input  wire [31:0] HWDATA_M1,
    output wire        HGRANT_M1,

    // Shared AHB-Lite Bus Outputs
    output reg  [31:0] HADDR,
    output reg  [1:0]  HTRANS,
    output reg         HWRITE,
    output reg  [2:0]  HSIZE,
    output reg  [2:0]  HBURST,
    output reg  [3:0]  HPROT,
    output reg         HMASTLOCK,
    output reg  [31:0] HWDATA,

    // Exposed for Protocol Monitoring / Verification
    output reg         grant_addr,
    output reg         grant_data
);

    localparam [1:0] HTRANS_IDLE = 2'b00;

    wire cur_locked = grant_addr ? HMASTLOCK_M1 : HMASTLOCK_M0;
    reg  [1:0] dma_consec_cnt;

    always @(posedge HCLK or negedge HRESETn) begin
        if (!HRESETn) begin
            grant_addr     <= 1'b0;
            grant_data     <= 1'b0;
            dma_consec_cnt <= 2'd0;
        end else if (HREADY_SYS) begin
            // Strictly retime data-phase owner on HREADY_SYS
            grant_data <= grant_addr;

            // Update address-phase owner only when current burst is unlocked
            if (!cur_locked) begin
                if (HBUSREQ_M1 && HBUSREQ_M0) begin
                    if (grant_addr == 1'b1) begin
                        // Yield periodically to M0 to prevent CPU starvation
                        if (dma_consec_cnt >= 2'd1) begin
                            grant_addr     <= 1'b0;
                            dma_consec_cnt <= 2'd0;
                        end else begin
                            grant_addr     <= 1'b1;
                            dma_consec_cnt <= dma_consec_cnt + 2'd1;
                        end
                    end else begin
                        // M1 has priority over M0
                        grant_addr     <= 1'b1;
                        dma_consec_cnt <= 2'd0;
                    end
                end else if (HBUSREQ_M1) begin
                    grant_addr     <= 1'b1;
                    dma_consec_cnt <= 2'd0;
                end else if (HBUSREQ_M0) begin
                    grant_addr     <= 1'b0;
                    dma_consec_cnt <= 2'd0;
                end else begin
                    // Park bus on CPU (M0) when idle
                    grant_addr     <= 1'b0;
                    dma_consec_cnt <= 2'd0;
                end
            end
        end
    end

    assign HGRANT_M0 = ~grant_addr;
    assign HGRANT_M1 =  grant_addr;

    // Address / Control Multiplexer (uses grant_addr)
    always @(*) begin
        HADDR     = 32'h0000_0000;
        HTRANS    = HTRANS_IDLE;
        HWRITE    = 1'b0;
        HSIZE     = 3'b010;
        HBURST    = 3'b000;
        HPROT     = 4'b0011;
        HMASTLOCK = 1'b0;

        if (!HRESETn) begin
            HTRANS = HTRANS_IDLE;
        end else if (grant_addr == 1'b0) begin
            HADDR     = HADDR_M0;
            HTRANS    = HTRANS_M0;
            HWRITE    = HWRITE_M0;
            HSIZE     = HSIZE_M0;
            HBURST    = HBURST_M0;
            HPROT     = HPROT_M0;
            HMASTLOCK = HMASTLOCK_M0;
        end else begin
            HADDR     = HADDR_M1;
            HTRANS    = HTRANS_M1;
            HWRITE    = HWRITE_M1;
            HSIZE     = HSIZE_M1;
            HBURST    = HBURST_M1;
            HPROT     = HPROT_M1;
            HMASTLOCK = HMASTLOCK_M1;
        end
    end

    // Write Data Multiplexer (strictly uses retimed grant_data)
    always @(*) begin
        HWDATA = grant_data ? HWDATA_M1 : HWDATA_M0;
    end

endmodule
