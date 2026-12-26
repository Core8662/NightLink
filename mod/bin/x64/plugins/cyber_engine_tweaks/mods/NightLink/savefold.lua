-- NightLink v1.0.0 - Co-op Session Character Snapshot (safe non-destructive backup).

local M = {}

M.PATH = "nightlink_snapshot.txt"

function M.saveSnapshot()
    local ok, data = pcall(function() return NightLinkBridge.ExportSnapshot() end)
    if not ok or type(data) ~= "string" or data == "" then
        return false, "Load into the game world first"
    end
    local fh = io.open(M.PATH, "w")
    if not fh then
        return false, "Could not write " .. M.PATH
    end
    fh:write("# NightLink Co-op Session Snapshot\n")
    fh:write("timestamp=" .. tostring(os.date("%Y-%m-%d %H:%M:%S")) .. "\n")
    fh:write(data .. "\n")
    fh:close()
    return true, "Saved " .. M.PATH
end

function M.restoreEddies()
    local fh = io.open(M.PATH, "r")
    if not fh then return false, "No " .. M.PATH .. " found" end
    local text = fh:read("*a") or ""
    fh:close()
    local money = tonumber(string.match(text, "money=(%d+)"))
    if not money then return false, "No eddies value in snapshot" end
    local ok = pcall(function() NightLinkBridge.RestoreSnapshotEddies(money) end)
    return ok, ok and ("Restored eddies to " .. tostring(money)) or "Restore failed"
end

return M
