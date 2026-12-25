`timescale 1ns / 1ps

// =============================================================================
// Nora32 v2.0 - 9-Tap Parallel DSP MAC / 3x3 Convolution Accelerator
// AHB-Lite Slave Base: 0x1000_0000 (HSEL_ACCEL, 0-wait HREADYOUT = 1'b1)
// Register Map (addr[7:0]):
//   +0x00 ACCEL_CTRL      (RW): [0]=START(W1P), [1]=CLEAR_ACC(W1P),
//                               [2]=AUTO_START_ON_X8, [3]=IRQ_EN, [4]=SIGNED_MODE,
//                               [5]=ACC_EN
//   +0x04 ACCEL_STATUS (RO/W1C): [0]=BUSY, [1]=DONE_IF(W1C)
//   +0x08 ACCEL_RESULT    (RO): 32-bit MAC / accumulated output
//   +0x0C ACCEL_BATCH_CNT (RW): 0=IRQ every compute; >0=decrement & IRQ at 0
//   +0x10..+0x30 K0..K8   (RW): 9 x 16-bit kernel weights
//   +0x40..+0x60 X0..X8   (RW): 9 x 16-bit input window taps
//   +0x70 ACCEL_STREAM_X  (WO): Shift window (X0..X7 <= X1..X8; X8 <= HWDATA[15:0])
// Pipeline: Stage 1 = 9 parallel DSP multipliers; Stage 2 = 3-level adder tree
// =============================================================================
module ahb_mac_accel (
    input  wire        HCLK,
    input  wire        HRESETn,
    input  wire        clk_en_accel,

    // AHB-Lite Slave Interface
    input  wire        HSEL,
    input  wire [31:0] HADDR,
    input  wire [1:0]  HTRANS,
    input  wire [2:0]  HSIZE,
    input  wire        HWRITE,
    input  wire        HREADY,
    input  wire [31:0] HWDATA,
    output reg  [31:0] HRDATA,
    output wire        HREADYOUT,
    output wire        HRESP,

    // Interrupt Output
    output wire        accel_irq
);

    // -------------------------------------------------------------------------
    // AHB-Lite Address-Phase Tracking (0-Wait Slave)
    // -------------------------------------------------------------------------
    wire ahb_valid_req = HSEL && HREADY && HTRANS[1];

    reg        ahb_wr_pending;
    reg [7:0]  ahb_wr_addr;
    reg [7:0]  ahb_rd_addr;

    always @(posedge HCLK or negedge HRESETn) begin
        if (!HRESETn) begin
            ahb_wr_pending <= 1'b0;
            ahb_wr_addr    <= 8'h00;
            ahb_rd_addr    <= 8'h00;
        end else if (ahb_valid_req) begin
            ahb_wr_pending <= HWRITE;
            if (HWRITE)
                ahb_wr_addr <= HADDR[7:0];
            else
                ahb_rd_addr <= HADDR[7:0];
        end else if (HREADY) begin
            ahb_wr_pending <= 1'b0;
        end
    end

    wire wr_fire = ahb_wr_pending && HREADY && clk_en_accel;

    // -------------------------------------------------------------------------
    // Control, Weight & Input Window Registers
    // -------------------------------------------------------------------------
    reg        auto_start_on_x8;
    reg        irq_en_reg;
    reg        signed_mode_reg;
    reg        acc_en_reg;
    reg        done_if;
    reg [15:0] batch_cnt_reg;

    reg [15:0] k_reg [0:8];
    reg [15:0] x_reg [0:8];

    // Next-cycle control & X window values so a single write to ACCEL_CTRL / X8 / STREAM_X
    // takes effect immediately on the launched pipeline operation (zero extra cycles).
    reg [15:0] x_next [0:8];
    reg        signed_mode_next;
    reg        acc_en_next;
    reg        stage0_fire;
    reg        clear_acc_pulse;
    integer    i;

    always @(*) begin
        for (i = 0; i < 9; i = i + 1) begin
            x_next[i] = x_reg[i];
        end
        signed_mode_next = signed_mode_reg;
        acc_en_next      = acc_en_reg;
        stage0_fire      = 1'b0;
        clear_acc_pulse  = 1'b0;

        if (wr_fire) begin
            case (ahb_wr_addr)
                8'h00: begin
                    stage0_fire      = HWDATA[0];
                    clear_acc_pulse  = HWDATA[1];
                    signed_mode_next = HWDATA[4];
                    acc_en_next      = HWDATA[5];
                end
                8'h40: x_next[0] = HWDATA[15:0];
                8'h44: x_next[1] = HWDATA[15:0];
                8'h48: x_next[2] = HWDATA[15:0];
                8'h4C: x_next[3] = HWDATA[15:0];
                8'h50: x_next[4] = HWDATA[15:0];
                8'h54: x_next[5] = HWDATA[15:0];
                8'h58: x_next[6] = HWDATA[15:0];
                8'h5C: x_next[7] = HWDATA[15:0];
                8'h60: begin
                    x_next[8]   = HWDATA[15:0];
                    stage0_fire = auto_start_on_x8;
                end
                8'h70: begin
                    for (i = 0; i < 8; i = i + 1) begin
                        x_next[i] = x_reg[i + 1];
                    end
                    x_next[8]   = HWDATA[15:0];
                    stage0_fire = auto_start_on_x8;
                end
                default: ;
            endcase
        end
    end

    // -------------------------------------------------------------------------
    // Pipeline Stage 1: 9 Parallel 16x16 -> 34-bit Signed/Unsigned DSP Multipliers
    // -------------------------------------------------------------------------
    wire signed [16:0] k_ext [0:8];
    wire signed [16:0] x_ext [0:8];

    genvar g;
    generate
        for (g = 0; g < 9; g = g + 1) begin : gen_ext
            assign k_ext[g] = {signed_mode_next ? k_reg[g][15] : 1'b0, k_reg[g]};
            assign x_ext[g] = {signed_mode_next ? x_next[g][15] : 1'b0, x_next[g]};
        end
    endgenerate

    (* multstyle = "dsp" *) reg signed [33:0] prod [0:8];
    reg        pipe_v1;
    reg        pipe_acc_en1;

    // -------------------------------------------------------------------------
    // Pipeline Stage 2: Balanced 3-Level Adder Tree
    // -------------------------------------------------------------------------
    // Level 1: 4 pairs + 1 pass-through
    wire signed [34:0] sum_l1_0 = $signed({prod[0][33], prod[0]}) + $signed({prod[1][33], prod[1]});
    wire signed [34:0] sum_l1_1 = $signed({prod[2][33], prod[2]}) + $signed({prod[3][33], prod[3]});
    wire signed [34:0] sum_l1_2 = $signed({prod[4][33], prod[4]}) + $signed({prod[5][33], prod[5]});
    wire signed [34:0] sum_l1_3 = $signed({prod[6][33], prod[6]}) + $signed({prod[7][33], prod[7]});
    wire signed [34:0] sum_l1_4 = $signed({prod[8][33], prod[8]});

    // Level 2: 2 sums + 1 pass-through
    wire signed [35:0] sum_l2_0 = $signed({sum_l1_0[34], sum_l1_0}) + $signed({sum_l1_1[34], sum_l1_1});
    wire signed [35:0] sum_l2_1 = $signed({sum_l1_2[34], sum_l1_2}) + $signed({sum_l1_3[34], sum_l1_3});
    wire signed [35:0] sum_l2_2 = $signed({sum_l1_4[34], sum_l1_4});

    // Level 3: Total balanced sum
    wire signed [37:0] sum_total = $signed({{2{sum_l2_0[35]}}, sum_l2_0}) +
                                   $signed({{2{sum_l2_1[35]}}, sum_l2_1}) +
                                   $signed({{2{sum_l2_2[35]}}, sum_l2_2});

    reg [31:0] result_reg;

    // -------------------------------------------------------------------------
    // Sequential State Update (Strictly gated by clk_en_accel)
    // -------------------------------------------------------------------------
    integer j;
    always @(posedge HCLK or negedge HRESETn) begin
        if (!HRESETn) begin
            auto_start_on_x8 <= 1'b0;
            irq_en_reg       <= 1'b0;
            signed_mode_reg  <= 1'b1;
            acc_en_reg       <= 1'b0;
            done_if          <= 1'b0;
            batch_cnt_reg    <= 16'd0;
            pipe_v1          <= 1'b0;
            pipe_acc_en1     <= 1'b0;
            result_reg       <= 32'h0000_0000;
            for (j = 0; j < 9; j = j + 1) begin
                k_reg[j] <= 16'd0;
                x_reg[j] <= 16'd0;
                prod[j]  <= 34'sd0;
            end
        end else if (clk_en_accel) begin
            // Register writes
            if (wr_fire) begin
                case (ahb_wr_addr)
                    8'h00: begin
                        auto_start_on_x8 <= HWDATA[2];
                        irq_en_reg       <= HWDATA[3];
                        signed_mode_reg  <= HWDATA[4];
                        acc_en_reg       <= HWDATA[5];
                    end
                    8'h04: begin
                        if (HWDATA[1]) done_if <= 1'b0;
                    end
                    8'h0C: batch_cnt_reg <= HWDATA[15:0];

                    // Kernel weights K0..K8
                    8'h10: k_reg[0] <= HWDATA[15:0];
                    8'h14: k_reg[1] <= HWDATA[15:0];
                    8'h18: k_reg[2] <= HWDATA[15:0];
                    8'h1C: k_reg[3] <= HWDATA[15:0];
                    8'h20: k_reg[4] <= HWDATA[15:0];
                    8'h24: k_reg[5] <= HWDATA[15:0];
                    8'h28: k_reg[6] <= HWDATA[15:0];
                    8'h2C: k_reg[7] <= HWDATA[15:0];
                    8'h30: k_reg[8] <= HWDATA[15:0];

                    // Input taps X0..X8 & STREAM_X
                    8'h40: x_reg[0] <= HWDATA[15:0];
                    8'h44: x_reg[1] <= HWDATA[15:0];
                    8'h48: x_reg[2] <= HWDATA[15:0];
                    8'h4C: x_reg[3] <= HWDATA[15:0];
                    8'h50: x_reg[4] <= HWDATA[15:0];
                    8'h54: x_reg[5] <= HWDATA[15:0];
                    8'h58: x_reg[6] <= HWDATA[15:0];
                    8'h5C: x_reg[7] <= HWDATA[15:0];
                    8'h60: x_reg[8] <= HWDATA[15:0];
                    8'h70: begin
                        for (j = 0; j < 8; j = j + 1) begin
                            x_reg[j] <= x_reg[j + 1];
                        end
                        x_reg[8] <= HWDATA[15:0];
                    end
                    default: ;
                endcase
            end

            // Pipeline Stage 1: Parallel 9-tap DSP multiply
            pipe_v1      <= stage0_fire;
            pipe_acc_en1 <= acc_en_next;
            if (stage0_fire) begin
                for (j = 0; j < 9; j = j + 1) begin
                    prod[j] <= k_ext[j] * x_ext[j];
                end
            end

            // Pipeline Stage 2: Adder tree sum + optional accumulate + batch IRQ
            if (clear_acc_pulse) begin
                result_reg <= 32'h0000_0000;
            end else if (pipe_v1) begin
                if (pipe_acc_en1)
                    result_reg <= result_reg + sum_total[31:0];
                else
                    result_reg <= sum_total[31:0];

                if (batch_cnt_reg == 16'd0) begin
                    done_if <= 1'b1;
                end else if (batch_cnt_reg == 16'd1) begin
                    batch_cnt_reg <= 16'd0;
                    done_if       <= 1'b1;
                end else begin
                    batch_cnt_reg <= batch_cnt_reg - 16'd1;
                end
            end
        end
    end

    // -------------------------------------------------------------------------
    // AHB-Lite Read Multiplexer
    // -------------------------------------------------------------------------
    wire busy_flag = stage0_fire || pipe_v1;

    always @(*) begin
        HRDATA = 32'h0000_0000;
        case (ahb_rd_addr)
            8'h00:   HRDATA = {26'd0, acc_en_reg, signed_mode_reg, irq_en_reg, auto_start_on_x8, 2'b00};
            8'h04:   HRDATA = {30'd0, done_if, busy_flag};
            8'h08:   HRDATA = result_reg;
            8'h0C:   HRDATA = {16'd0, batch_cnt_reg};
            8'h10:   HRDATA = {16'd0, k_reg[0]};
            8'h14:   HRDATA = {16'd0, k_reg[1]};
            8'h18:   HRDATA = {16'd0, k_reg[2]};
            8'h1C:   HRDATA = {16'd0, k_reg[3]};
            8'h20:   HRDATA = {16'd0, k_reg[4]};
            8'h24:   HRDATA = {16'd0, k_reg[5]};
            8'h28:   HRDATA = {16'd0, k_reg[6]};
            8'h2C:   HRDATA = {16'd0, k_reg[7]};
            8'h30:   HRDATA = {16'd0, k_reg[8]};
            8'h40:   HRDATA = {16'd0, x_reg[0]};
            8'h44:   HRDATA = {16'd0, x_reg[1]};
            8'h48:   HRDATA = {16'd0, x_reg[2]};
            8'h4C:   HRDATA = {16'd0, x_reg[3]};
            8'h50:   HRDATA = {16'd0, x_reg[4]};
            8'h54:   HRDATA = {16'd0, x_reg[5]};
            8'h58:   HRDATA = {16'd0, x_reg[6]};
            8'h5C:   HRDATA = {16'd0, x_reg[7]};
            8'h60:   HRDATA = {16'd0, x_reg[8]};
            default: HRDATA = 32'h0000_0000;
        endcase
    end

    wire _unused_ok = &{1'b0, HSIZE};

    assign HREADYOUT = 1'b1;
    assign HRESP     = 1'b0;
    assign accel_irq = done_if && irq_en_reg;

endmodule
