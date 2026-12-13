# actions拓展

> **硬依赖（4_ 组）**：本目录必须和 `4_修复多角色情况下Witch的目标异常` 一起安装。Witch 插件通过 actions 扩展接管 `WitchAttack` / `WitchKillIncapVictim` 的 NextBot 行为回调，缺少 actions 时无法正常运行。

由于我使用的重译版 actions 需要收费，因此该整合包中的 actions 为开源版本，存在以下 BUG：

- 新旧行为指针相同时，先删除再使用的问题。
- 行为归属变化后，缓存漏删、残留失效指针的问题。
- 逻辑实体引用被直接用作数组下标的问题。

可以调整 `update_frequency`，让 AI 不要在每个游戏刻更新，能尽可能避免内存泄漏。