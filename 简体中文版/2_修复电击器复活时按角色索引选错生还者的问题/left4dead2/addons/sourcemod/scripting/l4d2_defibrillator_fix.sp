/*
 * Original Defib_Fix copyright (C) 2019 LuxLuma.
 * SPDX-License-Identifier: GPL-3.0-or-later
 * Modified and reorganized in 2026 by the l4d2_fix_multiplayer_bugs contributors.
 * See THIRD_PARTY_NOTICES.md for attribution and license details.
 */
/**
 * ============================================================================
 *  [L4D2] Defibrillator Fix —— 电击器复活生还者修复
 * ============================================================================
 *
 * 作者：Lux（原 Defib_Fix）| DeepSeek（拆分整理）
 *
 * 问题：引擎 CTerrorPlayer::GetPlayerByCharacter 按角色索引找玩家，
 *       在多人/自定义角色环境下会选错复活目标（复活的不是尸体对应的那名生还者）。
 *
 * 做法：Detour GetPlayerByCharacter，按"尸体归属"（CSurvivorDeathModel::Create
 *       记录的 userid）返回正确的死者；同时维护尸体归属与清理。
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
    description = "修复电击器复活时按角色索引选错生还者的问题",
    version     = PLUGIN_VERSION,
    url         = ""
};

public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int errMax)
{
    g_hDefibForward_DeathModelCreated = new GlobalForward("L4D2_OnSurvivorDeathModelCreated", ET_Event, Param_Cell, Param_Cell);

    // 注册库名：l4d2_RemoveSurvivorDeathModel 通过它建立硬依赖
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

    // DHook：电击完成
    g_hDefibOnActionComplete = DHookCreateFromConf(hGameData, "CItemDefibrillator::OnActionComplete");
    if (g_hDefibOnActionComplete == null)
        SetFailState("Failed to make hook for 'CItemDefibrillator::OnActionComplete'");

    // DHook：电击开始
    g_hDefibOnStartAction = DHookCreateFromConf(hGameData, "CItemDefibrillator::OnStartAction");
    if (g_hDefibOnStartAction == null)
        SetFailState("Failed to make hook for 'CItemDefibrillator::OnStartAction'");

    // Detour：角色索引查找（核心修复点）
    Handle hDetour = DHookCreateFromConf(hGameData, "CTerrorPlayer::GetPlayerByCharacter");
    if (!hDetour)
        SetFailState("Failed to find 'CTerrorPlayer::GetPlayerByCharacter' signature");
    if (!DHookEnableDetour(hDetour, false, Defib_GetPlayerByCharacter))
        SetFailState("Failed to detour 'CTerrorPlayer::GetPlayerByCharacter'");

    // Detour：尸体创建（Pre+Post）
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

    // 罕见情况：全员存活时仍有尸体，清理并阻止电击
    if (Defib_IsAllSurvivorsAlive())
    {
        Defib_KillAllDeathModels();
        DHookSetReturn(hReturn, 0);
        return MRES_Supercede;
    }

    // 记录当前被电击的尸体，标记进入修复流程
    g_iDefibCurrentDeathModel = iDeathModel;
    g_bDefibFixChar           = true;
    return MRES_Ignored;
}

public MRESReturn Defib_OnActionCompletePost(Handle hReturn, Handle hParams)
{
    if (Defib_IsAllSurvivorsAlive())
        Defib_KillAllDeathModels();

    g_bDefibFixChar = false;    // 保险：确保标记被重置
    return MRES_Ignored;
}

public MRESReturn Defib_GetPlayerByCharacter(Handle hReturn, Handle hParams)
{
    if (!g_bDefibFixChar)
        return MRES_Ignored;
    g_bDefibFixChar = false;

    static int iChar[MAXPLAYERS + 1];

    // --- 优先级1：通过尸体归属映射查找死者 ---
    int        iCurrentChar = GetClientOfUserId(g_iDefibDeathModelOwner[g_iDefibCurrentDeathModel]);
    if (iCurrentChar > 0 && IsClientInGame(iCurrentChar) && !IsPlayerAlive(iCurrentChar) && GetClientTeam(iCurrentChar) == 2)
    {
        DHookSetReturn(hReturn, iCurrentChar);
        return MRES_Supercede;
    }

    // --- 优先级2：按角色索引匹配死亡玩家 ---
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

    // --- 优先级3：转换 L4D1 角色索引后再匹配（复用插件已有的 ConvertToInternalCharacter）---
    int iFoundPlayer;
    iCurrentChar = ConvertToInternalCharacter(iCurrentChar);
    for (int i = 1; i <= MaxClients; i++)
    {
        if (iChar[i] != -1)
            iFoundPlayer = i;    // 兜底：任意死亡玩家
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

    // 将尸体传送到死者位置
    float vPos[3];
    GetClientAbsOrigin(g_iDefibTempClient, vPos);
    TeleportEntity(iDeathModel, vPos, NULL_VECTOR, NULL_VECTOR);

    // 记录尸体 → 死者 UserID 映射
    g_iDefibDeathModelOwner[iDeathModel] = GetClientUserId(g_iDefibTempClient);

    // 触发全局前向，通知其他插件
    Call_StartForward(g_hDefibForward_DeathModelCreated);
    Call_PushCell(g_iDefibTempClient);
    Call_PushCell(iDeathModel);
    Call_Finish();
    return MRES_Ignored;
}

public void OnEntityCreated(int entity, const char[] classname)
{
    // Defib Fix：为电击器实体挂载 DHook（始终开启，不受自动分配开关影响）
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

    // 【必须】先过 IsClientInGame 再调 GetClientTeam：
    //   OnClientDisconnect 触发时该客户端已经不在游戏中，GetClientTeam 会抛
    //   "Client N is not in game"（换图时全部客户端同时断开 → 一次性刷出十几条错误）。
    //   这条判断就是 GetClientTeam 内部所用的同一个检查 —— 它抛这个异常，
    //   正是因为 IsClientInGame() 返回了 false，所以这里提前拦住必定覆盖全部抛错情形。
    //   注意【不能】改用 IsClientConnected：断开时它同样是 false，
    //   但它在"真人接管 Bot"那种交接场景下语义不同，会让下面的 Bot 断开判断失效。
    if (!IsClientInGame(client))
        return;

}

void Defib_ReassignOwnership()
{
    bool bFirstFrame = (g_iDefibScanFramesLeft == 2);

    // 第1帧：只扫一遍尸体——清理失效归属，同时建无主列表、标记已有归属的玩家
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

    // 分配：为无尸体的死亡生还者从无主列表取，不再重复扫尸体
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
        case 9: return 8;    // 扩展
    }
    return SurvivorCharacterType;
}
