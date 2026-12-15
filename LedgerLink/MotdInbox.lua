-- Reader for the Raid Ledger Companion inbox (ledgerlink-inbox v1, Raid Ledger
-- ROK-2461): the guild MOTDs the hub wants, written by the Companion into
-- Inbox.lua as `RaidLedgerInbox = [=[<JSON>]=]`.
--
-- The string is DATA: it is decoded with the addon's JSON reader inside pcall
-- and never run as Lua. Anything that is not exactly the pinned shape
-- (contract/ledgerlink-inbox/v1) means "nothing wanted", silently: a bad file is
-- the Companion's bug, not the officer's chore. /rl probe says why.
--
-- `motdSha256` is NOT verified here (the addon has no SHA-256): it is only an
-- opaque version key for "already announced this text". The text itself is
-- guarded below, and the officer reads it before clicking.
local _, ns = ...

local Json = ns.Json
local MotdInbox = {}
ns.MotdInbox = MotdInbox

MotdInbox.GLOBAL = "RaidLedgerInbox"
MotdInbox.VERSION = 1
MotdInbox.MAX_GUILDS = 20     -- LEDGERLINK_INBOX_MAX_GUILDS
MotdInbox.MAX_BYTES = 65536   -- LEDGERLINK_INBOX_FILE_MAX_BYTES
MotdInbox.MAX_MOTD = 255      -- UTF-16 units
MotdInbox.MAX_NAME = 64       -- UTF-16 units

local TOP_KEYS = { inboxVersion = true, guilds = true }
local ENTRY_TYPES = {
    hubGuildId = "number", region = "string", guildName = "string", guildNameKey = "string",
    realm = "string", motd = "string", motdSha256 = "string", hubUpdatedAt = "string",
}
local ENTRY_KEY_COUNT = 8

-- The length of `s` in UTF-16 units (how the contract counts), or nil when it
-- is not text the hub could have sent: malformed UTF-8 (an overlong form or an
-- encoded surrogate included), a C0 / C1 control character or DEL. `multiline`
-- lets "\n" and "\r" through (the MOTD rule); a tab never passes.
local function units(s, multiline)
    local count, i, len = 0, 1, #s
    while i <= len do
        local lead = s:byte(i)
        local size, min, cp
        if lead < 0x80 then size, min, cp = 1, 0, lead
        elseif lead >= 0xC2 and lead <= 0xDF then size, min, cp = 2, 0x80, lead - 0xC0
        elseif lead >= 0xE0 and lead <= 0xEF then size, min, cp = 3, 0x800, lead - 0xE0
        elseif lead >= 0xF0 and lead <= 0xF4 then size, min, cp = 4, 0x10000, lead - 0xF0
        else return nil end
        for j = i + 1, i + size - 1 do
            local b = s:byte(j)
            if not b or b < 0x80 or b > 0xBF then return nil end
            cp = cp * 64 + (b - 0x80)
        end
        if cp < min or cp > 0x10FFFF or (cp >= 0xD800 and cp <= 0xDFFF) then return nil end
        if cp < 0x20 and not (multiline and (cp == 10 or cp == 13)) then return nil end
        if cp >= 0x7F and cp <= 0x9F then return nil end
        count, i = count + (size == 4 and 2 or 1), i + size
    end
    return count
end

local function oneLine(s, max)
    local n = units(s, false)
    return n ~= nil and n >= 1 and n <= max
end

-- Whether `entry` is an object with exactly the eight contract keys, each of
-- its contract type (`realm` may also be JSON null).
local function shaped(entry)
    if type(entry) ~= "table" or Json.isArray(entry) then return false end
    local count = 0
    for key, value in pairs(entry) do
        local want = ENTRY_TYPES[key]
        if not want then return false end
        if type(value) ~= want and not (key == "realm" and value == Json.null) then return false end
        count = count + 1
    end
    return count == ENTRY_KEY_COUNT
end

-- Whether a shaped entry's values follow the contract's rules. An entry that
-- does not can never match a guild: its text never reaches the prompt.
local function valid(entry)
    if not ns.Identity.REGIONS[entry.region] then return false end
    if not oneLine(entry.guildName, MotdInbox.MAX_NAME) or not oneLine(entry.guildNameKey, MotdInbox.MAX_NAME) then
        return false
    end
    if entry.realm ~= Json.null and not oneLine(entry.realm, MotdInbox.MAX_NAME) then return false end
    local motdUnits = units(entry.motd, true)
    if not motdUnits or motdUnits < 1 or motdUnits > MotdInbox.MAX_MOTD then return false end
    if #entry.motdSha256 ~= 64 or string.find(entry.motdSha256, "[^0-9a-f]") then return false end
    return string.find(entry.hubUpdatedAt, "^%d%d%d%d%-%d%d%-%d%dT%d%d:%d%d:%d%d%.%d%d%dZ$") ~= nil
end

--- The usable entries of an inbox JSON text, how many entries were dropped for
--- a bad value, and (when the whole inbox is refused) why. Never raises.
function MotdInbox.Parse(text)
    if type(text) ~= "string" then return {}, 0, "not a string" end
    if #text > MotdInbox.MAX_BYTES then return {}, 0, "over 64 KiB" end
    local ok, inbox = pcall(Json.decode, text)
    if not ok then return {}, 0, "not JSON" end
    if type(inbox) ~= "table" or Json.isArray(inbox) then return {}, 0, "not an inbox object" end
    for key in pairs(inbox) do
        if not TOP_KEYS[key] then return {}, 0, "unknown key" end
    end
    if inbox.inboxVersion ~= MotdInbox.VERSION then return {}, 0, "not inboxVersion 1" end
    local guilds = inbox.guilds
    if type(guilds) ~= "table" or not Json.isArray(guilds) or #guilds > MotdInbox.MAX_GUILDS then
        return {}, 0, "guilds is not an array of at most 20"
    end
    local lastId = 0
    for _, entry in ipairs(guilds) do
        if not shaped(entry) then return {}, 0, "an entry is not the pinned shape" end
        local id = entry.hubGuildId
        if id ~= math.floor(id) or id < 1 or id >= 2 ^ 53 then return {}, 0, "a hubGuildId is not a positive integer" end
        -- Sorted by hubGuildId ascending, no duplicates.
        if id <= lastId then return {}, 0, "entries are not sorted by hubGuildId" end
        lastId = id
    end
    local entries, dropped = {}, 0
    for _, entry in ipairs(guilds) do
        if valid(entry) then entries[#entries + 1] = entry else dropped = dropped + 1 end
    end
    return entries, dropped, nil
end

MotdInbox.entries, MotdInbox.dropped, MotdInbox.reason = {}, 0, "not loaded"

--- ADDON_LOADED (ns.Init): read the Companion's file once. The game loads
--- Inbox.lua only at UI load, so there is nothing to re-read later.
function MotdInbox.Load()
    local text = _G[MotdInbox.GLOBAL]
    if text == nil then
        MotdInbox.entries, MotdInbox.dropped, MotdInbox.reason = {}, 0, "no inbox written"
        return 0
    end
    MotdInbox.entries, MotdInbox.dropped, MotdInbox.reason = MotdInbox.Parse(text)
    return #MotdInbox.entries
end

local function matches(entry, region, guildName, realm)
    if entry.region ~= region then return false end
    -- string.lower folds ASCII only: a non-ASCII name must match `guildName` exactly.
    if entry.guildNameKey ~= string.lower(guildName) and entry.guildName ~= guildName then return false end
    return entry.realm == Json.null or entry.realm == realm
end

--- The one entry wanted for this character's guild, or nil and why not. Two
--- matching entries (two hubs with a guild of this name) mean nothing is
--- wanted: neither hub may silently win.
function MotdInbox.Wanted(region, guildName, realm)
    if type(region) ~= "string" or type(guildName) ~= "string" or guildName == "" then return nil, "no guild" end
    local found
    for _, entry in ipairs(MotdInbox.entries) do
        if matches(entry, region, guildName, realm) then
            if found then return nil, "two entries match this guild" end
            found = entry
        end
    end
    if not found then return nil, "no entry for this guild" end
    return found
end

--- The stored key of an entry's guild: region, realm (empty when not compared)
--- and name key. Never the MOTD text.
function MotdInbox.GuildKey(entry)
    return entry.region .. "|" .. (entry.realm ~= Json.null and entry.realm or "") .. "|" .. entry.guildNameKey
end

--- `/rl probe` line: what the inbox holds and whether it names this guild.
function MotdInbox.ProbeLine()
    if MotdInbox.reason then return "inbox: nothing wanted (" .. MotdInbox.reason .. ")" end
    local _, why = MotdInbox.Wanted(ns.Identity.RegionName(), ns.Guild and ns.Guild.Name() or nil,
        ns.SafeCall(GetRealmName))
    return string.format("inbox: %d entr%s (%d dropped), match: %s", #MotdInbox.entries,
        #MotdInbox.entries == 1 and "y" or "ies", MotdInbox.dropped, why or "yes")
end
