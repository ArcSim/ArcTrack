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
-- the options panel can force a preview state (nil | "dungeon"); declared
-- HERE, beside editing, because RenderDisplay below must capture it
local previewMode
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
-- spec = { text, icon, font, color, border, check, checkColor, desat, iconAfter }
local function PlacePart(p, spec, x, cy, iconSize, flags)
    local d = DB()
    local useIcon = d.look ~= "text" and spec.icon ~= nil
    local useText = d.look ~= "icon" or not useIcon
    -- iconAfter: the words start at x and the icon follows them, pinned
    -- once the words are measured
    local after = useIcon and useText and spec.iconAfter
    p.box:ClearAllPoints()
    p.text:ClearAllPoints()
    p.tcheck:ClearAllPoints()
    local w = 0
    if useIcon then
        p.box:SetSize(iconSize, iconSize)
        if not after then p.box:SetPoint("LEFT", body, "TOPLEFT", x, -cy) end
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
    local tx = x + ((useIcon and not after) and (w + 6) or 0)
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
    local tw = (tx - x) + Measure(p.text, 60)
    if after then
        p.box:SetPoint("LEFT", body, "TOPLEFT", x + tw + 6, -cy)
        return tw + 6 + w
    end
    return tw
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
    if editing then
        -- the dungeon preview obeys its OWN switch, so turning the readout
        -- off previews exactly what a dungeon then shows: nothing
        if previewMode == "dungeon" then return d.dungeonReadout and true or false end
        return true
    end
    if not NS.TalentGate() then return false end   -- no Improved Tracking yet
    local t = v.target
    local attackable = t.exists and not t.dead and t.hostile ~= false
    if d.when == "combat" and not InCombatLockdown() then return false end
    if d.when ~= "always" and not attackable then return false end
    if state == "match" then return d.showRight and true or false end
    -- a secret instance can only ever be a readout, never an alert: it is
    -- its own opt-out rather than riding "wrong"
    if state == "unknown" then return d.dungeonReadout and true or false end
    if state == "wrong" then return true end
    -- nothing to act on (no target, no tracking for the type, not learned):
    -- the compare readout still names it, the alert only with "Always"
    return d.style == "compare" or d.when == "always"
end

-- your words for a readout line, trimmed ("" = no words)
local function Words(label)
    return (type(label) == "string") and (label:gsub("^%s+", ""):gsub("%s+$", "")) or ""
end

-- The dungeon readout's first line: your own words before the creature type
-- ("Target:" makes "Target: Undead"). The type is a secret string in there, so
-- the two are joined C-side (WrapString), never in Lua.
function NS.DungeonLine(typeName, label)
    label = Words(label)
    if label == "" then return typeName end
    local SU = C_StringUtil
    if SU and SU.WrapString then return SU.WrapString(typeName, label .. " ", nil) end
    if issecretvalue and issecretvalue(typeName) then return typeName end
    return label .. " " .. tostring(typeName)
end

-- ...and its tracking line: your words before the tracking you are on. That
-- name is the game's own plain one (never secret); name nil = nothing on.
function NS.TrackingLine(name, label)
    label = Words(label)
    if label == "" then return name or "No tracking" end
    return label .. " " .. (name or "none")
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
    -- the Dungeons sub-tab previews the secret-instance readout from anywhere,
    -- so its settings can be seen while they are being changed
    local dungeonPreview = editing and previewMode == "dungeon"
    if dungeonPreview then state = "unknown" end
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
    local forceStack = false
    local trackAbove = false   -- the dungeon readout's tracking line on top

    -- SECRET ENVIRONMENT (dungeons, raids): UnitCreatureType comes back as a
    -- secret value - displayable, never comparable - so the addon cannot tell
    -- which tracking that type needs, whether it is even learned, or offer a
    -- switch. Both styles collapse to the same honest two-line readout: the
    -- target's type, and the tracking you are actually on (under it unless
    -- the Dungeons tab puts it above). No
    -- question-mark icon, no key cap, no instruction we cannot stand behind.
    if state == "unknown" then
        local dc = d.dungeonColor or COL.dim
        -- only the ID can be the secret one, so the name may be missing; in
        -- the panel preview there is no target at all
        local typeName = t.name or (dungeonPreview and SAMPLE_NAME) or "Unknown"
        p1 = { font = fsz, text = NS.DungeonLine(typeName, d.dungeonLabel), color = dc }
        if d.dungeonTracking then
            p2 = { font = math.max(9, fsz - 2), color = dc }
            local name, icon
            if v.activeName then
                name, icon = NS.Short(v.activeName), v.activeTex
            elseif dungeonPreview then
                name, icon = SAMPLE_NAME, NS.SpellIcon(SAMPLE_SPELL)
            end
            p2.text = NS.TrackingLine(name, d.dungeonTrackLabel)
            if d.dungeonTrackIcon ~= "none" then p2.icon = icon end
            p2.iconAfter = (d.dungeonTrackIcon == "after")
            trackAbove = (d.dungeonTrackPlace == "above")
        end
        forceStack = true
    elseif d.style == "compare" then
        p1 = { font = fsz }
        if sample then
            p1.text, p1.icon = SAMPLE_NAME, NS.SpellIcon(SAMPLE_SPELL)
        elseif not t.exists then
            p1.text, p1.color = "No target", COL.dim
        elseif t.secret then
            -- only a DEAD secret target still reaches here: a live one is the
            -- "unknown" state handled above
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
    local stack = p2 and (forceStack or d.layout == "stack")
    -- a stacked second line asked to go on top takes the first row; the
    -- main line and everything after it start under it
    local above = stack and trackAbove
    local top, topW = 0, 0
    if above then
        local h2 = PartH(p2, smallIcon)
        topW = PlacePart(second, p2, pad, pad + h2 / 2, smallIcon, flags)
        top = h2 + 3
    end
    local line1 = PartH(p1, bigIcon)
    if p2 and not stack then line1 = math.max(line1, PartH(p2, smallIcon)) end
    local cy = pad + top + line1 / 2
    local x = pad + PlacePart(main, p1, pad, cy, bigIcon, flags)
    if showKey and d.keyHint then
        local kw = PlaceKey(x + 8, cy, math.max(9, fsz - 3))
        if kw > 0 then x = x + 8 + kw end
    else
        keyBox:Hide()
    end
    local w, y = math.max(x - pad, topW), pad + top + line1
    if p2 and not above then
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
    if not editing then previewMode = nil end
    NS.RenderDisplay()
end

-- the panel calls this as its tabs change: "dungeon" previews the
-- secret-instance readout, nil returns the display to what is really happening
function NS.SetPreview(mode)
    if previewMode == mode then return end
    previewMode = mode
    NS.RenderDisplay()
end

-- ── panel ───────────────────────────────────────────────────────────────────

local panel
local pages = {}
local TABS = { "Display", "Switching", "Wheel" }
local ui = { tab = "Display", dispTab = "General" }
local capturing, capFrame        -- capturing: the binding a key is being picked for
local keyNotes, macroNotes = {}, {}   -- per binding / per macro: its one-line note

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
local TRACK_ICON_ITEMS = {
    { value = "before", text = "Before the name" },
    { value = "after",  text = "After the name" },
    { value = "none",   text = "No icon" },
}
local TRACK_PLACE_ITEMS = {
    { value = "under", text = "Under the type" },
    { value = "above", text = "Above the type" },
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

-- ONE place decides whether the display previews the dungeon readout: the
-- Dungeons sub-tab of the Display tab, and nowhere else
local function SyncPreview()
    NS.SetPreview((ui.tab == "Display" and ui.dispTab == "Dungeons") and "dungeon" or nil)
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

local DISPLAY_TABS = { "General", "Dungeons", "Colors", "Size" }

local function BuildDisplayTab(pg)
    local function shown() return DB().show end
    local function relayout() AT.LayoutPage(pg) end
    -- one gate per sub-tab: the master switch AND the chosen strip
    local function on(name)
        return function() return DB().show and ui.dispTab == name end
    end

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

    -- the Display settings outgrew one page, so they sit on their own strip
    -- inside it (the theme's in-page tab row: _openFill = COL.panel)
    AT.Section(pg, nil)
    local tabRow = AT.AddRow(pg, 30, shown)
    tabRow._strip = AT.TabRow(tabRow)
    tabRow._strip._openFill = COL.panel
    tabRow._strip:SetPoint("TOPLEFT", 8, 0)
    tabRow._strip:SetPoint("BOTTOMRIGHT", -8, 2)
    tabRow._sync = function()
        local h = tabRow._strip:Set(DISPLAY_TABS, ui.dispTab, function(name)
            ui.dispTab = name
            SyncPreview()
            AT.LayoutPage(pg)
        end, 11)
        -- wrapped chips grow the row (never overlap the content below)
        local want = (h or 24) + 6
        if tabRow._h ~= want then tabRow._h = want tabRow:SetHeight(want) end
    end

    AT.Section(pg, nil)
    local general = on("General")
    g, s = Opt("style")
    AT.RowDropdown(pg, panel, "Style", g, s, function() return STYLE_ITEMS end, general, relayout)
    g, s = Opt("look")
    AT.RowDropdown(pg, panel, "Look", g, s, function() return LOOK_ITEMS end, general)
    g, s = Opt("layout")
    AT.RowDropdown(pg, panel, "Layout", g, s, function() return LAYOUT_ITEMS end,
        function() return general() and DB().style == "compare" end)
    g, s = Opt("showRight")
    AT.RowDropdown(pg, panel, "When tracking is right", g, s, function() return RIGHT_ITEMS end, general)
    g, s = Opt("when")
    AT.RowDropdown(pg, panel, "Show when", g, s, function() return WHEN_ITEMS end, general)
    g, s = Opt("background")
    AT.RowToggle(pg, "Background", g, s, general,
        "Off: only the icon and text, outlined so they read over the world.")

    local dungeons = on("Dungeons")
    AT.RowDesc(pg, "In dungeons and raids the game hides what a creature is, so Arc Track cannot tell which tracking you need - or switch for you. It can only report, so this mode has its own look.", 40, dungeons)
    g, s = Opt("dungeonReadout")
    AT.RowToggle(pg, "Readout in dungeons", g, s, dungeons,
        "Shows the target's creature type with the tracking you are on underneath it, so you can switch by hand. Off: nothing at all in there.")
    local function dungeonOn() return dungeons() and DB().dungeonReadout end
    g, s = Opt("dungeonLabel")
    AT.RowInput(pg, "Words before the type", g, s, dungeonOn,
        "Shown in front of the creature type on the first line: Target: makes it read Target: Undead. Empty shows the type alone.",
        "e.g. Target:", true)
    g, s = Opt("dungeonTracking")
    AT.RowToggle(pg, "Show my tracking", g, s, dungeonOn,
        "The tracking you are actually on, on its own line with the creature type. Off leaves just the type.")
    local function trackOn() return dungeonOn() and DB().dungeonTracking end
    g, s = Opt("dungeonTrackLabel")
    AT.RowInput(pg, "Words before the tracking", g, s, trackOn,
        "Shown in front of the tracking you are on: Current tracking: makes it read Current tracking: Beasts. Empty shows the name alone.",
        "e.g. Current tracking:", true)
    -- Look: Text only (General) already leaves every icon out
    g, s = Opt("dungeonTrackIcon")
    AT.RowDropdown(pg, panel, "Tracking icon", g, s, function() return TRACK_ICON_ITEMS end,
        function() return trackOn() and DB().look ~= "text" end)
    g, s = Opt("dungeonTrackPlace")
    AT.RowDropdown(pg, panel, "Tracking line", g, s, function() return TRACK_PLACE_ITEMS end, trackOn)
    g, s = Opt("dungeonColor")
    AT.RowColor(pg, "Readout color", g, s, dungeonOn)
    AT.RowDesc(pg, "No alert colors, no pulse and no switch key in here - none of it would be honest.", 30, dungeonOn)
    AT.RowDesc(pg, "The preview on screen is showing this mode right now, wherever you are standing.", 30, dungeons)

    local colors = on("Colors")
    g, s = Opt("colorMatch")
    AT.RowToggle(pg, "Color by match", g, s, colors,
        "Green with a check when your tracking covers the target, orange when you need to switch.")
    local function colored() return colors() and DB().colorMatch end
    g, s = Opt("matchColor")
    AT.RowColor(pg, "Right tracking", g, s, colored)
    g, s = Opt("wrongColor")
    AT.RowColor(pg, "Wrong tracking", g, s, colored)
    g, s = Opt("pulse")
    AT.RowToggle(pg, "Pulse when tracking is wrong", g, s, colors,
        "The display gently fades in and out until your tracking matches the target.")
    g, s = Opt("keyHint")
    AT.RowToggle(pg, "Show the switch key", g, s, colors,
        "Your switch key as a small key cap next to the alert.")

    local size = on("Size")
    AT.RowSlider(pg, "Size", function() return DB().scale end,
        function(v) DB().scale = v; ApplyScale(); NS.RenderDisplay() end,
        0.5, 2.0, 0.05, true, size)
    g, s = Opt("fontSize")
    AT.RowSlider(pg, "Text size", g, s, 9, 28, 1, false, size)
    AT.RowButton(pg, "Reset position", function()
        DB().pos = nil
        if disp then PlaceDisplay() end
        NS.RenderDisplay()
    end, size, 130)
    AT.RowDesc(pg, "While this window is open the display shows a preview in a cyan frame - drag it anywhere.",
        nil, size)
end

-- ── switch key capture ──────────────────────────────────────────────────────

local MODIFIERS = { LSHIFT = true, RSHIFT = true, LCTRL = true, RCTRL = true,
                    LALT = true, RALT = true, LMETA = true, RMETA = true }
local MOUSE_KEYS = { MiddleButton = "BUTTON3", Button4 = "BUTTON4", Button5 = "BUTTON5" }

local function Chord(key)
    return (IsAltKeyDown() and "ALT-" or "") .. (IsControlKeyDown() and "CTRL-" or "")
        .. (IsShiftKeyDown() and "SHIFT-" or "") .. key
end

-- what a displaced key does now, per binding
local KEY_NOW = {
    ARCTRACK_SWITCH = "it switches tracking now",
    ARCTRACK_WHEEL  = "it opens the tracking wheel now",
}

local function StopCapture()
    capturing = nil
    if capFrame then capFrame:Hide() end
    NS.RefreshPanel()
end

local function CommitKey(key)
    local bind = capturing
    local ok, reason, displaced = NS.SetSwitchKey(key, bind)
    if not ok then
        keyNotes[bind] = (reason == "combat") and "Keys can't change during combat." or nil
    elseif displaced then
        local name = _G["BINDING_NAME_" .. displaced] or displaced
        keyNotes[bind] = ("That key was on \"%s\" - %s."):format(name, KEY_NOW[bind])
    else
        keyNotes[bind] = nil
    end
    StopCapture()
end

local function StartCapture(bind)
    if InCombatLockdown() then
        keyNotes[bind] = "Keys can't change during combat."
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
    capturing = bind
    keyNotes[bind] = nil
    capFrame:Show()
    NS.RefreshPanel()
end

-- the key button for one binding (bind = NS.SWITCH_BIND | NS.WHEEL_BIND)
local function KeyRow(pg, bind, label, tip)
    local row = AT.AddRow(pg, LAY.rowH)
    local lbl = AT.RowLabel(row, label)
    local b = AT.MakeSmallButton(row, "", 150)
    b:SetPoint("LEFT", row._ctrlX, 0)
    local clr = AT.MakeSmallButton(row, "Clear", 60)
    clr:SetPoint("LEFT", b, "RIGHT", 6, 0)
    b:SetScript("OnClick", function()
        AT.CloseDropdown()
        if capturing == bind then StopCapture() else StartCapture(bind) end
    end)
    -- middle / side mouse buttons bind too, while capturing
    b:SetScript("OnMouseDown", function(_, button)
        if capturing == bind and MOUSE_KEYS[button] then CommitKey(Chord(MOUSE_KEYS[button])) end
    end)
    clr:SetScript("OnClick", function()
        local ok, reason = NS.SetSwitchKey(nil, bind)
        keyNotes[bind] = (not ok and reason == "combat") and "Keys can't change during combat." or nil
        NS.RefreshPanel()
    end)
    AT.Tooltip(b, label, tip)
    row._colLabel, row._colCtrl = lbl, b
    row._sync = function()
        local key = NS.BindingKey(bind)
        if capturing == bind then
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

-- the words on each macro's button
local MACRO_TIPS = {
    switch = { "Arc Track macro",
        "Drag this onto an action bar. Pressing it switches tracking to your target." },
    wheel  = { "Arc Track wheel macro",
        "Drag this onto an action bar. Press it to open the wheel, then click a tracking or press it again." },
}

-- which: "switch" | "wheel" (NS.MACROS)
local function MacroRow(pg, which)
    local m, tips = NS.MACROS[which], MACRO_TIPS[which]
    local row = AT.AddRow(pg, 46)
    local b = CreateFrame("Button", nil, row, "BackdropTemplate")
    b:SetSize(36, 36)
    b:SetPoint("LEFT", 10, 0)
    AT.Skin(b, COL.well, COL.line2)
    local ic = b:CreateTexture(nil, "ARTWORK")
    ic:SetPoint("TOPLEFT", 2, -2)
    ic:SetPoint("BOTTOMRIGHT", -2, 2)
    ic:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    ic:SetTexture(NS.SpellIcon(m.spell))
    local function grab()
        local ok, reason = NS.PickupMacro(which)
        if ok then
            macroNotes[which] = nil
        else
            macroNotes[which] = (reason == "combat") and "Macros can't be made during combat."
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
        GameTooltip:AddLine(tips[1], 1, 1, 1)
        GameTooltip:AddLine(tips[2], COL.dim[1], COL.dim[2], COL.dim[3], true)
        GameTooltip:AddLine("Creates a macro named " .. m.name .. " if you do not have one.",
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
    l2:SetText("or write your own: " .. m.body)
    return row
end

local mmBtn

-- "Between fights": leave the tracking alone, or one of your gathering ones
local function GatherItems()
    local out = { { value = false, text = "Leave my tracking" } }
    for _, g in ipairs(NS.GatherTrackings()) do
        out[#out + 1] = { value = g.key, text = g.name }
    end
    return out
end

local function BuildSwitchTab(pg)
    AT.Section(pg, "Switch key")
    KeyRow(pg, NS.SWITCH_BIND, "Switch key",
        "Click, then press the key (or middle / side mouse button) you want. Esc cancels.")
    NoteRow(pg, function() return keyNotes[NS.SWITCH_BIND] end)
    AT.RowDesc(pg, "With a target selected, the key switches your tracking to match it - in combat too. It is also listed under Key Bindings > AddOns > Arc Track.")

    AT.Section(pg, "Macro")
    MacroRow(pg, "switch")
    NoteRow(pg, function() return macroNotes.switch end)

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
    AT.RowDropdown(pg, panel, "Between fights", function() return DB().gatherTrack end,
        function(v) NS.SetGatherTrack(v) end, GatherItems)
    AT.RowDesc(pg, "With no enemy targeted out of combat, Arc Track switches to this. Not in dungeons or raids.")
    AT.RowButton(pg, "Switch now", function() NS.Switch("panel") end, nil, 120)

    AT.Section(pg, "Addon")
    AT.RowToggle(pg, "Minimap button",
        function() return not DB().minimapHidden end,
        function(v)
            DB().minimapHidden = not v
            if mmBtn then mmBtn:SetShown(v and true or false) end
        end, nil,
        "Left-click opens this window, right-click turns the display on or off, drag moves it around the minimap.")
    -- the window already fills the same share of any screen; this nudges it
    -- from there (a 0..1 value shown as a percent)
    AT.RowSlider(pg, "Panel size", function() return AT.uiScale or 1 end,
        function(v)
            AT.SetUIScale(v)
            DB().panelScale = AT.uiScale
        end, 0.7, 2.0, 0.05, true)
end

local SPOT_ROWS = 12      -- the eight hunter trackings and room for four more
local wheelEditor         -- the Wheel tab's editor (NS.NewWheelEditor)

-- how many spots the wheel has: 3 to 10 (NS.WHEEL_MIN .. NS.WHEEL_MAX)
local function SpotCountItems()
    local out = {}
    for n = NS.WHEEL_MIN or 3, NS.WHEEL_MAX or 10 do out[#out + 1] = { value = n, text = tostring(n) } end
    return out
end

-- The Wheel tab's spots: every tracking in a list on the left, the wheel on
-- the right. Drag one from the list (or off the wheel) onto a spot; the
-- wheel side is NS.NewWheelEditor.
local function SpotEditorRow(pg, changed)
    local LIST_X, LIST_W, ITEM_H, GAP = 10, 150, 26, 20
    local row = AT.AddRow(pg, 8 * ITEM_H)
    local ed = NS.NewWheelEditor(row)
    ed.onChange = changed
    wheelEditor = ed
    local items = {}
    for i = 1, SPOT_ROWS do
        local b = CreateFrame("Button", nil, row)
        b:SetSize(LIST_W, ITEM_H - 2)
        b:SetPoint("TOPLEFT", LIST_X, -(i - 1) * ITEM_H)
        b.icon = b:CreateTexture(nil, "ARTWORK")
        b.icon:SetSize(20, 20)
        b.icon:SetPoint("LEFT", 0, 0)
        b.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
        b.name = b:CreateFontString(nil, "OVERLAY")
        b.name:SetFont(STANDARD_TEXT_FONT, 12, "")
        b.name:SetPoint("LEFT", b.icon, "RIGHT", 6, 0)
        b.name:SetJustifyH("LEFT")
        -- on the wheel: the display's check
        b.on = b:CreateTexture(nil, "OVERLAY")
        b.on:SetAtlas("checkmark-minimal")
        b.on:SetDesaturated(true)
        b.on:SetVertexColor(COL.arc[1], COL.arc[2], COL.arc[3], 1)
        b.on:SetSize(14, 14)
        b.on:SetPoint("RIGHT", -2, 0)
        b:RegisterForDrag("LeftButton")
        b:SetScript("OnDragStart", function() if b.t then ed:BeginDrag(b.t, nil) end end)
        b:SetScript("OnDragStop", function() ed:EndDrag() end)
        b:SetScript("OnEnter", function(self)
            local t = self.t
            if not t then return end
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:AddLine(NS.Short(t.name), 1, 1, 1)
            GameTooltip:AddLine("Drag it onto a spot on the wheel.", COL.dim[1], COL.dim[2], COL.dim[3], true)
            if not t.learned then
                GameTooltip:AddLine("Not learned yet: it shows on the wheel once you learn it.",
                    COL.faint[1], COL.faint[2], COL.faint[3], true)
            end
            GameTooltip:Show()
        end)
        b:SetScript("OnLeave", function() GameTooltip:Hide() end)
        items[i] = b
    end
    row._sync = function()
        local list = NS.WheelTrackings()
        for i, b in ipairs(items) do
            local t = list[i]
            b.t = t
            if t then
                b.icon:SetTexture(t.icon)
                b.icon:SetDesaturated(not t.learned)
                b.name:SetText(NS.Short(t.name))
                local c = t.learned and COL.ink or COL.faint
                b.name:SetTextColor(c[1], c[2], c[3])
                b.on:SetShown(NS.WheelSpot(t.key) ~= nil)
                b:Show()
            else
                b:Hide()
            end
        end
        -- the wheel takes the rest of the row, square
        local w = pg:GetWidth() or 0
        local left = LIST_X + LIST_W + GAP
        local fit = math.floor(math.max(160, math.min(300, w - left - 40)))
        ed:Draw(fit)
        ed.host:ClearAllPoints()
        -- an offset is in the scaled frame's own units
        ed.host:SetPoint("TOPLEFT", row, "TOPLEFT", left / ed.host:GetScale(), 0)
        local h = math.max(#list * ITEM_H, fit) + 6
        if row._h ~= h then
            row._h = h
            row:SetHeight(h)
        end
    end
    return row
end

local function BuildWheelTab(pg)
    -- every change here re-lays the tab: the list, the wheel, the buttons
    local function changed() AT.LayoutPage(pg) end

    AT.Section(pg, "Wheel key")
    KeyRow(pg, NS.WHEEL_BIND, "Wheel key",
        "Click, then press the key (or middle / side mouse button) you want. Hold it, point at a tracking, let go. A quick tap leaves the wheel up: click one or tap again.")
    NoteRow(pg, function() return keyNotes[NS.WHEEL_BIND] end)
    AT.RowDesc(pg, "Pick any tracking by hand, in dungeons too. Esc or a right-click closes it.")

    AT.Section(pg, "Macro")
    MacroRow(pg, "wheel")
    NoteRow(pg, function() return macroNotes.wheel end)

    AT.Section(pg, "Spots")
    AT.RowDropdown(pg, panel, "Spots on the wheel",
        function() return NS.WheelSpotCount() end,
        function(v) NS.SetWheelSpotCount(v) end,
        SpotCountItems, nil, changed)
    SpotEditorRow(pg, changed)
    AT.RowDesc(pg, "Drag a tracking onto a spot. Drag it off the wheel, or onto the X, to take it off.")
    AT.RowActions(pg, {
        { label = "Add all", w = 90,
          onClick = function() NS.WheelAddAll() changed() end },
        { label = "Clear not learned", w = 140,
          onClick = function() NS.WheelClearUnlearned() changed() end },
        { label = "Reset", w = 80, quiet = true,
          onClick = function() NS.ResetWheelSpots() changed() end },
    }, "left")
    AT.RowToggle(pg, "Show tracking not learned yet", function() return DB().wheelUnlearned end,
        function(v) DB().wheelUnlearned = v and true or false end, nil,
        "The wheel you pick from also shows what you have not learned yet, dimmed, where it will go.")

    AT.Section(pg, "Look")
    AT.RowSlider(pg, "Wheel size", function() return DB().wheelScale end,
        function(v) DB().wheelScale = v end, 0.6, 1.6, 0.05, true)
    AT.RowToggle(pg, "Show names", function() return DB().wheelNames ~= false end,
        function(v) DB().wheelNames = v and true or false end, nil,
        "Each tracking's name beside its icon on the wheel.")
    AT.RowButton(pg, "Open the wheel", function() NS.OpenWheel() end, nil, 130)
end

local function SelectTab(name)
    if not panel then return end
    -- a key being picked on one tab never lands on another tab's binding
    if capturing and name ~= ui.tab then StopCapture() end
    ui.tab = name
    local h = panel._strip:Set(TABS, name, SelectTab, 12)
    for n, pg in pairs(pages) do
        pg:ClearAllPoints()
        pg:SetPoint("TOPLEFT", panel, "TOPLEFT", 10, -(38 + h + 6))
        pg:SetPoint("BOTTOMRIGHT", panel, "BOTTOMRIGHT", -10, 40)
        pg:SetShown(n == name)
    end
    SyncPreview()
    AT.LayoutPage(pages[name])
end

local function BuildPanel()
    local win = AT.CreateWindow("ArcTrackPanel", {
        title = "|cff3fc9f2Arc|r|cffd5e2f2 Track|r",
        version = Version(),
        -- wide enough for the Wheel tab's list and wheel side by side
        w = 540, h = 660, minW = 440, minH = 620,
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
    pages.Wheel = AT.NewPage(win)
    BuildWheelTab(pages.Wheel)
    -- a page taller than the window scrolls with the mouse wheel
    for _, pg in pairs(pages) do AT.MakeScrollable(pg) end

    AT.AddDiscordFooter(win, "ArcTrackDiscordCopy")

    -- CreateWindow owns OnShow/OnHide via SetScript: consumers HOOK
    win:HookScript("OnShow", function()
        SelectTab(ui.tab)
        NS.SetEditing(true)
    end)
    win:HookScript("OnHide", function()
        if capturing then StopCapture() end
        NS.SetEditing(false)
        -- a drag cut short by the window closing drops nothing
        if wheelEditor then wheelEditor:CancelDrag() end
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
    -- the saved panel size, before any window is built (every class sees one)
    if DB().panelScale then AT.SetUIScale(DB().panelScale) end
    if not NS.isHunter then return end
    -- the button first: nothing in the display build can keep it off the rim
    BuildMinimapButton()
    BuildDisplay()
    NS.RenderDisplay()
end
