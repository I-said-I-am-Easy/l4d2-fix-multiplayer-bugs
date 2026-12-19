/**
 * ============================================================================
 *  [L4D2] 一代与二代的角色槽位镜像处理
 * ============================================================================
 *
 * 作者      ：DeepSeek | Easy
 * 版本      ：1.2.18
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
 *  角色枚举与正确的**镜像对位**（与 Windows 2243/2155 引擎内部映射及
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
 *         · 镜头：不克隆实体，分“开场同角色共用相机”和“非开场反向 !role
 *           相机”两类，分别见下方两条说明。中途被闲置接管/重设视角时，拦截
 *           CBasePlayer::SetViewEntity 把目标改回相机（含 SetViewEntity(NULL)
 *           的空参数处理）。每次 Enable 动态查当前队伍，中途新增生还者也能生效。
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
 *         · 开场站位被同角色多人共用时（1.2.11+，L4D1/L4D2 均适用）：引擎
 *           CSurvivorPosition::InputSetViewControl 只对站位最后记录的
 *           m_hPlayer 启用 point_viewcontrol_survivor；其余同角色生还者
 *           （常见是玩家自己）拿不到开场相机，表现为视角固定、演出消失。
 *           本插件在 ForceSurvivorPositions 后的镜头绑定窗口内，以
 *           m_positionEntity（info_survivor_position）而不是易过期的角色数组
 *           作为“同一站位/同一相机”分组依据；相机目标优先选同站位的人类
 *           玩家，再用真实 CSurvivorCamera::Enable 把同站位其他生还者送入相机。
 *           L4D2 玩家闲置/接管时，引擎 SurvivorReplacement::Restore 会对同一台
 *           相机先 Disable 旧目标再 Enable 新目标，并交接 m_hViewEntity 和
 *           m_positionEntity；这属于交接而不是相机结束：Disable 时立即锁住旧
 *           目标的控制权，Enable 时保留相机站位角色、切换目标并在下一帧按
 *           m_positionEntity 重算额外观看者。
 *           真正结束由 L4D_OnFinishIntro / L4D_OnReleaseSurvivorPositions
 *           以及开场结束后的 CSurvivorCamera::Disable 判定；结束时扫描所有仍
 *           在看该相机的客户端（不只槽位记录的人）逐个恢复并解除控制锁，避免
 *           玩家被卡在相机里。所有控制锁按相机记录并在结束时统一释放。
 *           该补绑由 dual_targets + borrow_positions 控制，不受 camera 开关影响。
 *         · 非开场的反向 !role 相机（例如第三方图坦克演出）：
 *           CSurvivorCamera 只有一个主人 m_hPlayer/m_hTargetEnt，其他观看者只是
 *           各客户端自己的 m_hViewEntity。插件维护“主人/客人”会话：主人取地图
 *           角色方当前存活生还者，客人取对位方；客人闲置/接管不抢主人，主人
 *           闲置/接管按当前队伍解析新主人。相机 Disable 后一帧无 Enable 才按
 *           真正结束清理全部观看者；主人断开/被踢时把客人提升为新主人继续
 *           播放（无客人则安全关闭相机），避免 m_hTargetEnt 失效；相机实体被
 *           Kill/销毁由 OnEntityDestroyed 立刻释放所有观看者。该会话由
 *           dual_targets + camera 控制。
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
 *  l4d2_slotmirror_camera 0/1 反向多角色时镜头对位观看/闲置接管保持/结束恢复（默认 1；0 关闭反向相机逻辑；开场站位同角色共用的相机补绑不受此开关影响）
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
 *  Windows 签名兼容 2243 / 2155 server.dll；Linux 使用 mangled symbol。
 *  除 ShowViewModel 外，其余 14 个符号均提供 Windows 签名；Windows 的
 *  ShowViewModel 由源码按 2243/2155 视图模型对象布局回退恢复（两版均已内联）。
 *  地图世代优先由本插件自己的 SDKCall 读取，不调用 Left4DHooks 的
 *  L4D2_GetSurvivorSetMap；Left4DHooks 仍用于 L4D_OnForceSurvivorPositions forward。
 * ============================================================================
 */

#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <dhooks>
#include <sdktools>
#include <sdkhooks>
#include <entity>
#include <left4dhooks>

#define PLUGIN_VERSION  "1.2.18"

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
#define INTRO_CAMERA_SLOTS       16   // 开场 ForceSurvivorPositions 相机配对槽位
#define INTRO_CAMERA_MAX_EXTRAS  16   // 每个开场相机最多补几个同角色对位观看者
#define INTRO_CAM_DUMMY_TARGET   "__slotmirror_intro_view__"  // 找不到实体，InputEnable 会回落到 activator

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

// 相机额外观看者与反向相机主人/客人会话：
//   g_iCameraForExtra[client] = 该客户端当前正在观看的相机实体（开场同角色客人
//                               或反向相机的对位客人）
// 通过真实 CSurvivorCamera::Enable 让观看者进入相机状态（m_hViewEntity 等）；
// 结束/断开清理时用引擎 CBasePlayer 路径恢复视角、控制、视图模型，不依赖
// 相机实体之后是否仍存在。反向相机的完整主人/客人状态见下方 g_iRevCam*。
int    g_iCameraForExtra[MAXPLAYERS + 1]; // 对位玩家 → 其正在观看的相机实体
int    g_iCameraPendingRole[CAMERA_MIRROR_MAX];  // 待下一帧补真实相机状态的对位角色，-1 无
int    g_iCameraOverrideRole = -1;        // 一次性 FindEntityByName 覆盖，用于内部 Enable
int    g_iCameraOverrideOwner;
bool   g_bCameraEnableGuard;              // 本插件正在内部发 Enable/Disable（避免重入配对）
bool   g_bCameraCleanup;                  // 清理期间跳过 SetViewEntity 重定向，避免被改回相机
bool   g_bCameraPendingScheduled;

// 通用（非开场）反向 !role 相机会话：
//   g_iRevCamOwner  = 地图选择器对应的“主人”（原生角色方；主人消失时可提升客人）
//   g_iRevCamGuest  = 通过本插件补进同一相机的“客人”（对位角色方）
// 引擎的 m_hPlayer 只认一个主人；客人只是客户端自己的 m_hViewEntity。
int    g_iRevCamRole[CAMERA_MIRROR_MAX];
int    g_iRevCamOwner[CAMERA_MIRROR_MAX];
int    g_iRevCamGuest[CAMERA_MIRROR_MAX];
bool   g_bRevCamPendingCleanup[CAMERA_MIRROR_MAX];
bool   g_bRevCamPromoted[CAMERA_MIRROR_MAX]; // 原主人消失后由客人接管相机
bool   g_bRevCamCleanupScheduled;

// 开场站位镜像借用后，多个同角色生还者会共用同一个 info_survivor_position。
// 引擎的 CSurvivorPosition::InputSetViewControl 只对站位最后记录的 m_hPlayer
// 发相机 Enable；被覆盖掉的其他同角色生还者（常见是玩家自己）不会进入
// point_viewcontrol_survivor，开场动画就只剩固定视角。
// 这里记录每个开场相机：原 m_hPlayer + 同站位的其他同角色生还者，
// 下一帧把他们也送进同一相机，最后再把相机目标恢复为原 m_hPlayer。
int    g_iIntroCamEntity[INTRO_CAMERA_SLOTS];
int    g_iIntroKnownCam[INTRO_CAMERA_SLOTS]; // 本场开场出现过的相机，结束兜底只清理这些
int    g_iIntroKnownCamCount;
int    g_iIntroCamOriginal[INTRO_CAMERA_SLOTS];
int    g_iIntroCamRole[INTRO_CAMERA_SLOTS];
int    g_iIntroCamPosition[INTRO_CAMERA_SLOTS]; // info_survivor_position 实体（同站位分组依据）
int    g_iIntroCamExtras[INTRO_CAMERA_SLOTS][INTRO_CAMERA_MAX_EXTRAS];
int    g_iIntroCamExtraCount[INTRO_CAMERA_SLOTS];
bool   g_bIntroCamPending[INTRO_CAMERA_SLOTS];
bool   g_bIntroCamPendingCleanup[INTRO_CAMERA_SLOTS]; // Disable 后等待一帧确认是否只是玩家/Bot 接管交接
bool   g_bIntroCamScheduled;
bool   g_bIntroCamCleanupScheduled;
bool   g_bIntroActive;                 // ForceSurvivorPositions 后、FinishIntro/Release 前
bool   g_bIntroFinishFallbackScheduled;
int    g_iIntroEndSeq;                 // 开场结束兜底定时器的代次，防止跨地图误清理
int    g_iIntroLockCamera[MAXPLAYERS + 1]; // 本插件为开场保护锁住控制权的相机（0=未锁）
float  g_fIntroCameraWindow;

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
                                  "=== 镜头/站位对位总开关（开场同角色共用相机补绑 + 反向相机/站位；0：关闭 | 1：开启） === ",
                                  FCVAR_NOTIFY, true, 0.0, true, 1.0);

    g_cBorrowPositions = CreateConVar("l4d2_slotmirror_borrow_positions", "1",
                                      "=== 未占槽/超出8人的对位者在 ForceSurvivorPositions 时借用主槽 SurvivorName 站位，并启用开场同角色共用相机补绑（0：关闭 | 1：开启，默认） === ",
                                      FCVAR_NOTIFY, true, 0.0, true, 1.0);

    g_cBatchFill = CreateConVar("l4d2_slotmirror_batch_fill", "0",
                                "=== 传送批次结束后把未被地图命中且未被镜像覆盖的生还者补传到批次最后一个站位（0：关闭，避免拖动整队 | 1：开启（非必要情况，不建议开）） === ",
                                FCVAR_NOTIFY, true, 0.0, true, 1.0);

    g_cCamera = CreateConVar("l4d2_slotmirror_camera", "1",
                             "=== 反向多角色时相机对位观看/闲置接管保持/结束恢复（0：关闭反向相机逻辑；开场同角色站位共用仍会补绑 | 1：开启，默认） === ",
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
    // ShowViewModel 在 Windows 2243/2155 均被内联，不在这里准备，改用对象虚函数回退。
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

    // ★ 相机相关钩子：InputEnable 负责开场同角色共用相机补绑与反向 !role
    //   相机的主人/客人交接；Disable 挂起一帧区分交接和真结束；SetViewEntity
    //   保持客人视角不被闲置/换人清掉。所有补绑都通过真实
    //   CSurvivorCamera::Enable 完成，不克隆相机实体。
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
    // 插件被卸载/重载时释放相机观看者与开场控制锁，避免玩家停在相机/无法行动。
    if (g_bActiveMap)
    {
        CleanupAllIntroCamerasAndUnlock();
        for (int camera = 1; camera < CAMERA_MIRROR_MAX; camera++)
        {
            if (g_iRevCamRole[camera] >= 0 || g_bRevCamPendingCleanup[camera])
                CleanupReverseCameraViewers(camera);
        }
    }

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

void DetachClientForDisconnect(int client)
{
    if (client < 1 || client > MaxClients)
        return;
    if (IsClientInGame(client))
    {
        g_bCameraCleanup = true;
        ForceResetPlayerCameraView(client);
        g_bCameraCleanup = false;
    }
    g_iCameraForExtra[client] = 0;
    g_iIntroLockCamera[client] = 0;
}

public void OnClientDisconnect(int client)
{
    if (client < 1 || client > MaxClients)
        return;

    if (!g_bActiveMap)
    {
        g_iCameraForExtra[client] = 0;
        g_iIntroLockCamera[client] = 0;
        return;
    }

    bool introBindEnabled = IsIntroCameraBindEnabled();
    bool reverseCamEnabled = IsReverseCameraEnabled();

    // 开场相机
    for (int slot = 0; slot < INTRO_CAMERA_SLOTS; slot++)
    {
        int camera = g_iIntroCamEntity[slot];
        if (camera <= 0)
            continue;

        int owner = g_iIntroCamOriginal[slot];
        bool isExtra = false;
        int extraCount = g_iIntroCamExtraCount[slot];
        for (int i = 0; i < extraCount; i++)
        {
            if (g_iIntroCamExtras[slot][i] == client)
            {
                isExtra = true;
                break;
            }
        }

        if (owner == client)
        {
            if (!introBindEnabled || !g_bIntroActive || g_bIntroCamPendingCleanup[slot])
            {
                EndIntroCameraSafely(slot);
                if (g_cDebug.BoolValue)
                    PrintToServer("%s 开场相机功能已关闭/已结束，主人断开：camera=%d 已安全结束",
                                  LOG_TAG, camera);
                continue;
            }

            int newOwner = FindPromotableIntroExtra(slot, client);
            if (newOwner > 0 && PromoteIntroCameraOwner(slot, newOwner))
            {
                if (g_cDebug.BoolValue)
                    PrintToServer("%s 开场相机主人断开：camera=%d 提升客人 %s=%d 为新主人",
                                  LOG_TAG, camera,
                                  IsFakeClient(newOwner) ? "bot" : "玩家", newOwner);
            }
            else
            {
                EndIntroCameraSafely(slot);
                if (g_cDebug.BoolValue)
                    PrintToServer("%s 开场相机主人断开且无客人：camera=%d 已安全结束",
                                  LOG_TAG, camera);
            }
        }
        else if (isExtra)
        {
            DetachClientForDisconnect(client);
            for (int i = 0; i < extraCount; i++)
            {
                if (g_iIntroCamExtras[slot][i] == client)
                    g_iIntroCamExtras[slot][i] = 0;
            }
            // 主人保留；下一帧按站位重新收集（可把接手 Bot 重新作为客人）。
            if (introBindEnabled && g_bIntroActive && !g_bIntroCamPendingCleanup[slot])
            {
                g_bIntroCamPending[slot] = true;
                if (!g_bIntroCamScheduled)
                {
                    g_bIntroCamScheduled = true;
                    RequestFrame(Frame_ApplyIntroCameraMirror);
                }
            }
        }
    }

    // 反向 !role 相机会话
    for (int camera = 1; camera < CAMERA_MIRROR_MAX; camera++)
    {
        int role = g_iRevCamRole[camera];
        if (role < 0)
            continue;

        int owner = g_iRevCamOwner[camera];
        int guest = g_iRevCamGuest[camera];
        if (owner == client)
        {
            if (reverseCamEnabled && !g_bRevCamPendingCleanup[camera]
                && IsAliveSurvivorClient(guest) && guest != client
                && PromoteReverseCameraOwner(camera, guest))
            {
                if (g_cDebug.BoolValue)
                    PrintToServer("%s 相机主人断开：camera=%d role=%d 提升客人 %s=%d 为新主人",
                                  LOG_TAG, camera, role,
                                  IsFakeClient(guest) ? "bot" : "玩家", guest);
            }
            else
            {
                EndReverseCameraSafely(camera);
                if (g_cDebug.BoolValue)
                    PrintToServer("%s 相机主人断开且无法继续（无客人/反向相机已关闭）：camera=%d role=%d 已安全结束",
                                  LOG_TAG, camera, role);
            }
        }
        else if (guest == client)
        {
            DetachClientForDisconnect(client);
            if (g_iRevCamGuest[camera] == client)
                g_iRevCamGuest[camera] = 0;
            if (g_iCameraForExtra[client] == camera)
                g_iCameraForExtra[client] = 0;

            // 主人保留；相机仍在播放时下一帧重新解析，把接手 Bot 重新作为客人。
            if (reverseCamEnabled && !g_bRevCamPendingCleanup[camera])
            {
                g_iCameraPendingRole[camera] = role;
                if (!g_bCameraPendingScheduled)
                {
                    g_bCameraPendingScheduled = true;
                    RequestFrame(Frame_ApplyCameraMirror);
                }
            }
        }
    }

    g_iCameraForExtra[client] = 0;
    g_iIntroLockCamera[client] = 0;
}

/**
 * 精确的“相机实体已失效”信号：相机被 Kill/删除时，引擎不会自动清理客人，
 * 必须立刻把所有观看者拉出相机并清空会话；同时也作为主人实体被移除时的
 * 最后兜底（正常应先走 OnClientDisconnect，把相机主人切换/安全结束）。
 */
public void OnEntityDestroyed(int entity)
{
    if (!g_bActiveMap || entity <= 0)
        return;

    int slot = FindIntroCamSlot(entity);
    if (slot >= 0)
    {
        CleanupIntroCameraViewers(entity, true);
        if (g_cDebug.BoolValue)
            PrintToServer("%s 开场相机实体已销毁：camera=%d，已恢复所有观看者", LOG_TAG, entity);
        return;
    }

    if (entity < CAMERA_MIRROR_MAX && g_iRevCamRole[entity] >= 0)
    {
        CleanupReverseCameraViewers(entity);
        if (g_cDebug.BoolValue)
            PrintToServer("%s 相机实体已销毁：camera=%d，已恢复主人/客人", LOG_TAG, entity);
        return;
    }

    if (entity > MaxClients)
        return;

    int client = entity;
    bool introBindEnabled = IsIntroCameraBindEnabled();
    bool reverseCamEnabled = IsReverseCameraEnabled();

    // 玩家实体被移除但没走/没赶在 OnClientDisconnect 前处理：兜底提升客人或结束相机。
    for (int i = 0; i < INTRO_CAMERA_SLOTS; i++)
    {
        int camera = g_iIntroCamEntity[i];
        if (camera <= 0 || g_iIntroCamOriginal[i] != client)
            continue;
        int newOwner = FindPromotableIntroExtra(i, client);
        if (introBindEnabled && g_bIntroActive && !g_bIntroCamPendingCleanup[i]
            && newOwner > 0 && PromoteIntroCameraOwner(i, newOwner))
        {
            if (g_cDebug.BoolValue)
                PrintToServer("%s 相机主人实体销毁：camera=%d 提升客人 %s=%d",
                              LOG_TAG, camera,
                              IsFakeClient(newOwner) ? "bot" : "玩家", newOwner);
        }
        else
        {
            EndIntroCameraSafely(i);
            if (g_cDebug.BoolValue)
                PrintToServer("%s 相机主人实体销毁且无法继续（无客人/开场相机功能已关闭）：camera=%d 已安全结束",
                              LOG_TAG, camera);
        }
    }

    for (int camera = 1; camera < CAMERA_MIRROR_MAX; camera++)
    {
        if (g_iRevCamRole[camera] < 0 || g_iRevCamOwner[camera] != client)
            continue;
        int guest = g_iRevCamGuest[camera];
        if (reverseCamEnabled && !g_bRevCamPendingCleanup[camera]
            && IsAliveSurvivorClient(guest) && guest != client
            && PromoteReverseCameraOwner(camera, guest))
        {
            if (g_cDebug.BoolValue)
                PrintToServer("%s 相机主人实体销毁：camera=%d role=%d 提升客人 %s=%d",
                              LOG_TAG, camera, g_iRevCamRole[camera],
                              IsFakeClient(guest) ? "bot" : "玩家", guest);
        }
        else
        {
            EndReverseCameraSafely(camera);
            if (g_cDebug.BoolValue)
                PrintToServer("%s 相机主人实体销毁且无法继续（无客人/反向相机已关闭）：camera=%d role=%d 已安全结束",
                              LOG_TAG, camera, g_iRevCamRole[camera]);
        }
    }
}

void ResetRuntimeState()
{
    ResetBatch();

    g_bActiveMap = false;
    g_iMapSet = 0;
    g_iSetRetries = 0;
    g_iForcePositionsDepth = 0;
    g_fForcePositionsDeadline = 0.0;
    g_fIntroCameraWindow = 0.0;
    ClearRoleAssignments();
    for (int i = 0; i < CAMERA_MIRROR_MAX; i++)
    {
        g_iCameraPendingRole[i] = -1;
        g_iRevCamRole[i] = -1;
        g_iRevCamOwner[i] = 0;
        g_iRevCamGuest[i] = 0;
        g_bRevCamPendingCleanup[i] = false;
        g_bRevCamPromoted[i] = false;
    }
    g_iCameraOverrideRole = -1;
    g_iCameraOverrideOwner = 0;
    g_bCameraEnableGuard = false;
    g_bCameraCleanup = false;
    g_bCameraPendingScheduled = false;
    g_bRevCamCleanupScheduled = false;
    g_bIntroCamScheduled = false;
    g_bIntroCamCleanupScheduled = false;
    g_bIntroActive = false;
    g_bIntroFinishFallbackScheduled = false;
    g_iIntroEndSeq++;
    g_iIntroKnownCamCount = 0;
    for (int i = 0; i < INTRO_CAMERA_SLOTS; i++)
    {
        g_iIntroCamEntity[i] = 0;
        g_iIntroKnownCam[i] = 0;
        g_iIntroCamOriginal[i] = 0;
        g_iIntroCamRole[i] = -1;
        g_iIntroCamPosition[i] = -1;
        g_iIntroCamExtraCount[i] = 0;
        g_bIntroCamPending[i] = false;
        g_bIntroCamPendingCleanup[i] = false;
        for (int j = 0; j < INTRO_CAMERA_MAX_EXTRAS; j++)
            g_iIntroCamExtras[i][j] = 0;
    }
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
        g_iIntroLockCamera[i] = 0;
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

bool IsAliveSurvivorClient(int client)
{
    return (client >= 1 && client <= MaxClients
        && IsClientInGame(client) && GetClientTeam(client) == TEAM_SURVIVOR
        && IsPlayerAlive(client));
}

int GetSurvivorCharacterId(int client)
{
    if (client < 1 || client > MaxClients || !IsClientInGame(client))
        return -1;
    if (!HasEntProp(client, Prop_Send, "m_survivorCharacter"))
        return -1;
    return GetEntProp(client, Prop_Send, "m_survivorCharacter");
}

void ResetReverseCameraSession(int camera)
{
    if (camera < 1 || camera >= CAMERA_MIRROR_MAX)
        return;

    int oldGuest = g_iRevCamGuest[camera];
    if (oldGuest > 0 && oldGuest <= MaxClients && g_iCameraForExtra[oldGuest] == camera)
        g_iCameraForExtra[oldGuest] = 0;

    g_iCameraPendingRole[camera] = -1;
    g_iRevCamRole[camera] = -1;
    g_iRevCamOwner[camera] = 0;
    g_iRevCamGuest[camera] = 0;
    g_bRevCamPendingCleanup[camera] = false;
    g_bRevCamPromoted[camera] = false;
}

void SetReverseCameraSession(int camera, int role, int owner, int guest)
{
    if (camera < 1 || camera >= CAMERA_MIRROR_MAX)
        return;

    int oldGuest = g_iRevCamGuest[camera];
    if (oldGuest > 0 && oldGuest != guest && oldGuest <= MaxClients
        && g_iCameraForExtra[oldGuest] == camera)
    {
        g_iCameraForExtra[oldGuest] = 0;
    }

    g_iRevCamRole[camera] = role;
    g_iRevCamOwner[camera] = owner;
    g_iRevCamGuest[camera] = guest;
    if (guest > 0)
        g_iCameraForExtra[guest] = camera;
    g_bRevCamPromoted[camera] = (GetSurvivorCharacterId(owner) != role);
}

/**
 * 反向 !role 相机的“主人/客人”解析：
 *   · 主人优先取地图角色（L4D2 原生角色）当前的存活生还者；
 *     主人被踢/退出时若已把客人提升为主人，则保留 promoted 主人。
 *   · 客人取对位角色当前的存活生还者；若主人已提升为对位方，
 *     则把原生角色方剩余生还者作为客人。
 * 这样客人闲置/接管时不会把相机主人抢走；主人闲置/接管时则自动跟随新主人。
 */
void ResolveReverseCameraPair(int camera, int role, int activator, int &owner, int &guest)
{
    owner = 0;
    guest = 0;
    if (camera < 1 || camera >= CAMERA_MIRROR_MAX || role < 0 || role > 3)
        return;

    int nativeOwner = FindTeam2ByCharacter(role, true);
    int counterpart = GetCounterpartCharacter(role);
    int mirror = (counterpart >= 0) ? FindTeam2ByCharacter(counterpart, true) : 0;

    if (g_bRevCamPromoted[camera])
    {
        int promoted = g_iRevCamOwner[camera];
        if (IsAliveSurvivorClient(promoted))
            owner = promoted;
        else
            g_bRevCamPromoted[camera] = false;
    }

    if (owner == 0 && IsAliveSurvivorClient(nativeOwner))
        owner = nativeOwner;
    if (owner == 0)
    {
        int previous = g_iRevCamOwner[camera];
        if (IsAliveSurvivorClient(previous))
            owner = previous;
    }
    if (owner == 0 && IsAliveSurvivorClient(activator))
        owner = activator;
    if (owner == 0 && IsAliveSurvivorClient(mirror))
        owner = mirror;
    if (owner == 0)
        return;

    if (owner == mirror)
    {
        if (IsAliveSurvivorClient(nativeOwner) && nativeOwner != owner)
            guest = nativeOwner;
    }
    else
    {
        if (IsAliveSurvivorClient(mirror) && mirror != owner)
            guest = mirror;
        else
        {
            int previousGuest = g_iRevCamGuest[camera];
            if (IsAliveSurvivorClient(previousGuest) && previousGuest != owner)
                guest = previousGuest;
        }
    }

    g_bRevCamPromoted[camera] = (GetSurvivorCharacterId(owner) != role);
}

/**
 * 反向相机的真正结束：把所有仍在看这台相机的客户端（主人、客人、以及
 * 因交接错位漏掉的观看者）全部移出相机，再清空会话记录。
 */
void CleanupReverseCameraViewers(int camera)
{
    if (camera < 1 || camera >= CAMERA_MIRROR_MAX)
        return;

    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i))
            continue;
        bool viewing = (GetPlayerViewEntity(i) == camera);
        bool paired = (g_iCameraForExtra[i] == camera);
        if (!viewing && !paired)
            continue;
        if (paired)
            g_iCameraForExtra[i] = 0;
        if (viewing)
        {
            g_bCameraCleanup = true;
            ForceResetPlayerCameraView(i);
            g_bCameraCleanup = false;
        }
    }

    ResetReverseCameraSession(camera);
}

/** 内部切换相机主人（仅在 g_bCameraEnableGuard 保护下，避免重入配对）。 */
void InternalEnableCameraForClient(int camera, int client)
{
    if (!IsValidEntity(camera) || !IsAliveSurvivorClient(client))
        return;
    g_bCameraEnableGuard = true;
    SetVariantString(INTRO_CAM_DUMMY_TARGET);
    AcceptEntityInput(camera, "Enable", client, 0);
    g_bCameraEnableGuard = false;
}

/**
 * 主人断开/被踢但还有客人：把客人提升为新的主人并立刻让相机跟随它，
 * 防止原主人实体被移除后相机 m_hTargetEnt 悬空/失效。
 */
bool PromoteReverseCameraOwner(int camera, int newOwner)
{
    if (!IsValidEntity(camera) || !IsAliveSurvivorClient(newOwner))
        return false;
    int role = g_iRevCamRole[camera];
    if (role < 0 || role > 3)
        return false;

    int oldOwner = g_iRevCamOwner[camera];
    if (oldOwner > 0 && oldOwner <= MaxClients)
    {
        g_bCameraCleanup = true;
        ForceResetPlayerCameraView(oldOwner);
        g_bCameraCleanup = false;
    }

    InternalEnableCameraForClient(camera, newOwner);
    SetReverseCameraSession(camera, role, newOwner, 0);
    g_bRevCamPendingCleanup[camera] = false;
    g_bRevCamPromoted[camera] = (GetSurvivorCharacterId(newOwner) != role);

    g_iCameraPendingRole[camera] = role;
    if (!g_bCameraPendingScheduled)
    {
        g_bCameraPendingScheduled = true;
        RequestFrame(Frame_ApplyCameraMirror);
    }
    return true;
}

/** 主人断开且没有客人/客人也无效：安全关闭相机，避免引擎继续追踪已失效目标。 */
void EndReverseCameraSafely(int camera)
{
    if (camera < 1 || camera >= CAMERA_MIRROR_MAX)
        return;

    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i))
            continue;
        bool viewing = (GetPlayerViewEntity(i) == camera);
        bool paired = (g_iCameraForExtra[i] == camera);
        if (!viewing && !paired)
            continue;
        if (paired)
            g_iCameraForExtra[i] = 0;
        if (viewing)
        {
            g_bCameraCleanup = true;
            ForceResetPlayerCameraView(i);
            g_bCameraCleanup = false;
        }
    }

    ResetReverseCameraSession(camera);
    if (IsValidEntity(camera))
        AcceptEntityInput(camera, "Disable");
}

/**
 * 反向相机开关在 Enable 交接/应用中途关闭时：只移除本插件补入的客人并清空
 * 会话，保留地图当前相机目标；避免下一帧清理把刚原生 Enable 的目标也重置。
 */
void RelinquishReverseCameraSession(int camera)
{
    if (camera < 1 || camera >= CAMERA_MIRROR_MAX)
        return;

    int guest = g_iRevCamGuest[camera];
    if (guest > 0 && guest <= MaxClients && g_iCameraForExtra[guest] == camera)
    {
        g_iCameraForExtra[guest] = 0;
        if (IsClientInGame(guest) && GetPlayerViewEntity(guest) == camera)
        {
            g_bCameraCleanup = true;
            ForceResetPlayerCameraView(guest);
            g_bCameraCleanup = false;
        }
    }
    ResetReverseCameraSession(camera);
}

/**
 * 相机总开关/总镜像开关关闭时，在原生 Enable 执行前清掉本插件在该相机上的
 * 会话与观看者（随后地图原 Enable 会重新设置自己的目标）；同时取消 pending，
 * 避免下一帧结束清理误重置新目标。
 */
void CleanupDisabledCameraSessions(int camera)
{
    if (camera < 1 || camera >= CAMERA_MIRROR_MAX)
        return;

    int slot = FindIntroCamSlot(camera);
    if (slot >= 0)
    {
        g_bIntroCamPendingCleanup[slot] = false;
        CleanupIntroCameraViewers(camera, true);
    }

    if (g_iRevCamRole[camera] >= 0 || g_bRevCamPendingCleanup[camera])
    {
        g_bRevCamPendingCleanup[camera] = false;
        CleanupReverseCameraViewers(camera);
    }
}

/**
 * 该生还者当前对应的地图角色：
 *   · 已占槽（原生角色）→ g_iClientRole；
 *   · 未占槽的借用/对位者 → g_iMirrorRole。
 */
int GetClientMapRole(int client)
{
    if (client <= 0 || client > MaxClients)
        return -1;
    if (g_iClientRole[client] >= 0 && g_iClientRole[client] < MAX_SURV_CHAR)
        return g_iClientRole[client];
    if (g_iMirrorRole[client] >= 0 && g_iMirrorRole[client] < MAX_SURV_CHAR)
        return g_iMirrorRole[client];
    return -1;
}

int FindIntroCamSlot(int camera)
{
    if (camera <= 0)
        return -1;

    for (int i = 0; i < INTRO_CAMERA_SLOTS; i++)
    {
        if (g_iIntroCamEntity[i] == camera)
            return i;
    }
    return -1;
}

int FindFreeIntroCamSlot()
{
    for (int i = 0; i < INTRO_CAMERA_SLOTS; i++)
    {
        if (g_iIntroCamEntity[i] == 0)
            return i;
    }
    return -1;
}

void ClearIntroCamSlot(int slot)
{
    if (slot < 0 || slot >= INTRO_CAMERA_SLOTS)
        return;

    g_iIntroCamEntity[slot] = 0;
    g_iIntroCamOriginal[slot] = 0;
    g_iIntroCamRole[slot] = -1;
    g_iIntroCamPosition[slot] = -1;
    g_iIntroCamExtraCount[slot] = 0;
    g_bIntroCamPending[slot] = false;
    g_bIntroCamPendingCleanup[slot] = false;
    for (int i = 0; i < INTRO_CAMERA_MAX_EXTRAS; i++)
        g_iIntroCamExtras[slot][i] = 0;
}

/**
 * 开场补绑开关在演出中途关闭时：只移除本插件补入的额外观看者并解锁，
 * 保留地图当前相机目标的视角，避免把刚被原生 Enable 的目标重置掉。
 */
void RelinquishIntroCameraSlot(int slot)
{
    if (slot < 0 || slot >= INTRO_CAMERA_SLOTS)
        return;
    int camera = g_iIntroCamEntity[slot];
    if (camera > 0)
    {
        int extraCount = g_iIntroCamExtraCount[slot];
        for (int i = 0; i < extraCount; i++)
        {
            int extra = g_iIntroCamExtras[slot][i];
            if (extra <= 0 || extra > MaxClients)
                continue;
            if (g_iCameraForExtra[extra] == camera)
                g_iCameraForExtra[extra] = 0;
            if (IsClientInGame(extra) && GetPlayerViewEntity(extra) == camera)
            {
                g_bCameraCleanup = true;
                ForceResetPlayerCameraView(extra);
                g_bCameraCleanup = false;
            }
        }
        for (int i = 1; i <= MaxClients; i++)
        {
            if (g_iCameraForExtra[i] == camera)
                g_iCameraForExtra[i] = 0;
        }
        UnlockIntroLocksForCamera(camera);
    }
    ClearIntroCamSlot(slot);
}

int GetPlayerViewEntity(int client)
{
    if (HasEntProp(client, Prop_Send, "m_hViewEntity"))
        return GetEntPropEnt(client, Prop_Send, "m_hViewEntity");
    if (HasEntProp(client, Prop_Data, "m_hViewEntity"))
        return GetEntPropEnt(client, Prop_Data, "m_hViewEntity");
    return -1;
}

/**
 * 取玩家当前被 ForceSurvivorPositions 锁定的 info_survivor_position。
 * m_positionEntity 是 CTerrorPlayer 的 SendProp；读不到时退回父实体。
 * 该实体在同一站位上被所有同角色生还者共用，是比角色映射更可靠的
 * “同一相机/同一站位”分组依据（玩家闲置/接管后引擎也会把它交给接手者）。
 */
int GetPlayerPositionEntity(int client)
{
    if (client < 1 || client > MaxClients || !IsClientInGame(client))
        return -1;

    int ent = -1;
    if (HasEntProp(client, Prop_Send, "m_positionEntity"))
        ent = GetEntPropEnt(client, Prop_Send, "m_positionEntity");
    if ((ent <= 0 || ent > 0xFFFF) && HasEntProp(client, Prop_Data, "m_positionEntity"))
        ent = GetEntPropEnt(client, Prop_Data, "m_positionEntity");
    if ((ent <= 0 || ent > 0xFFFF) && HasEntProp(client, Prop_Data, "m_pParent"))
    {
        int parent = GetEntPropEnt(client, Prop_Data, "m_pParent");
        if (parent > 0 && parent <= 0xFFFF)
        {
            char parentClass[64];
            if (GetEntityClassname(parent, parentClass, sizeof(parentClass))
                && strcmp(parentClass, "info_survivor_position") == 0)
            {
                ent = parent;
            }
        }
    }
    if ((ent <= 0 || ent > 0xFFFF) && HasEntProp(client, Prop_Send, "m_pParent"))
    {
        int parent = GetEntPropEnt(client, Prop_Send, "m_pParent");
        if (parent > 0 && parent <= 0xFFFF)
        {
            char parentClass[64];
            if (GetEntityClassname(parent, parentClass, sizeof(parentClass))
                && strcmp(parentClass, "info_survivor_position") == 0)
            {
                ent = parent;
            }
        }
    }

    if (ent <= 0 || ent > 0xFFFF || !IsValidEntity(ent))
        return -1;

    char classname[64];
    if (!GetEntityClassname(ent, classname, sizeof(classname))
        || strcmp(classname, "info_survivor_position") != 0)
    {
        return -1;
    }
    return ent;
}

int GetRoleFromPositionEntity(int pos)
{
    if (pos <= 0 || pos > 0xFFFF || !IsValidEntity(pos))
        return -1;

    char name[64];
    name[0] = '\0';
    if (HasEntProp(pos, Prop_Data, "m_iszSurvivorName"))
        GetEntPropString(pos, Prop_Data, "m_iszSurvivorName", name, sizeof(name));
    else if (HasEntProp(pos, Prop_Data, "m_survivorName"))
        GetEntPropString(pos, Prop_Data, "m_survivorName", name, sizeof(name));
    else if (HasEntProp(pos, Prop_Data, "m_SurvivorName"))
        GetEntPropString(pos, Prop_Data, "m_SurvivorName", name, sizeof(name));

    if (name[0] == '\0')
        return -1;
    return GetCharacterFromSelectorName(name);
}

int CollectPositionExtras(int pos, int target, int extras[INTRO_CAMERA_MAX_EXTRAS])
{
    int count = 0;
    if (pos <= 0 || pos > 0xFFFF)
        return 0;

    for (int i = 1; i <= MaxClients; i++)
    {
        if (i == target || !IsClientInGame(i) || !IsPlayerAlive(i)
            || GetClientTeam(i) != TEAM_SURVIVOR)
        {
            continue;
        }
        if (GetPlayerPositionEntity(i) != pos)
            continue;
        if (count < INTRO_CAMERA_MAX_EXTRAS)
            extras[count++] = i;
    }
    return count;
}

void SetClientIntroLock(int client, bool locked, int camera)
{
    if (client < 1 || client > MaxClients)
        return;

    if (!locked)
    {
        if (g_iIntroLockCamera[client] == 0)
            return;
        g_iIntroLockCamera[client] = 0;
        if (IsClientInGame(client) && IsPlayerAlive(client)
            && GetClientTeam(client) == TEAM_SURVIVOR
            && g_hSDK_EnableControl != null)
        {
            Address addr = GetEntityAddress(client);
            if (addr != Address_Null)
                SDKCall(g_hSDK_EnableControl, addr, 1);
        }
        return;
    }

    if (g_hSDK_EnableControl == null || !IsClientInGame(client) || !IsPlayerAlive(client)
        || GetClientTeam(client) != TEAM_SURVIVOR)
    {
        return;
    }

    Address addr = GetEntityAddress(client);
    if (addr == Address_Null)
        return;
    SDKCall(g_hSDK_EnableControl, addr, 0);
    g_iIntroLockCamera[client] = camera;
}

void UnlockIntroLocksForCamera(int camera)
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (g_iIntroLockCamera[i] == camera)
            SetClientIntroLock(i, false, camera);
    }
}

void UnlockAllIntroLocks()
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (g_iIntroLockCamera[i] != 0)
            SetClientIntroLock(i, false, g_iIntroLockCamera[i]);
    }
}

/**
 * 把正在看指定相机的所有客户端都移出相机（包括额外观看者、以及因交接
 * 目标错位而漏掉的任意客户端），并清空槽位。这是“真正结束”的兜底。
 */
int CleanupIntroCameraViewers(int camera, bool unlockLocks)
{
    if (camera <= 0 || camera >= CAMERA_MIRROR_MAX)
        return 0;

    int resolved = 0;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i))
        {
            if (g_iCameraForExtra[i] == camera)
                g_iCameraForExtra[i] = 0;
            g_iIntroLockCamera[i] = 0;
            continue;
        }

        bool viewing = (GetPlayerViewEntity(i) == camera);
        bool paired = (g_iCameraForExtra[i] == camera);
        if (!viewing && !paired)
            continue;

        resolved++;
        if (paired)
            g_iCameraForExtra[i] = 0;
        if (viewing)
        {
            g_bCameraCleanup = true;
            ForceResetPlayerCameraView(i);
            g_bCameraCleanup = false;
        }
    }

    int slot = FindIntroCamSlot(camera);
    if (slot >= 0)
        ClearIntroCamSlot(slot);
    if (unlockLocks)
        UnlockIntroLocksForCamera(camera);
    return resolved;
}

/**
 * 开场结束（FinishIntro / ReleaseSurvivorPositions）时清理所有开场相机：
 * 先按槽位清理，再兜底清理本场开场出现过但槽位已清空的相机，保证不会有人
 * 被留在开场相机视角里；不会扫描非开场相机（如第三方图的坦克演出）。
 */
int CleanupAllIntroCamerasAndUnlock()
{
    int cleaned = 0;
    int handled[INTRO_CAMERA_SLOTS];
    int handledCount = 0;

    for (int slot = 0; slot < INTRO_CAMERA_SLOTS; slot++)
    {
        int camera = g_iIntroCamEntity[slot];
        if (camera <= 0)
            continue;
        cleaned += CleanupIntroCameraViewers(camera, false);
        if (handledCount < INTRO_CAMERA_SLOTS)
            handled[handledCount++] = camera;
    }

    // 只兜底本场开场出现过的相机，绝不扫描/中断非开场相机（如第三方图的坦克演出）。
    for (int i = 0; i < g_iIntroKnownCamCount; i++)
    {
        int camera = g_iIntroKnownCam[i];
        if (camera <= 0)
            continue;
        bool alreadyHandled = false;
        for (int j = 0; j < handledCount; j++)
        {
            if (handled[j] == camera)
            {
                alreadyHandled = true;
                break;
            }
        }
        if (alreadyHandled)
            continue;
        cleaned += CleanupIntroCameraViewers(camera, false);
    }

    UnlockAllIntroLocks();
    return cleaned;
}

int FindPromotableIntroExtra(int slot, int excludeClient)
{
    if (slot < 0 || slot >= INTRO_CAMERA_SLOTS)
        return 0;

    int extraCount = g_iIntroCamExtraCount[slot];
    int fallback = 0;
    for (int i = 0; i < extraCount; i++)
    {
        int extra = g_iIntroCamExtras[slot][i];
        if (extra <= 0 || extra == excludeClient || !IsAliveSurvivorClient(extra))
            continue;
        if (!IsFakeClient(extra))
            return extra;
        if (fallback == 0)
            fallback = extra;
    }
    return fallback;
}

/**
 * 开场相机主人断开/被踢但还有同站位客人：把客人提升为主人，立刻让相机跟随它。
 */
bool PromoteIntroCameraOwner(int slot, int newOwner)
{
    if (slot < 0 || slot >= INTRO_CAMERA_SLOTS)
        return false;
    int camera = g_iIntroCamEntity[slot];
    if (!IsValidEntity(camera) || !IsAliveSurvivorClient(newOwner))
        return false;

    int oldOwner = g_iIntroCamOriginal[slot];
    if (oldOwner > 0 && oldOwner <= MaxClients)
    {
        g_bCameraCleanup = true;
        ForceResetPlayerCameraView(oldOwner);
        g_bCameraCleanup = false;
    }

    InternalEnableCameraForClient(camera, newOwner);
    g_iIntroCamOriginal[slot] = newOwner;
    if (g_iCameraForExtra[newOwner] == camera)
        g_iCameraForExtra[newOwner] = 0;
    int extraCount = g_iIntroCamExtraCount[slot];
    for (int i = 0; i < extraCount; i++)
    {
        if (g_iIntroCamExtras[slot][i] == newOwner)
            g_iIntroCamExtras[slot][i] = 0;
    }
    g_bIntroCamPendingCleanup[slot] = false;
    g_bIntroCamPending[slot] = true;
    if (g_bIntroActive)
        SetClientIntroLock(newOwner, true, camera);

    if (!g_bIntroCamScheduled)
    {
        g_bIntroCamScheduled = true;
        RequestFrame(Frame_ApplyIntroCameraMirror);
    }
    return true;
}

void EndIntroCameraSafely(int slot)
{
    if (slot < 0 || slot >= INTRO_CAMERA_SLOTS)
        return;
    int camera = g_iIntroCamEntity[slot];
    if (camera <= 0)
        return;

    CleanupIntroCameraViewers(camera, true);
    if (IsValidEntity(camera))
        AcceptEntityInput(camera, "Disable");
}

/**
 * 读取 inputdata_t.pActivator 对应的客户端：
 * 先用 CBaseEntityPtr 直接拿实体索引；若当前平台/参数转换未生效，
 * 再按偏移 0 的原始指针与各客户端实体地址比对兜底。
 */
int ResolveInputActivatorClient(DHookParam hParams)
{
    if (hParams == null)
        return 0;

    // 优先按偏移 0 的 CBaseEntity* 原始指针与客户端实体地址比对，避免依赖
    // DHooks 的 CBaseEntityPtr 转换实现。
    int rawPtr = DHookGetParamObjectPtrVar(hParams, 1, 0, ObjectValueType_Int);
    if (rawPtr != 0)
    {
        Address addr = view_as<Address>(rawPtr);
        for (int i = 1; i <= MaxClients; i++)
        {
            if (IsClientInGame(i) && GetEntityAddress(i) != Address_Null
                && GetEntityAddress(i) == addr)
                return i;
        }
    }

    int client = DHookGetParamObjectPtrVar(hParams, 1, 0, ObjectValueType_CBaseEntityPtr);
    if (client >= 1 && client <= MaxClients && IsClientInGame(client))
        return client;

    return 0;
}

/**
 * ForceSurvivorPositions 之后的镜头绑定窗口内，处理两类会出现“同角色多人共用
 * 一台 point_viewcontrol_survivor”的 Enable：
 *   1) CSurvivorPosition::InputSetViewControl 发出的空目标 Enable（L4D1/L4D2 开场通用）；
 *   2) 地图直接 Enable !role（例如 !nick/!bill）的选择器 Enable。
 *
 * 引擎 CSurvivorCamera 只记录一个 m_hPlayer；同角色其他生还者不会进入相机。
 * 本函数找出同一角色的其他存活生还者，下一帧一起送进相机，并把相机目标
 * 定为同角色的人类玩家（无人类时槽位 owner）。返回 true 表示已排队处理。
 */
bool TryScheduleIntroCameraMirror(int camera, DHookParam hParams)
{
    if (!IsActive() || !g_bIntroActive || hParams == null
        || !IsIntroCameraBindEnabled())
        return false;
    if (g_fIntroCameraWindow <= 0.0 || GetGameTime() > g_fIntroCameraWindow)
        return false;
    if (!IsValidEntity(camera))
        return false;

    char classname[64];
    GetEdictClassname(camera, classname, sizeof(classname));
    if (strcmp(classname, "point_viewcontrol_survivor") != 0)
        return false;

    char target[64];
    bool haveTarget = GetCameraInputString(hParams, target, sizeof(target));
    bool selectorTarget = (haveTarget && target[0] == '!');

    // SetViewControl 发空目标；只有空目标或 !role 选择器属于这里。
    if (haveTarget && target[0] != '\0' && !selectorTarget)
        return false;

    int activator = ResolveInputActivatorClient(hParams);
    if (g_cDebug.BoolValue)
    {
        char dbgTarget[64];
        if (haveTarget && target[0] != '\0')
            strcopy(dbgTarget, sizeof(dbgTarget), target);
        else
            strcopy(dbgTarget, sizeof(dbgTarget), "<empty>");
        int rawPtr = DHookGetParamObjectPtrVar(hParams, 1, 0, ObjectValueType_Int);
        PrintToServer("%s 开场镜头 Enable：camera=%d target=%s activator=%d raw=%08X",
                      LOG_TAG, camera, dbgTarget, activator, rawPtr);
    }

    int role = -1;
    int roleOwner = 0;

    if (selectorTarget)
    {
        role = GetCharacterFromSelectorName(target[1]);
        if (role < 0 || !IsMapGenerationCharacter(role))
            return false;
    }
    else
    {
        if (activator <= 0)
        {
            if (g_cDebug.BoolValue)
                PrintToServer("%s 开场镜头 Enable 未解析到玩家：camera=%d target=<empty>", LOG_TAG, camera);
            return false;
        }
        role = GetClientMapRole(activator);
    }

    if (role < 0 || role >= MAX_SURV_CHAR || !IsMapGenerationCharacter(role))
        return false;

    // 相机最终目标优先给“同角色的人类玩家”，没有人类时给槽位 owner，
    // 再退回地图原本的目标。这样即使实机中额外观看者共用相机失败，
    // 玩家自己也能拿到原版的 point_viewcontrol_survivor 视角。
    roleOwner = g_iRoleOwner[role];
    if (roleOwner < 1 || roleOwner > MaxClients || !IsClientInGame(roleOwner)
        || !IsPlayerAlive(roleOwner) || GetClientTeam(roleOwner) != TEAM_SURVIVOR
        || GetClientMapRole(roleOwner) != role)
    {
        roleOwner = 0;
    }

    int original = 0;
    if (roleOwner > 0 && !IsFakeClient(roleOwner))
        original = roleOwner;
    if (original == 0)
    {
        for (int i = 1; i <= MaxClients; i++)
        {
            if (IsClientInGame(i) && IsPlayerAlive(i) && !IsFakeClient(i)
                && GetClientTeam(i) == TEAM_SURVIVOR && GetClientMapRole(i) == role)
            {
                original = i;
                break;
            }
        }
    }
    if (original == 0 && roleOwner > 0)
        original = roleOwner;
    if (original == 0 && activator > 0
        && IsClientInGame(activator) && IsPlayerAlive(activator)
        && GetClientTeam(activator) == TEAM_SURVIVOR && GetClientMapRole(activator) == role)
    {
        original = activator;
    }
    if (original == 0)
    {
        for (int i = 1; i <= MaxClients; i++)
        {
            if (IsClientInGame(i) && IsPlayerAlive(i)
                && GetClientTeam(i) == TEAM_SURVIVOR && GetClientMapRole(i) == role)
            {
                original = i;
                break;
            }
        }
    }
    if (original <= 0)
        return false;

    int extras[INTRO_CAMERA_MAX_EXTRAS];
    int extraCount = 0;
    int pos = GetPlayerPositionEntity(original);
    bool groupedByPosition = false;
    if (pos > 0)
    {
        int posRole = GetRoleFromPositionEntity(pos);
        if (posRole >= 0 && posRole < MAX_SURV_CHAR && IsMapGenerationCharacter(posRole))
            role = posRole;
        extraCount = CollectPositionExtras(pos, original, extras);
        groupedByPosition = true;
    }
    else
    {
        for (int i = 1; i <= MaxClients; i++)
        {
            if (i == original || !IsClientInGame(i) || !IsPlayerAlive(i)
                || GetClientTeam(i) != TEAM_SURVIVOR)
            {
                continue;
            }
            if (GetClientMapRole(i) != role)
                continue;
            if (extraCount < INTRO_CAMERA_MAX_EXTRAS)
                extras[extraCount++] = i;
        }
    }

    if (extraCount <= 0)
    {
        if (g_cDebug.BoolValue)
        {
            PrintToServer("%s 开场镜头没有同角色额外观看者：camera=%d role=%d(%s) pos=%d 分组=%s 目标=%d",
                          LOG_TAG, camera, role, g_sCharacterNames[role], pos,
                          groupedByPosition ? "位置" : "角色", original);
        }
        return false;
    }

    int slot = FindIntroCamSlot(camera);
    if (slot >= 0)
        CleanupIntroCameraViewers(camera, true);
    else
        slot = FindFreeIntroCamSlot();
    if (slot < 0)
    {
        if (g_cDebug.BoolValue)
            PrintToServer("%s 开场镜头对位槽位已满，跳过 camera=%d", LOG_TAG, camera);
        return false;
    }

    g_iIntroCamEntity[slot] = camera;
    g_iIntroCamOriginal[slot] = original;
    g_iIntroCamRole[slot] = role;
    g_iIntroCamPosition[slot] = pos;
    g_iIntroCamExtraCount[slot] = extraCount;
    for (int i = 0; i < INTRO_CAMERA_MAX_EXTRAS; i++)
        g_iIntroCamExtras[slot][i] = (i < extraCount) ? extras[i] : 0;
    g_bIntroCamPending[slot] = true;

    bool alreadyKnown = false;
    for (int i = 0; i < g_iIntroKnownCamCount; i++)
    {
        if (g_iIntroKnownCam[i] == camera)
        {
            alreadyKnown = true;
            break;
        }
    }
    if (!alreadyKnown && g_iIntroKnownCamCount < INTRO_CAMERA_SLOTS)
        g_iIntroKnownCam[g_iIntroKnownCamCount++] = camera;

    if (!g_bIntroCamScheduled)
    {
        g_bIntroCamScheduled = true;
        RequestFrame(Frame_ApplyIntroCameraMirror);
    }

    if (g_cDebug.BoolValue)
    {
        PrintToServer("%s 开场镜头对位排队：camera=%d 角色=%s(%d) pos=%d 分组=%s 选择器=%d 目标=%s=%d 额外=%d",
                      LOG_TAG, camera, g_sCharacterNames[role], role,
                      pos, groupedByPosition ? "位置" : "角色",
                      selectorTarget ? 1 : 0,
                      IsFakeClient(original) ? "bot" : "玩家", original, extraCount);
    }

    return true;
}

/**
 * L4D2 玩家闲置/接管：CTerrorPlayer::GoAwayFromKeyboard → ReplaceWithBot →
 * SurvivorReplacement::Restore 会对同一台 point_viewcontrol_survivor 先
 * Disable(旧玩家) 再 Enable(新玩家)，然后恢复站位。这里的 Disable 只是交接，
 * 不是相机结束。本函数在紧随其后的 Enable 中取消挂起清理，按“原主人仍在原
 * 站位则保留、否则跟随新目标”的规则切换主人，并让下一帧按 m_positionEntity
 * 重算额外观看者。
 */
bool HandleIntroCameraHandoff(int camera, DHookParam hParams)
{
    if (!IsActive() || hParams == null || !g_cDualTargets.BoolValue)
        return false;

    int slot = FindIntroCamSlot(camera);
    if (slot < 0)
        return false;

    // 开场已经结束（Finish/Release 之后仍有同帧 Enable）：先移除开场观看者，
    // 再放行地图原生 Enable，避免下一帧把原生目标重置掉。
    if (!g_bIntroActive)
    {
        g_bIntroCamPendingCleanup[slot] = false;
        CleanupIntroCameraViewers(camera, true);
        return true;
    }

    // 运行中关闭 borrow_positions：取消开场相机补绑，只保留地图原生相机目标。
    if (!g_cBorrowPositions.BoolValue)
    {
        g_bIntroCamPendingCleanup[slot] = false;
        CleanupIntroCameraViewers(camera, true);
        if (g_cDebug.BoolValue)
            PrintToServer("%s 站位借用已关闭，取消开场相机补绑：camera=%d", LOG_TAG, camera);
        return true;
    }

    if (!g_bIntroCamPendingCleanup[slot])
        return false;

    g_bIntroCamPendingCleanup[slot] = false;

    int oldTarget = g_iIntroCamOriginal[slot];
    int role = g_iIntroCamRole[slot];
    int slotPos = g_iIntroCamPosition[slot];

    // 只有“相机原主人还在原站位且仍存活”时，旧主人才继续当主人。
    // 若是客人闲置/接管触发了相机 Disable→Enable，原主人仍在其站位上，
    // 不能被新目标的 activator 抢走相机；主人自己闲置/换位时站位已空，
    // 才切换到新目标。
    bool oldOwnerStays = false;
    if (IsAliveSurvivorClient(oldTarget))
    {
        if (slotPos > 0)
            oldOwnerStays = (GetPlayerPositionEntity(oldTarget) == slotPos);
        else
            oldOwnerStays = true;
    }

    char target[64];
    bool haveTarget = GetCameraInputString(hParams, target, sizeof(target));
    bool selectorTarget = (haveTarget && target[0] == '!');
    int activator = ResolveInputActivatorClient(hParams);

    int newTarget = 0;
    if (selectorTarget)
    {
        int selectorRole = GetCharacterFromSelectorName(target[1]);
        if (selectorRole >= 0 && selectorRole < MAX_SURV_CHAR
            && IsMapGenerationCharacter(selectorRole))
        {
            role = selectorRole;
        }

        if (role >= 0 && role < MAX_SURV_CHAR)
        {
            int owner = g_iRoleOwner[role];
            if (owner >= 1 && owner <= MaxClients && IsClientInGame(owner)
                && IsPlayerAlive(owner) && GetClientTeam(owner) == TEAM_SURVIVOR)
            {
                newTarget = owner;
            }
        }
    }
    else if (activator >= 1 && activator <= MaxClients && IsClientInGame(activator)
             && IsPlayerAlive(activator) && GetClientTeam(activator) == TEAM_SURVIVOR)
    {
        // SurvivorReplacement::Restore 的 "Enable" 把新玩家放在 activator 上。
        newTarget = activator;
    }

    if (newTarget == 0 && oldTarget >= 1 && oldTarget <= MaxClients
        && IsClientInGame(oldTarget) && IsPlayerAlive(oldTarget)
        && GetClientTeam(oldTarget) == TEAM_SURVIVOR)
    {
        newTarget = oldTarget;
    }

    if (newTarget == 0 && role >= 0 && role < MAX_SURV_CHAR)
    {
        for (int i = 1; i <= MaxClients; i++)
        {
            if (IsClientInGame(i) && IsPlayerAlive(i) && !IsFakeClient(i)
                && GetClientTeam(i) == TEAM_SURVIVOR && GetClientMapRole(i) == role)
            {
                newTarget = i;
                break;
            }
        }
        if (newTarget == 0)
        {
            for (int i = 1; i <= MaxClients; i++)
            {
                if (IsClientInGame(i) && IsPlayerAlive(i)
                    && GetClientTeam(i) == TEAM_SURVIVOR && GetClientMapRole(i) == role)
                {
                    newTarget = i;
                    break;
                }
            }
        }
    }

    if (oldOwnerStays)
        newTarget = oldTarget;

    if (newTarget <= 0)
    {
        CleanupIntroCameraViewers(camera, true);
        if (g_cDebug.BoolValue)
            PrintToServer("%s 开场镜头接管失败，已取消配对：camera=%d", LOG_TAG, camera);
        return true;
    }

    // 交接时不要用新目标的 GetClientMapRole 覆盖相机角色：角色映射在
    // ForceSurvivorPositions 后可能已经过期（玩家换角色/接管别的 Bot），
    // 应以相机/站位本身为准。新目标站位通常在 Restore 末尾才恢复，
    // 下一帧 Frame_Apply 会再按 m_positionEntity 校正。
    int newPos = GetPlayerPositionEntity(newTarget);
    if (slotPos <= 0 && newPos > 0)
        slotPos = newPos;
    if (slotPos > 0)
    {
        int posRole = GetRoleFromPositionEntity(slotPos);
        if (posRole >= 0 && posRole < MAX_SURV_CHAR && IsMapGenerationCharacter(posRole))
            role = posRole;
    }

    // 目标角色变化后，它不再是额外观看者。
    if (g_iCameraForExtra[newTarget] == camera)
        g_iCameraForExtra[newTarget] = 0;

    int extras[INTRO_CAMERA_MAX_EXTRAS];
    int extraCount = 0;
    if (slotPos > 0)
    {
        extraCount = CollectPositionExtras(slotPos, newTarget, extras);
    }
    else if (role >= 0 && role < MAX_SURV_CHAR)
    {
        for (int i = 1; i <= MaxClients; i++)
        {
            if (i == newTarget || !IsClientInGame(i) || !IsPlayerAlive(i)
                || GetClientTeam(i) != TEAM_SURVIVOR)
            {
                continue;
            }
            if (GetClientMapRole(i) != role)
                continue;
            if (extraCount < INTRO_CAMERA_MAX_EXTRAS)
                extras[extraCount++] = i;
        }
    }
    else
    {
        int oldCount = g_iIntroCamExtraCount[slot];
        for (int i = 0; i < oldCount; i++)
        {
            int extra = g_iIntroCamExtras[slot][i];
            if (extra <= 0 || extra == newTarget || !IsClientInGame(extra)
                || !IsPlayerAlive(extra) || GetClientTeam(extra) != TEAM_SURVIVOR)
            {
                continue;
            }
            if (extraCount < INTRO_CAMERA_MAX_EXTRAS)
                extras[extraCount++] = extra;
        }
    }

    if (g_bIntroActive)
    {
        // 交接期间引擎 Disable 会把旧目标 EnableControl(true)；立即重新锁住
        // 旧目标、新目标以及仍在看这台相机的生还者，避免出现“一瞬间可攻击”。
        SetClientIntroLock(oldTarget, true, camera);
        SetClientIntroLock(newTarget, true, camera);
        SetClientIntroLock(activator, true, camera);
        for (int i = 0; i < extraCount; i++)
            SetClientIntroLock(extras[i], true, camera);
        for (int i = 1; i <= MaxClients; i++)
        {
            if (IsClientInGame(i) && IsPlayerAlive(i) && GetClientTeam(i) == TEAM_SURVIVOR
                && GetPlayerViewEntity(i) == camera)
            {
                SetClientIntroLock(i, true, camera);
            }
        }
    }

    g_iIntroCamOriginal[slot] = newTarget;
    g_iIntroCamRole[slot] = role;
    g_iIntroCamPosition[slot] = slotPos;
    g_iIntroCamExtraCount[slot] = extraCount;
    for (int i = 0; i < INTRO_CAMERA_MAX_EXTRAS; i++)
        g_iIntroCamExtras[slot][i] = (i < extraCount) ? extras[i] : 0;
    g_bIntroCamPending[slot] = true;

    if (!g_bIntroCamScheduled)
    {
        g_bIntroCamScheduled = true;
        RequestFrame(Frame_ApplyIntroCameraMirror);
    }

    if (g_cDebug.BoolValue)
    {
        PrintToServer("%s 开场镜头接管：camera=%d 新目标=%s=%d 角色=%s(%d) pos=%d 额外=%d",
                      LOG_TAG, camera,
                      IsFakeClient(newTarget) ? "bot" : "玩家", newTarget,
                      (role >= 0 && role < MAX_SURV_CHAR) ? g_sCharacterNames[role] : "?",
                      role, slotPos, extraCount);
    }

    return true;
}

/**
 * 下一帧把同角色额外生还者逐个送进相机，最后 Enable 选定目标（同角色人类玩家/
 * 槽位 owner）：既让所有同站位生还者拥有真实相机视角，又保证相机运动目标明确。
 */
public void Frame_ApplyIntroCameraMirror()
{
    g_bIntroCamScheduled = false;
    g_bCameraEnableGuard = true;

    for (int slot = 0; slot < INTRO_CAMERA_SLOTS; slot++)
    {
        if (!g_bIntroCamPending[slot])
            continue;
        g_bIntroCamPending[slot] = false;

        // 这台相机刚被 Disable、正等待下一帧确认是否只是玩家/Bot 接管交接；
        // 不要在这里把它重新 Enable 回来。
        if (g_bIntroCamPendingCleanup[slot])
            continue;

        int camera      = g_iIntroCamEntity[slot];
        int original    = g_iIntroCamOriginal[slot];

        if (!g_bIntroActive)
        {
            if (FindIntroCamSlot(camera) >= 0)
                CleanupIntroCameraViewers(camera, true);
            else
                ClearIntroCamSlot(slot);
            continue;
        }

        if (!IsIntroCameraBindEnabled())
        {
            RelinquishIntroCameraSlot(slot);
            continue;
        }

        if (camera <= 0 || !IsValidEntity(camera)
            || original <= 0 || !IsClientInGame(original) || !IsPlayerAlive(original)
            || GetClientTeam(original) != TEAM_SURVIVOR)
        {
            if (FindIntroCamSlot(camera) >= 0)
                CleanupIntroCameraViewers(camera, true);
            else
                ClearIntroCamSlot(slot);
            continue;
        }

        // 地图若在下一帧前就取消了相机/改绑了视角，不要再把它重新 Enable 回来。
        // 原地图目标可能是同角色的另一名生还者，所以按“是否仍有人看着这台相机”判断。
        bool cameraActive = false;
        for (int i = 1; i <= MaxClients; i++)
        {
            if (IsClientInGame(i) && GetPlayerViewEntity(i) == camera)
            {
                cameraActive = true;
                break;
            }
        }
        if (!cameraActive)
        {
            CleanupIntroCameraViewers(camera, true);
            continue;
        }

        // 站位实体是“同一开场位置”的权威分组依据：玩家闲置/接管/换角色后，
        // 角色数组可能过期，但 SurvivorReplacement::Restore 会把同一个
        // m_positionEntity 交给接手者；下一帧这里按 m_positionEntity 重新分组。
        int role = g_iIntroCamRole[slot];
        int pos = GetPlayerPositionEntity(original);
        if (pos <= 0)
            pos = g_iIntroCamPosition[slot];

        int extras[INTRO_CAMERA_MAX_EXTRAS];
        int extraCount = 0;
        bool groupedByPosition = false;
        if (pos > 0)
        {
            int posRole = GetRoleFromPositionEntity(pos);
            if (posRole >= 0 && posRole < MAX_SURV_CHAR && IsMapGenerationCharacter(posRole))
                role = posRole;
            extraCount = CollectPositionExtras(pos, original, extras);
            groupedByPosition = true;
        }
        else
        {
            int oldCount = g_iIntroCamExtraCount[slot];
            for (int i = 0; i < oldCount; i++)
            {
                int extra = g_iIntroCamExtras[slot][i];
                if (extra <= 0 || extra > MaxClients || extra == original)
                    continue;
                if (!IsClientInGame(extra) || !IsPlayerAlive(extra)
                    || GetClientTeam(extra) != TEAM_SURVIVOR)
                {
                    continue;
                }
                if (extraCount < INTRO_CAMERA_MAX_EXTRAS)
                    extras[extraCount++] = extra;
            }
        }

        // 把不再属于本相机目标/额外观看者的残留观看者移出相机。
        // 开场未结束时保留控制锁定，防止接管交接瞬间恢复攻击/移动。
        for (int i = 1; i <= MaxClients; i++)
        {
            if (!IsClientInGame(i) || i == original)
                continue;
            if (GetPlayerViewEntity(i) != camera)
                continue;

            bool desired = false;
            for (int j = 0; j < extraCount; j++)
            {
                if (extras[j] == i)
                {
                    desired = true;
                    break;
                }
            }
            if (desired)
                continue;

            if (g_iCameraForExtra[i] == camera)
                g_iCameraForExtra[i] = 0;
            g_bCameraCleanup = true;
            ForceResetPlayerCameraView(i);
            g_bCameraCleanup = false;
            if (g_bIntroActive && IsPlayerAlive(i) && GetClientTeam(i) == TEAM_SURVIVOR)
                SetClientIntroLock(i, true, camera);
        }

        if (g_iCameraForExtra[original] == camera)
            g_iCameraForExtra[original] = 0;
        if (g_bIntroActive)
        {
            SetClientIntroLock(original, true, camera);
            for (int i = 0; i < extraCount; i++)
                SetClientIntroLock(extras[i], true, camera);
        }

        g_iIntroCamRole[slot] = role;
        g_iIntroCamPosition[slot] = pos;
        g_iIntroCamExtraCount[slot] = extraCount;
        for (int i = 0; i < INTRO_CAMERA_MAX_EXTRAS; i++)
            g_iIntroCamExtras[slot][i] = (i < extraCount) ? extras[i] : 0;

        int enabled = 0;
        for (int i = 0; i < extraCount; i++)
        {
            int extra = extras[i];
            g_iCameraForExtra[extra] = camera;
            // 传一个必然找不到的实体名，让 CSurvivorCamera::InputEnable 的
            // FindEntityByName 返回 NULL 后回落到 inputdata.pActivator（额外观看者）；
            // 比依赖空字符串 variant 在平台间的行为更稳定。
            SetVariantString(INTRO_CAM_DUMMY_TARGET);
            AcceptEntityInput(camera, "Enable", extra, 0);
            enabled++;
        }

        // 相机目标最终落到选定目标（同角色人类玩家/槽位 owner），
        // 其他同角色生还者只是同时保持对这台相机的观察。
        SetVariantString(INTRO_CAM_DUMMY_TARGET);
        AcceptEntityInput(camera, "Enable", original, 0);

        if (g_cDebug.BoolValue)
        {
            PrintToServer("%s 开场镜头对位生效：camera=%d 目标=%s=%d 角色=%s(%d) pos=%d 分组=%s 额外观看=%d",
                          LOG_TAG, camera,
                          IsFakeClient(original) ? "bot" : "玩家", original,
                          (role >= 0 && role < MAX_SURV_CHAR) ? g_sCharacterNames[role] : "?",
                          role, pos, groupedByPosition ? "位置" : "角色", enabled);
        }
    }

    g_bCameraEnableGuard = false;
}

/**
 * 捕获 point_viewcontrol_survivor 的 Enable，统一分派给两类相机会话：
 *   · 开场同角色共用相机：HandleIntroCameraHandoff / TryScheduleIntroCameraMirror
 *     记录槽位并在下一帧补绑同站位观看者；
 *   · 非开场反向 !role 相机：按角色/对位维护主人/客人；交接 Enable 只排队，
 *     下一帧等旧方 ChangeTeam 完成后再解析，先 Enable 客人、最后 Enable 主人。
 * 地图原 Enable 始终放行；所有内部 EnableViewer 调用用 g_bCameraEnableGuard
 * 防止重入。两代玩家都处于真实相机状态，监听 m_hViewEntity 的插件能识别。
 */
public MRESReturn Hook_CameraInputEnable_Pre(int pThis, DHookParam hParams)
{
    if (pThis < 1 || pThis >= CAMERA_MIRROR_MAX)
        return MRES_Ignored;

    // 本插件内部发送的 Enable（补对位/清理对位）：直接放行原函数。
    if (g_bCameraEnableGuard)
        return MRES_Ignored;

    // 相机总开关/总镜像开关关闭时：先清掉该相机上的插件会话并取消 pending，
    // 再放行地图原生 Enable；避免下一帧清理把原生新目标也重置。
    if (!IsActive() || !g_cDualTargets.BoolValue)
    {
        CleanupDisabledCameraSessions(pThis);
        return MRES_Ignored;
    }

    // 开场 ForceSurvivorPositions 后的镜头绑定：L4D1/L4D2 都可能有同角色多人
    // 共用命名站位，且 SetViewControl 只对站位最后一名 m_hPlayer 启用相机。
    // 先统一处理空目标和 !role 目标，再回落到原有的 L4D2 反向镜头逻辑。
    // 若刚发生过 Disable，这可能是玩家/Bot 接管交接（先 Disable 旧目标再
    // Enable 新目标），先按交接更新配对，避免误判为开场结束。
    if (HandleIntroCameraHandoff(pThis, hParams))
        return MRES_Ignored;

    if (TryScheduleIntroCameraMirror(pThis, hParams))
        return MRES_Ignored;

    char target[64];
    bool haveTarget = GetCameraInputString(hParams, target, sizeof(target));
    bool selectorTarget = (haveTarget && target[0] == '!');
    int activator = ResolveInputActivatorClient(hParams);

    // 开场镜头绑定窗口内的 !role 相机由开场状态机独占：TrySchedule 未接手
    // （如 borrow_positions=0 或没有同角色额外观看者）时，不要回落成反向
    // 相机会话，避免开场相机被 camera 开关接管。
    if (g_bIntroActive && g_fIntroCameraWindow > 0.0
        && GetGameTime() <= g_fIntroCameraWindow
        && selectorTarget
        && g_iRevCamRole[pThis] < 0 && !g_bRevCamPendingCleanup[pThis])
        return MRES_Ignored;

    // 以下是 L4D2 反向 !role 相机会话（非开场窗口、坦克演出等第三方图）：
    // 相机有唯一“主人”（引擎 m_hPlayer / m_hTargetEnt）和插件补入的“客人”。
    if (g_iMapSet != 2 || !IsReverseCameraEnabled())
    {
        if (g_iRevCamRole[pThis] >= 0 || g_bRevCamPendingCleanup[pThis])
        {
            g_bRevCamPendingCleanup[pThis] = false;
            CleanupReverseCameraViewers(pThis);
        }
        return MRES_Ignored;
    }

    bool hasSession = (g_iRevCamRole[pThis] >= 0 || g_bRevCamPendingCleanup[pThis]);

    if (hasSession)
    {
        // 已有反向相机会话：这可能是主人/客人闲置或接管的 Disable→Enable
        // 交接，也可能是地图再次 Enable。不要清掉旧配对，按当前队伍重新
        // 解析“主人/客人”，下一帧统一恢复；只有一帧内没有 Enable 才算结束。
        int role = g_iRevCamRole[pThis];
        if (selectorTarget)
        {
            int selectedRole = GetCharacterFromSelectorName(target[1]);
            if (selectedRole >= 0 && selectedRole <= 3)
                role = selectedRole;
        }
        if (role < 0 || role > 3)
            return MRES_Ignored;

        g_bRevCamPendingCleanup[pThis] = false;

        // ★ 不在 Enable Pre 里解析主人/客人：SurvivorReplacement::Restore
        //   调用相机 Enable 时，旧玩家/旧 Bot 可能还未完成 ChangeTeam（仍
        //   team 2），此时按角色查找会找到“即将离开的旧主人/旧客人”。
        //   这里只记录“这是交接”，让地图原 Enable 先执行；下一帧旧方已经
        //   变成旁观者，再按当前存活队伍解析真正的新主人/新客人才准确。
        g_iCameraPendingRole[pThis] = role;
        if (!g_bCameraPendingScheduled)
        {
            g_bCameraPendingScheduled = true;
            RequestFrame(Frame_ApplyCameraMirror);
        }

        if (g_cDebug.BoolValue)
        {
            PrintToServer("%s 镜头对位交接排队：camera=%d role=%d activator=%s=%d",
                          LOG_TAG, pThis, role,
                          IsFakeClient(activator) ? "bot" : "玩家", activator);
        }
        return MRES_Ignored;
    }

    // 初次 Enable：地图只写 !role 选择器。只有原生与对位同时存活才补客人；
    // 单代场景完全交给地图原生。
    if (!selectorTarget)
        return MRES_Ignored;

    int role = GetCharacterFromSelectorName(target[1]);
    if (role < 0 || role > 3)
        return MRES_Ignored;

    int nativeOwner = FindTeam2ByCharacter(role, true);
    int mirrorChar = GetCounterpartCharacter(role);
    int mirrorOwner = (mirrorChar >= 0) ? FindTeam2ByCharacter(mirrorChar, true) : 0;
    if (nativeOwner <= 0 || mirrorOwner <= 0 || mirrorOwner == nativeOwner)
        return MRES_Ignored;

    if (g_cDebug.BoolValue)
    {
        PrintToServer("%s 摄像机 InputEnable：ent=%d target=%s",
                      LOG_TAG, pThis, target);
    }

    SetReverseCameraSession(pThis, role, nativeOwner, mirrorOwner);
    g_bRevCamPendingCleanup[pThis] = false;

    // ★ 不能在当前 detour 内递归调用同一条 Enable 输入（DHooks 嵌套崩溃）。
    //   先让地图原 Enable 正常启用到原生目标；下一帧再补启用客人、再重新
    //   启用主人（保证相机主人字段最终仍是主人）。
    g_iCameraPendingRole[pThis] = role;
    if (!g_bCameraPendingScheduled)
    {
        g_bCameraPendingScheduled = true;
        RequestFrame(Frame_ApplyCameraMirror);
    }

    if (g_cDebug.BoolValue)
    {
        PrintToServer("%s 镜头对位观看排队：%s (role=%d) 主人 %s=%d，客人 %s=%d",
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
    if (!IsActive() || (g_iMapSet != 1 && g_iMapSet != 2)
        || !g_cDualTargets.BoolValue || g_bCameraCleanup || hParams == null)
        return MRES_Ignored;

    if (pThis < 1 || pThis > MaxClients)
        return MRES_Ignored;

    int camera = g_iCameraForExtra[pThis];
    if (camera <= 0 || camera >= CAMERA_MIRROR_MAX || !IsValidEntity(camera))
        return MRES_Ignored;

    if (g_iRevCamRole[camera] >= 0)
    {
        // 反向相机逻辑关闭时不再维持其客人视角。
        if (!g_cCamera.BoolValue)
            return MRES_Ignored;
    }
    else if (!g_bIntroActive || !g_cBorrowPositions.BoolValue)
    {
        // 开场补绑关闭或演出已结束时，不再把被清空的视角改回开场相机。
        g_iCameraForExtra[pThis] = 0;
        return MRES_Ignored;
    }

    if (!IsClientInGame(pThis))
    {
        g_iCameraForExtra[pThis] = 0;
        return MRES_Ignored;
    }

    // SetViewEntity(NULL) 的参数是空指针；直接 DHookGetParam 会抛
    // "Trying to get value for null pointer."，必须先判断空参数。
    bool nullView = DHookIsNullParam(hParams, 1);
    if (!nullView)
    {
        int view = DHookGetParam(hParams, 1);
        if (view == camera)
            return MRES_Ignored;
    }

    // 空视角（NULL）也改回相机；否则闲置/接管/其他系统重设视角时，
    // 额外观看者会被清出相机。
    DHookSetParam(hParams, 1, camera);

    if (g_cDebug.BoolValue)
    {
        PrintToServer("%s 镜头对位保持%s：%s=%d 的视角重置被改回 camera=%d",
                      LOG_TAG, nullView ? "（空视角重定向）" : "",
                      IsFakeClient(pThis) ? "bot" : "玩家", pThis, camera);
    }

    return MRES_ChangedHandled;
}

public MRESReturn Hook_CameraDisable_Post(int pThis)
{
    if (pThis < 1 || pThis >= CAMERA_MIRROR_MAX)
        return MRES_Ignored;

    // 开场相机：L4D2 玩家闲置/接管时 SurvivorReplacement::Restore 会先
    // Disable 旧玩家、再在同帧 Enable 新玩家。不能在这里立刻清理，否则
    // 会把交接误判成开场结束；挂起一帧，等 Enable 钩子确认是交接还是结束。
    int introSlot = FindIntroCamSlot(pThis);
    if (introSlot >= 0)
    {
        // FinishIntro / ReleaseSurvivorPositions 之后收到的 Disable 就是真正结束，
        // 不需要再等 Enable，立即扫描所有观看者并释放。
        if (!g_bIntroActive)
        {
            CleanupIntroCameraViewers(pThis, true);
            if (g_cDebug.BoolValue)
                PrintToServer("%s 开场镜头对位结束：camera=%d 已恢复所有观看者",
                              LOG_TAG, pThis);
            return MRES_Ignored;
        }

        // 开场仍在进行：这可能是 SurvivorReplacement 的交接 Disable。
        // 引擎 Disable 会立刻 EnableControl(true) 当前 m_hPlayer；在等待
        // 同帧 Enable 的间隙先把旧目标/观看者重新锁住，消除攻击窗口。
        int oldTarget = g_iIntroCamOriginal[introSlot];
        SetClientIntroLock(oldTarget, true, pThis);
        for (int i = 1; i <= MaxClients; i++)
        {
            if (IsClientInGame(i) && IsPlayerAlive(i) && GetClientTeam(i) == TEAM_SURVIVOR
                && GetPlayerViewEntity(i) == pThis)
            {
                SetClientIntroLock(i, true, pThis);
            }
        }

        if (!g_bIntroCamPendingCleanup[introSlot])
        {
            g_bIntroCamPendingCleanup[introSlot] = true;
            if (!g_bIntroCamCleanupScheduled)
            {
                g_bIntroCamCleanupScheduled = true;
                RequestFrame(Frame_CheckIntroCameraCleanup);
            }

        }
        return MRES_Ignored;
    }

    // 反向 !role 相机会话：Disable 可能是主人/客人闲置或接管的临时交接，
    // 也可能是演出真正结束（StartMovement 完成自动 Disable / 地图 Disable）。
    // 先挂起一帧；同帧收到 Enable（交接/重设）则恢复配对，没有 Enable 才结束。
    if (g_iRevCamRole[pThis] >= 0 || g_bRevCamPendingCleanup[pThis])
    {
        if (!g_bRevCamPendingCleanup[pThis])
        {
            g_bRevCamPendingCleanup[pThis] = true;
            if (!g_bRevCamCleanupScheduled)
            {
                g_bRevCamCleanupScheduled = true;
                RequestFrame(Frame_CheckReverseCameraCleanup);
            }
        }
    }

    return MRES_Ignored;
}

/**
 * 下一帧补真实相机状态：
 *   1) 按当前存活队伍解析主人/客人（交接时旧方已离开 team 2）；
 *   2) 把不再属于该相机的观看者移出；
 *   3) 用 override Enable 客人，再用 override Enable 主人，保证 m_hPlayer
 *      最终指向主人且所有观看者拥有真实相机状态。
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

        g_iCameraPendingRole[camera] = -1;

        // 相机刚 Disable、正在等待同帧 Enable / 下一帧结束判定的期间，
        // 不要用它旧的排队把相机重新启用。
        if (g_bRevCamPendingCleanup[camera])
            continue;

        if (!IsReverseCameraEnabled())
        {
            RelinquishReverseCameraSession(camera);
            continue;
        }

        if (!IsValidEntity(camera) || role < 0 || role > 3)
        {
            CleanupReverseCameraViewers(camera);
            continue;
        }

        int owner = 0;
        int guest = 0;
        ResolveReverseCameraPair(camera, role, 0, owner, guest);
        if (owner <= 0)
        {
            CleanupReverseCameraViewers(camera);
            continue;
        }
        if (guest == owner || !IsAliveSurvivorClient(guest))
            guest = 0;

        // 把已经不属于“主人/客人”的观看者移出相机。
        for (int i = 1; i <= MaxClients; i++)
        {
            if (!IsClientInGame(i) || i == owner || i == guest)
                continue;
            if (GetPlayerViewEntity(i) != camera)
                continue;
            if (g_iCameraForExtra[i] == camera)
                g_iCameraForExtra[i] = 0;
            g_bCameraCleanup = true;
            ForceResetPlayerCameraView(i);
            g_bCameraCleanup = false;
        }

        SetReverseCameraSession(camera, role, owner, guest);

        g_iCameraOverrideRole = role;
        g_iCameraOverrideOwner = guest;
        if (guest > 0)
        {
            SetVariantString(g_sRoleSelectors[role]);
            AcceptEntityInput(camera, "Enable", 0, 0);
        }

        // 主人最后 Enable：相机 m_hPlayer / m_hTargetEnt 最终指向主人。
        g_iCameraOverrideRole = role;
        g_iCameraOverrideOwner = owner;
        SetVariantString(g_sRoleSelectors[role]);
        AcceptEntityInput(camera, "Enable", 0, 0);

        g_iCameraOverrideRole = -1;
        g_iCameraOverrideOwner = 0;

        if (g_cDebug.BoolValue)
        {
            PrintToServer("%s 镜头对位观看生效（真实相机状态）：camera=%d role=%d 主人=%s=%d 客人=%s=%d",
                          LOG_TAG, camera, role,
                          IsFakeClient(owner) ? "bot" : "玩家", owner,
                          guest > 0 ? (IsFakeClient(guest) ? "bot" : "玩家") : "无", guest);
        }
    }

    g_bCameraEnableGuard = false;
}

/**
 * 反向相机会话 Disable 后一帧内没有收到 Enable：判定为真正结束，
 * 扫描并恢复所有仍查看该相机的客户端，然后清空主人/客人记录。
 */
public void Frame_CheckReverseCameraCleanup()
{
    g_bRevCamCleanupScheduled = false;

    for (int camera = 1; camera < CAMERA_MIRROR_MAX; camera++)
    {
        if (!g_bRevCamPendingCleanup[camera])
            continue;
        g_bRevCamPendingCleanup[camera] = false;

        if (g_iRevCamRole[camera] >= 0)
        {
            CleanupReverseCameraViewers(camera);
            if (g_cDebug.BoolValue)
                PrintToServer("%s 镜头对位结束：camera=%d 已恢复主人/客人的视角/控制/视图模型",
                              LOG_TAG, camera);
        }
        else
        {
            ResetReverseCameraSession(camera);
        }
    }
}

/**
 * Disable 后没有在同帧收到 Enable：判定为真正的相机结束，清理该相机所有观看者。
 * 若只是临时 Disable 交接，HandleIntroCameraHandoff 已清除 pending 标记，
 * 这里不会误清理。
 */
public void Frame_CheckIntroCameraCleanup()
{
    g_bIntroCamCleanupScheduled = false;

    for (int slot = 0; slot < INTRO_CAMERA_SLOTS; slot++)
    {
        if (!g_bIntroCamPendingCleanup[slot])
            continue;

        int camera = g_iIntroCamEntity[slot];
        g_bIntroCamPendingCleanup[slot] = false;

        if (camera > 0 && FindIntroCamSlot(camera) == slot)
        {
            // 真正结束：扫描所有仍在看这台相机的客户端（不只按槽位记录的
            // 目标/额外观看者），避免目标错位或交接遗漏导致某人卡在相机里。
            CleanupIntroCameraViewers(camera, true);
            if (g_cDebug.BoolValue)
                PrintToServer("%s 开场镜头对位结束：camera=%d 已恢复所有观看者",
                              LOG_TAG, camera);
        }
        else
        {
            ClearIntroCamSlot(slot);
        }
    }
}

/**
 * Windows 2243/2155 的 CBasePlayer::ShowViewModel 被 MSVC 内联，没有独立函数。
 * 按 CSurvivorCamera::Disable 内联的同一套逻辑恢复：
 *   2243: viewmodel 对象 player+0x1a44，可见标志 player+0x1acc，对象 vtable = SetViewEntity+0x4B2DF4；
 *   2155: viewmodel 对象 player+0x1a64，可见标志 player+0x1aec，对象 vtable = SetViewEntity+0x497708。
 * 若标志 != 1，调用对象 vtable[0]（thiscall，this=对象，参数=&标志），再置 1。
 * 仅在 ShowViewModel 签名不可用时使用（Windows）；Linux 走 SDKCall。
 */
void RestoreViewModelByObject(int client)
{
    if (!g_bWindowsBuild)
        return;

    Address player = GetEntityAddress(client);
    if (player == Address_Null)
        return;

    if (g_addrSetViewEntity == Address_Null)
        return;

    static const int objOffsets[2] = { 0x1a44, 0x1a64 };
    static const int flagOffsets[2] = { 0x1acc, 0x1aec };
    static const int vtableDeltas[2] = { 0x4B2DF4, 0x497708 }; // 相对 SetViewEntity 地址
    int refAddr = view_as<int>(g_addrSetViewEntity);

    for (int i = 0; i < 2; i++)
    {
        Address obj = player + view_as<Address>(objOffsets[i]);
        Address vtbl = view_as<Address>(LoadFromAddress(obj, NumberType_Int32));
        if (vtbl == Address_Null)
            continue;

        // 用“对象 vtable 相对 SetViewEntity 的固定偏移”精确识别 2243/2155 布局，
        // 避免在错误版本上按错误偏移读取/调用。
        if (view_as<int>(vtbl) - refAddr != vtableDeltas[i])
            continue;

        Address flag = player + view_as<Address>(flagOffsets[i]);
        if (LoadFromAddress(flag, NumberType_Int8) == 1)
            return;

        Address fn = view_as<Address>(LoadFromAddress(vtbl, NumberType_Int32));
        if (fn == Address_Null)
            return;

        // 仅当虚函数地址落在 server 模块内（与 SetViewEntity 相距 16MB 内）才调用。
        int fnAddr = view_as<int>(fn);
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
            PrintToServer("%s 镜头恢复使用视图模型对象回退（Windows ShowViewModel 内联，布局=%s）",
                          LOG_TAG, i == 0 ? "2243" : "2155");
        return;
    }

    if (g_cDebug.BoolValue)
        PrintToServer("%s 视图模型对象布局未识别，跳过回退恢复", LOG_TAG);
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

    g_iIntroLockCamera[client] = 0;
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
 * 与 Windows 2243/2155 GetCharacterDisplayName 内部映射一致。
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

// 开场同角色共用相机补绑：归属 dual_targets + borrow_positions，不受 camera 开关影响。
bool IsIntroCameraBindEnabled()
{
    return (IsActive() && g_cDualTargets.BoolValue && g_cBorrowPositions.BoolValue);
}

// 非开场反向 !role 相机主人/客人会话：归属 dual_targets + camera。
bool IsReverseCameraEnabled()
{
    return (IsActive() && g_cDualTargets.BoolValue && g_cCamera.BoolValue);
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

    // 摄像机对位：Frame_ApplyCameraMirror 内部 Enable 时，一次性把目标指向对位生还者。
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
    // 地图通常在同一帧紧接着触发 info_survivor_position → SetViewControl。
    // 给开场相机绑定留一个短窗口，避免误接管其他场景的正常相机 Enable。
    g_fIntroCameraWindow = GetGameTime() + 5.0;
    g_bIntroActive = true;
    g_bIntroFinishFallbackScheduled = false;
    g_iIntroEndSeq++;
    g_iIntroKnownCamCount = 0;
}

public void L4D_OnForceSurvivorPositions()
{
    if (g_iForcePositionsDepth > 0)
        g_iForcePositionsDepth--;
    g_fForcePositionsDeadline = 0.0;
}

/**
 * Left4DHooks 的 CDirector::OnFinishIntro Post 回调：这是引擎层面上
 * “开场演出结束”的权威事件。标记开场结束，并留一个很短的兜底清理定时器，
 * 防止地图没有触发 ReleaseSurvivorPositions 时残留相机观看者。
 */
public void L4D_OnFinishIntro()
{
    if (!g_bActiveMap)
        return;

    g_bIntroActive = false;
    g_fIntroCameraWindow = 0.0;

    if (!g_bIntroFinishFallbackScheduled)
    {
        g_bIntroFinishFallbackScheduled = true;
        CreateTimer(0.35, Timer_IntroFinishFallback, g_iIntroEndSeq);
    }

    if (g_cDebug.BoolValue)
        PrintToServer("%s 收到 L4D_OnFinishIntro：标记开场结束", LOG_TAG);
}

public Action Timer_IntroFinishFallback(Handle timer, any seq)
{
    g_bIntroFinishFallbackScheduled = false;
    if (!g_bActiveMap || seq != g_iIntroEndSeq)
        return Plugin_Stop;

    int cleaned = CleanupAllIntroCamerasAndUnlock();
    if (g_cDebug.BoolValue && cleaned > 0)
        PrintToServer("%s 开场结束兜底清理：清理 %d 个观看者", LOG_TAG, cleaned);
    return Plugin_Stop;
}

/**
 * Left4DHooks 的 CDirector::OnReleaseSurvivorPositions 回调：站位/演出已结束。
 * 立即清理所有开场相机观看者并解除本插件为交接加的控制锁，确保不会有人
 * 卡在已结束的相机视角里。
 */
public void L4D_OnReleaseSurvivorPositions()
{
    if (!g_bActiveMap)
        return;

    g_bIntroActive = false;
    g_fIntroCameraWindow = 0.0;

    int cleaned = CleanupAllIntroCamerasAndUnlock();

    // Release 后同帧可能还有迟到的 Enable（例如正在进行的玩家/Bot 交接）；
    // 留一个短兜底，避免刚清理完又被重新塞进相机。
    if (!g_bIntroFinishFallbackScheduled)
    {
        g_bIntroFinishFallbackScheduled = true;
        CreateTimer(0.35, Timer_IntroFinishFallback, g_iIntroEndSeq);
    }

    if (g_cDebug.BoolValue && cleaned > 0)
        PrintToServer("%s 收到 L4D_OnReleaseSurvivorPositions：清理 %d 个观看者", LOG_TAG, cleaned);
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
