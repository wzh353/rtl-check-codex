create_clock -name {clock[2]} -period 20 [get_ports clk]
set_input_delay -clock {clock[2]} -clock_fall -min 3 [get_ports {arst data[*]}]
set_input_delay -clock {clock[2]} -clock_fall -max 4 [get_ports {arst data[*]}]
set_output_delay -clock {clock[2]} -clock_fall -min -0.1 [get_ports {capture[*]}]
set_output_delay -clock {clock[2]} -clock_fall -max 2 [get_ports {capture[*]}]
derive_clock_uncertainty
