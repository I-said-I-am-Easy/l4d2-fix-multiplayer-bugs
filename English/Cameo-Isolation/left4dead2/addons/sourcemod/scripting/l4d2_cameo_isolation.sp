/**
 * ============================================================================
 *  [L4D2] Cameo Isolation
 * ============================================================================
 *
 * Author     : DeepSeek | Easy
 * Version    : 1.0.3
 * Depends    : dhooks; left4dhooks (reads the map's original generation; without it cameo isolation is not enabled)
 *
 * ----------------------------------------------------------------------------
 *  Why this plugin is needed
 * ----------------------------------------------------------------------------
 *  L4D2's The Passing cameo system spawns Bill / Zoey / Louis / Francis
 *  and places these "guardian" characters at scripted positions for a frozen performance.
 *
 *  When the server opens these characters up to survivor players, the cameo system
 *  uses "GetPlayerByCharacter()" to find the **survivor** playing that character and
 *  treats him as the performance target: teleport, input lock, or freezing into a pose.
 *
 *  This plugin isolates the "performance entity" from the "survivor team":
 *    · Survivors (team 2, including bots) → unaffected by the cameo performance
 *    · Guardians / cameo bots (team 4) → performance fully preserved
 *
 * ----------------------------------------------------------------------------
 *  How it works (by interception point)
 * ----------------------------------------------------------------------------
 *  ① Cameo spawn   CL4D1SurvivorSpawn::InputSpawnSurvivor
 *       AddSurvivorBot(ch)                     spawns the guardian character (team 4)
 *       GetPlayerByCharacter(ch) → Teleport    if a survivor occupies the character, teleports him away
 *       → during the call, GetPlayerByCharacter only returns team 4 guardians, and Teleport
 *         against survivors is intercepted (bot spawning is not blocked)
 *
 *  ② Positioning choke point   CTerrorPlayer::SetPlayerPositionEntity
 *       Teleport(position coords) / EnableControl(false) / flags |= 0x77B
 *       → when the position is a cameo position and the target is on the survivor team, skip the whole function
 *
 *  ③ Position input   CTerrorPlayer::InputTeleportToSurvivorPosition
 *       SetPlayerPositionEntity(position)      see ②
 *       SetCustomSequence(position anim)       freeze pose
 *       → skip the whole input for the survivor team and replay it to the same-character guardian; guardians pass through
 *
 *  ④ Release position   CTerrorPlayer::InputReleaseFromSurvivorPosition
 *       → skip the input for the survivor team and replay the release to the same-character guardian
 *
 *  ⑤ Cleanup input   CBaseEntity::InputKill
 *       → intercept a team 2 survivor hit first and kick the same-character guardian in the same frame
 *
 *  ⑥ Unnamed positions   info_survivor_position
 *       → remove positions without targetname / SurvivorName; keep named positions
 *
 *  Both checks are independent of **time**, so later cameo teleports (e.g. re-targeting
 *  after the elevator button is pressed) are intercepted as well and cannot slip through on a timeout.
 *
 * ----------------------------------------------------------------------------
 *  The two check conditions
 * ----------------------------------------------------------------------------
 *  1. Map level: whether the map's original generation is L4D2 (mission survivor_set=2)
 *       yes → enable cameo isolation (c6m1 / c6m3 / lotrm3 …)
 *       no  → allow everything (e.g. L4D1 maps use the L4D1 character selector)
 *
 *  2. Position level: whether the position entity's targetname contains zoey / louis / francis / bill
 *       yes → cameo position (zoey_start / louis_station / francis_outro …)
 *       no  → normal scripted position → allow
 *
 * ----------------------------------------------------------------------------
 *  CVar
 * ----------------------------------------------------------------------------
 *  l4d2_cameo_enable                  0/1   master switch (default 1)
 *  l4d2_cameo_debug                   0/1   debug log switch (default 0)
 *  l4d2_cameo_clean_unnamed_positions 0/1   remove unnamed info_survivor_position entities (default 1)
 *
 * ----------------------------------------------------------------------------
 *  Development notes (pitfalls hit during implementation, read before changing)
 * ----------------------------------------------------------------------------
 *  1) !zoey / !louis / !francis / !bill are not targetnames
 *       CGlobalEntityList::FindEntityProcedural goes through
 *       GetCharacterFromName → CTerrorPlayer::GetPlayerByCharacter
 *       and returns the "player/bot currently playing that character". Clearing the targetname has no effect.
 *
 *  2) The origin parameter of CBaseEntity::Teleport may not be a valid pointer
 *       dereferencing it with DHookParam.GetVector crashes the server outright.
 *       → this plugin's Teleport callback does not read any parameters.
 *
 *  3) CDirector is not an entity (it is a global singleton)
 *       to hook CDirector family functions you must use ThisPointer_Address;
 *       using ThisPointer_CBaseEntity treats it as an entity and takes an index → crash.
 *       → this plugin does not hook any CDirector functions.
 *
 *  4) DHookAddParam must be called before DHookEnableDetour
 *       reversing the order reports "Invalid param number 1 max params is 0".
 *
 *  5) SetPlayerPositionEntity(player, NULL) is a legal call (clears the position)
 *       always null-check with DHookIsNullParam before reading a parameter.
 *
 *  6) Do not cancel the pose at the "position entity" level
 *       that level cannot see the victim's team, so it would cancel the guardians' (team 4) poses too.
 *       you must intercept at the "player entity" level.
 *
 *  7) Windows InputReleaseFromSurvivorPosition takes one inputdata_t& parameter
 *       registering it with zero parameters makes DHooks fail to find the return address.
 *
 *  8) Use the engine's full ReleaseFromSurvivorPosition input
 *       it performs both SetPlayerPositionEntity(NULL) and CancelCustomSequence();
 *       calling only SetPlayerPositionEntity leaves the guardian in its frozen pose.
 *
 *  9) InputKill is also used by RemoveEntity on non-client entities
 *       always check 1 <= entity <= MaxClients before calling IsClientInGame().
 *
 * ----------------------------------------------------------------------------
 *  Compatibility
 * ----------------------------------------------------------------------------
 *  The signatures used by this plugin are based on server build 2243; the gamedata relies only on symbols.
 *  The inputdata_t field offsets (+8 / +24) are implemented for 2243 and must be re-verified across versions.
 * ============================================================================
 */

#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <dhooks>
#include <sdktools>
#include <sdkhooks>
#include <left4dhooks>

#define PLUGIN_VERSION "1.0.3"

#define LOG_TAG        "[CameoIsolation]"
#define TEAM_SURVIVOR  2
#define TEAM_GUARDIAN  4

ConVar g_cEnable;
ConVar g_cDebug;
ConVar g_cCleanPositions;

Handle g_hDH_SpawnSurvivor;        // ① cameo spawn
Handle g_hDH_Teleport;             // ② coordinate write inside the spawn
Handle g_hDH_SetPositionEntity;    // ③ positioning choke point
Handle g_hDH_InputTeleport;        // ④ position input
Handle g_hDH_InputRelease;         // ⑤ release position input
Handle g_hDH_GetPlayerByCharacter; // character -> entity lookup
Handle g_hDH_InputKill;            // ⑥ cleanup input

bool   g_bInCameoSpawn;    // currently executing InputSpawnSurvivor
bool   g_bCameoMap;        // whether the map's original generation is L4D2

// Cleanup of unnamed info_survivor_position entities:
// these have no targetname / SurvivorName and are commonly used as ordinary
// survivor spawn points. On cameo maps, scattered unnamed positions can make
// extra L4D1 survivors spawn all over the map instead of at the start.

// During InputSpawnSurvivor, make GetPlayerByCharacter see only team 4 guardians.
bool   g_bFilterGetPlayerByCharacter;
public Plugin myinfo =
{
    name        = "[L4D2] Cameo Isolation",
    author      = "DeepSeek | Easy",
    description = "Prevent L4D1 cameo guardian performance entities from affecting the survivor team while preserving the guardian performance itself",
    version     = PLUGIN_VERSION,
    url         = ""
};

// ============================================================================
// Lifecycle
// ============================================================================
public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int errMax)
{
    MarkNativeAsOptional("L4D2_GetSurvivorSetMap");
    return APLRes_Success;
}

/**
 * Map original generation: 1=L4D1, 2=L4D2, 0=cannot read.
 * L4D2_SurvivorSet_GetEffective() is not used because the server may force an L4D1
 * map's index pool to the second generation; here we only judge which generation the map itself belongs to.
 */
int GetMapSurvivorSet()
{
    if (GetFeatureStatus(FeatureType_Native, "L4D2_GetSurvivorSetMap") != FeatureStatus_Available)
        return 0;

    int set = L4D2_GetSurvivorSetMap();
    return (set == 1 || set == 2) ? set : 0;
}

public void OnPluginStart()
{
    g_cEnable = CreateConVar("l4d2_cameo_enable", "1",
                             "=== Master switch (0: off | 1: on) === ", FCVAR_NOTIFY, true, 0.0, true, 1.0);

    g_cDebug  = CreateConVar("l4d2_cameo_debug", "0",
                             "=== Debug log (0: off | 1: on) === ", FCVAR_NOTIFY, true, 0.0, true, 1.0);

    g_cCleanPositions = CreateConVar("l4d2_cameo_clean_unnamed_positions", "1",
                                     "=== Remove unnamed info_survivor_position entities (0: off | 1: on) === ",
                                     FCVAR_NOTIFY, true, 0.0, true, 1.0);

    AutoExecConfig(true, "l4d2_cameo_isolation");

    GameData hGd = new GameData("l4d2_cameo_isolation");
    if (hGd == null)
    {
        LogError("%s gamedata load failed", LOG_TAG);
        return;
    }

    g_hDH_SpawnSurvivor = MakeHook(hGd, "CL4D1SurvivorSpawn::InputSpawnSurvivor",
                                   Hook_SpawnSurvivor, false, 1);
    if (g_hDH_SpawnSurvivor != null
        && !DHookEnableDetour(g_hDH_SpawnSurvivor, true, Hook_SpawnSurvivorPost))
    {
        LogError("%s failed to enable Post: InputSpawnSurvivor", LOG_TAG);
    }

    g_hDH_Teleport          = MakeHook(hGd, "CBaseEntity::Teleport",
                                       Hook_Teleport, false, 3);
    g_hDH_SetPositionEntity = MakeHook(hGd, "CTerrorPlayer::SetPlayerPositionEntity",
                                       Hook_SetPositionEntity, true);
    g_hDH_InputTeleport     = MakeHook(hGd, "CTerrorPlayer::InputTeleportToSurvivorPosition",
                                       Hook_InputTeleport, false, 0, true);
    g_hDH_InputRelease      = MakeHook(hGd, "CTerrorPlayer::InputReleaseFromSurvivorPosition",
                                       Hook_InputRelease, false, 0, true, true);
    g_hDH_GetPlayerByCharacter = MakeReturnHook(hGd, "CTerrorPlayer::GetPlayerByCharacter",
                                                Hook_GetPlayerByCharacter);
    g_hDH_InputKill = MakeHook(hGd, "CBaseEntity::InputKill",
                               Hook_InputKill, false, 0, true, true);

    delete hGd;

    // If the plugin is loaded while a map is already running, OnMapStart has
    // already passed, so scan once more after a short delay.
    if (CleanupEnabled())
        CreateTimer(1.0, Timer_CleanUnnamedPositions, _, TIMER_FLAG_NO_MAPCHANGE);
}

public void OnPluginEnd()
{
    if (g_hDH_SpawnSurvivor != null)
    {
        DHookDisableDetour(g_hDH_SpawnSurvivor, false, Hook_SpawnSurvivor);
        DHookDisableDetour(g_hDH_SpawnSurvivor, true, Hook_SpawnSurvivorPost);
    }

    if (g_hDH_Teleport != null)
        DHookDisableDetour(g_hDH_Teleport, false, Hook_Teleport);

    if (g_hDH_SetPositionEntity != null)
        DHookDisableDetour(g_hDH_SetPositionEntity, false, Hook_SetPositionEntity);

    if (g_hDH_InputTeleport != null)
        DHookDisableDetour(g_hDH_InputTeleport, false, Hook_InputTeleport);

    if (g_hDH_InputRelease != null)
        DHookDisableDetour(g_hDH_InputRelease, false, Hook_InputRelease);

    if (g_hDH_GetPlayerByCharacter != null)
        DHookDisableDetour(g_hDH_GetPlayerByCharacter, false, Hook_GetPlayerByCharacter);

    if (g_hDH_InputKill != null)
        DHookDisableDetour(g_hDH_InputKill, false, Hook_InputKill);
}

bool CleanupEnabled()
{
    return g_cEnable.BoolValue && g_cCleanPositions.BoolValue;
}

public void OnMapStart()
{
    g_bFilterGetPlayerByCharacter = false;
    g_bInCameoSpawn = false;
    g_bCameoMap     = false;

    // detect after all entities have spawned
    RequestFrame(Frame_DetectCameoMap);

    // Unnamed info_survivor_position entities on cameo maps can make extra
    // survivors spawn all over the map; clean them after entity init.
    if (CleanupEnabled())
        CreateTimer(0.2, Timer_CleanUnnamedPositions, _, TIMER_FLAG_NO_MAPCHANGE);
}

/**
 * Check positions created mid-game by point_template or other entities.
 */
public void OnEntityCreated(int entity, const char[] classname)
{
    if (!CleanupEnabled())
        return;

    if (!StrEqual(classname, "info_survivor_position", false))
        return;

    SDKHook(entity, SDKHook_SpawnPost, OnUnnamedPositionSpawnPost);
}

public void OnUnnamedPositionSpawnPost(int entity)
{
    if (!CleanupEnabled())
        return;

    if (entity <= 0 || entity >= GetMaxEntities() || !IsValidEntity(entity))
        return;

    RemoveIfUnnamedPosition(entity);
}

public Action Timer_CleanUnnamedPositions(Handle timer)
{
    if (!CleanupEnabled())
        return Plugin_Stop;

    for (int entity = 1; entity < GetMaxEntities(); entity++)
    {
        if (!IsValidEntity(entity))
            continue;

        char classname[64];
        if (!GetEntityClassname(entity, classname, sizeof(classname)))
            continue;

        if (!StrEqual(classname, "info_survivor_position", false))
            continue;

        RemoveIfUnnamedPosition(entity);
    }

    return Plugin_Stop;
}

/**
 * Remove only info_survivor_position entities without targetname / SurvivorName.
 * Named start, cameo, rescue, survival, and scavenge positions are preserved.
 */
void RemoveIfUnnamedPosition(int entity)
{
    if (!IsValidEntity(entity))
        return;

    char classname[64];
    if (!GetEntityClassname(entity, classname, sizeof(classname)))
        return;

    if (!StrEqual(classname, "info_survivor_position", false))
        return;

    char targetname[128];
    targetname[0] = '\0';

    if (HasEntProp(entity, Prop_Data, "m_iName"))
        GetEntPropString(entity, Prop_Data, "m_iName", targetname, sizeof(targetname));

    if (targetname[0] != '\0')
        return;

    char survivorName[128];
    survivorName[0] = '\0';

    if (HasEntProp(entity, Prop_Data, "m_survivorName"))
        GetEntPropString(entity, Prop_Data, "m_survivorName", survivorName, sizeof(survivorName));

    if (survivorName[0] == '\0'
        && HasEntProp(entity, Prop_Data, "m_SurvivorName"))
    {
        GetEntPropString(entity, Prop_Data, "m_SurvivorName", survivorName, sizeof(survivorName));
    }

    if (survivorName[0] != '\0')
        return;

    if (g_cDebug.BoolValue)
    {
        float origin[3];
        GetEntPropVector(entity, Prop_Data, "m_vecOrigin", origin);
        PrintToServer("%s removed unnamed position ent=%d origin=%.1f %.1f %.1f",
                      LOG_TAG, entity, origin[0], origin[1], origin[2]);
    }

    AcceptEntityInput(entity, "Kill");
}

/**
 * Detects whether cameo isolation is enabled for this map
 *
 * Only the map's own original generation is checked: L4D2_GetSurvivorSetMap()
 * returning 2 enables it; any other value or an unavailable native does not
 * intervene (e.g. L4D1 maps use the L4D1 character selector).
 */
public void Frame_DetectCameoMap()
{
    int mapSet = GetMapSurvivorSet();
    g_bCameoMap = (mapSet == 2);

    if (g_cDebug.BoolValue)
        PrintToServer("%s map generation=%s: %s", LOG_TAG,
                      mapSet == 1 ? "L4D1" : (mapSet == 2 ? "L4D2" : "unknown"),
                      g_bCameoMap ? "cameo isolation enabled" : "not an L4D2 map, allowing everything");
}

/**
 * Create and enable the detour
 *
 * @param hasEntityParam true = the target function has 1 CBaseEntity parameter (position entity)
 * @param intParams      number of trailing plain int / pointer parameters to declare
 * @param objectPtrParam true = append an inputdata_t& ObjectPtr parameter
 * @param optional       true = do not log a missing signature as an error
 *
 * None of this plugin's callbacks read vector pointers, avoiding crashes from invalid pointers;
 * therefore vector parameters are declared as plain ints, and only the inputdata_t& parameters that are actually read use ObjectPtr.
 */
Handle MakeHook(GameData hGd, const char[] sigName, DHookCallback cb, bool hasEntityParam, int intParams = 0, bool objectPtrParam = false, bool optional = false)
{
    Handle h = DHookCreateDetour(Address_Null, CallConv_THISCALL, ReturnType_Void,
                                 ThisPointer_CBaseEntity);
    if (h == null || !DHookSetFromConf(h, hGd, SDKConf_Signature, sigName))
    {
        if (!optional)
            LogError("%s signature not found: %s", LOG_TAG, sigName);
        else if (g_cDebug.BoolValue)
            PrintToServer("%s optional signature missing: %s", LOG_TAG, sigName);

        return null;
    }

    // ★ parameters must be registered before EnableDetour;
    //   the parameter count must match the original function, otherwise DHooks cannot locate the return address.
    if (hasEntityParam)
        DHookAddParam(h, HookParamType_CBaseEntity);
    if (objectPtrParam)
        DHookAddParam(h, HookParamType_ObjectPtr);
    for (int i = 0; i < intParams; i++)
        DHookAddParam(h, HookParamType_Int);

    if (!DHookEnableDetour(h, false, cb))
    {
        LogError("%s failed to enable: %s", LOG_TAG, sigName);
        return null;
    }

    if (g_cDebug.BoolValue)
        PrintToServer("%s hooked %s", LOG_TAG, sigName);

    return h;
}

// ============================================================================
// ① Cameo spawn: set a transient flag (no interception → guardian characters spawn as usual, performance preserved)
// ============================================================================
/**
 * Static cdecl detour returning an int (GetPlayerByCharacter).
 * Kept separate from the thiscall/void MakeHook so the return type and parameters match.
 */
Handle MakeReturnHook(GameData hGd, const char[] sigName, DHookCallback cb)
{
    Handle h = DHookCreateDetour(Address_Null, CallConv_CDECL, ReturnType_Int,
                                 ThisPointer_Ignore);
    if (h == null || !DHookSetFromConf(h, hGd, SDKConf_Signature, sigName))
    {
        LogError("%s signature not found: %s", LOG_TAG, sigName);
        return null;
    }

    DHookAddParam(h, HookParamType_Int);

    if (!DHookEnableDetour(h, false, cb))
    {
        LogError("%s failed to enable: %s", LOG_TAG, sigName);
        return null;
    }

    return h;
}

/**
 * During InputSpawnSurvivor, GetPlayerByCharacter returns only team 4 guardians.
 */
public MRESReturn Hook_GetPlayerByCharacter(DHookReturn hReturn, DHookParam hParams)
{
    if (!g_cEnable.BoolValue || !g_bFilterGetPlayerByCharacter || !g_bCameoMap || hParams == null)
        return MRES_Ignored;

    int charType = hParams.Get(1);
    if (charType < 4 || charType > 7)
        return MRES_Ignored;

    int guardian = FindGuardianByCharacter(charType);
    Address guardianAddr = (guardian > 0) ? GetEntityAddress(guardian) : Address_Null;
    DHookSetReturn(hReturn, guardianAddr);

    if (g_cDebug.BoolValue)
        PrintToServer("%s GetPlayerByCharacter(%d) -> idx=%d addr=%x",
                      LOG_TAG, charType, guardian, guardianAddr);

    return MRES_Supercede;
}

int FindGuardianByCharacter(int charType)
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || GetClientTeam(i) != TEAM_GUARDIAN)
            continue;

        if (HasEntProp(i, Prop_Send, "m_survivorCharacter")
            && GetEntProp(i, Prop_Send, "m_survivorCharacter") == charType)
            return i;
    }

    return 0;
}

public MRESReturn Hook_SpawnSurvivor(int pThis, DHookParam hParams)
{
    if (!g_cEnable.BoolValue)
        return MRES_Ignored;

    g_bInCameoSpawn = true;
    g_bFilterGetPlayerByCharacter = true;

    if (g_cDebug.BoolValue)
        PrintToServer("%s cameo spawn started (ent=%d, filtering GetPlayerByCharacter)", LOG_TAG, pThis);

    return MRES_Ignored;
}

public MRESReturn Hook_SpawnSurvivorPost(int pThis, DHookParam hParams)
{
    g_bFilterGetPlayerByCharacter = false;
    g_bInCameoSpawn = false;
    return MRES_Ignored;
}

// ============================================================================
// ② Coordinate write inside the spawn: only block "inside the transient flag + survivor team"
//
//    The cameo spawn executes Teleport(the entity playing that character, spawn point).
//    This function is the common exit for all teleports (plugin TeleportEntity goes through here too),
//    so only intercept inside the transient flag; everything outside the flag passes through.
// ============================================================================
public MRESReturn Hook_Teleport(int pThis, DHookParam hParams)
{
    if (!g_cEnable.BoolValue || !g_bInCameoSpawn || !IsSurvivorClient(pThis))
        return MRES_Ignored;

    if (g_cDebug.BoolValue)
        PrintToServer("%s blocked cameo spawn teleport: %s=%d",
                      LOG_TAG, IsFakeClient(pThis) ? "bot" : "player", pThis);

    return MRES_Supercede;
}

// ============================================================================
// ③ Positioning choke point: only block "cameo position + survivor team"
//
//    Interception effect: no teleport, no input lock, no invulnerability flags.
// ============================================================================
public MRESReturn Hook_SetPositionEntity(int pThis, DHookParam hParams)
{
    if (!g_cEnable.BoolValue || !g_bCameoMap || !IsSurvivorClient(pThis) || hParams == null)
        return MRES_Ignored;

    // the engine uses NULL to clear the position, must pass through
    if (DHookIsNullParam(hParams, 1))
        return MRES_Ignored;

    int pos = hParams.Get(1);
    if (pos <= 0)
        return MRES_Ignored;

    char name[64];
    GetEntPropString(pos, Prop_Data, "m_iName", name, sizeof(name));

    if (!IsCameoStation(name))
        return MRES_Ignored;

    if (g_cDebug.BoolValue)
        PrintToServer("%s blocked cameo positioning: %s=%d position=%s",
                      LOG_TAG, IsFakeClient(pThis) ? "bot" : "player", pThis, name);

    return MRES_Supercede;
}

// ============================================================================
// ④ Position input: only intercept for the survivor team (avoids both teleport and pose freeze)
//
//    this is the player entity, so the team can be distinguished; guardians (team 4) pass through here,
//    keeping their teleport and pose. Cancelling the pose at the position entity level would wrongly hit guardians.
// ============================================================================
public MRESReturn Hook_InputTeleport(int pThis, DHookParam hParams)
{
    if (!g_cEnable.BoolValue || !g_bCameoMap || !IsSurvivorClient(pThis))
        return MRES_Ignored;

    char station[128];
    bool haveStation = GetInputStation(hParams, station, sizeof(station));

    if (g_cDebug.BoolValue)
        PrintToServer("%s blocked position input: %s=%d position=%s",
                      LOG_TAG, IsFakeClient(pThis) ? "bot" : "player", pThis,
                      haveStation ? station : "(read failed)");

    // Map inputs such as !zoey only hit the survivor found by GetPlayerByCharacter.
    // Block the survivor and replay the same input to the same-character guardian.
    if (haveStation && IsCameoStation(station))
        ReplayCameoToGuardians(pThis, station, false);

    return MRES_Supercede;
}

/**
 * ⑥ Engine CBaseEntity::InputKill cleanup.
 *
 * The map sends only one Kill when clearing an L4D1 cameo guardian.
 * If a same-character team 2 survivor is found first, the original cleanup stops
 * on that survivor. Intercept at InputKill and clear the same-character guardian
 * in the same frame.
 */
public MRESReturn Hook_InputKill(int pThis, DHookParam hParams)
{
    if (!g_cEnable.BoolValue || !g_bCameoMap)
        return MRES_Ignored;

    // InputKill is also used by RemoveEntity on weapons/entities; their index can
    // be far above MaxClients, so validate the range before calling IsClientInGame.
    if (pThis < 1 || pThis > MaxClients)
        return MRES_Ignored;

    if (!IsClientInGame(pThis) || GetClientTeam(pThis) != 2)
        return MRES_Ignored;

    if (!HasEntProp(pThis, Prop_Send, "m_survivorCharacter"))
        return MRES_Ignored;

    int charType = GetEntProp(pThis, Prop_Send, "m_survivorCharacter");
    if (charType < 4 || charType > 7)
        return MRES_Ignored;

    int guardian = FindGuardianByCharacter(charType);

    if (guardian > 0)
    {
        // Kick the guardian immediately in the same frame, without waiting for the next frame or round.
        KickClient(guardian, "CBaseEntity::InputKill()");

        if (g_cDebug.BoolValue)
            PrintToServer("%s blocked InputKill: %N, clearing guardian %N (char=%d)",
                          LOG_TAG, pThis, guardian, charType);
    }
    else if (g_cDebug.BoolValue)
    {
        PrintToServer("%s blocked InputKill: %N (char=%d, no same-character guardian)",
                      LOG_TAG, pThis, charType);
    }

    return MRES_Supercede;
}

// ============================================================================
// ⑤ Release position input: only intercept the survivor team, then replay to the same-character guardian
// ============================================================================
public MRESReturn Hook_InputRelease(int pThis, DHookParam hParams)
{
    if (!g_cEnable.BoolValue || !g_bCameoMap || !IsSurvivorClient(pThis))
        return MRES_Ignored;

    if (g_cDebug.BoolValue)
        PrintToServer("%s blocked release position input: %s=%d",
                      LOG_TAG, IsFakeClient(pThis) ? "bot" : "player", pThis);

    ReplayCameoToGuardians(pThis, "", true);
    return MRES_Supercede;
}

/**
 * Read the TeleportToSurvivorPosition station name from inputdata_t.
 *
 * 2243 Linux reverse engineering:
 *   if (*(int *)(inputdata + 24) == 2 && *(void **)(inputdata + 8))
 *       name = *(char **)(inputdata + 8);
 *
 * The parameter is inputdata_t& and DHooks passes it as ObjectPtr, so read
 * the struct offsets instead of dereferencing an invalid pointer.
 */
bool GetInputStation(DHookParam hParams, char[] station, int maxlen)
{
    if (hParams == null || maxlen < 2)
        return false;

    int type = DHookGetParamObjectPtrVar(hParams, 1, 24, ObjectValueType_Int);
    int strPtr = DHookGetParamObjectPtrVar(hParams, 1, 8, ObjectValueType_Int);
    if (type != 2 || strPtr == 0)
        return false;

    Address p = view_as<Address>(strPtr);
    for (int i = 0; i < maxlen - 1; i++)
    {
        int c = LoadFromAddress(p + view_as<Address>(i), NumberType_Int8);
        station[i] = c;
        if (c == 0)
            return i > 0;
    }

    station[maxlen - 1] = '\0';
    return true;
}

/**
 * Replay a cameo input to the same-character guardian.
 *
 * Team 4 cameo bots share m_survivorCharacter with team 2 survivors; match by
 * character index first, then fall back to the model path when the property is
 * missing or the character index does not match.
 */
void ReplayCameoToGuardians(int survivor, const char[] station, bool release)
{
    int charIdx = -1;
    if (HasEntProp(survivor, Prop_Send, "m_survivorCharacter"))
        charIdx = GetEntProp(survivor, Prop_Send, "m_survivorCharacter");

    char survivorModel[PLATFORM_MAX_PATH];
    GetClientModel(survivor, survivorModel, sizeof(survivorModel));

    for (int i = 1; i <= MaxClients; i++)
    {
        if (i == survivor || !IsClientInGame(i) || GetClientTeam(i) != TEAM_GUARDIAN)
            continue;

        bool match = false;
        if (charIdx >= 0 && HasEntProp(i, Prop_Send, "m_survivorCharacter"))
            match = (GetEntProp(i, Prop_Send, "m_survivorCharacter") == charIdx);

        if (!match && survivorModel[0] != '\0')
        {
            char guardianModel[PLATFORM_MAX_PATH];
            GetClientModel(i, guardianModel, sizeof(guardianModel));
            match = StrEqual(guardianModel, survivorModel, false);
        }

        if (!match)
            continue;

        // Do not call AcceptEntityInput inside a DHooks detour: it re-enters the
        // engine I/O queue and can break DHooks' return-address validation.
        // Queue the replay until after the original function returns.
        DataPack dp = new DataPack();
        dp.WriteCell(i);
        dp.WriteCell(release ? 1 : 0);
        dp.WriteString(station);
        CreateTimer(0.0, Timer_ReplayGuardian, dp, TIMER_DATA_HNDL_CLOSE);
    }
}

/**
 * Replay the guardian input one frame later.
 * Never call AcceptEntityInput directly inside a DHooks Pre detour.
 */
public Action Timer_ReplayGuardian(Handle timer, Handle hData)
{
    DataPack dp = view_as<DataPack>(hData);
    dp.Reset();

    if (!g_cEnable.BoolValue)
        return Plugin_Stop;

    int guardian = dp.ReadCell();
    bool release = (dp.ReadCell() != 0);
    char station[128];
    dp.ReadString(station, sizeof(station));

    if (guardian <= 0 || guardian > MaxClients
        || !IsClientInGame(guardian)
        || GetClientTeam(guardian) != TEAM_GUARDIAN)
    {
        return Plugin_Stop;
    }

    if (release)
    {
        // The engine's InputReleaseFromSurvivorPosition performs both steps:
        //   1. SetPlayerPositionEntity(NULL) removes the position lock
        //   2. CTerrorPlayerAnimState::CancelCustomSequence() clears the frozen pose
        // Use the full engine input so the pose is not left behind.
        AcceptEntityInput(guardian, "ReleaseFromSurvivorPosition", 0, 0);

        if (g_cDebug.BoolValue)
            PrintToServer("%s replayed release position: guardian=%d", LOG_TAG, guardian);
    }
    else if (station[0] != '\0')
    {
        SetVariantString(station);
        AcceptEntityInput(guardian, "TeleportToSurvivorPosition", 0, 0);
        if (g_cDebug.BoolValue)
            PrintToServer("%s replayed position input: guardian=%d position=%s", LOG_TAG, guardian, station);
    }

    return Plugin_Stop;
}

// ============================================================================
// Utilities
// ============================================================================

/**
 * Whether this is a client entity on the survivor team (human or bot)
 *
 * Guardian characters belong to team 4, so they are unaffected by this plugin.
 */
bool IsSurvivorClient(int ent)
{
    return (ent >= 1 && ent <= MaxClients
            && IsClientInGame(ent) && GetClientTeam(ent) == TEAM_SURVIVOR);
}

/**
 * Whether this is an L4D1 cameo position
 *
 * Official maps: zoey_start / louis_start / francis_start / *_station / *_outro
 * Third-party maps: returns false when the position name contains no character name (e.g. *fall), so their scripted teleports are unaffected
 */
bool IsCameoStation(const char[] name)
{
    if (name[0] == '\0')
        return false;

    return StrContains(name, "zoey", false) != -1
        || StrContains(name, "louis", false) != -1
        || StrContains(name, "francis", false) != -1
        || StrContains(name, "bill", false) != -1;
}
