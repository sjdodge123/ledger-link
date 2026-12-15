-- How "Update MOTD" (MotdPrompt.lua, Raid Ledger ROK-2461) applies the wanted
-- guild MOTD. Everything here is reached from that button's OnClick and from
-- nowhere else; the one exception is the pre-fill hook below, which only runs
-- when the officer opens Blizzard's own MOTD editor after such a click.
--
-- Two paths behind one switch:
--
--   "direct"   - call the game's setter (C_GuildInfo.SetMOTD, else GuildSetMOTD)
--                from the click. Whether Forever lets addon code do that is the
--                ROK-2459 question (/rl dev motdtest): the setter is marked
--                HasRestrictions + SecretArguments "AllowedWhenUntainted".
--   "blizzard" - the officer finishes in Blizzard's own MOTD editor, whose
--                Accept runs Blizzard's code: MotdPrompt shows a copy box, and
--                the editor is armed so the wanted text is already in its box
--                when the officer opens it.
--
-- Why the addon does not open Blizzard's editor itself (Forever 1.60.1 UI
-- source, Blizzard_Communities/GuildInfo.lua): the editor is
-- CommunitiesGuildTextEditFrame, opened by CommunitiesGuildTextEditFrame_SetType,
-- which calls EditBox:SetFocus(). Called from addon code that is an
-- addon-initiated focus change, the call that got LedgerLink blocked and crashed
-- the beta client (UI.lua, ExportFrame.lua). It would also write the frame's
-- `type` field from addon code, so Accept would run as tainted as the direct
-- call. Hooking the function instead leaves Blizzard's open and Accept untouched.
local _, ns = ...

local MotdApply = {}
ns.MotdApply = MotdApply

--- The one switch: "blizzard" until the ROK-2459 test answers "allowed" on Forever.
MotdApply.APPLY = "blizzard"
--- How long after the click Blizzard's editor is pre-filled (then it opens as usual).
MotdApply.ARM_SECONDS = 600
--- Blizzard's function that opens its guild text editor (Blizzard_Communities, loaded on demand).
MotdApply.EDITOR_OPENER = "CommunitiesGuildTextEditFrame_SetType"

local function now() return ns.SafeCall(GetServerTime) or time() end

--- Whether this character may edit the guild MOTD. A missing or failing
--- CanEditMOTD() means no.
function MotdApply.CanEdit()
    if type(CanEditMOTD) ~= "function" then return false end
    local ok, can = pcall(CanEditMOTD)
    return ok and can and true or false
end

local function setter()
    local modern = type(C_GuildInfo) == "table" and C_GuildInfo.SetMOTD
    if type(modern) == "function" then return modern, "C_GuildInfo.SetMOTD" end
    if type(GuildSetMOTD) == "function" then return GuildSetMOTD, "GuildSetMOTD" end
    return nil, "none"
end

-- Blocks whose function name contains "SetMOTD" (Blocked.byFn), as DevMotdTest.lua counts them.
local function setterBlocks()
    local n = 0
    for fn, count in pairs(ns.Blocked.byFn) do
        if string.find(fn, "SetMOTD", 1, true) then n = n + count end
    end
    return n
end

-- The game names a blocked function by the name it was called under, so the
-- setter is called as `SetMOTD` here.
local function apply(SetMOTD, text) SetMOTD(text) end

--- Set the guild MOTD to `text` now. Returns true, or false and "no setter",
--- "blocked" (the game reported a block naming the setter) or "error".
--- ONLY MotdPrompt.OnUpdateClick calls this.
function MotdApply.Direct(text)
    local set = setter()
    if not set then return false, "no setter" end
    local before = setterBlocks()
    local ok = pcall(apply, set, text)
    if setterBlocks() > before then return false, "blocked" end
    if not ok then return false, "error" end
    return true
end

local armed          -- { text, at }: put this in Blizzard's editor the next time it opens for the MOTD
local hooked = false

local function editBox(editFrame)
    local container = type(editFrame) == "table" and editFrame.Container
    local scroll = type(container) == "table" and container.ScrollFrame
    local box = type(scroll) == "table" and scroll.EditBox
    return type(box) == "table" and box or nil
end

-- Runs after Blizzard's own code opened its editor for the MOTD (the officer
-- clicked Blizzard's Edit button): that code has just put the current MOTD in
-- the box and focused it. Replace the text, once. Nothing is saved until the
-- officer presses Blizzard's Accept.
local function prefill(editFrame, editType)
    local want = armed
    if not want or editType ~= "motd" then return end
    armed = nil
    if now() - want.at > MotdApply.ARM_SECONDS then return end
    local box = editBox(editFrame)
    if box then box:SetText(want.text) end
end

local function hook()
    if hooked then return true end
    if type(hooksecurefunc) ~= "function" or type(_G[MotdApply.EDITOR_OPENER]) ~= "function" then return false end
    hooked = pcall(hooksecurefunc, MotdApply.EDITOR_OPENER, function(...) pcall(prefill, ...) end)
    return hooked
end

--- Have Blizzard's own MOTD editor hold `text` the next time the officer opens
--- it (within ARM_SECONDS). Returns whether the hook is in place now; if
--- Blizzard's guild window has not loaded yet, it is hooked when it does.
--- ONLY MotdPrompt.OnUpdateClick calls this.
function MotdApply.ArmBlizzardBox(text)
    armed = { text = text, at = now() }
    return hook()
end

--- Forget the armed text (the MOTD now matches, or the prompt was taken down).
function MotdApply.Disarm()
    armed = nil
end

--- `/rl probe` line: the mode and what this client offers.
function MotdApply.ProbeLine()
    local _, name = setter()
    local can = type(CanEditMOTD) ~= "function" and "missing" or (MotdApply.CanEdit() and "yes" or "no")
    local box = hooked and "hooked" or (type(_G[MotdApply.EDITOR_OPENER]) == "function" and "loaded" or "not loaded")
    return string.format("motd apply: %s (setter: %s, can edit: %s, blizzard box: %s)", MotdApply.APPLY, name, can, box)
end

-- Blizzard_Communities is loaded on demand: hook its editor when it arrives, but
-- only once an "Update MOTD" click has armed it.
local events = CreateFrame("Frame")
MotdApply.events = events
events:RegisterEvent("ADDON_LOADED")
events:SetScript("OnEvent", function()
    if armed then hook() end
end)
