# Intentionally exclude lane 1 from both local reset timing checks.
set_false_path -from [get_registers {release_n~reg0}] -to [get_registers {capture[1]~reg0}]
