#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
flash_ide_dir=${GOWIN_IDE_DIR:-$HOME/pub/Gowin_V1.9.11.03_Education_Linux/IDE}
flash_simlib=${1:-$flash_ide_dir/simlib/gw1n/prim_sim.v}
flash_test_out=${FLASH_TEST_OUT:-build/flash-tests}
mkdir -p "$flash_test_out"
flash_gcc=${RISCV_GCC:-hostutil/bin/riscv32-dxxdx-elf-gcc}
flash_objcopy=${flash_gcc%gcc}objcopy
iverilog -g2012 -I . -s tb_flashController -o "$flash_test_out/controller.vvp" \
    tb/tb_flashController.v tb/spiNorModel.v rv32/Flash/*.v "$flash_simlib"
vvp "$flash_test_out/controller.vvp"
"$flash_gcc" -march=rv32i -mabi=ilp32 -nostdlib -nostartfiles \
    -Wl,-Ttext=0,-e,_start -o "$flash_test_out/cpu.elf" tb/flashCpuProgram.S
"$flash_objcopy" -O verilog --verilog-data-width=4 \
    "$flash_test_out/cpu.elf" "$flash_test_out/cpu.hex"
iverilog -g2012 -I . -s tb_flashCpu -o "$flash_test_out/cpu.vvp" \
    tb/tb_flashCpu.v tb/spiNorModel.v rv32/Flash/*.v \
    rv32/busMember/busManager.v rv32/picorv32/picorv32.v "$flash_simlib"
vvp "$flash_test_out/cpu.vvp" +program="$flash_test_out/cpu.hex"
"$flash_gcc" -march=rv32i -mabi=ilp32 -msmall-data-limit=0 -Os -ffreestanding \
    -ffunction-sections -fdata-sections -nostdlib -nostartfiles -Ihostutil/include \
    -Wl,-T,tb/uartBoundLink.ld,--gc-sections -o "$flash_test_out/uart-bound.elf" \
    tb/uartBoundProgram.c hostutil/include/UART.c -lgcc
"$flash_objcopy" -O verilog --verilog-data-width=4 \
    "$flash_test_out/uart-bound.elf" "$flash_test_out/uart-bound.hex"
vvp "$flash_test_out/cpu.vvp" +uartbound +program="$flash_test_out/uart-bound.hex"

if [[ -f cmake-build-debug/helloworld.bin && -f cmake-build-debug/helloworld_flash.bin ]]; then
    python3 - "$flash_test_out" <<'PYBOOT'
from pathlib import Path
import sys
out=Path(sys.argv[1])
uart=Path('cmake-build-debug/helloworld.bin').read_bytes().ljust(16384,b'\0')
const=Path('cmake-build-debug/helloworld_flash.bin').read_bytes().ljust(16384,b'\xff')
(out/'boot.hex').write_text('\n'.join(f'{int.from_bytes(uart[i:i+4], "little"):08x}' for i in range(0,16384,4))+'\n')
(out/'constants.hex').write_text('\n'.join(f'{b:02x}' for b in const)+'\n')
PYBOOT
    firmware_stamp=$(python3 -c 'import pathlib,re; print(re.search(r"\d{8}_\d{6}", pathlib.Path("cmake-build-debug/generated/FirmwareVersion.h").read_text())[0])')
    vvp "$flash_test_out/cpu.vvp" +boot +bootonly +blank +version="$firmware_stamp" +program="$flash_test_out/boot.hex"
    vvp "$flash_test_out/cpu.vvp" +boot +version="$firmware_stamp" +program="$flash_test_out/boot.hex" +flash="$flash_test_out/constants.hex"
    vvp "$flash_test_out/cpu.vvp" +boot +version="$firmware_stamp" +badconst +program="$flash_test_out/boot.hex" +flash="$flash_test_out/constants.hex"
    vvp "$flash_test_out/cpu.vvp" +boot +version="$firmware_stamp" +blank +program="$flash_test_out/boot.hex"
    vvp "$flash_test_out/cpu.vvp" +boot +version="$firmware_stamp" +blank +cachefault +program="$flash_test_out/boot.hex"
else
    echo "SKIP: compiled startup test (build firmware first)"
fi
