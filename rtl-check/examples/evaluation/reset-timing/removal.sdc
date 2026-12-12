# Artificially tighten just the lane 0 removal path.
set_min_delay -from [get_registers {release_n~reg0}] -to [get_registers {capture[0]~reg0}] 12.000
