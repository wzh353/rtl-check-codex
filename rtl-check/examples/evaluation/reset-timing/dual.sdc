# Two clock modes on one pin, 50 MHz and 25 MHz. Exercise I/O assumptions only.
create_clock -name core -period 20.000 [get_ports {clk}]
create_clock -name slow -add -period 40.000 [get_ports {clk}]
set_input_delay -clock core -min 3.000 [get_ports {arst_n data[*]}]
set_input_delay -clock core -max 4.000 [get_ports {arst_n data[*]}]
set_input_delay -clock slow -add_delay -min 3.000 [get_ports {arst_n data[*]}]
set_input_delay -clock slow -add_delay -max 4.000 [get_ports {arst_n data[*]}]
set_output_delay -clock core -min -0.100 [get_ports {release_n capture[*]}]
set_output_delay -clock core -max 2.000 [get_ports {release_n capture[*]}]
set_output_delay -clock slow -add_delay -min -0.100 [get_ports {release_n capture[*]}]
set_output_delay -clock slow -add_delay -max 2.000 [get_ports {release_n capture[*]}]
derive_clock_uncertainty
