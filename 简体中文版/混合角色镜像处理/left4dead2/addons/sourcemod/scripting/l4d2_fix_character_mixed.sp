/**
 * [L4D2] Fix Mixed Characters（混合角色镜像处理）
 *
 * 基础：Forgetest 的 l4d2_fix_character_mixed 1.7.1。
 * 相机多观看者状态机：改编自 DeepSeek | Easy 的
 * l4d2_survivor_slot_mirror 1.2.18（仅移植相机部分）。
 *
 * 上游版本 1.7.1（未递增）；由 Forgetest | DeepSeek | Easy 共创。
 */

#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <dhooks>
#include <sdktools>
#include <@Forgetest/gamedatawrapper>

#define DEBUG 0
#define PLUGIN_VERSION "1.7.1"

public Plugin myinfo = 
{
	name = "[L4D2] Fix Mixed Characters",
	author = "Forgetest | DeepSeek | Easy",
	description = "优先查找 8+ 生还者混搭角色场景中的正确目标，并让一台相机可对多名生还者生效。",
	version = PLUGIN_VERSION,
	url = "",
}

static const char g_sSurvivorModels[][] = {
	"models/survivors/survivor_gambler.mdl",
	"models/survivors/survivor_producer.mdl",
	"models/survivors/survivor_coach.mdl",
	"models/survivors/survivor_mechanic.mdl",
	"models/survivors/survivor_namvet.mdl",
	"models/survivors/survivor_teenangst.mdl",
	"models/survivors/survivor_biker.mdl",
	"models/survivors/survivor_manager.mdl"
};

#define MAX_CHARACTERS 8
static const char g_sCharacterNames[MAX_CHARACTERS][] = {
	"Nick",
	"Rochelle",
	"Coach",
	"Ellis",
	"Bill",
	"Zoey",
	"Francis",
	"Louis",
};

Handle g_call_GetMissionInfo;
Handle g_call_KeyValues_GetInt;
int g_iOrigSurvivorSet = 0;

public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int err_max)
{
	if (GetEngineVersion() != Engine_Left4Dead2)
	{
		strcopy(error, err_max, "本插件仅支持 L4D2");
		return APLRes_SilentFailure;
	}
	return APLRes_Success;
}

public void OnPluginStart()
{
	GameDataWrapper gd = new GameDataWrapper("l4d2_fix_character_mixed");

	SDKCallParamsWrapper params[] = {
		{ SDKType_String, SDKPass_Pointer },
		{ SDKType_PlainOldData, SDKPass_Plain },
	};
	g_call_GetMissionInfo = gd.CreateSDKCallOrFail(SDKCall_Static, SDKConf_Signature, "CTerrorGameRules::GetMissionInfo", _, 0, true, params[1]);
	g_call_KeyValues_GetInt = gd.CreateSDKCallOrFail(SDKCall_Raw, SDKConf_Signature, "KeyValues::GetInt", params, 2, true, params[1]);

	delete gd.CreateDetourOrFail("l4d2_fix_character_mixed::CL4D1SurvivorSpawn::InputSpawnSurvivor", DTR_InputSpawnSurvivor, DTR_InputSpawnSurvivor_Post);
	delete gd.CreateDetourOrFail("l4d2_fix_character_mixed::CTerrorPlayer::GetPlayerByCharacter", DTR_GetPlayerByCharacter);
	delete gd.CreateDetourOrFail("l4d2_fix_character_mixed::CTerrorPlayer::GetCharacterDisplayName", DTR_GetCharacterDisplayName);
	delete gd.CreateDetourOrFail("l4d2_fix_character_mixed::CGlobalEntityList::FindEntityByName", DTR_FindEntityByName);
	delete gd.CreateDetourOrFail("l4d2_fix_character_mixed::CDirector::OnForceSurvivorPositions", DTR_OnForceSurvivorPositions, DTR_OnForceSurvivorPositions_Post);
	delete gd;

	Camera_OnPluginStart();
}

public void OnMapStart()
{
	Camera_ResetState();
}

public void OnMapEnd()
{
	g_iOrigSurvivorSet = 0;
	Camera_ResetState();
}

public void OnPluginEnd()
{
	Camera_OnPluginEnd();
}

int GetMissionSurvivorSet()
{
	if (g_iOrigSurvivorSet == 0)
	{
		Address pKV = SDKCall(g_call_GetMissionInfo);
		if (pKV != Address_Null)
		{
			g_iOrigSurvivorSet = SDKCall(g_call_KeyValues_GetInt, pKV, "survivor_set", 2);
			DebugMsg("> 读取地图 survivor_set（L4D%d）", g_iOrigSurvivorSet);
		}
	}
	return g_iOrigSurvivorSet;
}

int GetPlayerSurvivorCharacter(int client)
{
	return GetEntProp(client, Prop_Send, "m_survivorCharacter");
}

MRESReturn DTR_FindEntityByName(DHookReturn hReturn, DHookParam hParams)
{
	if (hParams.IsNull(2))
		return MRES_Ignored;
	
	char name[16];
	hParams.GetString(2, name, sizeof(name));

	if (name[0] != '!')
		return MRES_Ignored;
	
	int testCharacter = GetCharacterFromName(name[1]);
	if (testCharacter == -1)
		return MRES_Ignored;
	
	int start = 1;
	if (!hParams.IsNull(1))
		start = hParams.Get(1) + 1;
	
	if (testCharacter >= 4 && GetMissionSurvivorSet() == 2)
	{
		// 在 L4D2 地图查找 L4D1 角色时特殊处理
		for (int i = start; i <= MaxClients; ++i)
		{
			// 只返回 4 号阵营 Bot
			if (IsClientInGame(i)
			 && GetClientTeam(i) == 4
			 && IsFakeClient(i)
			 && GetPlayerSurvivorCharacter(i) == testCharacter)
			{
				DebugMsg("\x05> （从 #%d 开始）返回 4 号阵营 Bot（#%d [%N]），角色=%s", start, i, i, g_sCharacterNames[testCharacter]);
				hReturn.Value = i;
				return MRES_Supercede;
			}
		}
	}
	else
	{
		// 普通角色的通用查找
		for (int i = start; i <= MaxClients; ++i)
		{
			if (IsClientInGame(i)
			 && GetClientTeam(i) == 2
			 && (GetPlayerSurvivorCharacter(i) == testCharacter || GetPlayerSurvivorCharacter(i) == ConvertCharacter(testCharacter)))
			{
				DebugMsg("\x05> （从 #%d 开始）返回 2 号阵营玩家（#%d [%N]），按顺序匹配角色=%s", start, i, i, g_sCharacterNames[testCharacter]);
				hReturn.Value = i;
				return MRES_Supercede;
			}
		}
	}

	DebugMsg("\x04> （从 #%d 开始）没有找到匹配角色=%s 的目标", start, g_sCharacterNames[testCharacter]);
	hReturn.Value = -1;
	return MRES_Supercede;
}

bool g_bSpawnSurvivor = false;
MRESReturn DTR_InputSpawnSurvivor(int entity, DHookParam hParams)
{
	DebugMsg("\x04>> InputSpawnSurvivor");
	g_bSpawnSurvivor = true;
	return MRES_Ignored;
}

MRESReturn DTR_InputSpawnSurvivor_Post(int entity, DHookParam hParams)
{
	DebugMsg("\x05<< InputSpawnSurvivor");
	g_bSpawnSurvivor = false;
	return MRES_Ignored;
}

MRESReturn DTR_GetPlayerByCharacter(DHookReturn hReturn, DHookParam hParams)
{
	// 修复 info_l4d1_survivor_spawn 无法生成 4 号阵营 Bot 的问题
	if (g_bSpawnSurvivor && GetMissionSurvivorSet() == 2)
	{
		int character = hParams.Get(1);
		DebugMsg("\x04GetPlayerByCharacter (%d)", character);
		
		if (character < 0 || character >= 8)
			return MRES_Ignored;

		for (int i = 1; i <= MaxClients; ++i)
		{
			if (IsClientInGame(i)
			&& GetClientTeam(i) == 4
			&& IsFakeClient(i)
			&& GetPlayerSurvivorCharacter(i) == character)
			{
				DebugMsg("\x05> 返回 4 号阵营 Bot [%N]", i);
				hReturn.Value = i;
				return MRES_Supercede;
			}
		}

		hReturn.Value = -1;
		return MRES_Supercede;
	}

	return MRES_Ignored;
}

bool g_bForceSurvivorPositions = false;
MRESReturn DTR_OnForceSurvivorPositions(int client, DHookParam hParams)
{
	DebugMsg("\x04>> ForceSurvivorPositions");
	g_bForceSurvivorPositions = true;
	Camera_OnForceSurvivorPositionsPre();
	return MRES_Ignored;
}

MRESReturn DTR_OnForceSurvivorPositions_Post(int client, DHookParam hParams)
{
	DebugMsg("\x05<< ForceSurvivorPositions");
	g_bForceSurvivorPositions = false;
	return MRES_Ignored;
}

MRESReturn DTR_GetCharacterDisplayName(int client, DHookReturn hReturn)
{
	// 修正角色显示名，让非主角色也能参与开场演出
	if (g_bForceSurvivorPositions && GetClientTeam(client) == 2)
	{
		int character = GetPlayerSurvivorCharacter(client);
		if (character < 0 || character >= MAX_CHARACTERS)
			character = GetCharacterFromModel(client);
		
		if (character < 0 || character >= MAX_CHARACTERS)
			character = 4; // 无法判断时按 Bill 处理

		if ((GetMissionSurvivorSet() == 1 && character < 4) || (GetMissionSurvivorSet() == 2 && character >= 4))
			character = ConvertCharacter(character);

		DebugMsg("\x04GetCharacterDisplayName (%N) (%d / %d) [%s]", client, character, GetPlayerSurvivorCharacter(client), g_sCharacterNames[character]);
		hReturn.SetString(g_sCharacterNames[character]);
		return MRES_Supercede;
	}

	return MRES_Ignored;
}

stock int GetCharacterFromModel(int client)
{
	char model[PLATFORM_MAX_PATH];
	GetEntPropString(client, Prop_Data, "m_ModelName", model, sizeof(model));
	
	for (int i = 0; i < sizeof(g_sSurvivorModels); i++)
	{
		if (!strcmp(model, g_sSurvivorModels[i]))
			return i;
	}

	return -1;
}

stock int GetCharacterFromName(const char[] name)
{
	for (int i = 0; i < sizeof(g_sCharacterNames); i++)
	{
		if (!strcmp(name, g_sCharacterNames[i], false))
			return i;
	}

	return -1;
}

int ConvertCharacter(int character)
{
	switch (character)
	{
		case 0: return 4;
		case 1: return 5;
		case 2: return 7;
		case 3: return 6;
		case 4: return 0;
		case 5: return 1;
		case 6: return 3;
		case 7: return 2;
	}
	return character;
}

void DebugMsg(const char[] format, any ...)
{
#if DEBUG
	char buffer[512];
	VFormat(buffer, sizeof(buffer), format, 2);
	PrintToConsoleAll("%s", buffer);
	PrintToServer("%s", buffer);
	LogMessage("%s", buffer);
#else
	#pragma unused format
#endif
}


// ============================================================================
//  相机多观看者扩展
//
//  移植自 l4d2_survivor_slot_mirror 的相机状态机：
//    · 开场：同一 info_survivor_position 上的多名生还者共用一台
//      point_viewcontrol_survivor（L4D1 / L4D2 地图均适用）。
//    · 非开场：地图角色方的 !role 相机，主人 + 对位客人。
//
//  基础角色查找/显示名逻辑保持 Forgetest 的 l4d2_fix_character_mixed；
//  故意不移植槽位镜像的选择器/传送/站位镜像。
// ============================================================================

#define LOG_TAG                 "[FixMixedCam]"
#define CAMERA_MIRROR_MAX       4096
#define INTRO_CAMERA_SLOTS      16
#define INTRO_CAMERA_MAX_EXTRAS 16
#define INTRO_CAM_DUMMY_TARGET  "__fixmixed_cam_view__"
#define CAMERA_INTRO_WINDOW     5.0

ConVar g_cCameraEnable;
ConVar g_cCameraDebug;

Handle g_hDH_CameraInputEnable;
Handle g_hDH_CameraDisable;
Handle g_hDH_SetViewEntity;

Handle g_hSDK_SetViewEntity;
Handle g_hSDK_EnableControl;
Handle g_hSDK_ShowViewModel;
Address g_addrSetViewEntity;
bool g_bWindowsBuild;

int  g_iCameraForExtra[MAXPLAYERS + 1];

int  g_iCameraPendingRole[CAMERA_MIRROR_MAX];
int  g_iRevCamRole[CAMERA_MIRROR_MAX];
int  g_iRevCamOwner[CAMERA_MIRROR_MAX];
int  g_iRevCamGuest[CAMERA_MIRROR_MAX];
int  g_iRevCamActivator[CAMERA_MIRROR_MAX];
bool g_bRevCamPendingCleanup[CAMERA_MIRROR_MAX];
bool g_bRevCamPromoted[CAMERA_MIRROR_MAX];

int  g_iIntroCamEntity[INTRO_CAMERA_SLOTS];
int  g_iIntroKnownCam[INTRO_CAMERA_SLOTS];
int  g_iIntroKnownCamCount;
int  g_iIntroCamOriginal[INTRO_CAMERA_SLOTS];
int  g_iIntroCamRole[INTRO_CAMERA_SLOTS];
int  g_iIntroCamPosition[INTRO_CAMERA_SLOTS];
int  g_iIntroCamExtras[INTRO_CAMERA_SLOTS][INTRO_CAMERA_MAX_EXTRAS];
int  g_iIntroCamExtraCount[INTRO_CAMERA_SLOTS];
bool g_bIntroCamPending[INTRO_CAMERA_SLOTS];
bool g_bIntroCamPendingCleanup[INTRO_CAMERA_SLOTS];
bool g_bIntroCamScheduled;
bool g_bIntroCamCleanupScheduled;

bool g_bIntroActive;
bool g_bIntroFinishFallbackScheduled;
int  g_iIntroEndSeq;
int  g_iIntroLockCamera[MAXPLAYERS + 1];
float g_fIntroCameraWindow;

bool g_bCameraEnableGuard;
bool g_bCameraCleanup;
bool g_bCameraPendingScheduled;
bool g_bRevCamCleanupScheduled;

static const char g_sCameraCharacterNames[MAX_CHARACTERS][] = {
    "Nick",
    "Rochelle",
    "Coach",
    "Ellis",
    "Bill",
    "Zoey",
    "Francis",
    "Louis",
};

// ============================================================================
//  初始化 / 生命周期
// ============================================================================

void Camera_OnPluginStart()
{
    g_cCameraEnable = CreateConVar("l4d2_fix_mixed_camera_enable", "1",
        "=== 多角色共看一台相机（0：关闭 | 1：开启） === ",
        FCVAR_NOTIFY, true, 0.0, true, 1.0);
    g_cCameraDebug = CreateConVar("l4d2_fix_mixed_camera_debug", "0",
        "=== 相机调试日志（0：关闭 | 1：开启） === ",
        FCVAR_NOTIFY, true, 0.0, true, 1.0);

    AutoExecConfig(true, "l4d2_fix_character_mixed");

    Camera_ResetState();

    GameData hGd = new GameData("l4d2_fix_character_mixed");
    if (hGd == null)
    {
        LogError("%s gamedata 加载失败；相机扩展未启用", LOG_TAG);
        return;
    }

    g_addrSetViewEntity = hGd.GetMemSig("CBasePlayer::SetViewEntity");
    if (g_addrSetViewEntity != Address_Null)
    {
        int prologue    = view_as<int>(g_addrSetViewEntity);
        g_bWindowsBuild = (LoadFromAddress(view_as<Address>(prologue), NumberType_Int8) == 0x55
                           && LoadFromAddress(view_as<Address>(prologue + 1), NumberType_Int8) == 0x8B
                           && LoadFromAddress(view_as<Address>(prologue + 2), NumberType_Int8) == 0xEC);
    }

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

    // CSurvivorCamera::InputEnable(inputdata_t &)
    g_hDH_CameraInputEnable = DHookCreateDetour(Address_Null, CallConv_THISCALL,
                                                ReturnType_Void, ThisPointer_CBaseEntity);
    if (g_hDH_CameraInputEnable == null
        || !DHookSetFromConf(g_hDH_CameraInputEnable, hGd, SDKConf_Signature,
                             "CSurvivorCamera::InputEnable"))
    {
        LogError("%s 找不到签名：CSurvivorCamera::InputEnable", LOG_TAG);
        g_hDH_CameraInputEnable = null;
    }
    else
    {
        DHookAddParam(g_hDH_CameraInputEnable, HookParamType_ObjectPtr);
        if (!DHookEnableDetour(g_hDH_CameraInputEnable, false, Hook_CameraInputEnable_Pre))
        {
            LogError("%s 启用 CSurvivorCamera::InputEnable Pre 失败", LOG_TAG);
            g_hDH_CameraInputEnable = null;
        }
    }

    // CSurvivorCamera::Disable()
    g_hDH_CameraDisable = DHookCreateDetour(Address_Null, CallConv_THISCALL,
                                            ReturnType_Void, ThisPointer_CBaseEntity);
    if (g_hDH_CameraDisable == null
        || !DHookSetFromConf(g_hDH_CameraDisable, hGd, SDKConf_Signature,
                             "CSurvivorCamera::Disable"))
    {
        LogError("%s 找不到签名：CSurvivorCamera::Disable", LOG_TAG);
        g_hDH_CameraDisable = null;
    }
    else if (!DHookEnableDetour(g_hDH_CameraDisable, true, Hook_CameraDisable_Post))
    {
        LogError("%s 启用 CSurvivorCamera::Disable Post 失败", LOG_TAG);
        g_hDH_CameraDisable = null;
    }

    // CBasePlayer::SetViewEntity(CBaseEntity *)
    g_hDH_SetViewEntity = DHookCreateDetour(Address_Null, CallConv_THISCALL,
                                            ReturnType_Void, ThisPointer_CBaseEntity);
    if (g_hDH_SetViewEntity == null
        || !DHookSetFromConf(g_hDH_SetViewEntity, hGd, SDKConf_Signature,
                             "CBasePlayer::SetViewEntity"))
    {
        LogError("%s 找不到签名：CBasePlayer::SetViewEntity", LOG_TAG);
        g_hDH_SetViewEntity = null;
    }
    else
    {
        DHookAddParam(g_hDH_SetViewEntity, HookParamType_CBaseEntity);
        if (!DHookEnableDetour(g_hDH_SetViewEntity, false, Hook_SetViewEntity_Pre))
        {
            LogError("%s 启用 CBasePlayer::SetViewEntity Pre 失败", LOG_TAG);
            g_hDH_SetViewEntity = null;
        }
    }

    delete hGd;

    if (g_cCameraDebug.BoolValue)
        PrintToServer("%s 相机扩展已加载（enable=%d）", LOG_TAG, g_cCameraEnable.BoolValue);
}

void Camera_OnPluginEnd()
{
    CleanupAllIntroCamerasAndUnlock();
    for (int camera = 1; camera < CAMERA_MIRROR_MAX; camera++)
    {
        if (g_iRevCamRole[camera] >= 0 || g_bRevCamPendingCleanup[camera])
            CleanupReverseCameraViewers(camera);
    }

    if (g_hDH_CameraInputEnable != null)
        DHookDisableDetour(g_hDH_CameraInputEnable, false, Hook_CameraInputEnable_Pre);
    if (g_hDH_CameraDisable != null)
        DHookDisableDetour(g_hDH_CameraDisable, true, Hook_CameraDisable_Post);
    if (g_hDH_SetViewEntity != null)
        DHookDisableDetour(g_hDH_SetViewEntity, false, Hook_SetViewEntity_Pre);
}

void Camera_ResetState()
{
    for (int i = 0; i < CAMERA_MIRROR_MAX; i++)
    {
        g_iCameraPendingRole[i]    = -1;
        g_iRevCamRole[i]           = -1;
        g_iRevCamOwner[i]          = 0;
        g_iRevCamGuest[i]          = 0;
        g_iRevCamActivator[i]      = 0;
        g_bRevCamPendingCleanup[i] = false;
        g_bRevCamPromoted[i]       = false;
    }
    for (int i = 0; i < INTRO_CAMERA_SLOTS; i++)
    {
        g_iIntroCamEntity[i]         = 0;
        g_iIntroKnownCam[i]          = 0;
        g_iIntroCamOriginal[i]       = 0;
        g_iIntroCamRole[i]           = -1;
        g_iIntroCamPosition[i]       = -1;
        g_iIntroCamExtraCount[i]     = 0;
        g_bIntroCamPending[i]        = false;
        g_bIntroCamPendingCleanup[i] = false;
        for (int j = 0; j < INTRO_CAMERA_MAX_EXTRAS; j++)
            g_iIntroCamExtras[i][j] = 0;
    }
    g_iIntroKnownCamCount = 0;

    for (int i = 0; i <= MaxClients; i++)
    {
        g_iCameraForExtra[i]  = 0;
        g_iIntroLockCamera[i] = 0;
    }

    g_bCameraEnableGuard            = false;
    g_bCameraCleanup                = false;
    g_bCameraPendingScheduled       = false;
    g_bRevCamCleanupScheduled       = false;
    g_bIntroCamScheduled            = false;
    g_bIntroCamCleanupScheduled     = false;
    g_bIntroActive                  = false;
    g_bIntroFinishFallbackScheduled = false;
    g_fIntroCameraWindow            = 0.0;
    g_iIntroEndSeq++;
}

void Camera_OnForceSurvivorPositionsPre()
{
    if (!g_cCameraEnable.BoolValue)
        return;

    g_bIntroActive                  = true;
    g_fIntroCameraWindow            = GetGameTime() + CAMERA_INTRO_WINDOW;
    g_bIntroFinishFallbackScheduled = false;
    g_iIntroEndSeq++;
    g_iIntroKnownCamCount           = 0;

    CreateTimer(30.0, Timer_IntroWatchdog, g_iIntroEndSeq, TIMER_REPEAT);
}

void Camera_OnFinishIntro()
{
    g_bIntroActive       = false;
    g_fIntroCameraWindow = 0.0;

    if (!g_bIntroFinishFallbackScheduled)
    {
        g_bIntroFinishFallbackScheduled = true;
        CreateTimer(0.35, Timer_IntroFinishFallback, g_iIntroEndSeq);
    }

    if (g_cCameraDebug.BoolValue)
        PrintToServer("%s 收到 OnFinishIntro：标记开场结束", LOG_TAG);
}

void Camera_OnReleaseSurvivorPositions()
{
    g_bIntroActive       = false;
    g_fIntroCameraWindow = 0.0;

    int cleaned = CleanupAllIntroCamerasAndUnlock();
    if (!g_bIntroFinishFallbackScheduled)
    {
        g_bIntroFinishFallbackScheduled = true;
        CreateTimer(0.35, Timer_IntroFinishFallback, g_iIntroEndSeq);
    }

    if (g_cCameraDebug.BoolValue && cleaned > 0)
        PrintToServer("%s 收到 OnReleaseSurvivorPositions：清理 %d 个观看者", LOG_TAG, cleaned);
}

public Action Timer_IntroFinishFallback(Handle timer, any seq)
{
    g_bIntroFinishFallbackScheduled = false;
    if (seq != g_iIntroEndSeq)
        return Plugin_Stop;

    int cleaned = CleanupAllIntroCamerasAndUnlock();
    if (g_cCameraDebug.BoolValue && cleaned > 0)
        PrintToServer("%s 开场结束兜底清理：清理 %d 个观看者", LOG_TAG, cleaned);
    return Plugin_Stop;
}

public Action Timer_IntroWatchdog(Handle timer, any seq)
{
    if (seq != g_iIntroEndSeq || !g_bIntroActive)
        return Plugin_Stop;

    bool anyCamera = false;
    for (int slot = 0; slot < INTRO_CAMERA_SLOTS; slot++)
    {
        if (g_iIntroCamEntity[slot] > 0)
        {
            anyCamera = true;
            break;
        }
    }

    if (!anyCamera)
    {
        g_bIntroActive       = false;
        g_fIntroCameraWindow = 0.0;
        return Plugin_Stop;
    }

    bool anyViewing = false;
    for (int i = 1; i <= MaxClients && !anyViewing; i++)
    {
        if (!IsClientInGame(i))
            continue;
        int view = GetPlayerViewEntity(i);
        if (view <= 0)
            continue;
        for (int slot = 0; slot < INTRO_CAMERA_SLOTS; slot++)
        {
            if (g_iIntroCamEntity[slot] == view)
            {
                anyViewing = true;
                break;
            }
        }
    }
    if (!anyViewing)
    {
        CleanupAllIntroCamerasAndUnlock();
        g_bIntroActive       = false;
        g_fIntroCameraWindow = 0.0;
        if (g_cCameraDebug.BoolValue)
            PrintToServer("%s 开场相机看门狗：没有观看者，已清理", LOG_TAG);
        return Plugin_Stop;
    }

    return Plugin_Continue;
}

// ============================================================================
//  小工具
// ============================================================================

bool IsSurvivorClient(int client)
{
    return (client >= 1 && client <= MaxClients
            && IsClientInGame(client) && GetClientTeam(client) == 2);
}

bool IsAliveSurvivorClient(int client)
{
    return (IsSurvivorClient(client) && IsPlayerAlive(client));
}

/**
 * 角色名解析：在基础插件的标准名之外，兼容地图选择器/SurvivorName 常见的
 * 模型别名（gambler / namvet / ...）。
 */
int GetCameraCharacterFromName(const char[] name)
{
    int character = GetCharacterFromName(name);
    if (character >= 0)
        return character;

    if (StrEqual(name, "gambler", false))
        return 0;
    if (StrEqual(name, "producer", false))
        return 1;
    if (StrEqual(name, "mechanic", false))
        return 3;
    if (StrEqual(name, "namvet", false))
        return 4;
    if (StrEqual(name, "teengirl", false))
        return 5;
    if (StrEqual(name, "biker", false))
        return 6;
    if (StrEqual(name, "manager", false))
        return 7;

    return -1;
}

int GetEffectiveCharacter(int client)
{
    int character = GetPlayerSurvivorCharacter(client);
    if (character >= 0 && character < MAX_CHARACTERS)
        return character;

    character = GetCharacterFromModel(client);
    if (character >= 0 && character < MAX_CHARACTERS)
        return character;

    return -1;
}

bool IsMapGenerationRole(int role)
{
    if (role < 0 || role >= MAX_CHARACTERS)
        return false;

    int set = GetMissionSurvivorSet();
    if (set == 1)
        return (role >= 4 && role <= 7);
    if (set == 2)
        return (role >= 0 && role <= 3);
    return false;
}

int GetMappedRole(int client)
{
    int character = GetEffectiveCharacter(client);
    if (character < 0)
        return -1;

    int set = GetMissionSurvivorSet();
    if (set == 1 && character < 4)
        return ConvertCharacter(character);
    if (set == 2 && character >= 4)
        return ConvertCharacter(character);
    return character;
}

int FindTeam2ByCharacter(int character, bool aliveOnly, int exclude = 0)
{
    if (character < 0 || character >= MAX_CHARACTERS)
        return 0;

    for (int i = 1; i <= MaxClients; i++)
    {
        if (i == exclude || !IsClientInGame(i) || GetClientTeam(i) != 2)
            continue;
        if (aliveOnly && !IsPlayerAlive(i))
            continue;
        if (GetEffectiveCharacter(i) == character)
            return i;
    }
    return 0;
}

int FindTeam2ByMappedRole(int role, int exclude = 0)
{
    if (role < 0 || role >= MAX_CHARACTERS)
        return 0;

    int bot = 0;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (i == exclude || !IsAliveSurvivorClient(i))
            continue;
        if (GetMappedRole(i) != role)
            continue;
        if (!IsFakeClient(i))
            return i;
        if (bot == 0)
            bot = i;
    }
    return bot;
}

bool IsCameraFeatureEnabled()
{
    return (g_cCameraEnable != null && g_cCameraEnable.BoolValue);
}

int GetPlayerViewEntity(int client)
{
    if (HasEntProp(client, Prop_Send, "m_hViewEntity"))
        return GetEntPropEnt(client, Prop_Send, "m_hViewEntity");
    if (HasEntProp(client, Prop_Data, "m_hViewEntity"))
        return GetEntPropEnt(client, Prop_Data, "m_hViewEntity");
    return -1;
}

/**
 * 玩家当前被 ForceSurvivorPositions 锁定的 info_survivor_position。
 * m_positionEntity 是 CTerrorPlayer 的 SendProp；读不到时退回父实体。
 */
int GetPlayerPositionEntity(int client)
{
    if (client < 1 || client > MaxClients || !IsClientInGame(client))
        return -1;

    int ent = -1;
    if (HasEntProp(client, Prop_Send, "m_positionEntity"))
        ent = GetEntPropEnt(client, Prop_Send, "m_positionEntity");
    if ((ent <= 0 || ent > 0xFFFF) && HasEntProp(client, Prop_Data, "m_positionEntity"))
        ent = GetEntPropEnt(client, Prop_Data, "m_positionEntity");
    if ((ent <= 0 || ent > 0xFFFF) && HasEntProp(client, Prop_Data, "m_pParent"))
    {
        int parent = GetEntPropEnt(client, Prop_Data, "m_pParent");
        if (parent > 0 && parent <= 0xFFFF)
        {
            char parentClass[64];
            if (GetEntityClassname(parent, parentClass, sizeof(parentClass))
                && strcmp(parentClass, "info_survivor_position") == 0)
            {
                ent = parent;
            }
        }
    }
    if ((ent <= 0 || ent > 0xFFFF) && HasEntProp(client, Prop_Send, "m_pParent"))
    {
        int parent = GetEntPropEnt(client, Prop_Send, "m_pParent");
        if (parent > 0 && parent <= 0xFFFF)
        {
            char parentClass[64];
            if (GetEntityClassname(parent, parentClass, sizeof(parentClass))
                && strcmp(parentClass, "info_survivor_position") == 0)
            {
                ent = parent;
            }
        }
    }

    if (ent <= 0 || ent > 0xFFFF || !IsValidEntity(ent))
        return -1;

    char classname[64];
    if (!GetEntityClassname(ent, classname, sizeof(classname))
        || strcmp(classname, "info_survivor_position") != 0)
    {
        return -1;
    }
    return ent;
}

int GetRoleFromPositionEntity(int pos)
{
    if (pos <= 0 || pos > 0xFFFF || !IsValidEntity(pos))
        return -1;

    char name[64];
    name[0] = '\0';
    if (HasEntProp(pos, Prop_Data, "m_iszSurvivorName"))
        GetEntPropString(pos, Prop_Data, "m_iszSurvivorName", name, sizeof(name));
    else if (HasEntProp(pos, Prop_Data, "m_survivorName"))
        GetEntPropString(pos, Prop_Data, "m_survivorName", name, sizeof(name));
    else if (HasEntProp(pos, Prop_Data, "m_SurvivorName"))
        GetEntPropString(pos, Prop_Data, "m_SurvivorName", name, sizeof(name));

    if (name[0] == '\0')
        return -1;
    return GetCameraCharacterFromName(name);
}

int CollectPositionExtras(int pos, int target, int extras[INTRO_CAMERA_MAX_EXTRAS])
{
    int count = 0;
    if (pos <= 0 || pos > 0xFFFF)
        return 0;

    for (int i = 1; i <= MaxClients; i++)
    {
        if (i == target || !IsAliveSurvivorClient(i))
            continue;
        if (GetPlayerPositionEntity(i) != pos)
            continue;
        if (count < INTRO_CAMERA_MAX_EXTRAS)
            extras[count++] = i;
    }
    return count;
}

/**
 * 将 seed 所在“同站位组”拆成相机主目标 + 额外观看者：
 *   · 优先同站位（m_positionEntity）；
 *   · 没有站位时退回映射角色分组；
 *   · 主目标优先人类玩家，保证玩家自己拿到相机视角。
 */
void SelectIntroGroup(int seed, int pos, int role, int &original, int extras[INTRO_CAMERA_MAX_EXTRAS], int &extraCount)
{
    int members[INTRO_CAMERA_MAX_EXTRAS + 1];
    int memberCount = 0;

    if (seed > 0)
        members[memberCount++] = seed;

    if (pos > 0)
    {
        for (int i = 1; i <= MaxClients && memberCount < sizeof(members); i++)
        {
            if (i == seed || !IsAliveSurvivorClient(i))
                continue;
            if (GetPlayerPositionEntity(i) == pos)
                members[memberCount++] = i;
        }
    }
    else if (role >= 0)
    {
        for (int i = 1; i <= MaxClients && memberCount < sizeof(members); i++)
        {
            if (i == seed || !IsAliveSurvivorClient(i))
                continue;
            if (GetMappedRole(i) == role)
                members[memberCount++] = i;
        }
    }

    original  = 0;
    extraCount = 0;
    if (memberCount <= 0)
        return;

    original = members[0];
    if (IsFakeClient(original))
    {
        for (int i = 1; i < memberCount; i++)
        {
            if (!IsFakeClient(members[i]))
            {
                original = members[i];
                break;
            }
        }
    }

    for (int i = 0; i < memberCount; i++)
    {
        if (members[i] == original)
            continue;
        if (extraCount < INTRO_CAMERA_MAX_EXTRAS)
            extras[extraCount++] = members[i];
    }
}

// ============================================================================
//  开场相机辅助
// ============================================================================

int FindIntroCamSlot(int camera)
{
    if (camera <= 0)
        return -1;
    for (int i = 0; i < INTRO_CAMERA_SLOTS; i++)
    {
        if (g_iIntroCamEntity[i] == camera)
            return i;
    }
    return -1;
}

int FindFreeIntroCamSlot()
{
    for (int i = 0; i < INTRO_CAMERA_SLOTS; i++)
    {
        if (g_iIntroCamEntity[i] == 0)
            return i;
    }
    return -1;
}

void ClearIntroCamSlot(int slot)
{
    if (slot < 0 || slot >= INTRO_CAMERA_SLOTS)
        return;

    g_iIntroCamEntity[slot]         = 0;
    g_iIntroCamOriginal[slot]       = 0;
    g_iIntroCamRole[slot]           = -1;
    g_iIntroCamPosition[slot]       = -1;
    g_iIntroCamExtraCount[slot]     = 0;
    g_bIntroCamPending[slot]        = false;
    g_bIntroCamPendingCleanup[slot] = false;
    for (int i = 0; i < INTRO_CAMERA_MAX_EXTRAS; i++)
        g_iIntroCamExtras[slot][i] = 0;
}

/**
 * 关闭相机开关时，只移除本插件补入的额外观看者并解锁，保留地图当前的
 * 相机主目标（与槽位镜像的 Relinquish* 语义一致）。
 */
void RelinquishIntroCameraSlot(int slot)
{
    if (slot < 0 || slot >= INTRO_CAMERA_SLOTS)
        return;

    int camera = g_iIntroCamEntity[slot];
    if (camera > 0)
    {
        int original = g_iIntroCamOriginal[slot];
        for (int i = 1; i <= MaxClients; i++)
        {
            if (!IsClientInGame(i))
            {
                if (g_iCameraForExtra[i] == camera)
                    g_iCameraForExtra[i] = 0;
                continue;
            }
            if (i == original)
                continue;

            bool viewing = (GetPlayerViewEntity(i) == camera);
            bool paired  = (g_iCameraForExtra[i] == camera);
            if (!viewing && !paired)
                continue;

            if (paired)
                g_iCameraForExtra[i] = 0;
            if (viewing)
            {
                g_bCameraCleanup = true;
                ForceResetPlayerCameraView(i);
                g_bCameraCleanup = false;
            }
        }
        for (int i = 1; i <= MaxClients; i++)
        {
            if (g_iCameraForExtra[i] == camera)
                g_iCameraForExtra[i] = 0;
        }
        UnlockIntroLocksForCamera(camera);
    }
    ClearIntroCamSlot(slot);
}

void AddIntroKnownCamera(int camera)
{
    for (int i = 0; i < g_iIntroKnownCamCount; i++)
    {
        if (g_iIntroKnownCam[i] == camera)
            return;
    }
    if (g_iIntroKnownCamCount < INTRO_CAMERA_SLOTS)
        g_iIntroKnownCam[g_iIntroKnownCamCount++] = camera;
}

void RemoveIntroKnownCamera(int camera)
{
    for (int i = 0; i < g_iIntroKnownCamCount; i++)
    {
        if (g_iIntroKnownCam[i] == camera)
            g_iIntroKnownCam[i] = 0;
    }
}

void SetClientIntroLock(int client, bool locked, int camera)
{
    if (client < 1 || client > MaxClients)
        return;

    if (!locked)
    {
        if (g_iIntroLockCamera[client] == 0)
            return;
        g_iIntroLockCamera[client] = 0;
        if (IsClientInGame(client) && IsPlayerAlive(client) && GetClientTeam(client) == 2
            && g_hSDK_EnableControl != null)
        {
            Address addr = GetEntityAddress(client);
            if (addr != Address_Null)
                SDKCall(g_hSDK_EnableControl, addr, 1);
        }
        return;
    }

    if (g_hSDK_EnableControl == null || !IsAliveSurvivorClient(client))
        return;

    Address addr = GetEntityAddress(client);
    if (addr == Address_Null)
        return;
    SDKCall(g_hSDK_EnableControl, addr, 0);
    g_iIntroLockCamera[client] = camera;
}

void UnlockIntroLocksForCamera(int camera)
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (g_iIntroLockCamera[i] == camera)
            SetClientIntroLock(i, false, camera);
    }
}

void UnlockAllIntroLocks()
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (g_iIntroLockCamera[i] != 0)
            SetClientIntroLock(i, false, g_iIntroLockCamera[i]);
    }
}

int CleanupIntroCameraViewers(int camera, bool unlockLocks)
{
    if (camera <= 0 || camera >= CAMERA_MIRROR_MAX)
        return 0;

    int resolved = 0;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i))
        {
            if (g_iCameraForExtra[i] == camera)
                g_iCameraForExtra[i] = 0;
            g_iIntroLockCamera[i] = 0;
            continue;
        }

        bool viewing = (GetPlayerViewEntity(i) == camera);
        bool paired  = (g_iCameraForExtra[i] == camera);
        if (!viewing && !paired)
            continue;

        resolved++;
        if (paired)
            g_iCameraForExtra[i] = 0;
        if (viewing)
        {
            g_bCameraCleanup = true;
            ForceResetPlayerCameraView(i);
            g_bCameraCleanup = false;
        }
    }

    int slot = FindIntroCamSlot(camera);
    if (slot >= 0)
        ClearIntroCamSlot(slot);
    if (unlockLocks)
        UnlockIntroLocksForCamera(camera);
    if (g_iRevCamRole[camera] >= 0 || g_bRevCamPendingCleanup[camera])
        CleanupReverseCameraViewers(camera);
    return resolved;
}

int CleanupAllIntroCamerasAndUnlock()
{
    int cleaned = 0;
    int handled[INTRO_CAMERA_SLOTS];
    int handledCount = 0;

    for (int slot = 0; slot < INTRO_CAMERA_SLOTS; slot++)
    {
        int camera = g_iIntroCamEntity[slot];
        if (camera <= 0)
            continue;
        cleaned += CleanupIntroCameraViewers(camera, false);
        if (handledCount < INTRO_CAMERA_SLOTS)
            handled[handledCount++] = camera;
    }

    for (int i = 0; i < g_iIntroKnownCamCount; i++)
    {
        int camera = g_iIntroKnownCam[i];
        if (camera <= 0)
            continue;
        bool alreadyHandled = false;
        for (int j = 0; j < handledCount; j++)
        {
            if (handled[j] == camera)
            {
                alreadyHandled = true;
                break;
            }
        }
        if (!alreadyHandled)
            cleaned += CleanupIntroCameraViewers(camera, false);
    }

    UnlockAllIntroLocks();
    MaybeClearIntroActive();
    return cleaned;
}

void MaybeClearIntroActive()
{
    if (!g_bIntroActive)
        return;

    for (int slot = 0; slot < INTRO_CAMERA_SLOTS; slot++)
    {
        if (g_iIntroCamEntity[slot] > 0)
            return;
    }

    g_bIntroActive       = false;
    g_fIntroCameraWindow = 0.0;
}

int FindPromotableIntroExtra(int slot, int excludeClient)
{
    if (slot < 0 || slot >= INTRO_CAMERA_SLOTS)
        return 0;

    int fallback = 0;
    for (int i = 0; i < g_iIntroCamExtraCount[slot]; i++)
    {
        int extra = g_iIntroCamExtras[slot][i];
        if (extra <= 0 || extra == excludeClient || !IsAliveSurvivorClient(extra))
            continue;
        if (!IsFakeClient(extra))
            return extra;
        if (fallback == 0)
            fallback = extra;
    }
    return fallback;
}

void InternalEnableCameraForClient(int camera, int client)
{
    if (!IsValidEntity(camera) || !IsAliveSurvivorClient(client))
        return;
    bool previousGuard   = g_bCameraEnableGuard;
    g_bCameraEnableGuard = true;
    SetVariantString(INTRO_CAM_DUMMY_TARGET);
    AcceptEntityInput(camera, "Enable", client, 0);
    g_bCameraEnableGuard = previousGuard;
}

bool PromoteIntroCameraOwner(int slot, int newOwner)
{
    if (slot < 0 || slot >= INTRO_CAMERA_SLOTS)
        return false;
    int camera = g_iIntroCamEntity[slot];
    if (!IsValidEntity(camera) || !IsAliveSurvivorClient(newOwner))
        return false;

    int oldOwner = g_iIntroCamOriginal[slot];
    if (oldOwner > 0 && oldOwner <= MaxClients)
    {
        g_bCameraCleanup = true;
        ForceResetPlayerCameraView(oldOwner);
        g_bCameraCleanup = false;
    }

    InternalEnableCameraForClient(camera, newOwner);
    g_iIntroCamOriginal[slot] = newOwner;
    if (g_iCameraForExtra[newOwner] == camera)
        g_iCameraForExtra[newOwner] = 0;
    for (int i = 0; i < g_iIntroCamExtraCount[slot]; i++)
    {
        if (g_iIntroCamExtras[slot][i] == newOwner)
            g_iIntroCamExtras[slot][i] = 0;
    }
    g_bIntroCamPendingCleanup[slot] = false;
    g_bIntroCamPending[slot]        = true;
    if (g_bIntroActive)
        SetClientIntroLock(newOwner, true, camera);

    if (!g_bIntroCamScheduled)
    {
        g_bIntroCamScheduled = true;
        RequestFrame(Frame_ApplyIntroCameraMirror);
    }
    return true;
}

void EndIntroCameraSafely(int slot)
{
    if (slot < 0 || slot >= INTRO_CAMERA_SLOTS)
        return;
    int camera = g_iIntroCamEntity[slot];
    if (camera <= 0)
        return;

    CleanupIntroCameraViewers(camera, true);
    if (IsValidEntity(camera))
        AcceptEntityInput(camera, "Disable");
}

// ============================================================================
//  CSurvivorCamera::InputEnable 的输入字符串 / activator 辅助
// ============================================================================

bool GetCameraInputString(DHookParam hParams, char[] buffer, int maxlen)
{
    if (hParams == null || maxlen < 2)
        return false;

    int type   = DHookGetParamObjectPtrVar(hParams, 1, 24, ObjectValueType_Int);
    int strPtr = DHookGetParamObjectPtrVar(hParams, 1, 8, ObjectValueType_Int);
    if (type != 2 || strPtr == 0)
        return false;

    Address p = view_as<Address>(strPtr);
    for (int i = 0; i < maxlen - 1; i++)
    {
        int c     = LoadFromAddress(p + view_as<Address>(i), NumberType_Int8);
        buffer[i] = c;
        if (c == 0)
            return i > 0;
    }
    buffer[maxlen - 1] = '\0';
    return true;
}

int ResolveInputActivatorClient(DHookParam hParams)
{
    if (hParams == null)
        return 0;

    int rawPtr = DHookGetParamObjectPtrVar(hParams, 1, 0, ObjectValueType_Int);
    if (rawPtr != 0)
    {
        Address addr = view_as<Address>(rawPtr);
        for (int i = 1; i <= MaxClients; i++)
        {
            if (IsClientInGame(i) && GetEntityAddress(i) != Address_Null
                && GetEntityAddress(i) == addr)
                return i;
        }
    }

    int client = DHookGetParamObjectPtrVar(hParams, 1, 0, ObjectValueType_CBaseEntityPtr);
    if (client >= 1 && client <= MaxClients && IsClientInGame(client))
        return client;

    return 0;
}

// ============================================================================
//  开场相机排队 / 接管 / 应用
// ============================================================================

bool TryScheduleIntroCameraMirror(int camera, DHookParam hParams)
{
    if (!IsCameraFeatureEnabled() || !g_bIntroActive || hParams == null)
        return false;
    if (g_fIntroCameraWindow <= 0.0 || GetGameTime() > g_fIntroCameraWindow)
        return false;
    if (!IsValidEntity(camera))
        return false;

    char classname[64];
    GetEdictClassname(camera, classname, sizeof(classname));
    if (strcmp(classname, "point_viewcontrol_survivor") != 0)
        return false;

    char target[64];
    bool haveTarget     = GetCameraInputString(hParams, target, sizeof(target));
    bool selectorTarget = (haveTarget && target[0] == '!');
    if (haveTarget && target[0] != '\0' && !selectorTarget)
        return false;

    int activator = ResolveInputActivatorClient(hParams);
    int role      = -1;
    int seed      = 0;

    if (selectorTarget)
    {
        role = GetCameraCharacterFromName(target[1]);
        if (role < 0 || !IsMapGenerationRole(role))
            return false;

        if (IsAliveSurvivorClient(activator) && GetMappedRole(activator) == role)
            seed = activator;
        if (seed == 0)
            seed = FindTeam2ByMappedRole(role);
        if (seed == 0)
            return false;
    }
    else
    {
        if (!IsAliveSurvivorClient(activator))
            return false;

        seed = activator;
        int pos0    = GetPlayerPositionEntity(seed);
        int posRole = (pos0 > 0) ? GetRoleFromPositionEntity(pos0) : -1;
        if (posRole >= 0)
            role = posRole;
        else
            role = GetMappedRole(seed);

        if (role < 0 || !IsMapGenerationRole(role))
            return false;
    }

    int pos = GetPlayerPositionEntity(seed);
    if (pos > 0)
    {
        int posRole = GetRoleFromPositionEntity(pos);
        if (posRole >= 0)
        {
            if (!IsMapGenerationRole(posRole))
                return false;
            role = posRole;
        }
    }

    int original   = 0;
    int extras[INTRO_CAMERA_MAX_EXTRAS];
    int extraCount = 0;
    SelectIntroGroup(seed, pos, role, original, extras, extraCount);
    if (original <= 0 || extraCount <= 0)
    {
        if (g_cCameraDebug.BoolValue)
            PrintToServer("%s 开场镜头没有同站位额外观看者：camera=%d role=%s(%d) pos=%d 目标=%d",
                          LOG_TAG, camera, (role >= 0) ? g_sCameraCharacterNames[role] : "?", role, pos, original);
        return false;
    }

    int slot = FindIntroCamSlot(camera);
    if (g_iRevCamRole[camera] >= 0 || g_bRevCamPendingCleanup[camera])
        CleanupReverseCameraViewers(camera);
    if (slot >= 0)
        CleanupIntroCameraViewers(camera, true);
    else
        slot = FindFreeIntroCamSlot();
    if (slot < 0)
    {
        if (g_cCameraDebug.BoolValue)
            PrintToServer("%s 开场镜头槽位已满，跳过 camera=%d", LOG_TAG, camera);
        return false;
    }

    g_iIntroCamEntity[slot]     = camera;
    g_iIntroCamOriginal[slot]   = original;
    g_iIntroCamRole[slot]       = role;
    g_iIntroCamPosition[slot]   = pos;
    g_iIntroCamExtraCount[slot] = extraCount;
    for (int i = 0; i < INTRO_CAMERA_MAX_EXTRAS; i++)
        g_iIntroCamExtras[slot][i] = (i < extraCount) ? extras[i] : 0;
    g_bIntroCamPending[slot] = true;
    AddIntroKnownCamera(camera);

    if (!g_bIntroCamScheduled)
    {
        g_bIntroCamScheduled = true;
        RequestFrame(Frame_ApplyIntroCameraMirror);
    }

    if (g_cCameraDebug.BoolValue)
    {
        PrintToServer("%s 开场镜头对位排队：camera=%d 角色=%s(%d) pos=%d 目标=%s=%d 额外=%d",
                      LOG_TAG, camera,
                      (role >= 0) ? g_sCameraCharacterNames[role] : "?", role, pos,
                      IsFakeClient(original) ? "bot" : "玩家", original, extraCount);
    }
    return true;
}

bool HandleIntroCameraHandoff(int camera, DHookParam hParams)
{
    if (!IsCameraFeatureEnabled() || hParams == null)
        return false;

    int slot = FindIntroCamSlot(camera);
    if (slot < 0)
        return false;

    if (!g_bIntroActive)
    {
        g_bIntroCamPendingCleanup[slot] = false;
        CleanupIntroCameraViewers(camera, true);
        return true;
    }

    if (!g_bIntroCamPendingCleanup[slot])
        return false;

    g_bIntroCamPendingCleanup[slot] = false;

    int oldTarget = g_iIntroCamOriginal[slot];
    int role      = g_iIntroCamRole[slot];
    int slotPos   = g_iIntroCamPosition[slot];

    bool oldOwnerStays = false;
    if (IsAliveSurvivorClient(oldTarget))
    {
        if (slotPos > 0)
            oldOwnerStays = (GetPlayerPositionEntity(oldTarget) == slotPos);
        else
            oldOwnerStays = true;
    }

    char target[64];
    bool haveTarget     = GetCameraInputString(hParams, target, sizeof(target));
    bool selectorTarget = (haveTarget && target[0] == '!');
    int activator       = ResolveInputActivatorClient(hParams);

    int newTarget = 0;
    if (selectorTarget)
    {
        int selectorRole = GetCameraCharacterFromName(target[1]);
        if (selectorRole >= 0 && IsMapGenerationRole(selectorRole))
            role = selectorRole;

        if (role >= 0 && role < MAX_CHARACTERS)
            newTarget = FindTeam2ByMappedRole(role);
    }
    else if (IsAliveSurvivorClient(activator))
    {
        newTarget = activator;
    }

    if (newTarget == 0 && IsAliveSurvivorClient(oldTarget))
        newTarget = oldTarget;

    if (newTarget == 0 && role >= 0 && role < MAX_CHARACTERS)
        newTarget = FindTeam2ByMappedRole(role);

    if (oldOwnerStays)
        newTarget = oldTarget;

    if (newTarget <= 0)
    {
        CleanupIntroCameraViewers(camera, true);
        if (g_cCameraDebug.BoolValue)
            PrintToServer("%s 开场镜头接管失败，已取消配对：camera=%d", LOG_TAG, camera);
        return true;
    }

    int newPos = GetPlayerPositionEntity(newTarget);
    if (slotPos <= 0 && newPos > 0)
        slotPos = newPos;
    if (slotPos > 0)
    {
        int posRole = GetRoleFromPositionEntity(slotPos);
        if (posRole >= 0 && IsMapGenerationRole(posRole))
            role = posRole;
    }

    if (g_iCameraForExtra[newTarget] == camera)
        g_iCameraForExtra[newTarget] = 0;

    int extras[INTRO_CAMERA_MAX_EXTRAS];
    int extraCount = 0;
    if (slotPos > 0)
    {
        extraCount = CollectPositionExtras(slotPos, newTarget, extras);
    }
    else if (role >= 0 && role < MAX_CHARACTERS)
    {
        for (int i = 1; i <= MaxClients; i++)
        {
            if (i == newTarget || !IsAliveSurvivorClient(i))
                continue;
            if (GetMappedRole(i) != role)
                continue;
            if (extraCount < INTRO_CAMERA_MAX_EXTRAS)
                extras[extraCount++] = i;
        }
    }
    else
    {
        int oldCount = g_iIntroCamExtraCount[slot];
        for (int i = 0; i < oldCount; i++)
        {
            int extra = g_iIntroCamExtras[slot][i];
            if (extra <= 0 || extra == newTarget || !IsAliveSurvivorClient(extra))
                continue;
            if (extraCount < INTRO_CAMERA_MAX_EXTRAS)
                extras[extraCount++] = extra;
        }
    }

    if (g_bIntroActive)
    {
        SetClientIntroLock(oldTarget, true, camera);
        SetClientIntroLock(newTarget, true, camera);
        SetClientIntroLock(activator, true, camera);
        for (int i = 0; i < extraCount; i++)
            SetClientIntroLock(extras[i], true, camera);
        for (int i = 1; i <= MaxClients; i++)
        {
            if (IsAliveSurvivorClient(i) && GetPlayerViewEntity(i) == camera)
                SetClientIntroLock(i, true, camera);
        }
    }

    g_iIntroCamOriginal[slot]   = newTarget;
    g_iIntroCamRole[slot]       = role;
    g_iIntroCamPosition[slot]   = slotPos;
    g_iIntroCamExtraCount[slot] = extraCount;
    for (int i = 0; i < INTRO_CAMERA_MAX_EXTRAS; i++)
        g_iIntroCamExtras[slot][i] = (i < extraCount) ? extras[i] : 0;
    g_bIntroCamPending[slot] = true;

    if (!g_bIntroCamScheduled)
    {
        g_bIntroCamScheduled = true;
        RequestFrame(Frame_ApplyIntroCameraMirror);
    }

    if (g_cCameraDebug.BoolValue)
    {
        PrintToServer("%s 开场镜头接管：camera=%d 新目标=%s=%d 角色=%s(%d) pos=%d 额外=%d",
                      LOG_TAG, camera,
                      IsFakeClient(newTarget) ? "bot" : "玩家", newTarget,
                      (role >= 0) ? g_sCameraCharacterNames[role] : "?", role, slotPos, extraCount);
    }
    return true;
}

public void Frame_ApplyIntroCameraMirror()
{
    g_bIntroCamScheduled = false;
    g_bCameraEnableGuard = true;

    for (int slot = 0; slot < INTRO_CAMERA_SLOTS; slot++)
    {
        if (!g_bIntroCamPending[slot])
            continue;
        g_bIntroCamPending[slot] = false;

        if (g_bIntroCamPendingCleanup[slot])
            continue;

        int camera   = g_iIntroCamEntity[slot];
        int original = g_iIntroCamOriginal[slot];

        if (!IsCameraFeatureEnabled())
        {
            RelinquishIntroCameraSlot(slot);
            continue;
        }

        if (!g_bIntroActive)
        {
            CleanupIntroCameraViewers(camera, true);
            continue;
        }

        if (camera <= 0 || !IsValidEntity(camera)
            || original <= 0 || !IsClientInGame(original) || !IsPlayerAlive(original)
            || GetClientTeam(original) != 2)
        {
            CleanupIntroCameraViewers(camera, true);
            continue;
        }

        bool cameraActive = false;
        for (int i = 1; i <= MaxClients; i++)
        {
            if (IsClientInGame(i) && GetPlayerViewEntity(i) == camera)
            {
                cameraActive = true;
                break;
            }
        }
        if (!cameraActive)
        {
            CleanupIntroCameraViewers(camera, true);
            continue;
        }

        int role = g_iIntroCamRole[slot];
        int pos  = GetPlayerPositionEntity(original);
        if (pos <= 0)
            pos = g_iIntroCamPosition[slot];

        int extras[INTRO_CAMERA_MAX_EXTRAS];
        int extraCount = 0;
        if (pos > 0)
        {
            int posRole = GetRoleFromPositionEntity(pos);
            if (posRole >= 0 && IsMapGenerationRole(posRole))
                role = posRole;
            extraCount = CollectPositionExtras(pos, original, extras);
        }
        else
        {
            int oldCount = g_iIntroCamExtraCount[slot];
            for (int i = 0; i < oldCount; i++)
            {
                int extra = g_iIntroCamExtras[slot][i];
                if (extra <= 0 || extra > MaxClients || extra == original)
                    continue;
                if (!IsAliveSurvivorClient(extra))
                    continue;
                if (extraCount < INTRO_CAMERA_MAX_EXTRAS)
                    extras[extraCount++] = extra;
            }
        }

        // 移除不再属于本相机分组的观看者。
        for (int i = 1; i <= MaxClients; i++)
        {
            if (!IsClientInGame(i) || i == original)
                continue;
            if (GetPlayerViewEntity(i) != camera)
                continue;

            bool desired = false;
            for (int j = 0; j < extraCount; j++)
            {
                if (extras[j] == i)
                {
                    desired = true;
                    break;
                }
            }
            if (desired)
                continue;

            if (g_iCameraForExtra[i] == camera)
                g_iCameraForExtra[i] = 0;
            g_bCameraCleanup = true;
            ForceResetPlayerCameraView(i);
            g_bCameraCleanup = false;
            if (g_bIntroActive && IsAliveSurvivorClient(i))
                SetClientIntroLock(i, true, camera);
        }

        if (g_iCameraForExtra[original] == camera)
            g_iCameraForExtra[original] = 0;

        if (g_bIntroActive)
        {
            SetClientIntroLock(original, true, camera);
            for (int i = 0; i < extraCount; i++)
                SetClientIntroLock(extras[i], true, camera);
        }

        g_iIntroCamRole[slot]       = role;
        g_iIntroCamPosition[slot]   = pos;
        g_iIntroCamExtraCount[slot] = extraCount;
        for (int i = 0; i < INTRO_CAMERA_MAX_EXTRAS; i++)
            g_iIntroCamExtras[slot][i] = (i < extraCount) ? extras[i] : 0;

        int enabled = 0;
        for (int i = 0; i < extraCount; i++)
        {
            int extra                = extras[i];
            g_iCameraForExtra[extra] = camera;
            InternalEnableCameraForClient(camera, extra);
            enabled++;
        }

        InternalEnableCameraForClient(camera, original);

        if (g_cCameraDebug.BoolValue)
        {
            PrintToServer("%s 开场镜头对位生效：camera=%d 目标=%s=%d 角色=%s(%d) pos=%d 额外观看=%d",
                          LOG_TAG, camera,
                          IsFakeClient(original) ? "bot" : "玩家", original,
                          (role >= 0) ? g_sCameraCharacterNames[role] : "?", role, pos, enabled);
        }
    }

    g_bCameraEnableGuard = false;
}

public void Frame_CheckIntroCameraCleanup()
{
    g_bIntroCamCleanupScheduled = false;

    for (int slot = 0; slot < INTRO_CAMERA_SLOTS; slot++)
    {
        if (!g_bIntroCamPendingCleanup[slot])
            continue;

        int camera                      = g_iIntroCamEntity[slot];
        g_bIntroCamPendingCleanup[slot] = false;

        if (camera > 0 && FindIntroCamSlot(camera) == slot)
        {
            CleanupIntroCameraViewers(camera, true);
            if (g_cCameraDebug.BoolValue)
                PrintToServer("%s 开场镜头对位结束：camera=%d 已恢复所有观看者", LOG_TAG, camera);
        }
        else
        {
            ClearIntroCamSlot(slot);
        }
    }

    MaybeClearIntroActive();
}

// ============================================================================
//  非开场反向 !role 相机（主人 + 客人）
// ============================================================================

void ResetReverseCameraSession(int camera)
{
    if (camera < 1 || camera >= CAMERA_MIRROR_MAX)
        return;

    int oldGuest = g_iRevCamGuest[camera];
    if (oldGuest > 0 && oldGuest <= MaxClients && g_iCameraForExtra[oldGuest] == camera)
        g_iCameraForExtra[oldGuest] = 0;

    g_iCameraPendingRole[camera]    = -1;
    g_iRevCamRole[camera]           = -1;
    g_iRevCamOwner[camera]          = 0;
    g_iRevCamGuest[camera]          = 0;
    g_iRevCamActivator[camera]      = 0;
    g_bRevCamPendingCleanup[camera] = false;
    g_bRevCamPromoted[camera]       = false;
}

/**
 * 关闭相机开关时只移除本插件补入的客人，保留地图当前相机主人。
 */
void RelinquishReverseCameraSession(int camera)
{
    if (camera < 1 || camera >= CAMERA_MIRROR_MAX)
        return;

    int guest = g_iRevCamGuest[camera];
    if (guest > 0 && guest <= MaxClients && g_iCameraForExtra[guest] == camera)
    {
        g_iCameraForExtra[guest] = 0;
        if (IsClientInGame(guest) && GetPlayerViewEntity(guest) == camera)
        {
            g_bCameraCleanup = true;
            ForceResetPlayerCameraView(guest);
            g_bCameraCleanup = false;
        }
    }
    ResetReverseCameraSession(camera);
}

void SetReverseCameraSession(int camera, int role, int owner, int guest)
{
    if (camera < 1 || camera >= CAMERA_MIRROR_MAX)
        return;

    int oldGuest = g_iRevCamGuest[camera];
    if (oldGuest > 0 && oldGuest != guest && oldGuest <= MaxClients
        && g_iCameraForExtra[oldGuest] == camera)
        g_iCameraForExtra[oldGuest] = 0;

    g_iRevCamRole[camera]  = role;
    g_iRevCamOwner[camera] = owner;
    g_iRevCamGuest[camera] = guest;
    if (guest > 0)
        g_iCameraForExtra[guest] = camera;
    g_bRevCamPromoted[camera] = (GetEffectiveCharacter(owner) != role);
}

void ResolveReverseCameraPair(int camera, int role, int activator, int &owner, int &guest)
{
    owner = 0;
    guest = 0;
    if (camera < 1 || camera >= CAMERA_MIRROR_MAX || role < 0 || role >= MAX_CHARACTERS)
        return;

    int nativeOwner = FindTeam2ByCharacter(role, true);
    int counterpart = ConvertCharacter(role);
    int mirror      = (counterpart >= 0) ? FindTeam2ByCharacter(counterpart, true) : 0;

    if (g_bRevCamPromoted[camera])
    {
        int promoted = g_iRevCamOwner[camera];
        if (IsAliveSurvivorClient(promoted))
            owner = promoted;
        else
            g_bRevCamPromoted[camera] = false;
    }

    if (owner == 0 && IsAliveSurvivorClient(nativeOwner))
        owner = nativeOwner;

    if (owner == 0)
    {
        int previous = g_iRevCamOwner[camera];
        if (IsAliveSurvivorClient(previous))
            owner = previous;
    }

    if (owner == 0 && IsAliveSurvivorClient(activator))
        owner = activator;

    if (owner == 0 && IsAliveSurvivorClient(mirror))
        owner = mirror;

    if (owner == 0)
        return;

    if (owner == mirror)
    {
        if (IsAliveSurvivorClient(nativeOwner) && nativeOwner != owner)
            guest = nativeOwner;
    }
    else
    {
        if (IsAliveSurvivorClient(mirror) && mirror != owner)
            guest = mirror;
        else
        {
            int previousGuest = g_iRevCamGuest[camera];
            if (IsAliveSurvivorClient(previousGuest) && previousGuest != owner)
                guest = previousGuest;
        }
    }

    g_bRevCamPromoted[camera] = (GetEffectiveCharacter(owner) != role);
}

void CleanupReverseCameraViewers(int camera)
{
    if (camera < 1 || camera >= CAMERA_MIRROR_MAX)
        return;

    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i))
            continue;
        bool viewing = (GetPlayerViewEntity(i) == camera);
        bool paired  = (g_iCameraForExtra[i] == camera);
        if (!viewing && !paired)
            continue;
        if (paired)
            g_iCameraForExtra[i] = 0;
        if (viewing)
        {
            g_bCameraCleanup = true;
            ForceResetPlayerCameraView(i);
            g_bCameraCleanup = false;
        }
    }

    ResetReverseCameraSession(camera);
}

bool PromoteReverseCameraOwner(int camera, int newOwner)
{
    if (!IsValidEntity(camera) || !IsAliveSurvivorClient(newOwner))
        return false;
    int role = g_iRevCamRole[camera];
    if (role < 0 || role >= MAX_CHARACTERS)
        return false;

    int oldOwner = g_iRevCamOwner[camera];
    if (oldOwner > 0 && oldOwner <= MaxClients)
    {
        g_bCameraCleanup = true;
        ForceResetPlayerCameraView(oldOwner);
        g_bCameraCleanup = false;
    }

    InternalEnableCameraForClient(camera, newOwner);
    SetReverseCameraSession(camera, role, newOwner, 0);
    g_bRevCamPendingCleanup[camera] = false;
    g_bRevCamPromoted[camera]       = (GetEffectiveCharacter(newOwner) != role);

    g_iCameraPendingRole[camera] = role;
    if (!g_bCameraPendingScheduled)
    {
        g_bCameraPendingScheduled = true;
        RequestFrame(Frame_ApplyReverseCameraMirror);
    }
    return true;
}

void EndReverseCameraSafely(int camera)
{
    if (camera < 1 || camera >= CAMERA_MIRROR_MAX)
        return;

    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i))
            continue;
        bool viewing = (GetPlayerViewEntity(i) == camera);
        bool paired  = (g_iCameraForExtra[i] == camera);
        if (!viewing && !paired)
            continue;
        if (paired)
            g_iCameraForExtra[i] = 0;
        if (viewing)
        {
            g_bCameraCleanup = true;
            ForceResetPlayerCameraView(i);
            g_bCameraCleanup = false;
        }
    }

    ResetReverseCameraSession(camera);
    if (IsValidEntity(camera))
        AcceptEntityInput(camera, "Disable");
}

void CleanupDisabledCameraSessions(int camera)
{
    if (camera < 1 || camera >= CAMERA_MIRROR_MAX)
        return;

    int slot = FindIntroCamSlot(camera);
    if (slot >= 0)
    {
        g_bIntroCamPendingCleanup[slot] = false;
        RelinquishIntroCameraSlot(slot);
    }

    if (g_iRevCamRole[camera] >= 0 || g_bRevCamPendingCleanup[camera]
        || g_iCameraPendingRole[camera] >= 0)
    {
        g_bRevCamPendingCleanup[camera] = false;
        RelinquishReverseCameraSession(camera);
    }
}

public void Frame_ApplyReverseCameraMirror()
{
    g_bCameraPendingScheduled = false;
    g_bCameraEnableGuard      = true;

    for (int camera = 1; camera < CAMERA_MIRROR_MAX; camera++)
    {
        int role = g_iCameraPendingRole[camera];
        if (role < 0)
            continue;

        g_iCameraPendingRole[camera] = -1;

        if (g_bRevCamPendingCleanup[camera])
            continue;

        if (!IsCameraFeatureEnabled())
        {
            RelinquishReverseCameraSession(camera);
            continue;
        }

        if (!IsValidEntity(camera) || role < 0 || role >= MAX_CHARACTERS)
        {
            CleanupReverseCameraViewers(camera);
            continue;
        }

        int owner = 0;
        int guest = 0;
        ResolveReverseCameraPair(camera, role, g_iRevCamActivator[camera], owner, guest);
        if (owner <= 0)
        {
            CleanupReverseCameraViewers(camera);
            continue;
        }
        if (guest == owner || !IsAliveSurvivorClient(guest))
            guest = 0;

        for (int i = 1; i <= MaxClients; i++)
        {
            if (!IsClientInGame(i) || i == owner || i == guest)
                continue;
            if (GetPlayerViewEntity(i) != camera)
                continue;
            if (g_iCameraForExtra[i] == camera)
                g_iCameraForExtra[i] = 0;
            g_bCameraCleanup = true;
            ForceResetPlayerCameraView(i);
            g_bCameraCleanup = false;
        }

        SetReverseCameraSession(camera, role, owner, guest);

        if (guest > 0)
            InternalEnableCameraForClient(camera, guest);
        InternalEnableCameraForClient(camera, owner);

        if (g_cCameraDebug.BoolValue)
        {
            PrintToServer("%s 镜头对位观看生效：camera=%d role=%s(%d) 主人=%s=%d 客人=%s=%d",
                          LOG_TAG, camera,
                          (role >= 0) ? g_sCameraCharacterNames[role] : "?", role,
                          IsFakeClient(owner) ? "bot" : "玩家", owner,
                          guest > 0 ? (IsFakeClient(guest) ? "bot" : "玩家") : "无", guest);
        }
    }

    g_bCameraEnableGuard = false;
}

public void Frame_CheckReverseCameraCleanup()
{
    g_bRevCamCleanupScheduled = false;

    for (int camera = 1; camera < CAMERA_MIRROR_MAX; camera++)
    {
        if (!g_bRevCamPendingCleanup[camera])
            continue;
        g_bRevCamPendingCleanup[camera] = false;

        if (g_iRevCamRole[camera] >= 0)
        {
            CleanupReverseCameraViewers(camera);
            if (g_cCameraDebug.BoolValue)
                PrintToServer("%s 镜头对位结束：camera=%d 已恢复主人/客人", LOG_TAG, camera);
        }
        else
        {
            ResetReverseCameraSession(camera);
        }
    }
}

// ============================================================================
//  相机钩子
// ============================================================================

public MRESReturn Hook_CameraInputEnable_Pre(int pThis, DHookParam hParams)
{
    if (pThis < 1 || pThis >= CAMERA_MIRROR_MAX)
        return MRES_Ignored;

    if (g_bCameraEnableGuard)
        return MRES_Ignored;

    if (!IsCameraFeatureEnabled())
    {
        CleanupDisabledCameraSessions(pThis);
        return MRES_Ignored;
    }

    if (HandleIntroCameraHandoff(pThis, hParams))
        return MRES_Ignored;

    if (TryScheduleIntroCameraMirror(pThis, hParams))
        return MRES_Ignored;

    char target[64];
    bool haveTarget     = GetCameraInputString(hParams, target, sizeof(target));
    bool selectorTarget = (haveTarget && target[0] == '!');

    // 开场窗口内的 !role 相机由开场状态机独占；没有额外观看者时不落入反向逻辑。
    if (g_bIntroActive && g_fIntroCameraWindow > 0.0
        && GetGameTime() <= g_fIntroCameraWindow
        && selectorTarget
        && g_iRevCamRole[pThis] < 0 && !g_bRevCamPendingCleanup[pThis])
        return MRES_Ignored;

    // 这台相机仍属于开场状态机时，不再为它建立反向相机会话。
    if (FindIntroCamSlot(pThis) >= 0)
        return MRES_Ignored;

    bool hasSession = (g_iRevCamRole[pThis] >= 0 || g_bRevCamPendingCleanup[pThis]);

    if (hasSession)
    {
        int role = g_iRevCamRole[pThis];
        if (selectorTarget)
        {
            int selectedRole = GetCameraCharacterFromName(target[1]);
            if (selectedRole >= 0 && IsMapGenerationRole(selectedRole))
                role = selectedRole;
        }
        if (role < 0 || role >= MAX_CHARACTERS)
            return MRES_Ignored;

        g_bRevCamPendingCleanup[pThis] = false;
        g_iCameraPendingRole[pThis]    = role;
        g_iRevCamActivator[pThis]      = ResolveInputActivatorClient(hParams);
        if (!g_bCameraPendingScheduled)
        {
            g_bCameraPendingScheduled = true;
            RequestFrame(Frame_ApplyReverseCameraMirror);
        }

        if (g_cCameraDebug.BoolValue)
            PrintToServer("%s 镜头对位交接排队：camera=%d role=%s(%d)",
                          LOG_TAG, pThis, g_sCameraCharacterNames[role], role);
        return MRES_Ignored;
    }

    if (!selectorTarget)
        return MRES_Ignored;

    int role = GetCameraCharacterFromName(target[1]);
    if (role < 0 || !IsMapGenerationRole(role))
        return MRES_Ignored;

    int nativeOwner = FindTeam2ByCharacter(role, true);
    int counterpart = ConvertCharacter(role);
    int mirrorOwner = (counterpart >= 0) ? FindTeam2ByCharacter(counterpart, true) : 0;
    if (nativeOwner <= 0 || mirrorOwner <= 0 || mirrorOwner == nativeOwner)
        return MRES_Ignored;

    SetReverseCameraSession(pThis, role, nativeOwner, mirrorOwner);
    g_bRevCamPendingCleanup[pThis] = false;
    g_iCameraPendingRole[pThis]    = role;
    g_iRevCamActivator[pThis]      = ResolveInputActivatorClient(hParams);
    if (!g_bCameraPendingScheduled)
    {
        g_bCameraPendingScheduled = true;
        RequestFrame(Frame_ApplyReverseCameraMirror);
    }

    if (g_cCameraDebug.BoolValue)
    {
        PrintToServer("%s 镜头对位观看排队：%s (role=%d) 主人=%s=%d 客人=%s=%d",
                      LOG_TAG, target, role,
                      IsFakeClient(nativeOwner) ? "bot" : "玩家", nativeOwner,
                      IsFakeClient(mirrorOwner) ? "bot" : "玩家", mirrorOwner);
    }
    return MRES_Ignored;
}

public MRESReturn Hook_CameraDisable_Post(int pThis)
{
    if (pThis < 1 || pThis >= CAMERA_MIRROR_MAX)
        return MRES_Ignored;

    int introSlot = FindIntroCamSlot(pThis);
    if (introSlot >= 0)
    {
        if (!IsCameraFeatureEnabled())
        {
            RelinquishIntroCameraSlot(introSlot);
            if (g_cCameraDebug.BoolValue)
                PrintToServer("%s 相机开关已关闭：camera=%d 仅移除额外观看者", LOG_TAG, pThis);
            return MRES_Ignored;
        }

        if (!g_bIntroActive)
        {
            CleanupIntroCameraViewers(pThis, true);
            if (g_cCameraDebug.BoolValue)
                PrintToServer("%s 开场镜头对位结束：camera=%d 已恢复所有观看者", LOG_TAG, pThis);
            return MRES_Ignored;
        }

        int oldTarget = g_iIntroCamOriginal[introSlot];
        SetClientIntroLock(oldTarget, true, pThis);
        for (int i = 1; i <= MaxClients; i++)
        {
            if (IsAliveSurvivorClient(i) && GetPlayerViewEntity(i) == pThis)
                SetClientIntroLock(i, true, pThis);
        }

        if (!g_bIntroCamPendingCleanup[introSlot])
        {
            g_bIntroCamPendingCleanup[introSlot] = true;
            if (!g_bIntroCamCleanupScheduled)
            {
                g_bIntroCamCleanupScheduled = true;
                RequestFrame(Frame_CheckIntroCameraCleanup);
            }
        }
        if (g_iRevCamRole[pThis] >= 0 || g_bRevCamPendingCleanup[pThis])
            CleanupReverseCameraViewers(pThis);
        return MRES_Ignored;
    }

    if (!IsCameraFeatureEnabled())
    {
        if (g_iRevCamRole[pThis] >= 0 || g_bRevCamPendingCleanup[pThis])
        {
            g_bRevCamPendingCleanup[pThis] = false;
            RelinquishReverseCameraSession(pThis);
        }
        return MRES_Ignored;
    }

    if (g_iRevCamRole[pThis] >= 0 || g_bRevCamPendingCleanup[pThis])
    {
        if (!g_bRevCamPendingCleanup[pThis])
        {
            g_bRevCamPendingCleanup[pThis] = true;
            if (!g_bRevCamCleanupScheduled)
            {
                g_bRevCamCleanupScheduled = true;
                RequestFrame(Frame_CheckReverseCameraCleanup);
            }
        }
    }

    return MRES_Ignored;
}

public MRESReturn Hook_SetViewEntity_Pre(int pThis, DHookParam hParams)
{
    if (g_bCameraCleanup || hParams == null)
        return MRES_Ignored;

    if (pThis < 1 || pThis > MaxClients)
        return MRES_Ignored;

    if (!IsCameraFeatureEnabled())
    {
        if (g_iCameraForExtra[pThis] > 0)
            g_iCameraForExtra[pThis] = 0;
        return MRES_Ignored;
    }

    if (!IsAliveSurvivorClient(pThis))
    {
        g_iCameraForExtra[pThis] = 0;
        return MRES_Ignored;
    }

    int camera = g_iCameraForExtra[pThis];
    if (camera <= 0 || camera >= CAMERA_MIRROR_MAX || !IsValidEntity(camera))
        return MRES_Ignored;

    if (g_iRevCamRole[camera] >= 0)
    {
        // 反向相机会话仍在进行。
    }
    else if (!g_bIntroActive || FindIntroCamSlot(camera) < 0)
    {
        // 开场已结束，不再把该额外观看者的视角改回相机。
        g_iCameraForExtra[pThis] = 0;
        return MRES_Ignored;
    }

    if (!IsClientInGame(pThis))
    {
        g_iCameraForExtra[pThis] = 0;
        return MRES_Ignored;
    }

    bool nullView = DHookIsNullParam(hParams, 1);
    if (!nullView)
    {
        int view = DHookGetParam(hParams, 1);
        if (view == camera)
            return MRES_Ignored;
    }

    DHookSetParam(hParams, 1, camera);

    if (g_cCameraDebug.BoolValue)
    {
        PrintToServer("%s 镜头对位保持%s：%s=%d 的视角重置被改回 camera=%d",
                      LOG_TAG, nullView ? "（空视角重定向）" : "",
                      IsFakeClient(pThis) ? "bot" : "玩家", pThis, camera);
    }
    return MRES_ChangedHandled;
}

// 可选加速清理：如果服务器装了 Left4DHooks，它的全局 forward 会调用下面两个
// public 函数。没有 Left4DHooks 也不影响本插件（不 include、不依赖）。
public void L4D_OnFinishIntro()
{
    Camera_OnFinishIntro();
}

public void L4D_OnReleaseSurvivorPositions()
{
    Camera_OnReleaseSurvivorPositions();
}

// ============================================================================
//  相机视角 / 视图模型恢复
// ============================================================================

void RestoreViewModelByObject(int client)
{
    if (!g_bWindowsBuild)
        return;

    Address player = GetEntityAddress(client);
    if (player == Address_Null || g_addrSetViewEntity == Address_Null)
        return;

    static const int objOffsets[2]   = { 0x1a44, 0x1a64 };
    static const int flagOffsets[2]  = { 0x1acc, 0x1aec };
    static const int vtableDeltas[2] = { 0x4B2DF4, 0x497708 };
    int refAddr = view_as<int>(g_addrSetViewEntity);

    for (int i = 0; i < 2; i++)
    {
        Address obj  = player + view_as<Address>(objOffsets[i]);
        Address vtbl = view_as<Address>(LoadFromAddress(obj, NumberType_Int32));
        if (vtbl == Address_Null)
            continue;

        if (view_as<int>(vtbl) - refAddr != vtableDeltas[i])
            continue;

        Address flag = player + view_as<Address>(flagOffsets[i]);
        if (LoadFromAddress(flag, NumberType_Int8) == 1)
            return;

        Address fn = view_as<Address>(LoadFromAddress(vtbl, NumberType_Int32));
        if (fn == Address_Null)
            return;

        int fnAddr = view_as<int>(fn);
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

        if (g_cCameraDebug.BoolValue)
            PrintToServer("%s 镜头恢复使用视图模型对象回退（布局=%s）", LOG_TAG, i == 0 ? "2243" : "2155");
        return;
    }

    if (g_cCameraDebug.BoolValue)
        PrintToServer("%s 视图模型对象布局未识别，跳过回退恢复", LOG_TAG);
}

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

    g_iIntroLockCamera[client] = 0;
}

// ============================================================================
//  断开 / 实体销毁安全清理
// ============================================================================

void DetachClientForDisconnect(int client)
{
    if (client < 1 || client > MaxClients)
        return;
    if (IsClientInGame(client))
    {
        g_bCameraCleanup = true;
        ForceResetPlayerCameraView(client);
        g_bCameraCleanup = false;
    }
    g_iCameraForExtra[client]  = 0;
    g_iIntroLockCamera[client] = 0;
}

public void OnClientDisconnect(int client)
{
    if (client < 1 || client > MaxClients)
        return;

    bool enabled = IsCameraFeatureEnabled();

    for (int slot = 0; slot < INTRO_CAMERA_SLOTS; slot++)
    {
        int camera = g_iIntroCamEntity[slot];
        if (camera <= 0)
            continue;

        int owner      = g_iIntroCamOriginal[slot];
        bool isExtra   = false;
        int extraCount = g_iIntroCamExtraCount[slot];
        for (int i = 0; i < extraCount; i++)
        {
            if (g_iIntroCamExtras[slot][i] == client)
            {
                isExtra = true;
                break;
            }
        }

        if (owner == client)
        {
            if (!enabled || !g_bIntroActive || g_bIntroCamPendingCleanup[slot])
            {
                EndIntroCameraSafely(slot);
                continue;
            }

            int newOwner = FindPromotableIntroExtra(slot, client);
            if (newOwner > 0 && PromoteIntroCameraOwner(slot, newOwner))
            {
                if (g_cCameraDebug.BoolValue)
                    PrintToServer("%s 开场相机主人断开：camera=%d 提升客人 %s=%d 为新主人",
                                  LOG_TAG, camera, IsFakeClient(newOwner) ? "bot" : "玩家", newOwner);
            }
            else
            {
                EndIntroCameraSafely(slot);
            }
        }
        else if (isExtra)
        {
            DetachClientForDisconnect(client);
            for (int i = 0; i < extraCount; i++)
            {
                if (g_iIntroCamExtras[slot][i] == client)
                    g_iIntroCamExtras[slot][i] = 0;
            }
            if (enabled && g_bIntroActive && !g_bIntroCamPendingCleanup[slot])
            {
                g_bIntroCamPending[slot] = true;
                if (!g_bIntroCamScheduled)
                {
                    g_bIntroCamScheduled = true;
                    RequestFrame(Frame_ApplyIntroCameraMirror);
                }
            }
        }
    }

    for (int camera = 1; camera < CAMERA_MIRROR_MAX; camera++)
    {
        int role = g_iRevCamRole[camera];
        if (role < 0)
            continue;

        int owner = g_iRevCamOwner[camera];
        int guest = g_iRevCamGuest[camera];
        if (owner == client)
        {
            if (enabled && !g_bRevCamPendingCleanup[camera]
                && IsAliveSurvivorClient(guest) && guest != client
                && PromoteReverseCameraOwner(camera, guest))
            {
                if (g_cCameraDebug.BoolValue)
                    PrintToServer("%s 相机主人断开：camera=%d role=%d 提升客人 %s=%d 为新主人",
                                  LOG_TAG, camera, role, IsFakeClient(guest) ? "bot" : "玩家", guest);
            }
            else
            {
                EndReverseCameraSafely(camera);
            }
        }
        else if (guest == client)
        {
            DetachClientForDisconnect(client);
            if (g_iRevCamGuest[camera] == client)
                g_iRevCamGuest[camera] = 0;
            if (g_iCameraForExtra[client] == camera)
                g_iCameraForExtra[client] = 0;

            if (enabled && !g_bRevCamPendingCleanup[camera])
            {
                g_iCameraPendingRole[camera] = role;
                if (!g_bCameraPendingScheduled)
                {
                    g_bCameraPendingScheduled = true;
                    RequestFrame(Frame_ApplyReverseCameraMirror);
                }
            }
        }
    }

    g_iCameraForExtra[client]  = 0;
    g_iIntroLockCamera[client] = 0;
}

public void OnEntityDestroyed(int entity)
{
    if (entity <= 0)
        return;

    RemoveIntroKnownCamera(entity);

    int slot = FindIntroCamSlot(entity);
    if (slot >= 0)
    {
        CleanupIntroCameraViewers(entity, true);
        MaybeClearIntroActive();
        if (g_cCameraDebug.BoolValue)
            PrintToServer("%s 开场相机实体已销毁：camera=%d，已恢复所有观看者", LOG_TAG, entity);
        return;
    }

    if (entity < CAMERA_MIRROR_MAX && g_iRevCamRole[entity] >= 0)
    {
        CleanupReverseCameraViewers(entity);
        if (g_cCameraDebug.BoolValue)
            PrintToServer("%s 相机实体已销毁：camera=%d，已恢复主人/客人", LOG_TAG, entity);
        return;
    }

    if (entity > MaxClients)
        return;

    int client = entity;

    for (int i = 0; i < INTRO_CAMERA_SLOTS; i++)
    {
        int camera = g_iIntroCamEntity[i];
        if (camera <= 0 || g_iIntroCamOriginal[i] != client)
            continue;
        int newOwner = FindPromotableIntroExtra(i, client);
        if (IsCameraFeatureEnabled() && g_bIntroActive && !g_bIntroCamPendingCleanup[i]
            && newOwner > 0 && PromoteIntroCameraOwner(i, newOwner))
        {
            if (g_cCameraDebug.BoolValue)
                PrintToServer("%s 相机主人实体销毁：camera=%d 提升客人 %s=%d",
                              LOG_TAG, camera, IsFakeClient(newOwner) ? "bot" : "玩家", newOwner);
        }
        else
        {
            EndIntroCameraSafely(i);
        }
    }

    for (int i = 0; i < INTRO_CAMERA_SLOTS; i++)
    {
        int camera = g_iIntroCamEntity[i];
        if (camera <= 0 || g_iIntroCamOriginal[i] == client)
            continue;

        bool wasExtra = false;
        for (int j = 0; j < g_iIntroCamExtraCount[i]; j++)
        {
            if (g_iIntroCamExtras[i][j] == client)
            {
                g_iIntroCamExtras[i][j] = 0;
                wasExtra = true;
                break;
            }
        }
        if (!wasExtra)
            continue;

        if (g_iCameraForExtra[client] == camera)
            g_iCameraForExtra[client] = 0;
        g_iIntroLockCamera[client] = 0;
        if (IsCameraFeatureEnabled() && g_bIntroActive && !g_bIntroCamPendingCleanup[i])
        {
            g_bIntroCamPending[i] = true;
            if (!g_bIntroCamScheduled)
            {
                g_bIntroCamScheduled = true;
                RequestFrame(Frame_ApplyIntroCameraMirror);
            }
        }
    }

    for (int camera = 1; camera < CAMERA_MIRROR_MAX; camera++)
    {
        if (g_iRevCamRole[camera] < 0 || g_iRevCamOwner[camera] != client)
            continue;
        int guest = g_iRevCamGuest[camera];
        if (IsCameraFeatureEnabled() && !g_bRevCamPendingCleanup[camera]
            && IsAliveSurvivorClient(guest) && guest != client
            && PromoteReverseCameraOwner(camera, guest))
        {
            if (g_cCameraDebug.BoolValue)
                PrintToServer("%s 相机主人实体销毁：camera=%d role=%d 提升客人 %s=%d",
                              LOG_TAG, camera, g_iRevCamRole[camera],
                              IsFakeClient(guest) ? "bot" : "玩家", guest);
        }
        else
        {
            EndReverseCameraSafely(camera);
        }
    }

    for (int camera = 1; camera < CAMERA_MIRROR_MAX; camera++)
    {
        if (g_iRevCamRole[camera] < 0 || g_iRevCamGuest[camera] != client)
            continue;

        if (g_iCameraForExtra[client] == camera)
            g_iCameraForExtra[client] = 0;
        g_iRevCamGuest[camera] = 0;
        if (g_iRevCamOwner[camera] == client)
            continue;

        if (IsCameraFeatureEnabled() && !g_bRevCamPendingCleanup[camera])
        {
            g_iCameraPendingRole[camera] = g_iRevCamRole[camera];
            if (!g_bCameraPendingScheduled)
            {
                g_bCameraPendingScheduled = true;
                RequestFrame(Frame_ApplyReverseCameraMirror);
            }
        }
    }
}
