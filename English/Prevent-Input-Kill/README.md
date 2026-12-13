# l4d2_prevent_inputkill

> **Translator's note:** Because my English is very limited, this English pack was translated entirely by DeepSeek and may differ slightly from the original meaning. Please forgive any inaccuracies.

> Fixes the `kickid` command mistakenly kicking players from the survivor or infected team.

- Plugin: `l4d2_prevent_inputkill.smx`
- Source: `l4d2_prevent_inputkill.sp`
- Version: `1.0`
- Author: xiaolinRM

## Supported Environments

- Left 4 Dead 1 / Left 4 Dead 2 dedicated servers
- SourceMod 1.11+
- MetaMod:Source 1.11+
- Does not depend on DHooks / left4dhooks

## Installation

Merge the `left4dead2` directory from this folder into the server root directory:

```text
left4dead2/addons/sourcemod/plugins/l4d2_prevent_inputkill.smx
```

## ConVars

| cvar | default | description |
|---|---|---|
| `l4d2_prevent_inputkill_mode` | `0` | 0: protect when either the team condition or the type condition is satisfied; 1: both must be satisfied at the same time |
| `l4d2_prevent_inputkill_team` | `2` | Protected team bitmask: 1 spectators, 2 survivors, 4 infected, 8 L4D1 guest |
| `l4d2_prevent_inputkill_type` | `1` | Protected type bitmask: 1 real players, 2 bots |

## Notes

The plugin intercepts the removal triggered by `CBaseEntity::InputKill()` in the console `kickid` command, preventing survivors or infected from being kicked by mistake.
