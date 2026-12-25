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
