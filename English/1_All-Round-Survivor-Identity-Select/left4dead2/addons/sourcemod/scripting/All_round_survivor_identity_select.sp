// ====================================================================================================
// Plugin name: All_round_survivor_identity_select (Survivor Identity Select)
// Plugin version: 1.0.0
// Note: follow the original plugin author's license when using or redistributing this plugin.
// Function module overview:
//   1. Character pool expansion — depends on l4d2_survivor_set_manager (the engine index pool is managed centrally by that plugin)
//   2. sm_csm character selection — players choose the survivor character to play via a menu (sm_setleast has been split off into l4d2_survivor_identity_setleast)
//   3. Duplicate character swap — when an already occupied character is selected, swap directly with the Bot or send a swap request to the player
//   (The defibrillator fix, transition Bot early recovery, and wipe-restart equipment takeover have been split into standalone plugins)
//
// Extracted from: l4d2_character_manager (character pool expansion), survivor_chat_select (8-character coexistence)
// Recommended companion: l4d_survivor_identity_fix
// ====================================================================================================
#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <colors>
#include <adminmenu>
#include <dhooks>
#include <left4dhooks>
#include <sdktools>
#include <l4d2_survivor_set>

// ====================================================================================================
// Module table of contents
// ====================================================================================================
// I. Basic plugin info and global variables (macros, ConVars, global state, swap system variables)
// II. Standard callbacks (OnPluginStart/End, AskPluginLoad2, Gamedata initialization)
// III. CVar change callbacks and caching (OnPluginEnableChanged, CvarChanged, GetCvars)
// IV. Admin menu (OnAdminMenuReady, ItemHandler, ShowMenuAdmin)
// V. Player character selection command and menu (cmdCsm, Csm_MenuHandler, cmdCsc, GetModelIndex)
// VI. Character grouping and conflict detection (GetCharacterGroup, IsGroupOccupied, GetGroupConflictMessage)
// VII. Character selection permission check (CanUse — combined judgment of admin/team/state/duplicate/cross-generation/cross-group)
// VIII. Character setting and state helpers (SetCharacter, IsGettingUp, IsPinned, IsClientInSafeArea)
// IX. Map and config callbacks (OnMapStart, OnConfigsExecuted, GetSurvivorSetMap, umSayText2)
// X. Event callbacks (Event_RoundStart, Event_PlayerTeam, Event_PlayerDeath, Event_PlayerLeftStartArea)
// XI. Character swap system (StartSwapFlow, Swap_FindOccupant, Swap_GetEffectiveClient, Swap_Perform,
//     Swap_ShowBotConfirmMenu, Swap_ShowPlayerRequestMenu, Swap_ShowTargetResponseMenu,
//     Swap_BotConfirmHandler, Swap_PlayerRequestHandler, Swap_TargetResponseHandler,
//     Timer_SwapTimeout, Swap_CancelIfTargetLeft, Swap_IsInCooldown, Swap_SetCooldown)
// XII. (Split out) Defibrillator fix → l4d2_defibrillator_fix
// XIII. (Split out) Transition Bot early recovery → l4d2_transition_wrest_fix
//       (Split out) Wipe-restart equipment takeover → l4d2_restart_equipment_manager
// ====================================================================================================

// ====================================================================================================
// Basic plugin info
// ====================================================================================================
#define PLUGIN_NAME        "All_round_survivor_identity_select"
#define PLUGIN_AUTHOR      "DeatChaos25, Mi123456 & Merudo, Lux, SilverShot, $atanic $pirit, Easy | DeepSeek"
#define PLUGIN_DESCRIPTION "Survivor Identity Select"
#define PLUGIN_VERSION     "1.0.0"
#define PLUGIN_URL         "https://forums.alliedmods.net/showthread.php?p=2399163#post2399163"
#define GAMEDATA_IDENTITY  "All_round_survivor_identity_select"
#define DEBUG              0

// ====================================================================================================
// Global handles - Survivor Chat Select module
// ====================================================================================================
Handle        g_hSDK_CTerrorGameRules_GetMissionInfo;    // Get current mission info
Handle        g_hSDK_KeyValues_GetInt;                   // Read an integer value from KeyValues

StringMap     g_smSurModels;    // Mapping table of survivor model paths to indices
TopMenu       g_TopMenu;        // Admin top menu handle

// ====================================================================================================
// ConVar variables
// ====================================================================================================
ConVar        g_cAdminFlags;           // Admin flags allowed to use the csm command
ConVar        g_cPrecacheAllSur;       // Precache all survivor models (references the original CVar)
ConVar        g_cIdentityRepeat;       // Whether duplicate character selection is forbidden
ConVar        g_cBlockCrossGen;        // Whether switching to cross-generation characters is forbidden (1 = L4D1 maps forbid L4D2 characters, L4D2 maps forbid L4D1 characters; 0 = off)
ConVar        g_cPluginEnable;         // sm_csm player character selection toggle
ConVar        g_cSafeAreaOnly;         // Whether csm is restricted to safe areas only
ConVar        g_cDebugLog;             // Debug log toggle
StringMap     g_smSwapCooldown;    // Swap request cooldown table: key="requesterUserId:targetUserId", value=expiry timestamp

// ====================================================================================================
// Global integer variables
// ====================================================================================================
int           g_iCanUseState;                // Permission check return state (0 = usable, 1 = temporarily unusable, 2 = completely unusable, 3 = character directly duplicated - go through swap flow)
int           g_iSwapRequesterUserId;        // UserID of the initiator of the current pending swap request
int           g_iSwapTargetUserId;           // UserID of the target of the current pending swap request
int           g_iSwapMenuTargetUserId;       // UserID associated with the current swap confirmation menu (Bot or player)
bool          g_bInSwap[MAXPLAYERS + 1];     // Marks whether a player is currently in a swap transaction (requesting or being requested)
Handle        g_hSwapTimeoutTimer = null;    // 15-second swap request timeout timer
int           g_iAdminFlags;                 // Parsed admin flags
int           g_iOrignalSet;                 // Original survivor_set value of the current map (1 = L4D1, 2 = L4D2)

// ====================================================================================================
// Global boolean variables
// ====================================================================================================
bool          g_bBlockUserMsg;             // Whether to intercept user rename messages
bool          g_bIdentityRepeat;           // Flag: whether duplicate characters are forbidden

// ====================================================================================================
// Survivor name and model path arrays
// ====================================================================================================
static const char  g_sSurNames[][] = {
    "Nick",
    "Rochelle",
    "Coach",
    "Ellis",
    "Bill",
    "Zoey",
    "Francis",
    "Louis",
};

static const char g_sSurModels[][] = {
    "models/survivors/survivor_gambler.mdl",
    "models/survivors/survivor_producer.mdl",
    "models/survivors/survivor_coach.mdl",
    "models/survivors/survivor_mechanic.mdl",
    "models/survivors/survivor_namvet.mdl",
    "models/survivors/survivor_teenangst.mdl",
    "models/survivors/survivor_biker.mdl",
    "models/survivors/survivor_manager.mdl"
};

// ====================================================================================================
// Plugin info structure
// ====================================================================================================
public Plugin myinfo =
{
    name        = PLUGIN_NAME,
    author      = PLUGIN_AUTHOR,
    description = PLUGIN_DESCRIPTION,
    version     = PLUGIN_VERSION,
    url         = PLUGIN_URL
};

// ====================================================================================================
// Pre-load check
// Only the Left 4 Dead 2 engine is supported
// ====================================================================================================
public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int err_max)
{
    if (GetEngineVersion() != Engine_Left4Dead2)
    {
        strcopy(error, err_max, "Plugin only supports Left 4 Dead 2");
        return APLRes_SilentFailure;
    }
    return APLRes_Success;
}

// ====================================================================================================
// Plugin startup initialization
// ====================================================================================================
public void OnPluginStart()
{
    LoadTranslations("All_round_survivor_identity_select.phrases");

    // Initialize the GameData and SDKCalls required by Survivor Chat Select
    InitGameDataSCS();
    g_smSurModels    = new StringMap();
    g_smSwapCooldown = new StringMap();
    HookUserMessage(GetUserMessageId("SayText2"), umSayText2, true);

    // Register player chat commands and admin commands
    RegConsoleCmd("sm_csm", cmdCsm, "Change the survivor character you are playing");

    // Create the custom ConVars of this plugin
    g_cPluginEnable      = CreateConVar("All_round_survivor_identity_select_enable", "1", " === Allow players to use sm_csm to select their own character? (0: forbid player self-selection | 1: allow player self-selection) === ", FCVAR_NOTIFY, true, 0.0, true, 1.0);
    g_cSafeAreaOnly      = CreateConVar("All_round_csm_safearea_only", "1", " === Restrict players to changing characters with csm only inside safe areas? (0: usable across the whole map | 1: safe area only) === ", FCVAR_NOTIFY, true, 0.0, true, 1.0);
    g_cIdentityRepeat    = CreateConVar("All_round_identity_repeat", "1", "=== Forbid survivors from choosing duplicate characters? (0: allow duplicate characters | 1: forbid duplicate characters) === ", FCVAR_NOTIFY, true, 0.0, true, 1.0);
    g_cBlockCrossGen     = CreateConVar("All_round_block_cross_generation", "1", "=== Forbid switching to cross-generation characters? (0: disable this restriction | 1: L4D1 maps forbid switching to L4D2 characters, L4D2 maps forbid switching to L4D1 characters) === ", FCVAR_NOTIFY, true, 0.0, true, 1.0);
    g_cAdminFlags        = CreateConVar("All_round_csm_admin_flags", "", "=== Admin flags allowed to use the csm command ((see admin_levels.cfg), leave empty: everyone allowed, z: only root can use it) === ", FCVAR_NOTIFY);
    g_cPrecacheAllSur    = FindConVar("precache_all_survivors");
    g_cDebugLog          = CreateConVar("All_round_survivor_identity_debug", "0", "=== Whether to output the debug log of this plugin (0: no | 1: yes) === ", FCVAR_NOTIFY, true, 0.0, true, 1.0);

    // ★ Handling of jointeam 3 has been removed entirely.
    //   The previous approach was to "intercept and block" the native game handling, then manually speed up the stagger animation --
    //   That was only to work around the problem that "native jointeam3 changes the character identity".
    //   Now identity changes are handled by l4d2_survivor_identity_manager during spawn,
    //   so this command is no longer intercepted and is handed back to native game handling.

    // Add change hooks for each CVar
    g_cPluginEnable.AddChangeHook(OnPluginEnableChanged);
    g_cSafeAreaOnly.AddChangeHook(CvarChanged);
    g_cIdentityRepeat.AddChangeHook(CvarChanged);
    g_cBlockCrossGen.AddChangeHook(CvarChanged);
    g_cAdminFlags.AddChangeHook(CvarChanged);
    g_cDebugLog.AddChangeHook(CvarChanged);

    //Plugin auto-generates cfg
    AutoExecConfig(true, "All_round_survivor_identity_select");

    // Initialize the admin menu
    TopMenu topmenu;
    if (LibraryExists("adminmenu") && ((topmenu = GetAdminTopMenu())))
        OnAdminMenuReady(topmenu);

    // Build the mapping table from model paths to indices
    for (int i; i < sizeof g_sSurModels; i++)
        g_smSurModels.SetValue(g_sSurModels[i], i);

    // ★ Event hooks are always enabled
    Toggle(true);

    // ★ Initialize cached values.
    //   Previously GetCvars() was called only in cvar change callbacks -- if no cvar was changed after the plugin loaded,
    //   all g_b* caches kept their default false, so logic depending on them (e.g. wipe-restart equipment restore) silently failed.
    GetCvars();
}

// ====================================================================================================
// Plugin unload cleanup
// ====================================================================================================
public void OnPluginEnd()
{
    // Disable Survivor Chat Select event hooks and Detours
    Toggle(false);

    // Clean up the swap request cooldown table
    delete g_smSwapCooldown;
}

public void OnAdminMenuReady(Handle topmenu)
{
    TopMenu tmenu = TopMenu.FromHandle(topmenu);
    if (tmenu == g_TopMenu)
        return;

    g_TopMenu              = tmenu;
    TopMenuObject category = g_TopMenu.FindCategory(ADMINMENU_PLAYERCOMMANDS);
    if (category != INVALID_TOPMENUOBJECT)
        g_TopMenu.AddItem("sm_csc", ItemHandler, category, "sm_csc", ADMFLAG_ROOT);
}

void ItemHandler(TopMenu topmenu, TopMenuAction action, TopMenuObject object_id, int param, char[] buffer, int maxlength)
{
    switch (action)
    {
        case TopMenuAction_DisplayOption:
        {
            SetGlobalTransTarget(param);
            Format(buffer, maxlength, "%t", "AdminMenuChangeModel");
        }
        case TopMenuAction_SelectOption:
            cmdCsc(param, 0);
    }
}

// ====================================================================================================
// Admin menu: select a target player
// ====================================================================================================
Action cmdCsc(int client, int args)
{
    if (args) {}    // Explicitly used to silence the warning

    if (!client || !IsClientInGame(client))
        return Plugin_Handled;

    char info[32];
    char disp[MAX_NAME_LENGTH];
    Menu menu = new Menu(Csc_MenuHandler);
    TMenuTitle(menu, client, "SelectTarget");

    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || GetClientTeam(i) != 2)
            continue;

        FormatEx(info, sizeof info, "%d", GetClientUserId(i));
        FormatEx(disp, sizeof disp, "%s - %s", GetModelName(i), GetTrueName(i));
        menu.AddItem(info, disp);
    }

    menu.ExitBackButton = true;
    menu.Display(client, MENU_TIME_FOREVER);
    return Plugin_Handled;
}

// ====================================================================================================
// Get the real display name of a player (including the idle status marker)
// ====================================================================================================
char[] GetTrueName(int client)
{
    char sName[32];
    int  Bot = IsClientIdle(client);

    if (Bot != 0)
        FormatEx(sName, sizeof(sName), "Idle: %N", Bot);
    else
        GetClientName(client, sName, sizeof(sName));

    return sName;
}

// ====================================================================================================
// Get the character name corresponding to the current model of a player
// ====================================================================================================
char[] GetModelName(int client)
{
    int  idx = GetModelIndex(client);
    char model[31];
    strcopy(model, sizeof model, idx == -1 ? "Unknown" : g_sSurNames[idx]);
    return model;
}

// ====================================================================================================
// Quickly determine the character index from the model path
// Match by the character feature at position 29 of the model path
// ====================================================================================================
int GetModelIndex(int client)
{
    int  idx = -1;
    char model[31];
    GetClientModel(client, model, sizeof model);
    switch (model[29])
    {
        case 'b': idx = 0;    // gambler -> Nick
        case 'd': idx = 1;    // producer -> Rochelle
        case 'c': idx = 2;    // coach -> Coach
        case 'h': idx = 3;    // mechanic -> Ellis
        case 'v': idx = 4;    // namvet -> Bill
        case 'n': idx = 5;    // teenangst -> Zoey
        case 'e': idx = 6;    // biker -> Francis
        case 'a': idx = 7;    // manager -> Louis
    }
    return idx;
}

// ====================================================================================================
// Admin menu: callback after target player selection
// ====================================================================================================
int Csc_MenuHandler(Menu menu, MenuAction action, int client, int param2)
{
    switch (action)
    {
        case MenuAction_Select:
        {
            char item[32];
            menu.GetItem(param2, item, sizeof item);
            ShowMenuAdmin(client, item);
        }
        case MenuAction_Cancel:
        {
            if (param2 == MenuCancel_ExitBack && g_TopMenu != null)
                g_TopMenu.Display(client, TopMenuPosition_LastCategory);
        }
        case MenuAction_End:
            delete menu;
    }
    return 0;
}

// ====================================================================================================
// Admin menu: character selection screen
// ====================================================================================================
void ShowMenuAdmin(int client, char[] item)
{
    Menu menu = new Menu(ShowMenuAdmin_MenuHandler);
    TMenuTitle(menu, client, "Character");
    menu.AddItem(item, "Nick");
    menu.AddItem(item, "Rochelle");
    menu.AddItem(item, "Coach");
    menu.AddItem(item, "Ellis");
    menu.AddItem(item, "Bill");
    menu.AddItem(item, "Zoey");
    menu.AddItem(item, "Francis");
    menu.AddItem(item, "Louis");
    menu.ExitBackButton = true;
    menu.Display(client, MENU_TIME_FOREVER);
}

// ====================================================================================================
// Admin menu: handling after character selection
// ====================================================================================================
int ShowMenuAdmin_MenuHandler(Menu menu, MenuAction action, int client, int param2)
{
    switch (action)
    {
        case MenuAction_Select:
        {
            if (param2 >= 0 && param2 <= 7)
            {
                char item[32];
                menu.GetItem(param2, item, sizeof item);
                int target = GetClientOfUserId(StringToInt(item));

                // ★ The target may have already left the server (GetClientOfUserId returns 0)
                //   or is not in the survivor camp -- skip directly to avoid passing an invalid index further down
                if (target <= 0 || target > MaxClients || !IsClientInGame(target))
                {
                    TChat(client, "PrefixHint", "TargetGoneAdmin");
                    return 0;
                }

                // ★ The criteria are consistent with the rest of this plugin:
                //   "Still in the survivor camp" = survivor team, or spectating while still attached to a survivor Bot.
                //   Spectators with no attached Bot (= already left the survivor camp) and infected are not allowed to be modified.
                int  targetTeam     = GetClientTeam(target);
                bool inSurvivorCamp = (targetTeam == 2 || iGetBotOfIdlePlayer(target) != 0);

                if (!inSurvivorCamp)
                {
                    if (targetTeam == 3)
                        TChat(client, "PrefixHint", "TargetLeftTeamInfected");
                    else
                        TChat(client, "PrefixHint", "TargetLeftTeamSpectator");
                    return 0;
                }

                // ★ Admin operations are unrestricted: skip team/alive/safe-area and other validations
                SetCharacter(client, target, true, true, param2, param2, true);

                // If duplicates are forbidden, broadcast an admin force-change warning
                if (g_bIdentityRepeat && target > 0 && IsClientInGame(target))
                {
                    char sAdminName[MAX_NAME_LENGTH];
                    char sTargetName[MAX_NAME_LENGTH];
                    GetClientName(client, sAdminName, sizeof(sAdminName));
                    GetClientName(target, sTargetName, sizeof(sTargetName));

                    TChatAllSS("PrefixWarning", "AdminChanged", sAdminName, sTargetName);
                }
            }
        }
        case MenuAction_End:
            delete menu;
    }
    return 0;
}

// ====================================================================================================
// sm_csm character selection toggle change callback
// Only controls whether players can use sm_csm to select a character; other features are unaffected
// ====================================================================================================
void OnPluginEnableChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
    GetCvars();    // When transition_restore_fix_enabled=2, update the transition fix toggle in sync
    if (g_cPluginEnable.BoolValue)
        if (g_cDebugLog.BoolValue) PrintToServer("[SurvivorIdentity] Player character self-selection (sm_csm) is enabled.");
    else
        if (g_cDebugLog.BoolValue) PrintToServer("[SurvivorIdentity] Player character self-selection (sm_csm) is disabled; other features run normally.");

}

// ====================================================================================================
// Player command: sm_csm opens the character selection menu
// ====================================================================================================
Action cmdCsm(int client, int args)
{
    if (!g_cPluginEnable.BoolValue)
    {
        if (client > 0 && IsClientInGame(client))
            TChat(client, "PrefixHint", "SelfSelectOff");
        return Plugin_Handled;
    }

    if (!client || !IsClientInGame(client))
        return Plugin_Handled;

    if (!CanUse(client))
        return Plugin_Handled;

    Menu menu = new Menu(Csm_MenuHandler);
    TMenuTitle(menu, client, "SelectCharacter");
    menu.AddItem("0", "Nick");
    menu.AddItem("1", "Rochelle");
    menu.AddItem("2", "Coach");
    menu.AddItem("3", "Ellis");
    menu.AddItem("4", "Bill");
    menu.AddItem("5", "Zoey");
    menu.AddItem("6", "Francis");
    menu.AddItem("7", "Louis");
    menu.ExitBackButton = true;
    menu.Display(client, MENU_TIME_FOREVER);
    return Plugin_Handled;
}

// ====================================================================================================
// Player menu selection callback
// ====================================================================================================
int Csm_MenuHandler(Menu menu, MenuAction action, int client, int param2)
{
    switch (action)
    {
        case MenuAction_Select:
        {
            // Safe area restriction: when safe-area-only is enabled, changing character is forbidden after leaving the safe area
            if (g_cSafeAreaOnly.BoolValue && !IsClientInSafeArea(client))
            {
                TChat(client, "PrefixHint", "SafeZoneLock");
                return 0;
            }

            if (param2 >= 0 && param2 <= 7)
                if (CanUse(client, _, param2))
                    SetCharacter(client, client, false, false, param2, param2);
                else if (g_iCanUseState == 1)
                    cmdCsm(client, 0);
                else if (g_iCanUseState == 3)
                    StartSwapFlow(client, param2);
        }
        case MenuAction_End:
            delete menu;
    }
    return 0;
}

// ====================================================================================================
// Character group detection (for the L4D1 map cross-group switching restriction)
// In L4D1 maps, L4D2 survivors and L4D1 survivors share the same group index:
//   Group A: Nick(0) / Bill(4)
//   Group B: Rochelle(1) / Zoey(5)
//   Group C: Coach(2) / Louis(7)
//   Group D: Ellis(3) / Francis(6)
// ====================================================================================================

/**
 * Get the group number the character belongs to
 */
int GetCharacterGroup(int index)
{
    switch (index)
    {
        case 0, 4: return 0;
        case 1, 5: return 1;
        case 2, 7: return 2;
        case 3, 6: return 3;
    }
    return -1;
}

/**
 * Check whether the target group is already occupied (occupied if any character in the group is being played)
 */
bool IsGroupOccupied(int group, int excludeClient)
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (i == excludeClient || !IsClientInGame(i)) continue;
        if (GetClientTeam(i) != 2) continue;
        int idx = GetModelIndex(i);
        if (idx == -1) continue;
        if (GetCharacterGroup(idx) == group)
            return true;
    }
    return false;
}

/**
 * Get the hint message for a cross-group switching conflict
 */
void SendGroupConflictMessage(int client, int index)
{
    switch (index)
    {
        case 0, 4: TChatSS(client, "PrefixHint", "GroupConflict", "Nick", "Bill");
        case 1, 5: TChatSS(client, "PrefixHint", "GroupConflict", "Rochelle", "Zoey");
        case 2, 7: TChatSS(client, "PrefixHint", "GroupConflict", "Coach", "Louis");
        case 3, 6: TChatSS(client, "PrefixHint", "GroupConflict", "Ellis", "Francis");
        default:  TChat(client, "PrefixHint", "GroupConflictGeneric");
    }
}

// ====================================================================================================
// Permission and state checks
// Determines whether the player is allowed to use the character switching feature
// ====================================================================================================
bool CanUse(int client, bool checkAdmin = true, int index = -1)
{
    // Admin permission check
    if (checkAdmin && !CheckCommandAccess(client, "", g_iAdminFlags))
    {
        TChat(client, "PrefixHint", "AdminOnlyMenu");
        g_iCanUseState = 2;
        return false;
    }

    // Spectator check (not idle)
    if (GetClientTeam(client) == 1 && iGetBotOfIdlePlayer(client) == 0)
    {
        TChat(client, "PrefixHint", "SpectatorNoCommand");
        g_iCanUseState = 2;
        return false;
    }

    // State checks by team
    switch (GetClientTeam(client))
    {
        case 1:    //  spectator / idle
        {
            int iBot = iGetBotOfIdlePlayer(client);
            if (iBot != 0)
            {
                if (!IsPlayerAlive(iBot))
                {
                    TChat(client, "PrefixHint", "DeadNoCommand");
                    g_iCanUseState = 2;
                    return false;
                }
                if (L4D_IsPlayerStaggering(iBot))
                {
                    TChat(client, "PrefixHint", "StunnedNoCommand");
                    g_iCanUseState = 1;
                    return false;
                }
                if (IsGettingUp(iBot))
                {
                    TChat(client, "PrefixHint", "GettingUpNoCommand");
                    g_iCanUseState = 1;
                    return false;
                }
                if (IsPinned(iBot))
                {
                    TChat(client, "PrefixHint", "PinnedNoCommand");
                    g_iCanUseState = 1;
                    return false;
                }
            }
        }
        case 2:    // Survivor
        {
            if (!IsPlayerAlive(client))
            {
                TChat(client, "PrefixHint", "DeadNoCommand");
                g_iCanUseState = 2;
                return false;
            }
            if (L4D_IsPlayerStaggering(client))
            {
                TChat(client, "PrefixHint", "StunnedNoCommand");
                g_iCanUseState = 1;
                return false;
            }
            if (IsGettingUp(client))
            {
                TChat(client, "PrefixHint", "GettingUpNoCommand");
                g_iCanUseState = 1;
                return false;
            }
            if (IsPinned(client))
            {
                TChat(client, "PrefixHint", "PinnedNoCommand");
                g_iCanUseState = 1;
                return false;
            }
        }
        case 3:    // Infected
        {
            TChat(client, "PrefixHint", "InfectedNoCommand");
            g_iCanUseState = 2;
            return false;
        }
    }

    if (!checkAdmin) return true;

    // Switching is forbidden after leaving the safe area (controlled by cvar)
    if (g_cSafeAreaOnly.BoolValue && L4D_HasAnySurvivorLeftSafeArea())
    {
        TChat(client, "PrefixHint", "LeaveSafeZoneNoChange");
        g_iCanUseState = 2;
        return false;
    }

    // Duplicate character check
    if (index >= 0 && g_bIdentityRepeat)
    {
        // Check whether the target character is already played directly by someone
        for (int target = 1; target <= MaxClients; target++)
        {
            if (target == client || !IsClientInGame(target)) continue;
            if (GetClientTeam(target) != 2) continue;
            if (GetModelIndex(target) != index) continue;
            // If the occupier is a Bot and the idle player attached to it is the client itself, it does not count as a duplicate (direct switch)
            if (IsFakeClient(target))
            {
                int idlePlayer = IsClientIdle(target);
                if (idlePlayer == client)
                    continue;
            }
            // State 3: the character is directly duplicated, the menu callback handles the swap flow (bot swaps directly / player sends a request)
            g_iCanUseState = 3;
            return false;
        }

        // Cross-generation character switching restriction (above the cross-group switching conflict handling)
        // When cvar=1: L4D1 maps forbid switching to L4D2 characters, L4D2 maps forbid switching to L4D1 characters
        if (g_cBlockCrossGen.BoolValue && index >= 0 && index <= 7)
        {
            bool block = false;
            if (g_iOrignalSet == 1 && index <= 3)
                block = true;    // L4D1 map, attempting to switch to an L4D2 character (0-3)
            else if (g_iOrignalSet == 2 && index >= 4)
                block = true;    // L4D2 map, attempting to switch to an L4D1 character (4-7)

            if (block)
            {
                TChat(client, "PrefixHint", "CrossGenerationDisabled");
                g_iCanUseState = 2;
                return false;
            }
        }

        // L4D1 map cross-group switching restriction
        // Trigger condition: All_round=0 and repeat=1 and the current map is an L4D1 map
        if (L4D2_SurvivorSet_GetEffective() == 1)
        {
            int targetGroup = GetCharacterGroup(index);
            if (targetGroup != -1)
            {
                int currentIdx = -1;
                if (GetClientTeam(client) == 2)
                    currentIdx = GetModelIndex(client);
                else if (GetClientTeam(client) == 1)
                {
                    int iBot = iGetBotOfIdlePlayer(client);
                    if (iBot != 0)
                        currentIdx = GetModelIndex(iBot);
                }

                int currentGroup = GetCharacterGroup(currentIdx);

                // Cross-group switch and the target group is already occupied
                if (currentGroup != -1 && currentGroup != targetGroup && IsGroupOccupied(targetGroup, client))
                {
                    g_iCanUseState = 1;
                    SendGroupConflictMessage(client, index);
                    return false;
                }
            }
        }
    }

    g_iCanUseState = 0;
    return true;
}

// ====================================================================================================
// Character setting entry point
// Called by menus and commands, performs a second validation before executing
// ====================================================================================================
/**
 * Set the character.
 *
 * @param bypass  true = skip all pre-checks (for the admin menu only,
 *                so even an admin outside the survivor team or already dead can change)
 */
void SetCharacter(int client, int victim, bool back, bool type, int character, int modelIndex, bool bypass = false)
{
    // Invalid target (left the server / bad index) -> return directly, do not pass it on
    if (victim <= 0 || victim > MaxClients || !IsClientInGame(victim))
        return;

    if (!bypass && !CanUse(client, false, modelIndex)) return;
    SetCharacterInfo(victim, character, modelIndex);

    if (back == false) return;
    if (type == false) cmdCsm(client, 0);
    else cmdCsc(client, 0);
}

// ====================================================================================================
// Player state detection functions
// ====================================================================================================

/**
 * Check whether the player is in the getting-up animation
 * Determined by the current model and sequence number
 */
bool IsGettingUp(int client)
{
    char model[31];
    GetClientModel(client, model, sizeof model);
    switch (model[29])
    {
        case 'b':    // Nick
        {
            switch (GetEntProp(client, Prop_Send, "m_nSequence"))
            {
                case 680, 667, 671, 672, 630, 620, 627: return true;
            }
        }
        case 'd':    // Rochelle
        {
            switch (GetEntProp(client, Prop_Send, "m_nSequence"))
            {
                case 687, 679, 678, 674, 638, 635, 629: return true;
            }
        }
        case 'c':    // Coach
        {
            switch (GetEntProp(client, Prop_Send, "m_nSequence"))
            {
                case 669, 661, 660, 656, 630, 627, 621: return true;
            }
        }
        case 'h':    // Ellis
        {
            switch (GetEntProp(client, Prop_Send, "m_nSequence"))
            {
                case 684, 676, 675, 671, 625, 635, 632: return true;
            }
        }
        case 'v':    // Bill
        {
            switch (GetEntProp(client, Prop_Send, "m_nSequence"))
            {
                case 772, 764, 763, 759, 538, 535, 528: return true;
            }
        }
        case 'n':    // Zoey
        {
            switch (GetEntProp(client, Prop_Send, "m_nSequence"))
            {
                case 824, 823, 819, 809, 547, 544, 537: return true;
            }
        }
        case 'e':    // Francis
        {
            switch (GetEntProp(client, Prop_Send, "m_nSequence"))
            {
                case 775, 767, 766, 762, 541, 539, 531: return true;
            }
        }
        case 'a':    // Louis
        {
            switch (GetEntProp(client, Prop_Send, "m_nSequence"))
            {
                case 772, 764, 763, 759, 538, 535, 528: return true;
            }
        }
        case 'w':    // Fallback/compatibility
        {
            switch (GetEntProp(client, Prop_Send, "m_nSequence"))
            {
                case 687, 679, 678, 674, 638, 635, 629: return true;
            }
        }
    }
    return false;
}

/**
 * Check whether the player is being pinned by a special infected
 */
bool IsPinned(int client)
{
    if (GetEntPropEnt(client, Prop_Send, "m_tongueOwner") > 0) return true;
    if (GetEntPropEnt(client, Prop_Send, "m_pounceAttacker") > 0) return true;
    if (GetEntPropEnt(client, Prop_Send, "m_jockeyAttacker") > 0) return true;
    if (GetEntPropEnt(client, Prop_Send, "m_carryAttacker") > 0) return true;
    if (GetEntPropEnt(client, Prop_Send, "m_pummelAttacker") > 0) return true;
    return false;
}

/**
 * Check whether the player is inside the safe area (start or end)
 */
stock bool IsClientInSafeArea(int client)
{
    int nav = L4D_GetLastKnownArea(client);
    if (!nav) return false;
    int  iAttr         = L4D_GetNavArea_SpawnAttributes(view_as<Address>(nav));
    bool bInStartPoint = !!(iAttr & 0x80);
    bool bInCheckPoint = !!(iAttr & 0x800);
    if (!bInStartPoint && !bInCheckPoint) return false;
    return true;
}

// ====================================================================================================
// User message interception
// Suppresses the name-change notice produced when a Bot takes over
// ====================================================================================================
Action umSayText2(UserMsg msg_id, BfRead msg, const int[] players, int playersNum, bool reliable, bool init)
{
    if (!g_bBlockUserMsg) return Plugin_Continue;

    msg.ReadByte();
    msg.ReadByte();

    char buffer[254];
    msg.ReadString(buffer, sizeof buffer, true);
    if (strcmp(buffer, "#Cstrike_Name_Change") == 0)
        return Plugin_Handled;

    return Plugin_Continue;
}

// ====================================================================================================
// Map and config loading
// ====================================================================================================

/**
 * Triggered when the map starts loading
 * Marks the map as loaded and precaches all survivor models
 */
public void OnMapStart()
{
    GetSurvivorSetMap();
    g_cPrecacheAllSur.IntValue = 1;
    for (int i; i < sizeof g_sSurModels; i++)
        PrecacheModel(g_sSurModels[i], true);
}

/**
 * Get the original survivor_set value of the current map
 */
int GetSurvivorSetMap()
{
    Address pMissionInfo = SDKCall(g_hSDK_CTerrorGameRules_GetMissionInfo);
    g_iOrignalSet        = pMissionInfo ? SDKCall(g_hSDK_KeyValues_GetInt, pMissionInfo, "survivor_set", 2) : 0;
    return g_iOrignalSet;
}

/**
 * Triggered after configs have been executed
 * OnMapStart may have been missed on a Late Load, so mark it here instead
 */
public void OnConfigsExecuted()
{
    GetCvars();
}

/**
 * Generic callback for sub-CVar changes
 */
void CvarChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
    GetCvars();

}

/**
 * Read all CVar values and update the internal state variables
 */
void GetCvars()
{
    char flags[16];
    g_cAdminFlags.GetString(flags, sizeof flags);
    g_iAdminFlags      = ReadFlagString(flags);
    g_bIdentityRepeat  = g_cIdentityRepeat.BoolValue;

}

// ====================================================================================================
// Automatic model assignment system toggle
// Controls registration/unregistration of all event hooks and Detours
// ====================================================================================================
void Toggle(bool enable)
{
    static bool enabled;
    if (!enabled && enable)
    {
        enabled = true;

        HookEvent("round_start", Event_RoundStart, EventHookMode_PostNoCopy);
        HookEvent("player_team", Event_PlayerTeam, EventHookMode_Pre);
        HookEvent("player_death", Event_PlayerDeath, EventHookMode_PostNoCopy);
        HookEvent("player_left_start_area", Event_PlayerLeftStartArea, EventHookMode_PostNoCopy);

    }
    else if (enabled && !enable)
    {
        enabled = false;

        UnhookEvent("round_start", Event_RoundStart, EventHookMode_PostNoCopy);
        UnhookEvent("player_team", Event_PlayerTeam, EventHookMode_Pre);
        UnhookEvent("player_death", Event_PlayerDeath, EventHookMode_PostNoCopy);
        UnhookEvent("player_left_start_area", Event_PlayerLeftStartArea, EventHookMode_PostNoCopy);

    }
}

// ====================================================================================================
// Game event callbacks
// ====================================================================================================

/**
 * Reset the Bot/Player swap flags at round start
 */
void Event_RoundStart(Event event, char[] name, bool dontBroadcast)
{
    for (int i; i <= MaxClients; i++)
        g_bInSwap[i] = false;
    // Clear any leftover swap timeout timer
    if (g_hSwapTimeoutTimer != null)
    {
        KillTimer(g_hSwapTimeoutTimer);
        g_hSwapTimeoutTimer = null;
    }
}

/**
 * Triggered when a player leaves the safe area
 * Closes this plugin's menus for all players (character selection, swap requests, etc.) so they do not stay in a menu after the round starts
 */
void Event_PlayerLeftStartArea(Event event, char[] name, bool dontBroadcast)
{
    // No longer cancels all player menus automatically; the safe area is now checked when the player picks a menu option
}

/**
 * Triggered when a player changes team
 */
void Event_PlayerTeam(Event event, const char[] name, bool dontBroadcast)
{
    int client = GetClientOfUserId(event.GetInt("userid"));
    if (!client || !IsClientInGame(client) || IsFakeClient(client)) return;

    // If this player is the target of the current swap request and is leaving the survivor team, close their menu immediately
    if (event.GetInt("oldteam") == 2 && event.GetInt("team") != 2)
    {
        Swap_CancelIfTargetLeft(client);
    }

    if (event.GetInt("team") != 2) return;
}

/**
 * Player death event
 * If the victim is the target of the current swap request (or the Bot controlled by the target idle player), close their menu immediately
 */
void Event_PlayerDeath(Event event, const char[] name, bool dontBroadcast)
{
    int victim = GetClientOfUserId(event.GetInt("userid"));
    if (!victim || !IsClientInGame(victim)) return;

    // Case 1: the victim is the swap target themself
    Swap_CancelIfTargetLeft(victim);

    // Case 2: the victim is a Bot, and the idle player controlling that Bot is the swap target
    if (IsFakeClient(victim) && GetClientTeam(victim) == 2)
    {
        int idlePlayer = IsClientIdle(victim);
        if (idlePlayer != 0 && IsClientInGame(idlePlayer))
        {
            Swap_CancelIfTargetLeft(idlePlayer);
        }
    }
}

/**
 * If the specified player is the target of the current swap request, close their menu and clear the swap state
 */
void Swap_CancelIfTargetLeft(int client)
{
    int target = GetClientOfUserId(g_iSwapTargetUserId);
    if (client != target || !target || !IsClientInGame(target))
        return;

    // Close the target player's "accept/deny" menu
    CancelClientMenu(target);

    // Clear the timeout timer
    if (g_hSwapTimeoutTimer != null)
    {
        KillTimer(g_hSwapTimeoutTimer);
        g_hSwapTimeoutTimer = null;
    }

    // Clear the in-swap flag on both sides
    int requester = GetClientOfUserId(g_iSwapRequesterUserId);
    if (requester && IsClientInGame(requester))
        g_bInSwap[requester] = false;
    g_bInSwap[target]      = false;

    // Clear the user IDs of both parties of the request
    g_iSwapRequesterUserId = 0;
    g_iSwapTargetUserId    = 0;

    // Notify both parties
    TChat(target, "PrefixHint", "TargetLeft");
    if (requester && IsClientInGame(requester))
        TChat(requester, "PrefixHint", "TargetLeftNamed", target);
}

// ====================================================================================================
// Character info setup core
// ====================================================================================================

/**
 * Set the player's survivor character and model
 * @param client      Target player
 * @param character   Internal character index (used for m_survivorCharacter)
 * @param modelIndex  Model array index (used for setting the entity model)
 */
void SetCharacterInfo(int client, int character, int modelIndex)
{
    // ★ Fallback: return immediately if any caller passes an invalid index, to avoid GetClientTeam(0) throwing an exception
    if (client <= 0 || client > MaxClients || !IsClientInGame(client))
        return;

    // If the engine currently uses the L4D1 index pool, convert the L4D2 index to the internal L4D1 index
    if (L4D2_SurvivorSet_GetEffective() == 1)
        character = ConvertToInternalCharacter(character);

#if DEBUG
    int         buf = -1;
    static char ModelName[128];
    GetClientModel(client, ModelName, sizeof ModelName);
    g_smSurModels.GetValue(ModelName, buf);
    LogError("Set \"%N\" Character \"%s\" to \"%s\"", client, buf != -1 ? g_sSurNames[buf] : ModelName, g_sSurNames[modelIndex]);
#endif

    switch (GetClientTeam(client))
    {
        case 1:    // Idle spectator
        {
            int iBot = iGetBotOfIdlePlayer(client);
            if (iBot != 0)
            {
                SetEntProp(iBot, Prop_Send, "m_survivorCharacter", character, 2);
                SetEntityModel(iBot, g_sSurModels[modelIndex]);
                ReEquipWeapons(iBot);
            }
        }
        case 2:    // Survivor
        {
            SetEntProp(client, Prop_Send, "m_survivorCharacter", character, 2);
            SetEntityModel(client, g_sSurModels[modelIndex]);

            if (IsFakeClient(client))
            {
                g_bBlockUserMsg = true;
                SetClientInfo(client, "name", g_sSurNames[modelIndex]);
                g_bBlockUserMsg = false;
            }
            ReEquipWeapons(client);
        }
    }
}

/**
 * Get the Bot controlled by the given idle player
 */
int iGetBotOfIdlePlayer(int client)
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && IsFakeClient(i) && GetClientTeam(i) == 2 && IsClientIdle(i) == client)
            return i;
    }
    return 0;
}

/**
 * Check whether the specified Bot has a corresponding idle player
 */
int IsClientIdle(int client)
{
    if (!HasEntProp(client, Prop_Send, "m_humanSpectatorUserID")) return 0;
    return GetClientOfUserId(GetEntProp(client, Prop_Send, "m_humanSpectatorUserID"));
}

/**
 * Convert an external character index to the index used internally by the game
 * Mainly used to maintain compatibility with the character mapping in L4D1 maps
 */
int ConvertToInternalCharacter(int SurvivorCharacterType)
{
    switch (SurvivorCharacterType)
    {
        case 4: return 0;    // Bill -> Nick slot
        case 5: return 1;    // Zoey -> Rochelle slot
        case 6: return 3;    // Francis -> Ellis slot
        case 7: return 2;    // Louis -> Coach slot
        case 9: return 8;    // Extension
    }
    return SurvivorCharacterType;
}

// ====================================================================================================
// Weapon re-equipping
// Weapons must be re-given after changing the model to correct the view and animations
// ====================================================================================================

/**
 * Re-equip all weapons the player is currently holding
 * Called after changing the survivor model to ensure the weapon models and hand animations are correct
 */
void ReEquipWeapons(int client)
{
    if (!IsPlayerAlive(client)) return;

    int weapon = GetEntPropEnt(client, Prop_Send, "m_hActiveWeapon");
    if (weapon <= MaxClients) return;

    char active[32];
    GetEntityClassname(weapon, active, sizeof active);

    char cls[32];
    for (int i; i <= 1; i++)
    {
        weapon = GetPlayerWeaponSlot(client, i);
        if (weapon <= MaxClients) continue;

        switch (i)
        {
            case 0:    // Primary weapon
            {
                GetEntityClassname(weapon, cls, sizeof cls);
                int clip1       = GetEntProp(weapon, Prop_Send, "m_iClip1");
                int ammo        = GetOrSetPlayerAmmo(client, weapon);
                int upgrade     = GetEntProp(weapon, Prop_Send, "m_upgradeBitVec");
                int upgradeAmmo = GetEntProp(weapon, Prop_Send, "m_nUpgradedPrimaryAmmoLoaded");
                int weaponSkin  = GetEntProp(weapon, Prop_Send, "m_nSkin");

                RemovePlayerSlot(client, weapon);
                GivePlayerItem(client, cls);

                weapon = GetPlayerWeaponSlot(client, 0);
                if (weapon > MaxClients)
                {
                    DataPack hPack = new DataPack();
                    RequestFrame(SetWeaponClip1, hPack);
                    hPack.WriteCell(EntIndexToEntRef(weapon));
                    hPack.WriteCell(clip1);
                    GetOrSetPlayerAmmo(client, weapon, ammo);

                    if (upgrade > 0) SetEntProp(weapon, Prop_Send, "m_upgradeBitVec", upgrade);
                    if (upgradeAmmo > 0) SetEntProp(weapon, Prop_Send, "m_nUpgradedPrimaryAmmoLoaded", upgradeAmmo);
                    if (weaponSkin > 0) SetEntProp(weapon, Prop_Send, "m_nSkin", weaponSkin);
                }
            }
            case 1:    // Secondary weapon
            {
                int  clip1 = -1;
                int  weaponSkin;
                bool dualWielding;

                GetEntityClassname(weapon, cls, sizeof cls);
                if (strcmp(cls, "weapon_melee") == 0)
                {
                    GetEntPropString(weapon, Prop_Data, "m_strMapSetScriptName", cls, sizeof cls);
                    if (cls[0] == '\0')
                    {
                        char ModelName[128];
                        GetEntPropString(weapon, Prop_Data, "m_ModelName", ModelName, sizeof ModelName);
                        if (strcmp(ModelName, "models/weapons/melee/v_tonfa.mdl") == 0)
                            strcopy(cls, sizeof cls, "tonfa");
                    }
                }
                else
                {
                    if (strncmp(cls, "weapon_pistol", 13) == 0 || strcmp(cls, "weapon_chainsaw") == 0)
                        clip1 = GetEntProp(weapon, Prop_Send, "m_iClip1");
                    dualWielding = strcmp(cls, "weapon_pistol") == 0 && GetEntProp(weapon, Prop_Send, "m_isDualWielding");
                }

                weaponSkin = GetEntProp(weapon, Prop_Send, "m_nSkin");
                RemovePlayerSlot(client, weapon);

                switch (dualWielding)
                {
                    case true:
                    {
                        GivePlayerItem(client, "weapon_pistol");
                        GivePlayerItem(client, "weapon_pistol");
                    }
                    case false:
                        GivePlayerItem(client, cls);
                }

                weapon = GetPlayerWeaponSlot(client, 1);
                if (weapon > MaxClients)
                {
                    if (clip1 != -1)
                    {
                        DataPack hPack = new DataPack();
                        RequestFrame(SetWeaponClip1, hPack);
                        hPack.WriteCell(EntIndexToEntRef(weapon));
                        hPack.WriteCell(clip1);
                    }
                    if (weaponSkin > 0) SetEntProp(weapon, Prop_Send, "m_nSkin", weaponSkin);
                }
            }
        }
    }

    FakeClientCommand(client, "use %s", active);
}

/**
 * Set the weapon clip count on the next frame
 * Because the properties can only be set correctly one frame after GivePlayerItem
 */
void SetWeaponClip1(DataPack hPack)
{
    hPack.Reset();
    int weapon = EntRefToEntIndex(hPack.ReadCell());
    int clip1  = hPack.ReadCell();
    if (IsValidEntity(weapon))
        SetEntProp(weapon, Prop_Send, "m_iClip1", clip1);
    delete hPack;
}

/**
 * Get or set the reserve ammo of the player's weapon in the given slot
 */
int GetOrSetPlayerAmmo(int client, int weapon, int ammo = -1)
{
    int m_iPrimaryAmmoType = GetEntProp(weapon, Prop_Send, "m_iPrimaryAmmoType");
    if (m_iPrimaryAmmoType != -1)
    {
        if (ammo != -1)
            SetEntProp(client, Prop_Send, "m_iAmmo", ammo, _, m_iPrimaryAmmoType);
        else
            return GetEntProp(client, Prop_Send, "m_iAmmo", _, m_iPrimaryAmmoType);
    }
    return 0;
}

/**
 * Remove the weapon entity in the specified slot of the player
 */
void RemovePlayerSlot(int client, int weapon)
{
    RemovePlayerItem(client, weapon);
    RemoveEntity(weapon);
}

// ====================================================================================================
// Survivor Chat Select - GameData initialization
// Load signatures and addresses, and create SDKCall / DynamicDetour
// ====================================================================================================
void InitGameDataSCS()
{
    char buffer[PLATFORM_MAX_PATH];
    BuildPath(Path_SM, buffer, sizeof buffer, "gamedata/%s.txt", GAMEDATA_IDENTITY);
    if (!FileExists(buffer))
        SetFailState("\n==========\nMissing required file: \"%s\".\n==========", buffer);

    GameData hGameData = new GameData(GAMEDATA_IDENTITY);
    if (!hGameData)
        SetFailState("Failed to load \"%s.txt\" gamedata.", GAMEDATA_IDENTITY);

    StartPrepSDKCall(SDKCall_Static);
    if (!PrepSDKCall_SetFromConf(hGameData, SDKConf_Signature, "CTerrorGameRules::GetMissionInfo"))
        SetFailState("Failed to find signature: \"CTerrorGameRules::GetMissionInfo\"");
    PrepSDKCall_SetReturnInfo(SDKType_PlainOldData, SDKPass_Plain);
    if (!(g_hSDK_CTerrorGameRules_GetMissionInfo = EndPrepSDKCall()))
        SetFailState("Failed to create SDKCall: \"CTerrorGameRules::GetMissionInfo\"");

    StartPrepSDKCall(SDKCall_Raw);
    if (!PrepSDKCall_SetFromConf(hGameData, SDKConf_Signature, "KeyValues::GetInt"))
        SetFailState("Failed to find signature: \"KeyValues::GetInt\"");
    PrepSDKCall_AddParameter(SDKType_String, SDKPass_Pointer);
    PrepSDKCall_AddParameter(SDKType_PlainOldData, SDKPass_Plain);
    PrepSDKCall_SetReturnInfo(SDKType_PlainOldData, SDKPass_Plain);
    g_hSDK_KeyValues_GetInt = EndPrepSDKCall();
    if (!(g_hSDK_KeyValues_GetInt = EndPrepSDKCall()))
        SetFailState("Failed to create SDKCall: \"KeyValues::GetInt\"");

    delete hGameData;
}

// ====================================================================================================
// Character swap module (when selecting a duplicated character: bot swaps directly / player sends a swap request / idle player sends a swap request)
// Trigger condition: All_round_identity_repeat = 1 and the player selected an already occupied character through sm_csm
// Idle player handling: when the occupant is a Bot with an idle player attached, treat it as a player and send a swap request to the idle player
// ====================================================================================================

// ----------------------------------------------------------------------------------------------------
// Get the client index of the character the player "actually plays"
// For a player idling in the safe area (team 1) and controlling a Bot, return the Bot's index; otherwise return the player themself
// ----------------------------------------------------------------------------------------------------
int Swap_GetEffectiveClient(int client)
{
    if (!client || !IsClientInGame(client))
        return 0;
    if (GetClientTeam(client) == 1)
    {
        int iBot = iGetBotOfIdlePlayer(client);
        if (iBot != 0)
            return iBot;
    }
    return client;
}

// ----------------------------------------------------------------------------------------------------
// Find another survivor on the field playing the specified character index (return their original client, not effective)
// excludeClient: player index to exclude; returns 0 if not found
// ----------------------------------------------------------------------------------------------------
int Swap_FindOccupant(int index, int excludeClient)
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (i == excludeClient || !IsClientInGame(i)) continue;
        if (GetClientTeam(i) != 2) continue;
        if (GetModelIndex(i) != index) continue;
        return i;
    }
    return 0;
}

// ----------------------------------------------------------------------------------------------------
// Swap request cooldown key generation
// ----------------------------------------------------------------------------------------------------
void Swap_CooldownKey(int requesterUserId, int targetUserId, char[] buffer, int maxlength)
{
    FormatEx(buffer, maxlength, "%d:%d", requesterUserId, targetUserId);
}

// ----------------------------------------------------------------------------------------------------
// Check whether a requester is still in the cooldown period for sending a request to the target
// Returns true = still cooling down (further sends forbidden), and outputs the remaining seconds
// ----------------------------------------------------------------------------------------------------
bool Swap_IsInCooldown(int requesterUserId, int targetUserId, int &remainSeconds)
{
    char key[32];
    Swap_CooldownKey(requesterUserId, targetUserId, key, sizeof key);

    int expire;
    if (!g_smSwapCooldown.GetValue(key, expire))
    {
        remainSeconds = 0;
        return false;
    }

    int now = GetTime();
    if (expire <= now)
    {
        g_smSwapCooldown.Remove(key);
        remainSeconds = 0;
        return false;
    }

    remainSeconds = expire - now;
    return true;
}

// ----------------------------------------------------------------------------------------------------
// Set the swap request cooldown (default 1 minute)
// ----------------------------------------------------------------------------------------------------
void Swap_SetCooldown(int requesterUserId, int targetUserId, int seconds = 60)
{
    char key[32];
    Swap_CooldownKey(requesterUserId, targetUserId, key, sizeof key);
    g_smSwapCooldown.SetValue(key, GetTime() + seconds);
}

// ----------------------------------------------------------------------------------------------------
// Perform a character identity swap between two players
// Both sides are resolved to their effective client (idle player -> their Bot) before swapping
// ----------------------------------------------------------------------------------------------------
void Swap_Perform(int clientA, int clientB)
{
    int effA = Swap_GetEffectiveClient(clientA);
    int effB = Swap_GetEffectiveClient(clientB);
    if (!effA || !effB) return;

    int idxA = GetModelIndex(effA);
    int idxB = GetModelIndex(effB);
    if (idxA == -1 || idxB == -1) return;

    // First set A to B's character, then set B to A's character
    SetCharacterInfo(effA, idxB, idxB);
    SetCharacterInfo(effB, idxA, idxA);
}

// ----------------------------------------------------------------------------------------------------
// Swap flow entry: the player selected an already occupied character in the sm_csm menu
// Pop a different submenu depending on whether the occupant is a Bot or a player
// ----------------------------------------------------------------------------------------------------
void StartSwapFlow(int client, int targetIndex)
{
    if (!client || !IsClientInGame(client))
        return;

    int occupant = Swap_FindOccupant(targetIndex, client);
    if (!occupant)
    {
        // The occupant has disappeared (may have just left/changed character), try to set directly
        if (CanUse(client, _, targetIndex))
            SetCharacter(client, client, false, false, targetIndex, targetIndex);
        return;
    }

    if (IsFakeClient(occupant))
    {
        // Check whether the Bot has an attached idle player
        int idlePlayer = IsClientIdle(occupant);
        if (idlePlayer != 0 && IsClientInGame(idlePlayer) && !IsFakeClient(idlePlayer))
        {
            // The Bot has an idle player attached: treat it as a player and send a swap request to the idle player
            // Mutual exclusion check: deny if the target or the requester is already swapping
            if (g_bInSwap[client] || g_bInSwap[idlePlayer])
            {
                TChat(client, "PrefixHint", "SwapBusy");
                cmdCsm(client, 0);
                return;
            }
            int remain;
            if (Swap_IsInCooldown(GetClientUserId(client), GetClientUserId(idlePlayer), remain))
            {
                TChat(client, "PrefixHint", "SwapCooldown", remain);
                cmdCsm(client, 0);
                return;
            }
            Swap_ShowPlayerRequestMenu(client, idlePlayer);
        }
        else
        {
            // Pure Bot (no idle player attached): pop the direct swap confirmation menu
            Swap_ShowBotConfirmMenu(client, occupant);
        }
    }
    else
    {
        // Occupier is a player: check the cooldown, then pop up the request confirmation menu
        // Mutual-exclusion check: reject if the target or the initiator is already swapping
        if (g_bInSwap[client] || g_bInSwap[occupant])
        {
            TChat(client, "PrefixHint", "SwapBusy");
            cmdCsm(client, 0);
            return;
        }
        int remain;
        if (Swap_IsInCooldown(GetClientUserId(client), GetClientUserId(occupant), remain))
        {
            TChat(client, "PrefixHint", "SwapCooldown", remain);
            cmdCsm(client, 0);
            return;
        }
        Swap_ShowPlayerRequestMenu(client, occupant);
    }
}

// ----------------------------------------------------------------------------------------------------
// Bot swap confirmation menu
// ----------------------------------------------------------------------------------------------------
void Swap_ShowBotConfirmMenu(int client, int bot)
{
    Menu menu = new Menu(Swap_BotConfirmHandler);
    TMenuTitle(menu, client, "SwapBotConfirm");
    TMenuAddItem(menu, client, "1", "Swap");
    TMenuAddItem(menu, client, "2", "Cancel");
    menu.ExitBackButton     = true;

    // Store the bot's userid in a global and fetch it back in the callback
    g_iSwapMenuTargetUserId = GetClientUserId(bot);
    menu.Display(client, MENU_TIME_FOREVER);
}

// ----------------------------------------------------------------------------------------------------
// Bot swap confirmation menu callback
// ----------------------------------------------------------------------------------------------------
int Swap_BotConfirmHandler(Menu menu, MenuAction action, int client, int param2)
{
    switch (action)
    {
        case MenuAction_Select:
        {
            // Check that both parties are still survivors
            int  bot         = GetClientOfUserId(g_iSwapMenuTargetUserId);
            bool clientValid = (GetClientTeam(client) == 2 || iGetBotOfIdlePlayer(client) != 0);
            bool botValid    = (bot && IsClientInGame(bot) && IsFakeClient(bot) && GetClientTeam(bot) == 2);
            if (!clientValid || !botValid)
            {
                TChat(client, "PrefixHint", "SwapAbort");
                return 0;
            }

            if (param2 == 0)    // Swap
            {
                Swap_Perform(client, bot);
                TChat(client, "PrefixSwapSuccess", "SwapBotSuccess");
            }
            else if (param2 == 1)    // Cancel: return to the parent menu
            {
                cmdCsm(client, 0);
            }
        }
        case MenuAction_End:
            delete menu;
    }
    return 0;
}

// ----------------------------------------------------------------------------------------------------
// Player swap request confirmation menu (sent to the initiator)
// ----------------------------------------------------------------------------------------------------
void Swap_ShowPlayerRequestMenu(int client, int target)
{
    Menu menu = new Menu(Swap_PlayerRequestHandler);
    TMenuTitle(menu, client, "SwapPlayerTitle", target);
    TMenuAddItem(menu, client, "1", "Swap");
    TMenuAddItem(menu, client, "2", "Cancel");
    menu.ExitBackButton     = true;

    // Store the target player's userid in a global and fetch it back in the callback
    g_iSwapMenuTargetUserId = GetClientUserId(target);
    menu.Display(client, MENU_TIME_FOREVER);
}

// ----------------------------------------------------------------------------------------------------
// Player swap request confirmation menu callback (the initiator's choice)
// ----------------------------------------------------------------------------------------------------
int Swap_PlayerRequestHandler(Menu menu, MenuAction action, int client, int param2)
{
    switch (action)
    {
        case MenuAction_Select:
        {
            // Check that both parties are still survivors
            int  targetUserId = g_iSwapMenuTargetUserId;
            int  target       = GetClientOfUserId(targetUserId);
            bool clientValid  = (GetClientTeam(client) == 2 || iGetBotOfIdlePlayer(client) != 0);
            bool targetValid  = (target && IsClientInGame(target) && !IsFakeClient(target) && (GetClientTeam(target) == 2 || iGetBotOfIdlePlayer(target) != 0));
            if (!clientValid || !targetValid)
            {
                TChat(client, "PrefixHint", "SwapAbort");
                return 0;
            }

            if (param2 == 0)    // Swap: send the request menu to the target player
            {
                // The target may be a regular survivor (team 2) or an idle player attached to a bot (team 1 with a bot)
                if (!target || !IsClientInGame(target) || IsFakeClient(target) || (GetClientTeam(target) != 2 && iGetBotOfIdlePlayer(target) == 0))
                {
                    TChat(client, "PrefixHint", "TargetGone");
                    cmdCsm(client, 0);
                    return 0;
                }

                // Record the current pending request (global, used by the target player's callback)
                g_iSwapRequesterUserId = GetClientUserId(client);
                g_iSwapTargetUserId    = targetUserId;

                // Mark both parties as swapping so that other players cannot send them requests
                g_bInSwap[client]      = true;
                g_bInSwap[target]      = true;

                // Start a 15-second timeout timer: no reply from the target counts as a rejection (does not trigger the 5-minute cooldown)
                if (g_hSwapTimeoutTimer != null)
                    KillTimer(g_hSwapTimeoutTimer);
                g_hSwapTimeoutTimer = CreateTimer(15.0, Timer_SwapTimeout, _, TIMER_FLAG_NO_MAPCHANGE);

                // Show the "Agree/Reject" menu to the target player
                Swap_ShowTargetResponseMenu(target, client);
                TChat(client, "PrefixHint", "SwapSent", target);
            }
            else if (param2 == 1)    // Cancel: return to the parent menu
            {
                cmdCsm(client, 0);
            }
        }
        case MenuAction_End:
            delete menu;
    }
    return 0;
}

// ----------------------------------------------------------------------------------------------------
// The "Agree/Reject" menu that the target player receives
// ----------------------------------------------------------------------------------------------------
void Swap_ShowTargetResponseMenu(int target, int requester)
{
    Menu menu = new Menu(Swap_TargetResponseHandler);
    TMenuTitle(menu, target, "SwapRequestTitle", requester);
    TMenuAddItem(menu, target, "1", "Agree");
    TMenuAddItem(menu, target, "2", "Reject");
    menu.ExitBackButton = false;
    menu.Display(target, MENU_TIME_FOREVER);
}

// ----------------------------------------------------------------------------------------------------
// Target player's "Agree/Reject" menu callback
// ----------------------------------------------------------------------------------------------------
int Swap_TargetResponseHandler(Menu menu, MenuAction action, int client, int param2)
{
    switch (action)
    {
        case MenuAction_Select:
        {
            // client = target player (the one being requested)
            int requester = GetClientOfUserId(g_iSwapRequesterUserId);
            int target    = GetClientOfUserId(g_iSwapTargetUserId);

            // Validate: the client being handled must be exactly the target of the pending request
            if (client != target || !target || !IsClientInGame(target))
            {
                TChat(client, "PrefixHint", "SwapExpired");
                return 0;
            }

            // Check that both parties are still survivors
            bool reqValid = (requester && IsClientInGame(requester) && (GetClientTeam(requester) == 2 || iGetBotOfIdlePlayer(requester) != 0));
            bool tgtValid = (GetClientTeam(target) == 2 || iGetBotOfIdlePlayer(target) != 0);
            if (!reqValid || !tgtValid)
            {
                TChat(client, "PrefixHint", "SwapAbort");
                // Clean up the swap state
                if (g_hSwapTimeoutTimer != null)
                {
                    KillTimer(g_hSwapTimeoutTimer);
                    g_hSwapTimeoutTimer = null;
                }
                g_bInSwap[requester]   = false;
                g_bInSwap[target]      = false;
                g_iSwapRequesterUserId = 0;
                g_iSwapTargetUserId    = 0;
                return 0;
            }

            // Target responded: kill the timeout timer, clear both parties' in-swap flags, clear both request userids
            if (g_hSwapTimeoutTimer != null)
            {
                KillTimer(g_hSwapTimeoutTimer);
                g_hSwapTimeoutTimer = null;
            }
            g_bInSwap[requester]   = false;
            g_bInSwap[target]      = false;
            g_iSwapRequesterUserId = 0;
            g_iSwapTargetUserId    = 0;

            if (param2 == 0)    // Agree
            {
                // Both parties were already validated as survivors/idlers above, so perform the swap directly
                Swap_Perform(requester, target);
                TChat(target, "PrefixSwapSuccess", "SwapAgreed");
                TChat(requester, "PrefixSwapSuccess", "SwapAgreedBy", target);
            }
            else if (param2 == 1)    // Reject
            {
                TChat(target, "PrefixSwapReject", "SwapRejected");
                if (requester && IsClientInGame(requester))
                {
                    TChat(requester, "PrefixSwapReject", "SwapRejectedBy", target);
                    // After a rejection, the initiator cannot send another request to this target for 1 minute
                    Swap_SetCooldown(GetClientUserId(requester), GetClientUserId(target), 60);
                }
            }
        }
        case MenuAction_End:
            delete menu;
    }
    return 0;
}

// ----------------------------------------------------------------------------------------------------
// 15-second timeout timer for swap requests
// If the target player does not reply within 15 seconds it counts as a rejection, but no 5-minute cooldown is applied
// ----------------------------------------------------------------------------------------------------
public Action Timer_SwapTimeout(Handle timer)
{
    g_hSwapTimeoutTimer = null;

    int requester       = GetClientOfUserId(g_iSwapRequesterUserId);
    int target          = GetClientOfUserId(g_iSwapTargetUserId);

    // Clear both parties' in-swap flags
    if (requester && IsClientInGame(requester))
        g_bInSwap[requester] = false;
    if (target && IsClientInGame(target))
        g_bInSwap[target] = false;

    // Clear both request userids so that later events do not mistakenly trigger the cancel logic
    g_iSwapRequesterUserId = 0;
    g_iSwapTargetUserId    = 0;

    // Close the target player's "Agree/Reject" menu
    if (target && IsClientInGame(target) && !IsFakeClient(target))
        CancelClientMenu(target);

    // Notify both parties (a timeout counts as a rejection, but no 5-minute cooldown is set)
    if (target && IsClientInGame(target))
        TChat(target, "PrefixHint", "SwapTimeout");
    if (requester && IsClientInGame(requester))
        TChat(requester, "PrefixHint", "SwapNoReply", target);

    return Plugin_Stop;
}

void BuildPrefix(const char[] prefix, char[] out, int maxlen)
{
    if (StrEqual(prefix, "PrefixHint"))
        Format(out, maxlen, "\x04%t\x05", "PrefixHint");
    else if (StrEqual(prefix, "PrefixWarning"))
        Format(out, maxlen, "\x04%t\x05", "PrefixWarning");
    else if (StrEqual(prefix, "PrefixSwapSuccess"))
        Format(out, maxlen, "\x04%t\x05", "PrefixSwapSuccess");
    else if (StrEqual(prefix, "PrefixSwapReject"))
        Format(out, maxlen, "\x04%t\x05", "PrefixSwapReject");
    else
        Format(out, maxlen, "%s", prefix);
}

// ============================================================================
// Translation output helpers
// ============================================================================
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

void TChatSS(int client, const char[] prefix, const char[] phrase, const char[] s1, const char[] s2)
{
    char body[300];
    char line[340];
    char pfx[64];
    SetGlobalTransTarget(client);
    BuildPrefix(prefix, pfx, sizeof(pfx));
    Format(body, sizeof(body), "%t", phrase, s1, s2);
    Format(line, sizeof(line), "%s%s", pfx, body);
    CPrintToChat(client, "%s", line);
}

void TChatAllSS(const char[] prefix, const char[] phrase, const char[] s1, const char[] s2)
{
    char body[300];
    char line[340];
    char pfx[64];
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i))
            continue;

        SetGlobalTransTarget(i);
        BuildPrefix(prefix, pfx, sizeof(pfx));
        Format(body, sizeof(body), "%t", phrase, s1, s2);
        Format(line, sizeof(line), "%s%s", pfx, body);
        CPrintToChat(i, "%s", line);
    }
}

void TMenuTitle(Menu menu, int client, const char[] phrase, any a1 = 0)
{
    char buffer[256];
    SetGlobalTransTarget(client);
    Format(buffer, sizeof(buffer), "%t", phrase, a1);
    menu.SetTitle("%s", buffer);
}

void TMenuAddItem(Menu menu, int client, const char[] info, const char[] phrase, any a1 = 0)
{
    char buffer[128];
    SetGlobalTransTarget(client);
    Format(buffer, sizeof(buffer), "%t", phrase, a1);
    menu.AddItem(info, buffer);
}
