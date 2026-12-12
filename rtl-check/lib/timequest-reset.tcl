# Query each literal fitted register pair separately. A single worst path
# across a set of endpoints cannot establish coverage of every reset pin.
load_package sta

proc reset_read_pairs {fileName} {
    set f [open $fileName r]
    fconfigure $f -encoding utf-8
    set pairs {}
    while {[gets $f line] >= 0} {
        set pair [split $line "\t"]
        if {[llength $pair] != 3} {error "Expected reset source, sink and clock"}
        foreach name $pair {
            if {$name eq "" || $name ne [string trim $name] || [regexp {[\x00-\x1f;*?]} $name]} {
                error "Expected a literal register or clock name"
            }
        }
        lappend pairs $pair
    }
    close $f
    if {![llength $pairs]} {error "No reset paths requested"}
    return $pairs
}

proc reset_inventory {fileName pairs} {
    set f [open $fileName w]
    fconfigure $f -encoding utf-8
    puts $f "index\tregister"
    set count 0
    set nodes [dict create]
    foreach pair $pairs {
        foreach name [lrange $pair 0 1] {
            if {[dict exists $nodes $name]} continue
            # Names are data; never evaluate the input as a Tcl script.
            set matches [get_registers -no_duplicates -nowarn [list $name]]
            set n [get_collection_size $matches]
            if {$n > 1} {error "Non-unique register lookup for $name"}
            dict set nodes $name ""
            foreach_in_collection obj $matches {
                set actual [get_node_info -name $obj]
                if {$actual eq $name} {
                    dict set nodes $name $matches
                    puts $f "$count\t$actual"
                    incr count
                }
            }
        }
    }
    close $f
    puts "RTL_CHECK_RESET_REGISTERS\t$count"
    return $nodes
}

proc reset_query {options report from to clock check} {
    # Two matches suffice to disprove uniqueness, including multiple clocks.
    set result [get_timing_paths {*}$options]
    set count [get_collection_size $result]
    set records {}
    foreach_in_collection p $result {
        if {[get_path_info -type $p] ne $check ||
            [get_node_info -name [get_path_info -from $p]] ne $from ||
            [get_node_info -name [get_path_info -to $p]] ne $to} {
            error "TimeQuest returned a different reset path for $report"
        }
        set launch [get_clock_info -name [get_path_info -from_clock $p]]
        set latch [get_clock_info -name [get_path_info -to_clock $p]]
        if {$launch ne $clock || $latch ne $clock} {error "Unexpected path clocks in $report"}
        lappend records [list $launch $latch [get_path_info -slack $p] [get_path_info -clock_relationship $p]]
    }
    set native [report_timing {*}$options -file $report]
    if {[lindex $native 0] != $count || $count != [llength $records]} {
        error "Inconsistent TimeQuest path counts for $report"
    }
    if {$count && [lindex $native 1] != [lindex $records 0 2]} {
        error "Inconsistent TimeQuest worst slack for $report"
    }
    return $records
}

proc reset_check {prefix check pair nodes} {
    lassign $pair from to clock
    set src [dict get $nodes $from]
    set dst [dict get $nodes $to]
    if {$src eq "" || $dst eq ""} {return [list missing_endpoint $from $to - - - - -]}
    # Multiple clocks can share one physical pin. Query each requested clock
    # specifically so unrelated timed paths cannot hide an SDC exception.
    set clk [get_clocks -nowarn [list $clock]]
    if {[get_collection_size $clk] != 1} {error "Cannot resolve unique reset clock $clock"}
    foreach_in_collection c $clk {
        if {[get_clock_info -name $c] ne $clock} {error "Unexpected clock match for $clock"}
    }
    set options [list -$check -from $src -to $dst -from_clock $clk -to_clock $clk -npaths 2 -nworst 2 -detail full_path]
    set normal "$prefix-$check-timed.rpt"
    set excluded "$prefix-$check-false_path.rpt"
    set timed [reset_query $options $normal $from $to $clock $check]
    lappend options -false_path
    set cut [reset_query $options $excluded $from $to $clock $check]
    set total [expr {[llength $timed] + [llength $cut]}]
    if {$total != 1} {
        set reason [expr {$total ? "ambiguous" : "untimed"}]
        return [list $reason $from $to - - - - $normal]
    }
    if {[llength $timed]} {
        return [list timed $from $to {*}[lindex $timed 0] $normal]
    }
    # Native false-path slack is diagnostic only. Never count it as timed.
    return [list false_path $from $to {*}[lindex $cut 0] $excluded]
}

proc reset_collect {project} {
    set pairs [reset_read_pairs "$project.reset.tsv"]
    project_open $project
    create_timing_netlist
    read_sdc
    set_time_format -unit ns -decimal_places 3
    set nodes [reset_inventory "$project.reset-registers.tsv" $pairs]
    set f [open "$project.reset-results.tsv" w]
    fconfigure $f -encoding utf-8
    puts $f "cornerId\tcorner\tpathId\tcheck\tkind\tfrom\tto\tlaunchClock\tlatchClock\tslackNs\trelationshipNs\treport"
    set index 0
    set rows 0
    foreach_in_collection corner [get_available_operating_conditions] {
        set name [get_operating_conditions_info -display_name $corner]
        set_operating_conditions $corner
        update_timing_netlist
        set pathId 0
        foreach pair $pairs {
            foreach check {recovery removal} {
                set entry [reset_check "$project.reset-$index-$pathId" $check $pair $nodes]
                puts $f [join [list $index $name $pathId $check {*}$entry] "\t"]
                incr rows
            }
            incr pathId
        }
        puts "RTL_CHECK_RESET\t$index\t$name"
        incr index
    }
    close $f
    if {!$index} {error "No operating conditions available for reset analysis"}
    delete_timing_netlist
    project_close
    puts "RTL_CHECK_RESET_DONE\t$index\t[llength $pairs]\t$rows"
}
reset_collect [lindex $argv 0]
