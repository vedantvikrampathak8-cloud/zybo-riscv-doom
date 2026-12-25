#!/bin/bash
# Rebuilds the prebuilt boot files: build_uboot.sh <u-boot checkout>
# Base: github.com/u-boot/u-boot af98660d5964864feb70e7a7b5d963725e11c1fd (GPL-2.0+), unmodified,
# plus doom.env and doom-flash.dtsi from this folder.
set -e
HERE=$(cd "$(dirname "$0")" && pwd); cd "$1"
for b in zynq-zybo zynq-zybo-z7; do cp "$HERE/doom-flash.dtsi" arch/arm/dts/$b-u-boot.dtsi; done
export CROSS_COMPILE=${CROSS_COMPILE:-arm-linux-gnueabihf-} ARCH=arm
for v in zybo:zynq-zybo z7:zynq-zybo-z7; do
  out=$HERE/${v%%:*}; dt=${v##*:}; O=/tmp/ub_${v%%:*}
  make -s O=$O xilinx_zynq_virt_defconfig
  c="scripts/config --file $O/.config"
  for d in DISTRO_DEFAULTS USE_PREBOOT NET NET_LWIP NO_NET USB USB_GADGET DFU_MMC DFU_RAM DFU_SF CMD_DFU CMD_USB CMD_THOR_DOWNLOAD \
           EFI_LOADER EFI_CAPSULE_FIRMWARE_RAW EFI_RUNTIME_UPDATE_CAPSULE BOOTSTD BOOTSTD_FULL BOOTMETH_DISTRO MTD_RAW_NAND NAND_ZYNQ CMD_NAND_LOCK_UNLOCK \
           MTD_NOR_FLASH CFI_FLASH FLASH_CFI_DRIVER SYS_FLASH_CFI SYS_FLASH_USE_BUFFER_WRITE CMD_FLASH CMD_IMLS CMD_UBI CMD_MTD CMD_MTDPARTS CMD_SQUASHFS CMD_EXT4_WRITE CMD_EXT4 CMD_EXT2 CMD_ZYNQ_AES CMD_FRU \
           CMD_MEMTEST CMD_SF_TEST CMD_I2C I2C_EEPROM I2C_MUX SYS_I2C_CADENCE NVMEM DM_I2C CMD_EFIDEBUG CMD_ZFS CMD_BTRFS FIT_SIGNATURE MBEDTLS_LIB CMD_SNTP LED RTC_EMULATION DM_RTC \
           ENV_IS_IN_FAT ENV_IS_IN_NAND ENV_IS_IN_SPI_FLASH ENV_REDUNDANT SPL_FPGA CMD_FPGA_LOADFS CMD_FPGA_LOADP CMD_FPGA_LOADBP ISO_PARTITION SPL_RAM_SUPPORT SPL_RAM_DEVICE; do $c --disable $d; done
  $c --set-str DEFAULT_DEVICE_TREE $dt --set-str OF_LIST $dt --enable ENV_IS_NOWHERE \
     --enable ENV_USE_DEFAULT_ENV_TEXT_FILE --set-str ENV_DEFAULT_ENV_TEXT_FILE "$HERE/doom.env" --set-val BOOTDELAY -2 \
     --enable CMD_FPGA --enable CMD_SF --enable CMD_SETEXPR --enable CMD_ITEST --enable CMD_CACHE --enable CMD_FAT --enable CMD_IMPORTENV --enable HUSH_PARSER \
     --enable CMD_GO --enable CMD_MEMORY --set-str LOCALVERSION "-doom"
  make -s O=$O olddefconfig
  make -s -j$(nproc) O=$O DEVICE_TREE=$dt
  mkdir -p $out
  cp $O/spl/boot.bin $out/BOOT.BIN; cp $O/u-boot.img $out/; cp $O/u-boot.elf $out/u-boot.elf; cp $O/spl/u-boot-spl-dtb.bin $out/spl.bin
  arm-linux-gnueabihf-strip $out/u-boot.elf
  ls -l $out
done
