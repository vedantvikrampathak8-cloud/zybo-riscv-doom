RTL  := $(addprefix ../rtl/,ram.sv icache.sv dcache.sv rv_core.sv video.sv soc.sv)
VOPT ?=
all: obj/Vsoc
obj/Vsoc: $(RTL) tb.cpp iss.h
	verilator --cc --exe --build -j 2 -O3 --x-assign fast --x-initial fast --noassert -Wno-fatal -Wno-lint \
	  --top-module soc --Mdir obj $(VOPT) -CFLAGS "-O3 -march=native -w" $(RTL) tb.cpp > obj.log 2>&1 || (tail -30 obj.log; false)
# everything that runs without the game data
test: obj/Vsoc
	sed -n '/^module tmds_encoder/,/^endmodule/p' ../rtl/hdmi_out.sv > obj/enc.sv
	iverilog -g2012 -o obj/tmds.vvp tb_tmds.sv obj/enc.sv && vvp obj/tmds.vvp | tee obj/tmds.txt && grep -q " 0 errors" obj/tmds.txt
	./run_isa.sh
	python3 fuzz.py $(or $(N),60) $(or $(SEED),1)
clean:
	rm -rf obj obj.log
.PHONY: all test clean
