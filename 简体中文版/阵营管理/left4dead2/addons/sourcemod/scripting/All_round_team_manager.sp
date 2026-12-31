/*
 * Copyright (C) 2026 l4d2_fix_multiplayer_bugs contributors
 * SPDX-License-Identifier: GPL-3.0-or-later
 * This file contains code derived from several third-party plugins.
 * See THIRD_PARTY_NOTICES.md for attribution and license status.
 */
// ====================================================================================================
// 插件名称：All_round_team_manager（阵营管理）
// 插件版本：1.0.21
// 功能模块一览：
//   1. 阵营人数控制 —— 生还者/感染者上限、服务器总人数上限、cvar 自动同步
//   2. 玩家指令系统 —— sm_away / sm_join / sm_join2 / sm_join3、sm_timer
//   3. Bot 生成管理 —— 整合自 bots，动态调整 Bot 数量、创建/复活/踢出 Bot
//   4. 装备分配系统 —— 整合自 bots，按槽位配置或平均装备质量分配武器，拦截游戏默认 GiveDefaultItems
//   5. 老玩家阵营保留与恢复 —— 换图/过关时记录玩家阵营，下一关自动恢复（支持 SteamID/IP 匹配）
//        总开关：All_round_auto_faction_enable（0=关闭整套自动阵营处理，完全交由游戏本身处理）
//        记录方式：All_round_old_player_match_mode（1=SteamID | 2=IP | 0=关闭记录）
//        处置上限：All_round_old_process_check_time（秒，默认 120；超时后结束老玩家处置）
//        解禁限制：All_round_old_process_calm_time（秒，默认 45；到点解禁阵营变更/闲置/离开安全区；
//                  若生还者已先离开安全区/起点不是有效安全区，则立即解禁，不再等待该时间）
//        处置规则：
//          【过关】引擎按上一关过渡信息自行恢复，插件不主动改阵营，只核对结果；
//                  生还者/闲置者保留原角色与 Bot，闲置者等其进入生还者后由插件自动闲置
//          【换图】引擎不恢复任何东西，由插件压到旁观者后按记录阵营重建
//   6. 新玩家自动阵营分配 —— All_round_automatic_faction：0=不分配 1=生还者优先 2=感染者优先 3=平衡
//   7. 首次进服旁观视角 —— 首次被放到旁观者的玩家按开场时序设置一次性 ROAMING 视角：
//        有存活生还者→跟随目标；无存活生还者→清除引擎强制观察状态后传送到生还者出生点；
//        普通闲置（2→1）不触发
//   8. AFK 自动移旁观 —— 独立 cvar All_round_director_afk_timeout，锁定 director_afk_timeout
//   9. AFK 自动踢出 —— 整合自 l4d2_kick_afk_player，非闲置玩家无操作超时踢出（管理员免疫/包括管理员）
//  10. jointeam 引擎拦截 —— 通过 CTerrorPlayer::ClientCommand 接管 jointeam 2，并统一处理恢复期禁用、人数上限、空闲 Bot 与标记轮换
//  11. 诊断命令 —— sm_collstate（始终输出）/ sm_afk_state（受 All_round_debug_log 控制）
//
// 提取来源：bots（生还者机器人管理和装备给予）、l4d2_kick_afk_player（踢出挂机玩家）
// 建议配合：control_zombies（或 All_round_control_zombies）（战役模式解锁对抗玩法，如果未装载该插件，非对抗模式请一定保持感染者玩家数为 0，否则只要有玩家扮演感染者，服务器就会崩溃！！）
// ====================================================================================================
#pragma semicolon 1          // 强制每条语句以分号结尾，避免语法歧义
#pragma newdecls required    // 强制使用新语法声明（如 int x 而非 decl x）

#include <sourcemod>
#include <colors>      // SourceMod 核心 API
#include <sdktools>       // SDKTools 扩展，提供 SDKCall、GameData、内存操作等
#include <left4dhooks>    // Left 4 Dead 2 专用扩展，提供闲置/接管等原生功能
#include <dhooks>         // DHooks 扩展，提供 DynamicDetour 和 MRESReturn 等动态钩子功能
// 可选依赖：[L4D2] Block Auto Idle 的放行接口。
// 不在源码中 include 它的 .inc，避免编译期硬依赖；
// 未安装该插件时由 AskPluginLoad2 标记为 optional，调用点跳过。
native void BlockAutoIdle_AllowOnce(int client);

// ==================== 插件信息 ====================
#define PLUGIN_NAME              "阵营管理"
#define PLUGIN_AUTHOR            "DeepSeek | Easy | DDRKhat, Marcus101RR, Merudo, Lux, Shadowysn, sorallll | 豆瓣酱な"
#define PLUGIN_DESCRIPTION       "阵营管理"
#define PLUGIN_VERSION           "1.0.21"
#define PLUGIN_URL               ""

// ==================== 常量定义 ====================
#define GAMEDATA                 "All_round_team_manager"    // gamedata 文件名（对应 addons/sourcemod/gamedata/All_round_team_manager.txt）
#define CVAR_FLAGS               FCVAR_NOTIFY                // ConVar 变更时通知所有玩家
#define TEAM_SURVIVOR            2                           // 生还者队伍编号
#define TEAM_INFECTED            3                           // 感染者队伍编号
#define TEAM_SPECTATOR           1                           // 旁观者队伍编号
#define TEAM_UNASSIGNED          0                           // 未分配队伍编号（引擎初始状态）
#define TEAM_IDLE                4                           // 闲置者阵营（附属在生还者Bot身上的闲置玩家）
#define GOAWAY_RETRY_INTERVAL    0.5                         // 闲置指令：等待玩家落到生还者队伍的重试间隔（秒）
#define GOAWAY_MAX_RETRY         20                          // 闲置指令：最多重试次数（0.5 × 20 = 10 秒）
#define NEW_ASSIGN_HINT_DURATION 10                          // 新玩家分配阶段：聊天/黑底“正在寻找生还者 Bot”提示持续时长（秒）
#define NEW_ASSIGN_FIRST_DELAY   1.0                         // 新玩家分配：执行 SpawnCheck 时场上一个生还者都没有 → 发现空闲 Bot 后延迟 1 秒再附属
#define OBSERVER_MODE_IN_EYE     4                           // OBS_MODE_IN_EYE（第一人称观察）
#define OBSERVER_MODE_CHASE      5                           // OBS_MODE_CHASE（跟随观察）
#define OBSERVER_MODE_ROAMING    6                           // OBS_MODE_ROAMING（自由飞行视角）

// ==================== Bot 恢复期的"休眠"机制 ====================
// 引擎正在按过渡信息恢复它自己那批 Bot 时（PrepRestoreBots() 为真），
// 插件一切"需要 Bot 才能继续"的流程都必须暂停：此时场上还没有属于各老玩家的 Bot，
// 继续执行只会空转或误判“分配失败”。
// 因此这些流程在闸门关闭期间“休眠”，按实际等待时长累计；超过上限后强制放行。
#define BOT_RESTORE_SLEEP_MAX_MS 30000    // 同一玩家累计休眠上限（毫秒）：防止引擎过渡状态异常时流程被永久卡住
#define BOT_RESTORE_SLEEP_RESET  2.0      // 离开休眠超过该秒数 → 视为新一轮等待，休眠累计清零

// ==================== 玩家标记位（老玩家处置模块 / 新玩家处置模块共用一套标记） ====================
// 老玩家
#define TAG_OLD_PROCESSED        (1 << 0)    // 老玩家处理完成
// 新玩家
#define TAG_TRIED_SURVIVOR       (1 << 1)    // 已尝试生还者分配
#define TAG_TRIED_INFECTED       (1 << 2)    // 已尝试感染者分配
#define TAG_ASSIGNED             (1 << 3)    // 成功分配

// ==================== 老玩家处置模块：状态 ====================
enum
{
    OLD_PHASE_OFF = 0,    // 老玩家处置模块已停用（新玩家处置模块正常工作）
    OLD_PHASE_WAIT,       // 老玩家处置中：每秒检查是否全部带"老玩家处理完成"标记，最多 Cvar_OldProcessCheckTime 秒
}

// ==================== 老玩家处置模块：该玩家是按哪种方式处置的 ====================
enum
{
    OLD_MODE_NONE = 0,
    OLD_MODE_SURVIVOR,    // 生还者：寻找空闲 Bot 并【自动接管】
    OLD_MODE_IDLE         // 闲置者：换图场景=找空闲 Bot 附属不自动接管；过关场景=不控制阵营，进生还者后自动闲置
}

// EnsureFreeSurvivorBot 的返回值（三态）
// 之所以要区分"补建了"与"本来就有"，是因为只有"刚补建出来"的 Bot
// 需要延迟后再接管 —— 刚创建的实体要留时间给引擎/客户端同步，
// 否则首个加入的客户端会渲染出黑白死亡覆盖层。已有 Bot 则直接接管即可。
enum
{
    BOT_ENSURE_NONE = 0,    // 场上没有可用的空闲 Bot（过渡恢复/过关老玩家处置阶段跳过，或创建失败）
    BOT_ENSURE_EXISTING,    // 本来就有空闲 Bot（无需延迟）
    BOT_ENSURE_SPAWNED      // 本次主动补建了 Bot（需要延迟后再接管）
}

// 判断玩家是否为闲置者（附属在生还者Bot身上）
// 闲置者特征：GetClientTeam=旁观者 + m_hObserverTarget指向Bot + 该Bot的m_humanSpectatorUserID指向当前玩家
// 使用 m_humanSpectatorUserID 判断，避免普通旁观者观战Bot被误判为闲置者
bool
    IsIdlePlayer(int client)
{
    if (!IsClientInGame(client) || IsFakeClient(client))
        return false;

    if (GetClientTeam(client) != TEAM_SPECTATOR)
        return false;

    int observerTarget = GetEntPropEnt(client, Prop_Send, "m_hObserverTarget");
    if (observerTarget > 0 && IsClientInGame(observerTarget) && IsFakeClient(observerTarget))
    {
        if (HasEntProp(observerTarget, Prop_Send, "m_humanSpectatorUserID"))
        {
            int spectatorUserID = GetEntProp(observerTarget, Prop_Send, "m_humanSpectatorUserID");
            if (spectatorUserID == GetClientUserId(client))
                return true;
        }
    }

    return false;
}

// 获取玩家的真实阵营（正确区分闲置者和旁观者）
int GetRealFaction(int client)
{
    if (IsIdlePlayer(client))
        return TEAM_IDLE;
    return GetEffectiveFaction(client);
}
#define RESTORE_FILE "addons/sourcemod/data/All_round_team_restore.txt"    // 老玩家持久化文件路径
#define MAX_SLOT     5                                                     // 武器槽位数量（0=主武器,1=副武器/近战,2=投掷物,3=医疗品,4=药品）

// ==================== 全局句柄 ====================
Handle    g_hBotsTimer;                                 // Bot 数量检查定时器句柄
Handle    g_hSDK_NextBotCreatePlayerBot_SurvivorBot;    // 创建生还者 Bot 的 SDKCall

// 与 All_round_survivor_identity_select 的 forward 互相调用已移除；
// 删除 Bot 后按 All_round_setleast 决定是否执行 sm_setleast，新增 Bot 不整理角色。
Handle    g_hSDK_CTerrorPlayer_RoundRespawn;         // 复活玩家的 SDKCall
Handle    g_hSDK_CDirector_IsInTransition;           // 检测导演系统是否处于关卡过渡的 SDKCall
Handle    g_hSDK_SurvivorBot_SetHumanSpectator;      // 设置人类旁观者附属到 Bot（SurvivorBot::SetHumanSpectator）
Handle    g_hSDK_SurvivorBot_ResetHumanSpectator;    // 解除人类旁观者附属（SurvivorBot::ResetHumanSpectator）
Handle    g_hSDK_CBasePlayer_SetObserverMode;        // 设置观察者模式（CBasePlayer::SetObserverMode）
Handle    g_hSDK_CBasePlayer_StartObserverMode;      // 进入旁观者模式（会设置 FSOLID_NOT_SOLID）
Handle    g_hSDK_CBasePlayer_StopObserverMode;       // 退出旁观模式（用于清除引擎 m_bForcedObserverMode 强制观察状态）
Handle    g_hSDK_CTerrorPlayer_TakeOverBot;          // 接管 Bot（CTerrorPlayer::TakeOverBot）

// ==================== 内存地址 ====================
Address   g_pDirector;                  // CDirector 全局实例地址
Address   g_pStatsCondition;            // RoundRespawn 函数中需要 Patch 的内存地址
Address   g_pSavedSurvivorBotsCount;    // 关卡过渡时保存的 Bot 数量地址

// ==================== 武器分配相关 ====================
ArrayList g_aMeleeScripts;    // 当前地图可用的近战武器脚本列表

// ==================== ConVar 枚举 ====================
// 自定义 CVar 枚举（统一管理，便于批量创建和缓存）
enum CvarId
{
    // ---- 核心阵营管理 ----
    Cvar_Cooldown,               // 命令共享冷却时间（float）
    Cvar_MaxInfected,            // 感染者阵营最多能有几名玩家（0=禁用 sm_join3）
    Cvar_MaxSurvivor,            // 生还者阵营真人玩家上限（jointeam/新玩家分配/服务器槽位）
    Cvar_SurvivorTarget,         // 场上生还者总数（真人+Bot），决定 survivor_limit 与 SpawnCheck
    Cvar_MaxSpectator,           // 额外的旁观者人数：直接叠加到服务器总玩家数上
    Cvar_MaxServerPlayers,       // 服务器允许的玩家总数上限（0=不限制）
    Cvar_AutoFaction,            // 新玩家处置模块的分配策略（0=不分配,1=生还者优先,2=感染者优先,3=平均）
    Cvar_AutoFactionEnable,      // 自动阵营处理总开关（1=启用；0=进服拦截/老玩家处置/新玩家分配均不运行，交由游戏本身处理）
    Cvar_OldProcessCheckTime,    // 老玩家处置阶段：超过此秒数仍未完成连接的玩家不再等待
    Cvar_OldProcessCalmTime,     // 老玩家处置阶段：达到此秒数后解禁阵营变更、闲置与离开安全区
    Cvar_OldPlayerMatchMode,     // 根据什么记录老玩家的阵营（1=steamId，2=IP，0=关闭）
                                 // ---- 装备分配 ----
    Cvar_GiveType,               // 装备分配依据（0=不给,1=按槽位设置,2=按存活者平均装备质量）
    Cvar_GiveTime,               // 何时给装备（0=每次出生,1=仅插件创建/复活时）
                                 // ---- AFK 自动移至旁观者 ----
    Cvar_AfkTimeoutOverride,     // All_round_director_afk_timeout（0=关闭功能并解除锁定）
    // ---- AFK 踢出系统 ----
    Cvar_KickAfk,                // All_round_afk_kick（0=禁用,1=管理员免疫,2=包括管理员）
    Cvar_KickAfkSwitch,          // All_round_afk_kick_switch（默认开关）
    Cvar_KickPlayerTime,         // All_round_afk_player_kick_time（普通玩家踢出时间，float）
    Cvar_KickAdminTime,          // All_round_afk_player_kick_time_admin（管理员踢出时间，float）

    // ---- 角色整理 ----
    Cvar_SetLeast,    // 是否在删除生还者时尽可能保证角色不重复

    // ---- 调试 ----
    Cvar_DebugLog,    // 是否输出调试日志（1=输出,0=关闭）
    Cvar_Max          // 枚举最大值
}

// ==================== ConVar 句柄与缓存 ====================
ConVar    g_hCvars[Cvar_Max];    // 所有自定义 CVar 句柄
int       g_iCvars[Cvar_Max];    // int 类型缓存值
float     g_fCvars[Cvar_Max];    // float 类型缓存值

// ---- 引擎 CVar（FindConVar 获取，不纳入枚举）----
ConVar    g_cSurLimit;             // 游戏原生的 survivor_limit，会被强制同步为生还者实际生效目标（number_of_players 与 target 取较大值）
ConVar    g_cAfkTimeout;           // director_afk_timeout cvar 句柄
ConVar    sv_maxplayers;           // 引擎 CVar：服务器最大玩家数
ConVar    sv_visiblemaxplayers;    // 引擎 CVar：服务器可见最大玩家数

// ==================== 卸载恢复：原始 CVar 状态 ====================
int       g_iSurLimitOriginalFlags;          // survivor_limit 原始 Flags
int       g_iSurLimitOriginalValue;          // survivor_limit 原始值
bool      g_bSurLimitBoundsSet;              // 是否已设置 survivor_limit 上限
int       g_iAfkTimeoutOriginal;             // director_afk_timeout 原始值
int       g_iAfkTimeoutOriginalFlags;        // director_afk_timeout 原始 Flags（卸载时恢复）
bool      g_bAfkTimeoutFound;                // 是否已找到 director_afk_timeout
bool      g_bAfkTimeoutValueSaved;           // 原始值是否已记录（只记录一次，避免把本插件写入的值当成"原始值"）
int       g_iSvMaxPlayersOriginal;           // sv_maxplayers 原始值
bool      g_bSvMaxPlayersFound;              // 是否已找到 sv_maxplayers
int       g_iSvVisibleMaxPlayersOriginal;    // sv_visiblemaxplayers 原始值
bool      g_bSvVisibleMaxPlayersFound;       // 是否已找到 sv_visiblemaxplayers

// ==================== 全局变量 ====================
int       RestartScenarioTimer;              // CDirector 中 RestartScenarioTimer 的偏移量，用于检测结局
int       g_iServerNowPlayers;               // 当前设定的服务器总玩家数（用于同步引擎 CVar）
int       m_hWeaponHandle;                   // 武器句柄偏移（m_knockdownTimer + 100）
int       m_iRestoreAmmo;                    // 恢复弹药偏移
int       m_restoreWeaponID;                 // 恢复武器 ID 偏移
int       m_hHiddenWeapon;                   // 隐藏武器偏移
float     g_fNextCmdTime[MAXPLAYERS + 1];    // 每个客户端的下一次允许执行命令的时间戳
bool      g_bLateLoad;                       // 是否为延迟加载（插件在地图运行中途加载）
bool      g_bRoundStart;                     // 当前是否处于回合进行中
bool      g_bLockInfectedCvar;               // 防止感染者 CVar 修正时触发递归回调的死锁标志
bool      g_bLockSurvivorCvar;               // 防止生还者 CVar 修正时触发递归回调的死锁标志
bool      g_bAutoTeamChange[MAXPLAYERS + 1];    // 标记自动队伍变更，防止 Event_PlayerTeam 递归处理
bool      g_bBlockedOnce[MAXPLAYERS + 1];       // 记录玩家是否已被拦截过自动分配阵营
bool      g_bDeferAssign[MAXPLAYERS + 1];       // 老玩家处置阶段内进服的新玩家：暂缓分配阵营
bool      g_bInitialSpectatorFlow[MAXPLAYERS + 1]; // 本次进服首次被放到 1 号旁观者：设置初始视角；进入生还者/感染者后即清零，普通闲置不走该标记
bool      g_bInitialSpectatorPending[MAXPLAYERS + 1]; // 首次进服旁观者：已排队等待开场解锁/下一帧执行一次性初始视角
bool      g_bClientFullyConnected[MAXPLAYERS + 1]; // 本次连接已收到 player_connect_full（此时引擎已完成开场锁定/未锁定判定）
bool      g_bInitialUnlockHookReady;            // CBasePlayer::UnlockPlayer Post 钩子是否可用（开场解冻后设置初始旁观视角）
bool      g_bStartupBotsHandled;                // 本图是否已完成"开局无生还者时补建 Bot"的处理（每图最多一次）
bool      g_bClientDisconnecting[MAXPLAYERS + 1];  // 正在断开：OnClientDisconnect 后引擎可能补发 ChangeTeam(0)，不能当新玩家处理
Handle    g_hHintTimer[MAXPLAYERS + 1];         // 旁观者提示重复定时器（每个客户端独立）
int       g_iHintCounter[MAXPLAYERS + 1];       // 提示次数计数器（达到上限后停止）

// ==================== 换图阵营保留系统 ====================
StringMap g_hOldPlayerTeams;                      // 老玩家记录：SteamID -> 上一关阵营（整局持续维护）
int       g_iTags[MAXPLAYERS + 1];                // 玩家标记位（TAG_* 组合），老玩家/新玩家两个处置模块共用
bool      g_bIsOldPlayer[MAXPLAYERS + 1];         // 该玩家是否为上一关记录的老玩家
int       g_iOldMode[MAXPLAYERS + 1];             // 老玩家处置方式（见 OLD_MODE_* 枚举）
int       g_iOldRecordedTeam[MAXPLAYERS + 1];     // 老玩家上一关记录的阵营（0=未知）
bool      g_bOldPlayerPending[MAXPLAYERS + 1];    // 老玩家已接手但尚未完成处置（等进服/ChangeTeam(0)/检查定时器重试）
int       g_iOldPendingTicks[MAXPLAYERS + 1];     // pending 状态下本轮等待秒数（达到 2 后由检查定时器再次尝试处置）
bool      g_bOldSearching[MAXPLAYERS + 1];        // 老玩家处置：正在搜寻空闲 Bot（每帧由 OnGameFrame 驱动）
bool      g_bOldPhaseCountdownStarted;              // 至少一名玩家完成连接后才开始读秒
float     g_fLastOldSearchHint[MAXPLAYERS + 1];     // 搜寻提示（SearchingBot）上次刷新时间（老玩家/新玩家共用）
float     g_fNewSearchHintUntil[MAXPLAYERS + 1];    // 新玩家分配提示持续到何时
// ---- 新玩家处置模块 ----
bool      g_bNewNoSurvivor[MAXPLAYERS + 1];    // 执行 SpawnCheck 时场上一个生还者都没有（第一个进服的人）
bool      g_bIsCampaignTransition;                    // 一次性标记：本张地图是“过关”结束（由 OnSavingEntities / FinalizePlayerTables 置位，OnMapStart 消费后清零）
char      g_sCachedIdentifier[MAXPLAYERS + 1][64];    // 缓存 SteamID/IP，避免关图时再访问引擎客户端
int       g_iCachedFaction[MAXPLAYERS + 1];           // 缓存阵营（含闲置 4；安全阶段刷新，事件触发时记录的可能是变更前阵营）
bool      g_bCachedValid[MAXPLAYERS + 1];             // 缓存是否有效

StringMap g_hCoopPlayers;              // 过关场景：L4D2_OnSavingEntities 时抓取的玩家表
StringMap g_hUnifyPlayers;             // 地图关闭前：最后一次抓取的玩家表
StringMap g_hVoteIdleSnapshot;         // 投票/引擎换图前记录的闲置者快照

bool      g_bUnifyFinalized;           // 本张地图的玩家表是否已经合并/落盘
bool      g_bMapTransition;            // 标记是否处于地图切换中（OnMapEnd到OnMapStart之间），用于区分被动断开与主动断开
bool      g_bRestoreSkipSpawnCheck;    // 本图场景标志：true=过关，false=换图；供 IsCampaignScenario() 判断（非全局 SpawnCheck 开关）

// ---- 起点安全区探测 ----
// 起点是否有效由 NavArea spawn 属性直接判定，并缓存传送目标：
//   - 优先缓存一个带 PLAYER_START + CHECKPOINT 的初始安全区作为传送目标；
//   - 地图没有该组合时，退而缓存出生时确认过的 SPAWN_CHECKPOINT 起点区；
//   - 起点无效/缺少 Nav 原生/等待超时 → 直接解除老玩家限制并放行。
bool      g_bStartAreaUnsafe;          // 本图起点被判定为"没有安全区"，不再拦截离开
int       g_iStartAreaNavState;        // Nav 预校验：0=未判定 1=起点有效 2=起点无效
Address   g_hStartSafeNavArea;         // 已校验的起点安全区传送目标
float     g_fStartAreaNavMapStart;     // Nav 预校验：OnMapStart 时的时刻
float     g_fStartAreaNavFirstAlive;   // Nav 预校验：首次看到存活生还者的时刻
float     g_fNextStartAreaNavCheck;    // Nav 预校验：下次允许检查的时刻（节流）
bool      g_bStartAreaGlobalNavChecked; // Nav 预校验：是否已扫描全图
bool      g_bStartAreaGlobalNavFound;   // Nav 预校验：全图是否存在 PLAYER_START+CHECKPOINT 初始安全区
bool      g_bHasAnySurvivorLeftSafeArea; // 每帧缓存的 L4D_HasAnySurvivorLeftSafeArea() 状态
bool      g_bSafeAreaStateReady;         // 首帧/换图后是否已完成状态采样（避免加载瞬间误提示）

// ---- 老玩家处置模块状态机 ----
int       g_iOldPhaseState;                       // OLD_PHASE_OFF / OLD_PHASE_WAIT
Handle    g_hOldPhaseTimer;                       // 每秒检查定时器
int       g_iOldPhaseTicks;                       // 检查已经持续了多少秒（上限 = Cvar_OldProcessCheckTime）
int       g_iOldPlayerTotal;                      // 本图记录表中的老玩家总数（仅用于日志）
bool      g_bOldPhaseSeen;                        // 本图是否已经有老玩家进过服（区分"开服"与"全部离开"）
bool      g_bOldPhaseCalm;                        // 是否已解禁老玩家限制（calm_time 到点 / 生还者已离开安全区 / 起点无安全区）
bool      g_bOldPhaseDone;                        // 本图老玩家处置是否已经结束（结束后进服的玩家一律走新玩家处置模块）
bool      g_bNeedGoAway[MAXPLAYERS + 1];          // 该玩家加入生还者后需要执行 go_away_from_keyboard（闲置者恢复）
int       g_iGoAwayRetry[MAXPLAYERS + 1];         // 等待玩家落到生还者队伍以执行闲置指令的重试次数
int       g_iPendingBot[MAXPLAYERS + 1];          // 已锁定、等待延迟接管的 Bot（新玩家 1 秒 / 老玩家下一帧；0=无）
float     g_fLastBotSpawnTime[MAXPLAYERS + 1];    // 搜寻流程中主动补建 Bot 的节流时间戳
float     g_fBotSleepTotal[MAXPLAYERS + 1];       // Bot 恢复期：该玩家累计休眠秒数（见 ShouldDeferForBotRestore）
float     g_fBotSleepLast[MAXPLAYERS + 1];        // Bot 恢复期：上一次处于休眠的时刻（用于判断是否属于同一轮等待）
bool      g_bCommandsDisabled;                    // 老玩家限制期是否禁用 sm_away/sm_join/sm_join2/sm_join3 与 go_away_from_keyboard
bool      g_bSpawnCheckLocked;                     // 老玩家阶段结束后延迟 1 秒再解禁 SpawnCheck
Handle    g_hSpawnCheckUnlockTimer;                // 上述延迟的解禁定时器
bool      g_bInSpawnTime;                         // 是否正处于插件创建 Bot/复活玩家的过程中
bool      g_bGoAwayInProgress;                    // 正在执行 GoAwayFromKeyboard（用于放行引擎默认装备分配）
bool      g_bForcingGoAway[MAXPLAYERS + 1];       // 插件正在主动为该玩家执行 go_away_from_keyboard（放行两道拦截）
bool      g_bHasGoAwayNative;                     // Left4DHooks 是否提供 L4D_GoAwayFromKeyboard native
bool      g_bPluginShuttingDown;                  // 插件正在卸载中，定时器回调应立即退出

// 判断场上是否已有生还者（真人或 Bot），用于老玩家生还者/闲置者恢复
bool      HasAnySurvivor()
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && GetClientTeam(i) == TEAM_SURVIVOR)
            return true;
    }
    return false;
}

// ==================== AFK 自动移至旁观者 ====================
bool   g_bLockingAfkTimeout;                   // 防止 director_afk_timeout 回调递归的锁标志
float  g_fLastActiveTime[MAXPLAYERS + 1];      // 每个玩家最后活动时间戳
bool   g_bWasDead[MAXPLAYERS + 1];             // 上一秒是否处于"死亡生还者"状态（用于识别复活瞬间）
bool   g_bAfkAtDeath[MAXPLAYERS + 1];          // 死亡期间累计无操作已超阈值 → 复活时应改为闲置（复活瞬间 elapsed 会被视角切换重置，故在死亡期间预先打标记）
Handle g_hAfkCheckTimer;                       // AFK 检查重复定时器

// ==================== AFK 踢出系统（整合自 l4d2_kick_afk_player）====================
bool   g_bKickAfkTimerEnabled;                     // 是否启用自动踢出定时器
bool   g_bKickAfkInit;                             // 是否已初始化（防止 OnConfigsExecuted 重复执行）
int    g_iKickLookOnPlayer[MAXPLAYERS + 1];        // 玩家连续"无操作"秒数：任何操作都会清零
Handle g_hKickAfkTimer;                            // 无操作踢出检查定时器（全局，每秒一次）
bool   g_bAfkNoticeSent[MAXPLAYERS + 1];           // 本次挂机是否已播报过"即将被踢出"警告
bool   g_bAfkNoticeSpectator[MAXPLAYERS + 1];      // 播报警告时玩家是否处于旁观者阵营
float  g_fAfkHintSuppressUntil[MAXPLAYERS + 1];    // 在此之前不再刷新倒计时提示（玩家刚操作过）

// ==================== jointeam 引擎 Hook ====================
StringMap g_hJoinMarks[MAXPLAYERS + 1]; // 每个玩家对各生还者 Bot 的 attach 标记次数
Handle g_hDHClientCommand;       // CTerrorPlayer::ClientCommand 的引擎级 Detour
bool   g_bJoinTeamHookReady;     // 引擎 Hook 是否已创建
bool   g_bWindowsServer;         // 当前服务器是否 Windows（从 gamedata OS 读取）

#define JOIN_TEAM_VTABLE_WINDOWS 396
#define CCOMMAND_ARG0_OFFSET     0x408

// ==================== 武器分配枚举结构体 ====================
// 武器槽位配置：每个槽位的 CVar、允许的武器数量、允许的武器索引列表
enum struct Weapon
{
    ConVar Flags;
    int    Count;
    int    Allowed[20];
}
Weapon g_eWeapon[MAX_SLOT];

// ==================== 常量数组 ====================

static const char g_sWeaponName[MAX_SLOT][][] = {
    {//              slot 0(主武器)
      "weapon_smg",
     "weapon_smg_mp5",
     "weapon_smg_silenced",
     "weapon_pumpshotgun",
     "weapon_shotgun_chrome",
     "weapon_rifle",
     "weapon_rifle_desert",
     "weapon_rifle_ak47",
     "weapon_rifle_sg552",
     "weapon_autoshotgun",
     "weapon_shotgun_spas",
     "weapon_hunting_rifle",
     "weapon_sniper_military",
     "weapon_sniper_scout",
     "weapon_sniper_awp",
     "weapon_rifle_m60",
     "weapon_grenade_launcher"},
    { // slot 1(副武器)
      "weapon_pistol",
     "weapon_pistol_magnum",
     "weapon_chainsaw",
     "fireaxe",
     "frying_pan",
     "machete",
     "baseball_bat",
     "crowbar",
     "cricket_bat",
     "tonfa",
     "katana",
     "electric_guitar",
     "knife",
     "golfclub",
     "shovel",
     "pitchfork",
     "riotshield"             },
    { //           slot 2(投掷物)
      "weapon_molotov",
     "weapon_pipe_bomb",
     "weapon_vomitjar",
     "",
     "",
     "",
     "",
     "",
     "",
     "",
     "",
     "",
     "",
     "",
     "",
     "",
     ""                       },
    { //              slot 3(医疗品)
      "weapon_first_aid_kit",
     "weapon_defibrillator",
     "weapon_upgradepack_incendiary",
     "weapon_upgradepack_explosive",
     "",
     "",
     "",
     "",
     "",
     "",
     "",
     "",
     "",
     "",
     "",
     "",
     ""                       },
    { //              slot 4(药品)
      "weapon_pain_pills",
     "weapon_adrenaline",
     "",
     "",
     "",
     "",
     "",
     "",
     "",
     "",
     "",
     "",
     "",
     "",
     "",
     "",
     ""                       }
};
static const char g_sWeaponModels[][] = {
    "models/w_models/weapons/w_smg_uzi.mdl", "models/w_models/weapons/w_smg_mp5.mdl",
    "models/w_models/weapons/w_smg_a.mdl", "models/w_models/weapons/w_pumpshotgun_A.mdl",
    "models/w_models/weapons/w_shotgun.mdl", "models/w_models/weapons/w_rifle_m16a2.mdl",
    "models/w_models/weapons/w_desert_rifle.mdl", "models/w_models/weapons/w_rifle_ak47.mdl",
    "models/w_models/weapons/w_rifle_sg552.mdl", "models/w_models/weapons/w_autoshot_m4super.mdl",
    "models/w_models/weapons/w_shotgun_spas.mdl", "models/w_models/weapons/w_sniper_mini14.mdl",
    "models/w_models/weapons/w_sniper_military.mdl", "models/w_models/weapons/w_sniper_scout.mdl",
    "models/w_models/weapons/w_sniper_awp.mdl", "models/w_models/weapons/w_m60.mdl",
    "models/w_models/weapons/w_grenade_launcher.mdl", "models/w_models/weapons/w_pistol_a.mdl",
    "models/w_models/weapons/w_desert_eagle.mdl", "models/weapons/melee/w_chainsaw.mdl",
    "models/weapons/melee/v_fireaxe.mdl", "models/weapons/melee/w_fireaxe.mdl",
    "models/weapons/melee/v_frying_pan.mdl", "models/weapons/melee/w_frying_pan.mdl",
    "models/weapons/melee/v_machete.mdl", "models/weapons/melee/w_machete.mdl",
    "models/weapons/melee/v_bat.mdl", "models/weapons/melee/w_bat.mdl",
    "models/weapons/melee/v_crowbar.mdl", "models/weapons/melee/w_crowbar.mdl",
    "models/weapons/melee/v_cricket_bat.mdl", "models/weapons/melee/w_cricket_bat.mdl",
    "models/weapons/melee/v_tonfa.mdl", "models/weapons/melee/w_tonfa.mdl",
    "models/weapons/melee/v_katana.mdl", "models/weapons/melee/w_katana.mdl",
    "models/weapons/melee/v_electric_guitar.mdl", "models/weapons/melee/w_electric_guitar.mdl",
    "models/v_models/v_knife_t.mdl", "models/w_models/weapons/w_knife_t.mdl",
    "models/weapons/melee/v_golfclub.mdl", "models/weapons/melee/w_golfclub.mdl",
    "models/weapons/melee/v_shovel.mdl", "models/weapons/melee/w_shovel.mdl",
    "models/weapons/melee/v_pitchfork.mdl", "models/weapons/melee/w_pitchfork.mdl",
    "models/weapons/melee/v_riotshield.mdl", "models/weapons/melee/w_riotshield.mdl",
    "models/w_models/weapons/w_eq_molotov.mdl", "models/w_models/weapons/w_eq_pipebomb.mdl",
    "models/w_models/weapons/w_eq_bile_flask.mdl", "models/w_models/weapons/w_eq_medkit.mdl",
    "models/w_models/weapons/w_eq_defibrillator.mdl", "models/w_models/weapons/w_eq_incendiary_ammopack.mdl",
    "models/w_models/weapons/w_eq_explosive_ammopack.mdl", "models/w_models/weapons/w_eq_adrenaline.mdl",
    "models/w_models/weapons/w_eq_painpills.mdl"
};

// ==================== 插件信息结构 ====================
public Plugin myinfo =
{
    name        = PLUGIN_NAME,
    author      = PLUGIN_AUTHOR,
    description = PLUGIN_DESCRIPTION,
    version     = PLUGIN_VERSION,
    url         = PLUGIN_URL
};

// ==================== 标准回调 ====================

/**
 * 插件加载时调用
 * @param late 是否为延迟加载（地图已运行后才加载插件）
 */
public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int err_max)
{
    g_bLateLoad = late;

    // [L4D2] Block Auto Idle 是可选依赖：未安装时本插件照常加载。
    MarkNativeAsOptional("BlockAutoIdle_AllowOnce");

    // 注册插件库标识，供其他插件检测本插件是否加载
    RegPluginLibrary("all_round_team_manager");

    return APLRes_Success;
}

/**
 * 插件启动时调用
 * 负责加载 gamedata、注册 ConVar、绑定游戏事件、注册聊天指令
 */
public void OnPluginStart()
{
    PrintToServer("[All_round_team_manager] 正在加载 v%s（%s）",
                  PLUGIN_VERSION, g_bLateLoad ? "延迟加载/重载" : "服务器启动加载");

    // 插件装载（OnPluginStart）时清除老玩家持久化文件（如果存在）。
    // 目的：避免服务器崩溃/重启后，上一生命周期遗留的记录被当成本轮老玩家记录，
    // 导致首位连接玩家一直等待"老玩家恢复"。
    // 说明：
    //   - 正常过关/换图不会重新执行 OnPluginStart，文件仍由 OnMapStart 的
    //     LoadOldPlayersFromFile() 读取并删除，同一生命周期内的老玩家恢复不受影响；
    //   - 地图运行中热重载插件时本来就没有需要跨地图恢复的持久化文件，
    //     因此无论服务器启动加载还是延迟加载/重载，OnPluginStart 一律清理。
    if (FileExists(RESTORE_FILE))
    {
        if (DeleteFile(RESTORE_FILE))
            PrintToServer("[All_round_team_manager] 插件装载（%s）：已清除老玩家持久化文件 %s",
                          g_bLateLoad ? "延迟加载/重载" : "服务器启动加载", RESTORE_FILE);
        else
            LogError("[All_round_team_manager] 插件装载（%s）：无法删除老玩家持久化文件 %s",
                     g_bLateLoad ? "延迟加载/重载" : "服务器启动加载", RESTORE_FILE);
    }

    LoadTranslations("All_round_team_manager.phrases");

    InitData();    // 初始化：读取 gamedata，设置 SDKCall 和内存补丁
    for (int i = 0; i <= MaxClients; i++)
        g_hJoinMarks[i] = new StringMap();

    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && !IsFakeClient(i))
            SetupJoinTeamDetour(i);
    }
    g_aMeleeScripts = new ArrayList(ByteCountToCells(64));

    // 获取游戏原生的 survivor_limit 并修改其属性
    g_cSurLimit              = FindConVar("survivor_limit");

    g_iSurLimitOriginalValue = g_cSurLimit.IntValue;                      // 保存原始值，卸载时恢复
    g_iSurLimitOriginalFlags = g_cSurLimit.Flags;                         // 保存原始 Flags，卸载时恢复
    g_cSurLimit.Flags &= ~FCVAR_NOTIFY;                                   // 移除 NOTIFY 标志，避免游戏自己广播
    g_cSurLimit.SetBounds(ConVarBound_Upper, true, float(MaxClients));    // 放宽上限到服务器最大人数
    g_bSurLimitBoundsSet = true;                                          // 标记已设置上限，卸载时移除

    // 创建所有自定义 CVar 并初始化缓存
    CreateConVars();

    // 过关标记是"上一张地图结束"与"下一张地图开始"之间的一次性传递变量。
    // 插件中途重载时 OnMapStart 不会再执行，若不清零，上一局 OnSavingEntities /
    // FinalizePlayerTables 留下的 true 会一直挂着，导致重载后的首次换图被误判为过关场景。
    g_bIsCampaignTransition  = false;
    g_bRestoreSkipSpawnCheck = false;


    AddCommandListener(Command_ChangeLevel, "changelevel");
    AddCommandListener(Command_ChangeLevel, "changelevel2");
    // jointeam 改由 CTerrorPlayer::ClientCommand 的引擎级 Detour 处理（见 SetupJoinTeamDetour）

    // 绑定 CVar 变更回调
    g_cSurLimit.AddChangeHook(OnSurvivorLimitChanged);    // 监听外部的 survivor_limit 的修改
    // 武器分配 CVar 变更回调
    for (int i = 0; i < MAX_SLOT; i++)
        g_eWeapon[i].Flags.AddChangeHook(CvarChanged_Weapon);

    // 注册聊天指令
    RegConsoleCmd("sm_away", Cmd_Away, "切换到旁观者");
    RegConsoleCmd("sm_join", Cmd_JoinAuto, "自动分配阵营（生还者优先；生还者 Bot 全灭且感染者有空位时优先感染者）");
    RegConsoleCmd("sm_join2", Cmd_Join2, "加入生还者");
    RegConsoleCmd("sm_join3", Cmd_Join3, "加入感染者");

    // 绑定游戏事件
    // 注意：不挂钩 round_end。
    //   round_end 在团灭、任务失败、过关等各种结束原因下都会触发，
    //   无法区分"过关"与"重开同一张图"，用它当过关信号会把团灭误判成过关。
    //   过关判定统一交给 L4D2_OnSavingEntities（地图已完成、即将保存实体时触发）。
    HookEvent("round_start", Event_RoundStart, EventHookMode_PostNoCopy);    // 回合开始
    HookEvent("player_spawn", Event_PlayerSpawn);                            // 玩家/Bot 生成
    HookEvent("player_death", Event_PlayerDeath);                            // 玩家死亡
    HookEvent("player_team", Event_PlayerTeam);                              // 玩家切换队伍
    HookEvent("player_connect_full", Event_PlayerConnectFull);               // 玩家完全连接（引擎在此阶段执行开场锁定）

    // 其他事件与玩家输入监听
    HookEvent("finale_vehicle_leaving", Event_FinaleVehicleLeaving);    // 终局车辆离开
    AddCommandListener(OnPlayerSay, "say");                             // 玩家公聊（AFK活跃检测）
    AddCommandListener(OnPlayerSay, "say_team");                        // 玩家团队聊天（AFK活跃检测）
    AddCommandListener(OnPlayerRadioUsed, "speak");                     // 玩家语音轮盘表单（L4D2通过speak命令触发）
    AddCommandListener(OnPlayerRadioUsed, "vocalize");                  // 玩家语音指令（兼容vocalize命令）

    // 自动生成配置文件：cfg/sourcemod
    AutoExecConfig(true, "All_round_team_manager");

    // 初始化老玩家记录表
    g_hOldPlayerTeams  = new StringMap();

    // 检测 Left4DHooks 是否提供 L4D_GoAwayFromKeyboard native。
    // 该 native 直接 SDKCall 游戏函数，是唯一能可靠绕过
    // l4d2_no_away / All_round_go_away 等第三方指令监听器的闲置恢复方式。
    g_bHasGoAwayNative = (GetFeatureStatus(FeatureType_Native, "L4D_GoAwayFromKeyboard") == FeatureStatus_Available);
    if (!g_bHasGoAwayNative)
        PrintToServer("[All_round_team_manager] 警告：当前 Left4DHooks 缺少 L4D_GoAwayFromKeyboard native，闲置者老玩家恢复将回退到命令方式，可能被其他插件的指令监听器拦截。");

    // AFK 自动移至旁观者：director_afk_timeout 的句柄获取与锁定
    // 必须放在 CreateConVars()（内部会调用 UpdateCvars 建立缓存）之后；
    // 否则 g_iCvars[Cvar_AfkTimeoutOverride] 仍为 0，这里的首次同步不会生效。
    EnsureAfkTimeoutConVar();
    HandleAfkOverrideChanged();

    g_hAfkCheckTimer = CreateTimer(1.0, Timer_AfkCheck, _, TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
    KickAfk_EnsureTimer();

    RegConsoleCmd("sm_timer", Cmd_KickAfkSwitch, "管理员开启或关闭自动踢出挂机玩家");
    RegConsoleCmd("sm_afk_state", Cmd_AfkState, "诊断：打印每个玩家的 AFK 状态（复活后自动闲置判定用）");
    RegConsoleCmd("sm_collstate", Cmd_CollState, "诊断：打印每个玩家的碰撞状态（幽灵实体排查）");

    // 老玩家处置阶段禁用的 sm 指令
    AddCommandListener(OnBlockSmCommand, "sm_away");
    AddCommandListener(OnBlockSmCommand, "sm_join");
    AddCommandListener(OnBlockSmCommand, "sm_join2");
    AddCommandListener(OnBlockSmCommand, "sm_join3");
    AddCommandListener(OnBlockSmCommand, "go_away_from_keyboard");

    HookEvent("player_disconnect", Event_KickAfkPlayerDisconnect);
    HookEvent("round_end", Event_KickAfkRoundEnd);

    // 如果是延迟加载，检查当前是否已处于回合中（通过检测结局计时器）
    // 同时初始化已在线玩家的最后活动时间，确保 AFK 检测从插件加载时刻准确开始
    if (g_bLateLoad)
    {
        g_bRoundStart = !OnEndScenario();
        float now     = GetEngineTime();
        for (int i = 1; i <= MaxClients; i++)
        {
            if (IsClientInGame(i) && !IsFakeClient(i))
                g_fLastActiveTime[i] = now;
        }
    }

    // 插件加载时标记所有在线玩家已被拦截，避免装卸插件时已有玩家首次变更被拦截
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i))
            g_bBlockedOnce[i] = true;
    }
}

/**
 * 插件卸载时调用
 * 必须恢复内存补丁，否则游戏进程会处于被修改状态
 */
public void OnPluginEnd()
{
    // 标记插件正在卸载，所有定时器回调应立即退出，避免在清理期间操作句柄
    g_bPluginShuttingDown = true;
    // 结束老玩家处置阶段并清空所有玩家标记（插件卸载时不留处置状态）
    g_iOldPhaseState      = OLD_PHASE_OFF;
    ClearAllPlayerTags();

    // 命令监听器在插件卸载时由 SourceMod 自动移除。
    // 这里不要手动调用 RemoveCommandListener：jointeam 由
    // CTerrorPlayer::ClientCommand 的 DHook 接管，并未注册命令监听器，
    // 手动移除会抛出 "No matching callback was registered"。

    // ========== 1. 恢复内存补丁 ==========
    StatsConditionPatch(false);

    // ========== 2. 清理所有定时器 ==========
    // delete 会自动将变量置为 null，对已为 null 的变量是空操作
    // 对于在回调内通过 "置null + return Plugin_Stop" 停止的定时器，此时变量已为 null
    delete g_hBotsTimer;
    delete g_hOldPhaseTimer;
    delete g_hSpawnCheckUnlockTimer;
    g_hSpawnCheckUnlockTimer = null;
    g_bSpawnCheckLocked      = false;
    delete g_hAfkCheckTimer;
    delete g_hKickAfkTimer;    // 无操作踢出检查定时器

    for (int i = 1; i <= MaxClients; i++)
    {
        delete g_hHintTimer[i];
        g_bOldSearching[i] = false;
    }

    // ========== 3. 解除 director_afk_timeout 锁定并恢复原始值 ==========
    if (g_bAfkTimeoutFound && g_cAfkTimeout != null)
    {
        UnhookConVarChange(g_cAfkTimeout, OnAfkTimeoutChanged);
        if (g_bAfkTimeoutValueSaved)
        {
            g_bLockingAfkTimeout = true;
            g_cAfkTimeout.SetInt(g_iAfkTimeoutOriginal);
            g_bLockingAfkTimeout = false;
        }

        // 恢复原始 Flags（还原在 EnsureAfkTimeoutConVar 里摘掉的 FCVAR_NOTIFY）。
        // 必须放在 SetInt 之后：先恢复标志的话，上面那次写值又会广播一次提示。
        g_cAfkTimeout.Flags = g_iAfkTimeoutOriginalFlags;
    }

    // ========== 4. 恢复 survivor_limit 原始状态 ==========
    if (g_cSurLimit != null)
    {
        g_cSurLimit.Flags    = g_iSurLimitOriginalFlags;
        g_cSurLimit.IntValue = g_iSurLimitOriginalValue;
        if (g_bSurLimitBoundsSet)
            g_cSurLimit.SetBounds(ConVarBound_Upper, false, 0.0);
    }

    // ========== 5. 恢复 sv_maxplayers 和 sv_visiblemaxplayers ==========
    if (g_bSvMaxPlayersFound && sv_maxplayers != null)
        sv_maxplayers.SetInt(g_iSvMaxPlayersOriginal);
    if (g_bSvVisibleMaxPlayersFound && sv_visiblemaxplayers != null)
        sv_visiblemaxplayers.SetInt(g_iSvVisibleMaxPlayersOriginal);

    // ========== 6. 清理数据结构 ==========
    delete g_hOldPlayerTeams;
    delete g_aMeleeScripts;
}

/**
 * 取得 director_afk_timeout 句柄并挂上变更钩子（幂等，可重复调用）
 *
 * 单独抽出来是因为它必须"晚于"两种情况才能生效：
 *   1) 本插件的 CVar 缓存已建立（CreateConVars -> UpdateCvars），
 *      否则这里应用锁定值时读到的是空缓存；
 *   2) 服务器/游戏已经把 director_afk_timeout 创建出来。
 * 句柄只获取一次，原始值也只记录一次 —— 否则后续调用会把本插件写入的
 * 锁定值当成"原始值"记下来，卸载恢复就会恢复成锁定值。
 *
 * 【为什么在这里摘掉 FCVAR_NOTIFY】
 *   director_afk_timeout 是游戏自带的 ConVar，且带 FCVAR_NOTIFY 标志，
 *   引擎会在它的值被改变时向聊天框广播"服务器 'director_afk_timeout' 参数改为 X"。
 *   本插件在装载时把它锁成 0、卸载时恢复原值，若不摘掉该标志就会在每次装卸时刷提示。
 *   这与下方处理 survivor_limit 的做法一致（g_cSurLimit.Flags &= ~FCVAR_NOTIFY）。
 *   标志在整个插件生命周期内保持摘除状态，卸载时在 OnPluginEnd 里恢复。
 */
void EnsureAfkTimeoutConVar()
{
    if (g_bAfkTimeoutFound)
        return;

    g_cAfkTimeout = FindConVar("director_afk_timeout");
    if (g_cAfkTimeout == null)
        return;    // 还没创建出来：下次 OnConfigsExecuted 再试

    HookConVarChange(g_cAfkTimeout, OnAfkTimeoutChanged);
    g_bAfkTimeoutFound         = true;
    g_iAfkTimeoutOriginal      = g_cAfkTimeout.IntValue;    // 保存原始值，卸载时恢复
    g_bAfkTimeoutValueSaved    = true;

    // 保存原始 Flags 并摘掉 NOTIFY：避免本插件写值时引擎向聊天框广播变更提示
    g_iAfkTimeoutOriginalFlags = g_cAfkTimeout.Flags;
    g_cAfkTimeout.Flags &= ~FCVAR_NOTIFY;
}

// ====================================================================================================
//  AFK 超时覆盖：director_afk_timeout 的锁定策略
// ----------------------------------------------------------------------------------------------------
//  All_round_director_afk_timeout >= 2 时：把 director_afk_timeout 锁成 0，
//      即彻底关掉游戏原版的"闲置自动转旁观"，改由本插件的 Timer_AfkCheck 全权负责。
//      为什么不是写成 值+1：原版计时与本插件计时是两套独立逻辑，写 值+1 只是让原版
//      比本插件晚 1 秒触发，两套逻辑会互相干扰（原版把玩家转旁观后本插件的状态判断跟着乱）。
//      锁成 0 就是明确的"原版不参与"。
//      （顺带说明：1 秒阈值本就不合理，所以沿用"大于 1 才启用"这个界限。）
//  All_round_director_afk_timeout == 1 时：不锁原版，但 Timer_AfkCheck 仍以 1 秒阈值运行；
//      若服务器再次配置 director_afk_timeout，原版计时与本插件计时会并存。
//  All_round_director_afk_timeout == 0 时：不写这个 cvar、解除锁定，Timer_AfkCheck 直接关闭，
//      原版行为保持不变。
// ====================================================================================================
#define AFK_OVERRIDE_MIN        2    // All_round_director_afk_timeout 达到此值才接管（>1）

// 挂机多久后播报"即将被踢出"警告（秒）。
//   与踢出阈值无关：无论最终阈值多少，只要挂机达到这个时长就提示一次。
#define AFK_NOTICE_TIME         60.0

// 旁观者恢复操作后，延迟多久再补发阵营分配提示（秒）。
//   目的：此时屏幕上往往还留着"即将被踢出"倒计时提示的残影，
//         立刻发送新提示会被后续残留刷新顶掉；等这一小段时间再发，
//         才能让 PrintSpectatorHint 的黑底白字框稳定盖住残留。
#define SPECTATOR_HINT_DELAY    0.5

// 玩家操作后，禁止再刷新"即将被踢出"倒计时提示的时长（秒）。
//   为什么需要独立于计数器：计数器 g_iKickLookOnPlayer 是在 MarkPlayerActive 里归零的，
//   而 MarkPlayerActive 只由"能捕获到的输入"触发（按键 / 鼠标位移 / 聊天 / 语音）。
//   万一某次操作没被捕获（例如旁观者状态下的输入），计数器就不会归零，
//   倒计时会继续每秒刷新，把 0.5 秒后补发的 PrintSpectatorHint 顶掉。
//   这个抑制窗口不依赖计数器，只要捕获到任何操作就生效，保证补发的提示不被覆盖。
//   取值应大于 SPECTATOR_HINT_DELAY，留出提示显示后的余量。
#define AFK_HINT_SUPPRESS_GRACE 1.5

// ====================================================================================================
//  CUserCmd 字段偏移（用于读取"本帧鼠标真实位移"）
//
//  验证方式：反汇编 2243 与 2155 的 WriteUsercmd(bf_write*, const CUserCmd*, const CUserCmd*)。
//  该函数按固定顺序把 CUserCmd 的每个字段写进网络流，其中：
//      0x0056b1ec  0fbf4638   movsx eax, word ptr [esi + 0x38]     ← mousedx
//      0x0056b3cb  0fbf563a   movsx edx, word ptr [esi + 0x3a]     ← mousedy
//  两版的这两个偏移完全一致（2155 亦为 0x38 / 0x3A），其余字段也一致：
//      0x04 command_number   0x08 tick_count    0x0C/0x10/0x14 viewangles
//      0x18 forwardmove      0x1C sidemove      0x20 upmove
//      0x24 buttons          0x28 impulse(byte) 0x2C weaponselect   0x30 weaponsubtype
//
//  为什么直接用 mousedx/mousedy：这是客户端上报的原始鼠标位移，
//  只由玩家真的移动鼠标才非零；相机被引擎接管（死亡镜头、观战跟随、过场动画）
//  时它保持 0。而 OnPlayerRunCmd 的 angles 是"最终视角"，无法区分主动/被动。
// ====================================================================================================
#define USERCMD_OFF_MOUSEDX     0x38
#define USERCMD_OFF_MOUSEDY     0x3A

// 起点 Nav 属性校验与传送（v1.0.19）：
//   引擎 SurvivorsInSafeArea 判定“是否在安全区”看 TerrorNavArea 是否带 SPAWN_CHECKPOINT；
//   传送目标优先找同时带 PLAYER_START + CHECKPOINT 的初始安全区，避免传到只有 PLAYER_START
//   的 NavArea 后再次触发离开、造成高频重复传送。
//   - Nav 就绪后先一次性扫描全图初始安全区；
//   - 没有该组合时，用存活生还者出生后的 LastKnownArea 确认 CHECKPOINT 起点区；
//   - 就绪等待最多 START_AREA_NAV_MAX_WAIT 秒，之后不再轮询；
//   - 起点无效 / 缺少原生 / 超时 → 直接解除限制并放行。
#define START_AREA_NAV_CHECK_INTERVAL 0.25
#define START_AREA_NAV_SETTLE_TIME    1.5
#define START_AREA_NAV_MAX_WAIT       3.0
#define START_AREA_NAV_Z_OFFSET       18.0

// 当前是否处于"由本插件接管 AFK 判定"的状态
bool IsAfkOverrideLockActive()
{
    return (g_iCvars[Cvar_AfkTimeoutOverride] >= AFK_OVERRIDE_MIN);
}

// 处理 AFK 超时覆盖：锁定 director_afk_timeout
void HandleAfkOverrideChanged()
{
    // 句柄还没拿到就现在拿（首次调用发生在 CVar 创建之后、句柄获取之前）
    EnsureAfkTimeoutConVar();

    if (g_cAfkTimeout == null)
        return;

    if (IsAfkOverrideLockActive())
    {
        // 锁成 0：禁用游戏原版的挂机自动闲置，避免与插件自己的计时器互相干扰
        if (g_cAfkTimeout.IntValue != 0)
        {
            g_bLockingAfkTimeout = true;
            g_cAfkTimeout.SetInt(0);
            g_bLockingAfkTimeout = false;
        }

        DebugLog("[AFK] director_afk_timeout 已锁定为 0（禁用原版挂机闲置；All_round_director_afk_timeout=%d）",
                 g_iCvars[Cvar_AfkTimeoutOverride]);
    }
    // 未达到接管条件时不修改，解除锁定
}

/**
 * director_afk_timeout 变更回调
 * 接管状态下阻止外部修改，强制改回 0 —— 全程静默，不向聊天框输出任何提示
 * 未接管时不干预
 *
 * 【为什么静默】很多趣味/剧情地图的 VScript 会在每张图、每个区域开头执行
 *   Convars.SetValue("director_afk_timeout", "9999")，本意是让玩家看完长动画不被判定挂机。
 *   这个目的和本插件完全一致，而且被本插件接管后依然达成；但脚本每进一个区域就设一次
 *   （忧郁5 的 custom_weapon_lab_controller.nut 里设了 9 处），若每次都弹提示会刷屏。
 *   所以统一静默：拦下并改回 0，只留一条调试日志备查。
 *   玩家手动改同样是静默失败（结果仍是 0，不需要额外告知）。
 */
public void OnAfkTimeoutChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
    if (g_bLockingAfkTimeout)
        return;

    if (!IsAfkOverrideLockActive())
        return;    // 功能未接管，不锁定

    int actualValue = g_cAfkTimeout.IntValue;

    if (actualValue != 0)
    {
        // 阻止修改，强制改回锁定值 0
        g_bLockingAfkTimeout = true;
        g_cAfkTimeout.SetInt(0);
        g_bLockingAfkTimeout = false;

        // 静默例外：只在调试开关打开时留一条记录，便于确认"确实被拦了、不是没生效"
        DebugLog("[AFK] 已静默拦截对 director_afk_timeout 的修改：%s → 0", newValue);
    }
}

// ====================================================================================================
//  动画（Cutscene）状态检测
// ----------------------------------------------------------------------------------------------------
//  判定方法与 l4d_cutscene_nodamage.sp 一致：动画期间玩家的 m_hViewEntity 会指向
//  一个 point_viewcontrol 系列的相机实体，因此「真人 + 生还者阵营 + m_hViewEntity 是
//  有效的非玩家实体」即可判定该玩家正处在动画中。
//  这里用类名现查而不像参考插件那样在 OnEntityCreated 里维护相机表：
//  判定每秒只跑一次，且只有动画期间才会有非零的 m_hViewEntity，
//  类名比对的开销可以忽略，换来的是不必新增两个实体回调。
// ====================================================================================================
bool IsCutsceneCamera(int entity)
{
    if (entity <= MaxClients || entity > 0xFFFF)
        return false;
    if (!IsValidEntity(entity))
        return false;

    char sClass[64];
    GetEntityClassname(entity, sClass, sizeof(sClass));

    return (strcmp(sClass, "point_viewcontrol", false) == 0
            || strcmp(sClass, "point_viewcontrol_survivor", false) == 0
            || strcmp(sClass, "point_viewcontrol_multiplayer", false) == 0);
}

// 该玩家是否正处在动画（过场）中
bool IsClientInCutscene(int client)
{
    if (!IsClientInGame(client) || IsFakeClient(client))
        return false;
    if (GetClientTeam(client) != TEAM_SURVIVOR)
        return false;

    return IsCutsceneCamera(GetEntPropEnt(client, Prop_Send, "m_hViewEntity"));
}

// 该玩家是否正被特感控制（Hunter / Jockey / Smoker / Charger）
bool IsClientPinnedBySpecialInfected(int client)
{
    if (client < 1 || client > MaxClients
        || !IsClientInGame(client)
        || IsFakeClient(client)
        || GetClientTeam(client) != TEAM_SURVIVOR)
    {
        return false;
    }

    return (GetEntPropEnt(client, Prop_Send, "m_pounceAttacker") > 0      // Hunter
            || GetEntPropEnt(client, Prop_Send, "m_jockeyAttacker") > 0   // Jockey
            || GetEntPropEnt(client, Prop_Send, "m_tongueOwner") > 0      // Smoker
            || GetEntPropEnt(client, Prop_Send, "m_carryAttacker") > 0    // Charger carry
            || GetEntPropEnt(client, Prop_Send, "m_pummelAttacker") > 0); // Charger pummel
}

/**
 * 该玩家的 AFK 计时是否应暂停。
 * 相机动画 / 被特感控制期间，玩家无法正常操作，不能算挂机。
 */
bool ShouldPauseAfkTimer(int client)
{
    return IsClientInCutscene(client) || IsClientPinnedBySpecialInfected(client);
}

/**
 * AFK 检查定时器（每秒执行）
 *   - 存活玩家（生还者/感染者/闲置者）：无操作达到 All_round_director_afk_timeout 秒后移旁观；
 *   - 死亡生还者：死亡期间继续累计，到阈值打 g_bAfkAtDeath 标记，复活时转闲置（ForceGoAway）；
 *   - 过场动画/被特感控制期间暂停计时；
 *   - All_round_director_afk_timeout 为 0 时关闭功能。
 */
public Action Timer_AfkCheck(Handle timer)
{
    // 插件正在卸载，立即停止
    if (g_bPluginShuttingDown)
        return Plugin_Stop;

    int overrideValue = g_iCvars[Cvar_AfkTimeoutOverride];
    if (overrideValue <= 0)
        return Plugin_Continue;    // 功能关闭

    float now       = GetEngineTime();
    int   threshold = overrideValue;

    // 动画（过场）和被特感控制期间，玩家无法正常操作，不能算挂机。
    // 对每个玩家分别处理：把最后活动时间往后推 1 秒，等价于冻结计时。
    // 这样过场结束/脱离控制后，剩余时间与进入前完全一致，不会一次性结算。

    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || IsFakeClient(i))
            continue;

        // 检测生还者、感染者和闲置者（闲置者GetClientTeam 返回旁观者，需用GetEffectiveFaction 检测）
        int  team   = GetClientTeam(i);
        bool isIdle = (GetEffectiveFaction(i) == TEAM_IDLE);
        if (team != TEAM_SURVIVOR && team != TEAM_INFECTED && !isIdle)
        {
            // 玩家处于旁观者（非闲置者）：释放 AFK 计时器，回生还者后重新开始计时
            // 防止玩家用 sm 指令回生还者后，因旧计时器未清零而被立即再次移出
            if (g_fLastActiveTime[i] != 0.0)
                g_fLastActiveTime[i] = 0.0;
            g_bWasDead[i]    = false;
            g_bAfkAtDeath[i] = false;    // 离开生还者阵营，死亡期挂机标记一并释放
            continue;
        }

        if (ShouldPauseAfkTimer(i))
        {
            if (g_fLastActiveTime[i] != 0.0)
                g_fLastActiveTime[i] += 1.0;
            continue;
        }

        // 死亡的生还者：不在这里移去旁观者，但【继续累计】无操作时间。
        //
        //   不能冻结计时：冻结会让累计值永远停在死亡那一刻，永远达不到阈值，
        //   复活后自动闲置的判定因此失效。
        //   也不能等复活那一刻再计算 elapsed：复活瞬间视角从死亡/观战切回第一人称，
        //   OnPlayerRunCmd 的“视角大幅变化 = 玩家操作”会命中并重置 g_fLastActiveTime。
        //   因此死亡期间照常累计，达到阈值时打上 g_bAfkAtDeath 标记；
        //   复活时只消费该标记，不依赖已被重置的时间戳。
        //   ⚠️ 代价：死亡后等待救援的时间也计入挂机；超过阈值复活会直接进入闲置者状态，
        //   需要玩家自行按 spec_next 接管回来。这符合“挂机就闲置”的设计意图。
        if (team == TEAM_SURVIVOR && !IsPlayerAlive(i))
        {
            g_bWasDead[i] = true;    // 记下"当前是死亡生还者"，供复活瞬间判定

            if (g_fLastActiveTime[i] != 0.0
                && (now - g_fLastActiveTime[i]) >= float(threshold)
                && !g_bAfkAtDeath[i])
            {
                g_bAfkAtDeath[i] = true;
                DebugLog("[AFK] client=%d 死亡期间累计无操作 %.1f 秒（阈值 %d），标记为复活后闲置",
                         i, now - g_fLastActiveTime[i], threshold);
            }
            continue;
        }

        // ---- 复活瞬间的处理（上一秒死亡 → 这一秒存活）----
        //
        //   只消费【死亡期间】已经打好的 g_bAfkAtDeath 标记，不再重新计算 elapsed。
        //   原因见上面死亡分支的说明：复活瞬间 OnPlayerRunCmd 会把 g_fLastActiveTime
        //   重置掉，所以这一刻的 elapsed 不可信。
        //
        //   注意：本判定必须在下面的超时判定之前，否则会先被移去旁观者。
        if (team == TEAM_SURVIVOR && g_bWasDead[i])
        {
            g_bWasDead[i] = false;

            if (g_bAfkAtDeath[i])
            {
                g_bAfkAtDeath[i] = false;
                DebugLog("[AFK] client=%d 复活命中死亡期挂机标记 → 执行闲置（elapsed 已被复活刹那的视角切换重置，不作判据）", i);
                ForceGoAwayFromKeyboard(i);
                g_fLastActiveTime[i] = now;    // 复位，避免下一秒又被判定
                continue;
            }
        }

        if (g_fLastActiveTime[i] == 0.0)
        {
            g_fLastActiveTime[i] = now;
            continue;
        }

        if (now - g_fLastActiveTime[i] >= float(threshold))
        {
            // 无操作超时，模拟玩家使用 sm_away 移至旁观者
            DebugLog("[AFK] client=%d 无操作 %.1f 秒 >= 阈值 %d，自动移至旁观者（仅移动阵营，不发送新玩家加入提示）",
                     i, now - g_fLastActiveTime[i], threshold);
            g_bAutoTeamChange[i] = true;
            // 闲置者需先接管 Bot 解除附属状态，再移至旁观者
            if (isIdle)
            {
                L4D_TakeOverBot(i);
            }
            ChangeClientTeam(i, TEAM_SPECTATOR);
            // 不再补发“新玩家如何加入阵营”提示：这是 AFK 自动移旁观，不是新玩家进服；
            // 提示只应在首次进服旁观（策略=0）或玩家主动使用 sm_away 时出现。
            g_fLastActiveTime[i] = now;
        }
    }

    return Plugin_Continue;
}

/**
 * 玩家输入回调
 * 处理按键与 impulse 输入并更新最后活动时间。
 * 视角转动不在此处判定：angles 是相机接管后的最终视角，无法区分主动操作与镜头跟随；
 * AFK 活跃判定改由 DD_CTerrorPlayer_PlayerRunCommand_Pre 读取 CUserCmd 的 mousedx/mousedy 完成。
 */
public Action OnPlayerRunCmd(int client, int &buttons, int &impulse, float vel[3], float angles[3], int &weapon)
{
    if (!IsClientInGame(client) || IsFakeClient(client))
        return Plugin_Continue;

    // 按键、impulse（手电筒开关、喷漆等脉冲指令）—— 玩家真实按下的输入，可靠。
    if (buttons == 0 && impulse == 0)
        return Plugin_Continue;

    MarkPlayerActive(client);

    // 死亡期间的按键 = 玩家真的在场 → 撤销"复活后应闲置"标记。
    //   复活瞬间 IsPlayerAlive 已为 true，所以那一帧不会撤销标记，
    //   "复活时累计已超阈值 → 改为闲置"因此仍能正常生效。
    if (!IsPlayerAlive(client))
        g_bAfkAtDeath[client] = false;

    return Plugin_Continue;
}

// 角色名转角色ID（用于 jointeam 2 <角色名> 的判断）
int CharacterNameToId(const char[] name)
{
    if (StrEqual(name, "nick", false)) return 0;
    if (StrEqual(name, "rochelle", false)) return 1;
    if (StrEqual(name, "coach", false)) return 2;
    if (StrEqual(name, "ellis", false)) return 3;
    if (StrEqual(name, "bill", false)) return 4;
    if (StrEqual(name, "zoey", false)) return 5;
    if (StrEqual(name, "francis", false)) return 6;
    if (StrEqual(name, "louis", false)) return 7;
    return -1;
}

// ============================================================================
//  jointeam 引擎级拦截（CTerrorPlayer::ClientCommand）
//
//  为什么不用 AddCommandListener：
//    玩家命令最终由 CTerrorPlayer::ClientCommand(const CCommand &) 处理。
//    jointeam 2 的无角色/有名分支都在这一个函数里分叉，只有在这一层才能
//    同时拿到“是否带角色名”和“命令是否只是 jointeam”。
//
//  为什么不用 CTerrorPlayer::HandleCommand_JoinTeam：
//    它是更底层的引擎 JoinTeam 入口，主要供 jointeam 3 / ReplaceWithBot /
//    引擎内部恢复使用；玩家输入 jointeam 2 不会经过它。
// ============================================================================

void SetupJoinTeamDetour(int client)
{
    if (g_bJoinTeamHookReady)
        return;

    if (client < 1 || client > MaxClients || !IsClientInGame(client))
        return;

    Address func = Address_Null;

    if (g_bWindowsServer)
    {
        Address base = GetEntityAddress(client);
        if (!base)
            return;

        Address vtable = view_as<Address>(LoadFromAddress(base, NumberType_Int32));
        if (!vtable)
            return;

        func = view_as<Address>(LoadFromAddress(
            view_as<Address>(view_as<int>(vtable) + JOIN_TEAM_VTABLE_WINDOWS * 4),
            NumberType_Int32));

        if (!func)
        {
            LogError("[JoinTeam] 无法从 ClientCommand vtable[%d] 取得函数地址", JOIN_TEAM_VTABLE_WINDOWS);
            return;
        }
    }

    g_hDHClientCommand = DHookCreateDetour(func, CallConv_THISCALL, ReturnType_Int, ThisPointer_CBaseEntity);
    if (g_hDHClientCommand == null)
    {
        LogError("[JoinTeam] DHookCreateDetour(ClientCommand) 失败");
        return;
    }

    if (!g_bWindowsServer)
    {
        GameData hGd = new GameData(GAMEDATA);
        if (hGd == null)
        {
            LogError("[JoinTeam] 无法加载 gamedata 以取得 ClientCommand 签名");
            delete g_hDHClientCommand;
            g_hDHClientCommand = null;
            return;
        }

        if (!DHookSetFromConf(g_hDHClientCommand, hGd, SDKConf_Signature, "CTerrorPlayer::ClientCommand"))
        {
            LogError("[JoinTeam] 找不到签名 CTerrorPlayer::ClientCommand");
            delete hGd;
            delete g_hDHClientCommand;
            g_hDHClientCommand = null;
            return;
        }

        delete hGd;
    }

    DHookAddParam(g_hDHClientCommand, HookParamType_ObjectPtr);

    if (!DHookEnableDetour(g_hDHClientCommand, false, Hook_ClientCommand_Pre))
    {
        LogError("[JoinTeam] DHookEnableDetour(ClientCommand, Pre) 失败");
        delete g_hDHClientCommand;
        g_hDHClientCommand = null;
        return;
    }

    g_bJoinTeamHookReady = true;
    DebugLog("[JoinTeam] ClientCommand Hook 已建立（%s）", g_bWindowsServer ? "vtable" : "signature");
}

// 从 CCommand 对象读取第 index 个参数（0 = 命令名）
bool ReadCommandArg(DHookParam hParams, int index, char[] buffer, int maxlen)
{
    buffer[0] = '\0';
    if (maxlen <= 0)
        return false;

    Address cmd = hParams.GetAddress(1);
    if (!cmd)
        return false;

    int ptr = LoadFromAddress(
        view_as<Address>(view_as<int>(cmd) + CCOMMAND_ARG0_OFFSET + index * 4),
        NumberType_Int32);
    if (!ptr)
        return false;

    Address addr = view_as<Address>(ptr);
    int n = 0;
    while (n < maxlen - 1)
    {
        int c = LoadFromAddress(view_as<Address>(view_as<int>(addr) + n), NumberType_Int8);
        if (!c)
            break;
        buffer[n] = view_as<char>(c);
        n++;
    }
    buffer[n] = '\0';
    return n > 0;
}

int ReadCommandArgCount(DHookParam hParams)
{
    Address cmd = hParams.GetAddress(1);
    if (!cmd)
        return 0;

    return LoadFromAddress(cmd, NumberType_Int32);
}

int ParseJoinTeamValue(const char[] value)
{
    if (StrEqual(value, "Survivor", false))
        return TEAM_SURVIVOR;
    if (StrEqual(value, "Infected", false))
        return TEAM_INFECTED;
    if (StrEqual(value, "Spectator", false))
        return TEAM_SPECTATOR;

    return StringToInt(value);
}

// ============================================================================
//  标记表：玩家 UserID + 生还者 Bot UserID -> 次数
//
//  每次玩家从当前附属 Bot 切换走时，给“当前 Bot”加一层标记；
//  下一次选择优先选择同一类别中标记次数最少的 Bot。
//  Bot 的客户端索引可能被复用，因此键使用 Bot 的 UserID。
// ============================================================================

void ClearJoinMarks(int client)
{
    if (client < 1 || client > MaxClients || g_hJoinMarks[client] == null)
        return;

    g_hJoinMarks[client].Clear();
}

int GetJoinMark(int client, int bot)
{
    if (client < 1 || client > MaxClients || g_hJoinMarks[client] == null
        || bot < 1 || bot > MaxClients || !IsClientInGame(bot))
        return 0;

    char key[16];
    IntToString(GetClientUserId(bot), key, sizeof key);

    int value = 0;
    g_hJoinMarks[client].GetValue(key, value);
    return value;
}

void AddJoinMark(int client, int bot)
{
    if (client < 1 || client > MaxClients || g_hJoinMarks[client] == null
        || bot < 1 || bot > MaxClients || !IsClientInGame(bot))
        return;

    char key[16];
    IntToString(GetClientUserId(bot), key, sizeof key);

    int value = 0;
    g_hJoinMarks[client].GetValue(key, value);
    g_hJoinMarks[client].SetValue(key, value + 1);
}

// 解除该玩家名下全部生还者 Bot 的旁观绑定（不删除 Bot）
void ClearJoinTeamIdleBots(int client)
{
    int userid = GetClientUserId(client);
    if (!userid)
        return;

    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || !IsFakeClient(i) || GetClientTeam(i) != TEAM_SURVIVOR)
            continue;

        if (GetEntProp(i, Prop_Send, "m_humanSpectatorUserID") != userid)
            continue;

        if (g_hSDK_SurvivorBot_ResetHumanSpectator != null)
            SDKCall(g_hSDK_SurvivorBot_ResetHumanSpectator, i);
        else
            SetEntProp(i, Prop_Send, "m_humanSpectatorUserID", 0);
    }
}

// 在同类候选里选标记次数最少的 Bot；次数相同取客户端索引最小，保证可循环。
int FindJoinBot(int client, int charId, bool alive, bool requireChar)
{
    int best = 0;
    int bestMark = 0x7FFFFFFF;

    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || !IsFakeClient(i) || GetClientTeam(i) != TEAM_SURVIVOR)
            continue;
        if (IsPlayerAlive(i) != alive)
            continue;
        if (GetIdlePlayerOfBot(i) != 0)
            continue;
        if (requireChar && GetCharacter(i) != charId)
            continue;

        int mark = GetJoinMark(client, i);
        if (!best || mark < bestMark || (mark == bestMark && i < best))
        {
            best = i;
            bestMark = mark;
        }
    }

    return best;
}

// 存活 Bot：只附属并发送原版接管面板；死亡 Bot：直接接管，不发面板。
void AttachJoinBot(int client, int bot, bool dead)
{
    if (dead)
    {
        TakeOverDeadBot(client, bot);
        return;
    }

    SetHumanSpec(bot, client);
    SetPlayerObserverMode(client, OBSERVER_MODE_CHASE);
    SetEntPropEnt(client, Prop_Send, "m_hObserverTarget", bot);
    WriteTakeoverPanel(client, bot);
}

// 完整的 jointeam 2 处理（原生已被 Supercede）
void HandleJoinTeam2(int client, const char[] characterName, int idleBot)
{
    bool idle = (idleBot != 0);
    int maxSurvivor = g_iCvars[Cvar_MaxSurvivor];

    // 非闲置者先检查人数上限；闲置者只换 Bot，不增加生还者名额。
    if (!idle && (maxSurvivor <= 0 || GetSurvivorPlayerCount() >= maxSurvivor))
    {
        TPrintCenter(client, "SurvivorFull");
        return;
    }

    // 目标 Bot 预检：
    //   - 闲置者必须存在“其他存活空闲 Bot”，否则不允许从现存活 Bot 换到死 Bot；
    //   - 旁观者至少要有任意存活或死亡 Bot 可接管，否则直接提示 NoFreeBot。
    if (idle)
    {
        if (!FindJoinBot(client, -1, true, false))
        {
            TPrintCenter(client, "NoFreeBot");
            return;
        }
    }
    else if (!FindJoinBot(client, -1, true, false)
          && !FindJoinBot(client, -1, false, false))
    {
        TPrintCenter(client, "NoFreeBot");
        return;
    }

    // 闲置者先标记当前 Bot，再解除该玩家名下所有 Bot 的旁观绑定，避免反复选到同一台。
    if (idle)
    {
        AddJoinMark(client, idleBot);
        ClearJoinTeamIdleBots(client);
    }

    int targetChar = -1;
    if (characterName[0] != '\0')
        targetChar = CharacterNameToId(characterName);

    int bot = 0;

    if (targetChar >= 0)
    {
        // 带名字：对应角色存活 → 其他存活 → 对应角色死亡 → 其他死亡。
        bot = FindJoinBot(client, targetChar, true, true);
        if (!bot)
            bot = FindJoinBot(client, targetChar, true, false);
        if (!bot)
            bot = FindJoinBot(client, targetChar, false, true);
        if (!bot)
            bot = FindJoinBot(client, targetChar, false, false);
    }
    else
    {
        // 不带名字（或无法识别的名字）：任意存活 → 任意死亡。
        bot = FindJoinBot(client, -1, true, false);
        if (!bot)
            bot = FindJoinBot(client, -1, false, false);
    }

    if (!bot)
    {
        TPrintCenter(client, "NoFreeBot");
        return;
    }

    AttachJoinBot(client, bot, !IsPlayerAlive(bot));
}

public MRESReturn Hook_ClientCommand_Pre(int pThis, DHookReturn hReturn, DHookParam hParams)
{
    if (pThis < 1 || pThis > MaxClients || !IsClientInGame(pThis) || IsFakeClient(pThis))
        return MRES_Ignored;
    if (hParams == null)
        return MRES_Ignored;

    // 这是一个 int 返回值函数。只要稍后可能返回 MRES_Supercede，
    // 就必须先设置返回值，否则 DHooks 会报
    // "Tried to override return value without return value being set"。
    if (hReturn != null)
        hReturn.Value = 1;

    char command[32];
    if (!ReadCommandArg(hParams, 0, command, sizeof command))
        return MRES_Ignored;
    if (!StrEqual(command, "jointeam", false))
        return MRES_Ignored;

    // 老玩家恢复阶段：和 sm 指令一样禁用所有 jointeam（1/2/3）。
    if (IsOldPhaseRestrictionActive())
    {
        TPrintHint(pThis, "Restoring");
        return MRES_Supercede;
    }

    int argc = ReadCommandArgCount(hParams);
    if (argc < 2)
        return MRES_Ignored;

    char teamArg[32];
    if (!ReadCommandArg(hParams, 1, teamArg, sizeof teamArg))
        return MRES_Ignored;

    int team = ParseJoinTeamValue(teamArg);

    // 保持 jointeam 3 的原有行为：PvP 模式交给插件 !join3 逻辑，其他模式放行给引擎处理。
    if (team == TEAM_INFECTED)
    {
        if (IsPvPMode())
        {
            Cmd_Join3(pThis, 0);
            return MRES_Supercede;
        }
        return MRES_Ignored;
    }

    if (team != TEAM_SURVIVOR)
        return MRES_Ignored;

    // 已经是生还者：静默吞掉（包括死亡生还者）。
    if (GetClientTeam(pThis) == TEAM_SURVIVOR)
        return MRES_Supercede;

    // 感染者：只拦截 + 白字，不作为闲置者处理。
    if (GetClientTeam(pThis) == TEAM_INFECTED)
    {
        TPrintCenter(pThis, "JoinTeamInfectedBlocked");
        return MRES_Supercede;
    }

    // 其余按旁观者处理；正常 ClientCommand 只会到这里。
    char characterName[32];
    characterName[0] = '\0';
    if (argc >= 3)
        ReadCommandArg(hParams, 2, characterName, sizeof characterName);

    int idleBot = GetBotOfIdlePlayer(pThis);
    HandleJoinTeam2(pThis, characterName, idleBot);
    return MRES_Supercede;
}


/**
 * 新地图开始加载完成时调用
 * 如果有上一关记录的老玩家，启动老玩家处置阶段
 * （处置上限由 All_round_old_process_check_time 控制，默认 120 秒）
 */
public void OnMapStart()
{
    g_bMapTransition = false;
    g_bStartupBotsHandled = false;

    for (int i = 1; i <= MaxClients; i++)
    {
        ClearJoinMarks(i);
        g_bInitialSpectatorFlow[i]    = false;
        g_bInitialSpectatorPending[i] = false;
        g_bClientFullyConnected[i]    = false;
    }

    DebugLog("[Scenario] === OnMapStart 进入 === 过关标记=%d 当前场景标志(上一图)=%d",
             g_bIsCampaignTransition, g_bRestoreSkipSpawnCheck);

    // 地图切换时TIMER_FLAG_NO_MAPCHANGE 会丢弃以下定时器，需在新地图开始时重建
    if (g_hAfkCheckTimer == null)
        g_hAfkCheckTimer = CreateTimer(1.0, Timer_AfkCheck, _, TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
    KickAfk_EnsureTimer();

    // 缓存所有 cvar 值
    UpdateCvars();

    // 新地图开始后再确认一次 AFK 锁定值：
    //   换图时游戏/服务器配置可能重新写过 director_afk_timeout，
    //   这里把它按本插件的设置写回（句柄若还没拿到则顺便获取）。
    HandleAfkOverrideChanged();

    // 加载近战武器列表和预缓存武器模型（武器分配功能）
    GetMeleeStringTable();
    for (int i = 0; i < sizeof g_sWeaponModels; i++)
        PrecacheModel(g_sWeaponModels[i], true);
    char buffer[64];
    for (int i = 3; i < sizeof g_sWeaponName[]; i++)
    {
        FormatEx(buffer, sizeof buffer, "scripts/melee/%s.txt", g_sWeaponName[1][i]);
        PrecacheGeneric(buffer, true);
    }

    // 保存本图恢复场景（过关/换图）；过关时老玩家恢复路径据此跳过主动补 Bot
    // （SpawnCheck 内部另有 PrepRestoreBots 闸门，本标志本身不直接阻断 SpawnCheck）
    g_bRestoreSkipSpawnCheck = g_bIsCampaignTransition;
    g_bIsCampaignTransition  = false;

    // 新地图开始：清空上一张地图的两张玩家表
    g_bUnifyFinalized        = false;
    delete g_hCoopPlayers;
    delete g_hUnifyPlayers;
    delete g_hVoteIdleSnapshot;

    DebugLog("[Scenario] OnMapStart 本图恢复场景=%s",
             g_bRestoreSkipSpawnCheck ? "过关" : "换图");

    // 读取上一张地图留下的老玩家持久化记录
    if (g_hOldPlayerTeams == null)
        g_hOldPlayerTeams = new StringMap();

    LoadOldPlayersFromFile();

    // 清掉上一张地图遗留的处置状态与标记（换图时可能尚未跑完）
    for (int i = 1; i <= MaxClients; i++)
    {
        g_bOldSearching[i]       = false;
        g_fLastOldSearchHint[i]  = 0.0;
        g_fNewSearchHintUntil[i] = 0.0;
        g_bOldPlayerPending[i]   = false;
        g_iOldPendingTicks[i]    = 0;
        g_bIsOldPlayer[i]        = false;
        g_iOldMode[i]            = OLD_MODE_NONE;
        g_iOldRecordedTeam[i]    = 0;
        g_iTags[i]               = 0;
        g_iPendingBot[i]         = 0;
        g_fLastBotSpawnTime[i]   = 0.0;
        g_fBotSleepTotal[i]      = 0.0;    // Bot 恢复期休眠累计（每张图重新计算）
        g_fBotSleepLast[i]       = 0.0;
        g_bNeedGoAway[i]         = false;
        g_iGoAwayRetry[i]        = 0;
        g_bNewNoSurvivor[i]      = false;
    }

    // 每张地图开始时先按"新玩家处置模块正常工作"初始化
    g_iOldPhaseState            = OLD_PHASE_OFF;
    g_hOldPhaseTimer            = null;
    g_iOldPhaseTicks            = 0;
    g_iOldPlayerTotal           = 0;
    g_bOldPhaseSeen             = false;
    g_bOldPhaseCalm             = false;
    g_bOldPhaseDone             = false;
    g_bSpawnCheckLocked          = false;
    delete g_hSpawnCheckUnlockTimer;
    g_hSpawnCheckUnlockTimer     = null;
    g_bOldPhaseCountdownStarted = false;
    g_bCommandsDisabled         = false;

    // 起点安全区探测：只有换图才复位，一张图内判定结果一直保留
    g_bStartAreaUnsafe          = false;
    g_iStartAreaNavState         = 0;
    g_hStartSafeNavArea          = Address_Null;
    g_fStartAreaNavMapStart      = GetEngineTime();
    g_fStartAreaNavFirstAlive    = 0.0;
    g_fNextStartAreaNavCheck     = 0.0;
    g_bStartAreaGlobalNavChecked = false;
    g_bStartAreaGlobalNavFound   = false;
    // 新地图/重载后先重新采样一次安全区状态，不把加载瞬间当成"刚离开安全区"
    g_bSafeAreaStateReady       = false;

    // ========================================================================
    // 【功能开关】自动阵营处理被关闭时，整套功能都不参与
    //
    // 关闭来源（见 IsAutoFactionAllowed）：
    //   - All_round_auto_faction_enable = 0（总开关）
    //
    // 关闭后：
    //   - 不开启老玩家处置阶段（不标记老玩家、不禁用 sm 指令与 go_away_from_keyboard）
    //   - ChangeTeam 钩子不干预（进服时不会被设成阵营 1，游戏自己分配）
    //   - 新玩家处置模块不分配
    // 也就是：完全交由游戏本身处理。
    //
    // 注意这里先于"持久化记录是否为空"判断：关闭时即使有记录也不处理。
    // ========================================================================
    if (!IsAutoFactionAllowed())
    {
        DebugLog("[OldPhase] 自动阵营处理已关闭（总开关=%d automatic_faction=%d），老玩家处置阶段不开启，交由游戏本身处理",
                 g_iCvars[Cvar_AutoFactionEnable], g_iCvars[Cvar_AutoFaction]);
        return;
    }

    if (g_hOldPlayerTeams.Size == 0)
    {
        // 没有老玩家记录：不存在需要处置的老玩家，直接启用新玩家处置模块
        DebugLog("[OldPhase] 持久化文件中没有老玩家记录，新玩家处置模块直接启用");
        return;
    }

    // 有记录 → 开启老玩家处置阶段：
    //   1) 老玩家在 OnClientAuthorized 时被标记，进服后由 Timer_OldPlayerDeferred → HandleOldPlayerRole 处置
    //   2) 新玩家处置模块暂停
    //   3) sm 指令与 go_away_from_keyboard 全部禁用
    g_iOldPhaseState    = OLD_PHASE_WAIT;
    g_iOldPlayerTotal   = g_hOldPlayerTeams.Size;
    g_iOldPhaseTicks    = 0;
    g_bOldPhaseCalm     = false;
    g_bCommandsDisabled = true;

    // 每次恢复阶段开始时重置 Nav 起点校验状态；
    // 但【不】重置 g_bStartAreaUnsafe：那张图一旦被判定为起点没有安全区，
    // 本张地图内就一直记住（换图时由 OnMapStart 复位重新探测）。
    g_iStartAreaNavState         = 0;
    g_hStartSafeNavArea          = Address_Null;
    g_fStartAreaNavMapStart      = GetEngineTime();
    g_fStartAreaNavFirstAlive    = 0.0;
    g_fNextStartAreaNavCheck     = 0.0;
    g_bStartAreaGlobalNavChecked = false;
    g_bStartAreaGlobalNavFound   = false;

    DebugLog("[OldPhase] 检测到 %d 名老玩家记录，开启老玩家处置阶段（场景=%s 检查上限=%d 秒）",
             g_iOldPlayerTotal, IsCampaignScenario() ? "过关" : "换图", g_iCvars[Cvar_OldProcessCheckTime]);

    // 每秒检查一次"所有老玩家是否都带处理完成标记"
    g_hOldPhaseTimer = CreateTimer(1.0, Timer_OldPhaseCheck, _, TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);

    if (g_iCvars[Cvar_OldProcessCalmTime] <= 0)
        EnterOldPhaseCalm();
}

/**
 * 服务器配置执行完毕后调用
 * 首次执行时同步 survivor_limit，并初始化引擎 CVar 句柄
 */
public void OnConfigsExecuted()
{
    static bool once;
    if (!once)
    {
        once = true;

        // 首次同步：将 survivor_limit 设为 GetEffectiveSurvivorTarget()（number_of_players 与 target 取较大值）
        SyncSurvivorLimitToTarget();

        // 获取引擎 CVar 句柄
        sv_maxplayers        = FindConVar("sv_maxplayers");
        sv_visiblemaxplayers = FindConVar("sv_visiblemaxplayers");
        if (sv_maxplayers != null && !g_bSvMaxPlayersFound)
        {
            g_iSvMaxPlayersOriginal = sv_maxplayers.IntValue;
            g_bSvMaxPlayersFound    = true;
        }
        if (sv_visiblemaxplayers != null && !g_bSvVisibleMaxPlayersFound)
        {
            g_iSvVisibleMaxPlayersOriginal = sv_visiblemaxplayers.IntValue;
            g_bSvVisibleMaxPlayersFound    = true;
        }

        UpdateServerNowPlayers();
    }
    GeCvars_Weapon();

    // 配置执行完毕后重新确认 AFK 锁定值。
    // 服务器自己的 cfg 可能在插件加载之后才写 director_afk_timeout，
    // 那样 OnPluginStart 里写入的值会被覆盖 —— 这里补一次，保证最终生效的是本插件的值。
    // （HandleAfkOverrideChanged 会把 override 值写进 director_afk_timeout，
    //   于是 director_afk_timeout 每次被外部改动都会触发 OnAfkTimeoutChanged 把它改回来。）
    HandleAfkOverrideChanged();

    // AFK 踢出系统：初始化默认开关（仅在管理员未使用 sm_timer 切换过时）
    if (!g_bKickAfkInit)
    {
        g_bKickAfkTimerEnabled = (g_iCvars[Cvar_KickAfkSwitch] == 1);
    }
}

/**
 * 地图完成、即将保存安全屋实体时调用（换图前最后一个可靠的记录时机）
 * 此时玩家通常仍在服务器中，可以记录所有玩家的阵营（包括闲置者）；
 * 本地主机/换图瞬间若客户端短暂不在游戏内，CapturePlayersToMap 会回退已缓存标识符。
 *
 * 这里同时是判定"过关场景"最可靠的时机：
 *   本 forward 只在"地图已完成、游戏正在保存实体"时触发，
 *   而服务器换图（地图投票 / 管理员 changelevel）走的是另一条路径，不会触发它。
 *   若只依赖 round_end 判定，某些情况下 round_end 不会出现在这条链上，
 *   会导致过关被误判成换图（表现为老玩家被当成都该重新压回旁观者）。
 */
public Action L4D2_OnSavingEntities(int info_changelevel)
{
    DebugLog("[Scenario] === OnSavingEntities 进入 === info_changelevel=%d 有效=%d",
             info_changelevel, IsValidEntity(info_changelevel));

    bool hasChangelevel = IsValidEntity(info_changelevel);

    // 标记本次为过关场景，OnMapStart 会把它转存到 g_bRestoreSkipSpawnCheck
    if (hasChangelevel)
    {
        g_bIsCampaignTransition = true;
        DebugLog("[Scenario] 检测到过关（info_changelevel 实体=%d），本次按过关场景处理", info_changelevel);
    }
    else
    {
        g_bIsCampaignTransition = false;
        DebugLog("[Scenario] OnSavingEntities 触发但 info_changelevel 无效（=%d），按换图场景处理", info_changelevel);
    }

    // ① 过关场景表 coop：在 OnSavingEntities 时抓取（此时闲置者仍是闲置状态）
    delete g_hCoopPlayers;
    g_hCoopPlayers = new StringMap();
    CapturePlayersToMap(g_hCoopPlayers, "OnSavingEntities");

    // 正常 OnSavingEntities 都带有效 info_changelevel；即使实体异常取不到，
    // 只要 coop 抓到玩家也保留过关场景（沿用原行为）。
    if (g_hCoopPlayers.Size > 0)
    {
        g_bIsCampaignTransition = true;
        DebugLog("[Scenario] coop 表已抓取，共 %d 名玩家；等待地图关闭前抓取 unify 表", g_hCoopPlayers.Size);
    }
    else if (hasChangelevel)
    {
        // info_changelevel 有效已经证明是关卡完成；coop 为空只说明此刻没抓到真人玩家，
        // 不能反过来把过关降级成换图。后续 changelevel 阶段会用 unify 兜底记录玩家。
        DebugLog("[Scenario] coop 表为空（OnSavingEntities 时未抓到真人玩家）；保留过关场景标记，等待 changelevel/unify 兜底");
    }
    else
    {
        g_bIsCampaignTransition = false;
        DebugLog("[Scenario] coop 表为空且 info_changelevel 无效，按换图场景处理");
    }

    return Plugin_Continue;
}

/**
 * 地图更换时调用
 * 清理跨图定时器、客户端状态并重置回合状态；
 * 老玩家记录已在 OnSavingEntities / changelevel command → FinalizePlayerTables 阶段完成。
 */
public void OnMapEnd()
{
    DebugLog("[Scenario] === OnMapEnd 进入 === 过关标记=%d 场景标志=%d",
             g_bIsCampaignTransition, g_bRestoreSkipSpawnCheck);

    g_bMapTransition = true;

    // 换图期间没有任何"回合进行中"，清掉标记让 Bot 管理等逻辑暂停
    g_bRoundStart    = false;

    // 客户端状态清理：
    //   - 已断开 slot：整体清空，避免残留状态影响下一位使用者；
    //   - 仍在线 slot：只清与上一张地图绑定的处置状态，保留已重新建立的
    //     g_bIsOldPlayer / g_bBlockedOnce，避免破坏换图重连玩家的身份与拦截标记。
    ResetClientStatesOnMapEnd();

    // ========== 换图清场：回收所有跨图会残留句柄的定时器 ==========
    // 这些定时器都带 TIMER_FLAG_NO_MAPCHANGE，引擎在换图时会把它们丢弃，
    // 但【不会】自动把全局变量置 null，导致 OnMapStart 里基于 null 的
    // 重建判断永远失败（定时器无法重建），所以必须在这里手动清。
    //
    // 这里覆盖的是"换图时尚未跑完"的那一半情况；
    // 正常跑完的定时器已在各自回调里自我回收
    // （如 FinishOldPhase 置空 g_hOldPhaseTimer、tmrBotsUpdate 置空 g_hBotsTimer）。
    delete g_hBotsTimer;        // Bot 数量检查定时器
    delete g_hOldPhaseTimer;    // 老玩家处置阶段：每秒检查定时器
    delete g_hSpawnCheckUnlockTimer;
    g_hSpawnCheckUnlockTimer = null;
    g_bSpawnCheckLocked      = false;
    delete g_hAfkCheckTimer;    // AFK 检测定时器
    delete g_hKickAfkTimer;     // 无操作踢出检查定时器

    // 玩家级定时器：同样带 TIMER_FLAG_NO_MAPCHANGE，跨图会残留句柄，需逐个清理。
    // 其中：
    //   g_hHintTimer         —— 旁观者!join 重复提示
    // 注意：ResetClientStatesOnMapEnd() 只对【已断开】的 slot 做完整清理，
    //       仍在线的玩家不会被清，所以这里必须逐个处理。
    for (int i = 1; i <= MaxClients; i++)
    {
        delete g_hHintTimer[i];
        g_bOldSearching[i] = false;
    }
}

/**
 * 玩家开始连接服务器时调用（最早的时机）
 * 此处清空该 slot 的全部残留记录，保证后续 OnClientAuthorized /
 * OnClientPutInServer 拿到的是干净状态。若放到 OnClientPutInServer 清空，
 * 会连带清掉 OnClientAuthorized 刚判定好的老玩家标记。
 */
public bool OnClientConnect(int client, char[] rejectmsg, int maxlen)
{
    g_bClientDisconnecting[client] = false;
    ResetClientState(client);
    PrepareInitialSpectatorFlow(client);
    return true;
}
/**
 * 玩家授权完成时调用
 * 此时 SteamID / IP 才可用，是判定"老玩家"唯一可靠的时机
 * （OnClientPutInServer 阶段 AuthId 可能尚未就绪，会导致漏判）
 */
public void OnClientAuthorized(int client, const char[] auth)
{
    if (IsFakeClient(client))
        return;

    // 首次进服旁观者流程：尽早准备（OnMapStart 可能在连接期间清过一次，这里补回）。
    PrepareInitialSpectatorFlow(client);

    // 缓存 identifier，供地图关闭时 unify 抓取使用
    g_sCachedIdentifier[client][0] = '\0';
    g_bCachedValid[client]         = GetPlayerIdentifier(client, g_sCachedIdentifier[client], sizeof(g_sCachedIdentifier[]));
    if (g_bCachedValid[client])
    {
        DebugLog("[Auth] client=%d 标识符缓存成功：%s（match_mode=%d，auth=%s）",
                 client, g_sCachedIdentifier[client], g_iCvars[Cvar_OldPlayerMatchMode], auth);
    }
    else
    {
        DebugLog("[Auth] client=%d 标识符缓存失败（match_mode=%d，auth=%s）",
                 client, g_iCvars[Cvar_OldPlayerMatchMode], auth);
    }

    int recordedTeam               = GetRecordedTeam(client);
    if (recordedTeam == 0)
        return;

    // 【功能开关】自动阵营处理关闭时不认老玩家，直接交由游戏本身处理
    if (!IsAutoFactionAllowed())
        return;

    // 本图的老玩家处置已经结束（例如该玩家连接极慢，等他验证完成时窗口已经关闭）
    // → 不再认他为老玩家，直接交给新玩家处置模块处理。
    if (g_bOldPhaseDone)
    {
        DebugLog("[OldPhase] client=%d 验证完成时老玩家处置已结束，交由新玩家处置模块（记录阵营=%d）",
                 client, recordedTeam);
        return;
    }

    g_bIsOldPlayer[client]      = true;
    g_bOldPlayerPending[client] = true;    // 处置模块已接手，等 ChangeTeam(0) 或检查定时器兜底
    g_iOldRecordedTeam[client]  = recordedTeam;

    DebugLog("[OldPhase] client=%d 判定为老玩家，记录阵营=%d 场景=%s（老玩家处置状态=%d）",
             client, recordedTeam, IsCampaignScenario() ? "过关" : "换图", g_iOldPhaseState);
}

/**
 * 玩家成功进入服务器时调用（实体已初始化）
 */
public void OnClientPutInServer(int client)
{
    // slot 状态已在 OnClientConnect 清空（此时 g_bIsOldPlayer 已由 OnClientAuthorized 判定）
    g_bClientDisconnecting[client] = false;

    // 进入服务器即视为活跃
    MarkPlayerActive(client);

    if (IsFakeClient(client))
    {
        // Bot 的阵营变更同样不需要插件干预
        g_bBlockedOnce[client] = true;
        return;
    }

    // 用第一个真实玩家取得 CTerrorPlayer vtable，建立引擎级 jointeam Hook。
    SetupJoinTeamDetour(client);

    // ★ 首次进服旁观者视角：
    //   只对“本次连接首次被放到 1 号旁观者阵营”的玩家设置一次初始视角，普通闲置(2 -> 1)
    //   不会触发。真正的处理由 Event_PlayerTeam（首次 0/未分配 -> 1）触发；
    //   若 ChangeTeam/player_team 先于本回调到达（实测会发生），OnClientConnect /
    //   OnClientAuthorized 已提前准备好 flow，且 Event_PlayerTeam 对 oldteam=0 也有兜底。
    //     - 先等 player_connect_full（引擎在此阶段完成开场锁定/未锁定判定）；
    //     - 若已被开场锁定，则等待 CBasePlayer::UnlockPlayer Post 后处理一次；
    //     - 若未锁定，则 RequestFrame 等当前 FinishClientPutInServer 完成后处理一次；
    //     - 不设重试/保护定时器，完全由事件与 RequestFrame 驱动。
    //   注意：已经由更早的 Event/ConnectFull 置好的 pending/full 状态必须保留，不能在此清掉。
    PrepareInitialSpectatorFlow(client);

    // 极端情况：玩家在 OnClientPutInServer 之前就已经被放到旁观者（0->1 事件已过去），
    // 且不是老玩家（老玩家由 OldPhase 流程负责），这里补触发一次初始视角流程；
    // 若 Event 已处理，pending=true，Begin 会直接返回，不会重复。
    if (!g_bIsOldPlayer[client] && GetClientTeam(client) == TEAM_SPECTATOR)
        BeginInitialSpectatorView(client, "OnClientPutInServer");

    // ========================================================================
    // 【功能开关】自动阵营处理被关闭时（All_round_auto_faction_enable=0）：
    // 不排处置、不排自动分配、不动任何标记，玩家的阵营完全由游戏本身决定。
    // ========================================================================
    if (!IsAutoFactionAllowed())
        return;

    // 老玩家一律不进入新玩家处置模块：
    //   1) 先拦掉引擎的自动分配（避免他进服瞬间就被塞进生还者）
    //   2) 真正的处置由 ChangeTeam(0) 钩子触发（见 DD_CCSPlayer_ChangeTeam_Pre）
    //
    // 【关键】这里必须主动排一次处置，不能只依赖钩子的信号：
    //   实测两个玩家同时进服时，序号靠后的那个玩家的 ChangeTeam(0) 会先于
    //   OnClientPutInServer 到达（此时 g_bIsOldPlayer 还没置位，钩子走的是
    //   "新玩家"分支，只把阵营改成旁观者，不会排处置）。
    //   等 OnClientPutInServer 把他认成老玩家时，ChangeTeam(0) 这个信号已经用掉了，
    //   若只等钩子，该玩家会一直停在旁观者 —— 表现为"只有连接最快的那个闲置者
    //   成功接管 Bot，其他闲置者全被留在旁观者"。
    //   HandleOldPlayerRole 自带重复进入保护（TAG_OLD_PROCESSED / g_bOldSearching），
    //   所以这里主动排一次是安全的：钩子先到就由钩子处理，钩子没到就由这里处理。
    if (g_bIsOldPlayer[client])
    {
        // incoming=1 表示引擎的 ChangeTeam(0) 已经先于本回调到达（钩子走的是
        // "新玩家"分支，只改了阵营、没有排处置）；incoming=0 表示钩子还没到。
        // 两种顺序都由下面这一次排程兜住。
        int incoming           = g_bBlockedOnce[client];
        g_bBlockedOnce[client] = true;

        DebugLog("[OldPhase] client=%d 老玩家进服（引擎 ChangeTeam 已先到达=%d），排程处置", client, incoming);
        CreateTimer(0.0, Timer_OldPlayerDeferred, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
        return;
    }

    // 新玩家：老玩家处置限制解除前不分配，解除后按新玩家流程处理
    if (IsOldPhaseRestrictionActive())
    {
        // ★ 这里不能用 g_bBlockedOnce：
        //   它的语义是"钩子已经拦过一次"，一旦在钩子之外置位，
        //   紧接着的 ChangeTeam(0) 会被钩子直接放行（blocked=1 早退），
        //   引擎随即自行把玩家分配进生还者 ——
        //   实测连接最快的那名玩家就是这样绕过了旁观者等待。
        //   改用独立标记后，ChangeTeam(0) 仍会被钩子改写成旁观者，
        //   引擎因此认为他已不属于"未分配"，不会再走 JoinNewPlayer。
        g_bDeferAssign[client] = true;
        DebugLog("[OldPhase] client=%d 新玩家在处置阶段进服，暂缓分配", client);
        return;
    }

    // 分配策略为 0（不分配）：让玩家留在旁观者，并给出如何手动加入阵营的提示
    if (g_iCvars[Cvar_AutoFaction] == 0)
    {
        CreateTimer(3.0, Timer_DelayedSpectatorHint, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
        return;
    }

    // 兜底处理：确保中途加入的玩家被正确处理（引擎可能未走 ChangeTeam 路径）
    CreateTimer(1.0, Timer_BlockAutoAssign, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);

    // 延迟5秒检查 Bot 数量，确保闲置者附属的 Bot 已完全初始化后再统计
    // 防止过关时后续玩家以闲置状态加入后，SpawnCheck 未统计到该 Bot 导致数量过多
    if (g_bRoundStart)
    {
        delete g_hBotsTimer;
        g_hBotsTimer = CreateTimer(5.0, tmrBotsUpdate, _, TIMER_FLAG_NO_MAPCHANGE);
    }
}

/**
 * 读取该玩家在记录表中的上一关阵营
 * @return 记录到的阵营，没有记录返回 0
 */
int GetRecordedTeam(int client)
{
    if (g_hOldPlayerTeams == null || g_iCvars[Cvar_OldPlayerMatchMode] == 0)
        return 0;

    char identifier[64];
    int  recordedTeam;
    if (GetPlayerIdentifier(client, identifier, sizeof(identifier)) && g_hOldPlayerTeams.GetValue(identifier, recordedTeam))
        return recordedTeam;

    return 0;
}

/**
 * 延迟清除老玩家记录的定时器回调
 * 玩家断开 1 秒后触发；若此时处于地图切换（g_bMapTransition=true）或老玩家处置阶段
 * 尚未结束（IsOldPhaseActive()），则保留记录、不清除
 * 换图时 TIMER_FLAG_NO_MAPCHANGE 也会直接丢弃定时器，双重保险
 */
public Action Timer_ClearOldPlayerMark(Handle timer, DataPack pack)
{
    if (g_bMapTransition || IsOldPhaseActive())
    {
        delete pack;
        return Plugin_Stop;
    }

    pack.Reset();
    char identifier[64];
    pack.ReadString(identifier, sizeof(identifier));
    delete pack;

    if (g_hOldPlayerTeams != null)
        g_hOldPlayerTeams.Remove(identifier);

    return Plugin_Stop;
}

/**
 * 玩家断开连接时调用
 * 清理该玩家的缓存与状态，并按需延迟检查 Bot 数量
 */
public void OnClientDisconnect(int client)
{
    if (!IsFakeClient(client))
    {
        DebugLog("[断开] client=%d 标识符=%s（地图切换中=%d，过关标记=%d，老玩家阶段=%d）",
                 client, g_sCachedIdentifier[client], g_bMapTransition, g_bIsCampaignTransition, g_iOldPhaseState);
    }

    g_bCachedValid[client] = false;

    // 清空该玩家（含该 slot）的全部记录：所有标记位、g_bBlockedOnce、
    // g_bNeedGoAway、各提示/AFK 定时器与计时等。
    // 不清空会让下一位占用同一 slot 的玩家继承这些标记，导致其不被拦截到旁观者，
    // 或老玩家处置流程被直接跳过。
    ResetClientState(client);
    // 已进入断开流程：之后引擎可能再补一次 ChangeTeam(0) 收尾，不能按新玩家初始化处理
    g_bClientDisconnecting[client] = true;

    // 断开连接时，延迟1秒再决定是否清除老玩家标记
    // 换图时 OnMapEnd 会设置 g_bMapTransition=true，且 TIMER_FLAG_NO_MAPCHANGE 会丢弃定时器；
    // 老玩家处置阶段尚未结束时回调也会保留记录；
    // 仅玩家主动断开（不换图）、且处置阶段已结束时，定时器才会真正清除记录。
    if (!IsFakeClient(client) && g_hOldPlayerTeams != null)
    {
        char identifier[64];
        if (GetPlayerIdentifier(client, identifier, sizeof(identifier)))
        {
            DataPack pack = new DataPack();
            pack.WriteString(identifier);
            CreateTimer(1.0, Timer_ClearOldPlayerMark, pack, TIMER_FLAG_NO_MAPCHANGE);
        }
    }

    if (IsFakeClient(client))
        return;

    // 真人玩家断开时，延迟检查 Bot 数量，及时补充空位
    if (g_bRoundStart)
    {
        delete g_hBotsTimer;
        g_hBotsTimer = CreateTimer(1.0, tmrBotsUpdate, _, TIMER_FLAG_NO_MAPCHANGE);
    }
}

// ==================== 事件回调 ====================

/**
 * 回合开始事件
 * 标记回合状态为进行中
 */
void Event_RoundStart(Event event, const char[] name, bool dontBroadcast)
{
    g_bRoundStart = true;
}

/**
 * 玩家/Bot 生成事件
 * 生还者队伍有实体生成时，延迟2秒检查 Bot 数量
 * 同时清除鬼魂状态（防止某些情况下生成后为鬼魂）
 */
void Event_PlayerSpawn(Event event, const char[] name, bool dontBroadcast)
{
    int client = GetClientOfUserId(event.GetInt("userid"));
    if (!client || !IsClientInGame(client))
        return;

    // ========================================================================
    if (GetClientTeam(client) != TEAM_SURVIVOR)
        return;

    // 延迟检查 Bot 数量，避免生成瞬间状态不稳定导致误判
    delete g_hBotsTimer;
    g_hBotsTimer = CreateTimer(2.0, tmrBotsUpdate, _, TIMER_FLAG_NO_MAPCHANGE);

    // 清除鬼魂状态，防止某些情况下生成后仍残留鬼魂标记
    SetEntProp(client, Prop_Send, "m_isGhost", 0);
}

/**
 * 玩家死亡事件
 * - 被闲置玩家附属的 Bot 死亡：让闲置玩家立即接管该 Bot
 * - 生还者真人玩家死亡：提示可使用 !join2 接管 Bot
 */
void Event_PlayerDeath(Event event, const char[] name, bool dontBroadcast)
{
    int client = GetClientOfUserId(event.GetInt("userid"));
    if (!client || !IsClientInGame(client))
        return;

    // bots 整合：如果死亡的是被闲置玩家附属的 Bot，让闲置玩家接管该 Bot
    if (IsFakeClient(client) && GetClientTeam(client) == TEAM_SURVIVOR)
    {
        int player = GetIdlePlayerOfBot(client);
        if (player && IsClientInGame(player) && !IsFakeClient(player) && GetClientTeam(player) == TEAM_SPECTATOR)
        {
            SetHumanSpec(client, player);
            TakeOverBot(player);
            return;
        }
    }

    // 生还者真人玩家死亡时提示可以使用 !join2 接管机器人
    if (!IsFakeClient(client) && GetClientTeam(client) == TEAM_SURVIVOR)
    {
        TPrintHint(client, "Join2Hint");
    }
}

/**
 * 让玩家回到闲置状态（附属到生还者 Bot）
 *
 * 【时序要求】闲置指令只能在玩家【已经位于生还者队伍】时才有效。
 *   L4D_GoAwayFromKeyboard 的作用是把"生还者"转成"闲置者"；
 *   若在玩家还处于队伍 0（未分配）/ 旁观者时就发，指令会被引擎忽略，
 *   玩家最终停在旁观者（实测现象：绑定 Bot 已建立，但结算时阵营始终是 0/1）。
 *   因此这里先确认队伍，未就位则延迟重试，最多 GOAWAY_MAX_RETRY 次。
 *
 * @param client 目标玩家
 */
void ForceGoAwayFromKeyboard(int client)
{
    g_bNeedGoAway[client]  = true;
    g_iGoAwayRetry[client] = 0;

    if (GetClientTeam(client) == TEAM_SURVIVOR)
    {
        // 已在生还者队伍，立即（0.2 秒后）执行
        DebugLog("[ForceGoAway] client=%d 已在生还者队伍，排程 0.2 秒后执行闲置指令", client);
        CreateTimer(0.2, Timer_ForceGoAwayFromKeyboard, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
        return;
    }

    // 尚未落在生还者队伍（多为换图重连瞬间的"未分配"状态）：启动重复重试定时器
    DebugLog("[ForceGoAway] client=%d 当前阵营=%d 尚未就位于生还者，延迟等待后再执行闲置指令",
             client, GetClientTeam(client));
    CreateTimer(GOAWAY_RETRY_INTERVAL, Timer_RetryGoAwayWhenSurvivor, GetClientUserId(client),
                TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
}

/**
 * 等待玩家落到生还者队伍后再执行闲置指令的重复重试定时器
 * 每 GOAWAY_RETRY_INTERVAL 秒检查一次，最多 GOAWAY_MAX_RETRY 次；
 * 落到生还者队伍后停止重复并排程执行闲置，超时则放弃并清除 g_bNeedGoAway。
 */
public Action Timer_RetryGoAwayWhenSurvivor(Handle timer, int userid)
{
    int client = GetClientOfUserId(userid);
    if (!client || !IsClientInGame(client) || IsFakeClient(client))
        return Plugin_Stop;

    // 玩家已不再是闲置目标（被处置/被清除）则停止
    if (!g_bNeedGoAway[client])
        return Plugin_Stop;

    // 已落到生还者队伍 → 执行闲置指令
    if (GetClientTeam(client) == TEAM_SURVIVOR)
    {
        DebugLog("[ForceGoAway] client=%d 已就位于生还者队伍，补发闲置指令（重试第 %d 次）",
                 client, g_iGoAwayRetry[client] + 1);
        g_iGoAwayRetry[client] = 0;
        CreateTimer(0.2, Timer_ForceGoAwayFromKeyboard, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
        return Plugin_Stop;
    }

    g_iGoAwayRetry[client]++;

    if (g_iGoAwayRetry[client] >= GOAWAY_MAX_RETRY)
    {
        DebugLog("[ForceGoAway] client=%d 等待生还者队伍超时（阵营=%d），放弃闲置转换",
                 client, GetClientTeam(client));
        g_bNeedGoAway[client]  = false;
        g_iGoAwayRetry[client] = 0;
        return Plugin_Stop;
    }

    return Plugin_Continue;
}

forward void TryBootstrapStartupSurvivorBots(int client, const char[] reason);

/**
 * 玩家完全连接（player_connect_full）：
 * 引擎在此时（SIGNONSTATE_FULL）才触发 OnPlayerFullyConnected → LockPlayerInPlace，
 * 因此首次进服被放到旁观者的玩家，要等本事件之后才能判断：
 *   - 已被开场锁定 → 等 CBasePlayer::UnlockPlayer Post 后一次性设置视角；
 *   - 未锁定       → RequestFrame 后一次性设置视角。
 */
void Event_PlayerConnectFull(Event event, const char[] name, bool dontBroadcast)
{
    int client = GetClientOfUserId(event.GetInt("userid"));
    if (client < 1 || client > MaxClients || IsFakeClient(client))
        return;

    g_bClientFullyConnected[client] = true;

    if (g_bClientDisconnecting[client] || !IsClientInGame(client))
        return;

    // 开局补 Bot：不依赖首位玩家最终进入哪个阵营（旁观者/感染者/生还者均可触发）。
    // 必须在初始旁观视角之前执行，成功后初始视角会直接找到生还者 Bot。
    TryBootstrapStartupSurvivorBots(client, "player_connect_full");

    if (g_bInitialSpectatorFlow[client] && g_bInitialSpectatorPending[client])
        TryQueueInitialSpectatorAfterConnect(client, "player_connect_full");
}

/**
 * 玩家队伍变更事件（player_team）
 * 用于首次旁观者判定、过关闲置者自动闲置、缓存事件触发时的阵营与清理提示计时。
 * 注意：事件在引擎真正更新 GetClientTeam() 之前触发，不能在此用 GetClientTeam() 判断新队伍。
 */
void Event_PlayerTeam(Event event, const char[] name, bool dontBroadcast)
{
    int client = GetClientOfUserId(event.GetInt("userid"));
    if (!client || !IsClientInGame(client) || IsFakeClient(client))
        return;
    if (g_bClientDisconnecting[client])
        return;

    int newTeam = event.GetInt("team");
    int oldTeam = event.GetInt("oldteam");

    // 首次进服旁观者标记：
    //   - 进入生还者/感染者后清除，此后普通闲置(2 -> 1)不再触发初始视角设置；
    //   - 仅在“本次连接首次被放到 1 号旁观者”时触发一次性初始视角
    //     （0/未分配 -> 1，或老玩家初始/超时被收尾到旁观者）；
    //     之后任何 2 -> 1 的真实闲置都不会进入。
    if (newTeam == TEAM_SURVIVOR || newTeam == TEAM_INFECTED)
    {
        g_bInitialSpectatorFlow[client] = false;
        g_bInitialSpectatorPending[client] = false;
    }
    else if (newTeam == TEAM_SPECTATOR && oldTeam != TEAM_SPECTATOR
             && (g_bInitialSpectatorFlow[client] || oldTeam == TEAM_UNASSIGNED))
    {
        // 引擎 CBasePlayer::ChangeTeam() 会先 FireEvent("player_team") 再更新队伍，
        // 且实测 0 -> 1 事件可能早于 OnClientPutInServer 到达。
        // 因此 oldTeam==0 的首次旁观事件直接视为初始旁观者，补建 flow 后进入一次性流程；
        // 不在这里读 GetClientTeam()（此时它仍可能是旧值 0）。
        if (!g_bInitialSpectatorFlow[client])
        {
            g_bInitialSpectatorFlow[client] = true;
            g_bInitialSpectatorPending[client] = false;
        }
        BeginInitialSpectatorView(client, "Event_PlayerTeam");
    }

    if (newTeam == TEAM_SURVIVOR || newTeam == TEAM_INFECTED)
        ClearJoinMarks(client);

    DebugLog("[PlayerTeam] client=%d %d -> %d auto=%d old=%d blocked=%d tags=%d",
             client, oldTeam, newTeam, g_bAutoTeamChange[client], g_bIsOldPlayer[client],
             g_bBlockedOnce[client], g_iTags[client]);

    // 缓存事件触发前的实时阵营（player_team 早于 GetClientTeam() 更新，因此这里记录的是变更前阵营；
    // 后续 OnSavingEntities / changelevel command 安全阶段会由 CapturePlayersToMap 重新抓取刷新）。
    g_iCachedFaction[client] = GetRealFaction(client);
    if (!g_bCachedValid[client])
        g_bCachedValid[client] = GetPlayerIdentifier(client, g_sCachedIdentifier[client], sizeof(g_sCachedIdentifier[]));

    // 玩家主动离开旁观者队伍（非首次进服切队），停止持续提示
    if (oldTeam != 0 && newTeam != TEAM_SPECTATOR)
    {
        delete g_hHintTimer[client];
        g_iHintCounter[client] = 0;
    }

    // ========================================================================
    // 过关 · 闲置者老玩家：首次加入生还者 → 插件为他自动闲置
    //
    // 这是"不控制其阵营"方案的唯一后续接点：
    //   引擎按过渡信息把他放回生还者队伍（ChangeTeam 落到 2）→ 触发本事件，
    //   插件在此时执行 go_away_from_keyboard，把他变回闲置者。
    //
    // 只处理 OLD_MODE_IDLE：
    //   过关·生还者老玩家用的是 OLD_MODE_SURVIVOR（自己找 Bot 接管），
    //   换图场景也是各自不同的模式，都不会误入这里。
    //   g_iOldMode 在 FinishOldPlayer 时先被清空；若引擎稍后才恢复生还者，
    //   HandleOldPlayerByRecordedTeam 会在结束前重新置为 OLD_MODE_IDLE，本段消费一次后清零。
    // ========================================================================
    if (g_iOldMode[client] == OLD_MODE_IDLE
        && newTeam == TEAM_SURVIVOR && oldTeam != TEAM_SURVIVOR)
    {
        DebugLog("[OldPhase] client=%d 过关·闲置者老玩家已进入生还者（%d -> %d），插件为其自动闲置",
                 client, oldTeam, newTeam);

        g_iOldMode[client] = OLD_MODE_NONE;
        ForceGoAwayFromKeyboard(client);
    }

    // 其它待闲置（g_bNeedGoAway=true）的玩家由 ForceGoAwayFromKeyboard 及其重试定时器处理；
    // 这里不再清标志或重复排程，避免取消已经安排的闲置转换。

    // 如果是本插件自动触发的队伍变更，忽略并清除标记，防止递归
    if (g_bAutoTeamChange[client])
    {
        g_bAutoTeamChange[client] = false;
        return;
    }

    // 新玩家阵营分配由 ChangeTeam 钩子统一触发，不在此处处理
}

// ==================== 提示定时器 ====================

/**
 * 延迟旁观者提示定时器回调
 * 玩家完全连接并被移至旁观者后延迟 3 秒触发，确保 PrintHintText 有效。
 * 首次提示后启动每 5 秒重复的提示定时器，后续再提示 5 次（含首次共 6 次，约 28 秒）。
 */
Action Timer_DelayedSpectatorHint(Handle timer, int userid)
{
    int client = GetClientOfUserId(userid);
    if (!client || !IsClientInGame(client) || IsFakeClient(client))
        return Plugin_Stop;

    // 玩家已不在旁观者，不提示
    if (GetClientTeam(client) != TEAM_SPECTATOR)
        return Plugin_Stop;

    // 触发一次提示
    PrintSpectatorHint(client);
    g_iHintCounter[client] = 1;

    // 启动重复提示定时器（每 5 秒一次；连同本次共提示 6 次）
    // 本函数自身就是一个定时器回调，所以这里只置空旧句柄、不 delete
    // （在回调内销毁定时器会触发 "Invalid timer handle ... during timer end"）。
    g_hHintTimer[client]   = null;
    g_hHintTimer[client]   = CreateTimer(5.0, Timer_ShowSpectatorHint, userid, TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
    return Plugin_Stop;
}

/**
 * 旁观者提示重复定时器回调
 * 向仍在旁观者的玩家周期性提示如何加入阵营；
 * 连同首次提示共 6 次（约 28 秒），或玩家离开旁观者/断开连接时提前停止。
 */
Action Timer_ShowSpectatorHint(Handle timer, int userid)
{
    int client = GetClientOfUserId(userid);
    if (!client || !IsClientInGame(client) || IsFakeClient(client))
    {
        return Plugin_Stop;
    }

    // 如果玩家已不在旁观者队伍，停止提示
    if (GetClientTeam(client) != TEAM_SPECTATOR)
    {
        g_hHintTimer[client] = null;
        return Plugin_Stop;
    }

    PrintSpectatorHint(client);
    g_iHintCounter[client]++;

    // 连同首次提示共 6 次后停止（首次在 3 秒，之后每 5 秒一次，末次约 28 秒）
    if (g_iHintCounter[client] >= 6)
    {
        g_hHintTimer[client] = null;
        return Plugin_Stop;
    }

    return Plugin_Continue;
}

// ==================== CVar 变更回调 ====================

/**
 * 插件自定义 CVar 发生变更时的统一回调
 * 先刷新缓存，再处理阵营上限修正、survivor_limit 同步、AFK 锁定等副作用。
 */
void OnCvarChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
    // 先更新所有缓存值
    UpdateCvars();

    if (convar == g_hCvars[Cvar_Cooldown])
    {
        // 冷却时间已由 UpdateCvars 更新，无需特殊处理
    }
    else if (convar == g_hCvars[Cvar_MaxInfected])
    {
        if (g_bLockInfectedCvar)
        {
            UpdateServerNowPlayers();
            return;
        }

        int  targetValue         = StringToInt(newValue);
        int  currentInfected     = GetInfectedPlayerCount();    // 当前真实感染者玩家数量
        int  maxServer           = g_iCvars[Cvar_MaxServerPlayers];
        int  survivorLimit       = g_iCvars[Cvar_MaxSurvivor];
        int  spectatorLimit      = g_iCvars[Cvar_MaxSpectator];    // 旁观者预留槽位也占用服务器总人数上限

        int  finalValue          = targetValue;
        bool bServerMaxTriggered = false;
        bool bLimitTriggered     = false;

        // 1. 先应用服务器总人数上限限制（高优先级）
        if (maxServer > 0 && finalValue + survivorLimit + spectatorLimit > maxServer)
        {
            finalValue = maxServer - survivorLimit - spectatorLimit;
            if (finalValue < 0) finalValue = 0;
            bServerMaxTriggered = true;
        }

        // 2. 再应用感染者阵营下限保护（不能低于当前真实人数，避免踢出真人）
        if (finalValue < currentInfected)
        {
            finalValue      = currentInfected;
            bLimitTriggered = true;
        }

        // 3. 如果下限保护导致又超过服务器总上限，强制服从总上限（此时允许暂时低于当前真实人数）
        if (maxServer > 0 && finalValue + survivorLimit + spectatorLimit > maxServer)
        {
            finalValue = maxServer - survivorLimit - spectatorLimit;
            if (finalValue < 0) finalValue = 0;
            bServerMaxTriggered = true;
            bLimitTriggered     = false;
        }

        // 如果最终值与目标值不同，说明触发了保护机制，需要修正 CVar
        if (finalValue != targetValue)
        {
            g_bLockInfectedCvar = true;
            g_hCvars[Cvar_MaxInfected].SetInt(finalValue);
            g_bLockInfectedCvar = false;

            if (bServerMaxTriggered)
            {
                TPrintChatAll("PrefixWarning", "ServerMaxWarning", maxServer);
            }
            else if (bLimitTriggered)
            {
                TPrintChatAll("PrefixWarning", "InfectedMin");
            }

            UpdateServerNowPlayers();
            return;
        }

        UpdateServerNowPlayers();
    }
    else if (convar == g_hCvars[Cvar_MaxSurvivor])
    {
        if (g_bLockSurvivorCvar)
            return;

        int targetMax     = StringToInt(newValue);
        int currentPlayer = GetSurvivorPlayerCount();
        int maxServer     = g_iCvars[Cvar_MaxServerPlayers];
        int infected      = g_iCvars[Cvar_MaxInfected];
        int spectator     = g_iCvars[Cvar_MaxSpectator];

        int  finalValue          = targetMax;
        bool bServerMaxTriggered = false;
        bool bLimitTriggered     = false;

        // 1. 服务器总人数上限
        if (maxServer > 0 && finalValue + infected + spectator > maxServer)
        {
            finalValue = maxServer - infected - spectator;
            if (finalValue < 0) finalValue = 0;
            bServerMaxTriggered = true;
        }

        // 2. 不能低于当前生还者玩家数量（含带 id 的闲置 Bot）
        if (finalValue < currentPlayer)
        {
            finalValue      = currentPlayer;
            bLimitTriggered = true;
        }

        // 3. 下限保护若再次超过服务器总人数上限，仍以服务器总上限为准
        if (maxServer > 0 && finalValue + infected + spectator > maxServer)
        {
            finalValue = maxServer - infected - spectator;
            if (finalValue < 0) finalValue = 0;
            bServerMaxTriggered = true;
            bLimitTriggered     = false;
        }

        if (finalValue != targetMax)
        {
            g_bLockSurvivorCvar = true;
            g_hCvars[Cvar_MaxSurvivor].SetInt(finalValue);
            g_bLockSurvivorCvar = false;

            if (bServerMaxTriggered)
                TPrintChatAll("PrefixWarning", "ServerMaxWarning", maxServer);
            else if (bLimitTriggered)
                TPrintChatAll("PrefixWarning", "SurvivorMin");
        }

        SyncSurvivorLimitToTarget();
        if (g_bRoundStart)
        {
            SpawnCheck();
            delete g_hBotsTimer;
            g_hBotsTimer = CreateTimer(0.5, tmrBotsUpdate, _, TIMER_FLAG_NO_MAPCHANGE);
        }

        UpdateServerNowPlayers();
    }
    else if (convar == g_hCvars[Cvar_SurvivorTarget])
    {
        // 不再与 max 互相锁定：
        // - target 的值保持用户配置值；
        // - 只有当 max 更大时，实际生效值才静默跟随 max。
        SyncSurvivorLimitToTarget();

        if (g_bRoundStart)
        {
            SpawnCheck();
            delete g_hBotsTimer;
            g_hBotsTimer = CreateTimer(0.5, tmrBotsUpdate, _, TIMER_FLAG_NO_MAPCHANGE);
        }
    }
    else if (convar == g_hCvars[Cvar_MaxSpectator])
    {
        // 旁观者人数同样计入 All_round_server_max_players 的总数上限。
        //   三者之和（生还者 + 感染者 + 旁观者）不得超过该上限；
        //   若本次设置让它超了，就修正"刚被改的这个 cvar"本身 ——
        //   与另外两个 cvar 的处理方式一致（谁被改就修正谁）。
        //   修正后 SetInt 会再触发一次本回调，此时值已合法，不会重复修正。
        int maxServer = g_iCvars[Cvar_MaxServerPlayers];
        int target    = StringToInt(newValue);

        if (maxServer > 0)
        {
            int remain = maxServer - g_iCvars[Cvar_MaxSurvivor] - g_iCvars[Cvar_MaxInfected];
            if (remain < 0) remain = 0;

            if (target > remain)
            {
                g_hCvars[Cvar_MaxSpectator].SetInt(remain);
                TPrintChatAll("PrefixWarning", "ServerMaxWarning", maxServer);
            }
        }

        UpdateServerNowPlayers();
    }
    else if (convar == g_hCvars[Cvar_AfkTimeoutOverride])
    {
        HandleAfkOverrideChanged();
    }
}

// ============================================================
// 创建所有自定义 CVar
// ============================================================
void CreateConVars()
{
    // 注册版本号 CVar（只读，用于服务器查询）
    CreateConVar("all_round_team_manager_version", PLUGIN_VERSION, "All_round_team_manager 整合插件版本", FCVAR_NOTIFY | FCVAR_DONTRECORD);

    // ---- 核心阵营管理 ----
    g_hCvars[Cvar_Cooldown]            = CreateConVar("All_round_cooldown", "0.2", "=== 所有命令的共享冷却时间（秒）（至少0.2以防止恶意循环指令） === ", CVAR_FLAGS, true, 0.2);
    g_hCvars[Cvar_MaxInfected]         = CreateConVar("All_round_Infection_number_of_players", "0", "=== 感染者阵营最多能有几名玩家（0：禁用sm_join3） === \n=== 战役模式须配合control_zombies（或All_round_control_zombies）使用，否则一旦有玩家扮演感染者会导致服务器崩溃！  === ", CVAR_FLAGS, true, 0.0);
    g_hCvars[Cvar_MaxSurvivor]         = CreateConVar("All_round_survivor_number_of_players", "4", "=== 生还者阵营最多能有几名真人玩家（0：禁止玩家加入生还者） === ", CVAR_FLAGS, true, 0.0, true, float(MaxClients));
    g_hCvars[Cvar_SurvivorTarget]      = CreateConVar("All_round_survivor_target_number_of_players", "4", "=== 生还者阵营配置的生还者总数（真人+Bot）（实际生效值取 number_of_players 与 target_number_of_players 的较大值） === ", CVAR_FLAGS, true, 0.0, true, float(MaxClients));
    g_hCvars[Cvar_MaxSpectator]        = CreateConVar("All_round_spectator_number_of_players", "0", "=== 给旁观者阵营预留几个额外的观战位 === ", CVAR_FLAGS, true, 0.0, true, float(MaxClients));
    g_hCvars[Cvar_MaxServerPlayers]    = CreateConVar("All_round_server_max_players", "0", "=== 服务器允许的玩家总数上限（0：不限制），超过将自动修正阵营上限 === \n=== 此项限制阵营玩家上限设置，各阵营玩家设置总和超过此值时，会自动修正 === ", CVAR_FLAGS, true, 0.0);

    g_hCvars[Cvar_AutoFactionEnable]   = CreateConVar("All_round_auto_faction_enable", "1", "=== 自动阵营处理总开关（0：进服拦截/老玩家处置/新玩家分配均不运行，玩家阵营交由游戏本身处理 | 1：启用） === \n=== 对抗和药役也适配这项功能，可以防止连接更快的玩家抢位 === ", CVAR_FLAGS, true, 0.0, true, 1.0);
    g_hCvars[Cvar_AutoFaction]         = CreateConVar("All_round_automatic_faction", "1", "=== 新玩家处置模块：为进服玩家分配阵营的策略（0：不分配（进服玩家保持旁观者） | 1：生还者优先 | 2：感染者优先 | 3：平均（人少的一方优先）） === ", CVAR_FLAGS, true, 0.0, true, 3.0);
    g_hCvars[Cvar_OldProcessCheckTime] = CreateConVar("All_round_old_process_check_time", "120", "=== 老玩家处置阶段最多持续多少秒（到点后仍未完成处置的老玩家转新玩家流程） === ", CVAR_FLAGS, true, 0.0);
    g_hCvars[Cvar_OldProcessCalmTime]  = CreateConVar("All_round_old_process_calm_time", "45", "=== 老玩家处置阶段达到多少秒后，解禁阵营变更、闲置、sm 指令与离开安全区（若生还者已先离开安全区则立即解禁，不再等待此时间） === ", CVAR_FLAGS, true, 0.0);
    g_hCvars[Cvar_OldPlayerMatchMode]  = CreateConVar("All_round_old_player_match_mode", "1", "=== 根据什么记录老玩家的阵营（1：Steamid | 2：IP（适用于盗版服务器） | 0：关闭） === ", CVAR_FLAGS, true, 0.0, true, 2.0);

    // ---- 装备分配 ----
    g_eWeapon[0].Flags                 = CreateConVar("All_round_give_slot0", "0", "=== 主武器给什么 ===  \n=== 0：不给 | 131071：所有 | 7：微冲 | 1560：霰弹 | 30720：狙击 | 31：Tier1 | 32736：Tier2 | 98304：M60/榴弹发射器 === ", CVAR_FLAGS);
    g_eWeapon[1].Flags                 = CreateConVar("All_round_give_slot1", "0", "=== 副武器给什么 ===  \n=== 0：不给 | 131071：所有（如果选中了近战且该近战在当前地图上未解锁,则会随机给一把） === ", CVAR_FLAGS);
    g_eWeapon[2].Flags                 = CreateConVar("All_round_give_slot2", "0", "=== 投掷物给什么 ===  \n=== 0：不给 | 7：所有 === ", CVAR_FLAGS);
    g_eWeapon[3].Flags                 = CreateConVar("All_round_give_slot3", "0", "=== 医疗品给什么 ===  \n=== 0：不给 | 15：所有 === ", CVAR_FLAGS);
    g_eWeapon[4].Flags                 = CreateConVar("All_round_give_slot4", "0", "=== 药品给什么 ===  \n=== 0：不给 | 3：所有 === ", CVAR_FLAGS);
    g_hCvars[Cvar_GiveType]            = CreateConVar("All_round_give_type", "0", "=== 根据什么来给玩家装备 ===  \n=== 0：不给 1：每个槽位的设置 | 2：按其他存活生还者的主武器平均质量（仅主武器；副武器仍走槽位配置） === ", CVAR_FLAGS);
    g_hCvars[Cvar_GiveTime]            = CreateConVar("All_round_give_time", "1", "=== 什么时候给玩家装备 ===  \n=== 0：每次出生时 | 1：只在本插件创建Bot时 === ", CVAR_FLAGS);

    // ---- AFK 自动移至旁观者 ----
    // 注意本项【故意不使用 CVAR_FLAGS(FCVAR_NOTIFY)】：
    //   FCVAR_NOTIFY 会让每次值变更都在聊天框广播，而本插件在装载/卸载时都会
    //   改写它（锁定为 0 / 恢复原值），若带 NOTIFY 就会在装卸时刷出提示。
    //   其余 All_round_* cvar 仍保留 NOTIFY（正常运营中很少变更，便于管理员察觉）。
    g_hCvars[Cvar_AfkTimeoutOverride]  = CreateConVar("All_round_director_afk_timeout", "45", "=== 玩家无操作多少秒将其移动至旁观者（0：关闭功能） === ", FCVAR_NONE, true, 0.0);

    // ---- AFK 踢出系统 ----
    g_hCvars[Cvar_KickAfk]             = CreateConVar("All_round_afk_kick", "2", "=== 启用普通玩家或管理员挂机超时踢出 （总开关，禁用后指令开关也不可用）（0：禁用 | 1：启用（管理员免疫） | 2：启用（包括管理员）） === ", FCVAR_NOTIFY);
    g_hCvars[Cvar_KickAfkSwitch]       = CreateConVar("All_round_afk_kick_switch", "1", "=== 设置默认开启或关闭自动踢出玩家或管理员? （输入指令!timer 关闭或开启）（0：关闭 | 1：开启） === ", FCVAR_NOTIFY);
    g_hCvars[Cvar_KickPlayerTime]      = CreateConVar("All_round_afk_player_kick_time", "600", "=== 设置普通玩家挂机超时踢出的时间（秒，不建议低于300秒） === ", FCVAR_NOTIFY);
    g_hCvars[Cvar_KickAdminTime]       = CreateConVar("All_round_afk_player_kick_time_admin", "1800", "=== 设置管理员挂机超时踢出的时间（秒，不建议低于300秒） === ", FCVAR_NOTIFY);

    // ---- 角色整理 ----
    g_hCvars[Cvar_SetLeast]            = CreateConVar("All_round_setleast", "1", "=== 是否在删除生还者时尽可能保证角色不重复（0：否 | 1：是） === \n=== 需要 l4d2_survivor_identity_manager 和 l4d2_survivor_identity_setleast === ", CVAR_FLAGS, true, 0.0, true, 1.0);

    // ---- 调试 ----
    // 控制插件内部诊断日志（[Scenario]/[OldPhase]/[InitialSpectator]/[StartupBots]/[NewPlayer]/[Join2]/
    // [ChangeTeam]/[PlayerTeam]/[SpawnCheck]/[SafeArea]/[Unify]/[AFK]/[ForceGoAway]/[EnsureBot] 等；
    // 启动/错误级提示除外）。
    // 排查问题时设为 1，正常运营设为 0 避免刷屏。
    // 注意：插件加载失败、缺失 native 等错误提示不受此开关控制，始终输出。
    g_hCvars[Cvar_DebugLog]            = CreateConVar("All_round_debug_log", "0", "=== 是否输出插件调试日志（0：关闭（正常运营） | 1：开启（排查问题时使用）） === ", CVAR_FLAGS, true, 0.0, true, 1.0);

    // 统一绑定 CVar 变更回调
    for (int i = 0; i < view_as<int>(Cvar_Max); i++)
        g_hCvars[i].AddChangeHook(OnCvarChanged);

    // 初始化缓存值
    UpdateCvars();
}

/**
 * 统一更新所有 CVar 缓存值
 */
void UpdateCvars()
{
    g_fCvars[Cvar_Cooldown]            = g_hCvars[Cvar_Cooldown].FloatValue;
    g_iCvars[Cvar_MaxInfected]         = g_hCvars[Cvar_MaxInfected].IntValue;
    g_iCvars[Cvar_MaxSurvivor]         = g_hCvars[Cvar_MaxSurvivor].IntValue;
    g_iCvars[Cvar_SurvivorTarget]      = g_hCvars[Cvar_SurvivorTarget].IntValue;
    g_iCvars[Cvar_MaxSpectator]        = g_hCvars[Cvar_MaxSpectator].IntValue;
    g_iCvars[Cvar_MaxServerPlayers]    = g_hCvars[Cvar_MaxServerPlayers].IntValue;
    g_iCvars[Cvar_AutoFaction]         = g_hCvars[Cvar_AutoFaction].IntValue;
    g_iCvars[Cvar_AutoFactionEnable]   = g_hCvars[Cvar_AutoFactionEnable].IntValue;
    g_iCvars[Cvar_OldPlayerMatchMode]  = g_hCvars[Cvar_OldPlayerMatchMode].IntValue;
    g_iCvars[Cvar_GiveType]            = g_hCvars[Cvar_GiveType].IntValue;
    g_iCvars[Cvar_GiveTime]            = g_hCvars[Cvar_GiveTime].IntValue;
    g_iCvars[Cvar_AfkTimeoutOverride]  = g_hCvars[Cvar_AfkTimeoutOverride].IntValue;
    g_iCvars[Cvar_KickAfk]             = g_hCvars[Cvar_KickAfk].IntValue;
    g_iCvars[Cvar_KickAfkSwitch]       = g_hCvars[Cvar_KickAfkSwitch].IntValue;
    g_fCvars[Cvar_KickPlayerTime]      = g_hCvars[Cvar_KickPlayerTime].FloatValue;
    g_fCvars[Cvar_KickAdminTime]       = g_hCvars[Cvar_KickAdminTime].FloatValue;
    g_iCvars[Cvar_SetLeast]            = g_hCvars[Cvar_SetLeast].IntValue;

    g_iCvars[Cvar_OldProcessCheckTime] = g_hCvars[Cvar_OldProcessCheckTime].IntValue;
    g_iCvars[Cvar_OldProcessCalmTime]  = g_hCvars[Cvar_OldProcessCalmTime].IntValue;
    g_iCvars[Cvar_DebugLog]            = g_hCvars[Cvar_DebugLog].IntValue;
}

void BuildPrefix(const char[] prefix, char[] out, int maxlen)
{
    if (StrEqual(prefix, "PrefixHint"))
        Format(out, maxlen, "\x04%t\x05", "PrefixHint");
    else if (StrEqual(prefix, "PrefixHintSpace"))
        Format(out, maxlen, "\x04%t\x05 ", "PrefixHint");
    else if (StrEqual(prefix, "PrefixHintAlt"))
        Format(out, maxlen, "\x04%t\x03", "PrefixHint");
    else if (StrEqual(prefix, "PrefixWarning"))
        Format(out, maxlen, "\x04%t\x05", "PrefixWarning");
    else
        Format(out, maxlen, "%s", prefix);
}

// ============================================================================
// 翻译输出辅助
// ============================================================================
void TPrintCenter(int client, const char[] phrase, any a1 = 0)
{
    char buffer[254];
    SetGlobalTransTarget(client);
    Format(buffer, sizeof(buffer), "%t", phrase, a1);
    PrintCenterText(client, "%s", buffer);
}

void TPrintHint(int client, const char[] phrase, any a1 = 0)
{
    char buffer[254];
    SetGlobalTransTarget(client);
    Format(buffer, sizeof(buffer), "%t", phrase, a1);
    PrintHintText(client, "%s", buffer);
}

void TPrintHintS(int client, const char[] phrase, const char[] s1)
{
    char buffer[254];
    SetGlobalTransTarget(client);
    Format(buffer, sizeof(buffer), "%t", phrase, s1);
    PrintHintText(client, "%s", buffer);
}

/**
 * 向所有在线玩家播报 AFK 踢出消息，并按每位接收者的语言格式化时间。
 */
void TPrintChatAllAfkKicked(int target, float duration)
{
    char sTime[96];
    char body[300];
    char line[340];
    char prefix[64];

    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i))
            continue;

        KickAfk_StandardizeTime(i, duration, sTime);
        SetGlobalTransTarget(i);
        BuildPrefix("PrefixHintAlt", prefix, sizeof(prefix));
        Format(body, sizeof(body), "%t", "AfkKicked", target, sTime);
        Format(line, sizeof(line), "%s%s", prefix, body);
        CPrintToChat(i, "%s", line);
    }
}

void TChat(int client, const char[] prefix, const char[] phrase, any a1 = 0, any a2 = 0)
{
    char body[254];
    char line[300];
    char pfx[64];
    SetGlobalTransTarget(client);
    BuildPrefix(prefix, pfx, sizeof(pfx));
    Format(body, sizeof(body), "%t", phrase, a1, a2);
    Format(line, sizeof(line), "%s%s", pfx, body);
    CPrintToChat(client, "%s", line);
}

void TPrintChatAll(const char[] prefix, const char[] phrase, any a1 = 0, any a2 = 0)
{
    char body[254];
    char line[300];
    char pfx[64];
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i))
            continue;

        SetGlobalTransTarget(i);
        BuildPrefix(prefix, pfx, sizeof(pfx));
        Format(body, sizeof(body), "%t", phrase, a1, a2);
        Format(line, sizeof(line), "%s%s", pfx, body);
        CPrintToChat(i, "%s", line);
    }
}

void TDelayedHint(int client, const char[] phrase, float delay = 0.5)
{
    char buffer[254];
    SetGlobalTransTarget(client);
    Format(buffer, sizeof(buffer), "%t", phrase);
    DelayedPrintHintText(client, buffer, delay);
}

/**
 * 调试日志输出（受 All_round_debug_log 控制）
 * 插件内部大多数诊断日志统一走这里，由同一开关控制；各模块使用
 * [Scenario]/[OldPhase]/[InitialSpectator]/[NewPlayer]/[Unify] 等前缀区分。
 * 启动阶段/错误提示（加载失败、缺失 native、钩子不可用、数据布局警告等）
 * 不要用本函数，应直接用 PrintToServer/LogError 保证可见。
 */
void DebugLog(const char[] format, any...)
{
    if (g_iCvars[Cvar_DebugLog] == 0)
        return;

    char buffer[1024];
    VFormat(buffer, sizeof(buffer), format, 2);
    PrintToServer("%s", buffer);
}

/**
 * 每帧：检测安全区→非安全区状态转变并提示，推进老玩家 Bot 搜寻与分配倒计时提示
 */
public void OnGameFrame()
{
    if (g_bPluginShuttingDown)
        return;

    // 每帧判断生还者是否已离开安全区；只在 false → true 的瞬间提示全体
    CheckSafeAreaTransition();
    // 用 NavArea spawn 属性预校验本图起点是否有效（仅在老玩家限制期内运行）
    CheckStartAreaByNav();

    float now = GetEngineTime();

    for (int i = 1; i <= MaxClients; i++)
    {
        if (g_bOldSearching[i])
        {
            OldPlayerSearchStep(i);

            if (g_bOldSearching[i] && now - g_fLastOldSearchHint[i] >= 5.0)
            {
                TPrintHint(i, "SearchingBot");
                g_fLastOldSearchHint[i] = now;
            }
        }

        // 新玩家分配搜寻提示（最多 10 秒）
        if (g_fNewSearchHintUntil[i] > 0.0)
        {
            if (now >= g_fNewSearchHintUntil[i])
            {
                g_fNewSearchHintUntil[i] = 0.0;

                if (IsClientInGame(i) && !IsFakeClient(i)
                    && !HasTag(i, TAG_ASSIGNED) && GetClientTeam(i) == TEAM_SPECTATOR)
                {
                    TPrintHint(i, "NoFreeBotSpectator");
                }
            }
            else if (IsClientInGame(i) && !IsFakeClient(i)
                     && !HasTag(i, TAG_ASSIGNED) && !g_bIsOldPlayer[i]
                     && now - g_fLastOldSearchHint[i] >= 5.0)
            {
                TPrintHint(i, "SearchingBot");
                g_fLastOldSearchHint[i] = now;
            }
        }
    }
}

/**
 * 发送原版的"按住 X 以扮演 XXX"提示
 *
 * 【引擎实现】CTerrorPlayer::GoAwayFromKeyboard（server_srv.so 2243 @0x9a2330）
 *   会调用 vtbl+1408 —— 即 CBasePlayer::ShowViewPortPanel(@0x79a9b0)：
 *
 *       CRecipientFilter filter; filter.AddRecipient(this); filter.MakeReliable();
 *       UserMessageBegin(&filter, "VGUIMenu");
 *       MessageWriteString(panelName);      // "takeover_survivor_bar"
 *       MessageWriteByte(bShow);            // 1
 *       MessageWriteByte(nSubKeys);         // 1
 *       MessageWriteString(keyName);        // "character"
 *       MessageWriteString(value);          // 值以【字符串】写入
 *       MessageEnd();
 *
 *   → 原版提示是一条 **VGUIMenu** usermessage，面板名 takeover_survivor_bar，
 *     参数 character 以字符串形式发送。
 *     这里按完全相同的字段顺序复刻。
 *
 * @param client  提示接收者
 * @return        true=已发送
 */
bool TrySendTakeoverPrompt(int client)
{
    Handle bf = StartMessageOne("VGUIMenu", client);
    if (bf == null)
    {
        DebugLog("[TakeoverPrompt] client=%d StartMessageOne(VGUIMenu) 失败", client);
        return false;
    }

    char sChar[8];
    IntToString(GetEntProp(client, Prop_Send, "m_survivorCharacter"), sChar, sizeof sChar);

    BfWriteString(bf, "takeover_survivor_bar");    // 面板名
    BfWriteByte(bf, 1);                            // show = 1
    BfWriteByte(bf, 1);                            // 参数个数 = 1
    BfWriteString(bf, "character");                // 键
    BfWriteString(bf, sChar);                      // 值（引擎用 GetString 读，必须是字符串）
    EndMessage();

    DebugLog("[TakeoverPrompt] client=%d 已发送 VGUIMenu(takeover_survivor_bar) character=%s",
             client, sChar);
    return true;
}

/**
 * 是否是可作为旁观初始视角起点的存活生还者
 */
bool IsInitialSpectatorTargetValid(int target)
{
    return (target >= 1 && target <= MaxClients && IsClientInGame(target)
            && GetClientTeam(target) == TEAM_SURVIVOR && IsPlayerAlive(target));
}

/**
 * 当前客户端是否处于开场锁定状态（CBasePlayer::LockPlayerInPlace）。
 *
 * 引擎 CDirectorSessionManager（director_min_start_players，默认 1）：
 *   player_connect_full → OnPlayerFullyConnected → LockPlayerInPlace()：
 *       FL_GODMODE|FL_FROZEN、m_iPlayerLocked=1、MoveType=NONE
 *   默认配置下，开场约 3 秒后 UnfreezeTeam() 对全部玩家调用 UnlockPlayer()；
 *   PlayerCollector 的 DEAD 集合包含旁观者，而 UnlockPlayer() 内部会
 *   SetMoveType(MOVETYPE_WALK) —— 如果初始旁观视角在解冻前设置，
 *   MOVETYPE_OBSERVER 会被覆盖成 WALK，表现就是 m_iObserverMode=6 但 move=2。
 *
 * 注意：本函数只判断客户端自身的锁定标记/冻结标志，不再用
 * CTerrorPlayerResource::m_isTeamFrozen（该网络属性每 0.1 秒才刷新一次，
 * 解冻瞬间可能仍为旧值，会把“解冻后才进服”的玩家误判成需要等 UnlockPlayer）。
 */
bool IsInitialSpectatorLocked(int client)
{
    if (HasEntProp(client, Prop_Data, "m_iPlayerLocked")
        && GetEntProp(client, Prop_Data, "m_iPlayerLocked") != 0)
        return true;

    if ((GetEntityFlags(client) & FL_FROZEN) != 0)
        return true;

    return false;
}

/**
 * 准备“本次连接首次旁观”标记；只初始化一次，不覆盖已经由 Event/ConnectFull
 * 置好的 pending/full 状态。
 */
void PrepareInitialSpectatorFlow(int client)
{
    if (client < 1 || client > MaxClients)
        return;
    if (g_bInitialSpectatorFlow[client])
        return;

    g_bInitialSpectatorFlow[client]    = true;
    g_bInitialSpectatorPending[client] = false;
    g_bClientFullyConnected[client]    = false;
}

/**
 * 寻找 coop/战役可用的 info_survivor_position。
 *
 * 选取条件（不读取 targetname；targetname 可被地图作者自由命名，不可靠）：
 *   1) 排除带 GameMode 且不是 coop/realism 的模式专属位置（如 survival/scavenge）；
 *   2) 若 Left4DHooks 提供导航区域原生，则要求最近导航区域带 SPAWN_CHECKPOINT
 *      （与引擎 GetPlayerSpawnPosition 对通用生还者位置的筛选一致）；
 *   3) 找不到 checkpoint 位置时返回 0，由调用方回退 info_player_start。
 *
 * 只有 Left4DHooks 旧版本缺少导航区域原生时，才退化为返回第一个通用位置。
 *
 * @return 可用的 info_survivor_position 实体索引，或 0
 */
int FindCoopSurvivorSpawnPosition()
{
    bool hasNavSupport = (GetFeatureStatus(FeatureType_Native, "L4D_GetNearestNavArea") == FeatureStatus_Available)
                      && (GetFeatureStatus(FeatureType_Native, "L4D_GetNavArea_SpawnAttributes") == FeatureStatus_Available);
    if (!hasNavSupport)
        DebugLog("[InitialSpectator] Left4DHooks 缺少导航区域原生，info_survivor_position 退化为仅按类名/GameMode 选择");

    int firstGeneral = 0;
    int ent = -1;
    while ((ent = FindEntityByClassname(ent, "info_survivor_position")) != -1)
    {
        // GameMode 是 CSurvivorPosition 的引擎 keyfield；空 = 通用位置，survival/scavenge = 模式专属
        char mode[32];
        if (HasEntProp(ent, Prop_Data, "m_iszGameMode"))
            GetEntPropString(ent, Prop_Data, "m_iszGameMode", mode, sizeof(mode));
        else
            mode[0] = '\0';

        if (mode[0] != '\0'
            && !StrEqual(mode, "coop", false)
            && !StrEqual(mode, "realism", false))
        {
            continue;
        }

        if (firstGeneral == 0)
            firstGeneral = ent;

        if (!hasNavSupport)
            continue;

        float pos[3];
        GetEntPropVector(ent, Prop_Data, "m_vecOrigin", pos);
        Address area = L4D_GetNearestNavArea(pos);
        if (area == Address_Null)
            continue;

        if (L4D_GetNavArea_SpawnAttributes(area) & NAV_SPAWN_CHECKPOINT)
            return ent;
    }

    if (!hasNavSupport)
        return firstGeneral;

    return 0;
}

/**
 * 场上没有存活生还者时，把旁观者客户端实际位置传送到地图起点（生还者出生点）。
 * 只处理一次，不做后续重试。
 *
 * 出生点优先级：
 *   1) 通用/非模式专属的 info_survivor_position（优先导航 checkpoint 区域）；
 *   2) info_player_start / info_player_start_red / info_player_start_blue；
 *   3) 都没有则保持当前位置 ROAMING。
 */
void TeleportInitialSpectatorToStart(int client)
{
    int spawn = FindCoopSurvivorSpawnPosition();
    if (spawn > 0)
    {
        DebugLog("[InitialSpectator] client=%d 场上无存活生还者：选用 info_survivor_position 实体=%d 作为生还者出生点",
                 client, spawn);
    }
    else
    {
        spawn = FindEntityByClassname(-1, "info_player_start");
        if (spawn <= 0)
            spawn = FindEntityByClassname(-1, "info_player_start_red");
        if (spawn <= 0)
            spawn = FindEntityByClassname(-1, "info_player_start_blue");

        if (spawn > 0)
            DebugLog("[InitialSpectator] client=%d 场上无存活生还者：未找到可用的 info_survivor_position，回退通用出生点实体=%d",
                     client, spawn);
    }

    if (spawn <= 0)
    {
        DebugLog("[InitialSpectator] client=%d 场上无存活生还者，且未找到生还者出生点实体；保持当前位置 ROAMING", client);
        return;
    }

    char spawnClass[64];
    GetEntityClassname(spawn, spawnClass, sizeof spawnClass);

    float pos[3];
    float ang[3];
    float vel[3] = { 0.0, 0.0, 0.0 };
    GetEntPropVector(spawn, Prop_Data, "m_vecOrigin", pos);
    GetEntPropVector(spawn, Prop_Data, "m_angRotation", ang);
    TeleportEntity(client, pos, ang, vel);

    DebugLog("[InitialSpectator] client=%d 场上无存活生还者：已传送到生还者出生点 spawn=%d(%s) pos=%.0f %.0f %.0f",
             client, spawn, spawnClass, pos[0], pos[1], pos[2]);
}

/**
 * 开场解冻后，若首次旁观者已被自动附属到 Bot（闲置状态），不走初始 ROAMING 视角，
 * 而是通过引擎 CBasePlayer::SetObserverMode 重新同步观察者状态：
 *   - 保留 HumanSpectator 绑定（不调用 SetHumanSpec/ResetHumanSpectator）；
 *   - 先把 m_hObserverTarget 对齐到绑定 Bot，再由引擎设置目标与 MoveType；
 *   - CHASE(5)/IN_EYE(4)/ROAMING(6) 模式下引擎会 SetMoveType(MOVETYPE_OBSERVER)，
 *     用于修复 UnlockPlayer 无条件 SetMoveType(WALK) 造成的 move=2。
 */
void SyncBoundIdleObserverState(int client, int bot, const char[] trigger)
{
    if (client < 1 || client > MaxClients || bot < 1 || bot > MaxClients)
        return;
    if (!IsClientInGame(client) || IsFakeClient(client))
        return;

    int mode = HasEntProp(client, Prop_Send, "m_iObserverMode")
             ? GetEntProp(client, Prop_Send, "m_iObserverMode") : -1;
    if (mode != OBSERVER_MODE_IN_EYE && mode != OBSERVER_MODE_CHASE && mode != OBSERVER_MODE_ROAMING)
        mode = OBSERVER_MODE_CHASE;    // 自动闲置附属 Bot 的预期模式

    int currentTarget = GetEntPropEnt(client, Prop_Send, "m_hObserverTarget");
    if (currentTarget != bot)
        SetEntPropEnt(client, Prop_Send, "m_hObserverTarget", bot);

    // 引擎正规接口：CHASE/IN_EYE/ROAMING 会 SetObserverTarget(current) + SetMoveType(OBSERVER)
    SetPlayerObserverMode(client, mode);

    MoveType move = GetEntityMoveType(client);
    if (move != MOVETYPE_OBSERVER)
    {
        // 仅在 SDKCall 不可用/未生效时兜底，并留下明确日志
        SetEntityMoveType(client, MOVETYPE_OBSERVER);
        DebugLog("[InitialSpectator] client=%d 引擎 SetObserverMode(%d) 后 move 仍为 %d，已补写 MOVETYPE_OBSERVER（bindBot=%d trigger=%s）",
                 client, mode, view_as<int>(move), bot, trigger);
    }

    int finalMode   = HasEntProp(client, Prop_Send, "m_iObserverMode")
                    ? GetEntProp(client, Prop_Send, "m_iObserverMode") : -1;
    int finalTarget = GetEntPropEnt(client, Prop_Send, "m_hObserverTarget");
    DebugLog("[InitialSpectator] client=%d 开场解冻后已自动附属 Bot=%d：跳过初始 ROAMING 视角，改用引擎 SetObserverMode(%d) 重新同步观察者状态（mode=%d move=%d target=%d；保留 HumanSpectator 绑定；trigger=%s）",
             client, bot, mode, finalMode, view_as<int>(GetEntityMoveType(client)), finalTarget, trigger);
}

/**
 * 一次性初始旁观视角处理：
 *   - 只处理“首次进服被放到 1 号旁观者”且尚未消费的玩家；
 *   - 有存活生还者：设置 m_hObserverTarget + StartObserverMode(ROAMING)，
 *     镜头落在目标后方并保留自由飞行；
 *   - 没有存活生还者：清除引擎强制观察状态后重进 ROAMING，再实际传送到地图起点（生还者出生点）；
 *   - 不触碰 HumanSpectator 绑定、不重试、不保留保护定时器。
 */
void ApplyInitialSpectatorOnce(int client, bool forceReady, const char[] trigger)
{
    if (client < 1 || client > MaxClients || !IsClientInGame(client) || IsFakeClient(client))
        return;
    if (g_bClientDisconnecting[client])
        return;
    if (!g_bInitialSpectatorFlow[client] || !g_bInitialSpectatorPending[client])
        return;

    if (GetClientTeam(client) != TEAM_SPECTATOR)
    {
        g_bInitialSpectatorFlow[client] = false;
        g_bInitialSpectatorPending[client] = false;
        return;
    }

    // 已绑定/待附属/已分配：交给正常分配、接管、闲置流程
    int  idleBot          = GetBotOfIdlePlayer(client);
    bool boundOrAssigned  = (idleBot != 0 || g_iPendingBot[client] != 0 || HasTag(client, TAG_ASSIGNED));
    if (boundOrAssigned)
    {
        // 已被自动分配/附属但仍在开场锁定：必须等 UnlockPlayer Post；
        // 若现在跳过，随后 UnlockPlayer 会把 MoveType 覆盖回 WALK(2)。
        if (!forceReady && IsInitialSpectatorLocked(client) && g_bInitialUnlockHookReady)
        {
            DebugLog("[InitialSpectator] client=%d 已附属/已分配（Bot=%d）但仍在开场锁定中，等待 UnlockPlayer Post 后同步观察者状态（%s）",
                     client, idleBot, trigger);
            return;
        }

        // 冻结期间已自动附属到 Bot：不走初始 ROAMING 视角，改用引擎 SetObserverMode
        // 重新同步观察者状态（保留 HumanSpectator 绑定），修复 UnlockPlayer 的 WALK 覆盖。
        if (idleBot != 0)
            SyncBoundIdleObserverState(client, idleBot, trigger);

        g_bInitialSpectatorFlow[client] = false;
        g_bInitialSpectatorPending[client] = false;
        return;
    }

    if (!forceReady && IsInitialSpectatorLocked(client))
    {
        if (g_bInitialUnlockHookReady)
        {
            // 等 CBasePlayer::UnlockPlayer Post；不设定时器、不重试
            DebugLog("[InitialSpectator] client=%d 仍在开场冻结/锁定中，等待 UnlockPlayer Post 后一次性处理（%s）",
                     client, trigger);
            return;
        }
        DebugLog("[InitialSpectator] client=%d 处于开场冻结但 UnlockPlayer 钩子不可用，执行一次性尽力设置（%s）",
                 client, trigger);
    }

    // 一次性消费：无论目标是否存在，都不再重试/保护
    g_bInitialSpectatorFlow[client] = false;
    g_bInitialSpectatorPending[client] = false;

    // 若 player_connect_full 时未能补建（例如当时仍处于守卫条件中），
    // 在设置初始视角前再尝试一次；成功补建后下方 target 扫描会直接选中生还者 Bot。
    TryBootstrapStartupSurvivorBots(client, trigger);

    int target = 0;
    int currentTarget = GetEntPropEnt(client, Prop_Send, "m_hObserverTarget");
    if (IsInitialSpectatorTargetValid(currentTarget))
        target = currentTarget;

    if (target == 0)
    {
        for (int i = 1; i <= MaxClients; i++)
        {
            if (i == client || !IsInitialSpectatorTargetValid(i))
                continue;
            target = i;
            break;
        }
    }

    bool fallbackReentered = false;
    if (target != 0)
    {
        SetEntPropEnt(client, Prop_Send, "m_hObserverTarget", target);
    }
    else
    {
        SetEntPropEnt(client, Prop_Send, "m_hObserverTarget", 0);

        if (g_hSDK_CBasePlayer_StopObserverMode != null && g_hSDK_CBasePlayer_StartObserverMode != null)
        {
            // ★ 无生还者兜底路径：
            //   1) 退出 observer，清除引擎 m_bForcedObserverMode；
            //   2) 重新进入 ROAMING（target=0，不会 JumptoPosition）；
            //   3) 最后再 TeleportEntity 到出生点，确保起点/出生点才是最终位置。
            //   否则引擎 CheckObserverSettings 会在过渡占位或生还者出现后
            //   自动 SetObserverTarget，把 ROAMING 镜头跳到目标后方（-64 偏移），
            //   表现就是玩家实际 pos 落在 -64 0 0 / 原点附近。
            SDKCall(g_hSDK_CBasePlayer_StopObserverMode, client);
            SDKCall(g_hSDK_CBasePlayer_StartObserverMode, client, OBSERVER_MODE_ROAMING);
            fallbackReentered = true;
            DebugLog("[InitialSpectator] client=%d 场上无存活生还者：已清除 forced observer 状态并重进 ROAMING，准备传送到生还者出生点（trigger=%s）",
                     client, trigger);
            TeleportInitialSpectatorToStart(client);
        }
        else
        {
            // 平台缺少 StopObserverMode 签名时的原路径降级
            TeleportInitialSpectatorToStart(client);
        }
    }

    if (!fallbackReentered)
    {
        if (g_hSDK_CBasePlayer_StartObserverMode != null)
        {
            // StartObserverMode 内部调用 SetObserverMode：
            //   - 已有 target 时按目标眼睛位置后方 64 单位 JumptoPosition；
            //   - ROAMING 下保留 target，玩家仍可自由飞行；
            //   - 添加 FSOLID_NOT_SOLID。
            SDKCall(g_hSDK_CBasePlayer_StartObserverMode, client, OBSERVER_MODE_ROAMING);
        }
        else
        {
            SetPlayerObserverMode(client, OBSERVER_MODE_ROAMING);
        }
    }

    if (GetEntityMoveType(client) != MOVETYPE_OBSERVER)
        SetEntityMoveType(client, MOVETYPE_OBSERVER);

    int finalMode   = HasEntProp(client, Prop_Send, "m_iObserverMode")
                    ? GetEntProp(client, Prop_Send, "m_iObserverMode") : -1;
    int finalTarget = GetEntPropEnt(client, Prop_Send, "m_hObserverTarget");
    char allowRoam[16];
    bool hasAllowRoam = GetClientInfo(client, "spec_allowroaming", allowRoam, sizeof allowRoam);
    float playerOrigin[3];
    GetClientAbsOrigin(client, playerOrigin);
    DebugLog("[InitialSpectator] client=%d 初始视角后实体核对：playerOrigin=%.0f %.0f %.0f target=%d mode=%d move=%d（trigger=%s）",
             client, playerOrigin[0], playerOrigin[1], playerOrigin[2], finalTarget, finalMode,
             view_as<int>(GetEntityMoveType(client)), trigger);

    if (finalMode != OBSERVER_MODE_ROAMING)
    {
        DebugLog("[InitialSpectator] client=%d 初始旁观视角未进入 ROAMING：mode=%d move=%d target=%d spec_allowroaming=%s（trigger=%s）",
                 client, finalMode, view_as<int>(GetEntityMoveType(client)), finalTarget,
                 hasAllowRoam ? allowRoam : "未上报", trigger);
        return;
    }

    DebugLog("[InitialSpectator] client=%d 初始旁观视角一次性完成：target=%d mode=%d move=%d spec_allowroaming=%s（trigger=%s；未触碰 HumanSpectator 绑定）",
             client, finalTarget, finalMode, view_as<int>(GetEntityMoveType(client)),
             hasAllowRoam ? allowRoam : "未上报", trigger);
}

/**
 * 首次进服旁观者入口：只触发一次，不设延迟/保护定时器。
 *   - 尚未收到 player_connect_full：置 pending，等完全连接事件后再判断；
 *   - 已完全连接：交给 TryQueueInitialSpectatorAfterConnect 决定等待 UnlockPlayer
 *     或 RequestFrame 一次性处理。
 */
void BeginInitialSpectatorView(int client, const char[] trigger)
{
    if (client < 1 || client > MaxClients || !IsClientInGame(client) || IsFakeClient(client))
        return;
    if (g_bClientDisconnecting[client])
        return;
    if (!g_bInitialSpectatorFlow[client] || g_bInitialSpectatorPending[client])
        return;

    g_bInitialSpectatorPending[client] = true;

    // ★ 注意：引擎 CBasePlayer::ChangeTeam() 是在真正更新队伍成员/GetClientTeam()
    //   之前就 FireEvent("player_team") 的（player.cpp L7892-7925）。
    //   因此在 Event_PlayerTeam 回调里同步调用 GetClientTeam() 可能仍返回旧的 0，
    //   不能在这里用 GetClientTeam()==TEAM_SPECTATOR 做提前返回，否则会静默跳过
    //   整个初始视角流程。
    //   这里只依据事件本身置 pending；真正的队伍/绑定校验放到下一帧或 UnlockPlayer Post
    //   的 ApplyInitialSpectatorOnce() 里执行。
    bool lockedProp = HasEntProp(client, Prop_Data, "m_iPlayerLocked")
                   && GetEntProp(client, Prop_Data, "m_iPlayerLocked") != 0;
    bool frozenFlag = (GetEntityFlags(client) & FL_FROZEN) != 0;
    DebugLog("[InitialSpectator] client=%d 首次进服旁观者开场状态：full=%d locked=%d frozenFlag=%d hook=%d（%s）",
             client, g_bClientFullyConnected[client], lockedProp, frozenFlag,
             g_bInitialUnlockHookReady, trigger);

    // 已锁定说明 player_connect_full/OnPlayerFullyConnected 已经发生过；
    // 此时即使事件标志异常未置位，也可以直接进入“等待 UnlockPlayer”分支。
    if (!g_bClientFullyConnected[client] && !IsInitialSpectatorLocked(client))
    {
        DebugLog("[InitialSpectator] client=%d 尚未完全连接：等待 player_connect_full 后一次性处理（%s）",
                 client, trigger);
        return;
    }

    TryQueueInitialSpectatorAfterConnect(client, trigger);
}

/**
 * 首次进服旁观者已完成 player_connect_full（或首次旁观事件发生在完全连接之后）：
 *   - 若已被开场锁定，等待 UnlockPlayer Post；
 *   - 否则 RequestFrame 等一帧后一次性处理。
 * 若 player_connect_full 钩子先于引擎锁定执行，本函数会先排 Frame；
 * Frame 下一帧复查到已锁定后仍会等待 UnlockPlayer，不会提前设置。
 */
void TryQueueInitialSpectatorAfterConnect(int client, const char[] trigger)
{
    if (client < 1 || client > MaxClients || !IsClientInGame(client) || IsFakeClient(client))
        return;
    if (g_bClientDisconnecting[client])
        return;
    if (!g_bInitialSpectatorFlow[client] || !g_bInitialSpectatorPending[client])
        return;

    bool lockedProp = HasEntProp(client, Prop_Data, "m_iPlayerLocked")
                   && GetEntProp(client, Prop_Data, "m_iPlayerLocked") != 0;
    bool frozenFlag = (GetEntityFlags(client) & FL_FROZEN) != 0;
    DebugLog("[InitialSpectator] client=%d 已完全连接：locked=%d frozenFlag=%d hook=%d（%s）",
             client, lockedProp, frozenFlag, g_bInitialUnlockHookReady, trigger);

    if ((lockedProp || frozenFlag) && g_bInitialUnlockHookReady)
    {
        DebugLog("[InitialSpectator] client=%d 首次进服旁观者处于开场锁定：等待 UnlockPlayer Post 后一次性处理（%s）",
                 client, trigger);
        return;
    }

    RequestFrame(Frame_InitialSpectatorView, client);
    DebugLog("[InitialSpectator] client=%d 首次进服旁观者：已排程下一帧一次性处理（%s）",
             client, trigger);
}

void Frame_InitialSpectatorView(int client)
{
    if (client < 1 || client > MaxClients)
        return;
    ApplyInitialSpectatorOnce(client, false, "Frame_InitialSpectatorView");
}

/**
 * 开场解冻（CDirectorSessionManager::UnfreezeTeam → CBasePlayer::UnlockPlayer）
 * 完成后再设置初始旁观视角，避免 UnlockPlayer 的 SetMoveType(MOVETYPE_WALK)
 * 把自由飞行状态覆盖掉。这是 move=2 问题的根因修复。
 */
MRESReturn DD_CBasePlayer_UnlockPlayer_Post(int pThis, DHookReturn hReturn)
{
    if (pThis >= 1 && pThis <= MaxClients)
        ApplyInitialSpectatorOnce(pThis, true, "UnlockPlayer Post");
    return MRES_Ignored;
}

/**
 * 用引擎正规接口设置玩家的观察者模式。
 *
 * 走 CBasePlayer::SetObserverMode：会向客户端发送切换观察者 HUD 的消息，
 * 客户端因此才会显示原版的"按住 X 以扮演 XXX"提示。
 * 直接写 m_iObserverMode 网络属性做不到这一点。
 *
 * @param client  目标玩家
 * @param mode    观察者模式（4=IN_EYE 第一人称；5=CHASE 跟随；6=ROAMING 自由视角）
 */
void SetPlayerObserverMode(int client, int mode)
{
    if (g_hSDK_CBasePlayer_SetObserverMode == null)
    {
        // 兜底：SDKCall 不可用时退回属性写法（客户端不会显示接管提示）
        SetEntProp(client, Prop_Send, "m_iObserverMode", mode);
        return;
    }

    SDKCall(g_hSDK_CBasePlayer_SetObserverMode, client, mode);
}

/**
 * 诊断：打印每个玩家的碰撞相关状态（排查"幽灵实体"）
 *
 * 输出字段：
 *   team   : 当前阵营（0=未分配 1=旁观者 2=生还者 3=感染者）
 *   solid  : m_nSolidType（0=SOLID_NONE 2=SOLID_BBOX 6=SOLID_VPHYSICS）
 *   flags  : m_usSolidFlags（4 = FSOLID_NOT_SOLID）
 *   group  : m_CollisionGroup（1=DEBRIS 5=PLAYER）
 *   specUid: m_humanSpectatorUserID（非 0 表示这台实体被某个 userid 占用/预留）
 *   move   : MoveType（10 = MOVETYPE_OBSERVER）
 *   obs    : m_iObserverMode（4=IN_EYE 5=CHASE 6=ROAMING）
 */
public Action Cmd_CollState(int client, int args)
{
    PrintToServer("===== sm_collstate =====");
    PrintToServer("字段：team=阵营 solid=碰撞类型 flags=碰撞标志 group=碰撞组 specUid=闲置绑定userid move=MoveType obs=观察者模式");

    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i))
            continue;

        int team    = GetClientTeam(i);
        int solid   = -1;
        int flags   = -1;
        int group   = -1;
        int specUid = 0;

        if (HasEntProp(i, Prop_Send, "m_nSolidType"))
            solid = GetEntProp(i, Prop_Send, "m_nSolidType");

        if (HasEntProp(i, Prop_Send, "m_usSolidFlags"))
            flags = GetEntProp(i, Prop_Send, "m_usSolidFlags", 2);

        if (HasEntProp(i, Prop_Data, "m_CollisionGroup"))
            group = GetEntProp(i, Prop_Data, "m_CollisionGroup");
        else if (HasEntProp(i, Prop_Send, "m_CollisionGroup"))
            group = GetEntProp(i, Prop_Send, "m_CollisionGroup");

        if (HasEntProp(i, Prop_Send, "m_humanSpectatorUserID"))
            specUid = GetEntProp(i, Prop_Send, "m_humanSpectatorUserID");

        char name[MAX_NAME_LENGTH];
        GetClientName(i, name, sizeof name);

        PrintToServer("  [%d] %-20s %s team=%d solid=%d flags=0x%X group=%d specUid=%d move=%d obs=%d",
                      i, name, IsFakeClient(i) ? "(bot)" : "(玩家)",
                      team, solid, flags, group, specUid,
                      GetEntityMoveType(i),
                      HasEntProp(i, Prop_Send, "m_iObserverMode") ? GetEntProp(i, Prop_Send, "m_iObserverMode") : -1);
    }

    return Plugin_Handled;
}

/**
 * 诊断：打印每个玩家的 AFK 状态（排查“复活后自动闲置”判定）
 *
 * 受 All_round_debug_log 控制：为 0 时只在聊天框提示，不输出明细。
 * 输出字段：
 *   client     : 客户端索引
 *   阵营/存活  : 当前队伍与是否存活
 *   上一拍死亡 : g_bWasDead，上次 AFK 检查时是否为死亡生还者
 *   复活后闲置 : g_bAfkAtDeath，死亡期间无操作已达阈值、复活后应自动闲置的标记
 *   累计/阈值  : now - g_fLastActiveTime / All_round_director_afk_timeout
 * 只有“复活后闲置=1”时，复活瞬间才会执行闲置；累计值本身会在复活瞬间被视角切换重置。
 */
public Action Cmd_AfkState(int client, int args)
{
    // 诊断输出受 All_round_debug_log 控制（与其他调试日志保持一致）
    if (g_iCvars[Cvar_DebugLog] == 0)
    {
        if (client > 0 && IsClientInGame(client))
            TChat(client, "", "AfkDiagOff");
        return Plugin_Handled;
    }

    int   threshold = g_iCvars[Cvar_AfkTimeoutOverride];
    float now       = GetEngineTime();

    PrintToServer("===== sm_afk_state =====");
    PrintToServer("阈值(All_round_director_afk_timeout) = %d%s",
                  threshold, (threshold <= 0) ? "（为 0：AFK 自动移旁观关闭）" : "");
    PrintToServer("定时器 = %s", (g_hAfkCheckTimer != null) ? "运行中" : "已停止");
    PrintToServer("字段：client / 阵营 / 存活 / 上一拍死亡 / 复活后闲置 / 累计阈值");

    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || IsFakeClient(i))
            continue;

        float elapsed = (g_fLastActiveTime[i] == 0.0) ? -1.0 : (now - g_fLastActiveTime[i]);

        PrintToServer("client=%2d 阵营=%d 存活=%d 上一拍死亡=%d 复活后闲置=%d 累计=%.1f/%d%s",
                      i, GetClientTeam(i), IsPlayerAlive(i),
                      g_bWasDead[i] ? 1 : 0, g_bAfkAtDeath[i] ? 1 : 0,
                      elapsed, threshold,
                      g_bAfkAtDeath[i] ? " ← 已标记：复活后自动闲置" : "");
    }

    return Plugin_Handled;
}

// ============================================================================
// 玩家标记（tag）操作
//
// 老玩家处置模块与新玩家处置模块共用一套标记位：
//   老玩家：老玩家处理完成
//   新玩家：已尝试生还者分配 / 已尝试感染者分配 / 成功分配
// 带"老玩家处理完成"标记的玩家永远不会被新玩家处置模块处理。
// ============================================================================

/** 该玩家是否带有指定标记 */
bool HasTag(int client, int tag)
{
    if (client < 1 || client > MaxClients)
        return false;
    return (g_iTags[client] & tag) != 0;
}

/** 设置标记（已存在则不重复设置） */
void SetTag(int client, int tag)
{
    if (client < 1 || client > MaxClients)
        return;
    g_iTags[client] |= tag;
}

/**
 * 清空单个玩家的全部标记
 */
void ClearTags(int client)
{
    if (client < 1 || client > MaxClients)
        return;
    g_iTags[client] = 0;
}

/** 清空所有玩家的标记（OnMapEnd / 插件卸载时调用） */
void ClearAllPlayerTags()
{
    for (int i = 1; i <= MaxClients; i++)
        g_iTags[i] = 0;
}

/**
 * 统计"老玩家处置阶段"内需要处置的老玩家数量
 *
 * 【判据必须用 IsClientConnected，不能用 IsClientInGame】
 *   本服务器把 director_unfreeze_time / director_transition_timeout 都设为 0，
 *   因此地图一载入完成玩家就会立即进场，此时连接较慢的玩家【可能还没出现在
 *   连接列表中】——用 IsClientInGame 会把这类玩家当成"不存在"，后果是：
 *     - remaining 少算 → Timer_OldPhaseCheck 误判"全部处理完成" → 提前收尾
 *       （实测：连接慢的玩家尚未进服时，会被误判为全部完成而提前结束处置）
 *     - FinishOldPhase 随即把还没进服的老玩家标记清除，
 *       他进服后不再被认作老玩家，改走新玩家流程 → 人数统计错位 → 踢 Bot、丢装备
 *   改用 IsClientConnected 后，连接中的老玩家计为"未完成"，
 *   处置阶段会一直等到他进服，或到达 All_round_old_process_check_time 上限。
 *   （同一判据见 RemoveOfflineOldPlayers 上方的说明）
 *
 * @param includeFinished true=包含已处理完成的（用于日志）
 */
int CountOldPlayers(bool includeFinished = false)
{
    int count = 0;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientConnected(i) || IsFakeClient(i) || !g_bIsOldPlayer[i])
            continue;
        if (includeFinished || !HasTag(i, TAG_OLD_PROCESSED))
            count++;
    }
    return count;
}

/**
 * 实际生效的生还者总数。
 * target_number_of_players 的值本身不改写：
 *   number 和 target 同时配置时，取两者较大值作为实际生还者总数。
 */
int GetEffectiveSurvivorTarget()
{
    int configured = g_iCvars[Cvar_SurvivorTarget];
    int humanCap   = g_iCvars[Cvar_MaxSurvivor];
    return configured > humanCap ? configured : humanCap;
}

/**
 * 将引擎 survivor_limit 强制同步为“实际生效的 target”。
 * number_of_players 只限制真人，但超过 target 时实际生还者总数跟随 number。
 */
void SyncSurvivorLimitToTarget()
{
    int target           = GetEffectiveSurvivorTarget();
    g_bLockSurvivorCvar  = true;
    g_cSurLimit.IntValue = target;
    g_bLockSurvivorCvar  = false;
}

/**
 * 监听游戏原生 survivor_limit 被外部修改
 * 防止其他插件或管理员直接修改 survivor_limit 导致与生效目标不一致
 * （生效目标 = GetEffectiveSurvivorTarget()，即 number_of_players 与 target 取较大值）
 */
void OnSurvivorLimitChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
    if (g_bLockSurvivorCvar)
        return;

    SyncSurvivorLimitToTarget();
}

// ==================== 指令回调 ====================

/**
 * sm_away - 切换到旁观者（带延迟）
 * 只有生还者或感染者可以使用，旁观者使用会提示已是旁观者
 */
Action Cmd_Away(int client, int args)
{
    if (!client || !IsClientInGame(client) || IsFakeClient(client))
        return Plugin_Handled;

    // 换图恢复阶段：阻止所有玩家使用插件指令
    if (IsOldPhaseRestrictionActive())
    {
        TPrintCenter(client, "AssignWait");
        return Plugin_Handled;
    }

    // 闲置者：从附属的生还者 Bot 脱离，成为彻底的旁观者
    // 参考 rygive：先接管 Bot，再移到旁观者
    int idleBot = GetBotOfIdlePlayer(client);
    if (idleBot != 0)
    {
        if (!CheckCooldown(client))
            return Plugin_Handled;

        L4D_TakeOverBot(client);
        g_bAutoTeamChange[client] = true;
        ChangeClientTeam(client, TEAM_SPECTATOR);
        PrintSpectatorHint(client);
        return Plugin_Handled;
    }

    int team = GetClientTeam(client);
    if (team != TEAM_SURVIVOR && team != TEAM_INFECTED)
    {
        TPrintHint(client, "AlreadySpectator");
        return Plugin_Handled;
    }

    if (!CheckCooldown(client))
        return Plugin_Handled;

    float delay = g_fCvars[Cvar_Cooldown];
    if (delay <= 0.0)
    {
        // 无冷却，立即执行
        g_bAutoTeamChange[client] = true;
        ChangeClientTeam(client, TEAM_SPECTATOR);
        PrintSpectatorHint(client);
    }
    else
    {
        // 有冷却，延迟执行并提示等待时间
        TPrintHint(client, "SwitchSpectator", delay);
        CreateTimer(delay, Timer_Away, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
    }

    return Plugin_Handled;
}

/**
 * sm_away 延迟执行定时器
 * 将玩家从生还者/感染者移回旁观者
 */
Action Timer_Away(Handle timer, int userid)
{
    int client = GetClientOfUserId(userid);
    if (!client || !IsClientInGame(client))
        return Plugin_Stop;

    // 闲置者：从附属的生还者 Bot 脱离
    // 参考 rygive：先接管 Bot，再移到旁观者
    if (GetBotOfIdlePlayer(client) != 0)
    {
        L4D_TakeOverBot(client);
        g_bAutoTeamChange[client] = true;
        ChangeClientTeam(client, TEAM_SPECTATOR);
        PrintSpectatorHint(client);
        return Plugin_Stop;
    }

    int team = GetClientTeam(client);
    if (team == TEAM_SURVIVOR || team == TEAM_INFECTED)
    {
        g_bAutoTeamChange[client] = true;
        ChangeClientTeam(client, TEAM_SPECTATOR);
        PrintSpectatorHint(client);
    }
    return Plugin_Stop;
}

/**
 * sm_join - 自动分配阵营
 * - 旁观者（非闲置者）：生还者 Bot 未全灭时优先生还者；若生还者 Bot 全灭且感染者有空位则优先感染者；
 *   都满则提示
 * - 非旁观者/闲置者：转交 Cmd_Join2 执行现有逻辑
 */
Action Cmd_JoinAuto(int client, int args)
{
    if (!client || !IsClientInGame(client) || IsFakeClient(client))
        return Plugin_Handled;

    // 换图恢复阶段：阻止所有玩家使用插件指令
    if (IsOldPhaseRestrictionActive())
    {
        TPrintCenter(client, "AssignWait");
        return Plugin_Handled;
    }

    // 非旁观者（或闲置者）：转交 Cmd_Join2 执行现有逻辑
    if (GetClientTeam(client) != TEAM_SPECTATOR || GetEffectiveFaction(client) == TEAM_IDLE)
        return Cmd_Join2(client, args);

    // 旁观者（非闲置者）：自动分配阵营
    if (!CheckCooldown(client))
        return Plugin_Handled;

    int   maxSurvivor  = g_iCvars[Cvar_MaxSurvivor];
    int   maxInfected  = g_iCvars[Cvar_MaxInfected];
    float delay        = g_fCvars[Cvar_Cooldown];

    bool  survivorFull = (GetSurvivorPlayerCount() >= maxSurvivor);
    bool  infectedFull = (maxInfected <= 0 || GetInfectedPlayerCount() >= maxInfected);

    // 双方阵营均满人：留在旁观者，黑白提示框提示
    if (survivorFull && infectedFull)
    {
        TPrintCenter(client, "BothFull");
        return Plugin_Handled;
    }

    // 1. 生还者阵营未满人
    if (!survivorFull)
    {
        // 检查生还者 Bot 是否均为死亡状态
        if (AreAllSurvivorBotsDead())
        {
            // Bot 均死亡：优先加入感染者（如果未满）
            if (!infectedFull)
            {
                if (delay <= 0.0)
                    ExecuteJoin3(client);
                else
                {
                    TPrintHint(client, "JoinInfected", delay);
                    CreateTimer(delay, Timer_Join3, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
                }
                return Plugin_Handled;
            }

            // 感染者也满人：接管死亡的生还者 Bot
            if (delay <= 0.0)
                ExecuteJoin2(client);
            else
            {
                TPrintHint(client, "JoinSurvivor", delay);
                CreateTimer(delay, Timer_Join2, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
            }
            return Plugin_Handled;
        }

        // 有存活的 Bot：正常接管生还者机器人
        if (delay <= 0.0)
            ExecuteJoin2(client);
        else
        {
            TPrintHint(client, "JoinSurvivor", delay);
            CreateTimer(delay, Timer_Join2, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
        }
        return Plugin_Handled;
    }

    // 2. 生还者满人，感染者未满：加入感染者
    if (!infectedFull)
    {
        if (delay <= 0.0)
            ExecuteJoin3(client);
        else
        {
            TPrintHint(client, "JoinInfected", delay);
            CreateTimer(delay, Timer_Join3, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
        }
        return Plugin_Handled;
    }

    return Plugin_Handled;
}

/**
 * sm_join2 - 加入生还者
 * 智能判断玩家状态：
 * - 死亡的生还者：先切旁观者解除死亡状态，再接管存活 Bot（不接管死亡 Bot）
 * - 旁观者：检查人数上限和空闲 Bot；必要时由 ExecuteJoin2 补建 Bot 后接管
 */
Action Cmd_Join2(int client, int args)
{
    if (!client || !IsClientInGame(client) || IsFakeClient(client))
        return Plugin_Handled;

    // 换图恢复阶段：阻止所有玩家使用插件指令
    if (IsOldPhaseRestrictionActive())
    {
        TPrintCenter(client, "AssignWait");
        return Plugin_Handled;
    }

    // 如果玩家是死亡的生还者：先切旁观者解除死亡状态，再接管存活 Bot；不接管死亡 Bot
    if (GetClientTeam(client) == TEAM_SURVIVOR && !IsPlayerAlive(client))
    {
        if (!CheckCooldown(client))
            return Plugin_Handled;

        int bot = FindFreeSurvivorBot();
        if (!bot)
        {
            TPrintHint(client, "NoFreeBot");
            return Plugin_Handled;
        }

        // 先切到旁观者解除死亡状态，再重新查找并接管存活的 Bot
        g_bAutoTeamChange[client] = true;
        ChangeClientTeam(client, TEAM_SPECTATOR);

        int newBot = FindFreeSurvivorBot();
        if (newBot)
        {
            L4D_SetHumanSpec(newBot, client);
            L4D_TakeOverBot(client);
            TDelayedHint(client, "TookOverBot");
        }
        else
        {
            TPrintHint(client, "NoFreeBot");
        }

        return Plugin_Handled;
    }

    // 旁观者加入生还者逻辑
    if (GetClientTeam(client) != TEAM_SPECTATOR)
    {
        TPrintHint(client, "OnlySpectator");
        return Plugin_Handled;
    }

    if (!CheckCooldown(client))
        return Plugin_Handled;

    int maxSurvivor = g_iCvars[Cvar_MaxSurvivor];
    // 限制逻辑：真人数量已达总人数上限时阻止加入（Bot 会自动为真人腾位）
    if (GetSurvivorPlayerCount() >= maxSurvivor)
    {
        TPrintCenter(client, "SurvivorFull");
        return Plugin_Handled;
    }

    // 不再在这里预先拒绝“没有空闲/死亡 Bot”的情况，统一交给 ExecuteJoin2：
    //   - 未达生还者上限、回合已开始、引擎不在过渡 Bot 恢复期 → 补建一台 Bot 再接管；
    //   - 否则 ExecuteJoin2 给出对应提示。
    // 是否可加入取决于人数上限、回合状态与引擎过渡状态，而不是“场上是否已有生还者”
    // 或场景名；否则清空 Bot 后 sm_join/sm_join2 将无法再加入生还者。

    float delay = g_fCvars[Cvar_Cooldown];
    if (delay <= 0.0)
    {
        ExecuteJoin2(client);
    }
    else
    {
        TPrintHint(client, "JoinSurvivor", delay);
        CreateTimer(delay, Timer_Join2, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
    }

    return Plugin_Handled;
}

/**
 * 执行加入生还者逻辑
 * 使用 L4D_SetHumanSpec + L4D_TakeOverBot 实现旁观者接管 Bot
 */
void ExecuteJoin2(int client)
{
    if (!client || !IsClientInGame(client))
        return;

    // 换图/过关老玩家处置阶段：禁止加入生还者/抢 Bot，等处置结束
    if (IsOldPhaseRestrictionActive())
    {
        TPrintCenter(client, "AssignWait");
        return;
    }

    if (GetClientTeam(client) != TEAM_SPECTATOR)
        return;

    int maxSurvivor = g_iCvars[Cvar_MaxSurvivor];
    if (GetSurvivorPlayerCount() >= maxSurvivor)
    {
        TPrintCenter(client, "SurvivorFull");
        return;
    }

    int bot = FindFreeSurvivorBot();
    if (!bot)
    {
        // 尝试接管死亡的 Bot
        bot = FindDeadSurvivorBot();
        if (bot)
        {
            TakeOverDeadBot(client, bot);
            TDelayedHint(client, "JoinedSurvivor");
            return;
        }

        // 没有空闲/死亡 Bot 可接管：满足以下条件时补建一台生还者 Bot 再接管：
        //   1) 回合已开始（实体/客户端已就绪）；
        //   2) 引擎不在“过渡 Bot 恢复”窗口（IsInTransition 且 SavedSurvivorBotsCount>0），
        //      避免和引擎按上一关存档恢复的 Bot 撞车、顶破人数/角色；
        //   3) 生还者队伍（含 Bot/闲置者）尚未达到目标上限。
        //
        // 是否安全应看“引擎是否还在恢复 Bot + 人数是否已满”，而不是看场景名，
        // 否则踢光 Bot 后 sm_join/sm_join2 将无法创建 Bot 并接管。
        if (!g_bRoundStart)
        {
            TPrintHint(client, "NoFreeBot");
            DebugLog("[Join2] client=%d 回合尚未开始，暂不创建生还者 Bot", client);
            return;
        }

        if (PrepRestoreBots())
        {
            TPrintHint(client, "NoFreeBot");
            DebugLog("[Join2] client=%d 引擎正在恢复过渡 Bot（PrepRestoreBots=1），暂不创建生还者 Bot", client);
            return;
        }

        int survivorTarget = GetEffectiveSurvivorTarget();
        int survivorNow    = GetTeamPlayers(TEAM_SURVIVOR, true);
        if (survivorNow >= survivorTarget)
        {
            TPrintHint(client, "NoFreeBot");
            DebugLog("[Join2] client=%d 生还者队伍已满（%d/%d），无法再创建 Bot",
                     client, survivorNow, survivorTarget);
            return;
        }

        SpawnExtraSurBot();
        bot = FindFreeSurvivorBot();
        if (!bot)
        {
            TPrintHint(client, "NoFreeBot");
            DebugLog("[Join2] client=%d 补建生还者 Bot 失败（队伍=%d/%d）",
                     client, GetTeamPlayers(TEAM_SURVIVOR, true), survivorTarget);
            return;
        }

        DebugLog("[Join2] client=%d 场上无可用生还者 Bot，已补建并锁定 Bot=%d（队伍=%d/%d campaign=%d restoring=%d）",
                 client, bot, GetTeamPlayers(TEAM_SURVIVOR, true), survivorTarget,
                 IsCampaignScenario() ? 1 : 0, PrepRestoreBots() ? 1 : 0);
    }

    // 将旁观者附加到 Bot，然后接管
    L4D_SetHumanSpec(bot, client);
    L4D_TakeOverBot(client);
    TDelayedHint(client, "JoinedSurvivor");
}

/**
 * 延迟显示提示文字
 * 用于切换阵营后提示框消失的问题，延迟0.5秒再显示
 */
void DelayedPrintHintText(int client, const char[] message, float delay = 0.5)
{
    DataPack pack = new DataPack();
    pack.WriteCell(client);
    pack.WriteString(message);
    CreateTimer(delay, Timer_DelayedHintText, pack);
}

/**
 * 延迟提示定时器回调
 */
public Action Timer_DelayedHintText(Handle timer, DataPack pack)
{
    pack.Reset();
    int  client = pack.ReadCell();
    char message[128];
    pack.ReadString(message, sizeof(message));
    delete pack;

    if (IsClientInGame(client))
        PrintHintText(client, message);

    return Plugin_Stop;
}

/**
 * sm_join2 延迟执行定时器
 */
Action Timer_Join2(Handle timer, int userid)
{
    int client = GetClientOfUserId(userid);
    if (!client || !IsClientInGame(client))
        return Plugin_Stop;

    if (GetClientTeam(client) != TEAM_SPECTATOR)
        return Plugin_Stop;

    ExecuteJoin2(client);
    return Plugin_Stop;
}

/**
 * 当前模式是否允许玩家加入感染者（游戏原生 PvP 模式）。
 *
 * 优先使用 Left4DHooks 的 CTerrorGameRules::HasPlayerControlledZombies()，
 * 它覆盖 versus / scavenge 及其相关 mutation（包括自定义 mutation 的
 * "playercontrolledzombies 1"）。旧版 Left4DHooks 没有该 native 时，
 * 回退到 mp_gamemode 判断，避免把普通战役/生存模式误判成 PvP。
 */
bool IsPvPMode()
{
    if (GetFeatureStatus(FeatureType_Native, "L4D_HasPlayerControlledZombies") == FeatureStatus_Available)
        return L4D_HasPlayerControlledZombies();

    ConVar hGameMode = FindConVar("mp_gamemode");
    if (hGameMode == null)
        return false;

    char gameMode[32];
    hGameMode.GetString(gameMode, sizeof(gameMode));
    if (StrContains(gameMode, "versus", false) != -1 || StrContains(gameMode, "scavenge", false) != -1)
        return true;
    return StrEqual(gameMode, "mutation12", false) || StrEqual(gameMode, "mutation15", false);
}

/**
 * sm_join3 - 旁观者加入感染者（带延迟）
 * 需要 All_round_Infection_number_of_players > 0 才可用
 */
Action Cmd_Join3(int client, int args)
{
    if (!client || !IsClientInGame(client) || IsFakeClient(client))
        return Plugin_Handled;

    // 换图恢复阶段：阻止所有玩家使用插件指令
    if (IsOldPhaseRestrictionActive())
    {
        TPrintCenter(client, "AssignWait");
        return Plugin_Handled;
    }

    int maxInfected = g_iCvars[Cvar_MaxInfected];
    if (maxInfected == 0)
        return Plugin_Handled;    // 功能被禁用

    if (GetClientTeam(client) != TEAM_SPECTATOR)
    {
        TPrintHint(client, "OnlySpectator");
        return Plugin_Handled;
    }

    if (!CheckCooldown(client))
        return Plugin_Handled;

    if (GetInfectedPlayerCount() >= maxInfected)
    {
        TPrintHint(client, "InfectedFull");
        return Plugin_Handled;
    }

    float delay = g_fCvars[Cvar_Cooldown];
    if (delay <= 0.0)
    {
        ExecuteJoin3(client);
    }
    else
    {
        TPrintHint(client, "JoinInfected", delay);
        CreateTimer(delay, Timer_Join3, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
    }

    return Plugin_Handled;
}

/**
 * 执行加入感染者逻辑
 */
void ExecuteJoin3(int client)
{
    if (!client || !IsClientInGame(client))
        return;

    if (GetClientTeam(client) != TEAM_SPECTATOR)
        return;

    int maxInfected = g_iCvars[Cvar_MaxInfected];
    if (maxInfected == 0)
        return;

    if (GetInfectedPlayerCount() >= maxInfected)
    {
        TPrintHint(client, "InfectedFull");
        return;
    }

    g_bAutoTeamChange[client] = true;
    ChangeClientTeam(client, TEAM_INFECTED);
    TDelayedHint(client, "JoinedInfected");
}

/**
 * sm_join3 延迟执行定时器
 */
Action Timer_Join3(Handle timer, int userid)
{
    int client = GetClientOfUserId(userid);
    if (!client || !IsClientInGame(client))
        return Plugin_Stop;

    if (GetClientTeam(client) != TEAM_SPECTATOR)
        return Plugin_Stop;

    ExecuteJoin3(client);
    return Plugin_Stop;
}

// ==================== 换图/重开前闲置者快照与拦截钩子 ====================

MRESReturn DD_CDirector_OnChangeMissionVote_Pre(Address pThis, DHookParam hParams)
{
    SnapshotIdlePlayers("OnChangeMissionVote");
    return MRES_Ignored;
}

MRESReturn DD_CDirector_OnChangeChapterVote_Pre(Address pThis, DHookParam hParams)
{
    SnapshotIdlePlayers("OnChangeChapterVote");
    return MRES_Ignored;
}

MRESReturn DD_CDirector_Restart_Pre(Address pThis, DHookReturn hReturn)
{
    // 重新开始当前战役（非首关）会在 Restart 内部通过 sub_1026D980
    // 自动接管闲置者；先记录并解绑。
    if (!L4D_IsFirstMapInScenario())
        SnapshotIdlePlayers("CDirector::Restart");

    return MRES_Ignored;
}

MRESReturn DD_CDirector_TakeOverIdlePlayers_Pre(DHookReturn hReturn)
{
    // changelevel 路径：引擎遍历玩家并自动接管闲置者的精确循环。
    SnapshotIdlePlayers("PreparePlayerEntitiesForChangelevel");
    return MRES_Ignored;
}

/**
 * 在投票/换图前记录闲置者，并解除闲置者与 SurvivorBot 的绑定。
 * 该快照会保留到本张地图结束，供 CapturePlayersToMap 覆盖引擎自动接管后的实时阵营。
 */

void SnapshotIdlePlayers(const char[] reason)
{
    // 不能每次重建快照：OnChangeMissionVote 记录 TEAM_IDLE 后，
    // 后续 Prepare/changelevel 阶段玩家已经变成旁观者，再重建会得到空表，
    // 把前面正确的闲置记录清掉。保留已有记录，只补充新发现的闲置者。
    if (g_hVoteIdleSnapshot == null)
        g_hVoteIdleSnapshot = new StringMap();

    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || IsFakeClient(i))
            continue;

        // 先把闲置者与 Bot 解绑，清掉 Bot 上的 m_humanSpectatorUserID，
        // 让引擎这次过渡不再把它当成“需要保留的闲置者”。
        int bot = GetBotOfIdlePlayer(i);
        if (bot != 0 && g_hSDK_SurvivorBot_ResetHumanSpectator != null)
        {
            SDKCall(g_hSDK_SurvivorBot_ResetHumanSpectator, bot);
            DebugLog("[Unify] %s: 解除闲置者 client=%d 与 Bot=%d 的绑定", reason, i, bot);
        }

        char id[64];
        if (!GetPlayerIdentifier(i, id, sizeof(id)))
            continue;

        strcopy(g_sCachedIdentifier[i], sizeof(g_sCachedIdentifier[]), id);
        g_iCachedFaction[i] = GetRealFaction(i);
        g_bCachedValid[i]   = true;

        // 解绑之后 GetRealFaction 会变成旁观者(1)，因此这里按解绑前的闲置身份记录。
        if (bot != 0 || g_iCachedFaction[i] == TEAM_IDLE)
        {
            g_iCachedFaction[i] = TEAM_IDLE;
            g_hVoteIdleSnapshot.SetValue(id, TEAM_IDLE);
        }
    }

    DebugLog("[Unify] %s: 记录 %d 名闲置者快照", reason, g_hVoteIdleSnapshot.Size);
}

/**
 * changelevel / changelevel2 控制台命令监听：
 * 这是所有换图路径（内置投票、换图插件、管理员命令）真正执行前的统一时机，
 * 此时玩家仍在服务器内，可以安全抓取 unify。
 */
Action Command_ChangeLevel(int client, const char[] command, int argc)
{
    if (!g_bUnifyFinalized)
        FinalizePlayerTables("changelevel command");

    return Plugin_Continue;
}

/**
 * 延迟拦截：将玩家从游戏自动分配的队伍移回旁观者
 * 调用方在玩家进服后延迟 1 秒执行，避免首位玩家实体未初始化完成时
 * 强制切队导致“死亡生还者”状态。
 */
Action Timer_BlockAutoAssign(Handle timer, int userid)
{
    int client = GetClientOfUserId(userid);
    if (!client || !IsClientInGame(client))
        return Plugin_Stop;

    // 【总开关】自动阵营处理关闭时：不干预阵营
    if (!IsAutoFactionAllowed())
        return Plugin_Stop;

    // 老玩家处置限制生效期间 / 老玩家本人：不强制移回旁观者
    if (IsOldPhaseRestrictionActive())
        return Plugin_Stop;

    if (g_bIsOldPlayer[client] || HasTag(client, TAG_OLD_PROCESSED))
        return Plugin_Stop;

    // 玩家已由插件完成分配、正等待其自行按左键接管 Bot → 放手，不要干预。
    //
    // 这是自动分配开启时特有的问题：
    // 该路径会在 OnClientPutInServer 里额外排一个本定时器，
    // 于是同一秒内 Timer_AutoAssignFaction 刚把玩家附属到 Bot，
    // 本定时器就读到 effectiveTeam == TEAM_IDLE，
    // 进而 L4D_TakeOverBot 把玩家接管进生还者队伍 —— 既刷新生还者 Bot，
    // 又让玩家脱离"等按左键"的正常等待态。
    // 判定依据：已带"成功分配"标记或已绑定到某个 Bot（闲置态）即视为已分配完成。
    if (HasTag(client, TAG_ASSIGNED) || GetBotOfIdlePlayer(client) != 0)
        return Plugin_Stop;

    // 使用 GetEffectiveFaction 检测实际阵营（包括闲置者）
    // 闲置者：附属在生还者Bot身上，GetClientTeam返回旁观者，但实际是闲置状态
    int effectiveTeam = GetEffectiveFaction(client);
    if (effectiveTeam == TEAM_SURVIVOR || effectiveTeam == TEAM_INFECTED || effectiveTeam == TEAM_IDLE)
    {
        // 闲置者：先接管Bot解除附属状态，再移到旁观者
        if (effectiveTeam == TEAM_IDLE)
        {
            L4D_TakeOverBot(client);
        }

        g_bAutoTeamChange[client] = true;
        ChangeClientTeam(client, TEAM_SPECTATOR);
        g_bAutoTeamChange[client] = false;

        // 交给新玩家处置模块按 All_round_automatic_faction 重新分派
        if (g_iCvars[Cvar_AutoFaction] > 0)
            CreateTimer(1.0, Timer_AutoAssignFaction, userid, TIMER_FLAG_NO_MAPCHANGE);
    }
    return Plugin_Stop;
}

/**
 * ============================================================================
 * 新玩家处置模块
 *
 * 统一入口为 HandleNewPlayerAssign(client)，按 All_round_automatic_faction 分派：
 *   0 = 处理结束（不分配）
 *   1 = 生还者优先：未持"已尝试生还者分配"→生还者阶段；已持→感染者阶段；两者都持→提示结束
 *   2 = 感染者优先：对称逻辑
 *   3 = 平衡：生还者人数 > 感染者人数 → 先感染者后生还者；否则先生还者后感染者；两者都持→提示结束
 *
 * 任一阶段"成功分配"即结束（带 TAG_ASSIGNED 标记，不再进入后续阶段）。
 * ============================================================================
 */

/** 先尝试生还者分配，失败则继续尝试感染者分配（"生还者优先"） */
void TryNewPlayerSurvivorFirst(int client)
{
    if (!HasTag(client, TAG_TRIED_SURVIVOR))
    {
        StartNewPlayerSurvivorAssign(client);
        return;
    }

    if (!HasTag(client, TAG_TRIED_INFECTED))
    {
        TryNewPlayerInfectedAssign(client);
        return;
    }

    // ========================================================================
    // 【兜底 · 唯一的触发点】两个阵营都确认没有位置之后，才检查死亡生还者 Bot
    //
    // 【时机 —— 这点很关键，写错会导致行为错误】
    //   本段必须留在"两个阵营都尝试完毕"之后，【不能】提前到
    //   TryAssignNewPlayerSurvivor / TryNewPlayerInfectedAssign 内部。
    //   反例：生还者优先模式 + 感染者还有空位时，正确行为是按策略加入感染者；
    //     若在"生还者找不到活着的空闲 Bot"那一刻就抢着接管死亡 Bot，
    //     玩家会被错误地塞进生还者的死亡名额，而不是加入感染者。
    //
    // 【为什么需要】
    //   GetSurvivorPlayerCount() 按"阵营人数"计数，【死亡的生还者同样占名额】。
    //   于是会出现"生还者 4/4，但其中已经有人死了、新玩家却进不来"的局面 ——
    //   场上的死亡名额其实是可以复用的。
    //
    // 【处理方式 —— 与 !join2 的 ExecuteJoin2 完全一致】
    //   直接接管那台死亡 Bot。L4D_TakeOverBot 会把玩家放进生还者队伍，
    //   角色身份沿用该 Bot，死亡状态交由游戏正常的救援 / 电击棒机制处理。
    //
    // 【不加"生还者是否已满"守卫的原因】
    //   典型场景恰恰就是"生还者已满"。GetSurvivorPlayerCount() 统计真人 + 带绑定的闲置/占位 Bot，
    //   加 < max 的守卫会在满员时整段跳过，功能等于没做。
    //   接管一台已占名额的死亡 Bot 并不新增生还者槽位。
    //
    // 【顺序】先找活着的空闲 Bot（上面已试过）→ 再找死亡 Bot → 都没有才留在旁观者。
    // ========================================================================
    int deadBot = FindDeadSurvivorBot();
    if (deadBot)
    {
        DebugLog("[NewPlayer] client=%d 两个阵营分配均失败，但发现可接管的死亡生还者 Bot=%d，改为接管它",
                 client, deadBot);

        TakeOverDeadBot(client, deadBot);
        SetTag(client, TAG_ASSIGNED);    // 标记已分配，避免后续重复处理
        TDelayedHint(client, "JoinedSurvivor");
        return;
    }

    TPrintHint(client, "AllFull");
    DebugLog("[NewPlayer] client=%d 两个阵营的分配都已尝试过，留在旁观者", client);
}

/** 先尝试感染者分配，失败则继续尝试生还者分配（"感染者优先"） */
void TryNewPlayerInfectedFirst(int client)
{
    if (!HasTag(client, TAG_TRIED_INFECTED))
    {
        TryNewPlayerInfectedAssign(client);
        return;
    }

    if (!HasTag(client, TAG_TRIED_SURVIVOR))
    {
        StartNewPlayerSurvivorAssign(client);
        return;
    }

    // ========================================================================
    // 【兜底 · 唯一的触发点】两个阵营都确认没有位置之后，才检查死亡生还者 Bot
    //
    // 【时机 —— 这点很关键，写错会导致行为错误】
    //   本段必须留在"两个阵营都尝试完毕"之后，【不能】提前到
    //   TryAssignNewPlayerSurvivor / TryNewPlayerInfectedAssign 内部。
    //   反例：生还者优先模式 + 感染者还有空位时，正确行为是按策略加入感染者；
    //     若在"生还者找不到活着的空闲 Bot"那一刻就抢着接管死亡 Bot，
    //     玩家会被错误地塞进生还者的死亡名额，而不是加入感染者。
    //
    // 【为什么需要】
    //   GetSurvivorPlayerCount() 按"阵营人数"计数，【死亡的生还者同样占名额】。
    //   于是会出现"生还者 4/4，但其中已经有人死了、新玩家却进不来"的局面 ——
    //   场上的死亡名额其实是可以复用的。
    //
    // 【处理方式 —— 与 !join2 的 ExecuteJoin2 完全一致】
    //   直接接管那台死亡 Bot。L4D_TakeOverBot 会把玩家放进生还者队伍，
    //   角色身份沿用该 Bot，死亡状态交由游戏正常的救援 / 电击棒机制处理。
    //
    // 【不加"生还者是否已满"守卫的原因】
    //   典型场景恰恰就是"生还者已满"。GetSurvivorPlayerCount() 统计真人 + 带绑定的闲置/占位 Bot，
    //   加 < max 的守卫会在满员时整段跳过，功能等于没做。
    //   接管一台已占名额的死亡 Bot 并不新增生还者槽位。
    //
    // 【顺序】先找活着的空闲 Bot（上面已试过）→ 再找死亡 Bot → 都没有才留在旁观者。
    // ========================================================================
    int deadBot = FindDeadSurvivorBot();
    if (deadBot)
    {
        DebugLog("[NewPlayer] client=%d 两个阵营分配均失败，但发现可接管的死亡生还者 Bot=%d，改为接管它",
                 client, deadBot);

        TakeOverDeadBot(client, deadBot);
        SetTag(client, TAG_ASSIGNED);    // 标记已分配，避免后续重复处理
        TDelayedHint(client, "JoinedSurvivor");
        return;
    }

    TPrintHint(client, "AllFull");
    DebugLog("[NewPlayer] client=%d 两个阵营的分配都已尝试过，留在旁观者", client);
}

/** 按分配策略处理一名新玩家 */
void HandleNewPlayerAssign(int client)
{
    if (!client || !IsClientInGame(client) || IsFakeClient(client))
        return;

    // 【总开关】自动阵营处理关闭时不分配（由 IsAutoFactionAllowed 统一判断）
    if (!IsAutoFactionAllowed())
        return;

    // 老玩家（含已处理完成的）永远不进入新玩家处置模块
    if (g_bIsOldPlayer[client] || HasTag(client, TAG_OLD_PROCESSED))
        return;

    // 已经成功分配过，不再处理
    if (HasTag(client, TAG_ASSIGNED))
        return;

    // 必须在旁观者队伍才会被分配
    if (GetClientTeam(client) != TEAM_SPECTATOR)
        return;

    int mode = g_iCvars[Cvar_AutoFaction];
    DebugLog("[NewPlayer] client=%d 开始分配：模式=%d 生还者=%d/%d 感染者=%d/%d triedS=%d triedI=%d",
             client, mode, GetSurvivorPlayerCount(), g_iCvars[Cvar_MaxSurvivor],
             GetInfectedPlayerCount(), g_iCvars[Cvar_MaxInfected],
             HasTag(client, TAG_TRIED_SURVIVOR), HasTag(client, TAG_TRIED_INFECTED));

    switch (mode)
    {
        case 0:
        {
            // 不分配：玩家保持旁观者，处理结束
            DebugLog("[NewPlayer] client=%d 分配策略=0（不分配），处理结束", client);
        }
        case 1:
        {
            TryNewPlayerSurvivorFirst(client);
        }
        case 2:
        {
            TryNewPlayerInfectedFirst(client);
        }
        case 3:
        {
            // 平衡：人少的一方优先
            if (GetSurvivorPlayerCount() > GetInfectedPlayerCount())
            {
                DebugLog("[NewPlayer] client=%d 平衡模式：生还者(%d)多于感染者(%d)，先尝试感染者",
                         client, GetSurvivorPlayerCount(), GetInfectedPlayerCount());
                TryNewPlayerInfectedFirst(client);
            }
            else
            {
                DebugLog("[NewPlayer] client=%d 平衡模式：生还者(%d)不多于感染者(%d)，先尝试生还者",
                         client, GetSurvivorPlayerCount(), GetInfectedPlayerCount());
                TryNewPlayerSurvivorFirst(client);
            }
        }
        default:
        {
            TryNewPlayerSurvivorFirst(client);
        }
    }
}

/**
 * 生还者分配阶段
 *   未满（生还者人数 < All_round_survivor_number_of_players）→ 执行一次 SpawnCheck，
 *       尝试一次空闲 Bot 附属并标记"成功分配"；
 *       若需要补建 Bot，或执行 SpawnCheck 时场上一个生还者都没有（第一个进服的人），
 *       则锁定 Bot 后延迟 1 秒再附属。
 *   已满或本次尝试失败 → 标记"已尝试生还者分配"，通知新玩家处置模块继续处理。
 */
void StartNewPlayerSurvivorAssign(int client)
{
    if (!client || !IsClientInGame(client) || IsFakeClient(client))
        return;

    // 【重入保护】
    //   本阶段可能被多条路径重复触发：
    //     OnClientPutInServer → Timer_BlockAutoAssign → Timer_AutoAssignFaction
    //     DD_CCSPlayer_ChangeTeam_Pre（引擎 ChangeTeam(0) / 兜底拦截）→ Timer_AutoAssignFaction
    //     Timer_AutoAssignFaction 自身
    //   重复进入会重复 SpawnCheck、重复锁定 Bot，所以必须先检查标记再继续。
    if (HasTag(client, TAG_TRIED_SURVIVOR) || HasTag(client, TAG_ASSIGNED))
        return;

    int maxSurvivor   = g_iCvars[Cvar_MaxSurvivor];
    int survivorCount = GetSurvivorPlayerCount();

    if (survivorCount >= maxSurvivor)
    {
        // 生还者已满：标记并交给下一阶段
        SetTag(client, TAG_TRIED_SURVIVOR);
        DebugLog("[NewPlayer] client=%d 生还者已满(%d/%d)，标记已尝试生还者分配，继续处理",
                 client, survivorCount, maxSurvivor);
        HandleNewPlayerAssign(client);
        return;
    }

    // 引擎正在恢复过渡 Bot：整个生还者分配流程延后，1 秒后重走完整流程。
    //   此时场上还没有属于各老玩家的 Bot，进入流程只会空转并白白消耗一次分配机会。
    if (ShouldDeferForBotRestore(client, "新玩家分配(入口)"))
    {
        CreateTimer(1.0, Timer_AutoAssignFaction, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
        return;
    }

    // 只有真正进入生还者搜寻才显示提示；名额已满时不会再提示
    g_fNewSearchHintUntil[client] = GetEngineTime() + float(NEW_ASSIGN_HINT_DURATION);
    g_fLastOldSearchHint[client]  = 0.0;

    // 记录"执行 SpawnCheck 时场上是否一个生还者都没有"（第一个进服的人）
    g_bNewNoSurvivor[client]      = !HasAnySurvivor();

    // 执行一次 SpawnCheck（满足 g_bRoundStart 与生还者数量条件时它才会真正创建 Bot）
    SpawnCheck();

    DebugLog("[NewPlayer] client=%d 生还者有名额(%d/%d)，已执行 SpawnCheck，尝试分配一次（无生还者=%d）",
             client, survivorCount, maxSurvivor, g_bNewNoSurvivor[client]);

    // 【只尝试一次】不建立每秒重试的搜寻定时器，避免与本阶段的重复触发叠加。
    if (TryAssignNewPlayerSurvivor(client))
        return;

    // 需要延后但不消耗本次分配机会的场景（补建 Bot / 首个进服者；另保留防御性队伍 0 分支，
    //   正常不可达）会锁定一台 Bot 并【自己】排好 Timer_NewPlayerDelayedAttach。
    //   此时绝不能标记 TAG_TRIED_SURVIVOR —— 那个延迟定时器开头就有
    //   "HasTag(TAG_TRIED_SURVIVOR) → return"的守卫，标了就等于取消这次附属。
    if (g_iPendingBot[client] != 0)
    {
        DebugLog("[NewPlayer] client=%d 已锁定待附属 Bot=%d，等待延迟附属落地", client, g_iPendingBot[client]);
        return;
    }

    // 一次没拿到存活 Bot → 直接进入下一阶段（感染者 / 死亡 Bot 兜底），不再反复重试
    SetTag(client, TAG_TRIED_SURVIVOR);
    DebugLog("[NewPlayer] client=%d 生还者分配一次尝试未成功，标记已尝试生还者分配，继续处理", client);
    HandleNewPlayerAssign(client);
}

/**
 * 【Bot 恢复期的统一休眠判定】
 *
 * 引擎正在按过渡信息恢复它自己那批 Bot（PrepRestoreBots() 为真）时，
 * 插件一切"需要 Bot 才能继续"的流程都应暂停 —— 此刻场上还没有属于各老玩家的 Bot，
 * 任何查找都必然失败；若在恢复期间照常执行，会发生空转，或把玩家误判为
 * “生还者分配失败”而转去感染者。
 *
 * 因此这里提供一个统一的"休眠"入口：
 *   调用方在流程开头调用本函数，返回 true 就表示"本次什么都不做，稍后再来"。
 *   休眠累计按实际经过的时间计算，不依赖调用方的调用频率。
 *
 * 【兜底】累计休眠超过 BOT_RESTORE_SLEEP_MAX_MS 后强制放行，
 *   避免引擎的过渡状态万一卡住时，整个流程被永久挂起（这类"静默失效"最难排查）。
 *   离开休眠状态超过 BOT_RESTORE_SLEEP_RESET 秒后视为新一轮等待，累计值清零。
 *
 * @param client       目标玩家
 * @param context      日志用的场景名（如 "新玩家分配" / "老玩家分配" / "补建 Bot"）
 * @return             true = 本次暂缓（本次调用不做任何事）；false = 可以正常继续
 */
bool ShouldDeferForBotRestore(int client, const char[] context)
{
    if (!PrepRestoreBots())
        return false;

    float now = GetEngineTime();

    // 首次进入，或距离上次休眠已超过重置窗口 → 视为新一轮等待
    if (g_fBotSleepLast[client] == 0.0
        || (now - g_fBotSleepLast[client]) > BOT_RESTORE_SLEEP_RESET)
    {
        g_fBotSleepTotal[client] = 0.0;
    }
    else
    {
        g_fBotSleepTotal[client] += (now - g_fBotSleepLast[client]);
    }

    g_fBotSleepLast[client] = now;

    if (g_fBotSleepTotal[client] * 1000.0 >= float(BOT_RESTORE_SLEEP_MAX_MS))
    {
        DebugLog("[BotSleep] client=%d %s：累计休眠已达上限 %.0f 秒，强制放行（可能是引擎过渡状态异常）",
                 client, context, g_fBotSleepTotal[client]);
        g_fBotSleepTotal[client] = 0.0;
        return false;
    }

    DebugLog("[BotSleep] client=%d %s：引擎正在恢复过渡 Bot，本次暂缓（累计 %.0f 秒）",
             client, context, g_fBotSleepTotal[client]);
    return true;
}

/**
 * 尝试把新玩家附属到一个空闲生还者 Bot
 * @return true=已发出附属指令（分配成功，已带"成功分配"标记）
 */
bool TryAssignNewPlayerSurvivor(int client)
{
    if (!client || !IsClientInGame(client) || IsFakeClient(client))
        return false;

    if (HasTag(client, TAG_ASSIGNED) || HasTag(client, TAG_TRIED_SURVIVOR))
        return false;

    if (GetClientTeam(client) != TEAM_SPECTATOR)
        return false;

    // 每次尝试前都执行一次 SpawnCheck：
    //   - 它自身带 g_bRoundStart 门槛，回合未开始时不会创建 Bot；
    //   - 引擎正在恢复过渡 Bot（PrepRestoreBots）或老玩家阶段后 1 秒锁定期间不增删；
    //   - 其余时间只会把生还者补齐到目标上限，不会刷爆。
    // 这样"进服瞬间回合还没开始"的情况下，回合一开始就能立刻拿到 Bot。
    SpawnCheck();

    // ---- 本次执行上次锁定的 Bot（延迟 1 秒附属的落地） ----
    if (g_iPendingBot[client] != 0)
    {
        int bot               = g_iPendingBot[client];
        g_iPendingBot[client] = 0;

        if (IsFreeSurvivorBot(bot))
        {
            AttachNewPlayerToBot(client, bot);
            return true;
        }
        // 期间 Bot 失效或被占走 → 退回正常查找
    }

    int bot = FindFreeSurvivorBot();
    if (!bot)
    {
        // 场上没有空闲 Bot：由 EnsureFreeSurvivorBot 在“非过渡 Bot 恢复窗口 +
        // 回合已开始 + 未达生还者目标上限”时主动补建；否则只查询、不创建。
        int ensureResult = EnsureFreeSurvivorBot(client);
        bot              = FindFreeSurvivorBot();
        // 注意：这里【不做】死亡 Bot 兜底。
        //   本函数只负责"生还者优先"这一侧；此时感染者可能还有空位，
        //   调用方会继续走感染者分配。若在这里就抢着接管死亡 Bot，
        //   会让"生还者优先 + 感染者有空位"的玩家被错误塞进生还者的死亡名额，
        //   而不是按策略加入感染者。
        //   死亡 Bot 兜底统一放在 TryNewPlayerSurvivorFirst / TryNewPlayerInfectedFirst
        //   的末端 —— 也就是"两个阵营都确认没有位置"之后。
        if (!bot)
            return false;

        // 刚补建出来的 Bot 需要一拍时间让引擎/客户端同步
        if (ensureResult == BOT_ENSURE_SPAWNED)
        {
            g_iPendingBot[client] = bot;
            DebugLog("[NewPlayer] client=%d 补建并锁定空闲 Bot=%d，延迟附属", client, bot);

            // 需要延迟一拍附属：这里必须自己排一次 Timer_NewPlayerDelayedAttach，
            //   否则锁定的 Bot 永远不会真正落地。
            CreateTimer(NEW_ASSIGN_FIRST_DELAY, Timer_NewPlayerDelayedAttach,
                        GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
            return false;
        }
    }

    // 防御性分支：引擎可能把刚进服的玩家先置为队伍 0；但本函数入口已要求旁观者，
    // 正常调用链不会到达这里，保留以防调用方条件变化。
    if (GetClientTeam(client) == 0)
    {
        g_iPendingBot[client]     = bot;

        g_bAutoTeamChange[client] = true;
        ChangeClientTeam(client, TEAM_SPECTATOR);
        g_bAutoTeamChange[client] = false;

        DebugLog("[NewPlayer] client=%d 阵营=0（引擎尚未分配），已设为旁观者，锁定 Bot=%d 延迟附属", client, bot);

        // 阵营为 0 的分支同样需要延迟附属
        CreateTimer(NEW_ASSIGN_FIRST_DELAY, Timer_NewPlayerDelayedAttach,
                    GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
        return false;
    }

    // 第一个进服的玩家：执行 SpawnCheck 时场上一个生还者都没有 → 延迟 1 秒再附属
    if (g_bNewNoSurvivor[client])
    {
        g_bNewNoSurvivor[client] = false;
        g_iPendingBot[client]    = bot;

        CreateTimer(NEW_ASSIGN_FIRST_DELAY, Timer_NewPlayerDelayedAttach,
                    GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);

        DebugLog("[NewPlayer] client=%d 进服时场上无生还者，发现空闲 Bot=%d，延迟 %.1f 秒再附属",
                 client, bot, NEW_ASSIGN_FIRST_DELAY);
        return false;
    }

    AttachNewPlayerToBot(client, bot);
    return true;
}

/** 延迟附属定时器（补建 Bot / 首个进服者 / 防御性队伍 0 分支：锁定后延迟 1 秒再附属） */
public Action Timer_NewPlayerDelayedAttach(Handle timer, int userid)
{
    int client = GetClientOfUserId(userid);
    if (!client || !IsClientInGame(client) || IsFakeClient(client))
        return Plugin_Stop;

    if (HasTag(client, TAG_ASSIGNED) || HasTag(client, TAG_TRIED_SURVIVOR) || g_bIsOldPlayer[client])
        return Plugin_Stop;

    if (GetClientTeam(client) != TEAM_SPECTATOR)
        return Plugin_Stop;

    int bot               = g_iPendingBot[client];
    g_iPendingBot[client] = 0;

    // 锁定的 Bot 仍可用 → 直接附属
    if (IsFreeSurvivorBot(bot) && AttachNewPlayerToBot(client, bot))
        return Plugin_Stop;

    // 防御性分支（正常不可达，入口已要求旁观者）：阵营仍为 0 → 先推到旁观者，再重排本定时器
    //   （ChangeClientTeam 之后阵营就不再是 0，所以最多多跑一轮，不会无限循环）
    if (GetClientTeam(client) == 0)
    {
        g_bAutoTeamChange[client] = true;
        ChangeClientTeam(client, TEAM_SPECTATOR);
        g_bAutoTeamChange[client] = false;

        g_iPendingBot[client]     = bot;
        CreateTimer(NEW_ASSIGN_FIRST_DELAY, Timer_NewPlayerDelayedAttach,
                    GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
        return Plugin_Stop;
    }

    // 其余失败（锁定的 Bot 被占走 / 已失效）→ 生还者阶段到此为止，交给下一阶段。
    //   这里必须自己收尾并标记已尝试，否则玩家会一直停在旁观者、两个 TAG 都没置位，
    //   既不会被分配给感染者，也永远走不到死亡 Bot 兜底。
    DebugLog("[NewPlayer] client=%d 延迟附属失败（Bot=%d 不可用或附属条件不满足），标记已尝试生还者分配，继续处理",
             client, bot);

    SetTag(client, TAG_TRIED_SURVIVOR);
    HandleNewPlayerAssign(client);
    return Plugin_Stop;
}

/**
 * 执行"把玩家附属到生还者 Bot"这一动作，并标记"成功分配"
 * @return true=附属指令已发出
 */
bool AttachNewPlayerToBot(int client, int bot)
{
    if (!client || !IsClientInGame(client) || IsFakeClient(client))
        return false;

    if (GetClientTeam(client) == 0)
        return false;

    // 不调用 ChangeClientTeam(client, 2)，防止首位玩家死亡 BUG
    L4D_SetHumanSpec(bot, client);
    SetPlayerObserverMode(client, OBSERVER_MODE_CHASE);
    SetEntPropEnt(client, Prop_Send, "m_hObserverTarget", bot);
    SetTag(client, TAG_ASSIGNED);

    // 清除待附属标记（延迟附属定时器已完成或本次直接附属成功）
    g_iPendingBot[client] = 0;

    // 黑底提示只显示一次；持续引导交给原版 VGUIMenu(takeover_survivor_bar) 提示

    TPrintHint(client, "AutoSurvivor");

    // ★ 同时尝试发送原版"按住左键以扮演 XXX"提示（客户端事件 takeover_survivor_bar）
    TrySendTakeoverPrompt(client);

    DebugLog("[NewPlayer] client=%d 分配结果=生还者（附属 Bot=%d）玩家生还者=%d/%d",
             client, bot, GetSurvivorPlayerCount(), g_iCvars[Cvar_MaxSurvivor]);
    return true;
}

/**
 * 感染者分配阶段
 *   未满（感染者人数 < All_round_Infection_number_of_players）→ 直接加入感染者，标记"成功分配"
 *   已满 → 标记"已尝试感染者分配"，通知新玩家处置模块继续处理
 */
void TryNewPlayerInfectedAssign(int client)
{
    if (!client || !IsClientInGame(client) || IsFakeClient(client))
        return;

    int maxInfected   = g_iCvars[Cvar_MaxInfected];
    int infectedCount = GetInfectedPlayerCount();

    if (maxInfected > 0 && infectedCount < maxInfected)
    {
        g_bAutoTeamChange[client] = true;
        ChangeClientTeam(client, TEAM_INFECTED);
        g_bAutoTeamChange[client] = false;

        SetTag(client, TAG_ASSIGNED);
        TPrintHint(client, "AutoInfected");
        DebugLog("[NewPlayer] client=%d 分配结果=感染者（真人感染=%d/%d）",
                 client, infectedCount, maxInfected);
        return;
    }

    SetTag(client, TAG_TRIED_INFECTED);
    DebugLog("[NewPlayer] client=%d 感染者已满或已禁用(%d/%d)，标记已尝试感染者分配，继续处理",
             client, infectedCount, maxInfected);
    HandleNewPlayerAssign(client);
}

/**
 * 延迟自动分配阵营定时器回调
 * 若此时老玩家处置阶段的限制仍生效（未到 calm_time），就每秒重排一次等待解禁；
 * 新玩家处置模块在该限制期内停用。
 */
Action Timer_AutoAssignFaction(Handle timer, int userid)
{
    int client = GetClientOfUserId(userid);
    if (!client || !IsClientInGame(client) || IsFakeClient(client))
        return Plugin_Stop;

    if (IsOldPhaseRestrictionActive())
    {
        // 老玩家处置限制生效期间新玩家处置模块停用 → 等它解除
        CreateTimer(1.0, Timer_AutoAssignFaction, userid, TIMER_FLAG_NO_MAPCHANGE);
        return Plugin_Stop;
    }

    HandleNewPlayerAssign(client);
    return Plugin_Stop;
}

// ==================== 换图阵营保留系统 ====================

/**
 * 是否为可用于匹配的 Steam2 标识符
 * 过滤 PENDING / LAN / BOT 等非唯一占位值，避免把它们当 SteamID 记录。
 */
bool IsUsableSteamIdentifier(const char[] identifier)
{
    if (identifier[0] == '\0')
        return false;
    if (StrEqual(identifier, "STEAM_ID_PENDING", false)
        || StrEqual(identifier, "STEAM_ID_LAN", false)
        || StrEqual(identifier, "BOT", false))
        return false;
    return strncmp(identifier, "STEAM_", 6) == 0;
}

/**
 * 获取玩家 Steam2 标识符
 * 先按默认 validate=true 获取；失败时再用 validate=false 取一次并过滤占位值，
 * 避免本地主机/认证校验瞬时未就绪时直接判定“取不到 SteamID”。
 */
bool GetSteamIdentifier(int client, char[] identifier, int maxlen)
{
    if (GetClientAuthId(client, AuthId_Steam2, identifier, maxlen)
        && IsUsableSteamIdentifier(identifier))
        return true;
    if (GetClientAuthId(client, AuthId_Steam2, identifier, maxlen, false)
        && IsUsableSteamIdentifier(identifier))
        return true;
    identifier[0] = '\0';
    return false;
}

/**
 * 获取玩家的标识符（用于老玩家匹配）
 * 根据 Cvar_OldPlayerMatchMode 返回 steamId 或 IP
 * @param client 玩家客户端索引
 * @param identifier 输出缓冲区
 * @param maxlen 缓冲区大小
 * @return true=成功获取，false=失败
 */
bool GetPlayerIdentifier(int client, char[] identifier, int maxlen)
{
    int mode = g_iCvars[Cvar_OldPlayerMatchMode];
    if (mode == 2)
    {
        // 使用 IP 地址匹配
        char ip[64];
        // reject127=false，允许本地连接
        if (GetClientIP(client, ip, sizeof(ip), false) && ip[0] != '\0' && !StrEqual(ip, "0.0.0.0"))
        {
            // 去掉端口号（正向扫描并记录最后一个冒号，兼容 IPv6）
            int lastColon = -1;
            for (int j = 0; ip[j] != '\0'; j++)
            {
                if (ip[j] == ':')
                    lastColon = j;
            }
            // 只有当冒号后面全是数字（端口号）时才截断
            if (lastColon != -1)
            {
                bool isPort = true;
                for (int j = lastColon + 1; ip[j] != '\0'; j++)
                {
                    if (ip[j] < '0' || ip[j] > '9')
                    {
                        isPort = false;
                        break;
                    }
                }
                if (isPort)
                    ip[lastColon] = '\0';
            }
            Format(identifier, maxlen, "IP:%s", ip);
            return true;
        }
        // IP 获取失败时，回退到 steamId（如果可用）
        if (GetSteamIdentifier(client, identifier, maxlen))
            return true;
        return false;
    }
    else if (mode == 1)
    {
        // 使用 steamId 匹配
        return GetSteamIdentifier(client, identifier, maxlen);
    }
    return false;
}

/**
 * 获取玩家附属的生还者 Bot（判断是否为闲置者）
 * @param client 玩家客户端索引
 * @return Bot 的客户端索引，没有则返回 0
 */
int GetBotOfIdlePlayer(int client)
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && IsFakeClient(i) && GetClientTeam(i) == TEAM_SURVIVOR)
        {
            if (GetIdlePlayerOfBot(i) == client)
                return i;
        }
    }
    return 0;
}

/**
 * 获取玩家的有效阵营
 * 在生还者、感染者、旁观者基础上增加闲置者阵营
 * 闲置者：附属在生还者 Bot 身上的闲置玩家
 * @param client 玩家客户端索引
 * @return TEAM_SURVIVOR(2), TEAM_INFECTED(3), TEAM_SPECTATOR(1), 或 TEAM_IDLE(4)
 */
int GetEffectiveFaction(int client)
{
    if (!client || !IsClientInGame(client))
        return TEAM_SPECTATOR;

    int team = GetClientTeam(client);
    if (team == TEAM_SPECTATOR)
    {
        // 旁观者可能是闲置者（附属在生还者 Bot 身上）
        if (GetBotOfIdlePlayer(client) != 0)
            return TEAM_IDLE;
    }
    return team;
}

/**
 * 抓取当前所有真人玩家到指定表（SteamID/IP -> 阵营）。
 * 使用 GetRealFaction：闲置者记录为 TEAM_IDLE(4)，而不是旁观者。
 */
void CapturePlayersToMap(StringMap dst, const char[] reason)
{
    if (dst == null)
        return;

    dst.Clear();

    // OnSavingEntities / changelevel command 阶段通常可查询引擎客户端并刷新缓存（含闲置者状态）；
    // 本地 listen server/换图瞬间可能短暂 IsClientInGame=false，此时使用已缓存标识符；
    // 其余关图阶段实体可能已失效，只读缓存。
    bool safeToQuery = StrEqual(reason, "OnSavingEntities")
                    || StrEqual(reason, "changelevel command");

    int realConnected = 0;
    int inGameReal    = 0;
    int cacheFallback = 0;
    int idFailed      = 0;
    int noIdentifier  = 0;

    for (int i = 1; i <= MaxClients; i++)
    {
        // 安全阶段（OnSavingEntities / changelevel command）才访问引擎客户端；关图阶段完全不碰客户端实体
        if (safeToQuery)
        {
            // 只处理仍在连接的真人；真正断开时 OnClientDisconnect 已清缓存
            if (!IsClientConnected(i) || IsFakeClient(i))
                continue;

            realConnected++;

            if (IsClientInGame(i))
            {
                inGameReal++;
                char id[64];
                if (GetPlayerIdentifier(i, id, sizeof(id)))
                {
                    strcopy(g_sCachedIdentifier[i], sizeof(g_sCachedIdentifier[]), id);
                    g_iCachedFaction[i] = GetRealFaction(i);
                    g_bCachedValid[i]   = true;
                }
                else
                {
                    idFailed++;
                    DebugLog("[Unify] %s: client=%d 在游戏内但标识符获取失败（cachedValid=%d）",
                             reason, i, g_bCachedValid[i]);
                }
            }
            else if (g_bCachedValid[i] && g_sCachedIdentifier[i][0] != '\0')
            {
                // 本地 listen server / 换图瞬间可能短暂 IsClientInGame=false，但玩家仍连接且已有缓存
                cacheFallback++;
                DebugLog("[Unify] %s: client=%d 仍连接但不在游戏内，回退使用缓存标识符=%s team=%d",
                         reason, i, g_sCachedIdentifier[i], g_iCachedFaction[i]);
            }
            else
            {
                noIdentifier++;
                DebugLog("[Unify] %s: client=%d 仍连接但不在游戏内且无缓存标识符，跳过", reason, i);
                continue;
            }
        }

        // 关图阶段只使用缓存，不调用 IsClientInGame / GetClientTeam / GetPlayerIdentifier
        if (!g_bCachedValid[i] || g_sCachedIdentifier[i][0] == '\0')
            continue;

        int team = g_iCachedFaction[i];

        // 引擎换图/重新开始战役前会强制接管闲置者；
        // 提前记录的闲置快照优先，避免把“闲置过关”误记为生还者。
        if (g_hVoteIdleSnapshot != null)
        {
            int idleFlag;
            if (g_hVoteIdleSnapshot.GetValue(g_sCachedIdentifier[i], idleFlag))
                team = TEAM_IDLE;
        }

        if (team != TEAM_SURVIVOR && team != TEAM_INFECTED && team != TEAM_SPECTATOR && team != TEAM_IDLE)
            continue;

        dst.SetValue(g_sCachedIdentifier[i], team);
        DebugLog("[Unify] %s: client=%d %s team=%d", reason, i, g_sCachedIdentifier[i], team);
    }

    if (safeToQuery)
    {
        DebugLog("[Unify] %s: 抓取完成 %d 人（连接真人=%d 游戏内=%d 缓存回退=%d 标识符失败=%d 无标识=%d）",
                 reason, dst.Size, realConnected, inGameReal, cacheFallback, idFailed, noIdentifier);
    }
}

/**
 * 合并 coop / unify 两张表并落盘。
 *
 * ① coop 非空：记录合并取 coop∩unify
 *      - coop 与 unify 的交集才是最终表（中途退出的玩家被剔除）
 *      - unify 有而 coop 无的玩家忽略（下一关按新玩家）
 *      - 阵营值以 coop 为准（保留“闲置过关”状态）
 * ② coop 为空：直接使用 unify 作为最终表
 *      - 若本次是过关（info_changelevel 有效），仍保留过关场景标记，避免被降级成换图
 */
void FinalizePlayerTables(const char[] reason)
{
    if (g_bUnifyFinalized)
        return;
    g_bUnifyFinalized = true;

    delete g_hUnifyPlayers;
    g_hUnifyPlayers = new StringMap();
    CapturePlayersToMap(g_hUnifyPlayers, reason);

    int  coopSize           = (g_hCoopPlayers != null) ? g_hCoopPlayers.Size : 0;
    bool isCoop             = (coopSize > 0);
    // 过关信号以 OnSavingEntities 的 info_changelevel 为准；coop 只决定记录合并来源。
    // 若 OnSavingEntities 时没抓到人（本地主机/认证瞬时问题），但 changelevel 阶段 unify 抓到人，
    // 仍按过关处理，避免把已经记录到的玩家按“换图”路径处理。
    bool campaignTransition = g_bIsCampaignTransition || isCoop;
    g_bIsCampaignTransition = campaignTransition;

    if (g_hOldPlayerTeams == null)
        g_hOldPlayerTeams = new StringMap();
    g_hOldPlayerTeams.Clear();

    char identifier[64];
    int  team;

    // 兜底：unify 为空（客户端缓存已失效）时，宁可保留 coop，
    // 也不要清空整张记录表。
    if (isCoop && g_hUnifyPlayers.Size == 0)
    {
        DebugLog("[Unify] 警告：unify 为空，回退使用 coop 表");
        g_hOldPlayerTeams.Clear();
        StringMapSnapshot snap = g_hCoopPlayers.Snapshot();
        char              key[64];
        int               val;
        for (int i = 0; i < snap.Length; i++)
        {
            snap.GetKey(i, key, sizeof(key));
            if (g_hCoopPlayers.GetValue(key, val))
                g_hOldPlayerTeams.SetValue(key, val);
        }
        delete snap;
        SaveOldPlayersToFile();
        DebugLog("[Unify] 兜底写入 %d 名老玩家（coop）", g_hOldPlayerTeams.Size);
        return;
    }

    if (isCoop)
    {
        StringMapSnapshot snap    = g_hCoopPlayers.Snapshot();
        int               kept    = 0;
        int               dropped = 0;

        for (int i = 0; i < snap.Length; i++)
        {
            snap.GetKey(i, identifier, sizeof(identifier));
            if (!g_hCoopPlayers.GetValue(identifier, team))
                continue;

            if (g_hUnifyPlayers.GetValue(identifier, team))
            {
                g_hCoopPlayers.GetValue(identifier, team);
                g_hOldPlayerTeams.SetValue(identifier, team);
                kept++;
            }
            else
            {
                dropped++;
                DebugLog("[Unify] 剔除：%s 在 OnSavingEntities 后、地图关闭前退出", identifier);
            }
        }
        delete snap;

        DebugLog("[Unify] 过关场景：coop=%d unify=%d 保留=%d 剔除=%d",
                 coopSize, g_hUnifyPlayers.Size, kept, dropped);
    }
    else
    {
        StringMapSnapshot snap = g_hUnifyPlayers.Snapshot();
        for (int i = 0; i < snap.Length; i++)
        {
            snap.GetKey(i, identifier, sizeof(identifier));
            if (g_hUnifyPlayers.GetValue(identifier, team))
                g_hOldPlayerTeams.SetValue(identifier, team);
        }
        delete snap;

        DebugLog("[Unify] %s：直接使用 unify=%d 名玩家（coop=%d，过关信号=%d）",
                 campaignTransition ? "过关场景（coop 为空，使用 unify 兜底）" : "换图/非过关场景",
                 g_hUnifyPlayers.Size, coopSize, campaignTransition);
    }

    SaveOldPlayersToFile();

    DebugLog("[Unify] 最终写入 %d 名老玩家（场景=%s）", g_hOldPlayerTeams.Size, campaignTransition ? "过关" : "换图/非过关");
}

/**
 * 将老玩家记录持久化到文件，供下一张地图的 OnMapStart 读取
 */
void SaveOldPlayersToFile()
{
    if (g_hOldPlayerTeams == null || g_hOldPlayerTeams.Size == 0)
    {
        // 如果记录为空，删除可能存在的旧文件
        if (FileExists(RESTORE_FILE))
            DeleteFile(RESTORE_FILE);
        return;
    }

    KeyValues         kv   = new KeyValues("OldPlayers");
    StringMapSnapshot snap = g_hOldPlayerTeams.Snapshot();
    char              steamId[64];
    int               team;

    for (int i = 0; i < snap.Length; i++)
    {
        snap.GetKey(i, steamId, sizeof(steamId));
        if (g_hOldPlayerTeams.GetValue(steamId, team))
        {
            kv.JumpToKey(steamId, true);
            kv.SetNum("team", team);
            kv.GoBack();
        }
    }
    delete snap;

    kv.ExportToFile(RESTORE_FILE);
    delete kv;
}

/**
 * 从文件读取老玩家记录（下一张地图恢复用）
 */
void LoadOldPlayersFromFile()
{
    if (!FileExists(RESTORE_FILE))
        return;

    if (g_hOldPlayerTeams == null)
        g_hOldPlayerTeams = new StringMap();
    else
        g_hOldPlayerTeams.Clear();

    KeyValues kv = new KeyValues("OldPlayers");
    if (!kv.ImportFromFile(RESTORE_FILE))
    {
        delete kv;
        return;
    }

    if (!kv.GotoFirstSubKey())
    {
        delete kv;
        return;
    }

    char steamId[64];
    do
    {
        kv.GetSectionName(steamId, sizeof(steamId));
        int team = kv.GetNum("team", 0);
        if (team == TEAM_SURVIVOR || team == TEAM_INFECTED || team == TEAM_SPECTATOR || team == TEAM_IDLE)
        {
            g_hOldPlayerTeams.SetValue(steamId, team);
        }
    }
    while (kv.GotoNextKey());

    delete kv;

    // 加载成功后删除文件，避免重复读取
    DeleteFile(RESTORE_FILE);
}

/**
 * Left4DHooks 回调：幸存者试图离开安全区（Pre）
 *
 * 逻辑：
 *   - 起点是否有效完全由 NavArea spawn 属性判定（CheckStartAreaByNav）；
 *   - 有效时缓存传送目标：优先 PLAYER_START + CHECKPOINT 的初始安全区；
 *   - 生还者试图离开时，直接 TeleportEntity 到该 NavArea 中心（速度清零），
 *     返回 Plugin_Handled，不再依赖 warp_to_start_area 命令自行选点；
 *   - Nav 判定尚未完成时先返回 Handled 等待判定，不做无目标传送；
 *   - 判定无效 / 缺少 Nav 原生 / 超时 → MarkStartAreaUnsafe 解除限制并放行。
 *
 * 恢复阶段结束后不干预，返回 Plugin_Continue 让事件正常流转
 * 与 xiaolinRM_aifortify 的同回调共存：本插件在恢复阶段优先拦截，
 * 非恢复阶段完全放行，不影响 aifortify 的 Bot 管理逻辑
 */
public Action L4D_OnFirstSurvivorLeftSafeArea(int client)
{
    // 非恢复阶段：不干预，放行（离区提示由 OnGameFrame 轮询安全区状态处理）
    if (!IsOldPhaseRestrictionActive())
        return Plugin_Continue;

    // 仅处理生还者（感染者/旁观者不会触发此回调，此处为双保险）
    if (!client || !IsClientInGame(client) || GetClientTeam(client) != TEAM_SURVIVOR)
        return Plugin_Continue;

    // 先用 NavArea 属性校验起点（已判定则直接返回）
    CheckStartAreaByNav();

    // 已判定起点无效/缺少原生/超时：不拦截，放行
    if (g_bStartAreaUnsafe)
        return Plugin_Continue;

    // Nav 判定尚未完成：先阻止离开事件置位，但暂不传送到未确定的目标
    if (g_iStartAreaNavState == 0)
        return Plugin_Handled;

    // 防御：状态有效但目标缺失/传送失败 → 直接按无效处理并解除限制
    if (g_iStartAreaNavState != 1 || g_hStartSafeNavArea == Address_Null)
    {
        MarkStartAreaUnsafe("Nav 校验：起点安全区传送目标不可用");
        return Plugin_Continue;
    }

    if (!TeleportClientToStartSafeNav(client))
    {
        MarkStartAreaUnsafe("Nav 校验：无法计算起点安全区传送位置");
        return Plugin_Continue;
    }

    DebugLog("[SafeArea] client=%d 离开安全区 → 已传送回 NavArea 起点（PLAYER_START+CHECKPOINT 优先）",
             client);

    // 黑白提示框提示
    TPrintHint(client, "Connecting");

    // 阻止离开安全区事件
    return Plugin_Handled;
}

// ============================================================================
// 安全区 → 非安全区 状态检测（由 OnGameFrame 每帧调用）
//
// 使用 Left4DHooks 的 L4D_HasAnySurvivorLeftSafeArea() 读取引擎状态：
//   - 只有生还者真正离开安全区后，引擎状态才变为 true；
//     Pre 拦截/传送回安全区时保持 false，不会误提示；
//   - 新回合/团灭同图重开时引擎将状态复位为 false，下一回合再离开会再次出现
//     false → true，因此无需按地图复位"已提示"标记；
//   - 每帧比较状态转变，只在 false → true 时提示一次，同一轮不会重复提示；
//   - 换图/插件重载后先采样当前值，避免加载瞬间误提示。
//   - 引擎确认生还者已离开安全区（包括首帧采样后持续为 true、
//     离区回调漏接等情形），立即解除老玩家处置限制，
//     不再让 All_round_old_process_calm_time 继续生效。
// ============================================================================
void HandleOldPhaseAfterSafeAreaLeft()
{
    if (g_iOldPhaseState == OLD_PHASE_OFF || g_bOldPhaseCalm)
        return;

    LiftOldPhaseRestrictions("生还者已离开安全区，calm_time 不再生效");
}

void CheckSafeAreaTransition()
{
    bool bLeft = L4D_HasAnySurvivorLeftSafeArea();

    // 首帧/换图后只采样当前状态，不把加载瞬间视为"刚离开安全区"
    if (!g_bSafeAreaStateReady)
    {
        g_bSafeAreaStateReady = true;
        g_bHasAnySurvivorLeftSafeArea = bLeft;
        // 首帧只采样，不立即解除限制：避免加载瞬间的瞬时状态造成误判；
        // 若下一帧 bLeft 仍为 true，会走下面的"状态维持"分支并解除限制。
        return;
    }

    if (bLeft == g_bHasAnySurvivorLeftSafeArea)
    {
        if (bLeft)
            HandleOldPhaseAfterSafeAreaLeft();
        return;
    }

    g_bHasAnySurvivorLeftSafeArea = bLeft;

    if (bLeft)
    {
        TPrintChatAll("PrefixHintSpace", "SurvivorLeft");
        DebugLog("[SafeArea] L4D_HasAnySurvivorLeftSafeArea() → true：生还者已离开安全区，已提示全体");
        HandleOldPhaseAfterSafeAreaLeft();
    }
    else
    {
        DebugLog("[SafeArea] L4D_HasAnySurvivorLeftSafeArea() → false：新回合/重置，等待下一轮离开提示");
    }
}

/**
 * 判断一个 TerrorNavArea 是否属于引擎认定的安全区。
 * 引擎 SurvivorsInSafeArea 只检查 SPAWN_CHECKPOINT；
 * SPAWN_PLAYER_START 只标识“回合出生点”，单独存在并不足以让引擎认为在安全区。
 */
bool IsNavAreaStartSafe(Address area)
{
    if (area == Address_Null)
        return false;

    return (L4D_GetNavArea_SpawnAttributes(area) & NAV_SPAWN_CHECKPOINT) != 0;
}

/** 是否同时带 PLAYER_START + CHECKPOINT，优先作为起点传送目标。 */
bool IsNavAreaCompleteStart(Address area)
{
    if (area == Address_Null)
        return false;

    int attrs = L4D_GetNavArea_SpawnAttributes(area);
    return ((attrs & NAV_SPAWN_PLAYER_START) != 0) && ((attrs & NAV_SPAWN_CHECKPOINT) != 0);
}

/**
 * 把生还者传送到已校验的起点安全区（v1.0.19）。
 *
 * 不再使用 warp_to_start_area 命令：该命令通过 GetPlayerSpawnPosition() 自行选点，
 * 模式专属位置/回退路径可能选中只有 PLAYER_START 或完全非 CHECKPOINT 的 NavArea，
 * 导致“传回去仍算离开安全区”而被反复触发。
 *
 * 这里直接取已验证 NavArea（优先 PLAYER_START+CHECKPOINT）的中心并清零速度：
 *   - 传送目标一定带 CHECKPOINT，不会再触发离开安全区事件；
 *   - 清零速度避免保留安全区外的下坠/冲刺速度。
 */
bool TeleportClientToStartSafeNav(int client)
{
    if (client < 1 || client > MaxClients || !IsClientInGame(client))
        return false;
    if (g_hStartSafeNavArea == Address_Null)
        return false;

    float pos[3];
    L4D_GetNavAreaCenter(g_hStartSafeNavArea, pos);
    pos[2] += START_AREA_NAV_Z_OFFSET;

    float zeroVel[3] = { 0.0, 0.0, 0.0 };
    TeleportEntity(client, pos, NULL_VECTOR, zeroVel);
    return true;
}

/**
 * 统一标记“起点无法作为安全区拦截”：记录原因、解除全部老玩家限制并停止后续 Nav 检查。
 * 所有无效/缺少原生/超时都走这里。
 */
void MarkStartAreaUnsafe(const char[] reason)
{
    if (g_bStartAreaUnsafe)
        return;

    g_bStartAreaUnsafe  = true;
    g_iStartAreaNavState = 2;
    PrintToServer("[All_round_team_manager] %s。本图不再拦截离开安全区，立即解除老玩家处置限制。", reason);
    DebugLog("[SafeArea] 起点判定无效：%s → 停止拦截并解除老玩家限制", reason);
    LiftOldPhaseRestrictions("起点无法作为安全区拦截，calm_time 不再生效");
}

/**
 * 用导航区属性校验起点并缓存传送目标（v1.0.19）。
 *
 * 引擎 SurvivorsInSafeArea 只看 LastKnownArea 是否带 SPAWN_CHECKPOINT；
 * SPAWN_PLAYER_START 只标识出生点，所以传送目标必须优先选
 * “PLAYER_START + CHECKPOINT”同时存在的初始安全区，避免传到只有 PLAYER_START 的区域。
 *
 * 时序：
 *   1) Nav 就绪（地图启动约 0.25 秒后）一次性扫描全图 PLAYER_START+CHECKPOINT：
 *      - 找到 → 直接作为传送目标，状态=1，停止检查；
 *   2) 否则看存活生还者当前区域：
 *      - 任意生还者在 CHECKPOINT 区 → 记录该区（优先带 PLAYER_START 的）作为目标，状态=1；
 *      - 所有生还者 LastKnownArea 都可用且都不在 CHECKPOINT 区，settle 1.5 秒后 → 无效；
 *   3) 就绪等待最多 3 秒；超时、缺少 Nav 原生、无目标 → MarkStartAreaUnsafe 解除限制；
 *   4) 状态一旦为 1/2 或 g_bStartAreaUnsafe=true，后续不再检查。
 */
void CheckStartAreaByNav()
{
    if (g_iStartAreaNavState != 0)
        return;
    if (!IsOldPhaseRestrictionActive() || g_bStartAreaUnsafe)
        return;
    if (!g_bSafeAreaStateReady)
        return;

    float now = GetEngineTime();
    if (now < g_fNextStartAreaNavCheck)
        return;
    g_fNextStartAreaNavCheck = now + START_AREA_NAV_CHECK_INTERVAL;

    bool hasSpawnAttrs = GetFeatureStatus(FeatureType_Native, "L4D_GetNavArea_SpawnAttributes") == FeatureStatus_Available;
    bool hasLastKnown  = GetFeatureStatus(FeatureType_Native, "L4D_GetLastKnownArea") == FeatureStatus_Available;
    bool hasNearest    = GetFeatureStatus(FeatureType_Native, "L4D_GetNearestNavArea") == FeatureStatus_Available;
    bool hasAllAreas   = GetFeatureStatus(FeatureType_Native, "L4D_GetAllNavAreas") == FeatureStatus_Available;
    bool hasNavCenter  = GetFeatureStatus(FeatureType_Native, "L4D_GetNavAreaCenter") == FeatureStatus_Available;

    if (!hasSpawnAttrs || !hasNavCenter || (!hasLastKnown && !hasNearest))
    {
        MarkStartAreaUnsafe("Left4DHooks 缺少定位起点安全区所需的 NavArea 原生");
        return;
    }

    // 1) 全图一次性寻找 PLAYER_START + CHECKPOINT 初始安全区，作为首选传送目标
    if (hasAllAreas && !g_bStartAreaGlobalNavChecked
        && (now - g_fStartAreaNavMapStart) >= START_AREA_NAV_CHECK_INTERVAL)
    {
        ArrayList areas = new ArrayList();
        L4D_GetAllNavAreas(areas);
        if (areas.Length > 0)
        {
            g_bStartAreaGlobalNavChecked = true;
            for (int i = 0; i < areas.Length; i++)
            {
                Address area = areas.Get(i);
                if (!IsNavAreaCompleteStart(area))
                    continue;
                g_bStartAreaGlobalNavFound = true;
                g_hStartSafeNavArea        = area;
                break;
            }
        }
        delete areas;

        if (g_bStartAreaGlobalNavChecked)
            DebugLog("[SafeArea] Nav 校验：全图 PLAYER_START+CHECKPOINT 初始安全区扫描结果=%d", g_bStartAreaGlobalNavFound);

        if (g_bStartAreaGlobalNavFound)
        {
            g_iStartAreaNavState = 1;
            DebugLog("[SafeArea] Nav 校验：起点有效，传送目标=PLAYER_START+CHECKPOINT NavArea");
            return;
        }
    }

    // 2) 检查存活生还者当前 LastKnownArea，记录可用的 CHECKPOINT 起点区
    int alive  = 0;
    int known  = 0;
    int inSafe = 0;

    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || GetClientTeam(i) != TEAM_SURVIVOR || !IsPlayerAlive(i))
            continue;

        alive++;

        Address area = Address_Null;
        if (hasLastKnown)
            area = L4D_GetLastKnownArea(i);

        if (area != Address_Null)
        {
            known++;
        }
        else if (hasNearest)
        {
            float pos[3];
            GetClientAbsOrigin(i, pos);
            area = L4D_GetNearestNavArea(pos, 300.0, false, false, false, TEAM_SURVIVOR);
        }

        if (IsNavAreaStartSafe(area))
        {
            inSafe++;
            // 优先完整 PLAYER_START+CHECKPOINT；否则先用第一个 CHECKPOINT 区
            if (g_hStartSafeNavArea == Address_Null || IsNavAreaCompleteStart(area))
                g_hStartSafeNavArea = area;
        }
    }

    if (alive == 0)
    {
        g_fStartAreaNavFirstAlive = 0.0;
        if ((now - g_fStartAreaNavMapStart) >= START_AREA_NAV_MAX_WAIT)
            MarkStartAreaUnsafe("Nav 校验超时：地图启动后未发现存活生还者");
        return;
    }

    if (g_fStartAreaNavFirstAlive <= 0.0)
        g_fStartAreaNavFirstAlive = now;

    if (inSafe > 0 && g_hStartSafeNavArea != Address_Null)
    {
        g_iStartAreaNavState = 1;
        DebugLog("[SafeArea] Nav 校验：起点有效（%d/%d 名存活生还者所在导航区带 SPAWN_CHECKPOINT），传送目标=%s",
                 inSafe, alive, IsNavAreaCompleteStart(g_hStartSafeNavArea) ? "PLAYER_START+CHECKPOINT" : "SPAWN_CHECKPOINT");
        return;
    }

    // 3) 所有存活生还者都有 LastKnownArea 且均不在 CHECKPOINT 起点：settle 后判定无效
    if (hasLastKnown && known == alive && alive > 0
        && (now - g_fStartAreaNavFirstAlive) >= START_AREA_NAV_SETTLE_TIME)
    {
        MarkStartAreaUnsafe("Nav 校验：存活生还者均不在带 SPAWN_CHECKPOINT 的起点安全区");
        return;
    }

    // 4) 就绪等待上限
    if ((now - g_fStartAreaNavFirstAlive) >= START_AREA_NAV_MAX_WAIT)
        MarkStartAreaUnsafe("Nav 校验超时：无法确定起点安全区");
}

// ==================== Bot 管理核心 ====================

/**
 * Bot 数量检查定时器回调
 * 如果处于关卡过渡则延迟检查，否则立即执行 SpawnCheck
 */
Action tmrBotsUpdate(Handle timer)
{
    g_hBotsTimer = null;

    if (!PrepRestoreBots())
        SpawnCheck();    // 正常状态下检查 Bot 数量
    else
        g_hBotsTimer = CreateTimer(1.0, tmrBotsUpdate, _, TIMER_FLAG_NO_MAPCHANGE);    // 关卡过渡中，1秒后重试

    return Plugin_Continue;
}

// PrepRestoreBots 定义在文件更后面（Bot 管理核心区段之后），
// 而下面的 SpawnCheck 需要直接调用它，故在此前置声明（SourcePawn 单遍编译）。
// 同理：All_round_survivor_number_of_players / target_number_of_players 变更时需要立即调用 SpawnCheck，
// 而 SpawnCheck 定义在更后面，故同样前置声明。
forward void SpawnCheck();

forward bool PrepRestoreBots();

/**
 * 核心逻辑：根据 GetEffectiveSurvivorTarget()（number_of_players 与 target 取较大值）调整生还者 Bot 数量
 * - 如果当前生还者总数（人+Bot）超过上限，踢出多余 Bot
 * - 如果不足上限，创建新 Bot 并复活
 * 注意：真人玩家不会被踢，Bot 只填充到上限
 *
 * 【本函数严格沿用 bots.sp 原版逻辑：踢与增成对执行，不做任何场景特判】
 *
 *   过关时游戏引擎会依据上一关的过渡信息（m_iSavedSurvivorBotsCount 等）
 *   自己生成生还者 Bot。若插件抢在它前面手动创建，引擎并不会识别这些 Bot，
 *   仍然会再创建上一关的那批 Bot，结果是角色错乱、装备凭空产生、Bot 数量翻倍。
 *
 *   对这个隐患，原版的处理方式是【在定时器层挡住整个函数】：见 tmrBotsUpdate ——
 *   PrepRestoreBots() 为真（引擎正处于过渡且存在已保存的 Bot 数）时，
 *   SpawnCheck 根本不会被调用，只是 1 秒后重试。本插件完整保留了这一层。
 *
 *   因此函数内部不需要、也不应该再加"过关窗口内禁止创建/踢出"这类特判：
 *     - 属于重复保护，原版机制已覆盖；
 *     - 更关键的是它会破坏本函数的原子性。只保留"踢"、去掉"增"之后，
 *       任何一次误判（例如正在连接的慢玩家让 iSurvivorMax 偏高而多踢一个 Bot）
 *       都无法在下一轮自愈，变成单方向的持久删除 —— 被踢 Bot 的装备会先被
 *       StripAllWeapons 销毁，等真人真正出场时已无 Bot 可接管，装备就此丢失。
 *   保持"踢增成对"是本函数不出这类问题的前提。
 */
public void SpawnCheck()
{
    // 老玩家阶段刚结束：先锁 1 秒，等引擎/过渡清理稳定后再允许补齐 Bot。
    if (g_bSpawnCheckLocked)
    {
        DebugLog("[SpawnCheck] 跳过：老玩家阶段结束后 1 秒解禁延迟中");
        return;
    }

    if (!g_bRoundStart)
    {
        DebugLog("[SpawnCheck] 跳过：回合未开始（g_bRoundStart=0）");
        return;    // 回合未开始时不操作
    }

    // ========================================================================
    // 【关键闸门】引擎正在按过渡信息恢复它自己那批 Bot → 插件一律不得增删
    //
    // 这道检查【必须放在函数内部】，不能只放在调用方：
    //   本函数有多个调用点（OnCvarChanged、新玩家分配入口与延迟落地、tmrBotsUpdate、
    //   老玩家换图恢复、SpawnCheck 解禁延迟等），
    //   这些入口都不会在调用方先做过渡检查。若只在某个定时器里挡，其它入口就会绕过闸门，
    //   于是插件抢在引擎之前创建 Bot，引擎随后又按过渡信息建一批 → 数量被顶破上限，
    //   多出来的那台又被踢出循环清掉。
    //
    // 放在这里之后，无论谁调用、从哪条路径调用，都不可能绕过。
    // ========================================================================
    if (PrepRestoreBots())
    {
        DebugLog("[SpawnCheck] 跳过：引擎正在恢复过渡 Bot（PrepRestoreBots=1），本函数暂不增删");
        return;
    }

    // 统计生还者队伍人数（true=包含Bot，false=仅真人）
    // 真人用宽口径：已死亡但仍在生还者队伍中的真人也占队伍槽位，必须计入；
    //   少算他们会让 iSurvivorMax 变小、反而多踢 Bot（GetTeamPlayers 只统计已进服玩家，
    //   尚未进服的连接中玩家不在统计内）。
    int iSurvivor      = GetTeamPlayers(TEAM_SURVIVOR, true);
    int iHumanSurvivor = GetTeamPlayers(TEAM_SURVIVOR, false);
    int iSurvivorLimit = GetEffectiveSurvivorTarget();    // 实际生效的生还者总数（max 和 target 取较大值）

    // 实际允许的最大生还者数：取"上限"与"当前人类数"中的较大值
    // 这样可以保证真人玩家不会被踢，Bot 只填充到上限
    int iSurvivorMax   = iHumanSurvivor > iSurvivorLimit ? iHumanSurvivor : iSurvivorLimit;

    DebugLog("[SpawnCheck] 生还者(含Bot)=%d 真人=%d 目标=%d 上限=%d oldPhaseRestriction=%d campaign=%d",
             iSurvivor, iHumanSurvivor, iSurvivorLimit, iSurvivorMax,
             IsOldPhaseRestrictionActive(), IsCampaignScenario());

    if (iSurvivor > iSurvivorMax)
        PrintToConsoleAll("Kicking %d bot(s)", iSurvivor - iSurvivorMax);

    if (iSurvivor < iSurvivorLimit)
        PrintToConsoleAll("Spawning %d bot(s)", iSurvivorLimit - iSurvivor);

    // 【本函数严格沿用 bots.sp 原版逻辑：踢与增成对执行，不做任何场景特判】
    //   为什么不再加"过关恢复窗口内禁止创建/踢出"这类特判：
    //     原版对过关窗口的保护是在定时器层做的 —— tmrBotsUpdate 里
    //     PrepRestoreBots() 为真时【整个 SpawnCheck 都不执行】（见该函数）。
    //     函数内部再加特判属于重复保护，而且会破坏本函数的原子性：
    //     只保留"踢"、去掉"增"之后，任何一次误判（例如慢连接玩家让
    //     iSurvivorMax 偏高而多踢一个 Bot）都无法在下一轮自愈，
    //     变成单方向的持久删除 —— 被踢 Bot 的装备会先被 StripAllWeapons
    //     销毁，等真人真正出场时已无 Bot 可接管，装备就此丢失。
    //     保持"踢增成对"是本函数不出这类问题的前提。
    for (; iSurvivorMax < iSurvivor; iSurvivorMax++)
        KickUnusedSurBot();

    for (; iSurvivor < iSurvivorLimit; iSurvivor++)
        SpawnExtraSurBot();
}

/**
 * 彻底删除玩家身上的所有武器和装备，防止掉落
 * 遍历 m_hMyWeapons 数组，RemovePlayerItem 和 Kill 实体
 */
void StripAllWeapons(int client)
{
    if (!client || !IsClientInGame(client))
        return;

    // 遍历 m_hMyWeapons 数组（L4D2 中通常有8个槽位，包含武器、医疗包、投掷物等）
    for (int i = 0; i < 48; i++)
    {
        int weapon = GetEntPropEnt(client, Prop_Send, "m_hMyWeapons", i);
        if (weapon != -1 && IsValidEntity(weapon) && IsValidEdict(weapon))
        {
            RemovePlayerItem(client, weapon);
            AcceptEntityInput(weapon, "Kill");
        }
    }

    // 同时清理标准武器槽位（双重保险）
    for (int w = 0; w < 4; w++)
    {
        int weapon = GetPlayerWeaponSlot(client, w);
        if (weapon != -1 && IsValidEntity(weapon))
        {
            RemovePlayerItem(client, weapon);
            AcceptEntityInput(weapon, "Kill");
        }
    }
}

/**
 * 请求整理一次生还者角色。
 *
 * 直接执行 sm_setleast 命令（由 l4d2_survivor_identity_setleast 提供），
 * 不再通过 forward 互相调用 —— 这样插件之间没有任何耦合。
 *
 * ★ ServerCommand 会在下一帧执行，此时增删 Bot 的流程已经走完。
 */
void RequestSetLeast()
{
    ServerCommand("sm_setleast");
}

void KickUnusedSurBot()
{
    int bot = FindUnusedSurBot();
    if (bot)
    {
        // 彻底删除 Bot 的所有装备，防止被踢后掉落装备
        StripAllWeapons(bot);
        KickClient(bot, "Kicking Useless Client.");

        // ★ 删除完成：按 All_round_setleast 决定是否整理一次角色
        if (g_iCvars[Cvar_SetLeast] == 1)
            RequestSetLeast();
    }
}

/**
 * 创建一个额外的生还者 Bot 并复活
 * 新创建的 Bot 初始状态可能是死亡的，需要调用 RespawnPlayer 复活
 * 复活后传送到第一个存活真人幸存者位置并设置短暂无敌（参考 bots 插件）
 */
void SpawnExtraSurBot()
{
    int bot = SpawnSurBot();
    if (bot != -1 && !IsPlayerAlive(bot))
    {
        RespawnPlayer(bot);
        // 传送到第一个生还者位置（防止 Bot 出生在错误位置）
        for (int i = 1; i <= MaxClients; i++)
        {
            if (IsClientInGame(i) && !IsFakeClient(i) && GetClientTeam(i) == TEAM_SURVIVOR && IsPlayerAlive(i))
            {
                float pos[3], ang[3];
                GetClientAbsOrigin(i, pos);
                GetClientAbsAngles(i, ang);
                TeleportEntity(bot, pos, ang, NULL_VECTOR);
                break;
            }
        }
        // 短暂无敌（2 秒后由 Timer_RemoveInvulnerable 移除），防止出生即死
        SetEntProp(bot, Prop_Data, "m_takedamage", 0);
        CreateTimer(2.0, Timer_RemoveInvulnerable, GetClientUserId(bot), TIMER_FLAG_NO_MAPCHANGE);
    }

    // 增加 Bot：不整理角色，交给 l4d2_survivor_identity_manager 在新出生时决定身份
}

/**
 * 移除 Bot 的无敌状态
 */
public Action Timer_RemoveInvulnerable(Handle timer, int userid)
{
    int bot = GetClientOfUserId(userid);
    if (bot && IsClientInGame(bot))
        SetEntProp(bot, Prop_Data, "m_takedamage", 2);
    return Plugin_Stop;
}

/**
 * 查找一个可以被安全踢出的生还者 Bot
 * 遍历顺序从 MaxClients 往下，优先找到没有闲置玩家旁观的 Bot
 * @return Bot 的客户端索引，找不到返回 0
 */
int FindUnusedSurBot()
{
    // 第一步：统计所有生还者（含Bot）的身份索引出现次数
    int charCount[8];
    for (int i = 0; i < 8; i++)
        charCount[i] = 0;

    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || GetClientTeam(i) != TEAM_SURVIVOR)
            continue;
        int charIdx = GetEntProp(i, Prop_Send, "m_survivorCharacter", 1);
        if (charIdx >= 0 && charIdx < 8)
            charCount[charIdx]++;
    }

    // 获取当前地图世代（1=一代，2=二代）
    ConVar survivorSetCvar = FindConVar("survivor_set");
    int    mapGeneration   = 2;    // 默认二代
    if (survivorSetCvar != null)
        mapGeneration = survivorSetCvar.IntValue;

    // 第二步：按优先级选择要踢出的 Bot（数值越大越优先）
    // 优先级 2（最高）：身份索引重复次数最多的 Bot；
    // 优先级 1：异代生还者；
    // 优先级 0：普通 Bot；同优先级时从后往前遍历（后创建的 Bot 优先）。
    int bestBot       = 0;
    int bestPriority  = -1;    // 0=普通, 1=异代, 2=重复最多
    int bestCharCount = 0;

    for (int client = MaxClients; client >= 1; client--)
    {
        if (!IsValidSurBot(client))
            continue;

        int charIdx  = GetEntProp(client, Prop_Send, "m_survivorCharacter", 1);
        int priority = 0;
        int count    = 0;

        if (charIdx >= 0 && charIdx < 8)
        {
            count           = charCount[charIdx];

            // 判断是否为异代生还者
            bool isCrossGen = false;
            if (mapGeneration == 1 && charIdx <= 3)    // 一代地图，二代角色是异代
                isCrossGen = true;
            else if (mapGeneration == 2 && charIdx >= 4)    // 二代地图，一代角色是异代
                isCrossGen = true;

            if (count > 1)    // 身份索引有重复
                priority = 2;
            else if (isCrossGen)    // 异代生还者
                priority = 1;
        }

        // 比较优先级
        if (priority > bestPriority)
        {
            bestPriority  = priority;
            bestCharCount = count;
            bestBot       = client;
        }
        else if (priority == bestPriority && priority == 2 && count > bestCharCount)
        {
            // 同是重复最多的，选重复次数更多的
            bestCharCount = count;
            bestBot       = client;
        }
        // 同优先级时，从后往前遍历，先遇到的（后创建的）优先
    }

    return bestBot;
}

/**
 * 判断指定客户端是否为"可用的生还者Bot"
 * 条件：在游戏中、不在踢出队列、是假客户端、属于生还者队伍、没有真人闲置旁观
 */
bool IsValidSurBot(int client)
{
    return IsClientInGame(client)
        && !IsClientInKickQueue(client)
        && IsFakeClient(client)
        && GetClientTeam(client) == TEAM_SURVIVOR
        && !GetIdlePlayerOfBot(client);
}

/**
 * 通过 SDKCall 创建一个生还者 Bot
 * 调用游戏内部的 NextBotCreatePlayerBot<SurvivorBot> 函数
 * @return 新 Bot 的客户端索引，失败返回 -1
 */
int SpawnSurBot()
{
    if (g_bSpawnCheckLocked)
        return -1;

    // 最后一道总闸：只要当前玩家生还者数量已经达到目标，任何路径都不得再创建 Bot。
    // 这包括 sm_join、SpawnCheck、过渡补建等所有调用来源。
    int target = GetEffectiveSurvivorTarget();
    int current = GetSurvivorPlayerCount();
    int teamCount = GetTeamPlayers(TEAM_SURVIVOR, true);
    if (target > 0 && (current >= target || teamCount >= target))
    {
        DebugLog("[SpawnCheck] SpawnSurBot 被拦截：target=%d current=%d team=%d",
                 target, current, teamCount);
        return -1;
    }

    g_bInSpawnTime = true;
    int bot        = SDKCall(g_hSDK_NextBotCreatePlayerBot_SurvivorBot, "");
    if (bot != -1)
        ChangeClientTeam(bot, TEAM_SURVIVOR);    // 强制分配到生还者队伍
    g_bInSpawnTime = false;
    return bot;
}

/**
 * 复活指定玩家/Bot
 * 由于游戏原生的 RoundRespawn 有状态限制，需要先临时 Patch 内存绕过检测
 */
void RespawnPlayer(int client)
{
    StatsConditionPatch(true);    // 应用内存补丁：将条件跳转改为无条件跳转
    g_bInSpawnTime = true;
    SDKCall(g_hSDK_CTerrorPlayer_RoundRespawn, client);
    g_bInSpawnTime = false;
    StatsConditionPatch(false);    // 恢复原始字节，避免影响正常游戏逻辑
}

/**
 * 检测当前是否处于结局（如救援车离开）过渡阶段
 * 通过读取 CDirector 中的 RestartScenarioTimer 判断
 * @return true=处于结局过渡中
 */
bool OnEndScenario()
{
    return view_as<float>(LoadFromAddress(g_pDirector + view_as<Address>(RestartScenarioTimer + 8), NumberType_Int32)) > 0.0;
}

/**
 * 引擎是否正处于关卡过渡（包含 m_isTransitioning / m_isTransitionPause）。
 *
 * 与 PrepRestoreBots() 的区别：PrepRestoreBots() 还要求本关保存了过渡 Bot 数量；
 * 这里只判断引擎过渡状态。任何"开局补 Bot"逻辑都必须先通过本检查，
 * 即使本关没有保存的过渡 Bot，也绝不能在过渡阶段调用 SpawnCheck。
 */
bool IsDirectorInTransition()
{
    return (g_hSDK_CDirector_IsInTransition != null)
        && SDKCall(g_hSDK_CDirector_IsInTransition, g_pDirector);
}

/**
 * 检测是否处于关卡过渡（Loading）阶段
 * 如果导演系统正在过渡，且保存了 Bot 数量，则不应擅自创建/踢出 Bot
 * @return true=处于过渡中，应暂停 Bot 管理
 */
public bool PrepRestoreBots()
{
    return SDKCall(g_hSDK_CDirector_IsInTransition, g_pDirector)
        && LoadFromAddress(g_pSavedSurvivorBotsCount, NumberType_Int32);
}

// ==================== Gamedata 与内存补丁初始化 ====================

/**
 * 加载 gamedata/All_round_team_manager.txt 并初始化所有 SDKCall 和内存补丁地址
 * 如果任何关键签名/地址找不到，插件会主动报错并停止加载（SetFailState）
 */
void InitData()
{
    char buffer[PLATFORM_MAX_PATH];
    BuildPath(Path_SM, buffer, sizeof buffer, "gamedata/%s.txt", GAMEDATA);
    if (!FileExists(buffer))
        SetFailState("\n==========\nMissing required file: \"%s\".\n==========", buffer);

    GameData hGameData = new GameData(GAMEDATA);
    if (!hGameData)
        SetFailState("Failed to load \"%s.txt\" gamedata.", GAMEDATA);

    g_bWindowsServer = (hGameData.GetOffset("OS") == 0);

    // 获取 CDirector 全局实例地址
    g_pDirector = hGameData.GetAddress("CDirector");
    if (!g_pDirector)
        SetFailState("Failed to find address: \"CDirector\" (%s)", PLUGIN_VERSION);

    // 获取关卡过渡时保存的 Bot 数量地址。
    // 2243 与 2155 的 Linux RestoreTransitionedSurvivorBots 指令布局不同：
    //   2243：+57 处为 mov edi, [abs32] 的地址操作数（read=57）
    //   2155：+63 处为 mov eax, [abs32] 的地址操作数（read=63）
    // 两版共用一份 gamedata，按函数内部稳定指令字节选择对应 Address，避免 2155 取到错误地址。
    // 注意：RestoreTransitionedSurvivorBots 会被其它插件（如 l4d2_transition_wrest_fix）
    // 用 Detour 改写函数入口，因此不能再用入口 prologue 判断版本。
    if (!g_bWindowsServer)
    {
        Address pRestoreTransitioned = hGameData.GetMemSig("RestoreTransitionedSurvivorBots");
        if (!pRestoreTransitioned)
            SetFailState("Failed to find signature: \"RestoreTransitionedSurvivorBots\" (%s)", PLUGIN_VERSION);

        // 函数内部稳定字节（位于 Detour 改写范围之外）：
        //   2155：+16 = 75 0E 83 C4 3C，+21 = 5B 5E 5F 5D C3
        //   2243：+16 = 55 89 E5 57 56，+21 = 53 31 DB 83 EC
        int b16 = LoadFromAddress(pRestoreTransitioned + view_as<Address>(16), NumberType_Int8) & 0xFF;
        int b17 = LoadFromAddress(pRestoreTransitioned + view_as<Address>(17), NumberType_Int8) & 0xFF;
        int b18 = LoadFromAddress(pRestoreTransitioned + view_as<Address>(18), NumberType_Int8) & 0xFF;
        int b19 = LoadFromAddress(pRestoreTransitioned + view_as<Address>(19), NumberType_Int8) & 0xFF;
        int b20 = LoadFromAddress(pRestoreTransitioned + view_as<Address>(20), NumberType_Int8) & 0xFF;
        int b21 = LoadFromAddress(pRestoreTransitioned + view_as<Address>(21), NumberType_Int8) & 0xFF;
        int b22 = LoadFromAddress(pRestoreTransitioned + view_as<Address>(22), NumberType_Int8) & 0xFF;
        int b23 = LoadFromAddress(pRestoreTransitioned + view_as<Address>(23), NumberType_Int8) & 0xFF;
        int b24 = LoadFromAddress(pRestoreTransitioned + view_as<Address>(24), NumberType_Int8) & 0xFF;
        int b25 = LoadFromAddress(pRestoreTransitioned + view_as<Address>(25), NumberType_Int8) & 0xFF;

        bool bIs2155 = false;
        bool bIs2243 = false;
        if (b16 == 0x75 && b17 == 0x0E && b18 == 0x83 && b19 == 0xC4 && b20 == 0x3C)
            bIs2155 = true;
        else if (b16 == 0x55 && b17 == 0x89 && b18 == 0xE5 && b19 == 0x57 && b20 == 0x56)
            bIs2243 = true;

        if (!bIs2155 && !bIs2243)
        {
            if (b21 == 0x5B && b22 == 0x5E && b23 == 0x5F && b24 == 0x5D && b25 == 0xC3)
                bIs2155 = true;
            else if (b21 == 0x53 && b22 == 0x31 && b23 == 0xDB && b24 == 0x83 && b25 == 0xEC)
                bIs2243 = true;
        }

        if (!bIs2155 && !bIs2243)
        {
            // 兜底：仅在函数入口没有被 Detour 时可用。
            int b0 = LoadFromAddress(pRestoreTransitioned, NumberType_Int8) & 0xFF;
            int b1 = LoadFromAddress(pRestoreTransitioned + view_as<Address>(1), NumberType_Int8) & 0xFF;
            int b2 = LoadFromAddress(pRestoreTransitioned + view_as<Address>(2), NumberType_Int8) & 0xFF;
            if (b0 == 0x55 && ((b1 == 0x8B && b2 == 0xEC) || (b1 == 0x89 && b2 == 0xE5)))
                bIs2155 = true;
        }

        if (!bIs2155 && !bIs2243)
            PrintToServer("[All_round_team_manager] 警告：无法识别 RestoreTransitionedSurvivorBots 的指令布局，按 2243 处理");

        if (bIs2155)
            g_pSavedSurvivorBotsCount = hGameData.GetAddress("SavedSurvivorBotsCount_2155");
        else
            g_pSavedSurvivorBotsCount = hGameData.GetAddress("SavedSurvivorBotsCount");
    }
    else
    {
        g_pSavedSurvivorBotsCount = hGameData.GetAddress("SavedSurvivorBotsCount");
    }
    if (!g_pSavedSurvivorBotsCount)
        SetFailState("Failed to find address: \"SavedSurvivorBotsCount\"");

    // 获取 RestartScenarioTimer 偏移，用于检测结局状态
    RestartScenarioTimer = hGameData.GetOffset("RestartScenarioTimer");
    if (RestartScenarioTimer == -1)
        SetFailState("Failed to find offset: \"RestartScenarioTimer\" (%s)", PLUGIN_VERSION);

    // 初始化武器相关内存偏移（基于 m_knockdownTimer 计算）
    int m_knockdownTimer = FindSendPropInfo("CTerrorPlayer", "m_knockdownTimer");
    m_hWeaponHandle      = m_knockdownTimer + 100;
    m_iRestoreAmmo       = m_knockdownTimer + 104;
    m_restoreWeaponID    = m_knockdownTimer + 108;
    m_hHiddenWeapon      = m_knockdownTimer + 116;

    // ---------- SDKCall: 创建生还者 Bot ----------
    StartPrepSDKCall(SDKCall_Static);
    Address addr = hGameData.GetMemSig("NextBotCreatePlayerBot<SurvivorBot>");
    if (!addr)
        SetFailState("Failed to find address: \"NextBotCreatePlayerBot<SurvivorBot>\" in \"CDirector::AddSurvivorBot\" (%s)", PLUGIN_VERSION);

    // Windows 下需要计算相对跳转地址，Linux 下直接使用
    if (!hGameData.GetOffset("OS"))
    {
        Address offset = view_as<Address>(LoadFromAddress(addr + view_as<Address>(1), NumberType_Int32));
        if (!offset)
            SetFailState("Failed to find address: \"NextBotCreatePlayerBot<SurvivorBot>\" (%s)", PLUGIN_VERSION);

        addr += offset + view_as<Address>(5);    // 5 = call 指令长度
    }
    if (!PrepSDKCall_SetAddress(addr))
        SetFailState("Failed to find address: \"NextBotCreatePlayerBot<SurvivorBot>\" (%s)", PLUGIN_VERSION);
    PrepSDKCall_AddParameter(SDKType_String, SDKPass_Pointer);          // 参数：Bot 名称（传空字符串）
    PrepSDKCall_SetReturnInfo(SDKType_CBasePlayer, SDKPass_Pointer);    // 返回值：CBasePlayer 指针
    if (!(g_hSDK_NextBotCreatePlayerBot_SurvivorBot = EndPrepSDKCall()))
        SetFailState("Failed to create SDKCall: \"NextBotCreatePlayerBot<SurvivorBot>\" (%s)", PLUGIN_VERSION);

    // ---------- SDKCall: 复活玩家 ----------
    StartPrepSDKCall(SDKCall_Player);
    if (!PrepSDKCall_SetFromConf(hGameData, SDKConf_Signature, "CTerrorPlayer::RoundRespawn"))
        SetFailState("Failed to find signature: \"CTerrorPlayer::RoundRespawn\" (%s)", PLUGIN_VERSION);
    if (!(g_hSDK_CTerrorPlayer_RoundRespawn = EndPrepSDKCall()))
        SetFailState("Failed to create SDKCall: \"CTerrorPlayer::RoundRespawn\" (%s)", PLUGIN_VERSION);

    // ---------- SDKCall: 检测导演系统过渡状态 ----------
    StartPrepSDKCall(SDKCall_Raw);
    if (!PrepSDKCall_SetFromConf(hGameData, SDKConf_Signature, "CDirector::IsInTransition"))
        SetFailState("Failed to find signature: \"CDirector::IsInTransition\" (%s)", PLUGIN_VERSION);
    PrepSDKCall_SetReturnInfo(SDKType_Bool, SDKPass_Plain);
    if (!(g_hSDK_CDirector_IsInTransition = EndPrepSDKCall()))
        SetFailState("Failed to create SDKCall: \"CDirector::IsInTransition\" (%s)", PLUGIN_VERSION);

    // ---------- SDKCall: 设置人类旁观者附属到 Bot ----------
    StartPrepSDKCall(SDKCall_Player);
    if (!PrepSDKCall_SetFromConf(hGameData, SDKConf_Signature, "SurvivorBot::SetHumanSpectator"))
        SetFailState("Failed to find signature: \"SurvivorBot::SetHumanSpectator\" (%s)", PLUGIN_VERSION);
    PrepSDKCall_AddParameter(SDKType_CBasePlayer, SDKPass_Pointer);
    if (!(g_hSDK_SurvivorBot_SetHumanSpectator = EndPrepSDKCall()))
        SetFailState("Failed to create SDKCall: \"SurvivorBot::SetHumanSpectator\" (%s)", PLUGIN_VERSION);

    // ---------- SDKCall: 解除人类旁观者附属（引擎自带的复位函数）----------
    //   【为什么必须用引擎函数而不是手写 SetEntProp】
    //   m_humanSpectatorUserID 只是旁观者关联的三个字段之一；引擎另外还用
    //   两个字段维护"闲置者代理实体"。只清 userID 会让代理失去归属、
    //   无人回收，表现为原位留下看不见但能阻挡生还者、右键推击有命中音效的幽灵实体。
    //   ResetHumanSpectator 会把三个字段一起复位并标记 edict 变更，由引擎统一回收。
    StartPrepSDKCall(SDKCall_Player);
    if (!PrepSDKCall_SetFromConf(hGameData, SDKConf_Signature, "SurvivorBot::ResetHumanSpectator"))
        SetFailState("Failed to find signature: \"SurvivorBot::ResetHumanSpectator\" (%s)", PLUGIN_VERSION);
    if (!(g_hSDK_SurvivorBot_ResetHumanSpectator = EndPrepSDKCall()))
        SetFailState("Failed to create SDKCall: \"SurvivorBot::ResetHumanSpectator\" (%s)", PLUGIN_VERSION);

    // ---------- SDKCall: 设置观察者模式（引擎正规接口）----------
    //   【为什么必须用引擎函数而不是写网络属性】
    //   CBasePlayer::SetObserverMode 会校验模式、按队伍修正，
    //   并向客户端发送切换观察者 HUD 所需的消息。
    //   直接写 m_iObserverMode 只会改数值，客户端不会进入观察者 HUD，
    //   也就不会显示原版那条"按住 X 以扮演"的提示。
    StartPrepSDKCall(SDKCall_Player);
    if (!PrepSDKCall_SetFromConf(hGameData, SDKConf_Signature, "CBasePlayer::SetObserverMode"))
    {
        LogError("CBasePlayer::SetObserverMode 不可用（当前平台缺少签名），回退为属性写法");
        g_hSDK_CBasePlayer_SetObserverMode = null;
    }
    else
    {
        PrepSDKCall_AddParameter(SDKType_PlainOldData, SDKPass_Plain);    // 模式（int）
        g_hSDK_CBasePlayer_SetObserverMode = EndPrepSDKCall();
        if (g_hSDK_CBasePlayer_SetObserverMode == null)
            LogError("创建 SDKCall CBasePlayer::SetObserverMode 失败，回退为属性写法");
    }

    // ---------- SDKCall: CBasePlayer::StartObserverMode(int) ----------
    StartPrepSDKCall(SDKCall_Player);
    if (PrepSDKCall_SetFromConf(hGameData, SDKConf_Signature, "CBasePlayer::StartObserverMode"))
    {
        PrepSDKCall_AddParameter(SDKType_PlainOldData, SDKPass_Plain);
        PrepSDKCall_SetReturnInfo(SDKType_PlainOldData, SDKPass_Plain);
        g_hSDK_CBasePlayer_StartObserverMode = EndPrepSDKCall();
        if (g_hSDK_CBasePlayer_StartObserverMode == null)
            LogError("创建 SDKCall CBasePlayer::StartObserverMode 失败");
    }
    else
    {
        LogError("CBasePlayer::StartObserverMode 不可用（当前平台缺少签名）");
        g_hSDK_CBasePlayer_StartObserverMode = null;
    }

    // ---------- SDKCall: CBasePlayer::StopObserverMode(void) ----------
    //   初始旁观无生还者兜底时，先退出观察者模式，用来清除引擎内部的
    //   m_bForcedObserverMode。否则引擎会在过渡占位/生还者出现后由
    //   CheckObserverSettings 自动 SetObserverTarget，把 ROAMING 镜头
    //   JumptoPosition 到目标后方（观测目标在原点时会得到 -64 0 0）。
    StartPrepSDKCall(SDKCall_Player);
    if (PrepSDKCall_SetFromConf(hGameData, SDKConf_Signature, "CBasePlayer::StopObserverMode"))
    {
        g_hSDK_CBasePlayer_StopObserverMode = EndPrepSDKCall();
        if (g_hSDK_CBasePlayer_StopObserverMode == null)
            LogError("创建 SDKCall CBasePlayer::StopObserverMode 失败");
    }
    else
    {
        LogError("CBasePlayer::StopObserverMode 不可用（当前平台缺少签名）");
        g_hSDK_CBasePlayer_StopObserverMode = null;
    }

    // ---------- SDKCall: 接管 Bot ----------
    StartPrepSDKCall(SDKCall_Player);
    if (!PrepSDKCall_SetFromConf(hGameData, SDKConf_Signature, "CTerrorPlayer::TakeOverBot"))
        SetFailState("Failed to find signature: \"CTerrorPlayer::TakeOverBot\" (%s)", PLUGIN_VERSION);
    PrepSDKCall_AddParameter(SDKType_Bool, SDKPass_Plain);
    if (!(g_hSDK_CTerrorPlayer_TakeOverBot = EndPrepSDKCall()))
        SetFailState("Failed to create SDKCall: \"CTerrorPlayer::TakeOverBot\" (%s)", PLUGIN_VERSION);

    // 初始化内存补丁（用于绕过复活限制）
    InitPatchs(hGameData);

    // 设置 DHook 动态钩子（闲置/装备分配/换图路径/自动分阵营）
    SetupDetours(hGameData);

    delete hGameData;
}

/**
 * 定位 CTerrorPlayer::RoundRespawn 函数中需要 Patch 的内存地址
 * 原版代码在此处有一个条件判断会阻止非正常情况下复活，我们需要将其改为无条件跳转
 */
void InitPatchs(GameData hGameData = null)
{
    int iOffset = hGameData.GetOffset("RoundRespawn_Offset");
    if (iOffset == -1)
        SetFailState("Failed to find offset: \"RoundRespawn_Offset\" (%s)", PLUGIN_VERSION);

    int iByteMatch = hGameData.GetOffset("RoundRespawn_Byte");
    if (iByteMatch == -1)
        SetFailState("Failed to find byte: \"RoundRespawn_Byte\" (%s)", PLUGIN_VERSION);

    g_pStatsCondition = hGameData.GetMemSig("CTerrorPlayer::RoundRespawn");
    if (!g_pStatsCondition)
        SetFailState("Failed to find address: \"CTerrorPlayer::RoundRespawn\" (%s)", PLUGIN_VERSION);

    // 计算目标地址：函数起始 + 偏移
    g_pStatsCondition += view_as<Address>(iOffset);

    // 校验当前字节是否与预期一致（防止游戏更新后 Patch 错误位置）
    int iByteOrigin = LoadFromAddress(g_pStatsCondition, NumberType_Int8);
    if (iByteOrigin != iByteMatch)
        SetFailState("Failed to load \"CTerrorPlayer::RoundRespawn\", byte mis-match @ %d (0x%02X != 0x%02X) (%s)", iOffset, iByteOrigin, iByteMatch, PLUGIN_VERSION);

}

/**
 * 对游戏内存进行临时 Patch，控制是否绕过复活限制
 * @param patch true=应用补丁（0xEB 无条件跳转），false=恢复原始字节（0x75 条件跳转）
 */
void StatsConditionPatch(bool patch)
{
    static bool patched;
    if (!patched && patch)
    {
        patched = true;
        StoreToAddress(g_pStatsCondition, 0xEB, NumberType_Int8);    // 0xEB = jmp（无条件跳转）
    }
    else if (patched && !patch)
    {
        patched = false;
        StoreToAddress(g_pStatsCondition, 0x75, NumberType_Int8);    // 0x75 = jnz（条件跳转，原始值）
    }
}

// ==================== 辅助函数 ====================

/**
 * 清空单个客户端（slot）的全部插件记录
 * 玩家进入服务器、断开连接时必须调用；否则上一位占用该 slot 的玩家的
 * 残留标记会污染新玩家：例如 g_bBlockedOnce 残留会让新玩家不再被拦截到旁观者，
 * 标记位残留会让新玩家被误当成"已尝试过分配"而直接被放弃。
 * @param client 客户端索引（1 ~ MaxClients）
 */
void ResetClientState(int client)
{
    if (client < 1 || client > MaxClients)
        return;

    // ---- 关图 unify 缓存 ----
    g_bCachedValid[client]         = false;
    g_iCachedFaction[client]       = 0;
    g_sCachedIdentifier[client][0] = '\0';

    // ---- 阵营拦截 / 自动分配 ----
    g_bAutoTeamChange[client]      = false;
    g_bBlockedOnce[client]         = false;
    g_bDeferAssign[client]         = false;
    g_bInitialSpectatorFlow[client] = false;
    g_bInitialSpectatorPending[client] = false;
    g_bClientFullyConnected[client] = false;
    g_bNeedGoAway[client]          = false;
    g_iGoAwayRetry[client]         = 0;
    g_iPendingBot[client]          = 0;
    g_fLastBotSpawnTime[client]    = 0.0;

    // ---- 玩家标记（老玩家处理完成 / 已尝试分配 / 成功分配）----
    ClearTags(client);
    ClearJoinMarks(client);

    // ---- 老玩家处置模块 ----
    g_bIsOldPlayer[client]      = false;
    g_bOldPlayerPending[client] = false;
    g_iOldPendingTicks[client]  = 0;
    g_iOldMode[client]          = OLD_MODE_NONE;
    g_iOldRecordedTeam[client]  = 0;

    // ---- 全局握手标志（防止上一次调用异常中断后残留） ----
    g_bForcingGoAway[client]    = false;
    g_bGoAwayInProgress         = false;

    // ---- 提示与处置定时器 ----
    delete g_hHintTimer[client];
    g_hHintTimer[client]            = null;
    g_iHintCounter[client]          = 0;
    g_bOldSearching[client]         = false;

    // ---- 新玩家分配状态 ----
    g_bNewNoSurvivor[client]        = false;

    // ---- AFK 检测 / AFK 踢出系统 ----
    g_fNextCmdTime[client]          = 0.0;
    g_fLastActiveTime[client]       = 0.0;
    g_bWasDead[client]              = false;
    g_bAfkAtDeath[client]           = false;
    g_iKickLookOnPlayer[client]     = 0;
    g_bAfkNoticeSent[client]        = false;
    g_fAfkHintSuppressUntil[client] = 0.0;
    g_bAfkNoticeSpectator[client]   = false;
}

/**
 * 每张地图结束时清理客户端状态：离线 slot 整体清空；在线 slot 只清
 * 与上一张地图绑定的处置状态，保留刚建立的老玩家身份与拦截标记。
 *
 * 必须区分两类 slot：
 *  - 换图时玩家会先重连（OnClientPutInServer / OnClientAuthorized 重新判定老玩家），
 *    之后 OnMapEnd 才执行。这类 slot 只能清掉与上一张地图绑定的处置状态，
 *    若在此处整体 ResetClientState 会连带清掉刚建立的老玩家身份与拦截标记。
 *  - 没有玩家的 slot 直接整体清空，避免残留记录影响下一位使用者。
 */
void ResetClientStatesOnMapEnd()
{
    for (int i = 1; i <= MaxClients; i++)
    {
        // OnMapEnd 清空全部玩家标记
        ClearTags(i);

        // 换图时玩家会先重连（OnClientPutInServer 已重新判定老玩家并置位 g_bBlockedOnce），
        // 之后 OnMapEnd 才执行；所以在线 slot 不能整体重置，否则会把刚建立的
        // 老玩家标记与拦截标记一起清掉。
        if (!IsClientConnected(i))
        {
            ResetClientState(i);
            continue;
        }

        // 在线 slot：仅清掉与"上一张地图"绑定的处置状态，保留 g_bIsOldPlayer / g_bBlockedOnce
        g_bOldSearching[i]     = false;
        g_bOldPlayerPending[i] = false;
        g_iOldPendingTicks[i]  = 0;
        g_iOldMode[i]          = OLD_MODE_NONE;
        g_iOldRecordedTeam[i]  = 0;
    }
}

/**
 * 更新服务器总玩家数并同步到引擎 ConVar
 * 根据 All_round_survivor_number_of_players + All_round_Infection_number_of_players
 *      + All_round_spectator_number_of_players 计算
 *
 * All_round_spectator_number_of_players 只在这里叠加到总数上（为旁观者预留槽位），
 * 不参与任何阵营上限的判断。
 */
void UpdateServerNowPlayers()
{
    int newNow = g_iCvars[Cvar_MaxSurvivor] + g_iCvars[Cvar_MaxInfected] + g_iCvars[Cvar_MaxSpectator];

    if (newNow == g_iServerNowPlayers)
        return;

    g_iServerNowPlayers = newNow;

    // 避免初始值为0时把服务器锁死
    if (newNow <= 0)
        return;

    if (sv_maxplayers != null)
        sv_maxplayers.SetInt(newNow);

    if (sv_visiblemaxplayers != null)
        sv_visiblemaxplayers.SetInt(newNow);
}

/**
 * 统计指定队伍的玩家数量
 * @param team         队伍编号（2=生还者，3=感染者）
 * @param includeBots  是否计入 Bot（false=只统计真人）
 * @return             该队伍的玩家数
 */
int GetTeamPlayers(int team, bool includeBots)
{
    int num;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i))
            continue;

        // 人机生成函数中不引入闲置者概念，只按实际队伍统计
        // 闲置者属于旁观者队伍，不计入生还者
        if (GetClientTeam(i) != team)
            continue;

        if (!includeBots && IsFakeClient(i))
            continue;

        num++;
    }
    return num;
}

/**
 * 统计“玩家生还者”数量：真人玩家 + 带 m_humanSpectatorUserID 的生还者 Bot（闲置/过渡占位）。
 * 普通 AI Bot 不计入；带绑定的 Bot 已代表其闲置玩家，不再重复统计旁观者客户端。
 * @return 玩家生还者数量
 */
int GetSurvivorPlayerCount()
{
    int count = 0;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i))
            continue;

        // 生还者 Bot 只要带有 m_humanSpectatorUserID，就视为一名“玩家生还者”。
        // 这对应过渡阶段的占位 Bot / 闲置 Bot；不再重复统计其闲置玩家客户端。
        if (IsFakeClient(i))
        {
            if (GetClientTeam(i) == TEAM_SURVIVOR &&
                GetEntProp(i, Prop_Send, "m_humanSpectatorUserID") != 0)
            {
                count++;
            }
            continue;
        }

        // 真人只统计真正位于生还者队伍中的玩家。
        // 闲置玩家的客户端在旁观者队伍，但它的 Bot 已在上面的分支计数。
        if (GetClientTeam(i) == TEAM_SURVIVOR)
            count++;
    }
    return count;
}

/**
 * 统计当前真实玩家感染者数量（不含 Bot）
 * @return 真人感染者数量
 */
int GetInfectedPlayerCount()
{
    int count = 0;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && !IsFakeClient(i) && GetClientTeam(i) == TEAM_INFECTED)
            count++;
    }
    return count;
}

/**
 * 判断某个客户端当前是否是一个"可供接管的空闲生还者 Bot"
 * 条件：在游戏中、是 Bot、生还者队伍、存活、没有被真人闲置旁观
 * 用于"上一拍锁定的 Bot 是否仍然可用"的二次校验
 */
bool IsFreeSurvivorBot(int bot)
{
    if (bot < 1 || bot > MaxClients)
        return false;

    return IsClientInGame(bot) && IsFakeClient(bot)
        && GetClientTeam(bot) == TEAM_SURVIVOR && IsPlayerAlive(bot)
        && GetIdlePlayerOfBot(bot) == 0;
}

/**
 * 确保场上存在"可以被接管的空闲生还者 Bot"
 *
 * 复用插件原有的 Bot 创建链路（SpawnExtraSurBot → SpawnSurBot → NextBotCreatePlayerBot
 * 并复活），在搜寻接管之前主动补一个 Bot，这样搜寻几乎总能立刻成功，
 * 不必干等游戏自己生成。
 *
 * 【只在“引擎正在恢复过渡 Bot”或“过关老玩家处置阶段”禁止创建】
 *   判据是 PrepRestoreBots()（CDirector::IsInTransition && SavedSurvivorBotsCount>0）
 *   以及 IsCampaignScenario() && g_iOldPhaseState != OLD_PHASE_OFF，而不是按
 *   "过关/换图"场景一刀切。恢复窗口内若抢先手动创建，会凭空多出 Bot，
 *   进而引发角色错乱、装备凭空产生等问题；窗口结束（包括过关老玩家处置结束）后
 *   即允许补建。另外仍需满足回合已开始、未达生还者目标上限，避免顶破人数。
 *
 * 特意不走 SpawnCheck()：它会按实际生效目标补齐全部 Bot，而这里只需要一台；
 * 回合未开始、过渡恢复期、人数已满等门槛由本函数自行判断。
 *
 * @return BOT_ENSURE_EXISTING / BOT_ENSURE_SPAWNED / BOT_ENSURE_NONE（见枚举定义）
 */
int EnsureFreeSurvivorBot(int client)
{
    // 已经有空闲 Bot，直接可用（无需延迟，调用方会立即接管）
    if (FindFreeSurvivorBot() != 0)
        return BOT_ENSURE_EXISTING;

    // 过关场景的老玩家处置阶段：引擎正在按上一关过渡信息恢复/等待老玩家接管，
    // 此时插件绝不主动补建 Bot（避免与引擎恢复的 Bot 顶破人数/角色错乱）。
    // 注意：只限于老玩家处置阶段；处置结束后 sm_join/新玩家分配仍允许补建
    // （清空 Bot 后压力测试输入 sm_join 需要能创建 Bot）。
    if (IsCampaignScenario() && g_iOldPhaseState != OLD_PHASE_OFF)
    {
        DebugLog("[EnsureBot] client=%d 过关老玩家处置阶段：不主动创建 Bot（等待引擎恢复/处置结束）", client);
        return BOT_ENSURE_NONE;
    }

    // 引擎正在按过渡信息恢复它自己那批 Bot：只查询、绝不创建。
    // 【判据说明】必须以 PrepRestoreBots()（引擎是否正在恢复过渡 Bot）为准：
    //   用“场景 + 老玩家处置状态”近似判断，会在“过关场景 + 老玩家处置已结束 +
    //   引擎仍在恢复中”这个窗口漏判，导致插件抢先创建、引擎随后又建一批 → 数量顶破上限。
    if (ShouldDeferForBotRestore(client, "补建 Bot"))
    {
        DebugLog("[EnsureBot] client=%d 引擎正在恢复过渡 Bot，不主动创建", client);
        return BOT_ENSURE_NONE;
    }

    // 回合未开始时不创建，避免在实体未就绪时生成 Bot
    if (!g_bRoundStart)
        return BOT_ENSURE_NONE;

    // 生还者阵营（真人 + Bot）已经达到实际生效目标时绝不补建：否则会超出
    // GetEffectiveSurvivorTarget()，多出一个 Bot
    if (GetTeamPlayers(TEAM_SURVIVOR, true) >= GetEffectiveSurvivorTarget())
        return BOT_ENSURE_NONE;

    // 节流：同一玩家 1 秒内只补一次，避免连续多帧 / 多次调用重复补建 Bot
    if (client >= 1 && client <= MaxClients)
    {
        if (g_fLastBotSpawnTime[client] != 0.0 && (GetEngineTime() - g_fLastBotSpawnTime[client]) < 1.0)
            return BOT_ENSURE_NONE;
        g_fLastBotSpawnTime[client] = GetEngineTime();
    }

    DebugLog("[EnsureBot] client=%d 场上无空闲 Bot（非过渡恢复窗口），主动补建一个生还者 Bot", client);
    SpawnExtraSurBot();
    return (FindFreeSurvivorBot() != 0) ? BOT_ENSURE_SPAWNED : BOT_ENSURE_NONE;
}

/**
 * 查找空闲且存活的生还者 Bot
 * 条件：在游戏中、是 Bot、生还者队伍、存活、没有被真人闲置旁观
 * @return Bot 的客户端索引，找不到返回 0
 */
int FindFreeSurvivorBot()
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsFreeSurvivorBot(i))
            return i;
    }
    return 0;
}

// 检查生还者阵营中的 Bot 是否均为死亡状态（有 Bot 但全部死亡）
bool AreAllSurvivorBotsDead()
{
    bool hasBot = false;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && IsFakeClient(i) && GetClientTeam(i) == TEAM_SURVIVOR)
        {
            hasBot = true;
            if (IsPlayerAlive(i))
                return false;    // 有存活的 Bot
        }
    }
    return hasBot;    // 有 Bot 且全部死亡
}

// 查找死亡的、未被闲置玩家附属的生还者 Bot
int FindDeadSurvivorBot()
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && IsFakeClient(i) && GetClientTeam(i) == TEAM_SURVIVOR && !IsPlayerAlive(i))
        {
            if (GetIdlePlayerOfBot(i) == 0)
                return i;
        }
    }
    return 0;
}

// 直接让玩家接管死亡的 Bot（不提前复活，由游戏正常机制处理复活）
// 接管后玩家继承该 Bot 的角色身份，死亡状态由游戏正常复活机制处理
void TakeOverDeadBot(int client, int bot)
{
    if (!bot || !IsClientInGame(bot))
        return;

    // 直接附加并接管死亡的 Bot（角色身份保持不变）
    L4D_SetHumanSpec(bot, client);
    L4D_TakeOverBot(client);
}

/**
 * 获取正在闲置旁观指定 Bot 的真人玩家
 * @param client Bot 的客户端索引
 * @return 闲置玩家的客户端索引，没有则返回 0
 */
int GetIdlePlayerOfBot(int client)
{
    if (!HasEntProp(client, Prop_Send, "m_humanSpectatorUserID"))
        return 0;

    return GetClientOfUserId(GetEntProp(client, Prop_Send, "m_humanSpectatorUserID"));
}

/**
 * 检查命令冷却
 * 防止玩家恶意循环发送指令
 * @param client 玩家客户端索引
 * @return true=允许执行，false=冷却中
 */
bool CheckCooldown(int client)
{
    float now = GetEngineTime();
    if (g_fNextCmdTime[client] > now)
    {
        TPrintHint(client, "CommandCooldown", g_fNextCmdTime[client] - now);
        return false;
    }
    g_fNextCmdTime[client] = now + g_fCvars[Cvar_Cooldown];
    return true;
}

/**
 * 向旁观者玩家显示提示信息
 * 根据是否开放感染者加入显示不同内容
 * @param client 玩家客户端索引
 */
void PrintSpectatorHint(int client)
{
    if (g_iCvars[Cvar_MaxInfected] == 0)
    {
        TPrintHint(client, "SpectatorJoin2");
    }
    else
    {
        TPrintHint(client, "SpectatorJoin23");
    }
}
// ==================== 武器分配（bots 整合功能） ====================

// 武器配置 CVar 变更回调
void CvarChanged_Weapon(ConVar convar, const char[] oldValue, const char[] newValue)
{
    GeCvars_Weapon();
}

// 解析各武器槽位的 CVar 值，构建允许的武器索引列表
void GeCvars_Weapon()
{
    int num;
    for (int i = 0; i < MAX_SLOT; i++)
    {
        g_eWeapon[i].Count = 0;
        if (!g_eWeapon[i].Flags.BoolValue || IsNullSlot(i))
            num++;
    }
    g_iCvars[Cvar_GiveType] = num < MAX_SLOT ? g_hCvars[Cvar_GiveType].IntValue : 0;
    g_iCvars[Cvar_GiveTime] = g_hCvars[Cvar_GiveTime].IntValue;
}

// 检查指定槽位是否没有配置任何武器（返回 true 表示空槽位）
bool IsNullSlot(int slot)
{
    int flags = g_eWeapon[slot].Flags.IntValue;
    for (int i = 0; i < sizeof g_sWeaponName[]; i++)
    {
        if (!g_sWeaponName[slot][i][0])
            break;
        if ((1 << i) & flags)
            g_eWeapon[slot].Allowed[g_eWeapon[slot].Count++] = i;
    }
    return !g_eWeapon[slot].Count;
}

// 从字符串表读取当前地图可用的近战武器脚本列表
void GetMeleeStringTable()
{
    g_aMeleeScripts.Clear();
    int table = FindStringTable("meleeweapons");
    if (table != INVALID_STRING_TABLE)
    {
        int  num = GetStringTableNumStrings(table);
        char str[64];
        for (int i = 0; i < num; i++)
        {
            ReadStringTable(table, i, str, sizeof str);
            g_aMeleeScripts.PushString(str);
        }
    }
}

// 给玩家近战武器：优先给指定名称，若该地图不可用则随机给一把可用的
void GiveMelee(int client, const char[] meleeName)
{
    char buffer[64];
    if (g_aMeleeScripts.FindString(meleeName) != -1)
        strcopy(buffer, sizeof buffer, meleeName);
    else
    {
        int num = g_aMeleeScripts.Length;
        if (num)
            g_aMeleeScripts.GetString(Math_GetRandomInt(0, num - 1), buffer, sizeof buffer);
    }
    GivePlayerItem(client, buffer);
}

// ==================== SDKCall 封装函数 ====================

// 将旁观者附属到指定 Bot（调用 SurvivorBot::SetHumanSpectator），设置观察目标和观察者模式
void SetHumanSpec(int bot, int client)
{
    SDKCall(g_hSDK_SurvivorBot_SetHumanSpectator, bot, client);
    SetEntPropEnt(client, Prop_Send, "m_hObserverTarget", bot);
    if (GetEntProp(client, Prop_Send, "m_iObserverMode") == OBSERVER_MODE_ROAMING)
        SetPlayerObserverMode(client, OBSERVER_MODE_CHASE);
}

// 让玩家接管其附属的 Bot（调用 CTerrorPlayer::TakeOverBot）
void TakeOverBot(int client)
{
    SDKCall(g_hSDK_CTerrorPlayer_TakeOverBot, client, true);
}

// ==================== DHook 动态钩子 ====================

DynamicDetour g_ddOnChangeChapterVote;    // 内置换图投票结果
DynamicDetour g_ddOnChangeMissionVote;    // 内置换图投票（mission 变体）
DynamicDetour g_ddRestart;  // CDirector::Restart，团灭/重新开始战役
DynamicDetour g_ddTakeOverIdlePlayers;  // 换图前自动接管闲置者的精确循环

// 设置插件所需的全部 DHook / DynamicDetour
void          SetupDetours(GameData hGameData = null)
{
    bool optionalFailed = false;

    DynamicDetour dDetour = DynamicDetour.FromConf(hGameData, "DD::CTerrorPlayer::GoAwayFromKeyboard");
    if (!dDetour)
        SetFailState("Failed to create DynamicDetour: \"DD::CTerrorPlayer::GoAwayFromKeyboard\" (%s)", PLUGIN_VERSION);
    if (!dDetour.Enable(Hook_Pre, DD_CTerrorPlayer_GoAwayFromKeyboard_Pre))
        SetFailState("Failed to detour pre: \"DD::CTerrorPlayer::GoAwayFromKeyboard\" (%s)", PLUGIN_VERSION);
    if (!dDetour.Enable(Hook_Post, DD_CTerrorPlayer_GoAwayFromKeyboard_Post))
        SetFailState("Failed to detour post: \"DD::CTerrorPlayer::GoAwayFromKeyboard\" (%s)", PLUGIN_VERSION);

    dDetour = DynamicDetour.FromConf(hGameData, "DD::CTerrorPlayer::PlayerRunCommand");
    if (!dDetour)
        SetFailState("Failed to create DynamicDetour: \"DD::CTerrorPlayer::PlayerRunCommand\" (%s)", PLUGIN_VERSION);
    if (!dDetour.Enable(Hook_Pre, DD_CTerrorPlayer_PlayerRunCommand_Pre))
        SetFailState("Failed to detour pre: \"DD::CTerrorPlayer::PlayerRunCommand\" (%s)", PLUGIN_VERSION);

    dDetour = DynamicDetour.FromConf(hGameData, "DD::CTerrorPlayer::GiveDefaultItems");
    if (!dDetour)
        SetFailState("Failed to create DynamicDetour: \"DD::CTerrorPlayer::GiveDefaultItems\" (%s)", PLUGIN_VERSION);
    if (!dDetour.Enable(Hook_Pre, DD_CTerrorPlayer_GiveDefaultItems_Pre))
        SetFailState("Failed to detour pre: \"DD::CTerrorPlayer::GiveDefaultItems\" (%s)", PLUGIN_VERSION);

    // 拦截游戏自动阵营分配
    dDetour = DynamicDetour.FromConf(hGameData, "DD::CTerrorPlayer::AutoSelectTeam");
    if (!dDetour)
        SetFailState("Failed to create DynamicDetour: \"DD::CTerrorPlayer::AutoSelectTeam\" (%s)", PLUGIN_VERSION);
    if (!dDetour.Enable(Hook_Pre, DD_CTerrorPlayer_AutoSelectTeam_Pre))
        SetFailState("Failed to detour pre: \"DD::CTerrorPlayer::AutoSelectTeam\" (%s)", PLUGIN_VERSION);

    // 拦截引擎 NewPlayer 自动选队/占 Bot：
    //   仅拦 ChangeTeam(0) 不足以阻止自动分配；引擎 CDirector::UpdateNewPlayers
    //   会对仍为 TEAM_UNASSIGNED(0) 的玩家调用 JoinNewPlayer → NewPlayerPossessBot，
    //   绕过插件按 All_round_automatic_faction 的策略直接进生还者。
    dDetour = DynamicDetour.FromConf(hGameData, "DD::CDirector::JoinNewPlayer");
    if (dDetour == null)
    {
        optionalFailed = true;
        LogError("无法创建 DynamicDetour \"DD::CDirector::JoinNewPlayer\"；引擎仍可能在 TEAM_UNASSIGNED 窗口自行分配玩家（已通过 FinishOldPhase 补设旁观者兜底）");
        PrintToServer("[NewPlayer] 引擎 JoinNewPlayer 拦截：不可用（缺少签名）");
    }
    else if (!dDetour.Enable(Hook_Pre, DD_CDirector_JoinNewPlayer_Pre))
    {
        optionalFailed = true;
        LogError("无法挂钩 \"DD::CDirector::JoinNewPlayer\" Pre；引擎仍可能在 TEAM_UNASSIGNED 窗口自行分配玩家");
        PrintToServer("[NewPlayer] 引擎 JoinNewPlayer 拦截：挂钩失败");
    }
    else
    {
        PrintToServer("[NewPlayer] 引擎 JoinNewPlayer 拦截：已启用");
    }

    // 开场解冻：CBasePlayer::UnlockPlayer Post
    // 引擎开场冻结结束时会对所有玩家（含旁观者）调用 UnlockPlayer，内部
    // SetMoveType(MOVETYPE_WALK) 会覆盖我们设置的 MOVETYPE_OBSERVER；
    // 这里等解锁完成后再做一次性初始旁观视角，根治 move=2。
    dDetour = DynamicDetour.FromConf(hGameData, "DD::CBasePlayer::UnlockPlayer");
    if (dDetour == null)
    {
        optionalFailed = true;
        g_bInitialUnlockHookReady = false;
        LogError("无法创建 DynamicDetour \"DD::CBasePlayer::UnlockPlayer\"；开场解冻后可能无法恢复旁观自由飞行（move=2）");
        PrintToServer("[InitialSpectator] CBasePlayer::UnlockPlayer 钩子：不可用（缺少签名）");
    }
    else if (!dDetour.Enable(Hook_Post, DD_CBasePlayer_UnlockPlayer_Post))
    {
        optionalFailed = true;
        g_bInitialUnlockHookReady = false;
        LogError("无法挂钩 \"DD::CBasePlayer::UnlockPlayer\" Post；开场解冻后可能无法恢复旁观自由飞行（move=2）");
        PrintToServer("[InitialSpectator] CBasePlayer::UnlockPlayer 钩子：挂钩失败");
    }
    else
    {
        g_bInitialUnlockHookReady = true;
        PrintToServer("[InitialSpectator] CBasePlayer::UnlockPlayer 钩子：已启用");
    }

    // 过关过渡恢复前：老玩家阶段已结束且该玩家已失去老玩家身份（超时/放弃等待）时，
    // 必须在引擎 TakeOverBot 之前解除其占位 Bot 绑定，否则 TakeOverBot 会踢掉占位 Bot，
    // 而随后插件又把真人拦回旁观者，导致占位 Bot 丢失。
    dDetour = DynamicDetour.FromConf(hGameData, "DD::CTerrorPlayer::OnEndChangeLevel");
    if (dDetour == null)
    {
        optionalFailed = true;
        LogError("无法创建 DynamicDetour \"DD::CTerrorPlayer::OnEndChangeLevel\"；超时老玩家的占位 Bot 可能在恢复时被引擎 TakeOverBot 踢掉");
        PrintToServer("[OldPhase] CTerrorPlayer::OnEndChangeLevel 占位预解绑钩子：不可用（缺少签名）");
    }
    else if (!dDetour.Enable(Hook_Pre, DD_CTerrorPlayer_OnEndChangeLevel_Pre))
    {
        optionalFailed = true;
        LogError("无法挂钩 \"DD::CTerrorPlayer::OnEndChangeLevel\" Pre；超时老玩家的占位 Bot 可能在恢复时被引擎 TakeOverBot 踢掉");
        PrintToServer("[OldPhase] CTerrorPlayer::OnEndChangeLevel 占位预解绑钩子：挂钩失败");
    }
    else
    {
        PrintToServer("[OldPhase] CTerrorPlayer::OnEndChangeLevel 占位预解绑钩子：已启用");
    }

    dDetour = DynamicDetour.FromConf(hGameData, "DD::CCSPlayer::ChangeTeam");
    if (!dDetour)
        SetFailState("Failed to create DynamicDetour: \"DD::CCSPlayer::ChangeTeam\" (%s)", PLUGIN_VERSION);
    if (!dDetour.Enable(Hook_Pre, DD_CCSPlayer_ChangeTeam_Pre))
        SetFailState("Failed to detour pre: \"DD::CCSPlayer::ChangeTeam\" (%s)", PLUGIN_VERSION);

    // 内置换图投票：OnChangeChapterVote 在引擎接管闲置者/排队 changelevel 之前
    g_ddOnChangeChapterVote = DynamicDetour.FromConf(hGameData, "DD::CDirector::OnChangeChapterVote");
    if (!g_ddOnChangeChapterVote)
        SetFailState("无法创建 DynamicDetour \"DD::CDirector::OnChangeChapterVote\" (%s)", PLUGIN_VERSION);
    if (!g_ddOnChangeChapterVote.Enable(Hook_Pre, DD_CDirector_OnChangeChapterVote_Pre))
        SetFailState("无法挂钩 \"DD::CDirector::OnChangeChapterVote\" Pre (%s)", PLUGIN_VERSION);

    g_ddOnChangeMissionVote = DynamicDetour.FromConf(hGameData, "DD::CDirector::OnChangeMissionVote");
    if (!g_ddOnChangeMissionVote)
        SetFailState("无法创建 DynamicDetour \"DD::CDirector::OnChangeMissionVote\" (%s)", PLUGIN_VERSION);
    if (!g_ddOnChangeMissionVote.Enable(Hook_Pre, DD_CDirector_OnChangeMissionVote_Pre))
        SetFailState("无法挂钩 \"DD::CDirector::OnChangeMissionVote\" Pre (%s)", PLUGIN_VERSION);

    // 重新开始当前战役时会走 CDirector::Restart；Restart 内部会调用
    // sub_1026D980 自动接管闲置者。Pre 先快照并解绑，和成功换图前的处理一致。
    // 用 gamedata 的 OS 偏移判断平台，避免个别 Left4DHooks 版本
    // L4D_GetServerOS 返回值不一致，导致 Linux 误走 Windows 专用签名。
    int serverOS = hGameData.GetOffset("OS");
    bool isWindowsServer = (serverOS == 0);
    if (isWindowsServer)
    {
        g_ddRestart = DynamicDetour.FromConf(hGameData, "DD::CDirector::Restart");
        if (g_ddRestart != null)
        {
            if (g_ddRestart.Enable(Hook_Pre, DD_CDirector_Restart_Pre))
                DebugLog("[SetupDetours] CDirector::Restart 挂钩成功");
            else
            {
                optionalFailed = true;
                LogError("无法挂钩 \"DD::CDirector::Restart\" Pre");
            }
        }
        else
        {
            optionalFailed = true;
            LogError("无法创建 DynamicDetour \"DD::CDirector::Restart\"");
        }
    }

    // changelevel 路径的自动接管循环；与 Restart 路径并存。
    if (isWindowsServer)
    {
        g_ddTakeOverIdlePlayers = DynamicDetour.FromConf(hGameData, "DD::CDirector::TakeOverIdlePlayersForChangelevel");
        if (g_ddTakeOverIdlePlayers != null)
        {
            if (g_ddTakeOverIdlePlayers.Enable(Hook_Pre, DD_CDirector_TakeOverIdlePlayers_Pre))
                DebugLog("[SetupDetours] TakeOverIdlePlayersForChangelevel 挂钩成功");
            else
            {
                optionalFailed = true;
                LogError("无法挂钩 \"DD::CDirector::TakeOverIdlePlayersForChangelevel\" Pre");
            }
        }
        else
        {
            optionalFailed = true;
            LogError("无法创建 DynamicDetour \"DD::CDirector::TakeOverIdlePlayersForChangelevel\"（仅 Windows 签名）");
        }
    }

    if (optionalFailed)
        DebugLog("[SetupDetours] DHook 初始化结束：存在可选钩子失败项，详情见上方 LogError");
    else
        DebugLog("[SetupDetours] 所有 DHook 钩子已创建完成");
}

// GoAwayFromKeyboard Pre 钩子：放行插件主动调用、在老玩家恢复阶段阻止玩家自行闲置，
// 并标记 GoAway 进行中，让 GiveDefaultItems Pre 放行引擎默认装备分配。
MRESReturn DD_CTerrorPlayer_GoAwayFromKeyboard_Pre(int pThis, DHookReturn hReturn)
{
    // 插件自己需要把老玩家恢复成闲置者（Timer_ForceGoAwayFromKeyboard）时放行。
    // 否则恢复阶段的拦截会连插件自己的调用一起挡掉，闲置者老玩家永远无法恢复闲置。
    // 用 pThis 精确匹配，避免标志被误判到其他玩家身上。
    if (pThis >= 1 && pThis <= MaxClients && g_bForcingGoAway[pThis])
    {
        g_bForcingGoAway[pThis] = false;
        g_bGoAwayInProgress      = true;
        return MRES_Ignored;
    }

    // 换图恢复阶段：静默禁止玩家自行 go_away_from_keyboard，防止其在分配阵营期间变成闲置者
    if (IsOldPhaseRestrictionActive())
        return MRES_Supercede;

    g_bGoAwayInProgress = true;
    return MRES_Ignored;
}

// ============================================================================
// PlayerRunCommand Pre 钩子：读取本帧鼠标真实位移，作为"玩家是否在操作"的判据
//
//   为什么不用 OnPlayerRunCmd 的视角角差：
//     angles 是"最终视角"（= 鼠标输入 + 相机覆盖之后的结果），无法区分
//       · 玩家真的转了鼠标
//       · 引擎把相机接管了（死亡镜头跟随队友、观战跟随 Bot、过场动画）
//     后者会让死亡玩家每隔一两秒就被判成"在操作"，AFK 计时器永远清零。
//
//   本钩子拿到 CUserCmd，直接读 mousedx/mousedy：
//     这两个值是客户端上报的原始鼠标位移，只有真的动鼠标才非零，
//     相机被接管时保持 0 —— 主动/被动由此彻底分开。
//
//   开销：每个 usercmd 一次（约 tickrate × 在线人数），只有两次 16 位读取。
// ============================================================================
MRESReturn DD_CTerrorPlayer_PlayerRunCommand_Pre(int pThis, DHookParam hParams)
{
    if (pThis < 1 || pThis > MaxClients)
        return MRES_Ignored;
    if (!IsClientInGame(pThis) || IsFakeClient(pThis))
        return MRES_Ignored;

    int ucmd = hParams.Get(1);    // CUserCmd*（按 int 传入，x86 指针即 32 位值）
    if (ucmd <= 0x10000)          // 空指针 / 明显无效的地址，直接跳过
        return MRES_Ignored;

    int dx = LoadFromAddress(view_as<Address>(ucmd + USERCMD_OFF_MOUSEDX), NumberType_Int16);
    int dy = LoadFromAddress(view_as<Address>(ucmd + USERCMD_OFF_MOUSEDY), NumberType_Int16);

    if (dx == 0 && dy == 0)
        return MRES_Ignored;    // 本帧没动鼠标

    MarkPlayerActive(pThis);

    // 死亡期间的鼠标移动 = 玩家真的在场在看 → 撤销"复活后应闲置"标记
    if (!IsPlayerAlive(pThis))
        g_bAfkAtDeath[pThis] = false;

    return MRES_Ignored;
}

// GoAwayFromKeyboard Post 钩子：结束 GoAway 期间的默认装备分配放行状态
MRESReturn DD_CTerrorPlayer_GoAwayFromKeyboard_Post(int pThis, DHookReturn hReturn)
{
    g_bGoAwayInProgress = false;
    return MRES_Ignored;
}

/**
 * 拦截 CCSPlayer::ChangeTeam
 *
 * 设计意图：
 *  玩家加入服务器时，游戏会自动分配一次阵营。插件拦截这一次分配，
 *  把玩家留在旁观者，由插件自己决定阵营（新玩家走新玩家处置模块，
 *  老玩家走老玩家处置模块）。统一在旁观者处理，避免生还者 Bot 状态被更新。
 *
 * 三种情形：
 *  1. 老玩家（含过关/换图）：引擎把他置为"未分配"的这一次统一改成旁观者，
 *     紧接着由 HandleOldPlayerRole 开始处置，最终阵营完全由插件决定
 *  2. 新玩家：把"未分配"改成旁观者；是否继续分配由 All_round_automatic_faction
 *     与老玩家处置阶段是否结束共同决定
 *  3. 其余后续阵营变更（玩家自己按左键接管等）：不干预
 */
MRESReturn DD_CCSPlayer_ChangeTeam_Pre(int pThis, DHookParam hParams)
{
    int client = pThis;
    int team   = hParams.Get(1);

    if (client < 1 || client > MaxClients || !IsClientInGame(client) || IsFakeClient(client))
        return MRES_Ignored;

    // OnClientDisconnect 已执行（g_bBlockedOnce 等状态已清空）后，引擎仍可能补发
    // ChangeTeam(0) 做断开收尾；这不是新玩家进服，绝不能改写阵营/排程提示或分配。
    if (g_bClientDisconnecting[client])
    {
        DebugLog("[ChangeTeam] client=%d 正在断开，放行引擎收尾换队 ->%d（不按新玩家处理）",
                 client, team);
        return MRES_Ignored;
    }

    // 【功能开关】自动阵营处理被关闭时（All_round_auto_faction_enable=0）：
    // 完全不干预阵营变更，连日志都不打，彻底交由游戏本身处理。
    // 这一步同时挡掉了：进服时把阵营设成 1（阻止游戏自动分配）、
    // 老玩家的旁观者占位、新玩家的分配排程 —— 即整套自动阵营处理。
    if (!IsAutoFactionAllowed())
        return MRES_Ignored;

    DebugLog("[ChangeTeam] client=%d ->%d auto=%d old=%d blocked=%d campaign=%d tags=%d",
             client, team, g_bAutoTeamChange[client], g_bIsOldPlayer[client],
             g_bBlockedOnce[client], IsCampaignScenario(), g_iTags[client]);

    // 插件自己触发的阵营变更，放行（防止递归）
    if (g_bAutoTeamChange[client])
        return MRES_Ignored;

    // 已经拦截过一次自动分配，放行（每张地图只拦一次）
    if (g_bBlockedOnce[client])
        return MRES_Ignored;

    // ========================================================================
    // 老玩家：引擎设置初始"未分配"状态（ChangeTeam(0)）时，统一在这里开始处置。
    //
    // 为什么必须等这一步：
    //   引擎把玩家置为队伍 0 之后，要 1~2 秒才真正分配队伍。
    //   若在 OnClientPutInServer 里立刻改阵营，改动会被随后的引擎分配覆盖掉。
    //
    // 为什么必须把这次 ChangeTeam 也拦成旁观者：
    //   统一在旁观者处理，避免生还者 Bot 状态被更新。
    //   拦掉后玩家直接落到旁观者，引擎不会再自行把他塞进生还者，
    //   最终阵营完全由老玩家处置模块决定。
    // ========================================================================
    if (g_bIsOldPlayer[client])
    {
        g_bBlockedOnce[client] = true;

        if (team != TEAM_SPECTATOR)
        {
            hParams.Set(1, TEAM_SPECTATOR);
            DebugLog("[ChangeTeam] 老玩家 client=%d 目标阵营 %d -> 旁观者（随即开始处置）", client, team);

            // ChangeTeam 尚未生效，先排下一帧处置；若届时阵营仍为 0，
            // 由 Timer_OldPlayerDeferred 每 0.2 秒重试一次（最多 5 次）
            CreateTimer(0.0, Timer_OldPlayerDeferred, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
            return MRES_ChangedHandled;
        }

        // 引擎本来就是把他置为旁观者：ChangeTeam 结束后再处置
        CreateTimer(0.0, Timer_OldPlayerDeferred, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
        return MRES_Ignored;
    }

    // ========================================================================
    // 新玩家：引擎设置初始"未分配"状态时即接管
    //
    // 引擎在玩家连接过程中会先调用 ChangeTeam(0) 把他置为"未分配"，
    // 随后才真正分配阵营。这里在【前者】就介入：
    //   1. 把目标队伍改成旁观者(1) —— 由插件决定，不让引擎自行分配
    //      这一步与 All_round_automatic_faction 无关，永远执行：
    //      目的是让引擎认为该玩家已不在"未分配"状态，从根源上不再触发
    //      它自己的阵营分配（否则会出现 旁观者→生还者→旁观者 的来回折腾，
    //      并刷新生还者 Bot）。
    //   2. 是否需要接着替他分配阵营，则严格由 All_round_automatic_faction 决定，
    //      并且必须等老玩家处置阶段结束后才允许分配。
    // ========================================================================
    if (team == 0)
    {
        g_bBlockedOnce[client] = true;
        hParams.Set(1, TEAM_SPECTATOR);

        if (IsOldPhaseRestrictionActive())
        {
            // 老玩家处置限制生效期间新玩家处置模块停用，等解除前后再统一放行
            DebugLog("[ChangeTeam] 新玩家 client=%d 引擎初始化(->0)，处置阶段内暂缓分配", client);
        }
        else if (g_iCvars[Cvar_AutoFaction] > 0)
        {
            CreateTimer(1.0, Timer_AutoAssignFaction, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
            DebugLog("[ChangeTeam] 新玩家 client=%d 引擎初始化(->0)，插件改为旁观者并排程自动分配", client);
        }
        else
        {
            // 分配策略为 0：新玩家处置模块不分配，玩家保持旁观者（给出如何手动加入阵营的提示）
            CreateTimer(3.0, Timer_DelayedSpectatorHint, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
            DebugLog("[ChangeTeam] 新玩家 client=%d 引擎初始化(->0)，插件改为旁观者（分配策略=0，不分配）", client);
        }

        return MRES_ChangedHandled;
    }

    g_bBlockedOnce[client] = true;
    hParams.Set(1, TEAM_SPECTATOR);

    // 拦截后再由插件自动分配阵营（老玩家处置阶段内不分配）
    if (!IsOldPhaseRestrictionActive() && g_iCvars[Cvar_AutoFaction] > 0)
        CreateTimer(1.0, Timer_AutoAssignFaction, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);

    DebugLog("[ChangeTeam] 新玩家 client=%d 目标阵营 %d 被拦到旁观者（兜底路径）", client, team);
    return MRES_ChangedHandled;
}

/**
 * 老玩家处置的延迟入口
 * 先延迟到下一帧执行，尽量等 ChangeTeam 生效、玩家阵营状态稳定；
 * 若此时 ChangeTeam 尚未落地（阵营仍为 0），每 0.2 秒重试一次，最多 5 次；
 * 始终等不到也没关系 —— Timer_OldPhaseCheck 里有更宽的兜底。
 */
static int g_iDeferredRetry[MAXPLAYERS + 1];    // 等待引擎 ChangeTeam(0) 落地的重试次数（最多 5 次）

public Action Timer_OldPlayerDeferred(Handle timer, int userid)
{
    int client = GetClientOfUserId(userid);
    if (!client || !IsClientInGame(client) || IsFakeClient(client))
        return Plugin_Stop;

    // 【总开关】自动阵营处理关闭时不处置
    if (!IsAutoFactionAllowed())
        return Plugin_Stop;

    if (!g_bIsOldPlayer[client])
    {
        DebugLog("[OldPhase] client=%d 延迟处置入口退出：已不是老玩家（可能已断开重连）", client);
        return Plugin_Stop;
    }

    if (GetClientTeam(client) == 0 && g_iDeferredRetry[client] < 5)
    {
        g_iDeferredRetry[client]++;
        DebugLog("[OldPhase] client=%d 阵营仍为 0（未分配），第 %d 次等待引擎分配",
                 client, g_iDeferredRetry[client]);
        CreateTimer(0.2, Timer_OldPlayerDeferred, userid, TIMER_FLAG_NO_MAPCHANGE);
        return Plugin_Stop;
    }

    g_iDeferredRetry[client] = 0;

    HandleOldPlayerRole(client, GetClientTeam(client));
    return Plugin_Stop;
}

// 拦截游戏自动选择队伍
MRESReturn DD_CTerrorPlayer_AutoSelectTeam_Pre(int pThis, DHookReturn hReturn)
{
    int client = pThis;

    if (client < 1 || client > MaxClients || !IsClientInGame(client) || IsFakeClient(client))
        return MRES_Ignored;

    // 【总开关】自动阵营处理关闭时，自动选队也不拦，完全交由游戏处理
    if (!IsAutoFactionAllowed())
        return MRES_Ignored;

    DebugLog("[AutoSelectTeam] client=%d auto=%d oldPhaseRestriction=%d old=%d",
             client, g_bAutoTeamChange[client], IsOldPhaseRestrictionActive(), g_bIsOldPlayer[client]);

    if (g_bAutoTeamChange[client])
        return MRES_Ignored;

    // 老玩家处置阶段内，一切自动选队都禁止（阵营完全由插件决定）
    if (g_bIsOldPlayer[client] || IsOldPhaseRestrictionActive())
    {
        DHookSetReturn(hReturn, 0);
        return MRES_Supercede;
    }

    DHookSetReturn(hReturn, 0);
    return MRES_Supercede;
}

/**
 * 拦截引擎 CDirector::JoinNewPlayer（新玩家自动选队/自动占 Bot）
 *
 * 引擎在 player_connect_full 后把玩家加入 m_newPlayers；UpdateNewPlayers() 只要发现
 * 玩家仍为 TEAM_UNASSIGNED(0)，就会调用 JoinNewPlayer → NewPlayerPossessBot，
 * 绕过插件的 ChangeTeam 拦截与 All_round_automatic_faction 策略。
 *
 * 换图/过关恢复超时后，最快连接的玩家可能短暂停在 TEAM_UNASSIGNED(0)；
 * 仅靠第一次 ChangeTeam(0) 拦截不够：一旦这次信号被老玩家/引擎流程消耗，
 * 引擎仍会自行把他塞进生还者（表现为“两名旁观者里有一名进了生还者”）。
 *
 * 自动阵营处理开启时，玩家阵营与 Bot 占用统一由插件负责，这里直接 Supercede。
 * 自动阵营处理关闭时放行，完全交由游戏本身处理。
 */
MRESReturn DD_CDirector_JoinNewPlayer_Pre(Address pThis, DHookParam hParams)
{
    if (!IsAutoFactionAllowed())
        return MRES_Ignored;

    DebugLog("[NewPlayer] 拦截引擎 CDirector::JoinNewPlayer：自动阵营处理开启，跳过引擎自动分配（由插件按策略处理）");
    return MRES_Supercede;
}

// GiveDefaultItems Pre 钩子：拦截游戏默认装备分配，改用插件自定义的装备分配逻辑
MRESReturn DD_CTerrorPlayer_GiveDefaultItems_Pre(int pThis)
{
    if (!g_iCvars[Cvar_GiveType])
        return MRES_Ignored;
    // GoAwayFromKeyboard 期间放行引擎自己的装备分配，避免闲置转换出来的 Bot 丢失默认装备
    if (g_bGoAwayInProgress || g_iCvars[Cvar_GiveTime] && !g_bInSpawnTime)
        return MRES_Ignored;
    if (pThis < 1 || pThis > MaxClients || !IsClientInGame(pThis))
        return MRES_Ignored;
    if (GetClientTeam(pThis) != TEAM_SURVIVOR || !IsPlayerAlive(pThis) || ShouldIgnore(pThis))
        return MRES_Ignored;
    GiveDefaultItems(pThis);
    ClearRestoreWeapons(pThis);
    return MRES_Supercede;
}

/**
 * jointeam 2 路径：目标 Bot 已经确定时，按【Bot 的角色】发送可靠的接管 VGUIMenu。
 * 与 TrySendTakeoverPrompt() 的区别：这里角色取 Bot 的模型/角色，且使用 USERMSG_RELIABLE；
 * 自动分配/老玩家闲置路径使用 TrySendTakeoverPrompt()（角色取客户端 m_survivorCharacter）。
 */
void WriteTakeoverPanel(int client, int bot)
{
    char buf[2];
    IntToString(GetCharacter(bot), buf, sizeof buf);
    BfWrite bf = view_as<BfWrite>(StartMessageOne("VGUIMenu", client, USERMSG_RELIABLE));
    bf.WriteString("takeover_survivor_bar");
    bf.WriteByte(true);
    bf.WriteByte(1);
    bf.WriteString("character");
    bf.WriteString(buf);
    EndMessage();
}

// 根据玩家模型路径判断生还者角色索引（0=Nick,1=Rochelle,2=Coach,3=Ellis,4=Bill,5=Zoey,6=Francis,7=Louis）
int GetCharacter(int client)
{
    char model[31];
    GetClientModel(client, model, sizeof model);
    switch (model[29])
    {
        case 'b': return 0;    // nick
        case 'd': return 1;    // rochelle
        case 'c': return 2;    // coach
        case 'h': return 3;    // ellis
        case 'v': return 4;    // bill
        case 'n': return 5;    // zoey
        case 'e': return 6;    // francis
        case 'a': return 7;    // louis
        default: return GetEntProp(client, Prop_Send, "m_survivorCharacter");
    }
}

// 判断是否应该忽略该玩家的装备分配（Bot 被闲置玩家附属、或闲置玩家已附属到 Bot）
bool ShouldIgnore(int client)
{
    if (IsFakeClient(client))
        return !!GetIdlePlayerOfBot(client);
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || !IsFakeClient(i) || GetClientTeam(i) != TEAM_SPECTATOR)
            continue;
        if (GetEntProp(GetPlayerResourceEntity(), Prop_Send, "m_iTeam", _, i) == TEAM_SURVIVOR && GetIdlePlayerOfBot(i) == client)
            return true;
    }
    return false;
}

// 清除玩家的武器恢复数据（防止过关后自动恢复旧武器）
void ClearRestoreWeapons(int client)
{
    SetEntData(client, m_hWeaponHandle, 0, _, true);
    SetEntData(client, m_iRestoreAmmo, -1, _, true);
    SetEntData(client, m_restoreWeaponID, 0, _, true);
}

// ==================== 装备分配函数 ====================

// 给玩家分配默认装备：先删除所有武器，再按槽位配置给投掷物/医疗品/药品/副武器/主武器
void GiveDefaultItems(int client)
{
    RemoveAllWeapons(client);
    for (int i = 4; i >= 2; i--)
    {
        if (!g_eWeapon[i].Count)
            continue;
        GivePlayerItem(client, g_sWeaponName[i][g_eWeapon[i].Allowed[Math_GetRandomInt(0, g_eWeapon[i].Count - 1)]]);
    }
    GiveSecondary(client);
    switch (g_iCvars[Cvar_GiveType])
    {
        case 1: GivePresetPrimary(client);
        case 2: GiveAveragePrimary(client);
    }
}

// 给玩家副武器：索引 0-2（手枪/马格南/电锯）直接 GivePlayerItem；索引 >2 的近战调用 GiveMelee
void GiveSecondary(int client)
{
    if (g_eWeapon[1].Count)
    {
        int val = g_eWeapon[1].Allowed[Math_GetRandomInt(0, g_eWeapon[1].Count - 1)];
        if (val > 2)
            GiveMelee(client, g_sWeaponName[1][val]);
        else
            GivePlayerItem(client, g_sWeaponName[1][val]);
    }
}

// 按槽位配置给玩家主武器（从允许列表中随机选一把）
void GivePresetPrimary(int client)
{
    if (g_eWeapon[0].Count)
        GivePlayerItem(client, g_sWeaponName[0][g_eWeapon[0].Allowed[Math_GetRandomInt(0, g_eWeapon[0].Count - 1)]]);
}

// 判断武器是否为 Tier1（前 5 种主武器：微冲 / MP5 / 消音微冲 / 木喷 / 铁喷）
bool IsWeaponTier1(int weapon)
{
    char cls[32];
    GetEntityClassname(weapon, cls, sizeof cls);
    for (int i = 0; i < 5; i++)
    {
        if (strcmp(cls, g_sWeaponName[0][i], false) == 0)
            return true;
    }
    return false;
}

// 按当前存活生还者的平均武器质量给主武器
void GiveAveragePrimary(int client)
{
    int i = 1, tier, total, weapon;
    if (g_bRoundStart)
    {
        for (; i <= MaxClients; i++)
        {
            if (i == client || !IsClientInGame(i) || GetClientTeam(i) != TEAM_SURVIVOR || !IsPlayerAlive(i))
                continue;
            total += 1;
            weapon = GetPlayerWeaponSlot(i, 0);
            if (weapon <= MaxClients || !IsValidEntity(weapon))
                continue;
            tier += IsWeaponTier1(weapon) ? 1 : 2;
        }
    }
    switch (total > 0 ? RoundToNearest(float(tier) / float(total)) : 0)
    {
        case 1: GivePlayerItem(client, g_sWeaponName[0][Math_GetRandomInt(0, 4)]);
        case 2: GivePlayerItem(client, g_sWeaponName[0][Math_GetRandomInt(5, 14)]);
    }
}

// 删除玩家所有武器（5个槽位 + 隐藏武器），并销毁武器实体
void RemoveAllWeapons(int client)
{
    int weapon;
    for (int i = 0; i < MAX_SLOT; i++)
    {
        if ((weapon = GetPlayerWeaponSlot(client, i)) <= MaxClients)
            continue;
        RemovePlayerItem(client, weapon);
        RemoveEntity(weapon);
    }
    weapon = GetEntDataEnt2(client, m_hHiddenWeapon);
    SetEntDataEnt2(client, m_hHiddenWeapon, -1, true);
    if (weapon > MaxClients && IsValidEntity(weapon) && GetEntPropEnt(weapon, Prop_Data, "m_hOwnerEntity") == client)
    {
        RemovePlayerItem(client, weapon);
        RemoveEntity(weapon);
    }
}

// 自定义随机整数函数（替代 GetRandomInt，避免某些环境下的偏差）
#define SIZE_OF_INT 2147483647
int Math_GetRandomInt(int min, int max)
{
    int random = GetURandomInt();
    if (random == 0)
        random++;
    return RoundToCeil(float(random) / (float(SIZE_OF_INT) / float(max - min + 1))) + min - 1;
}

// ==================== 事件回调 ====================

// 终局车辆离开事件：为超过4人的生还者创建额外的 info_survivor_position 实体（修复5+人上车问题）
void Event_FinaleVehicleLeaving(Event event, const char[] name, bool dontBroadcast)
{
    int iEnt = -1;
    int loop = MaxClients + 1;
    while ((loop = FindEntityByClassname(loop, "info_survivor_position")) != -1)
    {
        if (iEnt == -1)
            iEnt = loop;
        if (1 <= GetEntProp(loop, Prop_Send, "m_order") <= 4)
        {
            iEnt = loop;
            break;
        }
    }
    if (iEnt != -1)
    {
        float vPos[3];
        GetEntPropVector(iEnt, Prop_Send, "m_vecOrigin", vPos);
        loop                        = -1;
        static const char Order[][] = { "1", "2", "3", "4" };
        for (int i = 1; i <= MaxClients; i++)
        {
            if (!IsClientInGame(i) || GetClientTeam(i) != TEAM_SURVIVOR)
                continue;
            if (++loop < 4)
                continue;
            iEnt = CreateEntityByName("info_survivor_position");
            if (iEnt != -1)
            {
                DispatchKeyValue(iEnt, "Order", Order[loop % 4]);
                TeleportEntity(iEnt, vPos);
                DispatchSpawn(iEnt);
            }
        }
    }
}

// ============================================================================
// AFK 踢出系统（整合自 l4d2_kick_afk_player）
// ============================================================================

/**
 * 立即清除玩家的老玩家标记
 * 在自动踢出挂机玩家前调用，避免依赖 OnClientDisconnect 的延迟清除机制
 */
void KickAfk_RemoveOldPlayerMark(int client)
{
    if (g_hOldPlayerTeams == null)
        return;
    char identifier[64];
    if (GetPlayerIdentifier(client, identifier, sizeof(identifier)))
    {
        g_hOldPlayerTeams.Remove(identifier);
    }
}

// AFK 踢出 cvar 已统一由 UpdateCvars 缓存，变更由 OnCvarChanged 处理

/**
 * sm_timer - 管理员开启或关闭自动踢出
 */
public Action Cmd_KickAfkSwitch(int client, int args)
{
    if (KickAfk_CheckAdmin(client))
    {
        switch (g_iCvars[Cvar_KickAfk])
        {
            case 0:
            {
                TChat(client, "PrefixHint", "AfkKickDisabled");
            }
            case 1, 2:
            {
                if (g_bKickAfkTimerEnabled)
                {
                    // 关闭：清理所有踢出定时器
                    for (int i = 1; i <= MaxClients; i++)
                    {
                        delete g_hKickAfkTimer;
                        g_hKickAfkTimer = null;
                    }
                    g_bKickAfkInit         = true;
                    g_bKickAfkTimerEnabled = false;

                    if (g_iCvars[Cvar_KickAfk] == 1)
                        TPrintChatAll("PrefixHintAlt", "AfkKickOffPlayer");
                    else if (g_iCvars[Cvar_KickAfk] == 2)
                        TPrintChatAll("PrefixHintAlt", "AfkKickOffAdmin");
                }
                else
                {
                    // 开启：复位所有计时并确保检查定时器存在
                    KickAfk_ResetAllCounters();
                    KickAfk_EnsureTimer();
                    g_bKickAfkInit         = true;
                    g_bKickAfkTimerEnabled = true;

                    if (g_iCvars[Cvar_KickAfk] == 1)
                        TPrintChatAll("PrefixHintAlt", "AfkKickOnPlayer");
                    else if (g_iCvars[Cvar_KickAfk] == 2)
                        TPrintChatAll("PrefixHintAlt", "AfkKickOnAdmin");
                }
            }
        }
    }
    else
        TChat(client, "PrefixHint", "NoPermission");
    return Plugin_Handled;
}

/**
 * 玩家断开连接：清空该 slot 的挂机计时与播报状态
 *   （全局定时器不持有玩家级句柄，这里不需要清理任何定时器）
 */
public void Event_KickAfkPlayerDisconnect(Event event, const char[] name, bool dontBroadcast)
{
    int client = GetClientOfUserId(event.GetInt("userid"));

    if (client > 0 && client <= MaxClients)
    {
        g_iKickLookOnPlayer[client]     = 0;
        g_bAfkNoticeSent[client]        = false;
        g_bAfkNoticeSpectator[client]   = false;
        g_fAfkHintSuppressUntil[client] = 0.0;
    }
}

/**
 * 回合结束：复位所有玩家的无操作计时
 *
 *   换回合意味着所有人状态刷新，统一清零避免上一回合残留的计数
 *   在新回合一开始就把人踢掉。全局定时器本身不需要重建。
 */
public void Event_KickAfkRoundEnd(Event event, const char[] name, bool dontBroadcast)
{
    for (int i = 1; i <= MaxClients; i++)
        ClearJoinMarks(i);
    KickAfk_ResetAllCounters();
}

/**
 * 取某个玩家的"无操作踢出"阈值（秒）
 *   All_round_afk_kick = 0：功能关闭 → 0（不踢出）
 *   All_round_afk_kick = 1：管理员免疫，普通玩家用 All_round_afk_player_kick_time
 *   All_round_afk_kick = 2：管理员用 All_round_afk_player_kick_time_admin，其余用 player 阈值
 * @param client 玩家索引
 * @return 阈值秒数；0 表示不踢出
 */
float KickAfk_GetKickTime(int client)
{
    if (g_iCvars[Cvar_KickAfk] == 0 || !g_bKickAfkTimerEnabled)
        return 0.0;

    bool isAdmin = KickAfk_CheckAdmin(client);

    if (g_iCvars[Cvar_KickAfk] == 2)
        return isAdmin ? g_fCvars[Cvar_KickAdminTime] : g_fCvars[Cvar_KickPlayerTime];

    // == 1：管理员免疫
    return isAdmin ? 0.0 : g_fCvars[Cvar_KickPlayerTime];
}

/**
 * 记录一次玩家操作（统一的"活跃信号"入口）
 *
 *   活跃信号来源：按键/impulse（OnPlayerRunCmd）、鼠标位移（PlayerRunCommand Pre 的
 *   mousedx/mousedy）、聊天、语音轮盘、加入服务器（OnClientPutInServer）。它负责三件事：
 *     1. 刷新 AFK 自动移至旁观者所用的最后活动时间 g_fLastActiveTime
 *     2. 清零无操作踢出计数器 g_iKickLookOnPlayer（这是踢出判据的唯一复位点）
 *     3. ② 若此前已播报挂机警告：
 *        - 非旁观者/闲置者：提示 Interrupted（中断挂机计时）；
 *        - 此前为旁观者且仍为旁观者：延迟 SPECTATOR_HINT_DELAY 秒补发 PrintSpectatorHint
 *
 * @param client 玩家索引
 */
void MarkPlayerActive(int client)
{
    if (client < 1 || client > MaxClients)
        return;

    if (!IsClientInGame(client) || IsFakeClient(client))
    {
        g_fLastActiveTime[client] = GetEngineTime();
        return;
    }

    // 【抑制倒计时】只要捕获到任何操作，就立刻关闭倒计时刷新一段时间。
    //   这样即使计数器因为某次输入没被捕获而没有归零，也不会再有新提示
    //   去覆盖下面 0.5 秒后补发的 PrintSpectatorHint。
    g_fAfkHintSuppressUntil[client] = GetGameTime() + AFK_HINT_SUPPRESS_GRACE;

    // ② 旁观者挂机满播报时长后又恢复操作 → 延迟 0.5 秒再补发阵营分配提示。
    //   【为什么延迟】玩家恢复操作的那一刻，屏幕上通常还留着"即将被踢出"倒计时
    //   提示的残影；若立刻发送 PrintSpectatorHint，新提示会被后续的残留刷新顶掉，
    //   玩家实际看到的还是倒计时。等 SPECTATOR_HINT_DELAY 之后，倒计时提示已经
    //   淡出/停止刷新，这时发出的黑底白字框才能稳定盖住它。
    if (g_bAfkNoticeSent[client])
    {
        int faction = GetEffectiveFaction(client);

        if (faction == TEAM_SURVIVOR || faction == TEAM_INFECTED || faction == TEAM_IDLE)
        {
            // 生还者 / 感染者 / 闲置者：直接黑底提示已中断挂机计时
            TPrintHint(client, "Interrupted");
        }
        else if (g_bAfkNoticeSpectator[client] && GetClientTeam(client) == TEAM_SPECTATOR)
        {
            // 旁观者：保留原有的阵营分配指引
            CreateTimer(SPECTATOR_HINT_DELAY, Timer_SpectatorHintAfterAfk,
                        GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
        }
    }

    g_bAfkNoticeSent[client]      = false;
    g_bAfkNoticeSpectator[client] = false;
    g_iKickLookOnPlayer[client]   = 0;
    g_fLastActiveTime[client]     = GetEngineTime();
}

/**
 * ② 的延迟回调：给仍处于旁观者的玩家补发"如何分配阵营"提示
 *
 *   延迟由 SPECTATOR_HINT_DELAY 决定，目的见 MarkPlayerActive 里的说明。
 *   这段时间内玩家的状态可能已经变化（掉线、进服、已分配阵营），
 *   所以这里必须重新校验，只有"仍然是旁观者"才发提示。
 *
 * @param timer  时钟句柄
 * @param userid 玩家 userid
 * @return Action
 */
public Action Timer_SpectatorHintAfterAfk(Handle timer, int userid)
{
    // 【命名说明】不能复用插件既有的 Timer_DelayedSpectatorHint：
    //   那个还会启动重复提示定时器（连同首次共 6 次，约 28 秒），
    //   用在“挂机恢复”这个场景会造成刷屏。这里只发一次提示。
    if (g_bPluginShuttingDown)
        return Plugin_Stop;

    int client = GetClientOfUserId(userid);

    if (!client || !IsClientInGame(client) || IsFakeClient(client))
        return Plugin_Stop;

    // 延迟期间已经加入阵营 / 换成闲置者 → 不再提示
    if (GetClientTeam(client) != TEAM_SPECTATOR)
        return Plugin_Stop;

    // 从"现在"重新续期抑制窗口：保证这条提示发出之后的一段时间内，
    // 倒计时不会立刻又刷出来把它顶掉。
    g_fAfkHintSuppressUntil[client] = GetGameTime() + AFK_HINT_SUPPRESS_GRACE;

    PrintSpectatorHint(client);
    return Plugin_Stop;
}

/**
 * 确保无操作踢出检查定时器存在（幂等）
 */
void KickAfk_EnsureTimer()
{
    if (g_hKickAfkTimer == null)
        g_hKickAfkTimer = CreateTimer(1.0, Timer_KickAfkCheck, _, TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
}

/**
 * 复位所有玩家的无操作计时与播报状态
 */
void KickAfk_ResetAllCounters()
{
    for (int i = 0; i <= MaxClients; i++)
    {
        g_iKickLookOnPlayer[i]     = 0;
        g_bAfkNoticeSent[i]        = false;
        g_fAfkHintSuppressUntil[i] = 0.0;
        g_bAfkNoticeSpectator[i]   = false;
    }
}

/**
 * 无操作踢出检查（全局定时器，每秒执行一次，遍历所有真人玩家）
 *
 * 【为什么用单个全局定时器，而不是每个玩家一个】
 *   玩家级定时器有一个无法回避的失效链：玩家断线后 GetClientOfUserId() 返回 0，
 *   回调里拿不到 slot，无法把数组中的句柄置空；引擎回收该句柄后，数组里残留
 *   "失效但非 null" 的值，之后任何 delete 都会抛出
 *       Handle xxxxxxxx is invalid (error 3)
 *   全局定时器不持有任何玩家级句柄，从根上消除这个问题。
 *
 * 【判据】连续无操作秒数 g_iKickLookOnPlayer[]：
 *   由 MarkPlayerActive() 在玩家任何操作时清零，本定时器每秒 +1；
 *   闲置者、过场动画/被特感控制期间的玩家会被跳过（不计入也不踢出）。
 */
public Action Timer_KickAfkCheck(Handle timer)
{
    // 插件正在卸载，立即停止
    if (g_bPluginShuttingDown)
        return Plugin_Stop;

    if (g_iCvars[Cvar_KickAfk] == 0 || !g_bKickAfkTimerEnabled)
        return Plugin_Continue;

    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientConnected(i) || !IsClientInGame(i) || IsFakeClient(i))
            continue;

        // 闲置者是玩家主动执行 go_away_from_keyboard 的结果，不计入挂机也不踢出
        if (GetEffectiveFaction(i) == TEAM_IDLE)
            continue;

        // 相机动画 / 被特感控制期间不累计无操作时间，也不刷新踢出警告
        if (ShouldPauseAfkTimer(i))
            continue;

        // 取该玩家的踢出阈值；0 表示功能关闭或该玩家免疫
        float kickTime = KickAfk_GetKickTime(i);
        if (kickTime <= 0.0)
            continue;

        // ---- 达到阈值：踢出 ----
        //   【必须放在倒计时播报之前】否则在"剩余时间正好归 0"的那一拍，
        //   KickAfk_StandardizeTime(0) 会返回空字符串，提示会变成
        //   "你将会在 后被踢出游戏"，然后才执行踢出。
        if (float(g_iKickLookOnPlayer[i]) >= kickTime)
        {
            char sTime[96];
            KickAfk_StandardizeTime(i, kickTime, sTime);
            KickAfk_RemoveOldPlayerMark(i);

            TPrintChatAllAfkKicked(i, kickTime);

            // 先清零再 KickClient，避免 player_disconnect 期间的残留状态影响同 slot 的下一位玩家
            g_iKickLookOnPlayer[i]     = 0;
            g_bAfkNoticeSent[i]        = false;
            g_bAfkNoticeSpectator[i]   = false;
            g_fAfkHintSuppressUntil[i] = 0.0;
            char sReason[192];
            SetGlobalTransTarget(i);
            if (KickAfk_CheckAdmin(i))
                FormatEx(sReason, sizeof(sReason), "%t", "AfkKickReasonAdmin", sTime);
            else
                FormatEx(sReason, sizeof(sReason), "%t", "AfkKickReasonPlayer", sTime);
            KickClient(i, sReason);
            continue;
        }

        // ---- ① 挂机达到播报时长：每秒刷新"即将被踢出"倒计时 ----
        if (float(g_iKickLookOnPlayer[i]) >= AFK_NOTICE_TIME)
        {
            // 首次进入播报阶段时记录一次状态，供 ② 判定"播报时是否处于旁观者阵营"
            if (!g_bAfkNoticeSent[i])
            {
                g_bAfkNoticeSent[i]      = true;
                g_bAfkNoticeSpectator[i] = (GetClientTeam(i) == TEAM_SPECTATOR);
            }

            // 【抑制窗口】玩家刚刚操作过 → 本次不再刷新倒计时提示，
            //   否则会把 0.5 秒后补发的 PrintSpectatorHint 顶掉。
            //   注意：只能用 if 包住打印本身，不能 continue ——
            //   否则会跳过循环末尾的 g_iKickLookOnPlayer[i]++，让挂机计时在窗口内冻结。
            if (GetGameTime() >= g_fAfkHintSuppressUntil[i])
            {
                char sRemain[96];
                KickAfk_StandardizeTime(i, kickTime - float(g_iKickLookOnPlayer[i]), sRemain);
                TPrintHintS(i, "AfkKickWarning", sRemain);
            }
        }

        g_iKickLookOnPlayer[i]++;
    }

    return Plugin_Continue;
}

/**
 * 检查玩家是否为管理员（ROOT 权限）
 */
bool KickAfk_CheckAdmin(int client)
{
    if (GetUserFlagBits(client) & ADMFLAG_ROOT)
        return true;
    return false;
}

/**
 * 将秒数格式化为可读时间字符串（天/时/分/秒）
 */
void KickAfk_StandardizeTime(int client, float time, char str[96])
{
    char  parts[4][32];
    int   count = 0;
    float remainder = time;
    int   D = RoundToFloor(remainder / 86400.0);
    remainder = remainder - float(D * 86400);
    int   H = RoundToFloor(remainder / 3600.0);
    remainder = remainder - float(H * 3600);
    int   M = RoundToFloor(remainder / 60.0);
    remainder = remainder - float(M * 60);
    int   S = RoundToFloor(remainder);

    SetGlobalTransTarget(client);

    if (D > 0)
        FormatEx(parts[count++], sizeof(parts[]), "%t", "AfkTimeDay", D);
    if (H > 0)
        FormatEx(parts[count++], sizeof(parts[]), "%t",
                 (!D && !M && !S) ? "AfkTimeHourLong" : "AfkTimeHourShort", H);
    if (M > 0)
        FormatEx(parts[count++], sizeof(parts[]), "%t",
                 (!D && !H && !S) ? "AfkTimeMinuteLong" : "AfkTimeMinuteShort", M);
    if (S > 0)
        FormatEx(parts[count++], sizeof(parts[]), "%t", "AfkTimeSecond", S);

    str[0] = '\0';
    for (int i = 0; i < count; i++)
    {
        if (str[0] != '\0')
            StrCat(str, sizeof(str), " ");
        StrCat(str, sizeof(str), parts[i]);
    }
}

/**
 * 玩家聊天命令监听（公聊 say / 团队聊天 say_team），视为玩家操作，刷新AFK活跃时间
 * say 和 say_team 是控制台命令而非游戏事件，必须用 AddCommandListener 监听
 */
public Action OnPlayerSay(int client, const char[] command, int argc)
{
    if (!client || !IsClientInGame(client) || IsFakeClient(client))
        return Plugin_Continue;
    MarkPlayerActive(client);

    // 死亡期间发聊天 = 玩家在场 → 撤销"复活后应闲置"标记
    if (!IsPlayerAlive(client))
        g_bAfkAtDeath[client] = false;

    return Plugin_Continue;
}

/**
 * 玩家使用L4D2语音轮盘表单（Z/X键语音指令），视为玩家操作，刷新AFK活跃时间
 * L4D2语音指令通过 speak / vocalize 控制台命令触发，而非游戏事件
 */
public Action OnPlayerRadioUsed(int client, const char[] command, int argc)
{
    if (!client || !IsClientInGame(client) || IsFakeClient(client))
        return Plugin_Continue;
    MarkPlayerActive(client);

    // 死亡期间用语音轮盘 = 玩家在场 → 撤销"复活后应闲置"标记
    if (!IsPlayerAlive(client))
        g_bAfkAtDeath[client] = false;

    return Plugin_Continue;
}

// ============================================================================
// 场景判定
// ============================================================================

/**
 * 是否为"过关"场景
 * 过关：引擎按上一关过渡信息把玩家放回原位，插件只核对阵营是否正确，
 *       不能主动改写 CCSPlayer::ChangeTeam
 * 换图：等同于重新进服，游戏会按模式默认规则分配阵营，
 *       必须由插件统一接管，先把玩家压到旁观者再决定最终阵营
 */
bool IsCampaignScenario()
{
    return g_bRestoreSkipSpawnCheck;
}

/**
 * 是否允许运行"自动阵营处理"相关功能
 *
 * 【为什么用 cvar 而不是判断 mp_gamemode】
 *   求生之路2 的每一种突变模式都有各自不同的 mp_gamemode 取值
 *   （mutation1…mutationN 等），而它们本质上都是战役的衍生玩法，
 *   同样需要这套自动阵营处理。若按 "只有 coop / realism 才算" 来硬判断，
 *   大量突变模式会被误排除。
 *   因此改为交给服主用 cvar 自行配置（cfg 里按需开关）：
 *     All_round_auto_faction_enable  1 = 启用（默认）  0 = 关闭
 *
 * 关闭时以下流程不运行，玩家阵营交由游戏本身处理：
 *   1) 玩家进服时自动设置阵营为 1（阻止游戏自动分配阵营）
 *   2) 老玩家处置阶段（不标记老玩家、不等待/恢复；OnSavingEntities/changelevel 阶段的
 *      玩家表抓取仍会执行，但下一关不会开启处置）
 *   3) 新玩家处置模块（自动分配阵营）
 */
bool IsAutoFactionAllowed()
{
    return (g_iCvars[Cvar_AutoFactionEnable] != 0);
}

// ============================================================================
// 老玩家处置模块 —— 阶段状态机
//
// 阶段规则：
//   1) OnMapStart 读取持久化记录并启动阶段；OnClientAuthorized 判定并标记“老玩家”，
//      阶段内停用新玩家处置模块、禁用 sm 指令与 go_away_from_keyboard
//   2) 地图开启后每秒检查所有"老玩家"是否都带"老玩家处理完成"标记，
//      最多持续 All_round_old_process_check_time 秒（默认 120）
//   3) 全部完成 或 到达上限 → 立即"结束老玩家处置"
//   4) 已有老玩家进过服、随后全部离开（present==0 且 seen==true）→ 立即结束；
//      开服时一个老玩家都没进服则继续等待，直到有人进服或到达上限
//   5) 结束老玩家处置 = 重新启用 sm 指令与 go_away_from_keyboard
// ============================================================================

/** 老玩家处置阶段是否仍在进行（新玩家处置模块在此期间停用） */
bool IsOldPhaseActive()
{
    return g_iOldPhaseState != OLD_PHASE_OFF;
}

/**
 * 老玩家处置阶段的“限制”是否仍然生效。
 *
 * calm_time 到达后：
 *   - 老玩家处置阶段本身仍可继续等待剩余老玩家；
 *   - 但不再禁指令、不再禁止阵营变更、闲置和离开安全区。
 */
bool IsOldPhaseRestrictionActive()
{
    return g_iOldPhaseState != OLD_PHASE_OFF && !g_bOldPhaseCalm;
}

/**
 * 开局无生还者时，尝试通过 SpawnCheck 补建生还者 Bot。
 *
 * 只在一张地图的"开局"窗口内触发一次（g_bStartupBotsHandled），
 * 由 player_connect_full（覆盖首位玩家进入旁观者/感染者/生还者的情况）
 * 及初始旁观视角设置前调用；这样即使首位玩家直接进入感染者、没有初始旁观流程，
 * 也能补出生还者 Bot。
 *
 * 【最高原则】绝不可以在关卡过渡阶段调用：
 *   - IsDirectorInTransition()：引擎处于 m_isTransitioning / m_isTransitionPause；
 *   - PrepRestoreBots()：引擎正在按过渡信息恢复上一关 Bot；
 *   - g_bMapTransition：地图切换中；
 * 以上任一为真立刻放弃本次触发（不消耗 g_bStartupBotsHandled；
 * 若后续调用点在过渡/老玩家阶段结束后再次进入且仍无生还者，可安全再尝试）。
 *
 * 老玩家处置阶段的补 Bot 由 FinishOldPhase → Timer_UnlockSpawnCheck 负责，
 * 这里同样跳过，避免抢在引擎/老玩家恢复之前创建 Bot。
 */
public void TryBootstrapStartupSurvivorBots(int client, const char[] reason)
{
    if (g_bStartupBotsHandled)
        return;
    if (client < 1 || client > MaxClients || !IsClientInGame(client) || IsFakeClient(client))
        return;
    if (g_bClientDisconnecting[client])
        return;

    // 自动阵营处理总开关关闭时，整套功能交给游戏本身处理
    if (!IsAutoFactionAllowed())
        return;

    // 最高原则：关卡过渡 / 引擎恢复上一关 Bot 期间绝不调用 SpawnCheck
    bool inTransition = IsDirectorInTransition();
    bool prepRestore  = PrepRestoreBots();
    if (g_bMapTransition || inTransition || prepRestore)
    {
        DebugLog("[StartupBots] 跳过：关卡过渡/引擎恢复上一关 Bot 中（client=%d reason=%s mapTransition=%d inTransition=%d prepRestore=%d）",
                 client, reason, g_bMapTransition, inTransition, prepRestore);
        return;
    }

    // 老玩家处置阶段及结束后的 1 秒锁：由 FinishOldPhase 自己的 SpawnCheck 补 Bot
    if (IsOldPhaseActive() || g_bSpawnCheckLocked)
    {
        DebugLog("[StartupBots] 跳过：老玩家处置阶段/解禁延迟中（client=%d reason=%s oldPhase=%d locked=%d）",
                 client, reason, IsOldPhaseActive(), g_bSpawnCheckLocked);
        return;
    }

    if (!g_bRoundStart || OnEndScenario())
        return;

    int target = GetEffectiveSurvivorTarget();
    if (target <= 0)
    {
        g_bStartupBotsHandled = true;
        return;
    }

    // 场上已有真人或 Bot 生还者：不需要开局补建；本图后续也不再触发
    if (GetTeamPlayers(TEAM_SURVIVOR, true) > 0)
    {
        g_bStartupBotsHandled = true;
        return;
    }

    g_bStartupBotsHandled = true;
    DebugLog("[StartupBots] 开局无生还者：由 %s 触发 SpawnCheck 补齐（client=%d 目标=%d）",
             reason, client, target);
    SpawnCheck();
}

/**
 * 解除老玩家阵营恢复期间的限制（进入 calm 状态）。
 * 调用来源：
 *   1) calm_time 到达（EnterOldPhaseCalm）
 *   2) 生还者已经真正离开安全区（引擎状态确认 / 起点没有安全区）
 * 都会解禁阵营变更、闲置、sm 指令与离开安全区，并放行暂缓分配的新玩家。
 * 不清空占位 Bot，也不结束老玩家处置阶段；
 * 占位 Bot 的清理仍然由 FinishOldPhase 按 check_time 正常执行。
 */
void LiftOldPhaseRestrictions(const char[] reason)
{
    if (g_iOldPhaseState == OLD_PHASE_OFF || g_bOldPhaseCalm)
        return;

    g_bOldPhaseCalm     = true;
    g_bCommandsDisabled = false;

    DebugLog("[OldPhase] %s：已解除阵营变更、闲置、sm 指令与离开安全区限制（继续等待剩余老玩家，检查上限=%d 秒）",
             reason, g_iCvars[Cvar_OldProcessCheckTime]);
    PrintToServer("[All_round_team_manager] %s：已解除老玩家处置限制（继续等待剩余老玩家，检查上限=%d 秒）",
                  reason, g_iCvars[Cvar_OldProcessCheckTime]);

    ReleaseDeferredAssignments();
}

void EnterOldPhaseCalm()
{
    if (g_iOldPhaseState == OLD_PHASE_OFF || g_bOldPhaseCalm)
        return;

    char reason[96];
    FormatEx(reason, sizeof reason, "已达到 calm_time=%d 秒", g_iCvars[Cvar_OldProcessCalmTime]);
    LiftOldPhaseRestrictions(reason);
}

/**
 * 放行“老玩家处置期间进服、被暂缓分配”的新玩家。
 * 由 calm_time 到达时、生还者离开安全区时和 FinishOldPhase 各调用一次；重复调用是安全的。
 */
void ReleaseDeferredAssignments()
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || IsFakeClient(i) || !g_bDeferAssign[i])
            continue;

        g_bDeferAssign[i] = false;

        if (GetClientTeam(i) != TEAM_SPECTATOR)
        {
            DebugLog("[OldPhase] client=%d 暂缓分配结束，但已不在旁观者（阵营=%d），跳过",
                     i, GetClientTeam(i));
            continue;
        }

        if (!IsAutoFactionAllowed())
        {
            DebugLog("[OldPhase] client=%d 暂缓分配结束，但自动阵营处理已关闭，保持旁观者", i);
            continue;
        }

        if (g_iCvars[Cvar_AutoFaction] > 0)
        {
            CreateTimer(1.0, Timer_AutoAssignFaction, GetClientUserId(i), TIMER_FLAG_NO_MAPCHANGE);
            DebugLog("[OldPhase] client=%d 暂缓分配结束，排程自动分配阵营", i);
        }
        else
        {
            CreateTimer(3.0, Timer_DelayedSpectatorHint, GetClientUserId(i), TIMER_FLAG_NO_MAPCHANGE);
            DebugLog("[OldPhase] client=%d 暂缓分配结束，分配策略=0，保持旁观者", i);
        }
    }
}

/**
 * 把单个玩家的"老玩家处置状态"完整复原，让他重新变成一个普通玩家
 * （之后由新玩家处置模块接管）
 *
 * 用于两处：
 *   1) FinishOldPhase 里对"超过上限仍未完成"的老玩家
 *   2) 需要重置某个 slot 时（ResetClientState 会调用）
 *
 * 注意：这里不清 TAG_OLD_PROCESSED —— 已处理完的玩家不该被重新分派，
 *       调用方负责用 HasTag 过滤。
 */
void ResetOldPlayerState(int client)
{
    if (client < 1 || client > MaxClients)
        return;

    g_bIsOldPlayer[client]      = false;
    g_bOldPlayerPending[client] = false;
    g_iOldPendingTicks[client]  = 0;
    g_iOldRecordedTeam[client]  = 0;
    g_iOldMode[client]          = OLD_MODE_NONE;
    g_iPendingBot[client]       = 0;
    g_bNeedGoAway[client]       = false;
    g_iGoAwayRetry[client]      = 0;

    // 停止该玩家的老玩家 Bot 搜寻（每帧状态，由 OnGameFrame 读取）
    g_bOldSearching[client]     = false;
}

/**
 * 解除绑定到指定客户端的过渡占位 SurvivorBot（只解绑，不移除实体）。
 *
 * 用于 OnEndChangeLevel Pre：老玩家阶段已结束、玩家已失去老玩家身份时，
 * 必须在引擎 TakeOverBot 之前解除其占位 Bot 绑定；否则 TakeOverBot 会先把
 * Bot 移到旁观者，触发 SurvivorBot::OnTeamChanged 的 kickid，随后插件又把
 * 真人拦回旁观者，占位 Bot 白白丢失。
 */
int ReleasePlaceholderBotsBoundToClient(int client, const char[] reason)
{
    if (client < 1 || client > MaxClients)
        return 0;

    int userid = GetClientUserId(client);
    if (userid <= 0)
        return 0;

    int released = 0;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || !IsFakeClient(i) || GetClientTeam(i) != TEAM_SURVIVOR)
            continue;
        if (!HasEntProp(i, Prop_Send, "m_humanSpectatorUserID"))
            continue;
        if (GetEntProp(i, Prop_Send, "m_humanSpectatorUserID") != userid)
            continue;

        if (g_hSDK_SurvivorBot_ResetHumanSpectator != null)
            SDKCall(g_hSDK_SurvivorBot_ResetHumanSpectator, i);
        else
        {
            SetEntProp(i, Prop_Send, "m_humanSpectatorUserID", 0);
            LogError("[OldPhase] [%s] client=%d：SurvivorBot::ResetHumanSpectator 不可用，Bot=%d 退回属性写法（可能残留代理实体）",
                     reason, client, i);
        }

        released++;
        DebugLog("[OldPhase] [%s] client=%d uid=%d：已解除占位 Bot=%d 的旁观绑定（保留实体、装备与身份，不 RemoveEntity）",
                 reason, client, userid, i);
    }

    return released;
}

/**
 * CTerrorPlayer::OnEndChangeLevel Pre：
 * 过关过渡恢复入口。老玩家阶段已结束且该玩家已失去老玩家身份（超时/放弃等待）时，
 * 在引擎 TakeOverBot 之前解除其占位 Bot 绑定，并清掉 g_bBlockedOnce，
 * 确保引擎回退的 ChangeTeam(2) 仍会被按“超时 -> 新玩家策略”拦成旁观者。
 * 正常老玩家（g_bIsOldPlayer=true）不处理，保留绑定走引擎正常 TakeOverBot 替换。
 */
MRESReturn DD_CTerrorPlayer_OnEndChangeLevel_Pre(int pThis, DHookReturn hReturn)
{
    int client = pThis;
    if (client < 1 || client > MaxClients || !IsClientInGame(client) || IsFakeClient(client))
        return MRES_Ignored;

    // 自动阵营处理关闭、或本图老玩家阶段根本没有执行过时，不干预引擎过渡恢复
    if (!IsAutoFactionAllowed() || !g_bOldPhaseDone)
        return MRES_Ignored;

    // 仍是老玩家：保留占位绑定，让引擎正常 TakeOverBot -> 真人接替占位 Bot
    if (g_bIsOldPlayer[client])
        return MRES_Ignored;

    bool hadBlocked = g_bBlockedOnce[client];
    g_bBlockedOnce[client] = false;

    int released = ReleasePlaceholderBotsBoundToClient(client, "OnEndChangeLevel Pre");
    DebugLog("[OldPhase] client=%d 老玩家阶段已结束且已失去老玩家身份（超时/放弃等待）：OnEndChangeLevel 恢复前解除占位绑定=%d，blocked=%d->0（保留 Bot 实体，后续 ChangeTeam 仍按新玩家策略拦到旁观者）",
             client, released, hadBlocked ? 1 : 0);
    return MRES_Ignored;
}

/**
 * 老玩家阶段结束时，提前执行引擎对"超时未连接"的过渡占位 Bot 的绑定释放：
 *   SurvivorBot::PhysicsSimulate 在玩家连接超时后会调用
 *   RemoveTransitioningPlayerRecord(userID) + SurvivorBot::ResetHumanSpectator。
 * 这里对 userID 已不在服务器里的占位 Bot 提前解除 m_humanSpectatorUserID 绑定。
 * ★ 只解绑、不移除 Bot 实体：占位 Bot 身上还带着上一关的装备与身份，属于生还者
 *   实体；直接 RemoveEntity 等于删掉一名生还者及其物资。解除绑定后它会以普通
 *   AI 生还者身份留在场上，由后续正常 Bot 管理流程处理。
 */
void ReleaseLeftoverTransitioningBots()
{
    int released = 0;

    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || !IsFakeClient(i) || GetClientTeam(i) != 2)
            continue;
        if (!HasEntProp(i, Prop_Send, "m_humanSpectatorUserID"))
            continue;

        int userid = GetEntProp(i, Prop_Send, "m_humanSpectatorUserID");
        if (userid <= 0)
            continue;

        // 玩家已经进服：保留绑定，交给正常流程
        if (GetClientOfUserId(userid) != 0)
            continue;

        if (g_hSDK_SurvivorBot_ResetHumanSpectator != null)
            SDKCall(g_hSDK_SurvivorBot_ResetHumanSpectator, i);
        else
            SetEntProp(i, Prop_Send, "m_humanSpectatorUserID", 0);

        released++;
        // 只解除旁观绑定，不移除 Bot：占位 Bot 是带着上一关装备/身份的生还者实体，
        // 即使其主暂时离线也不能直接当“多余 Bot”删掉。解除绑定后它会作为普通 AI
        // 生还者继续留在场上，后续由正常 SpawnCheck/引擎流程管理。
        DebugLog("[OldPhase] 释放离线玩家占位 Bot=%d 的旁观绑定（userID=%d 已不在服务器；保留实体、装备与身份，不 RemoveEntity）",
                 i, userid);
    }

    if (released > 0)
        DebugLog("[OldPhase] 共释放 %d 个离线/超时过渡占位 Bot 的旁观绑定（全部保留实体）", released);
}

void RemoveLeftoverTransitioningPlayerEntities()
{
    int removed = 0;
    int ent     = -1;
    while ((ent = FindEntityByClassname(ent, "info_transitioning_player")) != -1)
    {
        if (IsValidEntity(ent))
        {
            RemoveEntity(ent);
            removed++;
        }
    }

    if (removed > 0)
        DebugLog("[OldPhase] 已移除 %d 个残留的 info_transitioning_player 占位实体", removed);
}

void FinishOldPhase()
{
    if (g_iOldPhaseState == OLD_PHASE_OFF)
        return;

    g_iOldPhaseState = OLD_PHASE_OFF;
    g_bOldPhaseCalm  = false;

    // ★ 清掉为"尚未连接完成的老玩家"保留的过渡占位实体。
    //   引擎的 CTransitioningPlayer（info_transitioning_player）Init 为
    //   SetSolid(SOLID_NONE)，不是生还者实体；残留实体会干扰观察目标判断，
    //   且自身超时清理较慢。
    //   老玩家处置结束后这些过渡占位实体已无用途，直接移除即可。
    //   注意：这里移除的是 info_transitioning_player，不是 SurvivorBot 占位 Bot；
    //   后者带有上一关装备/身份，必须保留实体，只允许解除旁观绑定。
    RemoveLeftoverTransitioningPlayerEntities();
    ReleaseLeftoverTransitioningBots();

    // 老玩家旁观者状态由引擎过渡逻辑维护；晚到/超时老玩家在本函数后段转新玩家路线，
    // 其首次旁观视角由一次性初始视角流程（BeginInitialSpectatorView）处理。

    // 本图老玩家处置到此结束：之后才验证完成/进服的玩家一律不再被认作老玩家
    // （见 OnClientAuthorized），直接交由新玩家处置模块处理。
    g_bOldPhaseDone  = true;

    // 只置空句柄，不 delete：本函数会从 Timer_OldPhaseCheck 回调内部调用，
    // 在 TIMER_REPEAT 定时器自己的回调里销毁它会导致 SourceMod 在 OnTimerEnd
    // 阶段再次触碰已销毁句柄，报 "Invalid timer handle ... during timer end"。
    g_hOldPhaseTimer = null;

    // 先把仍在搜寻的玩家按“放弃分配”收尾，给出黑底提示
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!g_bOldSearching[i] || !IsClientInGame(i) || IsFakeClient(i))
            continue;
        if (HasTag(i, TAG_OLD_PROCESSED))
            continue;

        if (GetClientTeam(i) != TEAM_SPECTATOR)
        {
            g_bAutoTeamChange[i] = true;
            ChangeClientTeam(i, TEAM_SPECTATOR);
            g_bAutoTeamChange[i] = false;
        }

        TPrintHint(i, "NoFreeBotSpectator");
        DebugLog("[OldPhase] client=%d 恢复阶段结束，放弃 Bot 搜寻", i);
        FinishOldPlayer(i, TEAM_SPECTATOR);
    }

    // 清掉所有处置中的搜寻状态（每帧由 OnGameFrame 驱动，不会自己停）
    for (int i = 1; i <= MaxClients; i++)
    {
        g_bOldSearching[i]     = false;
        g_bOldPlayerPending[i] = false;
    }

    // ========================================================================
    // 清除所有"未带老玩家处理完成标记"的老玩家的老玩家标记
    //
    // 这些是等到上限都没处理完的玩家，典型情况就是连接极慢：
    // 他们还没进服，处置流程自然无从下手。此时不该再把他们当老玩家看待，
    // 而是【交回新玩家处置模块】按 All_round_automatic_faction 正常分配。
    //
    // 注意：这里不能只清 g_bIsOldPlayer —— 还要把残留的处置中间状态一起复原，
    // 否则他们仍会带着 pending / 搜寻状态等痕迹，影响新玩家流程的判断。
    // ========================================================================
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientConnected(i) || !g_bIsOldPlayer[i] || HasTag(i, TAG_OLD_PROCESSED))
            continue;
        if (g_bClientDisconnecting[i])
            continue;

        bool wasInGame    = IsClientInGame(i);
        int  recordedTeam = g_iOldRecordedTeam[i];

        DebugLog("[OldPhase] client=%d 超过处置上限仍未完成，清除其老玩家标记，改交新玩家处置模块",
                 i);

        ResetOldPlayerState(i);

        // 已进服但超时未完成的老玩家：不能把他留在 TEAM_UNASSIGNED(0) ——
        // 引擎的 CDirector::UpdateNewPlayers/JoinNewPlayer 会把他当成“新玩家”
        // 自己塞进生还者，绕过插件按 All_round_automatic_faction 的分配策略。
        // 这里仅补做新玩家路线的起点：确保在 1 号旁观者，并按策略补排提示/自动分配。
        // ★ 不触碰任何 Bot 绑定、不移除/不重建占位 Bot。
        if (!wasInGame)
            continue;

        if (GetClientTeam(i) == TEAM_UNASSIGNED)
        {
            g_bAutoTeamChange[i] = true;
            ChangeClientTeam(i, TEAM_SPECTATOR);
            g_bAutoTeamChange[i] = false;
            DebugLog("[OldPhase] client=%d 老玩家处置超时转新玩家路线：队伍 0 已补设为旁观者（记录阵营=%d）",
                     i, recordedTeam);
        }

        if (GetClientTeam(i) != TEAM_SPECTATOR)
            continue;
        if (!IsAutoFactionAllowed())
            continue;
        // 仍绑定 Bot（含旧占位/闲置）或已锁定待附属 Bot：不额外排程，避免干扰现有关系
        if (GetBotOfIdlePlayer(i) != 0 || g_iPendingBot[i] != 0)
            continue;
        if (HasTag(i, TAG_ASSIGNED))
            continue;

        if (g_iCvars[Cvar_AutoFaction] > 0)
        {
            CreateTimer(1.0, Timer_AutoAssignFaction, GetClientUserId(i), TIMER_FLAG_NO_MAPCHANGE);
            DebugLog("[OldPhase] client=%d 老玩家处置超时转新玩家路线：已补排自动分配（策略=%d，1 秒后，记录阵营=%d）",
                     i, g_iCvars[Cvar_AutoFaction], recordedTeam);
        }
        else
        {
            CreateTimer(3.0, Timer_DelayedSpectatorHint, GetClientUserId(i), TIMER_FLAG_NO_MAPCHANGE);
            DebugLog("[OldPhase] client=%d 老玩家处置超时转新玩家路线：策略=0，保持旁观者并补排提示（记录阵营=%d）",
                     i, recordedTeam);
        }
    }

    // 重新启用 sm 指令与 go_away_from_keyboard
    g_bCommandsDisabled = false;

    // ========================================================================
    // 【关键】解除场上"闲置中间态"Bot 的旁观绑定
    //
    // 恢复阶段到此为止，引擎为每名老玩家保留的那台中间态 Bot 若还挂着
    // m_humanSpectatorUserID，一旦后续流程（新玩家处置模块）对那名迟到的玩家
    // 执行 ChangeClientTeam，这台 Bot 就会直接消失，玩家再也拿不回自己的角色与装备。
    //
    // 把它清成空闲 Bot 后：Bot 保留在场上、装备也还在，
    // 那名玩家无论以"老玩家"还是"新玩家"身份进来，都能正常接管它。
    //
    // 必须放在 RemoveOfflineOldPlayers 之前：此刻记录表里可能还有他的记录，
    // 而释放动作本身不依赖记录，只是把"预留给他的 Bot"改成"公共可用"。
    // ========================================================================
    ReleaseIdleSpectatorBots();

    // 清理离线玩家的记录，然后清空记录表（本图不再需要）
    RemoveOfflineOldPlayers();
    if (g_hOldPlayerTeams != null)
        g_hOldPlayerTeams.Clear();

    DebugLog("[OldPhase] 老玩家处置结束，已重新启用 sm 指令与 go_away_from_keyboard（累计检查 %d 秒，老玩家 %d 名）",
             g_iOldPhaseTicks, g_iOldPlayerTotal);

    // 收尾：先放行处置阶段内进服、被暂缓分配的新玩家，再延迟 1 秒解禁 SpawnCheck。
    // 被暂缓的新玩家进服时带 g_bDeferAssign，ChangeTeam(0) 已被钩子改写成旁观者；
    // calm_time 到达或处置阶段结束时统一排程分配。
    // 上面的 g_iOldPhaseState 已复位，解禁后 SpawnCheck 看到的是“处置已结束”的最终状态。
    ReleaseDeferredAssignments();

    // 过渡阶段结束：SpawnCheck 延迟 1 秒再解禁，避免引擎清理尚未完成时补 Bot。
    g_bSpawnCheckLocked = true;
    delete g_hSpawnCheckUnlockTimer;
    g_hSpawnCheckUnlockTimer = CreateTimer(1.0, Timer_UnlockSpawnCheck, _, TIMER_FLAG_NO_MAPCHANGE);

    DebugLog("[OldPhase] 老玩家阶段结束：SpawnCheck 延迟 1 秒解禁");
}

/**
 * SpawnCheck 的 1 秒解禁延迟结束：恢复 SpawnCheck 并立即补齐 Bot
 */
public Action Timer_UnlockSpawnCheck(Handle timer)
{
    g_hSpawnCheckUnlockTimer = null;
    g_bSpawnCheckLocked      = false;

    if (g_bPluginShuttingDown)
        return Plugin_Stop;

    DebugLog("[SpawnCheck] 1 秒解禁延迟结束，重新允许 SpawnCheck");
    SpawnCheck();
    return Plugin_Stop;
}

/**
 * 老玩家处置阶段：每秒检查定时器
 *   全部带"老玩家处理完成"标记 → 立即结束老玩家处置
 *   到 Cvar_OldProcessCheckTime 上限 → 立即结束老玩家处置
 *   老玩家数量为 0 且已有玩家来过 → 立即结束老玩家处置
 *   结束后的 SpawnCheck 由 FinishOldPhase 延迟 1 秒解禁
 */
public Action Timer_OldPhaseCheck(Handle timer)
{
    if (g_bPluginShuttingDown)
    {
        g_hOldPhaseTimer = null;
        return Plugin_Stop;
    }

    // 本定时器已不是当前有效实例 → 直接退出，不改动任何状态
    if (g_hOldPhaseTimer == null)
        return Plugin_Stop;

    if (g_iOldPhaseState == OLD_PHASE_OFF)
    {
        g_hOldPhaseTimer = null;
        return Plugin_Stop;
    }

    // ---- 等待阶段 ----
    int remaining = CountOldPlayers(false);
    int present   = CountOldPlayers(true);

    // 开服判定：本图一个老玩家都还没有进服（记录表里有名字，但人还没来）。
    // 此时**不能**结束处置阶段，否则老玩家一进服就已经没有处置模块可用了。
    // “老玩家数量为 0 时立即结束”只适用于已经有人来过、随后又全部离开的情形
    // （此时 present == 0 且 g_bOldPhaseSeen == true）；开服无人进服时不能提前结束。
    if (present > 0)
        g_bOldPhaseSeen = true;

    // 至少有一名玩家完成连接后，才开始老玩家恢复倒计时
    if (!g_bOldPhaseCountdownStarted)
    {
        bool anyConnected = false;
        for (int i = 1; i <= MaxClients; i++)
        {
            if (IsClientConnected(i) && IsClientInGame(i) && !IsFakeClient(i))
            {
                anyConnected = true;
                break;
            }
        }

        if (!anyConnected)
            return Plugin_Continue;

        g_bOldPhaseCountdownStarted = true;
        DebugLog("[OldPhase] 已有玩家完成连接，开始老玩家恢复倒计时");
    }

    g_iOldPhaseTicks++;

    // calm_time：先解禁限制；老玩家处置阶段仍然继续等到 check_time。
    if (!g_bOldPhaseCalm && g_iOldPhaseTicks >= g_iCvars[Cvar_OldProcessCalmTime])
        EnterOldPhaseCalm();

    // ========================================================================
    // 【顺序要求】上限判断必须放在“是否已有老玩家进服”之前：
    //   如果先被 g_bOldPhaseSeen 早退挡住，“记录表里有老玩家、但他们一个都没回来”
    //   这条路径会无限等待：g_bCommandsDisabled 永远为 true → sm 指令全禁、
    //   go_away_from_keyboard 禁用、新玩家不分配、Bot 不补建。
    //   All_round_old_process_check_time 的语义就是“老玩家阵营恢复最多持续多少秒”
    //   （默认 120 秒）；此时 present == 0、g_bOldPhaseSeen 仍为 false，
    //   所以必须在早退之前检查上限。
    // ========================================================================
    if (g_iOldPhaseTicks >= g_iCvars[Cvar_OldProcessCheckTime])
    {
        // ★ 到达 All_round_old_process_check_time 上限 → 立即结束。
        DebugLog("[OldPhase] 已达检查上限 %d 秒（%s，记录表 %d 名，仍有 %d 名未完成），立即结束老玩家处置",
                 g_iCvars[Cvar_OldProcessCheckTime],
                 g_bOldPhaseSeen ? "已有老玩家进服" : "无老玩家进服",
                 g_iOldPlayerTotal, remaining);

        FinishOldPhase();
        return Plugin_Stop;
    }

    if (!g_bOldPhaseSeen)
    {
        if (g_iOldPhaseTicks == 1)
            DebugLog("[OldPhase] 等待老玩家进服（记录表 %d 名，检查上限 %d 秒）",
                     g_iOldPlayerTotal, g_iCvars[Cvar_OldProcessCheckTime]);
        return Plugin_Continue;
    }

    // ---- 兜底：仍处于 pending 的老玩家（未收到 ChangeTeam(0)，或过关等待引擎恢复记录阵营）----
    //
    // 正常路径是 ChangeTeam(0) 钩子 / OnClientPutInServer 排程 → HandleOldPlayerRole。
    // 若引擎不调用 ChangeTeam，或过关场景尚未恢复到记录阵营，HandleOldPlayerRole 会保持/恢复
    // g_bOldPlayerPending=true；这里每轮等待至少 2 秒后重试，直到完成或阶段到达上限。
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!g_bOldPlayerPending[i] || !g_bIsOldPlayer[i])
            continue;

        if (!IsClientConnected(i) || !IsClientInGame(i) || IsFakeClient(i))
        {
            g_bOldPlayerPending[i] = false;
            continue;
        }

        g_iOldPendingTicks[i]++;
        if (g_iOldPendingTicks[i] >= 2)
        {
            DebugLog("[OldPhase] client=%d 检查定时器再次尝试处置（本轮等待 %d 秒；过关场景为等待引擎恢复到记录阵营）",
                     i, g_iOldPendingTicks[i]);
            g_bOldPlayerPending[i] = false;
            HandleOldPlayerRole(i, GetClientTeam(i));
        }
    }

    if (present == 0)
    {
        // 本次检查时"老玩家"数量为 0 → 立即结束
        DebugLog("[OldPhase] 检查时场上已无老玩家（%d 秒），立即结束老玩家处置", g_iOldPhaseTicks);
        FinishOldPhase();
        return Plugin_Stop;
    }

    if (remaining == 0)
    {
        // 全部带"老玩家处理完成"标记 → 立即结束
        DebugLog("[OldPhase] %d 名老玩家已全部处理完成，立即结束老玩家处置", present);
        FinishOldPhase();
        return Plugin_Stop;
    }

    return Plugin_Continue;
}

// ============================================================================
// 老玩家处置模块 —— 单个玩家
//
// 场景由 IsCampaignScenario() 区分：
//   【过关】引擎会依据上一关的过渡信息把玩家放回原位（生还者/闲置者带回自己的
//          角色与 Bot）。插件【绝不主动改阵营】，只核对结果，然后补做"自动闲置"
//          这类引擎不会做的事。
//   【换图】等同于重新进服，引擎不会恢复任何东西，阵营完全由插件决定。
//
// 处置动作表：
//   ┌──────────┬──────────────────────────────┬──────────────────────────────┐
//   │ 记录阵营 │ 过关（先等引擎恢复到位）      │ 换图（压旁观者后重建）        │
//   ├──────────┼──────────────────────────────┼──────────────────────────────┤
//   │ 生还者   │ 阵营==2 → 完成（保留原角色）；│ 改阵营1 → SpawnCheck →       │
//   │          │ 否则一直等到恢复或时间上限    │ 每帧找空闲 bot，找到立即     │
//   │          │                              │ 附属并【自动接管】           │
//   │ 闲置者   │ 不控制阵营；已就位→自动闲置； │ 改阵营1 → SpawnCheck →       │
//   │          │ 未就位→等首次进生还者时闲置   │ 每帧找空闲 bot，找到附属     │
//   │          │                              │ （【不自动接管】）           │
//   │ 旁观者   │ 阵营==1 → 完成               │ 改阵营1 → 完成               │
//   │ 感染者   │ 阵营==3 → 完成               │ 改阵营3 → 完成               │
//   └──────────┴──────────────────────────────┴──────────────────────────────┘
//
// 生还者/闲置者的搜寻一直持续到老玩家恢复阶段结束：
//   结束时仍未找到空闲 Bot → 留在旁观者，并提示 "NoFreeBotSpectator"。
// ============================================================================

/**
 * 老玩家处置入口：可由 ChangeTeam(0) 钩子触发（引擎把玩家置为“未分配”）、
 * OnClientPutInServer 直接排程，或由 Timer_OldPhaseCheck 的 pending 兜底循环重试
 *
 * 过关场景下会先核对"引擎是否已经把玩家恢复到记录阵营"，
 * 没恢复时保持 pending 并退出，由 Timer_OldPhaseCheck 的兜底循环稍后重试。
 *
 * @param actualTeam 处置那一刻的实时阵营（仅用于日志）
 */
void HandleOldPlayerRole(int client, int actualTeam)
{
    if (!client || !IsClientInGame(client) || IsFakeClient(client))
        return;

    // 功能总开关关闭 → 老玩家处置模块整体不工作
    // （双保险：正常情况下 g_bIsOldPlayer 也不会置位）
    if (!IsAutoFactionAllowed())
        return;

    if (HasTag(client, TAG_OLD_PROCESSED))
        return;

    // 该 slot 已有处置流程在跑，不重复启动
    if (g_bOldSearching[client])
        return;

    // 老玩家处置阶段已被超过上限强制结束 → 标记完成即可，不再干预
    if (!IsOldPhaseActive())
    {
        SetTag(client, TAG_OLD_PROCESSED);
        g_bBlockedOnce[client]      = true;
        g_bOldPlayerPending[client] = false;
        DebugLog("[OldPhase] client=%d 处置阶段已结束，直接标记老玩家处理完成", client);
        return;
    }

    g_bOldPlayerPending[client] = false;
    g_iOldPendingTicks[client]  = 0;

    int  recordedTeam           = g_iOldRecordedTeam[client];
    bool isCampaign             = IsCampaignScenario();
    int  teamNow                = GetClientTeam(client);

    DebugLog("[OldPhase] client=%d 开始处置：记录阵营=%d 场景=%s 实时阵营=%d 检查状态=%d",
             client, recordedTeam, isCampaign ? "过关" : "换图", actualTeam, g_iOldPhaseState);

    // 已经拦截过一次自动分配，后续不再让引擎把这名老玩家带走
    g_bBlockedOnce[client] = true;

    // ========================================================================
    // 【过关场景】不主动改阵营，只核对引擎恢复的结果
    //
    // 过关时引擎会依据上一关的过渡信息把玩家放回原位（生还者带回自己的角色、
    // 闲置者带回自己的 Bot）。插件一旦抢在它前面改阵营，就会：
    //   - 把已经在生还者队伍的玩家压到旁观者 → 引擎随后按"新进服"给他配一个新角色
    //     （表现为：玩家变成了另外一个生还者角色）
    //   - 把闲置者的 Bot 关系打断
    //
    // 所以过关场景这里只做一件事：
    //   阵营 == 记录阵营 → 按该阵营继续处置（生还者直接完成 / 闲置者自动闲置…）
    //   阵营 != 记录阵营 → 保持 pending 退出，交给 Timer_OldPhaseCheck 的兜底循环稍后重试
    //                     （一直没恢复就等满 All_round_old_process_check_time 上限）
    //
    // 换图场景不受影响：玩家本来就被钩子压到旁观者，恢复动作全由插件负责。
    // ========================================================================
    if (isCampaign)
    {
        // 过关 · 闲置者不参与"阵营核对"：他的目标是"生还者队伍 + 附属到自己的 Bot"，
        // 引擎恢复过程中队伍值可能是 0/1/2 的任意一拍，无法用"等于记录阵营"来判断。
        // 这里直接交给 TEAM_IDLE 分支处理（它自己会判断当前是否已就位）。
        if (recordedTeam != TEAM_IDLE && teamNow != recordedTeam)
        {
            // 保持 pending，让 Timer_OldPhaseCheck 的兜底循环稍后重试；
            // 若这里直接退出且 pending=false，引擎之后一直没恢复时该玩家将不再被核对。
            g_bOldPlayerPending[client] = true;
            DebugLog("[OldPhase] client=%d 过关：引擎尚未把他恢复到记录阵营（当前=%d 记录=%d），先不干预，等检查定时器重试",
                     client, teamNow, recordedTeam);
            return;
        }

        // 阵营已就位 → 直接走下面的分派（不再压旁观者）
        HandleOldPlayerByRecordedTeam(client, recordedTeam, isCampaign);
        return;
    }
    // ========================================================================
    // 【换图场景】统一第一步：先把阵营清成旁观者，再由插件决定最终阵营。
    // 这样"生还者/感染者"的处置动作可以完全一致地写，不必区分原阵营，
    // 也避免引擎在此期间自行把玩家塞进生还者。
    // （传进来的 ChangeTeam(0) 已经被钩子改成 1，这里只是兜底确认。）
    // ========================================================================
    if (teamNow != TEAM_SPECTATOR)
    {
        g_bAutoTeamChange[client] = true;
        ChangeClientTeam(client, TEAM_SPECTATOR);
        g_bAutoTeamChange[client] = false;
    }

    HandleOldPlayerByRecordedTeam(client, recordedTeam, isCampaign);
}

/**
 * 按"上一关记录的阵营"执行老玩家恢复动作
 *
 * 【过关场景前置条件】记录阵营非闲置者时，调用方已确认玩家当前阵营 == 记录阵营；
 *   记录阵营为 TEAM_IDLE 时例外：不要求当前队伍等于 4，由 TEAM_IDLE 分支自行判断恢复状态。
 *   本函数不会主动纠正阵营（见 HandleOldPlayerRole 的说明）。
 * 【换图场景前置条件】调用方已经把玩家压到旁观者。
 *
 * @param client       目标玩家
 * @param recordedTeam 上一关记录的阵营（1/2/3/4）
 * @param isCampaign   true=过关，false=换图
 */
void HandleOldPlayerByRecordedTeam(int client, int recordedTeam, bool isCampaign)
{
    switch (recordedTeam)
    {
        case TEAM_SURVIVOR:
        {
            // 【过关老玩家处置阶段不主动创建 Bot】
            //
            // 过关时引擎会依据上一关的过渡信息，自己为每名老玩家恢复属于他的那台 Bot。
            // 插件若抢在引擎之前创建，引擎随后仍会按它自己的过渡数据再建一批，
            // 结果就是生还者数量被顶破上限（实测：插件先补到 3，引擎恢复后变成 5，
            // 超过上限 4），随后又被 SpawnCheck 的踢出循环清掉 ——
            // 表现为"凭空多出一台 Bot，紧接着又被插件删掉"。
            //
            // 现在由 EnsureFreeSurvivorBot 内部统一判断：
            //   - PrepRestoreBots()（引擎正在恢复过渡 Bot）；
            //   - IsCampaignScenario() && g_iOldPhaseState != OLD_PHASE_OFF（过关老玩家处置阶段）。
            // 调用处不再按场景永久跳过创建：处置结束后的 sm_join/新玩家分配仍可补建。
            //
            // 换图场景：引擎不会恢复任何东西，阵营完全由插件决定，需要 SpawnCheck 补齐。
            if (!isCampaign)
                SpawnCheck();

            if (isCampaign && GetClientTeam(client) == TEAM_SURVIVOR)
            {
                // 过关：玩家带着角色进来，通常已经是生还者
                FinishOldPlayer(client, TEAM_SURVIVOR);
                return;
            }

            StartOldPlayerBotSearch(client, OLD_MODE_SURVIVOR);
            return;
        }
        case TEAM_IDLE:
        {
            if (isCampaign)
            {
                // ============================================================
                // 过关 · 闲置者：不控制阵营，交由原生引擎自己处理
                //
                // 引擎会依据上一关的过渡信息把他恢复成"闲置者"（生还者队伍 +
                // 附属到他那台 Bot）。插件一旦插手改阵营，就会把这个恢复过程打乱，
                // 所以这里不动他的阵营，只负责"自动闲置"这一步。
                //
                // 【关键】引擎恢复得可能比本函数更早：
                //   日志实测 owner 是 0 -> 2 之后插件才开始处置（因为 0 -> 2 事件
                //   那时 g_iOldMode 还没置位，Event_PlayerTeam 那一拍抓不到）。
                //   所以必须在这里补一次"当前已经在生还者队伍"的判断，
                //   否则就会漏掉自动闲置（表现为：玩家进了生还者却一直是生还者）。
                //
                // 两条路互补，先到先算：
                //   ① 本函数执行时他已经在生还者队伍 → 立即自动闲置
                //   ② 还没进（引擎稍后才恢复）→ 置 OLD_MODE_IDLE，
                //      等 Event_PlayerTeam 首次 非生还者 → 生还者 的那一刻自动闲置
                //
                // 如果他一直没进生还者，也不会卡住：本条已标记完成，
                // 整个处置阶段到 All_round_old_process_check_time 上限就结束。
                // ============================================================
                bool alreadySurvivor = (GetClientTeam(client) == TEAM_SURVIVOR);

                // 先完成处置并打标；若玩家尚未回到生还者，FinishOldPlayer 会把 g_iOldMode
                // 清成 NONE，因此必须在它之后再置 OLD_MODE_IDLE，供 Event_PlayerTeam 消费。
                FinishOldPlayer(client, TEAM_IDLE);

                if (alreadySurvivor)
                {
                    DebugLog("[OldPhase] client=%d 过关·闲置者：引擎已把他恢复到生还者队伍，插件立即为其自动闲置",
                             client);
                    ForceGoAwayFromKeyboard(client);
                }
                else
                {
                    g_iOldMode[client] = OLD_MODE_IDLE;
                    DebugLog("[OldPhase] client=%d 过关·闲置者：不控制其阵营，等引擎恢复；首次进入生还者时（Event_PlayerTeam）由插件自动闲置",
                             client);
                }
                return;
            }

            // 换图：先 SpawnCheck，再每帧搜寻空闲 Bot 附属（不自动接管；持续到恢复阶段结束）
            SpawnCheck();
            StartOldPlayerBotSearch(client, OLD_MODE_IDLE);
            return;
        }
        case TEAM_SPECTATOR:
        {
            FinishOldPlayer(client, TEAM_SPECTATOR);
            return;
        }
        case TEAM_INFECTED:
        {
            g_bAutoTeamChange[client] = true;
            ChangeClientTeam(client, TEAM_INFECTED);
            g_bAutoTeamChange[client] = false;
            FinishOldPlayer(client, TEAM_INFECTED);
            return;
        }
        default:
        {
            // 记录表里查不到（插件重载等）→ 不干预，直接标记完成，避免卡住整个阶段
            FinishOldPlayer(client, TEAM_SPECTATOR);
            return;
        }
    }
}

/**
 * 启动老玩家寻找空闲 Bot 的处置流程（每帧推进，持续到恢复阶段结束）
 * @param mode OLD_MODE_SURVIVOR（找到立即附属并自动接管）
 *             OLD_MODE_IDLE（找到立即附属，不自动接管）
 */
void StartOldPlayerBotSearch(int client, int mode)
{
    if (!client || !IsClientInGame(client) || IsFakeClient(client))
        return;

    g_iOldMode[client]     = mode;
    g_iPendingBot[client]  = 0;

    DebugLog("[OldPhase] client=%d 开始搜寻空闲 Bot（方式=%s，持续到恢复阶段结束）",
             client, mode == OLD_MODE_SURVIVOR ? "生还者-自动接管" : "闲置者-不自动接管");

    // 先立即找一次；未找到则交给 OnGameFrame 每帧推进
    if (TryOldPlayerBotSearch(client))
        return;

    // 每帧驱动：置标志即可，由 OnGameFrame → OldPlayerSearchStep 推进
    g_bOldSearching[client] = true;
}

/**
 * 老玩家处置：寻找空闲 Bot 的每帧推进（由 OnGameFrame 调用）
 * 接管延迟 ≤1 帧。
 */
void OldPlayerSearchStep(int client)
{
    if (!g_bOldSearching[client])
        return;

    if (TryOldPlayerBotSearch(client))
        g_bOldSearching[client] = false;
}

/**
 * 尝试为老玩家寻找并附属一个空闲生还者 Bot
 * @return true=本次已结束处置（找到并附属，或已由其它路径完成）；false=继续搜寻/等待
 */
bool TryOldPlayerBotSearch(int client)
{
    if (HasTag(client, TAG_OLD_PROCESSED))
        return true;

    // ---- 本拍执行上一拍锁定的 Bot（延迟附属的落地） ----
    if (g_iPendingBot[client] != 0)
    {
        int bot               = g_iPendingBot[client];
        g_iPendingBot[client] = 0;

        if (IsFreeSurvivorBot(bot))
        {
            AttachOldPlayerToBot(client, bot);
            return true;
        }
        // 期间 Bot 失效 → 退回正常查找
    }

    int bot = FindFreeSurvivorBot();
    if (!bot)
    {
        // 场上没有空闲 Bot：
        //   - 换图场景：EnsureFreeSurvivorBot 会主动补建一个（这是允许的）；
        //   - 过关场景的老玩家处置阶段：EnsureFreeSurvivorBot 内部会跳过创建
        //     （等待引擎按上一关过渡信息恢复）；处置结束后的新玩家分配/sm_join
        //     才允许补建。
        //   这里不再调用 SpawnCheck，避免老玩家处置阶段一次补满多个 Bot。
        int ensureResult = EnsureFreeSurvivorBot(client);
        bot              = FindFreeSurvivorBot();

        if (!bot)
        {
            // 老玩家搜寻持续到整个恢复阶段结束，由阶段收尾 / check_time 上限统一停止。
            return false;
        }

        // 刚补建出来的 Bot 需要一拍时间让引擎/客户端同步
        if (ensureResult == BOT_ENSURE_SPAWNED)
        {
            g_iPendingBot[client] = bot;
            DebugLog("[OldPhase] client=%d 补建并锁定空闲 Bot=%d，下一拍附属", client, bot);
            return false;
        }
    }

    // 引擎把刚进服的玩家先置为队伍 0（未分配），此时附属不会生效 → 先设为旁观者，下一拍再附属
    if (GetClientTeam(client) == 0)
    {
        g_iPendingBot[client]     = bot;

        g_bAutoTeamChange[client] = true;
        ChangeClientTeam(client, TEAM_SPECTATOR);
        g_bAutoTeamChange[client] = false;

        DebugLog("[OldPhase] client=%d 阵营=0（引擎尚未分配），已设为旁观者，锁定 Bot=%d 下一拍附属", client, bot);
        return false;
    }

    AttachOldPlayerToBot(client, bot);
    return true;
}

/**
 * 把老玩家附属到空闲 Bot，并按处置方式决定是否自动接管
 *   生还者：附属后【自动接管】，玩家立即成为生还者
 *   闲置者：只附属，【不自动接管】，玩家保持闲置（按左键可接管）
 */
void AttachOldPlayerToBot(int client, int bot)
{
    L4D_SetHumanSpec(bot, client);
    SetPlayerObserverMode(client, OBSERVER_MODE_CHASE);
    SetEntPropEnt(client, Prop_Send, "m_hObserverTarget", bot);

    if (g_iOldMode[client] == OLD_MODE_IDLE)
    {
        // ★ 尝试发送原版"按住左键以扮演 XXX"提示（客户端事件 takeover_survivor_bar）
        TrySendTakeoverPrompt(client);

        // 闲置者：不自动接管，交给玩家自己按左键
        // 黑底提示只显示一次；持续引导交给原版 VGUIMenu(takeover_survivor_bar) 提示

        TPrintHint(client, "AutoIdleRestore");

        DebugLog("[OldPhase] client=%d 已附属 Bot=%d（闲置者·不自动接管），等待玩家自行接管", client, bot);

        // 换图场景到此即为处理完成；处置结果按"闲置者"记录（附属成功后玩家即为 TEAM_IDLE）。
        FinishOldPlayer(client, TEAM_IDLE);
        return;
    }

    // 生还者：自动接管
    L4D_TakeOverBot(client);
    FinishOldPlayer(client, TEAM_SURVIVOR);
    DebugLog("[OldPhase] client=%d 已附属 Bot=%d 并自动接管（生还者）", client, bot);
}

/**
 * 解除场上"闲置中间态"生还者 Bot 的旁观绑定，把它们变回空闲 Bot
 *
 * ============================================================================
 * 【为什么必须做这一步】
 *   过关节奏下，引擎会为每名"上一关是生还者/闲置者"的玩家保留一台生还者 Bot，
 *   并在该 Bot 上写入 m_humanSpectatorUserID —— 记着"这台 Bot 属于哪个 UserID
 *   的玩家"。在玩家真正连进来之前，它表现为一台"被闲置玩家附身旁观"的 Bot。
 *
 *   这就是所谓的【中间态 Bot】。它是引擎按过渡信息恢复出来的，不是插件创建的。
 *
 *   危险在于：如果插件的后续流程（新玩家处置模块）对这名慢玩家执行
 *   ChangeClientTeam 之类的操作，【这台中间态 Bot 会直接消失】——
 *   玩家再也回不到属于自己的角色和装备上。
 *
 *   所以恢复阶段结束时，必须主动把这个中间态解除掉：
 *   清掉 Bot 上的 m_humanSpectatorUserID，让它退回"无主"状态，
 *   之后任何人（包括那名迟到的老玩家）都能正常接管它，Bot 不会消失。
 *
 * 【判据】与 GetIdlePlayerOfBot 完全一致：读 m_humanSpectatorUserID，
 *   经 GetClientOfUserId 换算后非 0 即表示"有闲置玩家附属着它"。
 *   写 0 表示无附属（GetClientOfUserId(0) == 0）。
 *
 * 【只释放"已失去老玩家身份"的 Bot —— 必须的收敛条件】
 *   不能无差别清掉所有带 m_humanSpectatorUserID 的 Bot：
 *   那些【仍被视为老玩家的玩家】，其 Bot 正是插件自动闲置机制要用的
 *   （见 GetBotOfIdlePlayer / ForceGoAwayFromKeyboard / SetHumanSpec）。
 *   一旦把他们的绑定也解掉：
 *     - GetBotOfIdlePlayer 返回 0 → GetEffectiveFaction 不再是 TEAM_IDLE
 *     - 该闲置者被当成普通旁观者，自动闲置与接管面板都会失效
 *   玩家已不在服务器时，引擎会自行复位绑定，插件直接跳过；
 *   只有"仍在线、但已失去老玩家身份（超时/放弃等待）"的绑定需要插件主动解除，
 *   解除后 Bot 作为普通空闲生还者保留，不再属于引擎恢复流程。
 * ============================================================================
 */
void ReleaseIdleSpectatorBots()
{
    int released = 0;

    for (int i = 1; i <= MaxClients; i++)
    {
        // 只处理生还者 Bot
        if (!IsClientInGame(i) || !IsFakeClient(i))
            continue;
        if (GetClientTeam(i) != TEAM_SURVIVOR)
            continue;

        // 无此网络属性 → 不是 SurvivorBot，跳过
        if (!HasEntProp(i, Prop_Send, "m_humanSpectatorUserID"))
            continue;

        // 附属者 UserID：0 表示这台 Bot 本来就没有被闲置玩家绑定
        int idleUserId = GetEntProp(i, Prop_Send, "m_humanSpectatorUserID");
        if (idleUserId == 0)
            continue;

        // ====================================================================
        // 【只保护"仍是老玩家"的人，其余一律解除绑定】
        //
        // 背景（实测结论）：
        //   一台带 m_humanSpectatorUserID 的"中间态 Bot"，其归属关系由引擎建立。
        //   若对应玩家随后触发 CCSPlayer::ChangeTeam 并被本插件拦成旁观者，
        //   引擎会把这台 Bot 直接删除 —— 玩家再也拿不回自己的角色与装备。
        //   （实测：改为无条件解除绑定后，Bot 不再被删。）
        //
        // 因此：
        //   - 已【被清除老玩家标记】的玩家 → 必须提前解除绑定。
        //     这样留下的就是"没有归属的普通 Bot"，即便被拦也不会被引擎连带删除。
        //   - 仍带【老玩家标记】的玩家 → 必须保留绑定。
        //     他还在处置流程里、随时可能进服接管这台 Bot；提前解除会让引擎的恢复
        //     流程失去目标，正是最初"幽灵实体 + 装备丢失"的成因。
        //
        // 判据用 g_bIsOldPlayer 而不是 IsClientConnected：
        //   这里要区分的是"身份是否还有效"，而非"人是否还在线"。
        //   被清除标记的玩家仍在连接状态，用在线判断会把他错误地保护起来。
        // ====================================================================
        int idleClient = GetClientOfUserId(idleUserId);

        // ---------- ① 玩家已不在服务器 → 交给引擎自行清理 ----------
        //
        // 引擎每帧在 SurvivorBot::PhysicsSimulate 里做：
        //     p = UTIL_PlayerByUserId(m_humanSpectatorUserID);
        //     if (p == nullptr || p->IsBot())
        //     {
        //         if (m_bTransitioningPlaceholder && engine->IsPlayerConnected(userid))
        //             return;                              // 还在连接，保持绑定
        //         RemoveTransitioningPlayerRecord(userid); // 已不在 → 清过渡记录
        //         SurvivorBot::ResetHumanSpectator(this);  // 解除绑定
        //     }
        // 也就是说：人真的走了的时候，引擎自己就会把这台 Bot 复位成普通空闲 Bot。
        // 插件在这里重复调用 ResetHumanSpectator 是多余动作，还可能抢先于引擎，
        // 留下"半绑定"状态。这里直接跳过即可。
        if (idleClient == 0 || idleClient > MaxClients || !IsClientConnected(idleClient))
        {
            DebugLog("[OldPhase] Bot=%d 原属 userId=%d 已不在服务器，交给引擎自行清理（插件不介入）",
                     i, idleUserId);
            continue;
        }

        // ---------- ② 玩家仍在连接、且仍被视为老玩家 → 保留绑定 ----------
        //   他人到了之后由引擎完成接管；提前解除会让引擎的恢复流程失去目标。
        if (g_bIsOldPlayer[idleClient])
        {
            DebugLog("[OldPhase] Bot=%d 保留旁观绑定：其主 client=%d 仍是老玩家，等待他进服接管",
                     i, idleClient);
            continue;
        }

        // ---------- ③ 玩家仍在连接、但已被放弃等待 → 用引擎官方函数解除绑定 ----------

        // 解除绑定：交给引擎自带的复位函数，
        //   它会连带回收"闲置者代理实体"，不会留下幽灵实体。
        if (g_hSDK_SurvivorBot_ResetHumanSpectator != null)
        {
            SDKCall(g_hSDK_SurvivorBot_ResetHumanSpectator, i);
        }
        else
        {
            // 兜底：SDKCall 不可用时退回属性写法。
            //   注意这会留下代理实体（见 gamedata 里 SurvivorBot::ResetHumanSpectator 的说明），
            //   正常情况下不应走到这里。
            SetEntProp(i, Prop_Send, "m_humanSpectatorUserID", 0);
            LogError("[OldPhase] SurvivorBot::ResetHumanSpectator 不可用，Bot=%d 退回属性写法，可能残留代理实体", i);
        }

        released++;
        DebugLog("[OldPhase] Bot=%d 原属 UserID=%d（其主已失去老玩家身份），已解除旁观绑定",
                 i, idleUserId);
    }

    if (released > 0)
        DebugLog("[OldPhase] 共解除 %d 台 Bot 的旁观绑定", released);
}

/**
 * 老玩家处置收尾（唯一出口）
 * 处置结束一律带上"老玩家处理完成"标记，之后不再被新玩家处置模块处理
 * @param fate 最终实际被放到的阵营
 */
void FinishOldPlayer(int client, int fate)
{
    if (client < 1 || client > MaxClients)
        return;

    // 只置空标记，避免残留的搜寻状态。
    g_bOldSearching[client]     = false;
    g_iPendingBot[client]       = 0;
    g_iOldMode[client]          = OLD_MODE_NONE;
    g_bOldPlayerPending[client] = false;
    g_iOldPendingTicks[client]  = 0;

    // 老玩家后续的一切阵营变更都由自己决定，不再被引擎自动分配带走
    g_bBlockedOnce[client]      = true;

    SetTag(client, TAG_OLD_PROCESSED);

    DebugLog("[OldPhase] client=%d 老玩家处理完成（最终阵营=%d，剩余未完成=%d）",
             client, fate, CountOldPlayers(false));
}

// ============================================================================
// 统一的 sm 指令拦截器（老玩家处置阶段禁用）
// 注意：FakeClientCommand 在某些 SourceMod 版本中同样会经过指令监听器，
//       因此插件自己强制执行的 go_away_from_keyboard 必须在此放行，
//       否则闲置者老玩家会卡在生还者状态，无法恢复闲置。
// ============================================================================
public Action OnBlockSmCommand(int client, const char[] command, int argc)
{
    // 插件主动放行（Timer_ForceGoAwayFromKeyboard）
    if (client > 0 && client <= MaxClients && g_bForcingGoAway[client])
        return Plugin_Continue;

    if (g_bCommandsDisabled)
    {
        if (client > 0 && IsClientInGame(client))
            TPrintHint(client, "Restoring");
        return Plugin_Handled;
    }
    return Plugin_Continue;
}

/**
 * 清理未在服务器连接列表中的老玩家记录
 *
 * ============================================================================
 * 【最高原则 · 过关场景下，引擎正在恢复的人，插件绝不能去动】
 *
 *   引擎在过关时会依据上一关的过渡信息，把每名老玩家放回“属于他的那台 Bot”
 *   （生还者带回自己的角色，闲置者带回自己的 Bot）。插件一旦插手——无论是改阵营、
 *   拆散 Bot 关系、提前清除老玩家标记，还是清空记录表——他都会脱离这条恢复轨道，
 *   被当成“新玩家”重新分配，结果是：
 *     - 原本属于他的 Bot 被废弃（例如被 SpawnCheck 当作多余 Bot 踢掉，装备一同销毁）
 *     - 他被塞到另一台 Bot 上，装备丢失、角色错乱
 *
 *   正确处理：把老玩家身份与记录完整保留到他真正进服为止，期间不主动改动。
 *
 *   落地要点：
 *     - 判断“老玩家还在不在”必须用 IsClientConnected，不能用 IsClientInGame：
 *       本服务器 director_unfreeze_time / director_transition_timeout 均为 0，
 *       地图载入完成即放行，慢玩家此时可能尚未建立连接，用后者会误判离线并清除记录。
 *     - 处置阶段宁可等到 All_round_old_process_check_time 上限（默认 120 秒），
 *       也不要提前结束：多等只是晚一点自由活动，提前结束则可能造成永久性损失。
 *     - 不要为了“看起来更快”主动改阵营或重建 Bot —— 引擎恢复得更准。
 * ============================================================================
 */
void RemoveOfflineOldPlayers()
{
    if (g_hOldPlayerTeams == null || g_hOldPlayerTeams.Size == 0)
        return;

    // 收集所有"仍与本服务器保持连接"的玩家标识符
    // 【必须用 IsClientConnected，不能用 IsClientInGame】
    //   本服务器 director_unfreeze_time / director_transition_timeout 均为 0，
    //   连接较慢的玩家在地图载入完成时可能还没出现在连接列表中、更谈不上进入游戏。
    //   若按 IsClientInGame 判定"在线"，这类玩家会被当成"已离线"而删掉记录，
    //   他进服后 GetRecordedTeam 查不到 → 不被认作老玩家 → 走新玩家流程
    //   → 人数统计错位 → 踢 Bot 并销毁其装备。
    StringMap onlineIdentifiers = new StringMap();
    char      identifier[64];
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientConnected(i) || IsFakeClient(i))
            continue;

        if (GetPlayerIdentifier(i, identifier, sizeof(identifier)))
            onlineIdentifiers.SetValue(identifier, true);
    }

    // 遍历记录表，移除不在在线玩家列表中的记录
    StringMapSnapshot snapshot = g_hOldPlayerTeams.Snapshot();
    int               keyCount = snapshot.Length;
    char              key[64];
    int               value;

    for (int i = 0; i < keyCount; i++)
    {
        snapshot.GetKey(i, key, sizeof(key));
        g_hOldPlayerTeams.GetValue(key, value);

        bool isOnline;
        if (!onlineIdentifiers.GetValue(key, isOnline))
        {
            // 玩家已离线，移除记录
            g_hOldPlayerTeams.Remove(key);
        }
    }

    delete snapshot;
    delete onlineIdentifiers;
}

// ============================================================================
// 延迟执行 go_away_from_keyboard（闲置者恢复时使用）
//
// 为什么不能只用 FakeClientCommand：
//   FakeClientCommand 会把命令投递给所有 AddCommandListener 监听器。
//   本插件自身的监听器可以用 g_bForcingGoAway 放行，但**其他插件**的监听器无法绕过：
//     - l4d2_no_away.sp        : return Plugin_Handled（直接吞掉）
//     - All_round_go_away.sp   : 命中 All_round_goafk_interval（默认 0.1 秒）限流时 return Plugin_Stop
//   只要服务器装了这类插件，命令就会被拦截，插件永远无法把老玩家恢复成闲置者。
//
// 因此优先使用 Left4DHooks 的 L4D_GoAwayFromKeyboard native：
//   它直接 SDKCall CTerrorPlayer::GoAwayFromKeyboard，完全跳过命令分发链，
//   同时对玩家手动输入该命令不做任何放行（玩家的命令依然被正常拦截）。
//
// 另外本函数需要穿过自己的两道拦截，均通过 g_bForcingGoAway[client] 放行：
//   1) AddCommandListener(OnBlockSmCommand, "go_away_from_keyboard")（仅回退路径会走到）
//   2) DHook: CTerrorPlayer::GoAwayFromKeyboard 的 Pre 钩子（MRES_Supercede）
// ============================================================================
public Action Timer_ForceGoAwayFromKeyboard(Handle timer, int userid)
{
    int client = GetClientOfUserId(userid);
    if (client == 0 || !IsClientInGame(client) || IsFakeClient(client))
        return Plugin_Stop;

    if (g_bNeedGoAway[client])
    {
        g_bNeedGoAway[client]    = false;

        // 先清理可能残留的 GoAway 放行标志，避免上一次调用异常中断后影响本次判断
        g_bGoAwayInProgress      = false;
        g_bForcingGoAway[client] = true;

        if (g_bHasGoAwayNative)
        {
            // 推荐路径：直接调用游戏函数，不受任何插件指令监听器影响
            //
            // 【必须】先向 [L4D2] Block Auto Idle 申请放行一次。
            //   那个插件会在 CTerrorPlayer::GoAwayFromKeyboard 的入口拦截一切
            //   "非玩家主动"的闲置。本路径走 L4D_GoAwayFromKeyboard native，
            //   直接 SDKCall 游戏函数、不经过命令分发，所以那边的
            //   go_away_from_keyboard 监听器收不到任何信号 ——
            //   不申请放行的话，闲置者老玩家的阵营恢复、以及复活后的自动闲置
            //   都会被它拦掉。
            //
            //   未安装该插件时 native 不存在，GetFeatureStatus 返回不可用，直接跳过。
            //
            //   【诊断】通过 DebugLog 记录是否成功向 BlockAutoIdle 申请放行，
            //   以及本次走的是 native 还是命令回退路径；排查时把
            //   All_round_debug_log 设为 1 即可在服务器控制台看到。
            FeatureStatus fs       = GetFeatureStatus(FeatureType_Native, "BlockAutoIdle_AllowOnce");
            bool          bGranted = (fs == FeatureStatus_Available);

            if (bGranted)
                BlockAutoIdle_AllowOnce(client);

            DebugLog("[ForceGoAway] client=%d 调用 L4D_GoAwayFromKeyboard（AllowOnce=%s）",
                     client, bGranted ? "已申请" : "未申请");

            L4D_GoAwayFromKeyboard(client);
        }
        else
        {
            // 回退路径：老版本 Left4DHooks 没有该 native 时使用命令方式
            // （此时若服务器装了 l4d2_no_away / All_round_go_away，仍可能被其拦截）
            DebugLog("[ForceGoAway] client=%d 无 L4D_GoAwayFromKeyboard native，回退命令方式", client);
            FakeClientCommand(client, "go_away_from_keyboard");
        }

        // 复位：无论是否成功，标志都必须清掉，避免恢复阶段对该玩家长期放行
        g_bForcingGoAway[client] = false;
    }

    return Plugin_Stop;
}
