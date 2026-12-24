# =============================================================================
# Nora32 v2.0 - TimeQuest Timing Constraints (Terasic DE2-115 @ 50 / 25 MHz)
# =============================================================================

# Primary 50 MHz Board Oscillator
create_clock -name CLOCK_50 -period 20.000 [get_ports {CLOCK_50}]

# Derive Cyclone IV ALTPLL Output Clocks (50 MHz HCLK, 25 MHz VGA_CLK)
derive_pll_clocks
derive_clock_uncertainty

# Declare HCLK (clk[0]) and VGA_CLK (clk[1]) strictly asynchronous
set_clock_groups -asynchronous \
    -group {u_pll_rst|u_pll|altpll_component|auto_generated|pll1|clk[0]} \
    -group {u_pll_rst|u_pll|altpll_component|auto_generated|pll1|clk[1]}

# Asynchronous External Inputs (switches, push-buttons, UART RX)
set_false_path -from [get_ports {KEY[*]}]
set_false_path -from [get_ports {SW[*]}]
set_false_path -from [get_ports {UART_RXD}]

# Asynchronous Board Display & Status Outputs
set_false_path -to [get_ports {LEDR[*]}]
set_false_path -to [get_ports {HEX0[*] HEX1[*] HEX2[*] HEX3[*] HEX4[*] HEX5[*] HEX6[*] HEX7[*]}]
set_false_path -to [get_ports {LCD_ON LCD_BLON LCD_RW LCD_EN LCD_RS LCD_DATA[*]}]
set_false_path -to [get_ports {UART_TXD}]
set_false_path -to [get_ports {VGA_HS VGA_VS VGA_BLANK_N VGA_SYNC_N VGA_R[*] VGA_G[*] VGA_B[*]}]
