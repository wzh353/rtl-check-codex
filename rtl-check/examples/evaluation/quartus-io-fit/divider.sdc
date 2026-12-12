# Standalone timing exercise. Replace I/O budgets with actual board values.
create_clock -name core -period 20.000 [get_ports {clk}]
set_input_delay -clock core -min 3.000 [get_ports {rst in_valid signed_mode dividend[*] divisor[*] out_ready}]
set_input_delay -clock core -max 4.000 [get_ports {rst in_valid signed_mode dividend[*] divisor[*] out_ready}]
set_output_delay -clock core -min -0.100 [get_ports {in_ready out_valid quotient[*] remainder[*]}]
set_output_delay -clock core -max 2.000 [get_ports {in_ready out_valid quotient[*] remainder[*]}]
derive_clock_uncertainty