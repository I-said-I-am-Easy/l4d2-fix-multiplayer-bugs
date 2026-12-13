# [L4D2] Survivor Slot Mirror

> **Translator's note:** Because my English is very limited, this English pack was translated entirely by DeepSeek and may differ slightly from the original meaning. Please forgive any inaccuracies.

> Lets maps that teleport the whole team based on the L4D1 character selector carry the L4D2 survivor characters to the endpoint as well

Plugin file: `l4d2_survivor_slot_mirror.smx`　Source: `l4d2_survivor_slot_mirror.sp`　gamedata: `l4d2_survivor_slot_mirror.txt`

## Supported Environments

- Game: Left 4 Dead 2 dedicated server (Windows / Linux)
- Version: **2243** verified (the Windows signature is based on the 2243 `server.dll`); Linux uses symbol names
- SourceMod: **1.11+** (1.12 recommended; DHooks is required and is usually bundled with SM 1.11+ — if `sm exts list` does not show dhooks, install it separately)
- MetaMod:Source: **1.11+**

## Dependent Plugins

No hard dependencies.

## Load Order

No prerequisites; it can be loaded independently.

## Installation

| Platform | Plugin | gamedata |
|---|---|---|
| Windows / Linux | `left4dead2/addons/sourcemod/plugins/l4d2_survivor_slot_mirror.smx` | `left4dead2/addons/sourcemod/gamedata/l4d2_survivor_slot_mirror.txt` |

## Console Variables

| cvar | Default | Description |
|---|---|---|
| `l4d2_slotmirror_enable` | `1` | Master switch (0: off \| 1: on) |
| `l4d2_slotmirror_debug` | `0` | Debug logging (0: off \| 1: on) |

## Compiling (Optional)

```
spcomp64.exe left4dead2/addons/sourcemod/scripting/l4d2_survivor_slot_mirror.sp -i left4dead2/addons/sourcemod/scripting/include -o left4dead2/addons/sourcemod/plugins/l4d2_survivor_slot_mirror.smx
```

Compile dependencies: standard includes (sourcemod / dhooks).

## Setting Up a Windows Test Environment

1. **Install the Windows dedicated server**: download the L4D2 Dedicated Server with SteamCMD (AppID `222860`), then run `app_update 222860 validate`.
2. **Install MetaMod:Source**: the Windows build of `mmsource-1.11.x`, extract it to `left4dead2/addons/metamod`, and configure `left4dead2/addons/metamod.vdf`.
3. **Install SourceMod**: the Windows build of SourceMod (**1.11 / 1.12** recommended), extract it to `left4dead2/addons/sourcemod`; after startup, confirm with `meta list` and `sm version` in the console.
4. **Confirm DHooks**: `sm exts list` should include `dhooks` (usually bundled with SM 1.11+; if it is missing, install the DHooks extension separately).
5. **Place this plugin**: merge the `left4dead2` directory from this plugin's directory into the server root directory (overwrite directories with the same name).
6. **Place the dependencies**: install them as described in "Dependent Plugins" above; confirm the dependencies are `running` with `sm plugins list`.
7. **Load/reload**: in the console, run `sm plugins load <plugin name>` (or change the map), then check the status with `sm plugins list`.
8. **Check the logs**: a gamedata load failure triggers `SetFailState`, and the error is written to `left4dead2/addons/sourcemod/logs/errors_*.log`.

> **The Windows signature matches only the 2243 `server.dll`.** It must be regenerated when a server update invalidates the signature.

## Testing Points

- On a map that teleports the whole team via the L4D1 character selector, the L4D2 survivor characters should also be teleported to the endpoint.

## Remarks

- Only takes effect on maps that teleport the whole team using the L4D1 character selector.

## Video Demo

[Bilibili video demo](https://www.bilibili.com/video/BV1TMC2ziEvb/)
