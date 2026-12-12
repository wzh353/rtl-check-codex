# Artificially tighten just the lane 1 recovery path.
set_max_delay -from [get_registers {release_n~reg0}] -to [get_registers {capture[1]~reg0}] 0.100
