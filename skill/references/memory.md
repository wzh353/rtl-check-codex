# RAM 行为与资源

[波形和采样](waveforms.md) · [FPGA 实现与时序](implementation.md)

## 读响应、写掩码与碰撞

异宽 RAM 先把写字节地址换算到读字地址，再判断同址冲突。8 位写、32 位读时，用 `wr_byte[7:2] == rd_word` 判断相撞，用 `wr_byte[1:0]` 选择更新的字节。写优先需要在读使能时同时锁存旁路状态和读数据，读禁止时保持输出。用独立评分板跨半区同时读写，检出高地址位被截断造成的串扰。[异宽 RAM 练习](../scripts/rtl-check/examples/evaluation/mixed-width-ram.json)

同步块 RAM 的读响应跨越背压时，按请求接受沿锁存同址写数据、碰撞状态和标签。令同址转发使用已锁存的写数据，推进响应前核对是否有空槽。用同次 VCD 的写、请求和响应握手核对值来源与复位丢弃，再用独立计分板和厂商功能网表覆盖全部地址。Fitter 报告的端口时钟模式结合原语的实际时钟接线解读。[RAM 响应故障练习](../scripts/rtl-check/examples/evaluation/ram-response.json) · [双厂商网表回归](../scripts/rtl-check/tests/ram-response.ps1)

用 `waveformAcceptance.ramTransactions` 从同次 VCD 追溯同一时钟域、顺序响应的 RAM。声明同址策略和复位存储语义，从 `ramTransactionLedgerPath` 查看接受请求时的预期写入来源、四态实测值和标签比较。对部分写入声明 `write.mask` 和 `write.bitsPerLane`，在写通道 payload 中采集掩码。最低位控制 lane 0。未知写只影响可能命中的地址和 lane，读请求保存各 lane 的取值与写入沿。配对遇到未知复位或不确定握手后从下次可见复位恢复。用 `ramTransactionCounts` 和原断言报告确认差异发生在哪个阶段。[四态 RAM 练习](../scripts/rtl-check/examples/evaluation/ram-response/provenance.json) · [字节写掩码练习](../scripts/rtl-check/examples/evaluation/ram/waveform.json)

异宽端口配置 `ramTransactions.addressing.bitsPerLane`。按较宽端口统一字地址，再用窄端口地址的低位定位字内位置。用 `wordAddressBits` 和 `selectorBits` 核对映射，用 `expected.lanes[].wordLane` 与 `writeLane` 区分同一读值在存储字和写数据里的位置。同字访问的碰撞判定还要核对写掩码和实际读字节是否重叠。[窄写宽读波形](../scripts/rtl-check/examples/evaluation/mixed-width-ram/provenance.json) · [宽写窄读波形](../scripts/rtl-check/examples/evaluation/mixed-width-ram-narrow-read.json)

读写重叠时保持读输出的设计可配置 `readDuringWrite: "no_change"`。用 `capture.source` 核对请求接受沿所保持的前一次读捕获，按 `response.tick` 核对交付。已知输出复位值可声明为与读数据等宽的 `readResetBits`。碰撞未确定时，逐 lane 比较保持值和读存储值，只为两种行为取值相同的 lane 指定预期。全零掩码允许正常读捕获。[输出保持练习](../scripts/rtl-check/examples/evaluation/ram-no-change/rtlcheck.json) · [故障练习清单](../scripts/rtl-check/examples/evaluation/ram-no-change.json)

## 记录原生 RAM 资源与端口

有 Quartus 片上 RAM 数量要求时，在 `synthesis.ramBlocks` 配置实际器件的资源名和数量范围，例如 `{"M9K":{"min":1,"max":1}}`。从 `fit.ramBlocks.counts.M9K` 读取实际块数、容量和 `fit.reportPath` 中的行号。数量超限可作为 RTL 修复反馈。最低需求超过器件容量时，先核对器件和需求。若要确认整块存储器的映射，查 Fitter RAM Summary 中的实例、深度与端口宽度。修复使用厂商原语或单独的综合分支时，再用同一测试台回放功能网表，核对同址旧值、字节更新和读禁止保持。[字节写 RAM 练习](../scripts/rtl-check/examples/evaluation/ram-blocks/rtlcheck.json)
Quartus 对单个 RAM 的端口和碰撞行为有要求时，用 `synthesis.ramInstances` 配置 Fitter RAM Summary 的完整 `Name` 或能唯一定位该行的层次前缀。前缀按 `|` 分隔，保留 RTL 实例名可以跨越 Quartus 生成后缀的变化。从 `initial.fit.ramInstances` 读已测字段、差异、原生行号和报告摘要。用 `ram_instance_mismatch` 的实测值修复 RTL。遇到 `unrecognized_ram_instances` 时先核对报告列与匹配范围。[异宽 Quartus 配置](../scripts/rtl-check/examples/evaluation/mixed-width-ram/quartus.json) · [原生碰撞模式练习](../scripts/rtl-check/examples/evaluation/quartus-ram-instances.json)

要求某个模块实例占用片上 RAM 时，从 Fitter Resource Utilization by Entity 复制完整的 `Full Hierarchy Name`，在资源类型下的 `byEntity` 配置该实例的块数范围。读取 `fit.ramBlocks.byEntity[完整路径]` 核对原始行。块数包含子层次，父子行相加会重复计数。找不到实例时核对大小写、生成层次和综合后的名称。[双表归属练习](../scripts/rtl-check/examples/evaluation/ram-owners/rtlcheck.json)

Gowin 工程用 `synthesis.ramBlocks.BSRAM` 设置全设计块数范围。到 `fit.reportPath` 查布局布线总量，在 `fit.placementPath` 核对每个 BSRAM 的放置位置。原厂报告可能省略零用量，检查器以完整资源表和同次生成的空放置清单确认零块。分布式存储的 RAM16 用量单独列在 `fit.ramBlocks.ram16`。[高云双时钟行缓冲练习](../scripts/rtl-check/examples/evaluation/gowin-line-store/rtlcheck.json)

Pango PDS 用 `synthesis.ramBlocks.DRM` 设置原生 DRM 用量，可填 `0.5` 等小数。用 `byEntity` 指定大小写精确的 `/` 分隔层次路径。`fit.ramBlocks` 记录各实例用量、物理位置数、原语实例数和每个 9K 实例的半块编号。修复时核对芯片报告、网表归属和原测试台实际采到的同址读写值，保留读禁止时的输出。[盘古块 RAM 练习](../scripts/rtl-check/examples/evaluation/pango-drm.json) · [回归](../scripts/rtl-check/tests/pango-drm.ps1)

需要限制 PDS 占用的位置数时，在 `synthesis.ramBlocks.DRM.physicalSites` 设置整数范围。总量为 1.0 DRM 的两个半块可以共用一个位置，也可以分占两处。检查 `fit.ramBlocks.physicalSites` 和 `placements` 的原生位置。遇到 `ram_site_limit` 时核对 RTL 中的放置属性，保留固定板级约束和原测试台。字节写练习复用 Quartus 的公开测试和独立地址掩码测试。[字节写与占位练习](../scripts/rtl-check/examples/evaluation/pango-byte-bank.json) · [回归](../scripts/rtl-check/tests/pango-drm-sites.ps1)

Quartus 异宽 RAM 的碰撞证据取 `initial.fit.reportPath` 所指 Fitter RAM Summary 的 `Mixed Width RDW Mode` 列，结合该实例的 `Clock Mode` 和端口宽深核对。`Port A RDW Mode` 与 `Port B RDW Mode` 记录各自端口的行为。
