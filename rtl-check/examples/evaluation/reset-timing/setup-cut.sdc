# Exclude only lane 1 recovery checks. The other check remains active.
set_false_path -setup -from [get_registers {release_n~reg0}] -to [get_registers {capture[1]~reg0}]
