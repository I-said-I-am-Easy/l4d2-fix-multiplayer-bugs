# actions extension

> **Translator's note:** Because my English is very limited, this English pack was translated entirely by DeepSeek and may differ slightly from the original meaning. Please forgive any inaccuracies.

> **Hard dependency (4_ group)**: This directory must be installed together with `4_Witch-Pursuit-Manager`. The Witch plugin takes over the NextBot behavior callbacks of `WitchAttack` / `WitchKillIncapVictim` through the actions extension; without actions, it cannot run properly.

Because the retranslated version of actions I use is paid, the actions in this integration package is the open-source version, which has the following BUGs:

- When the old and new behavior pointers are the same, it is deleted first and then used.
- After the behavior ownership changes, the cache is not deleted, leaving stale invalid pointers behind.
- Logical entity references are used directly as array indices.

You can adjust `update_frequency` ,Let AI not refresh every game moment to avoid memory leaks as much as possible.
﻿
