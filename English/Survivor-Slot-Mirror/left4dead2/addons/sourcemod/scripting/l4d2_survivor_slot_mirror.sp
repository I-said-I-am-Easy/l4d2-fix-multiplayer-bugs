/**
 * ============================================================================
 *  [L4D2] Survivor Slot Mirror
 * ============================================================================
 *
 * Author    : DeepSeek | Easy
 * Version   : 1.2.10
 * Requires  : dhooks, sdktools, left4dhooks
 *
 * ----------------------------------------------------------------------------
 *  What problem does it solve?
 * ----------------------------------------------------------------------------
 *  Many maps use "character selectors" to move the whole survivor team or control cameras, for example:
 *
 *      point_viewcontrol_survivor view1
 *          OnStartTouch  view1 | Enable | !nick
 *      info_survivor_position mf_sur_pos1
 *          SurvivorName  nick
 *          → map trigger mf_director | ForceSurvivorPositions
 *      !bill | TeleportToSurvivorPosition | billfall
 *
 *  `!name` / `SurvivorName` ultimately resolve through:
 *      CGlobalEntityList::FindEntityByName / FindEntityProcedural
 *        → GetCharacterFromName("bill")      = character 4
 *        → CTerrorPlayer::GetPlayerByCharacter(4)
 *      CDirector::OnForceSurvivorPositions
 *        → CTerrorPlayer::GetCharacterDisplayName compared with SurvivorName
 *
 *  Character enum and correct **counterpart pairing** (matching the Windows 2243 engine's internal mapping and
 *  ConvertCharacter in l4d2_fix_character_mixed):
 *      Nick=0 ↔ Bill=4
 *      Rochelle=1 ↔ Zoey=5
 *      Coach=2 ↔ Louis=7
 *      Ellis=3 ↔ Francis=6
 *
 * ----------------------------------------------------------------------------
 *  Two directions
 * ----------------------------------------------------------------------------
 *  Forward (L4D1 maps only, survivor_set=1):
 *    The map uses L4D1 character selectors while the team contains L4D2 characters (or a mix):
 *      1) GetPlayerByCharacter maps a missing L4D1 character to its L4D2 counterpart survivor;
 *      2) after TeleportToSurvivorPosition fires, teleport another survivor to the same position
 *         a second time by counterpart pairing;
 *      3) (optional, off by default) fill survivors not covered within 0.75 s to the last position,
 *         enabled with l4d2_slotmirror_batch_fill 1; full-team filling is off by default;
 *      4) during ForceSurvivorPositions, GetCharacterDisplayName maps L4D2
 *         survivors to the counterpart/free L4D1 role name so they match L4D1 named positions.
 *      5) after ReleaseFromSurvivorPosition fires, the counterpart survivor placed in a position
 *         by mirroring is released too (otherwise it stays locked by EnableControl(false)).
 *      6) the `AddOutput "origin x y z"` reset at the end of a scene is mirrored to the counterpart too.
 *
 *  Reverse (L4D2 maps only, survivor_set=2):
 *    The map uses L4D2 character selectors (!nick/!rochelle/!coach/!ellis),
 *    L4D2 character names in info_survivor_position SurvivorName, or
 *    point_viewcontrol_survivor Enable !nick and similar, while the team contains L4D1 survivors:
 *      1) build a "map role slot → team 2 survivor" mapping: prefer letting the counterpart character own the slot,
 *         and when the counterpart slot is taken, assign unmapped L4D1 survivors to free role slots;
 *      2) in reverse mode, FindEntityByName resolves map-generation role names to the survivor
 *         that owns the slot (team 2), so point_viewcontrol_survivor Enable,
 *         !name targets from Teleport/Release outputs, point_viewcontrol_multiplayer,
 *         and !name entity outputs all reach L4D1 survivors; the global
 *         GetPlayerByCharacter is not modified, avoiding impact on bot filling, respawning, and other engine logic;
 *      3) during ForceSurvivorPositions, GetCharacterDisplayName returns
 *         the slot role name, letting L4D1 survivors match L4D2-named positions
 *         (including positions the SetViewControl intro camera relies on);
 *      4) reverse counterpart mirroring: when a native L4D2 character owns a slot and its L4D1 counterpart does not
 *         (g_iClientRole=-1), teleporting also mirrors that counterpart to the same position,
 *         giving the same "L4D1 + L4D2" double hit as forward mode; if the counterpart already owns a slot, it is not teleported twice;
 *      5) in reverse mode, the map's native L4D1 character selectors (!zoey/!louis/!francis)
 *         belong to cameo guardian scenes or custom-map logic, so this plugin neither takes them over nor starts a batch;
 *         batches handle only L4D2 selector teleports mapped by this plugin in reverse mode, and the destination must
 *         actually match an info_survivor_position, avoiding dragging the whole team on blocked/failed teleports.
 *      6) protect inputs that semantically should not apply to non-native characters: if CancelCurrentScene
 *         hits a slot survivor that is not a native L4D2 character, send "Cancel" only to its current view entity
 *         and skip the original input and its SceneCancelled voice/response chain; also apply a per-frame
 *         breaker to repeated resolution of the same selector: 10 consecutive frames → mute 60 ticks; 16 times in the same frame →
 *         truncate only the rest of the current frame (recover immediately next frame), avoiding swallowing normal output from
 *         the next stage after trigger-volume re-entry.
 *         Also apply fast suppression (60 ticks) after 4 same-frame CancelCurrentScene inputs on the same target,
 *         sparing normal entity-output selector resolution while quickly breaking elevator response loops.
 *      7) CScene actor names "Coach"/"Mechanic"/"Producer"/"Gambler", etc.:
 *         fall back to the slot survivor when no native L4D2 character exists; keep native behavior when one does.
 *         Note that reverse slot assignment prefers native characters: with 8 characters, L4D1 counterparts do not own slots
 *         and are not directly hit by single-target selectors (teleports mirror per item 4, cameras per item 8).
 *      8) with 8 characters or more than 8 players, mirror single-target actions:
 *         · Camera: no entity cloning. When the map sends Enable to point_viewcontrol_survivor,
 *           the next frame uses the real CSurvivorCamera::InputEnable/Enable to put the L4D1 counterpart
 *           into the same camera (m_hViewEntity, control state, FOV, and internal flags match native),
 *           then the original input returns the camera target to native L4D2; when the original camera receives Disable,
 *           the counterpart is restored immediately through real engine paths
 *           (SetViewEntity(NULL)/EnableControl(true)/ShowViewModel(true)), without depending on whether the camera entity is destroyed later.
 *           If idle takeover/view reset happens mid-scene, CBasePlayer::SetViewEntity is intercepted to point back to the camera. Each
 *           Enable dynamically checks the current team, so survivors added mid-scene also work. Camera logic can be disabled separately
 *           with l4d2_slotmirror_camera 0.
 *         · ForceSurvivorPositions position borrowing: the engine's CDirector::OnForceSurvivorPositions
 *           matches positions with a SurvivorName by GetCharacterDisplayName; unmatched
 *           survivors fall in order into positions with no SurvivorName (even if they have a targetname).
 *           With 8 characters, unassigned L4D1 counterparts return the primary slot's display name; with more than 8 players,
 *           extra copies of the same character borrow their own character name, and opposite-generation copies borrow the counterpart; thus
 *           all match named positions and avoid unnamed fallback positions (saltwell_3_d's
 *           teleport_survivor_stakes_temp* are positions without a SurvivorName, which previously
 *           put L4D1 directly into the Easter egg area). Enabled by default on all maps
 *           (l4d2_slotmirror_borrow_positions 1); setting it to 0 disables position borrowing,
 *           and counterparts/players beyond 8 may fall into unnamed fallback positions again.
 *
 *  ★ All mirroring logic handles only the survivor team (team 2).
 *    L4D2 map guardians/cameo bots belong to team 4; the plugin does not modify their character resolution,
 *    GetCharacterDisplayName, positions, or cameras; it does not intercept requests for L4D1 characters either,
 *    avoiding impact on cameo scenes or l4d2_cameo_isolation.
 *
 *  ★ Convergence principle: without a cross-generation counterpart (pure L4D2 or pure L4D1 team), reverse selectors,
 *    teleport batches, position release, AddOutput mirroring, and cameras do not intervene at all and are left to the map;
 *    a second target is added only when an L4D2↔L4D1 counterpart actually exists. Full-team filling is off by default to avoid
 *    the plugin dragging the whole team in scenes like saltwell_3_d that only move specific characters.
 *
 *  ★ Other engine features that call GetPlayerByCharacter directly (VScript
 *    GetPlayerFromCharacter, GetPlayerSpawnPosition, Cinematic/dialogue systems, etc.)
 *    are outside reverse interception; CScene actor names already have alias fallback, and other features need separate compatibility work.
 *
 * ----------------------------------------------------------------------------
 *  CVar
 * ----------------------------------------------------------------------------
 *  l4d2_slotmirror_enable   0/1  master switch (default 1)
 *  l4d2_slotmirror_debug    0/1  debug logging (default 0)
 *  l4d2_slotmirror_dual_targets 0/1 master switch for camera/position counterpart mirroring in reverse multi-character mode (default 1)
 *  l4d2_slotmirror_camera 0/1 counterpart camera viewing/idle-takeover hold/end restore in reverse multi-character mode (default 1; 0 disables all camera logic)
 *  l4d2_slotmirror_borrow_positions 0/1 counterparts/players beyond 8 borrow the primary slot's SurvivorName position (0: off | 1: on, default 1)
 *  l4d2_slotmirror_batch_fill 0/1 at batch end, fill survivors not hit by the map and not covered by mirroring to the batch's last position (default 0; 1 is not recommended unless necessary)
 *
 * ----------------------------------------------------------------------------
 *  Compatibility
 * ----------------------------------------------------------------------------
 *  gamedata uses 15 symbols:
 *    CTerrorPlayer::InputTeleportToSurvivorPosition (position input, Post hook)
 *    CTerrorPlayer::InputReleaseFromSurvivorPosition (position release, Post mirror release)
 *    CTerrorPlayer::InputCancelCurrentScene (non-native slot protection)
 *    CTerrorPlayer::GetPlayerByCharacter (forward L4D1 maps)
 *    CTerrorPlayer::GetCharacterDisplayName
 *    CGlobalEntityList::FindEntityByName (reverse L4D2 maps)
 *    CSceneEntity::FindNamedEntity (CScene actor alias fallback)
 *    CSurvivorCamera::InputEnable (counterpart camera viewing)
 *    CSurvivorCamera::Disable (counterpart camera view cleanup)
 *    CBasePlayer::SetViewEntity (keep counterpart view on idle takeover)
 *    CBasePlayer::EnableControl (restore control when the camera ends)
 *    CBasePlayer::ShowViewModel (restore viewmodel when the camera ends; Linux symbol, inlined on Windows)
 *    CBaseEntity::InputAddOutput (mirror origin reset)
 *    CTerrorGameRules::GetMissionInfo (read the map mission directly, replacing L4D2_GetSurvivorSetMap)
 *    KeyValues::GetInt (read the mission's survivor_set)
 *  Windows signatures are based on 2243 server.dll; Linux uses mangled symbols.
 *  All symbols except ShowViewModel (14 in total) provide Windows signatures; on Windows,
 *  ShowViewModel is restored by a source-level viewmodel-object virtual-function fallback (inlined in 2243).
 *  Map generation is read through this plugin's own SDKCall, not Left4DHooks'
 *  L4D2_GetSurvivorSetMap; Left4DHooks is still used for the L4D_OnForceSurvivorPositions forward.
 * ============================================================================
 */

#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <dhooks>
#include <sdktools>
#include <entity>
#include <left4dhooks>

#define PLUGIN_VERSION  "1.2.10"

#define LOG_TAG         "[SlotMirror]"
#define TEAM_SURVIVOR   2
#define TEAM_GUARDIAN   4
#define MAX_SURV_CHAR   8

#define BATCH_IDLE_TIME 0.75     // window for judging one teleport batch
#define DETECT_SET_RETRIES 20    // max retries when map generation returns 0 (every 0.25s)
#define PENDING_MAX     16       // max number of pending mirror actions
#define STATION_RADIUS  128.0    // match radius from teleport destination → position
#define ROLE_SELECTOR_WINDOW 0.2 // association window from FindEntityByName mapping to the teleport input
#define SELECTOR_BURST_FRAMES     10  // consecutive frames a selector is resolved before treating it as an abnormal loop
#define SELECTOR_BURST_SAME_TICK  16  // selector resolution protection threshold: normal map output may resolve selectors several times, so do not set it too low
#define SELECTOR_BURST_MUTE_TICKS 60  // how long to truncate to empty after triggering (60 ticks ≈ 2 s on a 30-tick server)
#define CANCEL_BURST_SAME_TICK    4   // same-frame CancelCurrentScene repeats on one target before fast suppression
#define CANCEL_BURST_MUTE_TICKS   60  // fast-suppression duration (ticks)
#define CAMERA_MIRROR_MAX 4096        // max entries for counterpart camera arrays (L4D2 entity count < 2048)

ConVar g_cEnable;
ConVar g_cDebug;
ConVar g_cDualTargets;
ConVar g_cBorrowPositions;
ConVar g_cBatchFill;
ConVar g_cCamera;

Handle g_hDH_InputTeleport;
Handle g_hDH_GetPlayerByChar;
Handle g_hDH_GetCharDisplay;
Handle g_hDH_FindEntityByName;
Handle g_hDH_InputCancelScene;
Handle g_hDH_CSceneFindEntity;
Handle g_hDH_CameraInputEnable;
Handle g_hDH_CameraDisable;
Handle g_hDH_SetViewEntity;
Handle g_hDH_ReleaseFromPos;
Handle g_hDH_InputAddOutput;

Handle g_hSDK_SetViewEntity;
Handle g_hSDK_EnableControl;
Handle g_hSDK_ShowViewModel;
Handle g_hSDK_GetMissionInfo;   // CTerrorGameRules::GetMissionInfo (map generation)
Handle g_hSDK_KeyValuesGetInt;  // KeyValues::GetInt (survivor_set)
Address g_addrSetViewEntity;   // SetViewEntity address (reference for Windows detection and fallback range)
bool    g_bWindowsBuild;       // MSVC build detected from the SetViewEntity prologue

bool   g_bActiveMap;    // whether this plugin is active on the current map
int    g_iMapSet;       // original map generation: 1=L4D1, 2=L4D2, 0=unknown
bool   g_bFiring;       // input currently fired by this plugin (anti-recursion)
int    g_iForcePositionsDepth; // inside ForceSurvivorPositions (used by the GetCharacterDisplayName hook)
float  g_fForcePositionsDeadline; // prevents display-name mapping from lingering if the Post hook never fires

// Last time reverse FindEntityByName mapped an !L4D2 role name to this team 2 survivor.
// Used to distinguish:
//   · L4D2 character selectors mapped by this plugin (possibly an L4D1 slot survivor);
//   · the map's native L4D1 character selectors (cameo/guardian or custom-map survivor teleports).
float  g_fRoleSelectorTime[MAXPLAYERS + 1];

// High-frequency selector-resolution breaker: detected by consecutive frames/same-frame count (independent of time windows or tick rate);
// only meant to keep abnormal loops from overwhelming the server; normal map output is far below the threshold.
int    g_iBurstChar;
int    g_iBurstFrames;
int    g_iBurstSameTick;
int    g_iBurstLastTick;
int    g_iBurstMuteUntilTick;
int    g_iCancelBurstTarget;
int    g_iCancelBurstTick;
int    g_iCancelBurstCount;
int    g_iCancelMuteTarget;
int    g_iCancelMuteUntilTick;

// [Reverse role slot mapping] only team 2 survivors are stored.
// g_iRoleOwner[map-generation role (L4D2:0..3 / L4D1:4..7)] = survivor client;
// g_iClientRole[survivor client] = map role.
int    g_iRoleOwner[MAX_SURV_CHAR];
int    g_iClientRole[MAXPLAYERS + 1];
int    g_iMirrorRole[MAXPLAYERS + 1]; // unassigned L4D1/L4D2 counterpart survivor → its counterpart map role

// Survivor camera counterpart viewing: camera entity → L4D1 counterpart player additionally viewing that camera.
// The real CSurvivorCamera::Enable puts the counterpart player into camera state (m_hViewEntity, etc.);
// the original camera still follows the native target per map logic; on Disable, engine CBasePlayer paths immediately clean up
// the counterpart player (view, control, viewmodel), without depending on whether the camera entity still exists.
int    g_iCameraExtraPlayer[CAMERA_MIRROR_MAX];
int    g_iCameraForExtra[MAXPLAYERS + 1]; // counterpart player → camera entity it is viewing
int    g_iCameraPendingRole[CAMERA_MIRROR_MAX];  // counterpart role to receive real camera state next frame, -1 = none
int    g_iCameraPendingExtra[CAMERA_MIRROR_MAX];
int    g_iCameraOverrideRole = -1;        // one-shot FindEntityByName override used for internal Enable
int    g_iCameraOverrideOwner;
bool   g_bCameraEnableGuard;              // this plugin is internally sending Enable/Disable (avoid re-pairing)
bool   g_bCameraCleanup;                  // allow SetViewEntity to rebind during cleanup
bool   g_bCameraPendingScheduled;

static const char g_sCharacterNames[MAX_SURV_CHAR][] = {
    "Nick", "Rochelle", "Coach", "Ellis",
    "Bill", "Zoey", "Francis", "Louis"
};

static const char g_sRoleSelectors[4][16] = {
    "!nick", "!rochelle", "!coach", "!ellis"
};

bool   g_bBatchActive;
int    g_iSetRetries;    // retry count when map generation returns 0
float  g_fBatchEnd;
char   g_sBatchStation[64];
bool   g_bHasBatchStation;
float  g_vBatchOrigin[3];
bool   g_bMoved[MAXPLAYERS + 1];
bool   g_bMirrorPositioned[MAXPLAYERS + 1]; // players placed in a position by mirroring/fill; released together on release

// Pending mirror teleports: must be deferred to the next frame,
// otherwise the hooked function is re-entered inside its Post callback (nested detour → DHooks crash)
int    g_iPendingClient[PENDING_MAX];
char   g_sPendingStation[PENDING_MAX][64];
int    g_iPendingCount;
bool   g_bPendingScheduled;

// Pending mirror position releases: also deferred one frame to avoid nested detours.
int    g_iPendingRelease[PENDING_MAX];
int    g_iPendingReleaseCount;
bool   g_bPendingReleaseScheduled;
bool   g_bReleasingMirror;

// Pending mirror AddOutput (mostly origin position sets), also executed next frame.
int    g_iPendingAddOutClient[PENDING_MAX];
char   g_sPendingAddOutValue[PENDING_MAX][128];
int    g_iPendingAddOutCount;
bool   g_bPendingAddOutScheduled;
bool   g_bMirroringAddOutput;

public Plugin myinfo =
{
    name        = "[L4D2] Survivor Slot Mirror",
    author      = "DeepSeek | Easy",
    description = "Mirrors L4D1/L4D2 character selectors by the correct counterpart pairing: L4D1 maps carry L4D2 survivors along, L4D2 maps make cameras/positions/teleports cover L4D1 survivors",
    version     = PLUGIN_VERSION,
    url         = ""
};

/**
 * Original map generation: 1=L4D1, 2=L4D2, 0=unreadable.
 * L4D2_SurvivorSet_GetEffective() is not used because the server may force an L4D1 map's
 * index pool to L4D2; here we only determine which generation the map itself belongs to.
 * The mission's survivor_set is read through this plugin's gamedata GetMissionInfo
 * + KeyValues::GetInt, no longer through Left4DHooks' L4D2_GetSurvivorSetMap (whose
 * abnormal GetMissionInfo address throws and interrupts detection).
 */
int GetMapSurvivorSet()
{
    if (g_hSDK_GetMissionInfo != null && g_hSDK_KeyValuesGetInt != null)
    {
        Address pMissionInfo = SDKCall(g_hSDK_GetMissionInfo);
        if (pMissionInfo != Address_Null)
        {
            int set = SDKCall(g_hSDK_KeyValuesGetInt, pMissionInfo, "survivor_set", 2);
            return (set == 1 || set == 2) ? set : 0;
        }

        if (g_cDebug.BoolValue)
            PrintToServer("%s map mission pointer is null, retrying survivor_set read later", LOG_TAG);
        return 0;
    }

    return 0;
}

public void OnPluginStart()
{
    g_cEnable = CreateConVar("l4d2_slotmirror_enable", "1",
                             "=== Master switch (0: off | 1: on) === ", FCVAR_NOTIFY, true, 0.0, true, 1.0);

    g_cDebug  = CreateConVar("l4d2_slotmirror_debug", "0",
                             "=== Debug logging (0: off | 1: on) === ", FCVAR_NOTIFY, true, 0.0, true, 1.0);

    g_cDualTargets = CreateConVar("l4d2_slotmirror_dual_targets", "1",
                                  "=== Master switch for camera/position mirroring in reverse multi-character mode (0: off | 1: on) === ",
                                  FCVAR_NOTIFY, true, 0.0, true, 1.0);

    g_cBorrowPositions = CreateConVar("l4d2_slotmirror_borrow_positions", "1",
                                      "=== Borrow the primary slot's SurvivorName positions during ForceSurvivorPositions for unassigned/>8 counterparts (0: off | 1: on, default) === ",
                                      FCVAR_NOTIFY, true, 0.0, true, 1.0);

    g_cBatchFill = CreateConVar("l4d2_slotmirror_batch_fill", "0",
                                "=== After a teleport batch, fill survivors not hit by the map and not covered by mirroring to the batch's last position (0: off, avoids dragging the whole team | 1: on (not recommended unless necessary)) === ",
                                FCVAR_NOTIFY, true, 0.0, true, 1.0);

    g_cCamera = CreateConVar("l4d2_slotmirror_camera", "1",
                             "=== Counterpart camera viewing / hold on idle takeover / restore on end in reverse multi-character mode (0: off | 1: on, default) === ",
                             FCVAR_NOTIFY, true, 0.0, true, 1.0);

    AutoExecConfig(true, "l4d2_survivor_slot_mirror");

    GameData hGd = new GameData("l4d2_survivor_slot_mirror");
    if (hGd == null)
    {
        LogError("%s failed to load gamedata", LOG_TAG);
        return;
    }
    g_addrSetViewEntity = hGd.GetMemSig("CBasePlayer::SetViewEntity");
    if (g_addrSetViewEntity != Address_Null)
    {
        int prologue = view_as<int>(g_addrSetViewEntity);
        g_bWindowsBuild = (LoadFromAddress(view_as<Address>(prologue), NumberType_Int8) == 0x55
                           && LoadFromAddress(view_as<Address>(prologue + 1), NumberType_Int8) == 0x8B
                           && LoadFromAddress(view_as<Address>(prologue + 2), NumberType_Int8) == 0xEC);
    }

    // Read the map mission's survivor_set directly, without relying on Left4DHooks'
    // L4D2_GetSurvivorSetMap native; same approach as All_round_survivor_identity_select.
    StartPrepSDKCall(SDKCall_Static);
    if (PrepSDKCall_SetFromConf(hGd, SDKConf_Signature, "CTerrorGameRules::GetMissionInfo"))
    {
        PrepSDKCall_SetReturnInfo(SDKType_PlainOldData, SDKPass_Plain);
        g_hSDK_GetMissionInfo = EndPrepSDKCall();
    }
    StartPrepSDKCall(SDKCall_Raw);
    if (PrepSDKCall_SetFromConf(hGd, SDKConf_Signature, "KeyValues::GetInt"))
    {
        PrepSDKCall_AddParameter(SDKType_String, SDKPass_Pointer);
        PrepSDKCall_AddParameter(SDKType_PlainOldData, SDKPass_Plain);
        PrepSDKCall_SetReturnInfo(SDKType_PlainOldData, SDKPass_Plain);
        g_hSDK_KeyValuesGetInt = EndPrepSDKCall();
    }
    if (g_hSDK_GetMissionInfo == null || g_hSDK_KeyValuesGetInt == null)
    {
        LogError("%s missing map-generation gamedata signatures (CTerrorGameRules::GetMissionInfo / KeyValues::GetInt), please update gamedata", LOG_TAG);
    }

    // Prepare the engine CBasePlayer restore functions to fully restore a counterpart player when a camera ends:
    // even if the camera entity is destroyed later by the map, view/control/viewmodel are reliably cleared.
    // ShowViewModel is inlined on Windows 2243, so it is not prepared here; an object virtual-function fallback is used instead.
    StartPrepSDKCall(SDKCall_Raw);
    if (PrepSDKCall_SetFromConf(hGd, SDKConf_Signature, "CBasePlayer::SetViewEntity"))
    {
        PrepSDKCall_AddParameter(SDKType_PlainOldData, SDKPass_Plain);
        g_hSDK_SetViewEntity = EndPrepSDKCall();
    }

    StartPrepSDKCall(SDKCall_Raw);
    if (PrepSDKCall_SetFromConf(hGd, SDKConf_Signature, "CBasePlayer::EnableControl"))
    {
        PrepSDKCall_AddParameter(SDKType_PlainOldData, SDKPass_Plain);
        g_hSDK_EnableControl = EndPrepSDKCall();
    }

    if (!g_bWindowsBuild)
    {
        StartPrepSDKCall(SDKCall_Raw);
        if (PrepSDKCall_SetFromConf(hGd, SDKConf_Signature, "CBasePlayer::ShowViewModel"))
        {
            PrepSDKCall_AddParameter(SDKType_PlainOldData, SDKPass_Plain);
            g_hSDK_ShowViewModel = EndPrepSDKCall();
        }
    }

    g_hDH_InputTeleport = DHookCreateDetour(Address_Null, CallConv_THISCALL,
                                            ReturnType_Void, ThisPointer_CBaseEntity);
    if (g_hDH_InputTeleport == null
        || !DHookSetFromConf(g_hDH_InputTeleport, hGd, SDKConf_Signature,
                             "CTerrorPlayer::InputTeleportToSurvivorPosition"))
    {
        LogError("%s signature not found: CTerrorPlayer::InputTeleportToSurvivorPosition", LOG_TAG);
        delete hGd;
        return;
    }

    // InputTeleportToSurvivorPosition(inputdata_t&) has 1 pointer argument.
    // Without registering the argument, DHooks cannot locate the original function's return address.
    DHookAddParam(g_hDH_InputTeleport, HookParamType_Int);

    if (!DHookEnableDetour(g_hDH_InputTeleport, true, Hook_InputTeleportPost))
        LogError("%s failed to enable Post hook", LOG_TAG);
    else if (g_cDebug.BoolValue)
        PrintToServer("%s hooked TeleportToSurvivorPosition", LOG_TAG);

    // Position release: the map sends Release only to L4D1/native characters, so a counterpart player placed in a position
    // by mirroring must also be released, otherwise it stays locked by EnableControl(false).
    g_hDH_ReleaseFromPos = DHookCreateDetour(Address_Null, CallConv_THISCALL,
                                             ReturnType_Void, ThisPointer_CBaseEntity);
    if (g_hDH_ReleaseFromPos == null
        || !DHookSetFromConf(g_hDH_ReleaseFromPos, hGd, SDKConf_Signature,
                             "CTerrorPlayer::InputReleaseFromSurvivorPosition"))
    {
        LogError("%s signature not found: CTerrorPlayer::InputReleaseFromSurvivorPosition", LOG_TAG);
        g_hDH_ReleaseFromPos = null;
    }
    else
    {
        DHookAddParam(g_hDH_ReleaseFromPos, HookParamType_Int);
        if (!DHookEnableDetour(g_hDH_ReleaseFromPos, true, Hook_InputReleaseFromPosPost))
        {
            LogError("%s failed to enable ReleaseFromSurvivorPosition Post hook", LOG_TAG);
            g_hDH_ReleaseFromPos = null;
        }
        else if (g_cDebug.BoolValue)
            PrintToServer("%s hooked ReleaseFromSurvivorPosition (mirror position release)", LOG_TAG);
    }

    // The map uses !role AddOutput "origin x y z" to reset positions after a scene;
    // a mirrored counterpart player also needs to receive the same origin AddOutput.
    g_hDH_InputAddOutput = DHookCreateDetour(Address_Null, CallConv_THISCALL,
                                             ReturnType_Void, ThisPointer_CBaseEntity);
    if (g_hDH_InputAddOutput == null
        || !DHookSetFromConf(g_hDH_InputAddOutput, hGd, SDKConf_Signature,
                             "CBaseEntity::InputAddOutput"))
    {
        LogError("%s signature not found: CBaseEntity::InputAddOutput", LOG_TAG);
        g_hDH_InputAddOutput = null;
    }
    else
    {
        DHookAddParam(g_hDH_InputAddOutput, HookParamType_ObjectPtr);
        if (!DHookEnableDetour(g_hDH_InputAddOutput, true, Hook_InputAddOutputPost))
        {
            LogError("%s failed to enable AddOutput Post hook", LOG_TAG);
            g_hDH_InputAddOutput = null;
        }
        else if (g_cDebug.BoolValue)
            PrintToServer("%s hooked InputAddOutput (mirror origin reset)", LOG_TAG);
    }

    // ★ Forward (L4D1 map) selector mapping: keep the original GetPlayerByCharacter
    //   return detour (same approach as l4d2_cameo_isolation), returning the
    //   team 2 survivor entity address directly, avoiding argument remap landing on the wrong team when a cameo exists.
    //   Reverse (L4D2 map) does not globally modify this function, avoiding impact on bot filling/respawning.
    g_hDH_GetPlayerByChar = DHookCreateDetour(Address_Null, CallConv_CDECL,
                                              ReturnType_Int, ThisPointer_Ignore);
    if (g_hDH_GetPlayerByChar == null
        || !DHookSetFromConf(g_hDH_GetPlayerByChar, hGd, SDKConf_Signature,
                             "CTerrorPlayer::GetPlayerByCharacter"))
    {
        LogError("%s signature not found: CTerrorPlayer::GetPlayerByCharacter", LOG_TAG);
        g_hDH_GetPlayerByChar = null;
    }
    else
    {
        DHookAddParam(g_hDH_GetPlayerByChar, HookParamType_Int);
        if (!DHookEnableDetour(g_hDH_GetPlayerByChar, false, Hook_GetPlayerByCharacter_Pre))
        {
            LogError("%s failed to enable GetPlayerByCharacter Pre hook", LOG_TAG);
            g_hDH_GetPlayerByChar = null;
        }
        else if (g_cDebug.BoolValue)
        {
            PrintToServer("%s hooked GetPlayerByCharacter (forward L4D1 map role slot mapping)", LOG_TAG);
        }
    }

    // ★ Reverse (L4D2 map) map entity selector entry point:
    //   map output targets, point_viewcontrol_survivor Enable parameters,
    //   point_viewcontrol_multiplayer targets, etc., when resolving !nick/!rochelle/!coach/!ellis
    //   all enter CGlobalEntityList::FindEntityByName first.
    //   Redirect to the team 2 slot survivor here; L4D1 role names/guardian requests pass through.
    g_hDH_FindEntityByName = DHookCreateFromConf(hGd, "CGlobalEntityList::FindEntityByName");
    if (g_hDH_FindEntityByName == null)
    {
        LogError("%s function config not found: CGlobalEntityList::FindEntityByName", LOG_TAG);
    }
    else if (!DHookEnableDetour(g_hDH_FindEntityByName, false, Hook_FindEntityByName_Pre))
    {
        LogError("%s failed to enable FindEntityByName Pre hook", LOG_TAG);
        g_hDH_FindEntityByName = null;
    }
    else if (g_cDebug.BoolValue)
    {
        PrintToServer("%s hooked FindEntityByName (reverse L4D2 map character selector mapping)", LOG_TAG);
    }

    // ★ ForceSurvivorPositions compares GetCharacterDisplayName() with
    //   info_survivor_position.SurvivorName. In reverse mode, during
    //   ForceSurvivorPositions the display name of a team 2 L4D1 survivor is replaced with
    //   the L4D2 role slot name it occupies, so the engine natively handles placement, locking, and Intro sequences.
    //   Guardians (team 4) are not replaced, preserving cameo position scenes.
    g_hDH_GetCharDisplay = DHookCreateDetour(Address_Null, CallConv_THISCALL,
                                             ReturnType_CharPtr, ThisPointer_CBaseEntity);
    if (g_hDH_GetCharDisplay == null
        || !DHookSetFromConf(g_hDH_GetCharDisplay, hGd, SDKConf_Signature,
                             "CTerrorPlayer::GetCharacterDisplayName"))
    {
        LogError("%s signature not found: CTerrorPlayer::GetCharacterDisplayName", LOG_TAG);
        g_hDH_GetCharDisplay = null;
    }
    else if (!DHookEnableDetour(g_hDH_GetCharDisplay, false, Hook_GetCharacterDisplayName_Pre))
    {
        LogError("%s failed to enable GetCharacterDisplayName Pre hook", LOG_TAG);
        g_hDH_GetCharDisplay = null;
    }
    else if (g_cDebug.BoolValue)
    {
        PrintToServer("%s hooked GetCharacterDisplayName (ForceSurvivorPositions role name mapping)", LOG_TAG);
    }

    // ★ Reverse mapping points map selectors such as !coach at the slot survivor (possibly an L4D1 character).
    //   CancelCurrentScene triggers the SceneCancelled voice/response chain on the target;
    //   if the target is not a native L4D2 survivor of that character, the response chain may repeatedly resolve the same selector.
    //   Detect CancelCurrentScene on "non-native slots" here and skip it, preserving native semantics.
    g_hDH_InputCancelScene = DHookCreateDetour(Address_Null, CallConv_THISCALL,
                                               ReturnType_Void, ThisPointer_CBaseEntity);
    if (g_hDH_InputCancelScene == null
        || !DHookSetFromConf(g_hDH_InputCancelScene, hGd, SDKConf_Signature,
                             "CTerrorPlayer::InputCancelCurrentScene"))
    {
        LogError("%s signature not found: CTerrorPlayer::InputCancelCurrentScene", LOG_TAG);
        g_hDH_InputCancelScene = null;
    }
    else
    {
        DHookAddParam(g_hDH_InputCancelScene, HookParamType_Int);
        if (!DHookEnableDetour(g_hDH_InputCancelScene, false, Hook_InputCancelCurrentScene_Pre))
        {
            LogError("%s failed to enable InputCancelCurrentScene Pre hook", LOG_TAG);
            g_hDH_InputCancelScene = null;
        }
        else if (g_cDebug.BoolValue)
        {
            PrintToServer("%s hooked InputCancelCurrentScene (non-native slot protection)", LOG_TAG);
        }
    }

    // ★ CScene actor name resolution: when CSceneEntity sees aliases like "Coach"/"Mechanic"/"Producer"/
    //   "Gambler", it calls GetPlayerByCharacter directly. If a reverse map has only
    //   L4D1 survivors, the native lookup finds no L4D2 character and the scene reports "unable to find actor".
    //   The Pre hook falls back to the slot survivor when no native L4D2 character exists; otherwise native behavior is kept.
    g_hDH_CSceneFindEntity = DHookCreateFromConf(hGd, "CSceneEntity::FindNamedEntity");
    if (g_hDH_CSceneFindEntity == null)
    {
        LogError("%s function config not found: CSceneEntity::FindNamedEntity", LOG_TAG);
    }
    else if (!DHookEnableDetour(g_hDH_CSceneFindEntity, false, Hook_CSceneFindNamedEntity_Pre))
    {
        LogError("%s failed to enable CSceneEntity::FindNamedEntity Pre hook", LOG_TAG);
        g_hDH_CSceneFindEntity = null;
    }
    else if (g_cDebug.BoolValue)
    {
        PrintToServer("%s hooked CSceneEntity::FindNamedEntity (scene actor fallback to slot survivor)", LOG_TAG);
    }

    // ★ With 8 characters in reverse mode, the map's point_viewcontrol_survivor Enable can only hit
    //   the native L4D2 target. No entity is cloned here: next frame, the counterpart player goes through the real
    //   CSurvivorCamera::Enable (setting m_hViewEntity/control state), while the original camera still ends up
    //   pointing at the native target; on Disable, the next frame runs the real Disable to clean up the counterpart player.
    g_hDH_CameraInputEnable = DHookCreateDetour(Address_Null, CallConv_THISCALL,
                                                ReturnType_Void, ThisPointer_CBaseEntity);
    if (g_hDH_CameraInputEnable == null
        || !DHookSetFromConf(g_hDH_CameraInputEnable, hGd, SDKConf_Signature,
                             "CSurvivorCamera::InputEnable"))
    {
        LogError("%s signature not found: CSurvivorCamera::InputEnable", LOG_TAG);
        g_hDH_CameraInputEnable = null;
    }
    else
    {
        DHookAddParam(g_hDH_CameraInputEnable, HookParamType_ObjectPtr);
        if (!DHookEnableDetour(g_hDH_CameraInputEnable, false, Hook_CameraInputEnable_Pre))
        {
            LogError("%s failed to enable CSurvivorCamera::InputEnable Pre hook", LOG_TAG);
            g_hDH_CameraInputEnable = null;
        }
        else if (g_cDebug.BoolValue)
        {
            PrintToServer("%s hooked CSurvivorCamera::InputEnable (counterpart camera viewing)", LOG_TAG);
        }
    }

    g_hDH_CameraDisable = DHookCreateDetour(Address_Null, CallConv_THISCALL,
                                            ReturnType_Void, ThisPointer_CBaseEntity);
    if (g_hDH_CameraDisable == null
        || !DHookSetFromConf(g_hDH_CameraDisable, hGd, SDKConf_Signature,
                             "CSurvivorCamera::Disable"))
    {
        LogError("%s signature not found: CSurvivorCamera::Disable", LOG_TAG);
        g_hDH_CameraDisable = null;
    }
    else if (!DHookEnableDetour(g_hDH_CameraDisable, true, Hook_CameraDisable_Post))
    {
        LogError("%s failed to enable CSurvivorCamera::Disable Post hook", LOG_TAG);
        g_hDH_CameraDisable = null;
    }
    else if (g_cDebug.BoolValue)
    {
        PrintToServer("%s hooked CSurvivorCamera::Disable (counterpart camera cleanup)", LOG_TAG);
    }

    // On idle takeover/character switch, the engine resets a player's view to itself or null; as long as that player is still
    // a counterpart viewer of the current camera scene, the SetViewEntity target is changed back to the camera.
    g_hDH_SetViewEntity = DHookCreateDetour(Address_Null, CallConv_THISCALL,
                                            ReturnType_Void, ThisPointer_CBaseEntity);
    if (g_hDH_SetViewEntity == null
        || !DHookSetFromConf(g_hDH_SetViewEntity, hGd, SDKConf_Signature,
                             "CBasePlayer::SetViewEntity"))
    {
        LogError("%s signature not found: CBasePlayer::SetViewEntity", LOG_TAG);
        g_hDH_SetViewEntity = null;
    }
    else
    {
        DHookAddParam(g_hDH_SetViewEntity, HookParamType_CBaseEntity);
        if (!DHookEnableDetour(g_hDH_SetViewEntity, false, Hook_SetViewEntity_Pre))
        {
            LogError("%s failed to enable CBasePlayer::SetViewEntity Pre hook", LOG_TAG);
            g_hDH_SetViewEntity = null;
        }
        else if (g_cDebug.BoolValue)
        {
            PrintToServer("%s hooked CBasePlayer::SetViewEntity (counterpart camera hold)", LOG_TAG);
        }
    }

    delete hGd;

    CreateTimer(0.25, Timer_BatchCheck, _, TIMER_REPEAT);
}

public void OnPluginEnd()
{
    if (g_hDH_InputTeleport != null)
        DHookDisableDetour(g_hDH_InputTeleport, true, Hook_InputTeleportPost);

    if (g_hDH_ReleaseFromPos != null)
        DHookDisableDetour(g_hDH_ReleaseFromPos, true, Hook_InputReleaseFromPosPost);

    if (g_hDH_InputAddOutput != null)
        DHookDisableDetour(g_hDH_InputAddOutput, true, Hook_InputAddOutputPost);

    if (g_hDH_GetPlayerByChar != null)
        DHookDisableDetour(g_hDH_GetPlayerByChar, false, Hook_GetPlayerByCharacter_Pre);

    if (g_hDH_GetCharDisplay != null)
        DHookDisableDetour(g_hDH_GetCharDisplay, false, Hook_GetCharacterDisplayName_Pre);

    if (g_hDH_FindEntityByName != null)
        DHookDisableDetour(g_hDH_FindEntityByName, false, Hook_FindEntityByName_Pre);

    if (g_hDH_InputCancelScene != null)
        DHookDisableDetour(g_hDH_InputCancelScene, false, Hook_InputCancelCurrentScene_Pre);

    if (g_hDH_CSceneFindEntity != null)
        DHookDisableDetour(g_hDH_CSceneFindEntity, false, Hook_CSceneFindNamedEntity_Pre);

    if (g_hDH_CameraInputEnable != null)
        DHookDisableDetour(g_hDH_CameraInputEnable, false, Hook_CameraInputEnable_Pre);

    if (g_hDH_CameraDisable != null)
        DHookDisableDetour(g_hDH_CameraDisable, true, Hook_CameraDisable_Post);

    if (g_hDH_SetViewEntity != null)
        DHookDisableDetour(g_hDH_SetViewEntity, false, Hook_SetViewEntity_Pre);

}

/**
 * Clear runtime state first when a map ends/changes, so old-map timers, queued frames, or camera hooks do not
 * keep operating on old entities while the old map unloads or the new one loads.
 */
public void OnMapEnd()
{
    ResetRuntimeState();
}

void ResetRuntimeState()
{
    ResetBatch();

    g_bActiveMap = false;
    g_iMapSet = 0;
    g_iSetRetries = 0;
    g_iForcePositionsDepth = 0;
    g_fForcePositionsDeadline = 0.0;
    ClearRoleAssignments();
    for (int i = 0; i < CAMERA_MIRROR_MAX; i++)
    {
        g_iCameraExtraPlayer[i] = 0;
        g_iCameraPendingRole[i] = -1;
        g_iCameraPendingExtra[i] = 0;
    }
    g_iCameraOverrideRole = -1;
    g_iCameraOverrideOwner = 0;
    g_bCameraEnableGuard = false;
    g_bCameraCleanup = false;
    g_bCameraPendingScheduled = false;
    g_iPendingCount = 0;
    g_bPendingScheduled = false;
    g_bFiring = false;
    g_iPendingReleaseCount = 0;
    g_bPendingReleaseScheduled = false;
    g_bReleasingMirror = false;
    g_iPendingAddOutCount = 0;
    g_bPendingAddOutScheduled = false;
    g_bMirroringAddOutput = false;

    g_iBurstChar = -1;
    g_iBurstFrames = 0;
    g_iBurstSameTick = 0;
    g_iBurstLastTick = 0;
    g_iBurstMuteUntilTick = 0;
    g_iCancelBurstTarget = 0;
    g_iCancelBurstTick = 0;
    g_iCancelBurstCount = 0;
    g_iCancelMuteTarget = 0;
    g_iCancelMuteUntilTick = 0;

    for (int i = 0; i <= MaxClients; i++)
    {
        g_fRoleSelectorTime[i] = 0.0;
        g_iCameraForExtra[i] = 0;
        g_bMirrorPositioned[i] = false;
    }
}

public void OnMapStart()
{
    ResetRuntimeState();
    RequestFrame(Frame_DetectMap);
}

/**
 * Determine whether the current map is suitable for this plugin
 *
 * L4D1 maps enable only forward mirroring (L4D1 selectors → L4D2 survivors);
 * L4D2 maps enable only reverse mirroring (L4D2 selectors → L4D1 survivors).
 * Both sides handle only the survivor team (team 2) and never touch guardians (team 4).
 */
public void Frame_DetectMap()
{
    if (g_hSDK_GetMissionInfo == null || g_hSDK_KeyValuesGetInt == null)
    {
        if (g_cDebug.BoolValue)
            PrintToServer("%s missing map-generation gamedata signatures, skipping this map (please update gamedata)", LOG_TAG);
        return;
    }

    int mapSet = GetMapSurvivorSet();
    if (mapSet == 0
        && g_iSetRetries < DETECT_SET_RETRIES)
    {
        g_iSetRetries++;
        CreateTimer(0.25, Timer_DetectMap, _, TIMER_FLAG_NO_MAPCHANGE);
        return;
    }

    g_iSetRetries = 0;
    g_iMapSet = mapSet;
    g_bActiveMap = (mapSet == 1 || mapSet == 2);

    if (g_cDebug.BoolValue)
        PrintToServer("%s map generation=%s: %s", LOG_TAG,
                      mapSet == 1 ? "L4D1" : (mapSet == 2 ? "L4D2" : "unknown"),
                      mapSet == 1 ? "enabling forward slot mirroring (L4D1→L4D2)"
                                  : (mapSet == 2 ? "enabling reverse slot mirroring (L4D2→L4D1, team 2 only)"
                                                 : "unknown generation, not intervening"));

}

public Action Timer_DetectMap(Handle timer)
{
    Frame_DetectMap();
    return Plugin_Stop;
}

bool GetCameraInputString(DHookParam hParams, char[] buffer, int maxlen)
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
        buffer[i] = c;
        if (c == 0)
            return i > 0;
    }

    buffer[maxlen - 1] = '\0';
    return true;
}

void ClearCameraPair(int camera)
{
    if (camera < 1 || camera >= CAMERA_MIRROR_MAX)
        return;

    int extra = g_iCameraExtraPlayer[camera];
    if (extra > 0 && extra <= MaxClients && g_iCameraForExtra[extra] == camera)
        g_iCameraForExtra[extra] = 0;

    g_iCameraExtraPlayer[camera] = 0;
}

/**
 * With 8 characters, the map's point_viewcontrol_survivor Enable only sets the native L4D2
 * character as the view target. No entity is cloned; instead, the counterpart player is also put into the camera
 * through the real CSurvivorCamera::InputEnable/Enable:
 *   · next frame, first Enable the counterpart with an override (setting its m_hViewEntity, control state,
 *     FOV, and internal camera flags); the camera target field then points at the counterpart temporarily;
 *   · then let the map's original Enable through so the camera target returns to native L4D2, with StartMovement/
 *     FollowTarget/Disable all continuing to work on the native target.
 * Both generations of players are in real camera state, so plugins watching m_hViewEntity can recognize both.
 */
public MRESReturn Hook_CameraInputEnable_Pre(int pThis, DHookParam hParams)
{
    if (!IsActive() || g_iMapSet != 2 || !g_cDualTargets.BoolValue || !g_cCamera.BoolValue)
        return MRES_Ignored;

    if (pThis < 1 || pThis >= CAMERA_MIRROR_MAX)
        return MRES_Ignored;

    // Enable sent internally by this plugin (add/clean up counterpart): pass straight to the original function.
    if (g_bCameraEnableGuard)
        return MRES_Ignored;

    char target[64];
    bool haveTarget = GetCameraInputString(hParams, target, sizeof(target));

    // The map enables the same camera again: cancel any pending old pairing and re-pair.
    g_iCameraPendingRole[pThis] = -1;
    if (g_iCameraExtraPlayer[pThis] > 0)
        ClearCameraPair(pThis);

    if (!haveTarget || target[0] != '!')
        return MRES_Ignored;

    int role = GetCharacterFromSelectorName(target[1]);
    if (role < 0 || role > 3)
        return MRES_Ignored;

    int nativeOwner = FindTeam2ByCharacter(role, true);
    int mirrorChar = GetCounterpartCharacter(role);
    int mirrorOwner = (mirrorChar >= 0) ? FindTeam2ByCharacter(mirrorChar, true) : 0;

    // Only add counterpart viewing when the native L4D2 character and L4D1 counterpart are both alive; single-generation scenes work as usual.
    if (nativeOwner <= 0 || mirrorOwner <= 0 || mirrorOwner == nativeOwner)
        return MRES_Ignored;

    if (g_cDebug.BoolValue)
    {
        PrintToServer("%s camera InputEnable: ent=%d target=%s",
                      LOG_TAG, pThis, target);
    }

    g_iCameraExtraPlayer[pThis] = mirrorOwner;
    g_iCameraForExtra[mirrorOwner] = pThis;

    // ★ The same Enable input must not be called recursively inside this detour (DHooks nested-call crash).
    //   First let the map's original Enable activate on the native target; next frame, use the real Enable
    //   to enable the counterpart and then re-enable the native target (ensuring the camera target field stays native).
    g_iCameraPendingRole[pThis] = role;
    g_iCameraPendingExtra[pThis] = mirrorOwner;
    if (!g_bCameraPendingScheduled)
    {
        g_bCameraPendingScheduled = true;
        RequestFrame(Frame_ApplyCameraMirror);
    }

    if (g_cDebug.BoolValue)
    {
        PrintToServer("%s camera counterpart viewing queued: %s (role=%d) native %s=%d, counterpart %s=%d",
                      LOG_TAG, target, role,
                      IsFakeClient(nativeOwner) ? "bot" : "player", nativeOwner,
                      IsFakeClient(mirrorOwner) ? "bot" : "player", mirrorOwner);
    }

    return MRES_Ignored;
}

/**
 * When a counterpart player is idle-taken-over/view-reset during a scene, the engine calls
 * CBasePlayer::SetViewEntity(player, NULL/itself). As long as the pairing is still valid,
 * change the argument back to the current camera to stay consistent with the real camera target.
 */
public MRESReturn Hook_SetViewEntity_Pre(int pThis, DHookParam hParams)
{
    if (!IsActive() || g_iMapSet != 2 || !g_cDualTargets.BoolValue || !g_cCamera.BoolValue || g_bCameraCleanup)
        return MRES_Ignored;

    if (pThis < 1 || pThis > MaxClients)
        return MRES_Ignored;

    int camera = g_iCameraForExtra[pThis];
    if (camera <= 0 || camera >= CAMERA_MIRROR_MAX || !IsValidEntity(camera))
        return MRES_Ignored;

    if (!IsClientInGame(pThis))
    {
        g_iCameraForExtra[pThis] = 0;
        if (g_iCameraExtraPlayer[camera] == pThis)
            g_iCameraExtraPlayer[camera] = 0;
        return MRES_Ignored;
    }

    int view = DHookGetParam(hParams, 1);
    if (view == camera)
        return MRES_Ignored;

    DHookSetParam(hParams, 1, camera);

    if (g_cDebug.BoolValue)
    {
        PrintToServer("%s camera counterpart hold: view reset of %s=%d was redirected to camera=%d",
                      LOG_TAG, IsFakeClient(pThis) ? "bot" : "player", pThis, camera);
    }

    return MRES_ChangedHandled;
}

public MRESReturn Hook_CameraDisable_Post(int pThis)
{
    if (pThis < 1 || pThis >= CAMERA_MIRROR_MAX)
        return MRES_Ignored;

    int extra = g_iCameraExtraPlayer[pThis];
    if (extra <= 0)
        return MRES_Ignored;

    bool isCurrent = (g_iCameraForExtra[extra] == pThis);
    ClearCameraPair(pThis);
    g_iCameraPendingRole[pThis] = -1;

    if (!isCurrent || !IsClientInGame(extra))
        return MRES_Ignored;

    // The original Disable cleans up only the camera's current target (native L4D2). The counterpart player immediately goes through engine
    // CBasePlayer paths SetViewEntity(NULL) / EnableControl(true) / ShowViewModel(true),
    // matching the cleanup CSurvivorCamera::Disable performs on the target player; it does not depend on
    // whether the camera entity is destroyed later, and does not require entering the camera again next frame.
    g_bCameraCleanup = true;
    ForceResetPlayerCameraView(extra);
    g_bCameraCleanup = false;

    if (g_cDebug.BoolValue)
    {
        PrintToServer("%s camera counterpart ended: camera=%d restored view/control/viewmodel of %s=%d",
                      LOG_TAG, pThis,
                      IsFakeClient(extra) ? "bot" : "player", extra);
    }

    return MRES_Ignored;
}

/**
 * Apply real camera state next frame:
 *   1) Enable the counterpart with an override → m_hViewEntity/control state/internal flags match native;
 *   2) clear the override and Enable the native target → the camera target field ends up back at native L4D2.
 * The call happens after all detours return, avoiding nested DHooks detours.
 */
public void Frame_ApplyCameraMirror()
{
    g_bCameraPendingScheduled = false;
    g_bCameraEnableGuard = true;

    for (int camera = 1; camera < CAMERA_MIRROR_MAX; camera++)
    {
        int role = g_iCameraPendingRole[camera];
        if (role < 0)
            continue;

        int extra = g_iCameraPendingExtra[camera];
        g_iCameraPendingRole[camera] = -1;
        g_iCameraPendingExtra[camera] = 0;

        if (!g_cCamera.BoolValue)
        {
            ClearCameraPair(camera);
            continue;
        }

        if (!IsValidEntity(camera) || extra <= 0
            || g_iCameraExtraPlayer[camera] != extra
            || !IsClientInGame(extra))
        {
            if (g_iCameraExtraPlayer[camera] > 0)
                ClearCameraPair(camera);
            continue;
        }

        g_iCameraOverrideRole = role;
        g_iCameraOverrideOwner = extra;
        SetVariantString(g_sRoleSelectors[role]);
        AcceptEntityInput(camera, "Enable", 0, 0);

        g_iCameraOverrideRole = -1;
        g_iCameraOverrideOwner = 0;
        SetVariantString(g_sRoleSelectors[role]);
        AcceptEntityInput(camera, "Enable", 0, 0);

        if (g_cDebug.BoolValue)
        {
            PrintToServer("%s camera counterpart viewing active (real camera state): camera=%d %s counterpart %s=%d",
                          LOG_TAG, camera, g_sRoleSelectors[role],
                          IsFakeClient(extra) ? "bot" : "player", extra);
        }
    }

    g_bCameraEnableGuard = false;
}

/**
 * CBasePlayer::ShowViewModel is inlined by MSVC on Windows 2243 and has no standalone function.
 * Restore using the same logic inlined into CSurvivorCamera::Disable:
 *   the viewmodel object is at player+0x1a44 and its visibility flag is at player+0x1acc;
 *   if the flag != 1, call object vtable[0] (thiscall, this=object, arg=&flag), then set it to 1.
 * Only used when the ShowViewModel signature is unavailable (Windows); Linux uses SDKCall.
 */
void RestoreViewModelByObject(int client)
{
    if (!g_bWindowsBuild)
        return;

    Address player = GetEntityAddress(client);
    if (player == Address_Null)
        return;

    Address flag = player + view_as<Address>(0x1acc);
    if (LoadFromAddress(flag, NumberType_Int8) == 1)
        return;

    Address obj = player + view_as<Address>(0x1a44);
    Address vtbl = view_as<Address>(LoadFromAddress(obj, NumberType_Int32));
    if (vtbl == Address_Null)
        return;

    Address fn = view_as<Address>(LoadFromAddress(vtbl, NumberType_Int32));
    if (fn == Address_Null)
        return;

    // Call only when the virtual function address lies within the server module (within 16 MB of SetViewEntity);
    // avoids calling an invalid address on a non-Windows layout when the signature is missing.
    if (g_addrSetViewEntity == Address_Null)
        return;
    int fnAddr = view_as<int>(fn);
    int refAddr = view_as<int>(g_addrSetViewEntity);
    if (fnAddr < refAddr - 0x1000000 || fnAddr > refAddr + 0x1000000)
        return;

    StartPrepSDKCall(SDKCall_Raw);
    if (!PrepSDKCall_SetAddress(fn))
        return;
    PrepSDKCall_AddParameter(SDKType_PlainOldData, SDKPass_Plain);
    Handle call = EndPrepSDKCall();
    if (call == null)
        return;

    SDKCall(call, obj, flag);
    StoreToAddress(flag, 1, NumberType_Int8);
    CloseHandle(call);

    if (g_cDebug.BoolValue)
        PrintToServer("%s camera restore using the viewmodel-object fallback (Windows ShowViewModel is inlined)", LOG_TAG);
}

/**
 * Fully restore a player from camera state through engine CBasePlayer paths:
 *   SetViewEntity(NULL)   → m_hViewEntity / engine view
 *   EnableControl(true)   → release camera/position control lock
 *   ShowViewModel(true)   → restore first-person viewmodel
 * CSurvivorCamera::Disable performs these three steps on the target player; SDKCall invokes the original function,
 * so it works even if the camera entity has already been destroyed by the map.
 */
void ForceResetPlayerCameraView(int client)
{
    if (client < 1 || client > MaxClients || !IsClientInGame(client))
        return;

    if (g_hSDK_SetViewEntity != null)
    {
        SDKCall(g_hSDK_SetViewEntity, GetEntityAddress(client), Address_Null);
    }
    else
    {
        if (HasEntProp(client, Prop_Send, "m_hViewEntity"))
            SetEntPropEnt(client, Prop_Send, "m_hViewEntity", -1);
        if (HasEntProp(client, Prop_Data, "m_hViewEntity"))
            SetEntPropEnt(client, Prop_Data, "m_hViewEntity", -1);
        SetClientViewEntity(client, client);
    }

    if (g_hSDK_EnableControl != null)
        SDKCall(g_hSDK_EnableControl, GetEntityAddress(client), 1);

    if (g_hSDK_ShowViewModel != null)
        SDKCall(g_hSDK_ShowViewModel, GetEntityAddress(client), 1);
    else
        RestoreViewModelByObject(client);
}

// ============================================================================
//  Role slots and counterpart pairing
// ============================================================================

/**
 * Correct cross-generation counterpart pairing:
 *   Nick(0) ↔ Bill(4)
 *   Rochelle(1) ↔ Zoey(5)
 *   Coach(2) ↔ Louis(7)
 *   Ellis(3) ↔ Francis(6)
 * Matches the internal mapping of Windows 2243 GetCharacterDisplayName.
 */
int GetCounterpartCharacter(int character)
{
    switch (character)
    {
        case 0: return 4;    // Nick → Bill
        case 1: return 5;    // Rochelle → Zoey
        case 2: return 7;    // Coach → Louis
        case 3: return 6;    // Ellis → Francis
        case 4: return 0;    // Bill → Nick
        case 5: return 1;    // Zoey → Rochelle
        case 6: return 3;    // Francis → Ellis
        case 7: return 2;    // Louis → Coach
    }
    return -1;
}

/**
 * Convert a map selector string (such as "nick", "Bill", "Gambler") to a character enum.
 * Supports standard names and model aliases accepted by GetCharacterFromName; returns -1 for non-character names.
 */
int GetCharacterFromSelectorName(const char[] name)
{
    if (StrEqual(name, "nick", false) || StrEqual(name, "gambler", false))
        return 0;
    if (StrEqual(name, "rochelle", false) || StrEqual(name, "producer", false))
        return 1;
    if (StrEqual(name, "coach", false))
        return 2;
    if (StrEqual(name, "ellis", false) || StrEqual(name, "mechanic", false))
        return 3;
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

/** Whether the requested character belongs to the map's original-generation role slots. */
bool IsMapGenerationCharacter(int character)
{
    if (!g_bActiveMap)
        return false;

    if (g_iMapSet == 2)
        return (character >= 0 && character <= 3);
    if (g_iMapSet == 1)
        return (character >= 4 && character <= 7);

    return false;
}

bool IsEligibleSurvivorForRole(int client)
{
    return (IsClientInGame(client)
            && GetClientTeam(client) == TEAM_SURVIVOR
            && IsPlayerAlive(client));
}

int FindTeam2ByCharacter(int character, bool aliveOnly)
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsSurvivorClient(i))
            continue;
        if (aliveOnly && !IsPlayerAlive(i))
            continue;
        if (HasEntProp(i, Prop_Send, "m_survivorCharacter")
            && GetEntProp(i, Prop_Send, "m_survivorCharacter") == character)
        {
            return i;
        }
    }
    return 0;
}

/** Whether a guardian/cameo bot (team 4) occupies that character; used to keep reverse mapping from affecting cameos. */
int FindGuardianByCharacter(int character)
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || GetClientTeam(i) != TEAM_GUARDIAN)
            continue;
        if (HasEntProp(i, Prop_Send, "m_survivorCharacter")
            && GetEntProp(i, Prop_Send, "m_survivorCharacter") == character)
        {
            return i;
        }
    }
    return 0;
}

void ClearRoleAssignments()
{
    for (int i = 0; i < MAX_SURV_CHAR; i++)
        g_iRoleOwner[i] = 0;
    for (int i = 0; i <= MaxClients; i++)
    {
        g_iClientRole[i] = -1;
        g_iMirrorRole[i] = -1;
    }
}

void AssignRole(int client, int role, bool logIt)
{
    g_iRoleOwner[role] = client;
    g_iClientRole[client] = role;

    if (logIt && g_cDebug.BoolValue)
    {
        PrintToServer("%s slot assignment: %s=%d (char=%d) → map role %s(%d)",
                      LOG_TAG, IsFakeClient(client) ? "bot" : "player", client,
                      GetEntProp(client, Prop_Send, "m_survivorCharacter"),
                      g_sCharacterNames[role], role);
    }
}

/**
 * Role slot assignment (for ForceSurvivorPositions):
 *   L4D2 map: map role slots 0..3 (Nick/Rochelle/Coach/Ellis);
 *   L4D1 map: map role slots 4..7 (Bill/Zoey/Francis/Louis).
 *
 *   pass 1: characters native to the map generation take their own slots first;
 *   pass 2: opposite-generation survivors take counterpart slots first (when free);
 *   pass 3: remaining survivors (counterpart slot taken or custom character) fill free slots in order.
 *
 * Iterates only alive team 2 survivors; team 4 guardians do not participate and are not rewritten.
 */
void RebuildRoleAssignments(bool logIt)
{
    ClearRoleAssignments();

    if (!IsActive())
        return;

    int roleStart = (g_iMapSet == 1) ? 4 : 0;
    int roleEnd   = roleStart + 3;

    // pass 1: native map-generation characters
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsEligibleSurvivorForRole(i) || g_iClientRole[i] != -1)
            continue;

        int ch = GetEntProp(i, Prop_Send, "m_survivorCharacter");
        if (ch >= roleStart && ch <= roleEnd && g_iRoleOwner[ch] == 0)
            AssignRole(i, ch, logIt);
    }

    // pass 2: opposite-generation counterparts
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsEligibleSurvivorForRole(i) || g_iClientRole[i] != -1)
            continue;

        int ch = GetEntProp(i, Prop_Send, "m_survivorCharacter");
        int cp = GetCounterpartCharacter(ch);
        if (cp >= roleStart && cp <= roleEnd && g_iRoleOwner[cp] == 0)
            AssignRole(i, cp, logIt);
    }

    // pass 3: fill free slots (L4D1 counterpart taken or custom character)
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsEligibleSurvivorForRole(i) || g_iClientRole[i] != -1)
            continue;

        for (int r = roleStart; r <= roleEnd; r++)
        {
            if (g_iRoleOwner[r] == 0)
            {
                AssignRole(i, r, logIt);
                break;
            }
        }
    }

    // Position-borrowing role: every survivor without a primary slot (8-character counterparts, and
    // extra copies of the same character beyond 8) is assigned a map-generation role name so ForceSurvivorPositions
    // can match named positions and avoid fallback positions without a SurvivorName.
    //
    // Rules:
    //   · a survivor already of the map generation (e.g. a Nick/Rochelle/Coach/Ellis copy on an L4D2 map)
    //     → borrows its own character name;
    //   · an opposite-generation character (e.g. Bill/Zoey/Francis/Louis on an L4D2 map) → borrows the counterpart character.
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsEligibleSurvivorForRole(i) || g_iClientRole[i] != -1)
            continue;

        int ch = GetEntProp(i, Prop_Send, "m_survivorCharacter");
        int role = -1;
        if (ch >= roleStart && ch <= roleEnd)
        {
            role = ch;
        }
        else
        {
            int cp = GetCounterpartCharacter(ch);
            if (cp >= roleStart && cp <= roleEnd)
                role = cp;
        }

        if (role < 0)
            continue;

        g_iMirrorRole[i] = role;
        if (logIt && g_cDebug.BoolValue)
        {
            PrintToServer("%s position-borrowing role: %s=%d (char=%d) → %s(%d)",
                          LOG_TAG, IsFakeClient(i) ? "bot" : "player", i, ch,
                          g_sCharacterNames[role], role);
        }
    }
}

// ============================================================================
// Input Post: resolve position → record batch → mirror counterpart survivor
// ============================================================================
public MRESReturn Hook_InputTeleportPost(int pThis, DHookParam hParams)
{
    if (!IsActive() || g_bFiring || !IsSurvivorClient(pThis))
        return MRES_Ignored;

    // ★ Without a cross-generation counterpart (pure L4D2 team / pure L4D1 team / single-generation map), leave everything to the map:
    //   do not record a batch, fill, mirror, or change control state. Pure L4D2 maps like saltwell_3_d
    //   therefore no longer have their Easter egg scenes dragged or broken by this plugin.
    int mate = FindSlotMate(pThis);
    if (mate <= 0)
        return MRES_Ignored;

    // In reverse mode (L4D2 map), the map's native L4D1 character selectors (!zoey / !louis / !francis)
    // belong to cameo guardian scenes or custom-map logic and are not this plugin's L4D2 role slot mapping.
    // In particular, cameo isolation blocks team 2 inputs in Pre — DHooks' Post still enters here, and
    // treating such a "not actually executed/blocked" input as the batch start would drag the whole team to the target's current location.
    // Take over only when this teleport was actually mapped by this plugin's reverse FindEntityByName; otherwise leave it to the map/cameo isolation.
    if (g_iMapSet == 2)
    {
        int targetChar = GetEntProp(pThis, Prop_Send, "m_survivorCharacter");
        if (targetChar >= 4 && targetChar <= 7)
        {
            bool mappedByRoleSelector = (g_fRoleSelectorTime[pThis] > 0.0
                                         && (GetGameTime() - g_fRoleSelectorTime[pThis]) <= ROLE_SELECTOR_WINDOW);

            if (!mappedByRoleSelector)
            {
                if (g_cDebug.BoolValue)
                {
                    PrintToServer("%s ignoring map-native L4D1 character teleport: %s=%d char=%d (leaving to map/cameo isolation, no batch started)",
                                  LOG_TAG, IsFakeClient(pThis) ? "bot" : "player", pThis, targetChar);
                }
                return MRES_Ignored;
            }
        }
    }

    float origin[3];
    GetClientAbsOrigin(pThis, origin);

    char station[64];
    bool hasStation = FindStationNear(origin, STATION_RADIUS, station, sizeof(station));

    // In reverse mode, when the destination matches no info_survivor_position, it usually means:
    //   · the input was blocked by cameo isolation/another plugin and the target did not move;
    //   · the map's position entity was removed or the input failed.
    // Never use "same position" as the full-team fill destination here, or L4D2 survivors would be dragged near L4D1 survivors/guardians.
    if (g_iMapSet == 2 && !hasStation)
    {
        if (g_cDebug.BoolValue)
        {
            PrintToServer("%s reverse destination matched no position, skipping batch: %s=%d",
                          LOG_TAG, IsFakeClient(pThis) ? "bot" : "player", pThis);
        }
        return MRES_Ignored;
    }

    if (g_cDebug.BoolValue)
        PrintToServer("%s teleport: %s=%d destination position=%s",
                      LOG_TAG, IsFakeClient(pThis) ? "bot" : "player", pThis,
                      hasStation ? station : "(no matching position)");

    TrackBatch(pThis, origin, hasStation, station);

    // Forward (L4D1 map): after an L4D1 selector hits a native L4D1 character, mirror the L4D2 counterpart too.
    // Reverse (L4D2 map): when both native L4D2 and L4D1 counterparts are present, the native character
    //   owns a slot and is hit directly by the map; the L4D1 counterpart has no slot (g_iClientRole=-1), so
    //   it is mirrored to the same position here, giving the same "L4D1 + L4D2" double hit as forward mode.
    //   If the counterpart already owns another slot, it is not teleported again to avoid duplicate teleports.
    // Uncovered survivors are filled at batch end only when l4d2_slotmirror_batch_fill is enabled.
    if (g_iMapSet == 1)
    {
        FireTeleport(mate, hasStation, station, origin);
    }
    else if (g_iMapSet == 2)
    {
        if (g_iClientRole[mate] == -1)
            FireTeleport(mate, hasStation, station, origin);
    }

    return MRES_Ignored;
}

void TrackBatch(int client, const float origin[3], bool hasStation, const char[] station)
{
    if (!g_bBatchActive)
    {
        for (int i = 0; i <= MaxClients; i++)
            g_bMoved[i] = false;

        g_bBatchActive = true;
    }

    g_bMoved[client]   = true;
    g_fBatchEnd        = GetGameTime() + BATCH_IDLE_TIME;

    g_bHasBatchStation = hasStation;
    if (hasStation)
        strcopy(g_sBatchStation, sizeof(g_sBatchStation), station);

    g_vBatchOrigin[0] = origin[0];
    g_vBatchOrigin[1] = origin[1];
    g_vBatchOrigin[2] = origin[2];
}

/**
 * Find the other survivor that is the "counterpart" of the given player
 *
 * Character enum: Nick=0 Rochelle=1 Coach=2 Ellis=3 / Bill=4 Zoey=5 Francis=6 Louis=7
 * Counterpart pairs: 0↔4 (Nick↔Bill), 1↔5 (Rochelle↔Zoey),
 *           2↔7 (Coach↔Louis), 3↔6 (Ellis↔Francis)
 */
int FindSlotMate(int client)
{
    int ch = GetEntProp(client, Prop_Send, "m_survivorCharacter");

    int target = GetCounterpartCharacter(ch);
    if (target < 0)
        return 0;

    for (int i = 1; i <= MaxClients; i++)
    {
        if (i == client || !IsSurvivorClient(i) || !IsPlayerAlive(i))
            continue;

        if (GetEntProp(i, Prop_Send, "m_survivorCharacter") == target)
            return i;
    }

    return 0;
}

/**
 * Teleport the target player with the same map input (pose/lock matches native)
 */
void FireTeleport(int client, bool hasStation, const char[] station, const float origin[3], bool fromBatch = false)
{
    // ★ Do not mark "handled" unconditionally here: mark only after **actually teleported/actually queued**,
    //   otherwise a full queue would wrongly mark the player as handled and batch fill would not retry them.

    if (!hasStation || station[0] == '\0')
    {
        // Without a position name, teleport directly to the destination (TeleportEntity does not re-enter the hooked function)
        TeleportEntity(client, origin, NULL_VECTOR, NULL_VECTOR);
        g_bMoved[client] = true;
        g_bMirrorPositioned[client] = true;

        if (g_cDebug.BoolValue)
            PrintToServer("%s %s: %s=%d → (same position)",
                          LOG_TAG, fromBatch ? "batch fill" : "mirror teleport",
                          IsFakeClient(client) ? "bot" : "player", client);
        return;
    }

    if (g_iPendingCount >= PENDING_MAX)
    {
        // Queue full: do not enqueue or mark handled; let batch fill retry later
        if (g_cDebug.BoolValue)
            PrintToServer("%s mirror queue full, skipping this time: %s=%d",
                          LOG_TAG, IsFakeClient(client) ? "bot" : "player", client);
        return;
    }

    g_iPendingClient[g_iPendingCount] = client;
    strcopy(g_sPendingStation[g_iPendingCount], 64, station);
    g_iPendingCount++;
    g_bMoved[client] = true;
    g_bMirrorPositioned[client] = true;

    if (g_cDebug.BoolValue)
        PrintToServer("%s %s: %s=%d → %s",
                      LOG_TAG, fromBatch ? "batch fill queued" : "mirror queued",
                      IsFakeClient(client) ? "bot" : "player", client, station);

    if (!g_bPendingScheduled)
    {
        g_bPendingScheduled = true;
        RequestFrame(Frame_FlushMirror);
    }
}

/**
 * Execute all mirror teleports next frame
 *
 * ★ Key point: the same input must be called **after** the hooked function returns,
 *   otherwise a nested detour forms (observed DHooks error:
 *   "Failed to find return address of original function", followed by a crash).
 */
public void Frame_FlushMirror()
{
    g_bPendingScheduled = false;

    g_bFiring           = true;

    for (int i = 0; i < g_iPendingCount; i++)
    {
        int client          = g_iPendingClient[i];
        g_iPendingClient[i] = 0;

        if (!IsSurvivorClient(client) || !IsPlayerAlive(client))
            continue;

        SetVariantString(g_sPendingStation[i]);
        AcceptEntityInput(client, "TeleportToSurvivorPosition", 0, 0);

        if (g_cDebug.BoolValue)
            PrintToServer("%s mirror executing: %s=%d → %s",
                          LOG_TAG, IsFakeClient(client) ? "bot" : "player", client, g_sPendingStation[i]);
    }

    g_bFiring       = false;
    g_iPendingCount = 0;
}

/**
 * The map's ReleaseFromSurvivorPosition goes only to the one person hit by a character selector.
 * A counterpart player placed in a position by mirroring/batch fill would stay
 * in the EnableControl(false) lock set by SetPlayerPositionEntity unless released in sync.
 *
 * The Post hook finds the counterpart partner; if it was indeed placed in a position by mirroring, queue a
 * Release for the next frame, avoiding re-entering the same function inside the detour and crashing.
 */
public MRESReturn Hook_InputReleaseFromPosPost(int pThis, DHookParam hParams)
{
    if (!IsActive() || !IsSurvivorClient(pThis))
        return MRES_Ignored;

    g_bMirrorPositioned[pThis] = false;

    if (g_bReleasingMirror)
        return MRES_Ignored;

    int mate = FindSlotMate(pThis);
    if (mate <= 0 || !IsPlayerAlive(mate) || !g_bMirrorPositioned[mate])
        return MRES_Ignored;

    QueueMirrorRelease(mate);
    return MRES_Ignored;
}

void QueueMirrorRelease(int client)
{
    for (int i = 0; i < g_iPendingReleaseCount; i++)
    {
        if (g_iPendingRelease[i] == client)
            return;
    }

    if (g_iPendingReleaseCount >= PENDING_MAX)
        return;

    g_iPendingRelease[g_iPendingReleaseCount++] = client;

    if (!g_bPendingReleaseScheduled)
    {
        g_bPendingReleaseScheduled = true;
        RequestFrame(Frame_FlushRelease);
    }

    if (g_cDebug.BoolValue)
    {
        PrintToServer("%s mirror position release queued: %s=%d (counterpart partner)",
                      LOG_TAG, IsFakeClient(client) ? "bot" : "player", client);
    }
}

public void Frame_FlushRelease()
{
    g_bPendingReleaseScheduled = false;
    g_bReleasingMirror = true;

    for (int i = 0; i < g_iPendingReleaseCount; i++)
    {
        int client = g_iPendingRelease[i];
        g_iPendingRelease[i] = 0;

        if (!IsSurvivorClient(client) || !IsPlayerAlive(client))
            continue;

        AcceptEntityInput(client, "ReleaseFromSurvivorPosition", 0, 0);
        g_bMirrorPositioned[client] = false;

        if (g_cDebug.BoolValue)
        {
            PrintToServer("%s mirror position release executing: %s=%d",
                          LOG_TAG, IsFakeClient(client) ? "bot" : "player", client);
        }
    }

    g_bReleasingMirror = false;
    g_iPendingReleaseCount = 0;
}

public MRESReturn Hook_InputAddOutputPost(int pThis, DHookParam hParams)
{
    if (!IsActive() || g_bMirroringAddOutput || !IsSurvivorClient(pThis))
        return MRES_Ignored;

    char value[128];
    if (!GetCameraInputString(hParams, value, sizeof(value)))
        return MRES_Ignored;

    if (strncmp(value, "origin ", 7, false) != 0)
        return MRES_Ignored;

    int mate = FindSlotMate(pThis);
    if (mate <= 0 || !IsPlayerAlive(mate))
        return MRES_Ignored;

    QueueAddOutputMirror(mate, value);
    return MRES_Ignored;
}

void QueueAddOutputMirror(int client, const char[] value)
{
    for (int i = 0; i < g_iPendingAddOutCount; i++)
    {
        if (g_iPendingAddOutClient[i] == client
            && StrEqual(g_sPendingAddOutValue[i], value, false))
        {
            return;
        }
    }

    if (g_iPendingAddOutCount >= PENDING_MAX)
        return;

    g_iPendingAddOutClient[g_iPendingAddOutCount] = client;
    strcopy(g_sPendingAddOutValue[g_iPendingAddOutCount], 128, value);
    g_iPendingAddOutCount++;

    if (!g_bPendingAddOutScheduled)
    {
        g_bPendingAddOutScheduled = true;
        RequestFrame(Frame_FlushAddOutputMirror);
    }

    if (g_cDebug.BoolValue)
    {
        PrintToServer("%s mirror AddOutput queued: %s=%d → %s",
                      LOG_TAG, IsFakeClient(client) ? "bot" : "player", client, value);
    }
}

public void Frame_FlushAddOutputMirror()
{
    g_bPendingAddOutScheduled = false;
    g_bMirroringAddOutput = true;

    for (int i = 0; i < g_iPendingAddOutCount; i++)
    {
        int client = g_iPendingAddOutClient[i];
        g_iPendingAddOutClient[i] = 0;

        if (!IsSurvivorClient(client) || !IsPlayerAlive(client))
            continue;

        SetVariantString(g_sPendingAddOutValue[i]);
        AcceptEntityInput(client, "AddOutput", 0, 0);

        if (g_cDebug.BoolValue)
        {
            PrintToServer("%s mirror AddOutput executing: %s=%d → %s",
                          LOG_TAG, IsFakeClient(client) ? "bot" : "player", client,
                          g_sPendingAddOutValue[i]);
        }
    }

    g_bMirroringAddOutput = false;
    g_iPendingAddOutCount = 0;
}

// ============================================================================
// End of batch: fill survivors not teleported by this batch
// ============================================================================
public Action Timer_BatchCheck(Handle timer)
{
    // Safety fallback: if the ForceSurvivorPositions end forward never fires,
    // the GetCharacterDisplayName slot-name mapping must not linger for the whole round.
    if (g_iForcePositionsDepth > 0 && GetGameTime() > g_fForcePositionsDeadline)
    {
        g_iForcePositionsDepth = 0;
        g_fForcePositionsDeadline = 0.0;

        if (g_cDebug.BoolValue)
            PrintToServer("%s ForceSurvivorPositions end signal timed out, display-name mapping reset", LOG_TAG);
    }

    if (!g_bBatchActive || !IsActive())
        return Plugin_Continue;

    if (GetGameTime() < g_fBatchEnd)
        return Plugin_Continue;

    // Full-team filling is off by default: many map scenes should move only specific characters, and dragging uncovered players
    // to the last position breaks the scene (saltwell_3_d, etc.). Enable it with the cvar when needed.
    if (g_cBatchFill.BoolValue)
    {
        for (int i = 1; i <= MaxClients; i++)
        {
            if (!IsSurvivorClient(i) || g_bMoved[i] || !IsPlayerAlive(i))
                continue;

            FireTeleport(i, g_bHasBatchStation, g_sBatchStation, g_vBatchOrigin, true);
        }
    }

    if (g_cDebug.BoolValue)
        PrintToServer("%s batch ended (%s, full-team fill=%d)", LOG_TAG,
                      g_bHasBatchStation ? g_sBatchStation : "same position",
                      g_cBatchFill.BoolValue ? 1 : 0);

    ResetBatch();
    return Plugin_Continue;
}

void ResetBatch()
{
    g_bBatchActive     = false;
    g_fBatchEnd        = 0.0;
    g_bHasBatchStation = false;
    g_sBatchStation[0] = '\0';

    for (int i = 0; i <= MaxClients; i++)
        g_bMoved[i] = false;
}

// ============================================================================
// Utilities
// ============================================================================

bool IsActive()
{
    return (g_cEnable.BoolValue && g_bActiveMap);
}

bool IsSurvivorClient(int ent)
{
    return (ent >= 1 && ent <= MaxClients
            && IsClientInGame(ent) && GetClientTeam(ent) == TEAM_SURVIVOR);
}

/**
 * Find the info_survivor_position closest to the given coordinates and get its targetname
 *
 * Used to infer the position name the map originally used from the "destination" (instead of unavailable inputdata parsing).
 */
bool FindStationNear(const float origin[3], float radius, char[] name, int maxlen)
{
    name[0]        = '\0';

    float bestDist = radius * radius;
    int   bestEnt  = -1;

    int   ent      = -1;
    while ((ent = FindEntityByClassname(ent, "info_survivor_position")) != -1)
    {
        float pos[3];
        GetEntPropVector(ent, Prop_Data, "m_vecOrigin", pos);

        float d = GetVectorDistance(origin, pos, true);
        if (d < bestDist)
        {
            bestDist = d;
            bestEnt  = ent;
        }
    }

    if (bestEnt <= 0)
        return false;

    GetEntPropString(bestEnt, Prop_Data, "m_iName", name, maxlen);
    return (name[0] != '\0');
}

// ============================================================================
//  CGlobalEntityList::FindEntityByName: reverse (L4D2 map) map selector mapping
// ============================================================================
/**
 * Map output targets, point_viewcontrol_survivor Enable parameters,
 * point_viewcontrol_multiplayer targets, etc., when resolving `!nick`, all end up entering
 * CGlobalEntityList::FindEntityByName (internally, the ! prefix goes through FindEntityProcedural
 * → GetCharacterFromName → GetPlayerByCharacter).
 *
 * Reverse mode intervenes only on L4D2 maps, when an L4D2 character 0..3 is requested and the slot owner is not
 * a native L4D2 character (opposite-generation/custom character owns the slot), returning the owner entity index.
 * Pure native L4D2 slots pass through: native resolution returns the same owner.
 * Requests for L4D1 characters (4..7) or special selectors (!self/!activator/...) always pass through,
 * so guardian/cameo scenes and normal engine logic are unaffected.
 *
 * Why not do a global reverse replacement in GetPlayerByCharacter:
 * Engine features such as bot filling (AddSurvivorBot(8), etc.), respawning, and the director call
 * GetPlayerByCharacter directly to decide whether an L4D2 character is occupied; returning an L4D1 survivor
 * would make the engine think all four L4D2 characters are occupied, causing side effects such as no bot filling.
 * Intercepting only real cross-generation mappings in FindEntityByName covers map/camera needs
 * while avoiding impact on pure native maps and engine bot filling.
 */
public MRESReturn Hook_FindEntityByName_Pre(DHookReturn hReturn, DHookParam hParams)
{
    if (!IsActive() || g_iMapSet != 2 || hParams == null || hReturn == null)
        return MRES_Ignored;

    if (DHookIsNullParam(hParams, 2))
        return MRES_Ignored;

    char selector[32];
    DHookGetParamString(hParams, 2, selector, sizeof(selector));
    if (selector[0] != '!')
        return MRES_Ignored;

    int requested = GetCharacterFromSelectorName(selector[1]);
    if (requested < 0 || requested > 3)
        return MRES_Ignored;    // pass through L4D1 characters/guardians/special selectors

    // Camera counterpart: on internal Enable / Disable cleanup, point the target at the counterpart survivor once.
    if (requested == g_iCameraOverrideRole && g_iCameraOverrideOwner > 0)
    {
        int overrideOwner = g_iCameraOverrideOwner;
        DHookSetReturn(hReturn, overrideOwner);

        if (g_cDebug.BoolValue)
        {
            PrintToServer("%s camera counterpart selector override: %s → %s=%d",
                          LOG_TAG, selector,
                          IsFakeClient(overrideOwner) ? "bot" : "player", overrideOwner);
        }

        return MRES_Supercede;
    }

    // Do not intervene when a guardian occupies that L4D2 character (protect team 4)
    if (FindGuardianByCharacter(requested) > 0)
        return MRES_Ignored;

    RebuildRoleAssignments(false);
    int owner = g_iRoleOwner[requested];
    if (owner <= 0 || !IsSurvivorClient(owner))
        return MRES_Ignored;

    int ownerChar = GetEntProp(owner, Prop_Send, "m_survivorCharacter");

    // ★ Pure native L4D2 slots (native characters own slots first with 8 characters, or pure L4D2 team):
    //   native FindEntityByName returns the same owner, so the plugin does not need to intervene at all.
    //   Pass through without logging, tripping the breaker, or recording; this avoids pure L4D2 maps like saltwell_3_d
    //   having normal output re-resolved or wrongly cut off by the plugin.
    if (ownerChar == requested)
        return MRES_Ignored;

    // The selector truly needs mapping only when an opposite-generation/custom character owns the slot.
    // High-frequency protection still checks consecutive frames/16 same-frame hits (normal map output may resolve selectors multiple times).
    int tick = GetGameTickCount();

    if (tick < g_iBurstMuteUntilTick)
    {
        DHookSetReturn(hReturn, -1);
        return MRES_Supercede;
    }

    if (requested == g_iBurstChar)
    {
        if (tick == g_iBurstLastTick)
        {
            g_iBurstSameTick++;
        }
        else
        {
            if (tick == g_iBurstLastTick + 1)
                g_iBurstFrames++;
            else
                g_iBurstFrames = 1;

            g_iBurstLastTick = tick;
            g_iBurstSameTick = 1;
        }
    }
    else
    {
        g_iBurstChar = requested;
        g_iBurstLastTick = tick;
        g_iBurstFrames = 1;
        g_iBurstSameTick = 1;
    }

    bool frameLoop = (g_iBurstFrames >= SELECTOR_BURST_FRAMES);
    bool sameTickLoop = (g_iBurstSameTick >= SELECTOR_BURST_SAME_TICK);
    if (frameLoop || sameTickLoop)
    {
        if (frameLoop)
        {
            g_iBurstMuteUntilTick = tick + SELECTOR_BURST_MUTE_TICKS;
            PrintToServer("%s selector %s resolved repeatedly for %d consecutive frames (%d times in the same frame, tick=%d); truncating to empty for %d ticks to prevent an infinite loop",
                          LOG_TAG, selector, g_iBurstFrames, g_iBurstSameTick,
                          tick, SELECTOR_BURST_MUTE_TICKS);
        }
        else
        {
            // Truncate only the rest of the current frame; recover immediately next frame. This avoids cases like saltwell_3_d where
            // trigger-volume re-entry causes same-frame repeats, and a 60-tick mute would swallow later normal
            // 31.5s/next-stage teleports, preventing the Easter egg scene from advancing.
            g_iBurstMuteUntilTick = tick + 1;
            PrintToServer("%s selector %s resolved %d times in the same frame (tick=%d); truncating only for this frame (recovers next frame)",
                          LOG_TAG, selector, g_iBurstSameTick, tick);
        }

        g_iBurstChar = -1;
        g_iBurstFrames = 0;
        g_iBurstSameTick = 0;
        g_iBurstLastTick = 0;

        DHookSetReturn(hReturn, -1);
        return MRES_Supercede;
    }

    // The Functions config return type is cbaseentity: return the entity index.
    DHookSetReturn(hReturn, owner);
    g_fRoleSelectorTime[owner] = GetGameTime();

    if (g_cDebug.BoolValue)
    {
        PrintToServer("%s reverse FindEntityByName: %s → %s=%d (char=%d, role=%d)",
                      LOG_TAG, selector,
                      IsFakeClient(owner) ? "bot" : "player", owner,
                      ownerChar, requested);
    }

    return MRES_Supercede;
}

// ============================================================================
//  CSceneEntity::FindNamedEntity: scene actor alias fallback to slot survivor
// ============================================================================
/**
 * When CSceneEntity resolves scene actors, aliases like "Coach"/"Mechanic"/"Producer"/"Gambler"
 * call GetPlayerByCharacter directly; if a reverse map has only L4D1 survivors,
 * native lookup finds no L4D2 character and the scene reports "unable to find actor named".
 *
 * Fall back here only when all of the following hold:
 *   · the current map is L4D2 and the plugin is active;
 *   · no native alive survivor of that character exists (any team, matching native GetPlayerByCharacter);
 *   · the slot role maps to an alive team 2 survivor.
 * When a native L4D2 character exists, leave it entirely to native behavior, preserving 8-character behavior.
 */
int GetL4D2RoleFromSceneActorName(const char[] name)
{
    if (StrEqual(name, "Nick", false) || StrEqual(name, "Gambler", false))
        return 0;
    if (StrEqual(name, "Rochelle", false) || StrEqual(name, "Producer", false))
        return 1;
    if (StrEqual(name, "Coach", false))
        return 2;
    if (StrEqual(name, "Ellis", false) || StrEqual(name, "Mechanic", false))
        return 3;

    return -1;
}

public MRESReturn Hook_CSceneFindNamedEntity_Pre(DHookReturn hReturn, DHookParam hParams)
{
    if (!IsActive() || g_iMapSet != 2 || hParams == null || hReturn == null)
        return MRES_Ignored;

    if (DHookIsNullParam(hParams, 1))
        return MRES_Ignored;

    char name[64];
    DHookGetParamString(hParams, 1, name, sizeof(name));

    int role = GetL4D2RoleFromSceneActorName(name);
    if (role < 0)
        return MRES_Ignored;

    // When a native L4D2 character is present, let native GetPlayerByCharacter handle it.
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || !IsPlayerAlive(i))
            continue;

        if (HasEntProp(i, Prop_Send, "m_survivorCharacter")
            && GetEntProp(i, Prop_Send, "m_survivorCharacter") == role)
        {
            return MRES_Ignored;
        }
    }

    RebuildRoleAssignments(false);
    int owner = g_iRoleOwner[role];

    if (owner > 0 && IsSurvivorClient(owner) && IsPlayerAlive(owner))
    {
        DHookSetReturn(hReturn, owner);

        if (g_cDebug.BoolValue)
        {
            PrintToServer("%s CScene actor %s has no native L4D2 character, falling back to slot role → %s=%d (char=%d, role=%d)",
                          LOG_TAG, name,
                          IsFakeClient(owner) ? "bot" : "player", owner,
                          GetEntProp(owner, Prop_Send, "m_survivorCharacter"), role);
        }

        return MRES_Supercede;
    }

    return MRES_Ignored;
}

// ============================================================================
//  InputCancelCurrentScene: non-native role slot protection
// ============================================================================
/**
 * The map may send CancelCurrentScene through a selector like !coach to clean up an L4D2 character scene.
 * Reverse slot mapping may point !coach at an L4D1/custom survivor; this input internally triggers
 * the "SceneCancelled" voice/response chain, and a mismatched target character may make the response repeatedly resolve
 * the same !coach selector (seen as the server CPU locking up).
 *
 * Native L4D2 role slots (char == role) pass through, preserving map intent;
 * non-native slots (owned by L4D1/custom characters) are skipped, equivalent to the character not being found natively.
 */
public MRESReturn Hook_InputCancelCurrentScene_Pre(int pThis, DHookParam hParams)
{
    if (!IsActive() || g_iMapSet != 2 || !IsSurvivorClient(pThis))
        return MRES_Ignored;

    // Elevator !coach loops and similar: the map/response chain sends repeated
    // CancelCurrentScene to the same target in the same frame. This used to rely on the FindEntityByName 16-per-frame breaker, but normal entity
    // output may itself resolve selectors multiple times (false hits on maps like saltwell), so fast suppression was moved
    // to the CancelCurrentScene input layer: from the 4th same-frame call, skip the original input and mute 60 ticks.
    int tick = GetGameTickCount();
    if (g_iCancelMuteTarget == pThis && tick < g_iCancelMuteUntilTick)
        return MRES_Supercede;

    if (g_iCancelBurstTarget == pThis && g_iCancelBurstTick == tick)
    {
        g_iCancelBurstCount++;
    }
    else
    {
        g_iCancelBurstTarget = pThis;
        g_iCancelBurstTick = tick;
        g_iCancelBurstCount = 1;
    }

    if (g_iCancelBurstCount >= CANCEL_BURST_SAME_TICK)
    {
        g_iCancelMuteTarget = pThis;
        g_iCancelMuteUntilTick = tick + CANCEL_BURST_MUTE_TICKS;
        PrintToServer("%s detected %s=%d with %d CancelCurrentScene repeats in the same frame (tick=%d), fast-suppressed for %d ticks",
                      LOG_TAG, IsFakeClient(pThis) ? "bot" : "player", pThis,
                      g_iCancelBurstCount, tick, CANCEL_BURST_MUTE_TICKS);
        return MRES_Supercede;
    }

    int charType = GetEntProp(pThis, Prop_Send, "m_survivorCharacter");
    int role = g_iClientRole[pThis];

    if (role >= 0 && role <= 3 && charType != role)
    {
        // The original InputCancelCurrentScene first sends "Cancel" to the player's m_hViewEntity,
        // then plays the SceneCancelled voice/response. Here we only do the former and skip the latter:
        // this avoids the response self-loop while still satisfying the map/script "cancel current view/scene" condition,
        // so they do not keep resending !coach CancelCurrentScene because the target is still present.
        int viewEnt = -1;
        if (HasEntProp(pThis, Prop_Send, "m_hViewEntity"))
            viewEnt = GetEntPropEnt(pThis, Prop_Send, "m_hViewEntity");

        if (viewEnt > 0 && IsValidEntity(viewEnt))
            AcceptEntityInput(viewEnt, "Cancel");

        if (g_cDebug.BoolValue)
        {
            char viewClass[64];
            viewClass[0] = '\0';
            if (viewEnt > 0 && IsValidEntity(viewEnt))
                GetEntityClassname(viewEnt, viewClass, sizeof(viewClass));

            PrintToServer("%s skipping CancelCurrentScene on non-native slot: %s=%d (char=%d, role=%d, view cancelled=%d/%s)",
                          LOG_TAG, IsFakeClient(pThis) ? "bot" : "player", pThis,
                          charType, role, viewEnt, viewClass);
        }
        return MRES_Supercede;
    }

    if (g_cDebug.BoolValue)
    {
        PrintToServer("%s CancelCurrentScene: %s=%d (char=%d, role=%d) native slot passed through",
                      LOG_TAG, IsFakeClient(pThis) ? "bot" : "player", pThis,
                      charType, role);
    }

    return MRES_Ignored;
}

// ============================================================================
//  GetPlayerByCharacter: forward (L4D1 map) character selector → L4D2 survivor
// ============================================================================
/**
 * Forward (L4D1 maps only): when an L4D1 character 4..7 is requested, return the survivor actually playing
 * that L4D1 character; if none exists, return the L4D2 counterpart (correct pairing:
 * Bill4→Nick0, Zoey5→Rochelle1, Francis6→Ellis3, Louis7→Coach2).
 *
 * Reverse (L4D2 map) does not modify GetPlayerByCharacter here; it is handled by
 * FindEntityByName and GetCharacterDisplayName instead.
 *
 * Always return the exact entity address with DHookSetReturn instead of only changing arguments, so that when the same
 * character exists on both the survivor team and guardians, native search cannot return the wrong team.
 */
public MRESReturn Hook_GetPlayerByCharacter_Pre(DHookReturn hReturn, DHookParam hParams)
{
    if (!IsActive() || g_iMapSet != 1 || hParams == null || hReturn == null)
        return MRES_Ignored;

    int requested = DHookGetParam(hParams, 1);
    if (!IsMapGenerationCharacter(requested))
        return MRES_Ignored;

    // Do not intervene when a guardian occupies that character; keep cameo/guardian behavior
    if (FindGuardianByCharacter(requested) > 0)
        return MRES_Ignored;

    bool mappedCounterpart = false;
    int target = FindTeam2ByCharacter(requested, true);
    if (target == 0)
    {
        // If only a dead survivor of that character is on the team, hand back to the engine (native skips dead characters)
        if (FindTeam2ByCharacter(requested, false) > 0)
            return MRES_Ignored;

        int counterpart = GetCounterpartCharacter(requested);
        if (counterpart >= 0)
        {
            target = FindTeam2ByCharacter(counterpart, true);
            mappedCounterpart = (target > 0);
        }
    }

    if (target > 0 && IsSurvivorClient(target))
    {
        DHookSetReturn(hReturn, GetEntityAddress(target));

        // Log only when an "L4D1 character missing → mapped to L4D2 counterpart" actually happens;
        // periodic lookups while a native L4D1 character exists no longer flood the log (still returned normally).
        if (g_cDebug.BoolValue && mappedCounterpart)
        {
            PrintToServer("%s forward GetPlayerByCharacter (counterpart fallback): %s(%d) → %s=%d",
                          LOG_TAG, g_sCharacterNames[requested], requested,
                          IsFakeClient(target) ? "bot" : "player", target);
        }

        return MRES_Supercede;
    }

    return MRES_Ignored;
}

// ============================================================================
//  GetCharacterDisplayName: map position role names during ForceSurvivorPositions
// ============================================================================
public void L4D_OnForceSurvivorPositions_Pre()
{
    if (!IsActive())
        return;

    // All team 2 survivors' map role slots must be determined before this matching pass;
    // on L4D1 maps this lets L4D2 survivors match L4D1 named positions; on L4D2 maps it enables reverse matching.
    // Team 4 guardians are not in this table and use their native GetCharacterDisplayName.
    RebuildRoleAssignments(true);
    g_iForcePositionsDepth++;
    g_fForcePositionsDeadline = GetGameTime() + 1.0;
}

public void L4D_OnForceSurvivorPositions()
{
    if (g_iForcePositionsDepth > 0)
        g_iForcePositionsDepth--;
    g_fForcePositionsDeadline = 0.0;
}

/**
 * Only during the map's ForceSurvivorPositions call and only for an alive team 2 survivor,
 * replace its display name with the map role name of its slot (works in both directions).
 *
 * The engine's CDirector::OnForceSurvivorPositions uses GetCharacterDisplayName()
 * with _V_stricmp against info_survivor_position's SurvivorName; therefore opposite-generation survivors
 * also match map-named positions and fully receive engine placement/locking/Intro sequence handling.
 * Uses Pre + MRES_Supercede to return the slot role name directly, without running the native name lookup first.
 */
public MRESReturn Hook_GetCharacterDisplayName_Pre(int pThis, DHookReturn hReturn)
{
    if (!IsActive() || g_iForcePositionsDepth <= 0 || hReturn == null)
        return MRES_Ignored;

    if (pThis < 1 || pThis > MaxClients
        || !IsSurvivorClient(pThis) || !IsPlayerAlive(pThis))
    {
        return MRES_Ignored;    // guardians (team 4) and other teams are never changed
    }

    int role = g_iClientRole[pThis];
    bool isMirror = false;

    if (role < 0 || role >= MAX_SURV_CHAR)
    {
        // Unassigned/>8 counterparts borrow the primary slot's SurvivorName position, avoiding the engine
        // pushing unmatched survivors in order into fallback positions with no SurvivorName (saltwell_3_d's
        // Easter egg teleport positions are exactly such fallback positions).
        if (!g_cBorrowPositions.BoolValue || !g_cDualTargets.BoolValue)
            return MRES_Ignored;

        role = g_iMirrorRole[pThis];
        if (role < 0 || role >= MAX_SURV_CHAR)
            return MRES_Ignored;

        isMirror = true;
    }

    char name[32];
    strcopy(name, sizeof(name), g_sCharacterNames[role]);
    DHookSetReturnString(hReturn, name);

    if (g_cDebug.BoolValue)
    {
        PrintToServer("%s ForceSurvivorPositions display-name mapping%s: %s=%d → %s (map generation=%s)",
                      LOG_TAG, isMirror ? " (counterpart)" : "",
                      IsFakeClient(pThis) ? "bot" : "player", pThis, name,
                      g_iMapSet == 1 ? "L4D1" : "L4D2");
    }

    return MRES_Supercede;
}
