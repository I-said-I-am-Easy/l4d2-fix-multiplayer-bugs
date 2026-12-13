#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <dhooks>

// ============================================================================
//  [L4D2] 阻止引擎自动闲置
//
//  只做两件事（目标版本：2243）：
//    ① 阻止「电击器复活玩家后」的自动闲置
//    ② 阻止「玩家挂机达到 director_afk_timeout」的自动闲置
//
//  不阻止：玩家主动 go_away_from_keyboard、其它插件强制发起的闲置。
//
//  ---------------------------------------------------------------------------
//  实现依据（反汇编 server_srv.so 2243 确认）
//
//    CTerrorPlayer::GoAwayFromKeyboard()   @0x009a2330
//      · 它唯一的 E8 调用者是 CTerrorPlayer::PreThink @0x009c7ed2
//      · 它内部调用 SurvivorBot::SetHumanSpectator() 完成"变成闲置者"
//
//    无论自动闲置由哪条路径触发（挂机超时 / 电击器复活 / 过图恢复），
//    最终都会走到这一个函数。在它的入口 Supercede，就等于掐掉所有自动闲置。
//
//  ---------------------------------------------------------------------------
//  关于"每帧拦截"（这不是 bug，是必然）
//
//    引擎在每次 PreThink 里都会重新计算 AFK 计时器（依据「最后活动时间」和
//    director_afk_timeout），然后判断是否该闲置。一个真正挂机的玩家，这个判断
//    每个 tick 都成立，所以我们每个 tick 都会拦一次（实测 128 次/秒 = 服务器
//    tickrate）。
//
//    曾经尝试在拦截时把计时器重新装填到未来，实测【完全无效】：引擎下一个 tick
//    就会重算并覆盖。因此本插件不做任何内存写入 —— 它只挂一个函数入口钩子，
//    既不依赖偏移，也不会因为写错字段破坏实体。
//
//  ---------------------------------------------------------------------------
//  如何区分"手动"与"自动"（一次性配额，不是时间窗）
//
//    go_away_from_keyboard 是客户端命令 → AddCommandListener 能拿到。
//    每收到一次命令，就给该玩家记一次【配额 = 1】，并记下时间戳用于过期。
//
//    GoAwayFromKeyboard 的 Pre 钩子：配额 > 0 时消耗一点并放行；否则拦截。
//
//    ⚠️ 早期版本用的是"5 秒时间窗"，有个真实漏洞：
//      命令收到后，如果那次闲置没有真正发生（被别的插件冷却拦掉、或玩家条件
//      不满足），时间窗会一直挂着；之后 5 秒内引擎的【自动】闲置尝试都会被
//      误放行。改成一次性配额后，一次命令最多只能放行一次调用，堵住了这个洞。
//
//    ✔ 关于"延迟闲置"（实测确认，不必担心配额存活时间太短）：
//      All_round_go_away 的 xiaolinRM_goafk_*_interval 并不是延迟执行同一个
//      闲置，而是在间隔到期后【重新发出一次 go_away_from_keyboard 命令】
//      （其 OnPlayerRunCmd 里的 FakeClientCommand）。所以每一次真正的闲置
//      尝试前面都紧跟着一次命令 → 配额总是新鲜的。
//      实测日志（间隔 3 秒、本插件配额存活 0.1 秒）：
//          23:27:00  收到手动 go_away_from_keyboard，发放 1 份配额
//          23:27:03  收到手动 go_away_from_keyboard，发放 1 份配额   ← 重新发出
//          23:27:03  放行（玩家手动闲置，剩余配额 0）
//      配额存活时间只需要覆盖"命令 → 引擎调用"之间的几拍，与闲置间隔无关。
//
//    其它插件若通过「写 m_GoAFKTimer」或「L4D_GoAwayFromKeyboard native」
//    直接调用（绕过命令，即不会触发上面的命令监听），必须调用
//    BlockAutoIdle_AllowOnce(client) 放行一次。rygive.sp 的团队控制闲置就是
//    这种情况，已在其源码里接入。
// ============================================================================

#define PLUGIN_VERSION      "1.0.0"
#define GAMEDATA            "All_round_block_auto_idle"

#define DEFAULT_CREDIT_TTL  1.0     // 手动配额的存活时间（秒）。
                                    //   只需覆盖"命令 → 引擎调用 GoAwayFromKeyboard"之间的几拍，
                                    //   与 All_round_go_away 的闲置间隔无关（它会重新发出命令）。
                                    //   设小一点可以缩小"命令没生效时配额被自动闲置蹭掉"的窗口。
#define LOG_THROTTLE_NORMAL 60.0    // 稳态下每个玩家的"已拦截"日志最短间隔（秒）
public Plugin myinfo =
{
    name        = "[L4D2] 阻止引擎自动闲置",
    author      = "Easy | DeepSeek",
    description = "阻止引擎自动闲置；向强制闲置插件提供申请接口（部分强制闲置插件会用到）",
    version     = PLUGIN_VERSION,
    url         = ""
};

ConVar        g_cEnable;
ConVar        g_cCreditTtl;
ConVar        g_cDebug;

bool          g_bEnable    = true;
float         g_fCreditTtl = DEFAULT_CREDIT_TTL;
bool          g_bDebug;

int           g_iManualCredit[MAXPLAYERS + 1];    // 剩余可放行次数（每收到一次手动命令 +1）
float         g_fManualTime[MAXPLAYERS + 1];      // 配额产生的时间戳（用于 ttl > 0 的过期判断）
int           g_iCreditTick[MAXPLAYERS + 1];      // 配额产生时的 tick（用于 ttl = 0 的"下一帧"判断）
bool          g_bAllowOnce[MAXPLAYERS + 1];       // 其它插件通过 native 申请的一次性放行
float         g_fLastBlockLog[MAXPLAYERS + 1];    // 每个玩家上次写"已拦截"日志的时间（节流用）
bool          g_bLoggedOnce[MAXPLAYERS + 1];      // 该玩家是否已经记录过第一次拦截
int           g_iBlocked[MAXPLAYERS + 1];         // 每个玩家被拦截的累计次数

DynamicDetour g_hGoAwayDetour;

int           g_iBlockCount;    // 全局累计拦截次数（诊断用）

// ============================================================================
// 原生接口：给其它插件放行一次强制闲置
// ============================================================================
public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int errMax)
{
    CreateNative("BlockAutoIdle_AllowOnce", Native_AllowOnce);
    CreateNative("BlockAutoIdle_IsEnabled", Native_IsEnabled);
    RegPluginLibrary("All_round_block_auto_idle");
    return APLRes_Success;
}

public any Native_AllowOnce(Handle plugin, int numParams)
{
    int client = GetNativeCell(1);
    if (client >= 1 && client <= MaxClients)
        g_bAllowOnce[client] = true;
    return 0;
}

public any Native_IsEnabled(Handle plugin, int numParams)
{
    return g_bEnable;
}

// ============================================================================
// 启动
// ============================================================================
public void OnPluginStart()
{
    LoadTranslations("All_round_block_auto_idle.phrases");
    g_cEnable = CreateConVar("All_round_block_auto_idle_enable", "1",
                             "=== 是否阻止引擎自动闲置（0：否 | 1：是） === ", _, true, 0.0, true, 1.0);
    g_cEnable.AddChangeHook(OnCvarChanged);

    g_cCreditTtl = CreateConVar("All_round_block_auto_idle_manual_ttl", "0.0",
                                "=== 手动闲置配额的存活时间（秒 | 0：配额只在收到命令的那一帧内有效（仅放行同帧的一次调用）） === ",
                                _, true, 0.0, true, 30.0);
    g_cCreditTtl.AddChangeHook(OnCvarChanged);

    g_cDebug = CreateConVar("All_round_block_auto_idle_debug", "0",
                            "=== 调试日志（0：关 | 1：开，每个挂机玩家最多每分钟一条） === ", _, true, 0.0, true, 1.0);
    g_cDebug.AddChangeHook(OnCvarChanged);

    SyncCvars();

    AddCommandListener(OnCommand_GoAway, "go_away_from_keyboard");

    RegConsoleCmd("sm_block_auto_idle_probe", Cmd_Probe,
                  "诊断：打印自动闲置拦截器的状态");

    CreateDetour();

    //自动生成cfg
    AutoExecConfig(true, "All_round_block_auto_idle");

    // 加载信息归入调试开关，避免未开调试时刷日志
    if (g_bDebug)
        LogMessage("[BlockAutoIdle] 已加载 version=%s enable=%d credit_ttl=%.1f",
                   PLUGIN_VERSION, g_bEnable, g_fCreditTtl);
}

public void OnAllPluginsLoaded()
{
    // gamedata 若在 OnPluginStart 里加载失败，这里再试一次（此时所有扩展都已就绪）
    if (g_hGoAwayDetour == null)
        CreateDetour();
}

public void OnPluginEnd()
{
    if (g_hGoAwayDetour != null)
    {
        g_hGoAwayDetour.Disable(Hook_Pre, DD_GoAwayFromKeyboard_Pre);
        delete g_hGoAwayDetour;
        g_hGoAwayDetour = null;
    }
}

public void OnClientPutInServer(int client)
{
    ResetClient(client);
}

public void OnClientDisconnect(int client)
{
    ResetClient(client);
}

void ResetClient(int client)
{
    g_iManualCredit[client] = 0;
    g_fManualTime[client]   = 0.0;
    g_iCreditTick[client]   = 0;
    g_bAllowOnce[client]    = false;
    g_fLastBlockLog[client] = 0.0;
    g_bLoggedOnce[client]   = false;
    g_iBlocked[client]      = 0;
}

public void OnCvarChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
    SyncCvars();
}

void SyncCvars()
{
    g_bEnable    = g_cEnable.BoolValue;
    g_fCreditTtl = g_cCreditTtl.FloatValue;
    g_bDebug     = g_cDebug.BoolValue;
}

// ============================================================================
// 创建 GoAwayFromKeyboard 的入口钩子
// ============================================================================
void CreateDetour()
{
    GameData gd = new GameData(GAMEDATA);
    if (gd == null)
    {
        SetFailState("无法加载 gamedata: %s.txt（应位于 addons/sourcemod/gamedata/）", GAMEDATA);
        return;
    }

    g_hGoAwayDetour = DynamicDetour.FromConf(gd, "DD::CTerrorPlayer::GoAwayFromKeyboard");
    if (g_hGoAwayDetour == null)
    {
        delete gd;
        SetFailState("无法创建 DynamicDetour: \"DD::CTerrorPlayer::GoAwayFromKeyboard\"");
        return;
    }

    if (!g_hGoAwayDetour.Enable(Hook_Pre, DD_GoAwayFromKeyboard_Pre))
    {
        delete gd;
        SetFailState("DD::CTerrorPlayer::GoAwayFromKeyboard 的 Pre 钩子启用失败");
        return;
    }

    delete gd;

    if (g_bDebug)
        LogMessage("[BlockAutoIdle] GoAwayFromKeyboard Pre 钩子已启用");
}

// ============================================================================
// 尝试消费一份手动闲置配额。返回 true 表示本次调用应当放行。
//
//   g_fCreditTtl > 0 ：配额在存活时间内有效，放行一次后立即清空。
//   g_fCreditTtl = 0 ：配额只在【命令所在帧的下一帧】放行一次。
//
// 为什么 ttl = 0 要用"下一帧"而不是"本帧"：
//   引擎并不是在处理 go_away_from_keyboard 命令的同一 tick 内调用
//   GoAwayFromKeyboard，而是在下一 tick 由 PreThink 触发（All_round_go_away
//   的延迟闲置也是通过重新发出命令实现的，同样如此）。若把配额限定为"仅本帧"，
//   手动闲置会被本插件自己挡掉。这里用 GetGameTickCount() 精确判定 tick + 1。
//
//   三种情况：
//     nowTick <= 命令帧      → 还没到下一帧，保留配额，本次先拦截
//     nowTick == 命令帧 + 1  → 正是下一帧，放行并清空配额
//     nowTick >  命令帧 + 1  → 错过窗口，作废配额
// ============================================================================
bool TryConsumeManualCredit(int client)
{
    if (g_fCreditTtl <= 0.0)
    {
        int nowTick = GetGameTickCount();

        if (nowTick <= g_iCreditTick[client])
            return false;    // 还没到下一帧，保留配额

        if (nowTick == g_iCreditTick[client] + 1)
        {
            g_iManualCredit[client] = 0;    // 放行并清空
            return true;
        }

        g_iManualCredit[client] = 0;    // 错过窗口，作废
        return false;
    }

    // ttl > 0：按时间判断
    if ((GetGameTime() - g_fManualTime[client]) <= g_fCreditTtl)
    {
        g_iManualCredit[client] = 0;    // 放行并清空
        return true;
    }

    g_iManualCredit[client] = 0;    // 过期，作废
    return false;
}

// ============================================================================
// 核心：GoAwayFromKeyboard 入口
//
//   放行：① 其它插件通过 BlockAutoIdle_AllowOnce() 申请的一次性放行
//         ② 玩家手动 go_away_from_keyboard 产生的配额（每次命令只放行一次调用）
//   拦截：其它一切 —— 挂机超时、电击器复活后的闲置、过图恢复的闲置
// ============================================================================
public MRESReturn DD_GoAwayFromKeyboard_Pre(int pThis, DHookReturn hReturn)
{
    if (!g_bEnable)
        return MRES_Ignored;

    if (pThis < 1 || pThis > MaxClients)
        return MRES_Ignored;

    // 只处理【真人 + 生还者阵营】。
    //   · Bot：引擎每帧都会对 Bot 调用本函数（即使生还者阵营里一个真人也没有），
    //     对 Bot 的闲置做拦截没有意义；放行可避免无谓拦截与刷日志。
    //   · 旁观者 / 感染者：闲置对这些阵营无意义，放行。
    if (!IsClientInGame(pThis) || IsFakeClient(pThis) || GetClientTeam(pThis) != 2)
        return MRES_Ignored;

    // ① 插件申请的放行
    if (g_bAllowOnce[pThis])
    {
        g_bAllowOnce[pThis] = false;
        if (g_bDebug)
            LogMessage("[BlockAutoIdle] client=%d 放行（其它插件申请）", pThis);
        return MRES_Ignored;
    }

    // ② 玩家手动闲置配额（一次性：放行后立即清空，不会反复放行）
    if (g_iManualCredit[pThis] > 0 && TryConsumeManualCredit(pThis))
    {
        if (g_bDebug)
            LogMessage("[BlockAutoIdle] client=%d 放行（玩家手动闲置）", pThis);
        return MRES_Ignored;
    }

    // ③ 其余一律拦截
    g_iBlockCount++;
    g_iBlocked[pThis]++;

    // 日志：第一次拦截必记（方便确认钩子在起作用），之后每分钟最多一条
    if (g_bDebug)
    {
        float now   = GetGameTime();
        bool  first = !g_bLoggedOnce[pThis];

        if (first || (now - g_fLastBlockLog[pThis]) >= LOG_THROTTLE_NORMAL)
        {
            g_bLoggedOnce[pThis]   = true;
            g_fLastBlockLog[pThis] = now;

            LogMessage("[BlockAutoIdle] client=%d 拦截引擎自动闲置（该玩家累计 %d 次，全局累计 %d 次%s）",
                       pThis, g_iBlocked[pThis], g_iBlockCount,
                       first ? "，首次" : "，之后每分钟最多一条");
        }
    }

    return MRES_Supercede;
}

// ============================================================================
// 命令监听：为玩家手动闲置发放一份配额
// ============================================================================
public Action OnCommand_GoAway(int client, const char[] command, int argc)
{
    // 命令来自服务器自身时 client 可能为 0，这里只处理真人
    if (client < 1 || client > MaxClients)
        return Plugin_Continue;
    if (!IsClientInGame(client) || IsFakeClient(client))
        return Plugin_Continue;

    g_iManualCredit[client] = 1;    // 一次命令 = 一份配额
    g_fManualTime[client]   = GetGameTime();
    g_iCreditTick[client]   = GetGameTickCount();    // ttl=0 时据此判定"下一帧"

    if (g_bDebug)
        LogMessage("[BlockAutoIdle] client=%d 收到手动 go_away_from_keyboard，发放 1 份放行配额（%s，tick=%d）",
                   client,
                   (g_fCreditTtl <= 0.0) ? "仅下一帧有效" : "有效期内有效",
                   g_iCreditTick[client]);

    return Plugin_Continue;
}

// ============================================================================
// 诊断命令
// ============================================================================
public Action Cmd_Probe(int client, int args)
{
    Report("===== sm_block_auto_idle_probe =====");
    Report("版本 %s   开关 enable=%d   配额存活=%.1f 秒%s   debug=%d",
           PLUGIN_VERSION, g_bEnable, g_fCreditTtl,
           (g_fCreditTtl <= 0.0) ? "（仅命令的下一帧有效）" : "", g_bDebug);
    Report("GoAwayFromKeyboard 钩子 = %s", (g_hGoAwayDetour != null) ? "已启用 ✅" : "未建立 ❌");
    Report("全局累计拦截 = %d 次", g_iBlockCount);

    int found = 0;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || IsFakeClient(i))
            continue;

        found++;
        Report("client=%2d 阵营=%d 存活=%d  该玩家已拦截=%d 次  剩余配额=%d  一次性放行=%s",
               i, GetClientTeam(i), IsPlayerAlive(i), g_iBlocked[i],
               g_iManualCredit[i],
               g_bAllowOnce[i] ? "是" : "否");
    }
    if (found == 0)
        Report("当前无真人玩家，无法取样。");

    if (client > 0 && IsClientInGame(client))
        TChat(client, "DiagWritten");

    return Plugin_Handled;
}

static void Report(const char[] fmt, any...)
{
    char buf[512];
    VFormat(buf, sizeof(buf), fmt, 2);

    PrintToServer("[BlockAutoIdle] %s", buf);
    LogMessage("%s", buf);
}

void TChat(int client, const char[] phrase)
{
    char buffer[254];
    SetGlobalTransTarget(client);
    Format(buffer, sizeof(buffer), "%t", phrase);
    PrintToChat(client, "%s", buffer);
}
