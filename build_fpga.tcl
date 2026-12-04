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
# Use the timing-oriented router and prioritize the faster clock networks.
set_option -route_option 1
set_option -clock_route_order 1

# irq_n is on the package's multiplexed SSPI pin 56.
set_option -use_sspi_as_gpio 1
set_option -use_mspi_as_gpio 1

run all

# Do not publish a bitstream whose constrained internal timing failed.
puts [exec python3 [file join $project_dir tools check_timing.py] [file join $impl_dir pnr GW1NR9_rv32_tr_content.html]]

# 成功构建后按北京时间归档，保留历史位流。
set delivery_dir [file join $project_dir tools outputs]
file mkdir $delivery_dir
set env(TZ) "Asia/Shanghai"
set delivery_stamp [exec date +%Y%m%d_%H%M%S]
set delivery_path [file join $delivery_dir "GW1NR9_rv32_${delivery_stamp}.fs"]
set delivery_index 0
while {[file exists $delivery_path]} {
    incr delivery_index
    set delivery_path [file join $delivery_dir "GW1NR9_rv32_${delivery_stamp}_${delivery_index}.fs"]
}
file copy [file join $impl_dir pnr GW1NR9_rv32.fs] $delivery_path
puts "Bitstream exported: $delivery_path"

# Keep raw images and reports from this exact PnR run beside the bitstream.
set delivery_stem [file rootname $delivery_path]
foreach extension {bin binx} {
    set raw_file [file join $impl_dir pnr "GW1NR9_rv32.$extension"]
    if {[file exists $raw_file]} { file copy $raw_file "${delivery_stem}.$extension" }
}
set report_dir "${delivery_stem}_reports"
file mkdir [file join $report_dir pnr]
foreach report [glob -nocomplain [file join $impl_dir pnr *]] {
    if {[file isfile $report] && [file extension $report] ni {.fs .bin .binx}} {
        file copy $report [file join $report_dir pnr [file tail $report]]
    }
}
if {[file exists [file join $impl_dir temp]]} {
    file mkdir [file join $report_dir temp]
    foreach asset [glob -nocomplain [file join $impl_dir temp *.css] [file join $impl_dir temp *.js]] {
        file copy $asset [file join $report_dir temp [file tail $asset]]
    }
}
puts "Matching reports exported: $report_dir"

run close
exit
