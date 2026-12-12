module gpio_pad_observer;
    time drive_time;
    initial $display("RTL_WAVE_SEED|none");
    always @(gpio_pad_bus_tb.drive_index) begin
        if(gpio_pad_bus_tb.drive_index>0) begin
            drive_time=$simtime();
            $strobe("RTL_WAVE_DRIVE|%0d|output_enable=%b,open_drain=%b,tx=%b,peer_enable=%b,peer_data=%b",drive_time,
                    gpio_pad_bus_tb.output_enable,gpio_pad_bus_tb.open_drain,gpio_pad_bus_tb.tx,
                    gpio_pad_bus_tb.peer_enable,gpio_pad_bus_tb.peer_data);
        end
    end
    always @(gpio_pad_bus_tb.checked) begin
        if(gpio_pad_bus_tb.checked>0)
            $display("RTL_WAVE_SAMPLE|%0d|%0d|%s|bus|pad=%b,rx=%b|pad=%b,rx=%b",drive_time,$simtime(),gpio_pad_bus_tb.scene,
                     gpio_pad_bus_tb.expected,gpio_pad_bus_tb.expected,gpio_pad_bus_tb.pad,gpio_pad_bus_tb.rx);
    end
endmodule
