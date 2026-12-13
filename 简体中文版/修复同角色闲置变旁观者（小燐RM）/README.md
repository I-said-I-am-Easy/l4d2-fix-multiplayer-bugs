# xiaolinRM_idlefix

> 修复同角色情况下，玩家闲置时出现角色错位或卡旁观的 Bug。

- 插件：`xiaolinRM_idlefix.smx`
- 源码：`xiaolinRM_idlefix.sp`
- gamedata：`xiaolinRM_idlefix.txt`
- 版本：`3.0`
- 作者：小燐RM

## 支持环境

- Left 4 Dead 2 专用服务器
- SourceMod 1.11+
- MetaMod:Source 1.11+
- 不依赖 DHooks

## 安装

将本目录中的 `left4dead2` 合并到服务器根目录：

```text
left4dead2/addons/sourcemod/plugins/xiaolinRM_idlefix.smx
left4dead2/addons/sourcemod/gamedata/xiaolinRM_idlefix.txt
```

## 说明

补丁在 `player_bot_replace` 后修正 `GoAwayFromKeyboard` 相关代码；`player_afk` 时恢复补丁。无控制台变量。
