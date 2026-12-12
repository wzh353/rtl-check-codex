# 检查、仿真与修复

[项目指南的工具和用例配置](project-guide.md) · [波形和采样](waveforms.md) · [评测与 MCP](evaluation.md)

## 可选的 Verilator 预检

在项目配置增加 `lint` 并指定 DUT 模块名 `lint.top`。通过 PATH 选择 Verilator，或用 `lint.executable` 指定绝对路径。预检以 `sources` 展开 RTL，并沿用项目的 `defines` 和 `includeDirs`。`lint.parameters` 设置该顶层的整数参数。同一个顶层省略此字段时沿用主配置的 `parameters`，另一个顶层省略时采用 RTL 默认值。Windows 可以选已有安装中的 `verilator_bin.exe`。

保持普通警告为提示，按需用 `lint.warningsAsErrors` 将指定规则升为错误。`WIDTH` 可启用位宽相关规则，报告保留子规则名，例如 `WIDTHTRUNC`。从 `initial.lint.diagnostics` 或同阶段原始日志核对原文件、行、列和运算位宽。`stage=lint` 与 `reason=rtl_lint_failed` 表示已定位的 RTL 错误。无法启动工具或无效的规则按工具错误处理。预检通过后运行原仿真和独立验收。修复预览和写回都会复检同一套 `lint` 配置。 [Verilator WIDTH 规则](https://github.com/verilator/verilator/blob/b65c78bb9dbc6f4d436c67ad1dd06d56378516b0/docs/guide/warnings.rst#L2891-L2919)

用有符号饱和加法练习判断应在哪一级扩位。先保留操作数符号和完整加法结果，再比较有符号上下界，最后选择饱和值或截取正常结果。练习故障把 9 位中间结果写入 8 位，原断言覆盖正负溢出，独立测试穷举全部 65,536 组输入。 [练习配置](../scripts/rtl-check/examples/evaluation/signed-saturating-add/rtlcheck.json) · [故障清单](../scripts/rtl-check/examples/evaluation/signed-saturating-add.json) · [AICLAB 有符号运算课程](https://www.youtube.com/watch?v=ozxD466gopg)

## 本地工具与 UVM

- Windows 运行 ModelSim 时，`compile.workingDirectory` 是保留的工作目录。使用目录联接时，`compile.executionDirectory` 记录工具用过的临时路径。`TEMP` 或 `TMP` 含中文时，`nativeTempDirectory` 记录本次仿真器使用的临时目录。打开日志和波形请使用报告中的产物路径。
UVM 计分板可在相应仿真用例设置 `requireUvmSummary: true`，ModelSim 的 `simulator.libraries` 可选已映射的 UVM 库。核对该用例报告的 `uvmReport.counts`、`firstNonzero` 和 `firstEvent`。前者是最后一份完整统计，后两项保留整场仿真的失败证据。只有计数时引用原日志行；时间没有单位时保留 `timeText`。缺失或不完整的统计返回工具错误。示例包含逐位计数及独立穷举验收。[计分板练习](../scripts/rtl-check/examples/evaluation/popcount-uvm/rtlcheck.json)

## 独立验收与诊断

- 遇到 `codex_error`，先查该轮 `attempts[].codexInfo`。用 `requestedModel` 核对显式指定的模型，用 `reportedModel`、`cliVersion` 查看本轮 CLI 启动信息。若 `failureReason=model_unsupported`，在原终端用 `Get-Command codex -CommandType Application -All` 对照报告中的 `codex.executable`，检查是否有多个安装。用户指定模型时，复跑保留相同 `-Model`、输入摘要和修复范围。具体错误在本地 `attempts[].codex.stderr`。[诊断回归](../scripts/rtl-check/tests/codex-diagnostics.ps1)
- `validation` 配置为具名数组时，所有用例都要通过。用 `validation.passedCount`、`configuredCount` 和 `failedCase` 判断实际验收进度，逐项证据在 `validation.cases[].check`。修复上下文沿用公开用例及其输入。配置示例见「多个独立验收用例」。
- 仿真打开 ROM 或其他初始化数据失败时，查看对应检查的 `memoryLoadFailure`。`missingSupportFile` 给出工程内已有但未纳入该套件的相对路径，按项目配置补齐相应的 `supportFiles`。`file` 和 `log` 记录仿真请求的文件及原始诊断。
- Icarus 报告 `firstError.compilerHint` 时，结合同一条原始错误、源文件和行号核对提示。测量测试台时读取 `cases[].detection`，报告哪个用例检出改动。`survived` 表示现有测试均通过，判断是否漏检需要能区分两个设计的输入或等价性证据。详见项目指南的「测量测试台能检出的故障」。
- Icarus 断言的 `simulationTime` 是原生计时值。用同一报告的 `simulationTimescale` 换算实际时刻，它来自本次编译的 VVP 文件。例如 235 个 `10ps` 刻度等于 2.35 ns。若每刻度为一个标准时间单位，`simulationTimeUnit` 也会给出该单位。CLI 和 MCP 简报都提供这些字段。超出简报整数精度时用 `reportPath` 查看原生数值及日志，结合 VCD 时基核对。[时间刻度回归](../scripts/rtl-check/tests/icarus-timebase.ps1)

## 仿真参数与种子

- 重现随机用例时，通过该测试台读取的 `plusArgs` 固定种子。套件省略此字段时继承主测试的参数，显式数组会替换。核对 `simulate.arguments` 和原仿真日志，回放使用同样的参数。
- 用 `parameters` 为仿真 `top` 的整数 `parameter` 设置展开值。与主测试同顶层的用例在省略此字段时继承配置。显式对象采用该用例的完整参数表，`{}` 使用 RTL 默认值。其他顶层也可设置自己的参数。定位失败时核对原检查与回放的实际展开命令。
