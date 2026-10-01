-- ArcTrack - the tracking wheel, drawn after the game's ping wheel. Hold the
-- wheel key, point the mouse at a tracking and let go: it switches. A quick
-- tap, or the wheel macro, leaves the wheel up until a click or the next
-- press picks; Esc, a right-click or letting go on the X closes it. You do
-- the picking, so it works where the game hides creature types (dungeons,
-- raids). The mouse is read every frame ONLY while the wheel is up.
--
-- The wheel has as many equal slices as you give it spots (NS.WheelLayout:
-- 3 to 10), spot 1 at the top, then clockwise, with a divider between every
-- two; pointing picks the slice under the pointer, and an empty slice picks
-- nothing. The game's radial art only has a 4-wedge frame and highlight, so
-- the disc, the pointer and the gold ring are the game's, the dividers are
-- drawn lines and the pick wears the ring. One drawing (a dial) serves the
-- wheel you pick from and the editor on the Wheel tab.

local ADDON, NS = ...
local AT = NS.AT
local COL = AT.COL

local function DB() return NS.DB() end

local CIRCLE = "Interface\\CharacterFrame\\TempPortraitAlphaMask"
local TAP = 0.25          -- let go this soon without pointing: the wheel stays up
local SIDE = 0.38         -- |cos| past this puts a name beside its icon (sin 22.5)

-- the wheel key's mouse buttons, as the binding names them
local MOUSE_BIND = { MiddleButton = "BUTTON3", Button4 = "BUTTON4", Button5 = "BUTTON5" }

local host, live          -- the wheel you pick from: a full-screen catcher and its dial
local isOpen, sticky, openedAt, pointed
local ox, oy              -- the cursor where the wheel opened (UIParent units)
local held                -- the wheel key is down: a press while held is a repeat

-- a spot's angle (radians) on a wheel of n spots: 1 at the top, clockwise
local function Angle(spot, n) return math.rad(90 - (spot - 1) * 360 / n) end

-- the slice (1..n) a direction falls in, measured from the wheel's centre
local function Slice(dx, dy, n)
    local fromTop = (90 - math.deg(math.atan2(dy, dx))) % 360
    return math.floor(fromTop / (360 / n) + 0.5) % n + 1
end

-- a dial's sizes at scale k, in whole physical pixels
local function Geo(k)
    local g = { px = AT.Px(UIParent) }
    local function S(v) return math.floor(v / g.px + 0.5) * g.px end
    g.S = S
    g.r = S(96 * k)                       -- the icons' circle
    g.icon, g.iconRest = S(42 * k), S(38 * k)
    g.sel = S(62 * k)
    g.gap = S(6 * k)
    g.half = S(g.r + 52 * k)              -- the dark disc reaches past the icons
    g.dead = 22 * k
    g.inner, g.outer = 30 * k, g.half - 10 * k
    g.font = math.floor(14 * k + 0.5)
    g.k = k
    return g
end

-- one drawn wheel: the disc, the X, the pointer, a slot per spot, the dividers
local function NewDial(parent)
    local d = { slots = {}, lines = {}, shown = {}, n = 0 }
    local ring = CreateFrame("Frame", nil, parent)
    d.ring = ring
    d.bg = ring:CreateTexture(nil, "BACKGROUND")
    d.bg:SetAtlas("Radial_Wheel_BG")
    d.bg:SetPoint("CENTER")
    -- the middle: the X, ringed in gold while it is what you point at
    d.closeRing = ring:CreateTexture(nil, "ARTWORK")
    d.closeRing:SetAtlas("Radial_Wheel_Select_Close")
    d.closeRing:SetPoint("CENTER")
    d.closeIcon = ring:CreateTexture(nil, "OVERLAY")
    d.closeIcon:SetAtlas("Radial_Wheel_Icon_Close")
    d.closeIcon:SetPoint("CENTER")
    d.pointer = ring:CreateTexture(nil, "OVERLAY", nil, 1)
    d.pointer:SetAtlas("Radial_Wheel_Select_Pointer")
    d.pointer:SetPoint("CENTER")
    d.pointer:Hide()
    d.emptyText = ring:CreateFontString(nil, "OVERLAY")
    d.emptyText:SetShadowOffset(1, -1)
    d.emptyText:SetShadowColor(0, 0, 0, 1)
    return d
end

local function DialSlot(d, spot)
    if d.slots[spot] then return d.slots[spot] end
    local s = CreateFrame("Frame", nil, d.ring)
    s.icon = s:CreateTexture(nil, "ARTWORK")
    s.icon:SetAllPoints()
    s.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    -- round, with the circle mask the game uses for its own round art
    s.mask = s:CreateMaskTexture()
    s.mask:SetTexture(CIRCLE, "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
    s.mask:SetAllPoints(s.icon)
    s.icon:AddMaskTexture(s.mask)
    -- the one you point at wears the wheel's gold ring
    s.sel = s:CreateTexture(nil, "OVERLAY")
    s.sel:SetAtlas("Radial_Wheel_Select_Close")
    s.sel:SetPoint("CENTER")
    -- the tracking you are on now, checked as on the display
    s.check = s:CreateTexture(nil, "OVERLAY", nil, 2)
    s.check:SetAtlas("checkmark-minimal")
    s.check:SetDesaturated(true)
    s.check:SetVertexColor(COL.arc[1], COL.arc[2], COL.arc[3], 1)
    s.label = d.ring:CreateFontString(nil, "OVERLAY")
    s.label:SetShadowOffset(1, -1)
    s.label:SetShadowColor(0, 0, 0, 1)
    d.slots[spot] = s
    return s
end

local function DialLine(d, i)
    if d.lines[i] then return d.lines[i] end
    local l = d.ring:CreateLine(nil, "BORDER")
    l:SetColorTexture(1, 1, 1, 1)
    l:SetVertexColor(0.8, 0.82, 0.86, 0.3)
    d.lines[i] = l
    return l
end

local function PlaceSlot(d, spot, on)
    local g, s, e = d.geo, d.slots[spot], d.shown[spot]
    local a = Angle(spot, d.n)
    local x, y = g.S(g.r * math.cos(a)), g.S(g.r * math.sin(a))
    local size = on and g.icon or g.iconRest
    s:ClearAllPoints()
    s:SetSize(size, size)
    s:SetPoint("CENTER", d.ring, "CENTER", x, y)
    s.sel:SetShown(on)
    -- the name outside its icon, clear of the gold ring: beside it left and
    -- right, above it at the top, below it at the bottom
    local c, gap = math.cos(a), g.sel / 2 + g.gap
    s.label:ClearAllPoints()
    if c > SIDE then
        s.label:SetPoint("LEFT", d.ring, "CENTER", x + gap, y)
    elseif c < -SIDE then
        s.label:SetPoint("RIGHT", d.ring, "CENTER", x - gap, y)
    elseif y > 0 then
        s.label:SetPoint("BOTTOM", d.ring, "CENTER", x, y + gap)
    else
        s.label:SetPoint("TOP", d.ring, "CENTER", x, y - gap)
    end
    -- the pointed name lights; one not learned yet stays faint
    local lc = (e.learned == false) and COL.faint or (on and COL.ink or COL.dim)
    s.label:SetTextColor(lc[1], lc[2], lc[3])
end

local function PaintDial(d, pointedSpot)
    for spot = 1, d.n do
        if d.shown[spot] then PlaceSlot(d, spot, spot == pointedSpot) end
    end
    d.closeRing:SetShown(pointedSpot == nil and next(d.shown) ~= nil)
end

-- size a dial and fill it: layout = spot -> tracking on a wheel of n spots.
-- names: override the Show names option (the editor draws none: its list
-- has them)
local function FillDial(d, layout, n, names)
    local g = Geo(DB().wheelScale or 1)
    d.geo, d.n = g, n
    wipe(d.shown)
    for spot, t in pairs(layout) do
        if spot <= n then d.shown[spot] = t end
    end
    local k = g.k
    d.ring:SetSize(g.half * 2, g.half * 2)
    d.bg:SetSize(g.half * 2, g.half * 2)
    d.closeRing:SetSize(g.S(48 * k), g.S(48 * k))
    d.closeIcon:SetSize(g.S(24 * k), g.S(24 * k))
    d.pointer:SetSize(g.S(84 * k), g.S(84 * k))
    d.pointer:Hide()

    if names == nil then names = DB().wheelNames ~= false end
    -- slots are made per spot as needed, so the table can have holes
    for spot, sl in pairs(d.slots) do
        if not d.shown[spot] then
            sl:Hide()
            sl.label:Hide()
        end
    end
    for spot = 1, n do
        local e = d.shown[spot]
        if e then
            local sl = DialSlot(d, spot)
            sl.icon:SetTexture(e.icon)
            -- one not learned yet (the "not learned" option) shows dimmed
            sl.icon:SetDesaturated(e.learned == false)
            sl:SetAlpha((e.learned == false) and 0.55 or 1)
            sl.sel:SetSize(g.sel, g.sel)
            local cs = g.S(16 * k)
            sl.check:SetSize(cs, cs)
            sl.check:ClearAllPoints()
            sl.check:SetPoint("CENTER", sl, "BOTTOMRIGHT", -g.S(4 * k), g.S(4 * k))
            sl.check:SetShown(e.active and true or false)
            sl.label:SetFont(STANDARD_TEXT_FONT, g.font, "")
            sl.label:SetText(NS.Short(e.name))
            sl:Show()
            sl.label:SetShown(names)
        end
    end

    -- equal slices: a divider halfway between every two spots
    local lineW = 2 * g.px
    for i = 1, n do
        local l, m = DialLine(d, i), math.rad(90 - (i - 0.5) * 360 / n)
        l:SetStartPoint("CENTER", d.ring, g.inner * math.cos(m), g.inner * math.sin(m))
        l:SetEndPoint("CENTER", d.ring, g.outer * math.cos(m), g.outer * math.sin(m))
        l:SetThickness(lineW)
        l:Show()
    end
    for i = n + 1, #d.lines do d.lines[i]:Hide() end

    -- a font string takes no text before it has a font ("Font not set")
    d.emptyText:SetFont(STANDARD_TEXT_FONT, g.font, "")
    d.emptyText:SetText("No tracking learned yet")
    d.emptyText:ClearAllPoints()
    d.emptyText:SetPoint("TOP", d.ring, "CENTER", 0, -g.S(20 * k))
    d.emptyText:SetTextColor(COL.dim[1], COL.dim[2], COL.dim[3])
    d.emptyText:SetShown(next(d.shown) == nil)
end

-- the spot the mouse points at, counted from where the wheel opened (the
-- drawn ring is kept on screen at the edges): the slice under the pointer
-- when something sits in it; nil there or inside the dead zone (the X)
local function Pointed(dx, dy)
    local g = live.geo
    if dx * dx + dy * dy < g.dead * g.dead then return nil end
    local spot = Slice(dx, dy, live.n)
    return live.shown[spot] and spot or nil
end

local function Close()
    isOpen, sticky, pointed = false, false, nil
    if host then host:Hide() end
end

local function Pick(spot)
    local e = live.shown[spot]
    Close()
    if e then NS.TrackEntry(e) end
end

local function Track()
    local s = UIParent:GetEffectiveScale()
    local cx, cy = GetCursorPosition()
    local dx, dy = cx / s - ox, cy / s - oy
    local g = live.geo
    -- the pointer turns to the cursor anywhere past the X
    if dx * dx + dy * dy >= g.dead * g.dead then
        live.pointer:SetRotation(math.atan2(dy, dx))
        live.pointer:Show()
    else
        live.pointer:Hide()
    end
    local i = Pointed(dx, dy)
    if i ~= pointed then
        pointed = i
        PaintDial(live, pointed)
    end
end

-- the wheel key bound to a mouse button: once the wheel covers the screen,
-- its press and release reach the wheel instead of the binding
local function IsWheelButton(button)
    local key = NS.BindingKey(NS.WHEEL_BIND)
    local b = MOUSE_BIND[button]
    return key ~= nil and b ~= nil and (key == b or key:sub(-#b - 1) == "-" .. b)
end

local function Build()
    -- the whole screen while up: it catches the click that picks or closes
    host = CreateFrame("Frame", "ArcTrackWheel", UIParent)
    host:SetAllPoints(UIParent)
    host:SetFrameStrata("FULLSCREEN_DIALOG")
    host:EnableMouse(true)
    host:Hide()
    host:SetScript("OnUpdate", Track)
    -- left-click or the wheel's own button picks what you point at; any
    -- other click, or pointing at nothing, closes
    host:SetScript("OnMouseDown", function(_, button)
        if (button == "LeftButton" or IsWheelButton(button)) and pointed then
            Pick(pointed)
        else
            Close()
        end
    end)
    host:SetScript("OnMouseUp", function(_, button)
        if IsWheelButton(button) then NS.WheelKey(false) end
    end)
    -- Esc, or anything else hiding it, leaves nothing half open
    host:SetScript("OnHide", function() isOpen, sticky, pointed = false, false, nil end)
    tinsert(UISpecialFrames, "ArcTrackWheel")

    live = NewDial(host)
    live.intro = live.ring:CreateAnimationGroup()
    live.intro:SetToFinalAlpha(true)
    local fade = live.intro:CreateAnimation("Alpha")
    fade:SetFromAlpha(0)
    fade:SetToAlpha(1)
    fade:SetDuration(0.12)
end

-- stay: true leaves it up until a click or the next press (macro, panel)
local function Open(stay)
    if not NS.isHunter then return end
    if not host then Build() end
    FillDial(live, NS.WheelLayout(DB().wheelUnlearned and true or false))
    local half = live.geo.half
    local S = live.geo.S

    -- pointing counts from the cursor; the ring is kept whole on screen
    local s = UIParent:GetEffectiveScale()
    local cx, cy = GetCursorPosition()
    ox, oy = cx / s, cy / s
    local rx = math.min(math.max(ox, half), UIParent:GetWidth() - half)
    local ry = math.min(math.max(oy, half), UIParent:GetHeight() - half)
    live.ring:ClearAllPoints()
    live.ring:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", S(rx - half), S(ry + half))

    isOpen, sticky, pointed, openedAt = true, stay and true or false, nil, GetTime()
    PaintDial(live, nil)
    live.intro:Play()
    host:Show()
end

-- the wheel key (Bindings.xml runs it on the press AND the release). A
-- press that picks or closes leaves the wheel shut, so its release finds
-- nothing to do.
function NS.WheelKey(down)
    if down then
        if held then return end
        held = true
        if isOpen then
            -- up and waiting after a tap: this press picks (or closes)
            if pointed then Pick(pointed) else Close() end
        else
            Open(false)
        end
        return
    end
    held = false
    if not isOpen or sticky then return end
    if pointed then
        Pick(pointed)
    elseif GetTime() - openedAt < TAP then
        sticky = true         -- a tap: stays up for a click or another press
    else
        Close()               -- let go on the X or an empty slice: nothing changes
    end
end

-- the options panel's "Open the wheel"
function NS.OpenWheel() Open(true) end

-- The Wheel tab's editor: the wheel drawn into the options (the real dial,
-- scaled to fit), every spot shown (an empty one as a faint ring) and every
-- placed tracking, learned or not. A tracking dragged from the tab's list,
-- or from the wheel itself, lands on the spot under the cursor; one dragged
-- off the wheel, or onto the X, leaves it.

local ghost               -- the icon under the cursor while one is dragged

local Editor = {}
Editor.__index = Editor

function NS.NewWheelEditor(parent)
    local ed = setmetatable({ marks = {} }, Editor)
    ed.host = CreateFrame("Frame", nil, parent)
    ed.dial = NewDial(ed.host)
    ed.dial.ring:SetPoint("TOPLEFT", ed.host, "TOPLEFT", 0, 0)
    return ed
end

-- the faint ring that marks a spot on the editor
function Editor:Mark(spot)
    if self.marks[spot] then return self.marks[spot] end
    local m = self.dial.ring:CreateTexture(nil, "ARTWORK", nil, 1)
    m:SetAtlas("Radial_Wheel_Select_Close")
    self.marks[spot] = m
    return m
end

-- redraw from the saved spots, scaled to fit a square fit units wide
function Editor:Draw(fit)
    local d = self.dial
    local plan, n = NS.WheelPlan()
    FillDial(d, plan, n, false)
    local g = d.geo
    local w = g.half * 2
    self.host:SetSize(w, w)
    self.host:SetScale(fit / w)
    for spot, m in pairs(self.marks) do
        if spot > n then m:Hide() end
    end
    for spot = 1, n do
        local m, a = self:Mark(spot), Angle(spot, n)
        m:ClearAllPoints()
        m:SetPoint("CENTER", d.ring, "CENTER", g.S(g.r * math.cos(a)), g.S(g.r * math.sin(a)))
        m:SetSize(g.sel, g.sel)
        m:SetShown(d.shown[spot] == nil)
    end
    -- a placed one is picked up straight off the wheel
    for spot, s in pairs(d.slots) do
        if not s._edDrag then
            s._edDrag = true
            s:EnableMouse(true)
            s:RegisterForDrag("LeftButton")
            s:SetScript("OnDragStart", function()
                local t = d.shown[spot]
                if t then self:BeginDrag(t, spot) end
            end)
            s:SetScript("OnDragStop", function() self:EndDrag() end)
        end
    end
    self:Hover(self.hover)
end

-- light the spot a drag would land on (nil: none)
function Editor:Hover(spot)
    self.hover = spot
    local d = self.dial
    PaintDial(d, (type(spot) == "number" and d.shown[spot]) and spot or nil)
    d.closeRing:SetShown(spot == "x")
    for s, m in pairs(self.marks) do
        local on = (s == spot)
        m:SetDesaturated(not on)
        m:SetAlpha(on and 1 or 0.35)
    end
end

-- where the cursor is on the editor: a spot (1..n), "x" on the middle, or
-- nil off the wheel. Read from the drawn ring, laid out long before a drag.
function Editor:SpotAtCursor()
    local ring, g = self.dial.ring, self.dial.geo
    local rx, ry = ring:GetCenter()
    if not (rx and g) then return nil end
    local s = ring:GetEffectiveScale()
    local x, y = GetCursorPosition()
    local dx, dy = x / s - rx, y / s - ry
    local d2 = dx * dx + dy * dy
    if d2 > g.half * g.half then return nil end
    if d2 < g.dead * g.dead then return "x" end
    return Slice(dx, dy, self.dial.n)
end

-- pick up a tracking (from: the spot it was dragged off, nil from the list)
function Editor:BeginDrag(t, from)
    if not ghost then
        ghost = CreateFrame("Frame", nil, UIParent)
        ghost:SetFrameStrata("TOOLTIP")
        ghost:SetSize(32, 32)
        ghost.icon = ghost:CreateTexture(nil, "ARTWORK")
        ghost.icon:SetAllPoints()
        ghost.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
        local mask = ghost:CreateMaskTexture()
        mask:SetTexture(CIRCLE, "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
        mask:SetAllPoints(ghost.icon)
        ghost.icon:AddMaskTexture(mask)
    end
    self.drag = { key = t.key, from = from }
    ghost.icon:SetTexture(t.icon)
    ghost.icon:SetDesaturated(t.learned == false)
    -- the ghost follows the cursor only while a drag is on
    ghost:SetScript("OnUpdate", function()
        local s = UIParent:GetEffectiveScale()
        local x, y = GetCursorPosition()
        ghost:ClearAllPoints()
        ghost:SetPoint("CENTER", UIParent, "BOTTOMLEFT", x / s, y / s)
        local at = self:SpotAtCursor()
        if at ~= self.hover then self:Hover(at) end
    end)
    ghost:Show()
end

-- the window closing mid-drag: drop nothing
function Editor:CancelDrag()
    if not self.drag then return end
    self.drag = nil
    if ghost then
        ghost:SetScript("OnUpdate", nil)
        ghost:Hide()
    end
    self:Hover(nil)
end

-- drop it: on a spot it goes there (whoever sat there swaps); dragged off
-- the wheel or onto the X, a placed one leaves the wheel
function Editor:EndDrag()
    local drag = self.drag
    if not drag then return end
    self.drag = nil
    if ghost then
        ghost:SetScript("OnUpdate", nil)
        ghost:Hide()
    end
    local at = self:SpotAtCursor()
    self:Hover(nil)
    if type(at) == "number" then
        if at ~= drag.from then NS.SetWheelSpot(drag.key, at) end
    elseif drag.from then
        NS.SetWheelSpot(drag.key, nil)
    end
    if self.onChange then self.onChange() end
end

-- the wheel macro (/click ArcTrackWheelButton) has no release: one press
-- opens the wheel and leaves it up, the next press (or a click) picks
local clickBtn = CreateFrame("Button", "ArcTrackWheelButton", UIParent)
clickBtn:SetSize(1, 1)
clickBtn:SetPoint("TOPLEFT", UIParent, "TOPLEFT", -100, 100)
clickBtn:EnableMouse(false)
clickBtn:SetAlpha(0)
clickBtn:RegisterForClicks("AnyUp", "AnyDown")
clickBtn:SetScript("OnClick", function()
    if isOpen then
        if pointed then Pick(pointed) else Close() end
    else
        Open(true)
    end
end)
