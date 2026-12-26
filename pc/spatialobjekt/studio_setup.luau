-- Select the imported scan in Explorer, then paste this into Studio's command bar.
-- It anchors every piece, makes both sides visible, lets players walk on the scan and adds a spawn.

local Selection = game:GetService("Selection")
local ChangeHistoryService = game:GetService("ChangeHistoryService")

local root = Selection:Get()[1]
assert(root, "Select the imported scan in Explorer first.")

local recording = ChangeHistoryService:TryBeginRecording("Set up scan")
local count = 0
local objects = root:GetDescendants()
table.insert(objects, root)
for _, object in objects do
	if object:IsA("MeshPart") then
		object.Anchored = true
		object.DoubleSided = true
		object.CollisionFidelity = Enum.CollisionFidelity.PreciseConvexDecomposition
		count += 1
	end
end

if not workspace:FindFirstChildWhichIsA("SpawnLocation", true) then
	local spawn = Instance.new("SpawnLocation")
	spawn.Anchored = true
	spawn.CanCollide = false
	spawn.Transparency = 1
	spawn.Size = Vector3.new(4, 1, 4)
	-- The converter puts the floor at the scan's own origin.
	local origin = if root:IsA("PVInstance") then root:GetPivot().Position else Vector3.zero
	spawn.Position = origin + Vector3.new(0, 1, 0)
	spawn.Parent = workspace
end

if recording then
	ChangeHistoryService:FinishRecording(recording, Enum.FinishRecordingOperation.Commit)
end
print(`Set up {count} scan meshes.`)
