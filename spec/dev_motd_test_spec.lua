-- /rl dev motdtest (Raid Ledger ROK-2459 spike): a dev-only window whose button
-- re-saves the guild MOTD unchanged with C_GuildInfo.SetMOTD and records the
-- outcome in LedgerLinkDB.dev.motdSetTest (latest run, never the text).
local loadAddon = require("spec.support.load_addon")

local function printedWith(text)
    for _, line in ipairs(WowStub.printed) do
        if line:find(text, 1, true) then return line end
    end
    return nil
end

local function contains(value, needle)
    if type(value) == "string" then return value:find(needle, 1, true) ~= nil end
    if type(value) == "table" then
        for k, v in pairs(value) do
            if contains(k, needle) or contains(v, needle) then return true end
        end
    end
    return false
end

describe("/rl dev motdtest", function()
    local ns, sets, legacySets, timers, setBehaviour
    local saved = {}

    before_each(function()
        ns = loadAddon()
        ns.Guild.OnEvent("GUILD_ROSTER_UPDATE") -- the guild text has loaded
        ns.Guild.OnEvent("GUILD_MOTD")
        for k, v in pairs(_G.C_GuildInfo) do saved[k] = v end
        sets, legacySets, timers, setBehaviour = {}, {}, {}, nil
        _G.C_GuildInfo.SetMOTD = function(text)
            sets[#sets + 1] = text
            if setBehaviour then setBehaviour() end
        end
        _G.GuildSetMOTD = function(text) legacySets[#legacySets + 1] = text end
        _G.CanEditMOTD = function() return true end
        _G.C_Timer = { After = function(_, fn) timers[#timers + 1] = fn end }
        ns.HandleSlash("dev on")
    end)
    after_each(function()
        _G.C_GuildInfo = {}
        for k, v in pairs(saved) do _G.C_GuildInfo[k] = v end
        _G.GuildSetMOTD, _G.CanEditMOTD, _G.C_Timer = nil, nil, nil
    end)

    local function click()
        ns.HandleSlash("dev motdtest")
        local button = WowStub.frames.LedgerLinkMotdTestButton
        assert.is_truthy(button, "the window has the test button")
        button.scripts.OnClick(button)
    end
    local function settle()
        for _, fn in ipairs(timers) do fn() end
    end
    local function record() return LedgerLinkDB.dev and LedgerLinkDB.dev.motdSetTest end

    it("with dev mode off says so and opens nothing", function()
        ns.HandleSlash("dev off")
        ns.HandleSlash("dev motdtest")
        assert.is_nil(WowStub.frames.LedgerLinkMotdTestButton)
        assert.is_truthy(printedWith("Dev mode is off"))
        assert.is_nil(LedgerLinkDB.dev)
    end)

    it("a click after dev mode was turned off calls nothing and stores nothing", function()
        ns.HandleSlash("dev motdtest")
        ns.HandleSlash("dev off")
        local button = WowStub.frames.LedgerLinkMotdTestButton
        button.scripts.OnClick(button)
        assert.same({}, sets)
        assert.is_nil(LedgerLinkDB.dev)
    end)

    for _, case in ipairs({
        { "the character cannot edit the MOTD", function() _G.CanEditMOTD = function() return false end end,
            "cannot edit" },
        { "CanEditMOTD is missing", function() _G.CanEditMOTD = nil end, "CanEditMOTD() missing" },
        { "combat lockdown", function() WowStub.state.inCombat = true end, "combat lockdown" },
        { "an encounter restriction", function()
            WowStub.state.restrictions[Enum.AddOnRestrictionType.Encounter] = true
        end, "Encounter" },
        { "the guild text has not loaded", function(reload) reload() end, "not loaded" },
        { "the MOTD cannot be read", function() WowStub.state.guildMotd = nil end, "could not read" },
    }) do
        it("does not call the setter when " .. case[1], function()
            case[2](function() -- a fresh session: no GUILD_MOTD / roster yet
                ns = loadAddon()
                ns.HandleSlash("dev on")
            end)
            click()
            assert.same({}, sets)
            assert.same({}, legacySets)
            assert.equal("skipped", record().verdict)
            assert.is_truthy(record().reason)
            assert.is_truthy(printedWith("MOTD test: skipped"))
        end)
    end

    it("an empty MOTD read never reaches the setter (it would clear the real one)", function()
        WowStub.state.guildMotd = ""
        click()
        assert.same({}, sets)
        assert.same({}, legacySets)
        assert.equal("skipped", record().verdict)
        assert.is_truthy(record().reason:find("empty", 1, true))
        assert.is_truthy(printedWith("MOTD test: skipped - the MOTD read is empty"))
    end)

    -- ROK-2459 live report: the login GUILD_MOTD was not credited to the guild,
    -- so every click skipped though the MOTD read fine.
    local function rosterOnly() -- a fresh session: roster loaded, GUILD_MOTD never seen
        ns = loadAddon()
        ns.HandleSlash("dev on")
        ns.Guild.OnEvent("GUILD_ROSTER_UPDATE")
        assert.is_true(ns.Guild.TextLoadedNow())
        assert.is_false(ns.Guild.MotdSeenNow())
    end

    it("GUILD_MOTD never seen, non-empty read: calls the setter once with that exact text", function()
        rosterOnly()
        local motd = WowStub.state.guildMotd
        click()
        assert.same({ motd }, sets)
        assert.same({}, legacySets)
        assert.is_nil(record().reason)
        settle()
        assert.equal("allowed", record().verdict)
        assert.equal(#motd, record().textLength)
        assert.is_truthy(printedWith("GUILD_MOTD seen before the run: no"))
    end)

    it("GUILD_MOTD never seen, empty read: skips and calls no setter", function()
        rosterOnly()
        WowStub.state.guildMotd = ""
        click()
        assert.same({}, sets)
        assert.same({}, legacySets)
        assert.equal("skipped", record().verdict)
        assert.is_truthy(record().reason:find("reads empty and the game has not confirmed it", 1, true))
        assert.is_truthy(record().reason:find("open the guild window", 1, true))
        WowStub.state.guildMotd = nil
        click()
        assert.same({}, sets)
        assert.is_truthy(record().reason:find("has not confirmed it", 1, true))
    end)

    it("GUILD_MOTD seen, empty read: still skipped as before", function()
        assert.is_true(ns.Guild.MotdSeenNow())
        WowStub.state.guildMotd = ""
        click()
        assert.same({}, sets)
        assert.is_truthy(record().reason:find("the MOTD read is empty", 1, true))
    end)

    it("a blocked MOTD read skips and calls no setter", function()
        rosterOnly()
        ns.Guild.ReadMotd = function() return nil, true end
        click()
        assert.same({}, sets)
        assert.same({}, legacySets)
        assert.equal("skipped", record().verdict)
        assert.is_truthy(record().reason:find("read was blocked", 1, true))
    end)

    it("allowed: calls SetMOTD once with the exact current text and records the outcome", function()
        local motd = WowStub.state.guildMotd
        setBehaviour = function() ns.DevMotdTest.OnEvent("GUILD_MOTD") end
        click()
        assert.same({ motd }, sets)
        assert.same({}, legacySets)
        assert.equal("pending", record().verdict)
        settle()
        local r = record()
        assert.equal("allowed", r.verdict)
        assert.equal("C_GuildInfo.SetMOTD", r.setter)
        assert.is_true(r.ok)
        assert.is_nil(r.error)
        assert.is_true(r.modernPresent)
        assert.is_true(r.legacyPresent)
        assert.is_true(r.canEdit)
        assert.same({}, r.restrictions)
        assert.equal(r.blockedBefore, r.blockedAfter)
        assert.equal(r.blockedBefore, r.blockedLater)
        assert.equal(0, r.setterBlocked)
        assert.equal(0, r.otherBlocked)
        assert.is_nil(r.setterBlocksBefore)
        assert.is_true(r.motdEvent)
        assert.is_true(r.readBackMatches)
        assert.equal(#motd, r.textLength)
        assert.equal("1.60.1.70009", r.build)
        assert.is_number(r.at)
        assert.is_truthy(printedWith("MOTD test: ALLOWED"))
        assert.is_truthy(printedWith("GUILD_MOTD seen before the run: yes"))
    end)

    it("uses the legacy GuildSetMOTD only when C_GuildInfo.SetMOTD is missing", function()
        _G.C_GuildInfo.SetMOTD = nil
        click()
        settle()
        assert.same({ WowStub.state.guildMotd }, legacySets)
        assert.equal("GuildSetMOTD", record().setter)
        assert.is_false(record().modernPresent)
    end)

    it("blocked: a block event during the call is recorded as blocked", function()
        setBehaviour = function() ns.Blocked.OnEvent("ADDON_ACTION_BLOCKED", "LedgerLink", "SetMOTD()") end
        click()
        settle()
        local r = record()
        assert.equal("blocked", r.verdict)
        assert.equal(r.blockedBefore + 1, r.blockedAfter)
        assert.equal(1, r.setterBlocked)
        assert.is_truthy(printedWith("MOTD test: BLOCKED"))
    end)

    it("blocked: a block that lands after the call (before settling) is recorded", function()
        click()
        ns.Blocked.OnEvent("ADDON_ACTION_FORBIDDEN", "LedgerLink", "SetMOTD()")
        settle()
        local r = record()
        assert.equal("blocked", r.verdict)
        assert.equal(r.blockedBefore, r.blockedAfter)
        assert.equal(r.blockedBefore + 1, r.blockedLater)
        assert.equal(1, r.setterBlocked)
        assert.equal(0, r.otherBlocked)
    end)

    it("an unrelated block in the settle window keeps the verdict allowed and is counted apart", function()
        click()
        ns.Blocked.OnEvent("ADDON_ACTION_BLOCKED", "LedgerLink", "readGuildText()")
        settle()
        local r = record()
        assert.equal("allowed", r.verdict)
        assert.equal(0, r.setterBlocked)
        assert.equal(1, r.otherBlocked)
        assert.equal(r.blockedBefore + 1, r.blockedLater)
        assert.is_truthy(printedWith("1 other LedgerLink call(s) were blocked meanwhile, not the setter"))
    end)

    it("an earlier SetMOTD block (before this run) does not count against it", function()
        ns.Blocked.OnEvent("ADDON_ACTION_BLOCKED", "LedgerLink", "SetMOTD()")
        click()
        settle()
        assert.equal("allowed", record().verdict)
        assert.equal(0, record().setterBlocked)
    end)

    it("blocked: an error from the setter is recorded without the MOTD text", function()
        local motd = WowStub.state.guildMotd
        setBehaviour = function() error("forbidden: " .. motd) end
        click()
        settle()
        local r = record()
        assert.equal("blocked", r.verdict)
        assert.is_false(r.ok)
        assert.is_truthy(r.error:find("forbidden", 1, true))
        assert.is_falsy(r.error:find(motd, 1, true))
    end)

    it("never stores the MOTD text, the guild name or a GUID", function()
        click()
        settle()
        local r = record()
        assert.is_false(contains(r, WowStub.state.guildMotd))
        assert.is_false(contains(r, "Player-"))
        local guildName = ns.Guild.Name()
        assert.is_truthy(guildName)
        assert.is_false(contains(r, guildName))
    end)

    it("/rl dev off removes the record, and a late settle does not bring it back", function()
        click()
        ns.HandleSlash("dev off")
        settle()
        assert.is_nil(LedgerLinkDB.dev)
        assert.is_falsy(printedWith("MOTD test: ALLOWED"))
    end)

    it("without C_Timer it settles at once", function()
        _G.C_Timer = nil
        click()
        assert.equal("allowed", record().verdict)
    end)
end)
