# All_round_survivor_identity_select

> **Translator's note:** Because my English is very limited, this English pack was translated entirely by DeepSeek and may differ slightly from the original meaning. Please forgive any inaccuracies.

> **Hard dependency (1_ group)**: This plugin must be installed together with the other three plugins in the same group; otherwise it will not run or will report `Native not found`.  
> Reason: it requires natives such as `L4D2_SurvivorSet_GetEffective()` from `l4d2_survivor_set_manager`, which provides the actual character index pool of the current map; `l4d2_survivor_identity_setleast` provides `L4D2_SetLeast_Run()` / `L4D2_SetLeast_IsAvailable()`, and the two are hard dependencies on each other; both `l4d2_survivor_identity_manager` and `All_round_survivor_identity_select` depend on these natives. Compilation also depends on `l4d2_survivor_set.inc`, which is provided by the same group.



> All-round Campaign Server Survivor Character Identity Selection

Plugin file: `All_round_survivor_identity_select.smx` Source: `All_round_survivor_identity_select.sp` gamedata: `All_round_survivor_identity_select.txt`

Plugin version: **1.0.1** (2026-12-29)

## What's New in v1.0.1

- `GetModelIndex` / `IsGettingUp` now use a 64-byte model buffer, validate the `models/survivors/survivor_` prefix and length, and only then read the character marker byte.
- Added `modelIndex` bounds validation in `SetCharacterInfo`; calls `PrecacheModel` before `SetEntityModel`.
- Added a map-ready guard (`g_bMapStarted`) for `GetSurvivorSetMap` and a null guard for `g_cPrecacheAllSur`.
- Behavior boundary: this plugin is intended for standard-model selection. Non-standard custom model paths are no longer recognized by `GetModelIndex`; custom-model servers should use the identity manager or their own selector.

## Supported Environment

- Game: Left 4 Dead 2 dedicated server (Windows / Linux)
- Version: **2243** verified (Windows signature is based on 2243 `server.dll`); Linux uses symbol names
- SourceMod: **1.11+** (1.12 recommended; requires DHooks, which is usually bundled with SM 1.11+; if `sm exts list` does not show dhooks, install it separately)
- MetaMod:Source: **1.11+**

## Dependent Plugins

| Plugin | Purpose | Required |
|---|---|---|
| `l4d2_survivor_set_manager` | `L4D2_SurvivorSet_GetEffective()` native | Required |
| `left4dhooks` | `L4D_GetLastKnownArea` and other natives | Required |

## Load Order

Load the dependencies first: `l4d2_survivor_set_manager`, `left4dhooks`, then load this plugin.

## Installation

| Platform | Plugin | gamedata |
|---|---|---|
| Windows / Linux | `left4dead2/addons/sourcemod/plugins/All_round_survivor_identity_select.smx` | `left4dead2/addons/sourcemod/gamedata/All_round_survivor_identity_select.txt` |

## Console Variables

| cvar | Default Value | Description |
|---|---|---|
| `All_round_survivor_identity_select_enable` | `1` | Whether players are allowed to choose their own character with sm_csm? (0: players cannot choose \| 1: players can choose) |
| `All_round_csm_safearea_only` | `1` | Whether players are restricted to changing characters with csm only inside the safe area (0: available across the whole map \| 1: available only in the safe area) |
| `All_round_identity_repeat` | `1` | Whether survivors are forbidden from choosing duplicate characters (0: duplicate characters allowed \| 1: duplicate characters forbidden) |
| `All_round_block_cross_generation` | `1` | Whether switching to a character of a different generation is forbidden? (0: disable this restriction \| 1: on a L4D1 map, switching to a L4D2 character is forbidden; on a L4D2 map, switching to a L4D1 character is forbidden) |
| `All_round_csm_admin_flags` | `` | Permission flags allowed to use the csm command ((see admin_levels.cfg), leave empty: available to everyone, z: only root can use) |
| `All_round_survivor_identity_debug` | `0` | Whether to output this plugin's debug logs (0: no \| 1: yes) |

## Commands

| Command | Permission | Description |
|---|---|---|
| `sm_csm` | Everyone | Survivor players change the character they play |

## Compilation (Optional)

```
spcomp64.exe left4dead2/addons/sourcemod/scripting/All_round_survivor_identity_select.sp -i left4dead2/addons/sourcemod/scripting/include -o left4dead2/addons/sourcemod/plugins/All_round_survivor_identity_select.smx
```

Compilation dependency: `-i left4dead2/addons/sourcemod/scripting/include` (the package already contains the required .inc files).

## Setting Up a Windows Test Environment

1. **Install a Windows server**: Download the L4D2 Dedicated Server via SteamCMD (AppID `222860`), `app_update 222860 validate`.
2. **Install MetaMod:Source**: Windows version of `mmsource-1.11.x`, extract it to `left4dead2/addons/metamod`, and configure `left4dead2/addons/metamod.vdf`.
3. **Install SourceMod**: Windows version of SourceMod (recommended **1.11 / 1.12**), extract it to `left4dead2/addons/sourcemod`; after startup, confirm with `meta list` and `sm version` in the console.
4. **Confirm DHooks**: `sm exts list` should contain `dhooks` (usually bundled with SM 1.11+; if not, install the DHooks extension separately).
5. **Place this plugin**: Merge the `left4dead2` directory from this plugin's directory into the server root directory (overwrite directories of the same name).
6. **Place the dependencies**: Install them as described in "Dependent Plugins" above; use `sm plugins list` to confirm the dependencies are `running`.
7. **Load/Reload**: In the console, run `sm plugins load <plugin name>` (or change the map), then check the status with `sm plugins list`.
8. **Check the logs**: If gamedata fails to load, it will `SetFailState`; the error appears in `left4dead2/addons/sourcemod/logs/errors_*.log`.

> **The Windows signature only matches version 2243 of `server.dll`.** When a server update invalidates the signature, it must be regenerated.

## Test Focus

- Whether the restrictions of `sm_csm` in the safe area/combat area, with duplicate characters, and with cross-generation characters conform to the cvars.

## Notes

- Compilation requires `l4d2_survivor_set.inc`; running requires `l4d2_survivor_set_manager`.

## Translations

left4dead2/addons/sourcemod/translations/All_round_survivor_identity_select.phrases.txt

Supports Simplified Chinese (chi), Traditional Chinese (zho), English (en), and Japanese (jp), automatically selected by SourceMod according to the client's language.
