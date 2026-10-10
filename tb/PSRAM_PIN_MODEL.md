# PSRAM pin-model regression diagnosis

The tests added here separate logical transaction delivery from physical
clocking. The subsequent PLL correction changed only the static duty setting;
the user then confirmed both CR0 reads, CPU-mailbox read/write, GPU rectangle
readback, and HDMI display on the board.

The historical `legacy/tests/tb_psramKnownGoodPin.v` runs the board-passing
`ee59a92` one-word PHY against
`psramPinModel.v`; its CR0 setup and write/read pass. The same model connected
to today's complete `psramSubsystem` in `tb_psramSubsystemDevice.v` passes
both die's direct CR0 reads, a CPU-mailbox write/read, and a GPU write/read.
Thus the slot, BSRAM rings, engine, switcher, and PHY can exchange data under
ideal 80 MHz / 50%-duty pin clocks. This does **not** prove that the actual
embedded PSRAM accepts the board waveform.

The vendor rPLL simulation in `tb_psramPllDuty.v` exposes a separate, concrete
configuration error. The later static PLL sets `PSDA_SEL="0101"` and
`DUTYDA_SEL="1101"`, with a comment claiming 50% duty. In static mode the
Gowin simulation model interprets `DUTYDA_SEL=13` as a 13/16 high interval:

| PLL configuration | CK high | CK low |
| --- | ---: | ---: |
| Earlier static phase 5, duty 13 | 10.156 ns | 2.344 ns |
| Corrected project static phase 5, duty 8 | 6.250 ns | 6.250 ns |
| Board-passing dynamic phase 5, duty input 13 | 6.250 ns | 6.250 ns |

The W955D8MBYA read-timing table specifies both CK high and CK low widths
between 0.45 and 0.55 times the clock period. At 80 MHz, the allowed range is
5.625–6.875 ns. The earlier static CK therefore violated the low width
requirement by 3.281 ns in the vendor simulation. The configuration change
predates the FIFO rewrite, consistent with the failed pre-FIFO direct-readback
board test. The project now uses static `DUTYDA_SEL="1000"`, and the test
instantiates the real `Gowin_rPLL` wrapper so a regression fails. This is a
confirmed cause of the board's all-`0xDEAD` reads by a single-parameter
change and a successful board retest. The corrected static CK rise remains 3.906 ns after
the PHY clock, identical in the vendor model to the board-passing dynamic
phase-5 setting.

The installed Gowin generic `prim_sim.v` ODDR/IDDR timing shells do not pass
the already board-proven one-word pin-write timing, so the full-system tests
use `psramLogicPrimitives.v` for logically consistent DDR and block-RAM
behavior. The duty test uses Gowin's actual rPLL simulation model. Neither
simulation captures package skew, analog eye width, or actual silicon PLL
behavior. The SDC also has no PSRAM I/O delay constraints and does not
describe the generated CK waveform duty cycle, so a clean internal STA report
does not refute this finding.

Relevant source documents:

- Gowin Clock User Guide UG286: https://cdn.gowinsemi.com.cn/UG286E.pdf
- Winbond W955D8MBYA datasheet, Read Transactions Table 14:
  https://www.mouser.com/datasheet/2/949/W955D8MBYA_85C_PKG_datasheet_A01-001_20190605-1760391.pdf

From `GW1NR9_rv32`, use Icarus Verilog with `-g2012 -I .`. Compile
`legacy/tests/tb_psramKnownGoodPin.v`, `psramPinModel.v`,
`psramLogicPrimitives.v`, and the local-only
`PSRAMReadTest/KnownGood8MiB/rv32/busMember/psramPhy.v` for the historical
baseline. This snapshot is intentionally not tracked in Git.
Compile `tb_psramSubsystemDevice.v`, both models, and all current
`rv32/PSRAM/*.v` files for the full system. Compile `tb_psramPllDuty.v` with
`rv32/gowin_rpll.v` and the installed Gowin `simlib/gw1n/prim_sim.v` for the
duty measurement.
