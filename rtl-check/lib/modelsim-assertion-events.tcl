set rtl_event_failed 0
set rtl_event_pending {}
set rtl_event_startup_pins {}
set rtl_event_startup_complete 0

proc rtl_event_fail {message} {
    global rtl_event_marker rtl_event_failed
    set rtl_event_failed 1
    puts "${rtl_event_marker}_ERROR|$message"
}

proc rtl_event_register {id file instance trigger completion write origin destination} {
    global rtl_event_points rtl_event_sequence rtl_event_slot rtl_event_tick
    global rtl_event_destinations
    set phase assertion
    if {$write != 0} {
        lappend rtl_event_points([list $file $write]) [list $id $instance write $origin]
        set rtl_event_destinations($origin) $destination
        set phase drive
    }
    lappend rtl_event_points([list $file $trigger]) [list $id $instance trigger $origin]
    lappend rtl_event_points([list $file $completion]) [list $id $instance $phase $origin]
    set rtl_event_sequence($id) 0
    set rtl_event_slot($id) 0
    set rtl_event_tick($id) -1
}

proc rtl_event_register_capture {id file instance line} {
    global rtl_event_points rtl_event_sequence rtl_event_slot rtl_event_tick
    lappend rtl_event_points([list $file $line]) [list $id $instance process 0]
    set rtl_event_sequence($id) 0
    set rtl_event_slot($id) 0
    set rtl_event_tick($id) -1
}

proc rtl_event_connected_pin {signal candidates} {
    if {$signal in $candidates} {return $signal}
    set whole {}
    set bits [dict create]
    foreach row [split [find connections "sim:$signal"] "\n"] {
        if {![regexp {^\s*(?:input|output|inout)\s*:\s*(/\S+)\s*$} $row -> pin]} {continue}
        if {$pin in $candidates} {
            lappend whole $pin
        } elseif {[regexp {^(.+)\[(-?[0-9]+)\]$} $pin -> bus index] && $bus in $candidates} {
            dict lappend bits $bus $index
        }
    }
    set width [string length [examine -radix binary $signal]]
    set matches {}
    foreach pin $candidates {
        if {$pin ni $whole && (![dict exists $bits $pin] || [llength [lsort -unique [dict get $bits $pin]]] != $width)} {continue}
        if {[string length [examine -radix binary $pin]] == $width} {lappend matches $pin}
    }
    if {[llength $matches] != 1} {error "Signal '$signal' requires one directly connected DUT port of the same width."}
    return [lindex $matches 0]
}

proc rtl_event_bind_capture {id} {
    global rtl_event_captures rtl_event_sites rtl_event_marker rtl_waits
    lassign $rtl_event_captures($id) instance clock selected outputs
    set inputs [lsort -unique [concat [find signals -in "$instance/*"] [find signals -inout "$instance/*"]]]
    if {$clock ni $inputs} {error "Clock '$clock' is not a DUT input port."}
    set reads {}
    set connected {}
    foreach signal $selected {
        set port [rtl_event_connected_pin $signal $inputs]
        lappend reads $port
        dict set connected $signal $port
        puts "${rtl_event_marker}_PORT|$id|input|$signal|$port"
    }
    lassign $rtl_event_sites($id) counter original lanes
    if {[info exists rtl_waits($id)]} {
        rtl_wait_bind $id $connected
        lappend reads {*}[dict get $rtl_waits($id) registers]
    }
    set rtl_event_sites($id) [list $counter $reads $lanes]
    set ports [find signals -out "$instance/*"]
    foreach signal $outputs {
        set port [rtl_event_connected_pin $signal $ports]
        puts "${rtl_event_marker}_PORT|$id|output|$signal|$port"
        puts "${rtl_event_marker}_OUTPUT|$id|$signal|begin"
        find drivers -possible -noclip $port
        puts "${rtl_event_marker}_OUTPUT|$id|$signal|end"
    }
}

proc rtl_event_install {} {
    global rtl_event_marker rtl_event_sites rtl_event_points rtl_event_paths rtl_event_captures rtl_event_startup_pins
    if {[catch {
        foreach id [array names rtl_event_captures] {rtl_event_bind_capture $id}
        foreach key [lsort [array names rtl_event_points]] {
            lassign $key file line
            set points $rtl_event_points($key)
            set filters {}
            foreach instance [lsort -unique -index 1 $points] {lappend filters -inst [lindex $instance 1]}
            # ModelSim keeps one breakpoint per source line. Continue from its
            # action to avoid counting an intentional batch stop as an error.
            bp $file $line -appendinst {*}$filters "[list rtl_event_dispatch $points]; run -continue"
            set bound [bp -query $file $line]
            if {[lindex $bound 0] ne "1"} {error "No compiled breakpoint at $file line $line."}
        }
        add list {*}[dict values $rtl_event_paths] {*}[lsort -unique $rtl_event_startup_pins]
    } message]} {
        rtl_event_fail "ModelSim could not set event breakpoints: $message"
        return
    }
    foreach id [array names rtl_event_sites] {puts "$rtl_event_marker|$id|armed"}
}

proc rtl_event_finish_startup {} {
    global now rtl_event_failed rtl_event_paths rtl_event_startup_list rtl_event_startup_pins
    global rtl_event_startup_complete
    if {$rtl_event_failed || $rtl_event_startup_complete} {return}
    if {[catch {
        write list -events $rtl_event_startup_list
        if {$now != 0} {
            # The first later breakpoint proves that all startup delta cycles have run.
            set input [open $rtl_event_startup_list r]
            set startup {}
            try {
                while {[gets $input line] >= 0} {
                    if {[regexp {^@([0-9]+)\s+\+[0-9]+\s*$} $line -> tick] && $tick != 0} {break}
                    lappend startup $line
                }
            } finally {close $input}
            set output [open $rtl_event_startup_list w]
            try {puts $output [join $startup "\n"]} finally {close $output}
        }
        delete list {*}[dict values $rtl_event_paths] {*}[lsort -unique $rtl_event_startup_pins]
        set rtl_event_startup_complete 1
    } message]} {rtl_event_fail "Could not close the ModelSim startup event list: $message"}
}

proc rtl_event_startup_count {id} {
    global rtl_event_paths rtl_event_startup_list
    write list -events $rtl_event_startup_list
    set path [dict get $rtl_event_paths $id]
    set count 0
    set file [open $rtl_event_startup_list r]
    while {[gets $file line] >= 0} {
        if {$line ne $path && [string trimright $line " \t"] eq $path} {incr count}
    }
    close $file
    return $count
}

proc rtl_event_log_startup_wave {signals} {
    global rtl_event_paths rtl_event_marker
    set events [dict values $rtl_event_paths]
    set data {}
    foreach signal $signals {
        if {$signal in $events} {continue}
        lappend data $signal
        puts "${rtl_event_marker}_WLF|$signal|[examine -radix binary $signal]"
    }
    log {*}$data
}

proc rtl_event_dispatch {points} {
    global rtl_event_destinations
    set scope [environment]
    set selected [dict create]
    set best 0
    foreach point $points {
        lassign $point id instance phase origin
        set length [string length $instance]
        if {[string first "sim:$instance/" "$scope/"] != 0 || $length < $best} {continue}
        if {$length > $best} {
            set best $length
            set selected [dict create]
        }
        if {$phase ni {process wait} && [dict exists $selected $phase]} {
            rtl_event_fail "ModelSim event breakpoints share an ambiguous $phase statement in '$scope'."
            return
        }
        dict lappend selected $phase [list $id $origin]
    }
    if {$selected eq {}} {rtl_event_fail "ModelSim event breakpoint has no configured instance in '$scope'."; return}
    set context {}
    if {[info exists rtl_event_destinations]} {
        # Omit the current PC, retaining the process and the real caller frames.
        set caller [lrange [split [string trimright [stack tb] "\n"] "\n"] 1 end]
        set context [binary encode base64 [encoding convertto utf-8 [list $scope $caller]]]
    }
    # The line after a drive can also be the first breakpoint of a check.
    foreach phase {assertion drive wait process write trigger} {
        if {![dict exists $selected $phase]} {continue}
        foreach entry [dict get $selected $phase] {
            lassign $entry id origin
            rtl_event_break $id $phase $scope $context $origin
        }
    }
}

proc rtl_event_sample {id {values {}}} {
    global now rtl_event_marker rtl_event_sites rtl_event_sequence rtl_event_tick rtl_event_slot
    lassign $rtl_event_sites($id) counter signals lanes
    set ordinal [incr rtl_event_sequence($id)]
    if {$rtl_event_tick($id) ne $now} {set rtl_event_slot($id) 0}
    set rtl_event_tick($id) $now
    set slot [incr rtl_event_slot($id)]
    if {$values eq {}} {
        foreach signal $signals {lappend values [examine -radix binary $signal]}
    } elseif {[llength $values] != [llength $signals]} {
        error "ModelSim returned the wrong number of values for '$id'."
    }
    if {$slot <= [llength $lanes]} {
        set lane [lindex $lanes [expr {$slot - 1}]]
        change $counter 10#$ordinal
        change [lindex $lane 0] 10#$ordinal
        # change preserves mixed X/Z vectors on ModelSim versions where force broadcasts an unknown bit.
        foreach register [lrange $lane 1 end] value $values {change $register 2#$value}
    }
    puts "$rtl_event_marker|$id|$now|$ordinal|[join $values |]"
}

proc rtl_event_break {id phase scope context origin} {
    global now rtl_event_failed rtl_event_marker rtl_event_vcd
    global rtl_event_pending rtl_event_destinations rtl_event_origin rtl_event_write rtl_event_written rtl_event_captures
    global rtl_event_tick rtl_event_process_scope rtl_waits
    if {$now != 0} {rtl_event_finish_startup}
    if {$rtl_event_failed} {return}
    if {[catch {
        set current [list $id $origin $now $scope $context]
        if {$id eq "@drive"} {set destination $rtl_event_destinations($origin)}
        vcd flush
        set offset [file size $rtl_event_vcd]
        # The VCD writer folds startup changes into $dumpvars. The native list
        # still records each named event as a separate entry within the delta.
        set startup_count {}
        if {$now == 0 && $phase ni {process wait}} {set startup_count [rtl_event_startup_count $id]}
        set before {}
        set emit 1
        if {$phase in {process wait}} {
            if {$rtl_event_pending ne {} || [info exists rtl_event_write]} {error "A DUT process interrupted another bound event at tick $now."}
            set prefix "sim:[lindex $rtl_event_captures($id) 0]/"
            if {[string first $prefix $scope] != 0 ||
                ![regexp {^(#ALWAYS(?:_FF)?#[0-9]+)(?:/.*)?$} [string range $scope [string length $prefix] end] -> process]} {
                error "ModelSim breakpoint did not reach the direct DUT clock process in '$scope'."
            }
            if {[info exists rtl_event_process_scope($id)] && $rtl_event_process_scope($id) ne $process} {
                error "ModelSim capture '$id' reached different DUT processes."
            }
            set rtl_event_process_scope($id) $process
            if {$phase eq "wait"} {
                lassign [rtl_wait_header $id $offset] phase startup_count
            } elseif {[info exists rtl_waits($id)]} {
                set emit [rtl_wait_enter $id]
                if {$emit} {rtl_event_sample $id}
            } else {
                # Repeated PCs on an entry line share a single proven clock transition.
                if {$rtl_event_tick($id) eq $now} {set emit 0} else {rtl_event_sample $id}
            }
        } elseif {$phase eq "write"} {
            if {$rtl_event_pending ne {} || [info exists rtl_event_write]} {error "Overlapping ModelSim drive breakpoints at tick $now."}
            set rtl_event_write $current
            set before [examine -radix binary $destination]
        } elseif {$phase eq "trigger"} {
            if {$rtl_event_pending ne {}} {error "Overlapping ModelSim assertion breakpoints at tick $now."}
            if {$id eq "@drive"} {
                if {![info exists rtl_event_write] || $rtl_event_write ne $current} {error "Drive '$id' had no adjacent write in the same process at tick $now."}
                unset rtl_event_write
                set rtl_event_written [examine -radix binary $destination]
            } elseif {[info exists rtl_event_write]} {error "An assertion interrupted the drive at tick $now."}
            set rtl_event_pending $current
        } else {
            if {$rtl_event_pending ne $current} {error "ModelSim event '$id' had no adjacent trigger in the same process at tick $now."}
            if {$phase eq "drive" && $rtl_event_written ne [examine -radix binary $destination]} {
                error "The selected input changed while its drive event fired at tick $now."
            }
            if {$phase eq "drive" && $origin != 0} {change $rtl_event_origin 10#$origin}
            set rtl_event_pending {}
            rtl_event_sample $id
        }
        if {$emit} {puts "${rtl_event_marker}_BIND|$id|$phase|$now|$offset|$startup_count|$context|$before|$origin"}
    } message]} {rtl_event_fail "ModelSim event '$id' at tick $now: $message"}
}
