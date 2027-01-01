#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>
#include <dhooks>

// ============================================================================
//  [L4D2] 阻止引擎自动闲置
//  版本：2.0.3（正式版；2.0.x 重写：只拦引擎自动来源，无 native 接口）
//
//  功能：
//    1. 只拦引擎自动闲置：
//         - 挂机超时：hook CTerrorPlayer::IsAwayFromKeyboard，无手动配额时返回 false；
//         - 计时器自动闲置：电击器复活 1s / 救援 1s / 过图恢复 5s；
//           在 GoAwayFromKeyboard Pre 读到 m_GoAFKTimer 已到期时拦截并清计时器。
//         - 分项开关：block_afk / block_revive / block_transition 分别控制三类自动闲置。
//    2. 手动闲置在 CTerrorPlayer::Input_GoAwayFromKeyboard 发放一次性配额（同帧或下一帧有效）；
//       命令未进入引擎时不发配额，尊重 All_round_go_away 等命令拦截插件的保护。
//    3. 其它插件直接调用 L4D_GoAwayFromKeyboard / SDKCall：没有到期自动计时器时默认放行。
//    4. 只把引擎自动写入的 1 秒 / 5 秒计时器当作自动闲置；其它 duration（例如旧 rygive /
//       All_round_go_away 写入的 0.0 秒计时器）视为插件/手动计时器，默认放行。
//    5. 不提供、也不使用任何 BlockAutoIdle_* native 接口（旧版接口已移除）。
//
//  【兼容性 / 目标构建】
//    - 目标构建：Windows 2243 / 2155、Linux 2243 / 2155。
//    - m_GoAFKTimer 时间戳默认按 m_lookatPlayer 发送属性偏移 - 4 推算；
//      如与目标构建不符，可通过 All_round_block_auto_idle_timer_offset 显式指定。
//    - 不得与旧版 All_round_block_auto_idle（_old / 仍提供 native 的版本）同时启用；
//      否则两个 GoAwayFromKeyboard 钩子会叠加。
// ============================================================================

#define PLUGIN_VERSION "2.0.3"
#define GAMEDATA       "All_round_block_auto_idle"

public Plugin myinfo =
{
    name        = "[L4D2] 阻止引擎自动闲置",
    author      = "Easy | DeepSeek",
    description = "只拦截引擎自动闲置（挂机/复活1秒/过图5秒分项开关；兼容插件计时器；无 native 接口）",
    version     = PLUGIN_VERSION,
    url         = ""
};

ConVar        g_cEnable;
ConVar        g_cBlockAFK;
ConVar        g_cBlockRevive;
ConVar        g_cBlockTransition;
ConVar        g_cDebug;
ConVar        g_cTimerOffset;

bool          g_bEnable              = true;
bool          g_bBlockAFK            = true;
bool          g_bBlockRevive         = true;
bool          g_bBlockTransition     = true;
bool          g_bDebug               = false;
int           g_iTimerOffsetOverride = -1;
bool          g_bPluginShuttingDown;

DynamicDetour g_hGoAwayDetour;
DynamicDetour g_hIsAwayDetour;
DynamicDetour g_hInputGoAwayDetour;
Handle        g_hGoAwaySDKCall;

int           g_iLookatOffset         = -1;
int           g_iTimerDurationOffset  = -1;
int           g_iTimerTimestampOffset = -1;
bool          g_bTimerOffsetsReady;
bool          g_bTimerOffsetWarned;
bool          g_bSummaryPrinted;

// 手动命令 / 放行接口
int           g_iManualCredit[MAXPLAYERS + 1];
int           g_iCreditTick[MAXPLAYERS + 1];

// 诊断计数
int           g_iIsAwayDenied[MAXPLAYERS + 1];           // IsAway 被强制返回 false 的次数（每帧调用，不代表都在挂机）
int           g_iInputCredits[MAXPLAYERS + 1];           // Input_GoAwayFromKeyboard 发放的手动配额次数
int           g_iTimerBlocked[MAXPLAYERS + 1];           // 拦截计时器自动闲置并清计时器的次数
int           g_iTimerAllowed[MAXPLAYERS + 1];           // 计时器到期但对应分项开关关闭，按原版放行的次数
int           g_iOtherTimerAllowed[MAXPLAYERS + 1];      // 非引擎 1/5 秒计时器（旧 rygive/All_round_go_away 等）默认放行次数
int           g_iDirectAllowed[MAXPLAYERS + 1];          // 无到期自动计时器时直接放行 GoAway 的次数
int           g_iManualGoAwayAllowed[MAXPLAYERS + 1];    // GoAway 由手动配额放行的次数

int           g_iTotalIsAwayDenied;
int           g_iTotalTimerBlocked;
int           g_iTotalTimerAllowed;
int           g_iTotalOtherTimerAllowed;
int           g_iTotalDirectAllowed;

// ============================================================================
// 启动 / 卸载 / 配置
// ============================================================================
public void OnPluginStart()
{
    g_cEnable = CreateConVar("All_round_block_auto_idle_enable", "1",
                             "=== 阻止自动闲置的插件开关 === ",
                             _, true, 0.0, true, 1.0);
    g_cEnable.AddChangeHook(OnCvarChanged);

    g_cBlockAFK = CreateConVar("All_round_block_auto_idle_block_afk", "1",
                               "=== 是否阻止挂机的自动闲置 === ",
                               _, true, 0.0, true, 1.0);
    g_cBlockAFK.AddChangeHook(OnCvarChanged);

    g_cBlockRevive = CreateConVar("All_round_block_auto_idle_block_revive", "1",
                                  "=== 是否阻止闲置死亡复活后的1秒的自动闲置 === ",
                                  _, true, 0.0, true, 1.0);
    g_cBlockRevive.AddChangeHook(OnCvarChanged);

    g_cBlockTransition = CreateConVar("All_round_block_auto_idle_block_transition", "1",
                                      " === 是否阻止闲置过关后，下一关开局5秒的自动闲置 === ",
                                      _, true, 0.0, true, 1.0);
    g_cBlockTransition.AddChangeHook(OnCvarChanged);

    g_cDebug = CreateConVar("All_round_block_auto_idle_debug", "0",
                            "=== 阻止自动闲置的调试日志（0：关 | 1：开） === ",
                            _, true, 0.0, true, 1.0);
    g_cDebug.AddChangeHook(OnCvarChanged);

    g_cTimerOffset = CreateConVar("All_round_block_auto_idle_timer_offset", "-1",
                                  "=== m_GoAFKTimer.m_timestamp 偏移覆盖（-1：自动按 m_lookatPlayer - 4 推算；仅排查偏移时填写） === ",
                                  FCVAR_NONE, true, -1.0, true, 65535.0);
    g_cTimerOffset.AddChangeHook(OnCvarChanged);

    SyncCvars();

    RegConsoleCmd("sm_block_auto_idle_probe", Cmd_Probe,
                  "诊断：打印自动闲置拦截器状态");
    RegAdminCmd("sm_block_auto_idle_timer", Cmd_SimulateTimer, ADMFLAG_ROOT,
                "诊断：写入 m_GoAFKTimer（1=复活1秒，5=过图5秒），模拟自动闲置");
    RegAdminCmd("sm_block_auto_idle_direct", Cmd_SimulateDirect, ADMFLAG_ROOT,
                "诊断：直接调用 GoAwayFromKeyboard（不经过命令/手动配额），验证插件直接强制闲置默认放行");

    CreateDetours();
    EnsureTimerOffsets();

    AutoExecConfig(true, "All_round_block_auto_idle", "All_round_cfg/All_round_auto_cfg/Substructure");
}

public void OnAllPluginsLoaded()
{
    if (LibraryExists("All_round_block_auto_idle"))
    {
        PrintToServer("[BlockAutoIdle] 警告：检测到旧版 All_round_block_auto_idle 仍在运行（例如旧版 SMX 未移走）；请禁用旧版，否则两个 GoAwayFromKeyboard 钩子会叠加。");
    }
}

public void OnConfigsExecuted()
{
    SyncCvars();

    if (!EnsureTimerOffsets())
    {
        SetFailState("[BlockAutoIdle] 无法定位 m_GoAFKTimer 时间戳偏移：FindSendPropInfo(CTerrorPlayer::m_lookatPlayer) 失败，且未设置 All_round_block_auto_idle_timer_offset。");
        return;
    }

    if (!g_bSummaryPrinted)
    {
        g_bSummaryPrinted = true;
        PrintToServer("[BlockAutoIdle] v%s 已加载 | enable=%d block_afk=%d block_revive=%d block_transition=%d debug=%d | NativeAPI=未提供 | GoAwayHook=%d IsAwayHook=%d InputHook=%d | 计时器偏移: lookat=%d duration=%d timestamp=%d（override=%d）",
                      PLUGIN_VERSION, g_bEnable, g_bBlockAFK, g_bBlockRevive, g_bBlockTransition, g_bDebug,
                      (g_hGoAwayDetour != null), (g_hIsAwayDetour != null), (g_hInputGoAwayDetour != null),
                      g_iLookatOffset, g_iTimerDurationOffset, g_iTimerTimestampOffset, g_iTimerOffsetOverride);
    }
}

public void OnPluginEnd()
{
    g_bPluginShuttingDown = true;
    if (g_hGoAwayDetour != null)
    {
        g_hGoAwayDetour.Disable(Hook_Pre, DD_GoAwayFromKeyboard_Pre);
        delete g_hGoAwayDetour;
        g_hGoAwayDetour = null;
    }
    if (g_hIsAwayDetour != null)
    {
        g_hIsAwayDetour.Disable(Hook_Pre, DD_IsAwayFromKeyboard_Pre);
        delete g_hIsAwayDetour;
        g_hIsAwayDetour = null;
    }
    if (g_hInputGoAwayDetour != null)
    {
        g_hInputGoAwayDetour.Disable(Hook_Pre, DD_Input_GoAwayFromKeyboard_Pre);
        delete g_hInputGoAwayDetour;
        g_hInputGoAwayDetour = null;
    }
    if (g_hGoAwaySDKCall != null)
    {
        delete g_hGoAwaySDKCall;
        g_hGoAwaySDKCall = null;
    }
}

public void OnClientPutInServer(int client)
{
    ResetClient(client);
}

public void OnClientDisconnect(int client)
{
    ResetClient(client);
}

void ResetClient(int client)
{
    g_iManualCredit[client]        = 0;
    g_iCreditTick[client]          = 0;
    g_iIsAwayDenied[client]        = 0;
    g_iInputCredits[client]        = 0;
    g_iTimerBlocked[client]        = 0;
    g_iTimerAllowed[client]        = 0;
    g_iOtherTimerAllowed[client]   = 0;
    g_iDirectAllowed[client]       = 0;
    g_iManualGoAwayAllowed[client] = 0;
}

public void OnCvarChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
    SyncCvars();
    if (convar == g_cTimerOffset)
    {
        if (!EnsureTimerOffsets() && g_bDebug)
            LogMessage("[BlockAutoIdle] 计时器偏移重算失败");
    }
}

void SyncCvars()
{
    g_bEnable              = g_cEnable.BoolValue;
    g_bBlockAFK            = g_cBlockAFK.BoolValue;
    g_bBlockRevive         = g_cBlockRevive.BoolValue;
    g_bBlockTransition     = g_cBlockTransition.BoolValue;
    g_bDebug               = g_cDebug.BoolValue;
    g_iTimerOffsetOverride = g_cTimerOffset.IntValue;
}

// ============================================================================
// 偏移计算
// ============================================================================
bool EnsureTimerOffsets()
{
    if (g_iTimerOffsetOverride >= 8)
    {
        g_iTimerTimestampOffset = g_iTimerOffsetOverride;
        g_iTimerDurationOffset  = g_iTimerOffsetOverride - 4;
        g_bTimerOffsetsReady    = true;
        return true;
    }

    int lookat = FindSendPropInfo("CTerrorPlayer", "m_lookatPlayer");
    if (lookat > 8)
    {
        g_iLookatOffset         = lookat;
        g_iTimerTimestampOffset = lookat - 4;
        g_iTimerDurationOffset  = lookat - 8;
        g_bTimerOffsetsReady    = true;
        return true;
    }

    g_bTimerOffsetsReady = false;
    return false;
}

// 引擎自动闲置只会写入 1.0 秒（电击/救援）或 5.0 秒（过图恢复）。
// 旧 rygive 的 GoAFKTimer(target,0.0) / All_round_go_away 写的是 0.0 秒（或插件自定义时长），
// 不能当作引擎自动计时器；否则会把旧 rygive 的闲置误拦。
bool IsEngineReviveDuration(float dur)
{
    return FloatAbs(dur - 1.0) <= 0.25;
}

bool IsEngineTransitionDuration(float dur)
{
    return FloatAbs(dur - 5.0) <= 0.25;
}

// ============================================================================
// 手动配额
// ============================================================================
void GrantManualCredit(int client)
{
    g_iManualCredit[client] = 1;
    g_iCreditTick[client]   = GetGameTickCount();
    g_iInputCredits[client]++;

    if (g_bDebug)
        LogMessage("[BlockAutoIdle] client=%d Input_GoAwayFromKeyboard，发放手动配额（tick=%d）",
                   client, g_iCreditTick[client]);
}

bool HasUsableManualCredit(int client)
{
    if (client < 1 || client > MaxClients || g_iManualCredit[client] <= 0)
        return false;

    // 固定行为（等同原 ttl=0.0）：Input_GoAwayFromKeyboard 同帧或下一帧有效，不提供配额有效期设置
    int nowTick = GetGameTickCount();
    if (g_iCreditTick[client] <= 0)
        return false;
    if (nowTick >= g_iCreditTick[client] && nowTick <= g_iCreditTick[client] + 1)
        return true;
    if (nowTick > g_iCreditTick[client] + 1)
        g_iManualCredit[client] = 0;
    return false;
}

bool ConsumeManualCredit(int client)
{
    if (!HasUsableManualCredit(client))
        return false;
    g_iManualCredit[client] = 0;
    return true;
}

// ============================================================================
// DHook 创建
// ============================================================================
void CreateDetours()
{
    GameData gd = new GameData(GAMEDATA);
    if (gd == null)
    {
        SetFailState("无法加载 gamedata: %s.txt（应位于 addons/sourcemod/gamedata/）", GAMEDATA);
        return;
    }

    g_hGoAwayDetour = DynamicDetour.FromConf(gd, "DD::CTerrorPlayer::GoAwayFromKeyboard");
    if (g_hGoAwayDetour == null || !g_hGoAwayDetour.Enable(Hook_Pre, DD_GoAwayFromKeyboard_Pre))
    {
        delete gd;
        SetFailState("DD::CTerrorPlayer::GoAwayFromKeyboard Pre 钩子创建/启用失败");
        return;
    }

    g_hIsAwayDetour = DynamicDetour.FromConf(gd, "DD::CTerrorPlayer::IsAwayFromKeyboard");
    if (g_hIsAwayDetour == null || !g_hIsAwayDetour.Enable(Hook_Pre, DD_IsAwayFromKeyboard_Pre))
    {
        delete gd;
        SetFailState("DD::CTerrorPlayer::IsAwayFromKeyboard Pre 钩子创建/启用失败");
        return;
    }

    g_hInputGoAwayDetour = DynamicDetour.FromConf(gd, "DD::CTerrorPlayer::Input_GoAwayFromKeyboard");
    if (g_hInputGoAwayDetour == null || !g_hInputGoAwayDetour.Enable(Hook_Pre, DD_Input_GoAwayFromKeyboard_Pre))
    {
        delete gd;
        SetFailState("DD::CTerrorPlayer::Input_GoAwayFromKeyboard Pre 钩子创建/启用失败");
        return;
    }

    // 诊断专用：准备一个直接 SDKCall GoAwayFromKeyboard，用来模拟“不走命令、不依赖 native 的旧插件”。
    // 准备失败不影响主功能，只是诊断命令不可用。
    StartPrepSDKCall(SDKCall_Player);
    if (PrepSDKCall_SetFromConf(gd, SDKConf_Signature, "CTerrorPlayer::GoAwayFromKeyboard"))
    {
        g_hGoAwaySDKCall = EndPrepSDKCall();
    }
    else
    {
        EndPrepSDKCall();
        g_hGoAwaySDKCall = null;
    }
    if (g_hGoAwaySDKCall == null)
        LogError("[BlockAutoIdle] 诊断用 GoAway SDKCall 准备失败，sm_block_auto_idle_direct 不可用");

    delete gd;
}

// ============================================================================
// Input_GoAwayFromKeyboard Pre：
//   手动闲置命令已真正进入引擎（没有被其它命令监听器 Stop），或插件直接调用 Input；
//   在此发放一次性手动配额：IsAway 钩子凭它交回原版判断，GoAway 钩子负责最终消费。
//   不在命令监听器里发放配额，避免命令被 All_round_go_away / 其它插件拦截后，
//   手动配额误生效而绕过其过场、禁用、冷却等保护（All_round_go_away 的拦截发生在命令层，
//   命令被 Stop 时根本不会进入 Input_GoAwayFromKeyboard）。
// ============================================================================
public MRESReturn DD_Input_GoAwayFromKeyboard_Pre(int pThis, DHookReturn hReturn)
{
    if (g_bPluginShuttingDown || !g_bEnable)
        return MRES_Ignored;

    if (pThis < 1 || pThis > MaxClients || !IsClientInGame(pThis) || IsFakeClient(pThis))
        return MRES_Ignored;
    if (GetClientTeam(pThis) != 2)
        return MRES_Ignored;

    GrantManualCredit(pThis);
    return MRES_Ignored;
}

// 只有一个真人幸存者且无真人感染者时，Input_GoAwayFromKeyboard 会提前 return，
// 不会修改 m_flLastMovement。此时不能让手动配额把原版 IsAway 变成 true，
// 否则会绕过引擎“单机/单人不自动闲置”的保护（All_round_go_away 的计时器路径不受影响）。
bool IsSoloHumanSurvivorOnly(int client)
{
    int humanSurvivors = 0;
    int humanZombies   = 0;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || IsFakeClient(i))
            continue;
        int team = GetClientTeam(i);
        if (team == 2)
            humanSurvivors++;
        else if (team == 3)
            humanZombies++;
    }
    return (humanSurvivors == 1 && humanZombies == 0 && GetClientTeam(client) == 2);
}

// ============================================================================
// IsAwayFromKeyboard Pre：
//   - block_afk 关闭时直接交回原版 IsAway（自动挂机照常发生）；
//   - 有手动配额（Input_GoAwayFromKeyboard 已运行）：交回原版 IsAway 判断，
//     只有 Input 真正写入 m_flLastMovement（或玩家确实已挂机）时原版才返回 true；
//     只有一个真人幸存者且无真人感染者时 Input 会提前 return，此时不走此分支；
//   - 其余存活真人 -> 返回 false（阻断引擎挂机自动闲置，不产生 GoAway 调用）。
//   注意：手动配额不在这里消费，留给 GoAwayFromKeyboard Pre 消费；
//   这样 All_round_go_away 单机计时器路径仍能拿到配额。
// ============================================================================
public MRESReturn DD_IsAwayFromKeyboard_Pre(int pThis, DHookReturn hReturn)
{
    if (g_bPluginShuttingDown || !g_bEnable)
        return MRES_Ignored;

    // 分项开关：关闭“阻止挂机”时完全交回原版 IsAway 判断
    if (!g_bBlockAFK)
        return MRES_Ignored;

    if (pThis < 1 || pThis > MaxClients || !IsClientInGame(pThis) || IsFakeClient(pThis))
        return MRES_Ignored;

    // 仅处理存活生还者；死亡/旁观/感染者保留原版判断（主要为减少对投票等逻辑的影响）
    if (GetClientTeam(pThis) != 2 || !IsPlayerAlive(pThis))
        return MRES_Ignored;

    if (HasUsableManualCredit(pThis) && !IsSoloHumanSurvivorOnly(pThis))
    {
        if (g_bDebug)
            LogMessage("[BlockAutoIdle] client=%d IsAway 交由原版判断（Input 手动配额有效）", pThis);
        return MRES_Ignored;
    }

    g_iIsAwayDenied[pThis]++;
    g_iTotalIsAwayDenied++;
    if (hReturn != null)
        hReturn.Value = 0;
    return MRES_Supercede;
}

// ============================================================================
// GoAwayFromKeyboard Pre：
//   - 手动配额 -> 放行；
//   - m_GoAFKTimer 已到期 -> 按 duration 区分 1s 复活 / 5s 过图，查看对应分项开关：
//       开关开 -> 拦截并失效计时器；开关关 -> 交回原版放行；
//   - 其它情况（计时器未到期/不存在） -> 直接放行（手动引擎路径或插件直接强制闲置）。
// ============================================================================
public MRESReturn DD_GoAwayFromKeyboard_Pre(int pThis, DHookReturn hReturn)
{
    if (g_bPluginShuttingDown || !g_bEnable)
        return MRES_Ignored;

    if (pThis < 1 || pThis > MaxClients || !IsClientInGame(pThis) || IsFakeClient(pThis))
        return MRES_Ignored;
    if (GetClientTeam(pThis) != 2)
        return MRES_Ignored;

    if (g_iManualCredit[pThis] > 0 && ConsumeManualCredit(pThis))
    {
        g_iManualGoAwayAllowed[pThis]++;
        if (g_bDebug)
            LogMessage("[BlockAutoIdle] client=%d GoAway 放行（手动配额）", pThis);
        return MRES_Ignored;
    }

    if (!g_bTimerOffsetsReady)
    {
        if (!g_bTimerOffsetWarned)
        {
            g_bTimerOffsetWarned = true;
            LogError("[BlockAutoIdle] 计时器偏移未就绪，无法区分自动计时器闲置；本次保守拦截 GoAway。请检查 All_round_block_auto_idle_timer_offset。");
        }
        g_iTimerBlocked[pThis]++;
        g_iTotalTimerBlocked++;
        return MRES_Supercede;
    }

    float ts           = GetEntDataFloat(pThis, g_iTimerTimestampOffset);
    float dur          = GetEntDataFloat(pThis, g_iTimerDurationOffset);
    float now          = GetGameTime();
    bool  timerElapsed = (ts > 0.0 && now >= ts);

    if (timerElapsed)
    {
        bool engineRevive     = IsEngineReviveDuration(dur);
        bool engineTransition = IsEngineTransitionDuration(dur);

        // 非 1 秒 / 5 秒计时器：旧 rygive 的 GoAFKTimer(target,0.0)、All_round_go_away
        // 或其它插件自定义时长；不是引擎自动闲置，默认放行并交给原版 GoAway。
        if (!engineRevive && !engineTransition)
        {
            g_iOtherTimerAllowed[pThis]++;
            g_iTotalOtherTimerAllowed++;
            if (g_bDebug)
                LogMessage("[BlockAutoIdle] client=%d 非引擎 1/5 秒计时器，默认放行 GoAway（duration=%.2f timestamp=%.2f now=%.2f）",
                           pThis, dur, ts, now);
            return MRES_Ignored;
        }

        bool blockTimer = engineTransition ? g_bBlockTransition : g_bBlockRevive;

        if (!blockTimer)
        {
            g_iTimerAllowed[pThis]++;
            g_iTotalTimerAllowed++;
            if (g_bDebug)
                LogMessage("[BlockAutoIdle] client=%d 计时器自动闲置分项开关关闭，放行 %s（duration=%.2f timestamp=%.2f now=%.2f）",
                           pThis, engineTransition ? "过图5秒" : "复活1秒", dur, ts, now);
            return MRES_Ignored;
        }

        // 清除 m_GoAFKTimer，避免原函数被跳过导致计时器一直到期、PreThink 每帧重入
        SetEntDataFloat(pThis, g_iTimerDurationOffset, 0.0);
        SetEntDataFloat(pThis, g_iTimerTimestampOffset, -1.0);

        g_iTimerBlocked[pThis]++;
        g_iTotalTimerBlocked++;
        if (g_bDebug)
            LogMessage("[BlockAutoIdle] client=%d 拦截计时器自动闲置并清除 m_GoAFKTimer（%s duration=%.2f timestamp=%.2f now=%.2f）",
                       pThis, engineTransition ? "过图5秒" : "复活1秒", dur, ts, now);
        return MRES_Supercede;
    }

    g_iDirectAllowed[pThis]++;
    g_iTotalDirectAllowed++;
    if (g_bDebug)
        LogMessage("[BlockAutoIdle] client=%d 直接放行 GoAway（无到期自动计时器，timestamp=%.2f）", pThis, ts);
    return MRES_Ignored;
}

// ============================================================================
// 诊断命令
// ============================================================================
void Report(const char[] fmt, any...)
{
    char buf[512];
    VFormat(buf, sizeof(buf), fmt, 2);
    PrintToServer("[BlockAutoIdle] %s", buf);
}

public Action Cmd_Probe(int client, int args)
{
    Report("===== sm_block_auto_idle_probe =====");
    Report("版本 %s | enable=%d | block_afk=%d block_revive=%d block_transition=%d | debug=%d | timer_offset_override=%d",
           PLUGIN_VERSION, g_bEnable, g_bBlockAFK, g_bBlockRevive, g_bBlockTransition,
           g_bDebug, g_iTimerOffsetOverride);
    Report("Native API：未提供（不提供旧版 BlockAutoIdle_* native 接口）");
    Report("钩子：GoAway=%s IsAway=%s Input=%s | 偏移就绪=%d（lookat=%d duration=%d timestamp=%d）",
           (g_hGoAwayDetour != null) ? "启用" : "无",
           (g_hIsAwayDetour != null) ? "启用" : "无",
           (g_hInputGoAwayDetour != null) ? "启用" : "无",
           g_bTimerOffsetsReady, g_iLookatOffset, g_iTimerDurationOffset, g_iTimerTimestampOffset);
    Report("全局累计：IsAway强制false=%d | 计时器拦截=%d | 计时器开关放行=%d | 非引擎计时器放行=%d | 直接放行=%d",
           g_iTotalIsAwayDenied, g_iTotalTimerBlocked, g_iTotalTimerAllowed, g_iTotalOtherTimerAllowed, g_iTotalDirectAllowed);
    Report("说明：IsAway强制false 为引擎每帧挂机检查的调用次数（含未挂机玩家），仅用于确认钩子生效，不代表挂机次数。");

    int   found = 0;
    float now   = GetGameTime();
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || IsFakeClient(i))
            continue;
        found++;

        float ts  = -1.0;
        float dur = -1.0;
        if (g_bTimerOffsetsReady)
        {
            ts  = GetEntDataFloat(i, g_iTimerTimestampOffset);
            dur = GetEntDataFloat(i, g_iTimerDurationOffset);
        }
        bool elapsed = (ts > 0.0 && now >= ts);

        Report("client=%2d 阵营=%d 存活=%d | timer_ts=%.2f（%s） timer_dur=%.2f（%s）| 配额=%d | IsAwayFalse=%d Input配额=%d 计时器拦截=%d 计时器开关放行=%d 非引擎计时器放行=%d 直接放行=%d 手动GoAway=%d",
               i, GetClientTeam(i), IsPlayerAlive(i), ts,
               (elapsed ? "已到期" : (ts > 0.0 ? "计时中" : "未启动")),
               dur, (ts <= 0.0 ? "未启动" : (IsEngineReviveDuration(dur) ? "复活1秒" : (IsEngineTransitionDuration(dur) ? "过图5秒" : "非引擎/插件"))),
               g_iManualCredit[i],
               g_iIsAwayDenied[i], g_iInputCredits[i], g_iTimerBlocked[i],
               g_iTimerAllowed[i], g_iOtherTimerAllowed[i], g_iDirectAllowed[i], g_iManualGoAwayAllowed[i]);
    }
    if (found == 0)
        Report("当前无真人玩家。");

    ReplyToCommand(client, "[BlockAutoIdle] 诊断已输出到服务器控制台。");
    return Plugin_Handled;
}

// ============================================================================
// 诊断命令：写入 m_GoAFKTimer，模拟电击/救援/过图计时器自动闲置
// 用法：sm_block_auto_idle_timer <秒>  （建议 1=复活1秒，5=过图5秒）
// 写入的 duration 固定为 1.0（<3秒）或 5.0（>=3秒），-- 以保持与引擎自动计时器相同的分类；
// 这样任意秒数仍可用于测分项开关，而不会被当成“非引擎计时器”放行。
// ============================================================================
public Action Cmd_SimulateTimer(int client, int args)
{
    if (args < 1)
    {
        ReplyToCommand(client, "[BlockAutoIdle] 用法：sm_block_auto_idle_timer <秒>（1=复活1秒，5=过图5秒；给所有存活真人写入 m_GoAFKTimer）");
        return Plugin_Handled;
    }

    if (!g_bEnable)
    {
        ReplyToCommand(client, "[BlockAutoIdle] 插件未启用，未写入计时器。");
        return Plugin_Handled;
    }

    if (!g_bTimerOffsetsReady)
    {
        ReplyToCommand(client, "[BlockAutoIdle] 计时器偏移未就绪，无法写入。");
        return Plugin_Handled;
    }

    char arg[32];
    GetCmdArg(1, arg, sizeof(arg));
    float seconds = StringToFloat(arg);
    if (seconds <= 0.0 || seconds > 60.0)
    {
        ReplyToCommand(client, "[BlockAutoIdle] 秒数须在 0.1 ~ 60 之间。");
        return Plugin_Handled;
    }

    int   count         = 0;
    float now           = GetGameTime();
    float writeDuration = (seconds >= 3.0) ? 5.0 : 1.0;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || IsFakeClient(i) || GetClientTeam(i) != 2 || !IsPlayerAlive(i))
            continue;

        SetEntDataFloat(i, g_iTimerDurationOffset, writeDuration);
        SetEntDataFloat(i, g_iTimerTimestampOffset, now + seconds);
        count++;
    }

    ReplyToCommand(client, "[BlockAutoIdle] 已为 %d 名存活真人写入 m_GoAFKTimer 等待=%.2f 秒（写入 duration=%.1f，%s）；到点后按对应分项开关处理。",
                   count, seconds, writeDuration, (seconds >= 3.0) ? "归过图5秒开关" : "归复活1秒开关");
    if (g_bDebug)
        LogMessage("[BlockAutoIdle] 诊断命令写入 m_GoAFKTimer：目标数=%d 等待=%.2f duration=%.1f", count, seconds, writeDuration);
    return Plugin_Handled;
}

// ============================================================================
// 诊断命令：直接 SDKCall GoAwayFromKeyboard（不走命令/手动配额、不依赖 native）
// 模拟其它插件直接强制闲置；当前没有到期计时器时应被“默认放行”。
// 用法：sm_block_auto_idle_direct
// ============================================================================
public Action Cmd_SimulateDirect(int client, int args)
{
    if (!g_bEnable)
    {
        ReplyToCommand(client, "[BlockAutoIdle] 插件未启用，未执行直接闲置诊断。");
        return Plugin_Handled;
    }
    if (g_hGoAwaySDKCall == null)
    {
        ReplyToCommand(client, "[BlockAutoIdle] 诊断用 GoAway SDKCall 不可用（见错误日志）。");
        return Plugin_Handled;
    }

    int count = 0;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || IsFakeClient(i) || GetClientTeam(i) != 2 || !IsPlayerAlive(i))
            continue;
        SDKCall(g_hGoAwaySDKCall, i);
        count++;
    }

    ReplyToCommand(client, "[BlockAutoIdle] 已直接 SDKCall GoAwayFromKeyboard %d 名玩家（未经过命令/手动配额）；正常应进入闲置，probe 的“直接放行”计数应增加。", count);
    if (g_bDebug)
        LogMessage("[BlockAutoIdle] 诊断命令直接调用 GoAwayFromKeyboard：目标数=%d", count);
    return Plugin_Handled;
}
