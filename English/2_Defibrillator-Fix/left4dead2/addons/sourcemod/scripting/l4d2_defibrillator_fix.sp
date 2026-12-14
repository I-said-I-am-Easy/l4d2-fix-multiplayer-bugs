/*
 * Original Defib_Fix copyright (C) 2019 LuxLuma.
 * SPDX-License-Identifier: GPL-3.0-or-later
 * Modified and reorganized in 2026 by the l4d2_fix_multiplayer_bugs contributors.
 * See THIRD_PARTY_NOTICES.md for attribution and license details.
 */
/**
 * ============================================================================
 *  [L4D2] Defibrillator Fix - Defibrillator revive survivor fix
 * ============================================================================
 *
 * Author: Lux (original Defib_Fix) | DeepSeek (split and reorganized)
 *
 * Problem: the engine's CTerrorPlayer::GetPlayerByCharacter looks players up by character index,
 *       and in multiplayer/custom-character setups it picks the wrong revive target (the revived survivor is not the one that corpse belongs to).
 *
 * Approach: detour GetPlayerByCharacter and return the correct dead player based on "corpse ownership"
 *       (the userid recorded by CSurvivorDeathModel::Create); also maintain corpse ownership and cleanup.
 * ============================================================================
 */

#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>
#include <dhooks>
#define PLUGIN_VERSION "1.0.0"
#define GAMEDATA_IDENTITY "l4d2_defibrillator_fix"

GlobalForward g_hDefibForward_DeathModelCreated;

Handle g_hDefibOnActionComplete;
Handle g_hDefibOnStartAction;

bool   g_bDefibFixChar;
int    g_iDefibCurrentDeathModel;
int    g_iDefibDeathModelOwner[2048 + 1];
int    g_iDefibTempClient;

int    g_iDefibScanFramesLeft = 0;
int    g_iDefibUnownedCorpses[2048 + 1];
int    g_iDefibUnownedCount;
bool   g_bDefibHasCorpse[65];


public Plugin myinfo =
{
    name        = "[L4D2] Defibrillator Fix",
    author      = "Lux | DeepSeek | Easy",
    description = "Fixes the defibrillator reviving the wrong survivor due to character-index lookup",
    version     = PLUGIN_VERSION,
    url         = ""
};

public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int errMax)
{
    g_hDefibForward_DeathModelCreated = new GlobalForward("L4D2_OnSurvivorDeathModelCreated", ET_Event, Param_Cell, Param_Cell);

    // Library name: l4d2_RemoveSurvivorDeathModel builds a hard dependency on it
    RegPluginLibrary("l4d2_defibrillator_fix");

    return APLRes_Success;
}

public void OnPluginStart()
{
    InitGameDataDefib();
}

public void OnMapStart()
{
    for (int i = 0; i <= 2048; i++)
        g_iDefibDeathModelOwner[i] = 0;

    g_iDefibScanFramesLeft = 0;
    g_iDefibUnownedCount   = 0;
}

void InitGameDataDefib()
{
    Handle hGameData = LoadGameConfigFile(GAMEDATA_IDENTITY);
    if (hGameData == null)
        SetFailState("Failed to load \"%s.txt\" gamedata for Defib Fix.", GAMEDATA_IDENTITY);

    // DHook: defib action complete
    g_hDefibOnActionComplete = DHookCreateFromConf(hGameData, "CItemDefibrillator::OnActionComplete");
    if (g_hDefibOnActionComplete == null)
        SetFailState("Failed to make hook for 'CItemDefibrillator::OnActionComplete'");

    // DHook: defib action start
    g_hDefibOnStartAction = DHookCreateFromConf(hGameData, "CItemDefibrillator::OnStartAction");
    if (g_hDefibOnStartAction == null)
        SetFailState("Failed to make hook for 'CItemDefibrillator::OnStartAction'");

    // Detour: character index lookup (the core of the fix)
    Handle hDetour = DHookCreateFromConf(hGameData, "CTerrorPlayer::GetPlayerByCharacter");
    if (!hDetour)
        SetFailState("Failed to find 'CTerrorPlayer::GetPlayerByCharacter' signature");
    if (!DHookEnableDetour(hDetour, false, Defib_GetPlayerByCharacter))
        SetFailState("Failed to detour 'CTerrorPlayer::GetPlayerByCharacter'");

    // Detour: corpse creation (Pre+Post)
    hDetour = DHookCreateFromConf(hGameData, "CSurvivorDeathModel::Create");
    if (!hDetour)
        SetFailState("Failed to find 'CSurvivorDeathModel::Create' signature");
    if (!DHookEnableDetour(hDetour, false, Defib_DeathModelCreatePre))
        SetFailState("Failed to detour pre: 'CSurvivorDeathModel::Create'");
    if (!DHookEnableDetour(hDetour, true, Defib_DeathModelCreatePost))
        SetFailState("Failed to detour post: 'CSurvivorDeathModel::Create'");

    delete hGameData;
}

public MRESReturn Defib_OnActionCompletePre(Handle hReturn, Handle hParams)
{
    int iDeathModel = DHookGetParam(hParams, 2);
    if (!iDeathModel)
        return MRES_Ignored;

    // Rare case: corpses still exist while every survivor is alive; clean them up and block the defib
    if (Defib_IsAllSurvivorsAlive())
    {
        Defib_KillAllDeathModels();
        DHookSetReturn(hReturn, 0);
        return MRES_Supercede;
    }

    // Record the corpse currently being defibbed and flag entry into the fix path
    g_iDefibCurrentDeathModel = iDeathModel;
    g_bDefibFixChar           = true;
    return MRES_Ignored;
}

public MRESReturn Defib_OnActionCompletePost(Handle hReturn, Handle hParams)
{
    if (Defib_IsAllSurvivorsAlive())
        Defib_KillAllDeathModels();

    g_bDefibFixChar = false;    // Safety: make sure the flag gets reset
    return MRES_Ignored;
}

public MRESReturn Defib_GetPlayerByCharacter(Handle hReturn, Handle hParams)
{
    if (!g_bDefibFixChar)
        return MRES_Ignored;
    g_bDefibFixChar = false;

    static int iChar[MAXPLAYERS + 1];

    // --- Priority 1: find the dead player through the corpse ownership map ---
    int        iCurrentChar = GetClientOfUserId(g_iDefibDeathModelOwner[g_iDefibCurrentDeathModel]);
    if (iCurrentChar > 0 && IsClientInGame(iCurrentChar) && !IsPlayerAlive(iCurrentChar) && GetClientTeam(iCurrentChar) == 2)
    {
        DHookSetReturn(hReturn, iCurrentChar);
        return MRES_Supercede;
    }

    // --- Priority 2: match dead players by character index ---
    iCurrentChar = DHookGetParam(hParams, 1);
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && !IsPlayerAlive(i) && GetClientTeam(i) == 2)
        {
            iChar[i] = GetEntProp(i, Prop_Send, "m_survivorCharacter", 1);
            if (iCurrentChar == iChar[i])
            {
                DHookSetReturn(hReturn, i);
                return MRES_Supercede;
            }
        }
        else
        {
            iChar[i] = -1;
        }
    }

    // --- Priority 3: convert the L4D1 character index first and match again (reuses the plugin's existing ConvertToInternalCharacter) ---
    int iFoundPlayer;
    iCurrentChar = ConvertToInternalCharacter(iCurrentChar);
    for (int i = 1; i <= MaxClients; i++)
    {
        if (iChar[i] != -1)
            iFoundPlayer = i;    // Fallback: any dead player
        if (iCurrentChar == iChar[i])
        {
            iFoundPlayer = i;
            break;
        }
    }
    if (!iFoundPlayer)
        return MRES_Ignored;

    DHookSetReturn(hReturn, iFoundPlayer);
    return MRES_Supercede;
}

public MRESReturn Defib_OnStartActionPre(Handle hReturn, Handle hParams)
{
    if (Defib_IsAllSurvivorsAlive())
    {
        Defib_KillAllDeathModels();
        DHookSetReturn(hReturn, 0);
        return MRES_Supercede;
    }
    return MRES_Ignored;
}

public MRESReturn Defib_DeathModelCreatePre(int pThis)
{
    g_iDefibTempClient = pThis;
    return MRES_Ignored;
}

public MRESReturn Defib_DeathModelCreatePost(int pThis, Handle hReturn)
{
    int iDeathModel = DHookGetReturn(hReturn);
    if (!iDeathModel)
        return MRES_Ignored;

    // Teleport the corpse to the dead player's position
    float vPos[3];
    GetClientAbsOrigin(g_iDefibTempClient, vPos);
    TeleportEntity(iDeathModel, vPos, NULL_VECTOR, NULL_VECTOR);

    // Record the corpse -> dead player UserID mapping
    g_iDefibDeathModelOwner[iDeathModel] = GetClientUserId(g_iDefibTempClient);

    // Fire the global forward to notify other plugins
    Call_StartForward(g_hDefibForward_DeathModelCreated);
    Call_PushCell(g_iDefibTempClient);
    Call_PushCell(iDeathModel);
    Call_Finish();
    return MRES_Ignored;
}

public void OnEntityCreated(int entity, const char[] classname)
{
    // Defib Fix: hook the DHooks onto the defibrillator entity (always on, unaffected by the auto-assign toggle)
    if (classname[0] == 'w' && StrEqual(classname, "weapon_defibrillator", false))
    {
        DHookEntity(g_hDefibOnActionComplete, false, entity, _, Defib_OnActionCompletePre);
        DHookEntity(g_hDefibOnActionComplete, true, entity, _, Defib_OnActionCompletePost);
        DHookEntity(g_hDefibOnStartAction, false, entity, _, Defib_OnStartActionPre);
    }

}

public void OnEntityDestroyed(int iEntity)
{
    if (iEntity < 1)
        return;
    g_iDefibDeathModelOwner[iEntity] = 0;
}

bool Defib_IsAllSurvivorsAlive()
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && !IsPlayerAlive(i) && GetClientTeam(i) == 2)
            return false;
    }
    return true;
}

void Defib_KillAllDeathModels()
{
    int i = INVALID_ENT_REFERENCE;
    while ((i = FindEntityByClassname(i, "survivor_death_model")) != INVALID_ENT_REFERENCE)
    {
        AcceptEntityInput(i, "Kill");
    }
}

public void OnGameFrame()
{
    if (g_iDefibScanFramesLeft > 0)
        Defib_ReassignOwnership();
}

void RequestScan_Defib()
{
    g_iDefibScanFramesLeft = 2;
}

public void OnClientDisconnect(int client)
{
    RequestScan_Defib();

    // [Required] Check IsClientInGame before calling GetClientTeam:
    //   By the time OnClientDisconnect fires the client is already out of the game, so GetClientTeam throws
    //   "Client N is not in game" (on a map change every client disconnects at once -> a dozen errors in one burst).
    //   This check is exactly the same check GetClientTeam uses internally -- it throws that exception
    //   precisely because IsClientInGame() returned false, so guarding here covers every throwing case.
    //   Note that you [must not] switch to IsClientConnected: it is also false while disconnecting,
    //   but its semantics differ in the "human takes over a Bot" handover case and would break the Bot disconnect check below.
    if (!IsClientInGame(client))
        return;

}

void Defib_ReassignOwnership()
{
    bool bFirstFrame = (g_iDefibScanFramesLeft == 2);

    // Frame 1: scan the corpses once only -- clear stale ownership, build the unowned list, and flag players that already own a corpse
    if (bFirstFrame)
    {
        g_iDefibUnownedCount = 0;
        for (int i = 1; i <= MaxClients; i++)
            g_bDefibHasCorpse[i] = false;

        int corpse = INVALID_ENT_REFERENCE;
        while ((corpse = FindEntityByClassname(corpse, "survivor_death_model")) != INVALID_ENT_REFERENCE)
        {
            int ownerUid = g_iDefibDeathModelOwner[corpse];
            if (ownerUid != 0)
            {
                int owner = GetClientOfUserId(ownerUid);
                if (owner == 0 || !IsClientInGame(owner) || IsPlayerAlive(owner) || GetClientTeam(owner) != 2)
                {
                    g_iDefibDeathModelOwner[corpse]                = 0;
                    g_iDefibUnownedCorpses[g_iDefibUnownedCount++] = corpse;
                }
                else
                {
                    g_bDefibHasCorpse[owner] = true;
                }
            }
            else
            {
                g_iDefibUnownedCorpses[g_iDefibUnownedCount++] = corpse;
            }
        }
    }

    // Assign: give dead survivors that have no corpse one from the unowned list instead of rescanning corpses
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || IsPlayerAlive(i) || GetClientTeam(i) != 2)
            continue;
        if (g_bDefibHasCorpse[i])
            continue;

        int uid = GetClientUserId(i);
        for (int j = 0; j < g_iDefibUnownedCount; j++)
        {
            int c = g_iDefibUnownedCorpses[j];
            if (g_iDefibDeathModelOwner[c] == 0)
            {
                g_iDefibDeathModelOwner[c] = uid;
                g_bDefibHasCorpse[i]       = true;
                break;
            }
        }
    }

    g_iDefibScanFramesLeft--;
}

int ConvertToInternalCharacter(int SurvivorCharacterType)
{
    switch (SurvivorCharacterType)
    {
        case 4: return 0;    // Bill -> Nick slot
        case 5: return 1;    // Zoey -> Rochelle slot
        case 6: return 3;    // Francis -> Ellis slot
        case 7: return 2;    // Louis -> Coach slot
        case 9: return 8;    // Extended
    }
    return SurvivorCharacterType;
}
