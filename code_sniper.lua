--!nolint SameLineStatement
--[[
    Code Sniper v7.0
    Ловит коды из игровых анонсов и вводит их в окно Codes.

    Открыть/закрыть окно: иконка, RightShift (меняется в настройках) или Insert.
    Анонсы читаются из PlayerGui.Notification (имена ремоутов в игре захешированы).
    Лог: F9, префикс [sniper].
    Удержание любой кнопки (тач, мышь) запускает пружинную анимацию; см. блок Press & Hold.

    Нужно от executor: gethui (обязательно), firesignal (для ввода кода).
    Опционально: readfile/writefile, getconnections, getcustomasset, request.

    Консоль:
      getgenv().SniperTest()     поддельный анонс; при включённом автовводе РЕАЛЬНО жмёт Confirm
      getgenv().SniperSpy(60)    пишет тексты игры и чат (с никами) в sniper_spy.txt

    Сеть: запрос уходит только за фоновой картинкой, если она задана.
]]

-- повторный запуск: сначала выгружаем прошлую копию, иначе коды вводятся дважды
local env = getgenv and getgenv() or _G
if env.SniperUnload then pcall(env.SniperUnload) end

local DEFAULTS = {
    Trigger     = "code is:",
    MaxWords    = 1,
    AutoRedeem  = true,
    Cooldown    = 2,
    Dedup       = 15,
    Debug       = false,
    WaitNext    = true,
    WaitTime    = 30,
    Progressive = true,
    MaxParts    = 12,
    BuyTest     = false,
    Ignore      = "is, code, the, new, promo, promocode, rainbow, phantom",
    Junk        = "invalid, redeem, expired, already, activated, added, appeared, gave you, wait, later, try again, cooldown, [tip]",
    MaxMsgWords = 20,
    TakeAll     = true,
    Settle      = 0.25,
    Instant     = true,
    Sync        = true,
    BgUrl       = "",
    AnimDur     = 0.22,
    TopOnly     = true,
    SrcAdmin    = true,
    SrcSystem   = true,
    SrcChat     = true,
    SrcOther    = true,
    Key         = "RightShift",
    Anim        = true,
    LogLines    = 60,
    SkipParts   = "",
    FlushAfter  = 4,
    BgId        = "",
    BgDim       = 45,
}
local CONFIG = table.clone(DEFAULTS)

-- конфиг лежит в папке workspace экзекутора: грузится при запуске, пишется при изменениях
local CONFIG_FILE = "codesniper_config.json"
local savedJson

local function saveConfig()
    if not writefile then return false end
    return (pcall(function()
        local json = game:GetService("HttpService"):JSONEncode(CONFIG)
        if json ~= savedJson then
            writefile(CONFIG_FILE, json)
            savedJson = json
        end
    end))
end

do
    local ok, data = pcall(function()
        return game:GetService("HttpService"):JSONDecode(readfile(CONFIG_FILE))
    end)
    if ok and type(data) == "table" then
        for key, def in pairs(DEFAULTS) do
            if type(data[key]) == type(def) then CONFIG[key] = data[key] end
        end
        print("[sniper] настройки загружены из " .. CONFIG_FILE)
    else
        saveConfig()
    end
end

local Players           = game:GetService("Players")
local TextChatService   = game:GetService("TextChatService")
local UserInputService  = game:GetService("UserInputService")
local TweenService      = game:GetService("TweenService")
local RunService        = game:GetService("RunService")
local LocalPlayer       = Players.LocalPlayer
local playerGui         = LocalPlayer:WaitForChild("PlayerGui")

if not firesignal then warn("[CodeSniper] нет firesignal") CONFIG.AutoRedeem = false end

local cachedBox, cachedConfirm
local function codesUi()
    if cachedBox and cachedConfirm and cachedBox:IsDescendantOf(playerGui) and cachedConfirm:IsDescendantOf(playerGui) then
        return cachedBox, cachedConfirm
    end
    local root = playerGui:FindFirstChild("Codes")
    root = root and root:FindFirstChild("Codes")
    local holder = root and root:FindFirstChild("CodeRedeem")
    cachedBox = holder and holder:FindFirstChild("TextBox")
    cachedConfirm = root and root:FindFirstChild("Confirm")
    return cachedBox, cachedConfirm
end

local function press(button)
    local signal = button.Activated
    if getconnections and #getconnections(signal) == 0 then
        signal = button.MouseButton1Click
    end
    firesignal(signal)
end

---------------------------------------------------------------------
-- Разбор текста
---------------------------------------------------------------------
local function stripTags(s)
    local t = string.gsub(tostring(s), "<br%s*/?>", " ")
    return (string.gsub(t, "<[^>]*>", ""))
end

local listCache = {}
local function listOf(text)
    if listCache[text] then return listCache[text] end
    local out = {}
    for item in string.gmatch(string.lower(text), "[^,]+") do
        local v = string.match(item, "^%s*(.-)%s*$")
        if v ~= "" then table.insert(out, v) end
    end
    listCache[text] = out
    return out
end
local function isIgnored(w)
    return table.find(listOf(CONFIG.Ignore), string.lower(w)) ~= nil
end

local function cleanCode(s)
    local c = string.gsub(tostring(s), "[^%w]", "")
    c = string.upper(c)
    return #c > 0 and c or nil
end

local function wordsOf(body, useIgnore)
    local out = {}
    for w in string.gmatch(body, "%S+") do
        if not (useIgnore and isIgnored(w)) then
            local c = cleanCode(w)
            if c then table.insert(out, c) end
        end
    end
    return out
end

local function pickWords(words)
    if #words == 0 then return nil end
    if CONFIG.TakeAll then return table.concat(words) end
    return words[1]
end

local function extractAfterTrigger(clean)
    if CONFIG.Trigger == "" then return nil end
    local s, e = string.find(string.lower(clean), string.lower(CONFIG.Trigger), 1, true)
    if not s then return nil end
    return pickWords(wordsOf(string.sub(clean, e + 1), true))
end

-- срезает только префикс вида "Имя: " (до 3 слов), двоеточия в тексте не трогает
local function bodyOf(clean)
    local head, rest = string.match(clean, "^([^:]*):%s+(.*)$")
    if head and string.find(rest, "%S") then
        local _, n = string.gsub(head, "%S+", "")
        if n <= 3 then return rest end
    end
    return clean
end

---------------------------------------------------------------------
-- Состояние
---------------------------------------------------------------------
local collecting = false
local manualMode = false
local collected  = {}
local collectId  = 0
local deadline   = 0

local isOpen, animating = false, false
local uisConns = {}
local function uis(signal, fn) table.insert(uisConns, signal:Connect(fn)) end

---------------------------------------------------------------------
-- Тема и базовые компоненты
---------------------------------------------------------------------
local rgb = Color3.fromRGB
local C = {
    bg = rgb(23, 20, 36), deep = rgb(15, 13, 25), glass = rgb(190, 175, 255),
    text = rgb(242, 239, 250), sub = rgb(168, 161, 190), dim = rgb(112, 105, 138),
    accent = rgb(255, 166, 97), accentText = rgb(36, 20, 12), live = rgb(86, 222, 210),
    ok = rgb(120, 214, 140), warn = rgb(244, 200, 92), err = rgb(244, 108, 130),
    info = rgb(196, 190, 216), yellow = rgb(244, 200, 92), part = rgb(242, 239, 250),
}
local WHITE = Color3.new(1, 1, 1)
local F, FM, FB, MONO = Enum.Font.BuilderSans, Enum.Font.BuilderSansMedium, Enum.Font.BuilderSansBold, Enum.Font.RobotoMono

local function new(class, props, parent)
    local o = Instance.new(class)
    for k, v in pairs(props) do o[k] = v end
    o.Parent = parent
    return o
end
local function tw(o, t, props, style, dir)
    local tween = TweenService:Create(o, TweenInfo.new(t, style or Enum.EasingStyle.Quint, dir or Enum.EasingDirection.Out), props)
    tween:Play()
    return tween
end
local function corner(p, r) return new("UICorner", { CornerRadius = UDim.new(0, r) }, p) end
local function stroke(p, col, tr, th)
    return new("UIStroke", { Color = col, Transparency = tr or 0, Thickness = th or 1, ApplyStrokeMode = Enum.ApplyStrokeMode.Border }, p)
end
local function frame(parent, x, y, w, h, color, tr)
    return new("Frame", {
        Position = UDim2.fromOffset(x, y), Size = UDim2.fromOffset(w, h), BorderSizePixel = 0,
        BackgroundColor3 = color or C.bg, BackgroundTransparency = color and (tr or 0) or 1,
    }, parent)
end
local function label(parent, text, x, y, w, h, ts, col, font, align)
    return new("TextLabel", {
        Text = text, Position = UDim2.fromOffset(x, y), Size = UDim2.fromOffset(w, h), BackgroundTransparency = 1,
        Font = font or FM, TextSize = ts or 14, TextColor3 = col or C.text,
        TextXAlignment = align or Enum.TextXAlignment.Left, TextTruncate = Enum.TextTruncate.AtEnd,
    }, parent)
end

-- Press & Hold: пружинная анимация для кнопок, вкладок, переключателей.
-- Визуал отделён от логики: Click-обработчики не меняются, FX только двигает картинку
-- и даёт колбэки onPress / onMove / onRelease для драга (вкладки, линза).
-- Roblox не имеет Pointer Events: Pointer = InputBegan/InputEnded/InputChanged
-- для Touch и MouseButton1 (мышь и тач, отмена через UserInputState.Cancel).
local UT = Enum.UserInputType
-- мобильная компоновка: всё в одной таблице, чтобы не упереться в лимит 200 локалов
local MUI = { active = false, folded = false, orig = {}, toggles = {}, sliders = {}, fields = {},
    actions = {}, cards = {}, columns = {}, shadows = {} }
local FX = { live = {}, loop = nil, lastTouch = -math.huge }
local fxConns = {}
local SPRING_K, SPRING_C = 280, 20 -- жёсткость и демпфер: при отпускании есть лёгкий перелёт

local function spring() return { x = 0, v = 0, t = 0 } end
local function stepSpring(s, dt)
    s.v += (SPRING_K * (s.t - s.x) - SPRING_C * s.v) * dt
    s.x += s.v * dt
end
local function settled(s)
    return math.abs(s.t - s.x) < 0.001 and math.abs(s.v) < 0.01
end

-- цели на текущий кадр: удержание дышит и пульсирует, наведение чуть приподнимает
local function aim(s, t)
    if s.held then
        s.sc.t = 0.93 + 0.012 * math.sin(t * 5)
        s.gl.t = 0.75 + 0.25 * (0.5 + 0.5 * math.sin(t * 6))
        s.sh.t, s.tn.t = 1, 1
    else
        s.sc.t, s.gl.t, s.sh.t, s.tn.t = 1, 0, 0, 0
    end
end

local function render(s)
    if s.scaleObj then s.scaleObj.Scale = s.sc.x end
    local tint = math.clamp(s.tn.x, 0, 1)
    s.halo.Transparency = math.clamp(1 - 0.75 * s.gl.x, 0, 1)
    s.halo.Color = C.glass:Lerp(C.accent, tint)
    s.shine.BackgroundTransparency = math.clamp(1 - 0.12 * s.sh.x, 0, 1)
    s.shine.BackgroundColor3 = WHITE:Lerp(C.accent, tint * 0.35)
end

local function ensureLoop()
    if FX.loop then return end
    FX.loop = RunService.Heartbeat:Connect(function(dt)
        dt = math.min(dt, 1 / 30)
        local t = os.clock()
        for el, s in pairs(FX.live) do
            aim(s, t)
            stepSpring(s.sc, dt); stepSpring(s.gl, dt); stepSpring(s.sh, dt); stepSpring(s.tn, dt)
            render(s)
            if not s.held and not s.hover and settled(s.sc) and settled(s.gl) and settled(s.sh) and settled(s.tn) then
                FX.live[el] = nil
                s.sc.x, s.gl.x, s.sh.x, s.tn.x = s.sc.t, s.gl.t, s.sh.t, s.tn.t
                s.sc.v, s.gl.v, s.sh.v, s.tn.v = 0, 0, 0, 0
                render(s)
            end
        end
        if next(FX.live) == nil and FX.loop then
            FX.loop:Disconnect()
            FX.loop = nil
        end
    end)
end

local function activate(s)
    FX.live[s.el] = s
    ensureLoop()
end

-- reason: "end" (палец отпущен) или "cancel" (ушёл за зону / отмена касания)
local function release(s, reason, input)
    if not s.input then return end
    s.input, s.held = nil, false
    if s.opts.onRelease then s.opts.onRelease(input, reason or "end") end
    activate(s) -- пружина вернёт элемент в исходное состояние
end

local function touchCount()
    local n = 0
    for _, s in pairs(FX.live) do
        if s.input and s.input.UserInputType == UT.Touch then n += 1 end
    end
    return n
end

local function inside(el, p, pad)
    local a, sz = el.AbsolutePosition, el.AbsoluteSize
    return p.X >= a.X - pad and p.X <= a.X + sz.X + pad and p.Y >= a.Y - pad and p.Y <= a.Y + sz.Y + pad
end

local function beginHold(s, input)
    local kind = input.UserInputType
    if kind == UT.Touch then
        FX.lastTouch = os.clock()
    elseif os.clock() - FX.lastTouch < 0.4 then
        return -- мышь, эмулированная после касания: второй раз не запускаем
    end
    if s.input then return end -- уже удерживается другим указателем
    s.input, s.held = input, true
    s.from = input.Position
    if s.opts.onPress then s.opts.onPress(input) end
    activate(s)
end

-- отпускание работает, даже если палец ушёл с элемента
table.insert(fxConns, UserInputService.InputEnded:Connect(function(input)
    local kind = input.UserInputType
    if kind ~= UT.MouseButton1 and kind ~= UT.Touch then return end
    local touches = touchCount()
    for _, s in pairs(FX.live) do
        if s.input then
            if kind == UT.Touch then
                if s.input == input or (touches == 1 and s.input.UserInputType == UT.Touch) then release(s, "end", input) end
            elseif s.input.UserInputType == UT.MouseButton1 then
                release(s, "end", input)
            end
        end
    end
end))

-- движение с зажатой кнопкой: драг продолжается, пока указатель в зоне элемента
table.insert(fxConns, UserInputService.InputChanged:Connect(function(input)
    local kind = input.UserInputType
    if kind ~= UT.MouseMovement and kind ~= UT.Touch then return end
    local touches = kind == UT.Touch and touchCount() or 0
    for _, s in pairs(FX.live) do
        if s.held and s.input then
            local follows
            if kind == UT.MouseMovement then
                follows = s.input.UserInputType == UT.MouseButton1
            else
                follows = s.input == input or touches == 1
            end
            if follows then
                -- палец поехал по списку: это прокрутка, а не нажатие
                if kind == UT.Touch and not s.opts.zone and s.el:FindFirstAncestorOfClass("ScrollingFrame")
                    and (input.Position - s.from).Magnitude > 12 then
                    release(s, "cancel", input)
                elseif not inside(s.zone, input.Position, kind == UT.Touch and 14 or 6) then
                    release(s, "cancel", input)
                elseif s.opts.onMove then
                    s.opts.onMove(input)
                end
            end
        end
    end
end))

function FX.attach(el, opts)
    opts = opts or {}
    local r = opts.radius or 10
    local s = {
        el = el, opts = opts, zone = opts.zone or el, held = false, hover = false, input = nil,
        sc = spring(), gl = spring(), sh = spring(), tn = spring(),
    }
    local glowFrame = new("Frame", {
        Position = UDim2.fromOffset(-3, -3), Size = UDim2.new(1, 6, 1, 6),
        BackgroundTransparency = 1, BorderSizePixel = 0, ZIndex = 0,
    }, el)
    corner(glowFrame, r + 3)
    if opts.noGlow then glowFrame.Visible = false end
    s.halo = stroke(glowFrame, C.glass, 1, 3)
    s.shine = new("Frame", {
        Size = UDim2.fromScale(1, 1), BackgroundColor3 = WHITE, BackgroundTransparency = 1, BorderSizePixel = 0,
    }, el)
    corner(s.shine, r)
    if opts.scale ~= false then
        s.scaleObj = el:FindFirstChildOfClass("UIScale") or new("UIScale", {}, el)
    end

    el.MouseLeave:Connect(function()
        -- для элементов с зоной отмену делает InputChanged: драг по соседним вкладкам продолжается
        if not opts.zone and s.held and s.input and s.input.UserInputType == UT.MouseButton1 then
            release(s, "cancel")
        end
    end)
    el.InputBegan:Connect(function(input)
        local kind = input.UserInputType
        if kind ~= UT.MouseButton1 and kind ~= UT.Touch then return end
        beginHold(s, input)
    end)
    return s
end

function FX.shutdown()
    for _, c in ipairs(fxConns) do c:Disconnect() end
    table.clear(fxConns)
    if FX.loop then FX.loop:Disconnect() FX.loop = nil end
    table.clear(FX.live)
end

local function juice(b, r, fxOpts)
    local o = fxOpts or {}
    o.radius = r
    return FX.attach(b, o)
end

local function button(parent, text, x, y, w, h, bg, fg, tr, fxOpts)
    local b = new("TextButton", {
        Text = text, Position = UDim2.fromOffset(x, y), Size = UDim2.fromOffset(w, h), BorderSizePixel = 0,
        BackgroundColor3 = bg or C.glass, BackgroundTransparency = tr or (bg and 0 or 0.86),
        TextColor3 = fg or C.text, Font = FB, TextSize = 14, AutoButtonColor = false,
    }, parent)
    corner(b, 10)
    juice(b, 10, fxOpts)
    return b
end
local function input(parent, x, y, w, h, placeholder)
    local box = new("TextBox", {
        Position = UDim2.fromOffset(x, y), Size = UDim2.fromOffset(w, h), BackgroundColor3 = C.deep,
        BackgroundTransparency = 0.25, BorderSizePixel = 0, Font = FM, TextSize = 14, TextColor3 = C.text, Text = "",
        PlaceholderText = placeholder or "", PlaceholderColor3 = C.dim, ClearTextOnFocus = false,
        TextXAlignment = Enum.TextXAlignment.Left, ClipsDescendants = true,
    }, parent)
    corner(box, 8)
    new("UIPadding", { PaddingLeft = UDim.new(0, 9), PaddingRight = UDim.new(0, 9) }, box)
    local s = stroke(box, C.glass, 0.82)
    box.Focused:Connect(function() tw(s, 0.15, { Color = C.accent, Transparency = 0 }) end)
    box.FocusLost:Connect(function() tw(s, 0.2, { Color = C.glass, Transparency = 0.82 }) end)
    return box
end
local function glass(f, r)
    f.BackgroundColor3, f.BackgroundTransparency = C.glass, 0.93
    corner(f, r)
    stroke(f, C.glass, 0.86)
    return f
end

-- иконки из прямоугольников на сетке 16x16: {x, y, w, h, радиус}
local ICONS = {
    live = { { 1, 6, 3, 4, 2 }, { 6, 2, 3, 12, 2 }, { 11, 5, 3, 6, 2 } },
    parse = { { 1, 3, 14, 2, 1 }, { 3, 7, 10, 2, 1 }, { 6, 11, 4, 2, 1 } },
    io = { { 2, 4, 10, 2, 1 }, { 11, 3, 4, 4, 2 }, { 4, 10, 10, 2, 1 }, { 1, 9, 4, 4, 2 } },
    view = { { 1, 1, 6, 6, 2 }, { 9, 1, 6, 6, 3 }, { 1, 9, 6, 6, 3 }, { 9, 9, 6, 6, 2 } },
    system = { { 2, 2, 12, 3, 2 }, { 2, 7, 12, 3, 2 }, { 2, 12, 12, 3, 2 } },
}
local function drawIcon(parent, name, x, y, color)
    local parts = {}
    for _, r in ipairs(ICONS[name]) do
        local f = frame(parent, x + r[1], y + r[2], r[3], r[4], color)
        corner(f, r[5])
        table.insert(parts, f)
    end
    return parts
end
-- знак: кольцо прицела с точкой
local function drawMark(parent, x, y, size)
    local ring = frame(parent, x, y, size, size)
    corner(ring, size)
    local s = stroke(ring, C.accent, 0, 2)
    local d = math.floor(size / 4)
    local core = frame(ring, (size - d) / 2, (size - d) / 2, d, d, C.accent)
    corner(core, d)
    return s
end

---------------------------------------------------------------------
-- Окно и лаунчер
---------------------------------------------------------------------
local W, H, PAD = 600, 420, 24

assert(gethui, "[CodeSniper] executor has no gethui")
local gui = new("ScreenGui", {
    Name = game:GetService("HttpService"):GenerateGUID(false), ResetOnSpawn = false,
    ZIndexBehavior = Enum.ZIndexBehavior.Sibling, IgnoreGuiInset = true,
}, gethui())

local panelPos = UDim2.fromScale(0.5, 0.5)
local main = new("CanvasGroup", {
    AnchorPoint = Vector2.new(0.5, 0.5), Position = panelPos, Size = UDim2.fromOffset(W + PAD * 2, H + PAD * 2),
    BackgroundTransparency = 1, BorderSizePixel = 0, Visible = false,
}, gui)
local mainScale = new("UIScale", {}, main)
for i = 1, 4 do -- мягкая тень
    local s = frame(main, PAD - i * 4, PAD - i * 4 + 6, W + i * 8, H + i * 8, Color3.new(), 0.91)
    corner(s, 18 + i * 4)
    MUI.shadows[i] = s
end
local window = frame(main, PAD, PAD, W, H, C.bg, 0.04)
window.Active = true
corner(window, 18)
stroke(window, C.glass, 0.75)
local bgImage = new("ImageLabel", {
    Name = "Background", Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, BorderSizePixel = 0,
    ScaleType = Enum.ScaleType.Crop, ZIndex = 0, Visible = false,
}, window)
corner(bgImage, 18)

local ICON = 54
local icon = new("Frame", {
    Name = "Launcher", AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.new(0, 46, 0.5, 0),
    Size = UDim2.fromOffset(ICON, ICON), BackgroundColor3 = C.deep, BackgroundTransparency = 0.08,
    BorderSizePixel = 0, Active = true, ZIndex = 5,
}, gui)
corner(icon, ICON)
local iconRing = stroke(icon, C.glass, 0.6, 2)
local iconScale = new("UIScale", { Scale = 0 }, icon)
drawMark(icon, 14, 14, 26)
local iconDot = frame(icon, 40, 2, 12, 12, C.live)
iconDot.Visible = false
corner(iconDot, 12)
stroke(iconDot, C.deep, 0, 2)
FX.attach(icon, { scale = false, radius = ICON, zone = gui })

local function iconCenter()
    local sz, p = gui.AbsoluteSize, icon.Position
    return Vector2.new(p.X.Scale * sz.X + p.X.Offset, p.Y.Scale * sz.Y + p.Y.Offset)
end
local function clampIcon()
    local sz, c = gui.AbsoluteSize, iconCenter()
    local half = ICON / 2 + 2
    icon.Position = UDim2.fromOffset(math.clamp(c.X, half, sz.X - half), math.clamp(c.Y, half, sz.Y - half))
end

local fit = 1
local function refit()
    local sz = gui.AbsoluteSize
    if sz.X <= 0 then return end
    fit = math.clamp(math.min((sz.X - 12) / W, (sz.Y - 12) / H), 0.4, 1)
    if not animating then mainScale.Scale = fit end
end
refit()
uis(gui:GetPropertyChangedSignal("AbsoluteSize"), function() refit() clampIcon() end)

---------------------------------------------------------------------
-- Шапка, страницы, док-навигация
---------------------------------------------------------------------
local header = frame(window, 0, 0, W, 52)
header.Active = true
drawMark(header, 18, 16, 20)
label(header, "Code Sniper", 48, 0, 140, 52, 18, C.text, FB)

local pill = glass(frame(header, W - 196, 12, 108, 28), 14)
local dot = frame(pill, 12, 10, 8, 8, C.dim)
corner(dot, 8)
local stateLbl = label(pill, "Жду", 28, 0, 74, 28, 14, C.dim, FB)
local hideBtn = button(header, "–", W - 76, 12, 28, 28)
local closeBtn = button(header, "×", W - 42, 12, 28, 28, C.err, C.text, 0.75)

local dock = frame(window, 16, H - 54, W - 32, 42, C.deep, 0.3)
corner(dock, 14)

local TABS = { { "Эфир", "live" }, { "Разбор", "parse" }, { "Ввод", "io" }, { "Вид", "view" }, { "Система", "system" } }
local pages = {}
do
    local tabW = (W - 40) / #TABS
    local marker = frame(dock, 4, 4, tabW, 34, C.accent, 0.82)
    local markerScale = new("UIScale", {}, marker)
    local markerHalo = stroke(marker, C.accent, 1, 2)
    corner(marker, 11)
    local buttons, current = {}, 1
    local function show(i)
        local dir = i > current and 1 or -1
        local changed = i ~= current
        current = i
        for n, b in ipairs(buttons) do
            pages[n].Visible = n == i
            b.text.TextColor3 = n == i and C.text or C.sub
            for _, p in ipairs(b.icon) do p.BackgroundColor3 = n == i and C.accent or C.dim end
        end
        tw(marker, 0.3, { Position = UDim2.fromOffset(4 + (i - 1) * tabW, 4) })
        if changed then
            pages[i].Position = UDim2.fromOffset(dir * 28, 56)
            tw(pages[i], 0.25, { Position = UDim2.fromOffset(0, 56) })
        end
    end
    -- драг линзы: палец/курсор ведёт маркер, отпускание выбирает вкладку под ним
    local function tabAt(x)
        local localX = (x - dock.AbsolutePosition.X) / fit -- пиксели экрана в юниты дока
        return math.clamp(math.floor((localX - 4) / tabW) + 1, 1, #TABS), localX
    end
    local function lensFollow(input)
        local _, localX = tabAt(input.Position.X)
        marker.Position = UDim2.fromOffset(math.clamp(localX - tabW / 2, 4, dock.Size.X.Offset - 4 - tabW), 4)
    end
    local function dockFX(i)
        return {
            zone = dock,
            noGlow = true,
            onPress = function()
                tw(markerScale, 0.2, { Scale = 1.08 }, Enum.EasingStyle.Back)
                tw(markerHalo, 0.15, { Transparency = 0 })
            end,
            onMove = lensFollow,
            onRelease = function(input, reason)
                tw(markerScale, 0.35, { Scale = 1 }, Enum.EasingStyle.Back)
                tw(markerHalo, 0.35, { Transparency = 1 })
                local target = current
                if reason == "end" and input and inside(dock, input.Position, 14) then
                    target = tabAt(input.Position.X)
                end
                -- show идемпотентен: если клик тоже сработает на этой вкладке, ничего не сломается
                show(target)
            end,
        }
    end
    for i, t in ipairs(TABS) do
        local b = button(dock, "", 4 + (i - 1) * tabW, 4, tabW, 34, C.glass, C.text, 1, dockFX(i))
        buttons[i] = { icon = drawIcon(b, t[2], tabW / 2 - 34, 9, C.dim), text = label(b, t[1], tabW / 2 - 12, 0, 62, 34, 14, C.sub, FB) }
        pages[i] = frame(window, 0, 56, W, H - 118)
        b.MouseButton1Click:Connect(function() show(i) end)
    end
    show(1)

    MUI.layoutDock = function(lw, lh)
        tabW = (lw - 24) / #TABS
        MUI.set(dock, "Position", UDim2.fromOffset(8, lh - 64))
        MUI.set(dock, "Size", UDim2.fromOffset(lw - 16, 56))
        MUI.set(marker, "Size", UDim2.fromOffset(tabW, 48))
        marker.Position = UDim2.fromOffset(4 + (current - 1) * tabW, 4)
        for i, b in ipairs(buttons) do
            MUI.set(b.text.Parent, "Position", UDim2.fromOffset(4 + (i - 1) * tabW, 4))
            MUI.set(b.text.Parent, "Size", UDim2.fromOffset(tabW, 48))
            MUI.set(b.text, "Position", UDim2.fromOffset(0, 27))
            MUI.set(b.text, "Size", UDim2.fromOffset(tabW, 18))
            MUI.set(b.text, "TextSize", 12)
            MUI.set(b.text, "TextXAlignment", Enum.TextXAlignment.Center)
            local cells = ICONS[TABS[i][2]]
            for n, p in ipairs(b.icon) do
                MUI.set(p, "Position", UDim2.fromOffset(math.floor(tabW / 2 - 8) + cells[n][1], 7 + cells[n][2]))
            end
        end
    end
    MUI.deskDock = function()
        tabW = (W - 40) / #TABS
        marker.Position = UDim2.fromOffset(4 + (current - 1) * tabW, 4)
    end
    MUI.fold = function(folded)
        dock.Visible = not folded
        pages[current].Visible = not folded
    end
end

---------------------------------------------------------------------
-- Эфир: пойманный код, управление, журнал
---------------------------------------------------------------------
local homePage = pages[1]
local hero = glass(frame(homePage, 16, 2, 270, 142), 16)
local stateDot = frame(hero, 16, 18, 10, 10, C.dim)
corner(stateDot, 10)
label(hero, "Последний код", 34, 13, 200, 20, 13, C.sub)
local lastLbl = label(hero, "жду", 16, 40, 238, 44, 34, C.sub, MONO)
lastLbl.TextScaled = true
new("UITextSizeConstraint", { MaxTextSize = 34, MinTextSize = 14 }, lastLbl)
local statusText = label(hero, "Жду сообщение админа", 16, 90, 238, 34, 13, C.sub)
statusText.TextWrapped = true
local timerTrack = frame(hero, 16, 130, 238, 4, C.deep, 0.2)
corner(timerTrack, 4)
timerTrack.Visible = false
local timerFill = frame(timerTrack, 0, 0, 238, 4, C.live)
corner(timerFill, 4)

local statusKind, statusBase = "idle", "Жду сообщение админа"
local feedbackId, feedbackUntil = 0, 0
local function setStatus(kind, base)
    statusKind, statusBase = kind, base
    feedbackId += 1
    feedbackUntil = 0
    statusText.Text = base
    statusText.TextColor3 = C.sub
    local col = kind == "idle" and C.dim or (kind == "collect" and C.live or C.ok)
    dot.BackgroundColor3, stateLbl.TextColor3, stateDot.BackgroundColor3 = col, col, col
    stateLbl.Text = kind == "collect" and "Ловлю" or (kind == "ok" and "Готово" or "Жду")
    iconDot.Visible = kind ~= "idle"
    iconRing.Color = kind == "idle" and C.glass or col
end

local function feedback(message, color)
    feedbackId += 1
    local id = feedbackId
    feedbackUntil = os.clock() + 3
    statusText.Text, statusText.TextColor3 = message, color
    task.delay(3, function()
        if id == feedbackId then setStatus(statusKind, statusBase) end
    end)
end

local startBtn = button(homePage, "", 16, 154, 270, 44, C.accent, C.accentText)
startBtn.TextSize = 16
local function refreshStartBtn()
    startBtn.Text = collecting and "Остановить ловлю" or "Ловить слова"
    tw(startBtn, 0.2, { BackgroundColor3 = collecting and C.live or C.accent })
end
refreshStartBtn()

local manualBox = input(homePage, 16, 208, 184, 36, "Код вручную")
local manualBtn = button(homePage, "Ввести код", 208, 208, 78, 36)

local logCard = glass(frame(homePage, 296, 2, 288, 298), 16)
label(logCard, "Журнал", 14, 8, 200, 22, 15, C.text, FB)
local logBody = new("ScrollingFrame", {
    Position = UDim2.fromOffset(8, 36), Size = UDim2.fromOffset(272, 254), BackgroundColor3 = C.deep,
    BackgroundTransparency = 0.3, BorderSizePixel = 0, ScrollBarThickness = 3, ScrollBarImageColor3 = C.glass,
    CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.Y,
}, logCard)
corner(logBody, 10)
new("UIListLayout", { Padding = UDim.new(0, 2), SortOrder = Enum.SortOrder.LayoutOrder }, logBody)
new("UIPadding", { PaddingTop = UDim.new(0, 6), PaddingBottom = UDim.new(0, 6), PaddingLeft = UDim.new(0, 8), PaddingRight = UDim.new(0, 8) }, logBody)
logBody:GetPropertyChangedSignal("AbsoluteCanvasSize"):Connect(function()
    logBody.CanvasPosition = Vector2.new(0, math.max(0, logBody.AbsoluteCanvasSize.Y - logBody.AbsoluteWindowSize.Y))
end)

local logIndex, logEntries = 0, {}
local function log(text, color)
    logIndex += 1
    local e = label(logBody, tostring(text), 0, 0, 0, 16, 12, color or C.ok, MONO)
    e.Size = UDim2.new(1, -4, 0, 16)
    e.LayoutOrder = logIndex
    table.insert(logEntries, e)
    while #logEntries > CONFIG.LogLines do
        local old = table.remove(logEntries, 1)
        if old then old:Destroy() end
    end
end

---------------------------------------------------------------------
-- Компоненты настроек
---------------------------------------------------------------------
local refreshers = {}
local function refreshAll()
    for _, fn in ipairs(refreshers) do fn() end
end
local waitingKey = false
local modalOpen = false -- открыто окно подтверждения: ползунки не реагируют
-- уменьшенный лимит строк лога применяется сразу, а не со следующей записи
table.insert(refreshers, function()
    while #logEntries > CONFIG.LogLines do
        table.remove(logEntries, 1):Destroy()
    end
end)
local ROW = 256 -- внутренняя ширина карточки

local function columns(page)
    local scroll = new("ScrollingFrame", {
        Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, BorderSizePixel = 0, ScrollBarThickness = 3,
        ScrollBarImageColor3 = C.glass, CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.Y,
        ScrollingDirection = Enum.ScrollingDirection.Y,
    }, page)
    local out = {}
    for i, x in ipairs({ 16, 304 }) do
        local col = frame(scroll, x, 2, 280, 0)
        col.AutomaticSize = Enum.AutomaticSize.Y
        new("UIListLayout", { Padding = UDim.new(0, 10), SortOrder = Enum.SortOrder.LayoutOrder }, col)
        new("UIPadding", { PaddingBottom = UDim.new(0, 6) }, col)
        out[i] = col
    end
    table.insert(MUI.columns, { out[1], out[2] })
    return out[1], out[2], scroll
end

local cardOrder = 0
local function card(column, title)
    cardOrder += 1
    local c = glass(frame(column, 0, 0, 280, 0), 14)
    c.AutomaticSize, c.LayoutOrder = Enum.AutomaticSize.Y, cardOrder
    new("UIListLayout", { Padding = UDim.new(0, 8), SortOrder = Enum.SortOrder.LayoutOrder }, c)
    new("UIPadding", { PaddingTop = UDim.new(0, 10), PaddingBottom = UDim.new(0, 12), PaddingLeft = UDim.new(0, 12), PaddingRight = UDim.new(0, 12) }, c)
    local n = 0
    MUI.cards[c] = { column = column, rows = {} }
    local function row(h)
        n += 1
        local r = frame(c, 0, 0, ROW, h)
        r.LayoutOrder = n
        table.insert(MUI.cards[c].rows, r)
        return r
    end
    label(row(20), title, 0, 0, ROW, 20, 15, C.text, FB)
    return row
end

local function toggle(row, text, key)
    local r = row(24)
    local name = label(r, text, 0, 0, ROW - 46, 24)
    local track = button(r, "", ROW - 40, 2, 40, 20, C.deep)
    track:FindFirstChildOfClass("UICorner").CornerRadius = UDim.new(1, 0)
    local knob = frame(track, 3, 3, 14, 14, C.text)
    corner(knob, 14)
    local function show()
        local on = CONFIG[key]
        tw(track, 0.18, { BackgroundColor3 = on and C.accent or C.deep })
        tw(knob, 0.22, { Position = UDim2.fromOffset(on and (MUI.active and 27 or 23) or 3, 3), BackgroundColor3 = on and C.accentText or C.sub }, Enum.EasingStyle.Back)
    end
    if key == "AutoRedeem" and not firesignal then
        name.Text, name.TextColor3 = "Ввод недоступен: нет firesignal", C.sub
    end
    local function flip()
        if key == "AutoRedeem" and not firesignal then return end
        CONFIG[key] = not CONFIG[key]
        refreshAll()
    end
    track.MouseButton1Click:Connect(flip)
    -- на телефоне нажимается вся строка, а не только маленький переключатель
    local wide = new("TextButton", { Text = "", AutoButtonColor = false, BackgroundTransparency = 1,
        Size = UDim2.new(1, -64, 1, 0), Visible = false }, r)
    wide.MouseButton1Click:Connect(flip)
    table.insert(MUI.toggles, { r = r, name = name, track = track, knob = knob, wide = wide, show = show })
    table.insert(refreshers, show)
    show()
end

local drag -- активный ползунок: { s, input, scroll }
local sliderLive, sliderLoop = {}, nil

local function renderSlider(s)
    local a = math.clamp(s.pos, 0, 1)
    local p, g = math.clamp(s.press.x, 0, 1.2), math.clamp(s.glow.x, 0, 1)
    local off = s.disabled()
    local color = C.live:Lerp(C.accent, a)
    local th = 4 + 2 * p

    local inset, rw = s.inset or 6, s.rw or ROW
    s.track.Size = UDim2.new(1, -2 * inset, 0, th)
    s.fill.Size = UDim2.new(a, 0, 1, 0)
    s.fill.BackgroundColor3 = color
    s.fill.BackgroundTransparency = off and 0.7 or 0
    for i, gl in ipairs(s.glows) do
        gl.Size = UDim2.new(a, i * 4, 1, i * 4)
        gl.Position = UDim2.new(0, -i * 2, 0.5, 0)
        gl.BackgroundColor3 = color
        gl.BackgroundTransparency = off and 1 or math.clamp(1 - (0.10 + 0.22 * g) / i, 0, 1)
    end
    s.zone.BackgroundColor3 = color
    s.zone.BackgroundTransparency = 1 - 0.10 * g

    s.knob.Position = UDim2.new(a, 0, 0.5, 0)
    s.knobScale.Scale = math.max(0.5, 1 + 0.45 * s.press.x)
    s.knob.BackgroundColor3 = C.text:Lerp(color, 0.25 * g)
    s.knob.BackgroundTransparency = off and 0.7 or 0
    s.ring.Position = s.knob.Position
    local d = (s.ringBase or 14) + 12 * p
    s.ring.Size = UDim2.fromOffset(d, d)
    s.ring.BackgroundColor3 = color
    s.ring.BackgroundTransparency = off and 1 or math.clamp(1 - 0.35 * g, 0, 1)

    local shown = s.num
    if math.abs(shown - CONFIG[s.key]) < s.step / 2 then
        shown = CONFIG[s.key]
    else
        shown = math.floor(shown / s.step + 0.5) * s.step
    end
    local text = string.format("%g", shown)
    if not s.box:IsFocused() then s.box.Text = text end
    s.boxScale.Scale = 1 + 0.12 * math.max(0, s.pop.x)
    s.box.TextColor3 = C.text:Lerp(color, math.clamp(s.pop.x + 0.6 * p, 0, 1))

    local bs = math.max(0, s.bubbleSpring.x)
    s.bubble.Visible = bs > 0.05
    s.bubbleScale.Scale = bs
    s.bubble.Position = UDim2.fromOffset(math.clamp(inset + a * (rw - 2 * inset), 24, rw - 24), s.bubbleY or 23)
    s.bubble.BackgroundColor3 = color
    s.bubble.Text = text
end

local function stepSlider(s, dt)
    local held = drag ~= nil and drag.s == s
    local breathe = held and 0.05 * math.sin(os.clock() * 6) or 0
    s.press.t = held and (1 + breathe) or (s.hover and 0.35 or 0)
    s.glow.t = held and (0.85 + breathe * 3) or (s.hover and 0.4 or 0)
    s.bubbleSpring.t = held and 1 or 0
    stepSpring(s.press, dt); stepSpring(s.glow, dt); stepSpring(s.pop, dt); stepSpring(s.bubbleSpring, dt)

    -- экспоненциальное сглаживание: не зависит от FPS и не отстаёт при быстром драге
    local k = 1 - math.exp(-dt * (held and 24 or 14))
    local v = CONFIG[s.key]
    local a = math.clamp((v - s.minV) / (s.maxV - s.minV), 0, 1)
    s.pos += (a - s.pos) * k
    s.num += (v - s.num) * k

    if not held and not s.hover and math.abs(a - s.pos) < 0.001 and math.abs(v - s.num) < s.step / 2
        and settled(s.press) and settled(s.glow) and settled(s.pop) and settled(s.bubbleSpring) then
        s.pos, s.num = a, v
        for _, sp in ipairs({ s.press, s.glow, s.pop, s.bubbleSpring }) do sp.x, sp.v = sp.t, 0 end
        return true
    end
    return false
end

local function endDrag()
    if not drag then return end
    drag.scroll.ScrollingEnabled = true
    drag = nil
end

local function wakeSlider(s)
    sliderLive[s] = true
    if sliderLoop then return end
    sliderLoop = RunService.Heartbeat:Connect(function(dt)
        dt = math.min(dt, 1 / 30)
        -- окно скрыли посреди драга: отпускаем, чтобы прокрутка не осталась выключенной
        if drag and (not main.Visible or drag.s.disabled()) then endDrag() end
        for s in pairs(sliderLive) do
            local done = stepSlider(s, dt)
            renderSlider(s)
            if done then sliderLive[s] = nil end
        end
        if next(sliderLive) == nil then
            sliderLoop:Disconnect()
            sliderLoop = nil
        end
    end)
end
table.insert(uisConns, { Disconnect = function()
    endDrag()
    if sliderLoop then sliderLoop:Disconnect() sliderLoop = nil end
    table.clear(sliderLive)
end })

local function slider(row, text, key, minV, maxV, integer)
    local r = row(42)
    local name = label(r, text, 0, 0, ROW - 62, 22)
    local box = input(r, ROW - 56, 0, 56, 22)
    box.TextXAlignment = Enum.TextXAlignment.Center
    local hit = new("TextButton", { Text = "", AutoButtonColor = false, BackgroundTransparency = 1,
        Position = UDim2.fromOffset(0, 20), Size = UDim2.fromOffset(ROW, 22), ZIndex = 3 }, r)
    local zone = new("Frame", { Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, BorderSizePixel = 0 }, hit)
    corner(zone, 8)
    local track = new("Frame", { AnchorPoint = Vector2.new(0, 0.5), Position = UDim2.fromOffset(6, 11),
        Size = UDim2.new(1, -12, 0, 4), BackgroundColor3 = C.deep, BorderSizePixel = 0, ZIndex = 2 }, hit)
    corner(track, 4)
    local function part(zi, anchorX, anchorY)
        local f = new("Frame", { AnchorPoint = Vector2.new(anchorX, anchorY), Position = UDim2.fromScale(0, 0.5),
            BorderSizePixel = 0, ZIndex = zi }, track)
        corner(f, 20)
        return f
    end
    local glows = { part(1, 0, 0.5), part(1, 0, 0.5) }
    local fill = part(2, 0, 0.5)
    local ring = part(3, 0.5, 0.5)
    local knob = part(4, 0.5, 0.5)
    knob.Size = UDim2.fromOffset(12, 12)
    local bubble = new("TextLabel", { AnchorPoint = Vector2.new(0.5, 1), Size = UDim2.fromOffset(46, 18),
        BorderSizePixel = 0, Font = FB, TextSize = 12, TextColor3 = C.accentText, Text = "", Visible = false, ZIndex = 4 }, r)
    corner(bubble, 8)

    local start = math.clamp((CONFIG[key] - minV) / (maxV - minV), 0, 1)
    local s = {
        key = key, minV = minV, maxV = maxV, step = maxV <= 2 and 0.05 or 1,
        box = box, zone = zone, track = track, glows = glows, fill = fill, ring = ring, knob = knob, bubble = bubble,
        knobScale = new("UIScale", {}, knob), boxScale = new("UIScale", {}, box), bubbleScale = new("UIScale", {}, bubble),
        press = spring(), glow = spring(), pop = spring(), bubbleSpring = spring(),
        pos = start, num = CONFIG[key], last = CONFIG[key], hover = false,
    }
    s.disabled = function() return key == "MaxWords" and CONFIG.Progressive end

    local function show()
        if CONFIG[key] ~= s.last then
            s.last = CONFIG[key]
            s.pop.v += 9 -- толчок числового значения
        end
        local off = s.disabled()
        box.TextEditable = not off
        box.TextTransparency = off and 0.6 or 0
        name.TextColor3 = off and C.dim or C.text
        renderSlider(s)
        wakeSlider(s)
    end
    local function fromX(x)
        local a = math.clamp((x - track.AbsolutePosition.X) / math.max(1, track.AbsoluteSize.X), 0, 1)
        local v = math.floor((minV + a * (maxV - minV)) / s.step + 0.5) * s.step
        v = math.clamp(v, minV, maxV)
        if v == CONFIG[key] then return end
        CONFIG[key] = v
        refreshAll()
    end
    s.move = fromX

    table.insert(MUI.sliders, { s = s, r = r, name = name, box = box, hit = hit, track = track, knob = knob })

    hit.MouseEnter:Connect(function()
        if s.disabled() or UserInputService:GetLastInputType() == Enum.UserInputType.Touch then return end
        s.hover = true
        wakeSlider(s)
    end)
    hit.MouseLeave:Connect(function()
        s.hover = false
        wakeSlider(s)
    end)
    hit.InputBegan:Connect(function(i)
        if drag or modalOpen or s.disabled() then return end
        if i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch then
            if i.UserInputType == Enum.UserInputType.Touch then s.hover = false end
            local scroll = hit:FindFirstAncestorOfClass("ScrollingFrame")
            local function begin(x)
                MUI.pending = nil
                if drag or modalOpen or s.disabled() then return end
                scroll.ScrollingEnabled = false
                drag = { s = s, input = i, scroll = scroll }
                fromX(x)
                wakeSlider(s)
            end
            if MUI.active and i.UserInputType == Enum.UserInputType.Touch then
                -- ждём намерение: вбок или удержание = ползунок, вверх/вниз = прокрутка
                local p = { input = i, from = i.Position, begin = begin }
                MUI.pending = p
                task.delay(0.18, function()
                    if MUI.pending == p and (i.Position - p.from).Magnitude < 8 then begin(i.Position.X) end
                end)
            else
                begin(i.Position.X)
            end
        end
    end)
    box.Focused:Connect(function() box.Text = string.format("%g", CONFIG[key]) end)
    box.FocusLost:Connect(function()
        local n = tonumber((string.gsub(box.Text, ",", "."))) or CONFIG[key]
        if integer then n = math.floor(n) end
        CONFIG[key] = math.clamp(n, minV, maxV)
        refreshAll()
    end)
    table.insert(refreshers, show)
    show()
end
-- драг слушаем глобально: палец/курсор может уйти за пределы полосы
uis(UserInputService.InputChanged, function(i)
    local p = MUI.pending
    if p and i == p.input then
        local d = i.Position - p.from
        if math.abs(d.X) > 8 and math.abs(d.X) > math.abs(d.Y) then
            p.begin(i.Position.X)
        elseif math.abs(d.Y) > 8 then
            MUI.pending = nil
        end
    end
    if not drag then return end
    local mouse = drag.input.UserInputType == Enum.UserInputType.MouseButton1
    if (mouse and i.UserInputType == Enum.UserInputType.MouseMovement) or i == drag.input then
        drag.s.move(i.Position.X)
    end
end)
uis(UserInputService.InputEnded, function(i)
    local p = MUI.pending
    if p and i == p.input then
        MUI.pending = nil
        -- короткий тап по полосе ставит значение
        if (i.Position - p.from).Magnitude < 8 then p.begin(i.Position.X) end
    end
    if not drag then return end
    local mouse = drag.input.UserInputType == Enum.UserInputType.MouseButton1
    if i == drag.input or (mouse and i.UserInputType == Enum.UserInputType.MouseButton1) then
        local s = drag.s
        endDrag()
        wakeSlider(s)
    end
end)
uis(UserInputService.WindowFocusReleased, endDrag)

local function textField(row, text, key, placeholder)
    local r = row(52)
    label(r, text, 0, 0, ROW, 18, 13, C.sub)
    local box = input(r, 0, 22, ROW, 30, placeholder)
    local function show() box.Text = CONFIG[key] end
    box.FocusLost:Connect(function()
        -- фраза не может быть пустой, ссылки и списки могут
        CONFIG[key] = (box.Text == "" and key == "Trigger") and DEFAULTS[key] or box.Text
        refreshAll()
    end)
    table.insert(MUI.fields, { r = r, box = box })
    table.insert(refreshers, show)
    show()
end
local function action(row, text, bg, fg)
    local r = row(34)
    local b = button(r, text, 0, 0, ROW, 34, bg, fg)
    table.insert(MUI.actions, { r = r, b = b })
    return b
end

-- мини-карточка быстрого доступа на главной
do
    local quick = glass(frame(homePage, 16, 254, 270, 46), 14)
    local function row(h) return frame(quick, 7, 11, ROW, h) end
    toggle(row, "Вводить код сразу", "AutoRedeem")
    MUI.quick = quick
end

---------------------------------------------------------------------
-- Разбор
---------------------------------------------------------------------
do
    local left, right = columns(pages[2])
    local row = card(left, "Распознавание")
    textField(row, "Фраза перед кодом", "Trigger")
    textField(row, "Пропускать эти слова после фразы", "Ignore", "через запятую")
    textField(row, "Сообщения с этими словами не код", "Junk", "через запятую")
    slider(row, "Максимум слов в сообщении", "MaxMsgWords", 1, 100, true)
    toggle(row, "Склеивать все слова", "TakeAll")
    slider(row, "Ждать допечатку, с", "Settle", 0.05, 2)
    toggle(row, "Готовый текст читать сразу", "Instant")

    row = card(right, "Сбор частей")
    toggle(row, "Ждать код после фразы", "WaitNext")
    toggle(row, "Пробовать после каждой части", "Progressive")
    slider(row, "Частей в коде", "MaxWords", 1, 50, true)
    slider(row, "Лимит частей", "MaxParts", 1, 50, true)
    slider(row, "Ждать продолжение, с", "WaitTime", 1, 600)

    row = card(right, "Пропуск частей")
    textField(row, "Не нажимать на частях №", "SkipParts", "например 1, 2")
    slider(row, "Нажать после тишины, с", "FlushAfter", 0, 60)
end

---------------------------------------------------------------------
-- Ввод и источники
---------------------------------------------------------------------
do
    local left, right = columns(pages[3])
    local row = card(left, "Ввод кода")
    toggle(row, "Вводить код сразу", "AutoRedeem")
    toggle(row, "Ловля на всех аккаунтах", "Sync")
    slider(row, "Пауза между вводами, с", "Cooldown", 0, 60)
    slider(row, "Не повторять код, с", "Dedup", 0, 600)

    row = card(right, "Откуда читать")
    toggle(row, "ТОЛЬКО сверху (админ)", "TopOnly")
    toggle(row, "Сообщения админа (сверху)", "SrcAdmin")
    toggle(row, "Системные уведомления", "SrcSystem")
    toggle(row, "Системный чат", "SrcChat")
    toggle(row, "Другие окна (только с фразой)", "SrcOther")
end

---------------------------------------------------------------------
-- Вид: фон и окно
---------------------------------------------------------------------
do
    local left, right = columns(pages[4])
    local row = card(left, "Фон")
    textField(row, "Ссылка на картинку (png/jpg)", "BgUrl")
    textField(row, "ID картинки из Roblox", "BgId")
    slider(row, "Затемнение картинки, %", "BgDim", 0, 95, true)
    -- снимок Hubble Ultra Deep Field 2014 (NASA/ESA), Wikimedia Commons
    local SPACE = "https://upload.wikimedia.org/wikipedia/commons/thumb/6/69/NASA-HS201427a-HubbleUltraDeepField2014-20140603.jpg/960px-NASA-HS201427a-HubbleUltraDeepField2014-20140603.jpg"
    local spaceBtn = action(row, "Поставить космос (Hubble)")
    local clearBtn = action(row, "Убрать фон")
    spaceBtn.MouseButton1Click:Connect(function() CONFIG.BgUrl = SPACE refreshAll() end)
    clearBtn.MouseButton1Click:Connect(function() CONFIG.BgUrl, CONFIG.BgId = "", "" refreshAll() end)

    local loadedKey, image = "", ""
    local function show()
        bgImage.Image = image
        bgImage.Visible = image ~= ""
        bgImage.ImageTransparency = CONFIG.BgDim / 100
        dock.BackgroundTransparency = image ~= "" and 0.45 or 0.3
    end
    local function fromUrl(url)
        local asset = getcustomasset or getsynasset
        assert(asset and writefile, "нет getcustomasset / writefile")
        local body
        if request then
            local res = request({ Url = url, Method = "GET", Headers = { ["User-Agent"] = "CodeSniper/7.0" } })
            assert(res.StatusCode == 200, "HTTP " .. tostring(res.StatusCode))
            body = res.Body
        else
            body = game:HttpGet(url)
        end
        local ext = (string.sub(body, 2, 4) == "PNG" and "png") or (string.sub(body, 1, 2) == "\255\216" and "jpg")
        assert(ext, "по ссылке не png и не jpg")
        -- новое имя на каждую картинку, иначе экзекутор отдаёт старую из кэша
        local name = "sniper_bg_" .. #body .. "." .. ext
        writefile(name, body)
        return asset(name)
    end
    local function applyBg()
        local url = CONFIG.BgUrl
        local id = string.match(CONFIG.BgId, "%d+")
        local key = url ~= "" and url or (id or "")
        if key == loadedKey then show() return end
        loadedKey, image = key, ""
        show()
        task.spawn(function()
            local result = ""
            if url ~= "" then
                local ok, res = pcall(fromUrl, url)
                if ok then result = res else log("фон: " .. tostring(res), C.err) end
            elseif id then
                result = "rbxassetid://" .. id
                -- ID декали не равен ID картинки, достаём Texture
                local ok, objects = pcall(function() return game:GetObjects("rbxassetid://" .. id) end)
                if ok and objects and objects[1] and objects[1]:IsA("Decal") then
                    result = objects[1].Texture
                elseif not ok then
                    result = "rbxthumb://type=Asset&id=" .. id .. "&w=420&h=420"
                end
            end
            if loadedKey == key then image = result show() end
        end)
    end
    table.insert(refreshers, applyBg)
    applyBg()

    row = card(right, "Окно")
    local r = row(30)
    label(r, "Клавиша открытия", 0, 0, 130, 30)
    local keyBtn = button(r, "", ROW - 120, 0, 120, 30)
    local function showKey() keyBtn.Text = waitingKey and "Нажмите клавишу" or CONFIG.Key end
    keyBtn.MouseButton1Click:Connect(function()
        waitingKey = true
        showKey()
    end)
    table.insert(refreshers, showKey)
    showKey()
    MUI.keyRow = { r = r, label = r:FindFirstChildOfClass("TextLabel"), btn = keyBtn }
    toggle(row, "Анимация открытия", "Anim")
    slider(row, "Длительность анимации, с", "AnimDur", 0.05, 1)
    slider(row, "Строк в логе", "LogLines", 10, 300, true)
    toggle(row, "Показывать анонсы в логе", "Debug")
    label(row(18), "Insert тоже открывает и скрывает окно", 0, 0, ROW, 18, 12, C.dim)
end

---------------------------------------------------------------------
-- Система: файл настроек и проверка
---------------------------------------------------------------------
do
    local HttpService = game:GetService("HttpService")
    local left, right, scroll = columns(pages[5])
    local row = card(left, "Конфиг")
    local saveBtn = action(row, "Сохранить настройки", C.accent, C.accentText)
    local loadBtn = action(row, "Загрузить настройки")
    local resetBtn = action(row, "⟲  Сбросить настройки", C.err)
    resetBtn.BackgroundTransparency = 0.6
    stroke(resetBtn, C.err, 0.15, 1.5)

    row = card(right, "Диагностика")
    local testBtn = action(row, "Отправить TEST123")
    local spyBtn = action(row, "Записать тексты (60 с)")
    toggle(row, "Тест при покупке брейнрота", "BuyTest")

    local result = label(scroll, "", 16, 230, W - 32, 36, 14, C.live)
    result.TextWrapped = true

    spyBtn.MouseButton1Click:Connect(function()
        local env = getgenv and getgenv() or _G
        if env.SniperSpy then
            env.SniperSpy(60)
            result.Text = "Пишу 60 с, потом sniper_spy.txt в workspace"
        end
    end)
    local function apply(message)
        if not firesignal then CONFIG.AutoRedeem = false end
        refreshAll()
        result.Text = message
    end
    saveBtn.MouseButton1Click:Connect(function()
        if not writefile then result.Text = "Executor не умеет сохранять файлы" return end
        local ok = pcall(function() writefile(CONFIG_FILE, HttpService:JSONEncode(CONFIG)) end)
        result.Text = ok and "Настройки сохранены" or "Не удалось записать файл"
    end)
    loadBtn.MouseButton1Click:Connect(function()
        local ok, data = pcall(function() return HttpService:JSONDecode(readfile(CONFIG_FILE)) end)
        if not ok or type(data) ~= "table" then result.Text = "Сначала сохраните настройки" return end
        for key, def in pairs(DEFAULTS) do
            if type(data[key]) == type(def) then CONFIG[key] = data[key] end
        end
        apply("Настройки загружены")
    end)
    -- уведомление сверху окна
    local toast = new("TextLabel", {
        AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(0.5, 0, 0, -44), Size = UDim2.fromOffset(320, 36),
        BackgroundColor3 = C.deep, BorderSizePixel = 0, Font = FB, TextSize = 14, TextColor3 = C.text,
        Text = "", Visible = false, ZIndex = 60,
    }, window)
    corner(toast, 12)
    local toastStroke = stroke(toast, C.ok, 0.2, 1.5)
    local toastId = 0
    local function notify(text, color)
        toastId += 1
        local id = toastId
        toast.Text, toastStroke.Color, toast.Visible = text, color, true
        tw(toast, 0.35, { Position = UDim2.new(0.5, 0, 0, 10) }, Enum.EasingStyle.Back)
        task.delay(2.5, function()
            if id ~= toastId then return end
            tw(toast, 0.25, { Position = UDim2.new(0.5, 0, 0, -44) }).Completed:Connect(function()
                if id == toastId then toast.Visible = false end
            end)
        end)
    end

    -- окно подтверждения
    local shade = new("TextButton", {
        Text = "", AutoButtonColor = false, Size = UDim2.fromScale(1, 1), BackgroundColor3 = Color3.new(),
        BackgroundTransparency = 1, BorderSizePixel = 0, Visible = false, ZIndex = 50,
    }, window)
    corner(shade, 18)
    local dialog = new("CanvasGroup", {
        AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromOffset(348, 168),
        BackgroundTransparency = 1, BorderSizePixel = 0, GroupTransparency = 1,
    }, shade)
    local dialogScale = new("UIScale", { Scale = 0.85 }, dialog)
    local body = frame(dialog, 4, 4, 340, 160, C.bg, 0)
    body.Active = true
    corner(body, 16)
    stroke(body, C.glass, 0.6)
    label(body, "Сброс настроек", 18, 14, 304, 22, 17, C.text, FB)
    local question = label(body, "Вы действительно хотите сбросить все настройки до исходных?", 18, 42, 304, 44, 14, C.sub)
    question.TextWrapped = true
    question.TextTruncate = Enum.TextTruncate.None
    local noBtn = button(body, "Отмена", 18, 106, 146, 38)
    local yesBtn = button(body, "Сбросить", 176, 106, 146, 38, C.err, C.text)

    local dialogId = 0
    local function openDialog()
        dialogId += 1
        modalOpen, waitingKey = true, false
        endDrag()
        shade.Visible = true
        tw(shade, 0.2, { BackgroundTransparency = 0.4 })
        tw(dialog, 0.2, { GroupTransparency = 0 })
        tw(dialogScale, 0.35, { Scale = 1 }, Enum.EasingStyle.Back)
    end
    local function closeDialog()
        dialogId += 1
        local id = dialogId
        modalOpen = false
        tw(dialog, 0.15, { GroupTransparency = 1 })
        tw(dialogScale, 0.15, { Scale = 0.9 })
        tw(shade, 0.18, { BackgroundTransparency = 1 }).Completed:Connect(function()
            if id == dialogId then shade.Visible = false end
        end)
    end

    MUI.result, MUI.toast = result, toast
    MUI.dialog = { frame = dialog, body = body, question = question, no = noBtn, yes = yesBtn }

    resetBtn.MouseButton1Click:Connect(openDialog)
    noBtn.MouseButton1Click:Connect(closeDialog)
    yesBtn.MouseButton1Click:Connect(function()
        if not modalOpen then return end
        for key, def in pairs(DEFAULTS) do CONFIG[key] = def end
        apply("Стандартные настройки возвращены")
        local saved = saveConfig()
        closeDialog()
        if saved then
            notify("✓  Настройки сброшены", C.ok)
        else
            notify("Сброшено, но файл не записан", C.warn)
        end
    end)
    testBtn.MouseButton1Click:Connect(function()
        local env = getgenv and getgenv() or _G
        if env.SniperTest then
            env.SniperTest(CONFIG.Trigger .. " TEST123")
            result.Text = "Отправлено. Ответ смотрите во вкладке «Эфир»"
        end
    end)
end

---------------------------------------------------------------------
-- Открытие/закрытие: окно вылетает из лаунчера и втягивается обратно
---------------------------------------------------------------------
local function collapsed()
    local c = iconCenter()
    return { Position = UDim2.fromOffset(c.X, c.Y), GroupTransparency = 1 }
end

local function openPanel()
    if animating or isOpen then return end
    main.Visible = true
    if not CONFIG.Anim then
        main.Position, main.GroupTransparency, mainScale.Scale, isOpen = panelPos, 0, fit, true
        return
    end
    animating = true
    local from = collapsed()
    main.Position, main.GroupTransparency, mainScale.Scale = from.Position, 1, fit * 0.15
    tw(mainScale, CONFIG.AnimDur * 1.3, { Scale = fit }, Enum.EasingStyle.Back)
    tw(main, CONFIG.AnimDur * 1.3, { Position = panelPos, GroupTransparency = 0 }).Completed:Connect(function()
        isOpen, animating = true, false
        mainScale.Scale = fit
    end)
end

local function closePanel()
    if animating or not isOpen then return end
    panelPos = main.Position
    if not CONFIG.Anim then
        main.Visible, isOpen = false, false
        return
    end
    animating = true
    tw(mainScale, CONFIG.AnimDur, { Scale = fit * 0.15 }, Enum.EasingStyle.Quart, Enum.EasingDirection.In)
    tw(main, CONFIG.AnimDur, collapsed(), Enum.EasingStyle.Quart, Enum.EasingDirection.In).Completed:Connect(function()
        main.Visible = false
        isOpen, animating = false, false
    end)
end

local function togglePanel()
    if isOpen then closePanel() else openPanel() end
end

hideBtn.MouseButton1Click:Connect(closePanel)
uis(UserInputService.InputBegan, function(input, processed)
    if waitingKey and input.UserInputType == Enum.UserInputType.Keyboard then
        waitingKey = false
        CONFIG.Key = input.KeyCode.Name
        refreshAll()
        return
    end
    if not processed and (input.KeyCode.Name == CONFIG.Key or input.KeyCode == Enum.KeyCode.Insert) then togglePanel() end
end)

---------------------------------------------------------------------
-- Лаунчер: перетаскивание, клик, наведение
---------------------------------------------------------------------
do
    local down, moved, hovering = false, false, false
    local dragStart, startPos
    local function updateScale()
        tw(iconScale, 0.14, { Scale = down and 0.9 or (hovering and 1.1 or 1) })
    end
    icon.MouseEnter:Connect(function()
        if UserInputService:GetLastInputType() == Enum.UserInputType.Touch then return end
        hovering = true updateScale()
    end)
    icon.MouseLeave:Connect(function() hovering = false updateScale() end)
    icon.InputBegan:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
            down, moved, dragStart, startPos = true, false, input.Position, icon.Position
            updateScale()
        end
    end)
    uis(UserInputService.InputChanged, function(input)
        if down and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
            local d = input.Position - dragStart
            if d.Magnitude > 6 then moved = true end
            if moved then
                icon.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + d.X, startPos.Y.Scale, startPos.Y.Offset + d.Y)
            end
        end
    end)
    uis(UserInputService.InputEnded, function(input)
        if down and (input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch) then
            down = false
            updateScale()
            if moved then clampIcon() else togglePanel() end
        end
    end)
end

---------------------------------------------------------------------
-- Перетаскивание окна за шапку
---------------------------------------------------------------------
do
    local dragging, dragStart, startPos
    header.InputBegan:Connect(function(input)
        if animating then return end
        if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
            dragging, dragStart, startPos = true, input.Position, main.Position
        end
    end)
    uis(UserInputService.InputChanged, function(input)
        if dragging and not animating and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
            local d, sz = input.Position - dragStart, gui.AbsoluteSize
            -- шапка всегда остаётся в пределах экрана
            local x = math.clamp(startPos.X.Scale * sz.X + startPos.X.Offset + d.X, 60, sz.X - 60)
            local y = math.clamp(startPos.Y.Scale * sz.Y + startPos.Y.Offset + d.Y, H * fit / 2, sz.Y + H * fit / 2 - 52)
            if MUI.active then
                local hw, hh = window.Size.X.Offset * fit / 2, window.Size.Y.Offset * fit / 2
                x = math.clamp(startPos.X.Scale * sz.X + startPos.X.Offset + d.X, hw, math.max(hw, sz.X - hw))
                y = math.clamp(startPos.Y.Scale * sz.Y + startPos.Y.Offset + d.Y, hh, math.max(hh, sz.Y - hh))
            end
            main.Position = UDim2.fromOffset(x, y)
            panelPos = main.Position
        end
    end)
    uis(UserInputService.InputEnded, function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
            dragging = false
        end
    end)
end

---------------------------------------------------------------------
-- Mobile UI: те же инстансы и обработчики, другая компоновка.
-- Desktop-значения запоминаются при первом изменении и возвращаются как были.
---------------------------------------------------------------------
do
    local GuiService = game:GetService("GuiService")
    local v2, sz2 = UDim2.fromOffset, UDim2.fromOffset
    local deskRefit = refit

    function MUI.set(o, prop, value)
        local saved = MUI.orig[o]
        if not saved then saved = {} MUI.orig[o] = saved end
        if saved[prop] == nil then saved[prop] = o[prop] end
        o[prop] = value
    end
    local set = MUI.set
    local function box(o, x, y, w, h)
        set(o, "Position", v2(x, y))
        set(o, "Size", sz2(w, h))
    end

    local homeScroll = new("ScrollingFrame", {
        Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, BorderSizePixel = 0, ScrollBarThickness = 3,
        ScrollBarImageColor3 = C.glass, CanvasSize = UDim2.new(), ScrollingDirection = Enum.ScrollingDirection.Y,
        Visible = false,
    }, homePage)
    local foldBtn = button(header, "▲", 0, 6, 40, 40)
    foldBtn.Visible = false

    local function layoutHome(lw, two)
        set(homeScroll, "Visible", true)
        for _, o in ipairs({ hero, startBtn, manualBox, manualBtn, MUI.quick, logCard }) do
            set(o, "Parent", homeScroll)
        end
        local cw = two and math.floor((lw - 36) / 2) or lw - 24
        box(hero, 12, 2, cw, 142)
        set(lastLbl, "Size", sz2(cw - 32, 44))
        set(statusText, "Size", sz2(cw - 32, 34))
        set(timerTrack, "Size", sz2(cw - 32, 4))
        box(startBtn, 12, 154, cw, 52)
        box(manualBox, 12, 216, cw - 118, 46)
        set(manualBox, "TextSize", 16)
        box(manualBtn, 12 + cw - 108, 216, 108, 46)
        box(MUI.quick, 12, 272, cw, 64)
        local lx, ly = 12, 346
        if two then lx, ly = 24 + cw, 2 end
        local lh = two and 334 or 280
        box(logCard, lx, ly, cw, lh)
        box(logBody, 8, 36, cw - 16, lh - 44)
        set(homeScroll, "CanvasSize", sz2(0, ly + lh + 10))
    end

    local function layoutSettings(lw, two)
        local cw = two and math.floor((lw - 36) / 2) or lw - 24
        local rw = cw - 24
        for _, pair in ipairs(MUI.columns) do
            box(pair[1], 12, 2, cw, 0)
            box(pair[2], two and 24 + cw or 12, 2, cw, 0)
        end
        for c, info in pairs(MUI.cards) do
            local target = info.column
            if not two then
                for _, pair in ipairs(MUI.columns) do
                    if pair[2] == info.column then target = pair[1] end
                end
            end
            set(c, "Parent", target)
            set(c, "Size", sz2(cw, 0))
            for _, r in ipairs(info.rows) do
                set(r, "Size", sz2(rw, r.Size.Y.Offset))
                local title = r:FindFirstChildOfClass("TextLabel")
                if title and title.Size.Y.Offset <= 20 then set(title, "Size", sz2(rw, title.Size.Y.Offset)) end
            end
        end

        -- строка быстрого доступа на главной живёт вне карточек
        local quickW = (two and math.floor((lw - 36) / 2) or lw - 24) - 24
        for _, t in ipairs(MUI.toggles) do
            local quick = t.r.Parent == MUI.quick
            local w = quick and quickW or rw
            if quick then set(t.r, "Position", v2(12, 10)) end
            set(t.r, "Size", sz2(w, 44))
            set(t.name, "Size", sz2(w - 62, 44))
            set(t.name, "TextWrapped", true)
            set(t.name, "TextSize", 15)
            box(t.track, w - 52, 8, 52, 28)
            set(t.knob, "Size", sz2(22, 22))
            set(t.wide, "Visible", true)
            t.show()
        end
        for _, f in ipairs(MUI.fields) do
            set(f.r, "Size", sz2(rw, 66))
            set(f.box, "Size", sz2(rw, 42))
            set(f.box, "TextSize", 16)
        end
        for _, a in ipairs(MUI.actions) do
            set(a.r, "Size", sz2(rw, 46))
            set(a.b, "Size", sz2(rw, 46))
            set(a.b, "TextSize", 15)
        end
        local k = MUI.keyRow
        set(k.r, "Size", sz2(rw, 44))
        set(k.label, "Size", sz2(rw - 150, 44))
        box(k.btn, rw - 140, 0, 140, 44)

        for _, x in ipairs(MUI.sliders) do
            set(x.r, "Size", sz2(rw, 80))
            set(x.name, "Size", sz2(rw - 76, 32))
            set(x.name, "TextWrapped", true)
            box(x.box, rw - 68, 0, 68, 32)
            set(x.box, "TextSize", 16)
            box(x.hit, 0, 36, rw, 44)
            set(x.track, "Position", v2(12, 22))
            set(x.knob, "Size", sz2(24, 24))
            x.s.rw, x.s.inset, x.s.ringBase, x.s.bubbleY = rw, 12, 28, 34
            renderSlider(x.s)
        end

        -- подсказка результата диагностики идёт в поток колонки, а не поверх карточек
        set(MUI.result, "Parent", MUI.columns[#MUI.columns][1])
        set(MUI.result, "Size", sz2(cw, 40))
        set(MUI.result, "LayoutOrder", 999)
    end

    local function layoutMobile(screen)
        local insetTop = math.max(GuiService:GetGuiInset().Y, 8)
        local keyboard = UserInputService.OnScreenKeyboardVisible and UserInputService.OnScreenKeyboardSize.Y or 0
        local availW, availH = screen.X - 12, screen.Y - insetTop - 8 - keyboard
        local k = math.min(availW / 340, availH / 300)
        local scale = k < 1 and math.max(k, 0.55) or (math.min(screen.X, screen.Y) >= 700 and 1.2 or 1)
        local landscape = screen.X > screen.Y
        local lw = math.floor(math.min(availW / scale, landscape and 720 or 480))
        local lh = math.floor(math.min(availH / scale, 800))
        local two = lw >= 600
        local wh = MUI.folded and 52 or lh

        MUI.active = true
        fit = scale
        mainScale.Scale = scale

        set(main, "Size", sz2(lw + PAD * 2, wh + PAD * 2))
        set(window, "Size", sz2(lw, wh))
        for i, s in ipairs(MUI.shadows) do set(s, "Size", sz2(lw + i * 8, wh + i * 8)) end

        set(header, "Size", sz2(lw, 52))
        box(closeBtn, lw - 46, 6, 40, 40)
        box(hideBtn, lw - 92, 6, 40, 40)
        foldBtn.Position = v2(lw - 138, 6)
        foldBtn.Text = MUI.folded and "▼" or "▲"
        set(foldBtn, "Visible", true)
        local compact = lw < 440
        local pw = compact and 28 or 100
        box(pill, lw - 146 - pw, 12, pw, 28)
        set(stateLbl, "Visible", not compact)

        for _, page in ipairs(pages) do set(page, "Size", sz2(lw, lh - 128)) end
        MUI.layoutDock(lw, lh)
        layoutHome(lw, two)
        layoutSettings(lw, two)

        set(MUI.toast, "Size", sz2(math.min(320, lw - 24), 40))
        local d, dw = MUI.dialog, math.min(348, lw - 16)
        set(d.frame, "Size", sz2(dw, 180))
        set(d.body, "Size", sz2(dw - 8, 172))
        set(d.question, "Size", sz2(dw - 44, 48))
        local bw = math.floor((dw - 56) / 2)
        box(d.no, 18, 112, bw, 46)
        box(d.yes, 30 + bw, 112, bw, 46)

        MUI.fold(MUI.folded)

        panelPos = UDim2.new(0.5, 0, 0, insetTop + wh * scale / 2)
        if not MUI.folded then panelPos = UDim2.new(0.5, 0, 0, insetTop + availH / 2) end
        if isOpen then main.Position = panelPos end
    end

    local function restore()
        MUI.active, MUI.folded, MUI.pending = false, false, nil
        for o, saved in pairs(MUI.orig) do
            for prop, value in pairs(saved) do o[prop] = value end
        end
        table.clear(MUI.orig)
        for _, x in ipairs(MUI.sliders) do
            x.s.rw, x.s.inset, x.s.ringBase, x.s.bubbleY = nil, nil, nil, nil
            renderSlider(x.s)
        end
        for _, t in ipairs(MUI.toggles) do t.show() end
        MUI.deskDock()
        MUI.fold(false)
        panelPos = UDim2.fromScale(0.5, 0.5)
        if isOpen then main.Position = panelPos end
    end

    local retry = false
    refit = function()
        local screen = gui.AbsoluteSize
        if screen.X <= 0 then return end
        if animating then
            if not retry then
                retry = true
                task.delay(0.2, function() retry = false if gui.Parent then refit() end end)
            end
            return
        end
        local touchOnly = UserInputService.TouchEnabled and not UserInputService.MouseEnabled
        endDrag()
        if touchOnly or screen.X < W + 40 or screen.Y < H + 20 then
            layoutMobile(screen)
        else
            if MUI.active then restore() end
            deskRefit()
        end
        icon.Visible = not (MUI.active and main.Visible)
    end

    foldBtn.MouseButton1Click:Connect(function()
        MUI.folded = not MUI.folded
        refit()
    end)
    uis(main:GetPropertyChangedSignal("Visible"), function()
        icon.Visible = not (MUI.active and main.Visible)
    end)
    -- клавиатура телефона: окно сжимается, активное поле прокручивается в видимую зону
    uis(UserInputService:GetPropertyChangedSignal("OnScreenKeyboardVisible"), function()
        if not MUI.active then return end
        refit()
        task.wait(0.1)
        local focused = UserInputService:GetFocusedTextBox()
        if not (focused and focused:IsDescendantOf(gui)) then return end
        local sf = focused:FindFirstAncestorOfClass("ScrollingFrame")
        if not sf then return end
        local over = focused.AbsolutePosition.Y + focused.AbsoluteSize.Y - (sf.AbsolutePosition.Y + sf.AbsoluteSize.Y)
        if over > 0 then sf.CanvasPosition += Vector2.new(0, over + 12) end
    end)

    refit()
end

-- таймер сбора: полоса и секунды
task.spawn(function()
    while gui.Parent do
        local timed = collecting and not manualMode and statusKind == "collect"
        timerTrack.Visible = timed
        if timed then
            local left = math.max(0, deadline - os.clock())
            timerFill.Size = UDim2.new(math.clamp(left / CONFIG.WaitTime, 0, 1), 0, 1, 0)
            if os.clock() >= feedbackUntil then
                statusText.Text = statusBase .. "  (" .. math.ceil(left) .. " с)"
            end
        end
        task.wait(0.1)
    end
end)

---------------------------------------------------------------------
-- Ввод кода
---------------------------------------------------------------------
local lastCode, lastCodeTime, lastAnyTime = nil, -math.huge, -math.huge
local seenAt -- когда пришёл текст, из которого сейчас берём код

local function redeem(code, source, force)
    local box, confirm = codesUi()
    if not (firesignal and box and confirm) then
        warn("[sniper] окно Codes / firesignal недоступны")
        feedback(firesignal and "Не вижу окно кодов в игре" or "Нет firesignal, ввести не могу", C.err)
        log("Окно Codes / firesignal недоступны", C.err)
        return
    end
    local now = os.clock()
    if not force then
        if now - lastAnyTime < CONFIG.Cooldown then return end
        if code == lastCode and now - lastCodeTime < CONFIG.Dedup then return end
    end
    lastCode, lastCodeTime, lastAnyTime = code, now, now

    box.Text = code
    local ok, err = pcall(press, confirm)
    local ms = seenAt and string.format(" за %d мс", (os.clock() - seenAt) * 1000) or ""
    lastLbl.Text, lastLbl.TextColor3, stateDot.BackgroundColor3 = code, C.text, C.ok
    if ok then
        print("[sniper] отправка:", code)
        feedback("Отправил в игру", C.ok)
        log("Отправка: " .. code .. (source and (" (" .. source .. ")") or "") .. ms, C.info)
    else
        warn("[sniper] ошибка:", err)
        feedback("Не получилось нажать Confirm, см. F9", C.err)
        log("Ошибка: " .. tostring(err), C.err)
    end
end

local function submitManual()
    local code = cleanCode(manualBox.Text)
    if not code then feedback("Сначала введите код", C.warn) return end
    manualBox.Text = ""
    redeem(code, "вручную", true)
end
manualBtn.MouseButton1Click:Connect(submitManual)
manualBox.FocusLost:Connect(function(enter) if enter then submitManual() end end)

---------------------------------------------------------------------
-- Сбор частей
---------------------------------------------------------------------
local function stopCollecting(reason, color)
    if collecting and reason then log(reason, color or C.warn) end
    local was = collecting
    collecting = false
    manualMode = false
    collected = {}
    collectId += 1
    refreshStartBtn()
    if was and statusKind == "collect" then setStatus("idle", "Жду сообщение админа") end
end

local function armTimeout()
    collectId += 1
    deadline = os.clock() + CONFIG.WaitTime
    if manualMode then return end
    local id = collectId
    task.delay(CONFIG.WaitTime, function()
        if collecting and collectId == id then
            stopCollecting("время ожидания истекло")
        end
    end)
end

local flushId = 0

local function startCollecting(manual)
    flushId += 1
    collecting = true
    manualMode = manual
    collected = {}
    armTimeout()
    refreshStartBtn()
    setStatus("collect", manual and "Жду слова админа…" or "Жду продолжение…")
end

local function tryCollected(source)
    redeem(table.concat(collected), source, true)
end

local function isSkipped(n)
    for num in string.gmatch(CONFIG.SkipParts, "%d+") do
        if tonumber(num) == n then return true end
    end
    return false
end

-- вписать в поле игры без нажатия Confirm
local function fillOnly(code, n)
    local box = codesUi()
    if box then box.Text = code end
    lastLbl.Text, lastLbl.TextColor3, stateDot.BackgroundColor3 = code, C.text, C.warn
    feedback("Вписал, не нажимаю (часть " .. n .. ")", C.warn)
    print("[sniper] вписано без отправки:", code)
    if CONFIG.FlushAfter > 0 then
        local id = flushId
        task.delay(CONFIG.FlushAfter, function()
            if id == flushId and gui.Parent then redeem(code, "после паузы", true) end
        end)
    end
end

local function addPart(word, source)
    flushId += 1
    table.insert(collected, word)
    armTimeout()
    local n = #collected
    local joined = table.concat(collected)

    if CONFIG.Progressive then
        local skipped = isSkipped(n)
        if CONFIG.AutoRedeem and not skipped then tryCollected(source or ("часть " .. n)) end
        setStatus("collect", "Сбор: " .. table.concat(collected, " + ") .. " = " .. joined .. " (часть " .. n .. ")")
        if CONFIG.AutoRedeem and skipped then fillOnly(joined, n) end
        log("часть " .. n .. ": " .. word .. "  =  " .. joined, C.part)
        if n >= CONFIG.MaxParts then stopCollecting("лимит частей (" .. CONFIG.MaxParts .. ")") end
    else
        if n >= CONFIG.MaxWords then
            collecting = false
            manualMode = false
            collected = {}
            collectId += 1
            refreshStartBtn()
            setStatus("idle", "Жду сообщение админа")
            if CONFIG.AutoRedeem then redeem(joined, "сбор анонсов") end
            log("часть " .. n .. "/" .. CONFIG.MaxWords .. ": " .. word, C.part)
            log("найден: " .. joined, C.yellow)
        else
            setStatus("collect", "Сбор: часть " .. n .. "/" .. CONFIG.MaxWords)
            log("часть " .. n .. "/" .. CONFIG.MaxWords .. ": " .. word, C.part)
        end
    end
end

-- синхронизация кнопки между окнами через общий workspace экзекутора
local SYNC_FILE = "codesniper_sync.json"
local Http = game:GetService("HttpService")
local myId = Http:GenerateGUID(false)

local function readSync()
    local ok, data = pcall(function() return Http:JSONDecode(readfile(SYNC_FILE)) end)
    return ok and type(data) == "table" and data or nil
end

local function sendSync(cmd)
    if not (CONFIG.Sync and writefile) then return end
    local ok, err = pcall(function()
        writefile(SYNC_FILE, Http:JSONEncode({ id = Http:GenerateGUID(false), from = myId, cmd = cmd, t = os.time() }))
    end)
    if not ok then log("синхронизация: " .. tostring(err), C.err) end
end

local function setCatching(on, reason)
    if on == collecting then return end
    if on then
        startCollecting(true)
        log("жду слова (" .. reason .. ")", C.yellow)
    else
        flushId += 1
        stopCollecting("сбор остановлен (" .. reason .. ")", C.yellow)
    end
end

startBtn.MouseButton1Click:Connect(function()
    local on = not collecting
    sendSync(on and "start" or "stop")
    setCatching(on, "кнопка")
end)

if readfile and writefile then
    local first = readSync()
    local seen = first and first.id
    task.spawn(function()
        while gui.Parent do
            if CONFIG.Sync then
                local data = readSync()
                if data and data.id ~= seen then
                    seen = data.id
                    if data.from ~= myId and os.time() - (tonumber(data.t) or 0) <= 5 then
                        setCatching(data.cmd == "start", "другой аккаунт")
                    end
                end
            end
            task.wait(0.1)
        end
    end)
end

---------------------------------------------------------------------
-- Обработка анонсов
---------------------------------------------------------------------
local conns = {}
local function track(c) table.insert(conns, c) end

local function partFrom(clean, useIgnore)
    local low = string.lower(clean)
    for _, word in ipairs(listOf(CONFIG.Junk)) do
        if string.find(low, word, 1, true) then return nil, "junk: " .. word end
    end
    local body = bodyOf(clean)
    local _, count = string.gsub(body, "%S+", "")
    if count > CONFIG.MaxMsgWords then return nil, "слов " .. count .. " > " .. CONFIG.MaxMsgWords end
    local words = wordsOf(body, useIgnore)
    if #words == 0 then return nil, "нет латиницы/цифр" end
    if CONFIG.TakeAll then return table.concat(words) end
    return words[#words]
end

local function takePart(clean, useIgnore)
    local w, why = partFrom(clean, useIgnore)
    if w then
        addPart(w)
    else
        print("[sniper] пропуск (" .. why .. "):", clean)
        log("пропуск (" .. why .. "): " .. clean, C.dim)
    end
end

local function hasTriggerIn(clean)
    local trig = string.lower(CONFIG.Trigger)
    return trig ~= "" and string.find(string.lower(clean), trig, 1, true) ~= nil
end

local function handle(clean)
    -- «Начать сразу»: Ignore не применяется, триггер не сбрасывает сбор
    if collecting and manualMode then
        takePart(clean, false)
        return
    end

    if hasTriggerIn(clean) then
        local code = extractAfterTrigger(clean)
        if code then
            print("[sniper] КОД:", code)
            if CONFIG.Progressive then
                startCollecting(false)
                log("найден: " .. code, C.yellow)
                addPart(code, "анонс")
            else
                if CONFIG.AutoRedeem then redeem(code, "анонс") end
                stopCollecting()
                log("найден: " .. code, C.yellow)
            end
        elseif CONFIG.WaitNext then
            print("[sniper] триггер без кода, жду части")
            startCollecting(false)
            log(CONFIG.Progressive and "триггер без кода: жду части…"
                or ("жду " .. CONFIG.MaxWords .. " анонс(ов) с кодом…"), C.yellow)
        end
        return
    end

    if collecting then takePart(clean, true) end
end

local recent = {}
local function feed(source, text)
    if CONFIG.TopOnly and source ~= "admin" then return end
    -- локальное сообщение о реконнекте тоже приходит сверху
    if source == "admin" and string.find(string.lower(text), "you have been rejoined", 1, true) then return end
    if not gui.Parent then return end
    local clean = stripTags(text)
    if not string.find(clean, "%S") then return end
    local now = os.clock()
    if recent[clean] and now - recent[clean] < 0.6 then return end
    recent[clean] = now

    task.defer(print, "[sniper] анонс (" .. source .. "):", clean)
    if CONFIG.Debug then log("анонс: " .. clean, C.dim) end
    handle(clean)
end

-- локальные сообщения игры (магазины, трейды, прыжки): красный/зелёный тост и пара фиксированных фраз
local NOISE = { "jumps left:", "place the egg in your base!", "you have been rejoined" }
local function isNoise(raw)
    local low = string.lower(raw)
    if string.find(low, "#fa0103", 1, true) or string.find(low, "#92ff67", 1, true) then return true end
    local clean = stripTags(low)
    for _, head in ipairs(NOISE) do
        if string.sub(clean, 1, #head) == head then return true end
    end
    return false
end

-- анонсы сервера прямо из ремоута NotificationController: целиком и раньше интерфейса.
-- Пока ремоут по каналу молчит, канал читается из лейблов, как раньше.
local remoteSeen = {}
do
    local function onNotify(...)
        local args = table.pack(...)
        local text, top = nil, false
        for i = 1, args.n do
            local a = args[i]
            if a == "Top" then top = true
            elseif not text and type(a) == "string" then text = a end
        end
        if CONFIG.Debug then print("[sniper] ремоут:", ...) end
        if not text or not string.find(text, "%S") then return end
        local channel = top and "admin" or "system"
        remoteSeen[channel] = true
        if top and not CONFIG.SrcAdmin then return end
        if not top and (not CONFIG.SrcSystem or isNoise(text)) then return end
        seenAt = os.clock()
        feed(channel, text)
        seenAt = nil
    end

    local hooked = false
    if getconnections then
        for _, r in ipairs(game:GetService("ReplicatedStorage"):GetDescendants()) do
            if r:IsA("RemoteEvent") then
                local ok, list = pcall(getconnections, r.OnClientEvent)
                for _, c in ipairs(ok and list or {}) do
                    local found, src = pcall(function() return debug.info(c.Function, "s") end)
                    if found and src and string.find(src, "Controllers.NotificationController", 1, true) then
                        track(r.OnClientEvent:Connect(onNotify))
                        hooked = true
                        break
                    end
                end
            end
            if hooked then break end
        end
    end
    log(hooked and "анонсы: ремоут подключён" or "анонсы: ремоут не найден, читаю интерфейс", hooked and C.ok or C.warn)
end

local function hookLabel(v, isNew)
    if not v:IsA("TextLabel") or v:FindFirstAncestor("Codes") then return end
    local isAdmin = v:FindFirstAncestor("TopNotification") ~= nil
    local isSystem = not isAdmin and v:FindFirstAncestor("Notification") ~= nil
    local source = isAdmin and "admin" or (isSystem and "system" or v:GetFullName())
    local pending, token, since = nil, 0, 0
    local sent, sentAt, typing = nil, 0, false

    local function flush()
        local text = pending
        pending = nil
        if not text then return end
        sent, sentAt = text, os.clock()
        seenAt = since
        if isAdmin then
            if CONFIG.SrcAdmin and not remoteSeen.admin then feed(source, text) end
        elseif isSystem then
            if CONFIG.SrcSystem and not remoteSeen.system then feed(source, text) end
        elseif CONFIG.SrcOther and hasTriggerIn(text) then
            feed(source, text)
        end
        seenAt = nil
    end

    -- готовый текст уходит сразу; лейбл, пойманный на печати по буквам, дальше ждёт Settle
    local function read()
        if isSystem and isNoise(v.Text) then return end
        local text = stripTags(v.Text)
        local now = os.clock()
        if sent and now - sentAt < 1 and #text > #sent and string.sub(text, 1, #sent) == sent then typing = true end
        token += 1
        local mine = token
        if string.find(text, "%S") then
            if pending and string.sub(text, 1, #pending) ~= pending then flush() end
            local fresh = pending == nil
            if fresh then since = now end
            pending = text
            if fresh and CONFIG.Instant and not typing and (utf8.len(text) or 0) >= 3 then
                flush()
                return
            end
        end
        task.delay(CONFIG.Settle, function()
            if mine == token then flush() end
        end)
    end
    track(v:GetPropertyChangedSignal("Text"):Connect(read))
    if isNew then task.defer(read) end
end

for _, v in ipairs(playerGui:GetDescendants()) do hookLabel(v, false) end
track(playerGui.DescendantAdded:Connect(function(v) hookLabel(v, true) end))
track(TextChatService.MessageReceived:Connect(function(msg)
    if not CONFIG.SrcChat or msg.TextSource then return end
    local text = stripTags(msg.Text)
    if (collecting and manualMode) or hasTriggerIn(text) then feed("chat", text) end
end))

-- самопроверка: поддельный анонс проходит весь путь до кнопки Confirm
env.SniperTest = function(text)
    local root = playerGui:FindFirstChild("TopNotification")
    local holder = root and root:FindFirstChild("TopNotification")
    if not holder then warn("[sniper] нет PlayerGui.TopNotification.TopNotification") return end
    local fake = Instance.new("TextLabel")
    fake.Name = "SniperTest"
    fake.Size = UDim2.fromOffset(300, 30)
    fake.Text = text or "code is: TEST123"
    local wasCollecting = collecting
    fake.Parent = holder
    task.delay(math.max(2, CONFIG.Settle + 1), function()
        fake:Destroy()
        -- тест не должен обрывать уже идущий сбор
        if not wasCollecting then stopCollecting() end
    end)
end

-- диагностика: пишет каждый изменившийся текст с полным путём
local spying = false
env.SniperSpy = function(seconds)
    if spying then return end
    spying = true
    seconds = seconds or 60
    local lines, spyConns, t0 = {}, {}, os.clock()
    local function add(path, text)
        if #lines >= 5000 or not string.find(text, "%S") then return end
        table.insert(lines, string.format("%.2f | %s | %s", os.clock() - t0, path, text))
    end
    local function watch(v, isNew)
        if not (v:IsA("TextLabel") or v:IsA("TextButton") or v:IsA("TextBox")) then return end
        local c = v:GetPropertyChangedSignal("Text"):Connect(function() add(v:GetFullName(), v.Text) end)
        table.insert(spyConns, c)
        track(c)
        if isNew then task.defer(function() add(v:GetFullName() .. " (new)", v.Text) end) end
    end
    for _, root in ipairs({ playerGui, workspace }) do
        for _, v in ipairs(root:GetDescendants()) do watch(v, false) end
        local c = root.DescendantAdded:Connect(function(v) watch(v, true) end)
        table.insert(spyConns, c)
        track(c)
    end
    local chat = TextChatService.MessageReceived:Connect(function(msg)
        add("chat " .. (msg.TextSource and msg.TextSource.Name or "system"), msg.Text)
    end)
    table.insert(spyConns, chat)
    track(chat)
    log("запись текстов: " .. seconds .. " с", C.yellow)

    task.delay(seconds, function()
        for _, c in ipairs(spyConns) do c:Disconnect() end
        spying = false
        local out = table.concat(lines, "\n")
        if writefile then writefile("sniper_spy.txt", out) else print(out) end
        if gui.Parent then log("записано строк: " .. #lines .. " (sniper_spy.txt)", C.yellow) end
    end)
end

-- тест: покупка брейнрота прогоняет его имя как поддельный анонс
track(game:GetService("ProximityPromptService").PromptTriggered:Connect(function(prompt)
    if not CONFIG.BuyTest then return end
    print("[sniper] кнопка:", prompt.ActionText, "|", prompt.ObjectText)
    local low = string.lower(prompt.ActionText .. " " .. prompt.ObjectText)
    if not (string.find(low, "purchase", 1, true) or string.find(low, "buy", 1, true)) then return end
    local name = string.gsub(stripTags(prompt.ObjectText), "[^%w]", "")
    env.SniperTest(CONFIG.Trigger .. " " .. (name ~= "" and name or "BUYTEST"))
end))

local function unload()
    FX.shutdown()
    for _, c in ipairs(conns) do c:Disconnect() end
    for _, c in ipairs(uisConns) do c:Disconnect() end
    env.SniperTest = nil
    env.SniperSpy = nil
    env.SniperUnload = nil
    saveConfig()
    collecting = false
    collectId += 1
    gui:Destroy()
end
env.SniperUnload = unload
closeBtn.MouseButton1Click:Connect(unload)

log("Скрипт запущен. Триггер: " .. CONFIG.Trigger, C.ok)
log("Жду сообщение админа", C.dim)
print("[sniper] запущен, проверка: getgenv().SniperTest()")

-- автосохранение
task.spawn(function()
    while gui.Parent do
        saveConfig()
        task.wait(1)
    end
end)

-- Старт: иконка «выпрыгивает», затем из неё вылетает окно
task.spawn(function()
    TweenService:Create(iconScale, TweenInfo.new(0.55, Enum.EasingStyle.Back, Enum.EasingDirection.Out), { Scale = 1 }):Play()
    task.wait(0.5)
    openPanel()
end)
