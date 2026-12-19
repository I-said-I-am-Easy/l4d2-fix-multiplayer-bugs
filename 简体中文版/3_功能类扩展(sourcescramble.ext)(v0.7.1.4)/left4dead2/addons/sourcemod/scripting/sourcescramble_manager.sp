/*
 * Source Scramble Manager
 * Author: nosoop
 * Upstream: https://github.com/nosoop/SMExt-SourceScramble
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
/**
 * SourceScramble Manager
 * 
 * 用于加载简单内存补丁的加载器。
 */
#pragma semicolon 1
#pragma newdecls required
#include <sourcemod>
#include <sourcescramble>

#define PLUGIN_VERSION "1.2.0"
public Plugin myinfo =
{
	name = "Source Scramble Manager",
	author = "nosoop",
	description = "从配置文件加载简单汇编补丁的辅助插件。",
	version = PLUGIN_VERSION,
	url = "https://github.com/nosoop/SMExt-SourceScramble"
}

public void OnPluginStart()
{
	SMCParser parser = new SMCParser();
	parser.OnKeyValue = smcPatchMemConfigEntry;
	
	char sConfigFile[PLATFORM_MAX_PATH];
	BuildPath(Path_SM, sConfigFile, sizeof sConfigFile, "configs/sourcescramble_manager.cfg");
	parser.ParseFile(sConfigFile);
	
	char sConfigDirectory[PLATFORM_MAX_PATH];
	BuildPath(Path_SM, sConfigDirectory, sizeof sConfigDirectory, "configs/sourcescramble");
	if(DirExists(sConfigDirectory))
	{
		DirectoryListing dlConfig = OpenDirectory(sConfigDirectory, true);
		if(dlConfig)
		{
			char sEntryPath[PLATFORM_MAX_PATH];
			FileType dlEntryType;
			while(dlConfig.GetNext(sEntryPath, sizeof sEntryPath, dlEntryType))
			{
				if(dlEntryType != FileType_File)
					continue;

				FormatEx(sConfigFile, sizeof sConfigFile, "%s/%s", sConfigDirectory, sEntryPath);
				parser.ParseFile(sConfigFile);
			}

			delete dlConfig;
		}
	}

	delete parser;
}

SMCResult smcPatchMemConfigEntry(SMCParser smc, const char[] key, const char[] value, bool key_quotes, bool value_quotes)
{
	GameData hGameData = new GameData(key);
	if(!hGameData)
	{
		LogError("加载 gamedata 文件 \"%s.txt\" 失败。", key);
		return SMCParse_Continue;
	}

	// 插件卸载时会自动清理补丁
	MemoryPatch patch = MemoryPatch.CreateFromConf(hGameData, value);
	delete hGameData;

	if(!patch.Validate())
		LogError("[sourcescramble] 校验补丁 \"%s\"（来自 \"%s\"）失败", value, key);
	else if(patch.Enable())
		PrintToServer("[sourcescramble] 已启用补丁 \"%s\"（来自 \"%s\"），地址：0x%08X", value, key, patch.Address);

	return SMCParse_Continue;
}
