# [L4D2] 生还者角色身份管理

> **硬依赖（1_ 组）**：本插件必须与同组另外三个插件一起安装，否则不会运行或会报 `Native not found`。  
> 原因：需要`l4d2_survivor_set_manager` 提供 `L4D2_SurvivorSet_GetEffective()` 等当前地图真正的角色索引池的 native；`l4d2_survivor_identity_setleast` 提供 `L4D2_SetLeast_Run()` / `L4D2_SetLeast_IsAvailable()`，二者互为硬依赖；`l4d2_survivor_identity_manager` 与 `All_round_survivor_identity_select` 都依赖这些 native。编译还依赖同组提供的 `l4d2_survivor_set.inc`。

## 其他多角色开源插件的问题

`l4d_survivor_identity_fix` 和 `survivor_chat_select` 都是在生还者角色生成后下一帧修改身份，这将导致一系列问题：

1. 模型写入导致动画消失（例如电击器复活和被特殊感染者控制时闲置）。
2. 少数情况下，索引 4-7 的生还者无法脱离相机状态（例如 c7m1）。
3. 玩家从生还者房间复活时，生还者会发出身份修改前的语音。
4. 在接管新生还者的身份时，为了排除玩家闲置接管的情况，`survivor_chat_select` 采用闲置时标记跳过的方法；但因未知原因，玩家闲置接管速度很快时，标记就会来不及打上，导致闲置接管后出现的生还者被当成新生还者修改身份。


## 控制台变量

| cvar | 默认值 | 说明 |
|---|---|---|
| `l4d2_survivor_identity_manager_enabled` | `1` | 插件总开关 |
| `l4d2_survivor_identity_manager_debug` | `0` | 调试日志（0：关闭；1：开启） |

> 总开关从 `0` 改回 `1` 时会重置身份运行状态（作用域栈、排队标记、引擎身份标志），避免关闭期间残留状态导致后续闲置接管的 Bot 不再补身份和模型。

## 1. 插件定位

出生前注入生还者身份，保证：

- 角色与模型在出生前确定；
- 出生后不重写模型，避免动画状态机重建；
- 玩家闲置、接管 Bot、jointeam 3、救援柜、电击器、rygive 复活、团灭重启、换图过渡都能保持身份；
- Windows 下由 `All_round_team_manager` 补建的 fake client 也能正常分配角色；
- Windows 玩家直接加入生还者时，也能正常分配身份；
- Bot 名字随最终角色同步，避免出现多个 Ellis 或 `(2)Ellis` 实际是 Coach 的情况；
- 真正的新生还者仍按“重复次数最少”分配角色。

编译：

```text
Windows: 0 警告
Linux:   0 警告
```

---

## 2. 文件

```text
l4d2_survivor_identity_manager.sp
gamedata/l4d2_survivor_identity_manager.txt
l4d2_survivor_identity_manager.smx
```

部署：

```text
left4dead2/addons/sourcemod/plugins/l4d2_survivor_identity_manager.smx
left4dead2/addons/sourcemod/gamedata/l4d2_survivor_identity_manager.txt
```

测试前停用：

```text
l4d2_survivor_identity_manager
l4d2_survivor_identity_core
```

---

## 3. 身份写入点

正常出生路径的身份决定在：

```text
CTerrorPlayer::SetCharacter Pre
```

完成；出生后模型由：

```text
CTerrorPlayer::SetCharacter Post
```

按已确定的角色补齐。

Windows 有一个例外：

```text
All_round_team_manager 的 NextBotCreatePlayerBot fake client
→ 直接走 CCSPlayer::ChangeTeam
→ 不经过身份管理器可处理的 SetCharacter 新生还者流程
```

因此额外挂：

```text
CCSPlayer::ChangeTeam Pre
```

并在下一帧检查：

```text
没有 g_iNewChar
且没有进入过 SetCharacter
→ 按 LeastCharFor 补一次角色与标准模型
```

已经由 `SetCharacter` 处理过的玩家接管、闲置承接、Linux 正常出生、
过渡/ptr 恢复都会跳过，不会被这个兜底覆盖。

---

## 4. 跳过新生还者身份修改的场景

### 4.1 换图/过关过渡

进入：

```text
InfoChangelevel::ChangeLevelNow Post
    → g_bPendingTransition = true

新地图 OnMapStart
    → g_bInTransition = g_bPendingTransition
    → 第一名玩家出生前就已生效
```

补充确认：

```text
CreateInfoTransitioningPlayers Post
RestoreTransitionedSurvivorBots Pre
    → IsInTransition() == true 时确认进入
```

退出：

```text
FillRemainingSurvivorTeamSlotsWithBots Post
RestoreTransitionedSurvivorBots Post
```

行为：

- 过渡期间普通 `SetCharacter Pre` 跳过；
- 例外：ptr 恢复期间接管占位 Bot 时，接管身份优先，不跳过；
- 不按新生儿重新分配；
- 由引擎恢复过渡生还者身份与模型；
- 每条跳过都有日志。

关键日志：

```text
[IdentityManager] 过渡预标记：InfoChangelevel::ChangeLevelNow
[IdentityManager] 过渡进入：InfoChangelevel::ChangeLevelNow（跨图预标记）
[IdentityManager] 过渡期间出现生还者：ent=...，跳过身份修改
[IdentityManager] 过渡退出：RestoreTransitionedSurvivorBots
```

### 4.2 上一关 PlayerSaveData（ptr）恢复

进入：

```text
PlayerSaveData::Restore Pre
```

行为：

- 标记 `g_bSaveDataRestore[player]`；
- 取消此前可能已经做出的 `g_iNewChar`/pending/jointeam 记录；
- 普通 ptr 恢复时 `SetCharacter Pre` 跳过；
- 例外：ptr 恢复期间接管了占位 Bot 时，使用接管身份，不跳过；
- `SetCharacter Post` 在普通 ptr 恢复时也跳过，防止 Post 再用 `g_iNewChar` 兜底；
- 引擎按 ptr 的 character/ModelName 恢复。

日志：

```text
[IdentityManager] PlayerSaveData::Restore Pre：player=1 ptr=... 当前char=... ptr.char=... ptr.model=...
[IdentityManager] ptr 恢复中：ent=1 跳过新生还者身份修改
[IdentityManager] ptr 恢复中：ent=1 跳过 SetCharacter Post 身份/模型处理
[IdentityManager] PlayerSaveData::Restore Post：player=1 当前char=... 当前model=...
```

### 4.3 ptr 恢复期间接管占位 Bot

如果 ptr 恢复期间玩家接管了一个占位 Bot：

```text
TakeOverBot Pre
    → 记录被接管 Bot 的 character/model
```

`SetCharacter Pre` 优先使用接管身份，而不是直接跳过：

```text
[IdentityManager] ptr 恢复中接管 Bot：ent=... 保留接管身份=5(Zoey)
[IdentityManager] ptr 恢复中接管：ent=... 使用接管身份=5(Zoey)
```

**没有安装 `l4d2_transition_wrest_fix` 时特别注意：**

引擎会在 `RestoreTransitionedSurvivorBots` 内部才让进服玩家接管占位 Bot，
此时 `g_bInTransition` 仍为 true。如果先执行“过渡期间跳过”，
就会把已经记录的 `g_bPtrHandoff` 丢掉，玩家会退回引擎默认角色。

因此当前顺序是：

```text
先处理 g_bSaveDataRestore + g_bPtrHandoff
再处理 g_bInTransition
```

同时 `SetCharacter Post` 增加了接管身份的兜底写回，防止接管发生在最后一次
`SetCharacter` 之后。

这是为了避免：

```text
ptr 恢复把玩家变成默认 Nick
    → 占位 Bot 的 Zoey 身份丢失
```

### 4.4 小房间/救援柜

进入：

```text
CSurvivorRescue::InputRescue Pre
```

通过：

```text
CSurvivorRescue::GetSurvivor
```

取得目标生还者，保存其 character/model。

`SetCharacter Pre` 在 `InputRescue` 内使用保存身份。

日志：

```text
[IdentityManager] InputRescue Pre：rescueEnt=... target=... alive=0 char=...
[IdentityManager] 小房间救援柜：ent=... 保持身份=... 模型=...
[IdentityManager] InputRescue Post：...
```

退出时清理本次 pending。

### 4.5 rygive / RoundRespawn

进入：

```text
CTerrorPlayer::RoundRespawn Pre
```

保存当前 character/model。

`SetCharacter Pre` 在 RoundRespawn 内恢复保存身份。

日志：

```text
[IdentityManager] RoundRespawn Pre：ent=... 保存身份=...
[IdentityManager] RoundRespawn 保持身份：ent=... 身份=... 模型=...
[IdentityManager] RoundRespawn Post：ent=...
```

### 4.6 电击器

进入：

```text
CTerrorPlayer::OnRevivedByDefibrillator Pre
```

设置：

```text
g_bReviveSkip[client] = true
```

在本次 `SetCharacter` 中跳过身份修改。

日志：

```text
[IdentityManager] 除颤器复活：ent=...，跳过下一次身份修改
[IdentityManager] 复活期间：ent=...，跳过本次身份修改
```

### 4.7 普通倒地起身：不跳过

`CTerrorPlayer::OnRevived` 是倒地 → 被救起的状态切换，
不会重新生成玩家，也不会触发新的出生。

因此这里绝不能设置身份跳过：

```text
[IdentityManager] 普通复活：ent=... 无玩家生成，不设置身份跳过
```

之前设置 `g_bReviveSkip` 会污染下一次真正出生，已移除。

---

## 5. 真正的新生还者

只有在没有被上述上下文拦截时，才执行：

```text
DecideNewSurvivor
    → LeastCharFor
    → SetCharacter Pre 写入
```

规则：

- 当前 `survivor_set` 索引池；
- 统计场上重复次数；
- 优先最少重复角色；
- tie 按索引池顺序；
- 新生儿默认模型由 `DefaultModelForIndex` 补齐。

不再在新生儿路径预种默认 pending：
`SetCharacter Post` 会在需要时补默认模型，
避免留下无人消费的 pending。

---

## 6. pending 模型生命周期

pending 只服务一次交接/出生：

```text
jointeam 3
玩家/Bot 交接
小房间救援
RoundRespawn
```

清理点：

- `PopCtx` 交接结束；
- `RoundRespawn Post`；
- `InputRescue Post`；
- `PlayerSaveData::Restore` 取消；
- 过期清理（事件驱动，不使用定时器）。

日志：

```text
[IdentityManager] 上下文结束清理 pending：...
[IdentityManager] ptr 恢复清理 pending：...
[IdentityManager] 清理过期待注入模型：...
```

---

## 7. 本轮逆向结论

### 7.1 ptr 概念

`ptr` 是 `PlayerSaveData*`，
指向引擎保存的上一关生还者数据：

```text
character
ModelName
teamNumber
userID
上次武器/弹药
```

引擎在团灭重启/过渡时执行：

```text
PlayerSaveData::Restore(PlayerSaveData* this, CTerrorPlayer* player)
```

把 ptr 内的身份/装备写回玩家。

有 ptr 的玩家会触发额外恢复/生成；
没有 ptr 的额外生还者不会触发这条路径，
所以应正常走新生儿最少重复。

### 7.2 四条精确路径

| 场景 | 精确入口 |
|---|---|
| 换图过渡 | `InfoChangelevel::ChangeLevelNow` / `RestoreTransitionedSurvivorBots` |
| 上一关存档恢复 | `PlayerSaveData::Restore` |
| 小房间救援 | `CSurvivorRescue::InputRescue` |
| rygive / 回合重生 | `CTerrorPlayer::RoundRespawn` |
| 电击器 | `CTerrorPlayer::OnRevivedByDefibrillator` |
| 普通倒地起身 | `CTerrorPlayer::OnRevived`（不跳过） |
| 统一身份写入 | `CTerrorPlayer::SetCharacter` |

### 7.3 ptr 相同的情况

如果日志出现：

```text
PlayerSaveData::Restore Pre：player=4 ptr=247494432
PlayerSaveData::Restore Pre：player=5 ptr=247494432
```

说明两名玩家拿到同一个 ptr。

这不是 SetCharacter 逻辑能修复的；
需要看 ptr 内的 `character` / `ModelName`：

- 如果 `ptr.char` 本身就是错误角色，必须修正 ptr；
- 如果 `ptr.char` 正确但最终角色不同，说明还有后置写入路径。

### 7.4 两个 Francis

按最终决定：

```text
绝对不改变玩家身份
```

所以上一回合有两个 Francis，恢复后仍保持两个 Francis，
不在 ptr/RoundRespawn/SetCharacter 阶段做去重。

---

## 8. 已知注意事项

1. **不要在普通 `OnRevived` 设置跳过**，它没有玩家生成。
2. **不要在 ptr 恢复期间让 Post 兜底写 `g_iNewChar`**。
3. **ptr 恢复期间接管占位 Bot 时，接管身份优先于 ptr**。
4. **过渡期间普通 SetCharacter 跳过**；但 **ptr 恢复期间接管占位 Bot 是例外，接管身份优先**。
5. **不要用定时器自愈**；清理挂在精确事件和上下文结束点。
6. **模型只在出生前/上下文内写**，出生后不重写。

---


---

### 8.5 Windows 内联 ReplaceWithBot

Windows 的 `CTerrorPlayer::ChangeTeam` 没有调用 `ReplaceWithBot`，
而是把 `ReplaceWithBot` 的代码直接内联进 `ChangeTeam`。

因此 Windows 上仅 hook `ReplaceWithBot` 不会命中玩家闲置流程，
插件额外创建：

```text
CTerrorPlayer::ChangeTeam Pre
CTerrorPlayer::ChangeTeam Post
```

仅 Windows 创建，Linux 不创建。

行为：

- 玩家当前在生还者阵营；
- 目标队伍不是生还者；
- 没有 jointeam3 记录；
- 没有嵌套上下文；
- 记录当前 character/model，并推入交接栈。

日志：

```text
[IdentityManager] ChangeTeam(Windows): client=... team=... 身份=... → 新 bot 将使用该身份
```

2243 Windows 签名：

```text
\x55\x8B\xEC\x81\xEC\xA4\x03\x00\x00
```

---

### 8.6 Windows 签名

2243 gamedata 已补齐：

- `CTerrorPlayer::ChangeTeam`
- `CTerrorPlayer::ReplaceWithBot`
- `CTerrorPlayer::TakeOverBot`
- `CTerrorPlayer::HandleCommand_JoinTeam`
- `CSurvivorRescue::InputRescue`
- `CSurvivorRescue::GetSurvivor`
- `CTerrorPlayer::RoundRespawn`
- `CTerrorPlayer::OnRevived`
- `CTerrorPlayer::OnRevivedByDefibrillator`
- `PlayerSaveData::Restore`
- `InfoChangelevel::ChangeLevelNow`
- `CreateInfoTransitioningPlayers`
- `FillRemainingSurvivorTeamSlotsWithBots`
- `RestoreTransitionedSurvivorBots`
- `CDirectorMusicBanks::OnRoundStart`
- `CDirector::IsInTransition`
- `CTerrorGameRules::GetMissionInfo`
- `KeyValues::GetInt`
- `KeyValues::GetString`

`CSurvivorRescue::GetSurvivor` 在 Windows 上使用 SDKCall；
源码同时保留 `m_survivor` 网络属性回退。

---

## 9. 备份

当前版本：

```text
compiled/l4d2_survivor_identity_manager/功能齐全版本/
```

包含：

```text
l4d2_survivor_identity_manager.sp
l4d2_survivor_identity_manager.txt
l4d2_survivor_identity_manager.smx
README.md
```

## 翻译

left4dead2/addons/sourcemod/translations/l4d2_survivor_identity_manager.phrases.txt

支持简体中文（chi）、繁体中文（zho）、英文（en）、日文（jp）。

## 客户端限制与 `l4d2_survivor_identity_manager_setleast_l4d1_home`

- 客户端的地图仍然是 L4D1，这会导致索引变成 4-7 的 L4D1 角色不会在客户端的 Tab 栏中显示（因为 4-7 的索引本来是为 DLC1 守卫者阵营准备的，守卫者被阻止占用客户端的 Tab 显示）。
- 在 L4D1 地图，客户端的手臂模型只能是 L4D1 角色的模型；只有服务端修改了角色读取，客户端并不知道，这些都是客户端的限制，服务端插件无法解决。
- 同时有一些三方地图的脚本会使用角色索引做判据。例如魂斗罗会给索引为 0-3 的玩家分配技能；如果服务器修改了角色读取，本来给 L4D1 角色的技能就会给到 L4D2 角色。
- 因此 `l4d2_survivor_identity_manager_setleast_l4d1_home` 这项 cvar 要慎重：如果你比较在乎演出体验，不希望二代角色在一代地图占据掉一代角色的主场，可以在官方地图将 `l4d2_survivor_identity_manager_setleast_l4d1_home` 设置为 `1`；除此之外的情况，都不建议设置为 `0`。

## 视频演示

[Bilibili 视频演示](https://www.bilibili.com/video/BV1JWC2zxEmi/)
