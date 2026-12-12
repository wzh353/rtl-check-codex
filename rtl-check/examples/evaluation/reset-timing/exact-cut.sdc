# The fitter may clone the source. This narrow exception can miss every local reset path.
set_false_path -from [get_registers {release_n~reg0}] -to [get_registers {capture[*]~reg0}]
