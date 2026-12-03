# Reproducible Gowin build for GW1NR-LV9QN88PC6/I5.
# Run with: gw_sh build_fpga.tcl

set project_dir [file dirname [file normalize [info script]]]

# Gowin IDE 1.9.11 会在源文件改名或工程清单变化后继续复用 impl 里的旧
# rtl_parser_arg/netlist，导致“新源码 + 旧硬件”的假构建。impl 只包含被
# .gitignore 排除的生成物；命令行构建始终从干净目录开始，确保 gprj 当前
# 列出的每个 RTL 文件都重新解析、综合和布局布线。
set impl_dir [file join $project_dir impl]
if {[file exists $impl_dir]} {
    file delete -force $impl_dir
}

open_project [file join $project_dir GW1NR9_rv32.gprj]

set_option -synthesis_tool gowinsynthesis
set_option -output_base_name GW1NR9_rv32
set_option -verilog_std v2001
set_option -gen_text_timing_rpt 1
set_option -print_all_synthesis_warning 1
set_option -timing_driven 1
# Higher-effort placement/routing is needed because the design runs 80 MHz
# PSRAM and 126.667 MHz OSER clocks concurrently.
set_option -place_option 2
# 策略2在当前完整设计上通过80 MHz内部STA；策略1仍有setup违例。
set_option -route_option 2

# irq_n is on the package's multiplexed SSPI pin 56.
set_option -use_sspi_as_gpio 1

run all

# 成功构建后按北京时间归档，保留历史位流。
set delivery_dir [file join $project_dir tools outputs]
file mkdir $delivery_dir
set delivery_stamp [clock format [clock seconds] -format "%Y%m%d_%H%M%S" -timezone ":Asia/Shanghai"]
set delivery_path [file join $delivery_dir "GW1NR9_rv32_${delivery_stamp}.fs"]
set delivery_index 0
while {[file exists $delivery_path]} {
    incr delivery_index
    set delivery_path [file join $delivery_dir "GW1NR9_rv32_${delivery_stamp}_${delivery_index}.fs"]
}
file copy [file join $impl_dir pnr GW1NR9_rv32.fs] $delivery_path
puts "Bitstream exported: $delivery_path"

run close
exit
