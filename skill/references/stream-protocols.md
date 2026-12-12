# 总线和数据流

检查超时、连续反压或输出提前推进时，先核对最长连续等待和最长保持到交付的记录。详见[连续等待与反例](stall-runs.md)。

[波形和采样](waveforms.md) · [跨时钟域](cdc.md) · [形式验证与等价性](formal.md)

## 交付、背压与帧顺序

检查流接口时，在上升沿按 `valid && ready` 统计实际交付，并在每个被阻塞的有效拍核对载荷和帧尾。若 GTKWave 同一刻显示了下一拍，查 `event-samples.json` 的 `values`、`sampledSignals` 和 `settledDifferences`。对照表会列出有差异的引脚。指南「两字深度的流缓冲器」给出丢拍、重复拍和帧尾故障的对照。[背压练习](../scripts/rtl-check/examples/evaluation/skid-stream.json)

验证发送端能否主动给出 `valid` 时，让接收端看到 `valid` 后才拉高 `ready`，再用一直背压的接收端检查待传字。分别记录首次呈现和实际交付的拍数。呈现期限取自具体流水级规格。接收端可持续背压，零次交付也是合法结果。[握手练习](../scripts/rtl-check/examples/evaluation/valid-first.json)

验证帧尾要核对两个时刻。第一次出现 `valid && last && !ready` 时记录来源和载荷，随后每拍检查保持，直到 `valid && last && ready` 再更新帧计数或移交仲裁权。只在交付时检查数据会漏掉受阻期间隐藏的 `last`。在 `skid-stream.json` 选 `hides-stalled-last`，在 `frame-arb.json` 选 `releases-stalled-tail`，可分别复现尾标志过晚和仲裁权过早移交。 [缓冲器](../scripts/rtl-check/examples/evaluation/skid-stream.json) · [帧仲裁](../scripts/rtl-check/examples/evaluation/frame-arb.json) · [课程中 7 分 32 秒的末拍故障](https://www.youtube.com/watch?v=GyYmSZZor1s&t=452s)

验证按帧仲裁时，同时记录每个来源的字序和输出端当前帧的来源。让另一输入在帧内空拍及末拍背压期间保持有效，按仲裁边界实际接受的 `valid && ready && last` 检查移交。带输入缓冲的实现允许预取，分别统计输入和输出握手。轮询顺序按完成的帧核对。[两路帧仲裁练习](../scripts/rtl-check/examples/evaluation/frame-arb.json)
若接口要求受背压的发送端保持 VALID 和载荷，给该通道配置 `holdWhileStalled: true`，将数据和受约束的侧带都列入 `payload`。读取 `handshakeHolds` 和逐沿记录，核对首个变化的前后两个沿，含恢复 READY 的交付沿。分别报告原断言结果、保持违规、未定和窗口末尾待核对的状态。

规格按 `TKEEP` 限定背压期间的数据时，在同一通道配置 `payloadMasks`，将数据、`TKEEP` 和 `TLAST` 都列入 `payload`。从 `maskStates.comparedLanes` 读出两个沿共同有效的字段，从 `changes.<信号>.lanes` 定位发生变化的字段，从原始引脚与 VCD 核对无效字段和 X/Z。独立验收仍使用原测试台。[带掩码的背压练习](../scripts/rtl-check/examples/evaluation/axis-keep-hold/rtlcheck.json)

验证 AXI-Stream 位宽转换时，从握手接受的输入重建有效字节与帧尾事件，再与输出握手逐项核对。低位先送的接口按 `TKEEP` 位序取字节。测试本接口允许的空帧尾时，`TKEEP=0, TLAST=1` 只生成一个帧尾事件。把低字节尾拍、高字节尾拍、持续背压和待发帧中复位纳入独立验收。[16 位转 8 位练习](../scripts/rtl-check/examples/evaluation/axis-narrow.json)

可用 `waveformAcceptance.axisStream` 指向同一握手域的输入与输出通道，绑定各自的 `data/keep/last`。工具从观察到的复位开始逐个核对字节和帧尾，在 `axisStreamLedgerPath` 记录输入来源、输出时刻、首个差异、复位取消与尚未配对的事件。无 `TKEEP` 的通道按全部字节有效处理。掩码或帧尾未知时保留原握手记录，等到下次复位再恢复配对。固定长度的用例可以设置 `axisStream.expectedEdges`，将包括复位和空闲拍在内的控制检查沿数同实测数量核对。 [AXI-Stream 回放配置](../scripts/rtl-check/examples/evaluation/axis-narrow/stream-waveform.json) · [字节与帧尾练习](project-guide.md#在位宽转换中核对-axi-stream-字节和帧尾)

验证 CIC 抽取时，按实际握手给输入编号，用 N 个长度为 R×M 的矩形序列做卷积作为独立 FIR 参考。先确定首个输出的取样相位、流水延迟以及接口是否缩放，再用脉冲、带符号满幅、有效空拍、背压和中途复位核对。将补码样本列入 `waveformAcceptance.signedSignals` 可直接在表格中核对负数。检查功能网表时，用原测试台的同一用例和种子核对绑定的 DUT 实例。[抽取练习](../scripts/rtl-check/examples/evaluation/cic-decimator.json) · [有界 FIR 证明](../scripts/rtl-check/examples/evaluation/cic-decimator/formal.json) · [Quartus 与 Gowin 网表复跑](../scripts/rtl-check/tests/cic-netlists.ps1)

## 同步 FIFO 满载读写

先从规格确认空时能否旁路、满时能否同拍接收、复位生效沿和输出延迟。核对握手约定及读存储器的方式。例如 [OpenTitan 的单项队列](https://github.com/lowRISC/opentitan/blob/master/hw/ip/prim/rtl/prim_fifo_sync.sv#L65-L83)用 `Pass` 选择空时直通，满时不再接收。[BaseJump 的小队列](https://github.com/bespoke-silicon-group/basejump_stl/blob/master/bsg_dataflow/bsg_fifo_1r1w_small.sv#L3-L16)列出了同步读、异步读及两种输入协议。下面的用例只适用于[本地约定](../scripts/rtl-check/examples/evaluation/queue/spec.txt)。

1. 用深度 1 暴露零位宽和同址读写问题，再取 3、5 覆盖非二次幂回绕。指针需表示 0 至 D−1，占用数需表示 0 至 D。分别计算位宽，地址到 D−1 显式归零。单独验证空队列刚接收时输出仍无效。
2. 填满后停两拍，再连续 2D 拍同时读写。每拍先对照旧队首，再出队、入队。至少有一次新旧数据相同而 `last` 相反，排空时核对这次替换的结果。只查占用数会漏掉错字和错序。
3. 满载受阻时保持输入有效并同步复位。复位沿前检查旧队首，模型随后丢弃待发项。恢复后第一笔输出必须来自新输入。独立验收另测只存一项、输入无效且下游受阻时的复位。

运行[边界配置](../scripts/rtl-check/examples/evaluation/queue/boundary.json)，按[波形诊断](waveforms.md)检查 `fifoSummary`。在 145 ns 送出 95 ns 收到的 (165,1)，同时接收 (165,0)，195 ns 才交付后者。[有界检查](../scripts/rtl-check/tests/queue-boundary-formal.ps1)需带 `read_slang` 的 Yosys 和 Icarus。用独立移位模型检查深度 1 的 6 步和深度 5 的 13 步，回放空时接收、满时替换和复位恢复。只在指定步数及二值模型内成立。

课程可从 [Explore VLSI 的单时钟指针](https://www.youtube.com/watch?v=k13iGkDYStk&t=125s)和[高位区分空满](https://www.youtube.com/watch?v=k13iGkDYStk&t=486s)开始，再看 [VLSI Simplified 的指针差判满](https://www.youtube.com/watch?v=Nnl-ayl3W-Q&t=1360s)。移植前先核对计数的模数。深度 5 直接截取低三位会出现地址 5 到 7。

## 对称 FIR 的位宽与延迟

把样本序号、时钟沿和交付顺序分开。只在输入握手时移入历史，空拍跳过，复位清空历史和在途结果。用单个脉冲接若干个**已握手的零样本**核对系数与抽头顺序。再在相同数据之间插入空拍和背压。两次的样本值序列应一致，交付时间可以变化。核对两级流水时同时检查满载替换、输出受阻和复位期间禁止握手。用 [orderedPipeline](waveforms.md#按输入顺序检查输出延迟) 查明样本在哪个沿首次占用输出。

本练习的五抽头系数为 `[-1,4,10,4,-1]/16`。同号满幅相加需要 W+1 位，乘移位前先做符号扩展。按绝对系数和 20 估算，W+5 位有符号分子足够。保留精度到最后，先舍入到最近偶数，再饱和。参考模型直接卷积五个样本，用绝对值计算商和余数后还原符号，避开与 DUT 共享预加器和算术右移。用 -0.5、-1.5、+2.5 检查正负和奇偶。单看满幅时 127 变成 95 还不能排除同时存在的舍入故障，须再检查半整数。跨位宽运行可发现写死的累加器宽度。

[规格](../scripts/rtl-check/examples/evaluation/symmetric-fir/spec.txt) · [独立卷积模型](../scripts/rtl-check/examples/evaluation/symmetric-fir/fir_reference_tb.sv) · [八种故障](../scripts/rtl-check/examples/evaluation/symmetric-fir.json) · [有界检查](../scripts/rtl-check/examples/evaluation/symmetric-fir/formal.json) · [功能网表](../scripts/rtl-check/tests/symmetric-fir-netlists.ps1)

### 跨位宽先测余数，再测算术边界

同一组参数既有整除又有余数时，检查位宽表达式是否先做了整数除法。例如 `2*(WIDTH/2)` 在 4、8、12 位下都等于原宽，在 5、7、9、11 位下会少一位。先用[跨位宽配置](../scripts/rtl-check/examples/evaluation/symmetric-fir/widths.json)跑原公开测试、两组四样本激励和 4 至 12 位的独立计分板。5 位连续输入四个 −16 时，第 4 项在 45 ns 接收，65 ns 饱和为 −16。改送 −16、0、−16、0，末项应为 −8。分开记录两组结果，结合[故障掩盖检查](evaluation.md#检查上游故障是否掩盖了下游故障)判断后续验证。

怀疑量化或饱和问题时，使用[可达分子遍历](../scripts/rtl-check/examples/evaluation/symmetric-fir/sums.json)。它为每种位宽的每个可达分子构造一个合法五样本窗口，连同过渡输出和排空一起检查。该覆盖针对持续就绪的算术数据通路。对同一分子的不同历史组合、长背压和复位另做测试。若需遍历所有 4 位五样本窗口，用[窗口穷举](../scripts/rtl-check/examples/evaluation/symmetric-fir/exhaustive.json)。

## AXI 与 AHB

验证 AXI4-Lite 写通道时，分别记录 AW 接受的地址和 W 接受的数据、字节选通，再按同一复位区间内的接受顺序配对。让地址先到、数据先到，改变已握手通道的空闲引脚，并在 B 背压期间提供下一对请求。对每次完成的写入核对一条响应与寄存器效果。发送端保持各自的 VALID 和载荷直到握手。接收端是否允许单独缓存一半由工程规格决定。[分拍写入练习](../scripts/rtl-check/examples/evaluation/axil-write.json)

验证 AXI4 INCR 突发时，用对齐后的首拍地址计算总线覆盖范围。首拍偏移占用突发容量，`ARLEN` 等于拍数减一。逐拍计分板检查 4 KiB 边界、可用字节数、最后一个合法地址，以及 `ARVALID && ARREADY` 前的保持。握手表用同一条控制断言覆盖窗口内的每个上升沿，地址断言记录该沿的实际载荷。[跨页读取练习](../scripts/rtl-check/examples/evaluation/axi-burst.json) · [有界证明与反例回放](../scripts/rtl-check/examples/evaluation/axi-burst-formal.json)

验收 AXI4 读 DMA 时，用已接受的 ARLEN 和每次 R 握手核对 RLAST，按描述符的有用字节数确定流帧尾。读响应错误仍按声明的拍数接收。用独立计分板核对背压期间的缓冲容量、丢拍和四态字节，确认 `status_valid` 在已接受的流帧尾之后出现。本练习将错误响应的有用字节填零，并保留首次错误码。[读 DMA 练习](../scripts/rtl-check/examples/evaluation/axi-read-dma.json)

AXI4 多 ID 的 R 数据拍可交错返回。用 `rtl-axi-read-ledger.ps1 -Report` 从同一 VCD 按 RID 匹配该 ID 最早待完成的 AR，逐 ID 统计 ARLEN 声明的拍数。读 `dataBeats[]` 的 `firstValidTick`、`tick`、`expectedLast` 和 `readBytes` 核对背压、帧尾和窄读字节。已握手的 ID 无法归属时，保留 `unresolved_at_reset`，从下一次观测到的复位恢复配对。[读数据交错练习](../scripts/rtl-check/examples/evaluation/axi-read-ids.json)

验收 AXI4 写 DMA 时，用 `AWLEN + 1` 配对已接受的 W 拍，核对 W 先于 AW、首尾字节选通和 B 的首次呈现时刻。对已验收的报告运行 `rtl-axi-write-ledger.ps1 -Report`，从同一次 VCD 读取突发记录及选中的字节地址，用独立计分板核对跨页重排和首个 BRESP。[写 DMA 练习](../scripts/rtl-check/examples/evaluation/axi-burst/write-dma.json)

验证多 ID 的 AXI4 写入时，在同一窗口采集 `AWID` 和 `BID`。仍按 AW 接受顺序分配 W，按 BID 匹配最早完成的同 ID 写入。`rtl-axi-write-ledger.ps1` 在 `bursts[].idBits` 和 `response.idBits` 保留位串。用计分板区分同 ID 写入的预期 BRESP，检查跨 ID 乱序、B 背压和复位后复用 ID。[多 ID 写响应练习](../scripts/rtl-check/examples/evaluation/axi-write-ids.json)

验证 AHB-Lite 时，用全局 `HREADY` 高的边沿接受地址和方向。数据相位完成时，按上一条已接受的地址处理当前 `HWDATA` 或 `HRDATA`。在同一沿核对下一地址的接受、本次写提交，以及等待期间的副作用。加入其他目标拉低全局 `HREADY` 的用例，检查当前从设备空闲时的地址接收。[地址与数据分相位练习](../scripts/rtl-check/examples/evaluation/ahb-phases.json) · [Cyclone IV E 时序与网表回放](../scripts/rtl-check/examples/evaluation/ahb-phases/quartus.json)

验证 AHB-Lite 互连时，让 `HSEL` 切到下一地址，同时用上一笔已接受的目标返回 `HREADY`、`HRESP` 和 `HRDATA`。对两拍 ERROR 分别验证撤销到 IDLE、继续和改址。主设备在 ERROR 期间改址时，按结束沿实际接受的地址核对目标。用 `holdCancellation` 核对上一受阻沿的 ERROR 与本沿的 IDLE，从 `handshakes.json` 读两拍原始值和撤销次数。[双从设备错误响应练习](../scripts/rtl-check/examples/evaluation/ahb-interconnect.json)

受阻请求仍有效且协议允许改动部分载荷时，用 `payloadChangeWhen` 为相应引脚指定上一受阻沿的条件。读 `allowedChanges`、`uncertainChanges` 和 `changes`，同一沿要分别核对获准变化与其他字段的保持。AHB-Lite 项目可用 ERROR 首拍限定 HADDR，并核对完成沿接受的地址和随后返回的目标。[改址与反向验收练习](../scripts/rtl-check/examples/evaluation/ahb-retarget.json)

## 64b/66b 与 XGMII

检查 64b/66b 接收块对齐时，按实际头有效沿计数，核对锁定、误码达到失锁阈值与窗口末拍重合、滑位请求保持，以及滑位后按时钟计数的稳定期。用独立串行位流扫起始位偏移，分别核对首次锁定和失锁后再锁定。默认练习使用 64 个有效头锁定和每 64 个样本内 16 个坏头失锁。[块对齐练习](../scripts/rtl-check/examples/evaluation/baser-block-lock.json) · [末拍失锁形式回放](../scripts/rtl-check/examples/evaluation/baser-block-lock/formal.json)

检查 64b/66b 自同步扰码时，先确定载荷位序，再按各自的 `valid && ready` 推进发送和接收历史。发送历史写入扰码输出，接收历史写入链路实收数据，同步头原样传递。以同次 VCD 的握手沿为准，按已传载荷位核对单次翻转在 `k`、`k+39`、`k+58` 的解扰结果。独立计分板分别检查发送向量和接收结果，并验证从流中途启动后第 58 个历史位被覆盖时恢复解码。[扰码练习](../scripts/rtl-check/examples/evaluation/baser-scrambler.json) · [有界证明与回放](../scripts/rtl-check/examples/evaluation/baser-scrambler/formal.json)

检查 BASE-R 到 XGMII 的解码时，核对接口位序、完整的 8 位控制类型，以及该格式实际占用的 `C` 与 `O` 字段。区分合法编码的 /E/ 字符和整块错误。用同一低字节构造数据块和保留类型控制块，串接解扰后在各级握手沿核对同步头、类型、XGMII 控制掩码和错误原因。背压时保持错误原因和待交付字，数据位中的 X/Z 按原值传递。[控制块故障练习](../scripts/rtl-check/examples/evaluation/baser-control.json) · [串接回归](../scripts/rtl-check/tests/baser-control.ps1)

检查 XGMII 帧 FCS 时，把 `waveformAcceptance.xgmii` 绑定到同一握手通道的 64 位数据与 8 位控制。从 `xgmiiLedgerPath` 核对 /S/、/T/ 与跨拍的 FCS 字节，分别读取线上值、重算值和格式问题。配置 `verdictChannel` 时，从观察到的复位起配对原始 DUT 判决，出现未确定的交付或控制 lane 时查看 `unpairedVerdicts`。线上位值及字节采样沿保留在同次 VCD 证据中。[FCS 故障练习](../scripts/rtl-check/examples/evaluation/xgmii-fcs.json) · [四态与配对练习](../scripts/rtl-check/examples/evaluation/xgmii-fcs/xgmii-ledger.json)

检查每拍连续发送 8 个字节的 XGMII 时，用 /T/ 到下一 /S/ 的位置差计算帧间隙，计入 /T/，以字节时间为单位。连续有帧时逐段核对 `D_new = D_old + 12 - gap`、欠账范围 0 到 3，以及 /S/ 的 lane 0 或 4 对齐。分别检查关闭 DIC、无待发帧后的欠账清零，以及复位是否同时丢弃当前帧和已排队描述符。从同次 VCD 查证报告的每个 Idle 字节，独立计分板覆盖两种起始 lane 和全部 32 种前次欠账与结束 lane 组合。[发送端故障练习](../scripts/rtl-check/examples/evaluation/xgmii-dic.json) · [帧间隙回归](../scripts/rtl-check/tests/xgmii-dic.ps1)

需要导出逐段帧间隙时，在 `waveformAcceptance.xgmii` 打开 `interpacketGaps`。从 `xgmiiGapCounts` 读统计，从帧记录里的 `interpacketGaps.intervals` 查看实测位置、Idle 字节数和首个非 Idle 或中断。停顿、复位、未定握手或可能隐藏帧定界符的采样使长度未确定。回看同次 `handshakes.json` 的原始四态位值。[帧间隙证据练习](../scripts/rtl-check/examples/evaluation/xgmii-fcs/xgmii-gap-ledger.json)
