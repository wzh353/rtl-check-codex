create_clock -name src_clk -period 20.000 [get_ports {src_clk}]
create_clock -name dst_clk -period 30.000 [get_ports {dst_clk}]
set_clock_groups -asynchronous -group {src_clk} -group {dst_clk}

set_input_delay -clock src_clk -min 2.000 [get_ports {src_rst_n src_valid src_data[*]}]
set_input_delay -clock src_clk -max 2.000 [get_ports {src_rst_n src_valid src_data[*]}]
set_input_delay -clock dst_clk -min 2.000 [get_ports {dst_rst_n dst_ready}]
set_input_delay -clock dst_clk -max 2.000 [get_ports {dst_rst_n dst_ready}]
set_output_delay -clock src_clk -min -0.100 [get_ports {src_ready}]
set_output_delay -clock src_clk -max 2.000 [get_ports {src_ready}]
set_output_delay -clock dst_clk -min -0.100 [get_ports {dst_valid dst_data[*]}]
set_output_delay -clock dst_clk -max 2.000 [get_ports {dst_valid dst_data[*]}]
derive_clock_uncertainty
