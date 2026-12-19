# xiaolinRM_idlefix

> **Translator's note:** Because my English is very limited, this English pack was translated entirely by DeepSeek and may differ slightly from the original meaning. Please forgive any inaccuracies.

> Fixes the bug where, when the same character is used, a player going idle causes character misplacement or the player getting stuck in spectator.

- Plugin: `xiaolinRM_idlefix.smx`
- Source: `xiaolinRM_idlefix.sp`
- gamedata: `xiaolinRM_idlefix.txt`
- Version: `3.0`
- Author: XiaolinRM

## Supported Environment

- Left 4 Dead 2 dedicated server
- SourceMod 1.11+
- MetaMod:Source 1.11+
- No DHooks dependency

## Installation

Merge the `left4dead2` directory in this folder into the server root directory:

```text
left4dead2/addons/sourcemod/plugins/xiaolinRM_idlefix.smx
left4dead2/addons/sourcemod/gamedata/xiaolinRM_idlefix.txt
```

## Notes

The patch corrects the `GoAwayFromKeyboard`-related code after `player_bot_replace`; the patch is restored on `player_afk`. There are no console variables.
