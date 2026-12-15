-- LedgerLink: namespace, saved variables and slash commands.
local addonName, ns = ...

ns.NAME = addonName
ns.VERSION = "@project-version@" -- the packager substitutes the release tag (also ## Version in the .toc)

local RULESET_ALIASES = {
    normal = "normal", pvp = "pvp", hardcore = "hardcore", hc = "hardcore",
    roleplaying = "roleplaying", rp = "roleplaying",
    -- RP-PvP realms (contract v1 2026-11-06, Raid Ledger ROK-2101).
    rppvp = "rppvp", ["rp-pvp"] = "rppvp", rpvp = "rppvp",
}

function ns.Print(msg)
    print("|cff33ff99Ledger Link|r: " .. tostring(msg))
end

function ns.Init()
    LedgerLinkDB = type(LedgerLinkDB) == "table" and LedgerLinkDB or {}
    LedgerLinkCharDB = type(LedgerLinkCharDB) == "table" and LedgerLinkCharDB or {}
    LedgerLinkDB.lastExport = LedgerLinkDB.lastExport or {}
    LedgerLinkDB.blocked = LedgerLinkDB.blocked or {}
    if type(LedgerLinkDB.outbox) ~= "table" then LedgerLinkDB.outbox = {} end -- Outbox.lua
    -- DevSnapshot.lua: repaired, never created (off by default = no `dev` key).
    if LedgerLinkDB.dev ~= nil and type(LedgerLinkDB.dev) ~= "table" then LedgerLinkDB.dev = nil end
    if LedgerLinkDB.dev and type(LedgerLinkDB.dev.snapshots) ~= "table" then LedgerLinkDB.dev.snapshots = {} end
    if LedgerLinkDB.dev and type(LedgerLinkDB.dev.probes) ~= "table" then LedgerLinkDB.dev.probes = {} end
    -- DevMotdTest.lua: latest /rl dev motdtest run only.
    if LedgerLinkDB.dev and LedgerLinkDB.dev.motdSetTest ~= nil and type(LedgerLinkDB.dev.motdSetTest) ~= "table" then
        LedgerLinkDB.dev.motdSetTest = nil
    end
    -- DevProbes.lua: the Companion's probe queue (DevQueue.lua) is read here, and only in dev mode.
    if ns.DevProbes then ns.DevProbes.Load() end
    -- MotdPrompt.lua: the wanted-MOTD version each guild was last prompted for (never the text).
    if type(LedgerLinkDB.motdPrompt) ~= "table" then LedgerLinkDB.motdPrompt = {} end
    -- MotdInbox.lua: the Companion's inbox (Inbox.lua) is read here, once, as data.
    if ns.MotdInbox then ns.MotdInbox.Load() end
    if ns.Minimap then ns.Minimap.Init() end
end

--- Settings changed from a slash command or the panel: keep the panel in step.
local function changed()
    if ns.Panel then ns.Panel.Refresh() end
end

local HELP = {
    "/rl - open the Ledger Link panel (or click the minimap button)",
    "/rl export all - character, guild and raid in one box: the panel's Export button",
    "Optional, one part at a time:",
    "/rl export char - this character (gear, talents, lockouts)",
    "/rl export guild - the guild roster (big guilds come in pages)",
    "/rl export raid - recorded boss pulls (last 50)",
    "/rl raid clear - forget recorded boss pulls",
    "/rl guildnotes on|off - include public notes in the guild export (default off)",
    "/rl ruleset normal|pvp|rp|rppvp|hardcore - set this character's ruleset (Hardcore and RP-PvP are detected)",
    "/rl region us|eu|kr|tw|cn - override the region where the game doesn't report one (beta; otherwise guessed from your game language)",
    "/rl status - show the last export times",
    "/rl probe - beta checks in one copyable report (paste it to the addon developer)",
    "/rl minimap on|off - show or hide the minimap button",
    "/rl autoexport on|off - save an Export all on logout for the Raid Ledger Companion (default on)",
    "/rl motd - review the guild Message of the Day Raid Ledger wants",
    "/rl dev on|off - developer snapshot and probes for the Raid Ledger Companion (default off)",
    "/rl dev motdtest - (dev mode) a window whose button re-saves the guild MOTD unchanged (ROK-2459 test)",
    "Paste the string into Raid Ledger: your character -> Import string.",
}

local function showHelp()
    ns.Print("v" .. ns.VERSION .. " - commands (/rl or /ledgerlink):")
    for _, line in ipairs(HELP) do print("  " .. line) end
end

--- Set this character's ruleset ("normal", "pvp", "rp"/"roleplaying",
--- "rppvp"/"rp-pvp"/"rpvp", "hardcore"/"hc").
function ns.SetRuleset(value)
    local ruleset = RULESET_ALIASES[value or ""]
    if not ruleset then return false end
    LedgerLinkCharDB.ruleset = ruleset
    changed()
    return true, ruleset
end

local function setRuleset(arg)
    local ok, ruleset = ns.SetRuleset(arg)
    if not ok then
        ns.Print("Usage: /rl ruleset normal|pvp|rp|rppvp|hardcore")
        return
    end
    ns.Print("Ruleset set to " .. ruleset .. ".")
end

--- Region used only when the game doesn't report one (the beta).
function ns.SetRegion(name)
    if not ns.Identity.REGIONS[name or ""] then return false end
    LedgerLinkDB.region = name
    if name == "cn" then
        -- The wire format allows 5 (it mirrors GetCurrentRegion), but Raid Ledger
        -- characters are us/eu/kr/tw only: a cn import fails with REGION_MISMATCH.
        ns.Print("Note: Raid Ledger can't import China-region characters, so exports with region cn won't import.")
    end
    changed()
    return true
end

local function setRegion(arg)
    if not ns.SetRegion(arg) then
        ns.Print("Usage: /rl region us|eu|kr|tw|cn")
        return
    end
    ns.Print("Region set to " .. arg .. ". It is only used when the game doesn't report one (the beta).")
end

local function showStatus()
    local any = false
    for section, info in pairs(LedgerLinkDB.lastExport) do
        any = true
        ns.Print(string.format("%s: exported at %s (%d bytes)",
            section, date("%Y-%m-%d %H:%M", info.at), info.bytes))
    end
    if not any then ns.Print("No exports yet. Try /rl export char") end
    ns.Print(string.format("Recorded boss pulls: %d (max %d)", #ns.Raid.Pulls(), ns.Raid.MAX_PULLS))
    local rulesetText = ns.Identity.RulesetText()
    ns.Print("Ruleset: " .. (rulesetText == "not set" and "not set (/rl ruleset)" or rulesetText))
    local regionText = ns.Identity.RegionText()
    if regionText then ns.Print("Region: " .. regionText) end
    ns.Print("Auto-export on logout: " .. (ns.Outbox.AutoEnabled() and "on" or "off (/rl autoexport on)"))
end

local function inCombat()
    if InCombatLockdown() then
        ns.Print("Can't export in combat - try again after combat.")
        return true
    end
    return false
end

local function showExport(section)
    if inCombat() then return end
    local pages, note = ns.Export.RunPages(section)
    if not pages then
        ns.Print(note)
        return
    end
    if note then ns.Print(note) end
    local bytes = 0
    for _, page in ipairs(pages) do bytes = bytes + #page end
    LedgerLinkDB.lastExport[section] = { at = time(), bytes = bytes, pages = #pages }
    ns.Outbox.Store(section, table.concat(pages, "\n"))
    if #pages > 1 then
        ns.Print(string.format("The %s export has %d pages - copy each one (Next >).", section, #pages))
    end
    ns.ExportFrame.Show(section, pages)
end

local function showAll()
    if inCombat() then return end
    local tokens, notes = ns.Export.RunAll()
    if not tokens then
        ns.Print(notes)
        return
    end
    local text = table.concat(tokens, "\n")
    LedgerLinkDB.lastExport.all = { at = time(), bytes = #text, pages = #tokens }
    ns.Outbox.Store("all", text)
    for _, note in ipairs(notes) do ns.Print(note) end
    ns.ExportFrame.Show("all", text, ns.ExportFrame.ALL_FOOTER)
end

--- Export `section` ("char", "guild", "raid", or "all") into the copy window.
function ns.RunExport(section)
    if inCombat() then return end
    if section == "all" then
        -- The guild roster may need loading first; Guild.Prepare is a no-op outside a guild.
        ns.Export.Prepare("guild", showAll)
        return
    end
    ns.Export.Prepare(section, function() showExport(section) end)
end

function ns.SetGuildNotes(on)
    LedgerLinkDB.guildNotes = on and true or false
    changed()
end

local function setGuildNotes(arg)
    if arg ~= "on" and arg ~= "off" then
        ns.Print("Usage: /rl guildnotes on|off (public notes only; officer notes are never exported)")
        return
    end
    ns.SetGuildNotes(arg == "on")
    ns.Print("Public guild notes will " .. (arg == "on" and "" or "not ") .. "be included in /rl export guild.")
end

--- Auto-export on logout (Companion outbox, Outbox.lua). Default on.
function ns.SetAutoExport(on)
    LedgerLinkDB.autoExport = on and true or false
    changed()
end

local function setAutoExport(arg)
    if arg ~= "on" and arg ~= "off" then
        ns.Print("Usage: /rl autoexport on|off (saves an Export all on logout for the Raid Ledger Companion)")
        return
    end
    ns.SetAutoExport(arg == "on")
    ns.Print("Auto-export on logout " .. (arg == "on" and "on." or "off. The Export button still saves a copy."))
end

function ns.ClearPulls()
    ns.Raid.Clear()
    changed()
end

local function minimapCommand(arg)
    if arg ~= "on" and arg ~= "off" then
        ns.Print("Usage: /rl minimap on|off")
        return
    end
    ns.Minimap.SetShown(arg == "on")
    ns.Print("Minimap button " .. (arg == "on" and "shown." or "hidden. /rl minimap on brings it back."))
end

local function raidCommand(arg)
    if arg == "clear" then
        ns.ClearPulls()
        ns.Print("Recorded boss pulls cleared.")
    else
        ns.Print(string.format("%d boss pull(s) recorded. /rl export raid to export, /rl raid clear to forget them.",
            #ns.Raid.Pulls()))
    end
end

local function devCommand(arg)
    local dev = ns.DevSnapshot
    if arg == "on" then
        dev.SetEnabled(true)
        ns.Print("Dev mode on: a diagnostic snapshot is saved on every /reload or logout for the Raid Ledger"
            .. " Companion, and probes it queues run after a /reload. /rl dev off removes both.")
    elseif arg == "off" then
        dev.SetEnabled(false)
        ns.Print("Dev mode off; saved snapshots, probe results and the MOTD test record removed.")
    elseif arg == "motdtest" then
        ns.DevMotdTest.Open()
    else
        ns.Print(dev.Enabled() and string.format("Dev mode on (%d character snapshot(s), %d probe result(s) saved)."
            .. " /rl dev off removes them.", dev.Count(), ns.DevProbes.Count())
            or "Dev mode off. /rl dev on saves a diagnostic snapshot and runs Companion probes.")
    end
end

function ns.HandleSlash(msg)
    ns.lastCommand = "/rl " .. tostring(msg or "")
    local cmd, rest = string.match(string.lower(msg or ""), "^%s*(%S*)%s*(.-)%s*$")
    if cmd == "" then
        ns.Panel.Toggle()
    elseif cmd == "export" then
        ns.RunExport(rest ~= "" and rest or "char")
    elseif cmd == "ruleset" then
        setRuleset(rest)
    elseif cmd == "probe" then
        ns.Probe.Show()
    elseif cmd == "region" then
        setRegion(rest)
    elseif cmd == "status" then
        showStatus()
    elseif cmd == "guildnotes" then
        setGuildNotes(rest)
    elseif cmd == "raid" then
        raidCommand(rest)
    elseif cmd == "minimap" then
        minimapCommand(rest)
    elseif cmd == "autoexport" then
        setAutoExport(rest)
    elseif cmd == "motd" then
        ns.MotdPrompt.Open()
    elseif cmd == "dev" then
        devCommand(rest)
    else
        showHelp()
    end
end

SLASH_LEDGERLINK1 = "/rl"
SLASH_LEDGERLINK2 = "/ledgerlink"
SlashCmdList.LEDGERLINK = function(msg) ns.HandleSlash(msg) end

local events = CreateFrame("Frame")
events:RegisterEvent("ADDON_LOADED")
events:SetScript("OnEvent", function(self, event, name)
    if event == "ADDON_LOADED" and name == addonName then
        ns.Init()
        self:UnregisterEvent("ADDON_LOADED")
    end
end)
