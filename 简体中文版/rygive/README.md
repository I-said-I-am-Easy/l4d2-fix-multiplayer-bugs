# rygive

Left 4 Dead 2 服务器的管理员发放 / 物品菜单插件。

- 版本：`1.2.10`
- 作者：sorallll
- 源码：`rygive.sp` · 编译产物：`rygive.smx`

## 主要优化

- **移除旧版 Block Auto Idle native 依赖**：删除可选的 `BlockAutoIdle_AllowOnce` native 声明、optional 标记及调用；团队控制切闲置现在直接调用 `L4D_GoAwayFromKeyboard`。若仍运行会拦截直接 GoAway 的旧版 Block-Auto-Idle，请先更新或停用，否则插件主动闲置可能被其拦截。
- **电锯移入近战列表**：电锯使用主武器槽，不在引擎 `meleeweapons` 表中；现加入近战菜单并补充本地化名称，可直接发放。
- **挂边生还者传送落点**：管理员传送、复活后的自动传送在目标挂边时优先使用 `m_hangStandPos`（被拉起后的站立位置），避免坠落到挂边者身后的空中；普通目标落在其眼睛朝向后方 10 单位；`m_hangStandPos` 无效时回退到目标当前位置。
- **备弹物品直接补满备弹**：物品菜单的「普通弹药」按引擎弹药堆公式将主武器补满（弹夹 + 备弹达到上限），实时读取每把武器的 `MaxCarry`，支持按武器区分的备弹上限与无限弹药设置。
- **灵魂态感染者切生还者不生成 AI 特感**：通过团队控制把灵魂状态的感染者玩家切换到生还者阵营时，不再在玩家原地生成一名实体化的 AI 特感。

## 功能

提供武器（枪械 / 近战）、物品、感染者、杂项、团队控制菜单；安装 WeaponHandling 时额外显示武器处理菜单。团队控制可切换闲置 / 旁观 / 生还者 / 感染者，并修复切闲置后菜单未立即刷新的问题。

## 安装与依赖

将本目录的 `left4dead2` 合并到服务器根目录（含 `plugins/rygive.smx`、`gamedata/rygive.txt`、`translations/rygive.phrases.txt`），然后执行 `sm plugins load rygive` 或重启服务器。

| 组件 | 说明 |
|---|---|
| Left 4 Dead 2 + MetaMod:Source 1.11+ + SourceMod 1.11+（推荐 1.12） | 运行环境（Windows / Linux 专用服务器） |
| Left4DHooks | 必须 |
| WeaponHandling | 可选；安装后显示武器处理菜单 |

## 命令与变量

| 类型 | 名称 | 说明 |
|---|---|---|
| 命令 | `sm_rygive`（`ADMFLAG_ROOT`） | 打开主菜单 |
| cvar | `rygive_debug`（默认 `0`） | 调试日志（0：关闭；1：开启） |

## 编译

```text
spcomp64.exe left4dead2/addons/sourcemod/scripting/rygive.sp -i left4dead2/addons/sourcemod/scripting/include -o left4dead2/addons/sourcemod/plugins/rygive.smx
```

需要 Left4DHooks 与 SourceMod 标准 include；传送落点辅助 `l4d2_survivor_teleport_origin.inc` 已随包放在 `scripting/include/`。

## 翻译与许可

翻译文件为 `translations/rygive.phrases.txt`，支持简体中文、繁体中文、英文、日文，按客户端语言自动选择。许可证：GPL-3.0-or-later，详见仓库根目录 `LICENSE` 与 `THIRD_PARTY_NOTICES.md`。
