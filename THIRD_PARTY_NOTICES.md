# Third-Party Notices

This repository is distributed under `GPL-3.0-or-later`. See [LICENSE](LICENSE).

## SourceMod plugin components

SourceMod's license FAQ states that SourceMod plugin/extension derivative
works must be distributed under GPLv3, with a GPLv2 compatibility exception for
certain legacy derivative works:
https://sourcemod.net/license.php

The SourceMod plugins in this repository are treated as GPLv3-compatible
derivative works. The authors and upstream links below are recorded for
provenance and attribution. No separate permission is required for portions
covered by GPLv3; GPLv3 obligations (license text, source, copyright notices,
and modification notices) apply.

| Component(s) | Author / upstream | Status |
|---|---|---|
| `Fix-Non-ASCII-CFG`, `Prevent-Input-Kill`, `Idle-Fix`, `All-Round-Go-Away`, `Witch-Pursuit-Manager`, vote wrapper | xiaolinRM / 小燐RM | GPLv3 derivative work / source confirmed. Maintainer also reports a private permission record. |
| `Restart-Equipment-Manager`, `rygive`, portions of `All-Round-Team-Manager` | sorallll — Transition Restore Fix / rygive | GPLv3 derivative work / source confirmed. |
| `Remove-Survivor-Death-Model`, portions of `All-Round-Team-Manager` | 豆瓣酱な | GPLv3 derivative work / source confirmed. |
| `Force-Finale-Start-Fix` | Harry — `l4d_forcefinalestart_fix` | GPLv3 derivative work / source confirmed. |
| `All-Round-Survivor-Identity-Select`; portions of `All-Round-Team-Manager` | DeatChaos25, Mi123456, Merudo, SilverShot, $atanic $pirit | GPLv3 derivative work / source confirmed. |
| Portions of `All-Round-Team-Manager` | DDRKhat, Marcus101RR, Shadowysn, Spirit_12, sorallll — SuperVersus lineage | GPLv3 derivative work / source confirmed. |
| AFK-kick portions of `All-Round-Team-Manager` | wyxls — `l4d2_kick_afk_player` | GPLv3 derivative work / source confirmed. |
| `colors.inc` (used by four plugins) | exvel, Popoklopsi, Powerlord, Bara — Multi-Colors | GPLv3 derivative work / source confirmed. |
| `Mixed-Characters-Mirroring` (`l4d2_fix_character_mixed`) base character search/display-name fixes; camera extension adapted from `l4d2_survivor_slot_mirror` | Forgetest — `l4d2_fix_character_mixed`; camera extension by DeepSeek / Easy | GPLv3-compatible derivative work / source and modification notice included. |

## Components with separate licenses

| Component | Author / upstream | License | Local notice |
|---|---|---|---|
| Actions Extension | Actions contributors | GPL-3.0 | Full license retained in each source tree. |
| Source Scramble | nosoop — https://github.com/nosoop/SMExt-SourceScramble | GPL-3.0 | Upstream license; source and binaries are included. |
| Charger Collision Patch | LuxLuma — https://github.com/LuxLuma/Left-4-fix | GPL-3.0 | Original copyright and GPL header retained. |
| Defib Fix | LuxLuma | GPL-3.0 | Original copyright and GPL header restored in the split source. |
| l4d2_nativevote | fdxx — https://github.com/fdxx/l4d2_nativevote | GPL-3.0 | Vote execution/native vote library component. |
| SafetyHook | SafetyHook contributors | Boost Software License 1.0 | `LICENSE` retained in the Actions source tree. |
| Zydis | Zydis contributors | MIT | License notice retained in the source. |

## Original plugin code

The following are original work by the repository maintainers and are covered
by the repository GPL license:

- `l4d2_survivor_identity_manager`
- `l4d2_survivor_identity_setleast`
- `l4d2_survivor_set_manager`
- `All_round_block_auto_idle`
- camera multi-viewer state machine in `Mixed-Characters-Mirroring` (adapted from `l4d2_survivor_slot_mirror`)
- `l4d2_transition_wrest_fix`

## Distribution checklist

1. Keep this repository's `LICENSE` and this notice with the software.
2. Keep original copyright and license notices in third-party files.
3. Provide the corresponding source for distributed `.smx` and extension files.
4. Keep modification notices in modified source files.
5. Do not describe separate third-party components as having a different
   license than the one recorded above.
