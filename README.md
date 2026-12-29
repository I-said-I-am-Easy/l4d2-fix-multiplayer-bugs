# Left 4 Dead 2 Multiplayer Bug Fixes

A collection of SourceMod plugins for Left 4 Dead 2 servers that fixes bugs which appear when multiple survivors share the same character or when more than four survivors are active.

Languages: [English](English/) | [简体中文](简体中文版/)

## Recent Bug Fixes

### v1.0.2 — 2026-12-29 multi-plugin update (PR #2–#6)

This update integrates six plugin fixes contributed via PRs #2–#6 (`fantasylidong` / `morzlee`) and has passed in-game testing. The previous versions are preserved under `English/Old-Versions/` and `简体中文版/旧版本/`; both archived and updated plugin directories carry their version numbers at the outer level.

- `l4d2_survivor_set_manager` **1.0.1 → 1.0.2**: static detour calling convention corrected to `CallConv_CDECL`; `OnMapEnd` now clears the map-ready flag so the next map's pre-`OnMapStart` precache does not inherit the previous map's forced `2`; setleast natives are optional and the manager registers its plugin library. The v1.0.1 chainsaw performance fix remains intact.
- `l4d2_restart_equipment_manager` **1.0.0 → 1.0.1**: `OnMapEnd` clears cached raw `KeyValues*` references and transition state, safe live-cvar disable, and survivor model validation that rejects empty/infected models (`models/infected/...`).
- `l4d2_survivor_identity_setleast` **1.0.0 → 1.0.1**: `modelIndex` bounds validation and runtime precache before `SetEntityModel`.
- `l4d2_survivor_identity_manager` **1.1.1 → 1.1.2**: repairs empty/infected fallback models after takeover/spawn; clears the Linux direct-join pending flag on the next frame.
- `All_round_survivor_identity_select` **1.0.0 → 1.0.1**: safe standard-model path parsing, `modelIndex` bounds checks, runtime precache, and map-ready guards.
- `l4d_forcefinalestart_fix` **1.0-2026/10/24 → 1.0.1-2026/12/29**: clears cached `CNavArea*` pointers on map change and guards the deferred restore with a map generation. The intentional multi-`trigger_finale` disable guard is unchanged.

Full details: [English update notes](English/README_Update_2026-12-29.md) · [简体中文更新说明](简体中文版/README_更新_2026-12-29.md)

### v1.0.1 — Chainsaw continuous-attack stutter (`l4d2_survivor_set_manager`)

**Symptom:** Holding the Chainsaw's primary attack for about 2 seconds raises server CPU usage sharply; releasing the attack restores it. It happens even with no Infected or attack target, and does not depend on the Chainsaw attack interval.

**Cause:** The game's `CChainsaw` retries the `ChainsawUsed` speech line every frame from 2 seconds after entering the ACTIVE state. Each attempt collects response criteria through `CTerrorPlayer::ModifyOrAppendCriteria`, which repeatedly calls `CTerrorGameRules::FastGetSurvivorSet`. In v1.0.0, the `l4d2_survivor_set_manager` hook called `ReadMissionSet()` on every invocation, and each call performed SDKCall reads of `GetMissionInfo` / `KeyValues::GetInt`. This repeated mission reading caused the CPU spike (`vprof`: 56,003 calls, ~13.6 s of self time in an 83 s sample).

**Fix:** Cache the map mission's original `survivor_set` value and the effective index pool. The caches are invalidated on map changes (`OnMapEnd` / `OnMapStart` / `OnConfigsExecuted`) and when `Identity_of_l4d2_in_l4d1_map` changes. The `FastGetSurvivorSet` hot path now reads cached values only, with no SDKCall or mission read.

**Compatibility:** This is a performance-only fix. Public natives/forwards, cvars, config paths, index-pool rules, and the survivor identity/selection features are unchanged; clients do not need to update. In theory, existing functionality behaves exactly the same after the update. The only theoretical difference is that a mid-map change to the mission's `survivor_set` value would not be picked up until the next map or plugin reload, which does not occur in normal play.

## Plugins

| Plugin | Description |
|---|---|
| [1_Survivor-Set-Manager(v1.0.2)](<English/1_Survivor-Set-Manager(v1.0.2)/>) | Manages the survivor character index pool and exposes natives for other plugins. |
| [1_Survivor-Identity-Setleast(v1.0.1)](<English/1_Survivor-Identity-Setleast(v1.0.1)/>) | Provides `sm_setleast` and `L4D2_SetLeast_*` to keep survivor characters unique. |
| [1_Survivor-Identity-Manager(v1.1.2)](<English/1_Survivor-Identity-Manager(v1.1.2)/>) | Preserves each survivor's identity and model through spawn, defibrillator revival, and wipe restart. |
| [1_All-Round-Survivor-Identity-Select(v1.0.1)](<English/1_All-Round-Survivor-Identity-Select(v1.0.1)/>) | Lets players choose their survivor character with `sm_csm`. |
| [2_Defibrillator-Fix](English/2_Defibrillator-Fix/) | Fixes defibrillator revivals selecting the wrong survivor by character index and forwards corpse events. |
| [2_Remove-Survivor-Death-Model](English/2_Remove-Survivor-Death-Model/) | Removes the survivor death model left by defibrillator/signature revivals. |
| [3_Restart-Equipment-Manager(v1.0.1)](<English/3_Restart-Equipment-Manager(v1.0.1)/>) | Restores equipment and character state after a wipe restart, including clone and mid-game character-swap cases. |
| [3_Source-Scramble-Extension](English/3_Source-Scramble-Extension/) | Source Scramble extension and manager for loading assembly patches. |
| [4_Actions-Extension](English/4_Actions-Extension/) | Actions extension required by Witch Pursuit Manager; includes 3.9.2 and 4.0.1 builds and sources. |
| [4_Witch-Pursuit-Manager](English/4_Witch-Pursuit-Manager/) | Fixes abnormal Witch targeting when multiple survivors use the same character. |
| [All-Round-Go-Away](English/All-Round-Go-Away/) | Controls idle/takeover delays and free-look behavior for idle management. |
| [All-Round-Team-Manager](English/All-Round-Team-Manager/) | Team assignment, player and survivor limits, returning-player restoration, initial spectator view, startup survivor-Bot bootstrap, AFK handling, and equipment distribution. |
| [Block-Auto-Idle](English/Block-Auto-Idle/) | Blocks engine auto-idle and exposes an API for forced-idle plugins. |
| [Fix-Charger-Collision-With-Duplicate-Survivors](English/Fix-Charger-Collision-With-Duplicate-Survivors/) | Fixes Charger collisions when survivors share the same character. |
| [Mixed-Characters-Mirroring](English/Mixed-Characters-Mirroring/) | Mirrors mixed-character lookup/display names and multi-survivor cameras by counterpart pairing (based on Forgetest's `l4d2_fix_character_mixed`). |
| [Fix-Non-ASCII-CFG](English/Fix-Non-ASCII-CFG/) | Fixes cfg lines containing non-ASCII characters being ignored. |
| [Force-Finale-Start-Fix(v1.0.1)](<English/Force-Finale-Start-Fix(v1.0.1)/>) | Fixes rescue/finale start getting stuck. |
| [Idle-Fix](English/Idle-Fix/) | Fixes same-character idle players being turned into spectators. |
| [Prevent-Input-Kill](English/Prevent-Input-Kill/) | Prevents `InputKill` from wrongly removing survivor or infected players. |
| [rygive](English/rygive/) | Admin item/give menu; chainsaw in the melee list, hanging-survivor teleport via ledge stand position, full reserve ammo from ammo items; fixes ghost-state infected switching to survivor spawning an AI infected. |
| [Transition-Wrest-Fix](English/Transition-Wrest-Fix/) | Fixes faster-connecting players stealing transition placeholder bots. |
| [Vote-Execution-CFG-and-Native-Vote-Library](English/Vote-Execution-CFG-and-Native-Vote-Library/) | Config-driven vote execution and a native vote library with examples. |

> Plugins prefixed with `1_` are a group: install them together with the other `1_` plugins. The same applies to the `2_` plugins.

> Previous versions of the six plugins updated in v1.0.2 are preserved under `English/Old-Versions/` and `简体中文版/旧版本/`; both archived and updated plugin directories carry version suffixes. See the [English update notes](English/README_Update_2026-12-29.md) / [简体中文更新说明](简体中文版/README_更新_2026-12-29.md).

## Installation

Each plugin directory is self-contained. Merge its `left4dead2` folder into the server root and follow the plugin's own README for dependencies and load order.

SourceMod plugin components are treated as GPLv3-compatible derivative works; separately licensed components are listed in THIRD_PARTY_NOTICES.md.

## License

This repository is licensed under **GPL-3.0-or-later**. SourceMod plugin components are treated as GPLv3-compatible derivative works; see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
