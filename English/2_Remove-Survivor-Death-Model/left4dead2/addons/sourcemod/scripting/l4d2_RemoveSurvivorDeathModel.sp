
/*
 *  v1.0.0
 *
 *  1: Initial version released.
 *
 *  v1.0.1
 *
 *  1: Fixed the plugin error issue.
 *
 *  v1.1.0
 *
 *  1: Removed the logic that deleted corpses immediately when a player disconnects.
 *  2: Changed to checking unowned corpses every frame, and deleting them if they are still unowned on the next-frame recheck.
 *  3: Check each frame how corpse indexes on the field map to the survivor team.
 *
 *  v1.2.0
 *
 *  1: No longer spins every frame; switched to event-triggered scanning (player leaves / bot kicked / team switch).
 *  2: After a trigger it only runs 2 frames: frame 1 cleans up ownership and scans corpses to build the unowned list, frame 2 does one more allocation pass.
 *  3: Corpses are traversed only once per scan; allocation takes directly from the unowned list, avoiding repeated scanning.
 *  4: Corpses are not deleted immediately when a player leaves; they are left for the scan window to assign to dead survivors without a corpse.
 *  5: Unowned corpse deletion is deferred by one frame for rechecking (Frame_DeferCheck -> Frame_CheckCorpse),
 *     ensuring the allocation logic runs first and avoiding deleting a corpse that is about to be taken over.
 *
 */
#pragma semicolon 1
//Enforce the new syntax from 1.7 onwards
#pragma newdecls required
#include <sourcemod>
#include <dhooks>

#include <l4d2_defibrillator_fix>

#define GAMEDATA       "l4d2_RemoveSurvivorDeathModel"
#define PLUGIN_VERSION "1.0.0"
#define MAX_PLAYERS    32
//Define global integer array variables.
int    g_iSurvivorDeathModel[MAX_PLAYERS + 1];
//Corpse references pending recheck (0 = not in the pending recheck list)
int    g_iPendingCorpse[2048 + 1];
// cvar: whether automatic removal of unowned corpses is enabled
ConVar g_cRemoveUnowned;
// Remaining frames in the scan window: runs 2 frames after an event trigger (frame 1 builds the unowned list and assigns, frame 2 does one more allocation pass)
int    g_iScanFramesLeft = 0;
// List of unowned corpses found in this scan (built on frame 1, taken directly during allocation, no corpse rescanning)
int    g_iUnownedCorpses[2048 + 1];
int    g_iUnownedCount;
//Define plugin info.
public Plugin myinfo =
{
    name        = "l4d2_RemoveSurvivorDeathModel",
    author      = "豆瓣酱な | Easy | DeepSeek",
    description = "Remove the death model of a defibrillator-revived survivor",
    version     = PLUGIN_VERSION,
    url         = "N/A"
};
//When the plugin starts.
public void OnPluginStart()
{
    char buffer[PLATFORM_MAX_PATH];
    BuildPath(Path_SM, buffer, sizeof buffer, "gamedata/%s.txt", GAMEDATA);
    if (!FileExists(buffer))
        SetFailState("\n==========\nMissing required file: \"%s\".\n==========", buffer);

    GameData hGameData = new GameData(GAMEDATA);
    if (!hGameData)
        SetFailState("Failed to load \"%s.txt\" gamedata.", GAMEDATA);

    CreateDetour(hGameData, OnRoundRespawn_Post, "CTerrorPlayer::RoundRespawn", true);

    delete hGameData;

    // Create cvar: whether to automatically remove corpses that have no index
    g_cRemoveUnowned = CreateConVar("l4d2_remove_survivor_deathmodel_unowned", "1", "=== Whether to automatically remove corpses that have no index (0: No | 1: Yes) === ", _, true, 0.0, true, 1.0);

    // Listen for players switching teams: triggers the 2-frame scan window
    HookEvent("player_team", Event_PlayerTeam);

    //Auto-generate the cfg for the plugin
    AutoExecConfig(true, "l4d2_RemoveSurvivorDeathModel");
}
//Create the listen hook.
stock void CreateDetour(Handle gameData, DHookCallback CallBack, const char[] sName, const bool post)
{
    Handle hDetour = DHookCreateFromConf(gameData, sName);
    if (!hDetour)
        SetFailState("Failed to find \"%s\" signature.", sName);

    if (!DHookEnableDetour(hDetour, post, CallBack))
        SetFailState("Failed to detour \"%s\".", sName);

    delete hDetour;
}
//Player respawn.
MRESReturn OnRoundRespawn_Post(int pThis, DHookParam hParams)
{
    // After the gamedata "this" is set to entity, pThis is the player entity index (1..MaxClients)
    if (pThis >= 1 && pThis <= MaxClients)
        vRemoveSurvivorDeathModel(pThis);
    return MRES_Ignored;
}
//Corpse index created when a survivor dies (requires the l4d2_defibrillator_fix defibrillator fix plugin).
public void L4D2_OnSurvivorDeathModelCreated(int iClient, int iDeathModel)
{
    g_iSurvivorDeathModel[iClient] = EntIndexToEntRef(iDeathModel);
    //The new corpse is owned, clear its pending recheck state
    g_iPendingCorpse[iDeathModel]  = 0;
}
//Remove the corpse corresponding to the survivor.
stock void vRemoveSurvivorDeathModel(int client)
{
    int entity = g_iSurvivorDeathModel[client];

    if (!bIsValidEntRef(entity))
    {
        g_iSurvivorDeathModel[client] = 0;
        return;
    }

    int corpseIndex = EntRefToEntIndex(entity);
    RemoveEntity(entity);
    g_iSurvivorDeathModel[client] = 0;
    if (corpseIndex > 0 && corpseIndex <= 2048)
        g_iPendingCorpse[corpseIndex] = 0;
}
//Check whether the index is valid.
bool bIsValidEntRef(int entity)
{
    return entity && EntRefToEntIndex(entity) != INVALID_ENT_REFERENCE;
}

//Start/reset the scan: runs 2 frames after an event trigger; triggering again during that resets it back to 2 frames (does not stack)
void RequestScan()
{
    g_iScanFramesLeft = 2;
}

//Player leaves the server (human disconnect/kick) or a bot gets kicked, both go through here
public void OnClientDisconnect(int client)
{
    // Do not delete corpses immediately: leave them on the field for the scan window to handle --
    // dead survivors without a corpse can take over the allocation; unowned corpses nobody claims are then cleaned up by the deferred recheck.
    // Calling vRemoveSurvivorDeathModel here would delete the corpse before allocation.
    RequestScan();
}

//Player switches teams (including leaving or joining the survivors)
public Action Event_PlayerTeam(Event event, const char[] name, bool dontBroadcast)
{
    RequestScan();
    return Plugin_Continue;
}

// ====================================================================================================
// Per-frame check: clean up stale ownership, assign unowned corpses to dead survivors, remove unowned corpses
// ====================================================================================================
public void OnGameFrame()
{
    if (g_iScanFramesLeft <= 0)
        return;
    bool bFirstFrame = (g_iScanFramesLeft == 2);

    // ---- Step one: clean up stale ownership (iterate over players) ----
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!bIsValidEntRef(g_iSurvivorDeathModel[i]))
        {
            g_iSurvivorDeathModel[i] = 0;
        }
        else if (!IsClientInGame(i) || IsPlayerAlive(i) || GetClientTeam(i) != 2)
        {
            g_iSurvivorDeathModel[i] = 0;
        }
    }

    // ---- Frame 1: scan corpses only once -- owned ones get their pending deletion cleared, unowned ones are listed and queued for deletion ----
    if (bFirstFrame && g_cRemoveUnowned.BoolValue)
    {
        g_iUnownedCount = 0;
        int corpse      = INVALID_ENT_REFERENCE;
        while ((corpse = FindEntityByClassname(corpse, "survivor_death_model")) != INVALID_ENT_REFERENCE)
        {
            if (corpse < 1 || corpse > 2048)
                continue;

            if (IsCorpseOwned(corpse))
            {
                g_iPendingCorpse[corpse] = 0;
            }
            else
            {
                g_iUnownedCorpses[g_iUnownedCount++] = corpse;
                if (g_iPendingCorpse[corpse] == 0)
                {
                    g_iPendingCorpse[corpse] = EntIndexToEntRef(corpse);
                    RequestFrame(Frame_DeferCheck, EntIndexToEntRef(corpse));
                }
            }
        }
    }

    // ---- Allocation: dead survivors missing a corpse take directly from the unowned list, no more corpse rescanning ----
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || IsPlayerAlive(i) || GetClientTeam(i) != 2)
            continue;
        if (bIsValidEntRef(g_iSurvivorDeathModel[i]))
            continue;

        for (int j = 0; j < g_iUnownedCount; j++)
        {
            int c = g_iUnownedCorpses[j];
            if (!IsCorpseOwned(c))
            {
                g_iSurvivorDeathModel[i] = EntIndexToEntRef(c);
                g_iPendingCorpse[c]      = 0;
                break;
            }
        }
    }

    g_iScanFramesLeft--;
}

//Deletion chain hop 1: defer by one frame so the OnGameFrame allocation logic runs to completion first, then do the real recheck
public void Frame_DeferCheck(int corpseRef)
{
    RequestFrame(Frame_CheckCorpse, corpseRef);
}

//Deletion chain hop 2: on recheck, keep the corpse if it has been assigned; delete only if it is still unowned
public void Frame_CheckCorpse(int corpseRef)
{
    if (!bIsValidEntRef(corpseRef))
        return;

    int corpseIndex = EntRefToEntIndex(corpseRef);

    //Still no owner on the next frame -> delete the corpse
    if (!IsCorpseOwned(corpseIndex))
    {
        RemoveEntity(corpseRef);
    }

    if (corpseIndex >= 1 && corpseIndex <= 2048)
        g_iPendingCorpse[corpseIndex] = 0;
}

//Check whether a corpse index has already been recorded by some player
bool IsCorpseOwned(int corpseIndex)
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (bIsValidEntRef(g_iSurvivorDeathModel[i]))
        {
            if (EntRefToEntIndex(g_iSurvivorDeathModel[i]) == corpseIndex)
                return true;
        }
    }
    return false;
}
