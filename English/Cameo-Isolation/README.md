# [L4D2] Cameo Isolation

> **Translator's note:** Because my English is very limited, this English pack was translated entirely by DeepSeek and may differ slightly from the original meaning. Please forgive any inaccuracies.

> Prevents L4D1 guardian (cameo) performance entities from taking effect on the survivor team, while preserving the guardian's own performance

Plugin file: `l4d2_cameo_isolation.smx`　Source: `l4d2_cameo_isolation.sp`　gamedata: `l4d2_cameo_isolation.txt`

## Supported Environments

- Game: Left 4 Dead 2 dedicated server (Windows / Linux)
- Version: **2243** verified (the Windows signature is based on the 2243 `server.dll`); Linux uses symbol names
- SourceMod: **1.11+** (1.12 recommended)
- MetaMod:Source: **1.11+**
- Extension: DHooks (usually included with SM 1.11+)
- Optional dependency: Left4DHooks (used to read the map's original generation; without it the plugin will not enable cameo isolation)

## Required Plugins

- DHooks
- SDKTools (bundled with SourceMod)
- Left4DHooks (recommended)

## Load Order

No hard prerequisites; it can be loaded independently.

## Installation

| Platform | Plugin | gamedata |
|---|---|---|
| Windows / Linux | `left4dead2/addons/sourcemod/plugins/l4d2_cameo_isolation.smx` | `left4dead2/addons/sourcemod/gamedata/l4d2_cameo_isolation.txt` |

## Console Variables

| cvar | Default | Description |
|---|---|---|
| `l4d2_cameo_enable` | `1` | Master switch (0: off \| 1: on) |
| `l4d2_cameo_debug` | `0` | Debug logging (0: off \| 1: on) |
| `l4d2_cameo_clean_unnamed_positions` | `1` | Remove unnamed `info_survivor_position` entities (0: off \| 1: on) |

> `l4d2_cameo_enable 0` also disables:
> the `GetPlayerByCharacter` filter during cameo spawn, position/teleport/`InputKill`/`InputRelease` interception, unnamed-position cleanup, and delayed guardian input replay.

Default cfg path (open-source package):

```text
left4dead2/cfg/sourcemod/l4d2_cameo_isolation.cfg
```

## What This Version Handles

1. **Cameo spawn isolation**
   - During `InputSpawnSurvivor`, `GetPlayerByCharacter` is made to see only team 4 guardians.
   - A guardian can still be created even when a survivor with the same character already exists.

2. **Position input replay**
   - Map inputs such as `!zoey` / `!louis` / `!francis` / `!bill` only hit the survivor found first.
   - The plugin blocks the survivor and replays the same `TeleportToSurvivorPosition` input to the same-character guardian.

3. **Release position replay**
   - Uses the engine's full `ReleaseFromSurvivorPosition` input.
   - The engine performs both `SetPlayerPositionEntity(NULL)` and `CancelCustomSequence()`, so the guardian does not keep the cameo pose after regaining movement.

4. **Guardian cleanup compensation**
   - Maps clear cameo guardians with `Kill` on round restart / team wipe.
   - If a same-character team 2 survivor is hit by `InputKill` first, the original one-shot cleanup stops on the survivor.
   - The plugin intercepts `CBaseEntity::InputKill` for team 2 and clears the same-character team 4 guardian in the same frame.

5. **Dynamic unnamed position cleanup**
   - Dynamically removes `info_survivor_position` entities without `targetname` / `SurvivorName`.
   - Covers map start, team-wipe restart, and positions created mid-game by `point_template` or other entities.
   - Preserves all named start, cameo, rescue, survival, and scavenge positions.
   - Fixes maps such as c6m1 where unnamed positions are scattered across the map and extra L4D1 survivors spawn in the wrong places.

### Test findings (2026-12-12)

- `c6m1_riverbank` removed **26** unnamed `info_survivor_position` entities.
- `c6m3_port` and `c2m1_highway` contain no such unnamed positions; the cleanup count is **0** and the normal plugin behavior is unchanged.
- After cleanup, Louis / Bill no longer appear in random parts of the map; extra L4D1 survivors spawn in the correct places.
- On Linux, the previous c6m1 issue where a guardian was not created when the survivor team already had the same character has not reproduced after this cleanup.
- **Direct causality is not confirmed:** the engine's `AddSurvivorBot` does not read `info_survivor_position`. The cleanup more likely fixes the guardian path indirectly by reducing extra survivors and changing character occupancy / spawn timing.
- To confirm direct causality, run these two comparisons:

```text
1. On the same c6m1 map:
   l4d2_cameo_clean_unnamed_positions 1
   l4d2_cameo_clean_unnamed_positions 0
   Test a team-wipe restart and a same-character occupation separately.

2. Test the same same-character scenario on c6m3_port (no unnamed positions):
   If the issue remains, unnamed positions are not the direct cause.
   If the issue disappears, map or spawn timing is also involved.
```

## Compilation (Optional)

```text
spcomp64.exe left4dead2/addons/sourcemod/scripting/l4d2_cameo_isolation.sp -i left4dead2/addons/sourcemod/scripting/include -o left4dead2/addons/sourcemod/plugins/l4d2_cameo_isolation.smx
```

Compilation dependencies: SourceMod standard includes, DHooks, SDKTools, Left4DHooks.

## Setting Up a Windows Test Environment

1. Use SteamCMD to download the L4D2 Dedicated Server (AppID `222860`).
2. Install the Windows build of MetaMod:Source.
3. Install the Windows build of SourceMod (1.11 / 1.12 recommended).
4. Confirm `dhooks` appears in `sm exts list`.
5. Merge the `left4dead2` folder from this plugin into the server root.
6. Install Left4DHooks and confirm it is running in `sm plugins list`.
7. Change the map or run `sm plugins reload l4d2_cameo_isolation`.
8. Check `left4dead2/addons/sourcemod/logs/errors_*.log`.

> The Windows signature only matches the 2243 version of `server.dll`. If a server update invalidates the signature, it must be regenerated.

## Key Test Points

- The L4D1 guardian's performance should not affect the survivor team, while the guardian's own performance is preserved.
- After releasing the position, the guardian should be able to move and the model animation should return to normal.
- When a team 2 survivor blocks the guardian cleanup, the same-character guardian should still be removed.
- Changing characters should not produce `Client index ... is invalid`.

## Notes

- Only affects L4D1 guardian (cameo) performance entities; normal survivors are unaffected.

## Video Demo

[Bilibili video demo](https://www.bilibili.com/video/BV1b1C2zgEZa/)
