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

-- enUS names: the fallback when a tracking entry carries no spellID. Every
-- hunter tracking (the wheel offers Track Hidden too, no type needs it)
local ENUS = {
    [1494] = "Track Beasts",      [19879] = "Track Dragonkin",
    [19878] = "Track Demons",     [19880] = "Track Elementals",
    [19882] = "Track Giants",     [19884] = "Track Undead",
    [19883] = "Track Humanoids",  [19885] = "Track Hidden",
}

local BIND = "ARCTRACK_SWITCH"
local WHEEL_BIND = "ARCTRACK_WHEEL"
NS.SWITCH_BIND, NS.WHEEL_BIND = BIND, WHEEL_BIND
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
    dungeonReadout = true,      -- secret instances: show the type + what you track
    dungeonTracking = true,     -- ...with the "Current tracking" line under it
    dungeonLabel = "Target:",   -- your words before the type; emptied = the type alone
    dungeonTrackLabel = "Current tracking:",   -- ...and before the tracking name
    dungeonTrackIcon  = "before",   -- tracking icon: "before" | "after" the name | "none"
    dungeonTrackPlace = "under",    -- the tracking line: "under" | "above" the type
    dungeonColor = { 0.700, 0.780, 0.880 },   -- its own color (theme COL.dim)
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
    gatherTrack = false,        -- between fights: a gathering tracking's spell, false = leave it
    minimapHidden = false,
    minimapAngle  = 100,
    wheelScale  = 1.0,          -- the tracking wheel's size
    wheelNames  = true,         -- names beside the wheel's icons
    wheelUnlearned = false,     -- the wheel also shows tracking not learned yet, dimmed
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
    -- wheel spots saved without a spot count come from a test build: start over
    if DB.wheelSpots and not DB.wheelCount then DB.wheelSpots = nil end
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
    for sid, enus in pairs(ENUS) do
        local loc = C_Spell.GetSpellName and C_Spell.GetSpellName(sid)
        if loc then byName[loc] = sid end
        byName[enus] = sid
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
    -- Find Treasure runs alongside other trackings on Forever, so a hunter tracking must win over it
    local fallback
    for _, e in ipairs(spellEntries) do
        local info = C_Minimap.GetTrackingInfo(e.index)
        if info and info.active then
            if e.spellID and ENUS[e.spellID] then
                return e.spellID, info.name, info.texture
            end
            fallback = fallback or { e.spellID, info.name, info.texture }
        end
    end
    if fallback then return fallback[1], fallback[2], fallback[3] end
end

-- what "Between fights" can pick: every tracking spell you have that is not
-- a hunter one (Find Herbs, Find Minerals, ...), as { key, name }, and your
-- saved pick while the game does not list it
function NS.GatherTrackings()
    if not next(spellEntries) then Scan() end
    local out, saved, seen = {}, DB.gatherTrack, false
    for _, e in ipairs(spellEntries) do
        local info = not (e.spellID and ENUS[e.spellID]) and C_Minimap.GetTrackingInfo(e.index)
        if info then
            local key = e.spellID or info.name
            out[#out + 1] = { key = key, name = info.name }
            if key == saved then seen = true end
        end
    end
    if saved and not seen then
        out[#out + 1] = { key = saved, name = type(saved) == "number" and NS.SpellName(saved) or tostring(saved) }
    end
    return out
end

-- a gathering tracking's place in the game's list (nil = not learned)
local function GatherIndex(want)
    for _, e in ipairs(spellEntries) do
        if e.spellID == want then return e.index end
        if not e.spellID then
            local info = C_Minimap.GetTrackingInfo(e.index)
            if info and info.name == want then return e.index end
        end
    end
end

-- The wheel's spots: you choose how many (3 to 10) and the wheel is drawn
-- with that many equal slices, spot 1 at the top, then clockwise. Keys are
-- spell IDs (a name when the game gives none). Until you change anything
-- (DB.wheelCount and DB.wheelSpots nil) there is one spot per learned
-- tracking, in learn order. Your first change keeps what you see as yours:
-- the count and every spot (key -> spot, false = off). A spot past the count
-- waits off the wheel for a bigger one; a tracking learned later takes the
-- first free spot; one not learned yet is off unless you gave it a spot.

-- the hunter trackings in the order a hunter learns them (the editor's list)
local WHEEL_ORDER = { 1494, 19883, 19884, 19885, 19880, 19878, 19882, 19879 }
local MIN_SPOTS, MAX_SPOTS = 3, 10
NS.WHEEL_MIN, NS.WHEEL_MAX = MIN_SPOTS, MAX_SPOTS

local function Clamp(n) return math.max(MIN_SPOTS, math.min(MAX_SPOTS, n)) end

-- every tracking the wheel knows, as { key, spell, index, name, icon,
-- learned, active }: the eight hunter ones (learned or not, so their spots
-- can be set ahead), then every other tracking spell you have in the game's
-- order
function NS.WheelTrackings()
    if not next(spellEntries) then Scan() end
    local out, taken = {}, {}
    for _, sid in ipairs(WHEEL_ORDER) do
        local idx = trackIndex[sid]
        local info = idx and C_Minimap.GetTrackingInfo(idx)
        if idx then taken[idx] = true end
        out[#out + 1] = { key = sid, spell = sid, index = idx,
            name = (info and info.name) or NS.SpellName(sid),
            icon = (info and info.texture) or NS.SpellIcon(sid),
            learned = info ~= nil, active = (info and info.active) and true or false }
    end
    for _, e in ipairs(spellEntries) do
        local info = (not taken[e.index]) and C_Minimap.GetTrackingInfo(e.index)
        if info then
            out[#out + 1] = { key = e.spellID or info.name, spell = e.spellID, index = e.index,
                name = info.name, icon = info.texture or 134400,
                learned = true, active = info.active and true or false }
        end
    end
    return out
end

-- key -> spot for every tracking on the wheel, and the wheel's spot count.
-- all: count the ones not learned yet as learned (the wheel to come).
local function Arrange(list, all)
    local saved = DB.wheelSpots
    local n = DB.wheelCount
    if not n then
        local k = 0
        for _, t in ipairs(list) do
            if t.learned or all then k = k + 1 end
        end
        n = Clamp(k)
    end
    local spotOf, used = {}, {}
    if not saved then
        local i = 0
        for _, t in ipairs(list) do
            if t.learned or all then
                i = i + 1
                if i <= n then spotOf[t.key] = i end
            end
        end
        return spotOf, n
    end
    -- your spots stand (a planned one holds its spot before it is learned)
    for _, t in ipairs(list) do
        local s = saved[t.key]
        if s and s <= n and not used[s] then spotOf[t.key], used[s] = s, true end
    end
    for _, t in ipairs(list) do
        if (t.learned or all) and saved[t.key] == nil then
            for s = 1, n do
                if not used[s] then spotOf[t.key], used[s] = s, true break end
            end
        end
    end
    return spotOf, n
end

-- the first change: the count and the spots you see become yours
local function Own(list)
    if DB.wheelSpots and DB.wheelCount then return end
    local spotOf, n = Arrange(list, false)
    DB.wheelSpots = DB.wheelSpots or spotOf
    DB.wheelCount = n
end

-- a tracking's spot (nil = off the wheel), and the spot count
function NS.WheelSpot(key)
    return (Arrange(NS.WheelTrackings(), false))[key]
end
function NS.WheelSpotCount()
    local _, n = Arrange(NS.WheelTrackings(), false)
    return n
end

-- what the wheel draws: spot -> tracking, and the spot count. unlearned:
-- the ones not learned yet too, where they will go
function NS.WheelLayout(unlearned)
    local list, out = NS.WheelTrackings(), {}
    local spotOf, n = Arrange(list, unlearned)
    for _, t in ipairs(list) do
        -- a planned spot holds its place, but shows only with the option on
        local s = spotOf[t.key]
        if s and (t.learned or unlearned) then out[s] = t end
    end
    return out, n
end

-- the options' editor: spot -> every placed tracking, learned or not
function NS.WheelPlan()
    local list, out = NS.WheelTrackings(), {}
    local spotOf, n = Arrange(list, false)
    for _, t in ipairs(list) do
        local s = spotOf[t.key]
        if s then out[s] = t end
    end
    return out, n
end

-- move a tracking to a spot (nil = off the wheel). Whatever sat there takes
-- this one's old spot, or the first free one, so nothing leaves the wheel
-- unasked.
function NS.SetWheelSpot(key, spot)
    local list = NS.WheelTrackings()
    Own(list)
    local cur, n = Arrange(list, false)
    local old = cur[key]
    if spot and spot ~= old then
        for k, s in pairs(cur) do
            if k ~= key and s == spot then
                local free
                if not old then
                    local used = { [spot] = true }
                    for k2, s2 in pairs(cur) do if k2 ~= key and k2 ~= k then used[s2] = true end end
                    for s2 = 1, n do if not used[s2] then free = s2 break end end
                end
                DB.wheelSpots[k] = old or free or false
            end
        end
    end
    DB.wheelSpots[key] = spot or false
end

-- how many spots the wheel has (3 to 10); a spot past it waits off the wheel
function NS.SetWheelSpotCount(n)
    Own(NS.WheelTrackings())
    DB.wheelCount = Clamp(math.floor(tonumber(n) or MIN_SPOTS))
end

-- back to one spot per learned tracking, in learn order
function NS.ResetWheelSpots() DB.wheelSpots, DB.wheelCount = nil, nil end

-- "Add all": the wheel grows to hold every tracking (up to 10) and each one
-- not on it takes a free spot, in learn order; yours stay put
function NS.WheelAddAll()
    local list = NS.WheelTrackings()
    Own(list)
    DB.wheelCount = math.max(DB.wheelCount, Clamp(#list))
    local cur, n = Arrange(list, false)
    local used = {}
    for _, s in pairs(cur) do used[s] = true end
    for _, t in ipairs(list) do
        if not cur[t.key] then
            for s = 1, n do
                if not used[s] then DB.wheelSpots[t.key], used[s] = s, true break end
            end
        end
    end
end

-- "Clear not learned": the ones not learned yet leave the wheel with their
-- spots, and the rest close up in order (the wheel shrinks to fit, 3 at
-- least). Each comes back to a free spot once learned.
function NS.WheelClearUnlearned()
    -- untouched, the wheel holds learned ones only: nothing to clear
    if not DB.wheelSpots then return end
    local list = NS.WheelTrackings()
    Own(list)
    local cur = Arrange(list, false)
    local kept = {}
    for _, t in ipairs(list) do
        if t.learned and cur[t.key] then kept[#kept + 1] = t end
        if not t.learned then DB.wheelSpots[t.key] = nil end
    end
    table.sort(kept, function(a, b) return cur[a.key] < cur[b.key] end)
    for i, t in ipairs(kept) do DB.wheelSpots[t.key] = i end
    DB.wheelCount = Clamp(#kept)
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
-- "Between fights" fires once per change (a fight ends, the target goes,
-- back in the world), so a tracking picked by hand after it stays put
local gatherArmed = false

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

-- cast one tracking spell: the target's (NS.Switch) or the wheel's pick
local function SwitchTo(spell, quiet)
    local idx = trackIndex[spell]
    if not idx then
        if not quiet then Feedback(NS.SpellName(spell) .. " is not learned yet", "warn") end
        return false
    end
    if not quiet then gatherArmed = false end
    local info = C_Minimap.GetTrackingInfo(idx)
    if info and info.active then
        if not quiet then Feedback("Already tracking " .. NS.Short(info.name), "ok") end
        return true
    end
    if pending == spell then return true end   -- that cast is already on its way
    C_Minimap.SetTracking(idx, true)
    StartPending(spell)
    if not quiet then Feedback("Tracking " .. NS.Short(NS.SpellName(spell)), "ok") end
    NS.Refresh()
    return true
end

-- the wheel's pick (an NS.WheelTrackings entry): no target needed, so it
-- works where the game hides creature types
function NS.TrackEntry(e)
    if not (NS.isHunter and e) then return false end
    if not next(spellEntries) then Scan() end
    if e.spell and trackIndex[e.spell] then return SwitchTo(e.spell, false) end
    if e.learned == false then
        -- the preview shows what is coming; picking it can only say so
        Feedback((e.spell and NS.SpellName(e.spell) or e.name) .. " is not learned yet", "warn")
        return false
    end
    -- a profession or racial tracking goes by its place in the game's
    -- list, while that place still holds it
    local info = e.index and C_Minimap.GetTrackingInfo(e.index)
    if not info or info.name ~= e.name then return false end
    gatherArmed = false
    if info.active then
        Feedback("Already tracking " .. NS.Short(info.name), "ok")
        return true
    end
    C_Minimap.SetTracking(e.index, true)
    Feedback("Tracking " .. NS.Short(info.name), "ok")
    NS.Refresh()
    return true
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
    return SwitchTo(t.spell, quiet)
end

function NS.Refresh()
    if NS.RenderDisplay then NS.RenderDisplay() end
end

-- Out of combat, auto mode puts one tracking on: the target's (Auto-switch)
-- or, with no enemy targeted, your gathering one (Between fights). Every
-- switch is a real cast on the 1.5 s global cooldown, so a switch that meets
-- the cooldown or another cast waits for it and then looks again.

local AUTO_TRIES = 5
local autoTimer, autoTries, autoGatherOnly = nil, 0, false

local function CancelAuto()
    if autoTimer then autoTimer:Cancel(); autoTimer = nil end
end

-- nil = cast now; a number = busy that many seconds (global cooldown, a
-- cast); false = not now: a cast would end feign death or stealth
local function Hold(spell)
    local v = UnitIsDeadOrGhost("player")
    if IsSecret(v) or v then return false end
    v = UnitIsFeignDeath and UnitIsFeignDeath("player")
    if IsSecret(v) or v then return false end
    v = IsStealthed and IsStealthed()
    if IsSecret(v) or v then return false end
    local cd = C_Spell.GetSpellCooldown and C_Spell.GetSpellCooldown(spell)
    if cd then
        local s, d = cd.startTime, cd.duration
        local readable = not IsSecret(s) and not IsSecret(d) and s and d
        local active = cd.isActive
        if active == nil then active = readable and d > 0 end
        if active then
            if not readable then return 0.5 end
            return math.min(math.max(s + d - GetTime(), 0), 2) + 0.05
        end
    end
    local name, _, _, _, endMS = UnitCastingInfo("player")
    if not IsSecret(name) and name == nil then
        name, _, _, _, endMS = UnitChannelInfo("player")
    end
    if IsSecret(name) or name ~= nil then
        if IsSecret(endMS) or type(endMS) ~= "number" then return 0.5 end
        return math.min(math.max(endMS / 1000 - GetTime(), 0), 2) + 0.05
    end
    return nil
end

-- the tracking auto mode wants on now: spell, its place in the game's list,
-- and whether it is the gathering one. nil = leave your tracking alone.
local function AutoWant(gatherOnly)
    if not NS.isHunter or InCombatLockdown() then return nil end
    if not next(spellEntries) then Scan() end
    local t = ReadTarget()
    if t.exists and not t.dead and not (DB.hostileOnly and t.hostile == false) then
        -- a target the switch acts on decides, never the gathering tracking
        if gatherOnly or not (DB.autoSwitch and NS.TalentGate()) then return nil end
        if t.secret or not t.spell or not trackIndex[t.spell] then return nil end
        return t.spell, trackIndex[t.spell], false
    end
    -- in instances nothing could put your own pick back after a fight
    local inInstance = IsInInstance()
    if not (gatherArmed and DB.gatherTrack) or inInstance then return nil end
    local idx = GatherIndex(DB.gatherTrack)
    if idx then return DB.gatherTrack, idx, true end
end

local function AutoRun()
    autoTimer = nil
    local spell, idx, gather = AutoWant(autoGatherOnly)
    if not spell then return end
    local info = C_Minimap.GetTrackingInfo(idx)
    if not info then return end
    if info.active then
        if gather then gatherArmed = false end
        return
    end
    if pending == spell then return end
    local wait = Hold(spell)
    if wait ~= nil then
        if wait and autoTries < AUTO_TRIES then
            autoTries = autoTries + 1
            autoTimer = C_Timer.NewTimer(wait, AutoRun)
        end
        return
    end
    if gather then gatherArmed = false end
    C_Minimap.SetTracking(idx, true)
    StartPending(spell)
    NS.Refresh()
end

-- a fresh look; gatherOnly: only the gathering tracking may go on
local function AutoCheck(gatherOnly, delay)
    CancelAuto()
    autoTries, autoGatherOnly = 0, gatherOnly and true or false
    if delay then autoTimer = C_Timer.NewTimer(delay, AutoRun) else AutoRun() end
end

-- the "Between fights" pick (false = leave my tracking); a new pick goes on
-- now if nothing is targeted
function NS.SetGatherTrack(v)
    DB.gatherTrack = v or false
    gatherArmed = true
    AutoCheck(true)
end

-- ── key binding ─────────────────────────────────────────────────────────────

BINDING_HEADER_ARCTRACK = "Arc Track"
BINDING_NAME_ARCTRACK_SWITCH = "Switch tracking to my target"
BINDING_NAME_ARCTRACK_WHEEL = "Tracking wheel (hold, point, let go)"

function ArcTrack_Switch()
    NS.Switch("key")
end

-- runOnUp: called on the press AND the release
function ArcTrack_Wheel(keystate)
    if NS.WheelKey then NS.WheelKey(keystate == "down") end
end

-- bind: the switch key (default) or NS.WHEEL_BIND
function NS.BindingKey(bind)
    return GetBindingKey(bind or BIND)
end

-- out of combat only; key nil clears. Returns ok, reason, displacedAction
function NS.SetSwitchKey(key, bind)
    bind = bind or BIND
    if InCombatLockdown() then return false, "combat" end
    local old, guard = GetBindingKey(bind), 0
    while old and guard < 8 do
        SetBinding(old)
        guard = guard + 1
        old = GetBindingKey(bind)
    end
    local displaced
    if key then
        local prev = GetBindingAction(key)
        if prev and prev ~= "" and prev ~= bind then displaced = prev end
        SetBinding(key, bind)
    end
    SaveBindings(GetCurrentBindingSet())
    return true, nil, displaced
end

-- ── the macros: /click ArcTrackButton, /click ArcTrackWheelButton ───────────

-- the wheel's button lives in ATR_Wheel.lua
local MACROS = {
    switch = { name = "ArcTrack",      body = "/click ArcTrackButton",      spell = 1494 },
    wheel  = { name = "ArcTrackWheel", body = "/click ArcTrackWheelButton", spell = 19883 },
}
NS.MACROS = MACROS

local clickBtn = CreateFrame("Button", "ArcTrackButton", UIParent)
clickBtn:SetSize(1, 1)
clickBtn:SetPoint("TOPLEFT", UIParent, "TOPLEFT", -100, 100)
clickBtn:EnableMouse(false)
clickBtn:SetAlpha(0)
clickBtn:RegisterForClicks("AnyUp", "AnyDown")
clickBtn:SetScript("OnClick", function() NS.Switch("macro") end)

-- index, or nil + "combat" | "full"
local function EnsureMacro(m)
    local icon = NS.SpellIcon(m.spell)
    local idx = GetMacroIndexByName(m.name)
    if idx and idx > 0 then
        local _, _, body = GetMacroInfo(idx)
        if body ~= m.body and not InCombatLockdown() then
            EditMacro(idx, m.name, icon, m.body)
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
    idx = CreateMacro(m.name, icon, m.body, perCharacter)
    if not idx or idx == 0 then return nil, "full" end
    return idx
end

-- put a macro on the cursor, ready to drop on an action bar.
-- which: "switch" (default) | "wheel"
function NS.PickupMacro(which)
    local idx, reason = EnsureMacro(MACROS[which or "switch"])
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
            self:RegisterEvent("PLAYER_STARTED_MOVING")
            self:RegisterUnitEvent("UNIT_FACTION", "target")
        end
        if NS.OnReady then NS.OnReady() end
    elseif event == "PLAYER_STARTED_MOVING" then
        -- a gathering switch that had to wait (feign death, stealth, a
        -- cast) tries again once you move; a check already coming will do
        if gatherArmed and DB.gatherTrack and not autoTimer then AutoCheck(true) end
        return
    elseif event == "MINIMAP_UPDATE_TRACKING" or event == "SPELLS_CHANGED"
        or event == "PLAYER_ENTERING_WORLD" then
        Scan()
        if pending and NS.ActiveTracking() == pending then ClearPending() end
        if event ~= "MINIMAP_UPDATE_TRACKING" then
            ReadTalent()
            if NS.RefreshPanel then NS.RefreshPanel() end
        end
        -- back in the world: a moment for the spells to settle first
        if event == "PLAYER_ENTERING_WORLD" and DB.gatherTrack then
            gatherArmed = true
            AutoCheck(true, 2)
        end
    elseif TALENT_EVENTS[event] then
        ReadTalent()
        if NS.RefreshPanel then NS.RefreshPanel() end
    elseif event == "PLAYER_TARGET_CHANGED" or event == "PLAYER_REGEN_ENABLED" then
        -- auto mode never switches mid-fight (every switch is a real cast);
        -- the target's switch stays off with the talent gate closed
        if not InCombatLockdown() then gatherArmed = true end
        AutoCheck(false)
    elseif event == "PLAYER_REGEN_DISABLED" then
        gatherArmed = false
        CancelAuto()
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
