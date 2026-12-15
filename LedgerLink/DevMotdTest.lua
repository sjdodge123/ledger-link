-- /rl dev motdtest (Raid Ledger ROK-2459, spike): can addon code set the guild
-- MOTD from a button click on WoW: Forever? C_GuildInfo.SetMOTD is marked
-- HasRestrictions + SecretArguments "AllowedWhenUntainted"; the getter with the
-- same flag works from LedgerLink while no addon restriction is on.
--
-- The command only opens a small window; the test runs from its button's
-- OnClick (the later "Update MOTD" button's path). It re-saves the text the
-- game already has, so nothing visibly changes, and records the latest run as
--
--   LedgerLinkDB.dev.motdSetTest = {
--       v = 1, at = <unix s>, build = "<version>.<build>", verdict = "allowed"|"blocked"|"skipped"|"pending",
--       reason = <why it did not run, or nil>, setter = "C_GuildInfo.SetMOTD"|"GuildSetMOTD"|nil,
--       modernPresent = bool, legacyPresent = bool, canEdit = bool|nil, restrictions = { <names> },
--       textLength = <bytes>, ok = bool, error = <text>|nil,
--       blockedBefore = n, blockedAfter = n, blockedLater = n|nil, -- every LedgerLink block (Blocked.count)
--       setterBlocked = n, otherBlocked = n, -- blocks since the call naming SetMOTD / anything else
--       motdEvent = bool, readBackMatches = bool|nil, settleSeconds = n, settledAt = <unix s>|nil,
--   }
--
-- Privacy (as DevSnapshot.lua): never the MOTD text, a name, realm, guild or
-- GUID; the text's length only. `/rl dev off` removes it with the dev table.
local _, ns = ...

local DevMotdTest = {}
ns.DevMotdTest = DevMotdTest

DevMotdTest.SETTLE_SECONDS = 3 -- ADDON_ACTION_BLOCKED / GUILD_MOTD may land after the call
local MAX_ERROR_BYTES = 256

local pending -- the record of the run still settling, or nil

local function blockedCount() return ns.Blocked.count end

-- Blocks whose function name contains "SetMOTD" (C_GuildInfo.SetMOTD,
-- GuildSetMOTD, or the local name below), from Blocked.byFn.
local function setterBlocks()
    local n = 0
    for fn, count in pairs(ns.Blocked.byFn) do
        if string.find(fn, "SetMOTD", 1, true) then n = n + count end
    end
    return n
end

-- The game names a blocked function by the name it was called under (Guild.lua:
-- "readGuildText()"), so the setter is called as `SetMOTD` here, never via pcall directly.
local function resave(SetMOTD, text) SetMOTD(text) end

local function modernSetter()
    local api = type(C_GuildInfo) == "table" and C_GuildInfo.SetMOTD
    return type(api) == "function" and api or nil
end

local function legacySetter()
    return type(GuildSetMOTD) == "function" and GuildSetMOTD or nil
end

local function buildText()
    local version, build = ns.SafeCall(GetBuildInfo)
    if not version then return nil end
    return tostring(version) .. "." .. tostring(build)
end

-- Error text without the MOTD (if the client echoed it) or a GUID.
local function errorText(e, motd)
    local s = tostring(e)
    if motd and motd ~= "" then
        local at = string.find(s, motd, 1, true)
        while at do
            s = string.sub(s, 1, at - 1) .. "<motd>" .. string.sub(s, at + #motd)
            at = string.find(s, motd, at + 6, true)
        end
    end
    s = string.gsub(s, "Player%-%d+%-%x+", "<guid>")
    return ns.Clip(s, MAX_ERROR_BYTES)
end

local function canEdit()
    if type(CanEditMOTD) ~= "function" then return nil end
    local ok, can = pcall(CanEditMOTD)
    if not ok then return nil end
    return can and true or false
end

local function say(msg) ns.Print("MOTD test: " .. msg) end

local function newRecord()
    return {
        v = 1, at = time(), build = buildText(), verdict = "skipped",
        modernPresent = modernSetter() ~= nil, legacyPresent = legacySetter() ~= nil,
        restrictions = ns.Blocked.ActiveRestrictions(), settleSeconds = DevMotdTest.SETTLE_SECONDS,
    }
end

local function store(record)
    if ns.DevSnapshot.Enabled() then LedgerLinkDB.dev.motdSetTest = record end
end

-- Why the test must not run now, or nil. Fills record.canEdit / textLength.
local function gate(record)
    if not ns.Guild.Name() then return "not in a guild" end
    if #record.restrictions > 0 then return "addon restriction active: " .. table.concat(record.restrictions, ", ") end
    record.canEdit = canEdit()
    if record.canEdit == nil then return "CanEditMOTD() missing or failed" end
    if not record.canEdit then return "this character cannot edit the MOTD" end
    if not ns.Guild.TextLoadedNow() then return "guild text not loaded yet (wait for the roster, then retry)" end
    if not (modernSetter() or legacySetter()) then return "no MOTD setter (C_GuildInfo.SetMOTD, GuildSetMOTD)" end
    return nil
end

local function finish(record, motd, seenBefore)
    if pending ~= record then return end
    pending = nil
    record.blockedLater = blockedCount()
    record.settledAt = time()
    if #ns.Blocked.ActiveRestrictions() == 0 then
        local text, blocked = ns.Guild.ReadMotd()
        if blocked then
            record.readBackMatches = nil
            record.readBackBlocked = true
        elseif text ~= nil then
            record.readBackMatches = text == motd
        end
    end
    record.setterBlocked = setterBlocks() - record.setterBlocksBefore
    record.otherBlocked = record.blockedLater - record.blockedBefore - record.setterBlocked
    record.setterBlocksBefore = nil
    local blocked = not record.ok or record.setterBlocked > 0
    record.verdict = blocked and "blocked" or "allowed"
    -- /rl dev off while settling removed the table: keep nothing.
    if not (ns.DevSnapshot.Enabled() and LedgerLinkDB.dev.motdSetTest == record) then return end
    local yesNo = function(v) return v == nil and "unknown" or (v and "yes" or "no") end
    local other = record.otherBlocked > 0
        and string.format(" %d other LedgerLink call(s) were blocked meanwhile, not the setter.", record.otherBlocked)
        or ""
    say(string.format("%s - %s %s (GUILD_MOTD seen before the run: %s, fired after it: %s, "
        .. "read back matches: %s).%s Saved for the Companion at your next /reload.",
        string.upper(record.verdict), record.setter, blocked and "was blocked or failed" or "ran with no block",
        yesNo(seenBefore), yesNo(record.motdEvent), yesNo(record.readBackMatches), other))
end

-- Why the text just read must not be re-saved, or nil. Re-saving "" would CLEAR
-- a MOTD the server has not sent yet, so an empty read never reaches the setter
-- (even after GUILD_MOTD: the stricter rule). A non-empty text the game itself
-- returned is safe to re-save whether or not GUILD_MOTD was seen this session.
local function textReason(motd, blocked, seen)
    if blocked then return "the MOTD read was blocked" end
    if type(motd) == "string" and motd ~= "" then return nil end
    if not seen then
        return "the MOTD reads empty and the game has not confirmed it this session (no GUILD_MOTD yet);"
            .. " nothing was changed (open the guild window, then retry)"
    end
    if type(motd) ~= "string" then return "could not read the current MOTD" end
    return "the MOTD read is empty, it may not have loaded yet; nothing was changed"
        .. " (open the guild window and try again)"
end

--- The button's OnClick: re-save the current MOTD, or record why not.
function DevMotdTest.Run()
    if not ns.DevSnapshot.Enabled() then
        say("dev mode is off (/rl dev on). Nothing ran.")
        return
    end
    if pending then
        say("the previous run is still settling; try again in a few seconds.")
        return
    end
    local record = newRecord()
    local reason = gate(record)
    -- Whether the login GUILD_MOTD was credited to this guild. Only an EMPTY read
    -- needs it (ROK-2459: it can be missed at login while the guild has a MOTD).
    local seen = ns.Guild.MotdSeenNow() and true or false
    local motd
    if not reason then
        local blocked
        motd, blocked = ns.Guild.ReadMotd() -- the one read: the setter gets exactly this text
        reason = textReason(motd, blocked, seen)
    end
    if reason then
        record.reason = reason
        store(record)
        say("skipped - " .. reason .. ".")
        return
    end
    record.textLength = #motd
    local setter = modernSetter()
    record.setter = setter and "C_GuildInfo.SetMOTD" or "GuildSetMOTD"
    setter = setter or legacySetter()
    record.verdict = "pending"
    record.motdEvent = false
    record.blockedBefore = blockedCount()
    record.setterBlocksBefore = setterBlocks()
    pending = record
    store(record)
    local ok, err = pcall(resave, setter, motd)
    record.ok = ok
    if not ok then record.error = errorText(err, motd) end
    record.blockedAfter = blockedCount()
    local after = type(C_Timer) == "table" and C_Timer.After
    if type(after) == "function" and pcall(after, DevMotdTest.SETTLE_SECONDS, function() finish(record, motd, seen) end) then
        return
    end
    record.noTimer = true
    finish(record, motd, seen)
end

function DevMotdTest.OnEvent(event)
    if event == "GUILD_MOTD" and pending then pending.motdEvent = true end
end

local events = CreateFrame("Frame")
DevMotdTest.events = events
pcall(events.RegisterEvent, events, "GUILD_MOTD")
events:SetScript("OnEvent", function(_, event) DevMotdTest.OnEvent(event) end)

local function window()
    if DevMotdTest.frame then return DevMotdTest.frame end
    local f = ns.UI.Window("LedgerLinkMotdTest", 360, 130)
    local title = ns.UI.Label(f, "Ledger Link: MOTD test (dev)")
    title:SetPoint("TOP", 0, -18)
    local note = ns.UI.Label(f, "Re-saves the current guild MOTD unchanged.", "GameFontHighlightSmall")
    note:SetPoint("TOP", 0, -42)
    local button = ns.UI.Button(f, "Re-save MOTD", 160, function() DevMotdTest.Run() end, "LedgerLinkMotdTestButton")
    button:SetPoint("BOTTOM", 0, 22)
    DevMotdTest.frame, DevMotdTest.button = f, button
    return f
end

--- /rl dev motdtest: open the window (dev mode only).
function DevMotdTest.Open()
    if not ns.DevSnapshot.Enabled() then
        ns.Print("Dev mode is off. /rl dev on first.")
        return
    end
    window():Show()
end
