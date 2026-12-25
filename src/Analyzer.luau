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
