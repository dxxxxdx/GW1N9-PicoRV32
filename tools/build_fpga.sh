#!/usr/bin/env bash
set -euo pipefail
flash_project_dir=$(cd "$(dirname "$0")/.." && pwd)
flash_ide_dir=${GOWIN_IDE_DIR:-$HOME/pub/Gowin_V1.9.11.03_Education_Linux/IDE}
# Avoid mixing the desktop's newer input-method plugins with bundled Qt.
export QT_QPA_PLATFORM=offscreen QT_IM_MODULE=none QT_ACCESSIBILITY=0
export QT_QPA_PLATFORMTHEME= QT_STYLE_OVERRIDE=Fusion
export QT_PLUGIN_PATH="$flash_ide_dir/plugins/qt"
export QT_QPA_PLATFORM_PLUGIN_PATH="$flash_ide_dir/plugins/qt/platforms"
if [[ -f /usr/lib/x86_64-linux-gnu/libfreetype.so.6 ]]; then
    export LD_PRELOAD="/usr/lib/x86_64-linux-gnu/libfreetype.so.6${LD_PRELOAD:+:$LD_PRELOAD}"
fi
cd "$flash_project_dir"
"$flash_ide_dir/bin/gw_sh" build_fpga.tcl
python3 tools/check_timing.py impl/pnr/GW1NR9_rv32_tr_content.html
