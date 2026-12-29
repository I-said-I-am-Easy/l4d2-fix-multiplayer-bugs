# l4d_forcefinalestart_fix

> **Translator's note:** Because my English is very limited, this English pack was translated entirely by DeepSeek and may differ slightly from the original meaning. Please forgive any inaccuracies.

> Fix for rescue not starting: when a map uses `ForceFinaleStart`, the rescue gets stuck if not all survivors are inside a NAV area with the `FINALE` attribute.

- Plugin: `l4d_forcefinalestart_fix.smx`
- Source: `l4d_forcefinalestart_fix.sp`
- Version: `1.0.1-2026/12/29`
- Author: Harry

## Supported Environment

- Left 4 Dead 1 / Left 4 Dead 2 dedicated servers
- SourceMod 1.11+
- MetaMod:Source 1.11+
- `left4dhooks` must be installed

## Installation

Merge the `left4dead2` folder from this directory into the server root directory:

```text
left4dead2/addons/sourcemod/plugins/l4d_forcefinalestart_fix.smx
```

## Console Variables

| cvar | Default | Description |
|---|---|---|
| `l4d_forcefinalestart_fix_enable` | `1` | Master switch for the plugin (0: off; 1: on) |

## v1.0.1 Update (2026-12-29)

- `OnMapStart` / `OnMapEnd` now clear the cached `CNavArea*` list and reset finale flags.
- `RequestFrame(Frame_RestoreNavAreas, g_iMapGen)` validates the map generation, so a pending restore callback from a previous map is skipped after a map change.
- Navigation-area loops skip null addresses and tolerate a null array.
- The multi-`trigger_finale` `count > 1` disable guard is intentionally unchanged; maps such as `dune_05` still log the error and disable the plugin as before.
- Compatibility: no cvar changes; normal finale behavior is unchanged.

## Notes

Detects the `ForceFinaleStart` input on `trigger_finale`, temporarily adds the `FINALE` attribute to all NAV areas, and restores it on the next frame; this does not affect maps such as c2m5 / c8m5 that require a radio to trigger the rescue.
