#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <l4d2_nativevote>

public void OnPluginStart()
{
	RegConsoleCmd("sm_vote_test", Cmd_VoteTest);
}

Action Cmd_VoteTest(int client, int args)
{
	if (!L4D2NativeVote_IsAllowNewVote())
	{
		PrintToChat(client, "当前无法发起新的投票。");
		return Plugin_Handled;
	}

	L4D2NativeVote vote = L4D2NativeVote(VoteHandler);

	vote.SetDisplayText("%N 是不是笨蛋？", client);
	vote.Initiator = client;
	vote.Value = 42;	// 可以是 int、float、bool 等类型
	vote.SetInfoString("某个字符串");

	int iCount = 0;
	int[] iClients = new int[MaxClients];

	for (int i = 1; i <= MaxClients; i++)
	{
		if (IsClientInGame(i) && !IsFakeClient(i))
		{
			if (GetClientTeam(i) == 2 || GetClientTeam(i) == 3)
			{
				iClients[iCount++] = i;
			}
		}
	}

	if (!vote.DisplayVote(iClients, iCount, 20))
		LogError("发起投票失败！");

	return Plugin_Handled;
}

void VoteHandler(L4D2NativeVote vote, VoteAction action, int param1, int param2)
{
	switch (action)
	{
		case VoteAction_Start:
		{
			PrintToChatAll("%N 发起了一项投票", param1);
		}
		case VoteAction_PlayerVoted:
		{
			PrintToChatAll("%N 已投票：%s", param1, param2 == VOTE_YES ? "赞成" : "反对");
		}
		case VoteAction_End:
		{
			// if (vote.YesCount > vote.NoCount)
			if (vote.YesCount > vote.PlayerCount/2)
			{
				vote.SetPass("投票通过，正在处理……");

				char str[256];
				vote.GetInfoString(str, sizeof(str));
				PrintToChatAll("存储的字符串为：%s", str);
				PrintToChatAll("存储的数值为：%i", vote.Value);

				// 在这里执行具体操作……
			}
			else
			{
				vote.SetFail();
			}
		}
	}
}
