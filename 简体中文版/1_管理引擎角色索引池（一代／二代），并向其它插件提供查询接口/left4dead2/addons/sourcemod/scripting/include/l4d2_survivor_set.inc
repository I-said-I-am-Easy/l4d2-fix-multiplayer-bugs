/**
 * 角色索引池（survivor_set）公共接口
 *
 * 由 l4d2_survivor_set_manager 提供。
 * 其它插件通过本接口读取"引擎当前实际使用哪一套角色索引池"，
 * 而不需要自己去读 cvar 或 hook 引擎。
 */
#if defined _l4d2_survivor_set_included
    #endinput
#endif
#define _l4d2_survivor_set_included

/**
 * 立即执行一次"最少重复角色"整理（等价于 sm_setleast）
 *
 * 由 l4d2_survivor_identity_setleast 提供。
 * manager 在 Identity_of_l4d2_in_l4d1_map 变为 0 时会调用它，
 * 把场上残留的 4-7 角色（一代图改二代池时才存在的索引）重新整理回去。
 */
native void L4D2_SetLeast_Run();

/**
 * 依赖探测：确认 l4d2_survivor_identity_setleast 已装载
 */
native bool L4D2_SetLeast_IsAvailable();

/**
 * 读取引擎当前实际使用的角色索引池
 *
 * @return 1 = 一代（0=Bill 1=Zoey 2=Louis 3=Francis）
 *         2 = 二代（0=Nick 1=Rochelle 2=Coach 3=Ellis 4=Bill 5=Zoey 6=Francis 7=Louis）
 */
native int L4D2_SurvivorSet_GetEffective();

/**
 * 索引池发生变化（换图 / 开关切换）
 *
 * @param newSet 新的有效索引池（1 或 2）
 */
forward void L4D2_OnSurvivorSetChanged(int newSet);
