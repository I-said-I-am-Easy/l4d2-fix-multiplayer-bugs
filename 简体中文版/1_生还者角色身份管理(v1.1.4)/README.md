# [L4D2] 生还者角色身份管理

> 在出生期注入生还者身份与模型，保持角色、模型与动画；处理玩家闲置/接管、jointeam 3、救援柜、电击器、指令复活、团灭重启、换图过渡，并支持 8 个角色的自定义模型。

- 插件：`l4d2_survivor_identity_manager.smx`
- 源码：`l4d2_survivor_identity_manager.sp`
- 版本：`1.1.4`（2026-12-30）
- 作者：DeepSeek | Easy
- 许可：GPL-3.0-or-later（见仓库根 `LICENSE`）

> **依赖（1_ 组）**：运行时必须安装 `l4d2_survivor_set_manager`，它提供当前地图实际生效的 `L4D2_SurvivorSet_GetEffective()` native；编译还需要同组的 `l4d2_survivor_set.inc`。
>
> `l4d2_survivor_identity_setleast` 与本插件保持独立：本插件不读取它的 cvar、不调用它的 native，`sm_setleast` 仍由 setleast 独立执行。由于 1_ 组其它插件之间存在依赖，仍建议按组安装。
>
> 另需 SourceMod 1.11+（推荐 1.12）与 DHooks（1.11+ 通常自带）；编译需要 `left4dhooks.inc`，运行时 `L4D_GetServerOS` 仅为平台回退，未安装 left4dhooks 时会自动使用 gamedata 的 `Offsets.OS`。

---

## 本轮更新与修复（v1.1.4）

### 1. jointeam 3 被拒绝时，旧身份泄漏到后续 Bot 接管

- **现象**：一些服务器提供“死亡时一键接管 Bot”的指令。玩家在控制台输入 `jointeam 3; say /一键接管的cmd`（`cmd` 为该服务器的一键接管指令）时，jointeam3 会被引擎拒绝并触发角色创建，但随后同一帧执行的一键接管操作会把原本死亡生还者的角色/模型直接带到被接管的 Bot 身上，而不是使用被接管 Bot 的身份。日志中会出现 `TakeOverBot ... -> 4(Bill)`，但随后又被 `沿用 jointeam3 身份 ... -> 6(Francis)` 覆盖。
- **原因**：战役模式下 jointeam3 拒绝时，引擎会把最终队伍回退为生还者并同步调用 `SetCharacter`，插件因此记录 `g_iSavedChar`；旧代码只安排下一帧清理，且 `SetCharacter_Pre` 在接管上下文之前优先检查该记录。`jointeam 3` 与被 `say` 触发的一键接管指令在同一帧内执行时，旧记录就会覆盖接管 Bot 的交接上下文。
- **修复**：
  - 为 `HandleCommand_JoinTeam` 增加 Post 回调，记录本次请求队伍；当请求 team3 且返回后玩家仍在生还者队（被拒绝/回切）时明确识别，并立即清除 jointeam3 记录及该玩家名下的 pending model；
  - 新的 jointeam2/接管开始和 `TakeOverBot_Pre` 会先丢弃残留的 jointeam3 记录；
  - `SetCharacter_Pre` 中，作用于当前实体的接管交接上下文优先于残留的 jointeam3 记录；
  - 被拒绝的 jointeam3 自身触发的角色创建仍会沿用原身份，只阻止后续操作复用该记录。

### 2. Windows direct-join 残留标志清理

- **风险**：直接 `HandleCommand_JoinTeam(2)` 请求在进入 `ChangeTeam` 前被拒绝/回退（例如显式角色 + 生还者满员）时，Pre 置位的 `g_bDirectJoinPending` 不会有 `CCSChangeTeam`/`Frame_Apply` 清理；Windows 原先没有下一帧清理，残留标志可能让非生还者状态下的 `SetCharacter_Pre` 绕过队伍守卫。
- **修复**：
  - 真人直接加入生还者时，Linux 与 Windows 都会安排下一帧 `Frame_ClearDirectJoinPending`；Windows 成功路径原本就在下一帧由 `Frame_ApplyIdentityAssignment` 清理，正常加入时序不变，这里补齐失败/回退路径；
  - `HandleCommand_JoinTeam` Post 在 team2 请求结束、玩家最终不在生还者队时立即清除 `g_bDirectJoinPending`/`g_bSkipCTChangeTeamCtx` 并输出调试日志；
  - 下一帧兜底仅在队伍仍非 2 时记录失败/回退清理日志；
  - 属于边界/旧版/第三方直接调用路径的防御性补强，正常加入和接管行为不变。

### 3. 兼容性

- cvar、配置、gamedata、native、命令均未改动。
- 本次版本包含以上两项修复，并保留 v1.1.2 / v1.1.1 的修复（空/感染者回退模型、direct-join 清理、Windows 团灭重启身份、电击器/救援柜崩溃、自定义生还者模型等）。

---

## 上一版本更新与修复（v1.1.2 — 2026-12-29）

### 1. 空模型 / 感染者回退模型修复

- **现象：** 在某些出生、接管或过渡路径中，即使存档数据已被过滤，生还者实体仍可能保留引擎回退的 `models/infected/hunter.mdl` 或空模型。
- **修复：**
  - `TakeOverBot_Post` 后新增 `RepairInfectedModelOnSurvivor()`：若生还者存活且在队伍 2、模型为空或包含 `models/infected/`，按当前角色解析模型、预缓存并设置。
  - `SetCharacter_Post` 增加空模型/感染者模型判断（`hasInvalidModel`），改用已学习/已配置/默认模型修复，不再直接跳过无效模型路径。
  - 空模型（`\0`）与感染者模型均视为无效；合法标准模型和合法自定义模型不受影响。

### 2. Linux direct-join 标志清理

- Linux 下 `HandleCommand_JoinTeam_Pre` 为直接加入生还者设置 `g_bDirectJoinPending[pThis] = true` 后，新增下一帧兜底清理：若 `jointeam 2` 被拒绝且未进入 `ChangeTeam`，会清除该标志，避免残留标志让后续 `SetCharacter` 绕过队伍判断。
- 正常加入仍由引擎同帧完成（`HandleCommand_JoinTeam` → `ChangeTeam` → `SetCharacter`）；Windows 行为不变。

### 3. 兼容性

- cvar、配置、gamedata、native、命令均未改动。
- v1.1.1 的修复（Windows 团灭重启身份、电击器/救援柜崩溃、自定义生还者模型等）继续保留。

---

## 更早版本更新与修复（v1.1.1 — 2026-12-23）

### 1. Windows 团灭重启后身份被改回二代角色

- **现象**：Windows 团灭重启时，Bill/Zoey/Francis/Louis 在 `RoundRespawn` 后变成 Rochelle/Coach/Ellis。
- **原因**：上一轮出生残留的 `g_iNewChar` 没有在回合重启时清理；`RoundRespawn` 虽然保存并保持住了当前身份，但紧随其后的 `SetCharacter Post` 新生还者兜底又用旧 `g_iNewChar` 覆盖回去。
- **修复**：
  - 新增 `round_start_pre_entity` 清理上一轮的 `g_iNewChar`、待注入模型、作用域栈、jointeam 3 记录与名字同步标记；
  - `RoundRespawn Pre` 清除当前实体的旧绑定并保存当前身份/模型；`RoundRespawn Post` 清理 pending；
  - `SetCharacter Post` 的新生还者兜底增加完整守卫：RoundRespawn、救援柜、除颤器、ptr 恢复、过渡、交接作用域、jointeam 3 记录、保存恢复期间一律不改写；
  - 救援柜、除颤器、`Frame_ApplyIdentityAssignment` 等入口同步清理/增加守卫。

### 2. Windows 电击器复活崩溃（并修复救援柜同源崩溃）

- **现象**：Windows 下用电击器复活时服务器崩溃，崩溃转储末尾为：
  `[DHOOKS] FATAL: Failed to find return address of original function. Check the arguments and return type of your detour setup.`
  随后 `EIP=0x00000000`。
- **原因**：`v1.1.0` 在整理 DHook 时误删了 `CTerrorPlayer::OnRevivedByDefibrillator`（2 个参数）与 `CSurvivorRescue::InputRescue`（1 个参数）的 `DHookAddParam`。DHooks 即使只挂 Pre 钩子也会安装 post 返回桥，Windows `thiscall` 依靠参数总大小（`GetPopSize`）计算被调函数 `ret 8`/`ret 4` 的清栈；漏登记后 ESP 错位，`GetReturnAddress` 找不到原返回地址并返回 NULL，最终跳到 NULL 崩溃。Linux 由调用者清栈（`GetPopSize=0`），所以只在 Windows 暴露。
- **修复**：
  - 恢复上述 2 个与 1 个参数登记，并补齐回调的 `hParams` 参数；
  - 对照 L4D2 源码逐个核对全部 14 个 DHook 的参数数量与回调签名；
  - 用已安装的 Windows 2.2.4.3 `server.dll` 反汇编确认：除颤器函数结尾为 `ret 8`，救援柜函数结尾为 `ret 4`；
  - 在 `SetupDetours()` 顶部写明约束：`DHookAddParam` 用于计算清栈大小，**不是无用代码，禁止删除**。

### 3. Bot 名字同步合并

- **原因**：一次出生里引擎会多次调用 `SetCharacter`，并可能把 Bot 名字暂时设回旧角色，导致反复改名或出现错误名字。
- **修复**：`SetCharacter Post` 与 `player_spawn` 只排一次"下一帧名字校验"（`RequestBotNameSync` → `Frame_SyncBotName`）；下一帧读取最终 `m_survivorCharacter`，实际名字不一致时才改一次，并屏蔽改名提示。

### 4. 更早注入角色

- 新增 `TryEarlyInjectJoinTeam()`：在 `CTerrorPlayer::HandleCommand_JoinTeam` Pre 阶段直接改写 `character` 参数，让引擎的 `ChooseSurvivorCharacter → SetModel → SetCharacter` 第一次就选到目标角色。
- 覆盖：新 Bot、ReplaceWithBot、TakeOverBot、ptr 恢复接管；Windows 新图 Bot 实测已生效（`早期决定最少重复角色` → `早期注入（HandleCommand_JoinTeam）`）。
- 真人直接加入仍由 `SetCharacter Pre` 处理，避免改变满员回退行为。
- 引擎 team 2 的 `ChooseSurvivorCharacter` 候选池只枚举 0-3；需要 4-7 的 L4D1 角色仍由 `SetCharacter Pre` 强制注入（例如 Windows 日志中的 `2(Coach) -> 4(Bill)`）。L4D1 home 模式下保留 `g_iNewChar` 交给 `SetCharacter Pre`。

### 5. 统一 `survivor_set` 判定源

- `GetSurvivorSetNow()` 统一调用 `l4d2_survivor_set_manager` 的 `L4D2_SurvivorSet_GetEffective()`；
- `ReadMissionSurvivorSet()` 只缓存地图 mission 原始值，用于 `l4d1_home` 规则和日志，不再在插件内重复拼一套索引池。

### 6. 自定义生还者模型

- 新增 8 个 cvar：`l4d2_survivor_identity_manager_model_0..7`（0=Nick … 7=Louis）；
- 留空 = 自动/默认；支持自动学习并保留场上实际模型，识别 L4D1 `_light` 轻量模型；
- 优先级：显式配置 > 交接 pending > 当前已属于目标角色的模型 > 已学习模型 > 本图默认模型；
- 存档恢复、非首图团灭重启、除颤器复活、救援柜、交接均保留模型；
- 校验 `models/...mdl`、非感染者、与其它角色标准/轻量/已配置模型冲突；`EnsureModelPrecached` 失败回退默认，绝不裸设未缓存模型。

### 7. 其他健壮性修复

- `Frame_ApplyIdentityAssignment` 增加过渡、交接、jointeam 3、RoundRespawn、救援、除颤守卫；早期已决定 `g_iNewChar` 时只补模型/名字并清 `g_bNeedModel`；改传客户端索引避免 `userid=0` 丢帧；设置模型前统一 `EnsureModelPrecached`。
- Windows 的 `ChangeTeam` / `ReplaceWithBot` 嵌套上下文复制；jointeam 3 离队替换 Bot 的模型交接；非内联 `ReplaceWithBot` 不再压入 `CTX_NONE` 吞掉交接。
- 存档恢复补回自定义模型（`g_sRestoreModel` / `g_iRestoreDisplay` / `ApplyRestoredModel`）。
- 除颤器 Pre 捕获当前模型并 `SeedPendingModel`，下一帧兜底清除 `g_bReviveSkip`。
- `LeastCharFor` 用 `counted[]` 防止同一人计两次；`LearnKnownModel` 不因临时默认模型清空已学习的自定义映射。
- `OnMapStart` / `round_start_pre_entity` 重置作用域栈；`RoundRespawn Post` 边界；`SetEntProp` 统一默认大小；`InputRescue` / `ChangeTeam Post` / `TakeOverBot Post` 补 `Enabled()` 检查。

### 8. 死代码与孤儿注释清理

- 删除已废弃的普通起身钩子 `CTerrorPlayer::OnRevived`（钩子句柄、Setup、OnPluginEnd、回调、gamedata 签名一并删除）；普通倒地起身不再设置任何跳过标记。
- 修正错位/过期注释：pending 记录"1 帧有效期"的旧描述、`OnMapStart` 中"内联路径待补"、`ClearContextPendingModel` 误挂的 `SeedPendingModel` 文档、`EnsureModelPrecached` 与 `RefreshConfiguredModels` 错位文档、`GetSurvivorSetNow` 旧观测缓存描述、`ChangeTeamPost` 旧日志名等。
- 静态检查：86 个函数无未引用私有函数；全局变量、宏、枚举、局部变量均有使用；无被注释掉的残留代码；`spcomp64.exe -E` 编译 0 警告。

---

## 1. 插件定位

出生前注入身份，避免"实体存活后再用 SetProp/SetEntityModel 改身份"导致动画状态机与模型脱钩（表现为角色所有动画消失）。保持场景包括：

- 玩家闲置（离开生还者阵营）→ 新 Bot 继承玩家身份与模型；
- 玩家接管 Bot → 玩家继承被接管 Bot 的身份与模型；
- `jointeam 3` 后回生还者、观战 Bot 死亡后直接接管；
- 小房间救援柜、电击器复活、rygive / 指令复活；
- 团灭重启、读档恢复（ptr）、章节过渡；
- Windows 下 `All_round_team_manager` 补建的 fake client 与玩家直接加入；
- 真正的新生还者按"重复次数最少"分配角色；
- Bot 名字与最终角色同步；
- 8 个角色的自定义模型/轻量模型保留。

## 2. 文件与安装

将本目录中的 `left4dead2` 合并到服务器根目录，得到：

```text
left4dead2/addons/sourcemod/plugins/l4d2_survivor_identity_manager.smx
left4dead2/addons/sourcemod/gamedata/l4d2_survivor_identity_manager.txt
left4dead2/addons/sourcemod/translations/l4d2_survivor_identity_manager.phrases.txt
left4dead2/cfg/sourcemod/l4d2_survivor_identity_manager.cfg
```

源码与编译所需文件：

```text
left4dead2/addons/sourcemod/scripting/l4d2_survivor_identity_manager.sp
left4dead2/addons/sourcemod/scripting/include/l4d2_survivor_set.inc
```

> **cfg 路径**：开源包使用 SourceMod 默认路径 `left4dead2/cfg/sourcemod/`（`AutoExecConfig(true, "l4d2_survivor_identity_manager")`）。如果你的服务器使用自定义 cfg 目录，请自行调整源码中的 `AutoExecConfig` 或迁移 cfg 文件。

编译：

```text
spcomp64.exe -E -i include -o l4d2_survivor_identity_manager.smx l4d2_survivor_identity_manager.sp
```

需要同组 `l4d2_survivor_set_manager` 提供的 `l4d2_survivor_set.inc` 以及 `left4dhooks`、`dhooks`、`sourcemod`、`sdktools` include。

## 3. 控制台变量

| cvar | 默认值 | 说明 |
|---|---|---|
| `l4d2_survivor_identity_manager_enabled` | `1` | 插件总开关（从 0 改回 1 时重置运行状态） |
| `l4d2_survivor_identity_manager_debug` | `0` | 调试日志（0：关闭；1：开启） |
| `l4d2_survivor_identity_manager_setleast` | `1` | 新生还者优先分配重复次数最少的角色；需要 `l4d2_survivor_set_manager` |
| `l4d2_survivor_identity_manager_setleast_l4d1_home` | `1` | 一代地图角色池改为二代时仍让 L4D1 角色优先出场；需要前一项为 1，慎用（见下方说明） |
| `l4d2_survivor_identity_manager_model_0` | `""` | 0=Nick 自定义模型，留空=自动/默认，`models/...mdl`，换图后生效 |
| `l4d2_survivor_identity_manager_model_1` | `""` | 1=Rochelle |
| `l4d2_survivor_identity_manager_model_2` | `""` | 2=Coach |
| `l4d2_survivor_identity_manager_model_3` | `""` | 3=Ellis |
| `l4d2_survivor_identity_manager_model_4` | `""` | 4=Bill |
| `l4d2_survivor_identity_manager_model_5` | `""` | 5=Zoey |
| `l4d2_survivor_identity_manager_model_6` | `""` | 6=Francis |
| `l4d2_survivor_identity_manager_model_7` | `""` | 7=Louis |

`sm_survivor_identity_status`（`ADMFLAG_ROOT`）：在控制台/聊天输出当前启用状态、调试状态、上下文深度、累计注入次数与关键 detour 状态。

## 4. 身份写入点与关键路径

| 场景 | 精确入口 |
|---|---|
| 统一身份写入 / 补模型 / 改名 | `CTerrorPlayer::SetCharacter` Pre / Post |
| 玩家闲置 → 新 Bot | `CTerrorPlayer::ReplaceWithBot`（Linux）；Windows 的 `CTerrorPlayer::ChangeTeam` 内联路径 |
| 玩家接管 Bot / 观战死亡接管 | `CTerrorPlayer::TakeOverBot`；`SurvivorBot::Event_Killed` 直接 `HandleCommand_JoinTeam` 的死亡接管识别 |
| 提前注入 | `CTerrorPlayer::HandleCommand_JoinTeam` Pre |
| 队伍变更兜底（Windows fake client 等） | `CCSPlayer::ChangeTeam` Pre → 下一帧 `Frame_ApplyIdentityAssignment` |
| 换图过渡 | `InfoChangelevel::ChangeLevelNow` Post 预标记；`CreateInfoTransitioningPlayers` / `RestoreTransitionedSurvivorBots` / `FillRemainingSurvivorTeamSlotsWithBots` |
| 上一关存档恢复（ptr） | `PlayerSaveData::Restore` Pre / Post |
| 小房间救援柜 | `CSurvivorRescue::InputRescue` Pre / Post |
| 指令复活 / 回合重生 | `CTerrorPlayer::RoundRespawn` Pre / Post |
| 电击器复活 | `CTerrorPlayer::OnRevivedByDefibrillator` Pre |
| 普通倒地起身 | 不再挂钩 `CTerrorPlayer::OnRevived`（不会重新出生，无需跳过） |

## 5. 跳过/专用场景说明

- **换图过渡**：`ChangeLevelNow` 预标记在新图 `OnMapStart` 生效；过渡期间普通生还者出生跳过身份修改，由引擎恢复过渡生还者；ptr 恢复期间接管占位 Bot 时接管身份优先。
- **ptr 恢复**：`PlayerSaveData::Restore` 期间标记 `g_bSaveDataRestore`，取消旧的新生儿/交接记录；普通恢复跳过 Pre/Post；若期间接管占位 Bot，则记录并优先使用接管身份；恢复后按存档/自定义模型补模型。
- **小房间救援柜**：`InputRescue Pre` 保存目标角色与模型，`SetCharacter Pre` 保持该身份；Post/下一帧清理 pending。
- **RoundRespawn / 指令复活**：Pre 保存当前角色与模型，`SetCharacter Pre` 保持；Post 清理 pending。
- **电击器**：`OnRevivedByDefibrillator Pre` 清除旧的新生儿绑定、记录当前角色/模型并种入 pending，设置 `g_bReviveSkip` 跳过本次出生身份改写；`player_spawn`/下一帧清除跳过标记。重复电击时上一次 pending 若未立即清理，会由 `CleanupExpiredPendingModels` 按 `PENDING_SAFE_TICKS=132` 帧安全窗口清理（日志 `清理过期待注入模型`，属正常兜底）。
- **普通倒地起身**：已删除 `OnRevived` 钩子；该状态切换不会让生还者重新出生，因此不设置 `g_bReviveSkip`。

## 6. 早注入与真正的新生还者

- `TryEarlyInjectJoinTeam()` 在 `HandleCommand_JoinTeam` Pre 中直接改 `character` 参数；仅对 fake client 或 `ignoreTeamLimit=true`（接管/恢复）生效，真人直接加入不提前改，避免改变满员回退。
- 早注入**不保证**对 4-7 角色生效：team 2 的引擎候选池只枚举 0-3，若目标角色不在候选池内（L4D1 角色、L4D1 home 等），仍由 `SetCharacter Pre` 强制写入。
- 真正的新生还者由 `DecideNewSurvivor → LeastCharFor` 决定：统计场上重复次数（含正在注入的预留），优先最少重复角色；tie 按当前索引池顺序。
- `OnRevived` 删除后，常规新生还者路径不再有任何"普通复活跳过"分支。

## 7. 自定义生还者模型

- 配置 cvar 优先；配置值必须为 `models/...mdl`、非 `models/infected/`、且不能与其它角色标准/轻量/已配置模型冲突；
- 模型在出生/交接/救援/团灭/ptr/除颤等场景尽量保留；留空时自动学习场上实际模型，标准/轻量模型不被当作自定义模型写入；
- 运行时覆盖优先级：显式配置 > 本次交接 pending > 当前模型已属于目标角色 > 已学习模型 > 本图默认模型；
- 预缓存失败时回退默认模型并记录错误，不会裸调用 `SetEntityModel`。

> **自定义模型预缓存提醒：** 自定义模型必须在服务器换图阶段完成预缓存。通过 `l4d2_survivor_identity_manager_model_0..7` 配置的模型，本插件会在 `OnMapStart` / `OnConfigsExecuted` 自动预缓存；由其他换模插件应用的模型，必须由该插件在换图时预缓存。**换图阶段的预缓存可以由任意插件完成（例如服务器的换模/角色选择器插件），不必非由本插件执行。** 本插件会在模型出现后学习/保留，并在自己应用模型前调用 `EnsureModelPrecached` 兜底，但运行时补预缓存不能替代换图阶段预缓存；若预缓存失败，插件会记录错误并回退默认模型。请确保服务器和客户端都拥有模型文件（服务器 VPK/Workshop/FastDL、客户端 Workshop/文件下载）。

## 8. 实机验证记录（Windows 2026-12-23）

- 电击器复活：无 `[DHOOKS] FATAL`、不崩溃；重复电击 Louis（ent=8）最终角色/模型正确；`清理过期待注入模型` 为正常过期清理。
- 小房间救援柜：`InputRescue Pre/Post` 正常，Zoey/Francis/Louis 身份与模型保持，不崩溃。
- 玩家→Bot、Bot→玩家、`jointeam 3`：Bill 身份/模型继承正确；一次出生中两次 `补模型` 为引擎多次 `SetCharacter` 的正常补救。
- 指令复活、团灭重启（无 ptr / 有 ptr）：Bill/Zoey/Francis/Louis 保持，无 `Post 兜底改写`；ptr 清除正常。
- 换图新图（c3m1，非过渡）：早注入实际生效（ent=2/3 原参数=3 → Rochelle/Coach），按 Nick/Rochelle/Coach/Ellis 分配。
- 过关过渡（c3m2）：ptr 恢复 Bill/Zoey/Francis/Louis，占位 Bot 被正确恢复；`过渡已完成，忽略迟到的 CreateInfoTransitioningPlayers` 为正常守卫。
- 换图/安全门阶段 `TakeOverBot: 未找到被接管的 Bot，不注入` 为无匹配观战 Bot 时的无害兜底。

## 9. 已知限制与注意事项

- 插件主要管理 team 2 生还者；源码中 `TEAM_L4D1_SURVIVOR`（team 4）的 L4D1 Bot 路径不在当前功能范围内。
- L4D1 角色在 team 2 的客户端 Tab 显示、手臂模型与部分三方地图脚本（按 0-3 索引分配技能）属于客户端/地图限制，服务端插件无法完全解决。
- `l4d2_survivor_identity_manager_setleast_l4d1_home` 需慎重：官方一代地图希望保持 L4D1 演出体验时可设为 1；其它情况不建议随意改 0。
- 自定义模型路径缓冲上限 128 字符；首次写入 cfg 后建议换图/重载地图再实测。
- 部分旧版/不匹配环境缺少 `CTerrorPlayer::ChangeTeam` 签名时会跳过 Windows 内联钩子，不影响其它路径。
- 本插件与 `l4d2_survivor_identity_setleast` 保持独立；`l4d2_survivor_set_manager` 内部对 setleast 的既有调用关系不属于本插件。

## 翻译

`left4dead2/addons/sourcemod/translations/l4d2_survivor_identity_manager.phrases.txt`，支持简体中文（chi）、繁体中文（zho）、英文（en）、日文（jp）。

## 视频演示

[Bilibili 视频演示](https://www.bilibili.com/video/BV1JWC2zxEmi/)
