# 2026-12-29 Update (v1.0.2)

This update integrates repository PRs #2–#6 (contributed by `fantasylidong` / `morzlee`) and has passed in-game testing. Previous versions are preserved intact in `Old-Versions/`, and both archived and updated plugin directories carry their version numbers at their outer level.

[Back to English plugin list](README.md) · [简体中文更新说明](../简体中文版/README_更新_2026-12-29.md) · [Project root](../README.md)

## Version changes

| Plugin | Previous version (moved to `Old-Versions/`) | New version (current directory) |
|---|---|---|
| Survivor Set Manager | 1.0.1 | **1.0.2** |
| Survivor Identity Setleast | 1.0.0 | **1.0.1** |
| Survivor Identity Manager | 1.1.1 | **1.1.2** |
| All-Round Survivor Identity Select | 1.0.0 | **1.0.1** |
| Restart Equipment Manager | 1.0.0 | **1.0.1** |
| Force Finale Start Fix | 1.0-2026/10/24 | **1.0.1-2026/12/29** |

New versioned directories:

- `1_Survivor-Set-Manager(v1.0.2)`
- `1_Survivor-Identity-Setleast(v1.0.1)`
- `1_Survivor-Identity-Manager(v1.1.2)`
- `1_All-Round-Survivor-Identity-Select(v1.0.1)`
- `3_Restart-Equipment-Manager(v1.0.1)`
- `Force-Finale-Start-Fix(v1.0.1)`

Archived directories under `Old-Versions/` are labeled with their previous version numbers; for Force Finale Start Fix, the slash in `1.0-2026/10/24` is replaced by a dot in the directory name: `Force-Finale-Start-Fix(v1.0-2026.10.24)`.

## Changes

### 1. Survivor Set Manager v1.0.2

- Corrected the detour calling convention for the two static engine functions `CTerrorGameRules::GetSurvivorSet` / `FastGetSurvivorSet`: `CallConv_THISCALL` → `CallConv_CDECL`.
- `OnMapEnd` now clears `g_bMapReady`, so the next map's pre-`OnMapStart` precache no longer inherits the previous map's forced `2`; while not ready, the hook passes through the native value / reads the current mission, then returns to the cached v1.0.1 hot path once `OnMapStart` runs.
- `L4D2_SetLeast_Run` / `L4D2_SetLeast_IsAvailable` are marked optional with a `GetFeatureStatus` check; the plugin registers `l4d2_survivor_set_manager` as a library and handles late loading.
- The v1.0.1 chainsaw continuous-attack stutter fix is preserved: after map start the `FastGetSurvivorSet` hot path reads cached values only, with no SDKCall.

### 2. Survivor Identity Setleast v1.0.1

- Added `modelIndex` bounds validation in `SetCharacterInfo`.
- Calls `PrecacheModel` before `SetEntityModel` when the model is not precached yet.
- Character/model organization behavior is unchanged: it still uses the standard model table and current index pool; custom models are outside this plugin's scope.

### 3. Survivor Identity Manager v1.1.2

- Added a fallback for invalid models: after `TakeOverBot_Post`, if a survivor's model is empty or `models/infected/...`, it resolves/precaches/sets the correct model for the current character; `SetCharacter_Post` no longer skips empty/infected models and repairs them instead.
- On Linux, a next-frame fallback cleanup now clears `g_bDirectJoinPending` if `jointeam 2` was rejected without entering `ChangeTeam`.
- Valid custom models are unaffected; valid models never enter the repair branch.
- All v1.1.1 fixes (Windows wipe-restart identities, defibrillator/rescue-closet crashes, custom models, etc.) remain included.

### 4. All-Round Survivor Identity Select v1.0.1

- `GetModelIndex` / `IsGettingUp` now use a 64-byte model buffer, validate the `models/survivors/survivor_` prefix and length, and only then read the character marker byte.
- Added `modelIndex` bounds validation in `SetCharacterInfo`; calls `PrecacheModel` before `SetEntityModel`.
- Added a map-ready guard (`g_bMapStarted`) for `GetSurvivorSetMap` and a null guard for `g_cPrecacheAllSur`.
- Behavior boundary: this plugin is for standard-model selection. Non-standard custom model paths are no longer recognized by `GetModelIndex`; custom-model servers should use the identity manager or their own character selector.

### 5. Restart Equipment Manager v1.0.1

- Added `OnMapEnd` to clear the plugin's cached raw `KeyValues*` pointers, bot data, entity assignment state and rewrite records, and to disable the `RestoreByUserId` memory patch; restored entries are nulled.
- Added null/pointer bounds checks in save-restore and transition-restore hooks; when the cvar is disabled during a restart, rewritten saves are restored and the patch is disabled first.
- Added survivor model validation (team 2, character 0–7, non-empty, not `models/infected/`) before writing `ModelName` or filling missing bot equipment, preventing `models/infected/hunter.mdl` and similar bad models from polluting saves.
- Engine-created transition equipment saves are untouched; this plugin only cleans its own cached references, and normal map-transition equipment restoration is still performed by the engine.

### 6. Force Finale Start Fix v1.0.1-2026/12/29

- `OnMapStart` / `OnMapEnd` clear the cached `CNavArea*` list and reset finale flags; `RequestFrame(Frame_RestoreNavAreas, g_iMapGen)` now validates the map generation so a stale callback cannot touch freed navigation areas after a map change.
- Navigation-area loops skip null addresses and tolerate a null array.
- **The `count > 1` multi-`trigger_finale` disable guard is intentionally unchanged**; maps such as `dune_05` still log the error and disable the plugin as before.

## Compatibility and upgrade

- No gamedata, cvar defaults, commands, translation keys, or config paths changed; clients do not need updates.
- Updated plugins keep the same package layout: merge the `left4dead2` folder from each versioned directory into the server root.
- Old versions remain intact under `Old-Versions/`, with their old version numbers in the directory names; copy files back from the corresponding old directory to roll back.
- All six plugin versions have been bumped; refer to the versioned directory names/READMEs and `sm plugins list`.
- In-game testing has passed on the test environment.

## Suggested follow-up checks

- Index pool/chainsaw: map changes, continuous chainsaw attack, setleast load order;
- Character identity/selection: standard-model selection, wipe restart, clones, mid-game character changes, Linux direct join;
- Equipment manager: wipe restart, map-change boundary, live cvar toggles, valid custom models;
- Finale fix: normal finale, map change after finale; expected multi-`trigger_finale` log/disable behavior.
