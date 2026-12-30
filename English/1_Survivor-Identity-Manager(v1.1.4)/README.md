# [L4D2] Survivor Identity Manager

> **Translator's note:** Because my English is very limited, this English pack was translated entirely by DeepSeek and may differ slightly from the original meaning. Please forgive any inaccuracies.

> Injects survivor identity and models at spawn time, preserving character, model and animations through player idle/takeover, jointeam 3, rescue closets, defibrillators, command revivals, wipe restarts and map-change transitions, with custom model support for all 8 characters.

- Plugin: `l4d2_survivor_identity_manager.smx`
- Source: `l4d2_survivor_identity_manager.sp`
- Version: `1.1.4` (2026-12-30)
- Author: DeepSeek | Easy
- License: GPL-3.0-or-later (see the repository root `LICENSE`)

> **Dependencies (group 1_)**: At runtime, `l4d2_survivor_set_manager` is required; it provides `L4D2_SurvivorSet_GetEffective()`, which reports the character index pool actually in effect on the current map. Compiling also requires `l4d2_survivor_set.inc` from the same group.
>
> `l4d2_survivor_identity_setleast` is independent of this plugin: this plugin neither reads its cvars nor calls its natives, and `sm_setleast` is still executed independently by setleast. Installing the whole 1_ group together is still recommended because other plugins in the group depend on each other.
>
> Also requires SourceMod 1.11+ (1.12 recommended) and DHooks (usually bundled with 1.11+). Compiling needs `left4dhooks.inc`; at runtime `L4D_GetServerOS` is only a platform fallback, and the plugin falls back to the `Offsets.OS` entry in gamedata when left4dhooks is not installed.

---

## Updates and Fixes in This Release (v1.1.4)

### 1. jointeam 3 rejection leaked the current identity into a later takeover

- **Symptom:** on servers that provide a one-key Bot takeover command for dead survivors, a player entering `jointeam 3; say /<takeover-command>` in the console (`<takeover-command>` is the server's one-key takeover command) can take over a living survivor Bot and keep the dead survivor's character/model instead of inheriting the Bot's identity. Example logs showed `TakeOverBot ... -> 4(Bill)`, then the player was forced back to `6(Francis)` by the old record.
- **Cause:** in campaign mode, the engine's jointeam 3 rejection falls back to the survivor team and synchronously calls `SetCharacter` on the current survivor; the plugin records the old identity in `g_iSavedChar`. The record was only cleared on the next frame, and `SetCharacter_Pre` checked it before the TakeOverBot handoff context. When the rejected jointeam 3 and the one-key takeover command run in the same frame, the stale record overrides the handoff identity for the target Bot.
- **Fix:**
  - Added a `HandleCommand_JoinTeam` Post detour and per-client requested-team tracking. When a `jointeam 3` request returns with the player still on the survivor team (rejected/rolled back), it is recognized explicitly and the jointeam3 record (plus any pending model owned by the player) is cleared immediately.
  - A new jointeam2/takeover and `TakeOverBot_Pre` now discard any leftover jointeam3 record before using the handoff context.
  - `SetCharacter_Pre` now lets an active takeover handoff context take priority over a stale jointeam3 record.
  - The record still preserves the identity for the character creation triggered by the rejected jointeam3 itself; only later operations are prevented from reusing it.

### 2. Windows direct-join pending flag cleanup

- **Symptom / risk:** when a direct `HandleCommand_JoinTeam(2)` request was rejected or rolled back before entering `ChangeTeam` (for example explicit character + full survivor team), `g_bDirectJoinPending` was set in Pre but no `CCSChangeTeam`/`Frame_Apply` cleanup ran. On Windows there was no next-frame cleanup at all, so a stale flag could bypass the team guard in `SetCharacter_Pre` for a player no longer on the survivor team.
- **Fix:**
  - `Frame_ClearDirectJoinPending` is now scheduled on both Linux and Windows for every human direct survivor join. Windows successful joins already cleared the flag next frame through `Frame_ApplyIdentityAssignment`, so normal join timing is unchanged; this closes the failed/rolled-back path.
  - `HandleCommand_JoinTeam` Post now clears `g_bDirectJoinPending` / `g_bSkipCTChangeTeamCtx` immediately when a team 2 request returns and the player is not on team 2 (with a debug log).
  - The next-frame fallback logs failed/rolled-back cleanup only when the player is still not on team 2.
  - This is defensive hardening for edge/legacy/third-party direct-join paths; normal joins and takeovers behaved correctly before.

### 3. Compatibility

- No cvar, config, gamedata, native or command changes.
- This release includes both fixes above and retains all v1.1.2 / v1.1.1 fixes (empty/infected fallback-model repair, direct-join cleanup, Windows wipe-restart identities, defibrillator/rescue-closet crashes, custom survivor models, etc.).

---

## Previous Release Updates (v1.1.2 — 2026-12-29)

### 1. Empty / infected fallback models

- **Symptom:** in some spawn, takeover or transition paths a survivor could keep an engine fallback `models/infected/hunter.mdl` or an empty model even when save data had already been filtered.
- **Fix:**
  - Added `RepairInfectedModelOnSurvivor()` after `TakeOverBot_Post`: if the survivor is alive on team 2 with an empty or `models/infected/` model, it resolves, precaches and applies the model for the current character.
  - `SetCharacter_Post` now detects empty/infected models (`hasInvalidModel`) and uses the known/configured/default model instead of skipping the invalid model path.
  - An empty (`\0`) or infected model is now treated as invalid; valid standard and custom models are untouched.

### 2. Linux direct-join pending flag cleanup

- On Linux, after `HandleCommand_JoinTeam_Pre` sets `g_bDirectJoinPending[pThis] = true` for a direct survivor join, a next-frame fallback now clears the flag if `jointeam 2` is rejected and never enters `ChangeTeam`. This prevents a stale flag from letting a later `SetCharacter` bypass the team check.
- Normal joins are still handled synchronously by the engine (`HandleCommand_JoinTeam` → `ChangeTeam` → `SetCharacter`); Windows behavior is unchanged.

### 3. Compatibility

- No cvar, config, gamedata, native or command changes.
- The v1.1.1 fixes (Windows wipe restart identities, defibrillator/rescue-closet crashes, custom survivor models, etc.) remain included.

---

## Earlier Release Updates (v1.1.1 — 2026-12-23)

### 1. Windows wipe restart turned identities back into L4D2 characters

- **Symptom:** after a Windows wipe restart, Bill/Zoey/Francis/Louis became Rochelle/Coach/Ellis after `RoundRespawn`.
- **Cause:** the previous spawn's `g_iNewChar` was not cleared on round restart. `RoundRespawn` saved and preserved the current identity, but the following `SetCharacter Post` new-survivor fallback overwrote it again with the stale `g_iNewChar`.
- **Fix:**
  - Added `round_start_pre_entity` cleanup for the previous round's `g_iNewChar`, pending models, context stack, jointeam 3 records and bot-name sync flags;
  - `RoundRespawn Pre` now clears the current entity's old bindings and saves the current identity/model; `RoundRespawn Post` clears pending;
  - The `SetCharacter Post` new-survivor fallback now has complete guards: it never rewrites during RoundRespawn, rescue closet, defibrillator, ptr restore, transition, handover context, jointeam 3 record or save restoration;
  - Rescue closet, defibrillator and `Frame_ApplyIdentityAssignment` paths also clear state and add guards.

### 2. Windows defibrillator crash (and the same latent crash in the rescue closet)

- **Symptom:** using a defibrillator on Windows crashed the server. The end of the crash dump was:
  `[DHOOKS] FATAL: Failed to find return address of original function. Check the arguments and return type of your detour setup.`
  followed by `EIP=0x00000000`.
- **Cause:** while cleaning up DHook code in `v1.1.0`, the `DHookAddParam` calls for `CTerrorPlayer::OnRevivedByDefibrillator` (2 parameters) and `CSurvivorRescue::InputRescue` (1 parameter) were mistakenly removed. DHooks installs a post return bridge even for pre-only hooks, and on Windows `thiscall` the stack cleanup size (`GetPopSize`) comes from the registered parameter total (`ret 8` / `ret 4`). With missing registrations the ESP was off, `GetReturnAddress` failed and returned NULL, and execution jumped to NULL. On Linux the caller cleans the stack (`GetPopSize=0`), so the bug only showed on Windows.
- **Fix:**
  - Restored the 2-parameter and 1-parameter registrations, and added the `hParams` parameter to the callbacks;
  - Audited all 14 DHooks against the L4D2 source signatures and callback arities;
  - Verified against the installed Windows 2.2.4.3 `server.dll`: the defibrillator function ends with `ret 8`, and the rescue function ends with `ret 4`;
  - Added a hard rule at the top of `SetupDetours()`: `DHookAddParam` is required to compute stack cleanup and **must not be deleted as dead code**.

### 3. Bot name sync coalescing

- **Cause:** the engine calls `SetCharacter` multiple times per spawn and may temporarily reset a bot's name to the previous character, causing repeated renames or wrong names.
- **Fix:** `SetCharacter Post` and `player_spawn` now schedule a single "next-frame name check" (`RequestBotNameSync` → `Frame_SyncBotName`). Next frame reads the final `m_survivorCharacter` and renames only when the actual name differs, while suppressing the rename notification.

### 4. Earlier character injection

- Added `TryEarlyInjectJoinTeam()`: during `CTerrorPlayer::HandleCommand_JoinTeam` Pre it rewrites the `character` argument so the engine's `ChooseSurvivorCharacter → SetModel → SetCharacter` picks the target character on the first try.
- Covers new bots, ReplaceWithBot, TakeOverBot and ptr-restore takeover; on Windows it was observed working for fresh-map bots (`early least-duplicated character decision` → `early injection (HandleCommand_JoinTeam)`).
- Direct human joins still go through `SetCharacter Pre`, preserving the engine's full-team fallback behavior.
- On team 2 the engine's `ChooseSurvivorCharacter` candidate pool only enumerates 0-3; L4D1 characters that need 4-7 are still force-injected by `SetCharacter Pre` (for example `2(Coach) -> 4(Bill)` in the Windows log). In L4D1 home mode `g_iNewChar` is kept for `SetCharacter Pre` to apply.

### 5. Unified `survivor_set` source

- `GetSurvivorSetNow()` now uniformly calls `L4D2_SurvivorSet_GetEffective()` from `l4d2_survivor_set_manager`;
- `ReadMissionSurvivorSet()` only caches the map mission's raw value for the `l4d1_home` rule and logging; the plugin no longer maintains a second index-pool implementation.

### 6. Custom survivor models

- Added 8 cvars: `l4d2_survivor_identity_manager_model_0..7` (0=Nick … 7=Louis);
- Empty = auto/default; automatically learns and preserves the actual model seen on survivors, and recognizes L4D1 `_light` models;
- Priority: explicit config > handover pending > model already belonging to the target character > learned model > map default model;
- Preserved through save restoration, non-first-map wipe restarts, defibrillator revival, rescue closets and handovers;
- Validates `models/...mdl`, rejects infected models and conflicts with other characters' standard/light/configured models; falls back to default if `EnsureModelPrecached` fails, never setting an uncached model directly.

### 7. Other robustness fixes

- `Frame_ApplyIdentityAssignment`: added transition, handover, jointeam 3, RoundRespawn, rescue and defibrillator guards; when `g_iNewChar` was already decided early, only fills the model/name and clears `g_bNeedModel`; passes the client index to avoid losing frames when `userid=0`; uses `EnsureModelPrecached` before setting models.
- Copies nested context for Windows `ChangeTeam` / `ReplaceWithBot`; preserves model handover for the bot replaced when leaving via jointeam 3; non-inlined `ReplaceWithBot` no longer pushes `CTX_NONE` and swallows the handover.
- Save restoration also restores custom models (`g_sRestoreModel` / `g_iRestoreDisplay` / `ApplyRestoredModel`).
- Defibrillator Pre captures the current model and seeds pending; the next frame clears `g_bReviveSkip` as a fallback.
- `LeastCharFor` uses `counted[]` so one player is not counted twice; `LearnKnownModel` no longer clears a learned custom mapping because of a temporary default model.
- Resets the context stack in `OnMapStart` / `round_start_pre_entity`; added `RoundRespawn Post` boundary; unified `SetEntProp` default size; added `Enabled()` checks to `InputRescue` / `ChangeTeam Post` / `TakeOverBot Post`.

### 8. Dead code and orphan comment cleanup

- Removed the obsolete normal-recovery hook `CTerrorPlayer::OnRevived` (handle, Setup, OnPluginEnd, callback and gamedata signature); normal incapacitation recovery no longer sets any skip flag.
- Corrected misplaced/outdated comments: the old "1-frame validity" description of pending records, "inline path TODO" in `OnMapStart`, the `SeedPendingModel` doc wrongly attached to `ClearContextPendingModel`, the swapped docs for `EnsureModelPrecached` and `RefreshConfiguredModels`, the old observation-cache description of `GetSurvivorSetNow`, the old `ChangeTeamPost` log name, and others.
- Static audit: none of the 86 functions is an unreferenced private function; all globals, macros, enums and locals are used; no commented-out code remains; `spcomp64.exe -E` compiles with 0 warnings.

---

## 1. Plugin Positioning

Injects identity before spawn, avoiding "change identity after the entity is alive via SetProp/SetEntityModel" which decouples the animation state machine from the model (making all character animations disappear). Preserved scenarios include:

- Player idles (leaves the survivor team) → the new bot inherits the player's identity and model;
- Player takes over a bot → the player inherits the taken-over bot's identity and model;
- Returning via `jointeam 3`, taking over after spectating a bot that dies;
- Rescue closets, defibrillator revival, rygive / command revival;
- Wipe restarts, save restoration (ptr), chapter transitions;
- Windows fake clients created by `All_round_team_manager` and direct human joins;
- Genuinely new survivors are assigned the least-repeated character;
- Bot names stay in sync with the final character;
- Custom/light models for all 8 characters are preserved.

## 2. Files and Installation

Merge the `left4dead2` folder from this directory into the server root, resulting in:

```text
left4dead2/addons/sourcemod/plugins/l4d2_survivor_identity_manager.smx
left4dead2/addons/sourcemod/gamedata/l4d2_survivor_identity_manager.txt
left4dead2/addons/sourcemod/translations/l4d2_survivor_identity_manager.phrases.txt
left4dead2/cfg/sourcemod/l4d2_survivor_identity_manager.cfg
```

Source and compile-time files:

```text
left4dead2/addons/sourcemod/scripting/l4d2_survivor_identity_manager.sp
left4dead2/addons/sourcemod/scripting/include/l4d2_survivor_set.inc
```

> **cfg path**: The open-source package uses the SourceMod default path `left4dead2/cfg/sourcemod/` (`AutoExecConfig(true, "l4d2_survivor_identity_manager")`). If your server uses a custom cfg directory, adjust `AutoExecConfig` in the source or move the cfg accordingly.

Compilation:

```text
spcomp64.exe -E -i include -o l4d2_survivor_identity_manager.smx l4d2_survivor_identity_manager.sp
```

Requires `l4d2_survivor_set.inc` provided by `l4d2_survivor_set_manager`, plus the `left4dhooks`, `dhooks`, `sourcemod` and `sdktools` includes.

## 3. Console Variables

| cvar | Default | Description |
|---|---|---|
| `l4d2_survivor_identity_manager_enabled` | `1` | Master switch (resets runtime state when changed from 0 back to 1) |
| `l4d2_survivor_identity_manager_debug` | `0` | Debug logging (0: off; 1: on) |
| `l4d2_survivor_identity_manager_setleast` | `1` | New survivors prefer the least-repeated character; requires `l4d2_survivor_set_manager` |
| `l4d2_survivor_identity_manager_setleast_l4d1_home` | `1` | On L4D1 maps whose pool was changed to L4D2, still let L4D1 characters take priority; requires the previous cvar to be 1; use with care (see below) |
| `l4d2_survivor_identity_manager_model_0` | `""` | 0=Nick custom model; empty = auto/default; `models/...mdl`; takes effect after map change |
| `l4d2_survivor_identity_manager_model_1` | `""` | 1=Rochelle |
| `l4d2_survivor_identity_manager_model_2` | `""` | 2=Coach |
| `l4d2_survivor_identity_manager_model_3` | `""` | 3=Ellis |
| `l4d2_survivor_identity_manager_model_4` | `""` | 4=Bill |
| `l4d2_survivor_identity_manager_model_5` | `""` | 5=Zoey |
| `l4d2_survivor_identity_manager_model_6` | `""` | 6=Francis |
| `l4d2_survivor_identity_manager_model_7` | `""` | 7=Louis |

`sm_survivor_identity_status` (`ADMFLAG_ROOT`): prints enabled/debug state, context depth, total injections and key detour status to the console/chat.

## 4. Identity Write Points and Key Paths

| Scenario | Precise entry point |
|---|---|
| Unified identity write / model fill / rename | `CTerrorPlayer::SetCharacter` Pre / Post |
| Player idle → new bot | `CTerrorPlayer::ReplaceWithBot` (Linux); Windows inlined path inside `CTerrorPlayer::ChangeTeam` |
| Player takes over a bot / dead-bot takeover while spectating | `CTerrorPlayer::TakeOverBot`; dead-bot takeover recognition for `SurvivorBot::Event_Killed` calling `HandleCommand_JoinTeam` directly |
| Earlier injection | `CTerrorPlayer::HandleCommand_JoinTeam` Pre |
| Team-change fallback (Windows fake clients etc.) | `CCSPlayer::ChangeTeam` Pre → next-frame `Frame_ApplyIdentityAssignment` |
| Map-change transition | `InfoChangelevel::ChangeLevelNow` Post pre-mark; `CreateInfoTransitioningPlayers` / `RestoreTransitionedSurvivorBots` / `FillRemainingSurvivorTeamSlotsWithBots` |
| Previous-level save restoration (ptr) | `PlayerSaveData::Restore` Pre / Post |
| Rescue closet | `CSurvivorRescue::InputRescue` Pre / Post |
| Command revival / round respawn | `CTerrorPlayer::RoundRespawn` Pre / Post |
| Defibrillator revival | `CTerrorPlayer::OnRevivedByDefibrillator` Pre |
| Normal incapacitation recovery | No longer hooks `CTerrorPlayer::OnRevived` (it does not respawn, so no skip is needed) |

## 5. Skipped / Dedicated Scenarios

- **Map-change transition**: the `ChangeLevelNow` pre-mark takes effect at the new map's `OnMapStart`; during a transition normal survivor spawns skip identity changes because the engine restores transitioning survivors; if a placeholder bot is taken over during ptr restoration, the taken-over identity takes priority.
- **ptr restoration**: `PlayerSaveData::Restore` marks `g_bSaveDataRestore` and cancels old new-survivor/handover records; normal restore skips Pre/Post; if a placeholder bot is taken over during restoration, the takeover identity is recorded and preferred; models are restored from the save/custom model afterwards.
- **Rescue closet**: `InputRescue Pre` saves the target character/model, `SetCharacter Pre` keeps that identity; Post/next frame clears pending.
- **RoundRespawn / command revival**: Pre saves the current character/model, `SetCharacter Pre` keeps it; Post clears pending.
- **Defibrillator**: `OnRevivedByDefibrillator Pre` clears old new-survivor bindings, records the current character/model and seeds pending, and sets `g_bReviveSkip` to skip identity rewriting for this spawn; `player_spawn`/next frame clears the skip flag. On repeated defibrillator revivals, a previous pending that was not immediately cleared is cleaned up by `CleanupExpiredPendingModels` after the `PENDING_SAFE_TICKS=132` tick safety window (log `cleanup expired pending injection model`, a normal fallback).
- **Normal incapacitation recovery**: the `OnRevived` hook was removed; this state change does not respawn the player, so no `g_bReviveSkip` is set.

## 6. Earlier Injection and Genuinely New Survivors

- `TryEarlyInjectJoinTeam()` rewrites the `character` argument directly in `HandleCommand_JoinTeam` Pre; it only applies to fake clients or `ignoreTeamLimit=true` (takeover/restore), and does not pre-modify direct human joins, preserving the engine's full-team fallback.
- Early injection **does not guarantee** effect for characters 4-7: the engine's team 2 candidate pool only enumerates 0-3. If the target character is outside that pool (L4D1 characters, L4D1 home, etc.), `SetCharacter Pre` still force-writes the final identity.
- Genuinely new survivors are decided by `DecideNewSurvivor → LeastCharFor`: count current repetitions (including in-progress reservations), prefer the least-repeated character; ties follow the current index-pool order.
- After removing `OnRevived`, the normal new-survivor path no longer has any "normal revival skip" branch.

## 7. Custom Survivor Models

- Configuration cvars have highest priority; values must be `models/...mdl`, non-`models/infected/`, and may not conflict with other characters' standard/light/configured models;
- Models are preserved through spawn, handover, rescue, wipe restart, ptr and defibrillator paths when possible; when left empty, the plugin learns the actual model seen on survivors, and standard/light models are not stored as custom mappings;
- Runtime priority: explicit config > handover pending > current model already belonging to the target character > learned model > map default model;
- If precaching fails, the plugin falls back to the default model and logs an error; it never calls `SetEntityModel` with an uncached model.

> **Custom model precache requirement:** Custom models must be precached while the map loads. Models configured in `l4d2_survivor_identity_manager_model_0..7` are precached automatically by this plugin in `OnMapStart` / `OnConfigsExecuted`. Models applied by another custom-model plugin must be precached by that plugin at map load; this plugin learns/reuses them after they appear and calls `EnsureModelPrecached` before applying a model itself, but that runtime check is only a safeguard and cannot replace map-load precaching. **Any plugin can perform that map-load precache (for example the server's custom-model/character-selector plugin); it does not have to be this plugin.** If precaching fails, the plugin logs an error and falls back to the default model. Make sure both the server and clients have the model files (server VPK/Workshop/FastDL, client Workshop/download).

## 8. In-Game Verification (Windows 2026-12-23)

- Defibrillator revival: no `[DHOOKS] FATAL`, no crash; repeated revival of Louis (ent=8) ended with the correct character/model; `cleanup expired pending injection model` is normal expiry cleanup.
- Rescue closet: `InputRescue Pre/Post` normal; Zoey/Francis/Louis identities and models preserved; no crash.
- Player→Bot, Bot→Player, `jointeam 3`: Bill identity/model inherited correctly; two `filling in model` lines in one spawn are normal remediation for the engine calling `SetCharacter` multiple times.
- Command revival and wipe restart (with/without ptr): Bill/Zoey/Francis/Louis preserved, no `Post safety-net rewrite`; ptr clearing normal.
- Fresh map (c3m1, not a transition): early injection took effect (ent=2/3 original argument=3 → Rochelle/Coach), assigned Nick/Rochelle/Coach/Ellis.
- Chapter transition (c3m2): ptr restored Bill/Zoey/Francis/Louis and correctly restored placeholder bots; `Transition already completed, ignoring late CreateInfoTransitioningPlayers` is a normal guard.
- `TakeOverBot: ... no taken-over Bot found, not injecting` during map change/safe room is a harmless fallback when no matching spectator bot exists.

## 9. Known Limitations and Notes

- The plugin mainly manages team 2 survivors; the source's `TEAM_L4D1_SURVIVOR` (team 4) L4D1 bot path is outside the current scope.
- Client Tab display for L4D1 characters on team 2, arm models, and some third-party map scripts (assigning skills by index 0-3) are client/map limitations that a server plugin cannot fully solve.
- Use `l4d2_survivor_identity_manager_setleast_l4d1_home` with care: setting it to 1 on official L4D1 maps preserves the L4D1 presentation; changing it to 0 elsewhere is not recommended casually.
- Custom model paths are capped at 128 characters; after first writing the cfg, change the map/reload to test.
- If an old/mismatched environment lacks the `CTerrorPlayer::ChangeTeam` signature, the Windows inline hook is skipped without affecting other paths.
- This plugin remains independent of `l4d2_survivor_identity_setleast`; `l4d2_survivor_set_manager`'s existing calls into setleast are not part of this plugin.

## Translations

`left4dead2/addons/sourcemod/translations/l4d2_survivor_identity_manager.phrases.txt` supports Simplified Chinese (chi), Traditional Chinese (zho), English (en) and Japanese (jp).

## Video Demo

[Bilibili video demo](https://www.bilibili.com/video/BV1JWC2zxEmi/)
