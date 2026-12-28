--[[
 NovaTunes v1.0.0   music player with global chat and GIFs
 ---------------------------------------------------------------------------
 Pages: Search, Now playing, Library, Chat. (A settings page comes later.)
 Music: Audius is built in (open API). Your own source can be plugged in with
 getgenv().NOVATUNES_HOOKS = { ... } before this script runs:
   search(query, page)      -> list of { id, title, artist, duration, art }
   fetch(track, destPath)   -> true after it wrote the audio file to destPath,
                               or the file bytes as a string, or a direct URL
   chatSend(msg)            -> true            msg = { uid, name, text, gif }
   chatPoll(afterId)        -> list of { id, uid, name, text, gif, t }
   gifSearch(query)         -> list of { id, preview, webm }
 Chat server:  getgenv().NOVATUNES_CHAT_URL = "https://your-server"   (or the chat hooks)
 GIF search:   getgenv().NOVATUNES_TENOR_KEY = "your free Tenor key"      (or the gifSearch hook)
 Keys: RightShift hides or shows the window.
]]

local env = (type(getgenv) == "function" and getgenv()) or _G
if env.NovaTunesUnload then
    pcall(env.NovaTunesUnload)
end

local Players = game:GetService("Players")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")
local HttpService = game:GetService("HttpService")
local RunService = game:GetService("RunService")
local SoundService = game:GetService("SoundService")
local lp = Players.LocalPlayer

local VERSION = "v1.0.0"
local APP = "NovaTunes"
local DIR = "NovaTunes"

local conns, alive = {}, true
local function track(c)
    conns[#conns + 1] = c
    return c
end

-- ─── executor features, each checked once ───
local Caps = {}
Caps.request = request or http_request or (syn and syn.request) or (http and http.request) or (fluxus and fluxus.request)
Caps.files = type(writefile) == "function" and type(readfile) == "function" and type(isfile) == "function"
Caps.folders = type(makefolder) == "function" and type(isfolder) == "function"
Caps.asset = getcustomasset or getsynasset
Caps.clip = setclipboard or toclipboard
Caps.hui = type(gethui) == "function" and gethui or nil

local FS = {}
function FS.mk(path)
    if Caps.folders then
        local ok, has = pcall(isfolder, path)
        if ok and not has then
            pcall(makefolder, path)
        end
    end
end
function FS.exists(path)
    if not Caps.files then
        return false
    end
    local ok, r = pcall(isfile, path)
    return ok and r == true
end
function FS.read(path)
    if not FS.exists(path) then
        return nil
    end
    local ok, r = pcall(readfile, path)
    return ok and r or nil
end
function FS.write(path, data)
    if not Caps.files then
        return false
    end
    local ok = pcall(writefile, path, data)
    return ok
end
function FS.del(path)
    if type(delfile) == "function" then
        pcall(delfile, path)
    end
end

local function jsonDecode(s)
    local ok, r = pcall(function()
        return HttpService:JSONDecode(s)
    end)
    return ok and r or nil
end
local function jsonEncode(v)
    local ok, r = pcall(function()
        return HttpService:JSONEncode(v)
    end)
    return ok and r or nil
end
local function clamp(v, lo, hi)
    return math.max(lo, math.min(hi, v))
end
local function trim(s)
    return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end
local function fmtTime(s)
    s = math.max(0, math.floor(tonumber(s) or 0))
    return string.format("%d:%02d", math.floor(s / 60), s % 60)
end

-- One HTTP call. Returns body, or nil + reason.
local function http(opts)
    if not Caps.request then
        return nil, "no request function"
    end
    for _ = 1, 4 do
        local ok, res = pcall(Caps.request, opts)
        if not ok or type(res) ~= "table" then
            return nil, tostring(res)
        end
        local code = tonumber(res.StatusCode or res.status_code or res.Status) or 200
        if code >= 300 and code < 400 then
            -- a redirect that the executor did not follow: only https, always a plain GET
            local headers = type(res.Headers) == "table" and res.Headers or {}
            local where = headers.Location or headers.location
            if type(where) ~= "string" or not where:match("^https://") then
                return nil, "bad redirect"
            end
            opts = { Url = where, Method = "GET" }
        else
            if code >= 400 then
                return nil, "HTTP " .. code
            end
            return res.Body or res.body or "", nil
        end
    end
    return nil, "too many redirects"
end

-- ─── saved settings ───
local Store = { file = DIR .. "/settings.json", pending = false }
local DEFAULTS = {
    lang = "", accent = { 170, 122, 255 }, corner = "soft", volume = 0.6, uiSounds = true, autoNext = true,
    cacheMax = 20, chatUrl = "", tenorKey = "", muted = {}, library = {}, cache = {}, repeatMode = "off",
    shuffle = false, welcomed = false, rainbow = true,
}
local function deepCopy(v)
    if type(v) ~= "table" then
        return v
    end
    local out = {}
    for k, x in pairs(v) do
        out[k] = deepCopy(x)
    end
    return out
end
Store.data = deepCopy(DEFAULTS)
function Store.load()
    FS.mk(DIR)
    local raw = FS.read(Store.file)
    local saved = raw and jsonDecode(raw)
    if type(saved) == "table" then
        for k, default in pairs(DEFAULTS) do
            if type(saved[k]) == type(default) then
                Store.data[k] = saved[k]
            end
        end
    end
end
function Store.save()
    Store.pending = false
    local raw = jsonEncode(Store.data)
    if raw then
        FS.write(Store.file, raw)
    end
end
function Store.queue()
    if Store.pending then
        return
    end
    Store.pending = true
    task.delay(1.2, function()
        if Store.pending then
            Store.save()
        end
    end)
end
Store.load()

-- ─── language: English by default ───
if Store.data.lang ~= "tr" and Store.data.lang ~= "en" then
    Store.data.lang = "en"
end
local function T(en, tr)
    return Store.data.lang == "tr" and tr or en
end

-- ─── colors ───
local PALETTE = {
    Bg = Color3.fromRGB(12, 15, 25), Panel = Color3.fromRGB(18, 22, 36), Card = Color3.fromRGB(25, 30, 47),
    Field = Color3.fromRGB(11, 14, 23), Stroke = Color3.fromRGB(43, 51, 77), Text = Color3.fromRGB(238, 242, 255),
    Sub = Color3.fromRGB(156, 166, 198), Dim = Color3.fromRGB(98, 108, 140), Good = Color3.fromRGB(80, 220, 140),
    Bad = Color3.fromRGB(255, 96, 112),
}
local Theme = { binds = {}, icons = {}, corners = {} }
local function accentColor()
    local a = Store.data.accent
    return Color3.fromRGB(a[1], a[2], a[3])
end
local function themeColor(key)
    if key == "Accent" then
        return accentColor()
    elseif key == "Accent2" then
        return accentColor():Lerp(Color3.new(1, 1, 1), 0.35)
    end
    return PALETTE[key] or PALETTE.Text
end
-- An object property that follows a palette key
function Theme.bind(obj, prop, key)
    obj[prop] = themeColor(key)
    Theme.binds[#Theme.binds + 1] = { obj, prop, key }
    return obj
end
function Theme.apply()
    local keep = {}
    for _, b in ipairs(Theme.binds) do
        if b[1].Parent then
            pcall(function()
                TweenService:Create(b[1], TweenInfo.new(0.2), { [b[2]] = themeColor(b[3]) }):Play()
            end)
            keep[#keep + 1] = b
        end
    end
    Theme.binds = keep
    for _, ic in ipairs(Theme.icons) do
        ic.refresh()
    end
    local soft = Store.data.corner == "soft"
    for _, c in ipairs(Theme.corners) do
        if c[1].Parent then
            c[1].CornerRadius = UDim.new(0, soft and c[2] or math.min(c[2], 3))
        end
    end
end

-- ─── small builders ───
local function New(class, props, parent)
    local o = Instance.new(class)
    for k, v in pairs(props or {}) do
        o[k] = v
    end
    o.Parent = parent
    return o
end
local function tween(obj, t, props, style, dir)
    pcall(function()
        TweenService:Create(obj, TweenInfo.new(t, style or Enum.EasingStyle.Quint, dir or Enum.EasingDirection.Out), props):Play()
    end)
end
local function Corner(obj, r)
    local c = New("UICorner", { CornerRadius = UDim.new(0, Store.data.corner == "soft" and r or math.min(r, 3)) }, obj)
    Theme.corners[#Theme.corners + 1] = { c, r }
    return c
end
local function Stroke(obj, key, thickness, transparency)
    local s = New("UIStroke", { Thickness = thickness or 1, Transparency = transparency or 0, ApplyStrokeMode = Enum.ApplyStrokeMode.Border }, obj)
    Theme.bind(s, "Color", key or "Stroke")
    return s
end
local function Pad(obj, l, t, r, b)
    return New("UIPadding", { PaddingLeft = UDim.new(0, l), PaddingTop = UDim.new(0, t), PaddingRight = UDim.new(0, r), PaddingBottom = UDim.new(0, b) }, obj)
end
local function List(obj, padding, horizontal, ha, va)
    return New("UIListLayout", {
        FillDirection = horizontal and Enum.FillDirection.Horizontal or Enum.FillDirection.Vertical,
        HorizontalAlignment = ha or Enum.HorizontalAlignment.Left,
        VerticalAlignment = va or Enum.VerticalAlignment.Top,
        SortOrder = Enum.SortOrder.LayoutOrder,
        Padding = UDim.new(0, padding or 0),
    }, obj)
end
local function Label(parent, text, size, key, props)
    local p = {
        BackgroundTransparency = 1, BorderSizePixel = 0, Text = text, TextSize = size or 12, Font = Enum.Font.Gotham,
        TextXAlignment = Enum.TextXAlignment.Left, TextYAlignment = Enum.TextYAlignment.Center, TextWrapped = false,
        TextTruncate = Enum.TextTruncate.AtEnd,
    }
    for k, v in pairs(props or {}) do
        p[k] = v
    end
    local l = New("TextLabel", p, parent)
    Theme.bind(l, "TextColor3", key or "Text")
    return l
end

-- ─── drawn icons: rounded boxes, rings and lines, never emoji ───
-- Parts live on a 24 x 24 grid:
--   box x y w h r        filled rounded box        frame x y w h r t   outlined box
--   dot cx cy r          filled circle             ring cx cy r t      circle outline
--   line x1 y1 x2 y2 t   rounded line              tri x y h dir       triangle (r l u d), half as wide as high
local ICONS = {
    search = { { "ring", 10, 10, 6, 2.2 }, { "line", 15, 15, 20.5, 20.5, 2.6 } },
    play = { { "tri", 8, 5, 14, "r" } },
    pause = { { "box", 7, 5, 3.6, 14, 1.2 }, { "box", 13.4, 5, 3.6, 14, 1.2 } },
    next = { { "tri", 6, 6, 12, "r" }, { "box", 15, 6, 2.6, 12, 1 } },
    prev = { { "box", 6.4, 6, 2.6, 12, 1 }, { "tri", 11, 6, 12, "l" } },
    shuffle = { { "line", 4, 7, 10, 7, 2 }, { "line", 10, 7, 16, 17, 2 }, { "line", 16, 17, 19, 17, 2 }, { "line", 4, 17, 10, 17, 2 }, { "line", 10, 17, 16, 7, 2 }, { "line", 16, 7, 19, 7, 2 }, { "tri", 19, 14, 6, "r" }, { "tri", 19, 4, 6, "r" } },
    ["repeat"] = { { "frame", 4, 7, 16, 10, 4, 2 }, { "tri", 15, 3.5, 7, "r" } },
    plus = { { "line", 12, 5, 12, 19, 2.6 }, { "line", 5, 12, 19, 12, 2.6 } },
    download = { { "line", 12, 4, 12, 15, 2.6 }, { "line", 7, 10.5, 12, 15.5, 2.4 }, { "line", 17, 10.5, 12, 15.5, 2.4 }, { "line", 5, 20, 19, 20, 2.6 } },
    check = { { "line", 5, 12.5, 10, 17.5, 2.8 }, { "line", 10, 17.5, 19, 7, 2.8 } },
    trash = { { "box", 5, 7, 14, 2, 1 }, { "frame", 7, 9, 10, 11, 2, 2 }, { "box", 10, 4, 4, 3, 1 } },
    chat = { { "frame", 3, 4, 18, 13, 4, 2 }, { "tri", 7, 17, 6, "d" } },
    library = { { "box", 4, 5, 3.4, 14, 1 }, { "box", 9, 5, 3.4, 14, 1 }, { "line", 15, 6, 19.5, 19, 2.6 } },
    note = { { "ring", 8, 17, 3, 2.4 }, { "line", 11, 17, 11, 5, 2.4 }, { "line", 11, 5, 19, 7.5, 2.4 } },
    gif = { { "frame", 3, 6, 18, 12, 3, 2 }, { "dot", 8, 12, 1.5 }, { "dot", 12, 12, 1.5 }, { "dot", 16, 12, 1.5 } },
    send = { { "tri", 5, 4, 16, "r" } },
    close = { { "line", 6, 6, 18, 18, 2.6 }, { "line", 18, 6, 6, 18, 2.6 } },
    minimize = { { "line", 6, 12, 18, 12, 2.6 } },
    volume = { { "box", 4, 9, 4, 6, 1 }, { "tri", 8, 6, 12, "l" }, { "line", 16, 9, 18, 12, 1.8 }, { "line", 18, 12, 16, 15, 1.8 } },
    wave = { { "line", 5, 12, 5, 12, 2.4 }, { "line", 9, 8, 9, 16, 2.4 }, { "line", 13, 5, 13, 19, 2.4 }, { "line", 17, 9, 17, 15, 2.4 } },
}

local function drawIcon(holder, name, dim, fills, strokes)
    local parts = ICONS[name] or ICONS.note
    local k = dim / 24
    local function box(x, y, w, h, filled)
        return New("Frame", {
            Position = UDim2.fromOffset(x * k, y * k), Size = UDim2.fromOffset(w * k, h * k), BorderSizePixel = 0,
            BackgroundTransparency = filled and 0 or 1,
        }, holder)
    end
    local function round(f, r)
        New("UICorner", { CornerRadius = UDim.new(0, r * k) }, f)
    end
    for _, p in ipairs(parts) do
        local kind = p[1]
        if kind == "box" then
            local f = box(p[2], p[3], p[4], p[5], true)
            round(f, p[6] or 0)
            fills[#fills + 1] = f
        elseif kind == "frame" then
            local f = box(p[2], p[3], p[4], p[5], false)
            round(f, p[6])
            strokes[#strokes + 1] = New("UIStroke", { Thickness = math.max(1, p[7] * k), ApplyStrokeMode = Enum.ApplyStrokeMode.Border }, f)
        elseif kind == "dot" then
            local f = box(p[2] - p[4], p[3] - p[4], p[4] * 2, p[4] * 2, true)
            round(f, p[4])
            fills[#fills + 1] = f
        elseif kind == "ring" then
            local f = box(p[2] - p[4], p[3] - p[4], p[4] * 2, p[4] * 2, false)
            round(f, p[4])
            strokes[#strokes + 1] = New("UIStroke", { Thickness = math.max(1, p[5] * k), ApplyStrokeMode = Enum.ApplyStrokeMode.Border }, f)
        elseif kind == "line" then
            local dx, dy = (p[4] - p[2]) * k, (p[5] - p[3]) * k
            local th = math.max(1.2, p[6] * k)
            local len = math.sqrt(dx * dx + dy * dy)
            local f = New("Frame", {
                AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromOffset((p[2] + p[4]) / 2 * k, (p[3] + p[5]) / 2 * k),
                Size = UDim2.fromOffset(len + th * 0.5, th), Rotation = math.deg(math.atan2(dy, dx)), BorderSizePixel = 0,
            }, holder)
            New("UICorner", { CornerRadius = UDim.new(0, th / 2) }, f)
            fills[#fills + 1] = f
        elseif kind == "tri" then
            -- a square turned 45 degrees and cut in half by a clipping box is a triangle
            local h = p[4] * k
            local w = h / 2
            local dir = p[5]
            local horizontal = dir == "r" or dir == "l"
            local clip = New("Frame", {
                Position = UDim2.fromOffset(p[2] * k, p[3] * k), Size = horizontal and UDim2.fromOffset(w, h) or UDim2.fromOffset(h, w),
                BackgroundTransparency = 1, BorderSizePixel = 0, ClipsDescendants = true,
            }, holder)
            local cx, cy
            if dir == "r" then
                cx, cy = 0, h / 2
            elseif dir == "l" then
                cx, cy = w, h / 2
            elseif dir == "u" then
                cx, cy = h / 2, w
            else
                cx, cy = h / 2, 0
            end
            local side = h / math.sqrt(2)
            local d = New("Frame", {
                AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromOffset(cx, cy), Size = UDim2.fromOffset(side, side),
                Rotation = 45, BorderSizePixel = 0,
            }, clip)
            fills[#fills + 1] = d
        end
    end
end

-- Draws a named icon. key picks the palette color; ic.setKey(key) changes it with a short fade.
local function Icon(parent, name, dim, key, props)
    local holder = New("Frame", { BackgroundTransparency = 1, BorderSizePixel = 0, Size = UDim2.fromOffset(dim, dim) }, parent)
    for k, v in pairs(props or {}) do
        holder[k] = v
    end
    local fills, strokes = {}, {}
    drawIcon(holder, name, dim, fills, strokes)
    local ic = { holder = holder, key = key or "Accent" }
    local function paint(animate)
        local c = themeColor(ic.key)
        for _, f in ipairs(fills) do
            if animate then
                tween(f, 0.18, { BackgroundColor3 = c })
            else
                f.BackgroundColor3 = c
            end
        end
        for _, s in ipairs(strokes) do
            if animate then
                tween(s, 0.18, { Color = c })
            else
                s.Color = c
            end
        end
    end
    function ic.refresh()
        paint(false)
    end
    function ic.setKey(newKey)
        if newKey ~= ic.key then
            ic.key = newKey
            paint(true)
        end
    end
    paint(false)
    Theme.icons[#Theme.icons + 1] = ic
    return ic
end

-- ─── soft interface sounds ───
-- One short built-in clip at different speeds, cut quickly, played from a small ring of reusable Sound objects.
local Sfx = { ring = {}, nextIdx = 1, last = 0, stamp = 0 }
local SFX_CLIP = "rbxasset://sounds/electronicpingshort.wav"
local SFX_KINDS = {
    tick = { 2.2, 0.20, 0.06 }, -- speed, volume, seconds before it is cut
    ok = { 1.5, 0.30, 0.16 },
    err = { 0.8, 0.30, 0.18 },
    open = { 1.8, 0.22, 0.09 },
}
function Sfx.play(kind)
    local spec = SFX_KINDS[kind]
    local now = os.clock()
    if not spec or not Store.data.uiSounds or now - Sfx.last < 0.04 then
        return
    end
    Sfx.last = now
    pcall(function()
        if not Sfx.folder or not Sfx.folder.Parent then
            Sfx.folder = New("Folder", { Name = "NovaTunesSfx" }, SoundService)
            Sfx.ring = {}
            for i = 1, 4 do
                Sfx.ring[i] = New("Sound", { SoundId = SFX_CLIP }, Sfx.folder)
            end
        end
        local s = Sfx.ring[Sfx.nextIdx]
        Sfx.nextIdx = Sfx.nextIdx % #Sfx.ring + 1
        Sfx.stamp = Sfx.stamp + 1
        local stamp = Sfx.stamp
        s.PlaybackSpeed, s.Volume, s.TimePosition = spec[1], spec[2], 0
        s:Play()
        task.delay(spec[3], function()
            if s.Parent and Sfx.stamp - stamp < #Sfx.ring then
                s:Stop()
            end
        end)
    end)
end

-- ─── dragging (sliders and the window) ───
local Drag = { active = nil }
local function isPress(input)
    return input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch
end
function Drag.begin(onMove, onEnd)
    Drag.active = { move = onMove, done = onEnd }
end
track(UserInputService.InputChanged:Connect(function(input)
    local d = Drag.active
    if d and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
        d.move(input)
    end
end))
track(UserInputService.InputEnded:Connect(function(input)
    local d = Drag.active
    if d and isPress(input) then
        Drag.active = nil
        d.done()
    end
end))

-- ─── rainbow and neon ───
-- Every neon edge, bar and title has a rainbow gradient. One light connection turns them all.
local Rainbow = { items = {}, acc = 0, angle = 0, enabled = true, speed = 60 }
local SPECTRUM = ColorSequence.new({
    ColorSequenceKeypoint.new(0, Color3.fromRGB(255, 72, 112)),
    ColorSequenceKeypoint.new(0.17, Color3.fromRGB(255, 160, 60)),
    ColorSequenceKeypoint.new(0.33, Color3.fromRGB(250, 226, 72)),
    ColorSequenceKeypoint.new(0.5, Color3.fromRGB(72, 232, 142)),
    ColorSequenceKeypoint.new(0.67, Color3.fromRGB(62, 202, 255)),
    ColorSequenceKeypoint.new(0.83, Color3.fromRGB(140, 112, 255)),
    ColorSequenceKeypoint.new(1, Color3.fromRGB(255, 72, 112)),
})
local MONO = function()
    return ColorSequence.new(accentColor(), themeColor("Accent2"))
end
function Rainbow.add(parent, rotation)
    local g = New("UIGradient", { Color = Store.data.rainbow and SPECTRUM or MONO(), Rotation = rotation or 0 }, parent)
    Rainbow.items[#Rainbow.items + 1] = { g, rotation or 0 }
    return g
end
-- The page a gradient lives in, found once; gradients on a hidden page are not turned
local function pageOf(obj)
    local p = obj.Parent
    while p do
        if type(p.Name) == "string" and p.Name:match("^Page_") then
            return p
        end
        p = p.Parent
    end
    return false
end
track(RunService.Heartbeat:Connect(function(dt)
    if not Rainbow.enabled or not Store.data.rainbow then
        return
    end
    Rainbow.acc = Rainbow.acc + dt
    if Rainbow.acc < 1 / 30 then
        return
    end
    Rainbow.angle = (Rainbow.angle + Rainbow.acc * Rainbow.speed) % 360
    Rainbow.acc = 0
    for i = #Rainbow.items, 1, -1 do
        local it = Rainbow.items[i]
        if it[1].Parent then
            if it.page == nil then
                it.page = pageOf(it[1])
            end
            if not it.page or it.page.Visible then
                it[1].Rotation = (it[2] + Rainbow.angle) % 360
            end
        else
            table.remove(Rainbow.items, i)
        end
    end
end))

-- ─── widgets ───
local touchOnly = UserInputService.TouchEnabled and not UserInputService.KeyboardEnabled

-- Grows a little on hover, shrinks when pressed, plays a soft tick
local function pressable(btn, onClick)
    local s = New("UIScale", { Scale = 1 }, btn)
    if not touchOnly then
        track(btn.MouseEnter:Connect(function()
            tween(s, 0.14, { Scale = 1.04 })
        end))
        track(btn.MouseLeave:Connect(function()
            tween(s, 0.18, { Scale = 1 })
        end))
    end
    track(btn.MouseButton1Down:Connect(function()
        tween(s, 0.08, { Scale = 0.94 })
    end))
    track(btn.MouseButton1Up:Connect(function()
        tween(s, 0.18, { Scale = touchOnly and 1 or 1.04 }, Enum.EasingStyle.Back)
    end))
    track(btn.MouseButton1Click:Connect(function()
        Sfx.play("tick")
        if onClick then
            onClick()
        end
    end))
    return s
end

-- Round or soft button with an icon and/or text. style: "solid" (neon edge) or "ghost".
local function Button(parent, p)
    local btn = New("TextButton", {
        Name = p.Name or "Button", AutoButtonColor = false, BorderSizePixel = 0, Text = p.icon and "" or (p.text or ""),
        Size = p.Size or UDim2.fromOffset(80, 30), Position = p.Position or UDim2.new(), AnchorPoint = p.AnchorPoint or Vector2.new(),
        Font = Enum.Font.GothamBold, TextSize = p.TextSize or 12, LayoutOrder = p.LayoutOrder or 0,
        BackgroundTransparency = p.style == "ghost" and 1 or 0,
    }, parent)
    Theme.bind(btn, "BackgroundColor3", p.fill or "Card")
    Theme.bind(btn, "TextColor3", p.textKey or "Text")
    Corner(btn, p.radius or 8)
    if p.style ~= "ghost" then
        local edge = New("UIStroke", { Thickness = 1.4, Color = Color3.new(1, 1, 1), Transparency = 0.45, ApplyStrokeMode = Enum.ApplyStrokeMode.Border }, btn)
        Rainbow.add(edge, 0)
    end
    local ic
    if p.icon then
        local dim = p.iconSize or 16
        ic = Icon(btn, p.icon, dim, p.iconKey or "Text", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5) })
    end
    pressable(btn, p.onClick)
    return btn, ic
end

-- Slider with a rainbow fill that glows while it is dragged. onChange only fires for user drags.
local function Slider(parent, p)
    local holder = New("Frame", { Name = p.Name or "Slider", Size = p.Size, Position = p.Position or UDim2.new(), AnchorPoint = p.AnchorPoint or Vector2.new(), BackgroundTransparency = 1 }, parent)
    local rail = New("Frame", { AnchorPoint = Vector2.new(0, 0.5), Position = UDim2.fromScale(0, 0.5), Size = UDim2.new(1, 0, 0, p.thick or 5), BorderSizePixel = 0 }, holder)
    Theme.bind(rail, "BackgroundColor3", "Field")
    Corner(rail, 3)
    local glow = New("Frame", { AnchorPoint = Vector2.new(0, 0.5), Position = UDim2.fromScale(0, 0.5), Size = UDim2.new(0, 0, 0, 13), BackgroundColor3 = Color3.new(1, 1, 1), BackgroundTransparency = 1, BorderSizePixel = 0 }, holder)
    Corner(glow, 7)
    Rainbow.add(glow, 0)
    local fill = New("Frame", { AnchorPoint = Vector2.new(0, 0.5), Position = UDim2.fromScale(0, 0.5), Size = UDim2.new(0, 0, 0, p.thick or 5), BackgroundColor3 = Color3.new(1, 1, 1), BorderSizePixel = 0 }, holder)
    Corner(fill, 3)
    Rainbow.add(fill, 0)
    local knob = New("Frame", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0, 0.5), Size = UDim2.fromOffset(11, 11), BorderSizePixel = 0 }, holder)
    Theme.bind(knob, "BackgroundColor3", "Text")
    Corner(knob, 6)
    local hit = New("TextButton", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.new(1, 12, 1, 14), BackgroundTransparency = 1, Text = "" }, holder)
    local api, value = { frame = holder }, 0
    local function render(animate)
        local f = clamp(value, 0, 1)
        local w = UDim2.new(f, 0, 0, p.thick or 5)
        local gw = UDim2.new(f, 0, 0, 13)
        local kp = UDim2.fromScale(f, 0.5)
        if animate then
            tween(fill, 0.16, { Size = w })
            tween(glow, 0.16, { Size = gw })
            tween(knob, 0.16, { Position = kp })
        else
            fill.Size, glow.Size, knob.Position = w, gw, kp
        end
    end
    function api.set(v, animate)
        if Drag.active == nil or animate == false then
            value = clamp(tonumber(v) or 0, 0, 1)
            render(animate)
        end
    end
    function api.get()
        return value
    end
    track(hit.InputBegan:Connect(function(input)
        if not isPress(input) then
            return
        end
        local function fromX(x)
            local width = holder.AbsoluteSize.X
            if width > 0 then
                value = clamp((x - holder.AbsolutePosition.X) / width, 0, 1)
                render(false)
                if p.onChange then
                    p.onChange(value)
                end
            end
        end
        tween(knob, 0.14, { Size = UDim2.fromOffset(16, 16) }, Enum.EasingStyle.Back)
        tween(glow, 0.16, { BackgroundTransparency = 0.72 })
        fromX(input.Position.X)
        Drag.begin(function(moved)
            fromX(moved.Position.X)
        end, function()
            tween(knob, 0.2, { Size = UDim2.fromOffset(11, 11) }, Enum.EasingStyle.Back)
            tween(glow, 0.4, { BackgroundTransparency = 1 })
            if p.onDone then
                p.onDone(value)
            end
        end)
    end))
    api.set(p.value or 0, false)
    return api
end

-- Text box with a neon edge that lights up while typing
local function Input(parent, p)
    local frame = New("Frame", { Name = p.Name or "Input", Size = p.Size, Position = p.Position or UDim2.new(), AnchorPoint = p.AnchorPoint or Vector2.new(), BorderSizePixel = 0, LayoutOrder = p.LayoutOrder or 0 }, parent)
    Theme.bind(frame, "BackgroundColor3", "Field")
    Corner(frame, 8)
    local edge = Stroke(frame, "Stroke", 1.2, 0.2)
    local neon = New("UIStroke", { Thickness = 1.6, Color = Color3.new(1, 1, 1), Transparency = 1, ApplyStrokeMode = Enum.ApplyStrokeMode.Border }, frame)
    local neonOn = false
    local box = New("TextBox", {
        Name = "Box", BackgroundTransparency = 1, BorderSizePixel = 0, ClearTextOnFocus = false, Text = p.text or "",
        PlaceholderText = p.placeholder or "", Font = Enum.Font.Gotham, TextSize = p.TextSize or 13,
        TextXAlignment = Enum.TextXAlignment.Left, Size = UDim2.new(1, -(p.padRight or 0) - 18, 1, 0), Position = UDim2.fromOffset(10, 0),
    }, frame)
    Theme.bind(box, "TextColor3", "Text")
    Theme.bind(box, "PlaceholderColor3", "Dim")
    track(box.Focused:Connect(function()
        if not neonOn then
            neonOn = true
            Rainbow.add(neon, 0)
        end
        tween(neon, 0.18, { Transparency = 0.1 })
        tween(edge, 0.18, { Transparency = 1 })
    end))
    track(box.FocusLost:Connect(function(enter)
        tween(neon, 0.25, { Transparency = 1 })
        tween(edge, 0.25, { Transparency = 0.2 })
        if enter and p.onEnter then
            p.onEnter(box.Text)
        end
    end))
    return { frame = frame, box = box }
end

-- ─── shared modules, filled in further down ───
local Player, Library, Cache, Providers, Chat = {}, {}, {}, {}, {}
local UI = {}

-- ─── window ───
local WIN_W, WIN_H, HEADER_H, RAIL_W, PLAYER_H = 560, 372, 44, 72, 64
local PAGE_W, PAGE_H = WIN_W - RAIL_W, WIN_H - HEADER_H - PLAYER_H

local function guiParent()
    if Caps.hui then
        local ok, h = pcall(Caps.hui)
        if ok and h then
            return h
        end
    end
    local ok, core = pcall(function()
        return game:GetService("CoreGui")
    end)
    if ok and core then
        return core
    end
    return lp:WaitForChild("PlayerGui")
end

local gui = New("ScreenGui", { Name = APP, ResetOnSpawn = false, ZIndexBehavior = Enum.ZIndexBehavior.Sibling, DisplayOrder = 100, IgnoreGuiInset = true })
pcall(function()
    if syn and syn.protect_gui then
        syn.protect_gui(gui)
    end
end)
gui.Parent = guiParent()

local holder = New("Frame", {
    Name = "Holder", AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5),
    Size = UDim2.fromOffset(WIN_W + 16, WIN_H + 16), BackgroundTransparency = 1,
}, gui)
local holderScale = New("UIScale", { Scale = 1 }, holder)
local halo = New("Frame", { Name = "Glow", Size = UDim2.fromScale(1, 1), BackgroundColor3 = Color3.new(1, 1, 1), BackgroundTransparency = 0.86, BorderSizePixel = 0 }, holder)
Corner(halo, 22)
Rainbow.add(halo, 45)
local win = New("Frame", { Name = "Window", Position = UDim2.fromOffset(8, 8), Size = UDim2.fromOffset(WIN_W, WIN_H), BorderSizePixel = 0, ClipsDescendants = true }, holder)
Theme.bind(win, "BackgroundColor3", "Panel")
Corner(win, 14)
local winEdge = New("UIStroke", { Thickness = 2, Color = Color3.new(1, 1, 1), Transparency = 0, ApplyStrokeMode = Enum.ApplyStrokeMode.Border }, win)
Rainbow.add(winEdge, 0)

local function fit()
    local cam = workspace.CurrentCamera
    local vp = cam and cam.ViewportSize or Vector2.new(1280, 720)
    holderScale.Scale = clamp(math.min((vp.X - 20) / (WIN_W + 16), (vp.Y - 20) / (WIN_H + 16)), 0.55, 1.1)
end
fit()
pcall(function()
    track(workspace.CurrentCamera:GetPropertyChangedSignal("ViewportSize"):Connect(fit))
end)

-- header: logo, rainbow title, minimize and close; dragging the header moves the window
local header = New("Frame", { Name = "Header", Size = UDim2.new(1, 0, 0, HEADER_H), BorderSizePixel = 0 }, win)
Theme.bind(header, "BackgroundColor3", "Bg")
Icon(header, "note", 22, "Accent2", { Position = UDim2.fromOffset(14, 11) })
local title = Label(header, APP, 18, "Text", { Position = UDim2.fromOffset(44, 5), Size = UDim2.fromOffset(150, 22), Font = Enum.Font.GothamBold })
title.TextColor3 = Color3.new(1, 1, 1)
Rainbow.add(title, 0)
Label(header, VERSION, 10, "Dim", { Position = UDim2.fromOffset(45, 26), Size = UDim2.fromOffset(100, 12) })
local headerLine = New("Frame", { Position = UDim2.new(0, 0, 0, HEADER_H - 2), Size = UDim2.new(1, 0, 0, 2), BackgroundColor3 = Color3.new(1, 1, 1), BorderSizePixel = 0 }, win)
Rainbow.add(headerLine, 0)

local dragHit = New("TextButton", { Name = "DragHit", Size = UDim2.new(1, -96, 1, 0), BackgroundTransparency = 1, Text = "" }, header)
track(dragHit.InputBegan:Connect(function(input)
    if not isPress(input) then
        return
    end
    local sx, sy = input.Position.X, input.Position.Y
    local ox, oy = holder.Position.X.Offset, holder.Position.Y.Offset
    Drag.begin(function(moved)
        holder.Position = UDim2.new(0.5, ox + moved.Position.X - sx, 0.5, oy + moved.Position.Y - sy)
    end, function() end)
end))

local pill -- small floating button shown while minimized
local function setMinimized(on)
    holder.Visible = not on
    Rainbow.enabled = not on
    if pill then
        pill.Visible = on
    end
end
Button(header, { Name = "Minimize", icon = "minimize", iconSize = 14, style = "ghost", Size = UDim2.fromOffset(30, 28), AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -46, 0, 8), onClick = function()
    setMinimized(true)
end })
Button(header, { Name = "Close", icon = "close", iconSize = 14, style = "ghost", Size = UDim2.fromOffset(30, 28), AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -12, 0, 8), onClick = function()
    if env.NovaTunesUnload then
        env.NovaTunesUnload()
    end
end })
pill = Button(gui, { Name = "Pill", icon = "note", iconSize = 22, Size = UDim2.fromOffset(46, 46), Position = UDim2.new(0, 14, 0.5, -23), radius = 23, onClick = function()
    setMinimized(false)
end })
pill.Visible = false

-- ─── pages and the left tab rail ───
local rail = New("Frame", { Name = "Rail", Position = UDim2.fromOffset(0, HEADER_H), Size = UDim2.fromOffset(RAIL_W, WIN_H - HEADER_H), BorderSizePixel = 0 }, win)
Theme.bind(rail, "BackgroundColor3", "Bg")
local railList = New("Frame", { Size = UDim2.new(1, 0, 1, -PLAYER_H), BackgroundTransparency = 1 }, rail)
List(railList, 6, false, Enum.HorizontalAlignment.Center)
Pad(railList, 0, 10, 0, 0)
New("Frame", { Name = "RailEdge", Position = UDim2.new(1, -1, 0, 0), Size = UDim2.new(0, 1, 1, 0), BorderSizePixel = 0, BackgroundColor3 = PALETTE.Stroke }, rail)

local content = New("Frame", { Name = "Content", Position = UDim2.fromOffset(RAIL_W, HEADER_H), Size = UDim2.fromOffset(PAGE_W, PAGE_H), BackgroundTransparency = 1, ClipsDescendants = true }, win)
local Pages = { list = {}, tabs = {}, current = nil, onShow = {} }

function Pages.create(id)
    local f = New("CanvasGroup", { Name = "Page_" .. id, Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Visible = false, GroupTransparency = 1 }, content)
    Pages.list[id] = f
    return f
end

function Pages.tab(id, icon, text, order)
    local b = New("TextButton", { Name = "Tab_" .. id, LayoutOrder = order, Size = UDim2.fromOffset(60, 54), BackgroundTransparency = 1, Text = "", AutoButtonColor = false }, railList)
    local bar = New("Frame", { Name = "Bar", Position = UDim2.fromOffset(-6, 12), Size = UDim2.fromOffset(3, 30), BackgroundColor3 = Color3.new(1, 1, 1), BorderSizePixel = 0, BackgroundTransparency = 1 }, b)
    Corner(bar, 2)
    Rainbow.add(bar, 90)
    local ic = Icon(b, icon, 22, "Dim", { Position = UDim2.new(0.5, -11, 0, 8) })
    local lb = Label(b, text, 10, "Dim", { Position = UDim2.fromOffset(0, 34), Size = UDim2.new(1, 0, 0, 14), TextXAlignment = Enum.TextXAlignment.Center, Font = Enum.Font.GothamMedium })
    local s = New("UIScale", { Scale = 1 }, b)
    track(b.MouseButton1Down:Connect(function()
        tween(s, 0.08, { Scale = 0.92 })
    end))
    track(b.MouseButton1Up:Connect(function()
        tween(s, 0.18, { Scale = 1 }, Enum.EasingStyle.Back)
    end))
    track(b.MouseButton1Click:Connect(function()
        Sfx.play("tick")
        Pages.show(id)
    end))
    Pages.tabs[id] = { bar = bar, icon = ic, label = lb }
end

function Pages.show(id)
    if Pages.current == id or not Pages.list[id] then
        return
    end
    local oldId = Pages.current
    local old, new = Pages.list[oldId], Pages.list[id]
    Pages.current = id
    if old then
        tween(old, 0.14, { GroupTransparency = 1 })
        task.delay(0.16, function()
            if Pages.current ~= oldId then
                old.Visible = false
            end
        end)
    end
    new.Visible = true
    new.Position = UDim2.fromOffset(0, 10)
    new.GroupTransparency = 1
    tween(new, 0.24, { GroupTransparency = 0, Position = UDim2.fromOffset(0, 0) })
    for tabId, t in pairs(Pages.tabs) do
        local on = tabId == id
        t.icon.setKey(on and "Text" or "Dim")
        t.label.TextColor3 = on and PALETTE.Text or PALETTE.Dim
        tween(t.bar, 0.2, { BackgroundTransparency = on and 0 or 1 })
    end
    if Pages.onShow[id] then
        Pages.onShow[id]()
    end
end

-- ─── notifications ───
local toastFrame = New("Frame", { Name = "Toast", AnchorPoint = Vector2.new(0.5, 1), Position = UDim2.new(0.5, RAIL_W / 2, 1, -PLAYER_H - 8), Size = UDim2.fromOffset(300, 32), BorderSizePixel = 0, Visible = false, ZIndex = 20 }, win)
Theme.bind(toastFrame, "BackgroundColor3", "Card")
Corner(toastFrame, 10)
local toastEdge = New("UIStroke", { Thickness = 1.5, Color = Color3.new(1, 1, 1), Transparency = 0.1, ApplyStrokeMode = Enum.ApplyStrokeMode.Border }, toastFrame)
Rainbow.add(toastEdge, 0)
local toastText = Label(toastFrame, "", 12, "Text", { Size = UDim2.new(1, -20, 1, 0), Position = UDim2.fromOffset(10, 0), TextXAlignment = Enum.TextXAlignment.Center, ZIndex = 21 })
local toastStamp = 0
function UI.toast(text, kind)
    toastStamp = toastStamp + 1
    local stamp = toastStamp
    toastText.Text = tostring(text)
    toastFrame.Visible = true
    toastFrame.Position = UDim2.new(0.5, RAIL_W / 2, 1, -PLAYER_H + 14)
    tween(toastFrame, 0.28, { Position = UDim2.new(0.5, RAIL_W / 2, 1, -PLAYER_H - 8) }, Enum.EasingStyle.Back)
    Sfx.play(kind == "err" and "err" or "ok")
    task.delay(2.6, function()
        if stamp == toastStamp then
            toastFrame.Visible = false
        end
    end)
end

-- ─── player bar ───
local bar = New("Frame", { Name = "PlayerBar", Position = UDim2.fromOffset(RAIL_W, WIN_H - PLAYER_H), Size = UDim2.fromOffset(PAGE_W, PLAYER_H), BorderSizePixel = 0 }, win)
Theme.bind(bar, "BackgroundColor3", "Bg")
local barLine = New("Frame", { Size = UDim2.new(1, 0, 0, 2), BackgroundColor3 = Color3.new(1, 1, 1), BorderSizePixel = 0 }, bar)
Rainbow.add(barLine, 0)
local barArt = New("ImageLabel", { Name = "Art", Position = UDim2.fromOffset(10, 8), Size = UDim2.fromOffset(40, 40), BorderSizePixel = 0, ScaleType = Enum.ScaleType.Crop, BackgroundTransparency = 0 }, bar)
Theme.bind(barArt, "BackgroundColor3", "Card")
Corner(barArt, 8)
local barTitle = Label(bar, T("Nothing playing", "Nothing playing"), 13, "Text", { Name = "Title", Position = UDim2.fromOffset(58, 8), Size = UDim2.new(1, -230, 0, 18), Font = Enum.Font.GothamBold })
local barArtist = Label(bar, T("Search for a song to start", "Search for a song to start"), 11, "Sub", { Name = "Artist", Position = UDim2.fromOffset(58, 27), Size = UDim2.new(1, -230, 0, 14) })
local controls = New("Frame", { Name = "Controls", AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -10, 0, 6), Size = UDim2.fromOffset(140, 42), BackgroundTransparency = 1 }, bar)
List(controls, 8, true, Enum.HorizontalAlignment.Right, Enum.VerticalAlignment.Center)
Button(controls, { Name = "Prev", icon = "prev", iconSize = 16, style = "ghost", Size = UDim2.fromOffset(32, 32), LayoutOrder = 1, onClick = function() Player.prev() end })
local playBtn = Button(controls, { Name = "PlayPause", Size = UDim2.fromOffset(42, 42), radius = 21, LayoutOrder = 2, onClick = function() Player.toggle() end })
local centered = { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5) }
local playGlyph = Icon(playBtn, "play", 18, "Text", centered)
local pauseGlyph = Icon(playBtn, "pause", 18, "Text", centered)
pauseGlyph.holder.Visible = false
Button(controls, { Name = "Next", icon = "next", iconSize = 16, style = "ghost", Size = UDim2.fromOffset(32, 32), LayoutOrder = 3, onClick = function() Player.next(false) end })
local curLabel = Label(bar, "0:00", 10, "Dim", { Name = "Cur", Position = UDim2.fromOffset(10, 47), Size = UDim2.fromOffset(34, 12) })
local totLabel = Label(bar, "0:00", 10, "Dim", { Name = "Tot", AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -10, 0, 47), Size = UDim2.fromOffset(34, 12), TextXAlignment = Enum.TextXAlignment.Right })
local seek = Slider(bar, { Name = "Seek", Size = UDim2.new(1, -108, 0, 12), Position = UDim2.fromOffset(54, 46), onChange = function(f) Player.seekTo(f) end })

function UI.setTrack(track)
    barTitle.Text = track and track.title or "Nothing playing"
    barArtist.Text = track and track.artist or "Search for a song to start"
    barArt.Image = ""
    if track then
        Cache.image(track.art, function(asset)
            if Player.current == track then
                barArt.Image = asset
            end
        end)
    end
end
local playingNow = false
function UI.setPlaying(on)
    if playingNow ~= on then
        playingNow = on
        playGlyph.holder.Visible = not on
        pauseGlyph.holder.Visible = on
        UI.onPlaying(on)
    end
end
UI.onPlaying = function() end
function UI.setProgress(frac, cur, total)
    seek.set(frac)
    curLabel.Text = fmtTime(cur)
    totLabel.Text = fmtTime(total)
end
function UI.setStatus(text)
    barArtist.Text = text
end

-- keyboard: RightShift hides and shows the window
track(UserInputService.InputBegan:Connect(function(input, processed)
    if not processed and input.KeyCode == Enum.KeyCode.RightShift then
        setMinimized(holder.Visible)
    end
end))

-- ─── files and cache ───
FS.mk(DIR .. "/cache")
FS.mk(DIR .. "/library")
FS.mk(DIR .. "/art")
local HOOKS = type(env.NOVATUNES_HOOKS) == "table" and env.NOVATUNES_HOOKS or {}

local function safeName(s)
    return (tostring(s):gsub("[^%w_%-]", "_"))
end
local function hash(s)
    local h = 5381
    for i = 1, #s do
        h = (h * 33 + string.byte(s, i)) % 4294967296
    end
    return string.format("%08x", h)
end
local function assetOf(path)
    if not Caps.asset then
        return nil
    end
    local ok, a = pcall(Caps.asset, path)
    return ok and a or nil
end

Cache.mem = {}
Cache.queue, Cache.active = {}, 0
function Cache.pathFor(track)
    return string.format("%s/cache/%s_%s.mp3", DIR, safeName(track.source or "x"), safeName(track.id))
end
function Cache.touch(path)
    Store.data.cache[path] = os.time()
    Store.queue()
end
-- Keeps at most cacheMax tracks. Library files and the track in use are never removed.
function Cache.evict(keepPath)
    local entries = {}
    for path, t in pairs(Store.data.cache) do
        entries[#entries + 1] = { path, t }
    end
    if #entries <= Store.data.cacheMax then
        return
    end
    table.sort(entries, function(a, b)
        return a[2] < b[2]
    end)
    local excess = #entries - Store.data.cacheMax
    for _, e in ipairs(entries) do
        if excess <= 0 then
            break
        end
        if e[1] ~= keepPath then
            FS.del(e[1])
            Store.data.cache[e[1]] = nil
            excess = excess - 1
        end
    end
    Store.queue()
end
function Cache.clear()
    local n = 0
    for path in pairs(Store.data.cache) do
        FS.del(path)
        n = n + 1
    end
    Store.data.cache = {}
    Store.queue()
    return n
end

-- Cover art and GIF previews: downloaded once, three at a time, shown through the asset loader.
local function imageWorker()
    while Cache.active < 3 and #Cache.queue > 0 and alive do
        local job = table.remove(Cache.queue, 1)
        Cache.active = Cache.active + 1
        task.spawn(function()
            local asset
            if FS.exists(job.path) then
                asset = assetOf(job.path)
            else
                local body = http({ Url = job.url, Method = "GET" })
                if body and #body > 100 and #body < 3000000 then
                    FS.write(job.path, body)
                    asset = assetOf(job.path)
                end
            end
            Cache.mem[job.url] = asset or false
            for _, cb in ipairs(job.callbacks) do
                pcall(cb, asset)
            end
            Cache.active = Cache.active - 1
            imageWorker()
        end)
    end
end
function Cache.image(url, cb)
    if type(url) ~= "string" or not url:match("^https://") or not Caps.files or not Caps.asset then
        return
    end
    local known = Cache.mem[url]
    if known ~= nil then
        if known then
            cb(known)
        end
        return
    end
    for _, job in ipairs(Cache.queue) do
        if job.url == url then
            job.callbacks[#job.callbacks + 1] = cb
            return
        end
    end
    Cache.queue[#Cache.queue + 1] = { url = url, path = DIR .. "/art/" .. hash(url) .. ".png", callbacks = { cb } }
    imageWorker()
end

-- ─── music sources ───
local AUDIUS = "https://api.audius.co/v1"
local function normAudius(t)
    local art = t.artwork or {}
    return {
        source = "audius", id = tostring(t.id), title = t.title or "Unknown", artist = (t.user and (t.user.name or t.user.handle)) or "Unknown",
        duration = tonumber(t.duration) or 0, art = art["150x150"] or art["480x480"], artBig = art["480x480"] or art["1000x1000"],
        downloadable = t.is_downloadable == true or (type(t.download) == "table" and t.download.is_downloadable == true),
    }
end
local function audiusList(path)
    local body, err = http({ Url = AUDIUS .. path, Method = "GET" })
    if not body then
        return nil, err
    end
    local data = jsonDecode(body)
    if type(data) ~= "table" or type(data.data) ~= "table" then
        return nil, "unexpected answer"
    end
    local out = {}
    for _, t in ipairs(data.data) do
        if type(t) == "table" and t.id and t.is_streamable ~= false then
            out[#out + 1] = normAudius(t)
        end
    end
    return out
end
Providers.audius = {
    id = "audius", label = "Audius",
    search = function(query, page)
        return audiusList(string.format("/tracks/search?query=%s&limit=25&offset=%d&app_name=%s", HttpService:UrlEncode(query), ((page or 1) - 1) * 25, APP))
    end,
    trending = function()
        return audiusList("/tracks/trending?limit=25&app_name=" .. APP)
    end,
    fetch = function(track, dest)
        local body, err = http({ Url = string.format("%s/tracks/%s/stream?app_name=%s", AUDIUS, track.id, APP), Method = "GET" })
        if not body then
            return false, err
        end
        if #body < 2000 or string.sub(body, 1, 1) == "{" then
            return false, "the server did not send audio"
        end
        return FS.write(dest, body) or false, "could not save the file"
    end,
}
-- A source supplied through getgenv().NOVATUNES_HOOKS (see the top of this file)
if type(HOOKS.search) == "function" then
    Providers.custom = {
        id = "custom", label = "Custom",
        search = function(query, page)
            local ok, r = pcall(HOOKS.search, query, page)
            if ok and type(r) == "table" then
                for _, t in ipairs(r) do
                    t.source = "custom"
                    t.id = tostring(t.id)
                end
                return r
            end
            return nil, ok and "no results" or tostring(r)
        end,
        fetch = function(track, dest)
            if type(HOOKS.fetch) ~= "function" then
                return false, "no fetch hook"
            end
            local ok, r = pcall(HOOKS.fetch, track, dest)
            if not ok then
                return false, tostring(r)
            end
            if r == true then
                return FS.exists(dest), "the hook did not write the file"
            elseif type(r) == "string" and r:match("^https://") then
                local body, err = http({ Url = r, Method = "GET" })
                return body ~= nil and FS.write(dest, body), err
            elseif type(r) == "string" then
                return FS.write(dest, r)
            end
            return false, "the hook returned nothing usable"
        end,
    }
end
Providers.order = HOOKS.search and { "custom", "audius" } or { "audius" }
function Providers.get(id)
    return Providers[id] or Providers.audius
end

-- ─── library: saved tracks. Only downloadable tracks keep a file; others are bookmarks that stream. ───
function Library.find(track)
    for i, t in ipairs(Store.data.library) do
        if t.source == track.source and t.id == track.id then
            return t, i
        end
    end
end
function Library.pathFor(track)
    return string.format("%s/library/%s_%s.mp3", DIR, safeName(track.source), safeName(track.id))
end
function Library.localFile(track)
    local item = Library.find(track)
    if item and item.file and FS.exists(item.file) then
        return item.file
    end
end
-- Saves a track. Returns true when a file was kept, false when it was only bookmarked.
function Library.add(track)
    if Library.find(track) then
        return nil, "already saved"
    end
    local item = { source = track.source, id = track.id, title = track.title, artist = track.artist, duration = track.duration, art = track.art, downloadable = track.downloadable }
    local kept = false
    if track.downloadable and Caps.files then
        local dest = Library.pathFor(track)
        local cached = Cache.pathFor(track)
        local bytes = FS.exists(cached) and FS.read(cached)
        if bytes and FS.write(dest, bytes) then
            kept = true
        elseif Providers.get(track.source).fetch(track, dest) then
            kept = true
        end
        if kept then
            item.file = dest
        end
    end
    Store.data.library[#Store.data.library + 1] = item
    Store.queue()
    return kept
end
function Library.remove(track)
    local item, i = Library.find(track)
    if item then
        if item.file then
            FS.del(item.file)
        end
        table.remove(Store.data.library, i)
        Store.queue()
    end
end

-- ─── player ───
Player.queue, Player.index, Player.current, Player.token = {}, 0, nil, 0
Player.sound = New("Sound", { Name = "NovaTunesAudio", Volume = Store.data.volume, Looped = false }, SoundService)

-- Finds the audio file for a track (library, cache, or a fresh download). Blocks, so call it from a task.
function Player.getFile(track)
    if not Caps.files or not Caps.asset then
        return nil, "This executor cannot save files, so music cannot play"
    end
    local saved = Library.localFile(track)
    if saved then
        return saved
    end
    local path = Cache.pathFor(track)
    if FS.exists(path) then
        Cache.touch(path)
        return path
    end
    local ok, err = Providers.get(track.source).fetch(track, path)
    if not ok then
        return nil, "Could not get this track" .. (err and (": " .. tostring(err)) or "")
    end
    Cache.touch(path)
    Cache.evict(path)
    return path
end

function Player.start(track)
    Player.token = Player.token + 1
    local token = Player.token
    Player.current = track
    pcall(function()
        Player.sound:Stop()
    end)
    UI.setTrack(track)
    UI.setPlaying(false)
    UI.setProgress(0, 0, track.duration)
    UI.setStatus(T("Loading...", "Loading..."))
    UI.refreshNow()
    task.spawn(function()
        local path, err = Player.getFile(track)
        if token ~= Player.token or not alive then
            return
        end
        if not path then
            UI.toast(err or "Could not load this track", "err")
            UI.setStatus(T("Could not load", "Could not load"))
            if Store.data.autoNext and #Player.queue > 1 then
                task.delay(1.2, function()
                    if token == Player.token then
                        Player.next(true)
                    end
                end)
            end
            return
        end
        Player.sound.SoundId = assetOf(path) or ""
        local started = os.clock()
        while not Player.sound.IsLoaded and os.clock() - started < 12 and token == Player.token do
            task.wait(0.1)
        end
        if token ~= Player.token or not alive then
            return
        end
        if not Player.sound.IsLoaded then
            UI.toast(T("The audio could not be loaded", "The audio could not be loaded"), "err")
            UI.setStatus(T("Could not load", "Could not load"))
            return
        end
        Player.sound.TimePosition = 0
        Player.sound:Play()
        UI.setPlaying(true)
        UI.setStatus(track.artist)
    end)
end

function Player.playList(list, i)
    Player.queue = {}
    for _, t in ipairs(list) do
        Player.queue[#Player.queue + 1] = t
    end
    Player.index = clamp(i or 1, 1, #Player.queue)
    if #Player.queue > 0 then
        Player.start(Player.queue[Player.index])
    end
end
function Player.enqueue(track)
    Player.queue[#Player.queue + 1] = track
    if not Player.current then
        Player.index = #Player.queue
        Player.start(track)
    else
        UI.toast(T("Added to queue", "Added to queue"))
        UI.refreshNow()
    end
end
function Player.next(auto)
    local n = #Player.queue
    if n == 0 then
        return
    end
    if auto and Store.data.repeatMode == "one" then
        return Player.start(Player.queue[Player.index])
    end
    local i = Player.index + 1
    if Store.data.shuffle and n > 1 then
        repeat
            i = math.random(1, n)
        until i ~= Player.index
    elseif i > n then
        if Store.data.repeatMode == "all" or not auto then
            i = 1
        else
            Player.sound:Stop()
            UI.setPlaying(false)
            UI.setProgress(0, 0, 0)
            return
        end
    end
    Player.index = i
    Player.start(Player.queue[i])
end
function Player.prev()
    if #Player.queue == 0 then
        return
    end
    if Player.sound.TimePosition > 3 then
        Player.sound.TimePosition = 0
        return
    end
    Player.index = math.max(1, Player.index - 1)
    Player.start(Player.queue[Player.index])
end
function Player.toggle()
    if not Player.current then
        if #Player.queue > 0 then
            Player.index = math.max(1, Player.index)
            Player.start(Player.queue[Player.index])
        else
            UI.toast(T("Pick a song first", "Pick a song first"))
        end
        return
    end
    if Player.sound.IsPlaying then
        Player.sound:Pause()
        UI.setPlaying(false)
    elseif Player.sound.IsLoaded then
        Player.sound:Resume()
        UI.setPlaying(true)
    end
end
function Player.seekTo(frac)
    local len = Player.sound.TimeLength
    if len and len > 0 then
        Player.sound.TimePosition = clamp(frac, 0, 1) * len
    end
end
function Player.setVolume(v)
    Store.data.volume = clamp(v, 0, 1)
    Player.sound.Volume = Store.data.volume
    Store.queue()
end
function Player.removeAt(i)
    if i < 1 or i > #Player.queue or i == Player.index then
        return
    end
    table.remove(Player.queue, i)
    if i < Player.index then
        Player.index = Player.index - 1
    end
    UI.refreshNow()
end

track(Player.sound.Ended:Connect(function()
    if Player.current and Store.data.autoNext then
        Player.next(true)
    else
        UI.setPlaying(false)
    end
end))
-- progress bar: ten updates a second, and only while something plays
local tickAcc = 0
track(RunService.Heartbeat:Connect(function(dt)
    tickAcc = tickAcc + dt
    if tickAcc < 0.1 then
        return
    end
    tickAcc = 0
    local s = Player.sound
    if s.IsPlaying and s.TimeLength > 0 then
        UI.setProgress(s.TimePosition / s.TimeLength, s.TimePosition, s.TimeLength)
    end
end))
UI.refreshNow = function() end

-- ─── list helpers ───
local function Scroller(parent, pos, size, name)
    local sf = New("ScrollingFrame", {
        Name = name or "List", Position = pos, Size = size, BackgroundTransparency = 1, BorderSizePixel = 0, ScrollBarThickness = 3,
        CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.Y, ScrollingDirection = Enum.ScrollingDirection.Y,
    }, parent)
    sf.ScrollBarImageColor3 = PALETTE.Stroke
    List(sf, 6)
    Pad(sf, 0, 2, 6, 4)
    return sf
end
local function clearRows(sf)
    for _, c in ipairs(sf:GetChildren()) do
        if c:IsA("GuiObject") then
            c:Destroy()
        end
    end
end

-- One song row. p.onPlay runs when the row is tapped. p.buttons = { { icon, icon2, active(), onClick() } }
-- A button with icon2 shows icon2 instead of icon while active() is true.
local function TrackRow(parent, track, order, p)
    local row = New("Frame", { Name = "Row", LayoutOrder = order, Size = UDim2.new(1, 0, 0, 54), BorderSizePixel = 0 }, parent)
    Theme.bind(row, "BackgroundColor3", "Card")
    Corner(row, 10)
    local edge = New("UIStroke", { Thickness = 1.4, Color = Color3.new(1, 1, 1), Transparency = 1, ApplyStrokeMode = Enum.ApplyStrokeMode.Border }, row)
    local edgeLit = false
    local art = New("ImageLabel", { Name = "Art", Position = UDim2.fromOffset(7, 7), Size = UDim2.fromOffset(40, 40), BorderSizePixel = 0, ScaleType = Enum.ScaleType.Crop }, row)
    Theme.bind(art, "BackgroundColor3", "Field")
    Corner(art, 8)
    Cache.image(track.art, function(asset)
        if art.Parent then
            art.Image = asset
        end
    end)
    local buttons = p.buttons or {}
    local right = 12 + #buttons * 34
    Label(row, track.title, 13, "Text", { Name = "Title", Position = UDim2.fromOffset(56, 9), Size = UDim2.new(1, -56 - right, 0, 17), Font = Enum.Font.GothamBold })
    local meta = track.artist .. (track.duration and track.duration > 0 and ("  -  " .. fmtTime(track.duration)) or "")
    Label(row, meta, 11, "Sub", { Name = "Meta", Position = UDim2.fromOffset(56, 28), Size = UDim2.new(1, -56 - right, 0, 15) })
    local hit = New("TextButton", { Name = "Hit", Size = UDim2.new(1, -right, 1, 0), BackgroundTransparency = 1, Text = "" }, row)
    if not touchOnly then
        local neon = edge
        hit.MouseEnter:Connect(function()
            if not edgeLit then
                edgeLit = true
                Rainbow.add(neon, 0)
            end
            tween(neon, 0.15, { Transparency = 0.3 })
        end)
        hit.MouseLeave:Connect(function()
            tween(neon, 0.25, { Transparency = 1 })
        end)
    end
    hit.MouseButton1Click:Connect(function()
        Sfx.play("tick")
        if p.onPlay then
            p.onPlay()
        end
    end)
    for i, spec in ipairs(buttons) do
        local btn = Button(row, { Name = "Act" .. i, style = "ghost", Size = UDim2.fromOffset(30, 30), AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -8 - (#buttons - i) * 34, 0.5, 0), onClick = function()
            spec.onClick()
        end })
        local a = Icon(btn, spec.icon, 16, "Sub", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5) })
        local b = spec.icon2 and Icon(btn, spec.icon2, 16, "Good", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5) })
        spec.refresh = function()
            local on = spec.active and spec.active() or false
            a.holder.Visible = not (on and b)
            if b then
                b.holder.Visible = on
            end
        end
        spec.refresh()
    end
    return row
end

local function TextBlock(parent, text, order)
    return Label(parent, text, 12, "Dim", { Name = "Note", LayoutOrder = order or 0, Size = UDim2.new(1, 0, 0, 40), TextXAlignment = Enum.TextXAlignment.Center, TextWrapped = true })
end

-- saves or removes a track from the library without freezing the interface
local function toggleSaved(track, after)
    if Library.find(track) then
        Library.remove(track)
        UI.toast(T("Removed from library", "Removed from library"))
        if after then after() end
    else
        UI.toast(T("Saving...", "Saving..."))
        task.spawn(function()
            local kept, why = Library.add(track)
            if why then
                UI.toast(why, "err")
            elseif kept then
                UI.toast(T("Saved to your library (offline)", "Saved to your library (offline)"))
            else
                UI.toast(T("Added to library (streams, no file kept)", "Added to library (streams, no file kept)"))
            end
            if after then after() end
        end)
    end
end
local function trackButtons(track, refreshAll)
    local save = { icon = "download", icon2 = "check", active = function() return Library.find(track) ~= nil end }
    save.onClick = function()
        toggleSaved(track, function()
            save.refresh()
            if refreshAll then refreshAll() end
        end)
    end
    return {
        { icon = "plus", onClick = function() Player.enqueue(track) end },
        save,
    }
end

-- ─── page: Search ───
local searchPage = Pages.create("search")
local Search = { results = {}, token = 0, source = Providers.order[1], title = "" }
local searchInput, searchList, searchTitle
local function showResults(list, title)
    Search.results = list
    searchTitle.Text = title
    clearRows(searchList)
    if #list == 0 then
        TextBlock(searchList, T("Nothing found. Try other words.", "Nothing found. Try other words."))
        return
    end
    for i, t in ipairs(list) do
        TrackRow(searchList, t, i, { onPlay = function() Player.playList(list, i) end, buttons = trackButtons(t) })
    end
end
function Search.run(query)
    query = trim(query)
    Search.token = Search.token + 1
    local token = Search.token
    local provider = Providers.get(Search.source)
    searchTitle.Text = T("Searching...", "Searching...")
    task.spawn(function()
        local list, err
        if query == "" then
            if provider.trending then
                list, err = provider.trending()
            else
                list = {}
            end
        else
            list, err = provider.search(query, 1)
        end
        if token ~= Search.token or not alive then
            return
        end
        if not list then
            searchTitle.Text = T("Search failed", "Search failed")
            UI.toast(tostring(err or "Could not search"), "err")
            return
        end
        showResults(list, query == "" and T("Trending now", "Trending now") or (T("Results for ", "Results for ") .. query))
    end)
end
do
    searchInput = Input(searchPage, { Name = "SearchInput", Size = UDim2.new(1, -112, 0, 36), Position = UDim2.fromOffset(12, 10), placeholder = T("Search songs and artists", "Search songs and artists"), onEnter = function(text) Search.run(text) end })
    Button(searchPage, { Name = "SearchGo", text = T("Search", "Search"), Size = UDim2.fromOffset(86, 36), AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -12, 0, 10), onClick = function() Search.run(searchInput.box.Text) end })
    searchTitle = Label(searchPage, T("Trending now", "Trending now"), 12, "Sub", { Name = "Heading", Position = UDim2.fromOffset(14, 52), Size = UDim2.new(1, -28, 0, 16), Font = Enum.Font.GothamBold })
    if #Providers.order > 1 then
        local sourceBtn
        sourceBtn = Button(searchPage, { Name = "Source", text = Providers.get(Search.source).label, Size = UDim2.fromOffset(80, 20), AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -12, 0, 50), radius = 6, TextSize = 10, onClick = function()
            local i = table.find(Providers.order, Search.source) or 1
            Search.source = Providers.order[i % #Providers.order + 1]
            sourceBtn.Text = Providers.get(Search.source).label
            Search.run(searchInput.box.Text)
        end })
    end
    searchList = Scroller(searchPage, UDim2.fromOffset(12, 74), UDim2.new(1, -24, 1, -82), "Results")
end
Pages.onShow.search = function()
    if #Search.results == 0 and Search.token == 0 then
        Search.run("")
    end
end

-- ─── page: Now playing ───
local nowPage = Pages.create("now")
local nowArt = New("ImageLabel", { Name = "BigArt", Position = UDim2.fromOffset(14, 12), Size = UDim2.fromOffset(112, 112), BorderSizePixel = 0, ScaleType = Enum.ScaleType.Crop }, nowPage)
Theme.bind(nowArt, "BackgroundColor3", "Card")
Corner(nowArt, 14)
local nowArtEdge = New("UIStroke", { Thickness = 2, Color = Color3.new(1, 1, 1), ApplyStrokeMode = Enum.ApplyStrokeMode.Border }, nowArt)
Rainbow.add(nowArtEdge, 30)
local nowTitle = Label(nowPage, T("Nothing playing", "Nothing playing"), 17, "Text", { Name = "NowTitle", Position = UDim2.fromOffset(142, 14), Size = UDim2.new(1, -156, 0, 24), Font = Enum.Font.GothamBold })
local nowArtist = Label(nowPage, "", 13, "Sub", { Name = "NowArtist", Position = UDim2.fromOffset(142, 40), Size = UDim2.new(1, -156, 0, 18) })
local nowSource = Label(nowPage, "", 11, "Dim", { Name = "NowSource", Position = UDim2.fromOffset(142, 60), Size = UDim2.new(1, -156, 0, 14) })
local modeRow = New("Frame", { Name = "Modes", Position = UDim2.fromOffset(138, 80), Size = UDim2.new(1, -152, 0, 36), BackgroundTransparency = 1 }, nowPage)
List(modeRow, 6, true, Enum.HorizontalAlignment.Left, Enum.VerticalAlignment.Center)
local shuffleIc = select(2, Button(modeRow, { Name = "Shuffle", icon = "shuffle", iconSize = 16, iconKey = "Dim", style = "ghost", Size = UDim2.fromOffset(34, 32), LayoutOrder = 1, onClick = function()
    Store.data.shuffle = not Store.data.shuffle
    Store.queue()
    UI.refreshNow()
end }))
local repeatBtn, repeatIc = Button(modeRow, { Name = "Repeat", icon = "repeat", iconSize = 16, iconKey = "Dim", style = "ghost", Size = UDim2.fromOffset(34, 32), LayoutOrder = 2, onClick = function()
    local m = Store.data.repeatMode
    Store.data.repeatMode = m == "off" and "all" or (m == "all" and "one" or "off")
    Store.queue()
    UI.refreshNow()
end })
local repeatTag = Label(repeatBtn, "", 9, "Text", { Position = UDim2.new(1, -12, 0, 0), Size = UDim2.fromOffset(12, 12), Font = Enum.Font.GothamBold, TextXAlignment = Enum.TextXAlignment.Center })
local saveSpec = { icon = "download", icon2 = "check", active = function() return Player.current ~= nil and Library.find(Player.current) ~= nil end }
local saveBtn = Button(modeRow, { Name = "SaveNow", style = "ghost", Size = UDim2.fromOffset(34, 32), LayoutOrder = 3, onClick = function()
    if Player.current then
        toggleSaved(Player.current, function() saveSpec.refresh() end)
    end
end })
local saveA = Icon(saveBtn, "download", 16, "Dim", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5) })
local saveB = Icon(saveBtn, "check", 16, "Good", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5) })
saveSpec.refresh = function()
    local on = saveSpec.active()
    saveA.holder.Visible, saveB.holder.Visible = not on, on
end
Icon(nowPage, "volume", 16, "Dim", { Position = UDim2.fromOffset(142, 126) })
local volume = Slider(nowPage, { Name = "Volume", Size = UDim2.new(1, -190, 0, 12), Position = UDim2.fromOffset(166, 128), value = Store.data.volume, onChange = function(v) Player.setVolume(v) end })
Label(nowPage, T("UP NEXT", "UP NEXT"), 10, "Dim", { Name = "QueueHeading", Position = UDim2.fromOffset(16, 148), Size = UDim2.fromOffset(100, 14), Font = Enum.Font.GothamBold })
local queueList = Scroller(nowPage, UDim2.fromOffset(12, 164), UDim2.new(1, -24, 1, -170), "Queue")

local function refreshNow()
    local t = Player.current
    nowTitle.Text = t and t.title or T("Nothing playing", "Nothing playing")
    nowArtist.Text = t and t.artist or T("Pick a song from Search", "Pick a song from Search")
    nowSource.Text = t and (t.source == "audius" and "Audius" or "Custom source") or ""
    nowArt.Image = ""
    if t then
        Cache.image(t.artBig or t.art, function(asset)
            if Player.current == t then
                nowArt.Image = asset
            end
        end)
    end
    shuffleIc.setKey(Store.data.shuffle and "Accent2" or "Dim")
    repeatIc.setKey(Store.data.repeatMode ~= "off" and "Accent2" or "Dim")
    repeatTag.Text = Store.data.repeatMode == "one" and "1" or ""
    saveSpec.refresh()
    clearRows(queueList)
    if #Player.queue == 0 then
        TextBlock(queueList, T("The queue is empty. Tap + on a song to add it.", "The queue is empty. Tap + on a song to add it."))
        return
    end
    for i, q in ipairs(Player.queue) do
        local mine = i == Player.index
        local row = TrackRow(queueList, q, i, {
            onPlay = function()
                Player.index = i
                Player.start(Player.queue[i])
            end,
            buttons = mine and {} or { { icon = "close", onClick = function() Player.removeAt(i) end } },
        })
        if mine then
            row.Title.TextColor3 = Color3.new(1, 1, 1)
            Rainbow.add(row.Title, 0)
        end
    end
end
UI.refreshNow = refreshNow
UI.onPlaying = function() end
Pages.onShow.now = refreshNow

-- ─── page: Library ───
local libPage = Pages.create("library")
Label(libPage, T("Your library", "Your library"), 15, "Text", { Name = "LibTitle", Position = UDim2.fromOffset(14, 12), Size = UDim2.fromOffset(190, 20), Font = Enum.Font.GothamBold })
local libInfo = Label(libPage, "", 11, "Dim", { Name = "LibInfo", Position = UDim2.fromOffset(14, 34), Size = UDim2.fromOffset(250, 14) })
local libList
local function refreshLibrary()
    local items = Store.data.library
    local cached = 0
    for _ in pairs(Store.data.cache) do
        cached = cached + 1
    end
    libInfo.Text = string.format(T("%d saved  -  %d cached", "%d saved  -  %d cached"), #items, cached)
    clearRows(libList)
    if #items == 0 then
        TextBlock(libList, T("Nothing saved yet. Tap the download arrow on a song.", "Nothing saved yet. Tap the download arrow on a song."))
        return
    end
    for i, t in ipairs(items) do
        local view = { source = t.source, id = t.id, title = t.title, artist = t.artist, duration = t.duration, art = t.art, downloadable = t.downloadable }
        TrackRow(libList, view, i, {
            onPlay = function() Player.playList(items, i) end,
            buttons = { { icon = "trash", onClick = function() Library.remove(view); refreshLibrary() end } },
        })
    end
end
Button(libPage, { Name = "PlayAll", text = T("Play all", "Play all"), Size = UDim2.fromOffset(84, 28), AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -108, 0, 12), onClick = function()
    if #Store.data.library > 0 then
        Player.playList(Store.data.library, 1)
    end
end })
Button(libPage, { Name = "ClearCache", text = T("Clear cache", "Clear cache"), Size = UDim2.fromOffset(88, 28), AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -12, 0, 12), onClick = function()
    local n = Cache.clear()
    UI.toast(string.format(T("Cleared %d cached tracks", "Cleared %d cached tracks"), n))
    refreshLibrary()
end })
libList = Scroller(libPage, UDim2.fromOffset(12, 58), UDim2.new(1, -24, 1, -66), "Saved")
Pages.onShow.library = refreshLibrary

-- ─── chat and GIFs ───
-- Chat server: getgenv().NOVATUNES_CHAT_URL, or hooks (chatSend / chatPoll). Plain HTTP:
--   GET  <url>/messages?after=<id>&limit=60   ->  { "messages": [ { id, uid, name, text, gif, t } ] }
--   POST <url>/send   { uid, name, text, gif }  ->  { "ok": true }
-- GIF search: getgenv().NOVATUNES_TENOR_KEY (free Tenor key), or the gifSearch hook.
local function chatBase()
    local url = env.NOVATUNES_CHAT_URL or Store.data.chatUrl
    if type(url) == "string" and url:match("^https?://") then
        return (url:gsub("/+$", ""))
    end
end
function Chat.enabled()
    return HOOKS.chatSend ~= nil or chatBase() ~= nil
end

Chat.messages, Chat.seen, Chat.lastId, Chat.lastSent = {}, {}, 0, 0
local GIF_HOSTS = { "^https://media%.tenor%.com/", "^https://c%.tenor%.com/", "^https://media1%.tenor%.com/" }
local function gifUrlOk(url)
    if type(url) ~= "string" or #url > 300 then
        return false
    end
    for _, pattern in ipairs(GIF_HOSTS) do
        if url:match(pattern) then
            return true
        end
    end
    return false
end
-- Everything that comes from the network is cleaned before it is shown
function Chat.clean(m)
    if type(m) ~= "table" or m.id == nil then
        return nil
    end
    local text = tostring(m.text or ""):gsub("%c", " ")
    local name = tostring(m.name or "?"):gsub("%c", " ")
    local gif
    if type(m.gif) == "table" and gifUrlOk(m.gif.preview) and gifUrlOk(m.gif.webm) then
        gif = { preview = m.gif.preview, webm = m.gif.webm }
    end
    if text == "" and not gif then
        return nil
    end
    return { id = tonumber(m.id) or 0, uid = tostring(m.uid or "0"), name = string.sub(name, 1, 24), text = string.sub(text, 1, 200), gif = gif }
end

local chatPage = Pages.create("chat")
local chatList, chatStatus, chatInput, gifPanel
local function hueOf(uid)
    return Color3.fromHSV((tonumber(uid) or 0) % 360 / 360, 0.55, 1)
end
local playGif
local function renderChat()
    clearRows(chatList)
    if not Chat.enabled() then
        TextBlock(chatList, T("Chat is off. Set getgenv().NOVATUNES_CHAT_URL to your chat server, or use the chat hooks (see the top of this file).", "Chat is off. Set getgenv().NOVATUNES_CHAT_URL to your chat server, or use the chat hooks (see the top of this file)."))
        return
    end
    local shown = 0
    for _, m in ipairs(Chat.messages) do
        if not Store.data.muted[m.uid] then
            shown = shown + 1
            local row = New("Frame", { Name = "Msg", LayoutOrder = shown, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, BackgroundTransparency = 1 }, chatList)
            List(row, 2)
            local who = New("TextButton", { Name = "Who", Size = UDim2.new(1, 0, 0, 14), BackgroundTransparency = 1, Text = m.name, Font = Enum.Font.GothamBold, TextSize = 11, TextXAlignment = Enum.TextXAlignment.Left, TextColor3 = hueOf(m.uid), LayoutOrder = 1 }, row)
            who.MouseButton1Click:Connect(function()
                if m.uid ~= tostring(lp.UserId) then
                    Store.data.muted[m.uid] = true
                    Store.queue()
                    UI.toast(string.format(T("Muted %s", "Muted %s"), m.name))
                    renderChat()
                end
            end)
            if m.text ~= "" then
                Label(row, m.text, 12, "Text", { Name = "Text", Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, TextWrapped = true, TextTruncate = Enum.TextTruncate.None, TextYAlignment = Enum.TextYAlignment.Top, LayoutOrder = 2 })
            end
            if m.gif then
                local box = New("TextButton", { Name = "Gif", Size = UDim2.fromOffset(150, 96), BorderSizePixel = 0, Text = "", AutoButtonColor = false, LayoutOrder = 3, ClipsDescendants = true }, row)
                Theme.bind(box, "BackgroundColor3", "Field")
                Corner(box, 10)
                local still = New("ImageLabel", { Name = "Still", Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, ScaleType = Enum.ScaleType.Crop }, box)
                Cache.image(m.gif.preview, function(asset)
                    if still.Parent then
                        still.Image = asset
                    end
                end)
                local badge = Icon(box, "play", 18, "Text", { AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5) })
                box.MouseButton1Click:Connect(function()
                    Sfx.play("tick")
                    playGif(box, still, badge, m.gif)
                end)
            end
        end
    end
    if shown == 0 then
        TextBlock(chatList, T("No messages yet. Say hi!", "No messages yet. Say hi!"))
    end
    task.defer(function()
        pcall(function()
            chatList.CanvasPosition = Vector2.new(0, 1e6)
        end)
    end)
end

-- Only one GIF plays at a time. Tenor serves them as small WebM clips, played in a looping VideoFrame.
local activeVideo
function playGif(box, still, badge, gif)
    if activeVideo then
        pcall(function()
            activeVideo:Destroy()
        end)
        activeVideo = nil
    end
    badge.holder.Visible = false
    task.spawn(function()
        local path = DIR .. "/art/" .. hash(gif.webm) .. ".webm"
        if not FS.exists(path) then
            local body = http({ Url = gif.webm, Method = "GET" })
            if not body or #body > 4000000 or not FS.write(path, body) then
                badge.holder.Visible = true
                return
            end
        end
        local asset = assetOf(path)
        if not asset or not box.Parent then
            badge.holder.Visible = true
            return
        end
        activeVideo = New("VideoFrame", { Name = "Clip", Size = UDim2.fromScale(1, 1), Looped = true, Volume = 0, BorderSizePixel = 0, Video = asset }, box)
        pcall(function()
            activeVideo:Play()
        end)
    end)
end

local function appendMessages(list)
    local added = false
    for _, raw in ipairs(list or {}) do
        local m = Chat.clean(raw)
        if m and not Chat.seen[m.id] then
            Chat.seen[m.id] = true
            Chat.messages[#Chat.messages + 1] = m
            Chat.lastId = math.max(Chat.lastId, m.id)
            added = true
        end
    end
    while #Chat.messages > 80 do
        table.remove(Chat.messages, 1)
    end
    return added
end
function Chat.poll()
    if Chat.polling then
        return false
    end
    Chat.polling = true
    local result = Chat.pollOnce()
    Chat.polling = false
    return result
end
function Chat.pollOnce()
    local list
    if HOOKS.chatPoll then
        local ok, r = pcall(HOOKS.chatPoll, Chat.lastId)
        list = ok and r or nil
    else
        local base = chatBase()
        if not base then
            return false
        end
        local body = http({ Url = string.format("%s/messages?after=%d&limit=60", base, math.floor(Chat.lastId)), Method = "GET" })
        local data = body and jsonDecode(body)
        list = type(data) == "table" and data.messages or nil
    end
    chatStatus.Text = list and T("Online", "Online") or T("Offline", "Offline")
    chatStatus.TextColor3 = themeColor(list and "Good" or "Bad")
    if list and appendMessages(list) then
        if Pages.current == "chat" then
            renderChat()
        end
        return true
    end
    return false
end
function Chat.send(text, gif)
    text = trim(tostring(text or "")):gsub("%c", " ")
    if text == "" and not gif then
        return false
    end
    if os.clock() - Chat.lastSent < 1.2 then
        UI.toast(T("Slow down a little", "Slow down a little"), "err")
        return false
    end
    if not Chat.enabled() then
        UI.toast(T("Chat is not set up", "Chat is not set up"), "err")
        return false
    end
    Chat.lastSent = os.clock()
    local msg = { uid = tostring(lp.UserId), name = (lp.DisplayName ~= "" and lp.DisplayName or lp.Name), text = string.sub(text, 1, 200), gif = gif }
    task.spawn(function()
        local ok
        if HOOKS.chatSend then
            local good, r = pcall(HOOKS.chatSend, msg)
            ok = good and r ~= false
        else
            local body = http({ Url = chatBase() .. "/send", Method = "POST", Headers = { ["Content-Type"] = "application/json" }, Body = jsonEncode(msg) })
            ok = body ~= nil
        end
        if not ok then
            UI.toast(T("The message was not sent", "The message was not sent"), "err")
        else
            Chat.poll()
        end
    end)
    return true
end

-- Tenor search (or the gifSearch hook). Returns { { id, preview, webm } }
function Chat.gifSearch(query)
    if HOOKS.gifSearch then
        local ok, r = pcall(HOOKS.gifSearch, query)
        return ok and r or nil, ok and nil or tostring(r)
    end
    local key = env.NOVATUNES_TENOR_KEY or Store.data.tenorKey
    if type(key) ~= "string" or key == "" then
        return nil, "No Tenor key. Set getgenv().NOVATUNES_TENOR_KEY"
    end
    local endpoint = trim(query) == "" and "featured" or "search"
    local url = string.format("https://tenor.googleapis.com/v2/%s?q=%s&key=%s&client_key=%s&limit=18&media_filter=tinywebm,gifpreview", endpoint, HttpService:UrlEncode(trim(query)), HttpService:UrlEncode(key), APP)
    local body, err = http({ Url = url, Method = "GET" })
    local data = body and jsonDecode(body)
    if type(data) ~= "table" or type(data.results) ~= "table" then
        return nil, err or "unexpected answer"
    end
    local out = {}
    for _, r in ipairs(data.results) do
        local f = type(r.media_formats) == "table" and r.media_formats or {}
        local preview, webm = f.gifpreview and f.gifpreview.url, f.tinywebm and f.tinywebm.url
        if gifUrlOk(preview) and gifUrlOk(webm) then
            out[#out + 1] = { id = tostring(r.id), preview = preview, webm = webm }
        end
    end
    return out
end

-- page layout
Label(chatPage, T("Global chat", "Global chat"), 15, "Text", { Name = "ChatTitle", Position = UDim2.fromOffset(14, 12), Size = UDim2.fromOffset(160, 20), Font = Enum.Font.GothamBold })
chatStatus = Label(chatPage, "", 11, "Dim", { Name = "ChatStatus", AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -14, 0, 15), Size = UDim2.fromOffset(120, 14), TextXAlignment = Enum.TextXAlignment.Right })
chatList = Scroller(chatPage, UDim2.fromOffset(12, 40), UDim2.new(1, -24, 1, -92), "Messages")
chatInput = Input(chatPage, { Name = "ChatInput", Size = UDim2.new(1, -108, 0, 36), Position = UDim2.new(0, 12, 1, -46), placeholder = T("Write a message", "Write a message"), onEnter = function(text)
    if Chat.send(text) then
        chatInput.box.Text = ""
    end
end })
Button(chatPage, { Name = "GifToggle", icon = "gif", iconSize = 20, Size = UDim2.fromOffset(36, 36), AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -54, 1, -46), onClick = function()
    gifPanel.Visible = not gifPanel.Visible
    if gifPanel.Visible and not gifPanel.loaded then
        gifPanel.run("")
    end
end })
Button(chatPage, { Name = "SendBtn", icon = "send", iconSize = 16, Size = UDim2.fromOffset(36, 36), AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -12, 1, -46), onClick = function()
    if Chat.send(chatInput.box.Text) then
        chatInput.box.Text = ""
    end
end })

-- GIF picker: a panel over the message list
gifPanel = New("Frame", { Name = "GifPanel", Position = UDim2.fromOffset(12, 40), Size = UDim2.new(1, -24, 1, -92), BorderSizePixel = 0, Visible = false, ZIndex = 5 }, chatPage)
Theme.bind(gifPanel, "BackgroundColor3", "Panel")
Corner(gifPanel, 12)
local gifEdge = New("UIStroke", { Thickness = 1.6, Color = Color3.new(1, 1, 1), ApplyStrokeMode = Enum.ApplyStrokeMode.Border }, gifPanel)
Rainbow.add(gifEdge, 0)
Input(gifPanel, { Name = "GifSearch", Size = UDim2.new(1, -20, 0, 32), Position = UDim2.fromOffset(10, 8), placeholder = T("Search GIFs", "Search GIFs"), onEnter = function(text) gifPanel.run(text) end })
local gifGrid = New("ScrollingFrame", { Name = "Grid", Position = UDim2.fromOffset(10, 46), Size = UDim2.new(1, -20, 1, -54), BackgroundTransparency = 1, BorderSizePixel = 0, ScrollBarThickness = 3, CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.Y }, gifPanel)
New("UIGridLayout", { CellSize = UDim2.fromOffset(104, 70), CellPadding = UDim2.fromOffset(6, 6), SortOrder = Enum.SortOrder.LayoutOrder }, gifGrid)
local gifToken = 0
function gifPanel.run(query)
    gifPanel.loaded = true
    gifToken = gifToken + 1
    local token = gifToken
    clearRows(gifGrid)
    task.spawn(function()
        local list, err = Chat.gifSearch(query)
        if token ~= gifToken or not alive then
            return
        end
        if not list then
            UI.toast(tostring(err or "GIF search failed"), "err")
            return
        end
        for i, g in ipairs(list) do
            local cell = New("TextButton", { Name = "Cell", LayoutOrder = i, BorderSizePixel = 0, Text = "", AutoButtonColor = false, ClipsDescendants = true }, gifGrid)
            Theme.bind(cell, "BackgroundColor3", "Field")
            Corner(cell, 8)
            local img = New("ImageLabel", { Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, ScaleType = Enum.ScaleType.Crop }, cell)
            Cache.image(g.preview, function(asset)
                if img.Parent then
                    img.Image = asset
                end
            end)
            pressable(cell, function()
                if Chat.send("", { preview = g.preview, webm = g.webm }) then
                    gifPanel.Visible = false
                end
            end)
        end
    end)
end

Pages.onShow.chat = function()
    renderChat()
    task.spawn(Chat.poll)
end
-- polling: every 3 seconds while the chat is open, every 12 otherwise
task.spawn(function()
    while alive do
        if Chat.enabled() then
            Chat.poll()
        end
        local waited = 0
        local limit = Pages.current == "chat" and 3 or 12
        while alive and waited < limit do
            task.wait(0.5)
            waited = waited + 0.5
        end
    end
end)

-- ─── start ───
Pages.tab("search", "search", T("Search", "Search"), 1)
Pages.tab("now", "wave", T("Playing", "Playing"), 2)
Pages.tab("library", "library", T("Library", "Library"), 3)
Pages.tab("chat", "chat", T("Chat", "Chat"), 4)
Pages.show("search")
refreshNow()

-- the window rises in
holder.Position = UDim2.new(0.5, 0, 0.5, 26)
tween(holder, 0.45, { Position = UDim2.fromScale(0.5, 0.5) }, Enum.EasingStyle.Back)
Sfx.play("open")

function env.NovaTunesUnload()
    alive = false
    Rainbow.enabled = false
    pcall(function()
        Player.sound:Stop()
        Player.sound:Destroy()
    end)
    for _, c in ipairs(conns) do
        pcall(function()
            c:Disconnect()
        end)
    end
    pcall(function()
        gui:Destroy()
    end)
    pcall(function()
        if Sfx.folder then
            Sfx.folder:Destroy()
        end
    end)
    Store.save()
    env.NovaTunesUnload = nil
end

if not Caps.request then
    UI.toast(T("This executor has no HTTP request function: search will not work", "This executor has no HTTP request function: search will not work"), "err")
elseif not (Caps.files and Caps.asset) then
    UI.toast(T("This executor cannot save files: music cannot play", "This executor cannot save files: music cannot play"), "err")
elseif not Store.data.welcomed then
    Store.data.welcomed = true
    Store.queue()
    UI.toast(T("Welcome to NovaTunes. RightShift hides the window.", "Welcome to NovaTunes. RightShift hides the window."))
end
