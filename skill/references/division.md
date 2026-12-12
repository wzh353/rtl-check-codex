# 商与余数验证

[整数除法练习](../scripts/rtl-check/examples/evaluation/divrem/rtlcheck.json)将商和余数一起交付。先读[接口约定](../scripts/rtl-check/examples/evaluation/divrem/spec.txt)。这里采用 RISC-V DIV、DIVU、REM、REMU 的数值语义。一般 IP 可能对除零给出不同结果，也可能只在错误标志为零时定义输出。仅当项目约定相符时启用此诊断。

## 先排查参考值

1. 在接收沿记录模式、被除数 a、除数 b 和位宽 W。用这次模式解释交付时的商 q 与余数 r。相同的 8 位位串 11111001 除以 3，有符号结果为 −2 余 −1，无符号结果为 83 余 0。
2. 单独处理 b 为 0 和有符号最小负数除以 −1。前者商为全 1，余数为 a。后者商为 a，余数为零。不要把普通等式和范围条件套在这两个分支上。
3. 对普通输入，在足够宽的有符号中间量中验证 a = b × q + r、|r| < |b|，并要求非零余数与 a 同号。先把无符号端口补零、有符号端口扩符号，再乘加。可用 2W+2 位保存整个式子。[独立验收台](../scripts/rtl-check/examples/evaluation/divrem/div_oracle_tb.sv)采用这些条件，和[公开测试台](../scripts/rtl-check/examples/evaluation/divrem/div_tb.sv)的加宽除法交叉检查。
4. 修复前对照[RTL](../scripts/rtl-check/examples/evaluation/divrem/divrem.sv)的试减借位、末轮更新、已锁存符号、除零时的商符号、阻塞时的保持和复位优先级。持续保持的输出只在交付时计一次。

| 容易误放的假答案 | 会通过哪些检查 | 能抓住它的检查 |
|---|---|---|
| 4 位无符号 8 ÷ 2 得 12 余 0 | 低 4 位重构为 8 | 全精度重构为 24 |
| 7 ÷ 3 得 1 余 4 | 完整等式成立 | 余数绝对值须小于 3 |
| −7 ÷ 3 得 −3 余 2 | 完整等式和范围都成立 | 非零余数须与被除数同号 |

Python 做参考时先用 `divmod(abs(a), abs(b))`，然后按两个输入的异号关系恢复商的符号，按被除数恢复余数符号。对 9007199254740995 ÷ −2，商应为 −4503599627370497，余 1。`a // b` 向下取整，`int(a/b)` 先过浮点，两者在这个例子中都多减了 1。[独立复算](../scripts/rtl-check/examples/evaluation/divrem/analysis/audit.py)按输入位串比较实测结果。

## 波形诊断

从[完整配置](../scripts/rtl-check/examples/evaluation/divrem/rtlcheck.json)复制握手域及 `waveformAcceptance.orderedPipeline`。只把以下五个字段放到 `orderedPipeline.division`。输入和输出必须顺序一一对应，复位清空在途队列。

```json
{
  "signedMode": "div_tb.signed_mode",
  "dividend": "div_tb.dividend",
  "divisor": "div_tb.divisor",
  "quotient": "div_tb.quotient",
  "remainder": "div_tb.remainder"
}
```

- 三个输入取输入握手沿前的载荷，两个输出取交付沿前的载荷。模式为 1 位，四个数据端口须等宽，支持 2 至 64 位。五个信号各不相同，须声明在相应通道的 payload 中。两侧启用 holdWhileStalled，无掩码、撤销或条件变化。不能同时选择 fifo 或 phaseVector。
- 先读 `waveformAcceptance.divisionSummary`。发现失配或保持违规会标为 `mismatch`。无交付、握手配对不明、仍有待发、保持未定或数值不明时，若无已证实错误，结论为 `inconclusive`。复位取消不算交付。原断言、回归与独立验收决定自动通过。
- 在 `ordered-pipeline.json` 的 `division.checks` 找相同的 index。原始位串保留 X/Z，精确十进制字段用字符串保存。普通分支中 `identity` 核对全精度乘加，`identityModuloWidth` 只核对截短结果。两者不一致时查位宽。另看 `remainderInRange` 和 `remainderSignOk`。异常分支的这四项为 null。用 `stimulus.md` 回查原测试台断言位置，与数值复算分开阅读。
- 用[故障清单](../scripts/rtl-check/examples/evaluation/divrem.json)比较 base、with-wide 和 with-small。按同一变异的 RTL 摘要核对三组结果。窄位宽全穷举可发现特殊分支和截短错误。另跑大位宽，防止固定符号位和使用浮点的参考模型漏检。[单元测试](../scripts/rtl-check/tests/waveform-division-unit.ps1)和[双仿真器回归](../scripts/rtl-check/tests/divrem.ps1)提供复跑入口。

## 实现与课程

- [RISC-V M 扩展的除法规则](https://github.com/riscv/riscv-isa-manual/blob/main/src/unpriv/m-st-ext.adoc#division-operations)规定了 [两种特殊情况](https://github.com/riscv/riscv-isa-manual/blob/main/src/unpriv/m-st-ext.adoc#divby0)。本题把同一语义推广到可调位宽，未实现整套指令译码。
- [PicoRV32](https://github.com/YosysHQ/picorv32/blob/main/picorv32.v#L2474-L2500)在启动时决定输出符号。[Ibex](https://github.com/lowRISC/ibex/blob/master/rtl/ibex_multdiv_slow.sv#L171-L172)分别处理商和余数的符号，再检查[结束时的保持](https://github.com/lowRISC/ibex/blob/master/rtl/ibex_multdiv_slow.sv#L306-L320)。这两个工程适合对照符号和控制逻辑，延迟按本题规格单独检查。
- Neso Academy 的[恢复除法原理](https://www.youtube.com/watch?v=kGYA3rvnWdU&t=936s)展示试减变负时恢复部分余数的过程。[硬件实现](https://www.youtube.com/watch?v=Q8GPrxlbQy4&t=355s)把试减结果和商的最低位联系起来。练习在借位时选择试减前的值。
