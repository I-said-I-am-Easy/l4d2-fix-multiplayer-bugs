# [L4D2] Fix Mixed Characters

> 在 Forgetest 的 `l4d2_fix_character_mixed` 基础上，仅加入 `l4d2_survivor_slot_mirror` 的**多角色共看一台相机**处理（共创版）。

> 开源整合包内分别提供简体中文版与 English 的本地化源码、smx、gamedata、cfg 与 README；两者功能一致。

- 作者：**Forgetest | DeepSeek | Easy**
- 版本：**1.7.1**（沿用原版，不递增）
- 基础版本：`l4d2_fix_character_mixed` 1.7.1（Forgetest）
- 相机逻辑来源：`l4d2_survivor_slot_mirror` 1.2.18（DeepSeek | Easy）
- 依赖：DHooks、SDKTools；**不需要 Left4DHooks**
- 插件文件：`l4d2_fix_character_mixed.smx`
- gamedata：`l4d2_fix_character_mixed.txt`

> **与现有插件的关系**
> 本插件是原版 `l4d2_fix_character_mixed` 的共创版，**沿用原插件名、文件名和版本号（1.7.1）**，直接覆盖原版 `smx`/`gamedata` 即可。
> 它包含原版全部角色查找/显示名修正逻辑，并额外加入相机对位。
> **不要和 `l4d2_survivor_slot_mirror` 同时加载**，否则会对 `FindEntityByName`、`CSurvivorCamera`、`GetPlayerByCharacter` 等函数叠加多层 detour。

> **Windows 兼容修复**：移除 `CDirector::OnFinishIntro` 的原生 raw detour。Windows 下该函数 ABI 与 Left4DHooks gamedata 元数据不一致，会触发 `DHooks FATAL: Failed to find return address of original function` 并崩溃；现在改用 Left4DHooks forward（若安装）、`CSurvivorCamera::Disable` 和 30 秒看门狗完成清理。

---

## 一、保留的 `l4d2_fix_character_mixed` 功能

基础行为不变：

1. `CL4D1SurvivorSpawn::InputSpawnSurvivor` 期间，`GetPlayerByCharacter` 只看到 team 4 Bot；
2. L4D2 地图的 L4D1 选择器优先并只返回 team 4 Bot；
3. L4D2 地图的普通角色选择器按“原角色或跨世代对位角色”查找 team 2；
4. `ForceSurvivorPositions` 期间，`GetCharacterDisplayName` 对 team 2 做跨世代显示名映射，让 Intro/站位可以正常工作。

这三部分覆盖 8+ 生还者、L4D1 Bot 被同角色玩家挡住、跨世代 Intro 站位/名字等问题。
另外顺手修正了基础版两个边界问题：生成窗口的 `character` 越界判断（原 `&&` 恒假）以及显示名映射对负角色索引的越界访问。

---

## 二、新增的相机处理

只移植 `l4d2_survivor_slot_mirror` 中与**一台相机对多名玩家生效**相关的部分，不移植槽位镜像的传送/站位/选择器/AddOutput 逻辑。

### 1. 开场同站位共用相机

引擎的 `CSurvivorPosition::InputSetViewControl` 只对站位最后记录的 `m_hPlayer` 启用 `point_viewcontrol_survivor`。多个同角色/同站位生还者（例如 8+ 混搭、L4D1/L4D2 对位角色被 `l4d2_fix_character_mixed` 映射到同一个 L4D2 开场站位）只有最后一人能拿到开场相机，其他人视角固定、演出消失。

本插件在 `ForceSurvivorPositions` 后的镜头绑定窗口内：

- 以 `CTerrorPlayer::m_positionEntity`（`info_survivor_position`）作为“同一站位/同一相机”的分组依据；
- 同站位组内优先选择**人类玩家**作为相机主目标（无人类时选 Bot）；
- 把同组其他生还者也通过引擎真实的 `CSurvivorCamera::InputEnable` 送进同一台相机；
- 支持 L4D1 地图和 L4D2 地图两个方向；
- 处理玩家闲置/Bot 接管时的 `Disable → Enable` 交接，不误判为开场结束；
- 交接期间锁定控制权，避免出现瞬间脱离相机就能攻击的窗口；
- `L4D_OnFinishIntro` / `L4D_OnReleaseSurvivorPositions`（若服务器装了 Left4DHooks）/ 相机 `Disable` / 实体销毁 / 插件卸载时恢复所有观看者的视角、控制权和第一人称视图模型；
- 30 秒看门狗兜底：如果开场状态残留且已无观看者/无相机，自动清理并解锁；
- 主人断开/被踢时把同站位客人提升为新主人，无客人时安全结束。

### 2. 非开场 `!role` 相机（主人/客人）

非开场地图（例如第三方图的坦克演出）用 `!nick` / `!bill` 等选择器启用一台相机时，引擎只能记录一个 `m_hPlayer`。本插件按当前地图世代和有效角色解析：

- **主人**：地图角色方当前存活生还者（例如 L4D2 地图的 Nick）；
- **客人**：对位角色当前存活生还者（例如 L4D2 地图的 Bill）；
- 两者都存在且不同时，客人也进入同一台相机，相机最终主人仍是地图角色方；
- 客人闲置/接管不抢主人；主人闲置/接管按当前存活队伍重新解析；
- 主人断开/被踢时提升客人；两者都不在时安全关闭相机；
- `Disable` 后挂起一帧，同帧收到 `Enable` 则按交接处理；没有 `Enable` 才真正清理；
- 支持 L4D2 地图的 `!nick/!rochelle/!coach/!ellis` 与 L4D1 地图的 `!bill/!zoey/!francis/!louis` 的非开场相机。

### 3. 刻意没有移植的部分

以下 `l4d2_survivor_slot_mirror` 功能**不在本插件内**：

- `FindEntityByName` 的反向槽位重映射（基础插件已有自己的查找策略）；
- 传送 `TeleportToSurvivorPosition`、`ReleaseFromSurvivorPosition` 镜像；
- `AddOutput "origin ..."` 归位镜像；
- 站位借用（`borrow_positions`）与 `ForceSurvivorPositions` 的 8+ 站位借用；
- `CSceneEntity` 演员别名、`CancelCurrentScene` 保护、选择器同帧熔断；
- 非开场相机超过“主人 + 1 名客人”的 N 人扩展（例如同角色多副本同时看非开场 `!role` 相机）；
- `RebuildRoleAssignments` 式的“未占槽角色补位”；8+ 场景仍沿用基础版 `l4d2_fix_character_mixed` 的显示名映射与站位分组。

所以它是 **`l4d2_fix_character_mixed` + 相机多观看者**，不是完整的槽位镜像替代品。

---

## 三、安装

```text
addons/sourcemod/plugins/l4d2_fix_character_mixed.smx
addons/sourcemod/gamedata/l4d2_fix_character_mixed.txt
```

要求：

- SourceMod 1.11+（推荐 1.12）
- DHooks 扩展
- SDKTools（SourceMod 自带）
- **不需要** Left4DHooks；如果服务器刚好装了 Left4DHooks，插件会顺带利用它的 `L4D_OnFinishIntro` / `L4D_OnReleaseSurvivorPositions` forward 做更即时的清理，不装也不影响功能
- 编译源码需要 `<@Forgetest/gamedatawrapper>` include（仅编译期；运行 smx 不需要）

首次加载会在 `addons/sourcemod/cfg/sourcemod/`（或服务器 AutoExecConfig 默认目录）生成：

```text
l4d2_fix_character_mixed.cfg
```

**加载前请卸载：**

```text
l4d2_fix_character_mixed.smx
l4d2_survivor_slot_mirror.smx
```

---

## 四、CVar

| CVar | 默认 | 说明 |
|---|---|---|
| `l4d2_fix_mixed_camera_enable` | `1` | 多角色共看一台相机总开关；0 只保留 `l4d2_fix_character_mixed` 的基础功能 |
| `l4d2_fix_mixed_camera_debug` | `0` | 相机调试日志；日志前缀 `[FixMixedCam]` |

示例：

```text
sm_cvar l4d2_fix_mixed_camera_debug 1
```

调试日志包括：

- `开场镜头对位排队` / `开场镜头对位生效`
- `开场镜头接管` / `开场镜头对位结束`
- `镜头对位观看排队` / `镜头对位观看生效` / `镜头对位结束`
- `镜头对位保持`（闲置/接管时 SetViewEntity 被改回相机）
- `相机主人断开` / `相机主人实体销毁` / `相机实体已销毁`
- `开场相机看门狗`（兜底清理）

---

## 五、验证场景

1. **官图开场同角色共用站位**：c7m1_docks、c2m1_highway 等，8 人混搭队伍；所有同站位玩家都能看到开局相机，演出结束后视角/控制/武器视图模型正常。
2. **8+ / 跨世代混搭**：L4D2 角色与 L4D1 角色同场，`ForceSurvivorPositions` 后同站位多人共用一台相机。
3. **非开场 `!role` 相机**：第三方图的坦克演出，Native 角色与对位角色都进入同一台相机；主人仍是地图角色方。
4. **闲置/接管**：相机演出中让主人或客人闲置/接管 Bot，相机不中断、不串位、不卡相机。
5. **主人断开/被踢**：客人提升为主人；无客人时相机安全关闭，玩家不卡视角。
6. **team 4 客串**：The Passing / c6 客串守卫者相机不应把 team 2 生还者塞进守卫者相机；基础插件的 team 4 优先逻辑保持。
7. **地图结束 / 插件重载**：观看者视角、控制权、视图模型全部恢复。

---

## 六、兼容性与注意事项

- **Linux**：新增符号已校验存在于 2243 与 2155 的 `server_srv.so`。
- **Windows**：相机相关签名沿用 `l4d2_survivor_slot_mirror` 1.2.18 的 2243/2155 兼容签名；`CBasePlayer::ShowViewModel` 在 Windows 为内联，使用槽位镜像同款视图模型对象回退（2243/2155）。
- **不直接 detour `CDirector::OnFinishIntro`**：Windows 下该函数的实际 ABI 与 Left4DHooks gamedata 的元数据不一致，直接 raw detour 会触发 DHooks fatal（`Failed to find return address of original function`）。共创版已移除该原生 hook，改用 Left4DHooks 的 `L4D_OnFinishIntro` / `L4D_OnReleaseSurvivorPositions` forward（如果服务器装了 Left4DHooks），以及相机 `Disable` + 30 秒看门狗兜底。
- **`L4D_OnReleaseSurvivorPositions`**：通过 public 回调接收 Left4DHooks 的全局 forward；未安装 Left4DHooks 时该回调不会被调用，不影响插件。
- **基础版边界修正**：`GetPlayerByCharacter` 的 `character < 0 && character >= 8` 改为 `||`；显示名映射对 `< 0` 走模型回退；不改变正常角色行为。
- **相机开关中途关闭**：会先移除本插件补入的额外观看者/客人并解锁，保留地图当前相机主目标，不会把地图自己的视角一并清掉。
- **没有实机验证**：本版本只做了编译与静态检查；请先在测试服验证后上线。
- **失败时的排查**：`errors_*.log` 中 `[FixMixedCam]` 开头的错误；确认 gamedata 文件名、DHooks 扩展、未同时加载旧版独立的 `l4d2_survivor_slot_mirror`。
- 基础 `l4d2_fix_character_mixed` 的已知行为不变（包括其 `FindEntityByName` 对 L4D2 地图 L4D1 选择器优先 team 4 的策略）。

---

## 七、文件结构

```text
l4d2_fix_character_mixed.sp             插件源码
gamedata/
└── l4d2_fix_character_mixed.txt        gamedata
compiled/
└── l4d2_fix_character_mixed.smx        编译产物
```

---

*基础角色修正由 Forgetest 编写；相机多观看者逻辑来自 DeepSeek | Easy 的 l4d2_survivor_slot_mirror；本插件由 DeepSeek 整合。*
