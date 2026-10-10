# Historical test benches

These benches are kept for reconstructing earlier experiments, not part of
the current FIFO/GPU regression set.

- `tb_rv32top_hi.v`: old UART-loaded 36-byte `hi` program smoke test. Its
  firmware is under `legacy/firmware/`; it does not exercise the current
  PSRAM/GPU/HDMI top.
- Locally preserved, Git-ignored `tb_psramPhyParity.v`: trace comparison
  between the pre-FIFO direct-MMIO PHY and the later PHY.
- Locally preserved, Git-ignored `tb_psramKnownGoodPin.v`: calibration against
  `ee59a92`; requires the uncommitted `PSRAMReadTest/KnownGood8MiB/` snapshot.

Current tests live under `tb/`, including the PSRAM pin model and PLL duty
regression.
