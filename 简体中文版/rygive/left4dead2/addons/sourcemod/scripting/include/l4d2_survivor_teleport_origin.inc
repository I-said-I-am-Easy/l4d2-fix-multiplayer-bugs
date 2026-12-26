#if defined _l4d2_survivor_teleport_origin_included
    #endinput
#endif
#define _l4d2_survivor_teleport_origin_included

#include <sourcemod>
#include <sdktools>

/**
 * 是否正在挂边（等待队友拉起）。
 */
stock bool IsPlayerHangingFromLedge(int client)
{
    return GetEntProp(client, Prop_Send, "m_isHangingFromLedge") != 0;
}

/**
 * 复刻原版 SurvivorBot 传送到生还者时的落点：
 *   - 正常：目标眼睛朝向水平投影的反方向 10 单位，z 取目标原点高度
 *           （原版 EnforceProximityToHumans / ResolveStuckSituation 使用 EyeVectors()）
 *   - 目标挂边：使用 GetHangStandPosition()（m_hangStandPos，被拉起后的站立位置），
 *           而不是挂边者身后的空中位置，避免 Bot/被传送者传过去后直接坠落。
 *
 *   若目标挂边但 m_hangStandPos 无效，则回退到目标当前原点（不跳过传送）。
 *
 * @return true=得到落点；false=目标客户端无效
 */
stock bool GetSurvivorTeleportOrigin(int target, float vec[3])
{
    if (target < 1 || target > MaxClients || !IsClientInGame(target))
        return false;

    if (IsPlayerHangingFromLedge(target))
    {
        if (HasEntProp(target, Prop_Send, "m_hangStandPos"))
        {
            GetEntPropVector(target, Prop_Send, "m_hangStandPos", vec);
            if (GetVectorLength(vec) > 1.0)
                return true;
        }
        // 挂边但读不到有效站立点：回退到目标当前所在位置
        GetClientAbsOrigin(target, vec);
        return true;
    }

    float eyeAngles[3], fwd[3], origin[3];
    GetClientEyeAngles(target, eyeAngles);
    GetAngleVectors(eyeAngles, fwd, NULL_VECTOR, NULL_VECTOR);
    fwd[2] = 0.0;
    GetClientAbsOrigin(target, origin);
    vec[0] = origin[0] - 10.0 * fwd[0];
    vec[1] = origin[1] - 10.0 * fwd[1];
    vec[2] = origin[2];
    return true;
}
