# l4d2_witch_pursuit_manager

> **硬依赖（4_ 组）**：本插件必须和 `4_actions拓展` 一起安装，否则无法正常工作。
>
> 原因：本插件通过 actions 扩展 hook NextBot 的 `WitchAttack` / `WitchKillIncapVictim` 行为回调，actions 扩展负责在正确的 ABI 下拦截这些行为；缺少 actions 时插件会在加载时记录依赖错误，`OnActionCreated` / `OnActionDestroyed` 不会触发，无法接管 Witch 目标（GetVictim 补丁仍会尝试应用，但完整功能不可用）。



> 修复多角色情况下Witch的目标异常

插件文件：`l4d2_witch_pursuit_manager.smx`　源码：`l4d2_witch_pursuit_manager.sp`　gamedata：`l4d2_witch_pursuit_manager.txt`　当前版本：**1.1.1**

## 支持环境

- 游戏：Left 4 Dead 2 专用服务器（Windows / Linux）
- 版本：**Windows 2243** 已验证（Windows 签名基于 2243 `server.dll`）；**Linux** 使用符号名（测试服已验证）
- SourceMod：**1.11+**（推荐 1.12；需要 DHooks，SM 1.11+ 通常自带，若 `sm exts list` 中没有 dhooks 请单独安装）
- MetaMod:Source：**1.11+**
- actions 扩展：**3.9.2+ 已验证（含 3.9.2、4.0.1）**；低于 3.9.2 的旧版本未测试

## 依赖插件

| 插件 | 作用 | 是否必须 |
|---|---|---|
| `actions` 扩展 | 提供 `OnActionCreated` / `OnActionDestroyed`；**3.9.2+ 已验证（含 4.0.1）**，低于 3.9.2 的旧版本未测试 | **必须** |
| `left4dhooks` | 仅 `safezone` 安全区功能需要 `L4D2_OnGetScriptValueInt` 转发；缺少时目标修复与交接逻辑不受影响，但安全区功能不生效 | 可选 |

## 加载顺序

确保 `actions` 扩展已加载（本插件会通过 `actionslib` 自检并在缺失时写 `LogError`）；需要安全区功能时再加载 `left4dhooks`。

## 安装

| 平台 | 插件 | gamedata |
|---|---|---|
| Windows / Linux | `left4dead2/addons/sourcemod/plugins/l4d2_witch_pursuit_manager.smx` | `left4dead2/addons/sourcemod/gamedata/l4d2_witch_pursuit_manager.txt` |

配置文件路径：`left4dead2/cfg/sourcemod/l4d2_witch_pursuit_manager.cfg`。

本开源包使用默认的 `AutoExecConfig(true, "l4d2_witch_pursuit_manager")` 路径（不放在 `All_round_cfg` 子目录）；首次加载时若 cfg 不存在会自动生成。若你使用自定义整合包路径，请以实际源码中的 `AutoExecConfig` 参数为准。

## 控制台变量

| cvar | 默认值 | 说明 |
|---|---|---|
| `l4d2_witch_pursuit_manager_enable` | `1` | 插件总开关（0：关 \| 1：开） |
| `l4d2_witch_pursuit_manager_debug` | `0` | 调试输出（0：关闭 \| 1：开启） |
| `l4d2_witch_pursuit_manager_safezone` | `0` | 允许女巫进入安全区域追击（0：否 \| 1：是） |
| `l4d2_witch_pursuit_manager_switch_survivor` | `1` | 女巫是否可以把目标转移至其他生还者（0：否 \| 1：是） |
| `l4d2_witch_pursuit_manager_switch_infected` | `0` | 女巫是否可以把目标转移至感染者（0：否 \| 1：是） |

> `l4d2_witch_pursuit_manager_enable 0` 现在会同时停用：
> GetVictim 补丁、WitchAttack / WitchKillIncapVictim 对象改写、脚本值覆写、交接与目标切换回调。
> 运行时从 1 改为 0 会还原 GetVictim 补丁；已经存在的 WitchAction 对象中的角色字段不会自动回滚，下一次创建对象时会按新的开关状态处理。

## v1.1.0 更新与优化

> 本版本保持原有“跟随承接者”的目标同步语义不变，重点补强交接返回值、目标有效性和状态生命周期。

### 1. 交接入口校验引擎返回值

- `ReplaceWithBot` 按返回值确认实际创建的承接 Bot；返回空或非生还者 Bot 时不猜测、不改指，仅在返回值不可用时回退 `userid` 反查 + 快照差集。
- `TakeOverBot` 检查 bool 返回值：失败时不改指（避免把女巫目标交给未成功接管的玩家）；成功且玩家在生还者阵营时才改指。
- `ChangeTeam` 按引擎实际返回 `void` 声明；嵌套 Bot 入队等非生还者 `ChangeTeam` 调用不触碰交接快照。

### 2. DHook 返回类型 / 回调签名规范化

- `ReplaceWithBot`：`ReturnType_CBaseEntity`；
- `TakeOverBot`：`ReturnType_Bool`；
- `ChangeTeam`：`ReturnType_Void`；
- 有返回值的 Pre 回调补齐 `hReturn` 参数，避免 `hParams` 实际收到 `hReturn` 的隐式错位。

### 3. 目标有效性校验

- Kill 动作创建时，只有 `WitchAttack` 当前句柄指向在场客户端且索引/序列号匹配时才同步；否则回退交接别名；
- 多个 `WitchAttack` 对象并存时取最新创建的那个；
- `ApplyAlias` 对“有效生还者 Bot”的保护增加序列号校验，索引复用后的旧句柄不再被误判为有效；
- `RetargetObjects` 只允许改指到当前在场的生还者，避免失败交接/丧尸 Bot 替换误写旁观者或感染者。

### 4. 状态隔离与生命周期

- `ReplaceWithBot` / `ChangeTeam` 快照按客户端隔离，嵌套调用不覆盖外层快照；
- 新增 `OnMapStart` 清理对象列表、别名表与快照，避免跨图误改指；`OnClientDisconnect` 清理按客户端临时状态；
- `OnPluginEnd` 显式关闭 detour、释放 `g_aObj`、复位补丁标记；
- 总开关停用时同时清理残留交接状态。

### 5. 依赖自检与配置

- `OnAllPluginsLoaded` 使用 `LibraryExists("actionslib")` 判断 actions 扩展，并以 `GetFeatureStatus(...) == Unavailable` 作为兼容兜底；只在确认缺失时写 `LogError` 并附带 `GetExtensionFileStatus` 诊断；
- 修正早期 v1.1.0 构建中仅用 `GetFeatureStatus(...) != Available` 导致“actions 已加载仍误报缺失”的问题；如你使用过 17,456 字节的早期 smx，请更新为本版本 smx；
- 开源包 cfg 使用默认路径，调试输出统一为 0/1。

## v1.1.1 更新：头部朝向同步（纯视觉）

- 交接改指 `WitchAttack` / `WitchKillIncapVictim` 的 `+0x34` 时，同时同步 `Infected::m_clientLookatTarget` 到新目标；
- 通过 `FindSendPropInfo("Witch", "m_clientLookatTarget")` + `SetEntPropEnt` 写入 EHANDLE，只影响客户端 `C_Infected::UpdateBody()` 的头部/上身 pose，不改变 AI、目标或伤害；
- 解决倒地展示阶段（`ACT_TERROR_WITCH_KILL_DISPLAY`）逻辑目标已更换、头部仍盯着旧目标的问题；
- debug 新增日志 `头部朝向同步：actor=... → ...`；网络属性不可用时仅输出一次 `找不到 Witch 的 m_clientLookatTarget 网络属性（...），头部朝向同步不可用` 并静默降级；
- 限制：只同步头部/上身 lookat；`ACT_TERROR_WITCH_KILL_DISPLAY/LOOP` 是 `MOTION_CONTROLLED_XY`，全身动画根朝向仍由动画决定；服务器端 `m_viewVector` / pose 未同步，头部 hitbox 可能短暂滞后到 Kill 动作调用 `AimHeadTowards` 后对齐。

## 编译（可选）

```
spcomp64.exe left4dead2/addons/sourcemod/scripting/l4d2_witch_pursuit_manager.sp -i left4dead2/addons/sourcemod/scripting/include -o left4dead2/addons/sourcemod/plugins/l4d2_witch_pursuit_manager.smx
```

编译依赖：标准 include（sourcemod / sdktools / actions / dhooks）。

## Windows 签名与 gamedata 踩坑记录

本插件在 Windows 上踩过的坑，主要不是业务逻辑，而是**签名/内联/结构体字段**问题。记录如下，方便后续维护。

### 1. `DD::` 函数条目必须放在 `Functions`，不能放进 `Signatures`

`gamedata` 中：

```text
"Functions"
{
    "DD::CTerrorPlayer::ChangeTeam"
    {
        "signature" "CTerrorPlayer::ChangeTeam"
        ...
    }
}
```

和：

```text
"Signatures"
{
    "CTerrorPlayer::ChangeTeam"
    {
        "library" "server"
        "windows" "..."
    }
}
```

是两个不同分区。

- `DHookCreateFromConf` / `DynamicDetour.FromConf` 使用 `DD::...` 条目时，该条目必须在 `Functions`；
- 把 `DD::...` 误放进 `Signatures`，会出现 `Failed to find address` 或 `detour 失败`；
- 本插件最终**不使用** `GoAwayFromKeyboard` 作为判据，相关签名已移除。

### 2. Windows 把 `ReplaceWithBot` 内联进了 `CTerrorPlayer::ChangeTeam`

Linux 的 `CTerrorPlayer::ChangeTeam` 是一大串逻辑，内部直接调用 `ReplaceWithBot`；  
Windows 编译器把 `ReplaceWithBot` 的代码复制进了 `CTerrorPlayer::ChangeTeam`，因此：

- 只 Hook `ReplaceWithBot`，玩家直接加入旁观者时**不会触发**；
- 必须 Hook 派生 `CTerrorPlayer::ChangeTeam`；
- 本插件使用：

```text
Windows 2243: 55 8B EC 81 EC A4 03 00 00
```

并在 Pre/Post 做：

```text
Pre  : 记录旧阵营 + 生还者 Bot 快照
Post : 生还者离开队伍时，用快照差集找到新承接 Bot，再改指 Witch 目标
```

### 3. `WitchAttack::GetVictim` 的条件跳转方向，Linux / Windows 相反

Linux：

```asm
cmp eax, 8
jz  handle_path
```

Windows：

```asm
cmp eax, 8
jnz character_path
```

所以：

- Linux：`jz` → `jmp`；
- Windows：必须把 `jnz` 改成 `EB 00`（跳到下一条指令），  
  不能只把 `0x75` 改成 `0xEB`，否则会带着原位移跳到角色索引分支。

### 4. `+0x38` 不是所有 Witch 动作的“角色字段”

- `WitchAttack`：`+0x38` 是受害者角色，写 `8` 可以强制走 `+0x34` 实体句柄；
- `WitchKillIncapVictim`：`+0x38` 是内嵌的 `CountdownTimer` 对象，  
  写 `8` 会让引擎把它当指针调用，倒地攻击时崩溃在 `server.dll + 0x420d19`。

因此插件只对 `WitchAttack` 的 `+0x38` 写 `8`，绝不动 `WitchKillIncapVictim` 的 `+0x38`。

### 5. 倒地攻击动作会被反复销毁/重建

`WitchKillIncapVictim` 可能在短时间内多次创建、销毁。  
因此交接别名：

- **不能一次性消耗**；
- 必须在本图内可复用；
- 旧玩家句柄必须优先映射到承接 Bot；
- 已经指向有效生还者 Bot 的句柄，不能被反向别名覆盖成玩家。

### 6. 所有 Windows 签名都应在目标版本 `server.dll` 中验证唯一性

生成或修改签名后，至少确认：

```text
该签名在 server.dll 中只匹配 1 处
```

否则服务器更新或不同构建下可能匹配到错误函数，表现为“detour 成功但功能不生效”。

---

## 最终交接策略

- **站立追击**：`WitchAttack::GetVictim` 强制走 `+0x34` 实体句柄；
- **玩家离开生还者**：Linux 由 `ReplaceWithBot` / `ChangeTeam` 双入口处理，Windows 由内联的 `ChangeTeam` 处理；`ReplaceWithBot` 优先使用返回值确认承接 Bot（失败则不猜测），`ChangeTeam` 用客户端快照差集兜底；
- **玩家接管 Bot**：`TakeOverBot` 返回成功且玩家已在生还者阵营后，把被接管 Bot 及绑定候选改指到玩家；失败则跳过；
- **倒地攻击开始**：`WitchKillIncapVictim` 创建时优先直接同步同 actor 的 `WitchAttack` 当前 `+0x34` 句柄；没有可用 `WitchAttack` 或目标句柄已失效时才退回交接别名；
- **目标有效性由插件决定**：句柄校验索引、序列号与阵营；旧玩家句柄优先走别名；已经指向有效生还者 Bot 的句柄不被旧别名反向覆盖。
- **头部朝向（纯视觉）**：交接改指对象与 Kill 动作创建时，同步 `Infected::m_clientLookatTarget` 到当前目标；不改动游戏逻辑。

---

## 调试日志解读：哪些看似异常、实际正常

将 `l4d2_witch_pursuit_manager_debug` 设为 `1` 后，插件会输出 `[WitchTarget]` 前缀日志。以下现象在 Windows 2243 与 Linux 的实机测试中反复出现，均属于设计内行为，不代表目标错误。

日志中的 `handle` 是引擎 `CBaseHandle`：低 12 位为实体索引（`handle & 0xFFF`），高 20 位为序列号。例如：

- `0xF26002` → 实体索引 `2`（承接 Bot2）；
- `0x16C001` → 实体索引 `1`（玩家实体）；
- `0x12A3004` → 实体索引 `4`（Bot4）；
- `0x71B4003` → 实体索引 `3`（Bot3）；
- `0x518B001` → 实体索引 `1`（玩家实体）。

### 1. Linux 上 `改指` 后紧跟一条 `改指未命中`

```text
ReplaceWithBot：player=1 → 承接Bot=2（快照 3）
改指：1 → 2（1 个对象）
改指未命中：1 → 2（无对象持有旧实体）
ChangeTeam：player=1 team 2→1，承接Bot=2
```

原因：Linux 上 `ReplaceWithBot` 没有被内联，`ChangeTeam` 外层又执行一次交接处理：

- 第一次由 `ReplaceWithBot` Post 改指成功；
- 第二次由 `ChangeTeam` Post 再试一次，此时对象已经指向 Bot2，没有对象再持有旧实体 1，所以打印 `改指未命中`。

这是 **Linux 双入口的正常现象**。Windows 上 `ReplaceWithBot` 被内联进 `ChangeTeam`，通常只出现一条 `改指` 或 `改指未命中`：

```text
改指：1 → 4（1 个对象）
ChangeTeam：player=1 team 2→1，承接Bot=4
```

### 2. 新 Bot / 旁观者 / 内部清理调用：`oldTeam=0`、`oldTeam=1`、`承接Bot=0`、`ret=-1`

```text
ReplaceWithBot：player=2 oldTeam=0，非生还者交接，跳过
ReplaceWithBot：player=1 oldTeam=1，非生还者交接，跳过
ReplaceWithBot：player=2 未创建承接 Bot（ret=-1）
ChangeTeam：player=2 team 2→1，承接Bot=0
```

- `player=` 会打印任意客户端实体，**包括 Bot**，不只是真人玩家；
- `oldTeam=0`：新生成的 Bot 在 `ChangeTeam(0→2)` 内部再次触发 `ReplaceWithBot`，这不是生还者交接，跳过；
- `oldTeam=1`：玩家从旁观者（team 1）恢复到生还者时，引擎内部触发 `ReplaceWithBot`，跳过；
- `ret=-1`：Bot 被接管或移出队伍时，引擎的 `ReplaceWithBot` 返回 `NULL`（Bot 默认不可被替换），插件不猜测新 Bot；
- `ChangeTeam ... team 2→1，承接Bot=0`：`TakeOverBot` 内部把被接管的 Bot 切到旁观者，这是一次没有承接 Bot 的离队，真正的改指由 `TakeOverBot` Post 完成。

这些日志说明“非生还者交接 / 未创建 Bot”的保护分支正在正常工作。

### 3. `TakeOverBot 未成功：... 跳过改指`

```text
TakeOverBot：player=4 → 候选Bot=[]
TakeOverBot 未成功：player=4，跳过改指
```

引擎会在过渡阶段或试探性流程中调用 `TakeOverBot`；若玩家当时没有绑定候选 Bot，或 `AllowBotTakeover()` 不允许接管，引擎返回 `false`。

此时插件**不把女巫目标改到未成功接管的玩家**。后续真正的交接通常由 `ChangeTeam` 的 `改指 1 → 4` 完成；如果确实没有接管发生，女巫目标保持不变。候选非空但返回 `false` 的过渡期场景也走同一跳过逻辑。

### 4. `改指未命中`：当时没有对象持有旧实体

```text
改指未命中：1 → 4（无对象持有旧实体）
改指未命中：4 → 2（无对象持有旧实体）
```

`RetargetObjects` 只修改当前确实持有 `oldEnt` 的 `WitchAttack` / `WitchKillIncapVictim` 对象。出现未命中通常是因为：

- 女巫目标已经先一步改到别的实体（例如先 `2 → 3`，此时再处理 `1 → 4` 自然无对象可改）；
- 某个候选 Bot 从来不是当前目标（例如玩家2接管 Bot4 时，女巫目标已经是玩家1）；
- Linux 上 `ReplaceWithBot` 与 `ChangeTeam` 双入口的第二次尝试。

只有 `改指：X → Y（N 个对象）` 才代表目标真的发生变化；`改指未命中` 是诊断信息，不是错误。

### 5. `改指` 出现在 `ChangeTeam` / `接管成功` 之前

```text
改指：4 → 1（1 个对象）
TakeOverBot：player=1 接管成功，改指候选 1 台
```

代码顺序就是先在 `Post` 中执行 `RetargetObjects`，再打印处理结果摘要，因此顺序正常；`TakeOverBot` 内部的 Bot `ChangeTeam` 日志又会早于外层的 `改指` / `接管成功`。

### 6. `Incap目标同步` 的句柄应当与最近一次有效改指一致

```text
对象登记：WitchKillIncapVictim actor=121 addr=...
Incap目标同步：actor=121 handle=0x71B4003
```

- 玩家倒地后离开、原位置由 Bot 承接：同步目标应为 **承接 Bot**，例如 `0xF26002` / `0xF27002` → Bot2，`0x12A3004` → Bot4；
- 玩家离开后自己接管到另一台 Bot：女巫仍应追原位置的承接 Bot（例如 Windows `0x71B4003` → Bot3），而不是追到玩家在新 Bot 上的实体；
- 玩家接管恰好是“即将被女巫攻击的 Bot”：目标改为该玩家，例如 `0x16C001` / `0x518B001` → 实体 1。

如果 `Incap目标同步` 与前面最后一次 `改指` 的目标不一致，才需要进一步排查；日志中出现的这些句柄都与前面改指一致。

### 7. 头部朝向同步日志（v1.1.1）

```text
TakeOverBot：player=4 → 候选Bot=[]
TakeOverBot 未成功：player=4，跳过改指
头部朝向同步：actor=283 → 4
改指：2 → 4（1 个对象）
ChangeTeam：player=2 team 2→1，承接Bot=4
...
TakeOverBot：player=1 → 候选Bot=[ 4]
ChangeTeam：player=4 team 2→1，承接Bot=0
头部朝向同步：actor=283 → 1
改指：4 → 1（1 个对象）
TakeOverBot：player=1 接管成功，改指候选 1 台
```

- `actor=283` 是 Witch 实体，箭头右侧为新的客户端目标；
- `头部朝向同步` 出现在 `改指` 摘要之前，因为 `RetargetObjects` 在循环内先同步 lookat target、最后才打印改指数量；
- `TakeOverBot 未成功` 的跳过、`改指未命中`（例如后续 `3 → 2`）都不会出现 `头部朝向同步`，因为没有对象真正改指；
- Kill 动作激活时 `Incap目标同步` 之后没有 `头部朝向同步` 也正常：此时 lookat target 已经等于该目标，去重后不重复写入；最终 `Incap目标同步 handle=0x518B001` 的实体索引 `1` 与前面的 `头部朝向同步 ... → 1` / `改指 4 → 1` 一致；
- 若某次成功改指后没有出现 `头部朝向同步`，或 debug 日志出现 `找不到 Witch 的 m_clientLookatTarget 网络属性`，请反馈；
- 本功能只影响视觉朝向，不改变目标/伤害；`对象注销` 紧随 `Incap目标同步` 出现可能是 Kill 动作立即结束/中断（例如新目标超过 60 单位导致原版 `Done`），属于原版行为。

### 8. `对象注销` 的出现时机

`对象注销：WitchAttack ...` / `对象注销：WitchKillIncapVictim ...` 只在动作对象真正销毁时出现，例如：

- Witch 死亡或消失；
- 倒地攻击动作被中断（例如把倒地生还者传送到远处后，Witch 回到普通追击）。

不是每个测试片段都会出现 `对象注销`，属于正常现象。如果完整 debug 日志中完全没有该日志，才需要检查 actions 扩展的 `OnActionDestroyed` 是否漏发。

### 9. 别名回退日志不出现也正常

常规场景下 `WitchAttack` 一直存在且目标有效，`Incap目标同步` 会直接成功，不会出现：

```text
WitchAttack 目标句柄已失效（0x...），改用交接别名
别名改指：...
```

这两条是 `WitchAttack` 不存在或目标句柄失效时的回退路径，不属于错误。反过来，只有在这两条也失败、且 `Incap目标同步` 仍指向旧实体时，才需要排查别名表。

### 10. `未检测到 actions 扩展`

这条 `LogError` 现在只在 `actions` 扩展确实未加载/加载失败时出现（同时会带上 `actions.ext 状态=...` 和错误文本），按“依赖插件”安装 `actions.ext.2.l4d2.so` 与 `actions.games.txt` 后重载即可。

> 早期 v1.1.0 构建（17,456 字节 smx）曾因直接用 `GetFeatureStatus(..., "ActionsManager.Create") != Available` 判断而误报；当前版本已改用 `LibraryExists("actionslib")` 优先判断。如仍在使用旧 smx 请更新。

### 11. 已验证场景（v1.1.1）

在 Windows 2243 与 Linux 测试服上已验证以下场景，最终 Witch 目标均正确：

- 玩家 → Bot（玩家离开/闲置，Bot 承接）；
- Bot → 玩家（玩家接管 Bot）；
- 玩家倒地、Witch 即将发动倒地攻击时，玩家接管进旁观者；
- 上述窗口内玩家继续接管到其他生还者；
- 两名玩家同时互相接管，其中一名接管“即将被女巫攻击的 Bot”；
- 玩家掉线/被踢出，另一名玩家接管即将被攻击的 Bot；
- Witch 死亡/消失/倒地攻击中断时的对象注销。
- 双玩家互接 / 玩家接管被攻击 Bot 时，日志出现与改指目标一致的 `头部朝向同步`，头部转向新承接者。

---

## 特别感谢

**感谢 XiaoLinRM 提供 Windows 2243 的关键签名与逆向定位支持：**

- `CTerrorPlayer::ChangeTeam` 的 Windows 签名；
- Windows 内联 `ReplaceWithBot` 的定位；
- `WitchAttack` / `WitchKillIncapVictim` 在 Windows 上的结构差异确认。

没有这些 Windows 侧定位，这个插件无法从 Linux 可用状态补到 Windows 可用状态。

---

## Windows 测试环境搭建

1. **安装 Windows 服务端**：SteamCMD 下载 L4D2 Dedicated Server（AppID `222860`），`app_update 222860 validate`。
2. **安装 MetaMod:Source**：Windows 版 `mmsource-1.11.x`，解压到 `left4dead2/addons/metamod`，并配置 `left4dead2/addons/metamod.vdf`。
3. **安装 SourceMod**：Windows 版 SourceMod（建议 **1.11 / 1.12**），解压到 `left4dead2/addons/sourcemod`；启动后控制台 `meta list`、`sm version` 确认。
4. **确认扩展**：`sm exts list` 中应有 `dhooks` 与 `actions`（`actions` 为本插件硬依赖；SM 1.11+ 通常自带 DHooks，若没有请单独安装）。
5. **放置本插件**：将本插件目录中的 `left4dead2` 合并到服务器根目录（覆盖同名目录）。
6. **放置依赖**：按上文“依赖插件”安装（`actions` 必须；`left4dhooks` 仅安全区功能需要）；`sm plugins list` / `sm exts list` 确认依赖为 `running`。
7. **加载/重载**：控制台 `sm plugins load <插件名>`（或换图），再 `sm plugins list` 检查状态。
8. **看日志**：gamedata 加载失败会 `SetFailState`，错误在 `left4dead2/addons/sourcemod/logs/errors_*.log`。

> **Windows 签名只匹配 2243 版 `server.dll`。**服务器更新导致签名失效时需要重新生成。

## 测试要点

- 多角色时 Witch 目标应正确；测试 `switch_survivor` / `switch_infected` / `safezone`；
- 玩家 → Bot（闲置/旁观/离开）与 Bot → 玩家（接管）；
- 倒地攻击窗口内：目标切旁观、接管其他生还者、双玩家互接、目标掉线/被踢后另一玩家接管被攻击的 Bot；
- 换图、重载插件、断线重连；
- 开启 `l4d2_witch_pursuit_manager_debug 1` 时，对照上文“调试日志解读”确认 `Incap目标同步` 与最近一次有效 `改指` 一致；
- 观察 `头部朝向同步` 的目标应与对应 `改指` 的目标一致；若未出现，检查 debug 日志是否提示 `找不到 Witch 的 m_clientLookatTarget 网络属性`；
- 对象注销可在 Witch 死亡/消失/倒地攻击中断（例如将倒地生还者传送至远处后 Witch 恢复普通追击）时观察。

## 备注

- `actions` 扩展是硬依赖；缺少时插件会记录依赖错误，`WitchAttack` / `WitchKillIncapVictim` 回调无法接管。
- `left4dhooks` 只影响 `safezone` 的脚本值转发；缺少时目标修复与交接逻辑不受影响，仅安全区功能不生效。
- Windows 签名只匹配 2243 `server.dll`；Linux 使用符号名。

## 女巫目标接管说明

原版 Witch 追击生还者时，每帧都会根据角色索引定位玩家槽位去查找实体目标。这导致如果场上存在多名索引相同的生还者，Witch 只会追击函数里走到的第一个生还者（也就是常说的“克隆人惊扰 Witch 可以嫁祸给其他人”）。V 社这么做是因为原版 4 人不需要考虑多角色重复的情况：让 Witch 按索引定位，不管玩家更换阵营还是退出游戏，Witch 都不会追丢目标，这是原版环境下最简单的处理，但也给多人服务器带来了不小的困扰。

游戏也准备了不依靠索引的追杀方式，例如特感追杀特殊感染者时（可以说这才是最原始的追杀逻辑）。早已开源的 Witch 目标修复也使用了这个函数，但玩家更换阵营或离开服务器等行为会导致实体句柄失效，Witch 就会追丢目标。

本插件完全接管了 Witch 的目标，并使用 actions 扩展在玩家和 Bot 互相承接时精确 hook 索敌函数，在 Witch 下一次更新目标前注入。这样 Witch 可以完全摆脱角色索引，玩家更换阵营和离开服务器时也可以精确定位到承接的生还者。

Witch 的目标处于安全区域时，原版会丢失目标；本插件也会在此刻清掉 Witch 的目标，否则 Witch 会一直保持索敌状态。因此本插件顺带加入了“Witch 是否可以追进安全区域”的功能（通过 cvar 动态修改），方法是修改游戏自带的导演 `AllowWitchesInCheckpoints` 参数。如果你装了其他“Witch 是否可以追进安全区域”的插件，请将其卸载，以免产生冲突。

“是否可以将目标转移至生还者或特殊感染者”是在逆向时顺便发现的，也顺带加入了这个功能。

## 视频演示

[Bilibili 视频演示](https://www.bilibili.com/video/BV14QC2zTEsy/)
