# All-Around Campaign Server Personal-Use rygive

> **Translator's note:** Because my English is very limited, this English pack was translated entirely by DeepSeek and may differ slightly from the original meaning. Please forgive any inaccuracies.

> A multi-purpose give/item menu plugin for personal use on all-around campaign servers.

- Plugin: `rygive.smx`
- Source: `rygive.sp`
- Version: `1.2.7`
- Author: sorallll

## Fixes / Changes (1.2.7)

- **Reserve ammo cap lookup**: uses Left4DHooks `AmmoDef.MaxCarry_Call` to read the current weapon's MaxCarry at runtime, so per-weapon caps configured by `xiaolinRM_weaponammo` are respected (M16/AK47/SCAR/SG552 can differ even when they share an ammo type) instead of relying on a permanent per-ammo-type cache that becomes stale after weapon swaps.
- **Removed old probe/fallback**: removed the `GiveAmmo(9999)` probe, the permanent per-ammo-type cache, the old GiveAmmo fallback code, and the `All_round_give_ammo.txt` gamedata dependency.
- **Refill formula**: matches `CWeaponAmmoSpawn::Use` and subtracts upgraded rounds (`m_nUpgradedPrimaryAmmoLoaded`) from the effective clip before computing `MaxCarry + max clip - effective clip`; when `xiaolinRM_weaponammo` is set to `-2` (infinite ammo), no refill is performed.

## Fixes (1.2.6)

- **Ghost-state infected switched to survivor**: switching a ghost-state infected player to the survivor team through team control no longer spawns a materialized AI special infected at the player's position.
- **Idle menu display**: after setting a survivor to idle through team control, the immediately reopened target-player menu now shows that player as idle instead of still showing them as a survivor.

## Supported Environment

- Left 4 Dead 2 dedicated server (Windows / Linux)
- SourceMod 1.11+ (1.12 recommended)
- MetaMod:Source 1.11+
- Requires DHooks (usually bundled with SourceMod 1.11+)

## Dependencies

| Plugin | Purpose | Required |
|---|---|---|
| `left4dhooks` | Engine functions and survivor-related natives | Required |
| `All_round_block_auto_idle` | Allows one plugin-initiated idle when using team-control idle | Optional; skipped automatically when missing |

## Installation

1. Merge the `left4dead2` folder in this directory into the server root directory, resulting in:
   - `left4dead2/addons/sourcemod/plugins/rygive.smx`
   - `left4dead2/addons/sourcemod/gamedata/rygive.txt`
2. After starting the server, run:

```text
sm plugins load rygive
sm plugins list
```


## Commands

| Command | Permission | Description |
|---|---|---|
| `sm_rygive` | `ADMFLAG_ROOT` | Opens the Give Item Menu |

## Console Variables

| cvar | Default Value | Description |
|---|---|---|
| `rygive_debug` | `0` | Debug logging (0: off; 1: on) |

## Compiling

Run the following in this plugin directory:

```text
spcomp64.exe left4dead2/addons/sourcemod/scripting/rygive.sp -i left4dead2/addons/sourcemod/scripting/include -o left4dead2/addons/sourcemod/plugins/rygive.smx
```

`left4dhooks` and the standard SourceMod includes are provided by the compilation environment.

## Translations

left4dead2/addons/sourcemod/translations/rygive.phrases.txt

Supports Simplified Chinese (chi), Traditional Chinese (zho), English (en), and Japanese (jp); SourceMod selects the language automatically based on the client's language.
