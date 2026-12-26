-- NightLink v0.2 - Appearance & equipped clothing visual sync.

local M = {}

M.lastSent = ""
M.presetIdx = 1
M.checkTimer = 0
M.CHECK_INTERVAL = 1.0

local function readLocalLook()
    local base = "F|"
    if type(NightLinkBridge) == "table" or type(NightLinkBridge) == "userdata" then
        local ok, res = pcall(function() return NightLinkBridge.ReadAppearance() end)
        if ok and type(res) == "string" and res ~= "" then
            base = res
        end
    end
    return base .. "|" .. tostring(tonumber(M.presetIdx) or 1)
end

function M.broadcastNow()
    local look = readLocalLook()
    M.lastSent = look
    pcall(NightLink_SendEvent, "look", look)
    return look
end

function M.tick(dt, connected)
    if not connected then return end
    M.checkTimer = M.checkTimer + (dt or 0)
    if M.checkTimer < M.CHECK_INTERVAL then return end
    M.checkTimer = 0

    local look = readLocalLook()
    if look ~= "" and look ~= M.lastSent then
        M.lastSent = look
        pcall(NightLink_SendEvent, "look", look)
    end
end

-- Parses "F|Items.A,Items.B|2" -> gender ("M"/"F"), items array, presetIdx (1..5)
function M.parse(payload)
    if type(payload) ~= "string" or payload == "" then
        return "F", {}, 1
    end
    local bar1 = string.find(payload, "|", 1, true)
    local gender = bar1 and string.sub(payload, 1, bar1 - 1) or "F"
    if gender ~= "M" then gender = "F" end
    local rest = bar1 and string.sub(payload, bar1 + 1) or ""
    local bar2 = string.find(rest, "|", 1, true)
    local itemsPart = bar2 and string.sub(rest, 1, bar2 - 1) or rest
    local presetIdx = bar2 and tonumber(string.sub(rest, bar2 + 1)) or 1
    local items = {}
    if itemsPart ~= "" then
        for rec in string.gmatch(itemsPart, "[^,]+") do
            if rec ~= "" and not string.match(rec, "^<") then
                table.insert(items, rec)
            end
        end
    end
    return gender, items, presetIdx
end

function M.reset()
    M.lastSent = ""
    M.checkTimer = 0
end

return M
