-- "Your guild MOTD needs an update" (Raid Ledger ROK-2461, S4 of ROK-2457).
--
-- At login, and on each later GUILD_MOTD, the wanted MOTD from the Companion's
-- inbox (MotdInbox.lua) is compared with the in-game one. When they differ and
-- this character can edit the MOTD: one chat line, the minimap button lit, and
-- a small prompt with the new text, "Update MOTD" and "Not now".
--
-- Operator rulings (2026-12-14), binding:
--   * the MOTD is set when, and only when, the officer clicks "Update MOTD":
--     MotdApply.Direct / OpenBlizzardBox are called from OnUpdateClick and
--     nowhere else. No event, timer or slash command reaches them;
--   * a character that cannot edit the MOTD sees nothing at all;
--   * no nagging: one prompt per login per text version.
--
-- "Per login per version" is kept in LedgerLinkDB.motdPrompt[<guild key>] =
-- { sha = <motdSha256>, at = <unix s> } (never the text), so a /reload with the
-- same version shows nothing while a fresh login shows it again.
local addonName, ns = ...

local Apply, Inbox = ns.MotdApply, ns.MotdInbox
local MotdPrompt = {}
ns.MotdPrompt = MotdPrompt

--- While a check waits on an addon restriction it is retried this often
--- (there is no portable "restriction ended" event). The timer only re-checks.
MotdPrompt.WAIT_SECONDS = 10
--- Guilds remembered in LedgerLinkDB.motdPrompt (the oldest is dropped).
MotdPrompt.MAX_STORED = 20
--- After a login, an empty MOTD read with no GUILD_MOTD yet is given this long
--- for the event to arrive, then taken as the real (empty) MOTD: a guild that has
--- no MOTD gets no GUILD_MOTD at login, and it is the first guild the hub's text
--- is for. After a /reload an empty read is never trusted (the game does not send
--- GUILD_MOTD again, and the MOTD may read "" though the guild has one).
MotdPrompt.EMPTY_GRACE_SECONDS = 15
--- A setter block reported this long after the click still counts as its block.
MotdPrompt.LATE_BLOCK_SECONDS = 5

MotdPrompt.TEXT = {
    chat = "Raid Ledger has a new guild Message of the Day. Review it in the Ledger Link window (/rl motd).",
    title = "Update guild Message of the Day?",
    body = "Raid Ledger wants this guild message:",
    update = "Update MOTD",
    notNow = "Not now",
    tooltip = "Guild MOTD needs an update: type /rl motd.",
    same = "Your guild's Message of the Day already matches Raid Ledger.",
    none = "Raid Ledger has no new Message of the Day waiting for this guild.",
    noRights = "Only a character that can edit the guild MOTD can update it.",
    restricted = "The game is restricting addons right now (combat or an encounter). Try again in a moment.",
    notLoaded = "The guild Message of the Day has not loaded yet. Try again in a few seconds, or after your next login.",
    box = "Open the Guild window (J) and click Edit by the Message of the Day. The new text should already be in"
        .. " Blizzard's box (if not, paste it): press Accept.",
    blocked = "The game did not let Ledger Link set the MOTD itself. Open the Guild window (J) and click Edit by the"
        .. " Message of the Day. The new text should already be in Blizzard's box (if not, paste it): press Accept.",
    blockedLate = "The game did not let Ledger Link set the MOTD itself. Click Update MOTD again to finish it in"
        .. " Blizzard's own MOTD box.",
    copyTitle = "Ledger Link - guild Message of the Day",
    copyHint = "Click the text, Ctrl+C, then paste it into the Message of the Day in the Guild window (J)",
}
local TEXT = MotdPrompt.TEXT

-- Checks that always re-read the MOTD; the others stop once this guild's compare has an answer.
local FORCED = { GUILD_MOTD = true, PLAYER_GUILD_UPDATE = true, slash = true }

local loginKind             -- "login" | "reload", from the first PLAYER_ENTERING_WORLD of this UI load
local current               -- the inbox entry on offer (wanted, and different in game), or nil
local session = {}          -- [guild key | sha] = "shown" | "quiet" | "dismissed" | "applied"
local settled, settledAs    -- the id whose compare has an answer, and the answer
local waiting = false       -- the WAIT_SECONDS timer is pending
local emptyFor, emptySince  -- the id whose MOTD read "" before any GUILD_MOTD, and since when
local directFailed = false  -- the direct setter failed this session: later clicks skip it
local blockedSaid = false
local lastDirect            -- { id, at } of the latest direct apply, for a block that lands late
local frame, textLabel, textHolder

local function now() return ns.SafeCall(GetServerTime) or time() end

local function idOf(entry) return Inbox.GuildKey(entry) .. "|" .. entry.motdSha256 end

local function wantedEntry()
    if not loginKind or #Inbox.entries == 0 then return nil end
    return (Inbox.Wanted(ns.Identity.RegionName(), ns.Guild.Name(), ns.SafeCall(GetRealmName)))
end

-- "waiting": an addon restriction or a blocked read (try again later);
-- "loading": the MOTD reads "" and GUILD_MOTD may still be on its way (try
-- again later); "norights"; "unknown": the guild text has not loaded; "same";
-- "differs".
-- The MOTD is compared byte for byte, with no normalisation: Raid Ledger clears
-- "in game is behind" only when a report equals its text exactly.
local function compare(entry)
    if #ns.Blocked.ActiveRestrictions() > 0 then return "waiting" end
    if not Apply.CanEdit() then return "norights" end
    if not ns.Guild.TextLoadedNow() then return "unknown" end
    if not ns.Guild.TextReadable() then return "waiting" end
    local text, blocked = ns.Guild.ReadMotd()
    if blocked then return "waiting" end
    if type(text) ~= "string" then return "unknown" end
    if text == "" and not ns.Guild.MotdSeenNow() then
        -- Before GUILD_MOTD the MOTD can read "" though the guild has one. After a
        -- login, wait for the event; if it does not come, the guild has no MOTD
        -- (the guild export trusts the same "" once the roster has loaded).
        if loginKind ~= "login" then return "unknown" end
        local id = idOf(entry)
        if emptyFor ~= id then emptyFor, emptySince = id, now() end
        if now() - emptySince < MotdPrompt.EMPTY_GRACE_SECONDS then return "loading" end
    end
    return text == entry.motd and "same" or "differs"
end

local function wait()
    if waiting then return end
    local after = type(C_Timer) == "table" and C_Timer.After
    if type(after) ~= "function" then return end
    waiting = pcall(after, MotdPrompt.WAIT_SECONDS, function()
        waiting = false
        MotdPrompt.Check("timer")
    end)
end

-- Remember that `entry`'s version was prompted for (never its text).
local function remember(entry)
    local store, key = LedgerLinkDB.motdPrompt, Inbox.GuildKey(entry)
    store[key] = { sha = entry.motdSha256, at = now() }
    local others = {}
    for k, v in pairs(store) do
        if type(v) ~= "table" or type(v.at) ~= "number" then
            store[k] = nil
        elseif k ~= key then
            others[#others + 1] = k
        end
    end
    table.sort(others, function(a, b)
        if store[a].at ~= store[b].at then return store[a].at < store[b].at end
        return a < b
    end)
    for i = 1, #others - (MotdPrompt.MAX_STORED - 1) do store[others[i]] = nil end
end

local function hideWindow()
    if frame then frame:Hide() end
end

-- The prompt's own close button and Escape count as "Not now". A hide that left
-- the prompt's own shown flag on (the whole UI was hidden) does not.
local function onHide(self)
    if self and self:IsShown() then return end
    if current and session[idOf(current)] == "shown" then MotdPrompt.OnNotNowClick() end
end

local function window()
    if frame then return frame end
    local f = ns.UI.Window("LedgerLinkMotdPrompt", 440, 250)
    local title = ns.UI.Label(f, TEXT.title, "GameFontNormalLarge")
    title:SetPoint("TOP", 0, -18)
    local body = ns.UI.Label(f, TEXT.body, "GameFontHighlightSmall")
    body:SetPoint("TOPLEFT", 22, -46)
    local scroll = CreateFrame("ScrollFrame", "LedgerLinkMotdPromptScroll", f, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", 22, -64)
    scroll:SetPoint("BOTTOMRIGHT", -40, 52)
    textHolder = CreateFrame("Frame", nil, scroll)
    textHolder:SetSize(370, 1)
    -- A label, not an edit box: nothing here can take keyboard focus (UI.lua).
    textLabel = ns.UI.Label(textHolder, nil, "GameFontHighlight")
    textLabel:SetPoint("TOPLEFT")
    textLabel:SetWidth(370)
    textLabel:SetJustifyH("LEFT")
    textLabel:SetJustifyV("TOP")
    scroll:SetScrollChild(textHolder)
    local update = ns.UI.Button(f, TEXT.update, 140, function() MotdPrompt.OnUpdateClick() end, "LedgerLinkMotdPromptUpdate")
    update:SetPoint("BOTTOMLEFT", 50, 18)
    local notNow = ns.UI.Button(f, TEXT.notNow, 140, function() MotdPrompt.OnNotNowClick() end, "LedgerLinkMotdPromptNotNow")
    notNow:SetPoint("BOTTOMRIGHT", -50, 18)
    f:SetScript("OnHide", onHide)
    frame = f
    return f
end

-- Show the prompt for `entry` with the minimap button lit.
local function present(entry)
    session[idOf(entry)] = "shown"
    local f = window()
    -- Verbatim: "|" is doubled so a colour code or link in the text shows as typed.
    textLabel:SetText((string.gsub(entry.motd, "|", "||")))
    local height = textLabel:GetStringHeight()
    textHolder:SetHeight(type(height) == "number" and height > 0 and height or 1)
    ns.Minimap.SetAttention(TEXT.tooltip)
    f:Show()
end

-- Nothing is on offer (the texts match, no rights, another guild): take the prompt down.
local function withdraw()
    current = nil
    hideWindow()
    ns.Minimap.SetAttention(nil)
    Apply.Disarm()
end

-- `entry` differs from the game. Announce it once per login per version.
local function offer(entry)
    current = entry
    local id = idOf(entry)
    if session[id] then return end -- shown, dismissed or applied this session: nothing new
    local stored = LedgerLinkDB.motdPrompt[Inbox.GuildKey(entry)]
    if loginKind == "reload" and type(stored) == "table" and stored.sha == entry.motdSha256 then
        session[id] = "quiet" -- prompted for before this /reload: wait for the next login
        return
    end
    remember(entry)
    ns.Print(TEXT.chat)
    present(entry)
end

--- Compare the wanted MOTD with the game's and show, keep or take down the
--- prompt. Never sets anything. Returns "none" (nothing wanted for this guild),
--- "waiting", "loading", "norights", "unknown", "same" or "differs".
function MotdPrompt.Check(reason)
    local entry = wantedEntry()
    if not entry then
        settled = nil
        if current then withdraw() end
        return "none"
    end
    if current and current ~= entry then withdraw() end -- the player changed guilds
    local id = idOf(entry)
    if settled == id and not FORCED[reason] then return settledAs end
    local status = compare(entry)
    settled = nil -- an answer that could not be refreshed is no answer: the retries must compare again
    if status == "waiting" or status == "loading" then
        wait()
    elseif status == "norights" then
        withdraw()
    elseif status == "same" then
        settled, settledAs = id, status
        withdraw()
    elseif status == "differs" then
        settled, settledAs = id, status
        offer(entry)
    end
    return status
end

--- The text in the prompt's box as shown ("|" doubled), or nil before the prompt was ever shown.
function MotdPrompt.GetText()
    return textLabel and textLabel:GetText() or nil
end

--- "Not now" (also the close button and Escape): gone until the next login or a newer text.
function MotdPrompt.OnNotNowClick()
    if current then session[idOf(current)] = "dismissed" end
    hideWindow()
    ns.Minimap.SetAttention(nil)
    Apply.Disarm()
end

local function finish(id)
    session[id] = "applied"
    hideWindow()
    ns.Minimap.SetAttention(nil)
end

--- "Update MOTD": the ONLY caller of the setter and of the Blizzard-box arming.
function MotdPrompt.OnUpdateClick()
    local entry = current
    lastDirect = nil
    -- Everything is checked again at the click: the guild, the restrictions, the rights.
    if not entry or wantedEntry() ~= entry then
        withdraw()
        return
    end
    if #ns.Blocked.ActiveRestrictions() > 0 then
        ns.Print(TEXT.restricted)
        return
    end
    if not Apply.CanEdit() then
        withdraw()
        return
    end
    local id = idOf(entry)
    local failedNow = false
    if Apply.APPLY == "direct" and not directFailed then
        if Apply.Direct(entry.motd) then
            lastDirect = { id = id, at = now() }
            finish(id)
            return
        end
        directFailed, failedNow = true, true
    end
    -- The officer finishes in Blizzard's own editor (its Accept runs Blizzard's
    -- code): the text is ready there when they open it, and in a copy box here.
    Apply.ArmBlizzardBox(entry.motd)
    ns.ExportFrame.Show("motd", entry.motd, TEXT.copyHint, TEXT.copyTitle)
    if failedNow and not blockedSaid then
        blockedSaid = true
        ns.Print(TEXT.blocked)
    else
        ns.Print(TEXT.box)
    end
    finish(id)
end

--- /rl motd: review the wanted MOTD (an explicit request, so it also reopens a
--- prompt that was dismissed or held back after a /reload).
function MotdPrompt.Open()
    local status = MotdPrompt.Check("slash")
    if status == "differs" and current then
        present(current)
    elseif status == "waiting" then
        ns.Print(TEXT.restricted)
    elseif status == "unknown" or status == "loading" then
        ns.Print(TEXT.notLoaded)
    elseif status == "norights" or (status == "none" and #ns.Blocked.ActiveRestrictions() == 0 and not Apply.CanEdit()) then
        ns.Print(TEXT.noRights)
    else
        ns.Print(status == "same" and TEXT.same or TEXT.none)
    end
end

-- The game reported a block naming the setter after the click had returned:
-- the MOTD was not set. Put the prompt back; the next click takes the other path.
local function onLateBlock(blockedAddon, fn)
    local direct = lastDirect
    if blockedAddon ~= addonName or not direct or not string.find(tostring(fn), "SetMOTD", 1, true) then return end
    lastDirect = nil
    if now() - direct.at > MotdPrompt.LATE_BLOCK_SECONDS then return end
    directFailed = true
    if current and idOf(current) == direct.id and session[direct.id] == "applied" then
        ns.Print(TEXT.blockedLate)
        present(current)
    end
end

function MotdPrompt.OnEvent(event, a, b)
    if event == "PLAYER_ENTERING_WORLD" then
        -- (isInitialLogin, isReloadingUi). Only the first one of this UI load says
        -- which it was; a missing flag counts as a login (one extra prompt at worst).
        if not loginKind then loginKind = (a == false and b ~= false) and "reload" or "login" end
        MotdPrompt.Check(event)
    elseif event == "PLAYER_REGEN_ENABLED" then
        MotdPrompt.Check(event)
    else
        onLateBlock(a, b)
    end
end

local events = CreateFrame("Frame")
MotdPrompt.events = events
for _, event in ipairs({ "PLAYER_ENTERING_WORLD", "PLAYER_REGEN_ENABLED", "ADDON_ACTION_FORBIDDEN", "ADDON_ACTION_BLOCKED" }) do
    pcall(events.RegisterEvent, events, event)
end
events:SetScript("OnEvent", function(_, event, a, b) MotdPrompt.OnEvent(event, a, b) end)
