#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
regression_out=$(mktemp -d)
echo "Icarus output: $regression_out"

run_tb() {
    local top=$1
    shift
    iverilog -g2012 -I . -s "$top" -o "$regression_out/$top.vvp" "$@"
    vvp "$regression_out/$top.vvp"
}

run_tb tb_busManager tb/tb_busManager.v rv32/busMember/busManager.v
run_tb tb_UARTTX_MMIO tb/tb_UARTTX_MMIO.v \
    rv32/busMember/UARTRX.v rv32/busMember/UARTTX.v \
    rv32/busMember/UARTTX_MMIO.v
run_tb tb_psramPhy tb/tb_psramPhy.v rv32/PSRAM/psramPhy.v
run_tb tb_psramSwitcher tb/tb_psramSwitcher.v rv32/PSRAM/psramSwitcher.v
run_tb tb_rectangleGpu tb/tb_rectangleGpu.v rv32/GPU/rectangleGpu.v
run_tb tb_gpuFontMemory tb/tb_gpuFontMemory.v tb/gowinSdpbModel.v \
    rv32/GPU/gpuFontMemory.v
run_tb tb_gpuAssets tb/tb_gpuAssets.v tb/gowinSdpbModel.v \
    tb/psramPinModel.v tb/psramLogicPrimitives.v rv32/GPU/*.v rv32/PSRAM/*.v
run_tb tb_psramHdmiReader tb/tb_psramHdmiReader.v tb/gowinSdpbModel.v \
    rv32/HDMI/psramHdmiReader.v
run_tb tb_hdmiTx tb/tb_hdmiTx.v rv32/HDMI/hdmiTx.v \
    rv32/HDMI/hdmiTmdsEncoder.v
run_tb tb_psramBackFabric tb/tb_psramBackFabric.v \
    tb/psramLogicPrimitives.v rv32/PSRAM/*.v
run_tb tb_psramSubsystemUplink tb/tb_psramSubsystemUplink.v \
    tb/psramLogicPrimitives.v rv32/PSRAM/*.v
run_tb tb_psramSubsystemDevice tb/tb_psramSubsystemDevice.v \
    tb/psramPinModel.v tb/psramLogicPrimitives.v rv32/PSRAM/*.v

if [[ $# -gt 0 ]]; then
    gowin_simlib=$1
    if [[ ! -f $gowin_simlib ]]; then
        echo "Gowin simulation library not found: $gowin_simlib" >&2
        exit 1
    fi
    run_tb tb_psramPllDuty tb/tb_psramPllDuty.v rv32/gowin_rpll.v \
        "$gowin_simlib"
else
    echo "SKIP: tb_psramPllDuty (pass Gowin simlib/gw1n/prim_sim.v as argument)"
fi
