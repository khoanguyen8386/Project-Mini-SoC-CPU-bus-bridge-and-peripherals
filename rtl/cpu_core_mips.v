`timescale 1ns / 1ps

// =============================================================================
// Nora32 v2.0 - 5-Stage Pipelined MIPS32 CPU Core (IF -> ID -> EX -> MEM -> WB)
// Features:
//   - Zero-wait synchronous M9K Instruction Fetch (imem_addr / imem_en)
//   - 32x32 Register File with Write-First WB->ID bypass ($0 hardwired to 0)
//   - 2-level EX forwarding (EX/MEM -> EX, MEM/WB -> EX) for rs and rt
//   - Load-Use hazard detection with 1-cycle bubble stall
//   - EX-stage branch/jump resolution (2-cycle flush penalty, no delay slot)
//   - Global bus stall freeze (cpu_stall)
//   - Precise MEM-stage interrupt handling (soc_irq -> 0x0000_0010, ERET)
// =============================================================================
module cpu_core_mips (
    input  wire        clk,
    input  wire        rst_n,

    // Port A: Synchronous M9K Instruction Memory Interface
    output wire [31:0] imem_addr,
    output wire        imem_en,
    input  wire [31:0] imem_rdata,

    // Data Memory / AHB-Lite Wrapper Interface
    output wire        mem_req,
    output wire        mem_we,
    output wire [2:0]  mem_size,
    output wire [31:0] mem_addr,
    output wire [31:0] mem_wdata,
    input  wire [31:0] mem_rdata,
    input  wire        cpu_stall,

    // Aggregated Interrupt Input (from apb_intc)
    input  wire        soc_irq,

    // Debug Outputs
    output wire [31:0] dbg_pc,
    output wire [31:0] dbg_epc,
    output wire        dbg_in_isr
);

    // -------------------------------------------------------------------------
    // MIPS32 Opcode & Function Encodings
    // -------------------------------------------------------------------------
    localparam [5:0] OP_RTYPE = 6'b000000;
    localparam [5:0] OP_J     = 6'b000010;
    localparam [5:0] OP_JAL   = 6'b000011;
    localparam [5:0] OP_BEQ   = 6'b000100;
    localparam [5:0] OP_BNE   = 6'b000101;
    localparam [5:0] OP_ADDI  = 6'b001000;
    localparam [5:0] OP_ADDIU = 6'b001001;
    localparam [5:0] OP_SLTI  = 6'b001010;
    localparam [5:0] OP_SLTIU = 6'b001011;
    localparam [5:0] OP_ANDI  = 6'b001100;
    localparam [5:0] OP_ORI   = 6'b001101;
    localparam [5:0] OP_XORI  = 6'b001110;
    localparam [5:0] OP_LUI   = 6'b001111;
    localparam [5:0] OP_COP0  = 6'b010000;
    localparam [5:0] OP_LB    = 6'b100000;
    localparam [5:0] OP_LH    = 6'b100001;
    localparam [5:0] OP_LW    = 6'b100011;
    localparam [5:0] OP_LBU   = 6'b100100;
    localparam [5:0] OP_LHU   = 6'b100101;
    localparam [5:0] OP_SB    = 6'b101000;
    localparam [5:0] OP_SH    = 6'b101001;
    localparam [5:0] OP_SW    = 6'b101011;

    localparam [5:0] FN_SLL   = 6'b000000;
    localparam [5:0] FN_SRL   = 6'b000010;
    localparam [5:0] FN_SRA   = 6'b000011;
    localparam [5:0] FN_JR    = 6'b001000;
    localparam [5:0] FN_ERET  = 6'b011000;
    localparam [5:0] FN_ADD   = 6'b100000;
    localparam [5:0] FN_ADDU  = 6'b100001;
    localparam [5:0] FN_SUB   = 6'b100010;
    localparam [5:0] FN_SUBU  = 6'b100011;
    localparam [5:0] FN_AND   = 6'b100100;
    localparam [5:0] FN_OR    = 6'b100101;
    localparam [5:0] FN_XOR   = 6'b100110;
    localparam [5:0] FN_NOR   = 6'b100111;
    localparam [5:0] FN_SLT   = 6'b101010;
    localparam [5:0] FN_SLTU  = 6'b101011;

    // Load formatting encodings
    localparam [2:0] LD_LW    = 3'd0;
    localparam [2:0] LD_LB    = 3'd1;
    localparam [2:0] LD_LBU   = 3'd2;
    localparam [2:0] LD_LH    = 3'd3;
    localparam [2:0] LD_LHU   = 3'd4;

    localparam [31:0] IRQ_VECTOR = 32'h0000_0010;

    // -------------------------------------------------------------------------
    // Pipeline Control Wires (Forward Declared)
    // -------------------------------------------------------------------------
    wire        stall_load_use;
    wire        ex_redirect;
    wire [31:0] ex_redirect_target;
    wire        mem_take_irq;
    wire        mem_do_eret;
    wire        mem_redirect;

    // -------------------------------------------------------------------------
    // IF Stage Registers & M9K Fetch Interface
    // -------------------------------------------------------------------------
    reg [31:0] pc_reg;
    reg [31:0] if_id_pc;
    reg [31:0] if_id_pc_plus4;
    reg        id_bubble;

    assign imem_addr = pc_reg;
    assign imem_en   = ~(cpu_stall || (stall_load_use && !ex_redirect && !mem_redirect));

    // -------------------------------------------------------------------------
    // ID Stage Decode & Register File (Write-First WB->ID Bypass)
    // -------------------------------------------------------------------------
    wire [31:0] id_instr = id_bubble ? 32'h0000_0000 : imem_rdata;
    wire        id_valid = ~id_bubble;

    wire [5:0]  id_opcode = id_instr[31:26];
    wire [4:0]  id_rs     = id_instr[25:21];
    wire [4:0]  id_rt     = id_instr[20:16];
    wire [4:0]  id_rd     = id_instr[15:11];
    wire [4:0]  id_shamt  = id_instr[10:6];
    wire [5:0]  id_funct  = id_instr[5:0];
    wire [15:0] id_imm16  = id_instr[15:0];
    wire [25:0] id_jaddr  = id_instr[25:0];

    wire [31:0] id_sign_imm  = {{16{id_imm16[15]}}, id_imm16};
    wire [31:0] id_zero_imm  = {16'h0000, id_imm16};
    wire [31:0] id_upper_imm = {id_imm16, 16'h0000};

    reg        id_reg_write;
    reg [4:0]  id_waddr;
    reg        id_mem_req;
    reg        id_mem_we;
    reg [2:0]  id_mem_size;
    reg        id_mem_to_reg;
    reg [2:0]  id_load_op;
    reg        id_is_beq;
    reg        id_is_bne;
    reg        id_is_j;
    reg        id_is_jal;
    reg        id_is_jr;
    reg        id_is_eret;
    reg        id_uses_rt;

    always @(*) begin
        id_reg_write  = 1'b0;
        id_waddr      = id_rd;
        id_mem_req    = 1'b0;
        id_mem_we     = 1'b0;
        id_mem_size   = 3'b010;
        id_mem_to_reg = 1'b0;
        id_load_op    = LD_LW;
        id_is_beq     = 1'b0;
        id_is_bne     = 1'b0;
        id_is_j       = 1'b0;
        id_is_jal     = 1'b0;
        id_is_jr      = 1'b0;
        id_is_eret    = 1'b0;
        id_uses_rt    = 1'b0;

        case (id_opcode)
            OP_RTYPE: begin
                if (id_funct == FN_JR) begin
                    id_is_jr = 1'b1;
                end else begin
                    id_reg_write = 1'b1;
                    id_waddr     = id_rd;
                    id_uses_rt   = 1'b1;
                end
            end
            OP_ADDI, OP_ADDIU, OP_SLTI, OP_SLTIU,
            OP_ANDI, OP_ORI, OP_XORI, OP_LUI: begin
                id_reg_write = 1'b1;
                id_waddr     = id_rt;
            end
            OP_LW: begin
                id_reg_write  = 1'b1;
                id_waddr      = id_rt;
                id_mem_req    = 1'b1;
                id_mem_size   = 3'b010;
                id_mem_to_reg = 1'b1;
                id_load_op    = LD_LW;
            end
            OP_LB: begin
                id_reg_write  = 1'b1;
                id_waddr      = id_rt;
                id_mem_req    = 1'b1;
                id_mem_size   = 3'b000;
                id_mem_to_reg = 1'b1;
                id_load_op    = LD_LB;
            end
            OP_LBU: begin
                id_reg_write  = 1'b1;
                id_waddr      = id_rt;
                id_mem_req    = 1'b1;
                id_mem_size   = 3'b000;
                id_mem_to_reg = 1'b1;
                id_load_op    = LD_LBU;
            end
            OP_LH: begin
                id_reg_write  = 1'b1;
                id_waddr      = id_rt;
                id_mem_req    = 1'b1;
                id_mem_size   = 3'b001;
                id_mem_to_reg = 1'b1;
                id_load_op    = LD_LH;
            end
            OP_LHU: begin
                id_reg_write  = 1'b1;
                id_waddr      = id_rt;
                id_mem_req    = 1'b1;
                id_mem_size   = 3'b001;
                id_mem_to_reg = 1'b1;
                id_load_op    = LD_LHU;
            end
            OP_SW: begin
                id_mem_req  = 1'b1;
                id_mem_we   = 1'b1;
                id_mem_size = 3'b010;
                id_uses_rt  = 1'b1;
            end
            OP_SH: begin
                id_mem_req  = 1'b1;
                id_mem_we   = 1'b1;
                id_mem_size = 3'b001;
                id_uses_rt  = 1'b1;
            end
            OP_SB: begin
                id_mem_req  = 1'b1;
                id_mem_we   = 1'b1;
                id_mem_size = 3'b000;
                id_uses_rt  = 1'b1;
            end
            OP_BEQ: begin
                id_is_beq  = 1'b1;
                id_uses_rt = 1'b1;
            end
            OP_BNE: begin
                id_is_bne  = 1'b1;
                id_uses_rt = 1'b1;
            end
            OP_J: begin
                id_is_j = 1'b1;
            end
            OP_JAL: begin
                id_is_jal    = 1'b1;
                id_reg_write = 1'b1;
                id_waddr     = 5'd31;
            end
            OP_COP0: begin
                if (id_funct == FN_ERET) begin
                    id_is_eret = 1'b1;
                end
            end
            default: ;
        endcase
    end

    // -------------------------------------------------------------------------
    // WB Stage Signals (Forward Declared for Write-First Register File)
    // -------------------------------------------------------------------------
    reg        mem_wb_valid;
    reg [31:0] mem_wb_alu_out;
    reg [31:0] mem_wb_mem_rdata;
    reg        mem_wb_reg_write;
    reg        mem_wb_mem_to_reg;
    reg [2:0]  mem_wb_load_op;
    reg [1:0]  mem_wb_byte_off;
    reg [4:0]  mem_wb_waddr;

    reg [31:0] wb_load_data;
    wire [31:0] wb_wdata = mem_wb_mem_to_reg ? wb_load_data : mem_wb_alu_out;
    wire        wb_we    = mem_wb_valid && mem_wb_reg_write && (mem_wb_waddr != 5'd0);

    // 32 x 32 General-Purpose Register File with Write-First WB->ID Bypass
    reg [31:0] regfile [0:31];
    integer    r_idx;

    wire [31:0] id_rdata1 = (id_rs == 5'd0)               ? 32'h0000_0000 :
                            (wb_we && (mem_wb_waddr == id_rs)) ? wb_wdata :
                                                            regfile[id_rs];
    wire [31:0] id_rdata2 = (id_rt == 5'd0)               ? 32'h0000_0000 :
                            (wb_we && (mem_wb_waddr == id_rt)) ? wb_wdata :
                                                            regfile[id_rt];

    // -------------------------------------------------------------------------
    // ID/EX Pipeline Register
    // -------------------------------------------------------------------------
    reg        id_ex_valid;
    reg [31:0] id_ex_pc_plus4;
    reg [5:0]  id_ex_opcode;
    reg [5:0]  id_ex_funct;
    reg [4:0]  id_ex_rs;
    reg [4:0]  id_ex_rt;
    reg [4:0]  id_ex_shamt;
    reg [25:0] id_ex_jaddr;
    reg [31:0] id_ex_rdata1;
    reg [31:0] id_ex_rdata2;
    reg [31:0] id_ex_sign_imm;
    reg [31:0] id_ex_zero_imm;
    reg [31:0] id_ex_upper_imm;
    reg        id_ex_reg_write;
    reg [4:0]  id_ex_waddr;
    reg        id_ex_mem_req;
    reg        id_ex_mem_we;
    reg [2:0]  id_ex_mem_size;
    reg        id_ex_mem_to_reg;
    reg [2:0]  id_ex_load_op;
    reg        id_ex_is_beq;
    reg        id_ex_is_bne;
    reg        id_ex_is_j;
    reg        id_ex_is_jal;
    reg        id_ex_is_jr;
    reg        id_ex_is_eret;

    // -------------------------------------------------------------------------
    // Hazard Detection Unit: 1-Cycle Load-Use Stall
    // -------------------------------------------------------------------------
    wire id_reads_ex_rt = (id_ex_rt != 5'd0) &&
                          ((id_ex_rt == id_rs) || (id_uses_rt && (id_ex_rt == id_rt)));
    assign stall_load_use = id_valid && id_ex_valid && id_ex_mem_to_reg && id_reads_ex_rt;

    // -------------------------------------------------------------------------
    // EX/MEM Pipeline Register (Forward Declared for Forwarding Unit)
    // -------------------------------------------------------------------------
    reg        ex_mem_valid;
    reg [31:0] ex_mem_alu_out;
    reg [31:0] ex_mem_wdata;
    reg [31:0] ex_mem_pc_next;
    reg        ex_mem_reg_write;
    reg [4:0]  ex_mem_waddr;
    reg        ex_mem_mem_req;
    reg        ex_mem_mem_we;
    reg [2:0]  ex_mem_mem_size;
    reg        ex_mem_mem_to_reg;
    reg [2:0]  ex_mem_load_op;
    reg        ex_mem_is_eret;

    // -------------------------------------------------------------------------
    // EX Stage: 2-Level Forwarding Unit (EX/MEM -> EX, MEM/WB -> EX)
    // -------------------------------------------------------------------------
    wire ex_mem_fwd_en = ex_mem_valid && ex_mem_reg_write &&
                         (ex_mem_waddr != 5'd0) && !ex_mem_mem_to_reg;

    reg [31:0] op_a;
    reg [31:0] op_b_reg;

    always @(*) begin
        // Operand A (rs)
        if (ex_mem_fwd_en && (ex_mem_waddr == id_ex_rs)) begin
            op_a = ex_mem_alu_out;
        end else if (wb_we && (mem_wb_waddr == id_ex_rs)) begin
            op_a = wb_wdata;
        end else begin
            op_a = id_ex_rdata1;
        end

        // Operand B (rt)
        if (ex_mem_fwd_en && (ex_mem_waddr == id_ex_rt)) begin
            op_b_reg = ex_mem_alu_out;
        end else if (wb_we && (mem_wb_waddr == id_ex_rt)) begin
            op_b_reg = wb_wdata;
        end else begin
            op_b_reg = id_ex_rdata2;
        end
    end

    // EX Stage ALU Computation
    reg [31:0] alu_b;
    reg [31:0] alu_out;

    always @(*) begin
        alu_b   = id_ex_sign_imm;
        alu_out = 32'h0000_0000;

        case (id_ex_opcode)
            OP_RTYPE, OP_BEQ, OP_BNE: alu_b = op_b_reg;
            OP_ANDI, OP_ORI, OP_XORI: alu_b = id_ex_zero_imm;
            OP_LUI:                   alu_b = id_ex_upper_imm;
            default:                  alu_b = id_ex_sign_imm;
        endcase

        case (id_ex_opcode)
            OP_RTYPE: begin
                case (id_ex_funct)
                    FN_SLL:            alu_out = op_b_reg << id_ex_shamt;
                    FN_SRL:            alu_out = op_b_reg >> id_ex_shamt;
                    FN_SRA:            alu_out = $signed(op_b_reg) >>> id_ex_shamt;
                    FN_ADD, FN_ADDU:   alu_out = op_a + op_b_reg;
                    FN_SUB, FN_SUBU:   alu_out = op_a - op_b_reg;
                    FN_AND:            alu_out = op_a & op_b_reg;
                    FN_OR:             alu_out = op_a | op_b_reg;
                    FN_XOR:            alu_out = op_a ^ op_b_reg;
                    FN_NOR:            alu_out = ~(op_a | op_b_reg);
                    FN_SLT:            alu_out = ($signed(op_a) < $signed(op_b_reg)) ? 32'd1 : 32'd0;
                    FN_SLTU:           alu_out = (op_a < op_b_reg) ? 32'd1 : 32'd0;
                    default:           alu_out = 32'h0000_0000;
                endcase
            end
            OP_ADDI, OP_ADDIU,
            OP_LB, OP_LH, OP_LW, OP_LBU, OP_LHU,
            OP_SB, OP_SH, OP_SW:       alu_out = op_a + alu_b;
            OP_SLTI:                   alu_out = ($signed(op_a) < $signed(alu_b)) ? 32'd1 : 32'd0;
            OP_SLTIU:                  alu_out = (op_a < alu_b) ? 32'd1 : 32'd0;
            OP_ANDI:                   alu_out = op_a & alu_b;
            OP_ORI:                    alu_out = op_a | alu_b;
            OP_XORI:                   alu_out = op_a ^ alu_b;
            OP_LUI:                    alu_out = alu_b;
            default:                   alu_out = 32'h0000_0000;
        endcase
    end

    wire [31:0] ex_result = id_ex_is_jal ? id_ex_pc_plus4 : alu_out;

    // Lane-aligned store data for SB / SH / SW
    reg [31:0] ex_store_data;
    always @(*) begin
        ex_store_data = op_b_reg;
        case (id_ex_opcode)
            OP_SB:   ex_store_data = {4{op_b_reg[7:0]}};
            OP_SH:   ex_store_data = {2{op_b_reg[15:0]}};
            default: ex_store_data = op_b_reg;
        endcase
    end

    // EX Stage Branch / Jump Resolution (No Branch Delay Slot)
    wire [31:0] ex_branch_tgt = id_ex_pc_plus4 + {id_ex_sign_imm[29:0], 2'b00};
    wire [31:0] ex_jump_tgt   = {id_ex_pc_plus4[31:28], id_ex_jaddr, 2'b00};
    wire        ex_branch_taken = id_ex_valid &&
                                  ((id_ex_is_beq && (op_a == op_b_reg)) ||
                                   (id_ex_is_bne && (op_a != op_b_reg)));

    assign ex_redirect        = id_ex_valid &&
                                (ex_branch_taken || id_ex_is_j || id_ex_is_jal || id_ex_is_jr);
    assign ex_redirect_target = id_ex_is_jr ? op_a :
                                (id_ex_is_j || id_ex_is_jal) ? ex_jump_tgt :
                                ex_branch_tgt;
    wire [31:0] ex_pc_next    = ex_redirect ? ex_redirect_target : id_ex_pc_plus4;

    // -------------------------------------------------------------------------
    // MEM Stage & Precise Interrupt Control (soc_irq)
    // -------------------------------------------------------------------------
    reg [31:0] epc_reg;
    reg        irq_en_reg;
    reg        in_isr_reg;

    assign mem_req   = ex_mem_valid && ex_mem_mem_req;
    assign mem_we    = ex_mem_valid && ex_mem_mem_we;
    assign mem_size  = ex_mem_mem_size;
    assign mem_addr  = ex_mem_alu_out;
    assign mem_wdata = ex_mem_wdata;

    assign mem_do_eret  = ex_mem_valid && ex_mem_is_eret;
    assign mem_take_irq = soc_irq && irq_en_reg && !in_isr_reg &&
                          ex_mem_valid && !ex_mem_is_eret;
    assign mem_redirect = mem_take_irq || mem_do_eret;

    // -------------------------------------------------------------------------
    // WB Stage Sub-Word Load Extractor
    // -------------------------------------------------------------------------
    reg [7:0]  wb_byte;
    reg [15:0] wb_half;

    always @(*) begin
        wb_byte      = 8'h00;
        wb_half      = 16'h0000;
        wb_load_data = mem_wb_mem_rdata;

        case (mem_wb_byte_off)
            2'b00:   wb_byte = mem_wb_mem_rdata[7:0];
            2'b01:   wb_byte = mem_wb_mem_rdata[15:8];
            2'b10:   wb_byte = mem_wb_mem_rdata[23:16];
            default: wb_byte = mem_wb_mem_rdata[31:24];
        endcase

        if (mem_wb_byte_off[1] == 1'b0)
            wb_half = mem_wb_mem_rdata[15:0];
        else
            wb_half = mem_wb_mem_rdata[31:16];

        case (mem_wb_load_op)
            LD_LB:   wb_load_data = {{24{wb_byte[7]}}, wb_byte};
            LD_LBU:  wb_load_data = {24'h000000, wb_byte};
            LD_LH:   wb_load_data = {{16{wb_half[15]}}, wb_half};
            LD_LHU:  wb_load_data = {16'h0000, wb_half};
            default: wb_load_data = mem_wb_mem_rdata;
        endcase
    end

    // -------------------------------------------------------------------------
    // Sequential Pipeline State Update (Global Freeze on cpu_stall)
    // -------------------------------------------------------------------------
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            pc_reg            <= 32'h0000_0000;
            if_id_pc          <= 32'h0000_0000;
            if_id_pc_plus4    <= 32'h0000_0000;
            id_bubble         <= 1'b1;

            id_ex_valid       <= 1'b0;
            id_ex_pc_plus4    <= 32'h0000_0000;
            id_ex_opcode      <= 6'd0;
            id_ex_funct       <= 6'd0;
            id_ex_rs          <= 5'd0;
            id_ex_rt          <= 5'd0;
            id_ex_shamt       <= 5'd0;
            id_ex_jaddr       <= 26'd0;
            id_ex_rdata1      <= 32'h0000_0000;
            id_ex_rdata2      <= 32'h0000_0000;
            id_ex_sign_imm    <= 32'h0000_0000;
            id_ex_zero_imm    <= 32'h0000_0000;
            id_ex_upper_imm   <= 32'h0000_0000;
            id_ex_reg_write   <= 1'b0;
            id_ex_waddr       <= 5'd0;
            id_ex_mem_req     <= 1'b0;
            id_ex_mem_we      <= 1'b0;
            id_ex_mem_size    <= 3'b010;
            id_ex_mem_to_reg  <= 1'b0;
            id_ex_load_op     <= LD_LW;
            id_ex_is_beq      <= 1'b0;
            id_ex_is_bne      <= 1'b0;
            id_ex_is_j        <= 1'b0;
            id_ex_is_jal      <= 1'b0;
            id_ex_is_jr       <= 1'b0;
            id_ex_is_eret     <= 1'b0;

            ex_mem_valid      <= 1'b0;
            ex_mem_alu_out    <= 32'h0000_0000;
            ex_mem_wdata      <= 32'h0000_0000;
            ex_mem_pc_next    <= 32'h0000_0000;
            ex_mem_reg_write  <= 1'b0;
            ex_mem_waddr      <= 5'd0;
            ex_mem_mem_req    <= 1'b0;
            ex_mem_mem_we     <= 1'b0;
            ex_mem_mem_size   <= 3'b010;
            ex_mem_mem_to_reg <= 1'b0;
            ex_mem_load_op    <= LD_LW;
            ex_mem_is_eret    <= 1'b0;

            mem_wb_valid      <= 1'b0;
            mem_wb_alu_out    <= 32'h0000_0000;
            mem_wb_mem_rdata  <= 32'h0000_0000;
            mem_wb_reg_write  <= 1'b0;
            mem_wb_mem_to_reg <= 1'b0;
            mem_wb_load_op    <= LD_LW;
            mem_wb_byte_off   <= 2'b00;
            mem_wb_waddr      <= 5'd0;

            epc_reg           <= 32'h0000_0000;
            irq_en_reg        <= 1'b1;
            in_isr_reg        <= 1'b0;

            for (r_idx = 0; r_idx < 32; r_idx = r_idx + 1) begin
                regfile[r_idx] <= 32'h0000_0000;
            end
        end else if (!cpu_stall) begin
            // 1. WB -> Register File Write
            if (wb_we) begin
                regfile[mem_wb_waddr] <= wb_wdata;
            end

            // 2. MEM -> WB (Current MEM instruction completes even when IRQ taken)
            mem_wb_valid      <= ex_mem_valid && !ex_mem_is_eret;
            mem_wb_alu_out    <= ex_mem_alu_out;
            mem_wb_mem_rdata  <= mem_rdata;
            mem_wb_reg_write  <= ex_mem_reg_write;
            mem_wb_mem_to_reg <= ex_mem_mem_to_reg;
            mem_wb_load_op    <= ex_mem_load_op;
            mem_wb_byte_off   <= ex_mem_alu_out[1:0];
            mem_wb_waddr      <= ex_mem_waddr;

            // 3. Interrupt Controller State (Precise at MEM Stage Boundary)
            if (mem_take_irq) begin
                epc_reg    <= ex_mem_pc_next;
                irq_en_reg <= 1'b0;
                in_isr_reg <= 1'b1;
            end else if (mem_do_eret) begin
                irq_en_reg <= 1'b1;
                in_isr_reg <= 1'b0;
            end

            // 4. EX -> MEM
            if (mem_redirect) begin
                ex_mem_valid      <= 1'b0;
                ex_mem_reg_write  <= 1'b0;
                ex_mem_mem_req    <= 1'b0;
                ex_mem_mem_we     <= 1'b0;
                ex_mem_mem_to_reg <= 1'b0;
                ex_mem_is_eret    <= 1'b0;
            end else begin
                ex_mem_valid      <= id_ex_valid;
                ex_mem_alu_out    <= ex_result;
                ex_mem_wdata      <= ex_store_data;
                ex_mem_pc_next    <= ex_pc_next;
                ex_mem_reg_write  <= id_ex_reg_write;
                ex_mem_waddr      <= id_ex_waddr;
                ex_mem_mem_req    <= id_ex_mem_req;
                ex_mem_mem_we     <= id_ex_mem_we;
                ex_mem_mem_size   <= id_ex_mem_size;
                ex_mem_mem_to_reg <= id_ex_mem_to_reg;
                ex_mem_load_op    <= id_ex_load_op;
                ex_mem_is_eret    <= id_ex_is_eret;
            end

            // 5. ID -> EX
            if (mem_redirect || ex_redirect || stall_load_use) begin
                id_ex_valid      <= 1'b0;
                id_ex_reg_write  <= 1'b0;
                id_ex_mem_req    <= 1'b0;
                id_ex_mem_we     <= 1'b0;
                id_ex_mem_to_reg <= 1'b0;
                id_ex_is_beq     <= 1'b0;
                id_ex_is_bne     <= 1'b0;
                id_ex_is_j       <= 1'b0;
                id_ex_is_jal     <= 1'b0;
                id_ex_is_jr      <= 1'b0;
                id_ex_is_eret    <= 1'b0;
            end else begin
                id_ex_valid      <= id_valid;
                id_ex_pc_plus4   <= if_id_pc_plus4;
                id_ex_opcode     <= id_opcode;
                id_ex_funct      <= id_funct;
                id_ex_rs         <= id_rs;
                id_ex_rt         <= id_rt;
                id_ex_shamt      <= id_shamt;
                id_ex_jaddr      <= id_jaddr;
                id_ex_rdata1     <= id_rdata1;
                id_ex_rdata2     <= id_rdata2;
                id_ex_sign_imm   <= id_sign_imm;
                id_ex_zero_imm   <= id_zero_imm;
                id_ex_upper_imm  <= id_upper_imm;
                id_ex_reg_write  <= id_reg_write;
                id_ex_waddr      <= id_waddr;
                id_ex_mem_req    <= id_mem_req;
                id_ex_mem_we     <= id_mem_we;
                id_ex_mem_size   <= id_mem_size;
                id_ex_mem_to_reg <= id_mem_to_reg;
                id_ex_load_op    <= id_load_op;
                id_ex_is_beq     <= id_is_beq;
                id_ex_is_bne     <= id_is_bne;
                id_ex_is_j       <= id_is_j;
                id_ex_is_jal     <= id_is_jal;
                id_ex_is_jr      <= id_is_jr;
                id_ex_is_eret    <= id_is_eret;
            end

            // 6. IF / PC Update
            if (mem_take_irq) begin
                pc_reg    <= IRQ_VECTOR;
                id_bubble <= 1'b1;
            end else if (mem_do_eret) begin
                pc_reg    <= epc_reg;
                id_bubble <= 1'b1;
            end else if (ex_redirect) begin
                pc_reg    <= ex_redirect_target;
                id_bubble <= 1'b1;
            end else if (!stall_load_use) begin
                if_id_pc       <= pc_reg;
                if_id_pc_plus4 <= pc_reg + 32'd4;
                pc_reg         <= pc_reg + 32'd4;
                id_bubble      <= 1'b0;
            end
        end
    end

    assign dbg_pc     = pc_reg;
    assign dbg_epc    = epc_reg;
    assign dbg_in_isr = in_isr_reg;

endmodule
