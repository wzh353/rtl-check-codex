# 串行接口

[波形和采样](waveforms.md) · [项目指南中的串行总线练习](project-guide.md)

## UART

用 `waveformAcceptance.uart` 设置 `rx` 和已知的 `bitPeriodNs`，并启用 `verifyVcd`。同一次回放从观测到的高到低边沿确定 8N1 起始位，在各位中心取值，数据按 LSB 先到。短起始脉冲在起始位中心已返回高电平，低停止位在停止位中心判为帧错误。X/Z 原样保留，中心时刻发生变化时用 `?` 标记并保留前值、结算值。配置了 `reset` 时，复位截断进行中的帧，配对限制在同一复位区间。 [UART 采样原理](https://www.analog.com/en/resources/technical-articles/determining-clock-accuracy-requirements-for-uart-communications.html)

可选 `publication` 用 `location`、`valid`、`error` 和 `data` 指定原测试台的接收断言及采集信号。`maxDelayNs` 是停止位中心到实际检查输出的最大延时，配对时核对这一时间范围内是否只有一个候选帧。`stimulus.md` 保留原断言检查时刻。`uart-frames.json` 记录逐位线值、帧判决、接收结果和关联状态，`uartCounts` 给出匹配、未知与未配对计数。低停止位的比较依据帧错误，字节保留由原断言验证。

练习沿用已有的 8N1 接收器和原测试台，再覆盖持续低电平、相邻帧、帧中复位与四态数据。低停止位后先等线端恢复空闲，可用 `rearm-while-low` 校准提前重新侦测起始位的故障。独立验收在三个相位发送全部 256 种字节。 [UART 波形验收配置](../scripts/rtl-check/examples/evaluation/uart/frame-acceptance.json) · [长低电平故障清单](../scripts/rtl-check/examples/evaluation/uart-frames.json) · [verilog-uart 接收状态](https://github.com/alexforencich/verilog-uart/blob/af479b1cd12d5f3339ba71c3649b2a789ba4713d/rtl/uart_rx.v#L105-L134) · [Nandland 接收状态机课程](https://www.youtube.com/watch?v=Vh0KdoXaVgU&t=838s)

对有明确采样状态和使能的接收器，可选 `uart.receiverSampling` 记录采样时钟、状态编码和沿前使能。用 `startCycles` 描述检测到起始位后的复查间隔，用 `bitCycles` 描述随后每次采样间隔。逐位记录关联到独立解码的线端帧，保留实际时钟拍数、线端位中心偏移和原断言检查时刻。独立验收在三个起始相位检查输出脉冲，公开练习用两种低脉冲验证起始确认。 [UART 采样配置](../scripts/rtl-check/examples/evaluation/uart/receiver-sampling-waveform.json) · [UART 修复配置](../scripts/rtl-check/examples/evaluation/uart/receiver-sampling-practice.json) · [采样证据与练习](project-guide.md#核对-uart-接收器实际采样时钟)

## SPI

检查 SPI 接收时，用 `waveformAcceptance.spi` 绑定物理 SCLK、片选、MOSI 和可选 MISO，声明模式、字长和位序。片选释放可在无 SCLK 跳变时截断尾部字。配置 `publication` 可将 `spiLedgerPath` 的解码字与同次回放中断言核对的接收数据配对。采样时刻同时变化的数据位保留前后值并标为未指定，片选或时钟的不确定性可能破坏字边界时从下次观察到的复位恢复配对。[SPI 模式与片选练习](../scripts/rtl-check/examples/evaluation/spi-wire-rx/rtlcheck.json) · [错沿和残留位故障](../scripts/rtl-check/examples/evaluation/spi-wire-rx.json)

原测试台在末位 SCLK 驱动之后检查接收字时，可启用 `spi.publication.requireSameDrive`。编译回放记录片选、复位、SCLK 和用于比对的串行数据引脚，从原检查读取有效位和数据。一个完整字的末位须对应唯一的原驱动，且同笔驱动内有随后读到有效位为 1 的原检查。查 `spi-frames.json` 的 `publication.drive` 和 `event-samples.json` 的原断言。 [模式 1 原断言配置](../scripts/rtl-check/examples/evaluation/spi-wire-rx/icarus-frames-waveform.json) · [原驱动关联说明](project-guide.md#用原输入驱动核对-spi-采样沿)

## I²S

检查 Philips I²S 单线立体声时，先从接口规格确定 BCLK 采样沿、字长与时隙长度。把 `waveformAcceptance.i2s` 绑定到对应的 `vcdSampleEdge`。WS 跳变沿的 SD 属于前一时隙，下一采样沿才是新声道的 MSB。按 `i2sLedgerPath` 中每个字的 `bitTicks`、`payloadBits` 和 `paddingBits` 对照原断言实际发布的样本。保留 X/Z，分别统计中断和长度错误。用不同左右字、非零末位、变化填充和中途复位检验测试台。[串行音频练习](../scripts/rtl-check/examples/evaluation/i2s-rx.json)

## I²C

分别检查控制器的 SCL 释放意图、解析后的 SCL 引脚和实际采样时刻。开漏线释放后可能仍被对端拉低，等待状态以观察到的 SCL 高电平推进。SDA 同样区分驱动值和总线读回值，尤其在仲裁、浮空和数字冲突用例中。verilog-i2c 在等待状态用 SCL 回读检查释放结果。TI Precision Labs 的课程在 4:18 开始讲解时钟拉伸。[开漏连线](https://github.com/alexforencich/verilog-i2c/blob/d8a7f9f972d9661b1cbd2e4db7b9f27407e84cb5/rtl/i2c_master.v#L155-L165) · [SCL 回读等待](https://github.com/alexforencich/verilog-i2c/blob/d8a7f9f972d9661b1cbd2e4db7b9f27407e84cb5/rtl/i2c_master.v#L615-L627) · [TI 时钟拉伸课程](https://www.youtube.com/watch?v=eUHgfQf0hHY&t=258s)

练习用例的具名回归分别覆盖拉伸和四态线值。查第一个失败的断言及同次波形，修复后运行原独立验收。用 `rtl-evaluate.ps1 -CaseId ignores-clock-stretch` 校准采样提前的故障，从报告的 `observedFailure` 核对用例、行号和原生时间。[I²C 工程配置](../scripts/rtl-check/examples/evaluation/i2c-bit/rtlcheck.json) · [I²C 故障清单](../scripts/rtl-check/examples/evaluation/i2c-bit.json)

在 `waveformAcceptance.i2c` 选择解析后的 SCL、SDA 和 DUT 采样时钟，用 `release.signal/value` 指定控制器的释放状态或独立 SCL 驱动线的 `Z`。`i2cLedgerPath` 记录释放、SCL 首次高、实际采样时钟沿和原输出断言，并将断言关联到该次 `bit_valid` 脉冲。对端拉低标记可选。同时变化的 SDA 用 `?` 标记，稳定的 `X/Z` 按原值记录。 [时钟拉伸验收配置](../scripts/rtl-check/examples/evaluation/i2c-bit/clock-stretch-waveform.json) · [配置与回放说明](project-guide.md#用-vcd-核对-i²c-释放采样和原断言)

## 8b/10b K28.5 字对齐

先按并行接口的位序组装接收历史。练习规定 `rx_raw[0]` 最早到达，只有 `rx_valid=1` 的拍接收新字。用前一个已接收字和当前字构成窗口，从前一个字的偏移 0 到 9 找完整的 K28.5 码字。按这个位序，两种编码是 `10'h17c` 与 `10'h283`。LiteICLink 的 GTX 对齐器按低位先行的顺序比较逗号及其互补码，8b/10b 课程用运行差异解释两种编码的选择。[LiteICLink 对齐器](https://github.com/enjoy-digital/liteiclink/blob/193bf480d52733b525774cf9a34c546e810e3f47/liteiclink/serdes/clock_aligner.py#L28-L71) · [8b/10b 线编码课程](https://www.youtube.com/watch?v=B6JRJ3ax3mc)

练习用连续两个已接收窗口的唯一同相匹配建立锁定。无效拍保留历史，已接收窗口中的零匹配或多重匹配清除待确认状态。`stimulus.md` 用测试台原断言的采样时刻对齐 `rx_raw`、`locked`、`align_phase` 和已发布字。公开测试在 46 ns 检查空闲拍，在 56 ns 检查偏移 3 锁定与 `10'h283` 发布。独立验收在每个偏移分别用两种码字起始，共覆盖 20 种组合，并检查偏移变更、歧义窗口、非逗号窗口和锁定后的输出边界。[波形验收配置](../scripts/rtl-check/examples/evaluation/comma-align/rtlcheck.json)

用 `rtl-evaluate.ps1 -Mode testbench -Manifest ./examples/evaluation/comma-align.json -ReuseControls` 测两个测试组合。从 `public` 的 `survived` 与 `independent` 的 `validation_only` 核对漏扫偏移 9、多匹配误计数和非逗号窗口未清除确认。用 `-Mode repair -CaseId moves-history-on-idle` 练习恢复 `rx_valid` 对历史推进的限定，再复跑原断言和具名独立验收。[六项故障清单](../scripts/rtl-check/examples/evaluation/comma-align.json)
