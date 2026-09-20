-- ArcTrack - the display, the options panel and the minimap button.
-- Built ENTIRELY from the canonical Arc theme: ATR_Theme.lua is a VERBATIM
-- copy of ArcDisplay's AD_Theme.lua (the Arc source of truth). No hand-drawn
-- widgets: if a control looks wrong, fix the theme source, then re-copy.

local ADDON, NS = ...
local AT = NS.AT
local COL, LAY = AT.COL, AT.LAY

local function DB() return NS.DB() end

-- the Arc Track mark: the crosshair in a cyan box for the addon list (the
-- toc IconTexture), the bare blue-white crosshair for the round minimap
NS.ICON = "Interface\\AddOns\\" .. ADDON .. "\\Media\\ArcTrack_Icon"
NS.ICON_MINIMAP = "Interface\\AddOns\\" .. ADDON .. "\\Media\\ArcTrack_Minimap"

local function Version()
    local v = C_AddOns and C_AddOns.GetAddOnMetadata
        and C_AddOns.GetAddOnMetadata(ADDON, "Version")
    return v and ("v" .. v) or nil
end

-- ── the display ─────────────────────────────────────────────────────────────
-- host (clicks + drag, no art of its own) > plate (optional background) >
-- body (the readout) > edit (the move frame while the panel is open).
-- Child frames draw above their parent, so no art sits on the host.
--
-- Two styles:
--   alert   (default) says what to DO. Wrong tracking = the tracking you
--           need ("Track Beasts") + your switch key, pulsing. Right tracking
--           = a small checked icon, or nothing ("When tracking is right").
--   compare the target's type next to your tracking ("Beast   tracking
--           Humanoids"); a match collapses to ONE checked part - never the
--           same word twice.

local disp, plate, body, edit, pulse
local main, second, keyBox, hint
local editing = false
local feedback, feedbackSeq = nil, 0

local PLATE_BG = { COL.bg[1], COL.bg[2], COL.bg[3], 0.88 }
local EDIT_BG  = { COL.arc[1], COL.arc[2], COL.arc[3], 0.07 }
local ICON_BG  = { 0, 0, 0, 0.55 }
local QUESTION_ICON = 134400     -- the type is hidden in here
local SAMPLE_SPELL = 1494        -- move-mode preview: pretend a Beast is targeted
local SAMPLE_NAME  = "Beast"

-- the position lives in UIParent units, so a size change never walks it
local function PlaceDisplay()
    local d = DB()
    local s = disp:GetScale()
    disp:ClearAllPoints()
    if d.pos and d.pos.x and d.pos.y then
        disp:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", d.pos.x / s, d.pos.y / s)
    else
        disp:SetPoint("CENTER", UIParent, "CENTER", 0, 180 / s)
    end
end

local function SavePosition()
    local l, t = disp:GetLeft(), disp:GetTop()
    if not (l and t) then return end
    local s = disp:GetScale()
    DB().pos = { x = l * s, y = t * s }
end

-- hairlines are sized in physical pixels of the effective scale, so every
-- scale change re-skins them (the pixel-perfect law)
local function ApplyScale()
    if not disp then return end
    local d = DB()
    if math.abs((disp:GetScale() or 1) - d.scale) > 0.001 then
        disp:SetScale(d.scale)
        PlaceDisplay()
    end
    AT.Skin(plate, PLATE_BG, COL.line2)
    AT.Skin(edit, EDIT_BG, COL.arc)
end

-- one [icon][text] part: the icon sits in a skinned box whose 1px border
-- carries the state color; a check badge marks "tracking is right"
local function MakePart()
    local p = {}
    p.box = CreateFrame("Frame", nil, body, "BackdropTemplate")
    p.icon = p.box:CreateTexture(nil, "ARTWORK")
    p.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    p.check = p.box:CreateTexture(nil, "OVERLAY")
    p.check:SetAtlas("checkmark-minimal")
    p.check:SetDesaturated(true)
    p.check:SetPoint("CENTER", p.box, "BOTTOMRIGHT", -2, 2)
    p.text = body:CreateFontString(nil, "OVERLAY")
    p.text:SetJustifyH("LEFT")
    p.text:SetWordWrap(false)
    -- text-only looks carry the check in front of the words instead
    p.tcheck = body:CreateTexture(nil, "OVERLAY")
    p.tcheck:SetAtlas("checkmark-minimal")
    p.tcheck:SetDesaturated(true)
    return p
end

local function HidePart(p)
    p.box:Hide()
    p.text:Hide()
    p.tcheck:Hide()
end

local function BuildDisplay()
    disp = CreateFrame("Button", "ArcTrackDisplay", UIParent)
    disp:SetFrameStrata("MEDIUM")
    disp:SetClampedToScreen(true)
    disp:SetMovable(true)
    disp:SetSize(120, 28)
    disp:RegisterForDrag("LeftButton")
    disp:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    disp:EnableMouse(false)
    disp:Hide()

    plate = CreateFrame("Frame", nil, disp, "BackdropTemplate")
    plate:SetAllPoints()
    plate:SetFrameLevel(disp:GetFrameLevel() + 1)

    body = CreateFrame("Frame", nil, disp)
    body:SetAllPoints()
    body:SetFrameLevel(disp:GetFrameLevel() + 2)

    -- above the icon and key boxes (body + 1)
    edit = CreateFrame("Frame", nil, disp, "BackdropTemplate")
    edit:SetAllPoints()
    edit:SetFrameLevel(disp:GetFrameLevel() + 6)
    edit.tag = edit:CreateFontString(nil, "OVERLAY")
    edit.tag:SetFont(STANDARD_TEXT_FONT, 10, "OUTLINE")
    edit.tag:SetPoint("BOTTOMLEFT", edit, "TOPLEFT", 0, 3)
    edit.tag:SetTextColor(COL.arc[1], COL.arc[2], COL.arc[3])
    edit.tag:SetText("ARC TRACK - drag to move")
    edit:Hide()

    main = MakePart()
    second = MakePart()

    -- the switch key as a small key cap next to the alert
    keyBox = CreateFrame("Frame", nil, body, "BackdropTemplate")
    keyBox.text = keyBox:CreateFontString(nil, "OVERLAY")
    keyBox.text:SetPoint("CENTER")
    keyBox.text:SetTextColor(COL.ink[1], COL.ink[2], COL.ink[3])
    keyBox:Hide()

    hint = body:CreateFontString(nil, "OVERLAY")
    hint:SetJustifyH("LEFT")
    hint:SetWordWrap(false)

    -- the wrong-tracking pulse runs in the client's animation system, never
    -- in a Lua OnUpdate (zero idle work)
    pulse = body:CreateAnimationGroup()
    pulse:SetLooping("BOUNCE")
    local fade = pulse:CreateAnimation("Alpha")
    fade:SetFromAlpha(1)
    fade:SetToAlpha(0.35)
    fade:SetDuration(0.6)
    fade:SetSmoothing("IN_OUT")

    disp:SetScript("OnDragStart", function(self)
        if editing then self:StartMoving() end
    end)
    disp:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        AT.SnapWindow(self)
        SavePosition()
    end)
    disp:SetScript("OnClick", function(_, button)
        if editing then return end
        if button == "RightButton" then
            NS.TogglePanel()
        else
            NS.Switch("click")
        end
    end)
    disp:SetScript("OnEnter", function(self)
        if editing then return end
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:AddLine("|cff3fc9f2Arc|r Track", 1, 1, 1)
        GameTooltip:AddLine("Left-click: switch tracking to your target", COL.dim[1], COL.dim[2], COL.dim[3])
        GameTooltip:AddLine("Right-click: options", COL.dim[1], COL.dim[2], COL.dim[3])
        GameTooltip:Show()
    end)
    disp:SetScript("OnLeave", function() GameTooltip:Hide() end)

    disp:RegisterEvent("UI_SCALE_CHANGED")
    disp:RegisterEvent("DISPLAY_SIZE_CHANGED")
    disp:SetScript("OnEvent", function()
        ApplyScale()
        NS.RenderDisplay()
    end)

    ApplyScale()
    PlaceDisplay()
end

-- a width read that survives a secret string: never arithmetic on a secret
local function Measure(fs, fallback)
    local w = fs:GetStringWidth()
    if NS.IsSecret(w) or not w then return fallback end
    return w
end

-- lay one part out from x on the line centered at cy; returns its width.
-- spec = { text, icon, font, color, border, check, checkColor, desat }
local function PlacePart(p, spec, x, cy, iconSize, flags)
    local d = DB()
    local useIcon = d.look ~= "text" and spec.icon ~= nil
    local useText = d.look ~= "icon" or not useIcon
    p.box:ClearAllPoints()
    p.text:ClearAllPoints()
    p.tcheck:ClearAllPoints()
    local w = 0
    if useIcon then
        p.box:SetSize(iconSize, iconSize)
        p.box:SetPoint("LEFT", body, "TOPLEFT", x, -cy)
        AT.Skin(p.box, ICON_BG, spec.border or COL.line2)
        local px = AT.Px(p.box)
        p.icon:ClearAllPoints()
        p.icon:SetPoint("TOPLEFT", px, -px)
        p.icon:SetPoint("BOTTOMRIGHT", -px, px)
        p.icon:SetTexture(spec.icon)
        p.icon:SetDesaturated(spec.desat and true or false)
        local cs = math.floor(iconSize * 0.62 + 0.5)
        local cc = spec.checkColor or COL.arc
        p.check:SetSize(cs, cs)
        p.check:SetVertexColor(cc[1], cc[2], cc[3], 1)
        p.check:SetShown(spec.check and true or false)
        p.box:Show()
        w = iconSize
    else
        p.box:Hide()
    end
    local tx = x + w + (useIcon and 6 or 0)
    if spec.check and not useIcon then
        local cs = math.floor(spec.font * 1.15 + 0.5)
        local cc = spec.checkColor or COL.arc
        p.tcheck:SetSize(cs, cs)
        p.tcheck:SetVertexColor(cc[1], cc[2], cc[3], 1)
        p.tcheck:SetPoint("LEFT", body, "TOPLEFT", tx, -cy)
        p.tcheck:Show()
        tx = tx + cs + 3
    else
        p.tcheck:Hide()
    end
    if not useText then
        p.text:Hide()
        return w
    end
    p.text:SetFont(STANDARD_TEXT_FONT, spec.font, flags)
    p.text:SetText(spec.text)          -- a secret type name is fine here
    local c = spec.color or COL.ink
    p.text:SetTextColor(c[1], c[2], c[3])
    p.text:SetPoint("LEFT", body, "TOPLEFT", tx, -cy)
    p.text:Show()
    return (tx - x) + Measure(p.text, 60)
end

-- the switch key as a key cap; returns its width (0 = no key bound)
local function PlaceKey(x, cy, font)
    local key = NS.BindingKey()
    if not key then
        keyBox:Hide()
        return 0
    end
    keyBox.text:SetFont(STANDARD_TEXT_FONT, font, "")
    keyBox.text:SetText(GetBindingText(key))
    local w = math.floor(Measure(keyBox.text, 12) + 10 + 0.5)
    keyBox:SetSize(w, font + 6)
    keyBox:ClearAllPoints()
    keyBox:SetPoint("LEFT", body, "TOPLEFT", x, -cy)
    AT.Skin(keyBox, COL.well, COL.line2)
    keyBox:Show()
    return w
end

local function Visible(v, state)
    local d = DB()
    if not (NS.isHunter and d.show) then return false end
    if editing then return true end
    if not NS.TalentGate() then return false end   -- no Improved Tracking yet
    local t = v.target
    local attackable = t.exists and not t.dead and t.hostile ~= false
    if d.when == "combat" and not InCombatLockdown() then return false end
    if d.when ~= "always" and not attackable then return false end
    if state == "match" then return d.showRight and true or false end
    if state == "wrong" or state == "unknown" then return true end
    -- nothing to act on (no target, no tracking for the type, not learned):
    -- the compare readout still names it, the alert only with "Always"
    return d.style == "compare" or d.when == "always"
end

function NS.RenderDisplay()
    if not disp then return end
    local d = DB()
    local v = NS.Evaluate()
    local t = v.target
    local sample = editing and not t.exists
    local state, need = v.state, t.spell
    if sample then
        need = SAMPLE_SPELL
        state = (v.activeSpell == SAMPLE_SPELL) and "match" or "wrong"
    end
    if not Visible(v, state) then
        pulse:Stop()
        disp:Hide()
        return
    end

    local fsz = d.fontSize
    local flags = d.background and "" or "OUTLINE"
    local pendingNow = v.pending ~= nil and not sample and state == "wrong"
    local rightC = d.colorMatch and d.matchColor or COL.ink
    local wrongC = d.colorMatch and d.wrongColor or COL.ink
    local rightB = d.colorMatch and d.matchColor or COL.line2
    local wrongB = d.colorMatch and d.wrongColor or COL.line2
    local checkC = d.colorMatch and d.matchColor or COL.arc
    local showKey = false
    local p1, p2

    if d.style == "compare" then
        p1 = { font = fsz }
        if sample then
            p1.text, p1.icon = SAMPLE_NAME, NS.SpellIcon(SAMPLE_SPELL)
        elseif not t.exists then
            p1.text, p1.color = "No target", COL.dim
        elseif t.secret then
            p1.text, p1.icon, p1.color, p1.desat = t.name, QUESTION_ICON, COL.dim, true
        else
            p1.text = t.name or "Unknown"
            p1.icon = need and NS.SpellIcon(need) or nil
        end
        if state == "match" then
            -- the tracking covers the target: one checked part, not two names
            p1.color, p1.border, p1.check, p1.checkColor = rightC, rightB, true, checkC
        else
            if state == "wrong" then
                p1.color, p1.border = wrongC, wrongB
                showKey = not pendingNow
            end
            p2 = { font = math.max(9, fsz - 2), color = COL.dim }
            if pendingNow then
                p2.text, p2.icon = "Switching...", NS.SpellIcon(v.pending)
                p2.color, p2.border = COL.arc, COL.arc
            elseif v.activeName then
                p2.text, p2.icon = "tracking " .. NS.Short(v.activeName), v.activeTex
            else
                p2.text = "nothing tracked"
            end
        end
    else
        p1 = { font = fsz }
        if state == "wrong" then
            if pendingNow then
                p1.text, p1.icon = "Switching...", NS.SpellIcon(v.pending)
                p1.color, p1.border = COL.arc, COL.arc
            else
                -- the instruction itself: the tracking you need
                p1.text, p1.icon = NS.SpellName(need), NS.SpellIcon(need)
                p1.color, p1.border = wrongC, wrongB
                showKey = true
            end
        elseif state == "match" then
            p1.text, p1.icon = NS.Short(v.activeName), v.activeTex
            p1.color, p1.border, p1.check, p1.checkColor = rightC, rightB, true, checkC
        elseif state == "unknown" then
            p1.text, p1.icon, p1.color, p1.desat = t.name, QUESTION_ICON, COL.dim, true
        else
            -- quiet: what you track right now (Show when: Always)
            p1.text = v.activeName and NS.Short(v.activeName) or "Nothing tracked"
            p1.icon, p1.color = v.activeTex, COL.dim
        end
    end

    -- hint line: a fresh reply to a key press wins, then the dungeon note
    local hintText, hc
    if feedback then
        hintText = feedback.text
        hc = (feedback.kind == "warn") and wrongC or COL.arc
    elseif d.keyHint and state == "unknown" then
        hintText, hc = "Hidden in here - switch by hand", COL.faint
    elseif d.keyHint and state == "unlearned" and d.style == "compare" then
        hintText, hc = NS.SpellName(t.spell) .. " not learned yet", COL.faint
    end

    -- geometry
    local pad = d.background and 7 or 2
    local bigIcon, smallIcon = fsz + 12, fsz + 6
    local function PartH(spec, size)
        local hasIcon = d.look ~= "text" and spec.icon ~= nil
        return math.max(hasIcon and size or 0, spec.font + 6)
    end
    HidePart(main)
    HidePart(second)
    local stack = p2 and d.layout == "stack"
    local line1 = PartH(p1, bigIcon)
    if p2 and not stack then line1 = math.max(line1, PartH(p2, smallIcon)) end
    local cy = pad + line1 / 2
    local x = pad + PlacePart(main, p1, pad, cy, bigIcon, flags)
    if showKey and d.keyHint then
        local kw = PlaceKey(x + 8, cy, math.max(9, fsz - 3))
        if kw > 0 then x = x + 8 + kw end
    else
        keyBox:Hide()
    end
    local w, y = x - pad, pad + line1
    if p2 then
        if stack then
            local h2 = PartH(p2, smallIcon)
            w = math.max(w, PlacePart(second, p2, pad, y + 3 + h2 / 2, smallIcon, flags))
            y = y + 3 + h2
        else
            w = (x + 14 + PlacePart(second, p2, x + 14, cy, smallIcon, flags)) - pad
        end
    end
    if hintText then
        hint:SetFont(STANDARD_TEXT_FONT, math.max(9, fsz - 4), flags)
        hint:SetText(hintText)
        hint:SetTextColor(hc[1], hc[2], hc[3])
        hint:ClearAllPoints()
        hint:SetPoint("TOPLEFT", body, "TOPLEFT", pad, -(y + 3))
        hint:Show()
        w = math.max(w, Measure(hint, 80))
        y = y + 3 + math.max(9, fsz - 4) + 3
    else
        hint:Hide()
    end

    -- whole physical pixels, so the plate's hairlines stay crisp
    local px = AT.Px(disp)
    disp:SetSize(math.ceil((w + pad * 2) / px) * px, math.ceil((y + pad) / px) * px)

    plate:SetShown(d.background and true or false)
    edit:SetShown(editing)
    disp:EnableMouse(editing or d.clickSwitch)
    if d.pulse and state == "wrong" and not pendingNow then
        if not pulse:IsPlaying() then pulse:Play() end
    else
        pulse:Stop()
    end
    disp:Show()
end

-- replies to a press: on the display's hint line, or - with no display on
-- screen - the game's own message line. Never chat.
function NS.OnFeedback(text, kind)
    feedbackSeq = feedbackSeq + 1
    local seq = feedbackSeq
    feedback = { text = text, kind = kind }
    if not (disp and disp:IsShown()) and UIErrorsFrame then
        local c = (kind == "warn") and DB().wrongColor or COL.arc
        UIErrorsFrame:AddMessage(text, c[1], c[2], c[3])
    end
    NS.RenderDisplay()
    C_Timer.After(2.5, function()
        if seq == feedbackSeq then
            feedback = nil
            NS.RenderDisplay()
        end
    end)
end

-- the panel open = move mode: preview content inside a cyan frame, draggable
function NS.SetEditing(on)
    editing = on and true or false
    NS.RenderDisplay()
end

-- ── panel ───────────────────────────────────────────────────────────────────

local panel
local pages = {}
local TABS = { "Display", "Switching" }
local ui = { tab = "Display" }
local capturing, capFrame
local keyNote, macroNote

local STYLE_ITEMS = {
    { value = "alert",   text = "Alert: what to switch to" },
    { value = "compare", text = "Target vs tracking" },
}
local LOOK_ITEMS = {
    { value = "iconText", text = "Icon and text" },
    { value = "icon",     text = "Icon only" },
    { value = "text",     text = "Text only" },
}
local LAYOUT_ITEMS = {
    { value = "row",   text = "Side by side" },
    { value = "stack", text = "Stacked" },
}
local RIGHT_ITEMS = {
    { value = false, text = "Hide it (alert only)" },
    { value = true,  text = "Show a check" },
}
local WHEN_ITEMS = {
    { value = "hostile", text = "I target something attackable" },
    { value = "combat",  text = "I am in combat" },
    { value = "always",  text = "Always" },
}

-- getter + setter pair for a plain display setting
local function Opt(key)
    return function() return DB()[key] end,
        function(v) DB()[key] = v; NS.RenderDisplay() end
end

-- one line on where Improved Tracking stands and what it means for alerts
local function TalentRow(pg, visibleFn)
    local row = AT.AddRow(pg, LAY.descH, visibleFn)
    local fs = row:CreateFontString(nil, "OVERLAY")
    fs:SetFont(STANDARD_TEXT_FONT, 11, "")
    fs:SetPoint("LEFT", 10, 0)
    fs:SetPoint("RIGHT", -10, 0)
    fs:SetJustifyH("LEFT")
    fs:SetWordWrap(false)
    row._sync = function()
        local known, rank, max = NS.Talent()
        local c
        if known and rank and rank >= 1 then
            fs:SetText(("Improved Tracking %d/%d - the right tracking adds %d%% damage."):format(rank, max, rank))
            c = COL.arc
        elseif known then
            fs:SetText("Improved Tracking learned - the right tracking adds damage.")
            c = COL.arc
        elseif DB().requireTalent then
            fs:SetText("No points in Improved Tracking yet - alerts stay hidden.")
            c = DB().wrongColor
        else
            fs:SetText("No points in Improved Tracking - alerts show anyway.")
            c = COL.dim
        end
        fs:SetTextColor(c[1], c[2], c[3])
    end
    return row
end

local function BuildDisplayTab(pg)
    local function shown() return DB().show end
    local function relayout() AT.LayoutPage(pg) end

    AT.RowDesc(pg, "Arc Track is for hunters - log in on a hunter to use it.", nil,
        function() return not NS.isHunter end)

    AT.Section(pg, "Display")
    local g, s = Opt("show")
    AT.RowToggle(pg, "Show the display", g, s, nil,
        "The alert that appears when your tracking does not match your target - and only then, unless you also ask for a check when it is right.")
    g, s = Opt("requireTalent")
    AT.RowToggle(pg, "Only with Improved Tracking", g, s, shown,
        "Stays silent until you have at least one point in Improved Tracking, the talent that adds damage to the creature type you track. Turn it off to get alerts without the talent, or to test.")
    TalentRow(pg, shown)
    g, s = Opt("style")
    AT.RowDropdown(pg, panel, "Style", g, s, function() return STYLE_ITEMS end, shown, relayout)
    g, s = Opt("look")
    AT.RowDropdown(pg, panel, "Look", g, s, function() return LOOK_ITEMS end, shown)
    g, s = Opt("layout")
    AT.RowDropdown(pg, panel, "Layout", g, s, function() return LAYOUT_ITEMS end,
        function() return DB().show and DB().style == "compare" end)
    g, s = Opt("showRight")
    AT.RowDropdown(pg, panel, "When tracking is right", g, s, function() return RIGHT_ITEMS end, shown)
    g, s = Opt("when")
    AT.RowDropdown(pg, panel, "Show when", g, s, function() return WHEN_ITEMS end, shown)
    g, s = Opt("background")
    AT.RowToggle(pg, "Background", g, s, shown,
        "Off: only the icon and text, outlined so they read over the world.")

    AT.Section(pg, "Colors", { visibleFn = shown })
    g, s = Opt("colorMatch")
    AT.RowToggle(pg, "Color by match", g, s, shown,
        "Green with a check when your tracking covers the target, orange when you need to switch.")
    local function colored() return DB().show and DB().colorMatch end
    g, s = Opt("matchColor")
    AT.RowColor(pg, "Right tracking", g, s, colored)
    g, s = Opt("wrongColor")
    AT.RowColor(pg, "Wrong tracking", g, s, colored)
    g, s = Opt("pulse")
    AT.RowToggle(pg, "Pulse when tracking is wrong", g, s, shown,
        "The display gently fades in and out until your tracking matches the target.")
    g, s = Opt("keyHint")
    AT.RowToggle(pg, "Show the switch key", g, s, shown,
        "Your switch key as a small key cap next to the alert, plus a note in dungeons, where the game hides creature types.")

    AT.Section(pg, "Size and position", { visibleFn = shown })
    AT.RowSlider(pg, "Size", function() return DB().scale end,
        function(v) DB().scale = v; ApplyScale(); NS.RenderDisplay() end,
        0.5, 2.0, 0.05, true, shown)
    g, s = Opt("fontSize")
    AT.RowSlider(pg, "Text size", g, s, 9, 28, 1, false, shown)
    AT.RowButton(pg, "Reset position", function()
        DB().pos = nil
        if disp then PlaceDisplay() end
        NS.RenderDisplay()
    end, shown, 130)
    AT.RowDesc(pg, "While this window is open the display shows a preview in a cyan frame - drag it anywhere.",
        nil, shown)
end

-- ── switch key capture ──────────────────────────────────────────────────────

local MODIFIERS = { LSHIFT = true, RSHIFT = true, LCTRL = true, RCTRL = true,
                    LALT = true, RALT = true, LMETA = true, RMETA = true }
local MOUSE_KEYS = { MiddleButton = "BUTTON3", Button4 = "BUTTON4", Button5 = "BUTTON5" }

local function Chord(key)
    return (IsAltKeyDown() and "ALT-" or "") .. (IsControlKeyDown() and "CTRL-" or "")
        .. (IsShiftKeyDown() and "SHIFT-" or "") .. key
end

local function StopCapture()
    capturing = false
    if capFrame then capFrame:Hide() end
    NS.RefreshPanel()
end

local function CommitKey(key)
    local ok, reason, displaced = NS.SetSwitchKey(key)
    if not ok then
        keyNote = (reason == "combat") and "Keys can't change during combat." or nil
    elseif displaced then
        local name = _G["BINDING_NAME_" .. displaced] or displaced
        keyNote = ("That key was on \"%s\" - it switches tracking now."):format(name)
    else
        keyNote = nil
    end
    StopCapture()
end

local function StartCapture()
    if InCombatLockdown() then
        keyNote = "Keys can't change during combat."
        NS.RefreshPanel()
        return
    end
    if not capFrame then
        capFrame = CreateFrame("Frame", nil, panel)
        capFrame:SetAllPoints(panel)
        capFrame:EnableKeyboard(true)
        capFrame:SetPropagateKeyboardInput(false)
        capFrame:SetScript("OnKeyDown", function(_, key)
            if key == "ESCAPE" then StopCapture() return end
            if MODIFIERS[key] then return end
            CommitKey(Chord(key))
        end)
        -- a fight starting mid-capture must never leave the keyboard eaten
        capFrame:RegisterEvent("PLAYER_REGEN_DISABLED")
        capFrame:SetScript("OnEvent", StopCapture)
        capFrame:Hide()
    end
    capturing = true
    keyNote = nil
    capFrame:Show()
    NS.RefreshPanel()
end

local function KeyRow(pg)
    local row = AT.AddRow(pg, LAY.rowH)
    local lbl = AT.RowLabel(row, "Switch key")
    local b = AT.MakeSmallButton(row, "", 150)
    b:SetPoint("LEFT", row._ctrlX, 0)
    local clr = AT.MakeSmallButton(row, "Clear", 60)
    clr:SetPoint("LEFT", b, "RIGHT", 6, 0)
    b:SetScript("OnClick", function()
        AT.CloseDropdown()
        if capturing then StopCapture() else StartCapture() end
    end)
    -- middle / side mouse buttons bind too, while capturing
    b:SetScript("OnMouseDown", function(_, button)
        if capturing and MOUSE_KEYS[button] then CommitKey(Chord(MOUSE_KEYS[button])) end
    end)
    clr:SetScript("OnClick", function()
        local ok, reason = NS.SetSwitchKey(nil)
        keyNote = (not ok and reason == "combat") and "Keys can't change during combat." or nil
        NS.RefreshPanel()
    end)
    AT.Tooltip(b, "Switch key", "Click, then press the key (or middle / side mouse button) you want. Esc cancels.")
    row._colLabel, row._colCtrl = lbl, b
    row._sync = function()
        local key = NS.BindingKey()
        if capturing then
            b.fs:SetText("Press a key...")
            b.fs:SetTextColor(COL.arc[1], COL.arc[2], COL.arc[3])
        elseif key then
            b.fs:SetText(GetBindingText(key))
            b.fs:SetTextColor(COL.ink[1], COL.ink[2], COL.ink[3])
        else
            b.fs:SetText("Not set")
            b.fs:SetTextColor(COL.faint[1], COL.faint[2], COL.faint[3])
        end
        clr:SetShown(key ~= nil and not capturing)
    end
    return row
end

-- a one-line status row in the warning color, shown only while it has text
local function NoteRow(pg, textFn)
    local row = AT.AddRow(pg, LAY.descH, function() return textFn() ~= nil end)
    local fs = row:CreateFontString(nil, "OVERLAY")
    fs:SetFont(STANDARD_TEXT_FONT, 11, "")
    fs:SetPoint("LEFT", 10, 0)
    fs:SetPoint("RIGHT", -10, 0)
    fs:SetJustifyH("LEFT")
    fs:SetWordWrap(false)
    row._sync = function()
        local c = DB().wrongColor
        fs:SetTextColor(c[1], c[2], c[3])
        fs:SetText(textFn() or "")
    end
    return row
end

local function MacroRow(pg)
    local row = AT.AddRow(pg, 46)
    local b = CreateFrame("Button", nil, row, "BackdropTemplate")
    b:SetSize(36, 36)
    b:SetPoint("LEFT", 10, 0)
    AT.Skin(b, COL.well, COL.line2)
    local ic = b:CreateTexture(nil, "ARTWORK")
    ic:SetPoint("TOPLEFT", 2, -2)
    ic:SetPoint("BOTTOMRIGHT", -2, 2)
    ic:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    ic:SetTexture(NS.SpellIcon(1494))
    local function grab()
        local ok, reason = NS.PickupMacro()
        if ok then
            macroNote = nil
        else
            macroNote = (reason == "combat") and "Macros can't be made during combat."
                or "Your macro list is full - free a slot first."
        end
        AT.LayoutPage(pg)
    end
    b:RegisterForDrag("LeftButton")
    b:SetScript("OnDragStart", grab)
    b:SetScript("OnClick", grab)
    b:SetScript("OnEnter", function(self)
        self:SetBackdropBorderColor(COL.arc[1], COL.arc[2], COL.arc[3], 1)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:AddLine("Arc Track macro", 1, 1, 1)
        GameTooltip:AddLine("Drag this onto an action bar. Pressing it switches tracking to your target.",
            COL.dim[1], COL.dim[2], COL.dim[3], true)
        GameTooltip:AddLine("Creates a macro named ArcTrack if you do not have one.",
            COL.faint[1], COL.faint[2], COL.faint[3], true)
        GameTooltip:Show()
    end)
    b:SetScript("OnLeave", function(self)
        self:SetBackdropBorderColor(COL.line2[1], COL.line2[2], COL.line2[3], 1)
        GameTooltip:Hide()
    end)
    local l1 = row:CreateFontString(nil, "OVERLAY")
    l1:SetFont(STANDARD_TEXT_FONT, 12, "")
    l1:SetPoint("TOPLEFT", b, "TOPRIGHT", 10, -4)
    l1:SetTextColor(COL.ink[1], COL.ink[2], COL.ink[3])
    l1:SetText("Drag onto an action bar")
    local l2 = row:CreateFontString(nil, "OVERLAY")
    l2:SetFont(STANDARD_TEXT_FONT, 11, "")
    l2:SetPoint("BOTTOMLEFT", b, "BOTTOMRIGHT", 10, 4)
    l2:SetTextColor(COL.faint[1], COL.faint[2], COL.faint[3])
    l2:SetText("or write your own: " .. NS.MACRO_BODY)
    return row
end

local mmBtn

local function BuildSwitchTab(pg)
    AT.Section(pg, "Switch key")
    KeyRow(pg)
    NoteRow(pg, function() return keyNote end)
    AT.RowDesc(pg, "With a target selected, the key switches your tracking to match it - in combat too. It is also listed under Key Bindings > AddOns > Arc Track.")

    AT.Section(pg, "Macro")
    MacroRow(pg)
    NoteRow(pg, function() return macroNote end)

    AT.Section(pg, "Behavior")
    local g, s = Opt("hostileOnly")
    AT.RowToggle(pg, "Only hostile targets", g, s, nil,
        "Friendly NPCs and players never switch your tracking.")
    g, s = Opt("clickSwitch")
    AT.RowToggle(pg, "Click the display to switch", g, s, nil,
        "Left-click the display to switch, right-click it for options. Off: clicks pass through the display to the world.")
    g, s = Opt("autoSwitch")
    AT.RowToggle(pg, "Auto-switch out of combat", g, s, nil,
        "Switches by itself when you target a hostile mob while out of combat. Never mid-fight: on Forever every switch is a real spell cast.")
    AT.RowButton(pg, "Switch now", function() NS.Switch("panel") end, nil, 120)

    AT.Section(pg, "Addon")
    AT.RowToggle(pg, "Minimap button",
        function() return not DB().minimapHidden end,
        function(v)
            DB().minimapHidden = not v
            if mmBtn then mmBtn:SetShown(v and true or false) end
        end, nil,
        "Left-click opens this window, right-click turns the display on or off, drag moves it around the minimap.")
end

local function SelectTab(name)
    if not panel then return end
    ui.tab = name
    local h = panel._strip:Set(TABS, name, SelectTab, 12)
    for n, pg in pairs(pages) do
        pg:ClearAllPoints()
        pg:SetPoint("TOPLEFT", panel, "TOPLEFT", 10, -(38 + h + 6))
        pg:SetPoint("BOTTOMRIGHT", panel, "BOTTOMRIGHT", -10, 40)
        pg:SetShown(n == name)
    end
    AT.LayoutPage(pages[name])
end

local function BuildPanel()
    local win = AT.CreateWindow("ArcTrackPanel", {
        title = "|cff3fc9f2Arc|r|cffd5e2f2 Track|r",
        version = Version(),
        w = 480, h = 660, minW = 440, minH = 620,
    })
    panel = win

    local strip = AT.TabRow(win)
    strip:SetPoint("TOPLEFT", 10, -38)
    strip:SetPoint("TOPRIGHT", -10, -38)
    strip:SetHeight(24)
    strip:SetFrameLevel(win:GetFrameLevel() + 6)
    win._strip = strip

    pages.Display = AT.NewPage(win)
    BuildDisplayTab(pages.Display)
    pages.Switching = AT.NewPage(win)
    BuildSwitchTab(pages.Switching)

    AT.AddDiscordFooter(win, "ArcTrackPanel")

    -- CreateWindow owns OnShow/OnHide via SetScript: consumers HOOK
    win:HookScript("OnShow", function()
        SelectTab(ui.tab)
        NS.SetEditing(true)
    end)
    win:HookScript("OnHide", function()
        if capturing then StopCapture() end
        NS.SetEditing(false)
    end)
    return win
end

function NS.RefreshPanel()
    if panel and panel:IsShown() and pages[ui.tab] then AT.LayoutPage(pages[ui.tab]) end
end

function NS.TogglePanel()
    if not panel then BuildPanel() end
    panel:SetShown(not panel:IsShown())
end

-- ── minimap button ──────────────────────────────────────────────────────────
-- Standard Blizzard minimap-button art so it matches the other rim buttons.

local function BuildMinimapButton()
    local d = DB()
    if mmBtn or not Minimap then return end
    local btn = CreateFrame("Button", "ArcTrackMinimapButton", Minimap)
    mmBtn = btn
    btn:SetSize(31, 31)
    btn:SetFrameStrata("MEDIUM")
    btn:SetFrameLevel(8)
    btn:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    btn:RegisterForDrag("LeftButton")
    btn:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")

    local bg = btn:CreateTexture(nil, "BACKGROUND")
    bg:SetSize(20, 20)
    bg:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
    bg:SetPoint("TOPLEFT", 7, -5)
    -- the bare crosshair (Arc's call): the boxed mark fought the round
    -- ring, so the minimap gets the glyph alone, centered on the disc
    local icon = btn:CreateTexture(nil, "ARTWORK")
    icon:SetSize(17, 17)
    icon:SetTexture(NS.ICON_MINIMAP)
    icon:SetPoint("CENTER", bg, "CENTER")
    local overlay = btn:CreateTexture(nil, "OVERLAY")
    overlay:SetSize(53, 53)
    overlay:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
    overlay:SetPoint("TOPLEFT")

    local function Position()
        -- clear of ArcPetAttack (125), ArcNextSwing (170), ArcTalents (215)
        local angle = math.rad(DB().minimapAngle or 100)
        local r = (Minimap:GetWidth() / 2) + 5
        btn:ClearAllPoints()
        btn:SetPoint("CENTER", Minimap, "CENTER", r * math.cos(angle), r * math.sin(angle))
    end
    btn:SetScript("OnDragStart", function()
        btn:SetScript("OnUpdate", function()
            local mx, my = Minimap:GetCenter()
            local cx, cy = GetCursorPosition()
            local es = Minimap:GetEffectiveScale()
            DB().minimapAngle = math.deg(math.atan2(cy / es - my, cx / es - mx))
            Position()
        end)
    end)
    btn:SetScript("OnDragStop", function() btn:SetScript("OnUpdate", nil) end)

    btn:SetScript("OnClick", function(_, button)
        if button == "RightButton" then
            DB().show = not DB().show
            NS.RenderDisplay()
            NS.RefreshPanel()
        else
            NS.TogglePanel()
        end
    end)
    btn:SetScript("OnEnter", function()
        GameTooltip:SetOwner(btn, "ANCHOR_LEFT")
        GameTooltip:SetText("|cff3fc9f2Arc|r Track")
        local _, name = NS.ActiveTracking()
        GameTooltip:AddLine("Tracking: " .. (name and NS.Short(name) or "nothing"),
            COL.ink[1], COL.ink[2], COL.ink[3])
        local key = NS.BindingKey()
        GameTooltip:AddLine("Switch key: " .. (key and GetBindingText(key) or "not set"),
            COL.ink[1], COL.ink[2], COL.ink[3])
        local known, rank, max = NS.Talent()
        local tl
        if known and rank and rank >= 1 then
            tl = ("Improved Tracking: %d/%d"):format(rank, max)
        elseif known then
            tl = "Improved Tracking: learned"
        elseif NS.TalentGate() then
            tl = "Improved Tracking: not learned"
        else
            tl = "Improved Tracking: not learned - alerts off"
        end
        GameTooltip:AddLine(tl, COL.ink[1], COL.ink[2], COL.ink[3])
        GameTooltip:AddLine(" ")
        GameTooltip:AddLine("Left-click: options", COL.dim[1], COL.dim[2], COL.dim[3])
        GameTooltip:AddLine("Right-click: display on / off", COL.dim[1], COL.dim[2], COL.dim[3])
        GameTooltip:AddLine("Drag: move this button", COL.dim[1], COL.dim[2], COL.dim[3])
        GameTooltip:Show()
    end)
    btn:SetScript("OnLeave", function() GameTooltip:Hide() end)

    Position()
    btn:SetShown(not d.minimapHidden)
end

-- ── engine hook ─────────────────────────────────────────────────────────────

function NS.OnReady()
    if not NS.isHunter then return end
    -- the button first: nothing in the display build can keep it off the rim
    BuildMinimapButton()
    BuildDisplay()
    NS.RenderDisplay()
end
