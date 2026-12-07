# MEMOS-86 项目架构与开发指挥文档

> **实验二：存储器管理方式设计**（汇编语言与接口技术课程）
> 版本 v1.0（2026-12-07）｜ 本文档是本项目**唯一权威规格**（Single Source of Truth）
> 运行形态：DOSBox 实模式 · 纯 8086 汇编 · 单 EXE 交互程序

---

## 0. 如何使用本文档（指挥 AI 的工作方式）

1. 本项目代码**按里程碑（§8）逐步完成**，每个里程碑派给一个 AI 任务。
2. 每次派任务时，向 AI 粘贴三样东西：**§10.1 全局约束卡（原文复制）+ 对应里程碑任务卡（§10.3）+ 该任务卡"必须附带的规格节"**。
3. AI 产出后，由审阅人（人或另一个 AI）按 §10.4 红旗清单初筛，再按 §8 验收标准逐条核对，**全部通过才进入下一个里程碑**。
4. 实现与本文档冲突时，一律以本文档为准；确需改规格，先改本文档并升版本号，再改代码。
5. 源码注释一律英文（避免 DOS 环境乱码），文档一律中文；程序运行时 UI 文本一律英文（DOSBox 默认无中文字库）。

---

## 1. 项目概述

### 1.1 一句话定位

MEMOS-86 是一个运行于 DOS 实模式的**纯 8086 汇编内存管理器**：以 64KB 内存池为"物理内存"，核心采用**伙伴系统（Buddy System）**，向上叠加**句柄间接寻址与可移动块**、**紧凑整理（defrag）**、**魔数+金丝雀堆完整性防护**、**双分配策略（伙伴 / 首次适应）同种子基准对比**，并以 **VGA 文本模式实时内存地图**提供可视化交互 Shell。

### 1.2 解决的真实问题（报告"需求分析"素材）

| 真实痛点 | 本项目的应对 |
|---|---|
| 外部碎片（空闲总量够但不连续） | 伙伴系统自动合并 + 句柄可移动块 + defrag 紧凑整理 |
| 内部碎片 | 双策略量化对比（伙伴 vs 首次适应），基准实验给出数据 |
| 越界写破坏堆结构 | 魔数 + 双端金丝雀 + 句柄回引三重校验，可注入破坏现场演示 |
| 双重释放 / 使用已释放块 | 句柄状态机校验，二次释放返回 E_BADHND |
| 内存泄漏 | 句柄表扫描式泄漏报告，退出时自动输出 |
| 分配器不可观测 | 实时内存地图 + 统计 HUD + 完整性审计命令 |

### 1.3 创新点（报告"创新性"的核心论据）

| # | 创新点 | 说明 | 先例/借鉴 |
|---|---|---|---|
| 1 | 实模式纯汇编实现伙伴系统 | O(log n) 分配/释放、自动合并，远超教材常见的首次适应单链表实验 | Knuth TAOCP Vol.1 §2.5 |
| 2 | 句柄间接寻址 + 可移动块 + 紧凑整理 | 应用层持有句柄而非地址，块可被搬移从而消除外部碎片 | 经典 Mac OS Memory Manager（Inside Macintosh） |
| 3 | 三重堆完整性防护 | 魔数/双端金丝雀/句柄回引，现代分配器安全设计的简化移植 | glibc malloc chunk magic、Guard bytes |
| 4 | 双策略可切换 + 同种子随机基准 | 同一接口下对比碎片率与吞吐，产出真实对比实验数据 | Wilson et al. 动态存储分配综述 |
| 5 | 实时内存地图可视化 | VGA 文本缓冲区直写，教学与调试价值，演示效果好 | 自创 |

### 1.4 成果清单

- `memos.exe`：DOSBox 可运行的交互程序（Shell 命令见 §4.8）
- 全部源码（约 3000 行汇编）+ 构建/运行脚本
- 报告素材：截图清单（§11.3）、基准对比数据、算法复杂度分析

---

## 2. 运行环境与工具链

| 项 | 选型 | 说明 |
|---|---|---|
| 运行环境 | DOSBox 0.74-3 | Windows 宿主；`cycles=max` 保证基准测试吞吐 |
| 汇编器 | MASM 5.1（masm.exe） | 严格 MASM 5.1 语法；不用 `.MODEL`/INVOKE/STRUCT |
| 连接器 | LINK 3.x（link.exe） | 单代码段单数据段 |
| 指令集 | **8086 严格子集** | 禁用 186/286/386+ 指令（见 §7 红旗清单） |
| 显示 | VGA 文本模式 80×25（INT 10h AH=00h 设模式 3） | 地图与控制台均直接写 B800h VRAM |
| 输入 | INT 16h 逐键读取 + 自绘回显 | 不用 DOS AH=0Ah，避免光标与滚动失控 |
| 计时 | BIOS 刻度 0040h:006Ch（18.2 Hz） | 基准测试用 |
| 内存池 | INT 21h AH=4Ah 收缩驻留 + AH=48h 动态申请 64KB | EXE 本身不带 64KB 大数组 |

### 2.1 目录结构（最终形态）

```
MEMOS-86/
├── README.md
├── docs/
│   └── ARCHITECTURE.md        ← 本文档
├── include/
│   └── memos.inc              ← 全局常量（§6 权威内容）
├── src/
│   ├── main.asm               ← 入口与退出流程（约 80 行）
│   ├── mm_core.asm            ← 总控 API + 伙伴系统核心（约 700 行）
│   ├── mm_handle.asm          ← 句柄表与锁（约 200 行）
│   ├── mm_guard.asm           ← 防护/审计/泄漏/统计（约 300 行）
│   ├── strategy_ff.asm        ← 首次适应基线策略（约 350 行）
│   ├── mm_bench.asm           ← 随机基准测试（约 250 行）
│   ├── dos_util.asm           ← DOS/BIOS/屏幕/随机封装（约 350 行）
│   ├── ui_shell.asm           ← 命令解析与分发（约 400 行）
│   └── ui_view.asm            ← 内存地图/HUD/演示剧本（约 400 行）
├── build/                     ← 目标文件输出（build.bat 生成 *.obj）
└── tools/
    ├── dos/                   ← masm.exe、link.exe（自备，不入库）
    ├── build.bat              ← DOSBox 内执行：汇编+链接
    └── run.bat                ← 启动 DOSBox 并挂载
```

### 2.2 构建流程（tools/build.bat，DOSBox 内执行）

```
path c:\tools\dos;%path%
masm /mx /iinclude src\main,build\main;
masm /mx /iinclude src\mm_core,build\mm_core;
（其余 7 个模块同法）
link build\main+build\mm_core+build\mm_handle+build\mm_guard+build\strategy_ff+build\mm_bench+build\dos_util+build\ui_shell+build\ui_view, memos.exe;
```

注：若链接报符号未解析，统一符号大小写或在 masm 选项 /mx /ml 间调整；所有符号约定**全小写**（§7）。

---

## 3. 总体架构

### 3.1 分层图

```
┌──────────────────────────────────────────────────────────────┐
│ L4 展示层  ui_shell(命令解析/分发)   ui_view(内存地图/HUD/演示)   │
├──────────────────────────────────────────────────────────────┤
│ L3 诊断层  mm_guard(金丝雀/审计/泄漏/统计)   mm_bench(随机基准)   │
├──────────────────────────────────────────────────────────────┤
│ L2 句柄层  mm_handle(句柄表/锁/校验)                             │
├──────────────────────────────────────────────────────────────┤
│ L1 策略层  mm_core(总控API+伙伴系统)      strategy_ff(首次适应)   │
├──────────────────────────────────────────────────────────────┤
│ L0 平台层  dos_util(INT21h/16h/10h、tick、LCG随机、拷贝、VRAM)   │
└──────────────────────────────────────────────────────────────┘
        内存池：DOS 48h 动态分配 64KB（POOL_SEG，经 ES/临时DS 访问）
```

**层间规则**：只能向下调用（Ln → Ln-1）与调用 L0；禁止反向调用与跨层直调。
唯一例外：`mm_bench`(L3) 将 L1 API 当黑盒调用（它模拟的是"应用负载"）。
`main.asm` 是唯一入口，按 L1→L4 顺序初始化。

### 3.2 模块职责表

| 文件 | 层 | 职责 | 关键导出 |
|---|---|---|---|
| main.asm | 入口 | 初始化（收缩驻留、建池、设屏）、主流程、退出泄漏报告 | START |
| mm_core.asm | L1 | 总控 API（按策略分发）+ 伙伴系统：分裂/合并/位图/空闲链 | mm_init, mm_alloc, mm_free, mm_resize, mm_defrag, mm_largest, mm_freeram, mm_setstrat |
| mm_handle.asm | L2 | 句柄槽分配/回收/校验、锁计数 | h_take, h_release, h_valid, mm_lock, mm_unlock |
| mm_guard.asm | L3 | 块校验、全池审计、泄漏报告、统计计数 | g_verify, mm_check, mm_leaks（stats 符号 PUBLIC） |
| strategy_ff.asm | L1 | 首次适应基线（地址有序空闲链+相邻合并） | ff_alloc_body, ff_free_body, ff_resize_body |
| mm_bench.asm | L3 | 同种子随机负载、计时、报表输出 | bench_run |
| dos_util.asm | L0 | 打印/控制台区/逐键输入/十六进制十进制/tick/LCG/池内拷贝 | d_print, d_conputs, d_getline, d_hex16, d_dec, d_ticks, d_wait, d_rand, d_poolmov … |
| ui_shell.asm | L4 | 行缓冲解析、21 条命令分发、自动整理重试 | shell_main |
| ui_view.asm | L4 | HUD、地图渲染、图例、演示剧本 | view_map, cmd_demo |

### 3.3 一次分配的调用链（示意）

```
ui_shell.cmd_alloc → mm_alloc(CX=size)
    ├─ mm_core 总控：校验 size → h_take() 取句柄槽
    ├─ 按 strategy 分发 → bd_alloc_body（伙伴：找阶→分裂→写块头/金丝雀→置位图）
    │                    或 ff_alloc_body（FF：扫地址有序链→首块适配→分裂→写块头）
    └─ 总控收尾：填句柄表项、更新 stats、CLC 返回句柄 AX
  （若返回 E_NOMEM：shell 层自动 mm_defrag 后重试一次 —— 核心层保持纯净）
```

---

## 4. 核心设计规格

### 4.1 内存池与粒度

- 池 = 独立 64KB 段（INT 21h AH=48h 返回的段基址存 `pool_seg`），池内偏移为 16 位 word。
- **粒度（granule）= 16 字节**；粒度号 g ∈ 0..4095；块地址 = g × 16。
- **阶（order）o**：块大小 = 2^(o+4) 字节；o ∈ 0..12（16B … 64KB）。初始时整个池是 order 12 的一个空闲块（偏移 0）。
- 最大可分配 payload = 64KB − 8B 头尾开销 = **65528 字节（0FFF8h）**。

### 4.2 块布局（两种策略）

```
伙伴(BD) 空闲块:   [FLINK:2][BLINK:2][MAGIC_FREE:2][保留:2]        ← 8B
伙伴(BD) 已分配块: [MAGIC_ALLOC:2][句柄:2][payload: n 字节][TAIL:2][补齐00…]   ← 头 4B + 尾 2B，payload 从 +4 开始
首次适应(FF) 空闲块:   [FLINK:2][BLINK:2][GRAN:2][MAGIC_FREE:2]    ← 8B，GRAN=块粒度数
首次适应(FF) 已分配块: [MAGIC_ALLOC:2][句柄:2][GRAN:2][payload: n][TAIL:2][补齐…]  ← payload 从 +6 开始
```

- `MAGIC_ALLOC=0A55Ah`（分配）、`MAGIC_FREE=05DD5h`（空闲，诊断用）、`TAIL=0C3C3h`（尾金丝雀，写在 payload 结束处）。两种策略**头尾开销都是 8 字节**。
- 因 payload 起始不同（BD +4 / FF +6），防护校验 `g_verify` 以参数接收 payload 偏移（§5）。
- 分配时 payload 全部清 0（确定性，利于测试）；补齐区清 0。
- 空闲块的 FLINK/BLINK 兼作链表存储（经典做法，无额外空间）。

### 4.3 位图与空闲链表

**BD 策略的数据结构**（FF 不用位图，只用地址有序链）：

| 符号 | 大小 | 含义 |
|---|---|---|
| `bm_alloc` | 512B | 每粒度 1 bit：1=该粒度是某个**已分配块**的起始 |
| `bm_free` | 13×512B=6656B | `bm_free[o]` 每粒度 1 bit：1=该粒度是 **order o 的空闲块**起始（简化索引：基址 = o×512） |
| `free_head[13]` | 26B (word×13) | 各阶空闲双向链表头（块偏移），NIL=0FFFFh |

位操作伪码（移位量 >1 一律走 CL，8086 约束）：

```
bit_test/set/clr(base, g):
    idx = base + (g >> 3)          ; shr 3
    mask = 80h >> (g and 7)        ; mov cl,(g and 7); shr mask,cl
    test/set/clr [idx] 的对应位
```

**FF 策略**：单条**地址升序**双向空闲链（全池一个初始块），块大小记在 GRAN 字段与句柄表侧；free 时插入后与物理相邻的前驱/后继合并。

### 4.4 句柄表（mm_handle）

```
句柄 = 表项下标 0..255；表项 8 字节：
[status:1][lock:1][order:1][flags:1][off:2][size:2]
 status: 00=空槽 01=占用        lock: 锁计数 0..255
 order: BD=块阶(0..12) FF=0FFh   flags: bit0=曾移动 bit1=曾扩容
 off: 池内偏移                   size: 请求字节数
```

- **句柄语义**：应用（Shell/基准）只持有句柄；块被搬移时仅改 `off`，句柄值不变 —— 这是"可移动块"机制的关键。
- **锁语义**：`mm_lock` 使 lock_count++；`mm_unlock` 使之 −−（0 时减 → E_UNLOCKFLOW）。lock_count>0 的块：禁止 free（E_LOCKED）、禁止需要搬移的 resize（E_LOCKED）、defrag 跳过不搬。

### 4.5 关键算法伪代码

#### 4.5.1 bd_alloc_body（伙伴分配）

```
need = size + 8
order = 0; while (1 << (order+4)) < need: order++      ; 结果 ≤ 12 否则上层已拒
o2 = order
while o2 <= 12 and free_head[o2] == NIL: o2++          ; 向上找首个非空阶
if o2 > 12: return E_NOMEM                              ; shell 层会先 defrag 再重试
b = free_head[o2]; unlink(b, o2); bit_clr(bm_free[o2], b/16)
while o2 > order:                                       ; 自顶向下分裂
    o2--
    buddy = b + (1 << (o2+4))
    push_front(buddy, o2); bit_set(bm_free[o2], buddy/16)
; carve：写 MAGIC_ALLOC、句柄、清零 payload、写 TAIL、bit_set(bm_alloc, b/16)
return DX=b, AL=order
```

#### 4.5.2 bd_free_body（伙伴释放 + 自动合并）

```
b = 句柄表 off, o = 句柄表 order
bit_clr(bm_alloc, b/16); [b] 处写 MAGIC_FREE（诊断）
loop:                                                   ; 自底向上合并
    if o == 12: break
    buddy = b XOR (1 << (o+4))                          ; 同阶伙伴地址（对齐保证正确）
    if bit_test(bm_free[o], buddy/16):
        unlink(buddy, o); bit_clr(bm_free[o], buddy/16)
        b = min(b, buddy); o++
    else: break
push_front(b, o); bit_set(bm_free[o], b/16)
```

`unlink`/`push_front`：双向链标准操作；`push_front` 为 O(1)；unlink 借助 BLINK/FLINK O(1)。

#### 4.5.3 ff_alloc_body（首次适应）

```
need_gran = ceil((size + 8) / 16)
沿地址升序空闲链找第一个 GRAN ≥ need_gran 的块
找不到 → E_NOMEM
GRAN == need_gran → 整块摘除
否则在前 need_gran 粒度处分裂：剩余部分作为新空闲块留在链中（更新 GRAN、链指针）
carve：写 MAGIC_ALLOC/句柄/GRAN/清零 payload/写 TAIL/bit_set(bm_alloc, 块首粒度)
```

#### 4.5.4 ff_free_body（插入 + 相邻合并）

```
把块按地址序插入空闲链
if 前驱物理相邻（前驱.首址 + 前驱.GRAN×16 == b）: 合并（前驱.GRAN += 块.GRAN，摘除本块结点）
if 后继物理相邻（b + GRAN×16 == 后继.首址）: 同法合并
```

#### 4.5.5 mm_defrag（两阶段紧凑整理）

```
阶段一（按地址升序扫描粒度，压缩已分配块）:
  cursor = 0
  for g in 0..4095:
      if bit_test(bm_alloc, g):
          h = [g*16+2] 的句柄号; b = g*16
          if 句柄有效且 lock_count == 0:
              blksize = 块大小（BD 由 order；FF 由 GRAN×16）
              if b > cursor:
                  d_poolmov(SI=b, DI=cursor, CX=blksize)   ; 正向 movsb，源址恒大于目标址，安全
                  [h].off = cursor; [h].flags.bit0 = 1; moved++
              cursor += blksize
          else:                       ; 锁定块原地保留
              cursor = b + blksize    ; cursor 跳过锁定块
  （句柄表项中的 off 已更新，应用无感）
阶段二（重建空闲结构）:
  清空所有 free_head 与 bm_free
  对剩余空洞区间做伙伴对齐切分：从区间起点起，反复取满足"地址对齐 2^(o+4) 且不越区间终点"的最大阶块入链置位
返回 AX=moved, DX=回收字节（整理前 total_free − 整理后 total_free）
```

#### 4.5.6 mm_resize（总控 + 策略体）

```
总控: h_valid → 若 lock_count>0 且块装不下新尺寸 → E_LOCKED
      装得下（BD: size+8 ≤ 2^(order+4)；FF: ceil((size+8)/16) ≤ 块 GRAN）→ 原地：
        更新 [h].size、重写 TAIL 金丝雀至新位置、清零收缩/扩张区
      装不下 → 策略体搬移: alloc 新块 → 拷贝 min(旧,new) 字节 payload →
        校验旧块防护通过后 free 旧块体 → 更新 [h].off/order/size、flags.bit1=1
```

#### 4.5.7 复杂度小结（报告"关键算法"直接可用）

| 操作 | 伙伴系统 | 首次适应 |
|---|---|---|
| alloc | O(log n)（找阶 + 分裂链） | O(F)，F=空闲块数 |
| free | O(log n) 均摊（合并链上溯） | O(F)（有序插入 + 合并） |
| defrag | O(N)，N=粒度数 4096 | 同 |
| 空间开销 | 位图 ~7.2KB + 句柄 2KB | 句柄 2KB（无位图） |

### 4.6 防护与诊断（mm_guard）

- **g_verify(off, size, strat)**：校验 `MAGIC_ALLOC` 与 TAIL 金丝雀；任何失败 → E_CORRUPT。
- **mm_check（全池审计）**：遍历 bm_alloc 为 1 的粒度 → 校验魔数、TAIL、`块内句柄 == 表项下标`、`[h].off == 块址`、句柄 status 一致；反向遍历句柄表（status=01 ↔ bm_alloc 置位）。错误数返回 AX，前 8 条写入 `chk_log`（off/h/kind；kind: 1=魔数 2=金丝雀 3=句柄回引 4=位图不一致），对应粒度置入 `chk_map`（地图上显示红色闪烁，下次 check 清空）。
- **mm_leaks**：扫描句柄表 status=01 → 返回活跃数，前 16 条写入 `leak_buf`（h/size）。`quit` 与 `leaks` 命令调用。
- **统计符号（全部 PUBLIC，UI 直接 EXTRN 读取）**：`s_alloc, s_free, s_fail, s_corrupt, s_moved, s_use, s_peak, s_req`（word；s_use/s_peak/s_req 为字节计数）。`mm_alloc/free/resize/defrag` 的总控负责累加。

### 4.7 基准测试（mm_bench）

- `bench_run(CX=ops)`：使用**当前策略**；LCG 种子固定 1234h（`d_rand`：`seed = low16(seed×31821 + 13849)`，32 位乘法取低字）。
- 负载模型：`r = rand() mod 100`；`r<45` 或无活跃句柄 → alloc(size=16+rand mod 1008)；`45≤r<85` → free(随机活跃句柄)；否则 → resize(随机活跃句柄, 16+rand mod 1008)。活跃句柄数组 `lv[256]` 维护（alloc 成功追加 / free 成功 swap-remove）。
- 计时：d_ticks 前后差（18.2Hz）；每 2000 次 ops 调一次 mm_check 计入 corrupt。
- 输出报表（格式固定，数值动态）：

```
strategy=BD seed=1234 ops=10000
alloc ok=4321 fail=23   free=4321   resize=1234 (moved=567)
ticks=543   rate=335 ops/s   peak=42312
frag before=12%  after=3%    check errors=0
```

（rate = ops × 182 / 10 / ticks，整数运算，报告中注明 ±5% 粒度误差）

### 4.8 Shell 与可视化

**屏幕布局（80×25，全部 VRAM 直写，光标常隐）**

```
r0-1  HUD 两行
r2-17 内存地图 64×16 格，每格=4 粒度(64B)，覆盖全部 4096 粒度
r18   图例 legend
r19   分隔线
r20-24 控制台区（5 行，自动滚行），提示符 "MEMOS> "
```

格颜色（优先级从高到低）：chk_map 命中=红闪(0CCh)；有锁定块=黄(0Eh)；有已分配块=青(0Bh)；纯空闲=暗灰(07h)。

HUD 行1：`strategy=BD pool=64KB use=12345 free=53000 largest=16384 frag=67%`
（frag = (1 − largest/free_total) × 100，free_total=0 时为 0）
HUD 行2：`handles=12/256 alloc=340 free=328 fail=2 moved=7 corrupt=1 peak=20000`

**命令集（21 条，参数均为十进制，句柄 0..255）**

| 命令 | 语法 | 说明 |
|---|---|---|
| help | `help` | 命令清单 |
| about | `about` | 项目信息（组名/版本） |
| map | `map` | 渲染地图+HUD |
| stats | `stats` | 统计详情 |
| alloc | `alloc <size>` | 分配；E_NOMEM 时自动 defrag 一次并重试，打印两次结果 |
| free | `free <h>` | 防护开启的释放 |
| ffree | `ffree <h>` | 强制释放（跳过防护，演示/恢复用，s_corrupt 计数） |
| lock / unlock | `lock <h>` / `unlock <h>` | 锁定/解锁 |
| resize | `resize <h> <size>` | 重整（原地或搬移） |
| fill | `fill <h> <byte>` | payload 填充模式字节（完整性验证用） |
| dump | `dump <h> [len]` | 十六进制打印 payload 前 len 字节（默认 16） |
| corrupt | `corrupt <h>` | **注入破坏**：向 TAIL 金丝雀之后写 55h（演示越界） |
| check | `check` | 全池审计，打印 chk_log 与错误计数 |
| leaks | `leaks` | 泄漏报告 |
| defrag | `defrag` | 紧凑整理，打印前后 frag 与 moved |
| strategy | `strategy <bd\|ff>` | 切换策略；堆非空 → E_STRATBUSY |
| bench | `bench [ops]` | 随机基准（默认 10000，要求空堆启动） |
| demo | `demo` | 演示剧本（§11.3 截图脚本） |
| cls | `cls` | 清屏重绘 |
| quit | `quit` | 泄漏报告后退出 |

**演示剧本（cmd_demo，内部逐步调用命令处理器，每步渲染地图，供截图）**

```
1) free 全部活跃句柄, 清屏
2) 连续 alloc 512 × 8        → 地图出现一排青色块
3) free h=1, h=3, h=6        → 出现 3 个灰色空洞（外部碎片可视化）
4) alloc 1200                → 块落在堆尾（空洞装不下 4096B 阶），打印说明
5) defrag                    → 空洞消失，frag 归零
6) fill h=0 55h; dump h=0    → 验证 payload 完整
7) corrupt h=2; check        → 红闪格 + 错误报告; ffree h=2
8) leaks; stats              → 收尾统计
```

---

## 5. 公共接口规范（寄存器级约定）

**总则**：near call；公共 API 除"可破坏"列标注者外必须保护 SI/DI/BP/DS/ES；成功 `CLC`，失败 `STC + AX=错误码`（§6）；DS 常态 = DATA；需要 DS=POOL 的池内操作必须保存并恢复 DS。

### 5.1 dos_util.asm（L0）

| 函数 | 输入 | 输出 | 可破坏 | 说明 |
|---|---|---|---|---|
| d_print | DX=$ 结尾串 | – | AX | INT 21h AH=09h（仅用于异常退出前） |
| d_conputs | DX=串偏移(DATA), CX=长度 | – | AX,BX,SI,DI | 写入控制台区，超行自动滚行 |
| d_conscroll | – | – | AX,CX,SI,DI | 控制台区上滚 1 行 |
| d_getline | – | CX=长度，内容在 inbuf | AX,BX,CX,DX,SI,DI | INT 16h 逐键，回显+退格，≤60 字符，Enter 结束 |
| d_hex16 | AX=值 | 打印 4 位十六进制 | AX,CX,DX | |
| d_dec | AX=值 | 打印十进制 | AX,BX,CX,DX | |
| d_crlf | – | – | AX | |
| d_ticks | – | DX:AX=刻度 | – | 读 0040h:006Ch |
| d_wait | CX=刻度数 | – | AX | 忙等 delta |
| d_rand | – | AX=新随机数 | – | 更新 seed |
| d_poolmov | SI=源, DI=目标, CX=字节数 | – | SI,DI,CX | **要求 DS=ES=POOL**，正向 movsb |
| d_hidecur / d_showcur | – | – | AX | INT 10h AH=01h（隐藏 CX=2000h） |

### 5.2 mm_handle.asm（L2）

| 函数 | 输入 | 输出 | 可破坏 | 说明 |
|---|---|---|---|---|
| h_take | – | AX=句柄 或 0FFFFh(满) | BX,CX,SI | 线性找 status=00 槽 |
| h_release | BX=句柄 | – | AX | 清槽 |
| h_valid | BX=句柄 | CF；成功: DX=off, CX=size, AL=order | AX,CX,DX | 范围 + status 校验 |
| mm_lock | BX=句柄 | CF/AX | – | lock_count++（上限 255） |
| mm_unlock | BX=句柄 | CF/AX | – | 0 时减 → E_UNLOCKFLOW |

### 5.3 mm_core.asm（L1 总控 + 伙伴）

| 函数 | 输入 | 输出 | 可破坏 | 说明 |
|---|---|---|---|---|
| mm_init | – | CF/AX | 全部 | AH=4Ah 收缩 → AH=48h 申请 pool_seg → 位图/链表/句柄表/统计清零、free_head[12]=0 |
| mm_alloc | CX=size | AX=句柄 | SI,DI,ES 保留 | 总控：size 校验(1..0FFF8h) → h_take → 策略体 → 记账 |
| mm_free | BX=句柄 | CF/AX | SI,DI,ES 保留 | 总控：h_valid → 锁检 → g_verify → 策略体 → h_release → 记账 |
| mm_resize | BX=句柄, CX=新尺寸 | CF/AX | SI,DI,ES 保留 | 总控 + 策略体（§4.5.6） |
| mm_defrag | – | AX=移动块数, DX=回收字节 | SI,DI,ES 保留 | §4.5.5 |
| mm_largest | – | AX=最大空闲块字节 | AX | free_head[12..0] 首个非 NIL |
| mm_freeram | – | AX=空闲总字节 | AX | 各阶 size×计数（链上数一遍） |
| mm_setstrat | AL=STRAT_BD/FF | CF/AX | AX | 活跃句柄>0 → E_STRATBUSY；FF 首次切换时重建其空闲链 |

伙伴内部：`bd_alloc_body, bd_free_body, bd_resize_body, unlink(b,o), push_front(b,o)`；位操作 `bit_test/set/clr(base,g)`。

### 5.4 strategy_ff.asm（L1 基线）

| 函数 | 输入 | 输出 | 可破坏 | 说明 |
|---|---|---|---|---|
| ff_alloc_body | BX=句柄, CX=size | DX=off, AL=0FFh | AX,CX,DX,SI,DI | §4.5.3 |
| ff_free_body | BX=句柄, DX=off, CX=size | – | AX,CX,SI,DI | §4.5.4 |
| ff_resize_body | BX=句柄, CX=新尺寸 | CF/AX | SI,DI | 原地或搬移 |
| ff_rebuild | – | – | AX,CX,SI,DI | 从 bm_alloc 全量重建 FF 空闲链（setstrat/defrag 后用） |

### 5.5 mm_guard.asm（L3）

| 函数 | 输入 | 输出 | 可破坏 | 说明 |
|---|---|---|---|---|
| g_verify | DX=off, CX=size, AL=strat | CF | AX,BX | 魔数 + TAIL（payload 偏移按策略分支） |
| mm_check | – | AX=错误数 | AX,BX,CX,SI,DI | §4.6，填 chk_log/chk_map（先清空） |
| mm_leaks | – | AX=活跃句柄数 | AX,BX,CX,SI | 填 leak_buf |

### 5.6 mm_bench.asm / ui_shell.asm / ui_view.asm

| 函数 | 输入 | 输出 | 说明 |
|---|---|---|---|
| bench_run | CX=ops | CF | 要求空堆；打印 §4.7 报表；保护 BP |
| shell_main | – | quit 时返回 | 主循环：提示符 → d_getline → 解析 → 分发 → 变更堆的命令后自动 view_map |
| view_map | – | – | HUD + 地图 + 图例全量重绘（保护 BP，DS/ES 按 L0 约定） |

---

## 6. memos.inc 权威内容（include/memos.inc 应与下文一致）

```asm
; ============ MEMOS.INC - global constants (single source of truth) ============
GRAN             EQU 16           ; granule size (bytes)
POOL_GRAN        EQU 4096         ; granule count (64KB pool)
POOL_PARAS       EQU 1000h        ; paragraphs requested via DOS 48h
MAX_ORDER        EQU 12           ; block = 2^(order+4) bytes, max 64KB
MAX_PAYLOAD      EQU 0FFF8h       ; 65528
MAX_HANDLES      EQU 256

MAGIC_ALLOC      EQU 0A55Ah
MAGIC_FREE       EQU 05DD5h
MAGIC_TAIL       EQU 0C3C3h
NIL              EQU 0FFFFh

; handle table entry offsets (8 bytes each)
H_STATUS         EQU 0            ; 00=free slot 01=used
H_LOCK           EQU 1
H_ORDER          EQU 2            ; BD: order 0..12, FF: 0FFh
H_FLAGS          EQU 3            ; bit0=moved bit1=resized
H_OFF            EQU 4
H_SIZE           EQU 6
HENT             EQU 8

; error codes returned in AX with CF set
E_NOMEM          EQU 1
E_BADHND         EQU 2
E_LOCKED         EQU 3
E_CORRUPT        EQU 4
E_HNDFULL        EQU 5
E_BADSIZE        EQU 6
E_UNLOCKFLOW     EQU 7
E_STRATBUSY      EQU 8
E_DOSMEM         EQU 9

STRAT_BD         EQU 0
STRAT_FF         EQU 1

; screen layout (80x25 text mode)
ROW_HUD          EQU 0            ; HUD rows 0-1
ROW_MAP          EQU 2            ; map rows 2-17 (16 rows x 64 cols)
MAP_ROWS         EQU 16
ROW_LEG          EQU 18
ROW_CON          EQU 20           ; console rows 20-24
CON_ROWS         EQU 5

ATTR_FREE        EQU 07h
ATTR_ALLOC       EQU 0Bh
ATTR_LOCK        EQU 0Eh
ATTR_CORRUPT     EQU 0CCh         ; blink red
```

**DATA 段符号归属**（各模块在自己文件内定义并 PUBLIC，他人 EXTRN）：

| 模块 | 符号 |
|---|---|
| mm_core | `pool_seg`(word), `strategy`(word), `free_head`(13 words) |
| mm_handle | `handles`(256×8 bytes) |
| mm_guard | `bm_alloc`(512B), `bm_free`(6656B), `chk_map`(512B), `chk_log`(8×5B), `leak_buf`(16×4B), `s_alloc,s_free,s_fail,s_corrupt,s_moved,s_use,s_peak,s_req`(words) |
| dos_util | `seed`(word), `inbuf`(64B), `con_row`(word) |
| ui_shell | `argc`(word), `argv`(4×9B) |
| main | STACK 段（`SEGMENT PARA STACK 'STACK'`，DW 200h DUP(?)，链接顺序放最后） |

---

## 7. 编码规范与全局不变量

1. **指令集**：8086 严格子集。禁止：`shl reg,imm>1`（须走 CL）、`movzx/movsx`、`push imm`、32 位寄存器、`.386` 伪指令、3 操作数 imul、`lea reg,[reg+reg]` 寻址外的 286+ 语法。
2. **语法**：MASM 5.1；不用 `.MODEL`/`INVOKE`/`STRUCT`/局部变量；段定义统一：
   `CODE SEGMENT PARA PUBLIC 'CODE'`、`DATA SEGMENT PARA PUBLIC 'DATA'`；入口 `START` 在 main.asm（`END START`）。
3. **符号**：全小写下划线命名（`bd_alloc_body`）；每个 .asm 顶部 `INCLUDE ..\include\memos.inc`（路径以 build.bat 为准）。
4. **调用约定**：near call；§5 表格中的可破坏寄存器以外一律保护；错误返回 `STC + AX=E_*`。
5. **段寄存器**：DS 常态 = DATA；池操作需 DS=POOL 时保存/恢复；ES 进出池时同理。
6. **中断使用**：仅 INT 21h / 16h / 10h / 1Ah 与 BIOS 数据区 0040h；核心层（L1/L2）内禁止任何中断调用（中断只属于 L0/L4）。
7. **注释**：源码注释英文；每个函数头注明 输入/输出/破坏/错误码 四要素。
8. **确定性**：分配清零 payload；LCG 种子固定；禁止依赖未初始化内存。

---

## 8. 里程碑计划（M0–M6，含验收标准）

> 时间基准：2026-12-08 → 2027-01-10，共约 4.5 周；每个里程碑 = 一批 AI 任务卡。

| 里程碑 | 内容 | 涉及文件 | 验收标准（全部满足才通过） |
|---|---|---|---|
| **M0** 12/08–12/11<br>环境与骨架 | DOSBox+MASM 工具链、build.bat/run.bat、main.asm 打印横幅并退出、memos.inc 定稿 | tools/*, main.asm, memos.inc | ① build.bat 一次通过生成 memos.exe ② 运行打印 `MEMOS-86 bootstrap OK` ③ AH=4Ah 收缩 + AH=48h 申请成功（失败打印 E_DOSMEM 退出）④ memos.inc 与 §6 逐字一致 |
| **M1** 12/12–12/14<br>伙伴系统核心 | mm_init/mm_alloc/mm_free 总控 + bd_* + 位图宏 + 空闲链 | mm_core.asm | ① alloc 1024×3 → 句柄 0/1/2，偏移 0/2048/4096 ② free h=1 后 alloc 512 → 新句柄 off=2048（复用分裂）③ 全部 free 后 largest=65536 且 free_head[12]=0、bm_free[12] bit0=1 ④ alloc/free 随机 1000 轮（脚本化）后无挂起错误 ⑤ mm_check 错误数=0 |
| **M2** 12/15–12/16<br>句柄与锁 | h_take/h_release/h_valid/mm_lock/mm_unlock 并接入总控 | mm_handle.asm | ① 连续 alloc 16B ×256 → 第 257 次 E_HNDFULL ② lock 后 free → E_LOCKED，unlock 后 free 成功 ③ unlock 次数多于 lock → E_UNLOCKFLOW ④ 非法句柄（256/0FFFFh/空槽）→ E_BADHND ⑤ 双重 free → 第二次 E_BADHND |
| **M3** 12/17–12/20<br>防护与统计 | g_verify/mm_check/mm_leaks/stats 计数、corrupt 注入 | mm_guard.asm | ① alloc 100B → corrupt h → free 返回 E_CORRUPT ② check 错误数=1（kind=2 金丝雀）且地图对应格红闪 ③ ffree 后句柄可复用 ④ leaks 列表与活跃句柄一致 ⑤ stats 各计数与手工推算一致 |
| **M4** 12/21–12/27<br>Shell 与可视化 | dos_util 全套、命令解析 21 条、地图/HUD/图例 | dos_util.asm, ui_shell.asm, ui_view.asm | ① 全部命令按 §4.8 语法可用 ② 地图颜色符合已知分配状态 ③ HUD 数字与 stats 一致 ④ 控制台区 5 行滚行正常、光标常隐 ⑤ demo 剧本第 1–3 步跑通 |
| **M5** 12/28–1/03<br>整理与对比 | mm_defrag、mm_resize、strategy_ff、mm_bench | mm_core/strategy_ff/mm_bench | ① defrag 后（无锁）largest==freeram 且 frag=0% ② fill 模式在 resize/defrag 后保持（dump 验证）③ 锁定块被跳过不搬移 ④ strategy bd↔ff 空堆切换成功、非空 E_STRATBUSY ⑤ bench 同种子 10000 ops 两策略均完成、check errors=0、报表格式符合 §4.7 ⑥ resize 跨阶扩容 payload 保持 |
| **M6** 1/04–1/10<br>集成与报告素材 | demo 全剧本、回归、截图、报告草稿、打包 | 全部 | ① demo 一次跑通并产出 §11.3 全部截图 ② M1–M5 全部验收断言回归通过 ③ 最终 zip 按命名规范打包（组长提交）④ 实验报告 word/pdf 完成 |

裁剪预案：若时间不足，M5 中 strategy_ff+bench 可降级为"仅伙伴系统 + 报告说明"（创新点 1/2/3/5 仍完整）。

---

## 9. 测试计划

| 组 | 内容 | 方法 |
|---|---|---|
| T1 边界尺寸 | size=0→E_BADSIZE；1/8/9/512/65528 正常；65529→E_BADSIZE | Shell 逐条执行比对返回码 |
| T2 句柄 | 满表/非法句柄/双重释放 | M2 验收脚本 |
| T3 锁 | lock/unlock 组合、锁定下 resize 跨阶 | M2/M5 脚本 |
| T4 防护 | corrupt 尾金丝雀 / poke 头魔数 / check 各 kind 均出现一次 | 手工注入 + check |
| T5 碎片与整理 | demo 步骤 2–5 场景；defrag 前后 frag 数字断言 | demo + stats |
| T6 resize | 缩、同阶扩、跨阶扩；fill 模式保全 | fill + dump |
| T7 策略与基准 | 空堆切换、bench 双策略同种子、check errors=0 | strategy + bench |
| T8 回归 | 每个里程碑完成时重跑此前全部脚本 | build + 脚本 |

压力路径：alloc/free 混合 10000 ops（bench 即回归测试）；极端：全部句柄锁定后 defrag（moved=0 但不崩溃）。

---

## 10. AI 协作指南

### 10.1 全局约束卡（每次派任务原样粘贴）

```
[GLOBAL CONSTRAINTS - read first, applies to this and all tasks]
1. Target: 8086 real mode, 16-bit ONLY. Forbidden: shl/shr reg,imm>1 (use CL),
   movzx/movsx, push imm, 32-bit regs, .386 directive, 3-operand imul.
2. Assembler: MASM 5.1 syntax. Segments: CODE SEGMENT PARA PUBLIC 'CODE' /
   DATA SEGMENT PARA PUBLIC 'DATA'. No .MODEL, no INVOKE, no STRUCT.
   Entry label START lives in main.asm. All symbols lowercase_with_underscores.
3. Every .asm starts with: INCLUDE ..\include\memos.inc   (constants, DO NOT
   redefine any EQU locally; the authoritative copy is given below).
4. Calls: near call. Preserve SI/DI/BP/DS/ES in public APIs except registers
   explicitly listed as clobberable in the interface spec. Success = CLC,
   failure = STC + AX = error code (E_* constants).
5. DS is normally DATA. When code must set DS=POOL_SEG, save and restore it.
   ES likewise when used to address the pool.
6. Interrupts allowed: INT 21h/16h/10h/1Ah and BIOS data 0040h ONLY, and only
   in L0 (dos_util) and L4 (ui). Core layers L1/L2 must not call interrupts.
7. NIL=0FFFFh; handles are 0..255; granule=16 bytes; all pool references are
   16-bit offsets inside POOL_SEG.
8. Comments in English. Output: the COMPLETE file content (no diffs, no "..."
   elisions). State module name and milestone in the first comment lines.
9. The authoritative memos.inc is provided below; other module symbols you may
   reference via EXTRN are listed in the task card.
```

### 10.2 任务卡模板

```
[TASK M<x>-<n>] <任务名>
Goal: <一句话>
Files: <本任务允许创建/修改的文件>
Spec sections to follow: <本文档章节号列表>
Given interfaces (EXTRN you may call): <符号列表>
Must implement (PUBLIC): <符号列表>
Acceptance: <引用 §8 对应行，逐条核对>
Deliverable: 完整文件全文 + 自测方法说明
```

### 10.3 已填好的里程碑任务卡

> 派单方式：全局约束卡 + memos.inc 权威内容（§6）+ 任务卡原文。第一个任务额外附带 §2、§3；涉及算法的任务附带 §4 对应小节；涉及接口的附带 §5。

**M0-1 骨架**
```
[TASK M0-1] Project skeleton and bootstrap
Goal: build.bat + run.bat + main.asm that prints "MEMOS-86 bootstrap OK",
shrinks its PSP allocation (AH=4Ah), requests 64KB via AH=48h, prints the
pool segment in hex, exits via AH=4Ch.
Files: tools/build.bat, tools/run.bat, src/main.asm, include/memos.inc
Spec sections: §2.1, §2.2, §6 (write memos.inc verbatim)
Acceptance: §8 M0 rows ①②③④
```

**M1-1 位图与链表原语**
```
[TASK M1-1] Bitmap and free-list primitives (inside mm_core.asm)
Goal: bit_test/bit_set/bit_clr(base,g), push_front(b,o), unlink(b,o),
mm_init (builds pool, one free order-12 block at offset 0).
Files: src/mm_core.asm
Spec: §4.1, §4.3, §4.5.1 (helpers), §5.3 mm_init row, §6
Acceptance: assembles; mm_init returns CLC, free_head[12]=0, bm_free[12] bit0 set
```

**M1-2 伙伴 alloc/free**
```
[TASK M1-2] Buddy alloc/free total control + bodies
Goal: mm_alloc/mm_free per §5.3, with bd_alloc_body/bd_free_body per §4.5.1/.2;
temporarily implement h_take/h_release/h_valid locally (M2 will replace).
Files: src/mm_core.asm, src/mm_handle.asm (stub only)
Spec: §4.2, §4.3, §4.5.1, §4.5.2, §5.2, §5.3
Acceptance: §8 M1 rows ①②③④⑤ (test driver: a temporary main that runs the
M1 transcript and prints offsets/largest - debug UI acceptable, INT 10h only)
```

**M2-1 句柄表与锁**
```
[TASK M2-1] Handle table and locking
Goal: real h_take/h_release/h_valid, mm_lock/mm_unlock per §5.2; remove stubs.
Files: src/mm_handle.asm
Spec: §4.4, §5.2, §6 (H_* offsets)
Acceptance: §8 M2 rows ①-⑤
```

**M3-1 防护与统计**
```
[TASK M3-1] Guard layer: canary verification, full-pool audit, leaks, stats
Goal: g_verify/mm_check/mm_leaks per §5.5; stats accumulation hooks into the
mm_alloc/mm_free/mm_resize/ffree paths (s_* counters PUBLIC).
Files: src/mm_guard.asm
Spec: §4.6, §5.5, §6 (bitmap symbols)
Acceptance: §8 M3 rows ①-⑤
```

**M4-1 平台层 / M4-2 Shell / M4-3 视图**（可并行）
```
[TASK M4-1] Platform layer dos_util.asm: every function in §5.1 exactly.
Spec: §4.8 (screen layout), §5.1, §7. Acceptance: assembles; d_hex16/d_dec/
d_conputs/d_getline demonstrated by a temporary test main.
[TASK M4-2] ui_shell.asm: parser + 21 command handlers + auto-defrag retry
on E_NOMEM. Spec: §4.8, §3.3, §5.3. Acceptance: §8 M4 rows ①④.
[TASK M4-3] ui_view.asm: view_map HUD/map/legend + cmd_demo steps 1-3.
Spec: §4.8, §6 (ROW_*/ATTR_*). Acceptance: §8 M4 rows ②③⑤.
```

**M5-1 defrag / M5-2 resize / M5-3 FF 策略 / M5-4 bench**（串行，均依赖 M3）
```
[TASK M5-1] mm_defrag per §4.5.5. Spec: §4.5.5, §5.3, §4.3. Acceptance: §8 M5 ①③.
[TASK M5-2] mm_resize total control + bd_resize_body per §4.5.6.
Spec: §4.5.6, §5.3. Acceptance: §8 M5 ②⑥.
[TASK M5-3] strategy_ff.asm per §4.5.3/.4 + ff_resize_body/ff_rebuild;
wire mm_setstrat and strategy dispatch in mm_core.
Spec: §4.2, §4.3, §4.5.3, §4.5.4, §5.4. Acceptance: §8 M5 ④.
[TASK M5-4] mm_bench.asm per §4.7 (uses L1 API as a black box).
Spec: §4.7, §5.6. Acceptance: §8 M5 ⑤.
```

**M6-1 演示与素材**
```
[TASK M6-1] cmd_demo full script per §4.8; final regression checklist run;
screenshot capture list of §11.3; packaging.
Spec: §4.8, §8 M6, §11.3. Acceptance: §8 M6 rows ①②③.
```

### 10.4 红旗清单（审阅 AI 产出时逐条检查）

- [ ] 出现 `shl ax,3`、`movzx`、`push 5`、`eax`、`.386` → 立即打回
- [ ] 公共 API 未保护 SI/DI/BP/DS/ES（对照 §5 表格）
- [ ] 错误路径忘了 STC 或没设 AX=错误码
- [ ] DS=POOL 切换后未恢复；或核心层调用 INT 21h
- [ ] 位图移位用 `shr reg,imm>1`
- [ ] 常量未从 memos.inc 引用而是本地重新定义
- [ ] movsb 方向错误（defrag 必须正向复制且源址 > 目标址）
- [ ] 输出有省略号/伪代码占位而非完整文件
- [ ] 符号大小写不一致导致链接缺符号

### 10.5 验收流程

1. `build.bat` 一次通过（警告可留，错误不行）。
2. DOSBox 内执行该里程碑的 transcript/脚本（§8、§9）。
3. 对照验收断言逐条打勾；任何一条不符 → 回炉，不许带病进入下一里程碑。
4. 通过后：git/文件快照存档 `build/m<m>_ok/`（手动复制即可）。

---

## 11. 分工建议与报告映射

### 11.1 三人分工（组长 = 提交人，可兼任一个角色）

| 组员 | 开发范围 | 报告主笔章节 |
|---|---|---|
| A | mm_core、strategy_ff、位图/链表算法 | 关键算法与代码、设计流程 |
| B | mm_handle、mm_guard、mm_bench、测试执行 | 需求分析、测试与对比实验 |
| C | dos_util、ui_shell、ui_view、build/demo | 整体框架、界面与截图、总结 |
| 组长 | 文档维护、集成验收、打包提交 | 摘要、统稿、参考文献核对 |

### 11.2 报告要求 → 项目产出映射

| 报告要求（课程规定） | 对应产出 |
|---|---|
| 需求分析 | §1.2 痛点表 |
| 设计流程 | §8 里程碑 M0–M6 |
| 整体框架 | §3 分层图 + 模块表 + 调用链 |
| 关键算法和代码 | §4.5 伪代码 + 复杂度表 + src 摘录 |
| 总结（优缺点） | §12 |
| 界面/运行/测试截图 | §11.3 |
| 参考文献 | §13 |
| 封面（姓名/班级/学号/贡献/组长联系方式） | 自填 |

### 11.3 截图清单（M6 产出）

1. `map`：初始全灰 → 8×512B 青色 → 3 空洞（外部碎片）
2. `alloc 1200` 落堆尾 + HUD frag 数值
3. `defrag` 前后对比（frag → 0%）
4. `corrupt` → `check`：红闪格 + 错误报告文本
5. `leaks` / `stats` 输出
6. `bench` 双策略两张报表（对比数据）
7. build 全过程（MASM+LINK 输出，证明纯汇编工具链）

---

## 12. 已知限制与风险预案（报告"总结"素材）

**已知限制（如实写进报告"缺点"）**
1. 伙伴系统内部碎片：需求向上取 2 的幂，最坏浪费接近 50%（基准数据可量化）。
2. defrag 是 stop-the-world：整理期间服务暂停（16 位实模式单任务下无实际影响，报告中说明）。
3. 单池 64KB：8086 段限制；多池/段式扩展列为未来工作。
4. 计时精度 18.2Hz：基准结果 ±5% 粒度误差。
5. 金丝雀只检测"写越界后是否被检查"，非实时防护（对齐现代分配器权衡）。

**风险与预案**

| 风险 | 预案 |
|---|---|
| MASM 5.1 获取困难 | 备选 TASM 2.x（masm 兼容模式）或 JWasm（宿主端离线校验语法） |
| 代码段超 64KB | 预估 ~25KB 不会超；若超，拆第二个 CODE 段改 far call |
| AH=48h 失败（内存不足） | POOL_PARAS 降为 0800h（32KB），位图高位闲置，逻辑不变 |
| AI 产出质量不稳 | §10.4 红旗清单 + transcript 验收 + 小步任务卡 |
| tick 太粗 | bench ops 提到 20000 |

---

## 13. 参考文献（报告用，按引用位置标注）

1. Knuth D E. *The Art of Computer Programming, Vol.1: Fundamental Algorithms* §2.5 Dynamic Storage Allocation. Addison-Wesley.（伙伴系统出处）
2. Wilson P R, Johnstone M S, Neely M, Boles D. *Dynamic Storage Allocation: A Survey and Critical Review*. IWMM 1995.（策略对比框架）
3. Apple Computer. *Inside Macintosh: Memory Manager*（句柄/可移动块/紧凑整理设计先例）
4. 沈美明, 温冬婵. *IBM-PC 汇编语言程序设计*. 清华大学出版社.（EXE 段结构、DOS/BIOS 调用）
5. Intel Corporation. *8086 Family User's Manual*.（指令集边界依据）
6. Linux Kernel Documentation: *mm/page_alloc.c*（伙伴系统工程实现参照）、*mm/slab.c*（对象缓存思想，未来工作引用）

---

## 附：当前状态

- [x] 架构设计与本文档 v1.0
- [ ] M0 环境与骨架
- [ ] M1 伙伴系统核心
- [ ] M2 句柄与锁
- [ ] M3 防护与统计
- [ ] M4 Shell 与可视化
- [ ] M5 整理与对比
- [ ] M6 集成与报告
