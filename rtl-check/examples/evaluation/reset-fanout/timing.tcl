load_package sta
lassign $argv project case
if {$project ni {split retain} || $case ni {full cut tight}} {error "Select split/retain and full/cut/tight"}
project_open $project
create_timing_netlist
set period [expr {$case eq "tight" ? 1.0 : 20.0}]
create_clock -name source_clk -period $period [get_ports clk]
derive_clock_uncertainty
set_time_format -unit ns -decimal_places 3
set src [get_registers {release*}]
set dst [get_registers {capture*}]
set branch [get_registers {capture*1*}]
set counts [list [get_collection_size $src] [get_collection_size $dst] [get_collection_size $branch]]
if {$counts ne [list [expr {$project eq "retain" ? 2 : 1}] 2 1]} {error "Bad endpoint counts $counts"}
foreach_in_collection ff $branch {
    if {[get_node_info -name $ff] ne {capture[1]~reg0}} {error "Cut endpoint ambiguous"}
}
if {$case eq "cut"} {set_false_path -from $src -to $branch}
set dir "timing/$project-$case"
file mkdir $dir
set f [open "$dir/paths.tsv" w]
puts $f "cornerId\tcorner\tcheck\tkind\tfrom\tto\tslackNs\treport"
set index 0
foreach_in_collection cond [get_available_operating_conditions] {
    set name [get_operating_conditions_info -display_name $cond]
    set_operating_conditions $cond
    update_timing_netlist
    foreach mode {recovery removal} {
        foreach kind {timed cut} {
            if {$kind eq "cut" && $case ne "cut"} continue
            set opts [list -$mode -from $src -to $dst -npaths 20 -nworst 5]
            if {$kind eq "cut"} {lappend opts -false_path}
            set report "$dir/$index-$mode-$kind.rpt"
            report_timing {*}$opts -detail full_path -file $report
            set paths [get_timing_paths {*}$opts]
            set count [get_collection_size $paths]
            puts "RESULT $name $case $mode $kind $count"
            foreach_in_collection p $paths {
                set a [get_node_info -name [get_path_info -from $p]]
                set b [get_node_info -name [get_path_info -to $p]]
                set slack [expr {$kind eq "cut" ? "n/a" : [get_path_info -slack $p]}]
                puts $f [join [list $index $name $mode $kind $a $b $slack $report] "\t"]
            }
        }
    }
    incr index
}
close $f
delete_timing_netlist
project_close
