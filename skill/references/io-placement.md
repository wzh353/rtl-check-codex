# 引脚容量与板级核验

遇到 Quartus 物理实现失败，先保留原器件、顶层接口、QSF 和时钟要求。区分综合、布局、板级约束匹配和时序四个结果。用户指定的外部端口、板卡接线与 I/O 电平不能为通过测试而擅自更改。

## 读取本次证据

1. 从 `check` 的 `initial.fit` 或修复候选实际的 `check.fit` 读 `firstError` 与 `ioPlacement`。确认运行目录、器件、顶层和修订名。找对应的 `reportPath`、`stdoutPath`、`summaryPath`，用各自的 SHA-256 和从 1 开始的行号复核。
2. `ioPlacement.status=limited` 表示 Fitter 的首条错误与本次报告共同确定了引脚限制，`fit.reason` 为 `io_placement_capacity`。先按下表判断原因。`placed` 只说明原生布局成功。未启动 Fitter、其他失败类型或无法复核的版本可能无此字段或给出 `unavailable`。此时保留原工具结论，不猜缺口。
3. `totalPins/packagePins` 是总量，`noExactLocation.count` 记录原生警告中未指定位置的引脚数。缺少这个警告不能推断引脚都符合目标板。最终再核对 `board` 和 `timing`。未完成布局时没有布线后时序结论。

| Fitter 消息 | 记录 | 如何解释 |
|---|---|---|
| 169281、169282 | `limits` 中的 input、output | 两个方向可用位置可能重合，分别报告请求数、容量与缺口 |
| 176205 | `limits` 中的 standard | 报错直接给出该标准下的需求和可用量，不能用封装总量替代 |
| 176208、176210 | unplaced、`unplacedPins` | 用实际未放置数量核对点名的端口，这一项没有推算出的总可用量 |
| 169286 | `bankTrials` | 关联到同一个未放置端口的多次尝试，避免把一根引脚算多次 |
| 176211、176212 | `groups` | 核对电压组内输入、输出、双向数量与标准 |
| 176215、176213 | `bankWindows` | 分开看 before 和 after。reportedFree 只统计该组报告列出的通用余量，不能保证符合每个端口的方向和电气条件 |

MCP 返回与上述结果相同的摘要及报告定位。完整 JSON 还含每组 Bank 和每次尝试。MCP 的 unplacedPins 最多展示 8 个，bankTrials 最多展示 12 个，另有未截断的数量。诊断器针对 Quartus II 13.0.1 的英文 Fitter 文本做了实测，其他工具版本以原始报告为准。

## 板级 QSF 复核

- 用 [counter 的板级配置](../scripts/rtl-check/examples/evaluation/counter/board.json)对照[原 QSF](../scripts/rtl-check/examples/evaluation/counter/board.qsf)。`-name IO_STANDARD` 与 `-name "IO_STANDARD"` 都应保留覆盖值。不要用默认值取代带引号的显式标准。本机实测默认是 LVTTL，count[0] 在 PIN_71 的覆盖是 LVCMOS。
- 板级读取器只解析支持的单行字面量。带花括号的字段名、冲突的重复位置、重复标准和不支持的 LOCATION 写法会被拒绝。它不执行源码中的 Tcl。对于用脚本分层引入设置的现有工程，核对用户指定的最终约束来源，不把只读一层 QSF 说成已覆盖整个工程。查看 `unusedQsfSettings`。
- 用 `fit.board.complete`、`matchedPinCount`、`matchedIoStandardCount` 和 `mismatches` 判断已核实范围。即使每个真实端口都能匹配默认值，多写一个不存在的约束目标也会失败。`requireAllPins=false` 时允许部分约束，不能据此宣称所有引脚已核对。
- 虚拟引脚适合单独分析内部模块。必须核对工具支持情况和实际虚拟引脚数。警告 292013 还可能针对 LogicLock，应核对具体功能名称。虚拟端口分析不能替代实际板级引脚验证。

## 实操题

- [81 位移位寄存器](../scripts/rtl-check/examples/evaluation/quartus-io-fit/rtlcheck.json)的自检应通过。在 EP4CE6E22C8 上，83 个端口只需 1 个未放置输出就会导致失败。原生记录含 3 次 Bank 尝试。用[专项测试](../scripts/rtl-check/tests/quartus-io-placement.ps1)比较 21 位并行设计的标准限制、64 位设计的方向限制和小封装上的 22 引脚实现。[QSF 回归](../scripts/rtl-check/tests/board-literal-assignments.ps1)可检查字面量、错误设备、遗漏目标和原生引脚。
- [字节流除法器](../scripts/rtl-check/examples/evaluation/byte-divrem/rtlcheck.json)是另一套接口。只有用户允许改变外部协议时才考虑这种设计。按[规格](../scripts/rtl-check/examples/evaluation/byte-divrem/spec.txt)用握手成功次数计数。先接收模式和两个小端 64 位字，共 17 字节。最后请求字节接收后第 67 个上升沿前首次见到有效，随后按商、余数次序交付 16 字节。受阻时保持当前字节。同步复位可取消任意阶段的帧。
- [故障练习](../scripts/rtl-check/examples/evaluation/byte-divrem.json)比较公开测试与追加独立验收后的覆盖。重点试模式保留位、请求收齐后下一拍复位，以及末字节背压。[器件配置](../scripts/rtl-check/examples/evaluation/byte-divrem/quartus.json)使用 50 MHz 和示例 I/O 预算，自动分配引脚。

## 项目和课程

[MiSTer 顶层 QSF](https://github.com/MiSTer-devel/Template_MiSTer/blob/master/Template.qsf#L76-L78)引用了[单独的管脚脚本](https://github.com/MiSTer-devel/Template_MiSTer/blob/master/sys/sys.tcl#L10-L17)，其中有[按整条总线声明的标准](https://github.com/MiSTer-devel/Template_MiSTer/blob/master/sys/sys.tcl#L38)。[verilog-axis 的位宽适配器](https://github.com/alexforencich/verilog-axis/blob/master/rtl/axis_adapter.v#L252-L286)展示如何在输出等待期间保护未交付数据。练习采用自定义固定长度帧，没有实现完整 AXI 接口。

[Quartus Pin Planner 演示](https://www.youtube.com/watch?v=BiR1kfCrPnI&t=67s)讲解在线检查和[分配分析](https://www.youtube.com/watch?v=BiR1kfCrPnI&t=146s)。[Altera 局部设计课程](https://www.youtube.com/watch?v=QET0lC-jdAQ&t=69s)示范内部逻辑的虚拟引脚分析与[编译结果核对](https://www.youtube.com/watch?v=QET0lC-jdAQ&t=212s)。
