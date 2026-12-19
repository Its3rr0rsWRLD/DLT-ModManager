-- DLT_ModSettings (Mod Manager) — adds a "Mods" button to the main menu and pause menu,
-- opening a screen where every DLT mod's registered options can be changed.
-- Styled after the game's own Settings screen (blurred scene, white labels, dark dropdowns,
-- game sliders, green primary button).
local Core = require("DLT.core")
local UI = require("DLT.ui")
local Settings = require("DLT.settings")
local Report = require("DLT.report")
local log = Core.logger("DLT_ModSettings")
local MOD_VERSION = "1.0.0"
pcall(Report.setVersion, "ModManager", MOD_VERSION)

local MENUS = {
    { class = "/Game/UI/MainMenu/UI_MainMenu.UI_MainMenu_C", anchor = "Button_Settings" },
    { class = "/Game/UI/Menu/UI_PauseMenu.UI_PauseMenu_C",  anchor = "SettingsButton" },
}
local KEYS = { "F1","F2","F3","F4","F5","F6","F7","F8","F9","F10","F11","F12" }
local ON, OFF = "Enabled", "Disabled"

-- repeats fn every ms on the game thread until it returns true (UE4SS loops don't stop on a return value)
local function poll(ms, fn)
    local function step() ExecuteInGameThread(function()
        local ok, done = pcall(fn)
        if not (ok and done) then
            if not ok then log("poll error: %s", tostring(done)); return end
            ExecuteWithDelay(ms, step)
        end
    end) end
    ExecuteWithDelay(ms, step)
end
local injected = {}
local window = nil

-- linear colors; yellow is the game's Feedback-button yellow
local COL = {
    white  = UI.COLOR.white,
    dim    = { R = 0.45, G = 0.45, B = 0.45, A = 1 },
    yellow = { R = 0.45, G = 0.30, B = 0.0, A = 1 },
}

local function sizeBox(tree, child, w, h)
    local sb = UI.new(UI.C.SizeBox, tree)
    if w then sb:SetWidthOverride(w) end
    if h then sb:SetHeightOverride(h) end
    sb:AddChild(child)
    return sb
end

local function closeWindow()
    if not window then return end
    window.poller:clear(); window.optPoller:clear()
    if window.root and window.root.widget:IsValid() then window.root.widget:RemoveFromParent() end
    if window.restoreMenus then window.restoreMenus() end
    window = nil
end

----------------------------------------------------------------- option rows
local function buildOption(tree, list, poller, values, opt, onChanged)
    local row = UI.new(UI.C.HBox, tree)
    UI.pad(UI.add(list, row), 0, 8, 0, 8)

    local labelBox = UI.new(UI.C.VBox, tree)
    UI.add(labelBox, UI.text(tree, opt.label or opt.key, 30, COL.white))
    if opt.description then UI.add(labelBox, UI.text(tree, opt.description, 15, COL.dim)) end
    if opt.restart then UI.add(labelBox, UI.text(tree, "Needs a restart", 14, COL.yellow)) end
    local ls = UI.add(row, labelBox, true)
    pcall(function() ls:SetVerticalAlignment(2) end)

    local ctrl, getter, map
    local v = values[opt.key]
    if opt.type == "toggle" then
        local c = UI.gameCombo(tree, { ON, OFF }, v and ON or OFF)
        ctrl, getter, map = sizeBox(tree, c, 190, nil), UI.get.combo, function(s) return s == ON end
        poller:onValue(c, getter, function(nv) onChanged(opt, map(nv)) end)
    elseif opt.type == "slider" then
        local h = UI.new(UI.C.HBox, tree)
        local s = UI.gameSlider(tree, opt.min or 0, opt.max or 1, opt.step or 0.01, tonumber(v) or opt.default or 0)
        local _, shown = UI.stepValue(tonumber(v) or opt.default or 0, opt.step)
        local vt = UI.text(tree, shown, 28, COL.white)
        local s1 = UI.add(h, sizeBox(tree, s, 255, 40))
        local s2 = UI.pad(UI.add(h, sizeBox(tree, vt, 80)), 12, 0, 0, 0)
        pcall(function() s1:SetVerticalAlignment(2); s2:SetVerticalAlignment(2) end)
        ctrl = h
        poller:onValue(s, UI.get.slider, function(nv)
            nv = math.max(opt.min or nv, math.min(opt.max or nv, nv))
            local num, str = UI.stepValue(nv, opt.step)
            vt:SetText(FText(str))
            if num ~= values[opt.key] then onChanged(opt, num) end
        end)
    elseif opt.type == "dropdown" or opt.type == "keybind" then
        local c = UI.gameCombo(tree, opt.type == "keybind" and KEYS or (opt.options or {}), tostring(v))
        ctrl = sizeBox(tree, c, 190, nil)
        poller:onValue(c, UI.get.combo, function(nv) onChanged(opt, nv) end)
    elseif opt.type == "text" then
        local t = UI.gameTextBox(tree, tostring(v or ""), opt.hint)
        ctrl = sizeBox(tree, t, 300, nil)
        poller:onValue(t, UI.get.text, function(nv) onChanged(opt, nv) end)
    end
    if not ctrl then return end
    local holder = sizeBox(tree, ctrl, 350, nil)
    local cs = UI.add(row, holder)
    pcall(function() cs:SetVerticalAlignment(2) end)
    pcall(function() holder.Slot:SetHorizontalAlignment(1) end)
end

local function showMod(schema)
    local tree, list = window.root.tree, window.list
    list:ClearChildren()
    window.optPoller:clear()
    local values = Settings.load(schema.id, schema)
    window.desc:SetText(FText(schema.description or ""))

    local function changed(opt, nv)
        values[opt.key] = nv
        Settings.save(schema.id, values)
        Core.notify("settings", schema.id)
        if opt.restart then window.restartNote:SetVisibility(4) end
        log("%s.%s = %s", schema.id, opt.key, tostring(nv))
    end

    buildOption(tree, list, window.optPoller, values,
        { key = "__enabled", type = "toggle", label = "Mod", restart = true }, changed)
    for _, opt in ipairs(schema.options or {}) do
        buildOption(tree, list, window.optPoller, values, opt, changed)
    end
    window.optPoller:start()
end

----------------------------------------------------------------- report a bug
local function showReport()
    local tree, list = window.root.tree, window.list
    list:ClearChildren()
    window.optPoller:clear()
    window.desc:SetText(FText("Tell us what went wrong. Your report goes to the mod's Discord with this session's mod log."))
    local form = { text = "", contact = "" }
    local function field(label, hint, w, key)
        local row = UI.new(UI.C.HBox, tree)
        UI.pad(UI.add(list, row), 0, 8, 0, 8)
        local ls = UI.add(row, UI.text(tree, label, 30, COL.white), true)
        pcall(function() ls:SetVerticalAlignment(2) end)
        local t = UI.gameTextBox(tree, "", hint)
        local cs = UI.add(row, sizeBox(tree, t, w, nil))
        pcall(function() cs:SetVerticalAlignment(2) end)
        window.optPoller:onValue(t, UI.get.text, function(nv) form[key] = tostring(nv or "") end)
        return t
    end
    field("What happened?", "e.g. my partner's shelf was empty after I put a bag on it", 560, "text")
    field("Discord name (optional)", "so we can ask you about it", 300, "contact")
    local status = UI.text(tree, "", 18, COL.dim)
    pcall(function() status:SetAutoWrapText(true) end)
    local send = UI.gameButton(tree, "Send report", "primary", 28, 22, 5)
    local ss = UI.pad(UI.add(list, send), 0, 14, 0, 6)
    pcall(function() ss:SetHorizontalAlignment(1) end)
    UI.add(list, status)
    local watching = false
    window.optPoller:onClick(send, function()
        local ok, why = Report.send(form.text, form.contact)
        if not ok then status:SetText(FText(why)); return end
        status:SetText(FText("Sending..."))
        if watching then return end
        watching = true
        local gen = window
        poll(500, function()
            local r = Report.status()
            if r == nil and Report.pending then return false end
            watching = false
            if window == gen and window then
                pcall(function()
                    status:SetText(FText(r == "ok" and "Sent. Thanks for the report!" or (r or "Sending failed.")))
                end)
            end
            return true
        end)
    end)
    window.optPoller:start()
end

----------------------------------------------------------------- window
local function openWindow()
    if window then return end
    local root = UI.createRoot()
    if not root then return end
    local tree = root.tree
    UI.theme()
    window = { root = root, poller = UI.poller(), optPoller = UI.poller() }
    window.restoreMenus = UI.hideGameMenus()
    UI.blurBackdrop(root.root, tree, 6, 0.35)

    -- top-left Back, like the game's "Cancel"
    local back = UI.gameButton(tree, "Back", "normal", 18, 10, 3)
    UI.place(root.root, back, 0, 0, 8, 8)
    window.poller:onClick(back, closeWindow)

    -- centred column
    local col = UI.new(UI.C.VBox, tree)
    local colSlot = root.root:AddChildToCanvas(sizeBox(tree, col, 980, nil))
    colSlot:SetAnchors({ Minimum = { X = 0.5, Y = 0 }, Maximum = { X = 0.5, Y = 1 } })
    colSlot:SetAlignment({ X = 0.5, Y = 0 })
    colSlot:SetOffsets({ Left = 0, Top = 40, Right = 980, Bottom = 150 })

    UI.add(col, UI.text(tree, "Mods", 52, COL.white))
    local tabs = UI.new(UI.C.HBox, tree)
    UI.pad(UI.add(col, tabs), 0, 10, 0, 4)
    window.desc = UI.text(tree, "", 17, COL.dim)
    UI.pad(UI.add(col, window.desc), 0, 4, 0, 12)
    local scroll = UI.new(UI.C.Scroll, tree)
    UI.add(col, scroll, true)
    window.list = UI.new(UI.C.VBox, tree)
    scroll:AddChild(window.list)

    -- bottom: note + green Done (like "Apply and close")
    local bottom = UI.new(UI.C.VBox, tree)
    local note = UI.text(tree, "Changes save automatically.", 16, COL.dim)
    pcall(function() note:SetJustification(1) end)
    UI.add(bottom, note)
    window.restartNote = UI.text(tree, "Restart the game to apply some changes.", 16, COL.yellow)
    pcall(function() window.restartNote:SetJustification(1) end)
    UI.add(bottom, window.restartNote)
    window.restartNote:SetVisibility(1)
    local done = UI.gameButton(tree, "Done", "primary", 36, 24, 6)
    local ds = UI.pad(UI.add(bottom, done), 0, 10, 0, 0)
    pcall(function() ds:SetHorizontalAlignment(2) end)
    UI.place(root.root, bottom, 0.5, 1, 0, -24, nil, nil, 0.5, 1)
    window.poller:onClick(done, closeWindow)

    local schemas = Settings.listSchemas()
    if #schemas == 0 then
        UI.add(window.list, UI.text(tree, "No mods with settings are installed.", 26, COL.dim))
    end
    local tabButtons = {}
    local function select(i)
        for j, b in ipairs(tabButtons) do
            -- selected tab uses the game's green button, others the dark one
            local th = UI.theme()
            local src = j == i and th.primary or th.button
            pcall(function() if Core.valid(b) then b:SetStyle(src.WidgetStyle); b:SetBackgroundColor(src.BackgroundColor) end end)
        end
        if schemas[i] then showMod(schemas[i]) else showReport() end
    end
    for i, schema in ipairs(schemas) do
        local b = UI.gameButton(tree, schema.title or schema.id, "normal", 24, 20, 6)
        UI.pad(UI.add(tabs, b), 0, 0, 10, 0)
        tabButtons[i] = b
        window.poller:onClick(b, function() select(i) end)
    end
    do -- last tab: Report a bug
        local i = #schemas + 1
        local b = UI.gameButton(tree, "Report a bug", "normal", 24, 20, 6)
        UI.pad(UI.add(tabs, b), 0, 0, 10, 0)
        tabButtons[i] = b
        window.poller:onClick(b, function() select(i) end)
        if #schemas == 0 then window.list:ClearChildren() end
    end
    if #schemas > 0 then select(1) end

    root.widget:AddToViewport(100)
    window.poller:start()
    log("Mods window opened (%d mods)", #schemas)
end

----------------------------------------------------------------- menu injection
local function injectInto(menu, anchorName)
    local key = menu:GetFullName()
    if injected[key] then return end
    local isMain = menu:GetClass():GetFName():ToString() == "UI_MainMenu_C"
    -- the game's own Settings button is the style template; on the main menu DLT buttons share a row
    local btn = UI.addMenuButton(menu, anchorName, "Mods", { pair = isMain })
    if not btn then log("could not add Mods button to %s", key); return end
    local p = UI.poller()
    p:onClick(btn, openWindow)
    p:start()
    injected[key] = { button = btn, poller = p }
    log("Mods button added to %s", menu:GetClass():GetFName():ToString())
end

----------------------------------------------------------------- loader update notice
-- The DLT Loader (dwmapi.dll) updates itself from DLT-ModManager.dll; the new loader only runs after a restart.
local UPDATE_FLAG = Core.DATA .. "loader_update.txt"
local noticeShown = false
local function showUpdateNotice()
    if noticeShown or (Core.readFile(UPDATE_FLAG) or "") ~= "restart" then return end
    noticeShown = true
    local root = UI.createRoot()
    if not root then return end
    local tree = root.tree
    UI.theme()
    local restore = UI.hideGameMenus()
    UI.blurBackdrop(root.root, tree, 6, 0.45)
    local v = UI.new(UI.C.VBox, tree)
    UI.place(root.root, sizeBox(tree, v, 820, nil), 0.5, 0.5, 0, 0, nil, nil, 0.5, 0.5)
    local function line(text, size, color)
        local t = UI.text(tree, text, size, color)
        pcall(function() t:SetJustification(1); t:SetAutoWrapText(true) end)
        return UI.add(v, t)
    end
    line("Mod loader updated", 52, COL.white)
    UI.pad(line("The DLT mod loader was updated. Restart the game to finish the update.", 26, COL.white), 0, 14, 0, 28)
    local ok = UI.gameButton(tree, "OK", "primary", 34, 26, 6)
    local s = UI.add(v, ok)
    pcall(function() s:SetHorizontalAlignment(2) end)
    local p = UI.poller()
    p:onClick(ok, function()
        p:clear()
        pcall(function() root.widget:RemoveFromParent() end)
        if restore then restore() end
    end)
    root.widget:AddToViewport(210)
    p:start()
    log("showed the loader update notice")
end

-- inject as the menu is constructed, so the button is there on the first frame
for _, m in ipairs(MENUS) do
    UI.onMenuReady(m.class, m.anchor, function(menu)
        injectInto(menu, m.anchor)
        if m.anchor == "Button_Settings" then ExecuteInGameThread(function() pcall(showUpdateNotice) end) end
    end)
end

-- Menu buttons and the window die with their world. After a map load their handles point at
-- freed memory (even IsValid crashes), so they are dropped untouched before the load.
UI.onWorldChange(function()
    for k, v in pairs(injected) do pcall(function() v.poller:clear() end); injected[k] = nil end
    if window then
        pcall(function() window.poller:clear(); window.optPoller:clear() end)
        window = nil
    end
end)

LoopInGameThreadWithDelay(2000, function()
    for k, v in pairs(injected) do
        local alive = false
        pcall(function() alive = v.button:IsValid() end)
        if not alive then pcall(function() v.poller:clear() end); injected[k] = nil end
    end
end)

RegisterConsoleCommandGlobalHandler("dlt_mods", function() ExecuteInGameThread(openWindow); return true end)
RegisterConsoleCommandGlobalHandler("dlt_mods_close", function() ExecuteInGameThread(closeWindow); return true end)

log("loaded")
