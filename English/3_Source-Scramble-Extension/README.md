# Source Scramble Feature Extensions (sourcescramble.ext)

> **Translator's note:** Because my English is very limited, this English pack was translated entirely by DeepSeek and may differ slightly from the original meaning. Please forgive any inaccuracies.

> A SourceMod extension and companion plugin that load assembly patches via configuration.

- Extension version: `0.7.1.4`
- Manager plugin: `sourcescramble_manager.smx`
- Manager plugin version: `1.2.0`
- Author: nosoop
- Project: https://github.com/nosoop/SMExt-SourceScramble

## Supported Environments

- Left 4 Dead 2 dedicated servers (Windows / Linux)
- SourceMod 1.11+ (1.12 recommended)
- MetaMod:Source 1.11+

## Installation

Merge the `left4dead2` directory from this package into the server root directory:

```text
left4dead2/addons/sourcemod/extensions/sourcescramble.ext.dll   (Windows)
left4dead2/addons/sourcemod/extensions/sourcescramble.ext.so    (Linux)
left4dead2/addons/sourcemod/plugins/sourcescramble_manager.smx
```

After starting the server, confirm that the extension has loaded:

```text
sm exts list
```

You should see `sourcescramble`.

## Configuration

The companion plugin reads:

```text
left4dead2/addons/sourcemod/configs/sourcescramble_manager.cfg
left4dead2/addons/sourcemod/configs/sourcescramble/*.cfg
```

The configuration format corresponds to `MemoryPatch` gamedata entries; see the upstream project README for examples and detailed instructions.

## Compiling

```text
spcomp64.exe left4dead2/addons/sourcemod/scripting/sourcescramble_manager.sp -i left4dead2/addons/sourcemod/scripting/include -o left4dead2/addons/sourcemod/plugins/sourcescramble_manager.smx
```
