#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <dhooks>

// ============================================================================
//  [L4D2] Block engine auto-idle
//
//  It does only two things (target version: 2243):
//    ① Block auto-idle after "a defibrillator revives a player"
//    ② Block auto-idle when "a player idles until director_afk_timeout"
//
//  Does not block: players issuing go_away_from_keyboard themselves, or idle forced by other plugins.
//
//  ---------------------------------------------------------------------------
//  Implementation basis (confirmed by disassembling server_srv.so 2243)
//
//    CTerrorPlayer::GoAwayFromKeyboard()   @0x009a2330
//      · Its only E8 caller is CTerrorPlayer::PreThink @0x009c7ed2
//      · Internally it calls SurvivorBot::SetHumanSpectator() to complete "becoming an idler"
//
//    Whichever path triggers the auto-idle (AFK timeout / defibrillator revive / map-change restore),
//    it always ends up in this single function. Superceding at its entry is equivalent to cutting off every auto-idle.
//
//  ---------------------------------------------------------------------------
//  About "blocking every frame" (this is not a bug, it is inevitable)
//
//    The engine recomputes the AFK timer in every PreThink (based on "last activity time" and
//    director_afk_timeout), then decides whether the player should idle. For a genuinely AFK player this check
//    holds on every tick, so we block once every tick (measured 128 times/sec = the server
//    tickrate).
//
//    We once tried refilling the timer into the future when blocking, and measurement showed [it is completely ineffective]: on the engine's next tick
//    it is recomputed and overwritten. Therefore this plugin performs no memory writes at all — it only installs one function-entry hook,
//    which neither depends on offsets nor corrupts entities by writing the wrong field.
//
//  ---------------------------------------------------------------------------
//  How to tell "manual" from "automatic" (one-shot credit, not a time window)
//
//    go_away_from_keyboard is a client command → AddCommandListener can capture it.
//    Each time a command arrives, record [credit = 1] for that player, plus a timestamp used for expiry.
//
//    The GoAwayFromKeyboard Pre hook: if credit > 0, consume one and allow; otherwise block.
//
//    ⚠️ Early versions used a "5-second time window", which had a real hole:
//      after a command arrived, if that idle never actually happened (blocked by another plugin's cooldown, or the player's conditions
//      were not met), the window stayed open; then for the next 5 seconds every [automatic] idle attempt by the engine would be
//      wrongly allowed. With a one-shot credit, one command can allow at most one call, which plugs this hole.
//
//    ✔ About "delayed idle" (confirmed by measurement; no need to worry that the credit lifetime is too short):
//      All_round_go_away's xiaolinRM_goafk_*_interval does not delay executing the same
//      idle; instead, when the interval expires it [re-issues a go_away_from_keyboard command]
//      (a FakeClientCommand in its OnPlayerRunCmd). So every real idle
//      attempt is immediately preceded by a command → the credit is always fresh.
//      Measured log (3-second interval, this plugin's credit lifetime 0.1 second):
//          23:27:00  received manual go_away_from_keyboard, issued 1 credit
//          23:27:03  received manual go_away_from_keyboard, issued 1 credit   ← re-issued
//          23:27:03  allowed (player manual idle, remaining credit 0)
//      The credit lifetime only has to cover the few ticks between "command → engine call", and is unrelated to the idle interval.
//
//    If other plugins call it directly via "writing m_GoAFKTimer" or "the L4D_GoAwayFromKeyboard native"
//    (bypassing the command, i.e. not triggering the command listener above), they must call
//    BlockAutoIdle_AllowOnce(client) to allow one call. The team-control idle in rygive.sp is
//    exactly this case, and has already been wired up in its source.
// ============================================================================

#define PLUGIN_VERSION      "1.0.0"
#define GAMEDATA            "All_round_block_auto_idle"

#define DEFAULT_CREDIT_TTL  1.0     // Lifetime of the manual credit (seconds).
                                    //   It only needs to cover the few ticks between "command → engine calling GoAwayFromKeyboard",
                                    //   and is unrelated to All_round_go_away's idle interval (it re-issues the command).
                                    //   Keeping it small narrows the window where "the credit gets consumed by an auto-idle when the command did not take effect".
#define LOG_THROTTLE_NORMAL 60.0    // Minimum interval (seconds) between "blocked" log lines per player in steady state
public Plugin myinfo =
{
    name        = "[L4D2] Block Engine Auto Idle",
    author      = "Easy | DeepSeek",
    description = "Block engine auto-idle and provide an allow-once native for forced-idle plugins",
    version     = PLUGIN_VERSION,
    url         = ""
};

ConVar        g_cEnable;
ConVar        g_cCreditTtl;
ConVar        g_cDebug;

bool          g_bEnable    = true;
float         g_fCreditTtl = DEFAULT_CREDIT_TTL;
bool          g_bDebug;

int           g_iManualCredit[MAXPLAYERS + 1];    // Remaining number of allows (+1 for each manual command received)
float         g_fManualTime[MAXPLAYERS + 1];      // Timestamp when the credit was created (used for the expiry check when ttl > 0)
int           g_iCreditTick[MAXPLAYERS + 1];      // Tick when the credit was created (used for the "next frame" check when ttl = 0)
bool          g_bAllowOnce[MAXPLAYERS + 1];       // One-shot allow requested by other plugins through the native
float         g_fLastBlockLog[MAXPLAYERS + 1];    // Time of the last "blocked" log line per player (used for throttling)
bool          g_bLoggedOnce[MAXPLAYERS + 1];      // Whether this player's first block has already been logged
int           g_iBlocked[MAXPLAYERS + 1];         // Accumulated number of blocks per player

DynamicDetour g_hGoAwayDetour;

int           g_iBlockCount;    // Global accumulated block count (for diagnostics)

// ============================================================================
// Native interface: allow one forced idle on behalf of other plugins
// ============================================================================
public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int errMax)
{
    CreateNative("BlockAutoIdle_AllowOnce", Native_AllowOnce);
    CreateNative("BlockAutoIdle_IsEnabled", Native_IsEnabled);
    RegPluginLibrary("All_round_block_auto_idle");
    return APLRes_Success;
}

public any Native_AllowOnce(Handle plugin, int numParams)
{
    int client = GetNativeCell(1);
    if (client >= 1 && client <= MaxClients)
        g_bAllowOnce[client] = true;
    return 0;
}

public any Native_IsEnabled(Handle plugin, int numParams)
{
    return g_bEnable;
}

// ============================================================================
// Startup
// ============================================================================
public void OnPluginStart()
{
    LoadTranslations("All_round_block_auto_idle.phrases");
    g_cEnable = CreateConVar("All_round_block_auto_idle_enable", "1",
                             "=== Whether to block engine auto-idle (0: No | 1: Yes) === ", _, true, 0.0, true, 1.0);
    g_cEnable.AddChangeHook(OnCvarChanged);

    g_cCreditTtl = CreateConVar("All_round_block_auto_idle_manual_ttl", "0.0",
                                "=== Lifetime of the manual idle credit (seconds | 0: the credit is only valid in the frame the command was received (allows only one call in the same frame)) === ",
                                _, true, 0.0, true, 30.0);
    g_cCreditTtl.AddChangeHook(OnCvarChanged);

    g_cDebug = CreateConVar("All_round_block_auto_idle_debug", "0",
                            "=== Debug logging (0: Off | 1: On, at most one line per minute per AFK player) === ", _, true, 0.0, true, 1.0);
    g_cDebug.AddChangeHook(OnCvarChanged);

    SyncCvars();

    AddCommandListener(OnCommand_GoAway, "go_away_from_keyboard");

    RegConsoleCmd("sm_block_auto_idle_probe", Cmd_Probe,
                  "Diagnostic: print the auto-idle blocker status");

    CreateDetour();

    //auto-generate cfg
    AutoExecConfig(true, "All_round_block_auto_idle");

    // Load info is gated by the debug switch so that nothing is spammed to the log when debug is off
    if (g_bDebug)
        LogMessage("[BlockAutoIdle] Loaded version=%s enable=%d credit_ttl=%.1f",
                   PLUGIN_VERSION, g_bEnable, g_fCreditTtl);
}

public void OnAllPluginsLoaded()
{
    // If gamedata failed to load in OnPluginStart, try again here (all extensions are ready by now)
    if (g_hGoAwayDetour == null)
        CreateDetour();
}

public void OnPluginEnd()
{
    if (g_hGoAwayDetour != null)
    {
        g_hGoAwayDetour.Disable(Hook_Pre, DD_GoAwayFromKeyboard_Pre);
        delete g_hGoAwayDetour;
        g_hGoAwayDetour = null;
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
    g_iManualCredit[client] = 0;
    g_fManualTime[client]   = 0.0;
    g_iCreditTick[client]   = 0;
    g_bAllowOnce[client]    = false;
    g_fLastBlockLog[client] = 0.0;
    g_bLoggedOnce[client]   = false;
    g_iBlocked[client]      = 0;
}

public void OnCvarChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
    SyncCvars();
}

void SyncCvars()
{
    g_bEnable    = g_cEnable.BoolValue;
    g_fCreditTtl = g_cCreditTtl.FloatValue;
    g_bDebug     = g_cDebug.BoolValue;
}

// ============================================================================
// Create the entry hook for GoAwayFromKeyboard
// ============================================================================
void CreateDetour()
{
    GameData gd = new GameData(GAMEDATA);
    if (gd == null)
    {
        SetFailState("Unable to load gamedata: %s.txt (it should be located in addons/sourcemod/gamedata/)", GAMEDATA);
        return;
    }

    g_hGoAwayDetour = DynamicDetour.FromConf(gd, "DD::CTerrorPlayer::GoAwayFromKeyboard");
    if (g_hGoAwayDetour == null)
    {
        delete gd;
        SetFailState("Unable to create DynamicDetour: \"DD::CTerrorPlayer::GoAwayFromKeyboard\"");
        return;
    }

    if (!g_hGoAwayDetour.Enable(Hook_Pre, DD_GoAwayFromKeyboard_Pre))
    {
        delete gd;
        SetFailState("Failed to enable the Pre hook of DD::CTerrorPlayer::GoAwayFromKeyboard");
        return;
    }

    delete gd;

    if (g_bDebug)
        LogMessage("[BlockAutoIdle] GoAwayFromKeyboard Pre hook enabled");
}

// ============================================================================
// Try to consume one manual idle credit. Returning true means this call should be allowed.
//
//   g_fCreditTtl > 0 : the credit is valid while it lives, and is cleared immediately after one allow.
//   g_fCreditTtl = 0 : the credit allows one call only [on the frame following the command's frame].
//
// Why ttl = 0 uses "the next frame" rather than "this frame":
//   The engine does not call GoAwayFromKeyboard in the same tick in which it processes the
//   go_away_from_keyboard command; it triggers it on the next tick from PreThink (All_round_go_away's
//   delayed idle works the same way, by re-issuing the command). If the credit were limited to "this frame only",
//   the manual idle would be blocked by this plugin itself. Here GetGameTickCount() is used to precisely check tick + 1.
//
//   Three cases:
//     nowTick <= command frame      → not yet at the next frame, keep the credit, block this call for now
//     nowTick == command frame + 1  → exactly the next frame, allow and clear the credit
//     nowTick >  command frame + 1  → missed the window, invalidate the credit
// ============================================================================
bool TryConsumeManualCredit(int client)
{
    if (g_fCreditTtl <= 0.0)
    {
        int nowTick = GetGameTickCount();

        if (nowTick <= g_iCreditTick[client])
            return false;    // Not yet at the next frame, keep the credit

        if (nowTick == g_iCreditTick[client] + 1)
        {
            g_iManualCredit[client] = 0;    // Allow and clear
            return true;
        }

        g_iManualCredit[client] = 0;    // Missed the window, invalidate
        return false;
    }

    // ttl > 0: decide by time
    if ((GetGameTime() - g_fManualTime[client]) <= g_fCreditTtl)
    {
        g_iManualCredit[client] = 0;    // Allow and clear
        return true;
    }

    g_iManualCredit[client] = 0;    // Expired, invalidate
    return false;
}

// ============================================================================
// Core: the GoAwayFromKeyboard entry
//
//   Allow: ① one-shot allow requested by other plugins through BlockAutoIdle_AllowOnce()
//          ② the credit produced by a player's manual go_away_from_keyboard (each command allows only one call)
//   Block: everything else — AFK timeout, idle after a defibrillator revive, idle restored when changing maps
// ============================================================================
public MRESReturn DD_GoAwayFromKeyboard_Pre(int pThis, DHookReturn hReturn)
{
    if (!g_bEnable)
        return MRES_Ignored;

    if (pThis < 1 || pThis > MaxClients)
        return MRES_Ignored;

    // Only handle [real players + survivor team].
    //   · Bots: the engine calls this function for bots on every frame (even when there is not a single real player on the survivor team),
    //     blocking a bot's idle is meaningless; allowing it avoids pointless blocks and log spam.
    //   · Spectators / infected: idle is meaningless for these teams, so allow it.
    if (!IsClientInGame(pThis) || IsFakeClient(pThis) || GetClientTeam(pThis) != 2)
        return MRES_Ignored;

    // ① Allow requested by other plugins
    if (g_bAllowOnce[pThis])
    {
        g_bAllowOnce[pThis] = false;
        if (g_bDebug)
            LogMessage("[BlockAutoIdle] client=%d allowed (requested by another plugin)", pThis);
        return MRES_Ignored;
    }

    // ② The player's manual idle credit (one-shot: cleared right after allowing, so it never allows repeatedly)
    if (g_iManualCredit[pThis] > 0 && TryConsumeManualCredit(pThis))
    {
        if (g_bDebug)
            LogMessage("[BlockAutoIdle] client=%d allowed (player manual idle)", pThis);
        return MRES_Ignored;
    }

    // ③ Everything else is blocked
    g_iBlockCount++;
    g_iBlocked[pThis]++;

    // Logging: the first block is always logged (so it is easy to confirm the hook is working), afterwards at most one line per minute
    if (g_bDebug)
    {
        float now   = GetGameTime();
        bool  first = !g_bLoggedOnce[pThis];

        if (first || (now - g_fLastBlockLog[pThis]) >= LOG_THROTTLE_NORMAL)
        {
            g_bLoggedOnce[pThis]   = true;
            g_fLastBlockLog[pThis] = now;

            LogMessage("[BlockAutoIdle] client=%d blocked engine auto-idle (player total %d, global total %d%s)",
                       pThis, g_iBlocked[pThis], g_iBlockCount,
                       first ? ", first time" : ", at most one line per minute afterwards");
        }
    }

    return MRES_Supercede;
}

// ============================================================================
// Command listener: issue one credit for a player's manual idle
// ============================================================================
public Action OnCommand_GoAway(int client, const char[] command, int argc)
{
    // client may be 0 when the command comes from the server itself, so only handle real players here
    if (client < 1 || client > MaxClients)
        return Plugin_Continue;
    if (!IsClientInGame(client) || IsFakeClient(client))
        return Plugin_Continue;

    g_iManualCredit[client] = 1;    // One command = one credit
    g_fManualTime[client]   = GetGameTime();
    g_iCreditTick[client]   = GetGameTickCount();    // Used to determine "the next frame" when ttl=0

    if (g_bDebug)
        LogMessage("[BlockAutoIdle] client=%d received manual go_away_from_keyboard, issued 1 allow credit (%s, tick=%d)",
                   client,
                   (g_fCreditTtl <= 0.0) ? "valid for the next frame only" : "valid until it expires",
                   g_iCreditTick[client]);

    return Plugin_Continue;
}

// ============================================================================
// Diagnostic command
// ============================================================================
public Action Cmd_Probe(int client, int args)
{
    Report("===== sm_block_auto_idle_probe =====");
    Report("version %s   switch enable=%d   credit lifetime=%.1f sec%s   debug=%d",
           PLUGIN_VERSION, g_bEnable, g_fCreditTtl,
           (g_fCreditTtl <= 0.0) ? " (valid only on the frame after the command)" : "", g_bDebug);
    Report("GoAwayFromKeyboard hook = %s", (g_hGoAwayDetour != null) ? "enabled ✅" : "not created ❌");
    Report("global accumulated blocks = %d", g_iBlockCount);

    int found = 0;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || IsFakeClient(i))
            continue;

        found++;
        Report("client=%2d team=%d alive=%d  player blocked=%d  remaining credit=%d  one-shot allow=%s",
               i, GetClientTeam(i), IsPlayerAlive(i), g_iBlocked[i],
               g_iManualCredit[i],
               g_bAllowOnce[i] ? "yes" : "no");
    }
    if (found == 0)
        Report("No real players present, unable to sample.");

    if (client > 0 && IsClientInGame(client))
        TChat(client, "DiagWritten");

    return Plugin_Handled;
}

static void Report(const char[] fmt, any...)
{
    char buf[512];
    VFormat(buf, sizeof(buf), fmt, 2);

    PrintToServer("[BlockAutoIdle] %s", buf);
    LogMessage("%s", buf);
}

void TChat(int client, const char[] phrase)
{
    char buffer[254];
    SetGlobalTransTarget(client);
    Format(buffer, sizeof(buffer), "%t", phrase);
    PrintToChat(client, "%s", buffer);
}
