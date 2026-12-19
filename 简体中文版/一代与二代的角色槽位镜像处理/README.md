# [L4D2] 一代与二代的角色槽位镜像处理

> 按正确对位镜像 L4D1/L4D2 角色选择器：一代图搬运二代生还者，二代图让镜头/站位/传送覆盖一代生还者。

插件文件：`l4d2_survivor_slot_mirror.smx`　源码：`l4d2_survivor_slot_mirror.sp`　gamedata：`l4d2_survivor_slot_mirror.txt`

当前版本：**1.2.18**

> **1.2.x 更新重点：更可靠的守卫者客串判据。** 守卫者是否占用某角色，改为直接检查实际在线的 team 4 守卫者客户端及其 `m_survivorCharacter`，不再根据地图世代、实体名字或出生点配置猜测；守卫者占用的角色不会被反向槽位/镜头/站位逻辑改写，team 2 的 L4D1 生还者也不会被误当成守卫者。

> **1.2.11 / 1.2.12 修复：L4D1/L4D2 开场演出视角固定。** `dual_targets=1` 时，同角色的原生与被借用对位生还者会共用同一个命名站位；引擎 `CSurvivorPosition::InputSetViewControl` 只对站位最后记录的 `m_hPlayer` 启用 `point_viewcontrol_survivor`，被覆盖的同角色生还者（常见是玩家自己，例如 c7m1_docks 的 Bill、c2m1_highway 的 Nick）拿不到开场相机，表现为“人在站位/相机状态，但动画中视角固定不动、演出消失”。1.2.11 只处理了 L4D1 正向图；1.2.12 同时覆盖 L4D1/L4D2 的 `SetViewControl` 空目标 Enable 和直接 `Enable !role` 选择器，并在同角色多人共用一个站位时，把其他同角色生还者也送进同一台 `point_viewcontrol_survivor`：相机目标优先选同角色的人类玩家（无人类时选槽位 owner），其余同角色生还者（包括地图原 `m_hPlayer`）作为额外观看者，`Disable` 时一并恢复。该补绑跟随 `dual_targets` / `borrow_positions`，不受 `camera 0` 影响。
>
> **1.2.13 修复：闲置/接管交接与 `SetViewEntity(NULL)` 异常。** L4D2 玩家闲置时，引擎 `GoAwayFromKeyboard → ReplaceWithBot → SurvivorReplacement::Restore` 会对同一台 `point_viewcontrol_survivor` 先 `Disable` 旧玩家、再同帧 `Enable` 新玩家，并交接 `m_hViewEntity` / `m_positionEntity`。1.2.12 把这次临时 `Disable` 当成相机结束，提前清理额外观看者并打印“对位结束”；同帧新玩家 `Enable` 后相机其实仍继续。1.2.13 将 `Disable` 挂起一帧，若收到同帧 `Enable` 则仅切换配对目标（新 Bot/新玩家）并保留额外观看者；只有确实没有 `Enable` 才清理并记录结束。同时 `Hook_SetViewEntity_Pre` 先检查 `DHookIsNullParam`，避免 `SetViewEntity(NULL)` 触发 `Trying to get value for null pointer`；空视角会改回当前相机，闲置接管期间不会把额外观看者清掉。
>
> **1.2.14 修复：多玩家/频繁接管下的相机状态机重做。** 1.2.13 仍用过期角色数组在接管时换角色，且只清理槽位记录的额外观看者：多名借用站位玩家连续闲置/加入/接管时会出现相机目标串位、旧目标没释放（如 Louis 卡相机）以及交接瞬间解除控制可攻击。1.2.14 改为：① 用 `m_positionEntity`（`info_survivor_position`，读 `m_iszSurvivorName`）作为同站位/同相机分组依据；② 交接时保持相机站位角色、只切换目标，下一帧再按站位重算额外观看者；③ 补充 `L4D_OnFinishIntro` / `L4D_OnReleaseSurvivorPositions` 作为真正的开场结束事件，结束相机 `Disable` 后立即扫描**所有**仍查看该相机的客户端并释放，不再只依赖槽位名单；④ 交接瞬间锁住旧目标/新目标/观看者的控制权（按相机记录，结束或 Release 时统一释放），消除“瞬间脱离相机就能攻击”。
>
> **1.2.15 修复：非开场“主人/客人”相机会话与主人消失处理。** 第三方图（如 msd3_square 坦克演出）的 `!role` 相机不属于开场动画：1.2.14 对它们仍走旧逻辑，客人闲置/接管时一看到 `Disable` 就立即清理客人并打印“镜头对位结束”，也不跟踪相机主人。1.2.15 为这些相机会话维护**主人/客人**：主人=地图角色方当前存活生还者，客人=对位方；客人闲置/接管不再抢主人，主人/客人切换在下一帧按当前队伍解析；`Disable` 后一帧无 `Enable` 才算真结束；主人断开/被踢时把客人提升为新主人继续播放（无客人则安全关闭相机），避免引擎 `m_hTargetEnt` 悬空失效；相机实体被销毁用 `OnEntityDestroyed` 立刻释放所有观看者。开场相机也改为“原主人仍在原站位则不被客人接管”，并支持 Owner 断开时提升客人/安全结束。
>
> **1.2.16 修正清理日志计数。** 1.2.15 在 `ReleaseSurvivorPositions` 时会把“槽位列表 + 本场出现过的相机列表”重复计数，并在 0.35 秒兜底再次打印清理数量，造成类似 `清理 8 个` 后又 `兜底清理 4 个` 的误导日志；实际恢复行为正常。1.2.16 改为按实际被移出相机的观看者计数并去重，已经清理完的兜底不再打印。
>
> **1.2.17 收尾审计。** 清理死代码与过期注释（移除未使用的 `g_iCameraPendingExtra` 与重复的 `g_iCameraExtraPlayer`，修正反向相机/开场交接/SetViewEntity/清理说明）；相机 cvar 门控补齐：开场补绑统一由 `dual_targets` + `borrow_positions` 控制（含交接与下一帧应用阶段），反向相机会话统一由 `dual_targets` + `camera` 控制（含 `SetViewEntity` 保持、下一帧应用、断开/实体销毁兜底）；开场窗口内的 `!role` 相机不再回落到反向相机路径；关闭开关时先清理插件会话/取消 pending，再放行地图原生 Enable，避免把原生新目标误重置；总开关关闭、开场结束回调或插件卸载时仍会释放观看者与控制锁。开源包保持默认 cfg 路径与中英文分离。
>
> **1.2.18 Windows 2155 适配。** gamedata 的 Windows 签名改为 **2243 / 2155 通用**：`SetViewEntity` 与 `InputCancelCurrentScene` 的版本相关成员偏移改为通配符并补足特征，其余 Windows 签名在两版 `server.dll` 中均已做唯一匹配校验；Linux 符号在两版 `server_srv.so` 中均存在。Windows 的 `ShowViewModel` 仍为内联，插件新增按“视图模型对象 vtable 相对 `SetViewEntity` 的固定偏移”识别版本并回退恢复：2243 使用 `player+0x1a44`/`+0x1acc`，2155 使用 `player+0x1a64`/`+0x1aec`，不再在 2155 上误用 2243 偏移。

---

## 一、适用场景与核心机制

很多地图会用 `!nick` / `!bill` 这类**角色选择器**控制整队：

```text
point_viewcontrol_survivor view1   OnStartTouch  view1 | Enable | !nick
info_survivor_position mf_sur_pos1
    SurvivorName  nick
    → 地图触发器 mf_director | ForceSurvivorPositions
!bill | TeleportToSurvivorPosition | billfall
```

引擎解析 `!名字` 和 `SurvivorName` 时最终会走到：

```text
CGlobalEntityList::FindEntityByName / FindEntityProcedural
  → GetCharacterFromName("bill")
  → CTerrorPlayer::GetPlayerByCharacter(4)

CDirector::OnForceSurvivorPositions
  → CTerrorPlayer::GetCharacterDisplayName()
    与 info_survivor_position 的 SurvivorName 比较
```

正确的跨代镜像对位：

| L4D2 角色 | 角色编号 | 对位 L4D1 角色 | 角色编号 |
|---|---:|---|---:|
| Nick | 0 | Bill | 4 |
| Rochelle | 1 | Zoey | 5 |
| Coach | 2 | Louis | 7 |
| Ellis | 3 | Francis | 6 |

### 正向：L4D1 地图（survivor_set=1）

地图写 L4D1 角色选择器，队伍里是 L4D2 角色或混搭：

1. `GetPlayerByCharacter` 把缺失的 L4D1 角色映射到对位 L4D2 生还者；
2. `TeleportToSurvivorPosition` 触发后，按镜像对位把另一名生还者也传到同一站位；
3. `ReleaseFromSurvivorPosition` 同步解除对位者的站位锁定；
4. 演出结束的 `AddOutput "origin x y z"` 同步镜像给对位者；
5. `ForceSurvivorPositions` 期间通过 `GetCharacterDisplayName` 把 L4D2 生还者映射到对位/空余的 L4D1 角色名，使其匹配 L4D1 命名站位。

### 反向：L4D2 地图（survivor_set=2）

地图写 L4D2 角色选择器、`SurvivorName` 写 L4D2 角色名，而队伍里有 L4D1 生还者：

1. 建立「地图角色槽位 → 队伍 2 生还者」映射：优先原生角色占槽；对位槽被占用时，把未映射的 L4D1 生还者补到空余角色槽位；
2. 反向 `FindEntityByName` 只在槽位 owner 不是原生角色时介入，把地图世代角色名解析到槽位 owner；纯原生 L4D2 槽位直接放行，避免干扰引擎补 Bot、复活等逻辑；
3. 原生 L4D2 占槽、对位 L4D1 不占槽时，传送输入会把对位 L4D1 也镜像到同一站位，实现“一代 + 二代”双命中；
4. `ForceSurvivorPositions` 期间对未占槽的对位者/超出 8 人的额外副本借用命名站位，避免落入无 `SurvivorName` 的备用站位（详见下文）；
5. 8 角色同场时，地图对 `point_viewcontrol_survivor` 发 `Enable` 后，下一帧用真实 `CSurvivorCamera::InputEnable/Enable` 把对位 L4D1 也送进同一相机；原机 `Disable` 时通过引擎路径立即恢复对位玩家的视角、控制和视图模型；
6. 对非原生槽位保护 `CancelCurrentScene`，并对同一选择器的异常重入做按帧熔断；
7. CScene 演员别名（`Coach` / `Mechanic` / `Producer` / `Gambler` 等）在无原生 L4D2 角色时回退到槽位生还者。

### 站位借用（1.2.4+）

引擎 `CDirector::OnForceSurvivorPositions` 的真实规则（已用源码与反汇编核对）：

1. 所有 `info_survivor_position` 分两组：
   - `GetSurvivorName()` 非空 → **命名站位**；
   - `GetSurvivorName()` 为空 → **备用站位**（即使有 `targetname` 也进备用组，按 `Order` 排序）。
2. 每个生还者用 `GetCharacterDisplayName()` 与所有命名站位逐个比较；
3. 匹配任意一个命名站位 → 摆到该位置；
4. 一个命名站位都没匹配上 → 按顺序取下一个备用站位；
5. 引擎**不会**把未匹配者借给“别人未使用的命名站位”。

所以 8 角色同场时，原生 L4D2 占满 0..3 槽；若 L4D1 对位者仍返回 Bill/Zoey/Francis/Louis，就会匹配不到 L4D2 命名开局站位，被顺序塞进备用组。saltwell_3_d 的彩蛋传送位置（`teleport_survivor_stakes_temp*`、`teleport_survivor*`）正是无 `SurvivorName` 的备用位置，于是会出现“团灭重启后直接进彩蛋”。

1.2.4 起，所有未占主槽的生还者都会获得一个借用角色：

- 本身是地图世代角色副本 → 借用自己的角色名；
- 异代角色 → 借用对位角色名。

由 `l4d2_slotmirror_borrow_positions`（默认 1）控制。

> **早期无名站位清理的教训（saltwell_3_d）**
> 我们早期在客串隔离里清理“无名” `info_survivor_position` 时，把“没有 `targetname`”当成主要判据，并把 `SurvivorName` 读成了错误字段 `m_survivorName` / `m_SurvivorName`（2243 实际 datamap 字段是 `m_iszSurvivorName`）。结果 saltwell_3_d 只写 `SurvivorName`、不写 `targetname` 的 4 个开局站位被误删，团灭重启后生还者无法回到开局位置，直接落入彩蛋/备用站位。
> 真正的判据是 **`SurvivorName` 属性**：`ForceSurvivorPositions` 只按 `SurvivorName` 匹配命名站位；`targetname` 只是地图实体引用名，不参与该匹配。清理“无名”站位时必须读取 `m_iszSurvivorName`，不能只看 `targetname`，也不能读错字段名；同时为了不误删地图传送目标，当前清理会保留 `targetname` 非空或 `SurvivorName` 非空的站位。

### 适用边界

- 只处理生还者阵营（team 2）；team 4 守卫者/客串 Bot 不修改；
- 纯 L4D2 队或纯 L4D1 队没有对位伙伴时，反向选择器、传送批次、解除、AddOutput 镜像和镜头都不介入；
- 默认不做全队补位（`batch_fill 0`），避免把不需要移动的生还者拖进演出；
- 直接调用 `GetPlayerByCharacter` 的其它引擎功能（VScript、对白、导演等）不在反向拦截范围内。

---

## 二、控制台变量

| cvar | 默认值 | 说明 |
|---|---|---|
| `l4d2_slotmirror_enable` | `1` | 总开关（0：关闭 \| 1：开启） |
| `l4d2_slotmirror_debug` | `0` | 调试日志（0：关闭 \| 1：开启） |
| `l4d2_slotmirror_dual_targets` | `1` | 镜头/站位对位**总开关**（0：关闭开场相机补绑、反向相机与站位对位） |
| `l4d2_slotmirror_camera` | `1` | 反向多角色时相机对位观看、闲置接管保持、结束恢复；0：关闭反向相机逻辑（开场站位同角色共用的原生相机补绑仍执行） |
| `l4d2_slotmirror_borrow_positions` | `1` | 对位者/超 8 人借用命名站位，并启用开场同角色共用相机补绑（0：关闭；可能重新落入无名备用位） |
| `l4d2_slotmirror_batch_fill` | `0` | 传送批次结束后把未被地图命中且未被镜像覆盖的生还者补传到该批最后一个站位（0：关闭，避免拖动整队 \| 1：开启（非必要情况，不建议开）） |

> **批次补位 vs 对位镜像**
> 正常日志中的 `镜像排队` / `镜像执行` 是“对位伙伴”镜像：地图传送到某个角色后，插件把它的 L4D1/L4D2 对位生还者送到同一站位，不受 `batch_fill` 影响。
> `batch_fill` 只处理“既没有被地图直接传送、也没有被对位镜像覆盖”的剩余生还者；只有开启时，批次结束后才会把这些剩余者送到该批最后一次传送的站位。补位逻辑本身早于 1.2.2，1.2.2 才为它加上开关并默认关闭。**非必要情况不建议开启**，以免把不该进入该区域的生还者拖过去。

相机相关开关对应关系：

| 功能 | 主开关 | 专属开关 | 说明 |
|---|---|---|---|
| 开场同角色共用相机补绑 | `dual_targets` | `borrow_positions` | 两个都为 1 才补绑；`camera 0` 不影响；`enable 0` 全部关闭 |
| 非开场反向 `!role` 相机（主人/客人/断开接管） | `dual_targets` | `camera` | 两个都为 1 才生效；`borrow_positions 0` 不影响 |
| 站位借用（ForceSurvivorPositions） | `dual_targets` | `borrow_positions` | 反向/超 8 人命名站位借用；不受 `camera` 影响 |

开源包默认 cfg 生成路径：

```text
left4dead2/cfg/sourcemod/l4d2_survivor_slot_mirror.cfg
```

如果服务器使用自定义 AutoExecConfig 目录，则以服务器实际加载的目录为准。

---

## 三、多个 Francis 时演出不结束：实际不是“Francis 没死完”

以 glubtastic 这类“多个 Francis”场景为例：

- 地图的 `bench_kill` 是 `trigger_hurt`，只对**位于 bench 触发体积内**的 team 2 生效，并不是“检测所有 Francis 是否死亡”；
- 演出退出依赖隐藏点 `bench_trig` 的 `Bill` / `namvet` `OnPass` 输出 → `bench_cam2` → `dirty_renamon` 清理，也不是按 Francis 数量判断；
- 本插件没有、也不会实现“等所有 Francis 死完再结束演出”的逻辑；它只把地图对某个角色的传送/镜头/站位动作镜像给对位生还者。

因此多个 Francis 时演出不结束，应先检查：

1. 每个 Francis（包括原生 L4D2 与镜像 L4D1 对位者）是否真正进入了 `bench_kill` 的体积；
2. 隐藏 `bench_trig` 是否收到了预期的 `Bill` / `namvet` 通过输出；
3. 是否因为 `batch_fill` 或站位映射把某个 Francis 留在了体积之外。

如果某个镜像 Francis 在体积外，地图的 `bench_kill` 不会杀他，`bench_trig` 链路自然无法按地图原意推进。插件默认 `batch_fill 0`，正是为了避免为了“凑齐角色”把整队拖进不该进的区域；反过来，开启 `batch_fill 1` 也可能让更多生还者进入演出区域，需要按地图单独验证。

结论：**不是插件在等“Francis 没死完”，也不是原版引擎在统计 Francis 数量；实际是地图的体积触发器和 `bench_trig` 退出链路。** 遇到不结束时，优先用地图实体输出/位置排查，而不是归因于角色死亡计数。

---

## 四、关于“谁按彩蛋机关谁进演出”不稳定

以 saltwell_3_d 的电话彩蛋为例，地图逻辑是固定的角色选择器，并不记录按按钮的人：

```text
phonebutton (func_button)
  OnPressed → telelogic Trigger（延迟约 9.7 秒）

telelogic OnTrigger
  !ellis    TeleportToSurvivorPosition teleport_survivor1
  !nick     TeleportToSurvivorPosition teleport_survivor2
  !coach    TeleportToSurvivorPosition teleport_survivor3
  !rochelle TeleportToSurvivorPosition teleport_survivor4
  director ReleaseSurvivorPositions 0.2
```

列车/灯光彩蛋同理：`bgtrainlighttrig` 和 `lights_off` 也是按 `!rochelle` / `!coach` / `!nick` / `!ellis` 固定角色传送。检查地图 cfg 可以确认：

- 没有 `!activator`；
- 没有按模型/角色过滤的 `filter_activator_model`；
- 没有 VScript / `logic_script` 读取按按钮者。

因此：

1. **纯 L4D2 队**里“谁按机关谁进演出”看起来稳定，是因为每个角色正好对应一个游戏角色槽位；而且地图实际上是把四个角色槽位都送进演出，按按钮者只是恰好也在四个角色之一。
2. **混合队伍**里，地图仍然按 `!ellis/!nick/!coach/!rochelle` 四个槽位编排，不知道按按钮的是 Bill 还是 Zoey。Bill 按按钮时，地图依然可能从 Rochelle 槽位开始/展示，实际镜像到的是 Zoey；插件可以保证 Bill 通过角色映射/站位镜像也参与演出，但无法让地图把 Bill 当成 Rochelle 来展示。
3. 要让“按机关者”固定成为某个被展示的角色，必须：
   - 知道地图希望按按钮者占哪个角色槽；
   - 截获按钮/`!activator` 并临时改写整套角色选择器、模型、语音、站位和相机。

   saltwell 没有提供任何“按按钮者目标角色”的信号，也没有主视角角色之分；插件强行猜一个角色会改变语音、模型、站位和其他角色输出，结果更不稳定。因此这个瑕疵**无法在通用插件层根治**，建议按地图原样接受。
4. 如果未来某张地图通过 `!activator`、模型过滤或 VScript 明确判断按按钮者，可以针对那张地图的信号再做定向处理；saltwell_3_d 本身不具备这种可判定信息。
5. “二代角色全员在场才稳定”也与此相关：四个角色槽位都有实际 owner 时，地图的固定 `!角色` 输出都能命中目标，镜头/站位最稳定；角色缺失时部分选择器找不到目标，属于地图依赖完整角色槽，并非按按钮者识别。

---

## 五、安装、配置路径与编译

### 安装

| 平台 | 插件 | gamedata |
|---|---|---|
| Windows / Linux | `left4dead2/addons/sourcemod/plugins/l4d2_survivor_slot_mirror.smx` | `left4dead2/addons/sourcemod/gamedata/l4d2_survivor_slot_mirror.txt` |

依赖：

- SourceMod 1.11+（推荐 1.12）
- DHooks
- Left4DHooks（`left4dhooks`）
- SDKTools（SourceMod 自带）

> 地图世代由本插件自己的 gamedata SDKCall 读取（`CTerrorGameRules::GetMissionInfo` + `KeyValues::GetInt("survivor_set", 2)`，与 `All_round_survivor_identity_select` 相同做法），不再调用 `L4D2_GetSurvivorSetMap`；因此 Left4DHooks 自身的 `GetMissionInfo address not available` 不会再打断本插件的地图检测。**升级本插件时必须同步更新 `l4d2_survivor_slot_mirror.txt`**，否则缺少这两个签名会使槽位镜像无法读取地图世代。Left4DHooks 仍用于提供 `L4D_OnForceSurvivorPositions` forward；如果其它插件也依赖 Left4DHooks 的地图世代 native，仍需修复其插件/gamedata。

开源包中 `AutoExecConfig` 使用默认路径，配置文件生成在：

```text
left4dead2/cfg/sourcemod/l4d2_survivor_slot_mirror.cfg
```

### 编译（可选）

```text
spcomp64.exe left4dead2/addons/sourcemod/scripting/l4d2_survivor_slot_mirror.sp \
  -i left4dead2/addons/sourcemod/scripting/include \
  -o left4dead2/addons/sourcemod/plugins/l4d2_survivor_slot_mirror.smx
```

编译依赖：SourceMod 标准 include、DHooks、Left4DHooks。

---

## 六、Windows 适配说明（2243 / 2155）

开源包 gamedata 同时提供 Linux 符号与 Windows 字节签名，**Windows 签名兼容 2243 与 2155 版 `server.dll`**：

- 14 个 Windows 签名均已在 2243 与 2155 `server.dll` 中分别做唯一匹配校验；
- 版本相关的成员偏移（`CBasePlayer::SetViewEntity`、`CTerrorPlayer::InputCancelCurrentScene`）使用通配符，其余特征保持固定；
- `CBasePlayer::ShowViewModel` 在 Windows 2243/2155 中都被内联，没有独立函数入口：Linux 通过符号调用 `ShowViewModel`；Windows 在相机结束时按视图模型对象虚函数恢复。

Windows 视图模型布局由插件运行时识别：

| 版本 | viewmodel 对象 | 可见标志 | 对象 vtable 相对 `SetViewEntity` |
|---|---|---|---|
| 2243 | `player+0x1a44` | `player+0x1acc` | `+0x4B2DF4` |
| 2155 | `player+0x1a64` | `player+0x1aec` | `+0x497708` |

若两套布局都未识别，插件会跳过回退并记录调试日志，避免按错误偏移调用。Windows 签名只匹配 2243/2155；其他游戏版本更新后需要重新生成。Linux 服务端与 Windows 客户端（2243）已实测通过；2155 适配经静态签名匹配与布局校验，Windows 2155 服务端尚未单独实机测试。

测试环境要求：

- SourceMod 1.11+（推荐 1.12）+ DHooks + Left4DHooks；
- `sm exts list` 中存在 `dhooks`；
- 若 gamedata 加载失败，检查 `left4dead2/addons/sourcemod/logs/errors_*.log`。

---

## 七、复测要点

1. **saltwell_3_d，8 人 / 超过 8 人团灭重启**：
   - 所有未占槽生还者应有 `站位借用角色` 日志；
   - `ForceSurvivorPositions 显示名映射（对位）` 应覆盖每个 L4D1/额外副本；
   - 开局不再直接进彩蛋。
2. **8 角色混合队**：
   - 原生 L4D2 占槽、L4D1 镜像；`FindEntityByName`、传送、镜头、站位按对位生效；
   - `!nick` 等同帧重入只截断本帧，下一帧恢复。
3. **相机开关**：
   - `l4d2_slotmirror_camera 0`：站位/传送镜像仍生效，反向相机逻辑不参与；开场同角色共用站位的相机补绑仍会执行；
   - `l4d2_slotmirror_camera 1`：对位者跟随相机演出，结束后视角/控制/视图模型正常。
   - `l4d2_slotmirror_dual_targets 0`：开场相机补绑和非开场反向相机都不参与；
   - `l4d2_slotmirror_borrow_positions 0`：开场相机补绑关闭；非开场反向 `!role` 相机仍由 `camera` 控制。
4. **站位借用开关**：
   - `l4d2_slotmirror_borrow_positions 0`：关闭借用，检查是否回退到旧表现（可能重新落入无名备用位）。
5. **纯 L4D2 / 纯 L4D1 队**：
   - 没有跨代对位时插件不改变地图原生行为。

---

## 更新摘要

- **1.2.18**：适配 Windows 2155：gamedata 的 Windows 签名改为 2243/2155 通用（`SetViewEntity`、`InputCancelCurrentScene` 偏移通配并补足特征，两版均唯一匹配）；Windows 视图模型回退新增 2243/2155 布局识别（2243 `+0x1a44/+0x1acc`，2155 `+0x1a64/+0x1aec`），避免 2155 误用 2243 偏移。
- **1.2.17**：收尾审计：移除未使用的 `g_iCameraPendingExtra` 与重复的 `g_iCameraExtraPlayer`，修正相机/交接/清理等过期注释；补齐 cvar 门控——开场补绑跟随 `dual_targets` + `borrow_positions`（含交接与下一帧应用），反向相机会话跟随 `dual_targets` + `camera`（含 `SetViewEntity` 保持、下一帧应用、断开/实体销毁兜底）；开场窗口内的 `!role` 相机不再落入反向路径；关闭开关时先移除插件观看者并取消 pending，再放行原生 Enable（避免误重置新目标）；总开关关闭、开场结束回调和插件卸载也会释放观看者与控制锁。
- **1.2.16**：修正开场结束清理日志的重复计数：按实际被恢复的观看者计数、槽位/已知相机去重，已清理完的兜底不再打印。
- **1.2.15**：非开场反向 `!role` 相机加入主人/客人会话：主人=地图角色方当前存活、客人=对位方当前存活；客人/主人闲置接管按当前队伍重解析；`Disable` 后一帧无 `Enable` 才结束；主人断开/被踢时提升客人为主人或安全关闭相机；`OnEntityDestroyed` 清理被销毁相机/主人实体；开场相机增加“原主人仍在原站位则不被客人抢走”的粘性，并在主人断开时提升客人/安全结束。
- **1.2.14**：开场相机状态机重做：以 `m_positionEntity` 站位分组代替过期角色数组；交接时保留相机站位角色、按引擎新目标切换并下一帧按站位重算；接入 `L4D_OnFinishIntro` / `L4D_OnReleaseSurvivorPositions` 真正结束事件；结束时扫描所有相机观看者并逐个恢复；交接瞬间加控制锁并在真正结束时统一解锁，修复玩家卡相机与瞬间可攻击问题；新增兜底清理定时器（带代次防跨地图）。
- **1.2.13**：修复玩家闲置/接管时 `SurvivorReplacement::Restore` 的临时 `Disable→Enable` 被误判为开场结束的问题：挂起清理、同帧接管目标并保留额外观看者；修复 `Hook_SetViewEntity_Pre` 对 `NULL` 参数调用 `DHookGetParam` 抛出的 `Trying to get value for null pointer` 异常，空视角改为重定向回相机；补充断线清理。
- **1.2.12**：开场镜头同角色共享相机补绑扩展到 L4D1/L4D2 全部朝向：覆盖 `SetViewControl` 空目标 Enable 与直接 `!role` Enable，并支持同角色 2 人以上共用同一台 `point_viewcontrol_survivor`；相机目标优先给同角色人类玩家（无人类时给槽位 owner），其余同角色生还者作为额外观看者，由插件管理 `SetViewEntity` 与 `Disable` 清理。该补绑不受 `l4d2_slotmirror_camera` 开关限制。
- **1.2.11**：修复 L4D1 开场同角色共用站位时只有最后一名生还者进入相机的问题（1.2.12 扩展为双世代通用）。
- **1.2.10**：地图世代改由插件自己的 `CTerrorGameRules::GetMissionInfo` + `KeyValues::GetInt` SDKCall 读取，不再调用 Left4DHooks 的 `L4D2_GetSurvivorSetMap`，彻底规避其 `GetMissionInfo address not available` 异常；需同步更新 gamedata。
- **1.2.9**：`L4D2_GetSurvivorSetMap` 改为等待 `L4D_HasMapStarted` 就绪后再读取，避免 Left4DHooks 地址未就绪时抛异常；新增 `OnMapEnd` 清理运行态，避免换图时残留计时器或相机状态操作旧实体。
- **1.2.8**：调整 `batch_fill` 描述并明确“非必要不建议开启”；README 补充早期无名站位清理误判 `SurvivorName`/`targetname` 的教训。
- **1.2.7**：移除旧的已弃用 cvar 注册与配置项。
- **1.2.6**：插件正式更名为“一代与二代的角色槽位镜像处理”；补充 `batch_fill` 与对位镜像的区别说明。
- **1.2.5**：新增 `l4d2_slotmirror_camera` 单独控制相机逻辑；移除已废弃的终局阶段钩子和 `OnFinaleEscapeStart` 签名，清理旧注释；补全 Windows 2243 gamedata 签名与视图模型恢复回退。
- **1.2.4**：新增 `l4d2_slotmirror_borrow_positions`；所有未占槽/超过 8 人的对位者与副本统一借用命名站位。
- **1.2.3**：选择器同帧重入截断改为仅当前帧，下一帧恢复，避免吞掉后续阶段。
- **1.2.2**：纯原生槽位放行；无对位伙伴不镜像/不批次；`batch_fill` 默认关闭；Cancel 同帧快速抑制。
- **1.2.1**：相机对位观看、闲置接管保持与结束恢复。

---

## 视频演示

[Bilibili 视频演示](https://www.bilibili.com/video/BV1TMC2ziEvb/)
