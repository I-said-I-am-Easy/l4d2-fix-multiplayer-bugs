# All-Round Team Manager

> [!WARNING]
> This plugin creates a persistent file at `addons/sourcemod/data/All_round_team_restore.txt` to record player team information across maps. Pay close attention!
>
> If you run multiple servers on one machine and use hard links for some files to save space, **never** let this persistent file be created in a folder that participates in hard links!
>
> If your `data` directory really must use hard links, change the path after `#define RESTORE_FILE` in the source and put the persistent file in a folder that is convenient for you. **That folder itself must never participate in hard links!**
>
> **Since 1.0.1:** On the server's first plugin load, any leftover `All_round_team_restore.txt` from the previous server lifecycle is deleted automatically, so a crash/restart cannot reuse stale records and make the first connecting player wait for returning players. Normal chapter/map transitions still read and delete the file to restore returning players, and it is not deleted when the plugin is reloaded late while a map is running.

> **Translator's note:** Because my English is very limited, this English pack was translated entirely by DeepSeek and may differ slightly from the original meaning. Please forgive any inaccuracies.

> All-round campaign server team management

Plugin file: `All_round_team_manager.smx` Source: `All_round_team_manager.sp` gamedata: `All_round_team_manager.txt`

## Supported Environment

- Game: Left 4 Dead 2 dedicated server (Windows / Linux)
- Version: **2243** verified (Windows signatures are based on the 2243 `server.dll`); Linux uses symbol names
- SourceMod: **1.11+** (1.12 recommended; DHooks is required, and SM 1.11+ usually ships with it — if `sm exts list` does not list dhooks, install it separately)
- MetaMod:Source: **1.11+**

## Plugin Dependencies

| Plugin | Purpose | Required |
|---|---|---|
| `left4dhooks` | `L4D_*` natives and `L4D2_OnSavingEntities` forwarding | Required |
| `All_round_block_auto_idle` | `BlockAutoIdle_AllowOnce` allowance interface; skipped automatically when not installed | Optional |

## Load Order

Load `left4dhooks` first, then this plugin; `All_round_block_auto_idle` is optional and does not affect this plugin's loading when it is not installed.

## Installation

| Platform | Plugin | gamedata |
|---|---|---|
| Windows / Linux | `left4dead2/addons/sourcemod/plugins/All_round_team_manager.smx` | `left4dead2/addons/sourcemod/gamedata/All_round_team_manager.txt` |

## Console Variables

| cvar | Default | Description |
|---|---|---|
| `All_round_cooldown` | `0.2` | Shared cooldown time for all commands (seconds) (at least 0.2 to prevent malicious command loops) |
| `All_round_Infection_number_of_players` | `0` | Maximum number of players the infected team can have (0: disables sm_join3). In campaign mode this must be used together with control_zombies (or All_round_control_zombies), otherwise the server will crash as soon as a player plays as an infected! |
| `All_round_survivor_number_of_players` | `4` | Maximum number of real players the survivor team can have (0: joining forbidden); the survivor portion of the server's total slots is calculated from this value |
| `All_round_survivor_target_number_of_players` | `4` | Configured total number of survivors (real players + Bots); the effective value is the larger of `number_of_players` and this entry, and the configured value itself is not overwritten; determines `survivor_limit` and SpawnCheck |
| `All_round_spectator_number_of_players` | `0` | Maximum number of players the spectator team can have |
| `All_round_server_max_players` | `0` | Upper limit on the total number of players the server allows (0: no limit); anything above it is corrected automatically. This limits the per-team player cap settings: if a team's player setting exceeds this value, it is corrected automatically |
| `All_round_auto_faction_enable` | `1` | Master switch for automatic team handling (0: none of this feature set runs, everything is left entirely to the game itself, and it must be disabled for non-campaign modes! \| 1: enabled) |
| `All_round_automatic_faction` | `1` | New-player handling module: the strategy for assigning joining players to a team (0: no assignment (joining players stay spectators) \| 1: survivors first \| 2: infected first \| 3: balanced (the side with fewer players first)) |
| `All_round_old_process_check_time` | `30` | Maximum number of seconds the old-player team restoration lasts |
| `All_round_old_player_match_mode` | `1` | What old players' teams are recorded by (1: Steamid \| 2: IP (suitable for cracked servers) \| 0: off) |
| `All_round_give_slot0` | `0` | What primary weapon is given: 0: none \| 31071: all; 7: SMG; 1560: shotgun; 30720: sniper; 31: Tier1, 32736: Tier2, 98304: Tier0 |
| `All_round_give_slot1` | `0` | What secondary weapon is given: 0: none \| 131071: all (if a melee weapon is selected and that melee weapon is not unlocked on the current map, a random one is given instead) |
| `All_round_give_slot2` | `0` | What throwable is given: 0: none \| 7: all |
| `All_round_give_slot3` | `0` | What medical item is given: 0: none \| 15: all |
| `All_round_give_slot4` | `0` | What medication is given: 0: none \| 3: all |
| `All_round_give_type` | `0` | What the players' equipment is based on: 0: none; 1: the setting for each slot \| 2: the average equipment quality of the currently living survivors (primary and secondary weapons only) |
| `All_round_give_time` | `1` | When players are given equipment: 0: on every spawn, 1: only when this plugin creates a Bot or respawns a player |
| `All_round_director_afk_timeout` | `45` | Number of seconds of player inactivity before the player is moved to spectators (0: disables the feature and releases the lock on director_afk_timeout) |
| `All_round_afk_kick` | `2` | Enables idle-timeout kicking of regular players or admins (master switch; once disabled, the command switch is also unavailable) (0: disabled \| 1: enabled (admins exempt) \| 2: enabled (including admins)) |
| `All_round_afk_kick_switch` | `1` | Sets whether automatic kicking of players or admins is on or off by default? (enter the !timer command to turn it off or on) (0: off \| 1: on) |
| `All_round_afk_player_kick_time` | `600` | Sets the idle-timeout kick time for regular players (seconds; values below 300 seconds are not recommended) |
| `All_round_afk_player_kick_time_admin` | `1800` | Sets the idle-timeout kick time for admins (seconds; values below 300 seconds are not recommended) |
| `All_round_setleast` | `1` | Whether to keep characters from repeating as much as possible when survivors are removed (0: no \| 1: yes). Requires l4d2_survivor_identity_manager and l4d2_survivor_identity_setleast |
| `All_round_debug_log` | `0` | Whether to output plugin debug logs (0: off (normal operation) \| 1: on (use when troubleshooting)) |

> AFK timing pauses during camera cutscenes and while the player is controlled by a Special Infected (Hunter / Jockey / Smoker / Charger).
> Both the automatic spectator move and the inactivity kick timers pause, so this time is not counted as AFK.

## Commands

| Command | Access | Description |
|---|---|---|
| `sm_away` | Everyone | Switch to spectators |
| `sm_join` | Everyone | Automatic team assignment (spectators are assigned to survivors first, then to infected) |
| `sm_join2` | Everyone | Join the survivors |
| `sm_join3` | Everyone | Join the infected |
> `jointeam 3` is handed to the plugin's `sm_join3` logic only in modes where the game natively allows players to play as the infected (Versus / Scavenge / Team Versus / Team Scavenge / related mutations); in regular campaign, realism, survival and similar modes it is handed to the game's native handling. The `sm_join3` command itself can still be used in campaign mode together with `control_zombies`.
| `sm_timer` | Everyone | Admin turns idle-timeout kicking of regular players on or off. |
| `sm_afk_state` | Everyone | Diagnostic: prints each player's AFK timing status (used for the respawn-idle check) |
| `sm_collstate` | Everyone | Diagnostic: prints each player's collision status (ghost-entity troubleshooting) |

## Compiling (Optional)

```
spcomp64.exe left4dead2/addons/sourcemod/scripting/All_round_team_manager.sp -i left4dead2/addons/sourcemod/scripting/include -o left4dead2/addons/sourcemod/plugins/All_round_team_manager.smx
```

Compile dependency: `-i left4dead2/addons/sourcemod/scripting/include` (the required .inc files are already included in the package).

## Setting Up a Windows Test Environment

1. **Install the Windows server**: download the L4D2 Dedicated Server with SteamCMD (AppID `222860`), then `app_update 222860 validate`.
2. **Install MetaMod:Source**: the Windows build `mmsource-1.11.x`, extract it to `left4dead2/addons/metamod`, and configure `left4dead2/addons/metamod.vdf`.
3. **Install SourceMod**: the Windows build of SourceMod ( **1.11 / 1.12** recommended), extract it to `left4dead2/addons/sourcemod`; after starting, confirm with `meta list` and `sm version` in the console.
4. **Confirm DHooks**: `sm exts list` should list `dhooks` (SM 1.11+ usually ships with it; if it is missing, install the DHooks extension separately).
5. **Place this plugin**: merge the `left4dead2` directory from this plugin's directory into the server root directory (overwriting same-named directories).
6. **Place the dependencies**: install them as described in "Plugin Dependencies" above; confirm with `sm plugins list` that the dependencies are `running`.
7. **Load/reload**: in the console run `sm plugins load <plugin name>` (or change the map), then check the status with `sm plugins list`.
8. **Check the logs**: a failed gamedata load triggers `SetFailState`, and the error appears in `left4dead2/addons/sourcemod/logs/errors_*.log`.

> **The Windows signatures only match the 2243 version of `server.dll`.** When a server update makes the signatures invalid, they need to be regenerated.

## Testing Checklist

- Check automatic assignment on join, player caps, character cleanup after kicking Bots, the AFK timer, and the behavior of `sm_join*` / `sm_away`; also place a stale `All_round_team_restore.txt` before a fresh server start and verify that the first load removes it so the first player does not wait for old returning players.

## Notes

- Compiling only requires `left4dhooks`; `BlockAutoIdle_AllowOnce` is an optional native, so `All_round_block_auto_idle` is not required to exist at runtime.

## Translations

left4dead2/addons/sourcemod/translations/All_round_team_manager.phrases.txt

Supports Simplified Chinese (chi), Traditional Chinese (zho), English (en) and Japanese (jp), selected automatically by SourceMod according to the client's language.

The AFK countdown and kick reasons also use this translation file; time units are formatted for each client's language (for example, Chinese, English, and Japanese each use their own localized formats).

## Open-Source Notes

This plugin provides team assignment, player count limits, AFK management, and equipment distribution. It also serves as an example of survivor creation: when a Bot is kicked, `sm_setleast` is executed automatically to clean up the characters.
