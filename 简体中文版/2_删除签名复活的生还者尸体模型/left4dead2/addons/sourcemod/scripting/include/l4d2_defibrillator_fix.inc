#if defined _l4d2_defibrillator_fix_included
    #endinput
#endif
#define _l4d2_defibrillator_fix_included

/**
 * 由 l4d2_defibrillator_fix 在创建生还者死亡模型时触发。
 *
 * @param iClient      死亡的生还者玩家索引
 * @param iDeathModel  该玩家对应的 survivor_death_model 实体索引
 * @noreturn
 */
forward void L4D2_OnSurvivorDeathModelCreated(int iClient, int iDeathModel);

public SharedPlugin __pl_l4d2_defibrillator_fix =
{
    name = "l4d2_defibrillator_fix",
    file = "l4d2_defibrillator_fix.smx",
#if defined REQUIRE_PLUGIN
    required = 1,
#else
    required = 0,
#endif
};
