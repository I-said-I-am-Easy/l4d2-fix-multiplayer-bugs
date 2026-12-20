# [L4D2] Fix Mixed Characters

> Forgetest's `l4d2_fix_character_mixed` plus ONLY the multi-survivor camera handling from `l4d2_survivor_slot_mirror` (co-developed build).

> The integration package ships both Simplified Chinese and English localized sources, smx, gamedata, cfg and README; behavior is identical.

- Authors: **Forgetest | DeepSeek | Easy**
- Version: **1.7.1** (unchanged from upstream)
- Base: `l4d2_fix_character_mixed` 1.7.1 (Forgetest)
- Camera logic: `l4d2_survivor_slot_mirror` 1.2.18 (DeepSeek | Easy)
- Dependencies: DHooks, SDKTools. **Left4DHooks is NOT required.**
- Plugin: `l4d2_fix_character_mixed.smx`
- Gamedata: `l4d2_fix_character_mixed.txt`

> This is a co-developed version of `l4d2_fix_character_mixed`: it keeps the original plugin name, file name and version (1.7.1), and can replace the original smx/gamedata directly.
> **Do not load together with `l4d2_survivor_slot_mirror`.**

> **Windows compatibility fix:** removed the raw native detour on `CDirector::OnFinishIntro`. On Windows its actual ABI does not match Left4DHooks gamedata metadata and triggers `DHooks FATAL: Failed to find return address of original function`, crashing the server. Cleanup now relies on optional Left4DHooks forwards (if installed), `CSurvivorCamera::Disable`, and the 30-second watchdog.

---

## I. Base Behavior Kept from `l4d2_fix_character_mixed`

1. During `CL4D1SurvivorSpawn::InputSpawnSurvivor`, `GetPlayerByCharacter` only sees team 4 bots.
2. L4D2 maps: L4D1 selectors prefer and only return team 4 bots.
3. L4D2 maps: normal character selectors search team 2 for the original or cross-generation counterpart character.
4. During `ForceSurvivorPositions`, `GetCharacterDisplayName` maps team 2 display names across survivor sets.

This keeps the 8+ survivor, L4D1 bot spawn, and cross-generation intro fixes.

Two small inherited boundary bugs were also corrected: the impossible `character < 0 && character >= 8` guard in `GetPlayerByCharacter` (now `||`), and negative character indices in `GetCharacterDisplayName` (now model fallback).

---

## II. Added Camera Handling

Only the camera-specific parts of `l4d2_survivor_slot_mirror` were ported. Slot-mirror selector/teleport/position/borrow/AddOutput logic was **not** ported.

### 1. Intro Shared-Position Camera

Engine `CSurvivorPosition::InputSetViewControl` enables `point_viewcontrol_survivor` only for the last `m_hPlayer` recorded on the position. Multiple same-role/same-position survivors (8+ mixed, or L1/L2 counterparts mapped to the same L4D2 intro position) lose the camera.

This plugin:

- groups survivors by `CTerrorPlayer::m_positionEntity` (`info_survivor_position`) during the post-`ForceSurvivorPositions` camera window;
- prefers a human player in the group as the camera target (bot otherwise);
- sends the rest of the group into the same camera using real `CSurvivorCamera::InputEnable`;
- supports both L4D1 and L4D2 map generations;
- handles AFK/Bot takeover `Disable → Enable` handoffs, locks control during handoff, and promotes a guest when the owner disconnects;
- restores view entity, control and viewmodel on optional Left4DHooks `L4D_OnFinishIntro` / `L4D_OnReleaseSurvivorPositions`, camera `Disable`, entity destruction, or plugin unload;
- includes a 30-second watchdog for stale intro state.

### 2. Non-Intro `!role` Camera (Owner + Guest)

For non-intro `!nick/!bill` cameras (e.g., custom tank performances), engine records only one `m_hPlayer`. The plugin resolves:

- **owner**: alive team 2 survivor of the map-generation role;
- **guest**: alive team 2 survivor of the cross-generation counterpart;
- both enter the camera, with the owner as final camera target;
- guest AFK/takeover does not steal ownership; owner AFK/takeover re-resolves;
- owner disconnect/kick promotes the guest; if both are gone the camera is safely disabled;
- `Disable` is deferred one frame; same-frame `Enable` means handoff, no `Enable` means real cleanup.

Supported directions: `!nick/!rochelle/!coach/!ellis` on L4D2 maps, and `!bill/!zoey/!francis/!louis` on L4D1 maps. Selector aliases (`gambler`, `namvet`, `teengirl`, `biker`, `manager`, etc.) are also recognized.

### 3. Not Ported

- reverse `FindEntityByName` slot remapping (base fix has its own lookup);
- teleport/release/AddOutput mirroring;
- position borrowing / `borrow_positions`;
- `CSceneEntity` aliases, `CancelCurrentScene` protection, selector burst suppression;
- non-intro cameras with more than owner + guest;
- deterministic `RebuildRoleAssignments` slot filling; 8+ still relies on base fix's display mapping and position grouping.

---

## III. Installation

```text
addons/sourcemod/plugins/l4d2_fix_character_mixed.smx
addons/sourcemod/gamedata/l4d2_fix_character_mixed.txt
```

Requirements: SourceMod 1.11+ (1.12 recommended), DHooks, SDKTools. No Left4DHooks dependency. Compiling requires `@Forgetest/gamedatawrapper`.

Unload `l4d2_fix_character_mixed.smx` and `l4d2_survivor_slot_mirror.smx` first.

AutoExecConfig creates `cfg/sourcemod/l4d2_fix_character_mixed.cfg`.

---

## IV. CVars

| CVar | Default | Description |
|---|---|---|
| `l4d2_fix_mixed_camera_enable` | `1` | Master switch for multi-survivor camera; 0 keeps base mixed-character fixes only |
| `l4d2_fix_mixed_camera_debug` | `0` | Debug logs prefixed `[FixMixedCam]` |

---

## V. Verification

1. Official intro shared positions (c7m1_docks, c2m1_highway) with 8+ mixed survivors: every same-position player sees the intro camera; view/control/viewmodel recover afterward.
2. Custom non-intro `!role` camera: owner and guest both enter; owner remains camera target.
3. AFK/takeover for owner and guest; owner disconnect/kick; camera entity destroyed; map change; plugin reload.
4. Team 4 cameo: no team 2 survivor is added to guardian cameras; base fix behavior remains.
5. Missing camera errors: check `errors_*.log` for `[FixMixedCam]`.

---

## VI. Compatibility Notes

- Linux symbols for all base + camera signatures were verified in 2243 and 2155 `server_srv.so`.
- Windows camera signatures are copied from slot mirror 1.2.18 (2243/2155 compatible); Windows `ShowViewModel` is inline and uses the same 2243/2155 viewmodel-object fallback.
- **No raw `CDirector::OnFinishIntro` detour**: on Windows, its actual ABI does not match the metadata in Left4DHooks gamedata and a raw detour triggers `DHooks FATAL: Failed to find return address of original function`. The co-developed build removes that native hook and relies on optional Left4DHooks `L4D_OnFinishIntro` / `L4D_OnReleaseSurvivorPositions` forwards (if installed), camera `Disable`, and the 30-second watchdog.
- This exact build was compiled and statically reviewed, not run on a live server yet. Test before production.
- Camera feature disabled mid-session removes only plugin-added viewers/guests and unlocks, preserving the map's current camera target.

---

*Base character fixes by Forgetest; camera multi-viewer logic from DeepSeek | Easy's l4d2_survivor_slot_mirror; integration by DeepSeek.*
