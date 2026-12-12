set rtl_source_write {}
set rtl_source_pending {}

proc rtl_source_install {file instance write completion target checks} {
    global rtl_event_marker rtl_event_sequence rtl_event_slot rtl_event_tick rtl_source_order rtl_source_names rtl_source_bindings
    set rtl_source_order {}
    set rtl_source_bindings {}
    if {[catch {
        set rtl_source_names {}
        dict lappend points $write [list write]
        dict lappend points $completion [list drive]
        set names [list $target]
        foreach check $checks {
            lassign $check line id expected actual latch
            lappend names $expected {*}$actual
            lappend rtl_source_order $id
            dict lappend points $line [list assertion $id $expected $actual $latch]
        }
        set childInstances {}
        foreach entry [find instances -recursive "$instance/*"] {
            lappend childInstances [lindex $entry 0]
        }
        # A debugger handle can alias a task-local write to the module signal.
        # Keep the compiled storage declarations as a separate identity check.
        foreach path [lsort -unique [find signals -recursive "$instance/*"]] {
            set name [file tail $path]
            if {$name ni $names} {continue}
            set insideDut 0
            foreach child $childInstances {
                if {[string first "$child/" $path] == 0} {set insideDut 1; break}
            }
            if {!$insideDut} {dict lappend rtl_source_names $name $path}
        }
        dict for {line phases} $points {
            set action [list rtl_source_break $file $instance $line $phases $target]
            bp $file $line -inst $instance "$action; run -continue"
            if {[lindex [bp -query $file $line] 0] ne "1"} {error "No source breakpoint at $file line $line."}
        }
    } message]} {
        rtl_event_fail "ModelSim could not bind original source: $message"
        return
    }
    foreach point [list @drive {*}$rtl_source_order] {
        set rtl_event_sequence($point) 0
        set rtl_event_slot($point) 0
        set rtl_event_tick($point) -1
        puts "$rtl_event_marker|$point|armed"
    }
}

proc rtl_source_matches {name path frame} {
    global rtl_source_names rtl_source_bindings
    # A compiled module signal has the same binding at this exact source
    # instruction and caller stack on each hit. Sample its value afresh.
    set key [list $name $path $frame]
    if {[dict exists $rtl_source_bindings $key]} {return 1}
    if {![dict exists $rtl_source_names $name] || [dict get $rtl_source_names $name] ne [list $path]} {return 0}
    set address [examine -handle $name]
    if {![regexp {^0x[0-9a-fA-F]+$} $address] || $address ne [examine -handle $path]} {return 0}
    dict set rtl_source_bindings $key 1
    return 1
}

proc rtl_source_break {file instance line phases target} {
    global now rtl_event_failed rtl_event_sites rtl_source_write rtl_source_pending rtl_source_names
    global rtl_source_order rtl_source_next
    if {$rtl_event_failed} {return}
    if {[catch {
        set frames [split [string trimright [stack tb] "\n"] "\n"]
        set scope [environment]
        if {[stack level] != 0 || [string first "sim:$instance/" "$scope/"] != 0 ||
            ![regexp {^\s*(.+?)\s+([0-9]+)\s+line\s+\[address [^\]]+\]\s+(.+)$} [lindex $frames 0] -> source at frame] ||
            $at != $line || [file tail $source] ne [file tail $file]} {
            error "The active ModelSim source frame did not match $file line $line."
        }
        set context [list $scope $frame [lrange $frames 1 end]]
        set bindingFrame [list $scope $frames]
        foreach point $phases {
            lassign $point phase id expected actual latch
            switch -- $phase {
                write {
                    if {$rtl_source_write ne {} || $rtl_source_pending ne {}} {error "Overlapping ModelSim source drives."}
                    if {![rtl_source_matches $target "$instance/$target" $bindingFrame]} {
                        error "Original drive '$target' does not resolve to selected input '$instance/$target'."
                    }
                    set rtl_source_write [list $now $context]
                }
                drive {
                    if {$rtl_source_write ne [list $now $context]} {
                        error "The drive did not complete its original write in the same task call."
                    }
                    set rtl_source_write {}
                    set rtl_source_pending $context
                    set rtl_source_next 0
                    set inputs [lindex $rtl_event_sites(@drive) 1]
                    rtl_event_sample @drive [examine -radix binary {*}$inputs]
                }
                assertion {
                    if {$rtl_source_pending ne $context} {
                        error "The original assertion has no preceding drive in the same task call."
                    }
                    set next [lindex $rtl_source_order $rtl_source_next]
                    if {$id ne $next} {error "Original assertion '$id' interrupted the drive before '$next'."}
                    set outputs {}
                    foreach name $actual {
                        set path "$instance/$name"
                        if {![rtl_source_matches $name $path $bindingFrame]} {
                            error "Original assertion operand '$name' does not resolve to selected output '$path'."
                        }
                        lappend outputs $path
                    }
                    if {![dict exists $rtl_source_names $expected] || [llength [dict get $rtl_source_names $expected]] != 1} {
                        error "Original expected operand '$expected' has no unique testbench declaration."
                    }
                    set values [examine -radix binary {*}$outputs $expected]
                    if {[llength $values] != [llength $outputs] + 1} {
                        error "ModelSim did not return all of the original comparison operands."
                    }
                    set width 0
                    foreach value [lrange $values 0 end-1] {incr width [string length $value]}
                    set bits [lindex $values end]
                    if {![regexp {^[01xXzZ]+$} $bits] || [string length $bits] != $width} {
                        error "Original expected operand '$expected' is unavailable or has a different packed width."
                    }
                    change $latch 2#$bits
                    rtl_event_sample $id $values
                    incr rtl_source_next
                    if {$rtl_source_next == [llength $rtl_source_order]} {set rtl_source_pending {}}
                }
            }
        }
    } message]} {rtl_event_fail "ModelSim source at tick $now: $message"}
}

proc rtl_source_finish {} {
    global rtl_event_marker rtl_event_failed rtl_event_sequence rtl_source_write rtl_source_pending rtl_source_order
    if {$rtl_event_failed} {return}
    if {$rtl_source_write ne {} || $rtl_source_pending ne {}} {
        rtl_event_fail "The ModelSim replay ended with an unmatched original drive."
        return
    }
    set counts {}
    foreach point [list @drive {*}$rtl_source_order] {lappend counts $rtl_event_sequence($point)}
    puts [format {%s_SOURCE_END|%s} $rtl_event_marker [join $counts |]]
}
