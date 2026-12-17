#pragma semicolon 1
#pragma newdecls required
#pragma tabsize 4

#include <sourcemod>
#include <l4d2_nativevote>

public Plugin myinfo =
{
    name        = "All_round_cfg_vote",
    author      = "小燐RM",
    description = "Custom vote actions that execute CFG files, defined in a KeyValues file",
    version     = "1.0",
    url         = "https://xiaolinRM.com"
};

KeyValues g_kData;
KeyValues g_kVote;
KeyValues g_kExec;
ConVar    g_cFile;
char      g_sConfig[256];
int       g_iSelection[MAXPLAYERS + 1];
float     g_fEngineTime;

public void OnPluginStart()
{
    g_cFile = CreateConVar("All_round_vote_cfg_datafile", "data/All_round_data/All_round_vote/All_round_vote_cfg/All_round_vote_cfg_default.txt");
    g_cFile.AddChangeHook(OnConVarChanged);
    g_cFile.GetString(g_sConfig, sizeof g_sConfig);
    BuildPath(Path_SM, g_sConfig, sizeof g_sConfig, g_sConfig);

    // Do not give up on the first load failure; clear the configuration and wait for a later reload
    g_kData = new KeyValues("VoteCFG");
    if (!FileExists(g_sConfig) || !g_kData.ImportFromFile(g_sConfig))
    {
        delete g_kData;
        g_kData      = null;
        g_sConfig[0] = '\0';
        PrintToServer("[All_round_vote_cfg] Failed to read the data file; the plugin will wait for configuration to be loaded");
    }

    g_kVote = new KeyValues("VoteSelect");

    RegConsoleCmd("sm_v", ConCmd_v, "Players: show the vote menu / Server console: reload the data file");
}

public void OnMapStart()
{
    delete g_kVote;
    g_kVote = new KeyValues("VoteSelect");
}

public void OnMapEnd()
{
    delete g_kVote;
}

public void OnConVarChanged(ConVar convar, const char[] oldValue, const char[] newValue)
{
    g_cFile.GetString(g_sConfig, sizeof g_sConfig);
    BuildPath(Path_SM, g_sConfig, sizeof g_sConfig, g_sConfig);

    KeyValues kData = new KeyValues("VoteCFG");
    if (!FileExists(g_sConfig) || !kData.ImportFromFile(g_sConfig))
    {
        // Load failed: clear the configuration and do not keep the previous one
        delete kData;
        delete g_kData;
        g_kData      = null;
        g_sConfig[0] = '\0';
        PrintToServer("[All_round_vote_cfg] Failed to read the data file; configuration cleared");
        return;
    }
    delete g_kData;
    g_kData = kData;
}

Action ConCmd_v(int client, int args)
{
    if (client)
    {
        if (!g_kVote) return Plugin_Handled;
        // Notify the player when the configuration is empty
        if (!g_kData)
        {
            PrintToChat(client, "\x04[Warning]\x05Failed to read the server's vote configuration file!");
            return Plugin_Handled;
        }
        g_kVote.Rewind();
        if (g_kVote.JumpToKey(IntToChars(GetClientUserId(client))))
        {
            g_kVote.DeleteThis();
            g_kVote.Rewind();
        }
        Menu_Node(client);
        return Plugin_Handled;
    }

    KeyValues kData = new KeyValues("VoteCFG");
    if (!FileExists(g_sConfig) || !kData.ImportFromFile(g_sConfig))
    {
        delete kData;
        delete g_kData;
        g_kData      = null;
        g_sConfig[0] = '\0';
        ReplyToCommand(client, "[Vote] Failed to reload the data file; configuration cleared");
        return Plugin_Handled;
    }
    delete g_kData;
    g_kData = kData;
    ReplyToCommand(client, "[Vote] Data file reloaded successfully");

    return Plugin_Handled;
}

bool Menu_Node(int client, int item = 0, bool tip = true)
{
    if (!g_kVote) return false;

    g_kData.Rewind();
    if (!g_kData.GotoFirstSubKey(false))
    {
        g_kData.Rewind();
        if (tip) PrintToChat(client, "\x04[Vote]\x05No vote menu has been configured on this server");
        return false;
    }

    Menu menu = new Menu(MenuHandler_Node);
    menu.SetTitle("Vote Menu");

    g_kVote.Rewind();
    bool bVote = g_kVote.JumpToKey(IntToChars(GetClientUserId(client)));

    char sNode[256];
    do
    {
        if (g_kData.GetSectionName(sNode, sizeof sNode))
        {
            if (menu.ItemCount % 7 == 0)
                menu.AddItem("", "> Start Vote <");
            if (bVote && g_kVote.JumpToKey(sNode))
            {
                g_kVote.GoBack();
                char sItem[256];
                g_kVote.GetString(sNode, sItem, sizeof sItem);
                if (sItem[0])
                    Format(sItem, sizeof sItem, "%s -> %s", sNode, sItem);
                else
                    strcopy(sItem, sizeof sItem, sNode);
                menu.AddItem(sNode, sItem);
                continue;
            }
            menu.AddItem(sNode, sNode);
        }
    }
    while (g_kData.GotoNextKey(false));

    g_kData.Rewind();

    menu.ExitButton = true;
    menu.DisplayAt(client, item, MENU_TIME_FOREVER);

    return true;
}

public int MenuHandler_Node(Menu menu, MenuAction action, int client, int itemNum)
{
    switch (action)
    {
        case MenuAction_End: delete menu;
        case MenuAction_Select:
        {
            char sNode[256];
            menu.GetItem(itemNum, sNode, sizeof sNode);
            g_iSelection[client] = menu.Selection;

            if (!sNode[0])
            {
                if (!StartVote(client))
                    Menu_Node(client, g_iSelection[client], false);
                return 0;
            }

            if (!Menu_Vote(client, sNode))
            {
                if (g_kVote)
                {
                    g_kVote.Rewind();
                    bool bVote = g_kVote.JumpToKey(IntToChars(GetClientUserId(client)));
                    if (bVote)
                    {
                        if (g_kVote.JumpToKey(sNode))
                        {
                            g_kVote.DeleteThis();
                            g_kVote.Rewind();
                        }
                        g_kVote.Rewind();
                    }
                }
                Menu_Node(client, g_iSelection[client], false);
            }
        }
    }
    return 0;
}

bool Menu_Vote(int client, const char[] sNode, int item = 0, bool tip = true)
{
    if (!g_kVote) return false;

    g_kData.Rewind();
    if (!g_kData.JumpToKey(sNode))
    {
        g_kData.Rewind();
        if (tip) PrintToChat(client, "\x04[Vote]\x05This vote feature no longer exists");
        return false;
    }

    if (!g_kData.GotoFirstSubKey(false))
    {
        g_kData.Rewind();
        if (tip) PrintToChat(client, "\x04[Vote]\x05No action options are configured for this vote feature");
        return false;
    }

    Menu menu = new Menu(MenuHandler_Vote);
    menu.SetTitle(sNode);

    char sVote[256];
    do
    {
        if (g_kData.GetSectionName(sVote, sizeof sVote) && strcmp(sVote, "#level", false) != 0)
            menu.AddItem(sNode, sVote);
    }
    while (g_kData.GotoNextKey(false));

    g_kData.Rewind();

    menu.ExitBackButton = true;
    menu.ExitButton     = true;
    menu.DisplayAt(client, item, MENU_TIME_FOREVER);

    return true;
}

public int MenuHandler_Vote(Menu menu, MenuAction action, int client, int itemNum)
{
    switch (action)
    {
        case MenuAction_End: delete menu;
        case MenuAction_Cancel:
            if (itemNum == MenuCancel_ExitBack) Menu_Node(client, g_iSelection[client]);
        case MenuAction_Select:
        {
            char sNode[256], sVote[256];
            menu.GetItem(itemNum, sNode, sizeof sNode, _, sVote, sizeof sVote);
            int iSelection = menu.Selection;

            if (SetVote(client, sNode, sVote))
                Menu_Node(client, g_iSelection[client]);
            else if (!Menu_Vote(client, sNode, iSelection, false))
            {
                if (g_kVote)
                {
                    g_kVote.Rewind();
                    bool bVote = g_kVote.JumpToKey(IntToChars(GetClientUserId(client)));
                    if (bVote)
                    {
                        if (g_kVote.JumpToKey(sNode))
                        {
                            g_kVote.DeleteThis();
                            g_kVote.Rewind();
                        }
                        g_kVote.DeleteKey(sNode);
                        g_kVote.Rewind();
                    }
                }
                Menu_Node(client, g_iSelection[client], false);
            }
        }
    }
    return 0;
}

bool SetVote(int client, const char[] sNode, const char[] sVote)
{
    if (!g_kVote) return false;

    g_kData.Rewind();
    if (!g_kData.JumpToKey(sNode))
    {
        g_kData.Rewind();
        PrintToChat(client, "\x04[Vote]\x05This vote feature no longer exists");
        return false;
    }

    if (!g_kData.JumpToKey(sVote))
    {
        g_kData.Rewind();
        PrintToChat(client, "\x04[Vote]\x05This action option no longer exists");
        return false;
    }

    if (!g_kData.GotoFirstSubKey(false))
    {
        g_kData.Rewind();
        PrintToChat(client, "\x04[Vote]\x05No commands are configured for this action option");
        return false;
    }

    g_kData.Rewind();

    g_kVote.Rewind();
    g_kVote.JumpToKey(IntToChars(GetClientUserId(client)), true);

    // Selecting the same option again cancels the selection
    char sExisting[256];
    g_kVote.GetString(sNode, sExisting, sizeof sExisting);
    if (strcmp(sExisting, sVote) == 0)
    {
        g_kVote.DeleteKey(sNode);
    }
    else
    {
        g_kVote.SetString(sNode, sVote);
    }
    g_kVote.Rewind();

    return true;
}

bool StartVote(int client)
{
    if (!g_kVote) return false;
    if (!g_kData) return false;

    if (GetClientTeam(client) != 2 && !(GetUserFlagBits(client) & ADMFLAG_ROOT))
    {
        PrintToChat(client, "\x04[Vote]\x05You can only start a vote while on the survivor team");
        return false;
    }

    g_kVote.Rewind();

    if (!g_kVote.JumpToKey(IntToChars(GetClientUserId(client))))
    {
        PrintToChat(client, "\x04[Vote]\x05You have not set any vote contents yet");
        return false;
    }

    if (!g_kVote.GotoFirstSubKey(false))
    {
        g_kVote.Rewind();
        if (g_kVote.JumpToKey(IntToChars(GetClientUserId(client))))
        {
            g_kVote.DeleteThis();
            g_kVote.Rewind();
        }
        PrintToChat(client, "\x04[Vote]\x05You have not set any vote contents yet");
        return false;
    }

    if (GetEngineTime() - g_fEngineTime < 5.0 || !L4D2NativeVote_IsAllowNewVote())
    {
        PrintToChat(client, "\x04[Vote]\x05A vote is already in progress; please try again later");
        return false;
    }

    int       id;
    char      sNode[256], sVote[256];
    ArrayList listLevel = new ArrayList();
    ArrayList listNode  = new ArrayList(256);
    ArrayList listVote  = new ArrayList(256);
    do
    {
        if (!g_kVote.GetSectionSymbol(id) || !g_kVote.GetSectionName(sNode, sizeof sNode))
            continue;

        g_kVote.GoBack();
        g_kVote.GetString(sNode, sVote, sizeof sVote);
        g_kVote.JumpToKeySymbol(id);

        g_kData.Rewind();
        if (!g_kData.JumpToKey(sNode))
            continue;

        int level = g_kData.GetNum("#level");

        if (!g_kData.JumpToKey(sVote) || !g_kData.GotoFirstSubKey(false))
            continue;

        listLevel.Push(level);
        listNode.PushString(sNode);
        listVote.PushString(sVote);
        // g_kExec.SetString(sNode, sVote);
        // PrintToChatAll("\x04%d\x01. \x03%s \x01-> \x05%s", count, sNode, sVote);
    }
    while (g_kVote.GotoNextKey(false));

    if (!listLevel.Length)
    {
        delete listLevel;
        delete listNode;
        delete listVote;
        g_kVote.Rewind();
        if (g_kVote.JumpToKey(IntToChars(GetClientUserId(client))))
        {
            g_kVote.DeleteThis();
            g_kVote.Rewind();
        }
        PrintToChat(client, "\x04[Vote]\x05Your selected vote contents are no longer available; please select them again");
        return false;
    }

    delete g_kExec;
    g_kExec   = new KeyValues("VoteExecute");
    int count = 0;

    for (int length = listLevel.Length; length > 0; length = listLevel.Length)
    {
        int index;
        if (length != 1)
        {
            int level = listLevel.Get(0);
            for (int i = 1; i < length; i++)
            {
                int temp = listLevel.Get(i);
                if (temp > level)
                {
                    index = i;
                    level = temp;
                }
            }
        }
        listNode.GetString(index, sNode, sizeof sNode);
        listVote.GetString(index, sVote, sizeof sVote);
        listLevel.Erase(index);
        listNode.Erase(index);
        listVote.Erase(index);
        g_kExec.SetString(sNode, sVote);
        count++;
        PrintToChatAll("\x04%d\x01. \x05%s \x01-> \x03%s", count, sNode, sVote);
    }
    delete listLevel;
    delete listNode;
    delete listVote;

    L4D2NativeVote vote = L4D2NativeVote(VoteHandler);
    vote.SetDisplayText("Execute the selected vote contents?\n(see the chat for the vote contents)");
    vote.Initiator = client;
    int iCount     = 0;
    int[] iClients = new int[MaxClients];
    for (int i = 1; i <= MaxClients; i++)
        if (IsClientInGame(i) && !IsFakeClient(i) && (GetClientTeam(i) == 2 || GetClientTeam(i) == 3))
            iClients[iCount++] = i;
    if (!vote.DisplayVote(iClients, iCount, 20))
    {
        PrintToChatAll("\x04[Notice]\x05Failed to start the vote: there are no eligible players on the survivor or infected teams!");
        return false;
    }
    PrintToChatAll("\x04[Notice]\x05Execute the vote contents above?");

    return true;
}

void VoteHandler(L4D2NativeVote vote, VoteAction action, int param1, int param2)
{
    if (action != VoteAction_End)
        return;
    g_fEngineTime = GetEngineTime();
    if (vote.YesCount > vote.NoCount)
    {
        vote.SetPass("Vote passed, executing...");
        CreateTimer(2.0, Timer_ExecuteCfg);
        return;
    }
    vote.SetFail();
}

public Action Timer_ExecuteCfg(Handle timer)
{
    if (!g_kExec) return Plugin_Stop;
    if (!g_kData) return Plugin_Stop;

    g_kExec.Rewind();

    if (!g_kExec.GotoFirstSubKey(false))
        return Plugin_Stop;

    int  id;
    char sNode[256], sVote[256];
    do
    {
        if (!g_kExec.GetSectionSymbol(id) || !g_kExec.GetSectionName(sNode, sizeof sNode))
            continue;

        g_kExec.GoBack();
        g_kExec.GetString(sNode, sVote, sizeof sVote);
        g_kExec.JumpToKeySymbol(id);

        g_kData.Rewind();
        if (!g_kData.JumpToKey(sNode) || !g_kData.JumpToKey(sVote) || !g_kData.GotoFirstSubKey(false))
            continue;

        char sCmd[256];
        do
        {
            if (!g_kData.GetSectionName(sCmd, sizeof sCmd))
                continue;
            ReplaceString(sCmd, sizeof sCmd, "''", "\"");
            ServerCommand(sCmd);
        }
        while (g_kData.GotoNextKey(false));
    }
    while (g_kExec.GotoNextKey(false));

    g_kData.Rewind();

    return Plugin_Stop;
}

char[] IntToChars(int value)
{
    char str[16];
    IntToString(value, str, sizeof str);
    return str;
}
