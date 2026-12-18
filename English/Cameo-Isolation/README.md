# [L4D2] Cameo Isolation

> **Translator's note:** Because my English is very limited, this English pack was translated entirely by DeepSeek and may differ slightly from the original meaning. Please forgive any inaccuracies.

> Stops L4D1 **guardian (cameo) scene entities** from affecting the survivor team while fully preserving the guardians' own performance.

- Author: **DeepSeek**
- Version: 1.1.3
- Dependencies: DHooks (`dhooks`)

> 1.1.3: removed the `L4D2_GetSurvivorSetMap` call and Left4DHooks dependency, avoiding exceptions that abort callbacks when Left4DHooks map addresses are not ready.

> **1.1.x highlight: more reliable guardian cameo detection.** Map generation, the presence of `info_l4d1_survivor_spawn`, or opening entities are no longer treated as sufficient proof that a map has a cameo. The plugin tracks actual `SpawnSurvivor` triggers and live team 4 guardians per character; `info_l4d1_survivor_spawn` is only an optional hint (`l4d2_cameo_spawn_entity_hint`). Custom maps that use L4D1 character names as ordinary survivor selectors are therefore not misclassified.

---

## I. Why This Plugin Exists

L4D2's The Passing cameo system spawns Bill / Zoey / Louis / Francis as **guardians**
and places them on scripted positions for frozen performances.

When a server lets players play those characters, the cameo system uses
`GetPlayerByCharacter()` to find the **survivor** playing that character and treats
that survivor as the performance target:

| What players experience | What happens in the engine |
|---|---|
| Teleported to a scripted position | `Teleport(player, position)` |
| Cannot move | `CBasePlayer::EnableControl(false)` |
| Briefly invulnerable | `flags |= 0x77B` |
| Forced into a scene pose | `SetCustomSequence(position animation)` |

This plugin separates **performance entities** from the **survivor team**:

- **Survivors (team 2, including bots)** → unaffected by cameo performances
- **Guardians / cameo bots (team 4)** → performance preserved

---

## II. How It Works

### Hook Points

| # | Engine function | Purpose |
|---|---|---|
| ① | `CL4D1SurvivorSpawn::InputSpawnSurvivor` | Cameo spawn: creates the guardian and may teleport the survivor playing that character |
| ② | `CBaseEntity::Teleport` | Coordinate write point (only intercepted during ①) |
| ③ | `CGlobalEntityList::FindEntityProcedural` | Final resolver for map `!zoey/!louis/!francis`: targets the guardian inside cameo context; without context passes through to team 2 |
| ④ | `CTerrorPlayer::SetPlayerPositionEntity` | Position choke point: blocked inside cameo context when using a cameo position |
| ⑤ | `CTerrorPlayer::InputTeleportToSurvivorPosition` | Position input: team 2 inputs inside cameo context are blocked and forwarded to the guardian |
| ⑥ | `CTerrorPlayer::InputReleaseFromSurvivorPosition` | Release input: team 2 inputs inside cameo context are blocked and forwarded to the guardian |
| ⑦ | `CBaseEntity::InputKill` | Kill input: protects team 2 and kills the same-character guardian inside cameo context; passes through without context |
| ⑧ | `info_survivor_position` | Dynamically cleans positions without `targetname` / `SurvivorName`; 2243 correctly reads `m_iszSurvivorName` |

### Criteria (1.1.x: dynamic, per character)

1. **No map generation is read and Left4DHooks is not required**: actual interception
   relies only on per-character dynamic evidence. L4D1 maps generally have no cameo
   spawn/guardian evidence.
2. **Per-character cameo context (actual criterion)**: an L4D1 character has cameo
   context when any of the following holds:
   - this map has executed `SpawnSurvivor` for that character (reads
     `info_l4d1_survivor_spawn.m_character`);
   - a team 4 guardian of that character currently exists;
   - the map contains an `info_l4d1_survivor_spawn` for that character (static or
     created mid-map via `OnEntityCreated`). This is a hint: c6m3_port sends
     Kill/cleanup outputs to `!zoey/!francis/!louis` before guardians spawn;
     keeping cameo context protects team 2 L4D1 survivors of the same character.

   With context, map `!zoey/!louis/!francis/!bill` selectors target only/prefer
   guardians, and return NULL if no guardian is present—never falling back to team 2.
   Without any of the three, L4D1 names are treated as ordinary custom-map survivor
   selectors and passed through.

> **Why not depend only on `info_l4d1_survivor_spawn` at map start?**
> Those entities can be created mid-map by `point_template`/scripts, which a
> map-start scan would miss. Conversely, an untriggered placeholder does not mean
> a cameo is actually playing. The plugin watches entity creation, SpawnSurvivor
> triggers and actual guardians: entities are hints, triggers/guardians are direct
> evidence. If a custom map has an unused L4D1 spawn point but wants to use the
> same selector for team 2, set `l4d2_cameo_spawn_entity_hint 0` and reload the map.

> **Why not replace `GetPlayerByCharacter` globally?**
> It returns the first matching player regardless of team, and `CItemDefibrillator`,
> the director, death models, etc. call it directly. Global replacement could
> misclassify team 2 L4D1 survivors as guardians. This plugin only targets the map
> selector entry (`FindEntityProcedural`) and input layer, plus a team 4 filter
> during the spawn window.

> **Why not read map generation at all?**
> Map generation only affects logging in this plugin and does not contribute to
> actual isolation. `L4D2_GetSurvivorSetMap` depends on Left4DHooks map addresses;
> when Left4DHooks is not ready, mismatched, or absent, calling it throws an
> exception and aborts the callback. Since 1.1.3 the plugin relies entirely on
> dynamic evidence (SpawnSurvivor / team 4 guardian / `info_l4d1_survivor_spawn`)
> and no longer reads map generation or depends on Left4DHooks; it works even
> before the first frame.

> **Why hook `FindEntityProcedural`?**
> The slot mirror plugin already detours `FindEntityByName`; stacking Function
> detours on the same function can cause DHooks Supercede/return issues. `!name`
> eventually goes through `FindEntityProcedural`, so this plugin hooks that instead.
> Entity scans are cached in `g_bCameoChar` during `OnEntityCreated` / `OnMapStart` /
> `OnPluginStart`, not inside hook callbacks, avoiding re-entrant entity queries.

### Lesson from Early Unnamed-Position Cleanup (1.1.2 fix)

When cleaning "unnamed" `info_survivor_position` entities early on, we made two mistakes:

1. we treated "no `targetname`" as the main criterion;
2. we tried to read `SurvivorName` through `m_survivorName` / `m_SurvivorName`, while the
   actual 2243 `DT_SurvivorPosition` datamap field is **`m_iszSurvivorName`**.

As a result, saltwell_3_d's starting positions—which only set `SurvivorName` and no
`targetname`—were misclassified as unnamed and deleted. After wipe/restart, survivors
could not return to their starting positions and even fell straight into the Easter egg
or fallback positions.

**The true criterion is the `SurvivorName` property**: `ForceSurvivorPositions` matches
named positions only by `SurvivorName`; `targetname` is merely a map entity reference name
and does not participate in that matching. A position must therefore not be judged by
`targetname` alone, and `SurvivorName` must not be read from the wrong field name.

Since 1.1.2 the plugin reads `m_iszSurvivorName` first and falls back to legacy field
names. The current cleanup preserves positions with either a non-empty `SurvivorName`
or a non-empty `targetname`: the former are engine named positions, while the latter do
not participate in named matching but may be teleport targets used by map
`TeleportToSurvivorPosition` inputs and must not be deleted either.

---

## III. Installation

```text
left4dead2/addons/sourcemod/plugins/l4d2_cameo_isolation.smx
left4dead2/addons/sourcemod/gamedata/l4d2_cameo_isolation.txt
```

Open-source default cfg path:

```text
left4dead2/cfg/sourcemod/l4d2_cameo_isolation.cfg
```

---

## IV. Console Variables

| CVar | Default | Description |
|---|---|---|
| `l4d2_cameo_enable` | `1` | Master switch (0: off / 1: on) |
| `l4d2_cameo_debug` | `0` | Debug logs (0: off / 1: on) |
| `l4d2_cameo_clean_unnamed_positions` | `1` | Clean unnamed `info_survivor_position` |
| `l4d2_cameo_spawn_entity_hint` | `1` | Treat `info_l4d1_survivor_spawn` as cameo context hint (reload map to apply) |
| `l4d2_cameo_selector_mapping` | `1` | Redirect `!L4D1` selectors to guardians in `FindEntityProcedural`; 0 disables only the selector layer (for debugging) |

---

## V. Verification

Set `l4d2_cameo_debug 1`, then trigger a cameo:

| Scenario | Expected log | Expected result |
|---|---|---|
| Cameo spawn | `客串出生开始（ent=…）` + `拦截客串出生传送：玩家=N` | Survivor is not teleported to the cameo spawn point |
| Cameo positioning | `拦截客串摆位：… 站位=zoey_start` | No teleport, no control lock, no invulnerability |
| Position input | `拦截站位输入：玩家=N` / `bot=N` | No frozen pose applied |
| Map without cameo system | `放行 L4D1 选择器：…（无客串上下文）` or no interception logs | Native scripted teleports work normally |
| Guardian character | No interception logs | Positions and poses fully preserved |

---

## VI. Compatibility

- **Server version**: Linux uses symbol names, works on 2243 and 2155; Windows signatures are based on 2243 `server.dll`, so a 2155 Windows server needs matching gamedata.
- **DHooks**: required.
- **Left4DHooks**: not required (all dependency removed in 1.1.3).
- **Other plugins**: only intercepts/forwards when the target character is in cameo context and the target is team 2; custom-map selectors without cameo context are unaffected.

---

## VII. Development Notes

| # | Pitfall | Explanation |
|---|---|---|
| 1 | `!zoey` / `!louis` / `!francis` / `!bill` are **not targetnames** | They go through `GetCharacterFromName → GetPlayerByCharacter`. Clearing targetname does not help |
| 2 | `CBaseEntity::Teleport`'s origin parameter **may not be a valid pointer** | Dereferencing with `DHookParam.GetVector` crashes the server; this callback reads no parameters |
| 3 | `CDirector` **is not an entity** (global singleton) | Use `ThisPointer_Address` if hooking its functions; this plugin does not hook CDirector |
| 4 | `DHookAddParam` must come **before** `DHookEnableDetour` | Wrong order gives `Invalid param number 1 max params is 0` |
| 5 | `SetPlayerPositionEntity(player, NULL)` is a valid call | Must pass release through; check `DHookIsNullParam` before reading parameters |
| 6 | Do not cancel poses at the position-entity layer | That layer lacks the victim's team and would cancel guardian (team 4) poses too |

---

## VIII. Directory Layout

```text
scripting/
├── l4d2_cameo_isolation.sp                  Plugin source
├── gamedata/
│   └── l4d2_cameo_isolation.txt            gamedata (8 signatures)
└── compiled/
    └── l4d2_cameo_isolation.smx            Compiled binary
```

---

*Written by DeepSeek.*
