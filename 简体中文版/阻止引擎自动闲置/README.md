# [L4D2] 阻止引擎自动闲置

> 只拦截引擎自动闲置（挂机 / 复活 1 秒 / 过图 5 秒），三类来源可分别开关；**不再提供、也不再使用任何 `BlockAutoIdle_*` native 接口**；其它插件直接强制闲置默认放行。

插件文件：`All_round_block_auto_idle.smx`　源码：`All_round_block_auto_idle.sp`　gamedata：`All_round_block_auto_idle.txt`  
统一格式 cfg：`left4dead2/cfg/sourcemod/All_round_block_auto_idle.cfg`  
版本：`2.0.3`　作者：Easy | DeepSeek

## 支持环境

- 游戏：Left 4 Dead 2 专用服务器（Windows / Linux）
- 构建：**Windows 2243 / 2155、Linux 2243 / 2155**（全部签名已在这些构建中验证唯一命中；Linux 使用符号名）
- SourceMod：**1.11+**（推荐 1.12；需要 DHooks，SM 1.11+ 通常自带，若 `sm exts list` 中没有 dhooks 请单独安装）
- MetaMod:Source：**1.11+**
- 不依赖 Left4DHooks；不依赖旧版 Block Auto Idle native

## 兼容性大重构（v2.0.x，重点）

> 2.0.x 是对旧版 v1.0.0 的**兼容性重构**：从“全量拦截 + native 放行接口”改为“只拦引擎自动来源 + 默认放行插件强制闲置”。旧版 `BlockAutoIdle_AllowOnce` / `BlockAutoIdle_IsEnabled` 接口已彻底移除，旧版插件不再随本包提供。

### 旧版为什么需要重构

- 旧版在 `CTerrorPlayer::GoAwayFromKeyboard` 入口拦截**一切**非玩家主动的闲置，任何强制闲置插件都必须先调用 `BlockAutoIdle_AllowOnce()` 申请放行，否则闲置会被拦掉。
- 因此 `rygive`、`All_round_team_manager` 等插件都被迫接入旧 native；写 `m_GoAFKTimer` 的旧插件、直接调用 `L4D_GoAwayFromKeyboard` 的插件、发命令的插件之间行为不一致，兼容性脆弱。
- 旧版只有总开关，无法分别放行“挂机 / 复活 1 秒 / 过图 5 秒”。
- 旧版通过 native 放行会绕过所有引擎自动来源判断，直接 GoAway 的插件与真正的引擎自动闲置无法区分。

### v2.0.x 的兼容策略

1. **移除 native API**：不再导出 `BlockAutoIdle_AllowOnce` / `BlockAutoIdle_IsEnabled`，自身也不声明、不调用任何 `BlockAutoIdle_*` native。`rygive`、`All_round_team_manager` 已改为直接调用 `L4D_GoAwayFromKeyboard`，不再需要放行接口。
2. **只拦引擎自动闲置**：
   - 挂机超时：Hook `CTerrorPlayer::IsAwayFromKeyboard`，无手动配额时返回 `false`；
   - 电击器复活 / 救援后 1 秒：Hook `CTerrorPlayer::GoAwayFromKeyboard`，读取到 `m_GoAFKTimer` 已到期且 `duration ≈ 1.0s`（±0.25）时拦截并清计时器；
   - 闲置过关后下一关开局 5 秒：同一入口，`duration ≈ 5.0s`（±0.25）时拦截并清计时器。
3. **手动闲置走真实引擎入口**：在 `CTerrorPlayer::Input_GoAwayFromKeyboard` 发放一次性手动配额（同帧或下一帧有效）。命令被 `All_round_go_away` 或其它命令监听器拦截时根本不会进入 Input，因此不会绕过它们的过场、禁用、冷却保护。
4. **默认放行其它插件的直接强制闲置**：`L4D_GoAwayFromKeyboard` / SDKCall 直接调用时，只要当前没有到期的引擎 1/5 秒计时器，就默认放行。
5. **只把引擎的 1 秒 / 5 秒计时器当作自动来源**：其它 duration（例如旧 `rygive`、`All_round_go_away` 写入的 `0.0` 秒计时器或自定义时长）一律按非引擎/插件计时器默认放行，避免误拦旧写计时器插件。
6. **分项开关**：`block_afk` / `block_revive` / `block_transition` 分别控制三类来源；关闭某开关时，对应来源交回原版行为。
7. **旧版防共存**：若检测到旧版 `All_round_block_auto_idle` 库仍在运行，会打印警告；旧版文件在工作区以 `_old` 后缀归档，不能与新版同时加载。

### 对不同插件 / 场景的影响

| 插件或场景 | 旧版 v1.0.0 | 新版 v2.0.x |
|---|---|---|
| `rygive` 直接调用 `L4D_GoAwayFromKeyboard` | 未调用 `AllowOnce` 就被拦 | 无需 native；没有到期引擎计时器时默认放行 |
| `All_round_team_manager` 直接 GoAway / 命令回退 | 需 `AllowOnce` 放行 | 无需 native；直接路径默认放行 |
| `All_round_go_away`（0 / 1，写 `0.0` 秒计时器或发命令） | 命令靠手动配额放行 | 发命令走 Input 配额；`0.0` 秒计时器按非引擎计时器放行 |
| `All_round_go_away -1`（v1.1+，原版手动闲置） | 不适用 | 命令完全交给原版；进入 Input 后由本插件发手动配额，原版 IsAway 照常判断 |
| 其它插件直接 GoAway / SDKCall | 默认被拦，必须先申请 native | 没有到期引擎 1/5 秒计时器时默认放行 |
| 旧第三方插件调用 `BlockAutoIdle_AllowOnce` | 可用 | native 不存在；带 `GetFeatureStatus`/optional 保护的插件会跳过并走默认放行，硬依赖旧 native 的插件需更新 |
| 挂机 / 复活 1 秒 / 过图 5 秒 | 全部拦截 | 由三个分项开关分别决定；关闭开关则交回原版 |
| 直接 GoAway 时恰好有真正的引擎 1/5 秒计时器到期 | 申请 native 可绕过 | 仍按自动计时器处理（入口处无法区分调用者）；可临时关闭对应分项开关 |

> **边界说明：** 入口处无法区分“直接调用 GoAway 的插件”和“引擎自己触发的 GoAway”。如果某个插件在**真正的引擎 1/5 秒计时器已到期**时直接调用 GoAway，它仍会被当作自动计时器处理。需要完全避免时，请关闭对应分项开关或等计时器处理完。

### 迁移清单

- 移除旧版 `All_round_block_auto_idle.smx`，改用本包新版；**不要与旧版同时启用**，否则两个 `GoAwayFromKeyboard` 钩子会叠加。
- 旧版配置 `All_round_block_auto_idle_manual_ttl` 已移除；新增 `block_afk` / `block_revive` / `block_transition` / `timer_offset`。请用本包统一格式 cfg 替换旧 cfg，或删除旧 `manual_ttl` 行。
- 旧版 gamedata（只有 `GoAwayFromKeyboard`）与新版不同：新版需要 `GoAwayFromKeyboard`、`IsAwayFromKeyboard`、`Input_GoAwayFromKeyboard` 三个入口。旧版文件已加 `_old` 后缀归档。
- 依赖 `BlockAutoIdle_AllowOnce` 的外部插件：新版不再导出该 native；请移除 native 依赖，改为直接调用 `L4D_GoAwayFromKeyboard` 或发 `go_away_from_keyboard` 命令。
- 旧版原始文件（源码、gamedata、include、翻译、2155 gamedata 副本）已在工作区以 `_old` 后缀归档；本仓库中旧版目录已移除。

## 控制台变量

| cvar | 默认值 | 说明 |
|---|---:|---|
| `All_round_block_auto_idle_enable` | `1` | 阻止自动闲置的插件开关 |
| `All_round_block_auto_idle_block_afk` | `1` | 是否阻止挂机的自动闲置 |
| `All_round_block_auto_idle_block_revive` | `1` | 是否阻止闲置死亡复活后的1秒的自动闲置 |
| `All_round_block_auto_idle_block_transition` | `1` | 是否阻止闲置过关后，下一关开局5秒的自动闲置 |
| `All_round_block_auto_idle_debug` | `0` | 阻止自动闲置的调试日志（0：关 \| 1：开） |
| `All_round_block_auto_idle_timer_offset` | `-1` | `m_GoAFKTimer.m_timestamp` 偏移覆盖（-1：自动按 `m_lookatPlayer - 4` 推算；仅排查偏移时填写） |

统一格式 cfg 中的 cvar 默认被注释掉，需要覆盖默认值时取消注释或直接在 `cfg` 中设置；完整文件见 `left4dead2/cfg/sourcemod/All_round_block_auto_idle.cfg`。

## 命令

| 命令 | 权限 | 说明 |
|---|---|---|
| `sm_block_auto_idle_probe` | 控制台 | 诊断：打印拦截器状态、计时器偏移和各计数 |
| `sm_block_auto_idle_timer <秒>` | `ADMFLAG_ROOT` | 诊断：给所有存活真人写入 `m_GoAFKTimer` 模拟自动闲置（<3 秒写入 `duration=1.0`，≥3 秒写入 `duration=5.0`） |
| `sm_block_auto_idle_direct` | `ADMFLAG_ROOT` | 诊断：直接 SDKCall `GoAwayFromKeyboard`（不经过命令/手动配额），验证直接强制闲置默认放行 |

## 安装

1. 关闭服务器/游戏。
2. 移走旧版 `.../plugins/All_round_plugins/Substructure/All_round_block_auto_idle.smx` 及旧 gamedata；不要新旧同时加载。
3. 将本插件目录的 `left4dead2` 合并到服务器根目录（包含新版 SMX、gamedata、统一格式 cfg）。
4. 用本包 `All_round_block_auto_idle.cfg` 替换旧 cfg；若保留旧 cfg，至少删除 `All_round_block_auto_idle_manual_ttl`。
5. 重启服务器，确认控制台出现：

   ```text
   [BlockAutoIdle] v2.0.3 已加载 | enable=1 block_afk=1 block_revive=1 block_transition=1 debug=0 | NativeAPI=未提供 | ...
   ```

> 本插件运行时通过 `AutoExecConfig` 使用 `All_round_cfg/All_round_auto_cfg/Substructure/All_round_block_auto_idle.cfg` 路径；整合包同时提供统一格式 cfg 放在 `cfg/sourcemod/` 便于维护，部署时请以服务器实际 `AutoExecConfig` 路径为准或同步过去。

## 依赖与加载顺序

- 无硬插件依赖，可独立加载。
- 需要 SourceMod 的 DHooks 扩展（`sm exts list` 中应有 `dhooks`）。
- 不依赖 Left4DHooks；`rygive` / `All_round_team_manager` 不再依赖本插件，二者可独立加载。

## 编译（可选）

```text
spcomp64.exe left4dead2/addons/sourcemod/scripting/All_round_block_auto_idle.sp -i left4dead2/addons/sourcemod/scripting/include -o left4dead2/addons/sourcemod/plugins/All_round_block_auto_idle.smx
```

编译依赖：SourceMod 标准 include（`sourcemod`、`sdktools`、`dhooks`）。

## gamedata 与目标构建

- 新版 gamedata 需要 `GoAwayFromKeyboard`、`IsAwayFromKeyboard`、`Input_GoAwayFromKeyboard` 三个入口；旧版单一 `GoAwayFromKeyboard` 的 gamedata 不能替代。
- Windows 签名已基于 **2243、2155** 的 `server.dll` 验证唯一匹配；Linux 使用符号名。
- `m_GoAFKTimer.m_timestamp` 默认按 `m_lookatPlayer` 发送属性偏移 `-4` 推算；如果目标构建不同，可用 `All_round_block_auto_idle_timer_offset` 显式覆盖。
- 如果计时器偏移无法定位，插件会 `SetFailState` 并在 `logs/errors_*.log` 中报错，不会带着错误偏移继续运行。

## 诊断与排查

- 设置 `All_round_block_auto_idle_debug 1` 可看到 `[BlockAutoIdle]` 日志：
  - 拦截计时器自动闲置：`拦截计时器自动闲置并清除 m_GoAFKTimer（复活1秒 / 过图5秒 ...）`；
  - 分项开关关闭而放行：`计时器自动闲置分项开关关闭，放行 ...`；
  - 非引擎计时器：`非引擎 1/5 秒计时器，默认放行 GoAway ...`；
  - 手动配额：`Input_GoAwayFromKeyboard，发放手动配额` / `GoAway 放行（手动配额）`；
  - 直接放行：`直接放行 GoAway（无到期自动计时器 ...）`。
- `sm_block_auto_idle_probe` 可查看计时器偏移、各计数和当前每个玩家的计时器状态；`timer_dur` 会区分 `复活1秒` / `过图5秒` / `非引擎/插件`。
- 如果手动闲置被拦：先检查 `All_round_go_away` 是否为 `-1` 或 `1`，以及是否被其它命令监听器 `Plugin_Stop`；被命令层拦截时不会发放手动配额是预期行为。
- 如果旧版插件没有完全移除，控制台会出现 `检测到旧版 All_round_block_auto_idle 仍在运行` 警告，请停用旧版。

## 版本记录

- **2.0.3**：保留 2.0.2 分项开关；只把引擎写入的 1 秒 / 5 秒计时器视为自动闲置，其它 duration（旧 rygive / All_round_go_away 的 0.0 秒计时器等）默认放行；手动配额固定同帧/下一帧有效；正式转正为 `All_round_block_auto_idle`。
- **2.0.2**：新增 `block_afk` / `block_revive` / `block_transition` 分项开关。
- **2.0.1**：移除 `BlockAutoIdle_AllowOnce` / `BlockAutoIdle_IsEnabled` native API，验证无 native 兼容性。
- **2.0.0**：从旧版“全量拦截 + native 放行”重构为“只拦引擎自动来源 + 默认放行直接 GoAway”。
- **1.0.0（旧版，已归档 `_old`）**：全量拦截 GoAway，提供 `BlockAutoIdle_*` native 接口；不再随本包提供。

## 许可与开源说明

本插件为原版重构代码，作者 Easy | DeepSeek，按仓库根目录 GPL-3.0-or-later 许可发布。旧版 v1.0.0 源码与 gamedata 等已加 `_old` 后缀归档，仅用于兼容性对照；旧版目录已从本整合包移除。
