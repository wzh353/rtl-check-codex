# Exercise limits for the fitted Cyclone IV E design. All times are in ns.
create_clock -name wclk -period 20.000 [get_ports {wclk}]
create_clock -name rclk -period 30.000 [get_ports {rclk}]
set_input_delay -clock wclk -min 2.000 [get_ports {advance rst_n}]
set_input_delay -clock wclk -max 2.000 [get_ports {advance rst_n}]
set_input_delay -add_delay -clock rclk -min 2.000 [get_ports {rst_n}]
set_input_delay -add_delay -clock rclk -max 2.000 [get_ports {rst_n}]
set_output_delay -clock wclk -min -0.100 [get_ports {launched[*]}]
set_output_delay -clock wclk -max 2.000 [get_ports {launched[*]}]
set_output_delay -clock rclk -min -0.100 [get_ports {observed[*]}]
set_output_delay -clock rclk -max 2.000 [get_ports {observed[*]}]
derive_clock_uncertainty

# The high Gray bit shares the binary MSB. Include the fitted register copies.
set sources [get_registers {launched[*]~reg0* binary[2]*}]
set captures [get_registers {first[*]}]
set_max_delay -from $sources -to $captures 5.000
set_min_delay -from $sources -to $captures 0.000
set_max_skew -from $sources -to $captures -exclude {from_clock to_clock clock_uncertainty ccpp} 5.000
