#pragma semicolon 1
#pragma tabsize 4

#include <sourcemod>

public Plugin:myinfo = 
{
	name = "Multiplayer Idle Fix (Patch Edition)",
	author = "XiaolinRM",
	description = "Fix character mismatch and stuck-spectator bugs when players idle with duplicate characters",
	version = "3.0",
	url = "https://xiaolinRM.com"
};

new Address:g_hAddress;
new Address:g_hAddress2;
new g_iOffset;

new bool:g_bEnabled;
new g_originalData[3];

public OnPluginStart()
{
	new Handle:hGameData = LoadGameConfigFile("xiaolinRM_idlefix");
	if (!hGameData) SetFailState("Failed to read signature file 'xiaolinRM_idlefix.txt'");

	g_hAddress = GameConfGetAddress(hGameData, "GoAwayFromKeyboard");
	if (!g_hAddress) SetFailState("Signature 'CTerrorPlayer::GoAwayFromKeyboard' is invalid");

	new offset1 = GameConfGetOffset(hGameData, "Offset1");
	if (offset1 == -1) SetFailState("Failed to read offset 'Offset1'");
	new offset2 = GameConfGetOffset(hGameData, "Offset2");
	if (offset2 == -1) SetFailState("Failed to read offset 'Offset2'");
	new offset3 = GameConfGetOffset(hGameData, "Offset3");
	if (offset3 != -1) g_hAddress2 = g_hAddress + Address:offset3;
	if (g_hAddress2 && LoadFromAddress(g_hAddress2, NumberType_Int16) != 0xC483)
		SetFailState("Offset 'Offset3' is invalid");

	CloseHandle(hGameData);
	g_hAddress += Address:offset1;
	g_iOffset = offset2 - offset1;

	for (new i = 0; i < sizeof(g_originalData); i++)
		g_originalData[i] = LoadFromAddress(g_hAddress + Address:(i * 4), NumberType_Int32);

	HookEvent("player_bot_replace", Event_PlayerBotReplace);
	HookEvent("player_afk", Event_PlayerAfk, EventHookMode_Pre);
}

public OnPluginEnd()
{
	DisablePatch();
}

public OnGameFrame()
{
	DisablePatch();
}

public Event_PlayerBotReplace(Handle:event, const String:name[], bool:dontBroadcast)
{
	new client = GetClientOfUserId(GetEventInt(event, "bot"));
	if (client && IsClientInGame(client))
	{
		new String:netClass[64];
		GetEntityNetClass(client, netClass, sizeof(netClass));
		if (strcmp(netClass, "SurvivorBot") == 0)
		{
			EnablePatch(GetEntityAddress(client));
			return;
		}
	}
	DisablePatch();
}

public Event_PlayerAfk(Handle:event, const String:name[], bool:dontBroadcast)
{
	DisablePatch();
}

EnablePatch(any:value)
{
	StoreToAddress(g_hAddress, 0xA1, NumberType_Int8);
	StoreToAddress(g_hAddress + Address:1, _:g_hAddress + 7, NumberType_Int32);
	StoreToAddress(g_hAddress + Address:5, 0xEB, NumberType_Int8);
	StoreToAddress(g_hAddress + Address:6, g_iOffset - 7, NumberType_Int8);
	StoreToAddress(g_hAddress + Address:7, value, NumberType_Int32);
	if (g_hAddress2) StoreToAddress(g_hAddress2, 0x01EB, NumberType_Int16);
	g_bEnabled = true;
}

DisablePatch()
{
	if (!g_bEnabled) return;
	for (new i = 0; i < sizeof(g_originalData); i++)
		StoreToAddress(g_hAddress + Address:(i * 4), g_originalData[i], NumberType_Int32);
	if (g_hAddress2) StoreToAddress(g_hAddress2, 0xC483, NumberType_Int16);
	g_bEnabled = false;
}
