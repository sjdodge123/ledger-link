-- MotdInbox.lua (Raid Ledger ROK-2461): the Companion's Inbox.lua read as DATA,
-- never as code. Every pinned valid fixture parses; every pinned invalid one
-- that Lua can detect yields nothing wanted; the matching rule (region, name
-- key, realm) picks at most one entry. Shapes: contract/ledgerlink-inbox/v1.
local loadAddon = require("spec.support.load_addon")

local FIXTURES = "contract/ledgerlink-inbox/v1/fixtures/"

local function read(path)
    local f = assert(io.open(path, "rb"))
    local text = f:read("*a")
    f:close()
    return text
end

local function names(dir, ext)
    local out = {}
    local p = assert(io.popen("ls " .. FIXTURES .. dir .. "*." .. ext))
    for path in p:lines() do
        local name = path:match("([^/]+)%." .. ext .. "$")
        if name ~= "EXPECTED" then out[#out + 1] = name end -- invalid/EXPECTED.json maps the cases, it is not one
    end
    p:close()
    table.sort(out)
    return out
end

-- What the addon does with each pinned invalid fixture. "refused" = the whole
-- inbox is rejected; "dropped" = the entry never matches; "accepted" = only the
-- hub's Zod schema can tell (the addon has no SHA-256, by design).
local INVALID = {
    ["unknown-top-key"] = "refused", ["unknown-entry-key"] = "refused", ["inbox-version-2"] = "refused",
    ["too-many-guilds"] = "refused", ["unsorted-guilds"] = "refused", ["duplicate-guild"] = "refused",
    ["motd-too-long"] = "dropped", ["motd-empty"] = "dropped", ["motd-control-char"] = "dropped",
    ["motd-sha-uppercase"] = "dropped", ["region-na"] = "dropped", ["realm-empty"] = "dropped",
    ["name-control-char"] = "dropped", ["name-key-control-char"] = "dropped", ["realm-control-char"] = "dropped",
    ["motd-lone-surrogate"] = "dropped", ["name-lone-surrogate"] = "dropped",
    ["motd-sha-mismatch"] = "accepted",
}

describe("MotdInbox", function()
    local ns, Json, Inbox

    before_each(function()
        _G.RaidLedgerInbox = nil
        ns = loadAddon()
        Json, Inbox = ns.Json, ns.MotdInbox
    end)
    after_each(function() _G.RaidLedgerInbox = nil end)

    local REMOVE = {}
    local function entry(over)
        local e = {
            hubGuildId = 7, region = "us", guildName = "Lantern Wardens 7", guildNameKey = "lantern wardens 7",
            realm = Json.null, motd = "Raid night Thursday at 8.", motdSha256 = string.rep("ab", 32),
            hubUpdatedAt = "2026-12-01T18:30:00.000Z",
        }
        for k, v in pairs(over or {}) do
            if v == REMOVE then e[k] = nil else e[k] = v end
        end
        return e
    end
    local function inbox(...)
        return Json.encode({ inboxVersion = 1, guilds = Json.array({ ... }) })
    end

    describe("pinned fixtures", function()
        it("parses every valid fixture to exactly its guilds", function()
            local cases = names("", "json")
            assert.same({ "empty", "max-guilds", "one-guild", "realmed-guild", "tricky-text" }, cases)
            for _, case in ipairs(cases) do
                local text = read(FIXTURES .. case .. ".json")
                local entries, dropped, reason = Inbox.Parse(text)
                assert.is_nil(reason, case)
                assert.equal(0, dropped, case)
                assert.same(Json.decode(text).guilds, entries, case)
            end
            assert.equal(20, #Inbox.Parse(read(FIXTURES .. "max-guilds.json")))
        end)

        it("reads each golden Inbox.lua string to the same entries as its JSON", function()
            for _, case in ipairs(names("inbox-lua/", "lua")) do
                local chunk = assert(loadfile(FIXTURES .. "inbox-lua/" .. case .. ".lua"))
                local env = {}
                setfenv(chunk, env)
                chunk()
                assert.is_string(env.RaidLedgerInbox, case)
                local entries, dropped, reason = Inbox.Parse(env.RaidLedgerInbox)
                assert.is_nil(reason, case)
                assert.equal(0, dropped, case)
                assert.same(Json.decode(read(FIXTURES .. case .. ".json")).guilds, entries, case)
            end
        end)

        it("keeps the tricky MOTD byte-exact", function()
            local entries = Inbox.Parse(read(FIXTURES .. "tricky-text.json"))
            assert.equal('Close ]] and ]=] and ]==] here: "quoted" back\\slash\nsecond line', entries[1].motd)
        end)

        it("has a decision for every pinned invalid fixture", function()
            local listed = {}
            for name in pairs(INVALID) do listed[#listed + 1] = name end
            table.sort(listed)
            assert.same(names("invalid/", "json"), listed)
        end)

        for name, outcome in pairs(INVALID) do
            it("invalid/" .. name .. ".json is " .. outcome, function()
                local entries, dropped, reason = Inbox.Parse(read(FIXTURES .. "invalid/" .. name .. ".json"))
                if outcome == "refused" then
                    assert.is_string(reason)
                    assert.same({}, entries)
                elseif outcome == "dropped" then
                    assert.is_nil(reason)
                    assert.same({}, entries)
                    assert.equal(1, dropped)
                else
                    -- Accepted by design: motdSha256 is an opaque version key, never verified in Lua.
                    assert.is_nil(reason)
                    assert.equal(1, #entries)
                end
            end)
        end
    end)

    describe("anything that is not an inbox", function()
        it("is nothing wanted, with a reason and no error", function()
            for _, value in ipairs({ 42, true, {}, "", "not json", "[]", '"text"', "null", "{}",
                '{"inboxVersion":1}', '{"inboxVersion":"1","guilds":[]}', '{"inboxVersion":1,"guilds":{}}',
                '{"inboxVersion":1,"guilds":[]} trailing', '{"inboxVersion":1,"guilds":[7]}',
                '{"inboxVersion":1,"guilds":[[]]}' }) do
                local entries, dropped, reason = Inbox.Parse(value)
                assert.same({}, entries, tostring(value))
                assert.equal(0, dropped)
                assert.is_string(reason, tostring(value))
            end
            local entries, _, reason = Inbox.Parse(nil)
            assert.same({}, entries)
            assert.is_string(reason)
        end)

        it("refuses a text over 64 KiB before decoding it", function()
            local decoded = false
            local decode = Json.decode
            Json.decode = function(...) decoded = true return decode(...) end
            local _, _, reason = Inbox.Parse(inbox(entry()) .. string.rep(" ", 65536))
            Json.decode = decode
            assert.equal("over 64 KiB", reason)
            assert.is_false(decoded)
        end)

        it("refuses the whole inbox for a missing key, a wrong type or a bad or repeated id in any entry", function()
            for _, over in ipairs({
                { motd = REMOVE }, { hubUpdatedAt = REMOVE }, { realm = REMOVE }, { realm = 5 }, { motd = 5 },
                { hubGuildId = "7" }, { motd = Json.null }, { guildName = Json.null }, { extra = "x" },
                { hubGuildId = 0 }, { hubGuildId = -3 }, { hubGuildId = 7.5 }, { hubGuildId = 1 },
            }) do
                local entries, _, reason = Inbox.Parse(inbox(entry({ hubGuildId = 1 }), entry(over)))
                assert.same({}, entries)
                assert.is_string(reason)
            end
        end)
    end)

    describe("entry guards", function()
        local function kept(over)
            local entries, dropped, reason = Inbox.Parse(inbox(entry(over)))
            assert.is_nil(reason)
            assert.equal(1, #entries + dropped)
            return #entries == 1
        end

        it("keeps a plain entry, and newlines in the MOTD", function()
            assert.is_true(kept())
            assert.is_true(kept({ motd = "line one\nline two\r\nline three" }))
            assert.is_true(kept({ realm = "Mossreach" }))
        end)

        it("drops a MOTD with a control character, a tab, DEL or a C1 character", function()
            for _, motd in ipairs({ "a\0b", "a\7b", "a\tb", "a\11b", "a\12b", "a\27b", "a\31b", "a\127b",
                "a\194\128b", "a\194\133b", "a\194\159b" }) do
                assert.is_false(kept({ motd = motd }), string.format("%q", motd))
            end
            assert.is_true(kept({ motd = "a\194\160b" })) -- U+00A0, the first character after C1
        end)

        it("drops a MOTD that is not well-formed UTF-8", function()
            for _, motd in ipairs({ "a\255b", "a\128b", "caf\195", "a\192\128b", "a\224\128\128b",
                "a\237\160\128b", "a\244\144\128\128b", "a\240\159\152" }) do
                assert.is_false(kept({ motd = motd }), string.format("%q", motd))
            end
        end)

        it("counts the MOTD in UTF-16 units: 255 pass, 256 do not", function()
            assert.is_true(kept({ motd = string.rep("m", 255) }))
            assert.is_false(kept({ motd = string.rep("m", 256) }))
            assert.is_true(kept({ motd = string.rep("\195\169", 255) }))            -- 255 x e-acute: 510 bytes
            assert.is_true(kept({ motd = string.rep("\240\159\152\128", 127) .. "m" })) -- 127 emoji = 254 units
            assert.is_false(kept({ motd = string.rep("\240\159\152\128", 128) }))   -- 256 units
            assert.is_false(kept({ motd = "" }))
        end)

        it("drops a bad version key, region, name, realm or timestamp", function()
            for _, over in ipairs({
                { motdSha256 = string.rep("AB", 32) }, { motdSha256 = string.rep("ab", 31) },
                { motdSha256 = string.rep("ab", 33) }, { motdSha256 = string.rep("ag", 32) },
                { region = "na" }, { region = "US" }, { region = "" },
                { guildName = "" }, { guildName = string.rep("n", 65) }, { guildName = "two\nlines" },
                { guildNameKey = "" }, { guildNameKey = "tab\there" },
                { realm = "" }, { realm = "Moss\nreach" }, { realm = string.rep("r", 65) },
                { hubUpdatedAt = "2026-12-01" }, { hubUpdatedAt = "2026-12-01T18:30:00Z" }, { hubUpdatedAt = "" },
            }) do
                local key = next(over)
                assert.is_false(kept(over), key .. " = " .. tostring(over[key]))
            end
        end)

        it("a dropped entry does not take its neighbours with it", function()
            local entries, dropped, reason = Inbox.Parse(inbox(
                entry({ hubGuildId = 1, guildNameKey = "first" }),
                entry({ hubGuildId = 2, motd = "bell \7" }),
                entry({ hubGuildId = 3, guildNameKey = "third" })))
            assert.is_nil(reason)
            assert.equal(1, dropped)
            assert.same({ "first", "third" }, { entries[1].guildNameKey, entries[2].guildNameKey })
        end)
    end)

    describe("Load", function()
        local function reload(value)
            _G.RaidLedgerInbox = value
            ns = loadAddon()
            Json, Inbox = ns.Json, ns.MotdInbox
        end

        it("reads the global the Companion wrote, at Init", function()
            reload(read(FIXTURES .. "one-guild.json"))
            assert.equal(1, #Inbox.entries)
            assert.is_nil(Inbox.reason)
            assert.equal("lantern wardens 7", Inbox.entries[1].guildNameKey)
        end)

        it("with the shipped stub (no global) wants nothing and says nothing", function()
            reload(nil)
            assert.same({}, Inbox.entries)
            assert.equal("no inbox written", Inbox.reason)
            assert.same({}, WowStub.printed)
        end)

        it("a non-string, bad JSON or Lua source is nothing wanted, silently, and is never run", function()
            local ran = false
            for _, value in ipairs({ 7, true, { guilds = {} }, function() ran = true end, "{", "RaidLedgerRan = true",
                "return os.exit()" }) do
                reload(value)
                assert.same({}, Inbox.entries)
                assert.is_string(Inbox.reason)
                assert.same({}, WowStub.printed)
            end
            assert.is_false(ran)
            assert.is_nil(rawget(_G, "RaidLedgerRan"))
        end)

        it("repairs LedgerLinkDB.motdPrompt to a table", function()
            reload(nil)
            assert.same({}, LedgerLinkDB.motdPrompt)
            LedgerLinkDB.motdPrompt = "broken"
            ns.Init()
            assert.same({}, LedgerLinkDB.motdPrompt)
        end)
    end)

    describe("Wanted (matching)", function()
        local function load(...)
            _G.RaidLedgerInbox = inbox(...)
            Inbox.Load()
        end

        it("matches region, the lower-cased name key, and no realm when realm is null", function()
            load(entry())
            assert.equal(7, Inbox.Wanted("us", "Lantern Wardens 7", "Forever").hubGuildId)
            assert.equal(7, Inbox.Wanted("us", "LANTERN wardens 7", "Anywhere").hubGuildId)
            assert.equal(7, Inbox.Wanted("us", "Lantern Wardens 7", nil).hubGuildId)
        end)

        it("does not match another region or another name", function()
            load(entry())
            local found, why = Inbox.Wanted("eu", "Lantern Wardens 7", "Forever")
            assert.is_nil(found)
            assert.equal("no entry for this guild", why)
            assert.is_nil(Inbox.Wanted("us", "Lantern Wardens 8", "Forever"))
            assert.is_nil(Inbox.Wanted("us", "", "Forever"))
            assert.is_nil(Inbox.Wanted("us", nil, "Forever"))
            assert.is_nil(Inbox.Wanted(nil, "Lantern Wardens 7", "Forever"))
        end)

        it("compares the realm only when the entry names one", function()
            load(entry({ realm = "Mossreach" }))
            assert.equal(7, Inbox.Wanted("us", "Lantern Wardens 7", "Mossreach").hubGuildId)
            assert.is_nil(Inbox.Wanted("us", "Lantern Wardens 7", "Forever"))
            assert.is_nil(Inbox.Wanted("us", "Lantern Wardens 7", "mossreach"))
            assert.is_nil(Inbox.Wanted("us", "Lantern Wardens 7", nil))
        end)

        it("matches a non-ASCII name by its exact guildName, but not a case-only variant of it", function()
            -- The hub folds with Unicode ("\195\137clair" -> "\195\169clair"); string.lower cannot.
            load(entry({ guildName = "\195\137clair", guildNameKey = "\195\169clair" }))
            assert.equal(7, Inbox.Wanted("us", "\195\137clair", "Forever").hubGuildId)
            assert.equal(7, Inbox.Wanted("us", "\195\169clair", "Forever").hubGuildId) -- equals the key as is
            assert.is_nil(Inbox.Wanted("us", "\195\137CLAIR", "Forever")) -- lowers to "\195\137clair": no match (U5)
        end)

        it("wants nothing when two entries match the same guild", function()
            load(entry({ hubGuildId = 1 }), entry({ hubGuildId = 2, motd = "the other hub's text" }))
            local found, why = Inbox.Wanted("us", "Lantern Wardens 7", "Forever")
            assert.is_nil(found)
            assert.equal("two entries match this guild", why)
        end)

        it("still matches when the second same-named entry is for another region or realm", function()
            load(entry({ hubGuildId = 1 }), entry({ hubGuildId = 2, region = "eu" }),
                entry({ hubGuildId = 3, region = "kr", realm = "Mossreach" }))
            assert.equal(1, Inbox.Wanted("us", "Lantern Wardens 7", "Forever").hubGuildId)
            assert.equal(2, Inbox.Wanted("eu", "Lantern Wardens 7", "Forever").hubGuildId)
        end)

        it("keys a guild by region, realm and name key, never by its text", function()
            assert.equal("us||lantern wardens 7", Inbox.GuildKey(entry()))
            assert.equal("eu|Mossreach|kettle and crow",
                Inbox.GuildKey(entry({ region = "eu", realm = "Mossreach", guildNameKey = "kettle and crow" })))
        end)
    end)

    describe("/rl probe line", function()
        it("says why nothing is wanted, or whether an entry matches this guild", function()
            assert.equal("inbox: nothing wanted (no inbox written)", Inbox.ProbeLine())
            WowStub.state.guild = "Lantern Wardens 7"
            _G.RaidLedgerInbox = inbox(entry(), entry({ hubGuildId = 9, motd = "bell \7" }))
            Inbox.Load()
            assert.equal("inbox: 1 entry (1 dropped), match: yes", Inbox.ProbeLine())
            WowStub.state.guild = "Night Shift"
            assert.equal("inbox: 1 entry (1 dropped), match: no entry for this guild", Inbox.ProbeLine())
            _G.RaidLedgerInbox = "{"
            Inbox.Load()
            assert.equal("inbox: nothing wanted (not JSON)", Inbox.ProbeLine())
            assert.is_truthy(ns.Probe.Report():find("inbox: nothing wanted (not JSON)", 1, true))
        end)
    end)
end)
