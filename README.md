# RTL 检查与 Codex 自动修复

用 Icarus Verilog 或 ModelSim 编译和仿真 Verilog/SystemVerilog 工程。检查失败时，Codex 可以根据公开测试日志提出 RTL 修改。先看候选差异，完成回归和独立验收后再决定是否写回。可选的 GTKWave 回放用于人工复核。

## 从零跑通计数器

在仓库根目录运行。Windows 只需自带的 PowerShell 5.1 即可启动。以下命令无需管理员权限，也不会调用模型。

```powershell
$shell = powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File ./tools/bootstrap.ps1 -UserTools -Icarus
if ($LASTEXITCODE) { throw '工具准备失败，请检查上面的错误' }
& $shell -NoProfile -File ./rtl-check/rtl-check.ps1 doctor
& $shell -NoProfile -File ./rtl-check/rtl-check.ps1 check -Config ./rtl-check/examples/evaluation/counter/waveform-acceptance.json -OutDir ./tmp/counter
```

若已有 PowerShell 7.2+、`iverilog` 和 `vvp`，可直接设置 `$shell = 'pwsh'`，执行最后两行。Linux 需自行安装工具。预期得到 `passed` 和 `waveformAcceptance.status=ready`。打开报告列出的 `stimulus.md`，在 36 ns 查到 `count=1`，在 2596 ns 查到从 255 回绕到 0。装有 GTKWave 时可手动执行报告中的命令。

### 找到工具或定位缺失项

- `bootstrap.ps1` 只补缺少的组件，返回可用的 PowerShell 路径。新装默认放在仓库的 `.tools/`，`-UserTools` 改为 `$HOME/.rtl-check/tools/`，便于仓库和已安装的 Skill 共用。已有可用组件时不搬迁、不覆盖。工具仅加入运行进程的 PATH。
- Windows 5.1 可直接启动 `rtl-check.ps1` 和 `install-skill.ps1`。它们和 MCP 依次查找显式路径（`-Pwsh` 或 `--pwsh`）、PATH、工具包旁的 `.tools/pwsh/` 及用户目录下的 `pwsh/`。显式路径无效会报错。实际检查、评测和回归需要 PowerShell 7.2+。可将 `RTL_CHECK_TOOL_HOME` 设为绝对路径来替换用户工具目录。
- 下载包在解压前核对 [固定的 SHA-256](tools/bootstrap.ps1)。离线可加 `-OfflineDirectory <目录>`，放入 `PowerShell-7.6.10-win-x64.zip`（ARM64 用 `win-arm64`）。需要安装 Icarus 时再放 `iverilog-v12-20220611-x64_setup.exe` 和 `innoextract-1.9-windows.zip`。Icarus 包为 Windows x64，附 GTKWave。

`doctor -Profile check|fast|events|repair -Json` 输出工具路径、可获取的版本和缺失原因。必需项可用返回 0，缺失或探测失败返回 2。`located` 仅代表找到文件。诊断不会启动 GUI、申请厂商许可或调用模型。

| 配置 | 在基本检查上增加的验证 |
| --- | --- |
| `check`（默认） | 确认当前 PowerShell、Icarus 编译器和运行时 |
| `fast` | 检查 Yosys 或 YoWASP Yosys 的版本，实际等价性由快速回归验证 |
| `events` | 用 Icarus 开发文件和本机 C 编译器实际构建波形事件 VPI |
| `repair` | 检查 Codex CLI 版本，不验证登录或服务可用性 |

Windows 可将 MinGW GCC 和 Verilator 分别放入用户工具目录的 `gcc/bin/`、`verilator/bin/`，或使用 PATH。若要安装与 CI 一致的 Yosys，在有 Python 的 Windows 终端运行以下命令。

```powershell
python -m venv "$HOME/.rtl-check/tools/yosys"
& "$HOME/.rtl-check/tools/yosys/Scripts/python.exe" -m pip install yowasp-yosys==0.71.0.0.post1285
& $shell -NoProfile -File ./rtl-check/rtl-check.ps1 doctor -Profile fast -Json
```

### 预览修复

要练习修复，可把 [带步长故障的计数器](rtl-check/examples/counter/) 复制到临时目录。首次检查会在第 3 周期报出期望 1、实测 2。修复预览需要已登录的 Codex CLI。

```powershell
$demo = Join-Path ./tmp ("counter-bug-" + [guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Path $demo -Force | Out-Null
Copy-Item ./rtl-check/examples/counter/* -Destination $demo -Recurse
& $shell -NoProfile -File ./rtl-check/rtl-check.ps1 check -Config "$demo/rtlcheck.json" -OutDir ./tmp/demo
& $shell -NoProfile -File ./rtl-check/rtl-check.ps1 repair -Config "$demo/rtlcheck.json" -RepairFile counter.sv -OutDir ./tmp/demo
```

## 从 Git 安装 Skill

```powershell
git clone https://github.com/wzh353/rtl-check-codex.git
Set-Location rtl-check-codex
$shell = powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File ./tools/bootstrap.ps1 -UserTools -Icarus
if ($LASTEXITCODE) { throw '工具准备失败' }
& $shell -NoProfile -File ./tools/install-skill.ps1 -Ref v0.0.2
Get-Content "$HOME/.codex/skills/rtl-check-repair/VERSION"
```

安装器读取本地 tag、`main` 或已打标签或已进入 `main` 的提交 SHA。省略 `-Ref` 时使用本地 `main`。更新前用 `git fetch --tags` 获取新标签。安装器从指定 Git 对象组装 [Skill 元数据](skill/) 和 [唯一一份运行代码](rtl-check/)，不会带入未提交改动、运行产物或 Node 依赖。`VERSION` 记录提交和 UTC 安装时间。旧版本轮换至 `$HOME/.codex/rtl-check-repair-backup`，只保留一份。可用 `-CodexHome` 选择其他安装根目录。已停用 ZIP 分发。

安装版工具入口为 `scripts/rtl-check/rtl-check.ps1`。从 `v0.0.2` 起，安装包还包含 `scripts/tools/bootstrap.ps1`。如果原仓库的便携组件只放在 `.tools/`，可从安装版再执行一次引导命令并加上 `-UserTools -Icarus`。在 Codex 的新会话里可以这样调用。

> $rtl-check-repair 用当前工程的 rtlcheck.json 跑编译和仿真。给我报告路径，如果配置了波形验收，附上 GTKWave 命令和激励对照表。

## 回归与 CI

GitHub Actions 分别在 Ubuntu 和 Windows 上运行，单项任务限时 10 分钟。Windows 从不含 `pwsh` 和 Icarus 的 PATH 开始，验证下载、哈希错误拒绝、重复安装和参数转发。快速回归要求 3 个健康对照、4 个故障都在指定阶段被发现、2 个 Yosys 等价性结果正确，以及 12 项波形测试通过。Windows 多 1 项深路径测试。脚本缺工具、跳过检查或结果不符时返回非零退出码。

```powershell
& $shell -NoProfile -File ./tools/test-fast.ps1
& $shell -NoProfile -File ./tools/tests/install-skill.ps1
& $shell -NoProfile -File ./tools/tests/inventory.ps1
```

第二条命令使用临时 Git 仓库验证安装、拒绝未合并分支和切换失败后的恢复。第三条检查测试清单和失败判定，包含漏登记、重复项、传参错误及伪成功日志。复现 Ubuntu CI 时，在 Python 虚拟环境中安装 `yowasp-yosys==0.71.0.0.post1285`，运行 `yowasp-yosys -V` 预热，并给第一条命令加上 `-Yosys yowasp-yosys`。

### FPGA 工具实测范围

| 工具 | 验证边界 |
| --- | --- |
| Intel / Altera Quartus、Gowin、紫光同创 Pango PDS | 本机使用原生工具运行对应样例，结论限于回归所选器件、工程和流程 |
| ModelSim | 本机使用原生工具编译和仿真所选样例 |
| AMD Vivado、Lattice Radiant / Diamond、Microchip Libero SoC、Efinix Efinity | **实验性，原生工具未验证**。已有脚本模板或模拟启动器检查，尚无对应厂商工具的实跑结论 |

厂商工具和许可证由本机提供，云端 CI 不运行这些测试。以下回归未覆盖下载比特流或上板验证。

### Windows 本地回归

[测试清单](tools/suites.csv) 逐项记录 `rtl-check/tests/` 中的 165 个脚本、用途、分组、传入的工具参数和应有的 PASS 数。默认 `release` 保留迁移前的 55 组，`extended` 另有 110 组，`all` 运行两组。`-List` 检查清单与文件和参数是否匹配，不启动 EDA 程序。`-Suite` 可按名称选择一组或多组。

先准备 Icarus、VPI 编译器、`vcd2fst`、`fst2vcd`、支持 `read_slang` 的 YoWASP Yosys 和相应厂商工具。完整扩展测试还需要 PDS 与 Verilator。把厂商工具加入 PATH，或将对应变量改为实际绝对路径。

```powershell
& $shell -NoProfile -File ./tools/test-local.ps1 -List
& $shell -NoProfile -File ./tools/test-local.ps1 -Suite waveform-division-unit,waveform-phase-vector-unit
. ./rtl-check/lib/Environment.ps1
Initialize-RtlToolPath
$yosys = (Get-Command yowasp-yosys -CommandType Application).Source
$map = (Get-Command quartus_map -CommandType Application).Source
$gowin = (Get-Command gw_sh -CommandType Application).Source
$ms = Split-Path -Parent (Get-Command vsim -CommandType Application).Source
& $shell -NoProfile -File ./tools/test-local.ps1 -Yosys $yosys -QuartusMap $map -GowinShell $gowin -ModelSimBin $ms -Jobs 3
$pds = (Get-Command pds_shell -CommandType Application).Source
& $shell -NoProfile -File ./tools/test-local.ps1 -Tier extended -Yosys $yosys -QuartusMap $map -GowinShell $gowin -ModelSimBin $ms -PdsShell $pds -Jobs 3
```

整批运行 `release` 或 `all` 时先试编译事件 VPI。选择 ModelSim 用例时会先核对 `vlib`、`vlog` 和 `vsim`。`tools/test-local.ps1` 将逐组日志、计数、退出码及日志摘要保存到 `tmp/regression-*/`，与预期数量不符、有跳过或子进程失败均报错。指定 `-OutDir` 时请用新目录。`Initialize-RtlToolPath` 只补充当前终端的 PATH。

MCP 需要 Node.js 20 或更高版本和 npm。以下测试沿用上面的变量，`--require-all` 要求工具到齐。服务默认工作区为仓库根目录，检查其他工程时传入 `--workspace <工程目录>`。

```powershell
$out = Join-Path (Get-Location) tmp/mcp-native
Push-Location ./rtl-check/mcp
try {
    npm ci --ignore-scripts --no-audit --no-fund
    node --test ./test/native-plan.test.mjs ./test/powershell.test.mjs
    npm run --silent test:native -- --require-all --jobs 3 --out-dir "$out" --yosys "$yosys" --quartus-map "$map" --pds-shell "$pds" --gowin-shell "$gowin" --modelsim-bin "$ms"
} finally {
    Pop-Location
}
```

## 工程资料与维护

- [完整指南](docs/RTL%20检查与%20Codex%20自动修复.md) 涵盖配置、MCP、修复预览、独立验收、波形和厂商流程，也列出 Vivado、Radiant、Diamond、Libero SoC 和 Efinity 的接入方式。
- [同步 FIFO](docs/RTL%20同步%20FIFO%20验证记录.md)、[异步 FIFO](docs/RTL%20异步%20FIFO%20验证记录.md) 和 [四态校准表](docs/RTL%20校准表四态验收.md) 记录迁移前的实验及验证边界。
- [进度日志](docs/PROGRESS.md) 区分发布回归与模型评测。`tools/measure-legacy.ps1 -LegacyTmp <旧临时目录>` 仅做空间盘点，清单存放在本地 `tmp/legacy-inventory/`。

开发用 `bench/`、`fix/`、`refactor/` 或 `docs/` 分支，按 `类型(范围): 说明` 小步提交。合并到 `main` 前必须通过快速回归。基线建立后，修复流程改动还须附 dev 集前后指标。每个阶段用带说明的 tag 记录结果与已知问题。运行目录、波形、工具数据库和下载的数据集不进入 Git。
