# l4d2_witch_pursuit_manager

> **Translator's note:** Because my English is very limited, this English pack was translated entirely by DeepSeek and may differ slightly from the original meaning. Please forgive any inaccuracies.

> **Hard dependency (4_ group)**: This plugin must be installed together with `4_Actions-Extension`, otherwise it will not run.  
> Reason: this plugin hooks the NextBot `WitchAttack` / `WitchKillIncapVictim` behavior callbacks through the actions extension, and the actions extension is responsible for intercepting these behaviors under the correct ABI; without actions, the plugin refuses to load or cannot take over the Witch's target.



> Fixes the Witch's abnormal target behavior when multiple characters are present

Plugin file: `l4d2_witch_pursuit_manager.smx`　Source: `l4d2_witch_pursuit_manager.sp`　gamedata: `l4d2_witch_pursuit_manager.txt`

## Supported Environment

- Game: Left 4 Dead 2 dedicated server (Windows / Linux)
- Version: **2243** verified (Windows signatures are based on 2243 `server.dll`); Linux uses symbol names
- SourceMod: **1.11+** (1.12 recommended; DHooks is required, usually bundled with SM 1.11+ — if `sm exts list` does not show dhooks, install it separately)
- MetaMod:Source: **1.11+**

## Dependent Plugins

| Plugin | Purpose | Required |
|---|---|---|
| `left4dhooks` | `L4D2_OnGetScriptValueInt` forwarding; without it the script-value entry point does not fire | Required |
| `actions` extension | Provides `OnActionCreated` / `OnActionDestroyed`; **3.9.2 verified**, the 4.x interface changed considerably and needs separate testing | Required |

## Load Order

Load the dependency first: `left4dhooks`, then load this plugin.

## Installation

| Platform | Plugin | gamedata |
|---|---|---|
| Windows / Linux | `left4dead2/addons/sourcemod/plugins/l4d2_witch_pursuit_manager.smx` | `left4dead2/addons/sourcemod/gamedata/l4d2_witch_pursuit_manager.txt` |

## Console Variables

| cvar | Default | Description |
|---|---|---|
| `l4d2_witch_pursuit_manager_enable` | `1` | Master switch for the plugin (0: off \| 1: on) |
| `l4d2_witch_pursuit_manager_debug` | `0` | Debug output (0: off \| 1: on) |
| `l4d2_witch_pursuit_manager_safezone` | `0` | Allow the Witch to enter safe zones to pursue (0: no \| 1: yes) |
| `l4d2_witch_pursuit_manager_switch_survivor` | `1` | Whether the Witch may transfer its target to another survivor (0: no \| 1: yes) |
| `l4d2_witch_pursuit_manager_switch_infected` | `0` | Whether the Witch may transfer its target to an infected (0: no \| 1: yes) |

> `l4d2_witch_pursuit_manager_enable 0` now disables all of the following:
> the GetVictim patch, WitchAttack / WitchKillIncapVictim object writes, script-value overrides, and handover/target-switch callbacks.
> Changing it from 1 to 0 at runtime restores the GetVictim patch; character fields already written into existing WitchAction objects are not rolled back automatically and will follow the new switch state when the next object is created.

## Compilation (Optional)

```
spcomp64.exe left4dead2/addons/sourcemod/scripting/l4d2_witch_pursuit_manager.sp -i left4dead2/addons/sourcemod/scripting/include -o left4dead2/addons/sourcemod/plugins/l4d2_witch_pursuit_manager.smx
```

Compile dependencies: standard includes (sourcemod / sdktools / actions / dhooks).

## Windows Signature and gamedata Pitfall Notes

The pitfalls this plugin hit on Windows were mostly not business logic, but **signature/inlining/struct field** problems. They are recorded below for future maintenance.

### 1. `DD::` function entries must go in `Functions`, not in `Signatures`

In the gamedata:

```text
"Functions"
{
    "DD::CTerrorPlayer::ChangeTeam"
    {
        "signature" "CTerrorPlayer::ChangeTeam"
        ...
    }
}
```

and:

```text
"Signatures"
{
    "CTerrorPlayer::ChangeTeam"
    {
        "library" "server"
        "windows" "..."
    }
}
```

are two different sections.

- When `DHookCreateFromConf` / `DynamicDetour.FromConf` uses a `DD::...` entry, that entry must be in `Functions`;
- Putting a `DD::...` entry into `Signatures` by mistake produces `Failed to find address` or `detour failure`;
- This plugin ultimately does **not use** `GoAwayFromKeyboard` as a criterion; the related signature has been removed.

### 2. On Windows, `ReplaceWithBot` was inlined into `CTerrorPlayer::ChangeTeam`

On Linux, `CTerrorPlayer::ChangeTeam` is a large block of logic that calls `ReplaceWithBot` directly;  
the Windows compiler copied the code of `ReplaceWithBot` into `CTerrorPlayer::ChangeTeam`, so:

- Hooking only `ReplaceWithBot` means it is **not triggered** when a player joins the spectators directly;
- The derived `CTerrorPlayer::ChangeTeam` must be hooked instead;
- This plugin uses:

```text
Windows 2243: 55 8B EC 81 EC A4 03 00 00
```

and in Pre/Post does the following:

```text
Pre  : record the old team + a snapshot of survivor bots
Post : when a survivor leaves the team, use the snapshot difference to find the newly inheriting bot, then retarget the Witch's target
```

### 3. The conditional jump direction in `WitchAttack::GetVictim` is reversed between Linux and Windows

Linux:

```asm
cmp eax, 8
jz  handle_path
```

Windows:

```asm
cmp eax, 8
jnz character_path
```

Therefore:

- Linux: `jz` → `jmp`;
- Windows: `jnz` must be changed to `EB 00` (jump to the next instruction),  
  and it is not enough to change only `0x75` to `0xEB`, otherwise it jumps to the character-index branch with the original displacement.

### 4. `+0x38` is not the "character field" for every Witch action

- `WitchAttack`: `+0x38` is the victim character; writing `8` can force it to go through the `+0x34` entity handle;
- `WitchKillIncapVictim`: `+0x38` is an embedded `CountdownTimer` object,  
  and writing `8` makes the engine treat it as a pointer and call it, crashing at `server.dll + 0x420d19` during the incapped attack.

Therefore the plugin writes `8` only to `WitchAttack`'s `+0x38`, and never touches `WitchKillIncapVictim`'s `+0x38`.

### 5. The incapped attack action is repeatedly destroyed/recreated

`WitchKillIncapVictim` may be created and destroyed multiple times within a short period.  
Therefore the handover aliases:

- **must not be consumed one-shot**;
- must be reusable within the current map;
- must map old player handles to the inheriting bot with priority;
- must not overwrite a handle that already points to a valid survivor bot back into a player via a reverse alias.

### 6. Every Windows signature should be verified for uniqueness in the target version's `server.dll`

After generating or modifying a signature, at minimum confirm:

```text
The signature matches exactly 1 location in server.dll
```

Otherwise, after a server update or on a different build it may match the wrong function, manifesting as "detour succeeds but the feature does not take effect".

---

## Final Handover Strategy

- **Standing pursuit**: `WitchAttack::GetVictim` is forced to go through the `+0x34` entity handle;
- **Player leaves the survivors**: the derived `CTerrorPlayer::ChangeTeam` Post uses the snapshot to find the inheriting bot and retargets the Witch's target;
- **Player takes over a bot**: `TakeOverBot` Post retargets the taken-over bot to the player;
- **Incapped attack starts**: when `WitchKillIncapVictim` is created, it first directly synchronizes with the current `+0x34` handle of the same actor's `WitchAttack`;
  only when `WitchAttack` does not exist does it fall back to the handover alias;
- **Target validity is decided by the plugin**: old player handles go through the alias first; handles that already point to a valid survivor bot are not overwritten in reverse by the old alias.

---

## Special Thanks

**Thanks to XiaoLinRM for providing the key signatures and reverse-engineering support for Windows 2243:**

- the Windows signature for `CTerrorPlayer::ChangeTeam`;
- locating the Windows-inlined `ReplaceWithBot`;
- confirming the structural differences of `WitchAttack` / `WitchKillIncapVictim` on Windows.

Without these Windows-side locators, this plugin could not have been brought from a Linux-working state to a Windows-working state.

---

## Setting Up a Windows Test Environment

1. **Install the Windows server**: use SteamCMD to download the L4D2 Dedicated Server (AppID `222860`), `app_update 222860 validate`.
2. **Install MetaMod:Source**: Windows build `mmsource-1.11.x`, extract to `left4dead2/addons/metamod`, and configure `left4dead2/addons/metamod.vdf`.
3. **Install SourceMod**: Windows SourceMod ( **1.11 / 1.12** recommended), extract to `left4dead2/addons/sourcemod`; after startup, confirm in the console with `meta list` and `sm version`.
4. **Confirm DHooks**: `sm exts list` should contain `dhooks` (SM 1.11+ usually bundles it; if not, install the DHooks extension separately).
5. **Place this plugin**: merge the `left4dead2` from this plugin's directory into the server root (overwriting directories of the same name).
6. **Place the dependencies**: install them as described in "Dependent Plugins" above; confirm the dependencies are `running` with `sm plugins list`.
7. **Load/reload**: console `sm plugins load <plugin name>` (or change the map), then check the status with `sm plugins list`.
8. **Check the logs**: a gamedata load failure calls `SetFailState`; the error is in `left4dead2/addons/sourcemod/logs/errors_*.log`.

> **The Windows signatures match only the 2243 `server.dll`.** When a server update invalidates the signatures, they must be regenerated.

## Test Checklist

- With multiple characters, the Witch's target should be correct; test `switch_survivor` / `switch_infected` / `safezone`.

## Notes

- Depends on left4dhooks' script-value forwarding; without it the plugin still loads, but the target fix does not take effect.

## Witch Target Takeover Explanation

When the vanilla Witch pursues survivors, every frame it locates the player slot by character index to look up the entity target. This means that if multiple survivors with the same index are present, the Witch only pursues the first survivor it reaches in the function (the commonly mentioned trick that "disturbing the Witch with clones can pin the blame on someone else"). Valve did it this way because the vanilla 4-player setup does not need to consider duplicated characters: locating the Witch by index means it never loses its target whether a player changes team or quits the game — the simplest handling in the vanilla environment, but it also brings considerable trouble to multiplayer servers.

The game also provides a pursuit method that does not rely on the index, for example when special infected pursue other special infected (one could say this is the most primitive pursuit logic). The long open-sourced Witch target fixes also use this function, but behavior such as players changing team or leaving the server causes entity handles to become invalid, and the Witch then loses its target.

This plugin takes over the Witch's targeting entirely, and uses the actions extension to precisely hook the targeting function while players and bots hand over to each other, injecting before the Witch's next target update. This way the Witch can free itself completely from the character index, and can still precisely locate the inheriting survivor when a player changes team or leaves the server.

When the Witch's target is in a safe zone, vanilla loses the target; this plugin also clears the Witch's target at that moment, otherwise the Witch would keep its targeting state forever. Therefore this plugin also adds a "whether the Witch may pursue into safe zones" feature (dynamically modified via cvar), by modifying the game's built-in director `AllowWitchesInCheckpoints` parameter. If you have other "whether the Witch may pursue into safe zones" plugins installed, please uninstall them to avoid conflicts.

"Whether the target can be transferred to a survivor or a special infected" was discovered incidentally during reverse engineering, and this feature was added as well.

## Video Demo

[Bilibili video demo](https://www.bilibili.com/video/BV14QC2zTEsy/)
