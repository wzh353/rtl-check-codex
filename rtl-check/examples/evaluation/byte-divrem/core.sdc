# Same example timing budgets as the wide interface. Adapt to the target board.
create_clock -name core -period 20.000 [get_ports {clk}]
set_input_delay -clock core -min 3.000 [get_ports {rst in_valid in_byte[*] out_ready}]
set_input_delay -clock core -max 4.000 [get_ports {rst in_valid in_byte[*] out_ready}]
set_output_delay -clock core -min -0.100 [get_ports {in_ready out_valid out_byte[*]}]
set_output_delay -clock core -max 2.000 [get_ports {in_ready out_valid out_byte[*]}]
derive_clock_uncertainty
