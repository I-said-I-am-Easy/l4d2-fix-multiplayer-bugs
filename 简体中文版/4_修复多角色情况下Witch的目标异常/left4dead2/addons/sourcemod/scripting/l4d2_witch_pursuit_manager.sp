/**
 * l4d2_witch_pursuit_manager
 *
 * 让女巫（Witch）在生还者发生"交接"时保持追击目标。
 *
 * ---------------------------------------------------------------------------
 * 背景
 *   引擎的 WitchAttack 用一个 CBaseHandle 记录受害者：
 *     +0x34  受害者句柄（低 12 位 = 实体索引）
 *     +0x38  受害者角色（仅 WitchAttack 有此字段）
 *   原版 GetVictim() 在角色有效时会走 GetPlayerByCharacter()，
 *   即"按角色取索引最小的生还者"，同角色多人时会追错人。
 *
 *   而玩家闲置 / 切旁观 / 掉线 / Bot 被接管时，受害者实体会被替换，
 *   旧句柄失效，女巫就会丢失目标（表现为重新索敌或逃跑）。
 *
 * ---------------------------------------------------------------------------
 * 做法
 *   ① 机器码补丁：WitchAttack::GetVictim 的条件跳转改为无条件走实体句柄
 *      · Linux 是 jz → jmp
 *      · Windows 编译器反写成 jnz，必须改为 EB 00（跳到下一条指令）
 *      → 解决"同角色追错人"。
 *
 *   ② 交接时把受害者改指到"引擎刚创建的接替者"
 *      · ReplaceWithBot  Pre/Post：引擎明确创建承接 Bot 的路径
 *      · TakeOverBot     Pre/Post：玩家接管 Bot
 *      · CTerrorPlayer::ChangeTeam Post：Windows 把 ReplaceWithBot 内联进这里，
 *        直接旁观/离开生还者时只能靠这个入口拿承接 Bot
 *      改写用的句柄由 CBaseEntity::GetRefEHandle 取得（含正确序列号），
 *      并写入本图内可复用的别名表，供之后才创建的 WitchKillIncapVictim 使用。
 *
 *   不使用角色索引推断目标；所有实体都来自引擎自身的交接信号。
 *   目标是否仍然有效由插件自己决定：旧玩家句柄必须先走交接别名；
 *   已经指向有效生还者 Bot 的句柄则不能被旧别名反向覆盖。
 *
 * ---------------------------------------------------------------------------
 * 触发点
 *   · WitchAttack / WitchKillIncapVictim 的 OnActionCreated → 登记对象
 *   · WitchAttack / WitchKillIncapVictim 的 OnActionDestroyed → 注销对象
 *   · ReplaceWithBot / TakeOverBot / CTerrorPlayer::ChangeTeam 的 detour
 *
 * ---------------------------------------------------------------------------
 * 为何用 actions 扩展而非 DHooks
 *   WitchAttack::OnStart / Update / OnContact 返回 ActionResult<T>（结构体），
 *   GCC 用隐藏的 sret 首参传回，DHooks 不建模该隐式参数，会导致 call 0x0 崩溃。
 *   actions 扩展在 C++ 层以正确 ABI 拦截，并暴露 OnActionCreated / OnActionDestroyed 回调。
 *
 * 依赖：actions 扩展（3.9.2+；4.x 接口变动较大，需确认兼容性）、dhooks 扩展
 */

#pragma newdecls required
#pragma semicolon 1

#include <sourcemod>
#include <sdktools>
#include <actions>
#include <dhooks>

#define PLUGIN_VERSION       "1.0.0"

#define OFF_VICTIM_ENTINDEX  52    // 0x34 受害者 CBaseHandle
#define OFF_VICTIM_CHARACTER 56    // 0x38 受害者角色（8 = 走实体句柄分支）
// GetVictim 条件跳转的偏移随引擎/编译器版本不同，故运行时按字节模式扫描
#define GETVICTIM_SCAN_MAX   64

#define MAX_EDICTS           2048
#define MAX_ALIAS            32
#define MAX_TAKEOVER         4

ConVar    g_cEnable;
ConVar    g_cDebug;
ConVar    g_cSafeZone;
ConVar    g_cSwitchSurvivor;    // 是否允许女巫把目标切换成生还者
ConVar    g_cSwitchInfected;    // 是否允许女巫把目标切换成感染者

Handle    g_hSDK_GetRefEHandle;

Handle    g_hDH_ReplaceWithBot;
Handle    g_hDH_TakeOverBot;
Handle    g_hDH_ChangeTeam;
Handle    g_hDH_SetVictim;

Address   g_pGetVictim      = Address_Null;
int       g_iGetVictimOrig  = -1;    // 原条件跳转 opcode
int       g_iGetVictimOrig2 = -1;    // Windows jnz 的第二字节（位移），Linux 为 -1
int       g_iGetVictimOff   = -1;    // 扫描到的条件跳转偏移（-1 = 未找到）
bool      g_bGetVictimPatched;       // 当前是否真正写入了 GetVictim 补丁

// 已知的女巫动作对象（WitchAttack / WitchKillIncapVictim 的对象地址）
ArrayList g_aObj;
StringMap g_hObjActor;       // addr → Witch 实体索引
StringMap g_hObjIsAttack;    // addr → 是否 WitchAttack

// 交接别名表：旧实体索引 → 当前承接实体索引
// 倒地攻击动作会被引擎反复销毁/重建，因此别名在本图内可复用。
int       g_iAliasOld[MAX_ALIAS];
int       g_iAliasNew[MAX_ALIAS];
int       g_iAliasCount;

// ReplaceWithBot 的前后快照
int       g_iSnapBot[MAXPLAYERS + 1];
int       g_iSnapCount;

// TakeOverBot 前记录的"绑定到该玩家的 Bot"（可能有多台）
int       g_iTakeOverList[MAXPLAYERS + 1][MAX_TAKEOVER];
int       g_iTakeOverCount[MAXPLAYERS + 1];

// ChangeTeam 前后快照：Windows 的 ReplaceWithBot 被内联进 ChangeTeam
int       g_iChangeSnapBot[MAXPLAYERS + 1];
int       g_iChangeSnapCount;
int       g_iChangeOldTeam[MAXPLAYERS + 1];

/**
 * 调试输出：由 l4d2_witch_pursuit_manager_debug 统一控制（0/1）
 */
void      WLog(const char[] fmt, any...)
{
    if (g_cDebug.IntValue <= 0)
        return;

    char buf[256];
    VFormat(buf, sizeof(buf), fmt, 2);
    PrintToServer("[WitchTarget] %s", buf);
}

public Plugin myinfo =
{
    name        = "l4d2_witch_pursuit_manager",
    author      = "DeepSeek | Easy | 小燐RM",
    description = "修复多角色情况下Witch的目标异常",
    version     = PLUGIN_VERSION,
    url         = ""
};

// ============================================================================
// 生命周期
// ============================================================================
public void OnPluginStart()
{
    g_cEnable   = CreateConVar("l4d2_witch_pursuit_manager_enable", "1",
                               "=== 插件总开关（0：关 | 1：开） === ", FCVAR_NOTIFY, true, 0.0, true, 1.0);
    g_cDebug    = CreateConVar("l4d2_witch_pursuit_manager_debug", "0",
                               "=== 调试输出（0：关闭 | 1：开启） === ",
                               FCVAR_NOTIFY, true, 0.0, true, 1.0);
    g_cSafeZone = CreateConVar("l4d2_witch_pursuit_manager_safezone", "0",
                               "=== 允许女巫进入安全区域追击（0：否 | 1：是） === ",
                               FCVAR_NOTIFY, true, 0.0, true, 1.0);

    g_cEnable.AddChangeHook(OnEnableChanged);

    g_cSwitchSurvivor = CreateConVar("l4d2_witch_pursuit_manager_switch_survivor", "1",
                                     "=== 女巫是否可以把目标转移至其他生还者（0：否 | 1：是） === ", FCVAR_NOTIFY, true, 0.0, true, 1.0);
    g_cSwitchInfected = CreateConVar("l4d2_witch_pursuit_manager_switch_infected", "0",
                                     "=== 女巫是否可以把目标转移至感染者（0：否 | 1：是） === ", FCVAR_NOTIFY, true, 0.0, true, 1.0);

    AutoExecConfig(true, "l4d2_witch_pursuit_manager");

    g_aObj         = new ArrayList();
    g_hObjActor    = new StringMap();
    g_hObjIsAttack = new StringMap();

    GameData hGd   = new GameData("l4d2_witch_pursuit_manager");
    if (hGd == null)
        SetFailState("gamedata/l4d2_witch_pursuit_manager.txt 加载失败");

    SetupGetVictimPatch(hGd);
    SetupSDKCall(hGd);
    SetupHandoverDetours(hGd);
    SetupVictimSwitchDetour(hGd);
    delete hGd;

    HookEvent("player_spawn", Event_Changed, EventHookMode_Post);
    HookEvent("player_team", Event_Changed, EventHookMode_Post);
    HookEvent("player_disconnect", Event_Changed, EventHookMode_Post);
}

public void OnPluginEnd()
{
    delete g_hObjActor;
    delete g_hObjIsAttack;

    if (g_bGetVictimPatched
        && g_pGetVictim != Address_Null
        && g_iGetVictimOff >= 0
        && g_iGetVictimOrig != -1)
    {
        StoreToAddress(g_pGetVictim + view_as<Address>(g_iGetVictimOff),
                       g_iGetVictimOrig, NumberType_Int8);
        if (g_iGetVictimOrig2 != -1)
            StoreToAddress(g_pGetVictim + view_as<Address>(g_iGetVictimOff + 1),
                           g_iGetVictimOrig2, NumberType_Int8);
    }
}

/**
 * 总开关切换：运行时启用/还原 GetVictim 补丁
 */
public void OnEnableChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
    if (g_pGetVictim == Address_Null || g_iGetVictimOff < 0)
        return;

    Address p = g_pGetVictim + view_as<Address>(g_iGetVictimOff);

    if (g_cEnable.BoolValue)
    {
        if (!g_bGetVictimPatched)
        {
            StoreToAddress(p, 0xEB, NumberType_Int8);
            if (g_iGetVictimOrig2 != -1)
                StoreToAddress(p + view_as<Address>(1), 0x00, NumberType_Int8);

            g_bGetVictimPatched = true;
            WLog("已启用");
        }
    }
    else
    {
        if (g_bGetVictimPatched)
        {
            StoreToAddress(p, g_iGetVictimOrig, NumberType_Int8);
            if (g_iGetVictimOrig2 != -1)
                StoreToAddress(p + view_as<Address>(1), g_iGetVictimOrig2, NumberType_Int8);

            g_bGetVictimPatched = false;
        }

        g_iAliasCount = 0;
        WLog("已停用（GetVictim 补丁已还原）");
    }
}

// ============================================================================
// ① GetVictim 补丁：固定按 entindex 取目标
// ============================================================================
/**
 * 在 GetVictim 开头扫描 `cmp eax, 8` 之后的条件跳转
 *
 * 字节模式：83 F8 08 {74|75}
 *   Linux 通常是 jz；Windows 编译器可能反写成 jnz。
 *   因此不硬编码偏移，也不假设跳转方向，按模式定位后由调用方决定补丁字节。
 *
 * @return 条件跳转 opcode 的偏移；找不到返回 -1
 */
int FindGetVictimBranch(Address func, int maxScan)
{
    for (int i = 0; i + 3 < maxScan; i++)
    {
        int b0 = LoadFromAddress(func + view_as<Address>(i), NumberType_Int8);
        if (b0 != 0x83) continue;
        int b1 = LoadFromAddress(func + view_as<Address>(i + 1), NumberType_Int8);
        if (b1 != 0xF8) continue;
        int b2 = LoadFromAddress(func + view_as<Address>(i + 2), NumberType_Int8);
        if (b2 != 0x08) continue;
        int b3 = LoadFromAddress(func + view_as<Address>(i + 3), NumberType_Int8);
        if (b3 == 0x74 || b3 == 0x75)
            return i + 3;
    }

    return -1;
}

void SetupGetVictimPatch(GameData hGd)
{
    g_pGetVictim = hGd.GetAddress("WitchAttack::GetVictim");
    if (g_pGetVictim == Address_Null)
    {
        LogError("[WitchTarget] 找不到 WitchAttack::GetVictim，补丁未应用");
        return;
    }

    g_iGetVictimOff = FindGetVictimBranch(g_pGetVictim, GETVICTIM_SCAN_MAX);
    if (g_iGetVictimOff < 0)
    {
        LogError("[WitchTarget] 未能在 GetVictim 前 %d 字节内找到条件跳转，补丁未应用", GETVICTIM_SCAN_MAX);
        g_pGetVictim = Address_Null;
        return;
    }

    Address p        = g_pGetVictim + view_as<Address>(g_iGetVictimOff);
    int     b        = LoadFromAddress(p, NumberType_Int8);

    g_iGetVictimOrig = b;
    if (b == 0x75)
        g_iGetVictimOrig2 = LoadFromAddress(p + view_as<Address>(1), NumberType_Int8);

    // 总开关关闭时只记录原始字节，不修改引擎代码；
    // 之后运行时把 cvar 改为 1，再由 OnEnableChanged 应用。
    if (!g_cEnable.BoolValue)
    {
        WLog("总开关关闭：GetVictim 补丁暂不应用");
        return;
    }

    // Linux 2243：jz → jmp，跳过按角色索引查找，直接走实体句柄分支。
    // Windows 2243：编译器把同一条件反写成 jnz（条件不满足时跳到角色索引分支），
    //   因此不能只把 0x75 改成 0xEB —— 那样反而会强制跳到角色索引分支。
    //   正确做法是把 jnz 改成“跳到下一条指令”（EB 00），让所有角色都走句柄分支。
    if (b == 0x75)
    {
        StoreToAddress(p, 0xEB, NumberType_Int8);
        StoreToAddress(p + view_as<Address>(1), 0x00, NumberType_Int8);
    }
    else
    {
        StoreToAddress(p, 0xEB, NumberType_Int8);
    }

    g_bGetVictimPatched = true;

    WLog("GetVictim 补丁已应用（偏移 %d：0x%X → 0xEB%s）",
         g_iGetVictimOff, b, b == 0x75 ? "，jnz 改为跳下一条指令" : "");
}

// ============================================================================
// ② SDKCall：取引擎 CBaseHandle
// ============================================================================
void SetupSDKCall(GameData hGd)
{
    StartPrepSDKCall(SDKCall_Entity);
    if (!PrepSDKCall_SetFromConf(hGd, SDKConf_Signature, "CBaseEntity::GetRefEHandle"))
    {
        LogError("[WitchTarget] 找不到 CBaseEntity::GetRefEHandle");
        return;
    }

    PrepSDKCall_SetReturnInfo(SDKType_PlainOldData, SDKPass_Plain);
    g_hSDK_GetRefEHandle = EndPrepSDKCall();

    if (g_hSDK_GetRefEHandle == null)
        LogError("[WitchTarget] 创建 GetRefEHandle SDKCall 失败");
    else
        WLog("GetRefEHandle SDKCall 就绪");
}

/**
 * 取实体的 CBaseHandle（含引擎序列号）
 *
 * 不能用 EntIndexToEntRef：它的编码与 CBaseHandle 不同，
 * 引擎在 WitchKillIncapVictim::Update 里会比较序列号，不符即判定目标失效。
 */
int GetHandle(int ent)
{
    if (g_hSDK_GetRefEHandle == null || ent <= 0 || ent > MAX_EDICTS)
        return 0;

    int r = SDKCall(g_hSDK_GetRefEHandle, ent);
    if (r == 0)
        return 0;

    if ((r & 0xFFF) == ent)    // 直接返回句柄
        return r;

    int v = LoadFromAddress(view_as<Address>(r), NumberType_Int32);    // 返回引用
    return ((v & 0xFFF) == ent) ? v : 0;
}

// ============================================================================
// 对象登记
// ============================================================================
public void OnActionCreated(BehaviorAction action, int actor, const char[] name, ActionId id)
{
    bool isAttack = StrEqual(name, "WitchAttack");
    bool isKill   = StrEqual(name, "WitchKillIncapVictim");

    if (!isAttack && !isKill)
        return;

    if (!g_cEnable.BoolValue)
        return;

    Address addr = view_as<Address>(action);
    if (view_as<int>(addr) < 0x10000)    // 不是对象地址
        return;

    char key[16];
    IntToString(view_as<int>(addr), key, sizeof(key));

    if (g_aObj.FindValue(addr) == -1)
    {
        g_aObj.Push(addr);
        WLog("对象登记：%s actor=%d addr=%d", name, actor, view_as<int>(addr));
    }

    g_hObjActor.SetValue(key, actor, false);
    g_hObjIsAttack.SetValue(key, isAttack, false);

    // Windows 的 WitchAttack 在 Update 里会直接按 +0x38 的角色索引调用
    // GetPlayerByCharacter，不经过 GetVictim。把角色字段固定为 8，
    // 引擎就会走 +0x34 的实体句柄分支，从而按实体而不是角色索引追人。
    //
    // 只对 WitchAttack 这样做：WitchKillIncapVictim 的 +0x38 是内嵌的
    // CountdownTimer 对象（不是角色字段），写 8 会让引擎把它当指针调用，
    // 倒地击杀阶段会 EXCEPTION_ACCESS_VIOLATION_READ 0x8。
    if (isAttack)
    {
        int oldChar = LoadFromAddress(addr + view_as<Address>(OFF_VICTIM_CHARACTER), NumberType_Int32);
        if (oldChar != 8)
        {
            StoreToAddress(addr + view_as<Address>(OFF_VICTIM_CHARACTER), 8, NumberType_Int32);
            WLog("目标角色字段：%d → 8（强制实体句柄路径）", oldChar);
        }
    }

    if (isKill)
    {
        // WitchKillIncapVictim 没有 Update 回调，创建时就直接同步
        // WitchAttack 当前锁定的实体句柄，避免拿到交接前的旧句柄。
        int current = GetWitchAttackTarget(actor);
        if (current != 0)
        {
            StoreToAddress(addr + view_as<Address>(OFF_VICTIM_ENTINDEX), current, NumberType_Int32);
            WLog("Incap目标同步：actor=%d handle=0x%X", actor, current);
        }
        else
        {
            // 没有存活的 WitchAttack 时才退回别名表
            ApplyAlias(addr);
        }
    }
}

int GetWitchAttackTarget(int actor)
{
    char key[16];
    int  objActor;
    int  isAttack;

    for (int i = 0; i < g_aObj.Length; i++)
    {
        Address addr = g_aObj.Get(i);
        if (addr == Address_Null)
            continue;

        IntToString(view_as<int>(addr), key, sizeof(key));

        if (!g_hObjActor.GetValue(key, objActor) || objActor != actor)
            continue;
        if (!g_hObjIsAttack.GetValue(key, isAttack) || !isAttack)
            continue;

        return LoadFromAddress(addr + view_as<Address>(OFF_VICTIM_ENTINDEX), NumberType_Int32);
    }

    return 0;
}

public void OnActionDestroyed(BehaviorAction action, int actor, const char[] name, ActionId id)
{
    if (!StrEqual(name, "WitchAttack") && !StrEqual(name, "WitchKillIncapVictim"))
        return;

    Address addr = view_as<Address>(action);
    int     pos  = g_aObj.FindValue(addr);
    if (pos == -1)
        return;

    g_aObj.Erase(pos);

    char key[16];
    IntToString(view_as<int>(addr), key, sizeof(key));
    g_hObjActor.Remove(key);
    g_hObjIsAttack.Remove(key);

    WLog("对象注销：%s addr=%d", name, view_as<int>(addr));
}

// ============================================================================
// 交接：ReplaceWithBot / TakeOverBot / CTerrorPlayer::ChangeTeam
// ============================================================================
void SetupHandoverDetours(GameData hGd)
{
    g_hDH_ReplaceWithBot = DHookCreateDetour(Address_Null, CallConv_THISCALL,
                                             ReturnType_Int, ThisPointer_CBaseEntity);
    if (g_hDH_ReplaceWithBot != null
        && DHookSetFromConf(g_hDH_ReplaceWithBot, hGd, SDKConf_Signature, "CTerrorPlayer::ReplaceWithBot"))
    {
        DHookAddParam(g_hDH_ReplaceWithBot, HookParamType_Bool);
        DHookEnableDetour(g_hDH_ReplaceWithBot, false, Hook_ReplaceWithBot_Pre);
        DHookEnableDetour(g_hDH_ReplaceWithBot, true, Hook_ReplaceWithBot_Post);
    }
    else
    {
        LogError("[WitchTarget] detour 失败：ReplaceWithBot");
        g_hDH_ReplaceWithBot = null;
    }

    g_hDH_TakeOverBot = DHookCreateDetour(Address_Null, CallConv_THISCALL,
                                          ReturnType_Int, ThisPointer_CBaseEntity);
    if (g_hDH_TakeOverBot != null
        && DHookSetFromConf(g_hDH_TakeOverBot, hGd, SDKConf_Signature, "CTerrorPlayer::TakeOverBot"))
    {
        DHookAddParam(g_hDH_TakeOverBot, HookParamType_Bool);
        DHookEnableDetour(g_hDH_TakeOverBot, false, Hook_TakeOverBot_Pre);
        DHookEnableDetour(g_hDH_TakeOverBot, true, Hook_TakeOverBot_Post);
        WLog("交接 detour 就绪：ReplaceWithBot / TakeOverBot");
    }
    else
    {
        LogError("[WitchTarget] detour 失败：TakeOverBot");
        g_hDH_TakeOverBot = null;
    }

    // CTerrorPlayer::ChangeTeam 返回 int，不能声明成 Void
    g_hDH_ChangeTeam = DHookCreateDetour(Address_Null, CallConv_THISCALL,
                                         ReturnType_Int, ThisPointer_CBaseEntity);
    if (g_hDH_ChangeTeam != null
        && DHookSetFromConf(g_hDH_ChangeTeam, hGd, SDKConf_Signature, "CTerrorPlayer::ChangeTeam"))
    {
        DHookAddParam(g_hDH_ChangeTeam, HookParamType_Int);
        DHookEnableDetour(g_hDH_ChangeTeam, false, Hook_ChangeTeam_Pre);
        DHookEnableDetour(g_hDH_ChangeTeam, true, Hook_ChangeTeam_Post);
        WLog("交接 detour 就绪：CTerrorPlayer::ChangeTeam");
    }
    else
    {
        // 部分旧版 Linux 可能没有该符号；ChangeTeam 只是 Windows 内联交接的补充入口，
        // 缺失时保留 ReplaceWithBot / TakeOverBot 两条主路径，不向服务器错误日志刷屏。
        WLog("交接 detour 未启用：CTerrorPlayer::ChangeTeam（当前 gamedata 无该签名）");
        g_hDH_ChangeTeam = null;
    }
}

/**
 * 找出绑定到某玩家的生还者 Bot
 *
 * 依据：引擎交接前会 SetHumanSpec(bot, client)，
 *       把该 Bot 的 m_humanSpectatorUserID 设成这个玩家的 userid。
 */
int FindBotsBoundTo(int client, int[] list, int maxCount)
{
    int count = 0;
    if (client <= 0 || client > MaxClients)
        return 0;

    int userid = GetClientUserId(client);
    if (userid <= 0)
        return 0;

    for (int i = 1; i <= MaxClients && count < maxCount; i++)
    {
        if (i == client || !IsClientInGame(i) || !IsFakeClient(i) || GetClientTeam(i) != 2)
            continue;
        if (!HasEntProp(i, Prop_Send, "m_humanSpectatorUserID"))
            continue;
        if (GetEntProp(i, Prop_Send, "m_humanSpectatorUserID") != userid)
            continue;

        list[count++] = i;
    }

    return count;
}

public MRESReturn Hook_ChangeTeam_Pre(int pThis, DHookParam hParams)
{
    if (!g_cEnable.BoolValue || pThis <= 0 || pThis > MaxClients)
        return MRES_Ignored;

    g_iChangeOldTeam[pThis] = GetClientTeam(pThis);

    g_iChangeSnapCount      = 0;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || !IsFakeClient(i) || GetClientTeam(i) != 2)
            continue;
        if (g_iChangeSnapCount < MAXPLAYERS)
            g_iChangeSnapBot[g_iChangeSnapCount++] = i;
    }

    return MRES_Ignored;
}

public MRESReturn Hook_ChangeTeam_Post(int pThis, DHookReturn hReturn, DHookParam hParams)
{
    if (!g_cEnable.BoolValue || pThis <= 0 || pThis > MaxClients || hParams == null)
        return MRES_Ignored;

    int oldTeam             = g_iChangeOldTeam[pThis];
    int newTeam             = hParams.Get(1);
    g_iChangeOldTeam[pThis] = 0;

    // 只处理“生还者离开生还者队伍”：Windows 在该 ChangeTeam 内联块里创建承接 Bot
    if (oldTeam != 2 || newTeam == 2)
        return MRES_Ignored;

    int list[MAX_TAKEOVER];
    int n = FindBotsBoundTo(pThis, list, MAX_TAKEOVER);

    if (n == 0)
    {
        for (int i = 1; i <= MaxClients; i++)
        {
            if (!IsClientInGame(i) || !IsFakeClient(i) || GetClientTeam(i) != 2)
                continue;

            bool existed = false;
            for (int k = 0; k < g_iChangeSnapCount; k++)
                if (g_iChangeSnapBot[k] == i)
                {
                    existed = true;
                    break;
                }

            if (!existed)
            {
                list[0] = i;
                n       = 1;
                break;
            }
        }
    }

    for (int i = 0; i < n; i++)
        RetargetObjects(pThis, list[i]);

    WLog("ChangeTeam：player=%d team %d→%d，承接Bot=%d", pThis, oldTeam, newTeam, n > 0 ? list[0] : 0);
    return MRES_Ignored;
}

public MRESReturn Hook_ReplaceWithBot_Pre(int pThis, DHookParam hParams)
{
    if (!g_cEnable.BoolValue)
        return MRES_Ignored;

    // 快照：Post 时用差集找出新生成的承接 Bot
    g_iSnapCount = 0;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || GetClientTeam(i) != 2 || !IsFakeClient(i))
            continue;
        if (g_iSnapCount < MAXPLAYERS)
            g_iSnapBot[g_iSnapCount++] = i;
    }

    return MRES_Ignored;
}

public MRESReturn Hook_ReplaceWithBot_Post(int pThis, DHookReturn hReturn, DHookParam hParams)
{
    if (!g_cEnable.BoolValue)
        return MRES_Ignored;

    // 优先 userid 反查，其次快照差集
    int list[1];
    int newBot = (FindBotsBoundTo(pThis, list, 1) > 0) ? list[0] : 0;

    if (newBot <= 0)
    {
        for (int i = 1; i <= MaxClients; i++)
        {
            if (!IsClientInGame(i) || GetClientTeam(i) != 2 || !IsFakeClient(i))
                continue;

            bool existed = false;
            for (int k = 0; k < g_iSnapCount; k++)
                if (g_iSnapBot[k] == i)
                {
                    existed = true;
                    break;
                }

            if (!existed)
            {
                newBot = i;
                break;
            }
        }
    }

    WLog("ReplaceWithBot：player=%d → 承接Bot=%d（快照 %d）", pThis, newBot, g_iSnapCount);

    if (newBot > 0)
        RetargetObjects(pThis, newBot);

    return MRES_Ignored;
}

public MRESReturn Hook_TakeOverBot_Pre(int pThis, DHookParam hParams)
{
    if (!g_cEnable.BoolValue)
        return MRES_Ignored;

    g_iTakeOverCount[pThis] = FindBotsBoundTo(pThis, g_iTakeOverList[pThis], MAX_TAKEOVER);

    if (g_cDebug.BoolValue)
    {
        char buf[96];
        buf[0]  = 0;
        int len = 0;
        for (int k = 0; k < g_iTakeOverCount[pThis]; k++)
            len += Format(buf[len], sizeof(buf) - len, " %d", g_iTakeOverList[pThis][k]);
        WLog("TakeOverBot：player=%d → 候选Bot=[%s]", pThis, buf);
    }

    return MRES_Ignored;
}

public MRESReturn Hook_TakeOverBot_Post(int pThis, DHookReturn hReturn, DHookParam hParams)
{
    if (!g_cEnable.BoolValue)
        return MRES_Ignored;

    // 接管后：目标 Bot 与该玩家原来闲置绑定的 Bot 都会失效，全部改指到玩家
    for (int k = 0; k < g_iTakeOverCount[pThis]; k++)
        RetargetObjects(g_iTakeOverList[pThis][k], pThis);

    g_iTakeOverCount[pThis] = 0;
    return MRES_Ignored;
}

// ============================================================================
// 改写与别名
// ============================================================================
void RememberAlias(int oldEnt, int newEnt)
{
    if (oldEnt <= 0 || newEnt <= 0 || oldEnt == newEnt)
        return;

    for (int i = 0; i < g_iAliasCount; i++)
    {
        if (g_iAliasOld[i] == oldEnt)
        {
            g_iAliasNew[i] = newEnt;
            return;
        }
    }

    if (g_iAliasCount >= MAX_ALIAS)
    {
        for (int i = 1; i < MAX_ALIAS; i++)
        {
            g_iAliasOld[i - 1] = g_iAliasOld[i];
            g_iAliasNew[i - 1] = g_iAliasNew[i];
        }
        g_iAliasCount = MAX_ALIAS - 1;
    }

    g_iAliasOld[g_iAliasCount] = oldEnt;
    g_iAliasNew[g_iAliasCount] = newEnt;
    g_iAliasCount++;
}

/**
 * 查找别名，但【不删除】
 *
 * Incap 目标可能在短时间内被引擎反复销毁/重建；
 * 每次 WitchKillIncapVictim 创建都可能拿到旧玩家实体句柄，
 * 别名必须在本图内保持可复用。
 *
 * ApplyAlias 会先检查旧实体是否仍是有效生还者，
 * 因此不会把已经正确的 Bot 目标覆盖掉。
 */
int FindAlias(int oldEnt)
{
    for (int i = 0; i < g_iAliasCount; i++)
    {
        if (g_iAliasOld[i] == oldEnt)
            return g_iAliasNew[i];
    }

    return 0;
}

/**
 * 把"受害者 == oldEnt"的所有对象改指到 newEnt
 */
void RetargetObjects(int oldEnt, int newEnt)
{
    if (!g_cEnable.BoolValue || oldEnt <= 0 || newEnt <= 0 || oldEnt == newEnt)
        return;

    int newHandle = GetHandle(newEnt);
    if (newHandle == 0)
    {
        WLog("取不到实体 %d 的句柄，跳过改指", newEnt);
        return;
    }

    int moved;

    for (int i = 0; i < g_aObj.Length; i++)
    {
        Address addr = g_aObj.Get(i);
        if (addr == Address_Null)
            continue;

        int handle = LoadFromAddress(addr + view_as<Address>(OFF_VICTIM_ENTINDEX), NumberType_Int32);
        if ((handle & 0xFFF) != oldEnt)
            continue;

        StoreToAddress(addr + view_as<Address>(OFF_VICTIM_ENTINDEX), newHandle, NumberType_Int32);
        moved++;
    }

    if (moved > 0)
    {
        // 只有真正改指成功才记录别名；moved=0 的别名会污染后续 Incap 目标。
        RememberAlias(oldEnt, newEnt);
        WLog("改指：%d → %d（%d 个对象）", oldEnt, newEnt, moved);
    }
    else
    {
        WLog("改指未命中：%d → %d（无对象持有旧实体）", oldEnt, newEnt);
    }
}

/**
 * 对象创建时套用别名（WitchKillIncapVictim 专用）
 */
void ApplyAlias(Address addr)
{
    if (!g_cEnable.BoolValue || addr == Address_Null)
        return;

    int handle = LoadFromAddress(addr + view_as<Address>(OFF_VICTIM_ENTINDEX), NumberType_Int32);
    int idx    = handle & 0xFFF;
    if (idx <= 0)
        return;

    // 当前句柄已经指向一台有效的生还者 Bot：不要再把它改回玩家。
    // 否则玩家接管另一台 Bot 后，Bot 4 → 玩家 1 的别名会把
    // 已经正确的 Bot 目标覆盖掉。
    if (IsClientInGame(idx) && IsFakeClient(idx) && GetClientTeam(idx) == 2)
        return;

    // 旧玩家句柄则必须优先走交接别名，否则 WitchKillIncapVictim
    // 会先锁定旧玩家，再因目标不匹配而立即注销。
    int newEnt = FindAlias(idx);
    if (newEnt <= 0 || newEnt == idx)
        return;
    if (!IsClientInGame(newEnt) || GetClientTeam(newEnt) != 2)
        return;

    int newHandle = GetHandle(newEnt);
    if (newHandle == 0)
        return;

    StoreToAddress(addr + view_as<Address>(OFF_VICTIM_ENTINDEX), newHandle, NumberType_Int32);

    WLog("别名改指：%d → %d", idx, newEnt);
}

// ============================================================================
// 安全区域
// ============================================================================
/**
 * 目标切换开关
 *
 * 引擎唯一的目标写入点是 WitchAttack::SetVictim：
 *   · WitchAttack 构造函数（首次锁定目标）      → 不是"切换"，必须放行
 *   · WitchAttack::OnContact 等运行期调用        → 这才是"切换目标"
 *
 * 因此判据用"当前是否已经有目标"来区分：
 *   +0x34 == -1  → 首次锁定 → 放行
 *   +0x34 != -1  → 切换     → 按目标阵营决定是否阻止
 */
void SetupVictimSwitchDetour(GameData hGd)
{
    g_hDH_SetVictim = DHookCreateDetour(Address_Null, CallConv_THISCALL,
                                        ReturnType_Void, ThisPointer_Address);
    if (g_hDH_SetVictim != null
        && DHookSetFromConf(g_hDH_SetVictim, hGd, SDKConf_Signature, "WitchAttack::SetVictim"))
    {
        DHookAddParam(g_hDH_SetVictim, HookParamType_CBaseEntity);
        if (DHookEnableDetour(g_hDH_SetVictim, false, Hook_SetVictim_Pre))
        {
            DHookEnableDetour(g_hDH_SetVictim, true, Hook_SetVictim_Post);
            WLog("目标切换 detour 就绪：WitchAttack::SetVictim");
        }
        else
            LogError("[WitchTarget] detour 启用失败：SetVictim");
    }
    else
    {
        LogError("[WitchTarget] detour 失败：WitchAttack::SetVictim");
        g_hDH_SetVictim = null;
    }
}

public MRESReturn Hook_SetVictim_Post(Address pThis, DHookParam hParams)
{
    if (!g_cEnable.BoolValue || pThis == Address_Null)
        return MRES_Ignored;

    // SetVictim 可能重新写入角色字段；写回后再次固定为 8
    StoreToAddress(pThis + view_as<Address>(OFF_VICTIM_CHARACTER), 8, NumberType_Int32);
    return MRES_Ignored;
}

public MRESReturn Hook_SetVictim_Pre(Address pThis, DHookParam hParams)
{
    if (!g_cEnable.BoolValue || pThis == Address_Null || hParams == null)
        return MRES_Ignored;

    // 已经锁定过目标才算"切换"
    int oldHandle = LoadFromAddress(pThis + view_as<Address>(OFF_VICTIM_ENTINDEX), NumberType_Int32);
    if (oldHandle == -1)
        return MRES_Ignored;

    int newEnt = hParams.Get(1);
    if (newEnt <= 0 || newEnt > MaxClients || !IsClientInGame(newEnt))
        return MRES_Ignored;

    int team = GetClientTeam(newEnt);
    if (team != 2 && team != 3)
        return MRES_Ignored;

    bool allow = (team == 2) ? g_cSwitchSurvivor.BoolValue : g_cSwitchInfected.BoolValue;
    if (allow)
        return MRES_Ignored;

    WLog("阻止切换：目标 %d（%s），保持原受害者",
         newEnt, (team == 2) ? "生还者" : "感染者");

    return MRES_Supercede;    // 直接跳过引擎本次写入
}
// ============================================================================
// 安全区域：直接改写导演脚本参数 AllowWitchesInCheckpoints
// ============================================================================
/**
 * 导演脚本参数 AllowWitchesInCheckpoints 决定"女巫能否进入检查点/安全区域"。
 * 原版为 false（不可进入），所以无需任何机器码补丁或 detour ——
 * 在这个 forward 里改写返回值即可，比挂钩引擎函数干净得多。
 *
 * ★ 用 L4D2_ 版本：Left4DHooks 文档注明 L4D_OnGetScriptValueInt
 *   可能因 C 内联而不触发，L4D2_OnGetScriptValueInt 才是可靠入口。
 */
#define SZ_KEY "AllowWitchesInCheckpoints"

/**
 * 两个版本都实现：不同 Left4DHooks 版本/不同调用点可能只触发其中一个。
 * （参考插件 xiaolinRM_directoroption 用的是 L4D_ 两参数版，实测可用。）
 */
public Action L4D_OnGetScriptValueInt(const char[] key, int &retVal)
{
    if (!g_cEnable.BoolValue || !StrEqual(key, SZ_KEY, false))
        return Plugin_Continue;

    if (g_cSafeZone.IntValue == 0)
        return Plugin_Continue;    // 不干预：保持原版 false（女巫会自行放弃）

    WLog("脚本参数覆写（L4D_）：%s → 1", key);
    retVal = 1;
    return Plugin_Handled;
}

public Action L4D2_OnGetScriptValueInt(const char[] key, int &retVal, int hScope)
{
    if (!g_cEnable.BoolValue || !StrEqual(key, SZ_KEY, false))
        return Plugin_Continue;

    if (g_cSafeZone.IntValue == 0)
        return Plugin_Continue;

    WLog("脚本参数覆写（L4D2_）：%s → 1（scope=%d）", key, hScope);
    retVal = 1;
    return Plugin_Handled;
}

// ============================================================================
// 其它事件：给尚未创建的对象留一次机会
// ============================================================================
public void Event_Changed(Event event, const char[] name, bool dontBroadcast)
{
    if (!g_cEnable.BoolValue)
        return;

    WLog("事件 %s（对象 %d）", name, g_aObj.Length);
}
