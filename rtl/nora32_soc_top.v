`timescale 1ns / 1ps

// =============================================================================
// Nora32 v2.0 - Full Multi-Master SoC Top-Level Integration
// Wires all 14 custom RTL blocks:
//   cpu_core_mips, cpu_ahb_wrapper, ahb_dma_ctrl, ahb_arbiter,
//   ahb_lite_interconnect, onchip_sram, ahb_mac_accel, ahb_vga_ctrl,
//   ahb_to_apb_bridge, apb_gpio, apb_timer, apb_uart, apb_clk_ctrl, apb_intc
// =============================================================================
module nora32_soc_top #(
    parameter integer CLK_FREQ       = 50_000_000,
    parameter integer UART_BAUD_RATE = 115200,
    parameter [31:0]  TIMER_RELOAD   = 32'd50_000_000,
    parameter         INIT_HEX       = "../sw/firmware.hex",
    parameter         INIT_MIF       = "../sw/firmware.mif",
    parameter         FONT_HEX       = "../sw/vga_font.hex",
    parameter         FONT_MIF       = "../sw/vga_font.mif"
)(
    input  wire        HCLK,
    input  wire        HRESETn,
    input  wire        VGA_CLK,
    input  wire        VGA_RSTn,

    // GPIO
    input  wire [17:0] gpio_sw_in,
    output wire [17:0] gpio_ledr_out,

    // UART
    output wire        uart_txd,
    input  wire        uart_rxd,

    // ADV7123 VGA Outputs
    output wire        vga_hs,
    output wire        vga_vs,
    output wire        vga_blank_n,
    output wire        vga_sync_n,
    output wire [7:0]  vga_r,
    output wire [7:0]  vga_g,
    output wire [7:0]  vga_b,

    // Debug / Telemetry Outputs
    output wire [31:0] dbg_pc,
    output wire        dbg_soc_irq,
    output wire        dbg_timer_irq,
    output wire        dbg_dma_irq,
    output wire        dbg_accel_irq,
    output wire        dbg_uart_rx_irq,
    output wire        dbg_grant_addr
);

    // CPU <-> SRAM Port A / Wrapper Wires
    wire [31:0] imem_addr;
    wire        imem_en;
    wire [31:0] imem_rdata;
    wire        mem_req, mem_we;
    wire [2:0]  mem_size;
    wire [31:0] mem_addr, mem_wdata, mem_rdata;
    wire        cpu_stall;
    wire [31:0] dbg_epc;
    wire        dbg_in_isr;

    // Master 0 (CPU) <-> Arbiter
    wire        HBUSREQ_M0, HGRANT_M0;
    wire [31:0] HADDR_M0, HWDATA_M0;
    wire [1:0]  HTRANS_M0;
    wire        HWRITE_M0, HMASTLOCK_M0;
    wire [2:0]  HSIZE_M0, HBURST_M0;
    wire [3:0]  HPROT_M0;

    // Master 1 (DMA) <-> Arbiter
    wire        HBUSREQ_M1, HGRANT_M1;
    wire [31:0] HADDR_M1, HWDATA_M1;
    wire [1:0]  HTRANS_M1;
    wire        HWRITE_M1, HMASTLOCK_M1;
    wire [2:0]  HSIZE_M1, HBURST_M1;
    wire [3:0]  HPROT_M1;

    // Shared AHB-Lite Bus
    wire [31:0] HADDR, HWDATA, HRDATA;
    wire [1:0]  HTRANS;
    wire        HWRITE, HMASTLOCK, HREADY, HRESP;
    wire [2:0]  HSIZE, HBURST;
    wire [3:0]  HPROT;
    wire        grant_addr, grant_data;

    // AHB Slave Selects & Responses
    wire        HSEL_SRAM, HSEL_ACCEL, HSEL_VGA, HSEL_APB, HSEL_DEF;
    wire [31:0] HRDATA_SRAM, HRDATA_ACCEL, HRDATA_VGA, HRDATA_APB;
    wire        HREADYOUT_SRAM, HREADYOUT_ACCEL, HREADYOUT_VGA, HREADYOUT_APB;
    wire        HRESP_SRAM, HRESP_ACCEL, HRESP_VGA, HRESP_APB;

    // Shared APB3 Bus
    wire [31:0] PADDR, PWDATA;
    wire        PENABLE, PWRITE;
    wire        PSEL_GPIO, PSEL_TIMER, PSEL_UART, PSEL_CLK, PSEL_DMA, PSEL_INTC;
    wire [31:0] PRDATA_GPIO, PRDATA_TIMER, PRDATA_UART, PRDATA_CLK, PRDATA_DMA, PRDATA_INTC;
    wire        PREADY_GPIO, PREADY_TIMER, PREADY_UART, PREADY_CLK, PREADY_DMA, PREADY_INTC;

    // Clock Enables & Interrupts
    wire clk_en_gpio, clk_en_timer, clk_en_uart, clk_en_accel, clk_en_dma;
    wire timer_irq, dma_irq, accel_irq, uart_rx_irq, soc_irq;

    assign dbg_soc_irq     = soc_irq;
    assign dbg_timer_irq   = timer_irq;
    assign dbg_dma_irq     = dma_irq;
    assign dbg_accel_irq   = accel_irq;
    assign dbg_uart_rx_irq = uart_rx_irq;
    assign dbg_grant_addr  = grant_addr;

    // 1. 5-Stage Pipelined MIPS32 CPU Core
    cpu_core_mips u_cpu_core (
        .clk        (HCLK),
        .rst_n      (HRESETn),
        .imem_addr  (imem_addr),
        .imem_en    (imem_en),
        .imem_rdata (imem_rdata),
        .mem_req    (mem_req),
        .mem_we     (mem_we),
        .mem_size   (mem_size),
        .mem_addr   (mem_addr),
        .mem_wdata  (mem_wdata),
        .mem_rdata  (mem_rdata),
        .cpu_stall  (cpu_stall),
        .soc_irq    (soc_irq),
        .dbg_pc     (dbg_pc),
        .dbg_epc    (dbg_epc),
        .dbg_in_isr (dbg_in_isr)
    );

    // 2. CPU AHB-Lite Master 0 Wrapper
    cpu_ahb_wrapper u_cpu_m0 (
        .HCLK       (HCLK),
        .HRESETn    (HRESETn),
        .mem_req    (mem_req),
        .mem_we     (mem_we),
        .mem_size   (mem_size),
        .mem_addr   (mem_addr),
        .mem_wdata  (mem_wdata),
        .mem_rdata  (mem_rdata),
        .cpu_stall  (cpu_stall),
        .HBUSREQ    (HBUSREQ_M0),
        .HGRANT     (HGRANT_M0),
        .HADDR      (HADDR_M0),
        .HBURST     (HBURST_M0),
        .HMASTLOCK  (HMASTLOCK_M0),
        .HPROT      (HPROT_M0),
        .HSIZE      (HSIZE_M0),
        .HTRANS     (HTRANS_M0),
        .HWDATA     (HWDATA_M0),
        .HWRITE     (HWRITE_M0),
        .HRDATA     (HRDATA),
        .HREADY_SYS (HREADY),
        .HRESP      (HRESP)
    );

    // 3. AHB-Lite Master 1 DMA Controller (APB Config @ 0x4000_4000)
    ahb_dma_ctrl u_dma_m1 (
        .HCLK         (HCLK),
        .HRESETn      (HRESETn),
        .clk_en_dma   (clk_en_dma),
        .PSEL         (PSEL_DMA),
        .PENABLE      (PENABLE),
        .PWRITE       (PWRITE),
        .PADDR        (PADDR),
        .PWDATA       (PWDATA),
        .PRDATA       (PRDATA_DMA),
        .PREADY       (PREADY_DMA),
        .HBUSREQ_M1   (HBUSREQ_M1),
        .HGRANT_M1    (HGRANT_M1),
        .HADDR_M1     (HADDR_M1),
        .HTRANS_M1    (HTRANS_M1),
        .HWRITE_M1    (HWRITE_M1),
        .HSIZE_M1     (HSIZE_M1),
        .HBURST_M1    (HBURST_M1),
        .HPROT_M1     (HPROT_M1),
        .HMASTLOCK_M1 (HMASTLOCK_M1),
        .HWDATA_M1    (HWDATA_M1),
        .HRDATA_SYS   (HRDATA),
        .HREADY_SYS   (HREADY),
        .HRESP_SYS    (HRESP),
        .dma_irq      (dma_irq)
    );

    // 4. Multi-Master AHB-Lite Arbiter (grant_addr / retimed grant_data)
    ahb_arbiter u_arbiter (
        .HCLK         (HCLK),
        .HRESETn      (HRESETn),
        .HREADY_SYS   (HREADY),
        .HBUSREQ_M0   (HBUSREQ_M0),
        .HADDR_M0     (HADDR_M0),
        .HTRANS_M0    (HTRANS_M0),
        .HWRITE_M0    (HWRITE_M0),
        .HSIZE_M0     (HSIZE_M0),
        .HBURST_M0    (HBURST_M0),
        .HPROT_M0     (HPROT_M0),
        .HMASTLOCK_M0 (HMASTLOCK_M0),
        .HWDATA_M0    (HWDATA_M0),
        .HGRANT_M0    (HGRANT_M0),
        .HBUSREQ_M1   (HBUSREQ_M1),
        .HADDR_M1     (HADDR_M1),
        .HTRANS_M1    (HTRANS_M1),
        .HWRITE_M1    (HWRITE_M1),
        .HSIZE_M1     (HSIZE_M1),
        .HBURST_M1    (HBURST_M1),
        .HPROT_M1     (HPROT_M1),
        .HMASTLOCK_M1 (HMASTLOCK_M1),
        .HWDATA_M1    (HWDATA_M1),
        .HGRANT_M1    (HGRANT_M1),
        .HADDR        (HADDR),
        .HTRANS       (HTRANS),
        .HWRITE       (HWRITE),
        .HSIZE        (HSIZE),
        .HBURST       (HBURST),
        .HPROT        (HPROT),
        .HMASTLOCK    (HMASTLOCK),
        .HWDATA       (HWDATA),
        .grant_addr   (grant_addr),
        .grant_data   (grant_data)
    );

    // 5. 5-Slave AHB-Lite Interconnect & Default Slave
    ahb_lite_interconnect u_ahb_interconnect (
        .HCLK            (HCLK),
        .HRESETn         (HRESETn),
        .HADDR           (HADDR),
        .HTRANS          (HTRANS),
        .HSEL_SRAM       (HSEL_SRAM),
        .HSEL_ACCEL      (HSEL_ACCEL),
        .HSEL_VGA        (HSEL_VGA),
        .HSEL_APB        (HSEL_APB),
        .HSEL_DEF        (HSEL_DEF),
        .HRDATA_SRAM     (HRDATA_SRAM),
        .HREADYOUT_SRAM  (HREADYOUT_SRAM),
        .HRESP_SRAM      (HRESP_SRAM),
        .HRDATA_ACCEL    (HRDATA_ACCEL),
        .HREADYOUT_ACCEL (HREADYOUT_ACCEL),
        .HRESP_ACCEL     (HRESP_ACCEL),
        .HRDATA_VGA      (HRDATA_VGA),
        .HREADYOUT_VGA   (HREADYOUT_VGA),
        .HRESP_VGA       (HRESP_VGA),
        .HRDATA_APB      (HRDATA_APB),
        .HREADYOUT_APB   (HREADYOUT_APB),
        .HRESP_APB       (HRESP_APB),
        .HRDATA          (HRDATA),
        .HREADY          (HREADY),
        .HRESP           (HRESP)
    );

    // 6. 8 KB True Dual-Port M9K On-Chip SRAM (@ 0x0000_0000)
    onchip_sram #(
        .INIT_HEX (INIT_HEX),
        .INIT_MIF (INIT_MIF)
    ) u_onchip_sram (
        .HCLK       (HCLK),
        .HRESETn    (HRESETn),
        .imem_addr  (imem_addr),
        .imem_en    (imem_en),
        .imem_rdata (imem_rdata),
        .HSEL       (HSEL_SRAM),
        .HADDR      (HADDR),
        .HTRANS     (HTRANS),
        .HSIZE      (HSIZE),
        .HWRITE     (HWRITE),
        .HREADY     (HREADY),
        .HWDATA     (HWDATA),
        .HRDATA     (HRDATA_SRAM),
        .HREADYOUT  (HREADYOUT_SRAM),
        .HRESP      (HRESP_SRAM)
    );

    // 7. 9-DSP Parallel MAC / 3x3 Convolution Accelerator (@ 0x1000_0000)
    ahb_mac_accel u_mac_accel (
        .HCLK         (HCLK),
        .HRESETn      (HRESETn),
        .clk_en_accel (clk_en_accel),
        .HSEL         (HSEL_ACCEL),
        .HADDR        (HADDR),
        .HTRANS       (HTRANS),
        .HSIZE        (HSIZE),
        .HWRITE       (HWRITE),
        .HREADY       (HREADY),
        .HWDATA       (HWDATA),
        .HRDATA       (HRDATA_ACCEL),
        .HREADYOUT    (HREADYOUT_ACCEL),
        .HRESP        (HRESP_ACCEL),
        .accel_irq    (accel_irq)
    );

    // 8. Dual-Clock VGA Telemetry Dashboard (@ 0x2000_0000)
    ahb_vga_ctrl #(
        .FONT_HEX (FONT_HEX),
        .FONT_MIF (FONT_MIF)
    ) u_vga_ctrl (
        .HCLK        (HCLK),
        .HRESETn     (HRESETn),
        .HSEL        (HSEL_VGA),
        .HADDR       (HADDR),
        .HTRANS      (HTRANS),
        .HSIZE       (HSIZE),
        .HWRITE      (HWRITE),
        .HREADY      (HREADY),
        .HWDATA      (HWDATA),
        .HRDATA      (HRDATA_VGA),
        .HREADYOUT   (HREADYOUT_VGA),
        .HRESP       (HRESP_VGA),
        .VGA_CLK     (VGA_CLK),
        .VGA_RSTn    (VGA_RSTn),
        .VGA_HS      (vga_hs),
        .VGA_VS      (vga_vs),
        .VGA_BLANK_N (vga_blank_n),
        .VGA_SYNC_N  (vga_sync_n),
        .VGA_R       (vga_r),
        .VGA_G       (vga_g),
        .VGA_B       (vga_b)
    );

    // 9. 6-Slave AHB-to-APB3 Bridge (@ 0x4000_0000)
    ahb_to_apb_bridge u_ahb_to_apb_bridge (
        .HCLK         (HCLK),
        .HRESETn      (HRESETn),
        .HSEL         (HSEL_APB),
        .HADDR        (HADDR),
        .HTRANS       (HTRANS),
        .HSIZE        (HSIZE),
        .HWRITE       (HWRITE),
        .HREADY       (HREADY),
        .HWDATA       (HWDATA),
        .HRDATA       (HRDATA_APB),
        .HREADYOUT    (HREADYOUT_APB),
        .HRESP        (HRESP_APB),
        .PADDR        (PADDR),
        .PENABLE      (PENABLE),
        .PWRITE       (PWRITE),
        .PWDATA       (PWDATA),
        .PSEL_GPIO    (PSEL_GPIO),
        .PSEL_TIMER   (PSEL_TIMER),
        .PSEL_UART    (PSEL_UART),
        .PSEL_CLK     (PSEL_CLK),
        .PSEL_DMA     (PSEL_DMA),
        .PSEL_INTC    (PSEL_INTC),
        .PRDATA_GPIO  (PRDATA_GPIO),
        .PREADY_GPIO  (PREADY_GPIO),
        .PRDATA_TIMER (PRDATA_TIMER),
        .PREADY_TIMER (PREADY_TIMER),
        .PRDATA_UART  (PRDATA_UART),
        .PREADY_UART  (PREADY_UART),
        .PRDATA_CLK   (PRDATA_CLK),
        .PREADY_CLK   (PREADY_CLK),
        .PRDATA_DMA   (PRDATA_DMA),
        .PREADY_DMA   (PREADY_DMA),
        .PRDATA_INTC  (PRDATA_INTC),
        .PREADY_INTC  (PREADY_INTC)
    );

    // 10. APB GPIO (@ 0x4000_0000)
    apb_gpio u_apb_gpio (
        .PCLK        (HCLK),
        .PRESETn     (HRESETn),
        .clk_en_gpio (clk_en_gpio),
        .PSEL        (PSEL_GPIO),
        .PENABLE     (PENABLE),
        .PWRITE      (PWRITE),
        .PADDR       (PADDR),
        .PWDATA      (PWDATA),
        .PRDATA      (PRDATA_GPIO),
        .PREADY      (PREADY_GPIO),
        .sw_in       (gpio_sw_in),
        .ledr_out    (gpio_ledr_out)
    );

    // 11. APB 32-Bit Hardware Timer (@ 0x4000_1000)
    apb_timer #(
        .DEFAULT_RELOAD (TIMER_RELOAD)
    ) u_apb_timer (
        .PCLK         (HCLK),
        .PRESETn      (HRESETn),
        .clk_en_timer (clk_en_timer),
        .PSEL         (PSEL_TIMER),
        .PENABLE      (PENABLE),
        .PWRITE       (PWRITE),
        .PADDR        (PADDR),
        .PWDATA       (PWDATA),
        .PRDATA       (PRDATA_TIMER),
        .PREADY       (PREADY_TIMER),
        .timer_irq    (timer_irq)
    );

    // 12. APB UART 115200 8N1 (@ 0x4000_2000)
    apb_uart #(
        .CLK_FREQ  (CLK_FREQ),
        .BAUD_RATE (UART_BAUD_RATE)
    ) u_apb_uart (
        .PCLK        (HCLK),
        .PRESETn     (HRESETn),
        .clk_en_uart (clk_en_uart),
        .PSEL        (PSEL_UART),
        .PENABLE     (PENABLE),
        .PWRITE      (PWRITE),
        .PADDR       (PADDR),
        .PWDATA      (PWDATA),
        .PRDATA      (PRDATA_UART),
        .PREADY      (PREADY_UART),
        .uart_txd    (uart_txd),
        .uart_rxd    (uart_rxd),
        .uart_rx_irq (uart_rx_irq)
    );

    // 13. APB 5-Channel Synchronous Clock-Enable Controller (@ 0x4000_3000)
    apb_clk_ctrl u_apb_clk_ctrl (
        .PCLK         (HCLK),
        .PRESETn      (HRESETn),
        .PSEL         (PSEL_CLK),
        .PENABLE      (PENABLE),
        .PWRITE       (PWRITE),
        .PADDR        (PADDR),
        .PWDATA       (PWDATA),
        .PRDATA       (PRDATA_CLK),
        .PREADY       (PREADY_CLK),
        .clk_en_gpio  (clk_en_gpio),
        .clk_en_timer (clk_en_timer),
        .clk_en_uart  (clk_en_uart),
        .clk_en_accel (clk_en_accel),
        .clk_en_dma   (clk_en_dma)
    );

    // 14. APB Multi-Source INTC & 64-Bit Cycle Counter (@ 0x4000_5000)
    apb_intc u_apb_intc (
        .PCLK        (HCLK),
        .PRESETn     (HRESETn),
        .PSEL        (PSEL_INTC),
        .PENABLE     (PENABLE),
        .PWRITE      (PWRITE),
        .PADDR       (PADDR),
        .PWDATA      (PWDATA),
        .PRDATA      (PRDATA_INTC),
        .PREADY      (PREADY_INTC),
        .timer_irq   (timer_irq),
        .dma_irq     (dma_irq),
        .accel_irq   (accel_irq),
        .uart_rx_irq (uart_rx_irq),
        .soc_irq     (soc_irq)
    );

endmodule
