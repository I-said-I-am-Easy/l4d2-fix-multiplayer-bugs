# [L4D2] Equipment Save Manager (for multiplayer, clone, and mid-game character change scenarios)

> **Hard dependency:** `3_Source-Scramble-Extension` must be installed.
> The plugin uses the `<sourcescramble>` `MemoryPatch` to modify transition restore functions.

Plugin: `l4d2_restart_equipment_manager.smx`  
Source: `l4d2_restart_equipment_manager.sp`  
gamedata: `l4d2_restart_equipment_manager.txt`

Plugin version: **1.0.1** (2026-12-29)

## What's New in v1.0.1

- `OnMapEnd` now clears the plugin's cached raw `KeyValues*` pointers, bot data, rewrite records and entity assignments, and disables the `RestoreByUserId` memory patch; restored entries are nulled. Engine-created transition equipment saves are untouched.
- Added null/pointer/bounds checks in the transition-restore and player-save-restore hooks; when the cvar is disabled during a restart, rewritten saves are restored and the patch is disabled first.
- Added survivor-model validation (team 2, character 0–7, non-empty, not `models/infected/`) before writing `ModelName` or filling missing bot equipment, preventing `models/infected/hunter.mdl` and similar bad models from polluting saves.
- Compatibility: no gamedata, cvar or command changes; normal map-transition restoration is still handled by the engine.

## Features

- Restores the previous chapter's equipment and character state after a wipe restart.
- Supports multiple players using the same character, clone characters, and mid-game character changes.
- Matches saved data by `UserId`, preventing equipment/character mismatches caused by character-index allocation.
- Restores character, model, weapons, ammo, health, and other transition save data.
- Bot data selection can use the model name or the survivor character.
- The transition Bot restore cap uses runtime `MaxClients`:
  - Windows: `MaxClients`
  - Linux: `MaxClients - 1`
- Can restore all saved transition Bots beyond the original 4-Bot limit.
- Provides `sm_ge` so a player can give up their chapter-clear save and move it into the public save pool.
- After `InfoChangelevel::SaveEntities` starts, `sm_ge` is locked until the next map's `OnMapStart` so the next map's transition saves are not corrupted.
- Includes a debug logging switch for save matching and restore diagnostics.

## Supported Environment

- Game: Left 4 Dead 2 dedicated server (Windows / Linux)
- Version: **2243** verified (Windows signatures are based on 2243 `server.dll`); Linux uses symbol names
- SourceMod: **1.11+** (1.12 recommended; DHooks is required, normally bundled with SM 1.11+)
- MetaMod:Source: **1.11+**

## Installation

| Platform | Plugin | gamedata |
|---|---|---|
| Windows / Linux | `left4dead2/addons/sourcemod/plugins/l4d2_restart_equipment_manager.smx` | `left4dead2/addons/sourcemod/gamedata/l4d2_restart_equipment_manager.txt` |

## Console Variables

| cvar | Default | Description |
|---|---|---|
| `l4d2_restart_equipment_manager_enabled` | `1` | Enable wipe-restart equipment/character restoration (0: No \| 1: Yes) |
| `l4d2_restart_equipment_manager_choose_bot_data` | `1` | Bot data selection basis (0: model name \| 1: survivor character) |
| `l4d2_restart_equipment_manager_debug` | `0` | Debug logging (0: No \| 1: Yes) |

## Commands

| Command | Permission | Description |
|---|---|---|
| `sm_ge` | Everyone | Give up your chapter-clear save and move it into the public save pool |

## Compilation (Optional)

```text
spcomp64.exe left4dead2/addons/sourcemod/scripting/l4d2_restart_equipment_manager.sp -i left4dead2/addons/sourcemod/scripting/include -o left4dead2/addons/sourcemod/plugins/l4d2_restart_equipment_manager.smx
```

Compilation dependencies: standard includes (sourcemod / dhooks / sourcescramble).

## Windows Test Environment

1. Install the Windows L4D2 Dedicated Server (AppID `222860`).
2. Install MetaMod:Source `1.11+`.
3. Install SourceMod `1.11+` and DHooks.
4. Merge the `left4dead2` directory from this package into the server root.
5. Run `sm plugins list` in the console and confirm the plugin is `running`.

> Windows signatures only match the 2243 build of `server.dll`; regenerate them after a server update.

## Test Focus

- Restart the chapter after a wipe and verify equipment/characters return to the correct players by `UserId`.
- Test multiple players with the same character and mid-game character changes.
- `sm_ge` can discard your save before checkpoint entity saving begins; it is locked until the next map while saving.

## Translations

`left4dead2/addons/sourcemod/translations/l4d2_restart_equipment_manager.phrases.txt`

Supports Simplified Chinese, Traditional Chinese, English, and Japanese.

## Video Demo

[Bilibili video demo](https://www.bilibili.com/video/BV1NRC2zNErd/)
