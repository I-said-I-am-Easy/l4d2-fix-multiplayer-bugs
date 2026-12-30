# Left 4 Dead 2 Multiplayer Bug Fixes

A SourceMod plugin integration package for Left 4 Dead 2 servers, focused on fixing bugs that appear when multiple survivors share the same character or when more than four survivors are active.

**Languages:** [English](English/README.md) · [简体中文](简体中文版/README.md)

## About the package

This repository is a ready-to-use integrated plugin pack rather than a collection of loose scripts. It includes two language editions — `English/` and `简体中文版/` — containing the same plugin set with localized READMEs, configs and translations.

Each plugin folder is self-contained: it contains a `left4dead2/` tree with the compiled `.smx` plugin, source code, gamedata, translations and config files where applicable, plus its own README covering installation, cvars and dependencies. Plugin directories carry version numbers, and older releases are preserved under `Old-Versions/` (English) and `旧版本/` (Simplified Chinese) for rollback or reference.

The pack covers:

- Survivor identity, character pool, character selection and duplicate-character handling
- Team assignment, survivor/infected limits, AFK/idle handling and map-transition fixes
- Defibrillator, revival, Witch, Charger and mixed-character fixes
- Required extensions and admin/utility plugins

See the [English plugin list](English/README.md#plugins) or the [简体中文插件列表](简体中文版/README.md#插件列表) for every included plugin and its description.

## Repository layout

```text
English/            English edition, plugin folders, Old-Versions/
简体中文版/          Simplified Chinese edition, plugin folders, 旧版本/
```

Both language editions provide the same plugins; choose the edition that matches your server's documentation and translation needs.

## Installation

1. Install SourceMod 1.11+ (1.12 recommended) and the dependencies listed in the relevant plugin READMEs (for example DHooks and Left 4 DHooks).
2. Merge the `left4dead2/` folder of each plugin you need into your server root, or deploy the full pack.
3. Follow each plugin's own README for dependencies, load order and configuration. Plugins prefixed with `1_` or `2_` are intended to be installed as a group with the other plugins sharing that prefix.

## Custom survivor models and precaching

If your server uses custom survivor models:

- **Precache at map load.** Models must be precached while the map loads; do not rely on a plugin precaching a model only at the moment it is first applied.
- **`l4d2_survivor_identity_manager`:** models configured in its `l4d2_survivor_identity_manager_model_0..7` cvars are precached automatically in `OnMapStart` / `OnConfigsExecuted`. Models applied by another custom-model plugin must be precached by that plugin at map load; the identity manager learns/reuses them after they appear and calls a guarded precache fallback before applying a model itself, but that runtime fallback is not a substitute for map-load precaching. **Any plugin may perform the map-load precache (for example the server's custom-model/character-selector plugin); it does not have to be the identity manager.**
- **`l4d2_survivor_identity_setleast`:** only precaches and applies standard survivor models. It does not manage or precache custom models, so no extra custom-model precache is needed for it; however, organizing survivors with it can replace custom appearances with standard models.
- Make sure both the server and clients have the model files (server VPK/Workshop/FastDL, client Workshop/download).

SourceMod plugin components are treated as GPLv3-compatible derivative works; separately licensed components are listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## License

This repository is licensed under **GPL-3.0-or-later**. SourceMod plugin components are treated as GPLv3-compatible derivative works; see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for third-party components and their licenses.
