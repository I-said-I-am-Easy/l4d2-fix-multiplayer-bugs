# rygive

Admin give/item menu plugin for Left 4 Dead 2 servers.

- Version: `1.2.10`
- Author: sorallll
- Source: `rygive.sp` · Compiled: `rygive.smx`

## Key improvements

- **Removed legacy Block Auto Idle native dependency**: removed the optional `BlockAutoIdle_AllowOnce` native declaration, optional mark and call; Team Control → Idle now calls `L4D_GoAwayFromKeyboard` directly. If you still run an older Block-Auto-Idle release that intercepts direct GoAway calls, update or disable it, otherwise plugin-initiated idle may be blocked.
- **Chainsaw moved into the melee list**: The chainsaw uses the primary weapon slot and is absent from the engine's `meleeweapons` table; it is now added to the melee menu with a localized name so it can be given directly.
- **Hanging-survivor teleport landing**: Admin teleports and post-respawn teleports targeting a survivor hanging from a ledge prefer `m_hangStandPos` (the stand position after being pulled up), avoiding a drop into the air behind the hanging body. Normal targets land 10 units behind their eye direction; if `m_hangStandPos` is invalid, the plugin falls back to the target's current position.
- **Ammo item fills reserve ammo directly**: Items → Ammo fills the primary weapon's clip + reserve to the engine's ammo-pile cap, reading the per-weapon `MaxCarry` at runtime, so per-weapon caps and infinite-ammo settings are respected.
- **No materialized AI special infected when switching a ghost infected to survivor**: Moving a ghost-state infected player to the survivor team via team control no longer creates a materialized AI special infected at the player's position.

## Features

Provides Weapons (guns / melee), Items, Infected, Misc, and Team Control menus; a Weapon Handling menu appears when the WeaponHandling extension is installed. Team control switches players between idle, spectator, survivor, and infected, and fixes the target menu not refreshing immediately after switching to idle.

## Installation and dependencies

Merge this directory's `left4dead2` folder into the server root (includes `plugins/rygive.smx`, `gamedata/rygive.txt`, and `translations/rygive.phrases.txt`), then run `sm plugins load rygive` or restart the server.

| Component | Notes |
|---|---|
| Left 4 Dead 2 + MetaMod:Source 1.11+ + SourceMod 1.11+ (1.12 recommended) | Runtime (Windows / Linux dedicated server) |
| Left4DHooks | Required |
| WeaponHandling | Optional; enables the Weapon Handling menu |

## Commands and cvars

| Type | Name | Description |
|---|---|---|
| Command | `sm_rygive` (`ADMFLAG_ROOT`) | Opens the main menu |
| cvar | `rygive_debug` (default `0`) | Debug logging (0: off; 1: on) |

## Compiling

```text
spcomp64.exe left4dead2/addons/sourcemod/scripting/rygive.sp -i left4dead2/addons/sourcemod/scripting/include -o left4dead2/addons/sourcemod/plugins/rygive.smx
```

Requires Left4DHooks and the standard SourceMod includes. The shared teleport helper `l4d2_survivor_teleport_origin.inc` is bundled in `scripting/include/`.

## Translations and license

Translations live in `translations/rygive.phrases.txt` and cover Simplified Chinese, Traditional Chinese, English, and Japanese (selected automatically by client language). License: GPL-3.0-or-later; see the repository root `LICENSE` and `THIRD_PARTY_NOTICES.md`.
