-- MotdPrompt.lua + MotdApply.lua (Raid Ledger ROK-2461): the wanted guild MOTD
-- from the Companion inbox is compared with the game's; an officer gets one chat
-- line, a lit minimap button and a prompt. The MOTD is set ONLY from the
-- "Update MOTD" click (operator ruling 2026-12-14).
local loadAddon = require("spec.support.load_addon")

local FIXTURES = "contract/ledgerlink-inbox/v1/fixtures/"
local GUILD = "Lantern Wardens 7"
local WANTED = "Raid night Thursday at 8. Bring flasks. (7)"
local SHA = "bed91afc9ed485b0239134f5b35876453551c2b2eebc7d7481f4a50881e0f9b2"
local KEY = "us||lantern wardens 7"
local OPENER = "CommunitiesGuildTextEditFrame_SetType"

local function read(path)
    local f = assert(io.open(path, "rb"))
    local text = f:read("*a")
    f:close()
    return text
end

-- How many chat lines are exactly `text` (after the addon's prefix, if it has one).
local function printedCount(text)
    local n = 0
    for _, line in ipairs(WowStub.printed) do
        if line == "|cff33ff99Ledger Link|r: " .. text or line == "  " .. text then n = n + 1 end
    end
    return n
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

describe("guild MOTD prompt", function()
    local ns, T, sets, legacySets, timers, hookCalls, motdReads, setBehaviour, canEdit
    local savedGuildInfo = {}

    local function button() return WowStub.frames.LedgerLinkMinimapButton end
    local function promptShown()
        local f = WowStub.frames.LedgerLinkMotdPrompt
        return f ~= nil and f.shown == true
    end
    local function copyShown()
        local f = WowStub.frames.LedgerLinkExportFrame
        return f ~= nil and f.shown == true
    end
    local function lit() return button().highlighted == true end
    local function announced() return printedCount(T.chat) end

    -- A UI load: the addon's files run again, saved variables and the game's state survive.
    local function loadUi(keepDb)
        local motdPrompt = keepDb and LedgerLinkDB.motdPrompt or nil
        local state = keepDb and WowStub.state or nil
        WowStub.frames.LedgerLinkMotdPrompt, WowStub.frames.LedgerLinkExportFrame = nil, nil
        ns = loadAddon()
        T = ns.MotdPrompt.TEXT
        if state then WowStub.state = state end
        if motdPrompt then LedgerLinkDB.motdPrompt = motdPrompt end
        for i = #WowStub.printed, 1, -1 do WowStub.printed[i] = nil end
    end
    local function enterWorld(isInitialLogin, isReloadingUi)
        ns.MotdPrompt.OnEvent("PLAYER_ENTERING_WORLD", isInitialLogin, isReloadingUi)
        ns.Guild.OnEvent("PLAYER_ENTERING_WORLD", isInitialLogin)
    end
    local function rosterArrives() ns.Guild.OnEvent("GUILD_ROSTER_UPDATE") end
    local function motdArrives() ns.Guild.OnEvent("GUILD_MOTD") end
    -- A fresh login where the server then sends the roster and the MOTD.
    local function login()
        enterWorld(true, false)
        rosterArrives()
        motdArrives()
    end
    local function runTimers()
        local due = timers
        timers = {}
        for _, t in ipairs(due) do t.fn() end
    end
    local function click() WowStub.frames.LedgerLinkMotdPromptUpdate.scripts.OnClick() end
    local function notNow() WowStub.frames.LedgerLinkMotdPromptNotNow.scripts.OnClick() end

    before_each(function()
        _G.RaidLedgerInbox = read(FIXTURES .. "one-guild.json")
        loadUi(false)
        WowStub.state.guild = GUILD
        WowStub.state.guildMotd = "Old message"
        for k in pairs(savedGuildInfo) do savedGuildInfo[k] = nil end
        for k, v in pairs(_G.C_GuildInfo) do savedGuildInfo[k] = v end
        sets, legacySets, timers, hookCalls, motdReads, setBehaviour, canEdit = {}, {}, {}, {}, 0, nil, true
        local getMotd = _G.C_GuildInfo.GetMOTD
        _G.C_GuildInfo.GetMOTD = function()
            motdReads = motdReads + 1
            return getMotd()
        end
        _G.C_GuildInfo.SetMOTD = function(text)
            sets[#sets + 1] = text
            if setBehaviour then setBehaviour() end
        end
        _G.GuildSetMOTD = function(text) legacySets[#legacySets + 1] = text end
        _G.CanEditMOTD = function()
            if canEdit == "error" then error("CanEditMOTD failed") end
            return canEdit
        end
        _G.C_Timer = { After = function(seconds, fn) timers[#timers + 1] = { seconds = seconds, fn = fn } end }
        _G.hooksecurefunc = function(name, fn)
            hookCalls[#hookCalls + 1] = name
            local original = _G[name]
            _G[name] = function(...)
                original(...)
                fn(...)
            end
        end
    end)
    after_each(function()
        _G.C_GuildInfo = {}
        for k, v in pairs(savedGuildInfo) do _G.C_GuildInfo[k] = v end
        _G.GuildSetMOTD, _G.CanEditMOTD, _G.C_Timer, _G.hooksecurefunc = nil, nil, nil, nil
        _G.RaidLedgerInbox, _G[OPENER] = nil, nil
    end)

    -- Blizzard's own editor, as Blizzard_Communities/GuildInfo.lua opens it: the
    -- box gets the current MOTD. Returns the frame; frame.opens counts opens.
    local function installBlizzardEditor()
        local box = { text = nil }
        function box:SetText(text) self.text = text end
        local editFrame = { Container = { ScrollFrame = { EditBox = box } }, opens = 0 }
        _G[OPENER] = function(self, editType)
            self.opens = self.opens + 1
            self.type = editType
            self.Container.ScrollFrame.EditBox:SetText(editType == "motd" and WowStub.state.guildMotd or "info text")
        end
        return editFrame, box
    end

    describe("the compare", function()
        it("shows one chat line, the lit minimap button and the prompt when the texts differ", function()
            login()
            assert.equal(1, announced())
            assert.is_true(lit())
            assert.is_true(promptShown())
            assert.equal(WANTED, ns.MotdPrompt.GetText())
            assert.equal(T.update, WowStub.frames.LedgerLinkMotdPromptUpdate.text)
            assert.equal(T.notNow, WowStub.frames.LedgerLinkMotdPromptNotNow.text)
        end)

        it("shows nothing when the game already has the wanted text", function()
            WowStub.state.guildMotd = WANTED
            login()
            assert.equal(0, announced())
            assert.is_false(lit())
            assert.is_false(promptShown())
            assert.same({}, LedgerLinkDB.motdPrompt)
        end)

        it("compares byte for byte: a trailing space or a different line ending differs", function()
            for _, inGame in ipairs({ WANTED .. " ", " " .. WANTED, string.upper(WANTED), WANTED .. "\r\n" }) do
                loadUi(false)
                WowStub.state.guild, WowStub.state.guildMotd = GUILD, inGame
                login()
                assert.equal(1, announced(), string.format("%q", inGame))
            end
        end)

        it("waits for GUILD_MOTD when the MOTD reads empty before the server sent it", function()
            WowStub.state.guildMotd = ""
            enterWorld(true, false)
            rosterArrives() -- the gate opens, but "" may just mean "not sent yet"
            assert.equal(0, announced())
            assert.is_false(promptShown())
            assert.equal(1, #timers)
            WowStub.state.guildMotd = WANTED -- the server sends it: the guild was in step all along
            motdArrives()
            WowStub.state.serverTime = WowStub.state.serverTime + 60
            runTimers()
            assert.equal(0, announced())
            assert.is_false(promptShown())
        end)

        it("a guild with no MOTD gets no GUILD_MOTD: after a short wait the empty MOTD is taken as real", function()
            WowStub.state.guildMotd = ""
            ns.MotdApply.APPLY = "direct"
            enterWorld(true, false)
            rosterArrives()
            rosterArrives()
            assert.equal(1, #timers)
            WowStub.state.serverTime = WowStub.state.serverTime + ns.MotdPrompt.EMPTY_GRACE_SECONDS - 1
            runTimers() -- too early: asked again
            assert.equal(0, announced())
            assert.equal(1, #timers)
            WowStub.state.serverTime = WowStub.state.serverTime + 1
            runTimers()
            assert.equal(1, announced())
            assert.is_true(promptShown())
            assert.equal(0, #timers)
            assert.same({}, sets) -- the wait decided to show the prompt, nothing more
            click()
            assert.same({ WANTED }, sets)
        end)

        it("after a /reload an empty read with no GUILD_MOTD is never trusted", function()
            WowStub.state.guildMotd = ""
            enterWorld(false, true)
            rosterArrives()
            assert.equal(0, #timers)
            WowStub.state.serverTime = WowStub.state.serverTime + 600
            rosterArrives()
            runTimers()
            assert.equal(0, announced())
            assert.is_false(promptShown())
            assert.same({}, LedgerLinkDB.motdPrompt)
            ns.HandleSlash("motd")
            assert.equal(1, printedCount(T.notLoaded))
            motdArrives() -- an officer cleared it while we watched: now "" is real
            assert.equal(1, announced())
        end)

        it("an empty MOTD the server did send (GUILD_MOTD) is compared at once", function()
            WowStub.state.guildMotd = ""
            login()
            assert.equal(1, announced())
            assert.is_true(promptShown())
            runTimers() -- the wait the roster update started finds the answer already there
            assert.equal(1, announced())
            assert.equal(0, #timers)
        end)

        it("does not need GUILD_MOTD once a roster update lets a non-empty MOTD be read", function()
            enterWorld(true, false)
            rosterArrives()
            assert.equal(1, announced())
            assert.is_true(promptShown())
        end)

        it("does nothing before the first PLAYER_ENTERING_WORLD", function()
            rosterArrives()
            motdArrives()
            assert.equal(0, announced())
            assert.is_false(promptShown())
        end)

        it("shows nothing for another guild, an empty inbox or no inbox", function()
            WowStub.state.guild = "Night Shift"
            login()
            assert.equal(0, announced())
            for _, inbox in ipairs({ read(FIXTURES .. "empty.json"), false }) do
                _G.RaidLedgerInbox = inbox or nil
                loadUi(false)
                WowStub.state.guild = GUILD
                login()
                assert.equal(0, announced())
                assert.is_false(lit())
                assert.is_false(promptShown())
            end
        end)

        it("shows the text verbatim: a colour code is not rendered", function()
            _G.RaidLedgerInbox = read(FIXTURES .. "one-guild.json"):gsub("Raid night", "|cffff0000Raid|r night")
            loadUi(false)
            WowStub.state.guild = GUILD
            login()
            assert.equal("||cffff0000Raid||r night Thursday at 8. Bring flasks. (7)", ns.MotdPrompt.GetText())
        end)
    end)

    describe("once per login per version", function()
        it("a second GUILD_MOTD with the same texts says nothing new", function()
            login()
            motdArrives()
            rosterArrives()
            enterWorld(false, false) -- a loading screen
            assert.equal(1, announced())
        end)

        it("stores the guild key and the version, never the text", function()
            login()
            assert.same({ [KEY] = { sha = SHA, at = WowStub.state.serverTime } }, LedgerLinkDB.motdPrompt)
            assert.is_false(contains(LedgerLinkDB.motdPrompt, WANTED))
            assert.is_false(contains(LedgerLinkDB.motdPrompt, "Raid night"))
        end)

        it("a /reload with the same version shows nothing", function()
            login()
            loadUi(true)
            enterWorld(false, true)
            rosterArrives()
            motdArrives()
            assert.equal(0, announced())
            assert.is_false(lit())
            assert.is_false(promptShown())
        end)

        it("a fresh login with the same version shows it again", function()
            login()
            loadUi(true)
            login()
            assert.equal(1, announced())
            assert.is_true(promptShown())
        end)

        it("a /reload with a newer version shows it", function()
            login()
            _G.RaidLedgerInbox = read(FIXTURES .. "one-guild.json"):gsub(SHA, string.rep("0f", 32))
            loadUi(true)
            enterWorld(false, true)
            rosterArrives()
            motdArrives()
            assert.equal(1, announced())
            assert.equal(string.rep("0f", 32), LedgerLinkDB.motdPrompt[KEY].sha)
        end)

        it("treats a missing isInitialLogin as a login", function()
            login()
            loadUi(true)
            enterWorld(nil, nil)
            rosterArrives()
            motdArrives()
            assert.equal(1, announced())
        end)

        it("only the first PLAYER_ENTERING_WORLD of a UI load says login or reload", function()
            login()
            loadUi(true)
            WowStub.state.inCombat = true
            enterWorld(true, false)
            rosterArrives()
            motdArrives()
            enterWorld(false, false) -- a loading screen while still in combat
            assert.equal(0, announced())
            WowStub.state.inCombat = false
            ns.MotdPrompt.OnEvent("PLAYER_REGEN_ENABLED")
            assert.equal(1, announced())
        end)

        it("remembers at most 20 guilds, dropping the oldest, and repairs junk", function()
            for i = 1, 25 do
                LedgerLinkDB.motdPrompt["us||guild " .. i] = { sha = "x", at = 1000 + i }
            end
            LedgerLinkDB.motdPrompt.junk = "not a record"
            login()
            local n = 0
            for _ in pairs(LedgerLinkDB.motdPrompt) do n = n + 1 end
            assert.equal(20, n)
            assert.is_table(LedgerLinkDB.motdPrompt[KEY])
            assert.is_nil(LedgerLinkDB.motdPrompt.junk)
            assert.is_nil(LedgerLinkDB.motdPrompt["us||guild 6"])
            assert.is_table(LedgerLinkDB.motdPrompt["us||guild 7"])
        end)
    end)

    describe("a character that cannot edit the MOTD", function()
        for _, case in ipairs({ "false", "nil", "error", "missing" }) do
            it("sees nothing at all (CanEditMOTD " .. case .. ")", function()
                if case == "missing" then
                    _G.CanEditMOTD = nil
                elseif case == "error" then
                    canEdit = "error"
                else
                    canEdit = case == "false" and false or nil
                end
                ns.MotdApply.APPLY = "direct"
                login()
                runTimers()
                assert.same({}, WowStub.printed)
                assert.is_false(lit())
                assert.is_nil(WowStub.frames.LedgerLinkMotdPrompt)
                assert.same({}, LedgerLinkDB.motdPrompt)
                assert.same({}, sets)
                assert.same({}, legacySets)
            end)
        end

        it("is told so by /rl motd, and still nothing is shown", function()
            canEdit = false
            login()
            ns.HandleSlash("motd")
            assert.equal(1, printedCount(T.noRights))
            assert.is_nil(WowStub.frames.LedgerLinkMotdPrompt)
        end)

        it("gets the prompt once the rights arrive", function()
            canEdit = false
            login()
            canEdit = true
            rosterArrives()
            assert.equal(1, announced())
            assert.is_true(promptShown())
        end)
    end)

    describe("addon restrictions", function()
        it("in combat nothing is shown and the MOTD is not read; it shows when combat ends", function()
            WowStub.state.inCombat = true
            login()
            assert.equal(0, motdReads)
            assert.equal(0, announced())
            assert.is_false(promptShown())
            WowStub.state.inCombat = false
            ns.MotdPrompt.OnEvent("PLAYER_REGEN_ENABLED")
            assert.equal(1, announced())
            assert.is_true(promptShown())
        end)

        it("under another restriction it re-checks every 10 s with one timer, and stops once shown", function()
            WowStub.state.restrictions[Enum.AddOnRestrictionType.Encounter] = true
            login()
            assert.equal(1, #timers)
            assert.equal(10, timers[1].seconds)
            runTimers() -- still restricted: the one timer is set again
            assert.equal(1, #timers)
            assert.equal(0, announced())
            assert.equal(0, motdReads)
            WowStub.state.restrictions = {}
            runTimers()
            assert.equal(1, announced())
            assert.is_true(promptShown())
            assert.equal(0, #timers)
        end)

        it("a blocked MOTD read waits instead of guessing", function()
            enterWorld(true, false)
            _G.C_GuildInfo.GetMOTD = function()
                ns.Blocked.OnEvent("ADDON_ACTION_BLOCKED", "LedgerLink", "readGuildText()")
                error("blocked")
            end
            rosterArrives()
            motdArrives()
            assert.equal(0, announced())
            assert.is_false(promptShown())
            assert.equal(1, #timers)
        end)

        it("a click while a restriction is on sets nothing and keeps the prompt", function()
            ns.MotdApply.APPLY = "direct"
            login()
            WowStub.state.inCombat = true
            click()
            assert.same({}, sets)
            assert.is_true(promptShown())
            assert.equal(1, announced())
            assert.equal(1, printedCount(T.restricted))
            WowStub.state.inCombat = false
            click()
            assert.same({ WANTED }, sets)
        end)
    end)

    describe("never without the click", function()
        local function everythingButTheClick()
            login()
            motdArrives()
            rosterArrives()
            ns.Guild.OnEvent("PLAYER_GUILD_UPDATE", "player")
            ns.MotdPrompt.OnEvent("PLAYER_REGEN_ENABLED")
            ns.MotdPrompt.OnEvent("ADDON_ACTION_BLOCKED", "LedgerLink", "SetMOTD()")
            WowStub.state.restrictions[Enum.AddOnRestrictionType.Map] = true
            motdArrives()
            runTimers()
            WowStub.state.restrictions = {}
            runTimers()
            ns.HandleSlash("motd")
            notNow()
            ns.HandleSlash("motd")
            WowStub.frames.LedgerLinkMotdPrompt:Hide()
            ns.HandleSlash("probe")
            ns.MotdApply.events.scripts.OnEvent(ns.MotdApply.events, "ADDON_LOADED", "Blizzard_Communities")
            loadUi(true)
            enterWorld(false, true)
            rosterArrives()
            motdArrives()
            ns.HandleSlash("motd")
        end

        for _, mode in ipairs({ "direct", "blizzard" }) do
            it("in " .. mode .. " mode no event, timer or command sets the MOTD or touches Blizzard's editor", function()
                local editFrame = installBlizzardEditor()
                ns.MotdApply.APPLY = mode
                everythingButTheClick()
                ns.MotdApply.APPLY = mode -- the reload above reset the switch
                assert.same({}, sets)
                assert.same({}, legacySets)
                assert.same({}, hookCalls)
                assert.equal(0, editFrame.opens)
                assert.is_false(copyShown())
                assert.is_true(promptShown()) -- /rl motd reopened it
                click()
                if mode == "direct" then
                    assert.same({ WANTED }, sets)
                    assert.same({}, hookCalls)
                else
                    assert.same({}, sets)
                    assert.same({ OPENER }, hookCalls)
                end
                assert.same({}, legacySets)
                assert.equal(0, editFrame.opens)
            end)
        end

        it("only the click handler names the setter or the arming, in the source", function()
            -- Per name: the files whose code (comments stripped) matches the pattern, with a count.
            local patterns = {
                Direct = "[%.%s]Direct%(", ArmBlizzardBox = "[%.%s]ArmBlizzardBox%(",
                setterCall = "SetMOTD%(", setterValue = "[%.d]SetMOTD[^%(%w]",
            }
            local found = {}
            for name in pairs(patterns) do found[name] = {} end
            for line in io.lines("LedgerLink/LedgerLink.toc") do
                if line ~= "" and not line:match("^##") then
                    local file = line:gsub("\\", "/")
                    local source = read("LedgerLink/" .. file):gsub("%-%-[^\n]*", "")
                    for name, pattern in pairs(patterns) do
                        local _, count = source:gsub(pattern, "")
                        if count > 0 then found[name][#found[name] + 1] = file .. " x" .. count end
                    end
                end
            end
            -- Each is defined once (MotdApply.lua) and called once (MotdPrompt.lua).
            assert.same({ "MotdApply.lua x1", "MotdPrompt.lua x1" }, found.Direct)
            assert.same({ "MotdApply.lua x1", "MotdPrompt.lua x1" }, found.ArmBlizzardBox)
            -- The game's setter is called, and read as a value, only in the dev-only test and in MotdApply.lua.
            assert.same({ "DevMotdTest.lua x1", "MotdApply.lua x1" }, found.setterCall)
            assert.same({ "DevMotdTest.lua", "MotdApply.lua" },
                { (found.setterValue[1] or ""):match("^%S+"), (found.setterValue[2] or ""):match("^%S+") })
            assert.equal(2, #found.setterValue)
            local prompt = read("LedgerLink/MotdPrompt.lua")
            local handler = prompt:match("function MotdPrompt%.OnUpdateClick%(%)(.-)\nend\n")
            assert.is_truthy(handler:find("Apply.Direct(", 1, true))
            assert.is_truthy(handler:find("Apply.ArmBlizzardBox(", 1, true))
        end)
    end)

    describe("the switch", function()
        it("is 'blizzard' until the ROK-2459 test answers", function()
            assert.equal("blizzard", ns.MotdApply.APPLY)
        end)
    end)

    describe("direct mode", function()
        before_each(function() ns.MotdApply.APPLY = "direct" end)

        it("the click calls the modern setter once with the exact wanted text", function()
            _G.RaidLedgerInbox = read(FIXTURES .. "tricky-text.json")
            loadUi(false)
            ns.MotdApply.APPLY = "direct"
            WowStub.state.guild = "Bracket Testers"
            login()
            click()
            assert.same({ 'Close ]] and ]=] and ]==] here: "quoted" back\\slash\nsecond line' }, sets)
            assert.same({}, legacySets)
            assert.is_false(promptShown())
            assert.is_false(lit())
            assert.is_false(copyShown())
        end)

        it("uses the legacy setter only when the modern one is missing", function()
            _G.C_GuildInfo.SetMOTD = nil
            login()
            click()
            assert.same({}, sets)
            assert.same({ WANTED }, legacySets)
        end)

        it("after the click, the game's GUILD_MOTD with the new text is quiet and the export carries it", function()
            setBehaviour = function() WowStub.state.guildMotd = sets[#sets] end
            login()
            click()
            motdArrives()
            assert.equal(1, announced())
            assert.is_false(promptShown())
            assert.is_false(lit())
            assert.equal(WANTED, ns.Guild.Build().motd)
            ns.HandleSlash("motd")
            assert.equal(1, printedCount(T.same))
        end)

        for _, failure in ipairs({ "error", "block" }) do
            it("a setter " .. failure .. " falls back to Blizzard's box in the same click, saying so once", function()
                local editFrame, box = installBlizzardEditor()
                setBehaviour = function()
                    if failure == "error" then error("not allowed") end
                    ns.Blocked.OnEvent("ADDON_ACTION_BLOCKED", "LedgerLink", "SetMOTD()")
                end
                login()
                click()
                assert.equal(1, #sets)
                assert.equal(1, printedCount(T.blocked))
                assert.is_true(copyShown())
                assert.equal(WANTED, ns.ExportFrame.GetText())
                assert.same({ OPENER }, hookCalls)
                _G[OPENER](editFrame, "motd") -- the officer opens Blizzard's editor
                assert.equal(WANTED, box.text)
                -- A second click this session does not try the setter again.
                ns.HandleSlash("motd")
                click()
                assert.equal(1, #sets)
                assert.equal(1, printedCount(T.blocked))
                assert.equal(1, printedCount(T.box))
            end)
        end

        it("with no setter at all it falls back too", function()
            _G.C_GuildInfo.SetMOTD, _G.GuildSetMOTD = nil, nil
            login()
            click()
            assert.is_true(copyShown())
            assert.equal(1, printedCount(T.blocked))
        end)

        it("a block reported just after the click puts the prompt back; the next click uses the fallback", function()
            login()
            click()
            assert.is_false(promptShown())
            ns.MotdPrompt.OnEvent("ADDON_ACTION_BLOCKED", "LedgerLink", "SetMOTD()")
            assert.is_true(promptShown())
            assert.is_true(lit())
            assert.equal(1, printedCount(T.blockedLate))
            assert.equal(1, #sets)
            click()
            assert.equal(1, #sets)
            assert.is_true(copyShown())
        end)

        it("ignores a late block of another addon, another function, or one that is too late", function()
            login()
            click()
            ns.MotdPrompt.OnEvent("ADDON_ACTION_BLOCKED", "OtherAddon", "SetMOTD()")
            ns.MotdPrompt.OnEvent("ADDON_ACTION_FORBIDDEN", "LedgerLink", "readGuildText()")
            assert.is_false(promptShown())
            WowStub.state.serverTime = WowStub.state.serverTime + ns.MotdPrompt.LATE_BLOCK_SECONDS + 1
            ns.MotdPrompt.OnEvent("ADDON_ACTION_BLOCKED", "LedgerLink", "SetMOTD()")
            assert.is_false(promptShown())
            assert.equal(0, printedCount(T.blockedLate))
        end)

        it("checks the rights again at the click", function()
            login()
            canEdit = false
            click()
            assert.same({}, sets)
            assert.is_false(promptShown())
            assert.is_false(lit())
        end)

        it("never sets one guild's text on another: a click after a guild change does nothing", function()
            login()
            WowStub.state.guild = "Night Shift"
            click()
            assert.same({}, sets)
            assert.is_false(promptShown())
        end)
    end)

    describe("blizzard mode (the fallback)", function()
        it("the click never calls a setter: it shows a copy box with the text and arms Blizzard's editor", function()
            local editFrame, box = installBlizzardEditor()
            login()
            click()
            assert.same({}, sets)
            assert.same({}, legacySets)
            assert.is_true(copyShown())
            assert.equal(WANTED, ns.ExportFrame.GetText())
            assert.equal(T.copyHint, ns.ExportFrame.GetFooter())
            assert.equal(1, printedCount(T.box))
            assert.is_false(promptShown())
            assert.is_false(lit())
            assert.equal(0, editFrame.opens) -- the addon does not open Blizzard's editor itself
            _G[OPENER](editFrame, "motd")
            assert.equal(WANTED, box.text)
            _G[OPENER](editFrame, "motd") -- one open only: the next shows the game's own text
            assert.equal("Old message", box.text)
            assert.same({}, sets)
        end)

        it("leaves the Guild Information editor alone and stays armed for the MOTD", function()
            local editFrame, box = installBlizzardEditor()
            login()
            click()
            _G[OPENER](editFrame, "info")
            assert.equal("info text", box.text)
            _G[OPENER](editFrame, "motd")
            assert.equal(WANTED, box.text)
        end)

        it("stops pre-filling after ARM_SECONDS", function()
            local editFrame, box = installBlizzardEditor()
            login()
            click()
            WowStub.state.serverTime = WowStub.state.serverTime + ns.MotdApply.ARM_SECONDS + 1
            _G[OPENER](editFrame, "motd")
            assert.equal("Old message", box.text)
        end)

        it("hooks Blizzard's editor when its addon loads after the click", function()
            login()
            click()
            assert.same({}, hookCalls)
            local editFrame, box = installBlizzardEditor()
            ns.MotdApply.events.scripts.OnEvent(ns.MotdApply.events, "ADDON_LOADED", "Blizzard_Communities")
            assert.same({ OPENER }, hookCalls)
            _G[OPENER](editFrame, "motd")
            assert.equal(WANTED, box.text)
        end)

        it("is disarmed once the game has the wanted text", function()
            local editFrame, box = installBlizzardEditor()
            login()
            click()
            WowStub.state.guildMotd = WANTED -- another officer set it
            motdArrives()
            WowStub.state.guildMotd = "Changed again by hand"
            _G[OPENER](editFrame, "motd")
            assert.equal("Changed again by hand", box.text)
        end)

        it("without hooksecurefunc or Blizzard's editor the copy box is still there", function()
            _G.hooksecurefunc = nil
            login()
            click()
            assert.is_true(copyShown())
            assert.equal(WANTED, ns.ExportFrame.GetText())
            assert.equal(T.copyTitle, ns.ExportFrame.GetTitle())
            assert.equal(1, printedCount(T.box))
        end)

        it("a later export window gets its own title back", function()
            login()
            click()
            assert.equal(T.copyTitle, ns.ExportFrame.GetTitle())
            ns.ExportFrame.Show("char", "!RL1!char!x")
            assert.equal("Ledger Link - char export", ns.ExportFrame.GetTitle())
            assert.equal(ns.ExportFrame.DEFAULT_FOOTER, ns.ExportFrame.GetFooter())
        end)
    end)

    describe("Not now", function()
        it("hides the prompt and the highlight until the next login; /rl motd reopens it", function()
            login()
            notNow()
            assert.is_false(promptShown())
            assert.is_false(lit())
            motdArrives()
            rosterArrives()
            assert.is_false(promptShown())
            assert.equal(1, announced())
            ns.HandleSlash("motd")
            assert.is_true(promptShown())
            assert.is_true(lit())
            assert.equal(1, announced())
            notNow()
            loadUi(true)
            login()
            assert.is_true(promptShown())
        end)

        it("closing the prompt (its X or Escape) counts as Not now", function()
            login()
            local f = WowStub.frames.LedgerLinkMotdPrompt
            f:Hide() -- fires OnHide, as the client does
            assert.is_false(lit())
            motdArrives()
            assert.is_false(promptShown())
            ns.HandleSlash("motd")
            assert.is_true(promptShown())
        end)

        it("hiding the whole UI (the prompt's own shown flag stays on) is not Not now", function()
            login()
            local f = WowStub.frames.LedgerLinkMotdPrompt
            f.scripts.OnHide(f) -- a parent was hidden: f:IsShown() is still true
            assert.is_true(lit())
            assert.is_true(promptShown())
            ns.MotdApply.APPLY = "direct"
            click()
            assert.same({ WANTED }, sets)
        end)
    end)

    describe("later changes in the session", function()
        it("another officer applies it: the prompt and the highlight go away", function()
            login()
            WowStub.state.guildMotd = WANTED
            motdArrives()
            assert.is_false(promptShown())
            assert.is_false(lit())
            ns.HandleSlash("motd")
            assert.equal(1, printedCount(T.same))
        end)

        it("after an answer, roster updates do not read the MOTD again; GUILD_MOTD does", function()
            login()
            local reads = motdReads
            WowStub.state.serverTime = WowStub.state.serverTime + 60 -- past the roster refresh throttle
            rosterArrives()
            local afterRoster = motdReads - reads -- the roster cache's own read
            WowStub.state.guildMotd = WANTED
            rosterArrives()
            enterWorld(false, false)
            assert.is_true(promptShown()) -- not re-compared: the prompt waits for GUILD_MOTD
            assert.is_true(afterRoster <= 1)
            motdArrives()
            assert.is_false(promptShown())
        end)

        it("a MOTD change during combat is compared again when combat ends", function()
            WowStub.state.guildMotd = WANTED
            login() -- in step: nothing shown
            WowStub.state.inCombat = true
            WowStub.state.guildMotd = "Changed by another officer"
            motdArrives() -- cannot be read in combat
            assert.equal(0, announced())
            WowStub.state.inCombat = false
            ns.MotdPrompt.OnEvent("PLAYER_REGEN_ENABLED")
            assert.equal(1, announced())
            assert.is_true(promptShown())
        end)

        it("moving to another guild the inbox also names never shows the old guild's text", function()
            _G.RaidLedgerInbox = read(FIXTURES .. "max-guilds.json")
            loadUi(false)
            WowStub.state.guild, WowStub.state.guildMotd = "Lantern Wardens 1", "Old message"
            login()
            assert.equal("Raid night Thursday at 8. Bring flasks. (1)", ns.MotdPrompt.GetText())
            WowStub.state.guild, WowStub.state.inCombat = "Lantern Wardens 16", true
            ns.Guild.OnEvent("PLAYER_GUILD_UPDATE", "player")
            assert.is_false(promptShown()) -- the new guild's compare has to wait for combat to end
            assert.is_false(lit())
            ns.MotdApply.APPLY = "direct"
            click() -- the stale button can do nothing
            assert.same({}, sets)
            WowStub.state.inCombat = false
            ns.MotdPrompt.OnEvent("PLAYER_REGEN_ENABLED")
            rosterArrives()
            motdArrives()
            assert.is_true(promptShown())
            assert.equal("Raid night Thursday at 8. Bring flasks. (16)", ns.MotdPrompt.GetText())
            click()
            assert.same({ "Raid night Thursday at 8. Bring flasks. (16)" }, sets)
        end)

        it("leaving the guild or joining another takes the prompt down", function()
            login()
            WowStub.state.guild = nil
            ns.Guild.OnEvent("PLAYER_GUILD_UPDATE", "player")
            assert.is_false(promptShown())
            assert.is_false(lit())
            loadUi(false)
            WowStub.state.guild = GUILD
            login()
            assert.is_true(promptShown())
            WowStub.state.guild = "Night Shift"
            ns.Guild.OnEvent("PLAYER_GUILD_UPDATE", "player")
            assert.is_false(promptShown())
            assert.is_false(lit())
        end)
    end)

    describe("/rl motd", function()
        it("says so when the MOTD cannot be read yet", function()
            enterWorld(true, false)
            ns.HandleSlash("motd")
            assert.equal(1, printedCount(T.notLoaded))
            WowStub.state.guildMotd = ""
            rosterArrives() -- the MOTD reads "" and GUILD_MOTD may still come
            ns.HandleSlash("motd")
            assert.equal(2, printedCount(T.notLoaded))
            WowStub.state.inCombat = true
            ns.HandleSlash("motd")
            assert.equal(1, printedCount(T.restricted))
            assert.equal(0, printedCount(T.same))
        end)

        it("says nothing is waiting when the inbox has no entry for this guild", function()
            WowStub.state.guild = "Night Shift"
            login()
            ns.HandleSlash("motd")
            assert.equal(1, printedCount(T.none))
            assert.equal(0, printedCount(T.same))
        end)

        it("reopens a prompt held back after a /reload", function()
            login()
            loadUi(true)
            enterWorld(false, true)
            rosterArrives()
            motdArrives()
            assert.is_false(promptShown())
            ns.HandleSlash("motd")
            assert.is_true(promptShown())
            assert.equal(0, announced())
        end)

        it("is in the help", function()
            ns.HandleSlash("help")
            assert.equal(1, printedCount("/rl motd - review the guild Message of the Day Raid Ledger wants"))
        end)
    end)

    describe("minimap button", function()
        it("adds a tooltip line while lit, and stays lit through /rl minimap off and on", function()
            login()
            button().scripts.OnEnter(button())
            assert.is_true(contains(_G.GameTooltip.lines, T.tooltip))
            ns.HandleSlash("minimap off")
            ns.HandleSlash("minimap on")
            assert.is_true(lit())
            notNow()
            button().scripts.OnEnter(button())
            assert.is_false(contains(_G.GameTooltip.lines, T.tooltip))
        end)
    end)

    describe("/rl probe", function()
        it("reports the mode, the setter, the rights and Blizzard's editor", function()
            assert.equal("motd apply: blizzard (setter: C_GuildInfo.SetMOTD, can edit: yes, blizzard box: not loaded)",
                ns.MotdApply.ProbeLine())
            _G.C_GuildInfo.SetMOTD, _G.CanEditMOTD = nil, nil
            installBlizzardEditor()
            ns.MotdApply.APPLY = "direct"
            assert.equal("motd apply: direct (setter: GuildSetMOTD, can edit: missing, blizzard box: loaded)",
                ns.MotdApply.ProbeLine())
            _G.GuildSetMOTD = nil
            assert.is_truthy(ns.Probe.Report():find("motd apply: direct (setter: none, can edit: missing", 1, true))
        end)
    end)
end)
