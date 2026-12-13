# [L4D2] Fix for faster-connecting new players stealing placeholder Bots

> This README records the actual cause. The problem was not that a new player directly took over an old player's placeholder Bot; it was a same-frame `SpawnCheck` race at the end of the transition.

Plugin: `l4d2_transition_wrest_fix.smx`  
Source: `l4d2_transition_wrest_fix.sp`  
gamedata: `l4d2_transition_wrest_fix.txt`

## Actual Cause

The transition sequence is:

```text
1. The engine creates placeholder Bots for players from the previous chapter.
   → Each placeholder Bot carries m_humanSpectatorUserID.

2. At this point the other idle AI Bots have not been created yet.

3. During the same frame in which the old-player handling phase ends,
   the last survivor/placeholder Bot is still being created or counted.

4. All_round_team_manager releases SpawnCheck immediately.
   → The survivor count read at that moment can be 0.

5. SpawnCheck believes the survivor team is short.
   → SpawnSurBot creates an extra AI Bot.

6. The faster-connecting new player takes over that extra Bot.
   → It looks like the placeholder Bot was stolen.
```

The real problem is therefore:

```text
Transition phase ends in the same frame
+ SpawnCheck runs immediately
+ the player count is still 0
→ the plugin creates an extra Bot
```

It is not:

```text
A new player directly taking an old player's placeholder Bot through IsHumanSpectatorValid
```

## Actual Fix

### All_round_team_manager

- Delays SpawnCheck by 1 second after the old-player phase ends.
- Locks SpawnSurBot during that delay.
- `GetSurvivorPlayerCount()` counts a survivor Bot carrying `m_humanSpectatorUserID` as one player survivor.
- `sm_join` / `sm_join2` no longer create a Bot when a survivor or idle player is already present.

### l4d2_transition_wrest_fix

This plugin keeps two transition features:

- Calls `RestoreTransitionedSurvivorBots` early from the Post hook of `CreateInfoTransitioningPlayers`.
- Hooks `DD::CDirector::IsHumanSpectatorValid` to protect placeholder Bots that are still valid.

It is not the main fix for the `SpawnCheck` race above; that race is fixed by the delay and player-count logic in `All_round_team_manager`.

## Features

- Calls `RestoreTransitionedSurvivorBots` early from the Post hook of `CreateInfoTransitioningPlayers`.
- Creates the remaining saved AI Bots from the previous chapter early, so joining players take over an equipped idle Bot first.
- Returns `MRES_Supercede` from the Pre hook of `RestoreTransitionedSurvivorBots`, skipping the engine's second restore and avoiding the stale count iterating an already-freed array.
- Hooks the Pre hook of `DD::CDirector::IsHumanSpectatorValid`:
  - reads the placeholder Bot's `m_humanSpectatorUserID`;
  - uses `GetClientOfUserId` to check whether the corresponding player is still connected;
  - if the player is still connected, forces the result to `1` and returns `MRES_Supercede`.
- Handles transition players who are connected but still loading and not yet fully in game.
- Resets the early-restore state on map start and round start.
- Provides a debug logging switch showing the protected Bot, userID, and client connection state.

## Supported Environment

- Game: Left 4 Dead 2 dedicated server (Windows / Linux)
- Version: **2243** verified (Windows signatures are based on 2243 `server.dll`); Linux uses symbol names
- SourceMod: **1.11+** (1.12 recommended; DHooks is required)
- MetaMod:Source: **1.11+**

## Installation

| Platform | Plugin | gamedata |
|---|---|---|
| Windows / Linux | `left4dead2/addons/sourcemod/plugins/l4d2_transition_wrest_fix.smx` | `left4dead2/addons/sourcemod/gamedata/l4d2_transition_wrest_fix.txt` |

## Console Variables

| cvar | Default | Description |
|---|---|---|
| `l4d2_transition_wrest_fix_enabled` | `1` | Enable early transition Bot restore and placeholder protection (0: No \| 1: Yes) |
| `l4d2_transition_wrest_fix_debug` | `0` | Debug logging (0: No \| 1: Yes) |

## Compilation (Optional)

```text
spcomp64.exe left4dead2/addons/sourcemod/scripting/l4d2_transition_wrest_fix.sp -i left4dead2/addons/sourcemod/scripting/include -o left4dead2/addons/sourcemod/plugins/l4d2_transition_wrest_fix.smx
```

Compilation dependencies: standard includes (sourcemod / dhooks).

## Test Focus

- Use `All_round_survivor_number_of_players = 1` and `All_round_survivor_target_number_of_players = 1`.
- Have a new player connect quickly around the end of the transition.
- Check whether an extra AI Bot still appears.
- With `l4d2_transition_wrest_fix_debug 1`, the log should show:

```text
[TransitionWrestFix] protect placeholder Bot=... userid=... client=... (connected=1 inGame=0)
```

## Notes

- On Windows, the `CDirector` address is read through the `CDirectorGlobalLoad` signature plus the imm32 inside the instruction.
- Windows signatures only match the 2243 build of `server.dll`; regenerate them after a server update.
