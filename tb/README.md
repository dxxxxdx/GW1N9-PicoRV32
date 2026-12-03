# Current RTL regressions

From `GW1NR9_rv32`, run `bash tb/run_current.sh` to compile and execute
the current unit and full PSRAM/GPU/HDMI tests with Icarus Verilog. To add
the rPLL duty/phase test, pass the vendor model path:

```bash
bash tb/run_current.sh /path/to/Gowin/IDE/simlib/gw1n/prim_sim.v
```

The full `tb_psramSubsystemDevice` test connects the CPU mailbox, 8-slot
transaction rings, GPU producer, switcher, two PHYs, and two pin-level PSRAM
models. The separate `tb_psramPllDuty` test uses the **vendor** rPLL model;
the other full-pin tests use simplified logical DDR/BSRAM shells. See
`PSRAM_PIN_MODEL.md` for the distinction and the board-confirmed PLL fault.

Historical tests that require an old RTL snapshot, plus the obsolete UART
`hi` top-level test, are under `legacy/tests/` and are deliberately excluded
from this script. Historical `PSRAMReadTest/` board snapshots are kept locally
and ignored by Git; the current regression does not depend on them.

`tb_gpuAssets` covers the four asset BSRAMs, GPU tile/ASCII rendering and real
TX/RX rings through the two pin-level PSRAM responders. It checks per-tile
palettes, transparency, RGXB5515, clipping, source bounds, submit timeout
recovery and execution-error reporting. `bash tb/run_gpu_library.sh` separately
checks C-library MMIO writes, record layout, source validation and busy rejection
on Linux using a mapped MMIO test region. These tests do not flash the board.
