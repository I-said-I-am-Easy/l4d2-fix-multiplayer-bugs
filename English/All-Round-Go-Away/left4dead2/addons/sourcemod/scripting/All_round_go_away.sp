#pragma semicolon 1
#pragma newdecls required
#pragma tabsize 4

#include <sourcemod>
#include <sdktools>

// ==============================================================================
// Plugin configuration constants
// ==============================================================================
#define GAMEDATA   "All_round_go_away"    // gamedata file name, used for SDKCall signatures
#define MaxPlayers 33                     // Maximum player count (32 players + 1 reserved)

// ==============================================================================
// Plugin info
// ==============================================================================
public Plugin myinfo =
{
    name        = "Survivor Idle Manager",
    author      = "XiaolinRM, modified by Easy",
    description = "Toggle forced and disabled idle via cvars; double-tap right-click while idle to toggle free look",
    version     = "1.0",
    url         = "https://xiaolinRM.com"
};

// ==============================================================================
// Global variables
// ==============================================================================
Handle
    g_hSDK_CTerrorGameRules_GetMissionInfo,    // SDKCall: get the current map mission info
    g_hSDK_KeyValues_GetInt;                   // SDKCall: read an integer value from KeyValues

ConVar g_cGoAway;    // All_round_go_away controls whether forced idle is enabled
ConVar g_cInterval;  // All_round_goafk_interval idle/takeover delay

int    g_iOrignalSet;           // Original survivor set of the current map (2 = L4D1, 1 = L4D2)
int    g_iGoAway;               // Cached value (0 = block only, 1 = full functionality)
float  g_fIntervalTime;         // Delay interval for idle/un-idle in seconds; survivor sets are no longer distinguished

float  g_fOperationTime[MaxPlayers];    // Timestamp when each player may next perform an operation
int    g_iOperationType[MaxPlayers];    // Current operation type per player (0 = none, 1 = idle, 2 = un-idle)

// Free look toggle (formerly the l4d2_observer_mode feature)
int    g_iObserverMode[MaxPlayers];       // Original observer mode of each player before toggling free look
float  g_fDoubleClickTime[MaxPlayers];    // Time each player last pressed spec_prev (used for double-click detection)
ConVar g_cObserverMode;                   // Free look toggle feature switch
int    g_iObserverModeEnabled;            // Cached free look toggle switch

// Disable jointeam 3 in campaign mode
ConVar g_cCoopJoin3Disable;               // All_round_coop_join3_disable
int    g_iCoopJoin3Disable;               // Cached value (0 = no, 1 = yes)

// ==============================================================================
// Plugin start: initialize gamedata, command listeners, and config entries
// ==============================================================================
public void OnPluginStart()
{
    LoadTranslations("All_round_go_away.phrases");

    InitGameData();    // Load gamedata and create the SDKCalls
    // Register a listener for "go_away_from_keyboard" (the idle command)
    AddCommandListener(CommandListener_GoAwayFromKeyboard, "go_away_from_keyboard");
    // Register a listener for "spec_next" (spectate next), used to cancel idling
    AddCommandListener(CommandListener_SpecNext, "spec_next");
    // Register a listener for "jointeam", used to disable jointeam 3 in campaign mode
    AddCommandListener(CommandListener_JoinTeam, "jointeam");
    // Create the CVar for the idle/un-idle delay interval (works with the identity fix plugin to prevent identity errors when players idle too quickly.)
    // ★ Survivor sets ("same set/different set") are no longer distinguished; this single interval is used for all cases.
    g_cInterval = CreateConVar("All_round_goafk_interval", "0.1", "=== Player idle/takeover delay interval (prevents malicious idle/takeover loops; buffered input is supported during the delay) === ", _, true, 0.0);
    g_cInterval.AddChangeHook(OnConVarChanged);
    g_fIntervalTime = g_cInterval.FloatValue;
    g_cGoAway           = CreateConVar("All_round_go_away", "1", "=== Action performed when a player enters go_away_from_keyboard (0: no action (idle disabled) | 1: force idle) === ", _, true, 0.0, true, 1.0);
    g_cGoAway.AddChangeHook(OnConVarChanged);
    g_iGoAway       = g_cGoAway.IntValue;
    // Free look toggle switch (formerly the l4d2_observer_mode feature)
    g_cObserverMode = CreateConVar("All_round_go_away_observer_mode", "1", "=== Whether to allow players to double-click the right mouse button while idle to toggle free look (0: no | 1: yes) === ", _, true, 0.0, true, 1.0);
    g_cObserverMode.AddChangeHook(OnObserverModeChanged);
    g_iObserverModeEnabled = g_cObserverMode.IntValue;
    // Whether to disable jointeam 3 in campaign mode
    g_cCoopJoin3Disable = CreateConVar("All_round_coop_join3_disable", "0", "=== Whether to disable jointeam 3 in campaign mode (0: no | 1: yes) === ", _, true, 0.0, true, 1.0);
    g_cCoopJoin3Disable.AddChangeHook(OnConVarChanged);
    g_iCoopJoin3Disable = g_cCoopJoin3Disable.IntValue;
    // Listen for spec_prev (right mouse button) to toggle free look while idle
    AddCommandListener(CommandListener_SpecPrev, "spec_prev");

    // Automatically generate the cfg in the sourcemod config directory
    AutoExecConfig(true, "All_round_go_away");
}

// ==============================================================================
// Map start: read the survivor set configuration of the current map
// ==============================================================================
public void OnMapStart()
{
    GetSurvivorSetMap();
}

// ==============================================================================
// Client disconnect: clear that player's operation state
// ==============================================================================
public void OnClientDisconnect(int client)
{
    g_fOperationTime[client]   = 0.0;
    g_iOperationType[client]   = 0;
    g_iObserverMode[client]    = 0;
    g_fDoubleClickTime[client] = 0.0;
}

// ==============================================================================
// CVar change callback: update the interval time
// ==============================================================================
public void OnConVarChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
    // Each cvar only updates its own cache; the current convar's FloatValue must not be used as the interval.
    if (convar == g_cInterval)
        g_fIntervalTime = g_cInterval.FloatValue;
    else if (convar == g_cGoAway)
        g_iGoAway = g_cGoAway.IntValue;
    else if (convar == g_cCoopJoin3Disable)
        g_iCoopJoin3Disable = g_cCoopJoin3Disable.IntValue;
}

// Free look switch change callback
public void OnObserverModeChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
    g_iObserverModeEnabled = convar.IntValue;
}

// ==============================================================================
// Executed every frame: handles delayed idle/un-idle operations
// After a player command is intercepted, the plugin automatically re-triggers the command here at the configured interval
// ==============================================================================
public Action OnPlayerRunCmd(int client)
{
    if (IsFakeClient(client)) return Plugin_Continue;
    if (!g_iOperationType[client] || !g_fOperationTime[client]) return Plugin_Continue;

    switch (g_iOperationType[client])
    {
        case 1:
        {
            // If forced idle is disabled, cancel the pending idle operation
            if (g_iGoAway == 0)
                g_iOperationType[client] = 0;
            else if (GetClientTeam(client) != 2 || !IsPlayerAlive(client))
                g_iOperationType[client] = 0;
            else if (g_fOperationTime[client] <= GetGameTime())
                FakeClientCommand(client, "go_away_from_keyboard");
        }
        case 2:
        {
            if (GetClientTeam(client) != 1 || !iGetBotOfIdlePlayer(client))
                g_iOperationType[client] = 0;
            else if (g_fOperationTime[client] <= GetGameTime())
                FakeClientCommand(client, "spec_next");
        }
    }
    return Plugin_Continue;
}

// ==============================================================================
// Cutscene state detection
// ------------------------------------------------------------------------------
// The check matches l4d_cutscene_nodamage.sp: during a cutscene the player's m_hViewEntity points at
// a camera entity of the point_viewcontrol family, so "real client + survivor team + m_hViewEntity is
// a valid non-player entity" is enough to determine that the player is in a cutscene.
// The class name is looked up on the fly instead of maintaining a camera table: the check only runs when the player presses the idle key, so the cost is negligible.
// ==============================================================================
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

// Whether the player is currently in a cutscene
bool IsClientInCutscene(int client)
{
    if (!client || client > MaxClients)
        return false;
    if (!IsClientInGame(client) || IsFakeClient(client))
        return false;
    if (GetClientTeam(client) != 2)
        return false;

    return IsCutsceneCamera(GetEntPropEnt(client, Prop_Send, "m_hViewEntity"));
}

// ==============================================================================
// Command listener: idle command (go_away_from_keyboard)
// Intercept the idle command entered by players and set the delay time according to the survivor set
// ==============================================================================
public Action CommandListener_GoAwayFromKeyboard(int client, const char[] cmd, int arg)
{
    if (!client || !IsClientInGame(client) || IsFakeClient(client)) return Plugin_Continue;
    if (GetClientTeam(client) != 2 || !IsPlayerAlive(client)) return Plugin_Continue;

    // [No idling during cutscenes] During a cutscene the player's view is taken over by a camera and cannot be controlled,
    //   so idling at this point would make the player miss the entire cutscene (on many fun maps the long cutscene is the main content).
    //   Plugin_Stop blocks the command completely: it neither idles nor starts the delay logic below,
    //   and the player can simply press again after the cutscene ends to idle normally.
    //   Note that this is placed first: it also covers the "block only" branch such as g_iGoAway == 0 for the same reason.
    if (IsClientInCutscene(client))
        return Plugin_Stop;

    // [Added] When the value is 0: only block the original command, with no acceleration, no delay, and no memory modification
    if (g_iGoAway == 0)
        return Plugin_Stop;

    float time = GetGameTime();
    if (g_fOperationTime[client] && g_fOperationTime[client] > time)
    {
        g_iOperationType[client] = 1;
        return Plugin_Stop;
    }
    float addTime            = g_fIntervalTime;
    g_fOperationTime[client] = addTime ? (time + addTime) : 0.0;
    g_iOperationType[client] = 0;
    GoAFKTimer(client, 0.0);
    return Plugin_Continue;
}

// ==============================================================================
// Command listener: spectate next (spec_next)
// Intercept the switch command entered by spectators, used to control the delay time for cancelling idle
// ==============================================================================
public Action CommandListener_JoinTeam(int client, const char[] command, int argc)
{
    if (!g_iCoopJoin3Disable)
        return Plugin_Continue;

    if (client <= 0 || !IsClientInGame(client) || IsFakeClient(client))
        return Plugin_Continue;

    if (!IsCampaignMode())
        return Plugin_Continue;

    if (argc < 1)
        return Plugin_Continue;

    char arg[8];
    GetCmdArg(1, arg, sizeof(arg));
    if (!StrEqual(arg, "3"))
        return Plugin_Continue;

    PrintTranslatedHint(client, "Join3Disabled");
    return Plugin_Stop;
}

bool IsCampaignMode()
{
    ConVar hGameMode = FindConVar("mp_gamemode");
    if (hGameMode == null)
        return false;

    char gameMode[32];
    hGameMode.GetString(gameMode, sizeof(gameMode));
    return StrEqual(gameMode, "coop", false) || StrEqual(gameMode, "realism", false);
}

public Action CommandListener_SpecNext(int client, const char[] cmd, int arg)
{
    // Safety check
    if (!client || !IsClientInGame(client) || IsFakeClient(client)) return Plugin_Continue;
    // Must be a spectator
    if (GetClientTeam(client) != 1) return Plugin_Continue;
    // Must currently be idling a survivor bot
    int bot = iGetBotOfIdlePlayer(client);
    if (bot == 0) return Plugin_Continue;

    float time = GetGameTime();

    // [Cooldown check] If the player has a pending operation timer, block the command and mark it as pending execution
    if (g_fOperationTime[client] && g_fOperationTime[client] > time)
    {
        g_iOperationType[client] = 2;    // Mark: waiting to cancel idle
        return Plugin_Stop;              // Block immediate execution of the original command
    }

    // Use the same delay interval for everything (survivor sets are no longer distinguished)
    float addTime            = g_fIntervalTime;
    g_fOperationTime[client] = addTime ? (time + addTime) : 0.0;
    g_iOperationType[client] = 0;

    return Plugin_Continue;
}

// ==============================================================================
// Command listener: spectate previous (spec_prev / right mouse button)
// While idle, quickly double-click the right mouse button to toggle free look, and click once more to restore the original view
// ==============================================================================
public Action CommandListener_SpecPrev(int client, const char[] command, int argc)
{
    // Feature switch check
    if (g_iObserverModeEnabled == 0)
        return Plugin_Continue;
    // Safety check: must be a spectator who is currently idling
    if (client <= 0 || !IsClientInGame(client) || GetClientTeam(client) != 1 || !iGetBotOfIdlePlayer(client))
        return Plugin_Continue;

    float fTime = GetEngineTime();
    // Double-click detection: less than 0.3 seconds between the two key presses
    if (fTime - g_fDoubleClickTime[client] < 0.3)
    {
        if (!IsObserverMode(client, 6))
        {
            // Save the current observer mode and switch to free look (mode 6)
            g_iObserverMode[client] = GetEntProp(client, Prop_Send, "m_iObserverMode");
            PrintTranslatedCenter(client, "FreeLook");
            SetEntProp(client, Prop_Send, "m_iObserverMode", 6);
        }
        else
        {
            // Restore the previous observer mode from free look
            switch (g_iObserverMode[client])
            {
                case 4:
                {
                    PrintTranslatedCenter(client, "FirstPerson");
                    SetEntProp(client, Prop_Send, "m_iObserverMode", g_iObserverMode[client]);
                }
                case 5:
                {
                    PrintTranslatedCenter(client, "ThirdPerson");
                    SetEntProp(client, Prop_Send, "m_iObserverMode", g_iObserverMode[client]);
                }
                default:
                {
                    PrintTranslatedCenter(client, "ThirdPerson");
                    SetEntProp(client, Prop_Send, "m_iObserverMode", 5);
                }
            }
        }
        g_fDoubleClickTime[client] = fTime;
        // Block the spec_prev command to prevent the game from resetting m_iObserverMode when switching spectate targets
        return Plugin_Stop;
    }
    g_fDoubleClickTime[client] = fTime;
    return Plugin_Continue;
}

// Helper function: check whether the player is currently in the specified observer mode
bool IsObserverMode(int client, int iObserver)
{
    return GetEntProp(client, Prop_Send, "m_iObserverMode") == iObserver;
}

// ==============================================================================
// Core feature: forcibly modify CTerrorPlayer's GoAFK timer
// Modify the delay countdown directly through a memory offset so the idle animation completes instantly
// ==============================================================================
static void GoAFKTimer(int client, float flDuration)
{
    // The m_lookatPlayer offset minus 12 is m_GoAFKTimer (derived through reverse engineering)
    static int m_GoAFKTimer = -1;
    if (m_GoAFKTimer == -1)
        m_GoAFKTimer = FindSendPropInfo("CTerrorPlayer", "m_lookatPlayer") - 12;

    // Set the timer duration
    SetEntDataFloat(client, m_GoAFKTimer + 4, flDuration);
    // Set the timer expiry timestamp (current time + duration)
    SetEntDataFloat(client, m_GoAFKTimer + 8, GetGameTime() + flDuration);

    // When the free look feature is enabled, show the player the controls after entering idle
    if (g_iObserverModeEnabled == 1)
        CreateTimer(0.3, Timer_ShowObserverHint, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
}

// Post-idle hint: after a delay, check whether the player has entered idle and show a center white-text hint if so
public Action Timer_ShowObserverHint(Handle timer, int userid)
{
    int client = GetClientOfUserId(userid);
    if (client == 0 || !IsClientInGame(client))
        return Plugin_Stop;
    // Must be a spectator who is currently idling a survivor Bot
    if (GetClientTeam(client) != 1 || !iGetBotOfIdlePlayer(client))
        return Plugin_Stop;

    PrintTranslatedHint(client, "HintFreeLook");
    return Plugin_Stop;
}

// ==============================================================================
// Helper function: get the survivor Bot controlled by the specified idle player
// ==============================================================================
int iGetBotOfIdlePlayer(int client)
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && IsFakeClient(i) && GetClientTeam(i) == 2 && IsClientIdle(i) == client)
            return i;
    }
    return 0;
}

// ==============================================================================
// Helper function: get the idle player of the specified Bot
// ==============================================================================
int IsClientIdle(int client)
{
    if (!HasEntProp(client, Prop_Send, "m_humanSpectatorUserID"))
        return 0;

    return GetClientOfUserId(GetEntProp(client, Prop_Send, "m_humanSpectatorUserID"));
}


// ==============================================================================
// Helper function: read the default survivor set from the map mission info
// Return value: 2 = L4D1 survivor set, 1 = L4D2 survivor set
// ==============================================================================
int GetSurvivorSetMap()
{
    // Get the mission info KeyValues of the current map through SDKCall
    Address pMissionInfo = SDKCall(g_hSDK_CTerrorGameRules_GetMissionInfo);
    // Read the "survivor_set" key value from the mission info; the default value is 2
    g_iOrignalSet        = pMissionInfo ? SDKCall(g_hSDK_KeyValues_GetInt, pMissionInfo, "survivor_set", 2) : 0;
    return g_iOrignalSet;
}

// ==============================================================================
// Initialize gamedata: create SDKCalls to obtain map info and KeyValues data
// ==============================================================================
void InitGameData()
{
    char buffer[PLATFORM_MAX_PATH];
    BuildPath(Path_SM, buffer, sizeof buffer, "gamedata/%s.txt", GAMEDATA);
    if (!FileExists(buffer))
        SetFailState("\n==========\nMissing required file: \"%s\".\n==========", buffer);

    GameData hGameData = new GameData(GAMEDATA);
    if (!hGameData)
        SetFailState("Failed to load \"%s.txt\" gamedata.", GAMEDATA);

    // SDKCall: CTerrorGameRules::GetMissionInfo() -- get the mission info pointer of the current map
    StartPrepSDKCall(SDKCall_Static);
    if (!PrepSDKCall_SetFromConf(hGameData, SDKConf_Signature, "CTerrorGameRules::GetMissionInfo"))
        SetFailState("Failed to find signature: \"CTerrorGameRules::GetMissionInfo\"");
    PrepSDKCall_SetReturnInfo(SDKType_PlainOldData, SDKPass_Plain);
    if (!(g_hSDK_CTerrorGameRules_GetMissionInfo = EndPrepSDKCall()))
        SetFailState("Failed to create SDKCall: \"CTerrorGameRules::GetMissionInfo\"");

    // SDKCall: KeyValues::GetInt() -- read an integer from a KeyValues object
    StartPrepSDKCall(SDKCall_Raw);
    if (!PrepSDKCall_SetFromConf(hGameData, SDKConf_Signature, "KeyValues::GetInt"))
        SetFailState("Failed to find signature: \"KeyValues::GetInt\"");
    PrepSDKCall_AddParameter(SDKType_String, SDKPass_Pointer);        // Key name
    PrepSDKCall_AddParameter(SDKType_PlainOldData, SDKPass_Plain);    // Default value
    PrepSDKCall_SetReturnInfo(SDKType_PlainOldData, SDKPass_Plain);
    g_hSDK_KeyValues_GetInt = EndPrepSDKCall();
    if (!(g_hSDK_KeyValues_GetInt = EndPrepSDKCall()))
        SetFailState("Failed to create SDKCall: \"KeyValues::GetInt\"");

    delete hGameData;
}

/**
 * Print center-screen text in the player's language.
 */
void PrintTranslatedCenter(int client, const char[] phrase)
{
    char buffer[254];
    SetGlobalTransTarget(client);
    Format(buffer, sizeof(buffer), "%t", phrase);
    PrintCenterText(client, "%s", buffer);
}

/**
 * Print black-background hint text in the player's language.
 */
void PrintTranslatedHint(int client, const char[] phrase)
{
    char buffer[254];
    SetGlobalTransTarget(client);
    Format(buffer, sizeof(buffer), "%t", phrase);
    PrintHintText(client, "%s", buffer);
}
