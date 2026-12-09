# ili9341_lcd: testbench (iverilog, both PAL settings) and a yosys LUT/FF count of the lib alone (full interface)
SIM_OUT ?= sim_build

sim:
	mkdir -p $(SIM_OUT)
	for p in 0 1; do \
	  iverilog -g2012 -P tb.PAL=$$p -o $(SIM_OUT)/tb_pal$$p.vvp sim/tb_ili9341_lcd.sv sim/gf_sram_512x8.v ili9341_lcd.sv && \
	  vvp -n $(SIM_OUT)/tb_pal$$p.vvp | tee $(SIM_OUT)/tb_pal$$p.log | grep -E "PASS|FAIL|init:|burst:" && \
	  grep -q "TB PASS" $(SIM_OUT)/tb_pal$$p.log || exit 1; \
	done
.PHONY: sim

stat:
	$(MAKE) -f ../../makefile.include synth TOP=ili9341_lcd RTL=ili9341_lcd.sv > $(SIM_OUT)/stat.log
	sed -n '/Printing statistics/,$$p' $(SIM_OUT)/stat.log | grep -E "LUT|FF|SRAM"
.PHONY: stat

clean:
	rm -rf $(SIM_OUT) ili9341_lcd.json ili9341_lcd.dot
.PHONY: clean
