load_package sta
lassign $argv project
project_open $project
create_timing_netlist
read_sdc
set_time_format -unit ns -decimal_places 3
set limit [expr {max(2, [get_collection_size [get_registers *]])}]
set index 0
foreach_in_collection corner [get_available_operating_conditions] {
    set name [get_operating_conditions_info -display_name $corner]
    set_operating_conditions $corner
    update_timing_netlist
    # The detailed summary groups latest/earliest lane rows by the original SDC assignment.
    report_max_skew -detail path_only -npaths $limit -file "${project}.skew-${index}.rpt"
    puts "RTL_CHECK_SKEW\t$index\t$name"
    incr index
}
delete_timing_netlist
project_close
