-- Potato Check v1.0.1. Built from src/ by build.sh, edit the files there instead.
local Analyzer = (function()
-- Pure logic: script scanning, scoring and diffing. No Roblox API, so it can be tested outside Studio.
local Analyzer = {}

-- soft = no penalty at or below this, hard = full penalty at or above this.
-- These limits are rules of thumb, not Roblox limits.
Analyzer.Checks = {
	{ id = "parts", soft = 5000, hard = 30000, max = 15 },
	{ id = "unanchored", soft = 100, hard = 1500, max = 12 },
	{ id = "shadowLights", soft = 10, hard = 60, max = 12 },
	{ id = "lights", soft = 80, hard = 400, max = 6 },
	{ id = "particles", soft = 400, hard = 4000, max = 12 },
	{ id = "transparent", soft = 200, hard = 2000, max = 8 },
	{ id = "textures", soft = 100, hard = 600, max = 10 },
	{ id = "precise", soft = 30, hard = 400, max = 8 },
	{ id = "tinyShadows", soft = 400, hard = 4000, max = 6 },
	{ id = "highlights", soft = 5, hard = 30, max = 4 },
}
Analyzer.StreamingPenalty = 10
Analyzer.ScriptMax = 30
-- A loop that never pauses freezes the game, so nothing else can make up for it.
Analyzer.EndlessLoopCap = 50
Analyzer.ScriptWeight = {
	endlessLoop = 10,
	frameScan = 5,
	frameCreate = 5,
}

---------------------------------------------------------------- tokenizer

function Analyzer.tokenize(source)
	local tokens = {}
	local i, line, n = 1, 1, #source
	local function skipTo(j)
		local _, newlines = string.gsub(string.sub(source, i, j), "\n", "")
		line += newlines
		i = j + 1
	end
	local function push(text, kind)
		table.insert(tokens, { text = text, kind = kind, line = line })
	end
	while i <= n do
		local c = string.sub(source, i, i)
		if string.find(c, "%s") then
			local _, e = string.find(source, "^%s+", i)
			skipTo(e)
		elseif string.sub(source, i, i + 1) == "--" then
			local _, _, eq = string.find(source, "^%-%-%[(=*)%[", i)
			if eq then
				local _, e = string.find(source, "]" .. eq .. "]", i, true)
				skipTo(e or n)
			else
				local e = string.find(source, "\n", i, true)
				skipTo(e and e - 1 or n)
			end
		elseif string.find(source, "^%[=*%[", i) then
			local _, _, eq = string.find(source, "^%[(=*)%[", i)
			push("<string>", "string")
			local _, e = string.find(source, "]" .. eq .. "]", i, true)
			skipTo(e or n)
		elseif c == '"' or c == "'" or c == "`" then
			push("<string>", "string")
			local j = i + 1
			while j <= n do
				local d = string.sub(source, j, j)
				if d == "\\" then
					j += 1
				elseif d == c or (d == "\n" and c ~= "`") then
					break
				end
				j += 1
			end
			skipTo(math.min(j, n))
		elseif string.find(c, "[%a_]") then
			local _, e = string.find(source, "^[%w_]+", i)
			push(string.sub(source, i, e), "name")
			i = e + 1
		elseif string.find(c, "%d") or string.find(source, "^%.%d", i) then
			local _, e = string.find(source, "^[%w_%.]+", i)
			push(string.sub(source, i, e), "number")
			i = e + 1
		else
			local three, two = string.sub(source, i, i + 2), string.sub(source, i, i + 1)
			local op = c
			if three == "..." or three == "..=" or three == "//=" then
				op = three
			elseif string.find(" == ~= <= >= .. :: -> += -= *= /= %= ^= // ", " " .. two .. " ", 1, true) then
				op = two
			end
			push(op, "op")
			i += #op
		end
	end
	return tokens
end

---------------------------------------------------------------- block structure

-- ">" is left out on purpose: "local x: Type<T>" is often followed by an if statement.
local BEFORE_EXPRESSION = {}
for word in string.gmatch("= ( [ { , return and or not + - * / // % ^ .. == ~= < <= >= # += -= *= /= //= %= ^= ..=", "%S+") do
	BEFORE_EXPRESSION[word] = true
end

-- Returns { [index of opening token] = index of closing token }, or nil when blocks don't balance.
local function matchBlocks(tokens)
	local close, stack = {}, {}
	for i, t in tokens do
		if t.kind == "name" then
			local w = t.text
			local prev = tokens[i - 1]
			local isField = prev and (prev.text == "." or prev.text == ":")
			local nextText = tokens[i + 1] and tokens[i + 1].text
			local isKey = nextText == "=" and prev and (prev.text == "{" or prev.text == ",")
			if isField or isKey then
				-- a field that happens to be spelled like a keyword
			elseif w == "function" or w == "do" or w == "repeat" then
				-- "type function f()" and plain functions both close with end
				table.insert(stack, { i = i, w = w })
			elseif w == "if" then
				if not (prev and BEFORE_EXPRESSION[prev.text]) then
					table.insert(stack, { i = i, w = w })
				end
			elseif w == "end" or w == "until" then
				local top = table.remove(stack)
				if not top or (top.w == "repeat") ~= (w == "until") then
					return nil
				end
				close[top.i] = i
			end
		end
	end
	if #stack > 0 then
		return nil
	end
	return close
end

---------------------------------------------------------------- script rules

local FRAME_EVENTS = {
	Heartbeat = true, RenderStepped = true, Stepped = true, PreRender = true,
	PreAnimation = true, PreSimulation = true, PostSimulation = true,
}

local function mayPauseOrExit(tokens, from, to)
	for i = from, to do
		local t = tokens[i]
		if t.kind == "name" then
			local w = string.lower(t.text)
			if w == "break" or w == "return" or w == "error"
				or string.find(w, "wait", 1, true) or string.find(w, "yield", 1, true)
				or string.find(w, "async", 1, true) or string.find(w, "invoke", 1, true)
				or string.find(w, "sleep", 1, true) then
				return true
			end
		end
	end
	return false
end

local function scanFrameBody(tokens, from, to, add)
	local i = from
	while i <= to do
		local t = tokens[i]
		local before, after = tokens[i - 1], tokens[i + 1]
		if t.text == "GetDescendants" and before and before.text == ":" then
			add("frameScan", t.line)
		elseif t.text == "Instance" and after and after.text == "." and tokens[i + 2] and tokens[i + 2].text == "new" then
			add("frameCreate", t.line)
		end
		i += 1
	end
end

function Analyzer.scanSource(source)
	local findings, seen = {}, {}
	local function add(rule, line)
		local key = rule .. ":" .. line
		if not seen[key] then
			seen[key] = true
			table.insert(findings, { rule = rule, line = line })
		end
	end

	local tokens = Analyzer.tokenize(source)
	local close = matchBlocks(tokens)
	if not close then
		return findings, false
	end

	-- named functions, so Connect(onStep) can be followed
	local named = {}
	for i, t in tokens do
		if t.text == "function" and close[i] then
			local nameToken = tokens[i + 1]
			local after = tokens[i + 2]
			if nameToken and nameToken.kind == "name" and after and after.text == "(" then
				named[nameToken.text] = { i, close[i] }
			elseif tokens[i - 1] and tokens[i - 1].text == "=" and tokens[i - 2] and tokens[i - 2].kind == "name" then
				named[tokens[i - 2].text] = { i, close[i] }
			end
		end
	end
	local function scanCallback(at)
		local t = tokens[at]
		if not t then
			return
		end
		if t.text == "function" and close[at] then
			scanFrameBody(tokens, at, close[at], add)
		elseif t.kind == "name" and named[t.text] and tokens[at + 1] and tokens[at + 1].text == ")" then
			scanFrameBody(tokens, named[t.text][1], named[t.text][2], add)
		end
	end

	for i, t in tokens do
		local a, b, c, d = tokens[i + 1], tokens[i + 2], tokens[i + 3], tokens[i + 4]
		if FRAME_EVENTS[t.text] and a and a.text == ":" and b and b.text == "Connect" and c and c.text == "(" then
			scanCallback(i + 4)
		elseif t.text == "BindToRenderStep" and a and a.text == "(" then
			-- the callback is the last argument
			local depth, j, last = 1, i + 2, i + 2
			while tokens[j] and depth > 0 do
				local text = tokens[j].text
				if text == "function" and close[j] then
					j = close[j]
				elseif text == "(" or text == "{" or text == "[" then
					depth += 1
				elseif text == ")" or text == "}" or text == "]" then
					depth -= 1
				elseif text == "," and depth == 1 then
					last = j + 1
				end
				j += 1
			end
			scanCallback(last)
		elseif t.text == "while" and a and a.text == "true" and b and b.text == "do" and close[i + 2] then
			if not mayPauseOrExit(tokens, i + 3, close[i + 2] - 1) then
				add("endlessLoop", t.line)
			end
		end
		-- a loop that waits a single frame is per-frame work too
		if t.text == "while" then
			local j = i + 1
			while tokens[j] and tokens[j].text ~= "do" do
				j += 1
			end
			if close[j] then
				for k = i, close[j] do
					local w = tokens[k]
					if (w.text == "wait") and tokens[k + 1] and tokens[k + 1].text == "("
						and tokens[k + 2] and tokens[k + 2].text == ")" then
						scanFrameBody(tokens, j, close[j], add)
						break
					end
				end
			end
		end
		local _ = d
	end
	table.sort(findings, function(x, y)
		if x.line ~= y.line then
			return x.line < y.line
		end
		return x.rule < y.rule
	end)
	return findings, true
end

---------------------------------------------------------------- score

local function round(x)
	return math.floor(x * 10 + 0.5) / 10
end

function Analyzer.score(metrics, scriptFindings)
	local rows, total = {}, 0
	for _, check in Analyzer.Checks do
		local value = metrics[check.id] or 0
		local ratio = math.clamp((value - check.soft) / (check.hard - check.soft), 0, 1)
		local penalty = round(ratio * check.max)
		total += penalty
		table.insert(rows, { id = check.id, value = value, soft = check.soft, penalty = penalty })
	end

	local streamingPenalty = 0
	if not metrics.streaming and (metrics.parts or 0) > 5000 then
		streamingPenalty = Analyzer.StreamingPenalty
	end
	total += streamingPenalty
	table.insert(rows, { id = "streaming", value = metrics.streaming and 1 or 0, soft = 1, penalty = streamingPenalty })

	local scriptPenalty, endless = 0, false
	for _, f in scriptFindings do
		endless = endless or f.rule == "endlessLoop"
		scriptPenalty += Analyzer.ScriptWeight[f.rule] or 0
	end
	scriptPenalty = math.min(scriptPenalty, Analyzer.ScriptMax)
	total += scriptPenalty
	table.insert(rows, { id = "scripts", value = #scriptFindings, soft = 0, penalty = scriptPenalty })

	table.sort(rows, function(a, b)
		if a.penalty ~= b.penalty then
			return a.penalty > b.penalty
		end
		return a.id < b.id
	end)
	local score = math.clamp(math.floor(100 - total + 0.5), 0, 100)
	if endless then
		score = math.min(score, Analyzer.EndlessLoopCap)
	end
	local verdict = if score >= 80 then "good" elseif score >= 60 then "ok" elseif score >= 40 then "heavy" else "bad"
	return { score = score, verdict = verdict, rows = rows }
end

---------------------------------------------------------------- before / after

-- A snapshot is { score, time, metrics, scripts = { { key = "path|rule", count = n } } }
-- Script paths are kept as values, not table keys: plugin:SetSetting changes "." to "_" in keys.
function Analyzer.snapshot(result, metrics, scriptFindings, time)
	local counts, scripts = {}, {}
	for _, f in scriptFindings do
		local key = f.path .. "|" .. f.rule
		counts[key] = (counts[key] or 0) + 1
	end
	for key, count in counts do
		table.insert(scripts, { key = key, count = count })
	end
	return { score = result.score, time = time, metrics = metrics, scripts = scripts }
end

-- Returns nil for scans saved by v1.0.0, whose paths were already damaged.
local function countByKey(snapshot)
	local counts = {}
	for _, entry in snapshot.scripts or {} do
		if type(entry) ~= "table" then
			return nil
		end
		counts[entry.key] = entry.count
	end
	return counts
end

function Analyzer.diff(before, after)
	local changes = {}
	for _, check in Analyzer.Checks do
		local a, b = before.metrics[check.id] or 0, after.metrics[check.id] or 0
		if a ~= b then
			changes[check.id] = b - a
		end
	end
	local added, fixed = {}, {}
	local old, new = countByKey(before), countByKey(after)
	if old and new then
		for key, count in new do
			if count > (old[key] or 0) then
				table.insert(added, key)
			end
		end
		for key, count in old do
			if count > (new[key] or 0) then
				table.insert(fixed, key)
			end
		end
	end
	table.sort(added)
	table.sort(fixed)
	return { score = after.score - before.score, changes = changes, added = added, fixed = fixed }
end

return Analyzer
end)()

local Collector = (function()
-- Reads the open place. Never changes it.
local Collector = {}

local ScriptEditorService = game:GetService("ScriptEditorService")
local StarterPlayer = game:GetService("StarterPlayer")
local ScriptPlaces = {
	"Workspace", "ReplicatedFirst", "ReplicatedStorage", "ServerScriptService",
	"ServerStorage", "StarterGui", "StarterPack",
}
local MAX_LISTED = 200
local TEXTURE_PROPS = {
	MeshPart = { "TextureID" },
	SpecialMesh = { "TextureId" },
	Decal = { "Texture" },
	Texture = { "Texture" },
	SurfaceAppearance = { "ColorMap", "NormalMap", "RoughnessMap", "MetalnessMap" },
	ParticleEmitter = { "Texture" },
	Beam = { "Texture" },
	Trail = { "Texture" },
}

local function read(instance, property)
	local ok, value = pcall(function()
		return instance[property]
	end)
	return if ok then value else nil
end

function Collector.collect(analyzer, onProgress)
	local metrics = { streaming = workspace.StreamingEnabled }
	local offenders = {}
	for _, check in analyzer.Checks do
		metrics[check.id] = 0
		offenders[check.id] = {}
	end
	local function hit(id, instance)
		metrics[id] += 1
		if #offenders[id] < MAX_LISTED then
			table.insert(offenders[id], instance)
		end
	end

	local slice = os.clock()
	local function breathe(done, total)
		if os.clock() - slice > 0.02 then
			onProgress(done, total)
			task.wait()
			slice = os.clock()
		end
	end

	local characterModels = {}
	local function inCharacter(part)
		local model = part:FindFirstAncestorWhichIsA("Model")
		while model do
			if characterModels[model] == nil then
				characterModels[model] = model:FindFirstChildWhichIsA("Humanoid") ~= nil
			end
			if characterModels[model] then
				return true
			end
			model = model:FindFirstAncestorWhichIsA("Model")
		end
		return false
	end

	local all = workspace:GetDescendants()
	local textures, groups, emitters = {}, {}, {}
	for index, instance in all do
		breathe(index, #all)
		if instance:IsA("BasePart") and not instance:IsA("Terrain") then
			metrics.parts += 1
			local top = instance
			while top.Parent and top.Parent ~= workspace do
				top = top.Parent
			end
			groups[top] = (groups[top] or 0) + 1
			if not instance.Anchored and not instance:IsGrounded() and not inCharacter(instance) then
				hit("unanchored", instance)
			end
			if instance.Transparency > 0 and instance.Transparency < 1 then
				hit("transparent", instance)
			end
			local size = instance.Size
			if instance.CastShadow and instance.Transparency < 1 and math.max(size.X, size.Y, size.Z) < 1 then
				hit("tinyShadows", instance)
			end
			if instance:IsA("TriangleMeshPart") and instance.CanCollide
				and read(instance, "CollisionFidelity") == Enum.CollisionFidelity.PreciseConvexDecomposition then
				hit("precise", instance)
			end
		elseif instance:IsA("Light") then
			if instance.Enabled then
				hit("lights", instance)
				if instance.Shadows then
					hit("shadowLights", instance)
				end
			end
		elseif instance:IsA("ParticleEmitter") then
			if instance.Enabled then
				-- particles alive at once, not just the spawn rate
				local alive = instance.Rate * instance.Lifetime.Max
				metrics.particles += alive
				table.insert(emitters, { instance, alive })
			end
		elseif instance:IsA("Highlight") then
			if instance.Enabled then
				hit("highlights", instance)
			end
		end
		local props = TEXTURE_PROPS[instance.ClassName]
		if props then
			for _, property in props do
				local value = read(instance, property)
				if type(value) == "string" and value ~= "" and not textures[value]
					and not string.find(value, "^rbxasset://") then
					textures[value] = true
					hit("textures", instance)
				end
			end
		end
	end
	metrics.particles = math.floor(metrics.particles + 0.5)

	local function fillSorted(id, list)
		table.sort(list, function(a, b)
			return a[2] > b[2]
		end)
		for i = 1, math.min(#list, 20) do
			table.insert(offenders[id], list[i][1])
		end
	end
	local groupList = {}
	for instance, count in groups do
		table.insert(groupList, { instance, count })
	end
	fillSorted("parts", groupList)
	fillSorted("particles", emitters)

	-- scripts
	local findings, scriptCount, unread = {}, 0, 0
	local visited = {}
	local roots = { StarterPlayer }
	for _, name in ScriptPlaces do
		table.insert(roots, game:GetService(name))
	end
	for _, root in roots do
		for _, instance in root:GetDescendants() do
			if instance:IsA("LuaSourceContainer") and not visited[instance] then
				visited[instance] = true
				if not (instance:IsA("BaseScript") and not instance.Enabled) then
					scriptCount += 1
					local ok, source = pcall(function()
						return ScriptEditorService:GetEditorSource(instance)
					end)
					local parsed, list = false, nil
					if ok then
						list, parsed = analyzer.scanSource(source)
						for _, finding in list do
							finding.script = instance
							finding.path = instance:GetFullName()
							table.insert(findings, finding)
						end
					end
					if not parsed then
						unread += 1
					end
				end
				breathe(1, 1)
			end
		end
	end
	return metrics, offenders, findings, scriptCount, unread
end

return Collector
end)()

local Text = (function()
return {
	en = {
		scan = "Scan", scanning = "Scanning %d%%", pin = "Set as baseline", report = "Report", back = "Back", lang = "ID",
		good = "Looks safe for low-end phones", ok = "Okay, but has heavy spots", heavy = "Heavy for low-end phones", bad = "Likely to lag on low-end phones",
		start = "Press Scan to check this place.",
		note = "An estimate from what is in the place, not an FPS test. Always try a real phone too.",
		first = "First scan. Change something and scan again to compare.",
		same = "No change since %s", better = "+%d since %s", worse = "%d since %s",
		previous = "the last scan", baseline = "your baseline",
		pinned = "Baseline saved. New scans compare to this one.",
		added = "New script problem", fixed = "Fixed",
		unread = "%d of %d scripts could not be analyzed.",
		copy = "Click the text, then Ctrl+A and Ctrl+C.",
		more = "%s (points lost: %s)", fine = "No points lost",
		clean = "Nothing found that costs points.",
		parts = { "Parts in Workspace", "Merge or remove small parts. Click to select the biggest groups." },
		unanchored = { "Unanchored parts", "Anchor everything that does not need to move." },
		shadowLights = { "Lights with shadows", "Turn off Shadows on small or far lights." },
		lights = { "Lights that are on", "Remove lights the player barely notices." },
		particles = { "Particles alive at once", "Lower Rate or Lifetime on the emitters." },
		transparent = { "See-through parts", "Make them fully opaque or fully invisible where you can." },
		textures = { "Different textures", "Reuse the same textures on more objects." },
		precise = { "Precise mesh collisions", "Set CollisionFidelity to Box or Hull." },
		tinyShadows = { "Tiny parts casting shadows", "Turn off CastShadow on small details." },
		highlights = { "Highlights that are on", "Keep only the few that matter." },
		streaming = { "StreamingEnabled is off", "Turn it on so phones load only what is nearby." },
		scripts = { "Script problems", "" },
		endlessLoop = "Loop that may never pause",
		frameScan = "GetDescendants on every frame",
		frameCreate = "Instance.new on every frame",
	},
	id = {
		scan = "Cek", scanning = "Mengecek %d%%", pin = "Jadikan patokan", report = "Laporan", back = "Kembali", lang = "EN",
		good = "Kelihatannya aman buat HP kentang", ok = "Lumayan, tapi ada yang berat", heavy = "Berat buat HP kentang", bad = "Kemungkinan lag di HP kentang",
		start = "Tekan Cek buat memeriksa game ini.",
		note = "Ini perkiraan dari isi game, bukan tes FPS. Tetap coba di HP asli.",
		first = "Pengecekan pertama. Ubah sesuatu, lalu cek lagi buat membandingkan.",
		same = "Nggak berubah dari %s", better = "+%d dari %s", worse = "%d dari %s",
		previous = "pengecekan terakhir", baseline = "patokan kamu",
		pinned = "Patokan disimpan. Pengecekan berikutnya dibandingkan ke sini.",
		added = "Masalah script baru", fixed = "Sudah beres",
		unread = "%d dari %d script nggak bisa dianalisis.",
		copy = "Klik teksnya, lalu Ctrl+A dan Ctrl+C.",
		more = "%s (poin hilang: %s)", fine = "Nggak mengurangi poin",
		clean = "Nggak ada yang mengurangi poin.",
		parts = { "Part di Workspace", "Gabung atau hapus part kecil. Klik buat memilih grup terbesar." },
		unanchored = { "Part yang nggak di-anchor", "Anchor semua yang nggak perlu bergerak." },
		shadowLights = { "Lampu dengan bayangan", "Matikan Shadows di lampu kecil atau jauh." },
		lights = { "Lampu yang menyala", "Hapus lampu yang hampir nggak kelihatan." },
		particles = { "Partikel hidup bersamaan", "Turunkan Rate atau Lifetime di emitter." },
		transparent = { "Part tembus pandang", "Kalau bisa, buat solid atau hilang sepenuhnya." },
		textures = { "Tekstur berbeda", "Pakai ulang tekstur yang sama." },
		precise = { "Collision mesh presisi", "Ubah CollisionFidelity ke Box atau Hull." },
		tinyShadows = { "Part mungil dengan bayangan", "Matikan CastShadow di detail kecil." },
		highlights = { "Highlight yang menyala", "Sisakan yang penting saja." },
		streaming = { "StreamingEnabled mati", "Nyalakan supaya HP cuma memuat area sekitar." },
		scripts = { "Masalah script", "" },
		endlessLoop = "Loop yang mungkin nggak pernah berhenti",
		frameScan = "GetDescendants di setiap frame",
		frameCreate = "Instance.new di setiap frame",
	},
}
end)()

local Selection = game:GetService("Selection")
local RunService = game:GetService("RunService")
local HISTORY_LIMIT = 10

if RunService:IsRunning() then
	return
end

local toolbar = plugin:CreateToolbar("Potato Check")
local button = toolbar:CreateButton("PotatoCheck", "Low-end phone score for this place", "", "Potato Check")
button.ClickableWhenViewportHidden = true
local widget = plugin:CreateDockWidgetPluginGuiAsync(
	"PotatoCheck",
	DockWidgetPluginGuiInfo.new(Enum.InitialDockState.Right, false, false, 340, 520, 260, 260)
)
widget.Title = "Potato Check"
widget.Name = "PotatoCheck"
widget.ZIndexBehavior = Enum.ZIndexBehavior.Sibling

local language = plugin:GetSetting("language")
if language ~= "id" and language ~= "en" then
	language = if string.sub(game:GetService("LocalizationService").RobloxLocaleId, 1, 2) == "id" then "id" else "en"
end
local L = Text[language]
local current -- last scan in this session
local busy, page, message = false, "result", nil

---------------------------------------------------------------- storage

local function storageKey()
	return if game.PlaceId > 0 then "place_" .. game.PlaceId else "local_" .. game.Name
end
local function load()
	local data = plugin:GetSetting(storageKey())
	return if type(data) == "table" and type(data.history) == "table" then data else { history = {} }
end
local function save(data)
	plugin:SetSetting(storageKey(), data)
end

---------------------------------------------------------------- ui helpers

local function color(name)
	return settings().Studio.Theme:GetColor(name)
end
local VERDICT_COLOR = {
	good = Color3.fromRGB(46, 160, 92), ok = Color3.fromRGB(200, 150, 30),
	heavy = Color3.fromRGB(220, 110, 40), bad = Color3.fromRGB(210, 65, 60),
}

local root = Instance.new("ScrollingFrame")
root.Size = UDim2.fromScale(1, 1)
root.BorderSizePixel = 0
root.ScrollBarThickness = 6
root.CanvasSize = UDim2.new()
root.AutomaticCanvasSize = Enum.AutomaticSize.Y
root.ScrollingDirection = Enum.ScrollingDirection.Y
root.Parent = widget

local order = 0
local function make(class, props, parent)
	local instance = Instance.new(class)
	order += 1
	if instance:IsA("GuiObject") then
		instance.LayoutOrder = order
		instance.BorderSizePixel = 0
	end
	for key, value in props do
		instance[key] = value
	end
	instance.Parent = parent
	return instance
end
local function label(text, size, bold, parent, textColor)
	return make("TextLabel", {
		Text = text, TextSize = size, Font = if bold then Enum.Font.BuilderSansBold else Enum.Font.BuilderSans,
		TextColor3 = textColor or color("MainText"), BackgroundTransparency = 1,
		TextWrapped = true, TextXAlignment = Enum.TextXAlignment.Left,
		Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y,
	}, parent)
end
local function pad(parent, amount)
	local p = UDim.new(0, amount)
	make("UIPadding", { PaddingTop = p, PaddingBottom = p, PaddingLeft = p, PaddingRight = p }, parent)
end
local function stack(parent, gap)
	make("UIListLayout", { Padding = UDim.new(0, gap), SortOrder = Enum.SortOrder.LayoutOrder }, parent)
end
local function textButton(text, parent, primary, onClick)
	local b = make("TextButton", {
		Text = text, TextSize = 16, Font = Enum.Font.BuilderSansMedium,
		TextColor3 = color(if primary then "DialogMainButtonText" else "DialogButtonText"),
		BackgroundColor3 = color(if primary then "DialogMainButton" else "DialogButton"),
		Size = UDim2.fromOffset(0, 30), AutomaticSize = Enum.AutomaticSize.X,
	}, parent)
	make("UIPadding", { PaddingLeft = UDim.new(0, 12), PaddingRight = UDim.new(0, 12) }, b)
	make("UICorner", { CornerRadius = UDim.new(0, 5) }, b)
	b.Activated:Connect(onClick)
	return b
end

---------------------------------------------------------------- text

local function number(value)
	local text = tostring(math.floor(value))
	local separator = if language == "id" then "." else ","
	return (string.gsub(string.reverse(string.gsub(string.reverse(text), "(%d%d%d)", "%1" .. separator)), "^%" .. separator, ""))
end
local function points(value)
	local text = string.format("%g", value)
	return if language == "id" then (string.gsub(text, "%.", ",")) else text
end
local function signed(value)
	return (if value > 0 then "+" else "-") .. number(math.abs(value))
end
local function comparison()
	if not current.diff then
		return L.first
	end
	local versus = if current.versusBaseline then L.baseline else L.previous
	local d = current.diff.score
	if d == 0 then
		return string.format(L.same, versus)
	end
	return string.format(if d > 0 then L.better else L.worse, d, versus)
end
local function splitKey(key)
	local path, rule = string.match(key, "^(.*)|(%w+)$")
	return path, L[rule]
end
local function reportText()
	local lines = {
		"Potato Check: " .. current.result.score .. "/100",
		L[current.result.verdict], comparison(), "",
	}
	for _, row in current.result.rows do
		if row.penalty > 0 then
			local what = L[row.id][1]
			if row.id ~= "streaming" then
				what ..= ": " .. number(row.value)
			end
			table.insert(lines, "- " .. string.format(L.more, what, points(row.penalty)))
			if L[row.id][2] ~= "" then
				table.insert(lines, "  " .. L[row.id][2])
			end
		end
	end
	for _, f in current.findings do
		table.insert(lines, string.format("- %s:%d %s", f.path, f.line, L[f.rule]))
	end
	if current.unread > 0 then
		table.insert(lines, string.format(L.unread, current.unread, current.scriptCount))
	end
	table.insert(lines, "")
	table.insert(lines, L.note)
	return table.concat(lines, "\n")
end

---------------------------------------------------------------- render

local render, scan

local function card(onClick)
	local c = make(if onClick then "TextButton" else "Frame", {
		BackgroundColor3 = color("InputFieldBackground"),
		Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y,
	}, root)
	if onClick then
		c.Text = ""
		c.AutoButtonColor = true
		c.Activated:Connect(onClick)
	end
	make("UICorner", { CornerRadius = UDim.new(0, 6) }, c)
	pad(c, 10)
	stack(c, 3)
	return c
end

function render()
	root:ClearAllChildren()
	order = 0
	root.BackgroundColor3 = color("MainBackground")
	pad(root, 12)
	stack(root, 8)

	local bar = make("Frame", {
		BackgroundTransparency = 1, Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y,
	}, root)
	make("UIListLayout", {
		FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 6), Wraps = true,
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, bar)
	if page == "report" then
		textButton(L.back, bar, false, function()
			page = "result"
			render()
		end)
		label(L.copy, 15, false, root, color("SubText"))
		local box = make("TextBox", {
			Text = reportText(), TextEditable = false, ClearTextOnFocus = false, MultiLine = true,
			TextSize = 15, Font = Enum.Font.Code, TextWrapped = true,
			TextColor3 = color("MainText"), BackgroundColor3 = color("InputFieldBackground"),
			TextXAlignment = Enum.TextXAlignment.Left, TextYAlignment = Enum.TextYAlignment.Top,
			Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y,
		}, root)
		pad(box, 10)
		return
	end

	local scanButton = textButton(L.scan, bar, true, function()
		scan()
	end)
	scanButton.Name = "ScanButton"
	if current then
		textButton(L.pin, bar, false, function()
			local data = load()
			data.baseline = current.snapshot
			save(data)
			message = L.pinned
			render()
		end)
		textButton(L.report, bar, false, function()
			page = "report"
			render()
		end)
	end
	textButton(L.lang, bar, false, function()
		language = if language == "id" then "en" else "id"
		L = Text[language]
		plugin:SetSetting("language", language)
		message = nil
		render()
	end)

	if not current then
		label(L.start, 17, false, root)
		label(L.note, 15, false, root, color("SubText"))
		return
	end

	local result = current.result
	label(result.score .. "/100", 40, true, root, VERDICT_COLOR[result.verdict]).Name = "Score"
	label(L[result.verdict], 18, true, root)
	label(message or comparison(), 16, false, root)
	label(L.note, 14, false, root, color("SubText"))

	if current.diff then
		for _, key in current.diff.added do
			local path, what = splitKey(key)
			label(L.added .. ": " .. what .. "\n" .. path, 15, false, root, VERDICT_COLOR.bad)
		end
		for _, key in current.diff.fixed do
			local path, what = splitKey(key)
			label(L.fixed .. ": " .. what .. "\n" .. path, 15, false, root, VERDICT_COLOR.good)
		end
	end

	local shown = 0
	for _, row in result.rows do
		local change = current.diff and current.diff.changes[row.id]
		if row.penalty > 0 and row.id ~= "scripts" then
			shown += 1
			local c = card(function()
				if row.id == "streaming" then
					Selection:Set({ workspace })
					return
				end
				local alive = {}
				for _, instance in current.offenders[row.id] do
					if instance.Parent then
						table.insert(alive, instance)
					end
				end
				Selection:Set(alive)
			end)
			c.Name = "Row_" .. row.id
			local title = L[row.id][1]
			if row.id ~= "streaming" then
				title ..= ": " .. number(row.value)
				if change then
					title ..= " (" .. signed(change) .. ")"
				end
			end
			label(title, 16, true, c)
			label("-" .. points(row.penalty) .. "  " .. L[row.id][2], 15, false, c, color("SubText"))
		end
	end
	for _, f in current.findings do
		shown += 1
		local c = card(function()
			if f.script.Parent then
				Selection:Set({ f.script })
				plugin:OpenScript(f.script, f.line)
			end
		end)
		c.Name = "Finding"
		label(L[f.rule], 16, true, c)
		label(f.path .. ":" .. f.line, 15, false, c, color("SubText"))
	end
	if shown == 0 then
		label(L.clean, 16, false, root)
	end
	if current.unread > 0 then
		label(string.format(L.unread, current.unread, current.scriptCount), 14, false, root, color("SubText"))
	end
end

function scan()
	if busy then
		return
	end
	busy = true
	local ok, problem = pcall(function()
		local scanButton = root:FindFirstChild("ScanButton", true)
		local metrics, offenders, findings, scriptCount, unread = Collector.collect(Analyzer, function(done, total)
			if scanButton and scanButton.Parent then
				scanButton.Text = string.format(L.scanning, math.floor(done / total * 100))
			end
		end)
		local result = Analyzer.score(metrics, findings)
		local snapshot = Analyzer.snapshot(result, metrics, findings, os.time())
		local data = load()
		local before = data.baseline or data.history[#data.history]
		current = {
			result = result, offenders = offenders, findings = findings, snapshot = snapshot,
			scriptCount = scriptCount, unread = unread,
			diff = before and Analyzer.diff(before, snapshot), versusBaseline = data.baseline ~= nil,
		}
		table.insert(data.history, snapshot)
		while #data.history > HISTORY_LIMIT do
			table.remove(data.history, 1)
		end
		save(data)
	end)
	busy = false
	message = nil
	page = "result"
	render()
	if not ok then
		warn("Potato Check: " .. tostring(problem))
	end
end

button.Click:Connect(function()
	widget.Enabled = not widget.Enabled
end)
widget:GetPropertyChangedSignal("Enabled"):Connect(function()
	button:SetActive(widget.Enabled)
end)
button:SetActive(widget.Enabled)
settings().Studio.ThemeChanged:Connect(render)
render()
