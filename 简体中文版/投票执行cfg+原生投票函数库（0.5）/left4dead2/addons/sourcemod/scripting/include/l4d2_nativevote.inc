#if defined _l4d2_nativevote_included
 #endinput
#endif
#define _l4d2_nativevote_included

enum VoteAction
{
	VoteAction_Start,		// param1 = 发起者
	VoteAction_PlayerVoted,	// param1 = 玩家，param2 = VOTE_YES 或 VOTE_NO
	VoteAction_End,			// param1 = 结束原因
};

enum 
{
	VOTE_YES = 1,
	VOTE_NO = 2,
};

// VoteAction_End 的结束原因
enum 
{
	VOTEEND_FULLVOTED = 1,	// 所有玩家均已投票
	VOTEEND_TIMEEND = 2,	// 投票时间结束
};

/**
 * 返回是否允许发起新投票。
 *
 * @return					允许返回 true，否则返回 false。
 */
native bool L4D2NativeVote_IsAllowNewVote();

/**
 * 当 VoteAction 完成时调用。
 *
 * @param vote              当前操作的投票对象。
 * @param action            投票动作。
 * @param param1            第一个动作参数。
 * @param param2            第二个动作参数。
 */
typedef L4D2VoteHandler = function void (L4D2NativeVote vote, VoteAction action, int param1, int param2);


methodmap L4D2NativeVote 
{
	// 创建一个新的 NativeVote。
	// 应先检查 L4D2NativeVote_IsAllowNewVote()。
	//
	// @param handler       接收 VoteAction 的回调函数。
	// @error				已有其他投票正在进行。
	public native L4D2NativeVote(L4D2VoteHandler handler);

	// 设置投票界面显示的文本。
	//
	// @param fmt           文本格式字符串。
	// @param ...           文本格式参数。
	public native void SetDisplayText(const char[] fmt, any ...);
	public native void SetTitle(const char[] fmt, any ...);

	// 获取投票界面显示的文本。
	//
	// @param buffer        用于存放文本的缓冲区。
	// @param maxlength     缓冲区的最大长度。
	public native void GetDisplayText(char[] buffer, int maxlength);
	public native void GetTitle(char[] buffer, int maxlength);

	// 存取任意值。
	property any Value
	{
		public native set(any val);
		public native get();
	}

	// 存取任意字符串。
	//
	// @param fmt           信息字符串格式。
	// @param ...           信息字符串参数。
	public native void SetInfoString(const char[] fmt, any ...);
	public native void SetInfo(const char[] fmt, any ...);

	// 获取存储的信息字符串。
	//
	// @param buffer        用于存放信息字符串的缓冲区。
	// @param maxlength     缓冲区的最大长度。
	public native void GetInfoString(char[] buffer, int maxlength);
	public native void GetInfo(char[] buffer, int maxlength);

	// 获取或设置发起投票的玩家索引。
	//
	// 默认值为 0。
	property int Initiator
	{
		public native set(int client);
		public native get();
	}

	// 向指定的玩家列表广播投票。  
	//
	// @param clients		要广播的玩家索引数组。
	// @param numClients	数组中的玩家数量。
	// @param time			投票在界面上保留的最长时间。
	// @return				成功返回 true；若游戏中 numClients < 1、
	//						投票无效或已有其他投票正在进行，则返回 false。
	public native bool DisplayVote(int[] clients, int numClients, int time);

	// 获取或设置当前赞成票数。
	property int YesCount
	{
		public native set(int value);
		public native get();
	}

	// 获取或设置当前反对票数。
	property int NoCount
	{
		public native set(int value);
		public native get();
	}

	// 获取有资格参与投票的玩家数量。
	// 与 numClients 类似，但不包含未进入游戏的玩家。
	property int PlayerCount
	{
		public native get();
	}
	
	// 将投票设为通过。
	// 必须在 L4D2VoteHandler 中手动调用 SetPass 或 SetFail。
	//
	// @param fmt           投票通过后在投票界面显示的文本。
	// @param ...           文本格式参数。
	public native void SetPass(const char[] fmt, any ...);

	// 将投票设为失败。
	// 必须在 L4D2VoteHandler 中手动调用 SetPass 或 SetFail。
	public native void SetFail();
}

public SharedPlugin __pl_l4d2_nativevote = 
{
	name = "l4d2_nativevote",
	file = "l4d2_nativevote.smx",
#if defined REQUIRE_PLUGIN
	required = 1,
#else
	required = 0,
#endif
};

#if !defined REQUIRE_PLUGIN
public void __pl_l4d2_nativevote_SetNTVOptional()
{
	MarkNativeAsOptional("L4D2NativeVote_IsAllowNewVote");
	MarkNativeAsOptional("L4D2NativeVote.L4D2NativeVote");
	MarkNativeAsOptional("L4D2NativeVote.SetDisplayText");
	MarkNativeAsOptional("L4D2NativeVote.SetTitle");
	MarkNativeAsOptional("L4D2NativeVote.GetDisplayText");
	MarkNativeAsOptional("L4D2NativeVote.GetTitle");
	MarkNativeAsOptional("L4D2NativeVote.Value.set");
	MarkNativeAsOptional("L4D2NativeVote.Value.get");
	MarkNativeAsOptional("L4D2NativeVote.SetInfoString");
	MarkNativeAsOptional("L4D2NativeVote.SetInfo");
	MarkNativeAsOptional("L4D2NativeVote.GetInfoString");
	MarkNativeAsOptional("L4D2NativeVote.GetInfo");
	MarkNativeAsOptional("L4D2NativeVote.Initiator.set");
	MarkNativeAsOptional("L4D2NativeVote.Initiator.get");
	MarkNativeAsOptional("L4D2NativeVote.DisplayVote");
	MarkNativeAsOptional("L4D2NativeVote.YesCount.get");
	MarkNativeAsOptional("L4D2NativeVote.YesCount.set");
	MarkNativeAsOptional("L4D2NativeVote.NoCount.get");
	MarkNativeAsOptional("L4D2NativeVote.NoCount.set");
	MarkNativeAsOptional("L4D2NativeVote.PlayerCount.get");
	MarkNativeAsOptional("L4D2NativeVote.SetPass");
	MarkNativeAsOptional("L4D2NativeVote.SetFail");
}
#endif
