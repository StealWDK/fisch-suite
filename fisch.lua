-- fisch bench kit v1.0 -- one file, input-sim only
-- Roblox Fisch: place 16732694052, universe 5750914919
-- No game remotes are fired. Cast, bite, minigame and shake all go through
-- simulated mouse/keyboard input -- the same lane a desktop macro uses.
--
-- Menu: RightShift (toggle) | F auto fish | G auto shake | H equip rod
--       J bobber ESP | K speed | End unload | F10 probe dump
--
-- Defaults: everything OFF at boot except Equip rod. Press F to arm.

local VERSION = "1.0"
local UNIVERSE_ID = 5750914919
local PLACE_IDS = { [16732694052] = true }

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")
local StarterGui = game:GetService("StarterGui")

local VirtualInput = nil
do
	local ok, service = pcall(function() return game:GetService("VirtualInputManager") end)
	if ok then VirtualInput = service end
end

-- gate: universe first, then known places, then name
local function isFisch()
	if game.GameId == UNIVERSE_ID then return true end
	if PLACE_IDS[game.PlaceId] then return true end
	local name = string.lower(tostring(game.Name or ""))
	return string.find(name, "fisch", 1, true) ~= nil
end
if not isFisch() then
	warn(string.format("[fisch] wrong game: place %s universe %s - join Fisch first", tostring(game.PlaceId), tostring(game.GameId)))
	pcall(function()
		StarterGui:SetCore("SendNotification", {
			Title = "fisch bench",
			Text = "wrong game, join Fisch then execute",
			Duration = 5,
		})
	end)
	return
end

local localPlayer = Players.LocalPlayer
if not localPlayer then
	repeat task.wait(0.1) until Players.LocalPlayer
	localPlayer = Players.LocalPlayer
end

local env = (type(getgenv) == "function" and getgenv()) or _G
if type(env) ~= "table" then env = _G end
if type(env.__fischBenchUnload) == "function" then
	pcall(env.__fischBenchUnload)
end

-- ======================================================================
-- config (live table, menu edits it in place)
-- ======================================================================
local CFG = {
	autoFish = false,
	autoShake = false,
	equipRod = true,
	bobberEsp = false,
	speed = false,

	walkSpeed = 36,
	jumpPower = 55,

	castHoldMin = 0.55,
	castHoldMax = 0.90,
	castTimeout = 14,
	castDelayMin = 0.45,
	castDelayMax = 1.20,
	biteTimeout = 30,
	biteDrop = 0.35,
	bitePoll = 0.04,
	reelClickHold = 0.09,
	reelWait = 3.5,
	minigameTimeout = 40,
	minigamePoll = 0.03,
	minigameDeadband = 0.04,
	leadTime = 0.06,
	toggleFloor = 0.03,
	pulseHold = 0.34,
	pulseRest = 0.16,

	shakeEvery = 2.4,
	shakeFallbackKey = "Space",
	useShakeKey = false,

	uiRefresh = 0.15,
	maxScan = 5000,
}

local PATTERNS = {
	bobber = { "bobber", "float", "fishingbobber", "bait" },
	minigame = { "fishingminigame", "minigame", "fishgame", "fishinggame", "fishingbar", "reel" },
	rod = { "rod", "fishing" },
	shake = { "shake" },
}

local state = {
	alive = true,
	armed = false,
	stage = "idle",
	casts = 0,
	reels = 0,
	fails = 0,
	shakes = 0,
	startedAt = os.clock(),
	mouseDown = false,
	mx = 0,
	my = 0,
	lastFlip = 0,
	bobber = nil,
	bobberAt = 0,
	minigameFrame = nil,
	minigameAt = 0,
	solveBar = "",
	solveMarker = "",
	solveAxis = "",
	solves = 0,
	pulses = 0,
	shakeButton = nil,
	shakeButtonAt = 0,
	workerRun = 0,
	errorStreak = 0,
	lastError = "",
	savedSpeed = nil,
	espOwner = nil,
	espHighlight = nil,
	espLabel = nil,
	ui = nil,
	gui = nil,
	conns = {},
}

-- ======================================================================
-- utilities
-- ======================================================================
local function log(message)
	print("[fisch] " .. tostring(message))
end

local function notify(text)
	pcall(function()
		StarterGui:SetCore("SendNotification", { Title = "fisch bench", Text = text, Duration = 2.5 })
	end)
end

local function clamp(v, lo, hi)
	if v < lo then return lo end
	if v > hi then return hi end
	return v
end

local function randRange(a, b)
	return a + math.random() * (b - a)
end

local function contains(haystack, needle)
	if haystack == nil or needle == nil then return false end
	return string.find(string.lower(tostring(haystack)), string.lower(tostring(needle)), 1, true) ~= nil
end

local function matchesAny(name, patterns)
	for i = 1, #patterns do
		if contains(name, patterns[i]) then return true end
	end
	return false
end

local function track(connection)
	state.conns[#state.conns + 1] = connection
	return connection
end

-- ======================================================================
-- character / camera helpers
-- ======================================================================
local function character()
	return localPlayer.Character
end

local function humanoid()
	local c = character()
	if not c then return nil end
	return c:FindFirstChildOfClass("Humanoid")
end

local function rootPart()
	local c = character()
	if not c then return nil end
	return c:FindFirstChild("HumanoidRootPart")
end

local function playerGui()
	return localPlayer:FindFirstChildOfClass("PlayerGui")
end

local function viewportCentre()
	local cam = Workspace.CurrentCamera
	local vs = cam and cam.ViewportSize
	if vs and vs.X and vs.Y then
		return math.floor(vs.X * 0.5), math.floor(vs.Y * 0.5)
	end
	return 512, 384
end

-- ======================================================================
-- input layer: VirtualInputManager first, executor mouse helpers second
-- ======================================================================
local function mouseRelease()
	if not state.mouseDown then return end
	state.mouseDown = false
	local ok = false
	if VirtualInput then
		ok = pcall(function()
			VirtualInput:SendMouseButtonEvent(state.mx, state.my, 0, false, game, 1)
		end)
	end
	if not ok and type(mouse1release) == "function" then
		pcall(mouse1release)
	end
end

local function mousePress(x, y)
	if state.mouseDown then
		if state.mx == x and state.my == y then return true end
		mouseRelease()
	end
	local ok = false
	if VirtualInput then
		ok = pcall(function()
			VirtualInput:SendMouseButtonEvent(x, y, 0, true, game, 1)
		end)
	end
	if not ok and type(mouse1press) == "function" then
		ok = pcall(mouse1press)
	end
	if not ok then
		state.lastError = "no mouse injection (VirtualInputManager blocked)"
		return false
	end
	state.mouseDown, state.mx, state.my, state.lastFlip = true, x, y, os.clock()
	return true
end

local function mouseClick(x, y, hold)
	if not x or not y then x, y = viewportCentre() end
	if not mousePress(x, y) then return false end
	task.wait(hold or 0.06)
	mouseRelease()
	return true
end

local function sendKey(keyName)
	local key = Enum.KeyCode[keyName]
	if not key then return false end
	local ok = false
	if VirtualInput then
		ok = pcall(function() VirtualInput:SendKeyEvent(true, key, false, game) end)
		if ok then
			task.wait(0.05)
			pcall(function() VirtualInput:SendKeyEvent(false, key, false, game) end)
		end
	end
	if not ok and type(keypress) == "function" then
		ok = pcall(keypress, 0.05)
	end
	return ok
end

-- ======================================================================
-- bobber discovery: bounded BFS, nearest matching BasePart
-- ======================================================================
local function findBobber()
	local origin = rootPart()
	if not origin then return nil end
	local best, bestDist = nil, 300
	local visited = 0
	local queue = {}

	local c = character()
	if c then
		for _, d in ipairs(c:GetDescendants()) do
			if d:IsA("BasePart") and matchesAny(d.Name, PATTERNS.bobber) then
				local dist = (d.Position - origin.Position).Magnitude
				if dist < bestDist then best, bestDist = d, dist end
			end
		end
	end
	if best then return best end

	local objects = Workspace:FindFirstChild("Objects")
	if objects then queue[#queue + 1] = objects end
	queue[#queue + 1] = Workspace

	local head = 1
	while head <= #queue and visited < CFG.maxScan do
		local node = queue[head]
		head = head + 1
		local children = node:GetChildren()
		for i = 1, #children do
			local child = children[i]
			visited = visited + 1
			if visited > CFG.maxScan then break end
			local cls = child.ClassName
			if child:IsA("BasePart") then
				if matchesAny(child.Name, PATTERNS.bobber) then
					local dist = (child.Position - origin.Position).Magnitude
					if dist < bestDist then best, bestDist = child, dist end
				end
			elseif cls == "Model" or cls == "Folder" or cls == "Accessory" or cls == "Workspace" then
				if #queue < 30000 then queue[#queue + 1] = child end
			end
		end
	end
	return best
end

local function currentBobber()
	if state.bobber and state.bobber.Parent then return state.bobber end
	if os.clock() < state.bobberAt then return state.bobber end
	state.bobberAt = os.clock() + 0.2
	state.bobber = findBobber()
	return state.bobber
end

-- ======================================================================
-- minigame: find the frame, learn bar + marker by observation
-- ======================================================================
local function isVisible(inst)
	local node = inst
	while node and node ~= game do
		local okV, visible = pcall(function() return node.Visible end)
		if okV and visible == false then return false end
		local okE, enabled = pcall(function() return node.Enabled end)
		if okE and enabled == false then return false end
		node = node.Parent
	end
	return inst ~= nil and inst.Parent ~= nil
end

local function findNamedMinigame()
	local gui = playerGui()
	if not gui then return nil end
	local list = gui:GetDescendants()
	for i = 1, #list do
		local d = list[i]
		if d:IsA("GuiObject") and d.Visible and matchesAny(d.Name, PATTERNS.minigame) then
			return d
		end
	end
	return nil
end

local function findShapedMinigame()
	local gui = playerGui()
	local cam = Workspace.CurrentCamera
	if not (gui and cam) then return nil end
	local vs = cam.ViewportSize
	if not (vs and vs.X and vs.Y) then return nil end
	local best, bestArea = nil, math.huge
	local list = gui:GetDescendants()
	for i = 1, #list do
		local d = list[i]
		if d:IsA("GuiObject") and d.Visible then
			local size = d.AbsoluteSize
			if size and size.X >= 140 and size.Y >= 36 and size.X <= vs.X * 0.9 and size.Y <= vs.Y * 0.85 then
				local kids = 0
				local children = d:GetChildren()
				for j = 1, #children do
					local ch = children[j]
					if ch:IsA("GuiObject") and ch.Visible then kids = kids + 1 end
				end
				if kids >= 2 then
					local area = size.X * size.Y
					if area < bestArea then best, bestArea = d, area end
				end
			end
		end
	end
	return best
end

local function findMinigame(allowShaped)
	if state.minigameFrame and state.minigameFrame.Parent and isVisible(state.minigameFrame) then
		return state.minigameFrame
	end
	if os.clock() < state.minigameAt then return nil end
	state.minigameAt = os.clock() + 0.12
	state.minigameFrame = findNamedMinigame()
	if not state.minigameFrame and allowShaped then
		state.minigameFrame = findShapedMinigame()
	end
	return state.minigameFrame
end

local function snapshot(container)
	local list, positions = {}, {}
	local n = 0
	local all = container:GetDescendants()
	for i = 1, #all do
		local d = all[i]
		if n >= 240 then break end
		if d:IsA("GuiObject") and d.Visible then
			local size = d.AbsoluteSize
			if size and size.X > 3 and size.Y > 3 then
				n = n + 1
				list[n] = d
				local p = d.AbsolutePosition
				positions[d] = { x = p.X + size.X * 0.5, y = p.Y + size.Y * 0.5 }
			end
		end
	end
	return list, positions
end

local function midCoord(inst, axis)
	local p, s = inst.AbsolutePosition, inst.AbsoluteSize
	if axis == "y" then return p.Y + s.Y * 0.5 end
	return p.X + s.X * 0.5
end

-- Press once, see what moves: the object that follows our press is the bar,
-- the one that drifts on its own is the marker/target.
local function calibrate(container)
	local list, before = snapshot(container)
	if #list < 2 then return nil end

	local cx, cy = viewportCentre()
	if not mousePress(cx, cy) then return nil end
	task.wait(0.2)
	local _, during = snapshot(container)
	mouseRelease()
	task.wait(0.14)
	local _, after = snapshot(container)

	local bar, barMove, axis = nil, 0, "y"
	for i = 1, #list do
		local inst = list[i]
		local a, b = before[inst], during[inst]
		if a and b then
			local dx, dy = b.x - a.x, b.y - a.y
			local m = math.abs(dx) + math.abs(dy)
			if m > barMove then
				bar, barMove = inst, m
				if math.abs(dy) >= math.abs(dx) then axis = "y" else axis = "x" end
			end
		end
	end
	if not bar or barMove < 1.2 then return nil end

	local marker, markMove = nil, 0
	for i = 1, #list do
		local inst = list[i]
		if inst ~= bar then
			local b, d = during[inst], after[inst]
			if b and d then
				local m = math.abs(axis == "y" and (d.y - b.y) or (d.x - b.x))
				if m > markMove then marker, markMove = inst, m end
			end
		end
	end
	if not marker or markMove < 0.4 then return nil end

	local a, b = before[bar], during[bar]
	if not (a and b) then return nil end
	local dir
	if axis == "y" then dir = b.y - a.y else dir = b.x - a.x end
	if math.abs(dir) < 0.2 then return nil end
	state.calibDir = dir
	state.calibBarBefore = a.y
	state.calibBarDuring = b.y
	state.calibMarkerDuring = during[marker] and during[marker].y or -1
	state.calibMarkerAfter = after[marker] and after[marker].y or -1
	return bar, marker, axis, dir
end

local function pulseMinigame(container)
	state.pulses = state.pulses + 1
	local started = os.clock()
	local cx, cy = viewportCentre()
	while state.alive and state.armed and os.clock() - started < CFG.minigameTimeout do
		if not (container and container.Parent and isVisible(container)) then break end
		if mousePress(cx, cy) then
			task.wait(CFG.pulseHold)
			mouseRelease()
			task.wait(CFG.pulseRest)
		else
			break
		end
	end
	mouseRelease()
end

local function solveMinigame(container)
	local bar, marker, axis, dir = calibrate(container)
	if not bar or not marker then
		state.lastError = "minigame calibration failed, pulse fallback"
		pulseMinigame(container)
		return false
	end

	local started = os.clock()
	local cx, cy = viewportCentre()
	state.solves = state.solves + 1
	state.solveBar = tostring(bar.Name)
	state.solveMarker = tostring(marker.Name)
	state.solveAxis = axis
	state.solveLog = state.solveLog or {}
	state.solveLog[#state.solveLog + 1] = {
		bar = tostring(bar.Name),
		marker = tostring(marker.Name),
		axis = axis,
		dir = dir,
	}
	local lastMarker = midCoord(marker, axis)
	local lastBar = midCoord(bar, axis)
	local velocity = 0
	local stillSince = os.clock()

	while state.alive and state.armed and os.clock() - started < CFG.minigameTimeout do
		if not (bar.Parent and marker.Parent and isVisible(bar) and isVisible(marker)) then break end

		local barCoord = midCoord(bar, axis)
		local markerCoord = midCoord(marker, axis)
		local dt = math.max(CFG.minigamePoll, 0.016)
		velocity = velocity * 0.65 + ((markerCoord - lastMarker) / dt) * 0.35

		local barSpan = axis == "y" and bar.AbsoluteSize.Y or bar.AbsoluteSize.X
		local deadband = math.max(1.5, barSpan * CFG.minigameDeadband)
		local target = markerCoord + velocity * CFG.leadTime
		local errorValue = target - barCoord
		local wantsHold = math.abs(errorValue) > deadband and (errorValue * dir > 0)
		if state.trace then
			state.trace[#state.trace + 1] = {
				t = os.clock() - started,
				bar = barCoord,
				marker = markerCoord,
				target = target,
				err = errorValue,
				dir = dir,
				want = wantsHold,
				down = state.mouseDown,
			}
		end

		if os.clock() - state.lastFlip >= CFG.toggleFloor then
			if wantsHold and not state.mouseDown then
				mousePress(cx, cy)
			elseif not wantsHold and state.mouseDown then
				mouseRelease()
			end
		end

		if math.abs(barCoord - lastBar) < 0.12 and math.abs(markerCoord - lastMarker) < 0.12 then
			if os.clock() - stillSince > 2.2 then break end
		else
			stillSince = os.clock()
		end
		lastBar, lastMarker = barCoord, markerCoord
		task.wait(CFG.minigamePoll)
	end

	mouseRelease()
	return true
end

-- ======================================================================
-- actions: rod, shake, speed, ESP
-- ======================================================================
local function equipRod()
	local c, h = character(), humanoid()
	if not (c and h) then return false end
	local equipped = c:FindFirstChildWhichIsA("Tool")
	if equipped and matchesAny(equipped.Name, PATTERNS.rod) then return true end
	local backpack = localPlayer:FindFirstChildOfClass("Backpack")
	if not backpack then return false end
	local tools = backpack:GetChildren()
	for i = 1, #tools do
		local tool = tools[i]
		if tool:IsA("Tool") and matchesAny(tool.Name, PATTERNS.rod) then
			if pcall(function() h:EquipTool(tool) end) then return true end
		end
	end
	return false
end

local function findShakeButton()
	if state.shakeButton and state.shakeButton.Parent and state.shakeButton.Visible then
		return state.shakeButton
	end
	if os.clock() < state.shakeButtonAt then return nil end
	state.shakeButtonAt = os.clock() + 0.15
	local gui = playerGui()
	if not gui then return nil end
	state.shakeButton = nil
	local list = gui:GetDescendants()
	for i = 1, #list do
		local d = list[i]
		if (d:IsA("TextButton") or d:IsA("ImageButton")) and d.Visible then
			local haystack = tostring(d.Name or "")
			if d:IsA("TextButton") then haystack = haystack .. " " .. tostring(d.Text or "") end
			if matchesAny(haystack, PATTERNS.shake) then
				state.shakeButton = d
				return d
			end
		end
	end
	return nil
end

local function shakeOnce()
	local button = findShakeButton()
	if button then
		local p, s = button.AbsolutePosition, button.AbsoluteSize
		if p and s then
			local ok = mouseClick(p.X + s.X * 0.5, p.Y + s.Y * 0.5, 0.05)
			if ok then state.shakes = state.shakes + 1 end
			return ok
		end
	end
	if CFG.useShakeKey and sendKey(CFG.shakeFallbackKey) then
		state.shakes = state.shakes + 1
		return true
	end
	return false
end

local function applySpeed()
	local h = humanoid()
	if not h then return end
	if CFG.speed then
		if not state.savedSpeed then
			state.savedSpeed = {
				walk = h.WalkSpeed,
				jump = h.JumpPower,
				useJump = h.UseJumpPower,
			}
		end
		h.WalkSpeed = CFG.walkSpeed
		h.UseJumpPower = true
		h.JumpPower = CFG.jumpPower
	elseif state.savedSpeed then
		h.WalkSpeed = state.savedSpeed.walk
		h.UseJumpPower = state.savedSpeed.useJump
		h.JumpPower = state.savedSpeed.jump
		state.savedSpeed = nil
	end
end

local function clearEsp()
	if state.espHighlight then pcall(function() state.espHighlight:Destroy() end) end
	if state.espLabel then pcall(function() state.espLabel:Destroy() end) end
	state.espHighlight, state.espLabel, state.espOwner = nil, nil, nil
end

local function updateEsp()
	if not CFG.bobberEsp then
		if state.espHighlight or state.espLabel then clearEsp() end
		return
	end
	local bobber = currentBobber()
	if not bobber then
		if state.espHighlight or state.espLabel then clearEsp() end
		return
	end
	if state.espOwner ~= bobber then
		clearEsp()
		state.espOwner = bobber
		pcall(function()
			local highlight = Instance.new("Highlight")
			highlight.Name = "FischBobberHighlight"
			highlight.FillColor = Color3.fromRGB(60, 190, 255)
			highlight.FillTransparency = 0.55
			highlight.OutlineColor = Color3.fromRGB(180, 235, 255)
			highlight.OutlineTransparency = 0
			highlight.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
			highlight.Adornee = bobber
			highlight.Parent = bobber
			state.espHighlight = highlight

			local billboard = Instance.new("BillboardGui")
			billboard.Name = "FischBobberLabel"
			billboard.Size = UDim2.fromOffset(96, 18)
			billboard.StudsOffset = Vector3.new(0, 1.5, 0)
			billboard.AlwaysOnTop = true
			billboard.Parent = bobber
			local label = Instance.new("TextLabel")
			label.Size = UDim2.fromScale(1, 1)
			label.BackgroundTransparency = 1
			label.Font = Enum.Font.Code
			label.TextSize = 12
			label.TextColor3 = Color3.fromRGB(180, 235, 255)
			label.Text = "bobber"
			label.Parent = billboard
			state.espLabel = label
		end)
	end
	if state.espLabel and state.espLabel.Parent then
		local origin = rootPart()
		if origin then
			state.espLabel.Text = string.format("bobber %.0f", (bobber.Position - origin.Position).Magnitude)
		end
	end
end

-- ======================================================================
-- cast cycle
-- ======================================================================
local function waitForBobber(timeout, previous, prevPos)
	local deadline = os.clock() + timeout
	repeat
		local b = currentBobber()
		if b then
			if b ~= previous then return b end
			if prevPos and (b.Position - prevPos).Magnitude > 3 then return b end
		end
		task.wait(0.08)
	until os.clock() > deadline or not state.alive or not state.armed
	return nil
end

local function waitForBite(bobber)
	local peak = bobber.Position.Y
	local started = os.clock()
	local nextShake = started + CFG.shakeEvery
	while state.alive and state.armed do
		if os.clock() - started > CFG.biteTimeout then return false end
		if not bobber.Parent then return true end

		local y = bobber.Position.Y
		if y > peak then peak = y end
		if peak - y >= CFG.biteDrop then return true end

		if findMinigame(false) then return true end

		if CFG.autoShake and os.clock() >= nextShake then
			nextShake = os.clock() + CFG.shakeEvery + math.random() * 0.5
			shakeOnce()
		end
		task.wait(CFG.bitePoll)
	end
	return false
end

local function runCycle()
	if CFG.equipRod then equipRod() end
	local h = humanoid()
	if not h or h.Health <= 0 then
		state.lastError = "no living character"
		return false
	end

	local cx, cy = viewportCentre()
	local previous = currentBobber()
	local prevPos = previous and previous.Position or nil
	state.bobber = nil
	state.bobberAt = 0
	state.minigameFrame = nil
	state.minigameAt = 0

	state.stage = "casting"
	if not mousePress(cx, cy) then return false end
	task.wait(randRange(CFG.castHoldMin, CFG.castHoldMax))
	mouseRelease()
	state.casts = state.casts + 1

	local bobber = waitForBobber(CFG.castTimeout, previous, prevPos)
	if not bobber then
		state.fails = state.fails + 1
		state.lastError = "no bobber after cast (run F10 probe)"
		return false
	end

	state.stage = "waiting"
	if not waitForBite(bobber) then
		state.fails = state.fails + 1
		state.lastError = "no bite"
		mouseRelease()
		return false
	end

	state.stage = "reeling"
	mousePress(cx, cy)
	task.wait(CFG.reelClickHold)
	mouseRelease()

	local frame = findMinigame(false)
	local deadline = os.clock() + CFG.reelWait
	while not frame and os.clock() < deadline and state.alive and state.armed do
		task.wait(0.08)
		frame = findMinigame(true)
	end

	if frame then
		state.stage = "minigame"
		solveMinigame(frame)
		state.reels = state.reels + 1
		state.lastError = ""
	else
		state.fails = state.fails + 1
		state.lastError = "minigame frame not found"
	end
	state.minigameFrame = nil
	state.minigameAt = 0
	state.bobber = nil
	state.bobberAt = 0
	state.stage = "idle"
	mouseRelease()
	return true
end

-- ======================================================================
-- UI
-- ======================================================================
local ROWS = {
	{ key = "autoFish", label = "Auto fish", hotkey = "F" },
	{ key = "autoShake", label = "Auto shake", hotkey = "G" },
	{ key = "equipRod", label = "Equip rod", hotkey = "H" },
	{ key = "bobberEsp", label = "Bobber ESP", hotkey = "J" },
	{ key = "speed", label = "Speed boost", hotkey = "K" },
}

local refreshUi, setArmed, setOption

local function guiParent()
	if type(gethui) == "function" then
		local ok, parent = pcall(gethui)
		if ok and parent then return parent end
	end
	local pg = playerGui()
	if pg then return pg end
	local ok, core = pcall(function() return game:GetService("CoreGui") end)
	if ok and core then return core end
	return nil
end

local function buildGui()
	if state.gui then return end
	local parent = guiParent()
	if not parent then return end

	local gui = Instance.new("ScreenGui")
	gui.Name = "FischBench"
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	gui.DisplayOrder = 9999
	local okParent = pcall(function() gui.Parent = parent end)
	if not okParent or not gui.Parent then
		local pg = playerGui()
		if pg then pcall(function() gui.Parent = pg end) end
	end
	if not gui.Parent then
		pcall(function() gui:Destroy() end)
		return
	end

	local panel = Instance.new("Frame")
	panel.Name = "Panel"
	panel.Size = UDim2.fromOffset(300, 268)
	panel.Position = UDim2.new(1, -18, 1, -18)
	panel.AnchorPoint = Vector2.new(1, 1)
	panel.BackgroundColor3 = Color3.fromRGB(9, 12, 17)
	panel.BackgroundTransparency = 0.05
	panel.BorderSizePixel = 0
	panel.Parent = gui

	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 10)
	corner.Parent = panel

	local stroke = Instance.new("UIStroke")
	stroke.Color = Color3.fromRGB(38, 52, 68)
	stroke.Thickness = 1
	stroke.Parent = panel

	local title = Instance.new("TextLabel")
	title.Size = UDim2.new(1, -20, 0, 22)
	title.Position = UDim2.fromOffset(12, 8)
	title.BackgroundTransparency = 1
	title.Font = Enum.Font.Code
	title.TextSize = 14
	title.TextXAlignment = Enum.TextXAlignment.Left
	title.TextColor3 = Color3.fromRGB(120, 220, 255)
	title.Text = "FISCH BENCH  v" .. VERSION
	title.Parent = panel

	local hint = Instance.new("TextLabel")
	hint.Size = UDim2.new(1, -20, 0, 14)
	hint.Position = UDim2.fromOffset(12, 28)
	hint.BackgroundTransparency = 1
	hint.Font = Enum.Font.Code
	hint.TextSize = 10
	hint.TextXAlignment = Enum.TextXAlignment.Left
	hint.TextColor3 = Color3.fromRGB(105, 120, 140)
	hint.Text = "RightShift menu | End unload | F10 probe"
	hint.Parent = panel

	local status = Instance.new("TextLabel")
	status.Size = UDim2.new(1, -20, 0, 16)
	status.Position = UDim2.fromOffset(12, 46)
	status.BackgroundTransparency = 1
	status.Font = Enum.Font.Code
	status.TextSize = 11
	status.TextXAlignment = Enum.TextXAlignment.Left
	status.TextColor3 = Color3.fromRGB(225, 235, 245)
	status.Text = "idle"
	status.Parent = panel

	local stats = Instance.new("TextLabel")
	stats.Size = UDim2.new(1, -20, 0, 16)
	stats.Position = UDim2.fromOffset(12, 62)
	stats.BackgroundTransparency = 1
	stats.Font = Enum.Font.Code
	stats.TextSize = 11
	stats.TextXAlignment = Enum.TextXAlignment.Left
	stats.TextColor3 = Color3.fromRGB(150, 165, 180)
	stats.Text = "casts 0  reels 0"
	stats.Parent = panel

	local rowMap = {}
	for i = 1, #ROWS do
		local row = ROWS[i]
		local btn = Instance.new("TextButton")
		btn.Name = "Row_" .. row.key
		btn.Size = UDim2.new(1, -20, 0, 26)
		btn.Position = UDim2.fromOffset(10, 86 + (i - 1) * 30)
		btn.BackgroundColor3 = Color3.fromRGB(18, 23, 32)
		btn.BackgroundTransparency = 0.05
		btn.AutoButtonColor = false
		btn.BorderSizePixel = 0
		btn.Font = Enum.Font.Code
		btn.TextSize = 12
		btn.TextXAlignment = Enum.TextXAlignment.Left
		btn.TextColor3 = Color3.fromRGB(200, 212, 224)
		btn.Text = ""
		btn.Parent = panel
		local rowCorner = Instance.new("UICorner")
		rowCorner.CornerRadius = UDim.new(0, 6)
		rowCorner.Parent = btn
		btn.MouseButton1Click:Connect(function()
			setOption(row.key, not CFG[row.key])
		end)
		rowMap[row.key] = btn
	end

	local footer = Instance.new("TextLabel")
	footer.Size = UDim2.new(1, -20, 0, 14)
	footer.Position = UDim2.fromOffset(12, 246)
	footer.BackgroundTransparency = 1
	footer.Font = Enum.Font.Code
	footer.TextSize = 10
	footer.TextXAlignment = Enum.TextXAlignment.Left
	footer.TextColor3 = Color3.fromRGB(95, 108, 125)
	footer.Text = "input-sim only | no remotes"
	footer.Parent = panel

	state.gui = gui
	state.ui = {
		gui = gui,
		status = status,
		stats = stats,
		rows = rowMap,
		hidden = false,
	}
	refreshUi(true)
	log("panel mounted")
end

function refreshUi(force)
	if not state.ui or not state.ui.gui then return end
	local ui = state.ui
	ui.status.Text = string.format("stage %-9s armed %s", state.stage, state.armed and "ON" or "off")
	local extra = state.lastError ~= "" and ("  ! " .. state.lastError) or ""
	ui.stats.Text = string.format("casts %d  reels %d  fails %d  shakes %d%s", state.casts, state.reels, state.fails, state.shakes, extra)
	if #ui.stats.Text > 44 then ui.stats.Text = string.sub(ui.stats.Text, 1, 44) end
	for i = 1, #ROWS do
		local row = ROWS[i]
		local btn = ui.rows[row.key]
		if btn then
			local on = CFG[row.key] and true or false
			btn.Text = string.format("  [%s]  %-12s  %s", row.hotkey, row.label, on and "ON" or "OFF")
			if on then
				btn.TextColor3 = Color3.fromRGB(140, 240, 190)
				btn.BackgroundColor3 = Color3.fromRGB(20, 44, 38)
			else
				btn.TextColor3 = Color3.fromRGB(165, 178, 192)
				btn.BackgroundColor3 = Color3.fromRGB(18, 23, 32)
			end
		end
	end
end

function setArmed(on)
	CFG.autoFish = on and true or false
	state.armed = CFG.autoFish
	if state.armed then
		state.workerRun = state.workerRun + 1
		local run = state.workerRun
		state.errorStreak = 0
		task.spawn(function()
			while state.alive and state.armed and state.workerRun == run do
				local ok, err = pcall(runCycle)
				if ok then
					state.errorStreak = 0
				else
					state.errorStreak = state.errorStreak + 1
					state.lastError = tostring(err)
					mouseRelease()
					if state.errorStreak >= 5 then
						state.armed = false
						CFG.autoFish = false
						state.stage = "idle"
						log("stopped after 5 errors: " .. state.lastError)
						break
					end
				end
				if state.alive and state.armed and state.workerRun == run then
					state.stage = "resting"
					task.wait(randRange(CFG.castDelayMin, CFG.castDelayMax))
				end
			end
			if state.workerRun == run then
				state.stage = "idle"
				mouseRelease()
				refreshUi(true)
			end
		end)
		notify("auto fish ON")
	else
		state.workerRun = state.workerRun + 1
		state.stage = "idle"
		mouseRelease()
		notify("auto fish off")
	end
	refreshUi(true)
end

function setOption(key, value)
	value = value and true or false
	if key == "autoFish" then
		setArmed(value)
		return
	elseif key == "autoShake" then
		CFG.autoShake = value
	elseif key == "equipRod" then
		CFG.equipRod = value
		if value then equipRod() end
	elseif key == "bobberEsp" then
		CFG.bobberEsp = value
		if not value then clearEsp() end
	elseif key == "speed" then
		CFG.speed = value
		applySpeed()
	end
	refreshUi(true)
end

-- ======================================================================
-- probe dump (F10)
-- ======================================================================
local function probe()
	log("--- probe ---")
	log(string.format("place %s universe %s game %s", tostring(game.PlaceId), tostring(game.GameId), tostring(game.Name)))
	local gui = playerGui()
	if gui then
		local printed = 0
		local function walk(inst, depth)
			if printed >= 60 or depth > 4 then return end
			local children = inst:GetChildren()
			for i = 1, #children do
				local child = children[i]
				if printed >= 60 then return end
				printed = printed + 1
				local extra = ""
				if child:IsA("GuiObject") then
					local size = child.AbsoluteSize
					extra = string.format(" [%s] %dx%d%s", child.ClassName, size.X, size.Y, child.Visible and "" or " hidden")
					if child:IsA("TextButton") then extra = extra .. " text=" .. tostring(child.Text) end
				else
					extra = " [" .. tostring(child.ClassName) .. "]"
				end
				print("[fisch:probe] " .. string.rep("  ", depth) .. child.Name .. extra)
				walk(child, depth + 1)
			end
		end
		walk(gui, 0)
	end
	local origin = rootPart()
	if origin then
		local shown = 0
		local all = Workspace:GetDescendants()
		for i = 1, #all do
			local d = all[i]
			if shown >= 25 then break end
			if d:IsA("BasePart") and matchesAny(d.Name, PATTERNS.bobber) then
				shown = shown + 1
				local dist = (d.Position - origin.Position).Magnitude
				print(string.format("[fisch:probe] bobber-candidate %s [%s] %.1f studs", d:GetFullName(), d.ClassName, dist))
			end
		end
		if shown == 0 then log("no bobber-named parts right now (cast first, then F10)") end
	end
	local h = humanoid()
	log(string.format("humanoid walk=%s jump=%s health=%s", tostring(h and h.WalkSpeed), tostring(h and h.JumpPower), tostring(h and h.Health)))
	local backpack = localPlayer:FindFirstChildOfClass("Backpack")
	if backpack then
		local tools = backpack:GetChildren()
		for i = 1, #tools do
			if tools[i]:IsA("Tool") then log("backpack tool: " .. tools[i].Name) end
		end
	end
	log("--- end probe ---")
end

-- ======================================================================
-- unload
-- ======================================================================
local function unload()
	if not state.alive then return end
	state.alive = false
	state.armed = false
	CFG.autoFish = false
	state.workerRun = state.workerRun + 1
	mouseRelease()
	CFG.speed = false
	applySpeed()
	clearEsp()
	for i = 1, #state.conns do
		pcall(function() state.conns[i]:Disconnect() end)
	end
	state.conns = {}
	if state.gui then
		pcall(function() state.gui:Destroy() end)
		state.gui = nil
	end
	state.ui = nil
	if env.__fischBenchUnload == unload then env.__fischBenchUnload = nil end
	if env.__fischBench and env.__fischBench.unload == unload then env.__fischBench = nil end
	log("unloaded, mouse released")
end
env.__fischBenchUnload = unload

-- ======================================================================
-- hotkeys + render loop + boot
-- ======================================================================
local KEY_ACTIONS = {
	[Enum.KeyCode.F] = function() setOption("autoFish", not CFG.autoFish) end,
	[Enum.KeyCode.G] = function() setOption("autoShake", not CFG.autoShake) end,
	[Enum.KeyCode.H] = function() setOption("equipRod", not CFG.equipRod) end,
	[Enum.KeyCode.J] = function() setOption("bobberEsp", not CFG.bobberEsp) end,
	[Enum.KeyCode.K] = function() setOption("speed", not CFG.speed) end,
	[Enum.KeyCode.F10] = function() probe() end,
}

track(UserInputService.InputBegan:Connect(function(input, processed)
	if processed or not state.alive then return end
	if input.UserInputType ~= Enum.UserInputType.Keyboard then return end
	local code = input.KeyCode
	if code == Enum.KeyCode.RightShift then
		if state.ui and state.ui.gui then
			state.ui.hidden = not state.ui.hidden
			state.ui.gui.Enabled = not state.ui.hidden
		end
		return
	end
	if code == Enum.KeyCode.End then
		unload()
		return
	end
	local action = KEY_ACTIONS[code]
	if action then
		local ok, err = pcall(action)
		if not ok then state.lastError = tostring(err) end
	end
end))

local refreshAcc, espAcc, speedAcc = 0, 0, 0
track(RunService.RenderStepped:Connect(function(dt)
	if not state.alive then return end
	dt = tonumber(dt) or 0.016
	refreshAcc = refreshAcc + dt
	espAcc = espAcc + dt
	speedAcc = speedAcc + dt
	if espAcc >= 0.1 then
		espAcc = 0
		pcall(updateEsp)
	end
	if speedAcc >= 0.5 then
		speedAcc = 0
		if CFG.speed or state.savedSpeed then pcall(applySpeed) end
	end
	if refreshAcc >= CFG.uiRefresh then
		refreshAcc = 0
		refreshUi(false)
	end
end))

buildGui()
if CFG.equipRod then pcall(equipRod) end
applySpeed()
refreshUi(true)

-- next cast retune hooks
local api = {}
api.CFG = CFG
api.PATTERNS = PATTERNS
api.state = state
api.setArmed = setArmed
api.setOption = setOption
api.probe = probe
api.findBobber = findBobber
api.unload = unload
env.__fischBench = api

log(string.format("v%s loaded - place %s universe %s", VERSION, tostring(game.PlaceId), tostring(game.GameId)))
log("F auto fish | G shake | H equip rod | J bobber ESP | K speed | RightShift menu | End unload")
