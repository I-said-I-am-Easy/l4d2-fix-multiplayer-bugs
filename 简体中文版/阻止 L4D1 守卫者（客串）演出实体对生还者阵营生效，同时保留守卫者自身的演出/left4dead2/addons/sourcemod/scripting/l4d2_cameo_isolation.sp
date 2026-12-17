/**
 * ============================================================================
 *  [L4D2] 客串隔离（Cameo Isolation）
 * ============================================================================
 *
 * 作者      ：DeepSeek | Easy
 * 版本      ：1.0.3
 * 依赖      ：dhooks；left4dhooks（读取地图原始世代；缺少时客串隔离不会启用）
 *
 * ----------------------------------------------------------------------------
 *  为什么需要这个插件
 * ----------------------------------------------------------------------------
 *  L4D2 的 The Passing 客串系统会生成 Bill / Zoey / Louis / Francis，
 *  并把这些"守卫者"角色摆到剧情站位上做定格演出。
 *
 *  当服务器把这些角色开放给生还者玩家扮演时，客串系统会用
 *  "GetPlayerByCharacter()" 找到正在扮演该角色的**生还者**，把他当成
 *  演出对象：传送、禁止操作、甚至定格成剧情姿势。
 *
 *  本插件把"演出用实体"与"生还者阵营"隔离开：
 *    · 生还者（队伍 2，含 Bot）→ 不受客串演出影响
 *    · 守卫者 / 客串 Bot（队伍 4）→ 演出完整保留
 *
 * ----------------------------------------------------------------------------
 *  工作机制（按拦截点）
 * ----------------------------------------------------------------------------
 *  ① 客串出生   CL4D1SurvivorSpawn::InputSpawnSurvivor
 *       AddSurvivorBot(ch)                     生成守卫者角色（队伍 4）
 *       GetPlayerByCharacter(ch) → Teleport    若角色被生还者占用，会把人传走
 *       → 执行期间让 GetPlayerByCharacter 只返回队伍 4 守卫者，并拦截对
 *         生还者的 Teleport（不阻止 Bot 生成）
 *
 *  ② 摆位咽喉   CTerrorPlayer::SetPlayerPositionEntity
 *       Teleport(站位坐标) / EnableControl(false) / flags |= 0x77B
 *       → 站位是客串站位且目标是生还者阵营时，跳过整个函数
 *
 *  ③ 站位输入   CTerrorPlayer::InputTeleportToSurvivorPosition
 *       SetPlayerPositionEntity(站位)          见 ②
 *       SetCustomSequence(站位动画)             定格 pose
 *       → 生还者阵营跳过整个输入，并把同一输入补发给同角色守卫者；守卫者放行
 *
 *  ④ 解除站位   CTerrorPlayer::InputReleaseFromSurvivorPosition
 *       → 生还者阵营跳过输入，并补发同角色守卫者的解除输入
 *
 *  ⑤ 清理输入   CBaseEntity::InputKill
 *       → 队伍 2 生还者先被命中时拦下，并同帧踢掉同角色守卫者
 *
 *  ⑥ 无名站位   info_survivor_position
 *       → 清理没有 targetname / SurvivorName 的站位，保留有名字的站位
 *
 *  两个判定均与**时间**无关，因此客串的后续传送（例如按下电梯后再次
 *  指名传送）同样会被拦，不会因超时而漏网。
 *
 * ----------------------------------------------------------------------------
 *  两个判定条件
 * ----------------------------------------------------------------------------
 *  1. 地图级：地图原始世代是否为 L4D2（mission survivor_set=2）
 *       是 → 启用客串隔离（c6m1 / c6m3 / lotrm3 …）
 *       否 → 全部放行（例如 L4D1 地图使用 L4D1 角色选择器）
 *
 *  2. 站位级：站位实体 targetname 是否含 zoey / louis / francis / bill
 *       是 → 客串站位（zoey_start / louis_station / francis_outro …）
 *       否 → 普通剧情站位 → 放行
 *
 * ----------------------------------------------------------------------------
 *  CVar
 * ----------------------------------------------------------------------------
 *  l4d2_cameo_enable                  0/1   总开关（默认 1）
 *  l4d2_cameo_debug                   0/1   调试日志开关（默认 0）
 *  l4d2_cameo_clean_unnamed_positions 0/1   清理无名 info_survivor_position（默认 1）
 *
 * ----------------------------------------------------------------------------
 *  开发笔记（实现时踩过的坑，改动前请先读）
 * ----------------------------------------------------------------------------
 *  1) !zoey / !louis / !francis / !bill 不是 targetname
 *       CGlobalEntityList::FindEntityProcedural 会走
 *       GetCharacterFromName → CTerrorPlayer::GetPlayerByCharacter，
 *       返回"当前扮演该角色的玩家/Bot"。清 targetname 不会有效果。
 *
 *  2) CBaseEntity::Teleport 的 origin 参数可能不是合法指针
 *       用 DHookParam.GetVector 解引用会直接崩服。
 *       → 本插件的 Teleport 回调不读取任何参数。
 *
 *  3) CDirector 不是实体（是全局单例）
 *       若要挂钩 CDirector 系列函数必须用 ThisPointer_Address；
 *       用 ThisPointer_CBaseEntity 会把它当实体取索引 → 崩溃。
 *       → 本插件不挂钩任何 CDirector 函数。
 *
 *  4) DHookAddParam 必须在 DHookEnableDetour 之前调用
 *       顺序反了会报 "Invalid param number 1 max params is 0"。
 *
 *  5) SetPlayerPositionEntity(player, NULL) 是合法调用（解除站位）
 *       读取参数前必须用 DHookIsNullParam 判空。
 *
 *  6) 不要在"站位实体"层面取消 pose
 *       该层拿不到受害者阵营，会把守卫者（队伍 4）的 pose 一并取消。
 *       必须在"玩家实体"层面拦截。
 *
 *  7) Windows 的 InputReleaseFromSurvivorPosition 有一个 inputdata_t& 参数
 *       按 0 个参数注册会让 DHooks 找不到返回地址。
 *
 *  8) 使用引擎完整的 ReleaseFromSurvivorPosition 输入
 *       它会同时执行 SetPlayerPositionEntity(NULL) 与 CancelCustomSequence()；
 *       只调用 SetPlayerPositionEntity 会让守卫者停在定格姿势。
 *
 *  9) InputKill 也会被 RemoveEntity 用于非客户端实体
 *       调用 IsClientInGame() 前必须先检查 1 <= entity <= MaxClients。
 *
 * ----------------------------------------------------------------------------
 *  兼容性
 * ----------------------------------------------------------------------------
 *  本插件用到的签名以 2243 服务端版本为准；gamedata 只依赖符号。
 *  inputdata_t 的字段偏移（+8 / +24）按 2243 实现，跨版本需重新验证。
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
#define TEAM_GUARDIAN 4

ConVar g_cEnable;
ConVar g_cDebug;
ConVar g_cCleanPositions;

Handle g_hDH_SpawnSurvivor;        // ① 客串出生
Handle g_hDH_Teleport;             // ② 出生内部的坐标写入
Handle g_hDH_SetPositionEntity;    // ③ 摆位咽喉
Handle g_hDH_InputTeleport;        // ④ 站位输入
Handle g_hDH_InputRelease;         // ⑤ 解除站位输入
Handle g_hDH_GetPlayerByCharacter;  // 角色 → 实体判据
Handle g_hDH_InputKill;             // ⑥ 清理输入（生还者挡住时补守卫者）

bool   g_bInCameoSpawn;    // 正在执行 InputSpawnSurvivor
bool   g_bCameoMap;        // 本地图原始世代是否为 L4D2

// 无名 info_survivor_position 清理：
// 这些位置没有 targetname / SurvivorName，常用于普通生还者出生；
// 客串地图把大量无名位置散落在地图各处时，L4D1 额外生还者会被生成到这些位置。

// InputSpawnSurvivor 期间只让 GetPlayerByCharacter 看到守卫者（队伍 4）。
bool   g_bFilterGetPlayerByCharacter;
public Plugin myinfo =
{
    name        = "[L4D2] Cameo Isolation",
    author      = "DeepSeek | Easy",
    description = "阻止 L4D1 守卫者（客串）演出实体对生还者阵营生效，同时保留守卫者自身的演出",
    version     = PLUGIN_VERSION,
    url         = ""
};

// ============================================================================
// 生命周期
// ============================================================================
public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int errMax)
{
    MarkNativeAsOptional("L4D2_GetSurvivorSetMap");
    return APLRes_Success;
}

/**
 * 地图原始世代：1=L4D1，2=L4D2，0=无法读取。
 * 不使用 L4D2_SurvivorSet_GetEffective()，因为服务器可能强制把 L4D1 图的
 * 索引池改成二代；这里只判断地图本身属于哪一代。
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
                             "=== 总开关（0：关闭 | 1：开启） === ", FCVAR_NOTIFY, true, 0.0, true, 1.0);

    g_cDebug  = CreateConVar("l4d2_cameo_debug", "0",
                             "=== 调试日志（0：关闭 | 1：开启） === ", FCVAR_NOTIFY, true, 0.0, true, 1.0);

    g_cCleanPositions = CreateConVar("l4d2_cameo_clean_unnamed_positions", "1",
                                     "=== 清理无名的 info_survivor_position（0：关闭 | 1：开启） === ",
                                     FCVAR_NOTIFY, true, 0.0, true, 1.0);

    AutoExecConfig(true, "l4d2_cameo_isolation");

    GameData hGd = new GameData("l4d2_cameo_isolation");
    if (hGd == null)
    {
        LogError("%s gamedata 加载失败", LOG_TAG);
        return;
    }

    g_hDH_SpawnSurvivor = MakeHook(hGd, "CL4D1SurvivorSpawn::InputSpawnSurvivor",
                                   Hook_SpawnSurvivor, false, 1);
    if (g_hDH_SpawnSurvivor != null
        && !DHookEnableDetour(g_hDH_SpawnSurvivor, true, Hook_SpawnSurvivorPost))
    {
        LogError("%s 启用 Post 失败：InputSpawnSurvivor", LOG_TAG);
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

    // 插件在地图运行中手动加载时，OnMapStart 已经过去，补一次扫描。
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

    // 实体全部生成后再检测
    RequestFrame(Frame_DetectCameoMap);

    // 客串地图的无名 info_survivor_position 会在开局/中途导致
    // 额外生还者生成到地图各处；等实体初始化完成后清理。
    if (CleanupEnabled())
        CreateTimer(0.2, Timer_CleanUnnamedPositions, _, TIMER_FLAG_NO_MAPCHANGE);
}

/**
 * 游戏中途由 point_template / 其它实体创建站位时，SpawnPost 后立即检查。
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
 * 只清理没有 targetname / SurvivorName 的 info_survivor_position。
 * 有名字的起点、客串站位、救援/生存/清道夫站位全部保留。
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
        PrintToServer("%s 清理无名站位 ent=%d origin=%.1f %.1f %.1f",
                      LOG_TAG, entity, origin[0], origin[1], origin[2]);
    }

    AcceptEntityInput(entity, "Kill");
}

/**
 * 检测本地图是否启用客串隔离
 *
 * 只判断地图自身原始世代：L4D2_GetSurvivorSetMap() 返回 2 时启用；
 * 其它值或原生不可用时不干预（例如 L4D1 地图使用 L4D1 角色选择器）。
 */
public void Frame_DetectCameoMap()
{
    int mapSet = GetMapSurvivorSet();
    g_bCameoMap = (mapSet == 2);

    if (g_cDebug.BoolValue)
        PrintToServer("%s 地图世代=%s：%s", LOG_TAG,
                      mapSet == 1 ? "L4D1" : (mapSet == 2 ? "L4D2" : "未知"),
                      g_bCameoMap ? "启用客串隔离" : "非 L4D2 地图，全部放行");
}

/**
 * 创建并启用 detour
 *
 * @param hasEntityParam true = 目标函数有 1 个 CBaseEntity 参数（站位实体）
 * @param intParams      追加声明的普通 int / 指针参数数量
 * @param objectPtrParam true = 追加一个 inputdata_t& 的 ObjectPtr 参数
 * @param optional       true = 签名缺失时不按错误记录
 *
 * 本插件的回调都不读取 vector 指针，避免无效指针导致崩溃；
 * 因此 vector 参数按普通 int 声明，只有实际要读取的 inputdata_t& 才用 ObjectPtr。
 */
Handle MakeHook(GameData hGd, const char[] sigName, DHookCallback cb, bool hasEntityParam, int intParams = 0, bool objectPtrParam = false, bool optional = false)
{
    Handle h = DHookCreateDetour(Address_Null, CallConv_THISCALL, ReturnType_Void,
                                 ThisPointer_CBaseEntity);
    if (h == null || !DHookSetFromConf(h, hGd, SDKConf_Signature, sigName))
    {
        if (!optional)
            LogError("%s 找不到签名：%s", LOG_TAG, sigName);
        else if (g_cDebug.BoolValue)
            PrintToServer("%s 可选签名缺失：%s", LOG_TAG, sigName);

        return null;
    }

    // ★ 必须在 EnableDetour 之前登记参数；
    //   参数数量必须与原函数一致，否则 DHooks 无法定位返回地址。
    if (hasEntityParam)
        DHookAddParam(h, HookParamType_CBaseEntity);
    if (objectPtrParam)
        DHookAddParam(h, HookParamType_ObjectPtr);
    for (int i = 0; i < intParams; i++)
        DHookAddParam(h, HookParamType_Int);

    if (!DHookEnableDetour(h, false, cb))
    {
        LogError("%s 启用失败：%s", LOG_TAG, sigName);
        return null;
    }

    if (g_cDebug.BoolValue)
        PrintToServer("%s 已挂钩 %s", LOG_TAG, sigName);

    return h;
}

// ============================================================================
// ① 客串出生：打瞬时标记（不拦截 → 守卫者角色照常生成，演出保留）
// ============================================================================
/**
 * 静态 cdecl、返回 int 的 detour（GetPlayerByCharacter）。
 * 与 MakeHook 的 thiscall/void 分开，避免参数/返回类型不匹配。
 */
Handle MakeReturnHook(GameData hGd, const char[] sigName, DHookCallback cb)
{
    Handle h = DHookCreateDetour(Address_Null, CallConv_CDECL, ReturnType_Int,
                                 ThisPointer_Ignore);
    if (h == null || !DHookSetFromConf(h, hGd, SDKConf_Signature, sigName))
    {
        LogError("%s 找不到签名：%s", LOG_TAG, sigName);
        return null;
    }

    DHookAddParam(h, HookParamType_Int);

    if (!DHookEnableDetour(h, false, cb))
    {
        LogError("%s 启用失败：%s", LOG_TAG, sigName);
        return null;
    }

    return h;
}

/**
 * InputSpawnSurvivor 执行期间，GetPlayerByCharacter 只返回队伍 4 的守卫者。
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
        PrintToServer("%s GetPlayerByCharacter(%d) → idx=%d addr=%x",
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
        PrintToServer("%s 客串出生开始（ent=%d，过滤 GetPlayerByCharacter）", LOG_TAG, pThis);

    return MRES_Ignored;
}

public MRESReturn Hook_SpawnSurvivorPost(int pThis, DHookParam hParams)
{
    g_bFilterGetPlayerByCharacter = false;
    g_bInCameoSpawn = false;
    return MRES_Ignored;
}

// ============================================================================
// ② 出生内部的坐标写入：只拦"瞬时标记内 + 生还者阵营"
//
//    客串出生会执行 Teleport(正在扮演该角色的实体, 出生点)。
//    该函数是所有传送的共同出口（插件 TeleportEntity 也走这里），
//    所以只在瞬时标记内拦截，标记外一律放行。
// ============================================================================
public MRESReturn Hook_Teleport(int pThis, DHookParam hParams)
{
    if (!g_cEnable.BoolValue || !g_bInCameoSpawn || !IsSurvivorClient(pThis))
        return MRES_Ignored;

    if (g_cDebug.BoolValue)
        PrintToServer("%s 拦截客串出生传送：%s=%d",
                      LOG_TAG, IsFakeClient(pThis) ? "bot" : "玩家", pThis);

    return MRES_Supercede;
}

// ============================================================================
// ③ 摆位咽喉：只拦"客串站位 + 生还者阵营"
//
//    拦截效果：不传送、不禁操作、不加无敌标志。
// ============================================================================
public MRESReturn Hook_SetPositionEntity(int pThis, DHookParam hParams)
{
    if (!g_cEnable.BoolValue || !g_bCameoMap || !IsSurvivorClient(pThis) || hParams == null)
        return MRES_Ignored;

    // 引擎会用 NULL 解除站位，必须放行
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
        PrintToServer("%s 拦截客串摆位：%s=%d 站位=%s",
                      LOG_TAG, IsFakeClient(pThis) ? "bot" : "玩家", pThis, name);

    return MRES_Supercede;
}

// ============================================================================
// ④ 站位输入：只对生还者阵营拦截（同时避免传送与定格 pose）
//
//    this 是玩家实体，因此能按阵营区分；守卫者（队伍 4）走这里时会被放行，
//    其传送与 pose 均保留。若改在站位实体层取消 pose，会误杀守卫者。
// ============================================================================
public MRESReturn Hook_InputTeleport(int pThis, DHookParam hParams)
{
    if (!g_cEnable.BoolValue || !g_bCameoMap || !IsSurvivorClient(pThis))
        return MRES_Ignored;

    char station[128];
    bool haveStation = GetInputStation(hParams, station, sizeof(station));

    if (g_cDebug.BoolValue)
        PrintToServer("%s 拦截站位输入：%s=%d 站位=%s",
                      LOG_TAG, IsFakeClient(pThis) ? "bot" : "玩家", pThis,
                      haveStation ? station : "(读取失败)");

    // 地图的 !角色 输入只会命中“先被 GetPlayerByCharacter 找到”的生还者。
    // 拦住生还者后，把同角色的守卫者补一次同样的输入，让 4 号阵营继续演出。
    if (haveStation && IsCameoStation(station))
        ReplayCameoToGuardians(pThis, station, false);

    return MRES_Supercede;
}

/**
 * ⑥ 引擎 CBaseEntity::InputKill 清理。
 *
 * 地图清 L4D1 客串守卫者时只发一次 Kill。
 * 如果同角色队伍 2 生还者先被命中，原版清理就停在生还者身上。
 * 这里在 InputKill 阶段拦下队伍 2 目标，并同一帧补清同角色守卫者。
 */
public MRESReturn Hook_InputKill(int pThis, DHookParam hParams)
{
    if (!g_cEnable.BoolValue || !g_bCameoMap)
        return MRES_Ignored;

    // InputKill 也可能被 RemoveEntity 用在武器/实体上，
    // 这些实体的 index 可能远大于 MaxClients，必须先做范围检查。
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
        // 同一帧直接踢守卫者，不延迟到下一帧/下一回合。
        KickClient(guardian, "CBaseEntity::InputKill()");

        if (g_cDebug.BoolValue)
            PrintToServer("%s 拦截 InputKill：%N，补清守卫者 %N (char=%d)",
                          LOG_TAG, pThis, guardian, charType);
    }
    else if (g_cDebug.BoolValue)
    {
        PrintToServer("%s 拦截 InputKill：%N (char=%d，无同角色守卫者)",
                      LOG_TAG, pThis, charType);
    }

    return MRES_Supercede;
}

// ============================================================================
// ⑤ 解除站位输入：只对生还者阵营拦截，并补发同角色守卫者
// ============================================================================
public MRESReturn Hook_InputRelease(int pThis, DHookParam hParams)
{
    if (!g_cEnable.BoolValue || !g_bCameoMap || !IsSurvivorClient(pThis))
        return MRES_Ignored;

    if (g_cDebug.BoolValue)
        PrintToServer("%s 拦截解除站位输入：%s=%d",
                      LOG_TAG, IsFakeClient(pThis) ? "bot" : "玩家", pThis);

    ReplayCameoToGuardians(pThis, "", true);
    return MRES_Supercede;
}

/**
 * 从 inputdata_t 读取 TeleportToSurvivorPosition 的字符串参数（站位名）。
 *
 * 2243 Linux 反编译：
 *   if (*(int *)(inputdata + 24) == 2 && *(void **)(inputdata + 8))
 *       name = *(char **)(inputdata + 8);
 *
 * 参数是 inputdata_t&，DHooks 以 ObjectPtr 传递，所以用
 * DHookGetParamObjectPtrVar 读取结构体偏移，避免解引用错误指针。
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
 * 给与生还者相同角色的守卫者补一次演出输入。
 *
 * team 4 的客串 Bot 与 team 2 生还者使用同一个 m_survivorCharacter；
 * 优先按角色索引匹配；没有角色属性或角色索引不匹配时，退回模型路径比较。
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

        // 不要在 DHooks detour 内部直接调用 AcceptEntityInput：
        // 这会重入引擎的 I/O 队列，可能让 DHooks 在返回地址校验时崩溃。
        // 延后一帧，在原函数返回后再补发给守卫者。
        DataPack dp = new DataPack();
        dp.WriteCell(i);
        dp.WriteCell(release ? 1 : 0);
        dp.WriteString(station);
        CreateTimer(0.0, Timer_ReplayGuardian, dp, TIMER_DATA_HNDL_CLOSE);
    }
}

/**
 * 延后一帧补发守卫者输入。
 * 绝不能在 DHooks 的 Pre detour 中直接 AcceptEntityInput：
 * 引擎会同步处理输入并再次进入 detour，导致 DHooks 无法定位原函数返回地址。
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
        // 引擎的 InputReleaseFromSurvivorPosition 会做两件事：
        //   1. SetPlayerPositionEntity(NULL) 解除站位锁
        //   2. CTerrorPlayerAnimState::CancelCustomSequence() 取消定格动画
        // 直接走引擎输入，避免只解一半。
        AcceptEntityInput(guardian, "ReleaseFromSurvivorPosition", 0, 0);

        if (g_cDebug.BoolValue)
            PrintToServer("%s 补发解除站位：guardian=%d", LOG_TAG, guardian);
    }
    else if (station[0] != '\0')
    {
        SetVariantString(station);
        AcceptEntityInput(guardian, "TeleportToSurvivorPosition", 0, 0);
        if (g_cDebug.BoolValue)
            PrintToServer("%s 补发站位输入：guardian=%d 站位=%s", LOG_TAG, guardian, station);
    }

    return Plugin_Stop;
}

// ============================================================================
// 工具
// ============================================================================

/**
 * 是否为生还者阵营的客户端实体（真人或 Bot）
 *
 * 守卫者角色属于队伍 4，因此不会被本插件影响。
 */
bool IsSurvivorClient(int ent)
{
    return (ent >= 1 && ent <= MaxClients
            && IsClientInGame(ent) && GetClientTeam(ent) == TEAM_SURVIVOR);
}

/**
 * 是否为 L4D1 客串站位
 *
 * 官方地图：zoey_start / louis_start / francis_start / *_station / *_outro
 * 第三方地图：站位名不含角色名（如 *fall）时返回 false，其剧情传送不受影响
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
