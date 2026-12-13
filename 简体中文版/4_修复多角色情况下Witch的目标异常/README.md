# l4d2_witch_pursuit_manager

> **硬依赖（4_ 组）**：本插件必须和 `4_actions拓展` 一起安装，否则不会运行。  
> 原因：本插件通过 actions 扩展 hook NextBot 的 `WitchAttack` / `WitchKillIncapVictim` 行为回调，actions 扩展负责在正确的 ABI 下拦截这些行为；缺少 actions 时插件会拒绝加载或无法接管 Witch 目标。



> 修复多角色情况下Witch的目标异常

插件文件：`l4d2_witch_pursuit_manager.smx`　源码：`l4d2_witch_pursuit_manager.sp`　gamedata：`l4d2_witch_pursuit_manager.txt`

## 支持环境

- 游戏：Left 4 Dead 2 专用服务器（Windows / Linux）
- 版本：**2243** 已验证（Windows 签名基于 2243 `server.dll`）；Linux 使用符号名
- SourceMod：**1.11+**（推荐 1.12；需要 DHooks，SM 1.11+ 通常自带，若 `sm exts list` 中没有 dhooks 请单独安装）
- MetaMod:Source：**1.11+**

## 依赖插件

| 插件 | 作用 | 是否必须 |
|---|---|---|
| `left4dhooks` | `L4D2_OnGetScriptValueInt` 转发；缺少时脚本值入口不触发 | 必须 |
| `actions` 扩展 | 提供 `OnActionCreated` / `OnActionDestroyed`；**3.9.2 已验证**，4.x 接口变动较大需另测 | 必须 |

## 加载顺序

先加载依赖：`left4dhooks`，再加载本插件。

## 安装

| 平台 | 插件 | gamedata |
|---|---|---|
| Windows / Linux | `left4dead2/addons/sourcemod/plugins/l4d2_witch_pursuit_manager.smx` | `left4dead2/addons/sourcemod/gamedata/l4d2_witch_pursuit_manager.txt` |

## 控制台变量

| cvar | 默认值 | 说明 |
|---|---|---|
| `l4d2_witch_pursuit_manager_enable` | `1` | 插件总开关（0：关 \| 1：开） |
| `l4d2_witch_pursuit_manager_debug` | `0` | 调试输出（0：关闭 \| 1：开启） |
| `l4d2_witch_pursuit_manager_safezone` | `0` | 允许女巫进入安全区域追击（0：否 \| 1：是） |
| `l4d2_witch_pursuit_manager_switch_survivor` | `1` | 女巫是否可以把目标转移至其他生还者（0：否 \| 1：是） |
| `l4d2_witch_pursuit_manager_switch_infected` | `0` | 女巫是否可以把目标转移至感染者（0：否 \| 1：是） |

> `l4d2_witch_pursuit_manager_enable 0` 现在会同时停用：
> GetVictim 补丁、WitchAttack / WitchKillIncapVictim 对象改写、脚本值覆写、交接与目标切换回调。
> 运行时从 1 改为 0 会还原 GetVictim 补丁；已经存在的 WitchAction 对象中的角色字段不会自动回滚，下一次创建对象时会按新的开关状态处理。

## 编译（可选）

```
spcomp64.exe left4dead2/addons/sourcemod/scripting/l4d2_witch_pursuit_manager.sp -i left4dead2/addons/sourcemod/scripting/include -o left4dead2/addons/sourcemod/plugins/l4d2_witch_pursuit_manager.smx
```

编译依赖：标准 include（sourcemod / sdktools / actions / dhooks）。

## Windows 签名与 gamedata 踩坑记录

本插件在 Windows 上踩过的坑，主要不是业务逻辑，而是**签名/内联/结构体字段**问题。记录如下，方便后续维护。

### 1. `DD::` 函数条目必须放在 `Functions`，不能放进 `Signatures`

`gamedata` 中：

```text
"Functions"
{
    "DD::CTerrorPlayer::ChangeTeam"
    {
        "signature" "CTerrorPlayer::ChangeTeam"
        ...
    }
}
```

和：

```text
"Signatures"
{
    "CTerrorPlayer::ChangeTeam"
    {
        "library" "server"
        "windows" "..."
    }
}
```

是两个不同分区。

- `DHookCreateFromConf` / `DynamicDetour.FromConf` 使用 `DD::...` 条目时，该条目必须在 `Functions`；
- 把 `DD::...` 误放进 `Signatures`，会出现 `Failed to find address` 或 `detour 失败`；
- 本插件最终**不使用** `GoAwayFromKeyboard` 作为判据，相关签名已移除。

### 2. Windows 把 `ReplaceWithBot` 内联进了 `CTerrorPlayer::ChangeTeam`

Linux 的 `CTerrorPlayer::ChangeTeam` 是一大串逻辑，内部直接调用 `ReplaceWithBot`；  
Windows 编译器把 `ReplaceWithBot` 的代码复制进了 `CTerrorPlayer::ChangeTeam`，因此：

- 只 Hook `ReplaceWithBot`，玩家直接加入旁观者时**不会触发**；
- 必须 Hook 派生 `CTerrorPlayer::ChangeTeam`；
- 本插件使用：

```text
Windows 2243: 55 8B EC 81 EC A4 03 00 00
```

并在 Pre/Post 做：

```text
Pre  : 记录旧阵营 + 生还者 Bot 快照
Post : 生还者离开队伍时，用快照差集找到新承接 Bot，再改指 Witch 目标
```

### 3. `WitchAttack::GetVictim` 的条件跳转方向，Linux / Windows 相反

Linux：

```asm
cmp eax, 8
jz  handle_path
```

Windows：

```asm
cmp eax, 8
jnz character_path
```

所以：

- Linux：`jz` → `jmp`；
- Windows：必须把 `jnz` 改成 `EB 00`（跳到下一条指令），  
  不能只把 `0x75` 改成 `0xEB`，否则会带着原位移跳到角色索引分支。

### 4. `+0x38` 不是所有 Witch 动作的“角色字段”

- `WitchAttack`：`+0x38` 是受害者角色，写 `8` 可以强制走 `+0x34` 实体句柄；
- `WitchKillIncapVictim`：`+0x38` 是内嵌的 `CountdownTimer` 对象，  
  写 `8` 会让引擎把它当指针调用，倒地攻击时崩溃在 `server.dll + 0x420d19`。

因此插件只对 `WitchAttack` 的 `+0x38` 写 `8`，绝不动 `WitchKillIncapVictim` 的 `+0x38`。

### 5. 倒地攻击动作会被反复销毁/重建

`WitchKillIncapVictim` 可能在短时间内多次创建、销毁。  
因此交接别名：

- **不能一次性消耗**；
- 必须在本图内可复用；
- 旧玩家句柄必须优先映射到承接 Bot；
- 已经指向有效生还者 Bot 的句柄，不能被反向别名覆盖成玩家。

### 6. 所有 Windows 签名都应在目标版本 `server.dll` 中验证唯一性

生成或修改签名后，至少确认：

```text
该签名在 server.dll 中只匹配 1 处
```

否则服务器更新或不同构建下可能匹配到错误函数，表现为“detour 成功但功能不生效”。

---

## 最终交接策略

- **站立追击**：`WitchAttack::GetVictim` 强制走 `+0x34` 实体句柄；
- **玩家离开生还者**：派生 `CTerrorPlayer::ChangeTeam` Post 用快照找到承接 Bot，改指 Witch 目标；
- **玩家接管 Bot**：`TakeOverBot` Post 把被接管 Bot 改指到玩家；
- **倒地攻击开始**：`WitchKillIncapVictim` 创建时优先直接同步同 actor 的 `WitchAttack` 当前 `+0x34` 句柄；
  `WitchAttack` 不存在时才退回交接别名；
- **目标有效性由插件决定**：旧玩家句柄优先走别名；已经指向有效生还者 Bot 的句柄不被旧别名反向覆盖。

---

## 特别感谢

**感谢 XiaoLinRM 提供 Windows 2243 的关键签名与逆向定位支持：**

- `CTerrorPlayer::ChangeTeam` 的 Windows 签名；
- Windows 内联 `ReplaceWithBot` 的定位；
- `WitchAttack` / `WitchKillIncapVictim` 在 Windows 上的结构差异确认。

没有这些 Windows 侧定位，这个插件无法从 Linux 可用状态补到 Windows 可用状态。

---

## Windows 测试环境搭建

1. **安装 Windows 服务端**：SteamCMD 下载 L4D2 Dedicated Server（AppID `222860`），`app_update 222860 validate`。
2. **安装 MetaMod:Source**：Windows 版 `mmsource-1.11.x`，解压到 `left4dead2/addons/metamod`，并配置 `left4dead2/addons/metamod.vdf`。
3. **安装 SourceMod**：Windows 版 SourceMod（建议 **1.11 / 1.12**），解压到 `left4dead2/addons/sourcemod`；启动后控制台 `meta list`、`sm version` 确认。
4. **确认 DHooks**：`sm exts list` 中应有 `dhooks`（SM 1.11+ 通常自带；若没有请单独安装 DHooks 扩展）。
5. **放置本插件**：将本插件目录中的 `left4dead2` 合并到服务器根目录（覆盖同名目录）。
6. **放置依赖**：按上文“依赖插件”安装；`sm plugins list` 确认依赖为 `running`。
7. **加载/重载**：控制台 `sm plugins load <插件名>`（或换图），再 `sm plugins list` 检查状态。
8. **看日志**：gamedata 加载失败会 `SetFailState`，错误在 `left4dead2/addons/sourcemod/logs/errors_*.log`。

> **Windows 签名只匹配 2243 版 `server.dll`。**服务器更新导致签名失效时需要重新生成。

## 测试要点

- 多角色时 Witch 目标应正确；测试 `switch_survivor` / `switch_infected` / `safezone`。

## 备注

- 依赖 left4dhooks 的脚本值转发；缺少时插件仍可加载，但目标修复不生效。

## 女巫目标接管说明

原版 Witch 追击生还者时，每帧都会根据角色索引定位玩家槽位去查找实体目标。这导致如果场上存在多名索引相同的生还者，Witch 只会追击函数里走到的第一个生还者（也就是常说的“克隆人惊扰 Witch 可以嫁祸给其他人”）。V 社这么做是因为原版 4 人不需要考虑多角色重复的情况：让 Witch 按索引定位，不管玩家更换阵营还是退出游戏，Witch 都不会追丢目标，这是原版环境下最简单的处理，但也给多人服务器带来了不小的困扰。

游戏也准备了不依靠索引的追杀方式，例如特感追杀特殊感染者时（可以说这才是最原始的追杀逻辑）。早已开源的 Witch 目标修复也使用了这个函数，但玩家更换阵营或离开服务器等行为会导致实体句柄失效，Witch 就会追丢目标。

本插件完全接管了 Witch 的目标，并使用 actions 扩展在玩家和 Bot 互相承接时精确 hook 索敌函数，在 Witch 下一次更新目标前注入。这样 Witch 可以完全摆脱角色索引，玩家更换阵营和离开服务器时也可以精确定位到承接的生还者。

Witch 的目标处于安全区域时，原版会丢失目标；本插件也会在此刻清掉 Witch 的目标，否则 Witch 会一直保持索敌状态。因此本插件顺带加入了“Witch 是否可以追进安全区域”的功能（通过 cvar 动态修改），方法是修改游戏自带的导演 `AllowWitchesInCheckpoints` 参数。如果你装了其他“Witch 是否可以追进安全区域”的插件，请将其卸载，以免产生冲突。

“是否可以将目标转移至生还者或特殊感染者”是在逆向时顺便发现的，也顺带加入了这个功能。

## 视频演示

[Bilibili 视频演示](https://www.bilibili.com/video/BV14QC2zTEsy/)
