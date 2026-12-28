-- NightLink v1.4.0 - 5-Tier Scene State Machine, Cutscene Skip Voting & Braindance Timeline Sync.

local M = {}

M.TIER_LABELS = {
    [1] = "Tier 1 (Free-Roam)",
    [2] = "Tier 2 (Staged Walk)",
    [3] = "Tier 3 (Limited/Seated)",
    [4] = "Tier 4 (FPP Cutscene)",
    [5] = "Tier 5 (Full Cutscene)",
}
M.localTier = 1
M.peerTiers = {} -- [peerId] = 1..5
M.tierTimer = 0
M.TIER_INTERVAL = 0.5
M.skipVotes = {} -- [peerId] = true
M.bdTimer = 0
M.BD_INTERVAL = 0.5
M.lastBdTime = -1
M.remoteBd = nil -- { active, time, speed, at }

function M.voteSkip(localId, peerCount)
    M.skipVotes[localId or 0] = true
    pcall(NightLink_SendEvent, "skip_vote", "1")
    return M.checkSkipMajority(peerCount)
end

function M.handleSkipVote(peerId, payload, peerCount)
    if not peerId then return false end
    if payload == "1" then
        M.skipVotes[peerId] = true
    else
        M.skipVotes[peerId] = nil
    end
    return M.checkSkipMajority(peerCount)
end

function M.checkSkipMajority(peerCount)
    local total = (tonumber(peerCount) or 0) + 1
    local needed = math.max(1, math.ceil(total / 2))
    if M.skipCount() >= needed then
        M.skipVotes = {}
        pcall(function() NightLinkBridge.TriggerCutsceneSkip() end)
        return true
    end
    return false
end

function M.skipCount()
    local n = 0
    for _, v in pairs(M.skipVotes) do
        if v then n = n + 1 end
    end
    return n
end

function M.clearSkipVotes()
    M.skipVotes = {}
end

function M.handleSceneTier(peerId, payload)
    local t = math.floor(tonumber(payload) or 1)
    if t < 1 then t = 1 elseif t > 5 then t = 5 end
    if peerId ~= nil then
        M.peerTiers[peerId] = t
    end
end

function M.tierLabel(tier)
    return M.TIER_LABELS[tier or 1] or ("Tier " .. tostring(tier or 1))
end

function M.tick(dt, now, isHost, connected)
    if not connected then return end

    -- 5-Tier Scene State Machine (broadcast only on tier transitions)
    M.tierTimer = M.tierTimer + (dt or 0)
    if M.tierTimer >= M.TIER_INTERVAL then
        M.tierTimer = 0
        if NightLinkBridge and NightLinkBridge.GetSceneTier then
            local okT, tv = pcall(function() return NightLinkBridge.GetSceneTier() end)
            if okT and tonumber(tv) then
                local tier = math.floor(tonumber(tv))
                if tier < 1 then tier = 1 elseif tier > 5 then tier = 5 end
                if tier ~= M.localTier then
                    M.localTier = tier
                    pcall(NightLink_SendEvent, "scene_tier", tostring(tier))
                end
            end
        end
    end

    if not isHost then return end
    M.bdTimer = M.bdTimer + (dt or 0)
    if M.bdTimer < M.BD_INTERVAL then return end
    M.bdTimer = 0

    local ok, raw = pcall(function() return NightLinkBridge.GetBraindanceTime() end)
    if ok and type(raw) == "string" and raw ~= "" then
        pcall(NightLink_SendEvent, "bd", raw)
        M.lastBdTime = now or 0
    elseif M.lastBdTime > 0 then
        M.lastBdTime = -1
        pcall(NightLink_SendEvent, "bd", "0|0|0|0")
    end
end

function M.handleBd(payload, now)
    local parts = {}
    local start = 1
    while true do
        local idx = string.find(payload, "|", start, true)
        if not idx then table.insert(parts, string.sub(payload, start)); break end
        table.insert(parts, string.sub(payload, start, idx - 1))
        start = idx + 1
    end
    local active = (parts[1] == "1")
    if not active then
        M.remoteBd = nil
        return
    end
    local timeSec = tonumber(parts[2]) or 0
    local speed = tonumber(parts[3]) or 1
    local dir = tonumber(parts[4]) or 0
    M.remoteBd = {
        active = true,
        time = timeSec,
        speed = speed,
        dir = dir,
        at = now or 0,
    }
    pcall(function() NightLinkBridge.SetBraindanceState(math.floor(speed), math.floor(dir)) end)
end

function M.reset()
    M.localTier = 1
    M.peerTiers = {}
    M.tierTimer = 0
    M.skipVotes = {}
    M.lastBdTime = -1
    M.remoteBd = nil
end

return M
