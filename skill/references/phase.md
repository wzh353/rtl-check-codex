# 相位计算与验证

遇到 CORDIC、I/Q 转相位或 atan2 误差，先读接口规格。核对 x 与 y 的顺序、定点尺度、每圈码数、正方向、输出区间、零向量定义以及对背压的约定。这里的[练习规格](../scripts/rtl-check/examples/evaluation/cordic-phase/spec.txt)限定有符号等比例输入和一圈 4096 码。其他设计可能使用弧度、无符号输出或不同的零向量规则。

## 用三笔数据定位问题

从 Skill 的 `scripts/` 目录运行 [公开场景与独立验收](../scripts/rtl-check/examples/evaluation/cordic-phase/rtlcheck.json)。

```powershell
$project = './rtl-check/examples/evaluation/cordic-phase'
pwsh -File ./rtl-check/rtl-check.ps1 check -Config "$project/rtlcheck.json" -TimeoutSeconds 150 -Json
```

先看正式的 `status` 和 `validation.status`，再从 `waveformAcceptance.orderedPipelineLedgerPath` 打开逐笔记录。表中时间取自 `wrap12` 公开回归，全部按握手沿前观测。

| 样本 | 接收 (ns) | 首次有效 (ns) | 交付 (ns) | x, y | 理想码 | 实测码 | 环形差 |
|---|---:|---:|---:|---|---:|---:|---:|
| 1 | 25 | 195 | 215 | -1304, 1 | -2048 | 2047 | -1 |
| 2 | 225 | 395 | 395 | -1303, 1 | 2047 | 2047 | 0 |
| 3 | 405 | 575 | 585 | 79, -2 | -17 | -16 | 1 |

第一笔在第 16 个后续沿更新输出寄存器，第 17 个沿前首次看到有效，第 19 个沿交付。此时的输入端已在等待第二笔。读 `samples[0].inputPayload` 追溯第一笔。复位取消的第 5、8 笔仍在 `samples`，不会占用 `phaseVector.checks` 的交付序号，使用相同 `index` 对应两表。

## 诊断顺序

1. 先确认 `defined_out`、复位、吞吐和停顿。若交付次序错乱，先修握手。定义位为 0 的原点在本例还要求相位为 0。
2. 计算 `atan2(y,x)`，换算为一圈的码数，取最近整数。对有符号 P 位相位，令 N = 2^P，把 `实测 − 参考` 折回 `[-N/2,N/2)`。第一笔直接差 4095，经折回得到 -1。坐标轴和对角线按本例要求精确匹配。仅看最大绝对误差会漏掉负 Y 轴的整组截断错误。
3. 负 x 半平面整体差半圈，查预旋转与角度初值。只有最负数错，检查是否在取反前先扩展位宽。大幅双分量出错，查对角线幅值、CORDIC 增益和中间溢出。逐轮比较时注意移位的有符号性和两个更新式使用的旧值。对负角度偏一，核对最终舍入位置。
4. 修改可编辑 RTL 后重跑全部原用例。保留验证配置、独立参考和误差预算。若数据为 X/Z、握手未定或窗口不完整，应保留未定原因。波形的数值诊断只覆盖观察窗口内已配对且已交付的向量。

### 参考值也需要验证

例如 24 位输入 (-7800153, 241) 配 24 位相位时，理想值约为 8388525.499999999249，正确量化为 8388525。双精度计算可能返回 8388525.5。这样原本 +2 的错误会被误算为 +1。诊断器在半码附近采用十进制高精度重新计算，仍无法可靠区分的记录标为 `ambiguous_rounding`，不据此判定 RTL 错误。这是对波形诊断器的测试，练习的 RTL 输出固定为 12 位。

## 练习与独立复算

用[故障清单](../scripts/rtl-check/examples/evaluation/cordic-phase.json)的 `-Mode testbench` 对比公开 8 位、追加 12 位和再加入 4 位穷举三组，按 `mutationId` 核对 RTL 摘要相同。写死符号位会在 12 位暴露。少一个保护位和过早丢失低位在这两组公开题中都能漏过，4 位穷举会拦截。正式的[独立验收](../scripts/rtl-check/examples/evaluation/cordic-phase/angle_oracle_tb.sv)另外检查 8 位全空间及 12 位定向和固定种子序列。

用 [Python 参考模型](../scripts/rtl-check/examples/evaluation/cordic-phase/analysis/vectors.py)在 Icarus 上复算，要求 Python 3.10 以上，输出目录应为新目录。此处的 12 位高精度边界集与 SystemVerilog 的验收集分别计数。具体入口见[项目指南](project-guide.md)的「CORDIC 相位与波形复核」。[合成窗口回归](../scripts/rtl-check/tests/waveform-phase-vector-unit.ps1)覆盖四态值和不同码宽，[双仿真器回归](../scripts/rtl-check/tests/cordic-phase.ps1)检查实际测得的时刻、信号和原始摘要。

## 工程与课程

- [ZipCPU 坐标转换](https://github.com/ZipCPU/cordic/blob/master/rtl/topolar.v#L77-L84)使用扩展后的坐标，[象限处理](https://github.com/ZipCPU/cordic/blob/master/rtl/topolar.v#L122-L152)和[测试台的相位差折回](https://github.com/ZipCPU/cordic/blob/master/bench/cpp/topolar_tb.cpp#L274-L279)可分开阅读。[fpgautotune 中的流水实现](https://github.com/swissChili/fpgautotune/blob/1625d7da053c747b21fd36c8728842058d27777e/hdl/cordic_atan2_32.sv#L122-L152)展示了同类方法的应用。练习采用单事务迭代结构，不能照搬流水实现的延迟。
- [Ross Mcgowan 的向量模式](https://www.youtube.com/watch?v=tUJudESOJxU&t=20s)从逐步减小 y 讲到[角度累加](https://www.youtube.com/watch?v=tUJudESOJxU&t=339s)。[IIT Roorkee 第 39 讲](https://www.youtube.com/watch?v=GvmJlSFLVnY&t=1536s)从旋转模式过渡到向量模式，适合对照[收敛目标](https://www.youtube.com/watch?v=GvmJlSFLVnY&t=1716s)。
