Plugin project link: https://github.com/fdxx/l4d2_nativevote

This plugin requires no fixes and should work on virtually all Left 4 Dead 2 servers.

`l4d2_nativevote` requires SourceMod 1.11 or newer (a newer 1.11 platform build is available in the server-owner group).
I do not know whether it works on platforms older than 1.11. If you need it on an older platform, compile the source yourself and test it there.

Installation:

1. Make sure SourceMod 1.11 or a compatible newer platform is installed and running.
2. Extract and merge the `sourcemod` folder into `<game directory>/left4dead2/addons/`.

`All_round_vote_cfg` is a cfg-based vote plugin. Its configuration is very simple, so even users with no plugin experience can get started:

All you need to understand is the basic format of the configuration file (`//` starts a comment; the text after it is for humans and is not read by the plugin):

```text
"VoteCFG"
{
//	"Console chat"	// vote feature
//	{
//		"Say test"	// action option
//		{
//			// Because of the KeyValues file format, if a command needs double quotes, use two single quotes '' instead of the double quotes "
//			// Put the command first; anything after it is optional and can be a note or left empty, but the double quotes must not be removed
//			"say ''test1''"	"test"	// command
//			"wait 1000;say ''test2''"	""
//		}
//		"Say haha"
//		{
//			"say ''haha1''"	   "test"
//			"wait 1000;say ''haha2''"	""
//			"wait 2000;say ''haha3''"	""
//		}
//	}

}
```

I have included some basic settings for this multiplayer bundle; see the configuration files under `cfg` for details. Note that any cvar you intend to set in-game must be commented out in the corresponding plugin's auto-generated cfg file, otherwise it will be reset on every chapter.

You can change the configuration file read by the plugin with the `All_round_vote_cfg_datafile` cvar, for example:

```text
All_round_vote_cfg_datafile "data/lizi.txt"
```

## Admin vote control

`l4d2_nativevote` provides two admin commands (requiring `ADMFLAG_VOTE`, the `vote` admin flag):

- `sm_pass`: end the current vote immediately as passed.
- `sm_veto`: end the current vote immediately as vetoed/failed.

By default the vote initiator no longer votes Yes automatically (`l4d2_nativevote_initiator_auto_voteyes` defaults to `0`, matching the original 0.4 server library behavior). If a server cfg sets that cvar to `1`, remove the line or change it to `0`.
