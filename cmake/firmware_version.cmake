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
file(WRITE "${OUTPUT_DIR}/FirmwareVersion.cmake"
    "set(FIRMWARE_BUILD_STAMP \"${firmware_stamp}\")\n")
