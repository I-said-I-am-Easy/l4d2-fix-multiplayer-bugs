// ====================================================================================================
// 插件名称：All_round_survivor_identity_select（生还者角色身份选择）
// 插件版本：1.0.0
// 注意事项：使用和二次分发本插件时，请遵守原插件作者的许可。
// 功能模块一览：
//   1. 角色池拓展 — 依赖 l4d2_survivor_set_manager（引擎索引池由该插件统一管理）
//   2. sm_csm 自选角色 — 玩家通过菜单选择扮演的生还者角色（sm_setleast 已拆分到 l4d2_survivor_identity_setleast）
//   3. 角色重复交换 — 选择已被占用的角色时，与 Bot 直接交换或向玩家发送交换申请
//   （电击器修复、过渡 Bot 提前恢复、团灭重启装备接管已拆分为独立插件）
//
// 提取来源：l4d2_character_manager（角色池拓展）、survivor_chat_select（8角色共存）
// 建议配合：l4d_survivor_identity_fix
// ====================================================================================================
#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <colors>
#include <adminmenu>
#include <dhooks>
#include <left4dhooks>
#include <sdktools>
#include <l4d2_survivor_set>

// ====================================================================================================
// 模块目录
// ====================================================================================================
// 一、插件基础信息与全局变量（宏定义、ConVar、全局状态、交换系统变量）
// 二、标准回调（OnPluginStart/End、AskPluginLoad2、Gamedata 初始化）
// 三、CVar 变更回调与缓存（OnPluginEnableChanged、CvarChanged、GetCvars）
// 四、管理员菜单（OnAdminMenuReady、ItemHandler、ShowMenuAdmin）
// 五、玩家选角指令与菜单（cmdCsm、Csm_MenuHandler、cmdCsc、GetModelIndex）
// 六、角色分组与冲突检测（GetCharacterGroup、IsGroupOccupied、GetGroupConflictMessage）
// 七、选角权限检查（CanUse — 管理员/阵营/状态/重复/异代/跨组 综合判断）
// 八、角色设置与状态辅助（SetCharacter、IsGettingUp、IsPinned、IsClientInSafeArea）
// 九、地图与配置回调（OnMapStart、OnConfigsExecuted、GetSurvivorSetMap、umSayText2）
// 十、事件回调（Event_RoundStart、Event_PlayerTeam、Event_PlayerDeath、Event_PlayerLeftStartArea）
// 十一、角色交换系统（StartSwapFlow、Swap_FindOccupant、Swap_GetEffectiveClient、Swap_Perform、
//     Swap_ShowBotConfirmMenu、Swap_ShowPlayerRequestMenu、Swap_ShowTargetResponseMenu、
//     Swap_BotConfirmHandler、Swap_PlayerRequestHandler、Swap_TargetResponseHandler、
//     Timer_SwapTimeout、Swap_CancelIfTargetLeft、Swap_IsInCooldown、Swap_SetCooldown）
// 十二、（已拆分）电击器修复 → l4d2_defibrillator_fix
// 十三、（已拆分）过渡 Bot 提前恢复 → l4d2_transition_wrest_fix
//       （已拆分）团灭重启装备接管 → l4d2_restart_equipment_manager
// ====================================================================================================

// ====================================================================================================
// 插件基础信息
// ====================================================================================================
#define PLUGIN_NAME        "All_round_survivor_identity_select"
#define PLUGIN_AUTHOR      "DeatChaos25, Mi123456 & Merudo, Lux, SilverShot, $atanic $pirit, Easy | DeepSeek"
#define PLUGIN_DESCRIPTION "生还者角色身份选择"
#define PLUGIN_VERSION     "1.0.0"
#define PLUGIN_URL         "https://forums.alliedmods.net/showthread.php?p=2399163#post2399163"
#define GAMEDATA_IDENTITY  "All_round_survivor_identity_select"
#define DEBUG              0

// ====================================================================================================
// 全局句柄 - Survivor Chat Select 模块
// ====================================================================================================
Handle        g_hSDK_CTerrorGameRules_GetMissionInfo;    // 获取当前任务信息
Handle        g_hSDK_KeyValues_GetInt;                   // KeyValues 读取整型值

StringMap     g_smSurModels;    // 生还者模型路径与索引的映射表
TopMenu       g_TopMenu;        // 管理员顶部菜单句柄

// ====================================================================================================
// ConVar 变量
// ====================================================================================================
ConVar        g_cAdminFlags;           // 允许使用 csm 命令的管理员权限标识
ConVar        g_cPrecacheAllSur;       // 预缓存所有生还者模型（引用原版 CVar）
ConVar        g_cIdentityRepeat;       // 是否禁止角色重复选择
ConVar        g_cBlockCrossGen;        // 是否禁止切换异代角色（1=一代地图禁二代角色，二代地图禁一代角色；0=关闭）
ConVar        g_cPluginEnable;         // sm_csm 玩家自选角色开关
ConVar        g_cSafeAreaOnly;         // 是否限制仅在安全区内使用 csm
ConVar        g_cDebugLog;             // 调试日志开关
StringMap     g_smSwapCooldown;    // 交换申请冷却表：key="requesterUserId:targetUserId", value=过期时间戳

// ====================================================================================================
// 全局整型变量
// ====================================================================================================
int           g_iCanUseState;                // 权限检查返回状态（0=可用，1=临时不可用，2=完全不可用，3=角色直接重复-走交换流程）
int           g_iSwapRequesterUserId;        // 当前待处理交换申请的发起者 UserID
int           g_iSwapTargetUserId;           // 当前待处理交换申请的目标 UserID
int           g_iSwapMenuTargetUserId;       // 当前交换确认菜单关联的目标 UserID（Bot 或玩家）
bool          g_bInSwap[MAXPLAYERS + 1];     // 标记玩家是否正在进行交换事务（申请中或被申请中）
Handle        g_hSwapTimeoutTimer = null;    // 交换申请15秒超时定时器
int           g_iAdminFlags;                 // 解析后的管理员权限标识
int           g_iOrignalSet;                 // 当前地图原始 survivor_set 值（1=一代，2=二代）

// ====================================================================================================
// 全局布尔变量
// ====================================================================================================
bool          g_bBlockUserMsg;             // 是否拦截用户改名消息
bool          g_bIdentityRepeat;           // 标记：是否禁止角色重复

// ====================================================================================================
// 生还者名称与模型路径数组
// ====================================================================================================
static const char  g_sSurNames[][] = {
    "Nick",
    "Rochelle",
    "Coach",
    "Ellis",
    "Bill",
    "Zoey",
    "Francis",
    "Louis",
};

static const char g_sSurModels[][] = {
    "models/survivors/survivor_gambler.mdl",
    "models/survivors/survivor_producer.mdl",
    "models/survivors/survivor_coach.mdl",
    "models/survivors/survivor_mechanic.mdl",
    "models/survivors/survivor_namvet.mdl",
    "models/survivors/survivor_teenangst.mdl",
    "models/survivors/survivor_biker.mdl",
    "models/survivors/survivor_manager.mdl"
};

// ====================================================================================================
// 插件信息结构
// ====================================================================================================
public Plugin myinfo =
{
    name        = PLUGIN_NAME,
    author      = PLUGIN_AUTHOR,
    description = PLUGIN_DESCRIPTION,
    version     = PLUGIN_VERSION,
    url         = PLUGIN_URL
};

// ====================================================================================================
// 插件加载前检查
// 仅支持 Left 4 Dead 2 引擎
// ====================================================================================================
public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int err_max)
{
    if (GetEngineVersion() != Engine_Left4Dead2)
    {
        strcopy(error, err_max, "Plugin only supports Left 4 Dead 2");
        return APLRes_SilentFailure;
    }
    return APLRes_Success;
}

// ====================================================================================================
// 插件启动初始化
// ====================================================================================================
public void OnPluginStart()
{
    LoadTranslations("All_round_survivor_identity_select.phrases");

    // 初始化 Survivor Chat Select 所需的 GameData 与 SDKCall
    InitGameDataSCS();
    g_smSurModels    = new StringMap();
    g_smSwapCooldown = new StringMap();
    HookUserMessage(GetUserMessageId("SayText2"), umSayText2, true);

    // 注册玩家聊天命令与管理员命令
    RegConsoleCmd("sm_csm", cmdCsm, "生还者玩家更换自己扮演的角色");

    // 创建本插件自定义 ConVar
    g_cPluginEnable      = CreateConVar("All_round_survivor_identity_select_enable", "1", " === 是否允许玩家使用 sm_csm 自选角色？（0：禁止玩家自选 | 1：允许玩家自选） === ", FCVAR_NOTIFY, true, 0.0, true, 1.0);
    g_cSafeAreaOnly      = CreateConVar("All_round_csm_safearea_only", "1", " === 是否限制玩家仅能在安全区内使用 csm 更换角色（0：全图可用 | 1：仅安全区可用） === ", FCVAR_NOTIFY, true, 0.0, true, 1.0);
    g_cIdentityRepeat    = CreateConVar("All_round_identity_repeat", "1", "=== 是否禁止生还者选择重复角色（0:允许重复角色 | 1:禁止重复角色） === ", FCVAR_NOTIFY, true, 0.0, true, 1.0);
    g_cBlockCrossGen     = CreateConVar("All_round_block_cross_generation", "1", "=== 是否禁止切换异代角色？（0：关闭此限制 | 1：一代地图禁止切换至二代角色，二代地图禁止切换至一代角色） === ", FCVAR_NOTIFY, true, 0.0, true, 1.0);
    g_cAdminFlags        = CreateConVar("All_round_csm_admin_flags", "", "=== 允许使用 csm 命令的权限标识（（参考 admin_levels.cfg），留空：所有人可用, z：仅root可以使用） === ", FCVAR_NOTIFY);
    g_cPrecacheAllSur    = FindConVar("precache_all_survivors");
    g_cDebugLog          = CreateConVar("All_round_survivor_identity_debug", "0", "=== 是否输出本插件的调试日志（0：否 | 1：是） === ", FCVAR_NOTIFY, true, 0.0, true, 1.0);

    // ★ jointeam 3 的处理已整体移除。
    //   原先的做法是"拦截并阻止"游戏原生处理，再手动加速硬直动画 ——
    //   那只是为了绕开"原生 jointeam3 会让角色身份变化"的问题。
    //   现在身份变化已由 l4d2_survivor_identity_manager 在出生期解决，
    //   因此不再拦截该命令，交回游戏原生处理。

    // 为各 CVar 添加变更钩子
    g_cPluginEnable.AddChangeHook(OnPluginEnableChanged);
    g_cSafeAreaOnly.AddChangeHook(CvarChanged);
    g_cIdentityRepeat.AddChangeHook(CvarChanged);
    g_cBlockCrossGen.AddChangeHook(CvarChanged);
    g_cAdminFlags.AddChangeHook(CvarChanged);
    g_cDebugLog.AddChangeHook(CvarChanged);

    //插件自动生成cfg
    AutoExecConfig(true, "All_round_survivor_identity_select");

    // 初始化管理员菜单
    TopMenu topmenu;
    if (LibraryExists("adminmenu") && ((topmenu = GetAdminTopMenu())))
        OnAdminMenuReady(topmenu);

    // 建立模型路径到索引的映射表
    for (int i; i < sizeof g_sSurModels; i++)
        g_smSurModels.SetValue(g_sSurModels[i], i);

    // ★ 事件钩子始终启用
    Toggle(true);

    // ★ 初始化缓存值。
    //   以前 GetCvars() 只在 cvar 变更回调里调用 —— 插件加载后若没有任何 cvar 被改过，
    //   所有 g_b* 缓存都保持默认 false，导致依赖它们的逻辑（例如团灭重启补装备）静默失效。
    GetCvars();
}

// ====================================================================================================
// 插件卸载清理
// ====================================================================================================
public void OnPluginEnd()
{
    // 关闭 Survivor Chat Select 的事件钩子与 Detour
    Toggle(false);

    // 清理交换申请冷却表
    delete g_smSwapCooldown;
}

public void OnAdminMenuReady(Handle topmenu)
{
    TopMenu tmenu = TopMenu.FromHandle(topmenu);
    if (tmenu == g_TopMenu)
        return;

    g_TopMenu              = tmenu;
    TopMenuObject category = g_TopMenu.FindCategory(ADMINMENU_PLAYERCOMMANDS);
    if (category != INVALID_TOPMENUOBJECT)
        g_TopMenu.AddItem("sm_csc", ItemHandler, category, "sm_csc", ADMFLAG_ROOT);
}

void ItemHandler(TopMenu topmenu, TopMenuAction action, TopMenuObject object_id, int param, char[] buffer, int maxlength)
{
    switch (action)
    {
        case TopMenuAction_DisplayOption:
        {
            SetGlobalTransTarget(param);
            Format(buffer, maxlength, "%t", "AdminMenuChangeModel");
        }
        case TopMenuAction_SelectOption:
            cmdCsc(param, 0);
    }
}

// ====================================================================================================
// 管理员菜单：选择目标玩家
// ====================================================================================================
Action cmdCsc(int client, int args)
{
    if (args) {}    // 显式使用，消除警告

    if (!client || !IsClientInGame(client))
        return Plugin_Handled;

    char info[32];
    char disp[MAX_NAME_LENGTH];
    Menu menu = new Menu(Csc_MenuHandler);
    TMenuTitle(menu, client, "SelectTarget");

    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || GetClientTeam(i) != 2)
            continue;

        FormatEx(info, sizeof info, "%d", GetClientUserId(i));
        FormatEx(disp, sizeof disp, "%s - %s", GetModelName(i), GetTrueName(i));
        menu.AddItem(info, disp);
    }

    menu.ExitBackButton = true;
    menu.Display(client, MENU_TIME_FOREVER);
    return Plugin_Handled;
}

// ====================================================================================================
// 获取玩家真实显示名称（含闲置状态标识）
// ====================================================================================================
char[] GetTrueName(int client)
{
    char sName[32];
    int  Bot = IsClientIdle(client);

    if (Bot != 0)
        FormatEx(sName, sizeof(sName), "闲置:%N", Bot);
    else
        GetClientName(client, sName, sizeof(sName));

    return sName;
}

// ====================================================================================================
// 获取玩家当前模型对应的角色名称
// ====================================================================================================
char[] GetModelName(int client)
{
    int  idx = GetModelIndex(client);
    char model[31];
    strcopy(model, sizeof model, idx == -1 ? "未知" : g_sSurNames[idx]);
    return model;
}

// ====================================================================================================
// 根据模型路径快速判断角色索引
// 通过模型路径第 29 位字符特征进行匹配
// ====================================================================================================
int GetModelIndex(int client)
{
    int  idx = -1;
    char model[31];
    GetClientModel(client, model, sizeof model);
    switch (model[29])
    {
        case 'b': idx = 0;    // gambler -> Nick
        case 'd': idx = 1;    // producer -> Rochelle
        case 'c': idx = 2;    // coach -> Coach
        case 'h': idx = 3;    // mechanic -> Ellis
        case 'v': idx = 4;    // namvet -> Bill
        case 'n': idx = 5;    // teenangst -> Zoey
        case 'e': idx = 6;    // biker -> Francis
        case 'a': idx = 7;    // manager -> Louis
    }
    return idx;
}

// ====================================================================================================
// 管理员菜单：目标玩家选择后的回调
// ====================================================================================================
int Csc_MenuHandler(Menu menu, MenuAction action, int client, int param2)
{
    switch (action)
    {
        case MenuAction_Select:
        {
            char item[32];
            menu.GetItem(param2, item, sizeof item);
            ShowMenuAdmin(client, item);
        }
        case MenuAction_Cancel:
        {
            if (param2 == MenuCancel_ExitBack && g_TopMenu != null)
                g_TopMenu.Display(client, TopMenuPosition_LastCategory);
        }
        case MenuAction_End:
            delete menu;
    }
    return 0;
}

// ====================================================================================================
// 管理员菜单：角色选择界面
// ====================================================================================================
void ShowMenuAdmin(int client, char[] item)
{
    Menu menu = new Menu(ShowMenuAdmin_MenuHandler);
    TMenuTitle(menu, client, "Character");
    menu.AddItem(item, "Nick");
    menu.AddItem(item, "Rochelle");
    menu.AddItem(item, "Coach");
    menu.AddItem(item, "Ellis");
    menu.AddItem(item, "Bill");
    menu.AddItem(item, "Zoey");
    menu.AddItem(item, "Francis");
    menu.AddItem(item, "Louis");
    menu.ExitBackButton = true;
    menu.Display(client, MENU_TIME_FOREVER);
}

// ====================================================================================================
// 管理员菜单：角色选择后的处理
// ====================================================================================================
int ShowMenuAdmin_MenuHandler(Menu menu, MenuAction action, int client, int param2)
{
    switch (action)
    {
        case MenuAction_Select:
        {
            if (param2 >= 0 && param2 <= 7)
            {
                char item[32];
                menu.GetItem(param2, item, sizeof item);
                int target = GetClientOfUserId(StringToInt(item));

                // ★ 目标可能已经离开服务器（GetClientOfUserId 返回 0）
                //   或不在生还者阵营 —— 直接跳过，避免把无效索引传下去
                if (target <= 0 || target > MaxClients || !IsClientInGame(target))
                {
                    TChat(client, "PrefixHint", "TargetGoneAdmin");
                    return 0;
                }

                // ★ 判据与本插件其余功能保持一致：
                //   "仍在生还者阵营" = 生还者队伍，或旁观但仍附属着一台生还者 Bot。
                //   旁观且没有附属 Bot（= 已离开生还者阵营）或感染者，都不允许修改。
                int  targetTeam     = GetClientTeam(target);
                bool inSurvivorCamp = (targetTeam == 2 || iGetBotOfIdlePlayer(target) != 0);

                if (!inSurvivorCamp)
                {
                    if (targetTeam == 3)
                        TChat(client, "PrefixHint", "TargetLeftTeamInfected");
                    else
                        TChat(client, "PrefixHint", "TargetLeftTeamSpectator");
                    return 0;
                }

                // ★ 管理员操作不受限制：跳过阵营/存活/安全区等校验
                SetCharacter(client, target, true, true, param2, param2, true);

                // 若禁止重复，则广播管理员强制修改警告
                if (g_bIdentityRepeat && target > 0 && IsClientInGame(target))
                {
                    char sAdminName[MAX_NAME_LENGTH];
                    char sTargetName[MAX_NAME_LENGTH];
                    GetClientName(client, sAdminName, sizeof(sAdminName));
                    GetClientName(target, sTargetName, sizeof(sTargetName));

                    TChatAllSS("PrefixWarning", "AdminChanged", sAdminName, sTargetName);
                }
            }
        }
        case MenuAction_End:
            delete menu;
    }
    return 0;
}

// ====================================================================================================
// sm_csm 自选角色开关变更回调
// 仅控制玩家是否可使用 sm_csm 自选角色，不影响其他功能
// ====================================================================================================
void OnPluginEnableChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
    GetCvars();    // 当 transition_restore_fix_enabled=2 时，联动更新过渡修复开关
    if (g_cPluginEnable.BoolValue)
        if (g_cDebugLog.BoolValue) PrintToServer("[SurvivorIdentity] 玩家角色自选(sm_csm)已开启。");
    else
        if (g_cDebugLog.BoolValue) PrintToServer("[SurvivorIdentity] 玩家角色自选(sm_csm)已关闭，其余功能正常运行。");

}

// ====================================================================================================
// 玩家命令：sm_csm 打开角色选择菜单
// ====================================================================================================
Action cmdCsm(int client, int args)
{
    if (!g_cPluginEnable.BoolValue)
    {
        if (client > 0 && IsClientInGame(client))
            TChat(client, "PrefixHint", "SelfSelectOff");
        return Plugin_Handled;
    }

    if (!client || !IsClientInGame(client))
        return Plugin_Handled;

    if (!CanUse(client))
        return Plugin_Handled;

    Menu menu = new Menu(Csm_MenuHandler);
    TMenuTitle(menu, client, "SelectCharacter");
    menu.AddItem("0", "Nick");
    menu.AddItem("1", "Rochelle");
    menu.AddItem("2", "Coach");
    menu.AddItem("3", "Ellis");
    menu.AddItem("4", "Bill");
    menu.AddItem("5", "Zoey");
    menu.AddItem("6", "Francis");
    menu.AddItem("7", "Louis");
    menu.ExitBackButton = true;
    menu.Display(client, MENU_TIME_FOREVER);
    return Plugin_Handled;
}

// ====================================================================================================
// 玩家菜单选择回调
// ====================================================================================================
int Csm_MenuHandler(Menu menu, MenuAction action, int client, int param2)
{
    switch (action)
    {
        case MenuAction_Select:
        {
            // 安全区域限制：仅安全区可用时，离开安全区域后禁止更换角色
            if (g_cSafeAreaOnly.BoolValue && !IsClientInSafeArea(client))
            {
                TChat(client, "PrefixHint", "SafeZoneLock");
                return 0;
            }

            if (param2 >= 0 && param2 <= 7)
                if (CanUse(client, _, param2))
                    SetCharacter(client, client, false, false, param2, param2);
                else if (g_iCanUseState == 1)
                    cmdCsm(client, 0);
                else if (g_iCanUseState == 3)
                    StartSwapFlow(client, param2);
        }
        case MenuAction_End:
            delete menu;
    }
    return 0;
}

// ====================================================================================================
// 角色分组检测（用于 L4D1 地图跨组切换限制）
// 在 L4D1 地图中，二代角色与一代角色共享同一组索引：
//   A组: Nick(0) / Bill(4)
//   B组: Rochelle(1) / Zoey(5)
//   C组: Coach(2) / Louis(7)
//   D组: Ellis(3) / Francis(6)
// ====================================================================================================

/**
 * 获取角色所属组编号
 */
int GetCharacterGroup(int index)
{
    switch (index)
    {
        case 0, 4: return 0;
        case 1, 5: return 1;
        case 2, 7: return 2;
        case 3, 6: return 3;
    }
    return -1;
}

/**
 * 检查目标组是否已被占用（组内任一角色被扮演即算占用）
 */
bool IsGroupOccupied(int group, int excludeClient)
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (i == excludeClient || !IsClientInGame(i)) continue;
        if (GetClientTeam(i) != 2) continue;
        int idx = GetModelIndex(i);
        if (idx == -1) continue;
        if (GetCharacterGroup(idx) == group)
            return true;
    }
    return false;
}

/**
 * 获取跨组切换冲突时的提示信息
 */
void SendGroupConflictMessage(int client, int index)
{
    switch (index)
    {
        case 0, 4: TChatSS(client, "PrefixHint", "GroupConflict", "Nick", "Bill");
        case 1, 5: TChatSS(client, "PrefixHint", "GroupConflict", "Rochelle", "Zoey");
        case 2, 7: TChatSS(client, "PrefixHint", "GroupConflict", "Coach", "Louis");
        case 3, 6: TChatSS(client, "PrefixHint", "GroupConflict", "Ellis", "Francis");
        default:  TChat(client, "PrefixHint", "GroupConflictGeneric");
    }
}

// ====================================================================================================
// 权限与状态检查
// 综合判断玩家是否允许使用角色切换功能
// ====================================================================================================
bool CanUse(int client, bool checkAdmin = true, int index = -1)
{
    // 管理员权限检查
    if (checkAdmin && !CheckCommandAccess(client, "", g_iAdminFlags))
    {
        TChat(client, "PrefixHint", "AdminOnlyMenu");
        g_iCanUseState = 2;
        return false;
    }

    // 旁观者检查（未闲置）
    if (GetClientTeam(client) == 1 && iGetBotOfIdlePlayer(client) == 0)
    {
        TChat(client, "PrefixHint", "SpectatorNoCommand");
        g_iCanUseState = 2;
        return false;
    }

    // 按队伍进行状态检查
    switch (GetClientTeam(client))
    {
        case 1:    //  spectator / 闲置
        {
            int iBot = iGetBotOfIdlePlayer(client);
            if (iBot != 0)
            {
                if (!IsPlayerAlive(iBot))
                {
                    TChat(client, "PrefixHint", "DeadNoCommand");
                    g_iCanUseState = 2;
                    return false;
                }
                if (L4D_IsPlayerStaggering(iBot))
                {
                    TChat(client, "PrefixHint", "StunnedNoCommand");
                    g_iCanUseState = 1;
                    return false;
                }
                if (IsGettingUp(iBot))
                {
                    TChat(client, "PrefixHint", "GettingUpNoCommand");
                    g_iCanUseState = 1;
                    return false;
                }
                if (IsPinned(iBot))
                {
                    TChat(client, "PrefixHint", "PinnedNoCommand");
                    g_iCanUseState = 1;
                    return false;
                }
            }
        }
        case 2:    // 生还者
        {
            if (!IsPlayerAlive(client))
            {
                TChat(client, "PrefixHint", "DeadNoCommand");
                g_iCanUseState = 2;
                return false;
            }
            if (L4D_IsPlayerStaggering(client))
            {
                TChat(client, "PrefixHint", "StunnedNoCommand");
                g_iCanUseState = 1;
                return false;
            }
            if (IsGettingUp(client))
            {
                TChat(client, "PrefixHint", "GettingUpNoCommand");
                g_iCanUseState = 1;
                return false;
            }
            if (IsPinned(client))
            {
                TChat(client, "PrefixHint", "PinnedNoCommand");
                g_iCanUseState = 1;
                return false;
            }
        }
        case 3:    // 感染者
        {
            TChat(client, "PrefixHint", "InfectedNoCommand");
            g_iCanUseState = 2;
            return false;
        }
    }

    if (!checkAdmin) return true;

    // 离开安全区后禁止更换（受cvar控制）
    if (g_cSafeAreaOnly.BoolValue && L4D_HasAnySurvivorLeftSafeArea())
    {
        TChat(client, "PrefixHint", "LeaveSafeZoneNoChange");
        g_iCanUseState = 2;
        return false;
    }

    // 角色重复检查
    if (index >= 0 && g_bIdentityRepeat)
    {
        // 检查目标角色是否已有人直接扮演
        for (int target = 1; target <= MaxClients; target++)
        {
            if (target == client || !IsClientInGame(target)) continue;
            if (GetClientTeam(target) != 2) continue;
            if (GetModelIndex(target) != index) continue;
            // 如果占用者是 Bot 且其附属的闲置玩家就是 client 本人，则不算重复（直接切换）
            if (IsFakeClient(target))
            {
                int idlePlayer = IsClientIdle(target);
                if (idlePlayer == client)
                    continue;
            }
            // 状态3：角色直接重复，由菜单回调走交换流程（bot直接交换 / 玩家发送申请）
            g_iCanUseState = 3;
            return false;
        }

        // 异代角色切换限制（在跨组切换冲突处理的上层）
        // cvar=1时：一代地图禁止切换至二代角色，二代地图禁止切换至一代角色
        if (g_cBlockCrossGen.BoolValue && index >= 0 && index <= 7)
        {
            bool block = false;
            if (g_iOrignalSet == 1 && index <= 3)
                block = true;    // 一代地图，尝试切换至二代角色（0-3）
            else if (g_iOrignalSet == 2 && index >= 4)
                block = true;    // 二代地图，尝试切换至一代角色（4-7）

            if (block)
            {
                TChat(client, "PrefixHint", "CrossGenerationDisabled");
                g_iCanUseState = 2;
                return false;
            }
        }

        // L4D1 地图跨组切换限制
        // 触发条件：All_round=0 且 repeat=1 且当前为 L4D1 地图
        if (L4D2_SurvivorSet_GetEffective() == 1)
        {
            int targetGroup = GetCharacterGroup(index);
            if (targetGroup != -1)
            {
                int currentIdx = -1;
                if (GetClientTeam(client) == 2)
                    currentIdx = GetModelIndex(client);
                else if (GetClientTeam(client) == 1)
                {
                    int iBot = iGetBotOfIdlePlayer(client);
                    if (iBot != 0)
                        currentIdx = GetModelIndex(iBot);
                }

                int currentGroup = GetCharacterGroup(currentIdx);

                // 跨组切换且目标组已被占用
                if (currentGroup != -1 && currentGroup != targetGroup && IsGroupOccupied(targetGroup, client))
                {
                    g_iCanUseState = 1;
                    SendGroupConflictMessage(client, index);
                    return false;
                }
            }
        }
    }

    g_iCanUseState = 0;
    return true;
}

// ====================================================================================================
// 角色设置入口
// 供菜单与命令调用，执行前进行二次校验
// ====================================================================================================
/**
 * 设置角色。
 *
 * @param bypass  true = 跳过所有前置校验（管理员 admin 菜单专用，
 *                即使管理员不在生还者阵营或已死亡也可以改）
 */
void SetCharacter(int client, int victim, bool back, bool type, int character, int modelIndex, bool bypass = false)
{
    // 目标失效（已离开服务器 / 非法索引）→ 直接返回，不再往下传
    if (victim <= 0 || victim > MaxClients || !IsClientInGame(victim))
        return;

    if (!bypass && !CanUse(client, false, modelIndex)) return;
    SetCharacterInfo(victim, character, modelIndex);

    if (back == false) return;
    if (type == false) cmdCsm(client, 0);
    else cmdCsc(client, 0);
}

// ====================================================================================================
// 玩家状态检测函数
// ====================================================================================================

/**
 * 检查玩家是否处于起身动画中
 * 通过当前模型与序列号进行判断
 */
bool IsGettingUp(int client)
{
    char model[31];
    GetClientModel(client, model, sizeof model);
    switch (model[29])
    {
        case 'b':    // Nick
        {
            switch (GetEntProp(client, Prop_Send, "m_nSequence"))
            {
                case 680, 667, 671, 672, 630, 620, 627: return true;
            }
        }
        case 'd':    // Rochelle
        {
            switch (GetEntProp(client, Prop_Send, "m_nSequence"))
            {
                case 687, 679, 678, 674, 638, 635, 629: return true;
            }
        }
        case 'c':    // Coach
        {
            switch (GetEntProp(client, Prop_Send, "m_nSequence"))
            {
                case 669, 661, 660, 656, 630, 627, 621: return true;
            }
        }
        case 'h':    // Ellis
        {
            switch (GetEntProp(client, Prop_Send, "m_nSequence"))
            {
                case 684, 676, 675, 671, 625, 635, 632: return true;
            }
        }
        case 'v':    // Bill
        {
            switch (GetEntProp(client, Prop_Send, "m_nSequence"))
            {
                case 772, 764, 763, 759, 538, 535, 528: return true;
            }
        }
        case 'n':    // Zoey
        {
            switch (GetEntProp(client, Prop_Send, "m_nSequence"))
            {
                case 824, 823, 819, 809, 547, 544, 537: return true;
            }
        }
        case 'e':    // Francis
        {
            switch (GetEntProp(client, Prop_Send, "m_nSequence"))
            {
                case 775, 767, 766, 762, 541, 539, 531: return true;
            }
        }
        case 'a':    // Louis
        {
            switch (GetEntProp(client, Prop_Send, "m_nSequence"))
            {
                case 772, 764, 763, 759, 538, 535, 528: return true;
            }
        }
        case 'w':    // 备用/兼容
        {
            switch (GetEntProp(client, Prop_Send, "m_nSequence"))
            {
                case 687, 679, 678, 674, 638, 635, 629: return true;
            }
        }
    }
    return false;
}

/**
 * 检查玩家是否被特殊感染者控制
 */
bool IsPinned(int client)
{
    if (GetEntPropEnt(client, Prop_Send, "m_tongueOwner") > 0) return true;
    if (GetEntPropEnt(client, Prop_Send, "m_pounceAttacker") > 0) return true;
    if (GetEntPropEnt(client, Prop_Send, "m_jockeyAttacker") > 0) return true;
    if (GetEntPropEnt(client, Prop_Send, "m_carryAttacker") > 0) return true;
    if (GetEntPropEnt(client, Prop_Send, "m_pummelAttacker") > 0) return true;
    return false;
}

/**
 * 检查玩家是否处于安全区内（起点或终点）
 */
stock bool IsClientInSafeArea(int client)
{
    int nav = L4D_GetLastKnownArea(client);
    if (!nav) return false;
    int  iAttr         = L4D_GetNavArea_SpawnAttributes(view_as<Address>(nav));
    bool bInStartPoint = !!(iAttr & 0x80);
    bool bInCheckPoint = !!(iAttr & 0x800);
    if (!bInStartPoint && !bInCheckPoint) return false;
    return true;
}

// ====================================================================================================
// 用户消息拦截
// 阻止 Bot 接管时产生的改名提示
// ====================================================================================================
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

// ====================================================================================================
// 地图与配置加载
// ====================================================================================================

/**
 * 地图开始加载时触发
 * 标记地图加载完成，并预缓存所有生还者模型
 */
public void OnMapStart()
{
    GetSurvivorSetMap();
    g_cPrecacheAllSur.IntValue = 1;
    for (int i; i < sizeof g_sSurModels; i++)
        PrecacheModel(g_sSurModels[i], true);
}

/**
 * 获取当前地图原始的 survivor_set 值
 */
int GetSurvivorSetMap()
{
    Address pMissionInfo = SDKCall(g_hSDK_CTerrorGameRules_GetMissionInfo);
    g_iOrignalSet        = pMissionInfo ? SDKCall(g_hSDK_KeyValues_GetInt, pMissionInfo, "survivor_set", 2) : 0;
    return g_iOrignalSet;
}

/**
 * 配置执行完毕后触发
 * Late Load 时 OnMapStart 可能已错过，在此补标记
 */
public void OnConfigsExecuted()
{
    GetCvars();
}

/**
 * 子 CVar 变更通用回调
 */
void CvarChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
    GetCvars();

}

/**
 * 读取所有 CVar 值并更新内部状态变量
 */
void GetCvars()
{
    char flags[16];
    g_cAdminFlags.GetString(flags, sizeof flags);
    g_iAdminFlags      = ReadFlagString(flags);
    g_bIdentityRepeat  = g_cIdentityRepeat.BoolValue;

}

// ====================================================================================================
// 自动模型分配系统开关
// 控制所有事件钩子与 Detour 的注册/注销
// ====================================================================================================
void Toggle(bool enable)
{
    static bool enabled;
    if (!enabled && enable)
    {
        enabled = true;

        HookEvent("round_start", Event_RoundStart, EventHookMode_PostNoCopy);
        HookEvent("player_team", Event_PlayerTeam, EventHookMode_Pre);
        HookEvent("player_death", Event_PlayerDeath, EventHookMode_PostNoCopy);
        HookEvent("player_left_start_area", Event_PlayerLeftStartArea, EventHookMode_PostNoCopy);

    }
    else if (enabled && !enable)
    {
        enabled = false;

        UnhookEvent("round_start", Event_RoundStart, EventHookMode_PostNoCopy);
        UnhookEvent("player_team", Event_PlayerTeam, EventHookMode_Pre);
        UnhookEvent("player_death", Event_PlayerDeath, EventHookMode_PostNoCopy);
        UnhookEvent("player_left_start_area", Event_PlayerLeftStartArea, EventHookMode_PostNoCopy);

    }
}

// ====================================================================================================
// 游戏事件回调
// ====================================================================================================

/**
 * 回合开始时重置 Bot/Player 替换标记
 */
void Event_RoundStart(Event event, char[] name, bool dontBroadcast)
{
    for (int i; i <= MaxClients; i++)
        g_bInSwap[i] = false;
    // 清除可能残留的交换超时定时器
    if (g_hSwapTimeoutTimer != null)
    {
        KillTimer(g_hSwapTimeoutTimer);
        g_hSwapTimeoutTimer = null;
    }
}

/**
 * 玩家离开安全区域时触发
 * 关闭所有玩家的本插件菜单（角色选择、交换申请等），防止回合开始后仍停留在菜单中
 */
void Event_PlayerLeftStartArea(Event event, char[] name, bool dontBroadcast)
{
    // 不再自动取消所有玩家菜单，改为在玩家选择菜单选项时主动判断安全区域
}

/**
 * 玩家切换队伍时触发
 */
void Event_PlayerTeam(Event event, const char[] name, bool dontBroadcast)
{
    int client = GetClientOfUserId(event.GetInt("userid"));
    if (!client || !IsClientInGame(client) || IsFakeClient(client)) return;

    // 如果该玩家是当前交换申请的目标，且正在离开生还者阵营，则立即关闭其菜单
    if (event.GetInt("oldteam") == 2 && event.GetInt("team") != 2)
    {
        Swap_CancelIfTargetLeft(client);
    }

    if (event.GetInt("team") != 2) return;
}

/**
 * 玩家死亡事件
 * 如果死亡者是当前交换申请的目标（或目标闲置玩家附属的 Bot），则立即关闭其菜单
 */
void Event_PlayerDeath(Event event, const char[] name, bool dontBroadcast)
{
    int victim = GetClientOfUserId(event.GetInt("userid"));
    if (!victim || !IsClientInGame(victim)) return;

    // 情况1：死亡者就是交换目标本人
    Swap_CancelIfTargetLeft(victim);

    // 情况2：死亡者是 Bot，且该 Bot 附属的闲置玩家是交换目标
    if (IsFakeClient(victim) && GetClientTeam(victim) == 2)
    {
        int idlePlayer = IsClientIdle(victim);
        if (idlePlayer != 0 && IsClientInGame(idlePlayer))
        {
            Swap_CancelIfTargetLeft(idlePlayer);
        }
    }
}

/**
 * 如果指定玩家是当前交换申请的目标，则关闭其菜单并清理交换状态
 */
void Swap_CancelIfTargetLeft(int client)
{
    int target = GetClientOfUserId(g_iSwapTargetUserId);
    if (client != target || !target || !IsClientInGame(target))
        return;

    // 关闭目标玩家的"同意/拒绝"菜单
    CancelClientMenu(target);

    // 清除超时定时器
    if (g_hSwapTimeoutTimer != null)
    {
        KillTimer(g_hSwapTimeoutTimer);
        g_hSwapTimeoutTimer = null;
    }

    // 解除双方交换中标记
    int requester = GetClientOfUserId(g_iSwapRequesterUserId);
    if (requester && IsClientInGame(requester))
        g_bInSwap[requester] = false;
    g_bInSwap[target]      = false;

    // 清除申请双方UserID
    g_iSwapRequesterUserId = 0;
    g_iSwapTargetUserId    = 0;

    // 通知双方
    TChat(target, "PrefixHint", "TargetLeft");
    if (requester && IsClientInGame(requester))
        TChat(requester, "PrefixHint", "TargetLeftNamed", target);
}

// ====================================================================================================
// 角色信息设置核心
// ====================================================================================================

/**
 * 设置玩家的生还者角色与模型
 * @param client      目标玩家
 * @param character   内部角色索引（用于 m_survivorCharacter）
 * @param modelIndex  模型数组索引（用于设置实体模型）
 */
void SetCharacterInfo(int client, int character, int modelIndex)
{
    // ★ 兜底：任何调用方传入无效索引都直接返回，避免 GetClientTeam(0) 抛异常
    if (client <= 0 || client > MaxClients || !IsClientInGame(client))
        return;

    // 引擎当前若使用一代索引池，则需要把二代索引转换成一代的内部索引
    if (L4D2_SurvivorSet_GetEffective() == 1)
        character = ConvertToInternalCharacter(character);

#if DEBUG
    int         buf = -1;
    static char ModelName[128];
    GetClientModel(client, ModelName, sizeof ModelName);
    g_smSurModels.GetValue(ModelName, buf);
    LogError("Set \"%N\" Character \"%s\" to \"%s\"", client, buf != -1 ? g_sSurNames[buf] : ModelName, g_sSurNames[modelIndex]);
#endif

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

/**
 * 获取闲置玩家对应的 Bot
 */
int iGetBotOfIdlePlayer(int client)
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && IsFakeClient(i) && GetClientTeam(i) == 2 && IsClientIdle(i) == client)
            return i;
    }
    return 0;
}

/**
 * 检查指定 Bot 是否有对应的闲置玩家
 */
int IsClientIdle(int client)
{
    if (!HasEntProp(client, Prop_Send, "m_humanSpectatorUserID")) return 0;
    return GetClientOfUserId(GetEntProp(client, Prop_Send, "m_humanSpectatorUserID"));
}

/**
 * 将外部角色索引转换为游戏内部使用的索引
 * 主要用于兼容 L4D1 地图中的角色映射
 */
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

// ====================================================================================================
// 武器重新装备
// 更换模型后必须重新给予武器以修正视角与动画
// ====================================================================================================

/**
 * 重新装备玩家当前持有的所有武器
 * 更换生还者模型后调用，确保武器模型与手部动画正确
 */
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

/**
 * 下一帧设置武器弹匣数
 * 因 GivePlayerItem 后需要延迟一帧才能正确设置属性
 */
void SetWeaponClip1(DataPack hPack)
{
    hPack.Reset();
    int weapon = EntRefToEntIndex(hPack.ReadCell());
    int clip1  = hPack.ReadCell();
    if (IsValidEntity(weapon))
        SetEntProp(weapon, Prop_Send, "m_iClip1", clip1);
    delete hPack;
}

/**
 * 获取或设置玩家对应武器的备用弹药量
 */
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

/**
 * 移除玩家指定槽位的武器实体
 */
void RemovePlayerSlot(int client, int weapon)
{
    RemovePlayerItem(client, weapon);
    RemoveEntity(weapon);
}

// ====================================================================================================
// Survivor Chat Select - GameData 初始化
// 加载签名、地址与创建 SDKCall / DynamicDetour
// ====================================================================================================
void InitGameDataSCS()
{
    char buffer[PLATFORM_MAX_PATH];
    BuildPath(Path_SM, buffer, sizeof buffer, "gamedata/%s.txt", GAMEDATA_IDENTITY);
    if (!FileExists(buffer))
        SetFailState("\n==========\nMissing required file: \"%s\".\n==========", buffer);

    GameData hGameData = new GameData(GAMEDATA_IDENTITY);
    if (!hGameData)
        SetFailState("Failed to load \"%s.txt\" gamedata.", GAMEDATA_IDENTITY);

    StartPrepSDKCall(SDKCall_Static);
    if (!PrepSDKCall_SetFromConf(hGameData, SDKConf_Signature, "CTerrorGameRules::GetMissionInfo"))
        SetFailState("Failed to find signature: \"CTerrorGameRules::GetMissionInfo\"");
    PrepSDKCall_SetReturnInfo(SDKType_PlainOldData, SDKPass_Plain);
    if (!(g_hSDK_CTerrorGameRules_GetMissionInfo = EndPrepSDKCall()))
        SetFailState("Failed to create SDKCall: \"CTerrorGameRules::GetMissionInfo\"");

    StartPrepSDKCall(SDKCall_Raw);
    if (!PrepSDKCall_SetFromConf(hGameData, SDKConf_Signature, "KeyValues::GetInt"))
        SetFailState("Failed to find signature: \"KeyValues::GetInt\"");
    PrepSDKCall_AddParameter(SDKType_String, SDKPass_Pointer);
    PrepSDKCall_AddParameter(SDKType_PlainOldData, SDKPass_Plain);
    PrepSDKCall_SetReturnInfo(SDKType_PlainOldData, SDKPass_Plain);
    g_hSDK_KeyValues_GetInt = EndPrepSDKCall();
    if (!(g_hSDK_KeyValues_GetInt = EndPrepSDKCall()))
        SetFailState("Failed to create SDKCall: \"KeyValues::GetInt\"");

    delete hGameData;
}

// ====================================================================================================
// 角色交换模块（重复角色选择时：bot直接交换 / 玩家发送交换申请 / 闲置玩家发送交换申请）
// 触发条件：All_round_identity_repeat = 1 且玩家通过 sm_csm 选择了已被占用的角色
// 闲置者处理：当占用者是 Bot 且有闲置玩家附属时，视为玩家，向闲置玩家发送交换申请
// ====================================================================================================

// ----------------------------------------------------------------------------------------------------
// 获取玩家"实际扮演角色"的客户端索引
// 对于在安全区闲置（team 1）并接管 Bot 的玩家，返回其 Bot 索引；其他情况返回自身
// ----------------------------------------------------------------------------------------------------
int Swap_GetEffectiveClient(int client)
{
    if (!client || !IsClientInGame(client))
        return 0;
    if (GetClientTeam(client) == 1)
    {
        int iBot = iGetBotOfIdlePlayer(client);
        if (iBot != 0)
            return iBot;
    }
    return client;
}

// ----------------------------------------------------------------------------------------------------
// 查找场上扮演指定角色索引的其他生还者（返回其原始 client，而非 effective）
// excludeClient：排除的玩家索引；未找到返回 0
// ----------------------------------------------------------------------------------------------------
int Swap_FindOccupant(int index, int excludeClient)
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (i == excludeClient || !IsClientInGame(i)) continue;
        if (GetClientTeam(i) != 2) continue;
        if (GetModelIndex(i) != index) continue;
        return i;
    }
    return 0;
}

// ----------------------------------------------------------------------------------------------------
// 交换申请冷却 key 生成
// ----------------------------------------------------------------------------------------------------
void Swap_CooldownKey(int requesterUserId, int targetUserId, char[] buffer, int maxlength)
{
    FormatEx(buffer, maxlength, "%d:%d", requesterUserId, targetUserId);
}

// ----------------------------------------------------------------------------------------------------
// 检查某发起者是否仍处于向目标发送申请的冷却期
// 返回 true = 仍在冷却（禁止再次发送），同时输出剩余秒数
// ----------------------------------------------------------------------------------------------------
bool Swap_IsInCooldown(int requesterUserId, int targetUserId, int &remainSeconds)
{
    char key[32];
    Swap_CooldownKey(requesterUserId, targetUserId, key, sizeof key);

    int expire;
    if (!g_smSwapCooldown.GetValue(key, expire))
    {
        remainSeconds = 0;
        return false;
    }

    int now = GetTime();
    if (expire <= now)
    {
        g_smSwapCooldown.Remove(key);
        remainSeconds = 0;
        return false;
    }

    remainSeconds = expire - now;
    return true;
}

// ----------------------------------------------------------------------------------------------------
// 设置交换申请冷却（默认 1 分钟）
// ----------------------------------------------------------------------------------------------------
void Swap_SetCooldown(int requesterUserId, int targetUserId, int seconds = 60)
{
    char key[32];
    Swap_CooldownKey(requesterUserId, targetUserId, key, sizeof key);
    g_smSwapCooldown.SetValue(key, GetTime() + seconds);
}

// ----------------------------------------------------------------------------------------------------
// 执行两名玩家的角色身份互换
// 双方均会被解析为 effective client（闲置玩家→其 Bot）后再交换
// ----------------------------------------------------------------------------------------------------
void Swap_Perform(int clientA, int clientB)
{
    int effA = Swap_GetEffectiveClient(clientA);
    int effB = Swap_GetEffectiveClient(clientB);
    if (!effA || !effB) return;

    int idxA = GetModelIndex(effA);
    int idxB = GetModelIndex(effB);
    if (idxA == -1 || idxB == -1) return;

    // 先设置 A 为 B 的角色，再设置 B 为 A 的角色
    SetCharacterInfo(effA, idxB, idxB);
    SetCharacterInfo(effB, idxA, idxA);
}

// ----------------------------------------------------------------------------------------------------
// 交换流程入口：玩家在 sm_csm 菜单中选择了已被占用的角色
// 根据占用者是 Bot 还是玩家，弹出不同的下一级菜单
// ----------------------------------------------------------------------------------------------------
void StartSwapFlow(int client, int targetIndex)
{
    if (!client || !IsClientInGame(client))
        return;

    int occupant = Swap_FindOccupant(targetIndex, client);
    if (!occupant)
    {
        // 占用者已消失（可能刚离开/换角色），直接尝试设置
        if (CanUse(client, _, targetIndex))
            SetCharacter(client, client, false, false, targetIndex, targetIndex);
        return;
    }

    if (IsFakeClient(occupant))
    {
        // 检查 Bot 是否有附属的闲置玩家
        int idlePlayer = IsClientIdle(occupant);
        if (idlePlayer != 0 && IsClientInGame(idlePlayer) && !IsFakeClient(idlePlayer))
        {
            // Bot 有闲置玩家附属：视为玩家，向闲置玩家发送交换申请
            // 互斥检查：目标或发起者正在交换中则拒绝
            if (g_bInSwap[client] || g_bInSwap[idlePlayer])
            {
                TChat(client, "PrefixHint", "SwapBusy");
                cmdCsm(client, 0);
                return;
            }
            int remain;
            if (Swap_IsInCooldown(GetClientUserId(client), GetClientUserId(idlePlayer), remain))
            {
                TChat(client, "PrefixHint", "SwapCooldown", remain);
                cmdCsm(client, 0);
                return;
            }
            Swap_ShowPlayerRequestMenu(client, idlePlayer);
        }
        else
        {
            // 纯 Bot（无闲置玩家附属）：弹出直接交换确认菜单
            Swap_ShowBotConfirmMenu(client, occupant);
        }
    }
    else
    {
        // 占用者是玩家：检查冷却后弹出申请确认菜单
        // 互斥检查：目标或发起者正在交换中则拒绝
        if (g_bInSwap[client] || g_bInSwap[occupant])
        {
            TChat(client, "PrefixHint", "SwapBusy");
            cmdCsm(client, 0);
            return;
        }
        int remain;
        if (Swap_IsInCooldown(GetClientUserId(client), GetClientUserId(occupant), remain))
        {
            TChat(client, "PrefixHint", "SwapCooldown", remain);
            cmdCsm(client, 0);
            return;
        }
        Swap_ShowPlayerRequestMenu(client, occupant);
    }
}

// ----------------------------------------------------------------------------------------------------
// Bot 交换确认菜单
// ----------------------------------------------------------------------------------------------------
void Swap_ShowBotConfirmMenu(int client, int bot)
{
    Menu menu = new Menu(Swap_BotConfirmHandler);
    TMenuTitle(menu, client, "SwapBotConfirm");
    TMenuAddItem(menu, client, "1", "Swap");
    TMenuAddItem(menu, client, "2", "Cancel");
    menu.ExitBackButton     = true;

    // 把 bot 的 userid 存入全局变量，回调时取出
    g_iSwapMenuTargetUserId = GetClientUserId(bot);
    menu.Display(client, MENU_TIME_FOREVER);
}

// ----------------------------------------------------------------------------------------------------
// Bot 交换确认菜单回调
// ----------------------------------------------------------------------------------------------------
int Swap_BotConfirmHandler(Menu menu, MenuAction action, int client, int param2)
{
    switch (action)
    {
        case MenuAction_Select:
        {
            // 检查双方是否还是生还者
            int  bot         = GetClientOfUserId(g_iSwapMenuTargetUserId);
            bool clientValid = (GetClientTeam(client) == 2 || iGetBotOfIdlePlayer(client) != 0);
            bool botValid    = (bot && IsClientInGame(bot) && IsFakeClient(bot) && GetClientTeam(bot) == 2);
            if (!clientValid || !botValid)
            {
                TChat(client, "PrefixHint", "SwapAbort");
                return 0;
            }

            if (param2 == 0)    // 交换
            {
                Swap_Perform(client, bot);
                TChat(client, "PrefixSwapSuccess", "SwapBotSuccess");
            }
            else if (param2 == 1)    // 取消：退回上级菜单
            {
                cmdCsm(client, 0);
            }
        }
        case MenuAction_End:
            delete menu;
    }
    return 0;
}

// ----------------------------------------------------------------------------------------------------
// 玩家交换申请确认菜单（发给发起者）
// ----------------------------------------------------------------------------------------------------
void Swap_ShowPlayerRequestMenu(int client, int target)
{
    Menu menu = new Menu(Swap_PlayerRequestHandler);
    TMenuTitle(menu, client, "SwapPlayerTitle", target);
    TMenuAddItem(menu, client, "1", "Swap");
    TMenuAddItem(menu, client, "2", "Cancel");
    menu.ExitBackButton     = true;

    // 把目标玩家的 userid 存入全局变量，回调时取出
    g_iSwapMenuTargetUserId = GetClientUserId(target);
    menu.Display(client, MENU_TIME_FOREVER);
}

// ----------------------------------------------------------------------------------------------------
// 玩家交换申请确认菜单回调（发起者选择）
// ----------------------------------------------------------------------------------------------------
int Swap_PlayerRequestHandler(Menu menu, MenuAction action, int client, int param2)
{
    switch (action)
    {
        case MenuAction_Select:
        {
            // 检查双方是否还是生还者
            int  targetUserId = g_iSwapMenuTargetUserId;
            int  target       = GetClientOfUserId(targetUserId);
            bool clientValid  = (GetClientTeam(client) == 2 || iGetBotOfIdlePlayer(client) != 0);
            bool targetValid  = (target && IsClientInGame(target) && !IsFakeClient(target) && (GetClientTeam(target) == 2 || iGetBotOfIdlePlayer(target) != 0));
            if (!clientValid || !targetValid)
            {
                TChat(client, "PrefixHint", "SwapAbort");
                return 0;
            }

            if (param2 == 0)    // 交换：向目标玩家发送请求菜单
            {
                // 目标可以是普通生还者（team 2）或附属在 Bot 上的闲置玩家（team 1 且有 bot）
                if (!target || !IsClientInGame(target) || IsFakeClient(target) || (GetClientTeam(target) != 2 && iGetBotOfIdlePlayer(target) == 0))
                {
                    TChat(client, "PrefixHint", "TargetGone");
                    cmdCsm(client, 0);
                    return 0;
                }

                // 记录当前待处理申请（全局，供目标玩家回调使用）
                g_iSwapRequesterUserId = GetClientUserId(client);
                g_iSwapTargetUserId    = targetUserId;

                // 标记双方为交换中状态，阻止其他玩家向他们发送申请
                g_bInSwap[client]      = true;
                g_bInSwap[target]      = true;

                // 启动15秒超时定时器：目标未答复则视为拒绝（不触发5分钟冷却）
                if (g_hSwapTimeoutTimer != null)
                    KillTimer(g_hSwapTimeoutTimer);
                g_hSwapTimeoutTimer = CreateTimer(15.0, Timer_SwapTimeout, _, TIMER_FLAG_NO_MAPCHANGE);

                // 给目标玩家弹出"同意/拒绝"菜单
                Swap_ShowTargetResponseMenu(target, client);
                TChat(client, "PrefixHint", "SwapSent", target);
            }
            else if (param2 == 1)    // 取消：退回上级菜单
            {
                cmdCsm(client, 0);
            }
        }
        case MenuAction_End:
            delete menu;
    }
    return 0;
}

// ----------------------------------------------------------------------------------------------------
// 目标玩家收到的"同意/拒绝"菜单
// ----------------------------------------------------------------------------------------------------
void Swap_ShowTargetResponseMenu(int target, int requester)
{
    Menu menu = new Menu(Swap_TargetResponseHandler);
    TMenuTitle(menu, target, "SwapRequestTitle", requester);
    TMenuAddItem(menu, target, "1", "Agree");
    TMenuAddItem(menu, target, "2", "Reject");
    menu.ExitBackButton = false;
    menu.Display(target, MENU_TIME_FOREVER);
}

// ----------------------------------------------------------------------------------------------------
// 目标玩家"同意/拒绝"菜单回调
// ----------------------------------------------------------------------------------------------------
int Swap_TargetResponseHandler(Menu menu, MenuAction action, int client, int param2)
{
    switch (action)
    {
        case MenuAction_Select:
        {
            // client = 目标玩家（被申请者）
            int requester = GetClientOfUserId(g_iSwapRequesterUserId);
            int target    = GetClientOfUserId(g_iSwapTargetUserId);

            // 校验：当前操作的 client 必须就是待处理申请的目标
            if (client != target || !target || !IsClientInGame(target))
            {
                TChat(client, "PrefixHint", "SwapExpired");
                return 0;
            }

            // 检查双方是否还是生还者
            bool reqValid = (requester && IsClientInGame(requester) && (GetClientTeam(requester) == 2 || iGetBotOfIdlePlayer(requester) != 0));
            bool tgtValid = (GetClientTeam(target) == 2 || iGetBotOfIdlePlayer(target) != 0);
            if (!reqValid || !tgtValid)
            {
                TChat(client, "PrefixHint", "SwapAbort");
                // 清理交换状态
                if (g_hSwapTimeoutTimer != null)
                {
                    KillTimer(g_hSwapTimeoutTimer);
                    g_hSwapTimeoutTimer = null;
                }
                g_bInSwap[requester]   = false;
                g_bInSwap[target]      = false;
                g_iSwapRequesterUserId = 0;
                g_iSwapTargetUserId    = 0;
                return 0;
            }

            // 目标已响应：清除超时定时器、解除双方交换中标记、清除申请双方UserID
            if (g_hSwapTimeoutTimer != null)
            {
                KillTimer(g_hSwapTimeoutTimer);
                g_hSwapTimeoutTimer = null;
            }
            g_bInSwap[requester]   = false;
            g_bInSwap[target]      = false;
            g_iSwapRequesterUserId = 0;
            g_iSwapTargetUserId    = 0;

            if (param2 == 0)    // 同意
            {
                // 前面已检查双方都是生还者/闲置者，直接执行交换
                Swap_Perform(requester, target);
                TChat(target, "PrefixSwapSuccess", "SwapAgreed");
                TChat(requester, "PrefixSwapSuccess", "SwapAgreedBy", target);
            }
            else if (param2 == 1)    // 拒绝
            {
                TChat(target, "PrefixSwapReject", "SwapRejected");
                if (requester && IsClientInGame(requester))
                {
                    TChat(requester, "PrefixSwapReject", "SwapRejectedBy", target);
                    // 拒绝后，发起者 1 分钟内无法再次向该目标发送申请
                    Swap_SetCooldown(GetClientUserId(requester), GetClientUserId(target), 60);
                }
            }
        }
        case MenuAction_End:
            delete menu;
    }
    return 0;
}

// ----------------------------------------------------------------------------------------------------
// 交换申请15秒超时定时器
// 目标玩家15秒内未答复则视为拒绝，但不触发5分钟冷却
// ----------------------------------------------------------------------------------------------------
public Action Timer_SwapTimeout(Handle timer)
{
    g_hSwapTimeoutTimer = null;

    int requester       = GetClientOfUserId(g_iSwapRequesterUserId);
    int target          = GetClientOfUserId(g_iSwapTargetUserId);

    // 解除双方交换中标记
    if (requester && IsClientInGame(requester))
        g_bInSwap[requester] = false;
    if (target && IsClientInGame(target))
        g_bInSwap[target] = false;

    // 清除申请双方UserID，防止后续事件误触发取消逻辑
    g_iSwapRequesterUserId = 0;
    g_iSwapTargetUserId    = 0;

    // 关闭目标玩家的"同意/拒绝"菜单
    if (target && IsClientInGame(target) && !IsFakeClient(target))
        CancelClientMenu(target);

    // 通知双方（超时视为拒绝，但不设置5分钟冷却）
    if (target && IsClientInGame(target))
        TChat(target, "PrefixHint", "SwapTimeout");
    if (requester && IsClientInGame(requester))
        TChat(requester, "PrefixHint", "SwapNoReply", target);

    return Plugin_Stop;
}

void BuildPrefix(const char[] prefix, char[] out, int maxlen)
{
    if (StrEqual(prefix, "PrefixHint"))
        Format(out, maxlen, "\x04%t\x05", "PrefixHint");
    else if (StrEqual(prefix, "PrefixWarning"))
        Format(out, maxlen, "\x04%t\x05", "PrefixWarning");
    else if (StrEqual(prefix, "PrefixSwapSuccess"))
        Format(out, maxlen, "\x04%t\x05", "PrefixSwapSuccess");
    else if (StrEqual(prefix, "PrefixSwapReject"))
        Format(out, maxlen, "\x04%t\x05", "PrefixSwapReject");
    else
        Format(out, maxlen, "%s", prefix);
}

// ============================================================================
// 翻译输出辅助
// ============================================================================
void TChat(int client, const char[] prefix, const char[] phrase, any a1 = 0, any a2 = 0)
{
    char body[254];
    char line[300];
    char pfx[64];
    SetGlobalTransTarget(client);
    BuildPrefix(prefix, pfx, sizeof(pfx));
    Format(body, sizeof(body), "%t", phrase, a1, a2);
    Format(line, sizeof(line), "%s%s", pfx, body);
    CPrintToChat(client, "%s", line);
}

void TChatSS(int client, const char[] prefix, const char[] phrase, const char[] s1, const char[] s2)
{
    char body[300];
    char line[340];
    char pfx[64];
    SetGlobalTransTarget(client);
    BuildPrefix(prefix, pfx, sizeof(pfx));
    Format(body, sizeof(body), "%t", phrase, s1, s2);
    Format(line, sizeof(line), "%s%s", pfx, body);
    CPrintToChat(client, "%s", line);
}

void TChatAllSS(const char[] prefix, const char[] phrase, const char[] s1, const char[] s2)
{
    char body[300];
    char line[340];
    char pfx[64];
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i))
            continue;

        SetGlobalTransTarget(i);
        BuildPrefix(prefix, pfx, sizeof(pfx));
        Format(body, sizeof(body), "%t", phrase, s1, s2);
        Format(line, sizeof(line), "%s%s", pfx, body);
        CPrintToChat(i, "%s", line);
    }
}

void TMenuTitle(Menu menu, int client, const char[] phrase, any a1 = 0)
{
    char buffer[256];
    SetGlobalTransTarget(client);
    Format(buffer, sizeof(buffer), "%t", phrase, a1);
    menu.SetTitle("%s", buffer);
}

void TMenuAddItem(Menu menu, int client, const char[] info, const char[] phrase, any a1 = 0)
{
    char buffer[128];
    SetGlobalTransTarget(client);
    Format(buffer, sizeof(buffer), "%t", phrase, a1);
    menu.AddItem(info, buffer);
}
