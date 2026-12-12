# RTL 检查与 Codex 自动修复

用 Icarus Verilog 或 ModelSim 编译和仿真 Verilog/SystemVerilog 工程。检查失败时，Codex 可以根据公开测试日志提出 RTL 修改。先看候选差异，完成回归和独立验收后再决定是否写回。可选的 GTKWave 回放用于人工复核。

## 先跑一个能通过的样例

在仓库根目录打开 PowerShell 7.2 或更新版本，确保 PATH 上可找到 `iverilog` 和 `vvp`。以下检查不调用模型。

```powershell
pwsh -NoProfile -File ./rtl-check/rtl-check.ps1 check -Config ./rtl-check/examples/evaluation/counter/waveform-acceptance.json -OutDir ./tmp/counter
```

预期得到 `passed` 和 `waveformAcceptance.status=ready`。打开报告列出的 `stimulus.md`，在 36 ns 查到 `count=1`，在 2596 ns 查到从 255 回绕到 0。装有 GTKWave 时可手动执行报告中的命令。

要练习修复，可把 [带步长故障的计数器](rtl-check/examples/counter/) 复制到临时目录。首次检查会在第 3 周期报出期望 1、实测 2。修复预览需要已登录的 Codex CLI。

```powershell
$demo = Join-Path ./tmp ("counter-bug-" + [guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Path $demo -Force | Out-Null
Copy-Item ./rtl-check/examples/counter/* -Destination $demo -Recurse
pwsh -NoProfile -File ./rtl-check/rtl-check.ps1 check -Config "$demo/rtlcheck.json" -OutDir ./tmp/demo
pwsh -NoProfile -File ./rtl-check/rtl-check.ps1 repair -Config "$demo/rtlcheck.json" -RepairFile counter.sv -OutDir ./tmp/demo
```

## 从 Git 安装 Skill

```powershell
git clone https://github.com/wzh353/rtl-check-codex.git
Set-Location rtl-check-codex
pwsh -NoProfile -File ./tools/install-skill.ps1 -Ref v0.0.1
Get-Content "$HOME/.codex/skills/rtl-check-repair/VERSION"
```

安装器读取本地 tag、`main` 或已打标签或已进入 `main` 的提交 SHA。省略 `-Ref` 时使用本地 `main`。更新前用 `git fetch --tags` 获取新标签。安装器从指定 Git 对象组装 [Skill 元数据](skill/) 和 [唯一一份运行代码](rtl-check/)，不会带入未提交改动、运行产物或 Node 依赖。`VERSION` 记录提交和 UTC 安装时间。旧版本轮换至 `$HOME/.codex/rtl-check-repair-backup`，只保留一份。可用 `-CodexHome` 选择其他安装根目录。已停用 ZIP 分发。

在 Codex 的新会话里可以这样调用。

> $rtl-check-repair 用当前工程的 rtlcheck.json 跑编译和仿真。给我报告路径，如果配置了波形验收，附上 GTKWave 命令和激励对照表。

## 回归与 CI

GitHub Actions 在 Ubuntu 上检查 PowerShell 7、Icarus 和 Yosys，10 分钟超时。快速回归要求 3 次健康对照、4 个故障都在指定阶段被发现、2 个 Yosys 等价性结果正确，以及 12 项波形测试通过。Windows 多 1 项深路径测试。脚本缺工具、跳过检查或结果不符时返回非零退出码。

```powershell
pwsh -NoProfile -File ./tools/test-fast.ps1
pwsh -NoProfile -File ./tools/tests/install-skill.ps1
```

第二条命令单独验证安装、拒绝未合并分支和切换失败后的恢复。它使用临时 Git 仓库和独立安装目录。复现 Ubuntu CI 时，在 Python 虚拟环境中安装 `yowasp-yosys==0.71.0.0.post1285`，运行 `yowasp-yosys -V` 预热，并给第一条命令加上 `-Yosys yowasp-yosys`。

### Windows 本地回归

厂商工具和许可证由本机提供。Ubuntu CI 跳过依赖 Quartus、Gowin、PDS 和 ModelSim 的测试。下面给出迁移前最后一套 55 组发布回归，以及单独的 MCP 原生测试。将可执行文件所在目录放入 PATH，或把变量替换为实际绝对路径。另需 `vcd2fst`、`fst2vcd`、支持 `read_slang` 的 YoWASP Yosys 和可用的厂商工具链。

```powershell
$yosys = (Get-Command yowasp-yosys -CommandType Application).Source
$map = (Get-Command quartus_map -CommandType Application).Source
$gowin = (Get-Command gw_sh -CommandType Application).Source
$ms = Split-Path -Parent (Get-Command vsim -CommandType Application).Source
pwsh -NoProfile -File ./tools/test-local.ps1 -Yosys $yosys -QuartusMap $map -GowinShell $gowin -ModelSimBin $ms -Jobs 5
```

`tools/test-local.ps1` 将逐组日志、计数、退出码及日志摘要保存到 `tmp/regression-*/`。指定 `-OutDir` 时请用新目录。想单独核查一组时也可以直接运行，例如 `pwsh -NoProfile -File ./rtl-check/tests/board.ps1 -QuartusMap $map`。

MCP 需要 Node.js 20 或更高版本和 npm。以下测试沿用上面的变量，另加 PDS。`--require-all` 要求工具到齐。服务默认工作区为仓库根目录，检查其他工程时传入 `--workspace <工程目录>`。

```powershell
$pds = (Get-Command pds_shell -CommandType Application).Source
$out = Join-Path (Get-Location) tmp/mcp-native
Push-Location ./rtl-check/mcp
try {
    npm ci --ignore-scripts --no-audit --no-fund
    node --test ./test/native-plan.test.mjs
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
