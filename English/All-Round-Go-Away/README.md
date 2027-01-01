# Survivor Idle Management

> **Translator's note:** Because my English is very limited, this English pack was translated entirely by DeepSeek and may differ slightly from the original meaning. Please forgive any inaccuracies.

> Use cvars to toggle force-idle and disable-idle; while idling, double-tapping the right mouse button switches to free look.

- Plugin: `All_round_go_away.smx`
- Source: `All_round_go_away.sp`
- Version: `1.1`
- Author: XiaolinRM; Modification: Easy
- Unified-format cfg: `left4dead2/cfg/sourcemod/All_round_go_away.cfg`

## Supported Environment

- Left 4 Dead 2 dedicated server (Windows / Linux)
- SourceMod 1.11+ (1.12 recommended)
- MetaMod:Source 1.11+
- No dependency on DHooks
- No dependency on gamedata

## Installation

Merge the `left4dead2` in this directory into the server root directory:

```text
left4dead2/addons/sourcemod/plugins/All_round_go_away.smx
```

## Console Variables

| cvar | Default | Description |
|---|---|---|
| `All_round_go_away` | `1` | Action to perform when a player enters `go_away_from_keyboard` (`-1`: use stock engine idle and let the plugin skip the command; `0`: no action / disable idle; `1`: force idle) |
| `All_round_goafk_interval` | `0.1` | Delay interval for player idle/takeover, preventing malicious idle-takeover loops |
| `All_round_go_away_observer_mode` | `1` | Whether to allow double-tapping the right mouse button to switch to free look while idling (0: no; 1: yes) |
| `All_round_coop_join3_disable` | `0` | Whether to disable `jointeam 3` in campaign mode (0: no; 1: yes) |

When `All_round_go_away` is `-1`, the plugin does not handle player-initiated idle at all: the command is passed straight to the stock engine behavior (no cutscene block, no forced-idle delay/timer rewrite, no disable option).

The unified-format cfg keeps all cvars commented out by default; uncomment or set the values you need in the server config.

## Compiling

```text
spcomp64.exe left4dead2/addons/sourcemod/scripting/All_round_go_away.sp -i left4dead2/addons/sourcemod/scripting/include -o left4dead2/addons/sourcemod/plugins/All_round_go_away.smx
```

## Translations

left4dead2/addons/sourcemod/translations/All_round_go_away.phrases.txt

Supports Simplified Chinese (chi), Traditional Chinese (zho), English (en), and Japanese (jp); SourceMod selects the appropriate one automatically based on the client's language.

## `sb_all_bot_game`

It is recommended to set `sb_all_bot_game` to `1`. Otherwise, when only one player is present, that player idling will cause the mission to fail because there are no player-controlled survivors on the field.
