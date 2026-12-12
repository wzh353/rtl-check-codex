# 连续等待与反例

遇到低速接收端、反压、超时或偶发丢字节，先从用户协议确认可否无限等待、允许撤销的条件和复位优先级。保持输入的责任在发送端。验证 DUT 作为发送端时，不能假定其输出在受阻时稳定。下游可以一直不就绪时，保持数据与最终完成交付需要分别论证。

## 看单次等待有多长

对配置了 `holdWhileStalled` 的通道读取 `waveformAcceptance.handshakeHolds.<通道>.runs`。窗口来自首末指定采样点之间各指定时钟沿的沿前引脚，来源和限制见[波形与采样](waveforms.md)。回放状态和原断言的通过条件保持独立。

- `stalledEdges` 是累计值。只把复位无效、valid 为 1、ready 为 0 的连续采样沿计入同一段。遇到无法确认的握手条件就分段。输入端没有提供数据的空闲期要另测。
- `runs.total` 统计段数。`longest` 记录最长连续段的 `edges`、首末受阻沿 `fromTick`、`lastTick`、下一沿 `endTick` 和结局 `ending`。以账本的 timescale 换算时间。并列取最早一段。窗口结束仍在受阻时，endTick 为 null。
- `endings` 按交付、复位中止、协议撤销、非法撤回、条件未定、窗口结束分类。交付事实和稳定性分开。检查最后一个受阻沿到交付沿之间的变化，任何一次违反或未定都使本段不计入 `heldToTransfer`。`longestHeldToTransfer` 只从符合保持规则且交付的段中选择，没有时是 null。
- 解释结果时保留原通道的有效字节掩码、条件允许变化和四态比较规则。按规则保持不能证明数据的算术值正确。若窗口起止在一次反压中间，看到的只是窗口内部分。不要用累计拍数或有限样例证明全时间安全。

## 从边界复现

以下命令从 Skill 的 `scripts/rtl-check` 目录运行，需 PowerShell 7.2 和 Icarus。波形由用户按需打开。

~~~powershell
$ev='./examples/evaluation'
pwsh -NoProfile -File ./rtl-check.ps1 check -Config "$ev/byte-divrem/wait-waveform.json" -Json
pwsh -NoProfile -File ./rtl-evaluate.ps1 -Manifest "$ev/byte-wait.json" -Mode testbench -ReuseControls -Parallelism 3
pwsh -NoProfile -File ./rtl-check.ps1 check -Config "$ev/byte-divrem/wait.json" -Json
~~~

1. [公开波形样例](../scripts/rtl-check/examples/evaluation/byte-divrem/wait-waveform.json)使用[原断言](../scripts/rtl-check/examples/evaluation/byte-divrem/wait_wave_tb.sv)和[只读观察器](../scripts/rtl-check/examples/evaluation/byte-divrem/wait_observer.sv)。两段各 256 拍。第三个字节 AB 在 875 至 3425 ns 保持，3435 ns 交付。末字节 00 在 3565 至 6115 ns 保持，6125 ns 交付。
2. [五道故障](../scripts/rtl-check/examples/evaluation/byte-wait.json)分别测试输入间隙、输出受阻、末输入位置、末输出位置及复位。用 `faultRtlSha256` 确认同题各档 RTL 相同。比较 public、packets、spot、sweep，记录新增检出和首次失败的断言。原先的独立测试覆盖许多短等待，仍可能漏掉连续 256 拍的故障。
3. [扩展验收](../scripts/rtl-check/examples/evaluation/byte-divrem/wait.json)保留原有公开与独立测试，追加[单点测试](../scripts/rtl-check/examples/evaluation/byte-divrem/wait_public_tb.sv)和[逐位置测试](../scripts/rtl-check/examples/evaluation/byte-divrem/wait_tb.sv)。在 17 个请求位置和 16 个响应位置分别插入 256、1024 和 4096 拍的等待，还要在本应交付末字节的沿施加同步复位，再检查下一帧。其他工程按其真实计数器位宽补测溢出前后和复位优先级。
4. [两道修复练习](../scripts/rtl-check/examples/evaluation/byte-wait-repair.json)用[公开失败入口](../scripts/rtl-check/examples/evaluation/byte-divrem/wait-repair.json)复现。只允许改动顶层。先还原发生传输的条件，再检查复位、超时计数与移位使能。修复不得依赖测试等待长度，也不得更改原测试或核心。

## 区分任意初态与复位后范围

本例的[证明脚本](../scripts/rtl-check/examples/evaluation/byte-wait-proof/prove-wait.py)需要 Python 3.10 以上和 Yosys。指定未使用的输出目录，可通过 --yosys 指定 yowasp-yosys。工具与输入应来自可信工程。

~~~powershell
python -B ./examples/evaluation/byte-wait-proof/prove-wait.py --out ../hold-proof --yosys yosys
~~~

[性质](../scripts/rtl-check/examples/evaluation/byte-wait-proof/wait-proof.sv)针对给定顶层的状态编码、单一上升沿、同步复位及二态模型。每次只证明一次状态转移，若每个满足等待条件的状态均保持帧、位置及模式，就可以对连续等待的次数归纳。核对三个见证和 proof.json 中的输入摘要。此处不验证除法结果、未知值传播或最终就绪。

- 退出码 0 表示任意初态检查通过。1 表示发现任意初态反例，检查 edge.json 和 violated。2 表示证据或工具不可用。
- 复位后候选范围为接收位置不超过 16、发送位置不超过 15、其他阶段位置为 0。分别核对复位基例、范围闭包及复位和范围内的性质。`afterReset.status=proved` 可以与任意初态反例并存。例如发送位置 17 的错误可在任意初态触发，而从复位无法进入。
- `unresolved` 时保留反例，尝试从复位仿真重现，或证明更强的范围约束。不要把未经证明的合法性条件当作假设排除反例。

## 项目与课程

[ZipCPU skidbuffer](https://github.com/ZipCPU/wb2axip/blob/master/rtl/skidbuffer.v#L270-L312)把输入保持约束与输出保持断言分开。[PULP 可清空寄存器](https://github.com/pulp-platform/common_cells/blob/master/src/cc_spill_register_flushable.sv#L60-L82)的清空和输入有效互斥，移植前需对照本协议的复位优先级。[ORConf 2018](https://www.youtube.com/watch?v=7DHV_rJKSgo&t=243s)讨论有界检查与归纳的适用范围。[Yosys-SMTBMC 课程](https://www.youtube.com/watch?v=Q2w5outo6DI&t=1713s)用状态图解释归纳失败时的不可达状态。
