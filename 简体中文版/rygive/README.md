# rygive

> 多功能发放/物品菜单插件。

- 插件：`rygive.smx`
- 源码：`rygive.sp`
- 版本：`1.2.3b`
- 作者：sorallll

## 支持环境

- Left 4 Dead 2 专用服务器（Windows / Linux）
- SourceMod 1.11+（推荐 1.12）
- MetaMod:Source 1.11+
- 需要 DHooks（SourceMod 1.11+ 通常自带）

## 依赖

| 插件 | 作用 | 是否必须 |
|---|---|---|
| `left4dhooks` | 引擎函数与生还者相关 native | 必须 |
| `All_round_block_auto_idle` | 发放物品时临时允许一次自动闲置拦截 | 可选；缺少时自动跳过 |

## 安装

1. 将本目录中的 `left4dead2` 合并到服务器根目录，得到：
   - `left4dead2/addons/sourcemod/plugins/rygive.smx`
   - `left4dead2/addons/sourcemod/gamedata/rygive.txt`
   - `left4dead2/addons/sourcemod/gamedata/All_round_give_ammo.txt`（可选补弹功能）
2. 启动服务器后执行：

```text
sm plugins load rygive
sm plugins list
```


## 命令

| 命令 | 权限 | 说明 |
|---|---|---|
| `sm_rygive` | `ADMFLAG_ROOT` | 打开 Give Item Menu |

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
