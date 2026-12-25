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
