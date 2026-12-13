#pragma semicolon 1
#pragma newdecls required
#pragma tabsize 4

#include <sourcemod>
#include <sdktools>

// ==============================================================================
// 插件配置常量
// ==============================================================================
#define GAMEDATA   "All_round_go_away"    // gamedata 文件名，用于 SDKCall 签名
#define MaxPlayers 33                     // 最大玩家数（32 玩家 + 1 预留）

// ==============================================================================
// 插件信息
// ==============================================================================
public Plugin myinfo =
{
    name        = "生还者闲置管理",
    author      = "小燐RM,修改：Easy",
    description = "使用 cvar 切换强制闲置和禁用闲置；闲置状态下双击右键切换自由视角",
    version     = "1.0",
    url         = "https://xiaolinRM.com"
};

// ==============================================================================
// 全局变量
// ==============================================================================
Handle
    g_hSDK_CTerrorGameRules_GetMissionInfo,    // SDKCall：获取当前地图任务信息
    g_hSDK_KeyValues_GetInt;                   // SDKCall：从 KeyValues 读取整数值

ConVar g_cGoAway;    // All_round_go_away 控制是否启用强制闲置
ConVar g_cInterval;  // All_round_goafk_interval 闲置/接管延迟

int    g_iOrignalSet;           // 当前地图的原始生还者角色组（2=一代, 1=二代）
int    g_iGoAway;               // 缓存值（0=仅阻止, 1=完整功能）
float  g_fIntervalTime;         // 闲置/取消闲置的延迟间隔（秒），不再区分角色组

float  g_fOperationTime[MaxPlayers];    // 每个玩家下次可执行操作的时间戳
int    g_iOperationType[MaxPlayers];    // 每个玩家当前的操作类型（0=无, 1=闲置, 2=取消闲置）

// 自由视角切换（原 l4d2_observer_mode 功能）
int    g_iObserverMode[MaxPlayers];       // 每个玩家切换自由视角前的原始视角模式
float  g_fDoubleClickTime[MaxPlayers];    // 每个玩家上次按 spec_prev 的时间（用于检测双击）
ConVar g_cObserverMode;                   // 自由视角切换功能开关
int    g_iObserverModeEnabled;            // 自由视角切换开关缓存

// 战役模式 jointeam 3 禁用
ConVar g_cCoopJoin3Disable;               // All_round_coop_join3_disable
int    g_iCoopJoin3Disable;               // 缓存值（0=否, 1=是）

// ==============================================================================
// 插件启动：初始化 gamedata、命令监听和配置项
// ==============================================================================
public void OnPluginStart()
{
    LoadTranslations("All_round_go_away.phrases");

    InitGameData();    // 加载 gamedata 并创建 SDKCall
    // 注册对 "go_away_from_keyboard"（闲置命令）的监听器
    AddCommandListener(CommandListener_GoAwayFromKeyboard, "go_away_from_keyboard");
    // 注册对 "spec_next"（旁观切换下一个）的监听器，用于取消闲置
    AddCommandListener(CommandListener_SpecNext, "spec_next");
    // 注册对 "jointeam" 的监听器，用于战役模式禁用 jointeam 3
    AddCommandListener(CommandListener_JoinTeam, "jointeam");
    // 创建 CVar：闲置/取消闲置的延迟间隔（配合角色身份修复插件使用，防止玩家闲置太快导致身份出错。）
    // ★ 不再区分"同代/异代"角色组，统一使用这一个间隔。
    g_cInterval = CreateConVar("All_round_goafk_interval", "0.1", "=== 玩家闲置/接管的延迟间隔（防止有人恶意循环闲置接管，延迟期间支持预输入） === ", _, true, 0.0);
    g_cInterval.AddChangeHook(OnConVarChanged);
    g_fIntervalTime = g_cInterval.FloatValue;
    g_cGoAway           = CreateConVar("All_round_go_away", "1", "=== 玩家输入go_away_from_keyboard时执行的操作（0：无操作（禁用闲置） | 1：强制闲置） === ", _, true, 0.0, true, 1.0);
    g_cGoAway.AddChangeHook(OnConVarChanged);
    g_iGoAway       = g_cGoAway.IntValue;
    // 自由视角切换开关（原 l4d2_observer_mode 功能）
    g_cObserverMode = CreateConVar("All_round_go_away_observer_mode", "1", "=== 是否允许玩家在闲置状态下双击鼠标右键切换自由视角（0：否 | 1：是） === ", _, true, 0.0, true, 1.0);
    g_cObserverMode.AddChangeHook(OnObserverModeChanged);
    g_iObserverModeEnabled = g_cObserverMode.IntValue;
    // 是否在战役模式禁用 jointeam 3
    g_cCoopJoin3Disable = CreateConVar("All_round_coop_join3_disable", "0", "=== 是否在战役模式禁用 jointeam 3（0：否 | 1：是） === ", _, true, 0.0, true, 1.0);
    g_cCoopJoin3Disable.AddChangeHook(OnConVarChanged);
    g_iCoopJoin3Disable = g_cCoopJoin3Disable.IntValue;
    // 监听 spec_prev（鼠标右键），用于闲置状态下切换自由视角
    AddCommandListener(CommandListener_SpecPrev, "spec_prev");

    // 自动生成 cfg 到 sourcemod 配置目录
    AutoExecConfig(true, "All_round_go_away");
}

// ==============================================================================
// 地图开始：读取当前地图的生还者角色组配置
// ==============================================================================
public void OnMapStart()
{
    GetSurvivorSetMap();
}

// ==============================================================================
// 玩家断开连接：清理该玩家的操作状态
// ==============================================================================
public void OnClientDisconnect(int client)
{
    g_fOperationTime[client]   = 0.0;
    g_iOperationType[client]   = 0;
    g_iObserverMode[client]    = 0;
    g_fDoubleClickTime[client] = 0.0;
}

// ==============================================================================
// CVar 变更回调：更新间隔时间
// ==============================================================================
public void OnConVarChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
    // 每个 cvar 只更新自己的缓存，不能把当前 convar 的 FloatValue 当成间隔。
    if (convar == g_cInterval)
        g_fIntervalTime = g_cInterval.FloatValue;
    else if (convar == g_cGoAway)
        g_iGoAway = g_cGoAway.IntValue;
    else if (convar == g_cCoopJoin3Disable)
        g_iCoopJoin3Disable = g_cCoopJoin3Disable.IntValue;
}

// 自由视角开关变更回调
public void OnObserverModeChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
    g_iObserverModeEnabled = convar.IntValue;
}

// ==============================================================================
// 每帧执行：处理被延迟的闲置/取消闲置操作
// 当玩家输入命令被拦截后，插件会在这里按设定的时间间隔自动重新触发命令
// ==============================================================================
public Action OnPlayerRunCmd(int client)
{
    if (IsFakeClient(client)) return Plugin_Continue;
    if (!g_iOperationType[client] || !g_fOperationTime[client]) return Plugin_Continue;

    switch (g_iOperationType[client])
    {
        case 1:
        {
            // 如果强制闲置功能已关闭，取消待执行的闲置操作
            if (g_iGoAway == 0)
                g_iOperationType[client] = 0;
            else if (GetClientTeam(client) != 2 || !IsPlayerAlive(client))
                g_iOperationType[client] = 0;
            else if (g_fOperationTime[client] <= GetGameTime())
                FakeClientCommand(client, "go_away_from_keyboard");
        }
        case 2:
        {
            if (GetClientTeam(client) != 1 || !iGetBotOfIdlePlayer(client))
                g_iOperationType[client] = 0;
            else if (g_fOperationTime[client] <= GetGameTime())
                FakeClientCommand(client, "spec_next");
        }
    }
    return Plugin_Continue;
}

// ==============================================================================
// 动画（Cutscene）状态检测
// ------------------------------------------------------------------------------
// 判定方法与 l4d_cutscene_nodamage.sp 一致：动画期间玩家的 m_hViewEntity 会指向
// 一个 point_viewcontrol 系列的相机实体，因此「真人 + 生还者阵营 + m_hViewEntity 是
// 有效的非玩家实体」即可判定该玩家正处在动画中。
// 用类名现查而不维护相机表：判定只在玩家按闲置键时跑一次，开销可忽略。
// ==============================================================================
bool IsCutsceneCamera(int entity)
{
    if (entity <= MaxClients || entity > 0xFFFF)
        return false;
    if (!IsValidEntity(entity))
        return false;

    char sClass[64];
    GetEntityClassname(entity, sClass, sizeof(sClass));

    return (strcmp(sClass, "point_viewcontrol", false) == 0
            || strcmp(sClass, "point_viewcontrol_survivor", false) == 0
            || strcmp(sClass, "point_viewcontrol_multiplayer", false) == 0);
}

// 该玩家是否正处在动画（过场）中
bool IsClientInCutscene(int client)
{
    if (!client || client > MaxClients)
        return false;
    if (!IsClientInGame(client) || IsFakeClient(client))
        return false;
    if (GetClientTeam(client) != 2)
        return false;

    return IsCutsceneCamera(GetEntPropEnt(client, Prop_Send, "m_hViewEntity"));
}

// ==============================================================================
// 命令监听：闲置命令（go_away_from_keyboard）
// 拦截玩家输入的闲置命令，并根据角色组设定延迟时间
// ==============================================================================
public Action CommandListener_GoAwayFromKeyboard(int client, const char[] cmd, int arg)
{
    if (!client || !IsClientInGame(client) || IsFakeClient(client)) return Plugin_Continue;
    if (GetClientTeam(client) != 2 || !IsPlayerAlive(client)) return Plugin_Continue;

    // 【动画期间禁止闲置】过场动画时玩家视角被相机接管、无法操作，
    //   若此时闲置会让玩家直接错过整段动画（很多趣味图的长动画本身就是主要内容）。
    //   Plugin_Stop 完全阻止该命令：既不闲置、也不启动下面的延迟逻辑，
    //   动画结束后玩家再按一次即可正常闲置。
    //   注意放在最前面：连 g_iGoAway == 0 那种"仅阻止"的分支也一并被这个理由覆盖。
    if (IsClientInCutscene(client))
        return Plugin_Stop;

    // 【新增】值为 0 时：仅阻止原命令，不加速、不延迟、不修改内存
    if (g_iGoAway == 0)
        return Plugin_Stop;

    float time = GetGameTime();
    if (g_fOperationTime[client] && g_fOperationTime[client] > time)
    {
        g_iOperationType[client] = 1;
        return Plugin_Stop;
    }
    float addTime            = g_fIntervalTime;
    g_fOperationTime[client] = addTime ? (time + addTime) : 0.0;
    g_iOperationType[client] = 0;
    GoAFKTimer(client, 0.0);
    return Plugin_Continue;
}

// ==============================================================================
// 命令监听：旁观切换下一个（spec_next）
// 拦截旁观者输入的切换命令，用于控制取消闲置的延迟时间
// ==============================================================================
public Action CommandListener_JoinTeam(int client, const char[] command, int argc)
{
    if (!g_iCoopJoin3Disable)
        return Plugin_Continue;

    if (client <= 0 || !IsClientInGame(client) || IsFakeClient(client))
        return Plugin_Continue;

    if (!IsCampaignMode())
        return Plugin_Continue;

    if (argc < 1)
        return Plugin_Continue;

    char arg[8];
    GetCmdArg(1, arg, sizeof(arg));
    if (!StrEqual(arg, "3"))
        return Plugin_Continue;

    PrintTranslatedHint(client, "Join3Disabled");
    return Plugin_Stop;
}

bool IsCampaignMode()
{
    ConVar hGameMode = FindConVar("mp_gamemode");
    if (hGameMode == null)
        return false;

    char gameMode[32];
    hGameMode.GetString(gameMode, sizeof(gameMode));
    return StrEqual(gameMode, "coop", false) || StrEqual(gameMode, "realism", false);
}

public Action CommandListener_SpecNext(int client, const char[] cmd, int arg)
{
    // 安全检查
    if (!client || !IsClientInGame(client) || IsFakeClient(client)) return Plugin_Continue;
    // 必须是旁观者
    if (GetClientTeam(client) != 1) return Plugin_Continue;
    // 必须正在闲置某个生还者 Bot
    int bot = iGetBotOfIdlePlayer(client);
    if (bot == 0) return Plugin_Continue;

    float time = GetGameTime();

    // 【冷却检查】如果该玩家有未完成的操作定时，拦截命令并标记为待执行
    if (g_fOperationTime[client] && g_fOperationTime[client] > time)
    {
        g_iOperationType[client] = 2;    // 标记：等待执行取消闲置
        return Plugin_Stop;              // 阻止原命令立即执行
    }

    // 统一使用同一个延迟间隔（不再区分角色组）
    float addTime            = g_fIntervalTime;
    g_fOperationTime[client] = addTime ? (time + addTime) : 0.0;
    g_iOperationType[client] = 0;

    return Plugin_Continue;
}

// ==============================================================================
// 命令监听：旁观切换上一个（spec_prev / 鼠标右键）
// 闲置状态下快速双击鼠标右键切换自由视角，再次单击恢复原视角
// ==============================================================================
public Action CommandListener_SpecPrev(int client, const char[] command, int argc)
{
    // 功能开关检查
    if (g_iObserverModeEnabled == 0)
        return Plugin_Continue;
    // 安全检查：必须是正在闲置的旁观者
    if (client <= 0 || !IsClientInGame(client) || GetClientTeam(client) != 1 || !iGetBotOfIdlePlayer(client))
        return Plugin_Continue;

    float fTime = GetEngineTime();
    // 双击检测：两次按键间隔小于0.3秒
    if (fTime - g_fDoubleClickTime[client] < 0.3)
    {
        if (!IsObserverMode(client, 6))
        {
            // 保存当前视角模式，切换到自由视角（模式6）
            g_iObserverMode[client] = GetEntProp(client, Prop_Send, "m_iObserverMode");
            PrintTranslatedCenter(client, "FreeLook");
            SetEntProp(client, Prop_Send, "m_iObserverMode", 6);
        }
        else
        {
            // 从自由视角恢复到之前的视角模式
            switch (g_iObserverMode[client])
            {
                case 4:
                {
                    PrintTranslatedCenter(client, "FirstPerson");
                    SetEntProp(client, Prop_Send, "m_iObserverMode", g_iObserverMode[client]);
                }
                case 5:
                {
                    PrintTranslatedCenter(client, "ThirdPerson");
                    SetEntProp(client, Prop_Send, "m_iObserverMode", g_iObserverMode[client]);
                }
                default:
                {
                    PrintTranslatedCenter(client, "ThirdPerson");
                    SetEntProp(client, Prop_Send, "m_iObserverMode", 5);
                }
            }
        }
        g_fDoubleClickTime[client] = fTime;
        // 拦截spec_prev命令，防止切换旁观目标时游戏重置m_iObserverMode
        return Plugin_Stop;
    }
    g_fDoubleClickTime[client] = fTime;
    return Plugin_Continue;
}

// 辅助函数：判断玩家当前是否为指定的视角模式
bool IsObserverMode(int client, int iObserver)
{
    return GetEntProp(client, Prop_Send, "m_iObserverMode") == iObserver;
}

// ==============================================================================
// 核心功能：强制修改 CTerrorPlayer 的 GoAFK 计时器
// 通过内存偏移直接修改延迟倒计时，使闲置动画瞬间完成
// ==============================================================================
static void GoAFKTimer(int client, float flDuration)
{
    // m_lookatPlayer 偏移 -12 即为 m_GoAFKTimer（通过逆向得出）
    static int m_GoAFKTimer = -1;
    if (m_GoAFKTimer == -1)
        m_GoAFKTimer = FindSendPropInfo("CTerrorPlayer", "m_lookatPlayer") - 12;

    // 设置计时器持续时长
    SetEntDataFloat(client, m_GoAFKTimer + 4, flDuration);
    // 设置计时器到期时间戳（当前时间 + 时长）
    SetEntDataFloat(client, m_GoAFKTimer + 8, GetGameTime() + flDuration);

    // 自由视角功能开启时，玩家进入闲置后提示操作方法
    if (g_iObserverModeEnabled == 1)
        CreateTimer(0.3, Timer_ShowObserverHint, GetClientUserId(client), TIMER_FLAG_NO_MAPCHANGE);
}

// 闲置后提示：延迟检测玩家是否已进入闲置状态，是则显示中心白字提示
public Action Timer_ShowObserverHint(Handle timer, int userid)
{
    int client = GetClientOfUserId(userid);
    if (client == 0 || !IsClientInGame(client))
        return Plugin_Stop;
    // 必须是旁观者且正在闲置某个生还者Bot
    if (GetClientTeam(client) != 1 || !iGetBotOfIdlePlayer(client))
        return Plugin_Stop;

    PrintTranslatedHint(client, "HintFreeLook");
    return Plugin_Stop;
}

// ==============================================================================
// 辅助函数：获取指定闲置玩家所控制的生还者 Bot
// ==============================================================================
int iGetBotOfIdlePlayer(int client)
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && IsFakeClient(i) && GetClientTeam(i) == 2 && IsClientIdle(i) == client)
            return i;
    }
    return 0;
}

// ==============================================================================
// 辅助函数：获取指定 Bot 的闲置玩家
// ==============================================================================
int IsClientIdle(int client)
{
    if (!HasEntProp(client, Prop_Send, "m_humanSpectatorUserID"))
        return 0;

    return GetClientOfUserId(GetEntProp(client, Prop_Send, "m_humanSpectatorUserID"));
}


// ==============================================================================
// 辅助函数：从地图任务信息中读取默认生还者角色组
// 返回值：2=一代角色组, 1=二代角色组
// ==============================================================================
int GetSurvivorSetMap()
{
    // 通过 SDKCall 获取当前地图的 mission info KeyValues
    Address pMissionInfo = SDKCall(g_hSDK_CTerrorGameRules_GetMissionInfo);
    // 从 mission info 中读取 "survivor_set" 键值，默认值为 2
    g_iOrignalSet        = pMissionInfo ? SDKCall(g_hSDK_KeyValues_GetInt, pMissionInfo, "survivor_set", 2) : 0;
    return g_iOrignalSet;
}

// ==============================================================================
// 初始化 gamedata：创建 SDKCall 以获取地图信息和 KeyValues 数据
// ==============================================================================
void InitGameData()
{
    char buffer[PLATFORM_MAX_PATH];
    BuildPath(Path_SM, buffer, sizeof buffer, "gamedata/%s.txt", GAMEDATA);
    if (!FileExists(buffer))
        SetFailState("\n==========\nMissing required file: \"%s\".\n==========", buffer);

    GameData hGameData = new GameData(GAMEDATA);
    if (!hGameData)
        SetFailState("Failed to load \"%s.txt\" gamedata.", GAMEDATA);

    // SDKCall：CTerrorGameRules::GetMissionInfo() —— 获取当前地图任务信息指针
    StartPrepSDKCall(SDKCall_Static);
    if (!PrepSDKCall_SetFromConf(hGameData, SDKConf_Signature, "CTerrorGameRules::GetMissionInfo"))
        SetFailState("Failed to find signature: \"CTerrorGameRules::GetMissionInfo\"");
    PrepSDKCall_SetReturnInfo(SDKType_PlainOldData, SDKPass_Plain);
    if (!(g_hSDK_CTerrorGameRules_GetMissionInfo = EndPrepSDKCall()))
        SetFailState("Failed to create SDKCall: \"CTerrorGameRules::GetMissionInfo\"");

    // SDKCall：KeyValues::GetInt() —— 从 KeyValues 对象中读取整数
    StartPrepSDKCall(SDKCall_Raw);
    if (!PrepSDKCall_SetFromConf(hGameData, SDKConf_Signature, "KeyValues::GetInt"))
        SetFailState("Failed to find signature: \"KeyValues::GetInt\"");
    PrepSDKCall_AddParameter(SDKType_String, SDKPass_Pointer);        // 键名
    PrepSDKCall_AddParameter(SDKType_PlainOldData, SDKPass_Plain);    // 默认值
    PrepSDKCall_SetReturnInfo(SDKType_PlainOldData, SDKPass_Plain);
    g_hSDK_KeyValues_GetInt = EndPrepSDKCall();
    if (!(g_hSDK_KeyValues_GetInt = EndPrepSDKCall()))
        SetFailState("Failed to create SDKCall: \"KeyValues::GetInt\"");

    delete hGameData;
}

/**
 * 按玩家语言输出屏幕中心文字。
 */
void PrintTranslatedCenter(int client, const char[] phrase)
{
    char buffer[254];
    SetGlobalTransTarget(client);
    Format(buffer, sizeof(buffer), "%t", phrase);
    PrintCenterText(client, "%s", buffer);
}

/**
 * 按玩家语言输出黑底提示文字。
 */
void PrintTranslatedHint(int client, const char[] phrase)
{
    char buffer[254];
    SetGlobalTransTarget(client);
    Format(buffer, sizeof(buffer), "%t", phrase);
    PrintHintText(client, "%s", buffer);
}
