`timescale 1ns / 1ps

// =============================================================================
// Nora32 v2.0 - 8 KB True Dual-Port M9K On-Chip SRAM (2048 x 32-bit)
// Address Range: 0x0000_0000 - 0x0000_1FFF (Word Index: addr[12:2])
// Port A: Synchronous Instruction Fetch gated by imem_en
// Port B: 0-Wait AMBA 3 AHB-Lite Data Slave with Byte-Lane Write Enables
// =============================================================================
module onchip_sram #(
    parameter INIT_HEX    = "../sw/firmware.hex",
    parameter INIT_MIF    = "firmware.mif",
    parameter INIT_MIF_B0 = "../sw/firmware_b0.mif",
    parameter INIT_MIF_B1 = "../sw/firmware_b1.mif",
    parameter INIT_MIF_B2 = "../sw/firmware_b2.mif",
    parameter INIT_MIF_B3 = "../sw/firmware_b3.mif"
)(
    input  wire        HCLK,
    input  wire        HRESETn,

    // Port A: CPU Instruction Fetch (Synchronous M9K Read)
    input  wire [31:0] imem_addr,
    input  wire        imem_en,
    output reg  [31:0] imem_rdata,

    // Port B: AMBA 3 AHB-Lite Slave Interface
    input  wire        HSEL,
    input  wire [31:0] HADDR,
    input  wire [1:0]  HTRANS,
    input  wire [2:0]  HSIZE,
    input  wire        HWRITE,
    input  wire        HREADY,
    input  wire [31:0] HWDATA,
    output wire [31:0] HRDATA,
    output wire        HREADYOUT,
    output wire        HRESP
);

    // 4 separate 8-bit byte-lane arrays for reliable Cyclone IV M9K inference.
    // Never reset RAM arrays inside an async reset block.
    (* ramstyle = "M9K", ram_init_file = INIT_MIF_B0 *) reg [7:0] mem_b0 [0:2047];
    (* ramstyle = "M9K", ram_init_file = INIT_MIF_B1 *) reg [7:0] mem_b1 [0:2047];
    (* ramstyle = "M9K", ram_init_file = INIT_MIF_B2 *) reg [7:0] mem_b2 [0:2047];
    (* ramstyle = "M9K", ram_init_file = INIT_MIF_B3 *) reg [7:0] mem_b3 [0:2047];

`ifdef SIMULATION
    reg [31:0] init_mem_tmp [0:2047];
    integer    init_idx;
    initial begin
        for (init_idx = 0; init_idx < 2048; init_idx = init_idx + 1) begin
            mem_b0[init_idx]       = 8'h00;
            mem_b1[init_idx]       = 8'h00;
            mem_b2[init_idx]       = 8'h00;
            mem_b3[init_idx]       = 8'h00;
            init_mem_tmp[init_idx] = 32'h0000_0000;
        end
        if (INIT_HEX != "") begin
            $readmemh(INIT_HEX, init_mem_tmp);
            for (init_idx = 0; init_idx < 2048; init_idx = init_idx + 1) begin
                mem_b0[init_idx] = init_mem_tmp[init_idx][7:0];
                mem_b1[init_idx] = init_mem_tmp[init_idx][15:8];
                mem_b2[init_idx] = init_mem_tmp[init_idx][23:16];
                mem_b3[init_idx] = init_mem_tmp[init_idx][31:24];
            end
        end
        imem_rdata = 32'h0000_0000;
    end
`endif

    // -------------------------------------------------------------------------
    // Port A: Synchronous Instruction Fetch Read (No async reset)
    // -------------------------------------------------------------------------
    wire [10:0] imem_word_addr = imem_addr[12:2];

    always @(posedge HCLK) begin
        if (imem_en) begin
            imem_rdata <= {mem_b3[imem_word_addr],
                           mem_b2[imem_word_addr],
                           mem_b1[imem_word_addr],
                           mem_b0[imem_word_addr]};
        end
    end

    // -------------------------------------------------------------------------
    // Port B: AHB-Lite Address Decode & Little-Endian Byte-Enable Generator
    // -------------------------------------------------------------------------
    wire        ahb_valid_req = HSEL && HREADY && HTRANS[1];
    wire        ahb_rd_req    = ahb_valid_req && !HWRITE;
    wire        ahb_wr_req    = ahb_valid_req &&  HWRITE;
    wire [10:0] ahb_req_addr  = HADDR[12:2];

    reg [3:0] req_byte_we;
    always @(*) begin
        req_byte_we = 4'b0000;
        case (HSIZE)
            3'b000: begin // Byte (SB)
                case (HADDR[1:0])
                    2'b00:   req_byte_we = 4'b0001;
                    2'b01:   req_byte_we = 4'b0010;
                    2'b10:   req_byte_we = 4'b0100;
                    default: req_byte_we = 4'b1000;
                endcase
            end
            3'b001: begin // Halfword (SH)
                if (HADDR[1] == 1'b0)
                    req_byte_we = 4'b0011;
                else
                    req_byte_we = 4'b1100;
            end
            default: begin // Word (SW)
                req_byte_we = 4'b1111;
            end
        endcase
    end

    // -------------------------------------------------------------------------
    // Port B: 1-Entry Write-Posting Buffer & Byte-Level RAW Forwarding
    // Guarantees 0-wait-state back-to-back Write->Read and INCR4 burst traffic.
    // -------------------------------------------------------------------------
    reg        ahb_wr_data_phase;
    reg [10:0] ahb_wr_addr;
    reg [3:0]  ahb_wr_bwe;

    reg        wbuf_valid;
    reg [10:0] wbuf_addr;
    reg [3:0]  wbuf_bwe;
    reg [31:0] wbuf_data;

    reg [3:0]  rd_fwd_bwe;
    reg [31:0] rd_fwd_data;

    // Combinational Port B RAM control (single read/write port per byte lane)
    reg [10:0] portb_addr;
    reg [3:0]  portb_we;
    reg [31:0] portb_wdata;

    always @(*) begin
        portb_addr  = ahb_req_addr;
        portb_we    = 4'b0000;
        portb_wdata = 32'h0000_0000;

        if (ahb_rd_req) begin
            // Prioritize synchronous read for 0-wait AHB read response
            portb_addr  = ahb_req_addr;
            portb_we    = 4'b0000;
        end else if (ahb_wr_data_phase && HREADY) begin
            // Commit current data-phase write directly into M9K
            portb_addr  = ahb_wr_addr;
            portb_we    = ahb_wr_bwe;
            portb_wdata = HWDATA;
        end else if (wbuf_valid && HREADY) begin
            // Drain posted write buffer when Port B is idle and bus is ready
            portb_addr  = wbuf_addr;
            portb_we    = wbuf_bwe;
            portb_wdata = wbuf_data;
        end
    end

    // Port B Synchronous M9K Access (No async reset on RAM or read registers)
    // Hold read output registers during wait states (!HREADY) for AHB compliance.
    reg [7:0] portb_rdata_b0;
    reg [7:0] portb_rdata_b1;
    reg [7:0] portb_rdata_b2;
    reg [7:0] portb_rdata_b3;

    always @(posedge HCLK) begin
        if (portb_we[0]) mem_b0[portb_addr] <= portb_wdata[7:0];
        if (portb_we[1]) mem_b1[portb_addr] <= portb_wdata[15:8];
        if (portb_we[2]) mem_b2[portb_addr] <= portb_wdata[23:16];
        if (portb_we[3]) mem_b3[portb_addr] <= portb_wdata[31:24];

        if (HREADY) begin
            portb_rdata_b0 <= mem_b0[portb_addr];
            portb_rdata_b1 <= mem_b1[portb_addr];
            portb_rdata_b2 <= mem_b2[portb_addr];
            portb_rdata_b3 <= mem_b3[portb_addr];
        end
    end

    // Control registers for write-posting buffer & forwarding metadata
    always @(posedge HCLK or negedge HRESETn) begin
        if (!HRESETn) begin
            ahb_wr_data_phase <= 1'b0;
            ahb_wr_addr       <= 11'd0;
            ahb_wr_bwe        <= 4'b0000;
            wbuf_valid        <= 1'b0;
            wbuf_addr         <= 11'd0;
            wbuf_bwe          <= 4'b0000;
            wbuf_data         <= 32'h0000_0000;
            rd_fwd_bwe        <= 4'b0000;
            rd_fwd_data       <= 32'h0000_0000;
        end else begin
            // Track next AHB data-phase write
            if (ahb_wr_req) begin
                ahb_wr_data_phase <= 1'b1;
                ahb_wr_addr       <= ahb_req_addr;
                ahb_wr_bwe        <= req_byte_we;
            end else if (HREADY) begin
                ahb_wr_data_phase <= 1'b0;
            end

            // Update write-posting buffer and read-after-write forwarding state
            if (ahb_rd_req) begin
                // Default: clear forwarding unless hit by pending write
                rd_fwd_bwe  <= 4'b0000;
                rd_fwd_data <= 32'h0000_0000;

                if (ahb_wr_data_phase) begin
                    // AHB guarantees HREADY=1 here because ahb_rd_req includes HREADY.
                    // Post data-phase write into wbuf (merging if same address as existing wbuf).
                    wbuf_valid <= 1'b1;
                    wbuf_addr  <= ahb_wr_addr;
                    if (wbuf_valid && (wbuf_addr == ahb_wr_addr)) begin
                        wbuf_bwe         <= wbuf_bwe | ahb_wr_bwe;
                        wbuf_data[7:0]   <= ahb_wr_bwe[0] ? HWDATA[7:0]   : wbuf_data[7:0];
                        wbuf_data[15:8]  <= ahb_wr_bwe[1] ? HWDATA[15:8]  : wbuf_data[15:8];
                        wbuf_data[23:16] <= ahb_wr_bwe[2] ? HWDATA[23:16] : wbuf_data[23:16];
                        wbuf_data[31:24] <= ahb_wr_bwe[3] ? HWDATA[31:24] : wbuf_data[31:24];
                    end else begin
                        wbuf_bwe  <= ahb_wr_bwe;
                        wbuf_data <= HWDATA;
                    end

                    // Forward bytes matching the read address (data-phase write wins over wbuf)
                    if (wbuf_valid && (wbuf_addr == ahb_req_addr) && (ahb_wr_addr == ahb_req_addr)) begin
                        rd_fwd_bwe         <= wbuf_bwe | ahb_wr_bwe;
                        rd_fwd_data[7:0]   <= ahb_wr_bwe[0] ? HWDATA[7:0]   : wbuf_data[7:0];
                        rd_fwd_data[15:8]  <= ahb_wr_bwe[1] ? HWDATA[15:8]  : wbuf_data[15:8];
                        rd_fwd_data[23:16] <= ahb_wr_bwe[2] ? HWDATA[23:16] : wbuf_data[23:16];
                        rd_fwd_data[31:24] <= ahb_wr_bwe[3] ? HWDATA[31:24] : wbuf_data[31:24];
                    end else if (ahb_wr_addr == ahb_req_addr) begin
                        rd_fwd_bwe  <= ahb_wr_bwe;
                        rd_fwd_data <= HWDATA;
                    end else if (wbuf_valid && (wbuf_addr == ahb_req_addr)) begin
                        rd_fwd_bwe  <= wbuf_bwe;
                        rd_fwd_data <= wbuf_data;
                    end
                end else if (wbuf_valid && (wbuf_addr == ahb_req_addr)) begin
                    // Read hits posted write buffer
                    rd_fwd_bwe  <= wbuf_bwe;
                    rd_fwd_data <= wbuf_data;
                end
            end else if (ahb_wr_data_phase && HREADY) begin
                // Data-phase write committed directly to M9K; clear stale wbuf if overwritten
                rd_fwd_bwe <= 4'b0000;
                if (wbuf_valid && (wbuf_addr == ahb_wr_addr)) begin
                    // Keep only bytes not overwritten by the newer write
                    if ((wbuf_bwe & ~ahb_wr_bwe) == 4'b0000) begin
                        wbuf_valid <= 1'b0;
                        wbuf_bwe   <= 4'b0000;
                    end else begin
                        wbuf_bwe   <= wbuf_bwe & ~ahb_wr_bwe;
                    end
                end
            end else if (wbuf_valid && HREADY) begin
                // Posted write buffer drained to M9K
                rd_fwd_bwe <= 4'b0000;
                wbuf_valid <= 1'b0;
                wbuf_bwe   <= 4'b0000;
            end else if (HREADY) begin
                rd_fwd_bwe <= 4'b0000;
            end
        end
    end

    // Byte-wise forwarded AHB read data output
    assign HRDATA[7:0]   = rd_fwd_bwe[0] ? rd_fwd_data[7:0]   : portb_rdata_b0;
    assign HRDATA[15:8]  = rd_fwd_bwe[1] ? rd_fwd_data[15:8]  : portb_rdata_b1;
    assign HRDATA[23:16] = rd_fwd_bwe[2] ? rd_fwd_data[23:16] : portb_rdata_b2;
    assign HRDATA[31:24] = rd_fwd_bwe[3] ? rd_fwd_data[31:24] : portb_rdata_b3;

    assign HREADYOUT = 1'b1;
    assign HRESP     = 1'b0;

endmodule
