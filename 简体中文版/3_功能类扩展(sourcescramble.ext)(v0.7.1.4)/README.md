# Source Scramble 功能类扩展（sourcescramble.ext）

> 通过配置加载汇编补丁的 SourceMod 扩展与辅助插件。

- 扩展版本：`0.7.1.4`
- 管理插件：`sourcescramble_manager.smx`
- 管理插件版本：`1.2.0`
- 作者：nosoop
- 项目：https://github.com/nosoop/SMExt-SourceScramble

## 支持环境

- Left 4 Dead 2 专用服务器（Windows / Linux）
- SourceMod 1.11+（推荐 1.12）
- MetaMod:Source 1.11+

## 安装

将本目录中的 `left4dead2` 合并到服务器根目录：

```text
left4dead2/addons/sourcemod/extensions/sourcescramble.ext.dll   （Windows）
left4dead2/addons/sourcemod/extensions/sourcescramble.ext.so    （Linux）
left4dead2/addons/sourcemod/plugins/sourcescramble_manager.smx
```

启动服务器后确认扩展已加载：

```text
sm exts list
```

应看到 `sourcescramble`。

## 配置

辅助插件读取：

```text
left4dead2/addons/sourcemod/configs/sourcescramble_manager.cfg
left4dead2/addons/sourcemod/configs/sourcescramble/*.cfg
```

配置格式与 `MemoryPatch` 的 gamedata 条目对应；示例和详细说明见上游项目 README。

## 编译

```text
spcomp64.exe left4dead2/addons/sourcemod/scripting/sourcescramble_manager.sp -i left4dead2/addons/sourcemod/scripting/include -o left4dead2/addons/sourcemod/plugins/sourcescramble_manager.smx
```
