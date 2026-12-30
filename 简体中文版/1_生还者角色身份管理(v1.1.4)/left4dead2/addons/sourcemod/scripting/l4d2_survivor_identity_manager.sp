#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>
#include <dhooks>
#include <left4dhooks>
#include <l4d2_survivor_set>

// ============================================================================
//  生还者身份保持（出生期注入）
//
//  【语义】
//    1. 玩家闲置（离开生还者阵营）→ 新创建的 bot 继承【该玩家】的身份
//    2. 玩家接管 bot → 该玩家继承【被接管 bot】的身份
//    3. 引擎已经设置正确时不改角色/模型，但会同步 Bot 名字
//
//  【为什么必须"出生期"处理】
//    生还者的动画状态 CTerrorPlayerAnimState 是在实体构造函数里按
//    "出生时那一具模型"建立的，永远不会重建
//    （CreateTerrorPlayerAnimState 的唯一调用者就是构造函数）。
//    因此过去所有"实体存活后用 SetProp+SetEntityModel 纠正身份"的做法，
//    都会让动画状态与模型脱钩，表现为该实体【所有动画消失】。
//
//    本插件改为在【出生流程内部】把角色与模型都定正确：
//        ReplaceWithBot / TakeOverBot (Pre) → 记录目标身份
//        SetCharacter                 (Pre) → 注入角色
//        SetCharacter                 (Post)→ 补标准模型并同步 Bot 名字
//    这样动画状态从建立起就与模型匹配，身份保住了，动画也正常。
//
//  【模型记录语义（一次性）】
//    ① 玩家接管 Bot      → 记录被接管 Bot 的模型 → 注入给该玩家 → 交接结束即删除
//    ② 玩家离开生还者阵营 → 记录玩家的模型       → 注入给承接 Bot → 交接结束即删除
//    记录在交接/出生结束时由 PopCtx 清理；未走到 PopCtx 的路径（如除颤器）
//    由 PENDING_SAFE_TICKS（帧）安全窗口兜底清理，不会污染之后新建的生还者。
//
//  【作用域绑定】
//    不使用任何"有效期/时间窗口"。ReplaceWithBot / TakeOverBot 内部会
//    同步完成 bot 的创建与出生（实测调用顺序：
//        ReplaceWithBot -> SurvivorReplacement::Restore
//          -> HandleCommand_JoinTeam -> ChangeTeam(2) -> SurvivorBot::Spawn
//          -> CTerrorPlayer::Spawn -> CCSPlayer::Spawn -> SetCharacter）
//    所以用 Pre 压栈、Post 出栈即可精确对应"这一次替换"，
//    多人同时闲置/接管也不会互相污染。
//
//  【关键约束】
//    调用 SetEntityModel 前必须 PrecacheModel，否则 UTIL_SetModel 会
//    Error() -> Sys_Error -> 服务器崩溃。
// ============================================================================

#define CHAR_COUNT         8
#define CTX_MAX            16

// 待注入模型的安全窗口（帧）：仅用于"记录没被任何出生消费"时的泄漏兜底。
// 正常路径由 PopCtx（交接结束）清理，所以这里给足时间，兼容多次 SetCharacter。
#define PENDING_SAFE_TICKS 132    // 安全窗口（帧，≈2~4 秒，取决于 tickrate）

// jointeam3 记录的寿命（帧）：引擎在 1 帧内就会完成整个处理
#define SAVED_VALID_TICKS  1

// 作用域类型
enum
{
    CTX_BOT_ONLY    = 0,    // 只注入新建的 bot（闲置替换）
    CTX_SOURCE_ONLY = 1,    // 只注入发起者（玩家接管）
    CTX_NONE        = 2     // 不注入
};

static const char g_sCharModels[CHAR_COUNT][] = {
    "models/survivors/survivor_gambler.mdl",
    "models/survivors/survivor_producer.mdl",
    "models/survivors/survivor_coach.mdl",
    "models/survivors/survivor_mechanic.mdl",
    "models/survivors/survivor_namvet.mdl",
    "models/survivors/survivor_teenangst.mdl",
    "models/survivors/survivor_biker.mdl",
    "models/survivors/survivor_manager.mdl"
};

// L4D1 角色的轻量模型（survivor_*_light.mdl）；不是自定义模型，识别/保留但不当成自定义学习。
static const char g_sLightModels[CHAR_COUNT][] = {
    "",
    "",
    "",
    "",
    "models/survivors/survivor_namvet_light.mdl",
    "models/survivors/survivor_teenangst_light.mdl",
    "models/survivors/survivor_biker_light.mdl",
    "models/survivors/survivor_manager_light.mdl"
};

// Detour 句柄
Handle            g_hDH_SetCharacterPre      = null;
Handle            g_hDH_SetCharacterPost     = null;
Handle            g_hDH_ReplaceWithBot       = null;
Handle            g_hDH_ChangeTeam            = null;    // Windows 内联 ReplaceWithBot
Handle            g_hDH_CCSChangeTeam         = null;    // CCSPlayer::ChangeTeam，所有队伍变更的入口
Handle            g_hDH_TakeOverBot          = null;
Handle            g_hDH_HandleJoinTeam       = null;    // 引擎真正处理 jointeam 的函数（Pre 记录/注入，Post 收尾）
Handle            g_hDH_TransitionStart      = null;    // CreateInfoTransitioningPlayers
Handle            g_hDH_TransitionEnd        = null;    // FillRemainingSurvivorTeamSlotsWithBots
Handle            g_hDH_TransitionRestore    = null;    // RestoreTransitionedSurvivorBots
Handle            g_hDH_ChangeLevelNow       = null;    // InfoChangelevel::ChangeLevelNow
Handle            g_hDH_InputRescue          = null;    // CSurvivorRescue::InputRescue
Handle            g_hDH_RoundRespawn         = null;    // CTerrorPlayer::RoundRespawn
Handle            g_hDH_SaveDataRestore      = null;    // PlayerSaveData::Restore
Handle            g_hSDK_KeyValues_GetInt    = null;
Handle            g_hSDK_KeyValues_GetString = null;
bool              g_bSaveDataRestore[MAXPLAYERS + 1];
bool              g_bPtrHandoff[MAXPLAYERS + 1];
int               g_iPtrHandoffChar[MAXPLAYERS + 1] = { -1, ... };
char              g_sPtrHandoffModel[MAXPLAYERS + 1][128];
char              g_sRestoreModel[MAXPLAYERS + 1][128];   // PlayerSaveData 存档里的 ModelName
int               g_iRestoreDisplay[MAXPLAYERS + 1] = { -1, ... };
Handle            g_hSDK_GetRescueSurvivor      = null;    // CSurvivorRescue::GetSurvivor
int               g_iRescueTarget               = 0;
int               g_iRescueChar[MAXPLAYERS + 1] = { -1, ... };
char              g_sRescueModel[MAXPLAYERS + 1][128];
int               g_iRoundRespawnChar[MAXPLAYERS + 1] = { -1, ... };
char              g_sRoundRespawnModel[MAXPLAYERS + 1][128];
bool              g_bInputRescue         = false;
bool              g_bInRoundRespawn      = false;
Handle            g_hDH_OnRevivedByDefib = null;    // OnRevivedByDefibrillator

// ConVars
ConVar            g_cvEnabled;
ConVar            g_cvDebug;

// ---- 角色索引池 ----
//   有效索引池统一由 l4d2_survivor_set_manager 的 native 提供；
//   mission 原始 survivor_set 仅用于 l4d1_home 规则和日志，本地按地图缓存。
//   注意：本插件不依赖 l4d2_survivor_identity_setleast。
Handle            g_hSDK_GetMissionInfo = null;
int               g_iMissionSetCache   = 0;    // 0=未读取；1=一代；2=二代。换图时清空

bool              g_bInTransition       = false;
bool              g_bPendingTransition  = false;
bool              g_bTransitionCompleted = false;
bool              g_bReviveSkip[MAXPLAYERS + 1];
Address           g_pDirector           = Address_Null;
Handle            g_hSDK_IsInTransition = null;

// "待注入模型不可用"日志节流
float             g_fPendingWarnAt[MAXPLAYERS + 1];

// 作用域栈
int               g_iCtxChar[CTX_MAX];
int               g_iCtxSource[CTX_MAX];
int               g_iCtxKind[CTX_MAX];
int               g_iCtxDepth = 0;

// 每个实体是否需要在出生期补一次模型
bool              g_bNeedModel[MAXPLAYERS + 1];
bool              g_bInModelSet                = false;

int               g_iInjectTotal               = 0;

// 玩家使用 jointeam 3 时记录的身份（-1 表示没有记录）。
// 只用于本次 HandleCommand_JoinTeam 调用内的角色创建；Post 收尾时立即清除，
// 防止同帧后续的接管/加入生还者操作误用旧身份。
int               g_iSavedChar[MAXPLAYERS + 1] = { -1, ... };
bool              g_bBotNameSyncQueued[MAXPLAYERS + 1];   // Bot 名字延后同步（每帧合并多次 SetCharacter）

// 同上，记录当时的真实模型（空串 = 没记录）
char              g_sSavedModel[MAXPLAYERS + 1][128];

// 记录时刻（服务器帧号）：只保留 1 帧有效
int               g_iSavedTick[MAXPLAYERS + 1];

// 当前 HandleCommand_JoinTeam 请求的队伍；用于 Post 阶段识别“jointeam3 被拒绝/回切”。
int               g_iJoinTeamReqTeam[MAXPLAYERS + 1] = { -1, ... };

// 日志节流：旁观者按住左键会反复触发 TakeOverBot，避免刷屏
float             g_fTakeOverLogAt[MAXPLAYERS + 1];
float             g_fNoChangeLogAt[MAXPLAYERS + 1];

// Windows 的 CCSPlayer::ChangeTeam 补身份。
// CTerrorPlayer::ChangeTeam 只负责“离开生还者”的身份记录；
// 加入生还者统一由 CCSPlayer::ChangeTeam 入口直接排队。
bool              g_bIdentityAssignQueued[MAXPLAYERS + 1];
bool              g_bDirectJoinPending[MAXPLAYERS + 1];    // 玩家/Bot 正在从非生还者加入生还者
bool              g_bSkipCTChangeTeamCtx[MAXPLAYERS + 1];  // 直接加入时不要 PushCtx

// 引擎是否已经进入过 SetCharacter 出生流程。
// 玩家接管 Bot / 承接 Bot / Linux 正常出生都会置 true。
// Windows 的 fake client 补建路径可能完全跳过 SetCharacter。
bool              g_bEngineIdentitySet[MAXPLAYERS + 1];

// ★ 待注入模型（**一次性**）。
//
//   语义：
//     · 玩家接管 Bot      → 记录【被接管 Bot】的模型，注入给该玩家，交接结束即删除
//     · 玩家离开生还者阵营 → 记录【玩家】的模型，注入给承接 Bot，交接结束即删除
//
//   · 记录**不在第一次使用时删除**：引擎会在一次出生里多次调用 SetCharacter，
//     必须等整段出生结束（PopCtx）再删除，否则后续调用会退回默认模型。
//   · g_iPendingOwner 记录"已消费该记录的实体"，保证同一份记录只注入给目标生还者。
//   · PENDING_SAFE_TICKS 只是泄漏兜底：交接没走到 PopCtx 时最多存活约 2~4 秒（取决于 tickrate）。
char              g_sPendingModel[CHAR_COUNT][128];
int               g_iPendingTick[CHAR_COUNT];
int               g_iPendingOwner[CHAR_COUNT];

// 本次交接捕获到的角色（由 CaptureLiveModel 写入，PushCtx 取走并记入作用域）
int               g_iCapturedChar = -1;

// 每个作用域层次对应的"待注入角色"（-1 = 无）
int               g_iCtxPendingChar[CTX_MAX];

// "已正确，不修改"日志去重（每条出生只打印一次）
int               g_iLoggedNoChange[MAXPLAYERS + 1] = { -1, ... };

// Bot 改名用的标准英文名（与 g_sCharModels 顺序一致）
static const char g_sCharNames[CHAR_COUNT][]        = {
    "Nick", "Rochelle", "Coach", "Ellis", "Bill", "Zoey", "Francis", "Louis"
};

bool   g_bBlockUserMsg                = false;

// ---- setleast：新生还者身份决定 ----
ConVar g_cvSetLeast;                                // l4d2_survivor_identity_manager_setleast
ConVar g_cvSetLeastHome;                            // ..._setleast_l4d1_home

// ---- 自定义生还者模型 ----
// g_cvCustomModel[i] 显式配置；g_sKnownModels[i] 运行时从实际生还者模型自动学习。
// 索引与显示角色一致：0=Nick 1=Rochelle 2=Coach 3=Ellis 4=Bill 5=Zoey 6=Francis 7=Louis。
ConVar g_cvCustomModel[CHAR_COUNT];
char   g_sConfiguredModels[CHAR_COUNT][128];
char   g_sKnownModels[CHAR_COUNT][128];
int    g_iNewChar[MAXPLAYERS + 1] = { -1, ... };    // 本次出生已决定的角色
float  g_fNewCharAt[MAXPLAYERS + 1];                // 决定时刻（秒）

// 绑定超时：出生异常时释放占用，避免永久锁死
#define NEWCHAR_BIND_SECONDS 8.0

public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int errMax)
{
    MarkNativeAsOptional("L4D_GetServerOS");
    return APLRes_Success;
}

public Plugin myinfo =
{
    name        = "[L4D2] 生还者角色身份管理",
    author      = "DeepSeek | Easy",
    description = "生还者角色身份管理：在出生期注入目标身份，保持角色与模型且不破坏动画",
    version     = "1.1.4",
    url         = ""
};

// ============================================================================
//  生命周期
// ============================================================================
public void OnPluginStart()
{
    LoadTranslations("l4d2_survivor_identity_manager.phrases");
    g_cvEnabled      = CreateConVar("l4d2_survivor_identity_manager_enabled", "1",
                                    "=== 是否启用生还者身份保持？（0：否 | 1：是） === ", FCVAR_NONE, true, 0.0, true, 1.0);
    g_cvEnabled.AddChangeHook(OnEnabledChanged);

    g_cvDebug        = CreateConVar("l4d2_survivor_identity_manager_debug", "0",
                                    "=== 是否输出调试日志？（0：否 | 1：是） === ", FCVAR_NONE, true, 0.0, true, 1.0);

    g_cvSetLeast     = CreateConVar("l4d2_survivor_identity_manager_setleast", "1",
                                    "=== 是否在新的生还者生成时，优先生成角色重复次数最少的角色？（0：否 | 1：是） === \n=== 需要l4d2_survivor_set_manager === ",
                                    FCVAR_NONE, true, 0.0, true, 1.0);

    g_cvSetLeastHome = CreateConVar("l4d2_survivor_identity_manager_setleast_l4d1_home", "1",
                                    "=== 是否在L4D1地图的角色池被修改为L4D2时，仍然让L4D1角色优先出场？（0：否 | 1：是） === \n=== 需要l4d2_survivor_identity_manager_setleast为1。本项需要慎重设置，建议查看源码的cvar注册处！ === ",
                                    FCVAR_NONE, true, 0.0, true, 1.0);
    // 客户端的地图仍然是L4D1，这会导致索引变成4-7的L4D1角色不会在客户端的Tab栏中显示（因为4-7的索引本来是给dlc1的守卫者阵营使用的，他们被阻止占用客户端的Tab显示）。
    // 并且在L4D1地图，客户端的手臂模型只能是L4D1角色的模型，因为只有服务端改了角色读取，客户端是不知道的，这些都是客户端的限制，服务端插件无法解决。
    // 同时有一些三方地图的脚本会使用角色索引做判据，例如魂斗罗，这张地图会给索引为0-3的玩家分配技能，如果服务器修改了角色读取，本来给L4D1角色的技能就会给到L4D2角色；
    // 因此l4d2_survivor_identity_manager_setleast_l4d1_home这项cvar要慎重！如果你比较在乎演出体验，不希望二代角色在一代地图占据掉一代角色的主场，你可以在官方地图将l4d2_survivor_identity_manager_setleast_l4d1_home设置为1；除此之外的情况，都不建议设置为0！

    // 8 个角色的自定义模型 cvar（留空 = 自动/默认；换图后生效）
    char cvarName[64];
    char cvarDesc[256];
    for (int i = 0; i < CHAR_COUNT; i++)
    {
        FormatEx(cvarName, sizeof(cvarName), "l4d2_survivor_identity_manager_model_%d", i);
        FormatEx(cvarDesc, sizeof(cvarDesc),
                 "=== 角色 %d(%s) 的自定义生还者模型路径（留空=自动/默认，换图后生效） === ",
                 i, g_sCharNames[i]);
        g_cvCustomModel[i] = CreateConVar(cvarName, "", cvarDesc, FCVAR_NONE);
    }

    AutoExecConfig(true, "l4d2_survivor_identity_manager");

    RegAdminCmd("sm_survivor_identity_status", Cmd_Status, ADMFLAG_ROOT,
                "查看生还者角色身份管理插件的当前状态");

    // ★ jointeam 的身份记录改在 CTerrorPlayer::HandleCommand_JoinTeam 的 Pre 里做：
    //   命令可能被限流/直接丢弃，只有引擎真正处理的那一刻才值得记录。

    SetupDetours();

    // 新生还者的"最少重复角色"绑定，在死亡 / 离开生还者时释放
    HookUserMessage(GetUserMessageId("SayText2"), umSayText2, true);

    HookEvent("round_start_pre_entity", Event_RoundStartPre, EventHookMode_PostNoCopy);
    HookEvent("player_death", Event_PlayerDeath, EventHookMode_PostNoCopy);
    HookEvent("player_spawn", Event_PlayerSpawn, EventHookMode_Post);
    HookEvent("player_team", Event_PlayerTeam, EventHookMode_PostNoCopy);

    DebugPrint("[IdentityFix] 已加载（出生期身份注入 v2）");
}

public void OnEnabledChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
    // 关闭期间部分 detour 仍会进入，但不会记录身份；
    // 重新开启前必须清掉关闭期间留下的上下文深度、排队标记和引擎标志，
    // 否则 g_iCtxDepth 会一直抬高，后续 ReplaceWithBot 被当成嵌套调用跳过。
    ResetIdentityRuntimeState();

    DebugPrint("[IdentityManager] 总开关=%d，已重置运行时身份状态", g_cvEnabled.IntValue);
}

void ResetIdentityRuntimeState()
{
    g_iCtxDepth = 0;
    g_iCapturedChar = -1;

    for (int i = 0; i < CTX_MAX; i++)
    {
        g_iCtxSource[i]      = 0;
        g_iCtxChar[i]        = -1;
        g_iCtxKind[i]        = CTX_NONE;
        g_iCtxPendingChar[i] = -1;
    }

    g_bInRoundRespawn = false;
    g_bInputRescue    = false;
    g_bInModelSet     = false;
    g_bBlockUserMsg   = false;
    g_iRescueTarget   = 0;

    for (int i = 0; i <= MaxClients; i++)
    {
        g_bEngineIdentitySet[i]     = false;
        g_bIdentityAssignQueued[i]  = false;
        g_bDirectJoinPending[i]     = false;
        g_bSkipCTChangeTeamCtx[i]   = false;
        g_iNewChar[i]               = -1;
        g_fNewCharAt[i]             = 0.0;
        g_bNeedModel[i]             = false;
        g_bBotNameSyncQueued[i]     = false;
        g_bReviveSkip[i]            = false;
        g_bSaveDataRestore[i]       = false;
        g_bPtrHandoff[i]            = false;
        g_iPtrHandoffChar[i]        = -1;
        g_sPtrHandoffModel[i][0]    = '\0';
        g_iRescueChar[i]            = -1;
        g_sRescueModel[i][0]        = '\0';
        g_iRoundRespawnChar[i]      = -1;
        g_sRoundRespawnModel[i][0]  = '\0';
        g_iSavedChar[i]             = -1;
        g_sSavedModel[i][0]         = '\0';
        g_iSavedTick[i]             = 0;
        g_iJoinTeamReqTeam[i]       = -1;
        g_sRestoreModel[i][0]       = '\0';
        g_iRestoreDisplay[i]        = -1;
    }

    for (int i = 0; i < CHAR_COUNT; i++)
    {
        g_sPendingModel[i][0] = '\0';
        g_iPendingTick[i]     = -1;
        g_iPendingOwner[i]    = 0;
    }
}

public void OnMapStart()
{
    // 换图后重新读取 mission 的 survivor_set（同图内缓存）
    g_iMissionSetCache = 0;

    // 换图：重置可能未成对弹出的作用域栈，避免旧上下文吞掉新图出生
    g_iCtxDepth = 0;
    g_iCapturedChar = -1;
    for (int i = 0; i < CTX_MAX; i++)
    {
        g_iCtxSource[i]      = 0;
        g_iCtxChar[i]        = -1;
        g_iCtxKind[i]        = CTX_NONE;
        g_iCtxPendingChar[i] = -1;
    }

    // 换图后清空自动学习的自定义模型，重新观察/配置
    for (int i = 0; i < CHAR_COUNT; i++)
        g_sKnownModels[i][0] = '\0';

    // 打印一次角色索引池
    LogMapSetOnce();

    // ★ 必须预缓存：UTIL_SetModel 对未缓存的模型会 Error() -> Sys_Error -> 崩溃
    char model[128];
    for (int i = 0; i < CHAR_COUNT; i++)
    {
        DefaultModelForIndex(i, model, sizeof(model));
        PrecacheModel(model, true);
    }

    // 读取 8 个自定义模型 cvar 并预缓存（首次启动 cfg 尚未执行时，OnConfigsExecuted 会再读一次）
    RefreshConfiguredModels(true);

    // ★ 换图：释放所有新生还者绑定，避免跨地图残留
    ReleaseAllNewChar();

    // 换图：清理跨图临时状态（ptr/救援/轮次复活/复活跳过等）
    g_bInRoundRespawn = false;
    g_bInputRescue    = false;
    g_bInModelSet     = false;
    g_bBlockUserMsg   = false;
    g_iRescueTarget   = 0;

    for (int i = 0; i <= MaxClients; i++)
    {
        g_bIdentityAssignQueued[i]  = false;
        g_bDirectJoinPending[i]     = false;
        g_bSkipCTChangeTeamCtx[i]   = false;
        g_bEngineIdentitySet[i]     = false;
        g_bNeedModel[i]             = false;
        g_bBotNameSyncQueued[i]     = false;
        g_bReviveSkip[i]            = false;
        g_bSaveDataRestore[i]       = false;
        g_bPtrHandoff[i]            = false;
        g_iPtrHandoffChar[i]        = -1;
        g_sPtrHandoffModel[i][0]    = '\0';
        g_iRescueChar[i]            = -1;
        g_sRescueModel[i][0]        = '\0';
        g_iRoundRespawnChar[i]      = -1;
        g_sRoundRespawnModel[i][0]  = '\0';
    }

    // ★ 换图：清空所有 jointeam3 记录，避免跨地图残留
    for (int i = 0; i <= MaxClients; i++)
    {
        g_iSavedChar[i]     = -1;
        g_sSavedModel[i][0] = '\0';
        g_iSavedTick[i]     = 0;
        g_iJoinTeamReqTeam[i] = -1;
        g_sRestoreModel[i][0] = '\0';
        g_iRestoreDisplay[i]  = -1;
    }

    // 换图后角色与模型的对应关系可能不同，清空全部待注入记录
    for (int i = 0; i < CHAR_COUNT; i++)
    {
        g_sPendingModel[i][0] = '\0';
        g_iPendingTick[i]     = -1;
        g_iPendingOwner[i]    = 0;
    }

    g_iCapturedChar      = -1;

    // 换图预标记：ChangeLevelNow Post 已设置，新地图第一次出生前就生效。
    g_bInTransition      = g_bPendingTransition;
    g_bPendingTransition = false;
    g_bTransitionCompleted = false;

    if (g_bInTransition)
        DebugPrint("[IdentityManager] 过渡进入：InfoChangelevel::ChangeLevelNow（跨图预标记）");

    if (DebugOn())
        DebugPrint("[IdentityFix] 已预缓存 %d 个生还者模型（当前索引池=%s）",
                      CHAR_COUNT, (GetSurvivorSetNow() == 1) ? "一代" : "二代");
}

/**
 * 配置执行完毕后再打印一次当前索引池
 *
 * 此时所有插件都已初始化，观测到的引擎返回值最准确。
 */
public void OnConfigsExecuted()
{
    // cfg 执行完毕后再读取一次自定义模型配置（首次启动时 OnMapStart 可能早于 cfg）
    RefreshConfiguredModels(true);

    DebugPrint("[IdentityManager] l4d2_survivor_set_manager 当前索引池=%d", GetSurvivorSetNow());
}

public void OnPluginEnd()
{
    if (g_hDH_SetCharacterPre != null)
        DHookDisableDetour(g_hDH_SetCharacterPre, false, Hook_SetCharacter_Pre);
    if (g_hDH_SetCharacterPost != null)
        DHookDisableDetour(g_hDH_SetCharacterPost, true, Hook_SetCharacter_Post);
    if (g_hDH_ReplaceWithBot != null)
    {
        DHookDisableDetour(g_hDH_ReplaceWithBot, false, Hook_ReplaceWithBot_Pre);
        DHookDisableDetour(g_hDH_ReplaceWithBot, true, Hook_ReplaceWithBot_Post);
    }
    if (g_hDH_ChangeTeam != null)
    {
        DHookDisableDetour(g_hDH_ChangeTeam, false, Hook_ChangeTeam_Pre);
        DHookDisableDetour(g_hDH_ChangeTeam, true, Hook_ChangeTeam_Post);
    }
    if (g_hDH_CCSChangeTeam != null)
    {
        DHookDisableDetour(g_hDH_CCSChangeTeam, false, Hook_CCSChangeTeam_Pre);
    }
    if (g_hDH_TakeOverBot != null)
    {
        DHookDisableDetour(g_hDH_TakeOverBot, false, Hook_TakeOverBot_Pre);
        DHookDisableDetour(g_hDH_TakeOverBot, true, Hook_TakeOverBot_Post);
    }
    if (g_hDH_HandleJoinTeam != null)
    {
        DHookDisableDetour(g_hDH_HandleJoinTeam, false, Hook_HandleJoinTeam_Pre);
        DHookDisableDetour(g_hDH_HandleJoinTeam, true, Hook_HandleJoinTeam_Post);
    }
    if (g_hDH_ChangeLevelNow != null)
        DHookDisableDetour(g_hDH_ChangeLevelNow, true, Hook_ChangeLevelNow_Post);
    if (g_hDH_InputRescue != null)
    {
        DHookDisableDetour(g_hDH_InputRescue, false, Hook_InputRescue_Pre);
        DHookDisableDetour(g_hDH_InputRescue, true, Hook_InputRescue_Post);
    }
    if (g_hDH_RoundRespawn != null)
    {
        DHookDisableDetour(g_hDH_RoundRespawn, false, Hook_RoundRespawn_Pre);
        DHookDisableDetour(g_hDH_RoundRespawn, true, Hook_RoundRespawn_Post);
    }
    if (g_hDH_SaveDataRestore != null)
    {
        DHookDisableDetour(g_hDH_SaveDataRestore, false, Hook_SaveDataRestore_Pre);
        DHookDisableDetour(g_hDH_SaveDataRestore, true, Hook_SaveDataRestore_Post);
    }
    if (g_hDH_TransitionStart != null)
        DHookDisableDetour(g_hDH_TransitionStart, true, Hook_TransitionStart_Post);
    if (g_hDH_TransitionEnd != null)
        DHookDisableDetour(g_hDH_TransitionEnd, true, Hook_TransitionEnd_Post);
    if (g_hDH_TransitionRestore != null)
    {
        DHookDisableDetour(g_hDH_TransitionRestore, false, Hook_TransitionRestore_Pre);
        DHookDisableDetour(g_hDH_TransitionRestore, true, Hook_TransitionRestore_Post);
    }
    if (g_hDH_OnRevivedByDefib != null)
        DHookDisableDetour(g_hDH_OnRevivedByDefib, false, Hook_OnRevivedByDefib_Pre);
}

/**
 * 调试输出包装：debug cvar 关闭时完全不输出，避免污染其它插件的调试日志。
 */
void DebugPrint(const char[] fmt, any ...)
{
    if (!DebugOn())
        return;

    char buffer[1024];
    VFormat(buffer, sizeof(buffer), fmt, 2);
    PrintToServer("%s", buffer);
}

bool DebugOn()
{
    return (g_cvDebug != null && g_cvDebug.BoolValue);
}

bool Enabled()
{
    return (g_cvEnabled != null && g_cvEnabled.BoolValue);
}

bool ServerIsWindows()
{
    if (GetFeatureStatus(FeatureType_Native, "L4D_GetServerOS") != FeatureStatus_Available)
        return false;
    return L4D_GetServerOS() == 0;
}

bool IsInTransition()
{
    if (g_hSDK_IsInTransition == null || g_pDirector == Address_Null)
        return false;
    return SDKCall(g_hSDK_IsInTransition, g_pDirector);
}

// ============================================================================
//  Detour 创建
// ============================================================================
void SetupDetours()
{
    Handle hConf = LoadGameConfigFile("l4d2_survivor_identity_manager");
    if (hConf == null)
    {
        LogError("找不到 gamedata/l4d2_survivor_identity_manager.txt");
        return;
    }

    // ★ Windows thiscall detour 必须用 DHookAddParam 精确登记每一个参数。
    //   DHooks 用参数数量/大小计算被调函数的清栈大小（GetPopSize）；函数返回时
    //   再按这个大小还原 ESP 去查找原始返回地址（CHook::GetReturnAddress）。
    //   少登记一个 4 字节参数，ESP 就会偏移 4 字节，日志出现：
    //     [DHOOKS] FATAL: Failed to find return address of original function...
    //   随后 DHooks 跳转到 NULL（EIP=0）使服务器崩溃。
    //   Linux x86 由调用者清栈（GetPopSize=0），所以同样的遗漏只在 Windows 暴露；
    //   修改/新增 hook 时必须对照 L4D2 源码签名核对参数数量，不能把 AddParam 当"无用代码"删除。
    InitSetDetection(hConf);

    // 只有 CDirector 确实处于 transition 时，才启用“过渡跳过”。
    // 新建地图/首次加载同样会调用 CreateInfo/Restore，不能仅凭函数名判断。
    GameData gd = view_as<GameData>(hConf);
    g_pDirector = gd.GetAddress("CDirector");

    // 平台判定优先读取 gamedata 的 OS 偏移（linux=1 / windows=0）。
    // 部分 Left4DHooks 版本的 L4D_GetServerOS 在 Linux 上返回值异常，
    // 会导致误走 Windows 专用签名；缺失 OS 偏移时才回退到原生探测。
    int  osOffset         = gd.GetOffset("OS");
    bool isWindowsServer  = (osOffset == 0 || osOffset == 1) ? (osOffset == 0) : ServerIsWindows();
    if (DebugOn())
        DebugPrint("[IdentityManager] 平台判定：%s（OS offset=%d）",
                      isWindowsServer ? "Windows" : "Linux", osOffset);
    StartPrepSDKCall(SDKCall_Raw);
    if (PrepSDKCall_SetFromConf(hConf, SDKConf_Signature, "CDirector::IsInTransition"))
    {
        PrepSDKCall_SetReturnInfo(SDKType_Bool, SDKPass_Plain);
        g_hSDK_IsInTransition = EndPrepSDKCall();
    }
    if (g_hSDK_IsInTransition == null)
        LogError("创建 CDirector::IsInTransition SDKCall 失败");

    g_hDH_SetCharacterPre = DHookCreateDetour(Address_Null, CallConv_THISCALL, ReturnType_Void, ThisPointer_CBaseEntity);
    if (g_hDH_SetCharacterPre != null
        && DHookSetFromConf(g_hDH_SetCharacterPre, hConf, SDKConf_Signature, "CTerrorPlayer::SetCharacter"))
    {
        DHookAddParam(g_hDH_SetCharacterPre, HookParamType_Int);
        if (!DHookEnableDetour(g_hDH_SetCharacterPre, false, Hook_SetCharacter_Pre))
            LogError("DHookEnableDetour(SetCharacter, Pre) 失败");
    }
    else
    {
        LogError("创建 SetCharacter Pre detour 失败");
        g_hDH_SetCharacterPre = null;
    }

    g_hDH_SetCharacterPost = DHookCreateDetour(Address_Null, CallConv_THISCALL, ReturnType_Void, ThisPointer_CBaseEntity);
    if (g_hDH_SetCharacterPost != null
        && DHookSetFromConf(g_hDH_SetCharacterPost, hConf, SDKConf_Signature, "CTerrorPlayer::SetCharacter"))
    {
        DHookAddParam(g_hDH_SetCharacterPost, HookParamType_Int);
        if (!DHookEnableDetour(g_hDH_SetCharacterPost, true, Hook_SetCharacter_Post))
            LogError("DHookEnableDetour(SetCharacter, Post) 失败");
    }
    else
    {
        LogError("创建 SetCharacter Post detour 失败");
        g_hDH_SetCharacterPost = null;
    }

    g_hDH_ReplaceWithBot = DHookCreateDetour(Address_Null, CallConv_THISCALL, ReturnType_CBaseEntity, ThisPointer_CBaseEntity);
    if (g_hDH_ReplaceWithBot != null
        && DHookSetFromConf(g_hDH_ReplaceWithBot, hConf, SDKConf_Signature, "CTerrorPlayer::ReplaceWithBot"))
    {
        DHookAddParam(g_hDH_ReplaceWithBot, HookParamType_Bool);
        if (!DHookEnableDetour(g_hDH_ReplaceWithBot, false, Hook_ReplaceWithBot_Pre))
            LogError("DHookEnableDetour(ReplaceWithBot, Pre) 失败");
        if (!DHookEnableDetour(g_hDH_ReplaceWithBot, true, Hook_ReplaceWithBot_Post))
            LogError("DHookEnableDetour(ReplaceWithBot, Post) 失败");
    }
    else
    {
        LogError("创建 ReplaceWithBot detour 失败");
        g_hDH_ReplaceWithBot = null;
    }

    // Windows 的 ReplaceWithBot 被内联到 ChangeTeam：
    //   Linux: ChangeTeam -> ReplaceWithBot
    //   Windows: ChangeTeam 内部直接复制 ReplaceWithBot 的代码
    // 因此 Windows 必须额外挂 ChangeTeam，否则玩家闲置时无法记录身份。
    if (isWindowsServer)
    {
        g_hDH_ChangeTeam = DHookCreateDetour(Address_Null, CallConv_THISCALL, ReturnType_Void, ThisPointer_CBaseEntity);
        if (g_hDH_ChangeTeam != null
            && DHookSetFromConf(g_hDH_ChangeTeam, hConf, SDKConf_Signature, "CTerrorPlayer::ChangeTeam"))
        {
            DHookAddParam(g_hDH_ChangeTeam, HookParamType_Int);
            if (!DHookEnableDetour(g_hDH_ChangeTeam, false, Hook_ChangeTeam_Pre))
                LogError("DHookEnableDetour(ChangeTeam, Pre) 失败");
            if (!DHookEnableDetour(g_hDH_ChangeTeam, true, Hook_ChangeTeam_Post))
                LogError("DHookEnableDetour(ChangeTeam, Post) 失败");
        }
        else
        {
            // 部分旧版环境（或签名不匹配）没有 ChangeTeam 签名：ChangeTeam 内联路径不可用，
            // 直接跳过即可，不应作为插件加载错误。
            if (DebugOn())
                DebugPrint("[IdentityManager] CTerrorPlayer::ChangeTeam 签名不可用，跳过 Windows 内联钩子");
            g_hDH_ChangeTeam = null;
        }
    }

    // 所有队伍变更最终都会进入 CCSPlayer::ChangeTeam。
    // Windows 的 NextBotCreatePlayerBot fake client 可能直接走这里而不进入 SetCharacter；
    // Linux 下它也是直接加入/兜底排队的统一入口，因此两个平台都保留该钩子。
    g_hDH_CCSChangeTeam = DHookCreateDetour(Address_Null, CallConv_THISCALL, ReturnType_Void, ThisPointer_CBaseEntity);
    if (g_hDH_CCSChangeTeam != null
        && DHookSetFromConf(g_hDH_CCSChangeTeam, hConf, SDKConf_Signature, "CCSPlayer::ChangeTeam"))
    {
        DHookAddParam(g_hDH_CCSChangeTeam, HookParamType_Int);
        if (!DHookEnableDetour(g_hDH_CCSChangeTeam, false, Hook_CCSChangeTeam_Pre))
            LogError("DHookEnableDetour(CCSPlayer::ChangeTeam, Pre) 失败");
    }
    else
    {
        LogError("创建 CCSPlayer::ChangeTeam detour 失败");
        g_hDH_CCSChangeTeam = null;
    }

    g_hDH_TakeOverBot = DHookCreateDetour(Address_Null, CallConv_THISCALL, ReturnType_Bool, ThisPointer_CBaseEntity);
    if (g_hDH_TakeOverBot != null
        && DHookSetFromConf(g_hDH_TakeOverBot, hConf, SDKConf_Signature, "CTerrorPlayer::TakeOverBot"))
    {
        DHookAddParam(g_hDH_TakeOverBot, HookParamType_Bool);
        if (!DHookEnableDetour(g_hDH_TakeOverBot, false, Hook_TakeOverBot_Pre))
            LogError("DHookEnableDetour(TakeOverBot, Pre) 失败");
        if (!DHookEnableDetour(g_hDH_TakeOverBot, true, Hook_TakeOverBot_Post))
            LogError("DHookEnableDetour(TakeOverBot, Post) 失败");
    }
    else
    {
        LogError("创建 TakeOverBot detour 失败");
        g_hDH_TakeOverBot = null;
    }

    g_hDH_HandleJoinTeam = DHookCreateDetour(Address_Null, CallConv_THISCALL, ReturnType_Bool, ThisPointer_CBaseEntity);
    if (g_hDH_HandleJoinTeam != null
        && DHookSetFromConf(g_hDH_HandleJoinTeam, hConf, SDKConf_Signature, "CTerrorPlayer::HandleCommand_JoinTeam"))
    {
        DHookAddParam(g_hDH_HandleJoinTeam, HookParamType_Int);
        DHookAddParam(g_hDH_HandleJoinTeam, HookParamType_Int);
        DHookAddParam(g_hDH_HandleJoinTeam, HookParamType_Bool);
        if (!DHookEnableDetour(g_hDH_HandleJoinTeam, false, Hook_HandleJoinTeam_Pre))
            LogError("DHookEnableDetour(HandleCommand_JoinTeam, Pre) 失败");
        if (!DHookEnableDetour(g_hDH_HandleJoinTeam, true, Hook_HandleJoinTeam_Post))
            LogError("DHookEnableDetour(HandleCommand_JoinTeam, Post) 失败");
    }
    else
    {
        LogError("创建 HandleCommand_JoinTeam detour 失败");
        g_hDH_HandleJoinTeam = null;
    }

    // ---- 换图入口：在旧地图结束前设置“下一张图是过渡”的预标记 ----
    g_hDH_ChangeLevelNow = DHookCreateDetour(Address_Null, CallConv_THISCALL, ReturnType_Void, ThisPointer_Address);
    if (g_hDH_ChangeLevelNow != null
        && DHookSetFromConf(g_hDH_ChangeLevelNow, hConf, SDKConf_Signature, "InfoChangelevel::ChangeLevelNow"))
    {
        DHookEnableDetour(g_hDH_ChangeLevelNow, true, Hook_ChangeLevelNow_Post);
    }
    else
    {
        LogError("创建 InfoChangelevel::ChangeLevelNow detour 失败");
        g_hDH_ChangeLevelNow = null;
    }

    // ---- 小房间救援柜：InputRescue 的精确 Pre 点 ----
    StartPrepSDKCall(SDKCall_Entity);
    if (PrepSDKCall_SetFromConf(hConf, SDKConf_Signature, "CSurvivorRescue::GetSurvivor"))
    {
        PrepSDKCall_SetReturnInfo(SDKType_CBaseEntity, SDKPass_Pointer);
        g_hSDK_GetRescueSurvivor = EndPrepSDKCall();
    }
    if (g_hSDK_GetRescueSurvivor == null)
        LogError("创建 CSurvivorRescue::GetSurvivor SDKCall 失败");

    g_hDH_InputRescue = DHookCreateDetour(Address_Null, CallConv_THISCALL, ReturnType_Void, ThisPointer_CBaseEntity);
    if (g_hDH_InputRescue != null
        && DHookSetFromConf(g_hDH_InputRescue, hConf, SDKConf_Signature, "CSurvivorRescue::InputRescue"))
    {
        // InputRescue(inputdata_t &inputdata)：1 个 4 字节引用参数。
        // Windows thiscall 由被调函数 ret 4，必须登记，否则返回时栈错位崩溃。
        DHookAddParam(g_hDH_InputRescue, HookParamType_Int);
        if (!DHookEnableDetour(g_hDH_InputRescue, false, Hook_InputRescue_Pre))
            LogError("DHookEnableDetour(InputRescue, Pre) 失败");
        if (!DHookEnableDetour(g_hDH_InputRescue, true, Hook_InputRescue_Post))
            LogError("DHookEnableDetour(InputRescue, Post) 失败");
    }
    else
    {
        LogError("创建 CSurvivorRescue::InputRescue detour 失败");
        g_hDH_InputRescue = null;
    }

    // ---- KeyValues 读取：诊断 ptr 内保存的角色/模型 ----
    StartPrepSDKCall(SDKCall_Raw);
    if (PrepSDKCall_SetFromConf(hConf, SDKConf_Signature, "KeyValues::GetString"))
    {
        PrepSDKCall_AddParameter(SDKType_String, SDKPass_Pointer);
        PrepSDKCall_AddParameter(SDKType_String, SDKPass_Pointer);
        PrepSDKCall_SetReturnInfo(SDKType_String, SDKPass_Pointer);
        g_hSDK_KeyValues_GetString = EndPrepSDKCall();
    }

    // ---- 上一关存档恢复：PlayerSaveData::Restore ----
    g_hDH_SaveDataRestore = DHookCreateDetour(Address_Null, CallConv_THISCALL, ReturnType_Void, ThisPointer_Address);
    if (g_hDH_SaveDataRestore != null
        && DHookSetFromConf(g_hDH_SaveDataRestore, hConf, SDKConf_Signature, "PlayerSaveData::Restore"))
    {
        DHookAddParam(g_hDH_SaveDataRestore, HookParamType_CBaseEntity);
        if (!DHookEnableDetour(g_hDH_SaveDataRestore, false, Hook_SaveDataRestore_Pre))
            LogError("DHookEnableDetour(PlayerSaveData::Restore, Pre) 失败");
        if (!DHookEnableDetour(g_hDH_SaveDataRestore, true, Hook_SaveDataRestore_Post))
            LogError("DHookEnableDetour(PlayerSaveData::Restore, Post) 失败");
    }
    else
    {
        LogError("创建 PlayerSaveData::Restore detour 失败");
        g_hDH_SaveDataRestore = null;
    }

    // ---- 管理员复活 / RoundRespawn 诊断 ----
    g_hDH_RoundRespawn = DHookCreateDetour(Address_Null, CallConv_THISCALL, ReturnType_Void, ThisPointer_CBaseEntity);
    if (g_hDH_RoundRespawn != null
        && DHookSetFromConf(g_hDH_RoundRespawn, hConf, SDKConf_Signature, "CTerrorPlayer::RoundRespawn"))
    {
        DHookEnableDetour(g_hDH_RoundRespawn, false, Hook_RoundRespawn_Pre);
        DHookEnableDetour(g_hDH_RoundRespawn, true, Hook_RoundRespawn_Post);
    }
    else
    {
        LogError("创建 CTerrorPlayer::RoundRespawn detour 失败");
        g_hDH_RoundRespawn = null;
    }

    // ---- 过渡：占位 Bot 创建 → 进入过渡；空闲 Bot 创建 → 退出过渡 ----
    g_hDH_TransitionStart = DHookCreateDetour(Address_Null, CallConv_CDECL, ReturnType_Void, ThisPointer_Ignore);
    if (g_hDH_TransitionStart != null
        && DHookSetFromConf(g_hDH_TransitionStart, hConf, SDKConf_Signature, "CreateInfoTransitioningPlayers"))
    {
        DHookEnableDetour(g_hDH_TransitionStart, true, Hook_TransitionStart_Post);
    }
    else
    {
        LogError("创建 CreateInfoTransitioningPlayers detour 失败");
        g_hDH_TransitionStart = null;
    }

    g_hDH_TransitionEnd = DHookCreateDetour(Address_Null, CallConv_THISCALL, ReturnType_Void, ThisPointer_Ignore);
    if (g_hDH_TransitionEnd != null
        && DHookSetFromConf(g_hDH_TransitionEnd, hConf, SDKConf_Signature, "CDirectorSessionManager::FillRemainingSurvivorTeamSlotsWithBots"))
    {
        DHookEnableDetour(g_hDH_TransitionEnd, true, Hook_TransitionEnd_Post);
    }
    else
    {
        LogError("创建 FillRemainingSurvivorTeamSlotsWithBots detour 失败");
        g_hDH_TransitionEnd = null;
    }

    g_hDH_TransitionRestore = DHookCreateDetour(Address_Null, CallConv_CDECL, ReturnType_Void, ThisPointer_Ignore);
    if (g_hDH_TransitionRestore != null
        && DHookSetFromConf(g_hDH_TransitionRestore, hConf, SDKConf_Signature, "RestoreTransitionedSurvivorBots"))
    {
        DHookEnableDetour(g_hDH_TransitionRestore, false, Hook_TransitionRestore_Pre);
        DHookEnableDetour(g_hDH_TransitionRestore, true, Hook_TransitionRestore_Post);
    }
    else
    {
        LogError("创建 RestoreTransitionedSurvivorBots detour 失败");
        g_hDH_TransitionRestore = null;
    }

    // ---- 复活：仅除颤器需要跳过出生期身份修改 ----
    g_hDH_OnRevivedByDefib = DHookCreateDetour(Address_Null, CallConv_THISCALL, ReturnType_Void, ThisPointer_CBaseEntity);
    if (g_hDH_OnRevivedByDefib != null
        && DHookSetFromConf(g_hDH_OnRevivedByDefib, hConf, SDKConf_Signature, "CTerrorPlayer::OnRevivedByDefibrillator"))
    {
        // OnRevivedByDefibrillator(CTerrorPlayer *pSavior, CSurvivorDeathModel *pDeathModel)：
        // 2 个 4 字节指针参数。Windows thiscall 由被调函数 ret 8，必须登记；
        // 漏登记会导致除颤器复活时 DHooks 还原 ESP 失败并跳到 NULL 崩溃。
        DHookAddParam(g_hDH_OnRevivedByDefib, HookParamType_CBaseEntity);
        DHookAddParam(g_hDH_OnRevivedByDefib, HookParamType_CBaseEntity);
        DHookEnableDetour(g_hDH_OnRevivedByDefib, false, Hook_OnRevivedByDefib_Pre);
    }
    else
    {
        LogError("创建 OnRevivedByDefibrillator detour 失败");
        g_hDH_OnRevivedByDefib = null;
    }

    DebugPrint("[IdentityManager] 基础 detour 就绪：SetCharacter / ReplaceWithBot / ChangeTeam / TakeOverBot / JoinTeam / InputRescue / RoundRespawn / Restore / Transition / Defib");
    delete hConf;
}

// ============================================================================
//  地图角色索引池探测（与引擎实际读取保持一致）
// ============================================================================
/**
 * 初始化读取 mission（survivor_set）所需的两个 SDKCall
 */
void InitSetDetection(Handle hConf)
{
    StartPrepSDKCall(SDKCall_Static);
    if (PrepSDKCall_SetFromConf(hConf, SDKConf_Signature, "CTerrorGameRules::GetMissionInfo"))
    {
        PrepSDKCall_SetReturnInfo(SDKType_PlainOldData, SDKPass_Plain);
        g_hSDK_GetMissionInfo = EndPrepSDKCall();
    }
    else
    {
        LogError("找不到签名：CTerrorGameRules::GetMissionInfo");
    }

    StartPrepSDKCall(SDKCall_Raw);
    if (PrepSDKCall_SetFromConf(hConf, SDKConf_Signature, "KeyValues::GetInt"))
    {
        PrepSDKCall_AddParameter(SDKType_String, SDKPass_Pointer);
        PrepSDKCall_AddParameter(SDKType_PlainOldData, SDKPass_Plain);
        PrepSDKCall_SetReturnInfo(SDKType_PlainOldData, SDKPass_Plain);
        g_hSDK_KeyValues_GetInt = EndPrepSDKCall();
    }
    else
    {
        LogError("找不到签名：KeyValues::GetInt");
    }
}

/**
 * 读取引擎"当前实际使用的 survivor_set"
 *
 * ★ 统一从 l4d2_survivor_set_manager 的 L4D2_SurvivorSet_GetEffective() 取值；
 *   该 native 返回值异常时，才退回地图 mission 里的 survivor_set。
 *
 * 返回：1 = 一代（0-3 = Bill/Zoey/Louis/Francis）
 *       2 = 二代（0-7 = Nick…Louis）
 */
int GetSurvivorSetNow()
{
    // ★ 统一判定源：直接读取 l4d2_survivor_set_manager 的当前有效索引池。
    //   不再在本插件内重复判断 cvar + mission，避免两套规则分叉。
    int effective = L4D2_SurvivorSet_GetEffective();
    if (effective == 1 || effective == 2)
        return effective;

    // 防御性回退（正常情况下 native 只会返回 1 或 2）
    return (ReadMissionSurvivorSet() == 1) ? 1 : 2;
}

/**
 * 打印一次当前索引池（只在 debug 开启时）
 */
void LogMapSetOnce()
{
    if (!DebugOn())
        return;

    int    set  = GetSurvivorSetNow();
    int    missionSet = ReadMissionSurvivorSet();

    char   source[64];
    FormatEx(source, sizeof(source), "manager_v=%d mission=%d", set, missionSet);

    if (set == 1)
        DebugPrint("[IdentityFix] 角色索引池=一代（0=Bill 1=Zoey 2=Louis 3=Francis）来源=%s", source);
    else
        DebugPrint("[IdentityFix] 角色索引池=二代（0=Nick 1=Rochelle 2=Coach 3=Ellis 4=Bill 5=Zoey 6=Francis 7=Louis）来源=%s", source);
}

/**
 * 读地图 mission 里原始的 survivor_set（一代=1，二代=2）
 */
int ReadMissionSurvivorSet()
{
    // 地图 mission 的 survivor_set 在同一张图内不会变化，按地图缓存即可，
    // 避免每次日志/角色换算都走一次 GetMissionInfo + KeyValues::GetInt。
    if (g_iMissionSetCache == 1 || g_iMissionSetCache == 2)
        return g_iMissionSetCache;

    if (g_hSDK_GetMissionInfo == null || g_hSDK_KeyValues_GetInt == null)
        return 2;

    Address pMissionInfo = SDKCall(g_hSDK_GetMissionInfo);
    if (pMissionInfo == Address_Null)
        return 2;

    int set = SDKCall(g_hSDK_KeyValues_GetInt, pMissionInfo, "survivor_set", 2);
    if (set != 1 && set != 2)
        set = 2;

    g_iMissionSetCache = set;
    return set;
}

/**
 * 清除某角色在本次上下文中登记的待注入模型（只清本实体消费的记录）。
 */
void ClearContextPendingModel(int character, int owner)
{
    if (character < 0 || character >= CHAR_COUNT)
        return;
    if (g_iPendingTick[character] < 0)
        return;
    if (owner > 0 && g_iPendingOwner[character] != 0 && g_iPendingOwner[character] != owner)
        return;

    if (DebugOn())
    {
        char name[32];
        CharNameForIndex(character, name, sizeof(name));
        DebugPrint("[IdentityManager] 上下文结束清理 pending：角色=%d(%s) 拥有者=%d",
                      character, name, g_iPendingOwner[character]);
    }
    g_sPendingModel[character][0] = '\0';
    g_iPendingTick[character]     = -1;
    g_iPendingOwner[character]    = 0;
}

/**
 * 清除某实体消费的全部待注入模型记录（ptr 恢复时调用）。
 */
void ClearPendingModelsForOwner(int owner)
{
    if (owner <= 0)
        return;
    for (int c = 0; c < CHAR_COUNT; c++)
    {
        if (g_iPendingTick[c] < 0)
            continue;
        if (g_iPendingOwner[c] != owner && g_iPendingOwner[c] != 0)
            continue;

        if (DebugOn())
        {
            char name[32];
            CharNameForIndex(c, name, sizeof(name));
            DebugPrint("[IdentityManager] ptr 恢复清理 pending：角色=%d(%s) 拥有者=%d",
                          c, name, g_iPendingOwner[c]);
        }
        g_sPendingModel[c][0] = '\0';
        g_iPendingTick[c]     = -1;
        g_iPendingOwner[c]    = 0;
    }
}

/**
 * 清理超过 PENDING_SAFE_TICKS 的待注入模型（泄漏兜底）。
 */
void CleanupExpiredPendingModels()
{
    int tick = GetGameTickCount();
    for (int c = 0; c < CHAR_COUNT; c++)
    {
        if (g_iPendingTick[c] < 0)
            continue;
        int age = tick - g_iPendingTick[c];
        if (age <= PENDING_SAFE_TICKS)
            continue;

        if (DebugOn())
        {
            char name[32];
            CharNameForIndex(c, name, sizeof(name));
            DebugPrint("[IdentityManager] 清理过期待注入模型：角色=%d(%s) 帧龄=%d 拥有者=%d",
                          c, name, age, g_iPendingOwner[c]);
        }
        g_sPendingModel[c][0] = '\0';
        g_iPendingTick[c]     = -1;
        g_iPendingOwner[c]    = 0;
    }
}

/**
 * 把一份模型登记为"待注入模型"（一次性）。
 *
 * 用途：jointeam3 记录、交接捕获、除颤器、救援柜、RoundRespawn、ptr 接管等。
 * 同一角色只保留最新一条；交接/出生结束后由 PopCtx、Frame 或安全窗口清理。
 */
void SeedPendingModel(int character, const char[] model)
{
    if (character < 0 || character >= CHAR_COUNT)
        return;

    if (model[0] == '\0')
        return;

    if (StrContains(model, "models/infected/", false) != -1)
        return;

    strcopy(g_sPendingModel[character], sizeof(g_sPendingModel[]), model);
    g_iPendingTick[character]  = GetGameTickCount();
    g_iPendingOwner[character] = 0;
}

/**
 * 按"当前索引池"取角色名
 */
void CharNameForIndex(int index, char[] buf, int maxlen)
{
    static const char set1[CHAR_COUNT][] = {
        "Bill", "Zoey", "Louis", "Francis", "Bill", "Zoey", "Francis", "Louis"
    };
    static const char set2[CHAR_COUNT][] = {
        "Nick", "Rochelle", "Coach", "Ellis", "Bill", "Zoey", "Francis", "Louis"
    };

    if (index < 0 || index >= CHAR_COUNT)
    {
        strcopy(buf, maxlen, "?");
        return;
    }

    strcopy(buf, maxlen, (GetSurvivorSetNow() == 1) ? set1[index] : set2[index]);
}

/**
 * 按"当前索引池"取默认角色模型
 */
void DefaultModelForIndex(int index, char[] buf, int maxlen)
{
    static const char set1[CHAR_COUNT][] = {
        "models/survivors/survivor_namvet.mdl",
        "models/survivors/survivor_teenangst.mdl",
        "models/survivors/survivor_manager.mdl",
        "models/survivors/survivor_biker.mdl",
        "models/survivors/survivor_namvet.mdl",
        "models/survivors/survivor_teenangst.mdl",
        "models/survivors/survivor_biker.mdl",
        "models/survivors/survivor_manager.mdl"
    };

    if (index < 0 || index >= CHAR_COUNT)
    {
        buf[0] = '\0';
        return;
    }

    if (GetSurvivorSetNow() == 1)
        strcopy(buf, maxlen, set1[index]);
    else
        strcopy(buf, maxlen, g_sCharModels[index]);
}

// ============================================================================
//  自定义生还者模型
// ============================================================================
/**
 * 确保模型已预缓存；未缓存时尝试 PrecacheModel。
 * 失败返回 false，调用方必须回退，禁止裸调用 SetEntityModel。
 */
bool EnsureModelPrecached(const char[] model)
{
    if (model[0] == '\0')
        return false;

    if (IsModelPrecached(model))
        return true;

    int index = PrecacheModel(model, true);
    return (index > 0) || IsModelPrecached(model);
}

/**
 * 读取 8 个自定义模型 cvar 并缓存；可选立即预缓存。
 */
void RefreshConfiguredModels(bool doPrecache)
{
    for (int i = 0; i < CHAR_COUNT; i++)
    {
        g_sConfiguredModels[i][0] = '\0';

        if (g_cvCustomModel[i] == null)
            continue;

        char model[128];
        g_cvCustomModel[i].GetString(model, sizeof(model));
        TrimString(model);

        if (model[0] == '\0')
            continue;

        // 只接受 models/ 下的 .mdl，禁止感染者模型
        if (StrContains(model, "models/", false) != 0
            || StrContains(model, ".mdl", false) == -1
            || StrContains(model, "models/infected/", false) != -1)
        {
            LogError("角色 %d(%s) 自定义模型路径无效（需为 models/...mdl 且非感染者模型）: \"%s\"",
                     i, g_sCharNames[i], model);
            continue;
        }

        // 禁止与其它角色的标准/已配置模型冲突，避免角色识别与重复计数歧义
        bool conflict = false;
        for (int j = 0; j < CHAR_COUNT; j++)
        {
            if (j == i)
                continue;

            if (strcmp(model, g_sCharModels[j], false) == 0
                || (g_sLightModels[j][0] != '\0' && strcmp(model, g_sLightModels[j], false) == 0)
                || (g_sConfiguredModels[j][0] != '\0'
                    && strcmp(model, g_sConfiguredModels[j], false) == 0))
            {
                conflict = true;
                break;
            }
        }
        if (conflict)
        {
            LogError("角色 %d(%s) 自定义模型与其它角色模型冲突，已忽略: \"%s\"",
                     i, g_sCharNames[i], model);
            continue;
        }

        if (doPrecache && !EnsureModelPrecached(model))
        {
            LogError("角色 %d(%s) 自定义模型预缓存失败，已忽略: \"%s\"",
                     i, g_sCharNames[i], model);
            continue;
        }

        strcopy(g_sConfiguredModels[i], sizeof(g_sConfiguredModels[]), model);
    }
}

/**
 * 根据模型路径反查显示角色索引。
 * 依次匹配：标准模型、显式配置模型、运行时学习到的自定义模型。
 */
int CharacterForModel(const char[] model)
{
    if (model[0] == '\0')
        return -1;

    for (int i = 0; i < CHAR_COUNT; i++)
    {
        if (strcmp(model, g_sCharModels[i], false) == 0)
            return i;
    }

    for (int i = 0; i < CHAR_COUNT; i++)
    {
        if (g_sLightModels[i][0] != '\0'
            && strcmp(model, g_sLightModels[i], false) == 0)
            return i;
    }

    for (int i = 0; i < CHAR_COUNT; i++)
    {
        if (g_sConfiguredModels[i][0] != '\0'
            && strcmp(model, g_sConfiguredModels[i], false) == 0)
            return i;
    }

    for (int i = 0; i < CHAR_COUNT; i++)
    {
        if (g_sKnownModels[i][0] != '\0'
            && strcmp(model, g_sKnownModels[i], false) == 0)
            return i;
    }

    return -1;
}

/**
 * 是否是可能被保留的自定义生还者模型（非空、非感染者）。
 */
bool IsCustomModelCandidate(const char[] model)
{
    return (model[0] != '\0' && StrContains(model, "models/infected/", false) == -1);
}

/**
 * 从实际生还者模型学习"角色 -> 自定义模型"映射。
 * 显式 cvar 配置优先，不会被自动学习覆盖；标准模型不会写入自定义表。
 */
void LearnKnownModel(int displayChar, const char[] model)
{
    if (displayChar < 0 || displayChar >= CHAR_COUNT || model[0] == '\0')
        return;

    if (StrContains(model, "models/infected/", false) != -1)
        return;

    if (g_sConfiguredModels[displayChar][0] != '\0')
        return;

    // 标准/轻量模型属于引擎内置外观：不写入自定义表，也不清空之前学到的自定义映射
    // （否则一次临时显示默认模型就会忘记自定义模型）。
    for (int i = 0; i < CHAR_COUNT; i++)
    {
        if (strcmp(model, g_sCharModels[i], false) == 0)
            return;
        if (g_sLightModels[i][0] != '\0' && strcmp(model, g_sLightModels[i], false) == 0)
            return;

        if (g_sConfiguredModels[i][0] != '\0'
            && strcmp(model, g_sConfiguredModels[i], false) == 0)
            return;

        if (g_sKnownModels[i][0] != '\0'
            && strcmp(model, g_sKnownModels[i], false) == 0)
            return;
    }

    strcopy(g_sKnownModels[displayChar], sizeof(g_sKnownModels[]), model);

    if (DebugOn())
        DebugPrint("[IdentityFix] 学习自定义角色模型: 角色=%d(%s) 模型=%s",
                      displayChar, g_sCharNames[displayChar], model);
}
/**
 * 解析某个显示角色应使用的模型：显式配置 > 已学习自定义 > 本图默认模型。
 */
void ResolveModelForIndex(int displayChar, char[] buf, int maxlen)
{
    if (displayChar < 0 || displayChar >= CHAR_COUNT)
    {
        buf[0] = '\0';
        return;
    }

    if (g_sConfiguredModels[displayChar][0] != '\0')
    {
        strcopy(buf, maxlen, g_sConfiguredModels[displayChar]);
        return;
    }

    if (g_sKnownModels[displayChar][0] != '\0')
    {
        strcopy(buf, maxlen, g_sKnownModels[displayChar]);
        return;
    }

    DefaultModelForIndex(displayChar, buf, maxlen);
}

// ============================================================================
//  作用域栈
// ============================================================================
// 注入日志去重：记录上一次已经打印过的"注入目标角色"。
// 引擎在同一个出生流程内会连续调用多次 SetCharacter（每次都把角色重置成默认值），
// 所以注入本身必须每次执行；但日志只需要打印一次，否则控制台会被刷屏。
int  g_iLoggedInject[MAXPLAYERS + 1] = { -1, ... };

void PushCtx(int source, int character, int kind)
{
    if (g_iCtxDepth >= CTX_MAX)
    {
        // 极端情况下栈溢出，整体重置，避免残留
        LogError("作用域栈溢出，已重置（这是异常情况，请反馈）");
        g_iCtxDepth = 0;
    }

    g_iCtxSource[g_iCtxDepth]      = source;
    g_iCtxChar[g_iCtxDepth]        = character;
    g_iCtxKind[g_iCtxDepth]        = kind;
    g_iCtxPendingChar[g_iCtxDepth] = g_iCapturedChar;
    g_iCtxDepth++;

    g_iCapturedChar = -1;
}

void PopCtx()
{
    if (g_iCtxDepth > 0)
    {
        g_iCtxDepth--;

        // ★ 交接结束：删除本次待注入记录（一次性语义）
        int pending = g_iCtxPendingChar[g_iCtxDepth];
        if (pending >= 0 && pending < CHAR_COUNT)
        {
            g_sPendingModel[pending][0] = '\0';
            g_iPendingTick[pending]     = -1;
            g_iPendingOwner[pending]    = 0;
        }

        g_iCtxPendingChar[g_iCtxDepth] = -1;
        g_iCtxSource[g_iCtxDepth]      = 0;
        g_iCtxChar[g_iCtxDepth]        = -1;
        g_iCtxKind[g_iCtxDepth]        = CTX_NONE;
    }

    // 整个出生流程结束（栈空）：清空日志去重表，下一次出生重新打印
    if (g_iCtxDepth == 0)
    {
        for (int i = 0; i <= MaxClients; i++)
        {
            g_iLoggedInject[i]   = -1;
            g_iLoggedNoChange[i] = -1;
        }
    }
}

/**
 * 记录某实体当前角色所用的真实模型（供之后交接时沿用）
 *
 * 只在角色合法、实体在场、模型非空时记录；
 * 这样自定义模型插件、L4D1 套装等环境下都能保留原有外观。
 */
void CaptureLiveModel(int ent)
{
    if (ent < 1 || ent > MaxClients || !IsClientInGame(ent))
        return;

    // ★ 必须是生还者阵营。
    //   玩家加入感染者后，m_survivorCharacter 仍是旧的角色索引（例如 4 = Bill），
    //   但模型已经换成感染者模型（models/infected/hunter.mdl）。
    //   若不拦住，就会把感染者模型记到生还者角色上，导致下一个该角色的生还者
    //   变成 Hunter 外观。
    if (GetClientTeam(ent) != 2)
        return;

    int character = GetEntProp(ent, Prop_Send, "m_survivorCharacter");
    if (character < 0 || character >= CHAR_COUNT)
        return;

    char model[128];
    GetClientModel(ent, model, sizeof(model));
    if (model[0] == '\0')
        return;

    // ★ 第二道防线：感染者模型目录一律不接受
    if (StrContains(model, "models/infected/", false) != -1)
    {
        if (DebugOn())
            DebugPrint("[IdentityFix] 忽略感染者模型（不入角色缓存）: 角色=%d 模型=%s",
                          character, model);
        return;
    }

    // 记录真实模型，同时学习该角色的自定义模型映射
    int displayChar = ToDisplayChar(character);
    if (displayChar >= 0 && displayChar < CHAR_COUNT)
        LearnKnownModel(displayChar, model);

    strcopy(g_sPendingModel[character], sizeof(g_sPendingModel[]), model);
    g_iPendingTick[character]  = GetGameTickCount();
    g_iPendingOwner[character] = 0;    // ★ 新记录必须重置拥有者
    g_iCapturedChar            = character;

    if (DebugOn())
    {
        char name[32];
        CharNameForIndex(character, name, sizeof(name));
        DebugPrint("[IdentityFix] 记录待注入模型: 角色=%d(%s) 模型=%s（交接结束前有效）",
                      character, name, model);
    }
}

// ============================================================================
//  过渡 / 复活边界
// ============================================================================
public MRESReturn Hook_InputRescue_Pre(int pThis, DHookParam hParams)
{
    if (!Enabled())
        return MRES_Ignored;

    g_bInputRescue  = true;
    g_iRescueTarget = 0;

    if (pThis > 0 && pThis <= 2048)
    {
        int target = -1;

        // Linux: 优先使用 CSurvivorRescue::GetSurvivor SDKCall。
        // Windows: 该函数没有符号/签名时，退回网络属性 m_survivor。
        if (g_hSDK_GetRescueSurvivor != null)
            target = SDKCall(g_hSDK_GetRescueSurvivor, pThis);

        if (target < 1 || target > MaxClients)
            target = GetEntPropEnt(pThis, Prop_Send, "m_survivor");

        if (target >= 1 && target <= MaxClients && IsClientInGame(target))
        {
            g_iRescueTarget = target;

            // 救援柜出生保持当前身份，先清掉可能残留的旧新生还者绑定。
            ReleaseNewChar(target);
            g_bNeedModel[target] = false;

            int c           = GetEntProp(target, Prop_Send, "m_survivorCharacter");
            if (c >= 0 && c < CHAR_COUNT)
            {
                g_iRescueChar[target]     = c;
                g_sRescueModel[target][0] = '\0';
                char model[128];
                GetClientModel(target, model, sizeof(model));
                if (model[0] != '\0' && StrContains(model, "models/infected/", false) == -1)
                {
                    strcopy(g_sRescueModel[target], sizeof(g_sRescueModel[]), model);
                    LearnKnownModel(ToDisplayChar(c), model);
                }
            }

            DebugPrint("[IdentityManager] InputRescue Pre：rescueEnt=%d target=%d alive=%d char=%d model=%s",
                          pThis, target, IsPlayerAlive(target), g_iRescueChar[target], g_sRescueModel[target]);
        }
    }
    return MRES_Ignored;
}

public MRESReturn Hook_InputRescue_Post(int pThis, DHookParam hParams)
{
    if (!Enabled())
        return MRES_Ignored;

    DebugPrint("[IdentityManager] InputRescue Post：rescueEnt=%d target=%d", pThis, g_iRescueTarget);
    if (g_iRescueTarget > 0 && g_iRescueTarget <= MaxClients)
        ClearContextPendingModel(g_iRescueChar[g_iRescueTarget], g_iRescueTarget);
    RequestFrame(Frame_ClearInputRescue, g_iRescueTarget);
    g_bInputRescue = false;
    return MRES_Ignored;
}

public void Frame_ClearInputRescue(int target)
{
    if (target > 0 && target <= MaxClients)
    {
        ClearContextPendingModel(g_iRescueChar[target], target);
        g_iRescueTarget           = 0;
        g_iRescueChar[target]     = -1;
        g_sRescueModel[target][0] = '\0';
    }
}

public MRESReturn Hook_SaveDataRestore_Pre(Address pThis, DHookParam hParams)
{
    int player = hParams.Get(1);
    if (player < 1 || player > MaxClients || !IsClientInGame(player))
        return MRES_Ignored;

    Address save                  = LoadFromAddress(pThis, NumberType_Int32);
    g_bSaveDataRestore[player]    = true;
    g_bPtrHandoff[player]         = false;
    g_iPtrHandoffChar[player]     = -1;
    g_sPtrHandoffModel[player][0] = '\0';

    // ptr 是权威身份来源：取消此前可能已经做出的新生儿决定/交接记录。
    ReleaseNewChar(player);
    g_bNeedModel[player] = false;
    ClearPendingModelsForOwner(player);
    g_iSavedChar[player]     = -1;
    g_sSavedModel[player][0] = '\0';
    g_iSavedTick[player]     = 0;

    char savedModel[128];
    savedModel[0] = '\0';
    int savedChar = -1;
    if (save != Address_Null)
    {
        if (g_hSDK_KeyValues_GetInt != null)
            savedChar = SDKCall(g_hSDK_KeyValues_GetInt, save, "character", -1);
        if (g_hSDK_KeyValues_GetString != null)
            SDKCall(g_hSDK_KeyValues_GetString, save, savedModel, sizeof(savedModel), "ModelName", "");
    }

    // 记录存档模型：PlayerSaveData::Restore 的 RestoreModelData 只会恢复原生
    // SurvivorModels 列表里的模型；自定义路径需要我们在恢复完成后补回。
    g_sRestoreModel[player][0] = '\0';
    g_iRestoreDisplay[player]  = -1;
    if (savedChar >= 0 && savedChar < CHAR_COUNT)
    {
        g_iRestoreDisplay[player] = ToDisplayChar(savedChar);
        if (savedModel[0] != '\0' && StrContains(savedModel, "models/infected/", false) == -1)
        {
            strcopy(g_sRestoreModel[player], sizeof(g_sRestoreModel[]), savedModel);
            LearnKnownModel(g_iRestoreDisplay[player], savedModel);
        }
    }

    DebugPrint("[IdentityManager] PlayerSaveData::Restore Pre：player=%d ptr=%d 当前char=%d ptr.char=%d ptr.model=%s",
                  player, view_as<int>(save),
                  GetEntProp(player, Prop_Send, "m_survivorCharacter"),
                  savedChar, savedModel);
    return MRES_Ignored;
}

public MRESReturn Hook_SaveDataRestore_Post(Address pThis, DHookParam hParams)
{
    int player = hParams.Get(1);
    if (player >= 1 && player <= MaxClients)
    {
        char postModel[128];
        GetClientModel(player, postModel, sizeof(postModel));
        DebugPrint("[IdentityManager] PlayerSaveData::Restore Post：player=%d 当前char=%d 当前model=%s",
                      player, GetEntProp(player, Prop_Send, "m_survivorCharacter"), postModel);

        // fake client / Bot 的 GetClientUserId 可能为 0，不能用 userid 调度，
        // 否则 Frame 永远找不到客户端，g_bSaveDataRestore 会永久保持 true。
        RequestFrame(Frame_ClearSaveDataRestore, player);
    }
    return MRES_Ignored;
}

public void Frame_ClearSaveDataRestore(int client)
{
    if (client < 1 || client > MaxClients || !IsClientInGame(client))
        return;

    bool wasHandoff = g_bPtrHandoff[client];

    g_bSaveDataRestore[client]    = false;
    g_bPtrHandoff[client]         = false;
    g_iPtrHandoffChar[client]     = -1;
    g_sPtrHandoffModel[client][0] = '\0';

    // 过渡中接管 Bot：Post 的交接逻辑已经按接管目标应用模型，不再用存档模型覆盖。
    // 普通存档恢复/非首图团灭恢复：补回配置/存档/已学习到的自定义模型。
    if (!wasHandoff)
        ApplyRestoredModel(client);

    g_sRestoreModel[client][0] = '\0';
    g_iRestoreDisplay[client]  = -1;

    if (DebugOn())
        DebugPrint("[IdentityManager] ptr 清除：ent=%d", client);
}

/**
 * 存档恢复完成后补回模型（不改角色）。
 * 优先级：显式配置模型 > 存档 ModelName（角色匹配时） > 已学习自定义模型。
 */
void ApplyRestoredModel(int client)
{
    if (!Enabled() || client < 1 || client > MaxClients || !IsClientInGame(client))
        return;

    if (GetClientTeam(client) != 2)
        return;

    int character = GetEntProp(client, Prop_Send, "m_survivorCharacter");
    if (character < 0 || character >= CHAR_COUNT)
        return;

    int displayChar = ToDisplayChar(character);
    if (displayChar < 0 || displayChar >= CHAR_COUNT)
        displayChar = character;

    char wantModel[128];
    wantModel[0] = '\0';

    if (g_sConfiguredModels[displayChar][0] != '\0')
    {
        strcopy(wantModel, sizeof(wantModel), g_sConfiguredModels[displayChar]);
    }
    else if (g_iRestoreDisplay[client] == displayChar && g_sRestoreModel[client][0] != '\0')
    {
        strcopy(wantModel, sizeof(wantModel), g_sRestoreModel[client]);
    }
    else if (g_sKnownModels[displayChar][0] != '\0')
    {
        strcopy(wantModel, sizeof(wantModel), g_sKnownModels[displayChar]);
    }

    if (wantModel[0] == '\0')
        return;

    char current[128];
    GetClientModel(client, current, sizeof(current));
    if (strcmp(current, wantModel, false) == 0)
        return;

    if (!EnsureModelPrecached(wantModel))
        return;

    g_bInModelSet = true;
    SetEntityModel(client, wantModel);
    g_bInModelSet = false;

    if (DebugOn())
        DebugPrint("[IdentityManager] 存档恢复后补模型: ent=%d char=%d 模型=%s", client, character, wantModel);
}

public MRESReturn Hook_RoundRespawn_Pre(int pThis)
{
    g_bInRoundRespawn = true;

    if (pThis >= 1 && pThis <= MaxClients)
    {
        g_iRoundRespawnChar[pThis]     = -1;
        g_sRoundRespawnModel[pThis][0] = '\0';
    }

    if (pThis >= 1 && pThis <= MaxClients && IsClientInGame(pThis)
        && GetClientTeam(pThis) == 2)
    {
        // ★ 团灭重启保持当前身份：清掉上一轮可能残留的新生还者绑定，
        //   否则 Post 会按旧 g_iNewChar 把角色改回上一轮的最少重复选择。
        ReleaseNewChar(pThis);
        g_bNeedModel[pThis] = false;

        int c = GetEntProp(pThis, Prop_Send, "m_survivorCharacter");
        if (c >= 0 && c < CHAR_COUNT)
        {
            g_iRoundRespawnChar[pThis]     = c;
            g_sRoundRespawnModel[pThis][0] = '\0';
            char model[128];
            GetClientModel(pThis, model, sizeof(model));
            if (model[0] != '\0' && StrContains(model, "models/infected/", false) == -1)
            {
                strcopy(g_sRoundRespawnModel[pThis], sizeof(g_sRoundRespawnModel[]), model);
                LearnKnownModel(ToDisplayChar(c), model);
            }

            DebugPrint("[IdentityManager] RoundRespawn Pre：ent=%d 保存身份=%d(%s) 模型=%s",
                          pThis, c, g_sCharNames[c], g_sRoundRespawnModel[pThis]);
        }
    }
    return MRES_Ignored;
}

public MRESReturn Hook_RoundRespawn_Post(int pThis)
{
    DebugPrint("[IdentityManager] RoundRespawn Post：ent=%d", pThis);

    if (pThis >= 1 && pThis <= MaxClients)
    {
        ClearContextPendingModel(g_iRoundRespawnChar[pThis], pThis);
        RequestFrame(Frame_ClearRoundRespawn, pThis);
    }

    g_bInRoundRespawn = false;
    return MRES_Ignored;
}

public void Frame_ClearRoundRespawn(int target)
{
    if (target > 0 && target <= MaxClients)
    {
        ClearContextPendingModel(g_iRoundRespawnChar[target], target);
        g_iRoundRespawnChar[target]     = -1;
        g_sRoundRespawnModel[target][0] = '\0';
    }
}

public MRESReturn Hook_ChangeLevelNow_Post(Address pThis)
{
    g_bPendingTransition = true;
    DebugPrint("[IdentityManager] 过渡预标记：InfoChangelevel::ChangeLevelNow");
    return MRES_Ignored;
}

public MRESReturn Hook_TransitionStart_Post()
{
    // 没有 l4d2_transition_wrest_fix 时，引擎可能在 Restore 完成后
    // 才调用 CreateInfoTransitioningPlayers；此时 IsInTransition 仍为 1，
    // 不能把它当成一次新的过渡，否则会永久卡在过渡状态。
    if (g_bTransitionCompleted)
    {
        if (DebugOn())
            DebugPrint("[IdentityManager] 过渡已完成，忽略迟到的 CreateInfoTransitioningPlayers");
        return MRES_Ignored;
    }

    if (DebugOn())
        DebugPrint("[IdentityManager] 过渡判定：CreateInfo IsInTransition=%d", IsInTransition());

    if (!IsInTransition())
        return MRES_Ignored;
    if (!g_bInTransition)
    {
        g_bInTransition = true;
        DebugPrint("[IdentityManager] 过渡进入：CreateInfoTransitioningPlayers");
    }
    return MRES_Ignored;
}

public MRESReturn Hook_TransitionEnd_Post()
{
    if (g_bInTransition)
    {
        g_bInTransition = false;
        g_bTransitionCompleted = true;
        DebugPrint("[IdentityManager] 过渡退出：FillRemainingSurvivorTeamSlotsWithBots");
    }
    return MRES_Ignored;
}

public MRESReturn Hook_TransitionRestore_Pre()
{
    if (g_bTransitionCompleted)
        return MRES_Ignored;

    if (DebugOn())
        DebugPrint("[IdentityManager] 过渡判定：Restore IsInTransition=%d", IsInTransition());

    if (!IsInTransition())
        return MRES_Ignored;
    if (!g_bInTransition)
    {
        g_bInTransition = true;
        DebugPrint("[IdentityManager] 过渡进入：RestoreTransitionedSurvivorBots");
    }
    else
    {
        DebugPrint("[IdentityManager] 过渡恢复阶段：RestoreTransitionedSurvivorBots");
    }
    return MRES_Ignored;
}

public MRESReturn Hook_TransitionRestore_Post()
{
    if (g_bInTransition)
    {
        g_bInTransition = false;
        g_bTransitionCompleted = true;
        DebugPrint("[IdentityManager] 过渡退出：RestoreTransitionedSurvivorBots");
    }
    return MRES_Ignored;
}

public MRESReturn Hook_OnRevivedByDefib_Pre(int pThis, DHookParam hParams)
{
    if (!Enabled() || pThis < 1 || pThis > MaxClients)
        return MRES_Ignored;

    CleanupExpiredPendingModels();
    // 除颤器 Spawn 要保持当前身份，先清掉可能残留的旧新生还者绑定。
    ReleaseNewChar(pThis);
    g_bNeedModel[pThis] = false;

    // 记录当前模型：Spawn 可能把自定义/轻量模型重置为默认模型，Post 用 pending 补回。
    int c = GetEntProp(pThis, Prop_Send, "m_survivorCharacter");
    if (c >= 0 && c < CHAR_COUNT)
    {
        char model[128];
        GetClientModel(pThis, model, sizeof(model));
        if (model[0] != '\0' && StrContains(model, "models/infected/", false) == -1)
        {
            LearnKnownModel(ToDisplayChar(c), model);
            SeedPendingModel(c, model);
            g_bNeedModel[pThis] = true;
        }
    }

    g_bReviveSkip[pThis] = true;

    // OnRevivedByDefibrillator 会同步 Spawn 完成出生；下一帧兜底清除跳过标记，
    // 避免 player_spawn 事件 userid 无效时 g_bReviveSkip 永久残留。
    RequestFrame(Frame_ClearReviveSkip, pThis);

    DebugPrint("[IdentityManager] 除颤器复活：ent=%d，跳过下一次身份修改", pThis);
    return MRES_Ignored;
}

// ============================================================================
//  ReplaceWithBot：玩家闲置 → bot 继承【玩家】的身份
// ============================================================================
public MRESReturn Hook_ReplaceWithBot_Pre(int pThis, DHookReturn hReturn, DHookParam hParams)
{
    if (!Enabled() || pThis < 1 || pThis > MaxClients || !IsClientInGame(pThis))
    {
        PushCtx(0, -1, CTX_NONE);
        return MRES_Ignored;
    }

    // ★ 只处理真人玩家。
    //   ReplaceWithBot 也会对 bot 自身触发（引擎内部流程的副作用），
    //   此时 bot 的 m_survivorCharacter 往往是有效值，若被记录成
    //   "下一个新生还者应使用的身份"，就会让之后创建的无关生还者
    //   变成同一个角色（角色重复）。
    if (IsFakeClient(pThis))
    {
        PushCtx(0, -1, CTX_NONE);
        return MRES_Ignored;
    }

    // ★ 本插件只管理生还者身份与模型：感染者一律不介入。
    //   玩家加入感染者后 m_survivorCharacter 仍是旧值，若在此记录，
    //   就会把"感染者身上的角色索引"当成下一个生还者要沿用的身份。
    if (GetClientTeam(pThis) != 2)
    {
        if (DebugOn())
            DebugPrint("[IdentityFix] ReplaceWithBot: client=%d 不在生还者阵营(team=%d)，忽略",
                          pThis, GetClientTeam(pThis));

        PushCtx(0, -1, CTX_NONE);
        return MRES_Ignored;
    }

    // ★ 只在【顶层调用】时记录。
    //
    //   TakeOverBot 的流程内部还会再次触发 ReplaceWithBot（嵌套调用）。
    //   那一刻玩家的 m_survivorCharacter 仍是"上一段身份"（例如闲置前是 Nick），
    //   并不是本次接管目标的身份（例如 Rochelle）。把它记成
    //   "下一个新生还者应使用的身份"，就会污染之后创建的无关生还者。
    if (g_iCtxDepth > 0)
    {
        int top = g_iCtxDepth - 1;

        // Windows 的 ChangeTeam Pre 可能先为同一玩家压入 CTX_BOT_ONLY；
        // 如果该构建的 ReplaceWithBot 未内联，这里会嵌套进入。
        // 此时复制顶层上下文配对 Post，不能压 CTX_NONE，否则交接身份/模型会被吞掉。
        if (g_iCtxKind[top] == CTX_BOT_ONLY && g_iCtxSource[top] == pThis
            && g_iCtxChar[top] >= 0 && g_iCtxChar[top] < CHAR_COUNT)
        {
            PushCtx(g_iCtxSource[top], g_iCtxChar[top], CTX_BOT_ONLY);

            if (DebugOn())
                DebugPrint("[IdentityFix] ReplaceWithBot: client=%d 命中 ChangeTeam 交接上下文，复制上下文（栈深=%d）",
                              pThis, g_iCtxDepth);
            return MRES_Ignored;
        }

        if (DebugOn())
            DebugPrint("[IdentityFix] ReplaceWithBot: client=%d 嵌套调用（栈深=%d），不记录",
                          pThis, g_iCtxDepth);

        PushCtx(0, -1, CTX_NONE);
        return MRES_Ignored;
    }

    int character = GetEntProp(pThis, Prop_Send, "m_survivorCharacter");

    // 角色非法（8 = 未指定）或发起者是 bot（bot 也会走这里，属副作用），不记录
    if (character < 0 || character >= CHAR_COUNT)
    {
        if (DebugOn())
            DebugPrint("[IdentityFix] ReplaceWithBot: client=%d 角色非法(%d)，不记录", pThis, character);

        PushCtx(0, -1, CTX_NONE);
        return MRES_Ignored;
    }

    // ★ 交接前记录玩家真实模型，供接手它的 Bot 沿用
    CaptureLiveModel(pThis);

    PushCtx(pThis, character, CTX_BOT_ONLY);

    if (DebugOn())
    {
        char name[32];
        CharNameForIndex(character, name, sizeof(name));
        DebugPrint("[IdentityFix] ReplaceWithBot: client=%d 身份=%d(%s) → 新 bot 将使用该身份",
                      pThis, character, name);
    }

    return MRES_Ignored;
}

public MRESReturn Hook_ReplaceWithBot_Post(int pThis, DHookReturn hReturn, DHookParam hParams)
{
    PopCtx();
    return MRES_Ignored;
}

// ============================================================================
//  ChangeTeam：Windows 的 ReplaceWithBot 内联入口
// ============================================================================
public MRESReturn Hook_ChangeTeam_Pre(int pThis, DHookParam hParams)
{
    if (!Enabled())
        return MRES_Ignored;

    if (pThis < 1 || pThis > MaxClients || !IsClientInGame(pThis))
    {
        PushCtx(0, -1, CTX_NONE);
        return MRES_Ignored;
    }

    int targetTeam = hParams.Get(1);
    int oldTeam    = GetClientTeam(pThis);

    g_bSkipCTChangeTeamCtx[pThis] = false;

    // 直接加入生还者：提前登记，并且不要 PushCtx。
    // 否则 SetCharacter 会在 CTX_NONE 作用域里被静默跳过。
    if (!IsFakeClient(pThis) && targetTeam == 2 && oldTeam != 2)
    {
        g_bDirectJoinPending[pThis]   = true;
        g_bSkipCTChangeTeamCtx[pThis] = true;
        return MRES_Ignored;
    }

    // fake client 不在这里记录身份，也不 PushCtx。
    // Windows 的 NextBotCreatePlayerBot 会以 fake client 进入 TakeOverBot /
    // ChangeTeam，如果在这些路径里 PushCtx 而 Post 没有成对执行，
    // 会把 g_iCtxDepth 永久抬高，后续 SetCharacter 会被 CTX_NONE 静默吃掉。
    if (IsFakeClient(pThis))
        return MRES_Ignored;

    if (oldTeam != 2 || g_iCtxDepth > 0)
    {
        PushCtx(0, -1, CTX_NONE);
        return MRES_Ignored;
    }

    if (targetTeam == 2)
    {
        PushCtx(0, -1, CTX_NONE);
        return MRES_Ignored;
    }

    // 注意：jointeam3 的返回身份记录(g_iSavedChar)与这里的“离队替换 Bot”是两件事。
    // 即使有返回记录，也仍要为被替换出的 Bot 建立交接上下文，否则自定义模型会丢失。

    int character = GetEntProp(pThis, Prop_Send, "m_survivorCharacter");
    if (character < 0 || character >= CHAR_COUNT)
    {
        PushCtx(0, -1, CTX_NONE);
        return MRES_Ignored;
    }

    CaptureLiveModel(pThis);
    PushCtx(pThis, character, CTX_BOT_ONLY);

    if (DebugOn())
    {
        char name[32];
        CharNameForIndex(character, name, sizeof(name));
        DebugPrint("[IdentityManager] ChangeTeam(Windows): client=%d team=%d 身份=%d(%s) → 新 bot 将使用该身份",
                      pThis, targetTeam, character, name);
    }
    return MRES_Ignored;
}

public MRESReturn Hook_ChangeTeam_Post(int pThis, DHookParam hParams)
{
    if (!Enabled())
        return MRES_Ignored;

    // 与 Pre 的直接加入分支对应：没有 PushCtx。
    if (pThis >= 1 && pThis <= MaxClients && g_bSkipCTChangeTeamCtx[pThis])
    {
        g_bSkipCTChangeTeamCtx[pThis] = false;
        return MRES_Ignored;
    }

    // 与 Pre 的 fake client 分支对应：fake client 没有 PushCtx。
    if (pThis >= 1 && pThis <= MaxClients && IsFakeClient(pThis))
        return MRES_Ignored;

    PopCtx();
    return MRES_Ignored;
}

/**
 * Windows 内联 ChangeTeam / fake client 初始化没有经过 SetCharacter 时，
 * 在阵营变更完成后的下一帧补一次身份和模型。
 */
void QueueIdentityAssignment(int client)
{
    if (client < 1 || client > MaxClients || !IsClientInGame(client))
        return;

    if (g_bIdentityAssignQueued[client])
        return;

    g_bIdentityAssignQueued[client] = true;

    if (DebugOn())
        DebugPrint("[IdentityFix] QueueIdentityAssignment: client=%d", client);

    // 直接传实体索引：个别 fake client 的 GetClientUserId 可能为 0。
    RequestFrame(Frame_ApplyIdentityAssignment, client);
}

/**
 * 所有队伍变更最终都会进入 CCSPlayer::ChangeTeam。
 * Windows 的 NextBotCreatePlayerBot fake client 只走这条路径，
 * 不会进入 CTerrorPlayer::ChangeTeam，也不一定进入 SetCharacter。
 *
 * Pre 中直接排下一帧检查；不依赖 Post，因为其它插件也可能用
 * DynamicDetour 拦截同一个函数。
 */
public MRESReturn Hook_CCSChangeTeam_Pre(int pThis, DHookParam hParams)
{
    if (!Enabled() || pThis < 1 || pThis > MaxClients || !IsClientInGame(pThis))
        return MRES_Ignored;

    int targetTeam = hParams.Get(1);
    int oldTeam    = GetClientTeam(pThis);

    if (targetTeam == 2 && (oldTeam != 2 || IsFakeClient(pThis)))
    {
        if (oldTeam != 2)
            g_bDirectJoinPending[pThis] = true;

        if (DebugOn())
            DebugPrint("[IdentityFix] CCSChangeTeam: client=%d old=%d target=%d fake=%d",
                          pThis, oldTeam, targetTeam, IsFakeClient(pThis) ? 1 : 0);

        QueueIdentityAssignment(pThis);
    }

    return MRES_Ignored;
}

public void Frame_ApplyIdentityAssignment(int client)
{
    if (client < 1 || client > MaxClients)
        return;

    g_bIdentityAssignQueued[client] = false;
    g_bDirectJoinPending[client]    = false;
    g_bSkipCTChangeTeamCtx[client]  = false;

    if (DebugOn())
        DebugPrint("[IdentityFix] Frame_ApplyIdentityAssignment: ent=%d team=%d newChar=%d engine=%d fake=%d",
                      client, GetClientTeam(client), g_iNewChar[client],
                      g_bEngineIdentitySet[client] ? 1 : 0, IsFakeClient(client) ? 1 : 0);

    if (!Enabled() || !IsClientInGame(client) || GetClientTeam(client) != 2)
        return;

    // 过渡 / 交接作用域 / jointeam3 记录/恢复上下文：由各自专用逻辑负责，兜底不改写。
    if (g_bInTransition || IsInTransition() || g_iCtxDepth > 0 || g_iSavedChar[client] >= 0)
        return;

    // 引擎已经进入过 SetCharacter 出生流程：不再用兜底覆盖。
    // 包括：Linux 正常出生、玩家接管 Bot、玩家离开后承接 Bot。
    if (g_bEngineIdentitySet[client])
        return;

    // 这些上下文中的身份由过渡/恢复/复活逻辑负责，不能在这里改写。
    if (g_bSaveDataRestore[client] || g_bPtrHandoff[client])
        return;
    if (g_bInRoundRespawn || g_bReviveSkip[client] || g_bInputRescue)
        return;

    // 早期注入已经决定了角色，但引擎没有进入 SetCharacter：
    // 不改角色属性（避免出生后重建动画），只按已决定角色补模型/名字。
    if (g_iNewChar[client] >= 0)
    {
        int displayChar  = g_iNewChar[client];
        int engineChar   = ToEngineChar(displayChar);
        g_bNeedModel[client] = false;

        char model[128];
        ResolveModelForIndex(displayChar, model, sizeof(model));

        if (!EnsureModelPrecached(model))
        {
            DefaultModelForIndex(displayChar, model, sizeof(model));
            if (!EnsureModelPrecached(model))
            {
                SyncBotNameToCharacter(client, engineChar);
                return;
            }
        }

        char current[128];
        GetClientModel(client, current, sizeof(current));
        if (strcmp(current, model, false) != 0)
        {
            g_bInModelSet = true;
            SetEntityModel(client, model);
            g_bInModelSet = false;
        }

        SyncBotNameToCharacter(client, engineChar);
        return;
    }

    int chosen = LeastCharFor(client);
    if (chosen < 0 || chosen >= CHAR_COUNT)
        return;

    char model[128];
    ResolveModelForIndex(chosen, model, sizeof(model));
    if (!EnsureModelPrecached(model))
    {
        DefaultModelForIndex(chosen, model, sizeof(model));
        if (!EnsureModelPrecached(model))
            return;
    }

    g_iNewChar[client]   = chosen;
    g_fNewCharAt[client] = GetGameTime();

    int engineChar = ToEngineChar(chosen);
    SetEntProp(client, Prop_Send, "m_survivorCharacter", engineChar);

    g_bInModelSet = true;
    SetEntityModel(client, model);
    g_bInModelSet = false;

    // 按实际名字判断是否需要改名，避免即使名字已正确也触发 userinfo 更新。
    SyncBotNameToCharacter(client, engineChar);

    if (DebugOn())
    {
        char name[32];
        CharNameForIndex(chosen, name, sizeof(name));
        DebugPrint("[IdentityFix] Frame_Apply 补新生还者：ent=%d fake=%d 决定最少重复角色 %d(%s)",
                      client, IsFakeClient(client) ? 1 : 0, chosen, name);
    }
}


// ============================================================================
//  TakeOverBot：玩家接管 bot → 玩家继承【被接管 bot】的身份
// ============================================================================
/**
 * 找出"即将被该玩家接管"的生还者 Bot。
 *
 * ★ 不能用 m_hObserverTarget：
 *   玩家在旁观时可能正在观战 A，但接管时实际拿到的是引擎/插件选中的 B。
 *   用观察目标判断会把玩家改成 A 的身份。
 *
 * ★ 可靠依据：接管前会先执行 SetHumanSpec(bot, client)，
 *   它会把该 Bot 的 m_humanSpectatorUserID 设成这个玩家的 userid。
 *   因此扫描一遍生还者 Bot，谁的 m_humanSpectatorUserID 等于本玩家，
 *   谁就是本次要被接管的目标。
 *
 * @return 目标 Bot 的客户端索引；找不到返回 0
 */
int FindTakeOverTargetBot(int client)
{
    int userid = GetClientUserId(client);
    if (userid <= 0)
        return 0;

    for (int i = 1; i <= MaxClients; i++)
    {
        if (i == client)
            continue;

        if (!IsClientInGame(i) || !IsFakeClient(i) || GetClientTeam(i) != 2)
            continue;

        // 该 Bot 是否已被附加到这个玩家身上
        if (GetEntProp(i, Prop_Send, "m_humanSpectatorUserID") == userid)
            return i;
    }

    return 0;
}

/**
 * 查找“观战中的 Bot 死亡后由该玩家接手”的目标 Bot。
 *
 * 源码 SurvivorBot::Event_Killed：若 Bot 有观战者，会先把 Bot 切到旁观，
 * 再直接 humanSpectator->HandleCommand_JoinTeam(TEAM_SURVIVOR, deadCharacter)，
 * 不经过 CTerrorPlayer::TakeOverBot。此时死亡 Bot 的 m_humanSpectatorUserID
 * 仍指向该玩家，且已不在生还者队伍/已死亡。
 *
 * @return 死亡的预留 Bot 客户端索引；没有返回 0
 */
int FindDeadTakeoverBot(int client)
{
    int userid = GetClientUserId(client);
    if (userid <= 0)
        return 0;

    for (int i = 1; i <= MaxClients; i++)
    {
        if (i == client || !IsClientInGame(i) || !IsFakeClient(i))
            continue;

        if (GetEntProp(i, Prop_Send, "m_humanSpectatorUserID") != userid)
            continue;

        // 正常存活 Bot 的接管由 TakeOverBot 上下文处理；这里只匹配死亡/已离队 Bot
        if (GetClientTeam(i) == 2 && IsPlayerAlive(i))
            continue;

        int c = GetEntProp(i, Prop_Send, "m_survivorCharacter");
        if (c >= 0 && c < CHAR_COUNT)
            return i;
    }

    return 0;
}

/**
 * 观战 Bot 死亡接管：继承死亡 Bot 的角色与模型，避免被当成“全新出生”改成最少重复角色。
 */
void PreserveDeadBotTakeover(int client)
{
    if (!Enabled() || client < 1 || client > MaxClients || !IsClientInGame(client))
        return;

    if (IsFakeClient(client) || GetClientTeam(client) == 2)
        return;

    if (g_iCtxDepth > 0 || g_iSavedChar[client] >= 0)
        return;

    if (g_bInTransition || IsInTransition() || g_bSaveDataRestore[client]
        || g_bInRoundRespawn || g_bInputRescue || g_bReviveSkip[client])
        return;

    int target = FindDeadTakeoverBot(client);
    if (target <= 0)
        return;

    int character = GetEntProp(target, Prop_Send, "m_survivorCharacter");
    if (character < 0 || character >= CHAR_COUNT)
        return;

    int displayChar = ToDisplayChar(character);
    if (displayChar < 0 || displayChar >= CHAR_COUNT)
        return;

    char model[128];
    GetClientModel(target, model, sizeof(model));

    // 清掉旧绑定，按目标 Bot 的身份进入后续 SetCharacter 流程
    ReleaseNewChar(client);
    g_iNewChar[client]   = displayChar;
    g_fNewCharAt[client] = GetGameTime();
    g_bNeedModel[client] = true;

    if (model[0] != '\0' && StrContains(model, "models/infected/", false) == -1)
    {
        LearnKnownModel(displayChar, model);
        SeedPendingModel(character, model);
    }

    if (DebugOn())
    {
        char name[32];
        CharNameForIndex(displayChar, name, sizeof(name));
        DebugPrint("[IdentityFix] 观战 Bot 死亡接管：ent=%d 继承 Bot=%d 身份=%d(%s) 模型=%s",
                      client, target, displayChar, name,
                      (model[0] != '\0') ? model : "(无)");
    }
}

public MRESReturn Hook_TakeOverBot_Pre(int pThis, DHookReturn hReturn, DHookParam hParams)
{
    if (!Enabled())
        return MRES_Ignored;

    if (pThis < 1 || pThis > MaxClients || !IsClientInGame(pThis))
    {
        PushCtx(0, -1, CTX_NONE);
        return MRES_Ignored;
    }

    // Windows 的 NextBotCreatePlayerBot 会让 fake client 进入 TakeOverBot。
    // 这不是真人接管，也不在这里 PushCtx；否则 Post 没成对执行时
    // 会把上下文栈永久抬高，导致后续 SetCharacter 被 CTX_NONE 静默跳过。
    if (IsFakeClient(pThis))
        return MRES_Ignored;

    // 以"即将被接管的 Bot"的身份为准
    int target = FindTakeOverTargetBot(pThis);

    // ★ 接管前记录该 Bot 的真实模型，供接管它的玩家沿用
    if (target > 0)
        CaptureLiveModel(target);
    int character = -1;

    if (target > 0)
    {
        int tc = GetEntProp(target, Prop_Send, "m_survivorCharacter");
        if (tc >= 0 && tc < CHAR_COUNT)
            character = tc;
    }

    // 找不到目标就不介入，交给引擎，避免用错误的身份覆盖
    if (character < 0)
    {
        // 旁观者按住左键会反复触发 TakeOverBot，日志做 3 秒节流
        if (DebugOn() && GetGameTime() - g_fTakeOverLogAt[pThis] >= 3.0)
        {
            g_fTakeOverLogAt[pThis] = GetGameTime();
            DebugPrint("[IdentityFix] TakeOverBot: client=%d 未找到被接管的 Bot，不注入", pThis);
        }

        PushCtx(0, -1, CTX_NONE);
        return MRES_Ignored;
    }

    // ★ 新接管以被接管 Bot 的身份为准：
    //   同帧内玩家可能刚触发过 jointeam3（尤其被拒绝时），必须丢弃那条旧记录，
    //   否则 SetCharacter Pre 会把旧身份套到新 Bot 上。
    if (g_iSavedChar[pThis] >= 0)
    {
        if (DebugOn())
            DebugPrint("[IdentityFix] TakeOverBot: 清除残留 jointeam3 记录 ent=%d saved=%d（新接管优先）",
                          pThis, g_iSavedChar[pThis]);
        ClearJoinTeam3Record(pThis);
    }

    PushCtx(pThis, character, CTX_SOURCE_ONLY);

    // ptr 恢复期间发生接管：不能把这次接管身份丢掉，否则会退回引擎默认角色。
    if (g_bSaveDataRestore[pThis])
    {
        g_bPtrHandoff[pThis]         = true;
        g_iPtrHandoffChar[pThis]     = character;
        g_sPtrHandoffModel[pThis][0] = '\0';
        if (target > 0)
        {
            char model[128];
            GetClientModel(target, model, sizeof(model));
            if (model[0] != '\0' && StrContains(model, "models/infected/", false) == -1)
                strcopy(g_sPtrHandoffModel[pThis], sizeof(g_sPtrHandoffModel[]), model);
        }
        DebugPrint("[IdentityManager] ptr 恢复中接管 Bot：ent=%d 保留接管身份=%d(%s)",
                      pThis, character, g_sCharNames[character]);
    }

    if (DebugOn())
    {
        char name[32];
        CharNameForIndex(character, name, sizeof(name));
        DebugPrint("[IdentityFix] TakeOverBot: client=%d 接管目标 Bot=%d → 玩家将使用身份 %d(%s)",
                      pThis, target, character, name);
    }

    return MRES_Ignored;
}

public MRESReturn Hook_TakeOverBot_Post(int pThis, DHookReturn hReturn, DHookParam hParams)
{
    if (!Enabled())
        return MRES_Ignored;

    // 与 Pre 的 fake client 分支对应：fake client 没有 PushCtx。
    if (pThis >= 1 && pThis <= MaxClients && IsFakeClient(pThis))
        return MRES_Ignored;

    PopCtx();
    RepairInfectedModelOnSurvivor(pThis, "TakeOverBot_Post");
    return MRES_Ignored;
}

void RepairInfectedModelOnSurvivor(int client, const char[] reason)
{
    if (!Enabled() || g_bInModelSet || client < 1 || client > MaxClients || !IsClientInGame(client))
        return;
    if (GetClientTeam(client) != 2 || !IsPlayerAlive(client))
        return;

    char current[128];
    GetClientModel(client, current, sizeof(current));
    if (current[0] != '\0' && StrContains(current, "models/infected/", false) == -1)
        return;

    int character = GetEntProp(client, Prop_Send, "m_survivorCharacter");
    if (character < 0 || character >= CHAR_COUNT)
        character = 0;

    int displayChar = ToDisplayChar(character);
    if (displayChar < 0 || displayChar >= CHAR_COUNT)
        displayChar = character;

    char wantModel[128];
    ResolveModelForIndex(displayChar, wantModel, sizeof(wantModel));
    if (!EnsureModelPrecached(wantModel))
    {
        DefaultModelForIndex(displayChar, wantModel, sizeof(wantModel));
        if (!EnsureModelPrecached(wantModel))
            return;
    }

    g_bInModelSet = true;
    SetEntityModel(client, wantModel);
    g_bInModelSet = false;

    if (DebugOn())
        DebugPrint("[IdentityFix] 修复残余感染者/空模型（%s）：ent=%d char=%d %s -> %s",
                      reason, client, character, current, wantModel);
}

// ============================================================================
//  新生还者：最少重复角色决定
// ============================================================================
/**
 * 全新的生还者出生时，按"重复次数最少"决定角色并注入。
 *
 * 触发范围（★ 只对全新出生）：
 *   · 不属于 ReplaceWithBot / TakeOverBot / jointeam3 的作用域（ctx==0）
 *   · 没有 jointeam3 的待用记录（前面已处理）
 *   · 玩家当前在生还者阵营
 *
 * 本插件在出生期按相近规则决定角色；l4d2_survivor_identity_setleast 仍独立负责
 * 运行时的 sm_setleast，两者各自生效、互不调用：
 *   环境1 二代地图                        → 0,1,2,3,4,5,6,7
 *   环境2 一代地图（角色池未修改）        → 7,6,5,4,3,2,1,0
 *   环境3 一代地图（角色池改为二代）      → 0,1,2,3,4,5,6,7
 *   l4d1_home=1 且地图原本是一代图       → 4,5,6,7,0,1,2,3
 *
 * @return  true = 已用 DHookSetParam 修改 SetCharacter 角色参数；
 *          调用者必须返回 MRES_ChangedOverride 才会让参数修改生效。
 */
bool DecideNewSurvivor(int client, DHookParam hParams)
{
    if (g_cvSetLeast == null || !g_cvSetLeast.BoolValue)
        return false;

    // 先清理超时/失效的绑定，避免出生失败导致角色被永久占用
    CleanupNewCharBindings();

    if (g_iNewChar[client] < 0)
    {
        int chosen           = LeastCharFor(client);

        g_iNewChar[client]   = chosen;
        g_fNewCharAt[client] = GetGameTime();

        if (DebugOn())
        {
            char name[32];
            CharNameForIndex(chosen, name, sizeof(name));
            DebugPrint("[IdentityFix] 新生还者：ent=%d 决定最少重复角色 %d(%s)", client, chosen, name);
        }
    }

    int displayChar = g_iNewChar[client];
    if (displayChar < 0 || displayChar >= CHAR_COUNT)
        return false;

    int engineChar = ToEngineChar(displayChar);
    int current    = hParams.Get(1);
    bool changed   = false;

    // ★ 引擎在一次出生里会多次调用 SetCharacter（每次都会重置角色），
    //   因此只要还没被释放，就每次都把它改回我们决定的身份。
    if (current != engineChar)
    {
        DHookSetParam(hParams, 1, engineChar);
        changed = true;
        g_iInjectTotal++;

        if (DebugOn())
        {
            char name[32];
            CharNameForIndex(displayChar, name, sizeof(name));
            DebugPrint("[IdentityFix] 新生还者：ent=%d 注入最少重复角色 %d(%s)（引擎索引=%d，当前=%d）",
                          client, displayChar, name, engineChar, current);
        }
    }

    // 不再预种默认模型：SetCharacter Post 会用 DefaultModelForIndex 补齐。
    // 预种会在新生儿路径留下无人消费的 pending。
    g_bNeedModel[client] = true;
    return changed;
}

/**
 * 给 Bot 改名，使其名称与角色一致。
 */
void RenameBotToCharacter(int client, int displayChar)
{
    if (client < 1 || client > MaxClients || !IsClientInGame(client))
        return;

    if (!IsFakeClient(client))
        return;

    if (displayChar < 0 || displayChar >= CHAR_COUNT)
        return;

    char wantName[32];
    CharNameForIndex(displayChar, wantName, sizeof(wantName));

    if (DebugOn())
    {
        char oldName[64];
        GetClientName(client, oldName, sizeof(oldName));
        DebugPrint("[IdentityFix] Bot 改名: ent=%d \"%s\" -> \"%s\"",
                      client, oldName, wantName);
    }

    g_bBlockUserMsg = true;
    SetClientInfo(client, "name", wantName);
    g_bBlockUserMsg        = false;
}

/**
 * 给 Bot 排一次“下一帧名字校验”。
 * 引擎在同一出生里会多次调用 SetCharacter，并可能把名字暂时设回旧角色；
 * 这里只用一个每客户端标记合并本帧所有请求，下一帧按最终角色校正一次。
 */
void RequestBotNameSync(int client)
{
    if (client < 1 || client > MaxClients)
        return;

    if (g_bBotNameSyncQueued[client])
        return;

    g_bBotNameSyncQueued[client] = true;
    RequestFrame(Frame_SyncBotName, client);
}

/**
 * 下一帧统一检查 Bot 实际名字；不一致才改名。
 * 同一次出生里的两次 SetCharacter、player_spawn 会合并到这一次检查。
 */
public void Frame_SyncBotName(int client)
{
    if (client < 1 || client > MaxClients)
        return;

    g_bBotNameSyncQueued[client] = false;

    if (!Enabled() || !IsClientInGame(client) || !IsFakeClient(client) || GetClientTeam(client) != 2)
        return;

    int engineChar = GetEntProp(client, Prop_Send, "m_survivorCharacter");
    if (engineChar < 0 || engineChar >= CHAR_COUNT)
        return;

    int displayChar = ToDisplayChar(engineChar);
    if (displayChar < 0 || displayChar >= CHAR_COUNT)
        return;

    char wantName[32];
    CharNameForIndex(displayChar, wantName, sizeof(wantName));

    char currentName[64];
    if (GetClientName(client, currentName, sizeof(currentName))
        && strcmp(currentName, wantName, false) == 0)
        return;

    RenameBotToCharacter(client, displayChar);
}

/**
 * Bot 的名字同步入口：只排下一帧校验，不在这里立即改名。
 * 这样一次出生里的多次 SetCharacter 只会触发一次实际改名。
 */
void SyncBotNameToCharacter(int client, int engineChar)
{
    if (client < 1 || client > MaxClients || !IsClientInGame(client) || !IsFakeClient(client))
        return;

    int displayChar = ToDisplayChar(engineChar);
    if (displayChar < 0 || displayChar >= CHAR_COUNT)
        return;

    RequestBotNameSync(client);
}

/**
 * 屏蔽 Bot 改名产生的 #Cstrike_Name_Change 提示
 */
public Action umSayText2(UserMsg msg_id, BfRead msg, const int[] players, int playersNum, bool reliable, bool init)
{
    if (!g_bBlockUserMsg)
        return Plugin_Continue;

    msg.ReadByte();
    msg.ReadByte();

    char buffer[254];
    msg.ReadString(buffer, sizeof(buffer), true);

    if (strcmp(buffer, "#Cstrike_Name_Change") == 0)
        return Plugin_Handled;

    return Plugin_Continue;
}

/**
 * 释放某个客户端的新生还者绑定
 */
void ReleaseNewChar(int client)
{
    if (client < 1 || client > MaxClients)
        return;

    g_iNewChar[client]   = -1;
    g_fNewCharAt[client] = 0.0;
}

void ReleaseAllNewChar()
{
    for (int i = 1; i <= MaxClients; i++)
        ReleaseNewChar(i);
}

/**
 * 绑定维护：超时 / 已离开生还者 / 已掉线 → 释放
 */
void CleanupNewCharBindings()
{
    float now  = GetGameTime();

    // 顺带清理过期的待注入模型，避免出生时出现"帧龄=2445"这类噪声
    int   tick = GetGameTickCount();
    for (int c = 0; c < CHAR_COUNT; c++)
    {
        if (g_iPendingTick[c] >= 0 && (tick - g_iPendingTick[c]) > PENDING_SAFE_TICKS)
        {
            g_sPendingModel[c][0] = '\0';
            g_iPendingTick[c]     = -1;
            g_iPendingOwner[c]    = 0;
        }
    }

    for (int i = 1; i <= MaxClients; i++)
    {
        if (g_iNewChar[i] < 0)
            continue;

        if (!IsClientInGame(i)
            || GetClientTeam(i) != 2
            || (now - g_fNewCharAt[i]) > NEWCHAR_BIND_SECONDS)
        {
            ReleaseNewChar(i);
        }
    }
}

public void Event_PlayerSpawn(Event event, const char[] name, bool dontBroadcast)
{
    int client = GetClientOfUserId(event.GetInt("userid"));
    if (client <= 0 || client > MaxClients)
        return;

    // 出生完成后统一排一次下一帧 Bot 名字校验：同一次出生里的多次
    // SetCharacter / 玩家出生事件会合并成一次改名。
    if (IsFakeClient(client))
        RequestBotNameSync(client);

    if (!g_bReviveSkip[client])
        return;

    // 复活出生事件完成后再下一帧清除；直接传实体索引，避免个别 fake client
    // 的 GetClientUserId 为 0 时 Frame 找不到客户端、跳过标记永久残留。
    RequestFrame(Frame_ClearReviveSkip, client);
}

public void Frame_ClearReviveSkip(int client)
{
    if (client > 0 && client <= MaxClients)
        g_bReviveSkip[client] = false;
}

public void Event_PlayerDeath(Event event, const char[] name, bool dontBroadcast)
{
    int client = GetClientOfUserId(event.GetInt("userid"));
    if (client > 0)
    {
        g_bEngineIdentitySet[client] = false;
        ReleaseNewChar(client);
    }
}

public void Event_PlayerTeam(Event event, const char[] name, bool dontBroadcast)
{
    int client = GetClientOfUserId(event.GetInt("userid"));
    if (client <= 0)
        return;

    if (event.GetInt("team") != 2)
    {
        g_bEngineIdentitySet[client] = false;
        ReleaseNewChar(client);
    }
}

/**
 * 回合重启（包含团灭重启）开始前清理上一轮的新生还者绑定。
 * 团灭重启走 RoundRespawn 保持当前身份，旧 g_iNewChar 若残留会在 Post 覆盖它，
 * 表现为 Bot 从 Bill/Zoey/Francis/Louis 变成 Rochelle/Coach/Ellis。
 */
public void Event_RoundStartPre(Event event, const char[] name, bool dontBroadcast)
{
    // 回合重启不应带着上一回合的作用域栈/jointeam3 记录进入新出生
    g_iCtxDepth = 0;
    g_iCapturedChar = -1;
    for (int i = 0; i < CTX_MAX; i++)
    {
        g_iCtxSource[i]      = 0;
        g_iCtxChar[i]        = -1;
        g_iCtxKind[i]        = CTX_NONE;
        g_iCtxPendingChar[i] = -1;
    }

    for (int i = 1; i <= MaxClients; i++)
    {
        ReleaseNewChar(i);
        g_bNeedModel[i] = false;
        g_bBotNameSyncQueued[i] = false;
        g_iSavedChar[i]     = -1;
        g_sSavedModel[i][0] = '\0';
        g_iSavedTick[i]     = 0;
        g_iJoinTeamReqTeam[i] = -1;
    }

    if (DebugOn())
        DebugPrint("[IdentityManager] round_start_pre_entity：已清理上一轮新生还者绑定");
}

/**
 * 计算给 client 分配的角色（显示/模型索引）
 */
int LeastCharFor(int client)
{
    int  least[CHAR_COUNT];
    int  counted[MAXPLAYERS + 1];
    char model[128];

    for (int c = 0; c <= MaxClients; c++)
        counted[c] = -1;

    for (int i = 1; i <= MaxClients; i++)
    {
        if (i == client || !IsClientInGame(i) || IsClientInKickQueue(i) || GetClientTeam(i) != 2)
            continue;

        GetClientModel(i, model, sizeof(model));

        // 标准/轻量模型、显式自定义模型、运行时学习模型都能识别
        int idx = CharacterForModel(model);

        if (idx < 0)
        {
            // 正在注入且模型尚未换成目标模型：交给下方预留统计，避免一人占两角色。
            if (g_iNewChar[i] >= 0)
                continue;

            // 未知模型时回退到引擎角色索引；一代索引池下引擎只写 0-3，
            // 必须先映射成显示索引（4-7），否则 least[] 会统计到错误的角色槽位。
            idx = GetEntProp(i, Prop_Send, "m_survivorCharacter");
            if (idx < 0 || idx >= CHAR_COUNT)
                continue;
            idx = ToDisplayChar(idx);
        }

        counted[i] = idx;
        least[idx]++;
    }

    // ★ 其它客户端正在注入中的角色也算"已占用 1 个"；同一客户端只计一次
    for (int i = 1; i <= MaxClients; i++)
    {
        if (i == client || g_iNewChar[i] < 0)
            continue;

        int reserved = g_iNewChar[i];
        if (reserved < 0 || reserved >= CHAR_COUNT)
            continue;

        if (counted[i] == reserved)
            continue;

        least[reserved]++;
    }

    int order[CHAR_COUNT];
    BuildLeastOrder(order);

    int best     = order[0];
    int bestUses = least[best];

    for (int i = 1; i < CHAR_COUNT; i++)
    {
        int idx = order[i];
        if (least[idx] < bestUses)
        {
            bestUses = least[idx];
            best     = idx;
        }
    }

    return best;
}

/**
 * 依据"地图原始世代 + manager 开关 + l4d1_home"构建索引优先顺序
 */
void BuildLeastOrder(int[] order)
{
    int  effective = GetSurvivorSetNow();    // 1=一代 / 2=二代
    bool home      = (g_cvSetLeastHome != null && g_cvSetLeastHome.BoolValue)
             && (effective == 2)
             && (ReadMissionSurvivorSet() == 1);

    if (home)
    {
        // 一代角色（4-7）优先出场
        static const int homeOrder[CHAR_COUNT] = { 4, 5, 6, 7, 0, 1, 2, 3 };
        for (int i = 0; i < CHAR_COUNT; i++)
            order[i] = homeOrder[i];

        return;
    }

    if (effective == 1)
    {
        // 一代图（角色池未修改）：引擎只认 0-3（Bill/Zoey/Louis/Francis）
        // 按引擎 0→3 的顺序排：4(Bill),5(Zoey),7(Louis),6(Francis)
        static const int l4d1Order[CHAR_COUNT] = { 4, 5, 7, 6, 4, 5, 7, 6 };
        for (int i = 0; i < CHAR_COUNT; i++)
            order[i] = l4d1Order[i];

        return;
    }

    // 二代图 / 一代图改二代池
    for (int i = 0; i < CHAR_COUNT; i++)
        order[i] = i;
}

/**
 * 显示/模型索引 → 引擎内部角色索引
 *
 * 一代索引池下，引擎只认 0-3（Bill/Zoey/Louis/Francis），
 * 需要把 4-7 映射回去；二代池则原样使用。
 */
int ToEngineChar(int ch)
{
    if (GetSurvivorSetNow() != 1)
        return ch;

    switch (ch)
    {
        case 4: return 0;    // Bill    -> Nick 槽位
        case 5: return 1;    // Zoey    -> Rochelle 槽位
        case 6: return 3;    // Francis -> Ellis 槽位
        case 7: return 2;    // Louis   -> Coach 槽位
    }

    return ch;
}

/**
 * 引擎内部角色索引 → 显示/模型索引
 *
 * 一代索引池下，引擎只写 0-3，需要还原成显示用的 4-7；
 * 二代池则原样使用。
 */
int ToDisplayChar(int ch)
{
    if (GetSurvivorSetNow() != 1)
        return ch;

    switch (ch)
    {
        case 0: return 4;    // Nick 槽位 -> Bill
        case 1: return 5;    // Rochelle 槽位 -> Zoey
        case 2: return 7;    // Coach 槽位 -> Louis
        case 3: return 6;    // Ellis 槽位 -> Francis
    }

    return ch;
}

/**
 * 丢弃一次 jointeam3 的待用身份记录。
 *
 * 除 jointeam3 回切/离队替身的同一次出生外，这条记录不应再参与后续操作：
 * 尤其是“死亡生还者 jointeam 3; say /join”时，jointeam3 被引擎拒绝后
 * 已经触发过一次角色创建，随后 sm_join 的 TakeOverBot 应当只认被接管的 Bot。
 * 如果 pending model 的拥有者正是该玩家，也一并清掉，避免残留模型污染后续出生。
 */
void ClearJoinTeam3Record(int client)
{
    if (client < 1 || client > MaxClients)
        return;

    int saved = g_iSavedChar[client];

    g_iSavedChar[client] = -1;
    g_sSavedModel[client][0] = '\0';
    g_iSavedTick[client] = 0;

    if (saved >= 0 && saved < CHAR_COUNT && g_iPendingOwner[saved] == client)
    {
        g_sPendingModel[saved][0] = '\0';
        g_iPendingTick[saved] = -1;
        g_iPendingOwner[saved] = 0;
    }
}

/**
 * 当前实体是否有明确作用于它的交接上下文（TakeOverBot / ReplaceWithBot / ChangeTeam）。
 *
 * 交接上下文代表“这次出生必须使用谁的身份”，优先级高于 jointeam3 的临时记录。
 * 扫描整个栈，避免上层 TakeOverBot 上下文被内层 CTX_NONE 遮住时误用旧记录。
 */
bool HasHandoffContextForClient(int client)
{
    for (int i = g_iCtxDepth - 1; i >= 0; i--)
    {
        if (g_iCtxKind[i] == CTX_NONE)
            continue;

        if (g_iCtxKind[i] == CTX_BOT_ONLY && IsFakeClient(client))
            return true;

        if (g_iCtxKind[i] == CTX_SOURCE_ONLY && g_iCtxSource[i] == client)
            return true;
    }

    return false;
}

// ============================================================================
//  SetCharacter : Pre —— 按作用域注入目标角色
// ============================================================================
public MRESReturn Hook_SetCharacter_Pre(int pThis, DHookParam hParams)
{
    if (!Enabled())
        return MRES_Ignored;

    if (pThis < 1 || pThis > MaxClients || !IsClientInGame(pThis))
        return MRES_Ignored;

    // ★★ 底线：任何角色/模型注入只对生还者阵营生效。
    //    感染者(3) / 旁观者(1) 等一律不处理，防止 jointeam3 成功加入感染者时被注入。
    //    例外：Windows 的 ChangeTeam(2) 可能在队伍真正变成 2 之前就调用
    //    SetCharacter；Hook_CCSChangeTeam_Pre 已登记这次直接加入，允许本次出生流程继续。
    if (GetClientTeam(pThis) != 2 && !g_bDirectJoinPending[pThis])
        return MRES_Ignored;

    // 上一关 PlayerSaveData 正在恢复：默认由引擎写回角色/模型。
    // ★ 必须先于过渡跳过判断处理：没有 l4d2_transition_wrest_fix 时，
    //   引擎会在 RestoreTransitionedSurvivorBots 内部才让进服玩家接管占位 Bot，
    //   此时 g_bInTransition 仍为 true；如果先按“过渡期间”直接返回，
    //   已经记录在 g_bPtrHandoff 里的接管身份就会被丢弃，玩家退回引擎默认角色。
    //   如果 ptr 恢复期间发生了“玩家接管占位 Bot”，接管身份优先于 ptr。
    if (g_bSaveDataRestore[pThis])
    {
        if (g_bPtrHandoff[pThis] && g_iPtrHandoffChar[pThis] >= 0)
        {
            int handoffChar = g_iPtrHandoffChar[pThis];
            int current     = hParams.Get(1);
            if (current != handoffChar)
                DHookSetParam(hParams, 1, handoffChar);
            if (g_sPtrHandoffModel[pThis][0] != '\0')
                SeedPendingModel(handoffChar, g_sPtrHandoffModel[pThis]);
            g_bNeedModel[pThis] = true;
            DebugPrint("[IdentityManager] ptr 恢复中接管：ent=%d 使用接管身份=%d(%s) 模型=%s",
                          pThis, handoffChar, g_sCharNames[handoffChar], g_sPtrHandoffModel[pThis]);
            return (current != handoffChar) ? MRES_ChangedOverride : MRES_Ignored;
        }

        DebugPrint("[IdentityManager] ptr 恢复中：ent=%d 跳过新生还者身份修改", pThis);
        return MRES_Ignored;
    }

    if (g_bInTransition)
    {
        if (DebugOn())
            DebugPrint("[IdentityManager] 过渡期间出现生还者：ent=%d，跳过身份修改", pThis);
        return MRES_Ignored;
    }

    if (g_bInRoundRespawn)
    {
        DebugPrint("[IdentityManager] RoundRespawn 内 SetCharacter：ent=%d 角色=%d", pThis, hParams.Get(1));
    }

    // 管理员/回合复活：RoundRespawn Pre 已保存目标身份。
    if (g_bInRoundRespawn && g_iRoundRespawnChar[pThis] >= 0)
    {
        int roundChar = g_iRoundRespawnChar[pThis];
        int current   = hParams.Get(1);
        if (current != roundChar)
            DHookSetParam(hParams, 1, roundChar);
        if (g_sRoundRespawnModel[pThis][0] != '\0')
            SeedPendingModel(roundChar, g_sRoundRespawnModel[pThis]);
        g_bNeedModel[pThis] = true;

        DebugPrint("[IdentityManager] RoundRespawn 保持身份：ent=%d 身份=%d(%s) 模型=%s",
                      pThis, roundChar, g_sCharNames[roundChar], g_sRoundRespawnModel[pThis]);
        return (current != roundChar) ? MRES_ChangedOverride : MRES_Ignored;
    }

    // 小房间救援柜：InputRescue Pre 已保存目标身份；这是 SetCharacter 的精确前一刻。
    if (g_bInputRescue && pThis == g_iRescueTarget && g_iRescueChar[pThis] >= 0)
    {
        int rescueChar = g_iRescueChar[pThis];
        int current    = hParams.Get(1);
        if (current != rescueChar)
            DHookSetParam(hParams, 1, rescueChar);
        if (g_sRescueModel[pThis][0] != '\0')
            SeedPendingModel(rescueChar, g_sRescueModel[pThis]);
        g_bNeedModel[pThis] = true;

        DebugPrint("[IdentityManager] 小房间救援柜：ent=%d 保持身份=%d(%s) 模型=%s",
                      pThis, rescueChar, g_sCharNames[rescueChar], g_sRescueModel[pThis]);
        return (current != rescueChar) ? MRES_ChangedOverride : MRES_Ignored;
    }

    if (g_bReviveSkip[pThis])
    {
        if (DebugOn())
            DebugPrint("[IdentityManager] 复活期间：ent=%d，跳过本次身份修改", pThis);
        return MRES_Ignored;
    }

    // ★ 优先处理 jointeam 3 记录下来的身份：
    //   引擎真正处理 jointeam 3 时（HandleCommand_JoinTeam）记录的，仅在 1 帧内有效。
    //   ★ 但交接上下文（TakeOverBot / ReplaceWithBot / ChangeTeam）优先：
    //     jointeam3 被拒绝触发角色创建后，同帧内可能立即接管另一个 Bot；
    //     此时必须使用被接管 Bot 的交接身份，不能让旧记录覆盖。
    bool hasHandoff = HasHandoffContextForClient(pThis);
    if (g_iSavedChar[pThis] >= 0 && hasHandoff && DebugOn())
        DebugPrint("[IdentityFix] 交接上下文优先，忽略残留 jointeam3 记录: ent=%d saved=%d",
                      pThis, g_iSavedChar[pThis]);

    if (g_iSavedChar[pThis] >= 0 && !hasHandoff)
    {
        int savedAge = GetGameTickCount() - g_iSavedTick[pThis];

        if (savedAge > SAVED_VALID_TICKS)
        {
            // 过期：交回引擎决定，不注入
            g_iSavedChar[pThis]     = -1;
            g_sSavedModel[pThis][0] = '\0';
            g_iSavedTick[pThis]     = 0;

            if (DebugOn())
                DebugPrint("[IdentityFix] jointeam3 记录已过期（帧龄=%d），不注入: ent=%d",
                              savedAge, pThis);
        }
        else
        {
            int scur = hParams.Get(1);

            // 无论是否需要注入，都在下一次出生时消耗掉这条记录
            RequestFrame(Frame_ClearSavedChar, GetClientUserId(pThis));

            // ★ 把 jointeam3 记录到的模型登记为本角色的"待注入模型"
            if (g_sSavedModel[pThis][0] != '\0')
                SeedPendingModel(g_iSavedChar[pThis], g_sSavedModel[pThis]);

            if (scur != g_iSavedChar[pThis])
            {
                DHookSetParam(hParams, 1, g_iSavedChar[pThis]);
                g_bNeedModel[pThis] = true;
                g_iInjectTotal++;

                if (DebugOn())
                {
                    char nameOld[32];
                    char nameNew[32];
                    CharNameForIndex(scur, nameOld, sizeof(nameOld));
                    CharNameForIndex(g_iSavedChar[pThis], nameNew, sizeof(nameNew));

                    DebugPrint("[IdentityFix] 沿用 jointeam3 身份: ent=%d  %d(%s) -> %d(%s)",
                                  pThis, scur, nameOld, g_iSavedChar[pThis], nameNew);
                }

                return MRES_ChangedOverride;
            }

            return MRES_Ignored;
        }
    }

    if (g_iCtxDepth <= 0)
    {
        // 不属于任何"交接/jointeam3"作用域 → 这是一次全新的生还者出生
        return DecideNewSurvivor(pThis, hParams) ? MRES_ChangedOverride : MRES_Ignored;
    }

    // ★ 已经被判定为"新生还者"的实体：即使此刻存在其它交接上下文，
    //   也要继续把身份重申到位，直到出生完成（否则引擎的后续调用会把它改回去）。
    if (g_iNewChar[pThis] >= 0)
    {
        return DecideNewSurvivor(pThis, hParams) ? MRES_ChangedOverride : MRES_Ignored;
    }

    int top  = g_iCtxDepth - 1;
    int kind = g_iCtxKind[top];
    int want = g_iCtxChar[top];

    if (kind == CTX_NONE || want < 0 || want >= CHAR_COUNT)
        return MRES_Ignored;

    // 作用域决定被注入的实体：
    //   CTX_BOT_ONLY     → 只处理正在出生的 bot
    //   CTX_SOURCE_ONLY  → 只处理发起接管的玩家
    if (kind == CTX_BOT_ONLY && !IsFakeClient(pThis))
        return MRES_Ignored;

    if (kind == CTX_SOURCE_ONLY && pThis != g_iCtxSource[top])
        return MRES_Ignored;

    int current = hParams.Get(1);

    // 已经是目标身份 —— 引擎设置正确，不干预（不做任何写入）
    // ★ 即使不修改也要输出一次日志，便于确认"引擎自己选对了"
    if (current == want)
    {
        if (DebugOn() && GetGameTime() - g_fNoChangeLogAt[pThis] >= 1.0)
        {
            g_fNoChangeLogAt[pThis] = GetGameTime();

            char name[32];
            CharNameForIndex(want, name, sizeof(name));

            DebugPrint("[IdentityFix] 角色已正确，不修改: ent=%d bot=%d 角色=%d(%s)",
                          pThis, IsFakeClient(pThis), want, name);
        }

        return MRES_Ignored;
    }

    DHookSetParam(hParams, 1, want);
    g_bNeedModel[pThis] = true;
    g_iInjectTotal++;

    // 同一次出生流程内只打印一次（引擎会连续多次调用 SetCharacter，
    // 每次都会把角色重置成默认值，所以注入必须重复执行，但日志不需要）
    if (DebugOn() && g_iLoggedInject[pThis] != want)
    {
        g_iLoggedInject[pThis] = want;

        char nameOld[32];
        char nameNew[32];
        CharNameForIndex(current, nameOld, sizeof(nameOld));
        CharNameForIndex(want, nameNew, sizeof(nameNew));

        DebugPrint("[IdentityFix] 注入角色: ent=%d bot=%d  %d(%s) -> %d(%s)",
                      pThis, IsFakeClient(pThis), current, nameOld, want, nameNew);
    }

    return MRES_ChangedOverride;
}

// ============================================================================
//  SetCharacter : Post —— 补模型并同步 Bot 名字
// ============================================================================
public MRESReturn Hook_SetCharacter_Post(int pThis, DHookParam hParams)
{
    if (!Enabled())
        return MRES_Ignored;

    if (pThis < 1 || pThis > MaxClients)
        return MRES_Ignored;

    // ★★ 底线：任何模型注入只对生还者阵营生效
    //    感染者(3) / 旁观者(1) 一律不写模型
    if (!IsClientInGame(pThis) || GetClientTeam(pThis) != 2)
        return MRES_Ignored;

    // 引擎已经进入过 SetCharacter：这个生还者的身份流程已经由引擎/交接处理。
    // 后续 ChangeTeam/Frame 兜底不得再把它当“没有身份的新生还者”。
    g_bEngineIdentitySet[pThis] = true;

    // ptr 恢复期间：引擎按存档写角色/模型，Post 也不能再用 g_iNewChar 兜底。
    if (g_bSaveDataRestore[pThis] && !g_bPtrHandoff[pThis])
    {
        DebugPrint("[IdentityManager] ptr 恢复中：ent=%d 跳过 SetCharacter Post 身份/模型处理", pThis);
        SyncBotNameToCharacter(pThis, GetEntProp(pThis, Prop_Send, "m_survivorCharacter"));
        return MRES_Ignored;
    }

    // ptr 恢复中接管：Post 兜底。
    // 没有 l4d2_transition_wrest_fix 时，接管可能发生在最后一次 SetCharacter 之后，
    // 仅靠 Pre 改写参数会漏掉最终引擎写入，因此在这里再强制一次接管身份。
    if (g_bSaveDataRestore[pThis] && g_bPtrHandoff[pThis]
        && g_iPtrHandoffChar[pThis] >= 0)
    {
        int handoffChar = g_iPtrHandoffChar[pThis];
        int currentChar = GetEntProp(pThis, Prop_Send, "m_survivorCharacter");

        if (currentChar != handoffChar)
        {
            SetEntProp(pThis, Prop_Send, "m_survivorCharacter", handoffChar);
            if (DebugOn())
                DebugPrint("[IdentityManager] ptr 恢复中接管 Post 兜底：ent=%d %d -> %d(%s)",
                              pThis, currentChar, handoffChar, g_sCharNames[handoffChar]);
        }

        if (g_sPtrHandoffModel[pThis][0] != '\0')
            SeedPendingModel(handoffChar, g_sPtrHandoffModel[pThis]);
        g_bNeedModel[pThis] = true;
    }

    // 是否在 Pre 阶段真正改写/确认过角色
    bool injected       = g_bNeedModel[pThis];
    g_bNeedModel[pThis] = false;

    if (g_bInModelSet || !IsClientInGame(pThis))
        return MRES_Ignored;

    int character = GetEntProp(pThis, Prop_Send, "m_survivorCharacter");
    if (character < 0 || character >= CHAR_COUNT)
        return MRES_Ignored;

    // ★ 最终校验：引擎保存的角色必须是我们为"新生还者"决定的身份。
    //   引擎可能在这一帧内多次调用 SetCharacter，最后一次不一定听 Pre 的改写，
    //   因此在 Post 里再强制写回一次（这是保底，正常 Pre 已能覆盖）。
    //   ★ 但以下上下文已经由专用身份逻辑负责，不能再用上一轮残留的 g_iNewChar 覆盖：
    //     团灭/回合重启(RoundRespawn)、救援柜、除颤器、ptr 恢复、过渡、jointeam3、交接作用域。
    if (g_iNewChar[pThis] >= 0
        && !g_bInRoundRespawn
        && !g_bInputRescue
        && !g_bSaveDataRestore[pThis]
        && !g_bReviveSkip[pThis]
        && !g_bInTransition
        && g_iCtxDepth <= 0
        && g_iSavedChar[pThis] < 0)
    {
        int wantEngine = ToEngineChar(g_iNewChar[pThis]);

        if (character != wantEngine)
        {
            SetEntProp(pThis, Prop_Send, "m_survivorCharacter", wantEngine);

            if (DebugOn())
            {
                char name[32];
                CharNameForIndex(g_iNewChar[pThis], name, sizeof(name));
                DebugPrint("[IdentityFix] 新生还者：ent=%d Post 兜底改写 %d -> %d(%s)",
                              pThis, character, wantEngine, name);
            }

            character = wantEngine;
        }
    }

    // ★ 目标模型优先级：
    //   ① 显式配置的自定义模型 cvar
    //   ② 本次交接捕获的模型（仅允许注入给"目标生还者"，交接结束时才删除）
    //   ③ 当前模型已经属于目标角色（标准/自定义/学习到的）→ 保留并学习
    //   ④ 已学习的自定义模型 / 本图默认模型
    char wantModel[128];
    bool fromPending = false;
    char modelSource[48];
    modelSource[0] = '\0';

    if (g_iPendingTick[character] >= 0)
    {
        int age = GetGameTickCount() - g_iPendingTick[character];

        // 只允许同一个实体消费（防止同一次出生里被别的生还者拿走）
        if (g_iPendingOwner[character] == 0)
            g_iPendingOwner[character] = pThis;

        bool valid = (age <= PENDING_SAFE_TICKS)
                  && (g_iPendingOwner[character] == pThis)
                  && (g_sPendingModel[character][0] != '\0')
                  && (StrContains(g_sPendingModel[character], "models/infected/", false) == -1);

        if (valid)
        {
            strcopy(wantModel, sizeof(wantModel), g_sPendingModel[character]);
            fromPending = true;
        }
        else if (DebugOn() && GetGameTime() - g_fPendingWarnAt[pThis] >= 1.0)
        {
            g_fPendingWarnAt[pThis] = GetGameTime();

            char name[32];
            CharNameForIndex(character, name, sizeof(name));
            DebugPrint("[IdentityFix] 待注入模型不可用（过期或非本实体）: 角色=%d(%s) 帧龄=%d 拥有者=%d",
                          character, name, age, g_iPendingOwner[character]);
        }

        // ★ 不在这里删除：等整段出生结束（PopCtx）再删，保证多次 SetCharacter 都沿用
        if (age > PENDING_SAFE_TICKS)
        {
            g_sPendingModel[character][0] = '\0';
            g_iPendingTick[character]     = -1;
            g_iPendingOwner[character]    = 0;
        }
    }

    int displayChar = ToDisplayChar(character);
    if (displayChar < 0 || displayChar >= CHAR_COUNT)
        displayChar = character;

    if (g_sConfiguredModels[displayChar][0] != '\0')
    {
        // 显式配置优先级最高：玩家明确指定了该角色模型
        strcopy(wantModel, sizeof(wantModel), g_sConfiguredModels[displayChar]);
        strcopy(modelSource, sizeof(modelSource), "来自自定义模型配置");
    }
    else if (fromPending)
    {
        LearnKnownModel(displayChar, wantModel);
        strcopy(modelSource, sizeof(modelSource), "来自交接记录");
    }
    else
    {
        char currentNow[128];
        GetClientModel(pThis, currentNow, sizeof(currentNow));
        bool hasInvalidModel = (currentNow[0] == '\0' || StrContains(currentNow, "models/infected/", false) != -1);

        int currentDisplay = CharacterForModel(currentNow);
        bool currentIsTarget = (currentDisplay == displayChar)
                            || (currentDisplay < 0 && IsCustomModelCandidate(currentNow));
        bool currentIsDefaultTarget = (strcmp(currentNow, g_sCharModels[displayChar], false) == 0);

        // 情况1：当前模型已经是目标角色模型（自定义/轻量/标准）。
        // 但若已学习过该角色的自定义模型、而引擎这次只给了默认模型，则优先用已学习的自定义模型。
        if (currentIsTarget && !(currentIsDefaultTarget && g_sKnownModels[displayChar][0] != '\0'))
        {
            strcopy(wantModel, sizeof(wantModel), currentNow);
            LearnKnownModel(displayChar, currentNow);
            strcopy(modelSource, sizeof(modelSource),
                    (currentDisplay == displayChar) ? "模型已属于目标角色" : "保留自定义模型");
        }
        // 情况2：已学习到该角色的自定义模型，且本次是注入出生（或当前已是目标默认模型）→ 应用它。
        else if (g_sKnownModels[displayChar][0] != '\0' && (injected || currentIsTarget || hasInvalidModel))
        {
            strcopy(wantModel, sizeof(wantModel), g_sKnownModels[displayChar]);
            strcopy(modelSource, sizeof(modelSource), "来自已学习的自定义模型");
        }
        // 情况3：未注入且当前模型合法 → 保持原状，只同步名字。
        else if (!injected && !hasInvalidModel)
        {
            SyncBotNameToCharacter(pThis, character);
            return MRES_Ignored;
        }
        // 情况4：默认模型（或修复残余感染者/空模型）
        else
        {
            ResolveModelForIndex(displayChar, wantModel, sizeof(wantModel));
            strcopy(modelSource, sizeof(modelSource), hasInvalidModel ? "修复残余感染者/空模型" : "默认模型");
        }
    }

    // 模型已经是目标模型时不做任何写入（但日志仍要输出，便于排查）
    char current[128];
    GetClientModel(pThis, current, sizeof(current));
    if (strcmp(current, wantModel, false) == 0)
    {
        if (DebugOn() && g_iLoggedNoChange[pThis] != 100 + displayChar)
        {
            g_iLoggedNoChange[pThis] = 100 + displayChar;

            char name[32];
            CharNameForIndex(character, name, sizeof(name));

            DebugPrint("[IdentityFix] 模型已正确，不修改: ent=%d char=%d(%s) 模型=%s（%s）",
                          pThis, character, name, current, modelSource);
        }

        SyncBotNameToCharacter(pThis, character);
        return MRES_Ignored;
    }

    // 自定义/已学习模型不可用时回退默认模型；绝不裸调用 SetEntityModel 设置未缓存模型
    if (!EnsureModelPrecached(wantModel))
    {
        DefaultModelForIndex(displayChar, wantModel, sizeof(wantModel));
        if (!EnsureModelPrecached(wantModel))
        {
            SyncBotNameToCharacter(pThis, character);
            return MRES_Ignored;
        }

        strcopy(modelSource, sizeof(modelSource), "默认模型（回退）");
        if (strcmp(current, wantModel, false) == 0)
        {
            SyncBotNameToCharacter(pThis, character);
            return MRES_Ignored;
        }
    }

    g_bInModelSet = true;
    SetEntityModel(pThis, wantModel);
    g_bInModelSet = false;

    if (DebugOn())
    {
        char after[128];
        char name[32];
        GetClientModel(pThis, after, sizeof(after));
        CharNameForIndex(character, name, sizeof(name));
        DebugPrint("[IdentityFix] 补模型: ent=%d char=%d(%s) 模型=%s（%s）",
                      pThis, character, name, after, modelSource);
    }

    SyncBotNameToCharacter(pThis, character);

    return MRES_Ignored;
}

/**
 * 在 HandleCommand_JoinTeam Pre 阶段提前确定角色，并写入 character 参数。
 * 多数路径下引擎的 ChooseSurvivorCharacter -> SetModel -> SetCharacter 第一次
 * 就会选到正确角色/默认模型/名字，减少后续 SetCharacter Post 的兜底修正。
 * 例外：L4D1 home 模式（effective=2 且 mission=1）下，team 2 的引擎候选表
 * 只枚举 0-3，4-7 角色无法在参数层生效，此时保留 g_iNewChar，交给 SetCharacter Pre 注入。
 *
 * 覆盖：新 Bot、ReplaceWithBot、TakeOverBot、ptr 接管。
 * 真人直接加入（ignoreTeamLimit=false，含 jointeam3 回切）、过渡/救援柜/
 * 回合复活/除颤器仍走各自已有专用钩子，避免改变引擎满员回退行为。
 *
 * @return true = 修改了参数；调用者应返回 MRES_ChangedHandled，
 *         以应用参数修改且保留 HandleCommand_JoinTeam 原本的 bool 返回值。
 */
bool TryEarlyInjectJoinTeam(int pThis, DHookParam hParams)
{
    if (!Enabled() || hParams == null)
        return false;

    if (pThis < 1 || pThis > MaxClients || !IsClientInGame(pThis))
        return false;

    // 已经在生还者阵营时 HandleCommand_JoinTeam 会直接返回，不介入。
    if (GetClientTeam(pThis) == 2)
        return false;

    int current = hParams.Get(2);

    // ★ 真人直接加入（ignoreTeamLimit=false）不在参数层提前改角色：
    //   修改 character 参数会让引擎进入“明确选择角色”分支，可能改变满员回退行为，
    //   甚至在队伍已满、JoinTeam 最终返回 false 时留下无效的 g_iNewChar 绑定。
    //   真人直接加入仍由 SetCharacter Pre 处理；下面的早期注入只覆盖：
    //     · Bot 出生/替换（fake client）
    //     · 玩家接管 Bot / 过渡恢复接管（SurvivorReplacement::Restore 传 ignoreTeamLimit=true）
    bool isFakeClient  = IsFakeClient(pThis);
    bool ignoreLimit   = (hParams.Get(3) != 0);
    if (!isFakeClient && !ignoreLimit)
        return false;

    // ① ptr 恢复期间接管：接管身份优先，且要在过渡跳过之前处理。
    if (g_bSaveDataRestore[pThis] && g_bPtrHandoff[pThis] && g_iPtrHandoffChar[pThis] >= 0)
    {
        int want = g_iPtrHandoffChar[pThis];
        if (want < 0 || want >= CHAR_COUNT || current == want)
            return false;

        ReleaseNewChar(pThis);
        g_bNeedModel[pThis] = false;
        DHookSetParam(hParams, 2, want);

        if (DebugOn())
        {
            char name[32];
            CharNameForIndex(want, name, sizeof(name));
            DebugPrint("[IdentityFix] 早期注入（ptr 接管）: ent=%d 身份=%d(%s)（原参数=%d）",
                          pThis, want, name, current);
        }
        return true;
    }

    // ② 过渡、存档恢复、回合复活、救援柜、除颤器：走各自专用路径，不提前改。
    if (g_bInTransition || IsInTransition() || g_bSaveDataRestore[pThis]
        || g_bInRoundRespawn || g_bInputRescue || g_bReviveSkip[pThis])
        return false;

    // ③ 交接作用域：按与被接管者/发起者匹配的目标实体注入。
    if (g_iCtxDepth > 0)
    {
        int top  = g_iCtxDepth - 1;
        int kind = g_iCtxKind[top];
        int want = g_iCtxChar[top];

        if (kind == CTX_NONE || want < 0 || want >= CHAR_COUNT)
            return false;

        if (kind == CTX_BOT_ONLY && !IsFakeClient(pThis))
            return false;
        if (kind == CTX_SOURCE_ONLY && pThis != g_iCtxSource[top])
            return false;

        // 目标实体进入交接出生：清掉它可能残留的上一轮新生还者绑定。
        ReleaseNewChar(pThis);
        g_bNeedModel[pThis] = false;

        if (current == want)
            return false;

        DHookSetParam(hParams, 2, want);

        if (DebugOn())
        {
            char name[32];
            CharNameForIndex(want, name, sizeof(name));
            DebugPrint("[IdentityFix] 早期注入（交接）: ent=%d 身份=%d(%s)（原参数=%d）",
                          pThis, want, name, current);
        }
        return true;
    }

    // ④ 全新出生：在这里就决定最少重复角色。
    //    清掉可能残留的旧绑定，避免旧 g_iNewChar 被带到这次出生。
    ReleaseNewChar(pThis);
    g_bNeedModel[pThis] = false;

    if (g_cvSetLeast == null || !g_cvSetLeast.BoolValue)
        return false;

    CleanupNewCharBindings();

    int chosen = LeastCharFor(pThis);
    if (chosen < 0 || chosen >= CHAR_COUNT)
        return false;

    g_iNewChar[pThis]   = chosen;
    g_fNewCharAt[pThis] = GetGameTime();
    g_bNeedModel[pThis] = true;

    if (DebugOn())
    {
        char name[32];
        CharNameForIndex(chosen, name, sizeof(name));
        DebugPrint("[IdentityFix] 早期决定最少重复角色: ent=%d %d(%s)", pThis, chosen, name);
    }

    int want = ToEngineChar(chosen);

    // L4D1 home 模式：引擎 UnusedSurvivorCharacter 对 team 2 仍只枚举 0-3，
    // 4-7 作为 character 参数不会被 ChooseSurvivorCharacter 采纳；
    // 保留 g_iNewChar 决定，交给 SetCharacter Pre 直接改写。
    if (want >= 4 && want <= 7 && GetSurvivorSetNow() == 2 && ReadMissionSurvivorSet() == 1)
    {
        if (DebugOn())
        {
            char name[32];
            CharNameForIndex(chosen, name, sizeof(name));
            DebugPrint("[IdentityFix] L4D1 home 角色 %d(%s) 延后到 SetCharacter Pre 注入", chosen, name);
        }
        return false;
    }

    if (current == want)
        return false;

    DHookSetParam(hParams, 2, want);

    if (DebugOn())
    {
        char name[32];
        CharNameForIndex(chosen, name, sizeof(name));
        DebugPrint("[IdentityFix] 早期注入（HandleCommand_JoinTeam）: ent=%d 角色=%d(%s)（原参数=%d）",
                      pThis, chosen, name, current);
    }
    return true;
}

// ============================================================================
//  jointeam 3：记录玩家当前身份，供本次调用内角色创建沿用
// ============================================================================

/**
 * 引擎真正处理 jointeam 的位置（CTerrorPlayer::HandleCommand_JoinTeam）。
 *
 * 为什么不再监听 jointeam 命令：
 *   命令在 ClientCommand 里会先过 ShouldRunRateLimitedCommand，失败就直接丢弃；
 *   玩家快速连按时，大量命令根本没有被引擎处理，却会被命令监听器记录下来，
 *   残留到之后的出生（例如团灭重启）才被消费，导致身份/模型被错误恢复。
 *
 * 本函数只在"引擎确实要处理这次加入"时触发，因此记录是可信的。
 *
 * 记录规则（★ 底线）：
 *   · 只在请求 team == 3、且玩家当前属于生还者阵营(team==2)、且是真人时记录
 *   · 感染者 / 旁观者永远不会产生记录，也不会被注入角色或模型
 *   · 记录只服务本次 HandleCommand_JoinTeam 调用：引擎在同一帧内就完成
 *     ChangeTeam / 重选角色 / SetCharacter；Post 返回后立即丢弃（1 帧仅作兜底过期）
 *   · jointeam3 被拒绝/回切时（战役模式请求感染者），引擎仍会在本次调用内对当前
 *     生还者执行一次 SetCharacter；记录用于保住这次角色创建的身份，Post 后立即清除，
 *     避免同帧后续 sm_join/TakeOverBot 把旧身份带到新接管的 Bot 身上
 *
 * 对抗模式同样启用：即使玩家真的加入了感染者，Post 也会清理记录/替身由交接上下文处理，
 * 不会影响他之后重新加入生还者时的角色生成。
 */
public MRESReturn Hook_HandleJoinTeam_Pre(int pThis, DHookReturn hReturn, DHookParam hParams)
{
    // ★ 底线：只处理生还者阵营；感染者/旁观者绝不记录
    if (!Enabled())
        return MRES_Ignored;

    if (hParams == null)
        return MRES_Ignored;

    int team = hParams.Get(1);

    if (pThis >= 1 && pThis <= MaxClients && IsClientInGame(pThis))
        g_iJoinTeamReqTeam[pThis] = team;

    // Windows 的 ChangeTeam/SetCharacter 顺序可能早于 CCSPlayer::ChangeTeam
    // 的 Pre；在引擎真正处理 jointeam 时先登记直接加入生还者。
    if (team == 2)
    {
        // 新的 jointeam2/接管开始：旧的 jointeam3 待用记录不得再参与本次加入。
        // 典型场景：死亡生还者 jointeam 3; say /join，先被 jointeam3 拒绝触发角色创建，
        // 随后 sm_join 接管另一个 Bot；此时必须只用被接管 Bot 的身份。
        if (pThis >= 1 && pThis <= MaxClients && IsClientInGame(pThis)
            && g_iSavedChar[pThis] >= 0)
        {
            if (DebugOn())
                DebugPrint("[IdentityFix] 新的 jointeam2/接管开始，丢弃 jointeam3 记录 ent=%d saved=%d",
                              pThis, g_iSavedChar[pThis]);
            ClearJoinTeam3Record(pThis);
        }

        if (pThis >= 1 && pThis <= MaxClients && IsClientInGame(pThis)
            && !IsFakeClient(pThis) && GetClientTeam(pThis) != 2)
        {
            g_bDirectJoinPending[pThis] = true;
            // 跨平台下一帧兜底：引擎提前拒绝/回退时不会进入 ChangeTeam，也可能不触发
            // Frame_Apply；即使 Post 回调因提前返回未执行，也能在下一帧清掉标记。
            // Windows 成功路径原本就会由 Frame_ApplyIdentityAssignment 在下一帧清理，
            // 这里不会比既有清理更早，也不影响同帧同步的 SetCharacter。
            RequestFrame(Frame_ClearDirectJoinPending, GetClientUserId(pThis));
            if (DebugOn())
                DebugPrint("[IdentityFix] 直接加入生还者：ent=%d（SetCharacter 前置登记）", pThis);

            // 观战 Bot 死亡后直接接手：不经过 TakeOverBot，需要提前锁定死亡 Bot 的身份/模型。
            PreserveDeadBotTakeover(pThis);
        }

        // 更早注入：在引擎 ChooseSurvivorCharacter / SetModel / SetCharacter 之前
        // 就把目标角色写入 HandleCommand_JoinTeam 的 character 参数。
        // HandleCommand_JoinTeam 返回 bool：用 ChangedHandled 应用参数修改，
        // 同时保留引擎原返回值（不能用 ChangedOverride，否则返回值会被覆盖）。
        return TryEarlyInjectJoinTeam(pThis, hParams) ? MRES_ChangedHandled : MRES_Ignored;
    }

    // 只关心"尝试加入感染者"
    if (team != 3)
        return MRES_Ignored;

    if (pThis < 1 || pThis > MaxClients || !IsClientInGame(pThis))
        return MRES_Ignored;

    if (IsFakeClient(pThis))
        return MRES_Ignored;

    if (GetClientTeam(pThis) != 2)
        return MRES_Ignored;

    int character = GetEntProp(pThis, Prop_Send, "m_survivorCharacter");
    if (character < 0 || character >= CHAR_COUNT)
        return MRES_Ignored;

    g_iSavedChar[pThis]     = character;
    g_iSavedTick[pThis]     = GetGameTickCount();

    // 同时记录真实模型（过滤感染者模型）
    g_sSavedModel[pThis][0] = '\0';
    char model[128];
    GetClientModel(pThis, model, sizeof(model));
    if (model[0] != '\0'
        && StrContains(model, "models/infected/", false) == -1)
    {
        strcopy(g_sSavedModel[pThis], sizeof(g_sSavedModel[]), model);
    }

    if (DebugOn())
    {
        char name[32];
        CharNameForIndex(character, name, sizeof(name));
        DebugPrint("[IdentityFix] HandleCommand_JoinTeam(3): 记录身份 %d(%s) 模型=%s（1 帧内有效）",
                      character, name,
                      (g_sSavedModel[pThis][0] != '\0') ? g_sSavedModel[pThis] : "(无)");
    }

    return MRES_Ignored;
}

/**
 * HandleCommand_JoinTeam 返回后的收尾：识别并结束 jointeam3 记录。
 *
 * 关键点：引擎的 jointeam3 拒绝/回切是在 HandleCommand_JoinTeam 内部完成的：
 *   1. 目标队不可用（战役模式请求感染者）→ 引擎把最终 team 回退成生还者；
 *   2. ChangeTeam(2) 后 IsASurvivorTeam(2) 为真 → Choose/SetModel/SetCharacter；
 *   3. 函数返回后命令处理器发现最终队(2) != 请求队(3)，才弹出阵营选择框。
 * 因此“被拒绝”表面上没有入队，但角色创建已经同步发生完毕。
 *
 * 这条 jointeam3 记录只服务这一次调用内的角色创建；调用返回后立即丢掉，
 * 这样同帧下一条命令（如 say /join → sm_join → TakeOverBot）就不会再拿到旧身份。
 *
 * 同时也收尾 jointeam2 的失败/回退：
 *   Engine 在满员/回退等 early return 时不会进入 ChangeTeam/CCSChangeTeam，
 *   Frame_ApplyIdentityAssignment 不会排队，残留的 g_bDirectJoinPending 会放宽
 *   SetCharacter_Pre 的阵营守卫。这里在返回后立即清除；下一帧的
 *   Frame_ClearDirectJoinPending 仍作为不依赖 Post 早退行为的兜底。
 */
public MRESReturn Hook_HandleJoinTeam_Post(int pThis, DHookReturn hReturn, DHookParam hParams)
{
    if (pThis < 1 || pThis > MaxClients)
        return MRES_Ignored;

    int requested = g_iJoinTeamReqTeam[pThis];
    g_iJoinTeamReqTeam[pThis] = -1;

    // jointeam2 请求没有真正进入生还者队：立即清掉直接加入标记。
    // 成功进入 team2 的路径仍由 Frame_ApplyIdentityAssignment / Frame_ClearDirectJoinPending
    // 在下一帧清理，保持原有同帧 SetCharacter 时序。
    if (requested == 2 && g_bDirectJoinPending[pThis])
    {
        bool inGame = IsClientInGame(pThis);
        int finalTeam = inGame ? GetClientTeam(pThis) : 0;

        if (!inGame || finalTeam != 2)
        {
            g_bDirectJoinPending[pThis] = false;
            g_bSkipCTChangeTeamCtx[pThis] = false;

            if (DebugOn())
                DebugPrint("[IdentityFix] jointeam2 未进入生还者队伍，清除直接加入标记: ent=%d team=%d",
                              pThis, finalTeam);
        }
    }

    if (g_iSavedChar[pThis] < 0)
        return MRES_Ignored;

    if (requested == 3 && DebugOn())
    {
        if (IsClientInGame(pThis) && GetClientTeam(pThis) == 2)
            DebugPrint("[IdentityFix] jointeam3 被拒绝/回切：ent=%d 仍为生还者（角色创建已完成），清除待用身份记录", pThis);
        else
            DebugPrint("[IdentityFix] jointeam3 处理结束：ent=%d 已离开生还者，清除待用身份记录", pThis);
    }

    ClearJoinTeam3Record(pThis);
    return MRES_Ignored;
}

// 若 HandleCommand_JoinTeam 失败/回退未进入 CCSChangeTeam，下一帧清理残留的直接加入标记
// （Linux / Windows 通用兜底，不依赖 Post 回调在提前返回路径是否执行）
public void Frame_ClearDirectJoinPending(int userid)
{
    int client = GetClientOfUserId(userid);
    if (client < 1 || client > MaxClients)
        return;

    if (!g_bDirectJoinPending[client])
        return;

    g_bDirectJoinPending[client] = false;

    // 正常成功加入时下一帧 team 已经是 2，不打印；只记录失败/回退的兜底清理。
    if (DebugOn())
    {
        int team = IsClientInGame(client) ? GetClientTeam(client) : 0;
        if (team != 2)
            DebugPrint("[IdentityFix] 下一帧清理失败/回退的直接加入标记: ent=%d team=%d", client, team);
    }
}

// 出生流程跑完后清除记录（一次出生会连续多次调用 SetCharacter）
public void Frame_ClearSavedChar(int userid)
{
    int client = GetClientOfUserId(userid);
    if (client <= 0 || client > MaxClients)
        return;

    int character            = g_iSavedChar[client];

    g_iSavedChar[client]     = -1;
    g_sSavedModel[client][0] = '\0';
    g_iSavedTick[client]     = 0;

    // 出生流程已经结束：清掉这一轮 jointeam3 种下的待注入模型
    // ★ 不论拥有者是谁都要清（它只服务于本次出生）
    if (character >= 0 && character < CHAR_COUNT)
    {
        g_sPendingModel[character][0] = '\0';
        g_iPendingTick[character]     = -1;
        g_iPendingOwner[character]    = 0;
    }
}

/**
 * 玩家断开时清掉记录，避免客户端索引被复用时串到别人身上。
 */
public void OnClientDisconnect(int client)
{
    if (client < 1 || client > MaxClients)
        return;

    g_iSavedChar[client]     = -1;
    g_sSavedModel[client][0] = '\0';
    g_iSavedTick[client]     = 0;
    g_iJoinTeamReqTeam[client] = -1;
    g_sRestoreModel[client][0] = '\0';
    g_iRestoreDisplay[client]  = -1;

    g_bIdentityAssignQueued[client]  = false;
    g_bDirectJoinPending[client]     = false;
    g_bSkipCTChangeTeamCtx[client]   = false;
    g_bEngineIdentitySet[client]     = false;
    g_bNeedModel[client]             = false;
    g_bBotNameSyncQueued[client]     = false;
    g_bReviveSkip[client]            = false;
    g_bSaveDataRestore[client]       = false;
    g_bPtrHandoff[client]            = false;
    g_iPtrHandoffChar[client]        = -1;
    g_sPtrHandoffModel[client][0]    = '\0';
    g_iRescueChar[client]            = -1;
    g_sRescueModel[client][0]        = '\0';
    g_iRoundRespawnChar[client]      = -1;
    g_sRoundRespawnModel[client][0]  = '\0';

    // 清掉该客户端的新生还者绑定，避免客户端槽位复用时串身份。
    ReleaseNewChar(client);
}

// ============================================================================
//  诊断命令
// ============================================================================
public Action Cmd_Status(int client, int args)
{
    TChat(client, "StatusLine",
          (g_cvEnabled != null) ? g_cvEnabled.IntValue : -1,
          (g_cvDebug != null) ? g_cvDebug.IntValue : -1,
          g_iCtxDepth,
          g_iInjectTotal);

    TChatSSSS(client, "DetourLine",
              (g_hDH_SetCharacterPre != null) ? "ok" : "null",
              (g_hDH_SetCharacterPost != null) ? "ok" : "null",
              (g_hDH_ReplaceWithBot != null) ? "ok" : "null",
              (g_hDH_TakeOverBot != null) ? "ok" : "null");
    return Plugin_Handled;
}

void TChat(int client, const char[] phrase, any a1 = 0, any a2 = 0, any a3 = 0, any a4 = 0)
{
    char buffer[512];
    SetGlobalTransTarget(client);
    Format(buffer, sizeof(buffer), "%t", phrase, a1, a2, a3, a4);
    PrintToChat(client, "%s", buffer);
}

void TChatSSSS(int client, const char[] phrase, const char[] s1, const char[] s2, const char[] s3, const char[] s4)
{
    char buffer[512];
    SetGlobalTransTarget(client);
    Format(buffer, sizeof(buffer), "%t", phrase, s1, s2, s3, s4);
    PrintToChat(client, "%s", buffer);
}
