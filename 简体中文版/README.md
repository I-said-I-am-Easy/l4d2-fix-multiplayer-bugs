# 求生之路 2 多生还者 BUG 修复

修复 Left 4 Dead 2 在多生还者、同角色、克隆人环境下出现的一系列服务端 BUG 的 SourceMod 插件合集。

[返回项目首页](../README.md) · [English](../English/)

## 最近更新 — 2027-01-01（阵营管理 v1.0.24 · rygive v1.2.10 · 生还者闲置管理 v1.1 · 阻止引擎自动闲置 v2.0.3）

`阵营管理` 更新至 **v1.0.24**，`rygive` 更新至 **v1.2.10**，`生还者闲置管理` 更新至 **v1.1**；旧版 Block-Auto-Idle 已替换为兼容性大重构后的 **阻止引擎自动闲置 v2.0.3**，新版只拦截引擎自动闲置，不再导出任何 `BlockAutoIdle_*` native 接口。

- **修复换图空图 Nav 校验超时（v1.0.24）：** 地图启动后超过 3 秒仍无存活生还者时，起点 Nav 校验保持未判定，等首个玩家/Bot 出现后才开始最多 3 秒的等待（与 `xiaolinRM_aifortify` 一致），不再从地图启动时间起算超时并提前解除老玩家限制。
- **移除旧版 Block Auto Idle native 依赖（v1.0.23 / v1.2.10）：** 两个插件均删除 `native BlockAutoIdle_AllowOnce`、`MarkNativeAsOptional`、`GetFeatureStatus` 检查与 `AllowOnce` 调用；插件主动闲置只走直接 `L4D_GoAwayFromKeyboard`（或命令回退）。旧版 Block-Auto-Idle 插件目录已移除并替换为新版；如果服务器仍装有外部的旧拦截版，请更新或停用，否则插件主动闲置仍可能被它拦截。
- **阻止引擎自动闲置 v2.0.3 兼容性大重构：** 从旧版“全量拦截 + `BlockAutoIdle_AllowOnce` 放行接口”改为只拦截引擎自动来源（挂机 / 复活 1 秒 / 过图 5 秒分项开关）、Input 手动配额、默认放行直接 GoAway 与非引擎计时器，并且不再提供 native API；旧工作区文件均以 `_old` 归档，新版附统一格式 cfg。详见[阻止引擎自动闲置 README](<阻止引擎自动闲置/README.md>)。
- **生还者闲置管理 v1.1：** `All_round_go_away` 新增 `-1` 选项，表示手动闲置完全交给原版引擎处理，插件不拦截、不延迟、不写计时器，也不做动画/禁用处理。
- **移除原版 AFK 锁定（v1.0.22）：** 不再 `FindConVar` / Hook / 读写 / 剥离 `FCVAR_NOTIFY` / 强制归零 / 卸载还原原版 `director_afk_timeout`；`All_round_director_afk_timeout` 只控制本插件 `Timer_AfkCheck`。原版是否启用及阈值完全由服务器/游戏配置决定；两者同时启用时各自按自身逻辑运行。升级后若旧版曾把原版锁成 0，需重启服务器或在 cfg 中显式设置所需值。
- **本地服务器 coop 为空 / SteamID 抓取（v1.0.21）：** `info_changelevel` 有效时不再因 `coop=0` 降级换图，`changelevel` 阶段用 `unify` 兜底记录；Steam2 严格校验失败后用 `validate=false` 再试并过滤 `PENDING/LAN/BOT`；客户端仍连接但瞬时 `IsClientInGame=false` 时回退缓存标识符；新增 `[Auth]`/`[断开]`/`[Unify]` 抓取汇总诊断（`All_round_debug_log 1`）。本地 listen server 主机退出/回大厅或 `auth=STEAM_ID_LAN/PENDING` 时建议改用 IP 匹配或专用服务器。
- **持久化文件清理（v1.0.20）：** 移除仅服务器首次加载（`late=false`）才删除 `All_round_team_restore.txt` 的限制；只要 `OnPluginStart` 执行（服务器启动装载、地图运行中热重载/延迟加载）就删除残留文件，避免上一生命周期旧记录被当成本轮老玩家。正常过关/换图不重新执行 `OnPluginStart`，仍由下一张地图 `OnMapStart` 读取并删除，老玩家恢复不受影响。
- **BUG（v1.0.19）：** `All_round_old_process_calm_time=45` 时老玩家尚未连接完成，多个生还者 / 人机先后离开会被全局传送频率误判为坏起点，随后只停止拦截离开、却仍保持老玩家限制，导致 `go_away_from_keyboard`、`jointeam`、`sm_join*` 等被禁用；`warp_to_start_area` 还可能把生还者传到只有 `PLAYER_START` 的 NavArea，造成高频重复传送。
- **新方法（v1.0.19）：** 直接按 NavArea 的 `SPAWN_CHECKPOINT` / `PLAYER_START` 属性校验起点，优先缓存 `PLAYER_START + CHECKPOINT` 初始安全区；离开时直接 `TeleportEntity` 到该 NavArea 中心（速度清零）；起点无效或引擎确认生还者已离开时立即解除全部老玩家限制；旧的频率兜底与 `warp_to_start_area` 传送已完整移除。

详细说明：[阵营管理 README](<阵营管理/README.md>)

## 之前更新 — 2026-12-30（生还者角色身份管理 v1.1.4）

`1_生还者角色身份管理` 更新至 **v1.1.4**，旧 v1.1.2 目录已归档到 `旧版本/`。

- **jointeam 3 拒绝身份泄漏：** 一些服务器提供死亡时一键接管 Bot 的指令，玩家在控制台输入 `jointeam 3; say /一键接管的cmd` 时，接管 Bot 会带入原死亡生还者的角色/模型；现于 `HandleCommand_JoinTeam` Post 结束本次临时记录，并让接管交接上下文优先。
- **Windows direct-join 标志清理：** direct-join pending 标志现于 Linux/Windows 下一帧清理，并在 team2 请求未真正进入生还者队时由 Post 立即清除。

详细说明：[1_生还者角色身份管理(v1.1.4) README](<1_生还者角色身份管理(v1.1.4)/README.md>) · 旧版本：[旧版本/](旧版本/) · 上一次多插件更新（2026-12-29）：[README_更新_2026-12-29.md](README_更新_2026-12-29.md)

## 更早更新

### v1.0.2 — 2026-12-29 多插件更新（PR #2~#6）

本次更新整合 PR #2~#6 的修复（贡献者：`fantasylidong` / `morzlee`），已实机测试通过。旧版本完整保留在 `旧版本/` 目录中；旧版本和新版本的插件目录都在最外层标有各自版本号。

- `1_管理引擎角色索引池（一代／二代），并向其它插件提供查询接口(v1.0.2)`：修正静态函数 Detour 调用约定为 `CallConv_CDECL`；`OnMapEnd` 清除地图就绪标志，避免下一张图预缓存继承上一张图的强制 `2`；setleast native 改为可选并注册插件库；v1.0.1 电锯性能修复保留。
- `1_整理场上的生还者角色(v1.0.1)`：`modelIndex` 越界检查、`SetEntityModel` 前补预缓存。
- `1_生还者角色身份管理(v1.1.2)`：修复空/感染者回退模型；Linux direct-join 残留标志下一帧清理。
- `1_生还者角色身份选择(v1.0.1)`：标准模型路径安全校验、索引边界、预缓存、map-ready 防护。
- `3_管理团灭重启时的装备和角色状态（专用于克隆人、玩家中途更换扮演角色的场景）(v1.0.1)`：换图清理指针缓存、运行中关闭保护、感染者模型过滤。
- `修复救援无法开启（Harry）(v1.0.1)`：换图清理缓存的 `CNavArea*`，延迟恢复增加地图 generation 校验。

完整说明：[README_更新_2026-12-29.md](README_更新_2026-12-29.md) · [English update notes](../English/README_Update_2026-12-29.md) · 旧版本：[旧版本/](旧版本/)

### v1.0.1 — 电锯持续攻击卡顿（`l4d2_survivor_set_manager`）

**现象：** 按住电锯左键持续攻击约 2 秒后，服务器 CPU 占用明显飙升；松开左键后立刻恢复。场上没有感染者或攻击目标时也会出现，与电锯攻击间隔无关。

**原因：** 游戏引擎的 `CChainsaw` 在进入 ACTIVE 状态 2 秒后，会每帧重试 `ChainsawUsed` 语音。每次语音都会通过 `CTerrorPlayer::ModifyOrAppendCriteria` 收集响应条件，并反复调用 `CTerrorGameRules::FastGetSurvivorSet`。v1.0.0 的 `l4d2_survivor_set_manager` 钩子每次被调用都会执行 `ReadMissionSet()`，其中包含 `GetMissionInfo` / `KeyValues::GetInt` 两次 SDKCall，导致频繁读取 mission 并拖高 CPU。（vprof 采样：56,003 次调用，83 秒样本中 detour 自身耗时约 13.6 秒。）

**修复：** 缓存地图 mission 的原始 `survivor_set` 值与当前生效索引池；在换图（`OnMapEnd` / `OnMapStart` / `OnConfigsExecuted`）以及 `Identity_of_l4d2_in_l4d1_map` 变化时失效缓存。`FastGetSurvivorSet` 热路径只读取缓存，不再执行 SDKCall 或 mission 读取。

**功能影响：** 纯性能修复，不改变原有功能。公共 native/forward、cvar、配置路径、索引池规则以及生还者身份/选角等功能均未改动；客户端无需更新。理论上，更新前后的功能表现完全一致。唯一理论差异是：如果在一张地图中途直接修改 mission 的 `survivor_set` 值，需要等换图或重载插件才会生效；正常游戏中不会发生这种情况。

## 插件列表

| 插件 | 作用 |
|---|---|
| [1_管理引擎角色索引池（一代／二代），并向其它插件提供查询接口(v1.0.2)](<1_管理引擎角色索引池（一代／二代），并向其它插件提供查询接口(v1.0.2)/>) | 管理 `survivor_set` 和角色索引池，向其它插件提供 native。 |
| [1_整理场上的生还者角色(v1.0.1)](<1_整理场上的生还者角色(v1.0.1)/>) | 提供 `sm_setleast` 和 `L4D2_SetLeast_*`，尽量保持生还者角色不重复。 |
| [1_生还者角色身份管理(v1.1.4)](<1_生还者角色身份管理(v1.1.4)/>) | 在出生期保持生还者身份与模型，并处理接管、电击复活、团灭重启、jointeam 3 拒绝等场景。 |
| [1_生还者角色身份选择(v1.0.1)](<1_生还者角色身份选择(v1.0.1)/>) | 通过 `sm_csm` 让玩家选择生还者角色。 |
| [2_修复电击器复活时按角色索引选错生还者的问题](<2_修复电击器复活时按角色索引选错生还者的问题/>) | 修复电击器复活选错角色，并转发尸体事件。 |
| [2_删除签名复活的生还者尸体模型](<2_删除签名复活的生还者尸体模型/>) | 清理电击器/签名复活后残留的生还者尸体模型。 |
| [3_管理团灭重启时的装备和角色状态（专用于克隆人、玩家中途更换扮演角色的场景）(v1.0.1)](<3_管理团灭重启时的装备和角色状态（专用于克隆人、玩家中途更换扮演角色的场景）(v1.0.1)/>) | 团灭重启后恢复装备和角色状态。 |
| [3_功能类扩展(sourcescramble.ext)(v0.7.1.4)](<3_功能类扩展(sourcescramble.ext)(v0.7.1.4)/>) | Source Scramble 扩展和管理器，用于加载汇编补丁。 |
| [4_actions拓展](<4_actions拓展/>) | Actions 扩展，Witch 目标修复所需；包含 3.9.2 / 4.0.1 的部署文件和源码。 |
| [4_修复多角色情况下Witch的目标异常](<4_修复多角色情况下Witch的目标异常/>) | 修复多个生还者角色重复时 Witch 的目标选择异常。 |
| [修复有相同的幸存者角色时牛撞不动的问题](<修复有相同的幸存者角色时牛撞不动的问题/>) | 修复同角色多人时 Charger 撞不倒目标的问题。 |
| [混合角色镜像处理](<混合角色镜像处理/>) | 按对位关系处理混合角色的查找/显示名与多生还者相机镜像（基于 Forgetest 的 `l4d2_fix_character_mixed`）。 |
| [生还者闲置管理（使用cvar切换强制闲置和禁用闲置）](<生还者闲置管理（使用cvar切换强制闲置和禁用闲置）/>) | 管理闲置/接管延迟和自由视角；`All_round_go_away -1` 将手动闲置交给原版引擎。 |
| [阻止引擎自动闲置](<阻止引擎自动闲置/>) | 只拦截引擎自动闲置（挂机 / 复活 1 秒 / 过图 5 秒，分项开关）；默认放行其它插件直接强制闲置；不提供 `BlockAutoIdle_*` native 接口。 |
| [阵营管理](<阵营管理/>) | 阵营分配、人数上限、老玩家恢复与 Nav 安全区限制/传送、首次进服旁观视角、开局生还者 Bot 补建、AFK 管理和装备分配。 |
| [修复连接更快的新玩家抢掉占位bot的问题](<修复连接更快的新玩家抢掉占位bot的问题/>) | 修复快速连接的新玩家抢走过渡占位 Bot。 |
| [修复同角色闲置变旁观者（小燐RM）](<修复同角色闲置变旁观者（小燐RM）/>) | 修复同角色闲置玩家被错误变为旁观者。 |
| [修复kickid命令误踢生还者或感染者阵营（小燐RM）](<修复kickid命令误踢生还者或感染者阵营（小燐RM）/>) | 阻止 `InputKill` 误删生还者或感染者玩家。 |
| [修复救援无法开启（Harry）(v1.0.1)](<修复救援无法开启（Harry）(v1.0.1)/>) | 修复救援/终局无法正常开始。 |
| [修复 cfg 文件中无法执行的非 ASCII 字符](<修复 cfg 文件中无法执行的非 ASCII 字符/>) | 修复包含非 ASCII 字符的 cfg 行无法执行。 |
| [投票执行cfg+原生投票函数库（0.5）](<投票执行cfg+原生投票函数库（0.5）/>) | 基于 cfg 的投票执行和原生投票函数库示例。 |
| [rygive](<rygive/>) | 管理员发放/物品菜单；电锯纳入近战列表、挂边生还者优先传到站立位置、备弹物品直接补满备弹；修复灵魂态感染者切生还者时冒出 AI 特感的问题。 |

> 以 `1_` 开头的插件为同组插件：建议和其他 `1_` 的插件一起装载。
>
> 以 `2_` 开头的插件为同组插件：建议和其他 `2_` 的插件一起装载。

> 旧版本完整保留在 [`旧版本/`](旧版本/)，目录名带旧版本号：包括生还者角色身份管理 v1.1.2，以及 v1.0.2 更新涉及的六个插件；更新后的目录名带新版本号。v1.0.2 完整更新内容见 [README_更新_2026-12-29.md](README_更新_2026-12-29.md)。

## 安装

每个插件目录都是独立结构，把其中的 `left4dead2` 合并到服务器根目录即可。依赖和加载顺序见各插件自己的 `README.md`。

使用自定义生还者模型？请确保模型在换图阶段完成预缓存；详见[首页的自定义模型说明](../README.md#custom-survivor-models-and-precaching)以及 `1_生还者角色身份管理` / `1_整理场上的生还者角色` 的 README。

SourceMod 插件组件按 GPLv3 兼容衍生作品处理；单独许可的组件见 THIRD_PARTY_NOTICES.md。

## License

This repository is licensed under **GPL-3.0-or-later**. Third-party components remain under their original licenses; see [THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md).
