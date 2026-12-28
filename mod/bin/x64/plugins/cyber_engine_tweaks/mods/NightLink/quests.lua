-- NightLink v0.3 - Quest Fact Allow-List (with loop suppression) & Party Dialogue Voting.

local M = {}

M.enabled = false -- opt-in so players never accidentally alter solo saves
M.SUPPRESS_SECONDS = 2.5

-- Safe co-op quest fact prefixes (prologue/lockdown internals omitted intentionally)
M.ALLOW_PREFIXES = {
    "q001_", "q003_", "q004_", "q005_",
    "q101_", "q103_", "q104_", "q105_", "q108_",
    "q110_", "q112_", "q113_", "q114_", "q115_", "q116_",
    "sq", "mq", "sts_", "ep1_",
}

M.suppress = {} -- [factName] = expiryClock
M.watched = {
    "q001_active", "q001_done",
    "q003_active", "q003_done",
    "q004_active", "q004_done",
    "q005_active", "q005_done",
    "q101_active", "q101_done",
    "q103_active", "q103_done",
    "q104_active", "q104_done",
    "q105_active", "q105_done",
    "q108_active", "q108_done",
    "q110_active", "q110_done",
    "q112_active", "q112_done",
    "q113_active", "q113_done",
    "q114_active", "q114_done",
    "q115_active", "q115_done",
    "q116_active", "q116_done",
    "ep1_active",
}
M.lastVals = {} -- [factName] = last observed value
M.pollTimer = 0
M.POLL_INTERVAL = 1.0
M.localFingerprint = ""
M.localTrackedQuest = ""
M.peerFingerprints = {} -- [peerId] = { fp, tracked }
M.saveMismatch = nil -- { peerName, localTracked, remoteTracked } or nil
M.fpBroadcastDone = false
M.vote = nil    -- { prompt, options = {...}, votes = { [peerId] = idx }, myVote = nil }

-- Read-only DJB2/FNV-style 32-bit hash over watched quest facts + tracked journal quest ID (zero save mutation!)
local function fnv1aHex(str)
    local h = 5381
    for i = 1, #str do
        local b = string.byte(str, i)
        h = (h * 33 + b) % 4294967296
    end
    return string.format("%08x", h)
end

function M.computeFingerprint()
    local parts = {}
    local tracked = ""
    if NightLinkBridge and NightLinkBridge.GetTrackedQuestId then
        local okQ, qid = pcall(function() return NightLinkBridge.GetTrackedQuestId() end)
        if okQ and type(qid) == "string" then tracked = qid end
    end
    table.insert(parts, "t=" .. tracked)
    for _, factName in ipairs(M.watched) do
        local ok, val = pcall(function() return NightLinkBridge.GetQuestFact(factName) end)
        local v = (ok and tonumber(val)) and math.floor(tonumber(val)) or 0
        table.insert(parts, factName .. "=" .. tostring(v))
    end
    local fp = fnv1aHex(table.concat(parts, ";"))
    M.localFingerprint = fp
    M.localTrackedQuest = tracked
    return fp, tracked
end

function M.broadcastFingerprint()
    local fp, tracked = M.computeFingerprint()
    pcall(NightLink_SendEvent, "save_fp", fp .. "|" .. tracked)
end

function M.handleFingerprint(peerId, payload, peerName)
    local bar = string.find(payload, "|", 1, true)
    local rfp = bar and string.sub(payload, 1, bar - 1) or payload
    local rtracked = bar and string.sub(payload, bar + 1) or ""
    if peerId ~= nil then
        M.peerFingerprints[peerId] = { fp = rfp, tracked = rtracked, name = peerName or ("P" .. tostring(peerId)) }
    end
    if M.localFingerprint == "" then M.computeFingerprint() end
    if rfp ~= "" and M.localFingerprint ~= "" and rfp ~= M.localFingerprint then
        M.saveMismatch = {
            peerName = peerName or ("Player " .. tostring(peerId)),
            localTracked = M.localTrackedQuest,
            remoteTracked = rtracked,
        }
    else
        M.saveMismatch = nil
    end
end

function M.isAllowed(factName)
    if type(factName) ~= "string" or factName == "" then return false end
    local lower = string.lower(factName)
    for _, pfx in ipairs(M.ALLOW_PREFIXES) do
        if string.sub(lower, 1, #pfx) == pfx then
            return true
        end
    end
    return false
end

function M.sendFact(factName, value, now)
    if not M.enabled then return false end
    if not M.isAllowed(factName) then return false end
    local exp = M.suppress[factName]
    if exp and (now or 0) < exp then return false end
    pcall(NightLink_SendEvent, "qfact", string.format("%s|%d", factName, math.floor(value or 0)))
    return true
end

function M.handleFact(payload, now)
    if not M.enabled then return false end
    local bar = string.find(payload, "|", 1, true)
    if not bar then return false end
    local factName = string.sub(payload, 1, bar - 1)
    local val = tonumber(string.sub(payload, bar + 1)) or 0
    if not M.isAllowed(factName) then return false end

    M.suppress[factName] = (now or 0) + M.SUPPRESS_SECONDS
    M.lastVals[factName] = math.floor(val)
    local ok = pcall(function() NightLinkBridge.SetQuestFact(factName, math.floor(val)) end)
    return ok
end

function M.tick(dt, now, isHost, connected)
    if connected and not M.fpBroadcastDone then
        M.fpBroadcastDone = true
        M.broadcastFingerprint()
    end
    if not (M.enabled and isHost and connected) then return end
    M.pollTimer = M.pollTimer + (dt or 0)
    if M.pollTimer < M.POLL_INTERVAL then return end
    M.pollTimer = 0

    for _, factName in ipairs(M.watched) do
        local ok, val = pcall(function() return NightLinkBridge.GetQuestFact(factName) end)
        if ok and tonumber(val) ~= nil then
            local v = math.floor(tonumber(val))
            local prev = M.lastVals[factName]
            if prev ~= nil and prev ~= v then
                M.sendFact(factName, v, now)
            end
            M.lastVals[factName] = v
        end
    end
end

-- Dialogue / Party Voting ---------------------------------------------------------------------

function M.startVote(prompt, options, localId)
    if not prompt or prompt == "" or type(options) ~= "table" or #options == 0 then return end
    M.vote = {
        prompt = prompt,
        options = options,
        votes = {},
        myVote = nil,
    }
    local payload = prompt .. "|" .. table.concat(options, ";")
    pcall(NightLink_SendEvent, "vote_start", payload)
end

function M.handleVoteStart(payload)
    local bar = string.find(payload, "|", 1, true)
    if not bar then return end
    local prompt = string.sub(payload, 1, bar - 1)
    local rest = string.sub(payload, bar + 1)
    local opts = {}
    for o in string.gmatch(rest, "[^;]+") do
        if o ~= "" then table.insert(opts, o) end
    end
    if #opts == 0 then return end
    M.vote = { prompt = prompt, options = opts, votes = {}, myVote = nil }
end

function M.castVote(optionIdx, localId)
    if not M.vote then return end
    M.vote.myVote = optionIdx
    M.vote.votes[localId or 0] = optionIdx
    pcall(NightLink_SendEvent, "vote_cast", tostring(optionIdx))
end

function M.handleVoteCast(peerId, payload)
    if not M.vote then return end
    local idx = tonumber(payload)
    if idx and peerId then
        M.vote.votes[peerId] = idx
    end
end

function M.voteCount(optionIdx)
    if not M.vote then return 0 end
    local n = 0
    for _, v in pairs(M.vote.votes) do
        if v == optionIdx then n = n + 1 end
    end
    return n
end

function M.clearVote()
    M.vote = nil
end

function M.addWatchedFact(factName)
    if type(factName) ~= "string" or factName == "" then return false end
    for _, f in ipairs(M.watched) do
        if f == factName then return true end
    end
    table.insert(M.watched, factName)
    return true
end

function M.reset()
    M.suppress = {}
    M.lastVals = {}
    M.pollTimer = 0
    M.localFingerprint = ""
    M.localTrackedQuest = ""
    M.peerFingerprints = {}
    M.saveMismatch = nil
    M.fpBroadcastDone = false
    M.vote = nil
end

return M
