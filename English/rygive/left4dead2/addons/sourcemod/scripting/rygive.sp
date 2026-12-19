#pragma semicolon 1
#pragma newdecls required
#include <sourcemod>
#include <colors>
#include <left4dhooks>
// Optional dependency: the allow-once interface of [L4D2] Block Auto Idle.
// Its .inc is not included in the source to avoid a hard compile-time dependency.
native void BlockAutoIdle_AllowOnce(int client);

// Engine native ammo-refill function (CBaseCombatCharacter::GiveAmmo)
//   Passing a large value refills completely: internally clamped by GetAmmoDef()->MaxCarry(),
//   the same logic the game uses when picking up ammo (even the AmmoPickup sound is identical).
//   gamedata: All_round_give_ammo.txt
Handle g_hSDK_GiveAmmo;
ConVar g_hDebug;

#define PLUGIN_NAME        "rygive"
#define PLUGIN_AUTHOR      "sorallll"
#define PLUGIN_DESCRIPTION "Multi-purpose item menu"
#define PLUGIN_VERSION     "1.2.3b"
#define PLUGIN_URL         ""

#define GAMEDATA           "rygive"
#define NAME_CreateSmoker  "NextBotCreatePlayerBot<Smoker>"
#define NAME_CreateBoomer  "NextBotCreatePlayerBot<Boomer>"
#define NAME_CreateHunter  "NextBotCreatePlayerBot<Hunter>"
#define NAME_CreateSpitter "NextBotCreatePlayerBot<Spitter>"
#define NAME_CreateJockey  "NextBotCreatePlayerBot<Jockey>"
#define NAME_CreateCharger "NextBotCreatePlayerBot<Charger>"
#define NAME_CreateTank    "NextBotCreatePlayerBot<Tank>"

StringMap
    g_smSteamIDs,
    g_smMeleeTrans;

ArrayList
    g_aMeleeScripts;

Handle
    g_hSDK_TerrorNavMesh_GetLastCheckpoint,
    g_hSDK_Checkpoint_GetLargestArea,
    g_hSDK_NextBotCreatePlayerBot_Smoker,
    g_hSDK_NextBotCreatePlayerBot_Boomer,
    g_hSDK_NextBotCreatePlayerBot_Hunter,
    g_hSDK_NextBotCreatePlayerBot_Spitter,
    g_hSDK_NextBotCreatePlayerBot_Jockey,
    g_hSDK_NextBotCreatePlayerBot_Charger,
    g_hSDK_NextBotCreatePlayerBot_Tank;

Address
    g_pZombieManager,
    g_pStatsCondition;

int
    g_iFunction[MAXPLAYERS + 1],
    g_iSelection[MAXPLAYERS + 1],
    g_iOff_m_nFallenSurvivors,
    g_iOff_m_FallenSurvivorTimer;

static const int
    g_iTargetTeam[] = {
        0,
        1,
        2,
        3
    };

float
    g_fSpeedUp[MAXPLAYERS + 1] = { 1.0, ... };

bool
    g_bLateLoad,
    g_bDebugMode,
    g_bWeaponHandling,
    g_bGodMode[MAXPLAYERS + 1],
    g_bIgnoreAbility[MAXPLAYERS + 1];

char
    g_sNamedItem[MAXPLAYERS + 1][64];

static const char
    g_sTargetTeam[][] = {
        "Idle (survivors only)",
        "Spectator",
        "Survivor",
        "Infected"
    },
    g_sZombieClass[][] = { "smoker", "boomer", "hunter", "spitter", "jockey", "charger", "tank" }, g_sMeleeModels[][] = { "models/weapons/melee/v_fireaxe.mdl", "models/weapons/melee/w_fireaxe.mdl", "models/weapons/melee/v_frying_pan.mdl", "models/weapons/melee/w_frying_pan.mdl", "models/weapons/melee/v_machete.mdl", "models/weapons/melee/w_machete.mdl", "models/weapons/melee/v_bat.mdl", "models/weapons/melee/w_bat.mdl", "models/weapons/melee/v_crowbar.mdl", "models/weapons/melee/w_crowbar.mdl", "models/weapons/melee/v_cricket_bat.mdl", "models/weapons/melee/w_cricket_bat.mdl", "models/weapons/melee/v_tonfa.mdl", "models/weapons/melee/w_tonfa.mdl", "models/weapons/melee/v_katana.mdl", "models/weapons/melee/w_katana.mdl", "models/weapons/melee/v_electric_guitar.mdl", "models/weapons/melee/w_electric_guitar.mdl", "models/v_models/v_knife_t.mdl", "models/w_models/weapons/w_knife_t.mdl", "models/weapons/melee/v_golfclub.mdl", "models/weapons/melee/w_golfclub.mdl", "models/weapons/melee/v_shovel.mdl", "models/weapons/melee/w_shovel.mdl", "models/weapons/melee/v_pitchfork.mdl", "models/weapons/melee/w_pitchfork.mdl", "models/weapons/melee/v_riotshield.mdl", "models/weapons/melee/w_riotshield.mdl" }, g_sSpecialModels[][] = { "models/infected/smoker.mdl", "models/infected/boomer.mdl", "models/infected/hunter.mdl", "models/infected/spitter.mdl", "models/infected/jockey.mdl", "models/infected/charger.mdl", "models/infected/hulk.mdl", "models/infected/witch.mdl", "models/infected/witch_bride.mdl" }, g_sUncommonModels[][] = {
        "models/infected/common_male_riot.mdl",
        "models/infected/common_male_ceda.mdl",
        "models/infected/common_male_clown.mdl",
        "models/infected/common_male_mud.mdl",
        "models/infected/common_male_roadcrew.mdl",
        "models/infected/common_male_jimmy.mdl",
        "models/infected/common_male_fallen_survivor.mdl",
    },
    g_sMeleeName[][] = {
        "fireaxe",            //Axe
        "frying_pan",         //Frying pan
        "machete",            //Machete
        "baseball_bat",       //Baseball bat
        "crowbar",            //Crowbar
        "cricket_bat",        //Cricket bat
        "tonfa",              //Tonfa
        "katana",             //Katana
        "electric_guitar",    //Guitar
        "knife",              //Knife
        "golfclub",           //Golf club
        "shovel",             //Shovel
        "pitchfork",          //Pitchfork
        "riotshield",         //Shield
    };

// Must mirror enum L4D2WeaponType from the WeaponHandling extension's public API.
// WH_On* callbacks receive weapontype values produced from that enum, so do not remove members or change their order/values.
enum L4D2WeaponType
{
    L4D2WeaponType_Unknown = 0,
    L4D2WeaponType_Pistol,
    L4D2WeaponType_Magnum,
    L4D2WeaponType_Rifle,
    L4D2WeaponType_RifleAk47,
    L4D2WeaponType_RifleDesert,
    L4D2WeaponType_RifleM60,
    L4D2WeaponType_RifleSg552,
    L4D2WeaponType_HuntingRifle,
    L4D2WeaponType_SniperAwp,
    L4D2WeaponType_SniperMilitary,
    L4D2WeaponType_SniperScout,
    L4D2WeaponType_SMG,
    L4D2WeaponType_SMGSilenced,
    L4D2WeaponType_SMGMp5,
    L4D2WeaponType_Autoshotgun,
    L4D2WeaponType_AutoshotgunSpas,
    L4D2WeaponType_Pumpshotgun,
    L4D2WeaponType_PumpshotgunChrome,
    L4D2WeaponType_Molotov,
    L4D2WeaponType_Pipebomb,
    L4D2WeaponType_FirstAid,
    L4D2WeaponType_Pills,
    L4D2WeaponType_Gascan,
    L4D2WeaponType_Oxygentank,
    L4D2WeaponType_Propanetank,
    L4D2WeaponType_Vomitjar,
    L4D2WeaponType_Adrenaline,
    L4D2WeaponType_Chainsaw,
    L4D2WeaponType_Defibrilator,
    L4D2WeaponType_GrenadeLauncher,
    L4D2WeaponType_Melee,
    L4D2WeaponType_UpgradeFire,
    L4D2WeaponType_UpgradeExplosive,
    L4D2WeaponType_BoomerClaw,
    L4D2WeaponType_ChargerClaw,
    L4D2WeaponType_HunterClaw,
    L4D2WeaponType_JockeyClaw,
    L4D2WeaponType_SmokerClaw,
    L4D2WeaponType_SpitterClaw,
    L4D2WeaponType_TankClaw,
    L4D2WeaponType_Gnome
}

public void
    OnLibraryAdded(const char[] name)
{
    if (strcmp(name, "WeaponHandling") == 0)
        g_bWeaponHandling = true;
}

public void OnLibraryRemoved(const char[] name)
{
    if (strcmp(name, "WeaponHandling") == 0)
        g_bWeaponHandling = false;
}

public APLRes AskPluginLoad2(Handle myself, bool late, char[] error, int err_max)
{
    g_bLateLoad = late;

    // [L4D2] Block Auto Idle is an optional dependency: this plugin loads normally when it is not installed.
    MarkNativeAsOptional("BlockAutoIdle_AllowOnce");
    return APLRes_Success;
}

public void OnAllPluginsLoaded()
{
    g_pZombieManager = L4D_GetPointer(POINTER_ZOMBIEMANAGER);
}

public Plugin myinfo =
{
    name        = PLUGIN_NAME,
    author      = PLUGIN_AUTHOR,
    description = PLUGIN_DESCRIPTION,
    version     = PLUGIN_VERSION,
    url         = PLUGIN_URL
};

public void OnPluginStart()
{
    LoadTranslations("rygive.phrases");

    InitData();

    g_smSteamIDs    = new StringMap();
    g_smMeleeTrans  = new StringMap();
    g_aMeleeScripts = new ArrayList(ByteCountToCells(64));

    CreateConVar("rygive_version", PLUGIN_VERSION, "Give Item Menu plugin version.", FCVAR_NOTIFY | FCVAR_DONTRECORD);
    g_hDebug = CreateConVar("rygive_debug", "0", "=== Whether to output ryGive debug logs (0: No | 1: Yes) === ", FCVAR_NOTIFY, true, 0.0, true, 1.0);

    HookEvent("player_disconnect", Event_PlayerDisconnect, EventHookMode_Pre);
    RegAdminCmd("sm_rygive", cmdRygive, ADMFLAG_ROOT, "rygive");

    g_smMeleeTrans.SetString("fireaxe", "MeleeAxe");
    g_smMeleeTrans.SetString("frying_pan", "MeleeFryingPan");
    g_smMeleeTrans.SetString("machete", "MeleeMachete");
    g_smMeleeTrans.SetString("baseball_bat", "MeleeBaseballBat");
    g_smMeleeTrans.SetString("crowbar", "MeleeCrowbar");
    g_smMeleeTrans.SetString("cricket_bat", "MeleeCricketBat");
    g_smMeleeTrans.SetString("tonfa", "MeleeTonfa");
    g_smMeleeTrans.SetString("katana", "MeleeKatana");
    g_smMeleeTrans.SetString("electric_guitar", "MeleeElectricGuitar");
    g_smMeleeTrans.SetString("knife", "MeleeKnife");
    g_smMeleeTrans.SetString("golfclub", "MeleeGolfClub");
    g_smMeleeTrans.SetString("shovel", "MeleeShovel");
    g_smMeleeTrans.SetString("pitchfork", "MeleePitchfork");
    g_smMeleeTrans.SetString("riotshield", "MeleeShield");
    g_smMeleeTrans.SetString("riot_shield", "MeleeShield");
    g_smMeleeTrans.SetString("chainsaw", "MeleeChainsaw");

    if (g_bLateLoad)
    {
        for (int i = 1; i <= MaxClients; i++)
        {
            if (IsClientInGame(i))
                OnClientPutInServer(i);
        }
    }
}

public void OnPluginEnd()
{
    StatsConditionPatch(false);
}

public void OnClientDisconnect(int client)
{
    g_fSpeedUp[client] = 1.0;
    g_bGodMode[client] = false;
}

public void OnClientPutInServer(int client)
{
    SDKHook(client, SDKHook_OnTakeDamage, OnTakeDamage);
}

Action OnTakeDamage(int victim)
{
    if (!g_bGodMode[victim])
        return Plugin_Continue;

    return Plugin_Handled;
}

public void OnClientPostAdminCheck(int client)
{
    if (!g_bDebugMode || IsFakeClient(client))
        return;

    if (CheckCommandAccess(client, "", ADMFLAG_ROOT))
        return;

    char sSteamID[32];
    GetClientAuthId(client, AuthId_Steam2, sSteamID, sizeof sSteamID);
    bool allow;
    if (!g_smSteamIDs.GetValue(sSteamID, allow))
        KickClient(client, "Server is in debug mode...");
}

public void OnMapStart()
{
    int i;
    for (; i < sizeof g_sMeleeModels; i++)
    {
        if (!IsModelPrecached(g_sMeleeModels[i]))
            PrecacheModel(g_sMeleeModels[i], true);
    }

    for (i = 0; i < sizeof g_sSpecialModels; i++)
    {
        if (!IsModelPrecached(g_sSpecialModels[i]))
            PrecacheModel(g_sSpecialModels[i], true);
    }

    for (i = 0; i < sizeof g_sUncommonModels; i++)
    {
        if (!IsModelPrecached(g_sUncommonModels[i]))
            PrecacheModel(g_sUncommonModels[i], true);
    }

    char buffer[64];
    for (i = 0; i < sizeof g_sMeleeName; i++)
    {
        FormatEx(buffer, sizeof buffer, "scripts/melee/%s.txt", g_sMeleeName[i]);
        if (!IsGenericPrecached(buffer))
            PrecacheGeneric(buffer, true);
    }

    GetMeleeStringTable();
}

/**
 * Subscribe to InfoEditor's melee weapon list update notification.
 *
 * Background: this plugin snapshots the melee list only once in OnMapStart; but info_editor
 * rewrites meleeweapons after the map finishes loading (for example adding knife, golfclub per config),
 * without a refresh the menu would be missing these melee weapons.
 */
public void InfoEditor_OnMeleeWeaponsUpdated()
{
    GetMeleeStringTable();

    DebugPrint("[rygive] Melee list refreshed, %d entries", g_aMeleeScripts.Length);
}

void GetMeleeStringTable()
{
    g_aMeleeScripts.Clear();
    int table = FindStringTable("meleeweapons");
    if (table != INVALID_STRING_TABLE)
    {
        int  num = GetStringTableNumStrings(table);
        char melee[64];
        for (int i; i < num; i++)
        {
            ReadStringTable(table, i, melee, sizeof melee);
            g_aMeleeScripts.PushString(melee);
        }
    }
    // Manually add the chainsaw (the chainsaw uses the primary weapon slot and is not in the meleeweapons string table)
    g_aMeleeScripts.PushString("chainsaw");
}

void Event_PlayerDisconnect(Event event, const char[] name, bool dontBroadcast)
{
    if (!g_bDebugMode)
        return;

    int client = GetClientOfUserId(event.GetInt("userid"));
    if (client && IsFakeClient(client))
        return;

    if (RealPlayerExist(client))
        return;

    g_bDebugMode = false;
    g_smSteamIDs.Clear();
}

bool RealPlayerExist(int exclude)
{
    for (int client = 1; client <= MaxClients; client++)
    {
        if (client != exclude && IsClientConnected(client) && !IsFakeClient(client))
            return true;
    }
    return false;
}

Action cmdRygive(int client, int args)
{
    if (!client || !IsClientInGame(client) || IsFakeClient(client))
        return Plugin_Handled;

    Rygive(client);
    return Plugin_Handled;
}

void Rygive(int client)
{
    Menu menu = new Menu(Rygive_MenuHandler);
    TMenuTitle(menu, client, "MainTitle");
    TMenuAddItem(menu, client, "w", "Weapons");
    TMenuAddItem(menu, client, "i", "Items");
    TMenuAddItem(menu, client, "z", "Infect");
    TMenuAddItem(menu, client, "m", "Misc");
    TMenuAddItem(menu, client, "t", "TeamControl");
    if (g_bWeaponHandling)
        TMenuAddItem(menu, client, "c", "WeaponHandling");
    if (GetClientImmunityLevel(client) > 98)
        TMenuAddItem(menu, client, "d", !g_bDebugMode ? "DebugOn" : "DebugOff");

    menu.ExitBackButton = true;
    menu.Display(client, MENU_TIME_FOREVER);
}

int GetClientImmunityLevel(int client)
{
    char sSteamID[32];
    GetClientAuthId(client, AuthId_Steam2, sSteamID, sizeof sSteamID);
    AdminId admin = FindAdminByIdentity(AUTHMETHOD_STEAM, sSteamID);
    if (admin == INVALID_ADMIN_ID)
        return -999;

    return admin.ImmunityLevel;
}

int Rygive_MenuHandler(Menu menu, MenuAction action, int client, int param2)
{
    switch (action)
    {
        case MenuAction_Select:
        {
            char item[2];
            menu.GetItem(param2, item, sizeof item);
            switch (item[0])
            {
                case 'w':
                    Weapon(client);

                case 'i':
                    Item(client, 0);

                case 'z':
                    Infected(client, 0);

                case 'm':
                    Miscell(client, 0);

                case 't':
                    SwitchTeam(client, 0);

                case 'c':
                    SpeedUp(client, 0);

                case 'd':
                    DebugMode(client);
            }
        }

        case MenuAction_End:
            delete menu;
    }

    return 0;
}

void Weapon(int client)
{
    Menu menu = new Menu(Weapons_MenuHandler);
    TMenuTitle(menu, client, "MenuWeapons");
    TMenuAddItem(menu, client, "", "Guns");
    TMenuAddItem(menu, client, "", "Melee");
    menu.ExitBackButton = true;
    menu.Display(client, MENU_TIME_FOREVER);
}

int Weapons_MenuHandler(Menu menu, MenuAction action, int client, int param2)
{
    switch (action)
    {
        case MenuAction_Select:
        {
            g_iSelection[client] = menu.Selection;
            switch (param2)
            {
                case 0:
                    Gun(client, 0);

                case 1:
                    Melee(client, 0);
            }
        }

        case MenuAction_Cancel:
        {
            if (param2 == MenuCancel_ExitBack)
                Rygive(client);
        }

        case MenuAction_End:
            delete menu;
    }

    return 0;
}

void Gun(int client, int item)
{
    Menu menu = new Menu(Gun_MenuHandler);
    TMenuTitle(menu, client, "Guns");
    TMenuAddItem(menu, client, "pistol", "Pistol");
    TMenuAddItem(menu, client, "pistol_magnum", "Magnum");
    TMenuAddItem(menu, client, "smg", "UziSmg");
    menu.AddItem("smg_mp5", "MP5");
    TMenuAddItem(menu, client, "smg_silenced", "MacSmg");
    TMenuAddItem(menu, client, "pumpshotgun", "PumpShotgun");
    TMenuAddItem(menu, client, "shotgun_chrome", "ChromeShotgun");
    TMenuAddItem(menu, client, "rifle", "M16Rifle");
    menu.AddItem("rifle_ak47", "AK47");
    menu.AddItem("rifle_sg552", "SG552");
    TMenuAddItem(menu, client, "rifle_desert", "DesertRifle");
    TMenuAddItem(menu, client, "autoshotgun", "AutoShotgunL4D1");
    TMenuAddItem(menu, client, "shotgun_spas", "CombatShotgunL4D2");
    TMenuAddItem(menu, client, "hunting_rifle", "HuntingRifle");
    TMenuAddItem(menu, client, "sniper_military", "MilitarySniper");
    TMenuAddItem(menu, client, "sniper_scout", "Scout");
    menu.AddItem("sniper_awp", "AWP");
    menu.AddItem("rifle_m60", "M60");
    TMenuAddItem(menu, client, "grenade_launcher", "GrenadeLauncher");
    menu.ExitBackButton = true;
    menu.DisplayAt(client, item, MENU_TIME_FOREVER);
}

int Gun_MenuHandler(Menu menu, MenuAction action, int client, int param2)
{
    switch (action)
    {
        case MenuAction_Select:
        {
            char item[64];
            menu.GetItem(param2, item, sizeof item);
            g_iFunction[client]  = 1;
            g_iSelection[client] = menu.Selection;
            FormatEx(g_sNamedItem[client], sizeof g_sNamedItem, "give %s", item);
            ShowAliveSur(client);
        }

        case MenuAction_Cancel:
        {
            if (param2 == MenuCancel_ExitBack)
                Weapon(client);
        }

        case MenuAction_End:
            delete menu;
    }

    return 0;
}

void Melee(int client, int item)
{
    Menu menu = new Menu(Melee_MenuHandler);
    TMenuTitle(menu, client, "Melee");

    char melee[64];
    char trans[64];
    int  count = g_aMeleeScripts.Length;
    for (int i; i < count; i++)
    {
        g_aMeleeScripts.GetString(i, melee, sizeof melee);
        if (!g_smMeleeTrans.GetString(melee, trans, sizeof trans))
        {
            // Unregistered melee scripts have no translation key (for example "finger").
            // Show the script name directly; do not pass it to TMenuAddItem's "%t".
            menu.AddItem(melee, melee);
            continue;
        }

        TMenuAddItem(menu, client, melee, trans);
    }
    menu.ExitBackButton = true;
    menu.DisplayAt(client, item, MENU_TIME_FOREVER);
}

int Melee_MenuHandler(Menu menu, MenuAction action, int client, int param2)
{
    switch (action)
    {
        case MenuAction_Select:
        {
            char item[64];
            menu.GetItem(param2, item, sizeof item);
            g_iFunction[client]  = 2;
            g_iSelection[client] = menu.Selection;
            FormatEx(g_sNamedItem[client], sizeof g_sNamedItem, "give %s", item);
            ShowAliveSur(client);
        }

        case MenuAction_Cancel:
        {
            if (param2 == MenuCancel_ExitBack)
                Weapon(client);
        }

        case MenuAction_End:
            delete menu;
    }

    return 0;
}

void Item(int client, int item)
{
    Menu menu = new Menu(Item_MenuHandler);
    TMenuTitle(menu, client, "MenuItems");
    TMenuAddItem(menu, client, "health", "Health");
    TMenuAddItem(menu, client, "molotov", "Molotov");
    TMenuAddItem(menu, client, "pipe_bomb", "PipeBomb");
    TMenuAddItem(menu, client, "vomitjar", "BileJar");
    TMenuAddItem(menu, client, "first_aid_kit", "FirstAidKit");
    TMenuAddItem(menu, client, "defibrillator", "Defibrillator");
    TMenuAddItem(menu, client, "upgradepack_incendiary", "IncendiaryAmmoPack");
    TMenuAddItem(menu, client, "upgradepack_explosive", "ExplosiveAmmoPack");
    TMenuAddItem(menu, client, "adrenaline", "Adrenaline");
    TMenuAddItem(menu, client, "pain_pills", "PainPills");
    TMenuAddItem(menu, client, "gascan", "GasCan");
    TMenuAddItem(menu, client, "propanetank", "PropaneTank");
    TMenuAddItem(menu, client, "oxygentank", "OxygenTank");
    TMenuAddItem(menu, client, "fireworkcrate", "FireworksCrate");
    TMenuAddItem(menu, client, "cola_bottles", "ColaBottles");
    TMenuAddItem(menu, client, "gnome", "Gnome");
    TMenuAddItem(menu, client, "ammo", "Ammo");
    TMenuAddItem(menu, client, "incendiary_ammo", "IncendiaryAmmo");
    TMenuAddItem(menu, client, "explosive_ammo", "ExplosiveAmmo");
    TMenuAddItem(menu, client, "laser_sight", "LaserSight");
    menu.ExitBackButton = true;
    menu.DisplayAt(client, item, MENU_TIME_FOREVER);
}

int Item_MenuHandler(Menu menu, MenuAction action, int client, int param2)
{
    switch (action)
    {
        case MenuAction_Select:
        {
            char item[64];
            menu.GetItem(param2, item, sizeof item);
            g_iFunction[client]  = 3;
            g_iSelection[client] = menu.Selection;

            if (param2 < 17)
                FormatEx(g_sNamedItem[client], sizeof g_sNamedItem, "give %s", item);
            else
                FormatEx(g_sNamedItem[client], sizeof g_sNamedItem, "upgrade_add %s", item);

            ShowAliveSur(client);
        }

        case MenuAction_Cancel:
        {
            if (param2 == MenuCancel_ExitBack)
                Rygive(client);
        }

        case MenuAction_End:
            delete menu;
    }

    return 0;
}

void Infected(int client, int item)
{
    Menu menu = new Menu(Infected_MenuHandler);
    TMenuTitle(menu, client, "MenuInfect");
    menu.AddItem("Smoker", "Smoker");
    menu.AddItem("Boomer", "Boomer");
    menu.AddItem("Hunter", "Hunter");
    menu.AddItem("Spitter", "Spitter");
    menu.AddItem("Jockey", "Jockey");
    menu.AddItem("Charger", "Charger");
    menu.AddItem("Tank", "Tank");
    menu.AddItem("Witch", "Witch");
    TMenuAddItem(menu, client, "Witch_Bride", "BrideWitch");
    TMenuAddItem(menu, client, "7", "CommonInfected");
    menu.AddItem("0", "Riot");
    menu.AddItem("1", "Ceda");
    menu.AddItem("2", "Clown");
    menu.AddItem("3", "Mudmen");
    menu.AddItem("4", "Roadworker");
    menu.AddItem("5", "Jimmie Gibbs");
    menu.AddItem("6", "Fallen Survivor");
    menu.ExitBackButton = true;
    menu.DisplayAt(client, item, MENU_TIME_FOREVER);
}

int Infected_MenuHandler(Menu menu, MenuAction action, int client, int param2)
{
    switch (action)
    {
        case MenuAction_Select:
        {
            char item[32];
            menu.GetItem(param2, item, sizeof item);
            int kicked;
            if (GetClientCount(false) >= MaxClients - 1)
            {
                TChat(client, "", "KickDeadBots");
                kicked = KickDeadInfectedBots(client);
            }

            if (!kicked)
                CreateInfected(client, item);
            else {
                DataPack dPack = new DataPack();
                dPack.WriteCell(client);
                dPack.WriteString(item);
                RequestFrame(NextFrame_CreateInfected, dPack);
            }

            Infected(client, menu.Selection);
        }

        case MenuAction_Cancel:
        {
            if (param2 == MenuCancel_ExitBack)
                Rygive(client);
        }

        case MenuAction_End:
            delete menu;
    }

    return 0;
}

int KickDeadInfectedBots(int client)
{
    int kickedBots;
    for (int loopClient = 1; loopClient <= MaxClients; loopClient++)
    {
        if (!IsClientInGame(loopClient) || GetClientTeam(client) != 3 || !IsFakeClient(loopClient) || IsPlayerAlive(loopClient))
            continue;

        KickClient(loopClient);
        kickedBots++;
    }

    if (kickedBots > 0)
        TChat(client, "", "KickedBots", kickedBots);

    return kickedBots;
}

void NextFrame_CreateInfected(DataPack dPack)
{
    dPack.Reset();
    char buffer[32];
    int  client = dPack.ReadCell();
    dPack.ReadString(buffer, sizeof buffer);
    delete dPack;

    CreateInfected(client, buffer);
}

// https://github.com/ProdigySim/DirectInfectedSpawn
int CreateInfected(int client, const char[] zombie)
{
    float vEnd[3];
    if (!GetTeleportEndPoint(client, vEnd))
        return -1;

    return _CreateInfected(zombie, vEnd, NULL_VECTOR);
}

int _CreateInfected(const char[] zombie, const float vPos[3], const float vAng[3])
{
    int ent = -1;
    if (strncmp(zombie, "Witch", 5, false) == 0)
    {
        ent = CreateEntityByName("witch");
        if (ent == -1)
            return -1;

        TeleportEntity(ent, vPos, vAng, NULL_VECTOR);
        DispatchSpawn(ent);

        if (strlen(zombie) > 5)
            SetEntityModel(ent, g_sSpecialModels[8]);
    }
    else if (strcmp(zombie, "Smoker", false) == 0) {
        ent = SDKCall(g_hSDK_NextBotCreatePlayerBot_Smoker, "Smoker");
        if (ent == -1)
            return -1;

        InitializeSpecial(ent, vPos, vAng);
    }
    else if (strcmp(zombie, "Boomer", false) == 0) {
        ent = SDKCall(g_hSDK_NextBotCreatePlayerBot_Boomer, "Boomer");
        if (ent == -1)
            return -1;

        InitializeSpecial(ent, vPos, vAng);
    }
    else if (strcmp(zombie, "Hunter", false) == 0) {
        ent = SDKCall(g_hSDK_NextBotCreatePlayerBot_Hunter, "Hunter");
        if (ent == -1)
            return -1;

        InitializeSpecial(ent, vPos, vAng);
    }
    else if (strcmp(zombie, "Spitter", false) == 0) {
        ent = SDKCall(g_hSDK_NextBotCreatePlayerBot_Spitter, "Spitter");
        if (ent == -1)
            return -1;

        InitializeSpecial(ent, vPos, vAng);
    }
    else if (strcmp(zombie, "Jockey", false) == 0) {
        ent = SDKCall(g_hSDK_NextBotCreatePlayerBot_Jockey, "Jockey");
        if (ent == -1)
            return -1;

        InitializeSpecial(ent, vPos, vAng);
    }
    else if (strcmp(zombie, "Charger", false) == 0) {
        ent = SDKCall(g_hSDK_NextBotCreatePlayerBot_Charger, "Charger");
        if (ent == -1)
            return -1;

        InitializeSpecial(ent, vPos, vAng);
    }
    else if (strcmp(zombie, "Tank", false) == 0) {
        ent = SDKCall(g_hSDK_NextBotCreatePlayerBot_Tank, "Tank");
        if (ent == -1)
            return -1;

        InitializeSpecial(ent, vPos, vAng);
    }
    else {
        ent = CreateEntityByName("infected");
        if (ent == -1)
            return -1;

        int pos = StringToInt(zombie);
        if (pos < 7)
            SetEntityModel(ent, g_sUncommonModels[pos]);

        SetEntProp(ent, Prop_Data, "m_nNextThinkTick", RoundToNearest(GetGameTime() / GetTickInterval()) + 5);
        TeleportEntity(ent, vPos, vAng, NULL_VECTOR);

        if (pos != 6)
        {
            DispatchSpawn(ent);
            ActivateEntity(ent);
        }
        else {
            int   m_nFallenSurvivor = LoadFromAddress(g_pZombieManager + view_as<Address>(g_iOff_m_nFallenSurvivors), NumberType_Int32);
            float m_timestamp       = view_as<float>(LoadFromAddress(g_pZombieManager + view_as<Address>(g_iOff_m_FallenSurvivorTimer) + view_as<Address>(8), NumberType_Int32));
            StoreToAddress(g_pZombieManager + view_as<Address>(g_iOff_m_nFallenSurvivors), 0, NumberType_Int32);
            StoreToAddress(g_pZombieManager + view_as<Address>(g_iOff_m_FallenSurvivorTimer) + view_as<Address>(8), view_as<int>(0.0), NumberType_Int32);
            DispatchSpawn(ent);
            ActivateEntity(ent);
            StoreToAddress(g_pZombieManager + view_as<Address>(g_iOff_m_nFallenSurvivors), m_nFallenSurvivor + LoadFromAddress(g_pZombieManager + view_as<Address>(g_iOff_m_nFallenSurvivors), NumberType_Int32), NumberType_Int32);
            StoreToAddress(g_pZombieManager + view_as<Address>(g_iOff_m_FallenSurvivorTimer) + view_as<Address>(8), view_as<int>(m_timestamp), NumberType_Int32);
        }
    }

    return ent;
}

void InitializeSpecial(int ent, const float vPos[3], const float vAng[3])
{
    ChangeClientTeam(ent, 3);
    SetEntProp(ent, Prop_Send, "m_usSolidFlags", 16);
    SetEntProp(ent, Prop_Send, "movetype", 2);
    SetEntProp(ent, Prop_Send, "deadflag", 0);
    SetEntProp(ent, Prop_Send, "m_lifeState", 0);
    SetEntProp(ent, Prop_Send, "m_iObserverMode", 0);
    SetEntProp(ent, Prop_Send, "m_iPlayerState", 0);
    SetEntProp(ent, Prop_Send, "m_zombieState", 0);
    DispatchSpawn(ent);
    TeleportEntity(ent, vPos, vAng, NULL_VECTOR);
}

void Miscell(int client, int item)
{
    Menu menu = new Menu(Miscell_MenuHandler);
    TMenuTitle(menu, client, "MenuMisc");
    TMenuAddItem(menu, client, "a", "Incapacitate");
    TMenuAddItem(menu, client, "b", "StripItems");
    TMenuAddItem(menu, client, "c", "Revive");
    TMenuAddItem(menu, client, "d", "Teleport");
    TMenuAddItem(menu, client, "e", "FriendlyFire");
    TMenuAddItem(menu, client, "f", "DamageImmunity");
    TMenuAddItem(menu, client, "g", "PanicEvent");
    TMenuAddItem(menu, client, "h", "KickAllBots");
    TMenuAddItem(menu, client, "i", "KillAllSI");
    TMenuAddItem(menu, client, "j", "SIControlImmunity");
    TMenuAddItem(menu, client, "k", "KillAllSurvivors");
    TMenuAddItem(menu, client, "l", "TeleportSurvivorsToStart");
    TMenuAddItem(menu, client, "m", "TeleportSurvivorsToEnd");
    menu.ExitBackButton = true;
    menu.DisplayAt(client, item, MENU_TIME_FOREVER);
}

int Miscell_MenuHandler(Menu menu, MenuAction action, int client, int param2)
{
    switch (action)
    {
        case MenuAction_Select:
        {
            char item[2];
            menu.GetItem(param2, item, sizeof item);
            g_iSelection[client] = menu.Selection;

            switch (item[0])
            {
                case 'a':
                    IncapSur(client, 0);
                case 'b':
                    StripSlot(client, 0);
                case 'c':
                    RespawnPlayer(client, 0);
                case 'd':
                    TeleportPlayer(client, 0);
                case 'e':
                    SetFriendlyFire(client);
                case 'f':
                    GodMode(client, 0);
                case 'g':
                    ForcePanicEvent(client);
                case 'h':
                    KickAllSurBot(client);
                case 'i':
                    SlayAllSI(client);
                case 'j':
                    IgnoreAbility(client, 0);
                case 'k':
                    SlayAllSur(client);
                case 'l':
                    WarpAllSurToStartArea(client);
                case 'm':
                    WarpAllSurToCheckpoint(client);
            }
        }

        case MenuAction_Cancel:
        {
            if (param2 == MenuCancel_ExitBack)
                Rygive(client);
        }

        case MenuAction_End:
            delete menu;
    }

    return 0;
}

void IncapSur(int client, int item)
{
    char info[12];
    char disp[MAX_NAME_LENGTH];
    Menu menu = new Menu(IncapSur_MenuHandler);
    TMenuTitle(menu, client, "TargetPlayer");
    TMenuAddItem(menu, client, "a", "All");
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || GetClientTeam(i) != 2 || !IsPlayerAlive(i))
            continue;

        FormatEx(info, sizeof info, "%d", GetClientUserId(i));
        FormatEx(disp, sizeof disp, "%N", i);
        menu.AddItem(info, disp);
    }
    menu.ExitBackButton = true;
    menu.DisplayAt(client, item, MENU_TIME_FOREVER);
}

int IncapSur_MenuHandler(Menu menu, MenuAction action, int client, int param2)
{
    switch (action)
    {
        case MenuAction_Select:
        {
            char item[12];
            menu.GetItem(param2, item, sizeof item);
            if (item[0] == 'a')
            {
                for (int i = 1; i <= MaxClients; i++)
                    Incap(i);

                Miscell(client, 0);
            }
            else {
                int target = GetClientOfUserId(StringToInt(item));
                if (target && IsClientInGame(target))
                    Incap(target);

                IncapSur(client, menu.Selection);
            }
        }

        case MenuAction_Cancel:
        {
            if (param2 == MenuCancel_ExitBack)
                Miscell(client, 0);
        }

        case MenuAction_End:
            delete menu;
    }

    return 0;
}

void Incap(int client)
{
    if (IsClientInGame(client) && GetClientTeam(client) == 2 && IsPlayerAlive(client) && !L4D_IsPlayerIncapacitated(client))
    {
        static ConVar cv;
        if (!cv)
            cv = FindConVar("survivor_max_incapacitated_count");

        int val = cv.IntValue;
        if (GetEntProp(client, Prop_Send, "m_currentReviveCount") >= val)
        {
            SetEntProp(client, Prop_Send, "m_currentReviveCount", val - 1);
            SetEntProp(client, Prop_Send, "m_isGoingToDie", 0);
            SetEntProp(client, Prop_Send, "m_bIsOnThirdStrike", 0);
            StopSound(client, SNDCHAN_STATIC, "player/heartbeatloop.wav");
        }
        IncapPlayer(client);
    }
}

void IncapPlayer(int client)
{
    bool last          = g_bGodMode[client];
    g_bGodMode[client] = false;
    Vulnerable(client);
    SetEntityHealth(client, 1);
    L4D_SetPlayerTempHealth(client, 0);
    SDKHooks_TakeDamage(client, 0, 0, 100.0);
    g_bGodMode[client] = last;
}

void Vulnerable(int client)
{
    static int m_invulnerabilityTimer = -1;
    if (m_invulnerabilityTimer == -1)
        m_invulnerabilityTimer = FindSendPropInfo("CTerrorPlayer", "m_noAvoidanceTimer") - 12;

    SetEntDataFloat(client, m_invulnerabilityTimer + 4, 0.0);
    SetEntDataFloat(client, m_invulnerabilityTimer + 8, 0.0);
}

void StripSlot(int client, int item)
{
    char info[12];
    char disp[MAX_NAME_LENGTH];
    Menu menu = new Menu(StripSlot_MenuHandler);
    TMenuTitle(menu, client, "TargetPlayer");
    TMenuAddItem(menu, client, "a", "All");
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || GetClientTeam(i) != 2 || !IsPlayerAlive(i))
            continue;

        FormatEx(info, sizeof info, "%d", GetClientUserId(i));
        FormatEx(disp, sizeof disp, "%N", i);
        menu.AddItem(info, disp);
    }
    menu.ExitBackButton = true;
    menu.DisplayAt(client, item, MENU_TIME_FOREVER);
}

int StripSlot_MenuHandler(Menu menu, MenuAction action, int client, int param2)
{
    switch (action)
    {
        case MenuAction_Select:
        {
            char item[12];
            menu.GetItem(param2, item, sizeof item);
            if (item[0] == 'a')
            {
                for (int i = 1; i <= MaxClients; i++)
                {
                    if (IsClientInGame(i) && GetClientTeam(i) == 2 && IsPlayerAlive(i))
                        L4D_RemoveAllWeapons(i);
                }
                Miscell(client, 0);
            }
            else {
                int target = GetClientOfUserId(StringToInt(item));
                if (target && IsClientInGame(target))
                {
                    SlotSelect(client, target);
                    g_iSelection[client] = menu.Selection;
                }
            }
        }

        case MenuAction_Cancel:
        {
            if (param2 == MenuCancel_ExitBack)
                Miscell(client, 0);
        }

        case MenuAction_End:
            delete menu;
    }

    return 0;
}

void SlotSelect(int client, int target)
{
    char cls[32];
    char info[32];
    char str[2][16];
    Menu menu = new Menu(SlotSelect_MenuHandler);
    TMenuTitle(menu, client, "TargetEquipment");
    FormatEx(str[0], sizeof str[], "%d", GetClientUserId(target));
    strcopy(str[1], sizeof str[], "a");
    ImplodeStrings(str, sizeof str, "|", info, sizeof info);
    TMenuAddItem(menu, client, info, "AllEquipment");

    int ent;
    for (int i; i < 5; i++)
    {
        if ((ent = GetPlayerWeaponSlot(target, i)) == -1)
            continue;

        FormatEx(str[1], sizeof str[], "%d", i);
        ImplodeStrings(str, sizeof str, "|", info, sizeof info);
        GetEntityClassname(ent, cls, sizeof cls);
        if (strcmp(cls, "weapon_melee") == 0)
        {
            GetEntPropString(ent, Prop_Data, "m_strMapSetScriptName", cls, sizeof cls);
            if (cls[0] == '\0')
            {
                // The riot police's dropped tonfa has an empty m_strMapSetScriptName string (thanks to little_froy for the reminder)
                char ModelName[128];
                GetEntPropString(ent, Prop_Data, "m_ModelName", ModelName, sizeof ModelName);
                if (StrContains(ModelName, "v_tonfa.mdl", true) != -1)
                    strcopy(cls, sizeof cls, "tonfa");
            }
            g_smMeleeTrans.GetString(cls, cls, sizeof cls);
        }

        menu.AddItem(info, cls);
    }
    menu.ExitBackButton = true;
    menu.Display(client, MENU_TIME_FOREVER);
}

int SlotSelect_MenuHandler(Menu menu, MenuAction action, int client, int param2)
{
    switch (action)
    {
        case MenuAction_Select:
        {
            char item[32];
            char info[2][16];
            menu.GetItem(param2, item, sizeof item);
            ExplodeString(item, "|", info, sizeof info, sizeof info[]);
            int target = GetClientOfUserId(StringToInt(info[0]));
            if (target && IsClientInGame(target))
            {
                if (info[1][0] == 'a')
                {
                    L4D_RemoveAllWeapons(target);
                    StripSlot(client, g_iSelection[client]);
                }
                else {
                    L4D_RemoveWeaponSlot(target, view_as<L4DWeaponSlot>(StringToInt(info[1])));
                    SlotSelect(client, target);
                }
            }
        }

        case MenuAction_Cancel:
        {
            if (param2 == MenuCancel_ExitBack)
                StripSlot(client, g_iSelection[client]);
        }

        case MenuAction_End:
            delete menu;
    }

    return 0;
}

void RespawnPlayer(int client, int item)
{
    char info[12];
    char disp[MAX_NAME_LENGTH];
    Menu menu = new Menu(RespawnPlayer_MenuHandler);
    TMenuTitle(menu, client, "TargetPlayer");
    TMenuAddItem(menu, client, "s", "AllSurvivors");

    int team;
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && ((team = GetClientTeam(i)) == 2 || (team == 3 && !IsFakeClient(i))) && !IsPlayerAlive(i))
        {
            FormatEx(info, sizeof info, "%d", GetClientUserId(i));
            FormatEx(disp, sizeof disp, "%s - %N", g_sTargetTeam[team], i);
            menu.AddItem(info, disp);
        }
    }
    menu.ExitBackButton = true;
    menu.DisplayAt(client, item, MENU_TIME_FOREVER);
}

int RespawnPlayer_MenuHandler(Menu menu, MenuAction action, int client, int param2)
{
    switch (action)
    {
        case MenuAction_Select:
        {
            char item[12];
            menu.GetItem(param2, item, sizeof item);
            if (item[0] == 's')
            {
                for (int i = 1; i <= MaxClients; i++)
                {
                    if (!IsClientInGame(i) || GetClientTeam(i) != 2 || IsPlayerAlive(i))
                        continue;

                    StatsConditionPatch(true);
                    L4D_RespawnPlayer(i);
                    StatsConditionPatch(false);
                    TeleportToSurvivor(i);
                    RequestFrame(NextFrame_RemoveWeapons, GetClientUserId(i));
                }
                Miscell(client, 0);
            }
            else {
                int target = GetClientOfUserId(StringToInt(item));
                if (target && IsClientInGame(target) && !IsPlayerAlive(target))
                {
                    switch (GetClientTeam(target))
                    {
                        case 2:
                        {
                            StatsConditionPatch(true);
                            L4D_RespawnPlayer(target);
                            StatsConditionPatch(false);
                            TeleportToSurvivor(target);
                            RequestFrame(NextFrame_RemoveWeapons, GetClientUserId(target));
                            RespawnPlayer(client, menu.Selection);
                        }

                        case 3:
                            SelectClassMenu(client, target, 0);
                    }
                }
            }
        }

        case MenuAction_Cancel:
        {
            if (param2 == MenuCancel_ExitBack)
                Miscell(client, 0);
        }

        case MenuAction_End:
            delete menu;
    }

    return 0;
}

void SelectClassMenu(int client, int target, int item)
{
    char info[32];
    char str[2][16];
    Menu menu = new Menu(SelectClass_MenuHandler);
    TMenuTitle(menu, client, "TargetSIClass");
    FormatEx(str[0], sizeof str[], "%d", GetClientUserId(target));
    for (int i; i < 7; i++)
    {
        FormatEx(str[1], sizeof str[], "%d", i);
        ImplodeStrings(str, sizeof str, "|", info, sizeof info);
        menu.AddItem(info, g_sZombieClass[i]);
    }
    menu.ExitButton     = true;
    menu.ExitBackButton = false;
    menu.DisplayAt(client, item, MENU_TIME_FOREVER);
}

int SelectClass_MenuHandler(Menu menu, MenuAction action, int client, int param2)
{
    switch (action)
    {
        case MenuAction_Select:
        {
            char item[32];
            menu.GetItem(param2, item, sizeof item);
            char info[2][16];
            ExplodeString(item, "|", info, sizeof info, sizeof info[]);
            int target = GetClientOfUserId(StringToInt(info[0]));
            if (target && IsClientInGame(target) && !IsFakeClient(target))
            {
                if (GetClientTeam(target) == 3 && !IsPlayerAlive(target))
                    RespawnPZ(target, StringToInt(info[1]));

                SelectClassMenu(client, target, menu.Selection);
            }
        }

        case MenuAction_End:
            delete menu;
    }

    return 0;
}

void RespawnPZ(int client, int zombieClass)
{
    L4D_State_Transition(client, STATE_GHOST);
    int actualClass = zombieClass != 6 ? zombieClass + 1 : 8;
    L4D_SetClass(client, actualClass);

    // Set the special infected class again one frame later, to avoid it being overwritten by control_zombies' weight assignment
    DataPack pack = new DataPack();
    pack.WriteCell(GetClientUserId(client));
    pack.WriteCell(actualClass);
    RequestFrame(NextFrame_RespawnPZSetClass, pack);
}

// Set the special infected class one frame later (overrides control_zombies' weight assignment)
void NextFrame_RespawnPZSetClass(DataPack pack)
{
    pack.Reset();
    int client      = GetClientOfUserId(pack.ReadCell());
    int zombieClass = pack.ReadCell();
    delete pack;

    if (!client || !IsClientInGame(client) || GetClientTeam(client) != 3)
        return;

    L4D_SetClass(client, zombieClass);
}

void TeleportToSurvivor(int client)
{
    int       target     = 1;
    ArrayList al_clients = new ArrayList(2);

    for (; target <= MaxClients; target++)
    {
        if (target == client || !IsClientInGame(target) || GetClientTeam(target) != 2 || !IsPlayerAlive(target))
            continue;

        al_clients.Set(al_clients.Push(!L4D_IsPlayerIncapacitated(target) ? 0 : !L4D_IsPlayerHangingFromLedge(target) ? 1
                                                                                                                      : 2),
                       target, 1);
    }

    if (!al_clients.Length)
        target = 0;
    else {
        al_clients.Sort(Sort_Descending, Sort_Integer);

        target = al_clients.Length - 1;
        target = al_clients.Get(GetRandomInt(al_clients.FindValue(al_clients.Get(target, 0)), target), 1);
    }

    delete al_clients;

    if (target)
    {
        ForceCrouch(client);
        float vPos[3];
        GetClientAbsOrigin(target, vPos);
        TeleportEntity(client, vPos, NULL_VECTOR, NULL_VECTOR);
    }
}

// Remove all weapons from the player one frame later (so no weapons are assigned when respawning survivors)
void NextFrame_RemoveWeapons(int userid)
{
    int client = GetClientOfUserId(userid);
    if (!client || !IsClientInGame(client) || GetClientTeam(client) != 2 || !IsPlayerAlive(client))
        return;

    L4D_RemoveAllWeapons(client);
    GivePlayerItem(client, "weapon_pistol");
}

void SetFriendlyFire(int client)
{
    Menu menu = new Menu(SetFriendlyFire_MenuHandler);
    TMenuTitle(menu, client, "FriendlyFire");
    TMenuAddItem(menu, client, "999", "RestoreDefault");
    TMenuAddItem(menu, client, "0.0", "FFEasy");
    TMenuAddItem(menu, client, "0.1", "FFNormal");
    menu.AddItem("0.2", "0.2");
    TMenuAddItem(menu, client, "0.3", "FFHard");
    menu.AddItem("0.4", "0.4");
    TMenuAddItem(menu, client, "0.5", "FFExpert");
    menu.AddItem("0.6", "0.6");
    menu.AddItem("0.7", "0.7");
    menu.AddItem("0.8", "0.8");
    menu.AddItem("0.9", "0.9");
    menu.AddItem("1.0", "1.0");
    menu.ExitBackButton = true;
    menu.Display(client, MENU_TIME_FOREVER);
}

int SetFriendlyFire_MenuHandler(Menu menu, MenuAction action, int client, int param2)
{
    switch (action)
    {
        case MenuAction_Select:
        {
            char item[12];
            menu.GetItem(param2, item, sizeof item);
            switch (param2)
            {
                case 0:
                {
                    FindConVar("survivor_friendly_fire_factor_easy").RestoreDefault();
                    FindConVar("survivor_friendly_fire_factor_normal").RestoreDefault();
                    FindConVar("survivor_friendly_fire_factor_hard").RestoreDefault();
                    FindConVar("survivor_friendly_fire_factor_expert").RestoreDefault();
                    TChat(client, "", "FFReset");
                }

                default:
                {
                    float fPercent = StringToFloat(item);
                    FindConVar("survivor_friendly_fire_factor_easy").SetFloat(fPercent);
                    FindConVar("survivor_friendly_fire_factor_normal").SetFloat(fPercent);
                    FindConVar("survivor_friendly_fire_factor_hard").SetFloat(fPercent);
                    FindConVar("survivor_friendly_fire_factor_expert").SetFloat(fPercent);
                    TChat(client, "\x01", "FFSet", fPercent);
                }
            }
            Miscell(client, 0);
        }

        case MenuAction_Cancel:
        {
            if (param2 == MenuCancel_ExitBack)
                Miscell(client, 0);
        }

        case MenuAction_End:
            delete menu;
    }

    return 0;
}

void TeleportPlayer(int client, int item)
{
    char info[12];
    char disp[MAX_NAME_LENGTH];
    Menu menu = new Menu(TeleportPlayer_MenuHandler);
    TMenuTitle(menu, client, "TeleportWho");
    TMenuAddItem(menu, client, "s", "AllSurvivors");
    TMenuAddItem(menu, client, "i", "AllInfected");
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && IsPlayerAlive(i))
        {
            FormatEx(info, sizeof info, "%d", GetClientUserId(i));
            FormatEx(disp, sizeof disp, "%N", i);
            menu.AddItem(info, disp);
        }
    }
    menu.ExitBackButton = true;
    menu.DisplayAt(client, item, MENU_TIME_FOREVER);
}

int TeleportPlayer_MenuHandler(Menu menu, MenuAction action, int client, int param2)
{
    switch (action)
    {
        case MenuAction_Select:
        {
            char item[12];
            menu.GetItem(param2, item, sizeof item);
            g_iSelection[client] = menu.Selection;
            TeleportTarget(client, item);
        }

        case MenuAction_Cancel:
        {
            if (param2 == MenuCancel_ExitBack)
                Miscell(client, 0);
        }

        case MenuAction_End:
            delete menu;
    }

    return 0;
}

void TeleportTarget(int client, const char[] sTarget)
{
    char info[32];
    char str[2][16];
    char disp[MAX_NAME_LENGTH];
    Menu menu = new Menu(iTeleportTarget_MenuHandler);
    TMenuTitle(menu, client, "TeleportWhere");
    strcopy(str[0], sizeof str[], sTarget);
    strcopy(str[1], sizeof str[], "c");
    ImplodeStrings(str, sizeof str, "|", info, sizeof info);
    TMenuAddItem(menu, client, info, "AtCrosshair");
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && IsPlayerAlive(i))
        {
            FormatEx(str[1], sizeof str[], "%d", GetClientUserId(i));
            ImplodeStrings(str, sizeof str, "|", info, sizeof info);
            FormatEx(disp, sizeof disp, "%N", i);
            menu.AddItem(info, disp);
        }
    }
    menu.ExitBackButton = true;
    menu.Display(client, MENU_TIME_FOREVER);
}

int iTeleportTarget_MenuHandler(Menu menu, MenuAction action, int client, int param2)
{
    switch (action)
    {
        case MenuAction_Select:
        {
            char item[32];
            menu.GetItem(param2, item, sizeof item);
            char  info[2][16];
            bool  allow;
            float vOrigin[3];
            ExplodeString(item, "|", info, sizeof info, sizeof info[]);
            int victim = GetClientOfUserId(StringToInt(info[0]));
            int targetTeam;
            if (info[0][0] == 's')
                targetTeam = 2;
            else if (info[0][0] == 'i')
                targetTeam = 3;
            else if (victim && IsClientInGame(victim))
                targetTeam = GetClientTeam(victim);

            if (info[1][0] == 'c')
                allow = GetTeleportEndPoint(client, vOrigin);
            else {
                int target = GetClientOfUserId(StringToInt(info[1]));
                if (target && IsClientInGame(target))
                {
                    GetClientAbsOrigin(target, vOrigin);
                    allow = true;
                }
            }

            if (allow)
            {
                if (victim)
                {
                    ForceCrouch(victim);
                    TeleportFix(victim);
                    TeleportEntity(victim, vOrigin, NULL_VECTOR, NULL_VECTOR);
                }
                else {
                    switch (targetTeam)
                    {
                        case 2:
                        {
                            for (int i = 1; i <= MaxClients; i++)
                            {
                                if (IsClientInGame(i) && GetClientTeam(i) == 2 && IsPlayerAlive(i))
                                {
                                    ForceCrouch(i);
                                    TeleportFix(i);
                                    TeleportEntity(i, vOrigin, NULL_VECTOR, NULL_VECTOR);
                                }
                            }
                        }

                        case 3:
                        {
                            for (int i = 1; i <= MaxClients; i++)
                            {
                                if (IsClientInGame(i) && GetClientTeam(i) == 3 && IsPlayerAlive(i))
                                {
                                    ForceCrouch(i);
                                    TeleportEntity(i, vOrigin, NULL_VECTOR, NULL_VECTOR);
                                }
                            }
                        }
                    }
                }
            }
            else if (info[1][0] == 'c')
                TChat(client, "", "AimFail");

            TeleportPlayer(client, g_iSelection[client]);
        }

        case MenuAction_Cancel:
        {
            if (param2 == MenuCancel_ExitBack)
                TeleportPlayer(client, g_iSelection[client]);
        }

        case MenuAction_End:
            delete menu;
    }

    return 0;
}

void ForceCrouch(int client)
{
    SetEntProp(client, Prop_Send, "m_bDucked", 1);
    SetEntProp(client, Prop_Send, "m_fFlags", GetEntProp(client, Prop_Send, "m_fFlags") | FL_DUCKING);
}

bool GetTeleportEndPoint(int client, float vPos[3])
{
    float vAng[3];
    GetClientEyeAngles(client, vAng);
    GetClientEyePosition(client, vPos);

    Handle hndl = TR_TraceRayFilterEx(vPos, vAng, MASK_PLAYERSOLID, RayType_Infinite, TraceEntityFilter);
    if (TR_DidHit(hndl))
    {
        float vEnd[3];
        TR_GetEndPosition(vEnd, hndl);
        delete hndl;

        float vVec[3];
        MakeVectorFromPoints(vPos, vEnd, vVec);

        float vDown[3];
        float dist = GetVectorLength(vVec);
        while (dist > 0.0)
        {
            hndl = TR_TraceHullFilterEx(vEnd, vEnd, view_as<float>({ -16.0, -16.0, 0.0 }), view_as<float>({ 16.0, 16.0, 72.0 }), MASK_PLAYERSOLID, TraceEntityFilter);
            if (!TR_DidHit(hndl))
            {
                delete hndl;
                vPos = vEnd;
                return true;
            }

            delete hndl;

            dist -= 35.0;
            if (dist <= 0.0)
                break;

            NormalizeVector(vVec, vVec);
            ScaleVector(vVec, dist);
            AddVectors(vPos, vVec, vEnd);

            vDown[0] = vEnd[0];
            vDown[1] = vEnd[1];
            vDown[2] = vEnd[2] - 100000.0;
            hndl     = TR_TraceHullFilterEx(vEnd, vDown, view_as<float>({ -16.0, -16.0, 0.0 }), view_as<float>({ 16.0, 16.0, 72.0 }), MASK_PLAYERSOLID, TraceEntityFilter);
            if (TR_DidHit(hndl))
                TR_GetEndPosition(vEnd, hndl);
            else {
                dist -= 35.0;
                if (dist <= 0.0)
                {
                    delete hndl;
                    break;
                }

                NormalizeVector(vVec, vVec);
                ScaleVector(vVec, dist);
                AddVectors(vPos, vVec, vEnd);
            }

            delete hndl;
        }
    }

    delete hndl;
    GetClientAbsOrigin(client, vPos);
    return true;
}

bool TraceEntityFilter(int entity, int contentsMask)
{
    if (!entity || entity > MaxClients)
    {
        static char cls[5];
        GetEdictClassname(entity, cls, sizeof cls);
        return cls[3] != 'e' && cls[3] != 'c';
    }

    return false;
}

void TeleportFix(int client)
{
    if (GetClientTeam(client) != 2)
        return;

    SetEntityMoveType(client, MOVETYPE_WALK);
    SetEntProp(client, Prop_Send, "m_fFlags", GetEntProp(client, Prop_Send, "m_fFlags") & ~FL_FROZEN);

    if (L4D_IsPlayerHangingFromLedge(client))
        L4D_ReviveSurvivor(client);
    else {
        int attacker = L4D2_GetInfectedAttacker(client);
        if (attacker > 0 && IsClientInGame(attacker) && IsPlayerAlive(attacker))
        {
            L4D_CleanupPlayerState(attacker);
            ForcePlayerSuicide(attacker);
        }
    }
}

void GodMode(int client, int item)
{
    char info[12];
    char disp[MAX_NAME_LENGTH];
    Menu menu = new Menu(GodMode_MenuHandler);
    TMenuTitle(menu, client, "TargetPlayer");
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && GetClientTeam(i) == 2)
        {
            FormatEx(info, sizeof info, "%d", GetClientUserId(i));
            FormatEx(disp, sizeof disp, "[%s] - %N", g_bGodMode[i] ? "●" : "○", i);
            menu.AddItem(info, disp);
        }
    }
    menu.ExitBackButton = true;
    menu.DisplayAt(client, item, MENU_TIME_FOREVER);
}

int GodMode_MenuHandler(Menu menu, MenuAction action, int client, int param2)
{
    switch (action)
    {
        case MenuAction_Select:
        {
            char item[12];
            menu.GetItem(param2, item, sizeof item);
            int target = GetClientOfUserId(StringToInt(item));
            if (target && IsClientInGame(target))
            {
                g_bGodMode[target] = !g_bGodMode[target];
                if (g_bGodMode[target])
                    TChat(client, "\x04", "DamageImmuneOn", target);
                else
                    TChat(client, "\x04", "DamageImmuneOff", target);
            }
            else
                TChat(client, "", "TargetInvalid");

            GodMode(client, menu.Selection);
        }

        case MenuAction_Cancel:
        {
            if (param2 == MenuCancel_ExitBack)
                Miscell(client, g_iSelection[client]);
        }

        case MenuAction_End:
            delete menu;
    }

    return 0;
}

void ForcePanicEvent(int client)
{
    L4D_ResetMobTimer();
    L4D_ForcePanicEvent();
    Miscell(client, g_iSelection[client]);
}

void KickAllSurBot(int client)
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && IsFakeClient(i) && GetClientTeam(i) == 2)
            KickClient(i);
    }
    Miscell(client, g_iSelection[client]);
}

void SlayAllSI(int client)
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && GetClientTeam(i) == 3 && IsPlayerAlive(i))
            ForcePlayerSuicide(i);
    }
    Miscell(client, g_iSelection[client]);
}

void IgnoreAbility(int client, int item)
{
    char info[12];
    char disp[MAX_NAME_LENGTH];
    Menu menu = new Menu(IgnoreAbility_MenuHandler);
    TMenuTitle(menu, client, "TargetPlayer");
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && GetClientTeam(i) == 2)
        {
            FormatEx(info, sizeof info, "%d", GetClientUserId(i));
            FormatEx(disp, sizeof disp, "[%s] - %N", g_bIgnoreAbility[i] ? "●" : "○", i);
            menu.AddItem(info, disp);
        }
    }
    menu.ExitBackButton = true;
    menu.DisplayAt(client, item, MENU_TIME_FOREVER);
}

int IgnoreAbility_MenuHandler(Menu menu, MenuAction action, int client, int param2)
{
    switch (action)
    {
        case MenuAction_Select:
        {
            char item[12];
            menu.GetItem(param2, item, sizeof item);
            int target = GetClientOfUserId(StringToInt(item));
            if (target && IsClientInGame(target))
            {
                g_bIgnoreAbility[target] = !g_bIgnoreAbility[target];
                if (g_bIgnoreAbility[target])
                    TChat(client, "\x04", "SIControlOn", target);
                else
                    TChat(client, "\x04", "SIControlOff", target);
            }
            else
                TChat(client, "", "TargetInvalid");

            IgnoreAbility(client, menu.Selection);
        }

        case MenuAction_Cancel:
        {
            if (param2 == MenuCancel_ExitBack)
                Miscell(client, g_iSelection[client]);
        }

        case MenuAction_End:
            delete menu;
    }

    return 0;
}

void SlayAllSur(int client)
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && GetClientTeam(i) == 2 && IsPlayerAlive(i))
            ForcePlayerSuicide(i);
    }
    Miscell(client, g_iSelection[client]);
}

void WarpAllSurToStartArea(int client)
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && GetClientTeam(i) == 2 && IsPlayerAlive(i))
        {
            ReleaseControl(i);
            CheatCommand(i, "warp_to_start_area");
        }
    }
    Miscell(client, g_iSelection[client]);
}

void WarpAllSurToCheckpoint(int client)
{
    if (g_hSDK_TerrorNavMesh_GetLastCheckpoint && g_hSDK_Checkpoint_GetLargestArea)
    {
        Address pLastCheckpoint = SDKCall(g_hSDK_TerrorNavMesh_GetLastCheckpoint, L4D_GetPointer(POINTER_NAVMESH));
        if (pLastCheckpoint)
        {
            int navArea = SDKCall(g_hSDK_Checkpoint_GetLargestArea, pLastCheckpoint);
            if (navArea)
            {
                float vPos[3];
                for (int i = 1; i <= MaxClients; i++)
                {
                    if (IsClientInGame(i) && GetClientTeam(i) == 2 && IsPlayerAlive(i))
                    {
                        ReleaseControl(i);    // Release control before teleporting to the destination.
                        L4D_FindRandomSpot(navArea, vPos);
                        TeleportEntity(i, vPos, NULL_VECTOR, NULL_VECTOR);
                    }
                }
                Miscell(client, g_iSelection[client]);
                return;
            }
        }
    }

    // Release control before teleporting to the destination.
    for (int i = 1; i <= MaxClients; i++)
        if (IsClientInGame(i) && GetClientTeam(i) == 2 && IsPlayerAlive(i))
            ReleaseControl(i);

    ExecuteCommand("warp_all_survivors_to_checkpoint");
    Miscell(client, g_iSelection[client]);
}
// Release survivors from infected control.
void ReleaseControl(int victim)
{
    int attacker;
    attacker = GetEntPropEnt(victim, Prop_Send, "m_tongueOwner");
    if (attacker > 0)
        L4D_Smoker_ReleaseVictim(victim, attacker);

    attacker = GetEntPropEnt(victim, Prop_Send, "m_pounceAttacker");
    if (attacker > 0)
        L4D_Hunter_ReleaseVictim(victim, attacker);

    attacker = GetEntPropEnt(victim, Prop_Send, "m_jockeyAttacker");
    if (attacker > 0)
        L4D2_Jockey_EndRide(victim, attacker);

    attacker = GetEntPropEnt(victim, Prop_Send, "m_carryAttacker");
    if (attacker > 0)
    {
        PrintToChatAll("(%N)(%N)", victim, attacker);
        L4D2_Charger_EndCarry(victim, attacker);
    }

    attacker = GetEntPropEnt(victim, Prop_Send, "m_pummelAttacker");
    if (attacker > 0)
    {
        PrintToChatAll("(%N)(%N)", victim, attacker);
        L4D2_Charger_EndPummel(victim, attacker);
    }
}

void ExecuteCommand(const char[] command, const char[] value = "")
{
    int flags = GetCommandFlags(command);
    SetCommandFlags(command, flags & ~FCVAR_CHEAT);
    ServerCommand("%s %s", command, value);
    ServerExecute();
    SetCommandFlags(command, flags);
}

void SwitchTeam(int client, int item)
{
    char info[12];
    char disp[PLATFORM_MAX_PATH];
    Menu menu = new Menu(SwitchTeam_MenuHandler);
    TMenuTitle(menu, client, "TargetPlayer");

    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || IsFakeClient(i))
            continue;

        FormatEx(info, sizeof info, "%d", GetClientUserId(i));
        FormatEx(disp, sizeof disp, "%N", i);
        switch (GetClientTeam(i))
        {
            case 1:
                Format(disp, sizeof disp, "%s - %s", GetBotOfIdlePlayer(i) ? "Idle" : "Spectator", disp);

            case 2:
                Format(disp, sizeof disp, "Survivor - %s", disp);

            case 3:
                Format(disp, sizeof disp, "Infected - %s", disp);
        }

        menu.AddItem(info, disp);
    }
    menu.ExitBackButton = true;
    menu.DisplayAt(client, item, MENU_TIME_FOREVER);
}

int SwitchTeam_MenuHandler(Menu menu, MenuAction action, int client, int param2)
{
    switch (action)
    {
        case MenuAction_Select:
        {
            char item[12];
            menu.GetItem(param2, item, sizeof item);
            g_iSelection[client] = menu.Selection;

            int target           = GetClientOfUserId(StringToInt(item));
            if (target && IsClientInGame(target))
                SwitchPlayerTeam(client, target);
            else
                TChat(client, "", "TargetInvalid");
        }

        case MenuAction_Cancel:
        {
            if (param2 == MenuCancel_ExitBack)
                Rygive(client);
        }

        case MenuAction_End:
            delete menu;
    }

    return 0;
}

void SwitchPlayerTeam(int client, int target)
{
    char info[32];
    char str[2][16];
    Menu menu = new Menu(SwitchPlayerTeam_MenuHandler);
    TMenuTitle(menu, client, "TargetTeam");
    FormatEx(str[0], sizeof str[], "%d", GetClientUserId(target));

    int team;
    if (!GetBotOfIdlePlayer(target))
        team = GetClientTeam(target);

    for (int i; i < sizeof g_iTargetTeam; i++)
    {
        if (team == i || (team != 2 && i == 0))
            continue;

        IntToString(g_iTargetTeam[i], str[1], sizeof str[]);
        ImplodeStrings(str, sizeof str, "|", info, sizeof info);
        menu.AddItem(info, g_sTargetTeam[i]);
    }

    menu.ExitBackButton = true;
    menu.Display(client, MENU_TIME_FOREVER);
}

int SwitchPlayerTeam_MenuHandler(Menu menu, MenuAction action, int client, int param2)
{
    switch (action)
    {
        case MenuAction_Select:
        {
            char item[12];
            menu.GetItem(param2, item, sizeof item);
            char info[2][16];
            ExplodeString(item, "|", info, sizeof info, sizeof info[]);
            int target = GetClientOfUserId(StringToInt(info[0]));
            if (target && IsClientInGame(target))
            {
                int team;
                if (!GetBotOfIdlePlayer(target))
                    team = GetClientTeam(target);

                int targetTeam = StringToInt(info[1]);
                if (team != targetTeam)
                {
                    switch (targetTeam)
                    {
                        case 0:
                        {
                            if (team == 2)
                            {
                                // Notify [L4D2] Block Auto Idle to allow this "plugin-initiated idle".
                                //   At the CTerrorPlayer::GoAwayFromKeyboard entry this plugin intercepts all
                                //   non-player-initiated idle, so we must request approval first; otherwise the idle
                                //   triggered by GoAFKTimer below will be blocked by it and the player cannot go idle.
                                //   When that plugin is not installed the native does not exist and GetFeatureStatus returns unavailable, so just skip it.
                                if (GetFeatureStatus(FeatureType_Native, "BlockAutoIdle_AllowOnce") == FeatureStatus_Available)
                                    BlockAutoIdle_AllowOnce(target);

                                GoAFKTimer(target, 0.0);
                            }
                            else
                                TChat(client, "", "OnlySurvivorIdle");
                            // Idle switching is slow, so refresh the menu after a 2-frame delay
                            DataPack pack = new DataPack();
                            pack.WriteCell(GetClientUserId(client));
                            pack.WriteCell(g_iSelection[client]);
                            pack.WriteCell(-1);    // frame counter (-1 = wait 1 extra frame, 2 frames total)
                            RequestFrame(Frame_RefreshSwitchTeamMenu, pack);
                        }

                        case 1:
                        {
                            if (team == 0)
                                L4D_TakeOverBot(target);

                            ChangeClientTeam(target, targetTeam);
                            // Refresh the menu after a 1-frame delay
                            DataPack pack = new DataPack();
                            pack.WriteCell(GetClientUserId(client));
                            pack.WriteCell(g_iSelection[client]);
                            pack.WriteCell(0);    // frame counter
                            RequestFrame(Frame_RefreshSwitchTeamMenu, pack);
                        }

                        case 2:
                        {
                            ChangeTeamToSurvivor(target, team);
                            // Refresh the menu 1 frame after the switch
                            DataPack pack = new DataPack();
                            pack.WriteCell(GetClientUserId(client));
                            pack.WriteCell(g_iSelection[client]);
                            pack.WriteCell(0);    // frame counter
                            RequestFrame(Frame_RefreshSwitchTeamMenu, pack);
                        }

                        case 3:
                        {
                            ChangeTeamToInfected(target, team);
                            // Refresh the menu 1 frame after the switch
                            DataPack pack = new DataPack();
                            pack.WriteCell(GetClientUserId(client));
                            pack.WriteCell(g_iSelection[client]);
                            pack.WriteCell(0);    // frame counter
                            RequestFrame(Frame_RefreshSwitchTeamMenu, pack);
                        }
                    }
                }
                else {
                    TChat(client, "", "AlreadyInTeam");
                    SwitchTeam(client, g_iSelection[client]);
                }
            }
            else
                TChat(client, "", "TargetInvalid");
        }

        case MenuAction_Cancel:
        {
            if (param2 == MenuCancel_ExitBack)
                SwitchTeam(client, g_iSelection[client]);
        }

        case MenuAction_End:
            delete menu;
    }

    return 0;
}

// Refresh the target player menu after a 1-frame delay (after switching teams, to ensure the target player has fully joined the target team)
public void Frame_RefreshSwitchTeamMenu(DataPack pack)
{
    pack.Reset();
    int client = GetClientOfUserId(pack.ReadCell());
    int item   = pack.ReadCell();
    int frame  = pack.ReadCell();

    frame++;
    if (frame < 1)
    {
        // Not yet at frame 1, keep waiting
        pack.Reset();
        pack.WriteCell(GetClientUserId(client));
        pack.WriteCell(item);
        pack.WriteCell(frame);
        RequestFrame(Frame_RefreshSwitchTeamMenu, pack);
        return;
    }

    delete pack;

    if (client && IsClientInGame(client))
        SwitchTeam(client, item);
}

void ChangeTeamToSurvivor(int client, int team)
{
    // Switch to spectator first (clear the special infected ghost state so it does not revive in place)
    if (team != 1)
        ChangeClientTeam(client, 1);

    // Switch to survivor immediately
    if (GetBotOfIdlePlayer(client))
    {
        L4D_TakeOverBot(client);
        return;
    }

    // ① Prefer taking over an [alive] survivor bot (the survivor count stays unchanged)
    int bot = FindAliveSurBot();
    if (bot)
    {
        L4D_SetHumanSpec(bot, client);
        L4D_TakeOverBot(client);
        return;
    }

    // ② No alive survivor bot on the field, but a [dead] survivor bot exists → take over that dead bot
    //
    //    The approach follows TakeOverDeadBot from All_round_team_manager.sp:
    //      L4D_SetHumanSpec(deadBot, client) sets the player's spectate target to that dead bot,
    //      then L4D_TakeOverBot(client) takes it over — the player's character identity and death state both stay unchanged,
    //      so the survivor count will [not] increase from joining.
    //    Only pick bots with no idle player attached (GetIdlePlayerOfBot == 0), to avoid taking a target someone else is idling on.
    bot = FindDeadSurBot();
    if (bot)
    {
        L4D_SetHumanSpec(bot, client);
        L4D_TakeOverBot(client);
        return;
    }

    // ③ No survivor bot at all on the field (neither alive nor dead) → can only join the survivor team directly
    ChangeClientTeam(client, 2);
}

// Switch to the infected team: go to spectator first to reset the alive state, then switch to infected immediately
void ChangeTeamToInfected(int client, int team)
{
    // Switch to spectator first (reset the alive state, clear the survivor state)
    if (team != 1)
        ChangeClientTeam(client, 1);

    // Switch to infected immediately
    ChangeClientTeam(client, 3);
}

int FindAliveSurBot()
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsAliveSurBot(i))
            return i;
    }
    return 0;
}

bool IsAliveSurBot(int client)
{
    return IsClientInGame(client) && !IsClientInKickQueue(client) && IsFakeClient(client) && GetClientTeam(client) == 2 && IsPlayerAlive(client) && !GetIdlePlayerOfBot(client);
}

// Find a [dead] survivor bot (with no idle player attached).
// Used for the case "no alive survivor bot on the field but the player wants to join the survivors":
// Taking over a dead bot does not increase the survivor count. See FindDeadSurvivorBot in All_round_team_manager.sp.
int FindDeadSurBot()
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && !IsClientInKickQueue(i) && IsFakeClient(i) && GetClientTeam(i) == 2 && !IsPlayerAlive(i) && !GetIdlePlayerOfBot(i))
            return i;
    }
    return 0;
}

int GetBotOfIdlePlayer(int client)
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && IsFakeClient(i) && GetClientTeam(i) == 2 && GetIdlePlayerOfBot(i) == client)
            return i;
    }
    return 0;
}

int GetIdlePlayerOfBot(int client)
{
    if (!HasEntProp(client, Prop_Send, "m_humanSpectatorUserID"))
        return 0;

    return GetClientOfUserId(GetEntProp(client, Prop_Send, "m_humanSpectatorUserID"));
}

void SpeedUp(int client, int item)
{
    Menu menu = new Menu(SpeedUp_MenuHandler);
    TMenuTitle(menu, client, "Multiplier");
    TMenuAddItem(menu, client, "1.0", "FFRestoreDefault");
    menu.AddItem("1.1", "1.1x");
    menu.AddItem("1.2", "1.2x");
    menu.AddItem("1.3", "1.3x");
    menu.AddItem("1.4", "1.4x");
    menu.AddItem("1.5", "1.5x");
    menu.AddItem("1.6", "1.6x");
    menu.AddItem("1.7", "1.7x");
    menu.AddItem("1.8", "1.8x");
    menu.AddItem("1.9", "1.9x");
    menu.AddItem("2.0", "2.0x");
    menu.AddItem("2.1", "2.1x");
    menu.AddItem("2.2", "2.2x");
    menu.AddItem("2.3", "2.3x");
    menu.AddItem("2.4", "2.4x");
    menu.AddItem("2.5", "2.5x");
    menu.AddItem("2.6", "2.6x");
    menu.AddItem("2.7", "2.7x");
    menu.AddItem("2.8", "2.8x");
    menu.AddItem("2.9", "2.9x");
    menu.AddItem("3.0", "3.0x");
    menu.AddItem("3.1", "3.1x");
    menu.AddItem("3.2", "3.2x");
    menu.AddItem("3.3", "3.3x");
    menu.AddItem("3.4", "3.4x");
    menu.AddItem("3.5", "3.5x");
    menu.ExitBackButton = true;
    menu.DisplayAt(client, item, MENU_TIME_FOREVER);
}

int SpeedUp_MenuHandler(Menu menu, MenuAction action, int client, int param2)
{
    switch (action)
    {
        case MenuAction_Select:
        {
            char item[12];
            menu.GetItem(param2, item, sizeof item);
            g_iSelection[client] = menu.Selection;
            WeaponSpeedUp(client, item);
        }

        case MenuAction_Cancel:
        {
            if (param2 == MenuCancel_ExitBack)
                Rygive(client);
        }

        case MenuAction_End:
            delete menu;
    }

    return 0;
}

void WeaponSpeedUp(int client, const char[] speedUp)
{
    char info[32];
    char str[2][16];
    char disp[MAX_NAME_LENGTH];
    Menu menu = new Menu(WeaponSpeedUp_MenuHandler);
    TMenuTitle(menu, client, "TargetPlayer");
    strcopy(str[0], sizeof str[], speedUp);
    strcopy(str[1], sizeof str[], "a");
    ImplodeStrings(str, sizeof str, "|", info, sizeof info);
    TMenuAddItem(menu, client, info, "All");
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i))
        {
            FormatEx(str[1], sizeof str[], "%d", GetClientUserId(i));
            FormatEx(disp, sizeof disp, "[%.1fx] - %N", g_fSpeedUp[i], i);
            ImplodeStrings(str, sizeof str, "|", info, sizeof info);
            menu.AddItem(info, disp);
        }
    }
    menu.ExitBackButton = true;
    menu.Display(client, MENU_TIME_FOREVER);
}

int WeaponSpeedUp_MenuHandler(Menu menu, MenuAction action, int client, int param2)
{
    switch (action)
    {
        case MenuAction_Select:
        {
            char item[12];
            menu.GetItem(param2, item, sizeof item);
            char info[2][16];
            ExplodeString(item, "|", info, sizeof info, sizeof info[]);
            float fSpeedUp = StringToFloat(info[0]);
            if (info[1][0] == 'a')
            {
                for (int i = 1; i <= MaxClients; i++)
                {
                    if (IsClientInGame(i))
                        g_fSpeedUp[i] = fSpeedUp;
                }
                TChat(client, "\x05All players' \x01", "SpeedAll", fSpeedUp);
                Rygive(client);
            }
            else {
                int target = GetClientOfUserId(StringToInt(info[1]));
                if (target && IsClientInGame(target))
                {
                    g_fSpeedUp[target] = fSpeedUp;
                    TChat(client, "\x05", "SpeedTarget", target, fSpeedUp);
                }
                else
                    TChat(client, "", "TargetInvalid");

                SpeedUp(client, g_iSelection[client]);
            }
        }

        case MenuAction_Cancel:
        {
            if (param2 == MenuCancel_ExitBack)
                SpeedUp(client, g_iSelection[client]);
        }

        case MenuAction_End:
            delete menu;
    }

    return 0;
}

void DebugMode(int client)
{
    if (g_bDebugMode)
    {
        g_bDebugMode = false;
        g_smSteamIDs.Clear();
        TChat(client, "", "DebugModeOff");
    }
    else {
        char sSteamID[32];
        for (int i = 1; i <= MaxClients; i++)
        {
            if (IsClientInGame(i) && !IsFakeClient(i))
            {
                if (GetClientAuthId(i, AuthId_Steam2, sSteamID, sizeof sSteamID))
                    g_smSteamIDs.SetValue(sSteamID, true, true);
            }
        }

        g_bDebugMode = true;
        TChat(client, "", "DebugModeOn");
    }

    Rygive(client);
}

void ShowAliveSur(int client)
{
    char info[12];
    char disp[MAX_NAME_LENGTH];
    Menu menu = new Menu(ShowAliveSur_MenuHandler);
    TMenuTitle(menu, client, "TargetPlayer");
    TMenuAddItem(menu, client, "a", "All");
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i) && GetClientTeam(i) == 2 && IsPlayerAlive(i))
        {
            FormatEx(info, sizeof info, "%d", GetClientUserId(i));
            FormatEx(disp, sizeof disp, "%N", i);
            menu.AddItem(info, disp);
        }
    }
    menu.ExitBackButton = true;
    menu.Display(client, MENU_TIME_FOREVER);
}

int ShowAliveSur_MenuHandler(Menu menu, MenuAction action, int client, int param2)
{
    switch (action)
    {
        case MenuAction_Select:
        {
            char item[12];
            menu.GetItem(param2, item, sizeof item);
            if (item[0] == 'a')
            {
                for (int i = 1; i <= MaxClients; i++)
                {
                    if (IsClientInGame(i) && GetClientTeam(i) == 2 && IsPlayerAlive(i))
                        CheatCommand(i, g_sNamedItem[client]);
                }
            }
            else
                CheatCommand(GetClientOfUserId(StringToInt(item)), g_sNamedItem[client]);

            PageExitBack(client, g_iFunction[client], g_iSelection[client]);
        }

        case MenuAction_Cancel:
        {
            if (param2 == MenuCancel_ExitBack)
                PageExitBack(client, g_iFunction[client], g_iSelection[client]);
        }

        case MenuAction_End:
            delete menu;
    }

    return 0;
}

void PageExitBack(int client, int func, int item)
{
    switch (func)
    {
        case 1:
            Gun(client, item);
        case 2:
            Melee(client, item);
        case 3:
            Item(client, item);
    }
}

// ============================================================================
// Precisely refill ammo (a full replication of the engine's CWeaponAmmoSpawn::Use algorithm)
//
// Engine logic (confirmed by decompilation):
//     maxTotal = GetAmmoDef()->MaxCarry(ammoType) + weapon max clip
//     curTotal = current clip + current reserve
//     if (maxTotal > curTotal)  reserve = maxTotal - current clip;
//
//   In other words: however much the front clip is missing is added straight into the reserve, making "clip + reserve" reach the max total.
//   And it only runs when the total is not full — so repeated calls will not grow the reserve without bound.
//
// ★ MaxCarry is not exposed to SourceMod, but reverse engineering confirms it is a fixed ammo attribute value (independent of the player).
//   Here it is probed once per map the first time it is needed: GiveAmmo clamps the reserve to MaxCarry,
//   once probed it is cached, and the cached value is used from then on.
// ============================================================================
int g_iMaxCarry[64];      // MaxCarry cached per ammo type (0 = not yet probed)

stock int MaxCarryOf(int client, int ammotype)
{
	if (ammotype < 0 || ammotype >= 64)
		return 0;

	if (g_iMaxCarry[ammotype] <= 0)
	{
		if (g_hSDK_GiveAmmo == null)
			return 0;

		// Probe: GiveAmmo tops up (or clamps) the reserve ammo to MaxCarry
		SDKCall(g_hSDK_GiveAmmo, client, 9999, ammotype, false);
		g_iMaxCarry[ammotype] = GetEntProp(client, Prop_Data, "m_iAmmo", _, ammotype);
	}

	return g_iMaxCarry[ammotype];
}

/**
 * Tops up this weapon's ammo to the maximum total.
 * Returns true if anything changed (ammo was actually added), false if it was already full.
 */
stock bool FillAmmoToMax(int client, int weapon, int ammotype)
{
	if (weapon <= 0 || ammotype < 0 || g_hSDK_GiveAmmo == null)
		return false;

	// Weapon's maximum clip capacity (doubled when dual-wielding)
	char cls[64];
	GetEntityClassname(weapon, cls, sizeof cls);

	int maxClip = L4D2_GetIntWeaponAttribute(cls, L4D2IWA_ClipSize);
	if (maxClip <= 0)
		return false;

	if (GetEntProp(weapon, Prop_Send, "m_isDualWielding", 1))
		maxClip *= 2;

	int maxCarry = MaxCarryOf(client, ammotype);
	if (maxCarry <= 0)
		return false;

	int clip    = GetEntProp(weapon, Prop_Data, "m_iClip1");
	int reserve = GetEntProp(client, Prop_Data, "m_iAmmo", _, ammotype);

	// Match the engine: do nothing if the total is already full (idempotent)
	if (maxCarry + maxClip <= clip + reserve)
		return false;

	SetEntProp(client, Prop_Data, "m_iAmmo", maxCarry + maxClip - clip, _, ammotype);

	return true;
}

void ReloadAmmo(int client)
{
    // ★ Switched to the engine's own ammo refill function.
    //
    //   The old implementation only handled the M60 / grenade launcher and hardcoded convar values, other weapons got no ammo;
    //   GiveAmmo internally clamps by GetAmmoDef()->MaxCarry(), so passing a large value is equivalent to a full refill,
    //   the same logic used when picking up ammo in-game (even the sound effect is AmmoPickup).
    if (g_hSDK_GiveAmmo != null)
    {
        int wpn = GetPlayerWeaponSlot(client, 0);
        if (wpn > MaxClients && IsValidEntity(wpn))
        {
            int at = GetEntProp(wpn, Prop_Data, "m_iPrimaryAmmoType");
            if (at >= 0)
            {
                // Fully replicate the engine's ammo pickup algorithm:
                //   reserve = MaxCarry + max clip - current clip (leave untouched if the total is already full)
                FillAmmoToMax(client, wpn, at);

                return;
            }
        }
    }

    // —— The following is the old logic, only a fallback when SDKCall creation fails ——
    int weapon = GetPlayerWeaponSlot(client, 0);
    if (weapon <= MaxClients || !IsValidEntity(weapon))
        return;

    int m_iPrimaryAmmoType = GetEntProp(weapon, Prop_Send, "m_iPrimaryAmmoType");
    if (m_iPrimaryAmmoType == -1)
        return;

    char cls[32];
    GetEntityClassname(weapon, cls, sizeof cls);
    if (strcmp(cls, "weapon_rifle_m60") == 0)
    {
        static ConVar cM60;
        if (!cM60)
            cM60 = FindConVar("ammo_m60_max");

        SetEntProp(weapon, Prop_Send, "m_iClip1", L4D2_GetIntWeaponAttribute(cls, L4D2IWA_ClipSize));
        SetEntProp(client, Prop_Send, "m_iAmmo", cM60.IntValue, _, m_iPrimaryAmmoType);
    }
    else if (strcmp(cls, "weapon_grenade_launcher") == 0) {
        static ConVar cGrenadelau;
        if (!cGrenadelau)
            cGrenadelau = FindConVar("ammo_grenadelauncher_max");

        SetEntProp(weapon, Prop_Send, "m_iClip1", L4D2_GetIntWeaponAttribute(cls, L4D2IWA_ClipSize));
        SetEntProp(client, Prop_Send, "m_iAmmo", cGrenadelau.IntValue, _, m_iPrimaryAmmoType);
    }
    else
    {
        // Generic weapon: same approach as All_round_safety_zone.
        //
        //   The previous implementation only handled the M60 and the grenade launcher, other weapons were refilled via "give ammo"
        //   with a [fixed amount]; once the server changed the clip capacity (reserve magazines),
        //   they could not be filled up. Here the amount needed is computed from the engine's actual clip capacity,
        //   then [one magazine's worth] is topped up, staying consistent with the configured magazine size.
        int clip = L4D2_GetIntWeaponAttribute(cls, L4D2IWA_ClipSize);
        if (clip <= 0)
            return;

        if (GetEntProp(weapon, Prop_Send, "m_isDualWielding", 1))
            clip *= 2;

        // Reserve ammo needed = one magazine - what is currently in the clip
        int want = clip - GetEntProp(weapon, Prop_Data, "m_iClip1");
        if (want <= 0)
            return;

        int cur = GetEntProp(client, Prop_Data, "m_iAmmo", _, m_iPrimaryAmmoType);
        SetEntProp(client, Prop_Data, "m_iAmmo", cur + want, _, m_iPrimaryAmmoType);
    }
}

void CheatCommand(int client, const char[] command)
{
    if (!client || !IsClientInGame(client))
        return;

    char cmd[32];
    if (SplitString(command, " ", cmd, sizeof cmd) == -1)
        strcopy(cmd, sizeof cmd, command);

    if (strcmp(cmd, "give") == 0 && strcmp(command[5], "health") == 0)
    {
        int attacker = L4D2_GetInfectedAttacker(client);
        if (attacker > 0 && IsClientInGame(attacker) && IsPlayerAlive(attacker))
        {
            L4D_CleanupPlayerState(attacker);
            ForcePlayerSuicide(attacker);
        }
    }

    int bits  = GetUserFlagBits(client);
    int flags = GetCommandFlags(cmd);
    SetUserFlagBits(client, ADMFLAG_ROOT);
    SetCommandFlags(cmd, flags & ~FCVAR_CHEAT);
    FakeClientCommand(client, command);
    SetUserFlagBits(client, bits);
    SetCommandFlags(cmd, flags);

    if (strcmp(cmd, "give") == 0)
    {
        if (strcmp(command[5], "health") == 0)
            L4D_SetPlayerTempHealth(client, 0);    // Prevents "give health" from exceeding 100 HP when temp health is present
        else if (strcmp(command[5], "ammo") == 0)
            ReloadAmmo(client);    // Refill the primary weapon's ammo
    }
}

void GoAFKTimer(int client, float flDuration)
{
    static int m_GoAFKTimer = -1;
    if (m_GoAFKTimer == -1)
        m_GoAFKTimer = FindSendPropInfo("CTerrorPlayer", "m_lookatPlayer") - 12;

    SetEntDataFloat(client, m_GoAFKTimer + 4, flDuration);
    SetEntDataFloat(client, m_GoAFKTimer + 8, GetGameTime() + flDuration);
}

void InitData()
{
    char sPath[PLATFORM_MAX_PATH];
    BuildPath(Path_SM, sPath, sizeof sPath, "gamedata/%s.txt", GAMEDATA);
    if (!FileExists(sPath))
        SetFailState("\n==========\nMissing required file: \"%s\".\n==========", sPath);

    GameData hGameData = new GameData(GAMEDATA);
    if (!hGameData)
        SetFailState("Failed to load \"%s.txt\" gamedata.", GAMEDATA);

    g_iOff_m_nFallenSurvivors = hGameData.GetOffset("m_nFallenSurvivors");
    if (g_iOff_m_nFallenSurvivors == -1)
        SetFailState("Failed to find offset: m_nFallenSurvivors");

    g_iOff_m_FallenSurvivorTimer = hGameData.GetOffset("m_FallenSurvivorTimer");
    if (g_iOff_m_FallenSurvivorTimer == -1)
        SetFailState("Failed to find offset: m_FallenSurvivorTimer");

    StartPrepSDKCall(SDKCall_Raw);
    if (!PrepSDKCall_SetFromConf(hGameData, SDKConf_Signature, "TerrorNavMesh::GetLastCheckpoint"))
        LogError("Failed to find signature: \"TerrorNavMesh::GetLastCheckpoint\"");
    else {
        PrepSDKCall_SetReturnInfo(SDKType_PlainOldData, SDKPass_Plain);
        if (!(g_hSDK_TerrorNavMesh_GetLastCheckpoint = EndPrepSDKCall()))
            LogError("Failed to create SDKCall: \"TerrorNavMesh::GetLastCheckpoint\"");
    }

    StartPrepSDKCall(SDKCall_Raw);
    if (!PrepSDKCall_SetFromConf(hGameData, SDKConf_Signature, "Checkpoint::GetLargestArea"))
        LogError("Failed to find signature: \"Checkpoint::GetLargestArea\"");
    else {
        PrepSDKCall_SetReturnInfo(SDKType_PlainOldData, SDKPass_Plain);
        if (!(g_hSDK_Checkpoint_GetLargestArea = EndPrepSDKCall()))
            LogError("Failed to create SDKCall: \"Checkpoint::GetLargestArea\"");
    }

    Address pReplaceWithBot = hGameData.GetAddress("NextBotCreatePlayerBot.jumptable");
    if (pReplaceWithBot != Address_Null && LoadFromAddress(pReplaceWithBot, NumberType_Int8) == 0x68)
        PrepWindowsCreateBotCalls(pReplaceWithBot);
    else
        PrepLinuxCreateBotCalls(hGameData);

    InitPatchs(hGameData);

    // Engine native ammo refill function (see gamedata/All_round_give_ammo.txt)
    {
        GameData hAmmo = new GameData("All_round_give_ammo");
        if (hAmmo)
        {
            StartPrepSDKCall(SDKCall_Player);
            if (PrepSDKCall_SetFromConf(hAmmo, SDKConf_Signature, "CBaseCombatCharacter::GiveAmmo"))
            {
                PrepSDKCall_AddParameter(SDKType_PlainOldData, SDKPass_Plain);   // amount
                PrepSDKCall_AddParameter(SDKType_PlainOldData, SDKPass_Plain);   // ammoType
                PrepSDKCall_AddParameter(SDKType_PlainOldData, SDKPass_Plain);   // suppressSound
                PrepSDKCall_SetReturnInfo(SDKType_PlainOldData, SDKPass_Plain);
                g_hSDK_GiveAmmo = EndPrepSDKCall();
            }
            delete hAmmo;
        }
        if (g_hSDK_GiveAmmo == null)
            LogError("[Ammo] Unable to create CBaseCombatCharacter::GiveAmmo call, ammo refill will fall back to the old logic");
    }

    delete hGameData;
}

void InitPatchs(GameData hGameData = null)
{
    int iOffset = hGameData.GetOffset("RoundRespawn_Offset");
    if (iOffset == -1)
        SetFailState("Failed to find offset: RoundRespawn_Offset");

    int iByteMatch = hGameData.GetOffset("RoundRespawn_Byte");
    if (iByteMatch == -1)
        SetFailState("Failed to find byte: RoundRespawn_Byte");

    g_pStatsCondition = hGameData.GetMemSig("CTerrorPlayer::RoundRespawn");
    if (!g_pStatsCondition)
        SetFailState("Failed to find address: CTerrorPlayer::RoundRespawn");

    g_pStatsCondition += view_as<Address>(iOffset);
    int iByteOrigin = LoadFromAddress(g_pStatsCondition, NumberType_Int8);
    if (iByteOrigin != iByteMatch)
        SetFailState("Failed to load 'CTerrorPlayer::RoundRespawn', byte mis-match @ %d (0x%02X != 0x%02X)", iOffset, iByteOrigin, iByteMatch);
}

// https://forums.alliedmods.net/showthread.php?t=323220
void StatsConditionPatch(bool patch)
{
    static bool patched;
    if (!patched && patch)
    {
        patched = true;
        StoreToAddress(g_pStatsCondition, 0xEB, NumberType_Int8);
    }
    else if (patched && !patch) {
        patched = false;
        StoreToAddress(g_pStatsCondition, 0x75, NumberType_Int8);
    }
}

void LoadStringFromAdddress(Address pAddr, char[] buffer, int maxlength)
{
    int  i;
    char val;
    while (i < maxlength)
    {
        val = LoadFromAddress(pAddr + view_as<Address>(i), NumberType_Int8);
        if (val == 0)
        {
            buffer[i] = '\0';
            break;
        }
        buffer[i++] = val;
    }
    buffer[maxlength - 1] = '\0';
}
Handle PrepCreateBotCallFromAddress(StringMap SiFuncHashMap, const char[] SIName)
{
    Address pAddr;
    StartPrepSDKCall(SDKCall_Static);
    if (!SiFuncHashMap.GetValue(SIName, pAddr) || !PrepSDKCall_SetAddress(pAddr))
        SetFailState("Unable to find NextBotCreatePlayer<%s> address in memory.", SIName);
    PrepSDKCall_AddParameter(SDKType_String, SDKPass_Pointer);
    PrepSDKCall_SetReturnInfo(SDKType_CBasePlayer, SDKPass_Pointer);
    return EndPrepSDKCall();
}

void PrepWindowsCreateBotCalls(Address pJumpTableAddr)
{
    StringMap hashMap = new StringMap();
    // We have the address of the jump table, starting at the first PUSH instruction of the
    // PUSH mem32 (5 bytes)
    // CALL rel32 (5 bytes)
    // JUMP rel8 (2 bytes)
    // repeated pattern.

    // Each push is pushing the address of a string onto the stack. Let's grab these strings to identify each case.
    // "Hunter" / "Smoker" / etc.
    for (int i; i < 7; i++)
    {
        // 12 bytes in PUSH32, CALL32, JMP8.
        Address pCaseBase     = pJumpTableAddr + view_as<Address>(i * 12);
        Address pSIStringAddr = view_as<Address>(LoadFromAddress(pCaseBase + view_as<Address>(1), NumberType_Int32));
        char    SIName[32];
        LoadStringFromAdddress(pSIStringAddr, SIName, sizeof SIName);

        Address pFuncRefAddr                 = pCaseBase + view_as<Address>(6);    // 2nd byte of call, 5+1 byte offset.
        int     funcRelOffset                = LoadFromAddress(pFuncRefAddr, NumberType_Int32);
        Address pCallOffsetBase              = pCaseBase + view_as<Address>(10);    // first byte of next instruction after the CALL instruction
        Address pNextBotCreatePlayerBotTAddr = pCallOffsetBase + view_as<Address>(funcRelOffset);
        DebugPrint("Found NextBotCreatePlayerBot<%s>() @ %08x", SIName, pNextBotCreatePlayerBotTAddr);
        hashMap.SetValue(SIName, pNextBotCreatePlayerBotTAddr);
    }

    g_hSDK_NextBotCreatePlayerBot_Smoker = PrepCreateBotCallFromAddress(hashMap, "Smoker");
    if (!g_hSDK_NextBotCreatePlayerBot_Smoker)
        SetFailState("Cannot initialize %s SDKCall, address lookup failed.", NAME_CreateSmoker);

    g_hSDK_NextBotCreatePlayerBot_Boomer = PrepCreateBotCallFromAddress(hashMap, "Boomer");
    if (!g_hSDK_NextBotCreatePlayerBot_Boomer)
        SetFailState("Cannot initialize %s SDKCall, address lookup failed.", NAME_CreateBoomer);

    g_hSDK_NextBotCreatePlayerBot_Hunter = PrepCreateBotCallFromAddress(hashMap, "Hunter");
    if (!g_hSDK_NextBotCreatePlayerBot_Hunter)
        SetFailState("Cannot initialize %s SDKCall, address lookup failed.", NAME_CreateHunter);

    g_hSDK_NextBotCreatePlayerBot_Spitter = PrepCreateBotCallFromAddress(hashMap, "Spitter");
    if (!g_hSDK_NextBotCreatePlayerBot_Spitter)
        SetFailState("Cannot initialize %s SDKCall, address lookup failed.", NAME_CreateSpitter);

    g_hSDK_NextBotCreatePlayerBot_Jockey = PrepCreateBotCallFromAddress(hashMap, "Jockey");
    if (!g_hSDK_NextBotCreatePlayerBot_Jockey)
        SetFailState("Cannot initialize %s SDKCall, address lookup failed.", NAME_CreateJockey);

    g_hSDK_NextBotCreatePlayerBot_Charger = PrepCreateBotCallFromAddress(hashMap, "Charger");
    if (!g_hSDK_NextBotCreatePlayerBot_Charger)
        SetFailState("Cannot initialize %s SDKCall, address lookup failed.", NAME_CreateCharger);

    g_hSDK_NextBotCreatePlayerBot_Tank = PrepCreateBotCallFromAddress(hashMap, "Tank");
    if (!g_hSDK_NextBotCreatePlayerBot_Tank)
        SetFailState("Cannot initialize %s SDKCall, address lookup failed.", NAME_CreateTank);
}

void PrepLinuxCreateBotCalls(GameData hGameData = null)
{
    StartPrepSDKCall(SDKCall_Static);
    if (!PrepSDKCall_SetFromConf(hGameData, SDKConf_Signature, NAME_CreateSmoker))
        SetFailState("Failed to find signature: %s", NAME_CreateSmoker);
    PrepSDKCall_AddParameter(SDKType_String, SDKPass_Pointer);
    PrepSDKCall_SetReturnInfo(SDKType_CBasePlayer, SDKPass_Pointer);
    g_hSDK_NextBotCreatePlayerBot_Smoker = EndPrepSDKCall();
    if (!g_hSDK_NextBotCreatePlayerBot_Smoker)
        SetFailState("Failed to create SDKCall: %s", NAME_CreateSmoker);

    StartPrepSDKCall(SDKCall_Static);
    if (!PrepSDKCall_SetFromConf(hGameData, SDKConf_Signature, NAME_CreateBoomer))
        SetFailState("Failed to find signature: %s", NAME_CreateBoomer);
    PrepSDKCall_AddParameter(SDKType_String, SDKPass_Pointer);
    PrepSDKCall_SetReturnInfo(SDKType_CBasePlayer, SDKPass_Pointer);
    g_hSDK_NextBotCreatePlayerBot_Boomer = EndPrepSDKCall();
    if (!g_hSDK_NextBotCreatePlayerBot_Boomer)
        SetFailState("Failed to create SDKCall: %s", NAME_CreateBoomer);

    StartPrepSDKCall(SDKCall_Static);
    if (!PrepSDKCall_SetFromConf(hGameData, SDKConf_Signature, NAME_CreateHunter))
        SetFailState("Failed to find signature: %s", NAME_CreateHunter);
    PrepSDKCall_AddParameter(SDKType_String, SDKPass_Pointer);
    PrepSDKCall_SetReturnInfo(SDKType_CBasePlayer, SDKPass_Pointer);
    g_hSDK_NextBotCreatePlayerBot_Hunter = EndPrepSDKCall();
    if (!g_hSDK_NextBotCreatePlayerBot_Hunter)
        SetFailState("Failed to create SDKCall: %s", NAME_CreateHunter);

    StartPrepSDKCall(SDKCall_Static);
    if (!PrepSDKCall_SetFromConf(hGameData, SDKConf_Signature, NAME_CreateSpitter))
        SetFailState("Failed to find signature: %s", NAME_CreateSpitter);
    PrepSDKCall_AddParameter(SDKType_String, SDKPass_Pointer);
    PrepSDKCall_SetReturnInfo(SDKType_CBasePlayer, SDKPass_Pointer);
    g_hSDK_NextBotCreatePlayerBot_Spitter = EndPrepSDKCall();
    if (!g_hSDK_NextBotCreatePlayerBot_Spitter)
        SetFailState("Failed to create SDKCall: %s", NAME_CreateSpitter);

    StartPrepSDKCall(SDKCall_Static);
    if (!PrepSDKCall_SetFromConf(hGameData, SDKConf_Signature, NAME_CreateJockey))
        SetFailState("Failed to find signature: %s", NAME_CreateJockey);
    PrepSDKCall_AddParameter(SDKType_String, SDKPass_Pointer);
    PrepSDKCall_SetReturnInfo(SDKType_CBasePlayer, SDKPass_Pointer);
    g_hSDK_NextBotCreatePlayerBot_Jockey = EndPrepSDKCall();
    if (!g_hSDK_NextBotCreatePlayerBot_Jockey)
        SetFailState("Failed to create SDKCall: %s", NAME_CreateJockey);

    StartPrepSDKCall(SDKCall_Static);
    if (!PrepSDKCall_SetFromConf(hGameData, SDKConf_Signature, NAME_CreateCharger))
        SetFailState("Failed to find signature: %s", NAME_CreateCharger);
    PrepSDKCall_AddParameter(SDKType_String, SDKPass_Pointer);
    PrepSDKCall_SetReturnInfo(SDKType_CBasePlayer, SDKPass_Pointer);
    g_hSDK_NextBotCreatePlayerBot_Charger = EndPrepSDKCall();
    if (!g_hSDK_NextBotCreatePlayerBot_Charger)
        SetFailState("Failed to create SDKCall: %s", NAME_CreateCharger);

    StartPrepSDKCall(SDKCall_Static);
    if (!PrepSDKCall_SetFromConf(hGameData, SDKConf_Signature, NAME_CreateTank))
        SetFailState("Failed to find signature: %s", NAME_CreateTank);
    PrepSDKCall_AddParameter(SDKType_String, SDKPass_Pointer);
    PrepSDKCall_SetReturnInfo(SDKType_CBasePlayer, SDKPass_Pointer);
    g_hSDK_NextBotCreatePlayerBot_Tank = EndPrepSDKCall();
    if (!g_hSDK_NextBotCreatePlayerBot_Tank)
        SetFailState("Failed to create SDKCall: %s", NAME_CreateTank);
}

public Action L4D_OnGrabWithTongue(int victim, int attacker)
{
    if (!g_bIgnoreAbility[victim])
        return Plugin_Continue;

    return Plugin_Handled;
}

public Action L4D_OnPouncedOnSurvivor(int victim, int attacker)
{
    if (!g_bIgnoreAbility[victim])
        return Plugin_Continue;

    return Plugin_Handled;
}

public Action L4D2_OnJockeyRide(int victim, int attacker)
{
    if (!g_bIgnoreAbility[victim])
        return Plugin_Continue;

    return Plugin_Handled;
}

public Action L4D2_OnStartCarryingVictim(int victim, int attacker)
{
    if (!g_bIgnoreAbility[victim])
        return Plugin_Continue;

    return Plugin_Handled;
}

public Action L4D2_OnPummelVictim(int attacker, int victim)
{
    if (!g_bIgnoreAbility[victim])
        return Plugin_Continue;

    // from "left4dhooks_test.sp"
    DataPack dPack = new DataPack();
    dPack.WriteCell(GetClientUserId(attacker));
    dPack.WriteCell(GetClientUserId(victim));
    RequestFrame(OnPummelTeleport, dPack);

    // Block the stumble animation (the following 2 lines are already enabled):
    AnimHookEnable(victim, OnPummelOnAnimPre, INVALID_FUNCTION);
    CreateTimer(0.3, TimerOnPummelResetAnim, victim);

    return Plugin_Handled;
}

// To fix getting stuck use this:
void OnPummelTeleport(DataPack dPack)
{
    dPack.Reset();
    int attacker = dPack.ReadCell();
    int victim   = dPack.ReadCell();
    delete dPack;

    attacker = GetClientOfUserId(attacker);
    if (!attacker || !IsClientInGame(attacker))
        return;

    victim = GetClientOfUserId(victim);
    if (!victim || !IsClientInGame(victim))
        return;

    SetVariantString("!activator");
    AcceptEntityInput(victim, "SetParent", attacker);
    TeleportEntity(victim, view_as<float>({ 50.0, 0.0, 0.0 }), NULL_VECTOR, NULL_VECTOR);
    AcceptEntityInput(victim, "ClearParent");
}

// To block the stumble animation use the next two functions:
Action OnPummelOnAnimPre(int client, int &anim)
{
    if (anim == L4D2_ACT_TERROR_SLAMMED_WALL || anim == L4D2_ACT_TERROR_SLAMMED_GROUND)
    {
        anim = L4D2_ACT_STAND;
        return Plugin_Changed;
    }

    return Plugin_Continue;
}

// Don't need client userID since it's not going to be validated just removed
Action TimerOnPummelResetAnim(Handle timer, any victim)
{
    AnimHookDisable(victim, OnPummelOnAnimPre);

    return Plugin_Continue;
}

// ====================================================================================================
//					WEAPON HANDLING
// ====================================================================================================
public void WH_OnMeleeSwing(int client, int weapon, float &speedmodifier)
{
    speedmodifier = SpeedModifier(client, speedmodifier);    // send speedmodifier to be modified
}

public void WH_OnStartThrow(int client, int weapon, L4D2WeaponType weapontype, float &speedmodifier)
{
    speedmodifier = SpeedModifier(client, speedmodifier);
}

public void WH_OnReadyingThrow(int client, int weapon, L4D2WeaponType weapontype, float &speedmodifier)
{
    speedmodifier = SpeedModifier(client, speedmodifier);
}

public void WH_OnReloadModifier(int client, int weapon, L4D2WeaponType weapontype, float &speedmodifier)
{
    speedmodifier = SpeedModifier(client, speedmodifier);
}

public void WH_OnGetRateOfFire(int client, int weapon, L4D2WeaponType weapontype, float &speedmodifier)
{
    switch (weapontype)
    {
        case L4D2WeaponType_Rifle, L4D2WeaponType_RifleSg552, L4D2WeaponType_SMG, L4D2WeaponType_RifleAk47, L4D2WeaponType_SMGMp5, L4D2WeaponType_SMGSilenced, L4D2WeaponType_RifleM60:
            return;
    }

    speedmodifier = SpeedModifier(client, speedmodifier);
}

public void WH_OnDeployModifier(int client, int weapon, L4D2WeaponType weapontype, float &speedmodifier)
{
    speedmodifier = SpeedModifier(client, speedmodifier);
}

float SpeedModifier(int client, float speedmodifier)
{
    if (g_fSpeedUp[client] > 1.0)
        speedmodifier = speedmodifier * g_fSpeedUp[client];    // multiply current modifier to not overwrite any existing modifiers already

    return speedmodifier;
}

/**
 * Debug output: when rygive_debug=0, nothing is printed at all.
 */
void DebugPrint(const char[] fmt, any ...)
{
    if (g_hDebug == null || !g_hDebug.BoolValue)
        return;

    char buffer[512];
    VFormat(buffer, sizeof buffer, fmt, 2);
    PrintToServer("%s", buffer);
}

void TChat(int client, const char[] prefix, const char[] phrase, any a1 = 0, any a2 = 0)
{
    char body[254];
    char line[300];
    SetGlobalTransTarget(client);
    Format(body, sizeof(body), "%t", phrase, a1, a2);
    Format(line, sizeof(line), "%s%s", prefix, body);
    CPrintToChat(client, "%s", line);
}

void TMenuTitle(Menu menu, int client, const char[] phrase, any a1 = 0)
{
    char buffer[128];
    SetGlobalTransTarget(client);
    Format(buffer, sizeof(buffer), "%t", phrase, a1);
    menu.SetTitle("%s", buffer);
}

void TMenuAddItem(Menu menu, int client, const char[] info, const char[] phrase, any a1 = 0)
{
    char buffer[128];
    SetGlobalTransTarget(client);
    Format(buffer, sizeof(buffer), "%t", phrase, a1);
    menu.AddItem(info, buffer);
}
