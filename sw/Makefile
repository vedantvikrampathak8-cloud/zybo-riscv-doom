# make                         -> doom.bin
# make ARGS='"-timedemo","demo3"' OUT=bench
CROSS ?= riscv64-unknown-elf-
OUT   ?= doom
ARGS  ?=
CC     = $(CROSS)gcc
# Debian's compiler ships picolibc separately; xPack / SiFive toolchains use newlib.
SPECS ?= $(shell echo | $(CC) --specs=picolibc.specs -E - >/dev/null 2>&1 && echo --specs=picolibc.specs)
ARCH   = -march=rv32im_zicsr_zifencei -mabi=ilp32 -mcmodel=medany
OPT   ?= -O2
CFLAGS = $(ARCH) $(SPECS) $(OPT) -g -ffunction-sections -fdata-sections -fno-strict-aliasing -std=gnu99 -w \
         -DCMAP256 -DDOOMGENERIC_RESX=320 -DDOOMGENERIC_RESY=200 -DNORMALUNIX -D_DEFAULT_SOURCE -Idoom -I. \
         $(if $(ARGS),'-DDOOM_ARGS=$(ARGS)')
LDFLAGS= $(ARCH) $(SPECS) -nostartfiles -T link.ld -Wl,--gc-sections -Wl,--no-warn-rwx-segments \
         -Wl,--wrap=I_FinishUpdate -Wl,--wrap=I_Quit -Wl,--wrap=I_GetEvent -Wl,-Map,build/$(OUT)/$(OUT).map
SRC    = $(wildcard doom/*.c) main.c syscalls.c w_file_mem.c
OBJ    = $(patsubst %.c,build/$(OUT)/%.o,$(notdir $(SRC))) build/$(OUT)/crt0.o
VPATH  = doom:.

$(OUT).bin: build/$(OUT)/$(OUT).elf
	$(CROSS)objcopy -O binary $< $@
	$(CROSS)size $<
build/$(OUT)/$(OUT).elf: $(OBJ) link.ld
	$(CC) $(LDFLAGS) $(OBJ) -lm -o $@
build/$(OUT)/%.o: %.c hw.h platform.h | build/$(OUT)
	$(CC) $(CFLAGS) -c $< -o $@
build/$(OUT)/%.o: %.S | build/$(OUT)
	$(CC) $(ARCH) -c $< -o $@
build/$(OUT):
	mkdir -p $@
clean:
	rm -rf build *.bin
