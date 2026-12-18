/**
 * ============================================================================
 *  [L4D2] 一代与二代的角色槽位镜像处理
 * ============================================================================
 *
 * 作者      ：DeepSeek | Easy
 * 版本      ：1.2.10
 * 依赖      ：dhooks、sdktools、left4dhooks
 *
 * ----------------------------------------------------------------------------
 *  解决什么问题
 * ----------------------------------------------------------------------------
 *  很多地图用「角色选择器」搬运整队生还者或控制镜头，例如：
 *
 *      point_viewcontrol_survivor view1
 *          OnStartTouch  view1 | Enable | !nick
 *      info_survivor_position mf_sur_pos1
 *          SurvivorName  nick
 *          → 地图触发器 mf_director | ForceSurvivorPositions
 *      !bill | TeleportToSurvivorPosition | billfall
 *
 *  `!名字` / `SurvivorName` 最终都会走到：
 *      CGlobalEntityList::FindEntityByName / FindEntityProcedural
 *        → GetCharacterFromName("bill")      = 角色 4
 *        → CTerrorPlayer::GetPlayerByCharacter(4)
 *      CDirector::OnForceSurvivorPositions
 *        → CTerrorPlayer::GetCharacterDisplayName 与 SurvivorName 比对
 *
 *  角色枚举与正确的**镜像对位**（与 Windows 2243 引擎内部映射及
 *  l4d2_fix_character_mixed 的 ConvertCharacter 一致）：
 *      Nick=0 ↔ Bill=4
 *      Rochelle=1 ↔ Zoey=5
 *      Coach=2 ↔ Louis=7
 *      Ellis=3 ↔ Francis=6
 *
 * ----------------------------------------------------------------------------
 *  两个方向
 * ----------------------------------------------------------------------------
 *  正向（仅 L4D1 地图，survivor_set=1）：
 *    地图写 L4D1 角色选择器，队伍是 L4D2 角色（或混搭）：
 *      1) GetPlayerByCharacter 把缺失的 L4D1 角色映射到对位 L4D2 生还者；
 *      2) TeleportToSurvivorPosition 触发后，按镜像对位把另一名生还者
 *         用同一个站位再传送一次；
 *      3) （可选，默认关闭）0.75 秒内未覆盖到的生还者补传到最后一个站位，
 *         由 l4d2_slotmirror_batch_fill 1 开启；默认不做全队补位；
 *      4) ForceSurvivorPositions 期间通过 GetCharacterDisplayName 把 L4D2
 *         生还者映射到对位/空余 L4D1 角色名，使其匹配 L4D1 命名站位。
 *      5) ReleaseFromSurvivorPosition 触发后，被镜像送进站位的对位生还者
 *         也同步解除站位（否则会一直保持 EnableControl(false) 锁定）。
 *      6) 演出结束的 `AddOutput "origin x y z"` 归位也会镜像给对位生还者。
 *
 *  反向（仅 L4D2 地图，survivor_set=2）：
 *    地图写 L4D2 角色选择器（!nick/!rochelle/!coach/!ellis）、
 *    info_survivor_position SurvivorName 写 L4D2 角色、或
 *    point_viewcontrol_survivor Enable !nick 等，而队伍里有 L4D1 生还者：
 *      1) 建立「地图角色槽位 → 队伍2生还者」映射：优先让对位角色占槽，
 *         对位槽已被占用时，把未映射的 L4D1 生还者补到空余角色槽位；
 *      2) FindEntityByName 在反向模式下把地图世代角色名解析到槽位对应的
 *         team 2 生还者，因此 point_viewcontrol_survivor Enable、
 *         Teleport/Release 输出的 !名字 目标、point_viewcontrol_multiplayer、
 *         以及实体输出的 !名字 都会作用到 L4D1 生还者；不修改全局
 *         GetPlayerByCharacter，避免影响补 Bot、复活等引擎逻辑；
 *      3) ForceSurvivorPositions 期间通过 GetCharacterDisplayName 返回
 *         槽位角色名，让 L4D1 生还者也能匹配 L4D2 命名的站位
 *         （包括 SetViewControl 开场镜头所依赖的站位）；
 *      4) 反向模式对位补传：当原生 L4D2 角色占槽、对位 L4D1 生还者未占槽
 *         （g_iClientRole=-1）时，传送会将该对位生还者也镜像到同一站位，
 *         实现与正向一致的“一代+二代”双命中；对位已占槽则不重复二传；
 *      5) 反向模式下，地图原生的 L4D1 角色选择器（!zoey/!louis/!francis）
 *         属于客串守卫者演出或三方图自带逻辑，本插件不接管、不启动批次；
 *         批次只处理由本插件反向映射的 L4D2 角色选择器传送，且落点必须
 *         实际匹配到 info_survivor_position，避免被拦截/失败的传送拖动全队。
 *      6) 对语义上不应套到非原生角色上的输入做保护：CancelCurrentScene 若
 *         命中的槽位生还者不是原生 L4D2 角色，则只对其当前视图实体补发
 *         "Cancel"、跳过原输入及其 SceneCancelled 语音/响应链；并对同一
 *         选择器的重复解析加帧熔断：连续 10 帧→静默 60 tick；同帧 16 次→
 *         仅截断本帧剩余调用（下一帧立即恢复），避免误吞触发体积重入后
 *         下一阶段正常输出。
 *         另对同一目标的 CancelCurrentScene 输入做同帧 4 次快速抑制（60 tick），
 *         既不误伤正常实体输出的多次选择器解析，也能快速打断电梯响应循环。
 *      7) CScene 场景演员名 "Coach"/"Mechanic"/"Producer"/"Gambler" 等：
 *         无原生 L4D2 角色时回退到槽位生还者；有原生时保持原生。
 *         注意反向槽位分配是原生优先：8 角色同场时 L4D1 对位不占槽，
 *         不会被单目标选择器直接命中（传送按第 4 条、镜头按第 8 条镜像）。
 *      8) 8 角色同场或超过 8 人时对单目标动作补镜像：
 *         · 镜头：不克隆实体。地图对 point_viewcontrol_survivor 发 Enable 时，
 *           下一帧用真实 CSurvivorCamera::InputEnable/Enable 把 L4D1 对位也
 *           送进同一相机（m_hViewEntity、控制状态、FOV、内部标志与原生一致），
 *           随后原输入让相机目标回到原生 L4D2；原机 Disable 时再通过真实
 *           引擎路径（SetViewEntity(NULL)/EnableControl(true)/ShowViewModel(true)）
 *           立刻恢复对位玩家，不依赖相机实体之后是否被销毁。中途被闲置接管/
 *           重设视角时，拦截 CBasePlayer::SetViewEntity 把目标改回相机。每次
 *           Enable 动态查当前队伍，中途新增生还者也能生效。相机逻辑可用
 *           l4d2_slotmirror_camera 0 单独关闭。
 *         · ForceSurvivorPositions 站位借用：引擎 CDirector::OnForceSurvivorPositions
 *           把带 SurvivorName 的站位按 GetCharacterDisplayName 匹配；未匹配的
 *           生还者会顺序落入“无 SurvivorName”的站位（即使它有 targetname）。
 *           8 角色同场时，未占槽的 L4D1 对位者返回主槽显示名；超过 8 人时，
 *           额外的同角色副本也借用自己同名角色，异代副本借用对位角色；从而
 *           全部匹配命名站位，避免落入地图的无名 fallback（saltwell_3_d 的
 *           teleport_survivor_stakes_temp* 就是无 SurvivorName 的位置，以前
 *           会把 L4D1 直接放到彩蛋区域）。默认所有地图启用
 *           （l4d2_slotmirror_borrow_positions 1）；设 0 则关闭站位借用，
 *           对位/超8人可能重新出现无名 fallback。
 *
 *  ★ 所有镜像逻辑只处理生还者阵营（team 2）。
 *    L4D2 地图的守卫者/客串 Bot 属于 team 4，插件不修改其角色解析、
 *    GetCharacterDisplayName、站位或镜头；请求 L4D1 角色时也不会拦截，
 *    避免影响客串演出与 l4d2_cameo_isolation。
 *
 *  ★ 收敛原则：没有跨代对位伙伴（纯 L4D2 队 / 纯 L4D1 队）时，反向选择器、
 *    传送批次、解除站位、AddOutput 镜像和镜头全部不介入，完全交给地图原生；
 *    只有确实存在 L4D2↔L4D1 对位时才补第二目标。全队补位默认关闭，避免
 *    像 saltwell_3_d 这种只移动指定角色的演出被插件拖动整队。
 *
 *  ★ 直接调用 GetPlayerByCharacter 的其它引擎功能（VScript
 *    GetPlayerFromCharacter、GetPlayerSpawnPosition、Cinematic/对白系统等）
 *    不在反向拦截范围内；CScene 演员名已做别名回退，如有其它功能需要另行兼容。
 *
 * ----------------------------------------------------------------------------
 *  CVar
 * ----------------------------------------------------------------------------
 *  l4d2_slotmirror_enable   0/1  总开关（默认 1）
 *  l4d2_slotmirror_debug    0/1  调试日志（默认 0）
 *  l4d2_slotmirror_dual_targets 0/1 反向多角色时镜像镜头/站位对位总开关（默认 1）
 *  l4d2_slotmirror_camera 0/1 反向多角色时镜头对位观看/闲置接管保持/结束恢复（默认 1；0 关闭全部相机逻辑）
 *  l4d2_slotmirror_borrow_positions 0/1 对位/超8人借用主槽 SurvivorName 站位（0：关闭 | 1：开启，默认 1）
 *  l4d2_slotmirror_batch_fill 0/1 批次结束把未被地图命中且未被镜像覆盖的生还者补传到批次最后一个站位（默认 0；1 为非必要不建议开启）
 *
 * ----------------------------------------------------------------------------
 *  兼容性
 * ----------------------------------------------------------------------------
 *  gamedata 使用 15 个符号：
 *    CTerrorPlayer::InputTeleportToSurvivorPosition（站位输入，Post 监听）
 *    CTerrorPlayer::InputReleaseFromSurvivorPosition（解除站位，Post 镜像释放）
 *    CTerrorPlayer::InputCancelCurrentScene（非原生槽位保护）
 *    CTerrorPlayer::GetPlayerByCharacter（正向 L4D1 地图）
 *    CTerrorPlayer::GetCharacterDisplayName
 *    CGlobalEntityList::FindEntityByName（反向 L4D2 地图）
 *    CSceneEntity::FindNamedEntity（CScene 演员别名回退）
 *    CSurvivorCamera::InputEnable（镜头对位观看）
 *    CSurvivorCamera::Disable（镜头对位视角清理）
 *    CBasePlayer::SetViewEntity（闲置接管时保持对位视角）
 *    CBasePlayer::EnableControl（相机结束恢复控制）
 *    CBasePlayer::ShowViewModel（相机结束恢复视图模型；Linux 符号，Windows 已内联）
 *    CBaseEntity::InputAddOutput（镜像 origin 归位）
 *    CTerrorGameRules::GetMissionInfo（直接读取地图 mission，替代 L4D2_GetSurvivorSetMap）
 *    KeyValues::GetInt（读取 mission 的 survivor_set）
 *  Windows 签名基于 2243 server.dll；Linux 使用 mangled symbol。
 *  除 ShowViewModel 外，其余 14 个符号均提供 Windows 签名；Windows 的
 *  ShowViewModel 由源码通过视图模型对象虚函数回退恢复（2243 已内联）。
 *  地图世代优先由本插件自己的 SDKCall 读取，不调用 Left4DHooks 的
 *  L4D2_GetSurvivorSetMap；Left4DHooks 仍用于 L4D_OnForceSurvivorPositions forward。
 * ============================================================================
 */

#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <dhooks>
#include <sdktools>
#include <entity>
#include <left4dhooks>

#define PLUGIN_VERSION  "1.2.10"

#define LOG_TAG         "[SlotMirror]"
#define TEAM_SURVIVOR   2
#define TEAM_GUARDIAN   4
#define MAX_SURV_CHAR   8

#define BATCH_IDLE_TIME 0.75     // 一批传送的判定窗口
#define DETECT_SET_RETRIES 20    // 地图世代返回 0 时最多重试次数（0.25s/次）
#define PENDING_MAX     16       // 待执行镜像的最大数量
#define STATION_RADIUS  128.0    // 落点 → 站位 的匹配半径
#define ROLE_SELECTOR_WINDOW 0.2 // FindEntityByName 映射到传送输入的关联窗口
#define SELECTOR_BURST_FRAMES     10  // 同一选择器连续多少个帧被解析即视为异常循环
#define SELECTOR_BURST_SAME_TICK  16  // 选择器解析保护阈值：正常地图一次输出可能多次解析选择器，不能设太低
#define SELECTOR_BURST_MUTE_TICKS 60  // 触发后临时截断为空多少帧（30 tick 服务器约 2 秒）
#define CANCEL_BURST_SAME_TICK    4   // 同一目标同帧 CancelCurrentScene 重复多少次即快速抑制
#define CANCEL_BURST_MUTE_TICKS   60  // 快速抑制持续时间（tick）
#define CAMERA_MIRROR_MAX 4096        // 摄像机对位记录数组上限（L4D2 实体数 < 2048）

ConVar g_cEnable;
ConVar g_cDebug;
ConVar g_cDualTargets;
ConVar g_cBorrowPositions;
ConVar g_cBatchFill;
ConVar g_cCamera;

Handle g_hDH_InputTeleport;
Handle g_hDH_GetPlayerByChar;
Handle g_hDH_GetCharDisplay;
Handle g_hDH_FindEntityByName;
Handle g_hDH_InputCancelScene;
Handle g_hDH_CSceneFindEntity;
Handle g_hDH_CameraInputEnable;
Handle g_hDH_CameraDisable;
Handle g_hDH_SetViewEntity;
Handle g_hDH_ReleaseFromPos;
Handle g_hDH_InputAddOutput;

Handle g_hSDK_SetViewEntity;
Handle g_hSDK_EnableControl;
Handle g_hSDK_ShowViewModel;
Handle g_hSDK_GetMissionInfo;   // CTerrorGameRules::GetMissionInfo（地图世代）
Handle g_hSDK_KeyValuesGetInt;  // KeyValues::GetInt（survivor_set）
Address g_addrSetViewEntity;   // SetViewEntity 地址（Windows 判定与回退范围参照）
bool    g_bWindowsBuild;       // 通过 SetViewEntity prologue 判断 MSVC 构建

bool   g_bActiveMap;    // 本地图是否启用本插件
int    g_iMapSet;       // 地图原始世代：1=L4D1，2=L4D2，0=未知
bool   g_bFiring;       // 正在由本插件触发输入（防递归）
int    g_iForcePositionsDepth; // 正在 ForceSurvivorPositions 内（GetCharacterDisplayName 钩子用）
float  g_fForcePositionsDeadline; // 防 Post 未触发时显示名映射长期残留

// 反向 FindEntityByName 最近把 !L4D2角色名 映射到该 team 2 生还者的时间。
// 用于区分：
//   · 本插件映射的 L4D2 角色选择器（可能是 L4D1 槽位生还者）；
//   · 地图原生的 L4D1 角色选择器（客串/守卫者或三方图的生还者传送）。
float  g_fRoleSelectorTime[MAXPLAYERS + 1];

// 高频选择器解析熔断：按帧/同帧次数检测（不依赖时间窗或 tick 频率），
// 只用于防止异常循环拖垮服务器，正常地图输出远达不到阈值。
int    g_iBurstChar;
int    g_iBurstFrames;
int    g_iBurstSameTick;
int    g_iBurstLastTick;
int    g_iBurstMuteUntilTick;
int    g_iCancelBurstTarget;
int    g_iCancelBurstTick;
int    g_iCancelBurstCount;
int    g_iCancelMuteTarget;
int    g_iCancelMuteUntilTick;

// 【反向角色槽位映射】只保存 team 2 生还者。
// g_iRoleOwner[地图世代角色（L4D2:0..3 / L4D1:4..7）] = 生还者客户端；
// g_iClientRole[生还者客户端] = 地图角色。
int    g_iRoleOwner[MAX_SURV_CHAR];
int    g_iClientRole[MAXPLAYERS + 1];
int    g_iMirrorRole[MAXPLAYERS + 1]; // 未占槽的一代/二代对位生还者 → 其对位地图角色

// 幸存者摄像机对位观看：camera 实体 → 额外观看该镜头的 L4D1 对位玩家。
// 通过真实 CSurvivorCamera::Enable 让对位玩家进入相机状态（m_hViewEntity 等），
// 原机仍按地图逻辑跟随原生目标；Disable 时立刻用引擎 CBasePlayer 路径清理
// 对位玩家（视角、控制、视图模型），不依赖相机实体之后是否仍存在。
int    g_iCameraExtraPlayer[CAMERA_MIRROR_MAX];
int    g_iCameraForExtra[MAXPLAYERS + 1]; // 对位玩家 → 其正在观看的相机实体
int    g_iCameraPendingRole[CAMERA_MIRROR_MAX];  // 待下一帧补真实相机状态的对位角色，-1 无
int    g_iCameraPendingExtra[CAMERA_MIRROR_MAX];
int    g_iCameraOverrideRole = -1;        // 一次性 FindEntityByName 覆盖，用于内部 Enable
int    g_iCameraOverrideOwner;
bool   g_bCameraEnableGuard;              // 本插件正在内部发 Enable/Disable（避免重入配对）
bool   g_bCameraCleanup;                  // 清理期间允许 SetViewEntity 重新绑定
bool   g_bCameraPendingScheduled;

static const char g_sCharacterNames[MAX_SURV_CHAR][] = {
    "Nick", "Rochelle", "Coach", "Ellis",
    "Bill", "Zoey", "Francis", "Louis"
};

static const char g_sRoleSelectors[4][16] = {
    "!nick", "!rochelle", "!coach", "!ellis"
};

bool   g_bBatchActive;
int    g_iSetRetries;    // 地图世代返回 0 时的重试计数
float  g_fBatchEnd;
char   g_sBatchStation[64];
bool   g_bHasBatchStation;
float  g_vBatchOrigin[3];
bool   g_bMoved[MAXPLAYERS + 1];
bool   g_bMirrorPositioned[MAXPLAYERS + 1]; // 由镜像/补位送入站位的玩家，解除时同步释放

// 待执行的镜像传送：必须延后到下一帧，
// 否则会在被挂钩函数的 Post 回调里再次进入同一函数（嵌套 detour → DHooks 崩溃）
int    g_iPendingClient[PENDING_MAX];
char   g_sPendingStation[PENDING_MAX][64];
int    g_iPendingCount;
bool   g_bPendingScheduled;

// 待执行的镜像解除站位：同样必须延后一帧，避免嵌套 detour。
int    g_iPendingRelease[PENDING_MAX];
int    g_iPendingReleaseCount;
bool   g_bPendingReleaseScheduled;
bool   g_bReleasingMirror;

// 待执行的镜像 AddOutput（主要为 origin 位置设置），同样下一帧执行。
int    g_iPendingAddOutClient[PENDING_MAX];
char   g_sPendingAddOutValue[PENDING_MAX][128];
int    g_iPendingAddOutCount;
bool   g_bPendingAddOutScheduled;
bool   g_bMirroringAddOutput;

public Plugin myinfo =
{
    name        = "一代与二代的角色槽位镜像处理",
    author      = "DeepSeek | Easy",
    description = "按正确对位镜像 L4D1/L4D2 角色选择器：一代图传送二代生还者，二代图使镜头/站位/传送覆盖一代生还者",
    version     = PLUGIN_VERSION,
    url         = ""
};

/**
 * 地图原始世代：1=L4D1，2=L4D2，0=无法读取。
 * 不使用 L4D2_SurvivorSet_GetEffective()，因为服务器可能强制把 L4D1 图的
 * 索引池改成二代；这里只判断地图本身属于哪一代。
 * 通过本插件 gamedata 的 GetMissionInfo + KeyValues::GetInt 读取 mission 的
 * survivor_set；不再调用 Left4DHooks 的 L4D2_GetSurvivorSetMap（其内部
 * GetMissionInfo 地址异常时会抛错打断检测）。
 */
int GetMapSurvivorSet()
{
    if (g_hSDK_GetMissionInfo != null && g_hSDK_KeyValuesGetInt != null)
    {
        Address pMissionInfo = SDKCall(g_hSDK_GetMissionInfo);
        if (pMissionInfo != Address_Null)
        {
            int set = SDKCall(g_hSDK_KeyValuesGetInt, pMissionInfo, "survivor_set", 2);
            return (set == 1 || set == 2) ? set : 0;
        }

        if (g_cDebug.BoolValue)
            PrintToServer("%s 地图 mission 指针为空，稍后重试读取 survivor_set", LOG_TAG);
        return 0;
    }

    return 0;
}

public void OnPluginStart()
{
    g_cEnable = CreateConVar("l4d2_slotmirror_enable", "1",
                             "=== 总开关（0：关闭 | 1：开启） === ", FCVAR_NOTIFY, true, 0.0, true, 1.0);

    g_cDebug  = CreateConVar("l4d2_slotmirror_debug", "0",
                             "=== 调试日志（0：关闭 | 1：开启） === ", FCVAR_NOTIFY, true, 0.0, true, 1.0);

    g_cDualTargets = CreateConVar("l4d2_slotmirror_dual_targets", "1",
                                  "=== 反向多角色时镜像镜头/站位对位总开关（0：关闭 | 1：开启） === ",
                                  FCVAR_NOTIFY, true, 0.0, true, 1.0);

    g_cBorrowPositions = CreateConVar("l4d2_slotmirror_borrow_positions", "1",
                                      "=== 未占槽/超出8人的对位者在 ForceSurvivorPositions 时借用主槽 SurvivorName 站位（0：关闭 | 1：开启，默认） === ",
                                      FCVAR_NOTIFY, true, 0.0, true, 1.0);

    g_cBatchFill = CreateConVar("l4d2_slotmirror_batch_fill", "0",
                                "=== 传送批次结束后把未被地图命中且未被镜像覆盖的生还者补传到批次最后一个站位（0：关闭，避免拖动整队 | 1：开启（非必要情况，不建议开）） === ",
                                FCVAR_NOTIFY, true, 0.0, true, 1.0);

    g_cCamera = CreateConVar("l4d2_slotmirror_camera", "1",
                             "=== 反向多角色时相机对位观看/闲置接管保持/结束恢复（0：关闭 | 1：开启，默认） === ",
                             FCVAR_NOTIFY, true, 0.0, true, 1.0);

    AutoExecConfig(true, "l4d2_survivor_slot_mirror");

    GameData hGd = new GameData("l4d2_survivor_slot_mirror");
    if (hGd == null)
    {
        LogError("%s gamedata 加载失败", LOG_TAG);
        return;
    }
    g_addrSetViewEntity = hGd.GetMemSig("CBasePlayer::SetViewEntity");
    if (g_addrSetViewEntity != Address_Null)
    {
        int prologue = view_as<int>(g_addrSetViewEntity);
        g_bWindowsBuild = (LoadFromAddress(view_as<Address>(prologue), NumberType_Int8) == 0x55
                           && LoadFromAddress(view_as<Address>(prologue + 1), NumberType_Int8) == 0x8B
                           && LoadFromAddress(view_as<Address>(prologue + 2), NumberType_Int8) == 0xEC);
    }

    // 直接读取地图 mission 的 survivor_set，不依赖 Left4DHooks 的
    // L4D2_GetSurvivorSetMap 原生；与 All_round_survivor_identity_select 相同做法。
    StartPrepSDKCall(SDKCall_Static);
    if (PrepSDKCall_SetFromConf(hGd, SDKConf_Signature, "CTerrorGameRules::GetMissionInfo"))
    {
        PrepSDKCall_SetReturnInfo(SDKType_PlainOldData, SDKPass_Plain);
        g_hSDK_GetMissionInfo = EndPrepSDKCall();
    }
    StartPrepSDKCall(SDKCall_Raw);
    if (PrepSDKCall_SetFromConf(hGd, SDKConf_Signature, "KeyValues::GetInt"))
    {
        PrepSDKCall_AddParameter(SDKType_String, SDKPass_Pointer);
        PrepSDKCall_AddParameter(SDKType_PlainOldData, SDKPass_Plain);
        PrepSDKCall_SetReturnInfo(SDKType_PlainOldData, SDKPass_Plain);
        g_hSDK_KeyValuesGetInt = EndPrepSDKCall();
    }
    if (g_hSDK_GetMissionInfo == null || g_hSDK_KeyValuesGetInt == null)
    {
        LogError("%s 缺少地图世代 gamedata 签名（CTerrorGameRules::GetMissionInfo / KeyValues::GetInt），请更新 gamedata", LOG_TAG);
    }

    // 准备好引擎 CBasePlayer 的恢复函数，用于相机结束时完整恢复对位玩家：
    // 即使相机实体随后已被地图销毁，也能可靠清除视角/控制/视图模型。
    // ShowViewModel 在 Windows 2243 被内联，不在这里准备，改用对象虚函数回退。
    StartPrepSDKCall(SDKCall_Raw);
    if (PrepSDKCall_SetFromConf(hGd, SDKConf_Signature, "CBasePlayer::SetViewEntity"))
    {
        PrepSDKCall_AddParameter(SDKType_PlainOldData, SDKPass_Plain);
        g_hSDK_SetViewEntity = EndPrepSDKCall();
    }

    StartPrepSDKCall(SDKCall_Raw);
    if (PrepSDKCall_SetFromConf(hGd, SDKConf_Signature, "CBasePlayer::EnableControl"))
    {
        PrepSDKCall_AddParameter(SDKType_PlainOldData, SDKPass_Plain);
        g_hSDK_EnableControl = EndPrepSDKCall();
    }

    if (!g_bWindowsBuild)
    {
        StartPrepSDKCall(SDKCall_Raw);
        if (PrepSDKCall_SetFromConf(hGd, SDKConf_Signature, "CBasePlayer::ShowViewModel"))
        {
            PrepSDKCall_AddParameter(SDKType_PlainOldData, SDKPass_Plain);
            g_hSDK_ShowViewModel = EndPrepSDKCall();
        }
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

    // 解除站位：地图只对 L4D1/原生角色发 Release，被镜像送入站位的对位玩家
    // 也必须同步解除，否则会一直保持 EnableControl(false) 的锁定状态。
    g_hDH_ReleaseFromPos = DHookCreateDetour(Address_Null, CallConv_THISCALL,
                                             ReturnType_Void, ThisPointer_CBaseEntity);
    if (g_hDH_ReleaseFromPos == null
        || !DHookSetFromConf(g_hDH_ReleaseFromPos, hGd, SDKConf_Signature,
                             "CTerrorPlayer::InputReleaseFromSurvivorPosition"))
    {
        LogError("%s 找不到签名：CTerrorPlayer::InputReleaseFromSurvivorPosition", LOG_TAG);
        g_hDH_ReleaseFromPos = null;
    }
    else
    {
        DHookAddParam(g_hDH_ReleaseFromPos, HookParamType_Int);
        if (!DHookEnableDetour(g_hDH_ReleaseFromPos, true, Hook_InputReleaseFromPosPost))
        {
            LogError("%s 启用 ReleaseFromSurvivorPosition Post 失败", LOG_TAG);
            g_hDH_ReleaseFromPos = null;
        }
        else if (g_cDebug.BoolValue)
            PrintToServer("%s 已挂钩 ReleaseFromSurvivorPosition（镜像解除站位）", LOG_TAG);
    }

    // 地图用 !角色 AddOutput "origin x y z" 做演出结束后的归位；
    // 镜像对位玩家也需要收到同一条 origin AddOutput。
    g_hDH_InputAddOutput = DHookCreateDetour(Address_Null, CallConv_THISCALL,
                                             ReturnType_Void, ThisPointer_CBaseEntity);
    if (g_hDH_InputAddOutput == null
        || !DHookSetFromConf(g_hDH_InputAddOutput, hGd, SDKConf_Signature,
                             "CBaseEntity::InputAddOutput"))
    {
        LogError("%s 找不到签名：CBaseEntity::InputAddOutput", LOG_TAG);
        g_hDH_InputAddOutput = null;
    }
    else
    {
        DHookAddParam(g_hDH_InputAddOutput, HookParamType_ObjectPtr);
        if (!DHookEnableDetour(g_hDH_InputAddOutput, true, Hook_InputAddOutputPost))
        {
            LogError("%s 启用 AddOutput Post 失败", LOG_TAG);
            g_hDH_InputAddOutput = null;
        }
        else if (g_cDebug.BoolValue)
            PrintToServer("%s 已挂钩 InputAddOutput（镜像 origin 归位）", LOG_TAG);
    }

    // ★ 正向（L4D1 地图）选择器映射：保留原来的 GetPlayerByCharacter
    //   return detour（与 l4d2_cameo_isolation 相同的做法），直接返回
    //   team 2 生还者实体地址，避免参数 remap 在客串存在时落到错误阵营。
    //   反向（L4D2 地图）不全局改这个函数，避免影响补 Bot / 复活等逻辑。
    g_hDH_GetPlayerByChar = DHookCreateDetour(Address_Null, CallConv_CDECL,
                                              ReturnType_Int, ThisPointer_Ignore);
    if (g_hDH_GetPlayerByChar == null
        || !DHookSetFromConf(g_hDH_GetPlayerByChar, hGd, SDKConf_Signature,
                             "CTerrorPlayer::GetPlayerByCharacter"))
    {
        LogError("%s 找不到签名：CTerrorPlayer::GetPlayerByCharacter", LOG_TAG);
        g_hDH_GetPlayerByChar = null;
    }
    else
    {
        DHookAddParam(g_hDH_GetPlayerByChar, HookParamType_Int);
        if (!DHookEnableDetour(g_hDH_GetPlayerByChar, false, Hook_GetPlayerByCharacter_Pre))
        {
            LogError("%s 启用 GetPlayerByCharacter Pre 失败", LOG_TAG);
            g_hDH_GetPlayerByChar = null;
        }
        else if (g_cDebug.BoolValue)
        {
            PrintToServer("%s 已挂钩 GetPlayerByCharacter（正向 L4D1 地图角色槽位映射）", LOG_TAG);
        }
    }

    // ★ 反向（L4D2 地图）地图实体选择器入口：
    //   地图输出目标、point_viewcontrol_survivor Enable 参数、
    //   point_viewcontrol_multiplayer 目标等解析 !nick/!rochelle/!coach/!ellis
    //   时都会先进入 CGlobalEntityList::FindEntityByName。
    //   在这里定向到 team 2 槽位生还者；L4D1 角色名/守卫者请求一律放行。
    g_hDH_FindEntityByName = DHookCreateFromConf(hGd, "CGlobalEntityList::FindEntityByName");
    if (g_hDH_FindEntityByName == null)
    {
        LogError("%s 找不到函数配置：CGlobalEntityList::FindEntityByName", LOG_TAG);
    }
    else if (!DHookEnableDetour(g_hDH_FindEntityByName, false, Hook_FindEntityByName_Pre))
    {
        LogError("%s 启用 FindEntityByName Pre 失败", LOG_TAG);
        g_hDH_FindEntityByName = null;
    }
    else if (g_cDebug.BoolValue)
    {
        PrintToServer("%s 已挂钩 FindEntityByName（反向 L4D2 地图角色选择器映射）", LOG_TAG);
    }

    // ★ ForceSurvivorPositions 用 GetCharacterDisplayName() 与
    //   info_survivor_position.SurvivorName 比对。反向模式下，在
    //   ForceSurvivorPositions 期间把 team 2 的 L4D1 生还者显示名替换成
    //   其占用的 L4D2 角色槽位名，引擎即可原生完成摆设、锁定与 Intro 序列。
    //   守卫者（team 4）不替换，保持原有客串站位演出。
    g_hDH_GetCharDisplay = DHookCreateDetour(Address_Null, CallConv_THISCALL,
                                             ReturnType_CharPtr, ThisPointer_CBaseEntity);
    if (g_hDH_GetCharDisplay == null
        || !DHookSetFromConf(g_hDH_GetCharDisplay, hGd, SDKConf_Signature,
                             "CTerrorPlayer::GetCharacterDisplayName"))
    {
        LogError("%s 找不到签名：CTerrorPlayer::GetCharacterDisplayName", LOG_TAG);
        g_hDH_GetCharDisplay = null;
    }
    else if (!DHookEnableDetour(g_hDH_GetCharDisplay, false, Hook_GetCharacterDisplayName_Pre))
    {
        LogError("%s 启用 GetCharacterDisplayName Pre 失败", LOG_TAG);
        g_hDH_GetCharDisplay = null;
    }
    else if (g_cDebug.BoolValue)
    {
        PrintToServer("%s 已挂钩 GetCharacterDisplayName（ForceSurvivorPositions 角色名映射）", LOG_TAG);
    }

    // ★ 反向映射会把地图的 !coach 等选择器指向槽位生还者（可能是一代角色）。
    //   CancelCurrentScene 会在目标身上触发 SceneCancelled 语音/响应链；
    //   如果目标不是该角色的原生二代生还者，响应链可能反复解析同一选择器。
    //   这里识别“非原生槽位”的 CancelCurrentScene 并跳过，保持原生语义。
    g_hDH_InputCancelScene = DHookCreateDetour(Address_Null, CallConv_THISCALL,
                                               ReturnType_Void, ThisPointer_CBaseEntity);
    if (g_hDH_InputCancelScene == null
        || !DHookSetFromConf(g_hDH_InputCancelScene, hGd, SDKConf_Signature,
                             "CTerrorPlayer::InputCancelCurrentScene"))
    {
        LogError("%s 找不到签名：CTerrorPlayer::InputCancelCurrentScene", LOG_TAG);
        g_hDH_InputCancelScene = null;
    }
    else
    {
        DHookAddParam(g_hDH_InputCancelScene, HookParamType_Int);
        if (!DHookEnableDetour(g_hDH_InputCancelScene, false, Hook_InputCancelCurrentScene_Pre))
        {
            LogError("%s 启用 InputCancelCurrentScene Pre 失败", LOG_TAG);
            g_hDH_InputCancelScene = null;
        }
        else if (g_cDebug.BoolValue)
        {
            PrintToServer("%s 已挂钩 InputCancelCurrentScene（非原生槽位保护）", LOG_TAG);
        }
    }

    // ★ CScene 演员名解析：CSceneEntity 遇到 "Coach"/"Mechanic"/"Producer"/
    //   "Gambler" 等别名会直接调用 GetPlayerByCharacter。反向地图若只有
    //   L4D1 生还者，原生查不到 L4D2 角色，场景会报 unable to find actor。
    //   Pre 钩子在无原生 L4D2 角色时回退到槽位生还者，有原生时保持原生。
    g_hDH_CSceneFindEntity = DHookCreateFromConf(hGd, "CSceneEntity::FindNamedEntity");
    if (g_hDH_CSceneFindEntity == null)
    {
        LogError("%s 找不到函数配置：CSceneEntity::FindNamedEntity", LOG_TAG);
    }
    else if (!DHookEnableDetour(g_hDH_CSceneFindEntity, false, Hook_CSceneFindNamedEntity_Pre))
    {
        LogError("%s 启用 CSceneEntity::FindNamedEntity Pre 失败", LOG_TAG);
        g_hDH_CSceneFindEntity = null;
    }
    else if (g_cDebug.BoolValue)
    {
        PrintToServer("%s 已挂钩 CSceneEntity::FindNamedEntity（场景演员回退槽位生还者）", LOG_TAG);
    }

    // ★ 反向 8 角色时，地图的 point_viewcontrol_survivor Enable 只能命中
    //   原生 L4D2 目标。这里不克隆实体：下一帧让对位玩家也走真实的
    //   CSurvivorCamera::Enable（设置 m_hViewEntity/控制状态），原机最后
    //   仍指向原生目标；Disable 时下一帧再走真实 Disable 清理对位玩家。
    g_hDH_CameraInputEnable = DHookCreateDetour(Address_Null, CallConv_THISCALL,
                                                ReturnType_Void, ThisPointer_CBaseEntity);
    if (g_hDH_CameraInputEnable == null
        || !DHookSetFromConf(g_hDH_CameraInputEnable, hGd, SDKConf_Signature,
                             "CSurvivorCamera::InputEnable"))
    {
        LogError("%s 找不到签名：CSurvivorCamera::InputEnable", LOG_TAG);
        g_hDH_CameraInputEnable = null;
    }
    else
    {
        DHookAddParam(g_hDH_CameraInputEnable, HookParamType_ObjectPtr);
        if (!DHookEnableDetour(g_hDH_CameraInputEnable, false, Hook_CameraInputEnable_Pre))
        {
            LogError("%s 启用 CSurvivorCamera::InputEnable Pre 失败", LOG_TAG);
            g_hDH_CameraInputEnable = null;
        }
        else if (g_cDebug.BoolValue)
        {
            PrintToServer("%s 已挂钩 CSurvivorCamera::InputEnable（镜头对位观看）", LOG_TAG);
        }
    }

    g_hDH_CameraDisable = DHookCreateDetour(Address_Null, CallConv_THISCALL,
                                            ReturnType_Void, ThisPointer_CBaseEntity);
    if (g_hDH_CameraDisable == null
        || !DHookSetFromConf(g_hDH_CameraDisable, hGd, SDKConf_Signature,
                             "CSurvivorCamera::Disable"))
    {
        LogError("%s 找不到签名：CSurvivorCamera::Disable", LOG_TAG);
        g_hDH_CameraDisable = null;
    }
    else if (!DHookEnableDetour(g_hDH_CameraDisable, true, Hook_CameraDisable_Post))
    {
        LogError("%s 启用 CSurvivorCamera::Disable Post 失败", LOG_TAG);
        g_hDH_CameraDisable = null;
    }
    else if (g_cDebug.BoolValue)
    {
        PrintToServer("%s 已挂钩 CSurvivorCamera::Disable（镜头对位清理）", LOG_TAG);
    }

    // 闲置接管/换人时引擎会把玩家视角重置为自身或空；只要该玩家仍是
    // 当前相机演出的对位观看者，就把 SetViewEntity 的目标改回相机。
    g_hDH_SetViewEntity = DHookCreateDetour(Address_Null, CallConv_THISCALL,
                                            ReturnType_Void, ThisPointer_CBaseEntity);
    if (g_hDH_SetViewEntity == null
        || !DHookSetFromConf(g_hDH_SetViewEntity, hGd, SDKConf_Signature,
                             "CBasePlayer::SetViewEntity"))
    {
        LogError("%s 找不到签名：CBasePlayer::SetViewEntity", LOG_TAG);
        g_hDH_SetViewEntity = null;
    }
    else
    {
        DHookAddParam(g_hDH_SetViewEntity, HookParamType_CBaseEntity);
        if (!DHookEnableDetour(g_hDH_SetViewEntity, false, Hook_SetViewEntity_Pre))
        {
            LogError("%s 启用 CBasePlayer::SetViewEntity Pre 失败", LOG_TAG);
            g_hDH_SetViewEntity = null;
        }
        else if (g_cDebug.BoolValue)
        {
            PrintToServer("%s 已挂钩 CBasePlayer::SetViewEntity（镜头对位保持）", LOG_TAG);
        }
    }

    delete hGd;

    CreateTimer(0.25, Timer_BatchCheck, _, TIMER_REPEAT);
}

public void OnPluginEnd()
{
    if (g_hDH_InputTeleport != null)
        DHookDisableDetour(g_hDH_InputTeleport, true, Hook_InputTeleportPost);

    if (g_hDH_ReleaseFromPos != null)
        DHookDisableDetour(g_hDH_ReleaseFromPos, true, Hook_InputReleaseFromPosPost);

    if (g_hDH_InputAddOutput != null)
        DHookDisableDetour(g_hDH_InputAddOutput, true, Hook_InputAddOutputPost);

    if (g_hDH_GetPlayerByChar != null)
        DHookDisableDetour(g_hDH_GetPlayerByChar, false, Hook_GetPlayerByCharacter_Pre);

    if (g_hDH_GetCharDisplay != null)
        DHookDisableDetour(g_hDH_GetCharDisplay, false, Hook_GetCharacterDisplayName_Pre);

    if (g_hDH_FindEntityByName != null)
        DHookDisableDetour(g_hDH_FindEntityByName, false, Hook_FindEntityByName_Pre);

    if (g_hDH_InputCancelScene != null)
        DHookDisableDetour(g_hDH_InputCancelScene, false, Hook_InputCancelCurrentScene_Pre);

    if (g_hDH_CSceneFindEntity != null)
        DHookDisableDetour(g_hDH_CSceneFindEntity, false, Hook_CSceneFindNamedEntity_Pre);

    if (g_hDH_CameraInputEnable != null)
        DHookDisableDetour(g_hDH_CameraInputEnable, false, Hook_CameraInputEnable_Pre);

    if (g_hDH_CameraDisable != null)
        DHookDisableDetour(g_hDH_CameraDisable, true, Hook_CameraDisable_Post);

    if (g_hDH_SetViewEntity != null)
        DHookDisableDetour(g_hDH_SetViewEntity, false, Hook_SetViewEntity_Pre);

}

/**
 * 地图结束/切换时先把运行态清空，避免旧地图的定时器、排队帧或相机钩子
 * 在地图卸载/新图加载过程中继续操作旧实体。
 */
public void OnMapEnd()
{
    ResetRuntimeState();
}

void ResetRuntimeState()
{
    ResetBatch();

    g_bActiveMap = false;
    g_iMapSet = 0;
    g_iSetRetries = 0;
    g_iForcePositionsDepth = 0;
    g_fForcePositionsDeadline = 0.0;
    ClearRoleAssignments();
    for (int i = 0; i < CAMERA_MIRROR_MAX; i++)
    {
        g_iCameraExtraPlayer[i] = 0;
        g_iCameraPendingRole[i] = -1;
        g_iCameraPendingExtra[i] = 0;
    }
    g_iCameraOverrideRole = -1;
    g_iCameraOverrideOwner = 0;
    g_bCameraEnableGuard = false;
    g_bCameraCleanup = false;
    g_bCameraPendingScheduled = false;
    g_iPendingCount = 0;
    g_bPendingScheduled = false;
    g_bFiring = false;
    g_iPendingReleaseCount = 0;
    g_bPendingReleaseScheduled = false;
    g_bReleasingMirror = false;
    g_iPendingAddOutCount = 0;
    g_bPendingAddOutScheduled = false;
    g_bMirroringAddOutput = false;

    g_iBurstChar = -1;
    g_iBurstFrames = 0;
    g_iBurstSameTick = 0;
    g_iBurstLastTick = 0;
    g_iBurstMuteUntilTick = 0;
    g_iCancelBurstTarget = 0;
    g_iCancelBurstTick = 0;
    g_iCancelBurstCount = 0;
    g_iCancelMuteTarget = 0;
    g_iCancelMuteUntilTick = 0;

    for (int i = 0; i <= MaxClients; i++)
    {
        g_fRoleSelectorTime[i] = 0.0;
        g_iCameraForExtra[i] = 0;
        g_bMirrorPositioned[i] = false;
    }
}

public void OnMapStart()
{
    ResetRuntimeState();
    RequestFrame(Frame_DetectMap);
}

/**
 * 判定本地图是否适合本插件
 *
 * L4D1 地图只启用正向镜像（L4D1 选择器 → L4D2 生还者）；
 * L4D2 地图只启用反向镜像（L4D2 选择器 → L4D1 生还者）。
 * 两侧逻辑都只处理生还者阵营（team 2），不触碰守卫者（team 4）。
 */
public void Frame_DetectMap()
{
    if (g_hSDK_GetMissionInfo == null || g_hSDK_KeyValuesGetInt == null)
    {
        if (g_cDebug.BoolValue)
            PrintToServer("%s 缺少地图世代 gamedata 签名，跳过本地图（请更新 gamedata）", LOG_TAG);
        return;
    }

    int mapSet = GetMapSurvivorSet();
    if (mapSet == 0
        && g_iSetRetries < DETECT_SET_RETRIES)
    {
        g_iSetRetries++;
        CreateTimer(0.25, Timer_DetectMap, _, TIMER_FLAG_NO_MAPCHANGE);
        return;
    }

    g_iSetRetries = 0;
    g_iMapSet = mapSet;
    g_bActiveMap = (mapSet == 1 || mapSet == 2);

    if (g_cDebug.BoolValue)
        PrintToServer("%s 地图世代=%s：%s", LOG_TAG,
                      mapSet == 1 ? "L4D1" : (mapSet == 2 ? "L4D2" : "未知"),
                      mapSet == 1 ? "启用正向槽位镜像（L4D1→L4D2）"
                                  : (mapSet == 2 ? "启用反向槽位镜像（L4D2→L4D1，仅 team 2）"
                                                 : "未知世代，不介入"));

}

public Action Timer_DetectMap(Handle timer)
{
    Frame_DetectMap();
    return Plugin_Stop;
}

bool GetCameraInputString(DHookParam hParams, char[] buffer, int maxlen)
{
    if (hParams == null || maxlen < 2)
        return false;

    int type = DHookGetParamObjectPtrVar(hParams, 1, 24, ObjectValueType_Int);
    int strPtr = DHookGetParamObjectPtrVar(hParams, 1, 8, ObjectValueType_Int);
    if (type != 2 || strPtr == 0)
        return false;

    Address p = view_as<Address>(strPtr);
    for (int i = 0; i < maxlen - 1; i++)
    {
        int c = LoadFromAddress(p + view_as<Address>(i), NumberType_Int8);
        buffer[i] = c;
        if (c == 0)
            return i > 0;
    }

    buffer[maxlen - 1] = '\0';
    return true;
}

void ClearCameraPair(int camera)
{
    if (camera < 1 || camera >= CAMERA_MIRROR_MAX)
        return;

    int extra = g_iCameraExtraPlayer[camera];
    if (extra > 0 && extra <= MaxClients && g_iCameraForExtra[extra] == camera)
        g_iCameraForExtra[extra] = 0;

    g_iCameraExtraPlayer[camera] = 0;
}

/**
 * 8 角色同场时，地图的 point_viewcontrol_survivor Enable 只会把原生 L4D2
 * 设为观看目标。这里不克隆实体，而是把对位玩家也通过真实的
 * CSurvivorCamera::InputEnable/Enable 送进相机：
 *   · 下一帧先带 override Enable 对位玩家（设置其 m_hViewEntity、控制状态、
 *     FOV、相机内部标志），此时相机目标字段暂时指向对位玩家；
 *   · 再放行地图原本的 Enable，让相机目标最终回到原生 L4D2，StartMovement/
 *     FollowTarget/Disable 都继续按原生目标工作。
 * 两代玩家都处于真实相机状态，监听 m_hViewEntity 的插件能识别两者。
 */
public MRESReturn Hook_CameraInputEnable_Pre(int pThis, DHookParam hParams)
{
    if (!IsActive() || g_iMapSet != 2 || !g_cDualTargets.BoolValue || !g_cCamera.BoolValue)
        return MRES_Ignored;

    if (pThis < 1 || pThis >= CAMERA_MIRROR_MAX)
        return MRES_Ignored;

    // 本插件内部发送的 Enable（补对位/清理对位）：直接放行原函数。
    if (g_bCameraEnableGuard)
        return MRES_Ignored;

    char target[64];
    bool haveTarget = GetCameraInputString(hParams, target, sizeof(target));

    // 地图再次 Enable 同一相机：撤销尚未执行的旧补位，重新配对。
    g_iCameraPendingRole[pThis] = -1;
    if (g_iCameraExtraPlayer[pThis] > 0)
        ClearCameraPair(pThis);

    if (!haveTarget || target[0] != '!')
        return MRES_Ignored;

    int role = GetCharacterFromSelectorName(target[1]);
    if (role < 0 || role > 3)
        return MRES_Ignored;

    int nativeOwner = FindTeam2ByCharacter(role, true);
    int mirrorChar = GetCounterpartCharacter(role);
    int mirrorOwner = (mirrorChar >= 0) ? FindTeam2ByCharacter(mirrorChar, true) : 0;

    // 只有原生 L4D2 与 L4D1 对位同时存活时才补对位观看；单代场景原机照常工作。
    if (nativeOwner <= 0 || mirrorOwner <= 0 || mirrorOwner == nativeOwner)
        return MRES_Ignored;

    if (g_cDebug.BoolValue)
    {
        PrintToServer("%s 摄像机 InputEnable：ent=%d target=%s",
                      LOG_TAG, pThis, target);
    }

    g_iCameraExtraPlayer[pThis] = mirrorOwner;
    g_iCameraForExtra[mirrorOwner] = pThis;

    // ★ 不能在当前 detour 内递归调用同一条 Enable 输入（DHooks 嵌套崩溃）。
    //   先让地图原 Enable 正常启用到原生目标；下一帧再依次用真实 Enable
    //   补启用对位玩家、并重新启用到原生目标（保证相机目标字段最终仍是原生）。
    g_iCameraPendingRole[pThis] = role;
    g_iCameraPendingExtra[pThis] = mirrorOwner;
    if (!g_bCameraPendingScheduled)
    {
        g_bCameraPendingScheduled = true;
        RequestFrame(Frame_ApplyCameraMirror);
    }

    if (g_cDebug.BoolValue)
    {
        PrintToServer("%s 镜头对位观看排队：%s (role=%d) 原生 %s=%d，对位 %s=%d",
                      LOG_TAG, target, role,
                      IsFakeClient(nativeOwner) ? "bot" : "玩家", nativeOwner,
                      IsFakeClient(mirrorOwner) ? "bot" : "玩家", mirrorOwner);
    }

    return MRES_Ignored;
}

/**
 * 对位玩家在演出中途被闲置接管/重设视角时，引擎会调用
 * CBasePlayer::SetViewEntity(player, NULL/自身)。只要配对仍有效，
 * 就把参数改回当前相机，保持与真正相机目标一致。
 */
public MRESReturn Hook_SetViewEntity_Pre(int pThis, DHookParam hParams)
{
    if (!IsActive() || g_iMapSet != 2 || !g_cDualTargets.BoolValue || !g_cCamera.BoolValue || g_bCameraCleanup)
        return MRES_Ignored;

    if (pThis < 1 || pThis > MaxClients)
        return MRES_Ignored;

    int camera = g_iCameraForExtra[pThis];
    if (camera <= 0 || camera >= CAMERA_MIRROR_MAX || !IsValidEntity(camera))
        return MRES_Ignored;

    if (!IsClientInGame(pThis))
    {
        g_iCameraForExtra[pThis] = 0;
        if (g_iCameraExtraPlayer[camera] == pThis)
            g_iCameraExtraPlayer[camera] = 0;
        return MRES_Ignored;
    }

    int view = DHookGetParam(hParams, 1);
    if (view == camera)
        return MRES_Ignored;

    DHookSetParam(hParams, 1, camera);

    if (g_cDebug.BoolValue)
    {
        PrintToServer("%s 镜头对位保持：%s=%d 的视角重置被改回 camera=%d",
                      LOG_TAG, IsFakeClient(pThis) ? "bot" : "玩家", pThis, camera);
    }

    return MRES_ChangedHandled;
}

public MRESReturn Hook_CameraDisable_Post(int pThis)
{
    if (pThis < 1 || pThis >= CAMERA_MIRROR_MAX)
        return MRES_Ignored;

    int extra = g_iCameraExtraPlayer[pThis];
    if (extra <= 0)
        return MRES_Ignored;

    bool isCurrent = (g_iCameraForExtra[extra] == pThis);
    ClearCameraPair(pThis);
    g_iCameraPendingRole[pThis] = -1;

    if (!isCurrent || !IsClientInGame(extra))
        return MRES_Ignored;

    // 原机 Disable 只清理相机当前目标（原生 L4D2）。对位玩家立刻走引擎
    // CBasePlayer 的 SetViewEntity(NULL) / EnableControl(true) / ShowViewModel(true)，
    // 与 CSurvivorCamera::Disable 对目标玩家做的清理一致；不依赖相机实体
    // 之后是否被地图销毁，也不需要下一帧再进入相机。
    g_bCameraCleanup = true;
    ForceResetPlayerCameraView(extra);
    g_bCameraCleanup = false;

    if (g_cDebug.BoolValue)
    {
        PrintToServer("%s 镜头对位结束：camera=%d 已恢复 %s=%d 的视角/控制/视图模型",
                      LOG_TAG, pThis,
                      IsFakeClient(extra) ? "bot" : "玩家", extra);
    }

    return MRES_Ignored;
}

/**
 * 下一帧补真实相机状态：
 *   1) 用 override Enable 对位玩家 → m_hViewEntity/控制状态/内部标志与原生一致；
 *   2) 清除 override 再 Enable 原生目标 → 相机目标字段最终回到原生 L4D2。
 * 调用发生在所有 detour 返回之后，避免 DHooks 嵌套 detour。
 */
public void Frame_ApplyCameraMirror()
{
    g_bCameraPendingScheduled = false;
    g_bCameraEnableGuard = true;

    for (int camera = 1; camera < CAMERA_MIRROR_MAX; camera++)
    {
        int role = g_iCameraPendingRole[camera];
        if (role < 0)
            continue;

        int extra = g_iCameraPendingExtra[camera];
        g_iCameraPendingRole[camera] = -1;
        g_iCameraPendingExtra[camera] = 0;

        if (!g_cCamera.BoolValue)
        {
            ClearCameraPair(camera);
            continue;
        }

        if (!IsValidEntity(camera) || extra <= 0
            || g_iCameraExtraPlayer[camera] != extra
            || !IsClientInGame(extra))
        {
            if (g_iCameraExtraPlayer[camera] > 0)
                ClearCameraPair(camera);
            continue;
        }

        g_iCameraOverrideRole = role;
        g_iCameraOverrideOwner = extra;
        SetVariantString(g_sRoleSelectors[role]);
        AcceptEntityInput(camera, "Enable", 0, 0);

        g_iCameraOverrideRole = -1;
        g_iCameraOverrideOwner = 0;
        SetVariantString(g_sRoleSelectors[role]);
        AcceptEntityInput(camera, "Enable", 0, 0);

        if (g_cDebug.BoolValue)
        {
            PrintToServer("%s 镜头对位观看生效（真实相机状态）：camera=%d %s 对位 %s=%d",
                          LOG_TAG, camera, g_sRoleSelectors[role],
                          IsFakeClient(extra) ? "bot" : "玩家", extra);
        }
    }

    g_bCameraEnableGuard = false;
}

/**
 * Windows 2243 的 CBasePlayer::ShowViewModel 被 MSVC 内联，没有独立函数。
 * 按 CSurvivorCamera::Disable 内联的同一套逻辑恢复：
 *   viewmodel 对象位于 player+0x1a44，可见标志为 player+0x1acc；
 *   若标志 != 1，调用对象 vtable[0]（thiscall，this=对象，参数=&标志），再置 1。
 * 仅在 ShowViewModel 签名不可用时使用（Windows）；Linux 走 SDKCall。
 */
void RestoreViewModelByObject(int client)
{
    if (!g_bWindowsBuild)
        return;

    Address player = GetEntityAddress(client);
    if (player == Address_Null)
        return;

    Address flag = player + view_as<Address>(0x1acc);
    if (LoadFromAddress(flag, NumberType_Int8) == 1)
        return;

    Address obj = player + view_as<Address>(0x1a44);
    Address vtbl = view_as<Address>(LoadFromAddress(obj, NumberType_Int32));
    if (vtbl == Address_Null)
        return;

    Address fn = view_as<Address>(LoadFromAddress(vtbl, NumberType_Int32));
    if (fn == Address_Null)
        return;

    // 仅当虚函数地址落在 server 模块内（与 SetViewEntity 相距 16MB 内）才调用；
    // 避免签名缺失时在非 Windows 布局上误调用无效地址。
    if (g_addrSetViewEntity == Address_Null)
        return;
    int fnAddr = view_as<int>(fn);
    int refAddr = view_as<int>(g_addrSetViewEntity);
    if (fnAddr < refAddr - 0x1000000 || fnAddr > refAddr + 0x1000000)
        return;

    StartPrepSDKCall(SDKCall_Raw);
    if (!PrepSDKCall_SetAddress(fn))
        return;
    PrepSDKCall_AddParameter(SDKType_PlainOldData, SDKPass_Plain);
    Handle call = EndPrepSDKCall();
    if (call == null)
        return;

    SDKCall(call, obj, flag);
    StoreToAddress(flag, 1, NumberType_Int8);
    CloseHandle(call);

    if (g_cDebug.BoolValue)
        PrintToServer("%s 镜头恢复使用视图模型对象回退（Windows ShowViewModel 内联）", LOG_TAG);
}

/**
 * 走引擎 CBasePlayer 路径把玩家从相机状态完整恢复：
 *   SetViewEntity(NULL)   → m_hViewEntity / 引擎视图
 *   EnableControl(true)   → 解除相机/站位控制锁定
 *   ShowViewModel(true)   → 恢复第一人称视图模型
 * CSurvivorCamera::Disable 对目标玩家就是这三步；SDKCall 调用的是原函数，
 * 即使相机实体已被地图销毁也能生效。
 */
void ForceResetPlayerCameraView(int client)
{
    if (client < 1 || client > MaxClients || !IsClientInGame(client))
        return;

    if (g_hSDK_SetViewEntity != null)
    {
        SDKCall(g_hSDK_SetViewEntity, GetEntityAddress(client), Address_Null);
    }
    else
    {
        if (HasEntProp(client, Prop_Send, "m_hViewEntity"))
            SetEntPropEnt(client, Prop_Send, "m_hViewEntity", -1);
        if (HasEntProp(client, Prop_Data, "m_hViewEntity"))
            SetEntPropEnt(client, Prop_Data, "m_hViewEntity", -1);
        SetClientViewEntity(client, client);
    }

    if (g_hSDK_EnableControl != null)
        SDKCall(g_hSDK_EnableControl, GetEntityAddress(client), 1);

    if (g_hSDK_ShowViewModel != null)
        SDKCall(g_hSDK_ShowViewModel, GetEntityAddress(client), 1);
    else
        RestoreViewModelByObject(client);
}

// ============================================================================
//  角色槽位与镜像对位
// ============================================================================

/**
 * 正确的跨世代镜像对位：
 *   Nick(0) ↔ Bill(4)
 *   Rochelle(1) ↔ Zoey(5)
 *   Coach(2) ↔ Louis(7)
 *   Ellis(3) ↔ Francis(6)
 * 与 Windows 2243 GetCharacterDisplayName 内部映射一致。
 */
int GetCounterpartCharacter(int character)
{
    switch (character)
    {
        case 0: return 4;    // Nick → Bill
        case 1: return 5;    // Rochelle → Zoey
        case 2: return 7;    // Coach → Louis
        case 3: return 6;    // Ellis → Francis
        case 4: return 0;    // Bill → Nick
        case 5: return 1;    // Zoey → Rochelle
        case 6: return 3;    // Francis → Ellis
        case 7: return 2;    // Louis → Coach
    }
    return -1;
}

/**
 * 把地图选择器字符串（如 "nick"、"Bill"、"Gambler"）转成角色枚举。
 * 支持 GetCharacterFromName 认可的标准名与模型别名；不是角色名返回 -1。
 */
int GetCharacterFromSelectorName(const char[] name)
{
    if (StrEqual(name, "nick", false) || StrEqual(name, "gambler", false))
        return 0;
    if (StrEqual(name, "rochelle", false) || StrEqual(name, "producer", false))
        return 1;
    if (StrEqual(name, "coach", false))
        return 2;
    if (StrEqual(name, "ellis", false) || StrEqual(name, "mechanic", false))
        return 3;
    if (StrEqual(name, "bill", false) || StrEqual(name, "namvet", false))
        return 4;
    if (StrEqual(name, "zoey", false) || StrEqual(name, "teengirl", false))
        return 5;
    if (StrEqual(name, "francis", false) || StrEqual(name, "biker", false))
        return 6;
    if (StrEqual(name, "louis", false) || StrEqual(name, "manager", false))
        return 7;

    return -1;
}

/** 请求的角色是否属于地图原始世代的地图角色槽位。 */
bool IsMapGenerationCharacter(int character)
{
    if (!g_bActiveMap)
        return false;

    if (g_iMapSet == 2)
        return (character >= 0 && character <= 3);
    if (g_iMapSet == 1)
        return (character >= 4 && character <= 7);

    return false;
}

bool IsEligibleSurvivorForRole(int client)
{
    return (IsClientInGame(client)
            && GetClientTeam(client) == TEAM_SURVIVOR
            && IsPlayerAlive(client));
}

int FindTeam2ByCharacter(int character, bool aliveOnly)
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsSurvivorClient(i))
            continue;
        if (aliveOnly && !IsPlayerAlive(i))
            continue;
        if (HasEntProp(i, Prop_Send, "m_survivorCharacter")
            && GetEntProp(i, Prop_Send, "m_survivorCharacter") == character)
        {
            return i;
        }
    }
    return 0;
}

/** 守卫者/客串 Bot（team 4）是否占用了该角色；用于避免反向映射误伤客串。 */
int FindGuardianByCharacter(int character)
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || GetClientTeam(i) != TEAM_GUARDIAN)
            continue;
        if (HasEntProp(i, Prop_Send, "m_survivorCharacter")
            && GetEntProp(i, Prop_Send, "m_survivorCharacter") == character)
        {
            return i;
        }
    }
    return 0;
}

void ClearRoleAssignments()
{
    for (int i = 0; i < MAX_SURV_CHAR; i++)
        g_iRoleOwner[i] = 0;
    for (int i = 0; i <= MaxClients; i++)
    {
        g_iClientRole[i] = -1;
        g_iMirrorRole[i] = -1;
    }
}

void AssignRole(int client, int role, bool logIt)
{
    g_iRoleOwner[role] = client;
    g_iClientRole[client] = role;

    if (logIt && g_cDebug.BoolValue)
    {
        PrintToServer("%s 槽位分配：%s=%d (char=%d) → 地图角色 %s(%d)",
                      LOG_TAG, IsFakeClient(client) ? "bot" : "玩家", client,
                      GetEntProp(client, Prop_Send, "m_survivorCharacter"),
                      g_sCharacterNames[role], role);
    }
}

/**
 * 角色槽位分配（ForceSurvivorPositions 用）：
 *   L4D2 地图：地图角色槽位 0..3（Nick/Rochelle/Coach/Ellis）；
 *   L4D1 地图：地图角色槽位 4..7（Bill/Zoey/Francis/Louis）。
 *
 *   pass 1：队伍里原生属于地图世代的角色优先占自己的槽位；
 *   pass 2：异代生还者优先占对位槽位（对位空闲时）；
 *   pass 3：剩余生还者（对位被占、或自定义角色）依次补到空余槽位。
 *
 * 只遍历队伍 2 存活生还者；team 4 守卫者不参与、不被改写。
 */
void RebuildRoleAssignments(bool logIt)
{
    ClearRoleAssignments();

    if (!IsActive())
        return;

    int roleStart = (g_iMapSet == 1) ? 4 : 0;
    int roleEnd   = roleStart + 3;

    // pass 1：原生地图世代角色
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsEligibleSurvivorForRole(i) || g_iClientRole[i] != -1)
            continue;

        int ch = GetEntProp(i, Prop_Send, "m_survivorCharacter");
        if (ch >= roleStart && ch <= roleEnd && g_iRoleOwner[ch] == 0)
            AssignRole(i, ch, logIt);
    }

    // pass 2：异代对位
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsEligibleSurvivorForRole(i) || g_iClientRole[i] != -1)
            continue;

        int ch = GetEntProp(i, Prop_Send, "m_survivorCharacter");
        int cp = GetCounterpartCharacter(ch);
        if (cp >= roleStart && cp <= roleEnd && g_iRoleOwner[cp] == 0)
            AssignRole(i, cp, logIt);
    }

    // pass 3：补空余槽位（L4D1 对位被占、或自定义角色）
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsEligibleSurvivorForRole(i) || g_iClientRole[i] != -1)
            continue;

        for (int r = roleStart; r <= roleEnd; r++)
        {
            if (g_iRoleOwner[r] == 0)
            {
                AssignRole(i, r, logIt);
                break;
            }
        }
    }

    // 站位借用角色：所有未占主槽的生还者（8角色对位者、以及超过8人时的
    // 额外同角色副本）都记录一个地图世代角色名，供 ForceSurvivorPositions
    // 匹配命名站位，避免落入无 SurvivorName 的备用位置。
    //
    // 规则：
    //   · 本身是地图世代角色（如 L4D2 图的 Nick/Rochelle/Coach/Ellis 副本）
    //     → 直接借用自己同名角色；
    //   · 异代角色（如 L4D2 图里的 Bill/Zoey/Francis/Louis）→ 借用对位角色。
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsEligibleSurvivorForRole(i) || g_iClientRole[i] != -1)
            continue;

        int ch = GetEntProp(i, Prop_Send, "m_survivorCharacter");
        int role = -1;
        if (ch >= roleStart && ch <= roleEnd)
        {
            role = ch;
        }
        else
        {
            int cp = GetCounterpartCharacter(ch);
            if (cp >= roleStart && cp <= roleEnd)
                role = cp;
        }

        if (role < 0)
            continue;

        g_iMirrorRole[i] = role;
        if (logIt && g_cDebug.BoolValue)
        {
            PrintToServer("%s 站位借用角色：%s=%d (char=%d) → %s(%d)",
                          LOG_TAG, IsFakeClient(i) ? "bot" : "玩家", i, ch,
                          g_sCharacterNames[role], role);
        }
    }
}

// ============================================================================
// 输入 Post：反查站位 → 记录批次 → 镜像对位生还者
// ============================================================================
public MRESReturn Hook_InputTeleportPost(int pThis, DHookParam hParams)
{
    if (!IsActive() || g_bFiring || !IsSurvivorClient(pThis))
        return MRES_Ignored;

    // ★ 没有跨代对位伙伴（纯二代队 / 纯一代队 / 单代图）时完全交给地图原生：
    //   不记录批次、不补位、不镜像、不改控制状态。saltwell_3_d 这类纯二代
    //   地图的彩蛋演出因此不会再被本插件拖动整队或破坏。
    int mate = FindSlotMate(pThis);
    if (mate <= 0)
        return MRES_Ignored;

    // 反向（L4D2 地图）下，地图原生的 L4D1 角色选择器（!zoey / !louis / !francis）
    // 属于客串守卫者演出或三方图自带逻辑，不是本插件的 L4D2 角色槽位映射。
    // 尤其客串隔离会在 Pre 拦下对 team 2 的输入——DHooks 的 Post 仍会进入这里，
    // 若把这种“未实际执行/被拦截”的输入当成批次起点，就会把整队拖到目标当前所在位置。
    // 只有本次传送确实由本插件反向 FindEntityByName 映射后才接管；否则交回地图/客串隔离。
    if (g_iMapSet == 2)
    {
        int targetChar = GetEntProp(pThis, Prop_Send, "m_survivorCharacter");
        if (targetChar >= 4 && targetChar <= 7)
        {
            bool mappedByRoleSelector = (g_fRoleSelectorTime[pThis] > 0.0
                                         && (GetGameTime() - g_fRoleSelectorTime[pThis]) <= ROLE_SELECTOR_WINDOW);

            if (!mappedByRoleSelector)
            {
                if (g_cDebug.BoolValue)
                {
                    PrintToServer("%s 忽略地图原生 L4D1 角色传送：%s=%d char=%d（交回地图/客串隔离，不启动批次）",
                                  LOG_TAG, IsFakeClient(pThis) ? "bot" : "玩家", pThis, targetChar);
                }
                return MRES_Ignored;
            }
        }
    }

    float origin[3];
    GetClientAbsOrigin(pThis, origin);

    char station[64];
    bool hasStation = FindStationNear(origin, STATION_RADIUS, station, sizeof(station));

    // 反向模式下，落点匹配不到任何 info_survivor_position 时，通常说明：
    //   · 输入被客串隔离/其它插件拦截，目标并未移动；
    //   · 地图的站位实体已被移除或输入失败。
    // 此时绝不能把“同位置”作为整队补位落点，否则会把二代生还者拖到一代生还者/守卫者附近。
    if (g_iMapSet == 2 && !hasStation)
    {
        if (g_cDebug.BoolValue)
        {
            PrintToServer("%s 反向落点未匹配到站位，跳过批次：%s=%d",
                          LOG_TAG, IsFakeClient(pThis) ? "bot" : "玩家", pThis);
        }
        return MRES_Ignored;
    }

    if (g_cDebug.BoolValue)
        PrintToServer("%s 传送：%s=%d 落点站位=%s",
                      LOG_TAG, IsFakeClient(pThis) ? "bot" : "玩家", pThis,
                      hasStation ? station : "(未匹配到站位)");

    TrackBatch(pThis, origin, hasStation, station);

    // 正向（L4D1 地图）：L4D1 选择器命中原生 L4D1 后，对位补传 L4D2 伙伴。
    // 反向（L4D2 地图）：场上同时有原生 L4D2 与 L4D1 对位时，原生角色
    //   占槽并被地图直接命中；对位 L4D1 未占槽（g_iClientRole=-1），这里
    //   将其镜像到同一站位，实现与正向一致的“一代+二代”双命中。
    //   若对位生还者本身已占另一个槽位，则不再二传，避免重复传送。
    // 未覆盖到的生还者仅在开启 l4d2_slotmirror_batch_fill 时才由批次结束补位。
    if (g_iMapSet == 1)
    {
        FireTeleport(mate, hasStation, station, origin);
    }
    else if (g_iMapSet == 2)
    {
        if (g_iClientRole[mate] == -1)
            FireTeleport(mate, hasStation, station, origin);
    }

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
 * 对位关系：0↔4（Nick↔Bill）、1↔5（Rochelle↔Zoey）、
 *           2↔7（Coach↔Louis）、3↔6（Ellis↔Francis）
 */
int FindSlotMate(int client)
{
    int ch = GetEntProp(client, Prop_Send, "m_survivorCharacter");

    int target = GetCounterpartCharacter(ch);
    if (target < 0)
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
void FireTeleport(int client, bool hasStation, const char[] station, const float origin[3], bool fromBatch = false)
{
    // ★ 不在这里无条件标记"已处理"：只有在**确实传送/确实入队**之后才标记，
    //   否则队列满时会被误标成已处理，导致批次兜底不再补传该玩家。

    if (!hasStation || station[0] == '\0')
    {
        // 没有站位名时直接传送落点（TeleportEntity 不会重入被挂钩的函数）
        TeleportEntity(client, origin, NULL_VECTOR, NULL_VECTOR);
        g_bMoved[client] = true;
        g_bMirrorPositioned[client] = true;

        if (g_cDebug.BoolValue)
            PrintToServer("%s %s：%s=%d → (同位置)",
                          LOG_TAG, fromBatch ? "批次补位" : "镜像传送",
                          IsFakeClient(client) ? "bot" : "玩家", client);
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
    g_bMirrorPositioned[client] = true;

    if (g_cDebug.BoolValue)
        PrintToServer("%s %s：%s=%d → %s",
                      LOG_TAG, fromBatch ? "批次补位排队" : "镜像排队",
                      IsFakeClient(client) ? "bot" : "玩家", client, station);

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

/**
 * 地图的 ReleaseFromSurvivorPosition 只发给一个角色选择器命中的人。
 * 镜像/批次补位送进站位的对位玩家若不同步解除，会一直保持
 * SetPlayerPositionEntity 设置的 EnableControl(false) 锁定状态。
 *
 * 这里在 Post 中找出同角色对位伙伴；若其确实被镜像送过站位，则排队到
 * 下一帧再发 Release，避免在 detour 内再次进入同一函数造成嵌套崩溃。
 */
public MRESReturn Hook_InputReleaseFromPosPost(int pThis, DHookParam hParams)
{
    if (!IsActive() || !IsSurvivorClient(pThis))
        return MRES_Ignored;

    g_bMirrorPositioned[pThis] = false;

    if (g_bReleasingMirror)
        return MRES_Ignored;

    int mate = FindSlotMate(pThis);
    if (mate <= 0 || !IsPlayerAlive(mate) || !g_bMirrorPositioned[mate])
        return MRES_Ignored;

    QueueMirrorRelease(mate);
    return MRES_Ignored;
}

void QueueMirrorRelease(int client)
{
    for (int i = 0; i < g_iPendingReleaseCount; i++)
    {
        if (g_iPendingRelease[i] == client)
            return;
    }

    if (g_iPendingReleaseCount >= PENDING_MAX)
        return;

    g_iPendingRelease[g_iPendingReleaseCount++] = client;

    if (!g_bPendingReleaseScheduled)
    {
        g_bPendingReleaseScheduled = true;
        RequestFrame(Frame_FlushRelease);
    }

    if (g_cDebug.BoolValue)
    {
        PrintToServer("%s 镜像解除站位排队：%s=%d（对位伙伴）",
                      LOG_TAG, IsFakeClient(client) ? "bot" : "玩家", client);
    }
}

public void Frame_FlushRelease()
{
    g_bPendingReleaseScheduled = false;
    g_bReleasingMirror = true;

    for (int i = 0; i < g_iPendingReleaseCount; i++)
    {
        int client = g_iPendingRelease[i];
        g_iPendingRelease[i] = 0;

        if (!IsSurvivorClient(client) || !IsPlayerAlive(client))
            continue;

        AcceptEntityInput(client, "ReleaseFromSurvivorPosition", 0, 0);
        g_bMirrorPositioned[client] = false;

        if (g_cDebug.BoolValue)
        {
            PrintToServer("%s 镜像解除站位执行：%s=%d",
                          LOG_TAG, IsFakeClient(client) ? "bot" : "玩家", client);
        }
    }

    g_bReleasingMirror = false;
    g_iPendingReleaseCount = 0;
}

public MRESReturn Hook_InputAddOutputPost(int pThis, DHookParam hParams)
{
    if (!IsActive() || g_bMirroringAddOutput || !IsSurvivorClient(pThis))
        return MRES_Ignored;

    char value[128];
    if (!GetCameraInputString(hParams, value, sizeof(value)))
        return MRES_Ignored;

    if (strncmp(value, "origin ", 7, false) != 0)
        return MRES_Ignored;

    int mate = FindSlotMate(pThis);
    if (mate <= 0 || !IsPlayerAlive(mate))
        return MRES_Ignored;

    QueueAddOutputMirror(mate, value);
    return MRES_Ignored;
}

void QueueAddOutputMirror(int client, const char[] value)
{
    for (int i = 0; i < g_iPendingAddOutCount; i++)
    {
        if (g_iPendingAddOutClient[i] == client
            && StrEqual(g_sPendingAddOutValue[i], value, false))
        {
            return;
        }
    }

    if (g_iPendingAddOutCount >= PENDING_MAX)
        return;

    g_iPendingAddOutClient[g_iPendingAddOutCount] = client;
    strcopy(g_sPendingAddOutValue[g_iPendingAddOutCount], 128, value);
    g_iPendingAddOutCount++;

    if (!g_bPendingAddOutScheduled)
    {
        g_bPendingAddOutScheduled = true;
        RequestFrame(Frame_FlushAddOutputMirror);
    }

    if (g_cDebug.BoolValue)
    {
        PrintToServer("%s 镜像 AddOutput 排队：%s=%d → %s",
                      LOG_TAG, IsFakeClient(client) ? "bot" : "玩家", client, value);
    }
}

public void Frame_FlushAddOutputMirror()
{
    g_bPendingAddOutScheduled = false;
    g_bMirroringAddOutput = true;

    for (int i = 0; i < g_iPendingAddOutCount; i++)
    {
        int client = g_iPendingAddOutClient[i];
        g_iPendingAddOutClient[i] = 0;

        if (!IsSurvivorClient(client) || !IsPlayerAlive(client))
            continue;

        SetVariantString(g_sPendingAddOutValue[i]);
        AcceptEntityInput(client, "AddOutput", 0, 0);

        if (g_cDebug.BoolValue)
        {
            PrintToServer("%s 镜像 AddOutput 执行：%s=%d → %s",
                          LOG_TAG, IsFakeClient(client) ? "bot" : "玩家", client,
                          g_sPendingAddOutValue[i]);
        }
    }

    g_bMirroringAddOutput = false;
    g_iPendingAddOutCount = 0;
}

// ============================================================================
// 批次结束：补位本批没被传送到的生还者
// ============================================================================
public Action Timer_BatchCheck(Handle timer)
{
    // 安全兜底：若 ForceSurvivorPositions 的结束 forward 未触发，
    // 不能让 GetCharacterDisplayName 的槽位名映射长期残留到整局。
    if (g_iForcePositionsDepth > 0 && GetGameTime() > g_fForcePositionsDeadline)
    {
        g_iForcePositionsDepth = 0;
        g_fForcePositionsDeadline = 0.0;

        if (g_cDebug.BoolValue)
            PrintToServer("%s ForceSurvivorPositions 结束信号超时，已复位显示名映射", LOG_TAG);
    }

    if (!g_bBatchActive || !IsActive())
        return Plugin_Continue;

    if (GetGameTime() < g_fBatchEnd)
        return Plugin_Continue;

    // 全队补位默认关闭：很多地图的演出只应移动指定角色，把未覆盖玩家
    // 拖到最后一个站位会破坏演出（saltwell_3_d 等）。需要时用 cvar 开启。
    if (g_cBatchFill.BoolValue)
    {
        for (int i = 1; i <= MaxClients; i++)
        {
            if (!IsSurvivorClient(i) || g_bMoved[i] || !IsPlayerAlive(i))
                continue;

            FireTeleport(i, g_bHasBatchStation, g_sBatchStation, g_vBatchOrigin, true);
        }
    }

    if (g_cDebug.BoolValue)
        PrintToServer("%s 批次结束（%s，全队补位=%d）", LOG_TAG,
                      g_bHasBatchStation ? g_sBatchStation : "同位置",
                      g_cBatchFill.BoolValue ? 1 : 0);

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
//  CGlobalEntityList::FindEntityByName：反向（L4D2 地图）地图选择器映射
// ============================================================================
/**
 * 地图输出目标、point_viewcontrol_survivor Enable 参数、
 * point_viewcontrol_multiplayer 目标等解析 `!nick` 时，最终都会进入
 * CGlobalEntityList::FindEntityByName（内部对 ! 前缀走 FindEntityProcedural
 * → GetCharacterFromName → GetPlayerByCharacter）。
 *
 * 反向模式只在 L4D2 地图、请求 L4D2 角色 0..3、且该槽位 owner 不是
 * 原生 L4D2 角色（异代/自定义角色占槽）时介入，返回 owner 实体索引。
 * 纯原生 L4D2 槽位直接放行：引擎原生解析会返回同一个 owner。
 * 请求 L4D1 角色（4..7）或特殊选择器（!self/!activator/...）一律放行，
 * 因此守卫者/客串演出与普通引擎逻辑都不受影响。
 *
 * 为什么不在 GetPlayerByCharacter 做反向全局替换：
 * 引擎的补 Bot（AddSurvivorBot(8) 等）、复活、导演等功能会直接调用
 * GetPlayerByCharacter 判断某个 L4D2 角色是否已被占用；若返回 L4D1 生还者，
 * 会让引擎误以为四个 L4D2 角色都已被占，导致不补 Bot 等副作用。
 * 只拦截 FindEntityByName 中真正发生跨代映射的情况，可以覆盖地图/镜头需要，
 * 同时避免影响纯原生地图和引擎补 Bot 等逻辑。
 */
public MRESReturn Hook_FindEntityByName_Pre(DHookReturn hReturn, DHookParam hParams)
{
    if (!IsActive() || g_iMapSet != 2 || hParams == null || hReturn == null)
        return MRES_Ignored;

    if (DHookIsNullParam(hParams, 2))
        return MRES_Ignored;

    char selector[32];
    DHookGetParamString(hParams, 2, selector, sizeof(selector));
    if (selector[0] != '!')
        return MRES_Ignored;

    int requested = GetCharacterFromSelectorName(selector[1]);
    if (requested < 0 || requested > 3)
        return MRES_Ignored;    // L4D1 角色/守卫者/特殊选择器放行

    // 摄像机对位：内部 Enable / Disable 清理时，一次性把目标指向对位生还者。
    if (requested == g_iCameraOverrideRole && g_iCameraOverrideOwner > 0)
    {
        int overrideOwner = g_iCameraOverrideOwner;
        DHookSetReturn(hReturn, overrideOwner);

        if (g_cDebug.BoolValue)
        {
            PrintToServer("%s 镜头对位选择器覆盖：%s → %s=%d",
                          LOG_TAG, selector,
                          IsFakeClient(overrideOwner) ? "bot" : "玩家", overrideOwner);
        }

        return MRES_Supercede;
    }

    // 守卫者占用了该 L4D2 角色时不介入（保护 team 4）
    if (FindGuardianByCharacter(requested) > 0)
        return MRES_Ignored;

    RebuildRoleAssignments(false);
    int owner = g_iRoleOwner[requested];
    if (owner <= 0 || !IsSurvivorClient(owner))
        return MRES_Ignored;

    int ownerChar = GetEntProp(owner, Prop_Send, "m_survivorCharacter");

    // ★ 纯原生 L4D2 槽位（8角色同场时原生角色优先占槽、或纯二代队）：
    //   引擎原生 FindEntityByName 返回的就是同一个 owner，插件完全不需要介入。
    //   直接放行，既不打印日志，也不做任何熔断/记录；避免 saltwell_3_d 这类
    //   纯二代地图正常输出被插件重复解析或误熔断。
    if (ownerChar == requested)
        return MRES_Ignored;

    // 只有槽位由异代/自定义角色占用时，才真正需要把选择器映射过去。
    // 高频保护仍按帧/同帧16次检测（正常地图一次输出可能多次解析选择器）。
    int tick = GetGameTickCount();

    if (tick < g_iBurstMuteUntilTick)
    {
        DHookSetReturn(hReturn, -1);
        return MRES_Supercede;
    }

    if (requested == g_iBurstChar)
    {
        if (tick == g_iBurstLastTick)
        {
            g_iBurstSameTick++;
        }
        else
        {
            if (tick == g_iBurstLastTick + 1)
                g_iBurstFrames++;
            else
                g_iBurstFrames = 1;

            g_iBurstLastTick = tick;
            g_iBurstSameTick = 1;
        }
    }
    else
    {
        g_iBurstChar = requested;
        g_iBurstLastTick = tick;
        g_iBurstFrames = 1;
        g_iBurstSameTick = 1;
    }

    bool frameLoop = (g_iBurstFrames >= SELECTOR_BURST_FRAMES);
    bool sameTickLoop = (g_iBurstSameTick >= SELECTOR_BURST_SAME_TICK);
    if (frameLoop || sameTickLoop)
    {
        if (frameLoop)
        {
            g_iBurstMuteUntilTick = tick + SELECTOR_BURST_MUTE_TICKS;
            PrintToServer("%s 检测到选择器 %s 连续 %d 帧重复解析（同帧 %d 次，tick=%d），已临时截断为空 %d tick 以防死循环",
                          LOG_TAG, selector, g_iBurstFrames, g_iBurstSameTick,
                          tick, SELECTOR_BURST_MUTE_TICKS);
        }
        else
        {
            // 只截断当前帧剩余调用，下一帧立刻恢复。避免像 saltwell_3_d 那样：
            // 触发体积重入导致同帧重复解析，若静默60 tick 会把稍后正常的
            // 31.5s/下一阶段传送也一并吞掉，造成彩蛋演出无法推进。
            g_iBurstMuteUntilTick = tick + 1;
            PrintToServer("%s 检测到选择器 %s 同帧重复解析 %d 次（tick=%d），仅在本帧内临时截断（下一帧恢复）",
                          LOG_TAG, selector, g_iBurstSameTick, tick);
        }

        g_iBurstChar = -1;
        g_iBurstFrames = 0;
        g_iBurstSameTick = 0;
        g_iBurstLastTick = 0;

        DHookSetReturn(hReturn, -1);
        return MRES_Supercede;
    }

    // Functions 配置的 return 类型是 cbaseentity：返回实体索引。
    DHookSetReturn(hReturn, owner);
    g_fRoleSelectorTime[owner] = GetGameTime();

    if (g_cDebug.BoolValue)
    {
        PrintToServer("%s 反向 FindEntityByName：%s → %s=%d (char=%d, role=%d)",
                      LOG_TAG, selector,
                      IsFakeClient(owner) ? "bot" : "玩家", owner,
                      ownerChar, requested);
    }

    return MRES_Supercede;
}

// ============================================================================
//  CSceneEntity::FindNamedEntity：场景演员别名回退槽位生还者
// ============================================================================
/**
 * CSceneEntity 解析场景演员时，遇到 "Coach"/"Mechanic"/"Producer"/"Gambler"
 * 等别名会直接调用 GetPlayerByCharacter；反向地图若场上只有 L4D1 生还者，
 * 原生找不到 L4D2 角色，场景会报 unable to find actor named。
 *
 * 这里仅在以下条件同时满足时回退：
 *   · 当前是 L4D2 地图且插件启用；
 *   · 场上不存在该角色的原生存活者（任意阵营，与原生 GetPlayerByCharacter 一致）；
 *   · 槽位角色映射到存活的 team 2 生还者。
 * 有原生 L4D2 角色时完全交给原生，保持 8 角色同场时的原生行为。
 */
int GetL4D2RoleFromSceneActorName(const char[] name)
{
    if (StrEqual(name, "Nick", false) || StrEqual(name, "Gambler", false))
        return 0;
    if (StrEqual(name, "Rochelle", false) || StrEqual(name, "Producer", false))
        return 1;
    if (StrEqual(name, "Coach", false))
        return 2;
    if (StrEqual(name, "Ellis", false) || StrEqual(name, "Mechanic", false))
        return 3;

    return -1;
}

public MRESReturn Hook_CSceneFindNamedEntity_Pre(DHookReturn hReturn, DHookParam hParams)
{
    if (!IsActive() || g_iMapSet != 2 || hParams == null || hReturn == null)
        return MRES_Ignored;

    if (DHookIsNullParam(hParams, 1))
        return MRES_Ignored;

    char name[64];
    DHookGetParamString(hParams, 1, name, sizeof(name));

    int role = GetL4D2RoleFromSceneActorName(name);
    if (role < 0)
        return MRES_Ignored;

    // 场上有原生 L4D2 角色时，让原生 GetPlayerByCharacter 处理。
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || !IsPlayerAlive(i))
            continue;

        if (HasEntProp(i, Prop_Send, "m_survivorCharacter")
            && GetEntProp(i, Prop_Send, "m_survivorCharacter") == role)
        {
            return MRES_Ignored;
        }
    }

    RebuildRoleAssignments(false);
    int owner = g_iRoleOwner[role];

    if (owner > 0 && IsSurvivorClient(owner) && IsPlayerAlive(owner))
    {
        DHookSetReturn(hReturn, owner);

        if (g_cDebug.BoolValue)
        {
            PrintToServer("%s CScene 演员 %s 无原生 L4D2 角色，回退槽位角色 → %s=%d (char=%d, role=%d)",
                          LOG_TAG, name,
                          IsFakeClient(owner) ? "bot" : "玩家", owner,
                          GetEntProp(owner, Prop_Send, "m_survivorCharacter"), role);
        }

        return MRES_Supercede;
    }

    return MRES_Ignored;
}

// ============================================================================
//  InputCancelCurrentScene：非原生角色槽位保护
// ============================================================================
/**
 * 地图可能用 !coach 之类选择器发 CancelCurrentScene 清理 L4D2 角色场景。
 * 反向槽位映射可能把 !coach 指到 L4D1/自定义生还者；该输入内部会触发
 * "SceneCancelled" 语音/响应链，目标角色不匹配时可能引发响应反复解析
 * 同一个 !coach 选择器（表现为服务器 CPU 卡死）。
 *
 * 原生 L4D2 角色槽位（char == role）放行，保持地图原意；
 * 非原生槽位（L4D1/自定义角色占槽）直接跳过，等价于原生条件下找不到该角色。
 */
public MRESReturn Hook_InputCancelCurrentScene_Pre(int pThis, DHookParam hParams)
{
    if (!IsActive() || g_iMapSet != 2 || !IsSurvivorClient(pThis))
        return MRES_Ignored;

    // 电梯 !coach 循环等场景：地图/响应链会在同一帧对同一目标反复发
    // CancelCurrentScene。原来靠 FindEntityByName 同帧16次熔断，但正常实体
    // 输出本身也可能多次解析选择器（saltwell 等图会误伤），所以把快速抑制
    // 放到 CancelCurrentScene 输入层：同帧第4次起直接跳过原输入并静默60 tick。
    int tick = GetGameTickCount();
    if (g_iCancelMuteTarget == pThis && tick < g_iCancelMuteUntilTick)
        return MRES_Supercede;

    if (g_iCancelBurstTarget == pThis && g_iCancelBurstTick == tick)
    {
        g_iCancelBurstCount++;
    }
    else
    {
        g_iCancelBurstTarget = pThis;
        g_iCancelBurstTick = tick;
        g_iCancelBurstCount = 1;
    }

    if (g_iCancelBurstCount >= CANCEL_BURST_SAME_TICK)
    {
        g_iCancelMuteTarget = pThis;
        g_iCancelMuteUntilTick = tick + CANCEL_BURST_MUTE_TICKS;
        PrintToServer("%s 检测到 %s=%d 同帧 CancelCurrentScene 重复 %d 次（tick=%d），已快速抑制 %d tick",
                      LOG_TAG, IsFakeClient(pThis) ? "bot" : "玩家", pThis,
                      g_iCancelBurstCount, tick, CANCEL_BURST_MUTE_TICKS);
        return MRES_Supercede;
    }

    int charType = GetEntProp(pThis, Prop_Send, "m_survivorCharacter");
    int role = g_iClientRole[pThis];

    if (role >= 0 && role <= 3 && charType != role)
    {
        // 原始 InputCancelCurrentScene 会先对玩家的 m_hViewEntity 发 "Cancel"，
        // 再播放 SceneCancelled 语音/响应。这里只补做前者、跳过后者：
        // 既不触发响应自循环，也让地图/脚本的“取消当前视图/场景”条件得到满足，
        // 避免它们因为目标仍在场而反复重发 !coach CancelCurrentScene。
        int viewEnt = -1;
        if (HasEntProp(pThis, Prop_Send, "m_hViewEntity"))
            viewEnt = GetEntPropEnt(pThis, Prop_Send, "m_hViewEntity");

        if (viewEnt > 0 && IsValidEntity(viewEnt))
            AcceptEntityInput(viewEnt, "Cancel");

        if (g_cDebug.BoolValue)
        {
            char viewClass[64];
            viewClass[0] = '\0';
            if (viewEnt > 0 && IsValidEntity(viewEnt))
                GetEntityClassname(viewEnt, viewClass, sizeof(viewClass));

            PrintToServer("%s 跳过非原生槽位的 CancelCurrentScene：%s=%d (char=%d, role=%d, 已取消视图=%d/%s)",
                          LOG_TAG, IsFakeClient(pThis) ? "bot" : "玩家", pThis,
                          charType, role, viewEnt, viewClass);
        }
        return MRES_Supercede;
    }

    if (g_cDebug.BoolValue)
    {
        PrintToServer("%s CancelCurrentScene：%s=%d (char=%d, role=%d) 原生槽位放行",
                      LOG_TAG, IsFakeClient(pThis) ? "bot" : "玩家", pThis,
                      charType, role);
    }

    return MRES_Ignored;
}

// ============================================================================
//  GetPlayerByCharacter：正向（L4D1 地图）角色选择器 → L4D2 生还者
// ============================================================================
/**
 * 正向（仅在 L4D1 地图）：请求 L4D1 角色 4..7 时，优先返回队伍里真正扮演
 * 该 L4D1 角色的生还者；若不存在，则返回对位 L4D2 角色（正确对位：
 * Bill4→Nick0、Zoey5→Rochelle1、Francis6→Ellis3、Louis7→Coach2）。
 *
 * 反向（L4D2 地图）不在此处改动 GetPlayerByCharacter，改由
 * FindEntityByName 与 GetCharacterDisplayName 处理。
 *
 * 始终用 DHookSetReturn 返回精确实体地址，而不是只改参数，防止同一个
 * 角色在队伍与守卫者中各有一个时被原生搜索返回错误阵营。
 */
public MRESReturn Hook_GetPlayerByCharacter_Pre(DHookReturn hReturn, DHookParam hParams)
{
    if (!IsActive() || g_iMapSet != 1 || hParams == null || hReturn == null)
        return MRES_Ignored;

    int requested = DHookGetParam(hParams, 1);
    if (!IsMapGenerationCharacter(requested))
        return MRES_Ignored;

    // 守卫者占用该角色时不介入，保持客串/守卫者行为
    if (FindGuardianByCharacter(requested) > 0)
        return MRES_Ignored;

    bool mappedCounterpart = false;
    int target = FindTeam2ByCharacter(requested, true);
    if (target == 0)
    {
        // 队伍里只有该角色的死者时，交回引擎（原生会跳过死亡角色）
        if (FindTeam2ByCharacter(requested, false) > 0)
            return MRES_Ignored;

        int counterpart = GetCounterpartCharacter(requested);
        if (counterpart >= 0)
        {
            target = FindTeam2ByCharacter(counterpart, true);
            mappedCounterpart = (target > 0);
        }
    }

    if (target > 0 && IsSurvivorClient(target))
    {
        DHookSetReturn(hReturn, GetEntityAddress(target));

        // 只有真正发生“一代角色缺失 → 映射到二代对位”时才打印；
        // 原生一代角色存在时的周期性查询不再刷日志（仍会正常返回）。
        if (g_cDebug.BoolValue && mappedCounterpart)
        {
            PrintToServer("%s 正向 GetPlayerByCharacter（对位回退）：%s(%d) → %s=%d",
                          LOG_TAG, g_sCharacterNames[requested], requested,
                          IsFakeClient(target) ? "bot" : "玩家", target);
        }

        return MRES_Supercede;
    }

    return MRES_Ignored;
}

// ============================================================================
//  GetCharacterDisplayName：ForceSurvivorPositions 期间映射站位角色名
// ============================================================================
public void L4D_OnForceSurvivorPositions_Pre()
{
    if (!IsActive())
        return;

    // 必须在本轮匹配开始前确定所有 team 2 生还者的地图角色槽位；
    // L4D1 图用于让 L4D2 生还者匹配 L4D1 命名站位，L4D2 图用于反向匹配。
    // team 4 守卫者不进入该表，其 GetCharacterDisplayName 走原生值。
    RebuildRoleAssignments(true);
    g_iForcePositionsDepth++;
    g_fForcePositionsDeadline = GetGameTime() + 1.0;
}

public void L4D_OnForceSurvivorPositions()
{
    if (g_iForcePositionsDepth > 0)
        g_iForcePositionsDepth--;
    g_fForcePositionsDeadline = 0.0;
}

/**
 * 仅在地图调用 ForceSurvivorPositions 期间、且对象是 team 2 存活生还者时，
 * 把其显示名改成所占用槽位的地图角色名（两个方向都可用）。
 *
 * 引擎 CDirector::OnForceSurvivorPositions 会用 GetCharacterDisplayName()
 * 与 info_survivor_position 的 SurvivorName 做 _V_stricmp；因此异代生还者
 * 也能匹配地图命名的站位，并完整获得引擎的摆设/锁定/Intro 序列处理。
 * 采用 Pre + MRES_Supercede 直接返回槽位角色名，无需先执行原生取名。
 */
public MRESReturn Hook_GetCharacterDisplayName_Pre(int pThis, DHookReturn hReturn)
{
    if (!IsActive() || g_iForcePositionsDepth <= 0 || hReturn == null)
        return MRES_Ignored;

    if (pThis < 1 || pThis > MaxClients
        || !IsSurvivorClient(pThis) || !IsPlayerAlive(pThis))
    {
        return MRES_Ignored;    // 守卫者（team 4）与其他阵营完全不改
    }

    int role = g_iClientRole[pThis];
    bool isMirror = false;

    if (role < 0 || role >= MAX_SURV_CHAR)
    {
        // 未占槽/超出8人的对位者借用主槽的 SurvivorName 站位，避免引擎把
        // 未匹配者按顺序塞进“无 SurvivorName”的备用站位（saltwell_3_d 的
        // 彩蛋传送位置就是这类备用站位）。
        if (!g_cBorrowPositions.BoolValue || !g_cDualTargets.BoolValue)
            return MRES_Ignored;

        role = g_iMirrorRole[pThis];
        if (role < 0 || role >= MAX_SURV_CHAR)
            return MRES_Ignored;

        isMirror = true;
    }

    char name[32];
    strcopy(name, sizeof(name), g_sCharacterNames[role]);
    DHookSetReturnString(hReturn, name);

    if (g_cDebug.BoolValue)
    {
        PrintToServer("%s ForceSurvivorPositions 显示名映射%s：%s=%d → %s（地图世代=%s）",
                      LOG_TAG, isMirror ? "（对位）" : "",
                      IsFakeClient(pThis) ? "bot" : "玩家", pThis, name,
                      g_iMapSet == 1 ? "L4D1" : "L4D2");
    }

    return MRES_Supercede;
}
