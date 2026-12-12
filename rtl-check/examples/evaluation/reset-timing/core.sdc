# Exercise values only. Verify the board I/O assumptions for an actual design.
create_clock -name core -period 20.000 [get_ports {clk}]
set_input_delay -clock core -min 3.000 [get_ports {arst_n data[*]}]
set_input_delay -clock core -max 4.000 [get_ports {arst_n data[*]}]
set_output_delay -clock core -min -0.100 [get_ports {release_n capture[*]}]
set_output_delay -clock core -max 2.000 [get_ports {release_n capture[*]}]
derive_clock_uncertainty
