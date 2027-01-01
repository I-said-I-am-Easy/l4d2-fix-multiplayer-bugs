# 生还者闲置管理

> 使用 cvar 切换强制闲置和禁用闲置；闲置状态下支持双击右键切换自由视角。

- 插件：`All_round_go_away.smx`
- 源码：`All_round_go_away.sp`
- 版本：`1.1`
- 作者：小燐RM；修改：Easy
- 统一格式 cfg：`left4dead2/cfg/sourcemod/All_round_go_away.cfg`

## 支持环境

- Left 4 Dead 2 专用服务器（Windows / Linux）
- SourceMod 1.11+（推荐 1.12）
- MetaMod:Source 1.11+
- 不依赖 DHooks
- 不依赖 gamedata

## 安装

将本目录中的 `left4dead2` 合并到服务器根目录：

```text
left4dead2/addons/sourcemod/plugins/All_round_go_away.smx
```

## 控制台变量

| cvar | 默认值 | 说明 |
|---|---|---|
| `All_round_go_away` | `1` | 玩家输入 `go_away_from_keyboard` 时执行的操作（`-1`：使用原版引擎闲置，插件不处理该命令；`0`：无操作/禁用闲置；`1`：强制闲置） |
| `All_round_goafk_interval` | `0.1` | 玩家闲置/接管的延迟间隔，防止恶意循环闲置接管 |
| `All_round_go_away_observer_mode` | `1` | 闲置状态下是否允许双击右键切换自由视角（0：否；1：是） |
| `All_round_coop_join3_disable` | `0` | 是否在战役模式禁用 `jointeam 3`（0：否；1：是） |

当 `All_round_go_away` 为 `-1` 时，插件完全不处理玩家手动闲置：命令直接交给原版引擎行为（不做动画拦截、不做强制闲置延迟/计时器写入，也不禁用闲置）。

统一格式 cfg 中的 cvar 默认全部注释掉，需要覆盖默认值时取消注释或直接在服务器配置中设置。

## 编译

```text
spcomp64.exe left4dead2/addons/sourcemod/scripting/All_round_go_away.sp -i left4dead2/addons/sourcemod/scripting/include -o left4dead2/addons/sourcemod/plugins/All_round_go_away.smx
```

## 翻译

left4dead2/addons/sourcemod/translations/All_round_go_away.phrases.txt

支持简体中文（chi）、繁体中文（zho）、英文（en）、日文（jp），由 SourceMod 按客户端语言自动选择。

## `sb_all_bot_game`

建议将 `sb_all_bot_game` 设置为 `1`。否则在只有一名玩家的情况下，该玩家闲置时，因为场上没有玩家生还者，会导致任务失败。
