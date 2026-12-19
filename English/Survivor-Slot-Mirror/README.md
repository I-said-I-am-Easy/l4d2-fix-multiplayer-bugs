# [L4D2] Survivor Slot Mirror

> Cross-Generation Survivor Slot Mirror (Survivor Slot Mirror)

> **Translator's note:** Because my English is very limited, this English pack was translated entirely by DeepSeek and may differ slightly from the original meaning. Please forgive any inaccuracies.

> Mirrors L4D1/L4D2 character selectors by the correct counterpart pairing: L4D1 maps carry L4D2 survivors along, and L4D2 maps make cameras/positions/teleports cover L4D1 survivors.

Plugin: `l4d2_survivor_slot_mirror.smx` | Source: `l4d2_survivor_slot_mirror.sp` | gamedata: `l4d2_survivor_slot_mirror.txt`

Current version: **1.2.18**

> **1.2.x highlight: more reliable guardian cameo detection.** Guardian occupancy is determined directly from live team 4 guardian clients and their `m_survivorCharacter`, not guessed from map generation, entity names, or spawn-point configuration. Roles occupied by a guardian are left untouched by reverse slot/camera/position logic, and team 2 L4D1 survivors are not mistaken for guardians.

> **1.2.11 / 1.2.12 fix: fixed intro camera view on L4D1 and L4D2 maps.** With `dual_targets=1`, a native survivor and a borrowed counterpart of the same role share one named position. The engine's `CSurvivorPosition::InputSetViewControl` only enables `point_viewcontrol_survivor` for the position's last recorded `m_hPlayer`, so other survivors sharing that role (often the human player, e.g. Bill on c7m1_docks or Nick on c2m1_highway) never receive the intro camera; the symptom is "the player is in the position/camera state, but the view stays fixed and the cinematic disappears". 1.2.11 only covered L4D1 forward maps; 1.2.12 covers both L4D1/L4D2 `SetViewControl` empty-target enables and direct `Enable !role` selector enables, and puts the other survivors of the same role into the same `point_viewcontrol_survivor`: the camera target prefers the human player of that role (or the slot owner when there is no human), while the other same-role survivors (including the map's original `m_hPlayer`) are added as extra viewers and restored on `Disable`. This binding follows `dual_targets` / `borrow_positions` and is not disabled by `camera 0`.
>
> **1.2.13 fix: idle/takeover handoff and `SetViewEntity(NULL)` exception.** When a L4D2 player goes idle, `GoAwayFromKeyboard → ReplaceWithBot → SurvivorReplacement::Restore` disables the same `point_viewcontrol_survivor` for the old player and enables it for the new player in the same tick, handing over `m_hViewEntity` / `m_positionEntity`. 1.2.12 treated the temporary `Disable` as the end of the intro, cleaned extra viewers early and logged an end; the camera was actually re-enabled for the replacement player in the same tick. 1.2.13 defers cleanup by one frame, and if an `Enable` arrives it transfers the pairing to the new target (new bot/player) and keeps extra viewers; only a real disable with no re-enable is cleaned and logged as the end. `Hook_SetViewEntity_Pre` now checks `DHookIsNullParam` before `DHookGetParam`, fixing `Trying to get value for null pointer` from `SetViewEntity(NULL)`; a null view reset is redirected back to the camera so extra viewers are not dropped during idle takeover. Disconnect cleanup was also added.
>
> **1.2.14 fix: reworked camera state machine for multiple players and repeated takeovers.** 1.2.13 still used stale role arrays when a handoff happened and only cleaned viewers recorded in the slot: with multiple borrowed-position players idling/joining/taking over, camera targets could cross, old targets could be left in camera (e.g. Louis stuck) and control could be released for a moment during handoff. 1.2.14 now: (1) groups by `m_positionEntity` (`info_survivor_position`, reading `m_iszSurvivorName`) instead of stale character roles; (2) preserves the camera's position role during handoff, switches only the target, and recomputes extra viewers from the position next frame; (3) uses `L4D_OnFinishIntro` / `L4D_OnReleaseSurvivorPositions` as true intro-end events, scans **all** clients still viewing a camera on end and restores each, not just the recorded slot list; (4) locks control for old target/new target/viewers during handoff (tracked per camera, released at true end/Release), eliminating the momentary "leave camera and attack" window.
>
> **1.2.15 fix: non-intro owner/guest camera sessions and owner loss handling.** Third-party map cinematics (e.g. the msd3_square tank sequence) use `!role` survivor cameras outside the intro. 1.2.14 still used the old path for them: any `Disable` immediately reset the guest and logged an end, and the camera owner was not tracked. 1.2.15 maintains an **owner/guest** session for these cameras: owner = current alive survivor on the map-role side, guest = current alive counterpart; guest idle/takeover no longer steals the owner, and owner/guest changes are resolved from the current team next frame; a `Disable` is an end only if no `Enable` arrives in the next frame; when the owner disconnects/is kicked, a guest is promoted to owner so the camera continues (or the camera is safely disabled if no guest), preventing the engine's `m_hTargetEnt` from dangling; `OnEntityDestroyed` releases all viewers when the camera/owner entity is destroyed. Intro cameras also keep the old owner while it remains at its position and promote a guest/safely end when the owner disconnects.
>
> **1.2.16 fix: cleanup log counting.** 1.2.15 double-counted the "slot list + known intro camera list" during `ReleaseSurvivorPositions` and logged the fallback cleanup again 0.35s later, producing misleading lines such as "cleaned 8" followed by "fallback cleaned 4"; recovery behavior itself was correct. 1.2.16 counts only viewers actually removed from a camera, deduplicates cameras, and does not log the fallback when nothing remains.
>
> **1.2.17 final audit.** Removed unused camera state `g_iCameraPendingExtra` and redundant `g_iCameraExtraPlayer`, and fixed stale camera comments. Completed cvar gating: intro camera binding follows `dual_targets` + `borrow_positions` (including handoff and next-frame apply); reverse camera sessions follow `dual_targets` + `camera` (including the `SetViewEntity` hold, next-frame apply, and disconnect/entity-destroyed fallbacks). A `!role` camera inside the intro window no longer falls through into the reverse-camera path; when a switch is turned off, plugin sessions/pending state are cleaned before the map's native `Enable` runs, so the new native target is not mistakenly reset; the master switch being off, intro-end callbacks, and plugin unload still release viewers and control locks. The open-source package keeps the default cfg path and strictly separates English/Chinese files.
>
> **1.2.18 Windows 2155 adaptation.** The gamedata Windows signatures are now **shared by 2243 and 2155**: the version-specific member offsets in `SetViewEntity` and `InputCancelCurrentScene` are wildcarded and the surrounding pattern is extended; every Windows signature has been checked to match uniquely in both `server.dll` builds, and every Linux symbol exists in both `server_srv.so` builds. `ShowViewModel` remains inlined on Windows; the plugin now identifies the layout by the viewmodel object's vtable offset relative to `SetViewEntity` and restores accordingly: 2243 uses `player+0x1a44`/`+0x1acc`, 2155 uses `player+0x1a64`/`+0x1aec`, so 2155 no longer uses 2243 offsets.

---

## I. Use Cases and Core Mechanics

Many maps use **character selectors** such as `!nick` / `!bill` to move the team:

```text
point_viewcontrol_survivor view1   OnStartTouch  view1 | Enable | !nick
info_survivor_position mf_sur_pos1
    SurvivorName  nick
    → map trigger mf_director | ForceSurvivorPositions
!bill | TeleportToSurvivorPosition | billfall
```

The engine ultimately resolves `!name` and `SurvivorName` through:

```text
CGlobalEntityList::FindEntityByName / FindEntityProcedural
  → GetCharacterFromName("bill")
  → CTerrorPlayer::GetPlayerByCharacter(4)

CDirector::OnForceSurvivorPositions
  → CTerrorPlayer::GetCharacterDisplayName()
    compared with info_survivor_position's SurvivorName
```

Correct cross-generation counterpart mapping:

| L4D2 character | ID | L4D1 counterpart | ID |
|---|---:|---|---:|
| Nick | 0 | Bill | 4 |
| Rochelle | 1 | Zoey | 5 |
| Coach | 2 | Louis | 7 |
| Ellis | 3 | Francis | 6 |

### Forward: L4D1 maps (survivor_set=1)

The map uses L4D1 character selectors while the team contains L4D2 or mixed characters:

1. `GetPlayerByCharacter` maps missing L4D1 characters to their L4D2 counterparts;
2. after `TeleportToSurvivorPosition`, the counterpart is teleported to the same position as well;
3. `ReleaseFromSurvivorPosition` releases the counterpart's position lock too;
4. `AddOutput "origin x y z"` used at the end of a scene is mirrored to the counterpart;
5. during `ForceSurvivorPositions`, `GetCharacterDisplayName` maps L4D2 survivors to the counterpart/free L4D1 role name so they match L4D1 named positions.

### Reverse: L4D2 maps (survivor_set=2)

The map uses L4D2 character selectors or L4D2 `SurvivorName`s while the team contains L4D1 survivors:

1. build a "map role slot → team 2 survivor" mapping, preferring native characters for slots; if a counterpart slot is occupied, assign unassigned L4D1 survivors to free role slots;
2. reverse `FindEntityByName` only intervenes when the slot owner is not a native character, resolving the map-generation role name to the slot owner; pure native L4D2 slots are passed through to avoid disturbing bot filling, respawning, etc.;
3. when a native L4D2 character owns a slot and the L4D1 counterpart does not, teleport inputs also mirror the counterpart to the same position, giving a "both generations" hit;
4. during `ForceSurvivorPositions`, unassigned counterparts and extra copies beyond 8 borrow named positions, avoiding unnamed fallback positions (see below);
5. with 8 characters, after the map sends `Enable` to `point_viewcontrol_survivor`, the next frame uses the real `CSurvivorCamera::InputEnable/Enable` to put the L4D1 counterpart into the same camera; when the original camera receives `Disable`, the counterpart's view, control and viewmodel are restored immediately through engine paths;
6. protects `CancelCurrentScene` for non-native slots and applies per-frame burst limiting to repeated selector resolution;
7. CScene actor aliases (`Coach` / `Mechanic` / `Producer` / `Gambler`, etc.) fall back to the slot survivor when no native L4D2 character exists.

### Position borrowing (1.2.4+)

The real rules of `CDirector::OnForceSurvivorPositions` (verified against source and disassembly):

1. all `info_survivor_position` entities are split into two groups:
   - `GetSurvivorName()` non-empty → **named positions**;
   - `GetSurvivorName()` empty → **fallback positions** (even with a `targetname`, they go into the fallback group, sorted by `Order`);
2. each survivor compares its `GetCharacterDisplayName()` against every named position;
3. if any named position matches → the survivor is placed there;
4. if no named position matches → the survivor takes the next fallback position in order;
5. the engine **does not** lend an unmatched survivor to another character's unused named position.

Therefore, with 8 characters the native L4D2 survivors occupy slots 0..3. If L4D1 counterparts still return Bill/Zoey/Francis/Louis, they match no L4D2 named starting position and are pushed into fallback positions. In saltwell_3_d, the Easter egg teleport positions (`teleport_survivor_stakes_temp*`, `teleport_survivor*`) are exactly such unnamed fallback positions, causing "enter the Easter egg immediately after wipe/restart".

Since 1.2.4, every survivor without a primary slot gets a borrowing role:

- a duplicate of the map-generation character borrows its own character name;
- an opposite-generation character borrows its counterpart character name.

Controlled by `l4d2_slotmirror_borrow_positions` (default 1).

> **Lesson from early unnamed-position cleanup (saltwell_3_d)**
> Early on, when cleaning "unnamed" `info_survivor_position` entities in Cameo Isolation, we treated "no `targetname`" as the main criterion and read `SurvivorName` from the wrong fields `m_survivorName` / `m_SurvivorName` (the actual 2243 datamap field is `m_iszSurvivorName`). As a result, saltwell_3_d's four starting positions—which only set `SurvivorName` and no `targetname`—were deleted; after wipe/restart survivors could not return to the start and fell straight into the Easter egg/fallback positions.
> The true criterion is the **`SurvivorName` property**: `ForceSurvivorPositions` matches named positions only by `SurvivorName`; `targetname` is merely a map entity reference name and does not participate in that matching. Cleanup must read `m_iszSurvivorName`, never rely on `targetname` alone or read the wrong field name. To avoid deleting map teleport targets, the current cleanup preserves positions with either a non-empty `targetname` or a non-empty `SurvivorName`.

### Boundaries

- Only team 2 is handled; team 4 guardians/cameo bots are untouched;
- with a pure L4D2 or pure L4D1 team there is no counterpart, so reverse selectors, teleport batches, release, AddOutput mirroring and camera mirroring do not intervene;
- full-team filling is off by default (`batch_fill 0`) to avoid dragging uninvolved survivors into scenes;
- other engine code that calls `GetPlayerByCharacter` directly (VScript, dialogue, director, etc.) is outside the reverse interception scope.

---

## II. Console Variables

| cvar | Default | Description |
|---|---|---|
| `l4d2_slotmirror_enable` | `1` | Master switch (0: off \| 1: on) |
| `l4d2_slotmirror_debug` | `0` | Debug logging (0: off \| 1: on) |
| `l4d2_slotmirror_dual_targets` | `1` | Master switch for camera/position counterpart mapping (0: disable intro camera binding, reverse camera, and position counterpart mapping) |
| `l4d2_slotmirror_camera` | `1` | Counterpart viewing, hold on idle takeover, cleanup on end in reverse maps; 0 disables reverse camera logic (intro camera binding for shared same-role positions still runs) |
| `l4d2_slotmirror_borrow_positions` | `1` | Borrow named positions for counterparts/extra copies beyond 8, and enable intro camera binding for shared same-role positions (0: off; may fall back to unnamed positions) |
| `l4d2_slotmirror_batch_fill` | `0` | After a teleport batch, fill survivors that were neither directly targeted by the map nor covered by counterpart mirroring to the batch's last position (0: off, avoids dragging the team \| 1: on (not recommended unless necessary)) |

> **Batch filling vs counterpart mirroring**
> Normal `mirror queued` / `mirror executing` logs are counterpart mirroring: when the map teleports a character, the plugin sends its L4D1/L4D2 counterpart to the same position; this is not controlled by `batch_fill`.
> `batch_fill` only handles survivors that were neither directly teleported by the map nor covered by counterpart mirroring. When enabled, after the batch ends these remaining survivors are sent to the batch's last teleport position. The fill behavior itself predates 1.2.2; 1.2.2 added the cvar and turned it off by default. **It is not recommended unless necessary**, as it may drag survivors into an area they should not enter.

Camera switch mapping:

| Feature | Master switch | Dedicated switch | Notes |
|---|---|---|---|
| Intro shared same-role camera binding | `dual_targets` | `borrow_positions` | Requires both to be 1; `camera 0` does not affect it; `enable 0` disables everything |
| Non-intro reverse `!role` camera (owner/guest, disconnect takeover) | `dual_targets` | `camera` | Requires both to be 1; `borrow_positions 0` does not affect it |
| Position borrowing (ForceSurvivorPositions) | `dual_targets` | `borrow_positions` | Named-position borrowing for reverse/extra survivors; unaffected by `camera` |

Default cfg path in the open-source package:

```text
left4dead2/cfg/sourcemod/l4d2_survivor_slot_mirror.cfg
```

If a server uses a custom AutoExecConfig directory, its actual loaded path applies.

---

## III. Multiple Francises and the Scene Not Ending: It Is Not "Not All Francises Died"

For "multiple Francis" cases such as glubtastic:

- the map's `bench_kill` is a `trigger_hurt`; it only affects team 2 survivors **inside the bench trigger volume**, and is not an "are all Francises dead?" check;
- exit depends on the hidden `bench_trig` receiving `Bill` / `namvet` `OnPass` → `bench_cam2` → `dirty_renamon` cleanup, also not a Francis count check;
- this plugin has no—and does not implement—"wait until all Francises die before ending" logic; it only mirrors the map's per-character teleport/camera/position actions to a counterpart.

So when the scene does not end with multiple Francises, check:

1. whether every Francis (native L4D2 and mirrored L4D1 counterpart) actually entered the `bench_kill` volume;
2. whether hidden `bench_trig` received the expected `Bill` / `namvet` pass output;
3. whether `batch_fill` or position mapping left a Francis outside the volume.

If a mirrored Francis is outside the volume, `bench_kill` will not kill it and the `bench_trig` chain cannot proceed as the map intended. The plugin's default `batch_fill 0` exists precisely to avoid dragging the whole team into areas they should not enter just to "complete the cast". Enabling `batch_fill 1` may instead put more survivors into the scene area and must be verified per map.

Conclusion: **the plugin is not waiting for "all Francises to die", and the engine is not counting Francises; the actual controller is the map's volume triggers and the `bench_trig` exit chain.** Debug the map entity outputs/positions first, not character death counts.

---

## IV. Why "Who Pressed the Easter Egg Button Enters the Scene" Is Unstable

Take saltwell_3_d's phone Easter egg. The map uses fixed character selectors and does not record who pressed the button:

```text
phonebutton (func_button)
  OnPressed → telelogic Trigger (delay ~9.7s)

telelogic OnTrigger
  !ellis    TeleportToSurvivorPosition teleport_survivor1
  !nick     TeleportToSurvivorPosition teleport_survivor2
  !coach    TeleportToSurvivorPosition teleport_survivor3
  !rochelle TeleportToSurvivorPosition teleport_survivor4
  director ReleaseSurvivorPositions 0.2
```

The train/light Easter egg works the same way: `bgtrainlighttrig` and `lights_off` teleport fixed roles (`!rochelle` / `!coach` / `!nick` / `!ellis`). Inspecting the map cfg confirms:

- no `!activator`;
- no model/character `filter_activator_model`;
- no VScript / `logic_script` reading the presser.

Therefore:

1. **Pure L4D2 team**: "who pressed the button enters the scene" looks stable because each character corresponds to exactly one game role slot—and the map actually sends all four role slots into the scene; the presser simply happens to be one of the four.
2. **Mixed team**: the map still stages the four slots `!ellis/!nick/!coach/!rochelle` and does not know whether Bill or Zoey pressed. If Bill pressed, the map may still showcase/start from the Rochelle slot, which is mirrored to Zoey. The plugin ensures Bill also participates through role/position mirroring, but it cannot make the map present Bill as Rochelle.
3. To force "the presser" into a specific showcased role, one would have to:
   - know which role slot the map wants the presser to occupy;
   - intercept the button/`!activator` and rewrite the whole set of character selectors, models, voice lines, positions and cameras.

   Saltwell provides no "presser target role" signal and no designated main-camera role. Guessing one would alter voice lines, models, positions and other role outputs, making things less stable. This flaw **cannot be fixed generically at the plugin layer**; accepting the map's native behavior is recommended.
4. If a future map uses `!activator`, model filters or VScript to identify the presser explicitly, targeted support can be added for that map's signal; saltwell_3_d itself has no such information.
5. "Stable only when all four L4D2 roles are present" is related: when every role slot has an actual owner, the map's fixed `!role` outputs hit their targets and camera/position staging is most stable. With missing roles, some selectors find no target—a map dependency on full role slots, not presser detection.

---

## V. Installation, Config Path and Compilation

### Installation

| Platform | Plugin | gamedata |
|---|---|---|
| Windows / Linux | `left4dead2/addons/sourcemod/plugins/l4d2_survivor_slot_mirror.smx` | `left4dead2/addons/sourcemod/gamedata/l4d2_survivor_slot_mirror.txt` |

Dependencies:

- SourceMod 1.11+ (1.12 recommended)
- DHooks
- Left4DHooks (`left4dhooks`)
- SDKTools (bundled with SourceMod)

> Map generation is read through the plugin's own gamedata SDKCall (`CTerrorGameRules::GetMissionInfo` + `KeyValues::GetInt("survivor_set", 2)`, the same approach as `All_round_survivor_identity_select`) instead of `L4D2_GetSurvivorSetMap`. Left4DHooks' own `GetMissionInfo address not available` error can therefore no longer abort this plugin's map detection. **You must update `l4d2_survivor_slot_mirror.txt` together with the plugin**, otherwise the two missing signatures prevent map generation from being read. Left4DHooks is still used for the `L4D_OnForceSurvivorPositions` forward; if other plugins also rely on its map-generation native, repair Left4DHooks/gamedata separately.

In the open-source package `AutoExecConfig` uses the default path, generating:

```text
left4dead2/cfg/sourcemod/l4d2_survivor_slot_mirror.cfg
```

### Compiling (optional)

```text
spcomp64.exe left4dead2/addons/sourcemod/scripting/l4d2_survivor_slot_mirror.sp \
  -i left4dead2/addons/sourcemod/scripting/include \
  -o left4dead2/addons/sourcemod/plugins/l4d2_survivor_slot_mirror.smx
```

Compile dependencies: standard SourceMod includes, DHooks, Left4DHooks.

---

## VI. Windows Adaptation (2243 / 2155)

The open-source gamedata provides Linux symbols and Windows byte signatures **compatible with both 2243 and 2155 `server.dll`**:

- all 14 Windows signatures have been checked to match uniquely in both the 2243 and 2155 `server.dll`;
- version-specific member offsets (`CBasePlayer::SetViewEntity`, `CTerrorPlayer::InputCancelCurrentScene`) are wildcarded while the rest of the pattern stays fixed;
- `CBasePlayer::ShowViewModel` is inlined in both Windows builds and has no standalone entry: Linux calls `ShowViewModel` via symbol; Windows restores through the viewmodel object's virtual function when a camera ends.

The plugin detects the Windows viewmodel layout at runtime:

| Build | Viewmodel object | Visibility flag | Object vtable relative to `SetViewEntity` |
|---|---|---|---|
| 2243 | `player+0x1a44` | `player+0x1acc` | `+0x4B2DF4` |
| 2155 | `player+0x1a64` | `player+0x1aec` | `+0x497708` |

If neither layout is recognized, the plugin skips the fallback and logs a debug message instead of calling with a wrong offset. Windows signatures match only 2243/2155; regenerate them after other game updates. Linux server testing and Windows client testing (2243) are verified; 2155 support is verified by static signature matching and layout checks, but has not been separately tested on a live Windows 2155 server.

Test environment:

- SourceMod 1.11+ (1.12 recommended) + DHooks + Left4DHooks;
- `sm exts list` must show `dhooks`;
- if gamedata fails to load, check `left4dead2/addons/sourcemod/logs/errors_*.log`.

---

## VII. Testing Checklist

1. **saltwell_3_d, 8 / >8 players after wipe/restart**:
   - every survivor without a primary slot should log `position-borrowing role`;
   - `ForceSurvivorPositions display-name mapping (counterpart)` should cover every L4D1/extra copy;
   - the map should no longer jump straight into the Easter egg.
2. **8-character mixed team**:
   - native L4D2 owns slots, L4D1 is mirrored; `FindEntityByName`, teleports, camera and positions work by counterpart;
   - same-frame bursts of `!nick` are truncated only for the current frame and recover next frame.
3. **Camera switch**:
   - `l4d2_slotmirror_camera 0`: position/teleport mirroring still works, reverse camera logic is off, and intro shared-position camera binding still runs;
   - `l4d2_slotmirror_camera 1`: the counterpart follows the camera sequence, and view/control/viewmodel are restored afterwards.
   - `l4d2_slotmirror_dual_targets 0`: neither intro camera binding nor non-intro reverse camera logic runs;
   - `l4d2_slotmirror_borrow_positions 0`: intro camera binding is off; non-intro reverse `!role` cameras are still controlled by `camera`.
4. **Borrow switch**:
   - `l4d2_slotmirror_borrow_positions 0`: borrowing is disabled; verify whether old fallback behavior returns.
5. **Pure L4D2 / pure L4D1 teams**:
   - without cross-generation counterparts, the plugin leaves native map behavior unchanged.

---

## Changelog Summary

- **1.2.18**: Windows 2155 support: gamedata Windows signatures are shared by 2243/2155 (`SetViewEntity` and `InputCancelCurrentScene` offsets wildcarded with extended patterns; unique match in both builds); Windows viewmodel fallback detects 2243/2155 layouts (`+0x1a44/+0x1acc` vs `+0x1a64/+0x1aec`) instead of using 2243 offsets on 2155.
- **1.2.17**: final audit: removed unused `g_iCameraPendingExtra` and redundant `g_iCameraExtraPlayer`, and fixed stale camera/handoff/cleanup comments; completed cvar gating — intro camera binding follows `dual_targets` + `borrow_positions` (including handoff and next-frame apply), reverse camera sessions follow `dual_targets` + `camera` (including `SetViewEntity` hold, next-frame apply, and disconnect/entity-destroyed fallbacks); a `!role` camera inside the intro window no longer falls into the reverse path; when a switch is turned off, plugin viewers/pending state are cleaned before the native `Enable` runs (avoiding a reset of the new native target); master-off, intro-end callbacks, and plugin unload also release viewers and control locks.
- **1.2.16**: fixed duplicate counting in intro cleanup logs: count viewers actually restored, deduplicate slot/known cameras, and suppress the fallback log when nothing remains.
- **1.2.15**: added owner/guest sessions for non-intro reverse `!role` cameras: owner = current alive map-role survivor, guest = current alive counterpart; owner/guest idle handoffs resolve from the current team; a `Disable` followed by no `Enable` next frame is a true end; owner disconnect/kick promotes a guest to owner or safely disables the camera; `OnEntityDestroyed` cleans destroyed camera/owner entities; intro cameras keep the old owner when it remains at its position and promote guest/safe end on owner disconnect.
- **1.2.14**: reworked the intro camera state machine: group by `m_positionEntity` instead of stale role arrays; keep the camera position role and transfer targets on handoff, recomputing extras from position next frame; hook `L4D_OnFinishIntro` / `L4D_OnReleaseSurvivorPositions` as true end events; scan and restore every camera viewer on end; lock control during handoff and release at true end, fixing stuck players and momentary attack windows; added a generation-guarded fallback cleanup timer.
- **1.2.13**: fixed player idle/takeover `SurvivorReplacement::Restore` `Disable→Enable` handoff being treated as the intro ending: defer cleanup, transfer the target and keep extra viewers on same-tick re-enable; fixed `Trying to get value for null pointer` in `Hook_SetViewEntity_Pre` when `SetViewEntity(NULL)` is called by checking `DHookIsNullParam` and redirecting null views back to the camera; added disconnect cleanup.
- **1.2.12**: generalized the shared intro-camera fix to both L4D1/L4D2 directions: handles `SetViewControl` empty-target enables and direct `!role` enables, and supports two or more survivors sharing one `point_viewcontrol_survivor`; the camera target prefers the human player of that role (or the slot owner when there is no human), the remaining same-role survivors are extra viewers managed by the plugin for `SetViewEntity` and `Disable` cleanup. This binding is not disabled by `l4d2_slotmirror_camera`.
- **1.2.11**: fixed L4D1 intro shared-position cases where only the last assigned survivor received the camera (1.2.12 generalizes it to both generations).
- **1.2.10**: map generation is now read by the plugin's own `CTerrorGameRules::GetMissionInfo` + `KeyValues::GetInt` SDKCall instead of Left4DHooks' `L4D2_GetSurvivorSetMap`, avoiding its `GetMissionInfo address not available` exception; update gamedata together with the plugin.
- **1.2.9**: `L4D2_GetSurvivorSetMap` now waits for `L4D_HasMapStarted` before reading, avoiding exceptions when Left4DHooks addresses are not ready; added `OnMapEnd` runtime cleanup so stale timers/camera state do not touch entities during map transitions.
- **1.2.8**: updated the `batch_fill` description to state it is not recommended unless necessary; documented the early unnamed-position cleanup mistake around `SurvivorName`/`targetname` in the README.
- **1.2.7**: removed the old deprecated cvar registration and config entry.
- **1.2.6**: formally renamed the plugin to "Survivor Slot Mirror"; clarified the difference between `batch_fill` and counterpart mirroring.
- **1.2.5**: added `l4d2_slotmirror_camera`; removed the deprecated finale-stage hook and `OnFinaleEscapeStart` signature; cleaned stale comments; completed Windows 2243 signatures and the viewmodel recovery fallback.
- **1.2.4**: added `l4d2_slotmirror_borrow_positions`; all unassigned/>8 counterparts and copies borrow named positions.
- **1.2.3**: same-frame selector burst truncation now lasts only the current frame and recovers next frame.
- **1.2.2**: pure native slots pass through; no mirror/batch without a counterpart; `batch_fill` off by default; fast same-frame Cancel suppression.
- **1.2.1**: camera counterpart viewing, hold on idle takeover, and cleanup on end.

---

## Video Demo

[Bilibili video demo](https://www.bilibili.com/video/BV1TMC2ziEvb/)
