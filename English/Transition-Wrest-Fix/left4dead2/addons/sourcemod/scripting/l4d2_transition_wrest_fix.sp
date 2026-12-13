/**
 * ============================================================================
 *  [L4D2] Fix for faster-connecting new players stealing the placeholder bots
 * ============================================================================
 *
 * Author: DeepSeek
 *
 * Background: On map change / chapter transition, the engine only creates placeholder Bots for "players who have not connected yet";
 *       the remaining survivor Bots from the previous chapter are only restored after a player actually joins,
 *       so the joining player spawns in directly as a brand-new survivor (pistol only) and all equipment is lost.
 *
 * Approach: in the Post hook of DD::CreateInfoTransitioningPlayers (right after the placeholder Bots are created),
 *       call RestoreTransitionedSurvivorBots once up front,
 *       creating the other Bots from the previous chapter (with their equipment) as well, after which joining players take them over.
 *
 * Safety: after running early, return MRES_Supercede from the Pre hook of DD::RestoreTransitionedSurvivorBots
 *       to skip the engine's second call and avoid the stale count iterating an already-freed array.
 *
 * Placeholder protection: also hook the Pre of DD::CDirector::IsHumanSpectatorValid.
 *       For a placeholder Bot whose owner is still "connected but not fully in game",
 *       use GetClientOfUserId to check whether the userID is still valid; if so, force
 *       the result to 1 so a faster-connecting new player cannot take over that Bot.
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
    name        = "[L4D2] Transition Placeholder Bot Fix",
    author      = "DeepSeek | Easy",
    description = "Fix faster-connecting new players taking over transition placeholder bots",
    version     = PLUGIN_VERSION,
    url         = ""
};

public void OnPluginStart()
{
    g_cvEnabled = CreateConVar("l4d2_transition_wrest_fix_enabled", "1",
                               "=== Enable early restore of transition Bots (0: No | 1: Yes) === ", FCVAR_NOTIFY, true, 0.0, true, 1.0);
    g_cvDebug   = CreateConVar("l4d2_transition_wrest_fix_debug", "0",
                               "=== Debug logging (0: No | 1: Yes) === ", FCVAR_NOTIFY, true, 0.0, true, 1.0);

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
    // New round: allow the next transition to do the early restore again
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
        SetFailState("Failed to load gamedata/l4d2_transition_wrest_fix.txt");
        return;
    }

    StartPrepSDKCall(SDKCall_Static);
    if (PrepSDKCall_SetFromConf(hGameData, SDKConf_Signature, "RestoreTransitionedSurvivorBots"))
        g_hSDK_RestoreTransitionedSurvivorBots = EndPrepSDKCall();
    if (g_hSDK_RestoreTransitionedSurvivorBots == null)
        SetFailState("Failed to create SDKCall RestoreTransitionedSurvivorBots");

    g_ddRestoreTransitionedSurvivorBot = DynamicDetour.FromConf(hGameData, "DD::RestoreTransitionedSurvivorBots");
    if (!g_ddRestoreTransitionedSurvivorBot)
        SetFailState("Failed to create DynamicDetour \"DD::RestoreTransitionedSurvivorBots\"");

    g_ddCreateInfoTransitioningPlayers = DynamicDetour.FromConf(hGameData, "DD::CreateInfoTransitioningPlayers");
    if (!g_ddCreateInfoTransitioningPlayers)
        SetFailState("Failed to create DynamicDetour \"DD::CreateInfoTransitioningPlayers\"");
    if (!g_ddCreateInfoTransitioningPlayers.Enable(Hook_Post, DD_CreateInfoTransitioningPlayers_Post))
        SetFailState("Failed to hook the Post of \"DD::CreateInfoTransitioningPlayers\"");

    g_ddIsHumanSpectatorValid = DynamicDetour.FromConf(hGameData, "DD::CDirector::IsHumanSpectatorValid");
    if (!g_ddIsHumanSpectatorValid)
        SetFailState("Failed to create DynamicDetour \"DD::CDirector::IsHumanSpectatorValid\"");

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

    // Only handle a placeholder Bot whose owner is still connected.
    // The original Transition Restore Fix uses GetClientOfUserId rather than
    // IsClientInGame, covering players who are connected but still loading.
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
    // ★ Already executed early: skip the engine's follow-up call.
    //
    //   The end of RestoreTransitionedSurvivorBots moves the entries of g_SavedSurvivorBots
    //   into g_SavedLevelRestartSurvivorBots and then calls Purge(g_SavedSurvivorBots);
    //   but the saved count (the dword read by GetSavedSurvivorBotCount) is never zeroed.
    //   Running it again now would iterate the [freed] array with the old count → wild pointer.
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
    TRFLog("[SurvivorIdentity] CreateInfoTransitioningPlayers Post fired (TRF=%d earlyDone=%d inEarly=%d)",
           g_bTRF_Enabled, g_bEarlyRestoreDone, g_bInEarlyRestore);

    if (!g_bTRF_Enabled || g_bEarlyRestoreDone || g_bInEarlyRestore)
        return MRES_Ignored;
    if (g_hSDK_RestoreTransitionedSurvivorBots == null)
        return MRES_Ignored;

    g_bInEarlyRestore = true;
    SDKCall(g_hSDK_RestoreTransitionedSurvivorBots);
    g_bInEarlyRestore   = false;
    g_bEarlyRestoreDone = true;

    TRFLog("[SurvivorIdentity] Placeholder Bots created → restoring the remaining transition Bots early (joining players will take over Bots instead of spawning in directly)");

    return MRES_Ignored;
}
