if(NOT DEFINED OUTPUT_DIR)
    message(FATAL_ERROR "OUTPUT_DIR is required")
endif()
set(ENV{TZ} "Asia/Shanghai")
string(TIMESTAMP firmware_stamp "%Y%m%d_%H%M%S")
# Keep the embedded version unique even when two small builds finish in a second.
while(DEFINED DELIVERY_DIR AND EXISTS "${DELIVERY_DIR}/helloworld_${firmware_stamp}.bin")
    execute_process(COMMAND "${CMAKE_COMMAND}" -E sleep 1)
    string(TIMESTAMP firmware_stamp "%Y%m%d_%H%M%S")
endwhile()
file(MAKE_DIRECTORY "${OUTPUT_DIR}")
file(WRITE "${OUTPUT_DIR}/FirmwareVersion.h"
    "/* Generated on each firmware build; do not edit. */\n"
    "#define FIRMWARE_VERSION \"${firmware_stamp}\"\n")

# Generate the early assembly banner from one complete string. Each character
# becomes an instruction immediate, so startup needs neither data RAM nor a
# string stored in .rodata. Use the same stamp as all subsequent C log lines.
set(boot_banner "[FW ${firmware_stamp}] Welcome to GW1NR9 RISC-V\r\n")
string(HEX "${boot_banner}" boot_banner_hex)
string(LENGTH "${boot_banner_hex}" boot_banner_hex_length)
math(EXPR boot_banner_last_byte "${boot_banner_hex_length} - 2")
set(boot_macro "/* Generated early UART banner; no stack or data-memory reads. */\n.macro BOOT_BANNER\n")
foreach(boot_byte_index RANGE 0 ${boot_banner_last_byte} 2)
    string(SUBSTRING "${boot_banner_hex}" ${boot_byte_index} 2 boot_byte)
    string(APPEND boot_macro "    BOOT_BYTE 0x${boot_byte}\n")
endforeach()
string(APPEND boot_macro ".endm\n")
file(WRITE "${OUTPUT_DIR}/FirmwareBoot.inc" "${boot_macro}")

file(WRITE "${OUTPUT_DIR}/FirmwareVersion.cmake"
    "set(FIRMWARE_BUILD_STAMP \"${firmware_stamp}\")\n")
