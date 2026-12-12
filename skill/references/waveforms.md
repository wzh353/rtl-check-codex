# 波形和采样

[项目指南的 GTKWave 波形验收](project-guide.md#可选的-gtkwave-波形验收) · [总线握手](stream-protocols.md) · [串行接口](serial-io.md)

## 失败波形

按项目指南的「失败波形」在目标用例配置 `waveform.signals`。主测试的回放看本次检查的 `waveform`，具名回归的回放看对应 `regressions[].check.waveform`。状态为 `captured` 时，可从 `path` 打开已生成的 VCD。

具名独立验收的回放在本地 `validation.cases[].check.waveform`。若仿真器的 `firstError.simulationTimeUnit` 为空，用对应回放的 `trace.timescale` 核对仿真刻度的单位。

从首个失败的断言和采样时刻出发，用同次回放的 `trace.events` 核对附近的时钟边沿。`valuesBeforeFailure` 记录失败刻度之前的可见值，`values` 记录该刻度结算后的 VCD 值。用 `timescale` 换算刻度，通过 `signalTransitions` 回看较早变化。实际采样值以断言或采样日志为准。

## GTKWave 验收与报告

逐通道解释握手时，可把 `waveformAcceptance.handshakes` 绑定到一个 `vcdSampleEdge` 检查点。读取 `handshakeLedgerPath`，按首末采样之间每个沿的 `pins` 和 `channels` 区分已交付、无交付、复位和四态未定。沿前 BRESP 对应该拍接收的响应。跨复位配对及写入生效需结合原测试台和独立计分板核对。

多通道验收可在 `waveformAcceptance.signals` 采集至多 64 根引脚。用可选的 `displaySignals` 选择并排序 GTKWave 默认显示的引脚。对照表、VCD 和握手表仍按完整的采集集合生成。[26 根引脚的验收配置](../scripts/rtl-check/examples/evaluation/axi-burst/read-dma.json)
为项目新增波形验收配置时，读项目指南的「可选的 GTKWave 波形验收」。独立验收后沿用所选公开用例的 Icarus 或 ModelSim 运行设置，并用额外观察模块记录原测试台的检查。ModelSim 观察模块用 `1fs/1fs` 和 `$time` 对齐 VCD 刻度。查看 `waveformAcceptance.engine`、`testParameters` 和 `randomSeeds`，确认具名回归使用了实际的仿真器、参数和种子。[ModelSim 计数器波形验收](../scripts/rtl-check/examples/evaluation/counter/waveform-acceptance-modelsim.json)

`waveformAcceptance.status` 为 `ready` 且 `vcdPath`、`gtkwPath` 和 `stimulusPath` 文件齐全时，交付产物和 `openCommand`。主流程结果和导出状态分别核对，导出失败时查 `waveformAcceptance.diagnostic` 和回放日志。

解释验收波形时，使用 `stimulus.md` 和同次采样日志里的驱动时刻、实际采样时刻和测试台位置。预期值按断言或参考模型的来源理解，保留 `X/Z` 和「未指定」。

断言只约束向量的部分位时，在观察模块的预期字段用 `?` 表示未指定位，例如 `s_ready=0?`。原断言对 `X` 或 `Z` 有要求时按字面记录。驱动和实测字段保留每一位的实际值。

设置 `waveformAcceptance.verifyVcd=true` 后，默认按各自时间步结算值核对驱动和实测输出。测试台在干净时钟沿读取本时刻开始前就稳定的寄存器值时，按指南「同一时刻的沿前与更新后采样」给对应 `locations` 项声明 `vcdSampleEdge`。从 `vcdSampleEdges` 核对时钟、极性和实际采样次数，从 `stimulus.md` 读取每行的核对位置。出现 `invalid_evidence` 时，将原断言采样日志与 `diagnosticVcdPath` 指向的诊断波形对照。

## 按输入顺序检查输出延迟

同一时钟域内，每个输入按序产生一个输出，复位丢弃全部在途结果时，才使用 `waveformAcceptance.orderedPipeline`。它引用已有的 `handshakes` 域和两个不同通道。域需配置复位，输出需启用 `holdWhileStalled` 且没有 `holdCancellation`。单域名称为 `default`。可选的正整数 `expectedEdges` 统计整个采样窗口内的沿，包含空闲、复位和末尾排空。沿数不符时波形导出标记为 `invalid_evidence`，独立验收结论保留。[完整配置](../scripts/rtl-check/examples/evaluation/symmetric-fir/rtlcheck.json)

```json
{"orderedPipeline":{"domain":"default","input":"input","output":"output","expectedEdges":17}}
```

从实际观察到的复位开始，按沿前的引脚值配对。`stimulus.md` 摘录前 12 项，报告的 `orderedPipelineLedgerPath` 指向完整的 `ordered-pipeline.json`。用 `inputTick`、`firstValidTick`、`transferTick` 分清接收、首次有效和交付。连续有效也可能更换样本。相邻采样沿相差一周期，同沿直通相差零周期。`stalledCycles` 只计该样本占用输出并受阻的周期。前一个样本造成的等待可能已经计入 `firstValidCycles`。

核对 `orderedPipelineCounts` 及每条记录的 `status`。复位取消记为 `reset`，窗口结束时仍在队列中记为 `pending`。未知控制导致归属不明、无输入却有输出或受阻时撤回有效，会暂停配对至下一次复位。查 `gaps`、`unresolved` 和 `lossReason`，不要靠相同载荷猜配。载荷保留 X/Z，受阻载荷发生变化时查 `firstHoldViolationTick` 与逐沿握手记录。延迟记录只反映接口事件，算法正确性由测试台或参考模型判断。跨域、抽取、变宽或乱序接口需要各自的计分规则。

### 同一位串的有符号和无符号除法

在 `orderedPipeline` 中配置 `division`。用输入接收时的模式解释两个操作数以及随后交付的商和余数。检查 `divisionSummary` 的 `truncatedIdentityOnly` 和 `ordered-pipeline.json` 的 `division.checks`，定位全精度乘加不等、余数绝对值过大或符号不符。见[商与余数验证](division.md)。

### 将 I/Q 输入与相位输出配对

在 `orderedPipeline` 中配置 `phaseVector`，从输入握手抓取 x、y，从对应输出握手抓取相位和定义位。受阻期间输入引脚可以属于下一笔。按 `ordered-pipeline.json` 的 `phaseVector.checks[].index` 回查输入，结合 `firstValidTick`、`transferTick` 和 `errorCodes` 查延迟与环形差。详见[相位计算与验证](phase.md)。

### 逐沿比对同步 FIFO

当队列为空时无旁路、非空时连续显示旧队首、满时可同拍读写，且输入输出同域、复位同步时，可以在 `orderedPipeline` **内**加入下列字段。完整示例见 [boundary.json](../scripts/rtl-check/examples/evaluation/queue/boundary.json)。对有额外输出流水级、异步时钟或数据变换的通路跳过这项检查。

```json
{"fifo":{"depth":5,"fields":[{"input":"queue_boundary_tb.in_data","output":"queue_boundary_tb.out_data"},{"input":"queue_boundary_tb.in_last","output":"queue_boundary_tb.out_last"}]}}
```

两端均启用 `holdWhileStalled`。将全部声明的载荷按名称一一配对，大小写和位宽要匹配。字段包括帧尾等随数据交付的标志，暂不支持掩码、撤销或条件变化。按实际传输更新队列，先查旧队首，再出队和入队。比较所有有效沿，包含受阻期间。复位沿只清空模型，该沿旧输出由原断言检查。

在 `ordered-pipeline.json` 查 `fifo.edges`。每行有沿前后占用、推出与接收标志、预期及实测的输出 valid 和输入 ready。按 `headIndex`、`headTick` 回溯接收记录，`fields[].expected` 来自同一回放中接收的引脚，`actual` 来自当前沿输出。表中原测试台预期值仍由其断言或参考模型给出。

报告和 MCP 的 `fifoSummary.status` 取值为 `matched`、`mismatch` 或 `inconclusive`。已知位冲突优先报错。含 X/Z 且无已知冲突的字无法判定，保留原位串。复位未知、握手不定、队首丢失或溢出会暂停跟踪，直到再次观察到复位。仅复位或没有完成可核对交付的窗口不会报匹配。检查 `fullReplacements`、`stalledFullEdges` 和 `discardedOnReset` 了解实际覆盖，诊断不改变自动验收结果。

当队列已满时，`unknown_output_ready` 表示下游就绪状态未知，无法预测输入是否就绪。若输入端实测 ready 未知，记作 `unknown_input_ready`。下游 ready 为 0 时，即使 valid 短暂为 X/Z 也能确定没有出队。该沿记为无法判定，FIFO 模型保留旧队首并继续比对。通用的流水线延迟配对仍会暂停，因为首次有效的时刻已经不确定。

## 记录异步 FIFO 的两条指针路径

对每次接受增加 1、按位宽回绕、共享异步清零的寄存反射 Gray 指针，可在 `waveformAcceptance` 中配置 `grayCrossings`。开启 `verifyVcd`，两域各用一个带 `vcdSampleEdge` 的检查位置，把时钟、复位、请求、阻塞标志、指针和按级排序的至少两级寄存器全部列入 `signals`。精简的一条路径如下，完整双向映射见 [gray.json](../scripts/rtl-check/examples/evaluation/async-fifo-flags/gray.json)。

```json
{
  "grayCrossings": [{
    "id": "write-to-read",
    "sourceLocation": "write", "destinationLocation": "read",
    "request": "fifo_gray_tb.wreq", "blocked": "fifo_gray_tb.wfull",
    "pointer": "fifo_gray_tb.dut.wgray",
    "stages": ["fifo_gray_tb.dut.wg1", "fifo_gray_tb.dut.wg2"],
    "reset": {"signal": "fifo_gray_tb.rst_n", "active": 0},
    "sourceEdges": 33, "destinationEdges": 38
  }]
}
```

按 `request && !blocked` 计算实际接受。两个可选沿数约束分别核对源域和目的域的完整性。观测范围从两个位置的首个断言到末个断言，含两者之间的异步清零和无时钟的寄存器变化。窗口内漏记某域的检查、指针或级宽不等、时钟歧义、复位与采样沿同刻变化均会阻止发布这份证据。

报告的 `grayCrossingSummaries` 列出各方向结果，`grayCrossingLedgerPath` 指向 `gray-crossings.json`。用 `order` 解释沿前、预期、沿后数组 `before`、`expected`、`after`。首项是源指针，之后依次是同步寄存器。`stageCaptureTicks`、`stagePositions` 只对应同步级，记录该级取值最初进入目的域的时刻和复位以来的源端累计接受数。沿前测试台读数和沿后寄存器更新可同时正确。对照[逐时刻样例](cdc.md)。

`sourceSteps` 统计两次目的采样之间可见的源端步数，包含前一次同沿接收，不包含本次同沿接收。`skippedSamples` 计合法跨多个源步的采样次数，`multiBitSamples` 是其中变化多位的次数。首次失配或无法判断后，暂停将跳步标成合法，直至重新观察复位。必须实际看到非初始位置到达末级，才会给出 `matched`。

X/Z 保留原样。接受不明时暂停绝对计数，按可行的保持、单步或清零检查局部变化，在 `alternatives` 中保留可行性。没有任何可行解释才判定 `impossible_update`。例如 X00 无法单步到 111。未知位跨多个周期的全局可达性需用形式模型确认。这项诊断不影响原断言和独立验收。

## 同刻事件和过程采样

原断言在同一仿真时刻读到多个值时，按指南「在原断言事件保存同刻的不同读数」配置 `vcdSampleEvent`。公开测试台在检查前直接触发专用具名事件，并逐次记录检查。Icarus 使用 VPI 回调，ModelSim 用原生断点和脉冲绑定原断言。ModelSim 的 0 ns 脉冲查 `startupEventListPath`，各次读数查 `eventSamplesPath` 的断言行、序号、位串及 `settledDifferences`。`slots` 指定同刻保留次数。Icarus 返回 `probe_unavailable` 时，从 `eventProbeBuild` 定位 `iverilog-vpi` 及其 C 编译环境。[跨仿真器断言练习](../scripts/rtl-check/examples/evaluation/sticky-status/rtlcheck.json)

Icarus 测试台在最后一次 `!==` 检查后立即调用 `$finish` 时，观察模块可能来不及输出该行。用 `vcdSampleEvent.terminalSample` 绑定原断言的 `expectedSignal` 与检查时保存的 `driveTickSignal`。工具核对编译后的四态比较、仿真结束时刻、事件序号、已记录驱动和 VCD 快照。`waveformAcceptance.terminalSample` 给出已恢复行的来源和刻度。只在最终时刻缺少一条可独立核对的观察记录时恢复。 [配置与回归](project-guide.md#在原样结束的仿真中保留末次断言) · [Icarus 仿真结束调度](https://github.com/steveicarus/iverilog/blob/v12_0/vvp/schedule.cc#L1166-L1185) · [SystemVerilog 断言采样课程 11:02](https://www.youtube.com/watch?v=_Waa6wcDq2c&t=662s)

公开测试台已有阻塞输入赋值和直接 `!==` 自检时，可用 `waveformAcceptance.icarusAssertion` 从原比较取证。用 `vcdDriveEvent.file/anchor` 指向最后一笔选定输入的赋值，用 `locations` 指定随后同一过程中的原检查行。按比较左操作数的顺序填写 `vcdSampleEvent.signals`。探针写在 Icarus 的回放程序中，可读取 `automatic` 任务当时的局部预期值。`sourceProgram` 记录原始与回放程序的摘要，`eventSamplesPath` 记录 `expectedValues`、原断言时刻和实际配对的驱动。 [原计数器配置](../scripts/rtl-check/examples/evaluation/counter/compiled-assertion-waveform.json) · [配置与回归](project-guide.md#从已编译的原断言读取预期值)

同一 Icarus 驱动有多个原比较时，`sourceProgram.checks` 记录各比较的编译顺序、源码行和预期宽度。用 `eventSamplesPath` 的 `drive.sequence` 把沿前和沿后的记录关联到同一笔驱动。看门狗样例分别检查时钟沿前的保持状态和时钟沿后的更新。 [看门狗双检查点配置](../scripts/rtl-check/examples/evaluation/watchdog/icarus-staged-waveform.json) · [多检查点说明](project-guide.md#在-icarus-中回放一笔驱动的多处检查)

Icarus 原断言可在同一检查点同时使用 `vcdSampleEvent` 和 `vcdSampleEdge`。原断言事件保存实测和预期操作数，VCD 证明该时刻确实发生指定边沿。配置 `i2s.publication` 后，工具把沿前解出的字与同笔输入驱动的后续原断言核对。读取 `i2sLedgerPath` 中每个字的 `publication`，即可追溯断言位置、采样时刻和驱动序号。 [I²S 原测试台回放配置](../scripts/rtl-check/examples/evaluation/i2s-rx/icarus-slots-waveform.json) · [配置与练习](project-guide.md#用-icarus-原断言核对-i²s-串行解码)

`icarusAssertion` 也能从编译后的直接 `!==` 读取字面量和已展开的参数常量，包括宽向量和 `X/Z`。比较扩宽时，工具核对原生的零扩展或符号扩展，只有与原比较等效时才按 DUT 输出位宽记录预期值。 [仲裁器常量配置](../scripts/rtl-check/examples/evaluation/arbiter/icarus-literal-waveform.json) · [常量来源与练习](project-guide.md#从-icarus-原比较读取常量)

同一条 `if` 通过 `||` 连接多个直接 `!==` 时，按原比较顺序列出各比较左侧的所有输出。工具核对 Icarus 的短路跳转，读取各比较右侧的变量、常量及其拼接，并在同一次原检查中记录所有实测值。 [AXI-Stream 帧长波形配置](../scripts/rtl-check/examples/evaluation/axis-frame-length/icarus-or-waveform.json) · [复合自检说明](project-guide.md#回放-icarus-同一条件内的多处比较)

`icarusAssertion` 支持原驱动和检查之间的阻塞事件标记。工具确认命名事件在编译回放中只有声明和阻塞触发。事件被等待语句或组合事件列表引用时会报告 `invalid_evidence`。原 AXI-Stream 帧长测试台用时钟沿原断言的读数生成对照表，并在 `settledDifferences` 保存同刻更新后的变化。 [原测试台配置](../scripts/rtl-check/examples/evaluation/axis-frame-length/icarus-original-waveform.json) · [原事件标记与采样](project-guide.md#沿用-icarus-原测试台的事件标记)

原测试台按条件选择不同检查时，可以在 `locations` 列出各分支的原比较及共同的末次比较。Icarus 回放核对向前跳转和每条路径的完成情况。用 `sourceProgram.checkSuccessors` 查看可达的下一处检查，用 `event-samples.json` 的 `drive.sequence` 关联输入和该分支的检查。 [原 DDR 输入配置](../scripts/rtl-check/examples/evaluation/ddr-input/icarus-branch-waveform.json) · [分支回放与配对](project-guide.md#回放-icarus-原测试台的分支检查)

ModelSim 的 `waveformAcceptance.modelsimAssertion` 在同一公开测试台的赋值行、赋值完成后的首条语句和 `if (... !== expected)` 处设置原生断点。它用当前调用栈和句柄核对原赋值目标与比较左操作数，沿原调用读取右侧同宽的四态值。`sourceAssertion` 给出这三个位置和预期操作数，`vcdModelSimAssertionChecks` 记录已核对的次数。`eventSamplesPath` 逐行给出原驱动、预期值和实测值。使用 `slots` 保存同刻多次检查。 [原计数器配置](../scripts/rtl-check/examples/evaluation/counter/modelsim-assertion-waveform.json) · [配置与回归](project-guide.md#用-modelsim-读取原断言的任务局部值)

同一次 ModelSim 原输入驱动可以关联多个原断言位置。按需在 `locations` 配置这些比较。`sourceAssertion.checks` 记录源码顺序，`eventSamplesPath` 每条记录的 `drive.sequence` 标明对应驱动，`tick` 标明本次比较时刻。用信用池样例分别核对沿前资格信号和沿后余额。 [沿前及沿后检查配置](../scripts/rtl-check/examples/evaluation/credit-pool/modelsim-staged-waveform.json) · [多检查点配置说明](project-guide.md#同一次驱动对应多个-modelsim-原断言)

原断言回放会探测 `vsim` 的执行选项。支持 `-batch -syncio` 时，用批处理运行同一脚本并保留 I/O 同步。查看 `modelsimReplayMode` 和 `simulate.arguments` 确认实际执行方式。信用池练习用一个具名公开回归复现 4096 次驱动及比较，记录原 `+seed` 参数，并另行执行信用状态穷举验收。 [长回放配置](../scripts/rtl-check/examples/evaluation/credit-pool/modelsim-stress-waveform.json) · [批处理与练习](project-guide.md#批处理回放长的-modelsim-自检)

同一时刻多次驱动输入时，按指南「区分同一时刻的多次输入驱动」配置 `vcdDriveEvent`。原测试台对选定输入的阻塞赋值后须紧接驱动事件。ModelSim 要求赋值左侧使用明确的 `$root` 路径。从 `vcdDriveEvent.assignedSignal` 或 `sourceMap` 核对目标，从 `driveEventsPath` 读取 `valueBeforeWrite` 和写入后的四态位串。用 `eventSamplesPath` 每行的 `drive.sequence` 找到对应驱动。同刻多笔驱动可用已验证的逐笔交替路径或 DUT 过程采样关联。分别发出、延迟或乱序检查的事务应从原计分板读取从 1 开始的驱动序号，配置 `vcdSampleEvent.driveSequenceSignal`。证据不足时记录 `invalid_evidence` 和原断言的独立结论。[ModelSim 同刻驱动回归](../scripts/rtl-check/tests/modelsim-drive-events.ps1)

同一输入事件从多个测试台位置触发时，按指南「多处驱动与 DUT 实际读取输入的时刻」用 `vcdDriveEvent.sources` 声明全部赋值行。从 `driveEventsPath` 的 `sourceId` 和源码行核对每次驱动，同值写入也有各自的来源。需要确认时钟沿实际读到哪些引脚时，在断言的 `vcdSampleEvent` 配置 `driveCaptureEdge`，用 `captureEventsPath` 核对原 RTL 时钟过程、刻度和四态位串。ModelSim 的 `vcdCaptureEdges` 提供展开后的连接引脚和输出驱动位置。`drive.meaning=inputs_at_clock` 表示该沿执行过程时的输入快照。归属某笔流水事务时，用断言处的 `driveSequenceSignal` 核对事务身份。[正交编码器 ModelSim 回归](../scripts/rtl-check/tests/modelsim-drive-sources.ps1)

过程同时监听时钟和异步复位时，按指南「时钟与异步复位共同唤醒过程」为 Icarus 或 ModelSim 补齐 `driveCaptureEdge.async`。从 `captureEventsPath` 的 `values` 核对过程入口的引脚，从 `cause.candidates` 读等待期间发生的四态转换。ModelSim 以编译后的 DUT 输入端口取证，每条 `cause.source` 给出 VCD 或 0 ns 原生 delta 列表。`multiple` 应列出候选并说明唯一来源未确定。同刻两次唤醒按各自的 `slot` 查找。复位保持期间也可能由时钟唤醒。`inputs_at_process` 对应最近一次实际入口。判断哪笔事务产生输出仍需原计分板。[ModelSim 异步复位回归](../scripts/rtl-check/tests/modelsim-reset-causes.ps1)

规格约定未决引脚的行为时，增加含 `0/1/X/Z` 的自检输入，使用四态比较逐项核对预期的 `X`。正交编码器练习的 `quadrature/four-state.json` 演示如何用独立参考模型检查二值输入覆盖不到的故障。
