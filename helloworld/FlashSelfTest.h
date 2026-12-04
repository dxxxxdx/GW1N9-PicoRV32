#ifndef GW1NR9_FLASH_SELF_TEST_H
#define GW1NR9_FLASH_SELF_TEST_H

/* The UART hardware tests require no preloaded Flash content. Returns 1/0 for
 * passed/failed tests when screen assets are available; -1 means skip the
 * screen demo (missing assets or unsafe hardware state). Missing assets alone
 * do not fail the hardware tests; the UART summary reports their result. */
int FlashSelfTest_Run(void);
void FlashSelfTest_BootFailure(void);

#endif
