# [L4D2] 客串隔离（Cameo Isolation）

> 阻止 L4D1 **守卫者（客串）演出实体**对生还者阵营生效，同时完整保留守卫者自身的演出。

- 作者：**DeepSeek**
- 版本：1.1.3
- 依赖：DHooks（`dhooks`）

> 1.1.3：移除对 `L4D2_GetSurvivorSetMap` 的调用和 Left4DHooks 依赖，避免其地图地址未就绪时抛异常打断回调。

> **1.1.x 更新重点：更可靠的守卫者客串判据。** 不再以地图世代、`info_l4d1_survivor_spawn` 是否存在或开局实体作为“本地图有客串”的充分条件，而是按角色记录实际 `SpawnSurvivor` 触发和在场 team 4 守卫者；`info_l4d1_survivor_spawn` 仅作可选提示（`l4d2_cameo_spawn_entity_hint`）。因此三方图用 L4D1 角色名做普通生还者选择器时不会被误判。

---

## 一、它解决什么问题

L4D2 的 The Passing 客串系统会生成 Bill / Zoey / Louis / Francis，
并把这些**守卫者**角色摆到剧情站位上做定格演出。

当服务器把这些角色开放给生还者玩家扮演时，客串系统会用
`GetPlayerByCharacter()` 找到「正在扮演该角色的生还者」，并把他当成演出对象：

| 玩家感受到的现象 | 引擎里发生的事 |
|---|---|
| 被传送到剧情位置 | `Teleport(玩家, 站位坐标)` |
| 无法操作 | `CBasePlayer::EnableControl(false)` |
| 短暂无敌 | `flags |= 0x77B` |
| 被摆成剧情姿势 | `SetCustomSequence(站位动画序列)` |

本插件把「演出用实体」与「生还者阵营」隔离开：

- **生还者（队伍 2，含 Bot）** → 不受客串演出影响
- **守卫者 / 客串 Bot（队伍 4）** → 演出完整保留

---

## 二、工作原理

### 拦截点

| # | 引擎函数 | 作用 |
|---|---|---|
| ① | `CL4D1SurvivorSpawn::InputSpawnSurvivor` | 客串出生：生成守卫者角色，并可能把正在扮演该角色的生还者传送走 |
| ② | `CBaseEntity::Teleport` | 坐标写入点（仅在 ① 执行期间拦截） |
| ③ | `CGlobalEntityList::FindEntityProcedural` | 地图 `!zoey/!louis/!francis` 的最终解析入口（`FindEntityByName` 对 `!` 转到此）：客串上下文内定向到守卫者，无上下文放行 team 2 |
| ④ | `CTerrorPlayer::SetPlayerPositionEntity` | 摆位咽喉：客串上下文 + 客串站位时拦截 |
| ⑤ | `CTerrorPlayer::InputTeleportToSurvivorPosition` | 站位输入：客串上下文内的 team 2 输入拦截并补发守卫者 |
| ⑥ | `CTerrorPlayer::InputReleaseFromSurvivorPosition` | 解除站位：客串上下文内的 team 2 输入拦截并补发守卫者 |
| ⑦ | `CBaseEntity::InputKill` | 清理输入：客串上下文内保护队 2、补清守卫者；无上下文放行 |
| ⑧ | `info_survivor_position` | 动态清理没有 `targetname` / `SurvivorName` 的站位；2243 正确读取 `m_iszSurvivorName` |

### 判定条件（1.1.x：动态、按角色）

1. **不读取地图原始世代，也不依赖 Left4DHooks**：实际拦截只按角色级动态证据；
   L4D1 地图通常没有客串出生点/守卫者证据，自然不会触发。
2. **角色级客串上下文（实际判据）**：该 L4D1 角色满足以下任一条件：
   - 本图执行过该角色的 `SpawnSurvivor`（读取 `info_l4d1_survivor_spawn.m_character`）；
   - 当前存在同角色的队伍 4 守卫者；
   - 地图中存在该角色的 `info_l4d1_survivor_spawn` 实体（静态或中途经
     `OnEntityCreated` 创建）。这是辅助判据：c6m3_port 开局会先对
     `!zoey/!francis/!louis` 发 Kill/清理输出，此时守卫者尚未生成；
     保留客串上下文可以保护队 2 的同角色 L4D1 生还者。

   满足时，地图的 `!zoey/!louis/!francis/!bill` 选择器优先/只作用于守卫者，
   守卫者不在场时返回 NULL，绝不回落到队伍 2。
   三者都没有时，L4D1 角色名视为三方图的**普通生还者选择器**，全部放行。

> **为什么不只看地图开局是否有 `info_l4d1_survivor_spawn`？**
> 该实体可能由 `point_template` / 脚本在地图中途创建，开局检查会漏；
> 反过来，地图里存在未触发的占位实体也不代表本局一定在演客串。
> 因此本插件同时跟踪实体创建、SpawnSurvivor 触发和实际守卫者：
> 实体是辅助提示，触发/守卫者是最直接的证据。
> 保守代价：若三方图放了一个未使用的 L4D1 出生点却想用同名选择器传
> 队 2，会被当作客串上下文处理；这种情况可把
> `l4d2_cameo_spawn_entity_hint` 设为 0 后重载地图，仅按实际
> SpawnSurvivor/守卫者判断。

### 为什么改用更可靠的“指名传送”判据（背景）

插件已经更新，换了一个更可靠的方法定位地图的指名传送是否是针对守卫者阵营的传送。

为什么最开始要读取地图世代？因为负责创建一代生还者的 `SpawnSurvivor` 实体（在二代这么做通常就是为了创造守卫者阵营；用这个直接实体创造生还者阵营的，目前我只知道冷锋会这么做）在开局不一定就有，它可能在游戏中途由另一个实体创建。

当时认为：既然作者在二代地图指名传送 L4D1 的角色，那肯定就是为守卫者做的。但万万没想到，一些“支持多人”的地图作者居然真的会在二代地图用指名实体去传送**生还者阵营**的 L4D1 角色。因此不能再只按地图世代和 L4D1 角色名推断，而要按实际客串证据判断（见上一节“判定条件”）。

### 目前测试通过的地图

#### 官图 c6：经典演出

#### potu3

- 第 3 关的一代生还者护卫技能。
- 有些服务器上 potu3 可能客户端会卡退。在此声明：**不是插件的问题**，极大概率是服务器压缩了这张地图，把客户端专用资源（例如纹理、音效等）删除了。potu 系列一旦这么做，客户端就是进不来；具体引擎层面的原因目前不清楚，目前只知道 potu 系列会这样。

#### 冷锋

- 此图的 `SpawnSurvivor` 创建的是索引为 4 的生还者（实质上就是 Bill）。
- 引擎默认的 `SpawnSurvivor` 会检查场上是否已经存在该角色，如果没有才会创建（也包括生还者阵营，它只看有没有，不看阵营）。这就是为什么平时在 c6 被吸上去的时候，一代生还者也不会创建。
- 本插件针对 `SpawnSurvivor` 做了改动，让引擎的相关函数看不到生还者阵营的角色；就算生还者阵营有对应角色，这个函数也仍然会创建对应的守卫者。
- 一些针对守卫者的演出（例如动作锁定（实际上就是相机）、传送、踢除等；coop 回合结束默认执行）：
  - `l4d2_prevent_inputkill` 可以阻止生还者阵营的人被踢；
  - 但这个实体只会执行一次，它会先命中同索引位置更高的目标；
  - 如果先命中生还者阵营，`l4d2_prevent_inputkill` 可以保护这个生还者，但本该被踢掉的守卫者不会被踢；
  - `l4d2_cameo_isolation` 会为守卫者补上被生还者阵营“挡掉”的处理；视频演示中守卫者仍然可以照常演出，每一步都是由插件参与的。
- 因此冷锋的“Bill”可以照常被创建，不会因为生还者阵营有 Bill 就创建不出来。
- 如果你喜欢冷锋的 Bill，要小心它可能会被 bots 及其衍生的插件当作多余生还者踢除；冷锋对此也做了相应的兼容性更新，现在即使没有这个“Bill”，也是不会卡关的。

### 早期无名站位清理的教训（1.1.2 修复）

我们早期在清理“无名” `info_survivor_position` 时犯了两个错误：

1. 把“没有 `targetname`”当成了主要判据；
2. 试图用 `m_survivorName` / `m_SurvivorName` 读取 `SurvivorName`，但 2243 的
   `DT_SurvivorPosition` 实际 datamap 字段是 **`m_iszSurvivorName`**。

结果 saltwell_3_d 这类只写 `SurvivorName`、不写 `targetname` 的开局站位被误判为
“无名站位”并删除，导致团灭重启后生还者无法回到开局位置，甚至直接落入彩蛋/备用站位。

**真正的判据是 `SurvivorName` 属性**：`ForceSurvivorPositions` 只按
`SurvivorName` 匹配命名站位；`targetname` 只是地图实体引用名，不参与该匹配。
因此不能只看 `targetname` 判断站位是否命名，也不能把 `SurvivorName` 读成错误字段。

1.1.2 起优先读取 `m_iszSurvivorName`，再兼容旧字段名。当前清理逻辑会保留
`SurvivorName` 非空或 `targetname` 非空的站位：前者是引擎命名站位，后者虽然不参与
命名匹配，但可能是地图 `TeleportToSurvivorPosition` 使用的传送目标，不能一并误删。

> **为什么不在 `GetPlayerByCharacter` 全局替换？**
> 引擎该函数只按客户端顺序找第一个同角色玩家，不分阵营；但
> `CItemDefibrillator`、导演、死亡模型等会直接调用它。全局替换可能
> 把队 2 的 L4D1 生还者误判成守卫者。本插件只在地图选择器入口
> （`FindEntityProcedural`）和输入层做定向，同时在出生窗口内保持队 4 过滤。

> **为什么不去读取地图世代？**
> 地图世代在本插件里只影响提示，对实际隔离没有作用。`L4D2_GetSurvivorSetMap`
> 依赖 Left4DHooks 的地图地址；在 Left4DHooks 尚未就绪、版本不匹配或未安装时，
> 调用它会抛异常并打断当前回调。因此 1.1.3 起完全改用
> `SpawnSurvivor`/team 4 守卫者/`info_l4d1_survivor_spawn` 这些动态证据作为判据，
> 不再读取地图世代，也不依赖 Left4DHooks，首帧前同样能生效。

> **为什么挂 `FindEntityProcedural`，并在钩子里只读缓存？**
> 槽位镜像插件已经 detour 了 `FindEntityByName`；多插件对同一函数叠加
> Function detour 容易触发 DHooks 的 Supercede/返回值兼容问题。`!角色名`
> 在 `FindEntityByName` 内最终会转到 `FindEntityProcedural`，所以本插件改挂
> 后者。另外 `info_l4d1_survivor_spawn` 的扫描放在 `OnEntityCreated` /
> `OnMapStart` / `OnPluginStart` 中并缓存到 `g_bCameoChar`，钩子回调里不再
> 调用 `FindEntityByClassname`，避免在实体/输出解析过程中重入实体查询。

---

## 三、安装

```
addons/sourcemod/plugins/l4d2_cameo_isolation.smx
addons/sourcemod/gamedata/l4d2_cameo_isolation.txt
```

首次运行会在 `cfg/sourcemod/` 生成 `l4d2_cameo_isolation.cfg`。

---

## 四、CVar

| CVar | 默认 | 说明 |
|---|---|---|
| `l4d2_cameo_enable` | `1` | 总开关（0：关闭 / 1：开启） |
| `l4d2_cameo_debug` | `0` | 调试日志（0：关闭 / 1：开启） |
| `l4d2_cameo_clean_unnamed_positions` | `1` | 清理无名 `info_survivor_position` |
| `l4d2_cameo_spawn_entity_hint` | `1` | 把地图中的 `info_l4d1_survivor_spawn` 当作客串上下文提示（关闭后仅看实际 SpawnSurvivor/守卫者；需重载地图生效） |
| `l4d2_cameo_selector_mapping` | `1` | 是否在 `FindEntityProcedural` 把 `!L4D1` 选择器定向到守卫者；设 0 可关闭选择器层、仅保留输入拦截/补发（排查用） |

---

## 五、验证方法

把 `l4d2_cameo_debug` 设为 `1`，然后触发客串：

| 场景 | 期望日志 | 期望结果 |
|---|---|---|
| 客串出生 | `客串出生开始（ent=…）` + `拦截客串出生传送：玩家=N` | 生还者不会被传送到客串出生点 |
| 客串摆位 | `拦截客串摆位：… 站位=zoey_start` | 不传送、不禁操作、不无敌 |
| 站位输入 | `拦截站位输入：玩家=N` / `bot=N` | 不施加定格 pose |
| 无客串系统的地图 | `放行 L4D1 选择器：…（无客串上下文）` 或无拦截日志 | 地图原有剧情传送全部正常 |
| 守卫者角色 | 无拦截日志 | 站位、定格 pose 完整保留 |

---

## 六、兼容性

- **服务端版本**：Linux 使用符号名，2243 与 2155 均可；Windows 签名基于 **2243** 版 `server.dll`，2155 Windows 服务端需要使用对应版本的 gamedata
- **DHooks**：需要安装 DHooks 扩展
- **Left4DHooks**：不需要（1.1.3 起已移除全部依赖）
- **其它插件**：仅当目标角色处于客串上下文且命中 team 2 时才拦截/补发；无客串上下文的三方图选择器不受影响

---

## 七、开发笔记（改动前请先读）

| # | 坑 | 说明 |
|---|---|---|
| 1 | `!zoey` / `!louis` / `!francis` / `!bill` **不是 targetname** | 走 `GetCharacterFromName → GetPlayerByCharacter`，返回「正在扮演该角色的玩家」。清 targetname 无效 |
| 2 | `CBaseEntity::Teleport` 的 origin 参数**可能不是合法指针** | 用 `DHookParam.GetVector` 解引用会崩服；本插件的该回调不读取任何参数 |
| 3 | `CDirector` **不是实体**（全局单例） | 若挂钩 CDirector 函数必须用 `ThisPointer_Address`，否则会崩服；本插件不挂钩任何 CDirector 函数 |
| 4 | `DHookAddParam` 必须在 `DHookEnableDetour` **之前** | 顺序反了会报 `Invalid param number 1 max params is 0` |
| 5 | `SetPlayerPositionEntity(player, NULL)` 是合法调用 | 解除站位时必须放行；读取参数前要 `DHookIsNullParam` 判空 |
| 6 | 不要在「站位实体」层取消 pose | 该层拿不到受害者阵营，会把守卫者（队伍 4）的 pose 一起取消 |

---

## 八、目录结构

```
scripting/
├── l4d2_cameo_isolation.sp                 插件源码
├── gamedata/
│   └── l4d2_cameo_isolation.txt            gamedata（8 个签名）
└── compiled/
    └── l4d2_cameo_isolation.smx            编译产物
```

---

*本插件由 DeepSeek 编写。*
