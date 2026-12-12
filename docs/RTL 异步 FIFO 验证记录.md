# 异步 FIFO 验证记录

> 这是迁移前的实验记录。文中数值来自当时的样例和工具版本。原始波形、临时副本及厂商工程保留在本地。当前版本的回归范围见[进度日志](PROGRESS.md)。

**目的端一次看到三位变化可以是合法的。** 本例的源端只在接受请求时前进一步。读时钟停顿时，写端在 260、270、280 ns 连续写入，指针依次从 111 到 101、100、000。到 290 ns，读端首级一次从 111 变为 000，300 ns 二级才取得这次采样。在目的端使用 `onehot0` 过滤相邻采样，会丢失这个更新。

## 三种检查

| 问题 | 观察点 | 仓库入口 |
| --- | --- | --- |
| 指针是否跳错 | 首级采样取源端沿前值，次级取首级沿前值。同沿时两个方向都先采旧值 | [测试台](../rtl-check/examples/evaluation/async-fifo-flags/fifo_gray_tb.sv) |
| 自检通过时是否仍有短暂错误 | 复位从 555 ns 持续到 557 ns。派生实验将时钟下降沿放到 556 ns。两个故障副本到 570 ns 都已经恢复 | [跨域检查](../rtl-check/tests/gray-crossings.ps1) |
| 偏斜余量为正是否覆盖全部路径 | 按布线后的物理节点逐位检查。最高位在这个设计中与二进制计数器共享寄存器 | [偏斜检查](../rtl-check/tests/timequest-skew.ps1) |


从仓库根目录复跑公开用例，在报告的 `waveformAcceptance` 中查看本次产生的对照表和 GTKWave 命令。

```powershell
pwsh -NoProfile -File ./rtl-check/rtl-check.ps1 check -Config ./rtl-check/examples/evaluation/async-fifo-flags/gray.json -OutDir ./tmp/fifo
```

## 读懂判定

[原测试台](../rtl-check/examples/evaluation/async-fifo-flags/fifo_gray_tb.sv)用独立的累计写入、读取、同步历史和参考队列检查输出。采样表记录时钟沿前的检查值。指针诊断从同一份 VCD 读取沿前及该时刻所有更新结束后的值，并检查两沿之间的变化。沿前断言和沿后寄存器读数因此可以不同。以 `stageCaptureTicks` 追溯最初的目的端采样时刻，避免把相同数值误当成同一笔更新。

Icarus 和 ModelSim 都记录到 33 个写沿、38 个读沿，其中 8 次重合，共 63 个上升沿时刻。15 次写入、13 次读出，复位取消 2 个字。两方向合计 7 次合法多位跳步。每套仿真核对 71 条断言、645 个 VCD 值，并独立读取 2,244 个沿前及沿后引脚值。双引擎摘要包含时基、参数和文件摘要。该公开回放未使用随机种子。

派生练习的两个故障都只在 555 ns 出现一次跨域诊断失配。读端故障让读口残留 `0x52`，写端故障使满标志保持为 `1`，两者在 556 ns 都恢复正常。原断言和独立验收全部通过，`waveformAcceptance.status` 仍为 `ready`。它表示回放产物可供检查。是否存在额外的指针错误要读 `grayCrossingSummaries`。诊断只在配置了 `grayCrossings` 时启用。

## 故障练习与形式验证

[八道练习](../rtl-check/examples/evaluation/async-fifo-gray.json)的三种配置含相同主测试。停高组检出 8 道，停低组和原独立验收各检出 5 道。两引擎在 24 个测试组合逐项一致。旧仿真漏掉的三题为写时钟被复位门控、读复位被写时钟高电平屏蔽、写复位被读时钟高电平屏蔽。保留两时钟的全部上升沿，仅改变它们在脉冲期间的电平，四种组合能区分这些故障。两题使用真实 Codex，各一次调用修好，应用补丁时未再调用模型。修复结果已经最终安装包双引擎复验。

[控制路径的归纳和反例回放](../rtl-check/tests/async-gray-formal.ps1)采用初始双时钟为低且复位已生效的二值模型。之后允许任意时钟电平、请求和复位。写到读、读到写的二级多位跳变最早分别在第 8、15 个模型步出现。每步是一组输入和时钟电平。八条最短轨迹均由 Icarus 回放。另以 20,480 组局部四态枚举检查未知输入、单步、保持、同沿采样和共享清零的可行性，差异为零。

Quartus II 13.0.1 使用 Cyclone IV E EP4CE6E22C8 和示例时钟约束。两方向分别测得 0.717 ns、0.449 ns 最差偏斜。负控包含收紧偏斜上限、故意漏约束一位以及按逻辑节点名错查物理端点。上述结果限于本次示例设计与布局，未包含实际板卡、亚稳态概率或复位释放时序签核。

## 参考实现与课程

- [OpenTitan 的寄存写指针与双级同步](https://github.com/lowRISC/opentitan/blob/master/hw/ip/prim/rtl/prim_fifo_async.sv#L66-L80)展示源域寄存和目的域同步的分工。
- [dpretet 的本地计数](https://github.com/dpretet/async_fifo/blob/master/rtl/wptr_full.v#L26-L40)和[读时钟域的两级采样](https://github.com/dpretet/async_fifo/blob/master/rtl/sync_w2r.v#L18-L27)可分开阅读。
- [vlsideepdive 课程 2 分 18 秒](https://www.youtube.com/watch?v=0d8wMedmEYU&t=138s)讨论二进制计数器的多位变化。[Karthik Vippala 课程 5 分 18 秒](https://www.youtube.com/watch?v=0LVHPRmi88c&t=318s)讨论双级同步，[8 分 45 秒](https://www.youtube.com/watch?v=0LVHPRmi88c&t=525s)讲相邻 Gray 编码。
