# [L4D2] 阻止引擎自动闲置

> 阻止引擎自动闲置；部分强制闲置插件也会用到该函数，因此本插件提供申请接口给强制闲置插件调用。

插件文件：`All_round_block_auto_idle.smx`　源码：`All_round_block_auto_idle.sp`　gamedata：`All_round_block_auto_idle.txt`

## 支持环境

- 游戏：Left 4 Dead 2 专用服务器（Windows / Linux）
- 版本：**2243** 已验证（Windows 签名基于 2243 `server.dll`）；Linux 使用符号名
- SourceMod：**1.11+**（推荐 1.12；需要 DHooks，SM 1.11+ 通常自带，若 `sm exts list` 中没有 dhooks 请单独安装）
- MetaMod:Source：**1.11+**

## 依赖插件

无硬依赖。

## 加载顺序

无前置依赖，可独立加载。

## 安装

| 平台 | 插件 | gamedata |
|---|---|---|
| Windows / Linux | `left4dead2/addons/sourcemod/plugins/All_round_block_auto_idle.smx` | `left4dead2/addons/sourcemod/gamedata/All_round_block_auto_idle.txt` |

## 控制台变量

| cvar | 默认值 | 说明 |
|---|---|---|
| `All_round_block_auto_idle_enable` | `1` | 是否阻止引擎自动闲置（0：否 \| 1：是） |
| `All_round_block_auto_idle_manual_ttl` | `0.0` | 手动闲置配额的存活时间（秒 \| 0：配额只在收到命令的下一帧有效（仅放行那一帧的一次调用）） |
| `All_round_block_auto_idle_debug` | `0` | 调试日志（0：关 \| 1：开，每个挂机玩家最多每分钟一条） |

## 命令

| 命令 | 权限 | 说明 |
|---|---|---|
| `sm_block_auto_idle_probe` | 所有人 | 诊断：打印自动闲置拦截器的状态 |

## 编译（可选）

```
spcomp64.exe left4dead2/addons/sourcemod/scripting/All_round_block_auto_idle.sp -i left4dead2/addons/sourcemod/scripting/include -o left4dead2/addons/sourcemod/plugins/All_round_block_auto_idle.smx
```

编译依赖：标准 include（sourcemod / dhooks）。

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

- 电击器复活、挂机超时、闲置过关不应自动 idle；手动 `go_away_from_keyboard` 仍生效。

## 备注

- `All_round_team_manager` / `rygive` 可选使用；未安装不影响它们加载。

## 翻译

left4dead2/addons/sourcemod/translations/All_round_block_auto_idle.phrases.txt

支持简体中文（chi）、繁体中文（zho）、英文（en）、日文（jp）。

## 强制闲置接口说明

强制闲置指的是引擎的一个自动闲置函数（例如挂机自动闲置）。其他插件实现闲置时也会使用这个函数，例如 `rygive` 和一些强制闲置插件——因为原版的闲置不能在移动视角时生效，所以某些服务器会执行引擎的另一个没有判断视角移动的闲置函数，让玩家利用闲置技巧时更加顺手，常见于写专多特服。

因此，如果安装了本插件，这些插件的闲置功能就会失效（因为引擎函数被本插件拦截）。所以本插件提供申请跳过的接口，供那些用到强制闲置的插件在功能执行前调用。如果嫌麻烦，可以直接使用本整合包里的强制闲置插件和 `rygive`。
