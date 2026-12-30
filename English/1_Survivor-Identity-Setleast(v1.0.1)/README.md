# [L4D2] Organize the Survivor Characters on the Field

> **Translator's note:** Because my English is very limited, this English pack was translated entirely by DeepSeek and may differ slightly from the original meaning. Please forgive any inaccuracies.

> **Hard dependency (1_ group):** This plugin must be installed together with the other three plugins in the same group; otherwise it will not run, or it will report `Native not found`.  
> Reason: it needs `l4d2_survivor_set_manager` to provide the natives for the actual character index pool of the current map, such as `L4D2_SurvivorSet_GetEffective()`; `l4d2_survivor_identity_setleast` provides `L4D2_SetLeast_Run()` / `L4D2_SetLeast_IsAvailable()`, and the two are hard dependencies of each other; both `l4d2_survivor_identity_manager` and `All_round_survivor_identity_select` depend on these natives. Compilation also depends on `l4d2_survivor_set.inc` provided by the same group.



> Organize the survivor characters on the field so that duplicates occur as few times as possible.

Plugin file: `l4d2_survivor_identity_setleast.smx` Source: `l4d2_survivor_identity_setleast.sp` gamedata: `l4d2_survivor_identity_setleast.txt`

Plugin version: **1.0.1** (2026-12-29)

## What's New in v1.0.1

- Added a `modelIndex` bounds check in `SetCharacterInfo`.
- Calls `PrecacheModel` before `SetEntityModel` when the standard model is not precached yet.
- Character/model organization is unchanged: it still uses the standard survivor model table and the current index pool; custom models are outside this plugin's scope.

## Custom Models and Precaching

- This plugin only precaches and applies the **standard survivor models** (`g_sSurModels`); it does not manage or precache server-side custom models. No additional custom-model precache is required for this plugin itself.
- The v1.0.1 `PrecacheModel` fallback applies only to those standard models.
- When organizing characters (`sm_setleast` / `L4D2_SetLeast_Run`), it sets survivors to standard models and does not recognize custom models when counting duplicates; on custom-model servers this can replace custom appearances with standard models. If you need custom models preserved, do not use this plugin for organization or use a custom-model-aware setup.
- If custom models are supplied by other plugins, those plugins must precache them at map load and clients must have the model files; this may be the server's custom-model/character-selector plugin, and setleast itself does not precache custom models.

## Supported Environment

- Game: Left 4 Dead 2 dedicated server (Windows / Linux)
- Version: **2243** verified (Windows signatures are based on the 2243 `server.dll`); Linux uses symbol names
- SourceMod: **1.11+** (1.12 recommended; DHooks is required, and SM 1.11+ usually bundles it — if `sm exts list` does not show dhooks, please install it separately)
- MetaMod:Source: **1.11+**

## Dependent Plugins

| Plugin | Purpose | Required |
|---|---|---|
| `l4d2_survivor_set_manager` | Mutually dependent with the manager; this plugin provides `L4D2_SetLeast_Run` / `L4D2_SetLeast_IsAvailable` | Required |

## Load Order

Load the dependency first: `l4d2_survivor_set_manager`, then load this plugin.

## Installation

| Platform | Plugin | gamedata |
|---|---|---|
| Windows / Linux | `left4dead2/addons/sourcemod/plugins/l4d2_survivor_identity_setleast.smx` | `left4dead2/addons/sourcemod/gamedata/l4d2_survivor_identity_setleast.txt` |

## Console Variables

| cvar | Default value | Description |
|---|---|---|
| `l4d2_survivor_identity_setleast_l4d1_home` | `1` | Whether to let L4D1 characters take priority when organizing characters, when the character pool of an L4D1 map has been modified to L4D2? (0: No \| 1: Yes) Requires l4d2_survivor_set_manager. This option must be set carefully; it is recommended to check the cvar registration section of the source code! |
| `l4d2_survivor_identity_setleast_debug` | `0` | Debug log (0: off; 1: on) |

## Commands

| Command | Permission | Description |
|---|---|---|
| `sm_setleast` | ADMFLAG_ROOT | Re-set all survivor characters to those with the fewest duplicates |

## Compilation (Optional)

```
spcomp64.exe left4dead2/addons/sourcemod/scripting/l4d2_survivor_identity_setleast.sp -i left4dead2/addons/sourcemod/scripting/include -o left4dead2/addons/sourcemod/plugins/l4d2_survivor_identity_setleast.smx
```

Compilation dependency: `-i left4dead2/addons/sourcemod/scripting/include` (the package already contains the required .inc files).

## Windows Test Environment Setup

1. **Install a Windows dedicated server**: download the L4D2 Dedicated Server via SteamCMD (AppID `222860`), `app_update 222860 validate`.
2. **Install MetaMod:Source**: the Windows version of `mmsource-1.11.x`, extract it to `left4dead2/addons/metamod`, and configure `left4dead2/addons/metamod.vdf`.
3. **Install SourceMod**: the Windows version of SourceMod (**1.11 / 1.12** recommended), extract it to `left4dead2/addons/sourcemod`; after startup, confirm with `meta list` and `sm version` in the console.
4. **Confirm DHooks**: `sm exts list` should list `dhooks` (usually bundled with SM 1.11+; if not, install the DHooks extension separately).
5. **Place this plugin**: merge the `left4dead2` directory in this plugin's folder into the server root directory (overwriting directories with the same name).
6. **Place dependencies**: install according to "Dependent Plugins" above; confirm with `sm plugins list` that the dependency is `running`.
7. **Load/reload**: use `sm plugins load <plugin name>` in the console (or change the map), then check the status with `sm plugins list`.
8. **Check the logs**: if gamedata loading fails, `SetFailState` is triggered, and the error appears in `left4dead2/addons/sourcemod/logs/errors_*.log`.

> **The Windows signatures only match the 2243 version of `server.dll`.** When a server update invalidates the signatures, they must be regenerated.

## Testing Points

- After executing `sm_setleast`, all survivor characters should be organized so that duplicates are minimized.

## Notes

- This plugin and `l4d2_survivor_set_manager` are hard dependencies of each other; neither can be missing.

## Client Limitations and `l4d2_survivor_identity_setleast_l4d1_home`

- On the client, the map is still L4D1, which causes L4D1 characters whose indices become 4-7 not to be displayed in the client's Tab bar (because indices 4-7 were originally prepared for the DLC1 Guardian faction, and the Guardians are prevented from occupying the client's Tab display).
- On L4D1 maps, the client's arm models can only be those of L4D1 characters; only the server has changed how characters are read, and the client does not know about it. These are all client-side limitations that a server plugin cannot solve.
- At the same time, the scripts of some third-party maps use character indices as criteria. For example, Contra assigns skills to players with indices 0-3; if the server has changed how characters are read, the skills originally meant for L4D1 characters will be given to L4D2 characters.
- Therefore, the `l4d2_survivor_identity_setleast_l4d1_home` cvar must be set carefully: if you care more about the presentation experience and do not want L4D2 characters to take over the home field of L4D1 characters on L4D1 maps, you can set `l4d2_survivor_identity_setleast_l4d1_home` to `1` on official maps; in all other cases, setting it to `0` is not recommended.
