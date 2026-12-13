# [L4D2] Fix Charger Collision with Duplicate Survivor Characters

> **Hard dependencies:** `sourcescramble.ext`, DHooks.
> The plugin uses `MemoryPatch` and DHook to fix Charger collision marking.

Plugin: `Charger_Collision_patch.smx`  
Source: `Charger_Collision_patch.sp`  
gamedata: `charger_collision_patch.txt`

## Features

- Fixes the issue where, when multiple survivors use the same character, one survivor hit by a Charger prevents other survivors with that character from being charged.
- Fixes the per-target collision marking limit when a Charger hits the same target multiple times.
- Preserves the original plugin's Charger impact, throw and sound handling.
- Does not modify survivor characters or team assignment.
- Suitable for servers with multiple survivors using the same character or clone characters.

## Supported Environment

- Game: Left 4 Dead 2 dedicated server (Windows / Linux)
- Version: **2243** verified
- SourceMod: **1.11+** (1.12 recommended)
- MetaMod:Source: **1.11+**
- Extensions: `sourcescramble.ext`, DHooks

## Installation

| Platform | Plugin | gamedata |
|---|---|---|
| Windows / Linux | `left4dead2/addons/sourcemod/plugins/Charger_Collision_patch.smx` | `left4dead2/addons/sourcemod/gamedata/charger_collision_patch.txt` |

## Notes

- Original plugin: Lux's `Charger_Collision_patch` v2.0.1.
- The source keeps the original author's GPL license and copyright notice.
- Windows signatures only match the 2243 `server.dll`; regenerate them after a server update.
