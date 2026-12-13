/**
 * ============================================================================
 *  [L4D2] 修复连接更快的新玩家抢掉占位bot的问题
 * ============================================================================
 *
 * 作者：DeepSeek
 *
 * 背景：换图/过关时，引擎只会为"还没连上的玩家"创建占位 Bot；
 *       其余上一关的生还者 Bot 要等玩家真正加入后才恢复，
 *       结果进服玩家直接以全新生还者加入（只有手枪），装备全丢。
 *
 * 做法：在 DD::CreateInfoTransitioningPlayers 的 Post（占位 Bot 刚建好）里，
 *       抢先调用一次 RestoreTransitionedSurvivorBots，
 *       把上一关其余 Bot（带装备）也建出来，之后进服玩家会接管它们。
 *
 * 安全：提前执行过后，给 DD::RestoreTransitionedSurvivorBots 的 Pre 返回
 *       MRES_Supercede，跳过引擎的第二次调用，避免旧计数遍历已释放数组。
 *
 * 占位保护：同时 Hook DD::CDirector::IsHumanSpectatorValid 的 Pre。
 *       对仍处于“已连接但尚未完全进入游戏”的旧玩家占位 Bot，
 *       用 GetClientOfUserId 判断 userID 是否仍然有效；有效则强制返回 1，
 *       阻止连接更快的新玩家接管该占位 Bot。
 * ============================================================================
 */

#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>
#include <dhooks>

#define PLUGIN_VERSION "1.0.0"

DynamicDetour g_ddRestoreTransitionedSurvivorBot;
DynamicDetour g_ddCreateInfoTransitioningPlayers;
DynamicDetour g_ddIsHumanSpectatorValid;

Handle        g_hSDK_RestoreTransitionedSurvivorBots;

bool          g_bEarlyRestoreDone;
bool          g_bInEarlyRestore;
bool          g_bTRF_Enabled;
bool          g_bDebugLog;

ConVar        g_cvEnabled;
ConVar        g_cvDebug;

public Plugin myinfo =
{
    name        = "[L4D2] 修复连接更快的新玩家抢掉占位bot的问题",
    author      = "DeepSeek | Easy",
    description = "修复连接更快的新玩家抢掉占位bot的问题",
    version     = PLUGIN_VERSION,
    url         = ""
};

public void OnPluginStart()
{
    g_cvEnabled = CreateConVar("l4d2_transition_wrest_fix_enabled", "1",
                               "=== 是否启用过渡 Bot 提前恢复（0：否 | 1：是） === ", FCVAR_NOTIFY, true, 0.0, true, 1.0);
    g_cvDebug   = CreateConVar("l4d2_transition_wrest_fix_debug", "0",
                               "=== 调试日志（0：否 | 1：是） === ", FCVAR_NOTIFY, true, 0.0, true, 1.0);

    AutoExecConfig(true, "l4d2_transition_wrest_fix");

    g_bTRF_Enabled = g_cvEnabled.BoolValue;
    g_bDebugLog    = g_cvDebug.BoolValue;

    g_cvEnabled.AddChangeHook(OnCvarChanged);
    g_cvDebug.AddChangeHook(OnCvarChanged);

    InitGameData();
    EnableDetours(true);

    HookEvent("round_start", Event_RoundStart, EventHookMode_PostNoCopy);
}

void OnCvarChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
    g_bTRF_Enabled = g_cvEnabled.BoolValue;
    g_bDebugLog    = g_cvDebug.BoolValue;
}

public void OnPluginEnd()
{
    EnableDetours(false);
}

public void OnMapStart()
{
    g_bEarlyRestoreDone = false;
    g_bInEarlyRestore   = false;
}

public void Event_RoundStart(Event event, const char[] name, bool dontBroadcast)
{
    // 新一回合：允许下一次过渡再次提前恢复
    g_bEarlyRestoreDone = false;
}

void EnableDetours(bool enable)
{
    if (enable)
    {
        if (g_ddRestoreTransitionedSurvivorBot != null)
        {
            g_ddRestoreTransitionedSurvivorBot.Enable(Hook_Pre, DD_RestoreTransitionedSurvivorBot_Pre);
            g_ddRestoreTransitionedSurvivorBot.Enable(Hook_Post, DD_RestoreTransitionedSurvivorBot_Post);
        }

        if (g_ddIsHumanSpectatorValid != null)
            g_ddIsHumanSpectatorValid.Enable(Hook_Pre, DD_IsHumanSpectatorValid_Pre);
    }
    else
    {
        if (g_ddRestoreTransitionedSurvivorBot != null)
        {
            g_ddRestoreTransitionedSurvivorBot.Disable(Hook_Pre, DD_RestoreTransitionedSurvivorBot_Pre);
            g_ddRestoreTransitionedSurvivorBot.Disable(Hook_Post, DD_RestoreTransitionedSurvivorBot_Post);
        }

        if (g_ddIsHumanSpectatorValid != null)
            g_ddIsHumanSpectatorValid.Disable(Hook_Pre, DD_IsHumanSpectatorValid_Pre);
    }
}

void InitGameData()
{
    GameData hGameData = new GameData("l4d2_transition_wrest_fix");
    if (hGameData == null)
    {
        SetFailState("无法加载 gamedata/l4d2_transition_wrest_fix.txt");
        return;
    }

    StartPrepSDKCall(SDKCall_Static);
    if (PrepSDKCall_SetFromConf(hGameData, SDKConf_Signature, "RestoreTransitionedSurvivorBots"))
        g_hSDK_RestoreTransitionedSurvivorBots = EndPrepSDKCall();
    if (g_hSDK_RestoreTransitionedSurvivorBots == null)
        SetFailState("创建 SDKCall RestoreTransitionedSurvivorBots 失败");

    g_ddRestoreTransitionedSurvivorBot = DynamicDetour.FromConf(hGameData, "DD::RestoreTransitionedSurvivorBots");
    if (!g_ddRestoreTransitionedSurvivorBot)
        SetFailState("无法创建 DynamicDetour \"DD::RestoreTransitionedSurvivorBots\"");

    g_ddCreateInfoTransitioningPlayers = DynamicDetour.FromConf(hGameData, "DD::CreateInfoTransitioningPlayers");
    if (!g_ddCreateInfoTransitioningPlayers)
        SetFailState("无法创建 DynamicDetour \"DD::CreateInfoTransitioningPlayers\"");
    if (!g_ddCreateInfoTransitioningPlayers.Enable(Hook_Post, DD_CreateInfoTransitioningPlayers_Post))
        SetFailState("无法挂钩 \"DD::CreateInfoTransitioningPlayers\" 的 Post");

    g_ddIsHumanSpectatorValid = DynamicDetour.FromConf(hGameData, "DD::CDirector::IsHumanSpectatorValid");
    if (!g_ddIsHumanSpectatorValid)
        SetFailState("无法创建 DynamicDetour \"DD::CDirector::IsHumanSpectatorValid\"");

    delete hGameData;
}

void TRFLog(const char[] fmt, any...)
{
    if (!g_bDebugLog)
        return;

    char buf[512];
    VFormat(buf, sizeof buf, fmt, 2);
    PrintToServer("%s", buf);
}

MRESReturn DD_IsHumanSpectatorValid_Pre(Address pThis, DHookReturn hReturn, DHookParam hParams)
{
    if (!g_bTRF_Enabled)
        return MRES_Ignored;

    int bot = hParams.Get(1);
    if (!bot || !IsValidEntity(bot))
        return MRES_Ignored;

    int userid = GetEntProp(bot, Prop_Send, "m_humanSpectatorUserID");
    int client = GetClientOfUserId(userid);

    // 只处理“玩家仍然连接着”的占位 Bot。
    // 原始 Transition Restore Fix 就是用 GetClientOfUserId 而不是
    // IsClientInGame 来判断，从而覆盖正在加载、尚未完全进入游戏的玩家。
    if (!client)
        return MRES_Ignored;

    TRFLog("[TransitionWrestFix] protect placeholder Bot=%d userid=%d client=%d (connected=%d inGame=%d)",
           bot, userid, client,
           IsClientConnected(client) ? 1 : 0,
           IsClientInGame(client) ? 1 : 0);

    hReturn.Value = 1;
    return MRES_Supercede;
}

MRESReturn DD_RestoreTransitionedSurvivorBot_Pre()
{
    // ★ 已经提前执行过：跳过引擎的后续调用。
    //
    //   RestoreTransitionedSurvivorBots 的结尾会把 g_SavedSurvivorBots 的条目
    //   搬进 g_SavedLevelRestartSurvivorBots，然后 Purge(g_SavedSurvivorBots)；
    //   但保存计数（GetSavedSurvivorBotCount 读的 dword）不会清零。
    //   若此时再执行一次，它会用旧计数遍历【已释放】的数组 → 野指针。
    if (g_bEarlyRestoreDone && !g_bInEarlyRestore)
        return MRES_Supercede;

    return MRES_Ignored;
}

MRESReturn DD_RestoreTransitionedSurvivorBot_Post()
{
    return MRES_Ignored;
}

MRESReturn DD_CreateInfoTransitioningPlayers_Post()
{
    TRFLog("[SurvivorIdentity] CreateInfoTransitioningPlayers Post 触发 (TRF=%d earlyDone=%d inEarly=%d)",
           g_bTRF_Enabled, g_bEarlyRestoreDone, g_bInEarlyRestore);

    if (!g_bTRF_Enabled || g_bEarlyRestoreDone || g_bInEarlyRestore)
        return MRES_Ignored;
    if (g_hSDK_RestoreTransitionedSurvivorBots == null)
        return MRES_Ignored;

    g_bInEarlyRestore = true;
    SDKCall(g_hSDK_RestoreTransitionedSurvivorBots);
    g_bInEarlyRestore   = false;
    g_bEarlyRestoreDone = true;

    TRFLog("[SurvivorIdentity] 占位 Bot 已创建 → 提前恢复其余过渡 Bot（进服玩家将接管 Bot 而非直接加入）");

    return MRES_Ignored;
}
