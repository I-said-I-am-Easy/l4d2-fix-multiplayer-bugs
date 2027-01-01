# [L4D2] Block Engine Auto-Idle

> Blocks engine auto-idle only (AFK / 1-second revive / 5-second transition), with a separate switch for each cause; **no `BlockAutoIdle_*` native API is exported or used**; direct forced idle from other plugins is allowed by default.

Plugin: `All_round_block_auto_idle.smx` · Source: `All_round_block_auto_idle.sp` · gamedata: `All_round_block_auto_idle.txt`  
Unified-format cfg: `left4dead2/cfg/sourcemod/All_round_block_auto_idle.cfg`  
Version: `2.0.3` · Author: Easy | DeepSeek

## Supported Environment

- Game: Left 4 Dead 2 dedicated server (Windows / Linux)
- Builds: **Windows 2243 / 2155, Linux 2243 / 2155** (all signatures have been verified for a unique match on these builds; Linux uses symbol names)
- SourceMod: **1.11+** (1.12 recommended; DHooks is required and is usually bundled with SM 1.11+; if `sm exts list` does not list `dhooks`, install the DHooks extension separately)
- MetaMod:Source: **1.11+**
- No Left4DHooks dependency; no dependency on the legacy Block Auto Idle native

## Major Compatibility Refactor (v2.0.x)

> v2.0.x is a **compatibility refactor** of the old v1.0.0: it replaces "intercept every non-player-initiated GoAway + expose a native allow-once API" with "intercept only engine auto-idle sources + allow plugin forced idle by default". The old `BlockAutoIdle_AllowOnce` / `BlockAutoIdle_IsEnabled` APIs have been removed completely, and the old plugin is no longer shipped in this pack.

### Why the old design needed a refactor

- The old version intercepted **every** non-player-initiated idle at the `CTerrorPlayer::GoAwayFromKeyboard` entry. Every forced-idle plugin had to call `BlockAutoIdle_AllowOnce()` first or its idle would be blocked.
- As a result, `rygive`, `All_round_team_manager`, and similar plugins were forced to depend on the old native. Plugins that wrote `m_GoAFKTimer`, plugins that called `L4D_GoAwayFromKeyboard` directly, and plugins that issued commands behaved differently, which made compatibility fragile.
- The old version had only one master switch and could not allow "AFK / 1-second revive / 5-second transition" independently.
- Native approval bypassed all engine-source classification, so direct GoAway calls from plugins could not be distinguished from real engine auto-idle.

### Compatibility strategy in v2.0.x

1. **Remove the native API**: `BlockAutoIdle_AllowOnce` / `BlockAutoIdle_IsEnabled` are no longer exported, and this plugin neither declares nor calls any `BlockAutoIdle_*` native. `rygive` and `All_round_team_manager` now call `L4D_GoAwayFromKeyboard` directly and no longer need an allow-once interface.
2. **Intercept only engine auto-idle**:
   - AFK timeout: hook `CTerrorPlayer::IsAwayFromKeyboard` and return `false` when there is no valid manual credit;
   - 1 second after a defibrillator revive / rescue: hook `CTerrorPlayer::GoAwayFromKeyboard`, block and clear `m_GoAFKTimer` when it has expired and `duration ≈ 1.0s` (±0.25);
   - 5 seconds at the start of the next chapter after idling through a level: same entry, when `duration ≈ 5.0s` (±0.25).
3. **Manual idle goes through the real engine entry**: grant a one-shot manual credit in `CTerrorPlayer::Input_GoAwayFromKeyboard` (valid on the same tick or the next tick). When a command is stopped by `All_round_go_away` or another command listener, it never reaches Input, so its cutscene / disable / cooldown protections are not bypassed.
4. **Allow direct forced idle from other plugins by default**: when a plugin calls `L4D_GoAwayFromKeyboard` / SDKCall directly and no engine 1/5-second timer is due, GoAway is allowed.
5. **Only engine 1-second / 5-second timers count as automatic sources**: any other duration (for example the `0.0`-second timer written by legacy `rygive` or `All_round_go_away`, or custom plugin durations) is treated as a plugin/manual timer and allowed by default, preventing legacy timer-writing plugins from being blocked by mistake.
6. **Per-cause switches**: `block_afk`, `block_revive`, and `block_transition` control the three causes independently; when a switch is off, that cause is handed back to the stock behavior.
7. **Coexistence guard**: if the old `All_round_block_auto_idle` library is still loaded, the plugin prints a warning. Old files are archived in the workspace with an `_old` suffix; do not load them together with the new version.

### Impact on plugins and scenarios

| Plugin / scenario | Old v1.0.0 | New v2.0.x |
|---|---|---|
| `rygive` calls `L4D_GoAwayFromKeyboard` directly | Blocked unless it called `AllowOnce` | No native needed; allowed by default when no engine timer is due |
| `All_round_team_manager` direct GoAway / command fallback | Had to call `AllowOnce` | No native needed; the direct path is allowed by default |
| `All_round_go_away` (0 / 1, writes a `0.0`s timer or sends a command) | Command handled by the manual quota | Commands go through Input credit; a `0.0`s timer is treated as a non-engine timer and allowed |
| `All_round_go_away -1` (v1.1+, stock manual idle) | Not applicable | The command is passed straight to the engine; once it reaches Input, this plugin grants manual credit and the stock `IsAway` logic applies |
| Other plugins calling GoAway / SDKCall directly | Blocked by default; had to request the native first | Allowed by default when no engine 1/5-second timer is due |
| Legacy third-party plugins calling `BlockAutoIdle_AllowOnce` | Worked | Native does not exist; plugins using `GetFeatureStatus`/optional guards skip it and fall through to the default allow path; hard dependencies must be updated |
| AFK / 1-second revive / 5-second transition | All blocked | Controlled by the three switches; turning a switch off hands that cause back to the stock behavior |
| Direct GoAway while a real engine 1/5-second timer is due | `AllowOnce` could bypass it | Still classified as an automatic timer (the entry point cannot tell the caller); temporarily disable the corresponding switch if needed |

> **Boundary note:** at the GoAway entry point there is no way to distinguish a plugin calling GoAway directly from the engine calling it for auto-idle. If a plugin calls GoAway directly **while a real engine 1/5-second timer has expired**, it is still treated as an automatic timer. To avoid this completely, disable the corresponding switch or wait for the timer to be processed.

### Migration checklist

- Remove the old `All_round_block_auto_idle.smx` and use the new one from this pack; **do not run both**, otherwise both `GoAwayFromKeyboard` hooks will stack.
- The old config cvar `All_round_block_auto_idle_manual_ttl` has been removed; `block_afk` / `block_revive` / `block_transition` / `timer_offset` are new. Replace the old cfg with the unified-format cfg from this pack, or at least delete the old `manual_ttl` line.
- The new gamedata differs from the old one: it needs `GoAwayFromKeyboard`, `IsAwayFromKeyboard`, and `Input_GoAwayFromKeyboard`. Old gamedata files are archived with `_old`.
- External plugins that depend on `BlockAutoIdle_AllowOnce`: the new version no longer exports that native. Remove the native dependency and call `L4D_GoAwayFromKeyboard` directly or send `go_away_from_keyboard` instead.
- Old source, gamedata, include, translations, and the 2155 gamedata copy are archived in the workspace with `_old` suffixes; the old plugin folders were removed from this repository.

## Console Variables

| cvar | Default | Description |
|---|---:|---|
| `All_round_block_auto_idle_enable` | `1` | Plugin switch for blocking auto-idle |
| `All_round_block_auto_idle_block_afk` | `1` | Whether to block AFK auto-idle |
| `All_round_block_auto_idle_block_revive` | `1` | Whether to block the 1-second auto-idle after an idle player respawns |
| `All_round_block_auto_idle_block_transition` | `1` | Whether to block the 5-second auto-idle at the start of the next chapter after idling through a level |
| `All_round_block_auto_idle_debug` | `0` | Debug logging for blocking auto-idle (0: off \| 1: on) |
| `All_round_block_auto_idle_timer_offset` | `-1` | `m_GoAFKTimer.m_timestamp` offset override (-1: automatically derive as `m_lookatPlayer - 4`; fill only when troubleshooting offsets) |

The unified-format cfg has its cvars commented out by default; uncomment or set the values you need in the server config. The full file is `left4dead2/cfg/sourcemod/All_round_block_auto_idle.cfg`.

## Commands

| Command | Permission | Description |
|---|---|---|
| `sm_block_auto_idle_probe` | Console | Diagnostics: prints blocker status, timer offsets, and counters |
| `sm_block_auto_idle_timer <seconds>` | `ADMFLAG_ROOT` | Diagnostics: writes `m_GoAFKTimer` for all living human survivors to simulate auto-idle (<3s writes `duration=1.0`, ≥3s writes `duration=5.0`) |
| `sm_block_auto_idle_direct` | `ADMFLAG_ROOT` | Diagnostics: directly SDKCalls `GoAwayFromKeyboard` (bypassing commands/manual credit) to verify that direct forced idle is allowed by default |

## Installation

1. Stop the server/game.
2. Remove the old `.../plugins/All_round_plugins/Substructure/All_round_block_auto_idle.smx` and old gamedata; do not load old and new together.
3. Merge this plugin's `left4dead2` directory into the server root (new SMX, gamedata, and unified-format cfg).
4. Replace the old cfg with this pack's `All_round_block_auto_idle.cfg`; if you keep an old cfg, at least delete `All_round_block_auto_idle_manual_ttl`.
5. Restart the server and confirm the console shows:

   ```text
   [BlockAutoIdle] v2.0.3 loaded | enable=1 block_afk=1 block_revive=1 block_transition=1 debug=0 | NativeAPI=unavailable | ...
   ```

> At runtime this plugin uses `AutoExecConfig` with the path `All_round_cfg/All_round_auto_cfg/Substructure/All_round_block_auto_idle.cfg`. The unified-format cfg is kept under `cfg/sourcemod/` in this pack for maintenance; deploy it to the server's actual `AutoExecConfig` path or keep it in sync.

## Dependencies and Load Order

- No hard plugin dependencies; this plugin can be loaded standalone.
- Requires SourceMod's DHooks extension (`dhooks` must appear in `sm exts list`).
- No Left4DHooks dependency; `rygive` / `All_round_team_manager` no longer depend on this plugin and can load independently.

## Compiling (Optional)

```text
spcomp64.exe left4dead2/addons/sourcemod/scripting/All_round_block_auto_idle.sp -i left4dead2/addons/sourcemod/scripting/include -o left4dead2/addons/sourcemod/plugins/All_round_block_auto_idle.smx
```

Compile dependencies: standard SourceMod includes (`sourcemod`, `sdktools`, `dhooks`).

## gamedata and Target Builds

- The new gamedata needs three entries: `GoAwayFromKeyboard`, `IsAwayFromKeyboard`, and `Input_GoAwayFromKeyboard`; the old single-`GoAwayFromKeyboard` gamedata cannot replace it.
- Windows signatures were verified for a unique match in the **2243 and 2155** `server.dll` builds; Linux uses symbol names.
- `m_GoAFKTimer.m_timestamp` defaults to the `m_lookatPlayer` send-prop offset minus 4; if your build differs, set `All_round_block_auto_idle_timer_offset` explicitly.
- If the timer offsets cannot be resolved, the plugin calls `SetFailState` and logs an error in `logs/errors_*.log` instead of running with a wrong offset.

## Diagnostics and Troubleshooting

- Set `All_round_block_auto_idle_debug 1` to see `[BlockAutoIdle]` logs:
  - timer auto-idle blocked and `m_GoAFKTimer` cleared;
  - per-cause switch off, so the timer idle is allowed;
  - non-engine timer (`duration=0.0` or custom), allowed by default;
  - manual credit granted in `Input_GoAwayFromKeyboard` / GoAway allowed by manual credit;
  - direct GoAway allowed because no engine timer is due.
- `sm_block_auto_idle_probe` prints timer offsets, counters, and per-player timer status; `timer_dur` distinguishes revive 1-second / transition 5-second / non-engine-plugin timers.
- If manual idle is blocked, check `All_round_go_away` (whether it is `-1` or `1`) and whether another command listener stopped the command; not granting manual credit when the command layer stops it is intentional.
- If the old plugin was not fully removed, the console prints a warning that the legacy `All_round_block_auto_idle` library is still running; disable the old version.

## Version History

- **2.0.3**: keeps the 2.0.2 per-cause switches; only engine-written 1-second / 5-second timers are treated as auto-idle, while other durations (the `0.0`s timer from legacy rygive / All_round_go_away, etc.) are allowed by default; manual credit is fixed to the same/next tick; promoted to the official `All_round_block_auto_idle` name.
- **2.0.2**: added `block_afk` / `block_revive` / `block_transition` switches.
- **2.0.1**: removed the `BlockAutoIdle_AllowOnce` / `BlockAutoIdle_IsEnabled` native API and verified no-native compatibility.
- **2.0.0**: refactored from "intercept everything + native allow-once" to "intercept only engine auto-idle sources + allow direct GoAway by default".
- **1.0.0 (old, archived as `_old`)**: intercepted all GoAway and exported `BlockAutoIdle_*` natives; no longer shipped in this pack.

## License and Open-Source Notes

This is refactored original code by Easy | DeepSeek, released under GPL-3.0-or-later as described in the repository root. The old v1.0.0 source and gamedata are archived with `_old` suffixes for reference only; the old folders were removed from this pack.
