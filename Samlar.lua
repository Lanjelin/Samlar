local ADDON = ...

---------------------------------------------------------------------------
-- State / defaults
---------------------------------------------------------------------------
local db, S, ch           -- saved variables, settings sub-table, this character's data
local last = {}           -- last seen counts (memory only)
local rows = {}
local running = false
local tickAcc = 0

local ROW_H, HEADER_H, COLH, FOOT_H, PAD = 20, 24, 12, 30, 8
local function TopOff() return HEADER_H + (S and S.hideText and 0 or COLH) end -- space above the first row
local COMPACT_H = 28
local MAX_ITEMS = 100

local COLS = {
    { "have",   38, "Have"   },   -- widens automatically when a goal is shown
    { "gain",   38, "Farmed" },
    { "rate",   40, "/hr"    },
    { "ah",     66, "AH"     },
    { "vendor", 66, "Vendor" },
}
local WIDTH = { simple = 250, advanced = 400 }   -- default widths; resizable with the corner grip
local ACTIVE = { simple = 3, advanced = 5 }
local NEXT_VIEW = { simple = "advanced", advanced = "compact", compact = "simple" }

-- Everything below is stored per character (db.chars[name-realm]).
local CHAR_DEFAULTS = {
    items = {},        -- ordered list of itemIDs
    goals = {},        -- [itemID] = number
    gained = {},       -- [itemID] = farmed this session
    ignored = {},      -- [itemID] = true: removed by user, skip in auto-track
    elapsed = 0,       -- session seconds
    bags = {},         -- [itemID] = count carried in bags (snapshot of every item)
    bank = {},         -- [itemID] = count in the bank, as of the last bank visit
}

local defaults = {
    chars = {},        -- [name-realm] = per-character data, see CHAR_DEFAULTS
    presets = {},      -- [name] = { items = {...}, goals = {...} }
    widths = {},       -- [view] = user-chosen window width
    shown = true,
    point = { "CENTER", "UIParent", "CENTER", 300, 0 },
    s = {
        view = "simple",        -- simple | advanced | compact
        style = "classic",      -- classic | flat | minimal
        alpha = 0.75,
        priceSource = "auto",   -- auto | auctionator | tsm | none
        sort = "none",          -- none | name | vendor | ah | farmed
        autoStart = true,
        hideText = false,       -- hide the title and the column headings
        timerEnabled = true,    -- false: no timer, no timer buttons, no per-hour numbers
        includeBank = false,
        countAlts = false,      -- show what your other characters carry: Have 25 (12)
        locked = false,
        scale = 1.0,
        showMinimap = true,
        minimapAngle = 215,
        autoTrack = false,      -- track newly looted items automatically
        autoFilter = "trade",   -- trade | any
        autoMinValue = 0,       -- copper; min per-item value (best of AH/vendor) to auto-track
    },
}

local function MergeDefaults(dst, src)
    for k, v in pairs(src) do
        if type(v) == "table" then
            if type(dst[k]) ~= "table" then dst[k] = {} end
            MergeDefaults(dst[k], v)
        elseif dst[k] == nil then
            dst[k] = v
        end
    end
end

---------------------------------------------------------------------------
-- Cross-version API shims (Retail + Classic flavours)
---------------------------------------------------------------------------
local CI = C_Item or {}

local function ItemInstant(x)
    if CI.GetItemInfoInstant then return CI.GetItemInfoInstant(x) end
    return GetItemInfoInstant(x)
end
local function ItemCount(id, bank)
    if CI.GetItemCount then return CI.GetItemCount(id, bank, false, bank, bank) or 0 end
    return GetItemCount(id, bank) or 0
end
local function ItemName(id)
    if CI.GetItemNameByID then return CI.GetItemNameByID(id) end
    return (GetItemInfo(id))
end
local function ItemQuality(id)
    if CI.GetItemQualityByID then return CI.GetItemQualityByID(id) end
    return select(3, GetItemInfo(id))
end
local function ItemIcon(id)
    if CI.GetItemIconByID then return CI.GetItemIconByID(id) end
    return select(5, ItemInstant(id))
end
local function VendorPrice(id)
    local f = CI.GetItemInfo or GetItemInfo
    return select(11, f(id))
end

---------------------------------------------------------------------------
-- Prices (Auctionator / TSM)
---------------------------------------------------------------------------
local function HasAuctionator()
    return Auctionator and Auctionator.API and Auctionator.API.v1
        and Auctionator.API.v1.GetAuctionPriceByItemID
end
local function HasTSM()
    return TSM_API and TSM_API.GetCustomPriceValue
end

local function AHPrice(id)
    local src = S.priceSource
    if src == "none" then return nil end
    if (src == "auto" or src == "auctionator") and HasAuctionator() then
        local ok, p = pcall(Auctionator.API.v1.GetAuctionPriceByItemID, "Samlar", id)
        if ok and p and p > 0 then return p end
    end
    if (src == "auto" or src == "tsm") and HasTSM() then
        local ok, p = pcall(TSM_API.GetCustomPriceValue, "DBMarket", "i:" .. id)
        if ok and p and p > 0 then return p end
    end
end

local function ProviderText()
    local t = {}
    if HasAuctionator() then t[#t + 1] = "Auctionator" end
    if HasTSM() then t[#t + 1] = "TSM" end
    return #t > 0 and table.concat(t, ", ") or "none found"
end

---------------------------------------------------------------------------
-- Formatting / helpers
---------------------------------------------------------------------------
local function Print(msg) print("|cff33ff99Samlar|r: " .. msg) end

local function Short(n)
    n = math.floor(n + 0.5)
    if n >= 1000000 then return ("%.1fm"):format(n / 1000000) end
    if n >= 10000 then return ("%.1fk"):format(n / 1000) end
    return tostring(n)
end

local function Money(c)
    if not c or c <= 0 then return "|cff888888-|r" end
    c = math.floor(c)
    local g, s, cc = math.floor(c / 10000), math.floor(c / 100) % 100, c % 100
    if g >= 1000 then return Short(g) .. "|cffffd700g|r" end
    if g > 0 then return ("%d|cffffd700g|r %d|cffc7c7cfs|r"):format(g, s) end
    if s > 0 then return ("%d|cffc7c7cfs|r"):format(s) end
    return ("%d|cffeda55fc|r"):format(cc)
end

local function Clock(sec)
    sec = math.floor(sec)
    return ("%d:%02d:%02d"):format(math.floor(sec / 3600), math.floor(sec / 60) % 60, sec % 60)
end

-- "1g 50s 20c" -> copper. A bare number is read as gold. Returns nil if invalid.
local function ParseMoney(str)
    str = (str or ""):lower():gsub("%s+", "")
    if str == "" then return 0 end
    if str:match("^%d+$") then return tonumber(str) * 10000 end
    local mult = { g = 10000, s = 100, c = 1 }
    local total, used = 0, 0
    for n, u in str:gmatch("(%d+)([gsc])") do
        total = total + tonumber(n) * mult[u]
        used = used + #n + 1
    end
    if used ~= #str then return nil end
    return total
end

local function PlainMoney(c)
    local g, s, cc = math.floor(c / 10000), math.floor(c / 100) % 100, c % 100
    local t = {}
    if g > 0 then t[#t + 1] = g .. "g" end
    if s > 0 then t[#t + 1] = s .. "s" end
    if cc > 0 or #t == 0 then t[#t + 1] = cc .. "c" end
    return table.concat(t, " ")
end

local function CountOf(id) return ItemCount(id, S.includeBank) end

---------------------------------------------------------------------------
-- Inventory snapshots: every character saves what it carries, so any other
-- character can show it. The scan covers all items, tracked or not.
---------------------------------------------------------------------------
local CC = C_Container
local function NumSlots(bag)
    local f = (CC and CC.GetContainerNumSlots) or GetContainerNumSlots
    return f and f(bag) or 0
end
local function SlotItem(bag, slot)
    if CC and CC.GetContainerItemInfo then
        local info = CC.GetContainerItemInfo(bag, slot)
        if info then return info.itemID, info.stackCount end
    elseif GetContainerItemInfo then
        local _, count, _, _, _, _, _, _, _, id = GetContainerItemInfo(bag, slot)
        return id, count
    end
end
local function BagIDs()
    local ids, n = {}, NUM_TOTAL_EQUIPPED_BAG_SLOTS or NUM_BAG_SLOTS or 4
    for b = 0, n do ids[#ids + 1] = b end
    return ids
end
local function BankIDs()
    local ids, n = { BANK_CONTAINER or -1 }, NUM_TOTAL_EQUIPPED_BAG_SLOTS or NUM_BAG_SLOTS or 4
    for b = n + 1, n + (NUM_BANKBAGSLOTS or 7) do ids[#ids + 1] = b end
    if REAGENTBANK_CONTAINER then ids[#ids + 1] = REAGENTBANK_CONTAINER end
    return ids
end
local function CountBags(ids)
    local t = {}
    for _, bag in ipairs(ids) do
        for slot = 1, NumSlots(bag) do
            local id, n = SlotItem(bag, slot)
            if id then t[id] = (t[id] or 0) + (n or 1) end
        end
    end
    return t
end

local bankOpen = false
local function ScanInventory()
    if not ch then return end
    ch.bags = CountBags(BagIDs())
    -- the bank can only be read while it is open; otherwise keep the last snapshot
    if bankOpen and NumSlots(BANK_CONTAINER or -1) > 0 then ch.bank = CountBags(BankIDs()) end
end

-- What the other characters hold of an item, and who holds it.
local function AltCounts(id)
    local total, list = 0, {}
    for _, c in pairs(db.chars) do
        if c ~= ch then
            local n = (c.bags and c.bags[id] or 0) + (S.includeBank and c.bank and c.bank[id] or 0)
            if n > 0 then
                total = total + n
                local name = c.name or "?"
                if c.realm and ch and c.realm ~= ch.realm then name = name .. "-" .. c.realm end
                list[#list + 1] = { name = name, class = c.class, n = n }
            end
        end
    end
    table.sort(list, function(a, b) if a.n ~= b.n then return a.n > b.n end return a.name < b.name end)
    return total, list
end

local function AddCharLine(name, class, n)
    local col = RAID_CLASS_COLORS and class and RAID_CLASS_COLORS[class]
    GameTooltip:AddDoubleLine(name, tostring(n), col and col.r or 1, col and col.g or 1, col and col.b or 1, 1, 1, 1)
end

-- Per-character breakdown, shown when hovering the count. Returns false if there is nothing to show.
local function ShowAltTip(row, owner)
    if not S.countAlts then return false end
    local total, list = AltCounts(row.itemID)
    if total == 0 then return false end
    GameTooltip:SetOwner(owner, "ANCHOR_LEFT")
    GameTooltip:SetText(ItemName(row.itemID) or "Characters")
    AddCharLine((ch.name or "This character") .. " (this)", ch.class, CountOf(row.itemID))
    for _, a in ipairs(list) do AddCharLine(a.name, a.class, a.n) end
    GameTooltip:AddDoubleLine("Total", tostring(CountOf(row.itemID) + total), 1, 0.82, 0, 1, 0.82, 0)
    GameTooltip:Show()
    return true
end

local function ColoredName(id)
    local name = ItemName(id)
    if not name then return "Item " .. id end
    local q = ItemQuality(id)
    local c = q and ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[q]
    if c and c.hex then return c.hex .. name .. "|r" end
    if c and c.color then return c.color:WrapTextInColorCode(name) end
    return name
end

local function IndexOf(id)
    for i, v in ipairs(ch.items) do if v == id then return i end end
end

local function ResolveItem(text)
    if not text or text == "" then return end
    local link = text:match("|Hitem:.-|h.-|h")
    return (ItemInstant(link or tonumber(text) or text))
end

---------------------------------------------------------------------------
-- Main window
---------------------------------------------------------------------------
local BT = BackdropTemplateMixin and "BackdropTemplate" or nil
local frame = CreateFrame("Frame", "SamlarFrame", UIParent, BT)
frame:SetSize(WIDTH.simple, 80)
frame:SetClampedToScreen(true)
frame:SetMovable(true)
frame:EnableMouse(true)
frame:RegisterForDrag("LeftButton")

local function SavePosition()
    local p, _, rp, x, y = frame:GetPoint()
    db.point = { p, "UIParent", rp, x, y }
end
local function BeginMove() if not S.locked then frame:StartMoving() end end
local function EndMove() frame:StopMovingOrSizing(); SavePosition() end
frame:SetScript("OnDragStart", BeginMove)
frame:SetScript("OnDragStop", EndMove)

local title = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
title:SetPoint("TOPLEFT", PAD, -7)
title:SetText("Samlar")

local timeText = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")

-- timer is also a button: click = start/pause, shift-click = reset (works in compact mode too)
local AddFromCursor, JustDropped, lastDrop -- defined with the drop slot further down
local timerBtn = CreateFrame("Button", nil, frame)
timerBtn:SetPoint("TOPLEFT", timeText, "TOPLEFT", -3, 3)
timerBtn:SetPoint("BOTTOMRIGHT", timeText, "BOTTOMRIGHT", 3, -3)
timerBtn:RegisterForDrag("LeftButton")
timerBtn:SetScript("OnDragStart", BeginMove)
timerBtn:SetScript("OnDragStop", EndMove)
timerBtn:SetScript("OnReceiveDrag", function() AddFromCursor() end)
timerBtn:SetScript("OnClick", function()
    if GetCursorInfo() == "item" then AddFromCursor() return end
    if JustDropped() then return end
    if IsShiftKeyDown() then Samlar_ResetSession()
    elseif running then Samlar_PauseTimer()
    else Samlar_StartTimer() end
end)
timerBtn:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_TOP")
    GameTooltip:SetText(running and "Timer running" or "Timer paused")
    GameTooltip:AddLine("Click: start / pause", 1, 1, 1)
    GameTooltip:AddLine("Shift-click: reset session", 1, 1, 1)
    GameTooltip:Show()
end)
timerBtn:SetScript("OnLeave", function() GameTooltip:Hide() end)

-- Header icons are drawn from plain colour textures, 11x11 pixels, so they look the same on every client
-- (the stock images differ or are missing, e.g. the TimeManager play/pause).
local ICON_ROWS = {
    play = {
        "..#........",
        "..##.......",
        "..###......",
        "..#####....",
        "..######...",
        "..########.",
        "..######...",
        "..#####....",
        "..###......",
        "..##.......",
        "..#........",
    },
    pause = {
        "..###.###..",
        "..###.###..",
        "..###.###..",
        "..###.###..",
        "..###.###..",
        "..###.###..",
        "..###.###..",
        "..###.###..",
        "..###.###..",
        "..###.###..",
        "..###.###..",
    },
    plus = {
        "...........",
        "....###....",
        "....###....",
        "....###....",
        ".#########.",
        ".#########.",
        ".#########.",
        "....###....",
        "....###....",
        "....###....",
        "...........",
    },
    minus = {
        "...........",
        "...........",
        "...........",
        "...........",
        ".#########.",
        ".#########.",
        ".#########.",
        "...........",
        "...........",
        "...........",
        "...........",
    },
    close = {
        "##.......##",
        "###.....###",
        ".###...###.",
        "..###.###..",
        "...#####...",
        "....###....",
        "...#####...",
        "..###.###..",
        ".###...###.",
        "###.....###",
        "##.......##",
    },
    trash = {
        "....###....",
        "....#.#....",
        ".#########.",
        ".#########.",
        "..#######..",
        "..#.#.#.#..",
        "..#.#.#.#..",
        "..#.#.#.#..",
        "..#.#.#.#..",
        "..#.#.#.#..",
        "..#######..",
    },
    gear = {
        "....###....",
        ".#..###..#.",
        "..#######..",
        "..##...##..",
        "###.....###",
        "###.....###",
        "###.....###",
        "..##...##..",
        "..#######..",
        ".#..###..#.",
        "....###....",
    },
    reset = {
        "...........",
        "...####.###",
        "..##....##.",
        ".##......#.",
        ".#.......#.",
        ".#.......#.",
        ".#.......#.",
        ".##.....##.",
        "..##...##..",
        "...#####...",
        "...........",
    },
}

local function DrawIcon(btn, name)
    local list = {}
    local rows = ICON_ROWS[name]
    for y, row in ipairs(rows) do
        local x = 1
        while x <= #row do
            if row:sub(x, x) == "#" then
                local e = x
                while e < #row and row:sub(e + 1, e + 1) == "#" do e = e + 1 end
                local t = btn:CreateTexture(nil, "ARTWORK")
                t:SetColorTexture(1, 0.82, 0, 1)
                t:SetSize(e - x + 1, 1)
                t:SetPoint("TOPLEFT", btn, "TOPLEFT", 2 + (x - 1), -(2 + (y - 1)))
                list[#list + 1] = t
                x = e + 1
            else
                x = x + 1
            end
        end
    end
    btn.icons = btn.icons or {}
    btn.icons[name] = list
    return list
end

local function ShowIcon(btn, name)
    for n, list in pairs(btn.icons) do
        for _, t in ipairs(list) do t:SetShown(n == name) end
    end
end

local function IconButton(tex, tip, onclick)
    local b = CreateFrame("Button", nil, frame)
    b:SetSize(15, 15)
    if tex then b:SetNormalTexture(tex) end -- drawn icons (play/pause) pass nil
    b:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
    b:SetScript("OnClick", onclick)
    b:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        GameTooltip:SetText(type(tip) == "function" and tip() or tip)
        GameTooltip:Show()
    end)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)
    return b
end

local close = IconButton(nil, "Close", function() db.shown = false; frame:Hide() end)
close:SetPoint("TOPRIGHT", -5, -5)
DrawIcon(close, "close")

local gearBtn, viewBtn, resetBtn, playBtn, trashBtn
local function ApplyAll() end -- forward declaration, assigned below

gearBtn = IconButton(nil, "Settings", function() Samlar_ToggleSettings() end)
DrawIcon(gearBtn, "gear")

viewBtn = IconButton(nil, function()
    return "Switch to " .. NEXT_VIEW[S.view] .. " view"
end, function()
    S.view = NEXT_VIEW[S.view]
    ApplyAll()
end)
DrawIcon(viewBtn, "plus")
DrawIcon(viewBtn, "minus")
function viewBtn:SetMode(advanced) ShowIcon(self, advanced and "minus" or "plus") end
viewBtn:SetMode(false)

resetBtn = IconButton(nil, "Reset timer and farmed counts", function()
    Samlar_ResetSession()
end)
DrawIcon(resetBtn, "reset")

playBtn = IconButton(nil, function()
    return running and "Pause timer" or "Start timer"
end, function()
    if running then Samlar_PauseTimer() else Samlar_StartTimer() end
end)

DrawIcon(playBtn, "play")
DrawIcon(playBtn, "pause")
function playBtn:SetRunning(on) ShowIcon(self, on and "pause" or "play") end
playBtn:SetRunning(false)

trashBtn = IconButton(nil, "Clear all tracked items", function()
    if #ch.items == 0 then return end
    StaticPopup_Show("SAMLAR_CLEAR", #ch.items)
end)
DrawIcon(trashBtn, "trash")

-- column header row
local colHdr = CreateFrame("Frame", nil, frame)
colHdr:SetHeight(COLH)
colHdr:SetPoint("TOPLEFT", PAD, -HEADER_H)
colHdr:SetPoint("TOPRIGHT", -PAD, -HEADER_H)
colHdr.c = {}
for _, col in ipairs(COLS) do
    local fs = colHdr:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    fs:SetJustifyH("RIGHT")
    fs:SetText(col[3])
    colHdr.c[col[1]] = fs
end

-- drop slot
local drop = CreateFrame("Button", nil, frame, BT)
drop:SetHeight(ROW_H)
drop:SetBackdrop({
    edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", edgeSize = 10,
    insets = { left = 2, right = 2, top = 2, bottom = 2 },
})
drop:SetBackdropBorderColor(0.5, 0.5, 0.5, 0.5)
drop.text = drop:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
drop.text:SetPoint("CENTER")
drop.text:SetText("+ drop item to track")

lastDrop = 0
function AddFromCursor()
    local kind, id = GetCursorInfo()
    if kind == "item" then
        lastDrop = GetTime()
        ClearCursor()
        Samlar_Add(id)
    end
end
function JustDropped() return GetTime() - lastDrop < 0.3 end
drop:RegisterForDrag("LeftButton")
drop:SetScript("OnReceiveDrag", AddFromCursor)
drop:SetScript("OnClick", AddFromCursor)
drop:SetScript("OnEnter", function(self) self:SetBackdropBorderColor(1, 0.82, 0, 1) end)
drop:SetScript("OnLeave", function(self) self:SetBackdropBorderColor(0.5, 0.5, 0.5, 0.5) end)
frame:SetScript("OnReceiveDrag", AddFromCursor)

-- soft gold wash over the whole window while an item is on the cursor: the whole window accepts drops
-- It is a click-through-free button over everything, shown only while an item is held, so a drop
-- anywhere on the window lands here and no row, icon or button can swallow it.
local dropHL = CreateFrame("Button", nil, frame)
dropHL:SetAllPoints(frame)
dropHL:SetFrameLevel(frame:GetFrameLevel() + 100)
dropHL:RegisterForClicks("LeftButtonUp", "RightButtonUp")
dropHL.tint = dropHL:CreateTexture(nil, "BACKGROUND")
dropHL.tint:SetAllPoints()
dropHL.tint:SetColorTexture(1, 0.82, 0, 0.14)
dropHL.label = dropHL:CreateFontString(nil, "OVERLAY", "GameFontNormal")
dropHL.label:SetPoint("CENTER")
dropHL.label:SetText("Drop to track")
dropHL:SetScript("OnReceiveDrag", function(self) AddFromCursor(); self:Hide() end)
dropHL:SetScript("OnClick", function(self) AddFromCursor(); self:Hide() end)
dropHL:Hide()

-- footer (advanced view)
local foot1 = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
foot1:SetPoint("BOTTOMLEFT", PAD, PAD + 13)
local foot2 = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
foot2:SetPoint("BOTTOMLEFT", PAD, PAD)

-- resize grip (bottom-right corner): drag to change the width, double-click to reset.
-- Height always follows the number of rows; extra width goes to the name column.
local function ColsWidth()
    local sum = 0
    for i = 1, ACTIVE[S.view] or 3 do
        if not (COLS[i][1] == "rate" and not S.timerEnabled) then sum = sum + COLS[i][2] end
    end
    return sum
end

local function MinWidth()
    return math.max(250, 2 * PAD + (ROW_H - 4) + 4 + 60 + ColsWidth())
end

local grip = CreateFrame("Button", nil, frame)
grip:SetSize(14, 14)
grip:SetPoint("BOTTOMRIGHT", -2, 2)
grip:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
grip:SetPushedTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Down")
grip:SetHighlightTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")
grip:SetScript("OnReceiveDrag", function() AddFromCursor() end)
grip:SetAlpha(0) -- only visible while hovering the window (see watcher below)
grip:SetScript("OnMouseDown", function(self)
    if S.locked then return end
    self.sizing = true
    -- anchor by the top-left corner so only the right edge moves while dragging
    local left, top = frame:GetLeft(), frame:GetTop()
    frame:ClearAllPoints()
    frame:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", left, top)
    self:SetScript("OnUpdate", function()
        local w = GetCursorPosition() / frame:GetEffectiveScale() - frame:GetLeft()
        w = math.max(MinWidth(), math.min(900, w))
        db.widths[S.view] = w
        frame:SetWidth(w)
    end)
end)
grip:SetScript("OnMouseUp", function(self)
    self:SetScript("OnUpdate", nil)
    self.sizing = false
    SavePosition()
end)
grip:SetScript("OnDoubleClick", function()
    db.widths[S.view] = nil
    Samlar_Refresh() -- Refresh is defined further down
end)
grip:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_TOPLEFT")
    GameTooltip:SetText("Resize")
    GameTooltip:AddLine("Drag: change width", 1, 1, 1)
    GameTooltip:AddLine("Double-click: reset width", 0.6, 0.6, 0.6)
    GameTooltip:Show()
end)
grip:SetScript("OnLeave", function() GameTooltip:Hide() end)

-- show the grip only while the mouse is over the window (or while dragging it)
local hoverButtons = { close, gearBtn, viewBtn, resetBtn, playBtn, trashBtn }
local hover, hoverAcc = CreateFrame("Frame", nil, frame), 0
hover:SetScript("OnUpdate", function(_, dt)
    hoverAcc = hoverAcc + dt
    if hoverAcc < 0.08 then return end
    hoverAcc = 0
    local on = (grip.sizing or frame:IsMouseOver()) and 1 or 0
    grip:SetAlpha(on)
    -- header buttons share the same rule: invisible until the mouse is over the window
    for _, b in ipairs(hoverButtons) do b:SetAlpha(on) end
end)

---------------------------------------------------------------------------
-- Rows
---------------------------------------------------------------------------
local function PositionColumns(holder, active, nameFS)
    local off = 0
    for i = #COLS, 1, -1 do
        local fs = holder.c[COLS[i][1]]
        if i <= active and not (COLS[i][1] == "rate" and not S.timerEnabled) then
            fs:ClearAllPoints()
            fs:SetPoint("RIGHT", holder, "RIGHT", off, 0)
            fs:SetWidth(COLS[i][2])
            fs:Show()
            off = off - COLS[i][2]
        else
            fs:Hide()
        end
    end
    if nameFS then
        nameFS:ClearAllPoints()
        nameFS:SetPoint("LEFT", holder.icon, "RIGHT", 4, 0)
        nameFS:SetPoint("RIGHT", holder, "RIGHT", off - 4, 0)
    end
end

local measureFS = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
measureFS:SetAlpha(0)

local function GetRow(i)
    local row = rows[i]
    if row then return row end

    row = CreateFrame("Button", nil, frame)
    row:SetHeight(ROW_H)
    row:RegisterForClicks("RightButtonUp")
    row:RegisterForDrag("LeftButton")

    row.icon = row:CreateTexture(nil, "ARTWORK")
    row.icon:SetSize(ROW_H - 4, ROW_H - 4)
    row.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)

    row.name = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    row.name:SetJustifyH("LEFT")
    row.name:SetWordWrap(false)

    row.c = {}
    for _, col in ipairs(COLS) do
        local fs = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        fs:SetJustifyH("RIGHT")
        row.c[col[1]] = fs
    end

    local function ShowTip(self, owner)
        GameTooltip:SetOwner(owner, "ANCHOR_LEFT")
        if GameTooltip.SetItemByID then GameTooltip:SetItemByID(self.itemID)
        else GameTooltip:SetHyperlink("item:" .. self.itemID) end
        local info = self.info
        if S.view == "compact" and info then
            GameTooltip:AddLine(" ")
            GameTooltip:AddDoubleLine("Have", tostring(info.have), 1, 1, 1, 1, 1, 1)
            GameTooltip:AddDoubleLine("Farmed", tostring(info.gained), 1, 1, 1, 0, 1, 0)
            if S.timerEnabled then
                GameTooltip:AddDoubleLine("Per hour", Short(info.rate), 1, 1, 1, 1, 1, 1)
            end
            GameTooltip:AddDoubleLine("AH (farmed)", Money(info.ahTotal > 0 and info.ahTotal or nil), 1, 1, 1)
            GameTooltip:AddDoubleLine("Vendor (farmed)", Money(info.vTotal > 0 and info.vTotal or nil), 1, 1, 1)
            if S.countAlts and (info.alts or 0) > 0 then
                local _, list = AltCounts(self.itemID)
                GameTooltip:AddLine(" ")
                for _, a in ipairs(list) do AddCharLine(a.name, a.class, a.n) end
            end
        end
        GameTooltip:AddLine(" ")
        if S.view ~= "compact" then
            GameTooltip:AddLine("Click the count: set a goal", 0.6, 0.6, 0.6)
        end
        GameTooltip:AddLine("Right-click: stop tracking", 0.6, 0.6, 0.6)
        GameTooltip:Show()
    end

    -- The row itself only shows the item tooltip in the compact bar (where the icon is the row).
    -- In the other views the tooltip comes from the icon + name zone below.
    row:SetScript("OnEnter", function(self)
        if S.view == "compact" then ShowTip(self, self) end
    end)
    row:SetScript("OnLeave", function(self)
        GameTooltip:Hide()
    end)
    row:SetScript("OnClick", function(self) Samlar_Remove(self.itemID) end)
    row:SetScript("OnReceiveDrag", AddFromCursor)
    row:SetScript("OnDragStart", BeginMove)
    row:SetScript("OnDragStop", EndMove)

    -- click the count to set a goal (left-click), right-click still removes the item
    local hb = CreateFrame("Button", nil, row)
    hb:SetPoint("TOPLEFT", row.c.have, "TOPLEFT", -2, 2)
    hb:SetPoint("BOTTOMRIGHT", row.c.have, "BOTTOMRIGHT", 2, -2)
    hb:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    hb:RegisterForDrag("LeftButton")
    hb:SetScript("OnReceiveDrag", function() AddFromCursor() end)
    hb:SetScript("OnClick", function(_, button)
        if GetCursorInfo() == "item" then AddFromCursor() return end
        if JustDropped() then return end
        if button == "RightButton" then
            Samlar_Remove(row.itemID)
        else
            StaticPopup_Show("SAMLAR_GOAL", ItemName(row.itemID) or ("item " .. row.itemID), nil, row.itemID)
        end
    end)
    hb:SetScript("OnEnter", function() ShowAltTip(row, hb) end)
    hb:SetScript("OnLeave", function() GameTooltip:Hide() end)
    hb:SetScript("OnDragStart", BeginMove)
    hb:SetScript("OnDragStop", EndMove)
    row.haveBtn = hb

    -- hover zone: icon and name only -> item tooltip (the numbers stay tooltip-free)
    local tz = CreateFrame("Button", nil, row)
    tz:SetPoint("TOPLEFT", row, "TOPLEFT", 0, 0)
    tz:RegisterForClicks("RightButtonUp")
    tz:RegisterForDrag("LeftButton")
    tz:SetScript("OnEnter", function() ShowTip(row, tz) end)
    tz:SetScript("OnLeave", function() GameTooltip:Hide() end)
    tz:SetScript("OnClick", function()
        if GetCursorInfo() == "item" then AddFromCursor() return end
        if JustDropped() then return end
        Samlar_Remove(row.itemID)
    end)
    tz:SetScript("OnReceiveDrag", function() AddFromCursor() end)
    tz:SetScript("OnDragStart", BeginMove)
    tz:SetScript("OnDragStop", EndMove)
    row.tipZone = tz

    rows[i] = row
    return row
end

---------------------------------------------------------------------------
-- Refresh
---------------------------------------------------------------------------
local function BuildList()
    local list = {}
    local hours = ch.elapsed / 3600
    local haveRate = ch.elapsed >= 10
    for _, id in ipairs(ch.items) do
        local gained = ch.gained[id] or 0
        local ah, vendor = AHPrice(id), VendorPrice(id)
        local altN = 0
        if S.countAlts then altN = (AltCounts(id)) end
        list[#list + 1] = {
            id = id,
            alts = altN,
            name = (ItemName(id) or ""):lower(),
            have = CountOf(id),
            gained = gained,
            rate = haveRate and gained / hours or 0,
            ah = ah, vendor = vendor,
            ahTotal = (ah or 0) * gained,
            vTotal = (vendor or 0) * gained,
        }
    end

    local mode = S.sort
    if mode ~= "none" then
        local function key(a) -- primary value, higher first
            if mode == "ah" then return a.ahTotal, a.ah or 0 end
            if mode == "vendor" then return a.vTotal, a.vendor or 0 end
            if mode == "farmed" then return a.gained, 0 end
            if mode == "have" then return a.have, 0 end
        end
        table.sort(list, function(a, b)
            if mode == "name" then
                if a.name ~= b.name then return a.name < b.name end
                return a.id < b.id
            end
            local a1, a2 = key(a)
            local b1, b2 = key(b)
            if a1 ~= b1 then return a1 > b1 end
            if a2 ~= b2 then return a2 > b2 end
            if a.name ~= b.name then return a.name < b.name end
            return a.id < b.id
        end)
    end
    return list
end

local function HaveText(info)
    local goal = ch.goals[info.id]
    local alts = info.alts or 0
    local altText = alts > 0 and ("|cff888888+" .. alts .. "|r") or ""
    if goal then
        local c = (info.have + alts) >= goal and "ff00ff00" or "ffffffff"
        return ("|c%s%d|r%s|c%s/%d|r"):format(c, info.have, altText, c, goal)
    end
    return tostring(info.have) .. altText
end

local function Refresh()
    if not db or not ch then return end
    if not frame:IsShown() then return end -- nothing to draw; OnShow refreshes
    local view = S.view
    local compact = view == "compact"
    local adv = view == "advanced"
    local active = ACTIVE[view] or 3
    local list = BuildList()
    local n = #list
    local hours = ch.elapsed / 3600
    local haveRate = ch.elapsed >= 10
    local totAH, totVendor = 0, 0

    if not compact then
        local widest = 0
        for _, info in ipairs(list) do
            measureFS:SetText(HaveText(info))
            widest = math.max(widest, measureFS:GetStringWidth())
        end
        COLS[1][2] = math.max(38, math.ceil(widest) + 6)
        local w = math.max(MinWidth(), db.widths[view] or WIDTH[view])
        if math.abs(frame:GetWidth() - w) > 0.5 then frame:SetWidth(w) end
        PositionColumns(colHdr, active, nil)
    end

    timeText:SetShown(S.timerEnabled)
    timerBtn:SetShown(S.timerEnabled)
    timeText:SetText((running and "" or "|cff888888") .. Clock(ch.elapsed))

    local x = PAD + (S.timerEnabled and (timeText:GetStringWidth() + 10) or 0) -- compact cursor

    for i, info in ipairs(list) do
        local row = GetRow(i)
        row.itemID, row.info = info.id, info
        row:ClearAllPoints()
        row.icon:ClearAllPoints()
        row.icon:SetTexture(ItemIcon(info.id) or 134400)

        if compact then
            row.name:Hide()
            row.haveBtn:Hide()
            row.tipZone:Hide()
            for _, col in ipairs(COLS) do row.c[col[1]]:Hide() end
            row.icon:SetPoint("LEFT", row, "LEFT", 0, 0)
            local fs = row.c.have
            fs:ClearAllPoints()
            fs:SetPoint("LEFT", row.icon, "RIGHT", 3, 0)
            fs:SetJustifyH("LEFT")
            fs:SetWidth(0)
            fs:SetText(HaveText(info))
            fs:Show()
            local w = (ROW_H - 4) + 3 + fs:GetStringWidth()
            row:SetSize(w, ROW_H)
            row:SetPoint("LEFT", frame, "LEFT", x, 0)
            x = x + w + 8
        else
            local y = -(TopOff() + (i - 1) * ROW_H)
            row:SetPoint("TOPLEFT", frame, "TOPLEFT", PAD, y)
            row:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -PAD, y)
            row.icon:SetPoint("LEFT", row, "LEFT", 0, 0)
            row.name:Show()
            row.c.have:SetJustifyH("RIGHT")
            PositionColumns(row, active, row.name)
            row.haveBtn:Show()
            row.tipZone:ClearAllPoints()
            row.tipZone:SetPoint("TOPLEFT", row, "TOPLEFT", 0, 0)
            row.tipZone:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT", -(ColsWidth() + 4), 0)
            row.tipZone:Show()
            row.name:SetText(ColoredName(info.id))

            row.c.have:SetText(HaveText(info))
            row.c.gain:SetText(info.gained > 0 and ("|cff00ff00+" .. Short(info.gained) .. "|r") or "|cff888888-|r")
            row.c.rate:SetText(info.rate > 0 and Short(info.rate) or "|cff888888-|r")
            if adv then
                row.c.ah:SetText(Money(info.ah and info.ahTotal))
                row.c.vendor:SetText(Money(info.vendor and info.vTotal))
            end
        end
        totAH = totAH + info.ahTotal
        totVendor = totVendor + info.vTotal
        row:Show()
    end
    for i = n + 1, #rows do rows[i]:Hide() end

    drop:SetShown(n == 0) -- the dedicated drop box is only needed while the list is empty
    drop:ClearAllPoints()
    if compact then
        drop:SetSize(20, ROW_H)
        drop:SetPoint("LEFT", frame, "LEFT", x, 0)
        drop.text:SetText("+")
        if n == 0 then x = x + 20 end
        foot1:Hide(); foot2:Hide()
        frame:SetSize(x + 6 + 15 + PAD, COMPACT_H)
    else
        local dy = -(TopOff() + n * ROW_H + 2)
        drop:SetHeight(ROW_H)
        drop:SetPoint("TOPLEFT", frame, "TOPLEFT", PAD, dy)
        drop:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -PAD, dy)
        drop.text:SetText("+ drop item to track")

        foot1:SetShown(adv)
        foot2:SetShown(adv)
        if adv then
            local ahPerHr = haveRate and totAH / hours or 0
            local vPerHr = haveRate and totVendor / hours or 0
            local hrA = S.timerEnabled and ("  |cff888888(" .. Money(ahPerHr) .. "/hr)|r") or ""
            local hrV = S.timerEnabled and ("  |cff888888(" .. Money(vPerHr) .. "/hr)|r") or ""
            foot1:SetText("Total AH: " .. Money(totAH) .. hrA)
            foot2:SetText("Total vendor: " .. Money(totVendor) .. hrV)
        end
        frame:SetHeight(TopOff() + n * ROW_H + (n == 0 and ROW_H + 4 or 0) + (adv and FOOT_H or 0) + PAD + 6)
    end

    playBtn:SetRunning(running)
end
Samlar_Refresh = Refresh

---------------------------------------------------------------------------
-- Style / layout
---------------------------------------------------------------------------
local function ApplyStyle()
    local a = S.alpha
    local st = S.style
    if st == "classic" then
        frame:SetBackdrop({
            bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
            edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", edgeSize = 12,
            insets = { left = 3, right = 3, top = 3, bottom = 3 },
        })
        frame:SetBackdropColor(0, 0, 0, a)
        frame:SetBackdropBorderColor(0.6, 0.6, 0.6, math.min(1, a + 0.25))
    elseif st == "flat" then
        frame:SetBackdrop({
            bgFile = "Interface\\Buttons\\WHITE8X8",
            edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1,
            insets = { left = 1, right = 1, top = 1, bottom = 1 },
        })
        frame:SetBackdropColor(0.04, 0.04, 0.06, a)
        frame:SetBackdropBorderColor(0.25, 0.25, 0.3, math.min(1, a + 0.25))
    else -- minimal: no border, background only by opacity
        frame:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8" })
        frame:SetBackdropColor(0, 0, 0, a)
    end
    drop:SetAlpha(st == "minimal" and 0.7 or 1)
end

function ApplyAll()
    if not db then return end
    local compact = S.view == "compact"
    frame:SetScale(S.scale or 1)

    title:SetShown(not compact and not S.hideText)
    close:SetShown(not compact)
    gearBtn:SetShown(not compact)
    resetBtn:SetShown(not compact and S.timerEnabled)
    playBtn:SetShown(not compact and S.timerEnabled)
    trashBtn:SetShown(not compact)
    grip:SetShown(not compact and not S.locked) -- locking hides the grip too
    colHdr:SetShown(not compact and not S.hideText)

    timeText:ClearAllPoints()
    viewBtn:ClearAllPoints()
    if compact then
        timeText:SetPoint("LEFT", frame, "LEFT", PAD, 0)
        viewBtn:SetPoint("RIGHT", frame, "RIGHT", -PAD, 0)
    else
        if S.hideText then
            timeText:SetPoint("TOPLEFT", frame, "TOPLEFT", PAD, -7)
        else
            timeText:SetPoint("LEFT", title, "RIGHT", 8, 0)
        end
        gearBtn:ClearAllPoints()
        gearBtn:SetPoint("RIGHT", close, "LEFT", -2, 0)
        viewBtn:SetPoint("RIGHT", gearBtn, "LEFT", -3, 0)
        resetBtn:ClearAllPoints()
        resetBtn:SetPoint("RIGHT", viewBtn, "LEFT", -3, 0)
        playBtn:ClearAllPoints()
        playBtn:SetPoint("RIGHT", resetBtn, "LEFT", -3, 0)
        trashBtn:ClearAllPoints()
        -- with the timer off, play/reset are gone and the clear button takes their place
        trashBtn:SetPoint("RIGHT", S.timerEnabled and playBtn or viewBtn, "LEFT", -3, 0)
    end
    viewBtn:SetMode(S.view == "advanced")

    PositionColumns(colHdr, ACTIVE[S.view] or 3, nil)
    ApplyStyle()
    Refresh()
end

---------------------------------------------------------------------------
-- Tracking / timer
---------------------------------------------------------------------------
local function Rebaseline()
    wipe(last)
    for _, id in ipairs(ch.items) do last[id] = CountOf(id) end
end

function Samlar_StartTimer() if not S.timerEnabled then return end running = true; Refresh() end
function Samlar_PauseTimer() running = false; Refresh() end

function Samlar_ResetSession()
    running = false
    ch.elapsed = 0
    wipe(ch.gained)
    Rebaseline()
    Refresh()
end

-- Bank, mail, vendor, trade and AH windows move items around without farming them
-- (withdrawals, mail, buy-back, purchases). Gains while one is open don't count.
local openWindows = {}
local function Shuffling() return next(openWindows) ~= nil end

local function Scan()
    local counting = not Shuffling()
    for _, id in ipairs(ch.items) do
        local have = CountOf(id)
        local prev = last[id]
        if counting and prev and have > prev then
            ch.gained[id] = (ch.gained[id] or 0) + (have - prev)
            if S.timerEnabled and S.autoStart and not running then running = true end
        end
        last[id] = have
    end
end

frame:SetScript("OnShow", function() Refresh() end)

function Samlar_Add(id)
    if IndexOf(id) then Print("Already tracking that item."); return end
    if #ch.items >= MAX_ITEMS then Print("Item limit reached (" .. MAX_ITEMS .. ")."); return end
    table.insert(ch.items, id)
    ch.ignored[id] = nil
    last[id] = CountOf(id)
    if not db.shown then db.shown = true; frame:Show() end
    Refresh()
end

function Samlar_Remove(id)
    local i = IndexOf(id)
    if not i then return end
    table.remove(ch.items, i)
    ch.goals[id], ch.gained[id], last[id] = nil, nil, nil
    ch.ignored[id] = true -- don't let auto-track bring it straight back
    GameTooltip:Hide()
    Refresh()
end

function Samlar_ClearItems()
    wipe(ch.items); wipe(ch.goals); wipe(ch.gained); wipe(last)
    Refresh()
end

local function GoalEditBox(dialog) return dialog.editBox or dialog.EditBox end

local function ApplyGoal(id, text)
    if not id then return end
    local n = tonumber(text)
    ch.goals[id] = (n and n > 0) and math.floor(n) or nil   -- empty or 0 clears the goal
    Refresh()
end

StaticPopupDialogs["SAMLAR_GOAL"] = {
    text = "Goal for %s",
    button1 = ACCEPT,
    button2 = CANCEL,
    hasEditBox = true,
    maxLetters = 7,
    OnShow = function(self, data)
        local eb = GoalEditBox(self)
        eb:SetNumeric(true)
        eb:SetText(ch.goals[data or self.data] or "")
        eb:HighlightText()
        eb:SetFocus()
    end,
    OnAccept = function(self, data)
        ApplyGoal(data or self.data, GoalEditBox(self):GetText())
    end,
    EditBoxOnEnterPressed = function(eb)
        local dialog = eb:GetParent()
        ApplyGoal(dialog.data, eb:GetText())
        dialog:Hide()
    end,
    EditBoxOnEscapePressed = function(eb) eb:GetParent():Hide() end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
    preferredIndex = 3,
}

StaticPopupDialogs["SAMLAR_CLEAR"] = {
    text = "Samlar: stop tracking all %s items?",
    button1 = YES,
    button2 = NO,
    OnAccept = function() Samlar_ClearItems() end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
    preferredIndex = 3,
}

-- Replace (merge=false) or extend (merge=true) the tracked list.
local function ApplyList(items, goals, merge)
    if not merge then
        local keep = {}
        for _, id in ipairs(items) do keep[id] = true end
        for _, id in ipairs(ch.items) do
            if not keep[id] then
                ch.gained[id], ch.goals[id], last[id] = nil, nil, nil
            end
        end
        wipe(ch.items)
    end
    for _, id in ipairs(items) do
        if not IndexOf(id) and #ch.items < MAX_ITEMS then
            table.insert(ch.items, id)
            ch.ignored[id] = nil
            last[id] = CountOf(id)
        end
        if goals and goals[id] then ch.goals[id] = goals[id] end
    end
    Refresh()
end

---------------------------------------------------------------------------
-- Auto-track looted items
---------------------------------------------------------------------------
local function OnLoot(text, guid)
    if not S.autoTrack then return end
    if type(text) ~= "string" or guid ~= UnitGUID("player") then return end
    local link = text:match("|Hitem:.-|h.-|h")
    if not link then return end
    local id, _, _, _, _, classID = ItemInstant(link)
    if not id or IndexOf(id) or ch.ignored[id] or #ch.items >= MAX_ITEMS then return end
    -- "trade": only trade goods (class 7); "any": every looted item, grey junk included
    if S.autoFilter == "trade" and classID ~= 7 then return end
    -- minimum value per item: the higher of AH and vendor price (unknown = 0)
    local minV = S.autoMinValue or 0
    if minV > 0 and math.max(AHPrice(id) or 0, VendorPrice(id) or 0) < minV then return end
    Samlar_Add(id)
    Print("Auto-tracking " .. link)
end

---------------------------------------------------------------------------
-- Import / export (text format: SM1:itemID[=goal],itemID,...)
---------------------------------------------------------------------------
local function SerializeList(items, goals)
    local t = {}
    for _, id in ipairs(items) do
        local g = goals and goals[id]
        t[#t + 1] = g and (id .. "=" .. g) or tostring(id)
    end
    return "SM1:" .. table.concat(t, ",")
end

-- Strict parser: input is untrusted text, only digits are accepted.
local function ParseList(str)
    str = (str or ""):gsub("%s+", "")
    local body = str:match("^SM1:(.*)$") or str:match("^FT1:(.*)$")
    if not body then return nil, "Not a Samlar string (must start with SM1:)" end
    local items, goals, seen = {}, {}, {}
    for tok in body:gmatch("[^,]+") do
        local id, goal = tok:match("^(%d+)=(%d+)$")
        if not id then id = tok:match("^(%d+)$") end
        id = tonumber(id)
        if not id or id < 1 or id > 9999999 then
            return nil, "Bad entry: " .. tok:sub(1, 20)
        end
        if not seen[id] then
            seen[id] = true
            items[#items + 1] = id
            if goal and tonumber(goal) > 0 then goals[id] = tonumber(goal) end
        end
        if #items >= MAX_ITEMS then break end
    end
    if #items == 0 then return nil, "The list is empty" end
    return items, goals
end

---------------------------------------------------------------------------
-- Presets window
---------------------------------------------------------------------------
local pw
local settings, BuildSettings -- defined further down; the presets flyout hangs off the settings window
local PRESET_ROWS = 7

local function CopyList(t) local c = {} for i, v in ipairs(t) do c[i] = v end return c end
local function CopyMap(t) local c = {} for k, v in pairs(t) do c[k] = v end return c end

local function BuildPresets()
    if pw then return pw end
    -- flyout: child of the settings window, so it moves and hides together with it
    local f = CreateFrame("Frame", "SamlarPresets", BuildSettings(), BT)
    f:SetSize(372, 440)
    f:EnableMouse(true)
    f:EnableMouseWheel(true)
    f:SetBackdrop({
        bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
        edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
        edgeSize = 16, insets = { left = 4, right = 4, top = 4, bottom = 4 },
    })
    f.offset = 0

    local t = f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    t:SetPoint("TOP", 0, -14)
    t:SetText("Presets & sharing")
    local x = CreateFrame("Button", nil, f, "UIPanelCloseButton")
    x:SetPoint("TOPRIGHT", -2, -2)

    local status = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    status:SetPoint("BOTTOMLEFT", 22, 16)
    status:SetWidth(330); status:SetJustifyH("LEFT")
    local function Status(msg, good)
        status:SetText((good and "|cff00ff00" or "|cffff5555") .. msg .. "|r")
    end

    -- save current list
    local nl = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    nl:SetPoint("TOPLEFT", 24, -38)
    nl:SetText("Save the tracked list as a preset")
    local nameBox = CreateFrame("EditBox", nil, f, "InputBoxTemplate")
    nameBox:SetSize(190, 22)
    nameBox:SetPoint("TOPLEFT", 28, -52)
    nameBox:SetAutoFocus(false)
    nameBox:SetMaxLetters(32)
    local saveBtn = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    saveBtn:SetSize(120, 22)
    saveBtn:SetPoint("LEFT", nameBox, "RIGHT", 10, 0)
    saveBtn:SetText("Save preset")

    -- list
    local ui = {}
    local function SortedNames()
        local names = {}
        for name in pairs(db.presets) do names[#names + 1] = name end
        table.sort(names, function(a, b) return a:lower() < b:lower() end)
        return names
    end

    local info = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    info:SetPoint("TOPLEFT", 24, -86)

    local function RefreshList()
        local names = SortedNames()
        local maxOff = math.max(0, #names - PRESET_ROWS)
        f.offset = math.max(0, math.min(f.offset, maxOff))
        info:SetText(#names == 0 and "No presets saved yet" or
            ("Presets %d-%d of %d  (mouse wheel to scroll)"):format(
                f.offset + 1, math.min(#names, f.offset + PRESET_ROWS), #names))
        for i = 1, PRESET_ROWS do
            local r, name = ui[i], names[f.offset + i]
            if name then
                r.name = name
                r.label:SetText(("%s |cff888888(%d)|r"):format(name, #db.presets[name].items))
                r:Show()
            else
                r:Hide()
            end
        end
    end

    local io -- import/export box, assigned below
    local function Btn(parent, text, w)
        local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
        b:SetSize(w, 20); b:SetText(text)
        return b
    end

    for i = 1, PRESET_ROWS do
        local r = CreateFrame("Frame", nil, f)
        r:SetSize(330, 22)
        r:SetPoint("TOPLEFT", 22, -102 - (i - 1) * 26)
        r.label = r:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        r.label:SetPoint("LEFT", 2, 0)
        r.label:SetWidth(120); r.label:SetJustifyH("LEFT"); r.label:SetWordWrap(false)

        local del = Btn(r, "x", 22);       del:SetPoint("RIGHT", 0, 0)
        local exp = Btn(r, "Export", 50);  exp:SetPoint("RIGHT", del, "LEFT", -2, 0)
        local mrg = Btn(r, "Merge", 48);   mrg:SetPoint("RIGHT", exp, "LEFT", -2, 0)
        local lod = Btn(r, "Load", 42);    lod:SetPoint("RIGHT", mrg, "LEFT", -2, 0)

        lod:SetScript("OnClick", function()
            local p = db.presets[r.name]
            if p then ApplyList(CopyList(p.items), CopyMap(p.goals), false); Status("Loaded '" .. r.name .. "'", true) end
        end)
        mrg:SetScript("OnClick", function()
            local p = db.presets[r.name]
            if p then ApplyList(CopyList(p.items), CopyMap(p.goals), true); Status("Merged '" .. r.name .. "'", true) end
        end)
        exp:SetScript("OnClick", function()
            local p = db.presets[r.name]
            if p then
                io:SetText(SerializeList(p.items, p.goals))
                io:HighlightText(); io:SetFocus()
                Status("Exported '" .. r.name .. "' - copy it with Ctrl+C", true)
            end
        end)
        del:SetScript("OnClick", function()
            if not r.name then return end
            db.presets[r.name] = nil
            RefreshList()
            Status("Deleted preset", true)
        end)
        ui[i] = r
    end

    local function SavePreset()
        local name = (nameBox:GetText() or ""):gsub("|", ""):gsub("^%s+", ""):gsub("%s+$", "")
        if name == "" then Status("Enter a preset name first", false) return end
        if #ch.items == 0 then Status("Nothing tracked - nothing to save", false) return end
        local existed = db.presets[name] ~= nil
        db.presets[name] = { items = CopyList(ch.items), goals = CopyMap(ch.goals) }
        nameBox:SetText(""); nameBox:ClearFocus()
        RefreshList()
        Status((existed and "Updated '" or "Saved '") .. name .. "'", true)
    end
    saveBtn:SetScript("OnClick", SavePreset)
    nameBox:SetScript("OnEnterPressed", SavePreset)
    nameBox:SetScript("OnEscapePressed", nameBox.ClearFocus)

    -- import / export
    local il = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    il:SetPoint("TOPLEFT", 24, -296)
    il:SetText("Share the tracked list as text (export / import)")
    io = CreateFrame("EditBox", nil, f, "InputBoxTemplate")
    io:SetSize(310, 22)
    io:SetPoint("TOPLEFT", 28, -312)
    io:SetAutoFocus(false)
    io:SetMaxLetters(4000)
    io:SetScript("OnEscapePressed", io.ClearFocus)

    local bExp = Btn(f, "Export current", 104); bExp:SetPoint("TOPLEFT", 22, -342)
    local bMrg = Btn(f, "Import: merge", 100);  bMrg:SetPoint("LEFT", bExp, "RIGHT", 4, 0)
    local bRep = Btn(f, "Import: replace", 104); bRep:SetPoint("LEFT", bMrg, "RIGHT", 4, 0)

    bExp:SetScript("OnClick", function()
        if #ch.items == 0 then Status("Nothing tracked to export", false) return end
        io:SetText(SerializeList(ch.items, ch.goals))
        io:HighlightText(); io:SetFocus()
        Status("Exported - copy it with Ctrl+C", true)
    end)
    local function Import(merge)
        local items, goals = ParseList(io:GetText())
        if not items then Status(goals, false) return end
        ApplyList(items, goals, merge)
        Status(("Imported %d items (%s)"):format(#items, merge and "merged" or "replaced"), true)
    end
    bMrg:SetScript("OnClick", function() Import(true) end)
    bRep:SetScript("OnClick", function() Import(false) end)

    f:SetScript("OnMouseWheel", function(self, delta)
        self.offset = self.offset - delta
        RefreshList()
    end)
    f:SetScript("OnShow", function() status:SetText(""); RefreshList() end)

    f:Hide() -- frames are created shown; start hidden so the first toggle opens it
    pw = f
    return f
end

-- open the flyout on the right of the settings window, or on the left if there is no room
local function PlaceFlyout()
    if not (pw and settings) then return end
    pw:ClearAllPoints()
    if (settings:GetRight() or 0) + pw:GetWidth() > (UIParent:GetRight() or 0) then
        pw:SetPoint("TOPRIGHT", settings, "TOPLEFT", 4, 0)
    else
        pw:SetPoint("TOPLEFT", settings, "TOPRIGHT", -4, 0)
    end
end

function Samlar_TogglePresets()
    local s = BuildSettings()
    local f = BuildPresets()
    if not s:IsShown() then
        s:Show(); f:Show()
    else
        f:SetShown(not f:IsShown())
    end
    PlaceFlyout()
end

---------------------------------------------------------------------------
-- Minimap button (no libraries): left-click toggles window, right-click settings,
-- drag to move around the minimap.
---------------------------------------------------------------------------
local atan2 = math.atan2 or function(y, x) return math.atan(y, x) end
local mm = CreateFrame("Button", "SamlarMinimapButton", Minimap)
mm:SetSize(31, 31)
mm:SetFrameStrata("MEDIUM")
mm:SetFrameLevel(8)
mm:RegisterForClicks("LeftButtonUp", "RightButtonUp")
mm:RegisterForDrag("LeftButton")
mm:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")
local mmBg = mm:CreateTexture(nil, "BACKGROUND")
mmBg:SetSize(20, 20); mmBg:SetPoint("TOPLEFT", 7, -5)
mmBg:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
local mmIcon = mm:CreateTexture(nil, "ARTWORK")
mmIcon:SetSize(17, 17); mmIcon:SetPoint("TOPLEFT", 7, -6)
mmIcon:SetTexture("Interface\\Icons\\INV_Misc_Herb_01")
mmIcon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
local mmRing = mm:CreateTexture(nil, "OVERLAY")
mmRing:SetSize(53, 53); mmRing:SetPoint("TOPLEFT")
mmRing:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")

local function PlaceMinimapButton()
    local a = math.rad(S.minimapAngle or 215)
    local r = Minimap:GetWidth() / 2 + 5
    mm:ClearAllPoints()
    mm:SetPoint("CENTER", Minimap, "CENTER", math.cos(a) * r, math.sin(a) * r)
end

function Samlar_UpdateMinimap()
    if not S then return end
    mm:SetShown(S.showMinimap)
    PlaceMinimapButton()
end

mm:SetScript("OnClick", function(_, button)
    if button == "RightButton" then
        Samlar_ToggleSettings()
    else
        db.shown = not frame:IsShown()
        frame:SetShown(db.shown)
    end
end)
mm:SetScript("OnDragStart", function(self)
    self:SetScript("OnUpdate", function()
        local mx, my = Minimap:GetCenter()
        local cx, cy = GetCursorPosition()
        local sc = Minimap:GetEffectiveScale()
        S.minimapAngle = math.deg(atan2(cy / sc - my, cx / sc - mx))
        PlaceMinimapButton()
    end)
end)
mm:SetScript("OnDragStop", function(self) self:SetScript("OnUpdate", nil) end)
mm:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    GameTooltip:SetText("Samlar")
    GameTooltip:AddLine("Left-click: show/hide window", 1, 1, 1)
    GameTooltip:AddLine("Right-click: settings", 1, 1, 1)
    GameTooltip:AddLine("Drag: move button", 0.6, 0.6, 0.6)
    GameTooltip:Show()
end)
mm:SetScript("OnLeave", function() GameTooltip:Hide() end)

---------------------------------------------------------------------------
-- Settings window
---------------------------------------------------------------------------
function BuildSettings()
    if settings then return settings end
    local f = CreateFrame("Frame", "SamlarSettings", UIParent, BT)
    f:SetSize(280, 578)
    local sp = db.settingsPoint
    if sp then f:SetPoint(sp[1], UIParent, sp[3], sp[4], sp[5]) else f:SetPoint("CENTER") end
    f:SetFrameStrata("DIALOG")
    f:SetClampedToScreen(true)
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", function(self)
        self:StopMovingOrSizing()
        local p, _, rp, x, y = self:GetPoint()
        db.settingsPoint = { p, "UIParent", rp, x, y } -- remembered between sessions
        PlaceFlyout()
    end)
    f:SetBackdrop({
        bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
        edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
        edgeSize = 16, insets = { left = 4, right = 4, top = 4, bottom = 4 },
    })
    tinsert(UISpecialFrames, "SamlarSettings")
    f.updaters = {}

    local t = f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    t:SetPoint("TOP", 0, -14)
    t:SetText("Samlar settings")
    local x = CreateFrame("Button", nil, f, "UIPanelCloseButton")
    x:SetPoint("TOPRIGHT", -2, -2)

    local y = -42
    local function Cycle(label, key, options)
        local b = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
        b:SetSize(250, 22)
        b:SetPoint("TOP", 0, y); y = y - 28
        local function update()
            for _, o in ipairs(options) do
                if o[1] == S[key] then b:SetText(label .. ": " .. o[2]) return end
            end
        end
        b:SetScript("OnClick", function()
            local idx = 1
            for i, o in ipairs(options) do if o[1] == S[key] then idx = i end end
            S[key] = options[idx % #options + 1][1]
            update(); ApplyAll()
        end)
        f.updaters[#f.updaters + 1] = update
    end

    Cycle("View", "view", { { "simple", "Simple" }, { "advanced", "Advanced" }, { "compact", "Compact" } })
    Cycle("Style", "style", { { "classic", "Classic" }, { "flat", "Flat" }, { "minimal", "Minimal (no border)" } })
    Cycle("Price source", "priceSource", {
        { "auto", "Auto" }, { "auctionator", "Auctionator" }, { "tsm", "TSM (DBMarket)" }, { "none", "Off" },
    })
    Cycle("Sort", "sort", {
        { "none", "None" }, { "name", "Name" }, { "vendor", "Vendor value" },
        { "ah", "AH value" }, { "farmed", "Farmed count" }, { "have", "Have count" },
    })

    -- opacity
    local ol = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    ol:SetPoint("TOPLEFT", 20, y - 4)
    local function opacityText() ol:SetText(("Background opacity: %d%%"):format(math.floor(S.alpha * 100 + 0.5))) end
    local function step(d)
        S.alpha = math.max(0, math.min(1, math.floor(S.alpha * 20 + 0.5) / 20 + d))
        opacityText(); ApplyAll()
    end
    local plus = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    plus:SetSize(24, 22); plus:SetText("+"); plus:SetPoint("TOPRIGHT", -16, y)
    plus:SetScript("OnClick", function() step(0.05) end)
    local minus = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    minus:SetSize(24, 22); minus:SetText("-"); minus:SetPoint("RIGHT", plus, "LEFT", -2, 0)
    minus:SetScript("OnClick", function() step(-0.05) end)
    f.updaters[#f.updaters + 1] = opacityText
    y = y - 30

    -- window scale slider (custom, no template dependencies)
    local sl_label = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    sl_label:SetPoint("TOPLEFT", 20, y - 2)
    local sl = CreateFrame("Slider", nil, f)
    sl:SetOrientation("HORIZONTAL")
    sl:SetSize(110, 16)
    sl:SetPoint("TOPRIGHT", -18, y - 1)
    sl:SetMinMaxValues(0.6, 1.8)
    sl:SetValueStep(0.05)
    if sl.SetObeyStepOnDrag then sl:SetObeyStepOnDrag(true) end
    local track = sl:CreateTexture(nil, "BACKGROUND")
    track:SetColorTexture(0.35, 0.35, 0.35, 0.9)
    track:SetHeight(4)
    track:SetPoint("LEFT"); track:SetPoint("RIGHT")
    sl:SetThumbTexture("Interface\\Buttons\\UI-SliderBar-Button-Horizontal")
    local function scaleText() sl_label:SetText(("Window scale: %d%%"):format(math.floor((S.scale or 1) * 100 + 0.5))) end
    sl:SetScript("OnValueChanged", function(_, v)
        v = math.floor(v * 20 + 0.5) / 20
        if S.scale ~= v then S.scale = v; ApplyAll() end
        scaleText()
    end)
    f.updaters[#f.updaters + 1] = function() sl:SetValue(S.scale or 1); scaleText() end
    y = y - 30

    local function Check(label, key, after)
        local c = CreateFrame("CheckButton", nil, f, "UICheckButtonTemplate")
        c:SetSize(24, 24)
        c:SetPoint("TOPLEFT", 16, y); y = y - 26
        local fs = c:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
        fs:SetPoint("LEFT", c, "RIGHT", 4, 0)
        fs:SetText(label)
        c:SetScript("OnClick", function(self)
            S[key] = self:GetChecked() and true or false
            if after then after() end
        end)
        f.updaters[#f.updaters + 1] = function() c:SetChecked(S[key]) end
    end

    Check("Hide title and headings", "hideText", ApplyAll)
    Check("Timer and per-hour stats", "timerEnabled", function()
        if not S.timerEnabled then running = false end
        ApplyAll()
    end)
    Check("Start timer on first farmed item", "autoStart")
    Check("Count bank / reagent bank too", "includeBank", function() Rebaseline(); Refresh() end)
    Check("Count items on alts", "countAlts", function() Refresh() end)
    Check("Lock window position and size", "locked", ApplyAll)
    Check("Show minimap button", "showMinimap", function() Samlar_UpdateMinimap() end)
    Check("Auto-track items I loot", "autoTrack")
    y = y - 2
    Cycle("Auto-track", "autoFilter", { { "trade", "Trade goods only" }, { "any", "All items (incl. grey)" } })

    -- minimum value for auto-track (e.g. 50s, 1g, 1g 50s)
    local mvl = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    mvl:SetPoint("TOPLEFT", 20, y - 4)
    mvl:SetText("Min item value:")
    local mv = CreateFrame("EditBox", nil, f, "InputBoxTemplate")
    mv:SetSize(110, 22)
    mv:SetPoint("TOPRIGHT", -22, y)
    mv:SetAutoFocus(false)
    mv:SetMaxLetters(20)
    local function mvShow() mv:SetText((S.autoMinValue or 0) > 0 and PlainMoney(S.autoMinValue) or "0") end
    mv:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
    mv:SetScript("OnEscapePressed", function(self) mvShow(); self:ClearFocus() end)
    mv:SetScript("OnEditFocusLost", function(self)
        local v = ParseMoney(self:GetText())
        if v then S.autoMinValue = v end
        mvShow()
    end)
    mv:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText("Minimum value per item")
        GameTooltip:AddLine("e.g. 50s, 1g, 1g 50s. 0 = no minimum.", 1, 1, 1)
        GameTooltip:AddLine("Uses the higher of AH and vendor price.", 0.6, 0.6, 0.6)
        GameTooltip:Show()
    end)
    mv:SetScript("OnLeave", function() GameTooltip:Hide() end)
    f.updaters[#f.updaters + 1] = mvShow
    y = y - 28

    local rb = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    rb:SetSize(122, 22); rb:SetText("Reset session"); rb:SetPoint("TOPLEFT", 16, y - 4)
    rb:SetScript("OnClick", Samlar_ResetSession)
    local cb = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    cb:SetSize(122, 22); cb:SetText("Clear all items"); cb:SetPoint("LEFT", rb, "RIGHT", 6, 0)
    cb:SetScript("OnClick", function()
        if #ch.items > 0 then StaticPopup_Show("SAMLAR_CLEAR", #ch.items) end
    end)
    y = y - 30

    local pb = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    pb:SetSize(250, 22); pb:SetText("Presets & import / export..."); pb:SetPoint("TOP", 0, y - 4)
    pb:SetScript("OnClick", function() Samlar_TogglePresets() end)

    local pv = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    pv:SetPoint("BOTTOMLEFT", 20, 14)
    f.updaters[#f.updaters + 1] = function() pv:SetText("Price addons detected: " .. ProviderText()) end

    f:SetScript("OnShow", function() for _, u in ipairs(f.updaters) do u() end end)
    f:SetScript("OnHide", function() if pw then pw:Hide() end end)
    f:Hide() -- frames are created shown; start hidden so the first toggle opens it
    settings = f
    return f
end

function Samlar_ToggleSettings()
    local f = BuildSettings()
    f:SetShown(not f:IsShown())
end

---------------------------------------------------------------------------
-- Slash commands
---------------------------------------------------------------------------
local HELP = {
    "/samlar  - show/hide the window;  /samlar config  - settings;  /samlar presets",
    "/samlar add <item link | id | name>   /samlar remove <item>   /samlar goal <item> <n>",
    "/samlar start | pause | reset   - timer and session",
    "/samlar view simple|advanced|compact   /samlar style classic|flat|minimal   /samlar opacity <0-100>",
    "/samlar sort none|name|vendor|ah|farmed|have   /samlar auto  - toggle auto-track looted items",
    "/samlar minvalue <50s|1g|1g 50s|0>  - minimum item value for auto-track",
    "/samlar scale <60-180>   /samlar minimap  - window size, toggle minimap button",
    "/samlar bank | show | hide | clear",
    "/samlar forget <character>  - remove an old character from alt counts (no name: list them)",
}

SLASH_SAMLAR1 = "/samlar"
SLASH_SAMLAR2 = "/sam"
SlashCmdList.SAMLAR = function(msg)
    local cmd, rest = msg:match("^%s*(%S*)%s*(.-)%s*$")
    cmd = cmd:lower()
    if cmd == "view" or cmd == "style" or cmd == "sort" then rest = rest:lower() end

    if cmd == "add" then
        local id = ResolveItem(rest)
        if id then Samlar_Add(id) else Print("Unknown item. Shift-click an item link or use its ID.") end
    elseif cmd == "remove" or cmd == "rm" then
        local id = ResolveItem(rest)
        if id and IndexOf(id) then Samlar_Remove(id) else Print("Not tracking that item.") end
    elseif cmd == "goal" then
        local link, num = rest:match("^(.-)%s*(%d+)$")
        local id = ResolveItem(link)
        if id and IndexOf(id) and num then
            num = tonumber(num)
            ch.goals[id] = num > 0 and num or nil
            Refresh()
        else
            Print("Usage: /samlar goal <tracked item> <number>")
        end
    elseif cmd == "start" then Samlar_StartTimer()
    elseif cmd == "pause" then Samlar_PauseTimer()
    elseif cmd == "reset" then Samlar_ResetSession()
    elseif cmd == "view" and NEXT_VIEW[rest] then
        S.view = rest; ApplyAll()
    elseif cmd == "style" and (rest == "classic" or rest == "flat" or rest == "minimal") then
        S.style = rest; ApplyAll()
    elseif cmd == "sort" and (rest == "none" or rest == "name" or rest == "vendor" or rest == "ah" or rest == "farmed" or rest == "have") then
        S.sort = rest; Refresh()
    elseif cmd == "opacity" and tonumber(rest) then
        S.alpha = math.max(0, math.min(100, tonumber(rest))) / 100; ApplyAll()
    elseif cmd == "scale" and tonumber(rest) then
        S.scale = math.max(0.6, math.min(1.8, tonumber(rest) / 100)); ApplyAll()
    elseif cmd == "lock" then
        S.locked = not S.locked
        Print("Window position and size " .. (S.locked and "locked" or "unlocked"))
        ApplyAll()
    elseif cmd == "minimap" then
        S.showMinimap = not S.showMinimap; Samlar_UpdateMinimap()
    elseif cmd == "auto" then
        S.autoTrack = not S.autoTrack
        Print("Auto-track looted items: " .. (S.autoTrack and "on" or "off"))
    elseif cmd == "minvalue" then
        local v = ParseMoney(rest)
        if v then
            S.autoMinValue = v
            Print("Auto-track minimum item value: " .. (v > 0 and PlainMoney(v) or "none"))
        else
            Print("Usage: /samlar minvalue 50s   (also 1g, 1g 50s; 0 = none)")
        end
    elseif cmd == "presets" then
        Samlar_TogglePresets()
    elseif cmd == "bank" then
        S.includeBank = not S.includeBank
        Print("Include bank: " .. (S.includeBank and "on" or "off"))
        Rebaseline(); Refresh()
    elseif cmd == "config" or cmd == "options" or cmd == "settings" then
        Samlar_ToggleSettings()
    elseif cmd == "show" then db.shown = true; frame:Show()
    elseif cmd == "hide" then db.shown = false; frame:Hide()
    elseif cmd == "toggle" or cmd == "" then
        db.shown = not frame:IsShown(); frame:SetShown(db.shown)
    elseif cmd == "clear" then
        Samlar_ClearItems()
    elseif cmd == "forget" then
        -- remove a deleted or renamed character from the alt counts
        local want = rest:lower()
        local keys, matches = {}, {}
        for key, c in pairs(db.chars) do
            keys[#keys + 1] = key
            if want ~= "" and (key:lower() == want or (c.name or ""):lower() == want) then
                matches[#matches + 1] = key
            end
        end
        table.sort(keys)
        if want == "" then
            Print("Usage: /samlar forget <name> or <name-realm>. Saved characters:")
            for _, key in ipairs(keys) do Print("  " .. key .. (db.chars[key] == ch and " (this)" or "")) end
        elseif #matches == 0 then
            Print("No saved character called '" .. rest .. "'. /samlar forget lists them.")
        elseif #matches > 1 then
            table.sort(matches)
            Print("More than one match, add the realm: " .. table.concat(matches, ", "))
        elseif db.chars[matches[1]] == ch then
            Print("That's the character you're logged in on; it can't be forgotten.")
        else
            db.chars[matches[1]] = nil
            Print("Forgot " .. matches[1] .. ". It comes back if you log in on it again.")
            Refresh()
        end
    else
        for _, line in ipairs(HELP) do Print(line) end
    end
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------
local ev = CreateFrame("Frame")
ev:RegisterEvent("ADDON_LOADED")

-- The session clock lives on this always-shown frame, so it keeps running while the window is hidden.
ev:SetScript("OnUpdate", function(_, dt)
    if not running or not ch then return end
    ch.elapsed = ch.elapsed + dt
    tickAcc = tickAcc + dt
    if tickAcc >= 1 then tickAcc = 0; Refresh() end
end)

-- [event] = { window, open? }: see Shuffling()
local SHUFFLE_EVENTS = {
    BANKFRAME_OPENED = { "bank", true },        BANKFRAME_CLOSED = { "bank", false },
    MAIL_SHOW = { "mail", true },               MAIL_CLOSED = { "mail", false },
    MERCHANT_SHOW = { "merchant", true },       MERCHANT_CLOSED = { "merchant", false },
    TRADE_SHOW = { "trade", true },             TRADE_CLOSED = { "trade", false },
    AUCTION_HOUSE_SHOW = { "ah", true },        AUCTION_HOUSE_CLOSED = { "ah", false },
}

ev:SetScript("OnEvent", function(_, event, arg1, ...)
    local sh = SHUFFLE_EVENTS[event]
    if sh then
        -- settle counts first, so whatever arrived before the window opened still counts
        local w = sh[1]
        if sh[2] then
            if ch then Scan() end
            openWindows[w] = (openWindows[w] or 0) + 1
        elseif openWindows[w] then
            -- closing: keep ignoring gains a moment longer, since the last bag update can arrive late
            local token = openWindows[w]
            local function release()
                if openWindows[w] ~= token then return end -- reopened meanwhile
                if ch then Scan() end                      -- absorb the shuffle into the baseline
                openWindows[w] = nil
            end
            if C_Timer and C_Timer.After then C_Timer.After(1, release) else release() end
        end
        if event ~= "BANKFRAME_OPENED" and event ~= "BANKFRAME_CLOSED" then return end
    end
    if event == "ADDON_LOADED" then
        if arg1 ~= ADDON then return end
        SamlarDB = SamlarDB or {}
        db = SamlarDB
        MergeDefaults(db, defaults)
        S = db.s

        local name, realm = UnitName("player"), GetRealmName()
        local key = name .. "-" .. realm
        ch = db.chars[key]
        if not ch then
            ch = {}
            db.chars[key] = ch
        end
        if not db.migrated then
            -- the old account-wide list, goals and session go to the first character that logs in
            if db["items"] then
                ch.items, ch.goals, ch.gained, ch.ignored, ch.elapsed = db["items"], db["goals"], db["gained"], db["ignored"], db["elapsed"]
            end
            db.migrated = true
        end
        db["items"], db["goals"], db["gained"], db["ignored"], db["elapsed"] = nil, nil, nil, nil, nil
        MergeDefaults(ch, CHAR_DEFAULTS)
        ch.name, ch.realm, ch.class = name, realm, select(2, UnitClass("player"))

        local p = db.point
        frame:ClearAllPoints()
        frame:SetPoint(p[1], UIParent, p[3], p[4], p[5])
        frame:SetShown(db.shown)

        ev:RegisterEvent("BAG_UPDATE_DELAYED")
        ev:RegisterEvent("PLAYERBANKSLOTS_CHANGED")
        ev:RegisterEvent("GET_ITEM_INFO_RECEIVED")
        ev:RegisterEvent("PLAYER_ENTERING_WORLD")
        ev:RegisterEvent("CURSOR_CHANGED")
        ev:RegisterEvent("CHAT_MSG_LOOT")
        -- events that may not exist on every client: register quietly
        for e in pairs(SHUFFLE_EVENTS) do pcall(ev.RegisterEvent, ev, e) end
        for _, e in ipairs({ "PLAYERREAGENTBANKSLOTS_CHANGED", "BANKFRAME_OPENED", "BANKFRAME_CLOSED",
                             "PLAYER_INTERACTION_MANAGER_FRAME_SHOW", "PLAYER_INTERACTION_MANAGER_FRAME_HIDE" }) do
            pcall(ev.RegisterEvent, ev, e)
        end
        ApplyAll()
        Samlar_UpdateMinimap()
    elseif event == "PLAYER_ENTERING_WORLD" then
        Rebaseline() -- items gained while logged out don't count as farmed
        ScanInventory()
        Refresh()
    elseif event == "BANKFRAME_OPENED" or event == "BANKFRAME_CLOSED"
        or ((event == "PLAYER_INTERACTION_MANAGER_FRAME_SHOW" or event == "PLAYER_INTERACTION_MANAGER_FRAME_HIDE")
            and Enum and Enum.PlayerInteractionType and arg1 == Enum.PlayerInteractionType.Banker) then
        bankOpen = (event == "BANKFRAME_OPENED" or event == "PLAYER_INTERACTION_MANAGER_FRAME_SHOW")
        if bankOpen then ScanInventory() end
    elseif event == "PLAYER_INTERACTION_MANAGER_FRAME_SHOW" or event == "PLAYER_INTERACTION_MANAGER_FRAME_HIDE" then
        -- some other interaction window: nothing to do
    elseif event == "CURSOR_CHANGED" then
        local kind = GetCursorInfo()
        dropHL:SetShown(kind == "item")
        drop.text:SetTextColor(kind == "item" and 1 or 0.5, kind == "item" and 0.82 or 0.5, kind == "item" and 0 or 0.5)
    elseif event == "CHAT_MSG_LOOT" then
        -- args after text: ... guid is the 12th event argument overall
        if issecretvalue and issecretvalue(arg1) then return end
        local guid = select(11, ...)
        pcall(OnLoot, arg1, guid)
    elseif event == "GET_ITEM_INFO_RECEIVED" then
        -- fires for every item any addon asks about (AH scans!), so only redraw for ours
        if arg1 and IndexOf(arg1) then Refresh() end
    else -- bag/bank updates
        ScanInventory()
        Scan()
        Refresh()
    end
end)
