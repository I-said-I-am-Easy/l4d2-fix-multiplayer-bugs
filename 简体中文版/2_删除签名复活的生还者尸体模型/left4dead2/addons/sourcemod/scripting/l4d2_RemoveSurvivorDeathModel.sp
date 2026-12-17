
/*
 *  v1.0.0
 *
 *  1: 初始版本发布.
 *
 *  v1.0.1
 *
 *  1: 修复插件报错的问题.
 *
 *  v1.1.0
 *
 *  1: 移除玩家断开时立即删尸体的逻辑.
 *  2: 改为每帧检查无归属尸体，下一帧后复查仍无归属则删除.
 *  3: 每帧检查场上的尸体索引和生还者阵营的对接情况.
 *
 *  v1.2.0
 *
 *  1: 不再每帧空转，改为事件触发扫描（玩家离开 / bot 被踢 / 切换阵营）.
 *  2: 触发后只跑 2 帧：第 1 帧清理归属并扫描尸体建无主列表，第 2 帧补一次分配.
 *  3: 尸体全场只遍历一次，分配直接从无主列表取，避免重复扫描.
 *  4: 玩家离开时不立即删尸体，留给扫描窗口分配给无归属的死亡生还者.
 *  5: 无主尸体删除延后一帧复查（Frame_DeferCheck -> Frame_CheckCorpse），
 *     确保分配逻辑先执行，避免误删刚要被接管的尸体.
 *
 */
#pragma semicolon 1
//強制1.7以後的新語法
#pragma newdecls required
#include <sourcemod>
#include <dhooks>

#include <l4d2_defibrillator_fix>

#define GAMEDATA       "l4d2_RemoveSurvivorDeathModel"
#define PLUGIN_VERSION "1.0.0"
#define MAX_PLAYERS    32
//定义全局整数数组变量.
int    g_iSurvivorDeathModel[MAX_PLAYERS + 1];
//待复查的尸体引用（0=不在待复查列表）
int    g_iPendingCorpse[2048 + 1];
// cvar：是否启用无归属尸体自动删除
ConVar g_cRemoveUnowned;
// 扫描窗口剩余帧数：事件触发后跑 2 帧（第 1 帧建无主列表并分配，第 2 帧再补一次分配）
int    g_iScanFramesLeft = 0;
// 本帧扫描到的无主尸体列表（第1帧建，分配时直接取，不重复扫尸体）
int    g_iUnownedCorpses[2048 + 1];
int    g_iUnownedCount;
//定义插件信息.
public Plugin myinfo =
{
    name        = "l4d2_RemoveSurvivorDeathModel",
    author      = "豆瓣酱な | Easy | DeepSeek",
    description = "删除签名复活的生还者尸体模型",
    version     = PLUGIN_VERSION,
    url         = "N/A"
};
//插件开始时.
public void OnPluginStart()
{
    char buffer[PLATFORM_MAX_PATH];
    BuildPath(Path_SM, buffer, sizeof buffer, "gamedata/%s.txt", GAMEDATA);
    if (!FileExists(buffer))
        SetFailState("\n==========\nMissing required file: \"%s\".\n==========", buffer);

    GameData hGameData = new GameData(GAMEDATA);
    if (!hGameData)
        SetFailState("Failed to load \"%s.txt\" gamedata.", GAMEDATA);

    CreateDetour(hGameData, OnRoundRespawn_Post, "CTerrorPlayer::RoundRespawn", true);

    delete hGameData;

    // 创建 cvar：是否自动删除无归属的尸体
    g_cRemoveUnowned = CreateConVar("l4d2_remove_survivor_deathmodel_unowned", "1", "=== 是否自动删除没有索引的尸体（0：否 | 1：是） === ", _, true, 0.0, true, 1.0);

    // 监听玩家切换阵营：触发 2 帧扫描窗口
    HookEvent("player_team", Event_PlayerTeam);

    //插件自动生成cfg
    AutoExecConfig(true, "l4d2_RemoveSurvivorDeathModel");
}
//创建监听钩子.
stock void CreateDetour(Handle gameData, DHookCallback CallBack, const char[] sName, const bool post)
{
    Handle hDetour = DHookCreateFromConf(gameData, sName);
    if (!hDetour)
        SetFailState("Failed to find \"%s\" signature.", sName);

    if (!DHookEnableDetour(hDetour, post, CallBack))
        SetFailState("Failed to detour \"%s\".", sName);

    delete hDetour;
}
//玩家复活.
MRESReturn OnRoundRespawn_Post(int pThis, DHookParam hParams)
{
    // gamedata 的 "this" 设为 entity 后，pThis 即玩家实体索引（1..MaxClients）
    if (pThis >= 1 && pThis <= MaxClients)
        vRemoveSurvivorDeathModel(pThis);
    return MRES_Ignored;
}
//生还者死亡时创建的尸体索引（需要 l4d2_defibrillator_fix 电击器修复插件支持）。
public void L4D2_OnSurvivorDeathModelCreated(int iClient, int iDeathModel)
{
    g_iSurvivorDeathModel[iClient] = EntIndexToEntRef(iDeathModel);
    //新尸体有归属，取消其待复查状态
    g_iPendingCorpse[iDeathModel]  = 0;
}
//删除生还者对应的尸体.
stock void vRemoveSurvivorDeathModel(int client)
{
    int entity = g_iSurvivorDeathModel[client];

    if (!bIsValidEntRef(entity))
    {
        g_iSurvivorDeathModel[client] = 0;
        return;
    }

    int corpseIndex = EntRefToEntIndex(entity);
    RemoveEntity(entity);
    g_iSurvivorDeathModel[client] = 0;
    if (corpseIndex > 0 && corpseIndex <= 2048)
        g_iPendingCorpse[corpseIndex] = 0;
}
//判断索引有效.
bool bIsValidEntRef(int entity)
{
    return entity && EntRefToEntIndex(entity) != INVALID_ENT_REFERENCE;
}

//启动/重置扫描：事件触发后跑 2 帧，期间再次触发重置回 2 帧（不叠加）
void RequestScan()
{
    g_iScanFramesLeft = 2;
}

//玩家离开服务器（真人掉线/被踢）、bot 被踢出，都会走这里
public void OnClientDisconnect(int client)
{
    // 不立即删尸体：尸体留在场上交给扫描窗口处理——
    // 无尸体的死亡生还者可接管分配；无人要的无主尸体再由延后一帧的复查清理删除。
    // 若这里调 vRemoveSurvivorDeathModel 会在分配前就把尸体删掉。
    RequestScan();
}

//玩家切换阵营（含从生还者切走/加入生还者）
public Action Event_PlayerTeam(Event event, const char[] name, bool dontBroadcast)
{
    RequestScan();
    return Plugin_Continue;
}

// ====================================================================================================
// 每帧检查：清理失效归属、为死亡生还者分配无主尸体、删除无归属尸体
// ====================================================================================================
public void OnGameFrame()
{
    if (g_iScanFramesLeft <= 0)
        return;
    bool bFirstFrame = (g_iScanFramesLeft == 2);

    // ---- 第一步：清理失效归属（遍历玩家） ----
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!bIsValidEntRef(g_iSurvivorDeathModel[i]))
        {
            g_iSurvivorDeathModel[i] = 0;
        }
        else if (!IsClientInGame(i) || IsPlayerAlive(i) || GetClientTeam(i) != 2)
        {
            g_iSurvivorDeathModel[i] = 0;
        }
    }

    // ---- 第1帧：只扫一遍尸体——有主则清待删，无主则建列表并排队删除 ----
    if (bFirstFrame && g_cRemoveUnowned.BoolValue)
    {
        g_iUnownedCount = 0;
        int corpse      = INVALID_ENT_REFERENCE;
        while ((corpse = FindEntityByClassname(corpse, "survivor_death_model")) != INVALID_ENT_REFERENCE)
        {
            if (corpse < 1 || corpse > 2048)
                continue;

            if (IsCorpseOwned(corpse))
            {
                g_iPendingCorpse[corpse] = 0;
            }
            else
            {
                g_iUnownedCorpses[g_iUnownedCount++] = corpse;
                if (g_iPendingCorpse[corpse] == 0)
                {
                    g_iPendingCorpse[corpse] = EntIndexToEntRef(corpse);
                    RequestFrame(Frame_DeferCheck, EntIndexToEntRef(corpse));
                }
            }
        }
    }

    // ---- 分配：缺尸体的死亡生还者直接从无主列表取，不再重复扫尸体 ----
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || IsPlayerAlive(i) || GetClientTeam(i) != 2)
            continue;
        if (bIsValidEntRef(g_iSurvivorDeathModel[i]))
            continue;

        for (int j = 0; j < g_iUnownedCount; j++)
        {
            int c = g_iUnownedCorpses[j];
            if (!IsCorpseOwned(c))
            {
                g_iSurvivorDeathModel[i] = EntIndexToEntRef(c);
                g_iPendingCorpse[c]      = 0;
                break;
            }
        }
    }

    g_iScanFramesLeft--;
}

//删除链第 1 跳：推迟一帧，让 OnGameFrame 的分配逻辑先执行完，再进入真正复查
public void Frame_DeferCheck(int corpseRef)
{
    RequestFrame(Frame_CheckCorpse, corpseRef);
}

//删除链第 2 跳：复查时若尸体已被分配则不删，仍无主才删除
public void Frame_CheckCorpse(int corpseRef)
{
    if (!bIsValidEntRef(corpseRef))
        return;

    int corpseIndex = EntRefToEntIndex(corpseRef);

    //下一帧仍无归属 → 删除尸体
    if (!IsCorpseOwned(corpseIndex))
    {
        RemoveEntity(corpseRef);
    }

    if (corpseIndex >= 1 && corpseIndex <= 2048)
        g_iPendingCorpse[corpseIndex] = 0;
}

//判断某尸体索引是否已被某个玩家记录
bool IsCorpseOwned(int corpseIndex)
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (bIsValidEntRef(g_iSurvivorDeathModel[i]))
        {
            if (EntRefToEntIndex(g_iSurvivorDeathModel[i]) == corpseIndex)
                return true;
        }
    }
    return false;
}
