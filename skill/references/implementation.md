# FPGA 实现与时序

[RAM 行为与资源](memory.md) · [跨时钟域](cdc.md) · [波形和采样](waveforms.md)

## 总引脚够用时仍然无法布局

从 `initial.fit.ioPlacement` 的分项限制、未放置端口和原始行号开始。若已配置板级约束，还要读 `fit.board.complete` 和 `mismatches`。参见[引脚容量与板级核验](io-placement.md)。

先从 Fitter 报告分别核对输入、输出、时钟、保留位置、I/O 电压标准和可用 Bank。总引脚数不能单独证明全部端口能放下。以[可调位宽除法器](../scripts/rtl-check/examples/evaluation/divrem/divrem.sv)直接引出所有端口为例，顶层需要 4W+7 个引脚。在一次 EP4CE6E22C8 自动分配实验中，W=21 用到 91 个引脚，封装列出 92 个，但 90 个 2.5 V I/O 只有 86 个可用位置，布局失败。先保留原器件的失败证据。更换封装或接口所做的对照实验应单列器件和约束。未成功布局的工程没有布线后时序结论。

## 选择厂商工具与板级资源

- 厂商综合、板级和时序配置读项目指南的「选择 FPGA 开发工具」及对应厂商段落。区分布线完成、原生时序报告和时序限值通过。
Gowin 的 `synthesis.dspBlocks` 支持 `DSP` 用量范围和原语实例数范围。用 `fit.dspBlocks.counts.DSP` 读原生用量，可含小数。用 `primitiveCounts` 和 `placements` 查乘法或乘加原语与实际位置。布线后未推断到所需 DSP 时，核对操作数符号、乘积位宽、累加使能与复位优先级。通过原测试台复跑和独立验收后再确认修复。[有符号乘加练习](../scripts/rtl-check/examples/evaluation/gowin-dsp.json) · [回归](../scripts/rtl-check/tests/gowin-dsp.ps1)

Quartus 的 `synthesis.dspBlocks.DSP` 约束物理块数。Cyclone IV 的 `MULT9_ELEMENT` 约束 9 位单元数，`MULT9X9` 和 `MULT18X18` 约束各模式的乘法器数量。两只窄乘法和一只宽乘法可用相同的块数及单元数。用 `fit.dspBlocks.counts` 核对原生单位和行号，用 `placements` 核对模式、符号和位置，再复跑原功能网表测试与独立验收。[双路定点乘法练习](../scripts/rtl-check/examples/evaluation/quartus-dsp.json) · [回归](../scripts/rtl-check/tests/quartus-dsp.ps1)

Pango PDS 的 `synthesis.dspBlocks.DSP` 使用原生 APM 单位，可填小数。用 `byEntity` 对精确层次路径设置范围，用 `fit.dspBlocks.byEntity` 和 `placements` 核对模块归属、有符号参数和实际放置。两条支路互换后，全设计用量可能相同。定点修复要保留完整乘积、中点向偶数舍入和饱和。[APM 归属练习](../scripts/rtl-check/examples/evaluation/pango-apm.json) · [回归](../scripts/rtl-check/tests/pango-apm.ps1)
- 验证双向 FPGA 引脚时，给每个引脚分别设置驱动使能、开漏模式和外部驱动，核对线上解析值与输入读回。无上下拉时，双方释放得到 Z，两个等强驱动器方向相反得到 X。[八路 GPIO 练习](../scripts/rtl-check/examples/evaluation/gpio-pads.json)

## 静态时序与 I/O 路径

- 高云逐端口裕量用 `synthesis.timing.ioSlack`，指定字面端口位、方向、外部参考时钟和边沿。从 `timing.ioSlack` 核对同次布线的 pad 绑定、原生路径和 `tIn` 或 `tOut` 行。全局裕量为正时依然执行端口门槛。定位输出寄存器与 pad 之间的逻辑，修复后保持采样周期和 SDC。[逐端口练习](../scripts/rtl-check/examples/evaluation/gowin-io-slack.json) · [回归](../scripts/rtl-check/tests/gowin-io-slack.ps1)
- 高云输出总线偏斜用 `synthesis.timing.outputBusSkew` 声明同一发起时钟、边沿和输出位。从 `timing.outputBusSkew` 核对两条不同线路的 `launchLine`、`arrivalLine` 和模型。`setup_hold_envelope` 用建立模型的最晚到达减保持模型的最早到达，二者均相对于各自发起时刻。检查迟到位的寄存器后逻辑，保持 SDC、引脚和接口拍次。[单路迟到练习](../scripts/rtl-check/examples/evaluation/gowin-output-skew.json) · [回归](../scripts/rtl-check/tests/gowin-output-skew.ps1)
- 盘古需要验收时钟到输出延迟时，按「盘古时钟到输出延迟」设 `synthesis.timing.clockToOutput`。从 `timing.clockToOutput.checks` 核对快、慢角及指定的上下限。超限时对照原报告里的时钟、引脚、边沿与行号检查输出路径，缺测时核对报告是否覆盖所需端口与角。SDF 波形用于核对原断言的采样。[MES50HP 练习](../scripts/rtl-check/examples/evaluation/pango-io.json) · [输出延迟回归](../scripts/rtl-check/tests/pango-io.ps1)
- 盘古多个输出需要一起到达时，按「盘古输出总线偏斜」设 `synthesis.timing.outputBusSkew`。从 `timing.outputBusSkew.checks` 核对同一时钟沿、同一工作角上两条不同输出的最晚与最早到达值。超限时沿 `latest.line`、`earliest.line` 检查驱动逻辑，修复后复跑同一组限值和原断言。缺少任一位的上下界时核对原生报告覆盖。[三位 LED 练习](../scripts/rtl-check/examples/evaluation/pango-output-skew.json) · [输出偏斜回归](../scripts/rtl-check/tests/pango-output-skew.ps1)
- 盘古输入脚验收用 `synthesis.timing.inputSetupHold`。根据原生 `Input Ports Setup/Hold` 表检查每个角的带符号上限、各项实际边沿和行号。调整输入数据延时后同时核对建立和保持要求。接收双沿数据时，用不同的两半拍值验证位序和输出流水，再执行独立复位用例。[双沿接收练习](../scripts/rtl-check/examples/evaluation/pango-ddr-capture.json) · [输入时序回归](../scripts/rtl-check/tests/pango-input-timing.ps1)
- TimeQuest 与 PDS 可为捕获时钟设置独立 setup 和 hold 裕量，实际门槛取全局值和时钟值中的较大值。读「逐时钟时序裕量」，用 `initial.timing.checks` 和 `violations` 核对时钟、工作角、实测值和门槛。

## TimeQuest 本地复位路径

在[双路示例](../scripts/rtl-check/examples/evaluation/reset-timing/rtlcheck.json)中，`synthesis.timing.resetPaths` 将本地释放寄存器和每个使用者绑定到同一个指定时钟。读 `initial.timing.resetPaths`，修复时另查最终采用版本的检查结果。

1. 对照拟合网表和 CDC 规格列出所有实际使用者。核对 `timed/expected` 与每角的 recovery、removal。一个物理引脚可对应多个模式，分别指定时钟。[双时钟反例](../scripts/rtl-check/examples/evaluation/reset-timing/alias-one.json)中，只有 core 的第 2 路 recovery 被排除。slow 同名端点的正余量不能补齐它。
2. `missing_endpoint` 先查名字和优化。`untimed` 表示两端都存在但该时钟下两种查询均为空，优先核对复制、接线和时钟。`false_path` 直接查排除报告与 SDC。核对 `capturePin` 和同一行的报告摘要。覆盖完整后，再比较余量门限和时钟边沿关系。
3. [多层负沿练习](../scripts/rtl-check/examples/evaluation/reset-timing/nested/rtlcheck.json)中观察实体名、缩短的引脚路径和两个 `(INVERTED)` 标记。按实际时钟关系配置异沿门限。保持 SDC、验收阈值和测试台只读。仅在规格与接线明确冲突时修 RTL。查看[项目指南](project-guide.md)「本地复位路径验收」及[原生回归](../scripts/rtl-check/tests/timequest-reset.ps1)、[证据回归](../scripts/rtl-check/tests/timequest-reset-evidence.ps1)。

参考 [rp6502 的逐角统计](https://github.com/picocomputer/rp6502/blob/3dd62aa4126df35ba881915bee43eb5862e5ba17/src/host/fpga/quartus/sta_paths.tcl#L20-L32)、[pystorm 的分类报告](https://github.com/Stanford-BIS/pystorm/blob/4acaaee78a04b69ad17554126018016800e5a140/FPGA/quartus/timing_report.tcl#L1-L4)、[verilog-ethernet 的定向例外](https://github.com/alexforencich/verilog-ethernet/blob/77320a9471d19c7dd383914bc049e02d9f4f1ffb/syn/quartus/mii_phy_if.sdc#L26-L27)。Altera 课程讨论了[排除路径的影响](https://www.youtube.com/watch?v=1lu5oVyPIo0&t=224s)和[异步输入与本地释放](https://www.youtube.com/watch?v=1lu5oVyPIo0&t=524s)，另可对照[到达时间](https://www.youtube.com/watch?v=HMAqjjCuDEI&t=258s)与[要求时间](https://www.youtube.com/watch?v=HMAqjjCuDEI&t=343s)读路径详情。

## 功能网表与 SDF 回放

- Quartus、Gowin 和 Pango 均可启用 `synthesis.netlistSimulation` 复跑所选公开断言。核对 `netlist.binding`、`libraryFamily` 和 `check.firstError`。用 `simulationParameters.defines` 与 `synthesisDefines` 查找两条编译路径的差异。检查 ODDR 时在一帧内驱动不同的上下沿数据，采样两条边沿，覆盖无效帧，并按原语延迟对齐预期。[高云双沿输出练习](../scripts/rtl-check/examples/evaluation/gowin-ddr/rtlcheck.json)
- 高云布线后时序回放用 `timingAnnotation: "sdf"` 与 ModelSim。按需在 `sdfSelections` 指定 `minimum`、`typical` 和 `maximum`，默认回放最大延迟。核对各 `selectionRuns` 共享网表和 SDF 摘要，并从原生日志核对 `sdf.actualSelection`。使用器件族的 `prim_tsim.v`，从失败选择的波形对齐驱动沿、输出变化和原断言。先确认 ODDR 原语自身的流水延迟，再决定外部寄存器级数。所有指定回放通过后执行独立验收。[高云时序配置](../scripts/rtl-check/examples/evaluation/gowin-ddr/sdf.json) · [双沿门控练习](../scripts/rtl-check/examples/evaluation/gowin-ddr-sdf.json) · [回归](../scripts/rtl-check/tests/gowin-sdf.ps1)
- Quartus 布线后回放用 `timingAnnotation: "sdf"` 和具名的 ModelSim 公开用例。默认回放原生 `.sft` 中的所有模型，可在 `sdfCorners` 按完整名称选角。用 `netlist.cornerManifest` 和 `cornerRuns` 核对同次布线的 `.vo`、`.sdo`、温度与原断言。M9K 同址读写发生 `X` 时，用按原模拟时序采样的波形检查混合端口模式。[40 ns 字节写配置](../scripts/rtl-check/examples/evaluation/ram-blocks/quartus-timing.json) · [同址读写故障练习](../scripts/rtl-check/examples/evaluation/quartus-bank-timing.json) · [回归](../scripts/rtl-check/tests/quartus-sdf.ps1)
- Quartus 的独立 `HOLD` 回注用 `netlistSimulation.sdfCoverage.requiredHold` 指定原 SDF 的实例、原语类型、数据事件和时钟边沿。逐角读取 `sdf.coverage.requiredHold` 的限值、时间单位、原文件行和缺口行。打开详细审计核对 ModelSim 条件事件与位号。原断言通过后仍要确认用户指定实例的检查。[按实例验收保持检查](project-guide.md#按实例验收-quartus-hold-回注) · [M9K 实例故障练习](../scripts/rtl-check/examples/evaluation/quartus-m9k-hold.json)
- Quartus 公开时序用例启用波形时，`requiredHold` 指定的原语引脚一同写入 VCD。查看 `waveform.holdEdges` 核对 ModelSim 原始条件事件与同次 VCD 的边沿、时间和前后值。`nativeSignals.missing` 给出没有采到的引脚。以实际本地时钟和数据边沿解释保持违规，再对照外部驱动相位和原 SDC。[保持时间相位练习](../scripts/rtl-check/examples/evaluation/ram-blocks/quartus-hold-phase.json) · [回归](../scripts/rtl-check/tests/quartus-hold-waveform.ps1)
- 盘古和高云的公开时序用例启用 `waveform` 和 `sdfCoverage.requiredSetupHold` 时，从同次 VCD 核对原语引脚。修复上下文保留 `setupEdges` 或 `holdEdges` 的完整实例、原生日志和边沿。重名时查 `nativeSignals.ambiguous`，按 VCD 声明的层级核对来源。调整延时步进后用候选的 SDF 和波形重新计算余量。[本地边沿诊断](project-guide.md#盘古与高云的本地建立和保持波形) · [盘古相位复验](../scripts/rtl-check/examples/evaluation/pango-sdf-runtime-late-phase.json) · [高云相位练习](../scripts/rtl-check/examples/evaluation/gowin-ddr/sdf-phase.json)
- 多档或多角 SDF 回放用 `netlistSimulation.parallelism` 控制同时运行的 ModelSim 实例，默认 1，最大 3。用 `netlist.sdfExecution` 核对有效并发度和各档运行区间。报告按配置顺序保留每档的日志、原断言和 GTKWave 波形。完成全部回放且通过后，才执行独立验收。[并行回放说明](project-guide.md#并行回放多档-sdf)
- 用同一次布线检查多个具名公开用例时，在 `netlistSimulation.sdfCases` 将回归 ID 映射到各自的 DUT。按 `case` 和 `requestedCorner` 或 `requestedSelection` 查找运行参数、SDF 摘要与波形。修复时读取实际失败用例的采样相位，保留其余用例。[同一布线的双相位练习](../scripts/rtl-check/examples/evaluation/pango-sdf-runtime-phase-pair.json)
- 网表修复候选在同一回放的同一断言上更早失败时，用 `attempts[].status` 和 `baseRound` 查看保留的 RTL。重试时用 `rejectedCandidate` 的改动及原失败用例的源码摘录核对新引入的问题。SDF 回放可在 GTKWave 视图和 `waveformContext` 中查已捕获的原语引脚，按半拍比对接线与已有延迟。[高云上下半拍修复练习](../scripts/rtl-check/examples/evaluation/gowin-sdf-retry.json)
- 候选让已通过的回放失败，或在同一测试配置和原语库下引入已识别的 SDF 回注不匹配时，查看 `attempts[].regressedReplay` 找到实际受影响的用例。用同一原语库测得的上下半拍延迟核对是否需要外部寄存器，先比较测量报告的 `modelSha256` 和布线回放的库摘要。[原语延迟自测](../scripts/rtl-check/tests/gowin-oddr-latency.ps1) · [半拍接线练习](../scripts/rtl-check/examples/evaluation/gowin-oddr-half-edge.json)
- 同一个网表用例在后续候选中换了一条断言时，用 `attempts[].initialNetlistFailure` 的原始断言对照 `baseRound` 指向的 `check.netlist`。MCP 简报可定位两条断言，完整波形采样从 `reportPath` 读取。`originalAtCurrentFailure` 取原 VCD 在新失败时刻的值，按测试台实际场景和帧号核对。[断言切换回归](../scripts/rtl-check/tests/gowin-sdf-assertion-history.ps1)
- Pango 功能网表使用同次布局布线导出的 `*_sim.v`、本机 PDS 原语和 ModelSim。查 `netlist.interface` 比较 RTL 与导出的端口顺序，查 `exportedSha256` 与 `netlistSha256` 核对原件和实际仿真副本。仿真通过后继续运行原独立验收。若 RTL 通过而网表断言失败，检查 `translate_off` 等只在仿真出现的赋值。[盘古计数器配置](../scripts/rtl-check/examples/evaluation/counter/pango-netlist.json) · [计数器故障练习](../scripts/rtl-check/examples/evaluation/pango-netlist.json)
- 盘古硬件变体在 `synthesis.parameters` 声明整数参数。用 `synthesis.elaboration.values` 核对 PDS 实际采用的位宽和位值。复跑时再从 `netlist.parameterBinding.values` 核对原 RTL 实例与加载的网表，包括有符号及依赖其他参数的范围。参数不一致时按报告检查配置和公开用例。参数已匹配且原断言失败时，用断言修复实际电路逻辑。[MES50HP 变体](../scripts/rtl-check/examples/evaluation/mes50hp/pango-parameters.json) · [偏置与升序位宽](../scripts/rtl-check/examples/evaluation/pango-offset/rtlcheck.json)
- 盘古需要带延迟的网表验收时设 `synthesis.netlistSimulation.timingAnnotation` 为 `sdf`。核对 `netlist.sdf` 的作用实例、时序角、覆盖报告和模型警告。回注通过后，从 `netlist.check.firstError` 读原断言，从同一次仿真的 `netlist.waveform` 对齐时钟沿、实际输出变化及采样时刻。[MES50HP 时序回放](../scripts/rtl-check/examples/evaluation/mes50hp/pango-sdf.json) · [回注及故障回归](../scripts/rtl-check/tests/pango-sdf.ps1)
- 需要验收特定 SDF 检查时，在 `netlistSimulation.sdfCoverage` 声明必须存在的 `SETUPHOLD` 数据边沿和时钟边沿，或选定 DUT 的未回注数量上限。打开 `sdf.coverage.path`，逐角比对 PDS 原生记录、ModelSim 缺口和原断言的状态。查找接收时钟上的缺口时，分别核对 `ICLK` 与 `RCLK`。保留覆盖规则，仅在证据指向 RTL 缺陷时修改 RTL。[带覆盖门槛的接收配置](../scripts/rtl-check/examples/evaluation/pango-ddr-capture/coverage.json) · [覆盖回归](../scripts/rtl-check/tests/pango-sdf-coverage.ps1)
- 盘古 SDF 的运行时时序证据在 `sdf.runtime.path`。用实际原语的数据边沿、时钟边沿和限值诊断建立或保持违规。按需用 `netlistSimulation.sdfRuntime` 限制报告中的违规和负限值归零次数。输入延时调整后复测快慢角并核对静态限值、覆盖和原断言。[输入相位练习](../scripts/rtl-check/examples/evaluation/pango-sdf-runtime.json) · [运行时回归](../scripts/rtl-check/tests/pango-sdf-runtime.ps1)
- 盘古需要同一布线的快、慢角回放时，在 `synthesis.netlistSimulation.sdfCorners` 指定 `["slow", "fast"]`。从 `netlist.cornerRuns` 核对每角的文件头、摘要、断言和波形。双沿接口为两个半拍准备不同的数据，分别核对实际采样时刻。修复时按失败角的 `sdf`、`check.firstError` 和 `waveform` 定位，候选需通过全部指定角。[双沿练习](../scripts/rtl-check/examples/evaluation/pango-ddr.json) · [快慢角回归](../scripts/rtl-check/tests/pango-ddr.ps1)
- 静态时序超限后仍需查看原断言时，在 SDF 的 `netlistSimulation` 中设 `replayOnTimingFailure: true`。从 `timing` 读阻塞项，从 `netlist.diagnosticOnly` 查同次布线的诊断结果。Quartus 和盘古核对 `cornerRuns`，高云核对 `selectionRuns`。所有公开断言通过后仍须满足静态限值。[诊断回放说明](project-guide.md#静态时序失败后的诊断回放)
