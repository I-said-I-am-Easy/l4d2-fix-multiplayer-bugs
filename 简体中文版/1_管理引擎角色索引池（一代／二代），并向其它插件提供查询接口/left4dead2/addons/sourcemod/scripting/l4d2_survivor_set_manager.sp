/**
 * ============================================================================
 *  [L4D2] 角色索引池管理器（Survivor Set Manager）
 * ============================================================================
 *
 * 作者：DeepSeek | Easy
 *
 * 单一职责：决定"引擎在使用一代还是二代角色索引池"。
 *
 * 背景：
 *   一代地图默认只认 0-3（Bill/Zoey/Louis/Francis），
 *   二代地图认 0-7（Nick/Rochelle/Coach/Ellis/Bill/Zoey/Louis/Francis）。
 *   很多多人插件需要"在一代地图上启用二代角色"，做法就是让引擎认为
 *   survivor_set = 2。本插件把这件事单独抽出来，供任何角色插件配合使用。
 *
 * 实现：
 *   · 挂钩 CTerrorGameRules::GetSurvivorSet / FastGetSurvivorSet
 *     在 Post 阶段把返回值改成 2（开关开启且地图加载完成后）
 *   · 对外提供：
 *       native  L4D2_SurvivorSet_GetEffective()   // 1=一代 / 2=二代
 *       forward L4D2_OnSurvivorSetChanged(int)    // 索引池变化
 *
 * 依赖：dhooks
 * ============================================================================
 */

#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <dhooks>
#include <l4d2_survivor_set>

#define PLUGIN_VERSION "1.0.0"
#define LOG_TAG        "[SurvivorSet]"

ConVar g_cvEnable;
ConVar g_cvDebug;

Handle g_hDH_GetSurvivorSet;
Handle g_hDH_FastGetSurvivorSet;

Handle g_hSDK_GetMissionInfo;
Handle g_hSDK_KeyValues_GetInt;


bool   g_bMapReady;    // OnConfigsExecuted 之后才强制，保证资源预加载正确
int    g_iLastEffective = -1;

public Plugin myinfo =
{
    name        = "[L4D2] Survivor Set Manager",
    author      = "DeepSeek | Easy",
    description = "管理引擎角色索引池（一代/二代），并向其它插件提供查询接口",
    version     = PLUGIN_VERSION,
    url         = ""
};

public void OnPluginStart()
{
    g_cvEnable = CreateConVar("Identity_of_l4d2_in_l4d1_map", "0",
                              "=== 是否在 L1D1 地图启用 L4D2 角色集合（survivor_set = 2）（0：否 | 1：是） === ",
                              FCVAR_NOTIFY, true, 0.0, true, 1.0);

    g_cvDebug  = CreateConVar("l4d2_survivor_set_manager_debug", "0",
                              "=== 调试日志（0：关闭 | 1：开启） === ", FCVAR_NOTIFY, true, 0.0, true, 1.0);

    AutoExecConfig(true, "l4d2_survivor_set_manager");

    g_cvEnable.AddChangeHook(OnEnableChanged);

    LoadEngineCalls();
    LoadHooks();
}

public void OnPluginEnd()
{
    if (g_hDH_GetSurvivorSet != null)
        DHookDisableDetour(g_hDH_GetSurvivorSet, true, Detour_GetSurvivorSet);

    if (g_hDH_FastGetSurvivorSet != null)
        DHookDisableDetour(g_hDH_FastGetSurvivorSet, true, Detour_FastGetSurvivorSet);
}

public void OnMapStart()
{
    // ★ 与原 All_round_survivor_identity_select 的行为保持一致：
    //   旧插件在 OnMapStart 就把 g_bMapStartDone 置真，从地图加载阶段开始
    //   就按开关返回索引池；这里同样从 OnMapStart 开始生效。
    //
    //   如果等到 OnConfigsExecuted 才生效，引擎在加载阶段已经按"原生索引池"
    //   建立了角色/语音映射；之后强行改成二代池时，语音侧仍沿用旧映射，
    //   切回 0 时就会出现"角色是 Bill、说话却是 Nick"的现象。
    g_bMapReady = true;
}

public void OnConfigsExecuted()
{
    g_bMapReady = true;

    // ★ 硬依赖 l4d2_survivor_identity_setleast：
    //   native 在加载阶段就会解析，缺失时本插件不会加载；
    //   这里只是"使用"一次，避免被编译器当成未引用。
    L4D2_SetLeast_IsAvailable();

    NotifyIfChanged();
}

void OnEnableChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
    NotifyIfChanged();

    // ★ 只要 Identity_of_l4d2_in_l4d1_map 发生变更（任意方向、任意值），
    //   都立即执行一次 sm_setleast 整理：
    //     · 1 → 0：把场上一代图改二代池时残留的索引 4-7 整理回本地规则
    //     · 0 → 1：把场上按旧池分配的角色重新整理为二代池规则
    if (g_cvDebug.BoolValue)
        PrintToServer("%s Identity_of_l4d2_in_l4d1_map %s → %s：执行一次 sm_setleast 整理",
                      LOG_TAG, oldValue, newValue);

    L4D2_SetLeast_Run();
}

// ============================================================================
//  引擎调用（读 mission 的 survivor_set 作为"原始值"）
// ============================================================================
void LoadEngineCalls()
{
    GameData gd = new GameData("l4d2_survivor_set_manager");
    if (gd == null)
    {
        LogError("%s gamedata 加载失败", LOG_TAG);
        return;
    }

    StartPrepSDKCall(SDKCall_Static);
    if (PrepSDKCall_SetFromConf(gd, SDKConf_Signature, "CTerrorGameRules::GetMissionInfo"))
    {
        PrepSDKCall_SetReturnInfo(SDKType_PlainOldData, SDKPass_Plain);
        g_hSDK_GetMissionInfo = EndPrepSDKCall();
    }

    StartPrepSDKCall(SDKCall_Raw);
    if (PrepSDKCall_SetFromConf(gd, SDKConf_Signature, "KeyValues::GetInt"))
    {
        PrepSDKCall_AddParameter(SDKType_String, SDKPass_Pointer);
        PrepSDKCall_AddParameter(SDKType_PlainOldData, SDKPass_Plain);
        PrepSDKCall_SetReturnInfo(SDKType_PlainOldData, SDKPass_Plain);
        g_hSDK_KeyValues_GetInt = EndPrepSDKCall();
    }

    delete gd;
}

int ReadMissionSet()
{
    if (g_hSDK_GetMissionInfo == null || g_hSDK_KeyValues_GetInt == null)
        return 2;

    Address pMission = SDKCall(g_hSDK_GetMissionInfo);
    if (pMission == Address_Null)
        return 2;

    return SDKCall(g_hSDK_KeyValues_GetInt, pMission, "survivor_set", 2);
}

// ============================================================================
//  引擎 survivor_set 钩子
// ============================================================================
void LoadHooks()
{
    GameData gd = new GameData("l4d2_survivor_set_manager");
    if (gd == null)
        return;

    g_hDH_GetSurvivorSet = DHookCreateDetour(Address_Null, CallConv_THISCALL,
                                             ReturnType_Int, ThisPointer_Ignore);
    if (g_hDH_GetSurvivorSet != null
        && DHookSetFromConf(g_hDH_GetSurvivorSet, gd, SDKConf_Signature,
                            "CTerrorGameRules::GetSurvivorSet")
        && DHookEnableDetour(g_hDH_GetSurvivorSet, true, Detour_GetSurvivorSet))
    {
        if (g_cvDebug.BoolValue)
            PrintToServer("%s 已挂钩 GetSurvivorSet", LOG_TAG);
    }
    else
    {
        LogError("%s 挂钩失败：GetSurvivorSet", LOG_TAG);
        g_hDH_GetSurvivorSet = null;
    }

    g_hDH_FastGetSurvivorSet = DHookCreateDetour(Address_Null, CallConv_THISCALL,
                                                 ReturnType_Int, ThisPointer_Ignore);
    if (g_hDH_FastGetSurvivorSet != null
        && DHookSetFromConf(g_hDH_FastGetSurvivorSet, gd, SDKConf_Signature,
                            "CTerrorGameRules::FastGetSurvivorSet")
        && DHookEnableDetour(g_hDH_FastGetSurvivorSet, true, Detour_FastGetSurvivorSet))
    {
        if (g_cvDebug.BoolValue)
            PrintToServer("%s 已挂钩 FastGetSurvivorSet", LOG_TAG);
    }
    else
    {
        LogError("%s 挂钩失败：FastGetSurvivorSet", LOG_TAG);
        g_hDH_FastGetSurvivorSet = null;
    }

    delete gd;
}

public MRESReturn Detour_GetSurvivorSet(Handle hReturn)
{
    return HandleSurvivorSet(hReturn);
}

public MRESReturn Detour_FastGetSurvivorSet(Handle hReturn)
{
    return HandleSurvivorSet(hReturn);
}

MRESReturn HandleSurvivorSet(Handle hReturn)
{
    // ★ 反编译结论（2243）：
    //   CTerrorGameRules::FastGetSurvivorSet 会把第一次的结果写进静态变量
    //   s_iSurvivorSet，之后**永远直接返回缓存值**：
    //
    //       mov eax, ds:s_iSurvivorSet
    //       test eax, eax
    //       jnz  short ret
    //       call GetSurvivorSet
    //       mov  ds:s_iSurvivorSet, eax
    //   ret: retn
    //
    //   所以"关闭时 return MRES_Ignored"并不可行：
    //   只要强制二代池期间缓存被写成 2，之后即使 GetSurvivorSet 已回到 1，
    //   FastGetSurvivorSet 仍会返回 2 —— 角色索引是 0-3，
    //   但语音/判定全部按二代角色处理（Bill 槽位发出 Nick 语音）。
    //
    //   修复：两个函数的 Post 钩子都**始终**显式覆盖返回值：
    //     开启 → 2
    //     关闭 → 地图 mission 的原始值（一代图=1）
    //   这样无论引擎缓存里是什么，所有调用方拿到的都是正确值。
    int set = (g_cvEnable.BoolValue && g_bMapReady) ? 2 : ReadMissionSet();

    DHookSetReturn(hReturn, set);
    return MRES_Supercede;
}

// ============================================================================
//  对外接口
// ============================================================================
/**
 * 引擎当前实际使用的角色索引池
 *
 * 开关关闭时返回地图 mission 的原始值；开启（且地图就绪）时强制为 2。
 */
public int Native_GetEffective(Handle plugin, int numParams)
{
    // ★ 防御：插件加载顺序不定，可能在本插件 OnPluginStart 之前被调用
    if (g_cvEnable != null && g_cvEnable.BoolValue && g_bMapReady)
        return 2;

    return (ReadMissionSet() == 1) ? 1 : 2;
}

void NotifyIfChanged()
{
    int set = (g_cvEnable.BoolValue && g_bMapReady) ? 2 : ((ReadMissionSet() == 1) ? 1 : 2);

    if (g_cvDebug.BoolValue)
        PrintToServer("%s 索引池=%s（开关=%d 地图就绪=%d）",
                      LOG_TAG, (set == 1) ? "一代" : "二代",
                      g_cvEnable.BoolValue, g_bMapReady);

    if (set == g_iLastEffective)
        return;

    g_iLastEffective = set;

    Call_StartForward(GetForwardHandle());
    Call_PushCell(set);
    Call_Finish();
}

Handle g_hForward = null;

Handle GetForwardHandle()
{
    if (g_hForward == null)
        g_hForward = CreateGlobalForward("L4D2_OnSurvivorSetChanged", ET_Ignore, Param_Cell);

    return g_hForward;
}

public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int errMax)
{
    CreateNative("L4D2_SurvivorSet_GetEffective", Native_GetEffective);
    return APLRes_Success;
}
