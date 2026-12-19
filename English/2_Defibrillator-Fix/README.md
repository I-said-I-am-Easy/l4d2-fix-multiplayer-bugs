# [L4D2] Defibrillator Fix

> **Translator's note:** Because my English is very limited, this English pack was translated entirely by DeepSeek and may differ slightly from the original meaning. Please forgive any inaccuracies.

> **Hard dependency (2_ group)**: this plugin must be installed together with `2_Remove-Survivor-Death-Model`; this plugin provides the `L4D2_OnSurvivorDeathModelCreated` forward for it. If this plugin is missing, it will refuse to load or will be unable to obtain corpse ownership.  
> Reason: `l4d2_RemoveSurvivorDeathModel` relies on this plugin's `L4D2_OnSurvivorDeathModelCreated` forward to obtain corpse ownership information; the two must be installed at the same time.



> Fixes the issue where the defibrillator revives the wrong survivor by character index.

Plugin file: `l4d2_defibrillator_fix.smx` Source: `l4d2_defibrillator_fix.sp` gamedata: `l4d2_defibrillator_fix.txt`

## Supported Environment

- Game: Left 4 Dead 2 dedicated server (Windows / Linux)
- Version: **2243** verified (the Windows signatures are based on the 2243 `server.dll`); Linux uses symbol names
- SourceMod: **1.11+** (1.12 recommended; DHooks is required, SM 1.11+ normally ships it, if `sm exts list` does not contain dhooks please install it separately)
- MetaMod:Source: **1.11+**

## Dependent Plugins

No hard dependencies.

## Load Order

No prerequisites; it can be loaded independently.

## Installation

| Platform | Plugin | gamedata |
|---|---|---|
| Windows / Linux | `left4dead2/addons/sourcemod/plugins/l4d2_defibrillator_fix.smx` | `left4dead2/addons/sourcemod/gamedata/l4d2_defibrillator_fix.txt` |

## Console Variables

(None — no cvars)

## Compilation (Optional)

```
spcomp64.exe left4dead2/addons/sourcemod/scripting/l4d2_defibrillator_fix.sp -i left4dead2/addons/sourcemod/scripting/include -o left4dead2/addons/sourcemod/plugins/l4d2_defibrillator_fix.smx
```

Compilation dependencies: the standard includes (sourcemod / dhooks).

## Setting Up a Windows Test Environment

1. **Install a Windows server**: download the L4D2 Dedicated Server with SteamCMD (AppID `222860`), `app_update 222860 validate`.
2. **Install MetaMod:Source**: the Windows build of `mmsource-1.11.x`, extract it to `left4dead2/addons/metamod`, and configure `left4dead2/addons/metamod.vdf`.
3. **Install SourceMod**: the Windows build of SourceMod (recommend **1.11 / 1.12**), extract it to `left4dead2/addons/sourcemod`; after starting, confirm with `meta list` and `sm version` in the console.
4. **Confirm DHooks**: `sm exts list` should contain `dhooks` (SM 1.11+ normally ships it; if it is not there, install the DHooks extension separately).
5. **Place this plugin**: merge the `left4dead2` directory in this plugin's package into the server root (overwriting directories of the same name).
6. **Place the dependencies**: install them according to "Dependent Plugins" above; confirm with `sm plugins list` that the dependencies are `running`.
7. **Load/reload**: in the console, `sm plugins load <plugin name>` (or change the map), then check the status with `sm plugins list`.
8. **Check the logs**: a gamedata load failure calls `SetFailState`, and the error appears in `left4dead2/addons/sourcemod/logs/errors_*.log`.

> **The Windows signatures only match the 2243 build of `server.dll`.** They must be regenerated when a server update invalidates them.

## Test Focus

- When reviving with the defibrillator, the "character corresponding to the corpse" should be revived, rather than being mismatched according to the index.

## Notes

- It does not register any cvars itself; it provides the `L4D2_OnSurvivorDeathModelCreated` forward to the outside and is a prerequisite for `l4d2_RemoveSurvivorDeathModel`.

## Video Demo

[Bilibili video demo](https://www.bilibili.com/video/BV15RC1zLEK7/)
