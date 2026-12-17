/**
 * ============================================================================
 *  [L4D2] 生还者槽位镜像（Survivor Slot Mirror）
 * ============================================================================
 *
 * 作者      ：DeepSeek | Easy
 * 版本      ：1.0.0
 * 依赖      ：dhooks、sdktools、left4dhooks（可选；用于读取地图原始世代，缺失时本插件不启用）
 *
 * ----------------------------------------------------------------------------
 *  解决什么问题
 * ----------------------------------------------------------------------------
 *  很多第三方「一代地图」按**角色选择器**搬运整队生还者，例如：
 *
 *      point_viewcontrol_multiplayer fallcam1
 *          OnUser1  !bill     | TeleportToSurvivorPosition | billfall
 *          OnUser1  !zoey     | TeleportToSurvivorPosition | zoeyfall
 *          OnUser1  !louis    | TeleportToSurvivorPosition | louisfall
 *          OnUser1  !francis  | TeleportToSurvivorPosition | francisfall
 *
 *  这些 `!名字` 的解析链路（IDA 反编译）是：
 *      CGlobalEntityList::FindEntityProcedural
 *        → GetCharacterFromName("bill")      = 角色 4
 *        → CTerrorPlayer::GetPlayerByCharacter(4)
 *
 *  角色枚举（GetCharacterFromName 实测）：
 *      Nick=0  Rochelle=1  Coach=2  Ellis=3
 *      Bill=4  Zoey=5      Francis=6 Louis=7
 *
 *  ★ 于是：当地图只写 4~7 的选择器时，**角色 0~3 的生还者永远不会被传送**，
 *    他们会留在原地，进不了终点区域（info_changelevel）→ 卡关。
 *
 * ----------------------------------------------------------------------------
 *  本插件的做法（槽位镜像）
 * ----------------------------------------------------------------------------
 *  监听「某个生还者被 TeleportToSurvivorPosition 传送」这件事（Post），然后：
 *
 *    1) 用**落点**反查最近的 info_survivor_position，得到地图原本使用的站位名；
 *    2) 按 0↔4 / 1↔5 / 2↔6 / 3↔7 的对位关系，把**另一个槽位**的生还者
 *       用**同一条输入**（同一个站位）也传送一次，姿势/锁定与原生完全一致；
 *    3) 若对位槽位不存在（例如队伍是 Bill+Zoey+Ellis+Coach 混搭），则在
 *       **这一批传送结束后**（0.75 秒无新传送），把本批未被传送的生还者
 *       统一补传到最后一个站位。
 *
 *  ★ 关于站位名：实测 DHooks 取到的 inputdata 参数不可用，因此改为
 *    "落点 → 最近站位反查"。站位间距 10~90 单位，匹配半径 128 足够。
 *
 *  ★ 只在地图原始世代为 L4D1 时启用（mission survivor_set=1）。
 *      不使用实体检测，避免地图中途才生成客串实体导致启用状态被漏判。
 *
 * ----------------------------------------------------------------------------
 *  CVar
 * ----------------------------------------------------------------------------
 *  l4d2_slotmirror_enable   0/1  总开关（默认 1）
 *  l4d2_slotmirror_debug    0/1  调试日志（默认 0）
 *
 * ----------------------------------------------------------------------------
 *  兼容性
 * ----------------------------------------------------------------------------
 *  gamedata 使用 2 个符号（InputTeleportToSurvivorPosition / GetPlayerByCharacter），Windows 签名基于 2243。
 * ============================================================================
 */

#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <dhooks>
#include <sdktools>
#include <left4dhooks>

#define PLUGIN_VERSION  "1.0.0"

#define LOG_TAG         "[SlotMirror]"
#define TEAM_SURVIVOR   2

#define BATCH_IDLE_TIME 0.75     // 一批传送的判定窗口
#define PENDING_MAX     16       // 待执行镜像的最大数量
#define STATION_RADIUS  128.0    // 落点 → 站位 的匹配半径

ConVar g_cEnable;
ConVar g_cDebug;

Handle g_hDH_InputTeleport;
Handle g_hDH_GetPlayerByChar;

bool   g_bActiveMap;    // 本地图是否启用本插件
bool   g_bFiring;       // 正在由本插件触发输入（防递归）

bool   g_bBatchActive;
float  g_fBatchEnd;
char   g_sBatchStation[64];
bool   g_bHasBatchStation;
float  g_vBatchOrigin[3];
bool   g_bMoved[MAXPLAYERS + 1];

// 待执行的镜像传送：必须延后到下一帧，
// 否则会在被挂钩函数的 Post 回调里再次进入同一函数（嵌套 detour → DHooks 崩溃）
int    g_iPendingClient[PENDING_MAX];
char   g_sPendingStation[PENDING_MAX][64];
int    g_iPendingCount;
bool   g_bPendingScheduled;

public Plugin myinfo =
{
    name        = "[L4D2] Survivor Slot Mirror",
    author      = "DeepSeek | Easy",
    description = "让按 L4D1 角色选择器搬运整队的地图也能把 L4D2 角色生还者一起传送到终点",
    version     = PLUGIN_VERSION,
    url         = ""
};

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
    g_cEnable = CreateConVar("l4d2_slotmirror_enable", "1",
                             "=== 总开关（0：关闭 | 1：开启） === ", FCVAR_NOTIFY, true, 0.0, true, 1.0);

    g_cDebug  = CreateConVar("l4d2_slotmirror_debug", "0",
                             "=== 调试日志（0：关闭 | 1：开启） === ", FCVAR_NOTIFY, true, 0.0, true, 1.0);

    AutoExecConfig(true, "l4d2_survivor_slot_mirror");

    GameData hGd = new GameData("l4d2_survivor_slot_mirror");
    if (hGd == null)
    {
        LogError("%s gamedata 加载失败", LOG_TAG);
        return;
    }

    g_hDH_InputTeleport = DHookCreateDetour(Address_Null, CallConv_THISCALL,
                                            ReturnType_Void, ThisPointer_CBaseEntity);
    if (g_hDH_InputTeleport == null
        || !DHookSetFromConf(g_hDH_InputTeleport, hGd, SDKConf_Signature,
                             "CTerrorPlayer::InputTeleportToSurvivorPosition"))
    {
        LogError("%s 找不到签名：CTerrorPlayer::InputTeleportToSurvivorPosition", LOG_TAG);
        delete hGd;
        return;
    }

    // InputTeleportToSurvivorPosition(inputdata_t&) 有 1 个指针参数。
    // 不登记参数会让 DHooks 无法定位原函数返回地址。
    DHookAddParam(g_hDH_InputTeleport, HookParamType_Int);

    if (!DHookEnableDetour(g_hDH_InputTeleport, true, Hook_InputTeleportPost))
        LogError("%s 启用 Post 失败", LOG_TAG);
    else if (g_cDebug.BoolValue)
        PrintToServer("%s 已挂钩 TeleportToSurvivorPosition", LOG_TAG);

    // ★ 地图的 !bill / !zoey / !louis / !francis 最终走这里：
    //   FindEntityProcedural → GetPlayerByCharacter(4..7)
    //   场上没有对应 L4D1 角色时返回 NULL，输入不会执行 → 本插件收不到 Teleport。
    //   这里在"确实没有该 L4D1 角色"时，把它重映射到对位 L4D2 角色（4→0 / 5→1 / 6→2 / 7→3）。
    g_hDH_GetPlayerByChar = DHookCreateFromConf(hGd, "CTerrorPlayer::GetPlayerByCharacter");
    if (g_hDH_GetPlayerByChar == null)
    {
        LogError("%s 找不到签名：CTerrorPlayer::GetPlayerByCharacter", LOG_TAG);
    }
    else if (!DHookEnableDetour(g_hDH_GetPlayerByChar, false, Hook_GetPlayerByCharacter_Pre))
    {
        LogError("%s 启用 GetPlayerByCharacter Pre 失败", LOG_TAG);
        g_hDH_GetPlayerByChar = null;
    }
    else if (g_cDebug.BoolValue)
    {
        PrintToServer("%s 已挂钩 GetPlayerByCharacter（L4D1→L4D2 槽位重映射）", LOG_TAG);
    }

    delete hGd;

    CreateTimer(0.25, Timer_BatchCheck, _, TIMER_REPEAT);
}

public void OnPluginEnd()
{
    if (g_hDH_InputTeleport != null)
        DHookDisableDetour(g_hDH_InputTeleport, true, Hook_InputTeleportPost);

    if (g_hDH_GetPlayerByChar != null)
        DHookDisableDetour(g_hDH_GetPlayerByChar, false, Hook_GetPlayerByCharacter_Pre);
}

public void OnMapStart()
{
    ResetBatch();

    g_bActiveMap = false;
    RequestFrame(Frame_DetectMap);
}

/**
 * 判定本地图是否适合本插件
 *
 * 仅在地图原始世代为 L4D1（mission survivor_set=1）时启用；
 * 不检测实体，避免客串实体中途生成导致启用状态被漏判。
 */
public void Frame_DetectMap()
{
    int mapSet = GetMapSurvivorSet();
    g_bActiveMap = (mapSet == 1);

    if (g_cDebug.BoolValue)
        PrintToServer("%s 地图世代=%s：%s", LOG_TAG,
                      mapSet == 1 ? "L4D1" : (mapSet == 2 ? "L4D2" : "未知"),
                      g_bActiveMap ? "启用槽位镜像" : "非 L4D1 地图，不介入");
}

// ============================================================================
// 输入 Post：反查站位 → 记录批次 → 镜像对位生还者
// ============================================================================
public MRESReturn Hook_InputTeleportPost(int pThis, DHookParam hParams)
{
    if (!IsActive() || g_bFiring || !IsSurvivorClient(pThis))
        return MRES_Ignored;

    float origin[3];
    GetClientAbsOrigin(pThis, origin);

    char station[64];
    bool hasStation = FindStationNear(origin, STATION_RADIUS, station, sizeof(station));

    if (g_cDebug.BoolValue)
        PrintToServer("%s 传送：%s=%d 落点站位=%s",
                      LOG_TAG, IsFakeClient(pThis) ? "bot" : "玩家", pThis,
                      hasStation ? station : "(未匹配到站位)");

    TrackBatch(pThis, origin, hasStation, station);

    int mate = FindSlotMate(pThis);
    if (mate > 0)
        FireTeleport(mate, hasStation, station, origin);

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
 * 找出与指定玩家"对位"的另一名生还者
 *
 * 角色枚举：Nick=0 Rochelle=1 Coach=2 Ellis=3 / Bill=4 Zoey=5 Francis=6 Louis=7
 * 对位关系：0↔4、1↔5、2↔6、3↔7
 */
int FindSlotMate(int client)
{
    int ch = GetEntProp(client, Prop_Send, "m_survivorCharacter");

    int target;
    if (ch >= 4 && ch <= 7)
        target = ch - 4;
    else if (ch >= 0 && ch <= 3)
        target = ch + 4;
    else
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
 * 用地图的同一条输入传送目标玩家（姿势/锁定与原生一致）
 */
void FireTeleport(int client, bool hasStation, const char[] station, const float origin[3])
{
    // ★ 不在这里无条件标记"已处理"：只有在**确实传送/确实入队**之后才标记，
    //   否则队列满时会被误标成已处理，导致批次兜底不再补传该玩家。

    if (!hasStation || station[0] == '\0')
    {
        // 没有站位名时直接传送落点（TeleportEntity 不会重入被挂钩的函数）
        TeleportEntity(client, origin, NULL_VECTOR, NULL_VECTOR);
        g_bMoved[client] = true;

        if (g_cDebug.BoolValue)
            PrintToServer("%s 镜像传送：%s=%d → (同位置)",
                          LOG_TAG, IsFakeClient(client) ? "bot" : "玩家", client);
        return;
    }

    if (g_iPendingCount >= PENDING_MAX)
    {
        // 队列已满：本次不入队、也不标记已处理，交由批次兜底再补一次
        if (g_cDebug.BoolValue)
            PrintToServer("%s 镜像队列已满，跳过本次：%s=%d",
                          LOG_TAG, IsFakeClient(client) ? "bot" : "玩家", client);
        return;
    }

    g_iPendingClient[g_iPendingCount] = client;
    strcopy(g_sPendingStation[g_iPendingCount], 64, station);
    g_iPendingCount++;
    g_bMoved[client] = true;

    if (g_cDebug.BoolValue)
        PrintToServer("%s 镜像排队：%s=%d → %s",
                      LOG_TAG, IsFakeClient(client) ? "bot" : "玩家", client, station);

    if (!g_bPendingScheduled)
    {
        g_bPendingScheduled = true;
        RequestFrame(Frame_FlushMirror);
    }
}

/**
 * 下一帧统一执行镜像传送
 *
 * ★ 关键：必须在被挂钩函数**返回之后**再调用同一条输入，
 *   否则会形成嵌套 detour（实测 DHooks 报
 *   "Failed to find return address of original function" 并崩溃）。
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
            PrintToServer("%s 镜像执行：%s=%d → %s",
                          LOG_TAG, IsFakeClient(client) ? "bot" : "玩家", client, g_sPendingStation[i]);
    }

    g_bFiring       = false;
    g_iPendingCount = 0;
}

// ============================================================================
// 批次结束：补位本批没被传送到的生还者
// ============================================================================
public Action Timer_BatchCheck(Handle timer)
{
    if (!g_bBatchActive || !IsActive())
        return Plugin_Continue;

    if (GetGameTime() < g_fBatchEnd)
        return Plugin_Continue;

    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsSurvivorClient(i) || g_bMoved[i] || !IsPlayerAlive(i))
            continue;

        FireTeleport(i, g_bHasBatchStation, g_sBatchStation, g_vBatchOrigin);
    }

    if (g_cDebug.BoolValue)
        PrintToServer("%s 批次结束（%s）", LOG_TAG,
                      g_bHasBatchStation ? g_sBatchStation : "同位置");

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
// 工具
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
 * 查找距离指定坐标最近的 info_survivor_position，并取出它的 targetname
 *
 * 用于从"落点"反推地图原本使用的站位名（替代不可用的 inputdata 解析）。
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
//  GetPlayerByCharacter：L4D1 角色不存在时，把 !bill 等重映射到对位 L4D2 角色
// ============================================================================
public MRESReturn Hook_GetPlayerByCharacter_Pre(Handle hReturn, Handle hParams)
{
    if (!IsActive())
        return MRES_Ignored;

    int requested = DHookGetParam(hParams, 1);
    if (requested < 4 || requested > 7)
        return MRES_Ignored;

    // 场上确实有该 L4D1 角色：交给引擎
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsSurvivorClient(i)
            && GetEntProp(i, Prop_Send, "m_survivorCharacter") == requested)
            return MRES_Ignored;
    }

    int counterpart = requested - 4;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsSurvivorClient(i)
            && GetEntProp(i, Prop_Send, "m_survivorCharacter") == counterpart)
        {
            DHookSetParam(hParams, 1, counterpart);

            if (g_cDebug.BoolValue)
                PrintToServer("%s 角色重映射：!%d → !%d（%s=%d）",
                              LOG_TAG, requested, counterpart,
                              IsFakeClient(i) ? "bot" : "玩家", i);

            return MRES_ChangedHandled;
        }
    }

    return MRES_Ignored;
}
