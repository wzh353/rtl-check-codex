# RTL 检查与 Codex 自动修复

从 Skill 的 `scripts/` 目录运行以下命令。工具使用 PowerShell 7.2+，默认调用 Icarus Verilog 的 `iverilog` 和 `vvp`，也可选择 ModelSim。自动修复还需要已登录的 Codex CLI，可用 `codex login status` 检查。

Skill 包的 `SKILL.md` 提供通用运行方式和任务入口。仿真修复、评测、波形、总线、串行接口、RAM、CDC、厂商实现和形式验证分列在 `references/` 的专项页。需要完整配置或可运行例子时，可按专项页给出的标题或字段在本指南中查找。

### 核实修复进程使用的模型

修复子进程使用 `--ignore-user-config`。在 `repair`、批量修复或 `rtl-evaluate.ps1 -Mode repair` 上加 `-Model <模型名>` 可以显式选择模型，MCP 对应 `model`。每轮 `attempts[].codexInfo` 的 `requestedModel` 记录显式请求，`reportedModel` 和 `cliVersion` 来自该进程在本次运行输出的会话头。缺少相应信息时字段为 `null`。模型和服务等级分别核对。

`codex_error` 对应的 `failureReason` 可为 `model_unsupported`、`timeout` 或 `process_error`。遇到模型被拒时，先查同一终端的 `Get-Command codex -CommandType Application -All`，用各个程序的 `--version` 对照报告中的 `codex.executable`。切换本次运行使用的 CLI 时，保留模型名、输入摘要和原修复文件范围。重试后查看本轮会话头和独立验收结果。完整进程日志位于本地报告中 `attempts[].codex.stdout` 和 `attempts[].codex.stderr` 指向的文件，后者可能包含发给模型的公开工程上下文。 [Codex CLI 会话头和提示记录](https://github.com/openai/codex/blob/main/codex-rs/exec/src/event_processor_with_human_output.rs#L252-L274) · [诊断测试](../scripts/rtl-check/tests/codex-diagnostics.ps1)

### 从末拍背压练习检查测试覆盖

先比较不同测试的检出能力。缓冲器练习中，按已交付数据检查可以通过，逐拍监视在 **25 ns** 检出被隐藏的帧尾。仲裁器练习中，末拍遭到背压时发生提前换源，末拍用例在 **35 ns** 检出，独立历史检查在 **75 ns** 检出。不同测试的激励和仿真起点各自独立。 [缓冲器测试台](../scripts/rtl-check/examples/evaluation/skid-stream/stream_tb.sv) · [仲裁器测试台](../scripts/rtl-check/examples/evaluation/frame-arb/frame_arb_tb.sv) · [课程的握手时序](https://www.youtube.com/watch?v=GyYmSZZor1s&t=136s) · [课程的末拍故障](https://www.youtube.com/watch?v=GyYmSZZor1s&t=452s)

```powershell
pwsh -NoProfile -File './rtl-check/rtl-evaluate.ps1' -Manifest './rtl-check/examples/evaluation/skid-stream.json' -CaseId hides-stalled-last -Mode testbench -Json
pwsh -NoProfile -File './rtl-check/rtl-evaluate.ps1' -Manifest './rtl-check/examples/evaluation/frame-arb.json' -CaseId releases-stalled-tail -Mode testbench -Json
```

在按字节验证帧内容时，按 `TKEEP` 丢弃无效字节，并为每次接受的 `TLAST` 单独记录包边界。对照 `axis-stream.json` 中的 `comparisons` 和 `handshakes.json` 中的原始引脚，可以区分丢失的有效字节、空尾拍和仅在阻塞期间变化的标志。 [cocotbext-axi 的字节筛选](https://github.com/alexforencich/cocotbext-axi/blob/master/cocotbext/axi/axis.py#L126-L148) · [位宽转换回放](../scripts/rtl-check/examples/evaluation/axis-narrow/stream-waveform.json)

### 验证 MCP 的本机 EDA 接入

安装 MCP 依赖后，可在 `mcp/` 运行 `npm run --silent test:native -- --out-dir <产物目录>`，查本次报告中的工具路径、用例计数、跳过原因和原始 TAP 日志。使用 `--require-all` 时，本机工具缺失、回归失败或存在跳过都会返回非零退出码。测试预检可从当前终端的 PATH 定位工具，或按 Skill `references/evaluation.md` 的参数指定 Yosys、Quartus、PDS、Gowin EDA 和 ModelSim。 [本机回归入口](../scripts/rtl-check/mcp/test/native.mjs)

## 可选的 Verilator 预检

在配置中加入 `lint` 对 DUT 做预检，代码片段中的模块名和参数来自有符号饱和加法样例。

```json
"lint": {
  "top": "signed_sat_add",
  "parameters": {"WIDTH": 8},
  "warningsAsErrors": ["WIDTH"]
}
```

Verilator 可从 PATH 定位，也可在 `lint.executable` 写绝对路径。预检使用配置列出的 RTL 和共同宏、头文件目录。规则命中会在 `initial.lint` 给出原始诊断，首条错误的路径、行列和子规则也能从 MCP 查看。预检通过后执行同一份原仿真和独立验收。 [预检样例](../scripts/rtl-check/examples/evaluation/signed-saturating-add/rtlcheck.json) · [位宽故障清单](../scripts/rtl-check/examples/evaluation/signed-saturating-add.json)

## 可选的 UART 帧波形验收

对 8N1 回放启用 `waveformAcceptance.verifyVcd`，用 `waveformAcceptance.uart` 选择采集的 RX 信号和实际位周期。可以配置复位及接收断言，用停止位中心到实际检查输出的最大延时配对。报告给出 `uartLedgerPath` 和 `uartCounts`，其中逐位记录来自同一份 VCD，原断言的驱动时刻、采样时刻和预期值仍在 `stimulus.md`。GTKWave 视图会预选 RX、复位、接收有效、帧错误与数据。

本例位周期为 80 ns。低停止位在 1600 ns 由线端判定，测试台在 1606 ns 实际检查到 `frame_error=1`。故障用例在持续低电平时过早重新开始接收，额外回归会捕获重复帧错误。 [UART 工程配置](../scripts/rtl-check/examples/evaluation/uart/frame-acceptance.json) · [故障练习清单](../scripts/rtl-check/examples/evaluation/uart-frames.json)

## MCP 原生回归并行执行

在 `mcp/` 目录中运行 `npm run --silent test:native -- --require-all --jobs 3`。并行模式按工具分组，每组使用独立 MCP 服务和工程副本。打开本次 `summary.json` 的 `test.logPath` 可查看组索引、逐组日志和完整用例路径。用 `--jobs 1` 运行串行对照。 [原生回归入口](../scripts/rtl-check/mcp/test/native.mjs)

## 检查并修复样例

样例是一个同步 8 位计数器，故意将每次加一写成了加二。主测试台检查复位、使能、保持和溢出回绕。独立验收还确认复位只在时钟上升沿生效。

```powershell
$tool = './rtl-check/rtl-check.ps1'
$config = './rtl-check/examples/counter/rtlcheck.json'

# 编译并运行自检，打印首个失败周期及期望值、实际值。
pwsh -NoProfile -File $tool check -Config $config

# 让 Codex 提出修改并跑回归，保留可供审查的候选文件。
pwsh -NoProfile -File $tool repair -Config $config -RepairFile counter.sv

# 回归通过后，将候选文件写回指定 RTL。
pwsh -NoProfile -File $tool repair -Config $config -RepairFile counter.sv -Apply
```

样例第一次检查应报 `cycle=3 rst_n=1 en=1 expected=1 actual=2`。复制样例目录后执行带 `-Apply` 的命令，可以保留原始故障样例。

## 通过 MCP 调用

MCP 服务使用本地 stdio，暴露 `check` 和 `repair` 两项工具。两项都复用下文的项目 JSON、PowerShell 检查和本机 EDA 工具。修复仍使用本机已登录的 Codex CLI。服务需要 Node.js 20 或更新版本。

独立工程可以通过以下命令为单次会话连接 MCP。把 `$toolkitRoot` 换成 Skill 中 `scripts/rtl-check` 的绝对路径。

首次连接时安装服务依赖。在目标工程所在目录运行下列命令，`$toolkitRoot` 指向工具目录。随后可为一次 Codex CLI 会话连接服务。 [Codex MCP 配置说明](https://developers.openai.com/codex/mcp)

```powershell
$toolkitRoot = (Resolve-Path ./rtl-check).Path # 工具在工程外时填写绝对路径
$projectRoot = (Get-Location).Path
$mcpDir = Join-Path $toolkitRoot 'mcp'
$npm = if ($IsWindows) { 'npm.cmd' } else { 'npm' }
& $npm ci --prefix $mcpDir
if ($LASTEXITCODE -ne 0) { throw 'MCP 依赖安装失败' }

$server = Join-Path $mcpDir 'server.mjs'
$mcpOptions = @(
    '-c', 'mcp_servers.rtl.command="node"',
    '-c', ('mcp_servers.rtl.args=' + (ConvertTo-Json -InputObject @($server, '--workspace', $projectRoot) -Compress)),
    '-c', 'mcp_servers.rtl.tool_timeout_sec=1800',
    '-c', 'mcp_servers.rtl.env_vars=["QUARTUS_ROOTDIR","MGLS_LICENSE_FILE","PANGO_LICENSE_FILE"]'
)
codex @mcpOptions
```

检查故障样例时调用 `check`。在其他工程中，把示例的 `configPath` 换成目标配置相对 `$projectRoot` 的路径。

```json
{"configPath":"rtl-check/examples/counter/rtlcheck.json"}
```

调用 `repair` 会生成并验收候选预览。样例只有一个要修的文件，参数里显式指定它。

```json
{"configPath":"rtl-check/examples/counter/rtlcheck.json","repairFile":"counter.sv"}
```

写回前，用副本测试并审查候选。把成功结果中的 `previewReport` 传给同一个工具，显式设 `apply: true`，并复用那次的 `configPath` 和修复范围。系统复检后写回同一份候选，该调用的模型调用数为零。也可以在一次 `repair` 调用中设 `apply: true`，让这次生成并验收的候选直接写回。

- 两项工具都接受 `outDir`、`timeoutSeconds` 和 `expectedInputSha256`。把 `check` 返回的 `inputSha256` 作为后续 `repair` 的 `expectedInputSha256`，输入变动时流程会在仿真和模型调用前停止。相对的配置、预览报告和输出路径以服务的工作区为基准，`repairFile` 相对配置目录。
- `repair` 可以设置 `maxAttempts`、`codexTimeoutSeconds` 和 `model`，这些参数用于生成新候选。传入 `fast: true` 会在每次生成候选时请求优先服务档位。支持 MCP 进度通知的客户端可查看准备、仿真回归、综合、独立验收和修复阶段。取消可停止正在运行的工具，并在输出目录保存终止报告。已进入文件替换的写回会完成事务。
- 结果包含 `status`、`stage`、`initial`、候选摘要、`modelCalls` 及本地 `reportPath`。`initial.engine` 是仿真器，`initial.hardwareEngine` 是已运行的硬件工具。功能网表回放的摘要见 `initial.netlist`。其中 `engine` 和 `simulator` 分别给出生成网表的厂商工具与回放仿真器，`binding.source` 给出实际展开的网表路径，`netlistSha256` 可用于核对网表副本。声明的 DUT 未展开时，`reason` 为 `instance_not_elaborated`，`binding` 为空。候选的相同证据在 `attempts[].check.netlist`。执行时序检查后，`initial.timing` 提供结果、原因以及以 ns 计的最差 setup 和 hold 裕量。发现设计故障时返回标准结果 `status: "failed"`，工具执行错误时返回 `isError: true`。配置文件存在时，准备阶段的错误也有本地报告。独立验收只返回状态，完整细节留在本地报告。
- MCP 的 `attempts[].baseRound` 指向本轮采用的 RTL。值为 `0` 时读 `initial`，否则读取对应轮次的 `check`。`regressedReplay` 标出被候选破坏的回放用例与时序条件。`initialNetlistFailure` 的原始断言包含测试台行号、实际检查时刻和时间单位。用它与 `baseRound` 指向的失败对照。波形取值和较早时刻的原始样本可从 `reportPath` 读取。
- MCP 简报的 `initial.firstError` 或 `attempts[].check.firstError` 提供仿真首错的计时值。Icarus 的 `simulationTimescale` 表示每个刻度的时长。超出简报整数精度时，从 `reportPath` 查实际日志中的 `Time` 和原生数值。
- 已配置 GTKWave 波形验收时，`waveformAcceptance` 返回导出状态、输入摘要、采样数量、各产物路径和打开命令。

输入快照复制与多文件写回共用一把锁，避免一次检查读到两个版本的 RTL。复制完成后释放锁，各案例随后可并行运行 EDA。

## 接入自己的设计

把 `rtlcheck.json` 放在能覆盖所有输入的项目目录里。以下字段中的路径均相对配置文件所在目录。

```json
{
  "top": "fifo_tb",
  "sources": ["rtl/fifo.sv", "rtl/memory.sv"],
  "repairFiles": ["rtl/fifo.sv", "rtl/memory.sv"],
  "testbenches": ["sim/fifo_tb.sv"],
  "includeDirs": ["rtl/include"],
  "supportFiles": ["rtl/include/widths.svh", "sim/vectors.hex"],
  "defines": ["SIMULATION=1"],
  "specification": "fifo-spec.txt",
  "passMarker": "RTL_CHECK_PASS",
  "validation": {
    "top": "fifo_validation_tb",
    "testbenches": ["sim/fifo_validation_tb.sv"],
    "supportFiles": ["sim/validation_vectors.hex"],
    "passMarker": "VALIDATION_PASS"
  }
}
```

必填字段为 `top` 和 `sources`。

- **编译检查**省略 `testbenches`，将 `top` 设为设计顶层模块名。
- **功能检查**填写 `testbenches`，将 `top` 设为测试台模块名。工具保存编译和仿真日志。仿真通过要求测试流程正常结束、无断言错误，并且测试台打印完整的成功标记行。Icarus 编译开启 `-Wall`。
- **仿真输入**把 include 指令用到的头文件以及 `$readmemh` 等用到的数据文件写入 `supportFiles`。仿真的工作目录是配置目录结构的副本，文件的相对位置保持一致。
- **仿真专用源码**用 `simulationSources` 列出厂商行为模型等 `.v` 或 `.sv` 文件。所有仿真套件都会先编译这些文件。综合使用 `sources` 中的设计源码，Codex 的修改范围也从 `sources` 中选择。
- **自动修复**需要自检测试台。用 `repairFiles` 列出可修改的 UTF‑8 `.v` 或 `.sv` 源文件，执行 `repair -Config $config`。显式传入 `-RepairFile` 时，范围收窄为命令上指定的一个文件。`specification` 可给 Codex 补充接口与时序约定。
- **独立验收**用可选的 `validation` 指定一个测试台配置或一组具名用例。各用例继承设计源文件和公共仿真设置，专用数据写入对应的 `supportFiles`。验收测试台要与所有公开测试输入分开。

Icarus 或 ModelSim 报告 `$readmemh` / `$readmemb` 打不开文件时，主测试查看 `initial.memoryLoadFailure`，公开回归查看 `initial.regressions[].check.memoryLoadFailure`。独立验收用对象配置时查看 `validation.memoryLoadFailure`，用具名数组时查看对应的 `validation.cases[].check.memoryLoadFailure`。其中 `file` 是实际请求的路径，`text` 和 `log` 保留原生诊断。直接检查工程时，已有本地文件漏配会填入 `missingSupportFile`，本次以配置错误结束。按出错的套件，将该相对路径加入对应的 `supportFiles`。请求路径在工程里无法定位时，检查保留仿真失败，便于定位 RTL 文件名。ModelSim 的读取告警也会阻止本次仿真被判通过。[Icarus 初始化文件诊断](https://github.com/steveicarus/iverilog/blob/837b0c0e5b1789288edd0fa044cc4c613ad4ec3c/vpi/sys_readmem.c)

## 多套功能回归

在根配置加入 `regressions`，可以用多个测试顶层或同一测试台的不同配置，检查同一个 RTL 候选。

```json
"regressions": [
  {
    "id": "fifo-wrap",
    "top": "fifo_wrap_tb",
    "testbenches": ["sim/fifo_wrap_tb.sv"],
    "defines": ["TEST_DEPTH=16"]
  },
  {
    "id": "fifo-backpressure",
    "top": "fifo_backpressure_tb",
    "testbenches": ["sim/fifo_backpressure_tb.sv"],
    "supportFiles": ["sim/backpressure.hex"],
    "passMarker": "BACKPRESSURE_PASS"
  }
]
```

根配置先编译并运行主测试，再按顺序运行各套回归。所有回归通过后，才进入已配置的综合、板级和时序检查，最后进行独立验收。项目也可以用根配置做编译检查，再用回归测试台提供自检用例。

每套回归继承公共设计、仿真模型、头文件路径、宏和模拟器。可以追加自己的 `includeDirs` 和 `supportFiles`，用 `defines` 覆盖同名宏，并独立设置 `simulator`、`passMarker` 和 `waveform`。每套使用单独的运行目录，专用输入只随对应套件运行。所有套件与独立验收使用同一份候选源文件。

首个失败的回归会停止该轮检查。`failedRegression` 给出失败用例 ID，`regressionsPassed` 给出此前通过的用例数。Codex 会收到失败用例的诊断和相关测试台。候选若破坏较早通过的用例，后续修复会从此前保留的版本继续。

### 多个独立验收用例

将 `validation` 写成非空数组可以按顺序验收多个独立用例。每个 `id` 唯一，可用同一独立测试台配置不同参数、种子或模拟器。在原来的对象写法中，`validation` 仍直接记录单次检查结果。

```json
"validation": [
  {
    "id": "top-byte-write-first",
    "top": "byte_ram_high_byte_tb",
    "testbenches": ["byte_ram_high_byte_tb.sv"],
    "parameters": { "BYTE_LANES": 4, "WRITE_FIRST": 1 },
    "plusArgs": [],
    "passMarker": "VALIDATION_PASS"
  },
  {
    "id": "top-byte-read-first",
    "top": "byte_ram_high_byte_tb",
    "testbenches": ["byte_ram_high_byte_tb.sv"],
    "parameters": { "BYTE_LANES": 5, "WRITE_FIRST": 0 },
    "plusArgs": [],
    "passMarker": "VALIDATION_PASS"
  }
]
```

`check`、`repair` 和 `apply` 都先通过公开检查，再使用同一份 RTL 快照分别运行各独立用例。数组形式的报告中，`validation.configuredCount` 是配置的用例数，`passedCount` 是已通过数，`cases[].check` 保留各次编译、仿真、断言和已配置的波形。独立用例失败时，本次检查以 `validation_failed` 结束并记录 `failedCase`，故障详情保存在本地报告。所有用例通过后才可接受或写回候选。验收配置和专用输入保留在本地验收流程中，修复上下文使用公开配置与输入。

### 固定仿真运行参数

主测试、公开回归和独立验收可以用 `plusArgs` 传递 Icarus 或 ModelSim 的运行参数。用 `$test$plusargs` 检测开关，用 `$value$plusargs` 读取具体值。种子只有在测试台读取并用于初始化随机状态时才影响激励。

```json
"plusArgs": ["+SEED=11", "+ALWAYS_READY"],
"regressions": [
  {
    "id": "stall-29",
    "top": "elastic_stage_tb",
    "testbenches": ["elastic_stage_tb.sv"],
    "plusArgs": ["+SEED=29"]
  }
]
```

套件省略 `plusArgs` 时继承主测试的参数，设置数组时使用该套件的完整列表，`[]` 会清空。`simulate.arguments` 记录实际传入的参数，失败回放使用同样的列表。波形验收的测试输入摘要也会随所选用例的参数变化。种子和实际用例可同时从原仿真日志和回放日志核对。[弹性寄存级配置](../scripts/rtl-check/examples/evaluation/elastic/rtlcheck.json)

### 仿真展开参数

用 `parameters` 为主测试、公开回归或独立验收配置 `top` 的整数 `parameter`。同一个 RAM 测试台可以展开出深度为 4、每字 1 字节的实例，也可以展开出深度为 5、每字 3 字节的实例。

```json
"parameters": { "DEPTH": 4, "BYTE_LANES": 1, "WRITE_FIRST": 0 },
"regressions": [
  {
    "id": "odd-depth-masked",
    "top": "byte_ram_tb",
    "testbenches": ["byte_ram_tb.sv"],
    "parameters": { "DEPTH": 5, "BYTE_LANES": 3, "WRITE_FIRST": 0 },
    "plusArgs": ["+EXPECT_DEPTH=5", "+EXPECT_LANES=3", "+EXPECT_MODE=0"]
  }
]
```

与主测试同顶层的用例省略 `parameters` 时继承其参数。显式对象使用该用例的完整参数表，`{}` 使用 RTL 默认值。其他顶层省略该字段时使用自己的默认值。测试台可以通过实例参数连接将所选值传给 DUT。此例中的 `+EXPECT_*` 由测试台读取，用于断言实际展开值。[完整 RAM 配置](../scripts/rtl-check/examples/evaluation/ram/rtlcheck.json)

Icarus 在 `compile.arguments` 记录 `-P<top>.<name>=<value>`，ModelSim 在 `simulate.arguments` 或 `elaborate.arguments` 记录 `-g/<top>/<name>=<value>`。工具拒绝覆盖参数时，运行报告的 `error` 和该次检查的 `diagnostic` 给出配置错误详情。失败波形复用该用例的展开参数。Icarus 波形验收把原检查的展开命令纳入测试输入摘要。

## 可选 ModelSim 仿真

主配置可指定 ModelSim，适合需要并发 SystemVerilog 断言的测试台。把示例中的 `binDirectory` 换成本机 `vsim`、`vlog` 与 `vlib` 所在的目录。已把 `vsim` 加入 `PATH` 时可省略该字段。

```json
"simulator": {
  "engine": "modelsim",
  "binDirectory": "C:/EDA/ModelSim/win64"
}
```

每次检查创建独立的编译库，并引用该安装的库映射。编译检查还会加载指定顶层，验证模块及实例能够展开。功能仿真同时核对 ModelSim 的断言诊断、退出状态、运行完成标记和测试台成功行。原生退出码为 0 时，`$fatal`、`$error` 和 `$stop` 仍能阻止通过。

公开回归和独立验收默认继承主测试的模拟器，各套可以用 `simulator` 选择自己的模拟器。结果中的 `engine` 记录该套测试使用的模拟器。ModelSim 使用原生的逐文件编译单元，工程共用宏可通过 `defines` 或显式包含的头文件提供。本机验证使用 ModelSim SE-64 10.7。

Windows 上，ModelSim 的工作路径过深或含中文等非 ASCII 字符时，检查器会通过临时目录联接运行工具。`compile.workingDirectory` 指向实际保留的工作目录，`compile.executionDirectory` 记录当时的工具路径。系统 `TEMP` 或 `TMP` 含非 ASCII 字符时，`vlib`、`vlog`、`vsim` 会共用本次仿真工作目录下的专用临时子目录，报告以 `nativeTempDirectory` 记录其路径。编译日志、仿真日志和 VCD 仍从原输出目录读取。

用初始化 RAM 验证文件路径时，可以从预置地址读出一个已知字，然后在同一时钟沿读写该地址，再读一次。下面教材的 RTL 在碰撞沿读出旧字，下次读才出现新字。这三个样本可分别核对初始化文件、碰撞行为和写入结果。[初始化 RAM 源码](https://github.com/ShawnHymel/introduction-to-fpga/blob/79d2954499873d3a401fb563a4603355212937e9/08-memory/example-02-memory-initialization/memory.v) · [DigiKey 片上存储课程 5:42](https://www.youtube.com/watch?v=CJVMFjonx_s&t=342s)

Yosys 将存储器映射为触发器时，`CLK_POLARITY` 可能是 `1` 或左侧补零的多位二进制 `1`。对单上升沿的有界检查，所有触发器仍须连接已声明的同一个时钟。原生回放遇到 `for` 循环计算参考数组初值时，报告中的 `initializerPreparation` 记录原始诊断、参与计算的单元和准备结果。只有输入均为已知二进制常量、运算受支持且没有组合反馈的初始化逻辑才会折叠。量化表中的除法或取余支持已知非零的字面除数。RAM 数据中的字面 `X/Z` 可以原样保留。初值依赖外部引脚、反馈环或未决除数时，回放可能显示 `inconclusive`，可按 `selectionPath` 和原始 Yosys 日志定位。[含同址读写和四态比较的回归](../scripts/rtl-check/tests/formal-ram-clock.ps1)

原生回放保留定长数组的读写语义。以 `8'hA4` 至 `8'hA7` 初始化一个四字数组，地址 `0x` 或 `1z` 读出 `xxxxxxxx`，与该读值相关的比较可以是未知。Yosys 的 SAT 模型会把数组读口映射为多路选择器。在分析仿真证据时，用 `observationsPath` 或 `gtkwPath` 核对对应的原生采样。同步读的回归还检查非零起始下标、越界读写和高阻写地址对下一拍的影响。[数组回归](../scripts/rtl-check/tests/formal-array-replay.ps1) · [Yosys 的读口映射源码](https://github.com/YosysHQ/yosys/blob/b4c586fd37d0ec61bb38fc1a85fd6a2fde48fcd1/passes/memory/memory_map.cc#L282-L318) · [Silicon Ages 四态仿真课程](https://www.youtube.com/watch?v=ppLZHRb-Scs)

### UVM 计分板与严重性统计

适用于 Accellera 默认报告服务器的终端输出。在相应主测试、公开回归或独立验收用例上设置 `"requireUvmSummary": true`。此字段按用例配置。ModelSim 或 Questa 可以在该用例设置 `"simulator": {"engine":"modelsim","libraries":["mtiUvm"]}`。`libraries` 按配置顺序传入编译和仿真的 `-L`，支持安装中已映射的逻辑库名和预编译库目录。把 `mtiUvm` 换成工程实际使用的库。普通 Icarus 测试台可继续担任独立验收。

检查器自动识别标准 UVM 错误事件和严重性统计。即使出现通过标记、模拟器退出码为零，只要看到实际的 `UVM_ERROR`、`UVM_FATAL` 事件或非零错误计数，用例都会失败。只有警告时仍可通过。已要求的统计未输出，或已识别的统计缺行、重复、格式异常时，返回执行错误；有实际错误证据时保留失败判定。定制报告服务器若使用其他格式，须针对原输出单独验证。

从失败用例的 `uvmReport` 读取 `counts`（最后一份完整统计）、`firstNonzero`（首个非零错误计数与日志行）、`firstEvent`（首条可定位的错误或致命事件）。多次打印统计时保留早期失败证据。计分板通过 `UVM_COUNT` 隐去消息时，仍可根据统计拒绝验收。事件中带有源文件和行号时，公开修复提示会附上原位置。时间只有数值时，报告保留原文字；显式时间单位可用于失败波形定位。报告服务器的严重性表和后面的按 ID 表分别统计。[Accellera 报告服务器](https://github.com/accellera-official/uvm-core/blob/78c06547a2a0a29b3dc9dcafae62b75b2ff61544/src/base/uvm_report_server.svh#L983-L1008) [The UVM Primer 第 19 讲，报告动作](https://www.youtube.com/watch?v=LJ4PsiIjIoQ&t=409s)

[位计数练习](../scripts/rtl-check/examples/evaluation/popcount-uvm/rtlcheck.json) 的公开计分板检查零输入、最高位、全一与混合掩码，结束时打印完成标记。独立测试台逐个清除最低置位，穷举全部 65,536 个 16 位输入，核对计数、空掩码标志和独热标志。支持参数 `WIDTH >= 1`，输出位宽为 `$clog2(WIDTH+1)`。[三个故障](../scripts/rtl-check/examples/evaluation/popcount-uvm.json) 分别覆盖满量程、最高位和零输入。题目及实现参考来自 [HDLBits Popcount255](https://hdlbits.01xz.net/wiki/Popcount255) 和 [PULP Common Cells](https://github.com/pulp-platform/common_cells/blob/e73baaec2ca665cd80c3c384e9258e35242b829c/src/cc_popcount.sv)。

## 失败波形

在主配置、回归套件或 `validation` 里加 `waveform`，选择测试台层级下的信号。`maxEvents` 默认为 12，范围为 1 至 32。单套测试最多选择 16 个信号。

```json
{
  "waveform": {
    "signals": ["counter_tb.clk", "counter_tb.rst_n", "counter_tb.en", "counter_tb.dut.count"],
    "maxEvents": 12
  }
}
```

当 Icarus 或 ModelSim 报告带时间戳的仿真错误时，工具用同一份输入快照和候选修改回放，并生成 VCD。回放的错误内容、模块实例、时间戳和退出码都一致时，报告保留截至该时间戳的信号值及最近变化。ModelSim 的失败时间会换算为 VCD 刻度，逐位记录的总线会按声明顺序重组。同一刻度内的调度顺序以模拟器的原始诊断为准。

`waveform.trace.events` 保留最近一段变化，`signalTransitions` 额外记录各信号在失败刻度之前及该刻度的最近两次可见变化。按 `timescale` 换算 `tick`。时钟边沿密集时，可以用后一组记录回看较早的输入脉冲或控制切换。Windows 下较深的 Icarus 和 ModelSim 工作目录使用临时短路径，日志和波形仍保存在原输出目录。

`waveform.trace.valuesBeforeFailure` 记录失败刻度之前最后可见的信号值，`values` 记录失败刻度结算后的 VCD 值。修复提示会附带同刻度发生变化的信号前值。以定点舍入题为例，35 ns 的断言记录上一笔输出为 `0`，同一上升沿写入的下一笔输出是 `3`。先读断言确定实际采样值，再用两个字段检查该刻度前后的变化。[定点舍入故障清单](../scripts/rtl-check/examples/evaluation/rounding.json) · [Icarus VCD 实现](https://github.com/steveicarus/iverilog/blob/837b0c0e5b1789288edd0fa044cc4c613ad4ec3c/vpi/sys_vcd.c)

主测试的精简波形会提供给下一轮修复，独立验收的波形保留在本地。原始仿真决定功能结果。若回放异常、断言不同或达到 32 MiB 的抓取上限，查看 `waveform.status` 及回放日志。超过 128 位的信号摘要记录低 128 位，完整输出可在 VCD 中查看。

## 可选的 GTKWave 波形验收

从 Skill 的 `scripts/` 目录运行计数器样例。它使用现有的公开测试台和独立验收测试台，并加上单独的只读观察模块。

```powershell
pwsh -NoProfile -File ./rtl-check/rtl-check.ps1 check -Config ./rtl-check/examples/evaluation/counter/waveform-acceptance.json
```

`waveformAcceptance` 默认选择主测试。设置 `regression` 可改为一个公开回归 ID。所选用例需要自检测试台，导出沿用该用例配置的 Icarus 或 ModelSim 仿真器。[ModelSim 计数器配置](../scripts/rtl-check/examples/evaluation/counter/waveform-acceptance-modelsim.json)

```json
{
  "waveformAcceptance": {
    "observer": "counter_wave_observer.sv",
    "observerTop": "counter_wave_observer",
    "signals": ["counter_tb.clk", "counter_tb.rst_n", "counter_tb.en", "counter_tb.dut.count"],
    "expectedSource": "reference_model",
    "verifyVcd": true,
    "locations": {
      "step": { "file": "counter_tb.sv", "anchor": "if (count !== expected_count)" }
    }
  }
}
```

检查、修复预览或写回复检通过后，导出使用已验收的 RTL 快照、原测试台和原仿真参数。观察模块只在这次复跑中编译。Icarus 观察模块可用 `$simtime()` 记录 VCD 刻度。ModelSim 使用 `-t fs` 运行，观察模块声明 `1fs/1fs` 后用 `$time` 记录相同刻度。`locations` 指向公开测试台中唯一匹配的断言行。计数器样例监听断言前更新的 `cycle`，用独立的 8 位参考模型计算预期值。

观察模块可按行输出以下记录。输入与实测字段用逗号分隔的 `信号名=二进制值`，信号名可用唯一的末级名称或完整层级。缺少预期值用 `-` 或省略对应项，`expectedSource` 可填 `reference_model` 或 `testbench`。

```text
RTL_WAVE_DRIVE|驱动刻度|输入值
RTL_WAVE_SAMPLE|驱动刻度|实际采样刻度|场景|断言ID|预期值|实测值
RTL_WAVE_SEED|种子名|实际种子
RTL_WAVE_SEED|none
```

使用随机种子时，记录测试台实际采用的值。确定性样例使用 `RTL_WAVE_SEED|none`。原测试台、独立验收和观察模块均作为只读输入。

预期字段可以表达逐位约束。例中测试台断言 `(s_valid & s_ready) == accepted`。当 `s_valid=10`、`accepted=00` 时，预期写成 `s_ready=0?`，实测若为 `01` 应保留两位。每个 `?` 表示该位未指定，预期中的 `X`、`Z` 按字面精确比较。全是 `?` 的字段在表格显示「未指定」，部分指定位保留原二进制模式。驱动与实测值使用完整的四态位串。启用 `verifyVcd` 时，所有实测位仍需与原生波形相符。报告中的 `maskedExpectedValues` 和 `unspecifiedExpectedBits` 分别统计含 `?` 的预期字段和其中显式未指定的位数。[按位生成预期值的观察模块](../scripts/rtl-check/examples/evaluation/frame-arb/frame_observer.sv)

设置 `verifyVcd: true` 后，工具用同次回放的 VCD 逐项核对驱动和实测输出，`vcdValueChecks` 记录已核对的值数。默认使用对应时间步结算后的稳定值，例如时钟边沿之后延迟采样的计数器。表格保留测试台实际检查时间。遇到失配，导出状态为 `invalid_evidence`，`diagnostic` 指明核对失败的刻度、信号和原因。[Icarus VCD 回调](https://github.com/steveicarus/iverilog/blob/v12_0/vpi/sys_vcd.c#L166-L215)

ModelSim 可把向量导出成逐位的 VCD 声明。工具按原声明顺序恢复总线用于比对，GTKWave 预选这些位。回放结束时调用原生 `vcd checkpoint`，覆盖端口已经稳定的最后采样时刻。Icarus 和 ModelSim 均支持同刻输出、多个驱动来源、单时钟沿采样以及时钟与异步复位唤醒归因。[ModelSim 同一时间步的变化示范](https://www.youtube.com/watch?v=ps9qS_nJln4&t=122s)

`summary.json` 的 `waveformAcceptance` 记录最终 RTL 摘要、测试输入及参数摘要、观察模块摘要、仿真器、VCD 时基、种子和导出状态。`ready` 表示原断言通过且产物证据齐全。按需运行 `openCommand`，GTKWave 会加载 VCD 和预选信号。用 `stimulus.md` 及同次回放的采样日志向 Codex 提供测试场景，表中保留 `X/Z` 和「未指定」。功能结果继续由原断言和独立验收决定。[GTKWave 打开方式](https://gtkwave.github.io/gtkwave/man/gtkwave.1.html)

### 同一时刻的沿前与更新后采样

在时钟沿到来时，测试台可以先检查当前寄存器值，随后 DUT 的非阻塞赋值在同一仿真时刻更新它。Icarus 将 VCD 更新安排在只读同步回调，波形可以只保留这一时刻的最终值。DDR 练习用测试台事件标记这两处真实断言，观察模块直接读取断言使用的预期值和 DUT 实测值。相关教学覆盖阻塞与非阻塞赋值的执行顺序。[Icarus 源码](https://github.com/steveicarus/iverilog/blob/v12_0/vpi/sys_vcd.c#L166-L215) · [cocotb 仿真时序说明](https://github.com/cocotb/cocotb/blob/v2.0.0/docs/source/timing_model.rst#L72-L93) · [YouTube 仿真事件调度课程](https://www.youtube.com/watch?v=dLiQp9lyVKg)

若断言读取的是本刻度开始前就已稳定的值，在该断言的 `waveformAcceptance.locations` 项下增加 `"vcdSampleEdge": {"signal": "ddr_input_tb.clk", "edge": "posedge"}`，并启用 `verifyVcd`。`signal` 应是 `signals` 中的完整单比特时钟名。`posedge` 要求在采样刻度看到 `0→1`，`negedge` 要求看到 `1→0`。工具核对该刻度前的输出值和时钟变化。其他断言、以及输入的驱动记录均按各自时刻结算后的值核对。`vcdEdgeChecks` 计数时钟沿核对，`vcdSampleEdges.<断言ID>.sampleCount` 计数各位置的实际采样。完整报告保留各位置明细，MCP 摘要返回核对总数。

以下命令可在独立工作目录中运行。设置 `$toolkit` 为工具目录的绝对路径，安装版位于 Skill 下的 `scripts/rtl-check`。需要 PowerShell 7.2+ 和 Icarus 的 `iverilog`、`vvp`。[DDR 采样器配置与三个断言位置](../scripts/rtl-check/examples/evaluation/ddr-input/rtlcheck.json)

```powershell
$check = Join-Path $toolkit 'rtl-check.ps1'
$config = Join-Path $toolkit 'examples/evaluation/ddr-input/rtlcheck.json'
$json = pwsh -NoProfile -File $check check -Config $config -OutDir ./tmp/ddr-trace -Json
$result = ($json -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
$wave = $result.waveformAcceptance
if ($LASTEXITCODE -ne 0 -or $wave.status -ne 'ready') { throw "$($result.error) $($wave.diagnostic)" }
$wave.vcdSampleEdges | ConvertTo-Json -Depth 4
[pscustomobject]@{
    Samples = $wave.sampleCount
    CheckedValues = $wave.vcdValueChecks
    CheckedEdges = $wave.vcdEdgeChecks
    Table = $wave.stimulusPath
    Waveform = $wave.vcdPath
    GTKWave = $wave.gtkwPath
    Log = $wave.samplingLogPath
    OpenCommand = $wave.openCommand
} | Format-List
```

打开 `Table` 对照两行同为 5 ns 的检查。沿前 `rise_q=XXXX`，同一时刻更新后 `rise_q=10`（`1010`）。17 ns 的上升沿把 `rise_q` 从 `10` 改为 `XZ01`，23 ns 的下降沿把 `fall_q` 从 `3` 改为 `01ZX`，另一寄存器保持。全程 12 次采样、30 项值核对、6 次时钟沿核对，独立测试遍历两相输入的全部 256 种二值组合。用 `OpenCommand` 按需查看波形。练习修复时用 `rtl-evaluate.ps1 -Mode repair` 运行下降沿位序颠倒的案例。[DDR 修复清单](../scripts/rtl-check/examples/evaluation/ddr-input.json)

若数据在同一仿真时刻、时钟变化前又经过一次零延迟更新，断言可能读到 VCD 两端都没有的中间值。例如原断言读到 `01`，VCD 的前值和结算值分别为 `00` 和 `11`。这种情况使用 `samplingLogPath` 解释断言。`invalid_evidence` 下已经生成的原始波形可从 `diagnosticVcdPath` 打开。极性不符时，`diagnostic` 会同时列出所需边沿和实际 VCD 的起止电平。可验收的产物入口是 `ready` 报告中的 `vcdPath` 和 `gtkwPath`。

### 在原断言事件保存同刻的不同读数

使用 `vcdSampleEvent` 时，报告中的 `vcdSettledDifferenceSamples` 统计原断言采样值与同刻结束时原始引脚值不同的采样行数。有差异的行在 `event-samples.json` 的 `settledDifferences` 中按完整信号名记录最终引脚值，`values` 保留断言当时的实际读数，`sampledSignals` 给出可在 GTKWave 打开的快照信号。`stimulus.md` 末尾会逐项列出两组值，保留 `X/Z`。原断言和独立验收决定自动通过结果。

当时钟、组合逻辑和寄存器都在同一仿真时刻变化时，同一条断言也可能先后看到两个值。若公开测试台在该检查处已有 Verilog 具名事件，可用 `vcdSampleEvent` 将两次读数保存在同一份 VCD。先通过公开检查和独立验收，再用通过的 RTL、原测试台和仿真参数回放。[粘滞中断状态寄存器练习](../scripts/rtl-check/examples/evaluation/sticky-status/rtlcheck.json) · [NPTEL 的 Icarus 仿真实操（YouTube）](https://www.youtube.com/watch?v=9Wzz--APeLU)

练习中的 `status[0]` 直接反映请求，`status[1]` 保存待处理中断。该练习规定新请求与清除同时出现时，新请求优先。10 ns 时，原断言先读到 `01`，非阻塞赋值更新后再读到 `11`。Icarus 的 DUT 原信号在这个刻度由 `00` 变为 `11`。两个额外采样寄存器把这次断言看到的两个值都留在 10 ns。练习借鉴了 OpenTitan 对实时状态与可清除的中断事件的区分。NPTEL 的课程讲解了事件队列和仿真竞争。[OpenTitan 中断原语](https://github.com/lowRISC/opentitan/blob/8af8842846d7ac09101a2575b924801dff36f072/hw/ip/prim/rtl/prim_intr_hw.sv#L30-L77) · [NPTEL 仿真验证课程（YouTube）](https://www.youtube.com/watch?v=3EmADY-fSaw)

保持 `waveformAcceptance.verifyVcd=true`。在断言对应的 `locations.<id>` 中保留 `file` 和 `anchor`，并加入下列配置。每个检查点可选一种输出采样方式。

```json
"vcdSampleEvent": {
  "trigger": "sticky_status_tb.checked_status",
  "signals": ["sticky_status_tb.status"],
  "slots": 2
}
```

`trigger` 使用原公开测试台下声明为 `event` 的完整路径。`signals` 列出本检查点实际记录的全部输出，使用已选波形中的完整路径。Icarus 回放编译增加 `-pfileline=1`，从实际运行的程序核对探针监听的事件、唯一的同步触发语句以及紧随其后的过程式 `if` 检查或立即断言。`event-samples.json` 的 `triggerLocation` 和 `location` 分别记录触发点和断言行。练习中两处为第 14、15 行。误绑第 22 行的驱动事件时，即使观察日志与独立探针读数一致，导出仍为 `invalid_evidence`。

Icarus 使用配套的 `iverilog-vpi` 及其 C 编译器。本机在独立目录编译随包提供的 VPI 模块，构建日志见 `eventProbeBuild`。探针在仿真开始时订阅真实事件，每次触发时读取 DUT，只向额外的波形寄存器写入序号和采样值。构建环境缺失时，导出状态为 `probe_unavailable`。[Icarus 具名事件的回调实现](https://github.com/steveicarus/iverilog/blob/v12_0/vvp/event.cc#L892-L911)

ModelSim 回放通过 `-linedebug` 在原 `-> event;` 语句和随后的过程式 `if` 或立即断言上设置断点。两处断点在同一实例、同一过程、同一物理刻度命中，指定事件在两个断点之间恰好触发一次。多个实例共用源码行时，按实际命中的实例存入各自槽位。观察模块输出、断点读数和 VCD 槽位逐次核对。`vcdSampleEvents.<检查ID>.binding` 为 `modelsim_breakpoint`。观察模块以 `1fs/1fs` 配合 `$time`，可参考粘滞中断练习。原测试台、独立验收和原始仿真参数仍按输入摘要绑定。[cocotb 的 VPI 调度阶段](https://github.com/cocotb/cocotb/blob/v1.9.2/cocotb/share/lib/vpi/VpiCbHdl.cpp#L455-L557) · [GrowDV SystemVerilog 调度课程（YouTube）](https://www.youtube.com/watch?v=siIu3e0XUwU)

ModelSim 在 0 ns 的 VCD 以初值快照保存信号。回放在相关断点读取同次仿真的 `write list -events` 输出，确认事件计数在两个断点之间增加一次。到达后续断点或结束仿真后，工具核对 0 ns 的全部 delta 和额外触发。`startupEventListPath` 保存包含 delta 序号的 0 ns 原生列表。后续时刻的触发用同次 VCD 核对。`event-samples.json` 的 `pulseSource` 标明 `modelsim_list` 或 `modelsim_vcd`，实测位串均与 GTKWave 的波形槽位核对。测试在 0 ns 结束时，`wlf2vcd` 转换本次 WLF，再用同次 ModelSim 的完整四态读数核对和展开短向量，例如 `0Z`，报告标记 `vcdSource=modelsim_wlf`。[Icarus 初始 VCD 快照实现](https://github.com/steveicarus/iverilog/blob/v12_0/vpi/sys_vcd.c#L223-L251) · [用 ModelSim 观察 delta cycle（YouTube）](https://www.youtube.com/watch?v=ps9qS_nJln4)

原断言的观察日志也需要逐次记录检查。练习在比较后用 `#0` 将执行权交给观察模块。如果测试台在观察模块重新等待前连续触发两次，普通 `always @(event)` 可能只记录一次。出现次数、时刻或读数冲突时，导出状态为 `invalid_evidence`。已有测试台在断言处逐次打印观察记录时，同一刻度的连续触发也可用作核对依据。[公开测试台](../scripts/rtl-check/examples/evaluation/sticky-status/sticky_status_tb.sv) · [观察模块](../scripts/rtl-check/examples/evaluation/sticky-status/sticky_observer.sv)

`slots` 表示同一检查点在一个物理时间刻度内能保存的读数个数，默认 1。探针独立读取选定信号，每次触发给它一个序号，再把原位宽的值写入对应槽位。工具逐次核对观察日志、探针读数、槽位序号及 VCD 值。输入仍按驱动时刻的 VCD 结算值核对，预期输出取自对应断言或参考模型。槽位数不足、漏记一次或位值冲突时，查看 `diagnostic`、`samplingLogPath` 和 `diagnosticVcdPath`。这些信息与主流程的验收结果分别记录。

将 `$toolkit` 设为工具目录的绝对路径，安装版位于 Skill 下的 `scripts/rtl-check`。在可写目录运行下列示例。

```powershell
$check = Join-Path $toolkit 'rtl-check.ps1'
$config = Join-Path $toolkit 'examples/evaluation/sticky-status/rtlcheck.json'
$json = pwsh -NoProfile -File $check check -Config $config -OutDir ./tmp/sticky-trace -Json
$result = ($json -join [Environment]::NewLine) | ConvertFrom-Json
$wave = $result.waveformAcceptance
if ($LASTEXITCODE -ne 0 -or $result.validation.status -ne 'passed' -or $wave.status -ne 'ready') {
    throw "$($result.error) $($wave.diagnostic)"
}
$samples = Get-Content -Raw -LiteralPath $wave.eventSamplesPath | ConvertFrom-Json
$samples | Where-Object tick -eq 10000 | Select-Object sequence, slot,
    @{n='Status';e={$_.values.'sticky_status_tb.status'}},
    @{n='GTKWaveSignal';e={$_.sampledSignals.'sticky_status_tb.status'}}
$wave | Select-Object timescale, vcdEventChecks, vcdValueChecks, stimulusPath, eventSamplesPath, openCommand
```

Icarus 回放的 VCD 时基为 1 ps，10 ns 对应 tick 10000。ModelSim 的时基为 1 fs，10 ns 对应 tick 10000000，可运行 `tests/modelsim-assertion-events.ps1 -ModelSimBin <目录> -EvidenceDir <输出目录>` 生成样例产物。两个仿真器的槽位 1、2 都保存 `01`、`11`。25 ns 的序号 6、7 分别为 `10`、`00`，21 和 22 ns 保留 `1Z` 和 `1X`。对照表把纯二值显示为十进制，`event-samples.json` 保留完整位串。按需运行报告中的 `openCommand`，GTKWave 已预选 DUT 原信号、槽位数据及其序号。槽位会跨时刻保持上次的值，读取时先匹配该条事件的序号。全例共 7 次事件、22 项输入及输出值核对，独立测试遍历 4,096 组四帧输入历史。修复练习将“请求优先”改成“清除优先”，由同一份断言与独立验收检查候选 RTL。[修复练习清单](../scripts/rtl-check/examples/evaluation/sticky-status.json)

`tests/modelsim-startup-assertion-events.ps1` 使用同一独立验收。两个 0 ns 断言在同一 delta 检查 `X0`，随后的 0 ns 断言在复位更新后检查 `00`。它还检查额外脉冲、同刻误绑和仿真在 0 ns 结束时的波形导出。[启动阶段断言回归](../scripts/rtl-check/tests/modelsim-startup-assertion-events.ps1)

### 在原样结束的仿真中保留末次断言

Icarus 可能在 `$finish` 处停止处理已经排队的观察进程。原测试台最后触发的具名事件仍可能已经被原生探针捕获。对于原测试台的 `if ({locked, align_phase, aligned_valid, aligned_word} !== expected)` 这类四态比较，在对应的 `vcdSampleEvent` 里加以下配置，`signals` 按左操作数的拼接顺序填写。启用 `verifyVcd`，并使用 `expectedSource=testbench`。

```json
"terminalSample": {
  "expectedSignal": "comma_align_tb.expected",
  "driveTickSignal": "comma_observer.drive_tick"
}
```

`driveTickSignal` 保存本次断言对应的原生仿真刻度，Icarus 观察模块可用 `$simtime()` 在驱动时记录。工具从原已编译的断言绑定预期变量，从同次回放的 VCD 核对输入驱动及四态采样，并由结束回调确认最后一个事件。更早的漏记、同一检查点在结束刻度的多次触发、找不到驱动或操作数无法绑定时，报告保留 `invalid_evidence`。`waveformAcceptance.terminalSample` 列出恢复行的 `site`、`sequence`、`tick`、`driveTick` 和两个信号名。`event-samples.json` 将该行标为 `native_terminal_assertion`，并保存逐信号预期值。[Icarus 结束调度](https://github.com/steveicarus/iverilog/blob/v12_0/vvp/schedule.cc#L581-L603) · [SystemVerilog 断言采样课程 11:02](https://www.youtube.com/watch?v=_Waa6wcDq2c&t=662s)

运行 `pwsh -NoProfile -File ./tests/waveform-terminal-sample.ps1 -EvidenceDir ./tmp/terminal-wave` 可查看 110 ns 驱动、116 ns 检查的串行字对齐回放。回归另核对单次断言的 `X/Z`、误绑同值变量、错误的驱动刻度、非末次漏记和同刻多次检查。 [末次断言回归](../scripts/rtl-check/tests/waveform-terminal-sample.ps1)

### 从已编译的原断言读取预期值

Icarus 自检可用 `waveformAcceptance.icarusAssertion` 捕获原赋值与原比较在运行中的对应调用。计数器用例从原 `step` 任务编译后的 `count !== expected_count` 读取实测值和任务局部预期值。工具保留原测试台、原参数和独立验收的输入摘要，先通过原有验收，再在回放程序里插入私有采样事件。 [Icarus VVP 读取指令](https://github.com/steveicarus/iverilog/blob/v12_0/vvp/vthread.cc#L3953-L3980) · [Icarus 四态比较指令](https://github.com/steveicarus/iverilog/blob/v12_0/vvp/vthread.cc#L1812-L1825) · [FPGA 自检断言课程](https://www.youtube.com/watch?v=W9hnZVmyD8w)

设置 `expectedSource=testbench` 和 `verifyVcd=true`。在 `vcdDriveEvent` 填写 `file`、`anchor` 和要捕获的输入信号，在各个 `locations` 检查点填写原 `if (... !== expected)` 位置和 `vcdSampleEvent.signals`。比较左侧可以是一个信号或按指定顺序拼接的多个信号，右侧可以读取原测试台变量、常量或它们的直接拼接。原输入赋值与检查需在同一过程的直线路径上，回放中每笔驱动对应随后配置的完整检查组。使用 `icarusAssertion` 时由工具生成采样模块。`icarusAssertion.randomSeeds` 用空对象声明确定性用例，已传入的随机种子使用十进制字符串并核对原 `+名称=值` 参数。

```powershell
./rtl-check.ps1 check -Config ./examples/evaluation/counter/compiled-assertion-waveform.json -Json
./rtl-evaluate.ps1 -Mode repair -Manifest ./examples/evaluation/counter-compiled-assertion.json -CaseId clips-at-255 -Json
```

打开 `stimulus.md` 核对 36 ns 的递增、2586 ns 的 `count=255` 和 2596 ns 的回绕。`vcdCompiledAssertionChecks` 应有 261 次原检查，`event-samples.json` 保留每次的 `expectedValues` 与四态实测值。`sourceProgram` 保留原始编译程序、只添加采样指令的回放程序、各自的摘要和原源码位置。 [回归](../scripts/rtl-check/tests/waveform-compiled-assertions.ps1) · [回绕故障清单](../scripts/rtl-check/examples/evaluation/counter-compiled-assertion.json)

### 用 ModelSim 读取原断言的任务局部值

通过自检和独立验收后，`waveformAcceptance.modelsimAssertion` 在同一个公开测试台上复跑。回放在原输入赋值和原 `if (... !== expected)` 处设置原生断点。它在赋值完成后的首条语句保存输入，在原比较执行前从活动栈帧读取实际输出和同宽的预期值。工具核对 ModelSim 展开的声明和 `examine -handle` 返回的信号身份，避免把同名任务局部变量当成所选模块信号。各时刻的四态值存入 VCD 的采样槽位。 [cocotb 的 Questa 批处理配置](https://github.com/cocotb/cocotb/blob/v1.9.2/cocotb/share/makefiles/simulators/Makefile.questa#L52-L74) · [密歇根大学 EECS 270 的 ModelSim 调试示范](https://www.youtube.com/watch?v=jVIOG-W8NUA)

选用 `simulator.engine=modelsim`、`expectedSource=testbench` 和 `verifyVcd=true`。`vcdDriveEvent` 指向原测试台对所选输入的最后一笔整信号阻塞赋值。计数器配置的 `locations` 声明一个原比较位置。左侧使用一个完整信号或按 `vcdSampleEvent.signals` 顺序拼接的完整信号，右侧使用活动作用域中同宽的已存值。两处须处于同一调用内的直线语句路径。路径可以包含独立的固定延时、单沿等待和普通赋值。配置 `modelsimAssertion.randomSeeds` 时用十进制字符串记录原 `+名称=值` 参数。确定性用例使用空对象。

示例在 ModelSim SE 10.7 验证。原计数器由 `counter_tb.sv:18` 驱动，`counter_tb.sv:22` 检查。报告的 `sourceAssertion` 记录赋值、完成和比较位置。`eventSamplesPath` 中的 261 次断言与同次 VCD 核对。36 ns 的使能计数为 1，2586 ns 为 255，2596 ns 回绕为 0。用 `tests/modelsim-source-assertions.ps1` 重现计数器、同刻四态、同名变量和种子对照。修复练习把使能条件反接，检查器应在 26 ns 报出第一个失配。 [计数器配置](../scripts/rtl-check/examples/evaluation/counter/modelsim-assertion-waveform.json) · [修复练习](../scripts/rtl-check/examples/evaluation/counter-modelsim-assertion.json)

```powershell
pwsh -NoProfile -File './rtl-check/rtl-check.ps1' check -Config './rtl-check/examples/evaluation/counter/modelsim-assertion-waveform.json' -Json
pwsh -NoProfile -File './rtl-check/rtl-evaluate.ps1' -Manifest './rtl-check/examples/evaluation/counter-modelsim-assertion.json' -Mode repair -Json
```

### 批处理回放长的 ModelSim 自检

`modelsimAssertion` 回放先从 `vsim -help` 确认可用选项。本机支持时使用 `-batch -syncio`，同时保留原断点、原仿真参数和 I/O 同步。查询不到这两个选项时沿用控制台。报告的 `modelsimReplayMode` 给出执行方式，`simulate.arguments` 给出本次回放参数，`testParameters` 记录原验收参数。对比耗时可读取两次报告的 `simulate.elapsedMs`，核对 `eventSamplesPath` 的时刻和位串以及 VCD 的信号变化。 [VUnit 的独立 ModelSim 进程和 Tcl 调用](https://github.com/VUnit/vunit/blob/master/vunit/sim_if/modelsim.py#L475-L491) · [在命令行用 DO 文件运行 Verilog 仿真](https://www.youtube.com/watch?v=KS9GItwNCa4)

信用池练习的主测试先检查复位、领取和归还。具名回归 `seeded-history` 用 `+seed=54321` 跑 4096 次原断言，保留无余额时拒绝领取、同时请求下的归还和随后随机产生的复位与请求。独立验收穷举四种余额和四种请求组合。故障练习在三笔信用都已出借时允许预支同拍归还的信用，短测试通过，长回归在 66 ns 报错。 [信用池波形配置](../scripts/rtl-check/examples/evaluation/credit-pool/modelsim-stress-waveform.json) · [故障与修复练习](../scripts/rtl-check/examples/evaluation/credit-pool-modelsim-stress.json)

```powershell
pwsh -NoProfile -File './rtl-check/rtl-check.ps1' check -Config './rtl-check/examples/evaluation/credit-pool/modelsim-stress-waveform.json' -TimeoutSeconds 90 -Json
pwsh -NoProfile -File './rtl-check/rtl-evaluate.ps1' -Manifest './rtl-check/examples/evaluation/credit-pool-modelsim-stress.json' -Mode repair -TimeoutSeconds 90 -Json
```

### 同一次驱动对应多个 ModelSim 原断言

在 `modelsimAssertion` 配置的 `locations` 为每个原 `if (... !== expected)` 位置写一项，分别声明 `vcdSampleEvent.signals`。工具按原文件的行号顺序设置断点。一次输入驱动应在同一过程或任务调用内依次经过各检查点，每个位置执行一次。前置比较的失败分支用独立的 `$fatal` 调用，支持 `begin/end` 包裹。比较之间可以有独立的固定延时、单沿等待或对其他变量的普通赋值。工具核对调用栈、检查顺序和每组采样数量，再逐项核对 VCD 和采样日志。出现另一笔所选输入写入或缺少某个检查时，报告 `invalid_evidence`。 [cocotb 的时钟触发与信号结算阶段](https://docs.cocotb.org/en/stable/timing_model.html#values-change) · [cocotbext-axi 的握手采样](https://github.com/alexforencich/cocotbext-axi/blob/master/cocotbext/axi/axis.py#L697-L710) · [SystemVerilog 仿真调度区课程](https://www.youtube.com/watch?v=_Waa6wcDq2c)

信用池样例在 30 ns 驱动第三笔输入 `rst=1、take=1、give=1`。原断言在 31 ns 读取沿前的 `take_ok=1、give_ok=1`，在 36 ns 读取复位沿后的 `free_slots=3、used_slots=0`。`event-samples.json` 中两条记录的 `drive.sequence` 都是 3。报告的 `sourceAssertion.checks` 列出原比较和预期操作数，`vcdDriveChecks` 和 `vcdModelSimAssertionChecks` 分别记录 59 次驱动和 118 次比较。练习把组合领取资格接到复位门控上，原有余额回归通过，沿前资格检查在 31 ns 检出失配。 [双检查点配置](../scripts/rtl-check/examples/evaluation/credit-pool/modelsim-staged-waveform.json) · [故障与修复练习](../scripts/rtl-check/examples/evaluation/credit-pool-modelsim-staged.json)

```powershell
pwsh -NoProfile -File './rtl-check/rtl-check.ps1' check -Config './rtl-check/examples/evaluation/credit-pool/modelsim-staged-waveform.json' -Json
pwsh -NoProfile -File './rtl-check/rtl-evaluate.ps1' -Manifest './rtl-check/examples/evaluation/credit-pool-modelsim-staged.json' -Mode repair -Json
```

### 在 Icarus 中回放一笔驱动的多处检查

在 `icarusAssertion` 的 `locations` 为同一过程内的每个直接 `!==` 比较添加一个检查点。工具从原 VVP 代码绑定阻塞赋值、直接比较和比较通过时的跳转目标，并按实际编译顺序插入私有采样事件。有效路径依次经过每个检查点，其间可以有时钟等待、固定延时或对其他变量的简单赋值。每一笔驱动都须完成全部检查，`event-samples.json` 的 `drive.sequence` 标明实际配对关系。多处比较的行号和右操作数宽度可查 `sourceProgram.checks`。 [Icarus 如何生成条件跳转](https://github.com/steveicarus/iverilog/blob/v12_0/tgt-vvp/vvp_process.c#L1227-L1263) · [用 Icarus 和 GTKWave 运行测试台的课程](https://www.youtube.com/watch?v=fS0KXLSBAPI)

看门狗在第 5 笔输入的 50 ns 把 `tick` 拉低。原比较在 51 ns 和 56 ns 都应看到 `expired=1、silence=3`。第 7 笔输入拉高 `kick` 后，沿前仍保持过期，沿后才清零。给 `expired` 加上 `tick` 门控的练习会在 51 ns 检出失配。独立验收继续检查复位、阈值、服务和保持。 [看门狗配置](../scripts/rtl-check/examples/evaluation/watchdog/icarus-staged-waveform.json) · [看门狗修复练习](../scripts/rtl-check/examples/evaluation/watchdog-icarus-staged.json)

信用池有一份 Icarus 配置和一份 ModelSim 配置，两者读取同一个原测试台。按报告的 `timescale` 统一采样刻度后，可以逐条比较两侧的驱动、预期值、实测值和源码行。 [Icarus 配置](../scripts/rtl-check/examples/evaluation/credit-pool/icarus-staged-waveform.json) · [ModelSim 配置](../scripts/rtl-check/examples/evaluation/credit-pool/modelsim-staged-waveform.json)

```powershell
pwsh -NoProfile -File './rtl-check/rtl-check.ps1' check -Config './rtl-check/examples/evaluation/watchdog/icarus-staged-waveform.json' -Json
pwsh -NoProfile -File './rtl-check/rtl-evaluate.ps1' -Manifest './rtl-check/examples/evaluation/watchdog-icarus-staged.json' -Mode repair -Json
```

### 从 Icarus 原比较读取常量

直接的 `!==` 可以用已存的预期值、字面量或可展开的常量。回放从 Icarus 的原比较读取第一个常量字和后续拼接字，使用同一次仿真核对四态预期和实测。常量比 DUT 输出宽时，工具先检查被移除的高位是否与 Icarus 的零扩展或符号扩展逐位相同。等效时按输出位宽记入 `event-samples.json`，否则报告 `invalid_evidence`。 [Icarus 宽字面量生成](https://github.com/steveicarus/iverilog/blob/v12_0/tgt-vvp/eval_vec4.c#L771-L850) · [Icarus 原生比较使用的立即数](https://github.com/steveicarus/iverilog/blob/v12_0/vvp/vthread.cc#L1848-L1871) · [SystemVerilog 四态相等与逻辑相等课程](https://www.youtube.com/watch?v=YNGHdI00pqc)

轮询仲裁器在 20 ns 收到请求 `10011` 和 `take=1`。21 ns 的原检查用 `PORT_FOUR` 常量核对授权仍为 `10000`。25 ns 上升沿完成传输。26 ns 的原检查用 `5'b00001` 核对游标回绕后选中请求端 0。故障练习让请求端 0 绕过锁定，主测试通过后由这条公开回归捕获。独立验收继续用自己的测试台检查阻塞授权。 [仲裁器配置](../scripts/rtl-check/examples/evaluation/arbiter/icarus-literal-waveform.json) · [仲裁器修复练习](../scripts/rtl-check/examples/evaluation/arbiter-icarus-literal.json)

```powershell
pwsh -NoProfile -File './rtl-check/rtl-check.ps1' check -Config './rtl-check/examples/evaluation/arbiter/icarus-literal-waveform.json' -Json
pwsh -NoProfile -File './rtl-check/rtl-evaluate.ps1' -Manifest './rtl-check/examples/evaluation/arbiter-icarus-literal.json' -Mode repair -Json
```

### 回放 Icarus 同一条件内的多处比较

当原自检写成 `if (ready !== expected_ready || valid !== 1'b1 || {data, overflow} !== {expected_data, 1'b0})` 时，在一个 `locations` 项中填写原 `if` 行，并在 `vcdSampleEvent.signals` 依次列出 `ready`、`valid`、`data`、`overflow`。工具核对短路跳转、各比较的四态标志和操作数宽度。通过该条件时，每项 `!==` 都已求值且结果为假。原检查只对应一条采样记录，按信号给出原预期和实测值。预期右操作数可以是原变量、常量，或这两种值的直接拼接。 [Icarus 的短路条件生成](https://github.com/steveicarus/iverilog/blob/v12_0/tgt-vvp/eval_condit.c#L280-L314)

AXI-Stream 帧长样例在 20 ns 和 30 ns 阻塞一笔 `s_keep=4'b0010` 的输入。40 ns 释放反压后，41 ns 的原检查仍看到旧结果 `m_length=0`，45 ns 上升沿同时消费旧结果并接收新帧，46 ns 的原检查看到新结果 `m_length=1`。练习用重复读取第一个字节使能的改动模拟漏计。原独立计分板继续验证三种位宽和字节通道配置。 [公开波形用例](../scripts/rtl-check/examples/evaluation/axis-frame-length/icarus-or-waveform.json) · [帧长修复练习](../scripts/rtl-check/examples/evaluation/axis-frame-length-icarus-or.json)

阅读参考实现时可从流量统计模块的握手门控入手，再结合本练习验证稀疏 `TKEEP`。课程演示了两个握手信号如何在同一个周期决定传输。 [verilog-axis 的字节统计逻辑](https://github.com/alexforencich/verilog-axis/blob/master/rtl/axis_stat_counter.v#L233-L244) · [Ready/valid 时序课程](https://www.youtube.com/watch?v=apFhyphecxM)

```powershell
pwsh -NoProfile -File './rtl-check/rtl-check.ps1' check -Config './rtl-check/examples/evaluation/axis-frame-length/icarus-or-waveform.json' -Json
pwsh -NoProfile -File './rtl-check/rtl-evaluate.ps1' -Manifest './rtl-check/examples/evaluation/axis-frame-length-icarus-or.json' -Mode repair -Json
```

### 沿用 Icarus 原测试台的事件标记

原赋值和检查之间的 `-> driven`、`-> checked_control` 可以保留。工具核对完整编译程序中的命名事件声明和阻塞触发，确认这些事件没有其他编译引用。事件若进入等待语句或组合事件列表，工具将证据标为 `invalid_evidence`。用于拼接变量赋值的向量拆分指令也可以留在回放路径中。 [Icarus 命名事件的调度实现](https://github.com/steveicarus/iverilog/blob/v12_0/vvp/event.cc#L901-L911) · [sv-tests 的命名事件等待用例](https://github.com/chipsalliance/sv-tests/blob/master/tests/chapter-15/15.5.2--named-event-wait.sv) · [SystemVerilog 命名事件课程](https://www.youtube.com/watch?v=V9_omLfXfds)

原 AXI-Stream 帧长测试台从 20 ns 驱动的输入开始，在 25 ns 原断言处读到 `s_ready=1`、`m_valid=0`。同一时刻的非阻塞更新完成后，这两项变为 `0`、`1`。对照表使用原断言位置的预期和实测值，`event-samples.json` 的 `settledDifferences` 保留后续变化。修复练习检查结果槽消耗旧结果时能否同时接受输入，原断言在 55 ns 检查 `s_ready=1`、`m_valid=1`。 [原测试台](../scripts/rtl-check/examples/evaluation/axis-frame-length/axis_frame_length_tb.sv) · [可选回放配置](../scripts/rtl-check/examples/evaluation/axis-frame-length/icarus-original-waveform.json) · [结果槽修复练习](../scripts/rtl-check/examples/evaluation/axis-frame-length-icarus-original.json)

```powershell
pwsh -NoProfile -File './rtl-check/rtl-check.ps1' check -Config './rtl-check/examples/evaluation/axis-frame-length/icarus-original-waveform.json' -Json
pwsh -NoProfile -File './rtl-check/rtl-evaluate.ps1' -Manifest './rtl-check/examples/evaluation/axis-frame-length-icarus-original.json' -Mode repair -Json
```

### 回放 Icarus 原测试台的分支检查

在 `locations` 声明两个分支中的原比较和汇合后的共同检查。工具从原输入赋值开始读取编译后的向前跳转，沿各原比较的通过分支验证后续检查。每条路径都须到达共同的末次检查。反向跳转、进入比较中途、绕过末次检查或在回放中提前结束都会令证据无效。报告中的 `sourceProgram.checkSuccessors` 列出从 `@drive` 和各检查可达的下一处检查。事件记录的 `sequence` 按各自检查点计数，`drive.sequence` 指向同次回放的输入驱动。 [Icarus 编译 if/else 的跳转](https://github.com/steveicarus/iverilog/blob/v12_0/tgt-vvp/vvp_process.c#L1227-L1263)

DDR 输入原测试台按时钟边沿进入 `rise` 或 `fall`，在采样寄存器更新后汇合到 `updated`。第 2 笔驱动在 8 ns 把 `pad` 设为 `0011`。11 ns 第一条下降沿检查仍读到 `fall_q=XXXX`，同一时刻的更新后检查读到 `0011`，两条记录的 `rise_q` 都为 `1010`。17 ns 上升沿后的 `rise_q=XZ01` 保留原输入的四态位串。修复练习反转下降沿寄存器位序，并用原测试台和 256 组独立边沿组合复验候选。 [原 DDR 测试台](../scripts/rtl-check/examples/evaluation/ddr-input/ddr_input_tb.sv) · [分支回放配置](../scripts/rtl-check/examples/evaluation/ddr-input/icarus-branch-waveform.json) · [下降沿位序练习](../scripts/rtl-check/examples/evaluation/ddr-input-icarus-branches.json)

参考实现把两个边沿分别采样，再根据器件及接口需求对齐输出。课程讲解同一仿真时刻中原检查和非阻塞更新所在的事件区。 [verilog-ethernet 双沿采样实现](https://github.com/alexforencich/verilog-ethernet/blob/master/rtl/iddr.v#L136-L155) · [Verilog/SystemVerilog 仿真事件区课程](https://www.youtube.com/watch?v=e7pSeHMhKM0)

```powershell
pwsh -NoProfile -File './rtl-check/rtl-check.ps1' check -Config './rtl-check/examples/evaluation/ddr-input/icarus-branch-waveform.json' -Json
pwsh -NoProfile -File './rtl-check/rtl-evaluate.ps1' -Manifest './rtl-check/examples/evaluation/ddr-input-icarus-branches.json' -Mode repair -Json
```

### 用 Icarus 原断言核对 I²S 串行解码

原测试台先驱动 `rst_n/ws/sd`，随后在 BCLK 上升沿检查输出保持情况，再用 `#1` 后的原断言检查发布结果。用 `vcdSampleEvent` 捕获两个检查的操作数，并在沿前检查点同时声明 `vcdSampleEdge`，让 VCD 验证时钟和极性。首笔复位驱动直接进入 `after`。后续每笔先执行 `before`，再进入共同的 `after`。报告的 `sourceProgram.checkSuccessors` 给出两个路径。 [原测试台](../scripts/rtl-check/examples/evaluation/i2s-rx/slots_tb.sv) · [原断言回放配置](../scripts/rtl-check/examples/evaluation/i2s-rx/icarus-slots-waveform.json)

`i2s.publication` 通过同一笔驱动的编号关联位时钟与其后的输出检查。配置 `location` 指向另一个原断言，再指定该断言比较的 `valid`、`channel`、`sample` 信号。工具核对每笔发布标志，对完整时隙再逐位核对声道和载荷，保留 `X/Z`。在 24 位载荷、32 位时隙、种子 73 的用例中，首个左声道时隙在 345 ns 结束，`slots_tb.sv:33` 在 346 ns 检查到 `0x800001`。在 `i2s-slots.json` 可从该字的 `publication.driveSequence` 追到 `event-samples.json` 的原断言和 `stimulus.md` 的对应行。 [回放配置](../scripts/rtl-check/examples/evaluation/i2s-rx/icarus-slots-waveform.json)

练习将接收器改为读取时隙低位。16 位载荷填满 16 位时隙时，该变更通过公开测试。24 位载荷置于 32 位时隙时，原断言在首个左声道发布处发现错误。为左右槽使用不同的首末位和带 `X/Z` 的填充，可以同时观察错位、声道颠倒和误收填充。参考接收器把 WS 寄存到内部时钟域。课程可对照 WS 变化到下一字 MSB 之间的位时钟间隔。 [修复练习](../scripts/rtl-check/examples/evaluation/i2s-rx-icarus-slots.json) · [FPGA RT Audio Visualizer 接收器](https://github.com/ReezanVisram/FPGA-RT-Audio-Visualizer/blob/main/RTL/i2s_receive.v#L46-L53) · [I²S 逐位时序课程](https://www.youtube.com/watch?v=sAjcDhTP3WM)

```powershell
pwsh -NoProfile -File './rtl-check/rtl-check.ps1' check -Config './rtl-check/examples/evaluation/i2s-rx/icarus-slots-waveform.json' -Json
pwsh -NoProfile -File './rtl-check/rtl-evaluate.ps1' -Manifest './rtl-check/examples/evaluation/i2s-rx-icarus-slots.json' -Mode repair -Json
```

### 用原输入驱动核对 SPI 采样沿

数据在线上连续稳定时，领先沿和尾随沿可能解出相同的字。配置 `spi.publication.requireSameDrive: true`，再用 `vcdDriveEvent` 捕获原测试台驱动的 SCLK、片选、复位及用于比对的串行数据引脚。让 `publication.location` 指向原测试台的输出检查，`vcdSampleEvent.signals` 包含该检查读取的接收有效位和数据。工具将字的最后一个物理位与该时刻唯一的原输入驱动关联，再核对同笔驱动内随后出现的有效发布。 [Icarus 原测试台回放配置](../scripts/rtl-check/examples/evaluation/spi-wire-rx/icarus-frames-waveform.json)

模式 1 样例在第 34 笔驱动的 **340 ns** 下降沿收齐首字。测试台在 **346 ns** 比较到 `rx_valid=1`、`rx_word=0x96`。第二个字保留 `10X1Z010`。读 `spi-frames.json` 每字的 `publication.drive`，可追到原输入驱动和原断言。遇到同刻变化位时保留 `?`，遇到导致字边界不确定的时钟变化时，等到观察到复位再恢复配对。 [原 SPI 测试台](../scripts/rtl-check/examples/evaluation/spi-wire-rx/spi_wire_tb.sv)

把 MOSI 在两种边沿维持成相同值，再把解码模式误填成 0，可以复现仅按先后配对的误判。解码器在 **320 ns** 得到同一个 `0x96`，对应的原检查却在该笔驱动上读到 `rx_valid=0`。开启同驱动校验后，报告给出错误驱动编号和诊断 VCD。练习将模式 1 的 RTL 改为在领先沿采样，原测试台在 **326 ns** 检出过早发布。参考实现用 CPOL 与 CPHA 共同决定取数沿，课程可对照两个边沿上数据的保持区间。 [错沿修复练习](../scripts/rtl-check/examples/evaluation/spi-wire-rx-icarus-frames.json) · [verilog_spi 的取数沿](https://github.com/janschiefer/verilog_spi/blob/master/spi_module.v#L53-L72) · [SPI 时钟与四种模式课程](https://www.youtube.com/watch?v=8gUuExDjtfs)

```powershell
pwsh -NoProfile -File './rtl-check/rtl-check.ps1' check -Config './rtl-check/examples/evaluation/spi-wire-rx/icarus-frames-waveform.json' -Json
pwsh -NoProfile -File './rtl-check/rtl-evaluate.ps1' -Manifest './rtl-check/examples/evaluation/spi-wire-rx-icarus-frames.json' -Mode repair -Json
```

### 用 VCD 核对 I²C 释放、采样和原断言

在 `waveformAcceptance.i2c` 选择解析后的 `scl`、`sda` 和 DUT 的 `sampleClock`。用 `release.signal/value` 记录控制器释放 SCL 的条件。能观察到控制器独立的 SCL 驱动线时，可直接选择该线的 `Z`。现有单比特样例选择 `dut.state=10`，对应原 RTL 的 `WAIT_HIGH`。可选的 `peerHold` 指出对端拉低的标记。 [原 RTL](../scripts/rtl-check/examples/evaluation/i2c-bit/i2c_bit.sv) · [可运行配置](../scripts/rtl-check/examples/evaluation/i2c-bit/clock-stretch-waveform.json)

同一次回放记录 SCL 释放意图、解析后的 SCL 电平、DUT 采样时钟上升沿和有效位。工具把 `publication.location` 中的原断言关联到实际有效脉冲，在 `i2c-bits.json` 保存沿前 SDA、采样后的 SDA、原断言的预期和实测。原测试台和独立复位验收提供通过依据。遇到采样时刻同时变化的 SDA 以 `?` 表示，稳定的浮空 `Z` 和冲突 `X` 保留。 [原测试台](../scripts/rtl-check/examples/evaluation/i2c-bit/i2c_bit_tb.sv) · [独立复位验收](../scripts/rtl-check/examples/evaluation/i2c-bit/i2c_bit_reset_tb.sv)

原时钟拉伸用例在 **35 ns** 进入释放状态，对端标记仍为 1。SCL 在 **70 ns** 首次升高，等待 35 ns，期间 45、55、65 ns 三个 DUT 时钟沿观察到 SCL 低。DUT 在 75 ns 采样到 `SDA=0`，原测试台在 76 ns 检查到 `sampled_sda=0`、`arbitration_lost=1`。练习移除 SCL 回读条件，原断言在 46 ns 检出过早采样。参考从机把 SCL 输出控制和回读边沿分别记录，课程可对照对端持低时总线的时序。 [修复练习](../scripts/rtl-check/examples/evaluation/i2c-clock-stretch-waveform.json) · [verilog-i2c 从机的持低与采样](https://github.com/alexforencich/verilog-i2c/blob/master/rtl/i2c_slave.v#L331-L364) · [I²C 时钟拉伸课程](https://www.youtube.com/watch?v=ArPZAInlDAU)

```powershell
pwsh -NoProfile -File './rtl-check/rtl-check.ps1' check -Config './rtl-check/examples/evaluation/i2c-bit/clock-stretch-waveform.json' -Json
pwsh -NoProfile -File './rtl-check/rtl-evaluate.ps1' -Manifest './rtl-check/examples/evaluation/i2c-clock-stretch-waveform.json' -Mode repair -Json
```

### 核对 UART 接收器实际采样时钟

线端 8N1 解码从 RX 的下降沿按位周期计算中心。选择 `uart.receiverSampling` 时，还可从接收器时钟上升沿的状态和使能读取实际复查、数据位及停止位采样。配置填写具体 RTL 的 `idle/start/data/stop` 编码，以及产生采样的使能值。现有接收器用 `cycles_left=000` 表示该时钟沿可以采样。检测到低电平后四拍复查，后续的每次采样间隔为八拍。 [UART 原 RTL](../scripts/rtl-check/examples/evaluation/uart/uart_rx.sv) · [采样回放配置](../scripts/rtl-check/examples/evaluation/uart/receiver-sampling-waveform.json)

低停止位用例的线端起始为 **840 ns**，接收器在 **845 ns** 检测，在 **885 ns** 复查起始位，在 **1605 ns** 读取停止位。原测试台在 **1606 ns** 检查到帧错误。把起始计数加一后，字节与帧错误的原检查仍通过，实际复查变为 895 ns，停止位采样变为 1615 ns。查 `uart-frames.json` 的 `receiverFrames[].samples` 查看每次实际时钟拍数与线端位中心偏移。

独立测试台从 RX 起始位之后的首个本地上升沿计时，检查三个起始相位的三个有效帧和一个低停止位帧。在给定规格下，输出脉冲应在检测后第 76 拍出现。延后一拍的 RTL 在首帧 **796 ns** 被独立验收检出，评测记录这道保护检查。公开修复练习给同一故障提供两个脉冲用例。25 ns 脉冲在四拍复查前结束，50 ns 脉冲跨过原复查沿，随后以高电平发送可接收的位。模型从公开断言定位问题，候选仍须通过独立时序验收。 [独立时序测试台](../scripts/rtl-check/examples/evaluation/uart/uart_timing_tb.sv) · [公开起始脉冲测试台](../scripts/rtl-check/examples/evaluation/uart/uart_start_tb.sv) · [两种验收入口的故障练习](../scripts/rtl-check/examples/evaluation/uart-receiver-sampling.json)

ZipCPU 的参考实现分别用半位检测和逐位计数组织接收状态。课程讲解位时长、整帧时长和接收端采样位置。 [ZipCPU UART 接收器](https://github.com/ZipCPU/wbuart32/blob/master/rtl/rxuartlite.v#L130-L174) · [UART 位时长和采样课程](https://www.youtube.com/watch?v=usasQyameSk)

```powershell
pwsh -NoProfile -File './rtl-check/rtl-check.ps1' check -Config './rtl-check/examples/evaluation/uart/receiver-sampling-waveform.json' -Json
pwsh -NoProfile -File './rtl-check/rtl-evaluate.ps1' -Manifest './rtl-check/examples/evaluation/uart-receiver-sampling.json' -Mode repair -Json
```

### 在位宽转换中核对 AXI-Stream 字节和帧尾

在 `waveformAcceptance.axisStream` 使用同一个带复位的握手域，将输入与输出的 `data`、可选的 `keep` 和 `last` 对应到原通道的载荷信号。同一次 VCD 回放按沿前握手提取有效字节，最低位 `TKEEP` 对应最低字节。每个被接受的 `TLAST` 独立生成帧尾事件。比较结果中的输入时刻和字节位置给出了预期输出的来源，原测试台的断言时刻仍记录在 `stimulus.md`。 [回放配置](../scripts/rtl-check/examples/evaluation/axis-narrow/stream-waveform.json)

16 位转 8 位用例保留了高低字节次序、背压期间保持的数据和有效字节中的 `X/Z`。空尾拍在 **115 ns** 接受，在 **135 ns** 输出。**205 ns** 的复位清理了 185 ns 尚待输出的两个字节及其帧尾。若握手、掩码或帧尾无法确定，工具保留原记录并等待复位建立新的对应关系。 [公开测试台](../scripts/rtl-check/examples/evaluation/axis-narrow/axis_stream_tb.sv)

对固定长度的回放，可将 `axisStream.expectedEdges` 设为测试台检查控制信号的时钟沿数，包含空闲、复位和背压周期。这个样例从 15 ns 到 245 ns 共检查 24 个沿，其中 12 个沿还检查输出载荷。最后一拍检查排空，随后在下降沿结束仿真。若观察器漏掉首尾检查，沿数不符会保留诊断 VCD 并将导出状态标为 `invalid_evidence`。

删除空尾拍在原全宽、背压和掩码尾拍用例中未被检出，独立包事件验收在 **155 ns** 比较到下一个包字节。公开回放另在 **125 ns** 检查被背压的空尾拍，用于练习定位同一故障。Taxi 的降宽分支用剩余字节掩码决定帧尾随哪次输出传送。课程可配合原波形查看数据、握手和包边界信号。 [独立包事件验收](../scripts/rtl-check/examples/evaluation/axis-narrow/axis_packet_tb.sv) · [修复练习](../scripts/rtl-check/examples/evaluation/axis-stream-conservation.json) · [Taxi 位宽转换](https://github.com/fpganinja/taxi/blob/master/src/axis/rtl/taxi_axis_adapter.sv#L226-L264) · [AXI-Stream 课程](https://www.youtube.com/watch?v=j50D5rek1sU)

```powershell
pwsh -NoProfile -File './rtl-check/rtl-check.ps1' check -Config './rtl-check/examples/evaluation/axis-narrow/stream-waveform.json' -Json
pwsh -NoProfile -File './rtl-check/rtl-evaluate.ps1' -Manifest './rtl-check/examples/evaluation/axis-stream-conservation.json' -Mode repair -Json
```

### 区分同一时刻的多次输入驱动

四路优先编码器练习规定编号最低的请求获胜，空闲时 `valid=0、index=0`。在 10 ns 连续驱动 `0010 → 1010 → 1000`，前两次选中 1，第三次选中 3。只看该时刻结算后的输入，会看到 `1000`。IIT Madras 的课程在 18:20 展示高位优先的四输入真值表。开源编码器提供优先方向参数。本练习选定低位优先，用含多个置位的掩码检查该约定，并用 256 组有序相邻掩码独立验收。[课程真值表](https://www.youtube.com/watch?v=j-v3diwMCKE&t=1100s) · [开源编码器](https://github.com/alexforencich/verilog-axis/blob/48ff7a7e2ef782cf778d47910cf85835c64b1bce/rtl/priority_encoder.v#L34-L73) · [完整练习配置](../scripts/rtl-check/examples/evaluation/priority-select/rtlcheck.json)

在 `waveformAcceptance` 中启用 `verifyVcd`，并添加下列驱动配置。`file` 必须是本用例的公开测试台，`anchor` 是唯一匹配的原文行。支持原测试台对所选输入的阻塞赋值，下一条执行语句须直接触发 `trigger`。若连续给多个输入赋值，将锚点放在最后一次赋值上。`signals` 列出同次快照的所有输入，并与 `RTL_WAVE_DRIVE` 的字段一一对应。`slots` 至少等于一个 VCD 时间刻度内发生的最多驱动次数，相同的位串也各计一次。[原始驱动和断言](../scripts/rtl-check/examples/evaluation/priority-select/priority_select_tb.sv) · [观察模块](../scripts/rtl-check/examples/evaluation/priority-select/priority_observer.sv)

```json
"vcdDriveEvent": {
  "file": "priority_select_tb.sv",
  "anchor": "requests = mask;",
  "trigger": "priority_select_tb.drove",
  "signals": ["priority_select_tb.requests"],
  "slots": 3
}
```

ModelSim 的单来源 `vcdDriveEvent` 指向一处原测试台阻塞赋值，例如 `$root.priority_select_tb.requests = mask;`。左侧是完整的选定输入，右侧是一个信号或字面量。紧随其后的独立语句触发专用驱动事件，下一条可下断点的执行语句用于核对事件已发生。这能区分任务里的同名变量和模块引脚。`vcdDriveEvent.assignedSignal` 记录赋值目标，`drive-events.json` 的 `valueBeforeWrite` 保留原值，`values` 保留写入后的快照。0 ns 的脉冲核对 `startupEventListPath`，观察模块需在首个事件前进入等待状态。[slang 的作用域查找](https://github.com/MikePopoloski/slang/blob/0d2000da2bb2cb9fb133f1bbb10e200c2bb8b807/source/ast/Lookup.cpp#L2116-L2145) · [Doulos 的变量生命周期演示](https://www.youtube.com/watch?v=Dy85c9oYNTU)

运行 `tests/modelsim-drive-events.ps1 -ModelSimBin <目录> -EvidenceDir <输出目录>` 可重现写入 `1000 → 1000` 仍然保存两次事件、保留 `0Z1X`，以及 0 ns 结束时的波形验收。练习在独立目录准备测试台，运行前后的输入摘要一致。检查与独立验收通过但存在同名局部写入、未绑定脉冲或同刻事务归属无法确定时，波形状态为 `invalid_evidence`。[ModelSim 驱动回归](../scripts/rtl-check/tests/modelsim-drive-events.ps1)

每条 `RTL_WAVE_SAMPLE` 照常报告输入驱动刻度和断言刻度。组合输出在同一时刻检查当前输入时，给该断言配置 `vcdSampleEvent`。同刻只有一次已经发生的驱动时，探针能直接定位。若同刻已有多笔驱动，工具会检查原程序中驱动到断言的直线执行路径，并核对本次回放中该位置逐笔交替的驱动与检查。ModelSim 还核对原进程和调用上下文。相邻两次驱动之间没有该位置的检查、分属不同任务或经过无法证明的控制流时，请提供原计分板序号。Icarus 中驱动与断言共用同一原生事件时，可按发生序号关联。稍后检查且指定的驱动时刻只有一次输入时，可按该时刻定位。只选驱动事件也能核对稍后结算的输出。

对流水线、同刻已发多笔的事务或乱序响应，在 `locations.<检查ID>.vcdSampleEvent` 下给 `driveSequenceSignal` 填写**原测试台在该断言处保存的事务序号信号**全名，在顶层 `signals` 中预选它。它表示从 1 开始的全程驱动序号。探针在断言处按原宽度读取该值，并与对应 VCD 槽位核对。一笔输入可供多条断言引用。工具拒绝零、X/Z、越界、来自未来或与声明驱动刻度不符的序号。指向同一历史刻度的多笔驱动需要该序号才能区分。已有测试台缺少必要事件或事务标识时，保留其原始检查结果，在报告中说明证据范围。

在独立工作目录中设置 `$toolkit` 为工具目录的绝对路径，安装版位于 Skill 下的 `scripts/rtl-check`。运行后可按需执行报告内的 `openCommand`。

```powershell
$check = Join-Path $toolkit 'rtl-check.ps1'
$config = Join-Path $toolkit 'examples/evaluation/priority-select/rtlcheck.json'
$json = pwsh -NoProfile -File $check check -Config $config -OutDir ./tmp/priority-trace -Json
$result = ($json -join [Environment]::NewLine) | ConvertFrom-Json
$wave = $result.waveformAcceptance
if ($LASTEXITCODE -ne 0 -or $result.validation.status -ne 'passed' -or $wave.status -ne 'ready') {
    throw "$($result.error) $($wave.diagnostic)"
}
$drives = Get-Content -Raw -LiteralPath $wave.driveEventsPath | ConvertFrom-Json
$samples = Get-Content -Raw -LiteralPath $wave.eventSamplesPath | ConvertFrom-Json
foreach ($sample in $samples | Where-Object tick -eq 10000) {
    $drive = $drives[$sample.drive.sequence - 1]
    [pscustomobject]@{ Drive = $drive.sequence; Requests = $drive.values.'priority_select_tb.requests'
        Index = $sample.values.'priority_select_tb.index'; Assertion = $sample.location }
}
$wave | Format-List vcdDriveChecks, vcdEventChecks, vcdValueChecks, stimulusPath, openCommand
```

本例时基为 1 ps，原断言第 18 行的前三次检查都在 tick 10000。输入来源是第 12 行的赋值，第 13 行的事件捕获当次输入。`drive-events.json` 保留位宽、四态值、序号及 GTKWave 信号名，`event-samples.json` 的 `drive` 指向本行使用的驱动。`stimulus.md` 给出两处源码位置。四次驱动、四条断言共核对 12 项输入和输出值。修复练习故意让位 3 抢占位 1，原断言会在 `1010` 报出预期 `101`、实测 `111`。[修复清单](../scripts/rtl-check/examples/evaluation/priority-select.json) · [独立验收](../scripts/rtl-check/examples/evaluation/priority-select/priority_pairs_tb.sv)

### 多处驱动与 DUT 实际读取输入的时刻

正交编码器练习中，A 和 B 由两个测试台任务驱动，两个任务在赋值后都触发 `phase_driven`。30 ns 先驱动 A，输入快照为 `00`，再驱动 B，快照变为 `01`。DUT 在 32 ns 上升沿从旧相位 `10` 读到新相位 `01`，两位同时改变，按本题规格保持位置并置非法标志。33 ns 原断言检查 `position=3, invalid=1`。独立测试遍历全部 64 组三帧相位历史。练习假定 A、B 已同步，正反方向沿用四态相位顺序。[原测试台](../scripts/rtl-check/examples/evaluation/quadrature/quadrature_tb.sv) · [DUT](../scripts/rtl-check/examples/evaluation/quadrature/quadrature.sv) · [Shrike 的正交解码 RTL](https://github.com/vicharak-in/shrike/blob/f10a25f8518f77656d4a036f8fd254b45da3c77c/examples/quadrature_decoder/ffpga/src/quadrature_decoder.v) · [DigiKey 两相波形教学 5:10](https://www.youtube.com/watch?v=o1Oev-B7ScM&t=310s)

在 `waveformAcceptance.vcdDriveEvent` 下，`sources` 把自选的来源名映射到原测试台中的阻塞赋值行。每条触发路径须紧接对选定输入的一次赋值。配置中列全触发该具名事件的源位置，每个锚点匹配一行。原有单来源配置继续使用 `file` 和 `anchor`。从 `drive-events.json` 的 `sourceId`、`location`、`triggerLocation` 和 `sourceSignal` 可以定位赋值行、触发行和 VCD 中保存当次来源编号的信号。即使 A、B 两行连续写出相同的值，来源编号也分别保留。[练习的完整配置](../scripts/rtl-check/examples/evaluation/quadrature/rtlcheck.json)

```json
"vcdDriveEvent": {
  "trigger": "quadrature_tb.phase_driven",
  "signals": ["quadrature_tb.a", "quadrature_tb.b"],
  "slots": 2,
  "sources": {
    "phase_a": {"file": "quadrature_tb.sv", "anchor": "a = level;"},
    "phase_b": {"file": "quadrature_tb.sv", "anchor": "b = level;"}
  }
}
```

要核对 DUT 在一次时钟激活中看到的输入，在该检查点的 `vcdSampleEvent` 中加入以下对象，并把时钟全名列入 `waveformAcceptance.signals`。`file` 指向原 RTL，`anchor` 指向单个上升沿或下降沿触发的 RTL 过程。当前支持直接连接到该实例输入端口的引脚，以及该过程直接写入的选定输出。采样沿必须在 VCD 中有对应的确定跳变。工具按源码、时钟、极性和输入输出连接核对，读取过程被唤醒时的输入值，并保留仿真开头的复位采样。

```json
"driveCaptureEdge": {
  "file": "quadrature.sv", "anchor": "always @(posedge clk) begin",
  "signal": "quadrature_tb.dut.clk", "edge": "posedge"
}
```

`input-captures.json` 中每次过程激活有独立的刻度、序号、RTL 行和原始位串。`event-samples.json` 的 `drive.capture` 关联该沿与稍后的公开断言。`drive.meaning=inputs_at_clock` 表示该时钟沿实际读取的引脚值。对多周期流水和乱序返回，在原断言处同时配置 `driveSequenceSignal` 以证明事务归属，两项核对均通过时标为 `scoreboard_transaction`。同笔驱动跨越多个可能采样沿、声明的驱动在沿前已被取代、时钟边沿不确定或无对应数据时，读取 `diagnosticVcdPath` 和采样日志定位 `invalid_evidence`。

两项功能都在一次 Icarus 回放中运行。报告的 `sourceProgram` 提供编译输出、实际执行的 VVP 副本、两者的 SHA-256 及探针插入位置数。执行副本在原驱动触发前写入私有来源寄存器，在原 DUT 时钟等待恢复时触发私有观测事件。正式源文件、测试台和独立验收脚本以原始字节参与编译。`vcdValueChecks` 计驱动及断言数据，`vcdCaptureChecks` 和 `vcdCaptureValueChecks` 分别计 RTL 过程激活及其中的输入和时钟读数。[Icarus 的文件行号映射实现](https://github.com/steveicarus/iverilog/blob/v12_0/vvp/file_line.cc)

在 ModelSim 中，每个 `sources` 锚点使用原测试台已经存在的 `$root` 整信号阻塞赋值，例如 `$root.quadrature_tb.a = level;`。为每行匹配独立的赋值和触发断点，同一个 `phase_driven` 可从多个来源触发。`drive-events.json` 的 `valueBeforeWrite` 是该来源所写信号的旧值，`values` 是当次驱动的输入快照。同值写入保留自己的序号和来源。

ModelSim 的单时钟采样锚定模块直接包含的 `always` 或 `always_ff` 过程。`vcdCaptureEdges.<检查ID>` 列出展开后的 `inputPins`、`outputPins`、`outputDrivers` 和 `processEntryLocation`。工具在回放中核对实际输入连接及所选输出的编译驱动位置，随后在首条执行语句读取 DUT 引脚。输入在该时间戳内先驱动、时钟随后到来时，槽位保存本次过程确实读到的值。同一源码行可以产生多个原生断点命中。工具保留该过程在本时刻的首次读数，并用 VCD 确认时钟只有一次确定位的跳变。[cocotb 的值变化与 HDL 执行阶段](https://github.com/cocotb/cocotb/blob/v2.0.1/docs/source/timing_model.rst#L70-L87)

运行 `tests/modelsim-drive-sources.ps1 -ModelSimBin <目录> -EvidenceDir <输出目录>` 可重现三个时间点。30 ns 的三笔原驱动按 `A → B → B` 顺序保存为 `00 → 01 → 01`。32 ns 的 DUT 输入是 `01`，对应最后一次 B 写入。33 ns 原断言确认 `position=3, invalid=1`。另有同一时刻到达的数据与时钟、两条断言共用一个过程、漏配来源和无关过程的对照用例。[ModelSim 回归](../scripts/rtl-check/tests/modelsim-drive-sources.ps1) · [FPGA 正交解码实物演示](https://www.youtube.com/watch?v=KBeABFhPUtw&t=108s)

在独立工作目录中设置 `$toolkit` 为工具目录的绝对路径。安装版使用 Skill 下的 `scripts/rtl-check`。另需 PowerShell 7.2+、Icarus、`iverilog-vpi` 及其 C 编译环境。

```powershell
$cli = Join-Path $toolkit 'rtl-check.ps1'
$config = Join-Path $toolkit 'examples/evaluation/quadrature/rtlcheck.json'
$json = pwsh -NoProfile -File $cli check -Config $config -OutDir ./tmp/quadrature-trace -Json
$result = ($json -join [Environment]::NewLine) | ConvertFrom-Json
$w = $result.waveformAcceptance
if ($LASTEXITCODE -ne 0 -or $result.validation.status -ne 'passed' -or $w.status -ne 'ready') {
    throw "$($result.error) $($w.diagnostic)"
}
$drives = Get-Content -Raw -LiteralPath $w.driveEventsPath | ConvertFrom-Json
$drives | Where-Object tick -eq 30000 | Format-Table sequence, sourceId, location,
    @{n='AB';e={$_.values.'quadrature_tb.a' + $_.values.'quadrature_tb.b'}}
$captures = Get-Content -Raw -LiteralPath $w.captureEventsPath | ConvertFrom-Json
$captures | Where-Object tick -eq 32000 | Format-List tick, precedingDriveSequence, clock, location, values
$w | Format-List vcdDriveChecks, vcdEventChecks, vcdCaptureChecks, vcdCaptureValueChecks, stimulusPath, openCommand
```

全例共 8 次输入驱动、8 次 DUT 过程激活、7 次原断言。驱动和断言共核对 30 项，时钟过程另核对 24 项引脚和时钟值。修复练习注入双位跳变漏报，原始断言在 33 ns 抓到故障。[修复清单](../scripts/rtl-check/examples/evaluation/quadrature.json) · [独立相位验收](../scripts/rtl-check/examples/evaluation/quadrature/quad_history_tb.sv)

#### 按规格检查未知相位

基础配置覆盖已知的 A、B 电平。另有四态配置，将每个 X 或 Z 视作一次采样中的未决电平。只有全部可能的二值解释都是双位跳变时，`invalid` 才为 1。全部解释都合法时为 0，两种解释都可能时为 X。相位未决时保持位置。例如 `00→0X` 一定有一位相同，`invalid=0`。`00→1Z` 可能跳一位或两位，`invalid=X`。[四态规格](../scripts/rtl-check/examples/evaluation/quadrature/spec-four-state.txt) · [四态配置](../scripts/rtl-check/examples/evaluation/quadrature/four-state.json)

指定 `quadrature/four-state.json` 运行同一个 `check`。在原断言和 64 组二值历史之外，具名回归枚举 256 组四态相位对，参考模型枚举每个未决位可能的二值解释，并用 `!==` 比较位置和错误标志。其中 192 组的预期标志为 X。若 RTL 只枚举四种确定的双位跳变，其余一律输出 0，则二值练习通过，四态回归会在 `00→1X` 报出 `expected=0/x actual=0/0`。按需用 `rtl-evaluate.ps1 -Mode repair -Manifest` 加载四态练习清单。[独立四态参考模型](../scripts/rtl-check/examples/evaluation/quadrature/quad_four_state_tb.sv) · [四态修复练习](../scripts/rtl-check/examples/evaluation/quadrature-four-state.json)

### 时钟与异步复位共同唤醒过程

两级复位同步器在复位断言时立即清零，在释放后的第二个时钟上升沿拉高输出。练习在 3 ns 拉低复位，4 ns 原断言读到 `released=0`。5 ns 释放，7 ns 和 12 ns 两次上升沿后，8 ns 与 13 ns 的断言依次读到 `0`、`1`。16 ns 再次在两次时钟沿之间断言复位。独立测试以 64 组三步操作历史检查断言、释放、时钟和短脉冲。[公开测试台](../scripts/rtl-check/examples/evaluation/reset-release/reset_release_tb.sv) · [独立验收](../scripts/rtl-check/examples/evaluation/reset-release/reset_history_tb.sv) · [OpenTitan 两级复位同步参考](https://github.com/lowRISC/opentitan/blob/dab51fc10c997945f90be5c9632ae402441e67c6/hw/ip/prim_generic/rtl/prim_rst_sync.sv) · [单触发器时钟与复位敏感表教学 3:40](https://www.youtube.com/watch?v=1tyifNPLJrc&t=220s)

在断言的 `vcdSampleEvent.driveCaptureEdge` 中写全原 RTL 过程的两个敏感项，将两条单比特引脚都列入 `waveformAcceptance.signals`。两项可以具有相同极性。`slots` 表示同一 VCD 刻度可分开保留几次真实的过程激活，默认是 1。工具按原编译程序核对两条连接、极性、完整敏感表和被检查的输出。测试台、独立验收和 RTL 源文件均从通过验收的快照读取。[完整配置](../scripts/rtl-check/examples/evaluation/reset-release/rtlcheck.json)

```json
{
  "signal": "reset_release_tb.dut.clk",
  "edge": "posedge",
  "async": { "signal": "reset_release_tb.arst_n", "edge": "negedge" },
  "file": "reset_release.sv",
  "anchor": "always @(posedge clk or negedge arst_n) begin",
  "slots": 2
}
```

`input-captures.json` 的 `values` 是原过程恢复执行时的引脚。`cause.candidates` 按同次回放的观测顺序列出原过程等待期间符合敏感表的四态转换，包括 `0→X`、`X→1`、`1→Z` 和 `Z→0`。窄脉冲可以在过程读取引脚前结束。复位持续有效时，也可以由时钟独自唤醒过程。`unique` 表示该次等待只观察到一个候选。`multiple` 时须保留全部候选，唯一唤醒来源未确定。同一刻度的两次过程激活按各自的 `sequence`、`slot` 和引脚值查看。[Icarus 四态边沿定义](https://github.com/steveicarus/iverilog/blob/v12_0/vvp/event.cc#L186-L202) · [等待者处理](https://github.com/steveicarus/iverilog/blob/v12_0/vvp/event.cc#L238-L248)

ModelSim 的敏感表断点记录原编译进程何时重新等待、何时醒来，过程入口断点保存实际读取的引脚。`vcdCaptureEdges.<检查ID>.sensitivityPins` 给出编译后的两个 DUT 端口，`outputDriverStatements` 给出原输出赋值位置。`cause.source=modelsim_vcd` 的候选来自两次原断点之间的 VCD 记录。`modelsim_list` 的候选来自 0 ns 的原生 delta 列表，从 `startupEventListPath` 打开。即使首次唤醒先于第一笔具名驱动，报告也保留该列表。输入赋值仍须使用明确的 `$root` 路径。观察模块以 `1fs/1fs` 记录 `$time`。[ModelSim 复位回归](../scripts/rtl-check/tests/modelsim-reset-causes.ps1)

在 GTKWave 中，`cause.counters[].sampledSignal` 指向两个来源的计数轨。`cause.vcdHistory.sampledSignal` 指向顺序轨，每字节记录一条转换，从旧到新保留最后八条。`vcdHistory.firstCandidate` 从 1 起计，`count` 和 `hex` 给出可从该轨读回的范围及编码。例如 `0114` 表示时钟 `0→1` 后复位 `1→0`。更长的序列在 `cause.candidates` 和原始采样日志中完整保留。`vcdCaptureCauseChecks` 是经核对的激活数，`vcdCaptureCauseCandidates` 是这些激活内的候选总数，`vcdAmbiguousCaptures` 是多候选激活数。

原测试台有真实事务序号时使用 `driveSequenceSignal`。`drive.meaning=inputs_at_process` 说明断言前最近一次已执行的过程入口采到了哪些引脚，同一次复位驱动可跨越多个时钟。零仿真时长的脉冲行为受仿真器调度及端口传播影响。ModelSim 扩展用例含一次只发生在测试台端的复位脉冲，DUT 端口没有发生对应转换。两个仿真器的报告各自保留实际看到的候选。硬件时序与亚稳态需要对应器件的时序和 CDC 检查。

```powershell
$config = Join-Path $toolkit 'examples/evaluation/reset-release/rtlcheck.json'
pwsh -NoProfile -File (Join-Path $toolkit 'rtl-check.ps1') check -Config $config
$manifest = Join-Path $toolkit 'examples/evaluation/reset-release.json'
pwsh -NoProfile -File (Join-Path $toolkit 'rtl-evaluate.ps1') -Mode repair -Manifest $manifest -ReuseControls
pwsh -NoProfile -File (Join-Path $toolkit 'tests/modelsim-reset-causes.ps1') -ModelSimBin 'C:/EDA/ModelSim/win64' -EvidenceDir './rtl-reset-evidence'
```

两个故障分别会在 8 ns 提前释放和 4 ns 漏掉异步断言。核对原断言、独立历史与波形导出状态后，再按报告里的 `openCommand` 打开 GTKWave。[修复练习清单](../scripts/rtl-check/examples/evaluation/reset-release.json)

### 用 Yosys 核对单比特 CDC 同步链

翻转同步器将源时钟域的一次脉冲变成电平翻转，目的域同步该电平并检测变化。练习约定，相邻源脉冲之间至少有三个目的时钟上升沿。公开测试使用两个独立时钟，独立验收在 16 组合法历史中检查 32 次交付。另一次实验在两次目的采样之间连续翻转两次，目的端实测交付 0 次，记录为间距约定以外的行为。[RTL 与数字规格](../scripts/rtl-check/examples/evaluation/pulse-cdc/spec.txt) · [独立验收](../scripts/rtl-check/examples/evaluation/pulse-cdc/pulse_phase_tb.sv) · [OpenTitan 脉冲同步器](https://github.com/lowRISC/opentitan/blob/dab51fc10c997945f90be5c9632ae402441e67c6/hw/ip/prim/rtl/prim_pulse_sync.sv) · [目的域同步与脉冲恢复课程 2:38](https://www.youtube.com/watch?v=BhJbTPOZU8k&t=158s)

结构配置额外声明源域寄存器 `phase` 和目的域第二级 `stable`。Yosys 用同一候选 RTL 展开层级并生成通用逻辑网表。检查从指定目的端逐位逆向追到源端，核对级数、触发沿、各级数据连接以及每个中间位的全部消费者。例中将异或逻辑提前到首级后再寄存，公开和独立仿真仍可通过，但首级 Q 多驱动了一个异或门输入。报告会指出该单元、引脚、位和可定位的原始 RTL 行。[结构配置](../scripts/rtl-check/examples/evaluation/pulse-cdc/structural.json) · [结构规格](../scripts/rtl-check/examples/evaluation/pulse-cdc/spec-structural.txt) · [三项修复练习](../scripts/rtl-check/examples/evaluation/pulse-cdc.json)

```json
{
  "cdc": {
    "top": "pulse_sync",
    "chains": [{
      "id": "pulse_level",
      "source": "phase", "sourceClock": "src_clk",
      "destination": "stable", "destinationClock": "dst_clk", "stages": 2
    }]
  }
}
```

端点可以是标量、展开后的层级名或一个明确的 HDL 位。`lane[1].sync[4]` 指 generate 循环索引为 1 的实例内 `sync` 的 HDL 第 4 位。报告中的 `index` 是 Yosys 单元引脚内的位置，正序、倒序和非零起始位号按 HDL 声明换算。`sourceClock` 省略时，源须是顶层输入位。声明时，源须由该时钟的启动寄存器 Q 驱动。`sourceEdge`、`destinationEdge` 默认为 `posedge`，也可配置 `negedge`。接收级至少两个，使用同一目的时钟连续采样，中间级只接下一对应位的 D。最后一级可驱动业务逻辑。复位域交互、时钟约束、布局和亚稳态可靠性需单独核验。

Yosys 从 PATH 查找，也可设置 `cdc.executable`。通过 `cdc.parameters` 指定硬件顶层的整数参数。硬件顶层与公开顶层相同时默认沿用项目参数。显式的 `cdc.defines` 决定本次宏配置。省略时，同一综合顶层采用 `synthesis.defines`，其余采用项目 `defines`。将头文件列入 `supportFiles`，头文件搜索顺序由 `includeDirs` 决定。报告保存有效宏和参数、输入文件摘要、网表哈希和 Yosys 版本。

```powershell
$cdcConfig = Join-Path $toolkit 'examples/evaluation/pulse-cdc/structural.json'
pwsh -NoProfile -File (Join-Path $toolkit 'rtl-check.ps1') check -Config $cdcConfig
$manifest = Join-Path $toolkit 'examples/evaluation/pulse-cdc.json'
pwsh -NoProfile -File (Join-Path $toolkit 'rtl-evaluate.ps1') -Manifest $manifest -Mode repair -CaseId first-stage-drives-logic
```

查原设计用 `initial.cdc`，查修复候选用对应的 `attempts[].check.cdc`。从 `evidencePath` 打开逐链记录，从 `netlistPath` 查看原始连接。`chain_violation` 是可定位的结构失败。缺少端点、驱动不唯一或不透明单元导致的 `cdc_inconclusive` 应先补足模型或核对配置。公开用例、结构检查和独立验收均通过后，候选才可接受。测试台检出评测把 CDC 拒绝计作 `hardware_rejected`。结论只覆盖此次网表中列出的路径和位。

### 复位释放链与业务寄存器

对异步断言、同步释放的直接移位链，用 `cdc.resetChains` 检查各级寄存器和指定业务寄存器的复位脚。可单独使用，也可与普通 `cdc.chains` 并列。两个数组里的 `id` 在整个配置内唯一。第一次运行 yowasp-yosys 时编译缓存可能超过默认超时时间。下方命令留出 120 秒。若准备阶段报告超时，先查进程日志，不能计作故障检出。以下示例选自[双时钟复位工程](../scripts/rtl-check/examples/evaluation/reset-domains/rtlcheck.json)。

```json
{
  "cdc": {
    "top": "reset_domains",
    "resetChains": [
      {"id":"a","source":"arst_n","destination":"a_reset_n","destinationClock":"aclk","activeLevel":0,"stages":2,"sinks":["a_q"]},
      {"id":"b","source":"arst_n","destination":"b_reset_n","destinationClock":"bclk","activeLevel":0,"stages":3,"sinks":["b_q"]}
    ]
  }
}
```

- `activeLevel` 为整数 0 或 1，表示原始复位与末级输出共同的有效电平。`source` 和 `destinationClock` 必须是不同且驱动唯一的顶层输入位。每一级直接使用原始异步复位，复位值等于有效电平。第一级 D 固定为相反值，后续级直接连接前一级 Q，所有中间级只能驱动下一级相应的 D 位。`destinationEdge` 默认为 `posedge`，也可指定 `negedge`。`stages` 至少为 2。
- `sinks` 填写一个或多个寄存器 Q 位名，例如 `capture[1]`。这里只核对它们的时钟、采样沿和异步复位连接，允许业务数据寄存器有使能及自己的复位数据。省略该字段时只检查同步链。结论不延伸到未列出的位和其它域。同步复位、极性转换或测试模式下经过选择器的复位应按各自规格另验。
- 在 `cdc.evidencePath` 查 `resetChains[].stages` 和 `sinks`。位号对应 `resetNetlistPath` 指向的合并前网表，摘要为 `resetNetlistSha256`。普通同步链仍使用优化后的 `netlistPath`。MCP 的 `checkedChains` 是两类合计，`checkedResetChains` 是其中的复位链数。用 `failingChain` 查失败链。若端点不存在、驱动不明或两个接收位名指向同一位，先检查配置和网表，保留未决结论。

```powershell
$lab = Join-Path $toolkit 'examples/evaluation'
$check = Join-Path $toolkit 'rtl-check.ps1'
$evaluate = Join-Path $toolkit 'rtl-evaluate.ps1'
pwsh -NoProfile -File $check check -TimeoutSeconds 120 -Config (Join-Path $lab 'reset-domains/rtlcheck.json')
pwsh -NoProfile -File $evaluate -TimeoutSeconds 120 -Manifest (Join-Path $lab 'reset-domains.json') -Mode testbench -ReuseControls
```

[八道故障](../scripts/rtl-check/examples/evaluation/reset-domains.json)用相同的 RTL 副本对比 `sampling` 和 `structural`。查 `cases[].profileSuites.cdc` 确定该格启用了哪些检查。公开仿真通过后先做结构检查，再执行独立验收。结构拒绝只记为 `hardware_rejected`。用不含 CDC 的对照组区分 `validation_only` 和 `survived`。原工程检查、修复和候选写回都保留完整约束。

[停钟重启练习](../scripts/rtl-check/tests/reset-closure.py)接受两次 `-Mode testbench -Json` 保存的完整报告，先 Icarus 后 ModelSim，第三个参数是尚不存在的输出目录。分别复制工程和清单，在第二份工程配置中指定 ModelSim。保留两个评测目录，并将两套仿真器的命令加入 PATH，使用 Python 3 运行。脚本从复位后枚举 336 个可达二值状态和 7,140 个合法转移。禁止复位在任一上升沿改变，禁止本域数据在本域上升沿改变。对正确机器的每条边只走一次最短前缀，可能看不到错误状态对后续输出的影响。补充 80 个高电平停钟释放后的重启序列，检查 `a-gated-release` 的 `coreVisibleMismatch` 和 `visibleMismatch`。

[首级分叉反例](../scripts/rtl-check/examples/evaluation/reset-fanout/rtlcheck.json)故意违反末级连接要求，`check` 应以退出码 1 报 `extra_load` 和 `sink_reset`。在 Windows 的 Quartus II 13.0.1 SP1、Cyclone IV E EP4CE6E22C8 上，可继续运行下面的[布线实验](../scripts/rtl-check/examples/evaluation/reset-fanout/replay.ps1)。命令假定 Yosys 和 Icarus 已在 PATH，可另传 `-Yosys` 和 `-IcarusBin`。根据本机安装位置替换 Quartus 路径。

```powershell
pwsh -NoProfile -File $check check -TimeoutSeconds 120 -Config (Join-Path $lab 'reset-fanout/rtlcheck.json')
pwsh -NoProfile -File (Join-Path $lab 'reset-fanout/replay.ps1') -QuartusBin 'C:/altera/quartus/bin64'
```

该脚本分别使用默认优化和关闭重复寄存器合并的配置，核对拟合网表中每一个异步清零端。每份布局在三个工作角分别检查恢复和移除时间。查看输出目录下 `summary.json` 的 `projects.*.views`。正常组 `full` 应覆盖两个端点。例外组 `cut` 刻意排除一路，余量仍可为正。`tight` 将时钟周期收紧到 1 ns，覆盖完整但恢复时间违例。脚本通过表示实验如期复现了对照和反例。器件和工具版本不同需要重新核对端点及报告格式。范围限于本地释放寄存器到业务寄存器异步清零端的路径，外部复位、最小脉宽、亚稳态和板级行为仍需单独验证。

## CORDIC 相位与波形复核

适用于有符号、等比例 x/y 输入及有符号整圈相位码，按输入顺序逐笔返回结果。练习用 16 次 CORDIC 向量迭代计算 atan2(y,x)，一圈 4096 码。权威规格在样例的 `spec.txt`。按本指南开头的目录运行，当前目录应包含 `rtl-check/`。

```powershell
$p = './rtl-check/examples/evaluation/cordic-phase'
pwsh -File ./rtl-check/rtl-check.ps1 check -Config "$p/rtlcheck.json" -TimeoutSeconds 150 -Json
pwsh -File ./rtl-check/rtl-evaluate.ps1 -Manifest ./rtl-check/examples/evaluation/cordic-phase.json -Mode testbench -ReuseControls -Parallelism 3 -TimeoutSeconds 150 -Json
```

主测试使用 8 位输入，公开回归 `wrap12` 将位宽改为 12，并选作波形回放。独立验收覆盖全部 4 位和 8 位输入组合，12 位使用 32,771 次定向输入及 8,192 次固定种子输入。测试组合比较命令单独衡量主测试、追加公开回归和再追加 4 位穷举后的检出率。完整检查仍按配置执行三套独立验收。

### 可选的相位诊断

在 `waveformAcceptance` 中配置 `verifyVcd`、沿前采样和带复位的 `handshakes`。将以下对象放入 `orderedPipeline`，两个通道分别用 `holdWhileStalled: true` 要求稳定，且不启用掩码、条件变更或撤销。样例的 `expectedEdges` 只适用于这次 210 沿的公开回归。

```json
{
  "domain": "default", "input": "input", "output": "output", "expectedEdges": 210,
  "phaseVector": {
    "x": "phase_tb.x_in", "y": "phase_tb.y_in",
    "phase": "phase_tb.phase", "defined": "phase_tb.defined_out",
    "maxErrorCodes": 1, "exactOctants": true
  }
}
```

- x 和 y 指向输入载荷，等宽 2 至 24 位。phase 和 defined 分别指向 3 至 24 位的输出相位码和 1 位定义标志。四者必须互异。`phaseVector` 和 `fifo` 不能同时使用。
- 设相位宽度为 P，每圈 N = 2^P 码。按输入握手锁存的向量，用 atan2(y,x) 计算参考相位，乘 N/(2π) 后四舍五入到整数，半码向远离零的方向取整，再折回有符号范围。原点要求定义位和相位均为 0。其余点定义位为 1。`exactOctants` 为 true 时，坐标轴和对角线必须精确。其余点的环形误差绝对值不得超过 `maxErrorCodes`。容差为小于半圈的非负整数。
- 原断言、独立验收和波形诊断分别读数。报告的 `waveformAcceptance.phaseVectorSummary` 汇总 `matched`、`mismatch` 或 `inconclusive`。数值诊断不修改验收结论。另查 `handshakeHolds` 的输入和输出保持统计。输入握手前发生违规变化时，已接收的向量仍可能算出正确角度。已知违规可以明确报错，无法配对、X/Z、未完成或没有交付时不能宣称全部匹配。复位取消的记录在 `ordered-pipeline.json` 的 `samples` 中保留。
- 查 `stimulus.md` 中的「向量相位与环形误差」以及 `ordered-pipeline.json` 的 `phaseVector.checks`。普通采样表中的相位预期只有在测试台要求精确时才作为逐位预期记录。另表的数值参考来自数学模型。例如第一笔输入 (-1304, 1) 的参考为 -2048，实测为 2047，直接差为 4095，环形差为 -1。它在 25 ns 接收、195 ns 首次有效、215 ns 交付。交付沿的输入引脚已属于下一笔。

对于接近半码的输入，诊断器采用十进制高精度复算。若精度仍不足，结果标为 `ambiguous_rounding` 并保留实际值。

### 数值边界复算

安装 Icarus 和 Python 3.10 以上后，在相同运行目录执行下列命令。仅使用 Python 标准库，脚本在新建输出目录中编译仿真副本。默认读取练习的 RTL。`--mutations` 对原始样例额外注入保护位不足和截断两个错误。

```powershell
$out = Join-Path ([IO.Path]::GetTempPath()) ('phase-' + [guid]::NewGuid().ToString('N'))
python -B ./rtl-check/examples/evaluation/cordic-phase/analysis/audit.py --out $out --mutations
Get-Content -LiteralPath (Join-Path $out 'summary.json')
```

用 `highlights.tsv` 看典型输入，用 `w8/comparison.tsv` 与 `w12/comparison.tsv` 看逐笔测量。这套独立复算在 12 位下选择轴线、对角线、极值和靠近舍入边界的向量。它与系统验收中的 12 位向量集合不同，两者都没有穷举全部 12 位输入。

## 连续背压的验证和诊断

[字节流波形](../scripts/rtl-check/examples/evaluation/byte-divrem/wait-waveform.json)按每个上升沿之前的引脚核对受阻数据。对启用 holdWhileStalled 的通道，读取 waveformAcceptance.handshakeHolds 中的 stalledEdges 和 runs。longest 记录最长连续受阻段，longestHeldToTransfer 只记录保持检查通过且成功交付的段。受阻 512 拍可以来自两个独立的 256 拍区间。

~~~powershell
pwsh -File ./rtl-check/rtl-check.ps1 check -Config ./rtl-check/examples/evaluation/byte-divrem/wait-waveform.json -Json
pwsh -File ./rtl-check/rtl-evaluate.ps1 -Manifest ./rtl-check/examples/evaluation/byte-wait.json -Mode testbench -ReuseControls -Parallelism 3
~~~

用[独立验收](../scripts/rtl-check/examples/evaluation/byte-divrem/wait.json)追加逐字节等待和复位，使用[故障清单](../scripts/rtl-check/examples/evaluation/byte-wait.json)比较不同测试配置。另有[形式验证脚本](../scripts/rtl-check/examples/evaluation/byte-wait-proof/prove-wait.py)单独检查帧状态及握手，记录任意初态与复位后范围两份结论。详见 Skill 的 references/stall-runs.md。

## Quartus 引脚限额与板级证据

[引脚不足演示](../scripts/rtl-check/examples/evaluation/quartus-io-fit/rtlcheck.json)使用 EP4CE6E22C8。自检和综合通过后，预期在 Fitter 阶段报告 1 个未放置的输出。实际有 3 条不同 Bank 的尝试记录。[字节流除法器](../scripts/rtl-check/examples/evaluation/byte-divrem/quartus.json)使用相同的目标器件，外部是独立的 22 引脚串行字节接口。两者均未指定实际板卡的管脚。需要 Icarus 和 Quartus II。

```powershell
pwsh -File ./rtl-check/rtl-check.ps1 check -Config ./rtl-check/examples/evaluation/quartus-io-fit/rtlcheck.json -Json
pwsh -File ./rtl-check/rtl-check.ps1 check -Config ./rtl-check/examples/evaluation/byte-divrem/quartus.json -Json
pwsh -File ./rtl-check/rtl-evaluate.ps1 -Manifest ./rtl-check/examples/evaluation/byte-divrem.json -Mode testbench -ReuseControls -Parallelism 3
```

从 `initial.fit.ioPlacement` 核对 `device`、`revision`、`totalPins`、`packagePins` 和 `limits`。对照 `reportLine`、`stdoutLine` 与相应文件摘要。标准限制、方向限制、未放置端口和具体 Bank 尝试分别记录，前后两组 Bank 余量不能相加。未能核验的补充诊断不替代原始验收。

配置板级 QSF 时用 `fit.board.complete` 与 `mismatches` 核对端口约束、位置和电平。工具支持带双引号的 IO_STANDARD 赋值名，拒绝冲突或不支持的板级写法。板级解析不执行 Tcl。详见 Skill 中的 `references/io-placement.md`。

## 整数除法器与全精度重构

[公开样例](../scripts/rtl-check/examples/evaluation/divrem/rtlcheck.json)按输入握手锁存模式，交付时输出商和余数。独立验收覆盖 4 位、8 位穷举以及 64 位定向和固定种子输入。两个特殊分支为除零和最负数除以 −1。正常分支核对全精度重构、余数范围与符号。

```powershell
$example = './rtl-check/examples/evaluation/divrem'
pwsh -File ./rtl-check/rtl-check.ps1 check -Config "$example/rtlcheck.json" -Json
pwsh -File ./rtl-check/rtl-evaluate.ps1 -Manifest "$example.json" -Mode testbench -ReuseControls -Parallelism 3
python -B "$example/analysis/audit.py" --out ./divrem-audit
```

将可选的 `waveformAcceptance.orderedPipeline.division` 映射到输入端的 signedMode、dividend、divisor 和输出端的 quotient、remainder。四个数据端口等宽，支持 2 至 64 位。诊断引脚必须位于 VCD 的相应握手载荷中，并启用双向保持检查。详见 Skill 中的 `references/division.md`。

从 `waveformAcceptance.divisionSummary` 读摘要，从 `ordered-pipeline.json` 的 `division.checks` 读逐笔记录。十进制字段采用字符串以免高位丢失。普通分支中若 identityModuloWidth 为真而 identity 为假，说明窄位宽乘加掩盖了错误。诊断只用于解释回放，自动通过仍由原测试和独立验收决定。复算需要 Python 3.10+、Icarus 和一个尚未创建的输出目录。

## 本地复位路径验收

适用于 Quartus TimeQuest。设两级复位同步器的末级驱动两位业务寄存器。若一个时序例外只排除了第 2 位（通道 1）的恢复检查，普通建立和保持余量仍可能全为正。可选的 `synthesis.timing.resetPaths` 逐条确认这些路径是否真正接受时序分析。未配置时沿用原流程。

按本指南开头的运行目录执行下列命令，当前目录应包含子目录 `rtl-check/`。将 Icarus 和 Quartus 的命令行目录加入当前进程的 PATH。示例使用 Quartus II 13.0.1 SP1、Cyclone IV E EP4CE6E22C8，示例 I/O 延迟只用于练习。

```powershell
$demo = './rtl-check/examples/evaluation/reset-timing'
pwsh -File ./rtl-check/rtl-check.ps1 check -Config "$demo/rtlcheck.json" -TimeoutSeconds 120
pwsh -File ./rtl-check/rtl-check.ps1 check -Config "$demo/alias-one.json" -TimeoutSeconds 120
pwsh -File ./rtl-check/rtl-evaluate.ps1 -Manifest ./rtl-check/examples/evaluation/reset-timing.json -Mode check -TimeoutSeconds 120
```

第一条应通过，第二条故意失败，第三条验证工具能检出「外部复位加数据屏蔽」接线故障。改为 `-Mode repair` 会调用 Codex，在隔离副本中尝试修复并复测。MCP 的 `check` 返回精简结果，其中 `initial.timing.resetPaths.firstFailure` 给出第一个失败端点。

### 怎样选择端点

根据预期结构和实际 Fitter 网表，逐一声明末级释放寄存器到每个业务寄存器的路径。这里的名字来自拟合器。使用实际名称和大小写，包括位号、层级和复制后缀。一个声明只检查同一时钟发起与接收的关系。若同一组引脚有多个时钟模式，每个需要的模式独立填写。禁止通配符和重复的起点、终点、时钟组合。以下片段放在 `synthesis.timing` 内。

```json
{
  "sdcFiles": ["core.sdc"],
  "clocks": {"core": 20},
  "requireFullyConstrained": true,
  "resetPaths": [
    {"id":"lane0","from":"release_n~reg0","to":"capture[0]~reg0","clock":"core"},
    {"id":"lane1","from":"release_n~reg0","to":"capture[1]~reg0","clock":"core"}
  ]
}
```

每项可分别指定非负的 `minRecoverySlackNs`、`minRemovalSlackNs`，均默认为 0。另检查实际时钟边沿关系，防止例外放松要求但仍有正余量。`maxRecoveryRelationshipNs` 默认为该时钟周期，`minRemovalRelationshipNs` 默认为 0。若 20 ns 时钟的发起和接收沿相反，且原设计要求相差半周期，可按时钟定义明确填写 10 和 -10。对时钟、极性与例外先核对规格，保持原 SDC 不变。

### 怎样判断结果

检查当前版本对应的 `timing.resetPaths`。初检位于 `initial.timing.resetPaths`，修复后查看实际采用版本的复测结果。每个工作角对每项声明检查 recovery（恢复）和 removal（移除）。先查 `timed / expected`，再查 `status` 和每项 `checks[].reason`。

| 配置或现象 | 本例结果 | 下一步 |
| --- | --- | --- |
| `rtlcheck.json` | 12/12，三个工作角均通过 | 核对最差余量和实际 `capturePin` |
| `setup-cut.json` 或 `hold-cut.json` | 9/12 | 前者只排除第 2 位（通道 1）恢复，后者只排除移除 |
| `alias-one.json` | 21/24 | core 9/12，slow 12/12，检查第 2 位（通道 1）的 core 恢复例外 |
| `stale-source.json` 与 `retarget.json` | 0/12 与 12/12 | 两者使用同一组 SDC。对照拟合后实际驱动寄存器的副本名 |
| `recovery.json` 或 `removal.json` | 12/12，余量违规 | 逐角查具体引脚、实际余量与门限 |

- `false_path` 表示查询命中了时序例外。即使排除报告打印了正数，工具仍将该项余量留空。`untimed` 表示两端存在，指定时钟下的正常和排除查询都没有这条路径。`missing_endpoint` 会列出未找到的寄存器。
- `relaxed_relationship` 表示边沿关系超出规格。`recovery_violation` 和 `removal_violation` 分别表示相应余量不足。已有整体时序失败时保留其原因，并附上路径诊断。工具错误或原始证据矛盾不能通过。
- `reportPath` 与 `registersPath` 指向汇总表和所查询的寄存器清单。每条可查询的记录含正常和排除报告路径及 SHA-256。报告中的名称、命令、时钟、边沿关系、到达时间、要求时间与引脚需要相符。用 `rtl-check/tests/timequest-reset.ps1` 和 `rtl-check/tests/timequest-reset-evidence.ps1` 回归，均可指定 `-QuartusMap` 和 `-EvidenceDir`。

这里只验收声明的本地路径。未声明的使用者、跨时钟关系、外部复位脉宽、亚稳态和板级行为需另行验证。配合 `cdc.resetChains` 检查原始结构，保留主测试台及原有独立验收。仅在规格与 RTL 能确认设计错误时修改允许编辑的源文件。更换器件或工具后重新核对寄存器和原生报告格式。

## 选择 FPGA 开发工具

在项目 JSON 中设置 `synthesis.engine`。配置后，仿真和公开回归通过的版本还要接受所选工具的综合检查。可定位到 RTL 的综合错误会用于 Codex 修复。器件配置、许可证或无法确认结果等工具错误会结束当前检查。候选复检和写回沿用同一个工具，约束随源码一同固定在输入快照中。

下表中的器件用于展示配置格式。实际工程使用板卡对应的器件、封装和速度等级。

| FPGA 厂商 | 开发软件 | `synthesis.engine` | 器件配置示例 | 可选约束与实现 |
| --- | --- | --- | --- | --- |
| AMD / Xilinx | Vivado | `vivado` | `device: "xc7a35tcpg236-1"` | XDC，支持布局布线及裕量报告。 [Vivado Tcl](https://docs.amd.com/r/en-US/ug835-vivado-tcl-commands/synth_design) |
| 高云 | Gowin EDA | `gowin` | `device: "GW1NR-LV9QN88PC6/I5"`，`deviceVariant: "GW1NR-9C"` | CST、SDC，支持布局布线和布线后时序核验。 |
| Lattice | Radiant | `radiant` | `device: "LIFCL-40-8BG400C"`，`performance: "8_High-Performance_1.0V"` | PDC、SDC、FDC，支持布局布线。 [Radiant Tcl](https://www.latticesemi.com/api/document/download?id=55284) |
| Lattice | Diamond | `diamond` | `device: "LCMXO2-1200HC-4TG100C"` | LPF、SDC、FDC，支持布局布线。 [Diamond Tcl](https://www.latticesemi.com/api/document/download?id=54428#page=2656) |
| Microchip | Libero SoC | `libero` | `family: "PolarFire"`，`device: "MPF100T"`，`package: "FCVG484"`，`speed: "-1"` | SDC，支持布局布线。 [Libero Tcl](https://www.microchip.com/content/dam/mchp/documents/FPGA/swdocs/libero/libero_soc_tcl_cmd_ref_ug_2025_1.pdf) |
| Efinix | Efinity | `efinity` | `family: "Titanium"`，`device: "Ti60F225"`，`timingModel: "C4"` | 综合映射，工程使用 2026.1 的 XML 格式。 [Efinity 命令行](https://www.efinixinc.com/docs/efinity-command-line-v1.1.pdf) |
| Altera / Intel FPGA | Quartus | `quartus`（默认） | `family: "Cyclone IV E"`，`device: "EP4CE6E22C8"` | 综合、布局布线、板级引脚、TimeQuest 时序。 |
| 盘古 | Pango PDS | `pango` | 见下方盘古配置。 | 综合、布局布线、板级引脚、布线后时序和 ModelSim 功能网表仿真。 |

### 配置示例

把下面的 `synthesis` 配置加入项目 JSON，将程序路径和约束文件换成工程实际位置。

```json
{
  "synthesis": {
    "engine": "vivado",
    "top": "counter",
    "device": "xc7a35tcpg236-1",
    "executable": "C:/EDA/Vivado/bin/vivado.bat",
    "constraintFiles": ["counter.xdc"],
    "implementation": true
  }
}
```

- `synthesis.top` 是硬件顶层模块。`constraintFiles` 相对配置目录。`implementation: true` 追加布局布线。Vivado 的裕量详见 `timing-summary.rpt`。Gowin、Quartus 和 PDS 可设置布线后时序限值。
- `executable` 可指定程序的绝对路径。默认在 `PATH` 查找 `vivado`、`gw_sh`、`radiantc`、`diamondc`、`libero` 或 `efx_run`。Windows 的 Radiant 和 Diamond 可分别指定各自安装目录中的 `bin/nt64/pnmainc.exe`。Libero 可指定 `Designer/bin/libero.exe`。Lattice 的 Verilog 和 SystemVerilog 综合使用随软件安装的 Synplify Pro。
- 公共的 `sources`、`includeDirs` 和 `supportFiles` 用于生成独立硬件工程。仿真模型、测试台和独立验收测试台分别留在对应的仿真阶段。Gowin 和 Efinity 的硬件宏可在 RTL 引用的头文件中声明。其他新增工具可读取 `synthesis.defines`。
- Efinity 使用 `efx_run --flow map`。Windows 会加载安装目录中与启动程序配套的 `bin/setup.bat`。本地 JSON 的 `initial.synthesis.artifactDirectory` 保存生成的工程、日志相关产物和工具报告。

已将 Gowin 的器件与检查流程配置到 [计数器样例](../scripts/rtl-check/examples/evaluation/counter/gowin.json)。将 `gw_sh` 所在目录加入 `PATH`，然后从 Skill 的 `scripts/` 目录运行以下命令。

```powershell
pwsh -NoProfile -File ./rtl-check/rtl-check.ps1 check -Config ./rtl-check/examples/evaluation/counter/gowin.json
```

本机使用 Gowin EDA 1.9.11.03 Education 验证了综合、布局布线和 RTL 错误定位。Vivado、Radiant、Diamond、Libero 和 Efinity 的接入流程用模拟启动器验证，原生工具执行仍需相应安装和许可。

### Gowin DSP 用量与原语核验

在 `synthesis.dspBlocks` 指定布线后的资源范围。`DSP` 使用 Gowin 资源表中的物理用量单位，允许小数。原语名对应布线网表中的实例数，使用整数。

```json
"dspBlocks": {
  "DSP": {"min": 1, "max": 1},
  "MULTADDALU18X18": {"min": 1, "max": 1}
}
```

`fit.dspBlocks.counts.DSP` 保存原生资源行与容量。`primitiveCounts`、`placements` 和 `netlistPath` 用于交叉核对原语类别、实例、放置位置和网表行号。同次布线的两只 `MULT9X9` 可以占 0.5 个 DSP 单位，一只 `MULT36X36` 可以占 2 个 DSP 单位。资源表省略 DSP 时，用完整的 Post-Place 和网表证明确实没有 DSP 实例。超过已报告容量的最低需求先报配置错误。可核对的实测用量低于或高于范围时返回 `dsp_block_limit`。DSP 与 BSRAM 可以在同一工程分别验收。[配置](../scripts/rtl-check/examples/evaluation/gowin-signed-mac/rtlcheck.json) · [回归](../scripts/rtl-check/tests/gowin-dsp.ps1)

12 位有符号乘加练习把输入乘积累加进 28 位寄存器，支持同步复位、清零、使能保持和模回绕。逐位移位加法版通过相同的功能测试，布线后使用 0 个 DSP 和 515 个逻辑资源。恢复有符号乘积推断后，同一设计使用 1 个 DSP 和 1 个逻辑资源，网表中放置一只 `MULTADDALU18X18`。验收复跑三档 SDF，各检查 12 次原断言。独立测试执行 326 次检查，覆盖正负两种回绕。[移位加法故障练习](../scripts/rtl-check/examples/evaluation/gowin-dsp.json)

Yosys 的 Gowin 映射将乘法操作数的符号分别绑定到 `ASIGN` 与 `BSIGN`。本例的原生网表也可沿这两个端口检查扩展后的操作数。Nandland 的有符号乘法章节与 Matthew Watkins 的 DSP 推断课程可配合样例学习。[Gowin 映射源码](https://github.com/YosysHQ/yosys/blob/5ea073d45e3988d6115616f56a82547b5befea7d/techlibs/gowin/dsp_map.v#L26-L49) · [有符号乘法 15:06](https://www.youtube.com/watch?v=ys1ftk5a2A4&t=906s) · [DSP 使用方式 3:21](https://www.youtube.com/watch?v=IemkQhB1kiw&t=201s)

### Gowin 布线后时序核验

在 `synthesis.constraintFiles` 中列出实际使用的 SDC，再用 `synthesis.timing.clocks` 声明要核验的时钟名和周期。计数器样例使用 `sys_clk`，周期为 20 ns。

```json
{
  "constraintFiles": ["gowin.sdc"],
  "timing": {
    "clocks": { "sys_clk": 20 },
    "minSetupSlackNs": 0,
    "minHoldSlackNs": 0
  }
}
```

`timing` 会开启布局布线和原生文本时序报告。检查器核对工具记录的 SDC、实际时钟周期和路径证据。列出的每个时钟都需要在 Gowin 报告的路径表中有 setup 和 hold 证据。裕量低于门槛或存在违反时序的端点会在 `timing` 阶段判失败。时钟配置不符或报告缺失会结束检查，并保留工具诊断。

Gowin 路径表列出全设计的有限数量的最差路径。配置中用数字填写每个时钟的周期，setup 和 hold 裕量使用全局门槛。

完整报告的 `initial.timing` 包含原生 `.tr` 路径、实际时钟周期、违反端点数和最差路径。真实裕量不足时，最差路径会进入后续 Codex 修复上下文。[高云时序报告说明](https://www.gowinsemi.com/upload/database_doc/1/document/5bfcfcab42d1c.pdf)

#### Gowin 逐端口时序裕量

在 `synthesis.timing.ioSlack` 指定 I/O 方向、字面端口或总线位、外部参考时钟和边沿。时钟须出现在 `synthesis.timing.clocks`。每项可设建立、保持或两种最小裕量，单位为 ns。

```json
"ioSlack": [
  {"direction": "output", "port": "tx[3]", "referenceClock": "board_clk", "referenceEdge": "rising", "minSetupSlackNs": 1, "minHoldSlackNs": 1},
  {"direction": "input", "port": "d[0]", "referenceClock": "board_clk", "referenceEdge": "rising", "minHoldSlackNs": 0.25}
]
```

检查器用同次布线网表中的 `IBUF` 和 `OBUF` 连接绑定实际引脚。输入按原生路径的发起时钟筛选，输出按捕获时钟筛选。每项取匹配的已报告路径中最小的裕量，并核对路径编号、到达时间、要求时间以及详细路径中的 `tIn` 或 `tOut`。`constraintDelayNs` 保留报告里的带符号增量，例如 `set_output_delay -min -0.500` 在本样例的保持要求路径贡献 `+0.500 ns`。

`initial.timing.ioSlack` 和 MCP 简报关联原生行号、网表及报告摘要。默认原生报告每种分析最多列出 25 条路径。指定边沿、器件原语或外部延迟缺少证据时结束验收，对应记录保存在 `missing`。已测量的裕量低于门槛返回 `io_slack_violation`。可用 Icarus 执行公开测试。启用 SDF 时，端口限值与既有全局时序通过后，继续复跑网表并执行独立验收。[配置](../scripts/rtl-check/examples/evaluation/gowin-io-pipe/rtlcheck.json) · [回归](../scripts/rtl-check/tests/gowin-io-slack.ps1)

四位编码练习用 20 ns 时钟。路由后的 `tx[3]` 在 9.514 ns 到达，距离 13 ns 的要求留出 3.486 ns。把编码移到寄存器后，公开功能断言仍通过，输出在 12.282 ns 到达，剩余 0.718 ns，低于该位的 1 ns 门槛。恢复寄存器前编码后，三档 SDF 各通过 8 项公开检查，再独立覆盖全部 16 个输入和中途复位。[编码位置故障练习](../scripts/rtl-check/examples/evaluation/gowin-io-slack.json)

Project F 的 VGA 样例在同一像素时钟沿寄存 RGB 与同步输出。配合入门课的输入和输出延时章节，可对照外部参考时钟、引脚裕量与寄存器位置。[VGA 输出源码](https://github.com/projf/projf-explore/blob/37de21e2fadfaae4628bcb201f03317ee218ea91/graphics/fpga-graphics/xc7/top_flag_ethiopia.sv#L73-L80) · [输入延时 2:40](https://www.youtube.com/watch?v=9upZBMWl8xk&t=160s) · [输出延时 3:53](https://www.youtube.com/watch?v=9upZBMWl8xk&t=233s)

#### Gowin 输出总线位间偏斜

在 `synthesis.timing.outputBusSkew` 声明总线成员。`clock` 和 `clockEdge` 指定发起时钟与边沿，`ports` 列出实际输出位。可与 `ioSlack` 配合使用，同时检查单路裕量和总线到达差。

```json
"outputBusSkew": [
  {"id": "encoded-bus", "clock": "board_clk", "clockEdge": "rising", "ports": ["tx[0]", "tx[1]", "tx[2]", "tx[3]"], "maxSkewNs": 5}
]
```

工具从同次布线的 pad 网表及原生报告读取每路输出。在匹配的建立路径中取最晚到达，在保持路径中取最早到达。先从每条路径的到达时间减去它的 `active clock edge time`，再用两条不同输出的到达时间计算最大差值。`setup_hold_envelope` 表示跨这两个原生模型计算的保守上界。报告保留两端的模型、发起时刻、`launchLine`、`arrivalLine` 和 `tOut` 位置。每种分析的原生路径表最多提供 25 条记录。缺少指定输出、发起沿或详细到达证据时，`missing` 保存原因。

编码练习在同一组引脚与约束下复用原功能和复位测试。只把最高位编码移到寄存器后，四路仍满足 0.5 ns 的逐端口建立和保持门槛，`tx[3]` 在慢模型的相对到达时间变为 12.131 ns，另一位在快模型的最早到达为 5.963 ns。位间上界达到 6.168 ns，超过 5 ns。恢复寄存器前的编码后，上界回到 3.551 ns，原断言与独立验收通过。[配置](../scripts/rtl-check/examples/evaluation/gowin-io-pipe/skew.json) · [单路迟到故障练习](../scripts/rtl-check/examples/evaluation/gowin-output-skew.json) · [回归](../scripts/rtl-check/tests/gowin-output-skew.ps1)

HDL-Util 的 HDMI 实现让三路 Gowin OSER10 共用像素时钟与串行时钟。源同步课程分别讲解同沿和负沿采样。用这些示例检查接口采用的发起沿和捕获沿，再在工程中选择同一发起沿的总线成员。[Gowin 串行输出源码](https://github.com/hdl-util/hdmi/blob/83b1c9543a91b776671a44e68e130f81cae437b7/src/serializer.sv#L113-L161) · [源同步 I/O 与边沿对齐](https://www.youtube.com/watch?v=yOdznBlOt6E&t=186s)

## 可选 Quartus 综合

以下配置以 Cyclone IV E 的测试器件为例。将设计顶层、器件系列和型号换成项目实际目标。

```json
{
  "synthesis": {
    "top": "counter",
    "family": "Cyclone IV E",
    "device": "EP4CE6E22C8",
    "failOnWarnings": [13410]
  }
}
```

工具从 `PATH` 或 `QUARTUS_ROOTDIR` 查找 `quartus_map`。也可在 `synthesis.executable` 指定绝对路径或相对于配置目录的路径。工具用 `sources`、`includeDirs` 和 `synthesis.defines` 在独立目录生成 QSF，并运行 Quartus Analysis & Synthesis。顶层的 `defines` 用于仿真。报告保留 QSF、原始日志、告警和可解析的综合逻辑单元数。`failOnWarnings` 中列出的告警也作为失败处理，例如本机 Quartus II 报告某个输出引脚恒为常量时使用的 `13410`。

Windows 的深层输出目录会为 Quartus 创建临时短路径。综合、布局布线和时序分析共享该路径，报告和数据库保存在请求的运行目录。

配置后，主测试通过的版本还须通过综合，才会进入独立验收和写回。综合错误及阻断告警会作为修复反馈。

本机验证使用 Quartus II 13.0.1 Web Edition。自动生成的 QSF 接收 Verilog 和 SystemVerilog 源文件，以及通过配置提供的头文件搜索路径。

### 用实际拟合结果验收 DSP 打包

在 `synthesis` 下设置 `dspBlocks` 会运行 Quartus Fitter。`DSP` 是物理块数。`MULT9_ELEMENT` 使用原生报告的 `Embedded Multiplier 9-bit elements`，`MULT9X9` 与 `MULT18X18` 使用 `Simple Multipliers` 的两种模式数量。每项均使用非负整数范围。Cyclone IV E 双路窄乘法的配置如下。

```json
"dspBlocks": {
  "DSP": {"min": 1, "max": 1},
  "MULT9_ELEMENT": {"min": 2, "max": 2},
  "MULT9X9": {"min": 2, "max": 2}
}
```

`fit.dspBlocks.counts` 保留各单位的用量、容量与原生报告行。`reportSha256` 和 `summarySha256` 对应同一工程版本的 `.fit.rpt` 和 `.fit.summary`。Cyclone IV 的 `placements` 附有操作模式、符号和 DSP 位置。一个 18 位乘法占两个 9 位单元，因此两路窄乘法的验收还检查 `MULT9X9`。Cyclone V 用 `Total DSP Blocks` 验收。Cyclone IV 在零单元用量时可省略明细，此时物理块与模式用量均为零，未报告的容量为空。超限使用 `dsp_block_limit`，已报告的容量无法满足最低需求时使用 `dsp_block_capacity`，证据不一致或缺少所选单位时使用 `unrecognized_dsp_blocks`。[配置](../scripts/rtl-check/examples/evaluation/quartus-q7-products/rtlcheck.json) · [原生回归](../scripts/rtl-check/tests/quartus-dsp.ps1)

练习在 Cyclone IV E `EP4CE6E22C8` 上将两路有符号 Q1.7 乘积保留为 16 位 Q2.14。有一侧采用移位加法时，布线仍占 1 个物理块，但只用 1 个 9 位单元。恢复乘法推断后使用 1 块、2 单元，逻辑单元从 151 降到 33。原断言在 26 ns 读取 `left=-85` 与 `right=-16256`。独立验收对两路同时遍历 65,536 组输入，再检查 256 次保持和两次复位。[故障清单](../scripts/rtl-check/examples/evaluation/quartus-dsp.json) · [独立测试台](../scripts/rtl-check/examples/evaluation/quartus-q7-products/q7_validation_tb.sv)

学习定点数时，可核对二进制小数点、符号位和乘积宽度，再用实际 Fitter 报告核对打包结果。Yosys 的 Intel ALM 映射示例展示了 9、18、27 位乘法的独立映射入口。[Yosys Intel DSP 映射](https://github.com/YosysHQ/yosys/blob/1a07b330f8220ce441cabce2b21633a12434229a/techlibs/intel_alm/common/dsp_map.v) · [FPGA 定点 DSP 课程](https://www.youtube.com/watch?v=YwtcNC0cJHw)

### 用实际拟合结果验收 RAM 块数

在 `synthesis` 中加入 `"ramBlocks": {"M9K": {"min": 1, "max": 1}}`，可以单独运行 Quartus Fitter，也可与现有板级和时序检查合用。每项可指定下限、上限或两者，同时设置多个类型时逐项验收。配置键使用资源类型的单数形式，例如目标报告中的 `M9Ks` 对应 `M9K`。Fitter Resource Usage Summary 统计整个设计的资源。大型工程要定位某个 RAM 实例时，可继续查同一报告的 Fitter RAM Summary。

查看 `initial.fit.ramBlocks.counts.M9K` 或修复后 `attempts[].check.fit.ramBlocks.counts.M9K`。`used`、`available`、`line` 和 `text` 分别记录实际用量、器件容量、报告行号和原始行。数量超出范围会得到 `ram_block_limit`。缺少所需类型或遇到重复、无效的资源行会得到 `unrecognized_ram_blocks`。当最小需求高于器件容量时，`ram_block_capacity` 会在调用修复模型前结束本次运行。

[双口字节 RAM 练习](../scripts/rtl-check/examples/evaluation/ram-blocks/rtlcheck.json) 在 Cyclone IV E EP4CE22F17C6 上实现 256×16 位存储器。两种能通过相同 RTL 断言的写法都使用 4,096 个逻辑存储位，Quartus 对打包的两个字节拟合出 1 个 M9K，对两个独立字节切片拟合出 2 个。按地址展开寄存器的版本使用 0 个 M9K。器件共有 66 个 M9K。这些结果限于此器件和这次拟合。课程演示了如何用综合、布局布线的利用率报告核对存储器推断。[DigiKey 课程 8:53](https://www.youtube.com/watch?v=CJVMFjonx_s&t=533s) [课程源码](https://github.com/ShawnHymel/introduction-to-fpga/blob/79d2954499873d3a401fb563a4603355212937e9/08-memory/example-01-memory/memory.v) [Yosys 的 Intel M9K 映射](https://github.com/YosysHQ/yosys/blob/f92249af9caf947dc21ec3915841a2d29ac489f7/techlibs/intel/common/brams_map_m9k.v)

同址全字写发生时，公开测试台在 56 ns 读到旧值 `0xA5AD`，66 ns 再读得到新值 `0x1234`。在 26 ns，先写的高字节为 `0xA5`，低字节尚未写入。波形表以 `?` 标出该字节未指定的预期值，同时显示仿真实测的 `X`。独立测试台覆盖全部 256 个地址和 4 种字节掩码，并检查异址读写和读禁止保持，共 4,352 次输出比较。候选引入 `altsyncram` 或综合条件分支时，可用该测试台的 `bank_matrix_tb.dut` 作为 `netlistSimulation.instance`，在重新导出的功能网表上逐次检查输出。[故障清单](../scripts/rtl-check/examples/evaluation/ram-blocks.json) [独立测试台](../scripts/rtl-check/examples/evaluation/ram-blocks/bank_matrix_tb.sv)

### 用 Quartus 拟合报告验收单个 RAM 实例

在 `synthesis.ramInstances` 为 RAM 指定实际布局布线后应出现的类型、端口和模式。键取 Fitter RAM Summary 的 `Name`，可以用完整名称，也可以用按 `|` 分隔且唯一匹配一行的前缀。名称匹配区分大小写。Quartus 可能随原语参数变化重新生成内部后缀，`altsyncram:storage` 可跨两次拟合定位同一个 RTL 实例。

```json
{
  "ramInstances": {
    "altsyncram:storage": {
      "type": "M9K",
      "mode": "Simple Dual Port",
      "clockMode": "Single Clock",
      "portADepth": 256,
      "portAWidth": 8,
      "portBDepth": 64,
      "portBWidth": 32,
      "mixedPortReadDuringWrite": "Old data"
    }
  }
}
```

每个实例至少配置一个字段。四个端口字段采用 `Implementation Port A/B Depth/Width` 的整数，字符串按原厂列显示值填写。只配置 `ramInstances` 即会运行 Fitter，也可同时配置 `ramBlocks` 验收整片资源数量。

CLI 报告的 `initial.fit.ramInstances` 保存匹配的原始行、列值、预期与实测差异和报告 SHA-256。MCP 响应在相同路径给出摘要。实测值与要求不同进入 `fit` 阶段的 `ram_instance_mismatch`，Codex 可根据记录修改允许编辑的 RTL。原生报告缺失、列缺失或实例匹配存在歧义时返回 `unrecognized_ram_instances`，先核对报告和选择范围。

异宽样例把原语从 `OLD_DATA` 改成 `DONT_CARE`。Quartus 仍拟合到 1 块 M9K，功能网表依然能通过 1,088 次比较。实例验收在拟合阶段读到 `Dual Clocks` 和 `Don't care` 并拦住该变体。

```powershell
pwsh -NoProfile -File "$toolkit/rtl-evaluate.ps1" -Mode check -Manifest "$toolkit/examples/evaluation/quartus-ram-instances.json" -OutDir ./ram-instance-evaluation
```

MiSTer 的 `altsyncram` 包装实例单独配置输出寄存器和混合端口碰撞模式。Quartus RAM IP 课程从 0:43 开始演示配置窗口，从 3:54 开始演示生成模块。[MiSTer RAM 源码](https://github.com/MiSTer-devel/Life_MiSTer/blob/00d2bec9fe1ef32a899b84362a13849804670592/memory.v#L78-L97) · [Quartus RAM IP 课程](https://www.youtube.com/watch?v=jd2yF4DPDt8&t=43s)

### 验收单时钟异宽 RAM

8 位写端口按字节寻址，32 位读端口按字寻址。写地址 `0x06` 属于读地址 `0x01` 的第 2 个字节，最低字节编号为 0。写优先时只替换被写入的字节。读使能为低时，输出保持前一拍读值，即使同一个字正在被写入。

在可写目录中将 `$toolkit` 设为工具目录的绝对路径。安装版位于 Skill 目录下的 `scripts/rtl-check`。

```powershell
pwsh -NoProfile -File "$toolkit/rtl-check.ps1" check -Config "$toolkit/examples/evaluation/mixed-width-ram/rtlcheck.json" -OutDir ./mixed-width-check
pwsh -NoProfile -File "$toolkit/rtl-evaluate.ps1" -Mode testbench -ReuseControls -Manifest "$toolkit/examples/evaluation/mixed-width-ram.json" -OutDir ./mixed-width-matrix
```

公开测试台在 66 ns 核对 `0x44332211 → 0x44A52211`，在 76 ns 核对读禁止时保持 `0x44A52211`。在报告中用 `waveformAcceptance.openCommand` 打开同一次回放的 VCD 与 GTKWave 布局。独立评分板遍历全部 256 个字节地址，完成 1,088 次输出比较。它还检查写字节 `0x80` 与读字 `0x00` 同时访问，验证仅比较低五位造成的误旁路。[公开用例](../scripts/rtl-check/examples/evaluation/mixed-width-ram/rtlcheck.json) · [故障清单](../scripts/rtl-check/examples/evaluation/mixed-width-ram.json)

安装 Quartus II 的 Cyclone IV E 支持和 ModelSim 后，运行以下原生回归。需要指定 Quartus 路径时加 `-QuartusMap <quartus_map.exe 路径>`。

```powershell
pwsh -NoProfile -File "$toolkit/tests/mixed-width-ram.ps1" -Quartus -EvidenceDir ./mixed-width-evidence
```

在 `Fitter RAM Summary` 核对实际实例使用 1 块 M9K，端口形状为 `256×8` 和 `64×32`，时钟模式为 `Single Clock`，`Mixed Width RDW Mode` 为 `Old data`。原语保持读出的旧字，外围旁路补上当前写入的字节。同一版工具将原语改为 `DONT_CARE` 后，功能网表仍通过了同一份测试台。回归保留两份拟合报告的行号和测试输入摘要，并用报告中的 `Don't care` 检出模式变化。[Cyclone IV Device Handbook](https://dcenet.fel.cvut.cz/edu/fpga/doc/cyiv-51003_Cyclone4_memoryM9Kblocks.pdf#page=17)

Yosys 的异宽读口回归用读地址高位加常量低位来访问同一字的不同字节。本练习沿用这一地址关系，并加入写优先和读保持的独立验证。DigiKey 的配套课程演示如何从 RTL 描述推断 BRAM，以及怎样核对综合资源结果。[Yosys 异宽读口回归](https://github.com/YosysHQ/yosys/blob/48a3dcc02a3836ab4a39289910c1aaa9390dc76e/tests/memories/wide_read_sync.v) · [DigiKey BRAM 课程](https://www.youtube.com/watch?v=CJVMFjonx_s)

### 验收哪一个实例使用了 RAM

主表和影子表都满足读写要求时，两种布局可能通过完全相同的断言。双表练习各存放 128 个 8 位字。在 Cyclone IV E 上，将唯一一块 M9K 从主表移到影子表后，全工程仍报告 1 个 M9K、1,024 个逻辑存储位。按实例核对时，两张表的块数从 `1/0` 变为 `0/1`。独立测试台对正常和调换布局的 RTL 都执行 1,024 次输出比较。[配置与实例名](../scripts/rtl-check/examples/evaluation/ram-owners/rtlcheck.json) [故障清单](../scripts/rtl-check/examples/evaluation/ram-owners.json) [独立测试台](../scripts/rtl-check/examples/evaluation/ram-owners/table_matrix_tb.sv)

在 Fitter Resource Utilization by Entity 表中找到目标行，复制其 `Full Hierarchy Name`。按下面的方式填写 `synthesis.ramBlocks`。外层的上下限作用于整个工程，`byEntity` 中的上下限作用于该行及其所有子实例。可只配置需要验收的范围。

```json
{
  "M9K": {
    "min": 1,
    "max": 1,
    "byEntity": {
      "|table_pair|table_bank:u_main": {"min": 1, "max": 1},
      "|table_pair|table_bank:u_main_shadow": {"max": 0}
    }
  }
}
```

`fit.ramBlocks.byEntity[完整路径]` 保存该行的行号、原文和各资源计数。`counts.M9K.used` 为包含子实例的块数。报告给出括号内的本层独占数时，另存为 `self`。检查按路径逐字匹配，区分大小写，方括号按字面解释。两层嵌套时分别验收各自范围，避免重复累计。实例已定位但块数超限会返回 `ram_entity_limit`。出现 `ram_entity_missing` 时，应核对重命名或扁平化之后的层次。面板残缺、列含义不明或使用量冲突会返回 `unrecognized_ram_entities`。

实际工程可按这种方式分别跟踪标记 RAM 和数据 RAM。Ibex 指令缓存为每一路分别实例化 `tag_bank` 和 `data_bank`。Quartus 的 UART 课程在 6 分 30 秒展示设计层次，在 14 分 50 秒说明 Fitter 如何放置和布线。上面的具体块数来自本地双表练习的 Fitter 报告。[Ibex 的两组 RAM 实例](https://github.com/lowRISC/ibex/blob/a99f3d294090e3b975d66d7a1c4c0e9b13c754e8/rtl/ibex_top.sv#L865-L910) [Quartus 课程中的设计层次](https://www.youtube.com/watch?v=d45ybRovH6s&t=390s) [课程中的 Fitter 阶段](https://www.youtube.com/watch?v=d45ybRovH6s&t=890s)

### 用高云布局布线结果验收块 RAM

在 `engine: "gowin"` 的综合配置中加入 `"ramBlocks": {"BSRAM": {"min": 1, "max": 1}}`。可单独设置上限或下限。配置会启动 GowinSynthesis 和布局布线，并要求原厂工具生成 `.posp` 放置文件。`gw_sh` 可从 PATH 查找，也可由 `synthesis.executable` 指定。高云的这个范围统计整个设计。

`fit.ramBlocks.counts.BSRAM` 保存已用块数、报告列出的器件容量以及原始行号。`fit.reportPath` 指向 PnR Resource Usage Summary，`fit.placementPath` 指向同一次运行的 Post-Place 文件。`fit.ramBlocks.placements` 保存实例名、物理位置和对应行号，`placementSha256` 可核对原文件。解析器核对两份文件的器件标识、工具版本、资源数量和位置唯一性。数量超限返回 `ram_block_limit`，证据缺失或冲突返回 `unrecognized_ram_blocks`。零用量时，GW1NR-9C 的报告会省略 BSRAM 行。完整资源表和带有原厂文件头的空放置清单同时成立时，报告记录 `used=0`、`source=post_place`，该次报告未给出的容量保留为空。

双时钟行缓冲包含 256 个 16 位字。总线端按字写入，像素端按字节读取。连续读高低字节或暂停读取时，选择字节的控制位必须与读出的字一起保持。对 GW1NR-LV9QN88PC6/I5 使用 Gowin EDA V1.9.11.03 Education，整张表使用 1/26 块 BSRAM，按地址高位拆成两张表使用 2/26 块。指定分布式存储后放置清单为空，资源表另列 64 个 RAM16 单元。三种布局均通过相同的 1,792 次独立输出比较。公开波形在 79 ns 显示 `pixel_en=0`，地址已切换，输出仍为先前选中的高字节 `0x85`。练习在并发读写时访问不同字地址。[行缓冲配置](../scripts/rtl-check/examples/evaluation/gowin-line-store/rtlcheck.json) [独立测试台](../scripts/rtl-check/examples/evaluation/gowin-line-store/line_matrix_tb.sv) [三种故障](../scripts/rtl-check/examples/evaluation/gowin-line-store.json)

Gowin Software User Guide SUG100 说明 `-gen_posp` 会导出 BSRAM 放置位置，GowinSynthesis User Guide SUG550 的 `syn_ramstyle` 一节区分块 RAM、分布式 RAM 和寄存器。两份手册随开发软件安装。Grug Huhler 的 Tang Nano 9K 课程演示了推断与直接实例化两种写法，其 16 KiB 单口存储器用 8 个原语分别承载 8 位数据。[课程中的 RAM 组织](https://www.youtube.com/watch?v=8z6oe_gdFb4&t=34s) [课程原始 RTL](https://github.com/grughuhler/i2c_bsram/blob/eb78efe6d2ed349a1b18b92365bdbe01e8361cad/src/bsram.v) [8 个 SP 实例](https://github.com/grughuhler/i2c_bsram/blob/eb78efe6d2ed349a1b18b92365bdbe01e8361cad/src/gowin_sp/gowin_sp.v)

## 可选 Quartus 综合后网表仿真

在 `synthesis` 中配置 `netlistSimulation`，即可在通过 RTL 仿真及已配置的硬件检查后，用 `quartus_eda` 生成 Verilog 功能网表。此步骤会复用一套公开自检测试台。默认使用主测试，可用 `regression` 指定公开回归的 ID。

```json
"netlistSimulation": {
  "instance": "counter_tb.dut",
  "libraries": ["altera_primitives.v", "cycloneive_atoms.v"]
}
```

从 `quartus_map` 所在的安装中取得 `quartus_eda` 和 `eda/sim_lib` 内列出的器件模型。上面列的是本例 Cyclone IV E 所需的模型。生成命令中的 `--tool=modelsim` 指定网表导出目标，实际仿真器见 `initial.netlist.check.engine`。仿真复用所选测试的原测试台、参数及运行参数。设计的编译输入改为实际生成的 `.vo` 网表。测试台需要按网表顶层的端口连接，网表内部的参数值已经在综合时确定。

`instance` 给出测试台内的 DUT 层级名。工具从 Icarus 的展开结果或 ModelSim 的原生实例信息，核对该位置的模块和定义文件。展开的 DUT 必须来自本次的网表，原断言也必须通过。配置、模型、编译或实例绑定问题以工具错误结束。网表仿真失败时保留原断言，Codex 可结合综合宏定位 RTL。

在 `summary.json` 的 `initial.netlist` 查看 `binding`、RTL、网表和测试输入摘要以及模型文件哈希。用 `initial.netlist.netlistPath` 打开保留的网表，原生导出退出码见 `initial.netlist.process.exitCode`，触发的原断言见 `initial.netlist.check.firstError`。Icarus 未报告单位时，结合 `simulation.vvp` 的仿真精度读取原始时间刻度。本功能验证功能行为，物理时序由布局布线后的时序检查验收。

### Quartus 布线后 SDF 回放

将 `synthesis.netlistSimulation.timingAnnotation` 设为 `"sdf"`，指定 DUT 层级和使用 ModelSim 的公开用例。工具运行布局布线，以 `quartus_eda --functional=off` 导出 `.sft` 及其列出的 `.vo`、`.sdo`。检查器按原生清单读取配对，核对 SDF 文件头中的设计、器件、时间单位和完整工艺角。保留原始网表与哈希，只从仿真副本移除对应的内嵌回注指令，再由 ModelSim 用 `-sdfmax` 对实际 DUT 回注一次。

省略 `sdfCorners` 时按原生清单顺序执行所有角。指定时使用精确名称，例如 `["Fast -M 1.2V 0 Model", "Slow -6 1.2V 0 Model"]`。请求的角缺失时，从 `netlist.cornerManifest.corners` 核对本次实际导出结果。查看每个 `cornerRuns` 项的 `sdf.actualSelection`、`sdf.temperatureC`、输入摘要、`check.firstError` 和 `waveform.openCommand`。此流程已在 Quartus II 13.0.1 SP1 的 Cyclone IV E `EP4CE22F17C6` 上验证。该器件本次另有 `Slow -6 1.2V 85 Model`，与 0°C 慢角各自绑定原生文件。

字节写 RAM 练习保留 `bank_tb.sv` 的 26 ns 断言和 Icarus 波形验收，另选 `native-timing` 回放原 40 ns 时序测试。物理 M9K 在同时读写同址时应返回旧数据。把综合分支的 `OLD_DATA` 改为 `DONT_CARE` 后，原时序断言在 154.550 ns 采到 `xxxx`，预期 `0000`。恢复 `OLD_DATA` 后，原用例通过全部三个角，仍占用一个 M9K，独立测试通过 256 个地址和四种字节掩码的 4,352 次检查。[字节写配置](../scripts/rtl-check/examples/evaluation/ram-blocks/quartus-timing.json) · [故障练习](../scripts/rtl-check/examples/evaluation/quartus-bank-timing.json) · [回归](../scripts/rtl-check/tests/quartus-sdf.ps1)

VTR 演示了对同次布线输出的网表和 SDF 绑定同一个 DUT 实例。Quartus Prime Lite 课程演示了 Quartus 与 ModelSim 的门级仿真流程。三角配对和采样时刻以本例的 Quartus II 与 ModelSim 记录为准。[VTR 仓库](https://github.com/verilog-to-routing/vtr-verilog-to-routing) · [VTR 布线后仿真教程](https://docs.verilogtorouting.org/en/latest/tutorials/timing_simulation/) · [Quartus 与 ModelSim 门级仿真课程](https://www.youtube.com/watch?v=YSQnVqXt3do)

#### 按实例验收 Quartus HOLD 回注

在 `synthesis.netlistSimulation.sdfCoverage.requiredHold` 列出必须回注的独立 `HOLD` 记录。`instance` 使用原 SDF 的 `INSTANCE` 字面值，保留 Verilog 转义。JSON 中每个反斜杠写成 `\\`。`data` 使用原记录的数据引脚或数据边沿，`clock` 指定时钟引脚和边沿。

```json
"requiredHold": [
  {
    "cellType": "cycloneive_ram_register",
    "instance": "storage\\|auto_generated\\|ram_block1a0.we_a_register",
    "data": "d",
    "clock": "posedge clk"
  }
]
```

从 `sdf.coverage.requiredHold` 查看仿真层级、原 SDF 行号、所用延迟档的值、时间单位和匹配的缺口行。`sdf.coverage.path` 指向详细审计，其中保留 SDF 实例名、原生 `HOLD` 三元组，以及 ModelSim 报告的 `&&& reset` 条件和数据位号。规则要求原生记录唯一，并核对 ModelSim 对该实例报告的缺口。缺少记录或出现匹配的缺口时，验收以 `netlist_sdf_coverage_failed` 结束。

字节写 RAM 样例的写使能保持值分别为 187 ps、169 ps 和 104 ps，对应 85°C 慢角、0°C 慢角和 0°C 快角。复制 85°C 原 SDF，分别移除写使能和读使能的 `HOLD`，两次独立回放均通过同一公开测试台，未回注检查也同为 127 项。规则只拦截写使能的缺口。另一个练习将综合分支的 `storage` 改名，让原测试台和一个 M9K 的资源要求仍通过，并验证指定实例缺失会挡住独立验收。修复在 RTL 中恢复原实例名。[配置](../scripts/rtl-check/examples/evaluation/ram-blocks/quartus-timing.json) · [实例故障练习](../scripts/rtl-check/examples/evaluation/quartus-m9k-hold.json) · [回归](../scripts/rtl-check/tests/quartus-sdf.ps1)

核对格式时可用 F4PGA 解析器中的 `HOLD` 与 `SETUPHOLD` 规则确认记录结构，SDF 回注课程介绍了网表和延迟文件的兼容性。保持值与缺口来自本例的 Quartus II SDF 和 ModelSim 原生报告。[F4PGA SDF 语法](https://github.com/antmicro/f4pga-sdf-timing/blob/master/sdf_timing/sdfyacc.py) · [SDF 回注课程](https://www.youtube.com/watch?v=xpRcuJWdpFI)

#### 用同次波形核对本地保持间隔

Quartus 的 `requiredHold` 与公开时序用例的 `waveform` 同时启用时，工具将指定原语的时钟和数据端加入同一份 VCD。GTKWave 保存文件预选公开信号和已采到的原语引脚。如果拟合后找不到某个引脚，`waveform.nativeSignals.missing` 留下该路径，已有公开波形与原失败原因一起保留。

发生 `HOLD` 违规时，`waveform.holdEdges` 引用原生日志的文件和行号，给出本地时钟和数据的事件名称、时间、VCD 刻度及前后值。`matched` 表示两处转换均在日志指定的刻度找到。合并总线时保留原位序和 `X/Z`。原生日志和 VCD 没有对齐时用 `unavailable` 保留未能确认的边沿。`netlist.waveform` 用于时序诊断，独立验收通过后的最终对照表仍由 `waveformAcceptance` 输出。

相位练习在 40 ns 周期驱动 5 ns 宽的写掩码脉冲，并用原测试台端口读回另一处已初始化的字。`+PHASE_PS` 是脉冲起点相对外部上升沿的时刻。默认 `-5191` 在三个工作角通过。将练习副本的参数改成 `-5192`，85°C 慢角的原生 `HOLD` 在本地时钟上升的 **142.544 ns** 与 `d[0]` 下降的 **142.730 ns** 之间量得 **186 ps**，低于 **187 ps**。外部写掩码在 139.808 ns 撤销，外部时钟在 140 ns 上升。该时间关系可在同一 VCD 检查四条信号。用 `-4230` 复跑还可看到字节使能寄存器的 `0001 → 0000` 和 6 ps 间隔。保留原 SDC 与独立验收，按实际驱动相位定位故障。[相位练习配置](../scripts/rtl-check/examples/evaluation/ram-blocks/quartus-hold-phase.json) · [回归](../scripts/rtl-check/tests/quartus-hold-waveform.ps1)

GTKWave 项目指南说明了如何用 `.gtkw` 恢复信号列表。入门课程演示了从 Verilog 仿真到 VCD 查看。练习使用 ModelSim 的原生时序日志给出采样位置。[GTKWave 仓库](https://github.com/gtkwave/gtkwave) · [保存视图说明](https://gtkwave.github.io/gtkwave/quickstart/launching.html#displaying-waveforms) · [Verilog 与 GTKWave 入门课程](https://www.youtube.com/watch?v=vN1wzM0NO4c)

## 可选 Gowin 布局布线后功能网表仿真

高云工程在 `synthesis` 下加入 `"netlistSimulation": {"regression":"edge-order","instance":"edges_tb.dut"}` 即可启用。省略 `regression` 时回放主测试。`gw_sh` 在同次布局布线中使用 `set_option -gen_verilog_sim_netlist 1` 导出 `impl/pnr/rtlcheck.vo`。检查器按器件系列从当前安装的 `IDE/simlib` 选取 `prim_sim.v`。双沿输出用例已在 GW1NR-9C、GW2AR-18C 和 GW5A-25A 上分别用 gw1n、gw2a 和 gw5a 模型通过网表回放。已配置的资源或时序检查先通过，才执行本次回放。[配置示例](../scripts/rtl-check/examples/evaluation/gowin-ddr/rtlcheck.json)

在当前版本的检查结果中展开 `netlist`。`exportedPath` 指向厂商原始输出，`netlistPath` 指向仿真用副本，两者可用 `netlistSha256` 核验。`binding` 给出仿真器实际展开的 DUT 实例及定义文件。`synthesisInputs`、`testInputs`、对应的 SHA-256 和 `libraries` 记录构建及回放输入。`simulationParameters` 保留宏、顶层参数、运行参数和通过标记。设计错误会保留原公开断言的位置和实测值。未导出网表、器件库缺失或实例绑定失败时，检查结果为工具错误。`timingAnnotation: "none"` 表示此次采样使用功能模型，板级 DDR 接口的建立、保持和时钟偏斜需另取时序证据。

双通道输出练习在同一上升沿锁存一对数据，两周期后依次在上升沿、下降沿输出。无效帧两个半周期均输出零。测试台在两次采样之间改变输入。将 ODDR 的 D0/D1 互换时，26 ns 的上升沿采样预期 `01`，实测 `10`。仅让 D1 绕过有效位时，51 ns 的下降沿采样预期 `00`，实测 `11`。两种错误在行为级分支中均能通过原测试。公开用例用种子 41 采样 34 次，独立测试覆盖 1,024 种相邻帧与有效位组合，共 4,096 次边沿采样。[原断言](../scripts/rtl-check/examples/evaluation/gowin-ddr/edges_tb.sv) [独立测试台](../scripts/rtl-check/examples/evaluation/gowin-ddr/matrix_tb.sv) [接线故障](../scripts/rtl-check/examples/evaluation/gowin-ddr.json)

Lattice 的 DDR 课程在 2:05 讲解双沿传输，在 5:09 讨论数据相对选通信号的时序。Alex Forencich 的通用 ODDR 在上升沿获取两份输入，然后在两个边沿依次发送。与本练习的高云网表对照时，将参考输出按实测的两个周期延迟对齐，逐半周期核对位序、空闲值和输入保持。[Lattice 课程](https://www.youtube.com/watch?v=Z1X0WhQ5QS0&t=125s) [参考 ODDR 源码](https://github.com/alexforencich/verilog-ethernet/blob/77320a9471d19c7dd383914bc049e02d9f4f1ffb/rtl/oddr.v)

## 可选 Pango 布局布线后功能网表仿真

在 `synthesis` 下加入 `"netlistSimulation": {"instance":"counter_tb.dut"}`，并为所选公开用例配置 `simulator.engine` 为 `modelsim`。省略 `regression` 时回放主测试。PDS 在同一次 `pnr` 后执行 `gen_netlist -func_sim_only`，导出 `generate_netlist/<top>_sim.v`。检查器按网表及原语依赖，从 PDS 安装目录的 `arch/vendor/pango/verilog/bsim` 选择模型。`libraries` 可补充该目录中的原语文件名。需要时在 `PATH` 中加入 `pds_shell` 和 `vsim`，或在对应配置中设置安装路径。[PGL50H 配置](../scripts/rtl-check/examples/evaluation/counter/pango-netlist.json)

ModelSim 分别导出 RTL 与厂商网表的端口清单。清单的名称和方向必须一致。PDS 改变端口顺序时，检查器只调整仿真副本中可核验的非 ANSI 端口表，再用原测试台复跑。`netlist.exportedPath` 和 `exportedSha256` 记录 PDS 原件，`netlistPath` 和 `netlistSha256` 记录实际仿真的文件。`netlist.interface` 保留两份清单、哈希和端口顺序，`binding` 记录展开的 DUT 与编译源文件。测试台应匹配 PDS 综合时确定的 DUT 参数。物理延迟和板级时序从单独的布线后时序检查取证。

计数器练习使用 PDS 2022.2-SP6.4、PGL50H 和 ModelSim 10.7。原用例按位置连接 `clk, rst_n, en, count`，PDS 导出 `count, clk, en, rst_n`。练习故障用仿真专用赋值覆盖加二，RTL 仍每拍加一。实际网表在 36 ns 的原断言报告预期 `1`、实测 `2`。恢复每拍加一后，原断言与独立验收通过，RTL 波形的 `stimulus.md` 在 36 ns 核对增量，在 2596 ns 核对从 `255` 回绕到 `0`。[可复现故障](../scripts/rtl-check/examples/evaluation/pango-netlist.json) [真实工具回归](../scripts/rtl-check/tests/pango-netlist.ps1)

MES50HP 工程模板列出了同一代 PDS 和 ModelSim 的搭配。ModelSim 课程在 5:34 和 8:39 分别演示 Xilinx 的功能与时序仿真，可对照本练习的 PDS 功能回放和独立时序检查。[MES50HP 项目](https://github.com/WUSONGYUAN2110/MES50HP_PGL50H_AI_Template) [功能仿真 5:34](https://www.youtube.com/watch?v=EGDHXynlXMk&t=334s) [时序仿真 8:39](https://www.youtube.com/watch?v=EGDHXynlXMk&t=519s)

### 核对综合与测试台使用的 DUT 参数

用 `synthesis.parameters` 指定 PDS 硬件顶层的整数覆盖值。例如，MES50HP 的公开测试在 `blink_tb.dut` 实例化 3 位计数器，可在同一次硬件构建中使用 `"parameters": {"COUNTER_BITS": 3}`。设为空对象 `{}` 可以核对综合和公开用例的默认参数。仿真顶层参数仍由项目或用例的 `parameters` 控制，两层参数可通过测试台的 `#(...)` 连接。PDS 综合支持 `synthesis.parameters`，可与布局布线、时序检查或功能网表回放合用。[MES50HP 三位构建配置](../scripts/rtl-check/examples/evaluation/mes50hp/pango-parameters.json)

检查器从 `compile` 的原生展开信息读取每个硬件参数的有效位宽和位值，用 `synthesis.elaboration.values` 的 `literal` 与 `line` 对照 PDS 日志。PDS 对四位参数收到 `21` 时可能正常退出，原生日志却给出 `4'b0101`。这类结果以 `synthesis_parameter_mismatch` 结束。启用功能网表回放时，ModelSim 先用所选公开用例的原编译和运行参数展开 RTL，再核对原 DUT 参数与 PDS 同一次构建的值。网表副本补齐导出时已经固定的参数声明，并在原断言执行前核对实例的位值和参数形状。`netlist.parameterBinding.values` 并列记录 `synthesized`、`rtl` 和 `replay`。参数不一致时报 `netlist_parameter_mismatch`，可据此调整硬件配置或选择匹配的公开用例。

MES50HP 练习保留原 3 位公开测试和 2 位独立测试。故障版只在仿真中第二次赋值恢复 LED 极性。PDS 网表在 51 ns 的原测试台断言报出预期 `0`、实测 `1`。另一练习复跑 32 个输入，核对 `WIDTH=5`、四位有符号 `BIAS=-3`，以及由宽度参数确定的升序范围 `[0:4]`。与原测试台不一致的综合偏置在复跑前被识别。当前回放验收覆盖原生工具可报告定长位值和整数类型的参数。[LED 极性练习](../scripts/rtl-check/examples/evaluation/pango-parameters.json) [有符号偏置练习](../scripts/rtl-check/examples/evaluation/pango-offset/rtlcheck.json) [参数回归](../scripts/rtl-check/tests/pango-parameters.ps1)

sv-tests 的参数用例用一个参数计算另一个参数。本工具据此在原生实例上核对依赖参数的结果。DigiKey 课程在 10:42 展示同一个分频模块的多个实例及实例参数设定，可用来对照设计默认值与实例实际值。[sv-tests 参数依赖源码](https://github.com/chipsalliance/sv-tests/blob/master/tests/chapter-6/6.20.2--parameter_dep.sv) [DigiKey 课程 10:42](https://www.youtube.com/watch?v=0BKyiY8R5NU&t=642s)

### 带 SDF 回注的 Pango 时序仿真

在 `synthesis.netlistSimulation` 下设 `"timingAnnotation": "sdf"`，继续用 `instance` 选择公开测试台内的 DUT。PDS 在本次布局布线后执行 `gen_netlist -sdf_annotate TRUE`，生成 Verilog 网表和 `*_sta.sdf`。工具保留两份原件，使用 `-sdfmax` 将生成的 SDF 回注到选定实例。ModelSim 日志需证实实际读取的文件、作用实例和回注完成状态。`exportedSdfPath`、`sdf.sha256` 和 `sdf.log` 提供对应证据。[MES50HP SDF 配置](../scripts/rtl-check/examples/evaluation/mes50hp/pango-sdf.json)

`sdf.status = applied` 说明 ModelSim 已确认本次回注。`sdf.corner` 取自 PDS 文件头。`sdf.coverageReport` 和 `sdf.diagnostics` 保留未回注的原语路径、时序检查和模型警告。原生回注错误返回 `netlist_sdf_annotation_error`，回注通过后由原测试台判定结果。公开用例配置 `waveform.signals` 时，`netlist.waveform` 提供同一次时序仿真的 VCD、GTKWave 视图和失败时刻信号值。

三位 MES50HP 计数器使用 20 ns 时钟。边沿后采样 1 ns 时，第六拍在 151 ns 报告 LED 应为 `1`、实测 `0`。15 ns 采样的独立回放在第六拍记录时钟沿 `150 ns`、LED 变为 `1` 的时刻 `162.609 ns`，并在 `165 ns` 通过采样。实际延迟来自本次布线。另一个练习让综合后的计数器递减，15 ns 采样仍能在第三拍抓到实测 `1`、预期 `0`。[递减故障练习](../scripts/rtl-check/examples/evaluation/pango-sdf.json) [实际回注及波形回归](../scripts/rtl-check/tests/pango-sdf.ps1)

OpenSTA 的回注报告代码分别统计已回注与未回注的时序弧。TechSimplified TV 的课程在 12:51 演示 SDF 的 `SETUPHOLD` 怎样匹配 Verilog 中不同边沿的检查，在 15:42 讨论多份 SDF 的处理。对照本例时分别核对延迟记录、时序检查和指定实例。[OpenSTA 回注报告源码](https://github.com/The-OpenROAD-Project/OpenSTA/blob/master/sdf/ReportAnnotation.cc) [SDF 时序检查示例 12:51](https://www.youtube.com/watch?v=xpRcuJWdpFI&t=771s)

#### 同一次布线的快慢角回放

在 Pango 的 `synthesis.netlistSimulation` 中设 `"timingAnnotation": "sdf"` 和 `"sdfCorners": ["slow", "fast"]`，也可只指定其中一角。省略 `sdfCorners` 时使用 PDS 默认导出角。指定多角时，PDS 对同一次布线逐角执行 `gen_netlist -sdf_annotate TRUE -process_corner <角>`，每角的原生网表、SDF 和仿真目录独立保存。

从 `initial.netlist.cornerRuns[]` 核对每角的 `requestedCorner`、`sdf.corner`、摘要、日志与 GTKWave 产物。工作角与文件头不符时返回 `netlist_sdf_corner_mismatch`。所有指定角的原公开测试通过后执行独立验收。任一角失败时，运行报告与修复反馈引用该角的断言及波形。

Windows 下运行目录包含中文等非 ASCII 字符时，PDS 通过临时 ASCII 路径运行。报告和波形使用原目录，检查结束后移除临时路径。

MES50HP 双沿练习采用 PGL50H 的 `GTP_ODDR_E2`。PDS 以板载 20 ns 周期做静态检查，公开测试台用 30 ns 周期逐半拍观察布线后输出。配置沿后 12 ns 采样时，快、慢角分别通过 16 次上升沿和 16 次下降沿断言，也通过独立复位测试。沿后 8 ns 采样时，快角通过，慢角在 143 ns 的原上升沿断言读到 `00`，预期 `01`。两个波形分别在 141.056 ns 和 144.272 ns 变为 `01`。ModelSim 的覆盖报告在每角列出 31 条未回注路径与 40 项未回注时序检查。[双沿配置](../scripts/rtl-check/examples/evaluation/pango-ddr/rtlcheck.json) [数据端口交换练习](../scripts/rtl-check/examples/evaluation/pango-ddr.json) [回归](../scripts/rtl-check/tests/pango-ddr.ps1)

公开 DSMC 工程将两半拍的数据接到不同的 ODDR 数据端。Phil’s Lab 的课程在 15:37 展示怎样把 DDR 引脚分配和存储器信号对应起来。练习同时核对器件支持的原语、引脚分配和每半拍的数据顺序。[盘古 DSMC 的双沿输出](https://github.com/komddeda/adc_dsmc_fpga_new/blob/917815a11dc0a8125498270bd0cd76cabc954039/src/dram_dsmc_localbus.v#L318-L340) [DDR 引脚课程 15:37](https://www.youtube.com/watch?v=CMQ-unfgnk0&t=937s)

#### 盘古 DDR 输入建立与保持时间

在 Pango 的 `synthesis.timing.inputSetupHold` 中为输入脚指定参考时钟和一项或两项有限上限。允许带符号的纳秒值。PDS 从同次布线导出 `Input Ports Setup/Hold` 表，工具对每个启用的量核对快、慢角。`initial.timing.inputSetupHold.checks` 保留原生行号、约束值和各量实际对应的参考边沿。缺少所选端口、时钟、工艺角或测量项时返回 `input_setup_hold_unmeasured`。已有时钟与内部路径检查继续执行。

```json
"inputSetupHold": [
  {"clock": "board_clk", "port": "data_in", "maxSetupNs": -1.25, "maxHoldNs": 3.94}
]
```

接收练习用 `GTP_IDDR_E2` 将上升沿和随后的下降沿数据分别放入位 0 和位 1，并经一级输出寄存器送入逻辑。布线后的建立要求带负号，最紧建立与保持时间分别落在不同边沿。取消输入数据延时时，慢角下降沿需要 4.012 ns 保持时间，超过 3.94 ns 的上限。设置 8 档后慢角保持要求降到 3.872 ns，快角建立要求为 −1.397 ns。两角各通过六对样本与独立复位验收。板级约束使用 20 ns 周期，测试台使用 40 ns 周期并在指定输出沿后 16 ns 检查。 [练习配置](../scripts/rtl-check/examples/evaluation/pango-ddr-capture/rtlcheck.json) [零档故障练习](../scripts/rtl-check/examples/evaluation/pango-ddr-capture.json) [回归](../scripts/rtl-check/tests/pango-input-timing.ps1)

逐沿核对数据对时可参考 verilog-ethernet 给输入双沿样本分别保留两个输出的方式。HDL for Beginners 的时序课程在 2:40 演示接收端输入延时预算。根据源端和 PCB 建立外部到达条件，再用原生报告核对 FPGA 引脚要求，并在带 SDF 的同一用例里检验数据配对。 [双沿接收源码](https://github.com/alexforencich/verilog-ethernet/blob/6b18e56cb1644b4c98da9e215d85f1b0a05d5092/rtl/ssio_ddr_in.v#L137-L147) [输入延时课程 2:40](https://www.youtube.com/watch?v=9upZBMWl8xk&t=160s)

#### 盘古 SDF 回注覆盖验收

每角的 `sdf.coverage.path` 指向同一次 ModelSim 回放生成的覆盖审计。审计记录选定 DUT 的未回注路径、时序检查、部分回注条目及其 ModelSim 掩码、模型实例和原报告行号，并绑定原报告与 SDF 的 SHA-256。`sdf.status=applied` 表示模型已对指定实例执行回注。覆盖状态分别报告在 `sdf.coverage.status`。

需要将覆盖加入验收门槛时，在 `synthesis.netlistSimulation` 中启用 `sdfCoverage`。每个上限和每条边沿需求分别对所有选定的角生效。

```json
"sdfCoverage": {
  "maxUnannotated": {"paths": 9, "checks": 46, "transitions": 0},
  "requiredSetupHold": [
    {"cellType": "V_ISERDES", "data": "posedge DI", "clock": "posedge RCLK"}
  ]
}
```

`requiredSetupHold` 对每个该类型的 SDF 单元核对指定数据与时钟边沿的原生 `SETUPHOLD` 记录，要求建立和保持值齐全，并核对该 DUT 范围内同一条件的 ModelSim 缺口。确认保持检查时按原生报告的时钟、数据顺序读行。`maxUnannotated` 可单独限制路径、检查和部分回注过渡边沿。原断言通过后，覆盖超限返回 `netlist_sdf_coverage_failed`，报告无法验证时返回 `netlist_sdf_coverage_unavailable`。原断言失败时仍保留原时刻与两角波形。

接收样例在快慢角都有指定的 `RCLK` 记录。改为要求 `posedge DI` 对 `posedge ICLK` 时，同一份 RTL 与原测试台继续通过六对样本，但两角都缺少相应 SDF 记录，且 ModelSim 分别指出这对建立和保持检查未回注。两角波形可查看，独立验收在覆盖门槛未通过时停止。用另一个练习交换两条接收数据线，可以验证覆盖通过后原断言仍能抓住位序错误。[覆盖配置](../scripts/rtl-check/examples/evaluation/pango-ddr-capture/coverage.json) [接收位序练习](../scripts/rtl-check/examples/evaluation/pango-sdf-coverage.json) [回归](../scripts/rtl-check/tests/pango-sdf-coverage.ps1)

Icarus 的 SDF 实现按实例、端口与边沿匹配时序检查对象。门级仿真课程在 14:39 演示启用 `specify` 并加载 SDF。用这两处核对原生 `SETUPHOLD` 记录和模拟器实际对应的检查。 [Icarus 匹配源码](https://github.com/steveicarus/iverilog/blob/6c8bca7d87b7675076bd2a83fb3dc92da61fc956/vpi/sys_sdf.c#L856-L951) [门级回注课程 14:39](https://www.youtube.com/watch?v=Iz1pTSgo8HY&t=879s)

#### 盘古 SDF 运行时时序诊断

ModelSim 带 `+ntc_warn` 运行原用例，在 `sdf.runtime.path` 保存每角诊断。原生时序检查记录包含模型、层级、日志行号和被测边沿。能从原生参数得到两个边沿时间和单个限值时，同时提供统一为 fs 的间隔和限值。负限值归零使用 `vsim-3004` 报出的原语位置。`vsim-8756` 等模型警告继续保留在 `sdf.diagnostics`。

可在 `synthesis.netlistSimulation` 加入任意一项限值。上限对选定 DUT 内的原生日志事件计数，各工艺角独立执行。省略配置时保留诊断。已有仿真错误继续按原断言和仿真器状态处理。

```json
"sdfRuntime": {"maxViolations": 0, "maxZeroedLimits": 2}
```

对于原生输出中的建立、保持或脉宽违规，从 `firstViolation` 和同次回放的 GTKWave 查看测量。原用例的首个仿真错误来自时序检查时，启用本策略后返回 `netlist_sdf_timing_violation`。原用例通过但报告条目超过上限时返回 `netlist_sdf_runtime_failed`。配置过的限值缺少可靠的实例或时间证据时停止验收。只有全局归零总数时，DUT 的归零计数为空。

输入相位练习在复位期间的 63.280 ns 驱动输入。8 档在两角通过板级静态检查，原功能断言也通过。慢角的 `DI` 到达 `V_ISERDES` 的时刻为 65.095 ns，`RCLK` 在 65.353 ns 到达，只留下 258 ps 建立时间，低于回注的 296 ps 限值。校准为 5 档后，快慢角通过运行时检查及独立复位测试。此练习用 20 ns 板级静态约束和 40 ns 仿真周期，每角允许两项原语负限值归零。[配置](../scripts/rtl-check/examples/evaluation/pango-ddr-capture/runtime.json) [延时档位故障](../scripts/rtl-check/examples/evaluation/pango-sdf-runtime.json) [回归](../scripts/rtl-check/tests/pango-sdf-runtime.ps1)

Icarus 的 `$width` 实现用原语实际观察到的连续相反边沿计算脉宽。时钟门控课程在 8:09 解释时钟路径怎样改变单元看到的脉宽。做脉宽故障练习时先核对内部边沿是否经过布线模型到达原语，再看原生检查和断言。[脉宽检查源码](https://github.com/steveicarus/iverilog/blob/6c8bca7d87b7675076bd2a83fb3dc92da61fc956/vvp/tchk.cc#L68-L130) [课程 8:09](https://www.youtube.com/watch?v=eOIJaLQEaYQ&t=489s)

### 高云布线后 SDF 三档回放

将 `synthesis.netlistSimulation.timingAnnotation` 设为 `sdf`，公开用例选用 ModelSim。`gw_sh` 从同一次布线导出 `rtlcheck.vo` 与 `rtlcheck.sdf`。工具核对 SDF 的器件、设计和时间单位，并用本机器件族的 `prim_tsim.v` 复跑原公开测试台，沿用原参数和种子。

`sdfSelections` 接受 `minimum`、`typical`、`maximum` 的任意非空子集。ModelSim 用 `-sdfmin`、`-sdftyp`、`-sdfmax` 读取同一份 SDF 的相应数值。省略此项时只跑最大延迟。从 `initial.netlist.selectionRuns` 核对各次的 `requestedSelection`、原生日志确认的 `sdf.actualSelection`、文件摘要和波形。GTKWave 视图沿用 VCD 声明的范围名称，ModelSim 按位导出的 `tx[1]` 和 `tx[0]` 分别预选。所有指定回放通过后才运行独立验收。

Tang Nano 9K 双沿输出样例用 40 ns 仿真周期和种子 41。第 2 帧在 100 ns 的上升沿发出，三档波形分别在 105.717 ns、108.041 ns 和 110.363 ns 变为 `01`。沿后 16 ns 采样时，每档通过 34 次半拍断言。保持输入驱动时刻并改为沿后 10 ns 采样，最小和典型延迟通过，最大延迟在 110 ns 读到 `00`。门控练习则保持 16 ns 采样，让物理原语的 `D0` 绕过有效位，原断言在 196 ns 的无效帧读到 `10`，预期 `00`。[高云时序配置](../scripts/rtl-check/examples/evaluation/gowin-ddr/sdf.json) [双沿门控练习](../scripts/rtl-check/examples/evaluation/gowin-ddr-sdf.json)

样例的 `sdfCoverage` 要求两路 ODDR 的 `D0` 上升沿和 `D1` 下降沿对 `CLK` 上升沿的建立与保持值。审计核对所选档的数值以及 ModelSim 的回注缺口。此次布线每档还报告 60 条未回注路径和 14 项未回注检查，所选 D0、D1 检查通过。`sdfRuntime` 分别核对每档的原生违规和归零次数，两项均为零。[回归](../scripts/rtl-check/tests/gowin-sdf.ps1)

Sipeed 的 HDMI 样例用不同输入驱动 OSER10 的各个数据端口，可参考它核对原语端口与位序。MiniStar 联合仿真课讲解将高云库关联到 ModelSim。VTR 的布线后仿真教程展示了将 SDF 应用到测试台中的指定实例。[Sipeed HDMI 原语用法](https://github.com/sipeed/TangNano-9K-example/blob/96eef3d7b8e92918ae89dd7fc2dcf5baba5c4981/hdmi/src/svo_hdmi.v#L174-L188) [Gowin 与 ModelSim 联合仿真课](https://www.youtube.com/watch?v=2uUcYFE-3S8) [VTR 布线后时序仿真](https://docs.verilogtorouting.org/en/latest/tutorials/timing_simulation/)

### 盘古与高云的本地建立和保持波形

在选定的 ModelSim 公开用例设置 `waveform.signals`，并在 `netlistSimulation.sdfCoverage.requiredSetupHold` 声明原语类型和数据、时钟事件。工具读取原 SDF 的层级分隔符，按实际实例采集对应引脚，将它们写入公开用例这一次回放的 `timing.vcd`。`waveform.nativeSignals` 列出实际采到和缺失的引脚。盘古的 `IOL_327_134/IDDR/V_ISERDES` 是一个实例名，高云的 `pads[0].driver` 也是一个实例名。ModelSim 层级路径保留它们的转义。

`waveform.setupEdges` 对齐原生日志中的数据沿和随后到达的时钟沿。`waveform.holdEdges` 对齐时钟沿和随后发生的数据转换。`matched` 表示 VCD 在日志的两个刻度都记录了对应转换。值包含转换前后的四态位串。无法确认时返回 `unavailable`。`.gtkw` 沿用配置中的信号，并在报告原生时序违规时加入相关的时钟和数据引脚。通过条件仍由配置的原断言、SDF 运行时限值及独立验收决定。

若层级 `leg/branch` 和单个转义实例 `leg.branch` 展开成相同的点号路径，`waveform.nativeSignals.ambiguous` 记录重名项。匹配时逐层核对 VCD `$scope`、采集计划和 ModelSim 原生日志的实例。即使只采到其中一个同名引脚，另一个实例的边沿也会报告 `unavailable`。公开波形与原生日志可继续查看。VCDVCD 的解析器同时维护作用域和供查询的点号引用。[同名同刻回归](../scripts/rtl-check/tests/sdf-waveform-scope.ps1) · [VCDVCD 解析源码](https://github.com/cirosantilli/vcdvcd/blob/master/vcdvcd/vcdvcd.py)

盘古输入延时练习的延时步进改为 `8` 后，慢角的 `DI` 在 **65.095 ns** 上升，`RCLK` 在 **65.353 ns** 上升，建立间隔 **258 ps**，要求 **296 ps**。快角和公开断言通过。恢复原步进 `5` 后，快慢角和独立验收通过。[盘古故障练习](../scripts/rtl-check/examples/evaluation/pango-sdf-runtime.json) · [盘古回归](../scripts/rtl-check/tests/pango-sdf-runtime.ps1)

高云练习使用最大延迟档。`+PHASE_PS` 控制数据脉冲起点相对外部时钟上升沿的时间。默认 `-1803` 的本地建立间隔为 **45 ps**。`-1802` 量得 **44 ps**，本地 `D0` 与 `CLK` 分别在 **144.448 ns** 和 **144.492 ns** 上升。用 `-1743` 验证 **15 ps** 保持边界，用 `-1744` 量得 **14 ps**，此时 `D0` 在 **144.506 ns** 上升。两个边界均通过独立测试的 4096 次输出检查。调整练习副本中的 `plusArgs` 即可复跑这四个场景。[高云相位配置](../scripts/rtl-check/examples/evaluation/gowin-ddr/sdf-phase.json) · [双边界回归](../scripts/rtl-check/tests/gowin-phase-waveform.ps1)

Icarus 的 SDF 解析器分别处理 `DIVIDER` 的两种取值及层级标识符。ModelSim 课程演示了用测试台驱动门级仿真并保存波形。练习时先确认日志指出的原语实例，再从同次波形定位本地引脚。[Icarus SDF 解析器](https://github.com/steveicarus/iverilog/blob/master/vpi/sdf_parse.y) · [ModelSim 门级仿真与波形课程](https://www.youtube.com/watch?v=Wjowmyi5Zwk)

#### 复测延时调整后的相位余量

将 `waveformContext.setupEdges` 或 `holdEdges` 与该工作角的 `netlistContext.sdf.sha256` 对照。候选重新布线后，用候选 SDF 的原生限值和同次 VCD 的引脚到达时刻计算余量。盘古练习把步进从 `8` 调为 `6` 后，标称相位的慢角建立间隔由 **258 ps** 增至 **293 ps**，对应要求由 **296 ps** 变为 **285 ps**。

追加相位练习把 `RESET_DRIVE_PS` 固定为 `63289`，并用 `rtl-evaluate.ps1 -Mode repair` 检查步进 `6` 的故障与修复。回归还复跑 `63288` 的边界。在两个相差 1 ps 的场景中，步进 `6` 分别量得 **285 ps** 和 **284 ps**，要求均为 **285 ps**。`63289` 的公开断言通过，原生建立检查失败。用步进 `5` 复跑该相位，实测 **301 ps**，要求 **279 ps**，独立验收通过。[追加相位练习](../scripts/rtl-check/examples/evaluation/pango-sdf-runtime-late-phase.json)

VUnit 的 `add_config` 为同一个测试台建立具名参数组合。Altera 的课程说明了建立、保持及裕量的计算，并在 SDC 课程中演示如何约束时钟和 I/O。练习修改仿真相位时，使用原 FDC 中的时钟和输入限值重新核对静态时序。[VUnit 参数配置源码](https://github.com/VUnit/vunit/blob/master/vunit/ui/testbench.py) · [Altera FPGA 时序分析课程](https://www.youtube.com/watch?v=6D-w8mOttnE) · [Altera SDC 课程](https://www.youtube.com/watch?v=ggWxledaBFg)

#### 用同一次布局布线复跑多个公开用例

在 `netlistSimulation.sdfCases` 中按顺序将具名公开回归映射到各自的 DUT 实例，例如 `{"nominal":"ddr_runtime_tb.dut","late":"ddr_runtime_tb.dut"}`。使用该映射时，由各条目提供回归和实例。ModelSim 为每个用例与所选角的组合保留自己的工作库、参数、原断言和波形。用 `case` 与 `requestedCorner` 或 `requestedSelection` 找到组合，从 `sdf.sha256` 和 `exportedPath` 核对同一角的原始产物。全部组合通过后启动独立验收。

MCP 摘要也列出每项回放的 `binding.instance`、`testInputSha256`、`simulationParameters.plusArgs` 和原生 `elaborationArguments`。若两个用例只改变运行参数，测试台文件摘要可以相同。用原生参数和 DUT 实例把失败波形关联到该次运行。静态时序失败后可用诊断回放查看失败相位，验收结论仍取自原静态时序报告。

双相位盘古练习在 `63280 ps` 和 `63289 ps` 驱动相同测试台。步进 `5` 通过两个相位的快慢角。改为 `6` 后，只有晚相位的慢角失败。修复提示中的 `netlistContext.case` 和 `elaborationParameters` 指明具体相位。高云和 Quartus 也可为不同测试台顶层指定各自的 DUT 路径。[双相位配置](../scripts/rtl-check/examples/evaluation/pango-ddr-capture/runtime-phase-pair.json) · [可复现故障](../scripts/rtl-check/examples/evaluation/pango-sdf-runtime-phase-pair.json)

Cocotb 的 `Runner.test` 可从指定的构建目录加载已有模型，并为测试调用指定工作目录。ModelSim 课程演示了从 Xilinx 导出、编译和仿真门级模型的步骤。练习把布线产物的复用和各次回放的工作目录分开记录。[Cocotb 运行器源码](https://github.com/cocotb/cocotb/blob/master/src/cocotb_tools/runner.py) · [ModelSim 门级仿真课程](https://www.youtube.com/watch?v=b1wxcfSt2Hw)

##### 在修复重试中检查网表断言

同一个用例、DUT、时序角或延迟档、测试输入和仿真参数下，若同一文件、层级和行号的测试台断言更早失败，该轮记为 `regressed`。下一轮的 `baseRound` 指向保留的 RTL。`rejectedCandidate.errorContext` 取自被拒绝的回放目录，短改动保留在 `rejectedCandidate.edits`。较长改动可查该轮的 `proposalPath`。

使用相同测试输入、仿真参数及原语库时，若已通过的公开回放被候选改成失败，`attempts[].regressedReplay` 记录实际受影响的用例及 DUT。候选网表在原配置下新增 ModelSim `vsim-SDF-12090` 和 `vsim-SDF-3444` 的回注失败时，会保留原 RTL，把原生日志交给下一轮。许可错误、超时和其他工具故障以原工具诊断为准。原测试台、SDF 检查和独立验收继续一起约束最终候选。

同一个网表用例若在后续修复中换了一条测试台断言，`attempts[].initialNetlistFailure` 记录给到 Codex 的原断言、RTL 摘要和小型波形快照。原快照按原断言的时刻校验。新断言若更早，可从 `originalAtCurrentFailure` 比较原 VCD 在该时刻的值，再结合测试台核对它们是否属于同一场景。高云回归中，原下降半拍在 136 ns 实测 `11`、预期 `10`。候选新增的流水级让 116 ns 的上升半拍由 `01` 变成 `00`。后续修复同时复跑两个半拍。[断言切换回归](../scripts/rtl-check/tests/gowin-sdf-assertion-history.ps1)

高云练习复用现有的两份公开测试台。有效位门控绕过在 196 ns 使上半拍读到 `10`，预期为 `00`。把下降沿的两条数据线接反会在 136 ns 读到 `01`，预期为 `10`。两次都是 `valid-gating` 失败。GTKWave 视图包含实际捕获的 ODDR `CLK`、`D0`、`D1`，以原断言和波形核对哪个半拍、哪条数据线出错。练习可用 `rtl-evaluate.ps1 -Mode check` 校准，再用 `-Mode repair` 复验。[故障清单](../scripts/rtl-check/examples/evaluation/gowin-sdf-retry.json) · [重试回归](../scripts/rtl-check/tests/gowin-sdf-retry.ps1)

verilog-ethernet 的 `oddr.v` 对照了不同厂商原语的上、下半拍端口。Phil's Lab 的测试台和仿真章节演示了从模型运行到波形核对的流程。练习中的预计半拍和延迟以原测试台和目标器件为准。[ODDR 跨厂商封装](https://github.com/alexforencich/verilog-ethernet/blob/master/rtl/oddr.v) · [测试台与仿真课程](https://www.youtube.com/watch?v=msXKWn24TN4&t=723s)

##### 测量当前 ODDR 原语库的上下半拍延迟

用本机高云安装的 GW1N `prim_tsim.v` 跑单脉冲自测。把 `$probe` 设为链接中的脚本路径，`$output` 设为产物目录。工具在 PATH 上时可省略安装路径。

```powershell
pwsh -NoProfile -File $probe -EvidenceDir $output
```

`evidence.json` 记录原语库和测试台的摘要、ModelSim 日志、捕获帧、输出采样帧及 GTKWave 打开命令。在本练习的 40 ns 时钟下，`D0` 在 100 ns 捕获，在 196 ns 的上半拍采到 `Q0=1`。`D1` 在 140 ns 捕获，在 256 ns 的下半拍采到 `Q0=1`。按输出帧比较，两路均延后两帧。测量来自同一次未回注 SDF 的原语仿真。实际布线延时和裕量仍以对应的 SDF 回放为准。[单脉冲脚本](../scripts/rtl-check/tests/gowin-oddr-latency.ps1) · [自检测试台](../scripts/rtl-check/examples/evaluation/gowin-ddr/oddr_latency_tb.sv)

将测量的 `modelSha256` 与失败回放的 `libraries[].sha256` 核对一致后，可在修复规格中引用这组半拍观测。练习把第 0 路下降半拍误接到同一路上升数据，最大延迟回放在 136 ns 读到 `11`，预期为 `10`。先按当前模型的帧延迟追踪 `D1`，再复跑原用例和独立验收。[半拍接线练习](../scripts/rtl-check/examples/evaluation/gowin-oddr-half-edge.json)

LiteX 的高云封装直接把两路数据映射到 `D0`、`D1`。iCE40 课程的串行输出和下降沿采样章节可以对照两种测量时刻。[LiteX 高云 ODDR 源码](https://github.com/enjoy-digital/litex/blob/master/litex/build/gowin/common.py) · [串行输出时序课程](https://www.youtube.com/watch?v=mitAhMOt3zI&t=3147s)

##### 检查 M9K 字节使能和同址读写

练习在同一份 Quartus 布线结果上运行整字和分字节两个公开测试台。先写入 `a15c`。掩码为 `01` 时写入 `d93e`，同址读写时先读到旧字 `a15c`，随后读到 `a13e`。若把物理字节使能接反，194.550 ns 的下一次读取会变成 `d95c`。用 `case`、时序角和采样波形核对这两个字节。用低字节和高字节各写一次，独立验收仍覆盖全部地址和掩码。[便携练习清单](../scripts/rtl-check/examples/evaluation/quartus-m9k-byte-enables.json) · [字节掩码测试台](../scripts/rtl-check/examples/evaluation/ram-blocks/bank_mask_timing_tb.sv)

verilog-axi 的 RAM 将每一位写掩码绑定到同序的数据切片。DigiKey 的课程展示了如何从测试台读取地址、数据和实际采样值来排查块 RAM 仿真。[字节写入源码](https://github.com/alexforencich/verilog-axi/blob/master/rtl/axil_ram.v) · [块 RAM 仿真调试章节](https://www.youtube.com/watch?v=CJVMFjonx_s&t=955s)

### 并行回放多档 SDF

在带 SDF 的 `synthesis.netlistSimulation` 中加入整数 `parallelism`，范围为 1 至 3，默认 1。同一次布线结束后，工具按该上限执行所选的 Gowin 延迟档或 Quartus、Pango 时序角。实际并发受所选档数约束。每档使用自己的 ModelSim 工作库、日志、SDF 报告和波形路径。以 `netlist.sdfExecution.effectiveParallelism` 和 `runs[]` 的运行区间核对并发度，`elapsedMs` 记录回放阶段耗时。

汇总保留配置顺序。先返回首个工具错误，其次返回首个设计失败。仍能打开其他档位的日志和波形。所有指定档位通过才开始独立验收。高云样例启用了三档并行，并新增下降半拍门控练习。绕过 `D1` 的有效位时，三档的原断言均在 216 ns 读到 `11`，预期为 `00`。核对波形中第 4 帧的下降沿、此前捕获的帧有效位和同次采样结果。[配置](../scripts/rtl-check/examples/evaluation/gowin-ddr/sdf.json) · [下降半拍练习](../scripts/rtl-check/examples/evaluation/gowin-ddr-sdf.json) · [盘古快慢角回归](../scripts/rtl-check/tests/pango-ddr.ps1)

VUnit 的执行器为待测任务安排有限的工作线程。ModelSim 时序仿真课程用同一对布线网表和 SDF 演示 `-sdftyp`，并说明如何选择最小或最大延迟。[VUnit 并行执行源码](https://github.com/VUnit/vunit/blob/5d6ff35471fcd9e1441aadbc4717358c6b558984/vunit/test/runner.py) · [ModelSim 时序仿真课程](https://www.youtube.com/watch?v=DgRrATFd3jc)

## 可选 Yosys 有界断言验证

在项目配置中加入 `formal`，让工具在公开仿真与已配置的硬件检查通过后，对同一份 RTL 快照运行 Yosys SAT 有界断言验证。

```json
"formal": {
  "top": "elastic_formal",
  "sources": ["elastic_formal.sv"],
  "clock": "clk",
  "depth": 6
}
```

`top` 是形式验证顶层，`sources` 列出随设计源码读取的只读属性模块。可直接验证设计源码内的断言。组合设计省略时钟字段。用 `clock` 选择单一上升沿的顶层时钟，或用 `clocks` 声明独立变化的顶层时钟及初始电平。用即时 `assert`、`assume` 和同步历史寄存器表达属性。配置的 `includeDirs` 相对名称须能作为 Yosys 单个 `-I` 参数传入，因此该名称中的空格会触发配置诊断。工程根目录和单个源文件路径可含空格。

工具从 `PATH` 查找 `yosys` 或 `yowasp-yosys`，也可用 `formal.executable` 指定路径。本机使用 Yosys 0.71 的 YoWASP 版本验证，运行需要 `read_verilog -formal`、`async2sync`、`chformal -lower` 和 SAT 的 VCD、WaveJSON 导出能力。[YoWASP 安装包](https://pypi.org/project/yowasp-yosys/)

检查先确认所设深度内至少有一条输入序列满足假设，再逐条判断断言的使能是否可达。默认要求每条断言都能启用，且在二值模型的所设深度内无违例。查看 `initial.formal.properties[].reached` 可见每项的实际结果。原生日志中的 `enable-*` 给出使能查询，`proof` 给出所有断言的联合检查。

在 `formal.clock` 模式下，`always @(posedge clk)` 里的即时 `assert`、`assume`、`cover` 在同一 SAT 步使用当前输入和寄存器更新前的值。`initial.formal.clockedChecks.sites` 记录动作、ID、源文件和行号。首步可直接产生违例，深度最后一步也参与检查。`initial assume` 只约束初态。含 `$past` 的属性应在已有采样历史后启用。复跑时在同一上升沿的非阻塞赋值更新前读取端口。配置独立时钟或下降沿时，参见下节 `formal.clocks`。[Yosys 的时钟触发转换](https://github.com/YosysHQ/yosys/blob/b4c586fd37d0ec61bb38fc1a85fd6a2fde48fcd1/passes/sat/async2sync.cc#L89-L126) · [Sinex Labs 课程中的时钟沿与历史值示例](https://www.youtube.com/watch?v=5vHi-KJTmTs&t=425s)

单上升沿设计可验证由一位顶层输入直接驱动、具有二值清零或置位值的异步复位。证明前先检查寄存器的真实时钟，再由 Yosys 生成采样模型。`initial.formal.asyncReset.inputs` 给出引脚名、有效电平、寄存器单元和位数。原始触发器结构见 `preparedModel`，采样转换的模型与日志见 `asyncReset.sampledModel` 和 `asyncReset.process`。Yosys 对每步的复位电平建模。本地见证在驱动输入 5 ns 后检查原 RTL，此时时钟尚低。对完全落在两个上升沿之间的窄脉冲，用原测试台和独立历史测试记录实际断言时刻。组合逻辑衍生的复位可从 `unsupported_async_reset` 对应的 `asyncReset.site` 回查。器件的恢复与去除时间需要时序约束和分析。[复位证明用例](../scripts/rtl-check/examples/evaluation/reset-release/formal.json) · [Yosys 异步复位转换](https://github.com/YosysHQ/yosys/blob/b4c586fd37d0ec61bb38fc1a85fd6a2fde48fcd1/passes/sat/async2sync.cc#L244-L273) · [PULP 四级复位同步器](https://github.com/pulp-platform/common_cells/blob/a88e21727ce765dbec4a5224ee944a7bf1b64132/src/rstgen_bypass.sv) · [VLSI System Design 课程 2:38](https://www.youtube.com/watch?v=mYSEVdUPvD8&t=158s)

复用第三方协议检查器时，先用默认设置运行。若断言在本接口配置下始终未启用，按属性源码、接口连线和可达状态逐项审查。需要明确接受这项范围限制时，可在 `formal.reachabilityExemptions` 数组中填写展开后大小写完全一致的 `id`、该断言源文件字节的 `fileSha256` 和具体 `reason`。报告保留 `reached: false` 并记录 `applied`，全部断言仍参与违例查询。错误 ID 或源文件变化需重新审查。验收仍要求假设可满足、至少一条安全断言能启用（含安全断言时）、所有必需覆盖都有见证。例如，固定读口为空闲的只写 AXI4-Lite 实例会影响读响应保持断言的触达。[ZipCPU 的 AXI4-Lite 从机属性](https://github.com/ZipCPU/wb2axip/blob/2e8d3bc2d26ddc33d1881022a2a2b9d3f0c16b9b/bench/formal/faxil_slave.v#L323-L339)

用评测运行时，从 `cases[].control.reportPath` 和 `cases[].fault.reportPath` 分别打开对照与故障报告。检查失败时，从 `initial.formal.violations` 读取断言名称、文件、行号和反例采样步。在其 `initial.formal` 下，`counterexamplePath` 是原生 VCD，`witnessPath` 是同一次求解的 WaveJSON，`stepsPath` 给出至首个违例步的端口值。求解时间轴单位是采样步。`formal.clock` 的第一步采样在第一次状态更新前，复跑时先施加 `inputs`，再于本步上升沿前采样。`formal.clocks` 的复跑按下节的时钟和数据顺序执行。写回和独立验收沿用原流程。

SPI 字节组装练习从已经同步的片选、数据和采样脉冲开始。运行 `rtl-evaluate.ps1 -Mode check -Manifest ./rtl-check/examples/evaluation/spi-rx.json -ReuseControls` 可校准三种故障，包括撤选后沿用旧计数、把空拍计作数据和丢失第八位。独立计分板在固定种子下接收 512 个字节，分别检查 112 次撤选丢弃和 112 次在未满八位时复位。运行 `tests/clocked-formal.ps1 -Yosys <路径> -ModelSimBin <目录> -EvidenceDir <输出目录>` 可在 Icarus 与 ModelSim 逐拍复跑同一次求解导出的输入，查看两条覆盖和三个反例。对于首拍复位的这份接口，最早在第 10 个沿前观察到首个完整字节。[规格和配置](../scripts/rtl-check/examples/evaluation/spi-rx/rtlcheck.json) · [逐拍复跑台](../scripts/rtl-check/examples/evaluation/spi-rx/spi_replay_tb.sv)

Yosys 0.71 原生 WaveJSON 会直接写出信号名。为让含反斜杠或引号的层级名也能生成有效 JSON，工具只在求解模型中给这些信号分配别名。对照 `preparedModel` 可查原始信号，端口别名见 `witnessPortNames`，逐拍记录的 `inputs` 和 `outputs` 使用设计声明的端口名。[Yosys 波形导出实现](https://github.com/YosysHQ/yosys/blob/b4c586fd37d0ec61bb38fc1a85fd6a2fde48fcd1/passes/sat/sat.cc#L797-L833)

### 多时钟求解与回放

在 `formal.clocks` 声明每个实际寄存器或钟沿属性使用的一位顶层时钟。`initialLevel` 约束第一步的输入电平，后续各时钟可在同一步或不同的步中变化，并遵守原属性中的假设。编译后的触发器和属性决定上升沿、下降沿及所属域。门控或派生时钟、以及进入寄存器或沿触发属性数据路径的时钟会报告 `unsupported_clock`。[异步 FIFO 配置](../scripts/rtl-check/examples/evaluation/async-fifo-flags/multiclock.json) · [Yosys 触发采样实现](https://github.com/YosysHQ/yosys/blob/v0.63/passes/sat/clk2fflogic.cc#L83-L107)

```json
"clocks": [
  { "signal": "wclk", "initialLevel": 0 },
  { "signal": "rclk", "initialLevel": 0 }
]
```

每个求解步先让本步变化的时钟沿一起发生，保持上一步的数据与异步复位电平，再更新本步的新输入。沿触发属性使用边沿前的使能和条件，`clockedChecks.sites[].triggers` 给出触发引脚和极性。波形日志中的 `after_clock_and_inputs` 对应新输入稳定后的端口。遇到同一步释放复位及上升沿时，沿仍使用原有效复位。报告中的 `asyncReset.sampling=held_through_clock_edges` 记录这项模型约定。使用原公开测试台核对工程中实际复位与边沿的间隔。[Yosys 的异步控制假设与属性转换](https://github.com/YosysHQ/yosys/blob/v0.63/passes/sat/clk2fflogic.cc#L48-L55) · [沿前属性位采样源码](https://github.com/YosysHQ/yosys/blob/v0.63/passes/sat/clk2fflogic.cc#L245-L264)

在 `initial.formal.multiclock` 查看声明的时钟、转换模型摘要及日志。逐步见证保留时钟电平。原始 RTL 的 `observationsPath` 用 `clockEdges` 记录每次边沿的实测仿真时刻，`target.inputStep` 指向沿触发属性使用的上一条输入记录。`vcdClockEdgeChecks` 是同次 VCD 已核对的边沿数，包含每个发生转换的时钟。读 `replay.traces[].openCommand` 可打开预选的时钟、采样端口与属性位。求解步用于描述事件次序，回放中的 `timePs` 采用生成测试台的节拍。

FIFO 练习用独立的接收沿计数检查第三个有效读域沿解除空标志，并用任意输入字节核对随后读出的数据。覆盖同时上升、错开上升、保持复位的上升沿及读时钟下降沿。故意用首级同步值比较空标志时，有界断言在原生回放中记录提前解除。独立原测试台另跑 32 组时钟和请求历史。可运行 `tests/formal-multiclock.ps1 -Yosys <路径> -ModelSimBin <目录> -EvidenceDir <输出目录>`。[练习清单](../scripts/rtl-check/examples/evaluation/async-fifo-multiclock.json) · [ZipCPU 的多时钟证明配置](https://github.com/ZipCPU/wb2axip/blob/master/bench/formal/afifo.sby#L7-L15) · [异步 FIFO 满空检测课程 4:51](https://www.youtube.com/watch?v=I8B0KaoyrHk&t=291s)

#### 回放全局求解步历史

在 `formal.clocks` 模式中，形式测试台可以用 `always @($global_clock)` 或 `(* gclk *)` 保存跨求解步的历史。第一步保留原初始化和四态值。从第二步起，回放观察器在每一步先采样旧引脚，再让本步的物理时钟在同一仿真时刻翻转。物理寄存器在这个时刻仍读取观察器的旧寄存值，观察器与 DUT 的非阻塞更新随后生效。物理时钟保持电平时，形式历史照常推进。沿触发的原属性沿前取值，形式全局步的立即属性在数据稳定后用当前值和历史值求值。[SymbiYosys 的全局步写法](https://github.com/YosysHQ/sby/blob/main/docs/source/verilog.rst#L195-L224) · [Yosys 保留全局状态和采样物理寄存器的源码](https://github.com/YosysHQ/yosys/blob/b4c586fd37d0ec61bb38fc1a85fd6a2fde48fcd1/passes/sat/clk2fflogic.cc#L289-L322)

`multiclock.globalClockCells` 记录求解前已有的全局状态，`replay.globalClock.signal` 标识原生回放观察器的时钟。用 `observationsPath` 中的 `globalClockTimePs` 对齐 `clockEdges`，用 `vcdGlobalClockEdgeChecks` 核对该脉冲的上升沿和下降沿。GTKWave 预选观察器时钟和实际引脚。原始 DUT 按常规方式编译并参与仿真。

双沿采样练习在 10 ns 同时触发两个物理边沿，两个输出均保持它们采到的旧值 `00`。同次仿真在 15 ns 记录全局暂存字为 `A5`。空闲轨迹也在 15 ns 记录 `A5`，物理时钟电平保持不动。变异在下降沿交换两个半字节，原 `pop_sample` 断言与独立 512 次比较均可检查到。可运行 `tests/formal-global-clock.ps1 -Yosys <路径> -ModelSimBin <目录> -EvidenceDir <输出目录>`。[双沿采样练习](../scripts/rtl-check/examples/evaluation/dual-edge-snapshot.json) · [Clifford Wolf 的形式断言演示 16:13](https://www.youtube.com/watch?v=Xlp-Gwdxouk&t=973s)

形式测试台只用全局步保存状态时，配置 `formal.top` 和 `formal.sources`，省略 `formal.clock` 与 `formal.clocks`。工具从 Yosys 编译出的 `$ff` 识别全局步。报告中的 `multiclock.clocks` 为 `[]`，`vcdClockEdgeChecks` 为零，观察器边沿可从 `globalClockTimePs` 与 `vcdGlobalClockEdgeChecks` 核对。测试台还使用物理触发器时，在 `formal.clocks` 声明这些时钟及其初始电平。[Yosys 全局步存储实现](https://github.com/YosysHQ/yosys/blob/b4c586fd37d0ec61bb38fc1a85fd6a2fde48fcd1/techlibs/common/simlib.v#L2329-L2340)

`$past(expr, n)` 需要已采集的前 `n` 步。用初始化过的有效位等到对应历史就绪，分别核对沿上的 `globalClockTimePs`、稳定后的 `timePs` 和所引用的早期输入。BCD 练习在 15 ns 回放上一拍的 `99 + 0 + 1`，实测 `carry_out=1`、`sum=00`。25 ns 的轨迹用两拍历史锚定先前的百位边界，再核对 `09 + 01 = 10`。把十位修正条件从 `>= 10` 改成 `> 10` 会得到 `carry_out=0`、`sum=A0`。逐半字节换算的总值仍等于 100，所以用 `valid_digits` 检查每个 BCD 数位的编码。原独立测试穷举 20,000 组合法输入。可运行 `tests/formal-implicit-clock.ps1 -Yosys <路径> -ModelSimBin <目录> -EvidenceDir <输出目录>`。[BCD 全局步练习](../scripts/rtl-check/examples/evaluation/bcd-add-global-clock.json) · [SymbiYosys 的历史采样说明](https://github.com/YosysHQ/sby/blob/main/docs/source/verilog.rst#L118-L136) · [Neso Academy 的 BCD 修正课程 1:22](https://www.youtube.com/watch?v=ss9FpyRgIjw&t=82s)

### 回放形式测试台的内部符号输入

启用 `formal.replay` 后，形式测试台中的 `(* anyconst *)` 和 `(* anyseq *)` 可从原始 Yosys 见证驱动。按 `formal.symbolicInputs[].witnessSignal` 将逐步记录中的 `symbolicInputs` 对应到声明的名称和源码位置。同一条见证内的 `anyconst` 保持恒定，各条见证可选不同值。`anyseq` 可逐步变化。回放按源码位置、位宽和展开后的信号身份绑定；同一模块声明产生的多个实例各自保留输入值。见证中缺少具体值时从 `firstUnknownSymbolicInput` 查找符号源和采样步。`anyconst` 逐步冲突会报出第一个不一致的步。[SymbiYosys 的符号值语义](https://github.com/YosysHQ/sby/blob/main/docs/source/verilog.rst#L156-L185)

查看 `replay.symbolicInputs[].vcdSignal` 可定位实际波形信号。求解记录和 `observationsPath` 均用 `symbolicInputs` 存放这些值，前者来自 Yosys，后者来自原生仿真日志。实测物理端口写在 `pins` 中。`symbolicValueChecks` 统计与见证匹配的整字采样，与 VCD 一起核对发生故障的那次访问。

双口 RAM 练习用 `anyconst` 选定一条观察地址，两个同源模块各用 `anyseq` 提供读、写地址。已初始化地址的读写冲突中，高字节应转发，低字节保留。覆盖点分别核对同址结果 `AB34` 和异址结果 `1234`。让写优先逻辑只对低字节转发时，`high_byte_matches` 与原独立高字节碰撞测试可定位故障。可运行 `tests/formal-symbolic-inputs.ps1 -Yosys <路径> -ModelSimBin <目录> -EvidenceDir <输出目录>`。[符号地址 RAM 练习](../scripts/rtl-check/examples/evaluation/ram-symbolic.json) · [ZipCPU FIFO 的任意地址追踪](https://github.com/ZipCPU/wb2axip/blob/master/rtl/afifo.v#L609-L644) · [Dan Gisselquist 的缓存证明课程 8:00](https://www.youtube.com/watch?v=7DHV_rJKSgo&t=480s)

### 绑定形式验证的硬件配置

同一份 RTL 可以展开为不同的硬件。例如六位地址总线从 61 开始映射 5 个字时，物理地址只有 61、62、63 能命中。把上界放进六位寄存器会让它回绕到 2，截断减法又可能使低地址 0、1 错误命中。练习用不同的表达式实现译码器和参考模型，用另一个测试台穷举两张六位地址表的 128 个结果。[工程及参数](../scripts/rtl-check/examples/evaluation/address-window/rtlcheck.json) · [独立断言](../scripts/rtl-check/examples/evaluation/address-window/window_formal.sv) · [两个故障](../scripts/rtl-check/examples/evaluation/address-window.json)

在 `formal.parameters` 写形式顶层的具名整数覆盖。形式顶层和公开顶层相同时，省略该字段会继承项目参数。顶层不同时，省略会使用形式模块的默认值。显式 `{}` 恢复默认值。参数支持 JSON 有符号 64 位整数，超出有符号 32 位范围时，以明确的 64 位带符号 HDL 常量传入。最小 32 位整数用 `32'sh80000000` 表达，使各工具对未声明类型参数的 `$bits` 均得到 32。若通过 JavaScript 生成配置，保留超过安全整数范围的原始 JSON 数字文本。报告中的覆盖值用十进制字符串表示，可完整读取 `9007199254740993`。

`initial.formal.inputSha256` 标识源码、属性文件和支持文件的快照。`elaboration.sha256` 另外绑定顶层、Verilog 参数、按读取顺序排列的源码及属性文件、宏定义和头文件搜索路径。参数对象的键顺序、工程绝对路径和检查深度可以改变而保有相同的展开摘要。比较证明结论时还要核对断言、假设、时钟、检查深度及归纳结果。归纳报告的 `modelSha256` 绑定本次实际送入求解器的模型文件。

形式检查、CDC 结构检查和等价检查用 Yosys 的 `read_verilog -defer` 读取源码，再从选定顶层应用各实例的参数。即使顶层没有参数覆盖，也按实际配置展开下层 IP。准备出错或超时时，用相应的 `prepare` 或 `process` 日志定位实例和源文件，再判断出错是否发生在属性求解之前。等价检查两侧的准备日志分别位于 `control.process` 和 `fault.process`。[Yosys 的延迟展开选项](https://github.com/YosysHQ/yosys/blob/b4c586fd37d0ec61bb38fc1a85fd6a2fde48fcd1/frontends/verilog/verilog_frontend.cc#L211-L214) · [Yosys 课程中的层次与 SAT](https://www.youtube.com/watch?v=hSHpFo7L_3Q&t=3808s)

原生回放从同一组 HDL 输入重建观察器，成功时的 `replay.elaborationSha256` 对应上述展开摘要。工具先从实际展开结果取得 DUT 接口，再关闭前端常量折叠重读观察器，保留原生仿真对 X/Z 的判断。多个 DUT 派生类型共存时，按实际实例参数匹配各自的接口，默认配置无效时也可回放合法实例。`replay.deferredPrepare` 保存发现多个类型的准备日志，`replay.prepare` 记录随后按实例重建的结果。`replay.boundaryInterfaces` 给出各模块里的实例、展开类型、端口方向、位宽、符号、下标方向和连接位宽。`replay.instances` 给出每个保留实例的显式参数。符号和字符串可从 `nativeBindingsPath` 的原生 HDL 核对，省略的参数由原 RTL 声明提供。[原生参数与回放回归](../scripts/rtl-check/tests/formal-elaboration.ps1) · [嵌套展开回归](../scripts/rtl-check/tests/deferred-elaboration.ps1) · [Sarah Harris 的参数化模块课程 1:21](https://www.youtube.com/watch?v=wF1I1Wl5Owk&t=81s)

在 CRC8 练习中，顶层通过实例将 LFSR 位宽设为 8 位，并选择 Galois 配置和多项式 `0x07`。先用同一个公开测试台检查两种 `STYLE`，再证明复位后的逐拍输出等价。测试台保留 `123456789 → 0xF4` 的检查。独立逐位参考模型从复位更新后比较输出，并用第一字节 `0x31 → 0x97` 核对原生回放采样。类似地，AXI-Stream 宽度转换器通过输入与输出的字节通道数选择直通、扩宽或缩窄分支。核对这类 IP 时，找到各实际实例的生成分支和端口尺寸。[CRC 的 LFSR 源码](https://github.com/alexforencich/verilog-ethernet/blob/77320a9471d19c7dd383914bc049e02d9f4f1ffb/rtl/lfsr.v) · [AXI-Stream 宽度转换分支](https://github.com/alexforencich/verilog-axis/blob/48ff7a7e2ef782cf778d47910cf85835c64b1bce/rtl/axis_adapter.v#L93-L142)

例如，开源 `axis_register` 的 `REG_TYPE=0` 将输入直接传到输出，`1` 和 `2` 分别选择普通缓冲和 skid buffer。验证透明传输前，先核对报告中的实际参数。对有缓冲的接口，在时钟沿用该侧的 `valid && ready` 确定一次传输，再检查该次传输的数据和边带。上下游可以在不同的沿完成握手。[axis_register 参数及实现](https://github.com/alexforencich/verilog-axis/blob/48ff7a7e2ef782cf778d47910cf85835c64b1bce/rtl/axis_register.v#L35-L61) · [AXI 课程中的握手时序](https://www.youtube.com/watch?v=p5RIVEuxUds&t=760s)

### 从仿真位串读取有符号数

同样的九位 `100000000`，接到 `signed [8:0]` 的端口是 −256，接到 `[8:0]` 的端口是 256。形式顶层的声明决定报告中该端口的解释。查 `initial.formal.portTypes.<端口>` 可以看到展开后的 `signed`、`width`、`msbIndex` 和 `lsbIndex`。对于升序的 `signed [0:8]`，最左位仍是符号位，其 HDL 下标为 0。符号扩展的单比特 `1` 表示 −1。

求解器的 `stepsPath` 中，`inputs/outputs` 保存原始位串，`decimalInputs/decimalOutputs` 给出同一行的十进制解释。原生回放在 `observationsPath` 中记录 `timePs`、`pins` 和 `decimalPins`。十进制数以精确字符串保存，超过 64 位也能逐位核对。无符号单比特标志直接读原始位值。含 X/Z 或未能取得完整位值时，十进制字段为 JSON `null`。例如求解器的 `1001` 可解释为 −7，同一端口在原生仿真读到 `1xz1` 时仍保留四态证据。回放使用准备模型核对端口类型，再按原始 WaveJSON 复算保存的十进制值。

修复提示中，`samples[].signedDecimal` 来自求解器，`nativeReplay.trace.observations[].signedDecimal` 来自仿真器。在 PowerShell 原样执行 `replay.traces[].openCommand` 可打开对应的 VCD 和预选信号，MCP 简报也提供 `replay.first.openCommand`。简报的 `replay.first.signedSample` 给出所列轨迹末步的原生时间与有符号值。较大的数若超出摘要预算，可从 `signedDecimalOmittedCount` 看到省略数，完整值见对应采样文件。没有类型字段的旧报告可结合归档的 HDL 顶层声明解读。

例如 USRP 的 CIC 输出移位器随抽取率选择固定宽度的位段。它的 `signal_out` 在模块接口声明为无符号向量，接收端可以用有符号端口解释相同数据。核对 DSP 数值时，先确定报告观察的是哪一侧的端口，再按实际移位量检查缩放后的位段。[Ettus Research 的 CIC 位段选择](https://github.com/EttusResearch/fpga/blob/9647d3ca2d6b3d7c224f5617919960e679820ea5/usrp3/lib/dsp/cic_dec_shifter.v#L15-L37)

运行有符号限幅练习，公开场景覆盖 −1、0 和 7，形式断言检查两端饱和值，独立测试台穷举 512 个输入在两种输出位宽下的 1024 次比较。五位有符号数的范围是 −16 至 15。把下限写成 −15 或让正溢出回绕，均可用原生回放定位。[工程配置](../scripts/rtl-check/examples/evaluation/signed-clamp/rtlcheck.json) · [两种故障](../scripts/rtl-check/examples/evaluation/signed-clamp.json) · [双引擎回归](../scripts/rtl-check/tests/formal-signed-values.ps1) · [Neso Academy 的补码溢出示例](https://www.youtube.com/watch?v=7towQUO9aZI&t=555s)

### 超时前的证据与任意长度的断言证明

遇到 `formal_solver_timeout`，先看 `initial.formal.queryProgress`。它记录日志中按生成顺序完成的查询及最后一个已启动的查询。`assumptionsFeasible` 给出当前深度是否存在合法输入序列，`properties[].reached` 给出断言的使能是否出现。覆盖点只有在读回见证、定位命中帧后才有 `stepsPath`。未完成的查询保留空值。九步 CIC 实例超时时，8 个查询已有 7 个结果，4 个断言均已激活，两个覆盖点都有见证，联合断言证明仍在求解。模型准备超时单列为 `formal_preparation_timeout`。[CIC 有界配置](../scripts/rtl-check/examples/evaluation/cic-decimator/formal.json)

需要证明当前参数和假设下任意长度执行的安全性时，在 `formal` 中加入 `"induction": {"maxDepth": 6}`。`depth` 是原有界检查的帧数，`maxDepth` 是允许尝试的最大归纳阶数。先独立核对第 1 帧，再从真实初始状态核对第 2 帧到第 k+1 帧。这样能处理 `$initstate`，也能发现某个较短的合法输入序列被后续假设排除的情形。归纳步骤从任意满足前提的状态出发，与基例共用模型摘要和环境假设。如果基例超出原有界深度，还会检查假设能否延续到相应帧。安全性证明适用于该 Yosys 二值模型，`feasibleThroughStep` 记录实际举证的有限可行长度。[Yosys SAT 基例和归纳步的实现](https://github.com/YosysHQ/yosys/blob/b4c586fd37d0ec61bb38fc1a85fd6a2fde48fcd1/passes/sat/sat.cc#L1470-L1597) · [Sinex Labs 课程中的 BMC 与 k 归纳](https://www.youtube.com/watch?v=5vHi-KJTmTs&t=372s)

| `initial.formal.induction.outcome` | 读法与下一步 |
|---|---|
| `proved` | 查看 `provedDepth`、`baseThroughStep`、`feasibleThroughStep` 和 `modelSha256`，按已证明的属性和假设报告范围。 |
| `base_refuted` | `failedBaseStep` 来自初始状态可达的轨迹。用 `violations`、`stepsPath` 和原生回放中的 `induction_base` 定位该帧，可以进入 RTL 修复。 |
| `not_proven` | `step_not_closed` 的 `stepSamplesPath` 来自任意起始状态。按规格检查初始资源、指针或相位关系，把确实成立的关系写成待证明的断言再运行。`no_legal_extension` 表示假设无法延续到所需基例。两种情形都会阻止验收。 |
| `skipped` 或 `error` | 查看先前的有界结果和 `reason`。求解超时、缺失证据均保留为未完成。 |

三个信用的计数器练习中，单独检查“还有空闲信用或已借出信用”，求解器可以从总数为 4 的任意状态生成归纳步反例。把信用总量守恒、持有量与参考计数相等都写成断言后，一阶归纳闭合。故意漏记最后一次借出或同时借还时，原两帧检查仍通过，延长基例分别在第 5、4 帧找到可达故障，Icarus 与 ModelSim 均可复现。[运行配置](../scripts/rtl-check/examples/evaluation/credit-pool/rtlcheck.json) · [独立参考与断言](../scripts/rtl-check/examples/evaluation/credit-pool/credit_formal.sv) · [两种故障](../scripts/rtl-check/examples/evaluation/credit-pool.json)

移植到 ZipCPU 的 skidbuffer 时，`SKIDBUFFER` 宏决定输入背压约定由环境承担还是由组件检查。在上游默认参数和组件假设下，18 帧内激活了 9 条断言中的 8 条，原覆盖点的这条见证在第 15 帧出现，一阶归纳闭合。第 478 行是覆盖状态机的 `default: assert(0)`，对其不可达的使能记录了绑定源码摘要的豁免，该断言仍参与联合证明。切换输入契约后，允许上游在背压时改变数据，会在第 5 帧触发第 272 行的输入保持断言。[上游 RTL 和接口断言](https://github.com/ZipCPU/wb2axip/blob/2e8d3bc2d26ddc33d1881022a2a2b9d3f0c16b9b/rtl/skidbuffer.v#L244-L312)

### 在原始 RTL 上复跑形式见证

若形式测试台例化了要验证的模块，可在已有的 `formal` 对象内增加 `"replay": {"dut": "crc8_stream"}`。填模块名，从正常的 `check` 或 `repair` 入口运行。工具从形式检查的快照复制 RTL、头文件及支持文件，复用形式测试台中的参数绑定、参考模型、断言、覆盖与假设。每条输入序列单独启动项目选定的 Icarus 或 ModelSim。求解器只提供顶层输入，仿真器执行实际 DUT 的初始化和复位。形式检查与独立验收分别保留原判定。[CRC-8 项目配置](../scripts/rtl-check/examples/evaluation/crc8-stream/rtlcheck.json) · [Yosys 的 Verilog 见证测试台生成实现](https://github.com/YosysHQ/yosys/blob/b4c586fd37d0ec61bb38fc1a85fd6a2fde48fcd1/backends/smt2/smtbmc.py#L1195-L1290)

从本次检查对象的 `formal.replay.traces[]` 选择首个断言反例或具体覆盖点。`id`、`kind`、`step` 对应原形式见证。`observationsPath` 保存逐步实测的端口和属性位，`endpoint` 记录该步的使能、条件与命中结果，`witnessSha256` 标识原始见证。回放测试台第 1 步在 5 ns 采样，此后每 10 ns 采样。用 `formal.replay.samplePhase` 判读时序。组合逻辑的 `settled` 在输入稳定后取值，单时钟的 `before_edge` 在本步上升沿前取值，多时钟的 `after_clock_and_inputs` 在时钟和新输入更新后取值。`timePs` 给出端口采样时刻，多时钟的 `target.clockEdges` 给出沿触发属性实际使用的边沿时刻。用 `openCommand` 打开 VCD 和预选信号，`sample_number` 对应求解步，`sampled_` 信号保留该次检查使用的值。

核对回放时，用 `vcdTimescale` 将采样日志的 `timePs` 换算成整数 VCD 刻度。如 5 ns 对应 1 ps 波形的第 5000 个刻度。公开用例对照表也按 VCD 时基精确换算纳秒。

在 MCP 简报中，`replay.first` 是报告顺序的第一条轨迹，`replay.firstIssue` 是首条与整次回放状态相同的异常轨迹。可从它的 `observationsPath`、`gtkwPath` 或 `openCommand` 查看实际采样。初始化失败且没有原生轨迹时，从 `replay.initializerPreparation` 读出具体失败原因和 Yosys 日志路径。`reportPath` 中保留每条轨迹以及完整的准备过程。

#### 按协议有效位核对载荷

在 `formal.replay.outputGuards` 中把有有效条件的载荷端口映射到形式顶层的一位输出。例如，`"outputGuards": {"out_data": "out_valid", "out_last": "out_valid"}`。同一采样步中，求解器与原生仿真的有效位均为 1 时比较载荷。均为 0 时跳过载荷比较。已知的有效位差异会计为失配。有效位含 X/Z 或有效载荷含未知位时，回放可报告 `inconclusive`，以首个未决记录和原始端口值为准。断言和覆盖事件仍按各自在仿真中的实际条件判定。

`observationsPath` 的 `guardStates` 同时记录求解值、实测值与比较状态，`pins` 和 VCD 保存原始采样。`outputGuardChecks` 按载荷端口和采样步统计有效、无效、有效位不一致和未知次数，并记录无效载荷位数与有效载荷中的未知位数。MCP 简报的 `replay.outputGuards` 给出映射，从 `replay.firstIssue` 查看未决原因和对应的仿真证据。省略映射时，按普通端口比较。

AXI-Stream 的载荷在 `TVALID=1` 时有意义，比较包括 `TREADY=0` 的背压拍。独立计分板在 `TVALID` 与 `TREADY` 均为 1 的边沿记录传输。[双引擎回归](../scripts/rtl-check/tests/formal-replay-output-guards.ps1) · [ZipCPU 的背压稳定性属性](https://github.com/ZipCPU/wb2axip/blob/2e8d3bc2d26ddc33d1881022a2a2b9d3f0c16b9b/bench/formal/faxis_master.v#L125-L159) · [cocotbext-axi 的传输采样](https://github.com/alexforencich/cocotbext-axi/blob/264319c17f0869e4d0efb15ad0e6d74e3bef453c/cocotbext/axi/axis.py#L695-L716) · [VHDLwhiz 的握手课程 2:55](https://www.youtube.com/watch?v=apFhyphecxM&t=175s)

#### 按掩码核对有效字节

当形式顶层输出 32 位 `out_data` 和 4 位 `out_keep` 时，可在 `formal.replay` 配置逐字节比较。

```json
{
  "dut": "axis_word",
  "outputGuards": {"out_data": "out_valid", "out_keep": "out_valid", "out_last": "out_valid"},
  "outputMasks": {"out_data": {"mask": "out_keep", "bitsPerLane": 8}}
}
```

数据宽度须等于掩码宽度乘以 `bitsPerLane`。掩码最低有效位对应数据最低有效字段，支持升序和带偏移的 packed 端口。数据和掩码可以一起省略 `outputGuards`，表示每个采样步都核对掩码。配置了标量有效位时，两者须使用同一个有效位。端口方向或展开宽度错误在 `replay.reason=invalid_output_mask` 中诊断。

读取 `observationsPath` 中 `maskStates.<载荷>` 的 `solver`、`actual` 和 `comparedLanes`。这些位按有效位从高到低排列。两个掩码位均为 1 的字段参加载荷比对。两个掩码位均为 0 的字段在 `pins` 和 VCD 保留原始值。已知的掩码差异直接计为失配。有效拍上的掩码含 X/Z 时用 `firstUnknownMask` 定位，已选字段含 X/Z 时用 `firstUnknownMaskedPayload` 定位。`outputMaskChecks` 跨载荷端口和采样步统计字段数与数据位数。`lane` 从最低有效字段按 0 起算，`maskBit` 和 `declaredBit` 是原 RTL 位号。

例如 `out_valid=1`、`out_ready=0`、双方 `out_keep=0011` 时，求解值 `0000B2A1` 和实测 `D4D3B2A1` 的低两字节一致。高两字节仍显示在波形，改错低字节会在当拍报出。断言与覆盖条件按原表达式采样。[逐字节回归](../scripts/rtl-check/tests/formal-replay-output-masks.ps1) · [cocotbext-axi 的字节筛选](https://github.com/alexforencich/cocotbext-axi/blob/264319c17f0869e4d0efb15ad0e6d74e3bef453c/cocotbext/axi/axis.py#L127-L142) · [Through Iris 的 TKEEP 课程 3:56](https://www.youtube.com/watch?v=g1XrurRgI2E&t=236s)

默认每条见证独立编译、仿真。若希望多个属性观察同一次实际运行，在 `formal.replay` 内设置 `"reuseStimuli": true`。只有本次证明中快照一致、每一步所有驱动位及步数完全相同的见证可共用回放。`nativeRuns` 统计启动的原生回放作业（包括编译失败），`reusedTraces` 统计借用既有采样的见证。相同 `executionId` 指向同一份仿真日志、VCD 和 GTKWave 视图。每条见证仍保存自己的求解输入输出、属性使能、命中时刻及对照结果。需要每条见证各自运行随机模型时，沿用默认设置。SymbiYosys 也分别记录属性结果及其关联的轨迹文件。[SymbiYosys 属性与轨迹关联](https://github.com/YosysHQ/sby/blob/b21f778333efc1e7c33fe22b56d43f87e4f759d4/sbysrc/sby_engine_smtbmc.py#L247-L277)

两位 BCD 加法练习中，`99 + 00 + 1` 同时检查低两位归零和百位进位，两项报告指向同一条波形。`09 + 01` 单独验证个位向十位进位。用 `rtl-evaluate.ps1 -Mode check -Manifest ./rtl-check/examples/evaluation/bcd-add.json -ReuseControls` 校准三种进位故障，独立测试台穷举 20,000 组合法输入。可对照上游 6502 十进制 ADC 的累加器与进位标志，以及课程 14:34 处的逐位加 6 规则。[练习配置](../scripts/rtl-check/examples/evaluation/bcd-add/rtlcheck.json) · [整数参考测试台](../scripts/rtl-check/examples/evaluation/bcd-add/bcd_exhaustive_tb.sv) · [floooh/chips 源码](https://github.com/floooh/chips/blob/7ef8776f637a6424ac615da64de6b968b06de791/chips/m6502.h#L430-L456) · [Neso Academy 课程](https://www.youtube.com/watch?v=9O7OJi7RCLQ&t=874s)

8 位二进制 ALU 练习检查两条独立的标志规则。`7F + 00 + 1 = 80` 的有符号溢出为 1、进位为 0，`FF + 01 = 00` 的溢出为 0、进位为 1。减法按照 `a - b - (1 - carry_in)` 计算，输出进位为 1 表示无借位。独立测试台穷举 262,144 种输入，以整数运算判断溢出。练习 DUT 的输出在组合逻辑稳定后读取。与 Arlet 的 6502 ALU 对照时，其 `RDY=1` 的上升沿锁存结果，`RDY=0` 时继续检查上一次锁存值。课程 8:51 起说明了两补码加法中同号操作数的溢出判据。[练习清单](../scripts/rtl-check/examples/evaluation/alu-flags.json) · [独立测试台](../scripts/rtl-check/examples/evaluation/alu-flags/alu_exhaustive_tb.sv) · [Arlet ALU 的结果寄存器与标志](https://github.com/Arlet/verilog-6502/blob/e930327ffecc5062bfce70bbcfba2bbfa6de6e4c/ALU.v#L94-L106) · [Neso Academy 溢出课程](https://www.youtube.com/watch?v=7towQUO9aZI&t=531s)

宽总线反例先读短控制量。修复提示的 `pins` 是原生仿真的实测值，`encodedPins` 是同一次采样的宽引脚。求解侧分别使用 `inputs`、`outputs` 和对应的 `encodedInputs`、`encodedOutputs`。按 `width` 从最高有效位解码。`runs` 的每对 `[count,bit]` 表示重复次数和值，十六进制中的 `x` 或 `z` 表示该组全为同一种未知态，首组按实际位宽去掉左端填充。`pinsOmitted` 表示纯文本引脚表有省略，只有 `pinsOmittedCount` 才统计两种表示均未收录的引脚。完整实测值在 `observationsPath`。宽端口的 `firstDifference` 或 `firstUnknown` 保留 32 位局部对照，`offsetFromMsb` 从最左边的 0 起算。原始声明为 `[4117:17]` 时，位置 4080 是第 37 位。声明为 `[-10:4090]` 时，位置 47 才是第 37 位。旧报告缺少声明范围时，按位序与完整值核对。[Yosys 对端口起点和方向的记录](https://github.com/YosysHQ/yosys/blob/b4c586fd37d0ec61bb38fc1a85fd6a2fde48fcd1/backends/json/json.cc#L397-L411)

512 路字节选择练习将 4,096 位数据和 512 位字节选通按同一地址切片。独立测试台遍历 512 个地址、256 种选中字节、两种选通和两种使能，共 524,288 组，另查被选数据包含 X/Z 以及禁用时的输出。HDLBits 原题从 1,024 位中选择一组四位数据，课程 7:03 处演示可变起点切片。开源 AXI-Lite 写适配器在宽转窄时同时移动数据和字节选通，可用各自完成握手的地址和数据核对具体通道。[练习与三种故障](../scripts/rtl-check/examples/evaluation/byte-lane.json) · [独立测试台](../scripts/rtl-check/examples/evaluation/byte-lane/byte_lane_matrix_tb.sv) · [HDLBits 原题](https://hdlbits.01xz.net/wiki/Mux256to1v) · [WhiteBrackets 多路选择器课程](https://www.youtube.com/watch?v=Qqp_Nz_gzXw&t=423s) · [verilog-axi 的宽转窄写入](https://github.com/alexforencich/verilog-axi/blob/516bd5dadc3365b7f9e225d2af8fe0b8d804fe53/rtl/axil_adapter_wr.v#L254-L286)

在该适配器的 4,096 位转 8 位练习配置中，Icarus 可直接运行上游源码。ModelSim 10.7 在展开期间也检查未选中的扩宽分支，并在第 214–215 行遇到零次复制和反向位选。可以先用 Yosys 按同样参数展开上游适配器，再用 ModelSim 将其与原始选择器 RTL 对照，并记录所用展开脚本和网表摘要。[上游扩宽与缩宽分支](https://github.com/alexforencich/verilog-axi/blob/516bd5dadc3365b7f9e225d2af8fe0b8d804fe53/rtl/axil_adapter_wr.v#L189-L218)

原生端口同时含有确定值与 X/Z 时，`literal` 给出带位宽的 Verilog 拼接式。例如 `{4'ha,4'b00z1,4'hf}` 保留中间半字节的高阻位，求解器和原生采样各自编码。在报告里看到 `pinsOmittedCount` 时，仍应到 `observationsPath` 查未收录的端口。已有旧报告也可以直接打开当次采样。

八路双向 GPIO 练习分别设置每个引脚的使能、推挽或开漏模式以及外部驱动。公开测试台按 `===`/`!==` 的四态语义检查线网上的 `pad` 与回读的 `rx`。无上下拉时，18 ns 的开漏输出为 `Z0Z00Z0Z`，30 ns 两个等强驱动器在首尾位方向相反，得到 `X010010X`，36 ns 混合模式得到 `Z1Z10110`。独立测试台为每对相邻引脚遍历 32×32 个状态组合，共 8,192 组，每组检查全部八路。OpenTitan 的通用引脚模块展示了开漏模式如何撤销高电平输出的驱动。iCE40 的 `SB_IO` 仿真模型提供组合输出使能和引脚输入采样。Nandland 课程 8:54 起用真值表解释驱动使能与高阻态。这些 X/Z 是四态数字仿真的解析结果。[练习清单](../scripts/rtl-check/examples/evaluation/gpio-pads.json) · [独立引脚测试台](../scripts/rtl-check/examples/evaluation/gpio-pads/gpio_pad_matrix_tb.sv) · [OpenTitan 开漏使能](https://github.com/lowRISC/opentitan/blob/76306153bb5f623af86f25928396a7b881703449/hw/ip/prim_generic/rtl/prim_pad_wrapper.sv#L81-L98) · [Yosys 的 iCE40 I/O 原语模型](https://github.com/YosysHQ/yosys/blob/b4c586fd37d0ec61bb38fc1a85fd6a2fde48fcd1/techlibs/ice40/cells_sim.v#L62-L88) · [Nandland 课程](https://www.youtube.com/watch?v=NyODT5psPOQ&t=534s)

**从已有报告读取修复提示**

有一份失败的 `check` 报告时，可直接查看 `initial.formal.failureSamples` 和 `initial.formal.replay.traces[]`。如需复核送入修复提示的确切节选，下面的 PowerShell 从该次运行的基线快照读取配置和源文件，在本地生成 `formalContext`。设 `$toolkit` 为 `rtl-check` 目录，`$reportPath` 为本次的 `summary.json`，`$repairFile` 为待修 RTL 的项目相对路径。可以在仅有形式测试台的工程中使用。

```powershell
. (Join-Path $toolkit 'lib/Check.ps1')
. (Join-Path $toolkit 'lib/Repair.ps1')
$r = Get-Content -LiteralPath $reportPath -Raw | ConvertFrom-Json -AsHashtable
$baseline = Join-Path $r.runDirectory 'baseline'
$config = Join-Path $baseline ([IO.Path]::GetFileName($r.configPath))
$project = Read-RtlProject $config
$targets = @(Get-RtlRepairTargets $project $repairFile)
$check = $r.initial
$prompt = New-RtlRepairPrompt $project $targets $baseline $check.diagnostic $check.firstError $null $check['waveform'] $check
$payload = $prompt.Split([char]10)[-1] | ConvertFrom-Json -AsHashtable
$payload.formalContext | ConvertTo-Json -Depth 12
```

遇到 `diverged`，分别读 `endpoint.event` 和已知的端口偏差。某条断言在求解和仿真中可以同时失败，而总线上另一个已知位与见证不符。`firstUnknown` 标出从最高有效位扫描到的首个 X/Z，`firstDifference` 标出首个已知不等位，两者可以出现在同一个采样步。

属性监视器从只读形式测试台单独展开，保留比较与逻辑运算符，并按 Verilog 的仿真语义处理 `if` 和普通 `case` 的未定输入。例如首拍的未复位寄存器 `q=x`，`q == q` 得到 `x`，`q === q` 得到 `1`。普通相等比较若先经过综合优化，会提前变成常量。`firstUnknownTarget` 给出目标第一次无法确定的采样步、皮秒时刻、使能和条件，`firstUnknownAssumption` 标识当时依赖未定值的假设。逐步观察和证据提取可用 `tests/formal-four-state.ps1` 对照原始 HDL 在两个仿真器中的结果。[Yosys 相等比较的化简规则](https://github.com/YosysHQ/yosys/blob/b4c586fd37d0ec61bb38fc1a85fd6a2fde48fcd1/passes/opt/opt_expr.cc#L1208-L1239)

除了指定 DUT，`replay.nativeLeaves` 列出从项目 `sources` 直接链接的普通叶模块及源位置。仿真器实际执行这些模块，能区分从第 0 时刻就保持为 `X` 的信号和稍后才变为 `X` 的信号。前一种情况可使普通 `always @*` 过程一直等候输入变化，而 `always_comb` 在启动时会求值一次。形式测试台自身的属性按采样步解释。需要核对仅存在于形式测试台内部的事件调度时，使用同一首次驱动的原始仿真测试台取证。[双仿真器冷启动回归](../scripts/rtl-check/tests/formal-four-state.ps1)

只有监视器在原步骤触发、活跃假设均成立且已知端口位一致，回放才标为 `reproduced`。复位前的输出可以含有 `x` 或 `z`，`unknownBits` 记录这种比较次数。已知差异、假设违反或目标在别的步骤命中标为 `diverged`。若目标事件或假设无法确定，或选定模块内部的属性无法在测试台观察，标为 `inconclusive`。通过且无见证的检查记录 `skipped`。本功能沿用有界检查支持的组合逻辑与单上升沿时钟范围。

CRC-8 练习采用高位优先、多项式 `0x07`、初值零。公开测试核对 ASCII 字符串 `123456789` 的结果 `0xF4`。独立计分板用多项式长除法生成查找表，枚举 65,536 个双字节组合，覆盖启动与收数同拍、空拍保持及复位。两个具名覆盖分别要求重新开始一包和空拍后继续收数。运行 `rtl-evaluate.ps1 -Mode check -Manifest ./rtl-check/examples/evaluation/crc8-stream.json -ReuseControls` 可校准三种实际 RTL 故障。[只读形式测试台](../scripts/rtl-check/examples/evaluation/crc8-stream/crc_formal.sv) · [独立计分板](../scripts/rtl-check/examples/evaluation/crc8-stream/crc_matrix_tb.sv) · [Ben Eater 的 CRC 长除法演示](https://www.youtube.com/watch?v=izG7qT0EpBw&t=1377s) · [verilog-lfsr 的并行更新实现](https://github.com/alexforencich/verilog-lfsr/blob/c1f86d036745935f3812ec6ddc7821c70ef4c9de/rtl/lfsr.v#L90-L100)

扩展海明码练习从 4 位数据生成 8 位偶校验码字，最高位到最低位的布局为 `p1 p2 d3 p4 d2 d1 d0 p0`。三个位置校验给出综合症，整字奇偶校验可区分单错和双错。独立计分板对每个数据遍历全部 8 个单错和 28 个双错位置组合，合计覆盖全部 256 种接收字节。故障清单包含漏报整体校验位单错、翻转位置镜像、双错泄漏数据。证明的信道假设是每字最多两位翻转。数据寄存器首次接收前未规定初值，检查复位时应先看有效与错误标志。[配置与规格](../scripts/rtl-check/examples/evaluation/hamming84/rtlcheck.json) · [独立计分板](../scripts/rtl-check/examples/evaluation/hamming84/hamming_matrix_tb.sv) · [3Blue1Brown 的整体奇偶校验示例](https://www.youtube.com/watch?v=X8jsijhllIA&t=917s) · [liquid-dsp 编解码表](https://github.com/jgaeddert/liquid-dsp/blob/edae350e2973d706620608c7aeee7a91ca792219/src/fec/src/fec_hamming84.c#L32-L70)

### 用具名 cover 取得场景见证

在只读形式测试台中写具名即时 `cover`。求解器在 `formal.depth` 范围内，为每个覆盖点单独寻找满足假设、使能和条件在同一步成立的执行。将验收需要的场景列入 `requiredCovers`，名称与展开后模型的覆盖标签大小写一致。例如单级寄存缓冲的配置如下。[完整配置](../scripts/rtl-check/examples/evaluation/elastic/initiative-formal.json) · [属性与覆盖点](../scripts/rtl-check/examples/evaluation/elastic/initiative_formal.sv)

```json
"formal": {
  "top": "initiative_formal",
  "sources": ["initiative_formal.sv"],
  "clock": "clk",
  "depth": 7,
  "requiredCovers": ["valid_before_ready", "delivery_after_two_stalls"]
}
```

在 `initial.formal.covers[]` 按 `id` 取证。每项记录源码位置和 `reached`。命中时，`witnessStep` 是这条见证首次命中的采样步，`vcdPath`、`witnessPath` 和 `stepsPath` 分别指向原生 VCD、同次求解的 WaveJSON 及截至该步的顶层端口值。每个覆盖点可有独立的输入序列。打开 VCD 可用 `gtkwave "<vcdPath>"`。采样步没有纳秒单位，求解器也未最小化轨迹长度。[SBY 对 cover 见证的说明](https://github.com/YosysHQ/sby/blob/b21f778333efc1e7c33fe22b56d43f87e4f759d4/docs/source/verilog.rst#L48-L59)

若要判断所有合法执行中某场景最早可以出现在哪一拍，在 `formal` 内加上 `"earliestCovers": ["delivery_after_two_stalls"]`。每次查询保留完整的 `depth` 和所有假设，仅改变允许观察命中的时间窗。后续周期的假设有时会排除原本在短轨迹中可行的输入，因此提前截断求解会给出偏早的答案。结果以第 1 拍为起点。若 `earliest.status=verified` 且 `step=k`，检查 `provedThroughStep=k-1` 和一条在原证明模型第 k 拍命中的见证。k 大于 1 时，在 `prefixProof.log` 内找到 `prefixProof.query` 对应的区段，核对该属性的前缀不可达证明。同一日志可能包含多个覆盖点的求解输出。`earliestCoverSearch` 还保存原模型与诊断模型的摘要。开启原生回放后，`witnessSource` 标明实际使用的见证，`observationsPath` 给出模拟器采样时刻。修复提示的 `formalContext.samplePhase` 区分组合稳定值和上升沿前的值。`nativeReplay.trace.observations` 最多携带失败步及前一步的实测时刻、引脚和断言状态。宽引脚的编码和位序见上文“宽总线反例”。查询失败会记录 `inconclusive`，回放可继续使用原见证；`unreached` 只覆盖报告中的深度和假设。[Yosys 逐拍加入假设](https://github.com/YosysHQ/yosys/blob/b4c586fd37d0ec61bb38fc1a85fd6a2fde48fcd1/passes/sat/sat.cc#L257-L263) · [Yosys 汇总各拍证明条件](https://github.com/YosysHQ/yosys/blob/b4c586fd37d0ec61bb38fc1a85fd6a2fde48fcd1/passes/sat/sat.cc#L1660-L1678)

三拍消抖练习的 `sample` 已经同步，滤波器在连续三个相反样本后更新电平。旁路时输出直接跟随输入，内部继续采样。第 1 拍复位，在第 2、3、4 拍采到高电平后，第 5 拍沿前首次可观察到已滤波的高电平。在本例的 10 ns 回放时钟上对应 45 ns。随后连续三个低样本，第 8 拍沿前可观察到释放，对应 75 ns。同一规则也检验旁路期间连续采高后立即重新启用。独立测试台穷举六拍内输入与使能的 4,096 种历史，每拍在驱动后和上升沿后各检查一次。练习分别植入提前更新、抖动后保留累计次数、旁路时冻结历史三个故障。OpenTitan 的 `prim_filter` 提供三点窗口参考，本练习在时钟沿执行复位。Nandland 的课程从开关触点反复通断讲到用时钟计数确定稳定时间。[练习清单](../scripts/rtl-check/examples/evaluation/debounce.json) · [只读形式参考](../scripts/rtl-check/examples/evaluation/debounce/debounce_formal.sv) · [独立仿真](../scripts/rtl-check/examples/evaluation/debounce/debounce_history_tb.sv) · [OpenTitan 滤波器](https://github.com/lowRISC/opentitan/blob/76306153bb5f623af86f25928396a7b881703449/hw/ip/prim/rtl/prim_filter.sv#L46-L70) · [Nandland 消抖课程](https://www.youtube.com/watch?v=plGDQDyLDR0&t=249s)

未命中的普通覆盖点仅记入报告。必需场景在给定深度和假设下没有见证时，工具返回 `required_cover_not_reached` 并列出名称，修复流程可据此检查约束和深度。同时存在真实断言反例时，报告保留 `assertion_failed` 和反例。没有可行输入序列时报告 `inconsistent_assumptions`。仅含覆盖点的测试台须显式指定必需场景，结果标记为 `coverOnly`，断言数为零。

握手练习中，发送端接受一个字后，单级寄存器应在下一拍呈现对应的 `valid`、数据与帧尾。一个接收端会定时变为就绪，另一个等看到 `valid` 才拉高 `ready`，第三个在整个观察窗保持背压。后者的正确结果是接受一个输入、持续呈现、完成零次交付。两条覆盖分别举证下游尚未就绪时已有有效字，以及连续两次背压后的一次交付。规格不同的流水线需用自己的呈现时限。开源 FIFO 的读出逻辑会在输出流水线有空位时取已有数据；课程 11:37 起讲解发送端发起传输与保持有效信号。[上游 FIFO 的读出条件](https://github.com/alexforencich/verilog-axis/blob/48ff7a7e2ef782cf778d47910cf85835c64b1bce/rtl/axis_fifo.v#L390-L398) · [Nexus VLSI 握手课程](https://www.youtube.com/watch?v=ENty2kvrCjM&t=697s)

## 可选板级引脚核对

在 `synthesis` 中加入 `board`，引用板卡工程的 QSF 或引脚分配片段。QSF 里的器件系列和型号如有声明，必须与 `synthesis.family` 和 `synthesis.device` 一致。

```json
"board": {
  "qsf": "board/board.qsf",
  "requireAllPins": true
}
```

工具读取逐行声明的引脚位置、全局和按端口指定的 I/O 标准，以及支持的配置脚复用、未用引脚、测量边沿、温度和种子设置。带 Tcl 控制流的项目可先用 Quartus 导出引脚分配。设计源码、仿真模型和 SDC 继续由各自的配置字段指定。QSF 与其他输入共同做快照，原设计和候选使用同一份板级分配。

Fitter 通过后，工具把引脚总数与详细端口表交叉核对，再逐项核对物理位置、分配来源和实际 I/O 标准。默认要求每个物理端口都有明确的位置和 I/O 标准。支持某些引脚由 Fitter 分配的项目可以将 `requireAllPins` 设为 `false`，报告会显示已核对数量和覆盖状态。启用 `timing` 时，板级检查通过后才运行 TimeQuest。

查看 `fit.board` 中的通过状态、实际端口表和差异，`fit.pinReportPath` 指向 Quartus 原始引脚报告。`complete` 表示引脚位置与 I/O 标准的覆盖情况，`unusedQsfSettings` 列出导入范围之外的设置名。板级差异会交给 Codex，写回前会复核原始 QSF。实物电压、接线和电气行为需要在板上验收。

## 可选布局布线与 TimeQuest

在已有的 `synthesis` 对象内加入下方的 `timing` 配置。SDC 路径相对于配置文件所在目录，本例要求 TimeQuest 实际分析名为 `clk`、周期 20 ns 的时钟。

```json
"timing": {
  "sdcFiles": ["constraints/top.sdc"],
  "clocks": { "clk": 20 },
  "minSetupSlackNs": 0,
  "minHoldSlackNs": 0,
  "requireFullyConstrained": true,
  "maxLogicElements": 200
}
```

工具从 `quartus_map` 所在目录找到 `quartus_fit` 和 `quartus_sta`。综合通过后按顺序运行两者。每个声明的时钟都需要在报告中找到相符的名称、周期，以及各工作角的 setup 和 hold 结果。setup 和 hold 的最小裕量分别默认为 0 ns，TimeQuest 报告的其他时序检查也须有非负裕量。默认还要求未约束路径检查通过。有意只验证已约束路径时，可显式设置 `requireFullyConstrained` 为 `false`，报告仍会记录覆盖状态。`maxLogicElements` 可省略，启用后以 Fitter 实际报告的逻辑单元数判定。`failOnWarnings` 也适用于这两个阶段，例如可将 TimeQuest 跳过非 SDC 命令的 `332145` 告警设为阻断项。

报告中的 `fit` 保留资源用量和 Fitter 日志，`timing` 保留实际读取的 SDC、时钟、约束覆盖、各工作角的裕量、关键路径起止节点和原始 TimeQuest 报告。工具交叉核对时序摘要和详细报告，将输出统一为三位小数的纳秒。资源、时钟和裕量违例会提供给 Codex。SDC 与其他输入一起做快照，修复只能改配置指定的 RTL，写回前会复核约束文件。

这组检查使用生成的 QSF 和指定的器件。需要固定物理引脚及 I/O 标准时，配置 `synthesis.board`。文本报告解析已在 Quartus II 13.0.1 Web Edition 验证。

### Gray 总线布线后的位间偏斜

异步 FIFO 用同步器把读写指针送到对方时钟域。源指针到接收域第一级寄存器之间，每位走不同的物理连线。DigiKey 课程在 11:42 展示两个指针同步方向。`verilog-axis` 的 Vivado 实现分别为单条路径的最大时延和总线位间偏斜设置约束。两项限值都应按具体器件与时钟要求选择。[DigiKey 课程 11:42](https://www.youtube.com/watch?v=dXU1py-Od1g&t=702s) · [开源 FIFO 的布线约束](https://github.com/alexforencich/verilog-axis/blob/48ff7a7e2ef782cf778d47910cf85835c64b1bce/syn/vivado/axis_async_fifo.tcl#L69-L83)

三位练习使用 Cyclone IV E 和 5 ns 的示例偏斜上限。在 `synthesis.timing.busSkew` 的每个条目中指定 `id`、`launchClock`、`latchClock`、`maxSkewNs` 及 `lanes`。每位的 `from` 和 `to` 填入当前拟合报告里的完整寄存器名，包含位号与层级。更换器件或重新拟合后，如果名称变化，应从新报告核实该位的驱动和首级捕获节点。SDC 继续由工程提供。[可运行配置](../scripts/rtl-check/examples/evaluation/gray-pointer/quartus-skew.json) · [练习用 SDC](../scripts/rtl-check/examples/evaluation/gray-pointer/quartus-skew.sdc)

```powershell
$config = Join-Path $toolkit 'examples/evaluation/gray-pointer/quartus-skew.json'
pwsh -NoProfile -File (Join-Path $toolkit 'rtl-check.ps1') check -Config $config -TimeoutSeconds 60 -Json
```

配置后，工具用同一个 Fitter 数据库重读工程 SDC，按工作角生成 `report_max_skew` 详细报告。检查每一位的源、目的和两端时钟同时出现在同一约束的最早与最晚到达路径表中。结果在 `initial.timing.busSkew.checks`，每行的 `reportPath` 指向原生报告。`requiredSkewNs`、`actualSkewNs` 和 `slackNs` 属于该行选中的原生约束，以 0.001 ns 精度显示。正裕量有时只覆盖总线的一部分。

| 每个工作角的 `reason` | 判读 |
| --- | --- |
| `covered` | 同一条有效约束覆盖所有声明位，实测偏斜及约束上限都满足配置。 |
| `not_analyzed` / `missing_lanes` | 原生报告为空，或单条约束缺位。查看 `missingLanes`、寄存器复制和时钟例外；两条覆盖不同位的约束分别核对。 |
| `weak_constraint` | 实测值满足目标，SDC 允许的偏斜仍大于配置上限。 |
| `skew_violation` / `broader_constraint_violation` | 前者有本总线的超限证据。后者的最坏值来自范围更大或路径列表达到报告上限的约束，需从原始路径对定位具体位。 |

本机 Quartus II 13.0.1 的同一份三位布线中，在慢速 85 °C 工作角将上限由 5 ns 调至 0.05 ns，原生偏斜均为 0.305 ns，裕量从 4.695 ns 变为 −0.255 ns。只约束其中两位时裕量为 4.719 ns。用异步时钟组切断这组路径后，原生报告显示 `Nothing to report.`，进程仍成功退出。其他版本和器件须以各自的原生报告为准。寄存器级仿真、单条路径的最大时延和器件的亚稳态可靠性各有独立的验收依据。

### 逐时钟时序裕量

Quartus TimeQuest 和 Pango PDS 的 `synthesis.timing.clocks` 中，每个时钟可用数字指定周期，也可用对象指定 `periodNs` 及可选的 setup 或 hold 裕量门槛。各值使用纳秒，门槛须为非负数。

```json
"clocks": {
  "src_clk": 20,
  "dst_clk": { "periodNs": 30, "minSetupSlackNs": 12, "minHoldSlackNs": 0 }
},
"minSetupSlackNs": 2,
"minHoldSlackNs": 0.1
```

每项 setup 或 hold 检查使用全局门槛和该捕获时钟门槛中的较大值。上例对 `src_clk` 要求 2 ns setup 裕量，对 `dst_clk` 要求 12 ns，两个时钟都要求 0.1 ns hold 裕量。总负裕量和其他已有时序检查继续按厂商报告判定。

在 `initial.timing.checks` 核对各工作角的 `slackNs` 和 `requiredSlackNs`，在 `violations` 查看低于门槛的检查。TimeQuest 在详细报告有对应路径时，将同一时钟、工作角和裕量的起止节点放在该违例的 `worstPath` 中。PDS 报告时钟对；配置局部门槛时，每个工作角都需要有对应类型的捕获路径。

测试台在发现错误时调用 `$fatal(1, ...)`。所有断言通过后打印成功标记，再结束仿真。默认成功标记是 `RTL_CHECK_PASS`，已有的自检测试台可用 `passMarker` 配置它自己的完整成功行。

```systemverilog
if (actual !== expected)
    $fatal(1, "cycle=%0d expected=%0h actual=%0h", cycle, expected, actual);

// 全部检查完成后
$display("RTL_CHECK_PASS");
$finish;
```

## 可选盘古 PDS 检查

将 PDS 安装目录下的 `bin` 加入当前会话的 PATH，或在 `synthesis.executable` 中指定 `pds_shell` 的完整路径。用 `synthesis.engine` 选择 `pango`。此前的 Quartus 配置继续使用默认引擎。

```json
{
  "engine": "pango",
  "top": "mes50hp_blink",
  "family": "Logos",
  "device": "PGL50H",
  "package": "FBG484",
  "speedGrade": "-6",
  "fdc": "mes50hp.fdc",
  "board": { "requireAllPins": true },
  "timing": { "clocks": { "board_clk": 20 }, "minSetupSlackNs": 0, "minHoldSlackNs": 0 }
}
```

上面是 `synthesis` 对象。工具用设计源文件和固定约束副本生成 PDS 工程，使用 ADS 综合。配置 `board` 或 `timing` 后还会执行器件映射和布局布线，两者都需要 `fdc`。综合专用宏可在设计包含的头文件中定义，并将该头文件列入 `supportFiles`。可用 `synthesis.failOnWarnings` 指定要阻断的 PDS 告警编号，例如 `["ConstraintEditor-4019"]`。

- `board` 核对布局布线报告中的端口、引脚、I/O 标准和 VCCIO。FDC 中每个受查端口须用字面量的 `PAP_IO_LOC`、`PAP_IO_STANDARD` 和 `PAP_IO_VCCIO` 约束。默认要求每个实际端口都有相应约束。可以显式设 `requireAllPins: false`，让工具只比较已列出的端口。
- `timing` 从 PDS 的布线后时序报告核对时钟名称、周期、实际时钟负载和来源，以及快、慢角的 setup 和 hold 余量。周期和余量单位为 ns，两个余量门槛默认均为 0。验收范围是报告中受约束的时序路径。PDS 的原生告警继续保存在报告中。单独为捕获时钟指定门槛时，使用「逐时钟时序裕量」的对象写法。
- MES50HP 样例使用 50 MHz 时钟 `P20`、KEY1 `K18` 和 LED1 `B2`。本机验证使用 PDS 2022.2-SP6.4。使用手册对应板型的 FDC 接入其他设计。

```powershell
$pangoCases = './rtl-check/examples/evaluation/pango.json'
pwsh -NoProfile -File ./rtl-check/rtl-evaluate.ps1 -Manifest $pangoCases -Mode check
```

该验收同时运行正确样例和多出无约束端口的版本。故障版本预期通过仿真和原生布线，然后在板级检查失败。PDS 的同次运行共享数据库，超时上限为所请求的原生动作数乘以 `-TimeoutSeconds`。

### 盘古按模块验收 DRM 用量

在 PDS 配置的 `synthesis` 下加入 `ramBlocks`。`DRM` 使用布局布线报告的原生用量单位，范围可含小数。`byEntity` 使用从顶层到实例的完整路径，各层用 `/` 连接，并保留大小写。模块用量包含子层次。

```json
"ramBlocks": {
  "DRM": {
    "min": 0.5,
    "max": 0.5,
    "byEntity": {
      "drm_pair/preferred/u_bank": {"min": 0.5, "max": 0.5},
      "drm_pair/auxiliary/u_bank": {"max": 0}
    }
  }
}
```

在 PGL50H 上，原生 `V_DRM9K` 使用 0.5 个 DRM 单位，两个 9K 原语可占用同一物理位置的不同半块。一个 `V_DRM18K` 使用整个位置。`fit.ramBlocks.counts.DRM` 保留整片用量和容量，`byEntity` 保留模块用量、行号和原始行，`primitiveCounts` 和 `physicalSites` 分别记录原语实例数和实际位置数。`placements` 给出原语名、位置、半块编号和端口参数。检查器逐层用网表占用量核对报告，并保留两份产物的 SHA-256。[样例配置](../scripts/rtl-check/examples/evaluation/pango-drm-banks/rtlcheck.json) · [回归](../scripts/rtl-check/tests/pango-drm.ps1)

整片用量超限时，检查器返回 `ram_block_limit`。指定实例超限时返回 `ram_entity_limit`。若报告缺少精确层次路径，返回 `ram_entity_missing`。布线产物无法核对或两个原语占用同一半块时返回 `unrecognized_ram_blocks`。只配置资源检查时，PDS 也会导出同次布线网表作为证据。

样例用同步读模板推断两路存储，把写入旁路放在辅助通道的存储外。两路互换后，配置只检查总量时仍可通过功能验证，按实例检查会拦住错放。470 ns 的原断言对同地址读写分别检查旧值 `0x1234` 和新值 `0xBEEF`。570 ns 的原断言核对仅写入期间两路输出保持。独立测试遍历 1,024 组读写地址并检查 32 次保持。[归属故障练习](../scripts/rtl-check/examples/evaluation/pango-drm.json) · [独立测试台](../scripts/rtl-check/examples/evaluation/pango-drm-banks/drm_validation_tb.sv)

Yosys 的综合文档列出同步 RAM 的读优先和写优先模板。DigiKey 的课程演示 Verilog 块 RAM 推断，VHDLwhiz 的课程演示存储宽度和深度怎样决定原语数量。[Yosys 内存推断](https://github.com/YosysHQ/yosys/blob/a6893422070da115bc19b0ff1c9efe5367f29088/docs/source/using_yosys/synthesis/memory.rst) · [DigiKey 块 RAM 课程](https://www.youtube.com/watch?v=CJVMFjonx_s) · [VHDLwhiz 原语数量课程](https://www.youtube.com/watch?v=tT7q7nAoNyI)

### 盘古按实际位置验收 DRM

用 `synthesis.ramBlocks.DRM.physicalSites` 设置去重后的位置数范围。`min` 和 `max` 使用整数。可同时设置报告中的 DRM 用量范围。以下配置要求 1.0 DRM，并且这些资源占用一个物理位置。

```json
"ramBlocks": {
  "DRM": {"min": 1, "max": 1, "physicalSites": {"max": 1}}
}
```

在 PGL50H 上，两个 9K 原语各使用 0.5 单位。同一个字节写 RAM 在自由布线时将它们放在同一位置。为两路添加不同位置的放置属性后，整片用量仍为 1.0 DRM，实际位置数变为 2。检查器返回 `ram_site_limit`，并在 `fit.ramBlocks.violations` 中标为 `physicalSites`。从 `placements` 查每个位置和网表行号。超出器件容量的最少位置要求返回 `ram_site_capacity`。[字节写样例配置](../scripts/rtl-check/examples/evaluation/ram-blocks/pango.json) · [归属与推断练习](../scripts/rtl-check/examples/evaluation/pango-byte-bank.json)

盘古样例把两个字节拆成可独立推断的 8 位数组，共用 Quartus 样例的原测试台和 4,352 次独立检查。PDS 的合并数组在添加块 RAM 推断属性后仍可能映射到分布式 RAM。Quartus 实测将合并数组放到一个 M9K，拆分数组使用两个 M9K。这个练习对照各厂商实际布线结果，并检查 56 ns 的读写同址旧值与 66 ns 的更新值。[项目回归](../scripts/rtl-check/tests/pango-drm-sites.ps1) · [Project X-Ray 的 BRAM tile 数据](https://github.com/f4pga/prjxray-db/blob/master/artix7/tile_type_BRAM_L.json) · [AMD Pblock 布局课程](https://www.youtube.com/watch?v=tedHyDt5O20)

### 盘古按模块验收 APM 用量

在 PDS 配置的 `synthesis` 下加入 `dspBlocks`。`DSP` 采用布局布线报告 `Use of APM` 的用量单位，范围可含小数。`byEntity` 的键由顶层到实例逐级用 `/` 连接，按原始大小写填写。每行包含该实例及其子层次的用量。

```json
"dspBlocks": {
  "DSP": {
    "min": 0.5,
    "max": 0.5,
    "byEntity": {
      "scale_pair/preferred/u_round": {"min": 0.5, "max": 0.5},
      "scale_pair/auxiliary/u_round": {"max": 0}
    }
  }
}
```

`fit.dspBlocks.counts` 取自完整的布线后资源表，`byEntity` 保留模块用量和原始行，`placements` 将网表的 `V_APM_E1` 等原语关联到具体层次和位置。`reportSha256` 和 `netlistSha256` 对应本次使用的两份产物。一个窄定点乘法在 PGL50H 上实测用 0.5 个 APM 单位并放置一个 SIMD 原语。一个 16 位乘法实测用 1 个单位并放置一个原语。配置 `dspBlocks` 即会导出布局布线证据。整片用量超限返回 `dsp_block_limit`，指定实例超限返回 `dsp_entity_limit`。缺少精确模块名时报告 `dsp_entity_missing`，无法绑定报告与网表时报告 `unrecognized_dsp_blocks`。[样例配置](../scripts/rtl-check/examples/evaluation/pango-apm-rounding/rtlcheck.json) · [回归](../scripts/rtl-check/tests/pango-apm.ps1)

双路 Q1.7 样例保留完整 16 位乘积，再执行中点向偶数舍入和饱和。把唯一 APM 从优先通道移到辅助通道，整片用量仍为 0.5，两路算术仍可通过相同的原测试台。按层次验收可拦截这个故障。345 ns 的公开断言对 `-7×64` 和 `5×64` 的定点编码分别检查 `-4` 与 `2`。独立测试对两路遍历全部 65,536 组操作数，并核对使能保持与复位。[归属故障练习](../scripts/rtl-check/examples/evaluation/pango-apm.json) · [独立测试台](../scripts/rtl-check/examples/evaluation/pango-apm-rounding/round_validation_tb.sv)

ZipCPU 的 FIR 例程保留有符号乘积，再进行位宽处理。中点向偶数舍入的说明可以配合补码乘法课程检查正负两侧的测试场景。[FIR 源码](https://github.com/ZipCPU/dspfilters/blob/16d7dc3b23af167759693da9caff7c7111805873/rtl/firtap.v) · [舍入说明](https://zipcpu.com/dsp/2017/07/22/rounding.html) · [补码定点课程](https://www.youtube.com/watch?v=i8jhkhBtXMU)

### 盘古时钟到输出延迟

在 `synthesis.timing` 中添加输出延迟限值。用 `clocks` 中的精确时钟名和字面量端口名定位路径。总线可逐位指定，例如 `data[3]`。每条限值至少提供 `maxNs` 或 `minNs`，单位为 ns，两者同时配置时下限须小于或等于上限。

```json
{
  "clocks": {"board_clk": 20},
  "clockToOutput": [
    {"clock": "board_clk", "port": "led", "maxNs": 13.4, "minNs": 0}
  ]
}
```

启用后，PDS 在同次布局布线后执行 `report_timing -report_io_datasheet`。检查器读取 `Output Ports Clock-to-out` 表，对每条配置的限值核对快、慢两角，并处理报告中的长时钟名和总线位换行。参考边沿以原报告为准。完整结果在 `initial.timing.clockToOutput`，其中 `checks` 保留实测值、限值和报告行号，`reportSha256` 对应 `initial.timing.reportPath`。MCP 摘要提供首条超限或缺测和原报告位置。

已测值超限时报告 `clock_to_output_violation`，Codex 可按报告里的端口、工作角和边沿检查 RTL 输出路径。所需的测值缺失时返回 `clock_to_output_unmeasured`，此时查原生报告的时钟、端口和角覆盖。外部接收器的 setup/hold 预算通过 SDC 的 `set_output_delay -max/-min` 表达。SDF 回放验证原测试台在实际采样时刻看见的数据。[OpenSTA 的外部输出延迟约束](https://github.com/The-OpenROAD-Project/OpenSTA/blob/master/sdc/Sdc.tcl#L3334-L3361) [Altera 的路径与到达时间课程](https://www.youtube.com/watch?v=6D-w8mOttnE&t=257s)

MES50HP 的 3 位计数器在 PDS 2022.2-SP6.4 的实际布线中报告以下值。

| 工作角 | Max Clk to port（ns） | Min Clk to port（ns） |
| --- | ---: | ---: |
| 慢角 | 13.004 | 11.317 |
| 快角 | 9.321 | 8.136 |

练习增加 LED 的奇偶编码和输出解码。18 次公开 RTL 断言通过后，慢角最大延迟达到 13.714 ns，超过 13.4 ns。评测先跑正确对照，再以相同测试台、板卡和限值跑故障版。[MES50HP 配置](../scripts/rtl-check/examples/evaluation/mes50hp/pango-io.json) [输出路径练习](../scripts/rtl-check/examples/evaluation/pango-io.json) [PDS 回归](../scripts/rtl-check/tests/pango-io.ps1)

```powershell
$pangoOutputCases = './rtl-check/examples/evaluation/pango-io.json'
pwsh -NoProfile -File ./rtl-check/rtl-evaluate.ps1 -Manifest $pangoOutputCases -Mode check
```

#### 静态时序失败后的诊断回放

在 Quartus、Pango 或 Gowin 配置中启用 `synthesis.timing`，将 `synthesis.netlistSimulation.timingAnnotation` 设为 `"sdf"`。把 `replayOnTimingFailure` 设为 `true` 后，已测的时序裕量、输出延迟、输出偏斜、外部 I/O 裕量或输入建立与保持超限会触发同次布线的原公开用例回放。报告的阻塞阶段仍是 `timing`。在 `netlist.diagnosticOnly` 为真时，查看每个时序角或延迟档的原断言、SDF 摘要和 GTKWave 打开命令。缺测、无效时序报告以及未开启诊断时的时序超限会在原阶段结束。

字节 RAM 练习在 FDC 中同时约束输入和输出。40 ns 周期减去外部输出延迟 25 ns，留给 FPGA 的窗口为 15 ns。检查器另保留 0.45 ns 余量，并检查 16 位数据总线的 14.55 ns 上界。公开时序用例驱动全 1 和全 0，检查同址读写的旧值，也检查输出的上升和下降。用 `clockToOutput.violations` 确定原生报告的端口和工作角，用同一角的回放查看测试台实际检查的数据。

在 PDS 2022.2-SP6.4 的 PGL50H 布线中，自动布局使用一个 DRM 位置，`rd_data[2]` 的慢角上界为 14.690 ns。诊断中的两角断言通过，静态限值仍阻塞独立验收。拆到两个已验证的位置后，慢角最坏值降至 14.449 ns，两角断言、原独立测试和波形验收通过。保留原周期及测试输入，按实际测量调整 RTL 放置。[配置](../scripts/rtl-check/examples/evaluation/ram-blocks/pango-timing.json) · [回归](../scripts/rtl-check/tests/pango-timing-replay.ps1)

练习参考了 OpenSTA 的外部输出延迟定义和 Lattice 的时序报告解读课程。布线数值来自盘古器件的原生报告。[OpenSTA 约束源码](https://github.com/The-OpenROAD-Project/OpenSTA/blob/master/sdc/Sdc.tcl#L3334-L3361) · [Lattice 时序报告课程](https://www.youtube.com/watch?v=4AgHzMsRkTk&t=965s)

高云的同一选项沿用 `sdfSelections`。在已验证的 GW1NR-9C I/O 练习中，`tx[3]` 的要求和到达时刻分别为 13 ns 和 12.282 ns，建立裕量为 0.718 ns，低于所需的 1 ns。最小和典型延迟档通过，最大延迟档在 83 ns 的原断言中读到 `1`，预期为 `3`。所有档复用同一网表和 SDF 摘要，主报告仍定位超限的物理输出路径。[高云配置](../scripts/rtl-check/examples/evaluation/gowin-io-pipe/rtlcheck.json) · [回归](../scripts/rtl-check/tests/gowin-io-slack.ps1)

在 MCP 的 SDF 诊断中，先看 `initial.timing` 的原生超限记录，再从 `selectionRuns` 或 `cornerRuns` 读取回放。原断言的 `firstError.inputFile`、`line` 和采样时刻随报告返回。这个练习的静态路径记录指向 `tx[3]`。在 83 ns 的原断言中，实测 `1` 与预期 `3` 相差 `tx[1]` 一位。从波形核对实际变化的位，再结合原生路径定位时钟和输出逻辑。

可用 Apicula 的 Tang Nano 9K 示例核对开源高云流程的器件和布线命令。时序术语可对照 Altera 的 Timing Analyzer 入门课程。本练习的裕量和回注证据来自 Gowin EDA 与 ModelSim。[Apicula 示例](https://github.com/YosysHQ/apicula) · [Altera 时序术语课程](https://www.youtube.com/watch?v=HMAqjjCuDEI&t=176s)

### 盘古输出总线偏斜

在 `synthesis.timing.outputBusSkew` 列出需要一起到达的输出。每组指定唯一的 `id`、已声明的 `clock`、`rising` 或 `falling` 参考沿、至少两个不同的 `ports` 和纳秒上限 `maxSkewNs`。端口名按原生报告精确匹配。

```json
{
  "clocks": {"board_clk": 20},
  "outputBusSkew": [
    {"id": "led", "clock": "board_clk", "clockEdge": "rising",
     "ports": ["led[0]", "led[1]", "led[2]"], "maxSkewNs": 1.87}
  ]
}
```

PDS 在本次布线完成后导出 `Output Ports Clock-to-out`。对每个工作角，检查器把该参考沿上各端口的最早和最晚到达值配对，在两条不同输出间取最大的 `最晚 - 最早`，作为偏斜的保守上界。板外传播和接收器的 setup/hold 在系统时序约束中建模。源同步接口还需要核对输出数据与转发时钟的相位。[RGMII 的输出数据与转发时钟](https://github.com/alexforencich/verilog-ethernet/blob/master/rtl/rgmii_phy_if.v) [I/O 时钟与源同步课程 1:30](https://www.youtube.com/watch?v=VOM5V3NeX_c&t=90s)

`initial.timing.outputBusSkew.checks` 保存各位到达范围和决定上界的一对端口。用 `earliest.line`、`latest.line` 和 `reportSha256` 核对原生报告。测值超限返回 `output_bus_skew_violation`。任一所需端口、边沿或工作角的成对数据缺失或不明确时返回 `output_bus_skew_unmeasured`。

MES50HP 样例使用 LED1–LED3。PDS 2022.2-SP6.4 的直出版本慢角上界是 `10.992 - 9.222 = 1.770 ns`。为最高位增加编码和解码后，慢角变为 `12.307 - 10.331 = 1.976 ns`，超出 1.87 ns 限值。编码版的公开功能断言和每路 13 ns 延迟限值均通过。恢复寄存器直出后，SDF 回放和独立复位验收通过。[MES50HP 引脚表](https://github.com/WUSONGYUAN2110/MES50HP_PGL50H_AI_Template/blob/main/doc/mes50hp_pinout.csv) [样例配置](../scripts/rtl-check/examples/evaluation/pango-led-bus/rtlcheck.json) [偏斜故障练习](../scripts/rtl-check/examples/evaluation/pango-output-skew.json) [回归](../scripts/rtl-check/tests/pango-output-skew.ps1)

## 修复如何执行

1. 工具复制配置所列输入，按顺序执行主测试、公开回归和已配置的硬件检查。
2. 若基线失败，工具将诊断与副本里的 RTL、规格、测试台文本交给只读模式的 `codex exec`。当 Icarus 给出项目源码中的文件和行号时，提示会补上该行附近的代码，包含行号位置。Codex 返回带文件路径的精确文本替换。
3. 工具在候选副本应用整组修改，用与基线相同的检查顺序复测，并将新的诊断用于下一轮。有任一编辑越出修复范围或匹配失败时，整组提案被拒绝。重复候选跳过 EDA 检查，Codex 明确返回空编辑列表时停止。
4. 所有主流程检查通过后，工具运行配置中指定的独立验收。其测试台与失败详情留在本地报告。验收失败时结束本次修复，供人工查看失败用例。
5. 所有已配置的测试通过后，报告给出这一组候选文件的位置。使用 `-Apply` 时，工具检查源文件、规格、约束和所有测试输入与基线一致，再写回修改过的源文件。捕获到中途写回失败时，工具尝试回滚已替换的文件，恢复失败会在报告里给出原文件备份路径。

`check`、`repair` 和 `apply` 都会在所有主流程检查通过后运行已配置的独立验收。

如果新候选退回到先前已经通过的阶段，工具会保留该候选与失败日志，并从上一版继续。例如原本已经进入综合，新候选却在仿真阶段失败。报告的 `baseRound` 表示本轮改的是哪一版，`0` 指原始基线。被淘汰的候选标为 `regressed`。

`-MaxAttempts` 默认为 3，`-TimeoutSeconds` 为每个 EDA 子进程的超时，默认 15 秒。`-CodexTimeoutSeconds` 默认 240 秒。可用 `-Model` 指定 Codex 模型。修复调用使用 Codex CLI 自带的默认配置与现有登录。当输入较大时，工具会给文本加截断标记并优先提供修复目标、规格和测试台。

要为本次修复使用闪电模式（Fast），可运行 `pwsh -NoProfile -File $tool repair -Config $config -Model $model -Fast -Json`，其中 `$model` 是所选模型名。批处理和评测在 `-Mode repair` 下也支持 `-Fast`。修复子进程通过 `-c service_tier="priority"` 逐轮请求该档位。完整报告的 `requestedServiceTier` 记录请求值，`attempts[].codex.arguments` 记录实际调用参数，`attempts[].codex.elapsedMs` 记录该子进程耗时。基线已经通过时，报告的 `attempts` 为空。

多文件写回逐文件替换。遇到强制终止或系统重启，可用运行目录下的 `baseline/` 对照恢复。

## 写回已通过的预览

```powershell
pwsh -NoProfile -File ./rtl-check/rtl-check.ps1 apply -Config $config -PreviewReport $previewReport
```

`$config` 指向预览时使用的配置，`$previewReport` 指向预览运行目录中的 `summary.json`。预览时指定了 `-RepairFile` 的项目，写回时使用相同参数。工具检查候选文件和项目输入的 SHA-256 摘要，使用原来的检查配置复检候选，通过后写回。该过程的模型调用数为零。项目输入或候选内容变动会阻止写回。旧版报告可重新生成预览以补齐摘要。

## 输出和退出码

每次运行在配置目录下的 `.rtlcheck/` 中保存一个独立记录。可用 `-OutDir` 指定输出根目录。

- `summary.json` 记录基线、修复轮次和独立验收的结果及日志路径。`firstError` 保留工具首条可识别错误，以及可解析的文件和行号。`stopReason` 会注明独立验收失败、Codex 返回空编辑列表或已用尽尝试次数。
- `candidateFiles` 列出通过全部已配置测试的修改文件、候选路径和 SHA-256 摘要。单文件结果也可从 `candidatePath` 读取。`apply` 的报告用 `previewReport` 关联原预览，并在 `initial` 记录对候选的复检。
- `00-initial/` 中是基线编译与仿真的 stdout、stderr。`01-repair/` 等目录另含 Codex 日志、`proposal.json` 和候选文件。
- 各轮的 `regressions/` 保存已运行的公开回归日志。配置回归或独立验收时，修复轮次的 `context/` 保存提供给 Codex 的公开输入和配置副本。完整配置与验收专用设置供检查流程使用。
- `validation/` 保存独立验收的编译和仿真日志。使用具名数组时，各次运行位于按顺序编号的用例目录。
- 每阶段的 `waveform/` 和 `synthesis/` 保存已启用的回放、综合、布局布线及静态时序报告。
- `baseline/` 保存本次运行的输入副本，可用于重现或恢复原始 RTL。

`-Json` 将同一份 JSON 打印到 stdout，便于 Codex 或脚本消费。退出码 `0` 表示检查通过或候选通过回归，`1` 表示检查失败或修复用尽轮次，`2` 表示配置、工具调用或写回失败。JSON 的 `applied` 表示原文件是否写回。

使用厂商 IP 时，RTL 功能仿真需要所选模拟器可读的模型，综合需要目标工具可读的设计源文件。

## 批量评测

把案例写入一个清单。`config` 相对于清单所在目录，`id` 用于在报告中定位案例。已有单文件项目可在案例上填写 `repairFile`，也可在各项目配置的 `repairFiles` 中维护修复范围。

```json
{
  "cases": [
    {"id": "counter", "config": "counter/rtlcheck.json", "repairFile": "counter.sv"},
    {"id": "fifo", "config": "fifo/rtlcheck.json"}
  ]
}
```

```powershell
pwsh -NoProfile -File ./rtl-check/rtl-batch.ps1 -Manifest ./cases.json
pwsh -NoProfile -File ./rtl-check/rtl-batch.ps1 -Manifest ./cases.json -Parallelism 3
pwsh -NoProfile -File ./rtl-check/rtl-batch.ps1 -Manifest ./cases.json -Mode repair -MaxAttempts 3 -Json
```

默认模式只运行检查。`-Mode repair` 在每个案例的同一份输入快照上记录基线和修复结果，并保存通过测试的候选供审查。报告目录默认为清单旁的 `.rtlcheck-batch/`，也可通过 `-OutDir` 指定。

`check` 可用 `-Parallelism` 同时检查不同工程，范围为 1 至 8，默认为 1。各案例使用独立运行目录，结果按清单顺序汇总。`repair` 按清单顺序调用 Codex。

汇总报告统计基线有结论的案例数、基线通过数、最终通过数、成功修复数、修复轮次、模型调用次数和耗时。模型调用次数按工具尝试执行 Codex 的次数计。每个案例附带详细报告及日志路径，`baselineStage` 和 `baselineFailedRegression` 记录基线到达的阶段和失败的公开回归。所有已配置的检查共同决定是否通过。单个案例的工具错误计入 `errors`，其余案例继续执行。

所有案例通过时退出码为 `0`。有未通过的案例时为 `1`。清单、配置或工具错误优先返回 `2`。

### 批量检查中的 YoWASP 缓存

使用 `yowasp-yosys` 启动检查时，同一路径的缓存版本探测由跨进程锁协调。每个检查进程第一次用该缓存和该启动器时执行 `-V`。随后运行原来的形式、等价或 CDC 脚本。同一安装的两项用例可共用准备好的缓存，实际求解可同时进行。显式设置的 `YOWASP_CACHE_DIR` 决定缓存位置。等待与版本探测也计入该次 Yosys 命令的超时。[YoWASP 缓存写入实现](https://github.com/YoWASP/runtime-py/blob/231fbaffee9b5bc27355759228266da72ed9596c/yowasp_runtime/__init__.py#L99-L119)

形式准备报告的 `prepare.yowaspCache` 记录有效目录、`waitMs` 和状态。`checked` 的 `probe` 有版本探测的原始输出，`reused` 表示本次检查已验证同一缓存。`lock_timeout` 对应尚未启动的工具进程，初始化本身失败时保留 `-V` 的日志。缓存问题属于工具错误，原断言结果由实际的 Yosys 作业给出。运行 `tests/axis-frame-length.ps1 -Yowasp <启动器路径>` 会从空缓存并行检查两种帧长位宽，并用日志核对实际冷编译次数。

## 用正确对照验证修复闭环

本地验收集保留每个案例的正确设计，并按清单生成故障副本。`portable.json` 使用 Icarus。`full.json` 还覆盖 ModelSim、Quartus 综合、引脚分配和 TimeQuest。完整验收集需要可用的 `vsim`、`quartus_map`、`quartus_fit` 和 `quartus_sta`。本机硬件用例使用 Cyclone IV E 和 Quartus II 13.0.1。

```powershell
$cases = './rtl-check/examples/evaluation/full.json'
pwsh -NoProfile -File ./rtl-check/rtl-evaluate.ps1 -Manifest $cases -Mode check -Parallelism 3 -OutDir ./tmp/rtl-eval
pwsh -NoProfile -File ./rtl-check/rtl-evaluate.ps1 -Manifest $cases -Mode repair -MaxAttempts 3 -OutDir ./tmp/rtl-eval
```

默认模式是 `check`，只校准。每个正确版本必须通过，注入的故障必须在指定阶段被检出。每个检查进程先校验输入快照的 SHA-256 摘要，再运行 EDA。任一对照或故障偏离预期，本次测量会在模型调用前停止。

`-Parallelism` 设置校准阶段的并行度。随后进入修复时，模型调用仍按案例逐个执行。

同一个可复现的工程有多种故障时，加 `-ReuseControls` 可减少正确对照的运行次数。工具在同一次评测中按原项目配置路径和实际输入快照 SHA-256 匹配对照。每个故障保留自己的运行、快照检查和诊断报告。可在 `check`、`repair` 或 `testbench` 模式使用。

从其他目录运行时，将 `$toolkit` 设为本机 `rtl-check` 目录的绝对路径。安装 Skill 后，该目录位于 Skill 的 `scripts/` 内。以下命令只选择 APB 练习的两个故障，共用一次正确对照。

```powershell
$tool = Join-Path $toolkit 'rtl-evaluate.ps1'
$manifest = Join-Path $toolkit 'examples/evaluation/apb.json'
pwsh -NoProfile -File $tool -Manifest $manifest -CaseId 'completes-before-pready,drops-peripheral-error' -Mode check -Parallelism 3 -ReuseControls -OutDir ./tmp/rtl-apb
```

`controlRuns` 和 `controlReuses` 记录提交检查的对照数及后续案例复用的次数。`controlsPassed` 仍按案例计数。复用时 `controlReusedFrom` 指向首次运行对照的案例，`control.reportPath` 指向实际运行报告。共享对照失败时，其关联案例的测量都缺少有效对照。默认每个案例单独运行对照。[APB 故障清单](../scripts/rtl-check/examples/evaluation/apb.json)

检查某个故障时，用 `faultSnapshotMatched` 或对照 `faultInputSha256` 与 `fault.reportPath` 中的 `inputSha256` 确认实际输入。给定公开回归失败时，在底层报告的 `initial.regressions[].check.simulate` 查看对应套件的命令和原始日志。

`repair` 先完成全部校准，再对相同的故障输入执行正常预览修复。只有通过原有检查并留下候选文件的用例才计为修复成功。独立验收单独发现的故障用于验证验收保护，预期结果是拒绝候选且模型调用数为零。报告分别统计修复成功数、验收保护通过数、修复轮次和模型调用尝试数。这组可读的本地样例用于测量指定工具链上的修复和验收效果。

每个案例的 `config` 指向清单目录内的正确项目。`mutations` 用 `path`、`before`、`after` 指定设计源码的精确替换。`failure.stage` 指定应拦截故障的阶段，还可用 `regression`、`reason`、`code` 或 `messageContains` 核对具体诊断。修复模式使用正确项目配置的 `repairFiles` 授权范围。结果保存到运行目录的 `summary.json`，其中关联了所有底层报告和快照。

仿真阶段的 `messageContains` 匹配首条仿真错误消息。仿真提前结束等情况使用工具给出的失败原因，完整输出仍可从底层报告的日志路径查看。需要绑定到原断言时，在 `simulate`、`regression`、`netlist` 或 `validation` 的故障预期里指定 `assertion.file`，路径相对于案例的项目配置，可用 `line` 约束行号。工具同时核对实际错误来自该用例声明的测试台并有仿真时刻。[FIFO 故障清单](../scripts/rtl-check/examples/evaluation/queue.json)

当预期由某个具名独立用例检出时，设置 `failure.stage` 为 `validation`，并用 `failure.validation` 填该用例的 ID。按 `cases[].observedFailure.stage` 和 `cases[].observedFailure.validation` 核对实际拦截阶段与用例。测试台测量模式在 `cases[].detection.validation` 给出检出的独立用例。评测退出码 0 表示校准结果与预期一致。各故障副本的实际检查证据在 `cases[].fault.reportPath`。

```json
"failure": {
  "stage": "regression",
  "regression": "full-turnover",
  "messageContains": "ready mismatch depth=4 scenario=full turnover",
  "assertion": { "file": "queue_tb.sv", "line": 37 }
}
```

从 `cases[].observedFailure.assertion` 读取实际文件、行号和仿真时刻。匹配失败会阻止 `check` 通过或 `repair` 进入修复阶段。Icarus 的 `simulationTime` 保留日志中的原生刻度，`simulationTimescale` 来自本次运行的编译产物。235 个 `10ps` 刻度与 2350 个 `1ps` 刻度都对应 2.35 ns。每刻度为一个标准单位时可直接读取 `simulationTimeUnit`。测试台的 `$timeformat` 可以改变自定义消息中的显示格式，VVP 编译产物给出原生断言计时值的刻度。[混合时间精度回归](../scripts/rtl-check/tests/icarus-timebase.ps1) · [Icarus 原生断言输出](https://github.com/steveicarus/iverilog/blob/master/vpi/sys_display.c#L2269-L2275)

`-Mode testbench` 在每个由仿真断言检出的组合中写入 `cases[].detection.assertion`。用其中的层级和原生时刻在 `fault.reportPath` 对应的日志与波形查到同一检查。终端结果也会显示已知的时间单位或刻度。`detection.validation` 给出触发断言的独立用例名。[AHB-Lite 检出矩阵](../scripts/rtl-check/examples/evaluation/ahb-phases.json)

## 测量测试台能检出的故障

`testbench` 模式在隔离副本里分别运行正确设计和改动后的设计，使用项目配置的原测试台、回归和独立验收。清单只需指定 `id`、`config` 和 `mutations`。工具按实际执行结果记录首个拦截环节，模型调用数为零。[计数器测量清单](../scripts/rtl-check/examples/evaluation/testbench-audit.json)

```powershell
pwsh -NoProfile -File ./rtl-check/rtl-evaluate.ps1 -Mode testbench -Manifest ./rtl-check/examples/evaluation/testbench-audit.json -Parallelism 3 -OutDir ./tmp/rtl-testbench
```

报告中 `detectionCounts` 按案例计数。每项的 `detection` 记录结果、测试套件、阶段和可定位的文件行号，`fault.reportPath` 指向底层仿真报告。

| 结果 | 实际观察 |
| --- | --- |
| `public_detected` | 主测试台或具名公开回归在仿真中报错，能定位到声明的测试台文件、行号和仿真时刻 |
| `validation_only` | 公开检查通过，独立验收测试台在仿真中报错 |
| `survived` | 改动通过了配置的全部检查，且至少一套自检仿真实际运行。需用区分性输入或等价性验证进一步判读 |
| `compile_rejected` / `hardware_rejected` | 编译或展开诊断、综合、布局布线、时序检查或功能网表仿真拦下了改动 |
| `formal_rejected` | 有界形式断言有实际反例 |
| `inconclusive` | 对照失败、输入快照不符、超时、初始化数据读取失败、只有编译证据，或仿真失败无法定位到声明的测试台。`reason` 记录原因 |

退出码 `0` 和状态 `completed` 表示本次测量完成，其中可以包含 `survived`。存在无法判定的案例时退出码为 `1`，配置或工具出错时为 `2`。

计数器清单用两组测试检查同一处改动。它让 `count` 到达 `127` 后，即使 `en=0` 也会在下一拍继续加一。原有测试通过。增加一个公开回归，在 `127` 时撤销使能，正确设计会保持 `127`，改动版会输出 `128`。这个输入能证实原测试在该场景漏检。[额外的公开回归](../scripts/rtl-check/examples/evaluation/counter/counter_hold_tb.sv)

### 用同一份故障比较测试组合

在评测清单顶层声明 `testbenchProfiles`，用 `-Mode testbench` 运行。每个故障只注入一次，所有组合共用那一对正确与故障输入。源配置、RTL 和测试台可以设为只读，变异写入运行目录中的副本。组合可以选择原配置的公开回归和独立验收。可选的布尔字段 `cdc` 默认沿用原有结构检查，`true` 要求原配置已有 CDC 约束，`false` 只在当前测试组合中关闭它。主测试台、其余硬件检查以及各套件的展开参数和种子沿用冻结配置。用 `-CaseId` 选择原清单中的故障。运行 `-Mode check` 或 `-Mode repair` 时仍使用完整工程配置。

```json
"testbenchProfiles": [
  {"id":"wiring","regressions":[],"validation":false},
  {"id":"distance","regressions":["source-distance"],"validation":false},
  {"id":"decoded","regressions":["source-code"],"validation":false},
  {"id":"independent","regressions":[],"validation":["histories"]}
]
```

省略 `regressions`、`validation` 或填 `true` 时，保留对应的全部原有套件。`false` 或空数组关闭该组，名称数组按原配置的声明顺序选取具名套件。旧版对象格式的独立验收可以整组开关。若波形导出指定的公开回归已被排除，该格的 `omittedWaveformRegression` 记录其名称。功能网表等硬件检查依赖的套件仍须满足原配置要求。

`profileComparison.rows` 按故障列出各组合结果，`profiles[].detectionCounts` 统计各组合的检出来源。每格的 `profileSuites` 记录选中的测试台，`controlRtlMatched`、`faultRtlMatched` 说明两次实际运行的 RTL 是否与该行的快照相符。用 `cases[].control.reportPath` 和 `fault.reportPath` 打开原报告。正确对照本身失败的组合记为 `inconclusive`。这里的 `metrics.totalCases` 统计实际运行的组合格数，故障数另见 `profileComparison.mutationCount`。

#### 异步 FIFO 的 Gray 指针

此题使用三位源指针、两级逐位同步器和共同的低有效异步复位。四种组合都配置了复位、首次前进和保持的公开冒烟测试，以及三条同步链的结构检查。若公开回归先失败，该格止于回归。要核对同一份 RTL 的实际连线，打开同一行中已经执行 CDC 的运行报告。下表列出各组合最先检出故障的位置。运行此题需要 Icarus 和可执行的 Yosys。[工程配置](../scripts/rtl-check/examples/evaluation/gray-pointer/rtlcheck.json) · [五项变异与组合](../scripts/rtl-check/examples/evaluation/gray-pointer.json)

| 注入的故障 | 冒烟与结构 | 加源端位变化距离 | 加源端标准编码序列 | 加独立历史验收 |
| --- | --- | --- | --- | --- |
| 直接传递二进制指针 | 未检出 | 公开回归 | 公开回归 | 独立验收 |
| 交换源 Gray 码高两位 | 未检出 | 未检出 | 公开回归 | 独立验收 |
| 从 7 回绕时输出停留 | 未检出 | 公开回归 | 公开回归 | 独立验收 |
| 指针为 3 时忽略保持 | 未检出 | 公开回归 | 公开回归 | 独立验收 |
| 接收端两条数据线交叉 | 结构检查 | 结构检查 | 结构检查 | 结构检查 |

```powershell
$toolkit = (Resolve-Path ./rtl-check).Path
$measure = Join-Path $toolkit 'rtl-evaluate.ps1'
$manifest = Join-Path $toolkit 'examples/evaluation/gray-pointer.json'
pwsh -NoProfile -File $measure -Manifest $manifest -Mode testbench -ReuseControls -Parallelism 3 -Json
pwsh -NoProfile -File $measure -Manifest $manifest -Mode repair -CaseId permuted-gray-code -Json
```

在源端从 1 前进到 2 时，标准码为 `001 → 011`。高两位互换的错误码为 `001 → 101`，同样只改变一位。公开回归将 Gray 解码成二进制，独立验收使用单独列出的八项标准编码表。目的时钟较慢时，两次可见输出可以从 `000` 跳到 `011`。独立验收逐个目的边沿核对前一次捕获值，并检查 16 次源、目的上升沿重合时的采样顺序。物理总线位间偏斜和器件级亚稳态需由目标实现的时序、布局证据评估。[独立计分板](../scripts/rtl-check/examples/evaluation/gray-pointer/gray_histories_tb.sv) · [异步 FIFO 写指针实现](https://github.com/dpretet/async_fifo/blob/606b27ebf9e3c754205d5b6b044c027cd2e84f14/rtl/wptr_full.v#L32-L39) · [OpenTitan 源时钟断言](https://github.com/lowRISC/opentitan/blob/dab51fc10c997945f90be5c9632ae402441e67c6/hw/ip/prim/rtl/prim_fifo_async.sv#L292-L296) · [异步 FIFO 课程 5:11](https://www.youtube.com/watch?v=78thKVhcp-M&t=311s)

#### 异步 FIFO 的满空标志和数据顺序

这道四字深度练习要求按本域标志接受读写，在最后一个空位被写入时置满，在最后一个数据被读走时置空。各域用本次接受后的本地指针与边沿前可见的远端二级同步指针计算标志。三位二进制指针相差四个地址时，格雷编码的高两位均取反，因此满标志必须比较这两位。从本域第一次采到新的远端指针起数，两级同步寄存器传递该值，第三个本域边沿更新本域标志。[标志与同步器 RTL](../scripts/rtl-check/examples/evaluation/async-fifo-flags/async_fifo4.sv) · [异步 FIFO 满比较实现](https://github.com/dpretet/async_fifo/blob/606b27ebf9e3c754205d5b6b044c027cd2e84f14/rtl/wptr_full.v#L38-L50) · [空比较实现](https://github.com/dpretet/async_fifo/blob/606b27ebf9e3c754205d5b6b044c027cd2e84f14/rtl/rptr_empty.v#L37-L47) · [满空标志课程 13:05](https://www.youtube.com/watch?v=0LVHPRmi88c&t=785s)

`async-fifo-flags.json` 用同一组故障比较单字回环、四字边界回归和独立队列计分板。三种组合都配置两方向各三条同步链。仅翻转一个 Gray 位、用当前本地指针生成满或空信号、满时写坏旧数据，这四种错误都能完成单字回环。四字边界逐拍检出它们，并检出首级同步值提前解除空标志。单字回环组合可以从网表定位这条首级分支。最后一个故障在第 5 次读数据时才出现，独立计分板实际检出 `expected=6d actual=c4`。它覆盖 32 组时钟与请求历史、3600 次检查，包括同刻两域上升沿和数百次读写地址回绕。[六项变异与组合](../scripts/rtl-check/examples/evaluation/async-fifo-flags.json) · [独立队列计分板](../scripts/rtl-check/examples/evaluation/async-fifo-flags/flags_model_tb.sv)

```powershell
$toolkit = (Resolve-Path ./rtl-check).Path
$manifest = Join-Path $toolkit 'examples/evaluation/async-fifo-flags.json'
$waveConfig = Join-Path $toolkit 'examples/evaluation/async-fifo-flags/waveform.json'
pwsh -NoProfile -File (Join-Path $toolkit 'rtl-evaluate.ps1') -Manifest $manifest -Mode testbench -ReuseControls -Json
pwsh -NoProfile -File (Join-Path $toolkit 'rtl-check.ps1') check -Config $waveConfig -Json
```

波形配置用 Icarus 复跑公开 `flag-waves` 用例。读域采样在 16、19、22 ns，`rempty` 为 `1、1、0`。写域采样在 28、31、34 ns，`wfull` 也为 `1、1、0`。从 `stimulus.md` 对照原断言与实际采样时间，从 `waveformAcceptance.openCommand` 打开 GTKWave。时刻属于此确定性测试台，工程中的标志契约应按实际同步级数和寄存方式核对。[GTKWave 样例配置](../scripts/rtl-check/examples/evaluation/async-fifo-flags/waveform.json)

单独练习写满保护时，选择 `-CaseId overwrites-while-full`。测试台写满四个槽位，再提出携带 `ff` 的额外写请求。读回时若出现 `drain[1] expected=11 actual=ff`，检查存储器写使能是否和写指针共用“本拍接受写入”的条件。开源 FIFO 在写时钟沿同时检查写使能与满标志，课程在 12:21 演示了写满后继续送入数据的用例。[存储器写使能](https://github.com/dpretet/async_fifo/blob/606b27ebf9e3c754205d5b6b044c027cd2e84f14/rtl/fifomem.v#L26-L32) · [DigiKey FIFO 演示 12:21](https://www.youtube.com/watch?v=dXU1py-Od1g&t=741s)

#### 异步 FIFO 的同时读写

在满队列上同时提出读写，写域应拒写，读域仍可取走队首。在空队列上同时提出读写，写域可以写入，读域要等本域的空标志解除后才能接受读取。先从各域边沿前的标志判断本次传输是否成立，再按读口规格决定何时检查输出。Nandland 在课程 9:19 讲解读使能与空标志，15:56 介绍首字直通选项。[读使能与空标志](https://www.youtube.com/watch?v=Nr8q5VW-mXI&t=559s) · [首字直通](https://www.youtube.com/watch?v=Nr8q5VW-mXI&t=956s)

本题的读口在未接受读取时保持上一次的输出。作为对照，`dpretet/async_fifo` 的读指针只在有效读时推进，读数据却直接连接当前地址的存储单元。OpenTitan 还提供空时屏蔽数据的配置。移植这组练习时，可以保留对接受次数和数据顺序的检查，输出保持断言则要与目标接口一致。[本题规格](../scripts/rtl-check/examples/evaluation/async-fifo-flags/spec.txt) · [读指针](https://github.com/dpretet/async_fifo/blob/606b27ebf9e3c754205d5b6b044c027cd2e84f14/rtl/rptr_empty.v#L38-L41) · [读数据端口](https://github.com/dpretet/async_fifo/blob/606b27ebf9e3c754205d5b6b044c027cd2e84f14/rtl/fifomem.v#L26-L34) · [OpenTitan 空时输出](https://github.com/lowRISC/opentitan/blob/dab51fc10c997945f90be5c9632ae402441e67c6/hw/ip/prim/rtl/prim_fifo_async.sv#L201-L214)

| 测试安排 | 满时错误写入 | 空时错误更新读输出 |
| --- | --- | --- |
| 读写上升沿重合，空读时旧槽与上次输出都是 `A4` | 漏检 | 漏检 |
| 写沿先到，读沿后到 | 队首应为 `11`，读到 `EE` | 应保持 `A4`，提前出现 `E7` |
| 读沿先到，写沿后到，旧槽为 `A4` | 漏检 | 漏检 |
| 读写上升沿重合，仅将旧槽值改成 `31` | 漏检 | 应保持 `A4`，读到旧槽值 `31` |
| 独立队列测试的 32 种时钟历史 | 检出 | 检出 |

表中数据按十六进制表示。满时同沿，行为 RTL 的非阻塞写在本次读取采到旧队首后才生效，此时消费者已经取走队首。把拒绝的写安排在读沿之前即可从公开输出看见破坏。空时先用四次合法读取把地址绕回已知槽位，再区分槽内旧值、上次读值和即将写入的新值。目标器件上双端口 RAM 的同址读写值需要根据所用原语、IP 配置及时钟关系另外核对。[公开测试台](../scripts/rtl-check/examples/evaluation/async-fifo-flags/fifo_collision_tb.sv) · [两项故障与五种测试组合](../scripts/rtl-check/examples/evaluation/async-fifo-collisions.json)

```powershell
$toolkit = (Resolve-Path ./rtl-check).Path
$manifest = Join-Path $toolkit 'examples/evaluation/async-fifo-collisions.json'
pwsh -NoProfile -File (Join-Path $toolkit 'rtl-evaluate.ps1') -Manifest $manifest -Mode testbench -ReuseControls -Json
$config = Join-Path $toolkit 'examples/evaluation/async-fifo-flags/collisions.json'
pwsh -NoProfile -File (Join-Path $toolkit 'rtl-check.ps1') check -Config $config -Json
```

健康对照的 `write-first` 波形在 20 ns 读到队首 `0x11`，61 ns 在被拒绝的读操作后保持 `0xA4`，70 ns 第一次合法取到 `0xE7`。回放保留 `+WRITE_FIRST`，以公开测试台的请求驱动事件和原断言事件分别定位驱动与采样。打开报告的 `waveformAcceptance.stimulusPath` 查看十进制表格，用 `openCommand` 在 GTKWave 中查看两路时钟。[回放配置](../scripts/rtl-check/examples/evaluation/async-fifo-flags/collisions.json)

#### 两字深度的流缓冲器

这个 skid buffer 可保存两个数据字。输出已经有效时，下游拉低 `out_ready`，上游还能提交一个字到备用寄存器。缓存满时，上游必须保持第三个字，等 `in_ready` 在释放队首的边沿之后重新升高。满时的就绪规则属于本题规格。接受时刻由每个接口自身的 `valid && ready` 在上升沿决定。开源 `axis_register` 的 `REG_TYPE=2` 也使用两组寄存器暂存数据及帧尾。VHDLwhiz 在 4:25 说明传输条件，5:34 演示旧字等待接收及下一字接替。[练习规格](../scripts/rtl-check/examples/evaluation/skid-stream/spec.txt) · [开源备用寄存器与传送条件](https://github.com/alexforencich/verilog-axis/blob/48ff7a7e2ef782cf778d47910cf85835c64b1bce/rtl/axis_register.v#L92-L167) · [握手课程 4:25](https://www.youtube.com/watch?v=apFhyphecxM&t=265s) · [波形演示 5:34](https://www.youtube.com/watch?v=apFhyphecxM&t=334s)

| 公开检查或独立验收 | 备用字被丢弃 | 备用字被重复送出 | 仅在背压时隐藏帧尾 |
| --- | --- | --- | --- |
| 接收端始终就绪 | 漏检 | 漏检 | 漏检 |
| 施加背压，只核对成功交付的数据与帧尾 | 检出 | 检出 | 漏检 |
| 施加相同背压，每个有效拍核对数据与帧尾 | 检出 | 检出 | 检出 |
| 独立队列遍历 256 种收发历史 | 检出 | 检出 | 检出 |

发送端在被阻塞后持续提供同一个字直到接受。独立队列按真实输入握手入队、按输出握手出队，并在有效期间核对队首。256 组由 16 种源端启动模式和 16 种接收端就绪模式组成，每组有 8 个激励拍与 4 个排空拍。运行测试矩阵或打开公开回放可使用下面的命令。[故障清单](../scripts/rtl-check/examples/evaluation/skid-stream.json) · [独立计分板](../scripts/rtl-check/examples/evaluation/skid-stream/stream_queue_tb.sv)

```powershell
$toolkit = (Resolve-Path ./rtl-check).Path
$manifest = Join-Path $toolkit 'examples/evaluation/skid-stream.json'
pwsh -NoProfile -File (Join-Path $toolkit 'rtl-evaluate.ps1') -Manifest $manifest -Mode testbench -ReuseControls -Json
$config = Join-Path $toolkit 'examples/evaluation/skid-stream/rtlcheck.json'
pwsh -NoProfile -File (Join-Path $toolkit 'rtl-check.ps1') check -Config $config -Json
```

45 ns 上升沿接收 `0x31, last=1`，寄存器更新后引脚显示 `0xC2, last=0`。55 ns 上升沿才接收 `0xC2`，同刻引脚更新为 `0x5A, last=1`。规格、断言和验收表都以边沿当时的握手为准。只在已交付的四个字上核对帧尾会漏掉背压期间的错误，直接用时刻结束时的引脚值判断刚交付哪个字则会把正确的队列判错。[公开测试台与波形配置](../scripts/rtl-check/examples/evaluation/skid-stream/rtlcheck.json)

### 可选 Yosys 组合等价核对

在 `testbench` 清单的单个案例中添加 `equivalence`，可进一步检查两边快照均匹配、配置的自检均通过的 `survived` 案例。`top` 指组合 DUT 的模块名，`parameters` 填该 DUT 的整数参数覆盖。`executable` 可用绝对路径或相对于工程配置的路径，也可把 `yosys` 或 `yowasp-yosys` 加入 `PATH`。[加法器练习清单](../scripts/rtl-check/examples/evaluation/equivalence.json)

```json
"equivalence": { "top": "carry_add", "parameters": { "WIDTH": 4 } }
```

把 `$toolkit` 设为本机 `rtl-check` 目录的绝对路径，即可从任意目录运行。安装 Skill 后，该目录位于 Skill 的 `scripts/` 内。相对 `-OutDir` 按调用目录解析。

```powershell
$evaluate = Join-Path $toolkit 'rtl-evaluate.ps1'
$manifest = Join-Path $toolkit 'examples/evaluation/equivalence.json'
pwsh -NoProfile -File $evaluate -Manifest $manifest -Mode testbench -ReuseControls -OutDir ./tmp/equivalence -Json
```

运行报告保存在 `<runDirectory>/summary.json`。`detectionCounts` 保留实测的自检结果。查看 `cases[].equivalence` 和 `equivalenceCounts` 核对证明。比较按工程主配置的 `sources`、`supportFiles`、`defines` 和 `includeDirs` 展开两份 RTL，并记录校准快照和实际展开输入的摘要。两份 RTL 使用相同的顶层端口。按测试台传给 DUT 的参数填写 `equivalence.parameters`。宏与包含目录须能作为一个无引号的 Yosys 参数。组合证明范围是 Yosys 展开的固定参数、二值输入和组合输出。使用 `YOSYS` 宏切换实现时，仍需用 Icarus 重放来核对仿真行为。[Yosys 模型检查示例](https://github.com/YosysHQ/yosys/blob/0aea618d495009f9b363f92191dcdf41623f55e0/docs/source/using_yosys/more_scripting/model_checking.rst)

| `outcome` | 对照结果 |
| --- | --- |
| `equivalent` | 固定参数下的 Yosys 组合模型对所有二值输入产生相同的可观测输出 |
| `bounded_equivalent` | 指定的首帧复位条件下，固定参数的 Yosys 单时钟模型在检查界限内对所有二值输入序列产生相同的可观测输出 |
| `inductive_equivalent` | 复位基例和归纳步骤均通过，固定参数的 Yosys 单时钟模型在复位后任意后续帧的可观测输出均已定义且相等 |
| `different` | 找到至少一组二值输入使输出不同。`vector` 给出输入和两边的实际求解位值。`counterexamplePath` 和 `witnessPath` 保存 Yosys 原始证据 |
| `inconclusive` | 端口接口不匹配、预检识别到不支持的状态或单元，或二值输入下的可观测输出仍可能未定义 |
| `error` | 工具、展开或求解失败，例如 Yosys 无法为黑盒单元建模。查看 `diagnostic` 和对应进程日志 |
| `skipped` | 案例未被实测为 `survived` |

`different` 以及三种等价结果都属于已完成测量，仍可退出 `0`。无法判定时退出 `1`，工具出错时退出 `2`。组合反例 VCD 展示一组静态赋值。把 `vector.inputs` 的二进制值写入单独的 Icarus 回归，并按规格检查输出，可验证原测试在哪个场景漏检。

### 可选 Yosys 单时钟有界对照

在 `equivalence` 内加入 `bounded`，用同一组数据驱动比较两份设计。`clock` 指唯一的标量上升沿时钟，`reset` 和 `resetValue` 指首帧驱动的复位输入和值。`depth` 计入首帧，最少为 `2`。第 `1` 帧驱动复位并推进第一个上升沿。默认从第 `2` 帧比较，可用 `startup` 增加启动帧。比较持续到 `depth`，未指定的输入按协议自由取二值。没有初始声明的状态从未定义值起算。若比较帧仍可能输出 `X/Z`，报告给出 `undefinedWitnessPath`、`stepsPath` 和 `inconclusive`。时钟由逻辑产生或兼作数据时，预检给出 `unsupported_clock`。[Yosys SAT 顺序展开实现](https://github.com/YosysHQ/yosys/blob/b4c586fd37d0ec61bb38fc1a85fd6a2fde48fcd1/passes/sat/sat.cc#L1662-L1684)

```json
"equivalence": {
  "top": "tick_watchdog",
  "parameters": { "LIMIT": 3 },
  "bounded": { "clock": "clk", "reset": "rst_n", "resetValue": 0, "depth": 5 }
}
```

将 `$toolkit` 指向本机 `rtl-check` 的绝对路径即可从任意目录运行看门狗练习。当前 PowerShell 可用 `Get-Command yosys, yowasp-yosys -ErrorAction SilentlyContinue` 核对 Yosys 路径。在同一故障的 `threshold-before-reachable` 和 `missed-watchdog-expiry` 案例中，原测试均在计数到 `3` 前清零，变体因此通过。界限为 `4` 时还观察不到计数 `3`，界限为 `5` 时求解器会找到三次使能上升沿后的漏报。报告 `firstDifferenceStep` 是这条序列中的首次差异。[看门狗清单](../scripts/rtl-check/examples/evaluation/sequential-equivalence.json) · [OpenTitan 看门狗阈值比较](https://github.com/lowRISC/opentitan/blob/3f5659549c768156f96446e503aad5201ab13d49/hw/ip/aon_timer/rtl/aon_timer_core.sv)

```powershell
$evaluate = Join-Path $toolkit 'rtl-evaluate.ps1'
$manifest = Join-Path $toolkit 'examples/evaluation/sequential-equivalence.json'
$raw = pwsh -NoProfile -File $evaluate -Manifest $manifest -Mode testbench -ReuseControls -OutDir ./tmp/watchdog -Json
if ($LASTEXITCODE -ne 0) { throw 'Read the audit report before replaying.' }
$audit = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
$miss = $audit.cases | Where-Object id -CEQ 'missed-watchdog-expiry'
$steps = Get-Content -LiteralPath $miss.equivalence.stepsPath -Raw | ConvertFrom-Json
$drives = @($steps | ForEach-Object { "$($_.inputs.rst_n)$($_.inputs.tick)$($_.inputs.kick)" }) -join ''
```

在每一帧先应用 `inputs` 并等待组合逻辑稳定，检查本帧的 `controlOutputs` 和 `faultOutputs`，再给该帧上升沿。这些输出反映上一上升沿建立的状态和当前输入。首帧的 `compared` 为 `false`，用于驱动复位。步号来自 SAT 展开，实际仿真时刻由独立回放的测试台决定。`counterexamplePath` 和 `witnessPath` 保存原始 VCD 和 WaveJSON。

在副本中用实际的 `+DRIVES` 回放，检查两边的 `simulate.arguments` 和采样日志。回放预期值按规格里的计数规则计算。原公开自检均通过，变体在第 `5` 帧触发回放断言，因此校准通过。[回放和修复清单](../scripts/rtl-check/examples/evaluation/watchdog-repair.json)

```powershell
$examples = Join-Path $toolkit 'examples/evaluation'
$practice = Join-Path ([IO.Path]::GetTempPath()) ('rtl-watchdog-' + [guid]::NewGuid().ToString('N'))
$null = [IO.Directory]::CreateDirectory($practice)
Copy-Item -LiteralPath (Join-Path $examples 'watchdog') -Destination $practice -Recurse
Copy-Item -LiteralPath (Join-Path $examples 'watchdog-repair.json') -Destination $practice
$configPath = Join-Path $practice 'watchdog/with-expiry.json'
$config = Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json -AsHashtable
$config.regressions[0].plusArgs = @("+DRIVES=$drives")
$config | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $configPath -Encoding utf8
$repairManifest = Join-Path $practice 'watchdog-repair.json'
$raw = pwsh -NoProfile -File $evaluate -Manifest $repairManifest -Mode check -OutDir (Join-Path $practice 'runs') -Json
if ($LASTEXITCODE -ne 0) { throw 'Watchdog calibration did not pass.' }
$calibration = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
foreach ($side in @('control', 'fault')) {
    $report = Get-Content -LiteralPath $calibration.cases[0][$side].reportPath -Raw | ConvertFrom-Json -AsHashtable
    $expiry = $report.initial.regressions | Where-Object id -CEQ 'expiry'
    if ($expiry.check.simulate.arguments -cnotcontains "+DRIVES=$drives") { throw 'Replay did not use the witness.' }
    Get-Content -LiteralPath $expiry.check.simulate.stdout
}
```

用同一副本的 `$repairManifest` 运行 `-Mode repair`，候选还需通过独立验收的 `4096` 条复位后输入序列。两份新增测试台随看门狗练习一起打包。

#### 比较异步复位

直接连接到单比特顶层输入、且复位值为确定二值的异步复位可以参与同一比较。工具单独审查两侧，用 `control.asyncReset` 和 `fault.asyncReset` 记录建模状态、有效电平和寄存器位数。门控或组合派生的复位会得到 `inconclusive`、`unsupported_async_reset` 和 `asyncReset.site`。形式模型按每帧复位保持到该步上升沿的条件比较。测试板上的最小脉宽及恢复、移除时间需要用约束和板级验证核对。

两级复位释放练习含两个通过公开自检的改动。表达式改写通过归纳检查。把异步清零改成同步清零后，最早在第 `4` 帧重新断言复位时看到差异。Icarus 使用参加比较的两份原 RTL，在 `31 ns` 时采到 `clk=0`、`arst_n=0`，两侧 `released` 分别是 `0` 和 `1`。两份原生 `.gtkw` 及对应 VCD 通过 `replay.control.openCommand` 和 `replay.fault.openCommand` 打开。[清单与测试台](../scripts/rtl-check/examples/evaluation/reset-equivalence.json)

对比模型沿用相同输入、分开输出的 miter。用 `miter.solverInputSha256` 核对实际求解输入，`miter.renamedSignals` 可追查为 WaveJSON 重命名的内部信号。复跑继续使用原快照和端口名。[EQY 的等价对照与反例](https://github.com/YosysHQ/eqy/blob/d35005d5a794d800484782baf840f8ccee88a649/docs/source/quickstart.rst#L53-L111) · [Silicon Ages 第 53 讲的 miter 示例](https://www.youtube.com/watch?v=WYvYeFhdgjU&t=159s)

#### 声明多路首帧复位

同一时钟下的独立寄存器组可能由不同的复位输入初始化。按启动规格，在 `bounded.initialResets` 中补充每路首帧的驱动值。键是两份 RTL 都存在的标量顶层输入，值为整数 `0` 或 `1`。报告中的 `bounded.initialResets` 合并了 `reset`、`resetValue` 和补充值。附加表中若也列出主复位，取值须与 `resetValue` 一致。`reset` 和 `resetValue` 同时定义 `inputHolds` 取消待保持数据的复位条件。[SymbiYosys 的首帧复位示例](https://github.com/YosysHQ/sby/blob/b21f778333efc1e7c33fe22b56d43f87e4f759d4/docs/examples/quickstart/prove.sv#L13-L19) · [ORConf 课程 15:35](https://www.youtube.com/watch?v=Q2w5outo6DI&t=935s)

```json
"bounded": {
  "clock": "clk",
  "reset": "rst_n",
  "resetValue": 0,
  "initialResets": { "aux_reset": 1 },
  "depth": 6
}
```

输入可行性、定义性、等价基例和最早反例搜索共用这些首帧条件。后续复位电平取决于已声明的启动序列和输入协议。原生回放校验见证的启动驱动，并以同样的序列驱动两份原 RTL。多路首帧约束适用于唯一上升沿时钟。若复位经过组合逻辑，依据 `asyncReset.site` 诊断该路径。[OpenTitan 的级联复位路径](https://github.com/lowRISC/opentitan/blob/c6c244d197f34bac48a5f6a2527ec758d10a2169/hw/ip_templates/rstmgr/rtl/rstmgr_ctrl.sv#L27-L63)

在双复位练习中，`rst_n=0` 清零左路，`aux_reset=1` 置位右路。公开自检只测启动和释放。补齐初始驱动后，同等表达式通过归纳证明。把右路异步置位改成同步置位时，最早在第 `3` 帧、`21 ns` 采到 `right_pin` 为参考 `1`、故障 `0`。省略 `aux_reset` 的首帧驱动时，保留右路的 `undefined_output` 反例。默认运行包含该个案，评测退出 `1` 表示其中有 `inconclusive`，另两项的结果仍在报告中。[双复位练习清单](../scripts/rtl-check/examples/evaluation/dual-reset-equivalence.json)

#### 按帧声明分拍启动顺序

`bounded.startup` 的第一项对应第 `1` 帧，并与 `reset`、`resetValue` 和 `initialResets` 合并。数组的每个对象只需列出该帧有约定的输入。空对象保留一拍，未列出的输入按协议变化。标量可用整数 `0` 或 `1`，多位值用与端口宽度相同的二进制字符串。例中先断言 `por_n`，随后释放并推进一拍，最后用 `init_aux` 清零寄存器。OpenTitan 的启动控制也按时钟启用、复位释放、初始化完成的顺序推进。DigiKey 的 FPGA 课程在 7:47 讲解了 PLL 的锁定指示信号。[OpenTitan 电源管理启动顺序](https://github.com/lowRISC/opentitan/blob/c6c244d197f34bac48a5f6a2527ec758d10a2169/hw/ip_templates/pwrmgr/doc/theory_of_operation.md#L67-L83) · [DigiKey PLL 课程](https://www.youtube.com/watch?v=gmaSjyUij9E&t=467s)

```json
"bounded": {
  "clock": "clk",
  "reset": "por_n",
  "resetValue": 0,
  "startup": [
    { "init_aux": 1, "push": 0, "data": "10" },
    { "por_n": 1, "init_aux": 0, "push": 0, "data": "01" },
    { "por_n": 1, "init_aux": 1, "push": 0, "data": "11" }
  ],
  "depth": 8
}
```

`bounded.startup` 列出求解使用的全部启动驱动，`firstComparedStep=4` 表示第 `4` 帧开始检查。`stepsPath` 记录求解器的启动帧取值，Icarus 波形保留实测的 `X/Z`。每个启动帧须满足配置的输入保持约束。`inconsistent_startup` 表示联合条件无解，`invalid_startup_input` 指明实际端口或位宽问题。遇到握手式启动时，要根据规格确定允许的等待与完成条件。[Yosys 逐帧设值和比较起点](https://github.com/YosysHQ/yosys/blob/b4c586fd37d0ec61bb38fc1a85fd6a2fde48fcd1/passes/sat/sat.cc#L987-L1014)

在分拍启动练习中，等价改写通过归纳，写入故障版则在第 `5` 帧、`41 ns` 复现。`shortestWitness.prefixProof` 证明第 `4` 帧的输出均有定义且相等。仅配置首帧时，比较仍会看到未初始化的 `slot=XX`，练习以 `inconclusive` 记录该个案。[分拍启动练习清单](../scripts/rtl-check/examples/evaluation/staged-startup-equivalence.json)

### 可选 Yosys 时序归纳

在已声明 `equivalence.bounded` 的案例中加 `"induction": { "maxDepth": 2 }`。`maxDepth` 是尝试的最大归纳阶数，需要有至少同样多的复位后比较帧。例如 `bounded.depth=3` 比较第 `2`、`3` 帧，可以尝试两阶归纳。基例先按同一复位和参数检查输入可行、输出已定义以及两版相等。随后 Yosys 使用同一份展开模型，从任意状态开始尝试证明，前 `k` 帧满足定义且相等时，下一帧也满足。归纳步骤允许两边共享的复位和其他数据自由取二值。[EQY 的 k 归纳策略](https://github.com/YosysHQ/eqy/blob/f3d47145bcd3daed7ccda04345187a194e2aa33d/docs/source/strategies.rst)

查看 `cases[].equivalence.induction`。`baseThroughStep` 是已核对到的复位基例帧号，`attemptedDepths` 列出试过的阶数，`provedDepth` 给出实际闭合的阶数，`modelSha256` 绑定该次使用的展开模型。`inductive_equivalent` 覆盖声明复位后的任意后续帧，适用范围仍是固定参数、唯一上升沿时钟和二值输入的 Yosys 模型。归纳未闭合时，结果保留 `bounded_equivalent`，`induction.outcome` 为 `not_proven`。其 `stepWitnessPath` 来自任意起始状态，可用于检查归纳前提。用于故障回放的复位可达序列在 `outcome=different` 的 `stepsPath`。

将 `$toolkit` 指向本机 `rtl-check` 的绝对路径即可从任意目录运行。用 `Get-Command yosys, yowasp-yosys -ErrorAction SilentlyContinue` 核对当前 PowerShell 能找到 Yosys。两级流水线练习将两个寄存器的存储编码取反。短基例通过，一阶归纳仍受首级的任意初始状态影响，两阶归纳可以闭合。另一个变体会漏掉带有效标志的 `0xD`。前三帧尚未观察到它到达输出，第四帧能找到可达反例。[归纳练习清单](../scripts/rtl-check/examples/evaluation/induction.json) · [verilog-axis 流水线寄存器](https://github.com/alexforencich/verilog-axis/blob/48ff7a7e2ef782cf778d47910cf85835c64b1bce/rtl/axis_pipeline_register.v)

```powershell
$evaluate = Join-Path $toolkit 'rtl-evaluate.ps1'
$examples = Join-Path $toolkit 'examples/evaluation'
$manifest = Join-Path $examples 'induction.json'
$raw = pwsh -NoProfile -File $evaluate -Manifest $manifest -Mode testbench -ReuseControls -OutDir ./tmp/pipe-induction -Json
if ($LASTEXITCODE -ne 0) { throw 'Read the assessment report before replaying.' }
$audit = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
$reachable = $audit.cases | Where-Object id -CEQ 'lost-valid-reachable'
$steps = Get-Content -LiteralPath $reachable.equivalence.stepsPath -Raw | ConvertFrom-Json
$drives = @($steps | ForEach-Object { "$($_.inputs.rst_n)$($_.inputs.in_valid)$($_.inputs.in_data)" }) -join ''
```

接着在副本中回放上面读取的实际可达序列。检查原公开自检、回放的 `vvp` 参数和采样记录。校准通过后，同一清单可用 `-Mode repair` 检查候选是否满足回放和独立的 `4096` 个输入对。[修复清单](../scripts/rtl-check/examples/evaluation/delay-pipe-repair.json)

```powershell
$practice = Join-Path ([IO.Path]::GetTempPath()) ('rtl-pipe-' + [guid]::NewGuid().ToString('N'))
$null = [IO.Directory]::CreateDirectory($practice)
Copy-Item -LiteralPath (Join-Path $examples 'delay-pipe') -Destination $practice -Recurse
Copy-Item -LiteralPath (Join-Path $examples 'delay-pipe-repair.json') -Destination $practice
$configPath = Join-Path $practice 'delay-pipe/with-replay.json'
$config = Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json -AsHashtable
$config.regressions[0].plusArgs = @("+DRIVES=$drives")
$config | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $configPath -Encoding utf8
$repairManifest = Join-Path $practice 'delay-pipe-repair.json'
$raw = pwsh -NoProfile -File $evaluate -Manifest $repairManifest -Mode check -OutDir (Join-Path $practice 'runs') -Json
if ($LASTEXITCODE -ne 0) { throw 'Pipeline calibration did not pass.' }
$calibration = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
foreach ($side in @('control', 'fault')) {
    $report = Get-Content -LiteralPath $calibration.cases[0][$side].reportPath -Raw | ConvertFrom-Json -AsHashtable
    $replay = $report.initial.regressions | Where-Object id -CEQ 'reachable-valid'
    if ($replay.check.simulate.arguments -cnotcontains "+DRIVES=$drives") { throw 'Replay did not use the witness.' }
    Get-Content -LiteralPath $replay.check.simulate.stdout
}
```

### 按有效标志比较输出

默认比较所有输出位。规格规定空拍载荷无意义时，可在案例的 `equivalence` 中声明 `"outputGuards": { "out_data": "out_valid", "out_last": "out_valid" }`。每个键是一个载荷输出，值是本侧始终参与比较的一位输出标志。标志为 `0` 的一侧忽略对应载荷。两侧标志都为 `1` 时比较载荷。标志不一致仍会报告差异。标志或有效载荷为 `X/Z` 时无法判定。ready/valid 通道在 `out_valid=1、out_ready=0` 时仍有有效载荷，背压期间的内容也会被比较。[OpenTitan 的有效数据检查](https://github.com/lowRISC/opentitan/blob/3f5659549c768156f96446e503aad5201ab13d49/hw/ip/prim/rtl/prim_fifo_sync.sv) · [Skid buffer 的空拍置零选项](https://github.com/ZipCPU/wb2axip/blob/2e8d3bc2d26ddc33d1881022a2a2b9d3f0c16b9b/rtl/skidbuffer.v)

这个选项适用于组合比较、有界对照和时序归纳。`guardReachability[].jointlyActive` 记录每个标志在组合输入域或复位后比较帧内能否在两侧同时为 `1`。Yosys 会检查共同有效标志能否始终为 `0`，找到反例时记录 `true`。值为 `false` 表示在该范围内没有共同有效的载荷。`stepsPath` 或 `vector` 中的 `ignoredOutputs` 列出两侧被忽略的输出名。原始 `controlOutputs` 和 `faultOutputs` 保留求解器给出的位值，包括空拍的 `X/Z`。

现有弹性寄存级练习规定 `out_valid=0` 时数据与帧尾无意义。用同一个空拍变体对比分别启用和省略 `outputGuards` 的结果。另一个变体在有效载荷为 `0xFF` 且下游背压时把输出改成 `0xFE`，会得到第 `3` 帧的可达反例。丢失 `out_valid` 的变体仍报告有效标志差异。[有效标志练习清单](../scripts/rtl-check/examples/evaluation/output-guards.json)

将 `$toolkit` 指向 `rtl-check` 的绝对路径。用 `Get-Command yosys, yowasp-yosys -ErrorAction SilentlyContinue` 核对当前 PowerShell 的 Yosys 路径。

```powershell
$evaluate = Join-Path $toolkit 'rtl-evaluate.ps1'
$examples = Join-Path $toolkit 'examples/evaluation'
$manifest = Join-Path $examples 'output-guards.json'
$raw = pwsh -NoProfile -File $evaluate -Manifest $manifest -Mode testbench -ReuseControls -OutDir ./tmp/output-guards -Json
if ($LASTEXITCODE -ne 0) { throw 'Read the assessment report before replaying.' }
$audit = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
$stalled = $audit.cases | Where-Object id -CEQ 'stall-payload-corruption'
$steps = Get-Content -LiteralPath $stalled.equivalence.stepsPath -Raw | ConvertFrom-Json
$drives = @($steps | ForEach-Object {
    $i = $_.inputs
    "$($i.rst_n)$($i.in_valid)$($i.in_data)$($i.in_last)$($i.out_ready)"
}) -join ''
$audit.cases | ForEach-Object {
    $comparison = $_.equivalence
    $coverage = if ($comparison['guardReachability']) {
        @($comparison.guardReachability | ForEach-Object { "$($_.guard)=$($_.jointlyActive)" }) -join ', '
    }
    [pscustomobject]@{ Case = $_.id; Outcome = $comparison.outcome; JointlyActive = $coverage }
} | Format-Table -AutoSize
```

在副本中用独立 Icarus 自检回放。从第一帧起记录所有原始值，按原规格在有效时检查数据。两边的原公开测试和原具名回归都会运行。用 `simulate.arguments` 核对实际传给 `vvp` 的输入串。故障版 `stalled-word` 的 `check.waveform.trace.timescale` 为 `1ps`，断言的 `Time: 21000` 对应 `21ns`。[回放与修复清单](../scripts/rtl-check/examples/evaluation/output-guards-repair.json)

```powershell
$practice = Join-Path ([IO.Path]::GetTempPath()) ('rtl-guards-' + [guid]::NewGuid().ToString('N'))
$null = [IO.Directory]::CreateDirectory($practice)
Copy-Item -LiteralPath (Join-Path $examples 'elastic') -Destination $practice -Recurse
Copy-Item -LiteralPath (Join-Path $examples 'output-guards-repair.json') -Destination $practice
$configPath = Join-Path $practice 'elastic/with-guard-replay.json'
$config = Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json -AsHashtable
$config.regressions[-1].plusArgs = @("+DRIVES=$drives")
$config | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $configPath -Encoding utf8
$repairManifest = Join-Path $practice 'output-guards-repair.json'
$raw = pwsh -NoProfile -File $evaluate -Manifest $repairManifest -Mode check -OutDir (Join-Path $practice 'runs') -Json
if ($LASTEXITCODE -ne 0) { throw 'Stall calibration did not pass.' }
$calibration = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
foreach ($side in @('control', 'fault')) {
    $report = Get-Content -LiteralPath $calibration.cases[0][$side].reportPath -Raw | ConvertFrom-Json -AsHashtable
    $replay = $report.initial.regressions | Where-Object id -CEQ 'stalled-word'
    if ($replay.check.simulate.arguments -cnotcontains "+DRIVES=$drives") { throw 'Replay did not use the witness.' }
    Get-Content -LiteralPath $replay.check.simulate.stdout
}
```

用同一副本执行 `-Mode repair`，候选还要通过独立复位测试和 `512` 种数据与帧尾组合的背压验收。

### 约束背压时的上游输入

当接口规格要求发送方保持待接收的数据时，可在带有 `equivalence.bounded` 的案例中加 `inputHolds`。上一个采样帧复位已释放、`valid=1` 且正确参考侧的 `ready=0` 时，下一帧要保持 `valid` 和全部列出的载荷。这个要求覆盖接收方重新拉高 ready 的接受帧。再次断言同步复位会取消待保持的输入。[ZipCPU 的上游保持属性](https://github.com/ZipCPU/wb2axip/blob/2e8d3bc2d26ddc33d1881022a2a2b9d3f0c16b9b/rtl/skidbuffer.v#L265-L272)

```json
"inputHolds": [
  { "valid": "in_valid", "ready": "in_ready", "payload": ["in_data", "in_last"] }
]
```

每项使用真实 DUT 端口名。`valid` 是一位输入，`ready` 是始终参与比较的一位输出，`payload` 是需要一起保持的输入端口列表。只有控制位的通道可用 `[]`。多个通道分别配置，使用同一有界时钟和复位。参考侧的已知 `ready=0` 触发保持，参考或候选侧的 `ready=X/Z` 仍由输出定义性检查报告。

有界输入可行性、保持和输出标志的可达性、输出定义性、等价性及启用时的时序归纳均使用同一组输入限制。用 `inputHoldReachability[].exercised` 查看声明的保持是否在本次深度内实际可达。复位帧加一个工作帧的深度只覆盖到第一次可能发生背压的时刻。用 `inputHoldChecks` 查看求解器反例中前后相邻的保持帧，用 `replay.inputHoldChecks` 核对同次 Icarus 仿真的实际参考 ready 与输入。`changedInputs` 记录在保持期间变化的输入名。

在波形里找出 `valid=1、ready=1` 的传输拍，再按具体接口约定检查发送方跨拍行为。VHDLwhiz 的配套文章区分了一般的 ready/valid 与 AXI Stream 的保持要求。Stacey 的 Verilog FIFO 课程从 2:16 开始讲握手规则。[VHDLwhiz 课程](https://www.youtube.com/watch?v=apFhyphecxM) · [配套波形讲解](https://vhdlwhiz.com/how-the-axi-style-ready-valid-handshake-works/) · [Stacey 的 AXI Stream FIFO 课程](https://www.youtube.com/watch?v=GyYmSZZor1s&t=136s)

把 `$toolkit` 设为 `rtl-check` 的绝对路径，从同一公开测试台启动四个对照案例。[背压输入练习清单](../scripts/rtl-check/examples/evaluation/input-holds.json)

```powershell
$evaluate = Join-Path $toolkit 'rtl-evaluate.ps1'
$manifest = Join-Path $toolkit 'examples/evaluation/input-holds.json'
$raw = pwsh -NoProfile -File $evaluate -Manifest $manifest -Mode testbench -ReuseControls -OutDir ./tmp/input-holds -Json
if ($LASTEXITCODE -ne 0) { throw 'Read the input hold comparison diagnostics.' }
$audit = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
$results = foreach ($case in $audit.cases) {
    $comparison = $case.equivalence
    [pscustomobject]@{ Case = $case.id; Outcome = $comparison.outcome
        HoldsExercised = $comparison.inputHoldReachability.exercised
        Replay = $comparison.replay.status; Evidence = $comparison.replay.observationsPath }
}
$results | Format-List
$dataFault = $audit.cases | Where-Object id -CEQ 'stream-corruption-with-hold'
Get-Content -Raw -LiteralPath $dataFault.equivalence.replay.observationsPath | ConvertFrom-Json |
    Select-Object step, timePs, drives, differentOutputs | Format-List
```

直通版在无输入限制时可因背压中换字而产生可复现差异。此时可从 `observationsPath` 对照相邻帧的输入和参考侧 ready。声明保持规则后，直通版在合法输入上得到归纳等价。数据故障版在 `21 ns` 对同一个保持中的 `0xD` 输出 `0xC`。`in_ready` 错报也能复现，若下一帧重新复位，本次反例可没有需要核对的保持帧。补充测试时可将合法反例的驱动作为公开回归，用规范给出期望值，并在独立验收里遍历载荷和帧尾。

### 将关键场景的可达性纳入等价验收

在 `equivalence.requiredCoverage` 中声明规格要求覆盖的场景。`outputGuards` 数组列出已有 `equivalence.outputGuards` 映射中的守卫输出名。`inputHolds` 数组列出已有 `equivalence.inputHolds` 规则的 valid 输入名。输出目标要求两版同一比较帧的守卫均为 `1`。保持目标要求参考侧上一帧发生背压，本帧在复位已释放的条件下保留同一 valid 和载荷。[SymbiYosys 的 `cover` 示例](https://github.com/YosysHQ/sby/blob/b21f778333efc1e7c33fe22b56d43f87e4f759d4/docs/examples/quickstart/cover.sv#L11-L16) · [ZipCPU 的背压保持属性](https://github.com/ZipCPU/wb2axip/blob/2e8d3bc2d26ddc33d1881022a2a2b9d3f0c16b9b/bench/formal/faxis_slave.v#L125-L157)

```json
"requiredCoverage": {
  "outputGuards": ["out_valid"],
  "inputHolds": ["in_valid"]
}
```

读取 `requiredCoverage.targets` 的 `status`、`step`、`witnessPath` 和 `stepsPath`。可达见证使用本次比较的模型、启动驱动与协议限制。时序目标发生在 `firstComparedStep` 至 `depth` 之间，组合目标使用第 `0` 帧。`step` 是这条见证中满足目标的帧。将见证输入交给独立测试台，可以核对两侧实测的有效信号、参考侧 ready 和保持值。发生真实传输时，按有效位与 ready 同一拍为 `1` 计数。[VHDLwhiz 握手时序课程 3:18](https://www.youtube.com/watch?v=apFhyphecxM&t=198s)

当输出已证明相等而必需目标在当前窗口内不可达，报告给出 `inconclusive` 和 `unreached_required_coverage`。独立的 `different`、`undefined_output` 和 `inconsistent_startup` 结论随原有证据记录。单字缓冲区练习的深度为 `2` 时只观察到空槽，深度为 `3` 时可以观察有效数据，深度为 `4` 时可以观察到阻塞后的保持。具备两项目标时，练习中的等价改写可以完成归纳证明。[覆盖验收练习清单](../scripts/rtl-check/examples/evaluation/required-coverage.json)

#### 复跑覆盖见证

在 `equivalence.requiredCoverage` 内增加 `"replay": true`，对每个已找到见证的目标复跑。输入取自该目标的求解见证，编译使用参加比较的两份原 RTL 快照和相同的参数。报告核对所有驱动和参与比较的输出，并在见证指定的帧检查实测覆盖事件。背压保持还用相邻两帧实测的 valid、ready 和载荷判定。[Yosys SMTBMC 的测试台导出](https://github.com/YosysHQ/yosys/blob/b4c586fd37d0ec61bb38fc1a85fd6a2fde48fcd1/backends/smt2/smtbmc.py#L136-L149) · [SymbiYosys 的轨迹文件选项](https://github.com/YosysHQ/sby/blob/b21f778333efc1e7c33fe22b56d43f87e4f759d4/docs/source/reference.rst#L158-L177)

`targets[].replay.coverageEvent` 记录实测事件、帧和时刻，`observationsPath` 给出求解与原生采样，`control.openCommand` 和 `fault.openCommand` 可打开各自的 GTKWave 视图。缺少求解见证的目标显示 `skipped`。输出不匹配时查 `firstMismatch`，保持事件未复现时查 `coverage_event_missing_in_simulation` 和前一帧的实测 ready。若所请求的回放有分歧，运行以 `coverage_replay_diverged` 报告 `inconclusive`。`coverageReplayCounts` 按目标统计，同一案例的独立反例回放在 `equivalence.replay` 中。[形式轨迹输出课程 6:23](https://www.youtube.com/watch?v=Xlp-Gwdxouk&t=383s)

单字缓冲区的练习中，有效载荷见证在第 `3` 帧、`21 ns` 复现，背压保持见证在第 `4` 帧、`31 ns` 复现。较浅的案例可回放有效载荷，保持目标显示未达到。故障案例同时生成正向覆盖与定向差异的回放记录。[覆盖回放练习清单](../scripts/rtl-check/examples/evaluation/coverage-replay.json)

#### 在 Icarus 和 ModelSim 上回放同一份见证

覆盖和反例回放默认使用 Icarus。可在 `equivalence` 下设置 `replaySimulators`，选一个或两个仿真器。对象沿用项目 `simulator` 的格式。ModelSim 可用 `binDirectory` 指定安装位置，用 `libraries` 提供已映射库。两个引擎使用同一份求解见证和生成的测试台，各自编译对应的冻结 RTL 快照。安装两个仿真器并使工具可从 PATH 找到后，可运行双仿真器练习。[双仿真器练习清单](../scripts/rtl-check/examples/evaluation/coverage-replay-simulators.json) · [ModelSim 测试台与编译运行课程 3:05](https://www.youtube.com/watch?v=-o3RBvTh4Hw&t=185s)

```json
"replaySimulators": [
  {"engine": "icarus"},
  {"engine": "modelsim"}
]
```

使用显式配置时，从 `equivalence.replay.simulations[]` 或 `requiredCoverage.targets[].replay.simulations[]` 查看单个引擎。每项包含共同的 `witnessSha256`、`testbenchSha256`，以及两侧输入摘要、仿真日志和 GTKWave 打开命令。逐帧的实测输出是 `observationsPath` 中的 `nativeOutputs`。每侧 `samplePointChecks` 核对同次 VCD 中的采样序号，包括没有端口变化的帧。任一引擎的工具错误或复现偏差会反映在回放汇总中，另一引擎的结果仍可查看。

两个引擎均取得完整采样时，`simulatorComparison` 对照所有输出，包括空拍和守卫关闭时的四态位。不同的值记录在 `differencesPath`，用 `compared` 与 `comparedDifferenceCount` 识别属于正式比较的差异。启动帧和被守卫忽略的位可出现 `X/Z` 差异，同时满足配置的覆盖条件。

### 自动复跑可达反例

在 `-Mode testbench` 案例的 `equivalence` 中设置 `"replay": true`。Yosys 得到 `different` 后，工具从对应的组合向量或复位可达反例生成观察测试台。仿真使用实际参与求解的 RTL 和支持文件、相同的 DUT 参数和项目主配置里的宏、包含目录与运行参数。每侧报告都包含实际编译和仿真命令、生成的测试台、VCD 和输入摘要。这个做法参考了 Yosys 将求解轨迹导出为 Verilog 测试台的入口。[Yosys 测试台导出源码](https://github.com/YosysHQ/yosys/blob/0aea618d495009f9b363f92191dcdf41623f55e0/backends/smt2/smtbmc.py)

组合回放在输入稳定后采样。单时钟回放先驱动本帧输入，随后在该帧上升沿前采样，首帧给出复位驱动。`observationsPath` 按帧记录实测 `timePs`、驱动、两边的求解值和原生仿真值、`ignoredOutputs` 及失配。空拍和首帧的原始 `X/Z` 会保留。`vcdValueChecks` 统计对应侧同一次仿真的采样与 VCD 核对项。是否满足设计规格由项目自检与独立验收决定。

| `replay.status` | 本次回放依据 |
| --- | --- |
| `reproduced` | 两侧采样日志和 VCD 已核对，可观测值与求解器一致，并在声明的比较范围内复现差异 |
| `diverged` | 两次仿真的实测证据与求解器值或声明的输入保持条件冲突，查看 `firstMismatch` 和 `inputHoldChecks`，评测退出 `1` |
| `error` | 工具、输入快照、展开或采样证据失败，查看每侧日志和诊断，评测退出 `2` |
| `skipped` | 当前案例缺少可回放的反例，例如只得到有限等价或任意状态的归纳见证 |

将 `$toolkit` 指向 `rtl-check` 的绝对路径。当前进程应能找到 `yosys` 或 `yowasp-yosys`，以及 `iverilog`、`vvp`。先练习组合进位和背压数据，再核对任意状态的归纳见证被跳过。[自动回放练习清单](../scripts/rtl-check/examples/evaluation/replay.json)

```powershell
$evaluate = Join-Path $toolkit 'rtl-evaluate.ps1'
$manifest = Join-Path $toolkit 'examples/evaluation/replay.json'
$raw = pwsh -NoProfile -File $evaluate -Manifest $manifest -Mode testbench -ReuseControls `
    -CaseId 'carry-replay,stall-replay,arbitrary-state-skipped' -OutDir ./tmp/solver-replay -Json
if ($LASTEXITCODE -ne 0) { throw 'Read the replay diagnostics.' }
$audit = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
$results = foreach ($case in $audit.cases) {
    $replay = $case.equivalence.replay
    [pscustomobject]@{ Case = $case.id; Replay = $replay.status; Observations = $replay.observationsPath }
}
$results | Format-List
```

`front-end-difference` 故意让 `YOSYS` 宏下的 RTL 与 Icarus 实际路径产生不同结果。用下面的命令核对求解器反例和仿真失配在报告中的区别。`firstMismatch` 的 `side` 指明发生失配的是哪一份 RTL。两侧 Icarus 原始值可在 `observationsPath` 一并检查。

```powershell
$raw = pwsh -NoProfile -File $evaluate -Manifest $manifest -Mode testbench `
    -CaseId 'front-end-difference' -OutDir ./tmp/solver-replay -Json
if ($LASTEXITCODE -ne 1) { throw 'Expected a solver and simulation disagreement.' }
$divergence = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
$divergence.cases[0].equivalence.replay.firstMismatch | ConvertTo-Json -Depth 4
```

### 定位最早可达的输出差异

在单时钟、有首帧复位条件的 `-Mode testbench` 案例中，给 `equivalence` 增加 `"shortestWitness": true`。原有 `bounded.depth` 是完整检查深度，`firstDifferenceStep` 是所获完整轨迹上的首次差异。要回答“在合法输入中最早能在哪一帧看到差异”，工具会在原比较得到 `different` 后另行搜索。搜索从 `firstComparedStep` 开始，两次检查使用相同的启动驱动、展开模型、DUT 参数、输入保持规则和输出有效条件。

Yosys 从启动前缀开始逐帧搜索可达的基例。找到第 `k` 帧的差异后，再启动一次普通有界 SAT 检查，独立证明从首个比较帧到 `k-1` 帧，所有合法输入下的可观察输出均有定义且相等。`shortestWitness.status=verified` 时，`step` 是最早失配帧，`stepsPath` 是这条轨迹，`prefixProof.stdout` 记录排除更早失配的证明。若首个比较帧已经不同，`provedThroughStep` 与 `prefixProof` 为空。`skipped` 表示原检查没有得到适用的复位可达差异，包含只有任意状态归纳见证的情况。`error` 表示此次最短性验证失败，评测退出 `2`，原始反例和诊断仍在报告中。[Yosys 的时序基例搜索源码](https://github.com/YosysHQ/yosys/blob/b4c586fd37d0ec61bb38fc1a85fd6a2fde48fcd1/passes/sat/sat.cc#L1488-L1543)

以下练习同时打开 `"replay": true`，分别在正确 RTL 和故障 RTL 上用 Icarus 复跑。将 `$toolkit` 设为工具目录的绝对路径，安装版位于 Skill 目录下的 `scripts/rtl-check`。需要 PowerShell 7.2+、Yosys 或 YoWASP Yosys，以及 Icarus 的 `iverilog` 和 `vvp`。[最早失配练习清单](../scripts/rtl-check/examples/evaluation/shortest-witness.json)

```powershell
$evaluate = Join-Path $toolkit 'rtl-evaluate.ps1'
$manifest = Join-Path $toolkit 'examples/evaluation/shortest-witness.json'
$raw = pwsh -NoProfile -File $evaluate -Manifest $manifest -Mode testbench -ReuseControls -OutDir ./tmp/earliest -Json
$audit = ($raw -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
if ($LASTEXITCODE -ne 0) { throw "Check the evaluation report in $($audit.runDirectory). $($audit.error)" }
$results = foreach ($case in $audit.cases) {
    $eq = $case.equivalence
    [pscustomobject]@{
        Case = $case.id
        FullDepth = $eq.bounded.depth
        FullFirst = $eq.firstDifferenceStep
        FullSteps = $eq.stepsPath
        ShortestStatus = $eq.shortestWitness.status
        Earliest = $eq.shortestWitness.step
        ProvedThrough = $eq.shortestWitness.provedThroughStep
        ShortestSteps = $eq.shortestWitness.stepsPath
        PrefixLog = $eq.shortestWitness.prefixProof.stdout
        ReplaySource = $eq.replay.witnessSource
        ReplayStatus = $eq.replay.status
        ReplayTimePs = $eq.replay.firstDifference.timePs
        Observations = $eq.replay.observationsPath
        ControlVcd = $eq.replay.control.vcdPath
        FaultVcd = $eq.replay.fault.vcdPath
    }
}
$results | Format-List
```

在 `paused-1011` 中，复位后连续采入 `1011`，第 6 帧关闭采样，正确设计保持 `matched=1`，故障版给出 `0`。Icarus 在 `51 ns` 采到差异。在 `earliest-stalled-word` 中，参考侧进入背压，下一帧按协议保持输入字。第 3 帧两侧输出分别为 `0xD` 和 `0xC`，实测时刻为 `21 ns`。这些时刻由回放测试台决定。原完整轨迹在 `equivalence.stepsPath`，回放来源在 `replay.witnessSource`。值为 `shortest` 时使用已验证的短反例，最短性搜索出错时使用 `full`。两侧实测 VCD 在 `replay.control.vcdPath` 和 `replay.fault.vcdPath`。

读波形时，用 `ReplayTimePs` 定位测试台采样点。串行例在 50 ns 关闭 `sample_en` 后，两侧波形已经分开，采样记录在 51 ns。背压例的差异在 15 ns 上升沿后出现，比较第 3 帧的采样点是 21 ns。

继续练习修复时，用同一入口将清单换为 `examples/evaluation/shortest-witness-repair.json`，以 `-Mode repair` 运行。公开回归逐帧复现暂停采样，独立参考模型枚举 7 个使能位和 7 个数据位构成的全部 16,384 种历史，逐次核对输出。练习的串行输入和暂停场景取材于重叠序列检测的教学主题，证明范围和基例的判读可结合形式验证课程与实验讲义阅读。[修复练习清单](../scripts/rtl-check/examples/evaluation/shortest-witness-repair.json) · [重叠 1011 检测课程](https://www.youtube.com/watch?v=Lr8BKJFMQ2s) · [FOSSi 形式验证课程](https://www.youtube.com/watch?v=H3tsP9tjYdY) · [Symbiotic EDA 实验讲义](https://symbioticeda.github.io/fpl2019/formal.html)

### 这些做法的来源

- **MCY** 在位计数器示例中结合仿真和等价性检查，在通过自检的变异中判别 `NOCHANGE` 和 `UNCOVERED`。本地工具借鉴这个做法，在具备组合证明条件时给出相应的判据和原始证据。[MCY 位计数器配置](https://github.com/YosysHQ/mcy/blob/5a2cad0cbefceb7f23051c08348bd23128fd1046/examples/bitcnt/config.mcy)
- **VerilogEval** 对典型 Icarus 错误分类，**RTLFixer** 将编译日志和对应排查建议交给模型，再运行工具检查候选。这里用本地规则匹配首条编译诊断中的语法、模块、命名端口、名称绑定和头文件错误，在报告和修复上下文中保留原文并附上排查方向。JSON 和 MCP 的字段为 `firstError.compilerHint`。[VerilogEval 错误分类](https://github.com/NVlabs/verilog-eval/blob/c498220d0a52248f8e3fdffe279075215bde2da6/count_failures.py) · [RTLFixer 修复流程](https://github.com/NVlabs/RTLFixer/blob/24ceebd9176d59bf302e935a800fcb46a10c634c/src/task/oneshot_fix_compile.py)
- **VerilogCoder** 围绕不匹配输出选择信号和一段波形时间窗。Skill 借鉴这个排查顺序，从首次失败的断言回看上一拍的数据、使能和复位。当前工具使用配置里选定的信号及其 VCD 时间刻度。[VerilogCoder 波形分析](https://github.com/NVlabs/VerilogCoder/blob/8b13108869f276c7b644dd88beabcb401a5cfa92/hardware_agent/examples/VerilogCoder/vcd_waveform_analyzer.py)

## 可复现的 RTL 练习

仿真诊断练习附有规格、正确设计、公开检查、独立验收和故障清单。用 `-Mode check` 验证正确对照和故障阶段。用 `-Mode repair` 测量 Codex 预览修复。对照和注入故障都在独立副本中运行。双时钟布线后时序练习直接用 `check -Config` 运行厂商配置。

| 练习 | 检查点 | 清单 |
| --- | --- | --- |
| AXI4-Lite 写通道 | 地址先到、数据先到、字节选通、响应背压和复位 | [axil-write.json](../scripts/rtl-check/examples/evaluation/axil-write.json) |
| SPI 接收字节组装 | MSB 先行、使能空拍、撤选丢弃未满八位的片段、连续字节与复位 | [spi-rx.json](../scripts/rtl-check/examples/evaluation/spi-rx.json) |
| 字节流 CRC-8 | 重启与收数同拍、空拍保持、两字节穷举、在原始 RTL 上复现断言 | [crc8-stream.json](../scripts/rtl-check/examples/evaluation/crc8-stream.json) |
| 扩展海明码接收器 | 校验位单错、数据位纠错、双错上报、复位前未定义的数据与空拍保持 | [hamming84.json](../scripts/rtl-check/examples/evaluation/hamming84.json) |
| 单级 ready/valid 缓冲 | 持续就绪与随机反压、帧尾标志、满缓冲复位 | [elastic.json](../scripts/rtl-check/examples/evaluation/elastic.json) |
| 两字深度的流缓冲器 | 核对临时寄存器的数据顺序、停顿期间的帧尾和交付边沿采样 | [三项故障与四种测试组合](../scripts/rtl-check/examples/evaluation/skid-stream.json) |
| 发送端主动呈现与长期背压 | 用四种接收行为及独立验收区分等待就绪与过早撤回，再查两条形式覆盖见证 | [两项故障和五种测试组合](../scripts/rtl-check/examples/evaluation/valid-first.json) |
| 两路按帧仲裁 | 比较单路字序与整帧连续性，核对帧内空拍、尾拍背压和轮询移交 | [四项故障和五组测试](../scripts/rtl-check/examples/evaluation/frame-arb.json) |
| ready/valid 缓冲的有界断言 | 用实际反例核对全 1 数据和背压期间保持的帧尾标记 | [formal.json](../scripts/rtl-check/examples/evaluation/formal.json) |
| 八路双向 GPIO | 开漏释放、推挽冲突、相邻引脚独立模式和实际引脚回读 | [gpio-pads.json](../scripts/rtl-check/examples/evaluation/gpio-pads.json) |
| 512 路字节选择器 | 地址最高位、字节内位序、相邻通道的选通与四态值 | [byte-lane.json](../scripts/rtl-check/examples/evaluation/byte-lane.json) |
| 可饱和无符号加法器 | 交换加数、恰好首次进位、用求解向量补充自检 | [equivalence.json](../scripts/rtl-check/examples/evaluation/equivalence.json) |
| 同步看门狗 | 复位后第几拍可观察超时、把有界反例重放为自检、独立穷举输入序列 | [时序漏检](../scripts/rtl-check/examples/evaluation/sequential-equivalence.json) · [修复验收](../scripts/rtl-check/examples/evaluation/watchdog-repair.json) |
| 两级流水线 | 反码存储的两阶归纳、延后出现的有效位故障、可达反例回放 | [时序归纳](../scripts/rtl-check/examples/evaluation/induction.json) · [修复验收](../scripts/rtl-check/examples/evaluation/delay-pipe-repair.json) |
| 带有效标志的弹性寄存级 | 空拍差异、背压数据损坏、有效标志丢失、逐帧回放 | [有效标志比较](../scripts/rtl-check/examples/evaluation/output-guards.json) · [修复验收](../scripts/rtl-check/examples/evaluation/output-guards-repair.json) |
| 带背压约束的直通流接口 | 用 `-Mode testbench` 对比无约束与输入保持下的结论，回放数据和 ready 错误 | [输入保持比较](../scripts/rtl-check/examples/evaluation/input-holds.json) |
| 求解器反例的仿真复跑 | 组合进位、复位后的背压故障、归纳见证与前端行为差异 | [自动回放清单](../scripts/rtl-check/examples/evaluation/replay.json) |
| 可暂停的重叠 `1011` 检测器 | 证明最早失配帧、回放暂停当拍、用独立历史模型验收修复 | [最早失配比较](../scripts/rtl-check/examples/evaluation/shortest-witness.json) · [修复验收](../scripts/rtl-check/examples/evaluation/shortest-witness-repair.json) |
| DDR 四位输入采样器 | 同一刻度比较沿前与更新后的两个寄存器，覆盖两种时钟沿、四态值和下降沿位序错误 | [波形验收](../scripts/rtl-check/examples/evaluation/ddr-input/rtlcheck.json) · [修复验收](../scripts/rtl-check/examples/evaluation/ddr-input.json) |
| 粘滞中断状态寄存器 | 同一检查点在一个时刻先后读取实时输入和锁存状态，核对置位与清除的优先级，以及 X/Z | [事件采样](../scripts/rtl-check/examples/evaluation/sticky-status/rtlcheck.json) · [修复验收](../scripts/rtl-check/examples/evaluation/sticky-status.json) |
| 四路优先编码器 | 同一时刻的三次输入驱动中，两种掩码得到相同的输出。核对每条驱动与断言的对应关系 | [驱动波形](../scripts/rtl-check/examples/evaluation/priority-select/rtlcheck.json) · [修复验收](../scripts/rtl-check/examples/evaluation/priority-select.json) |
| 正交相位解码器 | 两个测试台任务驱动 A/B，核对同刻写入来源、DUT 实际采样沿和双位跳变检测 | [来源和采样波形](../scripts/rtl-check/examples/evaluation/quadrature/rtlcheck.json) · [修复验收](../scripts/rtl-check/examples/evaluation/quadrature.json) |
| 两级复位同步器 | 核对异步断言、两拍释放以及时钟和复位共同唤醒时的四态候选 | [复位波形](../scripts/rtl-check/examples/evaluation/reset-release/rtlcheck.json) · [修复验收](../scripts/rtl-check/examples/evaluation/reset-release.json) |
| 双时钟脉冲同步器 | 核对脉冲间距、两拍交付和首级扇出，区分功能和结构检出 | [数字用例](../scripts/rtl-check/examples/evaluation/pulse-cdc/rtlcheck.json) · [结构检查](../scripts/rtl-check/examples/evaluation/pulse-cdc/structural.json) |
| 异步 FIFO 的 Gray 指针 | 比较保持、回绕、错序编码与接收通道错接，检查合法目的跳采 | [五项故障与四种测试组合](../scripts/rtl-check/examples/evaluation/gray-pointer.json) |
| 异步 FIFO 的满空标志 | 核对第 4 字的满空边界、阻塞读写、第 3 个本域边沿解除标志和回绕后数据 | [六项故障](../scripts/rtl-check/examples/evaluation/async-fifo-flags.json) · [波形验收](../scripts/rtl-check/examples/evaluation/async-fifo-flags/waveform.json) |
| 异步 FIFO 的同时读写 | 比较同沿、错沿和旧槽位数据对满写、空读故障检出的影响 | [测试矩阵](../scripts/rtl-check/examples/evaluation/async-fifo-collisions.json) · [波形验收](../scripts/rtl-check/examples/evaluation/async-fifo-flags/collisions.json) |
| UART 8N1 接收 | 短起始脉冲、低停止位、位序和相邻帧 | [uart.json](../scripts/rtl-check/examples/evaluation/uart.json) |
| 轮询仲裁 | 单端口退化情况、三端口稀疏回绕、授权锁定和轮询公平性 | [arbiter.json](../scripts/rtl-check/examples/evaluation/arbiter.json) |
| 双时钟单字传输 | 接收端阻塞、应答的两个相位、两级同步后的捕获时刻 | [mailbox.json](../scripts/rtl-check/examples/evaluation/mailbox.json) |
| 双时钟布线后时序 | 分别核对两个时钟的 setup 和 hold 门槛，以及各工作角的违例 | [Quartus 配置](../scripts/rtl-check/examples/evaluation/mailbox/quartus-timing.json) · [PDS 配置](../scripts/rtl-check/examples/evaluation/mailbox/pango-timing.json) |
| 计数器综合后网表仿真 | 检查 Quartus 专用进位逻辑，在原测试台中识别仅出现在网表里的错误 | [netlist.json](../scripts/rtl-check/examples/evaluation/netlist.json) |
| 同步双口字节 RAM | 单字深度、非 2 的幂深度、字节使能、同地址及异地址读写、越界地址 | [ram.json](../scripts/rtl-check/examples/evaluation/ram.json) |
| 字节 RAM 的具名独立验收 | 先验收越界地址，再验收 32 位写优先碰撞及 40 位读优先后的最高字节回读 | [ram-validation.json](../scripts/rtl-check/examples/evaluation/ram-validation.json) |
| 参数化同步 FIFO | 满队列同拍读写、单字队列、非 2 的幂回绕、随机反压、末字标志和阻塞时复位 | [queue.json](../scripts/rtl-check/examples/evaluation/queue.json) |
| 单事务 APB3 桥 | 建立与访问阶段、多拍等待时锁存请求、错误响应、上游反压及等待期间复位 | [apb.json](../scripts/rtl-check/examples/evaluation/apb.json) |
| I²C 开漏单比特 | 上拉、时钟拉伸、发送 1 时观察到对端拉低、浮空与数字冲突、等待时复位 | [i2c-bit.json](../scripts/rtl-check/examples/evaluation/i2c-bit.json) |
| 带反压的有符号定点转换 | 正负半值舍入、饱和边界、零移位、同拍换数据及阻塞时复位 | [rounding.json](../scripts/rtl-check/examples/evaluation/rounding.json) |
| 同步系数 ROM | 带符号系数、两套初始化文件、显式地址记录、空拍及越界后的恢复 | [rom.json](../scripts/rtl-check/examples/evaluation/rom.json) |

```powershell
pwsh -NoProfile -File ./rtl-check/rtl-evaluate.ps1 -Manifest ./rtl-check/examples/evaluation/elastic.json -Mode check -Parallelism 3 -OutDir ./tmp/rtl-practice
pwsh -NoProfile -File ./rtl-check/rtl-evaluate.ps1 -Manifest ./rtl-check/examples/evaluation/uart.json -Mode repair -MaxAttempts 2 -OutDir ./tmp/rtl-practice
pwsh -NoProfile -File ./rtl-check/rtl-evaluate.ps1 -Manifest ./rtl-check/examples/evaluation/arbiter.json -CaseId binary-wrap-on-three-ports -Mode check -OutDir ./tmp/rtl-practice
```

`-CaseId` 接受清单中 `cases[].id` 的完整名称。多个名称可以组成逗号分隔的参数，结果按清单顺序记录在 `settings.caseIds`。选中的案例沿用原校准流程，要求正确对照通过配置的独立验收，再核对注入故障命中的阶段。`-Mode check` 只做校准。按名称选择测试的入口借鉴了 VUnit。[VUnit 测试选择](https://github.com/VUnit/vunit/blob/5d6ff35471fcd9e1441aadbc4717358c6b558984/vunit/vunit_cli.py)

加法器练习用上面的 `testbench` 命令运行。两种变体都通过原测试。交换加数的组合模型等价。把进位改为严格大于 `16` 会漏掉和恰好为 `16` 的情况。从 `missed-first-carry` 读取求解输入，在 4 位 Icarus 回归里重放，并根据规格检查 `carry` 应为 `1`。把找到的输入补成独立用例，再运行 `testbench` 核对变体可被新的断言检出。[原公开测试台](../scripts/rtl-check/examples/evaluation/add-carry/carry_add_tb.sv)

弹性寄存级借鉴 verilog-axis 的源端空拍和接收端反压测试。测试台固定种子，并在日志里打印输入种子和完成的传输数量，便于重现类似 cocotb 的随机回归。UART 题目借鉴 verilog-uart 在起始位中点确认低电平、单独报告低停止位的行为。[verilog-axis 测试](https://github.com/alexforencich/verilog-axis/blob/48ff7a7e2ef782cf778d47910cf85835c64b1bce/tb/axis_register/test_axis_register.py) · [cocotb 种子初始化](https://github.com/cocotb/cocotb/blob/326d6369f48bb6f561d3d5c7e22adc5480fc9534/src/cocotb/_init.py#L178) · [verilog-uart 接收器](https://github.com/alexforencich/verilog-uart/blob/1b867e53af738e4a8bc7c839ca2f1c07f40382dc/rtl/uart_rx.v#L111)

有界断言练习沿用同一个缓冲器与公开测试台。属性要求第一次采样时复位，并约束发送方在阻塞时保持字与帧尾。分别在接受新字、保持阻塞字和同步复位后检查输出。把 `$toolkit` 设为 `rtl-check` 的绝对路径，即可从任意目录运行下列命令。两个 `0xff` 故障都通过原仿真，随后分别由 `accepted_word` 与 `stalled_word` 拦截。练习借鉴了 wb2axip 对反压期间保持有效位与数据的断言。[wb2axip 缓冲器属性](https://github.com/ZipCPU/wb2axip/blob/2e8d3bc2d26ddc33d1881022a2a2b9d3f0c16b9b/rtl/skidbuffer.v)

```powershell
$evaluate = Join-Path $toolkit 'rtl-evaluate.ps1'
$manifest = Join-Path $toolkit 'examples/evaluation/formal.json'
pwsh -NoProfile -File $evaluate -Manifest $manifest -Mode check -ReuseControls -OutDir ./tmp/formal -Json
```

轮询仲裁练习借鉴 common_cells 对稀疏请求公平性的分析，以及 OpenTitan 对轮询顺序和阻塞时授权稳定性的断言。在本地用直接的自检序列检验这些行为。[common_cells 仲裁器](https://github.com/pulp-platform/common_cells/blob/e73baaec2ca665cd80c3c384e9258e35242b829c/src/cc_rr_arb_tree.sv) · [OpenTitan 仲裁断言](https://github.com/lowRISC/opentitan/blob/94d452a8788c12872b391dbad29c6ee7a1dd631b/hw/ip/prim/rtl/prim_arbiter_tree.sv#L206)

两路按帧仲裁练习使用无缓冲数据通路。主测试核对两个来源各自的六个字和帧尾，允许两路交错，因此四个故障都能通过。公开回归再检查连续帧、帧内空拍和受阻的末字。独立测试用来源、字序和上一完整帧建立账本，在 128 种输入和背压安排下核对 768 帧。另一个用例在末拍被阻塞时复位。运行 `rtl-evaluate.ps1 -Mode testbench -Manifest ./rtl-check/examples/evaluation/frame-arb.json -ReuseControls` 可比较四项故障的检出结果。[原始测试台与波形配置](../scripts/rtl-check/examples/evaluation/frame-arb/rtlcheck.json) · [七步形式验证配置](../scripts/rtl-check/examples/evaluation/frame-arb/formal.json)

TAXI 的 AXI-Stream 仲裁器有输入和输出寄存器。启用帧尾时，由选中的输入缓存向内部通路交付末字来确认授权。外部输入可以先接受数据，外部输出随后交付，因此两个边界应分别记账。课程在 19:36 演示按整包读取后移交下一通道。使用按帧轮询的规格时，轮询机会按已完成的帧计算，所需时钟数取决于帧长、源间歇和下游背压。[TAXI 选择与确认授权](https://github.com/fpganinja/taxi/blob/cc70b270b910d369ab1ad7b3855e76399fd461f1/src/axis/rtl/taxi_axis_arb_mux.sv#L145-L165) · [FPGAs for Beginners 仲裁器课程](https://www.youtube.com/watch?v=0awiVdbAp64&t=1176s)

双时钟练习借鉴 common_cells 的两相请求和应答。公开测试用两种时钟速率组合核对数据顺序、阻塞和应答。独立验收按已知相位核对两级同步后的数据捕获时刻。该练习验证数字仿真行为，器件上的跨时钟路径实现有独立的时序约束要求。[common_cells 两相握手](https://github.com/pulp-platform/common_cells/blob/e73baaec2ca665cd80c3c384e9258e35242b829c/src/cc_cdc_2phase.sv)

双时钟布线后练习沿用该设计和测试台，用 20 ns 的 `src_clk` 与 30 ns 的 `dst_clk` 检查域内裕量。SDC 和 FDC 分别声明两个异步时钟组，使本练习的裕量检查针对各自的时钟域。Quartus 样例给出了练习用的 I/O 时延，PDS 样例核验其 FDC 约束的路径。实际硬件的跨域约束、板级引脚和外部 I/O 时序按工程要求另行验收。检查各工作角的做法可参照开源项目的 TimeQuest 脚本。[open-rdma 布线后时序脚本](https://github.com/open-rdma/open-rdma-rtl/blob/507454274a794918977ea4b892112b544d885ceb/m6_rx_rq_bitmap/quartus/report_timing.tcl)

将 `$toolkit` 设为本机 `rtl-check` 目录的绝对路径，即可从任意目录运行。安装 Skill 后，该目录位于 Skill 的 `scripts/` 内。将所选厂商的工具目录加入 `PATH`，或在练习配置副本中用 `synthesis.executable` 指向工具的绝对路径。

```powershell
$tool = Join-Path $toolkit 'rtl-check.ps1'
$mailbox = Join-Path $toolkit 'examples/evaluation/mailbox'
pwsh -NoProfile -File $tool check -Config (Join-Path $mailbox 'quartus-timing.json') -Json
pwsh -NoProfile -File $tool check -Config (Join-Path $mailbox 'pango-timing.json') -Json
```

把引用文件和所选配置复制到练习目录。沿用同一份 RTL 和约束，将 Quartus 配置中 `dst_clk.minSetupSlackNs` 提至 30，或将 PDS 配置中 `dst_clk.minHoldSlackNs` 提至 1，再运行检查。用 `initial.timing.violations` 核对是否只有 `dst_clk` 的相应检查低于新门槛。

每次命令结束后，PowerShell 的 `$LASTEXITCODE` 是整次检查的退出码。报告中的 `initial.simulate.exitCode` 记录主仿真，`initial.timing.process.exitCode` 记录原生时序工具，`validation.status` 记录独立验收。原生工具可返回 0 并生成报告。若报告中的裕量低于门槛，整次检查在 `initial.stage: timing` 返回 1，独立验收尚未执行。

计数器网表练习在 Quartus 综合时启用 `FPGA_SPLIT_CARRY`，使用高、低半字节进位。两个故障分别提早进位和漏掉进位，都使用原计数器公开测试台与独立验收。将 `$toolkit` 设为 `rtl-check` 的绝对路径，并将 `quartus_map` 加入 `PATH` 或设置 `QUARTUS_ROOTDIR`，即可从任意目录校准。用 `cases[].observedFailure` 核对原断言，用 `cases[].fault.reportPath` 找到网表、实例绑定和仿真日志。练习参考了开源项目使用 Quartus 功能网表和原厂器件模型运行 Icarus 的做法。[GitHub 网表仿真脚本](https://github.com/MatheusAgra/projeto-sd-completo/blob/ecfe0a4c1cb46b7ccc57f0a5f031f5bde0094e72/entrega/scripts/simular_netlist.ps1)

```powershell
$evaluate = Join-Path $toolkit 'rtl-evaluate.ps1'
$manifest = Join-Path $toolkit 'examples/evaluation/netlist.json'
pwsh -NoProfile -File $evaluate -Manifest $manifest -Mode check -ReuseControls -OutDir ./tmp/quartus-netlist -Json
```

RAM 练习借鉴 tech_cells_generic 的 SRAM 参数矩阵与最小地址宽度处理，以及 Yosys 对同地址、异地址和读写优先模式的说明。公开测试逐个初始化并回读合法地址，改变深度、字节数和碰撞模式。独立用例用越界事务核对读有效信号与已写数据。测试结果描述仿真中的 RAM 接口行为。[PULP 参数矩阵](https://github.com/pulp-platform/tech_cells_generic/blob/55cb54513e2d426be5992d311cb9d5dbcad10c78/scripts/run_vsim.sh) · [PULP SRAM](https://github.com/pulp-platform/tech_cells_generic/blob/55cb54513e2d426be5992d311cb9d5dbcad10c78/src/rtl/tc_sram.sv) · [Yosys 存储器语义](https://github.com/YosysHQ/yosys/blob/0aea618d495009f9b363f92191dcdf41623f55e0/docs/source/using_yosys/synthesis/memory.rst)

具名独立验收练习参考 verilog-axi 按数据位宽重新展开 RAM 并比较字节读回的测试。32 位用例在同地址碰撞时只写最高字节，随后立即核对写优先结果。40 位用例先核对碰撞返回旧字，再核对后续读出了新字节。将 `$toolkit` 设为 `rtl-check` 目录的绝对路径，从任意位置运行下方命令。三个故障中，有两个由各自的具名验收拦截，一个由公开回归检出。[verilog-axi RAM 参数化测试](https://github.com/alexforencich/verilog-axi/blob/516bd5dadc3365b7f9e225d2af8fe0b8d804fe53/tb/axi_ram/test_axi_ram.py)

```powershell
$evaluate = Join-Path $toolkit 'rtl-evaluate.ps1'
$manifest = Join-Path $toolkit 'examples/evaluation/ram-validation.json'
pwsh -NoProfile -File $evaluate -Manifest $manifest -Mode check -ReuseControls -OutDir ./tmp/ram-validation -Json
```

FIFO 练习参考 common_cells 对指针和占用量的分开检查，以及 verilog-axis 对输出顺序、帧信息和下游反压的测试。练习里的测试台用移位队列作参考模型，按每拍握手检查数据与末字标志。`seeded-backpressure` 用 `+SEED=131` 重现实测反压。独立测试核对队首阻塞时的同步复位时序。[common_cells FIFO 属性](https://github.com/pulp-platform/common_cells/blob/e73baaec2ca665cd80c3c384e9258e35242b829c/formal/cc_fifo_properties.sv) · [verilog-axis FIFO 测试](https://github.com/alexforencich/verilog-axis/blob/48ff7a7e2ef782cf778d47910cf85835c64b1bce/tb/axis_fifo/test_axis_fifo.py)

APB3 桥练习参考 PULP APB 的建立、访问和完成响应流程，以及 wb2axip 对 `PENABLE` 与等待期间控制信号的检查。公开测试用零等待和多拍等待请求验证阶段及锁存值，在上游阻塞时改变外设的响应引脚以检查已缓存的返回值。独立用例从等待中的访问复位，确认外设迟到的完成信号不会产生旧响应。[PULP APB 握手](https://github.com/pulp-platform/apb/blob/4821618d652cb2b219483f037395b902771a44dd/src/apb_cdc.sv#L134) · [wb2axip APB 主机属性](https://github.com/ZipCPU/wb2axip/blob/2e8d3bc2d26ddc33d1881022a2a2b9d3f0c16b9b/bench/formal/fapb_master.v)

I²C 单比特练习参考 verilog-i2c 的开漏释放方式和 OpenTitan 的时钟拉伸激励。测试台分别观察驱动端与解析后的总线电平，并在对端持有 SCL 低电平时检查采样抑制。Icarus 回放的 `four-state-lines` 用例包含带上拉的释放、浮空和数字驱动冲突三个场景。[I²C 工程配置](../scripts/rtl-check/examples/evaluation/i2c-bit/rtlcheck.json) · [verilog-i2c 开漏连接](https://github.com/alexforencich/verilog-i2c/blob/a65be4045e898a52e791c6ee71f8f79a7cd2e129/rtl/i2c_master.v#L157) · [OpenTitan 拉伸激励](https://github.com/lowRISC/opentitan/blob/3f5659549c768156f96446e503aad5201ab13d49/hw/ip/i2c/dv/env/seq_lib/i2c_host_stretch_timeout_vseq.sv)

将 `$toolkit` 设为本机 `rtl-check` 目录的绝对路径，即可从任意目录运行 I²C 波形验收。安装 Skill 后，该目录位于 Skill 的 `scripts/` 内。执行后在 `summary.json` 的 `waveformAcceptance` 读取对照表、VCD、GTKWave 配置和打开命令。

```powershell
$tool = Join-Path $toolkit 'rtl-check.ps1'
$config = Join-Path $toolkit 'examples/evaluation/i2c-bit/rtlcheck.json'
pwsh -NoProfile -File $tool check -Config $config -OutDir ./tmp/i2c-wave -Json
```

定点转换练习采用最近值舍入，半值取绝对值较大的整数，再限制在目标有符号位宽内。测试台用整数除法和余数计算预期，并在每次握手的上升沿核对上一笔结果。用下列命令单独复现正半值舍入故障。检查 `fault.reportPath` 指向报告的 `initial.firstError` 和 `initial.waveform.trace`。[ZipCPU 定点舍入](https://github.com/ZipCPU/website/blob/477ff37a1e92eaf4983c4305d3bf8e6529ba5a31/dsp/2017/07/22/rounding.html)

```powershell
$evaluate = Join-Path $toolkit 'rtl-evaluate.ps1'
$manifest = Join-Path $toolkit 'examples/evaluation/rounding.json'
pwsh -NoProfile -File $evaluate -Manifest $manifest -CaseId ties-round-towards-zero -Mode check -OutDir ./tmp/rtl-rounding
```

系数 ROM 练习通过顶层 `BANK` 参数选择初始化表。主测试加载顺序表，`alternate-bank` 从自己的 `supportFiles` 加载带显式地址的备用表，独立验收再检查越界地址。测试台用写明的有符号值核对两张表的实际读出。用下列命令从任意目录运行正确版本，`$toolkit` 为 `rtl-check` 目录的绝对路径。查看 `initial.regressions` 核对备用表的运行结果。[ROM 工程配置](../scripts/rtl-check/examples/evaluation/rom/rtlcheck.json) · [Yosys 存储器初始化](https://github.com/YosysHQ/yosys/blob/0aea618d495009f9b363f92191dcdf41623f55e0/docs/source/using_yosys/synthesis/memory.rst)

```powershell
$tool = Join-Path $toolkit 'rtl-check.ps1'
$config = Join-Path $toolkit 'examples/evaluation/rom/rtlcheck.json'
pwsh -NoProfile -File $tool check -Config $config -OutDir ./tmp/rtl-rom -Json
```

### AHB-Lite 地址相位与数据相位

AHB-Lite 可在同一个边沿结束上一笔数据相位并接受下一笔地址。用全局 HREADY 确认接受及完成。用上一次接受的地址关联本拍的 HWDATA 或 HRDATA。区分本从设备输出的 HREADYOUT，以及由当前数据相位和互连决定的全局 HREADY。Roa Logic 的存储器以 HREADY 门控写地址和写方向的寄存。Silicon Ages 的课程用流水传输解释了等待拍冻结的阶段。[Roa Logic 存储器](https://github.com/RoaLogic/ahb3lite_memory/blob/master/rtl/verilog/ahb3lite_sram1rw.sv#L276-L305) · [Silicon Ages AHB-Lite 课程](https://www.youtube.com/watch?v=ruXi3sWvnoU)

本地练习用四个 32 位寄存器。偏移 `8` 和 `12` 的访问各等两拍。45 ns 时 `HADDR=4`，这个新地址被接受，同时 `HWDATA=1203a803` 提交给前一笔偏移 `8` 的写入。下一沿 `HADDR=8` 已是读地址，偏移 `4` 的写入在该沿以 `3405b405` 完成。85 ns 和 95 ns 的读回分别验证两个值。用 `handshakes.json` 的 `address` 和 `write` 事件关联两个阶段，再核对原断言和读回数据。[AHB-Lite 配置与波形](../scripts/rtl-check/examples/evaluation/ahb-phases/rtlcheck.json)

用以下命令对照四种 RTL 改动和五种测试组合。孤立读写可放过全部改动。交错地址、独立数据相位和本地等待分别找到对应故障。只有包含全局 HREADY 被其他从设备拉低的独立历史能抓到提前采地址的第四种故障，它在 25 ns 检出空闲 HREADYOUT 被错误拉低。[练习清单](../scripts/rtl-check/examples/evaluation/ahb-phases.json) · [验证拒绝错误写回的回归](../scripts/rtl-check/tests/ahb-phases.ps1)

```powershell
pwsh -NoProfile -File ./rtl-check/rtl-evaluate.ps1 -Mode testbench -Manifest ./rtl-check/examples/evaluation/ahb-phases.json -ReuseControls
```

安装支持 Cyclone IV E 的 Quartus II 后，可对同一练习执行 `rtl-check.ps1 check -Config <配置路径>`。该配置针对 EP4CE22F17C6，以 20 ns 的 HCLK 检查布局布线、建立与保持裕量和约束覆盖，然后用原测试台回放功能网表。测试从约束副本中移除 `HREADY` 的最小和最大输入延迟，确认 TimeQuest 在存在未约束路径时停止验收。示例 I/O 延迟用于本地练习，接到具体硬件时请采用该板的时序要求。[Quartus 配置](../scripts/rtl-check/examples/evaluation/ahb-phases/quartus.json) · [SDC](../scripts/rtl-check/examples/evaluation/ahb-phases/ahb.sdc) · [时序与功能网表回归](../scripts/rtl-check/tests/ahb-phases-quartus.ps1)

### AHB-Lite 双从设备互连与两拍 ERROR

让下一笔地址选择从设备 0，同时从设备 1 仍在等待。用全局 HREADY 确认地址何时被接受，并从上一笔已接受的目标读取 HREADY、HRESP 和 HRDATA。Roa Logic 的实现用 `mst_HREADY` 更新 `slave_sel`，再用它选择返回数据。Arm 规范定义默认从设备的有效未映射访问和两拍 ERROR。Digital VLSI Interview Prep 的课程在 3:20 解释第一拍为后继地址保留的撤销窗口。[Roa Logic 返回路径](https://github.com/RoaLogic/ahb3lite_interconnect/blob/4ad2737c73fc29a4ae35ba892ac0545a1730b877/rtl/verilog/ahb3lite_interconnect_master_port.sv#L372-L397) · [Arm IHI 0033A 第 5.1.3 节](https://www.eecs.umich.edu/courses/eecs373/readings/ARM_IHI0033A_AMBA_AHB-Lite_SPEC.pdf#page=59) · [视频 3:20](https://www.youtube.com/watch?v=dwgdB_qL4h8&t=200s)

练习用一个主设备和两个寄存器从设备。25 ns 已呈现下一笔从设备 1 的写地址，默认从设备仍给出 `HRESP=1, HREADY=0`。35 ns 主设备给出 IDLE，完成旧 ERROR 并撤销该写地址。随后读回从设备 1 的初值，并检查另一次普通等待期间的两次地址保持。独立用例在第二拍 ERROR 保持下一地址有效，核对它确实被接受。还要核对从设备自身的 ERROR 转发、连续默认 ERROR、BUSY 及中途复位。[公开用例与波形配置](../scripts/rtl-check/examples/evaluation/ahb-interconnect/rtlcheck.json) · [六种故障的对照清单](../scripts/rtl-check/examples/evaluation/ahb-interconnect.json)

Arm 还允许主设备在 ERROR 等待期间改址。若下一地址仍有效，按 ERROR 完成沿的实际地址核对选择与接受，再读回目标数据或检查写提交。该练习的 `holdCancellation` 配置用于统计撤销为 IDLE 的场景。改址时按项目协议约束解读载荷保持观察结果。[Arm IHI 0033A 第 3.6.2 节](https://www.eecs.umich.edu/courses/eecs373/readings/ARM_IHI0033A_AMBA_AHB-Lite_SPEC.pdf#page=50)

```powershell
pwsh -NoProfile -File ./rtl-check/rtl-evaluate.ps1 -Mode testbench -Manifest ./rtl-check/examples/evaluation/ahb-interconnect.json -ReuseControls
```

### AHB-Lite 在 ERROR 期间改址

练习把 25 ns 的下一笔地址 `0x04` 改为 35 ns 的 `0x14`，保持 NONSEQ。35 ns 的 ERROR 完成沿接受右侧从设备，65 ns 读回 `0x9fedcba0`。普通等待的两个沿仍核对地址保持。另一笔 ERROR 在 95 ns 切到 IDLE，形成独立的撤销记录。独立验收反向发出右到左的改址，检查左侧返回和总线回到空闲。[改址回放配置](../scripts/rtl-check/examples/evaluation/ahb-interconnect/retarget.json)

Arm 给出了 ERROR 等待期间允许改址的规则。ALL ABOUT VLSI 的课程从 2:11 讲解这个场景。Bluespec 的 AHB-Lite 存储器模型用 `HREADYin` 确认接收，并保存地址及方向供数据相位使用。用本练习把两个方向分别放进测试组合。冻结第一拍候选目标的故障在 45 ns 由公开用例检出，只对反向路径冻结的故障由独立用例检出。[Arm 第 3.6.2 节](https://www.eecs.umich.edu/courses/eecs373/readings/ARM_IHI0033A_AMBA_AHB-Lite_SPEC.pdf#page=50) · [改址课程 2:11](https://www.youtube.com/watch?v=cLGr6suOx_s&t=131s) · [Bluespec 地址接受逻辑](https://github.com/bluespec/AHB-Lite/blob/6b476cb4896b30e3b031440d907dc99949042308/src_tb/AHBL_Mem_Model.bsv#L105-L124) · [故障对照清单](../scripts/rtl-check/examples/evaluation/ahb-retarget.json)

```powershell
pwsh -NoProfile -File ./rtl-check/rtl-evaluate.ps1 -Mode testbench -Manifest ./rtl-check/examples/evaluation/ahb-retarget.json -ReuseControls
```

### AXI4 INCR 按 4 KiB 边界拆分读地址

读地址序列从首个有用字节开始。每个突发同时受剩余字节数、当前页和最大拍数约束。拍数从对齐后的首拍起算，`ARLEN = 拍数 - 1`。在 32 位总线从 `0x0FFD` 读取 8 字节时，第一条地址为 `0x0FFD`、`ARLEN=0`，覆盖 3 个有用字节。第二条地址为 `0x1000`、`ARLEN=1`，覆盖剩余 5 字节。读数据端可用本例的 `ar_payload_bytes` 和起始偏移裁去首尾填充。[AMBA AXI 规范的 4 KiB 限制](https://www.physics.umd.edu/hep/drew/rfsoc/IHI0022L_amba_axi_protocol_spec.pdf#page=43) · [首拍对齐与后续地址计算](https://www.physics.umd.edu/hep/drew/rfsoc/IHI0022L_amba_axi_protocol_spec.pdf#page=50)

公开测试台让页尾地址受阻两拍，在 25、35 和 45 ns 核对同一地址与载荷，在 55 ns 核对下一页。读 `handshakes.json` 的沿前引脚确认实际交付。每个上升沿都执行控制断言，采样窗口因此涵盖有请求、受阻和空闲的时刻。另检查 256 拍编码为 `ARLEN=255`，请求越过 `0xFFFFFFFF` 时拒绝。[波形验收配置](../scripts/rtl-check/examples/evaluation/axi-burst/rtlcheck.json)

独立计分板按每拍有效字节推进参考地址，在 1、4、128 字节三种总线宽度下完成 8,340 次输出比较。4 字节总线限制为 3 拍时，从 `0x2103` 发起的首个突发最多覆盖 9 个有用字节。忽略首拍偏移的变体实际覆盖 12 字节，公开用例通过，独立验收检出故障。[五种故障清单](../scripts/rtl-check/examples/evaluation/axi-burst.json)

在可写目录将 `$toolkit` 设为工具目录的绝对路径。安装版位于 Skill 目录下的 `scripts/rtl-check`。

```powershell
pwsh -NoProfile -File "$toolkit/rtl-check.ps1" check -Config "$toolkit/examples/evaluation/axi-burst/rtlcheck.json" -OutDir ./axi-burst-check
pwsh -NoProfile -File "$toolkit/rtl-evaluate.ps1" -Mode testbench -ReuseControls -Manifest "$toolkit/examples/evaluation/axi-burst.json" -OutDir ./axi-burst-matrix
```

形式练习用 Yosys 核对 7 步时钟范围内的跨页边界、载荷守恒和受阻保持，并要求跨页后继续、256 拍交付、受阻后恢复三处覆盖。用 `formal.replay` 将求解器反例放回 Icarus，按 `arvalid` 解释地址载荷。可在同一回归脚本给出 Yosys 和 Quartus 路径，分别运行形式反例和 Cyclone IV E 功能网表验证。[形式练习](../scripts/rtl-check/examples/evaluation/axi-burst-formal.json) · [回归脚本](../scripts/rtl-check/tests/axi-burst.ps1)

Verilog AXI 的 DMA 读端使用页内剩余字节和首拍偏移限制命令长度。配套课程讲解 `AxLEN`、`AxSIZE` 和 INCR 地址计算。[Verilog AXI 读 DMA](https://github.com/alexforencich/verilog-axi/blob/0b16849b571eafd07be94659c73fef2f3ab62efb/rtl/axi_dma_rd.v#L363-L389) · [AXI4 INCR 课程](https://www.youtube.com/watch?v=MOTS0gBIXoc)

### AXI4 读响应拼接与流帧尾

这个练习复用 4 KiB 读地址拆分器，允许一个突发在途。以 AR 握手为起点计数，每个突发的 `RLAST` 对应第 `ARLEN + 1` 次 R 握手。将每拍有用字节按地址顺序装入两字缓冲，再以 `m_keep` 标出输出有效字节。流帧尾 `m_last` 对应整条请求的最后一个输出字，完成状态等这拍被接收后发布。[AMBA AXI 读数据通道规范](https://www.physics.umd.edu/hep/drew/rfsoc/IHI0022L_amba_axi_protocol_spec.pdf#page=55)

读 `0x0FFD` 开始的八字节时，第一个 `RLAST` 只交付页尾的三字节。55 ns 时已转到下一页，缓冲仍等待拼成完整字。75 ns 接受下一突发的末拍时，首个流字 `0x55C3B2A1` 仍受背压保持。115 ns 的流尾握手交付 `0x99887766`，125 ns 才看到成功状态。[公开波形用例](../scripts/rtl-check/examples/evaluation/axi-burst/read-dma.json)

普通读遇到 `SLVERR` 或 `DECERR` 时继续接收已声明的所有拍。本练习将对应有用字节填零，完成状态保留首次响应错误。遇到提前或缺失的 `RLAST` 时，状态报告协议错误，已经可见的流字继续保持，复位后接收下一条请求。[AMBA AXI 事务完成约束](https://www.physics.umd.edu/hep/drew/rfsoc/IHI0022L_amba_axi_protocol_spec.pdf#page=44)

独立计分板用已接受的 AR 命令驱动 R 响应，并按原始请求的地址重算每个输出字节。三组配置共核对 5,355 个字节，覆盖两种数据宽度、256 拍、满缓冲背压及数据中的 X/Z。对过满接收、Z 变 X 和 256 拍计数截断，公开用例可以通过，独立验收会给出实际失败位置。[七种故障清单](../scripts/rtl-check/examples/evaluation/axi-read-dma.json)

在可写目录中设置 `$toolkit` 为工具目录的绝对路径。安装版工具位于 Skill 的 `scripts/rtl-check`。

```powershell
pwsh -NoProfile -File "$toolkit/rtl-check.ps1" check -Config "$toolkit/examples/evaluation/axi-burst/read-dma.json" -OutDir ./read-dma-check
pwsh -NoProfile -File "$toolkit/tests/axi-read-dma.ps1" -QuartusMap <quartus_map.exe 路径> -EvidenceDir ./read-dma-evidence
```

#### 波形采集范围与 GTKWave 默认显示

`waveformAcceptance.signals` 接受 1 到 64 个信号名。它决定 VCD 的采集范围，也是断言和握手核对可引用的集合。可用 `displaySignals` 从其中选择非空子集并指定显示顺序。省略该字段时，GTKWave 按采集列表显示。报告的 `signals` 和 `displaySignals` 记录两份列表。本例采集 26 根引脚，默认显示 16 根，其余引脚仍可在 VCD 和对应的逐拍记录中核对。失败诊断使用的 `waveform.signals` 适用 16 根的上限。

ZipCPU 的设计为流帧尾设置独立的缓冲字段。Verilog AXI 的 DMA 使用跨拍移位整理非对齐数据。所选 AXI-Stream 课程在 1:57 讲末拍信号，在 2:16 讲握手保持。[ZipCPU 帧尾缓冲](https://github.com/ZipCPU/wb2axip/blob/51d9353818c20bd03daa9b4ecc281aea1a36ec3a/rtl/aximm2s.v#L849-L901) · [Verilog AXI 数据拼接](https://github.com/alexforencich/verilog-axi/blob/0b16849b571eafd07be94659c73fef2f3ab62efb/rtl/axi_dma_rd.v#L246-L270) · [AXI-Stream 课程](https://www.youtube.com/watch?v=GyYmSZZor1s&t=117s)

### AXI4 多 ID 读数据交错

同一 R 通道上，不同 ID 的数据拍可以交错返回。用 RID 找到该 ID 最早待完成的 AR，再用那笔请求的 `ARLEN + 1` 判断 `RLAST`。报错的 R 拍照样计数。RVALID 在 AR 已完成握手后才能呈现。RREADY 为 0 时，RID、RDATA、RRESP 和 RLAST 随 RVALID 保持到握手。[按 RID 分流和核对 RLAST](https://github.com/alexforencich/cocotbext-axi/blob/da009601122268e58268d57ad8d68c088868ec6f/cocotbext/axi/axi_master.py#L949-L990) · [AXI 乱序与交错课程 0:54](https://www.youtube.com/watch?v=vLMMnlNhySo&t=54s)

在同一握手域的地址载荷采集 `arid`、`araddr`、`arlen`、`arsize` 和 `arburst`，在响应载荷采集 `rid`、`rdata`、`rresp` 和 `rlast`。两个 ID 引脚均未采集时按隐式单 ID 配对。引脚使用其他名称时用 `-PinMap` 指定完整信号名，多域用 `-Domain` 选定接口。窗口起点已知为空闲且没有捕获复位时使用 `-StartsIdle`。读写台账都会从原 VCD 复核声明窗口内的每个采样沿。

```powershell
$run = pwsh -NoProfile -File "$toolkit/rtl-check.ps1" check -Config "$toolkit/examples/evaluation/axi-read-ids/rtlcheck.json" -OutDir ./axi-read -Json | ConvertFrom-Json
$report = Join-Path $run.runDirectory 'summary.json'
pwsh -NoProfile -File "$toolkit/rtl-axi-read-ledger.ps1" -Report $report
```

用 `dataBeats[].tick` 查看真正被接收的 R 拍，用 `firstValidTick` 查看首次呈现的时刻。用 `readBytes` 查看每拍有效的地址和字节，首拍按 ARADDR 偏移截取，后续拍按 ARSIZE 推进。原始 RDATA 位串完整保留。有效字节含 X/Z 时保留位串，`hex` 为空。遇到错帧尾时台账仍按 ARLEN 配对。已握手的响应身份无法确定时，未能归属的请求在复位处标为 `unresolved_at_reset`，确认由复位取消的请求标为 `reset_aborted`。

公开用例中，ID 2 的 `0x101` 在 56 ns、96 ns 和 116 ns 接收三拍。66 ns 的 `RLAST` 只结束 ID 3。ID 1 的 `0x12E` 在 76 ns 和 106 ns 收到两拍不同的错误响应，第二拍的有效字节对应 `0x130` 与 `0x131`。同为 ID 2 的 `0x144` 在 126 ns 才开始返回。练习使用逐拍循环 ID 仲裁和确定性数据字，独立计分板覆盖队列容量、窄读步长与完整的 256 拍突发。[公开用例](../scripts/rtl-check/examples/evaluation/axi-read-ids/rtlcheck.json) · [故障矩阵](../scripts/rtl-check/examples/evaluation/axi-read-ids.json) · [波形与计分板回归](../scripts/rtl-check/tests/axi-read-ids.ps1)

### AXI4 写 DMA 的突发与字节台账

写地址、写数据和写响应各按自己的握手统计。写数据可以先于地址被接受。以 `AWLEN + 1` 关联连续的 W 拍，以该突发的最后一拍核对 `WLAST`。AW 和全部 W 都已接受后才接收对应 B，整条描述符的状态在最后一个 B 握手后公布。练习允许一个在途突发，跨页时保留尚未发完的打包字节。本练习在收到错误响应后完成剩余写入，状态保留第一个非 OKAY 的响应码。[写 DMA 公开用例](../scripts/rtl-check/examples/evaluation/axi-burst/write-dma.json) · [写数据与选通的非对齐处理](https://github.com/alexforencich/verilog-axi/blob/0b16849b571eafd07be94659c73fef2f3ab62efb/rtl/axi_dma_wr.v#L335-L358) · [突发拍计数与 WLAST](https://github.com/ZipCPU/wb2axip/blob/df8e7649acf68544a152e39a4589c8e894a4cd0b/rtl/axis2mm.v#L1485-L1499) · [WSTRB 和 WLAST 课程 0:41](https://www.youtube.com/watch?v=uWyso8oQSFw&t=41s)

从地址 `0x0FFD` 写 8 个位置时，36 ns 接受第一突发的 W 末拍，56 ns 接受地址，66 ns 接收其 `SLVERR`。首拍的 `WSTRB=0xA` 选中 `0x0FFD=0x11` 和 `0x0FFF=0x33`。第二页的 AW 在 86 ns 被接受，随后在 106 ns 和 116 ns 交付两拍 W。第二个 BRESP 在 136 ns 接收，146 ns 的完成状态仍保留第一个错误码。源字节掩码为 0 的位置仍计入描述符长度。[独立计分板及九种故障](../scripts/rtl-check/examples/evaluation/axi-write-dma.json)

`rtl-axi-write-ledger.ps1` 从通过波形验收的运行报告读取同次 VCD，并逐沿核对握手记录的引脚和分类。它按 AW 的接受顺序列出各突发的 AW、W、B 时刻及 `WSTRB` 选中的地址和值。X/Z 按位串保留。`response.firstValidTick` 记录响应首次呈现，`response.tick` 记录被接收的时刻。`issues` 可定位提前的 BVALID、越界的字节选通或错误 WLAST。原断言与独立计分板决定 RTL 是否通过，协议台账保留已观察到的问题和窗口末尾的待处理项。

台账适用于单个 AXI4 接口上的 INCR 写入。两个 ID 引脚均未捕获时，按隐式单 ID 配对。默认使用 `address`、`data` 和 `response` 三个握手通道。可通过 `-AddressChannel`、`-DataChannel`、`-ResponseChannel` 指定名称，多域配置用 `-Domain` 指出写接口所在域。引脚名称不采用 AXI 常用名时，用 `-PinMap` 提供 JSON 对象，将 `awaddr`、`awlen`、`awsize`、`awburst`、`wdata`、`wstrb`、`wlast` 和 `bresp` 中需要覆盖的键绑定到捕获的完整引脚名。通常从观测到的复位开始配对。已知窗口起点为空闲时，可显式传入 `-StartsIdle`。

```powershell
$run = pwsh -NoProfile -File "$toolkit/rtl-check.ps1" check -Config "$toolkit/examples/evaluation/axi-burst/write-dma.json" -OutDir ./axi-write -Json | ConvertFrom-Json
$report = Join-Path $run.runDirectory 'summary.json'
pwsh -NoProfile -File "$toolkit/rtl-axi-write-ledger.ps1" -Report $report | Set-Content -LiteralPath ./axi-write/write-ledger.json -Encoding utf8
```

### AXI4 多 ID 写响应

AXI4 的 W 通道按 AW 的接受顺序传输，`AWLEN + 1` 决定每笔写入占用的 W 拍数。B 通道用 `BID` 匹配同 ID 中最早待响应的写入，不同 ID 可以乱序返回。同一写入的 AW 和最后一拍 W 已握手后，从设备才可以呈现 `BVALID`。主设备可以提前置 `BREADY`。原测试台用不同的 BRESP 区分两个同 ID 请求，因此即使两笔的 BID 相同，计分板也能检测先后颠倒。[同 ID 的顺序约束](https://github.com/pulp-platform/axi/blob/aa799ec1b11e0ffc4d975938e1b3ea66a89c6f71/src/axi_id_remap.sv#L225-L236) · [按 BID 和 RID 配对的计分板课程 0:56](https://www.youtube.com/watch?v=MB6HLQyM1bs&t=56s)

在握手配置的地址载荷中捕获 `awid`，在响应载荷中捕获同位宽的 `bid`。引脚另有名称时，用 `-PinMap` 将 `awid` 和 `bid` 绑定到已捕获的完整信号名。台账按 AW 接受顺序列出 `bursts`，每笔记录含 AW 的 `idBits` 和实测 B 的 `response.idBits`。按 `response.tick` 排序可以看到实际返回顺序。`response.firstValidTick` 记录响应首次呈现，便于区分等待期间的合法保持和提前响应。

公开用例先接受 ID 2 的 `0x180`，再接受两笔 ID 1 的 `0x104` 和 `0x144`。B 在 96 ns 和 106 ns 依次确认两笔 ID 1，最后在 116 ns 确认 ID 2。W 的归属始终取决于 AW 顺序，`0x180` 的末拍在 46 ns 握手，选中的字节仍为 `0x184=0x77` 和 `0x186=0xAD`。在 186 ns，复位撤销两个已完成数据的旧写入和一个仍在等待数据的地址。此后复用的 ID 0 对应新地址 `0x244`。[公开用例](../scripts/rtl-check/examples/evaluation/axi-write-ids/rtlcheck.json) · [独立计分板和故障练习](../scripts/rtl-check/examples/evaluation/axi-write-ids.json)

`bvalid_before_completed_aw_and_w` 给出提前呈现的 ID 和当时可返回的 `eligibleIds`。背压时若 `BID` 或 `BRESP` 改变，查看 `b_payload_changed_before_handshake`。身份无法确定的 B 若发生握手，台账保留未配对状态。复位处将这些待定写入标为 unresolved_at_reset，并恢复后续配对。`unknown_awid` 和 `unknown_bid` 保留原始 X/Z 位串。用报告的 `status` 与 `issues` 说明证据范围，用原断言和独立计分板判断 RTL 是否通过。[回放和 ID 配对回归](../scripts/rtl-check/tests/axi-write-ids.ps1)

### AXI4-Lite 独立写地址、写数据与响应

用 `rtl-evaluate.ps1 -Mode testbench -Manifest ./rtl-check/examples/evaluation/axil-write.json -ReuseControls` 比较六套测试。只做同时握手、全字节写且 B 始终就绪时，五个故障均可通过。地址先到能暴露误用实时地址或漏收地址。数据先到后更换空闲 WSTRB，能暴露误用实时字节选通。连续两条不同响应加 B 背压能检出覆盖旧响应。零字节选通的写入用于核对响应计数。独立计分板按真实 AW、W 握手分开入队，核对寄存器、逐笔 B 响应和复位时作废的请求。[练习清单](../scripts/rtl-check/examples/evaluation/axil-write.json)

练习规格约定每个输入通道各有一个空槽时即可接收，以及同步复位、两个映射地址和未映射地址的错误响应。分析其他从设备时先看其缓冲及地址映射约定。ZipCPU 的同一份从设备提供独立缓冲和同时就绪两种实现。课程在 12:40–13:08 演示了 AWVALID 与 WVALID 同时拉高、实际 AW 和 W 在不同拍接受的情况。[固定版本的写通道 RTL](https://github.com/ZipCPU/wb2axip/blob/2e8d3bc2d26ddc33d1881022a2a2b9d3f0c16b9b/rtl/easyaxil.v#L124-L172) · [AXI-Lite 课程片段](https://www.youtube.com/watch?v=p5RIVEuxUds&t=760s)

可选的 `waveformAcceptance.handshakes` 使用同一回放的 VCD，`location` 引用设置了 `vcdSampleEdge` 的原断言位置。每个通道的 `valid`、`ready` 和可选的 `payload` 数组均引用 `signals` 中的完整路径。可选的 `reset` 包含标量 `signal` 与整数 `active`（0 或 1）。报告的 `handshakeCounts` 给出各通道计数，`handshakeLedgerPath` 包含首末刻度、时基、RTL 与测试输入摘要、VCD 摘要和逐拍原始引脚。[完整配置](../scripts/rtl-check/examples/evaluation/axil-write/rtlcheck.json)

记录范围从该位置的首次采样到末次采样。此区间每个指定边沿都须有一条记录，漏采、重复或波形含歧义时导出报告为 `invalid_evidence`。逐拍用沿前值判定。复位有效记 `reset`，任一握手引脚确定为 0 时可判定 `noTransfer`，有效、就绪均为 1 且复位明确无效时记 `transfer`，其余记 `indeterminate`。逐通道交付条数的下界为 `transfers`，上界为 `transfers + indeterminate`。四态载荷按原位宽保留。无复位字段时沿用 valid/ready 两个引脚的判据。

公开回放在 85 ns 接收上一笔 OKAY（00），同一沿更新为下一笔 SLVERR（10），后者于 95 ns 被接收。105 ns 接受的 AW 遇到 115 ns 复位被丢弃。125 ns 的 W 与 135 ns 的新 AW 配对，155 ns 返回 OKAY。形式配置在复位初态与发送端保持假设下，对任意选定的字节通道检查八步内的槽位、寄存器值与响应。两个具名覆盖给出数据先到和背压后替换响应的轨迹。[有界验证配置](../scripts/rtl-check/examples/evaluation/axil-write/formal.json)

### 8b/10b K28.5 字对齐

默认先收到 `rx_raw[0]`。将相邻两个已接收的 10 位字拼接，在前一个字的偏移 0 到 9 匹配两种完整 K28.5 码字。连续两个窗口各有一个同相匹配时锁定。空闲拍保留历史，已接收窗口有零个或多个匹配时清除待确认状态。

从 `rtl-check/` 运行公开断言、独立验收和波形导出。

```powershell
./rtl-check.ps1 check -Config ./examples/evaluation/comma-align/rtlcheck.json -Json
./rtl-evaluate.ps1 -Mode testbench -Manifest ./examples/evaluation/comma-align.json -ReuseControls -Json
```

公开波形在 50 ns 驱动补齐第二个跨界码字的原始字，在 56 ns 检查锁定、偏移 3 和输出 `10'h283`。按报告中的 `waveformAcceptance.openCommand` 打开该次 VCD 和预选信号，逐行查 `stimulus.md`。独立测试在 10 个偏移分别用两种码字起始，共校验 20 种组合。用测试台评测的 `cases[].detection` 查边界、歧义窗口与失去连续性时的首个断言。 [工程配置](../scripts/rtl-check/examples/evaluation/comma-align/rtlcheck.json) · [六项故障清单](../scripts/rtl-check/examples/evaluation/comma-align.json) · [LiteICLink 位序与互补码](https://github.com/enjoy-digital/liteiclink/blob/193bf480d52733b525774cf9a34c546e810e3f47/liteiclink/serdes/clock_aligner.py#L28-L71) · [8b/10b 线编码课程](https://www.youtube.com/watch?v=B6JRJ3ax3mc)

### 64b/66b 块对齐与失锁

按 `rx_valid` 标出的采样沿核对同步头。默认参数下，连续 64 个已采样的 `01` 或 `10` 建立锁定。锁定后每组继续采样 64 个同步头，同一组的第 16 个坏头触发失锁。当第 16 个坏头恰好是组内最后一个时，失锁判定优先。组尾低于阈值时清掉这组计数。X/Z 在仿真中按非法头处理，输入空拍不计入窗口。[verilog-ethernet 块同步源码](https://github.com/alexforencich/verilog-ethernet/blob/6b18e56cb1644b4c98da9e215d85f1b0a05d5092/rtl/eth_phy_10g_rx_frame_sync.v#L97-L124) · [10G PHY 课程 28:56](https://www.youtube.com/watch?v=l66v_MZxCMs&t=1736s)

这个控制器用 `slip_valid && slip_ready` 接收一次一位滑移。同一请求在背压时保持，接受后按实际时钟等待 `SLIP_SETTLE` 个周期，再检查新相位。连接实际收发器时，由平台封装负责落实位滑移及原语需要的间隔。验收表的 `slide` 记录握手，`headers` 记录输入端提供的头，`deliver` 只记录锁定时通过合法头检查的输出。

公开波形用 8 个样本、3 个坏头、2 个稳定周期展示边界。336 ns 采样第 8 个头，它同样是第二组第 3 个坏头。346 ns 采样到 `block_lock=0` 和 `slip_valid=1`，366 ns 接受滑位，476 ns 交付重锁后的首个合格块。独立计分板从连续位流截取候选头，每种参数覆盖 66 个初始偏移，并注入组尾错误。64/16 配置使用固定载荷种子 `3a1bf275`，另外两种配置覆盖奇数窗口、零稳定周期和坏头阈值 1。[公开波形配置](../scripts/rtl-check/examples/evaluation/baser-block-lock/rtlcheck.json) · [八种故障](../scripts/rtl-check/examples/evaluation/baser-block-lock.json)

形式配置用 4 个样本、2 个坏头、1 个稳定周期检查锁定、滑位和交付的参考模型，证明深度为 18 步。读取 `boundary_slip.earliest` 的第 10 步及已排除的前 9 步。漏掉组尾错误的故障版同样在第 10 步违反锁定断言，Icarus 原生回放在对应一步保留错误的 `block_lock=1` 和 `slip_valid=0`。复锁另有独立覆盖回放。[形式配置](../scripts/rtl-check/examples/evaluation/baser-block-lock/formal.json) · [全流程回归](../scripts/rtl-check/tests/baser-block-lock.ps1)

### 64b/66b 载荷扰码与解扰

先确定接口位序。本练习每个载荷字从 `payload[0]` 开始，使用 (1+x^{39}+x^{58})。发送端把当前明文位与历史扰码输出的第 39、58 个延迟位异或，结果既送往链路又写回历史。接收端按同样的延迟对实收链路位做异或，历史仍写入实收链路位。两位同步头原样通过。每一级只在该级输入 `valid && ready` 时推进历史，输出被阻塞时保持有效位、载荷和同步头。连续并行接口可用其有效使能作为等价的推进条件。[verilog-ethernet 发送端](https://github.com/alexforencich/verilog-ethernet/blob/20c542051d3112034deb81a02b646e791db03ad5/rtl/eth_phy_10g_tx_if.v#L133-L148) · [verilog-ethernet 接收端](https://github.com/alexforencich/verilog-ethernet/blob/74936e83c58a0035b1c4ba6d47b9558a6dcb2fbc/rtl/eth_phy_10g_rx_if.v#L157-L171) · [手算扰码课程片段](https://www.youtube.com/watch?v=D3pulIuKFBs&t=255s)

按握手沿建立从零开始的连续载荷位编号，空拍、背压和同步头均跳过。链路只翻转第 `k` 位时，解扰后的差异出现在 `k`、`k+39`、`k+58`。多个翻转用异或叠加。公开用例在 26 ns 接收端握手时翻转链路第 61 位。56 ns 交付第一块时有第 61 位差异，76 ns 交付第二块时有第 36、55 位差异，对应连续位号 100、119。C 在 36、46 ns 两个沿被阻塞，56 ns 才被接受。误提前推进历史的版本在 66 ns 给出错误的 C 扰码值。126 ns 复位冲掉两级待交付字，156 ns 交付的新 A 完全恢复。对照 `stimulus.md` 的原断言采样时刻和 `handshakes.json` 的输入、链路、交付三个握手，从同一次 VCD 核对 `link_payload`、`wire_payload` 与 `m_payload`。[公开波形配置](../scripts/rtl-check/examples/evaluation/baser-scrambler/rtlcheck.json)

独立计分板用绝对位序计算发送参考和误码传播。64 位、13 位两组累计处理 97 个字，同时核对 X/Z 同步头与背压。另一组把接收端接到已运行的位流，验证接收满 58 个载荷位后，从零基位号 58 起恢复解码。测试 `baser-scrambler.ps1` 导出的 `serial-errors.json` 来自同次接受波形，含位号、采样 tick、时间刻度与 VCD 摘要。[八种故障练习](../scripts/rtl-check/examples/evaluation/baser-scrambler.json) · [验收回归](../scripts/rtl-check/tests/baser-scrambler.ps1)

Yosys 使用 16 位负载和 9 步有界模型检查容量、有效位、同步头与解扰输出。延迟误码在第 6 步最早出现，前 5 步已排除，Icarus 回放复现了覆盖轨迹。把状态推进条件改为单独的 `s_valid` 后，有界检查和原生回放都会看到载荷断言失败。Quartus 功能网表另用 64 位公开用例复跑原断言。[形式配置](../scripts/rtl-check/examples/evaluation/baser-scrambler/formal.json) · [Quartus 配置](../scripts/rtl-check/examples/evaluation/baser-scrambler/quartus.json)

### 64b/66b 控制块解码与 XGMII 错误传播

先确认同步头的位序。本练习从位 0 开始传输，RTL 常量 `2'b10` 表示数据，`2'b01` 表示控制。控制块的最低字节是完整类型号，合法类型共 15 种，覆盖全控制、Start、有序集和 Terminate。依格式只检查实际存在的 7 位 C 与 4 位 O 字段。O 码 0 和 f 分别在 XGMII 输出 9c 和 5c。本练习要求保留位为零，错误原因优先级依次是同步头、类型、保留位、C 字段、O 字段。整块错误输出八个 /E/（`0xfe`）和 `rxc=0xff`。合法 C 码 `0x1e` 在对应的一条 lane 上解成 /E/，错误标志仍为 0。[verilog-ethernet 完整类型检查](https://github.com/alexforencich/verilog-ethernet/blob/f08eb74666225604c34f1e0d19dad885e242f749/rtl/xgmii_baser_dec_64.v#L368-L400) · [UNH-IOL 接收非法码测试](https://www.iol.unh.edu/sites/default/files/testsuites/10gec/Clause_49_PCS_Test_Suite_v0.4.pdf#page=18) · [YouTube 控制块格式讲解](https://www.youtube.com/watch?v=1GegT36iHYU)

公开用例把相同的低字节 `0x1f` 分别放在数据块和控制块里。36 ns 时原始数据完整交付，56 ns 时采样到控制块被替换成整块 /E/，背压期间诊断保持到 76 ns。盲用 `casez` 与 `8'h1?` 的故障版在 56 ns 错误输出全 Idle。独立计分板遍历 256 个控制类型字节和 256 个数据低字节，再逐位置遍历 C/O 取值和保留位翻转，共检查 6,789 个输入。含 X/Z 的数据在有效数据 lane 原样保留。草拟 Terminate 数据切片时，可先移除类型字节再用固定 lane 索引，避免 Quartus 展开未使用的 lane 时发现越界。[解码配置](../scripts/rtl-check/examples/evaluation/baser-control/rtlcheck.json) · [八种故障](../scripts/rtl-check/examples/evaluation/baser-control.json)

运行 `tests/baser-control.ps1` 可复用已通过的扰码器和解扰器，在本轮运行目录生成串接对照表。36 ns 接受链路上的单个位 0 翻转。46 ns 同步头仍是 `01`，解扰载荷为 `040000800000001f`，对应位 0、39、58 的变化。76 ns 交付错误控制块，86 ns 交付低字节同为 `1f` 的原始数据块。用同一 VCD 检查四路握手及两级背压保持。[串接回归](../scripts/rtl-check/tests/baser-control.ps1)

Yosys 用完整 64 位载荷、6 步二值模型检查 7 条关于容量、有效位和解码分类的断言。保留类型在背压中最早于第 3 步可见，前两步已排除。Icarus 复跑了这一覆盖见证和类型前缀故障的断言反例。Quartus 功能网表另复跑公开用例。此练习的边界是单块语法和传递顺序，帧内时序由上层状态机负责。[形式配置](../scripts/rtl-check/examples/evaluation/baser-control/formal.json) · [Quartus 配置](../scripts/rtl-check/examples/evaluation/baser-control/quartus.json)

### XGMII 接收帧边界与跨拍 FCS

先按每条 lane 的控制位区分数据和控制字符。本练习允许 /S/ 位于 lane 0 或前四条 lane 为空闲的 lane 4。/S/ 占用首个前导码位置，随后核对六个 `55` 和 SFD `d5`。进入正文后，使用最近四个已接受数据字节作为线上 FCS，其余字节更新 CRC-32/ISO-HDLC。FCS 的低字节先到，末尾 /T/ 所在的 lane 决定最后有效字节的位置。若项目用整个码字的残数法，在反射寄存器、未完成最终取反的表示下，正常残数是 `debb20e3`。用 MSB-first 寄存器表示时是 `c704dd7b`。并行实现还需按 /T/ 位置处理填充到字末的 lane。[verilog-ethernet 的 CRC 与结束 lane](https://github.com/alexforencich/verilog-ethernet/blob/baac5f8d811d43853d59d69957975ead8bbed088/rtl/axis_xgmii_rx_64.v#L248-L285) · [LiteEth 的 CRC 检查](https://github.com/enjoy-digital/liteeth/blob/c52415c74ef4f045d392acee72e5751f4573160e/liteeth/mac/crc.py#L187-L225) · [YouTube 接收端 FCS 校验 3:06](https://www.youtube.com/watch?v=HYTQ8k7XGPM&t=186s)

公开用例的帧 A 从 lane 4 开始。116 ns 接受 lane 6 和 7 的 `c9 ca`，126 ns 是输入空拍，136 ns 接受 lane 0 和 1 的 `84 7a` 并在 lane 2 遇到 /T/。正确帧判决在 146 ns 呈现，166 ns 才因握手交付。故障版在空拍清空尾部历史，146 ns 读出 `7a840000`，而线上四字节组成 `7a84cac9`。从 `fcs-bytes.json` 检查每个实际字节的 lane、tick、FCS 参考值和最终交付沿。该文件从通过验收的同次 VCD 重建，沿线上顺序重新计算 CRC。[公开验收配置](../scripts/rtl-check/examples/evaluation/xgmii-fcs/rtlcheck.json) · [FCS 重建回归](../scripts/rtl-check/tests/xgmii-fcs.ps1)

帧 B 修改正文的一个位，保留原 FCS，266 ns 报告 CRC 不匹配。帧 C 插入受控 /E/，366 ns 仍报告格式错误，两个 FCS 都是 `bc719f1f`。数据位中的 `fb`、`fd` 和 `fe` 当作普通字节。独立回归覆盖两个 Start lane、全部八个 Terminate lane、256 种 FCS 单位翻转、X/Z、尺寸边界和饱和计数。此练习输出帧判决及长度，正文交付由上层负责。默认验收正文 60 至 1518 字节，正文包括报头和补齐字节。[九种故障与公开/独立测试覆盖](../scripts/rtl-check/examples/evaluation/xgmii-fcs.json)

形式练习固定跨拍时序及空拍位置，让两字节正文取任意二值。Yosys 在 9 步内核对长度、帧判决和 FCS 字段，Icarus 复跑接受、FCS 不匹配与故障反例。64 位 XGMII 上的大帧与四态输入由独立仿真验证。Quartus 功能网表用相同公开帧复跑原断言。[形式配置](../scripts/rtl-check/examples/evaluation/xgmii-fcs/formal.json) · [Quartus 配置](../scripts/rtl-check/examples/evaluation/xgmii-fcs/quartus.json)

### 用波形验收生成 XGMII 帧记录

在已启用 VCD 核对的公开用例内声明 XGMII 握手通道。把 64 位数据和 8 位控制针脚都列入该通道的 `payload`，再把 `xgmii` 对象放入 `waveformAcceptance`。具名握手域与默认域均可使用。可选 `verdictChannel` 适用于同一域内逐帧交付判决的 DUT，工具从观察到的复位沿开始，按交付顺序配对声明的全部输出载荷。省略时只解码线上帧。[默认域配置](../scripts/rtl-check/examples/evaluation/xgmii-fcs/rtlcheck.json) · [具名域配置](../scripts/rtl-check/examples/evaluation/xgmii-fcs/xgmii-ledger.json)

```json
{
  "channel": "source",
  "data": "xgmii_fcs_tb.s_rxd",
  "control": "xgmii_fcs_tb.s_rxc",
  "verdictChannel": "verdict"
}
```

运行报告的 `xgmiiLedgerPath` 指向 `xgmii-frames.json`，`stimulus.md` 列出前八个帧记录。JSON 保留所有帧的边界、FCS 字节位值和判决，完整输入可从 `handshakes.json` 对照。解码沿已确认交付的采样沿读取引脚。每条 lane 对应数据总线的八位，lane 0 在最低字节。记录中的 `start`、`end` 和 `fcs.bytes` 都来自同一 VCD，保留字节实际 tick、lane、位值和可确定的十六进制。工具在排除 /S/、前导码、SFD 和线上的四字节 FCS 后重算 CRC-32。格式问题和 FCS 状态各自记录，自动通过仍由公开断言及独立验收决定。[cocotbext-eth 的逐 lane 接收](https://github.com/alexforencich/cocotbext-eth/blob/81df21f38b5bb53025fc8dfe98b4937a6355db8c/cocotbext/eth/xgmii.py#L530-L595) · [YouTube Ethernet 状态机 3:55](https://www.youtube.com/watch?v=zTsHbEIOM2A&t=235s) · [YouTube TX_FCS 实现课程](https://www.youtube.com/watch?v=M3oB5P3ZrSM)

跟踪边界时用 `end.kind` 区分正常 /T/、帧内 Idle、复位、控制未定、交付未定与观察窗口结束。如果正文或线上的 FCS 含 X/Z，保留原始位值和可确定的一侧 CRC。若控制或握手不足以确定帧与判决的对应关系，把实测输出保存在 `unpairedVerdicts`，直到下一次可见复位。练习中 76 ns 的线上 FCS 字节保留 `ZZZZ0010`，86 ns 的判决与该帧配对，重算值为 `b6cc4292`。206 ns 的未知 ready 使当前帧中断，226 ns 的实际判决保留为未配对。查看整段 `uncertainEdges` 与 `uncertainLanes` 可找到原因和原始引脚。[通用验收回归](../scripts/rtl-check/tests/xgmii-ledger.ps1)

### XGMII 发送端帧间隙与空闲字节欠账

在每个采样沿发送 8 个字节的接口上，将字节位置记作 `8 × 采样序号 + lane`。用下一帧 /S/ 的位置减去上一帧 /T/ 的位置计算间隙。间隙包含 /T/，中间的 `gap - 1` 个槽应全部是控制 Idle。连续有帧时，DIC 启用后的欠账为 `D_new = D_old + 12 - gap`，结果应在 0 到 3。DIC 关闭时每段至少 12 个字节时间，/S/ 仍落在 lane 0 或 4。若到了可发送位置而没有待发描述符，长空闲清除旧欠账，后续帧从零开始。[UNH-IOL 测试 46.1.3](https://www.iol.unh.edu/sites/default/files/testsuites/10gec/rs.pdf#page=10) · [verilog-ethernet 的发送间隙与 lane 对齐](https://github.com/alexforencich/verilog-ethernet/blob/baac5f8d811d43853d59d69957975ead8bbed088/rtl/axis_xgmii_tx_64.v#L435-L476)

公开用例在 10 ns 仿真周期下检查七个帧，重建的六段帧间隙依次是 9、13、13、13、9、61 个字节时间。前五段合计 57 个字节时间，留下 3 个字节的欠账。第二次 /S/ 位于 146 ns 的 lane 4，欠账为 3。第三次 /S/ 应在 256 ns 的 lane 4，将欠账减到 2。漏算旧欠账的注入故障会在同一拍从 lane 0 起帧并保留欠账 3。696 ns 采样时没有待发描述符，输出全是 Idle，欠账为 0。[公开测试](../scripts/rtl-check/examples/evaluation/xgmii-dic/rtlcheck.json) · [故障矩阵](../scripts/rtl-check/examples/evaluation/xgmii-dic.json)

同时查看 `xgmii-frames.json` 与 `handshakes.json`。前者给出 /S/、/T/ 和 FCS 的实际位置，后者保存每一拍的原始数据与控制针脚。回归从同一次 VCD 验证全部采样，再把每个间隙的两端、Idle 数量和前后欠账写入 `ifg-gaps.json`。如果 ModelSim 在采样沿拒绝多个 `s_ready` 变化，检查组合循环是否把临时值写到了外部握手针脚。本练习由已寄存的帧状态与待发标志推导 ready，使可同拍替换描述符的条件只依赖当前字能否在 lane 0 或 4 起帧。[帧间隙回归](../scripts/rtl-check/tests/xgmii-dic.ps1)

独立计分板提供 DIC 开、关和发送中复位三组，每组 160 帧。启用 DIC 的两组均检查全部 32 种前次欠账与结束 lane 组合。练习包含 0、1、2047 字节的合成正文，以覆盖字节边界和完整的 11 位长度字段。形式用例在连续 3 字节描述符与 11 步边界下证明五条断言，通过原生回放确认首次短间隙和第 10 步的首次欠账偿还。对照实测波形与固定期望可以定位输入队列、CRC 字节顺序和空闲对齐三个环节。[独立计分板](../scripts/rtl-check/examples/evaluation/xgmii-dic/xgmii_dic_scoreboard_tb.sv) · [形式配置](../scripts/rtl-check/examples/evaluation/xgmii-dic/formal.json) · [YouTube MAC 与 PHY 接口课程](https://www.youtube.com/watch?v=3Vb78Wx1aKA)

### 从同一次 VCD 测量 XGMII 帧间隙

在 `waveformAcceptance.xgmii` 中加入 `"interpacketGaps": true`。用于每次确认交付都对应完整 8 字节 XGMII 字的通道。测量以同一握手域的全部采样沿为依据，将上一帧的 /T/ 计入间隙，排除下一帧的 /S/。例如 /T/ 在 lane 6 且下一拍的 /S/ 在 lane 0，位置差是 2 个字节时间，中间只有 lane 7 一个槽。连续字送出的时钟周期可用于显示时间，字节间隙由采样沿号和 lane 得到。[开启测量的发送端配置](../scripts/rtl-check/examples/evaluation/xgmii-dic/rtlcheck.json) · [cocotbext-eth 的 XGMII 字与空闲槽](https://github.com/alexforencich/cocotbext-eth/blob/81df21f38b5bb53025fc8dfe98b4937a6355db8c/cocotbext/eth/xgmii.py#L317-L395)

从 `summary.json` 或 MCP 读取 `waveformAcceptance.xgmiiGapCounts`。逐段记录位于 `xgmii-frames.json` 的 `interpacketGaps.intervals`，同次 `stimulus.md` 列出前 12 段。状态 `measured` 表示整个间隙可确认且中间槽均为 Idle，`non_idle` 保留长度和首个确定的非 Idle 槽。即使数据字节包含 X/Z，只要控制位确认为 0，该槽就是非 Idle。`firstNonIdle` 保存采样刻度、lane、控制位和八位原值。由原测试台及独立验收根据接口规格判断测得的间隙是否合规。

出现复位、无交付、未定握手、未知控制位、无法确定的控制字节或额外的 /S/ 或 /T/ 时，该段状态为 `unavailable`。`blockedBy` 标出最早阻断测量的采样位置，可能影响帧边界的 lane 也保留四态位值。从同次 `handshakes.json` 可查该沿的复位及 valid/ready。只比较相邻帧记录中能看到上一帧 /T/ 的一对。练习在 106 ns 保存 ready 为 X 的未定交付，在 196 ns 保存 `ZZZZ0111` 的控制字节，在 246 ns 捕捉同一字内 /T/ 之后的额外 /S/。[四态帧间隙练习](../scripts/rtl-check/examples/evaluation/xgmii-fcs/xgmii-gap-ledger.json) · [双仿真器回归](../scripts/rtl-check/tests/xgmii-gaps.ps1) · [Alex Forencich 的 10G PHY 实操课程](https://www.youtube.com/watch?v=l66v_MZxCMs&t=1736s)

### 同步块 RAM 的写转发、读响应和背压

先明确读值由哪一拍决定。这个双端口 RAM 练习在读请求握手沿记录地址、标签和同址写数据。发生同址写时关闭 RAM 实际读口，由寄存后的转发数据产生响应。独立写口可继续接收写入，已经排队的读值随响应一起保持。两个未完成读分别占用 RAM 输出级和响应寄存器，只有腾出一格才能再接收请求。复位丢弃两级待响应并屏蔽当拍写入，先前写入的 RAM 内容保留。[公开用例](../scripts/rtl-check/examples/evaluation/ram-response/rtlcheck.json) · [Project F 同步双端口 RAM](https://github.com/projf/projf-explore/blob/4103700b13091928bda927498f2dcfed8bdebba9/lib/memory/bram_sdp.sv#L27-L40) · [Yosys 写优先推断](https://yosyshq.readthedocs.io/projects/yosys/en/latest/using_yosys/synthesis/memory.html#synchronous-sdp-with-write-first-behavior)

从同一次 VCD 的 `handshakes.json` 按写、请求及响应的采样沿核对来源。在 56 ns 接受地址 511 的同址写和读，锁存 `0x5fa2`，标签为 2。66 ns 同一地址又被写成 `0x5fb3`。96 ns 的响应应为 `0x5fa2`。若组合旁路读取推进时的写输入，故障版会交付 86 ns 写引脚上的 `0xd86d`。回归把 8 个读请求的来源及去向写入 `transactions.json`，含 6 个交付及 2 个复位丢弃。无效响应的预期位在对照表里标为未指定。[故障矩阵](../scripts/rtl-check/examples/evaluation/ram-response.json) · [来源核对回归](../scripts/rtl-check/tests/ram-response.ps1)

完整的独立计分板遍历全部 512 个字，再用固定种子 `0x5832ada7` 混合写入、请求和背压。正例接受 1,288 个请求，交付 1,286 个并丢弃 2 个，包含 581 次同址转发和 568 次低八位相同而最高位不同的跨半区写。用这些事务检出碰撞比较漏掉地址高位或漏提交异址写。9 步有界形式用例使用 4 个 4 位存储字和 2 位标签，验证 4 条断言，原生回放第 4 步的最早受阻转发响应。[独立计分板](../scripts/rtl-check/examples/evaluation/ram-response/ram_response_scoreboard_tb.sv) · [形式配置](../scripts/rtl-check/examples/evaluation/ram-response/formal.json)

同时检查物理资源和功能网表。Quartus 的 RAM Summary 确认两口都是 512 × 16，实际占用 1 个 M9K。该报告的 `Dual Clocks` 对应原语的两个时钟端，功能网表中两端接到同一根时钟网。混合端口同址模式显示 `Don't care`，同址结果由外部转发给出。Gowin 的 LQ144 目标为这个 65 端口练习预留了足够 I/O，布局后占用 1 个 BSRAM。两份网表都用原独立计分板跑完整事务。[Quartus 配置](../scripts/rtl-check/examples/evaluation/ram-response/quartus.json) · [Gowin 配置](../scripts/rtl-check/examples/evaluation/ram-response/gowin.json) · [DigiKey 块 RAM 合成与资源课程 6:48](https://www.youtube.com/watch?v=CJVMFjonx_s&t=408s)

### 用波形追溯 RAM 响应的写入来源

为同一时钟域内按接受顺序响应的 RAM，在 `waveformAcceptance.ramTransactions` 指定写入、读请求和响应通道。三个通道的引脚来自已通过 VCD 核对的沿前握手表。地址和数据分别成对等宽。标签可成对声明，配对仍按请求接受顺序，标签在配对后单独比较。[带背压的 RAM 配置](../scripts/rtl-check/examples/evaluation/ram-response/rtlcheck.json) · [cocotbext-axi 的共享存储与读写通道模型](https://github.com/alexforencich/cocotbext-axi/blob/da009601122268e58268d57ad8d68c088868ec6f/cocotbext/axi/axi_ram.py#L29-L69)

```json
{
  "write": { "channel": "writes", "address": "tb.wr_addr", "data": "tb.wr_data" },
  "request": { "channel": "requests", "address": "tb.req_addr", "tag": "tb.req_tag" },
  "response": { "channel": "responses", "data": "tb.rsp_data", "tag": "tb.rsp_tag" },
  "readDuringWrite": "write_first",
  "retainMemoryOnReset": true
}
```

以接受读请求的采样沿确定预期。极性由选定握手域的 `reset` 声明。在同址读写时，`write_first` 关联本沿接受的写数据，`read_first` 关联此前已知的写入，`unspecified` 给出未指定的预期。请求的来源随事务保存，后续覆盖写不改变已经取值的读。设置 `retainMemoryOnReset: true` 时，复位清除待响应请求并保留已经观察到的存储历史。设置为 `false` 时，从下一次确定写入重建存储历史。

对地址已知的写入按原位保存 X/Z。写握手无法确定或写地址含 X/Z 时，所有与可见地址位相容的已知字变为未确定。已知地址位冲突的字保留原来源。读地址含 X/Z 时保留地址和实测响应，预期标为未指定。看见确切复位后才建立顺序配对。未知复位或读请求和响应握手不确定时，保存待配对请求和单独观测到的响应，在下次观察到确切复位时恢复。若旧响应和不确定的新请求同沿出现，按先交付旧响应、再处理新请求的顺序记录。[四态练习](../scripts/rtl-check/examples/evaluation/ram-response/provenance.json) · [SystemVerilog 数据类型课程](https://www.youtube.com/watch?v=sW9DVuKGjaQ)

查看 `ramTransactionLedgerPath` 指向的 `ram-transactions.json`。其中 `transactions[].expected.origin` 指向产生预期的写入或阻断取证的写事件，`response` 保留同次回放的实际数据、标签和交付时刻。`ramTransactionCounts` 在 CLI 和 MCP 都提供匹配、失配、未指定、未配对和复位丢弃的数量，`stimulus.md` 附有前 12 个读请求的对照。原断言与独立验收决定运行结果。用 `handshakes.json` 和 GTKWave 回查记录的沿前值，按项目约定解读同址策略与标签差异。[RAM 溯源回归](../scripts/rtl-check/tests/ram-transactions.ps1)

#### 带写掩码的 RAM

在 `ramTransactions.write` 增加 `mask` 和 `bitsPerLane`。写地址、数据和掩码都取自同一写通道的 `payload`。数据宽度等于掩码宽度乘以 `bitsPerLane`。掩码最低位控制 lane 0，对应数据的最低位组。接入 AXI 桥时，选在写地址和写数据已关联、存储器接受写入的位置采集。AXI RAM 示例按 `WSTRB` 逐组更新，RTLStudio 的课程从 2:06 开始对照仿真波形。[AXI RAM 实现](https://github.com/alexforencich/verilog-axi/blob/d274c73cb72fbfd95eb879ae6aa666606c182a6d/rtl/axi_ram.v#L263-L269) · [WSTRB 波形课程](https://www.youtube.com/watch?v=uWyso8oQSFw&t=126s)

```json
{
  "channel": "writes",
  "address": "byte_ram_wave_tb.wr_addr",
  "data": "byte_ram_wave_tb.wr_data",
  "mask": "byte_ram_wave_tb.wr_mask",
  "bitsPerLane": 8
}
```

掩码为 0 的 lane 保留原写入来源。掩码全零时记录 `masked_off`，并计入 `maskedOffWrites`。握手和地址都确定时，掩码为 1 的 lane 保存当次写值，包括数据位中的 X/Z。握手不确定、地址含 X/Z 或该掩码位含 X/Z 时，涉及的地址和 lane 预期标为「未指定」。同址读写策略作用于可能被此次写入修改的 lane，其他 lane 仍可逐个核对。

`expected.lanes[].writeTick` 指向 `writes[]` 中的写入沿，`reason` 说明哪次写入让该 lane 的预期失去确定性。`response.lanes[]` 记录同次回放的实测值和比较结果。一个已知 lane 失配时，整字状态为失配。全部已知 lane 匹配且有其余 lane 的预期未指定时，整字状态为 `unavailable`。

在两字节 RAM 练习中，56 ns 的读由高字节 26 ns 和低字节 46 ns 的两次写入构成，66 ns 采到 `0x129A`。66 ns 同址更新高字节，在写优先模式下于 76 ns 读出 `0xBC9A`，读优先模式下读出 `0x129A`。96 ns 的 `X1` 掩码使高字节预期未指定，低字节仍可与 `0x56` 比较。独立验收复用四字节 RAM 的高字节写入断言。[可运行配置](../scripts/rtl-check/examples/evaluation/ram/waveform.json) · [掩码溯源回归](../scripts/rtl-check/tests/ram-mask-transactions.ps1)

#### 混合位宽 RAM

在 `ramTransactions` 声明 `"addressing": {"bitsPerLane": 8}`，可追溯同一时钟域内窄写宽读和宽写窄读。较宽端口的地址标识存储字，窄端口地址的低位依序选择字内位置。较宽与较窄的数据宽度比须为 2 的幂，窄端口地址相应多出选择位。两端口数据宽度须能按 `bitsPerLane` 整分，每个写掩码位可以控制一组完整的 lane。Yosys 的同步宽读示例用高位字地址和低位字节号拼出四个存储位置。[Yosys 异宽端口示例](https://github.com/YosysHQ/yosys/blob/a6893422070da115bc19b0ff1c9efe5367f29088/docs/source/using_yosys/synthesis/memory.rst#L563-L582)

`ram-transactions.json` 保存原始 `addressBits`、规约后的 `wordAddressBits` 和低位 `selectorBits`。`expected.lanes[]` 中的 `lane` 指读响应里的位置，`wordLane` 指存储字里的位置，`writeLane` 指来源写数据里的位置。对同时读写的请求，先确认字地址相同，再核对读范围与启用的写 lane 是否重叠。可能写入只影响与可见地址位相容的字和 lane。报告保留实际 X/Z，缺少确定来源的预期显示为「未指定」。

窄写宽读练习在 76 ns 接受写字节 6 和读字 1，86 ns 采到 `0x44A52211`。其中 lane 2 来自 76 ns 的写入，另外三个 lane 保留各自较早的来源。同时写字节 `0x80`、读字 `0x00` 的场景用来检出截断高地址位造成的误旁路。独立评分板遍历 256 个字节地址，共 1,088 次比较。[窄写宽读配置](../scripts/rtl-check/examples/evaluation/mixed-width-ram/provenance.json)

宽写窄读练习在 46 ns 写字 1 的 lane 1 和 lane 3，同时请求字节 6。读端口选择的是 lane 2，56 ns 仍返回 `0x33`。56 ns 同址写掩码选中 lane 2 时，66 ns 返回 `0x45`。两种练习都在下降沿记录稳定的响应，在下一上升沿断言中检查记录值与 DUT 原值相同。GTKWave 保留两组信号。DigiKey 课程在 14:49 演示按时钟周期设置地址、使能并检查读回，用于对照请求与响应的时序。[宽写窄读配置](../scripts/rtl-check/examples/evaluation/mixed-width-ram-narrow-read.json) · [异宽溯源回归](../scripts/rtl-check/tests/ram-mixed-transactions.ps1) · [DigiKey 存储器课程](https://www.youtube.com/watch?v=CJVMFjonx_s&t=889s)

#### 同址读写保持读输出

当项目约定同沿重叠写入会保持整个读输出时，在 `ramTransactions` 设置 `readDuringWrite: "no_change"`。写掩码中的有效位仍提交存储写入。全零掩码允许本沿读出存储值。判定依据是项目声明的 RAM 行为和实际启用的写 lane。AMD 手册以端口输出锁存器为例说明了保持模式，Yosys 的单端口 RAM 示例把读出赋值放在写入条件的另一分支。[AMD NO_CHANGE](https://docs.amd.com/r/en-US/ug573-ultrascale-memory-resources/NO_CHANGE-Mode) · [Yosys RAM 推断示例](https://github.com/YosysHQ/yosys/blob/a6893422070da115bc19b0ff1c9efe5367f29088/docs/source/using_yosys/synthesis/memory.rst#L389-L409)

同一时钟域的 RAM 波形账本在请求接受沿记录 `capture.action` 和 `capture.source`，在交付沿记录 `response.tick`。有流水线时，保持的读捕获可能还在等待交付。声明 `readResetBits` 时，按同域采样到的复位沿设置读输出预期，位串宽度与读数据相同。省略该项时，复位输出的预期标为「未指定」，直至下一次有足够证据的读捕获。`retainMemoryOnReset` 控制存储历史。Maven Silicon 的同步双端口 RAM 课程适合对照读写使能与寄存时序。[同步双端口 RAM 课程](https://www.youtube.com/watch?v=PfMDoH837kI&t=218s)

碰撞只可能发生时，逐 lane 比对保持值和本次读存储值。两个来源的四态值相同时可以进行比较，预期有分歧或缺少来源时标为「未指定」。`alternatives` 保留两种值，`priorSource` 记录先前读输出的来源。已经配对的响应仍用本次回放的实测值单独核对，原断言和独立验收决定通过状态。

练习在 56 ns 捕获 `0x1234`，该读在 86 ns 交付。66 ns 的碰撞已经保持这次捕获的值，并在 96 ns 交付 `0x1234`。96 ns 还有一次全零掩码写，读端口正常捕获 `0xAB34`，126 ns 读回。清单可注入读优先替代和零掩码误保持两种缺陷。独立验收遍历不同的读写地址组合与四种掩码，共 144 次比较。[运行配置](../scripts/rtl-check/examples/evaluation/ram-no-change/rtlcheck.json) · [变异练习](../scripts/rtl-check/examples/evaluation/ram-no-change.json) · [回归脚本](../scripts/rtl-check/tests/ram-no-change.ps1)

### 从 SPI 引脚核对接收字

配置 `waveformAcceptance.spi` 和 `verifyVcd: true`，绑定物理 `sclk`、`chipSelect`、`mosi`、可选 `miso`，再声明 `mode`、`wordBits` 和 `bitOrder`。模式 0 和 3 在上升沿采样，模式 1 和 2 在下降沿采样。位序影响字的数值排列，`bitSamples` 仍按物理采样顺序记录。Nandland 从机在片选释放时清空接收位计数，Anas Salah Eddin 的课程在 2:31 起对照四种模式的空闲电平和相位。[Nandland SPI 从机](https://github.com/nandland/spi-slave/blob/e12af3489df78d30dd745b00d163a3848bdcea69/Verilog/source/SPI_Slave.v#L57-L100) · [SPI 四种时钟模式课程](https://www.youtube.com/watch?v=7DOcpsBFHag&t=151s)

片选在 SCLK 处于稳定空闲电平时生效，释放时保留剩余未成字的位。采样沿所在时刻若数据同时改变，对照表显示 `?`，账本记录该位在时刻前后的引脚值。稳定的 `X` 和 `Z` 按原值保留。片选与 SCLK 同时变化、时钟多次变化或时钟电平未确定时，记录中断原因及物理位置。

可选 `publication` 指向接收输出的实际断言位置，声明该处记录的 `valid`、`data` 和 `line`。每个有效样本代表一笔交付。配对从观察到的复位开始，按顺序把较早完成的物理字与接收断言配对。若不确定的控制或发布可能隐藏一笔交付，账本保留未配对记录，并在下一次可见复位后恢复。对于有背压的接收接口，应在断言采样记录中以实际交付为准。仿真通过以原断言和独立验收为据。

模式 0 练习在一个片选窗口连续接收两字，第一个 MOSI 字在 320 ns 收齐，接收断言在 326 ns 采到 `0x96`。例中包含释放片选丢弃三位、字中途复位、带 X/Z 的线上字和相同时刻改变的数据位。最后一次片选释放发生在最后一个断言采样之后，解码仍会读到它。故障清单分别翻转采样沿和保留已取消片选的位计数，独立验收对每种模式比较 64 个字。[可运行配置](../scripts/rtl-check/examples/evaluation/spi-wire-rx/rtlcheck.json) · [故障清单](../scripts/rtl-check/examples/evaluation/spi-wire-rx.json) · [SPI 波形回归](../scripts/rtl-check/tests/spi-frames.ps1)

### I²S 串行输入与接收器发布的样本

单线 Philips I²S 用 WS 选择左右声道。先读接收器的采样沿、字长、时隙长度和输出延迟。WS 在新字 MSB 之前一个位时钟改变，跳变沿采到的 SD 仍属于前一时隙。分别给左右声道写入不同的首末位，在较长时隙的低位交替送入 0、1、X、Z。这样既能看出左右互换，也能区分取错一位与误取填充。Phil’s Lab 在 7:35 附近讲解了 16 位和 24 位音频对应的时隙配置。Zeroplus 的演示可用来对照逻辑分析仪的解码设置。[Phil’s Lab 音频课程](https://www.youtube.com/watch?v=zlGSxZGwj-E&t=455s) · [Zeroplus 时序解码演示](https://www.youtube.com/watch?v=NWT32WlY3sA&t=54s)

在 `waveformAcceptance` 中启用 `verifyVcd`，令 `i2s.location` 引用一个原测试台的 `vcdSampleEdge` 检查点。时钟、WS、SD 及可选复位均为 `signals` 中不同的标量。复位的 `active` 取整数 0 或 1。沿前值指该 VCD 时刻开始前的稳定值。如果测试台在同一时刻驱动数据并触发采样，须核对原断言的调度和采样日志，VCD 不能单独恢复时刻内的执行顺序。这个解码器使用 MSB 优先、WS=0 左、WS=1 右和固定时隙长度。若接口配置为左对齐、右对齐、DSP/TDM 或其他模式，应以该模式的帧格式解释。[可运行的 24/32 配置](../scripts/rtl-check/examples/evaluation/i2s-rx/rtlcheck.json)

```json
"i2s": {
  "location": "before",
  "wordSelect": "slots_tb.ws",
  "serialData": "slots_tb.sd",
  "wordBits": 24,
  "slotBits": 32,
  "reset": {"signal": "slots_tb.rst_n", "active": 0}
}
```

通过原断言和独立验收后，打开报告的 `stimulusPath` 或 `gtkwPath`。`i2sLedgerPath` 指向同次 VCD 解码的 `i2s-slots.json`，保存 VCD、RTL、测试输入的 SHA-256、时基、种子和原采样位置。`bitTicks` 按传输顺序保存每个串行位的采样刻度，乘 VCD 时基得到时间。`payloadBits` 和 `paddingBits` 均取自 BCLK 沿前的 SD。截断端点保留在 `trailingBits` 等计数中，长度异常、复位或控制未知中断可在 `issues` 查阅。若首末采样之间漏记 BCLK，则导出标为 `invalid_evidence`，诊断 VCD 可用于定位漏掉的边沿。DUT 预期与实测值仍查原断言行。

样例的第一个左字在 25 ns 由 WS 宣告。35 ns 采 MSB，265 ns 采有效末位，345 ns 在 WS 跳变沿采完最后一个填充位 Z。原断言于 346 ns 读到左声道 `0x800001`。第三个字的有效载荷含 Z 和 X，对照表及逐位记录都保留了它们。用 `rtl-evaluate.ps1 -Mode testbench -Manifest ./rtl-check/examples/evaluation/i2s-rx.json -ReuseControls` 比较测试台。静音用例放过四种故障。16/16 用例抓住相位和声道错误，24/32 再抓住误取填充，含短时隙和复位的独立用例抓住四种故障。[测试台与变异清单](../scripts/rtl-check/examples/evaluation/i2s-rx.json)

在同一组引脚上比较两个接收器时，按每个接口的有效指示对齐输出。Analog Devices 原始 VHDL 的时钟产生器与 RX 在 ModelSim 收到 128 个 24 位样本，故意提前一位后首字从预期 `0x800001` 变成 `0x000003`。PULP RX 设为单数据线、32 位、MSB 优先，先送一个静音时隙建立同步，再回放上述六个时隙的 192 个引脚采样。Icarus 与 ModelSim 均保留了完整的 32 位，包括填充中的 X/Z，其 FIFO 有效指示比样例晚一拍。[Analog Devices RX 固定版本](https://github.com/analogdevicesinc/hdl/blob/4cab7892fe5f6269701d201c37ef3096ebcd4cea/library/axi_i2s_adi/i2s_rx.vhd) · [PULP RX 固定版本](https://github.com/pulp-platform/udma_i2s/blob/aa3e698a56824493da3b9334f7236cc7f85699de/rtl/i2s_rx_channel.sv)

### 背压期间的 VALID 和载荷

当接口规格要求发送端在背压期间保持数据时，在 `waveformAcceptance.handshakes.channels` 的对应项设置 `holdWhileStalled` 为布尔值 `true`。在 `payload` 中列全数据、帧尾、标记等需要保持的引脚。未配置载荷时仅检查 VALID。采样位置仍须是启用 `verifyVcd` 的时钟沿检查点。[含输入和输出两个通道的配置](../scripts/rtl-check/examples/evaluation/cic-decimator/rtlcheck.json)

复位未生效且一个沿读到 VALID=1、READY=0 时，下一沿的 VALID 应为 1，全部所选载荷应逐位相同。下一沿 READY 拉高时也要核对。比较保留 X/Z，两个相同的 X 表示观察到相同的四态符号。复位有效会中止本次保持检查。控制信号不足以判断是否开始或继续保持时，结果记为未定。

`handshakeHolds` 按通道汇总。`stalledEdges` 为明确受背压的沿数，`possibleStallEdges` 为可能受背压的沿数。`held`、`violations`、`indeterminate` 和 `resetAborts` 统计前一沿到本沿的核对结果。末沿之后尚待采样的状态记录在 `pending`。发生变化时，`firstViolation.fromTick`、`tick` 和 `changes` 给出两沿及引脚的前后值，时间使用该账本的 VCD 时基。`handshakes.json` 中每个有前沿待核对条件的采样行均保留结论。已通过原断言的回放仍可发现这些违规，运行报告分别给出回放状态和观察结果。

#### 检查协议允许的撤销

接口规格允许撤销受阻请求时，在启用了 `holdWhileStalled` 的通道中配置 `holdCancellation`。`stalled` 取上一受阻沿，`withdrawal` 取当前沿。两个 `signal` 都要列入 `waveformAcceptance.signals`，宽度为一位，`active` 取 `0` 或 `1`。下面的 AHB-Lite 配置把 `address_idle` 定义为 `HTRANS == IDLE`。

```json
{
  "holdCancellation": {
    "stalled": {"signal": "ahb_switch_tb.HRESP", "active": 1},
    "withdrawal": {"signal": "ahb_switch_tb.address_idle", "active": 1}
  }
}
```

上一沿确认 VALID=1 且 READY=0，当前沿确认 VALID=0 时，两个条件同时满足才记为 `cancelled`。任一条件确定不满足就记为 `valid_dropped`。条件可能满足且含 X/Z 时记为 `unknown_hold_cancellation`。本沿 VALID 仍有效时检查载荷保持。复位中止按原有复位定义统计。用 `handshakeHolds.<通道>.cancellations` 查看总数，在 `handshakes.json` 中读该事件的 `fromTick`、`tick` 和 `cancellation` 两拍引脚。通过仍取决于原断言和独立验收。[撤销波形回归](../scripts/rtl-check/tests/ahb-interconnect.ps1)

#### 按上一受阻沿的条件允许指定字段变化

接口允许有效请求改变部分载荷时，在启用了 `holdWhileStalled` 的通道中用 `payloadChangeWhen` 声明字段。每个键是 `payload` 中的引脚，`signal` 是 `waveformAcceptance.signals` 中的单比特量，`active` 取 `0` 或 `1`。改址练习在上一受阻沿 `HRESP=1` 时允许 HADDR 变化。

```json
{
  "payloadChangeWhen": {
    "ahb_retarget_tb.HADDR": {"signal": "ahb_retarget_tb.HRESP", "active": 1}
  }
}
```

上一沿确认 `VALID=1`、`READY=0` 且本沿仍有效时，读上一沿的条件。发生变化且条件有效时记录到 `allowedChanges`。条件为 X 或 Z 时，观察到的变化进入 `uncertainChanges`。其他字段按原保持规则核对。配置了字节掩码的字段按选中位记录变化，掩码引脚本身也按其保持规则核对。请求撤销由 `holdCancellation` 核对，复位中止先按复位规则处理。

`allowedPayloadChangeEdges` 统计出现允许变化的采样沿。同一沿可能同时出现获准变化与另一字段的违规，分别读取 `allowedChanges` 和 `changes`。每条变化保存两拍原始值，带条件的变化同时保存上拍的 `condition`。验收结果由原断言与独立用例决定。[改址波形回归](../scripts/rtl-check/tests/ahb-retarget.ps1)

#### 按字节掩码检查背压保持

当接口规格允许 `TKEEP=0` 对应的数据字节变化时，在启用 `holdWhileStalled` 的通道中设置 `payloadMasks`。以下配置比较 16 位数据及其帧尾。

```json
{
  "valid": "hold_word_tb.out_valid",
  "ready": "hold_word_tb.out_ready",
  "holdWhileStalled": true,
  "payload": ["hold_word_tb.out_keep", "hold_word_tb.out_last", "hold_word_tb.out_data"],
  "payloadMasks": {"hold_word_tb.out_data": {"mask": "hold_word_tb.out_keep", "bitsPerLane": 8}}
}
```

把掩码和数据都列入 `payload`。数据宽度等于掩码宽度乘以 `bitsPerLane`，掩码最低有效位对应数据最低有效字段。两个沿都选中的字段参加数据保持核对。`TKEEP` 自身的确定位变化仍算违规。`TLAST` 等其余已选侧带照常核对。复位有效会中止前一沿的保持条件。

从 `holds.<通道>.maskStates.<数据>` 读取沿前掩码 `before`、`after` 和共同选中的 `comparedLanes`。每个采样行的 `pins` 和 VCD 保存未屏蔽的四态值。`changes.<数据>.lanes` 从最低有效字段按 0 编号。掩码或已选字段含 X/Z 时可分别得到 `unknown_payload_mask` 或 `unknown_masked_payload`。已确定的违反仍按 `violation` 报告。

样例的恢复沿为 25 ns。`MODE=0` 时无效高字节变化，低字节连续保持 `A1`。`MODE=5` 时低字节在该交付沿变成 `A0`，首个违规从 15 ns 指向 25 ns、字段 0。`MODE=7` 在同一沿用非阻塞赋值更新总线，保持检查取更新前的值。原测试台和独立验收决定工具的通过状态。[逐字节保持练习](../scripts/rtl-check/examples/evaluation/axis-keep-hold/rtlcheck.json) · [ZipCPU 保持属性](https://github.com/ZipCPU/wb2axip/blob/2e8d3bc2d26ddc33d1881022a2a2b9d3f0c16b9b/bench/formal/faxis_master.v#L125-L159)

### 异步帧 FIFO 的提交与双时钟握手

帧 FIFO 可以先写入多个字，再在接受好帧的末拍时一次公布整帧。提交结束指针可能一次跨越多个地址。本练习在源域保持二进制结束指针，用两级同步的一位翻转通知读域。读域从第二级收到通知后采入指针并回传确认。读指针每次交付只前进一步，使用寄存的 Gray 码回到写域以保护未读空间。[Verilog AXIS 帧提交与丢弃](https://github.com/alexforencich/verilog-axis/blob/48ff7a7e2ef782cf778d47910cf85835c64b1bce/rtl/axis_async_fifo.v#L431-L459) · [ZipCPU FIFO 读指针同步](https://github.com/ZipCPU/wb2axip/blob/51d9353818c20bd03daa9b4ecc281aea1a36ec3a/rtl/afifo.v#L154-L211) · [跨时钟请求与确认课程 1:02](https://www.youtube.com/watch?v=DLdzmNkSfG8&t=62s)

在回放中，66 ns 的读端仍有 `m_valid=0`。146 ns 两个上升沿重合，写端接收下一帧的 `0x41`，读端同时交付已提交帧的 `0x31`。两条记录都从各自时钟的沿前值取证。366 ns 的共同复位中止读端待交付的帧。376 ns 读端先解除复位，写端仍处于复位。[公开用例与完整配置](../scripts/rtl-check/examples/evaluation/axis-frame-cdc/rtlcheck.json)

用 `waveformAcceptance.handshakes.domains` 为每个有独立时钟或复位的组声明 `location`、可选 `reset` 和 `channels`。各域的 `location` 指向自己的 `vcdSampleEdge`，各通道名在组间保持唯一。单时钟时可在 `handshakes` 下直接写这三个字段。组内可使用背压保持、掩码和撤销条件。

同一份 VCD 按各域首末采样之间的时钟沿核对。`handshakes.json` 的 `domains.<域名>` 记录本域时钟、采样范围、计数、逐拍引脚及保持结果。同刻有两个时钟沿时，每域各保存一条记录。中间某沿缺少本域观察记录时，报告指明域和缺失时刻，波形状态为 `invalid_evidence`。完整运行报告继续按通道给出 `handshakeCounts` 和 `handshakeHolds`。查原断言和独立计分板确定 RTL 是否通过。

练习要求丢弃坏帧和超长帧，回收其槽位，保留已公布帧及 X/Z。系统复位同时清空两域，两侧可按各自时钟释放。三组独立计分板比较 51 帧、141 个输出字，确认另外 45 帧未交付。七种故障覆盖提前提交、错误帧外泄、读端提前前进、首级同步值误用、超长后未回收、写满覆盖和 Z 变 X。[练习清单](../scripts/rtl-check/examples/evaluation/axis-frame-cdc.json)

```powershell
pwsh -NoProfile -File "$toolkit/rtl-check.ps1" check -Config "$toolkit/examples/evaluation/axis-frame-cdc/rtlcheck.json" -OutDir ./frame-check
pwsh -NoProfile -File "$toolkit/tests/axis-frame-cdc.ps1" -ModelSimBin <ModelSim目录> -QuartusMap <quartus_map.exe路径> -Yosys <yosys路径> -EvidenceDir ./frame-evidence
```

Yosys 结构检查覆盖两根提交与确认控制线、三位 Gray 读指针及它们的各自两级同步寄存器。Quartus 功能网表可复跑两域断言。上板时还需按器件时钟检查 Gray 总线偏斜、提交总线的稳定时间和复位约束。

### AXI-Stream 位宽转换与空帧尾

16 位转 8 位练习先传低位有效字节，再传高位有效字节。输入只保留一个字节时，把 TLAST 放在该字节上。两字节均被屏蔽且 TLAST 置位时，用一次 `TKEEP=0, TLAST=1` 的握手保留帧尾。按接口规格处理有效字节和空帧尾。Taxi 的降宽实现用剩余 TKEEP 判断何时携带 TLAST，课程在 2:16 讲解握手规则。[Taxi 位宽转换](https://github.com/fpganinja/taxi/blob/master/src/axis/rtl/taxi_axis_adapter.sv#L226-L264) · [FPGAs for Beginners 握手课程](https://www.youtube.com/watch?v=GyYmSZZor1s&t=136s)

独立计分板从输入握手依序记录有效字节和帧尾。它只在输出握手时消费相应事件，复位清空待发事件。用下列命令在固定的三个故障和四种测试组合上比较覆盖。[练习清单](../scripts/rtl-check/examples/evaluation/axis-narrow.json) · [测试与写回复核](../scripts/rtl-check/tests/axis-narrow.ps1)

```powershell
pwsh -NoProfile -File ./rtl-check/rtl-evaluate.ps1 -Mode testbench -Manifest ./rtl-check/examples/evaluation/axis-narrow.json -ReuseControls
```

整字测试放过三个故障。背压场景检出提前推进，部分字节场景检出低字节丢失 TLAST。下一包首字节为 `04` 时，独立计分板仍在等上一包的空帧尾，从而检出公开场景漏过的第三个故障。选用 `lose-low-byte-last` 进行 `-Mode repair`，用成功预览的 `handshakes.json` 和对照表核对 25 ns、35 ns 的背压，以及 45 ns、65 ns 交付的 `3e` 和 `7c`。输入屏蔽字节的 X/Z 保留在原波形中。

### AXI-Stream 帧长的饱和和结果替换

只在 `TVALID && TREADY` 时累加 `TKEEP` 的有效字节。接受 `TLAST` 后登记一个帧长结果，零掩码可以结束一帧，也可以产生空帧。使用宽于结果的中间和。恰好达到最大值时溢出为 0，超过时计数保留最大值且溢出为 1。被背压的结果保持数据与溢出位，旧结果握手和新帧末拍握手可以同沿发生。本练习对任意二进制 `TKEEP` 逐位计数。[帧统计的握手结构](https://github.com/alexforencich/verilog-axis/blob/48ff7a7e2ef782cf778d47910cf85835c64b1bce/rtl/axis_stat_counter.v#L233-L252)

公开用例在 95 ns 核对长度 15、溢出 0。在 145 ns 接收已溢出的结果并接受下一空帧的末拍。155 ns 实测新结果长度 0、溢出 0。独立计分板穷举每种掩码，覆核 238 帧共 1,358 个字节，并用较短计数位宽检测单拍计数先截位的故障。[公开波形配置](../scripts/rtl-check/examples/evaluation/axis-frame-length/rtlcheck.json) · [七种故障](../scripts/rtl-check/examples/evaluation/axis-frame-length.json)

两套形式配置都在复位约束下检查 7 步。参考模型按数学字节数累加，并保留超限的独立状态。核对握手、有效结果、饱和值和溢出位，同时要求精确上限、饱和、背压和结果替换四个场景可达。4 位配置最早第 6 步达到精确上限，2 位配置最早第 3 步达到。查 `covers[].earliest` 和 `replay.traces[]` 确认求解步与原生采样。将比较从 `>` 变成 `>=` 后，`correct_overflow` 的回放会显示 2 位结果计数 3、溢出 1。[4 位形式配置](../scripts/rtl-check/examples/evaluation/axis-frame-length/formal-wide.json) · [2 位形式配置](../scripts/rtl-check/examples/evaluation/axis-frame-length/formal-narrow.json) · [FOSSi 有界检查和计数器课程 11:44](https://www.youtube.com/watch?v=H3tsP9tjYdY&t=704s)

### 区分触发同一断言的帧长故障

原帧长测试台在 95 ns 检查长度为 15、溢出为 0 的结果。下列三种改动都会在这里报出长度 15、溢出 1。两组新激励都在各自仿真的 55 ns 检查结果，分别去掉了背压和接近饱和的条件。

| 故障副本 | 原用例 95 ns | 无背压的 15 字节帧 | 首拍受阻一次的 3 字节帧 |
| --- | --- | --- | --- |
| 达到上限就报溢出 | 溢出 1 | 溢出 1 | 通过 |
| 重复计入受阻的首拍 | 溢出 1 | 通过 | 长度 6 |
| 两项同时存在 | 溢出 1 | 溢出 1 | 长度 6 |

在短帧用例中，前一个空结果占用输出槽。25 ns 的 `s_keep=1011` 尚未握手。35 ns 首拍被接收，贡献 3 个字节。45 ns 的空尾拍只结束帧。沿用 [verilog-axis 帧长监视器的握手条件](https://github.com/alexforencich/verilog-axis/blob/48ff7a7e2ef782cf778d47910cf85835c64b1bce/rtl/axis_frame_len.v#L81-L97)，本地规格还要求处理带空洞的掩码，并在输出被阻塞时保持结果。[握手顺序课程片段](https://www.youtube.com/watch?v=GyYmSZZor1s&t=136s) · [公开对照激励](../scripts/rtl-check/examples/evaluation/axis-frame-length/axis_length_probe_tb.sv) · [原验收和回放配置](../scripts/rtl-check/examples/evaluation/axis-frame-length/discriminate.json)

```powershell
pwsh -NoProfile -File './rtl-check/rtl-evaluate.ps1' -Mode testbench -Manifest './rtl-check/examples/evaluation/axis-length-diagnosis.json' -ReuseControls -Parallelism 2 -Json
```

在 `profileComparison.samePublicFailures` 里找 `profileId=original`，从 `contrasts` 读取已运行且能区分这些改动的测试。只比较同配置、同正确对照输入及公开断言位置、时间、单位、消息均相同的记录。每项对照分别列出 `publicDetected` 和 `survived`。未得出结论的记录和独立验收才检出的故障留在原矩阵中。第四种改动会先截短单拍计数，三个公开组合都通过，2 位独立计分板仍会检出。

用 `-Mode repair -CaseId blocked-and-limit` 练习同时修复两处。复验保留原帧长测试台和三组独立计分板，波形取自原 `combined` 用例。新增对照仿真的时刻应在各自的日志中核实。[练习清单](../scripts/rtl-check/examples/evaluation/axis-length-diagnosis.json) · [双仿真器回归](../scripts/rtl-check/tests/axis-length-diagnosis.ps1)

### 异步 FIFO 的目的端跳步与停钟复位

在[双时钟练习](../scripts/rtl-check/examples/evaluation/async-fifo-flags/gray.json)中，源指针每次接受请求只增加 1，目的端时钟可能在此期间停顿。用两个断言位置和 `waveformAcceptance.grayCrossings` 将源端指针与目的级联寄存器按真实时刻对齐。读 `grayCrossingLedgerPath` 指向的证据，以 `stageCaptureTicks` 追踪每级数据最初被采样的时刻。

| 时刻 | 要核对的行为 |
| --- | --- |
| 260、270、280 ns | 写指针的 Gray 码依次更新为 101、100、000，完成回绕 |
| 290、300 ns | 读端首级从 111 跳到 000，下一个读沿二级才取到 000 |
| 350、360 ns | 写端观察到读指针同样的三位变化 |
| 530 ns | 两域都接受操作，但每个首级仍采样沿前指针 |
| 555 至 557 ns | 两个时钟都停，异步低脉冲清除两个未读字 |
| 570 ns | 恢复后只接受新写入，空读仍受阻 |

[八道练习](../scripts/rtl-check/examples/evaluation/async-fifo-gray.json)分别在双时钟高电平停顿、低电平停顿和原独立记分板下评测。高电平停顿有助于发现被时钟电平屏蔽的复位，以及误把复位释放变为额外时钟沿的设计。只检查同步器级数无法排除所有此类错误。

```powershell
$gray = './rtl-check/examples/evaluation/async-fifo-flags/gray.json'
pwsh -File ./rtl-check/rtl-check.ps1 check -Config $gray -Json
pwsh -File ./rtl-check/rtl-evaluate.ps1 -Mode testbench -Manifest ./rtl-check/examples/evaluation/async-fifo-gray.json -ReuseControls -Parallelism 2 -Json
pwsh -File ./rtl-check/tests/gray-crossings.ps1
pwsh -File ./rtl-check/tests/async-gray-formal.ps1
```

[归纳与最短轨迹练习](../scripts/rtl-check/tests/async-gray-formal.ps1)在二值数字模型下检查源端更新、双级历史、注册标志和异步清零，再回放八条见证。时钟可同时上升或暂停。结论限于该控制模型，物理同步可靠性、布线偏斜和复位释放仍需另外检查。对照 [OpenTitan 寄存写指针](https://github.com/lowRISC/opentitan/blob/master/hw/ip/prim/rtl/prim_fifo_async.sv#L66-L80)、[同步器级联](https://github.com/dpretet/async_fifo/blob/master/rtl/sync_w2r.v#L18-L27)和[相邻 Gray 编码课程](https://www.youtube.com/watch?v=0LVHPRmi88c&t=525s)。

### 同步 FIFO 的同址替换与复位

[深度 1、3、5 的边界配置](../scripts/rtl-check/examples/evaluation/queue/boundary.json)适用于空时无旁路、满时可以同拍读写的同步队列。按原测试台在时钟沿前检查旧队首，再更新参考队列。深度 5 时的重点如下。

| 时刻 | 核对事项 | 预期 |
| --- | --- | --- |
| 25 ns | 空队列接收 | 输出仍无效 |
| 75、85 ns | 满载受阻 | 保持 (42,0)，输入不得覆盖旧字 |
| 95 ns | 满时恢复 | 交付 (42,0)，接收 (165,1) |
| 145 ns | 同一槽位再次写入 | 交付 (165,1)，接收 (165,0) |
| 195 ns | 排空 | 交付 145 ns 写入的 (165,0) |
| 315 ns | 受阻且输入仍有效时同步复位 | 沿前仍有 (224,0)，沿后取消全部 5 项 |
| 325、335 ns | 恢复 | 先接收再交付 (126,1) |

`waveformAcceptance.orderedPipeline.fifo` 用 `depth` 指定容量，`fields` 一一映射两端的载荷。报告的 `fifoSummary` 汇总交付、受阻和不确定项，`ordered-pipeline.json` 的 `fifo.edges` 记录每个检查沿的预期、实测与来源。已知位冲突报 `mismatch`，只有 X/Z 等不确定信息时标为 `inconclusive`。该诊断独立于测试台和独立验收的判定。

```powershell
$queue = './rtl-check/examples/evaluation/queue'
pwsh -NoProfile -File ./rtl-check/rtl-check.ps1 check -Config "$queue/boundary.json" -Json
pwsh -NoProfile -File ./rtl-check/rtl-evaluate.ps1 -Mode testbench -Manifest "$queue-boundary.json" -ReuseControls -Parallelism 2 -Json
pwsh -NoProfile -File ./rtl-check/tests/queue-boundary.ps1
pwsh -NoProfile -File ./rtl-check/tests/queue-boundary-formal.ps1
```

[八道故障练习](../scripts/rtl-check/examples/evaluation/queue-boundary.json)覆盖地址位宽、满载替换、帧尾遗漏和复位。原配置能放过其中三个错误。[有界检查](../scripts/rtl-check/tests/queue-boundary-formal.ps1)需要带 `read_slang` 的 Yosys 和 Icarus，分别检查 8 位数据、深度 1 的 6 步和深度 5 的 13 步，并用 Icarus 回放 6 条可达轨迹。

先核对[单项 FIFO 的旁路选项](https://github.com/lowRISC/opentitan/blob/master/hw/ip/prim/rtl/prim_fifo_sync.sv#L65-L83)和[读存储器方式](https://github.com/bespoke-silicon-group/basejump_stl/blob/master/bsg_dataflow/bsg_fifo_1r1w_small.sv#L3-L16)。[空满判定课程](https://www.youtube.com/watch?v=k13iGkDYStk&t=486s)和[指针差课程](https://www.youtube.com/watch?v=Nnl-ayl3W-Q&t=1360s)可用来复习地址与占用的区别。深度 5 时需在地址 4 之后显式回绕。

### 奇数位宽与互相掩盖的 FIR 故障

参数化计算中若出现整数除法，至少选一组不能整除的合法输入。原 FIR 用例的公开数据为 8 位，独立计分板跑 4、8、12 位。把位宽 W 写成 `2*(W/2)`，这些配置全都通过，5、7、9、11 位会少一位。[跨位宽配置](../scripts/rtl-check/examples/evaluation/symmetric-fir/widths.json)保留原公开用例，增加 5 位短序列，并将独立验收扩展到连续的 4 至 12 位。

在[四样本测试台](../scripts/rtl-check/examples/evaluation/symmetric-fir/fir_width_tb.sv)中，依次在 15、25、35、45 ns 接收四个样本。连续就绪时，65 ns 的输出对应最后一个输入。两种激励各自从复位开始。

| 输入 | 正确结果 | 累加器少一位 | 预加器少一位 | 两处都少一位 |
| --- | --- | --- | --- | --- |
| −16、−16、−16、−16 | −16 | 15 | −9 | −9 |
| −16、0、−16、0 | −8 | −8 | 0 | 0 |

第一行的精确分子是 −272。正常路径先除以 16 得 −17，再饱和至 −16。累加器窄了一位时分子回绕成 240。若仅预加器少一位，中间两项之和 −32 变成 0，分子为 −144。后一种错误还会遮住前一种。

设 H 为 2 的 W−1 次方。两个被窄化的预加结果都落在 −H 至 H−1。按绝对系数和 10+4+1 推导，分子的绝对值至多 15H，少一位的 W+4 位有符号累加器仍能容纳。只修复预加器后，重新送第一行，输出 15 就能暴露第二处错误。

[故障矩阵](../scripts/rtl-check/examples/evaluation/symmetric-fir-widths.json)中，同一断言下的两组 `contrasts` 都为空。[归纳检查](../scripts/rtl-check/tests/fir-width-masking.ps1)对 5、7、9、11 位分别验证，初始同步复位后，两种含预加器截位的设计在共同二态输入下，握手和有效输出相等。允许空拍、背压和后续复位。无效载荷及 X/Z 不在这项证明范围内。

```powershell
$fir = './rtl-check/examples/evaluation/symmetric-fir'
pwsh -NoProfile -File ./rtl-check/rtl-check.ps1 check -Config "$fir/widths.json" -Json
pwsh -NoProfile -File ./rtl-check/rtl-evaluate.ps1 -Mode testbench -Manifest "$fir-widths.json" -ReuseControls -Parallelism 2 -Json
pwsh -NoProfile -File ./rtl-check/tests/fir-width-masking.ps1
pwsh -NoProfile -File ./rtl-check/rtl-check.ps1 check -Config "$fir/sums.json" -TimeoutSeconds 240 -Json
```

[分子遍历](../scripts/rtl-check/examples/evaluation/symmetric-fir/fir_sums_tb.sv)为每种位宽从 −20H+2 到 20H−18 的每个分子构造一个合法五样本输入，检查最终输出、过渡输出和排空。9 种位宽合计 163,349 个位宽与分子组合、816,745 个输出。每个组合取一个窗口。还需配合四位全窗口穷举、停顿与复位测试。[双仿真器回归](../scripts/rtl-check/tests/fir-sums.ps1)也检查丢掉最后一项或额外输出时能否报错。

参考 [verilog-axis 优先编码器](https://github.com/alexforencich/verilog-axis/blob/48ff7a7e2ef782cf778d47910cf85835c64b1bce/rtl/priority_encoder.v#L47-L61)先补齐数据再成对分组的做法。它处理单比特请求，FIR 的有符号量需保留符号和进位。[Shane Oberloier 演示索引上限与实际位数](https://www.youtube.com/watch?v=vTt_sC9f6xc&t=99s)，[The Rising Phoenix 演示实例化时覆盖默认位宽](https://www.youtube.com/watch?v=6V5bUI9sHNg&t=246s)。

### 有符号对称 FIR 的舍入、背压与复位

[五抽头练习](../scripts/rtl-check/examples/evaluation/symmetric-fir/spec.txt)用两级寄存器实现 `[-1,4,10,4,-1]/16`。先把 64 和四个零依次送入，输出依次为 -4、16、40、16、-4。再用满幅数据检查预加器与饱和，用半整数检查舍入，用背压检查两级之间的样本归属。

| elastic 观察点 | 可复核的结论 |
| --- | --- |
| 25 ns 输入 64，45 ns 首次看到 -4，65 ns 才交付 | 首次有效延迟 2 拍，交付延迟 4 拍 |
| 35 ns 接收的零在 75 ns 首次输出 16 并交付 | 已等待前一个输出，自己的受阻拍数为零 |
| 105 ns 同步复位 | 沿前原断言仍检查到 7。85 ns 和 95 ns 接收的两项都取消 |
| 115 ns 输入 8，135 ns 交付 0 | 历史清零后分子为 -8，除以 16 得到 -0.5，按最近偶数取 0 |

[验收配置](../scripts/rtl-check/examples/evaluation/symmetric-fir/rtlcheck.json)的 `waveformAcceptance.orderedPipeline` 仅用于同域、保序、每个输入对应一个输出且复位清空在途结果的接口。按 `handshakes` 的通道名和复位定义，从 VCD 沿前引脚配对。报告的 `orderedPipelineLedgerPath` 给出输入、首次有效和交付的时刻与载荷。`expectedEdges=17` 包含空拍、复位和排空。配对不能代替数值断言。公开用例无随机种子。独立计分板对 4、8、12 位分别用种子 3167、137、9511。

```powershell
$base = './rtl-check/examples/evaluation/symmetric-fir'
pwsh -NoProfile -File './rtl-check/rtl-check.ps1' check -Config "$base/rtlcheck.json" -Json
pwsh -NoProfile -File './rtl-check/rtl-evaluate.ps1' -Mode testbench -Manifest "$base.json" -ReuseControls -Parallelism 2 -Json
pwsh -NoProfile -File './rtl-check/rtl-check.ps1' check -Config "$base/exhaustive.json" -TimeoutSeconds 180 -Json
pwsh -NoProfile -File './rtl-check/rtl-check.ps1' check -Config "$base/formal.json" -TimeoutSeconds 180 -Json
```

八个故障分别经过四组公开激励和独立验收。若 85 ns 满幅检查预期 127、实测 95，再看半整数激励的 145 ns。预期 -2、实测 -1 暴露第二个故障。累加器位宽写死的版本通过所有公开激励，独立 12 位验收在 74 ns 报出预期 -640、实测 -128。修复只改 RTL，保留原测试和独立计分板。

穷举覆盖 4 位输入的全部 1,048,576 种五样本窗口。另用 Yosys 在 4 位、深度 8 下检查容量、有效性、数值与受阻保持，要求达到负半整数、正负饱和、满载替换和满载复位五个覆盖点。[Quartus 与 Gowin 功能网表](../scripts/rtl-check/tests/symmetric-fir-netlists.ps1)绑定 `fir_tb.dut`，复用同一公开用例，无 SDF 延迟。其他位宽、任意长握手序列和物理时序需要单独验收。

练习借鉴了 [ZipCPU 的脉冲和溢出测试](https://github.com/ZipCPU/dspfilters/blob/16d7dc3b23af167759693da9caff7c7111805873/bench/cpp/filtertb.h#L128-L162)、[Haber 的有符号数据说明](https://www.youtube.com/watch?v=3NAnW3HShpY&t=1661s)以及 Winzker 对[激励和期望值的分离](https://www.youtube.com/watch?v=wTIHEX7WWvg&t=183s)与[计算延迟对齐](https://www.youtube.com/watch?v=wTIHEX7WWvg&t=243s)的演示。系数、两级握手协议和舍入规则由本练习定义。

### 有符号 CIC 抽取

给每个成功接收的输入样本编号。N 阶 CIC 的直流增益为 (R×M) 的 N 次方，R 为抽取率，M 为低速梳状级的差分延迟。用 N 个长度 R×M 的全 1 序列做离散卷积，可以直接从输入历史求出参考值。用单次脉冲定位抽取相位，正负满幅检查符号扩展和位增长，用输入空拍检查计数使能。还要按具体设计核对结果寄存器的延迟和输出缩放。TI 的课程在 0:37 说明了积分、抽取和梳状级的顺序，Phil’s Lab 在 3:30 和 5:01 分别讲解了降采样与抗混叠滤波。[TI Sinc 滤波器课程](https://www.youtube.com/watch?v=B-H1a5sgBSw&t=37s) · [Phil’s Lab 抽取课程](https://www.youtube.com/watch?v=8RbUSaZ9RGY&t=210s)

本练习输出未缩放的补码。N=2、R=3、M=1 的参考系数为 `[1,2,3,2,1]`，使用编号 2、5、8 等输入对应的卷积结果。在健康回放中，48 个输入对应 16 个交付，输出受背压的 29 对相邻采样沿均保持。一次只在阻塞时翻转数据的变异仍能通过所有交付值检查，却在恢复 READY 的 9 个边界出现保持违规。首次是 135 ns 的 `010001111111` 到 145 ns 的 `101110000000`，12 位补码分别为 1151 和 −1152。参考模型仍预期 −1152。[故障与测试台清单](../scripts/rtl-check/examples/evaluation/cic-decimator.json)

`waveformAcceptance.signedSignals` 接受所选信号的完整路径列表。在 `stimulus.md` 中，已知位按信号全宽作补码显示，含 X、Z 或部分未指定位的向量按原位显示。VCD、采样日志和握手记录可逐位核对。独立用例以三组阶数、延迟和抽取率各检查 2048 个传输，覆盖复位丢弃输出和不完整输入组。另有 4 位输入、二阶、二倍抽取的七步有界证明，以独立的 `[1,2,1]` FIR 检查数量、数值和背压，要求负数受阻后交付以及空拍后完成一组的覆盖见证。[滤波器规格](../scripts/rtl-check/examples/evaluation/cic-decimator/spec.txt) · [有界验证配置](../scripts/rtl-check/examples/evaluation/cic-decimator/formal.json)

移植到开源实现时，单独核对它的传输相位和归一化。对 Forencich 的原始 RTL，用三组 N/M/R 各送入 4096 个样本，按其积分及梳状流水延迟与直接卷积对齐后逐字一致。将参考相位提前一个有效样本，三组都在非零脉冲响应处失配。Ettus 的四阶缩放器按速率选择右移量。实测直流输入 32767 在 R=3 时经 7 位右移得到 20735，R=16 得到 32767。其采样分频器在 R=3 时，经关闭使能装载初值后在第 3 个快采样脉冲输出，复位后直接保持使能则在第 256 个脉冲首次输出。[Forencich 抽取器](https://github.com/alexforencich/verilog-dsp/blob/67c3ed7be5dc88c375780257caa0fffdd27a63dd/rtl/cic_decimator.v) · [Ettus 缩放器](https://github.com/EttusResearch/fpga/blob/9647d3ca2d6b3d7c224f5617919960e679820ea5/usrp3/lib/dsp/cic_dec_shifter.v) · [Ettus 采样分频器](https://github.com/EttusResearch/fpga/blob/9647d3ca2d6b3d7c224f5617919960e679820ea5/usrp3/lib/dsp/cic_strober.v)

在 Cyclone IV E 和高云 GW1NR-9C 上复查同一设计时，可以让 Icarus 把原测试台的 `audio_tb.dut` 绑定到厂商生成的功能网表。Quartus II 13.0.1 需要显式的 `genvar` 和 `generate … endgenerate` 循环，Cyclone IV E 网表使用安装目录的 `altera_primitives.v`、`cycloneive_atoms.v`。高云使用布局布线后的网表及 `gw1n/prim_sim.v`。两种工具复跑同一 `held-word` 用例，种子为 19，应看到 48 次输入、16 次交付、29 个输出阻塞周期。报告中有实际绑定的网表、原测试台摘要和仿真日志。[跨厂商网表回归](../scripts/rtl-check/tests/cic-netlists.ps1)

从 Skill 的 `scripts/` 目录运行以下命令，在 `PATH` 中搜索两个厂商工具并保留结果。也可以用 `-QuartusMap` 或 `-GowinShell` 指定可执行文件路径。

```powershell
pwsh -NoProfile -File ./rtl-check/tests/cic-netlists.ps1 -EvidenceDir ./cic-netlists
```

## 运行本地回归

```powershell
pwsh -NoProfile -File ./rtl-check/tests/smoke.ps1
pwsh -NoProfile -File ./rtl-check/tests/repair.ps1
pwsh -NoProfile -File ./rtl-check/tests/regressions.ps1
pwsh -NoProfile -File ./rtl-check/tests/batch.ps1
pwsh -NoProfile -File ./rtl-check/tests/evaluation.ps1
pwsh -NoProfile -File ./rtl-check/tests/waveform.ps1
pwsh -NoProfile -File ./rtl-check/tests/waveform-acceptance.ps1
pwsh -NoProfile -File ./rtl-check/tests/modelsim-waveform-acceptance.ps1
pwsh -NoProfile -File ./rtl-check/tests/waveform-sample-edges.ps1
pwsh -NoProfile -File ./rtl-check/tests/waveform-sample-events.ps1
pwsh -NoProfile -File ./rtl-check/tests/waveform-drive-events.ps1
pwsh -NoProfile -File ./rtl-check/tests/waveform-drive-sources.ps1
pwsh -NoProfile -File ./rtl-check/tests/modelsim.ps1
pwsh -NoProfile -File ./rtl-check/tests/synthesis.ps1
pwsh -NoProfile -File ./rtl-check/tests/timing.ps1
pwsh -NoProfile -File ./rtl-check/tests/board.ps1
pwsh -NoProfile -File ./rtl-check/tests/pango.ps1
pwsh -NoProfile -File ./rtl-check/tests/vendors.ps1
pwsh -NoProfile -File ./rtl-check/tests/gowin-timing.ps1
pwsh -NoProfile -File ./rtl-check/tests/equivalence-input-holds.ps1
pwsh -NoProfile -File ./rtl-check/tests/shortest-witness.ps1
```

ModelSim 回归可用 `-ModelSimBin` 指定程序目录，混合模拟器用例也需要 Icarus。Quartus 回归需要本机支持 Cyclone IV E 的 `quartus_map`。板级和时序回归还需同目录的 `quartus_fit` 和 `quartus_sta`。未找到相应工具时会跳过对应回归，也可用 `-QuartusMap` 指定映射程序。

Pango 回归使用 PATH 中的 `pds_shell`，也可用 `-PdsShell` 指定路径。

厂商适配回归可用 `-GowinShell` 指定 `gw_sh`，追加真实综合、布局布线和错误定位检查。

Gowin 时序回归使用 `PATH` 中的 `gw_sh`，也可用 `-GowinShell` 指定。用例包含 20 ns 通过、0.5 ns 的 setup 失败、保持时间门槛及错误时钟。

输入保持回归使用 `yosys` 或 `yowasp-yosys` 和 Icarus。Yosys 可用 `-Yosys` 指定，回归涵盖两种复位极性、独立通道和可达反例回放。
