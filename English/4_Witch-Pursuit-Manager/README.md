# l4d2_witch_pursuit_manager

> **Translator's note:** Because my English is very limited, this English pack was translated entirely by DeepSeek and may differ slightly from the original meaning. Please forgive any inaccuracies.

> **Hard dependency (4_ group)**: This plugin must be installed together with `4_Actions-Extension`, otherwise it will not work properly.
>
> Reason: this plugin hooks the NextBot `WitchAttack` / `WitchKillIncapVictim` behavior callbacks through the actions extension, and the actions extension is responsible for intercepting these behaviors under the correct ABI; without actions, the plugin logs a dependency error on load, `OnActionCreated` / `OnActionDestroyed` never fire, and the Witch's target cannot be taken over (the GetVictim patch is still attempted, but the full feature set is unavailable).



> Fixes the Witch's abnormal target behavior when multiple characters are present

Plugin file: `l4d2_witch_pursuit_manager.smx` Source: `l4d2_witch_pursuit_manager.sp` gamedata: `l4d2_witch_pursuit_manager.txt` Current version: **1.1.1**

## Supported Environment

- Game: Left 4 Dead 2 dedicated server (Windows / Linux)
- Version: **Windows 2243** verified (Windows signatures are based on 2243 `server.dll`); **Linux** uses symbol names (verified on the test server)
- SourceMod: **1.11+** (1.12 recommended; DHooks is required, usually bundled with SM 1.11+ — if `sm exts list` does not show dhooks, install it separately)
- MetaMod:Source: **1.11+**
- actions extension: **3.9.2 verified**; the 4.x interface changed considerably and needs separate testing

## Dependent Plugins

| Plugin | Purpose | Required |
|---|---|---|
| `actions` extension | Provides `OnActionCreated` / `OnActionDestroyed`; **3.9.2 verified**, the 4.x interface changed considerably and needs separate testing | **Required** |
| `left4dhooks` | Only `safezone` needs the `L4D2_OnGetScriptValueInt` forwarding; without it target fixing and handover logic still work, but the safe-zone feature does not | Optional |

## Load Order

Make sure the `actions` extension is loaded (this plugin checks `actionslib` and writes a `LogError` if it is missing); load `left4dhooks` only when the safe-zone feature is needed.

## Installation

| Platform | Plugin | gamedata |
|---|---|---|
| Windows / Linux | `left4dead2/addons/sourcemod/plugins/l4d2_witch_pursuit_manager.smx` | `left4dead2/addons/sourcemod/gamedata/l4d2_witch_pursuit_manager.txt` |

Config file path: `left4dead2/cfg/sourcemod/l4d2_witch_pursuit_manager.cfg`.

This open-source package uses the default `AutoExecConfig(true, "l4d2_witch_pursuit_manager")` path (not under an `All_round_cfg` subfolder); the cfg is generated automatically on first load if missing. If you use a custom pack path, follow the actual `AutoExecConfig` arguments in your source.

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

## v1.1.0 Changes and Optimizations

> This release keeps the original "follow the inheriting survivor" target semantics unchanged and focuses on handover return values, target validity, and state lifecycle.

### 1. Handover entry points validate engine return values

- `ReplaceWithBot` confirms the actual inheriting Bot from the return value; if it returns null or a non-survivor Bot, the plugin does not guess or retarget and only falls back to the userid lookup + snapshot difference when the return value is unavailable.
- `TakeOverBot` checks the bool return value: on failure it skips retargeting (so the Witch is not pointed at a player who failed to take over); it retargets only after success when the player is on the survivor team.
- `ChangeTeam` is declared as `void` (matching the engine); nested Bot joins and other non-survivor `ChangeTeam` calls do not touch handover snapshots.

### 2. DHook return types / callback signatures normalized

- `ReplaceWithBot`: `ReturnType_CBaseEntity`;
- `TakeOverBot`: `ReturnType_Bool`;
- `ChangeTeam`: `ReturnType_Void`;
- Pre callbacks for functions with return values now declare `hReturn`, avoiding the implicit mismatch where `hParams` actually received `hReturn`.

### 3. Target validity checks

- When a Kill action is created, the current `WitchAttack` handle is synced only if it points to an in-game client with matching index/serial; otherwise the handover alias is used as fallback;
- When multiple `WitchAttack` objects exist for the same Witch, the most recently created one wins;
- `ApplyAlias` adds a serial check to the "valid survivor Bot" guard, so a stale handle after index reuse is no longer treated as valid;
- `RetargetObjects` only allows retargeting to a survivor currently in game, preventing failed handovers / zombie Bot replacements from writing a spectator or infected target.

### 4. State isolation and lifecycle

- `ReplaceWithBot` / `ChangeTeam` snapshots are isolated per client so nested calls cannot overwrite an outer snapshot;
- `OnMapStart` clears tracked objects, aliases and snapshots to prevent cross-map retargeting; `OnClientDisconnect` clears per-client transient state;
- `OnPluginEnd` explicitly disables detours, frees `g_aObj`, and resets the patch flag;
- Disabling the master switch also clears leftover handover state.

### 5. Dependency check and configuration

- `OnAllPluginsLoaded` checks the actions extension via `LibraryExists("actionslib")`, with `GetFeatureStatus(...) == Unavailable` as a compatibility fallback; it only writes `LogError` with `GetExtensionFileStatus` diagnostics when the extension is truly missing;
- Fixed the early v1.1.0 build's false positive where `GetFeatureStatus(...) != Available` reported actions as missing even when it was loaded; if you used the early 17,456-byte smx, update to this release's smx;
- The open-source cfg uses the default path, and the debug output level is consistently 0/1.

## v1.1.1 Update: Head Lookat Sync (Visual Only)

- When a handover retargets `WitchAttack` / `WitchKillIncapVictim` `+0x34`, the plugin also syncs `Infected::m_clientLookatTarget` to the new target;
- It writes the EHANDLE via `FindSendPropInfo("Witch", "m_clientLookatTarget")` + `SetEntPropEnt`, affecting only the client-side `C_Infected::UpdateBody()` head/upper-body pose — AI, target selection and damage are unchanged;
- Fixes the problem where the logical target had already changed during the incapped-attack display (`ACT_TERROR_WITCH_KILL_DISPLAY`) while the head still looked at the old target;
- New debug log: `Head lookat sync: actor=... → ...`; if the netprop is unavailable it logs `Witch netprop m_clientLookatTarget not found (...), head lookat sync unavailable` once and degrades silently;
- Limitations: only the head/upper-body lookat is synced; `ACT_TERROR_WITCH_KILL_DISPLAY/LOOP` are `MOTION_CONTROLLED_XY`, so the full-body animation root orientation is still animation-driven; server-side `m_viewVector` / pose are not synced, so head hitboxes may briefly lag until the Kill action calls `AimHeadTowards`.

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
- **Player leaves the survivors**: Linux handles it through both `ReplaceWithBot` and `ChangeTeam`, while Windows handles it through the inlined `ChangeTeam`; `ReplaceWithBot` first confirms the inheriting Bot from its return value (no guessing on failure), and `ChangeTeam` falls back to a per-client snapshot difference;
- **Player takes over a bot**: only after `TakeOverBot` reports success and the player is on the survivor team does the plugin retarget the taken-over bot and bound candidates to the player; failure skips retargeting;
- **Incapped attack starts**: when `WitchKillIncapVictim` is created, it first directly synchronizes with the current `+0x34` handle of the same actor's `WitchAttack`; only when `WitchAttack` is unavailable or its target handle is stale does it fall back to the handover alias;
- **Target validity is decided by the plugin**: handles are checked for index, serial and team; old player handles go through the alias first; handles that already point to a valid survivor bot are not overwritten in reverse by the old alias.
- **Head lookat (visual only)**: on handover retargets and Kill action creation, sync `Infected::m_clientLookatTarget` to the current target; gameplay logic is unchanged.

---

## Debug Log Guide: What Looks Wrong but Is Normal

Set `l4d2_witch_pursuit_manager_debug` to `1` to enable `[WitchTarget]` logs. The patterns below appeared repeatedly in Windows 2243 and Linux testing and are all expected behavior, not target errors.

A `handle` in the logs is an engine `CBaseHandle`: the low 12 bits are the entity index (`handle & 0xFFF`) and the upper 20 bits are the serial number. For example:

- `0xF26002` → entity index `2` (inheriting Bot2);
- `0x16C001` → entity index `1` (player entity);
- `0x12A3004` → entity index `4` (Bot4);
- `0x71B4003` → entity index `3` (Bot3);
- `0x518B001` → entity index `1` (player entity).

### 1. On Linux, `Retarget` is followed by `Retarget missed`

```text
ReplaceWithBot: player=1 → inheriting bot=2 (snapshot 3)
Retarget: 1 → 2 (1 objects)
Retarget missed: 1 → 2 (no object holds the old entity)
ChangeTeam: player=1 team 2→1, inheriting bot=2
```

On Linux, `ReplaceWithBot` is not inlined, so both `ReplaceWithBot` and the outer `ChangeTeam` run the handover handling:

- the first attempt in `ReplaceWithBot` Post retargets successfully;
- the second attempt in `ChangeTeam` Post runs again; the object already points to Bot2, so no object holds old entity 1 any more and `Retarget missed` is printed.

This is **normal dual-entry behavior on Linux**. On Windows `ReplaceWithBot` is inlined into `ChangeTeam`, so normally only a single `Retarget` or `Retarget missed` line appears:

```text
Retarget: 1 → 4 (1 objects)
ChangeTeam: player=1 team 2→1, inheriting bot=4
```

### 2. New Bot / spectator / internal cleanup calls: `oldTeam=0`, `oldTeam=1`, `inheriting bot=0`, `ret=-1`

```text
ReplaceWithBot: player=2 oldTeam=0, not a survivor handover, skipped
ReplaceWithBot: player=1 oldTeam=1, not a survivor handover, skipped
ReplaceWithBot: player=2 did not create an inheriting bot (ret=-1)
ChangeTeam: player=2 team 2→1, inheriting bot=0
```

- `player=` prints any client entity, **including Bots**, not just human players;
- `oldTeam=0`: a newly created Bot joining via `ChangeTeam(0→2)` triggers `ReplaceWithBot` internally; this is not a survivor handover, so it is skipped;
- `oldTeam=1`: a player restoring from spectator (team 1) to survivor triggers `ReplaceWithBot` internally; skipped;
- `ret=-1`: when a Bot is taken over or removed, the engine's `ReplaceWithBot` returns `NULL` (Bots cannot be replaced by default), so the plugin does not guess a new Bot;
- `ChangeTeam ... team 2→1, inheriting bot=0`: `TakeOverBot` internally switches the taken-over Bot to spectator; this is a leave with no inheriting Bot, and the actual retarget is done by `TakeOverBot` Post.

These lines confirm that the "not a survivor handover / no Bot created" guards are working.

### 3. `TakeOverBot failed: ... skipping retarget`

```text
TakeOverBot: player=4 → candidate bots=[]
TakeOverBot failed: player=4, skipping retarget
```

The engine may call `TakeOverBot` during transitions or probing flows; when the player has no bound candidate Bot, or `AllowBotTakeover()` does not allow takeover, it returns `false`.

The plugin then **does not retarget the Witch to a player who failed to take over**. A real handover is usually completed later by `ChangeTeam` (`Retarget: 1 → 4`); if no takeover actually happens, the Witch target stays unchanged. A transitional failure with non-empty candidates follows the same skip path.

### 4. `Retarget missed`: no object held the old entity at that moment

```text
Retarget missed: 1 → 4 (no object holds the old entity)
Retarget missed: 4 → 2 (no object holds the old entity)
```

`RetargetObjects` only modifies `WitchAttack` / `WitchKillIncapVictim` objects that currently hold `oldEnt`. A miss usually means:

- the Witch target already moved elsewhere (e.g. it was retargeted `2 → 3` first, so handling `1 → 4` has nothing to change);
- a candidate Bot was never the current target (e.g. player2 takes over Bot4 while the Witch target is already player1);
- the second attempt from Linux's two entry points.

Only `Retarget: X → Y (N objects)` means the target actually changed; `Retarget missed` is diagnostic, not an error.

### 5. `Retarget` appears before `ChangeTeam` / `takeover succeeded`

```text
Retarget: 4 → 1 (1 objects)
TakeOverBot: player=1 takeover succeeded, retargeting 1 candidate bot(s)
```

The code runs `RetargetObjects` in Post first and then prints the handler summary, so this order is normal. The Bot `ChangeTeam` logs inside `TakeOverBot` also come before the outer `Retarget` / `takeover succeeded` lines.

### 6. `Incap target synced` handles should match the latest effective retarget

```text
Object registered: WitchKillIncapVictim actor=121 addr=...
Incap target synced: actor=121 handle=0x71B4003
```

- Player is downed and leaves, and a Bot inherits the slot: the synced target should be the **inheriting Bot**, e.g. `0xF26002` / `0xF27002` → Bot2, `0x12A3004` → Bot4;
- Player leaves and takes over another Bot: the Witch should still pursue the inheriting Bot in the original slot (e.g. Windows `0x71B4003` → Bot3), not the player's new Bot;
- Player takes over the Bot that is about to be attacked: the target becomes that player, e.g. `0x16C001` / `0x518B001` → entity 1.

Only if `Incap target synced` disagrees with the last effective `Retarget` should you investigate further; in the tested logs the handles always matched the preceding retarget.

### 7. Head lookat sync logs (v1.1.1)

```text
TakeOverBot: player=4 → candidate bots=[]
TakeOverBot failed: player=4, skipping retarget
Head lookat sync: actor=283 → 4
Retarget: 2 → 4 (1 objects)
ChangeTeam: player=2 team 2→1, inheriting bot=4
...
TakeOverBot: player=1 → candidate bots=[ 4]
ChangeTeam: player=4 team 2→1, inheriting bot=0
Head lookat sync: actor=283 → 1
Retarget: 4 → 1 (1 objects)
TakeOverBot: player=1 takeover succeeded, retargeting 1 candidate bot(s)
```

- `actor=283` is the Witch entity; the number after the arrow is the new client target;
- `Head lookat sync` appears before the `Retarget` summary because `RetargetObjects` syncs the lookat target inside the loop and prints the retarget count afterwards;
- Skipped `TakeOverBot failed` calls and `Retarget missed` lines (e.g. the later `3 → 2`) produce no `Head lookat sync` because no object actually moved;
- The absence of `Head lookat sync` after `Incap target synced` is also normal: the lookat target already equals that target, so the deduplicated write is skipped; the final `Incap target synced handle=0x518B001` (entity index 1) matches the earlier `Head lookat sync ... → 1` / `Retarget: 4 → 1`;
- If a successful retarget produces no `Head lookat sync`, or debug logging contains `Witch netprop m_clientLookatTarget not found`, please report it;
- This feature is visual only and does not change the target or damage; `Object unregistered` immediately after `Incap target synced` can occur when the Kill action ends or is interrupted right away (e.g. the new target is beyond 60 units and the stock `Done` runs), which is vanilla behavior.

### 8. When `Object unregistered` appears

`Object unregistered: WitchAttack ...` / `Object unregistered: WitchKillIncapVictim ...` appears only when the action object is really destroyed, for example:

- the Witch dies or disappears;
- the incapped attack action is interrupted (e.g. the incapped survivor is teleported far away and the Witch returns to normal pursuit).

Not every test snippet contains `Object unregistered`; that is normal. Only if the complete debug log never contains it should you check whether the actions extension fails to send `OnActionDestroyed`.

### 9. Absence of alias fallback logs is also normal

In routine scenarios `WitchAttack` exists and its target is valid, so `Incap target synced` succeeds directly and these lines do not appear:

```text
WitchAttack target handle is stale (0x...), falling back to the handover alias
Alias retarget: ...
```

They are the fallback path used when `WitchAttack` is missing or its target handle is stale, not an error. Only if these also fail and `Incap target synced` still points at the old entity should you investigate the alias table.

### 10. `actions extension not detected`

This `LogError` now appears only when the `actions` extension is truly missing or failed to load (the log includes `actions.ext status=...` and the error text). Install `actions.ext.2.l4d2.so` and `actions.games.txt` as described in "Dependent Plugins", then reload.

> The early v1.1.0 build (17,456-byte smx) produced a false positive by checking `GetFeatureStatus(..., "ActionsManager.Create") != Available`; this release checks `LibraryExists("actionslib")` first. If you still use the old smx, update it.

### 11. Verified scenarios (v1.1.1)

The following scenarios were verified on Windows 2243 and the Linux test server, with the final Witch target correct in every case:

- player → Bot (player leaves/idles, Bot inherits);
- Bot → player (player takes over a Bot);
- player is downed and the Witch is about to start the incapped attack while the player goes to spectator;
- during that window the player also takes over another survivor;
- two players hand over to each other at the same time, one of them taking over the Bot that is about to be attacked;
- a player disconnects/is kicked and another player takes over the Bot that is about to be attacked;
- object unregistration when the Witch dies/disappears or the incapped attack is interrupted.
- During two-player handovers / a player taking over the attacked Bot, logs show `Head lookat sync` matching the retarget target and the head turns toward the new inheritor.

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
4. **Confirm extensions**: `sm exts list` should contain `dhooks` and `actions` (`actions` is a hard dependency of this plugin; SM 1.11+ usually bundles DHooks — if not, install it separately).
5. **Place this plugin**: merge the `left4dead2` from this plugin's directory into the server root (overwriting directories of the same name).
6. **Place the dependencies**: install them as described in "Dependent Plugins" above (`actions` is required; `left4dhooks` is only needed for the safe-zone feature); confirm they are `running` with `sm plugins list` / `sm exts list`.
7. **Load/reload**: console `sm plugins load <plugin name>` (or change the map), then check the status with `sm plugins list`.
8. **Check the logs**: a gamedata load failure calls `SetFailState`; the error is in `left4dead2/addons/sourcemod/logs/errors_*.log`.

> **The Windows signatures match only the 2243 `server.dll`.** When a server update invalidates the signatures, they must be regenerated.

## Test Checklist

- With multiple characters, the Witch's target should be correct; test `switch_survivor` / `switch_infected` / `safezone`;
- player → Bot (idle/spectate/leave) and Bot → player (takeover);
- inside the incapped-attack window: target goes to spectator, takes over another survivor, two players hand over to each other, target disconnects/is kicked and another player takes over the attacked Bot;
- map change, plugin reload, disconnect/reconnect;
- with `l4d2_witch_pursuit_manager_debug 1`, compare against "Debug Log Guide" above and confirm `Incap target synced` matches the latest effective `Retarget`;
- check that `Head lookat sync` targets match the corresponding `Retarget` targets; if they do not appear, check whether debug logging reports `Witch netprop m_clientLookatTarget not found`;
- object unregistration can be observed when the Witch dies/disappears or the incapped attack is interrupted (e.g. teleporting the incapped survivor far away so the Witch resumes normal pursuit).

## Notes

- The `actions` extension is a hard dependency; without it the plugin logs a dependency error and the `WitchAttack` / `WitchKillIncapVictim` callbacks cannot take over.
- `left4dhooks` only affects the `safezone` script-value forwarding; without it target fixing and handover logic keep working, only the safe-zone feature is unavailable.
- The Windows signatures match only the 2243 `server.dll`; Linux uses symbol names.

## Witch Target Takeover Explanation

When the vanilla Witch pursues survivors, every frame it locates the player slot by character index to look up the entity target. This means that if multiple survivors with the same index are present, the Witch only pursues the first survivor it reaches in the function (the commonly mentioned trick that "disturbing the Witch with clones can pin the blame on someone else"). Valve did it this way because the vanilla 4-player setup does not need to consider duplicated characters: locating the Witch by index means it never loses its target whether a player changes team or quits the game — the simplest handling in the vanilla environment, but it also brings considerable trouble to multiplayer servers.

The game also provides a pursuit method that does not rely on the index, for example when special infected pursue other special infected (one could say this is the most primitive pursuit logic). The long open-sourced Witch target fixes also use this function, but behavior such as players changing team or leaving the server causes entity handles to become invalid, and the Witch then loses its target.

This plugin takes over the Witch's targeting entirely, and uses the actions extension to precisely hook the targeting function while players and bots hand over to each other, injecting before the Witch's next target update. This way the Witch can free itself completely from the character index, and can still precisely locate the inheriting survivor when a player changes team or leaves the server.

When the Witch's target is in a safe zone, vanilla loses the target; this plugin also clears the Witch's target at that moment, otherwise the Witch would keep its targeting state forever. Therefore this plugin also adds a "whether the Witch may pursue into safe zones" feature (dynamically modified via cvar), by modifying the game's built-in director `AllowWitchesInCheckpoints` parameter. If you have other "whether the Witch may pursue into safe zones" plugins installed, please uninstall them to avoid conflicts.

"Whether the target can be transferred to a survivor or a special infected" was discovered incidentally during reverse engineering, and this feature was added as well.

## Video Demo

[Bilibili video demo](https://www.bilibili.com/video/BV14QC2zTEsy/)
