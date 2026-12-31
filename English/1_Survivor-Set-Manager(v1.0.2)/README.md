# [L4D2] Survivor Set Manager

> **Translator's note:** Because my English is very limited, this English pack was translated entirely by DeepSeek and may differ slightly from the original meaning. Please forgive any inaccuracies.

> **Hard dependency (group 1_)**: This plugin must be installed together with the other three plugins in the same group, otherwise it will not run or will report `Native not found`.  
> Reason: it needs the natives that `l4d2_survivor_set_manager` provides, such as `L4D2_SurvivorSet_GetEffective()`, for the character index pool that the current map actually uses; `l4d2_survivor_identity_setleast` provides `L4D2_SetLeast_Run()` / `L4D2_SetLeast_IsAvailable()`, and the two are hard dependencies of each other; `l4d2_survivor_identity_manager` and `All_round_survivor_identity_select` both depend on these natives. Compiling also depends on the `l4d2_survivor_set.inc` provided by the same group.

   To prevent characters with indices 4-7 from still being present on the field when Identity_of_l4d2_in_l4d1_map is set to 0, this plugin requires that when Identity_of_l4d2_in_l4d1_map is set to 0, the matching character cleanup is triggered automatically.


> Manages the engine's character index pool (L4D1/L4D2) (supports fully dynamic switching, cvar changes take effect immediately, no need to reload the map), and provides a query interface for other plugins

Plugin file: `l4d2_survivor_set_manager.smx` Source: `l4d2_survivor_set_manager.sp` gamedata: `l4d2_survivor_set_manager.txt`

Plugin version: **1.0.2** (2026-12-29)

## Supported Environment

- Game: Left 4 Dead 2 dedicated server (Windows / Linux)
- Version: **2243** verified (Windows signature is based on 2243 `server.dll`); Linux uses symbol names
- SourceMod: **1.11+** (1.12 recommended; DHooks is required, SM 1.11+ usually ships it, if `sm exts list` does not show dhooks please install it separately)
- MetaMod:Source: **1.11+**

## Dependency Plugins

| Plugin | Purpose | Required |
|---|---|---|
| `l4d2_survivor_identity_setleast` | Provides `L4D2_SetLeast_Run` / `L4D2_SetLeast_IsAvailable` | Required |

## Load Order

This plugin and `l4d2_survivor_identity_setleast` are **hard dependencies of each other and must be installed together**. The two only call each other during the `OnConfigsExecuted` stage, so SourceMod loading them by filename usually works fine; if one of them reports "Native not found", simply run `sm plugins reload` once for each of the two plugins.

## Installation

| Platform | Plugin | gamedata |
|---|---|---|
| Windows / Linux | `left4dead2/addons/sourcemod/plugins/l4d2_survivor_set_manager.smx` | `left4dead2/addons/sourcemod/gamedata/l4d2_survivor_set_manager.txt` |

## Console Variables

| cvar | Default | Description |
|---|---|---|
| `Identity_of_l4d2_in_l4d1_map` | `0` | Whether to enable the L4D2 character set on L4D1 maps (survivor_set = 2) (0: No \| 1: Yes) |
| `l4d2_survivor_set_manager_debug` | `0` | Debug logging (0: Off \| 1: On) |

## Compiling (Optional)

```
spcomp64.exe left4dead2/addons/sourcemod/scripting/l4d2_survivor_set_manager.sp -i left4dead2/addons/sourcemod/scripting/include -o left4dead2/addons/sourcemod/plugins/l4d2_survivor_set_manager.smx
```

Compile dependency: `-i left4dead2/addons/sourcemod/scripting/include` (the required .inc files are already included in the package).

## Setting Up a Windows Test Environment

1. **Install the Windows dedicated server**: download the L4D2 Dedicated Server via SteamCMD (AppID `222860`), `app_update 222860 validate`.
2. **Install MetaMod:Source**: Windows version `mmsource-1.11.x`, extract to `left4dead2/addons/metamod`, and configure `left4dead2/addons/metamod.vdf`.
3. **Install SourceMod**: Windows version of SourceMod (**1.11 / 1.12** recommended), extract to `left4dead2/addons/sourcemod`; after starting, confirm with the console commands `meta list` and `sm version`.
4. **Confirm DHooks**: `sm exts list` should include `dhooks` (SM 1.11+ usually ships it; if not, please install the DHooks extension separately).
5. **Place this plugin**: merge the `left4dead2` folder in this plugin's directory into the server root directory (overwriting directories with the same names).
6. **Place dependencies**: install according to "Dependency Plugins" above; confirm with `sm plugins list` that the dependency is `running`.
7. **Load/reload**: in the console, `sm plugins load <plugin name>` (or change the map), then check the status with `sm plugins list`.
8. **Check the logs**: a gamedata load failure will cause `SetFailState`, and the error will be in `left4dead2/addons/sourcemod/logs/errors_*.log`.

> **The Windows signature only matches the 2243 version of `server.dll`.** If a server update causes the signature to fail, it needs to be regenerated.

## Testing Highlights

- After switching `Identity_of_l4d2_in_l4d1_map`, the character pool and cleanup behavior should change immediately; `sm_setleast` remains available.

## Bug Fixes

### v1.0.2 — Cross-map precache consistency, calling convention, optional setleast natives (2026-12-29)

- Corrected the detour calling convention for the static engine functions `CTerrorGameRules::GetSurvivorSet` / `FastGetSurvivorSet` from `CallConv_THISCALL` to `CallConv_CDECL`.
- `OnMapEnd` now clears `g_bMapReady`, so the next map's pre-`OnMapStart` precache no longer inherits the previous map's forced `2`. Before the map is ready, the hooks pass through the native value / read the current mission; once `OnMapStart` runs, the v1.0.1 cached hot path is used again.
- `L4D2_SetLeast_Run` / `L4D2_SetLeast_IsAvailable` are marked optional and checked with `GetFeatureStatus`; `l4d2_survivor_set_manager` is registered as a plugin library and late loading is handled.
- Compatibility: no cvar, config, native or forward behavior changes; the v1.0.1 chainsaw performance fix remains intact (the hot path still performs no SDKCall).

### v1.0.1 — Chainsaw continuous-attack stutter

- **Symptom:** Holding the Chainsaw's primary attack for about 2 seconds causes server CPU usage to spike; releasing the attack restores it. It happens even without Infected or an attack target, and is independent of the Chainsaw attack interval.
- **Cause:** The engine retries the `ChainsawUsed` speech line every frame from 2 seconds after `CChainsaw` enters ACTIVE. The resulting response-criteria collection (`CTerrorPlayer::ModifyOrAppendCriteria`) calls `FastGetSurvivorSet` repeatedly. In v1.0.0, the `FastGetSurvivorSet` hook ran `ReadMissionSet()` (two SDKCalls) on every call, causing the spike. In a vprof sample: 56,003 calls, ~13.6 s of self time in 83 s.
- **Fix:** Cache the map mission's original `survivor_set` value and the effective index pool. The caches are invalidated on map changes and when `Identity_of_l4d2_in_l4d1_map` changes; the hot hook path reads cached values only.
- **Functionality:** This is a performance-only change. Public natives/forwards, cvars, config paths, character-pool behavior, and the identity/selection features are unchanged; clients do not need to update. In theory, functionality is identical before and after the update.

## Notes

- Mutually hard-dependent with `l4d2_survivor_identity_setleast`; changing the cvar automatically triggers one round of character cleanup.

## Video Demo

[Bilibili video demo](https://www.bilibili.com/video/BV1dSC1zmECq/)
