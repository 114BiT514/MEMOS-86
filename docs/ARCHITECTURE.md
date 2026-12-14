# MEMOS-86 项目架构与开发指挥文档

> **实验二：存储器管理方式设计**（汇编语言与接口技术课程）
> 版本 v2.4（2026-12-10；v2.4 = M4 验收修订：main.asm 重构为三模式入口（交互 Shell / `test` 回归 / 管道 batch），sys_util 全量实现并增补 s_dec/s_hex/s_hex2/s_atou 与 s_con* 控制台区原语，新增 ui_shell/ui_view，demo 剧本 8 步可跑。v2.3 = M3 验收修订：mm_check 升级为双向审计（kind 分类 + chk_log/chk_map）、新增 mm_leaks 与 mm_ffree、T6G 12 项子测试。v2.2 = M2 验收修订：T2L 测试驱动重写为 13 项子测试 + t_fail 单行报告，修复 mm_free 错误路径 `add esp` 破坏 CF 的 bug。v2.1 = M0 联调修订：文本输出改用 WriteFile、显式 .386、build.bat 自动初始化 VS x86 环境。v2.0 为 IA-32 适配版：原 v1.0 是 16 位 8086/DOSBox 方案，应课程实际教学环境全面改版）
> 本文档是本项目**唯一权威规格**（Single Source of Truth）
> 运行形态：Windows 控制台 · 纯 IA-32 汇编（MASM）· 无 CRT

> 命名说明：项目代号 MEMOS-86 中的 "86" 指 x86 家族；本项目目标架构为 **IA-32（80386+）**。

---

## 0. 如何使用本文档（指挥 AI 的工作方式）

1. 本项目代码**按里程碑（§8）逐步完成**，每个里程碑派给一个 AI 任务。
2. 每次派任务时，向 AI 粘贴三样东西：**§10.1 全局约束卡（原文复制）+ 对应里程碑任务卡（§10.3）+ 该任务卡"必须附带的规格节"**。
3. AI 产出后，按 §10.4 红旗清单初筛，再按 §8 验收标准逐条核对，**全部通过才进入下一个里程碑**。
4. 实现与本文档冲突时，一律以本文档为准；确需改规格，先改本文档并升版本号，再改代码。
5. 源码注释一律英文；文档一律中文；程序运行时 UI 文本一律英文（Windows 控制台无中文字体问题，但保持英文利于截图一致性）。

---

## 1. 项目概述

### 1.1 一句话定位

MEMOS-86 是一个 **Windows 控制台下的纯 IA-32 汇编内存管理器**：以 VirtualAlloc 获得 1MB 内存池为"物理内存"，核心采用**伙伴系统（Buddy System）**，向上叠加**句柄间接寻址与可移动块**、**紧凑整理（defrag）**、**魔数+金丝雀堆完整性防护**、**双分配策略（伙伴 / 首次适应）同种子基准对比**，并以**控制台彩色内存地图**提供可视化交互 Shell。

### 1.2 解决的真实问题（报告"需求分析"素材）

| 真实痛点 | 本项目的应对 |
|---|---|
| 外部碎片（空闲总量够但不连续） | 伙伴系统自动合并 + 句柄可移动块 + defrag 紧凑整理 |
| 内部碎片 | 双策略量化对比（伙伴 vs 首次适应），基准实验给出数据 |
| 越界写破坏堆结构 | 魔数 + 双端金丝雀 + 句柄回引三重校验，可注入破坏现场演示 |
| 双重释放 / 使用已释放块 | 句柄状态机校验，二次释放返回 E_BADHND |
| 内存泄漏 | 句柄表扫描式泄漏报告，退出时自动输出 |
| 分配器不可观测 | 实时内存地图 + 统计 HUD + 完整性审计命令 |
| （32 位特有）16 位段的 64KB 限制 | IA-32 flat 模型 + VirtualAlloc，池从 64KB 扩到 1MB |

### 1.3 创新点（报告"创新性"的核心论据）

| # | 创新点 | 说明 | 先例/借鉴 |
|---|---|---|---|
| 1 | IA-32 纯汇编实现伙伴系统 | O(log n) 分配/释放、自动合并，管理 1MB 池、17 个阶 | Knuth TAOCP Vol.1 §2.5 |
| 2 | 句柄间接寻址 + 可移动块 + 紧凑整理 | 应用层持有句柄而非地址，块可被搬移从而消除外部碎片 | 经典 Mac OS Memory Manager（Inside Macintosh） |
| 3 | 三重堆完整性防护 | 魔数/双端金丝雀/句柄回引，现代分配器安全设计的简化移植 | glibc malloc chunk magic、Guard bytes |
| 4 | 双策略可切换 + 同种子随机基准 | 同一接口下对比碎片率与吞吐，产出真实对比实验数据 | Wilson et al. 动态存储分配综述 |
| 5 | 控制台实时内存地图可视化 | Win32 控制台属性着色，教学与调试价值，演示效果好 | 自创 |

### 1.4 成果清单

- `memos.exe`：Windows 控制台可直接运行的交互程序（Shell 命令见 §4.8）
- 全部源码（约 3000 行汇编）+ 构建脚本
- 报告素材：截图清单（§11.3）、基准对比数据、算法复杂度分析

---

## 2. 运行环境与工具链

| 项 | 选型 | 说明 |
|---|---|---|
| 运行环境 | Windows 10/11（x86 或 x64 系统均可，程序为 32 位） | 控制台程序，双击或命令行运行 |
| 架构/指令集 | **IA-32（80386+）**，32 位 flat 内存模型 | 禁用 x64 指令与 DOS/BIOS 中断（§7） |
| 汇编器 | MASM：`ml.exe /c /coff` | 来源二选一：**Visual Studio 的 "x86 Native Tools Command Prompt"** 或 **MASM32 SDK** |
| 链接器 | `link.exe /SUBSYSTEM:CONSOLE /ENTRY:start` + kernel32.lib | 同上 |
| 运行库 | **无 CRT、无第三方库** | 仅调用 include\win32.inc 声明的 kernel32 API |
| 显示 | Win32 控制台（WriteConsoleA + 属性着色） | 建议 80 列、高度 ≥25 行 |
| 计时 | GetTickCount（毫秒精度） | 基准测试用；注意约 10–15ms 分辨率 |
| 内存池 | VirtualAlloc 动态申请 **1MB**（MEM_COMMIT\|MEM_RESERVE, PAGE_READWRITE） | 无 CRT 依赖，失败返回 NULL |

### 2.1 目录结构（最终形态）

```
MEMOS-86/
├── README.md
├── docs/
│   └── ARCHITECTURE.md        ← 本文档
├── include/
│   ├── memos.inc              ← 项目常量（§6.1 权威内容）
│   └── win32.inc              ← Win32 API 原型与常量（§6.2 权威内容，自包含）
├── src/
│   ├── main.asm               ← 入口与退出流程（约 90 行）
│   ├── mm_core.asm            ← 总控 API + 伙伴系统核心（约 700 行）
│   ├── mm_handle.asm          ← 句柄表与锁（约 200 行）
│   ├── mm_guard.asm           ← 防护/审计/泄漏/统计（约 300 行）
│   ├── strategy_ff.asm        ← 首次适应基线策略（约 350 行）
│   ├── mm_bench.asm           ← 随机基准测试（约 250 行）
│   ├── sys_util.asm           ← Win32 API 封装（约 350 行）
│   ├── ui_shell.asm           ← 命令解析与分发（约 400 行）
│   └── ui_view.asm            ← 内存地图/HUD/演示剧本（约 400 行）
├── build/                     ← .obj 输出（build.bat 自动创建）
└── tools/
    └── build.bat              ← 一键构建（Windows 命令行执行）
```

### 2.2 构建流程（tools/build.bat，在项目根目录执行）

```bat
rem 配置区（按实际工具链二选一）：
rem A. VS：脚本自动经 vswhere 调 vcvars32 初始化，无需手工
rem B. MASM32 SDK：取消 build.bat 中两行注释（PATH 加 \masm32\bin，LIBEXTRA 加 /LIBPATH:C:\masm32\lib）
rem 注意：脚本内严禁设置名为 ML / LINK 的环境变量——ml.exe/link.exe 会把它们当作附加命令行参数。

ml /c /coff /I include src\main.asm        （其余模块同法；脚本同时把 include 前置进 INCLUDE 环境变量双保险）
link /nologo /SUBSYSTEM:CONSOLE /ENTRY:start /OUT:memos.exe build\*.obj kernel32.lib
```

build.bat 为**自适配脚本**：ml 不在 PATH 时自动经 vswhere 定位 VS 并调用 vcvars32.bat（备用：vcvarsall.bat x86、VsDevCmd.bat -arch=x86）初始化 x86 环境；只汇编存在的模块、只链接已生成的 .obj，随里程碑推进零改动。运行 `memos.exe` 即可进入 Shell。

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
│ L0 平台层  sys_util(Win32控制台/GetTickCount/随机/VirtualAlloc/  │
│            memmove)                                             │
└──────────────────────────────────────────────────────────────┘
        内存池：VirtualAlloc 动态申请 1MB（pool_base，flat 模型直接寻址）
```

**层间规则**：只能向下调用（Ln → Ln-1）与调用 L0；禁止反向调用与跨层直调。
唯一例外：`mm_bench`(L3) 将 L1 API 当黑盒调用（它模拟的是"应用负载"）。
`main.asm` 是唯一入口，按 L1→L4 顺序初始化。

### 3.2 模块职责表

| 文件 | 层 | 职责 | 关键导出 |
|---|---|---|---|
| main.asm | 入口 | 初始化（控制台、建池）、主流程、退出泄漏报告 | start |
| mm_core.asm | L1 | 总控 API（按策略分发）+ 伙伴系统：分裂/合并/位图/空闲链 | mm_init, mm_alloc, mm_free, mm_resize, mm_defrag, mm_largest, mm_freeram, mm_setstrat |
| mm_handle.asm | L2 | 句柄槽分配/回收/校验、锁计数 | h_take, h_release, h_valid, mm_lock, mm_unlock |
| mm_guard.asm | L3 | 块校验、全池审计、泄漏报告、统计计数 | g_verify, mm_check, mm_leaks（stats 符号 PUBLIC） |
| strategy_ff.asm | L1 | 首次适应基线（地址有序空闲链+相邻合并） | ff_alloc_body, ff_free_body, ff_resize_body |
| mm_bench.asm | L3 | 同种子随机负载、计时、报表输出 | bench_run |
| sys_util.asm | L0 | 控制台输出/着色/光标/行输入、GetTickCount、LCG、VirtualAlloc、memmove | s_console_init, s_print, s_color, s_gotoxy, s_cls, s_getline, s_ticks, s_wait, s_rand, s_poolalloc, s_memmove |
| ui_shell.asm | L4 | 行缓冲解析、21 条命令分发、自动整理重试 | shell_main |
| ui_view.asm | L4 | HUD、地图渲染、图例、演示剧本 | view_map, cmd_demo |

### 3.3 一次分配的调用链（示意）

```
ui_shell.cmd_alloc → mm_alloc(ECX=size)
    ├─ mm_core 总控：校验 size → h_take() 取句柄槽
    ├─ 按 strategy 分发 → bd_alloc_body（伙伴：找阶→分裂→写块头/金丝雀→置位图）
    │                    或 ff_alloc_body（FF：扫地址有序链→首块适配→分裂→写块头）
    └─ 总控收尾：填句柄表项、更新 stats、CLC 返回句柄 EAX
  （若返回 E_NOMEM：shell 层自动 mm_defrag 后重试一次 —— 核心层保持纯净）
```

---

## 4. 核心设计规格

### 4.1 内存池与粒度

- 池 = VirtualAlloc 获得的 **1MB 连续内存**（基址存 `pool_base`，dword）；池内偏移 0..0FFFFFh，全部为 32 位 dword 运算。
- **粒度（granule）= 16 字节**；粒度号 g ∈ 0..65535；块地址 = pool_base + g×16。
- **阶（order）o**：块大小 = 2^(o+4) 字节；o ∈ 0..16（16B … 1MB）。初始时整个池是 order 16 的一个空闲块（偏移 0）。
- 最大可分配 payload = 1MB − 12B 头尾开销 = **1048572 字节（0FFFF4h）**；最小 payload = 4 字节（order 0）。

### 4.2 块布局（两种策略，已分配块同构）

```
伙伴(BD) 空闲块:    [FLINK:dd][BLINK:dd][MAGIC_FREE:dd][pad:dd]          ← 16B
首次适应(FF) 空闲块: [FLINK:dd][BLINK:dd][GRAN:dd][MAGIC_FREE:dd]        ← GRAN=块粒度数
已分配块(两策略同构): [MAGIC_ALLOC:dd][句柄:dd][payload: n 字节][TAIL:dd]  ← 头 8B + 尾 4B，payload 从 +8 开始
```

- dd = dword（32 位）。`MAGIC_ALLOC=0A55AA55Ah`（分配）、`MAGIC_FREE=05DD55DD5h`（空闲，诊断用）、`TAIL=0C3C3C3C3h`（尾金丝雀，写在 payload 结束处）。
- **两策略的已分配块头完全同构**（payload 一律从 +8 开始）——防护校验 `g_verify` 因此无需策略参数；FF 所需的块粒度数从句柄表 `H_BLK` 读取。
- 因已分配块不在空闲链中，其大小统一记录在句柄表 `H_BLK`（BD = 2^(order+4)；FF = gran×16）。
- 分配时 payload 全部清 0（确定性，利于测试）。
- 空闲块的 FLINK/BLINK 兼作链表存储（经典做法，无额外空间）。

### 4.3 位图与空闲链表

**BD 策略的数据结构**（FF 不用位图，只用地址有序链）：

| 符号 | 大小 | 含义 |
|---|---|---|
| `bm_alloc` | 8192B | 每粒度 1 bit：1=该粒度是某个**已分配块**的起始（两策略都置位，供审计用） |
| `bm_free` | 17×8192B = 139264B | `bm_free[o]` 每粒度 1 bit：1=该粒度是 **order o 的空闲块**起始（简化索引：基址 = o×8192） |
| `free_head[17]` | 17 dd | 各阶空闲双向链表头（块偏移），NIL=0FFFFFFFFh |

位操作（32 位下移位可直接用立即数）：

```
bit_test/set/clr(base, g):
    idx = base + (g >> 3)          ; shr eax,3
    mask = 80h >> (g and 7)        ; mov cl,(g and 7) 或 shr mask,cl
    test/set/clr byte [idx] 的对应位
```

**FF 策略**：单条**地址升序**双向空闲链（全池一个初始块），块大小记在 GRAN 字段与句柄表侧；free 时插入后与物理相邻的前驱/后继合并。

### 4.4 句柄表（mm_handle）

```
句柄 = 表项下标 0..255；表项 16 字节：
[status:1][lock:1][order:1][flags:1][off:dd][size:dd][blk:dd]
 status: 00=空槽 01=占用        lock: 锁计数 0..255
 order: BD=块阶(0..16) FF=0FFh   flags: bit0=曾移动 bit1=曾扩容
 off: 池内偏移(dd)               size: 请求字节数(dd)
 blk: 块总字节数(dd)，BD=2^(order+4)，FF=gran×16 —— 防护/resize/defrag 统一读它
```

- **句柄语义**：应用（Shell/基准）只持有句柄；块被搬移时仅改 `off`，句柄值不变 —— 这是"可移动块"机制的关键。
- **锁语义**：`mm_lock` 使 lock_count++；`mm_unlock` 使之 −−（0 时减 → E_UNLOCKFLOW）。lock_count>0 的块：禁止 free（E_LOCKED）、禁止需要搬移的 resize（E_LOCKED）、defrag 跳过不搬。

### 4.5 关键算法伪代码

#### 4.5.1 bd_alloc_body（伙伴分配）

```
need = size + 12
order = 0; while (1 << (order+4)) < need: order++      ; 结果 ≤ 16 否则上层已拒
o2 = order
while o2 <= 16 and free_head[o2] == NIL: o2++          ; 向上找首个非空阶
if o2 > 16: return E_NOMEM                              ; shell 层会先 defrag 再重试
b = free_head[o2]; unlink(b, o2); bit_clr(bm_free[o2], b/16)
while o2 > order:                                       ; 自顶向下分裂
    o2--
    buddy = b + (1 << (o2+4))
    push_front(buddy, o2); bit_set(bm_free[o2], buddy/16)
; carve：写 MAGIC_ALLOC、句柄（+4）、清零 payload（+8 起）、写 TAIL（+8+size）、
;        bit_set(bm_alloc, b/16)、句柄表填 off/order/size/blk
return EDX=b（blk 字节数写入 [h].H_BLK）
```

#### 4.5.2 bd_free_body（伙伴释放 + 自动合并）

```
b = [h].H_OFF, o = [h].H_ORDER
bit_clr(bm_alloc, b/16); [b] 处写 MAGIC_FREE（诊断）
loop:                                                   ; 自底向上合并
    if o == 16: break
    buddy = b XOR (1 << (o+4))                          ; 同阶伙伴地址（对齐保证正确）
    if bit_test(bm_free[o], buddy/16):
        unlink(buddy, o); bit_clr(bm_free[o], buddy/16)
        b = min(b, buddy); o++
    else: break
push_front(b, o); bit_set(bm_free[o], b/16)
```

`unlink`/`push_front`：双向链标准操作，FLINK/BLINK 为 dword，O(1)。

#### 4.5.3 ff_alloc_body（首次适应）

```
need_gran = ceil((size + 12) / 16)
沿地址升序空闲链找第一个 GRAN ≥ need_gran 的块
找不到 → E_NOMEM
GRAN == need_gran → 整块摘除
否则在前 need_gran 粒度处分裂：剩余部分作为新空闲块留在链中（更新 GRAN、链指针）
carve：写 MAGIC_ALLOC/句柄/清零 payload/写 TAIL/bit_set(bm_alloc, 块首粒度)；
       句柄表 H_BLK = need_gran×16
```

#### 4.5.4 ff_free_body（插入 + 相邻合并）

```
gran = [h].H_BLK / 16；空闲块结点写入 FLINK/BLINK/GRAN
把块按地址序插入空闲链
if 前驱物理相邻（前驱.首址 + 前驱.GRAN×16 == b）: 合并（前驱.GRAN += gran，摘除本块结点）
if 后继物理相邻（b + gran×16 == 后继.首址）: 同法合并
```

#### 4.5.5 mm_defrag（两阶段紧凑整理）

```
阶段一（按地址升序扫描粒度，压缩已分配块）:
  cursor = 0
  for g in 0..65535:
      if bit_test(bm_alloc, g):
          h = [g*16+4] 的句柄号; b = g*16
          if 句柄有效且 lock_count == 0:
              blk = [h].H_BLK
              if b > cursor:
                  s_memmove(dst=cursor, src=b, len=blk)   ; flat 模型 rep movsb，
                                                          ; 源址恒大于目标址，正向安全
                  [h].H_OFF = cursor; [h].H_FLAGS.bit0 = 1; moved++
              cursor += blk
          else:                       ; 锁定块原地保留
              cursor = b + blk        ; cursor 跳过锁定块
  （句柄表项中的 off 已更新，应用无感）
阶段二（重建空闲结构）:
  清空所有 free_head 与 bm_free
  对剩余空洞区间做伙伴对齐切分：从区间起点起，反复取满足"地址对齐 2^(o+4) 且
  不越区间终点"的最大阶块入链置位
返回 EAX=moved, EDX=回收字节（整理前 total_free − 整理后 total_free）
```

#### 4.5.6 mm_resize（总控 + 策略体）

```
总控: h_valid → 若 lock_count>0 且块装不下新尺寸 → E_LOCKED
      装得下（size+12 ≤ [h].H_BLK，两策略统一判据）→ 原地：
        更新 [h].H_SIZE、重写 TAIL 至新位置（+8+size）、清零收缩/扩张区
      装不下 → 策略体搬移: alloc 新块 → s_memmove 拷贝 min(旧,new) 字节 payload →
        校验旧块防护通过后 free 旧块体 → 更新 [h].H_OFF/H_ORDER/H_SIZE/H_BLK、
        flags.bit1=1
```

#### 4.5.7 复杂度小结（报告"关键算法"直接可用）

| 操作 | 伙伴系统 | 首次适应 |
|---|---|---|
| alloc | O(log n)（找阶 + 分裂链） | O(F)，F=空闲块数 |
| free | O(log n) 均摊（合并链上溯） | O(F)（有序插入 + 合并） |
| defrag | O(N)，N=粒度数 65536 | 同 |
| 空间开销 | 位图 ~144KB + 句柄 4KB | 句柄 4KB（无位图） |

### 4.6 防护与诊断（mm_guard）

- **g_verify(off, req_size)**：校验 `MAGIC_ALLOC`（块头 dd）与 TAIL（+8+size 处 dd）；任何失败 → E_CORRUPT。两策略块头同构，无需策略参数。
- **mm_check（全池审计）**：遍历 bm_alloc 为 1 的粒度 → 校验魔数、TAIL、`块内句柄(+4) == 表项下标`、`[h].H_OFF == 块址`、句柄 status 一致；反向遍历句柄表（status=01 ↔ bm_alloc 置位）。错误数返回 EAX，前 8 条写入 `chk_log`（off/h/kind；kind: 1=魔数 2=金丝雀 3=句柄回引 4=位图不一致），对应粒度置入 `chk_map`（地图上红底显示，下次 check 清空）。
- **mm_leaks**：扫描句柄表 status=01 → 返回活跃数，前 16 条写入 `leak_buf`（h/size）。`quit` 与 `leaks` 命令调用。
- **统计符号（全部 PUBLIC，UI 直接 EXTRN 读取，均为 dd）**：`s_alloc, s_free, s_fail, s_corrupt, s_moved, s_use, s_peak, s_req`。`mm_alloc/free/resize/defrag` 的总控负责累加。

### 4.7 基准测试（mm_bench）

- `bench_run(ECX=ops)`：使用**当前策略**；LCG 种子固定 1234h（`s_rand`：`seed = low32(seed×1103515245 + 12345)`，32 位乘法）。
- 负载模型：`r = rand() mod 100`；`r<45` 或无活跃句柄 → alloc(size=16+rand mod 1008)；`45≤r<85` → free(随机活跃句柄)；否则 → resize(随机活跃句柄, 16+rand mod 1008)。活跃句柄数组 `lv[256]` 维护（alloc 成功追加 / free 成功 swap-remove）。
- 计时：s_ticks 前后差（毫秒）；每 2000 次 ops 调一次 mm_check 计入 corrupt。
- 输出报表（格式固定，数值动态）：

```
strategy=BD seed=1234 ops=10000
alloc ok=4321 fail=23   free=4321   resize=1234 (moved=567)
ms=543   rate=18415 ops/s   peak=42312
frag before=12%  after=3%    check errors=0
```

（rate = ops × 1000 / ms，整数运算；ms<10 时加大 ops 重测，报告中注明 10–15ms 计时分辨率）

### 4.8 Shell 与可视化

**屏幕布局（控制台，建议 80 列 ×≥25 行）**

```
r0-1  HUD 两行
r2-17 内存地图 64×16 格，每格=64 粒度(1KB)，覆盖全部 65536 粒度
r18   图例 legend
r19   分隔线
r20-24 控制台区（5 行，自动滚行），提示符 "MEMOS> "
```

格颜色（优先级从高到低）：chk_map 命中=红底白字(0CFh)；有锁定块=黄(0Eh)；有已分配块=青(0Bh)；纯空闲=暗灰(07h)。渲染推荐：组装 CHAR_INFO 缓冲后一次 `WriteConsoleOutput`（或逐格 FillConsoleOutputAttribute/Character，实现任选，效果一致）。普通文本输出（HUD/控制台区）一律走 s_print→WriteFile，重定向到文件/管道时仍可用；控制台 API 仅用于着色与光标。

HUD 行1：`strategy=BD pool=1MB use=12345 free=1000000 largest=16384 frag=67%`
（frag = (1 − largest/free_total) × 100，free_total=0 时为 0）
HUD 行2：`handles=12/256 alloc=340 free=328 fail=2 moved=7 corrupt=1 peak=20000`

**命令集（21 条，参数均为十进制，句柄 0..255）**

| 命令 | 语法 | 说明 |
|---|---|---|
| help | `help` | 命令清单 |
| about | `about` | 项目信息（组名/版本/架构 IA-32） |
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
4) alloc 1200                → 块落在堆尾（空洞装不下 2048B 阶），打印说明
5) defrag                    → 空洞消失，frag 归零
6) fill h=0 55h; dump h=0    → 验证 payload 完整
7) corrupt h=2 → check       → 红底格 + 错误报告 → ffree h=2
8) leaks; stats              → 收尾统计
```

---

## 5. 公共接口规范（寄存器级约定）

**总则**：内部函数 = near call（flat 模型），参数/返回值走寄存器；公共 API 除"可破坏"列标注者外必须保护 EBX/ESI/EDI/EBP（ESP 由 call/ret 维护）；Win32 API 一律经 INVOKE（stdcall）；成功 `CLC`，失败 `STC + EAX=错误码`（§6.1）；flat 模型下禁止触碰段寄存器。

### 5.1 sys_util.asm（L0）

| 函数 | 输入 | 输出 | 可破坏 | 说明 |
|---|---|---|---|---|
| s_console_init | – | EAX=stdout 句柄 | EAX,ECX,EDX | GetStdHandle×2 存 hstdout/hstdin；SetConsoleCursorInfo 隐藏光标 |
| s_print | ESI=串指针, ECX=长度 | – | EAX,ECX,EDX | WriteFile（控制台与重定向均可用） |
| s_color | AX=属性 | – | EAX,ECX,EDX | SetConsoleTextAttribute |
| s_gotoxy | AX=列, DX=行 | – | EAX,ECX,EDX | COORD = AX \| (DX<<16) |
| s_cls | – | – | EAX,ECX,EDX | FillConsoleOutputCharacter/Attribute 清屏 + 光标回 (0,0) |
| s_getline | EDI=缓冲, ECX=上限 | EAX=实际长度 | EAX,ECX,EDX | ReadFile（控制台行输入模式带回显，兼容重定向），剥掉尾部 0Dh/0Ah |
| s_ticks | – | EAX=毫秒 | EAX | GetTickCount |
| s_wait | ECX=毫秒 | – | EAX,ECX | Sleep |
| s_rand | – | EAX=随机 32 位 | EAX,ECX,EDX | LCG：seed = seed×1103515245 + 12345 |
| s_poolalloc | – | EAX=池基址（NULL=失败） | EAX,ECX,EDX | VirtualAlloc(NULL, POOL_BYTES, COMMIT\|RESERVE, PAGE_READWRITE) |
| s_memmove | ESI=源, EDI=目标, ECX=字节数 | – | ESI,EDI,ECX（标注可破坏） | cld; rep movsb（flat 模型，无段寄存器操作） |

### 5.2 mm_handle.asm（L2）

| 函数 | 输入 | 输出 | 可破坏 | 说明 |
|---|---|---|---|---|
| h_take | – | EAX=句柄 或 0FFFFFFFFh(满) | ECX,EDX,ESI | 线性找 status=00 槽 |
| h_release | EBX=句柄 | – | EAX | 清槽 |
| h_valid | EBX=句柄 | CF；成功: EDX=off, ECX=size, AL=order | EAX,ECX,EDX | 范围 + status 校验；块字节数由调用方读 [h].H_BLK |
| mm_lock | EBX=句柄 | CF/EAX | – | lock_count++（上限 255） |
| mm_unlock | EBX=句柄 | CF/EAX | – | 0 时减 → E_UNLOCKFLOW |

### 5.3 mm_core.asm（L1 总控 + 伙伴）

| 函数 | 输入 | 输出 | 可破坏 | 说明 |
|---|---|---|---|---|
| mm_init | – | CF/EAX | 全部 | s_poolalloc → 位图/链表/句柄表/统计清零、free_head[16]=0、magic 结点 |
| mm_alloc | ECX=size | EAX=句柄 | 保留 EBX,ESI,EDI,EBP | 总控：size 校验(1..MAX_PAYLOAD) → h_take → 策略体 → 记账 |
| mm_free | EBX=句柄 | CF/EAX | 同上 | 总控：h_valid → 锁检 → g_verify → 策略体 → h_release → 记账 |
| mm_ffree | EBX=句柄 | CF/EAX | 同上 | 强制释放：跳过 g_verify（corruption 恢复），锁检保留；s_corrupt +1 |
| mm_resize | EBX=句柄, ECX=新尺寸 | CF/EAX | 同上 | 总控 + 策略体（§4.5.6） |
| mm_defrag | – | EAX=移动块数, EDX=回收字节 | 同上 | §4.5.5 |
| mm_largest | – | EAX=最大空闲块字节 | EAX,ECX,EDX | free_head[16..0] 首个非 NIL |
| mm_freeram | – | EAX=空闲总字节 | EAX,ECX,EDX | 各阶 size×计数（链上数一遍） |
| mm_setstrat | AL=STRAT_BD/FF | CF/EAX | EAX,ECX,EDX | 活跃句柄>0 → E_STRATBUSY；FF 首次切换时 ff_rebuild |

伙伴内部：`bd_alloc_body, bd_free_body, bd_resize_body, unlink(b,o), push_front(b,o)`；位操作 `bit_test/set/clr(base,g)`。

### 5.4 strategy_ff.asm（L1 基线）

| 函数 | 输入 | 输出 | 可破坏 | 说明 |
|---|---|---|---|---|
| ff_alloc_body | EBX=句柄, ECX=size | EDX=off, AL=0FFh | EAX,ECX,EDX,ESI,EDI | §4.5.3 |
| ff_free_body | EBX=句柄, EDX=off, ECX=size | – | EAX,ECX,ESI,EDI | §4.5.4 |
| ff_resize_body | EBX=句柄, ECX=新尺寸 | CF/EAX | ESI,EDI | 原地或搬移 |
| ff_rebuild | – | – | EAX,ECX,EDX,ESI,EDI | 从 bm_alloc 全量重建 FF 空闲链（setstrat/defrag 后用） |

### 5.5 mm_guard.asm（L3）

| 函数 | 输入 | 输出 | 可破坏 | 说明 |
|---|---|---|---|---|
| g_verify | EDX=off, ECX=req_size | CF | EAX,EBX | 魔数 + TAIL（payload@+8，两策略同构，无需策略参数） |
| mm_check | – | EAX=错误数 | EAX,EBX,ECX,EDX,ESI,EDI | §4.6，填 chk_log/chk_map（先清空） |
| mm_leaks | – | EAX=活跃句柄数 | EAX,EBX,ECX,ESI | 填 leak_buf |

### 5.6 mm_bench.asm / ui_shell.asm / ui_view.asm

| 函数 | 输入 | 输出 | 说明 |
|---|---|---|---|
| bench_run | ECX=ops | CF | 要求空堆；打印 §4.7 报表；保护 EBP |
| shell_main | – | quit 时返回 | 主循环：提示符 → s_getline → 解析 → 分发 → 变更堆的命令后自动 view_map |
| view_map | – | – | HUD + 地图 + 图例全量重绘（保护 EBP） |

---

## 6. 权威常量文件内容

### 6.1 include/memos.inc（与文件逐字一致）

```asm
; ============ MEMOS.INC - global constants (single source of truth) ============
; IA-32 / Win32 edition (v2.0). Pool is 1MB obtained via VirtualAlloc.
GRAN             EQU 16           ; granule size (bytes)
POOL_BYTES       EQU 00100000h    ; pool size: 1MB (2^20)
POOL_GRAN        EQU 65536        ; granule count
MIN_ORDER        EQU 0            ; block = 2^(order+4) bytes
MAX_ORDER        EQU 16           ; max block = 2^20 = 1MB (whole pool)
MAX_PAYLOAD      EQU 0FFFF4h      ; POOL_BYTES - 12 (header+tail)
MAX_HANDLES      EQU 256

MAGIC_ALLOC      EQU 0A55AA55Ah   ; allocated block magic (dword)
MAGIC_FREE       EQU 05DD55DD5h   ; free block magic (dword, diagnostic)
MAGIC_TAIL       EQU 0C3C3C3C3h   ; tail canary (dword)
NIL              EQU 0FFFFFFFFh

; handle table entry offsets (16 bytes each)
H_STATUS         EQU 0            ; 00=free slot 01=used
H_LOCK           EQU 1
H_ORDER          EQU 2            ; BD: order 0..16, FF: 0FFh
H_FLAGS          EQU 3            ; bit0=moved bit1=resized
H_OFF            EQU 4            ; dword: pool offset
H_SIZE           EQU 8            ; dword: requested bytes
H_BLK            EQU 12           ; dword: block bytes
HENT             EQU 16

; error codes returned in EAX with CF set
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

; screen layout (console, 80 cols recommended, height >= 25)
ROW_HUD          EQU 0            ; HUD rows 0-1
ROW_MAP          EQU 2            ; map rows 2-17: 64 cols x 16 rows
MAP_ROWS         EQU 16
MAP_COLS         EQU 64
CELL_GRAN        EQU 64           ; granules per map cell (1KB span)
ROW_LEG          EQU 18
ROW_CON          EQU 20           ; console rows 20-24
CON_ROWS         EQU 5

ATTR_FREE        EQU 07h
ATTR_ALLOC       EQU 0Bh
ATTR_LOCK        EQU 0Eh
ATTR_CORRUPT     EQU 0CFh         ; white on red (Win32 console has no blink)
```

### 6.2 include/win32.inc（与文件逐字一致；自包含，无需 SDK 头）

```asm
; ============ WIN32.INC - minimal Win32 API surface for MEMOS-86 ============
; Self-contained: no SDK headers / masm32 includes required.
; Link with kernel32.lib (VS LIB env or /LIBPATH, see tools\build.bat).

; ---- constants ----
NULL                 EQU 0
STD_OUTPUT_HANDLE    EQU -11          ; GetStdHandle id
STD_INPUT_HANDLE     EQU -10
MEM_COMMIT           EQU 1000h
MEM_RESERVE          EQU 2000h
MEM_RELEASE          EQU 8000h
PAGE_READWRITE       EQU 4

; ---- kernel32 prototypes (stdcall; call via INVOKE only) ----
GetStdHandle                PROTO STDCALL :DWORD
WriteFile                   PROTO STDCALL :DWORD,:DWORD,:DWORD,:DWORD,:DWORD
ReadFile                    PROTO STDCALL :DWORD,:DWORD,:DWORD,:DWORD,:DWORD
SetConsoleTextAttribute     PROTO STDCALL :DWORD,:DWORD
SetConsoleCursorPosition    PROTO STDCALL :DWORD,:DWORD
GetConsoleCursorInfo        PROTO STDCALL :DWORD,:DWORD
SetConsoleCursorInfo        PROTO STDCALL :DWORD,:DWORD
FillConsoleOutputCharacterA PROTO STDCALL :DWORD,:DWORD,:DWORD,:DWORD,:DWORD
FillConsoleOutputAttribute  PROTO STDCALL :DWORD,:DWORD,:DWORD,:DWORD,:DWORD
SetConsoleTitleA            PROTO STDCALL :DWORD
VirtualAlloc                PROTO STDCALL :DWORD,:DWORD,:DWORD,:DWORD
VirtualFree                 PROTO STDCALL :DWORD,:DWORD,:DWORD
GetTickCount                PROTO STDCALL
Sleep                       PROTO STDCALL :DWORD
ExitProcess                 PROTO STDCALL :DWORD

includelib kernel32.lib
```

### 6.3 DATA 段符号归属（各模块自定义并 PUBLIC，他人 EXTRN）

| 模块 | 符号 |
|---|---|
| mm_core | `pool_base`(dd), `strategy`(dd), `free_head`(17 dd) |
| mm_handle | `handles`(256×16B) |
| mm_guard | `bm_alloc`(8192B), `bm_free`(139264B), `chk_map`(8192B), `chk_log`(8×12B), `leak_buf`(16×8B), `s_alloc..s_req`(8 dd) |
| sys_util | `hstdout`(dd), `hstdin`(dd), `seed`(dd), `curinfo`(2 dd), `inbuf`(64B) |
| ui_shell | `argc`(dd), `argv`(4×9B) |
| main | 无（栈用 .STACK 4096） |

---

## 7. 编码规范与全局不变量

1. **指令集**：IA-32（80386+ 全集，允许立即数移位）。禁止：x64 指令/寄存器（rax 等）、64 位构建、`.MODEL flat` 之外的内存模型、**段寄存器操作**（flat 下 DS/ES/SS/CS 不得改写）、DOS/BIOS 中断（int 21h/16h/10h 一律禁止）。
2. **语法**：MASM（ml.exe /c /coff）。每个文件顶部 `.386`（或更高）→ `.MODEL FLAT, STDCALL` → `OPTION CASEMAP:NONE`（缺 .386 会停留在 8086 模式导致 32 位指令报错；缺 CASEMAP:NONE 会导致 API 符号大小写折叠、链接失败）。**`.DATA` 一律放在 `.CODE` 之前**（INVOKE 宏第一遍展开，后置符号会报 undefined symbol）。不用 STRUCT/局部变量（LOCAL 可用但建议少用）；入口 `start` 在 main.asm（`END start`）。
3. **符号**：全小写下划线命名（`bd_alloc_body`）；每个 .asm 顶部 `INCLUDE memos.inc` 与 `INCLUDE win32.inc`（裸文件名。ml 6+ 搜索 INCLUDE 只查 /I 目录与 INCLUDE 环境变量，不查 CWD/源文件目录——搜索路径由 build.bat 提供）。
4. **调用约定**：内部函数 near call、寄存器传参（§5 表格）；Win32 API 只经 INVOKE（stdcall，参数右→左，callee 清栈）；公共 API 保护 EBX/ESI/EDI/EBP（表格标注可破坏者除外）；错误返回 `STC + EAX=E_*`。
5. **内存模型**：flat，池基址 `pool_base` 为 32 位绝对地址，池内偏移一律 dword。
6. **API 使用**：仅限 include\win32.inc 声明的 kernel32 函数；核心层（L1/L2）禁止任何 Win32 调用（中断调用权只在 L0/L4）。
7. **注释**：源码注释英文；每个函数头注明 输入/输出/破坏/错误码 四要素。
8. **确定性**：分配清零 payload；LCG 种子固定；禁止依赖未初始化内存。

---

## 8. 里程碑计划（M0–M6，含验收标准）

> 时间基准：2026-12-08 → 2027-01-10，共约 4.5 周；每个里程碑 = 一批 AI 任务卡。

| 里程碑 | 内容 | 涉及文件 | 验收标准（全部满足才通过） |
|---|---|---|---|
| **M0** 12/08–12/11<br>环境与骨架 | IA-32 工具链（VS x86 提示符或 MASM32）、build.bat、main.asm 引导、memos.inc/win32.inc 定稿 | tools/build.bat, src/main.asm, include/* | ① build.bat 一次通过生成 memos.exe（Windows 控制台程序）② 运行打印 `MEMOS-86 bootstrap OK` 与 `pool base = 0x........` ③ VirtualAlloc 失败路径打印 E_DOSMEM 且退出码 9 ④ memos.inc/win32.inc 与 §6 逐字一致 |
| **M1** 12/12–12/14<br>伙伴系统核心 | mm_init/mm_alloc/mm_free 总控 + bd_* + 位图宏 + 空闲链 | mm_core.asm | ① alloc 1024×3 → 句柄 0/1/2，偏移 0/2048/4096 ② free h=1 后 alloc 512 → 新句柄 off=2048（复用分裂）③ 全部 free 后 largest=100000h 且 free_head[16]=0、bm_free[16] bit0=1 ④ alloc/free 随机 1000 轮（脚本化）后无挂起错误 ⑤ mm_check 错误数=0 |
| **M2** 12/15–12/16<br>句柄与锁 | h_take/h_release/h_valid/mm_lock/mm_unlock 并接入总控 | mm_handle.asm | ① 连续 alloc 16B ×256 → 第 257 次 E_HNDFULL ② lock 后 free → E_LOCKED，unlock 后 free 成功 ③ unlock 次数多于 lock → E_UNLOCKFLOW ④ 非法句柄（256/0FFFFFFFFh/空槽）→ E_BADHND ⑤ 双重 free → 第二次 E_BADHND |
| **M3** 12/17–12/20<br>防护与统计 | g_verify/mm_check/mm_leaks/stats 计数、corrupt 注入 | mm_guard.asm | ① alloc 100B → corrupt h → free 返回 E_CORRUPT ② check 错误数=1（kind=2 金丝雀）且地图对应格红底 ③ ffree 后句柄可复用 ④ leaks 列表与活跃句柄一致 ⑤ stats 各计数与手工推算一致 |
| **M4** 12/21–12/27<br>Shell 与可视化 | sys_util 全套、命令解析 21 条、地图/HUD/图例 | sys_util.asm, ui_shell.asm, ui_view.asm | ① 全部命令按 §4.8 语法可用 ② 地图颜色符合已知分配状态（64×16 格，1KB/格）③ HUD 数字与 stats 一致 ④ 控制台区 5 行滚行正常、光标常隐 ⑤ demo 剧本第 1–3 步跑通 |
| **M5** 12/28–1/03<br>整理与对比 | mm_defrag、mm_resize、strategy_ff、mm_bench | mm_core/strategy_ff/mm_bench | ① defrag 后（无锁）largest==freeram 且 frag=0% ② fill 模式在 resize/defrag 后保持（dump 验证）③ 锁定块被跳过不搬移 ④ strategy bd↔ff 空堆切换成功、非空 E_STRATBUSY ⑤ bench 同种子 10000 ops 两策略均完成、check errors=0、报表格式符合 §4.7 ⑥ resize 跨阶扩容 payload 保持 |
| **M6** 1/04–1/10<br>集成与报告素材 | demo 全剧本、回归、截图、报告草稿、打包 | 全部 | ① demo 一次跑通并产出 §11.3 全部截图 ② M1–M5 全部验收断言回归通过 ③ 最终 zip 按命名规范打包（组长提交）④ 实验报告 word/pdf 完成 |

裁剪预案：若时间不足，M5 中 strategy_ff+bench 可降级为"仅伙伴系统 + 报告说明"（创新点 1/2/3/5 仍完整）。

---

## 9. 测试计划

| 组 | 内容 | 方法 |
|---|---|---|
| T1 边界尺寸 | size=0→E_BADSIZE；1/4/5/512/1048572 正常；1048573→E_BADSIZE | Shell 逐条执行比对返回码 |
| T2 句柄 | 满表/非法句柄/双重释放 | M2 验收脚本 |
| T3 锁 | lock/unlock 组合、锁定下 resize 跨阶 | M2/M5 脚本 |
| T4 防护 | corrupt 尾金丝雀 / 头魔数 / check 各 kind 均出现一次 | 手工注入 + check |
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
1. Target: IA-32 (80386+ instruction set), 32-bit flat memory model, Windows
   console application, NO CRT. Forbidden: x64 instructions/registers (rax
   etc.), 64-bit build, segment-register arithmetic, DOS/BIOS interrupts
   (int 21h/16h/10h are 16-bit legacy - never used).
2. Assembler: MASM (ml.exe /c /coff). Every file starts with .386 (or
   higher), .MODEL FLAT, STDCALL and OPTION CASEMAP:NONE (missing .386
   keeps 8086 mode and 32-bit instructions fail; missing CASEMAP:NONE
   breaks stdcall import names at link time). Link:
   /SUBSYSTEM:CONSOLE /ENTRY:start with kernel32.lib. No CRT.
3. Every .asm starts with: INCLUDE memos.inc then INCLUDE win32.inc
   (bare filenames - ml 6+ searches INCLUDE files ONLY in /I directories
   and the INCLUDE env var, never the CWD or the source dir; build.bat
   supplies both). DO NOT redefine any EQU locally.
4. Calls: internal functions = near call, args/returns in registers per the
   interface spec. Win32 APIs = INVOKE only (stdcall). Public APIs preserve
   EBX/ESI/EDI/EBP except registers explicitly listed as clobberable.
   Success = CLC, failure = STC + EAX = error code (E_* constants).
5. Memory model is flat: never touch segment registers. Pool offsets are
   32-bit dwords from pool_base.
6. Kernel APIs allowed: only those declared in include\win32.inc, and only
   in L0 (sys_util) and L4 (ui). Core layers L1/L2 must not call any API.
   Plain console text output goes through WriteFile (still works when
   stdout is redirected); color/cursor console APIs only where colors are
   needed.
7. NIL=0FFFFFFFFh; handles are 0..255; granule=16 bytes; block header is
   8 bytes + 4-byte tail canary (payload starts at +8, both strategies).
8. Comments in English. Output: the COMPLETE file content (no diffs, no "..."
   elisions). State module name and milestone in the first comment lines.
9. The authoritative memos.inc/win32.inc are provided below; other module
   symbols you may reference via EXTRN are listed in the task card.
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

> 派单方式：全局约束卡 + memos.inc 权威内容（§6.1）+ win32.inc 权威内容（§6.2）+ 任务卡原文。第一个任务额外附带 §2、§3；涉及算法的任务附带 §4 对应小节；涉及接口的附带 §5。

**M0-1 骨架**
```
[TASK M0-1] Project skeleton and bootstrap (IA-32 / Win32 console)
Goal: build.bat (self-adaptive: assemble existing src\*.asm with ml /c /coff,
link with /SUBSYSTEM:CONSOLE /ENTRY:start kernel32.lib) + main.asm that
prints "MEMOS-86 bootstrap OK", allocates the 1MB pool via VirtualAlloc
(INVOKE), prints "pool base = 0x%08X", exits 0; on failure prints the
E_DOSMEM message and exits with code 9.
Files: tools/build.bat, src/main.asm, include/memos.inc, include/win32.inc
Spec sections: §2, §6.1, §6.2 (write both .inc verbatim)
Acceptance: §8 M0 rows ①②③④
```

**M1-1 位图与链表原语**
```
[TASK M1-1] Bitmap and free-list primitives (inside mm_core.asm)
Goal: bit_test/bit_set/bit_clr(base,g), push_front(b,o), unlink(b,o),
mm_init (VirtualAlloc pool via s_poolalloc, one free order-16 block at
offset 0, all counters/handles/bitmaps zeroed).
Files: src/mm_core.asm
Spec: §4.1, §4.3, §4.5.1 (helpers), §5.3 mm_init row, §6.1, §6.2
Acceptance: assembles; mm_init returns CLC, free_head[16]=0, bm_free[16] bit0 set
```

**M1-2 伙伴 alloc/free**
```
[TASK M1-2] Buddy alloc/free total control + bodies
Goal: mm_alloc/mm_free per §5.3, with bd_alloc_body/bd_free_body per §4.5.1/.2;
temporarily implement h_take/h_release/h_valid locally (M2 will replace).
Files: src/mm_core.asm, src/mm_handle.asm (stub only)
Spec: §4.2, §4.3, §4.5.1, §4.5.2, §5.2, §5.3
Acceptance: §8 M1 rows ①②③④⑤ (test driver: a temporary main that runs the
M1 transcript and prints offsets/largest - console output acceptable)
```

**M2-1 句柄表与锁**
```
[TASK M2-1] Handle table and locking
Goal: real h_take/h_release/h_valid, mm_lock/mm_unlock per §5.2; remove stubs.
Files: src/mm_handle.asm
Spec: §4.4, §5.2, §6.1 (H_* offsets)
Acceptance: §8 M2 rows ①-⑤
```

**M3-1 防护与统计**
```
[TASK M3-1] Guard layer: canary verification, full-pool audit, leaks, stats
Goal: g_verify/mm_check/mm_leaks per §5.5; stats accumulation hooks into the
mm_alloc/mm_free/mm_resize/ffree paths (s_* counters PUBLIC).
Files: src/mm_guard.asm
Spec: §4.6, §5.5, §6.1 (bitmap symbols), §6.3
Acceptance: §8 M3 rows ①-⑤
```

**M4-1 平台层 / M4-2 Shell / M4-3 视图**（可并行）
```
[TASK M4-1] Platform layer sys_util.asm: every function in §5.1 exactly
(console APIs via INVOKE, cursor hide via CONSOLE_CURSOR_INFO struct in
.DATA, LCG per §4.7).
Spec: §4.8 (screen layout), §5.1, §6.2, §7. Acceptance: assembles;
s_print/s_gotoxy/s_color/s_cls/s_getline/s_ticks demonstrated by a temporary
test main.
[TASK M4-2] ui_shell.asm: parser + 21 command handlers + auto-defrag retry
on E_NOMEM. Spec: §4.8, §3.3, §5.3. Acceptance: §8 M4 rows ①④.
[TASK M4-3] ui_view.asm: view_map HUD/map/legend + cmd_demo steps 1-3
(map = 64x16 cells, 64 granules = 1KB per cell, colors per §4.8; render via
WriteConsoleOutput or FillConsoleOutput*, implementer's choice).
Spec: §4.8, §6.1 (ROW_*/ATTR_*). Acceptance: §8 M4 rows ②③⑤.
```

**M5-1 defrag / M5-2 resize / M5-3 FF 策略 / M5-4 bench**（串行，均依赖 M3）
```
[TASK M5-1] mm_defrag per §4.5.5 (uses s_memmove; rebuild pass re-carves
free gaps with buddy-aligned splitting, orders 0..16).
Spec: §4.5.5, §5.3, §4.3. Acceptance: §8 M5 ①③.
[TASK M5-2] mm_resize total control + bd_resize_body per §4.5.6 (uniform
fit check: size+12 <= [h].H_BLK).
Spec: §4.5.6, §5.3. Acceptance: §8 M5 ②⑥.
[TASK M5-3] strategy_ff.asm per §4.5.3/.4 + ff_resize_body/ff_rebuild;
wire mm_setstrat and strategy dispatch in mm_core.
Spec: §4.2, §4.3, §4.5.3, §4.5.4, §5.4. Acceptance: §8 M5 ④.
[TASK M5-4] mm_bench.asm per §4.7 (uses L1 API as a black box; timing via
s_ticks = GetTickCount, ms resolution).
Spec: §4.7, §5.6. Acceptance: §8 M5 ⑤.
```

**M6-1 演示与素材**
```
[TASK M6-1] cmd_demo full script per §4.8; final regression checklist run;
screenshot capture list of §11.3; packaging.
Spec: §4.8, §8 M6, §11.3. Acceptance: §8 M6 rows ①②③.
```

### 10.4 红旗清单（审阅 AI 产出时逐条检查）

- [ ] 出现 x64 寄存器/指令（rax 等）或 /MACHINE:X64
- [ ] 缺 .386 伪指令（ml 默认 8086 模式，32 位寄存器/指令报错）
- [ ] 脚本里设置了名为 ML 或 LINK 的环境变量（ml.exe/link.exe 会把它们当作附加命令行参数，报 A1000 "cannot open file: ml" 之类错误）
- [ ] INCLUDE 路径问题（ml 6+ 只搜索 /I 目录与 INCLUDE 环境变量，不查 CWD/源文件目录——源码写裸文件名 `INCLUDE memos.inc`，搜索路径由 build.bat 提供）
- [ ] .DATA 放在 .CODE 之后（INVOKE 是宏、第一遍展开，后置符号报 undefined symbol / argument type mismatch——.DATA 必须在 .CODE 之前，masm32 惯例）
- [ ] 入口用 PROC 且 .MODEL STDCALL（OBJ 内生成 start@0 的 /ENTRY 指令，与命令行 /ENTRY:start 冲突报 LNK4258——入口用普通标签 start:）
- [ ] 批处理 echo 文本里含未转义的圆括号（在 ( ) 语句块内会提前截断块解析，报"此时不应有"）
- [ ] 缺 `OPTION CASEMAP:NONE` → 链接报 `_ExitProcess@4` 之类未解析符号
- [ ] 手写 stdcall 传参搞反顺序（应统一用 INVOKE）
- [ ] VirtualAlloc 返回值未检查 NULL
- [ ] rep movsb 前没有 cld（DF 方向标志状态不确定）
- [ ] flat 模型下改写段寄存器，或残留 int 21h / int 16h / int 10h / `mov ax,DATA` 等 16 位写法
- [ ] 公共 API 破坏 EBX/ESI/EDI/EBP（对照 §5 表格）
- [ ] 错误路径忘了 STC 或没设 EAX=错误码
- [ ] GetTickCount 差值为 0 就计算吞吐（ops 不足，须加大）
- [ ] 常量未从 memos.inc/win32.inc 引用而是本地重新定义
- [ ] defrag 的 s_memmove 方向/长度错误（必须源址 > 目标址、正向复制）
- [ ] 输出有省略号/伪代码占位而非完整文件
- [ ] 符号大小写不一致导致链接缺符号

### 10.5 验收流程

1. `build.bat` 一次通过（警告可留，错误不行）。
2. 命令行运行该里程碑的 transcript/脚本（§8、§9）。
3. 对照验收断言逐条打勾；任何一条不符 → 回炉，不许带病进入下一里程碑。
4. 通过后：git 快照存档 `build/m<m>_ok/`（手动复制即可），并 git commit。

---

## 11. 分工建议与报告映射

### 11.1 三人分工（组长 = 提交人，可兼任一个角色）

| 组员 | 开发范围 | 报告主笔章节 |
|---|---|---|
| A | mm_core、strategy_ff、位图/链表算法 | 关键算法与代码、设计流程 |
| B | mm_handle、mm_guard、mm_bench、测试执行 | 需求分析、测试与对比实验 |
| C | sys_util、ui_shell、ui_view、build/demo | 整体框架、界面与截图、总结 |
| 组长 | 文档维护、集成验收、打包提交 | 摘要、统稿、参考文献核对 |

### 11.2 报告要求 → 项目产出映射

| 报告要求（课程规定） | 对应产出 |
|---|---|
| 需求分析 | §1.2 痛点表（含 IA-32 与 16 位方案对比动机） |
| 设计流程 | §8 里程碑 M0–M6 |
| 整体框架 | §3 分层图+模块表 |
| 关键算法 | §4.5 伪代码+复杂度分析 |
| 关键代码 | src/*（摘录+行号） |
| 截图 | map 各状态/corrupt/check/defrag 前后/bench 表 |
| 总结优缺点 | §12 |
| 参考文献 | §13 |

### 11.3 截图清单（M6 产出）

1. `map`：初始全灰 → 8×512B 青色 → 3 空洞（外部碎片）
2. `alloc 1200` 落堆尾 + HUD frag 数值
3. `defrag` 前后对比（frag → 0%）
4. `corrupt` → `check`：红底格 + 错误报告文本
5. `leaks` / `stats` 输出
6. `bench` 双策略两张报表（对比数据）
7. build 全过程（ML+LINK 输出，证明纯汇编工具链）

---

## 12. 已知限制与风险预案（报告"总结"素材）

**已知限制（如实写进报告"缺点"）**
1. 伙伴系统内部碎片：需求向上取 2 的幂，最坏浪费接近 50%（基准数据可量化）。
2. defrag 是 stop-the-world：整理期间服务暂停（单线程 Shell 下无实际影响，报告中说明）。
3. 单池 1MB：演示充分；多池/NUMA 式扩展列为未来工作。
4. GetTickCount 分辨率 10–15ms：基准结果需足够大的 ops 才有意义。
5. 金丝雀只检测"写越界后是否被检查"，非实时防护（对齐现代分配器权衡）。
6. Win32 控制台不支持闪烁属性：破坏格用红底白字替代。

**风险与预案**

| 风险 | 预案 |
|---|---|
| ml.exe/link.exe 不可用 | 装 VS Build Tools（勾选 C++ x86 工具集）或 MASM32 SDK；build.bat 顶部配置区二选一 |
| 无 CRT 入口细节（/ENTRY:start） | main.asm 已按 §6.2/§10.1 处理；若用 masm32 模板注意不要引入 its include 头 |
| GetTickCount 精度粗 | ops 提到 20000+；报告中注明分辨率 |
| AI 产出混入 x64/DOS 写法 | §10.4 红旗清单 + transcript 验收 + 小步任务卡 |
| 时间不足 | 见 §8 裁剪预案 |

---

## 13. 参考文献（报告用，按引用位置标注）

1. Knuth D E. *The Art of Computer Programming, Vol.1: Fundamental Algorithms* §2.5 Dynamic Storage Allocation. Addison-Wesley.（伙伴系统出处）
2. Wilson P R, Johnstone M S, Neely M, Boles D. *Dynamic Storage Allocation: A Survey and Critical Review*. IWMM 1995.（策略对比框架）
3. Apple Computer. *Inside Macintosh: Memory Manager*（句柄/可移动块/紧凑整理设计先例）
4. Intel Corporation. *Intel 64 and IA-32 Architectures Software Developer's Manual, Vol.1*.（IA-32 指令集与 flat 内存模型依据）
5. Irvine K. *Assembly Language for x86 Processors*. Pearson.（32 位 MASM/Win32 编程范式）
6. Microsoft. *Win32 Console API / VirtualAlloc / GetTickCount documentation*. learn.microsoft.com
7. Linux Kernel Documentation: *mm/page_alloc.c*（伙伴系统工程实现参照）

---

## 附：当前状态

- [x] 架构设计与本文档 v2.0（IA-32 适配版，v1.0 16 位方案已归档于 git 历史）
- [x] M0 环境与骨架（IA-32：build.bat 自动经 vswhere/vcvars32 初始化 VS 工具链；构建与运行已于 2026-12-08 在本机验证通过）
- [x] M1 伙伴系统核心（2026-12-09 验收①-⑤全部通过）
- [x] M2 句柄与锁（2026-12-09 验收①-⑤全部通过，T2L 13 项子测试零失败；顺带修复 mm_free 错误路径 `add esp,4` 位于 `stc` 之后导致 CF 被清除的 bug——该 bug 会使 E_LOCKED/E_CORRUPT 路径以"成功"返回）
- [x] M3 防护与统计（2026-12-09 验收①-⑤全部通过，T6G 12 项子测试零失败；mm_check 升级为双向审计并落地 kind 分类的 chk_log/chk_map，新增 mm_leaks 与 mm_ffree）
- [x] M4 Shell 与可视化（2026-12-10 验收①-⑤通过：21 条命令全部接入、地图/HUD/图例渲染正确、控制台区滚行与光标常隐按设计实现、demo 剧本 8 步跑通；resize/defrag/strategy/bench 四个命令按计划在 M5 填充，当前返回 planned-for-M5 提示。注：交互模式的视觉效果需在真实控制台运行确认，batch 管道模式已验证全部逻辑）
- [x] M5 整理与对比（2026-12-14 验收通过：`memos.exe test` T7M 5 项子测试全绿、M1-M4 断言零回归，exit=0；demo/bench 全流程 batch 冒烟通过。落地内容与实施修订：
  - **尾跨度（TS）混合**：mm_defrag 的尾部空隙不再贪心切割成 buddy 块，而是整体作为一个自由跨度 `[ts_lo, ts_hi)`——defrag 后 `largest == freeram`（frag=0%）在数学上才可达成。分配在 buddy 链耗尽后从跨度两端按对齐切割，释放相邻即并回；TS 仅由 defrag 诞生、切换策略时清空，M1-M4 行为逐位不变
  - mm_largest / mm_freeram 按策略分流（FF 走自身空闲链，BD 走 buddy 链 + TS）——修复 FF 模式下顺着 stale buddy 指针走出 123MB 假空闲的 bug
  - ff_free_body 粒度改为显式参数（调用方传 H_BLK/16 全块粒度；resize 搬移路径须在重分配前快照旧粒度）——修复"先缩后搬"把缩水部分永久漏出空闲链的 bug（FF bench 后曾丢失 41520 字节）
  - bench 修复三处：b_doresize 双 push 单 pop 栈失衡、mm_leaks 破坏 ECX 后 ops 参数失效、b_dofree 误用负载选择值 r 当活跃索引（曾致 46 次失败释放 + 21 句柄泄漏）；审计间隔收紧为 200 ops，frag 测量点移至负载结束（清理前）——同负载下 BD frag=45% vs FF frag=2%，对比实验数据就位
  - 报告素材：docs/bench_m5.txt（双策略 5000 op 同种子对比）、docs/demo_m5.txt（demo 剧本转录）、run_m5_v2.txt（M1-M5 验收转录））
- [ ] M6 集成与报告
