#if defined _l4d2_defibrillator_fix_included
    #endinput
#endif
#define _l4d2_defibrillator_fix_included

/**
 * Called by l4d2_defibrillator_fix when a survivor death model is created.
 *
 * @param iClient      Player index of the dead survivor
 * @param iDeathModel  Entity index of the survivor_death_model belonging to that player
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
