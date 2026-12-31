/*
 * Copyright (C) 2026 l4d2_fix_multiplayer_bugs contributors
 * SPDX-License-Identifier: GPL-3.0-or-later
 * This file contains code derived from several third-party plugins.
 * See THIRD_PARTY_NOTICES.md for attribution and license status.
 */
// ====================================================================================================
// Plugin name: All_round_team_manager (faction management)
// Plugin version: 1.0.21
// Feature modules overview:
//   1. Faction player count control — survivor/infected limits, server total player limit, automatic cvar sync
//   2. Player command system — sm_away / sm_join / sm_join2 / sm_join3, sm_timer
//   3. Bot spawning management — integrated from bots: dynamically adjust the Bot count, create/revive/kick Bots
//   4. Equipment assignment system — integrated from bots: assign weapons by per-slot configuration or by average equipment quality, and intercept the game's default GiveDefaultItems
//   5. Returning player faction retention and restoration — record player factions on map change/chapter end and restore them automatically in the next chapter (supports SteamID/IP matching)
//        Master switch: All_round_auto_faction_enable (0=disable the entire automatic faction handling and leave it fully to the game itself)
//        Recording method: All_round_old_player_match_mode (1=SteamID | 2=IP | 0=disable recording)
//        Handling timeout: All_round_old_process_check_time (seconds, default 120; returning player handling ends once it elapses)
//        Restriction release: All_round_old_process_calm_time (seconds, default 45; when reached, unlock team changes / idle / leaving the safe area;
//                  if survivors have already left the safe area / the start is not a valid safe area, unlock immediately without waiting for this time)
//        Handling rules:
//          [Chapter end] the engine restores on its own from the previous chapter's transition info; the plugin does not actively change factions and only verifies the result;
//                  survivors/idlers keep their original character and Bot; idlers are idled automatically by the plugin once they enter the survivor team
//          [Map change] the engine restores nothing; the plugin forces them to spectator and then rebuilds them per the recorded faction
//   6. Automatic new player faction assignment — All_round_automatic_faction: 0=no assignment 1=survivor priority 2=infected priority 3=balanced
//   7. Initial spectator view on first join — players first placed in spectator get a one-shot ROAMING view per the intro sequence:
//        living survivors exist→follow the target; no living survivors→clear the engine's forced observer mode, then teleport to the survivor spawn point;
//        ordinary idle (2→1) does not trigger it
//   8. AFK auto-move to spectator — standalone cvar All_round_director_afk_timeout, locks director_afk_timeout
//   9. AFK auto-kick — integrated from l4d2_kick_afk_player: non-idle players are kicked on inactivity timeout (admins immune/admins included)
//  10. jointeam engine interception — takes over jointeam 2 via CTerrorPlayer::ClientCommand, and uniformly handles restoration blocking, player caps, free Bots and mark rotation
//  11. Diagnostic commands — sm_collstate (always outputs) / sm_afk_state (controlled by All_round_debug_log)
//
// Extracted from: bots (survivor bot management and equipment giving), l4d2_kick_afk_player (kick idle players)
// Recommended companion: control_zombies (or All_round_control_zombies) (unlocks versus gameplay in campaign mode; if that plugin is not loaded, be sure to keep the infected player count at 0 in non-versus modes, otherwise the server will crash as soon as any player plays as infected!!)
// ====================================================================================================
#pragma semicolon 1          // Force every statement to end with a semicolon to avoid syntax ambiguity
#pragma newdecls required    // Force new-style declarations (e.g. int x instead of decl x)

#include <sourcemod>
#include <colors>      // SourceMod core API
#include <sdktools>       // SDKTools extension, providing SDKCall, GameData, memory operations, etc.
#include <left4dhooks>    // Left 4 Dead 2 specific extension, providing idle/takeover and other natives
#include <dhooks>         // DHooks extension, providing DynamicDetour and MRESReturn and other dynamic hook features
// Optional dependency: the allow-once interface of [L4D2] Block Auto Idle.
// Its .inc is not included in the source, to avoid a hard compile-time dependency;
// when the plugin is not installed, AskPluginLoad2 marks it optional and call sites skip it.
native void BlockAutoIdle_AllowOnce(int client);

// ==================== Plugin info ====================
#define PLUGIN_NAME              "All_round_team_manager"
#define PLUGIN_AUTHOR            "DeepSeek | Easy | DDRKhat, Marcus101RR, Merudo, Lux, Shadowysn, sorallll | 豆瓣酱な"
#define PLUGIN_DESCRIPTION       "All-Round Team Manager"
#define PLUGIN_VERSION           "1.0.21"
#define PLUGIN_URL               ""

// ==================== Constant definitions ====================
#define GAMEDATA                 "All_round_team_manager"    // gamedata file name (corresponds to addons/sourcemod/gamedata/All_round_team_manager.txt)
#define CVAR_FLAGS               FCVAR_NOTIFY                // Notify all players when the ConVar changes
#define TEAM_SURVIVOR            2                           // Survivor team number
#define TEAM_INFECTED            3                           // Infected team number
#define TEAM_SPECTATOR           1                           // Spectator team number
#define TEAM_UNASSIGNED          0                           // Unassigned team number (engine initial state)
#define TEAM_IDLE                4                           // Idler faction (idle players attached to a survivor Bot)
#define GOAWAY_RETRY_INTERVAL    0.5                         // Idle command: retry interval while waiting for the player to land on the survivor team (seconds)
#define GOAWAY_MAX_RETRY         20                          // Idle command: maximum retry count (0.5 × 20 = 10 seconds)
#define NEW_ASSIGN_HINT_DURATION 10                          // New player assignment phase: duration of the chat/black-background "searching for a survivor Bot" hint (seconds)
#define NEW_ASSIGN_FIRST_DELAY   1.0                         // New player assignment: no survivor at all on the field when SpawnCheck runs → once a free Bot is found, wait 1 second before attaching
#define OBSERVER_MODE_IN_EYE     4                           // OBS_MODE_IN_EYE (first-person observer)
#define OBSERVER_MODE_CHASE      5                           // OBS_MODE_CHASE (chase observer)
#define OBSERVER_MODE_ROAMING    6                           // OBS_MODE_ROAMING (free-fly view)

// ==================== "Sleep" mechanism during Bot restore ====================
// While the engine is restoring its own batch of Bots from the transition info (PrepRestoreBots() is true),
// every plugin flow that "needs a Bot to continue" must pause: at this point there are still no Bots belonging to the returning players,
// continuing would only spin or falsely report an "assignment failure".
// So these flows "sleep" while the gate is closed, accumulated by actual wait time; once the cap is exceeded they are forcibly let through.
#define BOT_RESTORE_SLEEP_MAX_MS 30000    // Per-player cumulative sleep cap (milliseconds): prevents a flow from being stuck forever if the engine's transition state goes wrong
#define BOT_RESTORE_SLEEP_RESET  2.0      // Leaving sleep for longer than this many seconds → treat as a new wait round and reset the cumulative sleep

// ==================== Player tag bits (shared by the returning player handling module / new player handling module) ====================
// Returning players
#define TAG_OLD_PROCESSED        (1 << 0)    // Returning player handling complete
// New players
#define TAG_TRIED_SURVIVOR       (1 << 1)    // Survivor assignment attempted
#define TAG_TRIED_INFECTED       (1 << 2)    // Infected assignment attempted
#define TAG_ASSIGNED             (1 << 3)    // Assigned successfully

// ==================== Returning player handling module: state ====================
enum
{
    OLD_PHASE_OFF = 0,    // Returning player handling module is disabled (the new player handling module works normally)
    OLD_PHASE_WAIT,       // Returning player handling in progress: check every second whether all carry the "returning player handling complete" tag, up to Cvar_OldProcessCheckTime seconds
}

// ==================== Returning player handling module: how this player was handled ====================
enum
{
    OLD_MODE_NONE = 0,
    OLD_MODE_SURVIVOR,    // Survivor: find a free Bot and [take it over automatically]
    OLD_MODE_IDLE         // Idler: map change scenario = attach to a free Bot without auto-takeover; chapter end scenario = do not control the faction, idle automatically after entering survivor
}

// Return values of EnsureFreeSurvivorBot (three states)
// The reason to distinguish "newly spawned" from "already existed" is that only a "just spawned" Bot
// needs a delay before takeover — a newly created entity needs time for engine/client sync,
// otherwise the first client to join renders a black-and-white death overlay. An existing Bot can be taken over directly.
enum
{
    BOT_ENSURE_NONE = 0,    // No usable free Bot on the field (skipped during transition restore / chapter-end returning player handling, or creation failed)
    BOT_ENSURE_EXISTING,    // A free Bot already existed (no delay needed)
    BOT_ENSURE_SPAWNED      // A Bot was actively spawned this time (needs a delay before takeover)
}

// Determine whether the player is an idler (attached to a survivor Bot)
// Idler traits: GetClientTeam=spectator + m_hObserverTarget points to a Bot + that Bot's m_humanSpectatorUserID points to the current player
// Use m_humanSpectatorUserID so that an ordinary spectator watching a Bot is not mistaken for an idler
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

// Get the player's real faction (correctly distinguishing idlers from spectators)
int GetRealFaction(int client)
{
    if (IsIdlePlayer(client))
        return TEAM_IDLE;
    return GetEffectiveFaction(client);
}
#define RESTORE_FILE "addons/sourcemod/data/All_round_team_restore.txt"    // Returning player persistence file path
#define MAX_SLOT     5                                                     // Number of weapon slots (0=primary,1=secondary/melee,2=throwable,3=medical item,4=pills)

// ==================== Global handles ====================
Handle    g_hBotsTimer;                                 // Timer handle for Bot count checks
Handle    g_hSDK_NextBotCreatePlayerBot_SurvivorBot;    // SDKCall that creates a survivor Bot

// Mutual forward calls with All_round_survivor_identity_select have been removed;
// after deleting a Bot, All_round_setleast decides whether to run sm_setleast; adding a Bot does not reorganize characters.
Handle    g_hSDK_CTerrorPlayer_RoundRespawn;         // SDKCall that respawns a player
Handle    g_hSDK_CDirector_IsInTransition;           // SDKCall that checks whether the director is in a level transition
Handle    g_hSDK_SurvivorBot_SetHumanSpectator;      // Attach a human spectator to a Bot (SurvivorBot::SetHumanSpectator)
Handle    g_hSDK_SurvivorBot_ResetHumanSpectator;    // Detach the human spectator (SurvivorBot::ResetHumanSpectator)
Handle    g_hSDK_CBasePlayer_SetObserverMode;        // Set observer mode (CBasePlayer::SetObserverMode)
Handle    g_hSDK_CBasePlayer_StartObserverMode;      // Enter spectator mode (sets FSOLID_NOT_SOLID)
Handle    g_hSDK_CBasePlayer_StopObserverMode;       // Exit observer mode (used to clear the engine's m_bForcedObserverMode forced observer state)
Handle    g_hSDK_CTerrorPlayer_TakeOverBot;          // Take over a Bot (CTerrorPlayer::TakeOverBot)

// ==================== Memory addresses ====================
Address   g_pDirector;                  // Address of the global CDirector instance
Address   g_pStatsCondition;            // Memory address that needs to be patched in the RoundRespawn function
Address   g_pSavedSurvivorBotsCount;    // Address of the Bot count saved during level transition

// ==================== Weapon assignment related ====================
ArrayList g_aMeleeScripts;    // List of melee weapon scripts available on the current map

// ==================== ConVar enum ====================
// Custom CVar enum (managed in one place for easy bulk creation and caching)
enum CvarId
{
    // ---- Core faction management ----
    Cvar_Cooldown,               // Shared command cooldown (float)
    Cvar_MaxInfected,            // Maximum number of players on the infected team (0=disable sm_join3)
    Cvar_MaxSurvivor,            // Upper limit of real players on the survivor team (jointeam/new player assignment/server slots)
    Cvar_SurvivorTarget,         // Total survivors on the field (real players + Bots); determines survivor_limit and SpawnCheck
    Cvar_MaxSpectator,           // Extra spectator count: added directly to the server's total player count
    Cvar_MaxServerPlayers,       // Upper limit on total players the server allows (0=unlimited)
    Cvar_AutoFaction,            // Assignment strategy of the new player handling module (0=none,1=survivor priority,2=infected priority,3=balanced)
    Cvar_AutoFactionEnable,      // Master switch for automatic faction handling (1=enabled; 0=join interception/returning player handling/new player assignment all do not run and are left to the game itself)
    Cvar_OldProcessCheckTime,    // Returning player handling phase: players still not connected after this many seconds are no longer waited for
    Cvar_OldProcessCalmTime,     // Returning player handling phase: after this many seconds, team changes, idle and leaving the safe area are unlocked
    Cvar_OldPlayerMatchMode,     // What is used to record a returning player's faction (1=steamId, 2=IP, 0=off)
                                 // ---- Equipment assignment ----
    Cvar_GiveType,               // Equipment assignment basis (0=none,1=per-slot settings,2=average equipment quality of survivors)
    Cvar_GiveTime,               // When to give equipment (0=on every spawn,1=only when the plugin creates/respawns)
                                 // ---- AFK auto-move to spectator ----
    Cvar_AfkTimeoutOverride,     // All_round_director_afk_timeout (0=disable the feature and release the lock)
    // ---- AFK kick system ----
    Cvar_KickAfk,                // All_round_afk_kick (0=disabled,1=admins immune,2=admins included)
    Cvar_KickAfkSwitch,          // All_round_afk_kick_switch (default switch)
    Cvar_KickPlayerTime,         // All_round_afk_player_kick_time (kick time for regular players, float)
    Cvar_KickAdminTime,          // All_round_afk_player_kick_time_admin (kick time for admins, float)

    // ---- Character reorganization ----
    Cvar_SetLeast,    // Whether to keep characters unique as far as possible when deleting survivors

    // ---- Debug ----
    Cvar_DebugLog,    // Whether to output debug logs (1=on,0=off)
    Cvar_Max          // Enum max value
}

// ==================== ConVar handles and caches ====================
ConVar    g_hCvars[Cvar_Max];    // Handles of all custom CVars
int       g_iCvars[Cvar_Max];    // Cached int values
float     g_fCvars[Cvar_Max];    // Cached float values

// ---- Engine CVars (obtained via FindConVar, not part of the enum)----
ConVar    g_cSurLimit;             // The game's native survivor_limit, forcibly synced to the effective survivor target (the larger of number_of_players and target)
ConVar    g_cAfkTimeout;           // director_afk_timeout cvar handle
ConVar    sv_maxplayers;           // Engine CVar: maximum server player count
ConVar    sv_visiblemaxplayers;    // Engine CVar: visible maximum server player count

// ==================== Unload restore: original CVar state ====================
int       g_iSurLimitOriginalFlags;          // Original Flags of survivor_limit
int       g_iSurLimitOriginalValue;          // Original value of survivor_limit
bool      g_bSurLimitBoundsSet;              // Whether the survivor_limit upper bound has been set
int       g_iAfkTimeoutOriginal;             // Original value of director_afk_timeout
int       g_iAfkTimeoutOriginalFlags;        // Original Flags of director_afk_timeout (restored on unload)
bool      g_bAfkTimeoutFound;                // Whether director_afk_timeout has been found
bool      g_bAfkTimeoutValueSaved;           // Whether the original value has been recorded (recorded only once, to avoid treating a value written by this plugin as the "original value")
int       g_iSvMaxPlayersOriginal;           // Original value of sv_maxplayers
bool      g_bSvMaxPlayersFound;              // Whether sv_maxplayers has been found
int       g_iSvVisibleMaxPlayersOriginal;    // Original value of sv_visiblemaxplayers
bool      g_bSvVisibleMaxPlayersFound;       // Whether sv_visiblemaxplayers has been found

// ==================== Global variables ====================
int       RestartScenarioTimer;              // Offset of RestartScenarioTimer in CDirector, used to detect the finale
int       g_iServerNowPlayers;               // Currently configured total server player count (used to sync engine CVars)
int       m_hWeaponHandle;                   // Weapon handle offset (m_knockdownTimer + 100)
int       m_iRestoreAmmo;                    // Restore ammo offset
int       m_restoreWeaponID;                 // Restore weapon ID offset
int       m_hHiddenWeapon;                   // Hidden weapon offset
float     g_fNextCmdTime[MAXPLAYERS + 1];    // Timestamp when each client may next execute a command
bool      g_bLateLoad;                       // Whether this is a late load (plugin loaded while the map is already running)
bool      g_bRoundStart;                     // Whether a round is currently in progress
bool      g_bLockInfectedCvar;               // Deadlock flag preventing recursive callbacks while correcting infected CVars
bool      g_bLockSurvivorCvar;               // Deadlock flag preventing recursive callbacks while correcting survivor CVars
bool      g_bAutoTeamChange[MAXPLAYERS + 1];    // Marks automatic team changes to prevent recursive processing in Event_PlayerTeam
bool      g_bBlockedOnce[MAXPLAYERS + 1];       // Records whether the player's automatic faction assignment has already been intercepted
bool      g_bDeferAssign[MAXPLAYERS + 1];       // New players joining during the returning-player handling phase: defer faction assignment
bool      g_bInitialSpectatorFlow[MAXPLAYERS + 1]; // First time this join is placed on spectator team 1: set the initial view; cleared once the player enters survivor/infected; ordinary idle does not use this flag
bool      g_bInitialSpectatorPending[MAXPLAYERS + 1]; // Initial-join spectator: queued to wait for the intro unlock / run the one-shot initial view on the next frame
bool      g_bClientFullyConnected[MAXPLAYERS + 1]; // This connection has received player_connect_full (the engine has completed its intro lock/unlock decision at this point)
bool      g_bInitialUnlockHookReady;            // Whether the CBasePlayer::UnlockPlayer Post hook is available (sets the initial spectator view after the intro unfreezes the player)
bool      g_bStartupBotsHandled;                // Whether this map has completed "bootstrap Bots when the map starts with no survivors" (at most once per map)
bool      g_bClientDisconnecting[MAXPLAYERS + 1];  // Disconnecting: after OnClientDisconnect the engine may still fire ChangeTeam(0), so it must not be handled as a new player
Handle    g_hHintTimer[MAXPLAYERS + 1];         // Repeated spectator hint timer (independent per client)
int       g_iHintCounter[MAXPLAYERS + 1];       // Hint counter (stops once the limit is reached)

// ==================== Map change faction retention system ====================
StringMap g_hOldPlayerTeams;                      // Returning player records: SteamID -> previous chapter's faction (maintained throughout the session)
int       g_iTags[MAXPLAYERS + 1];                // Player tag bits (TAG_* combinations), shared by the returning player/new player handling modules
bool      g_bIsOldPlayer[MAXPLAYERS + 1];         // Whether this player is a returning player recorded in the previous chapter
int       g_iOldMode[MAXPLAYERS + 1];             // Returning player handling mode (see the OLD_MODE_* enum)
int       g_iOldRecordedTeam[MAXPLAYERS + 1];     // Faction recorded for the returning player in the previous chapter (0=unknown)
bool      g_bOldPlayerPending[MAXPLAYERS + 1];    // Returning player handling has taken over but has not completed yet (waiting for join / ChangeTeam(0) / check timer retry)
int       g_iOldPendingTicks[MAXPLAYERS + 1];     // Seconds waited in this round while pending (once it reaches 2, the check timer tries handling again)
bool      g_bOldSearching[MAXPLAYERS + 1];        // Returning player handling: currently searching for a free Bot (driven per frame by OnGameFrame)
bool      g_bOldPhaseCountdownStarted;              // Counting starts only after at least one player has finished connecting
float     g_fLastOldSearchHint[MAXPLAYERS + 1];     // Last refresh time of the search hint (SearchingBot) (shared by returning/new players)
float     g_fNewSearchHintUntil[MAXPLAYERS + 1];    // Until when the new player assignment hint lasts
// ---- New player handling module ----
bool      g_bNewNoSurvivor[MAXPLAYERS + 1];    // No survivor at all on the field when SpawnCheck runs (the first player to join)
bool      g_bIsCampaignTransition;                    // One-shot flag: this map ended with a chapter end (set by OnSavingEntities / FinalizePlayerTables, cleared after OnMapStart consumes it)
char      g_sCachedIdentifier[MAXPLAYERS + 1][64];    // Cache SteamID/IP to avoid accessing engine clients while the map is closing
int       g_iCachedFaction[MAXPLAYERS + 1];           // Cached faction (including idle 4; refreshed in the safe phase; values recorded when events fire may still be the pre-change faction)
bool      g_bCachedValid[MAXPLAYERS + 1];             // Whether the cache is valid

StringMap g_hCoopPlayers;              // Chapter end scenario: player table captured in L4D2_OnSavingEntities
StringMap g_hUnifyPlayers;             // Before the map closes: the last captured player table
StringMap g_hVoteIdleSnapshot;         // Idler snapshot before a vote or engine map change

bool      g_bUnifyFinalized;           // Whether this map's player table has already been merged/persisted
bool      g_bMapTransition;            // Flags whether a map switch is in progress (between OnMapEnd and OnMapStart), to distinguish passive disconnects from active ones
bool      g_bRestoreSkipSpawnCheck;    // This map's scenario flag: true=chapter end, false=map change; used by IsCampaignScenario() (not the global SpawnCheck switch)

// ---- Start safe area detection ----
// Whether the start is valid is determined directly from NavArea spawn attributes, and a teleport target is cached:
//   - prefer a start safe area carrying PLAYER_START + CHECKPOINT as the teleport target;
//   - if the map has no such combination, fall back to a SPAWN_CHECKPOINT start area confirmed at spawn;
//   - invalid start / missing Nav natives / wait timeout → lift returning-player restrictions immediately and let players through.
bool      g_bStartAreaUnsafe;          // This map's start point was judged to have "no safe area", so leaving is no longer blocked
int       g_iStartAreaNavState;        // Nav precheck: 0=undetermined 1=valid start 2=invalid start
Address   g_hStartSafeNavArea;         // Validated start safe NavArea used as the teleport target
float     g_fStartAreaNavMapStart;     // Nav precheck: timestamp at OnMapStart
float     g_fStartAreaNavFirstAlive;   // Nav precheck: first time a living survivor was seen
float     g_fNextStartAreaNavCheck;    // Nav precheck: next allowed check time (throttle)
bool      g_bStartAreaGlobalNavChecked; // Nav precheck: whether the whole map has been scanned
bool      g_bStartAreaGlobalNavFound;   // Nav precheck: whether the map has a PLAYER_START+CHECKPOINT start area
bool      g_bHasAnySurvivorLeftSafeArea; // Per-frame cached state of L4D_HasAnySurvivorLeftSafeArea()
bool      g_bSafeAreaStateReady;         // Whether state sampling has completed on the first frame / after a map change (avoids false hints at load time)

// ---- Returning player handling module state machine ----
int       g_iOldPhaseState;                       // OLD_PHASE_OFF / OLD_PHASE_WAIT
Handle    g_hOldPhaseTimer;                       // Per-second check timer
int       g_iOldPhaseTicks;                       // How many seconds the check has been running (limit = Cvar_OldProcessCheckTime)
int       g_iOldPlayerTotal;                      // Total returning players in this map's record table (for logs only)
bool      g_bOldPhaseSeen;                        // Whether a returning player has joined on this map yet (distinguishes "server start" from "everyone left")
bool      g_bOldPhaseCalm;                        // Whether returning-player restrictions were released (calm_time reached / survivors left safe area / start has no safe area)
bool      g_bOldPhaseDone;                        // Whether returning player handling has finished on this map (players joining after that always go through the new player handling module)
bool      g_bNeedGoAway[MAXPLAYERS + 1];          // This player needs go_away_from_keyboard executed after joining survivor (idler restore)
int       g_iGoAwayRetry[MAXPLAYERS + 1];         // Retry count while waiting for the player to land on the survivor team to run the idle command
int       g_iPendingBot[MAXPLAYERS + 1];          // Bot already locked and waiting for delayed takeover (new players 1 second / returning players next frame; 0=none)
float     g_fLastBotSpawnTime[MAXPLAYERS + 1];    // Throttle timestamp for actively spawning a Bot during the search flow
float     g_fBotSleepTotal[MAXPLAYERS + 1];       // Bot restore: this player's cumulative sleep seconds (see ShouldDeferForBotRestore)
float     g_fBotSleepLast[MAXPLAYERS + 1];        // Bot restore: the last time this player was asleep (used to tell whether it is the same wait round)
bool      g_bCommandsDisabled;                    // Whether the returning-player restriction period disables sm_away/sm_join/sm_join2/sm_join3 and go_away_from_keyboard
bool      g_bSpawnCheckLocked;                     // Delay SpawnCheck for 1 second after the returning player phase ends
Handle    g_hSpawnCheckUnlockTimer;                // Unlock timer for that delay
bool      g_bInSpawnTime;                         // Whether the plugin is currently creating a Bot/respawning a player
bool      g_bGoAwayInProgress;                    // GoAwayFromKeyboard is in progress (used to let the engine's default item grant through)
bool      g_bForcingGoAway[MAXPLAYERS + 1];       // The plugin is actively running go_away_from_keyboard for this player (lets it pass two interception points)
bool      g_bHasGoAwayNative;                     // Whether Left4DHooks provides the L4D_GoAwayFromKeyboard native
bool      g_bPluginShuttingDown;                  // The plugin is shutting down; timer callbacks should return immediately

// Check whether any survivor (real player or Bot) is already on the field, used for returning player survivor/idler restore
bool      HasAnySurvivor()
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && GetClientTeam(i) == TEAM_SURVIVOR)
            return true;
    }
    return false;
}

// ==================== AFK auto-move to spectator ====================
bool   g_bLockingAfkTimeout;                   // Lock flag preventing recursion in director_afk_timeout callbacks
float  g_fLastActiveTime[MAXPLAYERS + 1];      // Last activity timestamp for each player
bool   g_bWasDead[MAXPLAYERS + 1];             // Whether the player was a "dead survivor" in the previous second (used to detect the respawn instant)
bool   g_bAfkAtDeath[MAXPLAYERS + 1];          // Cumulative inactivity during death already exceeded the threshold → should become idle on respawn (the elapsed value is reset by the view switch at the respawn instant, so the flag is set in advance while dead)
Handle g_hAfkCheckTimer;                       // Repeating AFK check timer

// ==================== AFK kick system (integrated from l4d2_kick_afk_player)====================
bool   g_bKickAfkTimerEnabled;                     // Whether the automatic kick timer is enabled
bool   g_bKickAfkInit;                             // Whether initialization has been done (prevents OnConfigsExecuted from running twice)
int    g_iKickLookOnPlayer[MAXPLAYERS + 1];        // Consecutive "no action" seconds for a player: any action resets it to zero
Handle g_hKickAfkTimer;                            // Inactivity kick check timer (global, once per second)
bool   g_bAfkNoticeSent[MAXPLAYERS + 1];           // Whether the "about to be kicked" warning has already been announced for this idle period
bool   g_bAfkNoticeSpectator[MAXPLAYERS + 1];      // Whether the player was on the spectator team when the warning was announced
float  g_fAfkHintSuppressUntil[MAXPLAYERS + 1];    // Do not refresh the countdown hint before this time (the player just acted)

// ==================== jointeam engine hook ====================
StringMap g_hJoinMarks[MAXPLAYERS + 1]; // Per-player attach mark counts for each survivor Bot
Handle g_hDHClientCommand;       // Engine-level detour for CTerrorPlayer::ClientCommand
bool   g_bJoinTeamHookReady;     // Whether the engine hook has been created
bool   g_bWindowsServer;         // Whether the server is Windows (read from gamedata OS)

#define JOIN_TEAM_VTABLE_WINDOWS 396
#define CCOMMAND_ARG0_OFFSET     0x408

// ==================== Weapon assignment enum structs ====================
// Weapon slot configuration: the CVar of each slot, the allowed weapon count, and the list of allowed weapon indices
enum struct Weapon
{
    ConVar Flags;
    int    Count;
    int    Allowed[20];
}
Weapon g_eWeapon[MAX_SLOT];

// ==================== Constant arrays ====================

static const char g_sWeaponName[MAX_SLOT][][] = {
    {//              slot 0(primary weapon)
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
    { // slot 1(secondary weapon)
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
    { //           slot 2(throwable)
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
    { //              slot 3(medical item)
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
    { //              slot 4(pills)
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

// ==================== Plugin info structure ====================
public Plugin myinfo =
{
    name        = PLUGIN_NAME,
    author      = PLUGIN_AUTHOR,
    description = PLUGIN_DESCRIPTION,
    version     = PLUGIN_VERSION,
    url         = PLUGIN_URL
};

// ==================== Standard callbacks ====================

/**
 * Called when the plugin is loaded
 * @param late Whether this is a late load (plugin loaded after the map has already started)
 */
public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int err_max)
{
    g_bLateLoad = late;

    // [L4D2] Block Auto Idle is an optional dependency: this plugin loads normally when it is not installed.
    MarkNativeAsOptional("BlockAutoIdle_AllowOnce");

    // Register the plugin library identifier so other plugins can detect whether this plugin is loaded
    RegPluginLibrary("all_round_team_manager");

    return APLRes_Success;
}

/**
 * Called when the plugin starts
 * Loads gamedata, registers ConVars, binds game events and registers chat commands
 */
public void OnPluginStart()
{
    PrintToServer("[All_round_team_manager] Loading v%s (%s)",
                  PLUGIN_VERSION, g_bLateLoad ? "late load/reload" : "server startup load");

    // Remove the returning-player persistence file (if present) whenever the plugin loads (OnPluginStart).
    // Purpose: prevent a leftover record from the previous server lifecycle after a crash/restart from being treated
    // as the current round's returning players, which would make the first connecting player wait in vain.
    // Notes:
    //   - Normal chapter/map transitions do not re-run OnPluginStart; the file is still
    //     LoadOldPlayersFromFile() reads and deletes it, so returning-player restoration within the same lifecycle is unaffected;
    //   - a normal hot reload happens while a map is already running, when there is no cross-map persistence data to restore;
    //     therefore OnPluginStart always clears it, whether this is a server-start load or a late load/reload.
    if (FileExists(RESTORE_FILE))
    {
        if (DeleteFile(RESTORE_FILE))
            PrintToServer("[All_round_team_manager] Plugin load (%s): removed returning-player persistence file %s",
                          g_bLateLoad ? "late load/reload" : "server start load", RESTORE_FILE);
        else
            LogError("[All_round_team_manager] Plugin load (%s): failed to delete returning-player persistence file %s",
                     g_bLateLoad ? "late load/reload" : "server start load", RESTORE_FILE);
    }

    LoadTranslations("All_round_team_manager.phrases");

    InitData();    // Initialization: read gamedata, set up SDKCalls and memory patches
    for (int i = 0; i <= MaxClients; i++)
        g_hJoinMarks[i] = new StringMap();

    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && !IsFakeClient(i))
            SetupJoinTeamDetour(i);
    }
    g_aMeleeScripts = new ArrayList(ByteCountToCells(64));

    // Get the game's native survivor_limit and modify its properties
    g_cSurLimit              = FindConVar("survivor_limit");

    g_iSurLimitOriginalValue = g_cSurLimit.IntValue;                      // Save the original value and restore it on unload
    g_iSurLimitOriginalFlags = g_cSurLimit.Flags;                         // Save the original Flags and restore them on unload
    g_cSurLimit.Flags &= ~FCVAR_NOTIFY;                                   // Remove the NOTIFY flag so the game does not broadcast the change itself
    g_cSurLimit.SetBounds(ConVarBound_Upper, true, float(MaxClients));    // Relax the upper bound to the server's maximum player count
    g_bSurLimitBoundsSet = true;                                          // Mark that the bound was set, remove it on unload

    // Create all custom CVars and initialize the cache
    CreateConVars();

    // The chapter flag is a one-shot handoff variable between "the previous map ended" and "the next map starts".
    // When the plugin is reloaded mid-game OnMapStart does not run again; unless it is cleared, the true left by the last OnSavingEntities /
    // FinalizePlayerTables lingers and the first map change after the reload is misjudged as a chapter end scenario.
    g_bIsCampaignTransition  = false;
    g_bRestoreSkipSpawnCheck = false;


    AddCommandListener(Command_ChangeLevel, "changelevel");
    AddCommandListener(Command_ChangeLevel, "changelevel2");
    // jointeam is handled by the engine-level CTerrorPlayer::ClientCommand detour (see SetupJoinTeamDetour)

    // Bind the ConVar change callbacks
    g_cSurLimit.AddChangeHook(OnSurvivorLimitChanged);    // Watch for external changes to survivor_limit
    // Weapon-assignment ConVar change callbacks
    for (int i = 0; i < MAX_SLOT; i++)
        g_eWeapon[i].Flags.AddChangeHook(CvarChanged_Weapon);

    // Register chat commands
    RegConsoleCmd("sm_away", Cmd_Away, "Switch to spectator");
    RegConsoleCmd("sm_join", Cmd_JoinAuto, "Automatically assign a faction (survivor priority; infected priority when all survivor Bots are dead and the infected team has free slots)");
    RegConsoleCmd("sm_join2", Cmd_Join2, "Join the survivors");
    RegConsoleCmd("sm_join3", Cmd_Join3, "Join the infected");

    // Bind game events
    // Note: do not hook round_end.
    //   round_end fires for every end reason, including team wipe, mission failure and chapter completion,
    //   so it cannot tell "chapter completed" from "restarting the same map"; using it as the chapter signal would misjudge a wipe as a completion.
    //   Chapter detection is delegated to L4D2_OnSavingEntities (fired when the map is complete and entities are about to be saved).
    HookEvent("round_start", Event_RoundStart, EventHookMode_PostNoCopy);    // Round start
    HookEvent("player_spawn", Event_PlayerSpawn);                            // Player/Bot spawn
    HookEvent("player_death", Event_PlayerDeath);                            // Player death
    HookEvent("player_team", Event_PlayerTeam);                              // Player switches team
    HookEvent("player_connect_full", Event_PlayerConnectFull);               // Player fully connected (the engine performs the intro lock at this stage)

    // Other events and player input listeners
    HookEvent("finale_vehicle_leaving", Event_FinaleVehicleLeaving);    // Finale vehicle leaves
    AddCommandListener(OnPlayerSay, "say");                             // Player public chat (AFK activity detection)
    AddCommandListener(OnPlayerSay, "say_team");                        // Player team chat (AFK activity detection)
    AddCommandListener(OnPlayerRadioUsed, "speak");                     // Player voice wheel selection (triggered by the speak command in L4D2)
    AddCommandListener(OnPlayerRadioUsed, "vocalize");                  // Player vocalize command (compatible with the vocalize command)

    // Auto-generate the config file: cfg/sourcemod
    AutoExecConfig(true, "All_round_team_manager");

    // Initialize the returning player record table
    g_hOldPlayerTeams  = new StringMap();

    // Check whether Left4DHooks provides the L4D_GoAwayFromKeyboard native.
    // That native SDKCalls the game function directly and is the only reliable way to bypass
    // command listeners from third-party plugins such as l4d2_no_away / All_round_go_away when restoring idle players.
    g_bHasGoAwayNative = (GetFeatureStatus(FeatureType_Native, "L4D_GoAwayFromKeyboard") == FeatureStatus_Available);
    if (!g_bHasGoAwayNative)
        PrintToServer("[All_round_team_manager] Warning: the current Left4DHooks is missing the L4D_GoAwayFromKeyboard native; restoring idle returning players will fall back to the command path and may be blocked by command listeners from other plugins.");

    // AFK auto-move to spectator: handle acquisition and locking for director_afk_timeout
    // Must come after CreateConVars() (which calls UpdateCvars to build the cache);
    // otherwise g_iCvars[Cvar_AfkTimeoutOverride] is still 0 and the first sync here does not take effect.
    EnsureAfkTimeoutConVar();
    HandleAfkOverrideChanged();

    g_hAfkCheckTimer = CreateTimer(1.0, Timer_AfkCheck, _, TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
    KickAfk_EnsureTimer();

    RegConsoleCmd("sm_timer", Cmd_KickAfkSwitch, "Enable or disable automatic idle-player kicks (admin)");
    RegConsoleCmd("sm_afk_state", Cmd_AfkState, "Diagnostic: print each player's AFK state (used by the post-respawn auto-idle check)");
    RegConsoleCmd("sm_collstate", Cmd_CollState, "Diagnostic: print each player's collision state (ghost entity checks)");

    // sm commands disabled during the returning-player handling phase
    AddCommandListener(OnBlockSmCommand, "sm_away");
    AddCommandListener(OnBlockSmCommand, "sm_join");
    AddCommandListener(OnBlockSmCommand, "sm_join2");
    AddCommandListener(OnBlockSmCommand, "sm_join3");
    AddCommandListener(OnBlockSmCommand, "go_away_from_keyboard");

    HookEvent("player_disconnect", Event_KickAfkPlayerDisconnect);
    HookEvent("round_end", Event_KickAfkRoundEnd);

    // On a late load, check whether a round is already in progress (by checking the finale timer)
    // Also initialize the last-active time of players already online so AFK detection starts accurately when the plugin loads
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

    // On plugin load mark every online player as already intercepted so the first team change of existing players is not blocked when the plugin is (un)loaded
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i))
            g_bBlockedOnce[i] = true;
    }
}

/**
 * Called when the plugin is unloaded
 * Memory patches must be restored, otherwise the game process stays modified
 */
public void OnPluginEnd()
{
    // Mark that the plugin is unloading; every timer callback must exit immediately so no handle is touched during cleanup
    g_bPluginShuttingDown = true;
    // End the returning-player handling phase and clear all player tags (leave no handling state behind on plugin unload)
    g_iOldPhaseState      = OLD_PHASE_OFF;
    ClearAllPlayerTags();

    // Command listeners are removed automatically by SourceMod when the plugin unloads.
    // Do not call RemoveCommandListener manually here: jointeam is handled by
    // the CTerrorPlayer::ClientCommand DHook, and no command listener was registered,
    // so manual removal would throw "No matching callback was registered".

    // ========== 1. Restore memory patches ==========
    StatsConditionPatch(false);

    // ========== 2. Clean up all timers ==========
    // delete automatically sets the variable to null and is a no-op for variables that are already null
    // For timers stopped inside their callback via "set null + return Plugin_Stop", the variable is already null at this point
    delete g_hBotsTimer;
    delete g_hOldPhaseTimer;
    delete g_hSpawnCheckUnlockTimer;
    g_hSpawnCheckUnlockTimer = null;
    g_bSpawnCheckLocked      = false;
    delete g_hAfkCheckTimer;
    delete g_hKickAfkTimer;    // Inactivity kick check timer

    for (int i = 1; i <= MaxClients; i++)
    {
        delete g_hHintTimer[i];
        g_bOldSearching[i] = false;
    }

    // ========== 3. Release the director_afk_timeout lock and restore the original value ==========
    if (g_bAfkTimeoutFound && g_cAfkTimeout != null)
    {
        UnhookConVarChange(g_cAfkTimeout, OnAfkTimeoutChanged);
        if (g_bAfkTimeoutValueSaved)
        {
            g_bLockingAfkTimeout = true;
            g_cAfkTimeout.SetInt(g_iAfkTimeoutOriginal);
            g_bLockingAfkTimeout = false;
        }

        // Restore the original Flags (put back the FCVAR_NOTIFY removed in EnsureAfkTimeoutConVar).
        // Must come after SetInt: restoring the flag first would make the write above broadcast another notice.
        g_cAfkTimeout.Flags = g_iAfkTimeoutOriginalFlags;
    }

    // ========== 4. Restore the original survivor_limit state ==========
    if (g_cSurLimit != null)
    {
        g_cSurLimit.Flags    = g_iSurLimitOriginalFlags;
        g_cSurLimit.IntValue = g_iSurLimitOriginalValue;
        if (g_bSurLimitBoundsSet)
            g_cSurLimit.SetBounds(ConVarBound_Upper, false, 0.0);
    }

    // ========== 5. Restore sv_maxplayers and sv_visiblemaxplayers ==========
    if (g_bSvMaxPlayersFound && sv_maxplayers != null)
        sv_maxplayers.SetInt(g_iSvMaxPlayersOriginal);
    if (g_bSvVisibleMaxPlayersFound && sv_visiblemaxplayers != null)
        sv_visiblemaxplayers.SetInt(g_iSvVisibleMaxPlayersOriginal);

    // ========== 6. Clean up data structures ==========
    delete g_hOldPlayerTeams;
    delete g_aMeleeScripts;
}

/**
 * Obtain the director_afk_timeout handle and attach the change hook (idempotent, safe to call repeatedly)
 *
 * It is factored out because it can only take effect "after" two conditions are met:
 *   1) this plugin's CVar cache has been built (CreateConVars -> UpdateCvars),
 *      otherwise applying the lock value here reads an empty cache;
 *   2) the server/game has already created director_afk_timeout.
 * The handle is fetched only once and the original value recorded only once — otherwise a later call would store
 * the lock value this plugin wrote as the "original value", and unload restoration would restore the lock value.
 *
 * [Why FCVAR_NOTIFY is stripped here]
 *   director_afk_timeout is a game-provided ConVar and carries the FCVAR_NOTIFY flag,
 *   so the engine broadcasts "server 'director_afk_timeout' changed to X" in chat whenever its value changes.
 *   This plugin locks it to 0 on load and restores the original value on unload, so without stripping the flag every load and unload would spam notices.
 *   This matches the handling of survivor_limit below (g_cSurLimit.Flags &= ~FCVAR_NOTIFY).
 *   The flag stays stripped for the whole plugin lifetime and is restored in OnPluginEnd on unload.
 */
void EnsureAfkTimeoutConVar()
{
    if (g_bAfkTimeoutFound)
        return;

    g_cAfkTimeout = FindConVar("director_afk_timeout");
    if (g_cAfkTimeout == null)
        return;    // Not created yet: retry in the next OnConfigsExecuted

    HookConVarChange(g_cAfkTimeout, OnAfkTimeoutChanged);
    g_bAfkTimeoutFound         = true;
    g_iAfkTimeoutOriginal      = g_cAfkTimeout.IntValue;    // Save the original value and restore it on unload
    g_bAfkTimeoutValueSaved    = true;

    // Save the original Flags and strip NOTIFY so the engine does not broadcast a change notice when this plugin writes the value
    g_iAfkTimeoutOriginalFlags = g_cAfkTimeout.Flags;
    g_cAfkTimeout.Flags &= ~FCVAR_NOTIFY;
}

// ====================================================================================================
//  AFK timeout override: locking policy for director_afk_timeout
// ----------------------------------------------------------------------------------------------------
//  When All_round_director_afk_timeout >= 2: lock director_afk_timeout to 0,
//      i.e. turn off the game's stock "auto idle to spectator" entirely and let this plugin's Timer_AfkCheck handle it completely.
//      Why not write value+1: the stock timer and this plugin's timer are two independent pieces of logic; writing value+1 would only make the stock timer
//      fire 1 second after this plugin's, and the two would interfere with each other (after the stock logic moves a player to spectators, this plugin's state checks get confused).
//      Locking to 0 is an explicit "stock logic does not participate".
//      (Side note: a 1-second threshold is unreasonable anyway, hence the "only enable above 1" boundary.)
//  When All_round_director_afk_timeout == 1: do not lock the stock timer, but Timer_AfkCheck still runs with a 1-second threshold;
//      if the server configures director_afk_timeout again, the stock timer and this plugin's timer will coexist.
//  When All_round_director_afk_timeout == 0: do not write this cvar, release the lock, and shut Timer_AfkCheck down;
//      stock behavior remains unchanged.
// ====================================================================================================
#define AFK_OVERRIDE_MIN        2    // Take over only when All_round_director_afk_timeout reaches this value (>1)

// How long a player must idle before the "about to be kicked" warning is announced (seconds).
//   Independent of the kick threshold: whatever the final threshold, the warning fires once this idle time is reached.
#define AFK_NOTICE_TIME         60.0

// How long to wait after a spectator performs an action before re-sending the faction-assignment hint (seconds).
//   Purpose: a ghost of the "about to be kicked" countdown is usually still on screen at this point,
//         a hint sent immediately would be overwritten by the remaining refreshes; waiting this short time,
//         the black-background white-text box of PrintSpectatorHint can reliably cover the leftovers.
#define SPECTATOR_HINT_DELAY    0.5

// How long to suppress further refreshes of the "about to be kicked" countdown after the player acts (seconds).
//   Why this must be independent of the counter: the counter g_iKickLookOnPlayer is reset in MarkPlayerActive,
//   and MarkPlayerActive is only triggered by "capturable input" (keys / mouse movement / chat / voice).
//   If an action is not captured (for example input while spectating), the counter is not reset,
//   the countdown keeps refreshing every second and overwrites the PrintSpectatorHint re-sent 0.5 seconds later.
//   This suppression window is independent of the counter; any captured action activates it and keeps the re-sent hint from being covered.
//   The value should be greater than SPECTATOR_HINT_DELAY to leave a margin after the hint is shown.
#define AFK_HINT_SUPPRESS_GRACE 1.5

// ====================================================================================================
//  CUserCmd field offsets (used to read "this frame's real mouse movement")
//
//  Verification: disassemble WriteUsercmd(bf_write*, const CUserCmd*, const CUserCmd*) in builds 2243 and 2155.
//  That function writes every CUserCmd field into the network stream in a fixed order, including:
//      0x0056b1ec  0fbf4638   movsx eax, word ptr [esi + 0x38]     ← mousedx
//      0x0056b3cb  0fbf563a   movsx edx, word ptr [esi + 0x3a]     ← mousedy
//  These two offsets are identical in both builds (2155 is also 0x38 / 0x3A), and the remaining fields match as well:
//      0x04 command_number   0x08 tick_count    0x0C/0x10/0x14 viewangles
//      0x18 forwardmove      0x1C sidemove      0x20 upmove
//      0x24 buttons          0x28 impulse(byte) 0x2C weaponselect   0x30 weaponsubtype
//
//  Why use mousedx/mousedy directly: this is the raw mouse movement reported by the client,
//  nonzero only when the player actually moves the mouse; while the camera is taken over by the engine (death cam, spectator follow, cutscene)
//  it stays 0. OnPlayerRunCmd's angles are the "final view" and cannot distinguish active from passive movement.
// ====================================================================================================
#define USERCMD_OFF_MOUSEDX     0x38
#define USERCMD_OFF_MOUSEDY     0x3A

// Start Nav attribute validation and teleport (v1.0.19):
//   The engine's SurvivorsInSafeArea decides "in the safe area" by whether the TerrorNavArea has SPAWN_CHECKPOINT;
//   the teleport target prefers an initial safe area carrying both PLAYER_START + CHECKPOINT, avoiding a
//   NavArea with only PLAYER_START that would trigger "left the safe area" again and cause high-frequency teleports.
//   - once Nav is ready, scan the whole map once for the initial safe area;
//   - if no such combination exists, use living survivors' spawn LastKnownArea to confirm a CHECKPOINT start area;
//   - readiness wait is at most START_AREA_NAV_MAX_WAIT seconds, with no polling afterwards;
//   - invalid start / missing natives / timeout → lift restrictions immediately and let players through.
#define START_AREA_NAV_CHECK_INTERVAL 0.25
#define START_AREA_NAV_SETTLE_TIME    1.5
#define START_AREA_NAV_MAX_WAIT       3.0
#define START_AREA_NAV_Z_OFFSET       18.0

// Whether the "AFK detection taken over by this plugin" state is currently active
bool IsAfkOverrideLockActive()
{
    return (g_iCvars[Cvar_AfkTimeoutOverride] >= AFK_OVERRIDE_MIN);
}

// Handle the AFK timeout override: lock director_afk_timeout
void HandleAfkOverrideChanged()
{
    // Fetch the handle now if it has not been fetched yet (the first call happens after CVar creation but before handle acquisition)
    EnsureAfkTimeoutConVar();

    if (g_cAfkTimeout == null)
        return;

    if (IsAfkOverrideLockActive())
    {
        // Lock to 0: disable the game's stock idle handling so it does not interfere with the plugin's own timer
        if (g_cAfkTimeout.IntValue != 0)
        {
            g_bLockingAfkTimeout = true;
            g_cAfkTimeout.SetInt(0);
            g_bLockingAfkTimeout = false;
        }

        DebugLog("[AFK] director_afk_timeout is locked to 0 (stock idle handling disabled; All_round_director_afk_timeout=%d)",
                 g_iCvars[Cvar_AfkTimeoutOverride]);
    }
    // Do not modify when the takeover condition is not met; release the lock
}

/**
 * director_afk_timeout change callback
 * While takeover is active, block external changes and force the value back to 0 — fully silent, nothing is printed to chat
 * Do nothing when takeover is not active
 *
 * [Why silent] The VScript of many fun/story maps runs
 *   Convars.SetValue("director_afk_timeout", "9999") at the start of every map and area, intending to keep players who watch long cutscenes from being treated as idle.
 *   That intent matches this plugin exactly and is still achieved under the takeover; but a script sets it every time an area is entered
 *   (9 places in Melancholy 5's custom_weapon_lab_controller.nut), and a notice every time would flood chat.
 *   So it is uniformly silent: intercept and revert to 0, leaving only one debug log entry for reference.
 *   A manual change by a player also fails silently (the result is still 0, so no extra notice is needed).
 */
public void OnAfkTimeoutChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
    if (g_bLockingAfkTimeout)
        return;

    if (!IsAfkOverrideLockActive())
        return;    // Feature not taken over, do not lock

    int actualValue = g_cAfkTimeout.IntValue;

    if (actualValue != 0)
    {
        // Block the change and force the value back to the lock value 0
        g_bLockingAfkTimeout = true;
        g_cAfkTimeout.SetInt(0);
        g_bLockingAfkTimeout = false;

        // Silent exception: log one entry only when the debug switch is on, to confirm the change was really intercepted and not simply ignored
        DebugLog("[AFK] Silently intercepted a change to director_afk_timeout: %s -> 0", newValue);
    }
}

// ====================================================================================================
//  Cutscene state detection
// ----------------------------------------------------------------------------------------------------
//  The detection approach matches l4d_cutscene_nodamage.sp: during a cutscene a player's m_hViewEntity points at
//  a camera entity of the point_viewcontrol family, so "real player + survivor team + m_hViewEntity is
//  a valid non-player entity" is enough to decide that the player is in a cutscene.
//  The class name is looked up on demand here rather than maintaining a camera table in OnEntityCreated like the reference plugin:
//  the check runs once per second, and a nonzero m_hViewEntity only exists during a cutscene,
//  so the cost of the class name comparison is negligible, in exchange for not having to add two entity callbacks.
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

// Whether this player is currently in a cutscene
bool IsClientInCutscene(int client)
{
    if (!IsClientInGame(client) || IsFakeClient(client))
        return false;
    if (GetClientTeam(client) != TEAM_SURVIVOR)
        return false;

    return IsCutsceneCamera(GetEntPropEnt(client, Prop_Send, "m_hViewEntity"));
}

// Whether this player is currently controlled by a Special Infected (Hunter / Jockey / Smoker / Charger)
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
 * Whether this player's AFK timer should pause.
 * During a camera cutscene / while controlled by a Special Infected, the player cannot act normally, so it must not count as AFK.
 */
bool ShouldPauseAfkTimer(int client)
{
    return IsClientInCutscene(client) || IsClientPinnedBySpecialInfected(client);
}

/**
 * AFK check timer (runs every second)
 *   - Living players (survivor/infected/idle): moved to spectators after All_round_director_afk_timeout seconds of inactivity;
 *   - Dead survivors: continue accumulating during death; at the threshold set the g_bAfkAtDeath flag and become idle on respawn (ForceGoAway);
 *   - Timer paused during cutscenes / Special Infected control;
 *   - The feature is disabled when All_round_director_afk_timeout is 0.
 */
public Action Timer_AfkCheck(Handle timer)
{
    // The plugin is unloading, stop immediately
    if (g_bPluginShuttingDown)
        return Plugin_Stop;

    int overrideValue = g_iCvars[Cvar_AfkTimeoutOverride];
    if (overrideValue <= 0)
        return Plugin_Continue;    // Feature disabled

    float now       = GetEngineTime();
    int   threshold = overrideValue;

    // During a cutscene and while controlled by a Special Infected, the player cannot act normally, so it must not count as AFK.
    // Handled per player: push the last-active time forward by 1 second, which is equivalent to freezing the timer.
    // This way, after the cutscene ends / control is released, the remaining time is exactly what it was before, with no one-shot settlement.

    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || IsFakeClient(i))
            continue;

        // Cover survivors, infected and idle players (an idle player returns spectator from GetClientTeam, so GetEffectiveFaction is required)
        int  team   = GetClientTeam(i);
        bool isIdle = (GetEffectiveFaction(i) == TEAM_IDLE);
        if (team != TEAM_SURVIVOR && team != TEAM_INFECTED && !isIdle)
        {
            // Player is a spectator (not idle): release the AFK timer and restart it after returning to survivors
            // Prevents a player who uses an sm command to return to survivors from being moved out again immediately because the old timer was not cleared
            if (g_fLastActiveTime[i] != 0.0)
                g_fLastActiveTime[i] = 0.0;
            g_bWasDead[i]    = false;
            g_bAfkAtDeath[i] = false;    // Left the survivor team; the death-time AFK flag is released too
            continue;
        }

        if (ShouldPauseAfkTimer(i))
        {
            if (g_fLastActiveTime[i] != 0.0)
                g_fLastActiveTime[i] += 1.0;
            continue;
        }

        // Dead survivor: not moved to spectators here, but [keep accumulating] the idle time.
        //
        //   The timer must not be frozen: freezing would leave the accumulated value at the moment of death forever, never reaching the threshold,
        //   so the post-respawn auto-idle check would fail.
        //   Nor can elapsed be computed at the respawn instant: at that instant the view switches from death/spectator back to first person,
        //   OnPlayerRunCmd's "large view change = player action" check hits and resets g_fLastActiveTime.
        //   So accumulation continues normally during death and sets the g_bAfkAtDeath flag at the threshold;
        //   at respawn only that flag is consumed, without relying on the already-reset timestamp.
        //   ⚠️ Cost: the time spent waiting for rescue after death also counts as AFK; respawning past the threshold puts the player straight into idler state,
        //   and the player must press spec_next to take control back. This matches the "AFK means idle" design intent.
        if (team == TEAM_SURVIVOR && !IsPlayerAlive(i))
        {
            g_bWasDead[i] = true;    // Record "currently a dead survivor" for the respawn-instant check

            if (g_fLastActiveTime[i] != 0.0
                && (now - g_fLastActiveTime[i]) >= float(threshold)
                && !g_bAfkAtDeath[i])
            {
                g_bAfkAtDeath[i] = true;
                DebugLog("[AFK] client=%d accumulated %.1f seconds of inactivity during death (threshold %d), flagged as idle after respawn",
                         i, now - g_fLastActiveTime[i], threshold);
            }
            continue;
        }

        // ---- Handling at the instant of respawn (dead last second → alive this second) ----
        //
        //   Only consume the g_bAfkAtDeath flag already set during [death]; elapsed is not recomputed.
        //   See the death branch above for why: at the respawn instant OnPlayerRunCmd resets g_fLastActiveTime,
        //   so elapsed at this moment is not trustworthy.
        //
        //   Note: this check must come before the timeout check below, or the player is moved to spectators first.
        if (team == TEAM_SURVIVOR && g_bWasDead[i])
        {
            g_bWasDead[i] = false;

            if (g_bAfkAtDeath[i])
            {
                g_bAfkAtDeath[i] = false;
                DebugLog("[AFK] client=%d respawn hit the death-time AFK flag → going idle (elapsed was reset by the view switch at the respawn instant, so it is not used)", i);
                ForceGoAwayFromKeyboard(i);
                g_fLastActiveTime[i] = now;    // Reset so it is not judged again on the next second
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
            // Idle timeout; simulate the player using sm_away to move to spectators
            DebugLog("[AFK] client=%d no action for %.1f seconds >= threshold %d, moving to spectators automatically (faction move only; no new-player join hint sent)",
                     i, now - g_fLastActiveTime[i], threshold);
            g_bAutoTeamChange[i] = true;
            // An idler must first take over the Bot to detach it, then move to spectators
            if (isIdle)
            {
                L4D_TakeOverBot(i);
            }
            ChangeClientTeam(i, TEAM_SPECTATOR);
            // No longer show the "how new players join a faction" hint: this is an AFK auto-move to spectators, not a new player joining;
            // the hint should only appear on initial join as spectator (strategy=0) or when the player actively uses sm_away.
            g_fLastActiveTime[i] = now;
        }
    }

    return Plugin_Continue;
}

/**
 * Player input callback
 * Handles button and impulse input and updates the last activity time.
 * View rotation is not judged here: angles is the final camera angle after the camera has been taken over, so it cannot distinguish active input from camera follow-through;
 * AFK activity detection is done by DD_CTerrorPlayer_PlayerRunCommand_Pre reading CUserCmd's mousedx/mousedy.
 */
public Action OnPlayerRunCmd(int client, int &buttons, int &impulse, float vel[3], float angles[3], int &weapon)
{
    if (!IsClientInGame(client) || IsFakeClient(client))
        return Plugin_Continue;

    // Buttons and impulse (flashlight toggle, spray and other impulse commands) — input the player really pressed, reliable.
    if (buttons == 0 && impulse == 0)
        return Plugin_Continue;

    MarkPlayerActive(client);

    // Buttons during death = the player really is present → clear the "should be idle after respawn" flag.
    //   At the respawn instant IsPlayerAlive is already true, so that frame does not clear the flag,
    //   and "accumulated value over threshold at respawn → switch to idle" therefore still works.
    if (!IsPlayerAlive(client))
        g_bAfkAtDeath[client] = false;

    return Plugin_Continue;
}

// Character name to character ID (used by the jointeam 2 <character name> check)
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
//  jointeam interception at the engine level (CTerrorPlayer::ClientCommand)
//
//  Do not use AddCommandListener here:
//    Player commands are finally handled by CTerrorPlayer::ClientCommand(const CCommand &).
//    Both the unnamed and named jointeam 2 branches split inside that function, and only
//    this layer can see both "whether a character name was given" and "whether the command is just jointeam".
//
//  Do not hook CTerrorPlayer::HandleCommand_JoinTeam:
//    It is the lower-level engine JoinTeam entry, used mainly by jointeam 3 / ReplaceWithBot /
//    internal engine restoration; a player's jointeam 2 command does not pass through it.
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
            LogError("[JoinTeam] Could not obtain the function address from ClientCommand vtable[%d]", JOIN_TEAM_VTABLE_WINDOWS);
            return;
        }
    }

    g_hDHClientCommand = DHookCreateDetour(func, CallConv_THISCALL, ReturnType_Int, ThisPointer_CBaseEntity);
    if (g_hDHClientCommand == null)
    {
        LogError("[JoinTeam] DHookCreateDetour(ClientCommand) failed");
        return;
    }

    if (!g_bWindowsServer)
    {
        GameData hGd = new GameData(GAMEDATA);
        if (hGd == null)
        {
            LogError("[JoinTeam] Could not load gamedata for the ClientCommand signature");
            delete g_hDHClientCommand;
            g_hDHClientCommand = null;
            return;
        }

        if (!DHookSetFromConf(g_hDHClientCommand, hGd, SDKConf_Signature, "CTerrorPlayer::ClientCommand"))
        {
            LogError("[JoinTeam] Signature CTerrorPlayer::ClientCommand was not found");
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
        LogError("[JoinTeam] DHookEnableDetour(ClientCommand, Pre) failed");
        delete g_hDHClientCommand;
        g_hDHClientCommand = null;
        return;
    }

    g_bJoinTeamHookReady = true;
    DebugLog("[JoinTeam] ClientCommand hook created (%s)", g_bWindowsServer ? "vtable" : "signature");
}

// Read argument index from the CCommand object (0 = command name).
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
//  Mark table: player UserID + survivor Bot UserID -> count
//
//  Each time a player switches away from the Bot currently attached to them,
//  the "current Bot" receives one mark; the next selection prefers the Bot with
//  the fewest marks in the same category. Keys use the Bot's UserID because a client index can be reused.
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

// Release the spectator binding of every survivor Bot under this player (do not delete the Bots).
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

// Pick the Bot with the fewest marks among candidates of the same category; ties use the lowest client index, ensuring rotation.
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

// Living Bot: only attach and send the native takeover panel; dead Bot: take over directly without the panel.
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

// Full jointeam 2 handling (the native path has already been superseded).
void HandleJoinTeam2(int client, const char[] characterName, int idleBot)
{
    bool idle = (idleBot != 0);
    int maxSurvivor = g_iCvars[Cvar_MaxSurvivor];

    // Non-idlers are checked against the survivor player cap first; idlers only switch Bots and do not add a survivor slot.
    if (!idle && (maxSurvivor <= 0 || GetSurvivorPlayerCount() >= maxSurvivor))
    {
        TPrintCenter(client, "SurvivorFull");
        return;
    }

    // Target Bot pre-check:
    //   - An idler must have "another living free Bot"; otherwise they may not switch from a living Bot to a dead Bot;
    //   - A spectator must have at least one living or dead Bot to take over; otherwise show NoFreeBot directly.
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

    // For idlers, mark the current Bot first, then release the spectator binding of every Bot under this player, so the same one is not picked repeatedly.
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
        // Named: matching character alive → any alive → matching character dead → any dead.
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
        // Unnamed (or unrecognized name): any alive → any dead.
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

    // This is an int-returning function. Whenever MRES_Supercede may be returned later,
    // the return value must be set first; otherwise DHooks reports
    // "Tried to override return value without return value being set".
    if (hReturn != null)
        hReturn.Value = 1;

    char command[32];
    if (!ReadCommandArg(hParams, 0, command, sizeof command))
        return MRES_Ignored;
    if (!StrEqual(command, "jointeam", false))
        return MRES_Ignored;

    // Returning player restoration phase: disable all jointeam commands (1/2/3), just like sm commands.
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

    // Keep the existing jointeam 3 behavior: PvP modes use the plugin's !join3 logic; other modes pass through to the engine.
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

    // Already a survivor (dead survivors included): silently consume the command.
    if (GetClientTeam(pThis) == TEAM_SURVIVOR)
        return MRES_Supercede;

    // Infected: only block and show a white center-screen message; do not treat them as idlers.
    if (GetClientTeam(pThis) == TEAM_INFECTED)
    {
        TPrintCenter(pThis, "JoinTeamInfectedBlocked");
        return MRES_Supercede;
    }

    // Everything else is handled as a spectator; a normal ClientCommand only reaches here.
    char characterName[32];
    characterName[0] = '\0';
    if (argc >= 3)
        ReadCommandArg(hParams, 2, characterName, sizeof characterName);

    int idleBot = GetBotOfIdlePlayer(pThis);
    HandleJoinTeam2(pThis, characterName, idleBot);
    return MRES_Supercede;
}


/**
 * Called when the new map has finished loading
 * If returning player records from the previous chapter exist, start the returning-player handling phase
 * (the handling limit is controlled by All_round_old_process_check_time, default 120 seconds)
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

    DebugLog("[Scenario] === OnMapStart entered === chapter-end flag=%d current scenario flag (previous map)=%d",
             g_bIsCampaignTransition, g_bRestoreSkipSpawnCheck);

    // TIMER_FLAG_NO_MAPCHANGE discards the timers below on map change; they must be recreated when the new map starts
    if (g_hAfkCheckTimer == null)
        g_hAfkCheckTimer = CreateTimer(1.0, Timer_AfkCheck, _, TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
    KickAfk_EnsureTimer();

    // Cache all cvar values
    UpdateCvars();

    // Confirm the AFK locked value once more after the new map starts:
    //   on a map change the game/server config may have rewritten director_afk_timeout,
    //   so write it back per this plugin's setting here (fetching the handle too if not yet obtained).
    HandleAfkOverrideChanged();

    // Load the melee weapon list and precache the weapon models (weapon assignment feature)
    GetMeleeStringTable();
    for (int i = 0; i < sizeof g_sWeaponModels; i++)
        PrecacheModel(g_sWeaponModels[i], true);
    char buffer[64];
    for (int i = 3; i < sizeof g_sWeaponName[]; i++)
    {
        FormatEx(buffer, sizeof buffer, "scripts/melee/%s.txt", g_sWeaponName[1][i]);
        PrecacheGeneric(buffer, true);
    }

    // Save this map's restore scenario (chapter end / map change); on a chapter end the returning player restoration path uses this to skip actively adding Bots
    // (SpawnCheck has its own PrepRestoreBots gate; this flag itself does not directly block SpawnCheck)
    g_bRestoreSkipSpawnCheck = g_bIsCampaignTransition;
    g_bIsCampaignTransition  = false;

    // New map start: clear the two player tables from the previous map
    g_bUnifyFinalized        = false;
    delete g_hCoopPlayers;
    delete g_hUnifyPlayers;
    delete g_hVoteIdleSnapshot;

    DebugLog("[Scenario] OnMapStart restore scenario for this map=%s",
             g_bRestoreSkipSpawnCheck ? "chapter end" : "map change");

    // Read the returning-player persistence records left by the previous map
    if (g_hOldPlayerTeams == null)
        g_hOldPlayerTeams = new StringMap();

    LoadOldPlayersFromFile();

    // Clear handling state and flags left over from the previous map (they may not have finished on map change)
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
        g_fBotSleepTotal[i]      = 0.0;    // Bot sleep total during the restoration phase (recomputed for each map)
        g_fBotSleepLast[i]       = 0.0;
        g_bNeedGoAway[i]         = false;
        g_iGoAwayRetry[i]        = 0;
        g_bNewNoSurvivor[i]      = false;
    }

    // Start each map initialized as "the new player handling module works normally"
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

    // Start-area safe-zone probe: reset only on map change; the result is kept for the whole map
    g_bStartAreaUnsafe          = false;
    g_iStartAreaNavState         = 0;
    g_hStartSafeNavArea          = Address_Null;
    g_fStartAreaNavMapStart      = GetEngineTime();
    g_fStartAreaNavFirstAlive    = 0.0;
    g_fNextStartAreaNavCheck     = 0.0;
    g_bStartAreaGlobalNavChecked = false;
    g_bStartAreaGlobalNavFound   = false;
    // After a new map/reload, resample the safe-area state first, so the loading instant is not treated as "just left the safe area"
    g_bSafeAreaStateReady       = false;

    // ========================================================================
    // [Feature switch] When automatic faction handling is disabled, the whole feature set takes no part
    //
    // Disable sources (see IsAutoFactionAllowed):
    //   - All_round_auto_faction_enable = 0 (master switch)
    //
    // When disabled:
    //   - No returning-player handling phase is started (returning players are not flagged; sm commands and go_away_from_keyboard are not disabled)
    //   - The ChangeTeam hook does not intervene (players are not set to team 1 on join; the game assigns their team itself)
    //   - The new player handling module does not assign
    // In other words: everything is left to the game itself.
    //
    // Note this comes before the "are the persisted records empty" check: when disabled, records are ignored too.
    // ========================================================================
    if (!IsAutoFactionAllowed())
    {
        DebugLog("[OldPhase] automatic faction handling is disabled (master switch=%d automatic_faction=%d); the returning-player handling phase is not started, leaving it to the game itself",
                 g_iCvars[Cvar_AutoFactionEnable], g_iCvars[Cvar_AutoFaction]);
        return;
    }

    if (g_hOldPlayerTeams.Size == 0)
    {
        // No returning player records: no returning players to handle, so enable the new player handling module directly
        DebugLog("[OldPhase] no returning player records in the persistence file; the new player handling module is enabled directly");
        return;
    }

    // Records exist → start the returning-player handling phase:
    //   1) Returning players are flagged in OnClientAuthorized and handled by Timer_OldPlayerDeferred → HandleOldPlayerRole after joining
    //   2) The new player handling module is paused
    //   3) All sm commands and go_away_from_keyboard are disabled
    g_iOldPhaseState    = OLD_PHASE_WAIT;
    g_iOldPlayerTotal   = g_hOldPlayerTeams.Size;
    g_iOldPhaseTicks    = 0;
    g_bOldPhaseCalm     = false;
    g_bCommandsDisabled = true;

    // Reset Nav start-validation state at the start of each restoration phase;
    // but [do NOT] reset g_bStartAreaUnsafe: once that map is judged to have no safe zone at the start,
    // it is remembered for the whole map (reset by OnMapStart on map change for a new probe).
    g_iStartAreaNavState         = 0;
    g_hStartSafeNavArea          = Address_Null;
    g_fStartAreaNavMapStart      = GetEngineTime();
    g_fStartAreaNavFirstAlive    = 0.0;
    g_fNextStartAreaNavCheck     = 0.0;
    g_bStartAreaGlobalNavChecked = false;
    g_bStartAreaGlobalNavFound   = false;

    DebugLog("[OldPhase] detected %d returning player records; starting the returning-player handling phase (scenario=%s check limit=%d seconds)",
             g_iOldPlayerTotal, IsCampaignScenario() ? "chapter end" : "map change", g_iCvars[Cvar_OldProcessCheckTime]);

    // Check once per second whether "all returning players carry the handling-complete flag"
    g_hOldPhaseTimer = CreateTimer(1.0, Timer_OldPhaseCheck, _, TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);

    if (g_iCvars[Cvar_OldProcessCalmTime] <= 0)
        EnterOldPhaseCalm();
}

/**
 * Called after the server configs have been executed
 * Syncs survivor_limit on the first execution and initializes the engine CVar handles
 */
public void OnConfigsExecuted()
{
    static bool once;
    if (!once)
    {
        once = true;

        // First sync: set survivor_limit to GetEffectiveSurvivorTarget() (the larger of number_of_players and target)
        SyncSurvivorLimitToTarget();

        // Get the engine CVar handles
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

    // Re-confirm the AFK locked value after the configs are executed.
    // The server's own cfg may write director_afk_timeout only after the plugin loads,
    // overriding the value written in OnPluginStart — redo it here so this plugin's value finally wins.
    // (HandleAfkOverrideChanged writes the override value into director_afk_timeout,
    //   so every external change of director_afk_timeout triggers OnAfkTimeoutChanged to change it back.)
    HandleAfkOverrideChanged();

    // AFK kick system: initialize the default switch (only when no admin has toggled it via sm_timer)
    if (!g_bKickAfkInit)
    {
        g_bKickAfkTimerEnabled = (g_iCvars[Cvar_KickAfkSwitch] == 1);
    }
}

/**
 * Called when the map is completed and the safe-room entities are about to be saved (last reliable record point before a map change)
 * Players are usually still on the server now, so every player's team (idlers included) can be recorded;
 * if a local host/listen-server client is briefly not in game during the transition, CapturePlayersToMap falls back to the cached identifier.
 *
 * This is also the most reliable moment to decide the "chapter-end scenario":
 *   this forward only fires when "the map is completed and the game is saving entities",
 *   while a server map change (map vote / admin changelevel) takes another path and does not fire it.
 *   If only round_end were relied on, in some cases round_end is not on that chain,
 *   which would misjudge a chapter end as a map change (returning players all treated as if they should be pushed back to spectators).
 */
public Action L4D2_OnSavingEntities(int info_changelevel)
{
    DebugLog("[Scenario] === OnSavingEntities entered === info_changelevel=%d valid=%d",
             info_changelevel, IsValidEntity(info_changelevel));

    bool hasChangelevel = IsValidEntity(info_changelevel);

    // Flag this as a chapter-end scenario; OnMapStart transfers it to g_bRestoreSkipSpawnCheck
    if (hasChangelevel)
    {
        g_bIsCampaignTransition = true;
        DebugLog("[Scenario] chapter end detected (info_changelevel entity=%d); handling this one as a chapter end", info_changelevel);
    }
    else
    {
        g_bIsCampaignTransition = false;
        DebugLog("[Scenario] OnSavingEntities fired but info_changelevel is invalid (=%d); handling this as a map change", info_changelevel);
    }

    // ① Chapter-end scenario coop table: captured here in OnSavingEntities (idlers are still idle at this point)
    delete g_hCoopPlayers;
    g_hCoopPlayers = new StringMap();
    CapturePlayersToMap(g_hCoopPlayers, "OnSavingEntities");

    // Normally OnSavingEntities always carries a valid info_changelevel; even if the entity is unexpectedly unavailable,
    // keep the chapter-end scenario as long as coop captured players (preserves the previous behavior).
    if (g_hCoopPlayers.Size > 0)
    {
        g_bIsCampaignTransition = true;
        DebugLog("[Scenario] coop table captured with %d players; waiting to capture the unify table before the map closes", g_hCoopPlayers.Size);
    }
    else if (hasChangelevel)
    {
        // A valid info_changelevel already proves the chapter completed; an empty coop table only means no real players
        // were captured at this instant and must not downgrade a chapter end into a map change; changelevel/unify will fall back.
        DebugLog("[Scenario] coop table is empty (no real players captured at OnSavingEntities); keeping chapter-end scenario flag and waiting for changelevel/unify fallback");
    }
    else
    {
        g_bIsCampaignTransition = false;
        DebugLog("[Scenario] coop table is empty and info_changelevel is invalid, treating it as a map change scenario");
    }

    return Plugin_Continue;
}

/**
 * Called when the map changes
 * Cleans up cross-map timers and client state, and resets the round state;
 * returning player records were already finalized in the OnSavingEntities / changelevel command → FinalizePlayerTables phase.
 */
public void OnMapEnd()
{
    DebugLog("[Scenario] === OnMapEnd entered === chapter-end flag=%d scenario flag=%d",
             g_bIsCampaignTransition, g_bRestoreSkipSpawnCheck);

    g_bMapTransition = true;

    // No "round in progress" during a map change; clear the flag so Bot management and similar logic pause
    g_bRoundStart    = false;

    // Client state cleanup:
    //   - Disconnected slots: clear everything, so stale state does not affect the next user;
    //   - Still-online slots: clear only the handling state bound to the previous map, keeping the freshly
    //     re-established g_bIsOldPlayer / g_bBlockedOnce, so the identity and interception flags of players reconnecting after a map change are not broken.
    ResetClientStatesOnMapEnd();

    // ========== Map change cleanup: release every timer whose handle would persist across maps ==========
    // These timers all carry TIMER_FLAG_NO_MAPCHANGE, so the engine discards them on a map change,
    // but does NOT automatically null the global variables, so the null-based
    // rebuild check in OnMapStart always fails (the timer cannot be recreated); they must be cleared manually here.
    //
    // This covers the half of the cases where the timer has not finished when the map changes;
    // timers that finished normally already released themselves in their own callbacks
    // (e.g. FinishOldPhase nulls g_hOldPhaseTimer, tmrBotsUpdate nulls g_hBotsTimer).
    delete g_hBotsTimer;        // Bot count check timer
    delete g_hOldPhaseTimer;    // Returning player handling phase: per-second check timer
    delete g_hSpawnCheckUnlockTimer;
    g_hSpawnCheckUnlockTimer = null;
    g_bSpawnCheckLocked      = false;
    delete g_hAfkCheckTimer;    // AFK detection timer
    delete g_hKickAfkTimer;     // Idle kick check timer

    // Per-player timers: these also carry TIMER_FLAG_NO_MAPCHANGE and leave stale handles across maps, so clean them one by one.
    // Namely:
    //   g_hHintTimer         -- repeated spectator !join hint
    // Note: ResetClientStatesOnMapEnd() fully cleans only the [disconnected] slots,
    //       players still online are not cleared, so they must be handled one by one here.
    for (int i = 1; i <= MaxClients; i++)
    {
        delete g_hHintTimer[i];
        g_bOldSearching[i] = false;
    }
}

/**
 * Called when a player starts connecting to the server (the earliest point)
 * All stale records for this slot are cleared here, so the later OnClientAuthorized /
 * OnClientPutInServer see a clean state. Clearing in OnClientPutInServer instead
 * would also wipe the returning player mark just determined by OnClientAuthorized.
 */
public bool OnClientConnect(int client, char[] rejectmsg, int maxlen)
{
    g_bClientDisconnecting[client] = false;
    ResetClientState(client);
    PrepareInitialSpectatorFlow(client);
    return true;
}
/**
 * Called when player authorization completes
 * Only now are SteamID / IP available, which is the only reliable moment to detect a "returning player"
 * (during OnClientPutInServer AuthId may not be ready yet, which would cause a missed detection)
 */
public void OnClientAuthorized(int client, const char[] auth)
{
    if (IsFakeClient(client))
        return;

    // First-join spectator flow: prepare early (OnMapStart may have cleared it once during connection; restore it here).
    PrepareInitialSpectatorFlow(client);

    // Cache the identifier for unify capture when the map closes
    g_sCachedIdentifier[client][0] = '\0';
    g_bCachedValid[client]         = GetPlayerIdentifier(client, g_sCachedIdentifier[client], sizeof(g_sCachedIdentifier[]));
    if (g_bCachedValid[client])
    {
        DebugLog("[Auth] client=%d identifier cached: %s (match_mode=%d, auth=%s)",
                 client, g_sCachedIdentifier[client], g_iCvars[Cvar_OldPlayerMatchMode], auth);
    }
    else
    {
        DebugLog("[Auth] client=%d failed to cache identifier (match_mode=%d, auth=%s)",
                 client, g_iCvars[Cvar_OldPlayerMatchMode], auth);
    }

    int recordedTeam               = GetRecordedTeam(client);
    if (recordedTeam == 0)
        return;

    // [Feature switch] When automatic faction handling is disabled, do not recognize returning players; hand it directly to the game itself
    if (!IsAutoFactionAllowed())
        return;

    // Returning player handling for this map has already ended (e.g. the player connects very slowly and the window is closed by the time his auth completes)
    // → do not treat him as a returning player; hand him directly to the new player handling module.
    if (g_bOldPhaseDone)
    {
        DebugLog("[OldPhase] client=%d returning player handling already ended when auth completed, handing over to the new player handling module (recorded team=%d)",
                 client, recordedTeam);
        return;
    }

    g_bIsOldPlayer[client]      = true;
    g_bOldPlayerPending[client] = true;    // Handling module has taken over; wait for ChangeTeam(0) or the check timer as fallback
    g_iOldRecordedTeam[client]  = recordedTeam;

    DebugLog("[OldPhase] client=%d detected as returning player, recorded team=%d scenario=%s (returning player handling state=%d)",
             client, recordedTeam, IsCampaignScenario() ? "chapter end" : "map change", g_iOldPhaseState);
}

/**
 * Called when a player successfully enters the server (the entity is initialized)
 */
public void OnClientPutInServer(int client)
{
    // The slot state was already cleared in OnClientConnect (g_bIsOldPlayer is already set by OnClientAuthorized at this point)
    g_bClientDisconnecting[client] = false;

    // Entering the server counts as active
    MarkPlayerActive(client);

    if (IsFakeClient(client))
    {
        // Bot team changes likewise need no intervention from the plugin
        g_bBlockedOnce[client] = true;
        return;
    }

    // Use the first real player to get the CTerrorPlayer vtable and create the engine-level jointeam hook.
    SetupJoinTeamDetour(client);

    // ★ First-join spectator view:
    //   Set the initial view only once, and only for players "placed on spectator team 1 for the first time in this connection"; a normal idle (2 -> 1)
    //   does not trigger it. The actual handling is triggered by Event_PlayerTeam (first 0/unassigned -> 1);
    //   if ChangeTeam/player_team arrives before this callback (measured to happen), OnClientConnect /
    //   OnClientAuthorized have already prepared the flow, and Event_PlayerTeam also has a fallback for oldteam=0.
    //     - First wait for player_connect_full (the engine completes the opening lock decision at this stage);
    //     - If already in the opening lock, wait for CBasePlayer::UnlockPlayer Post and handle once;
    //     - If not locked, use RequestFrame to handle once after the current FinishClientPutInServer completes;
    //     - No retry/protection timer is set; driven entirely by events and RequestFrame.
    //   Note: pending/full state already set by an earlier Event/ConnectFull must be preserved and not cleared here.
    PrepareInitialSpectatorFlow(client);

    // Edge case: the player was already placed in spectator before OnClientPutInServer (the 0->1 event has already passed),
    // and is not a returning player (returning players are handled by the OldPhase flow); trigger the initial view flow once here;
    // if the Event already handled it, pending=true and Begin returns immediately without duplicating it.
    if (!g_bIsOldPlayer[client] && GetClientTeam(client) == TEAM_SPECTATOR)
        BeginInitialSpectatorView(client, "OnClientPutInServer");

    // ========================================================================
    // [Feature switch] When automatic faction handling is disabled (All_round_auto_faction_enable=0):
    // no handling is scheduled, no auto-assignment is scheduled, and no flags are touched; the player's team is left entirely to the game itself.
    // ========================================================================
    if (!IsAutoFactionAllowed())
        return;

    // Returning players never enter the new player handling module:
    //   1) first block the engine's auto-assignment (so he is not shoved into survivors the instant he joins)
    //   2) the actual handling is triggered by the ChangeTeam(0) hook (see DD_CCSPlayer_ChangeTeam_Pre)
    //
    // [Important] We must actively schedule one handling pass here, not just rely on the hook's signal:
    //   measured: when two players join at the same time, ChangeTeam(0) for the later-indexed player arrives before
    //   OnClientPutInServer (at that point g_bIsOldPlayer is not set yet, so the hook takes the
    //   "new player" branch, only changes the team to spectator and schedules no handling).
    //   By the time OnClientPutInServer identifies him as a returning player, that ChangeTeam(0) signal is already used up;
    //   waiting only for the hook leaves the player stuck in spectator -- observed as "only the fastest-connecting idler
    //   successfully takes over a Bot, all the other idlers are left in spectator".
    //   HandleOldPlayerRole has its own re-entry protection (TAG_OLD_PROCESSED / g_bOldSearching),
    //   so actively scheduling once here is safe: if the hook arrives first the hook handles it, otherwise this does.
    if (g_bIsOldPlayer[client])
    {
        // incoming=1 means the engine's ChangeTeam(0) already arrived before this callback (the hook took the
        // "new player" branch, only changed the team and scheduled no handling); incoming=0 means the hook has not arrived yet.
        // Both orders are covered by the single scheduling below.
        int incoming           = g_bBlockedOnce[client];
        g_bBlockedOnce[client] = true;

        DebugLog("[OldPhase] client=%d returning player joined (engine ChangeTeam already arrived=%d), scheduling handling", client, incoming);
        CreateTimer(0.0, Timer_OldPlayerDeferred, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
        return;
    }

    // New player: no assignment until the returning player handling restriction is lifted; afterwards, follow the new player flow
    if (IsOldPhaseRestrictionActive())
    {
        // ★ Do not use g_bBlockedOnce here:
        //   its semantics are "the hook already blocked once"; once set outside the hook,
        //   the following ChangeTeam(0) is let through by the hook directly (blocked=1 early return),
        //   and the engine then assigns the player to survivors on its own --
        //   that is exactly how the fastest-connecting player bypassed the spectator wait in testing.
        //   With a separate flag, ChangeTeam(0) is still rewritten to spectator by the hook,
        //   so the engine considers him not "unassigned" and no longer runs JoinNewPlayer.
        g_bDeferAssign[client] = true;
        DebugLog("[OldPhase] client=%d new player joined during the handling phase, deferring assignment", client);
        return;
    }

    // Assignment policy is 0 (no assignment): keep the player in spectator and hint how to join a team manually
    if (g_iCvars[Cvar_AutoFaction] == 0)
    {
        CreateTimer(3.0, Timer_DelayedSpectatorHint, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
        return;
    }

    // Fallback: make sure mid-game joiners are handled correctly (the engine may not go through the ChangeTeam path)
    CreateTimer(1.0, Timer_BlockAutoAssign, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);

    // Check the Bot count 5 seconds later, so Bots attached to idlers are fully initialized before counting
    // Prevents later players joining as idle during a chapter end from being missed by SpawnCheck, which would make the count too high
    if (g_bRoundStart)
    {
        delete g_hBotsTimer;
        g_hBotsTimer = CreateTimer(5.0, tmrBotsUpdate, _, TIMER_FLAG_NO_MAPCHANGE);
    }
}

/**
 * Reads this player's team from the previous chapter out of the record table
 * @return the recorded team, or 0 if there is no record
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
 * Timer callback for delayed clearing of the returning player record
 * Fires 1 second after the player disconnects; if a map transition is in progress (g_bMapTransition=true) or the returning-player handling phase
 * has not ended yet (IsOldPhaseActive()), the record is kept and not cleared
 * On a map change TIMER_FLAG_NO_MAPCHANGE also discards the timer outright, double insurance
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
 * Called when a player disconnects
 * Clears the player's cache and state, and delays the Bot count check when needed
 */
public void OnClientDisconnect(int client)
{
    if (!IsFakeClient(client))
    {
        DebugLog("[Disconnect] client=%d identifier=%s (map transition=%d, chapter-end flag=%d, old-player phase=%d)",
                 client, g_sCachedIdentifier[client], g_bMapTransition, g_bIsCampaignTransition, g_iOldPhaseState);
    }

    g_bCachedValid[client] = false;

    // Clear all records for this player (including the slot): every flag bit, g_bBlockedOnce,
    // g_bNeedGoAway, the various hint/AFK timers and counters, etc.
    // Not clearing them lets the next player occupying the same slot inherit these flags, so he is not intercepted into spectator,
    // or the returning player handling flow is skipped outright.
    ResetClientState(client);
    // The disconnect flow has begun: the engine may still send another ChangeTeam(0) to finish up, so do not initialize him as a new player
    g_bClientDisconnecting[client] = true;

    // On disconnect, wait 1 second before deciding whether to clear the returning player mark
    // On a map change OnMapEnd sets g_bMapTransition=true, and TIMER_FLAG_NO_MAPCHANGE discards the timer;
    // the callback also keeps the record while the returning-player handling phase has not ended;
    // only when the player disconnects voluntarily (no map change) and the handling phase has ended does the timer actually clear the record.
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

    // When a real player disconnects, check the Bot count after a delay to fill the empty slot promptly
    if (g_bRoundStart)
    {
        delete g_hBotsTimer;
        g_hBotsTimer = CreateTimer(1.0, tmrBotsUpdate, _, TIMER_FLAG_NO_MAPCHANGE);
    }
}

// ==================== Event callbacks ====================

/**
 * Round start event
 * Marks the round state as in progress
 */
void Event_RoundStart(Event event, const char[] name, bool dontBroadcast)
{
    g_bRoundStart = true;
}

/**
 * Player/Bot spawn event
 * When an entity spawns on the survivor team, check the Bot count after 2 seconds
 * and clear the ghost state (to prevent spawning as a ghost in some cases)
 */
void Event_PlayerSpawn(Event event, const char[] name, bool dontBroadcast)
{
    int client = GetClientOfUserId(event.GetInt("userid"));
    if (!client || !IsClientInGame(client))
        return;

    // ========================================================================
    if (GetClientTeam(client) != TEAM_SURVIVOR)
        return;

    // Check the Bot count after a delay, to avoid a misjudgment from the unstable state right at spawn
    delete g_hBotsTimer;
    g_hBotsTimer = CreateTimer(2.0, tmrBotsUpdate, _, TIMER_FLAG_NO_MAPCHANGE);

    // Clear the ghost state, preventing the ghost flag from lingering after spawning in some cases
    SetEntProp(client, Prop_Send, "m_isGhost", 0);
}

/**
 * Player death event
 * - A Bot attached to an idle player died: let the idle player take over that Bot immediately
 * - A real survivor player died: hint that !join2 can be used to take over a Bot
 */
void Event_PlayerDeath(Event event, const char[] name, bool dontBroadcast)
{
    int client = GetClientOfUserId(event.GetInt("userid"));
    if (!client || !IsClientInGame(client))
        return;

    // bots integration: if the one who died is a Bot attached to an idle player, let the idle player take over that Bot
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

    // When a real survivor player dies, hint that he can use !join2 to take over a Bot
    if (!IsFakeClient(client) && GetClientTeam(client) == TEAM_SURVIVOR)
    {
        TPrintHint(client, "Join2Hint");
    }
}

/**
 * Puts a player back into the idle state (attached to a survivor Bot)
 *
 * [Timing requirement] The idle command is only effective when the player [is already on the survivor team].
 *   L4D_GoAwayFromKeyboard turns a "survivor" into an "idle player";
 *   if it is sent while the player is still on team 0 (unassigned) / spectator, the engine ignores the command,
 *   and the player ends up stuck in spectator (observed: the Bot binding is established, but the team at settlement is always 0/1).
 *   Therefore the team is verified first here, and a delayed retry is used if not in place, up to GOAWAY_MAX_RETRY times.
 *
 * @param client target player
 */
void ForceGoAwayFromKeyboard(int client)
{
    g_bNeedGoAway[client]  = true;
    g_iGoAwayRetry[client] = 0;

    if (GetClientTeam(client) == TEAM_SURVIVOR)
    {
        // Already on the survivor team, execute immediately (0.2 seconds later)
        DebugLog("[ForceGoAway] client=%d already on the survivor team, scheduling the idle command in 0.2 seconds", client);
        CreateTimer(0.2, Timer_ForceGoAwayFromKeyboard, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
        return;
    }

    // Not on the survivor team yet (usually the "unassigned" state right after a map change reconnect): start a repeating retry timer
    DebugLog("[ForceGoAway] client=%d current team=%d not on survivors yet, waiting before running the idle command",
             client, GetClientTeam(client));
    CreateTimer(GOAWAY_RETRY_INTERVAL, Timer_RetryGoAwayWhenSurvivor, GetClientUserId(client),
                TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
}

/**
 * Repeating retry timer that waits for the player to reach the survivor team before running the idle command
 * Checks once every GOAWAY_RETRY_INTERVAL seconds, up to GOAWAY_MAX_RETRY times;
 * once on the survivor team it stops repeating and schedules the idle command; on timeout it gives up and clears g_bNeedGoAway.
 */
public Action Timer_RetryGoAwayWhenSurvivor(Handle timer, int userid)
{
    int client = GetClientOfUserId(userid);
    if (!client || !IsClientInGame(client) || IsFakeClient(client))
        return Plugin_Stop;

    // Stop if the player is no longer an idle target (handled/cleared)
    if (!g_bNeedGoAway[client])
        return Plugin_Stop;

    // Reached the survivor team → run the idle command
    if (GetClientTeam(client) == TEAM_SURVIVOR)
    {
        DebugLog("[ForceGoAway] client=%d now on the survivor team, sending the idle command again (retry #%d)",
                 client, g_iGoAwayRetry[client] + 1);
        g_iGoAwayRetry[client] = 0;
        CreateTimer(0.2, Timer_ForceGoAwayFromKeyboard, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
        return Plugin_Stop;
    }

    g_iGoAwayRetry[client]++;

    if (g_iGoAwayRetry[client] >= GOAWAY_MAX_RETRY)
    {
        DebugLog("[ForceGoAway] client=%d timed out waiting for the survivor team (team=%d), giving up the idle switch",
                 client, GetClientTeam(client));
        g_bNeedGoAway[client]  = false;
        g_iGoAwayRetry[client] = 0;
        return Plugin_Stop;
    }

    return Plugin_Continue;
}

forward void TryBootstrapStartupSurvivorBots(int client, const char[] reason);

/**
 * Player fully connected (player_connect_full):
 * Only at this point (SIGNONSTATE_FULL) does the engine fire OnPlayerFullyConnected → LockPlayerInPlace,
 * so a player placed in spectator on first join can only be judged after this event:
 *   - Already in the opening lock → wait for CBasePlayer::UnlockPlayer Post, then do the one-shot view setup;
 *   - Not locked             → do the one-shot view setup after RequestFrame.
 */
void Event_PlayerConnectFull(Event event, const char[] name, bool dontBroadcast)
{
    int client = GetClientOfUserId(event.GetInt("userid"));
    if (client < 1 || client > MaxClients || IsFakeClient(client))
        return;

    g_bClientFullyConnected[client] = true;

    if (g_bClientDisconnecting[client] || !IsClientInGame(client))
        return;

    // Startup Bot bootstrap: does not depend on which team the first player ends up on (spectator/infected/survivor).
    // Must run before the initial spectator view so that a successful spawn is directly found as the view target.
    TryBootstrapStartupSurvivorBots(client, "player_connect_full");

    if (g_bInitialSpectatorFlow[client] && g_bInitialSpectatorPending[client])
        TryQueueInitialSpectatorAfterConnect(client, "player_connect_full");
}

/**
 * Player team change event (player_team)
 * Used for first-join spectator detection, auto-idling idlers at chapter end, caching the team when the event fires, and clearing hint timers.
 * Note: the event fires before the engine actually updates GetClientTeam(), so GetClientTeam() cannot be used here to determine the new team.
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

    // First-join spectator flag:
    //   - Cleared after entering survivor/infected; afterwards a normal idle (2 -> 1) no longer triggers the initial view setup;
    //   - The one-shot initial view is triggered only when "this connection is placed on spectator team 1 for the first time"
    //     (0/unassigned -> 1, or a returning player wrapped up into spectator initially/on timeout);
    //     afterwards any real 2 -> 1 idle does not enter this path.
    if (newTeam == TEAM_SURVIVOR || newTeam == TEAM_INFECTED)
    {
        g_bInitialSpectatorFlow[client] = false;
        g_bInitialSpectatorPending[client] = false;
    }
    else if (newTeam == TEAM_SPECTATOR && oldTeam != TEAM_SPECTATOR
             && (g_bInitialSpectatorFlow[client] || oldTeam == TEAM_UNASSIGNED))
    {
        // The engine's CBasePlayer::ChangeTeam() fires FireEvent("player_team") before updating the team,
        // and the 0 -> 1 event has been measured to arrive before OnClientPutInServer.
        // Therefore a first spectator event with oldTeam==0 is treated directly as an initial spectator; create the flow and enter the one-shot path;
        // do not read GetClientTeam() here (it may still hold the old value 0).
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

    // Cache the live team before the event fires (player_team fires before GetClientTeam() updates, so this records the pre-change team;
    // the later OnSavingEntities / changelevel command safe phase re-captures and refreshes it via CapturePlayersToMap).
    g_iCachedFaction[client] = GetRealFaction(client);
    if (!g_bCachedValid[client])
        g_bCachedValid[client] = GetPlayerIdentifier(client, g_sCachedIdentifier[client], sizeof(g_sCachedIdentifier[]));

    // Player left the spectator team voluntarily (not the initial join team switch), stop the repeating hint
    if (oldTeam != 0 && newTeam != TEAM_SPECTATOR)
    {
        delete g_hHintTimer[client];
        g_iHintCounter[client] = 0;
    }

    // ========================================================================
    // Chapter end · idler returning player: first join to survivors → the plugin auto-idles him
    //
    // This is the only follow-up hook of the "do not control his team" approach:
    //   the engine puts him back on the survivor team per the transition info (ChangeTeam lands on 2) → this event fires,
    //   and the plugin runs go_away_from_keyboard here to turn him back into an idler.
    //
    // Only OLD_MODE_IDLE is handled:
    //   chapter end · survivor returning players use OLD_MODE_SURVIVOR (they find a Bot to take over themselves),
    //   and map change scenarios use their own different modes, none of which fall into this branch.
    //   g_iOldMode is cleared first in FinishOldPlayer; if the engine restores survivors only later,
    //   HandleOldPlayerByRecordedTeam sets it back to OLD_MODE_IDLE before finishing; this block consumes it once and then clears it.
    // ========================================================================
    if (g_iOldMode[client] == OLD_MODE_IDLE
        && newTeam == TEAM_SURVIVOR && oldTeam != TEAM_SURVIVOR)
    {
        DebugLog("[OldPhase] client=%d chapter end · idler returning player entered survivors (%d -> %d), the plugin auto-idles him",
                 client, oldTeam, newTeam);

        g_iOldMode[client] = OLD_MODE_NONE;
        ForceGoAwayFromKeyboard(client);
    }

    // Other players pending idle (g_bNeedGoAway=true) are handled by ForceGoAwayFromKeyboard and its retry timer;
    // do not clear the flag or schedule again here, to avoid cancelling an already scheduled idle switch.

    // If this is a team change triggered by the plugin itself, ignore it and clear the flag to prevent recursion
    if (g_bAutoTeamChange[client])
    {
        g_bAutoTeamChange[client] = false;
        return;
    }

    // New player team assignment is triggered by the ChangeTeam hook as a whole, not handled here
}

// ==================== Hint timers ====================

/**
 * Delayed spectator hint timer callback
 * Fires 3 seconds after the player is fully connected and moved to spectator, so PrintHintText works.
 * After the first hint it starts a repeating hint timer every 5 seconds, for 5 more hints (6 in total including the first, about 28 seconds).
 */
Action Timer_DelayedSpectatorHint(Handle timer, int userid)
{
    int client = GetClientOfUserId(userid);
    if (!client || !IsClientInGame(client) || IsFakeClient(client))
        return Plugin_Stop;

    // The player is no longer a spectator; do not show the hint
    if (GetClientTeam(client) != TEAM_SPECTATOR)
        return Plugin_Stop;

    // Show the hint once
    PrintSpectatorHint(client);
    g_iHintCounter[client] = 1;

    // Start the repeating hint timer (once every 5 seconds; 6 hints in total including this one)
    // This function itself is a timer callback, so here we only null out the old handle instead of delete
    // (Destroying a timer inside a callback triggers "Invalid timer handle ... during timer end").
    g_hHintTimer[client]   = null;
    g_hHintTimer[client]   = CreateTimer(5.0, Timer_ShowSpectatorHint, userid, TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
    return Plugin_Stop;
}

/**
 * Repeating spectator hint timer callback
 * Periodically hints to players still in spectator how to join a team;
 * 6 hints in total including the first (about 28 seconds), or stops early when the player leaves spectator/disconnects.
 */
Action Timer_ShowSpectatorHint(Handle timer, int userid)
{
    int client = GetClientOfUserId(userid);
    if (!client || !IsClientInGame(client) || IsFakeClient(client))
    {
        return Plugin_Stop;
    }

    // If the player is no longer on the spectator team, stop the hint
    if (GetClientTeam(client) != TEAM_SPECTATOR)
    {
        g_hHintTimer[client] = null;
        return Plugin_Stop;
    }

    PrintSpectatorHint(client);
    g_iHintCounter[client]++;

    // Stop after 6 hints in total including the first (first at 3 seconds, then every 5 seconds, last at about 28 seconds)
    if (g_iHintCounter[client] >= 6)
    {
        g_hHintTimer[client] = null;
        return Plugin_Stop;
    }

    return Plugin_Continue;
}

// ==================== CVar change callback ====================

/**
 * Unified callback for when a plugin-defined CVar changes
 * Refreshes the cache first, then handles side effects such as team cap corrections, survivor_limit sync, and AFK locking.
 */
void OnCvarChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
    // Update all cached values first
    UpdateCvars();

    if (convar == g_hCvars[Cvar_Cooldown])
    {
        // The cooldown has already been updated by UpdateCvars; no special handling needed
    }
    else if (convar == g_hCvars[Cvar_MaxInfected])
    {
        if (g_bLockInfectedCvar)
        {
            UpdateServerNowPlayers();
            return;
        }

        int  targetValue         = StringToInt(newValue);
        int  currentInfected     = GetInfectedPlayerCount();    // Current number of real infected players
        int  maxServer           = g_iCvars[Cvar_MaxServerPlayers];
        int  survivorLimit       = g_iCvars[Cvar_MaxSurvivor];
        int  spectatorLimit      = g_iCvars[Cvar_MaxSpectator];    // Reserved spectator slots also count toward the server's total player limit

        int  finalValue          = targetValue;
        bool bServerMaxTriggered = false;
        bool bLimitTriggered     = false;

        // 1. Apply the server total player limit first (high priority)
        if (maxServer > 0 && finalValue + survivorLimit + spectatorLimit > maxServer)
        {
            finalValue = maxServer - survivorLimit - spectatorLimit;
            if (finalValue < 0) finalValue = 0;
            bServerMaxTriggered = true;
        }

        // 2. Then apply the infected team minimum protection (must not go below the current real player count, to avoid kicking real players)
        if (finalValue < currentInfected)
        {
            finalValue      = currentInfected;
            bLimitTriggered = true;
        }

        // 3. If the minimum protection pushes it over the server total limit again, force it to obey the total limit (temporarily allowing it to be below the current real player count)
        if (maxServer > 0 && finalValue + survivorLimit + spectatorLimit > maxServer)
        {
            finalValue = maxServer - survivorLimit - spectatorLimit;
            if (finalValue < 0) finalValue = 0;
            bServerMaxTriggered = true;
            bLimitTriggered     = false;
        }

        // If the final value differs from the target value, a protection mechanism was triggered and the CVar needs correction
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

        // 1. Server total-player cap
        if (maxServer > 0 && finalValue + infected + spectator > maxServer)
        {
            finalValue = maxServer - infected - spectator;
            if (finalValue < 0) finalValue = 0;
            bServerMaxTriggered = true;
        }

        // 2. Cannot be lower than the current survivor player count (including id-carrying idle Bots)
        if (finalValue < currentPlayer)
        {
            finalValue      = currentPlayer;
            bLimitTriggered = true;
        }

        // 3. If the minimum protection exceeds the server total cap again, the server cap wins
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
        // No longer mutually locked with max:
        // - target keeps the value configured by the user;
        // - only when max is greater does the effective value silently follow max.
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
        // The spectator count also counts toward the All_round_server_max_players total limit.
        //   the sum of the three (survivors + infected + spectators) must not exceed that limit;
        //   if this change makes it exceed, the "cvar that was just changed" itself is corrected --
        //   consistent with how the other two cvars are handled (whichever was changed gets corrected).
        //   after the correction, SetInt triggers this callback once more; the value is legal by then, so no repeated correction occurs.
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
// Create all custom CVars
// ============================================================
void CreateConVars()
{
    // Register the version CVar (read-only, used for server queries)
    CreateConVar("all_round_team_manager_version", PLUGIN_VERSION, "All_round_team_manager integrated plugin version", FCVAR_NOTIFY | FCVAR_DONTRECORD);

    // ---- Core faction management ----
    g_hCvars[Cvar_Cooldown]            = CreateConVar("All_round_cooldown", "0.2", "=== Shared cooldown time for all commands (seconds) (at least 0.2 to prevent malicious command loops) === ", CVAR_FLAGS, true, 0.2);
    g_hCvars[Cvar_MaxInfected]         = CreateConVar("All_round_Infection_number_of_players", "0", "=== Maximum number of players the infected team can have (0: disables sm_join3) === \n=== In campaign mode this must be used together with control_zombies (or All_round_control_zombies), otherwise the server will crash as soon as a player plays as an infected!  === ", CVAR_FLAGS, true, 0.0);
    g_hCvars[Cvar_MaxSurvivor]         = CreateConVar("All_round_survivor_number_of_players", "4", "=== Maximum number of real players the survivor team can have (0: prevents players from joining survivors) === ", CVAR_FLAGS, true, 0.0, true, float(MaxClients));
    g_hCvars[Cvar_SurvivorTarget]      = CreateConVar("All_round_survivor_target_number_of_players", "4", "=== Configured total number of survivors for the survivor team (real players + Bots) (the effective value is the larger of number_of_players and target_number_of_players) === ", CVAR_FLAGS, true, 0.0, true, float(MaxClients));
    g_hCvars[Cvar_MaxSpectator]        = CreateConVar("All_round_spectator_number_of_players", "0", "=== How many extra spectator slots to reserve for the spectator team === ", CVAR_FLAGS, true, 0.0, true, float(MaxClients));
    g_hCvars[Cvar_MaxServerPlayers]    = CreateConVar("All_round_server_max_players", "0", "=== Upper limit on the total number of players the server allows (0: unlimited); exceeding it automatically corrects the faction limits === \n=== This limits the faction player limit settings; when the sum of all faction player settings exceeds this value, they are corrected automatically === ", CVAR_FLAGS, true, 0.0);

    g_hCvars[Cvar_AutoFactionEnable]   = CreateConVar("All_round_auto_faction_enable", "1", "=== Master switch for automatic faction handling (0: join interception / returning-player handling / new-player assignment all do not run; player teams are left to the game itself | 1: enabled) === \n=== Versus and medic campaigns also support this feature, which prevents players who connect faster from grabbing slots === ", CVAR_FLAGS, true, 0.0, true, 1.0);
    g_hCvars[Cvar_AutoFaction]         = CreateConVar("All_round_automatic_faction", "1", "=== New player handling module: strategy for assigning factions to joining players (0: no assignment (joining players stay spectators) | 1: survivors first | 2: infected first | 3: balanced (the side with fewer players first)) === ", CVAR_FLAGS, true, 0.0, true, 3.0);
    g_hCvars[Cvar_OldProcessCheckTime] = CreateConVar("All_round_old_process_check_time", "120", "=== Maximum duration in seconds of the returning-player handling phase (returning players who are still unfinished at the deadline go through the new-player flow) === ", CVAR_FLAGS, true, 0.0);
    g_hCvars[Cvar_OldProcessCalmTime]  = CreateConVar("All_round_old_process_calm_time", "45", "=== After how many seconds of the returning-player handling phase to unlock team changes, idling, sm commands and leaving the safe area (if survivors have already left the safe area, unlock immediately without waiting for this time) === ", CVAR_FLAGS, true, 0.0);
    g_hCvars[Cvar_OldPlayerMatchMode]  = CreateConVar("All_round_old_player_match_mode", "1", "=== What returning players' factions are recorded by (1: Steamid | 2: IP (for cracked servers) | 0: off) === ", CVAR_FLAGS, true, 0.0, true, 2.0);

    // ---- Equipment distribution ----
    g_eWeapon[0].Flags                 = CreateConVar("All_round_give_slot0", "0", "=== What primary weapon to give ===  \n=== 0: none | 131071: all | 7: SMG | 1560: shotgun | 30720: sniper | 31: Tier1 | 32736: Tier2 | 98304: M60/grenade launcher === ", CVAR_FLAGS);
    g_eWeapon[1].Flags                 = CreateConVar("All_round_give_slot1", "0", "=== What secondary weapon to give ===  \n=== 0: none | 131071: all (if a melee weapon is selected and it is not unlocked on the current map, a random one will be given) === ", CVAR_FLAGS);
    g_eWeapon[2].Flags                 = CreateConVar("All_round_give_slot2", "0", "=== What throwable to give ===  \n=== 0: none | 7: all === ", CVAR_FLAGS);
    g_eWeapon[3].Flags                 = CreateConVar("All_round_give_slot3", "0", "=== What healing item to give ===  \n=== 0: none | 15: all === ", CVAR_FLAGS);
    g_eWeapon[4].Flags                 = CreateConVar("All_round_give_slot4", "0", "=== What pills to give ===  \n=== 0: none | 3: all === ", CVAR_FLAGS);
    g_hCvars[Cvar_GiveType]            = CreateConVar("All_round_give_type", "0", "=== How players are given equipment ===  \n=== 0: none 1: the settings of each slot | 2: average quality of the primary weapons of other living survivors (primary weapon only; secondary weapons still follow the slot settings) === ", CVAR_FLAGS);
    g_hCvars[Cvar_GiveTime]            = CreateConVar("All_round_give_time", "1", "=== When players are given equipment ===  \n=== 0: every time they spawn | 1: only when this plugin creates a Bot === ", CVAR_FLAGS);

    // ---- Auto-move AFK players to spectators ----
    // Note: this item [deliberately does not use CVAR_FLAGS(FCVAR_NOTIFY)]:
    //   FCVAR_NOTIFY broadcasts every value change to chat, and this plugin on load/unload
    //   rewrites it (locks it to 0 / restores the original value); with NOTIFY this would spam hints on load/unload.
    //   The other All_round_* cvars keep NOTIFY (they rarely change in normal operation, and this lets admins notice).
    g_hCvars[Cvar_AfkTimeoutOverride]  = CreateConVar("All_round_director_afk_timeout", "45", "=== How many seconds of inactivity before a player is moved to spectators (0: disables the feature) === ", FCVAR_NONE, true, 0.0);

    // ---- AFK kick system ----
    g_hCvars[Cvar_KickAfk]             = CreateConVar("All_round_afk_kick", "2", "=== Enable idle-timeout kicks for regular players or admins (master switch; when disabled the command switch is also unavailable) (0: disabled | 1: enabled (admins immune) | 2: enabled (including admins)) === ", FCVAR_NOTIFY);
    g_hCvars[Cvar_KickAfkSwitch]       = CreateConVar("All_round_afk_kick_switch", "1", "=== Set whether automatic kicks for players or admins are on or off by default? (use the command !timer to turn it off or on) (0: off | 1: on) === ", FCVAR_NOTIFY);
    g_hCvars[Cvar_KickPlayerTime]      = CreateConVar("All_round_afk_player_kick_time", "600", "=== Set the idle-timeout kick time for regular players (seconds, values below 300 are not recommended) === ", FCVAR_NOTIFY);
    g_hCvars[Cvar_KickAdminTime]       = CreateConVar("All_round_afk_player_kick_time_admin", "1800", "=== Set the idle-timeout kick time for admins (seconds, values below 300 are not recommended) === ", FCVAR_NOTIFY);

    // ---- Character arrangement ----
    g_hCvars[Cvar_SetLeast]            = CreateConVar("All_round_setleast", "1", "=== Whether to keep survivor characters non-duplicated as much as possible when removing survivors (0: no | 1: yes) === \n=== Requires l4d2_survivor_identity_manager and l4d2_survivor_identity_setleast === ", CVAR_FLAGS, true, 0.0, true, 1.0);

    // ---- Debug ----
    // Controls plugin-internal diagnostic logs ([Scenario]/[OldPhase]/[InitialSpectator]/[StartupBots]/[NewPlayer]/[Join2]/
    // [ChangeTeam]/[PlayerTeam]/[SpawnCheck]/[SafeArea]/[Unify]/[AFK]/[ForceGoAway]/[EnsureBot], etc.;
    // startup/error-level messages are excluded).
    // Set to 1 when troubleshooting; set to 0 in normal operation to avoid log spam.
    // Note: error messages such as plugin load failures and missing natives are not controlled by this switch and are always output.
    g_hCvars[Cvar_DebugLog]            = CreateConVar("All_round_debug_log", "0", "=== Whether to output plugin debug logs (0: off (normal operation) | 1: on (use when troubleshooting)) === ", CVAR_FLAGS, true, 0.0, true, 1.0);

    // Bind the CVar change callback uniformly
    for (int i = 0; i < view_as<int>(Cvar_Max); i++)
        g_hCvars[i].AddChangeHook(OnCvarChanged);

    // Initialize cached values
    UpdateCvars();
}

/**
 * Uniformly update all CVar cached values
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
// Translation output helpers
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
 * Broadcast the AFK kick message with a time string localized for each recipient.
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
 * Debug log output (controlled by All_round_debug_log)
 * Most diagnostic logs inside the plugin go through here and are controlled by the same switch; each module uses
 * prefixes such as [Scenario]/[OldPhase]/[InitialSpectator]/[NewPlayer]/[Unify] to distinguish them.
 * Startup-phase/error messages (load failure, missing native, unavailable hook, data layout warnings, etc.)
 * must not use this function; call PrintToServer/LogError directly so they stay visible.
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
 * Every frame: detect the safe-area -> non-safe-area transition and notify, and advance returning-player Bot search and assignment countdown hints
 */
public void OnGameFrame()
{
    if (g_bPluginShuttingDown)
        return;

    // Check each frame whether survivors have left the safe area; notify everyone only at the false -> true transition
    CheckSafeAreaTransition();
    // Use NavArea spawn attributes to pre-validate this map's start (only runs during the returning-player restriction phase)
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

        // New-player assignment search hint (at most 10 seconds)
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
 * Sends the vanilla "hold X to play as XXX" prompt
 *
 * [Engine implementation] CTerrorPlayer::GoAwayFromKeyboard (server_srv.so 2243 @0x9a2330)
 *   calls vtbl+1408 -- i.e. CBasePlayer::ShowViewPortPanel(@0x79a9b0):
 *
 *       CRecipientFilter filter; filter.AddRecipient(this); filter.MakeReliable();
 *       UserMessageBegin(&filter, "VGUIMenu");
 *       MessageWriteString(panelName);      // "takeover_survivor_bar"
 *       MessageWriteByte(bShow);            // 1
 *       MessageWriteByte(nSubKeys);         // 1
 *       MessageWriteString(keyName);        // "character"
 *       MessageWriteString(value);          // the value is written as a [string]
 *       MessageEnd();
 *
 *   -> The vanilla prompt is a **VGUIMenu** usermessage, panel name takeover_survivor_bar,
 *     and the character parameter is sent as a string.
 *     It is replicated here with the exact same field order.
 *
 * @param client  hint recipient
 * @return        true=already sent
 */
bool TrySendTakeoverPrompt(int client)
{
    Handle bf = StartMessageOne("VGUIMenu", client);
    if (bf == null)
    {
        DebugLog("[TakeoverPrompt] client=%d StartMessageOne(VGUIMenu) failed", client);
        return false;
    }

    char sChar[8];
    IntToString(GetEntProp(client, Prop_Send, "m_survivorCharacter"), sChar, sizeof sChar);

    BfWriteString(bf, "takeover_survivor_bar");    // Panel name
    BfWriteByte(bf, 1);                            // show = 1
    BfWriteByte(bf, 1);                            // number of params = 1
    BfWriteString(bf, "character");                // key
    BfWriteString(bf, sChar);                      // value (engine reads it with GetString, so it must be a string)
    EndMessage();

    DebugLog("[TakeoverPrompt] client=%d sent VGUIMenu(takeover_survivor_bar) character=%s",
             client, sChar);
    return true;
}

/**
 * Whether this is a living survivor that can serve as the starting point of the initial spectator view
 */
bool IsInitialSpectatorTargetValid(int target)
{
    return (target >= 1 && target <= MaxClients && IsClientInGame(target)
            && GetClientTeam(target) == TEAM_SURVIVOR && IsPlayerAlive(target));
}

/**
 * Whether the client is currently in the opening locked state (CBasePlayer::LockPlayerInPlace).
 *
 * Engine CDirectorSessionManager (director_min_start_players, default 1):
 *   player_connect_full -> OnPlayerFullyConnected -> LockPlayerInPlace():
 *       FL_GODMODE|FL_FROZEN, m_iPlayerLocked=1, MoveType=NONE
 *   With the default configuration, about 3 seconds after the opening, UnfreezeTeam() calls UnlockPlayer() on all players;
 *   The PlayerCollector DEAD set includes spectators, and UnlockPlayer() internally calls
 *   SetMoveType(MOVETYPE_WALK) -- if the initial spectator view is set before unfreezing,
 *   MOVETYPE_OBSERVER gets overwritten to WALK, which shows up as m_iObserverMode=6 but move=2.
 *
 * Note: this function only checks the client's own lock flag/frozen flag and no longer uses
 * CTerrorPlayerResource::m_isTeamFrozen (that netprop only refreshes every 0.1 seconds,
 * so it may still hold the old value at the instant of unfreezing, wrongly treating a player who joined after unfreezing as needing to wait for UnlockPlayer).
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
 * Prepare the "first spectator on this connection" flag; initialize only once and do not overwrite the pending/full
 * state already set by Event/ConnectFull.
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
 * Finds a coop/campaign-usable info_survivor_position.
 *
 * Selection rules (targetname is NOT read; map authors can name it freely, so it is unreliable):
 *   1) Exclude mode-specific positions whose GameMode is not coop/realism (e.g. survival/scavenge);
 *   2) If Left4DHooks provides the nav-area natives, require the nearest nav area to have SPAWN_CHECKPOINT
 *      (matching the engine's GetPlayerSpawnPosition filter for general survivor positions);
 *   3) If no checkpoint position is found, return 0 so the caller falls back to info_player_start.
 *
 * Only when an old Left4DHooks lacks the nav-area natives does this degrade to returning the first general position.
 *
 * @return usable info_survivor_position entity index, or 0
 */
int FindCoopSurvivorSpawnPosition()
{
    bool hasNavSupport = (GetFeatureStatus(FeatureType_Native, "L4D_GetNearestNavArea") == FeatureStatus_Available)
                      && (GetFeatureStatus(FeatureType_Native, "L4D_GetNavArea_SpawnAttributes") == FeatureStatus_Available);
    if (!hasNavSupport)
        DebugLog("[InitialSpectator] Left4DHooks lacks the nav-area natives; info_survivor_position selection degrades to class name/GameMode only");

    int firstGeneral = 0;
    int ent = -1;
    while ((ent = FindEntityByClassname(ent, "info_survivor_position")) != -1)
    {
        // GameMode is the CSurvivorPosition engine keyfield; empty = general position, survival/scavenge = mode-specific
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
 * When there is no living survivor on the field, teleport the spectator client's actual position to the map start (survivor spawn point).
 * Only handled once, with no later retries.
 *
 * Spawn-point priority:
 *   1) General/non-mode-specific info_survivor_position (prefer nav checkpoint areas);
 *   2) info_player_start / info_player_start_red / info_player_start_blue;
 *   3) If none exist, keep the current position in ROAMING.
 */
void TeleportInitialSpectatorToStart(int client)
{
    int spawn = FindCoopSurvivorSpawnPosition();
    if (spawn > 0)
    {
        DebugLog("[InitialSpectator] client=%d no living survivor: selected info_survivor_position entity=%d as the survivor spawn point",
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
            DebugLog("[InitialSpectator] client=%d no living survivor: no usable info_survivor_position found; falling back to general spawn entity=%d",
                     client, spawn);
    }

    if (spawn <= 0)
    {
        DebugLog("[InitialSpectator] client=%d no living survivor and no survivor spawn point entity found; keeping current position in ROAMING", client);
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

    DebugLog("[InitialSpectator] client=%d no living survivor: teleported to survivor spawn point spawn=%d(%s) pos=%.0f %.0f %.0f",
             client, spawn, spawnClass, pos[0], pos[1], pos[2]);
}

/**
 * After the opening unfreeze, if the first spectator has already been auto-attached to a Bot (idle state), skip the initial ROAMING view
 * and instead resync the observer state through the engine's CBasePlayer::SetObserverMode:
 *   - keep the HumanSpectator binding (do not call SetHumanSpec/ResetHumanSpectator);
 *   - first align m_hObserverTarget to the bound Bot, then let the engine set the target and MoveType;
 *   - in CHASE(5)/IN_EYE(4)/ROAMING(6) modes the engine calls SetMoveType(MOVETYPE_OBSERVER),
 *     which fixes the move=2 caused by UnlockPlayer unconditionally calling SetMoveType(WALK).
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
        mode = OBSERVER_MODE_CHASE;    // expected mode for auto-idle attachment to a Bot

    int currentTarget = GetEntPropEnt(client, Prop_Send, "m_hObserverTarget");
    if (currentTarget != bot)
        SetEntPropEnt(client, Prop_Send, "m_hObserverTarget", bot);

    // Engine's proper interface: CHASE/IN_EYE/ROAMING calls SetObserverTarget(current) + SetMoveType(OBSERVER)
    SetPlayerObserverMode(client, mode);

    MoveType move = GetEntityMoveType(client);
    if (move != MOVETYPE_OBSERVER)
    {
        // Fallback only when SDKCall is unavailable/did not take effect, with an explicit log
        SetEntityMoveType(client, MOVETYPE_OBSERVER);
        DebugLog("[InitialSpectator] client=%d after engine SetObserverMode(%d), move is still %d; wrote MOVETYPE_OBSERVER as a fallback (bindBot=%d trigger=%s)",
                 client, mode, view_as<int>(move), bot, trigger);
    }

    int finalMode   = HasEntProp(client, Prop_Send, "m_iObserverMode")
                    ? GetEntProp(client, Prop_Send, "m_iObserverMode") : -1;
    int finalTarget = GetEntPropEnt(client, Prop_Send, "m_hObserverTarget");
    DebugLog("[InitialSpectator] client=%d auto-attached to Bot=%d after opening unfreeze: skipping initial ROAMING view, resyncing observer state via engine SetObserverMode(%d) (mode=%d move=%d target=%d; keeping HumanSpectator binding; trigger=%s)",
             client, bot, mode, finalMode, view_as<int>(GetEntityMoveType(client)), finalTarget, trigger);
}

/**
 * One-shot initial spectator view handling:
 *   - only handles players who were placed into spectator #1 on first join and have not been consumed yet;
 *   - with a living survivor: set m_hObserverTarget + StartObserverMode(ROAMING),
 *     the camera sits behind the target and free flight is preserved;
 *   - without a living survivor: clear the engine's forced observer mode, re-enter ROAMING, then actually teleport to the map start (survivor spawn point);
 *   - does not touch the HumanSpectator binding, does not retry, and keeps no guard timer.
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

    // Already bound/pending attachment/already assigned: hand off to the normal assignment, takeover and idle flows
    int  idleBot          = GetBotOfIdlePlayer(client);
    bool boundOrAssigned  = (idleBot != 0 || g_iPendingBot[client] != 0 || HasTag(client, TAG_ASSIGNED));
    if (boundOrAssigned)
    {
        // Already auto-assigned/attached but still in the opening lock: must wait for UnlockPlayer Post;
        // if skipped now, the subsequent UnlockPlayer overwrites MoveType back to WALK(2).
        if (!forceReady && IsInitialSpectatorLocked(client) && g_bInitialUnlockHookReady)
        {
            DebugLog("[InitialSpectator] client=%d attached/assigned (Bot=%d) but still in the opening lock; waiting for UnlockPlayer Post to sync observer state (%s)",
                     client, idleBot, trigger);
            return;
        }

        // Auto-attached to a Bot during freezing: skip the initial ROAMING view and use engine SetObserverMode
        // to resync observer state (keeping the HumanSpectator binding) and fix UnlockPlayer's WALK overwrite.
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
            // Wait for CBasePlayer::UnlockPlayer Post; no timer, no retry
            DebugLog("[InitialSpectator] client=%d still in the opening freeze/lock; waiting for UnlockPlayer Post for one-shot handling (%s)",
                     client, trigger);
            return;
        }
        DebugLog("[InitialSpectator] client=%d in the opening freeze but the UnlockPlayer hook is unavailable; applying a one-shot best-effort setup (%s)",
                 client, trigger);
    }

    // Consume once: whether a target exists or not, no retries/guards afterwards
    g_bInitialSpectatorFlow[client] = false;
    g_bInitialSpectatorPending[client] = false;

    // If player_connect_full could not bootstrap (e.g. a guard was still active at that moment),
    // try once more before the initial view; after a successful spawn the target scan picks a survivor Bot.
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
            // ★ No-survivor fallback path:
            //   1) leave observer mode, clearing the engine's m_bForcedObserverMode;
            //   2) re-enter ROAMING (target=0, so no JumptoPosition);
            //   3) finally TeleportEntity to the spawn point, ensuring the map start/spawn point is the final position.
            //   Otherwise the engine's CheckObserverSettings, after a transition placeholder or once a survivor appears,
            //   will SetObserverTarget automatically and jump the ROAMING camera behind the target (-64 offset),
            //   so the player's actual pos ends up at -64 0 0 / near the origin.
            SDKCall(g_hSDK_CBasePlayer_StopObserverMode, client);
            SDKCall(g_hSDK_CBasePlayer_StartObserverMode, client, OBSERVER_MODE_ROAMING);
            fallbackReentered = true;
            DebugLog("[InitialSpectator] client=%d no living survivor: cleared forced observer mode and re-entered ROAMING; about to teleport to the survivor spawn point (trigger=%s)",
                     client, trigger);
            TeleportInitialSpectatorToStart(client);
        }
        else
        {
            // Original-path fallback when the platform lacks the StopObserverMode signature
            TeleportInitialSpectatorToStart(client);
        }
    }

    if (!fallbackReentered)
    {
        if (g_hSDK_CBasePlayer_StartObserverMode != null)
        {
            // StartObserverMode internally calls SetObserverMode:
            //   - with a target, JumptoPosition 64 units behind the target's eye position;
            //   - in ROAMING the target is kept and the player can still fly freely;
            //   - adds FSOLID_NOT_SOLID.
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
    DebugLog("[InitialSpectator] client=%d entity check after initial view: playerOrigin=%.0f %.0f %.0f target=%d mode=%d move=%d (trigger=%s)",
             client, playerOrigin[0], playerOrigin[1], playerOrigin[2], finalTarget, finalMode,
             view_as<int>(GetEntityMoveType(client)), trigger);

    if (finalMode != OBSERVER_MODE_ROAMING)
    {
        DebugLog("[InitialSpectator] client=%d initial spectator view did not enter ROAMING: mode=%d move=%d target=%d spec_allowroaming=%s (trigger=%s)",
                 client, finalMode, view_as<int>(GetEntityMoveType(client)), finalTarget,
                 hasAllowRoam ? allowRoam : "not reported", trigger);
        return;
    }

    DebugLog("[InitialSpectator] client=%d initial spectator view completed in one shot: target=%d mode=%d move=%d spec_allowroaming=%s (trigger=%s; HumanSpectator binding untouched)",
             client, finalTarget, finalMode, view_as<int>(GetEntityMoveType(client)),
             hasAllowRoam ? allowRoam : "not reported", trigger);
}

/**
 * Entry point for the first-join spectator: triggers only once, with no delay/guard timer.
 *   - player_connect_full not received yet: set pending and decide after the fully-connected event;
 *   - fully connected: let TryQueueInitialSpectatorAfterConnect decide whether to wait for UnlockPlayer
 *     or do a one-shot RequestFrame handling.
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

    // ★ Note: the engine's CBasePlayer::ChangeTeam() calls FireEvent("player_team")
    //   before actually updating team membership/GetClientTeam() (player.cpp L7892-7925).
    //   So calling GetClientTeam() synchronously in the Event_PlayerTeam callback may still return the old 0;
    //   do not early-return here on GetClientTeam()==TEAM_SPECTATOR, or the whole initial view flow
    //   would be silently skipped.
    //   Here only set pending based on the event itself; the real team/binding checks go in the next frame or in
    //   ApplyInitialSpectatorOnce() from UnlockPlayer Post.
    bool lockedProp = HasEntProp(client, Prop_Data, "m_iPlayerLocked")
                   && GetEntProp(client, Prop_Data, "m_iPlayerLocked") != 0;
    bool frozenFlag = (GetEntityFlags(client) & FL_FROZEN) != 0;
    DebugLog("[InitialSpectator] client=%d first-join spectator opening state: full=%d locked=%d frozenFlag=%d hook=%d (%s)",
             client, g_bClientFullyConnected[client], lockedProp, frozenFlag,
             g_bInitialUnlockHookReady, trigger);

    // Already locked means player_connect_full/OnPlayerFullyConnected has already happened;
    // even if the event flag was not set for some reason, we can go straight to the "wait for UnlockPlayer" branch.
    if (!g_bClientFullyConnected[client] && !IsInitialSpectatorLocked(client))
    {
        DebugLog("[InitialSpectator] client=%d not fully connected yet: waiting for player_connect_full for one-shot handling (%s)",
                 client, trigger);
        return;
    }

    TryQueueInitialSpectatorAfterConnect(client, trigger);
}

/**
 * The first-join spectator has completed player_connect_full (or the first spectator event occurs after full connection):
 *   - if in the opening lock, wait for UnlockPlayer Post;
 *   - otherwise RequestFrame and handle once one frame later.
 * If the player_connect_full hook runs before the engine lock, this function queues a Frame first;
 * on the next frame the Frame handler sees the lock and still waits for UnlockPlayer without setting early.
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
    DebugLog("[InitialSpectator] client=%d fully connected: locked=%d frozenFlag=%d hook=%d (%s)",
             client, lockedProp, frozenFlag, g_bInitialUnlockHookReady, trigger);

    if ((lockedProp || frozenFlag) && g_bInitialUnlockHookReady)
    {
        DebugLog("[InitialSpectator] client=%d first-join spectator is in the opening lock: waiting for UnlockPlayer Post for one-shot handling (%s)",
                 client, trigger);
        return;
    }

    RequestFrame(Frame_InitialSpectatorView, client);
    DebugLog("[InitialSpectator] client=%d first-join spectator: scheduled one-shot handling on the next frame (%s)",
             client, trigger);
}

void Frame_InitialSpectatorView(int client)
{
    if (client < 1 || client > MaxClients)
        return;
    ApplyInitialSpectatorOnce(client, false, "Frame_InitialSpectatorView");
}

/**
 * Opening unfreeze (CDirectorSessionManager::UnfreezeTeam -> CBasePlayer::UnlockPlayer)
 * Set the initial spectator view only after it completes, avoiding UnlockPlayer's SetMoveType(MOVETYPE_WALK)
 * overwriting the free-flight state. This is the root-cause fix for the move=2 issue.
 */
MRESReturn DD_CBasePlayer_UnlockPlayer_Post(int pThis, DHookReturn hReturn)
{
    if (pThis >= 1 && pThis <= MaxClients)
        ApplyInitialSpectatorOnce(pThis, true, "UnlockPlayer Post");
    return MRES_Ignored;
}

/**
 * Set the player's observer mode through the engine's proper interface.
 *
 * Going through CBasePlayer::SetObserverMode sends the client the observer-HUD switch message,
 * which is why the client then shows the vanilla "hold X to play as XXX" prompt.
 * Writing the m_iObserverMode network property directly cannot achieve this.
 *
 * @param client  Target player
 * @param mode    Observer mode (4=IN_EYE first person; 5=CHASE follow; 6=ROAMING free look)
 */
void SetPlayerObserverMode(int client, int mode)
{
    if (g_hSDK_CBasePlayer_SetObserverMode == null)
    {
        // Fallback: when SDKCall is unavailable, fall back to writing the property (the client will not show the takeover prompt)
        SetEntProp(client, Prop_Send, "m_iObserverMode", mode);
        return;
    }

    SDKCall(g_hSDK_CBasePlayer_SetObserverMode, client, mode);
}

/**
 * Diagnostic: print each player's collision-related state (to investigate "ghost entities")
 *
 * Output fields:
 *   team   : current team (0=unassigned 1=spectator 2=survivor 3=infected)
 *   solid  : m_nSolidType (0=SOLID_NONE 2=SOLID_BBOX 6=SOLID_VPHYSICS)
 *   flags  : m_usSolidFlags (4 = FSOLID_NOT_SOLID)
 *   group  : m_CollisionGroup (1=DEBRIS 5=PLAYER)
 *   specUid: m_humanSpectatorUserID (non-zero means this entity is occupied/reserved by some userid)
 *   move   : MoveType (10 = MOVETYPE_OBSERVER)
 *   obs    : m_iObserverMode (4=IN_EYE 5=CHASE 6=ROAMING)
 */
public Action Cmd_CollState(int client, int args)
{
    PrintToServer("===== sm_collstate =====");
    PrintToServer("Fields: team=team, solid=collision type, flags=collision flags, group=collision group, specUid=idle-bound userid, move=MoveType, obs=observer mode");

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
                      i, name, IsFakeClient(i) ? "(bot)" : "(player)",
                      team, solid, flags, group, specUid,
                      GetEntityMoveType(i),
                      HasEntProp(i, Prop_Send, "m_iObserverMode") ? GetEntProp(i, Prop_Send, "m_iObserverMode") : -1);
    }

    return Plugin_Handled;
}

/**
 * Diagnostic: print each player's AFK state (to investigate the "auto-idle after respawn" check)
 *
 * Controlled by All_round_debug_log: when 0, only a chat hint is shown and no details are output.
 * Output fields:
 *   client     : client index
 *   team/alive : current team and whether alive
 *   deadLast   : g_bWasDead, whether the player was a dead survivor at the last AFK check
 *   idleOnRespawn: g_bAfkAtDeath, flag set when inactivity during death reached the threshold and the player should auto-idle after respawn
 *   elapsed/threshold: now - g_fLastActiveTime / All_round_director_afk_timeout
 * Only when "idleOnRespawn=1" does idling execute at the moment of respawn; the elapsed value itself is reset at respawn by the view switch.
 */
public Action Cmd_AfkState(int client, int args)
{
    // Diagnostic output is controlled by All_round_debug_log (consistent with other debug logs)
    if (g_iCvars[Cvar_DebugLog] == 0)
    {
        if (client > 0 && IsClientInGame(client))
            TChat(client, "", "AfkDiagOff");
        return Plugin_Handled;
    }

    int   threshold = g_iCvars[Cvar_AfkTimeoutOverride];
    float now       = GetEngineTime();

    PrintToServer("===== sm_afk_state =====");
    PrintToServer("Threshold (All_round_director_afk_timeout) = %d%s",
                  threshold, (threshold <= 0) ? " (0: AFK auto-move to spectator disabled)" : "");
    PrintToServer("Timer = %s", (g_hAfkCheckTimer != null) ? "running" : "stopped");
    PrintToServer("Fields: client / team / alive / deadLast / idleOnRespawn / elapsed/threshold");

    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || IsFakeClient(i))
            continue;

        float elapsed = (g_fLastActiveTime[i] == 0.0) ? -1.0 : (now - g_fLastActiveTime[i]);

        PrintToServer("client=%2d team=%d alive=%d deadLast=%d idleOnRespawn=%d elapsed=%.1f/%d%s",
                      i, GetClientTeam(i), IsPlayerAlive(i),
                      g_bWasDead[i] ? 1 : 0, g_bAfkAtDeath[i] ? 1 : 0,
                      elapsed, threshold,
                      g_bAfkAtDeath[i] ? " ← flagged: auto-idle after respawn" : "");
    }

    return Plugin_Handled;
}

// ============================================================================
// Player tag operations
//
// The returning-player handling module and the new-player handling module share one set of tag bits:
//   Returning player: returning-player processing finished
//   New player: survivor assignment attempted / infected assignment attempted / assignment succeeded
// A player carrying the "returning player processed" tag is never handled by the new-player handling module.
// ============================================================================

/** Whether this player carries the specified tag */
bool HasTag(int client, int tag)
{
    if (client < 1 || client > MaxClients)
        return false;
    return (g_iTags[client] & tag) != 0;
}

/** Set a tag (not set again if it already exists) */
void SetTag(int client, int tag)
{
    if (client < 1 || client > MaxClients)
        return;
    g_iTags[client] |= tag;
}

/**
 * Clear all tags of a single player
 */
void ClearTags(int client)
{
    if (client < 1 || client > MaxClients)
        return;
    g_iTags[client] = 0;
}

/** Clear the tags of all players (called on OnMapEnd / plugin unload) */
void ClearAllPlayerTags()
{
    for (int i = 1; i <= MaxClients; i++)
        g_iTags[i] = 0;
}

/**
 * Count how many returning players need handling during the "returning-player handling phase"
 *
 * [The criterion MUST use IsClientConnected, not IsClientInGame]
 *   This server sets director_unfreeze_time / director_transition_timeout both to 0,
 *   so players enter immediately once the map finishes loading, and at that moment a slow-connecting player [may not yet appear
 *   in the connection list] -- using IsClientInGame treats them as "nonexistent", with these consequences:
 *     - remaining is undercounted -> Timer_OldPhaseCheck wrongly decides "all handled" -> wraps up early
 *       (measured: when a slow-connecting player has not joined yet, handling ends early because everything is considered done)
 *     - FinishOldPhase then clears the tags of returning players who have not joined yet,
 *       so after joining they are no longer recognized as returning players and go through the new-player flow -> headcount skew -> Bots kicked, equipment lost
 *   With IsClientConnected, a connecting returning player counts as "unfinished",
 *   so the handling phase waits until they join or the All_round_old_process_check_time cap is reached.
 *   (The same criterion is noted above RemoveOfflineOldPlayers)
 *
 * @param includeFinished true=include already-finished ones (for logging)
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
 * The effective total number of survivors.
 * The value of target_number_of_players itself is not rewritten:
 *   when both number and target are configured, the larger of the two is used as the effective survivor total.
 */
int GetEffectiveSurvivorTarget()
{
    int configured = g_iCvars[Cvar_SurvivorTarget];
    int humanCap   = g_iCvars[Cvar_MaxSurvivor];
    return configured > humanCap ? configured : humanCap;
}

/**
 * Force-sync the engine's survivor_limit to the "effective target".
 * number_of_players only limits real players, but when it exceeds target the effective survivor total follows number.
 */
void SyncSurvivorLimitToTarget()
{
    int target           = GetEffectiveSurvivorTarget();
    g_bLockSurvivorCvar  = true;
    g_cSurLimit.IntValue = target;
    g_bLockSurvivorCvar  = false;
}

/**
 * Watch for external modification of the game's native survivor_limit
 * Prevent other plugins or admins from changing survivor_limit directly and causing a mismatch with the effective target
 * (effective target = GetEffectiveSurvivorTarget(), i.e. the larger of number_of_players and target)
 */
void OnSurvivorLimitChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
    if (g_bLockSurvivorCvar)
        return;

    SyncSurvivorLimitToTarget();
}

// ==================== Command callbacks ====================

/**
 * sm_away - switch to spectator (with delay)
 * Only survivors or infected may use it; spectators get a prompt that they are already spectators
 */
Action Cmd_Away(int client, int args)
{
    if (!client || !IsClientInGame(client) || IsFakeClient(client))
        return Plugin_Handled;

    // Map-change restoration phase: block all players from using plugin commands
    if (IsOldPhaseRestrictionActive())
    {
        TPrintCenter(client, "AssignWait");
        return Plugin_Handled;
    }

    // Idle player: detach from the attached survivor Bot and become a full spectator
    // Like rygive: take over the Bot first, then move to spectator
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
        // No cooldown, execute immediately
        g_bAutoTeamChange[client] = true;
        ChangeClientTeam(client, TEAM_SPECTATOR);
        PrintSpectatorHint(client);
    }
    else
    {
        // Cooldown set, execute after a delay and show the wait time
        TPrintHint(client, "SwitchSpectator", delay);
        CreateTimer(delay, Timer_Away, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
    }

    return Plugin_Handled;
}

/**
 * sm_away delayed-execution timer
 * Move the player from survivor/infected back to spectator
 */
Action Timer_Away(Handle timer, int userid)
{
    int client = GetClientOfUserId(userid);
    if (!client || !IsClientInGame(client))
        return Plugin_Stop;

    // Idle player: detach from the attached survivor Bot
    // Like rygive: take over the Bot first, then move to spectator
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
 * sm_join - auto-assign a team
 * - Spectator (non-idle): prefer survivors while survivor Bots are not all dead; if all survivor Bots are dead and infected has a free slot, prefer infected;
 *   if both are full, show a prompt
 * - Non-spectator/idle: hand off to Cmd_Join2 for the existing logic
 */
Action Cmd_JoinAuto(int client, int args)
{
    if (!client || !IsClientInGame(client) || IsFakeClient(client))
        return Plugin_Handled;

    // Map-change restoration phase: block all players from using plugin commands
    if (IsOldPhaseRestrictionActive())
    {
        TPrintCenter(client, "AssignWait");
        return Plugin_Handled;
    }

    // Non-spectator (or idle): hand off to Cmd_Join2 for the existing logic
    if (GetClientTeam(client) != TEAM_SPECTATOR || GetEffectiveFaction(client) == TEAM_IDLE)
        return Cmd_Join2(client, args);

    // Spectator (non-idle): auto-assign a team
    if (!CheckCooldown(client))
        return Plugin_Handled;

    int   maxSurvivor  = g_iCvars[Cvar_MaxSurvivor];
    int   maxInfected  = g_iCvars[Cvar_MaxInfected];
    float delay        = g_fCvars[Cvar_Cooldown];

    bool  survivorFull = (GetSurvivorPlayerCount() >= maxSurvivor);
    bool  infectedFull = (maxInfected <= 0 || GetInfectedPlayerCount() >= maxInfected);

    // Both teams full: stay in spectator, show the black-and-white prompt box
    if (survivorFull && infectedFull)
    {
        TPrintCenter(client, "BothFull");
        return Plugin_Handled;
    }

    // 1. Survivor team not full
    if (!survivorFull)
    {
        // Check whether all survivor Bots are dead
        if (AreAllSurvivorBotsDead())
        {
            // All Bots dead: prefer joining infected (if not full)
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

            // Infected also full: take over a dead survivor Bot
            if (delay <= 0.0)
                ExecuteJoin2(client);
            else
            {
                TPrintHint(client, "JoinSurvivor", delay);
                CreateTimer(delay, Timer_Join2, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
            }
            return Plugin_Handled;
        }

        // A living Bot exists: take over the survivor Bot normally
        if (delay <= 0.0)
            ExecuteJoin2(client);
        else
        {
            TPrintHint(client, "JoinSurvivor", delay);
            CreateTimer(delay, Timer_Join2, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
        }
        return Plugin_Handled;
    }

    // 2. Survivors full, infected not full: join infected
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
 * sm_join2 - Join survivors
 * Smartly determines the player state:
 * - Dead survivor: first switch to spectator to clear the dead state, then take over a living Bot (never a dead Bot)
 * - Spectator: check the player limit and free Bots; when needed, ExecuteJoin2 creates a Bot first and then takes it over
 */
Action Cmd_Join2(int client, int args)
{
    if (!client || !IsClientInGame(client) || IsFakeClient(client))
        return Plugin_Handled;

    // Map-change restoration phase: block all players from using plugin commands
    if (IsOldPhaseRestrictionActive())
    {
        TPrintCenter(client, "AssignWait");
        return Plugin_Handled;
    }

    // If the player is a dead survivor: first switch to spectator to clear the dead state, then take over a living Bot; never a dead Bot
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

        // First switch to spectator to clear the dead state, then find and take over a living Bot again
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

    // Spectator joining survivors logic
    if (GetClientTeam(client) != TEAM_SPECTATOR)
    {
        TPrintHint(client, "OnlySpectator");
        return Plugin_Handled;
    }

    if (!CheckCooldown(client))
        return Plugin_Handled;

    int maxSurvivor = g_iCvars[Cvar_MaxSurvivor];
    // Limit logic: block joining when the real player count has reached the total player limit (Bots automatically make room for real players)
    if (GetSurvivorPlayerCount() >= maxSurvivor)
    {
        TPrintCenter(client, "SurvivorFull");
        return Plugin_Handled;
    }

    // No longer pre-reject the "no free/dead Bot" case here; hand it to ExecuteJoin2 uniformly:
    //   - below the survivor limit, round started, engine not in the transition Bot restore period -> backfill a Bot first, then take over;
    //   - otherwise ExecuteJoin2 shows the corresponding hint.
    // Whether joining is possible depends on the player limit, round state, and engine transition state, not on "whether a survivor is already on the field"
    // or the scenario name; otherwise, after clearing all Bots, sm_join/sm_join2 could no longer join survivors.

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
 * Execute join survivor logic
 * Uses L4D_SetHumanSpec + L4D_TakeOverBot so a spectator takes over a Bot
 */
void ExecuteJoin2(int client)
{
    if (!client || !IsClientInGame(client))
        return;

    // Map-change / chapter-end returning-player handling phase: block joining survivors / grabbing a Bot; wait for handling to end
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
        // Try to take over a dead Bot
        bot = FindDeadSurvivorBot();
        if (bot)
        {
            TakeOverDeadBot(client, bot);
            TDelayedHint(client, "JoinedSurvivor");
            return;
        }

        // No free/dead Bot to take over: when the following conditions hold, backfill a survivor Bot and then take over:
        //   1) the round has started (entities/clients are ready);
        //   2) the engine is not in the "transition Bot restore" window (IsInTransition and SavedSurvivorBotsCount>0),
        //      avoiding collisions with the Bots the engine restores from the previous chapter's save and avoiding exceeding the player/character limits;
        //   3) the survivor team (including Bots/idle players) has not reached the target limit.
        //
        // Safety should depend on "whether the engine is still restoring Bots + whether the player count is full", not on the scenario name,
        // otherwise after all Bots are kicked, sm_join/sm_join2 could not create and take over a Bot.
        if (!g_bRoundStart)
        {
            TPrintHint(client, "NoFreeBot");
            DebugLog("[Join2] client=%d round has not started yet; not creating a survivor Bot for now", client);
            return;
        }

        if (PrepRestoreBots())
        {
            TPrintHint(client, "NoFreeBot");
            DebugLog("[Join2] client=%d engine is restoring transition Bots (PrepRestoreBots=1); not creating a survivor Bot for now", client);
            return;
        }

        int survivorTarget = GetEffectiveSurvivorTarget();
        int survivorNow    = GetTeamPlayers(TEAM_SURVIVOR, true);
        if (survivorNow >= survivorTarget)
        {
            TPrintHint(client, "NoFreeBot");
            DebugLog("[Join2] client=%d survivor team is full (%d/%d); cannot create another Bot",
                     client, survivorNow, survivorTarget);
            return;
        }

        SpawnExtraSurBot();
        bot = FindFreeSurvivorBot();
        if (!bot)
        {
            TPrintHint(client, "NoFreeBot");
            DebugLog("[Join2] client=%d failed to backfill a survivor Bot (team=%d/%d)",
                     client, GetTeamPlayers(TEAM_SURVIVOR, true), survivorTarget);
            return;
        }

        DebugLog("[Join2] client=%d no usable survivor Bot on the field; backfilled and locked Bot=%d (team=%d/%d campaign=%d restoring=%d)",
                 client, bot, GetTeamPlayers(TEAM_SURVIVOR, true), survivorTarget,
                 IsCampaignScenario() ? 1 : 0, PrepRestoreBots() ? 1 : 0);
    }

    // Attach the spectator to the Bot, then take over
    L4D_SetHumanSpec(bot, client);
    L4D_TakeOverBot(client);
    TDelayedHint(client, "JoinedSurvivor");
}

/**
 * Show hint text with a delay
 * Works around the hint box disappearing after a team switch; show it again after 0.5 seconds
 */
void DelayedPrintHintText(int client, const char[] message, float delay = 0.5)
{
    DataPack pack = new DataPack();
    pack.WriteCell(client);
    pack.WriteString(message);
    CreateTimer(delay, Timer_DelayedHintText, pack);
}

/**
 * Delayed hint timer callback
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
 * sm_join2 delayed execution timer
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
 * Whether the current mode lets players join the infected (the game's native PvP modes).
 *
 * Prefers Left4DHooks' CTerrorGameRules::HasPlayerControlledZombies(),
 * which covers versus / scavenge and their related mutations (including a custom mutation's
 * "playercontrolledzombies 1"). When an older Left4DHooks lacks that native,
 * fall back to the mp_gamemode check so plain campaign/survival modes are not misdetected as PvP.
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
 * sm_join3 - Spectator joins the infected (with delay)
 * Requires All_round_Infection_number_of_players > 0 to be usable
 */
Action Cmd_Join3(int client, int args)
{
    if (!client || !IsClientInGame(client) || IsFakeClient(client))
        return Plugin_Handled;

    // Map-change restoration phase: block all players from using plugin commands
    if (IsOldPhaseRestrictionActive())
    {
        TPrintCenter(client, "AssignWait");
        return Plugin_Handled;
    }

    int maxInfected = g_iCvars[Cvar_MaxInfected];
    if (maxInfected == 0)
        return Plugin_Handled;    // feature disabled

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
 * Execute join infected logic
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
 * sm_join3 delayed execution timer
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

// ==================== Idle player snapshot and interception hooks before map change / restart ====================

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
    // Restarting the current campaign (non-first map) takes over idle players
    // inside CDirector::Restart via sub_1026D980; snapshot and unbind first.
    if (!L4D_IsFirstMapInScenario())
        SnapshotIdlePlayers("CDirector::Restart");

    return MRES_Ignored;
}

MRESReturn DD_CDirector_TakeOverIdlePlayers_Pre(DHookReturn hReturn)
{
    // changelevel path: the exact engine loop that walks players and takes over idle players.
    SnapshotIdlePlayers("PreparePlayerEntitiesForChangelevel");
    return MRES_Ignored;
}

/**
 * Record idle players and unbind them from their SurvivorBot before voting / map change.
 * The snapshot is kept until this map ends, so CapturePlayersToMap can override the live faction after the engine's automatic takeover.
 */

void SnapshotIdlePlayers(const char[] reason)
{
    // Do not rebuild the snapshot on every call: after OnChangeMissionVote records
    // TEAM_IDLE, later Prepare/changelevel phases see the player as a spectator.
    // Rebuilding would erase the correct idle record; keep it and add new idlers.
    if (g_hVoteIdleSnapshot == null)
        g_hVoteIdleSnapshot = new StringMap();

    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || IsFakeClient(i))
            continue;

        // First unbind the idle player from the Bot, clearing m_humanSpectatorUserID on the Bot,
        // so the engine no longer treats it as an "idle player to preserve" during this transition.
        int bot = GetBotOfIdlePlayer(i);
        if (bot != 0 && g_hSDK_SurvivorBot_ResetHumanSpectator != null)
        {
            SDKCall(g_hSDK_SurvivorBot_ResetHumanSpectator, bot);
            DebugLog("[Unify] %s: unbinding idle player client=%d from Bot=%d", reason, i, bot);
        }

        char id[64];
        if (!GetPlayerIdentifier(i, id, sizeof(id)))
            continue;

        strcopy(g_sCachedIdentifier[i], sizeof(g_sCachedIdentifier[]), id);
        g_iCachedFaction[i] = GetRealFaction(i);
        g_bCachedValid[i]   = true;

        // After unbinding, GetRealFaction would return spectator(1), so record it here using the pre-unbind idle identity.
        if (bot != 0 || g_iCachedFaction[i] == TEAM_IDLE)
        {
            g_iCachedFaction[i] = TEAM_IDLE;
            g_hVoteIdleSnapshot.SetValue(id, TEAM_IDLE);
        }
    }

    DebugLog("[Unify] %s: recorded %d idle player snapshots", reason, g_hVoteIdleSnapshot.Size);
}

/**
 * changelevel / changelevel2 console command listener:
 * This is the common moment before every map change path (built-in vote, map change plugins, admin commands) actually runs,
 * when players are still in the server, so unify can be captured safely.
 */
Action Command_ChangeLevel(int client, const char[] command, int argc)
{
    if (!g_bUnifyFinalized)
        FinalizePlayerTables("changelevel command");

    return Plugin_Continue;
}

/**
 * Delayed blocking: move the player from the team the game auto-assigned back to spectator
 * Runs 1 second after the player joins to avoid forcing a team change before the first player's
 * entity is initialized, which causes a "dead survivor" state.
 */
Action Timer_BlockAutoAssign(Handle timer, int userid)
{
    int client = GetClientOfUserId(userid);
    if (!client || !IsClientInGame(client))
        return Plugin_Stop;

    // [Master switch] when automatic faction handling is off: do not interfere with the team
    if (!IsAutoFactionAllowed())
        return Plugin_Stop;

    // While the returning-player handling restriction is active / for the returning player themself: do not force a move back to spectator
    if (IsOldPhaseRestrictionActive())
        return Plugin_Stop;

    if (g_bIsOldPlayer[client] || HasTag(client, TAG_OLD_PROCESSED))
        return Plugin_Stop;

    // The player has already been assigned by the plugin and is waiting to press left click to take over a Bot -> back off, do not interfere.
    //
    // This is a problem specific to automatic assignment being enabled:
    // that path schedules this timer an extra time in OnClientPutInServer,
    // so within the same second, right after Timer_AutoAssignFaction attaches the player to a Bot,
    // this timer reads effectiveTeam == TEAM_IDLE,
    // and then L4D_TakeOverBot takes the player into the survivor team -- both spawning a survivor Bot
    // and pulling the player out of the normal "waiting for left click" state.
    // Basis: being tagged "assigned" or already bound to a Bot (idle state) counts as assignment complete.
    if (HasTag(client, TAG_ASSIGNED) || GetBotOfIdlePlayer(client) != 0)
        return Plugin_Stop;

    // Use GetEffectiveFaction to detect the actual faction (including idle players)
    // Idle player: attached to a survivor Bot, GetClientTeam returns spectator, but the real state is idle
    int effectiveTeam = GetEffectiveFaction(client);
    if (effectiveTeam == TEAM_SURVIVOR || effectiveTeam == TEAM_INFECTED || effectiveTeam == TEAM_IDLE)
    {
        // Idle player: take over the Bot first to clear the attached state, then move to spectator
        if (effectiveTeam == TEAM_IDLE)
        {
            L4D_TakeOverBot(client);
        }

        g_bAutoTeamChange[client] = true;
        ChangeClientTeam(client, TEAM_SPECTATOR);
        g_bAutoTeamChange[client] = false;

        // Hand over to the new-player handling module to re-dispatch per All_round_automatic_faction
        if (g_iCvars[Cvar_AutoFaction] > 0)
            CreateTimer(1.0, Timer_AutoAssignFaction, userid, TIMER_FLAG_NO_MAPCHANGE);
    }
    return Plugin_Stop;
}

/**
 * ============================================================================
 * New player handling module
 *
 * The single entry point is HandleNewPlayerAssign(client), dispatched by All_round_automatic_faction:
 *   0 = handling finished (no assignment)
 *   1 = survivor first: without the "tried survivor assignment" tag -> survivor phase; with it -> infected phase; with both -> prompt and finish
 *   2 = infected first: symmetric logic
 *   3 = balanced: survivors count > infected count -> infected first then survivor; otherwise survivor first then infected; with both -> prompt and finish
 *
 * Any phase that "assigns successfully" ends the process (it carries the TAG_ASSIGNED tag and does not enter later phases).
 * ============================================================================
 */

/** Try survivor assignment first; on failure continue to infected assignment ("survivor first") */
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
    // [Fallback - the only trigger point] Only after both factions confirm there is no slot do we check dead survivor Bots
    //
    // [Timing -- this is critical; getting it wrong causes incorrect behavior]
    //   This block must stay after "both factions have been attempted"; it must NOT move earlier into
    //   TryAssignNewPlayerSurvivor / TryNewPlayerInfectedAssign.
    //   Counter-example: survivor-priority mode + infected still has a free slot -> the correct behavior is to join infected per the policy;
    //     if we rush to take over a dead Bot at the moment "survivors found no living free Bot",
    //     the player is wrongly pushed into a dead survivor slot instead of joining infected.
    //
    // [Why this is needed]
    //   GetSurvivorPlayerCount() counts by "team player count", and dead survivors also occupy a slot.
    //   So you end up with "survivors 4/4, but someone is already dead and a new player still cannot get in" --
    //   the dead slots on the field are actually reusable.
    //
    // [How it is handled -- identical to ExecuteJoin2 of !join2]
    //   Take over that dead Bot directly. L4D_TakeOverBot puts the player into the survivor team,
    //   keeps that Bot's character identity, and leaves the dead state to the game's normal rescue / defibrillator mechanics.
    //
    // [Why there is no "are survivors full" guard]
    //   The required scenario is precisely "survivors are full". GetSurvivorPlayerCount() counts real players + bound idle/placeholder Bots,
    //   so a < max guard would skip this whole block when full, making the feature useless.
    //   Taking over a dead Bot that already occupies a slot does not add a survivor slot.
    //
    // [Order] Find a living free Bot first (already tried above) -> then a dead Bot -> only if neither exists, stay in spectator.
    // ========================================================================
    int deadBot = FindDeadSurvivorBot();
    if (deadBot)
    {
        DebugLog("[NewPlayer] client=%d both faction assignments failed, but a take-overable dead survivor Bot=%d was found, taking it over instead",
                 client, deadBot);

        TakeOverDeadBot(client, deadBot);
        SetTag(client, TAG_ASSIGNED);    // mark as assigned to avoid repeated handling later
        TDelayedHint(client, "JoinedSurvivor");
        return;
    }

    TPrintHint(client, "AllFull");
    DebugLog("[NewPlayer] client=%d both faction assignments have been tried, staying in spectator", client);
}

/** Try infected assignment first; on failure keep trying survivor assignment ("infected priority") */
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
    // [Fallback - the only trigger point] Only after both factions confirm there is no slot do we check dead survivor Bots
    //
    // [Timing -- this is critical; getting it wrong causes incorrect behavior]
    //   This block must stay after "both factions have been attempted"; it must NOT move earlier into
    //   TryAssignNewPlayerSurvivor / TryNewPlayerInfectedAssign.
    //   Counter-example: survivor-priority mode + infected still has a free slot -> the correct behavior is to join infected per the policy;
    //     if we rush to take over a dead Bot at the moment "survivors found no living free Bot",
    //     the player is wrongly pushed into a dead survivor slot instead of joining infected.
    //
    // [Why this is needed]
    //   GetSurvivorPlayerCount() counts by "team player count", and dead survivors also occupy a slot.
    //   So you end up with "survivors 4/4, but someone is already dead and a new player still cannot get in" --
    //   the dead slots on the field are actually reusable.
    //
    // [How it is handled -- identical to ExecuteJoin2 of !join2]
    //   Take over that dead Bot directly. L4D_TakeOverBot puts the player into the survivor team,
    //   keeps that Bot's character identity, and leaves the dead state to the game's normal rescue / defibrillator mechanics.
    //
    // [Why there is no "are survivors full" guard]
    //   The required scenario is precisely "survivors are full". GetSurvivorPlayerCount() counts real players + bound idle/placeholder Bots,
    //   so a < max guard would skip this whole block when full, making the feature useless.
    //   Taking over a dead Bot that already occupies a slot does not add a survivor slot.
    //
    // [Order] Find a living free Bot first (already tried above) -> then a dead Bot -> only if neither exists, stay in spectator.
    // ========================================================================
    int deadBot = FindDeadSurvivorBot();
    if (deadBot)
    {
        DebugLog("[NewPlayer] client=%d both faction assignments failed, but a take-overable dead survivor Bot=%d was found, taking it over instead",
                 client, deadBot);

        TakeOverDeadBot(client, deadBot);
        SetTag(client, TAG_ASSIGNED);    // mark as assigned to avoid repeated handling later
        TDelayedHint(client, "JoinedSurvivor");
        return;
    }

    TPrintHint(client, "AllFull");
    DebugLog("[NewPlayer] client=%d both faction assignments have been tried, staying in spectator", client);
}

/** Handle one new player according to the assignment policy */
void HandleNewPlayerAssign(int client)
{
    if (!client || !IsClientInGame(client) || IsFakeClient(client))
        return;

    // [Master switch] when automatic faction handling is off, do not assign (decided uniformly by IsAutoFactionAllowed)
    if (!IsAutoFactionAllowed())
        return;

    // Returning players (including already processed ones) never enter the new-player handling module
    if (g_bIsOldPlayer[client] || HasTag(client, TAG_OLD_PROCESSED))
        return;

    // Already assigned successfully, do not handle again
    if (HasTag(client, TAG_ASSIGNED))
        return;

    // Must be in the spectator team to be assigned
    if (GetClientTeam(client) != TEAM_SPECTATOR)
        return;

    int mode = g_iCvars[Cvar_AutoFaction];
    DebugLog("[NewPlayer] client=%d starting assignment: mode=%d survivor=%d/%d infected=%d/%d triedS=%d triedI=%d",
             client, mode, GetSurvivorPlayerCount(), g_iCvars[Cvar_MaxSurvivor],
             GetInfectedPlayerCount(), g_iCvars[Cvar_MaxInfected],
             HasTag(client, TAG_TRIED_SURVIVOR), HasTag(client, TAG_TRIED_INFECTED));

    switch (mode)
    {
        case 0:
        {
            // No assignment: the player stays a spectator, handling ends
            DebugLog("[NewPlayer] client=%d assignment policy=0 (no assignment), handling ends", client);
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
            // Balanced: the side with fewer players goes first
            if (GetSurvivorPlayerCount() > GetInfectedPlayerCount())
            {
                DebugLog("[NewPlayer] client=%d balanced mode: survivors(%d) more than infected(%d), trying infected first",
                         client, GetSurvivorPlayerCount(), GetInfectedPlayerCount());
                TryNewPlayerInfectedFirst(client);
            }
            else
            {
                DebugLog("[NewPlayer] client=%d balanced mode: survivors(%d) not more than infected(%d), trying survivors first",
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
 * Survivor assignment stage
 *   Not full (survivor count < All_round_survivor_number_of_players) -> run one SpawnCheck,
 *       try one free-Bot attach and mark "assigned successfully";
 *       if a Bot must be backfilled, or there was no survivor at all on the field when SpawnCheck ran (the first player to join),
 *       lock the Bot and attach 1 second later.
 *   Full or this attempt failed -> mark "survivor assignment tried" and notify the new-player handling module to continue.
 */
void StartNewPlayerSurvivorAssign(int client)
{
    if (!client || !IsClientInGame(client) || IsFakeClient(client))
        return;

    // [Re-entry protection]
    //   This stage can be triggered repeatedly from several paths:
    //     OnClientPutInServer -> Timer_BlockAutoAssign -> Timer_AutoAssignFaction
    //     DD_CCSPlayer_ChangeTeam_Pre (engine ChangeTeam(0) / fallback interception) -> Timer_AutoAssignFaction
    //     Timer_AutoAssignFaction itself
    //   Re-entering repeats SpawnCheck and re-locks Bots, so check the tags before continuing.
    if (HasTag(client, TAG_TRIED_SURVIVOR) || HasTag(client, TAG_ASSIGNED))
        return;

    int maxSurvivor   = g_iCvars[Cvar_MaxSurvivor];
    int survivorCount = GetSurvivorPlayerCount();

    if (survivorCount >= maxSurvivor)
    {
        // Survivors full: mark and hand over to the next stage
        SetTag(client, TAG_TRIED_SURVIVOR);
        DebugLog("[NewPlayer] client=%d survivors full(%d/%d), marking survivor assignment as tried, continuing",
                 client, survivorCount, maxSurvivor);
        HandleNewPlayerAssign(client);
        return;
    }

    // The engine is restoring transition Bots: the whole survivor assignment flow is deferred and re-run 1 second later.
    //   At this point there are no Bots belonging to the returning players on the field yet, so entering the flow only spins and wastes a chance.
    if (ShouldDeferForBotRestore(client, "NewPlayer assignment (entry)"))
    {
        CreateTimer(1.0, Timer_AutoAssignFaction, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
        return;
    }

    // Only show the hint when actually entering the survivor search; it is not shown again when the slots are full
    g_fNewSearchHintUntil[client] = GetEngineTime() + float(NEW_ASSIGN_HINT_DURATION);
    g_fLastOldSearchHint[client]  = 0.0;

    // Record "whether there was no survivor at all on the field when SpawnCheck ran" (the first player to join)
    g_bNewNoSurvivor[client]      = !HasAnySurvivor();

    // Run SpawnCheck once (it only really creates a Bot when g_bRoundStart and the survivor-count conditions are met)
    SpawnCheck();

    DebugLog("[NewPlayer] client=%d survivor slot available(%d/%d), SpawnCheck executed, attempting assignment once (no survivor=%d)",
             client, survivorCount, maxSurvivor, g_bNewNoSurvivor[client]);

    // [Try only once] do not create a per-second retry search timer, to avoid stacking with this stage's repeated triggers.
    if (TryAssignNewPlayerSurvivor(client))
        return;

    // Scenarios that defer without consuming this assignment chance (Bot backfill / first joiner; plus the
    //   defensive team-0 branch, normally unreachable) lock a Bot and schedule Timer_NewPlayerDelayedAttach themselves.
    //   At this point TAG_TRIED_SURVIVOR must never be set -- that delayed timer begins with
    //   a "HasTag(TAG_TRIED_SURVIVOR) -> return" guard, so setting it cancels this attachment.
    if (g_iPendingBot[client] != 0)
    {
        DebugLog("[NewPlayer] client=%d already locked pending-attach Bot=%d, waiting for the delayed attach to land", client, g_iPendingBot[client]);
        return;
    }

    // No living Bot obtained in one go -> go straight to the next stage (infected / dead-Bot fallback), no repeated retries
    SetTag(client, TAG_TRIED_SURVIVOR);
    DebugLog("[NewPlayer] client=%d survivor assignment failed in one attempt, marking survivor assignment as tried, continuing", client);
    HandleNewPlayerAssign(client);
}

/**
 * [Unified sleep check for the Bot restore period]
 *
 * When the engine is restoring its own batch of Bots from the transition info (PrepRestoreBots() is true),
 * every plugin flow that "needs Bots to continue" should pause -- at this moment the field has no Bots belonging to the returning players yet,
 * so any lookup is bound to fail; running normally during the restore would spin, or misjudge the player as
 * "survivor assignment failed" and switch the player to infected.
 *
 * So a unified "sleep" entry point is provided here:
 *   the caller calls this function at the start of its flow; a true return means "do nothing this time, come back later".
 *   Sleep is accumulated by actual elapsed time and does not depend on how often the caller calls it.
 *
 * [Fallback] force release once the accumulated sleep exceeds BOT_RESTORE_SLEEP_MAX_MS,
 *   so that if the engine's transition state ever gets stuck, the whole flow is not suspended forever (this kind of "silent failure" is the hardest to diagnose).
 *   Being out of sleep for more than BOT_RESTORE_SLEEP_RESET seconds counts as a new wait round, and the accumulated value is cleared.
 *
 * @param client       target player
 * @param context      scenario name used for logging (e.g. "new-player assignment" / "returning-player assignment" / "bot backfill")
 * @return             true = defer this call (do nothing this time); false = may continue normally
 */
bool ShouldDeferForBotRestore(int client, const char[] context)
{
    if (!PrepRestoreBots())
        return false;

    float now = GetEngineTime();

    // First entry, or more than the reset window since the last sleep -> treat as a new wait round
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
        DebugLog("[BotSleep] client=%d %s: accumulated sleep reached the limit of %.0f seconds, forcing release (the engine transition state may be abnormal)",
                 client, context, g_fBotSleepTotal[client]);
        g_fBotSleepTotal[client] = 0.0;
        return false;
    }

    DebugLog("[BotSleep] client=%d %s: the engine is restoring transition Bots, deferring this time (accumulated %.0f seconds)",
             client, context, g_fBotSleepTotal[client]);
    return true;
}

/**
 * Try to attach a new player to a free survivor Bot
 * @return true=attach command issued (assignment succeeded, the "assigned" mark is already set)
 */
bool TryAssignNewPlayerSurvivor(int client)
{
    if (!client || !IsClientInGame(client) || IsFakeClient(client))
        return false;

    if (HasTag(client, TAG_ASSIGNED) || HasTag(client, TAG_TRIED_SURVIVOR))
        return false;

    if (GetClientTeam(client) != TEAM_SPECTATOR)
        return false;

    // Run SpawnCheck before every attempt:
    //   - it has its own g_bRoundStart gate, so no Bot is created before the round starts;
    //   - while the engine is restoring transition Bots (PrepRestoreBots) or during the 1-second lock after the returning-player phase, nothing is added or removed;
    //   - otherwise it only fills survivors up to the target limit and never overspawns.
    // This way a player who joins before the round starts can get a Bot as soon as the round begins.
    SpawnCheck();

    // ---- This tick, execute the Bot locked on the previous tick (landing the delayed 1-second attach) ----
    if (g_iPendingBot[client] != 0)
    {
        int bot               = g_iPendingBot[client];
        g_iPendingBot[client] = 0;

        if (IsFreeSurvivorBot(bot))
        {
            AttachNewPlayerToBot(client, bot);
            return true;
        }
        // The Bot became invalid or was taken in the meantime -> fall back to a normal search
    }

    int bot = FindFreeSurvivorBot();
    if (!bot)
    {
        // No free Bot on the field: EnsureFreeSurvivorBot backfills one proactively when "not in the transition Bot restore window +
        // round started + survivor target limit not reached"; otherwise it only queries and does not create.
        int ensureResult = EnsureFreeSurvivorBot(client);
        bot              = FindFreeSurvivorBot();
        // Note: the dead-Bot fallback is NOT done here.
        //   This function only covers the "survivor priority" side; infected may still have a free slot
        //   at this point, and the caller will continue with infected assignment. Rushing to take over a
        //   dead Bot here would push a "survivor priority + infected slot free" player into a dead survivor slot,
        //   instead of joining infected per the policy.
        //   The dead-Bot fallback is kept at the end of TryNewPlayerSurvivorFirst / TryNewPlayerInfectedFirst
        //   -- that is, after "both factions have confirmed there is no slot".
        if (!bot)
            return false;

        // A freshly backfilled Bot needs one tick for the engine/client to sync
        if (ensureResult == BOT_ENSURE_SPAWNED)
        {
            g_iPendingBot[client] = bot;
            DebugLog("[NewPlayer] client=%d backfilled and locked free Bot=%d, deferring attach", client, bot);

            // The attach must be delayed one tick: Timer_NewPlayerDelayedAttach must be scheduled here,
            //   otherwise the locked Bot would never actually land.
            CreateTimer(NEW_ASSIGN_FIRST_DELAY, Timer_NewPlayerDelayedAttach,
                        GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
            return false;
        }
    }

    // Defensive branch: the engine may put a newly joined player on team 0 first; but this function requires spectator at entry,
    // so the normal call chain never reaches here; kept in case the caller's conditions change.
    if (GetClientTeam(client) == 0)
    {
        g_iPendingBot[client]     = bot;

        g_bAutoTeamChange[client] = true;
        ChangeClientTeam(client, TEAM_SPECTATOR);
        g_bAutoTeamChange[client] = false;

        DebugLog("[NewPlayer] client=%d team=0 (the engine has not assigned yet), set to spectator, locked Bot=%d for delayed attach", client, bot);

        // The team-0 branch likewise needs a delayed attach
        CreateTimer(NEW_ASSIGN_FIRST_DELAY, Timer_NewPlayerDelayedAttach,
                    GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
        return false;
    }

    // First player to join: there was no survivor at all on the field when SpawnCheck ran -> wait 1 second before attaching
    if (g_bNewNoSurvivor[client])
    {
        g_bNewNoSurvivor[client] = false;
        g_iPendingBot[client]    = bot;

        CreateTimer(NEW_ASSIGN_FIRST_DELAY, Timer_NewPlayerDelayedAttach,
                    GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);

        DebugLog("[NewPlayer] client=%d no survivors on the field at join, found free Bot=%d, attaching after %.1f seconds",
                 client, bot, NEW_ASSIGN_FIRST_DELAY);
        return false;
    }

    AttachNewPlayerToBot(client, bot);
    return true;
}

/** Delayed-attach timer (Bot backfill / first joiner / defensive team-0 branch: attach 1 second after locking) */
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

    // The locked Bot is still usable -> attach directly
    if (IsFreeSurvivorBot(bot) && AttachNewPlayerToBot(client, bot))
        return Plugin_Stop;

    // Defensive branch (normally unreachable; the entry requires spectator): team is still 0 -> push to spectator first, then reschedule this timer
    //   (after ChangeClientTeam the team is no longer 0, so at most one extra round happens and there is no infinite loop)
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

    // Any other failure (the locked Bot was taken / became invalid) -> the survivor stage ends here, hand over to the next stage.
    //   The wrap-up must happen here and mark the attempt, otherwise the player stays in spectator with neither TAG set,
    //   and would neither be assigned to infected nor ever reach the dead-Bot fallback.
    DebugLog("[NewPlayer] client=%d delayed attach failed (Bot=%d unavailable or attach conditions not met), marking survivor assignment as tried, continuing",
             client, bot);

    SetTag(client, TAG_TRIED_SURVIVOR);
    HandleNewPlayerAssign(client);
    return Plugin_Stop;
}

/**
 * Perform the "attach the player to a survivor Bot" action and mark "assigned successfully"
 * @return true=attach command issued
 */
bool AttachNewPlayerToBot(int client, int bot)
{
    if (!client || !IsClientInGame(client) || IsFakeClient(client))
        return false;

    if (GetClientTeam(client) == 0)
        return false;

    // Do not call ChangeClientTeam(client, 2), to prevent the first-player death bug
    L4D_SetHumanSpec(bot, client);
    SetPlayerObserverMode(client, OBSERVER_MODE_CHASE);
    SetEntPropEnt(client, Prop_Send, "m_hObserverTarget", bot);
    SetTag(client, TAG_ASSIGNED);

    // Clear the pending-attach mark (the delayed attach timer has finished or this direct attach succeeded)
    g_iPendingBot[client] = 0;

    // The black-bar hint is shown only once; continuous guidance is left to the original VGUIMenu(takeover_survivor_bar) prompt

    TPrintHint(client, "AutoSurvivor");

    // ★ Also try to send the original "hold left click to play as XXX" prompt (client event takeover_survivor_bar)
    TrySendTakeoverPrompt(client);

    DebugLog("[NewPlayer] client=%d assignment result=survivor (attached Bot=%d) real survivors=%d/%d",
             client, bot, GetSurvivorPlayerCount(), g_iCvars[Cvar_MaxSurvivor]);
    return true;
}

/**
 * Infected assignment stage
 *   Not full (infected count < All_round_Infection_number_of_players) -> join infected directly, mark "assigned successfully"
 *   Full -> mark "infected assignment tried" and notify the new-player handling module to continue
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
        DebugLog("[NewPlayer] client=%d assigned=infected (real infected players=%d/%d)",
                 client, infectedCount, maxInfected);
        return;
    }

    SetTag(client, TAG_TRIED_INFECTED);
    DebugLog("[NewPlayer] client=%d infected team is full or disabled (%d/%d), marking infected assignment as tried, continuing",
             client, infectedCount, maxInfected);
    HandleNewPlayerAssign(client);
}

/**
 * Delayed auto faction assignment timer callback
 * If the returning-player handling phase restriction is still active (calm_time not reached), reschedule once per second and wait for release;
 * the new-player handling module is disabled during that period.
 */
Action Timer_AutoAssignFaction(Handle timer, int userid)
{
    int client = GetClientOfUserId(userid);
    if (!client || !IsClientInGame(client) || IsFakeClient(client))
        return Plugin_Stop;

    if (IsOldPhaseRestrictionActive())
    {
        // The new-player handling module is disabled during the returning-player handling restriction -> wait for it to end
        CreateTimer(1.0, Timer_AutoAssignFaction, userid, TIMER_FLAG_NO_MAPCHANGE);
        return Plugin_Stop;
    }

    HandleNewPlayerAssign(client);
    return Plugin_Stop;
}

// ==================== Faction retention system across map changes ====================

/**
 * Whether this is a usable Steam2 identifier for matching.
 * Filters non-unique placeholders such as PENDING / LAN / BOT so they are never recorded as SteamIDs.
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
 * Get the player's Steam2 identifier.
 * First try validate=true; on failure try once with validate=false and filter placeholders,
 * so a transient local-host/auth validation miss does not immediately count as "no SteamID".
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
 * Get a player's identifier (used for returning-player matching)
 * Returns steamId or IP depending on Cvar_OldPlayerMatchMode
 * @param client player client index
 * @param identifier output buffer
 * @param maxlen buffer size
 * @return true=retrieved successfully, false=failed
 */
bool GetPlayerIdentifier(int client, char[] identifier, int maxlen)
{
    int mode = g_iCvars[Cvar_OldPlayerMatchMode];
    if (mode == 2)
    {
        // Match by IP address
        char ip[64];
        // reject127=false, allow local connections
        if (GetClientIP(client, ip, sizeof(ip), false) && ip[0] != '\0' && !StrEqual(ip, "0.0.0.0"))
        {
            // Strip the port (scan forward and record the last colon, IPv6 compatible)
            int lastColon = -1;
            for (int j = 0; ip[j] != '\0'; j++)
            {
                if (ip[j] == ':')
                    lastColon = j;
            }
            // Only truncate when everything after the colon is digits (i.e. a port number)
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
        // If the IP cannot be retrieved, fall back to steamId (when available)
        if (GetSteamIdentifier(client, identifier, maxlen))
            return true;
        return false;
    }
    else if (mode == 1)
    {
        // Match by steamId
        return GetSteamIdentifier(client, identifier, maxlen);
    }
    return false;
}

/**
 * Get the survivor Bot attached to a player (used to detect idle players)
 * @param client player client index
 * @return client index of the Bot, or 0 if there is none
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
 * Get a player's effective faction
 * Adds the idle faction on top of survivor, infected, and spectator
 * Idle: a player idling on a survivor Bot
 * @param client player client index
 * @return TEAM_SURVIVOR(2), TEAM_INFECTED(3), TEAM_SPECTATOR(1), or TEAM_IDLE(4)
 */
int GetEffectiveFaction(int client)
{
    if (!client || !IsClientInGame(client))
        return TEAM_SPECTATOR;

    int team = GetClientTeam(client);
    if (team == TEAM_SPECTATOR)
    {
        // A spectator may be an idle player (attached to a survivor Bot)
        if (GetBotOfIdlePlayer(client) != 0)
            return TEAM_IDLE;
    }
    return team;
}

/**
 * Capture all current human players into the given map (SteamID/IP -> faction).
 * Uses GetRealFaction: idle players are recorded as TEAM_IDLE(4), not as spectators.
 */
void CapturePlayersToMap(StringMap dst, const char[] reason)
{
    if (dst == null)
        return;

    dst.Clear();

    // Engine clients can usually be queried during OnSavingEntities / changelevel command to refresh the cache (including idle state);
    // a local listen server may briefly report IsClientInGame=false during the transition, in which case the cached identifier is used;
    // in the other map-shutdown phases entities may already be invalid, so only read the cache.
    bool safeToQuery = StrEqual(reason, "OnSavingEntities")
                    || StrEqual(reason, "changelevel command");

    int realConnected = 0;
    int inGameReal    = 0;
    int cacheFallback = 0;
    int idFailed      = 0;
    int noIdentifier  = 0;

    for (int i = 1; i <= MaxClients; i++)
    {
        // Only touch engine clients in the safe phase (OnSavingEntities / changelevel command); never touch client entities during map shutdown
        if (safeToQuery)
        {
            // Only handle real players still connected; genuinely disconnected slots were already cleared by OnClientDisconnect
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
                    DebugLog("[Unify] %s: client=%d is in game but identifier lookup failed (cachedValid=%d)",
                             reason, i, g_bCachedValid[i]);
                }
            }
            else if (g_bCachedValid[i] && g_sCachedIdentifier[i][0] != '\0')
            {
                // A local listen server may briefly report IsClientInGame=false while still connected with cached data
                cacheFallback++;
                DebugLog("[Unify] %s: client=%d still connected but not in game; using cached identifier=%s team=%d",
                         reason, i, g_sCachedIdentifier[i], g_iCachedFaction[i]);
            }
            else
            {
                noIdentifier++;
                DebugLog("[Unify] %s: client=%d still connected but not in game with no cached identifier; skipping", reason, i);
                continue;
            }
        }

        // During map shutdown use the cache only; do not call IsClientInGame / GetClientTeam / GetPlayerIdentifier
        if (!g_bCachedValid[i] || g_sCachedIdentifier[i][0] == '\0')
            continue;

        int team = g_iCachedFaction[i];

        // The engine force-takes over idle players before a map change / campaign restart;
        // the earlier idle snapshot wins so "idle at chapter end" is not recorded as a survivor.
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
        DebugLog("[Unify] %s: capture complete: %d players (connected real=%d in game=%d cache fallback=%d identifier failures=%d no identifier=%d)",
                 reason, dst.Size, realConnected, inGameReal, cacheFallback, idFailed, noIdentifier);
    }
}

/**
 * Merge the coop / unify tables and write them to disk.
 *
 * 1) coop non-empty: merge records as coop∩unify
 *      - only the intersection of coop and unify is the final table (players who quit midway are dropped)
 *      - players present in unify but not in coop are ignored (treated as new players on the next chapter)
 *      - faction values come from coop (preserves the "idle at chapter end" state)
 * 2) coop empty: use unify directly as the final table
 *      - if this transition is a chapter end (valid info_changelevel), keep the chapter-end scenario flag instead of downgrading to map change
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
    // The chapter-end signal comes from info_changelevel in OnSavingEntities; coop only decides the record merge source.
    // If OnSavingEntities captured nobody (local host/auth transient issue) but unify captures players at the changelevel stage,
    // still handle them as a chapter-end transition instead of taking the "map change" path for recorded players.
    bool campaignTransition = g_bIsCampaignTransition || isCoop;
    g_bIsCampaignTransition = campaignTransition;

    if (g_hOldPlayerTeams == null)
        g_hOldPlayerTeams = new StringMap();
    g_hOldPlayerTeams.Clear();

    char identifier[64];
    int  team;

    // Fallback: when unify is empty (the client cache is invalid), keep coop
    // rather than wiping the whole record table.
    if (isCoop && g_hUnifyPlayers.Size == 0)
    {
        DebugLog("[Unify] Warning: unify is empty, falling back to the coop table");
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
        DebugLog("[Unify] Fallback wrote %d returning players (coop)", g_hOldPlayerTeams.Size);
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
                DebugLog("[Unify] Dropped: %s left after OnSavingEntities and before the map closed", identifier);
            }
        }
        delete snap;

        DebugLog("[Unify] Chapter-end scenario: coop=%d unify=%d kept=%d dropped=%d",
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

        DebugLog("[Unify] %s: using unify=%d players directly (coop=%d, chapter-end signal=%d)",
                 campaignTransition ? "chapter-end scenario (empty coop, using unify fallback)" : "map change / non-chapter-end scenario",
                 g_hUnifyPlayers.Size, coopSize, campaignTransition);
    }

    SaveOldPlayersToFile();

    DebugLog("[Unify] finally wrote %d returning players (scenario=%s)", g_hOldPlayerTeams.Size, campaignTransition ? "chapter end" : "map change or non-chapter-end");
}

/**
 * Persist the returning-player records to a file for the next map's OnMapStart to read
 */
void SaveOldPlayersToFile()
{
    if (g_hOldPlayerTeams == null || g_hOldPlayerTeams.Size == 0)
    {
        // If the records are empty, delete any stale file that may exist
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
 * Read the returning-player records from a file (for restoration on the next map)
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

    // Delete the file after a successful load so it is not read twice
    DeleteFile(RESTORE_FILE);
}

/**
 * Left4DHooks callback: a survivor tries to leave the safe area (Pre)
 *
 * Logic:
 *   - whether the start is valid is determined entirely by NavArea spawn attributes (CheckStartAreaByNav);
 *   - when valid, cache a teleport target: prefer the initial safe area with PLAYER_START + CHECKPOINT;
 *   - when a survivor tries to leave, TeleportEntity directly to that NavArea center (velocity zeroed),
 *     return Plugin_Handled; warp_to_start_area is no longer used to pick a position;
 *   - while Nav validation is pending, return Handled and wait without teleporting to an unknown target;
 *   - invalid start / missing Nav natives / timeout → MarkStartAreaUnsafe lifts restrictions and lets players through.
 *
 * After the restoration phase ends there is no intervention; Plugin_Continue is returned so the event flows normally
 * Coexists with xiaolinRM_aifortify's callback on the same event: this plugin intercepts first during the restore
 * phase and lets everything through outside it, so aifortify's Bot management logic is not affected
 */
public Action L4D_OnFirstSurvivorLeftSafeArea(int client)
{
    // Not in the restoration phase: no intervention, let it through (the leave hint is handled by the OnGameFrame safe-area state poll)
    if (!IsOldPhaseRestrictionActive())
        return Plugin_Continue;

    // Only handle survivors (infected/spectators never trigger this callback; this is a second safeguard)
    if (!client || !IsClientInGame(client) || GetClientTeam(client) != TEAM_SURVIVOR)
        return Plugin_Continue;

    // Validate the start from NavArea attributes first (returns immediately once decided)
    CheckStartAreaByNav();

    // Start invalid / missing natives / timeout: do not intercept, let it through
    if (g_bStartAreaUnsafe)
        return Plugin_Continue;

    // Nav validation is still pending: block the leave event from being set, but do not teleport to an undetermined target yet
    if (g_iStartAreaNavState == 0)
        return Plugin_Handled;

    // Defensive: state says valid but target is missing / teleport failed → treat as invalid and lift restrictions
    if (g_iStartAreaNavState != 1 || g_hStartSafeNavArea == Address_Null)
    {
        MarkStartAreaUnsafe("Nav check: start safe-area teleport target is unavailable");
        return Plugin_Continue;
    }

    if (!TeleportClientToStartSafeNav(client))
    {
        MarkStartAreaUnsafe("Nav check: unable to compute start safe-area teleport position");
        return Plugin_Continue;
    }

    DebugLog("[SafeArea] client=%d left the safe area → teleported back to NavArea start (PLAYER_START+CHECKPOINT preferred)",
             client);

    // Show the black-and-white hint box
    TPrintHint(client, "Connecting");

    // Block the leave safe area event
    return Plugin_Handled;
}

// ============================================================================
// Safe area → non-safe area state detection (called every frame by OnGameFrame)
//
// Uses Left4DHooks' L4D_HasAnySurvivorLeftSafeArea() to read the engine state:
//   - the engine state only becomes true after survivors really leave the safe area;
//     while Pre intercepts / warps back to the safe area it stays false, so no false hint;
//   - on a new round / a same-map restart after a team wipe, the engine resets the state to false, so leaving again in the next round produces
//     false → true once more; therefore no per-map reset of the "already hinted" flag is needed;
//   - compare the state transition every frame and hint only once on false → true, so the same round never hints twice;
//   - after a map change / plugin reload, sample the current value first to avoid a false hint at load time.
//   - when the engine confirms survivors have left the safe area (including staying true after the first-frame sample,
//     or a missed leave callback), lift returning-player restrictions immediately,
//     so All_round_old_process_calm_time no longer keeps restricting operations.
// ============================================================================
void HandleOldPhaseAfterSafeAreaLeft()
{
    if (g_iOldPhaseState == OLD_PHASE_OFF || g_bOldPhaseCalm)
        return;

    LiftOldPhaseRestrictions("Survivors have left the safe area; calm_time no longer applies");
}

void CheckSafeAreaTransition()
{
    bool bLeft = L4D_HasAnySurvivorLeftSafeArea();

    // First frame / after a map change: sample the current state only; do not treat the load instant as "just left the safe area"
    if (!g_bSafeAreaStateReady)
    {
        g_bSafeAreaStateReady = true;
        g_bHasAnySurvivorLeftSafeArea = bLeft;
        // First frame only samples; do not lift restrictions immediately, to avoid a transient loading state being misjudged;
        // if bLeft is still true on the next frame, it falls through to the "state maintained" branch below and lifts restrictions.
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
        DebugLog("[SafeArea] L4D_HasAnySurvivorLeftSafeArea() → true: survivors have left the safe area; all players notified");
        HandleOldPhaseAfterSafeAreaLeft();
    }
    else
    {
        DebugLog("[SafeArea] L4D_HasAnySurvivorLeftSafeArea() → false: new round / reset, waiting for the next leave hint");
    }
}

/**
 * Determine whether a TerrorNavArea is considered a safe area by the engine.
 * The engine's SurvivorsInSafeArea only checks SPAWN_CHECKPOINT;
 * SPAWN_PLAYER_START only marks the "round spawn point"; without CHECKPOINT it is not enough for the engine to consider it a safe area.
 */
bool IsNavAreaStartSafe(Address area)
{
    if (area == Address_Null)
        return false;

    return (L4D_GetNavArea_SpawnAttributes(area) & NAV_SPAWN_CHECKPOINT) != 0;
}

/** Whether it carries both PLAYER_START + CHECKPOINT; preferred as the start teleport target. */
bool IsNavAreaCompleteStart(Address area)
{
    if (area == Address_Null)
        return false;

    int attrs = L4D_GetNavArea_SpawnAttributes(area);
    return ((attrs & NAV_SPAWN_PLAYER_START) != 0) && ((attrs & NAV_SPAWN_CHECKPOINT) != 0);
}

/**
 * Teleport a survivor to the validated start safe area (v1.0.19).
 *
 * warp_to_start_area is no longer used: that command picks a position through GetPlayerSpawnPosition(),
 * where mode-specific positions / fallback paths may choose a NavArea with only PLAYER_START or no CHECKPOINT at all,
 * causing "still considered outside the safe area after warping back" and repeated triggers.
 *
 * Here we use the validated NavArea center (preferring PLAYER_START+CHECKPOINT) and zero velocity:
 *   - the teleport target is guaranteed to have CHECKPOINT, so it will not trigger the leave-safe-area event again;
 *   - zeroing velocity avoids carrying fall/dash speed from outside the safe area.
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
 * Unified "start cannot be enforced as a safe area" marker: record reason, lift all returning-player restrictions, and stop further Nav checks.
 * All invalid / missing-native / timeout cases go through here.
 */
void MarkStartAreaUnsafe(const char[] reason)
{
    if (g_bStartAreaUnsafe)
        return;

    g_bStartAreaUnsafe  = true;
    g_iStartAreaNavState = 2;
    PrintToServer("[All_round_team_manager] %s. Leaving the safe area will no longer be intercepted on this map; returning-player restrictions are lifted immediately.", reason);
    DebugLog("[SafeArea] Start validation invalid: %s → stop intercepting and lift returning-player restrictions", reason);
    LiftOldPhaseRestrictions("Start cannot be enforced as a safe area; calm_time no longer applies");
}

/**
 * Validate the start using NavArea attributes and cache the teleport target (v1.0.19).
 *
 * The engine's SurvivorsInSafeArea only checks whether LastKnownArea has SPAWN_CHECKPOINT;
 * SPAWN_PLAYER_START only marks the spawn point, so the teleport target must prefer
 * the initial safe area that carries both "PLAYER_START + CHECKPOINT", avoiding areas with only PLAYER_START.
 *
 * Sequence:
 *   1) Once Nav is ready (about 0.25 seconds after map start), scan the whole map once for PLAYER_START+CHECKPOINT:
 *      - found → use it as the teleport target, state=1, stop checking;
 *   2) Otherwise inspect living survivors' current areas:
 *      - any survivor in a CHECKPOINT area → record that area (prefer one with PLAYER_START) as the target, state=1;
 *      - all survivors have LastKnownArea and none is in a CHECKPOINT area, after 1.5 seconds settle → invalid;
 *   3) readiness wait is at most 3 seconds; timeout, missing Nav natives, or no target → MarkStartAreaUnsafe lifts restrictions;
 *   4) once state is 1/2 or g_bStartAreaUnsafe=true, no further checks are made.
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
        MarkStartAreaUnsafe("Left4DHooks is missing the NavArea natives required to locate the start safe area");
        return;
    }

    // 1) Scan the whole map once for a PLAYER_START + CHECKPOINT initial safe area as the preferred teleport target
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
            DebugLog("[SafeArea] Nav check: whole-map PLAYER_START+CHECKPOINT initial safe area scan result=%d", g_bStartAreaGlobalNavFound);

        if (g_bStartAreaGlobalNavFound)
        {
            g_iStartAreaNavState = 1;
            DebugLog("[SafeArea] Nav check: start valid, teleport target=PLAYER_START+CHECKPOINT NavArea");
            return;
        }
    }

    // 2) Check living survivors' current LastKnownArea and record an available CHECKPOINT start area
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
            // Prefer complete PLAYER_START+CHECKPOINT; otherwise use the first CHECKPOINT area
            if (g_hStartSafeNavArea == Address_Null || IsNavAreaCompleteStart(area))
                g_hStartSafeNavArea = area;
        }
    }

    if (alive == 0)
    {
        g_fStartAreaNavFirstAlive = 0.0;
        if ((now - g_fStartAreaNavMapStart) >= START_AREA_NAV_MAX_WAIT)
            MarkStartAreaUnsafe("Nav check timeout: no living survivor found after map start");
        return;
    }

    if (g_fStartAreaNavFirstAlive <= 0.0)
        g_fStartAreaNavFirstAlive = now;

    if (inSafe > 0 && g_hStartSafeNavArea != Address_Null)
    {
        g_iStartAreaNavState = 1;
        DebugLog("[SafeArea] Nav check: start valid (%d/%d living survivors are in a nav area with SPAWN_CHECKPOINT), teleport target=%s",
                 inSafe, alive, IsNavAreaCompleteStart(g_hStartSafeNavArea) ? "PLAYER_START+CHECKPOINT" : "SPAWN_CHECKPOINT");
        return;
    }

    // 3) All living survivors have LastKnownArea and none is in a CHECKPOINT start area: declare invalid after settle
    if (hasLastKnown && known == alive && alive > 0
        && (now - g_fStartAreaNavFirstAlive) >= START_AREA_NAV_SETTLE_TIME)
    {
        MarkStartAreaUnsafe("Nav check: living survivors are all outside a start safe area with SPAWN_CHECKPOINT");
        return;
    }

    // 4) Readiness wait limit
    if ((now - g_fStartAreaNavFirstAlive) >= START_AREA_NAV_MAX_WAIT)
        MarkStartAreaUnsafe("Nav check timeout: unable to determine the start safe area");
}

// ==================== Bot Management Core ====================

/**
 * Bot count check timer callback
 * If a level transition is in progress, defer the check; otherwise run SpawnCheck immediately
 */
Action tmrBotsUpdate(Handle timer)
{
    g_hBotsTimer = null;

    if (!PrepRestoreBots())
        SpawnCheck();    // Check the Bot count under normal conditions
    else
        g_hBotsTimer = CreateTimer(1.0, tmrBotsUpdate, _, TIMER_FLAG_NO_MAPCHANGE);    // Level transition in progress, retry in 1 second

    return Plugin_Continue;
}

// PrepRestoreBots is defined further down the file (after the Bot management core section),
// but the SpawnCheck below needs to call it directly, hence this forward declaration here (SourcePawn compiles in a single pass).
// Likewise: when All_round_survivor_number_of_players / target_number_of_players changes, SpawnCheck must be called immediately,
// and SpawnCheck is defined further down, so it is forward-declared as well.
forward void SpawnCheck();

forward bool PrepRestoreBots();

/**
 * Core logic: adjust the number of survivor Bots according to GetEffectiveSurvivorTarget() (the larger of number_of_players and target)
 * - If the current total number of survivors (humans + Bots) exceeds the cap, kick the excess Bots
 * - If below the cap, create new Bots and respawn them
 * Note: human players are never kicked; Bots only fill up to the cap
 *
 * [This function strictly follows the original bots.sp logic: kicks and spawns are performed in pairs, with no scenario-specific special-casing]
 *
 *   At chapter end, the game engine uses the previous chapter's transition info (m_iSavedSurvivorBotsCount, etc.)
 *   to generate survivor Bots itself. If the plugin creates them manually ahead of it, the engine does not recognize these Bots
 *   and still creates the previous chapter's batch, resulting in scrambled characters, items appearing from nothing, and doubled Bot counts.
 *
 *   For this hazard, the original code blocks the whole function at the timer layer: see tmrBotsUpdate --
 *   when PrepRestoreBots() is true (the engine is transitioning and a saved Bot count exists),
 *   SpawnCheck is never called; it only retries after 1 second. This plugin keeps that layer intact.
 *
 *   Therefore the function body does not need -- and should not have -- special cases such as "no creating/kicking inside the chapter-end window":
 *     - It would be redundant protection that the original mechanism already covers;
 *     - More importantly, it would break the function's atomicity. With "kick" kept and "spawn" removed,
 *       any misjudgment (e.g., a slow connecting player making iSurvivorMax too high, so one extra Bot
 *       is kicked) could never self-heal in the next round, becoming a one-way permanent deletion -- the kicked Bot's gear
 *       is destroyed by StripAllWeapons first, and when the human really appears no Bot is left to take over, so the gear is lost.
 *   Keeping "kick and spawn in pairs" is the precondition for this function not producing such problems.
 */
public void SpawnCheck()
{
    // The returning-player phase just ended: lock for 1 second until engine/transition cleanup settles before Bots may be filled in again.
    if (g_bSpawnCheckLocked)
    {
        DebugLog("[SpawnCheck] skipped: in the 1-second unlock delay after the returning-player phase ended");
        return;
    }

    if (!g_bRoundStart)
    {
        DebugLog("[SpawnCheck] Skipped: round has not started (g_bRoundStart=0)");
        return;    // Do nothing while the round has not started
    }

    // ========================================================================
    // [Critical gate] The engine is restoring its own batch of Bots from transition info → the plugin must not add or remove any
    //
    // This check [must live inside the function]; it cannot be placed only at the call sites:
    //   This function has multiple call sites (OnCvarChanged, new-player assignment entry and deferred application, tmrBotsUpdate,
    //   returning-player map-change restore, the SpawnCheck unlock delay, etc.),
    //   and none of these entry points run a transition check at the call site. Blocking only in one timer would let the other entry points bypass the gate,
    //   so the plugin creates Bots before the engine and the engine then creates another batch from the transition info → the count is pushed over the cap,
    //   and the extras are cleared out by the kick loop.
    //
    // With the check here, no caller and no code path can bypass it.
    // ========================================================================
    if (PrepRestoreBots())
    {
        DebugLog("[SpawnCheck] Skipped: the engine is restoring transition Bots (PrepRestoreBots=1), this function will not add or remove anything for now");
        return;
    }

    // Count the number of players on the survivor team (true=include Bots, false=humans only)
    // Humans are counted broadly: a dead human still on the survivor team also occupies a team slot and must be counted;
    //   undercounting them would make iSurvivorMax smaller and cause extra Bots to be kicked (GetTeamPlayers counts only players already in game;
    //   connecting players who have not fully entered yet are not included).
    int iSurvivor      = GetTeamPlayers(TEAM_SURVIVOR, true);
    int iHumanSurvivor = GetTeamPlayers(TEAM_SURVIVOR, false);
    int iSurvivorLimit = GetEffectiveSurvivorTarget();    // Effective survivor total (the larger of max and target)

    // Actual maximum allowed survivor count: the larger of the "cap" and the "current human count"
    // This guarantees human players are never kicked and Bots only fill up to the cap
    int iSurvivorMax   = iHumanSurvivor > iSurvivorLimit ? iHumanSurvivor : iSurvivorLimit;

    DebugLog("[SpawnCheck] Survivors (incl. Bots)=%d humans=%d target=%d cap=%d oldPhaseRestriction=%d campaign=%d",
             iSurvivor, iHumanSurvivor, iSurvivorLimit, iSurvivorMax,
             IsOldPhaseRestrictionActive(), IsCampaignScenario());

    if (iSurvivor > iSurvivorMax)
        PrintToConsoleAll("Kicking %d bot(s)", iSurvivor - iSurvivorMax);

    if (iSurvivor < iSurvivorLimit)
        PrintToConsoleAll("Spawning %d bot(s)", iSurvivorLimit - iSurvivor);

    // [This function strictly follows the original bots.sp logic: kicks and spawns are performed in pairs, with no scenario-specific special-casing]
    //   Why no special cases such as "no creating/kicking inside the chapter-end recovery window" are added:
    //     The original protection for the chapter-end window is done at the timer layer -- in tmrBotsUpdate,
    //     when PrepRestoreBots() is true [the whole SpawnCheck does not execute] (see that function).
    //     Adding a special case inside the function is redundant protection and would break the function's atomicity:
    //     with only "kick" kept and "spawn" removed, any misjudgment (e.g., a slowly connecting player making
    //     iSurvivorMax too high so one extra Bot is kicked) could never self-heal in the next round,
    //     becoming a one-way permanent deletion -- the kicked Bot's gear is destroyed first by StripAllWeapons,
    //     and when the human really appears no Bot is left to take over, so the gear is lost.
    //     Keeping "kick and spawn in pairs" is the precondition for this function not producing such problems.
    for (; iSurvivorMax < iSurvivor; iSurvivorMax++)
        KickUnusedSurBot();

    for (; iSurvivor < iSurvivorLimit; iSurvivor++)
        SpawnExtraSurBot();
}

/**
 * Completely removes all weapons and equipment from a player to prevent drops
 * Iterates the m_hMyWeapons array, calling RemovePlayerItem and killing the entities
 */
void StripAllWeapons(int client)
{
    if (!client || !IsClientInGame(client))
        return;

    // Iterate the m_hMyWeapons array (L4D2 usually has 8 slots, covering weapons, medkits, throwables, etc.)
    for (int i = 0; i < 48; i++)
    {
        int weapon = GetEntPropEnt(client, Prop_Send, "m_hMyWeapons", i);
        if (weapon != -1 && IsValidEntity(weapon) && IsValidEdict(weapon))
        {
            RemovePlayerItem(client, weapon);
            AcceptEntityInput(weapon, "Kill");
        }
    }

    // Also clear the standard weapon slots (double safeguard)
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
 * Requests a one-time survivor character cleanup.
 *
 * Directly executes the sm_setleast command (provided by l4d2_survivor_identity_setleast),
 * instead of calling each other through forwards -- this way there is no coupling between plugins.
 *
 * ★ ServerCommand executes on the next frame, by which time the Bot add/remove flow has finished.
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
        // Completely remove all of the Bot's equipment to prevent item drops after the kick
        StripAllWeapons(bot);
        KickClient(bot, "Kicking Useless Client.");

        // ★ Removal complete: decide whether to run a character cleanup based on All_round_setleast
        if (g_iCvars[Cvar_SetLeast] == 1)
            RequestSetLeast();
    }
}

/**
 * Creates an extra survivor Bot and respawns it
 * A newly created Bot may start out dead, so RespawnPlayer must be called to revive it
 * After respawning, teleports it to the position of the first living human survivor and grants brief invulnerability (following the bots plugin)
 */
void SpawnExtraSurBot()
{
    int bot = SpawnSurBot();
    if (bot != -1 && !IsPlayerAlive(bot))
    {
        RespawnPlayer(bot);
        // Teleport to the first survivor's position (to prevent the Bot spawning in the wrong place)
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
        // Brief invulnerability (removed 2 seconds later by Timer_RemoveInvulnerable) to prevent dying right after spawning
        SetEntProp(bot, Prop_Data, "m_takedamage", 0);
        CreateTimer(2.0, Timer_RemoveInvulnerable, GetClientUserId(bot), TIMER_FLAG_NO_MAPCHANGE);
    }

    // Adding a Bot: no character cleanup; leave identity selection to l4d2_survivor_identity_manager when the Bot newly spawns
}

/**
 * Removes a Bot's invulnerability state
 */
public Action Timer_RemoveInvulnerable(Handle timer, int userid)
{
    int bot = GetClientOfUserId(userid);
    if (bot && IsClientInGame(bot))
        SetEntProp(bot, Prop_Data, "m_takedamage", 2);
    return Plugin_Stop;
}

/**
 * Finds a survivor Bot that can be safely kicked
 * Iterates from MaxClients downwards, preferring a Bot that no idle player is spectating
 * @return The Bot's client index, or 0 if none is found
 */
int FindUnusedSurBot()
{
    // Step 1: count how many times each character index appears among all survivors (incl. Bots)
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

    // Get the current map generation (1=L4D1, 2=L4D2)
    ConVar survivorSetCvar = FindConVar("survivor_set");
    int    mapGeneration   = 2;    // default L4D2
    if (survivorSetCvar != null)
        mapGeneration = survivorSetCvar.IntValue;

    // Step 2: pick the Bot to kick by priority (higher value = higher priority)
    // Priority 2 (highest): the Bot whose character index is duplicated the most;
    // Priority 1: a survivor from the other generation;
    // Priority 0: a normal Bot; at equal priority iterate from back to front (Bots created later win).
    int bestBot       = 0;
    int bestPriority  = -1;    // 0=normal, 1=cross-generation, 2=most duplicated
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

            // Determine whether this is a survivor from the other generation
            bool isCrossGen = false;
            if (mapGeneration == 1 && charIdx <= 3)    // L4D1 map, L4D2 characters are cross-generation
                isCrossGen = true;
            else if (mapGeneration == 2 && charIdx >= 4)    // L4D2 map, L4D1 characters are cross-generation
                isCrossGen = true;

            if (count > 1)    // Character index is duplicated
                priority = 2;
            else if (isCrossGen)    // Cross-generation survivor
                priority = 1;
        }

        // Compare priorities
        if (priority > bestPriority)
        {
            bestPriority  = priority;
            bestCharCount = count;
            bestBot       = client;
        }
        else if (priority == bestPriority && priority == 2 && count > bestCharCount)
        {
            // Both are the most duplicated; pick the one with the higher duplication count
            bestCharCount = count;
            bestBot       = client;
        }
        // At equal priority, the back-to-front iteration means the first one encountered (created later) wins
    }

    return bestBot;
}

/**
 * Checks whether the given client is a "usable survivor Bot"
 * Conditions: in game, not in the kick queue, is a fake client, on the survivor team, no human idle spectator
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
 * Creates a survivor Bot via SDKCall
 * Calls the game's internal NextBotCreatePlayerBot<SurvivorBot> function
 * @return The new Bot's client index, or -1 on failure
 */
int SpawnSurBot()
{
    if (g_bSpawnCheckLocked)
        return -1;

    // Final global gate: once the current player-survivor count reaches the target, no path may create another Bot.
    // This includes all call sources such as sm_join, SpawnCheck and transition backfill.
    int target = GetEffectiveSurvivorTarget();
    int current = GetSurvivorPlayerCount();
    int teamCount = GetTeamPlayers(TEAM_SURVIVOR, true);
    if (target > 0 && (current >= target || teamCount >= target))
    {
        DebugLog("[SpawnCheck] SpawnSurBot blocked: target=%d current=%d team=%d",
                 target, current, teamCount);
        return -1;
    }

    g_bInSpawnTime = true;
    int bot        = SDKCall(g_hSDK_NextBotCreatePlayerBot_SurvivorBot, "");
    if (bot != -1)
        ChangeClientTeam(bot, TEAM_SURVIVOR);    // Force assignment to the survivor team
    g_bInSpawnTime = false;
    return bot;
}

/**
 * Respawns the given player/Bot
 * Because the game's native RoundRespawn has state restrictions, memory must be patched temporarily to bypass the check
 */
void RespawnPlayer(int client)
{
    StatsConditionPatch(true);    // Apply the memory patch: change the conditional jump into an unconditional jump
    g_bInSpawnTime = true;
    SDKCall(g_hSDK_CTerrorPlayer_RoundRespawn, client);
    g_bInSpawnTime = false;
    StatsConditionPatch(false);    // Restore the original bytes to avoid affecting normal game logic
}

/**
 * Checks whether the finale transition (e.g., the rescue vehicle leaving) is currently in progress
 * Determined by reading RestartScenarioTimer from CDirector
 * @return true=finale transition in progress
 */
bool OnEndScenario()
{
    return view_as<float>(LoadFromAddress(g_pDirector + view_as<Address>(RestartScenarioTimer + 8), NumberType_Int32)) > 0.0;
}

/**
 * Whether the engine is currently in a level transition (m_isTransitioning / m_isTransitionPause).
 *
 * Difference from PrepRestoreBots(): PrepRestoreBots() also requires saved transition Bots for this map;
 * this only checks the engine transition state. Any "startup Bot bootstrap" logic must pass this check first;
 * even if no transition Bots were saved, SpawnCheck must never be called during a transition.
 */
bool IsDirectorInTransition()
{
    return (g_hSDK_CDirector_IsInTransition != null)
        && SDKCall(g_hSDK_CDirector_IsInTransition, g_pDirector);
}

/**
 * Checks whether a level transition (Loading) is in progress
 * If the director is transitioning and a Bot count has been saved, Bots must not be created/kicked on a whim
 * @return true=transition in progress; Bot management should be paused
 */
public bool PrepRestoreBots()
{
    return SDKCall(g_hSDK_CDirector_IsInTransition, g_pDirector)
        && LoadFromAddress(g_pSavedSurvivorBotsCount, NumberType_Int32);
}

// ==================== Gamedata and Memory Patch Initialization ====================

/**
 * Loads gamedata/All_round_team_manager.txt and initializes all SDKCall and memory patch addresses
 * If any critical signature/address cannot be found, the plugin reports an error and stops loading (SetFailState)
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

    // Get the CDirector global instance address
    g_pDirector = hGameData.GetAddress("CDirector");
    if (!g_pDirector)
        SetFailState("Failed to find address: \"CDirector\" (%s)", PLUGIN_VERSION);

    // Get the address of the Bot count saved during level transitions.
    // The Linux RestoreTransitionedSurvivorBots instruction layout differs between 2243 and 2155:
    //   2243: at +57, the address operand of mov edi, [abs32] (read=57)
    //   2155: at +63, the address operand of mov eax, [abs32] (read=63)
    // Both builds share one gamedata file, so pick the matching Address from stable instruction bytes inside the function; this keeps 2155 from picking the wrong address.
    // Note: RestoreTransitionedSurvivorBots is detoured by other plugins (e.g. l4d2_transition_wrest_fix),
    // so the entry prologue can no longer be used for version detection.
    if (!g_bWindowsServer)
    {
        Address pRestoreTransitioned = hGameData.GetMemSig("RestoreTransitionedSurvivorBots");
        if (!pRestoreTransitioned)
            SetFailState("Failed to find signature: \"RestoreTransitionedSurvivorBots\" (%s)", PLUGIN_VERSION);

        // Stable bytes inside the function (beyond the detour patch range):
        //   2155: +16 = 75 0E 83 C4 3C, +21 = 5B 5E 5F 5D C3
        //   2243: +16 = 55 89 E5 57 56, +21 = 53 31 DB 83 EC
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
            // Fallback: only works when the function entry is not detoured.
            int b0 = LoadFromAddress(pRestoreTransitioned, NumberType_Int8) & 0xFF;
            int b1 = LoadFromAddress(pRestoreTransitioned + view_as<Address>(1), NumberType_Int8) & 0xFF;
            int b2 = LoadFromAddress(pRestoreTransitioned + view_as<Address>(2), NumberType_Int8) & 0xFF;
            if (b0 == 0x55 && ((b1 == 0x8B && b2 == 0xEC) || (b1 == 0x89 && b2 == 0xE5)))
                bIs2155 = true;
        }

        if (!bIs2155 && !bIs2243)
            PrintToServer("[All_round_team_manager] Warning: cannot identify the RestoreTransitionedSurvivorBots instruction layout; treating it as 2243.");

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

    // Get the RestartScenarioTimer offset, used to detect the finale state
    RestartScenarioTimer = hGameData.GetOffset("RestartScenarioTimer");
    if (RestartScenarioTimer == -1)
        SetFailState("Failed to find offset: \"RestartScenarioTimer\" (%s)", PLUGIN_VERSION);

    // Initialize weapon-related memory offsets (calculated from m_knockdownTimer)
    int m_knockdownTimer = FindSendPropInfo("CTerrorPlayer", "m_knockdownTimer");
    m_hWeaponHandle      = m_knockdownTimer + 100;
    m_iRestoreAmmo       = m_knockdownTimer + 104;
    m_restoreWeaponID    = m_knockdownTimer + 108;
    m_hHiddenWeapon      = m_knockdownTimer + 116;

    // ---------- SDKCall: create a survivor Bot ----------
    StartPrepSDKCall(SDKCall_Static);
    Address addr = hGameData.GetMemSig("NextBotCreatePlayerBot<SurvivorBot>");
    if (!addr)
        SetFailState("Failed to find address: \"NextBotCreatePlayerBot<SurvivorBot>\" in \"CDirector::AddSurvivorBot\" (%s)", PLUGIN_VERSION);

    // On Windows the relative jump address must be computed; on Linux it is used directly
    if (!hGameData.GetOffset("OS"))
    {
        Address offset = view_as<Address>(LoadFromAddress(addr + view_as<Address>(1), NumberType_Int32));
        if (!offset)
            SetFailState("Failed to find address: \"NextBotCreatePlayerBot<SurvivorBot>\" (%s)", PLUGIN_VERSION);

        addr += offset + view_as<Address>(5);    // 5 = call instruction length
    }
    if (!PrepSDKCall_SetAddress(addr))
        SetFailState("Failed to find address: \"NextBotCreatePlayerBot<SurvivorBot>\" (%s)", PLUGIN_VERSION);
    PrepSDKCall_AddParameter(SDKType_String, SDKPass_Pointer);          // Parameter: Bot name (pass an empty string)
    PrepSDKCall_SetReturnInfo(SDKType_CBasePlayer, SDKPass_Pointer);    // Return value: CBasePlayer pointer
    if (!(g_hSDK_NextBotCreatePlayerBot_SurvivorBot = EndPrepSDKCall()))
        SetFailState("Failed to create SDKCall: \"NextBotCreatePlayerBot<SurvivorBot>\" (%s)", PLUGIN_VERSION);

    // ---------- SDKCall: respawn a player ----------
    StartPrepSDKCall(SDKCall_Player);
    if (!PrepSDKCall_SetFromConf(hGameData, SDKConf_Signature, "CTerrorPlayer::RoundRespawn"))
        SetFailState("Failed to find signature: \"CTerrorPlayer::RoundRespawn\" (%s)", PLUGIN_VERSION);
    if (!(g_hSDK_CTerrorPlayer_RoundRespawn = EndPrepSDKCall()))
        SetFailState("Failed to create SDKCall: \"CTerrorPlayer::RoundRespawn\" (%s)", PLUGIN_VERSION);

    // ---------- SDKCall: detect the director transition state ----------
    StartPrepSDKCall(SDKCall_Raw);
    if (!PrepSDKCall_SetFromConf(hGameData, SDKConf_Signature, "CDirector::IsInTransition"))
        SetFailState("Failed to find signature: \"CDirector::IsInTransition\" (%s)", PLUGIN_VERSION);
    PrepSDKCall_SetReturnInfo(SDKType_Bool, SDKPass_Plain);
    if (!(g_hSDK_CDirector_IsInTransition = EndPrepSDKCall()))
        SetFailState("Failed to create SDKCall: \"CDirector::IsInTransition\" (%s)", PLUGIN_VERSION);

    // ---------- SDKCall: attach a human spectator to a Bot ----------
    StartPrepSDKCall(SDKCall_Player);
    if (!PrepSDKCall_SetFromConf(hGameData, SDKConf_Signature, "SurvivorBot::SetHumanSpectator"))
        SetFailState("Failed to find signature: \"SurvivorBot::SetHumanSpectator\" (%s)", PLUGIN_VERSION);
    PrepSDKCall_AddParameter(SDKType_CBasePlayer, SDKPass_Pointer);
    if (!(g_hSDK_SurvivorBot_SetHumanSpectator = EndPrepSDKCall()))
        SetFailState("Failed to create SDKCall: \"SurvivorBot::SetHumanSpectator\" (%s)", PLUGIN_VERSION);

    // ---------- SDKCall: detach the human spectator (the engine's built-in reset function)----------
    //   [Why the engine function must be used instead of hand-written SetEntProp]
    //   m_humanSpectatorUserID is only one of the three fields tied to a spectator; the engine also maintains
    //   the "idler proxy entity" with two other fields. Clearing only the userID leaves the proxy unowned and
    //   never reclaimed -- an invisible ghost entity left in place that blocks survivors and gives a hit sound on right-click.
    //   ResetHumanSpectator resets all three fields together and flags the edict as changed, so the engine reclaims it.
    StartPrepSDKCall(SDKCall_Player);
    if (!PrepSDKCall_SetFromConf(hGameData, SDKConf_Signature, "SurvivorBot::ResetHumanSpectator"))
        SetFailState("Failed to find signature: \"SurvivorBot::ResetHumanSpectator\" (%s)", PLUGIN_VERSION);
    if (!(g_hSDK_SurvivorBot_ResetHumanSpectator = EndPrepSDKCall()))
        SetFailState("Failed to create SDKCall: \"SurvivorBot::ResetHumanSpectator\" (%s)", PLUGIN_VERSION);

    // ---------- SDKCall: set the observer mode (the engine's official interface)----------
    //   [Why the engine function must be used instead of writing a networked property]
    //   CBasePlayer::SetObserverMode validates the mode, corrects it per team,
    //   and sends the client the messages needed to switch to the observer HUD.
    //   Writing m_iObserverMode directly only changes the value; the client never enters the observer HUD,
    //   so the original "hold X to take over" hint is never shown either.
    StartPrepSDKCall(SDKCall_Player);
    if (!PrepSDKCall_SetFromConf(hGameData, SDKConf_Signature, "CBasePlayer::SetObserverMode"))
    {
        LogError("CBasePlayer::SetObserverMode is unavailable (signature missing on the current platform), falling back to writing the property");
        g_hSDK_CBasePlayer_SetObserverMode = null;
    }
    else
    {
        PrepSDKCall_AddParameter(SDKType_PlainOldData, SDKPass_Plain);    // mode (int)
        g_hSDK_CBasePlayer_SetObserverMode = EndPrepSDKCall();
        if (g_hSDK_CBasePlayer_SetObserverMode == null)
            LogError("Failed to create SDKCall CBasePlayer::SetObserverMode, falling back to writing the property");
    }

    // ---------- SDKCall: CBasePlayer::StartObserverMode(int) ----------
    StartPrepSDKCall(SDKCall_Player);
    if (PrepSDKCall_SetFromConf(hGameData, SDKConf_Signature, "CBasePlayer::StartObserverMode"))
    {
        PrepSDKCall_AddParameter(SDKType_PlainOldData, SDKPass_Plain);
        PrepSDKCall_SetReturnInfo(SDKType_PlainOldData, SDKPass_Plain);
        g_hSDK_CBasePlayer_StartObserverMode = EndPrepSDKCall();
        if (g_hSDK_CBasePlayer_StartObserverMode == null)
            LogError("Failed to create SDKCall CBasePlayer::StartObserverMode");
    }
    else
    {
        LogError("CBasePlayer::StartObserverMode is unavailable (signature missing on the current platform)");
        g_hSDK_CBasePlayer_StartObserverMode = null;
    }

    // ---------- SDKCall: CBasePlayer::StopObserverMode(void) ----------
    //   In the initial spectator view fallback with no survivors, exit observer mode first to clear the engine's internal
    //   m_bForcedObserverMode. Otherwise, after the transition placeholder / survivors appear, the engine's
    //   CheckObserverSettings automatically calls SetObserverTarget, which JumptoPositions the ROAMING camera
    //   behind the target (with the observed target at the origin it yields -64 0 0).
    StartPrepSDKCall(SDKCall_Player);
    if (PrepSDKCall_SetFromConf(hGameData, SDKConf_Signature, "CBasePlayer::StopObserverMode"))
    {
        g_hSDK_CBasePlayer_StopObserverMode = EndPrepSDKCall();
        if (g_hSDK_CBasePlayer_StopObserverMode == null)
            LogError("Failed to create SDKCall CBasePlayer::StopObserverMode");
    }
    else
    {
        LogError("CBasePlayer::StopObserverMode is unavailable (signature missing on the current platform)");
        g_hSDK_CBasePlayer_StopObserverMode = null;
    }

    // ---------- SDKCall: take over a Bot ----------
    StartPrepSDKCall(SDKCall_Player);
    if (!PrepSDKCall_SetFromConf(hGameData, SDKConf_Signature, "CTerrorPlayer::TakeOverBot"))
        SetFailState("Failed to find signature: \"CTerrorPlayer::TakeOverBot\" (%s)", PLUGIN_VERSION);
    PrepSDKCall_AddParameter(SDKType_Bool, SDKPass_Plain);
    if (!(g_hSDK_CTerrorPlayer_TakeOverBot = EndPrepSDKCall()))
        SetFailState("Failed to create SDKCall: \"CTerrorPlayer::TakeOverBot\" (%s)", PLUGIN_VERSION);

    // Initialize memory patches (used to bypass the respawn restriction)
    InitPatchs(hGameData);

    // Set up DHook dynamic hooks (idle / equipment assignment / map-change paths / automatic team assignment)
    SetupDetours(hGameData);

    delete hGameData;
}

/**
 * Locate the memory address inside CTerrorPlayer::RoundRespawn that needs to be patched
 * The original code has a conditional check here that blocks respawning under abnormal conditions; we need to change it into an unconditional jump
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

    // Compute the target address: function start + offset
    g_pStatsCondition += view_as<Address>(iOffset);

    // Verify that the current byte matches the expected value (prevents patching the wrong location after a game update)
    int iByteOrigin = LoadFromAddress(g_pStatsCondition, NumberType_Int8);
    if (iByteOrigin != iByteMatch)
        SetFailState("Failed to load \"CTerrorPlayer::RoundRespawn\", byte mis-match @ %d (0x%02X != 0x%02X) (%s)", iOffset, iByteOrigin, iByteMatch, PLUGIN_VERSION);

}

/**
 * Temporarily patches game memory to control whether the respawn restriction is bypassed
 * @param patch true=apply the patch (0xEB unconditional jump), false=restore the original bytes (0x75 conditional jump)
 */
void StatsConditionPatch(bool patch)
{
    static bool patched;
    if (!patched && patch)
    {
        patched = true;
        StoreToAddress(g_pStatsCondition, 0xEB, NumberType_Int8);    // 0xEB = jmp (unconditional jump)
    }
    else if (patched && !patch)
    {
        patched = false;
        StoreToAddress(g_pStatsCondition, 0x75, NumberType_Int8);    // 0x75 = jnz (conditional jump, original value)
    }
}

// ==================== Helper functions ====================

/**
 * Clear all plugin records for a single client (slot)
 * Must be called when a player enters the server or disconnects; otherwise the leftover flags of the previous player occupying this slot
 * will pollute the new player: for example, a leftover g_bBlockedOnce will keep the new player from being intercepted into spectator,
 * and leftover tag bits will make the new player be mistaken as "assignment already attempted" and simply abandoned.
 * @param client client index (1 ~ MaxClients)
 */
void ResetClientState(int client)
{
    if (client < 1 || client > MaxClients)
        return;

    // ---- Map change unify cache ----
    g_bCachedValid[client]         = false;
    g_iCachedFaction[client]       = 0;
    g_sCachedIdentifier[client][0] = '\0';

    // ---- Team interception / auto assignment ----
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

    // ---- Player tags (returning player handled / assignment attempted / assignment succeeded)----
    ClearTags(client);
    ClearJoinMarks(client);

    // ---- Returning player handling module ----
    g_bIsOldPlayer[client]      = false;
    g_bOldPlayerPending[client] = false;
    g_iOldPendingTicks[client]  = 0;
    g_iOldMode[client]          = OLD_MODE_NONE;
    g_iOldRecordedTeam[client]  = 0;

    // ---- Global handshake flags (guard against leftovers after an interrupted previous call) ----
    g_bForcingGoAway[client]    = false;
    g_bGoAwayInProgress         = false;

    // ---- Hint and handling timers ----
    delete g_hHintTimer[client];
    g_hHintTimer[client]            = null;
    g_iHintCounter[client]          = 0;
    g_bOldSearching[client]         = false;

    // ---- New player assignment state ----
    g_bNewNoSurvivor[client]        = false;

    // ---- AFK detection / AFK kick system ----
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
 * Clear client state at the end of each map: offline slots are cleared entirely; online slots clear only
 * the handling state bound to the previous map, keeping the just-established returning-player identity and interception flags.
 *
 * Two kinds of slot must be distinguished:
 *  - On a map change, players reconnect first (OnClientPutInServer / OnClientAuthorized re-determine returning players),
 *    and only afterwards does OnMapEnd execute. For such slots only the handling state bound to the previous map may be cleared;
 *    a full ResetClientState here would also wipe the just-established returning-player identity and interception flags.
 *  - Slots with no player are cleared entirely, so leftover records do not affect the next user.
 */
void ResetClientStatesOnMapEnd()
{
    for (int i = 1; i <= MaxClients; i++)
    {
        // OnMapEnd clears all player tags
        ClearTags(i);

        // On a map change players reconnect first (OnClientPutInServer has already re-determined returning players and set g_bBlockedOnce),
        // and only afterwards does OnMapEnd execute; so online slots must not be fully reset, otherwise the just-established
        // returning-player tags and interception flags would be cleared along with everything else.
        if (!IsClientConnected(i))
        {
            ResetClientState(i);
            continue;
        }

        // Online slot: clear only the handling state bound to the "previous map", keeping g_bIsOldPlayer / g_bBlockedOnce
        g_bOldSearching[i]     = false;
        g_bOldPlayerPending[i] = false;
        g_iOldPendingTicks[i]  = 0;
        g_iOldMode[i]          = OLD_MODE_NONE;
        g_iOldRecordedTeam[i]  = 0;
    }
}

/**
 * Update the server's total player count and sync it to the engine ConVars
 * Computed from All_round_survivor_number_of_players + All_round_Infection_number_of_players
 *      + All_round_spectator_number_of_players
 *
 * All_round_spectator_number_of_players is only added to the total here (to reserve slots for spectators),
 * and does not take part in any team limit check.
 */
void UpdateServerNowPlayers()
{
    int newNow = g_iCvars[Cvar_MaxSurvivor] + g_iCvars[Cvar_MaxInfected] + g_iCvars[Cvar_MaxSpectator];

    if (newNow == g_iServerNowPlayers)
        return;

    g_iServerNowPlayers = newNow;

    // Avoid locking the server at zero when the initial value is 0
    if (newNow <= 0)
        return;

    if (sv_maxplayers != null)
        sv_maxplayers.SetInt(newNow);

    if (sv_visiblemaxplayers != null)
        sv_visiblemaxplayers.SetInt(newNow);
}

/**
 * Count the number of players in the specified team
 * @param team         team number (2=survivors, 3=infected)
 * @param includeBots  whether to include Bots (false=count real players only)
 * @return             the number of players in that team
 */
int GetTeamPlayers(int team, bool includeBots)
{
    int num;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i))
            continue;

        // The Bot spawning functions do not introduce the concept of idle players; count by actual team only
        // Idle players belong to the spectator team and are not counted as survivors
        if (GetClientTeam(i) != team)
            continue;

        if (!includeBots && IsFakeClient(i))
            continue;

        num++;
    }
    return num;
}

/**
 * Counts "player survivors": real players + survivor Bots with m_humanSpectatorUserID (idle / transition placeholder).
 * Normal AI Bots are not counted; a Bot with a binding already represents its idle player, so the spectator client is not counted again.
 * @return player-survivor count
 */
int GetSurvivorPlayerCount()
{
    int count = 0;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i))
            continue;

        // A survivor Bot with m_humanSpectatorUserID counts as one "player survivor".
        // This covers transition placeholder Bots / idle Bots; the idle player's own client is not counted a second time.
        if (IsFakeClient(i))
        {
            if (GetClientTeam(i) == TEAM_SURVIVOR &&
                GetEntProp(i, Prop_Send, "m_humanSpectatorUserID") != 0)
            {
                count++;
            }
            continue;
        }

        // Only count a real player who is actually on the survivor team.
        // An idle player's client is on the spectator team, but its Bot is counted in the branch above.
        if (GetClientTeam(i) == TEAM_SURVIVOR)
            count++;
    }
    return count;
}

/**
 * Counts the current number of real-player infected (excluding Bots)
 * @return real infected count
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
 * Determine whether a client is currently a "free survivor Bot available for takeover"
 * Conditions: in game, is a Bot, survivor team, alive, not idle-spectated by a real player
 * Used as the second check for "is the Bot locked in the previous tick still usable"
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
 * Ensure a "free survivor Bot available for takeover" exists on the field
 *
 * Reuses the plugin's existing Bot creation chain (SpawnExtraSurBot → SpawnSurBot → NextBotCreatePlayerBot
 * plus respawn) to proactively add one Bot before searching for takeover, so the search almost always succeeds immediately,
 * instead of waiting around for the game to spawn one itself.
 *
 * [Creation is only forbidden while "the engine is restoring transition Bots" or "the chapter-end returning-player handling phase" is active]
 *   The criteria are PrepRestoreBots() (CDirector::IsInTransition && SavedSurvivorBotsCount>0)
 *   and IsCampaignScenario() && g_iOldPhaseState != OLD_PHASE_OFF, not a blanket rule based on
 *   the "chapter end / map change" scenario. Creating manually inside the restore window makes Bots appear out of nowhere,
 *   which causes character mix-ups, items appearing from nothing, etc.; once the window ends (including the end of chapter-end returning-player handling),
 *   backfilling is allowed again. The round must also have started and the survivor target not be reached, to avoid exceeding the count.
 *
 * Deliberately avoids SpawnCheck(): it backfills all Bots up to the effective target, while only one is needed here;
 * gates such as round not started, transition restore window, and count already full are checked by this function itself.
 *
 * @return BOT_ENSURE_EXISTING / BOT_ENSURE_SPAWNED / BOT_ENSURE_NONE (see the enum definition)
 */
int EnsureFreeSurvivorBot(int client)
{
    // A free Bot already exists and is usable directly (no delay needed; the caller takes over immediately)
    if (FindFreeSurvivorBot() != 0)
        return BOT_ENSURE_EXISTING;

    // Chapter-end returning-player handling phase: the engine is restoring from the previous chapter's transition info / waiting for returning players to take over;
    // the plugin must never proactively add a Bot here (to avoid exceeding the count / scrambling characters with the engine-restored Bots).
    // Note: this applies only to the returning-player handling phase; after handling ends, sm_join / new-player assignment may still backfill
    // (after clearing the Bots, a stress-test sm_join input needs to be able to create a Bot).
    if (IsCampaignScenario() && g_iOldPhaseState != OLD_PHASE_OFF)
    {
        DebugLog("[EnsureBot] client=%d chapter-end returning-player handling phase: not creating a Bot proactively (waiting for engine restore / handling to end)", client);
        return BOT_ENSURE_NONE;
    }

    // The engine is restoring its own batch of Bots from transition info: query only, never create.
    // [Criterion note] This must be based on PrepRestoreBots() (whether the engine is restoring transition Bots):
    //   approximating it with "scenario + returning-player handling state" misses the window of "chapter-end scenario + returning-player handling already ended +
    //   the engine is still restoring", so the plugin creates first and the engine then creates another batch → the count breaks the cap.
    if (ShouldDeferForBotRestore(client, "bot backfill"))
    {
        DebugLog("[EnsureBot] client=%d the engine is restoring transition Bots; skipping proactive creation", client);
        return BOT_ENSURE_NONE;
    }

    // Do not create when the round has not started, to avoid spawning Bots before entities are ready
    if (!g_bRoundStart)
        return BOT_ENSURE_NONE;

    // Never backfill once the survivor team (real players + Bots) has reached the effective target: otherwise it would exceed
    // GetEffectiveSurvivorTarget() and add one extra Bot
    if (GetTeamPlayers(TEAM_SURVIVOR, true) >= GetEffectiveSurvivorTarget())
        return BOT_ENSURE_NONE;

    // Throttle: at most one backfill per second for the same player, to avoid repeated Bot creation across frames / calls
    if (client >= 1 && client <= MaxClients)
    {
        if (g_fLastBotSpawnTime[client] != 0.0 && (GetEngineTime() - g_fLastBotSpawnTime[client]) < 1.0)
            return BOT_ENSURE_NONE;
        g_fLastBotSpawnTime[client] = GetEngineTime();
    }

    DebugLog("[EnsureBot] client=%d no free Bot on the field (not in the transition restore window); proactively adding one survivor Bot", client);
    SpawnExtraSurBot();
    return (FindFreeSurvivorBot() != 0) ? BOT_ENSURE_SPAWNED : BOT_ENSURE_NONE;
}

/**
 * Find a free and alive survivor Bot
 * Conditions: in game, is a Bot, survivor team, alive, not idle-spectated by a real player
 * @return the Bot's client index, or 0 if none is found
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

// Check whether every Bot on the survivor team is dead (Bots exist but all of them are dead)
bool AreAllSurvivorBotsDead()
{
    bool hasBot = false;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && IsFakeClient(i) && GetClientTeam(i) == TEAM_SURVIVOR)
        {
            hasBot = true;
            if (IsPlayerAlive(i))
                return false;    // there is a living Bot
        }
    }
    return hasBot;    // Bots exist and all of them are dead
}

// Find a dead survivor Bot that is not attached to an idle player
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

// Let the player take over a dead Bot directly (no early respawn; the game's normal mechanic handles respawning)
// After takeover the player inherits that Bot's character identity; the dead state is handled by the game's normal respawn mechanic
void TakeOverDeadBot(int client, int bot)
{
    if (!bot || !IsClientInGame(bot))
        return;

    // Attach to and take over the dead Bot directly (character identity stays unchanged)
    L4D_SetHumanSpec(bot, client);
    L4D_TakeOverBot(client);
}

/**
 * Get the real player currently idle-spectating the specified Bot
 * @param client the Bot's client index
 * @return the idle player's client index, or 0 if there is none
 */
int GetIdlePlayerOfBot(int client)
{
    if (!HasEntProp(client, Prop_Send, "m_humanSpectatorUserID"))
        return 0;

    return GetClientOfUserId(GetEntProp(client, Prop_Send, "m_humanSpectatorUserID"));
}

/**
 * Check the command cooldown
 * Prevents players from maliciously spamming commands in a loop
 * @param client player client index
 * @return true=allowed to execute, false=still cooling down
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
 * Show hint text to a spectating player
 * Different content is shown depending on whether infected joining is enabled
 * @param client player client index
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
// ==================== Weapon assignment (bots integration feature) ====================

// Weapon config CVar changed callback
void CvarChanged_Weapon(ConVar convar, const char[] oldValue, const char[] newValue)
{
    GeCvars_Weapon();
}

// Parse the CVar values of each weapon slot and build the list of allowed weapon indices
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

// Check whether the given slot has no weapon configured at all (true means an empty slot)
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

// Read the melee weapon script list available on the current map from the string table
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

// Give the player a melee weapon: prefer the specified name; fall back to a random available one if unavailable on this map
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

// ==================== SDKCall wrapper functions ====================

// Attach the spectator to the specified Bot (calls SurvivorBot::SetHumanSpectator), set the observer target and observer mode
void SetHumanSpec(int bot, int client)
{
    SDKCall(g_hSDK_SurvivorBot_SetHumanSpectator, bot, client);
    SetEntPropEnt(client, Prop_Send, "m_hObserverTarget", bot);
    if (GetEntProp(client, Prop_Send, "m_iObserverMode") == OBSERVER_MODE_ROAMING)
        SetPlayerObserverMode(client, OBSERVER_MODE_CHASE);
}

// Let the player take over the Bot they are attached to (calls CTerrorPlayer::TakeOverBot)
void TakeOverBot(int client)
{
    SDKCall(g_hSDK_CTerrorPlayer_TakeOverBot, client, true);
}

// ==================== DHook dynamic hooks ====================

DynamicDetour g_ddOnChangeChapterVote;    // Built-in map-change vote result
DynamicDetour g_ddOnChangeMissionVote;    // Built-in map-change vote (mission variant)
DynamicDetour g_ddRestart;  // CDirector::Restart, wipe / restart the current campaign
DynamicDetour g_ddTakeOverIdlePlayers;  // exact engine loop that takes over idle players before map change

// Set up all DHook / DynamicDetour hooks required by the plugin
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

    // Intercept the game's automatic team assignment
    dDetour = DynamicDetour.FromConf(hGameData, "DD::CTerrorPlayer::AutoSelectTeam");
    if (!dDetour)
        SetFailState("Failed to create DynamicDetour: \"DD::CTerrorPlayer::AutoSelectTeam\" (%s)", PLUGIN_VERSION);
    if (!dDetour.Enable(Hook_Pre, DD_CTerrorPlayer_AutoSelectTeam_Pre))
        SetFailState("Failed to detour pre: \"DD::CTerrorPlayer::AutoSelectTeam\" (%s)", PLUGIN_VERSION);

    // Intercept the engine's NewPlayer automatic team selection / Bot possession:
    //   Intercepting ChangeTeam(0) alone is not enough to stop automatic assignment; the engine's CDirector::UpdateNewPlayers
    //   calls JoinNewPlayer → NewPlayerPossessBot on players still at TEAM_UNASSIGNED(0),
    //   bypassing the plugin's All_round_automatic_faction policy and sending them straight into the survivor team.
    dDetour = DynamicDetour.FromConf(hGameData, "DD::CDirector::JoinNewPlayer");
    if (dDetour == null)
    {
        optionalFailed = true;
        LogError("Failed to create DynamicDetour \"DD::CDirector::JoinNewPlayer\"; the engine may still assign players on its own during the TEAM_UNASSIGNED window (the FinishOldPhase fallback sets them to spectator)");
        PrintToServer("[NewPlayer] Engine JoinNewPlayer interception: unavailable (missing signature)");
    }
    else if (!dDetour.Enable(Hook_Pre, DD_CDirector_JoinNewPlayer_Pre))
    {
        optionalFailed = true;
        LogError("Failed to hook \"DD::CDirector::JoinNewPlayer\" Pre; the engine may still assign players on its own during the TEAM_UNASSIGNED window");
        PrintToServer("[NewPlayer] Engine JoinNewPlayer interception: hook failed");
    }
    else
    {
        PrintToServer("[NewPlayer] Engine JoinNewPlayer interception: enabled");
    }

    // Opening unfreeze: CBasePlayer::UnlockPlayer Post
    // When the engine's opening freeze ends, it calls UnlockPlayer on all players (spectators included); its internal
    // SetMoveType(MOVETYPE_WALK) overwrites the MOVETYPE_OBSERVER we set;
    // so here we wait for the unlock to finish, then apply the one-shot initial spectator view, fixing move=2 at the root.
    dDetour = DynamicDetour.FromConf(hGameData, "DD::CBasePlayer::UnlockPlayer");
    if (dDetour == null)
    {
        optionalFailed = true;
        g_bInitialUnlockHookReady = false;
        LogError("Failed to create DynamicDetour \"DD::CBasePlayer::UnlockPlayer\"; after the opening unfreeze, spectator free flight may not be restored (move=2)");
        PrintToServer("[InitialSpectator] CBasePlayer::UnlockPlayer hook: unavailable (missing signature)");
    }
    else if (!dDetour.Enable(Hook_Post, DD_CBasePlayer_UnlockPlayer_Post))
    {
        optionalFailed = true;
        g_bInitialUnlockHookReady = false;
        LogError("Failed to hook \"DD::CBasePlayer::UnlockPlayer\" Post; after the opening unfreeze, spectator free flight may not be restored (move=2)");
        PrintToServer("[InitialSpectator] CBasePlayer::UnlockPlayer hook: hook failed");
    }
    else
    {
        g_bInitialUnlockHookReady = true;
        PrintToServer("[InitialSpectator] CBasePlayer::UnlockPlayer hook: enabled");
    }

    // Before the chapter-end transition restoration: when the returning-player phase has ended and this player has lost returning-player status (timed out / gave up waiting),
    // we must unbind their placeholder Bot before the engine's TakeOverBot, otherwise TakeOverBot kicks the placeholder Bot,
    // and the plugin then sends the real player back to spectator, losing the placeholder Bot.
    dDetour = DynamicDetour.FromConf(hGameData, "DD::CTerrorPlayer::OnEndChangeLevel");
    if (dDetour == null)
    {
        optionalFailed = true;
        LogError("Failed to create DynamicDetour \"DD::CTerrorPlayer::OnEndChangeLevel\"; a timed-out returning player's placeholder Bot may be kicked by the engine's TakeOverBot during restoration");
        PrintToServer("[OldPhase] CTerrorPlayer::OnEndChangeLevel placeholder pre-unbind hook: unavailable (missing signature)");
    }
    else if (!dDetour.Enable(Hook_Pre, DD_CTerrorPlayer_OnEndChangeLevel_Pre))
    {
        optionalFailed = true;
        LogError("Failed to hook \"DD::CTerrorPlayer::OnEndChangeLevel\" Pre; a timed-out returning player's placeholder Bot may be kicked by the engine's TakeOverBot during restoration");
        PrintToServer("[OldPhase] CTerrorPlayer::OnEndChangeLevel placeholder pre-unbind hook: hook failed");
    }
    else
    {
        PrintToServer("[OldPhase] CTerrorPlayer::OnEndChangeLevel placeholder pre-unbind hook: enabled");
    }

    dDetour = DynamicDetour.FromConf(hGameData, "DD::CCSPlayer::ChangeTeam");
    if (!dDetour)
        SetFailState("Failed to create DynamicDetour: \"DD::CCSPlayer::ChangeTeam\" (%s)", PLUGIN_VERSION);
    if (!dDetour.Enable(Hook_Pre, DD_CCSPlayer_ChangeTeam_Pre))
        SetFailState("Failed to detour pre: \"DD::CCSPlayer::ChangeTeam\" (%s)", PLUGIN_VERSION);

    // Built-in map-change vote: OnChangeChapterVote runs before the engine takes over idle players / queues changelevel
    g_ddOnChangeChapterVote = DynamicDetour.FromConf(hGameData, "DD::CDirector::OnChangeChapterVote");
    if (!g_ddOnChangeChapterVote)
        SetFailState("Failed to create DynamicDetour \"DD::CDirector::OnChangeChapterVote\" (%s)", PLUGIN_VERSION);
    if (!g_ddOnChangeChapterVote.Enable(Hook_Pre, DD_CDirector_OnChangeChapterVote_Pre))
        SetFailState("Failed to hook \"DD::CDirector::OnChangeChapterVote\" Pre (%s)", PLUGIN_VERSION);

    g_ddOnChangeMissionVote = DynamicDetour.FromConf(hGameData, "DD::CDirector::OnChangeMissionVote");
    if (!g_ddOnChangeMissionVote)
        SetFailState("Failed to create DynamicDetour \"DD::CDirector::OnChangeMissionVote\" (%s)", PLUGIN_VERSION);
    if (!g_ddOnChangeMissionVote.Enable(Hook_Pre, DD_CDirector_OnChangeMissionVote_Pre))
        SetFailState("Failed to hook \"DD::CDirector::OnChangeMissionVote\" Pre (%s)", PLUGIN_VERSION);

    // Restarting the current campaign goes through CDirector::Restart; Restart internally calls
    // sub_1026D980 to take over idle players automatically. The Pre hook snapshots and unbinds first, matching the handling before a successful map change.
    // Use the gamedata OS offset to determine the platform, avoiding some Left4DHooks versions
    // returning an inconsistent L4D_GetServerOS value, which made Linux take the Windows-only signature by mistake.
    int serverOS = hGameData.GetOffset("OS");
    bool isWindowsServer = (serverOS == 0);
    if (isWindowsServer)
    {
        g_ddRestart = DynamicDetour.FromConf(hGameData, "DD::CDirector::Restart");
        if (g_ddRestart != null)
        {
            if (g_ddRestart.Enable(Hook_Pre, DD_CDirector_Restart_Pre))
                DebugLog("[SetupDetours] CDirector::Restart hook installed");
            else
            {
                optionalFailed = true;
                LogError("Failed to hook \"DD::CDirector::Restart\" Pre");
            }
        }
        else
        {
            optionalFailed = true;
            LogError("Failed to create DynamicDetour \"DD::CDirector::Restart\"");
        }
    }

    // Automatic takeover loop on the changelevel path; coexists with the Restart path.
    if (isWindowsServer)
    {
        g_ddTakeOverIdlePlayers = DynamicDetour.FromConf(hGameData, "DD::CDirector::TakeOverIdlePlayersForChangelevel");
        if (g_ddTakeOverIdlePlayers != null)
        {
            if (g_ddTakeOverIdlePlayers.Enable(Hook_Pre, DD_CDirector_TakeOverIdlePlayers_Pre))
                DebugLog("[SetupDetours] TakeOverIdlePlayersForChangelevel hook installed");
            else
            {
                optionalFailed = true;
                LogError("Failed to hook \"DD::CDirector::TakeOverIdlePlayersForChangelevel\" Pre");
            }
        }
        else
        {
            optionalFailed = true;
            LogError("Failed to create DynamicDetour \"DD::CDirector::TakeOverIdlePlayersForChangelevel\" (Windows signature only)");
        }
    }

    if (optionalFailed)
        DebugLog("[SetupDetours] DHook initialization finished: some optional hooks failed; see the LogError output above for details");
    else
        DebugLog("[SetupDetours] All DHook hooks created successfully");
}

// GoAwayFromKeyboard Pre hook: let plugin-initiated calls through, block players from idling on their own during the returning-player restoration phase,
// and mark GoAway as in progress so GiveDefaultItems Pre lets the engine's default equipment grant through.
MRESReturn DD_CTerrorPlayer_GoAwayFromKeyboard_Pre(int pThis, DHookReturn hReturn)
{
    // Let it through when the plugin itself needs to turn a returning player back into an idle player (Timer_ForceGoAwayFromKeyboard).
    // Otherwise the interception during the restoration phase would also block the plugin's own call, and an idle returning player could never return to idle.
    // Match precisely on pThis so the flag is not misattributed to other players.
    if (pThis >= 1 && pThis <= MaxClients && g_bForcingGoAway[pThis])
    {
        g_bForcingGoAway[pThis] = false;
        g_bGoAwayInProgress      = true;
        return MRES_Ignored;
    }

    // Map-change restoration phase: silently forbid players from going go_away_from_keyboard on their own, preventing them from becoming idle players while teams are being assigned
    if (IsOldPhaseRestrictionActive())
        return MRES_Supercede;

    g_bGoAwayInProgress = true;
    return MRES_Ignored;
}

// ============================================================================
// PlayerRunCommand Pre hook: read the real mouse movement of this frame as the criterion for "is the player operating"
//
//   Why not use the view angle delta of OnPlayerRunCmd:
//     angles is the "final view" (= the result after mouse input + camera override), it cannot distinguish
//       · the player really moved the mouse
//       · the engine took over the camera (death cam following teammates, spectating a Bot, cutscenes)
//     The latter makes a dead player be judged as "operating" every one or two seconds, and the AFK timer never resets.
//
//   This hook gets the CUserCmd and reads mousedx/mousedy directly:
//     these two values are the raw mouse movement reported by the client, non-zero only when the mouse really moves,
//     and stay 0 when the camera is taken over; active and passive are thus completely separated.
//
//   Cost: once per usercmd (about tickrate × number of online players), only two 16-bit reads.
// ============================================================================
MRESReturn DD_CTerrorPlayer_PlayerRunCommand_Pre(int pThis, DHookParam hParams)
{
    if (pThis < 1 || pThis > MaxClients)
        return MRES_Ignored;
    if (!IsClientInGame(pThis) || IsFakeClient(pThis))
        return MRES_Ignored;

    int ucmd = hParams.Get(1);    // CUserCmd* (passed as int, an x86 pointer is a 32-bit value)
    if (ucmd <= 0x10000)          // Null pointer / clearly invalid address, skip directly
        return MRES_Ignored;

    int dx = LoadFromAddress(view_as<Address>(ucmd + USERCMD_OFF_MOUSEDX), NumberType_Int16);
    int dy = LoadFromAddress(view_as<Address>(ucmd + USERCMD_OFF_MOUSEDY), NumberType_Int16);

    if (dx == 0 && dy == 0)
        return MRES_Ignored;    // Mouse did not move this frame

    MarkPlayerActive(pThis);

    // Mouse movement while dead = the player is really present and watching → revoke the "should idle after respawn" flag
    if (!IsPlayerAlive(pThis))
        g_bAfkAtDeath[pThis] = false;

    return MRES_Ignored;
}

// GoAwayFromKeyboard Post hook: end the default-equipment-grant pass-through state during GoAway
MRESReturn DD_CTerrorPlayer_GoAwayFromKeyboard_Post(int pThis, DHookReturn hReturn)
{
    g_bGoAwayInProgress = false;
    return MRES_Ignored;
}

/**
 * Intercept CCSPlayer::ChangeTeam
 *
 * Design intent:
 *  When a player joins the server, the game automatically assigns a team once. The plugin intercepts this one assignment,
 *  keeps the player in spectator, and decides the team itself (new players go through the new player handling module,
 *  returning players go through the returning-player handling module). Handle everything in spectator to avoid the survivor Bot state being updated.
 *
 * Three cases:
 *  1. Returning player (including chapter end / map change): the one time the engine sets them to "unassigned", it is uniformly changed to spectator,
 *     and then HandleOldPlayerRole starts handling, so the final team is entirely decided by the plugin
 *  2. New player: change "unassigned" to spectator; whether to continue assigning is jointly decided by All_round_automatic_faction
 *     and whether the returning-player handling phase has ended
 *  3. Any other later team changes (the player pressing the left mouse button to take over, etc.): not intervened
 */
MRESReturn DD_CCSPlayer_ChangeTeam_Pre(int pThis, DHookParam hParams)
{
    int client = pThis;
    int team   = hParams.Get(1);

    if (client < 1 || client > MaxClients || !IsClientInGame(client) || IsFakeClient(client))
        return MRES_Ignored;

    // After OnClientDisconnect has already run (g_bBlockedOnce and other state cleared), the engine may still send a late
    // ChangeTeam(0) to finish the disconnect; this is not a new player joining, so it must never rewrite the team, schedule a hint, or assign a team.
    if (g_bClientDisconnecting[client])
    {
        DebugLog("[ChangeTeam] client=%d is disconnecting, letting the engine's wrap-up team change through ->%d (not treated as a new player)",
                 client, team);
        return MRES_Ignored;
    }

    // [Feature switch] When automatic faction handling is disabled (All_round_auto_faction_enable=0):
    // do not intervene in team changes at all, not even log anything, and leave it entirely to the game itself.
    // This step also blocks: setting the team to 1 on connect (to prevent automatic assignment by the game),
    // the spectator placeholder for returning players, and the assignment scheduling for new players — i.e. the whole automatic faction handling.
    if (!IsAutoFactionAllowed())
        return MRES_Ignored;

    DebugLog("[ChangeTeam] client=%d ->%d auto=%d old=%d blocked=%d campaign=%d tags=%d",
             client, team, g_bAutoTeamChange[client], g_bIsOldPlayer[client],
             g_bBlockedOnce[client], IsCampaignScenario(), g_iTags[client]);

    // Team change triggered by the plugin itself, let it through (prevents recursion)
    if (g_bAutoTeamChange[client])
        return MRES_Ignored;

    // The automatic assignment has already been intercepted once, let it through (only once per map)
    if (g_bBlockedOnce[client])
        return MRES_Ignored;

    // ========================================================================
    // Returning player: when the engine sets the initial "unassigned" state (ChangeTeam(0)), handling uniformly starts here.
    //
    // Why this step must be waited for:
    //   After the engine sets the player to team 0, it takes 1~2 seconds to actually assign a team.
    //   If the team is changed immediately inside OnClientPutInServer, the change would be overwritten by the subsequent engine assignment.
    //
    // Why this ChangeTeam must also be intercepted into spectator:
    //   Handle everything in spectator to avoid the survivor Bot state being updated.
    //   Once intercepted, the player lands directly in spectator; the engine will no longer push them into survivor on its own,
    //   and the final team is entirely decided by the returning-player handling module.
    // ========================================================================
    if (g_bIsOldPlayer[client])
    {
        g_bBlockedOnce[client] = true;

        if (team != TEAM_SPECTATOR)
        {
            hParams.Set(1, TEAM_SPECTATOR);
            DebugLog("[ChangeTeam] returning player client=%d target team %d -> spectator (handling starts immediately after)", client, team);

            // ChangeTeam has not taken effect yet, so schedule handling for the next frame; if the team is still 0 at that point,
            // Timer_OldPlayerDeferred retries every 0.2 seconds (at most 5 times)
            CreateTimer(0.0, Timer_OldPlayerDeferred, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
            return MRES_ChangedHandled;
        }

        // The engine was already setting them to spectator: handle after ChangeTeam finishes
        CreateTimer(0.0, Timer_OldPlayerDeferred, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
        return MRES_Ignored;
    }

    // ========================================================================
    // New player: take over as soon as the engine sets the initial "unassigned" state
    //
    // During the connection process the engine first calls ChangeTeam(0) to set the player to "unassigned",
    // and only afterwards actually assigns a team. Here we intervene at the [former]:
    //   1. Change the target team to spectator(1) — decided by the plugin, not letting the engine assign on its own
    //      this step is independent of All_round_automatic_faction and always runs:
    //      the goal is to make the engine consider this player no longer "unassigned", so that from the root
    //      its own team assignment is never triggered (otherwise there would be spectator→survivor→spectator back-and-forth churn,
    //      and survivor Bots would be refreshed).
    //   2. Whether to then assign a team for them is strictly decided by All_round_automatic_faction,
    //      and assignment is only allowed after the returning-player handling phase has ended.
    // ========================================================================
    if (team == 0)
    {
        g_bBlockedOnce[client] = true;
        hParams.Set(1, TEAM_SPECTATOR);

        if (IsOldPhaseRestrictionActive())
        {
            // The new player handling module is suspended during the returning-player handling restriction; assignments are released uniformly around its end
            DebugLog("[ChangeTeam] new player client=%d engine init(->0), assignment deferred during the handling phase", client);
        }
        else if (g_iCvars[Cvar_AutoFaction] > 0)
        {
            CreateTimer(1.0, Timer_AutoAssignFaction, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
            DebugLog("[ChangeTeam] new player client=%d engine init(->0), plugin changed to spectator and scheduled automatic assignment", client);
        }
        else
        {
            // Assignment policy is 0: the new player handling module does not assign; the player stays spectator (show a hint on how to manually join a team)
            CreateTimer(3.0, Timer_DelayedSpectatorHint, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
            DebugLog("[ChangeTeam] new player client=%d engine init(->0), plugin changed to spectator (assignment policy=0, no assignment)", client);
        }

        return MRES_ChangedHandled;
    }

    g_bBlockedOnce[client] = true;
    hParams.Set(1, TEAM_SPECTATOR);

    // After interception the plugin automatically assigns a team (no assignment during the returning-player handling phase)
    if (!IsOldPhaseRestrictionActive() && g_iCvars[Cvar_AutoFaction] > 0)
        CreateTimer(1.0, Timer_AutoAssignFaction, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);

    DebugLog("[ChangeTeam] new player client=%d target team %d intercepted to spectator (fallback path)", client, team);
    return MRES_ChangedHandled;
}

/**
 * Deferred entry point for returning-player handling
 * Executed one frame late to let ChangeTeam take effect and the player's team state settle;
 * if ChangeTeam has still not landed by then (team is still 0), retry every 0.2 seconds, at most 5 times;
 * It is fine if it never arrives — Timer_OldPhaseCheck has a broader fallback.
 */
static int g_iDeferredRetry[MAXPLAYERS + 1];    // Retry count while waiting for the engine's ChangeTeam(0) to land (at most 5 times)

public Action Timer_OldPlayerDeferred(Handle timer, int userid)
{
    int client = GetClientOfUserId(userid);
    if (!client || !IsClientInGame(client) || IsFakeClient(client))
        return Plugin_Stop;

    // [Master switch] Do not handle when automatic faction handling is disabled
    if (!IsAutoFactionAllowed())
        return Plugin_Stop;

    if (!g_bIsOldPlayer[client])
    {
        DebugLog("[OldPhase] client=%d deferred handling entry exit: no longer a returning player (may have disconnected and reconnected)", client);
        return Plugin_Stop;
    }

    if (GetClientTeam(client) == 0 && g_iDeferredRetry[client] < 5)
    {
        g_iDeferredRetry[client]++;
        DebugLog("[OldPhase] client=%d team still 0 (unassigned), waiting for engine assignment for the %d time",
                 client, g_iDeferredRetry[client]);
        CreateTimer(0.2, Timer_OldPlayerDeferred, userid, TIMER_FLAG_NO_MAPCHANGE);
        return Plugin_Stop;
    }

    g_iDeferredRetry[client] = 0;

    HandleOldPlayerRole(client, GetClientTeam(client));
    return Plugin_Stop;
}

// Intercept the game's automatic team selection
MRESReturn DD_CTerrorPlayer_AutoSelectTeam_Pre(int pThis, DHookReturn hReturn)
{
    int client = pThis;

    if (client < 1 || client > MaxClients || !IsClientInGame(client) || IsFakeClient(client))
        return MRES_Ignored;

    // [Master switch] When automatic faction handling is disabled, do not intercept automatic team selection either; leave it entirely to the game
    if (!IsAutoFactionAllowed())
        return MRES_Ignored;

    DebugLog("[AutoSelectTeam] client=%d auto=%d oldPhaseRestriction=%d old=%d",
             client, g_bAutoTeamChange[client], IsOldPhaseRestrictionActive(), g_bIsOldPlayer[client]);

    if (g_bAutoTeamChange[client])
        return MRES_Ignored;

    // During the returning-player handling phase all automatic team selection is forbidden (the team is entirely decided by the plugin)
    if (g_bIsOldPlayer[client] || IsOldPhaseRestrictionActive())
    {
        DHookSetReturn(hReturn, 0);
        return MRES_Supercede;
    }

    DHookSetReturn(hReturn, 0);
    return MRES_Supercede;
}

/**
 * Intercept the engine's CDirector::JoinNewPlayer (new player automatic team selection / Bot possession)
 *
 * After player_connect_full the engine adds the player to m_newPlayers; whenever UpdateNewPlayers() finds
 * that the player is still TEAM_UNASSIGNED(0), it calls JoinNewPlayer → NewPlayerPossessBot,
 * bypassing the plugin's ChangeTeam interception and the All_round_automatic_faction policy.
 *
 * After the map-change / chapter-end restoration times out, the fastest-connecting player may briefly stay at TEAM_UNASSIGNED(0);
 * intercepting only the first ChangeTeam(0) is not enough: once that signal is consumed by the returning-player / engine flow,
 * the engine still pushes the player into survivor on its own (seen as "one of the two spectators ended up in survivor").
 *
 * When automatic faction handling is enabled, the plugin is solely responsible for player teams and Bot occupation, so Supercede directly here.
 * When automatic faction handling is disabled, let it through and leave everything to the game itself.
 */
MRESReturn DD_CDirector_JoinNewPlayer_Pre(Address pThis, DHookParam hParams)
{
    if (!IsAutoFactionAllowed())
        return MRES_Ignored;

    DebugLog("[NewPlayer] Intercepting engine CDirector::JoinNewPlayer: automatic faction handling is enabled, skipping engine auto-assignment (the plugin handles it by policy)");
    return MRES_Supercede;
}

// GiveDefaultItems Pre hook: intercept the game's default equipment distribution and use the plugin's custom equipment distribution logic instead
MRESReturn DD_CTerrorPlayer_GiveDefaultItems_Pre(int pThis)
{
    if (!g_iCvars[Cvar_GiveType])
        return MRES_Ignored;
    // During GoAwayFromKeyboard let the engine's own equipment distribution through, so the Bot created by the idle transition does not lose its default equipment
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
 * jointeam 2 path: when the target Bot is already determined, send a reliable takeover VGUIMenu based on [the Bot's character].
 * Difference from TrySendTakeoverPrompt(): here the character comes from the Bot's model/character, and USERMSG_RELIABLE is used;
 * the automatic-assignment / returning-player idle paths use TrySendTakeoverPrompt() (character from the client's m_survivorCharacter).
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

// Determine the survivor character index from the player model path (0=Nick,1=Rochelle,2=Coach,3=Ellis,4=Bill,5=Zoey,6=Francis,7=Louis)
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

// Determine whether this player's equipment distribution should be ignored (Bot attached to an idle player, or the idle player is already attached to a Bot)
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

// Clear the player's weapon restore data (prevents old weapons from being restored automatically after a chapter end)
void ClearRestoreWeapons(int client)
{
    SetEntData(client, m_hWeaponHandle, 0, _, true);
    SetEntData(client, m_iRestoreAmmo, -1, _, true);
    SetEntData(client, m_restoreWeaponID, 0, _, true);
}

// ==================== Equipment distribution functions ====================

// Give the player the default equipment: remove all weapons first, then give throwables / healing items / pills / secondary weapon / primary weapon per the slot configuration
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

// Give the player a secondary weapon: indices 0-2 (pistol / magnum / chainsaw) go directly to GivePlayerItem; melee indices >2 call GiveMelee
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

// Give the player a primary weapon according to the slot config (random pick from the allowed list)
void GivePresetPrimary(int client)
{
    if (g_eWeapon[0].Count)
        GivePlayerItem(client, g_sWeaponName[0][g_eWeapon[0].Allowed[Math_GetRandomInt(0, g_eWeapon[0].Count - 1)]]);
}

// Check whether a weapon is Tier1 (the first 5 primaries: SMG / MP5 / silenced SMG / pump shotgun / chrome shotgun)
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

// Give a primary weapon based on the average weapon quality of the currently alive survivors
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

// Remove all of the player's weapons (5 slots + hidden weapon) and destroy the weapon entities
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

// Custom random integer function (replaces GetRandomInt to avoid bias in some environments)
#define SIZE_OF_INT 2147483647
int Math_GetRandomInt(int min, int max)
{
    int random = GetURandomInt();
    if (random == 0)
        random++;
    return RoundToCeil(float(random) / (float(SIZE_OF_INT) / float(max - min + 1))) + min - 1;
}

// ==================== Event callbacks ====================

// Finale vehicle leaving event: create extra info_survivor_position entities for survivors beyond 4 (fixes the 5+ players boarding issue)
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
// AFK kick system (integrated from l4d2_kick_afk_player)
// ============================================================================

/**
 * Immediately clear the player's returning-player mark
 * Called before auto-kicking an AFK player, avoiding reliance on the delayed cleanup mechanism of OnClientDisconnect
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

// The AFK kick cvars are now all cached by UpdateCvars; changes are handled by OnCvarChanged

/**
 * sm_timer - admin turns auto-kick on or off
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
                    // Turn off: clear all kick timers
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
                    // Turn on: reset all counters and make sure the check timer exists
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
 * Player disconnects: clear that slot's AFK timing and notice state
 *   (The global timer holds no player-level handles, so no timers need to be cleaned up here)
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
 * Round end: reset every player's inactivity timing
 *
 *   A new round means everyone's state is refreshed; clearing uniformly prevents leftover counts from the previous round
 *   from kicking people right at the start of the new round. The global timer itself does not need to be recreated.
 */
public void Event_KickAfkRoundEnd(Event event, const char[] name, bool dontBroadcast)
{
    for (int i = 1; i <= MaxClients; i++)
        ClearJoinMarks(i);
    KickAfk_ResetAllCounters();
}

/**
 * Get a player's "inactivity kick" threshold (seconds)
 *   All_round_afk_kick = 0: feature off → 0 (no kick)
 *   All_round_afk_kick = 1: admins immune, regular players use All_round_afk_player_kick_time
 *   All_round_afk_kick = 2: admins use All_round_afk_player_kick_time_admin, everyone else uses the player threshold
 * @param client player index
 * @return threshold in seconds; 0 means no kick
 */
float KickAfk_GetKickTime(int client)
{
    if (g_iCvars[Cvar_KickAfk] == 0 || !g_bKickAfkTimerEnabled)
        return 0.0;

    bool isAdmin = KickAfk_CheckAdmin(client);

    if (g_iCvars[Cvar_KickAfk] == 2)
        return isAdmin ? g_fCvars[Cvar_KickAdminTime] : g_fCvars[Cvar_KickPlayerTime];

    // == 1: admins are immune
    return isAdmin ? 0.0 : g_fCvars[Cvar_KickPlayerTime];
}

/**
 * Record one player action (the unified "activity signal" entry point)
 *
 *   Activity signal sources: keys / impulses (OnPlayerRunCmd), mouse movement (PlayerRunCommand Pre's
 *   mousedx/mousedy), chat, the voice wheel, and joining the server (OnClientPutInServer). It is responsible for three things:
 *     1. Refresh the last-activity time g_fLastActiveTime used by the AFK auto-move-to-spectator
 *     2. Zero the inactivity kick counter g_iKickLookOnPlayer (the only reset point for the kick criterion)
 *     3. ② If an AFK warning has already been announced:
 *        - non-spectator / idle player: show Interrupted (the AFK timing was interrupted);
 *        - was a spectator before and is still a spectator: delay SPECTATOR_HINT_DELAY seconds, then re-send PrintSpectatorHint
 *
 * @param client player index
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

    // [Suppress the countdown] As soon as any action is captured, turn off countdown refreshes for a while.
    //   This way, even if the counter was not zeroed because some input was not captured, no new hint
    //   will override the PrintSpectatorHint re-sent 0.5 seconds later below.
    g_fAfkHintSuppressUntil[client] = GetGameTime() + AFK_HINT_SUPPRESS_GRACE;

    // ② A spectator who was AFK for the full notice duration then resumes activity → delay 0.5 seconds before re-sending the team-assignment hint.
    //   [Why the delay] The moment the player resumes activity, the screen usually still shows lingering traces of
    //   the "about to be kicked" countdown hint; if PrintSpectatorHint were sent immediately, the new hint would be overridden by subsequent residual refreshes,
    //   and what the player actually sees would still be the countdown. After SPECTATOR_HINT_DELAY, the countdown hint has already
    //   faded out / stopped refreshing, so the black-background white-text box sent at that point can stably cover it.
    if (g_bAfkNoticeSent[client])
    {
        int faction = GetEffectiveFaction(client);

        if (faction == TEAM_SURVIVOR || faction == TEAM_INFECTED || faction == TEAM_IDLE)
        {
            // Survivor / infected / idle: directly show the black-background hint that the AFK timing was interrupted
            TPrintHint(client, "Interrupted");
        }
        else if (g_bAfkNoticeSpectator[client] && GetClientTeam(client) == TEAM_SPECTATOR)
        {
            // Spectator: keep the existing team-assignment guidance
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
 * The delayed callback for ②: re-send the "how to assign a team" hint to players still in spectator
 *
 *   The delay is determined by SPECTATOR_HINT_DELAY; see the explanation in MarkPlayerActive for its purpose.
 *   The player's state may have changed during that time (disconnected, joined the server, already assigned a team),
 *   so it must be re-validated here; the hint is only sent if the player is still a spectator.
 *
 * @param timer  timer handle
 * @param userid player userid
 * @return Action
 */
public Action Timer_SpectatorHintAfterAfk(Handle timer, int userid)
{
    // [Naming note] Cannot reuse the plugin's existing Timer_DelayedSpectatorHint:
    //   that one also starts a repeating hint timer (6 times in total including the first, about 28 seconds),
    //   which would spam the screen in the "AFK recovery" scenario. Here the hint is sent only once.
    if (g_bPluginShuttingDown)
        return Plugin_Stop;

    int client = GetClientOfUserId(userid);

    if (!client || !IsClientInGame(client) || IsFakeClient(client))
        return Plugin_Stop;

    // Already joined a team / switched to idle during the delay → no more hint
    if (GetClientTeam(client) != TEAM_SPECTATOR)
        return Plugin_Stop;

    // Renew the suppression window starting from "now": ensuring that for a while after this hint is sent,
    // the countdown does not immediately pop up again and override it.
    g_fAfkHintSuppressUntil[client] = GetGameTime() + AFK_HINT_SUPPRESS_GRACE;

    PrintSpectatorHint(client);
    return Plugin_Stop;
}

/**
 * Ensure the inactivity kick check timer exists (idempotent)
 */
void KickAfk_EnsureTimer()
{
    if (g_hKickAfkTimer == null)
        g_hKickAfkTimer = CreateTimer(1.0, Timer_KickAfkCheck, _, TIMER_REPEAT | TIMER_FLAG_NO_MAPCHANGE);
}

/**
 * Reset every player's inactivity timing and notice state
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
 * Inactivity kick check (global timer, runs once per second, iterates all real players)
 *
 * [Why a single global timer instead of one per player]
 *   Player-level timers have an unavoidable failure chain: after a player disconnects, GetClientOfUserId() returns 0,
 *   the callback cannot get the slot and therefore cannot null out the handle in the array; after the engine reclaims that handle,
 *   the array retains a "stale but non-null" value, and any later delete will throw
 *       Handle xxxxxxxx is invalid (error 3)
 *   The global timer holds no player-level handles, eliminating this problem at the root.
 *
 * [Criterion] Consecutive inactivity seconds g_iKickLookOnPlayer[]:
 *   zeroed by MarkPlayerActive() on any player action; this timer only does +1 per second;
 *   idle players and players in cutscenes / under Special Infected control are skipped (not counted and not kicked).
 */
public Action Timer_KickAfkCheck(Handle timer)
{
    // The plugin is unloading, stop immediately
    if (g_bPluginShuttingDown)
        return Plugin_Stop;

    if (g_iCvars[Cvar_KickAfk] == 0 || !g_bKickAfkTimerEnabled)
        return Plugin_Continue;

    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientConnected(i) || !IsClientInGame(i) || IsFakeClient(i))
            continue;

        // Idle is the result of the player deliberately running go_away_from_keyboard; it does not count as AFK and is not kicked
        if (GetEffectiveFaction(i) == TEAM_IDLE)
            continue;

        // Do not accumulate inactivity or refresh kick warnings during camera animations / Special Infected control
        if (ShouldPauseAfkTimer(i))
            continue;

        // Get this player's kick threshold; 0 means the feature is off or the player is immune
        float kickTime = KickAfk_GetKickTime(i);
        if (kickTime <= 0.0)
            continue;

        // ---- Threshold reached: kick ----
        //   [Must be placed before the countdown notice] otherwise, on the tick where the "remaining time is exactly 0",
        //   KickAfk_StandardizeTime(0) returns an empty string, the hint becomes
        //   "you will be kicked from the game in ", and only then is the kick performed.
        if (float(g_iKickLookOnPlayer[i]) >= kickTime)
        {
            char sTime[96];
            KickAfk_StandardizeTime(i, kickTime, sTime);
            KickAfk_RemoveOldPlayerMark(i);

            TPrintChatAllAfkKicked(i, kickTime);

            // Zero first, then KickClient, so that residual state during player_disconnect does not affect the next player in the same slot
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

        // ---- ① AFK reached the notice duration: refresh the "about to be kicked" countdown every second ----
        if (float(g_iKickLookOnPlayer[i]) >= AFK_NOTICE_TIME)
        {
            // Record the state once when first entering the notice phase, so ② can determine "whether the player was in spectator when notified"
            if (!g_bAfkNoticeSent[i])
            {
                g_bAfkNoticeSent[i]      = true;
                g_bAfkNoticeSpectator[i] = (GetClientTeam(i) == TEAM_SPECTATOR);
            }

            // [Suppression window] The player just acted → do not refresh the countdown hint this time,
            //   otherwise it would override the PrintSpectatorHint re-sent 0.5 seconds later.
            //   Note: only wrap the print itself in the if; do not continue --
            //   otherwise the g_iKickLookOnPlayer[i]++ at the end of the loop is skipped and the AFK timing freezes inside the window.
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
 * Check whether the player is an admin (ROOT permission)
 */
bool KickAfk_CheckAdmin(int client)
{
    if (GetUserFlagBits(client) & ADMFLAG_ROOT)
        return true;
    return false;
}

/**
 * Formats seconds into a readable time string (days/hours/minutes/seconds)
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
 * Player chat command listener (public chat say / team chat say_team); treated as player action, refreshes the AFK active time
 * say and say_team are console commands rather than game events, so they must be listened to with AddCommandListener
 */
public Action OnPlayerSay(int client, const char[] command, int argc)
{
    if (!client || !IsClientInGame(client) || IsFakeClient(client))
        return Plugin_Continue;
    MarkPlayerActive(client);

    // Chatting while dead = the player is present → clear the "should idle after respawn" mark
    if (!IsPlayerAlive(client))
        g_bAfkAtDeath[client] = false;

    return Plugin_Continue;
}

/**
 * Player uses the L4D2 voice wheel menu (Z/X key vocal commands); treated as player action, refreshes the AFK active time
 * L4D2 vocal commands are triggered through the speak / vocalize console commands rather than game events
 */
public Action OnPlayerRadioUsed(int client, const char[] command, int argc)
{
    if (!client || !IsClientInGame(client) || IsFakeClient(client))
        return Plugin_Continue;
    MarkPlayerActive(client);

    // Using the voice wheel while dead = the player is present → clear the "should idle after respawn" mark
    if (!IsPlayerAlive(client))
        g_bAfkAtDeath[client] = false;

    return Plugin_Continue;
}

// ============================================================================
// Scenario determination
// ============================================================================

/**
 * Whether this is a "chapter end" scenario
 * Chapter end: the engine places players back in place using the previous chapter's transition info; the plugin only verifies the team is correct,
 *       and must not actively rewrite CCSPlayer::ChangeTeam
 * Map change: equivalent to rejoining the server; the game assigns teams by the mode's default rules,
 *       so the plugin must take over uniformly: first push the player down to spectator, then decide the final team
 */
bool IsCampaignScenario()
{
    return g_bRestoreSkipSpawnCheck;
}

/**
 * Whether features related to "automatic faction handling" are allowed to run
 *
 * [Why use a cvar instead of checking mp_gamemode]
 *   Every mutation mode in Left 4 Dead 2 has its own distinct mp_gamemode value
 *   (mutation1…mutationN etc.), and they are all essentially campaign-derived gameplay,
 *   which needs this same automatic faction handling too. Hard-coding "only coop / realism count"
 *   would wrongly exclude a large number of mutation modes.
 *   So this is instead left to the server owner to configure with a cvar (toggle as needed in cfg):
 *     All_round_auto_faction_enable  1 = enabled (default)  0 = disabled
 *
 * When disabled, the following flows do not run and player teams are left to the game itself:
 *   1) Automatically set a joining player's team to 1 (prevents the game from auto-assigning a team)
 *   2) Returning-player handling phase (no returning-player marking, no waiting/restoration; the
 *      player table capture in the OnSavingEntities/changelevel phases still runs, but handling is not started on the next map)
 *   3) New player handling module (automatic team assignment)
 */
bool IsAutoFactionAllowed()
{
    return (g_iCvars[Cvar_AutoFactionEnable] != 0);
}

// ============================================================================
// Returning-player handling module — phase state machine
//
// Phase rules:
//   1) OnMapStart reads the persisted records and starts the phase; OnClientAuthorized identifies and marks "returning players",
//      during the phase, the new player handling module is disabled and sm commands and go_away_from_keyboard are blocked
//   2) After the map starts, check every second whether all "returning players" carry the "returning player processed" tag,
//      for at most All_round_old_process_check_time seconds (default 120)
//   3) All complete or the limit reached → immediately "end returning-player handling"
//   4) Returning players have joined and later all left (present==0 and seen==true) → end immediately;
//      if no returning player has joined at server start, keep waiting until someone joins or the limit is reached
//   5) Ending returning-player handling = re-enable sm commands and go_away_from_keyboard
// ============================================================================

/** Whether the returning-player handling phase is still in progress (the new player handling module is disabled during this period) */
bool IsOldPhaseActive()
{
    return g_iOldPhaseState != OLD_PHASE_OFF;
}

/**
 * Whether the restrictions of the returning-player handling phase are still active.
 *
 * Once calm_time is reached:
 *   - the returning-player handling phase itself can keep waiting for remaining returning players;
 *   - but commands are no longer blocked, and team changes, idling, and leaving the safe area are no longer forbidden.
 */
bool IsOldPhaseRestrictionActive()
{
    return g_iOldPhaseState != OLD_PHASE_OFF && !g_bOldPhaseCalm;
}

/**
 * Attempts to fill survivor Bots via SpawnCheck when the map starts with no survivors.
 *
 * Runs at most once per map during the "startup" window (g_bStartupBotsHandled);
 * called from player_connect_full (covering a first player entering spectator/infected/survivor)
 * and before the initial spectator view is set; this ensures survivor Bots are created even if
 * the first player directly enters infected with no initial spectator flow.
 *
 * [Highest priority] Never call SpawnCheck during a level transition:
 *   - IsDirectorInTransition(): the engine is in m_isTransitioning / m_isTransitionPause;
 *   - PrepRestoreBots(): the engine is restoring the previous map's Bots from transition info;
 *   - g_bMapTransition: a map change is in progress;
 * If any is true, abort this trigger (do not consume g_bStartupBotsHandled; later call sites may safely retry
 * after the transition/returning-player phase is over if there are still no survivors).
 *
 * Bot filling for the returning-player phase is handled by FinishOldPhase → Timer_UnlockSpawnCheck;
 * this function also skips that phase to avoid creating Bots before the engine/returning players restore.
 */
public void TryBootstrapStartupSurvivorBots(int client, const char[] reason)
{
    if (g_bStartupBotsHandled)
        return;
    if (client < 1 || client > MaxClients || !IsClientInGame(client) || IsFakeClient(client))
        return;
    if (g_bClientDisconnecting[client])
        return;

    // When the automatic team handling master switch is off, leave everything to the game itself
    if (!IsAutoFactionAllowed())
        return;

    // Highest priority: never call SpawnCheck during a level transition / engine Bot restoration
    bool inTransition = IsDirectorInTransition();
    bool prepRestore  = PrepRestoreBots();
    if (g_bMapTransition || inTransition || prepRestore)
    {
        DebugLog("[StartupBots] skipped: level transition / engine restoring previous-map Bots (client=%d reason=%s mapTransition=%d inTransition=%d prepRestore=%d)",
                 client, reason, g_bMapTransition, inTransition, prepRestore);
        return;
    }

    // Returning-player phase and its 1-second post-phase lock: FinishOldPhase handles Bot filling via its own SpawnCheck
    if (IsOldPhaseActive() || g_bSpawnCheckLocked)
    {
        DebugLog("[StartupBots] skipped: returning-player phase / unlock delay in progress (client=%d reason=%s oldPhase=%d locked=%d)",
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

    // A human or Bot survivor already exists: no startup fill needed; do not trigger again for this map
    if (GetTeamPlayers(TEAM_SURVIVOR, true) > 0)
    {
        g_bStartupBotsHandled = true;
        return;
    }

    g_bStartupBotsHandled = true;
    DebugLog("[StartupBots] map starts with no survivors: SpawnCheck bootstrap triggered by %s (client=%d target=%d)",
             reason, client, target);
    SpawnCheck();
}

/**
 * Lift the restrictions in effect during returning-player faction restoration (enter calm state).
 * Call sites:
 *   1) calm_time reached (EnterOldPhaseCalm)
 *   2) survivors have truly left the safe area (engine state confirmed / start has no safe area)
 * Both unlock team changes, idle, sm commands and leaving the safe area, and release deferred new players.
 * Placeholder Bots are NOT cleared here and the handling phase is NOT ended;
 * placeholder Bot cleanup is still performed by FinishOldPhase at check_time as usual.
 */
void LiftOldPhaseRestrictions(const char[] reason)
{
    if (g_iOldPhaseState == OLD_PHASE_OFF || g_bOldPhaseCalm)
        return;

    g_bOldPhaseCalm     = true;
    g_bCommandsDisabled = false;

    DebugLog("[OldPhase] %s: released team change, idle, sm command and safe-area leaving restrictions (still waiting for remaining returning players, check limit=%d seconds)",
             reason, g_iCvars[Cvar_OldProcessCheckTime]);
    PrintToServer("[All_round_team_manager] %s: returning-player handling restrictions released (still waiting for remaining returning players, check limit=%d seconds)",
                  reason, g_iCvars[Cvar_OldProcessCheckTime]);

    ReleaseDeferredAssignments();
}

void EnterOldPhaseCalm()
{
    if (g_iOldPhaseState == OLD_PHASE_OFF || g_bOldPhaseCalm)
        return;

    char reason[96];
    FormatEx(reason, sizeof reason, "calm_time=%d seconds reached", g_iCvars[Cvar_OldProcessCalmTime]);
    LiftOldPhaseRestrictions(reason);
}

/**
 * Release new players who joined during the returning-player handling phase and had their assignment deferred.
 * Called once when calm_time is reached, once when survivors leave the safe area, and once by FinishOldPhase; repeated calls are safe.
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
            DebugLog("[OldPhase] client=%d deferred assignment ended, but it is no longer a spectator (team=%d), skipping",
                     i, GetClientTeam(i));
            continue;
        }

        if (!IsAutoFactionAllowed())
        {
            DebugLog("[OldPhase] client=%d deferred assignment ended, but automatic faction handling is disabled; staying spectator", i);
            continue;
        }

        if (g_iCvars[Cvar_AutoFaction] > 0)
        {
            CreateTimer(1.0, Timer_AutoAssignFaction, GetClientUserId(i), TIMER_FLAG_NO_MAPCHANGE);
            DebugLog("[OldPhase] client=%d deferred assignment ended, scheduling automatic team assignment", i);
        }
        else
        {
            CreateTimer(3.0, Timer_DelayedSpectatorHint, GetClientUserId(i), TIMER_FLAG_NO_MAPCHANGE);
            DebugLog("[OldPhase] client=%d deferred assignment ended, strategy=0, staying spectator", i);
        }
    }
}

/**
 * Fully restore a single player's "returning player handling state" so they become a normal player again
 * (the new player handling module takes over afterwards)
 *
 * Used in two places:
 *   1) In FinishOldPhase, for returning players "still incomplete past the limit"
 *   2) When a slot needs to be reset (called by ResetClientState)
 *
 * Note: TAG_OLD_PROCESSED is not cleared here — already processed players must not be re-assigned,
 *       the caller is responsible for filtering with HasTag.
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

    // Stop the Bot search for this returning player (per-frame state, read by OnGameFrame)
    g_bOldSearching[client]     = false;
}

/**
 * Unbind the transition placeholder SurvivorBot bound to the given client (unbind only, do not remove the entity).
 *
 * Used in OnEndChangeLevel Pre: when the returning player phase has ended and the player has lost returning player status,
 * its placeholder Bot binding must be released before the engine's TakeOverBot; otherwise TakeOverBot first moves
 * the Bot to spectator, triggering SurvivorBot::OnTeamChanged's kickid, and then the plugin blocks the human back to
 * spectator, so the placeholder Bot is lost for nothing.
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
            LogError("[OldPhase] [%s] client=%d: SurvivorBot::ResetHumanSpectator unavailable, Bot=%d fell back to property write (proxy entity may linger)",
                     reason, client, i);
        }

        released++;
        DebugLog("[OldPhase] [%s] client=%d uid=%d: released the spectator binding of placeholder Bot=%d (entity, equipment and identity kept, no RemoveEntity)",
                 reason, client, userid, i);
    }

    return released;
}

/**
 * CTerrorPlayer::OnEndChangeLevel Pre:
 * Chapter end transition restore entry. When the returning player phase has ended and this player has lost returning player status
 * (timed out / gave up waiting), release its placeholder Bot binding before the engine's TakeOverBot and clear g_bBlockedOnce,
 * so that the engine's fallback ChangeTeam(2) is still blocked into spectator by the "timeout -> new player strategy" path.
 * Normal returning players (g_bIsOldPlayer=true) are left alone and keep the binding for the engine's normal TakeOverBot replacement.
 */
MRESReturn DD_CTerrorPlayer_OnEndChangeLevel_Pre(int pThis, DHookReturn hReturn)
{
    int client = pThis;
    if (client < 1 || client > MaxClients || !IsClientInGame(client) || IsFakeClient(client))
        return MRES_Ignored;

    // Automatic faction handling is disabled, or the returning player phase never ran on this map: do not interfere with the engine's transition restore
    if (!IsAutoFactionAllowed() || !g_bOldPhaseDone)
        return MRES_Ignored;

    // Still a returning player: keep the placeholder binding, let the engine's normal TakeOverBot let the human take over the placeholder Bot
    if (g_bIsOldPlayer[client])
        return MRES_Ignored;

    bool hadBlocked = g_bBlockedOnce[client];
    g_bBlockedOnce[client] = false;

    int released = ReleasePlaceholderBotsBoundToClient(client, "OnEndChangeLevel Pre");
    DebugLog("[OldPhase] client=%d returning player phase has ended and returning player status is lost (timeout/gave up waiting): released placeholder bindings before OnEndChangeLevel restore=%d, blocked=%d->0 (Bot entities kept; the later ChangeTeam is still blocked to spectator by the new player strategy)",
             client, released, hadBlocked ? 1 : 0);
    return MRES_Ignored;
}

/**
 * When the returning player phase ends, run ahead of time the engine's binding release for transition placeholder Bots
 * whose owner "timed out without connecting":
 *   RemoveTransitioningPlayerRecord(userID) + SurvivorBot::ResetHumanSpectator.
 * Here the m_humanSpectatorUserID binding is released early for placeholder Bots whose userID is no longer on the server.
 * ★ Unbind only, do not remove the Bot entity: the placeholder Bot still carries the previous chapter's equipment and identity, so it is a survivor
 *   entity; a direct RemoveEntity would delete a survivor and their supplies. Once unbound it stays on the field as a normal
 *   AI survivor and is handled by the normal Bot management flow.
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

        // The player has already joined: keep the binding and leave it to the normal flow
        if (GetClientOfUserId(userid) != 0)
            continue;

        if (g_hSDK_SurvivorBot_ResetHumanSpectator != null)
            SDKCall(g_hSDK_SurvivorBot_ResetHumanSpectator, i);
        else
            SetEntProp(i, Prop_Send, "m_humanSpectatorUserID", 0);

        released++;
        // Unbind the spectator binding only, do not remove the Bot: the placeholder Bot is a survivor entity carrying the previous chapter's equipment/identity,
        // so even if its owner is temporarily offline it must not be deleted as an "extra Bot". Once unbound it stays on the field as a normal
        // AI survivor and is managed by the normal SpawnCheck/engine flow later.
        DebugLog("[OldPhase] releasing the spectator binding of offline player's placeholder Bot=%d (userID=%d is no longer on the server; entity, equipment and identity kept, no RemoveEntity)",
                 i, userid);
    }

    if (released > 0)
        DebugLog("[OldPhase] Released spectator bindings of %d offline/timed-out transition placeholder Bots in total (all entities kept)", released);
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
        DebugLog("[OldPhase] Removed %d leftover info_transitioning_player placeholder entities", removed);
}

void FinishOldPhase()
{
    if (g_iOldPhaseState == OLD_PHASE_OFF)
        return;

    g_iOldPhaseState = OLD_PHASE_OFF;
    g_bOldPhaseCalm  = false;

    // ★ Clear the transition placeholder entities kept for "returning players that have not finished connecting".
    //   The engine's CTransitioningPlayer (info_transitioning_player) Init calls
    //   SetSolid(SOLID_NONE), so it is not a survivor entity; leftover entities interfere with observer target selection
    //   and their own timeout cleanup is slow.
    //   Once returning player handling ends these transition placeholders are useless and can simply be removed.
    //   Note: what is removed here is info_transitioning_player, not the SurvivorBot placeholder Bot;
    //   the latter carries the previous chapter's equipment/identity and must keep its entity — only its spectator binding may be released.
    RemoveLeftoverTransitioningPlayerEntities();
    ReleaseLeftoverTransitioningBots();

    // Returning players' spectator state is maintained by the engine's transition logic; late/timed-out returning players take the new-player path later in this function,
    // and their initial spectator view is handled by the one-shot initial spectator view flow (BeginInitialSpectatorView).

    // Returning player handling for this map ends here: players that finish auth/join after this point are never treated as returning players
    // (see OnClientAuthorized) and are handed straight to the new player handling module.
    g_bOldPhaseDone  = true;

    // Only null out the handle, do not delete: this function is called from inside the Timer_OldPhaseCheck callback,
    // and destroying a TIMER_REPEAT timer inside its own callback makes SourceMod touch the destroyed handle again
    // in the OnTimerEnd phase, reporting "Invalid timer handle ... during timer end".
    g_hOldPhaseTimer = null;

    // First wrap up players that are still searching as "give up assignment", showing the black-background hint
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
        DebugLog("[OldPhase] client=%d restoration phase ended, giving up Bot search", i);
        FinishOldPlayer(i, TEAM_SPECTATOR);
    }

    // Clear all in-progress search state (driven per frame by OnGameFrame; it will not stop by itself)
    for (int i = 1; i <= MaxClients; i++)
    {
        g_bOldSearching[i]     = false;
        g_bOldPlayerPending[i] = false;
    }

    // ========================================================================
    // Clear the returning player tag of every returning player that lacks the "returning player handling complete" tag
    //
    // These are the players still unhandled when the limit expired, typically because their connection is extremely slow:
    // they have not joined yet, so the handling flow naturally had no way to act. They should no longer be regarded as returning players,
    // but rather [handed back to the new player handling module] for normal assignment via All_round_automatic_faction.
    //
    // Note: clearing g_bIsOldPlayer alone is not enough here — the leftover intermediate handling state must be restored as well,
    // otherwise they would still carry traces such as pending / search state that skew the new player flow's decisions.
    // ========================================================================
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientConnected(i) || !g_bIsOldPlayer[i] || HasTag(i, TAG_OLD_PROCESSED))
            continue;
        if (g_bClientDisconnecting[i])
            continue;

        bool wasInGame    = IsClientInGame(i);
        int  recordedTeam = g_iOldRecordedTeam[i];

        DebugLog("[OldPhase] client=%d still incomplete past the handling limit; clearing its returning player tag and handing it to the new player handling module",
                 i);

        ResetOldPlayerState(i);

        // A returning player who joined but timed out before completion: do not leave them on TEAM_UNASSIGNED(0) —
        // the engine's CDirector::UpdateNewPlayers/JoinNewPlayer treats them as a "new player" and puts them
        // on the survivor team by itself, bypassing the plugin's assignment strategy based on All_round_automatic_faction.
        // Only the starting point of the new-player path is completed here: make sure they are on spectator team 1 and schedule the hint/auto-assignment per strategy.
        // ★ Do not touch any Bot binding, and do not remove/re-create placeholder Bots.
        if (!wasInGame)
            continue;

        if (GetClientTeam(i) == TEAM_UNASSIGNED)
        {
            g_bAutoTeamChange[i] = true;
            ChangeClientTeam(i, TEAM_SPECTATOR);
            g_bAutoTeamChange[i] = false;
            DebugLog("[OldPhase] client=%d returning player handling timed out, switching to the new-player path: team 0 was set to spectator (recorded team=%d)",
                     i, recordedTeam);
        }

        if (GetClientTeam(i) != TEAM_SPECTATOR)
            continue;
        if (!IsAutoFactionAllowed())
            continue;
        // Still bound to a Bot (old placeholder/idle) or already has a locked pending Bot: do not schedule anything extra, to avoid disturbing existing relations
        if (GetBotOfIdlePlayer(i) != 0 || g_iPendingBot[i] != 0)
            continue;
        if (HasTag(i, TAG_ASSIGNED))
            continue;

        if (g_iCvars[Cvar_AutoFaction] > 0)
        {
            CreateTimer(1.0, Timer_AutoAssignFaction, GetClientUserId(i), TIMER_FLAG_NO_MAPCHANGE);
            DebugLog("[OldPhase] client=%d returning player handling timed out, switching to the new-player path: automatic assignment scheduled (strategy=%d, in 1 second, recorded team=%d)",
                     i, g_iCvars[Cvar_AutoFaction], recordedTeam);
        }
        else
        {
            CreateTimer(3.0, Timer_DelayedSpectatorHint, GetClientUserId(i), TIMER_FLAG_NO_MAPCHANGE);
            DebugLog("[OldPhase] client=%d returning player handling timed out, switching to the new-player path: strategy=0, staying spectator and scheduling the hint (recorded team=%d)",
                     i, recordedTeam);
        }
    }

    // Re-enable sm commands and go_away_from_keyboard
    g_bCommandsDisabled = false;

    // ========================================================================
    // [Critical] Release the spectator binding of "idle intermediate state" Bots on the field
    //
    // The restoration phase ends here. If the intermediate-state Bot the engine kept for each returning player still carries
    // m_humanSpectatorUserID, then once a later flow (the new player handling module) runs ChangeClientTeam on that late player,
    // this Bot vanishes outright and the player can never get their character and equipment back.
    //
    // After clearing it to a free Bot: the Bot stays on the field and its equipment remains,
    // so the player can take it over normally whether they come in as a "returning player" or a "new player".
    //
    // This must be placed before RemoveOfflineOldPlayers: the record table may still hold their record at this moment,
    // whereas the release action itself does not depend on records — it just turns "the Bot reserved for him" into "publicly available".
    // ========================================================================
    ReleaseIdleSpectatorBots();

    // Clean up offline players' records, then clear the record table (no longer needed for this map)
    RemoveOfflineOldPlayers();
    if (g_hOldPlayerTeams != null)
        g_hOldPlayerTeams.Clear();

    DebugLog("[OldPhase] returning player handling ended; sm commands and go_away_from_keyboard re-enabled (%d seconds checked in total, %d returning players)",
             g_iOldPhaseTicks, g_iOldPlayerTotal);

    // Wrap-up: first release new players who joined during the handling phase with deferred assignment, then unlock SpawnCheck after a 1-second delay.
    // Deferred new players carry g_bDeferAssign on join and their ChangeTeam(0) was rewritten to spectator by the hook;
    // they are scheduled for assignment once calm_time is reached or the handling phase ends.
    // g_iOldPhaseState was already reset above, so after the unlock SpawnCheck sees the final "handling ended" state.
    ReleaseDeferredAssignments();

    // Transition phase ended: unlock SpawnCheck after a 1-second delay, so Bots are not topped up before engine cleanup finishes.
    g_bSpawnCheckLocked = true;
    delete g_hSpawnCheckUnlockTimer;
    g_hSpawnCheckUnlockTimer = CreateTimer(1.0, Timer_UnlockSpawnCheck, _, TIMER_FLAG_NO_MAPCHANGE);

    DebugLog("[OldPhase] returning player phase ended; SpawnCheck unlock delayed by 1 second");
}

/**
 * The 1-second SpawnCheck unlock delay has ended: re-enable SpawnCheck and top up Bots immediately
 */
public Action Timer_UnlockSpawnCheck(Handle timer)
{
    g_hSpawnCheckUnlockTimer = null;
    g_bSpawnCheckLocked      = false;

    if (g_bPluginShuttingDown)
        return Plugin_Stop;

    DebugLog("[SpawnCheck] 1-second unlock delay finished; SpawnCheck allowed again");
    SpawnCheck();
    return Plugin_Stop;
}

/**
 * Returning player handling phase: per-second check timer
 *   All carry the "returning player handling complete" tag → end returning player handling immediately
 *   Reaches the Cvar_OldProcessCheckTime limit → end returning player handling immediately
 *   Returning player count is 0 and some player has been here already → end returning player handling immediately
 *   After it ends, SpawnCheck is unlocked by FinishOldPhase after a 1-second delay
 */
public Action Timer_OldPhaseCheck(Handle timer)
{
    if (g_bPluginShuttingDown)
    {
        g_hOldPhaseTimer = null;
        return Plugin_Stop;
    }

    // This timer is no longer the current valid instance → exit immediately without changing any state
    if (g_hOldPhaseTimer == null)
        return Plugin_Stop;

    if (g_iOldPhaseState == OLD_PHASE_OFF)
    {
        g_hOldPhaseTimer = null;
        return Plugin_Stop;
    }

    // ---- Waiting phase ----
    int remaining = CountOldPlayers(false);
    int present   = CountOldPlayers(true);

    // Server-start determination: not a single returning player has joined on this map yet (the record table has names, but the people have not arrived).
    // At this point the handling phase **must not** end, otherwise returning players would have no handling module available as soon as they join.
    // "Finish immediately when the returning player count is 0" only applies to the case where someone has been here and then everyone left
    // (here present == 0 and g_bOldPhaseSeen == true); when no one has joined at server start, the phase must not end early.
    if (present > 0)
        g_bOldPhaseSeen = true;

    // Only start the returning player restoration countdown after at least one player has fully connected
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
        DebugLog("[OldPhase] A player has fully connected; starting the returning player restoration countdown");
    }

    g_iOldPhaseTicks++;

    // calm_time: release the restrictions first; the returning-player handling phase keeps waiting until check_time.
    if (!g_bOldPhaseCalm && g_iOldPhaseTicks >= g_iCvars[Cvar_OldProcessCalmTime])
        EnterOldPhaseCalm();

    // ========================================================================
    // [Ordering requirement] The limit check must come before "has any returning player joined":
    //   if the g_bOldPhaseSeen early return blocks it first, the path "the record table has returning players, but none of them came back"
    //   would wait forever: g_bCommandsDisabled stays true forever → all sm commands disabled,
    //   go_away_from_keyboard disabled, new players not assigned, Bots not topped up.
    //   All_round_old_process_check_time means exactly "how many seconds returning player faction restoration lasts at most"
    //   (default 120 seconds); at this point present == 0 and g_bOldPhaseSeen is still false,
    //   so the limit must be checked before the early return.
    // ========================================================================
    if (g_iOldPhaseTicks >= g_iCvars[Cvar_OldProcessCheckTime])
    {
        // ★ Reached the All_round_old_process_check_time limit → finish immediately.
        DebugLog("[OldPhase] Reached the check limit of %d seconds (%s, %d in the record table, still %d incomplete); ending returning player handling immediately",
                 g_iCvars[Cvar_OldProcessCheckTime],
                 g_bOldPhaseSeen ? "returning players have joined" : "no returning player has joined",
                 g_iOldPlayerTotal, remaining);

        FinishOldPhase();
        return Plugin_Stop;
    }

    if (!g_bOldPhaseSeen)
    {
        if (g_iOldPhaseTicks == 1)
            DebugLog("[OldPhase] Waiting for returning players to join (%d in the record table, check limit %d seconds)",
                     g_iOldPlayerTotal, g_iCvars[Cvar_OldProcessCheckTime]);
        return Plugin_Continue;
    }

    // ---- Fallback: returning players still in pending (no ChangeTeam(0) received, or at chapter end waiting for the engine to restore the recorded team) ----
    //
    // The normal path is the ChangeTeam(0) hook / OnClientPutInServer schedule → HandleOldPlayerRole.
    // If the engine does not call ChangeTeam, or the chapter end scenario has not restored the recorded team yet, HandleOldPlayerRole keeps/restores
    // g_bOldPlayerPending=true; each round here waits at least 2 seconds before retrying, until done or the phase reaches the limit.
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
            DebugLog("[OldPhase] client=%d check timer retrying handling (waited %d seconds this round; at chapter end this means waiting for the engine to restore the recorded team)",
                     i, g_iOldPendingTicks[i]);
            g_bOldPlayerPending[i] = false;
            HandleOldPlayerRole(i, GetClientTeam(i));
        }
    }

    if (present == 0)
    {
        // The number of "returning players" is 0 at this check → finish immediately
        DebugLog("[OldPhase] No returning players are on the field at check (%d seconds); ending returning player handling immediately", g_iOldPhaseTicks);
        FinishOldPhase();
        return Plugin_Stop;
    }

    if (remaining == 0)
    {
        // All carry the "returning player handling complete" tag → finish immediately
        DebugLog("[OldPhase] All %d returning players have been handled; ending returning player handling immediately", present);
        FinishOldPhase();
        return Plugin_Stop;
    }

    return Plugin_Continue;
}

// ============================================================================
// Returning player handling module — single player
//
// The scenario is distinguished by IsCampaignScenario():
//   [Chapter end] The engine puts players back in place from the previous chapter's transition info (survivors/idlers get back their own
//          character and Bot). The plugin NEVER changes teams itself; it only verifies the result and then adds "auto idle"
//          and similar steps the engine will not do.
//   [Map change] Equivalent to joining the server anew; the engine restores nothing and the team is decided entirely by the plugin.
//
// Handling action table:
//   ┌──────────┬──────────────────────────────┬──────────────────────────────┐
//   │ Recorded │ Chapter end (engine restore) │ Map change (spec → rebuild)  │
//   ├──────────┼──────────────────────────────┼──────────────────────────────┤
//   │ Survivor │ Team==2 → done (keeps role); │ Team=1 → SpawnCheck → find   │
//   │          │ else wait for restore or the │ a free Bot every frame; then │
//   │          │ time limit.                  │ attach → [auto takeover]     │
//   │ Idler    │ No team control; in place →  │ Team=1 → SpawnCheck → find   │
//   │          │ auto idle; otherwise idle on │ a free Bot every frame; then │
//   │          │ first survivor entry.        │ attach ([no auto takeover])  │
//   │ Spec     │ Team==1 → done               │ Team=1 → done                │
//   │ Infected │ Team==3 → done               │ Team=3 → done                │
//   └──────────┴──────────────────────────────┴──────────────────────────────┘
//
// The survivor/idler search runs until the returning player restoration phase ends:
//   if no free Bot has been found by then → stay spectator and show the "NoFreeBotSpectator" hint.
// ============================================================================

/**
 * Returning player handling entry: can be triggered by the ChangeTeam(0) hook (the engine sets the player to "unassigned"),
 * scheduled directly from OnClientPutInServer, or retried by the pending fallback loop in Timer_OldPhaseCheck
 *
 * In the chapter end scenario it first checks whether "the engine has already restored the player to the recorded team";
 * if not restored, it stays pending and exits, and the fallback loop in Timer_OldPhaseCheck retries later.
 *
 * @param actualTeam Live team at the moment of handling (used for logging only)
 */
void HandleOldPlayerRole(int client, int actualTeam)
{
    if (!client || !IsClientInGame(client) || IsFakeClient(client))
        return;

    // Master feature switch off → the returning player handling module does not work at all
    // (Belt and braces: under normal conditions g_bIsOldPlayer is not set either)
    if (!IsAutoFactionAllowed())
        return;

    if (HasTag(client, TAG_OLD_PROCESSED))
        return;

    // A handling flow is already running for this slot; do not start another one
    if (g_bOldSearching[client])
        return;

    // The returning-player handling phase was force-ended after exceeding the limit → just mark done, no more intervention
    if (!IsOldPhaseActive())
    {
        SetTag(client, TAG_OLD_PROCESSED);
        g_bBlockedOnce[client]      = true;
        g_bOldPlayerPending[client] = false;
        DebugLog("[OldPhase] client=%d handling phase already ended, marking the returning player as done directly", client);
        return;
    }

    g_bOldPlayerPending[client] = false;
    g_iOldPendingTicks[client]  = 0;

    int  recordedTeam           = g_iOldRecordedTeam[client];
    bool isCampaign             = IsCampaignScenario();
    int  teamNow                = GetClientTeam(client);

    DebugLog("[OldPhase] client=%d starting handling: recorded team=%d scenario=%s live team=%d check state=%d",
             client, recordedTeam, isCampaign ? "chapter end" : "map change", actualTeam, g_iOldPhaseState);

    // Auto-assignment has already been blocked once; from now on do not let the engine take this returning player away
    g_bBlockedOnce[client] = true;

    // ========================================================================
    // [Chapter end scenario] Do not actively change teams; only verify the engine's restore result
    //
    // At chapter end the engine puts players back in place from the previous chapter's transition info (survivors get their own character back,
    // idlers get their own Bot back). As soon as the plugin changes teams ahead of the engine, it will:
    //   - Push a player who is already on the survivor team down to spectator → the engine then assigns him a new character as a "new joiner"
    //     (symptom: the player becomes a different survivor character)
    //   - Break the idler's Bot relationship
    //
    // So in the chapter end scenario only one thing is done here:
    //   team == recorded team → continue handling for that team (survivor finishes at once / idler auto-idles...)
    //   team != recorded team → stay pending and exit; the fallback loop in Timer_OldPhaseCheck retries later
    //                     (if it never restores, wait out the All_round_old_process_check_time limit)
    //
    // The map change scenario is unaffected: the player was pushed to spectator by the hook anyway, and the plugin does all the restoring.
    // ========================================================================
    if (isCampaign)
    {
        // Chapter end · idlers do not take part in the "team verification": their goal is "survivor team + attached to their own Bot",
        // and during the engine restore the team value may be 0/1/2 on any given tick, so "equals recorded team" cannot decide it.
        // Here it goes straight to the TEAM_IDLE branch (which decides for itself whether the player is already in place).
        if (recordedTeam != TEAM_IDLE && teamNow != recordedTeam)
        {
            // Stay pending so the fallback loop in Timer_OldPhaseCheck retries later;
            // if we just exit here with pending=false and the engine never restores him later, this player would never be checked again.
            g_bOldPlayerPending[client] = true;
            DebugLog("[OldPhase] client=%d chapter end: the engine has not restored him to the recorded team yet (current=%d recorded=%d); not intervening, waiting for the check timer to retry",
                     client, teamNow, recordedTeam);
            return;
        }

        // Team already in place → go straight to the dispatch below (no more pushing to spectator)
        HandleOldPlayerByRecordedTeam(client, recordedTeam, isCampaign);
        return;
    }
    // ========================================================================
    // [Map change scenario] Common first step: clear the team to spectator, then let the plugin decide the final team.
    // This way the handling for "survivor/infected" can be written identically, with no need to tell the original team apart,
    // and it also keeps the engine from putting the player on the survivor team by itself in the meantime.
    // (The incoming ChangeTeam(0) has already been changed to 1 by the hook; this is only a fallback confirmation.)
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
 * Run the returning player restore actions for the "team recorded in the previous chapter"
 *
 * [Chapter end precondition] When the recorded team is not TEAM_IDLE, the caller has already confirmed that the player's current team == recorded team;
 *   the TEAM_IDLE case is the exception: the current team is not required to equal 4, and the TEAM_IDLE branch decides the restore state itself.
 *   This function does not actively correct the team (see the notes on HandleOldPlayerRole).
 * [Map change precondition] The caller has already pushed the player to spectator.
 *
 * @param client       Target player
 * @param recordedTeam Team recorded in the previous chapter (1/2/3/4)
 * @param isCampaign   true=chapter end, false=map change
 */
void HandleOldPlayerByRecordedTeam(int client, int recordedTeam, bool isCampaign)
{
    switch (recordedTeam)
    {
        case TEAM_SURVIVOR:
        {
            // [Do not proactively create Bots during the returning-player handling phase at chapter end]
            //
            // At chapter end the engine restores each returning player's own Bot by itself from the previous chapter's transition info.
            // If the plugin creates one ahead of the engine, the engine still creates another batch from its own transition data,
            // so the survivor count busts the limit (measured: the plugin tops it up to 3, and after the engine restore it becomes 5,
            // above the limit of 4), and they are then cleared out by the kick loop in SpawnCheck —
            // the symptom is "a Bot appears out of nowhere and is deleted by the plugin right after".
            //
            // EnsureFreeSurvivorBot now decides this uniformly:
            //   - PrepRestoreBots() (the engine is restoring transition Bots);
            //   - IsCampaignScenario() && g_iOldPhaseState != OLD_PHASE_OFF (returning-player handling phase at chapter end).
            // Call sites no longer skip creation permanently by scenario: sm_join / new-player assignment after handling ends can still top up.
            //
            // Map change scenario: the engine restores nothing and the team is decided entirely by the plugin, so SpawnCheck is needed to top up.
            if (!isCampaign)
                SpawnCheck();

            if (isCampaign && GetClientTeam(client) == TEAM_SURVIVOR)
            {
                // Chapter end: the player comes in with his character and is usually already a survivor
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
                // Chapter end · idler: do not control the team; leave it to the native engine
                //
                // The engine restores him as an "idler" from the previous chapter's transition info (survivor team +
                // attached to his own Bot). As soon as the plugin steps in and changes the team, that restore gets messed up,
                // so his team is left alone here and only the "auto idle" step is handled.
                //
                // [Key] The engine may restore earlier than this function runs:
                //   the logs show owner 0 -> 2 and only then does the plugin start handling (because at the 0 -> 2 event
                //   g_iOldMode was not set yet, so the Event_PlayerTeam tick could not catch it).
                //   So the "is currently on the survivor team" check must be repeated here,
                //   otherwise auto idle is missed (symptom: the player joins the survivor team and stays a survivor).
                //
                // The two paths are complementary; whichever comes first counts:
                //   ① he is already on the survivor team when this function runs → auto idle immediately
                //   ② he is not in yet (the engine restores him later) → set OLD_MODE_IDLE,
                //      and auto idle the moment Event_PlayerTeam first sees non-survivor → survivor
                //
                // If he never joins the survivor team it does not get stuck either: this entry is marked done,
                // and the whole handling phase ends at the All_round_old_process_check_time limit.
                // ============================================================
                bool alreadySurvivor = (GetClientTeam(client) == TEAM_SURVIVOR);

                // Finish handling and tag the player first; if the player is not back on the survivor team yet, FinishOldPlayer
                // clears g_iOldMode to NONE, so OLD_MODE_IDLE must be set after it for Event_PlayerTeam to consume.
                FinishOldPlayer(client, TEAM_IDLE);

                if (alreadySurvivor)
                {
                    DebugLog("[OldPhase] client=%d chapter end · idler: the engine already restored him to the survivor team, the plugin auto-idles him immediately",
                             client);
                    ForceGoAwayFromKeyboard(client);
                }
                else
                {
                    g_iOldMode[client] = OLD_MODE_IDLE;
                    DebugLog("[OldPhase] client=%d chapter end · idler: not controlling his team, waiting for the engine to restore; the plugin auto-idles him on first entry to the survivor team (Event_PlayerTeam)",
                             client);
                }
                return;
            }

            // Map change: SpawnCheck first, then search for a free Bot to attach every frame (no auto takeover; runs until the restoration phase ends)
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
            // Not found in the record table (plugin reload, etc.) → do not intervene, just mark done to keep the whole phase from getting stuck
            FinishOldPlayer(client, TEAM_SPECTATOR);
            return;
        }
    }
}

/**
 * Start the returning player handling flow that searches for a free Bot (advanced every frame, runs until the restoration phase ends)
 * @param mode OLD_MODE_SURVIVOR (attach immediately and auto-takeover when found)
 *             OLD_MODE_IDLE (attach immediately when found, no auto-takeover)
 */
void StartOldPlayerBotSearch(int client, int mode)
{
    if (!client || !IsClientInGame(client) || IsFakeClient(client))
        return;

    g_iOldMode[client]     = mode;
    g_iPendingBot[client]  = 0;

    DebugLog("[OldPhase] client=%d starting free Bot search (mode=%s, runs until the restoration phase ends)",
             client, mode == OLD_MODE_SURVIVOR ? "survivor-auto takeover" : "idler-no auto takeover");

    // Search once right away; if not found, hand it to OnGameFrame for per-frame advancement
    if (TryOldPlayerBotSearch(client))
        return;

    // Per-frame driving: just set the flag; OnGameFrame → OldPlayerSearchStep advances it
    g_bOldSearching[client] = true;
}

/**
 * Returning player handling: per-frame advance of the free Bot search (called from OnGameFrame)
 * Takeover is delayed by ≤1 frame.
 */
void OldPlayerSearchStep(int client)
{
    if (!g_bOldSearching[client])
        return;

    if (TryOldPlayerBotSearch(client))
        g_bOldSearching[client] = false;
}

/**
 * Try to find a free survivor Bot and attach the returning player to it
 * @return true=handling is finished this time (found and attached, or already completed by another path); false=keep searching/waiting
 */
bool TryOldPlayerBotSearch(int client)
{
    if (HasTag(client, TAG_OLD_PROCESSED))
        return true;

    // ---- This tick performs the Bot locked in the previous tick (landing of the deferred attach) ----
    if (g_iPendingBot[client] != 0)
    {
        int bot               = g_iPendingBot[client];
        g_iPendingBot[client] = 0;

        if (IsFreeSurvivorBot(bot))
        {
            AttachOldPlayerToBot(client, bot);
            return true;
        }
        // Bot became invalid in the meantime → fall back to the normal search
    }

    int bot = FindFreeSurvivorBot();
    if (!bot)
    {
        // No free Bot on the field:
        //   - Map change scenario: EnsureFreeSurvivorBot actively tops one up (this is allowed);
        //   - Chapter end · returning-player handling phase: EnsureFreeSurvivorBot skips creation internally
        //     (waiting for the engine to restore from the previous chapter's transition info); only new-player assignment / sm_join
        //     after handling ends is allowed to top up.
        //   SpawnCheck is no longer called here, so the handling phase does not fill several Bots at once.
        int ensureResult = EnsureFreeSurvivorBot(client);
        bot              = FindFreeSurvivorBot();

        if (!bot)
        {
            // The returning player search runs until the whole restoration phase ends and is stopped uniformly by the phase wrap-up / check_time limit.
            return false;
        }

        // A freshly created Bot needs one tick for the engine/client to sync
        if (ensureResult == BOT_ENSURE_SPAWNED)
        {
            g_iPendingBot[client] = bot;
            DebugLog("[OldPhase] client=%d created and locked free Bot=%d, attaching next tick", client, bot);
            return false;
        }
    }

    // The engine first puts a freshly joined player on team 0 (unassigned), where the attach does not take effect → set him to spectator first, attach next tick
    if (GetClientTeam(client) == 0)
    {
        g_iPendingBot[client]     = bot;

        g_bAutoTeamChange[client] = true;
        ChangeClientTeam(client, TEAM_SPECTATOR);
        g_bAutoTeamChange[client] = false;

        DebugLog("[OldPhase] client=%d team=0 (not yet assigned by the engine), set to spectator, locked Bot=%d, attaching next tick", client, bot);
        return false;
    }

    AttachOldPlayerToBot(client, bot);
    return true;
}

/**
 * Attach the returning player to a free Bot and decide whether to take over automatically according to the handling mode
 *   Survivor: after attaching, [auto takeover], the player becomes a survivor immediately
 *   Idler: attach only, [no auto takeover], the player stays idle (press left mouse button to take over)
 */
void AttachOldPlayerToBot(int client, int bot)
{
    L4D_SetHumanSpec(bot, client);
    SetPlayerObserverMode(client, OBSERVER_MODE_CHASE);
    SetEntPropEnt(client, Prop_Send, "m_hObserverTarget", bot);

    if (g_iOldMode[client] == OLD_MODE_IDLE)
    {
        // ★ Try to send the vanilla "hold left mouse button to play as XXX" prompt (client event takeover_survivor_bar)
        TrySendTakeoverPrompt(client);

        // Idler: no auto takeover, leave it to the player to press the left mouse button
        // The black-background hint is shown only once; ongoing guidance is left to the vanilla VGUIMenu(takeover_survivor_bar) prompt

        TPrintHint(client, "AutoIdleRestore");

        DebugLog("[OldPhase] client=%d attached to Bot=%d (idler · no auto takeover), waiting for the player to take over himself", client, bot);

        // For the map change scenario, handling is complete at this point; the result is recorded as "idler" (after a successful attach the player is TEAM_IDLE).
        FinishOldPlayer(client, TEAM_IDLE);
        return;
    }

    // Survivor: auto takeover
    L4D_TakeOverBot(client);
    FinishOldPlayer(client, TEAM_SURVIVOR);
    DebugLog("[OldPhase] client=%d attached to Bot=%d and auto-took over (survivor)", client, bot);
}

/**
 * Release the spectator binding of "idle intermediate-state" survivor Bots on the field, turning them back into free Bots
 *
 * ============================================================================
 * [Why this step is necessary]
 *   During chapter end the engine keeps one survivor Bot for every player who "was a survivor/idler in the previous chapter",
 *   and writes m_humanSpectatorUserID on that Bot — remembering "which UserID's player this Bot
 *   belongs to". Until the player actually connects, it looks like a Bot "being spectated by an idle player".
 *
 *   This is the so-called [intermediate-state Bot]. It is restored by the engine from transition info, not created by the plugin.
 *
 *   The danger is: if a later plugin flow (the new-player handling module) runs
 *   ChangeClientTeam and the like on this slow player, [this intermediate-state Bot disappears outright] —
 *   the player can never get back to his own character and equipment.
 *
 *   So at the end of the restoration phase this intermediate state must be released actively:
 *   clear m_humanSpectatorUserID on the Bot so it falls back to the "ownerless" state,
 *   after which anyone (including that late returning player) can take it over normally and the Bot will not disappear.
 *
 * [Criterion] Exactly the same as GetIdlePlayerOfBot: read m_humanSpectatorUserID,
 *   and a non-zero value after conversion via GetClientOfUserId means "an idle player is attached to it".
 *   Writing 0 means no attachment (GetClientOfUserId(0) == 0).
 *
 * [Only release Bots whose "owner lost returning player status" — a required convergence condition]
 *   Do not indiscriminately clear every Bot that carries m_humanSpectatorUserID:
 *   for those [players still regarded as returning players], their Bot is exactly what the plugin's auto-idle mechanism needs
 *   (see GetBotOfIdlePlayer / ForceGoAwayFromKeyboard / SetHumanSpec).
 *   Once their binding is released as well:
 *     - GetBotOfIdlePlayer returns 0 → GetEffectiveFaction is no longer TEAM_IDLE
 *     - that idler is treated as an ordinary spectator, and both auto idle and the takeover panel stop working
 *   When the player is no longer on the server, the engine resets the binding itself and the plugin skips it directly;
 *   only bindings whose owner is "still online but has lost returning player status (timed out / gave up waiting)" need the plugin to release them actively;
 *   once released, the Bot stays as an ordinary free survivor and is no longer part of the engine's restore flow.
 * ============================================================================
 */
void ReleaseIdleSpectatorBots()
{
    int released = 0;

    for (int i = 1; i <= MaxClients; i++)
    {
        // Handle survivor Bots only
        if (!IsClientInGame(i) || !IsFakeClient(i))
            continue;
        if (GetClientTeam(i) != TEAM_SURVIVOR)
            continue;

        // No such netprop → not a SurvivorBot, skip
        if (!HasEntProp(i, Prop_Send, "m_humanSpectatorUserID"))
            continue;

        // Attached UserID: 0 means this Bot was never bound to an idle player anyway
        int idleUserId = GetEntProp(i, Prop_Send, "m_humanSpectatorUserID");
        if (idleUserId == 0)
            continue;

        // ====================================================================
        // [Protect only those who "are still returning players"; release everyone else's binding]
        //
        // Background (measured conclusions):
        //   An "intermediate-state Bot" carrying m_humanSpectatorUserID has its ownership set up by the engine.
        //   If the matching player then triggers CCSPlayer::ChangeTeam and is blocked into spectator by this plugin,
        //   the engine deletes that Bot outright — the player never gets his character and equipment back.
        //   (Measured: after switching to unconditional release, the Bot is no longer deleted.)
        //
        // Therefore:
        //   - Players [whose returning player tag has been cleared] → the binding must be released in advance.
        //     What is left is then an "ordinary unowned Bot" that the engine will not delete along with him even if he is blocked.
        //   - Players [who still carry the returning player tag] → the binding must be kept.
        //     He is still in the handling flow and may join at any moment to take over this Bot; releasing early makes the engine's restore
        //     flow lose its target, which is exactly the original cause of "ghost entities + lost equipment".
        //
        // The criterion is g_bIsOldPlayer rather than IsClientConnected:
        //   what must be told apart here is "whether the identity is still valid", not "whether the person is still online".
        //   A player whose tag was cleared is still connected, so an online check would wrongly protect him.
        // ====================================================================
        int idleClient = GetClientOfUserId(idleUserId);

        // ---------- ① The player is no longer on the server → let the engine clean it up itself ----------
        //
        // Every frame the engine does this in SurvivorBot::PhysicsSimulate:
        //     p = UTIL_PlayerByUserId(m_humanSpectatorUserID);
        //     if (p == nullptr || p->IsBot())
        //     {
        //         if (m_bTransitioningPlaceholder && engine->IsPlayerConnected(userid))
        //             return;                              // still connecting, keep the binding
        //         RemoveTransitioningPlayerRecord(userid); // no longer present → clear the transition record
        //         SurvivorBot::ResetHumanSpectator(this);  // release the binding
        //     }
        // In other words: when the person really leaves, the engine resets this Bot to an ordinary free Bot by itself.
        // Calling ResetHumanSpectator again here would be redundant and might even race ahead of the engine,
        // leaving a "half-bound" state. Just skip it here.
        if (idleClient == 0 || idleClient > MaxClients || !IsClientConnected(idleClient))
        {
            DebugLog("[OldPhase] Bot=%d originally belonged to userId=%d, which is no longer on the server; leaving cleanup to the engine (plugin does not intervene)",
                     i, idleUserId);
            continue;
        }

        // ---------- ② The player is still connected and is still regarded as a returning player → keep the binding ----------
        //   The engine completes the takeover once he arrives; releasing early makes the engine's restore flow lose its target.
        if (g_bIsOldPlayer[idleClient])
        {
            DebugLog("[OldPhase] Bot=%d keeping the spectator binding: its owner client=%d is still a returning player, waiting for him to join and take over",
                     i, idleClient);
            continue;
        }

        // ---------- ③ Player still connecting, but waiting has been abandoned → unbind with the engine's official function ----------

        // Unbind: hand it to the engine's own reset function,
        //   which also reclaims the "idler proxy entity" and leaves no ghost entity behind.
        if (g_hSDK_SurvivorBot_ResetHumanSpectator != null)
        {
            SDKCall(g_hSDK_SurvivorBot_ResetHumanSpectator, i);
        }
        else
        {
            // Fallback: revert to the property write when SDKCall is unavailable.
            //   Note this leaves a proxy entity behind (see the SurvivorBot::ResetHumanSpectator notes in gamedata),
            //   under normal conditions this path should never be reached.
            SetEntProp(i, Prop_Send, "m_humanSpectatorUserID", 0);
            LogError("[OldPhase] SurvivorBot::ResetHumanSpectator unavailable, Bot=%d fell back to property write, proxy entity may linger", i);
        }

        released++;
        DebugLog("[OldPhase] Bot=%d originally belonged to UserID=%d (its owner has lost returning player status); spectator binding released",
                 i, idleUserId);
    }

    if (released > 0)
        DebugLog("[OldPhase] Released spectator binding for %d bots in total", released);
}

/**
 * Returning player handling wrap-up (the only exit)
 * Every handling ends by setting the "returning player handling complete" tag; the new player handling module no longer handles it afterwards
 * @param fate The team the player was actually placed on in the end
 */
void FinishOldPlayer(int client, int fate)
{
    if (client < 1 || client > MaxClients)
        return;

    // Only clear the flags, to avoid leftover search state.
    g_bOldSearching[client]     = false;
    g_iPendingBot[client]       = 0;
    g_iOldMode[client]          = OLD_MODE_NONE;
    g_bOldPlayerPending[client] = false;
    g_iOldPendingTicks[client]  = 0;

    // All later team changes for a returning player are self-determined; the engine no longer carries them off with auto-assignment
    g_bBlockedOnce[client]      = true;

    SetTag(client, TAG_OLD_PROCESSED);

    DebugLog("[OldPhase] client=%d returning player handling complete (final team=%d, remaining incomplete=%d)",
             client, fate, CountOldPlayers(false));
}

// ============================================================================
// Unified sm command interceptor (disabled during returning player handling)
// Note: FakeClientCommand also goes through command listeners in some SourceMod versions,
//       so the go_away_from_keyboard the plugin forces itself must be let through here,
//       otherwise an idler returning player gets stuck in survivor state and cannot go idle again.
// ============================================================================
public Action OnBlockSmCommand(int client, const char[] command, int argc)
{
    // Actively let through by the plugin (Timer_ForceGoAwayFromKeyboard)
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
 * Clean up returning player records that are not in the server's connection list
 *
 * ============================================================================
 * [Highest principle · at chapter end, the plugin must never touch players the engine is restoring]
 *
 *   At chapter end the engine uses the previous chapter's transition info to put each returning player back on "the Bot that belongs to him"
 *   (survivors get their own character back, idlers get their own Bot back). Once the plugin interferes — whether by changing teams,
 *   breaking Bot relationships, clearing returning player tags early, or emptying the record table — he falls off that restore track,
 *   is treated as a "new player" and re-assigned, with the following results:
 *     - the Bot that belonged to him is abandoned (e.g. kicked by SpawnCheck as an extra Bot, with its equipment destroyed)
 *     - he is put on a different Bot, equipment lost and character mixed up
 *
 *   Correct handling: keep the returning player identity and record intact until he actually joins, without changing anything in the meantime.
 *
 *   Key implementation points:
 *     - "Is the returning player still there" must be judged with IsClientConnected, not IsClientInGame:
 *       this server has director_unfreeze_time / director_transition_timeout both set to 0,
 *       so the map is released as soon as loading finishes; slow players may not have connected yet; using the latter would misjudge them as offline and delete their records.
 *     - The handling phase should rather wait out the All_round_old_process_check_time limit (default 120 seconds)
 *       than end early: waiting longer only delays free movement, while ending early can cause permanent loss.
 *     - Do not change teams or rebuild Bots just to "look faster" — the engine restores more accurately.
 * ============================================================================
 */
void RemoveOfflineOldPlayers()
{
    if (g_hOldPlayerTeams == null || g_hOldPlayerTeams.Size == 0)
        return;

    // Collect the identifiers of every player "still connected to this server"
    // [Must use IsClientConnected, not IsClientInGame]
    //   This server has director_unfreeze_time / director_transition_timeout both set to 0,
    //   so slow-connecting players may not appear in the connection list when the map finishes loading, let alone be in game.
    //   If "online" were judged by IsClientInGame, such players would be treated as "offline" and their record deleted;
    //   after they join, GetRecordedTeam finds nothing → they are not recognized as returning players → they take the new-player flow
    //   → population accounting shifts → bots get kicked and their equipment destroyed.
    StringMap onlineIdentifiers = new StringMap();
    char      identifier[64];
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientConnected(i) || IsFakeClient(i))
            continue;

        if (GetPlayerIdentifier(i, identifier, sizeof(identifier)))
            onlineIdentifiers.SetValue(identifier, true);
    }

    // Walk the record table and remove records not in the online-player list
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
            // Player is offline, remove the record
            g_hOldPlayerTeams.Remove(key);
        }
    }

    delete snapshot;
    delete onlineIdentifiers;
}

// ============================================================================
// Deferred execution of go_away_from_keyboard (used when an idler recovers)
//
// Why FakeClientCommand alone is not enough:
//   FakeClientCommand delivers the command to every AddCommandListener listener.
//   This plugin's own listener can be let through via g_bForcingGoAway, but **other plugins'** listeners cannot be bypassed:
//     - l4d2_no_away.sp        : return Plugin_Handled (swallows it outright)
//     - All_round_go_away.sp   : return Plugin_Stop when the All_round_goafk_interval (default 0.1 seconds) rate limit is hit
//   As long as the server has such plugins installed, the command gets intercepted and the plugin can never restore a returning player to idle.
//
// So prefer Left4DHooks' L4D_GoAwayFromKeyboard native:
//   it SDKCalls CTerrorPlayer::GoAwayFromKeyboard directly, skipping the command dispatch chain entirely,
//   while letting nothing through for players typing the command manually (player commands are still intercepted normally).
//
// This function also has to pass through two of its own interceptors, both let through by g_bForcingGoAway[client]:
//   1) AddCommandListener(OnBlockSmCommand, "go_away_from_keyboard") (only the fallback path reaches it)
//   2) DHook: the Pre hook on CTerrorPlayer::GoAwayFromKeyboard (MRES_Supercede)
// ============================================================================
public Action Timer_ForceGoAwayFromKeyboard(Handle timer, int userid)
{
    int client = GetClientOfUserId(userid);
    if (client == 0 || !IsClientInGame(client) || IsFakeClient(client))
        return Plugin_Stop;

    if (g_bNeedGoAway[client])
    {
        g_bNeedGoAway[client]    = false;

        // First clear any leftover GoAway pass flag, so an abnormally aborted previous call does not affect this decision
        g_bGoAwayInProgress      = false;
        g_bForcingGoAway[client] = true;

        if (g_bHasGoAwayNative)
        {
            // Recommended path: call the game function directly, unaffected by any plugin command listener
            //
            // [Required] First request a one-time pass from [L4D2] Block Auto Idle.
            //   That plugin intercepts at the entry of CTerrorPlayer::GoAwayFromKeyboard every
            //   idle that is not "player-initiated". This path goes through the L4D_GoAwayFromKeyboard native,
            //   SDKCalling the game function directly without command dispatch, so that plugin's
            //   go_away_from_keyboard listener receives no signal at all —
            //   without requesting the pass, an idler returning player's faction restore, and the automatic idle after respawn,
            //   would both be blocked by it.
            //
            //   When that plugin is not installed the native does not exist, GetFeatureStatus reports unavailable, and this is skipped.
            //
            //   [Diagnostics] DebugLog records whether the pass request to BlockAutoIdle succeeded,
            //   and whether this run used the native or the command fallback path; to diagnose, set
            //   All_round_debug_log to 1 to see it in the server console.
            FeatureStatus fs       = GetFeatureStatus(FeatureType_Native, "BlockAutoIdle_AllowOnce");
            bool          bGranted = (fs == FeatureStatus_Available);

            if (bGranted)
                BlockAutoIdle_AllowOnce(client);

            DebugLog("[ForceGoAway] client=%d calling L4D_GoAwayFromKeyboard (AllowOnce=%s)",
                     client, bGranted ? "requested" : "not requested");

            L4D_GoAwayFromKeyboard(client);
        }
        else
        {
            // Fallback path: use the command route when an older Left4DHooks lacks this native
            // (in that case, if the server has l4d2_no_away / All_round_go_away installed, it may still be intercepted by them)
            DebugLog("[ForceGoAway] client=%d has no L4D_GoAwayFromKeyboard native, falling back to command route", client);
            FakeClientCommand(client, "go_away_from_keyboard");
        }

        // Reset: the flag must be cleared whether or not it succeeded, so the restoration phase does not keep letting this player through
        g_bForcingGoAway[client] = false;
    }

    return Plugin_Stop;
}
