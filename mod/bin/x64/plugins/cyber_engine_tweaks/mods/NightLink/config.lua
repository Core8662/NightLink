-- NightLink v1.0.0 - Persistent configuration (stored as nightlink_config.json).

local M = {}

M.PATH = "nightlink_config.json"

M.defaults = {
    name = "Choom",
    ip = "127.0.0.1",
    port = 27077,
    useRelay = false,
    relayIp = "127.0.0.1",
    relayPort = 27078,
    roomCode = "NC77",
    roomPassword = "",
    puppetPreset = 1,
    friendlyFire = false,
    npcSync = true,
    maxNpcs = 12,
    questSync = false,
    heatSync = false, -- independent wanted levels per player by default
    propSync = true,
    deviceSync = true,
    pvp60Hz = false,
    interpDelayMs = 60,
    voiceEnabled = false,
    voiceVolume = 1.0,
    hudEnabled = true,
    hudYPercent = 36,
    nameplates = true,
}

function M.load(target)
    local out = {}
    for k, v in pairs(M.defaults) do out[k] = v end
    local fh = io.open(M.PATH, "r")
    if not fh then return out end
    local raw = fh:read("*a") or ""
    fh:close()
    if type(json) == "table" and type(json.decode) == "function" then
        local ok, parsed = pcall(json.decode, raw)
        if ok and type(parsed) == "table" then
            for k, v in pairs(parsed) do
                if M.defaults[k] ~= nil then out[k] = v end
            end
        end
    end
    if type(target) == "table" then
        for k, v in pairs(out) do target[k] = v end
    end
    return out
end

function M.save(cfg)
    if type(json) ~= "table" or type(json.encode) ~= "function" then return false end
    local payload = {}
    for k in pairs(M.defaults) do
        if cfg[k] ~= nil then payload[k] = cfg[k] end
    end
    local ok, encoded = pcall(json.encode, payload)
    if not ok or type(encoded) ~= "string" then return false end
    local fh = io.open(M.PATH, "w")
    if not fh then return false end
    fh:write(encoded)
    fh:close()
    return true
end

return M
