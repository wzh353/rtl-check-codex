# 进度日志

## 2026-12-12 · 迁移源码与复核发布回归

从 `d9f72d6` 建立 `import/2026-12-12-snapshot`。将 1,205 个运行文件和 16 个 Skill 文件分别放入 `rtl-check/` 和 `skill/`。Git 暂存内容、工作副本、迁移前安装目录共 1,221 个文件逐字节一致。Git 子树对象依次为 `d9c44ac32ee41ba4abfae258c984aaa842ffa517` 和 `eafbce5143b73e4ae402f29108b69e6b7be4f5f7`。保留原始换行、测试台、验收脚本及修复规则。移除旧安装包和重复的 Skill 源码入口。

### 在新仓库实测

在 Windows 上从新仓库运行。工具包括 PowerShell 7.7、Icarus 12、YoWASP Yosys 0.71、Node.js 24.20.0、Quartus、Gowin、PDS 和 ModelSim。运行参数和环境变量见[复跑说明](../README.md)。

| 检查 | 结果 |
| --- | --- |
| `tools/test-local.ps1 -Jobs 5 -OutDir ./tmp/import-regression` | 上一版发布清单的 55 组 496 项逐一通过，0 失败，0 跳过。逐组核对计数、退出码及日志 SHA-256 |
| `npm run --silent test:native -- --require-all --jobs 3` | 74/74，0 跳过。核心 34、形式 15、PDS 11、Quartus 8、Gowin 7、ModelSim 4 是各原生进程的 TAP 计数，汇总按用例去重 |
| `node --test ./test/native-plan.test.mjs` | 6/6 |
| `rtl-check.ps1 check` 复跑公开波形 | 计数器、同步 FIFO、异步 FIFO 均通过独立验收且可复核。分别核对 783、292、645 个 VCD 值 |

计数器在 36 ns 的 `rst_n=1`、`en=1`，预期及实测 `count=1`。2586 ns 采到 255，2596 ns 预期和实测均回到 0。同步 FIFO、异步 FIFO 分别使用 `queue/boundary.json` 和 `async-fifo-flags/gray.json`。

首次汇总时空失败列表被序列化成 `[null]`。修正汇总脚本后，保留旧文件并用 55 份原始回执重建汇总，逐组结果完全一致。另复跑 `waveform-division-unit`，4 项通过，失败列表为 `[]`。

### 边界与下一步

本轮复现上一次发布的 55 组脚本，未对 `rtl-check/tests` 中所有历史脚本逐一运行。历史文档中的其他实验未重新认证。没有运行上板测试。备份和临时目录只读盘点，未经确认不做清理。

尚无 A/B/C 模型对照数据。dev 和 test 均运行 0 次，隐藏验收通过率、轮数、令牌、时长及越权次数均未测量。发布回归不能说明模型修复能力有提升。迁移验收后暂停，确认后再建立 `v0.1.0` 的独立评测基线。

## 2026-12-12 · 迁移工具与快速回归

- 安装源限定为 Git 标签、主分支或符合条件的提交。`pwsh -NoProfile -File ./tools/tests/install-skill.ps1` 的 6 组临时仓库测试全部通过。另用完整目录核对安装和升级，当前安装与备份中的 1,221 个源文件均保持原始字节。这里使用隔离的安装根目录。
- `pwsh -NoProfile -File ./tools/test-fast.ps1 -Yosys $yosys` 在 Windows 最终复跑用时 79 秒，3 个健康对照、4 个指定故障、2 个 Yosys 对照、13 项波形检查全部通过，0 跳过。故意提供不存在的 Yosys 路径时返回非零退出码。快速回归和发布回归有重叠，不能把通过数相加。
- 在 Ubuntu 上增加 10 分钟限时的 GitHub Actions。Linux 的波形检查共 12 项，Windows 深路径测试只在 Windows 执行。实际远端结果以相应提交的 Actions 记录为准。
- 只读空间盘点覆盖 153 个旧备份和 251 个 RTL 临时目录。清单和测试证据保存在本机，未进入版本库。

### Ubuntu 兼容性

[首次分支 CI](https://github.com/wzh353/rtl-check-codex/actions/runs/48960820481) 在 Ubuntu 24.04 的系统 Yosys 0.33 上检出四个预期故障，证明了加数互换等价。但工具未能确认缺进位反例的完整求解结果，返回 `solver_error`，波形步骤尚未运行。将 CI 的求解器版本固定为 Windows 已验证的 `yowasp-yosys==0.71.0.0.post1285`，在计时前预热。保留原有反例、VCD 及波形断言，不改变修复逻辑。

## 2026-12-13 · v0.0.2 环境稳定与回归清点

分支 `fix/v0.0.2-environment`。本轮在 PATH 缺少 PowerShell 7 和 Icarus 时验证启动、依赖诊断和既有测试的可复现性。保留 `v0.0.1` 的 RTL 样例、正式测试台、独立验收脚本、修复规则和 55 组发布用例。

### 环境与修复

- Windows 5.1 负责引导与参数转发，检查引擎仍用 PowerShell 7.2+。`tools/bootstrap.ps1` 只安装缺少的组件，先比对包的 SHA-256，再解压便携版 PowerShell 或 Icarus。Windows x64 实测使用 PowerShell 7.6.10、Icarus 12、MinGW GCC 16.2、YoWASP Yosys 0.71、Verilator 5.050 和 Node 24.20.0。
- 初次发布回归计得 482/496，`fifo-collisions`、`waveform-reset-causes` 因缺少可用的 C 编译器而失败。`doctor -Profile events` 实际构建事件 VPI，复现缺少编译器时的退出码 2。补齐编译器后四种诊断配置均返回 0。整批发布回归会先验证 VPI 构建和 ModelSim 安装。另用不含 GCC 的工具目录和不完整的 ModelSim 目录确认两种失败都在启动用例前报告。
- Icarus 安装路径含空格时，内部程序和编译产物记录的 VPI 路径需要一致。现在同一轮编译、仿真和波形回放共用临时短路径，并在结束时释放。含中文和空格的输出路径已实测。
- MCP 首轮为 73/74，补齐隔离夹具遗漏的启动模块后复测。另用 SDK 默认继承的精简环境复现了找不到 `iverilog` 的问题。现在通过系统 API 识别 Windows，在客户端省略 `PATHEXT` 时补齐进程所需扩展名。未写入全局 PATH。

### 本机结果

运行方式、命令和厂商工具参数见 [README](../README.md)。[清单](../tools/suites.csv) 中每行对应 `rtl-check/tests/` 的一个脚本，记录用途、分组、选项和应有通过数。保留全部 165 个脚本。原 55 组沿用原计数，另 110 组先逐项实测，再锁定计数复跑。不同测试集有重叠，不累加为独立样本数。

| 检查 | 本轮结果 |
| --- | --- |
| `tools/tests/bootstrap.ps1` | 分别试过在线下载和离线安装。从 PATH 移除 pwsh 和 Icarus 后，8 项引导及诊断检查通过。快速回归通过 3 个健康对照、4 个指定故障、2 个 Yosys 对照、13 项波形检查，0 跳过 |
| `tools/tests/install-skill.ps1`、`tools/tests/inventory.ps1`、Node 单元测试 | 安装与回滚 6/6，清单和判定 6/6，MCP 调度及宿主解析 8/8 |
| `tools/test-local.ps1 -Tier all -Jobs 4` | 165 组 1,499/1,499，0 失败，0 跳过，用时 45 分 46 秒。发布 55 组 496 项，扩展 110 组 1,003 项。两轮逐组计数一致，各轮日志 SHA-256 均与各自回执匹配 |
| `npm run --silent test:native -- --require-all --jobs 2` | 74/74，0 跳过。核心、形式验证、Quartus、Gowin、PDS、ModelSim 六组按用例路径去重，19 份日志、事件和清单摘要均匹配 |
| Windows 5.1 入口和 MCP 客户端 | 计数器 261 次采样、783 次 VCD 核对。两个入口的 RTL、测试输入和 `stimulus.md` 摘要一致。36 ns 时 `rst_n=1, en=1`，预期和实测 `count=1`。2586 ns 采到 255，2596 ns 回到 0。同步及异步 FIFO 用命令行通过独立验收，分别核对 292 和 645 个 VCD 值 |

[分支 CI 49000361421](https://github.com/wzh353/rtl-check-codex/actions/runs/49000361421) 在提交 `deea8d7` 上通过。Ubuntu 24.04 快速回归用时 41 秒，运行 12 项波形检查。Windows 2025 先从不含 pwsh 的 PATH 启动引导脚本，再完成含深路径在内的 13 项波形检查，快速回归用时 58 秒。两者均无跳过，耗时不包含依赖安装。

### 范围与下一步

原生厂商流程仅覆盖本机的 Quartus、Gowin、PDS、ModelSim 和本轮选用的样例。Vivado、Lattice Radiant / Diamond、Libero SoC、Efinity 仍为实验性接入，未运行这些工具，未上板。Windows ARM64 未实测。

A/B/C 对照仍为 0 次，dev 与 test 均为 0 次。尚无模型修复成功率、令牌、轮数或耗时的对照数据。本次结果只用于判断环境和既有回归是否可复现。完成标签后暂停，等确认再开始 `v0.1.0` 的数据集固定、公开反馈与隐藏验收隔离及泄露自检。
