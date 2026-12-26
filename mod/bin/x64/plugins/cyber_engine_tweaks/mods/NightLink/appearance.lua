-- NightLink v0.2 - Appearance & equipped clothing visual sync.

local M = {}

M.lastSent = ""
M.checkTimer = 0
M.CHECK_INTERVAL = 1.0

local function readLocalLook()
    if type(NightLinkBridge) == "table" or type(NightLinkBridge) == "userdata" then
        local ok, res = pcall(function() return NightLinkBridge.ReadAppearance() end)
        if ok and type(res) == "string" and res ~= "" then
            return res
        end
    end
    return "F|"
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

-- Parses "F|Items.A,Items.B" -> gender ("M"/"F"), items array
function M.parse(payload)
    if type(payload) ~= "string" or payload == "" then
        return "F", {}
    end
    local bar = string.find(payload, "|", 1, true)
    local gender = bar and string.sub(payload, 1, bar - 1) or "F"
    if gender ~= "M" then gender = "F" end
    local rest = bar and string.sub(payload, bar + 1) or ""
    local items = {}
    if rest ~= "" then
        for rec in string.gmatch(rest, "[^,]+") do
            if rec ~= "" and not string.match(rec, "^<") then
                table.insert(items, rec)
            end
        end
    end
    return gender, items
end

function M.reset()
    M.lastSent = ""
    M.checkTimer = 0
end

return M
