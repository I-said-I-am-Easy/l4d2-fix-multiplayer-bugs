# [L4D2] Block Engine Auto-Idle

> **Translator's note:** Because my English is very limited, this English pack was translated entirely by DeepSeek and may differ slightly from the original meaning. Please forgive any inaccuracies.

> Blocks the engine's auto-idle; some forced-idle plugins also use this function, so this plugin provides a request interface for forced-idle plugins to call.

Plugin file: `All_round_block_auto_idle.smx`　Source: `All_round_block_auto_idle.sp`　gamedata: `All_round_block_auto_idle.txt`

## Supported Environments

- Game: Left 4 Dead 2 dedicated server (Windows / Linux)
- Version: **2243** verified (the Windows signature is based on the 2243 `server.dll`); Linux uses symbol names
- SourceMod: **1.11+** (1.12 recommended; DHooks is required — it is usually bundled with SM 1.11+, but if `sm exts list` does not show dhooks, please install it separately)
- MetaMod:Source: **1.11+**

## Required Plugins

No hard dependencies.

## Load Order

No prerequisites; it can be loaded independently.

## Installation

| Platform | Plugin | gamedata |
|---|---|---|
| Windows / Linux | `left4dead2/addons/sourcemod/plugins/All_round_block_auto_idle.smx` | `left4dead2/addons/sourcemod/gamedata/All_round_block_auto_idle.txt` |

## Console Variables

| cvar | Default | Description |
|---|---|---|
| `All_round_block_auto_idle_enable` | `1` | Whether to block engine auto-idle (0: no \| 1: yes) |
| `All_round_block_auto_idle_manual_ttl` | `0.0` | Lifetime of the manual-idle quota (seconds \| 0: the quota is only valid during the frame in which the command was received (allowing only one call in the same frame)) |
| `All_round_block_auto_idle_debug` | `0` | Debug logging (0: off \| 1: on, at most one line per idle player per minute) |

## Commands

| Command | Permission | Description |
|---|---|---|
| `sm_block_auto_idle_probe` | Everyone | Diagnostics: prints the status of the auto-idle blocker |

## Compilation (Optional)

```
spcomp64.exe left4dead2/addons/sourcemod/scripting/All_round_block_auto_idle.sp -i left4dead2/addons/sourcemod/scripting/include -o left4dead2/addons/sourcemod/plugins/All_round_block_auto_idle.smx
```

Compilation dependencies: standard includes (sourcemod / dhooks).

## Setting Up a Windows Test Environment

1. **Install a Windows server**: use SteamCMD to download the L4D2 Dedicated Server (AppID `222860`), then `app_update 222860 validate`.
2. **Install MetaMod:Source**: the Windows version of `mmsource-1.11.x`; extract it to `left4dead2/addons/metamod`, and configure `left4dead2/addons/metamod.vdf`.
3. **Install SourceMod**: the Windows version of SourceMod (**1.11 / 1.12** recommended); extract it to `left4dead2/addons/sourcemod`; after startup, confirm with the console commands `meta list` and `sm version`.
4. **Confirm DHooks**: `sm exts list` should list `dhooks` (usually bundled with SM 1.11+; if it is missing, install the DHooks extension separately).
5. **Place this plugin**: merge the `left4dead2` directory from this plugin's directory into the server root directory (overwriting directories with the same names).
6. **Place the dependencies**: install them according to "Required Plugins" above; use `sm plugins list` to confirm the dependencies are `running`.
7. **Load/Reload**: in the console, run `sm plugins load <plugin name>` (or change the map), then check the status with `sm plugins list`.
8. **Check the logs**: a gamedata load failure calls `SetFailState`; the error will be in `left4dead2/addons/sourcemod/logs/errors_*.log`.

> **The Windows signature only matches the 2243 version of `server.dll`.** If a server update invalidates the signature, it must be regenerated.

## Key Test Points

- Defibrillator revives, AFK timeouts, and idling through a level should not trigger auto-idle; a manual `go_away_from_keyboard` should still take effect.

## Notes

- `All_round_team_manager` / `rygive` may optionally use it; not installing it does not affect their loading.

## Translations

left4dead2/addons/sourcemod/translations/All_round_block_auto_idle.phrases.txt

Supports Simplified Chinese (chi), Traditional Chinese (zho), English (en), and Japanese (jp).

## Forced-Idle Interface

Forced idle refers to one of the engine's automatic idle functions (for example, the AFK auto-idle). Other plugins also use this function when implementing idling, such as `rygive` and some forced-idle plugins — because the stock idle cannot take effect while the view is being moved, some servers call the engine's other idle function, which does not check for view movement, making it smoother for players to use idle tricks; this is common on Realism Expert servers with many special infected.

Therefore, if this plugin is installed, the idle functionality of those plugins will stop working (because this plugin intercepts the engine function). That is why this plugin provides an interface to request a bypass, for those plugins that use forced idle to call before executing their functionality. If that is too much trouble, you can just use the forced-idle plugin and `rygive` included in this package.
