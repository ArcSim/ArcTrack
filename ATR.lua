-- ═══════════════════════════════════════════════════════════════════════════
-- Arc Track (WoW Forever) - hunter tracking that follows your target.
--
-- A small display shows the creature type you are fighting against the
-- tracking you have on; one key, macro or click switches the tracking to
-- match. The Forever build of the retail ArcTrackTest experiment.
--
-- HOW IT WORKS (Forever 1.60.1 API docs + Blizzard's own tracking menu,
-- checked 2026-09-18):
--   * C_Minimap.SetTracking is NOT protected (SecretArguments =
--     "AllowedWhenUntainted" only) and Blizzard's minimap menu calls exactly
--     it, so a key, macro or click can switch tracking - in combat too.
--   * On Forever a hunter tracking change is a real spell cast: the client
--     reports it active only when the cast lands (MINIMAP_UPDATE_TRACKING),
--     and only one tracking is on at a time. A switch therefore reads
--     "switching" until the game confirms it.
--   * UnitCreatureType is SecretWhenUnitIdentityRestricted (instances). The
--     open world returns a plain name + id; in dungeons and raids both are
--     secret: still DISPLAYED (SetText is a secret-safe sink), never
--     compared, so the switch stands down there and says so.
-- Laws: no chat output (feedback lives on the display), no pcall, every
-- possibly-secret value is gated with issecretvalue before any compare,
-- zero idle work (events + one-shot timers only).
-- ═══════════════════════════════════════════════════════════════════════════

local ADDON, NS = ...

-- creature type id (UnitCreatureType's second return) -> tracking spell
local TYPE_SPELL = {
    [1] = 1494,    -- Beast      -> Track Beasts
    [2] = 19879,   -- Dragonkin  -> Track Dragonkin
    [3] = 19878,   -- Demon      -> Track Demons
    [4] = 19880,   -- Elemental  -> Track Elementals
    [5] = 19882,   -- Giant      -> Track Giants
    [6] = 19884,   -- Undead     -> Track Undead
    [7] = 19883,   -- Humanoid   -> Track Humanoids
}
NS.TYPE_SPELL = TYPE_SPELL

-- enUS names: the fallback when a tracking entry carries no spellID
local ENUS = {
    [1494] = "Track Beasts",      [19879] = "Track Dragonkin",
    [19878] = "Track Demons",     [19880] = "Track Elementals",
    [19882] = "Track Giants",     [19884] = "Track Undead",
    [19883] = "Track Humanoids",
}

local BIND = "ARCTRACK_SWITCH"
local PENDING_TIMEOUT = 2.5

local DEFAULTS = {
    show        = true,
    requireTalent = true,       -- silent until Improved Tracking has a point
    style       = "alert",      -- "alert" (what to switch to) | "compare"
    showRight   = false,        -- right tracking: nothing (alert only), or a small check
    look        = "iconText",   -- "iconText" | "icon" | "text"
    layout      = "row",        -- compare style: "row" | "stack"
    background  = false,
    when        = "hostile",    -- "hostile" | "combat" | "always"
    colorMatch  = true,
    matchColor  = { 0.482, 0.847, 0.561 },
    wrongColor  = { 0.949, 0.620, 0.302 },
    pulse       = true,
    keyHint     = true,
    scale       = 1.0,
    fontSize    = 14,
    clickSwitch = false,
    hostileOnly = true,
    autoSwitch  = false,
    minimapHidden = false,
    minimapAngle  = 100,
}

local DB

local function CopyDefault(v)
    if type(v) ~= "table" then return v end
    local t = {}
    for k, x in pairs(v) do t[k] = x end
    return t
end

local function InitDB()
    ArcTrackDB = ArcTrackDB or {}
    DB = ArcTrackDB
    -- 1.0.0 had "Show when: my tracking is wrong" - now "right tracking:
    -- hide it" - and a content picker the two styles replaced
    if DB.when == "wrong" then DB.when, DB.showRight = "hostile", false end
    DB.content = nil
    for k, v in pairs(DEFAULTS) do
        if DB[k] == nil then DB[k] = CopyDefault(v) end
    end
end

function NS.DB() return DB end

local function IsSecret(v)
    return issecretvalue ~= nil and issecretvalue(v)
end
NS.IsSecret = IsSecret

function NS.SpellName(spell)
    return (C_Spell.GetSpellName and C_Spell.GetSpellName(spell)) or ENUS[spell] or "?"
end

function NS.SpellIcon(spell)
    return (C_Spell.GetSpellTexture and C_Spell.GetSpellTexture(spell)) or 134400
end

-- "Track Beasts" -> "Beasts" (enUS); any other string passes through
function NS.Short(name)
    if type(name) ~= "string" then return "?" end
    return (name:gsub("^Track%s+", ""))
end

-- ── the tracking list ───────────────────────────────────────────────────────

local trackIndex = {}     -- our tracking spellID -> minimap tracking index
local spellEntries = {}   -- every spell tracking (hunter AND professions)

local function Scan()
    wipe(trackIndex)
    wipe(spellEntries)
    local byName = {}
    for _, sid in pairs(TYPE_SPELL) do
        local loc = C_Spell.GetSpellName and C_Spell.GetSpellName(sid)
        if loc then byName[loc] = sid end
        byName[ENUS[sid]] = sid
    end
    for i = 1, C_Minimap.GetNumTrackingTypes() or 0 do
        local info = C_Minimap.GetTrackingInfo(i)
        if info and (info.type == "spell" or info.spellID) then
            local sid = info.spellID
            local mine = (sid and ENUS[sid] and sid) or (info.name and byName[info.name])
            if mine then trackIndex[mine] = i end
            spellEntries[#spellEntries + 1] = { index = i, spellID = sid or mine }
        end
    end
end
NS.Scan = Scan

function NS.Known(spell) return trackIndex[spell] ~= nil end

-- the spell tracking that is on right now: spellID, name, texture
function NS.ActiveTracking()
    for _, e in ipairs(spellEntries) do
        local info = C_Minimap.GetTrackingInfo(e.index)
        if info and info.active then
            return e.spellID, info.name, info.texture
        end
    end
end

-- ── Improved Tracking ───────────────────────────────────────────────────────
-- The hunter talent (spell 24293, node 104996 on Forever) adds 1% damage
-- per rank to the creature type you track - the reason the right tracking
-- matters in a fight. By default Arc Track stays silent until at least one
-- rank is learned ("Only with Improved Tracking"). The rank comes from the
-- active talent config; the spellbook is the fallback while the tree is
-- not readable yet.

local IT_SPELL, IT_NODE = 24293, 104996
local itKnown, itRank, itMax = false, nil, 5

local function ReadTalent()
    local rank, maxRank
    local cfg = C_ClassTalents and C_ClassTalents.GetActiveConfigID
        and C_ClassTalents.GetActiveConfigID()
    if cfg and C_Traits and C_Traits.GetNodeInfo then
        local info = C_Traits.GetNodeInfo(cfg, IT_NODE)
        if info and info.ID == IT_NODE then
            rank, maxRank = info.activeRank, info.maxRanks
        end
    end
    itRank = rank
    if maxRank and maxRank > 0 then itMax = maxRank end
    itKnown = (rank or 0) >= 1
    if not itKnown and C_SpellBook and C_SpellBook.IsSpellKnown then
        itKnown = C_SpellBook.IsSpellKnown(IT_SPELL) and true or false
    end
end
NS.ReadTalent = ReadTalent

-- learned?, rank (nil = learned but the tree did not say how far), max
function NS.Talent() return itKnown, itRank, itMax end

-- the gate every alert passes: open when the talent is learned or the
-- requirement is switched off
function NS.TalentGate()
    return (not DB.requireTalent) or itKnown
end

local TALENT_EVENTS = {
    TRAIT_CONFIG_UPDATED = true, TRAIT_NODE_CHANGED = true,
    PLAYER_TALENT_UPDATE = true, ACTIVE_COMBAT_CONFIG_CHANGED = true,
}

-- ── switching ───────────────────────────────────────────────────────────────

local pending, pendingTimer   -- the tracking spell whose cast is in flight

local function ClearPending()
    pending = nil
    if pendingTimer then pendingTimer:Cancel(); pendingTimer = nil end
end

local function StartPending(spell)
    ClearPending()
    pending = spell
    -- no confirmation in time = the cast did not land (on cooldown, moving
    -- out of range of anything, ...): drop back to the real state
    pendingTimer = C_Timer.NewTimer(PENDING_TIMEOUT, function()
        pendingTimer = nil
        pending = nil
        NS.Refresh()
    end)
end

-- everything the display and the switch need to know about the target.
-- A secret creature type is kept ONLY for display (SetText) - no branch
-- ever touches it.
local function ReadTarget()
    local t = {}
    if not UnitExists("target") then return t end
    t.exists = true
    local dead = UnitIsDead("target")
    t.dead = (not IsSecret(dead)) and dead or false
    local hostile = UnitCanAttack("player", "target")
    if not IsSecret(hostile) then
        t.hostile = hostile and true or false
    end                                  -- secret: nil = possibly hostile
    local name, id = UnitCreatureType("target")
    if IsSecret(name) or IsSecret(id) then
        t.secret = true
        t.name = name
    else
        t.name, t.id = name, id
        t.spell = id and TYPE_SPELL[id] or nil
    end
    return t
end

-- one verdict for the display and the panel:
--   state "none" | "unknown" (type hidden) | "notrack" (no tracking exists
--   for the type) | "unlearned" | "match" | "wrong"
function NS.Evaluate()
    local t = ReadTarget()
    local aSpell, aName, aTex = NS.ActiveTracking()
    local v = { target = t, activeSpell = aSpell, activeName = aName,
                activeTex = aTex, pending = pending }
    if not t.exists or t.dead then
        v.state = "none"
    elseif t.secret then
        v.state = "unknown"
    elseif not t.spell then
        v.state = "notrack"
    elseif not trackIndex[t.spell] then
        v.state = "unlearned"
    elseif aSpell == t.spell then
        v.state = "match"
    else
        v.state = "wrong"
    end
    return v
end

local function Feedback(text, kind)
    if NS.OnFeedback then NS.OnFeedback(text, kind) end
end

-- the one switch: key, macro, display click, panel button and auto mode all
-- land here. source "auto" stays quiet on every refusal.
function NS.Switch(source)
    if not NS.isHunter then return false end
    local quiet = (source == "auto")
    if not next(trackIndex) then Scan() end
    local t = ReadTarget()
    if not t.exists or t.dead then
        if not quiet then Feedback("No target", "warn") end
        return false
    end
    if DB.hostileOnly and t.hostile == false then
        if not quiet then Feedback("Not a hostile target", "warn") end
        return false
    end
    if t.secret then
        if not quiet then Feedback("The game hides creature types here", "warn") end
        return false
    end
    if not t.spell then
        if not quiet then Feedback("No tracking for " .. tostring(t.name or "this target"), "warn") end
        return false
    end
    local idx = trackIndex[t.spell]
    if not idx then
        if not quiet then Feedback(NS.SpellName(t.spell) .. " is not learned yet", "warn") end
        return false
    end
    local info = C_Minimap.GetTrackingInfo(idx)
    if info and info.active then
        if not quiet then Feedback("Already tracking " .. NS.Short(info.name), "ok") end
        return true
    end
    if pending == t.spell then return true end   -- that cast is already on its way
    C_Minimap.SetTracking(idx, true)
    StartPending(t.spell)
    if not quiet then Feedback("Tracking " .. NS.Short(NS.SpellName(t.spell)), "ok") end
    NS.Refresh()
    return true
end

function NS.Refresh()
    if NS.RenderDisplay then NS.RenderDisplay() end
end

-- ── key binding ─────────────────────────────────────────────────────────────

BINDING_HEADER_ARCTRACK = "Arc Track"
BINDING_NAME_ARCTRACK_SWITCH = "Switch tracking to my target"

function ArcTrack_Switch()
    NS.Switch("key")
end

function NS.BindingKey()
    return GetBindingKey(BIND)
end

-- out of combat only; key nil clears. Returns ok, reason, displacedAction
function NS.SetSwitchKey(key)
    if InCombatLockdown() then return false, "combat" end
    local old, guard = GetBindingKey(BIND), 0
    while old and guard < 8 do
        SetBinding(old)
        guard = guard + 1
        old = GetBindingKey(BIND)
    end
    local displaced
    if key then
        local prev = GetBindingAction(key)
        if prev and prev ~= "" and prev ~= BIND then displaced = prev end
        SetBinding(key, BIND)
    end
    SaveBindings(GetCurrentBindingSet())
    return true, nil, displaced
end

-- ── the macro: /click ArcTrackButton ────────────────────────────────────────

local MACRO_NAME = "ArcTrack"
local MACRO_BODY = "/click ArcTrackButton"
NS.MACRO_BODY = MACRO_BODY

local clickBtn = CreateFrame("Button", "ArcTrackButton", UIParent)
clickBtn:SetSize(1, 1)
clickBtn:SetPoint("TOPLEFT", UIParent, "TOPLEFT", -100, 100)
clickBtn:EnableMouse(false)
clickBtn:SetAlpha(0)
clickBtn:RegisterForClicks("AnyUp", "AnyDown")
clickBtn:SetScript("OnClick", function() NS.Switch("macro") end)

-- index, or nil + "combat" | "full"
local function EnsureMacro()
    local icon = NS.SpellIcon(1494)
    local idx = GetMacroIndexByName(MACRO_NAME)
    if idx and idx > 0 then
        local _, _, body = GetMacroInfo(idx)
        if body ~= MACRO_BODY and not InCombatLockdown() then
            EditMacro(idx, MACRO_NAME, icon, MACRO_BODY)
        end
        return idx
    end
    if InCombatLockdown() then return nil, "combat" end
    local numAccount, numChar = GetNumMacros()
    local perCharacter = false
    if (numAccount or 0) >= (MAX_ACCOUNT_MACROS or 120) then
        if (numChar or 0) >= (MAX_CHARACTER_MACROS or 18) then return nil, "full" end
        perCharacter = true
    end
    idx = CreateMacro(MACRO_NAME, icon, MACRO_BODY, perCharacter)
    if not idx or idx == 0 then return nil, "full" end
    return idx
end

-- put the macro on the cursor, ready to drop on an action bar
function NS.PickupMacro()
    local idx, reason = EnsureMacro()
    if not idx then return false, reason end
    ClearCursor()
    PickupMacro(idx)
    return true
end

-- ── events ──────────────────────────────────────────────────────────────────

local ev = CreateFrame("Frame")
ev:RegisterEvent("ADDON_LOADED")
ev:RegisterEvent("PLAYER_LOGIN")
ev:SetScript("OnEvent", function(self, event, arg1)
    if event == "ADDON_LOADED" then
        if arg1 == ADDON then
            InitDB()
            self:UnregisterEvent("ADDON_LOADED")
        end
        return
    end
    if event == "PLAYER_LOGIN" then
        local _, class = UnitClass("player")
        NS.isHunter = (class == "HUNTER")
        if NS.isHunter then
            Scan()
            ReadTalent()
            for e in pairs(TALENT_EVENTS) do
                if not (C_EventUtils and C_EventUtils.IsEventValid)
                    or C_EventUtils.IsEventValid(e) then
                    self:RegisterEvent(e)
                end
            end
            self:RegisterEvent("PLAYER_ENTERING_WORLD")
            self:RegisterEvent("PLAYER_TARGET_CHANGED")
            self:RegisterEvent("MINIMAP_UPDATE_TRACKING")
            self:RegisterEvent("SPELLS_CHANGED")
            self:RegisterEvent("PLAYER_REGEN_DISABLED")
            self:RegisterEvent("PLAYER_REGEN_ENABLED")
            self:RegisterEvent("UPDATE_BINDINGS")
            self:RegisterUnitEvent("UNIT_FACTION", "target")
        end
        if NS.OnReady then NS.OnReady() end
    elseif event == "MINIMAP_UPDATE_TRACKING" or event == "SPELLS_CHANGED"
        or event == "PLAYER_ENTERING_WORLD" then
        Scan()
        if pending and NS.ActiveTracking() == pending then ClearPending() end
        if event ~= "MINIMAP_UPDATE_TRACKING" then
            ReadTalent()
            if NS.RefreshPanel then NS.RefreshPanel() end
        end
    elseif TALENT_EVENTS[event] then
        ReadTalent()
        if NS.RefreshPanel then NS.RefreshPanel() end
    elseif event == "PLAYER_TARGET_CHANGED" then
        -- auto mode never switches mid-fight (every switch is a real cast),
        -- and stays off with the talent gate closed
        if DB.autoSwitch and not InCombatLockdown() and NS.TalentGate() then
            NS.Switch("auto")
        end
    elseif event == "UPDATE_BINDINGS" then
        if NS.RefreshPanel then NS.RefreshPanel() end
    end
    NS.Refresh()
end)

-- ── slash ───────────────────────────────────────────────────────────────────

SLASH_ARCTRACK1 = "/arctrack"
SLASH_ARCTRACK2 = "/atr"
SlashCmdList["ARCTRACK"] = function(msg)
    msg = (msg or ""):lower():match("^%s*(.-)%s*$")
    if msg == "switch" then
        NS.Switch("slash")
    elseif NS.TogglePanel then
        NS.TogglePanel()
    end
end
