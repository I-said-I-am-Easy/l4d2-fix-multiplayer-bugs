/**
 * ============================================================================
 *  [L4D2] 整理场上的生还者角色
 * ============================================================================
 *
 * 作者：DeepSeek
 *
 * 由 All_round_survivor_identity_select 中提取出来的单一功能插件。
 * 提供：
 *   命令 sm_setleast （管理员）—— 把所有生还者重新分配为"当前重复次数最少"的角色
 *
 * 软依赖 l4d2_survivor_set_manager：
 *   · 检测到 Identity_of_l4d2_in_l4d1_map 时，额外注册
 *       l4d2_survivor_identity_setleast_l4d1_home
 *     用于"一代图角色池被改成二代时，优先让一代角色出场"。
 *   · 未检测到该 cvar（manager 未装载）时，保持原有分配规则。
 *
 * 环境规则（与旧版一致）：
 *   环境1 二代地图                        → 索引按 0,1,2,3,4,5,6,7 优先（0-7 循环）
 *   环境2 一代地图（角色池未修改）        → 索引按 7,6,5,4,3,2,1,0 优先（四名一代角色循环）
 *   环境3 一代地图（角色池改为二代）      → 索引按 0,1,2,3,4,5,6,7 优先（0-7 循环）
 *
 * 当 manager 存在、开关=1、l4d1_home=1 且地图原本是一代图时：
 *   → 索引优先顺序改为 4,5,6,7,0,1,2,3（一代角色 Bill/Zoey/Francis/Louis 优先出场）
 * ============================================================================
 */

#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>
#include <l4d2_survivor_set>

#define PLUGIN_VERSION "1.0.0"
#define CHAR_COUNT     8

#define NICK           0
#define ROCHELLE       1
#define COACH          2
#define ELLIS          3
#define BILL           4
#define ZOEY           5
#define FRANCIS        6
#define LOUIS          7

static const char g_sSurNames[CHAR_COUNT][] = {
    "Nick", "Rochelle", "Coach", "Ellis",
    "Bill", "Zoey", "Francis", "Louis"
};

static const char g_sSurModels[CHAR_COUNT][] = {
    "models/survivors/survivor_gambler.mdl",
    "models/survivors/survivor_producer.mdl",
    "models/survivors/survivor_coach.mdl",
    "models/survivors/survivor_mechanic.mdl",
    "models/survivors/survivor_namvet.mdl",
    "models/survivors/survivor_teenangst.mdl",
    "models/survivors/survivor_biker.mdl",
    "models/survivors/survivor_manager.mdl"
};

// 当前使用的角色索引优先顺序
int    g_iOrder[CHAR_COUNT]    = { 0, 1, 2, 3, 4, 5, 6, 7 };

// 索引池（mission survivor_set）
Handle g_hSDK_GetMissionInfo   = null;
Handle g_hSDK_KeyValues_GetInt = null;
int    g_iMissionSet           = 2;

// manager 检测
bool   g_bHasManager           = false;
ConVar g_cvPoolEnable          = null;    // Identity_of_l4d2_in_l4d1_map
ConVar g_cvDebug               = null;    // 调试日志开关
ConVar g_cvL4D1Home            = null;    // l4d2_survivor_identity_setleast_l4d1_home

// Bot 改名提示屏蔽
bool   g_bBlockUserMsg         = false;

public Plugin myinfo =
{
    name        = "[L4D2] 整理场上的生还者角色",
    author      = "DeepSeek | Easy",
    description = "整理场上的生还者角色，使重复次数最少",
    version     = PLUGIN_VERSION,
    url         = ""
};

public void OnPluginStart()
{
    g_cvDebug = CreateConVar("l4d2_survivor_identity_setleast_debug", "0",
                             "=== 是否输出调试日志（0：否 | 1：是） === ", FCVAR_NOTIFY, true, 0.0, true, 1.0);

    RegAdminCmd("sm_setleast", Cmd_SetLeast, ADMFLAG_ROOT, "重新将所有生还者角色设置为重复次数最少的");

    LoadGamedata();

    HookUserMessage(GetUserMessageId("SayText2"), umSayText2, true);
}

public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int errMax)
{
    CreateNative("L4D2_SetLeast_Run", Native_RunSetLeast);
    CreateNative("L4D2_SetLeast_IsAvailable", Native_IsAvailable);
    return APLRes_Success;
}

public any Native_RunSetLeast(Handle plugin, int numParams)
{
    ExecuteSetLeast();
    return 0;
}

public any Native_IsAvailable(Handle plugin, int numParams)
{
    return 1;
}

public void OnConfigsExecuted()
{
    // ★ 硬依赖 l4d2_survivor_set_manager：
    //   native 在加载阶段解析，缺失时本插件不会加载；
    //   这里使用一次，同时打印当前索引池便于确认。
    if (g_cvDebug.BoolValue)
    {
        PrintToServer("[SetLeast] l4d2_survivor_set_manager 已就绪（当前索引池=%d）",
                      L4D2_SurvivorSet_GetEffective());
    }

    DetectManager();
    RefreshOrder();
}

public void OnMapStart()
{
    for (int i = 0; i < CHAR_COUNT; i++)
        PrecacheModel(g_sSurModels[i], true);

    ReadMissionSet();
    RefreshOrder();
}

// ============================================================================
//  manager 检测 / 索引池
// ============================================================================
void DetectManager()
{
    g_cvPoolEnable = FindConVar("Identity_of_l4d2_in_l4d1_map");
    g_bHasManager  = (g_cvPoolEnable != null);

    if (!g_bHasManager)
        return;

    g_cvPoolEnable.AddChangeHook(OnOrderCvarChanged);

    if (g_cvL4D1Home == null)
    {
        g_cvL4D1Home = CreateConVar("l4d2_survivor_identity_setleast_l4d1_home", "1",
                                    "=== 是否在L4D1地图的角色池被修改为L4D2时，整理角色时让L4D1角色优先出场？（0：否 | 1：是） === \n=== 需要 l4d2_survivor_set_manager。本项需要慎重设置，建议查看源码的cvar注册处！ === ",
                                    FCVAR_NOTIFY, true, 0.0, true, 1.0);
        // 客户端的地图仍然是L4D1，这会导致索引变成4-7的L4D1角色不会在客户端的Tab栏中显示（因为4-7的索引本来是给dlc1的守卫者阵营使用的，他们被阻止占用客户端的Tab显示）。
        // 并且在L4D1地图，客户端的手臂模型只能是L4D1角色的模型，因为只有服务端改了角色读取，客户端是不知道的，这些都是客户端的限制，服务端插件无法解决。
        // 同时有一些三方地图的脚本会使用角色索引做判据，例如魂斗罗，这张地图会给索引为0-3的玩家分配技能，如果服务器修改了角色读取，本来给L4D1角色的技能就会给到L4D2角色；
        // 因此l4d2_survivor_identity_setleast_l4d1_home这项cvar要慎重！如果你比较在乎演出体验，不希望二代角色在一代地图占据掉一代角色的主场，你可以在官方地图将l4d2_survivor_identity_setleast_l4d1_home设置为1；除此之外的情况，都不建议设置为0！
        g_cvL4D1Home.AddChangeHook(OnOrderCvarChanged);

        AutoExecConfig(true, "l4d2_survivor_identity_setleast");
    }
}

void OnOrderCvarChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
    RefreshOrder();
}

int EffectiveSet()
{
    if (g_bHasManager && g_cvPoolEnable != null && g_cvPoolEnable.BoolValue)
        return 2;

    return (g_iMissionSet == 1) ? 1 : 2;
}

void RefreshOrder()
{
    ReadMissionSet();

    // 一代池被改成二代 + l4d1_home 开启 + 地图原本是一代 → 一代角色优先
    bool home = (g_bHasManager
                 && g_cvPoolEnable != null && g_cvPoolEnable.BoolValue
                 && g_cvL4D1Home != null && g_cvL4D1Home.BoolValue
                 && g_iMissionSet == 1);

    if (home)
    {
        int order[CHAR_COUNT] = { 4, 5, 6, 7, 0, 1, 2, 3 };
        for (int i = 0; i < CHAR_COUNT; i++)
            g_iOrder[i] = order[i];

        return;
    }

    if (EffectiveSet() == 1)
    {
        // 一代图（角色池未修改）：引擎只认 0-3（Bill/Zoey/Louis/Francis）
        // 显示索引 4=Bill、5=Zoey、7=Louis、6=Francis；
        // 按引擎 0→3 的顺序排：4,5,7,6（不足 8 个时循环使用这 4 个）
        static const int l4d1Order[CHAR_COUNT] = { 4, 5, 7, 6, 4, 5, 7, 6 };
        for (int i = 0; i < CHAR_COUNT; i++)
            g_iOrder[i] = l4d1Order[i];
    }
    else
    {
        // 旧版行为：二代图 / 一代图改二代池，从 0 递增
        for (int i = 0; i < CHAR_COUNT; i++)
            g_iOrder[i] = i;
    }
}

void LoadGamedata()
{
    GameData gd = new GameData("l4d2_survivor_identity_setleast");
    if (gd == null)
    {
        LogError("[SetLeast] 无法加载 gamedata/l4d2_survivor_identity_setleast.txt");
        return;
    }

    StartPrepSDKCall(SDKCall_Static);
    if (PrepSDKCall_SetFromConf(gd, SDKConf_Signature, "CTerrorGameRules::GetMissionInfo"))
    {
        PrepSDKCall_SetReturnInfo(SDKType_PlainOldData, SDKPass_Plain);
        g_hSDK_GetMissionInfo = EndPrepSDKCall();
    }
    else
    {
        LogError("[SetLeast] 找不到签名：CTerrorGameRules::GetMissionInfo");
    }

    StartPrepSDKCall(SDKCall_Raw);
    if (PrepSDKCall_SetFromConf(gd, SDKConf_Signature, "KeyValues::GetInt"))
    {
        PrepSDKCall_AddParameter(SDKType_String, SDKPass_Pointer);
        PrepSDKCall_AddParameter(SDKType_PlainOldData, SDKPass_Plain);
        PrepSDKCall_SetReturnInfo(SDKType_PlainOldData, SDKPass_Plain);
        g_hSDK_KeyValues_GetInt = EndPrepSDKCall();
    }
    else
    {
        LogError("[SetLeast] 找不到签名：KeyValues::GetInt");
    }

    delete gd;
}

int ReadMissionSet()
{
    if (g_hSDK_GetMissionInfo == null || g_hSDK_KeyValues_GetInt == null)
    {
        g_iMissionSet = 2;
        return g_iMissionSet;
    }

    Address pMission = SDKCall(g_hSDK_GetMissionInfo);
    g_iMissionSet    = (pMission != Address_Null)
                         ? SDKCall(g_hSDK_KeyValues_GetInt, pMission, "survivor_set", 2)
                         : 2;

    return g_iMissionSet;
}

// ============================================================================
//  最少重复角色分配
// ============================================================================
Action Cmd_SetLeast(int client, int args)
{
    ExecuteSetLeast();
    return Plugin_Handled;
}

void ExecuteSetLeast()
{
    // ★ 每次执行都按当前 cvar/地图状态重算顺序，
    //   避免运行期修改 cvar 后仍使用旧的循环顺序。
    RefreshOrder();

    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && IsClientInKickQueue(i))
            continue;

        if (IsClientInGame(i) && GetClientTeam(i) == 2)
            SetLeastCharacter(i);
    }
}

void SetLeastCharacter(int client)
{
    switch (GetLeastCharacter(client))
    {
        case 0: SetCharacterInfo(client, NICK, NICK);
        case 1: SetCharacterInfo(client, ROCHELLE, ROCHELLE);
        case 2: SetCharacterInfo(client, COACH, COACH);
        case 3: SetCharacterInfo(client, ELLIS, ELLIS);
        case 4: SetCharacterInfo(client, BILL, BILL);
        case 5: SetCharacterInfo(client, ZOEY, ZOEY);
        case 6: SetCharacterInfo(client, FRANCIS, FRANCIS);
        case 7: SetCharacterInfo(client, LOUIS, LOUIS);
    }
}

/**
 * 计算当前使用次数最少的角色索引
 */
int GetLeastCharacter(int client)
{
    int  least[CHAR_COUNT];
    char model[128];

    for (int i = 1; i <= MaxClients; i++)
    {
        if (i == client || !IsClientInGame(i) || IsClientInKickQueue(i) || GetClientTeam(i) != 2)
            continue;

        GetClientModel(i, model, sizeof(model));

        int idx = ModelToIndex(model);
        if (idx >= 0)
            least[idx]++;
    }

    int buf      = g_iOrder[0];
    int tempChar = least[buf];

    for (int i = 1; i < CHAR_COUNT; i++)
    {
        int idx = g_iOrder[i];
        if (least[idx] < tempChar)
        {
            tempChar = least[idx];
            buf      = idx;
        }
    }

    return buf;
}

int ModelToIndex(const char[] model)
{
    for (int i = 0; i < CHAR_COUNT; i++)
    {
        if (strcmp(model, g_sSurModels[i], false) == 0)
            return i;
    }

    return -1;
}

// ============================================================================
//  以下是自 All_round_survivor_identity_select 原样提取的辅助函数
// ============================================================================
void SetCharacterInfo(int client, int character, int modelIndex)
{
    // ★ 兜底：任何调用方传入无效索引都直接返回，避免 GetClientTeam(0) 抛异常
    if (client <= 0 || client > MaxClients || !IsClientInGame(client))
        return;

    // 引擎当前若使用一代索引池，则需要把二代索引转换成一代的内部索引
    if (EffectiveSet() == 1)
        character = ConvertToInternalCharacter(character);

    switch (GetClientTeam(client))
    {
        case 1:    // 闲置旁观者
        {
            int iBot = iGetBotOfIdlePlayer(client);
            if (iBot != 0)
            {
                SetEntProp(iBot, Prop_Send, "m_survivorCharacter", character, 2);
                SetEntityModel(iBot, g_sSurModels[modelIndex]);
                ReEquipWeapons(iBot);
            }
        }
        case 2:    // 生还者
        {
            SetEntProp(client, Prop_Send, "m_survivorCharacter", character, 2);
            SetEntityModel(client, g_sSurModels[modelIndex]);

            if (IsFakeClient(client))
            {
                g_bBlockUserMsg = true;
                SetClientInfo(client, "name", g_sSurNames[modelIndex]);
                g_bBlockUserMsg = false;
            }
            ReEquipWeapons(client);
        }
    }
}
int iGetBotOfIdlePlayer(int client)
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && IsFakeClient(i) && GetClientTeam(i) == 2 && IsClientIdle(i) == client)
            return i;
    }
    return 0;
}
int IsClientIdle(int client)
{
    if (!HasEntProp(client, Prop_Send, "m_humanSpectatorUserID")) return 0;
    return GetClientOfUserId(GetEntProp(client, Prop_Send, "m_humanSpectatorUserID"));
}
int ConvertToInternalCharacter(int SurvivorCharacterType)
{
    switch (SurvivorCharacterType)
    {
        case 4: return 0;    // Bill -> Nick slot
        case 5: return 1;    // Zoey -> Rochelle slot
        case 6: return 3;    // Francis -> Ellis slot
        case 7: return 2;    // Louis -> Coach slot
        case 9: return 8;    // 扩展
    }
    return SurvivorCharacterType;
}
void ReEquipWeapons(int client)
{
    if (!IsPlayerAlive(client)) return;

    int weapon = GetEntPropEnt(client, Prop_Send, "m_hActiveWeapon");
    if (weapon <= MaxClients) return;

    char active[32];
    GetEntityClassname(weapon, active, sizeof active);

    char cls[32];
    for (int i; i <= 1; i++)
    {
        weapon = GetPlayerWeaponSlot(client, i);
        if (weapon <= MaxClients) continue;

        switch (i)
        {
            case 0:    // 主武器
            {
                GetEntityClassname(weapon, cls, sizeof cls);
                int clip1       = GetEntProp(weapon, Prop_Send, "m_iClip1");
                int ammo        = GetOrSetPlayerAmmo(client, weapon);
                int upgrade     = GetEntProp(weapon, Prop_Send, "m_upgradeBitVec");
                int upgradeAmmo = GetEntProp(weapon, Prop_Send, "m_nUpgradedPrimaryAmmoLoaded");
                int weaponSkin  = GetEntProp(weapon, Prop_Send, "m_nSkin");

                RemovePlayerSlot(client, weapon);
                GivePlayerItem(client, cls);

                weapon = GetPlayerWeaponSlot(client, 0);
                if (weapon > MaxClients)
                {
                    DataPack hPack = new DataPack();
                    RequestFrame(SetWeaponClip1, hPack);
                    hPack.WriteCell(EntIndexToEntRef(weapon));
                    hPack.WriteCell(clip1);
                    GetOrSetPlayerAmmo(client, weapon, ammo);

                    if (upgrade > 0) SetEntProp(weapon, Prop_Send, "m_upgradeBitVec", upgrade);
                    if (upgradeAmmo > 0) SetEntProp(weapon, Prop_Send, "m_nUpgradedPrimaryAmmoLoaded", upgradeAmmo);
                    if (weaponSkin > 0) SetEntProp(weapon, Prop_Send, "m_nSkin", weaponSkin);
                }
            }
            case 1:    // 副武器
            {
                int  clip1 = -1;
                int  weaponSkin;
                bool dualWielding;

                GetEntityClassname(weapon, cls, sizeof cls);
                if (strcmp(cls, "weapon_melee") == 0)
                {
                    GetEntPropString(weapon, Prop_Data, "m_strMapSetScriptName", cls, sizeof cls);
                    if (cls[0] == '\0')
                    {
                        char ModelName[128];
                        GetEntPropString(weapon, Prop_Data, "m_ModelName", ModelName, sizeof ModelName);
                        if (strcmp(ModelName, "models/weapons/melee/v_tonfa.mdl") == 0)
                            strcopy(cls, sizeof cls, "tonfa");
                    }
                }
                else
                {
                    if (strncmp(cls, "weapon_pistol", 13) == 0 || strcmp(cls, "weapon_chainsaw") == 0)
                        clip1 = GetEntProp(weapon, Prop_Send, "m_iClip1");
                    dualWielding = strcmp(cls, "weapon_pistol") == 0 && GetEntProp(weapon, Prop_Send, "m_isDualWielding");
                }

                weaponSkin = GetEntProp(weapon, Prop_Send, "m_nSkin");
                RemovePlayerSlot(client, weapon);

                switch (dualWielding)
                {
                    case true:
                    {
                        GivePlayerItem(client, "weapon_pistol");
                        GivePlayerItem(client, "weapon_pistol");
                    }
                    case false:
                        GivePlayerItem(client, cls);
                }

                weapon = GetPlayerWeaponSlot(client, 1);
                if (weapon > MaxClients)
                {
                    if (clip1 != -1)
                    {
                        DataPack hPack = new DataPack();
                        RequestFrame(SetWeaponClip1, hPack);
                        hPack.WriteCell(EntIndexToEntRef(weapon));
                        hPack.WriteCell(clip1);
                    }
                    if (weaponSkin > 0) SetEntProp(weapon, Prop_Send, "m_nSkin", weaponSkin);
                }
            }
        }
    }

    FakeClientCommand(client, "use %s", active);
}
void SetWeaponClip1(DataPack hPack)
{
    hPack.Reset();
    int weapon = EntRefToEntIndex(hPack.ReadCell());
    int clip1  = hPack.ReadCell();
    if (IsValidEntity(weapon))
        SetEntProp(weapon, Prop_Send, "m_iClip1", clip1);
    delete hPack;
}
int GetOrSetPlayerAmmo(int client, int weapon, int ammo = -1)
{
    int m_iPrimaryAmmoType = GetEntProp(weapon, Prop_Send, "m_iPrimaryAmmoType");
    if (m_iPrimaryAmmoType != -1)
    {
        if (ammo != -1)
            SetEntProp(client, Prop_Send, "m_iAmmo", ammo, _, m_iPrimaryAmmoType);
        else
            return GetEntProp(client, Prop_Send, "m_iAmmo", _, m_iPrimaryAmmoType);
    }
    return 0;
}
void RemovePlayerSlot(int client, int weapon)
{
    RemovePlayerItem(client, weapon);
    RemoveEntity(weapon);
}
Action umSayText2(UserMsg msg_id, BfRead msg, const int[] players, int playersNum, bool reliable, bool init)
{
    if (!g_bBlockUserMsg) return Plugin_Continue;

    msg.ReadByte();
    msg.ReadByte();

    char buffer[254];
    msg.ReadString(buffer, sizeof buffer, true);
    if (strcmp(buffer, "#Cstrike_Name_Change") == 0)
        return Plugin_Handled;

    return Plugin_Continue;
}
