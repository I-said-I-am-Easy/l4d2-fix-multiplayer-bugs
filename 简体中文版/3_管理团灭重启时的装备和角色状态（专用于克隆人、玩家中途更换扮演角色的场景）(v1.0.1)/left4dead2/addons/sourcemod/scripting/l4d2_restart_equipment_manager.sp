/**
 * ============================================================================
 *  [L4D2] 装备存档管理
 * ============================================================================
 *
 * 作者：sorallll（原 transition_restore_fix）| DeepSeek（拆分整理）
 *
 * 问题：团灭重启时，引擎按"角色索引"恢复玩家/Bot 存档，
 *       在多人服会张冠李戴（同角色多人共用一份存档、装备错位）。
 *
 * 做法：Detour CDirector::Restart / CTerrorPlayer::TransitionRestore /
 *       PlayerSaveData::Restore 等，改为按 UserId 匹配存档；
 *       对没有对应存档的生还者，从闲置存档池分配一份存档并临时改写其角色/模型。
 *
 * 范围：仅在团灭重启（CDirector::Restart）期间生效；
 *       过渡 Bot 最大恢复数由内存补丁提升为运行时 MaxClients（Windows）/ MaxClients - 1（Linux）。
 *
 * 依赖：dhooks、sourcescramble 扩展；L4D2_OnSavingEntities 由 Left4DHooks 转发（缺少时 sm_ge 保存期锁定不生效）。
 * ============================================================================
 */

#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <colors>
#include <sdktools>
#include <dhooks>
#include <sourcescramble>

#define PLUGIN_VERSION "1.0.1"
#define TRF_MAX_PTR    64

// ---- 引擎地址 / SDK ----
Address       g_pSavedPlayersCount;
Handle        g_hSDK_KeyValues_GetInt;
Handle        g_hSDK_KeyValues_SetInt;

// ---- 前向 ----
GlobalForward g_hTRF_PlayerSaveDataRestorePre;
GlobalForward g_hTRF_PlayerSaveDataRestorePost;

// ---- KeyValues ----
Handle        g_hTRF_KeyValues_GetString;
Handle        g_hTRF_KeyValues_SetString;

// ---- 状态 ----
Address       g_pTRF_SavedLevelRestartSurvivorBotsCount;
Address       g_pTRF_This;
Address       g_pTRF_Data;

MemoryPatch   g_mpTRF_RestoreByUserId;
MemoryPatch   g_mpTRF_MaxRestoreBots;
int           g_iTRF_MaxRestoreOriginal = -1;
ArrayList     g_aTRF_BotData;

Address       g_pConsumedSaves[64];
int           g_iConsumedCount;

Address       g_pPtr[TRF_MAX_PTR];
int           g_iPtrChar[TRF_MAX_PTR];
int           g_iPtrUid[TRF_MAX_PTR];
int           g_iPtrSrc[TRF_MAX_PTR];
int           g_iPtrCount;

int           g_iAssignEntity[TRF_MAX_PTR];
int           g_iReservedUid[TRF_MAX_PTR];

int           g_iEntChar[MAXPLAYERS + 1];
int           g_iEntKind[MAXPLAYERS + 1];
bool          g_bEntAssigned[MAXPLAYERS + 1];

bool          g_bTRF_OnRestart;
bool          g_bTRF_ChooseBotData;
bool          g_bDebugLog;
bool          g_bSavingEntities;    // InfoChangelevel::SaveEntities 已开始，禁止 sm_ge

bool          g_bTRF_Enabled;

enum struct TRF_PlayerSaveData
{
    char ModelName[128];
    char character[4];
}
TRF_PlayerSaveData g_eTRF_SavedData;

ConVar             g_cvEnabled;
ConVar             g_cvChooseBotData;
ConVar             g_cvDebug;

public Plugin myinfo =
{
    name        = "[L4D2] 装备存档管理（专用于多人、克隆人、玩家中途更换扮演角色的场景）",
    author      = "sorallll | DeepSeek | Easy",
    description = "装备存档管理（专用于多人、克隆人、玩家中途更换扮演角色的场景）",
    version     = PLUGIN_VERSION,
    url         = ""
};

public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int errMax)
{
    g_hTRF_PlayerSaveDataRestorePre  = new GlobalForward("OnPlayerSaveDataRestoreFix_Pre", ET_Event, Param_Cell, Param_Cell);
    g_hTRF_PlayerSaveDataRestorePost = new GlobalForward("OnPlayerSaveDataRestoreFix_Post", ET_Event, Param_Cell, Param_Cell);
    return APLRes_Success;
}

public void OnPluginStart()
{
    LoadTranslations("l4d2_restart_equipment_manager.phrases");
    g_cvEnabled       = CreateConVar("l4d2_restart_equipment_manager_enabled", "1",
                                     "=== 是否启用团灭重启装备接管（0：否 | 1：是） === ", FCVAR_NOTIFY, true, 0.0, true, 1.0);
    g_cvChooseBotData = CreateConVar("l4d2_restart_equipment_manager_choose_bot_data", "1",
                                     "=== 重启后根据什么选择机器人数据（0：模型名称 | 1：生还者角色） === ", FCVAR_NOTIFY, true, 0.0, true, 1.0);
    g_cvDebug         = CreateConVar("l4d2_restart_equipment_manager_debug", "0",
                                     "=== 调试日志（0：否 | 1：是） === ", FCVAR_NOTIFY, true, 0.0, true, 1.0);

    AutoExecConfig(true, "l4d2_restart_equipment_manager");

    g_cvEnabled.AddChangeHook(OnCvarChanged);
    g_cvChooseBotData.AddChangeHook(OnCvarChanged);
    g_cvDebug.AddChangeHook(OnCvarChanged);

    RegConsoleCmd("sm_ge", cmdGiveUpSave, "放弃自己的过关存档，使其进入公共存档池");

    InitGameDataTransitionFix();
    g_aTRF_BotData = new ArrayList();

    GetCvars();
}

public void OnMapStart()
{
    g_bSavingEntities = false;
}

/**
 * InfoChangelevel::SaveEntities 开始后，下一张地图使用的过渡存档正在生成。
 * 此时再修改 g_SavedPlayers 的 userID 会让下一张地图的 PlayerSaveData
 * 匹配不到主人，ptr 恢复会长时间卡住。直到下一张地图 OnMapStart 才解禁。
 */
public Action L4D2_OnSavingEntities(int info_changelevel)
{
    g_bSavingEntities = true;
    TRFLog("[SaveEntities] 开始保存过关实体，已锁定 sm_ge（info_changelevel=%d）", info_changelevel);
    return Plugin_Continue;
}

public void OnPluginEnd()
{
    if (g_pTRF_This)
        StoreToAddress(g_pTRF_This, g_pTRF_Data, NumberType_Int32);

    // 还原 MaxRestore 立即数，保证插件可以安全重载。
    if (g_mpTRF_MaxRestoreBots != null && g_iTRF_MaxRestoreOriginal >= 0)
    {
        StoreToAddress(
            g_mpTRF_MaxRestoreBots.Address + view_as<Address>(2),
            g_iTRF_MaxRestoreOriginal,
            NumberType_Int8);
        g_mpTRF_MaxRestoreBots.Disable();
    }
}

public void OnMapEnd()
{
    TRF_ResetMapState();
}

void OnCvarChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
    GetCvars();
    if (!g_bTRF_Enabled && !g_bTRF_OnRestart && g_mpTRF_RestoreByUserId != null)
        g_mpTRF_RestoreByUserId.Disable();
}

void GetCvars()
{
    g_bTRF_Enabled       = g_cvEnabled.BoolValue;
    g_bTRF_ChooseBotData = g_cvChooseBotData.BoolValue;
    g_bDebugLog          = g_cvDebug.BoolValue;
}

bool TRF_GetSurvivorModel(int client, int character, char[] model, int size)
{
    if (GetClientTeam(client) != 2 || character < 0 || character >= 8)
        return false;

    GetClientModel(client, model, size);
    return model[0] != '\0' && StrContains(model, "models/infected/", false) == -1;
}

// ====================================================================================================
// Restart Equipment Manager 模块（整合自 transition_restore_fix by sorallll v1.2.5）
// 功能：团灭重启时按 UserId / 角色接管生还者装备与角色数据的恢复
// 开关：l4d2_restart_equipment_manager_enabled（0=关，1=开）
// ====================================================================================================

// ====================================================================================================
// 初始化本插件所需的地址、SDKCall、内存补丁与 Detour
// ====================================================================================================

// ====================================================================================================
// 初始化内存补丁
// ====================================================================================================
void TRF_InitPatchs(GameData hGameData = null)
{
    g_mpTRF_RestoreByUserId = MemoryPatch.CreateFromConf(hGameData, "CTerrorPlayer::TransitionRestore::RestoreByUserId");
    if (!g_mpTRF_RestoreByUserId.Validate())
        SetFailState("补丁校验失败：\"CTerrorPlayer::TransitionRestore::RestoreByUserId\"");

    // 过渡 Bot 最大恢复数量：
    // Windows 的人数是 < MaxClients，Linux 的人数是 <= MaxClients - 1。
    // 使用运行时 MaxClients，保持原版行为，不写死 31/32。
    g_mpTRF_MaxRestoreBots = MemoryPatch.CreateFromConf(hGameData, "RestoreTransitionedSurvivorBots::MaxRestoreSurvivorBots");
    if (!g_mpTRF_MaxRestoreBots.Validate())
        SetFailState("补丁校验失败：\"RestoreTransitionedSurvivorBots::MaxRestoreSurvivorBots\"");
    else if (g_mpTRF_MaxRestoreBots.Enable())
    {
        g_iTRF_MaxRestoreOriginal = LoadFromAddress(
            g_mpTRF_MaxRestoreBots.Address + view_as<Address>(2), NumberType_Int8);
        StoreToAddress(
            g_mpTRF_MaxRestoreBots.Address + view_as<Address>(2),
            !hGameData.GetOffset("OS") ? MaxClients : MaxClients - 1,
            NumberType_Int8);
    }
}

// ====================================================================================================
// 创建并启用所有 DynamicDetour
// ====================================================================================================

// ====================================================================================================
// Detour：CDirector::Restart Pre — 标记回合重启开始，清空 Bot 数据缓存
// ====================================================================================================
MRESReturn TRF_CDirector_Restart_Pre(Address pThis, DHookReturn hReturn)
{
    if (!g_bTRF_Enabled)
        return MRES_Ignored;
    g_aTRF_BotData.Clear();
    g_iConsumedCount = 0;    // ★ 方案 C：新一轮重启，清空独占记录

    // ★ 在 Restart 真正执行（= 重生所有生还者）之前，先给"本图新增、没有对应存档"的生还者
    //   分配闲置存档，并把存档的 character / ModelName 临时改写成该生还者的值 ——
    //   之后引擎在过渡恢复时按 (队伍, 角色) 就能匹配到它并重建装备。
    //   必须放在 g_bTRF_OnRestart 置位之前，避免改写后的存档被下面的 Restore 钩子重复处理。
    TRF_FillMissingBotEquipment();

    g_bTRF_OnRestart = true;
    return MRES_Ignored;
}

// ====================================================================================================
// Detour：CDirector::Restart Post — 标记回合重启结束
// ====================================================================================================
MRESReturn TRF_CDirector_Restart_Post(Address pThis, DHookReturn hReturn)
{
    if (!g_bTRF_OnRestart)
        return MRES_Ignored;

    // ★ 引擎在 Restart 内部已经按改写后的 character 匹配并恢复了装备，
    //   这里把存档原值还原，避免影响同一张图后续的重启。
    TRF_RestoreRewrittenSaves();

    if (!g_bTRF_Enabled)
    {
        if (g_mpTRF_RestoreByUserId != null)
            g_mpTRF_RestoreByUserId.Disable();
        g_bTRF_OnRestart = false;
        return MRES_Ignored;
    }

    // ★ 诊断：重启完成后输出全员装备汇总
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || GetClientTeam(i) != 2)
            continue;

        char wname[64];
        int  primary = GetPlayerWeaponSlot(i, 0);
        if (primary != -1) GetEntityClassname(primary, wname, sizeof wname);
        else strcopy(wname, sizeof wname, "(无主武器)");

        int items = 0;
        for (int s = 0; s <= 5; s++)
            if (GetPlayerWeaponSlot(i, s) != -1) items++;

        TRFLog("[TRF] Restart 后汇总：%s[%d] char=%d 槽位=%d 主武器=%s",
               IsFakeClient(i) ? "bot" : "玩家", i,
               GetEntProp(i, Prop_Send, "m_survivorCharacter"), items, wname);
    }

    g_mpTRF_RestoreByUserId.Disable();
    g_bTRF_OnRestart = false;
    return MRES_Ignored;
}

// ====================================================================================================
// Detour：CTerrorPlayer::TransitionRestore Pre — 启用按 UserId 恢复的内存补丁
// ====================================================================================================
MRESReturn TRF_CTerrorPlayer_TransitionRestore_Pre(int pThis, DHookReturn hReturn)
{
    if (!g_bTRF_Enabled || !g_bTRF_OnRestart)
        return MRES_Ignored;
    if (pThis < 1 || pThis > MaxClients || !IsClientInGame(pThis) || IsFakeClient(pThis) || GetClientTeam(pThis) > 2)
        return MRES_Ignored;

    Address pData = TRF_FindPlayerDataByUserId(GetClientUserId(pThis));
    if (!pData)
        return MRES_Ignored;

    char value[4];
    SDKCall(g_hTRF_KeyValues_GetString, pData, value, sizeof value, "teamNumber", "0");
    if (StringToInt(value) != 2)
        return MRES_Ignored;

    g_mpTRF_RestoreByUserId.Enable();
    return MRES_Ignored;
}

// ====================================================================================================
// Detour：CTerrorPlayer::TransitionRestore Post — 禁用按 UserId 恢复的内存补丁
// ====================================================================================================
MRESReturn TRF_CTerrorPlayer_TransitionRestore_Post(int pThis, DHookReturn hReturn)
{
    if (!g_bTRF_Enabled || !g_bTRF_OnRestart)
        return MRES_Ignored;
    g_mpTRF_RestoreByUserId.Disable();
    return MRES_Ignored;
}

// ====================================================================================================
// Detour：PlayerSaveData::Restore Pre — 修改存档数据中的模型和角色
// ====================================================================================================
MRESReturn TRF_PlayerSaveData_Restore_Pre(Address pThis, DHookParam hParams)
{
    if (!g_bTRF_Enabled)
        return MRES_Ignored;
    if (!g_bTRF_OnRestart || pThis == Address_Null)
        return MRES_Ignored;

    int player = hParams.Get(1);
    if (player < 1 || player > MaxClients || !IsClientInGame(player) || GetClientTeam(player) > 2)
        return MRES_Ignored;

    Address pData;
    char    ModelName[128];
    int     m_survivorCharacter = GetEntProp(player, Prop_Send, "m_survivorCharacter");

    // ★ 先看引擎已经匹配到的那份存档。
    //
    //   如果它的 character 与实体当前角色一致，说明引擎的匹配是【正确的】，
    //   此时绝不能再借用别的存档去覆盖它 —— 否则会抢走其它实体需要的存档，
    //   实测曾导致"两名 Bot 使用同一份存档"（Francis 与 Louis 都用了 Louis 的存档）。
    Address pMatched            = view_as<Address>(LoadFromAddress(pThis, NumberType_Int32));
    int     matchedChar         = -1;
    if (pMatched != Address_Null)
        matchedChar = SDKCall(g_hSDK_KeyValues_GetInt, pMatched, "character", -1);

    bool engineMatchedCorrectly = (matchedChar == m_survivorCharacter);
    bool saveOverridden         = false;

    // ★ 诊断：记录恢复前的装备情况，用于确认 Restore 是否真的重建了武器
    char preWeapon[64];
    int  prePrimary = GetPlayerWeaponSlot(player, 0);
    if (prePrimary != -1) GetEntityClassname(prePrimary, preWeapon, sizeof preWeapon);
    else strcopy(preWeapon, sizeof preWeapon, "(无主武器)");
    int preItems = 0;
    for (int s = 0; s <= 5; s++)
        if (GetPlayerWeaponSlot(player, s) != -1) preItems++;

    TRFLog("[TRF] Restore-Pre 目标=%d char=%d 匹配ptr=%d 匹配char=%d 恢复前：槽位=%d 主武器=%s",
           player, m_survivorCharacter, view_as<int>(pMatched), matchedChar, preItems, preWeapon);

    if (engineMatchedCorrectly)
    {
        TRFLog("[TRF] Restore 目标=%d(%s) char=%d | 引擎已正确匹配（ptr=%d 存档char=%d），不借用",
               player, IsFakeClient(player) ? "bot" : "玩家", m_survivorCharacter,
               view_as<int>(pMatched), matchedChar);
    }

    // ★ 方案 C：存档独占。
    //   引擎按 (队伍, 角色) 匹配且"第一份命中即用"，所以两个同角色的 Bot
    //   会同时命中扫描顺序上的第一份存档 → 共用一套装备。
    //   这里检测"这份存档是否已被别的实体消费过"，是则改换一份未被消费的。
    // ★ 预留保护：若命中的存档是"为某个在线玩家预留"的，而当前实体不是他，
    //   则把当前实体换走（不能让重复角色的 Bot 抢走玩家的专属存档）。
    bool needSwap   = false;
    int  matchedIdx = -1;
    for (int k = 0; k < g_iPtrCount; k++)
    {
        if (g_pPtr[k] == pMatched)
        {
            matchedIdx = k;
            break;
        }
    }

    if (pMatched != Address_Null && TRF_IsConsumed(pMatched))
    {
        needSwap = true;
    }

    if (pMatched != Address_Null && matchedIdx >= 0 && g_iReservedUid[matchedIdx] != 0
        && g_iReservedUid[matchedIdx] != GetClientUserId(player))
    {
        needSwap = true;
        TRFLog("[TRF] 预留保护：目标=%d 试图使用为 uid=%d 预留的存档 ptr=%d",
               player, g_iReservedUid[matchedIdx], view_as<int>(pMatched));
    }

    if (needSwap)
    {
        Address alt = TRF_FindUnconsumedSave(m_survivorCharacter);
        if (alt != Address_Null)
        {
            g_pTRF_This = pThis;
            g_pTRF_Data = LoadFromAddress(pThis, NumberType_Int32);
            StoreToAddress(pThis, alt, NumberType_Int32);

            pData                  = alt;
            saveOverridden         = true;
            engineMatchedCorrectly = false;

            TRF_MarkConsumed(alt);

            TRFLog("[TRF] 存档独占：目标=%d 原匹配ptr=%d 已被占用 → 改用 ptr=%d",
                   player, view_as<int>(pMatched), view_as<int>(alt));
        }
        else
        {
            TRFLog("[TRF] 存档独占：目标=%d 原匹配ptr=%d 已被占用，且没有其它可用存档",
                   player, view_as<int>(pMatched));
        }
    }
    else if (pMatched != Address_Null)
    {
        TRF_MarkConsumed(pMatched);
    }

    // Bot 或无对应 UserId 数据的玩家：从 Bot 存档中匹配
    Address pOwnData = TRF_FindPlayerDataByUserId(GetClientUserId(player));
    if (!saveOverridden && !engineMatchedCorrectly && (IsFakeClient(player) || !pOwnData))
    {
        bool validModel = TRF_GetSurvivorModel(player, m_survivorCharacter, ModelName, sizeof ModelName);
        pData = (!g_bTRF_ChooseBotData && validModel) ? TRF_FindBotDataByModelName(ModelName) : TRF_FindBotDataByCharacter(m_survivorCharacter);
        if (pData)
        {
            g_pTRF_This = pThis;
            g_pTRF_Data = LoadFromAddress(pThis, NumberType_Int32);
            StoreToAddress(pThis, pData, NumberType_Int32);
            TRF_MarkConsumed(pData);    // ★ 方案 C：借用的存档同样标记为已消费
        }

        // ★ 诊断日志：看清玩家/Bot 在引擎恢复时实际走了哪条路
        //   注意：pData 为空时【绝不能】把它传给 KeyValues::GetString —— 会解引用空指针。
        int dbgSrcChar = -1;
        if (pData != Address_Null)
        {
            char dbgChar[8];
            SDKCall(g_hTRF_KeyValues_GetString, pData, dbgChar, sizeof dbgChar, "character", "8");
            dbgSrcChar = StringToInt(dbgChar);
        }
        TRFLog("[TRF] Restore 目标=%d(%s) char=%d | 本人存档=%s | 借用存档=%s(原char=%d)",
               player, IsFakeClient(player) ? "bot" : "玩家", m_survivorCharacter,
               pOwnData ? "有" : "无",
               pData ? "有" : "无",
               dbgSrcChar);
    }

    if (!pData)
    {
        pData = view_as<Address>(LoadFromAddress(pThis, NumberType_Int32));
        if (pData == Address_Null)
            return MRES_Ignored;
        char value[4];
        SDKCall(g_hTRF_KeyValues_GetString, pData, value, sizeof value, "teamNumber", "0");
        if (StringToInt(value) != 2)
            return MRES_Ignored;
    }

    // 备份原始存档数据
    char character[4];
    SDKCall(g_hTRF_KeyValues_GetString, pData, ModelName, sizeof ModelName, "ModelName", "");
    SDKCall(g_hTRF_KeyValues_GetString, pData, character, sizeof character, "character", "0");
    strcopy(g_eTRF_SavedData.ModelName, sizeof TRF_PlayerSaveData::ModelName, ModelName);
    strcopy(g_eTRF_SavedData.character, sizeof TRF_PlayerSaveData::character, character);

    // 仅在实体模型为合法生还者模型时才回写；旁观者/刚换队实体常携带引擎兜底的 models/infected/hunter.mdl。
    char liveModel[128];
    if (TRF_GetSurvivorModel(player, m_survivorCharacter, liveModel, sizeof liveModel))
    {
        SDKCall(g_hTRF_KeyValues_SetString, pData, "ModelName", liveModel);
        SDKCall(g_hSDK_KeyValues_SetInt, pData, "character", m_survivorCharacter);
    }

    // 触发全局前向
    Call_StartForward(g_hTRF_PlayerSaveDataRestorePre);
    Call_PushCell(g_pTRF_This);
    Call_PushCell(player);
    Call_Finish();
    return MRES_Ignored;
}

// ====================================================================================================
// Detour：PlayerSaveData::Restore Post — 恢复原始存档数据
// ====================================================================================================
MRESReturn TRF_PlayerSaveData_Restore_Post(Address pThis, DHookParam hParams)
{
    if (!g_bTRF_Enabled)
        return MRES_Ignored;
    if (!g_bTRF_OnRestart)
        return MRES_Ignored;

    // ★ 诊断：记录恢复后的装备情况
    {
        int player = hParams.Get(1);
        if (player >= 1 && player <= MaxClients && IsClientInGame(player))
        {
            char postWeapon[64];
            int  postPrimary = GetPlayerWeaponSlot(player, 0);
            if (postPrimary != -1) GetEntityClassname(postPrimary, postWeapon, sizeof postWeapon);
            else strcopy(postWeapon, sizeof postWeapon, "(无主武器)");
            int postItems = 0;
            for (int s = 0; s <= 5; s++)
                if (GetPlayerWeaponSlot(player, s) != -1) postItems++;

            TRFLog("[TRF] Restore-Post 目标=%d char=%d 恢复后：槽位=%d 主武器=%s",
                   player, GetEntProp(player, Prop_Send, "m_survivorCharacter"),
                   postItems, postWeapon);

            // ★ 未分到存档的实体：清空武器，只保留一把小手枪。
            //   这些是"存档数量不足"时的多余生还者，按设计不应占用别人的装备。
            bool assigned = false;
            for (int k = 0; k < g_iPtrCount; k++)
            {
                if (g_iAssignEntity[k] == player)
                {
                    assigned = true;
                    break;
                }
            }

            if (!assigned && g_iEntKind[player] != 3)
            {
                for (int s = 0; s <= 5; s++)
                {
                    int w = GetPlayerWeaponSlot(player, s);
                    if (w != -1)
                        RemovePlayerItem(player, w);
                }
                GivePlayerItem(player, "weapon_pistol");

                TRFLog("[TRF] 未分到存档：目标=%d 已重置为只有手枪", player);
            }
        }
    }

    if (g_eTRF_SavedData.character[0])
    {
        Address pData = (pThis != Address_Null) ? view_as<Address>(LoadFromAddress(pThis, NumberType_Int32)) : Address_Null;
        if (pData != Address_Null)
        {
            SDKCall(g_hTRF_KeyValues_SetString, pData, "ModelName", g_eTRF_SavedData.ModelName);
            SDKCall(g_hSDK_KeyValues_SetInt, pData, "character", StringToInt(g_eTRF_SavedData.character));
        }
        g_eTRF_SavedData.ModelName[0] = '\0';
        g_eTRF_SavedData.character[0] = '\0';
    }

    if (g_pTRF_This)
        StoreToAddress(g_pTRF_This, g_pTRF_Data, NumberType_Int32);

    int player = hParams.Get(1);
    Call_StartForward(g_hTRF_PlayerSaveDataRestorePost);
    Call_PushCell(g_pTRF_This);
    Call_PushCell(player);
    Call_Finish();

    g_pTRF_This = Address_Null;
    g_pTRF_Data = Address_Null;
    return MRES_Ignored;
}

// ====================================================================================================
// 辅助函数：通过 UserId 查找玩家过关存档数据
// ====================================================================================================
Address TRF_FindPlayerDataByUserId(int userid)
{
    int count = LoadFromAddress(g_pSavedPlayersCount, NumberType_Int32);
    if (!count)
        return Address_Null;

    Address kv = view_as<Address>(LoadFromAddress(g_pSavedPlayersCount + view_as<Address>(4), NumberType_Int32));
    if (!kv)
        return Address_Null;

    Address ptr;
    char    value[12];
    for (int i; i < count; i++)
    {
        ptr = view_as<Address>(LoadFromAddress(kv + view_as<Address>(4 * i), NumberType_Int32));
        if (!ptr)
            continue;
        SDKCall(g_hTRF_KeyValues_GetString, ptr, value, sizeof value, "userID", "0");
        if (StringToInt(value) == userid)
            return ptr;
    }
    return Address_Null;
}

// ====================================================================================================
// 命令：sm_ge —— 主动放弃自己的过关存档
// ====================================================================================================
/**
 * 把自己的过关存档送入公共存档池。
 *
 * 实现方式：将该存档的 userID 写成 0。
 *   · 引擎按 UserId 认领时不再匹配到它
 *   · 之后的团灭重启中，它按"无主存档"参与分配，效果等同于玩家不在场
 *
 * ★ userID 用字符串 "0" 写回：插件内按 GetString 读取，
 *   引擎侧按 GetInt 读取时字符串会被 atoi 成 0，两种读法都成立。
 */
Action cmdGiveUpSave(int client, int args)
{
    if (!client || !IsClientInGame(client) || IsFakeClient(client))
        return Plugin_Handled;

    if (g_bSavingEntities)
    {
        TChat(client, "PrefixHint", "SaveLocked");
        return Plugin_Handled;
    }

    if (g_pSavedPlayersCount == Address_Null)
        return Plugin_Handled;

    int userid = GetClientUserId(client);
    if (userid <= 0)
        return Plugin_Handled;

    Address ptr = TRF_FindPlayerDataByUserId(userid);
    if (ptr == Address_Null)
    {
        TChat(client, "PrefixHint", "NoSave");
        return Plugin_Handled;
    }

    SDKCall(g_hTRF_KeyValues_SetString, ptr, "userID", "0");

    // ★ 用"之后再按 userid 查一次"来验证，而不是直接读 KeyValues：
    //   KeyValues::GetString 的 SDKCall 是"返回字符串"形式，
    //   不能用 GetString(ptr, buffer, size, key, def) 那种写法读回。
    //   这里复用与恢复流程完全相同的查找路径，验证结果与实际行为一致。
    if (TRF_FindPlayerDataByUserId(userid) != Address_Null)
    {
        TChat(client, "PrefixHint", "SaveDiscardFail");
        return Plugin_Handled;
    }

    TChat(client, "PrefixHint", "SaveDiscarded");
    TRFLog("[TRF] 玩家 %d 主动放弃了过关存档 ptr=%d", client, view_as<int>(ptr));

    return Plugin_Handled;
}

// ====================================================================================================
// 辅助函数：通过模型名称查找 Bot 存档数据（优先级：未用过且模型相同 > 未用过且模型不同 > 用过且模型相同 > 用过且模型不同）
// ====================================================================================================
Address TRF_FindBotDataByModelName(const char[] model)
{
    int count = LoadFromAddress(g_pTRF_SavedLevelRestartSurvivorBotsCount, NumberType_Int32);
    if (!count)
        return Address_Null;

    Address kv = view_as<Address>(LoadFromAddress(g_pTRF_SavedLevelRestartSurvivorBotsCount + view_as<Address>(4), NumberType_Int32));
    if (!kv)
        return Address_Null;

    Address   ptr;
    char      value[128];
    ArrayList al_Kv = new ArrayList(2);
    for (int i; i < count; i++)
    {
        ptr = view_as<Address>(LoadFromAddress(kv + view_as<Address>(4 * i), NumberType_Int32));
        if (!ptr)
            continue;
        SDKCall(g_hTRF_KeyValues_GetString, ptr, value, sizeof value, "teamNumber", "0");
        if (StringToInt(value) != 2)
            continue;
        SDKCall(g_hTRF_KeyValues_GetString, ptr, value, sizeof value, "ModelName", "");
        al_Kv.Set(al_Kv.Push(g_aTRF_BotData.FindValue(ptr) == -1 ? (strcmp(value, model, false) == 0 ? 0 : 1) : strcmp(value, model, false) == 0 ? 2
                                                                                                                                                 : 3),
                  ptr, 1);
    }

    if (!al_Kv.Length)
        ptr = Address_Null;
    else
    {
        al_Kv.Sort(Sort_Ascending, Sort_Integer);
        ptr = al_Kv.Get(0, 1);
        if (al_Kv.Get(0, 0) < 2)
            g_aTRF_BotData.Push(ptr);
    }
    delete al_Kv;
    return ptr;
}

// ====================================================================================================
// 调试日志辅助
// ====================================================================================================

/**
 * 只在调试开关打开时输出日志。
 * 用法：TRFLog("[TRF] ...", 参数...);
 */
void TRFLog(const char[] fmt, any...)
{
    if (!g_bDebugLog)
        return;

    char buf[512];
    VFormat(buf, sizeof buf, fmt, 2);
    PrintToServer("%s", buf);
}

// ====================================================================================================
// 方案 C 辅助：存档独占
// ====================================================================================================

/** 该存档是否已在本次重启中被别的实体消费过 */
bool TRF_IsConsumed(Address ptr)
{
    for (int i = 0; i < g_iConsumedCount; i++)
        if (g_pConsumedSaves[i] == ptr)
            return true;
    return false;
}

/** 标记某份存档已被消费 */
void TRF_MarkConsumed(Address ptr)
{
    if (ptr == Address_Null)
        return;
    if (TRF_IsConsumed(ptr))
        return;
    if (g_iConsumedCount < 64)
        g_pConsumedSaves[g_iConsumedCount++] = ptr;
}

/**
 * 该存档是否被"在生还者阵营的在线玩家"预留
 *
 * 预留只对在场玩家生效；玩家离开生还者阵营（闲置/切旁观/掉线）后，
 * 其存档本次重启即为公共存档，可分配给其他实体。
 */
bool TRF_IsReservedByOnlineSurvivor(Address ptr)
{
    for (int k = 0; k < g_iPtrCount; k++)
    {
        if (g_pPtr[k] != ptr)
            continue;

        int uid = g_iReservedUid[k];
        if (uid <= 0)
            return false;

        int cl = GetClientOfUserId(uid);
        if (!cl || !IsClientInGame(cl) || GetClientTeam(cl) != 2)
            return false;    // 玩家不在生还者 → 预留失效，视为公共存档

        return true;
    }

    return false;
}

/**
 * 找一份"尚未被消费"的存档（优先角色相同，其次任意）。
 * 找不到返回 Address_Null。
 *
 * ★ 必须同时遍历两个来源：
 *     · SavedLevelRestartSurvivorBots（引擎重启 Bot 存档）
 *     · SavedPlayers（玩家存档）
 *   否则当"有存档的玩家不在场"时，他的存档在分配阶段已进入公共池，
 *   但这里查不到 → 第 4 个实体只能退回引擎的重复匹配（同一存档被用两次）。
 */
Address TRF_FindUnconsumedSave(int character)
{
    Address sameChar = Address_Null;
    Address anyChar  = Address_Null;

    // ---- 来源 0 / 1 统一扫描 ----
    int     sources[2];
    sources[0] = (g_pTRF_SavedLevelRestartSurvivorBotsCount != Address_Null)
                   ? LoadFromAddress(g_pTRF_SavedLevelRestartSurvivorBotsCount, NumberType_Int32)
                   : 0;
    sources[1] = (g_pSavedPlayersCount != Address_Null)
                   ? LoadFromAddress(g_pSavedPlayersCount, NumberType_Int32)
                   : 0;

    Address heads[2];
    heads[0] = (sources[0] > 0 && g_pTRF_SavedLevelRestartSurvivorBotsCount != Address_Null)
                 ? view_as<Address>(LoadFromAddress(
                     g_pTRF_SavedLevelRestartSurvivorBotsCount + view_as<Address>(4), NumberType_Int32))
                 : Address_Null;
    heads[1] = (sources[1] > 0 && g_pSavedPlayersCount != Address_Null)
                 ? view_as<Address>(LoadFromAddress(
                     g_pSavedPlayersCount + view_as<Address>(4), NumberType_Int32))
                 : Address_Null;

    for (int s = 0; s < 2 && sameChar == Address_Null; s++)
    {
        if (heads[s] == Address_Null)
            continue;

        for (int i = 0; i < sources[s]; i++)
        {
            Address ptr = view_as<Address>(LoadFromAddress(heads[s] + view_as<Address>(4 * i), NumberType_Int32));
            if (ptr == Address_Null) continue;
            if (TRF_IsConsumed(ptr)) continue;
            if (SDKCall(g_hSDK_KeyValues_GetInt, ptr, "teamNumber", 0) != 2) continue;
            if (TRF_IsReservedByOnlineSurvivor(ptr)) continue;    // 在场玩家的专属存档

            int ch = SDKCall(g_hSDK_KeyValues_GetInt, ptr, "character", -1);
            if (ch == character)
            {
                sameChar = ptr;
                break;
            }
            if (anyChar == Address_Null)
                anyChar = ptr;
        }
    }

    return (sameChar != Address_Null) ? sameChar : anyChar;
}

// ====================================================================================================
// 辅助函数：通过角色索引查找 Bot 存档数据（优先级同上）
// ====================================================================================================
Address TRF_FindBotDataByCharacter(int character)
{
    int count = LoadFromAddress(g_pTRF_SavedLevelRestartSurvivorBotsCount, NumberType_Int32);
    if (!count)
        return Address_Null;

    Address kv = view_as<Address>(LoadFromAddress(g_pTRF_SavedLevelRestartSurvivorBotsCount + view_as<Address>(4), NumberType_Int32));
    if (!kv)
        return Address_Null;

    Address   ptr;
    char      value[128];
    ArrayList al_Kv = new ArrayList(2);
    for (int i; i < count; i++)
    {
        ptr = view_as<Address>(LoadFromAddress(kv + view_as<Address>(4 * i), NumberType_Int32));
        if (!ptr)
            continue;
        SDKCall(g_hTRF_KeyValues_GetString, ptr, value, sizeof value, "teamNumber", "0");
        if (StringToInt(value) != 2)
            continue;
        SDKCall(g_hTRF_KeyValues_GetString, ptr, value, sizeof value, "character", "0");
        al_Kv.Set(al_Kv.Push(g_aTRF_BotData.FindValue(ptr) == -1 ? (StringToInt(value) == character ? 0 : 1) : StringToInt(value) == character ? 2
                                                                                                                                               : 3),
                  ptr, 1);
    }

    if (!al_Kv.Length)
        ptr = Address_Null;
    else
    {
        al_Kv.Sort(Sort_Ascending, Sort_Integer);
        ptr = al_Kv.Get(0, 1);
        if (al_Kv.Get(0, 0) < 2)
            g_aTRF_BotData.Push(ptr);
    }
    delete al_Kv;
    return ptr;
}

// 团灭重启：为"没有过渡数据"的生还者套用闲置存档的装备
//
//   ★ 引擎机制（CTerrorPlayer::TransitionRestore 反编译确认）：
//       团灭重启时，引擎按【(teamNumber, character)】在两份存档里查找：
//         g_SavedPlayers               （玩家存档）
//         g_SavedLevelRestartSurvivorBots（上一关 Bot 存档）
//       找到 → PlayerSaveData::Restore(save, entity) → 引擎自己重建全部装备；
//       找不到 → DevMsg("Failed to find transition data") → 什么都不做。
//
//   所以"没有对应角色存档"的生还者（例如上一关是 Bill、本关换成 Nick）永远拿不到装备。
//
//   ★ 本插件的做法（不改引擎逻辑，只改数据）：
//       在 CDirector::Restart 之前，把一份"闲置存档"的 character / ModelName
//       临时改写成该生还者当前的角色与模型 ——
//       于是引擎自己就能匹配到它，并走【和玩家完全相同的恢复路径】。
//       恢复完成后（Restart_Post）再把存档原值还原。
// ====================================================================================================

#define TRF_MAX_SAVED_ENTRIES 64

int     g_iRewrittenCount;
Address g_pRewrittenSave[TRF_MAX_SAVED_ENTRIES];
char    g_sRewrittenChar[TRF_MAX_SAVED_ENTRIES][8];
char    g_sRewrittenModel[TRF_MAX_SAVED_ENTRIES][128];

/** 找该角色、尚未分配的实体：无存档玩家优先，其次 Bot */
int     TRF_FindEntityForChar(int ch)
{
    for (int i = 1; i <= MaxClients; i++)
        if (g_iEntKind[i] == 1 && !g_bEntAssigned[i] && g_iEntChar[i] == ch)
            return i;

    for (int i = 1; i <= MaxClients; i++)
        if (g_iEntKind[i] == 2 && !g_bEntAssigned[i] && g_iEntChar[i] == ch)
            return i;

    return 0;
}

/** 找任意尚未分配的实体：无存档玩家优先，其次 Bot */
int TRF_FindAnyEntity()
{
    for (int i = 1; i <= MaxClients; i++)
        if (g_iEntKind[i] == 1 && !g_bEntAssigned[i])
            return i;

    for (int i = 1; i <= MaxClients; i++)
        if (g_iEntKind[i] == 2 && !g_bEntAssigned[i])
            return i;

    return 0;
}

/**
 * 团灭重启：三步分配存档。
 *
 * ① 有本人存档的玩家 → 拿自己的存档，并登记为"预留"
 * ② 其余存档 → 按角色匹配场上同角色实体（无存档玩家优先，其次 Bot）
 * ③ 仍剩余的存档 → 按顺序分给尚未分配的实体（无存档玩家优先，其次 Bot）
 * ④ 没分到存档的实体 → 不分配（引擎找不到匹配 → 按默认出生，只有手枪）
 *
 * ★ 分配的实现方式：把存档的 character / ModelName 改成目标实体的值，
 *   让引擎按角色匹配时命中它；实体本身的身份完全不变。
 */
void TRF_FillMissingBotEquipment()
{
    if (g_pTRF_SavedLevelRestartSurvivorBotsCount == Address_Null || g_pSavedPlayersCount == Address_Null)
        return;

    g_iRewrittenCount = 0;
    g_iPtrCount       = 0;

    // ---------- 1. 收集全部存档 ----------
    int     cnt       = LoadFromAddress(g_pTRF_SavedLevelRestartSurvivorBotsCount, NumberType_Int32);
    Address arr       = (cnt > 0)
                          ? view_as<Address>(LoadFromAddress(g_pTRF_SavedLevelRestartSurvivorBotsCount + view_as<Address>(4), NumberType_Int32))
                          : Address_Null;
    for (int i = 0; arr != Address_Null && i < cnt && g_iPtrCount < TRF_MAX_PTR; i++)
    {
        Address ptr = view_as<Address>(LoadFromAddress(arr + view_as<Address>(4 * i), NumberType_Int32));
        if (ptr == Address_Null) continue;
        if (SDKCall(g_hSDK_KeyValues_GetInt, ptr, "teamNumber", 0) != 2) continue;

        g_pPtr[g_iPtrCount]     = ptr;
        g_iPtrChar[g_iPtrCount] = SDKCall(g_hSDK_KeyValues_GetInt, ptr, "character", 8);
        g_iPtrUid[g_iPtrCount]  = SDKCall(g_hSDK_KeyValues_GetInt, ptr, "userID", 0);
        g_iPtrSrc[g_iPtrCount]  = 0;
        g_iPtrCount++;
    }

    cnt = LoadFromAddress(g_pSavedPlayersCount, NumberType_Int32);
    arr = (cnt > 0)
            ? view_as<Address>(LoadFromAddress(g_pSavedPlayersCount + view_as<Address>(4), NumberType_Int32))
            : Address_Null;
    for (int i = 0; arr != Address_Null && i < cnt && g_iPtrCount < TRF_MAX_PTR; i++)
    {
        Address ptr = view_as<Address>(LoadFromAddress(arr + view_as<Address>(4 * i), NumberType_Int32));
        if (ptr == Address_Null) continue;
        if (SDKCall(g_hSDK_KeyValues_GetInt, ptr, "teamNumber", 0) != 2) continue;

        g_pPtr[g_iPtrCount]     = ptr;
        g_iPtrChar[g_iPtrCount] = SDKCall(g_hSDK_KeyValues_GetInt, ptr, "character", 8);
        g_iPtrUid[g_iPtrCount]  = SDKCall(g_hSDK_KeyValues_GetInt, ptr, "userID", 0);
        g_iPtrSrc[g_iPtrCount]  = 1;
        g_iPtrCount++;
    }

    // ---------- 2. 分类实体 ----------
    for (int i = 1; i <= MaxClients; i++)
    {
        g_iEntChar[i]     = -1;
        g_iEntKind[i]     = 3;
        g_bEntAssigned[i] = false;

        if (!IsClientInGame(i) || GetClientTeam(i) != 2)
            continue;

        int ch = GetEntProp(i, Prop_Send, "m_survivorCharacter");
        if (ch < 0 || ch >= 8)
            continue;

        g_iEntChar[i] = ch;

        bool isBot    = IsFakeClient(i);
        int  uid      = isBot ? 0 : GetClientUserId(i);

        bool hasOwn   = false;
        for (int k = 0; k < g_iPtrCount; k++)
        {
            if (g_iPtrSrc[k] == 1 && uid > 0 && g_iPtrUid[k] == uid)
            {
                hasOwn = true;
                break;
            }
        }

        g_iEntKind[i] = isBot ? 2 : (hasOwn ? 0 : 1);

        TRFLog("[TRF] 分配：场上[%d] %s char=%d uid=%d 类型=%s",
               i, isBot ? "bot" : "玩家", ch, uid,
               isBot ? "Bot" : (hasOwn ? "有本人存档" : "无存档玩家"));
    }

    for (int k = 0; k < g_iPtrCount; k++)
    {
        g_iAssignEntity[k] = 0;
        g_iReservedUid[k]  = 0;
    }

    // ---------- 3. 三步分配 ----------
    // ① 有本人存档的玩家
    for (int k = 0; k < g_iPtrCount; k++)
    {
        if (g_iPtrSrc[k] != 1)
            continue;

        int uid = g_iPtrUid[k];
        if (uid <= 0)
            continue;

        int cl = GetClientOfUserId(uid);
        if (!cl || !IsClientInGame(cl) || GetClientTeam(cl) != 2)
        {
            // ★ 该存档的玩家本次重启不在生还者阵营（闲置 / 切旁观 / 掉线）
            //   → 不预留，临时放入公共池，可分配给其他实体。
            g_iAssignEntity[k] = 0;
            g_iReservedUid[k]  = 0;

            TRFLog("[TRF] 公共池：ptr=%d 的玩家 uid=%d 不在生还者阵营，本次重启转为公共存档",
                   view_as<int>(g_pPtr[k]), uid);
            continue;
        }

        g_iAssignEntity[k] = cl;
        g_iReservedUid[k]  = uid;
        g_bEntAssigned[cl] = true;

        TRFLog("[TRF] 分配①：玩家[%d](uid=%d) ← 自己的存档 ptr=%d char=%d",
               cl, uid, view_as<int>(g_pPtr[k]), g_iPtrChar[k]);
    }

    // ② 同角色优先
    for (int k = 0; k < g_iPtrCount; k++)
    {
        if (g_iAssignEntity[k] != 0)
            continue;

        int pick = TRF_FindEntityForChar(g_iPtrChar[k]);
        if (pick)
        {
            g_iAssignEntity[k]   = pick;
            g_bEntAssigned[pick] = true;
            TRFLog("[TRF] 分配②：%s[%d] char=%d ← 同角色存档 ptr=%d",
                   IsFakeClient(pick) ? "bot" : "玩家", pick, g_iEntChar[pick], view_as<int>(g_pPtr[k]));
        }
    }

    // ③ 剩余按顺序
    for (int k = 0; k < g_iPtrCount; k++)
    {
        if (g_iAssignEntity[k] != 0)
            continue;

        int pick = TRF_FindAnyEntity();
        if (pick)
        {
            g_iAssignEntity[k]   = pick;
            g_bEntAssigned[pick] = true;
            TRFLog("[TRF] 分配③：%s[%d] char=%d ← 剩余存档 ptr=%d(原char=%d)",
                   IsFakeClient(pick) ? "bot" : "玩家", pick, g_iEntChar[pick],
                   view_as<int>(g_pPtr[k]), g_iPtrChar[k]);
        }
        else
        {
            TRFLog("[TRF] 分配③：存档 ptr=%d(原char=%d) 没有可分配的实体，闲置",
                   view_as<int>(g_pPtr[k]), g_iPtrChar[k]);
        }
    }

    // ---------- 4. 应用：改写 character / ModelName ----------
    for (int k = 0; k < g_iPtrCount; k++)
    {
        int cl = g_iAssignEntity[k];
        if (!cl)
            continue;

        if (g_iRewrittenCount >= TRF_MAX_SAVED_ENTRIES)
            break;

        char tmp[128];
        if (!TRF_GetSurvivorModel(cl, g_iEntChar[cl], tmp, sizeof tmp))
            continue;

        SDKCall(g_hTRF_KeyValues_GetString, g_pPtr[k], g_sRewrittenChar[g_iRewrittenCount],
                sizeof g_sRewrittenChar[], "character", "8");
        SDKCall(g_hTRF_KeyValues_GetString, g_pPtr[k], g_sRewrittenModel[g_iRewrittenCount],
                sizeof g_sRewrittenModel[], "ModelName", "");
        g_pRewrittenSave[g_iRewrittenCount] = g_pPtr[k];

        SDKCall(g_hSDK_KeyValues_SetInt, g_pPtr[k], "character", g_iEntChar[cl]);
        SDKCall(g_hTRF_KeyValues_SetString, g_pPtr[k], "ModelName", tmp);

        g_iRewrittenCount++;
    }

    // ---------- 5. 未分配实体 ----------
    for (int i = 1; i <= MaxClients; i++)
    {
        if (g_iEntKind[i] == 3 || g_bEntAssigned[i])
            continue;

        TRFLog("[TRF] 分配：%s[%d] char=%d 没有分到存档 → 按默认出生（只有手枪）",
               IsFakeClient(i) ? "bot" : "玩家", i, g_iEntChar[i]);
    }

    TRFLog("[TRF] 分配完成：存档=%d 份，已分配=%d 份，改写=%d 份",
           g_iPtrCount, g_iRewrittenCount, g_iRewrittenCount);
}

void TRF_RestoreRewrittenSaves()
{
    for (int k = 0; k < g_iRewrittenCount; k++)
    {
        if (g_pRewrittenSave[k] == Address_Null) continue;
        SDKCall(g_hSDK_KeyValues_SetInt, g_pRewrittenSave[k], "character", StringToInt(g_sRewrittenChar[k]));
        SDKCall(g_hTRF_KeyValues_SetString, g_pRewrittenSave[k], "ModelName", g_sRewrittenModel[k]);
        g_pRewrittenSave[k] = Address_Null;
    }
    if (g_iRewrittenCount > 0)
        TRFLog("[TRF] 团灭重启补装备：已还原 %d 份存档的 character / ModelName", g_iRewrittenCount);
    g_iRewrittenCount = 0;
}

void TRF_ResetMapState()
{
    g_bTRF_OnRestart = false;
    if (g_mpTRF_RestoreByUserId != null)
        g_mpTRF_RestoreByUserId.Disable();

    g_pTRF_This = Address_Null;
    g_pTRF_Data = Address_Null;
    g_eTRF_SavedData.ModelName[0] = '\0';
    g_eTRF_SavedData.character[0] = '\0';

    if (g_aTRF_BotData != null)
        g_aTRF_BotData.Clear();

    for (int i = 0; i < g_iConsumedCount && i < sizeof(g_pConsumedSaves); i++)
        g_pConsumedSaves[i] = Address_Null;
    g_iConsumedCount = 0;

    for (int i = 0; i < g_iPtrCount && i < TRF_MAX_PTR; i++)
    {
        g_pPtr[i]          = Address_Null;
        g_iPtrChar[i]      = 0;
        g_iPtrUid[i]       = 0;
        g_iPtrSrc[i]       = 0;
        g_iAssignEntity[i] = 0;
        g_iReservedUid[i]  = 0;
    }
    g_iPtrCount = 0;

    for (int i = 0; i < g_iRewrittenCount && i < TRF_MAX_SAVED_ENTRIES; i++)
    {
        g_pRewrittenSave[i]     = Address_Null;
        g_sRewrittenChar[i][0]  = '\0';
        g_sRewrittenModel[i][0] = '\0';
    }
    g_iRewrittenCount = 0;

    for (int i = 0; i <= MaxClients; i++)
    {
        g_iEntChar[i]     = -1;
        g_iEntKind[i]     = 3;
        g_bEntAssigned[i] = false;
    }
}

void InitGameDataTransitionFix()
{
    GameData hGameData = new GameData("l4d2_restart_equipment_manager");
    if (!hGameData)
    {
        SetFailState("无法加载 gamedata/l4d2_restart_equipment_manager.txt");
        return;
    }

    g_pSavedPlayersCount = hGameData.GetAddress("SavedPlayersCount");
    if (!g_pSavedPlayersCount)
        SetFailState("找不到地址：\"SavedPlayersCount\"");

    g_pTRF_SavedLevelRestartSurvivorBotsCount = hGameData.GetAddress("SavedLevelRestartSurvivorBotsCount");
    if (!g_pTRF_SavedLevelRestartSurvivorBotsCount)
        SetFailState("找不到地址：\"SavedLevelRestartSurvivorBotsCount\"");

    StartPrepSDKCall(SDKCall_Raw);
    if (!PrepSDKCall_SetFromConf(hGameData, SDKConf_Signature, "KeyValues::GetInt"))
        SetFailState("找不到签名：\"KeyValues::GetInt\"");
    PrepSDKCall_AddParameter(SDKType_String, SDKPass_Pointer);
    PrepSDKCall_AddParameter(SDKType_PlainOldData, SDKPass_Plain);
    PrepSDKCall_SetReturnInfo(SDKType_PlainOldData, SDKPass_Plain);
    if (!(g_hSDK_KeyValues_GetInt = EndPrepSDKCall()))
        SetFailState("创建 SDKCall 失败：\"KeyValues::GetInt\"");

    StartPrepSDKCall(SDKCall_Raw);
    if (!PrepSDKCall_SetFromConf(hGameData, SDKConf_Signature, "KeyValues::GetString"))
        SetFailState("找不到签名：\"KeyValues::GetString\"");
    PrepSDKCall_AddParameter(SDKType_String, SDKPass_Pointer);
    PrepSDKCall_AddParameter(SDKType_String, SDKPass_Pointer);
    PrepSDKCall_SetReturnInfo(SDKType_String, SDKPass_Pointer);
    if (!(g_hTRF_KeyValues_GetString = EndPrepSDKCall()))
        SetFailState("创建 SDKCall 失败：\"KeyValues::GetString\"");

    StartPrepSDKCall(SDKCall_Raw);
    if (!PrepSDKCall_SetFromConf(hGameData, SDKConf_Signature, "KeyValues::SetString"))
        SetFailState("找不到签名：\"KeyValues::SetString\"");
    PrepSDKCall_AddParameter(SDKType_String, SDKPass_Pointer);
    PrepSDKCall_AddParameter(SDKType_String, SDKPass_Pointer);
    if (!(g_hTRF_KeyValues_SetString = EndPrepSDKCall()))
        SetFailState("创建 SDKCall 失败：\"KeyValues::SetString\"");

    StartPrepSDKCall(SDKCall_Raw);
    if (!PrepSDKCall_SetFromConf(hGameData, SDKConf_Signature, "KeyValues::SetInt"))
        SetFailState("找不到签名：\"KeyValues::SetInt\"");
    PrepSDKCall_AddParameter(SDKType_String, SDKPass_Pointer);
    PrepSDKCall_AddParameter(SDKType_PlainOldData, SDKPass_Plain);
    if (!(g_hSDK_KeyValues_SetInt = EndPrepSDKCall()))
        SetFailState("创建 SDKCall 失败：\"KeyValues::SetInt\"");

    TRF_InitPatchs(hGameData);
    TRF_SetupDetours(hGameData);

    delete hGameData;
}

void TRF_SetupDetours(GameData hGameData = null)
{
    DynamicDetour dDetour = DynamicDetour.FromConf(hGameData, "DD::CDirector::Restart");
    if (!dDetour)
        SetFailState("无法创建 DynamicDetour \"DD::CDirector::Restart\"");
    dDetour.Enable(Hook_Pre, TRF_CDirector_Restart_Pre);
    dDetour.Enable(Hook_Post, TRF_CDirector_Restart_Post);

    dDetour = DynamicDetour.FromConf(hGameData, "DD::CTerrorPlayer::TransitionRestore");
    if (!dDetour)
        SetFailState("无法创建 DynamicDetour \"DD::CTerrorPlayer::TransitionRestore\"");
    dDetour.Enable(Hook_Pre, TRF_CTerrorPlayer_TransitionRestore_Pre);
    dDetour.Enable(Hook_Post, TRF_CTerrorPlayer_TransitionRestore_Post);

    dDetour = DynamicDetour.FromConf(hGameData, "DD::PlayerSaveData::Restore");
    if (!dDetour)
        SetFailState("无法创建 DynamicDetour \"DD::PlayerSaveData::Restore\"");
    dDetour.Enable(Hook_Pre, TRF_PlayerSaveData_Restore_Pre);
    dDetour.Enable(Hook_Post, TRF_PlayerSaveData_Restore_Post);

}

void TChat(int client, const char[] prefix, const char[] phrase)
{
    char body[254];
    char line[300];
    char pfx[64];
    SetGlobalTransTarget(client);
    BuildPrefix(prefix, pfx, sizeof(pfx));
    Format(body, sizeof(body), "%t", phrase);
    Format(line, sizeof(line), "%s%s", pfx, body);
    CPrintToChat(client, "%s", line);
}

void BuildPrefix(const char[] prefix, char[] out, int maxlen)
{
    if (StrEqual(prefix, "PrefixHint"))
        Format(out, maxlen, "\x04%t\x05", "PrefixHint");
    else
        Format(out, maxlen, "%s", prefix);
}
