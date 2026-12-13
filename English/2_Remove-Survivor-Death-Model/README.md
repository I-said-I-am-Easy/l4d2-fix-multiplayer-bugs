# l4d2_RemoveSurvivorDeathModel

> **Translator's note:** Because my English is very limited, this English pack was translated entirely by DeepSeek and may differ slightly from the original meaning. Please forgive any inaccuracies.

> **Hard dependency (group 2_)**: This plugin must be installed together with `2_Defibrillator-Fix`, otherwise it will not run.  
> Reason: `l4d2_RemoveSurvivorDeathModel` depends on the `L4D2_OnSurvivorDeathModelCreated` forward provided by `l4d2_defibrillator_fix` to obtain corpse ownership information; without that prerequisite, this plugin will not work properly.



> Remove the survivor death models of defibrillator-revived survivors

Plugin file: `l4d2_RemoveSurvivorDeathModel.smx`　Source: `l4d2_RemoveSurvivorDeathModel.sp`　gamedata: `l4d2_RemoveSurvivorDeathModel.txt`

## Supported environment

- Game: Left 4 Dead 2 dedicated server (Windows / Linux)
- Version: **2243** verified (the Windows signature is based on the 2243 `server.dll`); Linux uses symbol names
- SourceMod: **1.11+** (1.12 recommended; DHooks is required, and SM 1.11+ usually ships with it — if `sm exts list` does not show dhooks, install it separately)
- MetaMod:Source: **1.11+**

## Dependent plugins

| Plugin | Purpose | Required |
|---|---|---|
| `l4d2_defibrillator_fix` | `L4D2_OnSurvivorDeathModelCreated` forward | Required |

## Load order and hard dependency

This plugin **hard-depends** on `l4d2_defibrillator_fix`:
- If `l4d2_defibrillator_fix` is not loaded, this plugin refuses to load;
- Make sure `l4d2_defibrillator_fix` is in the `running` state first, then load this plugin.

## Installation

| Platform | Plugin | gamedata |
|---|---|---|
| Windows / Linux | `left4dead2/addons/sourcemod/plugins/l4d2_RemoveSurvivorDeathModel.smx` | `left4dead2/addons/sourcemod/gamedata/l4d2_RemoveSurvivorDeathModel.txt` |

## Console variables

| cvar | Default value | Description |
|---|---|---|
| `l4d2_remove_survivor_deathmodel_unowned` | `1` | Whether to automatically delete corpses that have no index (0: No \| 1: Yes) |

## Compiling (optional)

```
spcomp64.exe left4dead2/addons/sourcemod/scripting/l4d2_RemoveSurvivorDeathModel.sp -i left4dead2/addons/sourcemod/scripting/include -o left4dead2/addons/sourcemod/plugins/l4d2_RemoveSurvivorDeathModel.smx
```

Compilation dependencies: the standard includes (sourcemod / dhooks) plus `l4d2_defibrillator_fix.inc` (provided with the open-source package).

## Setting up a Windows test environment

1. **Install a Windows server**: Download the L4D2 Dedicated Server via SteamCMD (AppID `222860`), then `app_update 222860 validate`.
2. **Install MetaMod:Source**: The Windows version of `mmsource-1.11.x`; extract it to `left4dead2/addons/metamod` and configure `left4dead2/addons/metamod.vdf`.
3. **Install SourceMod**: The Windows version of SourceMod (**1.11 / 1.12** recommended); extract it to `left4dead2/addons/sourcemod`; after startup, verify with the console commands `meta list` and `sm version`.
4. **Confirm DHooks**: `sm exts list` should show `dhooks` (SM 1.11+ usually ships with it; if it does not, install the DHooks extension separately).
5. **Place this plugin**: Merge the `left4dead2` folder from this plugin's directory into the server root directory (overwrite directories with the same name).
6. **Place the dependency**: Install it as described in "Dependent plugins" above; use `sm plugins list` to confirm the dependency is `running`.
7. **Load/reload**: Run `sm plugins load <plugin name>` in the console (or change the map), then check the status with `sm plugins list`.
8. **Check the logs**: A gamedata load failure triggers `SetFailState`; the error is written to `left4dead2/addons/sourcemod/logs/errors_*.log`.

> **The Windows signature only matches the 2243 version of `server.dll`.** If a server update makes the signature invalid, it needs to be regenerated.

## Test points

- After a defibrillator revival, the corresponding death model should be deleted; unowned corpses are cleaned up according to the cvar.

## Notes

- It must be installed together with `l4d2_defibrillator_fix`, otherwise the death model creation event will not be received.
