`timescale 1ns / 1ps

// =============================================================================
// Nora32 v2.0 - Multi-Master AMBA 3 AHB-Lite Protocol Checker
// Assertions:
//   1. No X/Z on control signals or active address-phase signals.
//   2. Address/control remain stable during wait states (!HREADY && !HRESP).
//   3. grant_addr NEVER changes while HREADY == 0.
//   4. No SEQ transfer immediately follows IDLE.
//   5. HWDATA remains stable across write wait states (!HREADY).
//   6. HRESP == ERROR strictly follows the 2-cycle protocol.
// =============================================================================
module ahb_protocol_checker #(
    parameter string NAME = "AHB_MON"
)(
    input logic        HCLK,
    input logic        HRESETn,
    input logic        grant_addr,
    input logic [31:0] HADDR,
    input logic [1:0]  HTRANS,
    input logic [2:0]  HSIZE,
    input logic        HWRITE,
    input logic [31:0] HWDATA,
    input logic [31:0] HRDATA,
    input logic        HREADY,
    input logic        HRESP
);

    logic        prev_hready;
    logic        prev_hresp;
    logic        prev_grant_addr;
    logic [1:0]  prev_htrans;
    logic [31:0] prev_haddr;
    logic [2:0]  prev_hsize;
    logic        prev_hwrite;
    logic [31:0] prev_hwdata;
    logic        data_phase_write;
    logic        expect_err_cycle2;

    int unsigned tx_count;
    int unsigned seq_count;
    int unsigned violation_count;

    always @(posedge HCLK or negedge HRESETn) begin
        if (!HRESETn) begin
            prev_hready       <= 1'b1;
            prev_hresp        <= 1'b0;
            prev_grant_addr   <= 1'b0;
            prev_htrans       <= 2'b00;
            prev_haddr        <= 32'h0;
            prev_hsize        <= 3'b010;
            prev_hwrite       <= 1'b0;
            prev_hwdata       <= 32'h0;
            data_phase_write  <= 1'b0;
            expect_err_cycle2 <= 1'b0;
            tx_count          <= 0;
            seq_count         <= 0;
            violation_count   <= 0;
        end else begin
            // 1. Check for X/Z on control signals
            if ($isunknown(HTRANS) || $isunknown(HREADY) || $isunknown(HRESP) || $isunknown(grant_addr)) begin
                $display("[%0t][%s][ERROR] X/Z on AHB control: HTRANS=%b HREADY=%b HRESP=%b grant_addr=%b",
                         $time, NAME, HTRANS, HREADY, HRESP, grant_addr);
                violation_count <= violation_count + 1;
            end

            if (HTRANS[1] === 1'b1) begin
                if ($isunknown(HADDR) || $isunknown(HWRITE) || $isunknown(HSIZE)) begin
                    $display("[%0t][%s][ERROR] X/Z on active AHB address-phase signals", $time, NAME);
                    violation_count <= violation_count + 1;
                end
            end

            // 2. Check address-phase stability during wait states (when not in error cycle 1)
            if (!prev_hready && !prev_hresp && prev_htrans[1]) begin
                if (HADDR !== prev_haddr || HWRITE !== prev_hwrite ||
                    HSIZE !== prev_hsize || HTRANS !== prev_htrans) begin
                    $display("[%0t][%s][ERROR] Address/control changed during wait state! prev(0x%08X %b) curr(0x%08X %b)",
                             $time, NAME, prev_haddr, prev_htrans, HADDR, HTRANS);
                    violation_count <= violation_count + 1;
                end
            end

            // 3. Multi-master rule: grant_addr MUST NOT change while HREADY == 0
            if (!prev_hready && (grant_addr !== prev_grant_addr)) begin
                $display("[%0t][%s][ERROR] grant_addr changed while HREADY==0! prev=%b curr=%b",
                         $time, NAME, prev_grant_addr, grant_addr);
                violation_count <= violation_count + 1;
            end

            // 4. Burst rule: No SEQ transfer immediately follows IDLE
            if (prev_hready && (prev_htrans == 2'b00) && (HTRANS == 2'b11)) begin
                $display("[%0t][%s][ERROR] Illegal SEQ transfer immediately following IDLE! HADDR=0x%08X",
                         $time, NAME, HADDR);
                violation_count <= violation_count + 1;
            end

            // 5. Write data stability across wait states
            if (!prev_hready && data_phase_write && (HWDATA !== prev_hwdata)) begin
                $display("[%0t][%s][ERROR] HWDATA changed during write wait state! prev=0x%08X curr=0x%08X",
                         $time, NAME, prev_hwdata, HWDATA);
                violation_count <= violation_count + 1;
            end

            // 6. Exact 2-cycle ERROR response protocol
            if (expect_err_cycle2) begin
                if (!(HRESP === 1'b1 && HREADY === 1'b1)) begin
                    $display("[%0t][%s][ERROR] 2-cycle ERROR violated (expected HRESP=1,HREADY=1; got %b,%b)",
                             $time, NAME, HRESP, HREADY);
                    violation_count <= violation_count + 1;
                end
                expect_err_cycle2 <= 1'b0;
            end else if (HRESP === 1'b1 && HREADY === 1'b0) begin
                expect_err_cycle2 <= 1'b1;
            end else if (HRESP === 1'b1 && HREADY === 1'b1) begin
                $display("[%0t][%s][ERROR] Unexpected 1-cycle ERROR (HRESP=1,HREADY=1 without cycle 1)",
                         $time, NAME);
                violation_count <= violation_count + 1;
            end

            // Track transfer & burst statistics and data-phase write flag
            if (HREADY === 1'b1) begin
                data_phase_write <= (HTRANS[1] === 1'b1) && (HWRITE === 1'b1);
                if (HTRANS[1] === 1'b1) begin
                    tx_count <= tx_count + 1;
                    if (HTRANS == 2'b11) begin
                        seq_count <= seq_count + 1;
                    end
                end
            end

            // Latch previous cycle
            prev_hready     <= HREADY;
            prev_hresp      <= HRESP;
            prev_grant_addr <= grant_addr;
            prev_htrans     <= HTRANS;
            prev_haddr      <= HADDR;
            prev_hsize      <= HSIZE;
            prev_hwrite     <= HWRITE;
            prev_hwdata     <= HWDATA;
        end
    end

endmodule
