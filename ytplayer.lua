--[[
	Music Player  v0.1.0  (player core)
	Simple music player for Roblox executors.

	Sources
	  - YouTube      needs your own API (set it in the gear menu), see the contract below
	  - Roblox audio ID  (works without any server)
	  - Local files  (put .mp3 / .ogg files in  workspace/MusicPlayer/Music)

	API contract (the server part comes in the next step)
	  GET <api>/search?q=<text>   ->  JSON array of { id, title, author, duration }   (duration in seconds)
	  GET <api>/audio?id=<id>     ->  raw audio bytes (mp3 or ogg), saved to the cache and played

	Nothing in this script reads hardware ids or sends anything except the two requests above.
]]

local VERSION = "v0.1.0"
local FOLDER = "MusicPlayer"
local MUSIC_DIR = FOLDER .. "/Music"
local CACHE_DIR = FOLDER .. "/Cache"
local SETTINGS_FILE = FOLDER .. "/settings.json"

local Players = game:GetService("Players")
local UIS = game:GetService("UserInputService")
local TweenService = game:GetService("TweenService")
local RunService = game:GetService("RunService")
local SoundService = game:GetService("SoundService")
local HttpService = game:GetService("HttpService")
local GuiService = game:GetService("GuiService")
local MarketplaceService = game:GetService("MarketplaceService")
local CoreGui = game:GetService("CoreGui")

local lp = Players.LocalPlayer
local env = (getgenv and getgenv()) or _G

-- Running the script again closes the previous copy first
if env.__MusicPlayerUnload then
	pcall(env.__MusicPlayerUnload)
end

-- ─── executor capabilities ───
local Caps = {
	files = type(writefile) == "function" and type(readfile) == "function" and type(isfile) == "function",
	folders = type(makefolder) == "function" and type(isfolder) == "function",
	list = type(listfiles) == "function",
	asset = (type(getcustomasset) == "function" and getcustomasset) or (type(getsynasset) == "function" and getsynasset) or nil,
	request = (type(request) == "function" and request)
		or (type(http_request) == "function" and http_request)
		or (syn and type(syn.request) == "function" and syn.request)
		or nil,
}

local function pc(fn, ...)
	local ok, a, b = pcall(fn, ...)
	if ok then
		return a, b
	end
	return nil, a
end

if Caps.folders then
	for _, dir in ipairs({ FOLDER, MUSIC_DIR, CACHE_DIR }) do
		if not isfolder(dir) then
			pc(makefolder, dir)
		end
	end
end

-- ─── texts (Turkish / English) ───
local STR = {
	search = { "Ara", "Search" },
	queue = { "Sıra", "Queue" },
	favs = { "Favori", "Favorites" },
	files = { "Yerel", "Local" },
	placeholder = { "Şarkı veya sanatçı ara", "Search songs or artists" },
	go = { "Ara", "Go" },
	nothing = { "Burada henüz bir şey yok", "Nothing here yet" },
	needApi = { "YouTube için ayarlardan (dişli) sunucu adresini gir", "Set the server address in settings (gear) for YouTube" },
	searching = { "Aranıyor...", "Searching..." },
	noResult = { "Sonuç bulunamadı", "No results" },
	loading = { "Yükleniyor...", "Loading..." },
	idle = { "Bir şarkı seç", "Pick a song" },
	failed = { "Çalınamadı", "Could not play" },
	idHint = { "Roblox ses ID", "Roblox audio ID" },
	add = { "Ekle", "Add" },
	folderHint = { "MusicPlayer/Music klasörüne .mp3 veya .ogg koy", "Put .mp3 or .ogg files in MusicPlayer/Music" },
	noFiles = { "Bu executor dosya sistemini desteklemiyor", "This executor has no file support" },
	api = { "Sunucu adresi", "Server address" },
	save = { "Kaydet", "Save" },
	clear = { "Önbelleği temizle", "Clear cache" },
	cleared = { "Önbellek temizlendi", "Cache cleared" },
	saved = { "Kaydedildi", "Saved" },
	close = { "Kapat", "Close" },
	language = { "Dil: Türkçe", "Language: English" },
	queued = { "Sıraya eklendi", "Added to queue" },
	favOn = { "Favorilere eklendi", "Added to favorites" },
	favOff = { "Favorilerden çıkarıldı", "Removed from favorites" },
	badId = { "Geçersiz ID", "Invalid ID" },
	needAsset = { "Bu executor dosya çalamıyor (getcustomasset yok)", "This executor cannot play files (no getcustomasset)" },
	needHttp = { "Bu executor HTTP isteği desteklemiyor", "This executor has no HTTP request support" },
	dlFail = { "İndirilemedi", "Download failed" },
	tooLarge = { "Dosya çok büyük", "File is too large" },
}

-- ─── settings ───
local Settings = {
	volume = 0.6,
	repeatMode = "off", -- off | all | one
	shuffle = false,
	lang = 1, -- 1 = Turkish, 2 = English
	api = "",
	favs = {},
	lastQueue = {},
}

local function T(key)
	local row = STR[key]
	return row and (row[Settings.lang] or row[1]) or key
end

local saveToken = 0
local function saveNow()
	if not Caps.files then
		return
	end
	local copy = {
		volume = Settings.volume,
		repeatMode = Settings.repeatMode,
		shuffle = Settings.shuffle,
		lang = Settings.lang,
		api = Settings.api,
		favs = Settings.favs,
	}
	local text = pc(function()
		return HttpService:JSONEncode(copy)
	end)
	if text then
		pc(writefile, SETTINGS_FILE, text)
	end
end
local function saveSoon()
	saveToken += 1
	local mine = saveToken
	task.delay(1.2, function()
		if mine == saveToken then
			saveNow()
		end
	end)
end

if Caps.files and isfile(SETTINGS_FILE) then
	local raw = pc(readfile, SETTINGS_FILE)
	local data = raw and pc(function()
		return HttpService:JSONDecode(raw)
	end)
	if type(data) == "table" then
		Settings.volume = math.clamp(tonumber(data.volume) or Settings.volume, 0, 1)
		Settings.repeatMode = (data.repeatMode == "all" or data.repeatMode == "one") and data.repeatMode or "off"
		Settings.shuffle = data.shuffle == true
		Settings.lang = data.lang == 2 and 2 or 1
		Settings.api = type(data.api) == "string" and data.api or ""
		Settings.favs = type(data.favs) == "table" and data.favs or {}
	end
end

-- ─── small helpers ───
local conns = {}
local function track(c)
	conns[#conns + 1] = c
	return c
end

local COLORS = {
	bg = Color3.fromRGB(16, 16, 20),
	panel = Color3.fromRGB(26, 26, 32),
	row = Color3.fromRGB(33, 33, 41),
	field = Color3.fromRGB(21, 21, 27),
	text = Color3.fromRGB(240, 240, 246),
	sub = Color3.fromRGB(150, 152, 168),
	accent = Color3.fromRGB(150, 112, 255),
	danger = Color3.fromRGB(235, 87, 105),
}

local function mk(class, props, parent)
	local o = Instance.new(class)
	for k, v in pairs(props or {}) do
		o[k] = v
	end
	o.Parent = parent
	return o
end
local function corner(o, r)
	return mk("UICorner", { CornerRadius = UDim.new(0, r or 8) }, o)
end
local function stroke(o, color, thick, tr)
	return mk("UIStroke", { Color = color or COLORS.accent, Thickness = thick or 1, Transparency = tr or 0.6, ApplyStrokeMode = Enum.ApplyStrokeMode.Border }, o)
end
local function label(props, parent)
	local base = {
		BackgroundTransparency = 1,
		Font = Enum.Font.Gotham,
		TextSize = 12,
		TextColor3 = COLORS.text,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextTruncate = Enum.TextTruncate.AtEnd,
	}
	for k, v in pairs(props) do
		base[k] = v
	end
	return mk("TextLabel", base, parent)
end
local function button(props, parent)
	local base = {
		AutoButtonColor = false,
		BackgroundColor3 = COLORS.row,
		BorderSizePixel = 0,
		Font = Enum.Font.GothamBold,
		TextSize = 12,
		TextColor3 = COLORS.text,
		Text = "",
	}
	for k, v in pairs(props) do
		base[k] = v
	end
	local b = mk("TextButton", base, parent)
	corner(b, props.Radius or 8)
	return b
end
local function tween(o, time, props)
	pc(function()
		TweenService:Create(o, TweenInfo.new(time, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), props):Play()
	end)
end
local function fmtTime(sec)
	sec = math.max(0, math.floor(tonumber(sec) or 0))
	return string.format("%d:%02d", sec // 60, sec % 60)
end
local function cleanName(s)
	return (tostring(s or ""):gsub("[%c]", " "))
end
local function viewport()
	local cam = workspace.CurrentCamera
	return cam and cam.ViewportSize or Vector2.new(800, 600)
end

-- ─── gui root ───
local gui = Instance.new("ScreenGui")
gui.Name = "MusicPlayer_" .. tostring(math.random(1000, 9999))
gui.ResetOnSpawn = false
gui.IgnoreGuiInset = true
gui.DisplayOrder = 930
gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
do
	local ok = pcall(function()
		if type(gethui) == "function" then
			gui.Parent = gethui()
		else
			gui.Parent = CoreGui
		end
	end)
	if not ok or not gui.Parent then
		gui.Parent = lp:WaitForChild("PlayerGui")
	end
end

-- ─── audio engine ───
local sound = Instance.new("Sound")
sound.Name = "MusicPlayerSound"
sound.Volume = Settings.volume
sound.Parent = SoundService

local Player = {
	queue = {},
	index = 0,
	playing = false,
	loading = false,
	token = 0,
}
local ui = {} -- filled while building the interface

local function toast(text)
	if not ui.toast then
		return
	end
	ui.toast.Text = text
	ui.toast.Visible = true
	ui.toast.BackgroundTransparency = 0.1
	ui.toast.TextTransparency = 0
	local mine = (ui.toastToken or 0) + 1
	ui.toastToken = mine
	task.delay(2.2, function()
		if ui.toastToken == mine and ui.toast then
			tween(ui.toast, 0.3, { BackgroundTransparency = 1, TextTransparency = 1 })
		end
	end)
end

local function isFav(track_)
	for _, f in ipairs(Settings.favs) do
		if f.kind == track_.kind and tostring(f.id) == tostring(track_.id) and f.path == track_.path then
			return true
		end
	end
	return false
end
local function toggleFav(track_)
	for i, f in ipairs(Settings.favs) do
		if f.kind == track_.kind and tostring(f.id) == tostring(track_.id) and f.path == track_.path then
			table.remove(Settings.favs, i)
			saveSoon()
			toast(T("favOff"))
			return false
		end
	end
	table.insert(Settings.favs, {
		kind = track_.kind, id = track_.id, title = track_.title, author = track_.author,
		duration = track_.duration, path = track_.path,
	})
	saveSoon()
	toast(T("favOn"))
	return true
end

local function httpGet(url)
	if not Caps.request then
		return nil, T("needHttp")
	end
	local res, err = pc(Caps.request, { Url = url, Method = "GET" })
	if not res then
		return nil, tostring(err)
	end
	local code = tonumber(res.StatusCode or res.Status) or 0
	if code < 200 or code >= 300 then
		return nil, "HTTP " .. tostring(code)
	end
	return res.Body
end

local function apiUrl(path)
	local base = (Settings.api or ""):gsub("%s+", ""):gsub("/+$", "")
	if base == "" then
		return nil
	end
	return base .. path
end

-- Turns a track into a playable asset string (downloads it first when needed)
local MAX_BYTES = 40 * 1024 * 1024
local function resolve(track_)
	if track_.kind == "rbx" then
		return "rbxassetid://" .. tostring(track_.id)
	end
	if not Caps.asset then
		return nil, T("needAsset")
	end
	if track_.kind == "file" then
		return Caps.asset(track_.path)
	end
	-- youtube: cached download
	local safeId = tostring(track_.id):gsub("[^%w_%-]", "")
	local path = CACHE_DIR .. "/" .. safeId .. ".mp3"
	if not (Caps.files and isfile(path)) then
		local url = apiUrl("/audio?id=" .. HttpService:UrlEncode(tostring(track_.id)))
		if not url then
			return nil, T("needApi")
		end
		local body, err = httpGet(url)
		if not body then
			return nil, T("dlFail") .. ": " .. tostring(err)
		end
		if #body < 2000 then
			return nil, T("dlFail")
		end
		if #body > MAX_BYTES then
			return nil, T("tooLarge")
		end
		local ok = pc(writefile, path, body)
		if ok == nil and not isfile(path) then
			return nil, T("dlFail")
		end
	end
	return Caps.asset(path)
end

local refreshPlayerUi -- defined with the interface
local refreshLists

local function stopSound()
	pc(function()
		sound:Stop()
	end)
	Player.playing = false
end

local function playIndex(i)
	local t = Player.queue[i]
	if not t then
		return
	end
	Player.index = i
	Player.token += 1
	local mine = Player.token
	stopSound()
	Player.loading = true
	refreshPlayerUi()
	refreshLists()
	task.spawn(function()
		local asset, err = resolve(t)
		if mine ~= Player.token then
			return
		end
		if not asset then
			Player.loading = false
			refreshPlayerUi()
			toast(T("failed") .. (err and (": " .. tostring(err)) or ""))
			return
		end
		sound.SoundId = asset
		sound.TimePosition = 0
		sound.Looped = Settings.repeatMode == "one"
		sound.Volume = Settings.volume
		local waited = 0
		while not sound.IsLoaded and waited < 10 and mine == Player.token do
			task.wait(0.1)
			waited += 0.1
		end
		if mine ~= Player.token then
			return
		end
		Player.loading = false
		if not sound.IsLoaded then
			refreshPlayerUi()
			toast(T("failed"))
			return
		end
		sound:Play()
		Player.playing = true
		if (tonumber(t.duration) or 0) <= 0 and sound.TimeLength > 0 then
			t.duration = sound.TimeLength
		end
		refreshPlayerUi()
	end)
end

local function playList(list, startIndex)
	local copy = {}
	for i, t in ipairs(list) do
		copy[i] = t
	end
	Player.queue = copy
	playIndex(startIndex or 1)
end

local function nextIndex(step)
	local n = #Player.queue
	if n == 0 then
		return nil
	end
	if Settings.shuffle and n > 1 and step > 0 then
		local pick = Player.index
		while pick == Player.index do
			pick = math.random(1, n)
		end
		return pick
	end
	local i = Player.index + step
	if i > n then
		if Settings.repeatMode == "all" or Settings.shuffle then
			return 1
		end
		return nil
	end
	if i < 1 then
		return n
	end
	return i
end

local function skip(step)
	local i = nextIndex(step)
	if i then
		playIndex(i)
	else
		stopSound()
		refreshPlayerUi()
	end
end

local function togglePlay()
	if Player.loading then
		return
	end
	if Player.index == 0 then
		if #Player.queue > 0 then
			playIndex(1)
		end
		return
	end
	if Player.playing then
		sound:Pause()
		Player.playing = false
	else
		sound:Resume()
		Player.playing = true
	end
	refreshPlayerUi()
end

track(sound.Ended:Connect(function()
	if Settings.repeatMode == "one" then
		return
	end
	local i = nextIndex(1)
	if i then
		playIndex(i)
	else
		Player.playing = false
		refreshPlayerUi()
	end
end))

local function addToQueue(t)
	Player.queue[#Player.queue + 1] = t
	toast(T("queued"))
	refreshLists()
	if Player.index == 0 and #Player.queue == 1 then
		playIndex(1)
	end
end

-- ─── interface ───
local vp = viewport()
local WIN_W = math.clamp(vp.X - 16, 280, 400)
local WIN_H = math.clamp(vp.Y - 16, 300, 540)
local TOP_H, TAB_H, BAR_H = 36, 32, 118
local BODY_H = WIN_H - TOP_H - TAB_H - BAR_H

local Win = mk("Frame", {
	Name = "Window", Size = UDim2.fromOffset(WIN_W, WIN_H),
	Position = UDim2.fromOffset(math.max(8, (vp.X - WIN_W) / 2), math.max(8, (vp.Y - WIN_H) / 2)),
	BackgroundColor3 = COLORS.bg, BorderSizePixel = 0, Active = true, ClipsDescendants = true,
}, gui)
corner(Win, 12)
stroke(Win, COLORS.accent, 1.5, 0.45)

-- top bar (drag handle)
local Top = mk("Frame", { Size = UDim2.new(1, 0, 0, TOP_H), BackgroundColor3 = COLORS.panel, BorderSizePixel = 0 }, Win)
label({ Text = "Music Player", Font = Enum.Font.GothamBold, TextSize = 13, Size = UDim2.new(1, -150, 1, 0), Position = UDim2.fromOffset(12, 0) }, Top)
local btnGear = button({ Text = "...", Size = UDim2.fromOffset(34, 26), Position = UDim2.new(1, -112, 0, 5) }, Top)
local btnMin = button({ Text = "_", Size = UDim2.fromOffset(34, 26), Position = UDim2.new(1, -74, 0, 5) }, Top)
local btnClose = button({ Text = "X", Size = UDim2.fromOffset(34, 26), Position = UDim2.new(1, -36, 0, 5), TextColor3 = COLORS.danger }, Top)

-- tabs
local TABS = { "search", "queue", "favs", "files" }
local Tabs = mk("Frame", { Size = UDim2.new(1, 0, 0, TAB_H), Position = UDim2.fromOffset(0, TOP_H), BackgroundTransparency = 1 }, Win)
mk("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 4), SortOrder = Enum.SortOrder.LayoutOrder }, Tabs)
mk("UIPadding", { PaddingLeft = UDim.new(0, 8), PaddingRight = UDim.new(0, 8), PaddingTop = UDim.new(0, 3), PaddingBottom = UDim.new(0, 3) }, Tabs)
ui.tabButtons = {}
ui.tab = "search"

-- body pages
local Body = mk("Frame", {
	Size = UDim2.new(1, 0, 0, BODY_H), Position = UDim2.fromOffset(0, TOP_H + TAB_H), BackgroundTransparency = 1, ClipsDescendants = true,
}, Win)
ui.pages = {}
local function makePage(name)
	local p = mk("Frame", { Name = name, Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Visible = false }, Body)
	ui.pages[name] = p
	return p
end
local function makeList(parent, topOffset)
	local sf = mk("ScrollingFrame", {
		Size = UDim2.new(1, -12, 1, -(topOffset or 0) - 6), Position = UDim2.fromOffset(6, topOffset or 0),
		BackgroundTransparency = 1, BorderSizePixel = 0, ScrollBarThickness = 3, ScrollBarImageColor3 = COLORS.accent,
		CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.Y, ScrollingDirection = Enum.ScrollingDirection.Y,
	}, parent)
	mk("UIListLayout", { Padding = UDim.new(0, 4), SortOrder = Enum.SortOrder.LayoutOrder }, sf)
	return sf
end

local pSearch, pQueue, pFavs, pFiles = makePage("search"), makePage("queue"), makePage("favs"), makePage("files")
local pSettings = makePage("settings")
-- the settings page scrolls so it also fits small phone screens
do
	local sc = mk("ScrollingFrame", {
		Name = "settings", Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, BorderSizePixel = 0, Visible = false,
		ScrollBarThickness = 3, ScrollBarImageColor3 = COLORS.accent, CanvasSize = UDim2.fromOffset(0, 200),
	}, Body)
	pSettings:Destroy()
	pSettings = sc
	ui.pages.settings = sc
end

-- search page: box + button + results
local searchBox = mk("TextBox", {
	Size = UDim2.new(1, -92, 0, 32), Position = UDim2.fromOffset(8, 4), BackgroundColor3 = COLORS.field, BorderSizePixel = 0,
	Font = Enum.Font.Gotham, TextSize = 12, TextColor3 = COLORS.text, PlaceholderColor3 = COLORS.sub, PlaceholderText = T("placeholder"),
	Text = "", ClearTextOnFocus = false, TextXAlignment = Enum.TextXAlignment.Left,
}, pSearch)
corner(searchBox, 8)
mk("UIPadding", { PaddingLeft = UDim.new(0, 10), PaddingRight = UDim.new(0, 10) }, searchBox)
local searchGo = button({ Text = T("go"), Size = UDim2.fromOffset(72, 32), Position = UDim2.new(1, -80, 0, 4), BackgroundColor3 = COLORS.accent }, pSearch)
local searchList = makeList(pSearch, 42)
local queueList = makeList(pQueue, 0)
local favList = makeList(pFavs, 0)

-- files page: roblox id row + list
local idBox = mk("TextBox", {
	Size = UDim2.new(1, -92, 0, 32), Position = UDim2.fromOffset(8, 4), BackgroundColor3 = COLORS.field, BorderSizePixel = 0,
	Font = Enum.Font.Gotham, TextSize = 12, TextColor3 = COLORS.text, PlaceholderColor3 = COLORS.sub, PlaceholderText = T("idHint"),
	Text = "", ClearTextOnFocus = false, TextXAlignment = Enum.TextXAlignment.Left,
}, pFiles)
corner(idBox, 8)
mk("UIPadding", { PaddingLeft = UDim.new(0, 10), PaddingRight = UDim.new(0, 10) }, idBox)
local idAdd = button({ Text = T("add"), Size = UDim2.fromOffset(72, 32), Position = UDim2.new(1, -80, 0, 4), BackgroundColor3 = COLORS.accent }, pFiles)
local fileList = makeList(pFiles, 42)

-- lists data
local results = {} -- last search results
local localFiles = {}

local function emptyNote(list, text)
	label({
		Text = text, Size = UDim2.new(1, 0, 0, 40), TextColor3 = COLORS.sub, TextXAlignment = Enum.TextXAlignment.Center,
		TextWrapped = true, TextTruncate = Enum.TextTruncate.None,
	}, list)
end

local function rowFor(list, t, order, onPlay, ctx)
	local isCurrent = ctx == "queue" and order == Player.index
	local row = button({
		Size = UDim2.new(1, -4, 0, 46), LayoutOrder = order, BackgroundColor3 = isCurrent and COLORS.field or COLORS.row,
	}, list)
	if isCurrent then
		stroke(row, COLORS.accent, 1, 0.3)
	end
	label({
		Text = cleanName(t.title), Font = Enum.Font.GothamBold, Size = UDim2.new(1, -100, 0, 18), Position = UDim2.fromOffset(10, 6),
		TextColor3 = isCurrent and COLORS.accent or COLORS.text,
	}, row)
	local meta = cleanName(t.author or "")
	if (tonumber(t.duration) or 0) > 0 then
		meta = meta .. (meta ~= "" and "  ·  " or "") .. fmtTime(t.duration)
	end
	label({ Text = meta, TextSize = 11, TextColor3 = COLORS.sub, Size = UDim2.new(1, -100, 0, 16), Position = UDim2.fromOffset(10, 24) }, row)
	-- right side buttons
	local second = button({
		Text = ctx == "queue" and "x" or "+", Size = UDim2.fromOffset(34, 30), Position = UDim2.new(1, -40, 0.5, -15),
		BackgroundColor3 = COLORS.field, TextColor3 = ctx == "queue" and COLORS.danger or COLORS.text,
	}, row)
	local fav = button({
		Text = "FAV", TextSize = 10, Size = UDim2.fromOffset(40, 30), Position = UDim2.new(1, -84, 0.5, -15),
		BackgroundColor3 = COLORS.field, TextColor3 = isFav(t) and COLORS.accent or COLORS.sub,
	}, row)
	row.MouseButton1Click:Connect(onPlay)
	fav.MouseButton1Click:Connect(function()
		local on = toggleFav(t)
		fav.TextColor3 = on and COLORS.accent or COLORS.sub
		if ctx == "favs" then
			refreshLists()
		end
	end)
	second.MouseButton1Click:Connect(function()
		if ctx == "queue" then
			table.remove(Player.queue, order)
			if order < Player.index then
				Player.index -= 1
			elseif order == Player.index then
				Player.index = 0
				Player.token += 1
				stopSound()
				Player.loading = false
				refreshPlayerUi()
			end
			refreshLists()
		else
			addToQueue(t)
		end
	end)
	return row
end

local function clearList(list)
	for _, c in ipairs(list:GetChildren()) do
		if c:IsA("GuiObject") then
			c:Destroy()
		end
	end
end

refreshLists = function()
	-- search results
	clearList(searchList)
	if ui.searchNote then
		emptyNote(searchList, ui.searchNote)
	end
	for i, t in ipairs(results) do
		rowFor(searchList, t, i, function()
			playList(results, i)
		end, "search")
	end
	-- queue
	clearList(queueList)
	if #Player.queue == 0 then
		emptyNote(queueList, T("nothing"))
	end
	for i, t in ipairs(Player.queue) do
		rowFor(queueList, t, i, function()
			playIndex(i)
		end, "queue")
	end
	-- favorites
	clearList(favList)
	if #Settings.favs == 0 then
		emptyNote(favList, T("nothing"))
	end
	for i, t in ipairs(Settings.favs) do
		rowFor(favList, t, i, function()
			playList(Settings.favs, i)
		end, "favs")
	end
	-- local files
	clearList(fileList)
	if not Caps.files or not Caps.list then
		emptyNote(fileList, T("noFiles"))
	elseif #localFiles == 0 then
		emptyNote(fileList, T("folderHint"))
	end
	for i, t in ipairs(localFiles) do
		rowFor(fileList, t, i, function()
			playList(localFiles, i)
		end, "files")
	end
end

local function scanFiles()
	localFiles = {}
	if not (Caps.files and Caps.list and Caps.folders) then
		return
	end
	local list = pc(listfiles, MUSIC_DIR)
	if type(list) ~= "table" then
		return
	end
	table.sort(list)
	for _, path in ipairs(list) do
		local p = tostring(path):gsub("\\", "/")
		local name, ext = p:match("([^/]+)%.(%w+)$")
		ext = ext and ext:lower()
		if name and (ext == "mp3" or ext == "ogg") then
			localFiles[#localFiles + 1] = { kind = "file", id = name, path = p, title = name, author = "", duration = 0 }
		end
	end
end

-- ─── search ───
local searchToken = 0
local function doSearch()
	local q = searchBox.Text:gsub("^%s+", ""):gsub("%s+$", "")
	if q == "" then
		return
	end
	local url = apiUrl("/search?q=" .. HttpService:UrlEncode(q))
	if not url then
		results = {}
		ui.searchNote = T("needApi")
		refreshLists()
		return
	end
	searchToken += 1
	local mine = searchToken
	results = {}
	ui.searchNote = T("searching")
	refreshLists()
	task.spawn(function()
		local body, err = httpGet(url)
		if mine ~= searchToken then
			return
		end
		local data = body and pc(function()
			return HttpService:JSONDecode(body)
		end)
		results = {}
		if type(data) == "table" then
			for _, item in ipairs(data) do
				if type(item) == "table" and item.id then
					results[#results + 1] = {
						kind = "yt", id = tostring(item.id), title = tostring(item.title or item.id),
						author = tostring(item.author or ""), duration = tonumber(item.duration) or 0,
					}
				end
			end
			ui.searchNote = #results == 0 and T("noResult") or nil
		else
			ui.searchNote = T("failed") .. (err and (": " .. tostring(err)) or "")
		end
		refreshLists()
	end)
end
track(searchGo.MouseButton1Click:Connect(doSearch))
track(searchBox.FocusLost:Connect(function(enter)
	if enter then
		doSearch()
	end
end))

track(idAdd.MouseButton1Click:Connect(function()
	local id = tonumber((idBox.Text:gsub("%D", "")))
	if not id or id <= 0 then
		toast(T("badId"))
		return
	end
	idBox.Text = ""
	task.spawn(function()
		local info = pc(function()
			return MarketplaceService:GetProductInfo(id)
		end)
		local t = {
			kind = "rbx", id = tostring(id), title = (type(info) == "table" and info.Name) or ("Audio " .. id),
			author = (type(info) == "table" and info.Creator and info.Creator.Name) or "Roblox", duration = 0,
		}
		addToQueue(t)
	end)
end))

-- ─── settings page ───
do
	local y = 8
	label({ Text = T("api"), TextColor3 = COLORS.sub, Size = UDim2.new(1, -16, 0, 16), Position = UDim2.fromOffset(10, y) }, pSettings)
	y += 20
	local apiBox = mk("TextBox", {
		Size = UDim2.new(1, -92, 0, 32), Position = UDim2.fromOffset(8, y), BackgroundColor3 = COLORS.field, BorderSizePixel = 0,
		Font = Enum.Font.Gotham, TextSize = 11, TextColor3 = COLORS.text, Text = Settings.api, PlaceholderText = "https://...workers.dev",
		PlaceholderColor3 = COLORS.sub, ClearTextOnFocus = false, TextXAlignment = Enum.TextXAlignment.Left,
	}, pSettings)
	corner(apiBox, 8)
	mk("UIPadding", { PaddingLeft = UDim.new(0, 10), PaddingRight = UDim.new(0, 10) }, apiBox)
	local apiSave = button({ Text = T("save"), Size = UDim2.fromOffset(72, 32), Position = UDim2.new(1, -80, 0, y), BackgroundColor3 = COLORS.accent }, pSettings)
	track(apiSave.MouseButton1Click:Connect(function()
		Settings.api = apiBox.Text:gsub("%s+", "")
		saveNow()
		toast(T("saved"))
	end))
	y += 42
	local btnLang = button({ Text = T("language"), Size = UDim2.new(1, -16, 0, 32), Position = UDim2.fromOffset(8, y) }, pSettings)
	y += 38
	local btnClear = button({ Text = T("clear"), Size = UDim2.new(1, -16, 0, 32), Position = UDim2.fromOffset(8, y) }, pSettings)
	y += 38
	local btnUnload = button({ Text = T("close"), Size = UDim2.new(1, -16, 0, 32), Position = UDim2.fromOffset(8, y), TextColor3 = COLORS.danger }, pSettings)
	track(btnClear.MouseButton1Click:Connect(function()
		if Caps.list and Caps.files then
			local list = pc(listfiles, CACHE_DIR)
			if type(list) == "table" and type(delfile) == "function" then
				for _, f in ipairs(list) do
					pc(delfile, f)
				end
			end
		end
		toast(T("cleared"))
	end))
	track(btnLang.MouseButton1Click:Connect(function()
		Settings.lang = Settings.lang == 1 and 2 or 1
		saveNow()
		toast("OK - " .. VERSION .. " (restart to apply fully)")
		btnLang.Text = T("language")
	end))
	ui.unloadBtn = btnUnload
end

-- ─── player bar ───
local Bar = mk("Frame", {
	Size = UDim2.new(1, 0, 0, BAR_H), Position = UDim2.new(0, 0, 1, -BAR_H), BackgroundColor3 = COLORS.panel, BorderSizePixel = 0,
}, Win)
ui.title = label({ Text = T("idle"), Font = Enum.Font.GothamBold, TextSize = 13, Size = UDim2.new(1, -20, 0, 18), Position = UDim2.fromOffset(12, 6) }, Bar)
ui.author = label({ Text = "", TextSize = 11, TextColor3 = COLORS.sub, Size = UDim2.new(1, -20, 0, 14), Position = UDim2.fromOffset(12, 24) }, Bar)

-- slider helper: horizontal bar, works with mouse and touch
local function slider(parent, pos, size, onChange)
	local hit = mk("TextButton", { Text = "", AutoButtonColor = false, BackgroundTransparency = 1, Size = size, Position = pos }, parent)
	local rail = mk("Frame", { Size = UDim2.new(1, 0, 0, 4), Position = UDim2.new(0, 0, 0.5, -2), BackgroundColor3 = COLORS.field, BorderSizePixel = 0 }, hit)
	corner(rail, 2)
	local fill = mk("Frame", { Size = UDim2.new(0, 0, 1, 0), BackgroundColor3 = COLORS.accent, BorderSizePixel = 0 }, rail)
	corner(fill, 2)
	local knob = mk("Frame", {
		Size = UDim2.fromOffset(12, 12), AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.new(0, 0, 0.5, 0),
		BackgroundColor3 = COLORS.text, BorderSizePixel = 0,
	}, hit)
	corner(knob, 6)
	local s = { dragging = false }
	function s.set(frac)
		frac = math.clamp(frac, 0, 1)
		fill.Size = UDim2.new(frac, 0, 1, 0)
		knob.Position = UDim2.new(frac, 0, 0.5, 0)
	end
	local function fromX(x)
		return math.clamp((x - hit.AbsolutePosition.X) / math.max(hit.AbsoluteSize.X, 1), 0, 1)
	end
	local activeInput
	track(hit.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			activeInput = input
			s.dragging = true
			local f = fromX(input.Position.X)
			s.set(f)
			onChange(f, false)
		end
	end))
	track(UIS.InputChanged:Connect(function(input)
		if not s.dragging then
			return
		end
		if input == activeInput or input.UserInputType == Enum.UserInputType.MouseMovement then
			local f = fromX(input.Position.X)
			s.set(f)
			onChange(f, false)
		end
	end))
	track(UIS.InputEnded:Connect(function(input)
		if s.dragging and (input == activeInput or input.UserInputType == Enum.UserInputType.MouseButton1) then
			s.dragging = false
			onChange(fromX(input.Position.X), true)
		end
	end))
	return s
end

ui.timeL = label({ Text = "0:00", TextSize = 10, TextColor3 = COLORS.sub, Size = UDim2.fromOffset(34, 14), Position = UDim2.fromOffset(12, 44) }, Bar)
ui.timeR = label({ Text = "0:00", TextSize = 10, TextColor3 = COLORS.sub, TextXAlignment = Enum.TextXAlignment.Right, Size = UDim2.fromOffset(34, 14), Position = UDim2.new(1, -46, 0, 44) }, Bar)
ui.seek = slider(Bar, UDim2.fromOffset(50, 40), UDim2.new(1, -100, 0, 22), function(frac, final)
	if final and sound.TimeLength > 0 and Player.index > 0 then
		pc(function()
			sound.TimePosition = frac * sound.TimeLength
		end)
	end
end)

-- control row
local function ctl(text, x, w)
	return button({ Text = text, Size = UDim2.fromOffset(w or 44, 34), Position = UDim2.new(0.5, x, 0, 66) }, Bar)
end
ui.btnShuffle = ctl("SHF", -140, 46)
ui.btnPrev = ctl("|<", -88, 44)
ui.btnPlay = ctl(">", -40, 80)
ui.btnPlay.BackgroundColor3 = COLORS.accent
ui.btnNext = ctl(">|", 44, 44)
ui.btnRepeat = ctl("REP", 94, 46)
ui.btnShuffle.TextSize, ui.btnRepeat.TextSize = 10, 10

-- volume (inside the title row, right side)
ui.vol = slider(Bar, UDim2.new(1, -96, 0, 8), UDim2.fromOffset(84, 22), function(frac)
	Settings.volume = frac
	sound.Volume = frac
	saveSoon()
end)
ui.vol.set(Settings.volume)
ui.title.Size = UDim2.new(1, -120, 0, 18)
ui.author.Size = UDim2.new(1, -120, 0, 14)

track(ui.btnPlay.MouseButton1Click:Connect(togglePlay))
track(ui.btnNext.MouseButton1Click:Connect(function()
	skip(1)
end))
track(ui.btnPrev.MouseButton1Click:Connect(function()
	if sound.TimePosition > 4 then
		sound.TimePosition = 0
	else
		skip(-1)
	end
end))
track(ui.btnShuffle.MouseButton1Click:Connect(function()
	Settings.shuffle = not Settings.shuffle
	saveSoon()
	refreshPlayerUi()
end))
track(ui.btnRepeat.MouseButton1Click:Connect(function()
	local order = { off = "all", all = "one", one = "off" }
	Settings.repeatMode = order[Settings.repeatMode] or "off"
	sound.Looped = Settings.repeatMode == "one"
	saveSoon()
	refreshPlayerUi()
end))

ui.toast = label({
	Text = "", Visible = false, BackgroundTransparency = 1, BackgroundColor3 = COLORS.field, TextXAlignment = Enum.TextXAlignment.Center,
	Size = UDim2.new(1, -24, 0, 26), Position = UDim2.new(0, 12, 1, -BAR_H - 32), ZIndex = 20, TextWrapped = true,
}, Win)
corner(ui.toast, 8)

-- mini player (collapsed window)
local Mini = mk("Frame", {
	Name = "Mini", Size = UDim2.fromOffset(250, 42), BackgroundColor3 = COLORS.bg, BorderSizePixel = 0, Visible = false, Active = true,
}, gui)
corner(Mini, 21)
stroke(Mini, COLORS.accent, 1.5, 0.45)
ui.miniTitle = label({ Text = T("idle"), Font = Enum.Font.GothamBold, Size = UDim2.new(1, -126, 1, 0), Position = UDim2.fromOffset(16, 0) }, Mini)
ui.miniPlay = button({ Text = ">", Size = UDim2.fromOffset(34, 30), Position = UDim2.new(1, -112, 0, 6), BackgroundColor3 = COLORS.accent }, Mini)
local miniNext = button({ Text = ">|", Size = UDim2.fromOffset(34, 30), Position = UDim2.new(1, -74, 0, 6) }, Mini)
local miniOpen = button({ Text = "^", Size = UDim2.fromOffset(30, 30), Position = UDim2.new(1, -38, 0, 6) }, Mini)

-- refresh the player bar
refreshPlayerUi = function()
	local t = Player.queue[Player.index]
	local title = Player.loading and T("loading") or (t and cleanName(t.title) or T("idle"))
	ui.title.Text = title
	ui.author.Text = t and cleanName(t.author or "") or ""
	ui.miniTitle.Text = title
	local playText = Player.playing and "II" or ">"
	ui.btnPlay.Text = playText
	ui.miniPlay.Text = playText
	ui.btnShuffle.TextColor3 = Settings.shuffle and COLORS.accent or COLORS.sub
	ui.btnRepeat.TextColor3 = Settings.repeatMode ~= "off" and COLORS.accent or COLORS.sub
	ui.btnRepeat.Text = Settings.repeatMode == "one" and "REP1" or "REP"
	if not t then
		ui.seek.set(0)
		ui.timeL.Text, ui.timeR.Text = "0:00", "0:00"
	end
end
track(ui.miniPlay.MouseButton1Click:Connect(togglePlay))
track(miniNext.MouseButton1Click:Connect(function()
	skip(1)
end))

-- progress refresh (about 5 times per second)
local acc = 0
track(RunService.Heartbeat:Connect(function(dt)
	acc += dt
	if acc < 0.2 then
		return
	end
	acc = 0
	if Player.index == 0 or ui.seek.dragging then
		return
	end
	local len = sound.TimeLength
	if len > 0 and sound.IsLoaded then
		local pos = sound.TimePosition
		ui.seek.set(pos / len)
		ui.timeL.Text = fmtTime(pos)
		ui.timeR.Text = fmtTime(len)
	end
end))

-- ─── tabs and window behaviour ───
local function showTab(name)
	ui.tab = name
	for id, page in pairs(ui.pages) do
		page.Visible = id == name
	end
	for id, b in pairs(ui.tabButtons) do
		local on = id == name
		b.BackgroundColor3 = on and COLORS.accent or COLORS.row
		b.TextColor3 = on and COLORS.text or COLORS.sub
	end
	if name == "files" then
		scanFiles()
	end
	refreshLists()
end
for i, id in ipairs(TABS) do
	local b = button({ Text = T(id), LayoutOrder = i, Size = UDim2.new(0.25, -3, 1, 0), TextSize = 11 }, Tabs)
	ui.tabButtons[id] = b
	track(b.MouseButton1Click:Connect(function()
		showTab(id)
	end))
end
track(btnGear.MouseButton1Click:Connect(function()
	if ui.tab == "settings" then
		showTab("search")
	else
		showTab("settings")
		ui.tab = "settings"
	end
end))

local function setMini(on)
	if on then
		Mini.Position = UDim2.fromOffset(Win.AbsolutePosition.X, Win.AbsolutePosition.Y)
	else
		Win.Position = UDim2.fromOffset(Mini.AbsolutePosition.X, Mini.AbsolutePosition.Y)
	end
	Win.Visible = not on
	Mini.Visible = on
end
track(btnMin.MouseButton1Click:Connect(function()
	setMini(true)
end))
track(miniOpen.MouseButton1Click:Connect(function()
	setMini(false)
end))

-- dragging (works for mouse and touch)
local function makeDrag(handle, target)
	local dragging, startPos, startInput
	track(handle.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			dragging = true
			startInput = input
			startPos = Vector2.new(input.Position.X, input.Position.Y)
			ui.dragOrigin = target.AbsolutePosition
		end
	end))
	track(UIS.InputChanged:Connect(function(input)
		if not dragging then
			return
		end
		if input == startInput or input.UserInputType == Enum.UserInputType.MouseMovement then
			local d = Vector2.new(input.Position.X, input.Position.Y) - startPos
			local v = viewport()
			local size = target.AbsoluteSize
			local x = math.clamp(ui.dragOrigin.X + d.X, 0, math.max(0, v.X - size.X))
			local y = math.clamp(ui.dragOrigin.Y + d.Y, 0, math.max(0, v.Y - size.Y))
			target.Position = UDim2.fromOffset(x, y)
		end
	end))
	track(UIS.InputEnded:Connect(function(input)
		if input == startInput then
			dragging = false
		end
	end))
end
makeDrag(Top, Win)
makeDrag(Mini, Mini)

-- ─── unload ───
local function unload()
	Player.token += 1
	saveNow()
	for _, c in ipairs(conns) do
		pcall(function()
			c:Disconnect()
		end)
	end
	pc(function()
		sound:Stop()
		sound:Destroy()
	end)
	pc(function()
		gui:Destroy()
	end)
	if env.__MusicPlayerUnload == unload then
		env.__MusicPlayerUnload = nil
	end
end
env.__MusicPlayerUnload = unload
track(btnClose.MouseButton1Click:Connect(unload))
track(ui.unloadBtn.MouseButton1Click:Connect(unload))

-- start
scanFiles()
showTab("search")
refreshPlayerUi()
if not Caps.asset then
	toast(T("needAsset"))
end
