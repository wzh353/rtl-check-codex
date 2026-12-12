# 跨时钟域

[项目指南中的 CDC 配置](project-guide.md) · [FPGA 实现与时序](implementation.md) · [总线和数据流](stream-protocols.md)

## 同步链、Gray 指针与布线偏斜

- 检查单比特跨时钟同步链时，按指南「用 Yosys 核对单比特 CDC 同步链」声明实际端点、时钟和级数。读取当前候选的 `cdc.evidencePath`，按位核对每一级 Q 的消费者。额外分支从 `findings[].pin` 定位。报告声明的链、位和时钟。功能脉冲交付、复位域关系、布局和器件级可靠性分别使用各自的证据。
- 检查 Gray 指针时，在源时钟域核对每次接受、保持与回绕所对应的编码值。目的时钟可跳过中间状态，按实际采样边沿和同步级数核对历史。比较不同断言的检出能力时，按指南「用同一份故障比较测试组合」运行 `testbenchProfiles`。从 `profileComparison.rows` 读逐项结论，从对应的 `cases[].detection` 查断言或结构阶段。[Gray 指针练习](../scripts/rtl-check/examples/evaluation/gray-pointer.json)
- 检查跨域指针的布线偏斜时，在 Quartus 的 `synthesis.timing.busSkew` 声明源寄存器到首级捕获寄存器的实际路径。逐工作角查看 `initial.timing.busSkew.checks` 中同一条原生约束覆盖的位、`reason` 和原始报告。时钟组可能使报告为空，拟合也可能复制寄存器。按指南「Gray 总线布线后的位间偏斜」核对当前实现。[三位指针偏斜练习](../scripts/rtl-check/examples/evaluation/gray-pointer/quartus-skew.json)

## 异步置位与同步释放

复位断言可以在停钟时生效。先从规格确定每个时钟域的复位极性、释放级数、采样沿和首个允许接收数据的时刻。再核对 RTL 中每个业务寄存器实际使用的复位脚。数字仿真可能看不出直接接原始复位并在 D 端屏蔽数据的错误。

1. 在已有 `cdc` 中按时钟域声明 `resetChains`。看[双时钟配置](../scripts/rtl-check/examples/evaluation/reset-domains/rtlcheck.json)。`source` 是原始复位输入，`destination` 是本地末级，`activeLevel` 是二者共同的有效电平。用 `sinks` 点名应直接接该末级的寄存器 **Q 位**。按实际端点列全，省略时只查同步器。规格要求同步复位、复位极性转换或测试旁路时，先确认适用的工作模式，不能直接套用这项约束。
2. 在 `initial.cdc` 或候选的 `check.cdc` 读取 `resetNetlistPath` 和 `evidencePath`。从 `resetChains[].stages` 核对各级的时钟、异步复位来源和复位值。查 `extra_load` 的引脚及位置，查 `sink_reset` 的实际复位位号。复位链使用合并寄存器之前的网表。普通 `chains` 的 `netlistPath` 已优化，两张网表中的位号各自独立。若名字丢失或驱动不唯一，保留 `cdc_inconclusive`，核对端点后再测。
3. 对照[公开测试台](../scripts/rtl-check/examples/evaluation/reset-domains/reset_domains_tb.sv)的 35 ns 和 45 ns。第二个 A 时钟沿后本地复位才释放，业务寄存器在第三个沿第一次采样。B 域对应 70 ns 和 80 ns。85 ns 双钟停高时再次清零，90 ns 原始复位释放后两个域仍须等待本域时钟。还应在尚未完成释放时再次断言复位，核对计数从头开始。
4. 用[八题清单](../scripts/rtl-check/examples/evaluation/reset-domains.json)的 `-Mode testbench` 对比 `sampling` 与 `structural`。两组均保留独立验收。若 `status-votes-first-stage` 或 `raw-reset-masked-data` 只在结构检查中失败，修复具体连接，保留原接口和拍数。用 `-Mode check` 复核完整配置。

### 合并寄存器与时序覆盖

[分叉反例](../scripts/rtl-check/examples/evaluation/reset-fanout/rtlcheck.json)故意把首级接到两个释放寄存器。运行 `check` 预期得到 `extra_load` 和 `sink_reset`。综合可将两者合并，优化后看似只有一个末级。查实际器件的拟合网表，分别核对每个业务寄存器的异步清零脚。仅有 RTL 结果无法判断布线结果。

按[项目指南](project-guide.md)中「复位释放链与业务寄存器」复跑 [TimeQuest 实验](../scripts/rtl-check/examples/evaluation/reset-fanout/replay.ps1)。逐工作角核对 recovery 和 removal 的每一对起止端点、时钟、余量及例外。先确认覆盖完整，再比较余量。实验中 `set_false_path` 排除一路后仍可见正余量。报告 `summary.json` 中 `projects.*.views.*.checks` 的 `covered`、`expected`、`paths` 和原生报告。这个实验限定本地释放寄存器到业务寄存器的路径，外部复位脉宽、异步输入、亚稳态及板卡还需要各自的验证。

参考 [verilog-ethernet 的高有效移位链](https://github.com/alexforencich/verilog-ethernet/blob/master/lib/axis/rtl/sync_reset.v#L47-L56)和 [Amaranth 的时钟域绑定](https://github.com/amaranth-lang/amaranth/blob/main/amaranth/lib/cdc.py#L174-L193)。[VHDL_Basics 的仿真波形](https://www.youtube.com/watch?v=1tyifNPLJrc&t=289s)对比异步断言与沿后释放，[VLSI System Design 的时序课](https://www.youtube.com/watch?v=mYSEVdUPvD8&t=510s)解释恢复时间及[移除时间](https://www.youtube.com/watch?v=mYSEVdUPvD8&t=605s)。

要把路径覆盖纳入自动验收，在 Quartus 工程配置 `synthesis.timing.resetPaths`，按[实现与时序](implementation.md)核对每条本地复位连接。[数据屏蔽练习](../scripts/rtl-check/examples/evaluation/reset-timing.json)的原测试台可全部通过，但两位寄存器都改用了外部复位。此时结合规格和 RTL 确认错误。若拟合器复制了末级，需要先从实际扇出核对副本。单凭路径缺失就改 RTL 可能破坏正确设计。

## 异步 FIFO 的 Gray 指针跳步

先在源域核对指针是否按本地实际接受的读或写前进一步。再查目的首级是否取到同一时刻的源端沿前值，后级是否取到上一级沿前值。**只对源端连续单步检查一位变化。** 目的端可以跳过多次更新，单靠相邻值的异或不能判断跨域是否错误。

用 [Gray 跳步配置](../scripts/rtl-check/examples/evaluation/async-fifo-flags/gray.json)复现。指针从二进制 5 经过 6、7 回到 0，Gray 依次为 111、101、100、000。读时钟停顿后，290 ns 首级从 111 跳到 000，二级仍为 111。300 ns 的二级才拿到 290 ns 的采样。反向在 350 ns 和 360 ns 发生。相同数值可对应不同采样时刻，查 `stageCaptureTicks` 和 `stagePositions` 追溯来源。

- 同沿采样时，两边都用旧值。530 ns 源端沿后为 111，但目的端首级仍取 110。不要用仿真器打印两条断言的先后推导两个时钟的先后。
- 本设计异步复位，两个时钟停在高电平时也必须立即清零。555 至 557 ns 没有时钟沿，脉冲仍会取消两个未读字。再把两个时钟停在低电平作对照。复位释放不会凭空产生一次读写。首个恢复沿是 570 ns。
- 查[波形配置和四态规则](waveforms.md)以及[八道故障](../scripts/rtl-check/examples/evaluation/async-fifo-gray.json)。[形式练习](../scripts/rtl-check/tests/async-gray-formal.ps1)通过归纳检查二值控制路径，再搜索目的二级相邻采样跨多位的最短轨迹并用 Icarus 回放。第 8 步和第 15 步分别可见写到读、读到写的反例。步表示一组双时钟电平与输入，不能当成 8 或 15 个本地周期。

交叉阅读 [OpenTitan 的写指针寄存与同步](https://github.com/lowRISC/opentitan/blob/master/hw/ip/prim/rtl/prim_fifo_async.sv#L66-L80)、[dpretet 的源端步进](https://github.com/dpretet/async_fifo/blob/master/rtl/wptr_full.v#L26-L40)及[双级移位](https://github.com/dpretet/async_fifo/blob/master/rtl/sync_w2r.v#L18-L27)。[vlsideepdive 的二进制计数器示例](https://www.youtube.com/watch?v=0d8wMedmEYU&t=138s)讲解多位变化，[Karthik Vippala 的异步 FIFO 课程](https://www.youtube.com/watch?v=0LVHPRmi88c&t=318s)讲解目的域两级采样和[相邻 Gray 编码](https://www.youtube.com/watch?v=0LVHPRmi88c&t=525s)。实际布线还需检查总线偏斜、同步器约束和复位释放，数字回放不能测量亚稳态。

## 异步 FIFO 与帧交付

- 检查异步 FIFO 时，按各域实际接受的读写更新本地指针，用独立队列核对回绕后的数据。满时写和空时读要分别改变两个时钟边沿的先后，再用不同的旧槽位数据重复同沿测试。根据接口规格确认读口延迟、是否首字直通，以及空时输出应保持、置零或可忽略。指南「异步 FIFO 的满空标志和数据顺序」及「异步 FIFO 的同时读写」给出测试矩阵和波形。[同时读写练习](../scripts/rtl-check/examples/evaluation/async-fifo-collisions.json)
异步帧 FIFO 的提交结束指针可跨过多个槽位。用确认返回前保持的提交值和同步翻转核对公布时机，用独立计分板核对坏帧、超长帧回收及满时背压。用 `handshakes.domains` 指定各域的断言采样位置、复位和通道，从同一份 VCD 对照同刻的两个握手及各自的背压历史。[异步帧 FIFO 练习](../scripts/rtl-check/examples/evaluation/axis-frame-cdc/rtlcheck.json)
