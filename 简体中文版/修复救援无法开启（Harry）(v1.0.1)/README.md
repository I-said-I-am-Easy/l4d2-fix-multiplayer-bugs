# l4d_forcefinalestart_fix

> 修复救援无法开启：当地图使用 `ForceFinaleStart` 时，如果并非所有生还者都在 `FINALE` 属性 NAV 区域内，救援会卡住。

- 插件：`l4d_forcefinalestart_fix.smx`
- 源码：`l4d_forcefinalestart_fix.sp`
- 版本：`1.0.1-2026/12/29`
- 作者：Harry

## 支持环境

- Left 4 Dead 1 / Left 4 Dead 2 专用服务器
- SourceMod 1.11+
- MetaMod:Source 1.11+
- 必须安装 `left4dhooks`

## 安装

将本目录中的 `left4dead2` 合并到服务器根目录：

```text
left4dead2/addons/sourcemod/plugins/l4d_forcefinalestart_fix.smx
```

## 控制台变量

| cvar | 默认值 | 说明 |
|---|---|---|
| `l4d_forcefinalestart_fix_enable` | `1` | 插件总开关（0：关闭；1：开启） |

## v1.0.1 更新内容（2026-12-29）

- `OnMapStart` / `OnMapEnd` 清空缓存的 `CNavArea*` 列表并重置终局标志。
- `RequestFrame(Frame_RestoreNavAreas, g_iMapGen)` 增加地图 generation 校验，换图后旧地图的恢复回调会直接跳过。
- 遍历导航区域时跳过空地址，并补数组为空防护。
- 多 `trigger_finale` 的 `count > 1` 停用逻辑保持不变；`dune_05` 等地图仍按原设计记录错误并停用插件。
- 兼容性：cvar 未改动；正常终局行为不变。

## 说明

检测 `trigger_finale` 上的 `ForceFinaleStart` 输入，临时给所有 NAV 区域加上 `FINALE` 属性，下一帧恢复；不会影响 c2m5 / c8m5 这类需要电台触发救援的地图。
