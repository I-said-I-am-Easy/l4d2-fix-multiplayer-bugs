# All-Round Team Manager

> [!WARNING]
> This plugin creates a persistent file at `addons/sourcemod/data/All_round_team_restore.txt` to record player team information across maps. Pay close attention!
>
> If you run multiple servers on one machine and use hard links for some files to save space, **never** let this persistent file be created in a folder that participates in hard links!
>
> If your `data` directory really must use hard links, change the path after `#define RESTORE_FILE` in the source and put the persistent file in a folder that is convenient for you. **That folder itself must never participate in hard links!**
>
> **Since 1.0.20:** Every plugin load (`OnPluginStart`, including server startup loads and late loads/hot reloads while a map is running) automatically deletes any existing `All_round_team_restore.txt`, preventing leftover records from the previous server lifecycle from being treated as the new round's returning players and making the first connecting player wait in vain. Normal chapter/map transitions do not re-run `OnPluginStart`; the file is still read and deleted by the next map's `OnMapStart`, so returning-player restoration is unaffected. The earlier 1.0.1 behavior only cleaned up on the server's first load and kept the file on hot reload.

> **Translator's note:** Because my English is very limited, this English pack was translated entirely by DeepSeek and may differ slightly from the original meaning. Please forgive any inaccuracies.

> All-round campaign server team management

Plugin file: `All_round_team_manager.smx` Source: `All_round_team_manager.sp` gamedata: `All_round_team_manager.txt`

Current version: **1.0.24**

## Supported Environment

- Game: Left 4 Dead 2 dedicated server (Windows / Linux)
- Version: **2243** verified (all Windows signatures were verified for a unique match in the 2243 `server.dll`); Linux uses symbol names
- SourceMod: **1.11+** (1.12 recommended; DHooks is required, and SM 1.11+ usually ships with it — if `sm exts list` does not list dhooks, install it separately)
- MetaMod:Source: **1.11+**

## Plugin Dependencies

| Plugin | Purpose | Required |
|---|---|---|
| `left4dhooks` | `L4D_*` natives and `L4D2_OnSavingEntities` forwarding | Required |

## Load Order

Load `left4dhooks` first, then this plugin; no Block Auto Idle native is required.

## Installation

| Platform | Plugin | gamedata |
|---|---|---|
| Windows / Linux | `left4dead2/addons/sourcemod/plugins/All_round_team_manager.smx` | `left4dead2/addons/sourcemod/gamedata/All_round_team_manager.txt` |

By default the config file is generated at `left4dead2/cfg/sourcemod/All_round_team_manager.cfg` (the standard SourceMod path); the translation file is at `left4dead2/addons/sourcemod/translations/All_round_team_manager.phrases.txt`.

## Main Features

- Survivor / infected / spectator player-count limits and automatic correction of team caps under `All_round_server_max_players`;
- `sm_away` / `sm_join` / `sm_join2` / `sm_join3` / `sm_timer` commands and `jointeam` interception;
- Dynamic Bot management (create / revive / kick Bots) and equipment distribution by slot settings or average primary-weapon quality;
- Returning-player team recording and restoration across maps (SteamID / IP), covering both chapter-end and map-change scenarios; during restoration the start safe area is validated from NavArea `SPAWN_CHECKPOINT` / `SPAWN_PLAYER_START` attributes, leaving survivors are teleported directly to the validated `PLAYER_START + CHECKPOINT` NavArea, and restrictions are lifted immediately when the start is invalid or survivors have left;
- **Initial spectator view on first join**: a player first placed in spectators gets a one-time ROAMING view timed to the opening sequence — if a living survivor exists, follow that target; if no survivor is alive, clear the engine's forced observer state and teleport to the survivor spawn point (prefer a general `info_survivor_position`, filtered by `GameMode` and nav checkpoint areas, then fall back to `info_player_start`); ordinary idling (2→1) does not trigger it;
- **Startup Bot bootstrap when no survivor exists**: when the first real player fully connects / before the initial spectator view, if there are no survivors on the field, `SpawnCheck` is called to create Bots; this does not check `All_round_automatic_faction` and does not filter game modes, and it works whether the first player ends up in spectators/infected/survivors; **it is never called during a level transition or while the engine is restoring the previous map's Bots**; the returning-player phase keeps its existing Bot filling; at most once per map and still gated by the `All_round_auto_faction_enable` master switch;
- **Automatic idle for returning idlers at chapter end**: once the engine restores a returning player recorded as an idler to the survivor team, the plugin automatically converts them back to idle;
- AFK auto-move to spectators and AFK timeout kicking (admins exempt / admins included, configurable);
- Diagnostic commands: `sm_collstate` (always prints) and `sm_afk_state` (controlled by `All_round_debug_log`).

### Safe-area validation and leave interception during returning-player restoration (v1.0.19 fix)

**Bugs fixed**

- Symptom: with `All_round_old_process_calm_time=45`, returning players were still not fully connected, yet survivors could already leave the safe area; after leaving, `go_away_from_keyboard` did not work (`jointeam` / `sm_join*` were also still blocked).
- Cause 1: the old implementation judged a bad start purely by a **global frequency heuristic** ("the leave event fired again within 0.5 seconds after a teleport"). When multiple survivors/Bots left one after another, a normal map was misclassified as "start has no safe area", so leaving stopped being intercepted; however, `IsOldPhaseRestrictionActive()` was still true, so `go_away_from_keyboard`, `jointeam` and sm commands remained blocked until `calm_time` elapsed or `check_time` ended the returning-player phase.
- Cause 2: `L4D_HasAnySurvivorLeftSafeArea()` was only used for the chat hint; it never lifted returning-player restrictions when survivors truly left the safe area or the start was invalid, and the first-frame sample did not handle it either.
- Cause 3: the old teleport used `warp_to_start_area`; its underlying `GetPlayerSpawnPosition()` does not validate `SPAWN_CHECKPOINT` for mode-specific positions / fallback paths, so it could warp survivors to a NavArea with only `PLAYER_START` or no CHECKPOINT at all. The engine then still considered them outside the safe area, the callback fired again, and high-frequency / per-frame meaningless teleports followed.

**New approach (v1.0.19)**

- The engine's `SurvivorsInSafeArea` only checks whether a living survivor's `LastKnownArea` has `SPAWN_CHECKPOINT`; `SPAWN_PLAYER_START` only marks the "round spawn point" and does not make an area safe by itself. The plugin validates the start from the same Nav attributes:
  1. once Nav is ready, scan the whole map once for an initial safe area carrying both `PLAYER_START + CHECKPOINT` and cache it as the teleport target;
  2. if the map has no such combination, use a `SPAWN_CHECKPOINT` start area confirmed from living survivors at spawn as the target;
  3. while no living survivor exists after map start, keep validation pending without a map-start timeout; once the first living survivor (player/Bot) appears, wait at most 3 seconds for the Nav check. Invalid start, missing Nav natives, or timeout → treat the start as unenforceable, lift all returning-player restrictions immediately, and let players through.
- When a survivor tries to leave the safe area, `TeleportEntity` directly to the cached NavArea center (Z +18, velocity zeroed) and return `Plugin_Handled`; `warp_to_start_area` is no longer used, so survivors are not sent to a `PLAYER_START`-only NavArea.
- While Nav validation is pending, return `Plugin_Handled` and wait without teleporting to an undetermined target; once the target is known, the next callback performs the teleport.
- When the start is invalid, or the engine confirms survivors have left the safe area, `LiftOldPhaseRestrictions()` is called immediately: `calm_time` no longer restricts `go_away_from_keyboard`, `jointeam`, `sm_join*`, etc.; the returning-player phase itself continues until all players finish or `check_time` ends it.
- The old "teleport frequency" fallback is completely removed: `WARP_RETRIGGER_*`, `g_bWarpedThisPhase`, `g_fLastWarpTime`, per-client warp timestamp/retry arrays, `WarpToStartArea()`, the `rapidRetrigger` check, etc. Only the safety valve "engine confirms someone left → lift restrictions" remains.
- Mixed spawn points: if some spawn points are outside the safe area, the engine still fires the leave callback for survivors outside; the plugin pulls them back to the validated `CHECKPOINT` start area, and if no target is available it lifts restrictions immediately.

### Returning-player persistence-file cleanup (v1.0.20)

- Whenever the plugin loads and runs `OnPluginStart`, delete `addons/sourcemod/data/All_round_team_restore.txt` if it exists; this no longer distinguishes a server startup load from a late load/hot reload (the old `!g_bLateLoad` restriction is removed);
- Logs:
  - `Plugin load (server start load): removed returning-player persistence file ...`
  - `Plugin load (late load/reload): removed returning-player persistence file ...`
- Normal chapter/map transitions do not re-run `OnPluginStart`; the file is still read and deleted by the next map's `OnMapStart` → `LoadOldPlayersFromFile()`, so returning-player restoration is unaffected;
- Purpose: the old policy only cleaned up on the first load and kept the file on hot reload, so records from the previous server lifecycle could still be treated as this round's returning players; a mid-map hot reload has no cross-map persistence data to restore anyway.

> Edge case: if an administrator reloads/loads the plugin exactly during a map transition, a legitimate pending restore file is also deleted; this is the accepted tradeoff of "always clean up in OnPluginStart".

### Local listen-server empty coop, SteamID capture and chapter-end scenario (v1.0.21)

- **Problem:** when `L4D2_OnSavingEntities` fires with a valid `info_changelevel` (the engine explicitly marks a completed chapter) but no real players are captured at that instant (a local listen-server host is briefly not in game, the host returns to the lobby/restarts, or SteamID authentication is not settled yet), the old logic treated an empty `coop` table as a map change, logging "chapter end detected ... / coop table is empty ... treating it as a map change scenario" and downgrading the scenario.
- **Scenario handling:** a valid `info_changelevel` keeps the chapter-end flag; `coop` only decides how records are merged; the `changelevel` stage falls back to `unify` to capture players and writes them as a chapter-end transition. Only an invalid `info_changelevel` with an empty coop table is treated as a map change.
- **SteamID lookup:** if strict `GetClientAuthId(AuthId_Steam2)` fails, retry with `validate=false`, filtering out `STEAM_ID_PENDING` / `STEAM_ID_LAN` / `BOT`.
- **Transient-state fallback:** capture only requires the client to still be connected; if `IsClientInGame` is briefly false but a cached identifier exists, the cache is used. Genuinely disconnected players are still cleared by `OnClientDisconnect`.
- **Diagnostics (`All_round_debug_log 1`):** new `[Auth]` (raw auth and cache result), `[Disconnect]` (cached identifier/map transition/chapter-end flag/old-player phase), `[Unify] ... capture complete: N players (connected real= in game= cache fallback= identifier failures= no identifier=)` logs plus per-client skip reasons.
- **Local testing advice:** SourceMod does not officially support listen servers; if the host exits/returns to the lobby at chapter end there is no player to record, which is expected. If `[Auth]` shows `auth=STEAM_ID_LAN` / `STEAM_ID_PENDING`, the local server has no unique SteamID; use IP matching (`All_round_old_player_match_mode 2`) or an authenticated dedicated server (Linux dedicated servers keep remote players authenticated and normally do not trigger this).

## Console Variables

| cvar | Default | Description |
|---|---|---|
| `All_round_cooldown` | `0.2` | Shared cooldown time for all commands (seconds) (at least 0.2 to prevent malicious command loops) |
| `All_round_Infection_number_of_players` | `0` | Maximum number of players the infected team can have (0: disables sm_join3). In campaign mode this must be used together with control_zombies (or All_round_control_zombies), otherwise the server will crash as soon as a player plays as an infected! |
| `All_round_survivor_number_of_players` | `4` | Maximum number of real players the survivor team can have (0: joining forbidden); the survivor portion of the server's total slots is calculated from this value |
| `All_round_survivor_target_number_of_players` | `4` | Configured total number of survivors (real players + Bots); the effective value is the larger of `number_of_players` and this entry, and the configured value itself is not overwritten; determines `survivor_limit` and SpawnCheck |
| `All_round_spectator_number_of_players` | `0` | Maximum number of players the spectator team can have |
| `All_round_server_max_players` | `0` | Upper limit on the total number of players the server allows (0: no limit); excess values automatically correct team caps. This limits the per-team player cap settings: if the sum of all teams' settings exceeds this value, it is corrected automatically |
| `All_round_auto_faction_enable` | `1` | Master switch for automatic team handling (0: joining interception / returning-player handling / new-player assignment do not run; teams are left to the game itself \| 1: enabled). This also applies to versus and medic campaign modes, preventing faster-connecting players from taking slots |
| `All_round_automatic_faction` | `1` | New-player handling module: the strategy for assigning joining players to a team (0: no assignment (joining players stay spectators) \| 1: survivors first \| 2: infected first \| 3: balanced (the side with fewer players first)) |
| `All_round_old_process_check_time` | `120` | Maximum number of seconds the returning-player handling phase lasts (players still unfinished at the deadline move to the new-player flow) |
| `All_round_old_process_calm_time` | `45` | After how many seconds of the returning-player handling phase to unlock team changes, idling, sm commands and leaving the safe area; if survivors have already left the safe area / the start is not a valid safe area, unlock immediately without waiting for this time |
| `All_round_old_player_match_mode` | `1` | What old players' teams are recorded by (1: Steamid \| 2: IP (suitable for cracked servers) \| 0: off) |
| `All_round_give_slot0` | `0` | What primary weapon is given: 0: none \| 131071: all \| 7: SMG \| 1560: shotgun \| 30720: sniper \| 31: Tier1 \| 32736: Tier2 \| 98304: M60/grenade launcher |
| `All_round_give_slot1` | `0` | What secondary weapon is given: 0: none \| 131071: all (if a melee weapon is selected and that melee weapon is not unlocked on the current map, a random one is given instead) |
| `All_round_give_slot2` | `0` | What throwable is given: 0: none \| 7: all |
| `All_round_give_slot3` | `0` | What medical item is given: 0: none \| 15: all |
| `All_round_give_slot4` | `0` | What medication is given: 0: none \| 3: all |
| `All_round_give_type` | `0` | What the players' equipment is based on: 0: none; 1: the setting for each slot \| 2: the average primary-weapon quality of other living survivors (primary weapon only; secondary weapons still use their slot setting) |
| `All_round_give_time` | `1` | When players are given equipment: 0: on every spawn \| 1: only when this plugin creates a Bot |
| `All_round_director_afk_timeout` | `45` | Seconds of inactivity before this plugin moves the player to spectators (0: disables this plugin's AFK auto-move; **no longer modifies or locks the stock `director_afk_timeout`**) |
| `All_round_afk_kick` | `2` | Enables idle-timeout kicking of regular players or admins (master switch; once disabled, the command switch is also unavailable) (0: disabled \| 1: enabled (admins exempt) \| 2: enabled (including admins)) |
| `All_round_afk_kick_switch` | `1` | Sets whether automatic kicking of players or admins is on or off by default? (enter the !timer command to turn it off or on) (0: off \| 1: on) |
| `All_round_afk_player_kick_time` | `600` | Sets the idle-timeout kick time for regular players (seconds; values below 300 seconds are not recommended) |
| `All_round_afk_player_kick_time_admin` | `1800` | Sets the idle-timeout kick time for admins (seconds; values below 300 seconds are not recommended) |
| `All_round_setleast` | `1` | Whether to keep characters from repeating as much as possible when survivors are removed (0: no \| 1: yes). Requires l4d2_survivor_identity_manager and l4d2_survivor_identity_setleast |
| `All_round_debug_log` | `0` | Whether to output plugin debug logs (0: off (normal operation) \| 1: on (use when troubleshooting)); startup/error-level messages are not controlled by this switch |

> AFK timing pauses during camera cutscenes and while the player is controlled by a Special Infected (Hunter / Jockey / Smoker / Charger).
> Both the automatic spectator move and the inactivity kick timers pause, so this time is not counted as AFK.

## Commands

| Command | Access | Description |
|---|---|---|
| `sm_away` | Everyone | Switch to spectators |
| `sm_join` | Everyone | Automatic team assignment (survivors first; when all survivor Bots are gone and infected slots are free, infected first) |
| `sm_join2` | Everyone | Join the survivors |
| `sm_join3` | Everyone | Join the infected |
> `jointeam 3` is handed to the plugin's `sm_join3` logic only in modes where the game natively allows players to play as the infected (Versus / Scavenge / Team Versus / Team Scavenge / related mutations); in regular campaign, realism, survival and similar modes it is handed to the game's native handling. The `sm_join3` command itself can still be used in campaign mode together with `control_zombies`.
| `sm_timer` | Everyone | Admin turns idle-timeout kicking of regular players on or off. |
| `sm_afk_state` | Everyone | Diagnostic: prints each player's AFK timing status (used for the respawn-idle check); controlled by `All_round_debug_log`, only replies to the requester when off |
| `sm_collstate` | Everyone | Diagnostic: prints each player's collision status (ghost-entity troubleshooting) |

## Compiling (Optional)

```
spcomp64.exe left4dead2/addons/sourcemod/scripting/All_round_team_manager.sp -i left4dead2/addons/sourcemod/scripting/include -o left4dead2/addons/sourcemod/plugins/All_round_team_manager.smx
```

Compile dependency: SourceMod's own includes, Left4DHooks' `left4dhooks.inc` / `dhooks.inc`, and the bundled `colors.inc`; point `-i` at the server's `addons/sourcemod/scripting/include` (and additionally this plugin's `scripting/include`).

## Setting Up a Windows Test Environment

1. **Install the Windows server**: download the L4D2 Dedicated Server with SteamCMD (AppID `222860`), then `app_update 222860 validate`.
2. **Install MetaMod:Source**: the Windows build `mmsource-1.11.x`, extract it to `left4dead2/addons/metamod`, and configure `left4dead2/addons/metamod.vdf`.
3. **Install SourceMod**: the Windows build of SourceMod ( **1.11 / 1.12** recommended), extract it to `left4dead2/addons/sourcemod`; after starting, confirm with `meta list` and `sm version` in the console.
4. **Confirm DHooks**: `sm exts list` should list `dhooks` (SM 1.11+ usually ships with it; if it is missing, install the DHooks extension separately).
5. **Place this plugin**: merge the `left4dead2` directory from this plugin's directory into the server root directory (overwriting same-named directories).
6. **Place the dependencies**: install them as described in "Plugin Dependencies" above; confirm with `sm plugins list` that the dependencies are `running`.
7. **Load/reload**: in the console run `sm plugins load <plugin name>` (or change the map), then check the status with `sm plugins list`.
8. **Check the logs**: a failed gamedata load triggers `SetFailState`, and the error appears in `left4dead2/addons/sourcemod/logs/errors_*.log`.

> **The Windows signatures only match the 2243 version of `server.dll`.** The current gamedata contains and verifies all 23 Windows byte signatures (`StopObserverMode`, `UnlockPlayer`, `OnEndChangeLevel`, `JoinNewPlayer`, etc.); if a server update invalidates them, they must be regenerated.

## Testing Checklist

- Initial spectator view: with a living survivor it should follow the target; with no living survivor it should teleport to the real survivor spawn point (`info_survivor_position`) and not land at `(-64, 0, 0)`, with `move` not equal to `2`; ordinary idling (2→1) must not trigger the initial-view flow;
- Startup Bot bootstrap: when the first player on a fresh map is a spectator or directly enters infected, `[StartupBots]` and `[SpawnCheck]` should create 4 survivor Bots; if Bots exist, the initial view should follow a Bot; during chapter-end/returning-player phases, `[StartupBots] 跳过` should appear and no Bots should be created early;
- Maps without `info_survivor_position`: fall back to `info_player_start`; if neither exists, keep the current position in ROAMING;
- Safe-area validation and teleport (v1.0.19): on a normal map, expect one `[SafeArea] Nav check: whole-map PLAYER_START+CHECKPOINT initial safe area scan result=1` or `start valid (...)`; leaving should log `left the safe area → teleported back to NavArea start (PLAYER_START+CHECKPOINT preferred)` once, without repeated teleport spam;
- Bad start / missing Nav natives / timeout: no `warp_to_start_area` teleport; the corresponding `MarkStartAreaUnsafe` message should appear and returning-player restrictions should be lifted immediately;
- Map change / delayed spawn: if no living survivor exists for more than 3 seconds after map start, no `Nav check timeout: no living survivor found after map start` message should appear; validation stays pending and succeeds once Bots/players spawn in a `SPAWN_CHECKPOINT` start area;
- `All_round_old_process_calm_time=45` scenario: when returning players are still unfinished but survivors have left the safe area or the start is invalid, `go_away_from_keyboard`, `jointeam` and `sm_join*` should become usable immediately instead of waiting for 45/120 seconds;
- Mixed spawn points: after the engine fires the leave callback, survivors outside the safe area are teleported to the validated CHECKPOINT start area; if no target is usable, restrictions are lifted immediately;
- Chapter-end idlers: a returning player recorded as an idler (bound to a Bot) should automatically return to idle after the engine restores them to the survivor team;
- Slow-restoring returning players: a returning player who loads/connects late after a chapter transition should keep retrying and eventually finish instead of being stuck in spectators;
- Automatic assignment on join, player caps, character cleanup after kicking Bots, the AFK timer, and the behavior of `sm_join*` / `sm_away`;
- Place a stale `All_round_team_restore.txt` before a fresh server start and verify that the server-start load removes it; a late load/hot reload while a map is running should also remove it; normal chapter/map transitions should not log a plugin-load cleanup and should still let the next map's `OnMapStart` read and delete the file, leaving returning-player restoration unaffected;
- Local server / SteamID testing: enable `All_round_debug_log 1` and check the `[Auth]` and `[Unify]` capture summaries; when `info_changelevel` is valid but `coop` is empty, the log should say the chapter-end flag is kept and wait for the changelevel/unify fallback, with the final scenario still chapter end; if `connected real=0`, check `[Disconnect]` to see whether the host exited/returned to the lobby; if `auth=STEAM_ID_LAN/PENDING`, retest with IP matching or a dedicated server;
- With `All_round_debug_log 1`, check `[InitialSpectator]` / `[OldPhase]` / `[ForceGoAway]` logs and the output of `sm_afk_state` / `sm_collstate`.

## Notes

- Compiling only requires `left4dhooks`; the legacy optional `BlockAutoIdle_AllowOnce` native dependency has been removed.

## Translations

left4dead2/addons/sourcemod/translations/All_round_team_manager.phrases.txt

Supports Simplified Chinese (chi), Traditional Chinese (zho), English (en) and Japanese (jp), selected automatically by SourceMod according to the client's language.

The AFK countdown and kick reasons also use this translation file; time units are formatted for each client's language (for example, Chinese, English, and Japanese each use their own localized formats).

## Open-Source Notes

This plugin provides team assignment, player count limits, AFK management, and equipment distribution. It also serves as an example of survivor creation: when a Bot is kicked, `sm_setleast` is executed automatically to clean up the characters.

## Version History (Excerpt)

- **1.0.24**: fixed the premature "Nav check timeout: no living survivor found after map start" on map changes where no living survivor exists for more than 3 seconds. The start-area Nav check now stays pending until the first living survivor/Bot appears and starts its bounded 3-second wait only from that point (matching `xiaolinRM_aifortify`), instead of timing out from map start and lifting returning-player restrictions while the map is still loading / before spawns complete.
- **1.0.23**: removed the legacy optional `BlockAutoIdle_AllowOnce` native dependency (declaration, optional mark, runtime check and call); plugin-initiated idle now uses the direct `L4D_GoAwayFromKeyboard` path or the command fallback only. If you still run an older Block-Auto-Idle release that intercepts direct GoAway calls, update or disable it before upgrading, otherwise plugin-initiated idle may be blocked.
- **1.0.22**: removed the locking of the stock `director_afk_timeout`: it no longer calls FindConVar / hooks / reads or writes / strips `FCVAR_NOTIFY` / forces 0 / restores on unload; `All_round_director_afk_timeout` only controls this plugin's `Timer_AfkCheck`; whether the stock logic runs and its threshold are fully controlled by the server/game, and if both are enabled they each run on their own;
- **1.0.21**: fixed local-server `OnSavingEntities` empty-`coop` downgrading a chapter end into a map change: retain the chapter-end flag when `info_changelevel` is valid and fall back to `unify` at the `changelevel` stage; added SteamID `validate=false` fallback filtering `PENDING/LAN/BOT`; use cached identifiers when a connected client is briefly not in game; added `[Auth]`/`[Disconnect]`/`[Unify]` capture diagnostics;
- **1.0.20**: returning-player persistence-file cleanup now runs unconditionally on every plugin load (`OnPluginStart`, including late loads/hot reloads); removed the `late=false`-only restriction and updated related logs/comments; normal chapter/map transitions still read and delete the file in `OnMapStart`;
- **1.0.19**: fixed safe-area validation and leave interception during returning-player restoration: use NavArea `SPAWN_CHECKPOINT` / `PLAYER_START` attributes to validate the start; teleport leaving survivors directly to the validated `PLAYER_START+CHECKPOINT` NavArea (velocity zeroed); immediately lift `calm_time` and other returning-player restrictions when the start is invalid or survivors have left; completely removed the old teleport-frequency bad-start fallback and `warp_to_start_area` teleport;
- **1.0.18**: safe-area membership now checks only `SPAWN_CHECKPOINT`; one-shot whole-map `PLAYER_START+CHECKPOINT` scan plus bounded wait (3 seconds), avoiding long-running polling;
- **1.0.17**: introduced NavArea attribute pre-validation of the start, supporting maps without a `PLAYER_START` marker whose spawn area is a CHECKPOINT area;
- **1.0.16**: fixed "can leave the safe area but cannot idle": added `LiftOldPhaseRestrictions()`, lifting returning-player restrictions immediately when survivors truly leave the safe area; fixed bad-start misjudgement caused by multi-client triggers;
- **1.0.15**: added startup Bot bootstrap when the map starts with no survivors (`player_connect_full` and before the initial spectator view call `SpawnCheck`; never during a level transition / engine Bot restoration; independent of `All_round_automatic_faction` and game mode; at most once per map);
- **1.0.14**: fixed spawn-point selection for the no-survivor fallback: prefer general `info_survivor_position` (filtered by `GameMode` and nav checkpoint, never by targetname), then fall back to `info_player_start`;
- **1.0.13**: comprehensive log/comment cleanup; added Windows byte signatures (`StopObserverMode`, `UnlockPlayer`, `OnEndChangeLevel`, `JoinNewPlayer`); fixed four logic defects (chapter-end idler auto-idle, pending-idle retry timer, retry when chapter-end restoration is not ready, etc.);
- **1.0.12**: fixed the initial-spectator no-survivor fallback landing at `(-64, 0, 0)` (clear the forced observer state and re-enter ROAMING);
- **1.0.10**: stable rollback baseline;
- **1.0.1**: automatically delete the stale persistence file left by the previous server lifecycle on first load (extended to every plugin load in 1.0.20).
