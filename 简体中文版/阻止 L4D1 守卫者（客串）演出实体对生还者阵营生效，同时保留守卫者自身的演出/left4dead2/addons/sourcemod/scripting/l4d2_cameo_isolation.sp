/**
 * ============================================================================
 *  [L4D2] 客串隔离（Cameo Isolation）
 * ============================================================================
 *
 * 作者      ：DeepSeek | Easy
 * 版本      ：1.1.3
 * 依赖      ：dhooks
 *
 * ----------------------------------------------------------------------------
 *  为什么需要这个插件
 * ----------------------------------------------------------------------------
 *  L4D2 的 The Passing 客串系统会生成 Bill / Zoey / Louis / Francis，
 *  并把这些"守卫者"角色摆到剧情站位上做定格演出。
 *
 *  当服务器把这些角色开放给生还者玩家扮演时，客串系统会用
 *  "GetPlayerByCharacter()" 找到正在扮演该角色的**生还者**，把他当成
 *  演出对象：传送、禁止操作、甚至定格成剧情姿势。
 *
 *  本插件把"演出用实体"与"生还者阵营"隔离开：
 *    · 生还者（队伍 2，含 Bot）→ 不受客串演出影响
 *    · 守卫者 / 客串 Bot（队伍 4）→ 演出完整保留
 *
 * ----------------------------------------------------------------------------
 *  工作机制（按拦截点）
 * ----------------------------------------------------------------------------
 *  ⓪ 动态客串上下文（1.1.x 核心）
 *       引擎 CTerrorPlayer::GetPlayerByCharacter 只按 m_survivorCharacter
 *       顺序找第一个匹配玩家，不区分 team 2 / team 4。地图一旦同时存在
 *       同角色的生还者和守卫者，!zoey 往往会选中生还者。
 *
 *       本插件不再用“地图世代 → 所有 L4D1 选择器都拦”的一刀切逻辑，而是
 *       维护按角色的动态上下文，满足以下任一即视为客串演出：
 *         · CL4D1SurvivorSpawn::InputSpawnSurvivor 执行过（读 m_character）
 *         · 当前存在同角色 team 4 守卫者
 *         · 地图中存在该角色 info_l4d1_survivor_spawn（静态或中途创建）
 *       三者都没有时，视为三方图把 L4D1 角色名当普通生还者选择器 → 放行。
 *       SpawnSurvivor 实体可在中途由模板/脚本创建（用 OnEntityCreated 跟踪），
 *       不能只在开局扫描；而“实体存在但尚未触发/已触发后守卫者不在场”时，
 *       保留客串上下文可以避免地图清理输出（如 c6m3_port 开局的 !zoey Kill）
 *       误伤 team 2 的 L4D1 生还者。
 *
 *  ① 客串出生   CL4D1SurvivorSpawn::InputSpawnSurvivor
 *       AddSurvivorBot(ch)                     生成守卫者角色（队伍 4）
 *       GetPlayerByCharacter(ch) → Teleport    若角色被生还者占用，会把人传走
 *       → 执行期间让 GetPlayerByCharacter 只返回队伍 4 守卫者，并拦截对
 *         生还者的 Teleport（不阻止 Bot 生成）；同时记录该角色进入客串上下文
 *
 *  ② 选择器入口 CGlobalEntityList::FindEntityProcedural
 *       （FindEntityByName 对 ! 名字最终转到此；直接调用 Procedural 也会经过）
 *       地图实体输出、point_viewcontrol_survivor Enable 参数等解析
 *       !zoey/!louis/!francis 时：
 *         · 客串上下文 + 有守卫者 → 返回守卫者
 *         · 客串上下文 + 守卫者已不在场 → 返回 NULL（绝不回落 team 2）
 *         · 无客串上下文 → 放行，由原生找到 team 2 生还者
 *       只拦截地图选择器入口，不改全局 GetPlayerByCharacter，避免影响
 *       CItemDefibrillator、导演、死亡模型等直接按角色查玩家的引擎逻辑。
 *
 *  ③ 摆位咽喉   CTerrorPlayer::SetPlayerPositionEntity
 *       Teleport(站位坐标) / EnableControl(false) / flags |= 0x77B
 *       → 客串上下文 + 客串站位 + 生还者阵营时跳过整个函数
 *
 *  ④ 站位输入   CTerrorPlayer::InputTeleportToSurvivorPosition
 *       SetPlayerPositionEntity(站位)          见 ③
 *       SetCustomSequence(站位动画)             定格 pose
 *       → 客串上下文内的 team 2 输入：客串站位名则跳过并补发同角色守卫者；
 *         非客串站位名放行（可能是槽位插件/三方图对 team 2 的传送）；
 *         无客串上下文直接放行
 *
 *  ⑤ 解除站位   CTerrorPlayer::InputReleaseFromSurvivorPosition
 *       → 客串上下文内的 team 2 输入跳过并补发守卫者；无上下文放行
 *
 *  ⑥ 清理输入   CBaseEntity::InputKill
 *       → 客串上下文内的 team 2 被命中时拦下，并同帧踢掉同角色守卫者；
 *         无上下文放行（允许地图正常清理 team 2 的 L4D1 角色）
 *
 *  ⑦ 无名站位   info_survivor_position
 *       → 清理没有 targetname / SurvivorName 的站位，保留有名字的站位
 *         2243 的 SurvivorName 实际 datamap 字段名是 m_iszSurvivorName；
 *         1.1.2 修正读取（之前误读 m_survivorName，会删掉只有 SurvivorName
 *         的开局站位，导致 saltwell_3_d 团灭重启后站位异常）。
 *
 *  客串上下文按角色记录、整张地图持续有效，因此出生很久后的电梯/结局
 *  传送同样能被识别；守卫者被移除后也不会回落误伤 team 2。
 *
 * ----------------------------------------------------------------------------
 *  判定条件
 * ----------------------------------------------------------------------------
 *  1. 不读取地图原始世代，也不依赖 Left4DHooks；实际拦截只按角色级动态证据，
 *       因此不受地图世代接口时序限制，地图初始清理输出也能立即生效。
 *
 *  2. 角色级（实际判据）：该 L4D1 角色是否进入客串上下文
 *       回退顺序：SpawnSurvivor 已触发 → team 4 守卫者在场 → 地图存在
 *       info_l4d1_survivor_spawn 实体。
 *       是 → 选择器与输入优先/只作用于 team 4 守卫者
 *       否 → L4D1 角色名视为普通生还者选择器，放行 team 2
 *
 * ----------------------------------------------------------------------------
 *  CVar
 * ----------------------------------------------------------------------------
 *  l4d2_cameo_enable                  0/1   总开关（默认 1）
 *  l4d2_cameo_debug                   0/1   调试日志开关（默认 0）
 *  l4d2_cameo_clean_unnamed_positions 0/1   清理无名 info_survivor_position（默认 1）
 *  l4d2_cameo_spawn_entity_hint       0/1   把 info_l4d1_survivor_spawn 当客串上下文提示（默认 1）
 *  l4d2_cameo_selector_mapping        0/1   地图 !L4D1 选择器定向到守卫者（默认 1；排查可关）
 *
 * ----------------------------------------------------------------------------
 *  开发笔记（实现时踩过的坑，改动前请先读）
 * ----------------------------------------------------------------------------
 *  1) !zoey / !louis / !francis / !bill 不是 targetname
 *       CGlobalEntityList::FindEntityProcedural 会走
 *       GetCharacterFromName → CTerrorPlayer::GetPlayerByCharacter，
 *       返回"当前扮演该角色的玩家/Bot"。清 targetname 不会有效果。
 *
 *  2) CBaseEntity::Teleport 的 origin 参数可能不是合法指针
 *       用 DHookParam.GetVector 解引用会直接崩服。
 *       → 本插件的 Teleport 回调不读取任何参数。
 *
 *  3) CDirector 不是实体（是全局单例）
 *       若要挂钩 CDirector 系列函数必须用 ThisPointer_Address；
 *       用 ThisPointer_CBaseEntity 会把它当实体取索引 → 崩溃。
 *       → 本插件不挂钩任何 CDirector 函数。
 *
 *  4) DHookAddParam 必须在 DHookEnableDetour 之前调用
 *       顺序反了会报 "Invalid param number 1 max params is 0"。
 *
 *  5) SetPlayerPositionEntity(player, NULL) 是合法调用（解除站位）
 *       读取参数前必须用 DHookIsNullParam 判空。
 *
 *  6) 不要在"站位实体"层面取消 pose
 *       该层拿不到受害者阵营，会把守卫者（队伍 4）的 pose 一并取消。
 *       必须在"玩家实体"层面拦截。
 *
 *  7) Windows 的 InputReleaseFromSurvivorPosition 有一个 inputdata_t& 参数
 *       按 0 个参数注册会让 DHooks 找不到返回地址。
 *
 *  8) 使用引擎完整的 ReleaseFromSurvivorPosition 输入
 *       它会同时执行 SetPlayerPositionEntity(NULL) 与 CancelCustomSequence()；
 *       只调用 SetPlayerPositionEntity 会让守卫者停在定格姿势。
 *
 *  9) InputKill 也会被 RemoveEntity 用于非客户端实体
 *       调用 IsClientInGame() 前必须先检查 1 <= entity <= MaxClients。
 *
 *  10) CTerrorPlayer::GetPlayerByCharacter 不区分阵营
 *       它按客户端槽位顺序找第一个 m_survivorCharacter 匹配者；队 2 的
 *       L4D1 生还者可能排在队 4 守卫者之前。因此地图选择器必须在
 *       FindEntityProcedural 层按客串上下文定向，不能假设引擎自己会选守卫者。
 *
 *  11) 不要在出生窗口之外全局替换 GetPlayerByCharacter
 *       CItemDefibrillator、导演(JoinNewPlayer/TakeOver/SwapTeams)、
 *       CSurvivorDeathModel、GoAwayFromKeyboard 等会直接按角色查玩家；
 *       全局替换可能把队 2 的 L4D1 生还者误判成守卫者。
 *
 *  12) info_l4d1_survivor_spawn 不保证开局存在、也不代表已触发
 *       模板/脚本可在地图中途创建它；同时未触发的占位实体也可能一直存在。
 *       本插件同时使用：OnEntityCreated/SpawnPost 跟踪该实体（读 m_character，
 *       失败退回 targetname）、记录 SpawnSurvivor 事件、扫描实际 team 4 守卫者。
 *       实体存在但未触发/守卫者已不在场时保守视为客串上下文，避免开局清理
 *       输出（c6m3_port 的 !zoey/!francis/!louis Kill）误伤 team 2。
 *
 *  13) 对 InputTeleport 的 Pre 拦截返回 Supercede 后，其他插件挂在该函数的
 *       Post 钩子仍可能执行；所以槽位镜像这类 Post 观察者必须自己判断
 *       “输入是否实际执行/是否客串目标”，不能把当前坐标当作已传送落点。
 *
 *  14) 不调用 L4D2_GetSurvivorSetMap
 *       地图世代在本插件里完全不使用，实际拦截完全依赖动态客串证据
 *       （SpawnSurvivor / team 4 守卫者 / info_l4d1_survivor_spawn）。
 *       该原生依赖 Left4DHooks 地图地址就绪；Left4DHooks 未就绪或缺失时
 *       调用会抛异常并打断回调，因此 1.1.3 起完全移除该调用与依赖。
 *
 *  15) 不要在 DHooks 回调里调用 FindEntityByClassname 扫实体
 *       本插件把 info_l4d1_survivor_spawn 的扫描放在 OnEntityCreated、
 *       OnMapStart、OnPluginStart，并用 g_bCameoChar 缓存；
 *       选择器/输入回调只读缓存与客户端状态，避免重入实体查询。
 *       同时，槽位镜像已 detour FindEntityByName，本插件改挂
 *       FindEntityProcedural，避免两个插件对同一函数套多层 detour。
 *
 * ----------------------------------------------------------------------------
 *  兼容性
 * ----------------------------------------------------------------------------
 *  本插件用到的签名以 2243 服务端版本为准；Linux 依赖符号，Windows 带签名。
 *  gamedata 需包含 FindEntityProcedural 的 Functions 配置（1.1.x 新增）。
 *  inputdata_t 的字段偏移（+8 / +24）按 2243 实现，跨版本需重新验证。
 * ============================================================================
 */

#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <dhooks>
#include <sdktools>
#include <sdkhooks>

#define PLUGIN_VERSION "1.1.3"

#define LOG_TAG        "[CameoIsolation]"
#define TEAM_SURVIVOR  2
#define TEAM_GUARDIAN 4

ConVar g_cEnable;
ConVar g_cDebug;
ConVar g_cCleanPositions;
ConVar g_cSpawnHint;
ConVar g_cSelectorMapping;

Handle g_hDH_SpawnSurvivor;        // ① 客串出生
Handle g_hDH_Teleport;             // ② 出生内部的坐标写入
Handle g_hDH_SetPositionEntity;    // ③ 摆位咽喉
Handle g_hDH_InputTeleport;        // ④ 站位输入
Handle g_hDH_InputRelease;         // ⑤ 解除站位输入
Handle g_hDH_GetPlayerByCharacter;  // 角色 → 实体判据
Handle g_hDH_InputKill;             // ⑥ 清理输入（生还者挡住时补守卫者）
Handle g_hDH_FindEntityProcedural;  // 地图 !角色名 选择器入口（FindEntityByName 对 ! 最终转到此）

bool   g_bInCameoSpawn;    // 正在执行 InputSpawnSurvivor

// 本图已触发过 SpawnSurvivor / 已出现过的守卫者角色（4..7）。
// 不依赖地图开局就存在 info_l4d1_survivor_spawn（可被模板/脚本中途创建），
// 用来区分：
//   · 客串地图的 L4D1 选择器 → 目标应为队伍 4 守卫者；
//   · 三方图把 L4D1 角色名当普通生还者选择器 → 没有客串上下文，放行 team 2。
bool   g_bCameoChar[8];

// 无名 info_survivor_position 清理：
// 这些位置没有 targetname / SurvivorName，常用于普通生还者出生；
// 客串地图把大量无名位置散落在地图各处时，L4D1 额外生还者会被生成到这些位置。

// InputSpawnSurvivor 期间只让 GetPlayerByCharacter 看到守卫者（队伍 4）。
bool   g_bFilterGetPlayerByCharacter;
public Plugin myinfo =
{
    name        = "[L4D2] Cameo Isolation",
    author      = "DeepSeek | Easy",
    description = "阻止 L4D1 守卫者（客串）演出实体对生还者阵营生效，同时保留守卫者自身的演出",
    version     = PLUGIN_VERSION,
    url         = ""
};

public void OnPluginStart()
{
    g_cEnable = CreateConVar("l4d2_cameo_enable", "1",
                             "=== 总开关（0：关闭 | 1：开启） === ", FCVAR_NOTIFY, true, 0.0, true, 1.0);

    g_cDebug  = CreateConVar("l4d2_cameo_debug", "0",
                             "=== 调试日志（0：关闭 | 1：开启） === ", FCVAR_NOTIFY, true, 0.0, true, 1.0);

    g_cCleanPositions = CreateConVar("l4d2_cameo_clean_unnamed_positions", "1",
                                     "=== 清理无名的 info_survivor_position（0：关闭 | 1：开启） === ",
                                     FCVAR_NOTIFY, true, 0.0, true, 1.0);

    g_cSpawnHint = CreateConVar("l4d2_cameo_spawn_entity_hint", "1",
                                "=== 把地图中的 info_l4d1_survivor_spawn 实体当作客串上下文提示（0：仅看实际 SpawnSurvivor/守卫者 | 1：开启） === ",
                                FCVAR_NOTIFY, true, 0.0, true, 1.0);

    g_cSelectorMapping = CreateConVar("l4d2_cameo_selector_mapping", "1",
                                      "=== 是否在 FindEntityProcedural 把 !L4D1 选择器定向到守卫者（0：关闭，仅保留输入拦截/补发，用于排查） === ",
                                      FCVAR_NOTIFY, true, 0.0, true, 1.0);

    AutoExecConfig(true, "l4d2_cameo_isolation");

    GameData hGd = new GameData("l4d2_cameo_isolation");
    if (hGd == null)
    {
        LogError("%s gamedata 加载失败", LOG_TAG);
        return;
    }

    g_hDH_SpawnSurvivor = MakeHook(hGd, "CL4D1SurvivorSpawn::InputSpawnSurvivor",
                                   Hook_SpawnSurvivor, false, 1);
    if (g_hDH_SpawnSurvivor != null
        && !DHookEnableDetour(g_hDH_SpawnSurvivor, true, Hook_SpawnSurvivorPost))
    {
        LogError("%s 启用 Post 失败：InputSpawnSurvivor", LOG_TAG);
    }

    g_hDH_Teleport          = MakeHook(hGd, "CBaseEntity::Teleport",
                                       Hook_Teleport, false, 3);
    g_hDH_SetPositionEntity = MakeHook(hGd, "CTerrorPlayer::SetPlayerPositionEntity",
                                       Hook_SetPositionEntity, true);
    g_hDH_InputTeleport     = MakeHook(hGd, "CTerrorPlayer::InputTeleportToSurvivorPosition",
                                       Hook_InputTeleport, false, 0, true);
    g_hDH_InputRelease      = MakeHook(hGd, "CTerrorPlayer::InputReleaseFromSurvivorPosition",
                                       Hook_InputRelease, false, 0, true, true);
    g_hDH_GetPlayerByCharacter = MakeReturnHook(hGd, "CTerrorPlayer::GetPlayerByCharacter",
                                                Hook_GetPlayerByCharacter);
    g_hDH_InputKill = MakeHook(hGd, "CBaseEntity::InputKill",
                               Hook_InputKill, false, 0, true, true);

    // 地图输出目标、point_viewcontrol_survivor Enable 参数等解析 !zoey/!louis/!francis
    // 的统一入口。只在有客串上下文时把 L4D1 选择器定向到 team 4；无上下文时放行。
    g_hDH_FindEntityProcedural = DHookCreateFromConf(hGd, "CGlobalEntityList::FindEntityProcedural");
    if (g_hDH_FindEntityProcedural == null)
    {
        LogError("%s 找不到函数配置：CGlobalEntityList::FindEntityProcedural", LOG_TAG);
    }
    else if (!DHookEnableDetour(g_hDH_FindEntityProcedural, false, Hook_FindEntityProcedural_Pre))
    {
        LogError("%s 启用 FindEntityProcedural Pre 失败", LOG_TAG);
        g_hDH_FindEntityProcedural = null;
    }

    delete hGd;

    // 插件在地图运行中手动加载时，OnMapStart 已经过去，补一次扫描。
    if (CleanupEnabled())
        CreateTimer(1.0, Timer_CleanUnnamedPositions, _, TIMER_FLAG_NO_MAPCHANGE);

    ResetCameoState();
    MarkGuardianCharacters();
    MarkSpawnEntities();
}

public void OnPluginEnd()
{
    if (g_hDH_SpawnSurvivor != null)
    {
        DHookDisableDetour(g_hDH_SpawnSurvivor, false, Hook_SpawnSurvivor);
        DHookDisableDetour(g_hDH_SpawnSurvivor, true, Hook_SpawnSurvivorPost);
    }

    if (g_hDH_Teleport != null)
        DHookDisableDetour(g_hDH_Teleport, false, Hook_Teleport);

    if (g_hDH_SetPositionEntity != null)
        DHookDisableDetour(g_hDH_SetPositionEntity, false, Hook_SetPositionEntity);

    if (g_hDH_InputTeleport != null)
        DHookDisableDetour(g_hDH_InputTeleport, false, Hook_InputTeleport);

    if (g_hDH_InputRelease != null)
        DHookDisableDetour(g_hDH_InputRelease, false, Hook_InputRelease);

    if (g_hDH_GetPlayerByCharacter != null)
        DHookDisableDetour(g_hDH_GetPlayerByCharacter, false, Hook_GetPlayerByCharacter);

    if (g_hDH_InputKill != null)
        DHookDisableDetour(g_hDH_InputKill, false, Hook_InputKill);

    if (g_hDH_FindEntityProcedural != null)
        DHookDisableDetour(g_hDH_FindEntityProcedural, false, Hook_FindEntityProcedural_Pre);
}

bool CleanupEnabled()
{
    return g_cEnable.BoolValue && g_cCleanPositions.BoolValue;
}

public void OnMapStart()
{
    g_bFilterGetPlayerByCharacter = false;
    g_bInCameoSpawn = false;
    ResetCameoState();
    // 若出生点/守卫者实体在 OnMapStart 之前已生成，先恢复缓存标志；
    // 之后再生成的由 OnEntityCreated/SpawnPost 继续标记。
    MarkGuardianCharacters();
    MarkSpawnEntities();

    // 客串地图的无名 info_survivor_position 会在开局/中途导致
    // 额外生还者生成到地图各处；等实体初始化完成后清理。
    if (CleanupEnabled())
        CreateTimer(0.2, Timer_CleanUnnamedPositions, _, TIMER_FLAG_NO_MAPCHANGE);
}

public void OnMapEnd()
{
    // 地图切换/卸载时清空客串上下文与出生窗口标记，避免旧地图的状态
    // 在实体清理过程中继续触发选择器映射或输入补发。
    g_bFilterGetPlayerByCharacter = false;
    g_bInCameoSpawn = false;
    ResetCameoState();
}

/**
 * 游戏中途由 point_template / 其它实体创建站位或守卫者出生点时，
 * SpawnPost 后立即记录/检查。
 */
public void OnEntityCreated(int entity, const char[] classname)
{
    if (StrEqual(classname, "info_l4d1_survivor_spawn", false))
    {
        SDKHook(entity, SDKHook_SpawnPost, OnL4D1SpawnEntitySpawnPost);
        return;
    }

    if (!CleanupEnabled())
        return;

    if (!StrEqual(classname, "info_survivor_position", false))
        return;

    SDKHook(entity, SDKHook_SpawnPost, OnUnnamedPositionSpawnPost);
}

public void OnL4D1SpawnEntitySpawnPost(int entity)
{
    if (!g_cSpawnHint.BoolValue)
        return;

    int charType = GetCameoCharacterFromSpawnEntity(entity);
    if (charType >= 4 && charType <= 7)
    {
        MarkCameoCharacter(charType);
        if (g_cDebug.BoolValue)
            PrintToServer("%s 发现 SpawnSurvivor 实体 ent=%d → char=%d（标记客串上下文）",
                          LOG_TAG, entity, charType);
    }
}

public void OnUnnamedPositionSpawnPost(int entity)
{
    if (!CleanupEnabled())
        return;

    if (entity <= 0 || entity >= GetMaxEntities() || !IsValidEntity(entity))
        return;

    RemoveIfUnnamedPosition(entity);
}

public Action Timer_CleanUnnamedPositions(Handle timer)
{
    if (!CleanupEnabled())
        return Plugin_Stop;

    for (int entity = 1; entity < GetMaxEntities(); entity++)
    {
        if (!IsValidEntity(entity))
            continue;

        char classname[64];
        if (!GetEntityClassname(entity, classname, sizeof(classname)))
            continue;

        if (!StrEqual(classname, "info_survivor_position", false))
            continue;

        RemoveIfUnnamedPosition(entity);
    }

    return Plugin_Stop;
}

/**
 * 只清理没有 targetname / SurvivorName 的 info_survivor_position。
 * 有名字的起点、客串站位、救援/生存/清道夫站位全部保留。
 */
void RemoveIfUnnamedPosition(int entity)
{
    if (!IsValidEntity(entity))
        return;

    char classname[64];
    if (!GetEntityClassname(entity, classname, sizeof(classname)))
        return;

    if (!StrEqual(classname, "info_survivor_position", false))
        return;

    char targetname[128];
    targetname[0] = '\0';

    if (HasEntProp(entity, Prop_Data, "m_iName"))
        GetEntPropString(entity, Prop_Data, "m_iName", targetname, sizeof(targetname));

    if (targetname[0] != '\0')
        return;

    char survivorName[128];
    survivorName[0] = '\0';

    // 2243 的 DT_SurvivorPosition 实际字段名是 m_iszSurvivorName（不是
    // m_survivorName/m_SurvivorName）。saltwell_3_d 等地图的开局站位只写
    // SurvivorName、不写 targetname；之前读不到该字段，会把它们误当无名站位删除，
    // 导致团灭重启后地图无法把生还者放回开局位置，甚至误入后续演出。
    if (HasEntProp(entity, Prop_Data, "m_iszSurvivorName"))
    {
        GetEntPropString(entity, Prop_Data, "m_iszSurvivorName", survivorName, sizeof(survivorName));
    }
    else if (HasEntProp(entity, Prop_Data, "m_survivorName"))
    {
        GetEntPropString(entity, Prop_Data, "m_survivorName", survivorName, sizeof(survivorName));
    }
    else if (HasEntProp(entity, Prop_Data, "m_SurvivorName"))
    {
        GetEntPropString(entity, Prop_Data, "m_SurvivorName", survivorName, sizeof(survivorName));
    }

    if (survivorName[0] != '\0')
        return;

    if (g_cDebug.BoolValue)
    {
        float origin[3];
        GetEntPropVector(entity, Prop_Data, "m_vecOrigin", origin);
        PrintToServer("%s 清理无名站位 ent=%d origin=%.1f %.1f %.1f",
                      LOG_TAG, entity, origin[0], origin[1], origin[2]);
    }

    AcceptEntityInput(entity, "Kill");
}

void ResetCameoState()
{
    for (int i = 0; i < 8; i++)
        g_bCameoChar[i] = false;
}

void MarkCameoCharacter(int charType)
{
    if (charType >= 4 && charType <= 7)
        g_bCameoChar[charType] = true;
}

/**
 * 扫描并记录当前在场的队伍 4 守卫者角色。
 * 除了 SpawnSurvivor 正常路径外，也能覆盖模板/脚本延迟生成、插件中途加载等情况。
 */
void MarkGuardianCharacters()
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || GetClientTeam(i) != TEAM_GUARDIAN)
            continue;

        if (HasEntProp(i, Prop_Send, "m_survivorCharacter"))
            MarkCameoCharacter(GetEntProp(i, Prop_Send, "m_survivorCharacter"));
    }
}

/**
 * 读取 info_l4d1_survivor_spawn 的目标角色。
 * 优先读 datamap m_character；读不到时退回 targetname（bill/zoey/francis/louis）。
 */
int GetCameoCharacterFromSpawnEntity(int entity)
{
    if (entity <= 0 || !IsValidEntity(entity))
        return -1;

    int charType = -1;
    if (HasEntProp(entity, Prop_Data, "m_character"))
        charType = GetEntProp(entity, Prop_Data, "m_character");

    if (charType >= 4 && charType <= 7)
        return charType;

    char name[64];
    name[0] = '\0';
    if (HasEntProp(entity, Prop_Data, "m_iName"))
        GetEntPropString(entity, Prop_Data, "m_iName", name, sizeof(name));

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

/**
 * 记录地图中所有 info_l4d1_survivor_spawn 实体的角色。
 * 即使 SpawnSurvivor 尚未触发，这些实体也说明本地图准备演出该 L4D1 角色；
 * 用于保护开局/中段的 !zoey 清理输出，避免在守卫者生成前误伤 team 2。
 */
void MarkSpawnEntities()
{
    if (!g_cSpawnHint.BoolValue)
        return;

    int entity = -1;
    while ((entity = FindEntityByClassname(entity, "info_l4d1_survivor_spawn")) != -1)
    {
        int charType = GetCameoCharacterFromSpawnEntity(entity);
        if (charType >= 4 && charType <= 7)
            MarkCameoCharacter(charType);
    }
}

/**
 * 该 team 2 生还者是否处于客串上下文：
 *   · 本图曾经触发过该角色的 SpawnSurvivor；或
 *   · 本图存在该角色的 info_l4d1_survivor_spawn（提示）；或
 *   · 当前存在同角色 team 4 守卫者。
 * 都没有时，地图的 L4D1 角色名只是普通生还者选择器（三方图），应放行。
 * 注意：这里只查缓存标志，不在 DHooks 回调里扫描实体列表，避免重入实体查询。
 */
bool HasCameoContextForClient(int client)
{
    if (!IsSurvivorClient(client))
        return false;

    if (!HasEntProp(client, Prop_Send, "m_survivorCharacter"))
        return false;

    int charType = GetEntProp(client, Prop_Send, "m_survivorCharacter");
    if (charType < 4 || charType > 7)
        return false;

    if (g_bCameoChar[charType])
        return true;

    if (FindGuardianByCharacter(charType) > 0)
    {
        MarkCameoCharacter(charType);
        return true;
    }

    return false;
}

/**
 * 创建并启用 detour
 *
 * @param hasEntityParam true = 目标函数有 1 个 CBaseEntity 参数（站位实体）
 * @param intParams      追加声明的普通 int / 指针参数数量
 * @param objectPtrParam true = 追加一个 inputdata_t& 的 ObjectPtr 参数
 * @param optional       true = 签名缺失时不按错误记录
 *
 * 本插件的回调都不读取 vector 指针，避免无效指针导致崩溃；
 * 因此 vector 参数按普通 int 声明，只有实际要读取的 inputdata_t& 才用 ObjectPtr。
 */
Handle MakeHook(GameData hGd, const char[] sigName, DHookCallback cb, bool hasEntityParam, int intParams = 0, bool objectPtrParam = false, bool optional = false)
{
    Handle h = DHookCreateDetour(Address_Null, CallConv_THISCALL, ReturnType_Void,
                                 ThisPointer_CBaseEntity);
    if (h == null || !DHookSetFromConf(h, hGd, SDKConf_Signature, sigName))
    {
        if (!optional)
            LogError("%s 找不到签名：%s", LOG_TAG, sigName);
        else if (g_cDebug.BoolValue)
            PrintToServer("%s 可选签名缺失：%s", LOG_TAG, sigName);

        return null;
    }

    // ★ 必须在 EnableDetour 之前登记参数；
    //   参数数量必须与原函数一致，否则 DHooks 无法定位返回地址。
    if (hasEntityParam)
        DHookAddParam(h, HookParamType_CBaseEntity);
    if (objectPtrParam)
        DHookAddParam(h, HookParamType_ObjectPtr);
    for (int i = 0; i < intParams; i++)
        DHookAddParam(h, HookParamType_Int);

    if (!DHookEnableDetour(h, false, cb))
    {
        LogError("%s 启用失败：%s", LOG_TAG, sigName);
        return null;
    }

    if (g_cDebug.BoolValue)
        PrintToServer("%s 已挂钩 %s", LOG_TAG, sigName);

    return h;
}

// ============================================================================
// ① 客串出生：打瞬时标记（不拦截 → 守卫者角色照常生成，演出保留）
// ============================================================================
/**
 * 静态 cdecl、返回 int 的 detour（GetPlayerByCharacter）。
 * 与 MakeHook 的 thiscall/void 分开，避免参数/返回类型不匹配。
 */
Handle MakeReturnHook(GameData hGd, const char[] sigName, DHookCallback cb)
{
    Handle h = DHookCreateDetour(Address_Null, CallConv_CDECL, ReturnType_Int,
                                 ThisPointer_Ignore);
    if (h == null || !DHookSetFromConf(h, hGd, SDKConf_Signature, sigName))
    {
        LogError("%s 找不到签名：%s", LOG_TAG, sigName);
        return null;
    }

    DHookAddParam(h, HookParamType_Int);

    if (!DHookEnableDetour(h, false, cb))
    {
        LogError("%s 启用失败：%s", LOG_TAG, sigName);
        return null;
    }

    return h;
}

/**
 * 把地图 !角色名 选择器解析成 L4D1 角色枚举（4..7）。
 * 只处理 L4D1 四个角色；!self/!activator/... 与 L4D2 角色名返回 -1。
 */
int GetL4D1CharacterFromSelector(const char[] name)
{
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

/**
 * 地图输出目标、point_viewcontrol_survivor Enable 参数等解析 !zoey/!louis/!francis
 * 时：FindEntityByName 对 ! 名字最终会转到 CGlobalEntityList::FindEntityProcedural；
 * 直接调用 FindEntityProcedural 的引擎逻辑也会经过这里。
 *
 * 这里挂在 FindEntityProcedural 而不是 FindEntityByName：
 *   · 槽位镜像插件已经 detour 了 FindEntityByName；两个插件从不同 gamedata
 *     对同一函数套两层 Function detour 容易踩 DHooks 多 detour/Supercede 的坑；
 *   · 挂在 ! 名字真正解析的最终入口，同样覆盖地图输出与镜头，也覆盖直接调用者。
 *
 * 客串上下文成立（本图触发过同角色 SpawnSurvivor、存在过守卫者、或存在该角色
 * info_l4d1_survivor_spawn 提示）：
 *   · 存在守卫者 → 返回守卫者（传送、镜头、SetGlow、Speak、Kill 等都命中守卫者）；
 *   · 曾进入客串上下文但守卫者当前不在场 → 返回 NULL，绝不回落去命中 team 2。
 * 没有客串上下文：
 *   · 放行，由原生逻辑找到 team 2 的 L4D1 生还者（三方图把 L4D1 名当普通选择器）。
 *
 * 不在 GetPlayerByCharacter 做全局替换：CItemDefibrillator、导演、死亡模型等
 * 会直接按角色查玩家，全局替换可能把 team 2 的 L4D1 生还者误判成守卫者。
 */
public MRESReturn Hook_FindEntityProcedural_Pre(DHookReturn hReturn, DHookParam hParams)
{
    if (!g_cEnable.BoolValue || !g_cSelectorMapping.BoolValue || hParams == null || hReturn == null)
        return MRES_Ignored;

    // FindEntityProcedural(name, pSearching, pActivator, pCaller)：
    // 第 1 个参数就是 szName（没有 FindEntityByName 的 pStartEntity）。
    if (DHookIsNullParam(hParams, 1))
        return MRES_Ignored;

    char selector[32];
    DHookGetParamString(hParams, 1, selector, sizeof(selector));
    if (selector[0] != '!')
        return MRES_Ignored;

    int charType = GetL4D1CharacterFromSelector(selector[1]);
    if (charType < 4 || charType > 7)
        return MRES_Ignored;

    int guardian = FindGuardianByCharacter(charType);
    if (guardian > 0)
    {
        DHookSetReturn(hReturn, guardian);

        if (g_cDebug.BoolValue)
            PrintToServer("%s 客串选择器映射：%s → team4=%d",
                          LOG_TAG, selector, guardian);

        return MRES_Supercede;
    }

    if (g_bCameoChar[charType])
    {
        DHookSetReturn(hReturn, -1);    // INVALID_ENT_REFERENCE：没有目标

        if (g_cDebug.BoolValue)
            PrintToServer("%s 客串选择器无守卫者在场：%s → NULL（不回落 team2）",
                          LOG_TAG, selector);

        return MRES_Supercede;
    }

    if (g_cDebug.BoolValue)
        PrintToServer("%s 放行 L4D1 选择器：%s（无客串上下文）", LOG_TAG, selector);

    return MRES_Ignored;
}

/**
 * InputSpawnSurvivor 执行期间，GetPlayerByCharacter 只返回队伍 4 的守卫者。
 * 这样 AddSurvivorBot 的“该角色是否已存在”检查不会看到 team 2，
 * 即使生还者阵营里有同角色玩家也能正常生成守卫者。
 */
public MRESReturn Hook_GetPlayerByCharacter(DHookReturn hReturn, DHookParam hParams)
{
    if (!g_cEnable.BoolValue || !g_bFilterGetPlayerByCharacter || hParams == null || hReturn == null)
        return MRES_Ignored;

    int charType = hParams.Get(1);
    if (charType < 4 || charType > 7)
        return MRES_Ignored;

    int guardian = FindGuardianByCharacter(charType);
    Address guardianAddr = (guardian > 0) ? GetEntityAddress(guardian) : Address_Null;
    DHookSetReturn(hReturn, guardianAddr);

    if (g_cDebug.BoolValue)
        PrintToServer("%s 出生窗口 GetPlayerByCharacter(%d) → idx=%d",
                      LOG_TAG, charType, guardian);

    return MRES_Supercede;
}

int FindGuardianByCharacter(int charType)
{
    if (charType < 4 || charType > 7)
        return 0;

    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || GetClientTeam(i) != TEAM_GUARDIAN)
            continue;

        if (HasEntProp(i, Prop_Send, "m_survivorCharacter")
            && GetEntProp(i, Prop_Send, "m_survivorCharacter") == charType)
        {
            MarkCameoCharacter(charType);
            return i;
        }
    }

    return 0;
}

public MRESReturn Hook_SpawnSurvivor(int pThis, DHookParam hParams)
{
    if (!g_cEnable.BoolValue)
        return MRES_Ignored;

    // 先记录本次 SpawnSurvivor 的目标角色，不依赖地图开局存在该实体。
    // 即使守卫者最终生成失败，本图该角色也已进入客串上下文，后续 L4D1 选择器
    // 不会回落去影响 team 2 的同角色生还者。
    int charType = GetCameoCharacterFromSpawnEntity(pThis);
    if (charType >= 4 && charType <= 7)
        MarkCameoCharacter(charType);

    g_bInCameoSpawn = true;
    g_bFilterGetPlayerByCharacter = true;

    if (g_cDebug.BoolValue)
        PrintToServer("%s 客串出生开始（ent=%d，char=%d，过滤 GetPlayerByCharacter）",
                      LOG_TAG, pThis, charType);

    return MRES_Ignored;
}

public MRESReturn Hook_SpawnSurvivorPost(int pThis, DHookParam hParams)
{
    if (g_cEnable.BoolValue)
        MarkGuardianCharacters();

    g_bFilterGetPlayerByCharacter = false;
    g_bInCameoSpawn = false;
    return MRES_Ignored;
}

// ============================================================================
// ② 出生内部的坐标写入：只拦"瞬时标记内 + 生还者阵营"
//
//    客串出生会执行 Teleport(正在扮演该角色的实体, 出生点)。
//    该函数是所有传送的共同出口（插件 TeleportEntity 也走这里），
//    所以只在瞬时标记内拦截，标记外一律放行。
// ============================================================================
public MRESReturn Hook_Teleport(int pThis, DHookParam hParams)
{
    if (!g_cEnable.BoolValue || !g_bInCameoSpawn || !IsSurvivorClient(pThis))
        return MRES_Ignored;

    if (g_cDebug.BoolValue)
        PrintToServer("%s 拦截客串出生传送：%s=%d",
                      LOG_TAG, IsFakeClient(pThis) ? "bot" : "玩家", pThis);

    return MRES_Supercede;
}

// ============================================================================
// ③ 摆位咽喉：只拦"客串上下文 + 客串站位 + 生还者阵营"
//
//    拦截效果：不传送、不禁操作、不加无敌标志。
// ============================================================================
public MRESReturn Hook_SetPositionEntity(int pThis, DHookParam hParams)
{
    if (!g_cEnable.BoolValue || !IsSurvivorClient(pThis) || hParams == null)
        return MRES_Ignored;

    // 引擎会用 NULL 解除站位，必须放行
    if (DHookIsNullParam(hParams, 1))
        return MRES_Ignored;

    int pos = hParams.Get(1);
    if (pos <= 0)
        return MRES_Ignored;

    char name[64];
    GetEntPropString(pos, Prop_Data, "m_iName", name, sizeof(name));

    if (!IsCameoStation(name))
        return MRES_Ignored;

    // 三方图可能用 L4D1 名字作为普通生还者选择器，并把生还者摆到带角色名的站位。
    // 只有在客串上下文成立时才拦截；没有守卫者/客串出生记录时放行 team 2。
    if (!HasCameoContextForClient(pThis))
        return MRES_Ignored;

    if (g_cDebug.BoolValue)
        PrintToServer("%s 拦截客串摆位：%s=%d 站位=%s",
                      LOG_TAG, IsFakeClient(pThis) ? "bot" : "玩家", pThis, name);

    return MRES_Supercede;
}

// ============================================================================
// ④ 站位输入：只对"客串上下文内的生还者阵营"拦截（同时避免传送与定格 pose）
//
//    this 是玩家实体，因此能按阵营区分；守卫者（队伍 4）走这里时会被放行，
//    其传送与 pose 均保留。若改在站位实体层取消 pose，会误杀守卫者。
// ============================================================================
public MRESReturn Hook_InputTeleport(int pThis, DHookParam hParams)
{
    if (!g_cEnable.BoolValue || !IsSurvivorClient(pThis))
        return MRES_Ignored;

    // 没有客串上下文时，L4D1 选择器只是地图自己的普通生还者传送；
    // 必须放行，不能按地图世代一刀切。
    if (!HasCameoContextForClient(pThis))
    {
        if (g_cDebug.BoolValue)
            PrintToServer("%s 放行非客串站位输入：%s=%d（无同角色守卫者/客串出生记录）",
                          LOG_TAG, IsFakeClient(pThis) ? "bot" : "玩家", pThis);
        return MRES_Ignored;
    }

    char station[128];
    bool haveStation = GetInputStation(hParams, station, sizeof(station));

    // 站位名是第二个判据：客串上下文成立、但输入明确指向非客串站位时，
    // 可能是三方图/槽位插件有意对 team 2 发起的传送（例如反向槽位映射到
    // L4D1 生还者），不应再按客串演出拦截。官方客串站位均带角色名。
    if (haveStation && station[0] != '\0' && !IsCameoStation(station))
    {
        if (g_cDebug.BoolValue)
            PrintToServer("%s 放行非客串站位名的输入：%s=%d 站位=%s",
                          LOG_TAG, IsFakeClient(pThis) ? "bot" : "玩家", pThis, station);
        return MRES_Ignored;
    }

    if (g_cDebug.BoolValue)
        PrintToServer("%s 拦截客串站位输入：%s=%d 站位=%s",
                      LOG_TAG, IsFakeClient(pThis) ? "bot" : "玩家", pThis,
                      haveStation ? station : "(读取失败)");

    // 地图的 !角色 输入只会命中“先被 GetPlayerByCharacter 找到”的生还者。
    // 客串站位 + 客串上下文下，拦住生还者后把同角色的守卫者补一次同样的输入，
    // 让 4 号阵营继续演出（守卫者可能因中途生成/时序原因没被原生选中）。
    if (haveStation && station[0] != '\0')
        ReplayCameoToGuardians(pThis, station, false);

    return MRES_Supercede;
}

/**
 * ⑥ 引擎 CBaseEntity::InputKill 清理。
 *
 * 地图清 L4D1 客串守卫者时只发一次 Kill。
 * 如果同角色队伍 2 生还者先被命中，原版清理就停在生还者身上。
 * 客串上下文内：拦下队伍 2 目标，并同一帧补清同角色守卫者。
 * 无客串上下文：放行，允许地图正常清理作为普通生还者的 L4D1 角色。
 */
public MRESReturn Hook_InputKill(int pThis, DHookParam hParams)
{
    if (!g_cEnable.BoolValue)
        return MRES_Ignored;

    // InputKill 也可能被 RemoveEntity 用在武器/实体上，
    // 这些实体的 index 可能远大于 MaxClients，必须先做范围检查。
    if (pThis < 1 || pThis > MaxClients)
        return MRES_Ignored;

    if (!IsClientInGame(pThis) || GetClientTeam(pThis) != 2)
        return MRES_Ignored;

    if (!HasEntProp(pThis, Prop_Send, "m_survivorCharacter"))
        return MRES_Ignored;

    int charType = GetEntProp(pThis, Prop_Send, "m_survivorCharacter");
    if (charType < 4 || charType > 7)
        return MRES_Ignored;

    int guardian = FindGuardianByCharacter(charType);

    // 没有客串上下文：允许地图正常 Kill 队伍 2 的 L4D1 角色（三方图适配）。
    if (guardian <= 0 && !g_bCameoChar[charType])
        return MRES_Ignored;

    if (guardian > 0)
    {
        // 同一帧直接踢守卫者，不延迟到下一帧/下一回合。
        KickClient(guardian, "CBaseEntity::InputKill()");

        if (g_cDebug.BoolValue)
            PrintToServer("%s 拦截 InputKill：%N，补清守卫者 %N (char=%d)",
                          LOG_TAG, pThis, guardian, charType);
    }
    else if (g_cDebug.BoolValue)
    {
        PrintToServer("%s 拦截 InputKill：%N (char=%d，客串上下文存在但守卫者当前不在场)",
                      LOG_TAG, pThis, charType);
    }

    return MRES_Supercede;
}

// ============================================================================
// ⑤ 解除站位输入：只对客串上下文内的生还者阵营拦截，并补发同角色守卫者
// ============================================================================
public MRESReturn Hook_InputRelease(int pThis, DHookParam hParams)
{
    if (!g_cEnable.BoolValue || !IsSurvivorClient(pThis))
        return MRES_Ignored;

    if (!HasCameoContextForClient(pThis))
    {
        if (g_cDebug.BoolValue)
            PrintToServer("%s 放行非客串解除站位输入：%s=%d",
                          LOG_TAG, IsFakeClient(pThis) ? "bot" : "玩家", pThis);
        return MRES_Ignored;
    }

    if (g_cDebug.BoolValue)
        PrintToServer("%s 拦截客串解除站位输入：%s=%d",
                      LOG_TAG, IsFakeClient(pThis) ? "bot" : "玩家", pThis);

    ReplayCameoToGuardians(pThis, "", true);
    return MRES_Supercede;
}

/**
 * 从 inputdata_t 读取 TeleportToSurvivorPosition 的字符串参数（站位名）。
 *
 * 2243 Linux 反编译：
 *   if (*(int *)(inputdata + 24) == 2 && *(void **)(inputdata + 8))
 *       name = *(char **)(inputdata + 8);
 *
 * 参数是 inputdata_t&，DHooks 以 ObjectPtr 传递，所以用
 * DHookGetParamObjectPtrVar 读取结构体偏移，避免解引用错误指针。
 */
bool GetInputStation(DHookParam hParams, char[] station, int maxlen)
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
        station[i] = c;
        if (c == 0)
            return i > 0;
    }

    station[maxlen - 1] = '\0';
    return true;
}

/**
 * 给与生还者相同角色的守卫者补一次演出输入。
 *
 * team 4 的客串 Bot 与 team 2 生还者使用同一个 m_survivorCharacter；
 * 优先按角色索引匹配；没有角色属性或角色索引不匹配时，退回模型路径比较。
 */
void ReplayCameoToGuardians(int survivor, const char[] station, bool release)
{
    int charIdx = -1;
    if (HasEntProp(survivor, Prop_Send, "m_survivorCharacter"))
        charIdx = GetEntProp(survivor, Prop_Send, "m_survivorCharacter");

    char survivorModel[PLATFORM_MAX_PATH];
    GetClientModel(survivor, survivorModel, sizeof(survivorModel));

    for (int i = 1; i <= MaxClients; i++)
    {
        if (i == survivor || !IsClientInGame(i) || GetClientTeam(i) != TEAM_GUARDIAN)
            continue;

        bool match = false;
        if (charIdx >= 0 && HasEntProp(i, Prop_Send, "m_survivorCharacter"))
            match = (GetEntProp(i, Prop_Send, "m_survivorCharacter") == charIdx);

        if (!match && survivorModel[0] != '\0')
        {
            char guardianModel[PLATFORM_MAX_PATH];
            GetClientModel(i, guardianModel, sizeof(guardianModel));
            match = StrEqual(guardianModel, survivorModel, false);
        }

        if (!match)
            continue;

        // 不要在 DHooks detour 内部直接调用 AcceptEntityInput：
        // 这会重入引擎的 I/O 队列，可能让 DHooks 在返回地址校验时崩溃。
        // 延后一帧，在原函数返回后再补发给守卫者。
        DataPack dp = new DataPack();
        dp.WriteCell(i);
        dp.WriteCell(release ? 1 : 0);
        dp.WriteString(station);
        CreateTimer(0.0, Timer_ReplayGuardian, dp, TIMER_DATA_HNDL_CLOSE);
    }
}

/**
 * 延后一帧补发守卫者输入。
 * 绝不能在 DHooks 的 Pre detour 中直接 AcceptEntityInput：
 * 引擎会同步处理输入并再次进入 detour，导致 DHooks 无法定位原函数返回地址。
 */
public Action Timer_ReplayGuardian(Handle timer, Handle hData)
{
    DataPack dp = view_as<DataPack>(hData);
    dp.Reset();

    if (!g_cEnable.BoolValue)
        return Plugin_Stop;

    int guardian = dp.ReadCell();
    bool release = (dp.ReadCell() != 0);
    char station[128];
    dp.ReadString(station, sizeof(station));

    if (guardian <= 0 || guardian > MaxClients
        || !IsClientInGame(guardian)
        || GetClientTeam(guardian) != TEAM_GUARDIAN)
    {
        return Plugin_Stop;
    }

    if (release)
    {
        // 引擎的 InputReleaseFromSurvivorPosition 会做两件事：
        //   1. SetPlayerPositionEntity(NULL) 解除站位锁
        //   2. CTerrorPlayerAnimState::CancelCustomSequence() 取消定格动画
        // 直接走引擎输入，避免只解一半。
        AcceptEntityInput(guardian, "ReleaseFromSurvivorPosition", 0, 0);

        if (g_cDebug.BoolValue)
            PrintToServer("%s 补发解除站位：guardian=%d", LOG_TAG, guardian);
    }
    else if (station[0] != '\0')
    {
        SetVariantString(station);
        AcceptEntityInput(guardian, "TeleportToSurvivorPosition", 0, 0);
        if (g_cDebug.BoolValue)
            PrintToServer("%s 补发站位输入：guardian=%d 站位=%s", LOG_TAG, guardian, station);
    }

    return Plugin_Stop;
}

// ============================================================================
// 工具
// ============================================================================

/**
 * 是否为生还者阵营的客户端实体（真人或 Bot）
 *
 * 守卫者角色属于队伍 4，因此不会被本插件影响。
 */
bool IsSurvivorClient(int ent)
{
    return (ent >= 1 && ent <= MaxClients
            && IsClientInGame(ent) && GetClientTeam(ent) == TEAM_SURVIVOR);
}

/**
 * 是否为 L4D1 客串站位
 *
 * 官方地图：zoey_start / louis_start / francis_start / *_station / *_outro
 * 第三方地图：站位名不含角色名（如 *fall）时返回 false，其剧情传送不受影响
 */
bool IsCameoStation(const char[] name)
{
    if (name[0] == '\0')
        return false;

    return StrContains(name, "zoey", false) != -1
        || StrContains(name, "louis", false) != -1
        || StrContains(name, "francis", false) != -1
        || StrContains(name, "bill", false) != -1;
}
