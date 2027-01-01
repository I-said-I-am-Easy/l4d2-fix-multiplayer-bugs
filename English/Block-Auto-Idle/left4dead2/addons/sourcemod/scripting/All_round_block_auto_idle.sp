#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>
#include <dhooks>

// ============================================================================
//  [L4D2] Block Engine Auto-Idle
//  Version: 2.0.3 (stable; 2.0.x rewrite: blocks only engine auto-idle sources, no native API)
//
//  Features:
//    1. Blocks only engine auto-idle:
//         - AFK timeout: hook CTerrorPlayer::IsAwayFromKeyboard and return false when there is no manual credit;
//         - Timer-based auto-idle: defibrillator revive 1s / rescue 1s / transition restore 5s;
//           intercept in GoAwayFromKeyboard Pre when m_GoAFKTimer has expired and clear the timer.
//         - Per-case switches: block_afk / block_revive / block_transition control the three auto-idle types.
//    2. Manual idle grants a one-shot credit in CTerrorPlayer::Input_GoAwayFromKeyboard (valid on the same or next frame);
//       no credit is granted if the command never enters the engine, preserving the protection of command-intercepting
//       plugins such as All_round_go_away.
//    3. Other plugins calling L4D_GoAwayFromKeyboard / SDKCall directly: allowed by default when there is no expired auto timer.
//    4. Only engine-written 1-second / 5-second timers are treated as auto-idle; other durations (e.g., 0.0-second timers written by old
//       rygive / All_round_go_away) are treated as plugin/manual timers and allowed by default.
//    5. Provides and uses no BlockAutoIdle_* native API (the old interface has been removed).
//
//  [Compatibility / Target builds]
//    - Target builds: Windows 2243 / 2155, Linux 2243 / 2155.
//    - The m_GoAFKTimer timestamp is derived by default from the m_lookatPlayer send-prop offset minus 4;
//      if it does not match the target build, specify it explicitly via All_round_block_auto_idle_timer_offset.
//    - Do not enable together with the old All_round_block_auto_idle (_old / versions that still provide natives);
//      otherwise the two GoAwayFromKeyboard hooks will stack.
// ============================================================================

#define PLUGIN_VERSION "2.0.3"
#define GAMEDATA       "All_round_block_auto_idle"

public Plugin myinfo =
{
    name        = "[L4D2] Block Engine Auto-Idle",
    author      = "Easy | DeepSeek",
    description = "Blocks engine auto-idle only (per-case switches for AFK / 1-second revive / 5-second transition; compatible with plugin timers; no native API)",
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

// Manual command / allow path
int           g_iManualCredit[MAXPLAYERS + 1];
int           g_iCreditTick[MAXPLAYERS + 1];

// Diagnostic counters
int           g_iIsAwayDenied[MAXPLAYERS + 1];           // Times IsAway was forced to return false (called every frame; does not mean the player is AFK)
int           g_iInputCredits[MAXPLAYERS + 1];           // Manual credits granted by Input_GoAwayFromKeyboard
int           g_iTimerBlocked[MAXPLAYERS + 1];           // Times timer-based auto-idle was blocked and the timer cleared
int           g_iTimerAllowed[MAXPLAYERS + 1];           // Times the timer expired but its per-case switch was off, so it was allowed through as vanilla
int           g_iOtherTimerAllowed[MAXPLAYERS + 1];      // Times non-engine 1/5-second timers (old rygive/All_round_go_away, etc.) were allowed by default
int           g_iDirectAllowed[MAXPLAYERS + 1];          // Times GoAway was allowed directly because no auto timer had expired
int           g_iManualGoAwayAllowed[MAXPLAYERS + 1];    // Times GoAway was allowed by manual credit

int           g_iTotalIsAwayDenied;
int           g_iTotalTimerBlocked;
int           g_iTotalTimerAllowed;
int           g_iTotalOtherTimerAllowed;
int           g_iTotalDirectAllowed;

// ============================================================================
// Startup / Unload / Configuration
// ============================================================================
public void OnPluginStart()
{
    g_cEnable = CreateConVar("All_round_block_auto_idle_enable", "1",
                             "=== Plugin switch for blocking auto-idle === ",
                             _, true, 0.0, true, 1.0);
    g_cEnable.AddChangeHook(OnCvarChanged);

    g_cBlockAFK = CreateConVar("All_round_block_auto_idle_block_afk", "1",
                               "=== Whether to block AFK auto-idle === ",
                               _, true, 0.0, true, 1.0);
    g_cBlockAFK.AddChangeHook(OnCvarChanged);

    g_cBlockRevive = CreateConVar("All_round_block_auto_idle_block_revive", "1",
                                  "=== Whether to block the 1-second auto-idle after an idle player respawns === ",
                                  _, true, 0.0, true, 1.0);
    g_cBlockRevive.AddChangeHook(OnCvarChanged);

    g_cBlockTransition = CreateConVar("All_round_block_auto_idle_block_transition", "1",
                                      "=== Whether to block the 5-second auto-idle at the start of the next chapter after idling through a level === ",
                                      _, true, 0.0, true, 1.0);
    g_cBlockTransition.AddChangeHook(OnCvarChanged);

    g_cDebug = CreateConVar("All_round_block_auto_idle_debug", "0",
                            "=== Debug logging for blocking auto-idle (0: off | 1: on) === ",
                            _, true, 0.0, true, 1.0);
    g_cDebug.AddChangeHook(OnCvarChanged);

    g_cTimerOffset = CreateConVar("All_round_block_auto_idle_timer_offset", "-1",
                                  "=== m_GoAFKTimer.m_timestamp offset override (-1: automatically derive as m_lookatPlayer - 4; fill only when troubleshooting offsets) === ",
                                  FCVAR_NONE, true, -1.0, true, 65535.0);
    g_cTimerOffset.AddChangeHook(OnCvarChanged);

    SyncCvars();

    RegConsoleCmd("sm_block_auto_idle_probe", Cmd_Probe,
                  "Diagnostic: print auto-idle blocker status");
    RegAdminCmd("sm_block_auto_idle_timer", Cmd_SimulateTimer, ADMFLAG_ROOT,
                "Diagnostic: write m_GoAFKTimer (1=revive 1s, 5=transition 5s) to simulate auto-idle");
    RegAdminCmd("sm_block_auto_idle_direct", Cmd_SimulateDirect, ADMFLAG_ROOT,
                "Diagnostic: call GoAwayFromKeyboard directly (bypassing command/manual credit) to verify plugin-forced idle is allowed by default");

    CreateDetours();
    EnsureTimerOffsets();

    AutoExecConfig(true, "All_round_block_auto_idle", "All_round_cfg/All_round_auto_cfg/Substructure");
}

public void OnAllPluginsLoaded()
{
    if (LibraryExists("All_round_block_auto_idle"))
    {
        PrintToServer("[BlockAutoIdle] Warning: an old version of All_round_block_auto_idle is still running (e.g., an old SMX was not removed); disable the old version, otherwise the two GoAwayFromKeyboard hooks will stack.");
    }
}

public void OnConfigsExecuted()
{
    SyncCvars();

    if (!EnsureTimerOffsets())
    {
        SetFailState("[BlockAutoIdle] Unable to locate the m_GoAFKTimer timestamp offset: FindSendPropInfo(CTerrorPlayer::m_lookatPlayer) failed and All_round_block_auto_idle_timer_offset is not set.");
        return;
    }

    if (!g_bSummaryPrinted)
    {
        g_bSummaryPrinted = true;
        PrintToServer("[BlockAutoIdle] v%s loaded | enable=%d block_afk=%d block_revive=%d block_transition=%d debug=%d | NativeAPI=unavailable | GoAwayHook=%d IsAwayHook=%d InputHook=%d | Timer offsets: lookat=%d duration=%d timestamp=%d (override=%d)",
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
            LogMessage("[BlockAutoIdle] Failed to recalculate timer offsets");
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
// Offset calculation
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

// Engine auto-idle only writes 1.0-second (defibrillator/rescue) or 5.0-second (transition restore) timers.
// The old rygive GoAFKTimer(target,0.0) and All_round_go_away write 0.0 seconds (or a plugin-defined duration),
// which must not be treated as engine auto timers; otherwise old rygive idles would be blocked by mistake.
bool IsEngineReviveDuration(float dur)
{
    return FloatAbs(dur - 1.0) <= 0.25;
}

bool IsEngineTransitionDuration(float dur)
{
    return FloatAbs(dur - 5.0) <= 0.25;
}

// ============================================================================
// Manual credit
// ============================================================================
void GrantManualCredit(int client)
{
    g_iManualCredit[client] = 1;
    g_iCreditTick[client]   = GetGameTickCount();
    g_iInputCredits[client]++;

    if (g_bDebug)
        LogMessage("[BlockAutoIdle] client=%d Input_GoAwayFromKeyboard, granting manual credit (tick=%d)",
                   client, g_iCreditTick[client]);
}

bool HasUsableManualCredit(int client)
{
    if (client < 1 || client > MaxClients || g_iManualCredit[client] <= 0)
        return false;

    // Fixed behavior (equivalent to the original ttl=0.0): Input_GoAwayFromKeyboard is valid on the same or next frame;
    // no credit-lifetime setting is provided.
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
// DHook creation
// ============================================================================
void CreateDetours()
{
    GameData gd = new GameData(GAMEDATA);
    if (gd == null)
    {
        SetFailState("Failed to load gamedata: %s.txt (should be located in addons/sourcemod/gamedata/)", GAMEDATA);
        return;
    }

    g_hGoAwayDetour = DynamicDetour.FromConf(gd, "DD::CTerrorPlayer::GoAwayFromKeyboard");
    if (g_hGoAwayDetour == null || !g_hGoAwayDetour.Enable(Hook_Pre, DD_GoAwayFromKeyboard_Pre))
    {
        delete gd;
        SetFailState("Failed to create/enable the DD::CTerrorPlayer::GoAwayFromKeyboard Pre hook");
        return;
    }

    g_hIsAwayDetour = DynamicDetour.FromConf(gd, "DD::CTerrorPlayer::IsAwayFromKeyboard");
    if (g_hIsAwayDetour == null || !g_hIsAwayDetour.Enable(Hook_Pre, DD_IsAwayFromKeyboard_Pre))
    {
        delete gd;
        SetFailState("Failed to create/enable the DD::CTerrorPlayer::IsAwayFromKeyboard Pre hook");
        return;
    }

    g_hInputGoAwayDetour = DynamicDetour.FromConf(gd, "DD::CTerrorPlayer::Input_GoAwayFromKeyboard");
    if (g_hInputGoAwayDetour == null || !g_hInputGoAwayDetour.Enable(Hook_Pre, DD_Input_GoAwayFromKeyboard_Pre))
    {
        delete gd;
        SetFailState("Failed to create/enable the DD::CTerrorPlayer::Input_GoAwayFromKeyboard Pre hook");
        return;
    }

    // Diagnostic only: prepare a direct SDKCall GoAwayFromKeyboard to simulate an old plugin
    // that does not go through a command and does not rely on a native.
    // A preparation failure does not affect the main functionality; only the diagnostic command becomes unavailable.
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
        LogError("[BlockAutoIdle] Failed to prepare the diagnostic GoAway SDKCall; sm_block_auto_idle_direct is unavailable");

    delete gd;
}

// ============================================================================
// Input_GoAwayFromKeyboard Pre:
//   The manual idle command has actually entered the engine (not stopped by another command listener),
//   or a plugin called Input directly; grant a one-shot manual credit here: the IsAway hook uses it
//   to defer to vanilla logic, and the GoAway hook consumes it at the end.
//   Credits are not granted in command listeners; if the command is intercepted by
//   All_round_go_away / other plugins, the manual credit cannot take effect by mistake and bypass
//   their transition, disable, cooldown, and other protections (All_round_go_away intercepts at the
//   command layer; when the command is stopped, it never reaches Input_GoAwayFromKeyboard).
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

// When there is only one human survivor and no human infected, Input_GoAwayFromKeyboard returns early
// and does not modify m_flLastMovement. The manual credit must not make vanilla IsAway return true here,
// otherwise it would bypass the engine's "no auto-idle in solo/single-player" protection
// (All_round_go_away's timer path is unaffected).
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
// IsAwayFromKeyboard Pre:
//   - When block_afk is off, defer directly to vanilla IsAway (AFK auto-idle proceeds as usual);
//   - With manual credit (Input_GoAwayFromKeyboard has run): defer to vanilla IsAway logic;
//     vanilla returns true only when Input actually wrote m_flLastMovement (or the player is genuinely AFK);
//     when there is only one human survivor and no human infected, Input returns early, so this branch is skipped;
//   - All other living human players -> return false (blocks engine AFK auto-idle without producing a GoAway call).
//   Note: manual credit is not consumed here; it is left for GoAwayFromKeyboard Pre to consume,
//   so All_round_go_away's solo timer path can still get the credit.
// ============================================================================
public MRESReturn DD_IsAwayFromKeyboard_Pre(int pThis, DHookReturn hReturn)
{
    if (g_bPluginShuttingDown || !g_bEnable)
        return MRES_Ignored;

    // Per-case switch: when "block AFK" is off, fully defer to vanilla IsAway logic
    if (!g_bBlockAFK)
        return MRES_Ignored;

    if (pThis < 1 || pThis > MaxClients || !IsClientInGame(pThis) || IsFakeClient(pThis))
        return MRES_Ignored;

    // Only process living survivors; dead/spectator/infected players keep vanilla logic
    // (mainly to reduce impact on voting and similar logic)
    if (GetClientTeam(pThis) != 2 || !IsPlayerAlive(pThis))
        return MRES_Ignored;

    if (HasUsableManualCredit(pThis) && !IsSoloHumanSurvivorOnly(pThis))
    {
        if (g_bDebug)
            LogMessage("[BlockAutoIdle] client=%d IsAway deferred to vanilla logic (Input manual credit is valid)", pThis);
        return MRES_Ignored;
    }

    g_iIsAwayDenied[pThis]++;
    g_iTotalIsAwayDenied++;
    if (hReturn != null)
        hReturn.Value = 0;
    return MRES_Supercede;
}

// ============================================================================
// GoAwayFromKeyboard Pre:
//   - Manual credit -> allow;
//   - m_GoAFKTimer expired -> distinguish 1s revive / 5s transition by duration and check the matching switch:
//       switch on -> block and invalidate the timer; switch off -> defer to vanilla and allow;
//   - Other cases (timer not expired / absent) -> allow directly (manual engine path or plugin-forced idle).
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
            LogMessage("[BlockAutoIdle] client=%d GoAway allowed (manual credit)", pThis);
        return MRES_Ignored;
    }

    if (!g_bTimerOffsetsReady)
    {
        if (!g_bTimerOffsetWarned)
        {
            g_bTimerOffsetWarned = true;
            LogError("[BlockAutoIdle] Timer offsets are not ready; cannot distinguish timer-based auto-idle, so GoAway is conservatively blocked this time. Check All_round_block_auto_idle_timer_offset.");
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

        // Not a 1-second / 5-second timer: the old rygive GoAFKTimer(target,0.0), All_round_go_away,
        // or another plugin's custom duration; not engine auto-idle, so allow by default and hand over to vanilla GoAway.
        if (!engineRevive && !engineTransition)
        {
            g_iOtherTimerAllowed[pThis]++;
            g_iTotalOtherTimerAllowed++;
            if (g_bDebug)
                LogMessage("[BlockAutoIdle] client=%d non-engine 1/5-second timer; allowing GoAway by default (duration=%.2f timestamp=%.2f now=%.2f)",
                           pThis, dur, ts, now);
            return MRES_Ignored;
        }

        bool blockTimer = engineTransition ? g_bBlockTransition : g_bBlockRevive;

        if (!blockTimer)
        {
            g_iTimerAllowed[pThis]++;
            g_iTotalTimerAllowed++;
            if (g_bDebug)
                LogMessage("[BlockAutoIdle] client=%d timer auto-idle switch is off; allowing %s (duration=%.2f timestamp=%.2f now=%.2f)",
                           pThis, engineTransition ? "transition 5s" : "revive 1s", dur, ts, now);
            return MRES_Ignored;
        }

        // Clear m_GoAFKTimer so the timer does not stay expired and re-enter PreThink every frame
        // because the original function was skipped
        SetEntDataFloat(pThis, g_iTimerDurationOffset, 0.0);
        SetEntDataFloat(pThis, g_iTimerTimestampOffset, -1.0);

        g_iTimerBlocked[pThis]++;
        g_iTotalTimerBlocked++;
        if (g_bDebug)
            LogMessage("[BlockAutoIdle] client=%d blocked timer auto-idle and cleared m_GoAFKTimer (%s duration=%.2f timestamp=%.2f now=%.2f)",
                       pThis, engineTransition ? "transition 5s" : "revive 1s", dur, ts, now);
        return MRES_Supercede;
    }

    g_iDirectAllowed[pThis]++;
    g_iTotalDirectAllowed++;
    if (g_bDebug)
        LogMessage("[BlockAutoIdle] client=%d allowed GoAway directly (no expired auto timer, timestamp=%.2f)", pThis, ts);
    return MRES_Ignored;
}

// ============================================================================
// Diagnostic commands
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
    Report("Version %s | enable=%d | block_afk=%d block_revive=%d block_transition=%d | debug=%d | timer_offset_override=%d",
           PLUGIN_VERSION, g_bEnable, g_bBlockAFK, g_bBlockRevive, g_bBlockTransition,
           g_bDebug, g_iTimerOffsetOverride);
    Report("NativeAPI=unavailable (the old BlockAutoIdle_* native interface is not provided)");
    Report("Hooks: GoAway=%s IsAway=%s Input=%s | offsets_ready=%d (lookat=%d duration=%d timestamp=%d)",
           (g_hGoAwayDetour != null) ? "enabled" : "none",
           (g_hIsAwayDetour != null) ? "enabled" : "none",
           (g_hInputGoAwayDetour != null) ? "enabled" : "none",
           g_bTimerOffsetsReady, g_iLookatOffset, g_iTimerDurationOffset, g_iTimerTimestampOffset);
    Report("Global totals: IsAway forced false=%d | timer blocked=%d | timer switch allowed=%d | non-engine timer allowed=%d | direct allowed=%d",
           g_iTotalIsAwayDenied, g_iTotalTimerBlocked, g_iTotalTimerAllowed, g_iTotalOtherTimerAllowed, g_iTotalDirectAllowed);
    Report("Note: 'IsAway forced false' counts the engine's per-frame AFK check calls (including players who are not AFK); it is only used to confirm the hook is active and does not represent the number of AFK events.");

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

        Report("client=%2d team=%d alive=%d | timer_ts=%.2f (%s) timer_dur=%.2f (%s) | credit=%d | IsAwayFalse=%d InputCredits=%d timerBlocked=%d timerSwitchAllowed=%d otherTimerAllowed=%d directAllowed=%d manualGoAway=%d",
               i, GetClientTeam(i), IsPlayerAlive(i), ts,
               (elapsed ? "expired" : (ts > 0.0 ? "running" : "not started")),
               dur, (ts <= 0.0 ? "not started" : (IsEngineReviveDuration(dur) ? "revive 1s" : (IsEngineTransitionDuration(dur) ? "transition 5s" : "non-engine/plugin"))),
               g_iManualCredit[i],
               g_iIsAwayDenied[i], g_iInputCredits[i], g_iTimerBlocked[i],
               g_iTimerAllowed[i], g_iOtherTimerAllowed[i], g_iDirectAllowed[i], g_iManualGoAwayAllowed[i]);
    }
    if (found == 0)
        Report("There are currently no human players.");

    ReplyToCommand(client, "[BlockAutoIdle] Diagnostics have been printed to the server console.");
    return Plugin_Handled;
}

// ============================================================================
// Diagnostic command: write m_GoAFKTimer to simulate defibrillator/rescue/transition timer auto-idle
// Usage: sm_block_auto_idle_timer <seconds>  (recommended: 1=revive 1s, 5=transition 5s)
// The duration written is fixed at 1.0 (<3 seconds) or 5.0 (>=3 seconds) so that it keeps the same
// classification as engine auto timers; this way any number of seconds can still be used to test the
// per-case switches without being allowed as a "non-engine timer".
// ============================================================================
public Action Cmd_SimulateTimer(int client, int args)
{
    if (args < 1)
    {
        ReplyToCommand(client, "[BlockAutoIdle] Usage: sm_block_auto_idle_timer <seconds> (1=revive 1s, 5=transition 5s; writes m_GoAFKTimer for all living human players)");
        return Plugin_Handled;
    }

    if (!g_bEnable)
    {
        ReplyToCommand(client, "[BlockAutoIdle] Plugin is disabled; timer was not written.");
        return Plugin_Handled;
    }

    if (!g_bTimerOffsetsReady)
    {
        ReplyToCommand(client, "[BlockAutoIdle] Timer offsets are not ready; cannot write.");
        return Plugin_Handled;
    }

    char arg[32];
    GetCmdArg(1, arg, sizeof(arg));
    float seconds = StringToFloat(arg);
    if (seconds <= 0.0 || seconds > 60.0)
    {
        ReplyToCommand(client, "[BlockAutoIdle] Seconds must be between 0.1 and 60.");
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

    ReplyToCommand(client, "[BlockAutoIdle] Wrote m_GoAFKTimer for %d living human players: wait=%.2f seconds (written duration=%.1f, %s); when it expires, the matching switch will be applied.",
                   count, seconds, writeDuration, (seconds >= 3.0) ? "handled by the transition 5s switch" : "handled by the revive 1s switch");
    if (g_bDebug)
        LogMessage("[BlockAutoIdle] Diagnostic command wrote m_GoAFKTimer: targets=%d wait=%.2f duration=%.1f", count, seconds, writeDuration);
    return Plugin_Handled;
}

// ============================================================================
// Diagnostic command: direct SDKCall GoAwayFromKeyboard (no command/manual credit, no native dependency)
// Simulates another plugin forcing idle directly; with no expired timer it should be "allowed by default".
// Usage: sm_block_auto_idle_direct
// ============================================================================
public Action Cmd_SimulateDirect(int client, int args)
{
    if (!g_bEnable)
    {
        ReplyToCommand(client, "[BlockAutoIdle] Plugin is disabled; direct idle diagnostic was not executed.");
        return Plugin_Handled;
    }
    if (g_hGoAwaySDKCall == null)
    {
        ReplyToCommand(client, "[BlockAutoIdle] Diagnostic GoAway SDKCall is unavailable (see the error log).");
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

    ReplyToCommand(client, "[BlockAutoIdle] Called GoAwayFromKeyboard directly via SDKCall for %d players (bypassing commands/manual credit); they should become idle normally, and the probe's 'direct allowed' count should increase.", count);
    if (g_bDebug)
        LogMessage("[BlockAutoIdle] Diagnostic command called GoAwayFromKeyboard directly: targets=%d", count);
    return Plugin_Handled;
}
