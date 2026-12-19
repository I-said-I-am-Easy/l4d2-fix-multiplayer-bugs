# Parse Line Fix

> 修复 cfg 文件中无法执行的非 ASCII 字符，并将 `/* */` 解释为注释块。

## 功能

- 修复 cfg 文件包含非 ASCII 字符时无法执行的问题。
- 将 `/* */` 解释为注释块。

## 适用环境

- L4D1
- L4D2

## 示例

- CFG 文件：
  <br/>![CFG 文件](image/cfg.png)
- 修复前：
  <br/>![修复前](image/before.png)
- 修复后：
  <br/>![修复后](image/after.png)

## 控制台变量

```php
// 将 /* */ 解释为注释块
l4d2_parseline_fix_blockcomment "1"

// Parse Line Fix 插件版本
l4d2_parseline_fix_version
```

## 依赖

1. SourceMod 1.11.6820+ 或 [DHooks](https://forums.alliedmods.net/showpost.php?p=2588686)

## 安装

1. 将 `l4d2_parseline_fix.txt` 放到服务器的 `\addons\sourcemod\gamedata\` 文件夹。
2. 将 `l4d2_parseline_fix.smx` 放到服务器的 `\addons\sourcemod\plugins\` 文件夹。
