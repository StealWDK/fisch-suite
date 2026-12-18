-- fisch bench kit v3.1 beta -- dashboard + quest/progression coordinator
-- Roblox Fisch: place 16732694052, universe 5750914919
-- Cast, shake and reel go through simulated input only. Shake taps Return
-- plus local Activated handlers; it never moves the cursor or clicks the
-- hopping shake button (that moved the camera and could hit Leave).
-- Sell buttons invoke the merchant's own sell remotes directly.
--
-- Menu: RightShift (toggle) | drag the header to move it
--       F auto fish | G auto shake | H equip rod | J bobber ESP | K speed
--       L sell all | P sell held | F10 probe dump | End or Terminate unloads
--
-- Defaults: everything OFF at boot except Equip rod and Auto shake.

local VERSION = "3.1.1 beta"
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

local ReplicatedStorage = game:GetService("ReplicatedStorage")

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
-- config
-- ======================================================================
local CFG = {
	autoFish = false,
	autoShake = true,
	equipRod = true,
	bobberEsp = false,
	speed = false,

	walkSpeed = 36,
	jumpPower = 55,

	-- cast
	castReleasePct = 99,
	castBarWait = 0.5,
	castMaxHold = 2.2,
	castFallbackMin = 0.7,
	castFallbackMax = 0.95,
	castSettle = 0.12,

	-- waiting / shake
	biteTimeout = 35,
	shakeInterval = 0.03,

	-- reel minigame
	reelStartDelay = 0.10,
	minigameTimeout = 45,
	poll = 0.02,
	completePct = 99.7,
	postCatchDelay = 0.35,
	postCastDelayMin = 0.25,
	postCastDelayMax = 0.55,

	-- ui / esp
	uiRefresh = 0.3,
	espEvery = 0.6,
	maxScan = 600,
}

local PATTERNS = {
	bobber = { "bobber", "float", "fishingbobber", "bait" },
	rod = { "rod", "fishing", "aria", "bellona", "waraxe", "lullaby", "requiem", "splitbranch", "twig" },
}

local state = {
	alive = true,
	armed = false,
	stage = "idle",
	casts = 0,
	reels = 0,
	catches = 0,
	fails = 0,
	shakes = 0,
	keyShakes = 0,
	mouseShakes = 0,
	signalShakes = 0,
	shakeTick = 0,
	sells = 0,
	lastSell = 0,
	startedAt = os.clock(),
	mouseDown = false,
	mx = 0,
	my = 0,
	lastError = "",
	workerRun = 0,
	errorStreak = 0,
	savedSpeed = nil,
	bobber = nil,
	bobberAt = 0,
	espOwner = nil,
	espHighlight = nil,
	espBillboard = nil,
	espLabel = nil,
	gui = nil,
	ui = nil,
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

local function safeCall(fn, ...)
	local ok, a, b, c = pcall(fn, ...)
	if ok then return a, b, c end
	return nil
end

-- ======================================================================
-- character / gui helpers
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
	return localPlayer:FindFirstChildOfClass("PlayerGui") or localPlayer:FindFirstChild("PlayerGui")
end

local function viewportCentre()
	local cam = Workspace.CurrentCamera
	local vs = cam and cam.ViewportSize
	if vs and vs.X and vs.Y then
		return math.floor(vs.X * 0.5), math.floor(vs.Y * 0.5)
	end
	return 512, 384
end

-- ancestor-aware visibility: Visible ~= false and Enabled ~= false up the tree
local function isShown(inst)
	if inst == nil or inst.Parent == nil then return false end
	local node = inst
	while node and node ~= game do
		local okV, vis = pcall(function() return node.Visible end)
		if okV and vis == false then return false end
		local okE, en = pcall(function() return node.Enabled end)
		if okE and en == false then return false end
		node = node.Parent
	end
	return true
end

-- ======================================================================
-- input layer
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
	state.mouseDown, state.mx, state.my = true, x, y
	return true
end

local function mouseClick(x, y, hold)
	if not x or not y then x, y = viewportCentre() end
	if not mousePress(x, y) then return false end
	task.wait(hold or 0.04)
	mouseRelease()
	return true
end

-- ======================================================================
-- cast: hold mouse, watch the power bar under HumanoidRootPart.power.bar
-- ======================================================================
local function findPowerBar()
	local hrp = rootPart()
	if not hrp then return nil end
	local power = hrp:FindFirstChild("power")
	if not power then return nil end
	local bar = power:FindFirstChild("bar", true)
	if not bar then return nil end
	return bar
end

local function powerPercent(bar)
	if not bar or not bar.Parent then return nil end
	local ok, v = pcall(function() return bar.Size.Y.Scale end)
	if ok and type(v) == "number" then
		return clamp(v * 100, 0, 100)
	end
	return nil
end

local function castAndRelease()
	local cx, cy = viewportCentre()
	if not mousePress(cx, cy) then return false end
	local started = os.clock()
	local bar = findPowerBar()
	local barWaitUntil = started + CFG.castBarWait
	local sawPct = false
	local lastPct = nil
	local lastChange = started

	while state.alive and state.armed do
		local now = os.clock()
		if now - started >= CFG.castMaxHold then break end
		if not bar and now <= barWaitUntil then bar = findPowerBar() end
		if bar then
			local pct = powerPercent(bar)
			if pct then
				sawPct = true
				if lastPct == nil or math.abs(pct - lastPct) >= 0.4 then lastChange = now end
				lastPct = pct
				if pct >= CFG.castReleasePct then break end
				if now - lastChange > 1.1 then break end
			elseif now - started > CFG.castFallbackMin then
				break
			end
		elseif now > barWaitUntil then
			break
		end
		task.wait(0.015)
	end

	if not sawPct then
		local want = randRange(CFG.castFallbackMin, CFG.castFallbackMax)
		local elapsed = os.clock() - started
		if elapsed < want then task.wait(want - elapsed) end
	end
	mouseRelease()
	return true
end

-- ======================================================================
-- shake: PlayerGui.shakeui.safezone.<GuiButton> (name varies per rod skin)
-- LureShakeController clones a custom ImageButton into safezone, binds
-- ContextActionService Return, and moves the button after every accepted shake.
-- ======================================================================
local function isGuiButton(inst)
	if not inst then return false end
	return inst:IsA("ImageButton") or inst:IsA("TextButton")
end

local function findShakeGui()
	local pg = playerGui()
	if not pg then return nil end
	local gui = pg:FindFirstChild("shakeui") or pg:FindFirstChild("ShakeUI")
	if not gui then
		local kids = pg:GetChildren()
		for i = 1, #kids do
			local k = kids[i]
			if k.Name:lower():find("shake", 1, true) and isShown(k) then
				gui = k
				break
			end
		end
	end
	if gui and isShown(gui) then return gui end
	return nil
end

local function findShakeButton(gui)
	gui = gui or findShakeGui()
	if not gui then return nil end
	local safe = gui:FindFirstChild("safezone") or gui
	local named = safe:FindFirstChild("button") or safe:FindFirstChild("Button")
	if isGuiButton(named) and isShown(named) then return named end
	local kids = safe:GetChildren()
	local nested = nil
	for i = 1, #kids do
		local k = kids[i]
		if isGuiButton(k) and isShown(k) then return k end
		if not nested and k:IsA("GuiObject") then
			local sub = k:GetChildren()
			for j = 1, #sub do
				if isGuiButton(sub[j]) and isShown(sub[j]) then nested = sub[j] break end
			end
		end
	end
	if nested then return nested end
	local deep = gui:FindFirstChild("button", true)
	if isGuiButton(deep) and isShown(deep) then return deep end
	return nil
end

local function buttonCenter(btn)
	if not btn then return nil end
	local okP, p = pcall(function() return btn.AbsolutePosition end)
	local okS, s = pcall(function() return btn.AbsoluteSize end)
	if okP and okS and p and s and s.X > 0 and s.Y > 0 then
		return p.X + s.X * 0.5, p.Y + s.Y * 0.5
	end
	return nil
end

-- Return is globally bound to the shake action while shakeui is visible.
-- Do not touch GuiService.SelectedObject: the controller clears it on purpose.
local function tapReturn()
	local sent = false
	if VirtualInput then
		local ok = pcall(function() VirtualInput:SendKeyEvent(true, Enum.KeyCode.Return, false, game) end)
		if ok then
			sent = true
			pcall(function() VirtualInput:SendKeyEvent(false, Enum.KeyCode.Return, false, game) end)
		end
	end
	if type(keypress) == "function" then
		local ok = pcall(keypress, 0x0D)
		if ok then
			sent = true
			if type(keyrelease) == "function" then pcall(keyrelease, 0x0D) end
		end
	end
	return sent
end

local function fireActivated(btn)
	if not btn then return false end
	local fired = false
	if type(firesignal) == "function" then
		if pcall(firesignal, btn.Activated) then fired = true end
	end
	if not fired and type(getconnections) == "function" then
		local ok, conns = pcall(getconnections, btn.Activated)
		if ok and type(conns) == "table" then
			for i = 1, #conns do
				local c = conns[i]
				local fn = type(c) == "table" and c.Function or nil
				if type(fn) == "function" then
					local called = pcall(fn)
					if not called then called = pcall(function() c:Fire() end) end
					if called then fired = true end
				end
			end
		end
	end
	return fired
end

-- Shake uses keyboard + local signal only. No cursor movement and no synthetic
-- clicks: the shake button hops to random screen spots (sometimes over the
-- Roblox topbar), and clicking those coordinates both drags the camera and can
-- land on Leave/disconnect. Return is what LureShakeController actually binds.
local function shakeOnce()
	local gui = findShakeGui()
	if not gui then return false end
	local btn = findShakeButton(gui)
	state.shakeTick = state.shakeTick + 1
	local tick = state.shakeTick
	local did = false

	-- Primary: plain Return tap, every tick.
	if tapReturn() then
		state.keyShakes = state.keyShakes + 1
		did = true
	end

	-- Backup: invoke the local Activated handlers directly when the executor
	-- exposes firesignal/getconnections.
	if tick % 3 == 0 and fireActivated(btn) then
		state.signalShakes = state.signalShakes + 1
		did = true
	end
	if did then state.shakes = state.shakes + 1 end
	return did
end

-- ======================================================================
-- reel: PlayerGui.reel.bar { fish, playerbar, progress.bar }
-- ======================================================================
local function getReelGui()
	local pg = playerGui()
	if not pg then return nil end
	local reel = pg:FindFirstChild("reel") or pg:FindFirstChild("Reel")
	if reel and isShown(reel) then return reel end
	return nil
end

local function getReelParts(reel)
	if not reel then return nil end
	local bar = reel:FindFirstChild("bar") or reel:FindFirstChild("Bar")
	if not bar or not isShown(bar) then return nil end
	local fish = bar:FindFirstChild("fish")
	local pbar = bar:FindFirstChild("playerbar")
	if not (fish and pbar) then return nil end
	if not isShown(fish) or not isShown(pbar) then return nil end
	local progress = bar:FindFirstChild("progress")
	local progbar = progress and progress:FindFirstChild("bar")
	return { reel = reel, bar = bar, fish = fish, playerbar = pbar, progressBar = progbar }
end

local function progressPercent(ctx)
	local pb = ctx and ctx.progressBar
	if not pb then return nil end
	local ok, v = pcall(function() return pb.Size.X.Scale end)
	if ok and type(v) == "number" then
		return clamp(v * 100, 0, 100)
	end
	return nil
end

local function waitForReel(timeout)
	local deadline = os.clock() + timeout
	local nextShake = 0
	while state.alive and state.armed and os.clock() < deadline do
		local reel = getReelGui()
		if reel and getReelParts(reel) then return reel end
		local now = os.clock()
		if CFG.autoShake and now >= nextShake then
			if shakeOnce() then
				nextShake = now + CFG.shakeInterval
			else
				nextShake = now + 0.05
			end
		end
		task.wait(0.025)
	end
	return nil
end

-- one controller instance per minigame attempt
local function newController()
	return {
		smoothFishX = 0, smoothBarCenter = 0,
		prevFishX = 0, prevBarCenter = 0,
		fishVelEma = 0, barVelEma = 0, errorIntegral = 0,
		smoothControl = 0, hasLastFrame = false, lastTime = 0,
		centerPulseReleaseUntil = 0, lastDirectFish = nil,
	}
end

local function trackMetrics(ctx)
	local bar, fish, pbar = ctx.bar, ctx.fish, ctx.playerbar
	local bp, bs = bar.AbsolutePosition, bar.AbsoluteSize
	if not (bp and bs and bs.X > 1) then return nil end
	local fp, fs = fish.AbsolutePosition, fish.AbsoluteSize
	local pp, ps = pbar.AbsolutePosition, pbar.AbsoluteSize
	if not (fp and fs and pp and ps and ps.X > 0) then return nil end
	-- AbsolutePosition is the top-left of the rendered frame; playerbar is
	-- centered via its width, matching the live-game metric normalized 0..1.
	local fishCenter = (fp.X + fs.X * 0.5 - bp.X) / bs.X
	local barPos = (pp.X + ps.X * 0.5 - bp.X) / bs.X
	local barWidth = ps.X / bs.X
	return fishCenter, barPos, math.max(0.001, barWidth)
end

-- Proportional-derivative prediction around fishCenter vs playerbar position.
-- Same tuned shape as the modern public solver: lead the fish, damp bar
-- velocity, hold when fish sits right of the bar, release when left.
local function updateController(c, ctx, now, cx, cy)
	local fishCenter, barPos, barWidth01 = trackMetrics(ctx)
	if not fishCenter then mouseRelease(); return end
	local fishX, bar, barWidth = fishCenter * 1000, barPos * 1000, math.max(1.0, barWidth01 * 1000)

	-- A rod effect can teleport the fish. Drop stale velocity/smoothing so the
	-- controller does not keep chasing where the fish used to be.
	local jumpThreshold = math.max(0.12, barWidth01 * 1.50)
	local jumped = c.lastDirectFish ~= nil and math.abs(fishCenter - c.lastDirectFish) >= jumpThreshold
	c.lastDirectFish = fishCenter
	if jumped then
		c.hasLastFrame = false
		c.fishVelEma, c.barVelEma = 0, 0
		c.smoothControl, c.errorIntegral = 0, 0
		c.centerPulseReleaseUntil = 0
	end

	local dt = c.hasLastFrame and math.max(0.001, now - c.lastTime) or 0.016
	if not c.hasLastFrame then
		c.smoothFishX, c.smoothBarCenter = fishX, bar
		c.prevFishX, c.prevBarCenter = fishX, bar
		c.lastTime, c.hasLastFrame = now, true
	else
		local alpha = 0.9
		c.smoothFishX = alpha * fishX + (1 - alpha) * c.smoothFishX
		c.smoothBarCenter = alpha * bar + (1 - alpha) * c.smoothBarCenter
	end

	local fishVel = (c.smoothFishX - c.prevFishX) / dt
	local barVel = (c.smoothBarCenter - c.prevBarCenter) / dt
	c.fishVelEma = 0.82 * fishVel + 0.18 * c.fishVelEma
	c.barVelEma = 0.78 * barVel + 0.22 * c.barVelEma
	c.prevFishX, c.prevBarCenter, c.lastTime = c.smoothFishX, c.smoothBarCenter, now

	local baseError = c.smoothFishX - c.smoothBarCenter
	local fishLeadMax = math.max(2.0, barWidth * 0.18)
	local barLeadMax = math.max(2.0, barWidth * 0.12)
	local fishLead = clamp(c.fishVelEma * 0.165, -fishLeadMax, fishLeadMax)
	local barLead = clamp(c.barVelEma * 0.028, -barLeadMax, barLeadMax)
	local predicted = c.smoothFishX + 0.5 * fishLead - (c.smoothBarCenter + 0.35 * barLead)
	local err = 0.65 * baseError + 0.35 * predicted

	if c.fishVelEma > 0 and err > -barWidth * 0.1 then
		err = err + clamp(c.fishVelEma * 0.085, 0, math.max(2.0, barWidth * 0.22))
	end
	err = err + clamp(barWidth * 0.035, 1.5, 5.0)
	c.errorIntegral = clamp(c.errorIntegral + err * dt, -130, 130)

	local sideMargin = barWidth * 0.6
	local clampV = 34.0
	local raw
	if c.smoothFishX < sideMargin then
		raw = -clampV
	elseif c.smoothFishX > 1000 - sideMargin then
		raw = clampV
	else
		raw = 1.25 * err + 0.06 * c.errorIntegral + 1.85 * (c.fishVelEma - c.barVelEma)
		raw = clamp(raw, -clampV, clampV)
	end
	c.smoothControl = 0.94 * raw + 0.06 * c.smoothControl

	local control = c.smoothControl
	local centerZone = math.max(2.0, barWidth * 0.05)
	local hold
	if math.abs(err) <= centerZone then
		if now < c.centerPulseReleaseUntil then
			hold = false
		elseif control > 7.0 then
			hold = (now % 0.032) < 0.012
			if hold then c.centerPulseReleaseUntil = now + 0.012 end
		elseif control < -7.0 then
			hold = false
		elseif control > 0 then
			hold = (now % 0.032) < 0.008
		else
			hold = false
		end
	else
		hold = control > 7.0
	end

	if hold then
		if not state.mouseDown then mousePress(cx, cy) end
	else
		mouseRelease()
	end
end

local function playMinigame(reel)
	local ctx = nil
	local waitUntil = os.clock() + 0.8
	repeat
		ctx = getReelParts(reel)
		if not ctx then task.wait(0.03) end
	until ctx or os.clock() > waitUntil or not state.alive or not state.armed
	if not ctx then return false, false end

	local cx, cy = viewportCentre()
	task.wait(CFG.reelStartDelay)
	mouseRelease()
	local ctrl = newController()
	local started = os.clock()
	local lastPct = 0
	local complete = false

	while state.alive and state.armed and os.clock() - started < CFG.minigameTimeout do
		local liveReel = getReelGui()
		if not liveReel then break end
		ctx = getReelParts(liveReel)
		if ctx then
			local pct = progressPercent(ctx)
			if pct then
				lastPct = pct
				if pct >= CFG.completePct then complete = true; break end
			end
			updateController(ctrl, ctx, os.clock(), cx, cy)
		else
			mouseRelease()
		end
		task.wait(CFG.poll)
	end
	mouseRelease()
	return true, complete or lastPct >= 90
end

-- ======================================================================
-- rod, speed, ESP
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

local function partOf(inst)
	if not inst then return nil end
	if inst:IsA("BasePart") then return inst end
	local ok, part = pcall(function() return inst:FindFirstChildWhichIsA("BasePart", true) end)
	if ok and part then return part end
	return nil
end

-- The bobber hangs off the equipped rod tool. Check the tool first so ESP
-- never needs to walk the whole Workspace while a rod is out.
local function findInCharacter(c)
	if not c then return nil end
	local kids = c:GetChildren()
	for i = 1, #kids do
		local k = kids[i]
		if k:IsA("Tool") then
			local b = k:FindFirstChild("bobber") or k:FindFirstChild("Bobber")
			if not b then
				local tk = k:GetChildren()
				for j = 1, #tk do
					if matchesAny(tk[j].Name, PATTERNS.bobber) then b = tk[j] break end
				end
			end
			local part = partOf(b)
			if part then return part end
		end
	end
	local desc = c:GetDescendants()
	for i = 1, #desc do
		local d = desc[i]
		if matchesAny(d.Name, PATTERNS.bobber) then
			local part = partOf(d)
			if part then return part end
		end
	end
	return nil
end

local function findBobber()
	local origin = rootPart()
	if not origin then return nil end
	local found = findInCharacter(character())
	if found then return found end
	local objects = Workspace:FindFirstChild("Objects")
	if not objects then return nil end
	local best, bestDist = nil, 300
	local visited = 0
	local queue = { objects }
	local head = 1
	while head <= #queue and visited < CFG.maxScan do
		local node = queue[head]
		head = head + 1
		local children = node:GetChildren()
		for i = 1, #children do
			local child = children[i]
			visited = visited + 1
			if visited > CFG.maxScan then break end
			if child.ClassName == "Model" or child.ClassName == "Folder" then
				if #queue < 512 then queue[#queue + 1] = child end
			elseif matchesAny(child.Name, PATTERNS.bobber) then
				local part = partOf(child)
				if part then
					local dist = (part.Position - origin.Position).Magnitude
					if dist < bestDist then best, bestDist = part, dist end
				end
			end
		end
	end
	return best
end

local function currentBobber()
	if state.bobber and state.bobber.Parent then return state.bobber end
	if os.clock() < state.bobberAt then return state.bobber end
	state.bobberAt = os.clock() + 1.5
	state.bobber = findBobber()
	return state.bobber
end

local function clearEsp()
	if state.espHighlight then pcall(function() state.espHighlight:Destroy() end) end
	if state.espBillboard then pcall(function() state.espBillboard:Destroy() end) end
	if state.espLabel then pcall(function() state.espLabel:Destroy() end) end
	state.espHighlight, state.espBillboard, state.espLabel, state.espOwner = nil, nil, nil, nil
end

local function updateEsp()
	if not CFG.bobberEsp then return end
	local bobber = currentBobber()
	if not bobber then
		if state.espHighlight or state.espBillboard or state.espLabel then clearEsp() end
		return
	end
	if state.espOwner ~= bobber then
		clearEsp()
		state.espOwner = bobber
		local ok = pcall(function()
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
			state.espBillboard = billboard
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
		if not ok then clearEsp() end
	end
	if state.espLabel and state.espLabel.Parent then
		local origin = rootPart()
		if origin then
			local text = string.format("bobber %.0f", (bobber.Position - origin.Position).Magnitude)
			if state.espLabel.Text ~= text then state.espLabel.Text = text end
		end
	end
end

-- ======================================================================
-- sell: hit the merchant remotes from anywhere, no travel needed
--   all  -> merchant.sellall / events.SellAll / events.selleverything
--   held -> merchant.sell    / events.Sell
-- ======================================================================
local function unlua(args)
	local u = table.unpack or unpack
	return u(args or {})
end

local function sellInvoke(remote)
	if not remote then return false, "nil" end
	local ok, err = pcall(function()
		if remote:IsA("RemoteFunction") then
			return remote:InvokeServer(unlua())
		elseif remote:IsA("RemoteEvent") then
			remote:FireServer(unlua())
		elseif type(remote.InvokeServer) == "function" then
			return remote:InvokeServer()
		else
			return false
		end
	end)
	if ok and err == false then return false, "request declined" end
	return ok, err
end

local function merchantFolder()
	local world = Workspace:FindFirstChild("world")
	if not world then return nil end
	return world:FindFirstChild("npcs")
end

local function sellTargets(kind)
	local list, seen = {}, {}
	local function add(inst)
		if inst and not seen[inst] then
			seen[inst] = true
			list[#list + 1] = inst
		end
	end
	local npcs = merchantFolder()
	if npcs then
		local kids = npcs:GetChildren()
		for i = 1, #kids do
			local m = kids[i]:FindFirstChild("merchant")
			if m then
				local direct = m:FindFirstChild(kind == "held" and "sell" or "sellall")
				add(direct)
				if not direct then
					local sub = m:GetChildren()
					for j = 1, #sub do
						local n = sub[j].Name:lower()
						if n:find("sell", 1, true) then
							if kind == "held" and not n:find("all", 1, true) then add(sub[j]) end
							if kind ~= "held" and n:find("all", 1, true) then add(sub[j]) end
						end
					end
				end
			end
		end
	end
	local events = ReplicatedStorage:FindFirstChild("events")
	if events then
		local names = kind == "held"
			and { "Sell", "sell", "SellHand", "sellhand" }
			or { "SellAll", "sellall", "selleverything", "SellEverything" }
		for i = 1, #names do add(events:FindFirstChild(names[i])) end
	end
	return list
end

local function sendSale(kind)
	local targets = sellTargets(kind)
	if #targets == 0 then
		state.lastError = "Selling is unavailable."
		notify("Selling is unavailable.")
		return false
	end
	local sent, lastErr = 0, nil
	for i = 1, #targets do
		local ok, err = sellInvoke(targets[i])
		if not state.alive then return false end
		if ok then sent = sent + 1 else lastErr = err end
	end
	if sent == 0 then
		state.lastError = "sell rejected: " .. tostring(lastErr)
		notify("sell: rejected")
		return false
	end
	state.lastError = lastErr and ("Some requests failed: " .. tostring(lastErr)) or ""
	state.sells = state.sells + 1
	state.lastSell = os.clock()
	notify("Sell " .. kind .. " requested. Sale unconfirmed.")
	return true
end

-- Count batches with a dispatched request, never inventory changes.
local pendingSales, saleStatus, saleSequence = 0, "", 0
local function doSell(kind)
	if not state.alive then return false end
	pendingSales = pendingSales + 1
	saleSequence = saleSequence + 1
	local id = saleSequence
	local ok, result = pcall(sendSale, kind)
	pendingSales = pendingSales - 1
	if not state.alive then return false end
	if not ok then state.lastError = tostring(result) end
	if id == saleSequence then
		local outcome = ok and result and "sent, unconfirmed"
			or (state.lastError == "Selling is unavailable." and "unavailable" or "failed")
		saleStatus = "Sell " .. kind .. " " .. outcome
	end
	return ok and result or false
end

local function sellAll() return doSell("all") end
local function sellHeld() return doSell("held") end

-- ======================================================================
-- one full cast -> shake -> reel cycle
-- ======================================================================


local function runCycle()
	if CFG.equipRod then equipRod() end
	local h = humanoid()
	if not h or h.Health <= 0 then
		state.lastError = "no living character"
		return false
	end

	state.stage = "casting"
	if not castAndRelease() then
		state.fails = state.fails + 1
		state.lastError = "no mouse injection"
		return false
	end
	state.casts = state.casts + 1
	task.wait(CFG.castSettle)

	state.stage = "waiting"
	local reel = waitForReel(CFG.biteTimeout)
	if not reel then
		state.fails = state.fails + 1
		state.lastError = "no reel after cast (F10 probe)"
		mouseRelease()
		return false
	end

	state.stage = "minigame"
	local reached, caught = playMinigame(reel)
	state.reels = state.reels + 1
	if caught then
		state.catches = state.catches + 1
		state.lastError = ""
	elseif reached then
		state.fails = state.fails + 1
		state.lastError = "minigame lost"
	else
		state.fails = state.fails + 1
		state.lastError = "reel gui missing parts"
	end
	if caught then
		local untilClose = os.clock() + 1.2
		while getReelGui() and os.clock() < untilClose and state.alive and state.armed do
			task.wait(0.05)
		end
		task.wait(CFG.postCatchDelay)
	end
	state.stage = "idle"
	mouseRelease()
	return true
end

-- ======================================================================
-- UI (draggable header, low-churn refresh)
-- ======================================================================
local rgb = Color3.fromRGB
local C = {
	bg = rgb(22,25,30), card = rgb(32,36,43), line = rgb(50,56,65),
	button = rgb(43,49,58), badge = rgb(58,65,76), off = rgb(78,86,99),
	text = rgb(242,245,248), muted = rgb(178,188,201), accent = rgb(103,218,193),
	danger = rgb(255,143,146), dangerBg = rgb(60,36,42),
}
local WIDTH, HEADER, GAP, ROW = 412, 54, 14, 48
local ROWS = {
	{"autoFish", "Auto Fish", "F", "Run the fishing cycle"},
	{"autoShake", "Auto Shake", "G", "Respond to shake prompts"},
	{"equipRod", "Equip Rod", "H", "Equip before casting"},
	{"bobberEsp", "Bobber ESP", "J", "Highlight the bobber"},
	{"speed", "Speed Boost", "K", "Boost movement and jump"},
}
local refreshUi, setArmed, setOption, unload, probe, dragInput
-- A single coordinator owns navigation, quest work and purchase requests.
-- Public integration references and limits are documented in fisch_automation_notes.md.
local function createDirector(ctx)
    local D = {status = "Scan to load game data", questStatus = "Not scanned", shopStatus = "No purchase pending",
        target = nil, targetFish = nil, quests = {}, catalogue = {}, reserve = 500,
        modes = {autoQuest=false, autoBest=false, autoSail=false, autoBuy=false},
        pending = nil, keys = {}, lastScan = -100, lastBuy = -100, halted = false, generation = 0,
        diagnostics = {}}
    local RS, player, world = ctx.storage, ctx.player, ctx.workspace
    local fishData, rodData, itemData = {}, {}, {}
    local loaded, scanBusy = false, false
    local purchaseLocks = {}
    local pilot, ownedRods, stats = nil, nil, nil
    local function normal(value)
        return string.lower(tostring(value or "")):gsub("[^%w]", "")
    end
    local function number(value)
        if type(value) == "number" then
            if value == value and value >= 0 and value < math.huge then return value end
            return nil
        end
        if type(value) ~= "string" then return nil end
        local compact = value:gsub(",", ""):gsub("%s", "")
        local n, suffix = compact:match("^([%d%.]+)([kKmMbB]?)$")
        n = tonumber(n)
        if not n then return nil end
        local multiplier = ({k=1000,m=1000000,b=1000000000})[string.lower(suffix)] or 1
        return number(n * multiplier)
    end
    local function field(data, names)
        if type(data) ~= "table" then return nil end
        for _, name in ipairs(names) do if data[name] ~= nil then return data[name] end end
        return nil
    end
    local function at(root, ...)
        for _, name in ipairs({...}) do
            root = root and root:FindFirstChild(name)
        end
        return root
    end
    local function value(root, name)
        local node = root and root:FindFirstChild(name)
        if node and node:IsA("ValueBase") then return node.Value end
    end
    local function walk(root, limit, callback)
        if not root then return end
        local queue, index, count = {root}, 1, 0
        while index <= #queue and count < limit and ctx.alive() and not D.halted do
            local node = queue[index]
            index, count = index + 1, count + 1
            callback(node)
            if #queue < limit then
                for _, child in ipairs(node:GetChildren()) do
                    if #queue >= limit then break end
                    queue[#queue + 1] = child
                end
            end
            if count % 100 == 0 then task.wait() end
        end
    end
    local function playerData()
        local old = at(RS, "playerstats", player.Name)
        local modern = at(world, "PlayerStats", player.Name, "T", player.Name)
        local data = modern or old
        stats = data and data:FindFirstChild("Stats")
        ownedRods = data and data:FindFirstChild("Rods")
        return data
    end
    local function balance()
        playerData()
        local coins = number(value(stats, "coins"))
        if coins then return coins end
        return number(value(player:FindFirstChild("leaderstats"), "C$"))
    end
    local function owned(name)
        return ownedRods and ownedRods:FindFirstChild(name) ~= nil
    end
    local function rodScore(data)
        local luck = number(field(data, {"Luck", "luck"}))
        local speed = tonumber(field(data, {"LureSpeed", "Lure", "lureSpeed"}))
        local control = tonumber(field(data, {"Control", "control"}))
        local resilience = number(field(data, {"Resilience", "resilience"}))
        if not luck or not speed or not control or not resilience then return nil end
        -- This is a transparent stat heuristic, not measured C$/hour.
        return luck * 0.35 + speed * 0.4 + control * 100 + resilience * 0.25
    end
    local function chooseRod(catalogue, ownedSet, cash, reserve, level)
        if not number(cash) or not number(reserve) or not number(level) then return nil end
        local current, best = -math.huge, nil
        for _, item in ipairs(catalogue) do
            if item.kind == "Rod" and ownedSet[item.name] and item.score then current = math.max(current, item.score) end
        end
        -- Unknown owned gear must not be replaced on an invented comparison.
        if current == -math.huge then return nil end
        for _, item in ipairs(catalogue) do
            if item.kind == "Rod" and not ownedSet[item.name] and item.score and item.score > current
                and item.price > 0 and item.price <= cash-reserve and item.level <= level and not item.locked
                and (not best or item.score > best.score or (item.score == best.score and item.price < best.price)) then best = item end
        end
        return best
    end
    local function library(name)
        local candidates={
            {root=at(RS,"shared","modules","library"),path="shared.modules.library."..name},
            {root=at(RS,"modules","library"),path="modules.library."..name},
        }
        local errors={}
        for _,candidate in ipairs(candidates) do
            local module=candidate.root and candidate.root:FindFirstChild(name)
            if module and module:IsA("ModuleScript") then
                local ok,result=pcall(require,module)
                if ok and type(result)=="table" then
                    local nested=result[({fish="Fish",rods="Rods",items="Items"})[name]]
                    local data=type(nested)=="table" and nested or result
                    if next(data)~=nil then
                        D.diagnostics[name]=candidate.path.." loaded"
                        return data
                    end
                    errors[#errors+1]=candidate.path.." returned an empty table"
                else
                    errors[#errors+1]=candidate.path..": "..(ok and "returned "..type(result) or tostring(result):sub(1,180))
                end
            else errors[#errors+1]=candidate.path.." missing" end
        end
        D.diagnostics[name]=table.concat(errors,"; ")
        return {}
    end
    local function refreshCatalogue()
        local rows = {}
        for name, data in pairs(rodData) do
            if #rows >= 500 then break end
            if type(name) == "string" and type(data) == "table" then
                local price = number(data.Price)
                if price and not data.DEV and not data.Unpurchasable then
                    rows[#rows+1] = {name=name, kind="Rod", price=price, score=rodScore(data),
                        level=number(data.Level) or number(data.LevelRequirement) or 0,
                        locked=data.Quest ~= nil or data.Requirements ~= nil or data.Event ~= nil}
                end
            end
        end
        local items = itemData.Items or itemData
        for name, data in pairs(items) do
            if #rows >= 700 then break end
            if type(name) == "string" and type(data) == "table" and number(data.Price)
                and not data.DEV and not data.Unpurchasable then
                rows[#rows+1] = {name=name, kind="item", price=number(data.Price), level=0}
            end
        end
        table.sort(rows, function(a,b) if a.kind ~= b.kind then return a.kind < b.kind end return a.name < b.name end)
        D.catalogue = rows
    end
    local function key(name, down)
        if D.keys[name] == down then return end
        if down then
            if not ctx.input then error("Boat input is unavailable") end
            ctx.input:SendKeyEvent(true, Enum.KeyCode[name], false, game)
            D.keys[name] = true
        else
            D.keys[name] = nil
            if ctx.input then pcall(function() ctx.input:SendKeyEvent(false, Enum.KeyCode[name], false, game) end) end
        end
    end
    function D.release()
        for _, name in ipairs({"W","A","S","D"}) do key(name, false) end
        local h = ctx.humanoid()
        if h and ctx.root() and pilot and pilot.boarding then pcall(function() h:MoveTo(ctx.root().Position) end) end
        pilot = nil
    end
    function D.stop()
        D.generation = D.generation + 1
        for name in pairs(D.modes) do D.modes[name] = false end
        D.release()
        ctx.fish(false)
        D.status = "Stopped"
    end
    function D.destroy()
        D.stop()
        D.halted = true
    end
    local function request(item)
        if D.halted or not ctx.alive() or D.pending then return false end
        local cash = balance()
        if not cash or not item or not number(item.price) or item.price <= 0 then
            D.shopStatus = "Live price or balance unavailable"; return false
        end
        if cash - item.price < D.reserve then D.shopStatus = "Not enough C$ after reserve"; return false end
        if item.kind == "Rod" and owned(item.name) then D.shopStatus = "Already owned"; return false end
        if item.locked then D.shopStatus = "Quest/event requirements need verification"; return false end
        if purchaseLocks[item.kind .. item.name] then D.shopStatus = "Already requested this session; check inventory"; return false end
        local level = number(value(stats,"level")) or number(value(player:FindFirstChild("leaderstats"),"Level"))
        if item.level and item.level > 0 and (not level or level < item.level) then D.shopStatus = "Level requirement not met"; return false end
        local remote = at(RS, "events", "purchase")
        if not remote or not remote:IsA("RemoteEvent") then D.shopStatus = "Purchase interface unavailable"; return false end
        local ok, err = pcall(function()
            -- Public four-argument purchase contract. Server validates availability and price.
            remote:FireServer(item.name, item.kind, nil, 1)
        end)
        purchaseLocks[item.kind .. item.name] = true
        if not ok then D.shopStatus = "Request failed: " .. tostring(err); return false end
        D.pending = {item=item, at=os.clock(), cash=cash}
        D.shopStatus = "Requested " .. item.name .. "; awaiting server"
        return true
    end
    function D.buySelected(index)
        return request(D.catalogue[index])
    end
    local function fishInInventory(name)
        local result
        local containers={}
        if player.Character then containers[#containers+1]=player.Character end
        local bag=player:FindFirstChildOfClass("Backpack")
        if bag then containers[#containers+1]=bag end
        for _, parent in ipairs(containers) do
            if parent then
                for _, child in ipairs(parent:GetChildren()) do
                    if child:IsA("Tool") and normal(child.Name) == normal(name) then result = child end
                end
            end
        end
        return result
    end
    local function readQuests()
        local found, seen = {}, {}
        local function inspect(node)
            if #found>=30 then return end
            if not (node:IsA("TextLabel") or node:IsA("TextButton")) or not ctx.shown(node) then return end
            local ancestor, isQuest = node, false
            for _=1,8 do
                if not ancestor then break end
                if ancestor == ctx.gui() then return end
                local name = normal(ancestor.Name)
                if name:find("quest",1,true) or name:find("objective",1,true) then isQuest=true end
                ancestor = ancestor.Parent
            end
            local text = tostring(node.Text or "")
            if not isQuest or #text < 3 or seen[text] then return end
            seen[text] = true
            local objective = {text=text, status="unsupported", fish=nil}
            local current, total = text:match("(%d+)%s*/%s*(%d+)")
            if current and total and tonumber(total)>0 and tonumber(current)>=tonumber(total) then objective.status="ready" end
            local cleaned = normal(text)
            for species in pairs(fishData) do
                if type(species)=="string" and #normal(species)>3 and cleaned:find(normal(species),1,true) then
                    if not objective.fish or #species > #objective.fish then objective.fish=species end
                end
            end
            if objective.fish and objective.status~="ready" then objective.status="catch" end
            if cleaned:find("usingbait",1,true) then objective.bait=true; objective.status="bait required" end
            if #found < 30 then found[#found+1]=objective end
        end
        walk(player:FindFirstChildOfClass("PlayerGui"), 2200, inspect)
        D.quests = found
        D.questStatus = #found == 0 and "No visible quest objectives" or (#found .. " quest text entries detected")
    end
    local function surfaceZones()
        local zones = {}
        walk(at(world,"zones","fishing"), 1800, function(node)
            if node:IsA("BasePart") and node.Position.Y >= 110 and node.Position.Y <= 155 then
                local n = normal(node.Name)
                if not n:find("lava",1,true) and not n:find("brine",1,true) and not n:find("pond",1,true)
                    and not n:find("cave",1,true) and not n:find("depth",1,true) and not n:find("pool",1,true) then
                    zones[#zones+1] = {name=node.Name, position=node.Position, node=node}
                end
            end
        end)
        return zones
    end
    local function maxWeight()
        local equipped = value(stats,"rod")
        local data = equipped and rodData[equipped]
        if not data then return nil end
        local maximum = field(data,{"MaxKg","MaxWeight","MaxWeightKg","Strength"})
        if maximum == math.huge or maximum == "inf" then return math.huge end
        return number(maximum)
    end
    local function habitatMatches(data, zoneName)
        local origin = field(data,{"From","Location","Locations"})
        local zone = normal(zoneName)
        local function match(name)
            local place = normal(name)
            return #place > 3 and (zone==place or zone:find(place,1,true)~=nil)
        end
        if type(origin)=="string" then return match(origin) end
        if type(origin)=="table" then for _, place in pairs(origin) do if type(place)=="string" and match(place) then return true end end end
        return false
    end
    local function selectZone(species)
        local maximum = maxWeight()
        if not maximum then D.status="Rod weight data unavailable; cannot rank fish"; return nil end
        local best, bestScore = nil, -math.huge
        for _, zone in ipairs(surfaceZones()) do
            local prices = {}
            for name, data in pairs(fishData) do
                if type(data)=="table" and (not species or name==species) and habitatMatches(data,zone.name) then
                    local weights = data.WeightPool
                    local minimum = type(weights)=="table" and number(weights[1])
                    -- Fisch WeightPool uses decagrams; displayed rod capacity is kilograms.
                    local price = number(data.Price)
                    if minimum and price and minimum/10 <= maximum and not data.UnpurchasableCatch
                        and data.Rarity~="Trash" and not data.IsCrate and not data.Event then
                        prices[#prices+1]={price=price,name=name}
                    end
                end
            end
            table.sort(prices,function(a,b) if a.price==b.price then return a.name<b.name end return a.price>b.price end)
            local score, count = 0, math.min(3,#prices)
            for i=1,count do score=score+prices[i].price end
            if count>0 then score=score/count end
            if count>0 and score>bestScore then bestScore=score;best=zone;best.fish=species or prices[1].name end
        end
        return best
    end
    local function waterPoint(zone)
        local params=RaycastParams.new()
        params.FilterType=Enum.RaycastFilterType.Exclude
        params.FilterDescendantsInstances={at(world,"zones"),player.Character}
        params.IgnoreWater=false
        local p=zone.position
        for _, offset in ipairs({{0,0},{40,0},{-40,0},{0,40},{0,-40},{80,0},{-80,0},{0,80},{0,-80}}) do
            local hit=world:Raycast(Vector3.new(p.X+offset[1],180,p.Z+offset[2]),Vector3.new(0,-100,0),params)
            if hit and hit.Material==Enum.Material.Water then return hit.Position end
        end
        return nil
    end
    function D.scan()
        if scanBusy or D.halted then return end
        scanBusy=true
        D.status="Scanning live quest and equipment data"
        task.spawn(function()
            local ok, err=pcall(function()
                playerData()
                if not loaded then
                    -- Require only known game-owned data modules, never downloaded scripts.
                    fishData=library("fish"); rodData=library("rods"); itemData=library("items")
                    loaded=next(fishData)~=nil and next(rodData)~=nil
                end
                refreshCatalogue(); readQuests()
                if not D.halted then
                    local missing={}
                    if next(fishData)==nil then missing[#missing+1]="fish" end
                    if next(rodData)==nil then missing[#missing+1]="rods" end
                    D.status=loaded and "Live catalogue loaded; modes are opt-in"
                        or "Could not load "..table.concat(missing,", ").." data · F10 for exact error"
                    for name,detail in pairs(D.diagnostics) do print("[fisch:data] "..name..": "..detail) end
                end
            end)
            if not ok then D.status="Scan failed: "..tostring(err) end
            scanBusy=false; D.lastScan=os.clock()
        end)
    end
    local function nearestOwnedSeat()
        local h, root=ctx.humanoid(),ctx.root()
        if not h or not root then return nil end
        local boats=at(world,"active","boats",player.Name)
        local best, distance=nil,120
        walk(boats,400,function(node)
            if node:IsA("VehicleSeat") and (node.Occupant==nil or node.Occupant==h) then
                local delta=(node.Position-root.Position).Magnitude
                if delta<distance then best,distance=node,delta end
            end
        end)
        return best
    end
    local function beginTrip(zone)
        if pilot or not D.modes.autoSail then return false end
        local h=ctx.humanoid()
        local seat=nearestOwnedSeat()
        if not seat then D.status="Spawn your boat nearby; no owned driver seat within 120 studs";return false end
        local point=waterPoint(zone)
        if not point then D.status="No confirmed surface water at "..zone.name;return false end
        ctx.fish(false)
        pilot={seat=seat,point=point,at=os.clock(),progressAt=os.clock(),last=seat.Position,boarding=true,zone=zone}
        if h.SeatPart~=seat then h:MoveTo(seat.Position) end
        D.status="Boarding owned boat for "..zone.name
        return true
    end
    local function pilotTick()
        local h,root=ctx.humanoid(),ctx.root()
        if not pilot then return false end
        local p=pilot
        if not D.modes.autoSail or not h or h.Health<=0 or not root or not p.seat.Parent or os.clock()-p.at>240 then
            D.release();D.modes.autoSail=false;D.status="Boat trip stopped: character, seat or timeout";return true
        end
        if h.SeatPart~=p.seat then
            if not p.boarding or os.clock()-p.at>15 then D.release();D.modes.autoSail=false;D.status="Unable to board owned boat";return true end
            if (p.seat.Position-root.Position).Magnitude<8 then p.seat:Sit(h) end
            return true
        end
        p.boarding=false
        local delta=p.point-p.seat.Position
        local flat=Vector3.new(delta.X,0,delta.Z)
        local distance=flat.Magnitude
        if distance<32 then
            D.release();D.modes.autoSail=false
            D.status="Arrived at "..p.zone.name
            local camera=world.CurrentCamera
            if camera then camera.CFrame=CFrame.lookAt(camera.CFrame.Position,p.point) end
            if D.modes.autoBest or D.modes.autoQuest then ctx.fish(true) end
            return true
        end
        if (p.seat.Position-p.last).Magnitude>8 then p.last=p.seat.Position;p.progressAt=os.clock() end
        if os.clock()-p.progressAt>12 then D.release();D.modes.autoSail=false;D.status="Boat stuck; stopped";return true end
        local direction=flat.Unit
        local right=p.seat.CFrame.RightVector
        local forward=p.seat.CFrame.LookVector
        local side=direction:Dot(right)
        local ahead=direction:Dot(forward)
        local params=RaycastParams.new()
        params.FilterType=Enum.RaycastFilterType.Exclude
        params.FilterDescendantsInstances={p.seat:FindFirstAncestorOfClass("Model"),player.Character,at(world,"zones")}
        params.IgnoreWater=true
        local obstacle=world:Raycast(p.seat.Position+Vector3.new(0,3,0),forward*60,params)
        if obstacle and obstacle.Instance and obstacle.Instance.CanCollide then
            key("W",false);key("S",false);key("A",false);key("D",false)
            D.release();D.modes.autoSail=false;D.status="Obstacle ahead; boat stopped for manual routing";return true
        end
        key("A",side < -0.12 or (ahead<0 and side<=0));key("D",side>0.12 or (ahead<0 and side>0))
        key("W",ahead>0.2);key("S",false)
        D.status=string.format("Sailing to %s · %d studs",p.zone.name,math.floor(distance))
        return true
    end
    local acceptedReplies={
        ["sureicandothat"]=true,["whatis thequestion"]=true,["whatisthequestion"]=true,
        ["prettyoften"]=true,["itwasgreat"]=true,["yeahthereitis"]=true,
    }
    local lastDialogue=-100
    local function questDialogue()
        local root=ctx.root()
        if not root or os.clock()-lastDialogue<3 then return false end
        local npcs=at(world,"world","npcs")
        local nearby=nil
        local known={angler=true,phineas=true,orc=true,agaric=true,wilson=true}
        if npcs then
            for _, npc in ipairs(npcs:GetChildren()) do
                if known[normal(npc.Name)] then
                    local part=npc:FindFirstChild("HumanoidRootPart") or npc:FindFirstChildWhichIsA("BasePart",true)
                    if part and (part.Position-root.Position).Magnitude<12 then nearby=npc;break end
                end
            end
        end
        if not nearby then return false end
        local activated=false
        walk(player:FindFirstChildOfClass("PlayerGui"),1600,function(node)
            if not D.modes.autoQuest or activated or not node:IsA("TextButton") or not ctx.shown(node) then return end
            local ancestor=node.Parent
            local dialogue=false
            for _=1,6 do
                if not ancestor then break end
                if normal(ancestor.Name):find("dialog",1,true) then dialogue=true end
                ancestor=ancestor.Parent
            end
            if not dialogue or not acceptedReplies[normal(node.Text)] then return end
            if type(firesignal)=="function" then
                firesignal(node.Activated);activated=true;lastDialogue=os.clock()
                D.questStatus="Selected documented quest reply near "..nearby.Name.."; waiting for objective"
            end
        end)
        if activated then return true end
        local prompt=nearby:FindFirstChild("dialogprompt",true)
        if prompt and prompt:IsA("ProximityPrompt") and prompt.Enabled and type(fireproximityprompt)=="function" then
            fireproximityprompt(prompt);lastDialogue=os.clock()
            D.questStatus="Opened "..nearby.Name.." dialogue"
            return true
        end
        return false
    end
    function D.toggle(name,on)
        if D.modes[name]==nil or D.halted then return end
        D.modes[name]=on==true
        if name=="autoSail" and not on then D.release() end
        if name=="autoQuest" and not on then D.questStatus="Quest mode off" end
        D.status="Mode updated"
        if not loaded and on then D.scan() end
    end
    function D.tick()
        if D.halted or not ctx.alive() then return end
        if D.pending then
            local p=D.pending
            playerData()
            if p.item.kind=="Rod" and owned(p.item.name) then D.shopStatus="Ownership confirmed: "..p.item.name;D.pending=nil
            elseif os.clock()-p.at>10 then D.shopStatus="Purchase unconfirmed; check inventory (no retry)";D.pending=nil end
        end
        if pilotTick() then return end
        if scanBusy then return end
        if (D.modes.autoQuest or D.modes.autoBest or D.modes.autoBuy) and os.clock()-D.lastScan>15 then D.scan();return end
        if not loaded then return end
        if D.modes.autoBuy and not D.pending and os.clock()-D.lastBuy>30 then
            playerData()
            local ownedSet={}
            if ownedRods then for _,r in ipairs(ownedRods:GetChildren()) do ownedSet[r.Name]=true end end
            local level=number(value(stats,"level")) or number(value(player:FindFirstChild("leaderstats"),"Level"))
            local selected=chooseRod(D.catalogue,ownedSet,balance(),D.reserve,level)
            if selected then request(selected) else D.shopStatus="No verified affordable stat upgrade" end
            D.lastBuy=os.clock()
        end
        if ctx.busy() then return end
        if D.modes.autoQuest then
            for _, quest in ipairs(D.quests) do
                if quest.status=="catch" and quest.fish then
                    if fishInInventory(quest.fish) then
                        D.questStatus="Holding "..quest.fish.."; return to quest NPC for turn-in"
                        local h=ctx.humanoid();local tool=fishInInventory(quest.fish)
                        if h and tool then ctx.fish(false);h:EquipTool(tool);questDialogue() end
                        return
                    end
                    local zone=selectZone(quest.fish)
                    if zone then
                        D.target=zone;D.targetFish=quest.fish
                        D.questStatus="Catch "..quest.fish.." at "..zone.name
                        local root=ctx.root()
                        if root and (root.Position-zone.position).Magnitude<100 then ctx.fish(true)
                        elseif D.modes.autoSail then beginTrip(zone)
                        else D.status="Enable Auto Sail to reach quest fishing zone" end
                    else D.questStatus="No reachable surface habitat mapped for "..quest.fish end
                    return
                end
            end
            if questDialogue() then return end
            if #D.quests>0 then D.questStatus="Detected quest needs an unsupported objective or NPC interaction" end
        end
        if D.modes.autoBest then
            local zone=selectZone()
            if not zone then D.status="No live surface fishing zones could be ranked";return end
            D.target=zone;D.targetFish=zone.fish
            local root=ctx.root()
            if root and (root.Position-zone.position).Magnitude<100 then
                D.status="Fishing "..zone.name.." · top-value heuristic";ctx.fish(true)
            elseif D.modes.autoSail then beginTrip(zone)
            else D.status="Best mapped zone: "..zone.name.." · enable Auto Sail" end
        end
    end
    D.balance=balance
    D.testing={number=number,normal=normal,chooseRod=chooseRod,rodScore=rodScore,habitatMatches=habitatMatches}
    return D
end

local director = createDirector({
    storage=ReplicatedStorage, player=localPlayer, workspace=Workspace, input=VirtualInput,
    alive=function() return state.alive end, root=rootPart, humanoid=humanoid, shown=isShown,
    gui=function() return state.gui end,
    busy=function() return state.stage=="casting" or state.stage=="waiting" or state.stage=="minigame" end,
    fish=function(on) if state.armed~=on then setArmed(on) end end,
})
for _, row in ipairs({
    {"autoQuest","Auto Quest","Q","Detect visible quests; supported steps"},
    {"autoBest","Best Fish","B","Rank loaded surface fishing zones"},
    {"autoSail","Auto Sail","N","Board and pilot your spawned boat"},
    {"autoBuy","Auto Rod Upgrade","U","Buy affordable live stat upgrades"},
}) do ROWS[#ROWS+1]=row; CFG[row[1]]=false end
local function minimize()
	local ui = state.ui
	if not ui then return end
	dragInput = nil
	ui.hidden = not ui.hidden
	ui.panel.Visible = not ui.hidden
	ui.restore.Visible = ui.hidden
end

local actions = {
	[Enum.KeyCode.RightShift] = minimize,
	[Enum.KeyCode.End] = function() unload() end,
	[Enum.KeyCode.F10] = function() probe() end,
	[Enum.KeyCode.L] = sellAll,
	[Enum.KeyCode.P] = sellHeld,
    [Enum.KeyCode.V] = function() director.stop() end,
}
for _, row in ipairs(ROWS) do
	local key = row[1]
	actions[Enum.KeyCode[row[3]]] = function() setOption(key, not CFG[key]) end
end

local function dispatch(action)
	if not state.alive then return end
	local ok, err = pcall(action)
	if not state.alive then return end
	if not ok then state.lastError = tostring(err) end
	refreshUi()
end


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

local function setText(label, value)
	if label.Text ~= value then label.Text = value end
end

local function refreshRows(ui)
	ui = ui or state.ui
	if not ui then return end
	for key, sw in pairs(ui.switches) do
		local on = CFG[key]
		if sw.on ~= on then
			sw.on = on
			sw.caption.Text = on and "ON" or "OFF"
			sw.caption.TextColor3 = on and C.accent or C.muted
			sw.track.BackgroundColor3 = on and C.accent or C.off
			sw.knob.BackgroundColor3 = on and C.bg or C.text
			sw.knob.Position = UDim2.fromOffset(on and 19 or 3, 3)
		end
	end
end

refreshUi = function()
	local ui = state.ui
	if not state.alive or not ui or ui.hidden then return end
    for name, on in pairs(director.modes) do CFG[name]=on end
    refreshRows(ui)
    if ui.directorStatus then
        setText(ui.directorStatus, director.status .. "\n" .. director.questStatus)
        setText(ui.shopStatus, director.shopStatus)
        ui.updateShop()
    end
	if ui.running ~= state.armed then
		ui.running = state.armed
		ui.mode.Text = state.armed and "Running" or "Paused"
		ui.mode.TextColor3 = state.armed and C.accent or C.muted
		ui.dot.BackgroundColor3 = ui.mode.TextColor3
	end
	setText(ui.stage, state.stage:gsub("^%l", string.upper))
	for key, label in pairs(ui.stats) do
		setText(label, tostring(state[key]))
	end
	setText(ui.sale, pendingSales > 0 and ("Pending (" .. pendingSales .. ")") or saleStatus)
	local err = state.lastError
	if ui.error ~= err then
		ui.error = err
		ui.message.TextColor3 = err == "" and C.muted or C.danger
		setText(ui.message, err == "" and "No errors" or ("Latest error: " .. err:gsub("%s+", " ")))
	end
end


function setArmed(on)
	if not state.alive then return end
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
					task.wait(randRange(CFG.postCastDelayMin, CFG.postCastDelayMax))
				end
			end
			if state.workerRun == run then
				state.stage = "idle"
				mouseRelease()
				refreshUi()
			end
		end)
		notify("auto fish ON")
	else
		state.workerRun = state.workerRun + 1
		state.stage = "idle"
		mouseRelease()
		notify("auto fish off")
	end
	refreshUi()
end

function setOption(key, value)
	if not state.alive then return end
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
		state.bobberAt = 0
		if value then updateEsp() else clearEsp() end
	elseif director.modes[key] ~= nil then
		director.toggle(key, value)
		CFG[key] = director.modes[key]
	elseif key == "speed" then
		CFG.speed = value
		applySpeed()
	end
	refreshRows()
	refreshUi()
end


local function buildGui()
	if state.gui then return end
	local parent = guiParent()
	if not parent then return end

	local gui = Instance.new("ScreenGui")
	gui.Name = "FischBench"
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = false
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

	local function box(parent, class, name, x, y, w, h, color, radius)
		local obj = Instance.new(class)
		obj.Name = name
		obj.Position = UDim2.fromOffset(x, y)
		obj.Size = UDim2.fromOffset(w, h)
		obj.BorderSizePixel = 0
		if color then obj.BackgroundColor3 = color else obj.BackgroundTransparency = 1 end
		if radius then
			local corner = Instance.new("UICorner")
			corner.CornerRadius = UDim.new(0, radius)
			corner.Parent = obj
		end
		obj.Parent = parent
		return obj
	end

	local function label(parent, text, x, y, w, h, size, color, bold, align)
		local obj = box(parent, "TextLabel", "Label", x, y, w, h)
		obj.Font = bold and Enum.Font.GothamBold or Enum.Font.Gotham
		obj.TextSize = size
		obj.TextColor3 = color or C.text
		obj.TextXAlignment = align or Enum.TextXAlignment.Left
		obj.TextTruncate = Enum.TextTruncate.AtEnd
		obj.Text = text
		return obj
	end

	local center, right = Enum.TextXAlignment.Center, Enum.TextXAlignment.Right
	local function button(parent, name, x, y, w, h, color, key)
		local obj = box(parent, "TextButton", name, x, y, w, h, color, 8)
		obj.Text = ""
		local action = actions[Enum.KeyCode[key]]
		track(obj.Activated:Connect(function() dispatch(action) end))
		return obj
	end

	local function badge(parent, key, x, y, w)
		local chip = box(parent, "Frame", "Shortcut", x, y, w, 21, C.badge, 5)
		label(chip, key, 0, 0, w, 21, 11, C.text, true, center)
	end

	local root = box(gui, "Frame", "Viewport", 0, 0, 0, 0)
	root.Size = UDim2.fromScale(1, 1)
	local panel = box(root, "Frame", "Dashboard", 0, 0, WIDTH, HEADER, C.bg, 14)
	panel.Active = true
	local scale = Instance.new("UIScale")
	scale.Parent = panel
	local ui = {gui = gui, panel = panel, hidden = false, switches = {}, stats = {}}
	state.ui, state.gui = ui, gui

	-- The drag surface ends before the minimize button.
	local grip = box(panel, "Frame", "Drag", 0, 0, WIDTH-108, HEADER)
	grip.Active = true
	for i = 0, 5 do
		box(grip, "Frame", "Grip", 15 + i%2*5, 21 + math.floor(i/2)*5, 2, 2, C.muted)
	end
	label(grip, "FISCH BENCH", 34, 0, 120, HEADER, 16, C.text, true)
	label(grip, "v" .. VERSION, 155, 0, 51, HEADER, 13, C.muted)
	ui.dot = box(grip, "Frame", "Indicator", 216, 24, 7, 7, C.muted, 4)
	ui.mode = label(grip, "", 231, 0, 72, HEADER, 13, C.muted, true)
	local hide = button(panel, "Minimize", WIDTH-106, 11, 92, 32, C.button, "RightShift")
	label(hide, "−  Minimize", 0, 0, 92, 32, 13, C.text, true, center)
	ui.restore = button(root, "Restore", 0, 0, 250, 40, C.button, "RightShift")
	label(ui.restore, "Restore Fisch   ·   Right Shift", 0, 0, 250, 40, 14, C.accent, true, center)
	ui.restore.Visible = false

	local body = box(panel, "ScrollingFrame", "Controls", 0, HEADER, WIDTH, 0)
	body.ScrollBarThickness = 4
	body.ScrollBarImageColor3 = C.muted
	body.ScrollingDirection = Enum.ScrollingDirection.Y
	body.Active = true
	body.ClipsDescendants = true
	local inner, y = WIDTH - GAP*2, 0
	local function card(name, height)
		local obj = box(body, "Frame", name, GAP, y, inner, height, C.card, 10)
		y = y + height
		return obj
	end
	local function heading(text)
		label(body, text, GAP+2, y+3, inner, 30, 12, C.muted, true)
		y = y + 33
	end

	local summary = card("Session", 88)
	label(summary, "Stage", 14, 0, 54, 32, 13, C.muted)
	ui.stage = label(summary, "", 70, 0, inner-84, 32, 14, C.accent, true, right)
	box(summary, "Frame", "Rule", 14, 32, inner-28, 1, C.line)
	local col = inner/4
	for i, stat in ipairs({{"casts","Casts"}, {"catches","Est. catches"}, {"shakes","Shake sends"}, {"sells","Sell requests"}}) do
		local x = (i-1)*col
		ui.stats[stat[1]] = label(summary, "", x, 38, col, 23, 18, C.text, true, center)
		label(summary, stat[2], x, 60, col, 20, 12, C.muted, false, center)
	end

	local function toggles(title, first, count)
		heading(title)
		local group = card(title, count*ROW)
		for i = first, first+count-1 do
			local row, top = ROWS[i], (i-first)*ROW
			local btn = button(group, row[1], 0, top, inner, ROW, C.card, row[3])
			if top > 0 then box(btn, "Frame", "Rule", 14, 0, inner-28, 1, C.line) end
			label(btn, row[2], 14, 5, 220, 21, 15, C.text, true)
			label(btn, row[4], 14, 25, 226, 18, 12, C.muted)
			badge(btn, row[3], inner-139, 14, 25)
			local caption = label(btn, "", inner-105, 0, 45, ROW, 12, C.muted, true, right)
			local rail = box(btn, "Frame", "Switch", inner-50, 14, 36, 20, C.off, 10)
			local knob = box(rail, "Frame", "Knob", 3, 3, 14, 14, C.text, 7)
			ui.switches[row[1]] = {caption = caption, track = rail, knob = knob}
		end
	end
	toggles("AUTOMATION", 1, 3)
	toggles("VISUALS & MOVEMENT", 4, 2)
    toggles("QUESTS & PROGRESSION · BETA", 6, 4)
    ui.directorStatus=label(body, "", GAP+2, y+5, inner-4, 56, 12, C.muted)
    ui.directorStatus.TextWrapped=true
    ui.directorStatus.TextYAlignment=Enum.TextYAlignment.Top
    y=y+66
    local function directButton(name,text,x,width,callback)
        local obj=box(body,"TextButton",name,x,y,width,34,C.button,8)
        obj.Text=""
        label(obj,text,0,0,width,34,12,C.text,true,center)
        track(obj.Activated:Connect(function() dispatch(callback) end))
        return obj
    end
    directButton("ScanQuests","Scan quests & data",GAP,inner/2-5,function() director.scan() end)
    directButton("StopDirector","Stop All [V]",GAP+inner/2+5,inner/2-5,function() director.stop() end)
    y=y+40
    heading("PORTABLE SHOP")
    local search=box(body,"TextBox","ShopSearch",GAP,y,inner,32,C.button,6)
    search.Font=Enum.Font.Gotham
    search.TextSize=13
    search.TextColor3=C.text
    search.PlaceholderText="Search rods or equipment · scan first"
    search.Text=""
    search.ClearTextOnFocus=false
    y=y+36
    ui.shopItem=label(body,"Scan to load catalogue",GAP+2,y,inner-4,38,13,C.text)
    ui.shopItem.TextWrapped=true
    y=y+42
    local selected, matches, lastFilter, lastCatalogue=1,{},nil,nil
    ui.updateShop=function()
        if lastFilter~=search.Text or lastCatalogue~=director.catalogue then
            lastFilter,lastCatalogue=search.Text,director.catalogue
            selected,matches=1,{}
            for index,item in ipairs(director.catalogue) do
                if contains(item.name,search.Text) then matches[#matches+1]=index end
            end
        end
        local item=director.catalogue[matches[selected]]
        setText(ui.shopItem,item and string.format("%d/%d · %s · C$%s",selected,#matches,item.name,tostring(item.price)) or "No matching live catalogue entries")
    end
    directButton("NextShopItem","Next item",GAP,inner/2-5,function()
        if #matches>0 then selected=selected%#matches+1 end;ui.updateShop()
    end)
    directButton("BuyShopItem","Buy selected · 1",GAP+inner/2+5,inner/2-5,function()
        if matches[selected] then director.buySelected(matches[selected]) end
    end)
    y=y+40
    local reserves={500,2000,10000,0}
    local reserveIndex=1
    local reserveButton
    reserveButton=directButton("Reserve","Keep C$500",GAP,inner/2-5,function()
        reserveIndex=reserveIndex%#reserves+1
        director.reserve=reserves[reserveIndex]
        reserveButton.Label.Text="Keep C$"..director.reserve
    end)
    directButton("ShopScan","Refresh catalogue",GAP+inner/2+5,inner/2-5,function() director.scan() end)
    y=y+40
    ui.shopStatus=label(body,"",GAP+2,y,inner-4,45,12,C.muted)
    ui.shopStatus.TextWrapped=true
    y=y+49

	local half = (inner-10)/2
	local function action(name, text, key, second, danger)
		local x = GAP + (second and half+10 or 0)
		local obj = button(body, name, x, y, half, 38, danger and C.dangerBg or C.button, key)
		label(obj, text, 13, 0, half-76, 38, 14, danger and C.danger or C.text, true)
		badge(obj, key, half-52, 9, 40)
	end
	heading("SELLING")
	ui.sale = label(body, "", 109, y-30, WIDTH-125, 30, 12, C.muted, false, right)
	action("SellAll", "Sell All", "L")
	action("SellHeld", "Sell Held", "P", true)
	y = y + 38
	heading("DIAGNOSTICS")
	ui.message = label(body, "", GAP+2, y, inner-4, 46, 13, C.muted)
	ui.message.TextWrapped = true
	ui.message.TextYAlignment = Enum.TextYAlignment.Top
	y = y + 50
	action("Probe", "Probe", "F10")
	action("Terminate", "Terminate", "End", true, true)
	y = y + 38 + GAP
	body.CanvasSize = UDim2.fromOffset(0, y)

	-- Keep coordinates in safe-area pixels. Scale only on narrow screens.
	local x, top, vw, vh, width, height, start, originX, originY
	local function place(px, py)
		x = clamp(px, 0, math.max(0, vw-width))
		top = clamp(py, 0, math.max(0, vh-height))
		panel.Position = UDim2.fromOffset(x, top)
		ui.restore.Position = UDim2.fromOffset(math.min(x, math.max(0, vw-250)), math.min(top, math.max(0, vh-40)))
	end
	local function layout()
		if not state.alive then return end
		local size = root.AbsoluteSize
		vw, vh = size.X, size.Y
		if vw <= 0 or vh <= 0 then return end
		dragInput = nil
		local factor = math.min(1, vw/WIDTH, vh/(HEADER+ROW))
		scale.Scale = factor
		local visible = math.min(y, math.floor(vh/factor)-HEADER)
		width, height = WIDTH*factor, (HEADER+visible)*factor
		panel.Size = UDim2.fromOffset(WIDTH, HEADER+visible)
		body.Size = UDim2.fromOffset(WIDTH, visible)
		ui.restore.Size = UDim2.fromOffset(math.min(vw,250), math.min(vh,40))
		ui.restore.Label.Size = UDim2.fromScale(1,1)
		setText(ui.restore.Label, vw < 250 and "Restore" or "Restore Fisch   ·   Right Shift")
		place(x or 24, top or math.floor((vh-height)/2))
	end
	track(root:GetPropertyChangedSignal("AbsoluteSize"):Connect(layout))
	layout()
	track(grip.InputBegan:Connect(function(input)
		if not state.alive or ui.hidden or dragInput or not x then return end
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			dragInput, start, originX, originY = input, input.Position, x, top
		end
	end))
	track(UserInputService.InputChanged:Connect(function(input)
		if not state.alive or not dragInput then return end
		if dragInput.UserInputType == Enum.UserInputType.Touch then
			if input ~= dragInput then return end
		elseif input.UserInputType ~= Enum.UserInputType.MouseMovement then return end
		place(originX + input.Position.X-start.X, originY + input.Position.Y-start.Y)
	end))
	track(UserInputService.InputEnded:Connect(function(input)
		if input == dragInput then dragInput = nil end
	end))
	track(UserInputService.WindowFocusReleased:Connect(function() dragInput = nil end))
	refreshUi()
	log("panel mounted")
end



-- probe dump (F10)
-- ======================================================================
probe = function()
	if not state.alive then return end
	log("--- probe ---")
    for name, detail in pairs(director.diagnostics) do log("data "..name..": "..detail) end
	log(string.format("place %s universe %s game %s", tostring(game.PlaceId), tostring(game.GameId), tostring(game.Name)))
	local pg = playerGui()
	if pg then
		local printed = 0
		local function describe(child)
			local extra = ""
			if child:IsA("GuiObject") then
				local size = child.AbsoluteSize
				local pos = child.AbsolutePosition
				extra = string.format(" [%s] %dx%d @%d,%d%s",
					child.ClassName,
					size and size.X or 0, size and size.Y or 0,
					pos and pos.X or 0, pos and pos.Y or 0,
					(child.Visible == false) and " hidden" or "")
				if child:IsA("TextButton") then extra = extra .. " text=" .. tostring(child.Text) end
			else
				extra = " [" .. tostring(child.ClassName) .. "]"
			end
			return extra
		end
		local function walk(inst, depth)
			if printed >= 110 or depth > 5 then return end
			local children = inst:GetChildren()
			for i = 1, #children do
				local child = children[i]
				if printed >= 110 then return end
				printed = printed + 1
				print("[fisch:probe] " .. string.rep("  ", depth) .. child.Name .. describe(child))
				walk(child, depth + 1)
			end
		end
		walk(pg, 0)
	end
	local sGui = findShakeGui()
	if sGui then
		log("shakeui visible: " .. tostring(sGui.Name) .. " [" .. tostring(sGui.ClassName) .. "]")
		local safe = sGui:FindFirstChild("safezone")
		if safe then
			local ks = safe:GetChildren()
			local names = {}
			for i = 1, #ks do names[#names + 1] = ks[i].Name .. ":" .. ks[i].ClassName end
			log("safezone: " .. (#names > 0 and table.concat(names, ", ") or "empty"))
		else
			log("safezone: MISSING")
		end
		local sBtn = findShakeButton(sGui)
		if sBtn then
			local bx, by = buttonCenter(sBtn)
			log(string.format("shake button: %s [%s] center=%s,%s", tostring(sBtn.Name), tostring(sBtn.ClassName), tostring(bx), tostring(by)))
		else
			log("shake button: not found (Return key path still active)")
		end
	else
		log("shakeui: not visible")
	end
	log(string.format("shake sends: ticks %d total %d key %d mouse %d signal %d", state.shakeTick, state.shakes, state.keyShakes, state.mouseShakes, state.signalShakes))
	local hrp = rootPart()
	if hrp then
		local power = hrp:FindFirstChild("power")
		log("hrp.power: " .. (power and tostring(power.ClassName) or "MISSING"))
		if power then
			local bar = power:FindFirstChild("bar", true)
			if bar then
				local ok, v = pcall(function() return bar.Size.Y.Scale end)
				log("power.bar found, sizeY.scale=" .. tostring(ok and v or "?"))
			else
				log("power.bar missing")
			end
		end
	end
	local c = character()
	if c then
		local tool = c:FindFirstChildWhichIsA("Tool")
		log("equipped tool: " .. (tool and tool.Name or "none"))
	end
	local backpack = localPlayer:FindFirstChildOfClass("Backpack")
	if backpack then
		local tools = backpack:GetChildren()
		local names = {}
		for i = 1, #tools do
			if tools[i]:IsA("Tool") then names[#names + 1] = tools[i].Name end
		end
		log("backpack tools: " .. (#names > 0 and table.concat(names, ", ") or "none"))
	end
	log("--- end probe ---")
end

-- ======================================================================
-- unload
-- ======================================================================
unload = function()
	if not state.alive then return end
	director.destroy()
	state.alive = false
	state.armed = false
	CFG.autoFish = false
	state.workerRun = state.workerRun + 1
	dragInput = nil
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
-- hotkeys, light refresh loop, boot
-- ======================================================================
track(UserInputService.InputBegan:Connect(function(input, processed)
	if processed or not state.alive or input.UserInputType ~= Enum.UserInputType.Keyboard then return end
	if UserInputService:GetFocusedTextBox() then return end
	local action = actions[input.KeyCode]
	if action then dispatch(action) end
end))

local directorThread=task.spawn(function()
    while state.alive do
        local ok,err=pcall(director.tick)
        if not ok then
            director.stop()
            director.status="Automation stopped: "..tostring(err)
        end
        task.wait(0.25)
    end
end)
track(localPlayer.CharacterAdded:Connect(function() director.stop() end))
local refreshAcc, espAcc, speedAcc = 0, 0, 0
track(RunService.RenderStepped:Connect(function(dt)
	if not state.alive then return end
	refreshAcc = refreshAcc + dt
	espAcc = espAcc + dt
	speedAcc = speedAcc + dt
	if refreshAcc >= CFG.uiRefresh then
		refreshAcc = 0
		refreshUi()
	end
	if espAcc >= CFG.espEvery then
		espAcc = 0
		if CFG.bobberEsp then pcall(updateEsp) end
	end
	if speedAcc >= 0.5 then
		speedAcc = 0
		if CFG.speed or state.savedSpeed then pcall(applySpeed) end
	end
end))

buildGui()
if CFG.equipRod then pcall(equipRod) end
applySpeed()
refreshUi()

local api = {
	director = director,
	CFG = CFG,
	PATTERNS = PATTERNS,
	state = state,
	setArmed = setArmed,
	setOption = setOption,
	probe = probe,
	findBobber = findBobber,
	sellAll = sellAll,
	sellHeld = sellHeld,
	unload = unload,
}
env.__fischBench = api

log(string.format("v%s loaded - place %s universe %s", VERSION, tostring(game.PlaceId), tostring(game.GameId)))
log("F auto fish | G shake | H equip rod | J bobber ESP | K speed | L sell all | P sell held | RightShift menu | End unload")
