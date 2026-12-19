/**
 * ============================================================================
 *  [L4D2] Cameo Isolation
 * ============================================================================
 *
 * Author      : DeepSeek | Easy
 * Version     : 1.1.3
 * Dependencies: dhooks
 *
 * ----------------------------------------------------------------------------
 *  Why this plugin is needed
 * ----------------------------------------------------------------------------
 *  L4D2's The Passing cameo system spawns Bill / Zoey / Louis / Francis
 *  and places these "guardian" characters at scripted positions for frozen
 *  performances.
 *
 *  When the server lets survivor players play these characters, the cameo
 *  system uses "GetPlayerByCharacter()" to find the **survivor** playing that
 *  character and treats that survivor as the performance target: teleport,
 *  disable control, and even freeze them into a scripted pose.
 *
 *  This plugin separates "performance entities" from the "survivor team":
 *    - Survivors (team 2, including bots) -> unaffected by cameo performances
 *    - Guardians / cameo bots (team 4) -> performance fully preserved
 *
 * ----------------------------------------------------------------------------
 *  How it works (by interception point)
 * ----------------------------------------------------------------------------
 *  (0) Dynamic cameo context (1.1.x core)
 *       The engine's CTerrorPlayer::GetPlayerByCharacter scans only by
 *       m_survivorCharacter in slot order and returns the first matching
 *       player; it does not distinguish team 2 from team 4. Once a map has
 *       both a survivor and a guardian of the same character, !zoey will
 *       often select the survivor.
 *
 *       This plugin no longer uses the blanket "map generation -> intercept
 *       all L4D1 selectors" logic. Instead it maintains per-character dynamic
 *       context; any one of the following means a cameo performance:
 *         - CL4D1SurvivorSpawn::InputSpawnSurvivor has executed (read m_character)
 *         - a team 4 guardian of the same character currently exists
 *         - the map contains an info_l4d1_survivor_spawn for that character
 *           (static or created mid-map)
 *       When none of the three is present, L4D1 character names are treated as
 *       ordinary survivor selectors from custom maps -> pass through.
 *       SpawnSurvivor entities can be created mid-map by templates/scripts
 *       (tracked via OnEntityCreated), so scanning only at map start is not
 *       enough. When the entity exists but has not fired yet, or the guardian
 *       is no longer present after firing, keeping cameo context prevents map
 *       cleanup outputs (e.g. the !zoey Kill at the start of c6m3_port) from
 *       hitting team 2 L4D1 survivors by mistake.
 *
 *  (1) Cameo spawn   CL4D1SurvivorSpawn::InputSpawnSurvivor
 *       AddSurvivorBot(ch)                     creates the guardian (team 4)
 *       GetPlayerByCharacter(ch) -> Teleport   teleports the player away if a
 *                                              survivor occupies that character
 *       -> while this runs, make GetPlayerByCharacter return only team 4
 *          guardians, and block Teleport to survivors (without stopping bot
 *          creation); at the same time record that character as entering
 *          cameo context
 *
 *  (2) Selector entry   CGlobalEntityList::FindEntityProcedural
 *       (FindEntityByName eventually routes ! names here; direct calls to
 *        Procedural also pass through)
 *       When map entity outputs, point_viewcontrol_survivor Enable parameters,
 *       etc. resolve !zoey/!louis/!francis:
 *         - cameo context + guardian present -> return the guardian
 *         - cameo context + guardian gone -> return NULL (never fall back to
 *           team 2)
 *         - no cameo context -> pass through; the native code finds the team 2
 *           survivor
 *       Only the map selector entry is intercepted; global GetPlayerByCharacter
 *       is not replaced, so engine logic that looks up players directly by
 *       character (CItemDefibrillator, the director, death models, etc.) is
 *       unaffected.
 *
 *  (3) Positioning choke point   CTerrorPlayer::SetPlayerPositionEntity
 *       Teleport(station position) / EnableControl(false) / flags |= 0x77B
 *       -> skip the whole function when cameo context + cameo station +
 *          survivor team
 *
 *  (4) Station input   CTerrorPlayer::InputTeleportToSurvivorPosition
 *       SetPlayerPositionEntity(station)         see (3)
 *       SetCustomSequence(station animation)     frozen pose
 *       -> team 2 input inside cameo context: skip for a cameo station name
 *          and replay to the same-character guardian; pass through for a
 *          non-cameo station name (may be a slot plugin/custom-map teleport of
 *          team 2); pass through outright without cameo context
 *
 *  (5) Release-from-station input   CTerrorPlayer::InputReleaseFromSurvivorPosition
 *       -> skip team 2 input inside cameo context and replay to the guardian;
 *          pass through without context
 *
 *  (6) Cleanup input   CBaseEntity::InputKill
 *       -> block the hit on team 2 inside cameo context and kick the
 *          same-character guardian in the same frame; pass through without
 *          context (allowing the map to clean up team 2 L4D1 characters)
 *
 *  (7) Unnamed positions   info_survivor_position
 *       -> clean positions without targetname / SurvivorName and keep named
 *          positions
 *          In 2243 the actual datamap field name for SurvivorName is
 *          m_iszSurvivorName; 1.1.2 fixed the read (previously m_survivorName
 *          was read by mistake, which deleted starting positions that only set
 *          SurvivorName and caused wrong positions after a wipe/restart on
 *          saltwell_3_d).
 *
 *  Cameo context is recorded per character and stays valid for the whole map,
 *  so elevator/ending teleports long after spawn are still recognized; and
 *  once the guardian is removed, it does not fall back and hit team 2.
 *
 * ----------------------------------------------------------------------------
 *  Criteria
 * ----------------------------------------------------------------------------
 *  1. Map generation is not read and Left4DHooks is not required; actual
 *     interception relies only on per-character dynamic evidence, so it is not
 *     limited by map-generation API timing, and initial map cleanup outputs
 *     also take effect immediately.
 *
 *  2. Per character (the actual criterion): whether that L4D1 character has
 *     entered cameo context
 *       Fallback order: SpawnSurvivor executed -> team 4 guardian present ->
 *       map contains an info_l4d1_survivor_spawn entity.
 *       Yes -> selectors and inputs target only/prefer team 4 guardians
 *       No  -> L4D1 character names are treated as ordinary survivor selectors
 *              and team 2 is passed through
 *
 * ----------------------------------------------------------------------------
 *  CVar
 * ----------------------------------------------------------------------------
 *  l4d2_cameo_enable                  0/1   Master switch (default 1)
 *  l4d2_cameo_debug                   0/1   Debug logging (default 0)
 *  l4d2_cameo_clean_unnamed_positions 0/1   Clean unnamed info_survivor_position (default 1)
 *  l4d2_cameo_spawn_entity_hint       0/1   Treat info_l4d1_survivor_spawn as cameo context hints (default 1)
 *  l4d2_cameo_selector_mapping        0/1   Redirect map !L4D1 selectors to guardians (default 1; turn off for troubleshooting)
 *
 * ----------------------------------------------------------------------------
 *  Development notes (pitfalls hit during implementation; read before editing)
 * ----------------------------------------------------------------------------
 *  1) !zoey / !louis / !francis / !bill are not targetnames
 *       CGlobalEntityList::FindEntityProcedural goes through
 *       GetCharacterFromName -> CTerrorPlayer::GetPlayerByCharacter, which
 *       returns the "player/bot currently playing that character". Clearing
 *       targetname has no effect.
 *
 *  2) CBaseEntity::Teleport's origin parameter may not be a valid pointer
 *       Dereferencing it with DHookParam.GetVector crashes the server.
 *       -> This plugin's Teleport callback reads no parameters.
 *
 *  3) CDirector is not an entity (it is a global singleton)
 *       Hooking CDirector functions requires ThisPointer_Address; using
 *       ThisPointer_CBaseEntity treats it as an entity and resolves an index,
 *       which crashes.
 *       -> This plugin does not hook any CDirector function.
 *
 *  4) DHookAddParam must be called before DHookEnableDetour
 *       The wrong order reports "Invalid param number 1 max params is 0".
 *
 *  5) SetPlayerPositionEntity(player, NULL) is a valid call (releases position)
 *       Check for null with DHookIsNullParam before reading parameters.
 *
 *  6) Do not cancel the pose at the "position entity" layer
 *       That layer cannot see the victim's team and would cancel guardian
 *       (team 4) poses too. Interception must happen at the "player entity"
 *       layer.
 *
 *  7) Windows InputReleaseFromSurvivorPosition has one inputdata_t& parameter
 *       Registering 0 parameters makes DHooks fail to locate the return
 *       address.
 *
 *  8) Use the engine's full ReleaseFromSurvivorPosition input
 *       It runs both SetPlayerPositionEntity(NULL) and CancelCustomSequence();
 *       calling only SetPlayerPositionEntity leaves the guardian in its frozen
 *       pose.
 *
 *  9) InputKill is also used by RemoveEntity on non-client entities
 *       Check 1 <= entity <= MaxClients before calling IsClientInGame().
 *
 *  10) CTerrorPlayer::GetPlayerByCharacter does not distinguish teams
 *       It finds the first m_survivorCharacter match by client slot order; a
 *       team 2 L4D1 survivor may precede a team 4 guardian. Map selectors must
 *       therefore be directed by cameo context at the FindEntityProcedural
 *       layer; the engine cannot be assumed to pick the guardian itself.
 *
 *  11) Do not globally replace GetPlayerByCharacter outside the spawn window
 *       CItemDefibrillator, the director (JoinNewPlayer/TakeOver/SwapTeams),
 *       CSurvivorDeathModel, GoAwayFromKeyboard, etc. look up players directly
 *       by character; a global replacement could misclassify team 2 L4D1
 *       survivors as guardians.
 *
 *  12) info_l4d1_survivor_spawn is not guaranteed to exist at map start, and
 *      its presence does not mean it has fired
 *       Templates/scripts can create it mid-map; untriggered placeholder
 *       entities may also persist. This plugin uses all of: OnEntityCreated/
 *       SpawnPost tracking for the entity (read m_character, fall back to
 *       targetname), recording SpawnSurvivor events, and scanning actual
 *       team 4 guardians. When the entity exists but has not fired, or the
 *       guardian is gone, it conservatively treats the character as being in
 *       cameo context so map-start cleanup outputs (c6m3_port's !zoey/!francis/
 *       !louis Kill) do not hit team 2.
 *
 *  13) After a Pre hook on InputTeleport returns Supercede, other plugins'
 *      Post hooks on that function may still run; Post observers such as the
 *      slot mirror must therefore check for themselves whether the input
 *      actually executed / whether the target was a cameo target, instead of
 *      treating the current coordinates as the teleport destination.
 *
 *  14) L4D2_GetSurvivorSetMap is not called
 *       Map generation is not used anywhere in this plugin; actual interception
 *       relies entirely on dynamic cameo evidence (SpawnSurvivor / team 4
 *       guardian / info_l4d1_survivor_spawn). That native depends on
 *       Left4DHooks map addresses being ready; when Left4DHooks is not ready
 *       or missing, the call throws an exception and aborts the callback, so
 *       the call and dependency were removed entirely as of 1.1.3.
 *
 *  15) Do not call FindEntityByClassname inside DHooks callbacks to scan entities
 *       This plugin scans info_l4d1_survivor_spawn in OnEntityCreated,
 *       OnMapStart, and OnPluginStart, caching results in g_bCameoChar;
 *       selector/input callbacks read only the cache and client state, avoiding
 *       re-entrant entity queries. Also, the slot mirror already detours
 *       FindEntityByName, so this plugin hooks FindEntityProcedural instead,
 *       avoiding stacked detours on the same function from two plugins.
 *
 * ----------------------------------------------------------------------------
 *  Compatibility
 * ----------------------------------------------------------------------------
 *  The signatures used by this plugin target server build 2243; Linux relies
 *  on symbols, Windows on signatures. gamedata must contain the
 *  FindEntityProcedural Functions entry (added in 1.1.x). The inputdata_t
 *  field offsets (+8 / +24) follow the 2243 implementation and must be
 *  re-verified across versions.
 * ============================================================================
 */

#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <dhooks>
#include <sdktools>
#include <sdkhooks>

#define PLUGIN_VERSION "1.1.3"

#define LOG_TAG        "[CameoIsolation]"
#define TEAM_SURVIVOR  2
#define TEAM_GUARDIAN 4

ConVar g_cEnable;
ConVar g_cDebug;
ConVar g_cCleanPositions;
ConVar g_cSpawnHint;
ConVar g_cSelectorMapping;

Handle g_hDH_SpawnSurvivor;        // (1) Cameo spawn
Handle g_hDH_Teleport;             // (2) Coordinate write inside spawn
Handle g_hDH_SetPositionEntity;    // (3) Positioning choke point
Handle g_hDH_InputTeleport;        // (4) Station input
Handle g_hDH_InputRelease;         // (5) Release-from-station input
Handle g_hDH_GetPlayerByCharacter;  // Character -> entity check
Handle g_hDH_InputKill;             // (6) Cleanup input (also kill guardian when a survivor blocks it)
Handle g_hDH_FindEntityProcedural;  // Map !character-name selector entry (FindEntityByName eventually routes ! here)

bool   g_bInCameoSpawn;    // Currently executing InputSpawnSurvivor

// Characters whose SpawnSurvivor has fired in this map / that have appeared as
// guardians (4..7).
// Does not depend on info_l4d1_survivor_spawn existing at map start (it can be
// created mid-map by templates/scripts). Used to distinguish:
//   - L4D1 selectors in a cameo map -> target team 4 guardians;
//   - custom maps using L4D1 character names as ordinary survivor selectors ->
//     no cameo context, so pass through team 2.
bool   g_bCameoChar[8];

// Unnamed info_survivor_position cleanup:
// These positions have no targetname / SurvivorName and are often used for
// ordinary survivor spawns. When a cameo map scatters many unnamed positions
// around the map, the extra L4D1 survivors can be spawned at them.

// During InputSpawnSurvivor, let GetPlayerByCharacter see only guardians (team 4).
bool   g_bFilterGetPlayerByCharacter;
public Plugin myinfo =
{
    name        = "[L4D2] Cameo Isolation",
    author      = "DeepSeek | Easy",
    description = "Prevents L4D1 guardian (cameo) performance entities from affecting the survivor team while preserving the guardian performance",
    version     = PLUGIN_VERSION,
    url         = ""
};

public void OnPluginStart()
{
    g_cEnable = CreateConVar("l4d2_cameo_enable", "1",
                             "=== Master switch (0: off | 1: on) === ", FCVAR_NOTIFY, true, 0.0, true, 1.0);

    g_cDebug  = CreateConVar("l4d2_cameo_debug", "0",
                             "=== Debug logging (0: off | 1: on) === ", FCVAR_NOTIFY, true, 0.0, true, 1.0);

    g_cCleanPositions = CreateConVar("l4d2_cameo_clean_unnamed_positions", "1",
                                     "=== Remove unnamed info_survivor_position entities (0: off | 1: on) === ",
                                     FCVAR_NOTIFY, true, 0.0, true, 1.0);

    g_cSpawnHint = CreateConVar("l4d2_cameo_spawn_entity_hint", "1",
                                "=== Treat map info_l4d1_survivor_spawn entities as cameo context hints (0: actual SpawnSurvivor/guardian evidence only | 1: on) === ",
                                FCVAR_NOTIFY, true, 0.0, true, 1.0);

    g_cSelectorMapping = CreateConVar("l4d2_cameo_selector_mapping", "1",
                                      "=== Redirect !L4D1 selectors to guardians in FindEntityProcedural (0: off, input interception/replay kept, for troubleshooting) === ",
                                      FCVAR_NOTIFY, true, 0.0, true, 1.0);

    AutoExecConfig(true, "l4d2_cameo_isolation");

    GameData hGd = new GameData("l4d2_cameo_isolation");
    if (hGd == null)
    {
        LogError("%s failed to load gamedata", LOG_TAG);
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

    // Unified entry for resolving !zoey/!louis/!francis in map output targets,
    // point_viewcontrol_survivor Enable parameters, etc. Directs L4D1 selectors
    // to team 4 only when cameo context exists; passes through otherwise.
    g_hDH_FindEntityProcedural = DHookCreateFromConf(hGd, "CGlobalEntityList::FindEntityProcedural");
    if (g_hDH_FindEntityProcedural == null)
    {
        LogError("%s function config not found: CGlobalEntityList::FindEntityProcedural", LOG_TAG);
    }
    else if (!DHookEnableDetour(g_hDH_FindEntityProcedural, false, Hook_FindEntityProcedural_Pre))
    {
        LogError("%s failed to enable FindEntityProcedural Pre", LOG_TAG);
        g_hDH_FindEntityProcedural = null;
    }

    delete hGd;

    // If the plugin is loaded manually while a map is running, OnMapStart has
    // already passed, so scan once more.
    if (CleanupEnabled())
        CreateTimer(1.0, Timer_CleanUnnamedPositions, _, TIMER_FLAG_NO_MAPCHANGE);

    ResetCameoState();
    MarkGuardianCharacters();
    MarkSpawnEntities();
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

    if (g_hDH_FindEntityProcedural != null)
        DHookDisableDetour(g_hDH_FindEntityProcedural, false, Hook_FindEntityProcedural_Pre);
}

bool CleanupEnabled()
{
    return g_cEnable.BoolValue && g_cCleanPositions.BoolValue;
}

public void OnMapStart()
{
    g_bFilterGetPlayerByCharacter = false;
    g_bInCameoSpawn = false;
    ResetCameoState();
    // Restore cache flags in case spawn/guardian entities were created before
    // OnMapStart; entities created later are still marked by
    // OnEntityCreated/SpawnPost.
    MarkGuardianCharacters();
    MarkSpawnEntities();

    // Unnamed info_survivor_position entities in cameo maps can spawn extra
    // survivors around the map at map start or mid-map; clean them after entity
    // initialization completes.
    if (CleanupEnabled())
        CreateTimer(0.2, Timer_CleanUnnamedPositions, _, TIMER_FLAG_NO_MAPCHANGE);
}

public void OnMapEnd()
{
    // Clear cameo context and spawn-window flags on map change/unload so old-map
    // state does not keep triggering selector mapping or input replay while
    // entities are being cleaned up.
    g_bFilterGetPlayerByCharacter = false;
    g_bInCameoSpawn = false;
    ResetCameoState();
}

/**
 * Records/checks immediately after SpawnPost when a position or guardian spawn
 * point is created mid-game by point_template / other entities.
 */
public void OnEntityCreated(int entity, const char[] classname)
{
    if (StrEqual(classname, "info_l4d1_survivor_spawn", false))
    {
        SDKHook(entity, SDKHook_SpawnPost, OnL4D1SpawnEntitySpawnPost);
        return;
    }

    if (!CleanupEnabled())
        return;

    if (!StrEqual(classname, "info_survivor_position", false))
        return;

    SDKHook(entity, SDKHook_SpawnPost, OnUnnamedPositionSpawnPost);
}

public void OnL4D1SpawnEntitySpawnPost(int entity)
{
    if (!g_cSpawnHint.BoolValue)
        return;

    int charType = GetCameoCharacterFromSpawnEntity(entity);
    if (charType >= 4 && charType <= 7)
    {
        MarkCameoCharacter(charType);
        if (g_cDebug.BoolValue)
            PrintToServer("%s found SpawnSurvivor entity ent=%d -> char=%d (marking cameo context)",
                          LOG_TAG, entity, charType);
    }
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
 * Only cleans info_survivor_position entities without targetname / SurvivorName.
 * Named starts, cameo stations, and rescue/survival/scavenge positions are all
 * kept.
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

    // The actual DT_SurvivorPosition field name in 2243 is m_iszSurvivorName
    // (not m_survivorName/m_SurvivorName). Starting positions in maps such as
    // saltwell_3_d set only SurvivorName and no targetname; previously the
    // field could not be read, so they were misclassified as unnamed and
    // deleted, leaving the map unable to put survivors back at their starting
    // positions after a wipe/restart and even sending them into later scenes.
    if (HasEntProp(entity, Prop_Data, "m_iszSurvivorName"))
    {
        GetEntPropString(entity, Prop_Data, "m_iszSurvivorName", survivorName, sizeof(survivorName));
    }
    else if (HasEntProp(entity, Prop_Data, "m_survivorName"))
    {
        GetEntPropString(entity, Prop_Data, "m_survivorName", survivorName, sizeof(survivorName));
    }
    else if (HasEntProp(entity, Prop_Data, "m_SurvivorName"))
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

void ResetCameoState()
{
    for (int i = 0; i < 8; i++)
        g_bCameoChar[i] = false;
}

void MarkCameoCharacter(int charType)
{
    if (charType >= 4 && charType <= 7)
        g_bCameoChar[charType] = true;
}

/**
 * Scans and records team 4 guardian characters currently in game.
 * Besides the normal SpawnSurvivor path, this also covers delayed creation by
 * templates/scripts and mid-map plugin loading.
 */
void MarkGuardianCharacters()
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || GetClientTeam(i) != TEAM_GUARDIAN)
            continue;

        if (HasEntProp(i, Prop_Send, "m_survivorCharacter"))
            MarkCameoCharacter(GetEntProp(i, Prop_Send, "m_survivorCharacter"));
    }
}

/**
 * Reads the target character of an info_l4d1_survivor_spawn.
 * Prefers the datamap m_character; falls back to targetname
 * (bill/zoey/francis/louis) when unavailable.
 */
int GetCameoCharacterFromSpawnEntity(int entity)
{
    if (entity <= 0 || !IsValidEntity(entity))
        return -1;

    int charType = -1;
    if (HasEntProp(entity, Prop_Data, "m_character"))
        charType = GetEntProp(entity, Prop_Data, "m_character");

    if (charType >= 4 && charType <= 7)
        return charType;

    char name[64];
    name[0] = '\0';
    if (HasEntProp(entity, Prop_Data, "m_iName"))
        GetEntPropString(entity, Prop_Data, "m_iName", name, sizeof(name));

    if (StrEqual(name, "bill", false) || StrEqual(name, "namvet", false))
        return 4;
    if (StrEqual(name, "zoey", false) || StrEqual(name, "teengirl", false))
        return 5;
    if (StrEqual(name, "francis", false) || StrEqual(name, "biker", false))
        return 6;
    if (StrEqual(name, "louis", false) || StrEqual(name, "manager", false))
        return 7;

    return -1;
}

/**
 * Records the characters of all info_l4d1_survivor_spawn entities in the map.
 * Even if SpawnSurvivor has not fired yet, these entities indicate that the map
 * plans to perform that L4D1 character; this protects early/mid-map !zoey
 * cleanup outputs from hitting team 2 before the guardian spawns.
 */
void MarkSpawnEntities()
{
    if (!g_cSpawnHint.BoolValue)
        return;

    int entity = -1;
    while ((entity = FindEntityByClassname(entity, "info_l4d1_survivor_spawn")) != -1)
    {
        int charType = GetCameoCharacterFromSpawnEntity(entity);
        if (charType >= 4 && charType <= 7)
            MarkCameoCharacter(charType);
    }
}

/**
 * Whether this team 2 survivor is in cameo context:
 *   - this map has fired SpawnSurvivor for that character; or
 *   - this map contains an info_l4d1_survivor_spawn for that character (hint); or
 *   - a team 4 guardian of the same character currently exists.
 * If none holds, the map's L4D1 character names are ordinary survivor selectors
 * (custom map) and should pass through.
 * Note: only cached flags are checked here; entity lists are not scanned inside
 * DHooks callbacks to avoid re-entrant entity queries.
 */
bool HasCameoContextForClient(int client)
{
    if (!IsSurvivorClient(client))
        return false;

    if (!HasEntProp(client, Prop_Send, "m_survivorCharacter"))
        return false;

    int charType = GetEntProp(client, Prop_Send, "m_survivorCharacter");
    if (charType < 4 || charType > 7)
        return false;

    if (g_bCameoChar[charType])
        return true;

    if (FindGuardianByCharacter(charType) > 0)
    {
        MarkCameoCharacter(charType);
        return true;
    }

    return false;
}

/**
 * Creates and enables a detour
 *
 * @param hasEntityParam true = target function has 1 CBaseEntity parameter (position entity)
 * @param intParams      number of additional plain int / pointer parameters
 * @param objectPtrParam true = append an ObjectPtr parameter for inputdata_t&
 * @param optional       true = do not log a missing signature as an error
 *
 * None of this plugin's callbacks read vector pointers, avoiding crashes from
 * invalid pointers; vector parameters are therefore declared as plain int, and
 * only inputdata_t& that is actually read uses ObjectPtr.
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

    // IMPORTANT: parameters must be registered before EnableDetour;
    //   the parameter count must match the original function, otherwise DHooks
    //   cannot locate the return address.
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
// (1) Cameo spawn: set a temporary flag (no interception -> the guardian
//     character spawns as usual and the performance is preserved)
// ============================================================================
/**
 * Static cdecl detour returning int (GetPlayerByCharacter).
 * Kept separate from MakeHook's thiscall/void version to avoid parameter/return
 * type mismatches.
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
 * Resolves a map !character-name selector into an L4D1 character enum (4..7).
 * Only the four L4D1 characters are handled; !self/!activator/... and L4D2
 * character names return -1.
 */
int GetL4D1CharacterFromSelector(const char[] name)
{
    if (StrEqual(name, "bill", false) || StrEqual(name, "namvet", false))
        return 4;
    if (StrEqual(name, "zoey", false) || StrEqual(name, "teengirl", false))
        return 5;
    if (StrEqual(name, "francis", false) || StrEqual(name, "biker", false))
        return 6;
    if (StrEqual(name, "louis", false) || StrEqual(name, "manager", false))
        return 7;

    return -1;
}

/**
 * When map output targets, point_viewcontrol_survivor Enable parameters, etc.
 * resolve !zoey/!louis/!francis: FindEntityByName eventually routes ! names to
 * CGlobalEntityList::FindEntityProcedural, and engine logic that calls
 * FindEntityProcedural directly also goes through here.
 *
 * This is hooked on FindEntityProcedural rather than FindEntityByName:
 *   - the slot mirror plugin already detours FindEntityByName; two plugins
 *     stacking Function detours on the same function from different gamedata
 *     easily hit DHooks multi-detour/Supercede pitfalls;
 *   - the final entry that actually resolves ! names also covers map outputs
 *     and view controls, as well as direct callers.
 *
 * Cameo context holds (this map fired SpawnSurvivor for the same character, a
 * guardian has existed, or the character's info_l4d1_survivor_spawn hint exists):
 *   - guardian present -> return the guardian (teleport, view control, SetGlow,
 *     Speak, Kill, etc. all hit the guardian);
 *   - cameo context was entered but no guardian is currently present -> return
 *     NULL, never falling back to hit team 2.
 * No cameo context:
 *   - pass through; native logic finds the team 2 L4D1 survivor (custom maps
 *     treating L4D1 names as ordinary selectors).
 *
 * GetPlayerByCharacter is not globally replaced: CItemDefibrillator, the
 * director, death models, etc. look up players directly by character, and a
 * global replacement could misclassify team 2 L4D1 survivors as guardians.
 */
public MRESReturn Hook_FindEntityProcedural_Pre(DHookReturn hReturn, DHookParam hParams)
{
    if (!g_cEnable.BoolValue || !g_cSelectorMapping.BoolValue || hParams == null || hReturn == null)
        return MRES_Ignored;

    // FindEntityProcedural(name, pSearching, pActivator, pCaller):
    // parameter 1 is szName (there is no pStartEntity as in FindEntityByName).
    if (DHookIsNullParam(hParams, 1))
        return MRES_Ignored;

    char selector[32];
    DHookGetParamString(hParams, 1, selector, sizeof(selector));
    if (selector[0] != '!')
        return MRES_Ignored;

    int charType = GetL4D1CharacterFromSelector(selector[1]);
    if (charType < 4 || charType > 7)
        return MRES_Ignored;

    int guardian = FindGuardianByCharacter(charType);
    if (guardian > 0)
    {
        DHookSetReturn(hReturn, guardian);

        if (g_cDebug.BoolValue)
            PrintToServer("%s cameo selector mapped: %s -> team4=%d",
                          LOG_TAG, selector, guardian);

        return MRES_Supercede;
    }

    if (g_bCameoChar[charType])
    {
        DHookSetReturn(hReturn, -1);    // INVALID_ENT_REFERENCE: no target

        if (g_cDebug.BoolValue)
            PrintToServer("%s cameo selector has no guardian present: %s -> NULL (no fallback to team2)",
                          LOG_TAG, selector);

        return MRES_Supercede;
    }

    if (g_cDebug.BoolValue)
        PrintToServer("%s passing through L4D1 selector: %s (no cameo context)", LOG_TAG, selector);

    return MRES_Ignored;
}

/**
 * During InputSpawnSurvivor, GetPlayerByCharacter returns only team 4 guardians.
 * This way AddSurvivorBot's "does that character already exist" check does not
 * see team 2, and the guardian can be created normally even when the survivor
 * team already has a player of the same character.
 */
public MRESReturn Hook_GetPlayerByCharacter(DHookReturn hReturn, DHookParam hParams)
{
    if (!g_cEnable.BoolValue || !g_bFilterGetPlayerByCharacter || hParams == null || hReturn == null)
        return MRES_Ignored;

    int charType = hParams.Get(1);
    if (charType < 4 || charType > 7)
        return MRES_Ignored;

    int guardian = FindGuardianByCharacter(charType);
    Address guardianAddr = (guardian > 0) ? GetEntityAddress(guardian) : Address_Null;
    DHookSetReturn(hReturn, guardianAddr);

    if (g_cDebug.BoolValue)
        PrintToServer("%s spawn window GetPlayerByCharacter(%d) -> idx=%d",
                      LOG_TAG, charType, guardian);

    return MRES_Supercede;
}

int FindGuardianByCharacter(int charType)
{
    if (charType < 4 || charType > 7)
        return 0;

    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || GetClientTeam(i) != TEAM_GUARDIAN)
            continue;

        if (HasEntProp(i, Prop_Send, "m_survivorCharacter")
            && GetEntProp(i, Prop_Send, "m_survivorCharacter") == charType)
        {
            MarkCameoCharacter(charType);
            return i;
        }
    }

    return 0;
}

public MRESReturn Hook_SpawnSurvivor(int pThis, DHookParam hParams)
{
    if (!g_cEnable.BoolValue)
        return MRES_Ignored;

    // Record the target character of this SpawnSurvivor first; do not depend on
    // the entity existing at map start. Even if guardian creation ultimately
    // fails, the character is already in cameo context for this map, so later
    // L4D1 selectors will not fall back and affect team 2 survivors of the same
    // character.
    int charType = GetCameoCharacterFromSpawnEntity(pThis);
    if (charType >= 4 && charType <= 7)
        MarkCameoCharacter(charType);

    g_bInCameoSpawn = true;
    g_bFilterGetPlayerByCharacter = true;

    if (g_cDebug.BoolValue)
        PrintToServer("%s cameo spawn started (ent=%d, char=%d, filtering GetPlayerByCharacter)",
                      LOG_TAG, pThis, charType);

    return MRES_Ignored;
}

public MRESReturn Hook_SpawnSurvivorPost(int pThis, DHookParam hParams)
{
    if (g_cEnable.BoolValue)
        MarkGuardianCharacters();

    g_bFilterGetPlayerByCharacter = false;
    g_bInCameoSpawn = false;
    return MRES_Ignored;
}

// ============================================================================
// (2) Coordinate write inside spawn: only intercept "temporary flag set +
//     survivor team"
//
//    Cameo spawn executes Teleport(entity playing that character, spawn point).
//    This function is the common exit for all teleports (plugin TeleportEntity
//    goes through here too), so intercept only while the temporary flag is set;
//    pass everything else through.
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
// (3) Positioning choke point: only intercept "cameo context + cameo station +
//     survivor team"
//
//    Effect of interception: no teleport, no control lock, no invulnerability flag.
// ============================================================================
public MRESReturn Hook_SetPositionEntity(int pThis, DHookParam hParams)
{
    if (!g_cEnable.BoolValue || !IsSurvivorClient(pThis) || hParams == null)
        return MRES_Ignored;

    // The engine releases a position with NULL; this must pass through
    if (DHookIsNullParam(hParams, 1))
        return MRES_Ignored;

    int pos = hParams.Get(1);
    if (pos <= 0)
        return MRES_Ignored;

    char name[64];
    GetEntPropString(pos, Prop_Data, "m_iName", name, sizeof(name));

    if (!IsCameoStation(name))
        return MRES_Ignored;

    // Custom maps may use L4D1 names as ordinary survivor selectors and place
    // survivors at stations named after characters. Intercept only when cameo
    // context holds; pass team 2 through when there is no guardian / cameo
    // spawn record.
    if (!HasCameoContextForClient(pThis))
        return MRES_Ignored;

    if (g_cDebug.BoolValue)
        PrintToServer("%s blocked cameo positioning: %s=%d station=%s",
                      LOG_TAG, IsFakeClient(pThis) ? "bot" : "player", pThis, name);

    return MRES_Supercede;
}

// ============================================================================
// (4) Station input: only intercept "survivor team inside cameo context"
//     (avoids both teleport and frozen pose)
//
//    this is the player entity, so it can distinguish teams; guardians (team 4)
//    pass through here, preserving both their teleport and pose. Cancelling the
//    pose at the position entity layer instead would wrongly hit guardians.
// ============================================================================
public MRESReturn Hook_InputTeleport(int pThis, DHookParam hParams)
{
    if (!g_cEnable.BoolValue || !IsSurvivorClient(pThis))
        return MRES_Ignored;

    // Without cameo context, L4D1 selectors are just the map's own ordinary
    // survivor teleports; they must pass through, and must not be cut off
    // blanket-style by map generation.
    if (!HasCameoContextForClient(pThis))
    {
        if (g_cDebug.BoolValue)
            PrintToServer("%s passing through non-cameo station input: %s=%d (no same-character guardian / cameo spawn record)",
                          LOG_TAG, IsFakeClient(pThis) ? "bot" : "player", pThis);
        return MRES_Ignored;
    }

    char station[128];
    bool haveStation = GetInputStation(hParams, station, sizeof(station));

    // The station name is the second criterion: when cameo context holds but
    // the input explicitly points to a non-cameo station, it may be a teleport
    // intentionally sent to team 2 by a custom map/slot plugin (e.g. reverse
    // slot mapping to an L4D1 survivor), and should not be intercepted as a
    // cameo performance. Official cameo stations all contain a character name.
    if (haveStation && station[0] != '\0' && !IsCameoStation(station))
    {
        if (g_cDebug.BoolValue)
            PrintToServer("%s passing through input with non-cameo station name: %s=%d station=%s",
                          LOG_TAG, IsFakeClient(pThis) ? "bot" : "player", pThis, station);
        return MRES_Ignored;
    }

    if (g_cDebug.BoolValue)
        PrintToServer("%s blocked cameo station input: %s=%d station=%s",
                      LOG_TAG, IsFakeClient(pThis) ? "bot" : "player", pThis,
                      haveStation ? station : "(read failed)");

    // The map's !character input only hits the survivor "found first by
    // GetPlayerByCharacter". With a cameo station + cameo context, block the
    // survivor and replay the same input to the same-character guardian so
    // team 4 continues the performance (the guardian may not have been selected
    // natively due to mid-map creation or timing).
    if (haveStation && station[0] != '\0')
        ReplayCameoToGuardians(pThis, station, false);

    return MRES_Supercede;
}

/**
 * (6) Engine CBaseEntity::InputKill cleanup.
 *
 * The map sends only one Kill when cleaning up an L4D1 cameo guardian.
 * If a team 2 survivor of the same character is hit first, the original
 * cleanup stops at the survivor. Inside cameo context: block the team 2 target
 * and also clean up the same-character guardian in the same frame. Without
 * cameo context: pass through, allowing the map to clean up L4D1 characters
 * that are ordinary survivors.
 */
public MRESReturn Hook_InputKill(int pThis, DHookParam hParams)
{
    if (!g_cEnable.BoolValue)
        return MRES_Ignored;

    // InputKill may also be used by RemoveEntity on weapons/entities; those
    // entities may have an index far greater than MaxClients, so range-check first.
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

    // No cameo context: allow the map to Kill team 2 L4D1 characters normally
    // (custom-map support).
    if (guardian <= 0 && !g_bCameoChar[charType])
        return MRES_Ignored;

    if (guardian > 0)
    {
        // Kick the guardian in the same frame; do not defer to the next
        // frame/round.
        KickClient(guardian, "CBaseEntity::InputKill()");

        if (g_cDebug.BoolValue)
            PrintToServer("%s blocked InputKill: %N, also killing guardian %N (char=%d)",
                          LOG_TAG, pThis, guardian, charType);
    }
    else if (g_cDebug.BoolValue)
    {
        PrintToServer("%s blocked InputKill: %N (char=%d, cameo context exists but no guardian present)",
                      LOG_TAG, pThis, charType);
    }

    return MRES_Supercede;
}

// ============================================================================
// (5) Release-from-station input: intercept only for the survivor team inside
//     cameo context, and replay to the same-character guardian
// ============================================================================
public MRESReturn Hook_InputRelease(int pThis, DHookParam hParams)
{
    if (!g_cEnable.BoolValue || !IsSurvivorClient(pThis))
        return MRES_Ignored;

    if (!HasCameoContextForClient(pThis))
    {
        if (g_cDebug.BoolValue)
            PrintToServer("%s passing through non-cameo release input: %s=%d",
                          LOG_TAG, IsFakeClient(pThis) ? "bot" : "player", pThis);
        return MRES_Ignored;
    }

    if (g_cDebug.BoolValue)
        PrintToServer("%s blocked cameo release input: %s=%d",
                      LOG_TAG, IsFakeClient(pThis) ? "bot" : "player", pThis);

    ReplayCameoToGuardians(pThis, "", true);
    return MRES_Supercede;
}

/**
 * Reads the string parameter (station name) of TeleportToSurvivorPosition from
 * inputdata_t.
 *
 * 2243 Linux decompilation:
 *   if (*(int *)(inputdata + 24) == 2 && *(void **)(inputdata + 8))
 *       name = *(char **)(inputdata + 8);
 *
 * The parameter is inputdata_t& and DHooks passes it as ObjectPtr, so
 * DHookGetParamObjectPtrVar is used to read struct offsets and avoid
 * dereferencing a wrong pointer.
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
 * Replays a performance input to guardians of the same character as the survivor.
 *
 * Team 4 cameo bots and team 2 survivors use the same m_survivorCharacter;
 * match by character index first; if the property is missing or the character
 * index does not match, fall back to comparing model paths.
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

        // Do not call AcceptEntityInput directly inside the DHooks detour:
        // it re-enters the engine I/O queue and may make DHooks crash when
        // validating the return address. Delay by one frame and replay to the
        // guardian after the original function returns.
        DataPack dp = new DataPack();
        dp.WriteCell(i);
        dp.WriteCell(release ? 1 : 0);
        dp.WriteString(station);
        CreateTimer(0.0, Timer_ReplayGuardian, dp, TIMER_DATA_HNDL_CLOSE);
    }
}

/**
 * Replays guardian input one frame later.
 * Never call AcceptEntityInput directly in a DHooks Pre detour: the engine
 * processes the input synchronously and enters the detour again, leaving
 * DHooks unable to locate the original function's return address.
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
        // The engine's InputReleaseFromSurvivorPosition does two things:
        //   1. SetPlayerPositionEntity(NULL) releases the position lock
        //   2. CTerrorPlayerAnimState::CancelCustomSequence() cancels the frozen animation
        // Use the engine input directly to avoid releasing only half of it.
        AcceptEntityInput(guardian, "ReleaseFromSurvivorPosition", 0, 0);

        if (g_cDebug.BoolValue)
            PrintToServer("%s replayed release: guardian=%d", LOG_TAG, guardian);
    }
    else if (station[0] != '\0')
    {
        SetVariantString(station);
        AcceptEntityInput(guardian, "TeleportToSurvivorPosition", 0, 0);
        if (g_cDebug.BoolValue)
            PrintToServer("%s replayed station input: guardian=%d station=%s", LOG_TAG, guardian, station);
    }

    return Plugin_Stop;
}

// ============================================================================
// Utilities
// ============================================================================

/**
 * Whether this is a client entity on the survivor team (human or bot)
 *
 * Guardian characters belong to team 4, so they are not affected by this plugin.
 */
bool IsSurvivorClient(int ent)
{
    return (ent >= 1 && ent <= MaxClients
            && IsClientInGame(ent) && GetClientTeam(ent) == TEAM_SURVIVOR);
}

/**
 * Whether this is an L4D1 cameo station
 *
 * Official maps: zoey_start / louis_start / francis_start / *_station / *_outro
 * Custom maps: returns false when the station name has no character name
 * (e.g. *fall), so their scripted teleports are unaffected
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
