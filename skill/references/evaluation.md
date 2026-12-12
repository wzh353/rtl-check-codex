# 评测与 MCP

[检查、仿真与修复](repair-and-simulation.md) · [形式验证与等价性](formal.md)

## 校准对照和故障

- 在 `testbenchProfiles` 中用 `cdc: false` 单独比较没有 CDC 检查的测试组合。用 `cdc: true` 要求原配置已声明 CDC 并保留它。两组应有相同的 `faultRtlSha256`，核对每格的 `profileSuites.cdc`、实际执行阶段和结论。CDC 先于独立验收，`hardware_rejected` 只能说明该格被结构检查拦下。判断独立验收能否检出时再读关闭 CDC 的对照组。[复位释放练习](../scripts/rtl-check/examples/evaluation/reset-domains.json)
- 测量测试台时，用 `detection.assertion` 查该组合实际触发的仿真断言。读其文件、行号、层级和原生时间，并用该格的 `fault.reportPath` 核对日志。定位独立验收的断言时同时记录 `detection.validation`。
- 校准已知的仿真故障时，用 `failure.assertion.file` 绑定预期报错的测试台，可用 `assertion.line` 指定行号。用 `failure.validation` 指定具名验收的预计失败用例。核对 `cases[].observedFailure` 的用例、断言位置和仿真时刻。需要用失配阻止评测时，运行 `rtl-evaluate.ps1 -Mode check`。
- 同一份可复现的工程配置有多个故障案例时，可给 `rtl-evaluate.ps1` 加 `-ReuseControls`。它在本次评测中共享配置路径及输入摘要均相同的正确对照，各故障仍独立检查。用 `metrics.controlRuns`、`metrics.controlReuses` 和 `cases[].controlReusedFrom` 核对复用。
- 批量检查和基准读「批量评测」或「用正确对照验证修复闭环」。使用 `rtl-batch.ps1` 或 `rtl-evaluate.ps1` 及现有清单。
- 练习 RTL 诊断和修复时读「可复现的 RTL 练习」。按清单的 `cases[].id` 用 `rtl-evaluate.ps1 -CaseId` 选题，`-Mode check` 用正确设计和故障副本校准，`-Mode repair` 测修复预览和独立验收。报告具体用例和通过的检查。

[本地复位路径练习](../scripts/rtl-check/examples/evaluation/reset-timing.json)要求 Icarus 和 Quartus。先跑 `-Mode check`。核对对照和故障都出现 `LOCAL_RELEASE_PASS samples=21`，故障命中 `timing / reset_path_untimed`，再跑 `-Mode repair`。仅允许编辑 `local_release.sv`。检查 `hardwareContext.resetPaths.failures` 中的端点和工作角，修复后核对同一配置下的 12 项实测及原断言。独立验收仅在项目配置启用时计入。

## 同步 FIFO 测试台盲区

运行[八种故障](../scripts/rtl-check/examples/evaluation/queue-boundary.json)时，先用 `-Mode check -ReuseControls` 校准，再用 `-Mode testbench` 比较三个深度和独立复位用例。每列都含公共主测试。检查每列的遗漏项，避免只按总数删去独立验收。

| 练习 | 首个失败 | 修复后另查 |
| --- | --- | --- |
| `address-width-from-count-width` | 深度 5，45 ns，第二笔数据覆盖队首 | 地址位宽和显式回绕分开检查 |
| `same-data-skips-last` | 深度 1，75 ns，数据正确而帧尾错误 | 深度 5，145 ns 送旧字，195 ns 查新字 |
| `reset-blocked-by-valid` | 深度 1，125 ns，复位后仍满 | 输入保持有效、输出受阻时复位优先 |
| `reset-depends-on-ready` | 深度 1，初始复位 | 用独立验收复查受阻队首在复位沿前后的变化 |

原[随机配置](../scripts/rtl-check/examples/evaluation/queue/rtlcheck.json)可作为前三题的漏检对照。按 [FIFO 练习说明](stream-protocols.md) 复验顺序、有效位和背压保持。正式 RTL 和测试台保持不变，变异与修复均在副本里进行。

## 同一断言下的不同故障

在有 `testbenchProfiles` 的清单上运行 `rtl-evaluate.ps1 -Mode testbench`。读取 `profileComparison.samePublicFailures`，从 `profileId` 和 `mutationIds` 回查实际触发的公开断言。工具按同一工程、正确对照快照、测试组合、断言位置、时刻、单位和完整消息匹配，要求至少两份不同的故障 RTL。没有符合条件的记录时返回空数组。

每个 `contrasts` 元素给出另一组已运行的测试。它在同一批故障中至少公开检出一种（`publicDetected`），同时放过另一种（`survived`）。独立验收才检出的故障和缺乏结论的记录不参加这两列。空数组只说明当前测试没有测出这类差异。检出方式相同也可能有多种原因，仍需回查具体波形。

帧长练习中，95 ns 的同一条溢出断言对应三种改动。先用无背压的 15 字节帧测边界比较，再让 3 字节帧的首拍受阻一次，测计数使能。两项都失败时检查两个条件。保留原公开用例和独立计分板，检查修复后是否同时通过。[练习清单](../scripts/rtl-check/examples/evaluation/axis-length-diagnosis.json) · [对照激励](../scripts/rtl-check/examples/evaluation/axis-frame-length/axis_length_probe_tb.sv) · [结果判读](project-guide.md#区分触发同一断言的帧长故障)

### 检查上游故障是否掩盖了下游故障

空的 `contrasts` 只说明已跑的公开激励未能把这组故障分开。先核对各格的编译参数、首条断言和实际读数。若怀疑上游截位限制了下游可达范围，保留原失败副本，单独修复上游，在相同输入下再次检查下游。需要断言两个设计在接口上等价时，写明初始条件、输入约束、有效载荷的比较条件和证明范围。

在[奇数位宽练习](../scripts/rtl-check/examples/evaluation/symmetric-fir-widths.json)中，仅缩窄预加器和同时缩窄两级的 5 位版本，都在 65 ns 把 −16 算成 −9。只恢复预加器后，双故障副本输出 15。这个新读数暴露了累加器溢出。原始 8 位用例对两处错误都不敏感。[可复跑的掩盖关系证明](../scripts/rtl-check/tests/fir-width-masking.ps1)在 5、7、9、11 位分别检查同步复位基例、一步归纳、有效输出、满载受阻可达以及修复后的差异。

## MCP 项目连接

- 配置新的 MCP 连接读「通过 MCP 调用」。将服务的 `--workspace` 指向目标工程所在的工作区。

## MCP 原生回归

从 Skill 的 `scripts/rtl-check/mcp/` 运行 `npm ci --ignore-scripts`，再执行 `npm run --silent test:native -- --out-dir <产物目录>`。需要全量本机验收时追加 `--require-all`。该命令运行现有 stdio 套件，从 Node 测试进程的 `PATH` 查找 `pwsh`、`iverilog`、`vvp` 和 EDA 工具，并把选中的路径传给用例。可用 `--yosys`、`--quartus-map`、`--pds-shell`、`--gowin-shell` 和 `--modelsim-bin` 显式指定路径。ModelSim 目录应包含 `vsim`、`vlog` 和 `vlib`，Yosys 可用本机的 `yowasp-yosys`。参数优先于套件现有的 `RTL_TEST_YOSYS`、`RTL_TEST_QUARTUS`、`RTL_TEST_PANGO`、`RTL_TEST_GOWIN`、`RTL_TEST_MODELSIM_BIN` 环境变量。

`summary.json` 记录本次命令、工具路径、缺少的工具、套件摘要、用例计数和 `native.tap` 的路径与摘要。`passed` 代表整套本次通过。普通运行中 `partial` 表示实际还有跳过或 TODO，逐项查 `test.skippedCases` 和日志。`--require-all` 遇到缺少必需工具或路径无效会以退出码 `2` 停在预检，实跑出现跳过、TODO 或失败则以退出码 `1` 结束。截断的日志对应 `unverified`。原生回归使用测试项目副本。 [回归入口](../scripts/rtl-check/mcp/test/native.mjs) · [stdio 套件](../scripts/rtl-check/mcp/test/server.test.mjs) · [Node TAP 报告](https://nodejs.org/docs/latest-v20.x/api/test.html#test-reporters)

可用只含 PowerShell 和 Icarus 的 PATH 练习一次普通运行，再接入本机 EDA 工具运行 `--require-all`，对照哪些病例进入了实际厂商流程。cocotb 的回归按操作系统和模拟器选环境，并在测试步骤使用对应的模拟器。Starware 的课程从 7:01 演示把本地模拟放进 GitLab 作业。 [cocotb 回归配置](https://github.com/cocotb/cocotb/blob/1e3b1e0364b67b398a9f1dfd5f603699389c288e/.github/workflows/regression-tests.yml#L60-L75) · [FPGA meets DevOps 7:01](https://www.youtube.com/watch?v=CLCV4IVZrBw&t=421s)

### 并行执行原生回归

在相同 MCP 目录追加 `--jobs 3`，让工具按原生后端运行独立子进程。PDS、Quartus、Gowin EDA、ModelSim、形式验证和通用用例有各自的组，组内用例按原顺序执行。每组创建独立的 MCP 服务和工程副本。`--jobs` 默认是 `1`，并行上限取指定值和组数中较小的值。

并行报告的 `test.logPath` 指向 `native-groups.json`。这个索引列出每组 TAP、测试事件和注册清单的路径及摘要，并记录墙钟耗时。汇总按完整用例路径核对原生测试事件与 TAP 计数，共享父测试只计一次。缺失、重复、分组不匹配或计数不一致时，结果为 `unverified`，退出码为 `2`。`--require-all` 沿用对跳过、TODO 和失败的验收规则。

验证耗时变化时，使用同一工具配置分别运行 `--jobs 1` 和 `--jobs 3`，核对每个用例的路径与结果，再比较墙钟时间。 [Node 自定义测试报告](https://nodejs.org/docs/latest-v20.x/api/test.html#custom-reporters) · [LLVM lit 并行执行实现](https://github.com/llvm/llvm-project/blob/9d69e21a0043136cd72fd9d9e54df04c71459765/llvm/utils/lit/lit/run.py#L149-L183) · [GitHub Actions 矩阵与产物课程](https://www.youtube.com/watch?v=f0qMXTd9aZ0)
