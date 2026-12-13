# [L4D2] Cameo Isolation

> 阻止 L4D1 守卫者（客串）演出实体对生还者阵营生效，同时保留守卫者自身的演出

插件文件：`l4d2_cameo_isolation.smx`　源码：`l4d2_cameo_isolation.sp`　gamedata：`l4d2_cameo_isolation.txt`

## 支持环境

- 游戏：Left 4 Dead 2 专用服务器（Windows / Linux）
- 版本：**2243** 已验证（Windows 签名基于 2243 `server.dll`）；Linux 使用符号名
- SourceMod：**1.11+**（推荐 1.12）
- MetaMod:Source：**1.11+**
- 扩展：DHooks（SM 1.11+ 通常自带）
- 可选依赖：Left4DHooks（用于读取地图原始世代；没有它时插件不会启用客串保护）

## 依赖插件

- DHooks
- SDKTools（SourceMod 自带）
- Left4DHooks（推荐安装）

## 加载顺序

无强制前置依赖，可独立加载。

## 安装

| 平台 | 插件 | gamedata |
|---|---|---|
| Windows / Linux | `left4dead2/addons/sourcemod/plugins/l4d2_cameo_isolation.smx` | `left4dead2/addons/sourcemod/gamedata/l4d2_cameo_isolation.txt` |

## 控制台变量

| cvar | 默认值 | 说明 |
|---|---|---|
| `l4d2_cameo_enable` | `1` | 总开关（0：关闭 \| 1：开启） |
| `l4d2_cameo_debug` | `0` | 调试日志（0：关闭 \| 1：开启） |
| `l4d2_cameo_clean_unnamed_positions` | `1` | 清理无名的 `info_survivor_position`（0：关闭 \| 1：开启） |

> `l4d2_cameo_enable 0` 会同时停用：
> 客串出生期间的 `GetPlayerByCharacter` 过滤、站位/传送/`InputKill`/`InputRelease` 拦截、无名站位清理，以及延迟的守卫者补发输入。

默认 cfg 生成路径（开源整合包）：

```text
left4dead2/cfg/sourcemod/l4d2_cameo_isolation.cfg
```

## 本版处理内容

1. **客串出生隔离**
   - `InputSpawnSurvivor` 执行期间，让 `GetPlayerByCharacter` 只看到队伍 4 守卫者。
   - 即使队伍 2 已经存在同角色生还者，也不会阻止守卫者创建。

2. **站位输入补发**
   - 地图的 `!zoey` / `!louis` / `!francis` / `!bill` 输入只会命中先找到的生还者。
   - 插件拦下生还者后，把同样的 `TeleportToSurvivorPosition` 补发给同角色守卫者。

3. **解除站位补发**
   - 使用引擎完整的 `ReleaseFromSurvivorPosition` 输入。
   - 引擎会同时执行 `SetPlayerPositionEntity(NULL)` 和 `CancelCustomSequence()`，避免守卫者移动恢复但模型仍保持客串姿势。

4. **守卫者清理补偿**
   - 地图在回合重启/团灭时通过 `Kill` 清理客串守卫者。
   - 如果同角色队伍 2 生还者先被 `InputKill` 命中，原版只清一次的逻辑会停在生还者身上。
   - 插件在 `CBaseEntity::InputKill` 阶段拦下队伍 2 目标，并在同一帧清理同角色队伍 4 守卫者。

5. **无名站位动态清理**
   - 动态清理没有 `targetname` / `SurvivorName` 的 `info_survivor_position`。
   - 覆盖地图开局、团灭重启，以及游戏中途由 `point_template` 等实体新建的站位。
   - 保留所有有名字的起点、客串站位、救援/生存/清道夫站位。
   - 用于解决 c6m1 这类地图把无名站位散落在地图各处，导致额外 L4D1 生还者生成到错误位置的问题。

### 实测发现（2026-12-12）

- c6m1_riverbank 实际清理 **26 个**无名 `info_survivor_position`。
- c6m3_port、c2m1_highway 没有这种无名站位，清理数量为 **0**，原功能不受影响。
- 清理后，Louis / Bill 不再出现在地图各处，额外 L4D1 生还者回到正常出生位置。
- Linux 端 c6m1 之前出现的“生还者阵营已有同角色角色时，守卫者没有创建”问题，在本次清理后暂时没有复现。
- **因果关系尚未确认：** 引擎 `AddSurvivorBot` 本身不读取 `info_survivor_position`；清理更可能是通过减少额外生还者、改变角色占用/出生时序，间接让守卫者创建路径恢复正常。
- 如需确认直接因果，建议做两组对照：

```text
1. 同一张 c6m1：
   l4d2_cameo_clean_unnamed_positions 1
   l4d2_cameo_clean_unnamed_positions 0
   分别测试团灭重启和同名角色占用

2. 在 c6m3_port（没有无名站位）测试同样的同名角色场景：
   如果问题仍存在，说明它不是无名站位直接造成的；
   如果问题消失，说明还与地图或出生时序有关。
```

## 编译（可选）

```text
spcomp64.exe left4dead2/addons/sourcemod/scripting/l4d2_cameo_isolation.sp -i left4dead2/addons/sourcemod/scripting/include -o left4dead2/addons/sourcemod/plugins/l4d2_cameo_isolation.smx
```

编译依赖：SourceMod 标准 include、DHooks、SDKTools、Left4DHooks。

## Windows 测试环境

1. SteamCMD 下载 L4D2 Dedicated Server（AppID `222860`）。
2. 安装 MetaMod:Source Windows 版。
3. 安装 SourceMod Windows 版（建议 1.11 / 1.12）。
4. 确认 `sm exts list` 中存在 `dhooks`。
5. 合并本插件目录的 `left4dead2` 到服务器根目录。
6. 安装 Left4DHooks，并在 `sm plugins list` 中确认其运行。
7. 换图或 `sm plugins reload l4d2_cameo_isolation`。
8. 检查 `left4dead2/addons/sourcemod/logs/errors_*.log`。

> Windows 签名只匹配 2243 版 `server.dll`；服务器更新导致签名失效时需要重新生成。

## 测试要点

- L4D1 守卫者演出不应影响生还者阵营，同时守卫者自身演出保留。
- 解除站位后守卫者可以移动，模型动画也应恢复正常。
- 队伍 2 生还者挡住守卫者清理时，同角色守卫者应被正常清掉。
- 更换角色时不应出现 `Client index ... is invalid`。

## 备注

- 只影响 L4D1 守卫者（客串）演出实体，正常生还者不受影响。

## 视频演示

[Bilibili 视频演示](https://www.bilibili.com/video/BV1b1C2zgEZa/)
