# rygive

> 多功能发放/物品菜单插件。

- 插件：`rygive.smx`
- 源码：`rygive.sp`
- 版本：`1.2.7`
- 作者：sorallll

## 修复/调整（1.2.7）

- **备弹上限读取**：改用 Left4DHooks 的 `AmmoDef.MaxCarry_Call` 实时读取当前武器的 MaxCarry，兼容 `xiaolinRM_weaponammo` 按武器类名分别配置的备弹上限（同一 ammo type 的 M16/AK47/SCAR/SG552 可不同），不再因切枪或永久缓存导致补弹数量不准。
- **移除旧探测/兜底**：删除 `GiveAmmo(9999)` 探测、按 ammo type 永久缓存、旧 GiveAmmo 兜底逻辑，以及 `All_round_give_ammo.txt` gamedata 依赖。
- **补满公式**：按引擎 `CWeaponAmmoSpawn::Use` 扣除升级弹药 `m_nUpgradedPrimaryAmmoLoaded` 后计算 `MaxCarry + 最大弹匣 - 有效弹匣`；`xiaolinRM_weaponammo` 配置为 `-2`（无限弹药）时不补。

## 修复内容（1.2.6）

- **感染者切生还者**：通过团队控制将灵魂状态的感染者玩家切换到生还者时，不再在玩家原地生成实体化的 AI 特感。
- **闲置菜单显示**：通过团队控制将生还者设为闲置后，立即返回的目标玩家菜单会正确显示该玩家为“闲置”，不再仍显示为“生还”。

## 支持环境

- Left 4 Dead 2 专用服务器（Windows / Linux）
- SourceMod 1.11+（推荐 1.12）
- MetaMod:Source 1.11+
- 需要 DHooks（SourceMod 1.11+ 通常自带）

## 依赖

| 插件 | 作用 | 是否必须 |
|---|---|---|
| `left4dhooks` | 引擎函数与生还者相关 native | 必须 |
| `All_round_block_auto_idle` | 团队控制将玩家设为闲置时，放行一次插件主动闲置 | 可选；缺少时自动跳过 |

## 安装

1. 将本目录中的 `left4dead2` 合并到服务器根目录，得到：
   - `left4dead2/addons/sourcemod/plugins/rygive.smx`
   - `left4dead2/addons/sourcemod/gamedata/rygive.txt`
2. 启动服务器后执行：

```text
sm plugins load rygive
sm plugins list
```


## 命令

| 命令 | 权限 | 说明 |
|---|---|---|
| `sm_rygive` | `ADMFLAG_ROOT` | 打开物品发放菜单 |

## 控制台变量

| cvar | 默认值 | 说明 |
|---|---|---|
| `rygive_debug` | `0` | 调试日志（0：关闭；1：开启） |

## 编译

在本插件目录执行：

```text
spcomp64.exe left4dead2/addons/sourcemod/scripting/rygive.sp -i left4dead2/addons/sourcemod/scripting/include -o left4dead2/addons/sourcemod/plugins/rygive.smx
```

`left4dhooks`、SourceMod 标准 include 由编译环境提供。

## 翻译

left4dead2/addons/sourcemod/translations/rygive.phrases.txt

支持简体中文（chi）、繁体中文（zho）、英文（en）、日文（jp），由 SourceMod 按客户端语言自动选择。
