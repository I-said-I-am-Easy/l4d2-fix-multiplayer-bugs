# Third-Party Notices

This repository is distributed under the GNU General Public License, version 3
or any later version (`GPL-3.0-or-later`). See [LICENSE](LICENSE).

The plugins and extensions in this repository contain code, binaries, includes,
and build files from several upstream projects. Each third-party component
remains subject to its own copyright and license. The repository-level GPL
license does not replace or override those terms.

This file is an engineering record, not legal advice. Keep it up to date when a
component is added, removed, or relicensed.

## Explicitly licensed components

| Component | Author / upstream | License | Local location / notes |
|---|---|---|---|
| Actions Extension | Actions contributors | GPL-3.0 | `English/4_Actions-Extension/` and `简体中文版/4_actions拓展/`; full GPL text is in each source tree. |
| Source Scramble | nosoop — https://github.com/nosoop/SMExt-SourceScramble | GPL-3.0 | `English/3_Source-Scramble-Extension/` and the corresponding Chinese directory. |
| Charger Collision Patch | LuxLuma — https://github.com/LuxLuma/Left-4-fix | GPL-3.0 | `Fix-Charger-Collision-With-Duplicate-Survivors/` and the corresponding Chinese directory. The original copyright and GPL notice is retained in the source. |
| Defib Fix | LuxLuma (original `Defib_Fix`) | GPL-3.0 | `2_Defibrillator-Fix/` and the corresponding Chinese directory; split and reorganized. |
| l4d2_nativevote | fdxx — https://github.com/fdxx/l4d2_nativevote | GPL-3.0 | Vote execution/native vote library component. |
| colors.inc | exvel, Popoklopsi, Powerlord, Bara — https://github.com/Bara/Multi-Colors | GPL-3.0 (verify the exact local version) | Used by `All-Round-Team-Manager`, `All-Round-Survivor-Identity-Select`, `Restart-Equipment-Manager`, and `rygive`. |
| SafetyHook | SafetyHook contributors | Boost Software License 1.0 | Included in the Actions Extension source tree; its `LICENSE` is retained. |
| Zydis | Zydis contributors | MIT | Included in the Actions Extension source tree; the license notice is retained in the source. |

## Permission obtained

| Author | Affected plugin(s) | Record |
|---|---|---|
| xiaolinRM / 小燐RM | `Fix-Non-ASCII-CFG`, `Prevent-Input-Kill`, `Idle-Fix`, `All-Round-Go-Away`, `Witch-Pursuit-Manager`, and the local vote wrapper | The maintainer reports that private permission has been obtained. Record the date, scope, and link/message here when available. |

## Candidates requiring confirmation

These are the remaining authors/sources for which the local files do not contain
a clear license, or for which the exact upstream version needs confirmation.
The maintainer has confirmed that the candidate links below correspond to the
code used here; this confirms provenance, not a license grant.
**Do not treat credit as permission.** Check the linked upstream before public
redistribution; record the result here.

| Author(s) | Candidate upstream | Affected plugin(s) | Status |
|---|---|---|---|
| sorallll | [Transition Restore Fix](https://www.sourcemod.net/plugins.php?author=sorallll); [rygive thread](https://forums.alliedmods.net/showthread.php?t=323220) | `Restart-Equipment-Manager`, `rygive`, and portions of `All-Round-Team-Manager` | No explicit license found locally. |
| 豆瓣酱な | [Remove survivor dead body](https://forums.alliedmods.net/showthread.php?p=2581775) | `Remove-Survivor-Death-Model`, and portions of `All-Round-Team-Manager` | No explicit license found locally. |
| Harry | [Steam profile from source](https://steamcommunity.com/profiles/76561198026784913/); `l4d_forcefinalestart_fix` | `Force-Finale-Start-Fix` | No explicit license found locally. |
| DeatChaos25, Mi123456, Merudo | [Character Select / Survivor Chat Select](https://forums.alliedmods.net/showthread.php?p=2399163); [Character_manager](https://forums.alliedmods.net/showthread.php?t=309601) | `All-Round-Survivor-Identity-Select` | Local source credits these authors; verify whether the original release carries GPLv2/GPLv3. |
| Merudo, $atanic $pirit / Satanic-Spirit, SilverShot | `survivor_chat_select`, `l4d2_character_manager`, Left4DHooks | Portions of `All-Round-Team-Manager` and `All-Round-Survivor-Identity-Select` | SilverShot/Left4DHooks is GPLv3; confirm the exact code provenance for the identity-select and team-manager portions. |
| DDRKhat, Marcus101RR, Merudo, Shadowysn, sorallll, Spirit_12 | [SuperVersus](https://forums.alliedmods.net/showthread.php?t=92713) | Portions of `All-Round-Team-Manager` | SuperVersus lineage; no explicit license found locally. |
| wyxls | [SourceModPlugins-L4D2](https://github.com/wyxls/SourceModPlugins-L4D2) | AFK-kick portions of `All-Round-Team-Manager` (if present) | Repository has no detected license; README says "Free to share", which is not a clear license grant. |
| exvel, Popoklopsi, Powerlord, Bara | [Multi-Colors](https://github.com/Bara/Multi-Colors) | `colors.inc` in four plugins | Upstream Multi-Colors is GPLv3; verify that the local `colors.inc` version is the same lineage. |

## Components that are not third-party

The following are original work by the repository maintainers and are covered by
the repository GPL license:

- `l4d2_survivor_identity_manager`
- `l4d2_survivor_identity_setleast`
- `l4d2_survivor_set_manager`
- `l4d2_cameo_isolation`
- `All_round_block_auto_idle`
- `l4d2_survivor_slot_mirror`
- `l4d2_transition_wrest_fix`

Some of these files may contain small utility functions inspired by public
examples; if a specific function is later identified as third-party code, add it
to the table above.

## How to obtain permission

For a component with no explicit license, contact the original author through
the original release thread, repository issue, private message, or email. Ask
for an explicit statement that the code may be used and redistributed under
GPL-3.0-or-later. Record the date and a link to the response here.

A pull request is normally for contributing changes upstream; it is not a
license grant by itself. An issue or email is usually the clearer permission
request.

Attribution links are required to identify the work, but they do not replace a
license or permission.

## Before publishing a new release

1. Confirm every row above has a license or recorded permission.
2. Keep all original copyright and license headers in modified files.
3. Mark modified files and state the modification date.
4. Include the full GPL text and any third-party license texts.
5. Provide the corresponding source for distributed binaries.
6. Do not describe unlicensed code as GPL-licensed.
