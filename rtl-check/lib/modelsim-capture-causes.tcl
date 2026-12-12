proc rtl_wait_register {id file instance line pins edges registers selected} {
    global rtl_event_points rtl_waits
    lappend rtl_event_points([list $file $line]) [list $id $instance wait 0]
    set rtl_waits($id) [dict create pins $pins edges $edges registers $registers selected $selected \
        phase waiting sequence 1 wakePC {} rearmPC {} startup {} cursor 0 tick 0 scopes {} codes {} \
        definitions 0 levels {X X}]
}

proc rtl_wait_bind {id connected} {
    global rtl_waits rtl_event_marker rtl_event_startup_pins
    set state $rtl_waits($id)
    lassign [dict get $state pins] clock reset
    if {[dict get $connected [dict get $state selected]] ne $reset} {
        error "The selected asynchronous input is not connected to '$reset' in the original sensitivity list."
    }
    foreach pin [list $clock $reset] {
        if {[string length [examine -radix binary $pin]] != 1} {error "Sensitivity input '$pin' must be scalar."}
    }
    lappend rtl_event_startup_pins $clock $reset
    puts "${rtl_event_marker}_CAUSE|$id|registered"
    # The leading @(...) is the process's first operation. Later arms are native backedges.
    puts "${rtl_event_marker}_CAUSE|$id|arm|1|0"
}

proc rtl_wait_change {levels changes tick role value} {
    upvar 1 $levels pins $changes transitions
    set previous [lindex $pins $role]
    set value [string toupper $value]
    if {$previous eq $value} {return}
    lset pins $role $value
    lappend transitions [list $tick $role $previous $value]
}

proc rtl_wait_startup {id} {
    global rtl_waits rtl_event_startup_list
    upvar #0 rtl_waits($id) state
    write list -events $rtl_event_startup_list
    set input [open $rtl_event_startup_list r]
    set pins [dict get $state pins]
    set levels {X X}
    set transitions {}
    try {
        while {[gets $input line] >= 0} {
            if {[regexp {^@([0-9]+)\s+\+[0-9]+\s*$} $line -> tick]} {
                if {$tick != 0} {error "ModelSim startup wait list contains a nonzero tick."}
            } elseif {[regexp -nocase {^(/\S+)\s+(?:1'h)?([01xz])\s*$} $line -> pin value]} {
                set role [lsearch -exact $pins $pin]
                if {$role >= 0} {rtl_wait_change levels transitions 0 $role $value}
            }
        }
    } finally {close $input}
    set prior [dict get $state startup]
    set size [llength $prior]
    if {$size && [lrange $transitions 0 [expr {$size - 1}]] ne $prior} {
        error "The ModelSim startup pin transitions changed across process wait breakpoints."
    }
    dict set state startup $transitions
    return [list $levels [lrange $transitions $size end]]
}

proc rtl_wait_vcd {id offset} {
    global now rtl_waits rtl_event_vcd
    upvar #0 rtl_waits($id) state
    set input [open $rtl_event_vcd rb]
    set levels [dict get $state levels]
    set transitions {}
    try {
        seek $input [dict get $state cursor] start
        while {[tell $input] < $offset && [gets $input line] >= 0} {
            set line [string trimright $line "\r"]
            if {[tell $input] > $offset} {error "The VCD checkpoint divides a native record."}
            if {![dict get $state definitions]} {
                if {[regexp {^\$scope\s+\S+\s+(\S+)\s+\$end$} $line -> scope]} {
                    dict lappend state scopes $scope
                } elseif {[regexp {^\$upscope\s+\$end$} $line]} {
                    dict set state scopes [lrange [dict get $state scopes] 0 end-1]
                } elseif {[regexp {^\$var\s+\S+\s+1\s+(\S+)\s+(\S+)\s+\$end$} $line -> code pin]} {
                    set role [lsearch -exact [dict get $state pins] "/[join [dict get $state scopes] /]/$pin"]
                    if {$role >= 0} {
                        if {[dict exists $state codes $code]} {error "Two ModelSim sensitivity pins share a VCD identifier."}
                        dict set state codes $code $role
                    }
                } elseif {[regexp {^\$enddefinitions\s+\$end$} $line]} {
                    if {[lsort -unique [dict values [dict get $state codes]]] ne {0 1}} {error "The VCD omitted a ModelSim sensitivity pin."}
                    dict set state definitions 1
                }
            } elseif {[regexp {^#([0-9]+)$} $line -> tick]} {
                if {$tick < [dict get $state tick] || $tick > $now} {error "Unexpected VCD tick $tick in the process wait window."}
                dict set state tick $tick
            } elseif {([regexp {^([01xXzZ])(\S+)$} $line -> value code] ||
                       [regexp {^[bB]([01xXzZ])\s+(\S+)$} $line -> value code]) && [dict exists $state codes $code]} {
                set role [dict get $state codes $code]
                set tick [dict get $state tick]
                if {$tick == 0} {lset levels $role [string toupper $value]} else {rtl_wait_change levels transitions $tick $role $value}
            }
        }
        if {[tell $input] != $offset || ![dict get $state definitions]} {error "The native process wait lacks a complete VCD checkpoint."}
    } finally {close $input}
    dict set state cursor $offset
    dict set state levels $levels
    return [list $levels $transitions]
}

proc rtl_wait_header {id offset} {
    global now rtl_waits rtl_event_marker
    upvar #0 rtl_waits($id) state
    if {![regexp {address (0x[0-9a-fA-F]+)} [lindex [split [stack tb] "\n"] 0] -> pc]} {
        error "ModelSim did not identify the compiled sensitivity breakpoint."
    }
    set phase [dict get $state phase]
    if {$phase ni {waiting body}} {error "ModelSim reached the sensitivity breakpoint before the process entry."}
    if {$now == 0} {set data [rtl_wait_startup $id]} else {set data [rtl_wait_vcd $id $offset]}
    lassign $data levels transitions
    foreach pin [dict get $state pins] level $levels {
        if {[string toupper [examine -radix binary $pin]] ne $level} {
            error "Native wait history disagrees with compiled port '$pin' at tick $now."
        }
    }
    if {$phase eq "body"} {
        set previous [dict get $state rearmPC]
        if {$pc eq [dict get $state wakePC] || ($previous ne {} && $pc ne $previous)} {error "ModelSim could not verify the original rearm instruction."}
        dict set state rearmPC $pc
        dict set state phase waiting
        dict incr state sequence
        puts "${rtl_event_marker}_CAUSE|$id|arm|[dict get $state sequence]|$now"
        return [list rearm $pc]
    }
    set previous [dict get $state wakePC]
    if {$pc eq [dict get $state rearmPC] || ($previous ne {} && $pc ne $previous)} {error "ModelSim could not verify the original wake instruction."}
    set edges [dict get $state edges]
    set sequence [dict get $state sequence]
    set counts {0 0}
    set history 0
    foreach record $transitions {
        lassign $record tick role previous value
        set pattern {^(1[0XZ]|[XZ]0)$}
        if {[lindex $edges $role] eq "posedge"} {set pattern {^(0[1XZ]|[XZ]1)$}}
        if {![regexp $pattern $previous$value]} {continue}
        if {$tick != $now} {error "An eligible ModelSim edge at tick $tick has no process wake in its wait window."}
        lset counts $role [expr {[lindex $counts $role] + 1}]
        set byte [expr {16*$role + 4*[string first $previous 01XZ] + [string first $value 01XZ]}]
        set history [string range "$history[format %02X $byte]" end-15 end]
        puts "${rtl_event_marker}_CAUSE|$id|edge|$sequence|$tick|$role|$previous|$value"
    }
    if {$counts eq {0 0}} {error "No eligible transition reached the compiled sensitivity pins in this ModelSim wait window."}
    dict set state wakePC $pc
    dict set state phase wake
    dict set state wakeTick $now
    dict set state wakeLevels $levels
    dict set state payload [list {*}$counts $history]
    return [list wake $pc]
}

proc rtl_wait_enter {id} {
    global now rtl_waits rtl_event_sites
    upvar #0 rtl_waits($id) state
    if {[dict get $state phase] eq "body"} {return 0}
    if {[dict get $state phase] ne "wake" || [dict get $state wakeTick] != $now} {
        error "ModelSim process entry has no bound sensitivity wake."
    }
    foreach pin [dict get $state pins] level [dict get $state wakeLevels] {
        if {[string toupper [examine -radix binary $pin]] ne $level} {error "Sensitivity input '$pin' changed before process entry."}
    }
    lassign [dict get $state payload] clock reset history
    lassign [dict get $state registers] clockCount resetCount word
    change $clockCount 10#$clock
    change $resetCount 10#$reset
    change $word 16#$history
    dict set state phase body
    return 1
}
