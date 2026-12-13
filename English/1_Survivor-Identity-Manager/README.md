# [L4D2] Survivor Identity Manager

> **Translator's note:** Because my English is very limited, this English pack was translated entirely by DeepSeek and may differ slightly from the original meaning. Please forgive any inaccuracies.

> **Hard dependencies (group 1_)**: This plugin must be installed together with the other three plugins in the same group, otherwise it will not run or will report `Native not found`.  
> Reason: `l4d2_survivor_set_manager` must provide the `L4D2_SurvivorSet_GetEffective()` and other natives for the current map's real character index pool; `l4d2_survivor_identity_setleast` provides `L4D2_SetLeast_Run()` / `L4D2_SetLeast_IsAvailable()`, and the two are hard dependencies of each other; both `l4d2_survivor_identity_manager` and `All_round_survivor_identity_select` depend on these natives. Compilation also depends on the `l4d2_survivor_set.inc` provided by the same group.

## Problems in Other Open-Source Plugins

`l4d_survivor_identity_fix` and `survivor_chat_select` both modify the identity one frame after the survivor character is created, which causes a series of problems:

1. Writing the model makes the animation disappear (for example, when revived by a defibrillator, or when idling while controlled by a special infected).
2. In rare cases, survivors with indices 4-7 cannot leave the camera state (for example, c7m1).
3. When a player respawns from the survivor room, the survivor plays a voice line from before the identity change.
4. When taking over the identity of a newly spawned survivor, to exclude the idle-takeover case, `survivor_chat_select` uses a "mark and skip while idle" method. However, for unknown reasons, when a player's idle takeover is very fast, the mark is applied too late, so the survivor that appears after the idle takeover is treated as a newly spawned survivor and has its identity modified.

## Console Variables

| cvar | default | description |
|---|---|---|
| `l4d2_survivor_identity_manager_enabled` | `1` | Master switch for the plugin |
| `l4d2_survivor_identity_manager_debug` | `0` | Debug logging (0: off; 1: on) |

> Changing the master switch from `0` back to `1` resets identity runtime state (context stack, queue flags, engine identity flags), preventing stale state from making later idle-takeover bots miss identity and model assignment.

## 1. Plugin Positioning

Injects the survivor identity before spawn, guaranteeing that:

- the character and model are determined before spawn;
- the model is not rewritten after spawn, avoiding a rebuild of the animation state machine;
- the identity is preserved through player idle, taking over a Bot, jointeam 3, rescue closets, defibrillators, rygive revival, wipe restart, and map-change transitions;
- fake clients created by `All_round_team_manager` on Windows also receive a proper identity;
- a player joining the survivor team directly on Windows also receives a proper identity;
- Bot names follow the final character, preventing duplicate Ellis names or `(2)Ellis` actually being Coach;
- genuinely new survivors are still assigned a character by "fewest repetitions".

Compilation:

```text
Windows: 0 warnings
Linux:   0 warnings
```

---

## 2. Files

```text
l4d2_survivor_identity_manager.sp
gamedata/l4d2_survivor_identity_manager.txt
l4d2_survivor_identity_manager.smx
```

Deployment:

```text
left4dead2/addons/sourcemod/plugins/l4d2_survivor_identity_manager.smx
left4dead2/addons/sourcemod/gamedata/l4d2_survivor_identity_manager.txt
```

Disable before testing:

```text
l4d2_survivor_identity_manager
l4d2_survivor_identity_core
```

---

## 3. Identity Write Points

Normal spawn identity decisions are made in:

```text
CTerrorPlayer::SetCharacter Pre
```

The post-spawn model is completed by:

```text
CTerrorPlayer::SetCharacter Post
```

Windows has one additional fallback:

```text
All_round_team_manager NextBotCreatePlayerBot fake client
→ goes directly through CCSPlayer::ChangeTeam
→ bypasses the SetCharacter new-survivor path
```

Therefore the plugin also hooks:

```text
CCSPlayer::ChangeTeam Pre
```

and checks one frame later:

```text
no g_iNewChar
and
SetCharacter was never entered
→ assign a character via LeastCharFor and set the standard model
```

Player takeover, idle replacement, normal Linux spawns, transition restores and
ptr restores have already entered SetCharacter and are skipped, so this fallback
does not overwrite them.

---

## 4. Scenarios That Skip New-Survivor Identity Modification

### 4.1 Map Change / Level Transition

Enter:

```text
InfoChangelevel::ChangeLevelNow Post
    → g_bPendingTransition = true

New map OnMapStart
    → g_bInTransition = g_bPendingTransition
    → Already in effect before the first player spawns
```

Additional confirmation:

```text
CreateInfoTransitioningPlayers Post
RestoreTransitionedSurvivorBots Pre
    → Enter is confirmed when IsInTransition() == true
```

Exit:

```text
FillRemainingSurvivorTeamSlotsWithBots Post
RestoreTransitionedSurvivorBots Post
```

Behavior:

- during a transition, normal `SetCharacter Pre` calls are skipped;
- exception: when a player takes over a placeholder Bot during ptr restoration, the taken-over identity wins and is not skipped;
- no reassignment as a new survivor is performed;
- the engine restores the transitioning survivor's identity and model;
- every skip is logged.

Key logs:

```text
[IdentityManager] Transition pre-mark: InfoChangelevel::ChangeLevelNow
[IdentityManager] Transition enter: InfoChangelevel::ChangeLevelNow (cross-map pre-mark)
[IdentityManager] Survivor appeared during transition: ent=..., skipping identity modification
[IdentityManager] Transition exit: RestoreTransitionedSurvivorBots
```

### 4.2 Restoring PlayerSaveData (ptr) from the Previous Level

Enter:

```text
PlayerSaveData::Restore Pre
```

Behavior:

- marks `g_bSaveDataRestore[player]`;
- cancels the `g_iNewChar`/pending/jointeam records that may already have been made;
- for normal ptr restoration, `SetCharacter Pre` is skipped;
- exception: if a placeholder Bot was taken over during ptr restoration, the taken-over identity is used instead of skipping;
- for normal ptr restoration, `SetCharacter Post` is skipped as well, so that Post does not fall back to `g_iNewChar`;
- the engine restores according to the ptr's character/ModelName.

Logs:

```text
[IdentityManager] PlayerSaveData::Restore Pre: player=1 ptr=... current char=... ptr.char=... ptr.model=...
[IdentityManager] ptr restore in progress: ent=1 skipping new-survivor identity modification
[IdentityManager] ptr restore in progress: ent=1 skipping SetCharacter Post identity/model handling
[IdentityManager] PlayerSaveData::Restore Post: player=1 current char=... current model=...
```

### 4.3 Taking Over a Placeholder Bot During ptr Restoration

If a player takes over a placeholder Bot during ptr restoration:

```text
TakeOverBot Pre
    → Record the character/model of the Bot being taken over
```

`SetCharacter Pre` prefers the taken-over identity instead of skipping outright:

```text
[IdentityManager] Taking over Bot during ptr restore: ent=... keeping taken-over identity=5(Zoey)
[IdentityManager] Taking over during ptr restore: ent=... using taken-over identity=5(Zoey)
```

**Important when `l4d2_transition_wrest_fix` is not installed:**

The engine lets the first connecting player take over a placeholder Bot only inside
`RestoreTransitionedSurvivorBots`, while `g_bInTransition` is still true. If the
"skip during transition" check runs first, the recorded `g_bPtrHandoff` is discarded
and the player falls back to the engine's default character.

The current order is therefore:

```text
handle g_bSaveDataRestore + g_bPtrHandoff first
then handle g_bInTransition
```

`SetCharacter Post` also has a final fallback that writes the taken-over identity back,
covering the case where the takeover happens after the last `SetCharacter` call.

This is to avoid:

```text
ptr restore turning the player into the default Nick
    → The placeholder Bot's Zoey identity is lost
```

### 4.4 Rescue Closet

Enter:

```text
CSurvivorRescue::InputRescue Pre
```

Via:

```text
CSurvivorRescue::GetSurvivor
```

obtain the target survivor and save its character/model.

`SetCharacter Pre` uses the saved identity inside `InputRescue`.

Logs:

```text
[IdentityManager] InputRescue Pre: rescueEnt=... target=... alive=0 char=...
[IdentityManager] Rescue closet: ent=... keeping identity=... model=...
[IdentityManager] InputRescue Post: ...
```

The pending state for this operation is cleared on exit.

### 4.5 rygive / RoundRespawn

Enter:

```text
CTerrorPlayer::RoundRespawn Pre
```

Save the current character/model.

`SetCharacter Pre` restores the saved identity inside RoundRespawn.

Logs:

```text
[IdentityManager] RoundRespawn Pre: ent=... saved identity=...
[IdentityManager] RoundRespawn keeping identity: ent=... identity=... model=...
[IdentityManager] RoundRespawn Post: ent=...
```

### 4.6 Defibrillator

Enter:

```text
CTerrorPlayer::OnRevivedByDefibrillator Pre
```

Set:

```text
g_bReviveSkip[client] = true
```

to skip the identity modification in this `SetCharacter` call.

Logs:

```text
[IdentityManager] Defibrillator revival: ent=..., skipping the next identity modification
[IdentityManager] During revival: ent=..., skipping this identity modification
```

### 4.7 Normal Incapacitation Recovery: Do Not Skip

`CTerrorPlayer::OnRevived` is the state transition from incapacitated → helped up.
It does not respawn the player and does not trigger a new spawn.

Therefore an identity skip must never be set here:

```text
[IdentityManager] Normal revival: ent=... no player spawn, not setting an identity skip
```

Setting `g_bReviveSkip` here would pollute the next real spawn; that has been removed.

---

## 5. Genuinely New Survivors

Only when the spawn is not intercepted by any of the above contexts is the following executed:

```text
DecideNewSurvivor
    → LeastCharFor
    → SetCharacter Pre writes
```

Rules:

- the current `survivor_set` index pool;
- count repetitions currently in the game;
- prefer the character with the fewest repetitions;
- ties are broken by index pool order;
- the new survivor's default model is filled in by `DefaultModelForIndex`.

The new-survivor path no longer pre-seeds a default pending:
`SetCharacter Post` fills in the default model when needed,
avoiding a pending entry that nobody consumes.

---

## 6. pending Model Lifecycle

pending serves exactly one handover/spawn:

```text
jointeam 3
player/Bot handover
rescue closet
RoundRespawn
```

Cleanup points:

- `PopCtx` handover ends;
- `RoundRespawn Post`;
- `InputRescue Post`;
- `PlayerSaveData::Restore` cancellation;
- expiry cleanup (event-driven, no timers used).

Logs:

```text
[IdentityManager] Context ended, clearing pending: ...
[IdentityManager] ptr restore clearing pending: ...
[IdentityManager] Clearing expired pending model: ...
```

---

## 7. Reverse-Engineering Conclusions from This Round

### 7.1 The ptr Concept

`ptr` is a `PlayerSaveData*`
that points to the previous level's survivor data saved by the engine:

```text
character
ModelName
teamNumber
userID
last weapon/ammo
```

The engine executes the following on wipe restart/transition:

```text
PlayerSaveData::Restore(PlayerSaveData* this, CTerrorPlayer* player)
```

writing the identity/equipment stored in the ptr back to the player.

Players that have a ptr trigger an additional restore/spawn;
extra survivors without a ptr do not trigger this path,
so they should normally go through the new-survivor least-repetition logic.

### 7.2 Four Precise Paths

| Scenario | Precise entry point |
|---|---|
| Map-change transition | `InfoChangelevel::ChangeLevelNow` / `RestoreTransitionedSurvivorBots` |
| Previous-level save restore | `PlayerSaveData::Restore` |
| Rescue closet | `CSurvivorRescue::InputRescue` |
| rygive / round respawn | `CTerrorPlayer::RoundRespawn` |
| Defibrillator | `CTerrorPlayer::OnRevivedByDefibrillator` |
| Normal incapacitation recovery | `CTerrorPlayer::OnRevived` (no skip) |
| Unified identity write | `CTerrorPlayer::SetCharacter` |

### 7.3 When the ptr Is the Same

If the log shows:

```text
PlayerSaveData::Restore Pre: player=4 ptr=247494432
PlayerSaveData::Restore Pre: player=5 ptr=247494432
```

it means two players received the same ptr.

This is not something the SetCharacter logic can fix;
you need to look at the `character` / `ModelName` inside the ptr:

- if `ptr.char` itself is the wrong character, the ptr must be corrected;
- if `ptr.char` is correct but the final character differs, there is still a post-write path.

### 7.4 Two Francises

Per the final decision:

```text
Never change the player's identity
```

So if the previous round had two Francises, two Francises are kept after the restore,
and no de-duplication is performed at the ptr/RoundRespawn/SetCharacter stage.

---

## 8. Known Caveats

1. **Do not set a skip in the normal `OnRevived`**; it has no player spawn.
2. **Do not let Post fall back to writing `g_iNewChar` during ptr restoration**.
3. **When taking over a placeholder Bot during ptr restoration, the taken-over identity takes priority over the ptr**.
4. **During a transition, normal SetCharacter calls are skipped**; however, **taking over a placeholder Bot during ptr restoration is an exception: the taken-over identity wins**.
5. **Do not use timers for self-healing**; cleanup is attached to precise events and context end points.
6. **Models are written only before spawn / within a context**, never rewritten after spawn.

---


---

### 8.5 Inlined ReplaceWithBot on Windows

Windows' `CTerrorPlayer::ChangeTeam` does not call `ReplaceWithBot`,
but inlines the code of `ReplaceWithBot` directly into `ChangeTeam`.

Therefore, on Windows, hooking only `ReplaceWithBot` will not catch the player idle flow,
so the plugin additionally creates:

```text
CTerrorPlayer::ChangeTeam Pre
CTerrorPlayer::ChangeTeam Post
```

Created on Windows only; not created on Linux.

Behavior:

- the player is currently on the survivor team;
- the target team is not survivor;
- there is no jointeam3 record;
- there is no nested context;
- record the current character/model and push it onto the handover stack.

Logs:

```text
[IdentityManager] ChangeTeam(Windows): client=... team=... identity=... → the new bot will use this identity
```

2243 Windows signature:

```text
\x55\x8B\xEC\x81\xEC\xA4\x03\x00\x00
```

---

### 8.6 Windows Signatures

The 2243 gamedata has been completed:

- `CTerrorPlayer::ChangeTeam`
- `CTerrorPlayer::ReplaceWithBot`
- `CTerrorPlayer::TakeOverBot`
- `CTerrorPlayer::HandleCommand_JoinTeam`
- `CSurvivorRescue::InputRescue`
- `CSurvivorRescue::GetSurvivor`
- `CTerrorPlayer::RoundRespawn`
- `CTerrorPlayer::OnRevived`
- `CTerrorPlayer::OnRevivedByDefibrillator`
- `PlayerSaveData::Restore`
- `InfoChangelevel::ChangeLevelNow`
- `CreateInfoTransitioningPlayers`
- `FillRemainingSurvivorTeamSlotsWithBots`
- `RestoreTransitionedSurvivorBots`
- `CDirectorMusicBanks::OnRoundStart`
- `CDirector::IsInTransition`
- `CTerrorGameRules::GetMissionInfo`
- `KeyValues::GetInt`
- `KeyValues::GetString`

`CSurvivorRescue::GetSurvivor` uses SDKCall on Windows;
the source also keeps the `m_survivor` netprop fallback.

---

## 9. Backup

Current version:

```text
compiled/l4d2_survivor_identity_manager/full-feature-version/
```

Contains:

```text
l4d2_survivor_identity_manager.sp
l4d2_survivor_identity_manager.txt
l4d2_survivor_identity_manager.smx
README.md
```

## Translations

left4dead2/addons/sourcemod/translations/l4d2_survivor_identity_manager.phrases.txt

Supports Simplified Chinese (chi), Traditional Chinese (zho), English (en), and Japanese (jp).

## Client Limitations and `l4d2_survivor_identity_manager_setleast_l4d1_home`

- On the client the map is still L4D1, which means L4D1 characters whose index has become 4-7 will not be displayed in the client's Tab bar (because indices 4-7 were originally reserved for the DLC1 Guardian team, and the Guardians are prevented from occupying the client's Tab display).
- On L4D1 maps, the client's arm model can only be an L4D1 character model; only the server has modified the character read, and the client does not know about it — these are all client-side limitations that a server plugin cannot solve.
- At the same time, some third-party map scripts use the character index as a criterion. For example, Contra assigns skills to players whose index is 0-3; if the server has modified the character read, the skills that were meant for L4D1 characters would be given to L4D2 characters.
- Therefore, the `l4d2_survivor_identity_manager_setleast_l4d1_home` cvar must be used with care: if you care about the presentation experience and do not want L4D2 characters to steal the home turf of L4D1 characters on L4D1 maps, you can set `l4d2_survivor_identity_manager_setleast_l4d1_home` to `1` on official maps; in all other cases, setting it to `0` is not recommended.

## Video Demo

[Bilibili video demo](https://www.bilibili.com/video/BV1JWC2zxEmi/)
