-- Companion inbox (Raid Ledger ROK-2460, ledgerlink-inbox v1): the shipped
-- Inbox.lua is a comment-only stub, and every pinned golden Inbox.lua the
-- Companion would write loads as data whose string JSON-decodes (with the
-- addon's own decoder) to the matching fixture. Shapes: contract/ledgerlink-inbox/v1.
local FIXTURES = "contract/ledgerlink-inbox/v1/fixtures/"

local function read(path)
    local f = assert(io.open(path, "rb"))
    local text = f:read("*a")
    f:close()
    return text
end

local function loadJson()
    local ns = {}
    assert(loadfile("LedgerLink/Json.lua"))("LedgerLink", ns)
    return ns.Json
end

-- Runs a chunk with a fresh, empty environment; returns that environment.
local function runIsolated(source, name)
    local chunk = assert(loadstring(source, name))
    local env = {}
    setfenv(chunk, env)
    chunk()
    return env
end

local function goldenCases()
    local cases = {}
    local p = assert(io.popen("ls " .. FIXTURES .. "inbox-lua/*.lua"))
    for path in p:lines() do cases[#cases + 1] = path:match("([^/]+)%.lua$") end
    p:close()
    table.sort(cases)
    return cases
end

describe("Inbox.lua stub", function()
    it("ships with no assignment: RaidLedgerInbox stays nil and no global is defined", function()
        local before = {}
        for k in pairs(_G) do before[k] = true end
        assert(loadfile("LedgerLink/Inbox.lua"))("LedgerLink", {})
        assert.is_nil(rawget(_G, "RaidLedgerInbox"))
        local added = {}
        for k in pairs(_G) do
            if not before[k] then added[#added + 1] = tostring(k) end
        end
        assert.same({}, added)
    end)

    it("defines nothing even in an isolated environment", function()
        assert.same({}, runIsolated(read("LedgerLink/Inbox.lua"), "Inbox.lua"))
    end)

    it("is listed in the .toc right after DevMotdTest.lua", function()
        local toc = read("LedgerLink/LedgerLink.toc")
        assert.truthy(toc:find("\nDevMotdTest%.lua\r?\nInbox%.lua\r?\n"))
    end)
end)

describe("pinned golden Inbox.lua files", function()
    local Json = loadJson()
    local cases = goldenCases()

    it("covers every case, including the tricky-text one", function()
        assert.same({ "empty", "max-guilds", "one-guild", "realmed-guild", "tricky-text" }, cases)
    end)

    for _, case in ipairs(cases) do
        it(case .. ".lua sets RaidLedgerInbox to JSON equal to " .. case .. ".json", function()
            local env = runIsolated(read(FIXTURES .. "inbox-lua/" .. case .. ".lua"), case .. ".lua")
            local keys = {}
            for k in pairs(env) do keys[#keys + 1] = k end
            assert.same({ "RaidLedgerInbox" }, keys)
            assert.is_string(env.RaidLedgerInbox)
            local fromLua = Json.decode(env.RaidLedgerInbox)
            local expected = Json.decode(read(FIXTURES .. case .. ".json"))
            assert.same(expected, fromLua)
            assert.equal(1, fromLua.inboxVersion)
        end)
    end

    it("keeps the tricky MOTD byte-exact (brackets, quotes, backslash, newline)", function()
        local env = runIsolated(read(FIXTURES .. "inbox-lua/tricky-text.lua"), "tricky-text.lua")
        local motd = Json.decode(env.RaidLedgerInbox).guilds[1].motd
        assert.equal('Close ]] and ]=] and ]==] here: "quoted" back\\slash\nsecond line', motd)
    end)
end)
