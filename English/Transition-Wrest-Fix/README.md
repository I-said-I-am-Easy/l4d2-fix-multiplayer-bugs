# [L4D2] Fix for Faster-Connecting New Players Stealing Transition Placeholder Bots

> This plugin fixes a bug in the vanilla L4D2 map-transition flow: while an old player is still connecting or loading, their transition placeholder Bot can be taken over by a new player who connects faster; at the same time, the remaining equipped survivor Bots from the previous chapter are restored too late, so a joining player may spawn directly as a fresh survivor (pistol only). The plugin is standalone and does not depend on other plugins.

- Plugin: `l4d2_transition_wrest_fix.smx`
- Source: `l4d2_transition_wrest_fix.sp`
- gamedata: `l4d2_transition_wrest_fix.txt`

## Symptoms (Vanilla Game Bug)

During a map transition, the engine does the following:

1. It creates "transition placeholder Bots" for old players who have not finished connecting, storing each player's UserID in the Bot's `m_humanSpectatorUserID`.
2. The remaining survivor Bots from the previous chapter are restored only after players actually join the server.

The vanilla transition window has two problems:

- **A faster-connecting new player steals a placeholder Bot:** while the old player is still connecting or loading and has not fully entered the game, `CDirector::IsHumanSpectatorValid` may treat that placeholder Bot as invalid, allowing the faster player to take over the Bot that was reserved for the old player.
- **A joining player loses the previous chapter's equipment:** the remaining equipped survivor Bots are restored too late, so the joining player may spawn directly as a fresh survivor (pistol only) instead of taking over the saved Bot from the previous chapter.

This is a bug in the engine's transition flow itself; the plugin is standalone and requires no other plugins.

## Fix

### 1. Restore the remaining transition Bots early

Post hook on `DD::CreateInfoTransitioningPlayers`: immediately after the placeholder Bots are created, call `RestoreTransitionedSurvivorBots` once to restore the remaining survivor Bots from the previous chapter (with their equipment) early. Players who join afterward will take over those Bots instead of spawning as fresh survivors.

### 2. Skip the engine's second restore

Pre hook on `DD::RestoreTransitionedSurvivorBots`: once the plugin has already performed the early restore, return `MRES_Supercede` to skip the engine's subsequent call.

At the end of that function, the saved transition-Bot array is moved and purged, but the related saved count is not cleared in sync. Running it again can therefore use the stale count to walk an already-freed array, risking a wild pointer or crash. The plugin uses `g_bInEarlyRestore` to allow its own early call while intercepting only the engine's later call.

### 3. Protect placeholder Bots that are still valid

Pre hook on `DD::CDirector::IsHumanSpectatorValid`:

- Read the placeholder Bot from the parameters and read its `m_humanSpectatorUserID`.
- Resolve the corresponding player with `GetClientOfUserId()`.
- If that player is still connected (including while loading and before `IsClientInGame` succeeds), force the return value to `1` and return `MRES_Supercede`.
- Other new players can then no longer take over that placeholder Bot. Because this uses `GetClientOfUserId()` instead of only checking `IsClientInGame()`, old players who are still loading are protected as well.

### State Reset

- `OnMapStart` resets both the early-restore state and the "early restore in progress" state.
- `round_start` resets the early-restore state so the next transition can perform an early restore again.

## Console Variables

| cvar | Default | Description |
|---|---|---|
| `l4d2_transition_wrest_fix_enabled` | `1` | Enable early transition Bot restore and placeholder protection (0: No \| 1: Yes) |
| `l4d2_transition_wrest_fix_debug` | `0` | Debug logging (0: No \| 1: Yes) |

## Supported Environment

- Game: Left 4 Dead 2 dedicated server (Windows / Linux)
- Version: **2243** verified (Windows signatures are based on the 2243 `server.dll`); Linux uses symbol names
- SourceMod: **1.11+** (1.12 recommended; DHooks is required)
- MetaMod:Source: **1.11+**

## Installation

| Platform | Plugin | gamedata |
|---|---|---|
| Windows / Linux | `left4dead2/addons/sourcemod/plugins/l4d2_transition_wrest_fix.smx` | `left4dead2/addons/sourcemod/gamedata/l4d2_transition_wrest_fix.txt` |

After installation the plugin loads automatically and creates/reads `left4dead2/cfg/sourcemod/l4d2_transition_wrest_fix.cfg`; no other plugins or extra configuration are required.

## Compilation (Optional)

```text
spcomp64.exe left4dead2/addons/sourcemod/scripting/l4d2_transition_wrest_fix.sp -i <SourceMod>/addons/sourcemod/scripting/include -o left4dead2/addons/sourcemod/plugins/l4d2_transition_wrest_fix.smx
```

Compilation dependencies: SourceMod SDK includes (`sourcemod`, `sdktools`) and the `dhooks` extension include.

## Test Focus

- Prepare at least two players. During a map transition, have one old player connect slowly (still loading) and another new player connect quickly.
- Check whether the fast-connecting player takes over the old player's placeholder Bot, and whether the old player still returns to their own slot/Bot when they finish joining.
- Check that a joining player takes over an equipped survivor Bot from the previous chapter instead of spawning as a fresh survivor with only a pistol.
- With `l4d2_transition_wrest_fix_debug 1`, the log should contain entries such as:

```text
[TransitionWrestFix] protect placeholder Bot=... userid=... client=... (connected=1 inGame=0)
[TransitionWrestFix] Placeholder Bots created → restoring the remaining transition Bots early (joining players will take over Bots instead of spawning in directly)
```

- Optionally set `l4d2_transition_wrest_fix_enabled 0` to compare transition behavior with the plugin disabled.

## Notes

- Windows signatures match only the 2243 `server.dll`; regenerate or update gamedata after a server update.
- Linux locates functions through symbol names in `gamedata` and does not rely on struct offsets.
- This plugin only handles transition placeholder Bots and the restore timing of previous-chapter Bots; it does not change other game logic.
