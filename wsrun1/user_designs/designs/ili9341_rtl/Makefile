# Adjust sources
LIB = ../../lib
RTL = ili9341_rtl.sv test_pic.sv $(LIB)/ili9341_lcd/ili9341_lcd.sv
TOP = ili9341_rtl

# Include base Makefile
include ../../makefile.include

# RTL testbench (iverilog): reports vs board/ili9341_rtl_crc.py, clk counts for board/ili9341_rtl.py
SIM_OUT ?= sim_build
sim:
	mkdir -p $(SIM_OUT)
	iverilog -g2012 -o $(SIM_OUT)/tb.vvp tb_ili9341_rtl.sv $(RTL) $(LIB)/ili9341_lcd/sim/gf_sram_512x8.v
	vvp -n $(SIM_OUT)/tb.vvp > $(SIM_OUT)/tb.log
	python3 check_sim.py $(SIM_OUT)/tb.log
.PHONY: sim
