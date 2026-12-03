#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
c_test_dir=$(mktemp -d)
trap 'rm -rf "$c_test_dir"' EXIT
cc -std=c11 -O2 -Wall -Wextra -Werror -I hostutil/include \
    tb/test_gpu_library.c hostutil/include/GPU.c hostutil/include/GPU_Font.c \
    -o "$c_test_dir/test_gpu_library"
"$c_test_dir/test_gpu_library"
