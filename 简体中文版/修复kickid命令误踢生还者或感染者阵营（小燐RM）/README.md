# l4d2_prevent_inputkill

> 修复 `kickid` 命令误踢生还者或感染者阵营。

- 插件：`l4d2_prevent_inputkill.smx`
- 源码：`l4d2_prevent_inputkill.sp`
- 版本：`1.0`
- 作者：xiaolinRM

## 支持环境

- Left 4 Dead 1 / Left 4 Dead 2 专用服务器
- SourceMod 1.11+
- MetaMod:Source 1.11+
- 不依赖 DHooks / left4dhooks

## 安装

将本目录中的 `left4dead2` 合并到服务器根目录：

```text
left4dead2/addons/sourcemod/plugins/l4d2_prevent_inputkill.smx
```

## 控制台变量

| cvar | 默认值 | 说明 |
|---|---|---|
| `l4d2_prevent_inputkill_mode` | `0` | 0：满足队伍条件或类型条件之一即进行保护；1：必须同时满足队伍条件和类型条件 |
| `l4d2_prevent_inputkill_team` | `2` | 保护队伍位掩码：1 旁观者、2 生还者、4 感染者、8 L4D1 客串生还者 |
| `l4d2_prevent_inputkill_type` | `1` | 保护类型位掩码：1 真人玩家、2 Bot |

## 说明

插件拦截控制台 `kickid` 中由 `CBaseEntity::InputKill()` 触发的删除，避免误踢生还者或感染者。
