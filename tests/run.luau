local A = require("../src/Analyzer")
local pass, fail = 0, 0
local function check(name, ok)
	if ok then pass += 1 else fail += 1; print("FAIL", name) end
end
local function rules(src)
	local f, ok = A.scanSource(src)
	local out = {}
	for _, x in f do table.insert(out, x.rule .. "@" .. x.line) end
	return table.concat(out, ","), ok
end
local function expect(name, src, want)
	local got, ok = rules(src)
	if got ~= want or not ok then print("  got", got, "parsed", ok) end
	check(name, got == want and ok)
end
expect("endless", "while true do\n x += 1\nend", "endlessLoop@1")
expect("task.wait ok", "while true do\n task.wait(1)\nend", "")
expect("event wait ok", "while true do\n RunService.Heartbeat:Wait()\nend", "")
expect("break ok", "while true do\n if x then break end\nend", "")
expect("comment does not count as wait", "while true do\n -- wait here\n x()\nend", "endlessLoop@1")
expect("string does not count as wait", "while true do\n print('wait')\nend", "endlessLoop@1")
expect("loop in comment", "--[[ while true do end ]] local a = 1", "")
expect("frame scan", "R.Heartbeat:Connect(function(dt)\n for _, v in workspace:GetDescendants() do end\nend)", "frameScan@2")
expect("frame create", "R.RenderStepped:Connect(function()\n local p = Instance.new('Part')\nend)", "frameCreate@2")
expect("outside frame ok", "local d = workspace:GetDescendants()\nR.Heartbeat:Connect(function() x() end)\nInstance.new('Part')", "")
expect("named handler", "local function step()\n workspace:GetDescendants()\nend\nR.Heartbeat:Connect(step)", "frameScan@2")
expect("assigned handler", "local step = function()\n workspace:GetDescendants()\nend\nR.Heartbeat:Connect(step)", "frameScan@2")
expect("bind", "R:BindToRenderStep('a', 1, function(a, b)\n workspace:GetDescendants()\nend)", "frameScan@2")
expect("wait loop", "while task.wait() do\n workspace:GetDescendants()\nend", "frameScan@2")
expect("slow loop ok", "while task.wait(5) do\n workspace:GetDescendants()\nend", "")
expect("if expression", "local a = if b then 1 elseif c then 2 else 3\nwhile true do\n f(if a then 1 else 2)\nend", "endlessLoop@2")
expect("else if", "if a then x() else if b then y() end end\nwhile true do z() end", "endlessLoop@2")
expect("repeat", "repeat local x = 1 until x\nwhile true do z() end", "endlessLoop@2")
expect("keyword field", "local t = { ['end'] = 1 }\nt.x['do'] = 2\nwhile true do z() end", "endlessLoop@3")
expect("long string", "local s = [==[ ]] while true do \n]==]\nwhile true do z() end", "endlessLoop@3")
expect("interp", "local s = `a {b} \\` end`\nwhile true do z() end", "endlessLoop@2")
expect("types", "type T = { a: number, b: () -> () }\nlocal x: T? = nil :: any\nx += 1\nwhile true do z() end", "endlessLoop@4")
expect("generic type before if", "local v = v :: Value<T>\nif v then x() end\nwhile true do z() end", "endlessLoop@3")
local _, ok = A.scanSource("function x( if")
check("broken source is reported as unparsed", ok == false)

local empty = A.score({ streaming = true }, {})
check("empty is 100", empty.score == 100 and empty.verdict == "good")
local worst = { streaming = false }
for _, c in A.Checks do worst[c.id] = c.hard * 10 end
check("worst is 0", A.score(worst, {}).score == 0)
check("streaming only matters when big", A.score({ streaming = false, parts = 100 }, {}).score == 100)
check("script penalty capped", A.score({ streaming = true }, table.create(50, { rule = "frameScan" })).score == 70)
local frozen = A.score({ streaming = true }, { { rule = "endlessLoop" } })
check("one endless loop is never safe", frozen.score == 50 and frozen.verdict == "heavy")
local last = 101
for p = 0, 40000, 1000 do
	local s = A.score({ streaming = true, parts = p }, {}).score
	check("more parts never raises score", s <= last); last = s
end
local function snap(m, f) return A.snapshot(A.score(m, f), m, f, 0) end
local s1 = snap({ streaming = true, parts = 100 }, { { path = "S.A", rule = "frameScan" } })
local s2 = snap({ streaming = true, parts = 9000 }, { { path = "S.B", rule = "endlessLoop" } })
local d = A.diff(s1, s2)
check("diff", d.changes.parts == 8900 and d.changes.lights == nil and d.added[1] == "S.B|endlessLoop" and d.fixed[1] == "S.A|frameScan" and d.score == s2.score - s1.score)
-- what Studio does to a table passed through plugin:SetSetting
local function studioSettings(value)
	if type(value) ~= "table" then return value end
	local copy = {}
	for k, v in value do
		copy[if type(k) == "string" then (string.gsub(k, "%.", "_")) else k] = studioSettings(v)
	end
	return copy
end
local reloaded = A.diff(studioSettings(s1), s1)
check("same scan after saving has no changes", reloaded.score == 0 and #reloaded.added == 0 and #reloaded.fixed == 0 and next(reloaded.changes) == nil)
local fixedLater = A.diff(studioSettings(s1), s2)
check("saved script path survives", fixedLater.fixed[1] == "S.A|frameScan" and fixedLater.added[1] == "S.B|endlessLoop")
local v100 = { score = 90, metrics = {}, scripts = { ["S_A|frameScan"] = 1 } }
check("old saves do not report false changes", #A.diff(v100, s1).added == 0 and #A.diff(v100, s1).fixed == 0)
print(pass .. " passed, " .. fail .. " failed")
if fail > 0 then error("tests failed") end
