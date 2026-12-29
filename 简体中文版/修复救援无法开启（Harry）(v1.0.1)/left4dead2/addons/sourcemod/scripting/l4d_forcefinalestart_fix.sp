#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>
#include <sdkhooks>
#include <dhooks>
#include <left4dhooks> // https://forums.alliedmods.net/showthread.php?t=321696


#define PLUGIN_NAME                   "l4d_forcefinalestart_fix"
#define PLUGIN_VERSION                "1.0.1-2026/12/29"

public Plugin myinfo =
{
    name        = PLUGIN_NAME,
    author      = "Harry",
    description = "防止地图在并非所有生还者都位于 FINALE 属性区域时使用 ForceFinaleStart 而导致的终局卡死",
    version     = PLUGIN_VERSION,
    url         = "https://steamcommunity.com/profiles/76561198026784913/"
}

bool g_bL4D2Version;
public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int err_max)
{
    EngineVersion test = GetEngineVersion();

    if( test == Engine_Left4Dead )
    {
        g_bL4D2Version = false;
    }
    else if( test == Engine_Left4Dead2 )
    {
        g_bL4D2Version = true;
    }
    else
    {
        strcopy(error, err_max, "本插件仅支持 Left 4 Dead 2。");
        return APLRes_SilentFailure;
    }

    return APLRes_Success;
}


#define CVAR_FLAGS                    FCVAR_NOTIFY
#define CVAR_FLAGS_PLUGIN_VERSION     FCVAR_NOTIFY|FCVAR_DONTRECORD|FCVAR_SPONLY

#define NAV_FINALE                    64

ConVar g_hCvarEnable;
bool g_bCvarEnable;

bool 
    g_bIsFinalMap,
    g_bFinaleStarted;

int
    g_iMapGen;

char 
    g_sCurrentMap[64];

DynamicHook
    g_hAcceptInput;

ArrayList 
    alNavAreasWithoutFinale;

public void OnPluginStart()
{
    GameData hGameData;
    if(g_bL4D2Version)
    {
        hGameData = LoadGameConfigFile("left4dhooks.l4d2");
    }
    else
    {
        hGameData = LoadGameConfigFile("left4dhooks.l4d1");
    }
     
    int offset = hGameData.GetOffset("CBaseEntity::AcceptInput");
    delete hGameData;

    if (offset == -1)
        SetFailState("获取 AcceptInput 偏移失败，请安装 left4dhooks gamedata");

    g_hAcceptInput = new DynamicHook(offset, HookType_Entity, ReturnType_Bool, ThisPointer_CBaseEntity);
    g_hAcceptInput.AddParam(HookParamType_CharPtr);
    g_hAcceptInput.AddParam(HookParamType_CBaseEntity);
    g_hAcceptInput.AddParam(HookParamType_CBaseEntity);
    g_hAcceptInput.AddParam(HookParamType_Object, 20, DHookPass_ByVal|DHookPass_ODTOR|DHookPass_OCTOR|DHookPass_OASSIGNOP); // variant_t 是 12 字节（float[3]）加两个 int 类型参数组成的联合体：12 + 8 = 20
    g_hAcceptInput.AddParam(HookParamType_Int);

    g_hCvarEnable 		= CreateConVar( PLUGIN_NAME ... "_enable",        "1",   "=== 是否启用本插件（0：关闭 | 1：开启） === ", CVAR_FLAGS, true, 0.0, true, 1.0);
    CreateConVar(                       PLUGIN_NAME ... "_version",       PLUGIN_VERSION, PLUGIN_NAME ... " 插件版本", CVAR_FLAGS_PLUGIN_VERSION);
    AutoExecConfig(true,                PLUGIN_NAME);

    GetCvars();
    g_hCvarEnable.AddChangeHook(ConVarChanged_Cvars);

    HookEvent("round_start",			Event_RoundStart,	EventHookMode_PostNoCopy);

    alNavAreasWithoutFinale = new ArrayList();
}

// cvar 相关-------------------------------

void ConVarChanged_Cvars(ConVar hCvar, const char[] sOldVal, const char[] sNewVal)
{
	GetCvars();
}

void GetCvars()
{
    g_bCvarEnable = g_hCvarEnable.BoolValue;
}

// SourceMod API Forward 回调-------------------------------

public void OnMapStart()
{
    g_iMapGen++;
    if (alNavAreasWithoutFinale != null)
        alNavAreasWithoutFinale.Clear();
    g_bFinaleStarted = false;
    g_bIsFinalMap = L4D_IsMissionFinalMap(true);
    GetCurrentMap(g_sCurrentMap, sizeof(g_sCurrentMap));
}

public void OnMapEnd()
{
    g_iMapGen++;
    g_bIsFinalMap = false;
    g_bFinaleStarted = false;
    // 换图释放导航网格前清空缓存的原始 CNavArea* 指针。
    if (alNavAreasWithoutFinale != null)
        alNavAreasWithoutFinale.Clear();
}

// 部分实体会在 OnMapStart 之前就生成，需等待下一帧
public void OnEntityCreated(int entity, const char[] classname)
{
    switch (classname[0])
    {
        case 't':
        {
            //trigger_finale
            if (strcmp(classname, "trigger_finale") == 0) // 延迟生成
            {
                RequestFrame(OnNextFrame_trigger_finale, EntIndexToEntRef(entity));
            }
            // trigger_finale_dlc3 → 在 SpawnPost 时类名会变成 trigger_finale。
            else if (!g_bL4D2Version && strcmp(classname, "trigger_finale_dlc3") == 0) // 延迟生成
            {
                RequestFrame(OnNextFrame_trigger_finale_dlc3, EntIndexToEntRef(entity));
            }
        }
    }
}

// 事件-------------------------------

void Event_RoundStart(Event event, const char[] name, bool dontBroadcast)
{
    g_bFinaleStarted = false;
}

// 实体输出钩子-------------------

void EntityOutput_OnFinaleStart(const char[] output, int caller, int activator, float delay)
{
    if(g_bFinaleStarted) return;
    g_bFinaleStarted = true;
}

// DHooks 钩子-------------------

MRESReturn Hook_AcceptInputPre_trigger_finale(int pThis, DHookReturn hReturn, DHookParam hParams)
{
    if(g_bFinaleStarted) return MRES_Ignored;

    char inputName[17];
    DHookGetParamString(hParams, 1, inputName, sizeof(inputName));

    if (StrEqual(inputName, "ForceFinaleStart"))
    {
        SetAllNavAreasFinale();
        RequestFrame(Frame_RestoreNavAreas, g_iMapGen); // 仅作保险，以防其他插件拦截该输入
    }

    return MRES_Ignored;
}

MRESReturn Hook_AcceptInputPost_trigger_finale(int pThis, DHookReturn hReturn, DHookParam hParams)
{
    char inputName[17];
    DHookGetParamString(hParams, 1, inputName, sizeof(inputName));

    if (StrEqual(inputName, "ForceFinaleStart"))
        RestoreNavAreas();

    return MRES_Ignored;
}

// 定时器与帧------------------------

void OnNextFrame_trigger_finale(int entityRef)
{
    if(g_bCvarEnable == false || !g_bIsFinalMap) return;
    
    int entity = EntRefToEntIndex(entityRef);

    if (entity == INVALID_ENT_REFERENCE)
        return;

    int entity2 = MaxClients + 1;
    int count;
    while ((entity2 = FindEntityByClassname(entity2, "trigger_finale")) != -1)
    {
        if (!IsValidEntity(entity2))
            continue;	

        count++;
    }

    if(count > 1)
    {
        LogError("这张地图中存在多个 trigger_finale 实体：%s，已禁用插件", g_sCurrentMap);

        return;
    }

    g_hAcceptInput.HookEntity(Hook_Pre, entity, Hook_AcceptInputPre_trigger_finale);
    g_hAcceptInput.HookEntity(Hook_Post, entity, Hook_AcceptInputPost_trigger_finale);
    HookSingleEntityOutput(entity, "FinaleStart", EntityOutput_OnFinaleStart);
}

void OnNextFrame_trigger_finale_dlc3(int entityRef)
{
     if(g_bCvarEnable == false || !g_bIsFinalMap) return;

    // "trigger_finale_dlc3" 的类名会在 SpawnPost 时变成 "trigger_finale"。
    int entity = EntRefToEntIndex(entityRef);

    if (entity == INVALID_ENT_REFERENCE)
        return;

    int entity2 = MaxClients + 1;
    int count;
    while ((entity2 = FindEntityByClassname(entity2, "trigger_finale")) != -1)
    {
        if (!IsValidEntity(entity2))
            continue;	

        count++;
    }

    if(count > 1)
    {
        LogError("这张地图中存在多个 trigger_finale 实体：%s，已禁用插件", g_sCurrentMap);

        return;
    }

    HookSingleEntityOutput(entity, "FinaleStart", EntityOutput_OnFinaleStart);
}

void Frame_RestoreNavAreas(int mapGen)
{
    if (mapGen != g_iMapGen)
        return;

    RestoreNavAreas();
}

// 函数

void SetAllNavAreasFinale()
{
    ArrayList areas = new ArrayList();
    L4D_GetAllNavAreas(areas);

    delete alNavAreasWithoutFinale;
    alNavAreasWithoutFinale = new ArrayList();

    for (int i = 0; i < areas.Length; i++)
    {
        Address area = areas.Get(i);
        if (area == Address_Null)
            continue;
        int navSpawnAttributes = L4D_GetNavArea_SpawnAttributes(area);
        if (!(navSpawnAttributes & NAV_FINALE))
        {
            alNavAreasWithoutFinale.Push(area);
            L4D_SetNavArea_SpawnAttributes(area, navSpawnAttributes|NAV_FINALE);
        }
    }

    delete areas;
}

void RestoreNavAreas()
{
    if (alNavAreasWithoutFinale == null || alNavAreasWithoutFinale.Length == 0)
        return;

    for (int i = 0; i < alNavAreasWithoutFinale.Length; i++)
    {
        Address area = alNavAreasWithoutFinale.Get(i);
        if (area == Address_Null)
            continue;
        int navSpawnAttributes = L4D_GetNavArea_SpawnAttributes(area);
        navSpawnAttributes &= ~NAV_FINALE;
        L4D_SetNavArea_SpawnAttributes(area, navSpawnAttributes);
    }
    delete alNavAreasWithoutFinale;
    alNavAreasWithoutFinale = new ArrayList();
}
