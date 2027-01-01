# Left 4 Dead 2 Multiplayer Bug Fixes

SourceMod plugins for Left 4 Dead 2 servers that fix bugs appearing when multiple survivors share the same character or when more than four survivors are active.

[Back to project root](../README.md) · [简体中文版](../简体中文版/)

## Latest Update — 2027-01-01 (All-Round Team Manager v1.0.24 · rygive v1.2.10 · All-Round Go Away v1.1 · Block Auto Idle v2.0.3)

`All-Round-Team-Manager` was updated to **v1.0.24**, `rygive` to **v1.2.10**, and `All-Round-Go-Away` to **v1.1**. The old Block-Auto-Idle plugin was replaced by the refactored **Block-Auto-Idle v2.0.3**, which intercepts engine auto-idle only and exports no `BlockAutoIdle_*` native API.

- **Fixed empty-map Nav check timeout (v1.0.24):** on map changes where no living survivor exists for more than 3 seconds, the start-area Nav check now stays pending and starts its bounded 3-second wait only after the first player/Bot appears (matching `xiaolinRM_aifortify`), instead of timing out from map start and lifting returning-player restrictions while the map is still loading / before spawns complete.
- **Removed legacy Block Auto Idle native dependency (v1.0.23 / v1.2.10):** removed `native BlockAutoIdle_AllowOnce`, `MarkNativeAsOptional`, the `GetFeatureStatus` check and the `AllowOnce` call from both plugins; plugin-initiated idle now uses only the direct `L4D_GoAwayFromKeyboard` path (or the command fallback). The old Block-Auto-Idle plugin folder was removed and replaced by the new implementation. If you still run an external copy of the old blocker, update or disable it, otherwise plugin-initiated idle may still be blocked by it.
- **Block Auto Idle v2.0.3 compatibility refactor:** replaced the old "intercept everything + `BlockAutoIdle_AllowOnce`" design with engine-source interception (AFK / 1-second revive / 5-second transition switches), Input-based manual credit, default allow for direct GoAway and non-engine timers, and no native API. Old workspace files are archived with `_old`; the new plugin's unified-format cfg is included. See [Block-Auto-Idle README](Block-Auto-Idle/README.md).
- **All-Round Go Away v1.1:** `All_round_go_away` now accepts `-1`, which lets the stock engine handle player manual idle and makes the plugin skip the command entirely (no cutscene block, forced-idle delay/timer rewrite or disable handling).
- **Removed stock AFK locking (v1.0.22):** no longer calls FindConVar / hooks / reads or writes / strips `FCVAR_NOTIFY` / forces 0 / restores the stock `director_afk_timeout` on unload; `All_round_director_afk_timeout` only controls this plugin's `Timer_AfkCheck`. Whether the stock logic runs and its threshold are fully controlled by the server/game; if both are enabled, each runs by its own logic. If a previous version had locked the stock cvar to 0, restart the server or explicitly set the desired value in the cfg after upgrading.
- **Local server empty coop / SteamID capture (v1.0.21):** when `info_changelevel` is valid, an empty `coop` table no longer downgrades the scenario to map change; the `changelevel` stage falls back to `unify`. Steam2 lookup retries with `validate=false` and filters `PENDING/LAN/BOT`; a still-connected client briefly reporting `IsClientInGame=false` falls back to its cached identifier. New `[Auth]`/`[Disconnect]`/`[Unify]` capture summaries are available with `All_round_debug_log 1`. If a local listen-server host exits/returns to the lobby, or `auth=STEAM_ID_LAN/PENDING`, use IP matching or a dedicated server.
- **Persistence-file cleanup (v1.0.20):** removed the server-first-load-only (`late=false`) restriction on deleting `All_round_team_restore.txt`; whenever `OnPluginStart` runs (server startup load, or late load/hot reload while a map is running), any leftover file is deleted so records from the previous server lifecycle cannot be treated as this round's returning players. Normal chapter/map transitions do not re-run `OnPluginStart`; the next map's `OnMapStart` still reads and deletes the file, so returning-player restoration is unaffected.
- **Bug (v1.0.19):** with `All_round_old_process_calm_time=45` and returning players still connecting, multiple survivors/Bots leaving one after another were misclassified as a bad start by the global teleport-frequency heuristic; leaving then stopped being intercepted while returning-player restrictions stayed active, blocking `go_away_from_keyboard`, `jointeam`, `sm_join*`, etc. In addition, `warp_to_start_area` could warp survivors to a `PLAYER_START`-only NavArea, causing high-frequency repeated teleports.
- **New approach (v1.0.19):** validate the start directly from NavArea `SPAWN_CHECKPOINT` / `PLAYER_START` attributes and cache a `PLAYER_START + CHECKPOINT` initial safe area; on leaving, `TeleportEntity` directly to that NavArea center with zeroed velocity; lift all returning-player restrictions immediately when the start is invalid or the engine confirms survivors have left. The old frequency fallback and `warp_to_start_area` teleport are completely removed.

Full details: [All-Round-Team-Manager README](All-Round-Team-Manager/README.md)

## Previous Update — 2026-12-30 (Survivor Identity Manager v1.1.4)

`1_Survivor-Identity-Manager` was updated to **v1.1.4**; the previous v1.1.2 directory is archived under `Old-Versions/`.

- **jointeam 3 rejection identity leak:** on servers that provide a one-key Bot takeover command for dead survivors, entering `jointeam 3; say /<takeover-command>` can carry the dead survivor's character/model onto the taken-over Bot; the temporary jointeam3 record is now ended in `HandleCommand_JoinTeam` Post, and takeover handoff contexts take priority.
- **Windows direct-join pending cleanup:** the direct-join pending flag is now cleaned on both Linux and Windows next frame, and immediately in Post when a team 2 request does not actually enter the survivor team.

Full details: [1_Survivor-Identity-Manager(v1.1.4) README](<1_Survivor-Identity-Manager(v1.1.4)/README.md>) · Old versions: [Old-Versions/](Old-Versions/) · Previous 2026-12-29 multi-plugin update notes: [README_Update_2026-12-29.md](README_Update_2026-12-29.md)

## Earlier Update — 2026-12-29 (v1.0.2)

Six plugins were updated from PRs #2–#6 and have passed in-game testing. Old versions are preserved under `Old-Versions/`; both archived and updated plugin directories carry version numbers.

- `1_Survivor-Set-Manager(v1.0.2)`: CDECL detour convention, cross-map precache consistency, optional setleast natives, late-load handling; the v1.0.1 chainsaw fix remains.
- `1_Survivor-Identity-Setleast(v1.0.1)`: model index bounds checks and runtime precache.
- `1_Survivor-Identity-Manager(v1.1.2)`: empty/infected fallback-model repair; Linux direct-join flag cleanup.
- `1_All-Round-Survivor-Identity-Select(v1.0.1)`: safe standard-model path parsing, bounds checks, precache, map-ready guards.
- `3_Restart-Equipment-Manager(v1.0.1)`: map-end cache cleanup, live-disable safety, infected-model filtering.
- `Force-Finale-Start-Fix(v1.0.1)`: map-change CNavArea cache cleanup and generation-guarded restore.

Full update notes: [README_Update_2026-12-29.md](README_Update_2026-12-29.md) · [简体中文更新说明](../简体中文版/README_更新_2026-12-29.md) · Old versions: [Old-Versions/](Old-Versions/)

## Plugins

| Plugin | Description |
|---|---|
| [1_Survivor-Set-Manager(v1.0.2)](<1_Survivor-Set-Manager(v1.0.2)/>) | Manages the survivor character index pool and exposes natives for other plugins. |
| [1_Survivor-Identity-Setleast(v1.0.1)](<1_Survivor-Identity-Setleast(v1.0.1)/>) | Provides `sm_setleast` and `L4D2_SetLeast_*` to keep survivor characters unique. |
| [1_Survivor-Identity-Manager(v1.1.4)](<1_Survivor-Identity-Manager(v1.1.4)/>) | Preserves each survivor's identity and model through spawn, takeover, defibrillator revival, and wipe restart; handles jointeam 3 rejection and direct-join cleanup. |
| [1_All-Round-Survivor-Identity-Select(v1.0.1)](<1_All-Round-Survivor-Identity-Select(v1.0.1)/>) | Lets players choose their survivor character with `sm_csm`. |
| [2_Defibrillator-Fix](2_Defibrillator-Fix/) | Fixes defibrillator revivals selecting the wrong survivor by character index and forwards corpse events. |
| [2_Remove-Survivor-Death-Model](2_Remove-Survivor-Death-Model/) | Removes the survivor death model left by defibrillator/signature revivals. |
| [3_Restart-Equipment-Manager(v1.0.1)](<3_Restart-Equipment-Manager(v1.0.1)/>) | Restores equipment and character state after a wipe restart, including clone and mid-game character-swap cases. |
| [3_Source-Scramble-Extension](3_Source-Scramble-Extension/) | Source Scramble extension and manager for loading assembly patches. |
| [4_Actions-Extension](4_Actions-Extension/) | Actions extension required by Witch Pursuit Manager; includes 3.9.2 and 4.0.1 builds and sources. |
| [4_Witch-Pursuit-Manager](4_Witch-Pursuit-Manager/) | Fixes abnormal Witch targeting when multiple survivors use the same character. |
| [All-Round-Go-Away](All-Round-Go-Away/) | Controls idle/takeover delays and free-look behavior for idle management; `All_round_go_away -1` delegates manual idle to the stock engine. |
| [All-Round-Team-Manager](All-Round-Team-Manager/) | Team assignment, player and survivor limits, returning-player restoration with Nav safe-area validation/teleport, initial spectator view, startup survivor-Bot bootstrap, AFK handling, and equipment distribution. |
| [Block-Auto-Idle](Block-Auto-Idle/) | Blocks engine auto-idle only (AFK / 1-second revive / 5-second transition; per-cause switches); direct forced idle from other plugins is allowed by default; no `BlockAutoIdle_*` native API. |
| [Fix-Charger-Collision-With-Duplicate-Survivors](Fix-Charger-Collision-With-Duplicate-Survivors/) | Fixes Charger collisions when survivors share the same character. |
| [Mixed-Characters-Mirroring](Mixed-Characters-Mirroring/) | Mirrors mixed-character lookup/display names and multi-survivor cameras by counterpart pairing (based on Forgetest's `l4d2_fix_character_mixed`). |
| [Fix-Non-ASCII-CFG](Fix-Non-ASCII-CFG/) | Fixes cfg lines containing non-ASCII characters being ignored. |
| [Force-Finale-Start-Fix(v1.0.1)](<Force-Finale-Start-Fix(v1.0.1)/>) | Fixes rescue/finale start getting stuck. |
| [Idle-Fix](Idle-Fix/) | Fixes same-character idle players being turned into spectators. |
| [Prevent-Input-Kill](Prevent-Input-Kill/) | Prevents `InputKill` from wrongly removing survivor or infected players. |
| [rygive](rygive/) | Admin item/give menu; fixes ghost-state infected switching to survivor spawning an AI infected, and idle menu display. |
| [Transition-Wrest-Fix](Transition-Wrest-Fix/) | Fixes faster-connecting players stealing transition placeholder bots. |
| [Vote-Execution-CFG-and-Native-Vote-Library](Vote-Execution-CFG-and-Native-Vote-Library/) | Config-driven vote execution and a native vote library with examples. |

> Plugins prefixed with `1_` are a group: install them together with the other `1_` plugins. The same applies to the `2_` plugins.

> Previous versions are preserved under [`Old-Versions/`](Old-Versions/), with their old version numbers in the directory names: Survivor Identity Manager v1.1.2 plus the six plugins updated in v1.0.2. See [README_Update_2026-12-29.md](README_Update_2026-12-29.md) for the v1.0.2 update notes.

## Installation

Each plugin directory is self-contained. Merge its `left4dead2` folder into the server root and follow the plugin's own README for dependencies and load order.

Using custom survivor models? Make sure they are precached at map load; see [Custom survivor models and precaching](../README.md#custom-survivor-models-and-precaching) and the `1_Survivor-Identity-Manager` / `1_Survivor-Identity-Setleast` READMEs.

SourceMod plugin components are treated as GPLv3-compatible derivative works; separately licensed components are listed in THIRD_PARTY_NOTICES.md.

## License

This repository is licensed under **GPL-3.0-or-later**. SourceMod plugin components are treated as GPLv3-compatible derivative works; see [THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md).
