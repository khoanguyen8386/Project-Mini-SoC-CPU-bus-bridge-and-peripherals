`timescale 1ns / 1ps

// =============================================================================
// Nora32 v2.0 - Multi-Source Interrupt Controller & 64-Bit Cycle Counter
// APB3 Base Address: 0x4000_5000 (PSEL_INTC, 0-wait PREADY = 1'b1)
// Register Map:
//   +0x00 IRQ_PENDING  (RO): [0]=timer, [1]=dma, [2]=accel, [3]=uart_rx
//   +0x04 IRQ_MASK     (RW): Reset 4'b0001 (timer_irq enabled by default)
//   +0x08 CYCLE_CNT_LO (RO): Lower 32b (read atomically snapshots upper 32b)
//   +0x0C CYCLE_CNT_HI (RO): Shadow upper 32b (tear-free 64-bit reads)
//   +0x10 PERF_CTRL    (RW): [0]=CNT_EN (reset 1), [1]=CNT_CLR (self-clearing)
// =============================================================================
module apb_intc (
    input  wire        PCLK,
    input  wire        PRESETn,

    // APB3 Slave Interface
    input  wire        PSEL,
    input  wire        PENABLE,
    input  wire        PWRITE,
    input  wire [31:0] PADDR,
    input  wire [31:0] PWDATA,
    output reg  [31:0] PRDATA,
    output wire        PREADY,

    // Interrupt Sources
    input  wire        timer_irq,
    input  wire        dma_irq,
    input  wire        accel_irq,
    input  wire        uart_rx_irq,

    // Aggregated Interrupt Output to CPU
    output wire        soc_irq
);

    wire [3:0] irq_pending     = {uart_rx_irq, accel_irq, dma_irq, timer_irq};
    wire       apb_write       = PSEL && PENABLE && PWRITE;
    wire       apb_read        = PSEL && !PWRITE;
    wire       apb_read_access = PSEL && PENABLE && !PWRITE;

    reg [3:0]  irq_mask_reg;
    reg        cnt_en_reg;
    reg [63:0] cycle_cnt;
    reg [31:0] cycle_hi_shadow;

    wire       perf_clr_pulse = apb_write && (PADDR[7:0] == 8'h10) && PWDATA[1];

    always @(posedge PCLK or negedge PRESETn) begin
        if (!PRESETn) begin
            irq_mask_reg    <= 4'b0001;
            cnt_en_reg      <= 1'b1;
            cycle_cnt       <= 64'd0;
            cycle_hi_shadow <= 32'd0;
        end else begin
            // 64-bit hardware performance cycle counter
            if (perf_clr_pulse) begin
                cycle_cnt       <= 64'd0;
                cycle_hi_shadow <= 32'd0;
            end else if (cnt_en_reg) begin
                cycle_cnt <= cycle_cnt + 64'd1;
            end

            // Atomic snapshot of upper 32 bits when CYCLE_CNT_LO is read
            if (apb_read_access && (PADDR[7:0] == 8'h08) && !perf_clr_pulse) begin
                cycle_hi_shadow <= cycle_cnt[63:32];
            end

            // APB register writes
            if (apb_write) begin
                case (PADDR[7:0])
                    8'h04:   irq_mask_reg <= PWDATA[3:0];
                    8'h10:   cnt_en_reg   <= PWDATA[0];
                    default: ;
                endcase
            end
        end
    end

    always @(*) begin
        PRDATA = 32'h0000_0000;
        if (apb_read) begin
            case (PADDR[7:0])
                8'h00:   PRDATA = {28'd0, irq_pending};
                8'h04:   PRDATA = {28'd0, irq_mask_reg};
                8'h08:   PRDATA = cycle_cnt[31:0];
                8'h0C:   PRDATA = cycle_hi_shadow;
                8'h10:   PRDATA = {31'd0, cnt_en_reg};
                default: PRDATA = 32'h0000_0000;
            endcase
        end
    end

    assign PREADY  = 1'b1;
    assign soc_irq = |(irq_pending & irq_mask_reg);

endmodule
