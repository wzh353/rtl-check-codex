---
name: rtl-check-repair
description: Check or repair Verilog/SystemVerilog and verify FPGA behavior with native EDA tools. Covers self-checking simulation, GTKWave evidence, formal proofs, synthesis, timing and mutation exercises. 用于 RTL 检查与 Codex 修复、仿真和波形验收、形式验证、FPGA 综合时序及故障评测。
---

# RTL 检查与 Codex 修复

以本次运行的报告和测试证据为准。用户提供的 RTL、约束、测试台和板卡配置决定验收范围。

## 工程和工具

- 用户指定版本时按指定版本执行。在源码仓库中使用 `rtl-check/rtl-check.ps1`。独立工程优先使用工程明确配置的工具，否则用本 Skill 的 `scripts/rtl-check/rtl-check.ps1`，安装来源查 `VERSION`。遇到标注“已迁移”的历史副本时，按迁移说明找到现行入口。
- 使用用户指定的项目配置。项目路径以配置目录为基准。只有确实需要创建配置时，才从真实 RTL 顶层、测试台和约束确定字段。取不到必要信息时，标明缺的输入。
- 引擎需要 PowerShell 7.2+。Windows 可用自带 `powershell.exe` 启动主入口。显式路径（CLI 的 `-Pwsh`、MCP 的 `--pwsh`）优先，然后依次查 PATH、工具包旁的 `.tools/pwsh/` 和用户工具目录 `$HOME/.rtl-check/tools/pwsh/`。`RTL_CHECK_TOOL_HOME` 可改用其他绝对工具目录。
- Windows 缺少可用引擎或 Icarus 时，在安装版 Skill 根目录运行 `powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File ./scripts/tools/bootstrap.ps1 -UserTools -Icarus`。仓库版用 `./tools/bootstrap.ps1`。用返回的路径执行后续命令，安装不会永久修改 PATH。其他系统需自行安装。
- 环境异常先运行 `doctor -Profile check -Json`，核对实际路径和缺失项。`fast` 加测 Yosys，`events` 实际编译事件 VPI，`repair` 检查 Codex CLI 版本。`located` 只表示可定位文件，诊断通过不代表工程通过或已登录。
- 默认仿真用 Icarus 的 `iverilog` / `vvp`。按项目配置使用已安装的工具。MCP 已连接且能访问同一工程时，可用对应的 `check` / `repair` 工具。
- Quartus、Gowin、Pango PDS 和 ModelSim 已有本机原生样例回归。Vivado、Lattice Radiant / Diamond、Libero SoC 和 Efinity 属于**实验性接入，原生工具未验证**。模拟启动器或脚本生成成功不能当作厂商实跑或上板结果。

## 执行入口

| 请求 | 入口 |
| --- | --- |
| 查看已有报告或解释波形 | 读取指定的报告和产物 |
| 检查编译、功能、形式断言、综合或时序 | `check` |
| 检查测试台能抓住哪些 RTL 故障 | `rtl-evaluate.ps1 -Mode testbench -Manifest`，对照正确设计和注入改动的副本 |
| 生成并验证修复候选 | `repair`，保留预览 |
| 写回指定的已验证候选 | `apply -PreviewReport`，复用预览的配置和修复范围 |
| 同一次执行中修复并写回 | 用户要求写回时使用 `repair -Apply` |

以下命令中的 `$shell` 使用 `'pwsh'` 或引导脚本返回的路径。`$tool`、`$config` 和 `$preview` 使用已经定位的路径。

```powershell
& $shell -NoProfile -File $tool doctor -Profile check -Json
& $shell -NoProfile -File $tool check -Config $config -Json
& $shell -NoProfile -File $tool repair -Config $config -Json
& $shell -NoProfile -File $tool apply -Config $config -PreviewReport $preview -Json
```

- 指定产物目录时追加 `-OutDir`，使用用户给出的绝对路径或从工程位置解析相对路径。报告路径由本次返回的 `runDirectory` 确定。
- 配置有 `repairFiles` 时沿用其范围。用户指定单个目标或配置未声明修复范围时，使用 `-RepairFile` 指定获准的 RTL 源文件。测试台和约束作为只读检查输入，独立验收的专用文件留在本地验收流程中。
- 从一次检查继续修复时，将它的 `inputSha256` 传给 `-ExpectedInputSha256`。对指定预览写回时，核对新报告的 `applied`、`previewReport` 和 `attempts`。CLI 中空 `attempts` 表明没有模型调用，MCP 对应 `modelCalls: 0`。输入变化后，对指定预览的写回以工具的拒绝结果为准。
- 用户指定闪电模式（Fast）时，在 `repair` 命令加 `-Fast`，MCP 的 `repair` 使用 `fast: true`。用户关闭闪电模式后，后续调用省略 `-Fast` 或 `fast`，保留用户指定的模型。批量修复和修复评测也接受 `-Fast`。从报告的 `requestedServiceTier` 和各轮 `attempts[].codex.arguments` 核对实际发给 Codex CLI 的请求。
- 修复进程使用 `--ignore-user-config`。用户指定模型或要求沿用已知的当前模型时，用 `-Model` 显式传入，MCP 使用 `model`。从每轮 `attempts[].codexInfo` 核对请求的模型、CLI 报告的模型和版本。遇到 `model_unsupported` 时，按[修复诊断](references/repair-and-simulation.md#独立验收与诊断)检查 CLI 安装。
- 退出码 `0` 对应通过或修复成功，`1` 对应设计失败或修复未解决，`2` 对应配置、工具或执行错误。没有可用的仿真或综合证据时，先定位配置或工具错误。只有编译结果的用例只能确认编译。
- 读取本次 `summary.json`。报告修复结果时使用通过的候选检查及 `validation.status`；`initial` 记录修复前的基线。回复给出结论、首个有效诊断或验收证据，以及报告路径。

参数化 RTL 用了整数除法分组时，取合法范围内刚好整除和有余数的参数各验一次。多种故障报出同一条断言时，读 `profileComparison.samePublicFailures`。若 `contrasts` 为空，保留多个可能原因。修复首个已证实的问题后复跑，检查原先被掩盖的故障。见[同一断言下的不同故障](references/evaluation.md#同一断言下的不同故障)。

## 按任务查参考

| 当前任务或证据 | 参考 |
| --- | --- |
| Verilator 预检、编译报错、仿真环境、UVM、随机种子、参数展开、独立验收 | [检查、仿真与修复](references/repair-and-simulation.md) |
| 失败波形、GTKWave 验收、同刻断言读数、驱动与过程采样、首次有效与交付延迟 | [波形和采样](references/waveforms.md) |
| CORDIC、atan2、I/Q 向量、相位折回与定点误差 | [相位计算与验证](references/phase.md) |
| 整数除法器、DIV/REM、负数余数、除零和全精度重构 | [商与余数验证](references/division.md) |
| 长时间反压、保持到交付、握手超时、任意初态反例与复位后归纳 | [连续等待与反例](references/stall-runs.md) |
| AXI、AHB、ready/valid、同步 FIFO 满载替换、对称 FIR、CIC 抽取、64b/66b 和 XGMII | [总线和数据流](references/stream-protocols.md) |
| UART、SPI、I²C、I²S 的采样与帧边界，8b/10b 的 K28.5 字对齐 | [串行接口](references/serial-io.md) |
| RAM 读写碰撞、掩码、异宽、保持输出与原生存储块（含 Fitter RAM Summary） | [RAM 行为与资源](references/memory.md) |
| CDC 同步链、Gray 指针跳步、异步 FIFO、复位释放与扇出、恢复和移除时间、总线偏斜 | [跨时钟域](references/cdc.md) |
| 形式断言和覆盖、反例回放、最早失配、等价性、展开签名或求解超时 | [形式验证与等价性](references/formal.md) |
| 厂商综合与布线失败、DSP 资源、板级引脚、TimeQuest 复位路径覆盖、静态时序与 SDF 网表 | [FPGA 实现与时序](references/implementation.md) |
| Quartus 引脚分配失败、I/O Bank、板级 QSF 字面量、并行接口与字节流对照 | [引脚容量与板级核验](references/io-placement.md) |
| 批量运行、故障注入、测试台检出能力、练习清单与 MCP 连接 | [评测与 MCP](references/evaluation.md) |

用[项目指南](references/project-guide.md)查完整配置和可运行样例。可以按参考页给出的标题或字段搜索相应段落。指南里的相对路径示例从 Skill 的 `scripts/` 运行。
