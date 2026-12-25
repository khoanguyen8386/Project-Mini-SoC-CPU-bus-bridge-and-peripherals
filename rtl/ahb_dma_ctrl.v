`timescale 1ns / 1ps

// =============================================================================
// Nora32 v2.0 - AHB-Lite Master 1 DMA Controller (Single & INCR4 Bursts)
// APB3 Config Base: 0x4000_4000 (PSEL_DMA, always accessible)
//   +0x00 DMA_SRC    (RW): 32-bit word-aligned source address
//   +0x04 DMA_DST    (RW): 32-bit word-aligned destination address
//   +0x08 DMA_LEN    (RW): Word count (1..4096)
//   +0x0C DMA_CTRL   (RW): [0]=START(W1P), [1]=SRC_INC, [2]=DST_INC,
//                          [3]=IRQ_EN, [4]=BURST4_EN
//   +0x10 DMA_STATUS (RO/W1C): [0]=BUSY(RO), [1]=DONE_IF(W1C), [15:4]=WORDS_DONE(RO)
// =============================================================================
module ahb_dma_ctrl (
    input  wire        HCLK,
    input  wire        HRESETn,
    input  wire        clk_en_dma,

    // APB3 Configuration Slave Interface
    input  wire        PSEL,
    input  wire        PENABLE,
    input  wire        PWRITE,
    input  wire [31:0] PADDR,
    input  wire [31:0] PWDATA,
    output reg  [31:0] PRDATA,
    output wire        PREADY,

    // AHB-Lite Master 1 Interface
    output wire        HBUSREQ_M1,
    input  wire        HGRANT_M1,
    output reg  [31:0] HADDR_M1,
    output reg  [1:0]  HTRANS_M1,
    output reg         HWRITE_M1,
    output reg  [2:0]  HSIZE_M1,
    output reg  [2:0]  HBURST_M1,
    output reg  [3:0]  HPROT_M1,
    output reg         HMASTLOCK_M1,
    output reg  [31:0] HWDATA_M1,
    input  wire [31:0] HRDATA_SYS,
    input  wire        HREADY_SYS,
    input  wire        HRESP_SYS,

    // Interrupt Output
    output wire        dma_irq
);

    localparam [1:0] HTRANS_IDLE   = 2'b00;
    localparam [1:0] HTRANS_NONSEQ = 2'b10;
    localparam [1:0] HTRANS_SEQ    = 2'b11;

    localparam [2:0] HBURST_SINGLE = 3'b000;
    localparam [2:0] HBURST_INCR4  = 3'b011;

    localparam [2:0] ST_IDLE         = 3'd0;
    localparam [2:0] ST_RD_ADDR      = 3'd1;
    localparam [2:0] ST_RD_LAST_DATA = 3'd2;
    localparam [2:0] ST_WR_ADDR      = 3'd3;
    localparam [2:0] ST_WR_LAST_DATA = 3'd4;

    // -------------------------------------------------------------------------
    // APB3 Configuration Registers (Always accessible regardless of clk_en_dma)
    // -------------------------------------------------------------------------
    reg [31:0] dma_src_reg;
    reg [31:0] dma_dst_reg;
    reg [12:0] dma_len_reg;
    reg        src_inc_reg;
    reg        dst_inc_reg;
    reg        irq_en_reg;
    reg        burst4_en_reg;
    reg        start_pending;
    reg        done_if;

    wire apb_write = PSEL && PENABLE && PWRITE;
    wire apb_read  = PSEL && !PWRITE;

    // -------------------------------------------------------------------------
    // DMA Transfer FSM & 4-Word Burst Buffer
    // -------------------------------------------------------------------------
    reg [2:0]  state;
    reg        busy;
    reg [31:0] cur_src;
    reg [31:0] cur_dst;
    reg [12:0] rem_words;
    reg [12:0] words_done;
    reg [2:0]  buf_target;
    reg [2:0]  addr_idx;
    reg [2:0]  data_idx;
    reg        data_pending;
    reg        rd_is_burst4;
    reg        wr_is_burst4;
    reg [31:0] buf_mem [0:3];

    // Next-chunk burst eligibility (with 1 KB boundary guard for INCR4)
    wire next_rd_burst4 = burst4_en_reg && src_inc_reg && (rem_words >= 13'd4) &&
                          (cur_src[9:2] <= 8'hFC);
    wire start_rd_burst4 = burst4_en_reg && src_inc_reg && (dma_len_reg >= 13'd4) &&
                           (dma_src_reg[9:2] <= 8'hFC);
    wire next_wr_burst4 = burst4_en_reg && dst_inc_reg && (buf_target == 3'd4) &&
                          (cur_dst[9:2] <= 8'hFC);

    always @(posedge HCLK or negedge HRESETn) begin
        if (!HRESETn) begin
            dma_src_reg   <= 32'h0000_0000;
            dma_dst_reg   <= 32'h0000_0000;
            dma_len_reg   <= 13'd0;
            src_inc_reg   <= 1'b1;
            dst_inc_reg   <= 1'b1;
            irq_en_reg    <= 1'b0;
            burst4_en_reg <= 1'b0;
            start_pending <= 1'b0;
            done_if       <= 1'b0;

            state         <= ST_IDLE;
            busy          <= 1'b0;
            cur_src       <= 32'h0000_0000;
            cur_dst       <= 32'h0000_0000;
            rem_words     <= 13'd0;
            words_done    <= 13'd0;
            buf_target    <= 3'd0;
            addr_idx      <= 3'd0;
            data_idx      <= 3'd0;
            data_pending  <= 1'b0;
            rd_is_burst4  <= 1'b0;
            wr_is_burst4  <= 1'b0;
            buf_mem[0]    <= 32'h0000_0000;
            buf_mem[1]    <= 32'h0000_0000;
            buf_mem[2]    <= 32'h0000_0000;
            buf_mem[3]    <= 32'h0000_0000;
        end else begin
            // APB writes (always active)
            if (apb_write) begin
                case (PADDR[7:0])
                    8'h00: dma_src_reg <= {PWDATA[31:2], 2'b00};
                    8'h04: dma_dst_reg <= {PWDATA[31:2], 2'b00};
                    8'h08: dma_len_reg <= PWDATA[12:0];
                    8'h0C: begin
                        src_inc_reg   <= PWDATA[1];
                        dst_inc_reg   <= PWDATA[2];
                        irq_en_reg    <= PWDATA[3];
                        burst4_en_reg <= PWDATA[4];
                        if (PWDATA[0] && !busy) begin
                            start_pending <= 1'b1;
                        end
                    end
                    8'h10: begin
                        if (PWDATA[1]) done_if <= 1'b0;
                    end
                    default: ;
                endcase
            end

            // DMA Transfer Engine
            case (state)
                ST_IDLE: begin
                    busy         <= 1'b0;
                    data_pending <= 1'b0;
                    if (clk_en_dma && start_pending) begin
                        start_pending <= 1'b0;
                        if (dma_len_reg != 13'd0) begin
                            busy         <= 1'b1;
                            cur_src      <= dma_src_reg;
                            cur_dst      <= dma_dst_reg;
                            rem_words    <= dma_len_reg;
                            words_done   <= 13'd0;
                            addr_idx     <= 3'd0;
                            data_idx     <= 3'd0;
                            data_pending <= 1'b0;
                            rd_is_burst4 <= start_rd_burst4;
                            buf_target   <= start_rd_burst4 ? 3'd4 : 3'd1;
                            state        <= ST_RD_ADDR;
                        end
                    end
                end

                ST_RD_ADDR: begin
                    if (HREADY_SYS) begin
                        if (data_pending) begin
                            buf_mem[data_idx[1:0]] <= HRDATA_SYS;
                            data_idx               <= data_idx + 3'd1;
                        end

                        if (HGRANT_M1) begin
                            data_pending <= 1'b1;
                            if (src_inc_reg) begin
                                cur_src <= cur_src + 32'd4;
                            end
                            if (addr_idx + 3'd1 == buf_target) begin
                                addr_idx <= 3'd0;
                                state    <= ST_RD_LAST_DATA;
                            end else begin
                                addr_idx <= addr_idx + 3'd1;
                            end
                        end else begin
                            data_pending <= 1'b0;
                        end
                    end
                end

                ST_RD_LAST_DATA: begin
                    if (HREADY_SYS) begin
                        buf_mem[data_idx[1:0]] <= HRDATA_SYS;
                        data_pending           <= 1'b0;
                        addr_idx               <= 3'd0;
                        data_idx               <= 3'd0;
                        wr_is_burst4           <= next_wr_burst4;
                        state                  <= ST_WR_ADDR;
                    end
                end

                ST_WR_ADDR: begin
                    if (HREADY_SYS) begin
                        if (data_pending) begin
                            data_idx   <= data_idx + 3'd1;
                            words_done <= words_done + 13'd1;
                            rem_words  <= rem_words - 13'd1;
                        end

                        if (HGRANT_M1) begin
                            data_pending <= 1'b1;
                            if (dst_inc_reg) begin
                                cur_dst <= cur_dst + 32'd4;
                            end
                            if (addr_idx + 3'd1 == buf_target) begin
                                addr_idx <= 3'd0;
                                state    <= ST_WR_LAST_DATA;
                            end else begin
                                addr_idx <= addr_idx + 3'd1;
                            end
                        end else begin
                            data_pending <= 1'b0;
                        end
                    end
                end

                ST_WR_LAST_DATA: begin
                    if (HREADY_SYS) begin
                        data_pending <= 1'b0;
                        words_done   <= words_done + 13'd1;
                        rem_words    <= rem_words - 13'd1;
                        addr_idx     <= 3'd0;
                        data_idx     <= 3'd0;

                        if (rem_words <= 13'd1) begin
                            busy    <= 1'b0;
                            done_if <= 1'b1;
                            state   <= ST_IDLE;
                        end else begin
                            rd_is_burst4 <= burst4_en_reg && src_inc_reg &&
                                            ((rem_words - 13'd1) >= 13'd4) &&
                                            (cur_src[9:2] <= 8'hFC);
                            buf_target   <= (burst4_en_reg && src_inc_reg &&
                                            ((rem_words - 13'd1) >= 13'd4) &&
                                            (cur_src[9:2] <= 8'hFC)) ? 3'd4 : 3'd1;
                            state        <= ST_RD_ADDR;
                        end
                    end
                end

                default: state <= ST_IDLE;
            endcase
        end
    end

    // Suppress unused next_rd_burst4 lint warning without altering behavior
    wire _unused_ok = &{1'b0, next_rd_burst4, HRESP_SYS};

    // -------------------------------------------------------------------------
    // AHB-Lite Master 1 Combinational Outputs
    // -------------------------------------------------------------------------
    always @(*) begin
        HADDR_M1     = 32'h0000_0000;
        HTRANS_M1    = HTRANS_IDLE;
        HWRITE_M1    = 1'b0;
        HSIZE_M1     = 3'b010;
        HBURST_M1    = HBURST_SINGLE;
        HPROT_M1     = 4'b0011;
        HMASTLOCK_M1 = 1'b0;
        HWDATA_M1    = buf_mem[data_idx[1:0]];

        if (!HRESETn) begin
            HTRANS_M1 = HTRANS_IDLE;
        end else begin
            case (state)
                ST_RD_ADDR: begin
                    if (HGRANT_M1) begin
                        HADDR_M1     = cur_src;
                        HTRANS_M1    = (addr_idx == 3'd0) ? HTRANS_NONSEQ : HTRANS_SEQ;
                        HWRITE_M1    = 1'b0;
                        HSIZE_M1     = 3'b010;
                        HBURST_M1    = rd_is_burst4 ? HBURST_INCR4 : HBURST_SINGLE;
                        HMASTLOCK_M1 = rd_is_burst4 && (addr_idx < 3'd3);
                    end
                end

                ST_RD_LAST_DATA: begin
                    HTRANS_M1    = HTRANS_IDLE;
                    HMASTLOCK_M1 = 1'b0;
                end

                ST_WR_ADDR: begin
                    if (HGRANT_M1) begin
                        HADDR_M1     = cur_dst;
                        HTRANS_M1    = (addr_idx == 3'd0) ? HTRANS_NONSEQ : HTRANS_SEQ;
                        HWRITE_M1    = 1'b1;
                        HSIZE_M1     = 3'b010;
                        HBURST_M1    = wr_is_burst4 ? HBURST_INCR4 : HBURST_SINGLE;
                        HMASTLOCK_M1 = wr_is_burst4 && (addr_idx < 3'd3);
                    end
                    HWDATA_M1 = buf_mem[data_idx[1:0]];
                end

                ST_WR_LAST_DATA: begin
                    HTRANS_M1    = HTRANS_IDLE;
                    HMASTLOCK_M1 = 1'b0;
                    HWDATA_M1    = buf_mem[data_idx[1:0]];
                end

                default: ;
            endcase
        end
    end

    assign HBUSREQ_M1 = (state != ST_IDLE);

    // -------------------------------------------------------------------------
    // APB3 Read Multiplexer
    // -------------------------------------------------------------------------
    always @(*) begin
        PRDATA = 32'h0000_0000;
        if (apb_read) begin
            case (PADDR[7:0])
                8'h00:   PRDATA = dma_src_reg;
                8'h04:   PRDATA = dma_dst_reg;
                8'h08:   PRDATA = {19'd0, dma_len_reg};
                8'h0C:   PRDATA = {27'd0, burst4_en_reg, irq_en_reg, dst_inc_reg, src_inc_reg, 1'b0};
                8'h10:   PRDATA = {16'd0, words_done[11:0], 2'b00, done_if, busy};
                default: PRDATA = 32'h0000_0000;
            endcase
        end
    end

    assign PREADY  = 1'b1;
    assign dma_irq = done_if && irq_en_reg;

endmodule
