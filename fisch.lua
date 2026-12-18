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

local VERSION = "3.4.1 beta"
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
-- Historical public data, March 2025. Live modules take precedence.
local bundledFish={
["Magma Leviathan"]={Price=25000,WeightPool={60000,140000},From="Volcanic Vents",Rarity="Secret"},
["Anglers Lantern"]={Price=1200,WeightPool={20,20},From="None",Rarity="Exotic"},
["Crowned Anglerfish"]={Price=22000,WeightPool={80000,180000},From="Abyssal Zenith",Rarity="Secret"},
["Crystallized Seadragon"]={Price=35000,WeightPool={500000,1200000},From="Calm Zone",Rarity="Secret"},
["Scylla"]={Price=200000,WeightPool={2000000,5000000},From="Veil of the Forsaken",Rarity="Secret"},
["Tempest Ray"]={Price=250,WeightPool={5,20},From="Atlantean Storm",Rarity="Uncommon"},
["Abyss Snapper"]={Price=300,WeightPool={15,40},From="Atlantean Storm",Rarity="Uncommon"},
["Whirlpool Marlin"]={Price=450,WeightPool={40,90},From="Atlantean Storm",Rarity="Unusual"},
["Vortex Barracuda"]={Price=600,WeightPool={80,160},From="Atlantean Storm",Rarity="Unusual"},
["Typhoon Tuna"]={Price=900,WeightPool={200,450},From="Atlantean Storm",Rarity="Rare"},
["Cyclone Mako"]={Price=1200,WeightPool={400,800},From="Atlantean Storm",Rarity="Rare"},
["Maelstorm Shark"]={Price=3000,WeightPool={2500,5000},From="Atlantean Storm",Rarity="Legendary"},
["Void Angler"]={Price=4500,WeightPool={7000,12000},From="Atlantean Storm",Rarity="Mythical"},
["Reef Minnow"]={Price=85,WeightPool={1,6},From="Grand Reef",Rarity="Common"},
["Coral Chromis"]={Price=120,WeightPool={5,20},From="Grand Reef",Rarity="Common"},
["Reef Goby"]={Price=200,WeightPool={10,30},From="Grand Reef",Rarity="Uncommon"},
["Coral Guard"]={Price=250,WeightPool={40,90},From="Grand Reef",Rarity="Uncommon"},
["Crystal Wrasse"]={Price=450,WeightPool={40,90},From="Grand Reef",Rarity="Unusual"},
["Reef Parrotfish"]={Price=900,WeightPool={70,200},From="Grand Reef",Rarity="Rare"},
["Coral Emperor"]={Price=4000,WeightPool={150,300},From="Grand Reef",Rarity="Legendary"},
["Grand Reef Guardian"]={Price=7000,WeightPool={400,800},From="Grand Reef",Rarity="Mythical"},
["Red Energy Crystal"]={Price=5,WeightPool={25,50},From="None",Rarity="Mythical"},
["Green Energy Crystal"]={Price=0,WeightPool={25,50},From="None",Rarity="Mythical"},
["Yellow Energy Crystal"]={Price=0,WeightPool={25,50},From="None",Rarity="Mythical"},
["Blue Energy Crystal"]={Price=0,WeightPool={25,50},From="None",Rarity="Mythical"},
["Glass Diamond"]={Price=1500,WeightPool={25,50},From="Overgrowth Caves",Rarity="Mythical"},
["Ice Anchovy"]={Price=140,WeightPool={2,6},From="Overgrowth Caves",Rarity="Uncommon"},
["Icy Salmon"]={Price=180,WeightPool={40,100},From="Overgrowth Caves",Rarity="Uncommon"},
["Icy Carp"]={Price=250,WeightPool={30,70},From="Overgrowth Caves",Rarity="Unusual"},
["Frigid Crab"]={Price=300,WeightPool={15,35},From="Overgrowth Caves",Rarity="Unusual"},
["Icy Tuna"]={Price=600,WeightPool={100,250},From="Overgrowth Caves",Rarity="Rare"},
["Icy Goldfish"]={Price=800,WeightPool={200,400},From="Overgrowth Caves",Rarity="Rare"},
["Frigid Antlers"]={Price=1200,WeightPool={500,1000},From="Overgrowth Caves",Rarity="Legendary"},
["Frozen Walnut"]={Price=2500,WeightPool={500,1000},From="Overgrowth Caves",Rarity="Mythical"},
["Ice Eel"]={Price=155,WeightPool={8,20},From="Frigid Cavern",Rarity="Uncommon"},
["Frigid Shrimp"]={Price=175,WeightPool={3,8},From="Frigid Cavern",Rarity="Uncommon"},
["Ice Jellyfish"]={Price=280,WeightPool={20,45},From="Frigid Cavern",Rarity="Unusual"},
["Ice Octopus"]={Price=350,WeightPool={30,80},From="Frigid Cavern",Rarity="Unusual"},
["Frigid Taco"]={Price=600,WeightPool={100,250},From="Frigid Cavern",Rarity="Rare"},
["Snowfish"]={Price=800,WeightPool={200,450},From="Frigid Cavern",Rarity="Rare"},
["Polar Alligator"]={Price=3000,WeightPool={800,1500},From="Frigid Cavern",Rarity="Legendary"},
["Frigid Mammoth Tusk"]={Price=3000,WeightPool={2500,5000},From="Frigid Cavern",Rarity="Mythical"},
["Frost Minnow"]={Price=150,WeightPool={8,16},From="Cryogenic Canal",Rarity="Uncommon"},
["Snowflake Smelt"]={Price=180,WeightPool={10,20},From="Cryogenic Canal",Rarity="Uncommon"},
["Iced Perch"]={Price=250,WeightPool={20,45},From="Cryogenic Canal",Rarity="Unusual"},
["Snowback Char"]={Price=320,WeightPool={35,75},From="Cryogenic Canal",Rarity="Unusual"},
["Chillfin Herring"]={Price=450,WeightPool={30,70},From="Cryogenic Canal",Rarity="Rare"},
["Frozen Pike"]={Price=650,WeightPool={100,250},From="Cryogenic Canal",Rarity="Rare"},
["Icebreaker Haddock"]={Price=800,WeightPool={200,400},From="Cryogenic Canal",Rarity="Rare"},
["Frostjaw Cod"]={Price=2000,WeightPool={500,1000},From="Cryogenic Canal",Rarity="Legendary"},
["Aurora Trout"]={Price=6000,WeightPool={2000,4000},From="Cryogenic Canal",Rarity="Mythical"},
["Glacial Sturgeon"]={Price=7000,WeightPool={2500,5000},From="Cryogenic Canal",Rarity="Mythical"},
["Snowgill Dace"]={Price=160,WeightPool={10,25},From="Glacial Grotto",Rarity="Uncommon"},
["Frostling Goby"]={Price=180,WeightPool={12,28},From="Glacial Grotto",Rarity="Uncommon"},
["Chillback Whitefish"]={Price=280,WeightPool={25,55},From="Glacial Grotto",Rarity="Unusual"},
["Icy Walleye"]={Price=350,WeightPool={40,90},From="Glacial Grotto",Rarity="Unusual"},
["Shiverfin Haddock"]={Price=500,WeightPool={50,120},From="Glacial Grotto",Rarity="Rare"},
["Frostbite Flounder"]={Price=750,WeightPool={150,300},From="Glacial Grotto",Rarity="Rare"},
["Glacier Swordfish"]={Price=1000,WeightPool={200,450},From="Glacial Grotto",Rarity="Rare"},
["Icefang Barracuda"]={Price=650,WeightPool={200,450},From="Glacial Grotto",Rarity="Rare"},
["Borealis Snapper"]={Price=3500,WeightPool={800,1600},From="Glacial Grotto",Rarity="Legendary"},
["Icebeard Shark"]={Price=8000,WeightPool={3000,6000},From="Glacial Grotto",Rarity="Mythical"},
["Meg's Spine"]={Price=1500,WeightPool={25,50},From="None",Rarity="Mythical"},
["Meg's Fang"]={Price=1500,WeightPool={10,20},From="None",Rarity="Mythical"},
["Moon Wood"]={Price=450,WeightPool={1,2},From="None",Rarity="Legendary"},
["Inferno Wood"]={Price=700,WeightPool={1,2},From="None",Rarity="Mythical"},
["Ancient Wood"]={Price=450,WeightPool={1,2},From="None",Rarity="Legendary"},
["Void Wood"]={Price=350,WeightPool={1,2},From="None",Rarity="Legendary"},
["Moonstone"]={Price=1000,WeightPool={5,28},From="Ancient Isle",Rarity="Gemstone"},
["Lapis Lazuli"]={Price=700,WeightPool={4,14},From="Ancient Isle",Rarity="Gemstone"},
["Opal"]={Price=500,WeightPool={9,32},From="Ancient Isle",Rarity="Gemstone"},
["Ruby"]={Price=200,WeightPool={7,20},From="Ancient Isle",Rarity="Gemstone"},
["Amethyst"]={Price=150,WeightPool={8,16},From="Ancient Isle",Rarity="Gemstone"},
["Deep Sea Fragment"]={Price=0,WeightPool={1,1},From="Ancient Isle",Rarity="Fragment"},
["Solar Fragment"]={Price=50,WeightPool={1,1},From="Ancient Isle",Rarity="Fragment"},
["Earth Fragment"]={Price=0,WeightPool={1,1},From="Ancient Isle",Rarity="Fragment"},
["Ancient Fragment"]={Price=500,WeightPool={1,1},From="Ancient Isle",Rarity="Fragment"},
["Megalodon"]={Price=10000,WeightPool={500000,670000},From="Ancient Isle",Rarity="Exotic"},
["Phantom Megalodon"]={Price=20000,WeightPool={500000,670000},From="Ancient Isle",Rarity="Limited"},
["Ancient Megalodon"]={Price=16000,WeightPool={500000,700000},From="Ancient Isle",Rarity="Exotic"},
["Resin"]={Price=800,WeightPool={30,80},From="Mushgrove Swamp",Rarity="Secret"},
["Palaeoniscum"]={Price=125,WeightPool={25,700},From="Ancient Archives",Rarity="Unusual"},
["Birgeria"]={Price=200,WeightPool={500,1200},From="Ancient Archives",Rarity="Unusual"},
["Phanerorhynchus"]={Price=450,WeightPool={600,1400},From="Ancient Archives",Rarity="Rare"},
["Diplurus"]={Price=800,WeightPool={800,1600},From="Ancient Archives",Rarity="Legendary"},
["Lepidotes"]={Price=1800,WeightPool={900,2000},From="Ancient Archives",Rarity="Mythical"},
["Amblypterus"]={Price=2500,WeightPool={700,1800},From="Ancient Archives",Rarity="Mythical"},
["The Depths Key"]={Price=800,WeightPool={500,1000},From="Vertigo",Rarity="Exotic"},
["Deep-sea Hatchetfish"]={Price=35,WeightPool={5,35},From="The Depths",Rarity="Common"},
["Deep-sea Dragonfish"]={Price=45,WeightPool={8,40},From="The Depths",Rarity="Common"},
["Luminescent Minnow"]={Price=120,WeightPool={2,8},From="The Depths",Rarity="Unusual"},
["Frilled Shark"]={Price=150,WeightPool={40,90},From="The Depths",Rarity="Unusual"},
["Depth Octopus"]={Price=175,WeightPool={30,80},From="The Depths",Rarity="Unusual"},
["Three-eyed Fish"]={Price=200,WeightPool={20,60},From="The Depths",Rarity="Unusual"},
["Goblin Shark"]={Price=450,WeightPool={200,450},From="The Depths",Rarity="Rare"},
["Black Dragon Fish"]={Price=500,WeightPool={150,400},From="The Depths",Rarity="Rare"},
["Spider Crab"]={Price=550,WeightPool={80,250},From="The Depths",Rarity="Rare"},
["Nautilus"]={Price=1000,WeightPool={400,800},From="The Depths",Rarity="Legendary"},
["Small Spine Chimera"]={Price=1200,WeightPool={800,1500},From="The Depths",Rarity="Legendary"},
["Ancient Eel"]={Price=1500,WeightPool={1000,2000},From="The Depths",Rarity="Legendary"},
["Mutated Shark"]={Price=3000,WeightPool={2000,4000},From="The Depths",Rarity="Mythical"},
["Barreleye Fish"]={Price=4500,WeightPool={50,150},From="The Depths",Rarity="Mythical"},
["Sea Snake"]={Price=5000,WeightPool={300,800},From="The Depths",Rarity="Mythical"},
["Ancient Depth Serpent"]={Price=8000,WeightPool={5000,10000},From="The Depths",Rarity="Exotic"},
["Corsair Grouper"]={Price=35,WeightPool={50,200},From="Forsaken Shores",Rarity="Common"},
["Shortfin Mako Shark"]={Price=190,WeightPool={250,1000},From="Forsaken Shores",Rarity="Common"},
["Galleon Goliath"]={Price=190,WeightPool={50,200},From="Forsaken Shores",Rarity="Uncommon"},
["Buccaneer Barracuda"]={Price=250,WeightPool={90,250},From="Forsaken Shores",Rarity="Uncommon"},
["Scurvy Sailfish"]={Price=300,WeightPool={150,700},From="Forsaken Shores",Rarity="Unusual"},
["Cutlass Fish"]={Price=500,WeightPool={80,250},From="Forsaken Shores",Rarity="Unusual"},
["Reefrunner Snapper"]={Price=750,WeightPool={80,250},From="Forsaken Shores",Rarity="Rare"},
["Cursed Eel"]={Price=700,WeightPool={80,250},From="Forsaken Shores",Rarity="Rare"},
["Shipwreck Barracuda"]={Price=1200,WeightPool={100,300},From="Forsaken Shores",Rarity="Legendary"},
["Golden Seahorse"]={Price=2900,WeightPool={3,8},From="Forsaken Shores",Rarity="Mythical"},
["Captain's Goldfish"]={Price=1700,WeightPool={10,25},From="Forsaken Shores",Rarity="Mythical"},
["Piranha"]={Price=85,WeightPool={20,50},From="Ancient Isle",Rarity="Common"},
["Cladoselache"]={Price=90,WeightPool={180,240},From="Ancient Isle",Rarity="Common"},
["Anomalocaris"]={Price=90,WeightPool={100,400},From="Ancient Isle",Rarity="Uncommon"},
["Starfish"]={Price=110,WeightPool={20,70},From="Ancient Isle",Rarity="Uncommon"},
["Onychodus"]={Price=115,WeightPool={1000,1400},From="Ancient Isle",Rarity="Uncommon"},
["Acanthodii"]={Price=160,WeightPool={130,160},From="Ancient Isle",Rarity="Unusual"},
["Xiphactinus"]={Price=170,WeightPool={1400,2000},From="Ancient Isle",Rarity="Unusual"},
["Hyneria"]={Price=145,WeightPool={10000,18000},From="Ancient Isle",Rarity="Unusual"},
["Hallucigenia"]={Price=200,WeightPool={30,100},From="Ancient Isle",Rarity="Rare"},
["Cobia"]={Price=230,WeightPool={400,700},From="Ancient Isle",Rarity="Rare"},
["Floppy"]={Price=2000,WeightPool={80,100},From="Ancient Isle",Rarity="Legendary"},
["Leedsichthys"]={Price=2200,WeightPool={9000,11000},From="Ancient Isle",Rarity="Legendary"},
["Ginsu Shark"]={Price=3000,WeightPool={7800,10000},From="Ancient Isle",Rarity="Legendary"},
["Dunkleosteus"]={Price=3500,WeightPool={12000,30000},From="Ancient Isle",Rarity="Legendary"},
["Helicoprion"]={Price=6000,WeightPool={2500,4200},From="Ancient Isle",Rarity="Mythical"},
["Mosasaurus"]={Price=7500,WeightPool={90000,140000},From="Ancient Isle",Rarity="Mythical"},
["Banana"]={Price=18500,WeightPool={4,10},From="Ancient Isle",Rarity="Secret"},
["Common Crate"]={Price=80,WeightPool={80,80},From="None",Rarity="Uncommon"},
["Carbon Crate"]={Price=140,WeightPool={160,160},From="None",Rarity="Rare"},
["Fish Barrel"]={Price=80,WeightPool={150,150},From="None",Rarity="Uncommon"},
["Bait Crate"]={Price=75,WeightPool={80,80},From="None",Rarity="Uncommon"},
["Quality Bait Crate"]={Price=150,WeightPool={120,120},From="None",Rarity="Rare"},
["Gazerfish"]={Price=190,WeightPool={80,140},From="Brine Pool",Rarity="Common"},
["Brine Shrimp"]={Price=230,WeightPool={1,3},From="Brine Pool",Rarity="Uncommon"},
["Globe Jellyfish"]={Price=300,WeightPool={140,240},From="Brine Pool",Rarity="Unusual"},
["Dweller Catfish"]={Price=440,WeightPool={100,160},From="Brine Pool",Rarity="Rare"},
["Brine Phantom"]={Price=3000,WeightPool={4800,6500},From="Brine Pool",Rarity="Legendary"},
["Spectral Serpent"]={Price=9000,WeightPool={110000,130000},From="Brine Pool",Rarity="Mythical"},
["Coral Geode"]={Price=200,WeightPool={180,180},From="Desolate Deep",Rarity="Uncommon"},
["Horseshoe Crab"]={Price=25,WeightPool={40,90},From="Desolate Deep",Rarity="Common"},
["Slate Tuna"]={Price=70,WeightPool={300,600},From="Desolate Deep",Rarity="Common"},
["Phantom Ray"]={Price=140,WeightPool={40,60},From="Desolate Deep",Rarity="Uncommon"},
["Rockstar Hermit Crab"]={Price=65,WeightPool={4,12},From="Desolate Deep",Rarity="Unusual"},
["Cockatoo Squid"]={Price=200,WeightPool={4,20},From="Desolate Deep",Rarity="Unusual"},
["Banditfish"]={Price=250,WeightPool={150,200},From="Desolate Deep",Rarity="Rare"},
["Midnight Axolotl"]={Price=1100,WeightPool={10,30},From="Desolate Deep",Rarity="Legendary"},
["Barbed Shark"]={Price=8300,WeightPool={7000,9500},From="Desolate Deep",Rarity="Legendary"},
["Emperor Jellyfish"]={Price=6000,WeightPool={5000,8000},From="Desolate Deep",Rarity="Mythical"},
["Sea Mine"]={Price=3000,WeightPool={2000,3250},From="Desolate Deep",Rarity="Mythical"},
["Pale Tang"]={Price=100,WeightPool={3,15},From="Keepers Altar",Rarity="Uncommon"},
["Bluefish"]={Price=65,WeightPool={4,9},From="Keepers Altar",Rarity="Unusual"},
["Lapisjack"]={Price=115,WeightPool={200,400},From="Keepers Altar",Rarity="Rare"},
["Keepers Guardian"]={Price=250,WeightPool={200,400},From="Keepers Altar",Rarity="Rare"},
["Umbral Shark"]={Price=1000,WeightPool={1050,1550},From="Keepers Altar",Rarity="Legendary"},
["Red Snapper"]={Price=70,WeightPool={10,70},From="Moosewood",Rarity="Common"},
["Anchovy"]={Price=30,WeightPool={1,3},From="Moosewood",Rarity="Common"},
["Largemouth Bass"]={Price=85,WeightPool={10,45},From="Moosewood",Rarity="Common"},
["Trout"]={Price=65,WeightPool={9,50},From="Moosewood",Rarity="Common"},
["Bream"]={Price=60,WeightPool={11,27},From="Moosewood",Rarity="Common"},
["Sockeye Salmon"]={Price=45,WeightPool={20,70},From="Moosewood",Rarity="Common"},
["Carp"]={Price=110,WeightPool={10,50},From="Moosewood",Rarity="Uncommon"},
["Yellowfin Tuna"]={Price=120,WeightPool={450,1360},From="Moosewood",Rarity="Uncommon"},
["Goldfish"]={Price=65,WeightPool={2,7},From="Moosewood",Rarity="Uncommon"},
["Snook"]={Price=110,WeightPool={30,70},From="Moosewood",Rarity="Unusual"},
["Flounder"]={Price=120,WeightPool={15,55},From="Moosewood",Rarity="Unusual"},
["Eel"]={Price=130,WeightPool={8,45},From="Moosewood",Rarity="Unusual"},
["Pike"]={Price=230,WeightPool={12,35},From="Moosewood",Rarity="Unusual"},
["Whiptail Catfish"]={Price=600,WeightPool={10,30},From="Moosewood",Rarity="Legendary"},
["Whisker Bill"]={Price=3100,WeightPool={350,1000},From="Moosewood",Rarity="Mythical"},
["Treble Bass"]={Price=4000,WeightPool={10,45},From="Moosewood",Rarity="Exotic"},
["White Perch"]={Price=80,WeightPool={2,12},From="Mushgrove",Rarity="Common"},
["Swamp Bass"]={Price=60,WeightPool={20,60},From="Mushgrove",Rarity="Common"},
["Bowfin"]={Price=100,WeightPool={30,60},From="Mushgrove",Rarity="Uncommon"},
["Grey Carp"]={Price=120,WeightPool={20,70},From="Mushgrove",Rarity="Uncommon"},
["Swamp Scallop"]={Price=150,WeightPool={6,14},From="Mushgrove",Rarity="Unusual"},
["Mushgrove Crab"]={Price=330,WeightPool={6,14},From="Mushgrove",Rarity="Rare"},
["Marsh Gar"]={Price=280,WeightPool={170,380},From="Mushgrove",Rarity="Rare"},
["Catfish"]={Price=300,WeightPool={50,150},From="Mushgrove",Rarity="Rare"},
["Alligator"]={Price=700,WeightPool={1500,3000},From="Mushgrove",Rarity="Legendary"},
["Handfish"]={Price=1000,WeightPool={20,60},From="Mushgrove",Rarity="Mythical"},
["Sea Bass"]={Price=95,WeightPool={20,60},From="Ocean",Rarity="Common"},
["Porgy"]={Price=90,WeightPool={5,30},From="Ocean",Rarity="Common"},
["Mullet"]={Price=90,WeightPool={5,20},From="Ocean",Rarity="Common"},
["Sardine"]={Price=30,WeightPool={1,3},From="Ocean",Rarity="Common"},
["Mackerel"]={Price=75,WeightPool={10,40},From="Ocean",Rarity="Common"},
["Haddock"]={Price=50,WeightPool={15,40},From="Ocean",Rarity="Common"},
["Shrimp"]={Price=45,WeightPool={1,2},From="Ocean",Rarity="Common"},
["Sand Dollar"]={Price=20,WeightPool={1,2},From="Ocean",Rarity="Common"},
["Mussel"]={Price=20,WeightPool={1,2},From="Ocean",Rarity="Common"},
["Barracuda"]={Price=150,WeightPool={55,110},From="Ocean",Rarity="Uncommon"},
["Cod"]={Price=90,WeightPool={20,100},From="Ocean",Rarity="Uncommon"},
["Salmon"]={Price=130,WeightPool={40,100},From="Ocean",Rarity="Uncommon"},
["Amberjack"]={Price=115,WeightPool={200,400},From="Ocean",Rarity="Uncommon"},
["Crab"]={Price=100,WeightPool={6,14},From="Ocean",Rarity="Uncommon"},
["Scallop"]={Price=100,WeightPool={2,5},From="Ocean",Rarity="Uncommon"},
["Prawn"]={Price=45,WeightPool={1,5},From="Ocean",Rarity="Uncommon"},
["Oyster"]={Price=30,WeightPool={2,5},From="Ocean",Rarity="Uncommon"},
["Nurse Shark"]={Price=200,WeightPool={1000,1500},From="Ocean",Rarity="Unusual"},
["Lobster"]={Price=130,WeightPool={9,28},From="Ocean",Rarity="Unusual"},
["Coelacanth"]={Price=370,WeightPool={70,100},From="Ocean",Rarity="Rare"},
["Bluefin Tuna"]={Price=350,WeightPool={1000,2200},From="Ocean",Rarity="Rare"},
["Halibut"]={Price=250,WeightPool={1000,2000},From="Ocean",Rarity="Rare"},
["Stingray"]={Price=230,WeightPool={150,300},From="Ocean",Rarity="Rare"},
["Sea Urchin"]={Price=320,WeightPool={2,9},From="Ocean",Rarity="Rare"},
["Anglerfish"]={Price=230,WeightPool={5,20},From="Ocean",Rarity="Rare"},
["Pufferfish"]={Price=230,WeightPool={5,20},From="Ocean",Rarity="Rare"},
["Swordfish"]={Price=850,WeightPool={1000,2500},From="Ocean",Rarity="Rare"},
["Sailfish"]={Price=800,WeightPool={400,600},From="Ocean",Rarity="Rare"},
["Cookiecutter Shark"]={Price=500,WeightPool={5,15},From="Ocean",Rarity="Rare"},
["Bull Shark"]={Price=400,WeightPool={900,1300},From="Ocean",Rarity="Legendary"},
["Moonfish"]={Price=1800,WeightPool={2500,5000},From="Ocean",Rarity="Legendary"},
["Crown Bass"]={Price=1200,WeightPool={20,60},From="Ocean",Rarity="Legendary"},
["Flying Fish"]={Price=1200,WeightPool={15,50},From="Ocean",Rarity="Legendary"},
["Rabbitfish"]={Price=1100,WeightPool={25,60},From="Ocean",Rarity="Legendary"},
["Dolphin"]={Price=1200,WeightPool={1500,2000},From="Ocean",Rarity="Legendary"},
["Sawfish"]={Price=1500,WeightPool={4000,6000},From="Ocean",Rarity="Legendary"},
["Oarfish"]={Price=4000,WeightPool={1500,2500},From="Ocean",Rarity="Mythical"},
["Great White Shark"]={Price=6000,WeightPool={7000,12000},From="Ocean",Rarity="Mythical"},
["Great Hammerhead Shark"]={Price=5500,WeightPool={2300,5000},From="Ocean",Rarity="Mythical"},
["Mythic Fish"]={Price=2000,WeightPool={6,14},From="Ocean",Rarity="Mythical"},
["Sea Pickle"]={Price=2000,WeightPool={4,10},From="Ocean",Rarity="Mythical"},
["Colossal Squid"]={Price=6500,WeightPool={7000,12000},From="Ocean",Rarity="Mythical"},
["Whale Shark"]={Price=6500,WeightPool={80000,100000},From="Ocean",Rarity="Mythical"},
["Long Pike"]={Price=18000,WeightPool={12,35},From="Ocean",Rarity="Secret"},
["Mustard"]={Price=19000,WeightPool={10,40},From="Ocean",Rarity="Secret"},
["Chub"]={Price=40,WeightPool={10,30},From="Roslit",Rarity="Common"},
["Perch"]={Price=70,WeightPool={2,12},From="Roslit",Rarity="Common"},
["Minnow"]={Price=45,WeightPool={1,6},From="Roslit",Rarity="Common"},
["Pearl"]={Price=60,WeightPool={1,4},From="Roslit",Rarity="Common"},
["Pumpkinseed"]={Price=90,WeightPool={1,5},From="Roslit",Rarity="Uncommon"},
["Clownfish"]={Price=90,WeightPool={1,6},From="Roslit",Rarity="Uncommon"},
["Blue Tang"]={Price=90,WeightPool={3,15},From="Roslit",Rarity="Uncommon"},
["Butterflyfish"]={Price=110,WeightPool={2,15},From="Roslit",Rarity="Uncommon"},
["Gilded Pearl"]={Price=120,WeightPool={1,4},From="Roslit",Rarity="Unusual"},
["Angelfish"]={Price=120,WeightPool={5,20},From="Roslit",Rarity="Unusual"},
["Squid"]={Price=140,WeightPool={5,25},From="Roslit",Rarity="Unusual"},
["Ribbon Eel"]={Price=150,WeightPool={5,150},From="Roslit",Rarity="Unusual"},
["Yellow Boxfish"]={Price=140,WeightPool={5,20},From="Roslit",Rarity="Unusual"},
["Clam"]={Price=13,WeightPool={9,10},From="Roslit",Rarity="Unusual"},
["Rose Pearl"]={Price=145,WeightPool={1,4},From="Roslit",Rarity="Unusual"},
["Arapaima"]={Price=250,WeightPool={1000,2000},From="Roslit",Rarity="Rare"},
["Alligator Gar"]={Price=220,WeightPool={200,450},From="Roslit",Rarity="Rare"},
["Suckermouth Catfish"]={Price=160,WeightPool={95,170},From="Roslit",Rarity="Rare"},
["Mauve Pearl"]={Price=200,WeightPool={1,4},From="Roslit",Rarity="Rare"},
["Dumbo Octopus"]={Price=900,WeightPool={15,40},From="Roslit",Rarity="Legendary"},
["Axolotl"]={Price=1000,WeightPool={5,15},From="Roslit",Rarity="Legendary"},
["Deep Pearl"]={Price=880,WeightPool={1,4},From="Roslit",Rarity="Legendary"},
["Manta Ray"]={Price=3000,WeightPool={7750,10000},From="Roslit",Rarity="Mythical"},
["Aurora Pearl"]={Price=2250,WeightPool={1,4},From="Roslit",Rarity="Mythical"},
["Golden Sea Pearl"]={Price=3500,WeightPool={1,4},From="Roslit",Rarity="Exotic"},
["Volcanic Geode"]={Price=200,WeightPool={200,200},From="Roslit Volcano",Rarity="Rare"},
["Magma Tang"]={Price=130,WeightPool={6,30},From="Roslit Volcano",Rarity="Uncommon"},
["Ember Snapper"]={Price=200,WeightPool={60,120},From="Roslit Volcano",Rarity="Unusual"},
["Ember Perch"]={Price=160,WeightPool={4,15},From="Roslit Volcano",Rarity="Unusual"},
["Pyrogrub"]={Price=340,WeightPool={300,600},From="Roslit Volcano",Rarity="Rare"},
["Obsidian Salmon"]={Price=600,WeightPool={40,180},From="Roslit Volcano",Rarity="Legendary"},
["Obsidian Swordfish"]={Price=2500,WeightPool={1000,2500},From="Roslit Volcano",Rarity="Mythical"},
["Molten Banshee"]={Price=6500,WeightPool={3000,5500},From="Roslit Volcano",Rarity="Exotic"},
["Bluegill"]={Price=60,WeightPool={1,6},From="Snowcap",Rarity="Common"},
["Grayling"]={Price=80,WeightPool={5,20},From="Snowcap",Rarity="Common"},
["Red Drum"]={Price=80,WeightPool={10,25},From="Snowcap",Rarity="Common"},
["Herring"]={Price=70,WeightPool={5,11},From="Snowcap",Rarity="Common"},
["Pollock"]={Price=70,WeightPool={10,50},From="Snowcap",Rarity="Common"},
["Arctic Char"]={Price=80,WeightPool={20,60},From="Snowcap",Rarity="Uncommon"},
["Burbot"]={Price=80,WeightPool={10,35},From="Snowcap",Rarity="Uncommon"},
["Blackfish"]={Price=100,WeightPool={5,20},From="Snowcap",Rarity="Uncommon"},
["Skipjack Tuna"]={Price=150,WeightPool={70,160},From="Snowcap",Rarity="Unusual"},
["Glacier Pike"]={Price=230,WeightPool={12,35},From="Snowcap",Rarity="Unusual"},
["Lingcod"]={Price=110,WeightPool={40,140},From="Snowcap",Rarity="Unusual"},
["Sturgeon"]={Price=300,WeightPool={200,800},From="Snowcap",Rarity="Rare"},
["Pond Emperor"]={Price=900,WeightPool={1000,2500},From="Snowcap",Rarity="Legendary"},
["Ringle"]={Price=900,WeightPool={1,4},From="Snowcap",Rarity="Mythical"},
["Glacierfish"]={Price=800,WeightPool={400,600},From="Snowcap",Rarity="Mythical"},
["Sweetfish"]={Price=40,WeightPool={2,5},From="Sunstone",Rarity="Common"},
["Glassfish"]={Price=45,WeightPool={1,4},From="Sunstone",Rarity="Common"},
["Longtail Bass"]={Price=120,WeightPool={20,40},From="Sunstone",Rarity="Uncommon"},
["Red Tang"]={Price=100,WeightPool={3,15},From="Sunstone",Rarity="Uncommon"},
["Chinfish"]={Price=85,WeightPool={20,40},From="Sunstone",Rarity="Uncommon"},
["Trumpetfish"]={Price=100,WeightPool={9,20},From="Sunstone",Rarity="Unusual"},
["Mahi Mahi"]={Price=150,WeightPool={70,150},From="Sunstone",Rarity="Rare"},
["Napoleonfish"]={Price=200,WeightPool={250,350},From="Sunstone",Rarity="Rare"},
["Sunfish"]={Price=1500,WeightPool={4000,10000},From="Sunstone",Rarity="Legendary"},
["Wiifish"]={Price=1200,WeightPool={200,400},From="Sunstone",Rarity="Legendary"},
["Voltfish"]={Price=2200,WeightPool={8,16},From="Sunstone",Rarity="Mythical"},
["Smallmouth Bass"]={Price=70,WeightPool={5,17},From="Terrapin",Rarity="Common"},
["Gudgeon"]={Price=40,WeightPool={1,3},From="Terrapin",Rarity="Common"},
["White Bass"]={Price=110,WeightPool={3,25},From="Terrapin",Rarity="Uncommon"},
["Walleye"]={Price=90,WeightPool={18,40},From="Terrapin",Rarity="Uncommon"},
["Redeye Bass"]={Price=115,WeightPool={3,15},From="Terrapin",Rarity="Unusual"},
["Chinook Salmon"]={Price=230,WeightPool={100,400},From="Terrapin",Rarity="Unusual"},
["King Oyster"]={Price=200,WeightPool={4,10},From="Terrapin",Rarity="Rare"},
["Golden Smallmouth Bass"]={Price=700,WeightPool={15,45},From="Terrapin",Rarity="Legendary"},
["Olm"]={Price=900,WeightPool={1,4},From="Terrapin",Rarity="Legendary"},
["Sea Turtle"]={Price=2000,WeightPool={700,1500},From="Terrapin",Rarity="Mythical"},
["Spiderfish"]={Price=30,WeightPool={3,10},From="Vertigo",Rarity="Common"},
["Night Shrimp"]={Price=55,WeightPool={1,2},From="Vertigo",Rarity="Common"},
["Twilight Eel"]={Price=90,WeightPool={100,200},From="Vertigo",Rarity="Uncommon"},
["Fangborn Gar"]={Price=170,WeightPool={170,380},From="Vertigo",Rarity="Unusual"},
["Abyssacuda"]={Price=400,WeightPool={55,110},From="Vertigo",Rarity="Rare"},
["Voidfin Mahi"]={Price=450,WeightPool={75,155},From="Vertigo",Rarity="Rare"},
["Rubber Ducky"]={Price=900,WeightPool={1,7},From="Vertigo",Rarity="Legendary"},
["Isonade"]={Price=8000,WeightPool={6000,13000},From="Vertigo",Rarity="Mythical"},
["Cryoskin"]={Price=50,WeightPool={30,80},From="Challenger's Deep",Rarity="Common"},
["Frostscale Fangtooth"]={Price=30,WeightPool={30,70},From="Challenger's Deep",Rarity="Common"},
["Subzero Stargazer"]={Price=100,WeightPool={20,45},From="Challenger's Deep",Rarity="Uncommon"},
["Chillshadow Chub"]={Price=100,WeightPool={6,16},From="Challenger's Deep",Rarity="Uncommon"},
["Deep Freeze Devilfish"]={Price=300,WeightPool={90,190},From="Challenger's Deep",Rarity="Unusual"},
["Iceberg Isopod"]={Price=400,WeightPool={95,240},From="Challenger's Deep",Rarity="Rare"},
["Cryo Coelacanth"]={Price=500,WeightPool={70,210},From="Challenger's Deep",Rarity="Rare"},
["Polar Prowler"]={Price=1500,WeightPool={9000,23000},From="Challenger's Deep",Rarity="Legendary"},
["Chillfin Chimaera"]={Price=4000,WeightPool={9000,26000},From="Challenger's Deep",Rarity="Mythical"},
["Frozen Leviathan"]={Price=18000,WeightPool={60000,140000},From="Challenger's Deep",Rarity="Secret"},
["Lightning Minnow"]={Price=120,WeightPool={5,15},From="Atlantis",Rarity="Common"},
["Thunder Bass"]={Price=450,WeightPool={300,600},From="Atlantis",Rarity="Unusual"},
["Static Ray"]={Price=280,WeightPool={150,300},From="Atlantis",Rarity="Uncommon"},
["Storm Eel"]={Price=550,WeightPool={400,800},From="Atlantis",Rarity="Unusual"},
["Voltfin Carp"]={Price=180,WeightPool={100,250},From="Atlantis",Rarity="Common"},
["Thunder Serpent"]={Price=2500,WeightPool={1000,2000},From="Atlantis",Rarity="Legendary"},
["Lightning Pike"]={Price=276,WeightPool={200,450},From="Atlantis",Rarity="Rare"},
["Sparkfin Tetra"]={Price=90,WeightPool={50,120},From="Atlantis",Rarity="Common"},
["Stormcloud Angelfish"]={Price=310,WeightPool={600,1200},From="Atlantis",Rarity="Rare"},
["Zeus' Herald"]={Price=5000,WeightPool={1500,3000},From="Atlantis",Rarity="Mythical"},
["Colossal Carp"]={Price=180,WeightPool={20,50},From="Atlantis",Rarity="Uncommon"},
["Titan Tuna"]={Price=220,WeightPool={30,70},From="Atlantis",Rarity="Uncommon"},
["Giant Manta"]={Price=350,WeightPool={60,120},From="Atlantis",Rarity="Unusual"},
["Leviathan Bass"]={Price=400,WeightPool={80,160},From="Atlantis",Rarity="Unusual"},
["Massive Marlin"]={Price=800,WeightPool={200,450},From="Atlantis",Rarity="Rare"},
["Titanic Sturgeon"]={Price=900,WeightPool={250,500},From="Atlantis",Rarity="Rare"},
["Titanfang Grouper"]={Price=1000,WeightPool={300,600},From="Atlantis",Rarity="Rare"},
["Deep Emperor"]={Price=3000,WeightPool={2500,5000},From="Atlantis",Rarity="Legendary"},
["Deep Behemoth"]={Price=4000,WeightPool={3000,6000},From="Atlantis",Rarity="Legendary"},
["Abyssal Goliath"]={Price=6000,WeightPool={7000,12000},From="Atlantis",Rarity="Mythical"},
["Sunken Silverscale"]={Price=65,WeightPool={4,14},From="Atlantis",Rarity="Common"},
["Atlantean Anchovy"]={Price=40,WeightPool={2,8},From="Atlantis",Rarity="Common"},
["Oracle Minnow"]={Price=50,WeightPool={2,7},From="Atlantis",Rarity="Common"},
["Poseidon's Perch"]={Price=70,WeightPool={10,25},From="Atlantis",Rarity="Common"},
["Marble Maiden"]={Price=120,WeightPool={15,35},From="Atlantis",Rarity="Uncommon"},
["Crystal Chorus"]={Price=160,WeightPool={25,50},From="Atlantis",Rarity="Uncommon"},
["Helios Ray"]={Price=180,WeightPool={30,60},From="Atlantis",Rarity="Unusual"},
["Philosopher's Fish"]={Price=300,WeightPool={35,70},From="Atlantis",Rarity="Unusual"},
["Atlantean Guardian"]={Price=250,WeightPool={40,80},From="Atlantis",Rarity="Unusual"},
["Triton's Herald"]={Price=500,WeightPool={100,200},From="Atlantis",Rarity="Rare"},
["Twilight Glowfish"]={Price=650,WeightPool={150,300},From="Atlantis",Rarity="Rare"},
["Atlantean Alchemist"]={Price=800,WeightPool={200,400},From="Atlantis",Rarity="Rare"},
["Deep Crownfish"]={Price=2000,WeightPool={500,1000},From="Atlantis",Rarity="Legendary"},
["Celestial Koi"]={Price=8000,WeightPool={5000,10000},From="Atlantis",Rarity="Mythical"},
["Column Crawler"]={Price=55,WeightPool={5,12},From="Atlantis",Rarity="Common"},
["Atlantean Sardine"]={Price=35,WeightPool={3,10},From="Atlantis",Rarity="Common"},
["Neptune's Nibbler"]={Price=45,WeightPool={5,15},From="Atlantis",Rarity="Common"},
["Aqua Scribe"]={Price=60,WeightPool={4,11},From="Atlantis",Rarity="Common"},
["Temple Drifter"]={Price=170,WeightPool={25,55},From="Atlantis",Rarity="Uncommon"},
["Mosaic Swimmer"]={Price=150,WeightPool={20,40},From="Atlantis",Rarity="Uncommon"},
["Echo Fisher"]={Price=190,WeightPool={30,65},From="Atlantis",Rarity="Uncommon"},
["Oracle's Eye"]={Price=350,WeightPool={45,90},From="Atlantis",Rarity="Unusual"},
["Siren Singer"]={Price=380,WeightPool={50,95},From="Atlantis",Rarity="Unusual"},
["Chronos Deep Swimmer"]={Price=400,WeightPool={55,100},From="Atlantis",Rarity="Unusual"},
["Voidscale Guppy"]={Price=650,WeightPool={150,300},From="Atlantis",Rarity="Rare"},
["Starlit Weaver"]={Price=800,WeightPool={200,400},From="Atlantis",Rarity="Rare"},
["Mage Marlin"]={Price=2500,WeightPool={1000,2000},From="Atlantis",Rarity="Legendary"},
["King Jellyfish"]={Price=3500,WeightPool={3000,5000},From="Atlantis",Rarity="Mythical"},
["Shadowfang Snapper"]={Price=200,WeightPool={20,50},From="Atlantis",Rarity="Uncommon"},
["Tentacled Horror"]={Price=300,WeightPool={50,120},From="Atlantis",Rarity="Uncommon"},
["Tentacle Eel"]={Price=450,WeightPool={100,200},From="Atlantis",Rarity="Unusual"},
["Deep One"]={Price=900,WeightPool={200,450},From="Atlantis",Rarity="Rare"},
["Eldritch Horror"]={Price=1200,WeightPool={400,800},From="Atlantis",Rarity="Rare"},
["Kraken's Herald"]={Price=3000,WeightPool={2500,5000},From="Atlantis",Rarity="Legendary"},
["Abyssal King"]={Price=4000,WeightPool={3000,6000},From="Atlantis",Rarity="Legendary"},
["Void Emperor"]={Price=6000,WeightPool={7000,12000},From="Atlantis",Rarity="Mythical"},
["Abyssal Devourer"]={Price=8000,WeightPool={12000,24000},From="Atlantis",Rarity="Mythical"},
["The Kraken"]={Price=20000,WeightPool={35000,70000},From="Atlantis",Rarity="Exotic"},
["Ancient Kraken"]={Price=50000,WeightPool={100000,200000},From="Atlantis",Rarity="Secret"},
["Orca"]={Price=12000,WeightPool={10000,15000},From="Ocean",Rarity="Exotic"},
["Ancient Orca"]={Price=15000,WeightPool={20000,25000},From="Ocean",Rarity="Secret"},
["Blue Whale"]={Price=30000,WeightPool={1300000,3000000},From="Ocean",Rarity="Exotic"},
["Moby"]={Price=75000,WeightPool={900000,2000000},From="Ocean",Rarity="Secret"},
["Titanic Black Seadevil"]={Price=45,WeightPool={55,105},From="Abyssal Zenith",Rarity="Common"},
["Leviathan Humpback Anglerfish"]={Price=40,WeightPool={35,80},From="Abyssal Zenith",Rarity="Common"},
["Abyssal Bearded Seadevil"]={Price=120,WeightPool={180,400},From="Abyssal Zenith",Rarity="Uncommon"},
["Colossal Saccopharynx"]={Price=100,WeightPool={800,2000},From="Abyssal Zenith",Rarity="Uncommon"},
["Radiant Triplewart Seadevil"]={Price=600,WeightPool={100,210},From="Abyssal Zenith",Rarity="Unusual"},
["Deeplight Footballfish"]={Price=1000,WeightPool={175,400},From="Abyssal Zenith",Rarity="Rare"},
["Voidglow Ghostfish"]={Price=7500,WeightPool={8000,23000},From="Abyssal Zenith",Rarity="Legendary"},
["Infant Giant Seadevil"]={Price=5000,WeightPool={6000,17000},From="Abyssal Zenith",Rarity="Legendary"},
["Giant Seadevil"]={Price=9000,WeightPool={20000,50000},From="Abyssal Zenith",Rarity="Mythical"},
["Quartzfin Queenfish"]={Price=300,WeightPool={180,400},From="Calm Zone",Rarity="Common"},
["Diamond Discus"]={Price=1200,WeightPool={800,1750},From="Calm Zone",Rarity="Uncommon"},
["Emerald Elephantnose"]={Price=1000,WeightPool={600,1600},From="Calm Zone",Rarity="Uncommon"},
["Sapphire Stargazer"]={Price=1300,WeightPool={500,1400},From="Calm Zone",Rarity="Unusual"},
["Ruby Rasbora"]={Price=1400,WeightPool={395,1000},From="Calm Zone",Rarity="Rare"},
["Prismatic Parrotfish"]={Price=1500,WeightPool={80,240},From="Calm Zone",Rarity="Rare"},
["Crystal Corydoras"]={Price=3000,WeightPool={1500,4000},From="Calm Zone",Rarity="Legendary"},
["Shimmering Silverside"]={Price=7800,WeightPool={250,700},From="Calm Zone",Rarity="Mythical"},
["Inferno Hide"]={Price=50,WeightPool={30,80},From="Volcanic Vents",Rarity="Common"},
["Hellfire Haddock"]={Price=50,WeightPool={25,60},From="Volcanic Vents",Rarity="Common"},
["Embertail Eel"]={Price=130,WeightPool={18,40},From="Volcanic Vents",Rarity="Uncommon"},
["Infernal Iguanafish"]={Price=120,WeightPool={8,20},From="Volcanic Vents",Rarity="Uncommon"},
["Smoldering Stingray"]={Price=900,WeightPool={80,170},From="Volcanic Vents",Rarity="Unusual"},
["Pyrite Pufferfish"]={Price=1100,WeightPool={75,190},From="Volcanic Vents",Rarity="Rare"},
["Molten Moray"]={Price=1300,WeightPool={80,230},From="Volcanic Vents",Rarity="Rare"},
["Scalding Swordfish"]={Price=4000,WeightPool={10000,25000},From="Volcanic Vents",Rarity="Legendary"},
["Blisterback Blenny"]={Price=6300,WeightPool={10000,28000},From="Volcanic Vents",Rarity="Mythical"},
["Hydra Haddock"]={Price=400,WeightPool={210,470},From="Veil of the Forsaken",Rarity="Common"},
["Serpent Surgeonfish"]={Price=1250,WeightPool={850,2100},From="Veil of the Forsaken",Rarity="Uncommon"},
["Kraken Koi"]={Price=1100,WeightPool={1000,2800},From="Veil of the Forsaken",Rarity="Uncommon"},
["Gorgon Grouper"]={Price=1500,WeightPool={600,1650},From="Veil of the Forsaken",Rarity="Unusual"},
["Cyclone Scorpionfish"]={Price=1800,WeightPool={460,1200},From="Veil of the Forsaken",Rarity="Rare"},
["Siren Sculpin"]={Price=4000,WeightPool={900,2500},From="Veil of the Forsaken",Rarity="Rare"},
["Typhoon Tailfin"]={Price=9000,WeightPool={12000,34000},From="Veil of the Forsaken",Rarity="Legendary"},
["Twilight Tentaclefish"]={Price=13000,WeightPool={2800,7500},From="Veil of the Forsaken",Rarity="Mythical"},
["Baby Pond Emperor"]={Price=230,WeightPool={5,20},From="Ocean",Rarity="Mythical"},
}

-- A single coordinator owns navigation, quest work and purchase requests.
-- Public integration references and limits are documented in fisch_automation_notes.md.
local function createDirector(ctx)
    local D = {status = "Scan to load game data", shopStatus = "No purchase pending",
        target = nil, targetFish = nil, catalogue = {}, reserve = 500,
        modes = { autoBest=false, autoSail=false, autoBuy=false},
        pending = nil, keys = {}, lastScan = -100, lastBuy = -100, halted = false, generation = 0,
        diagnostics = {}}
    local RS, player, world = ctx.storage, ctx.player, ctx.workspace
    local fishData, rodData, itemData = {}, {}, {}
    local loaded, scanBusy = false, false
    local snapshotUsed=false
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
            {root=at(RS,"Link","shared","modules","library"),path="Link.shared.modules.library."..name},
            {root=at(RS,"Link","modules","library"),path="Link.modules.library."..name},
        }
        local errors={}
        for _,candidate in ipairs(candidates) do
            local module=candidate.root and (candidate.root:FindFirstChild(name) or candidate.root:FindFirstChild(name:sub(1,1):upper()..name:sub(2)))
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
        if not equipped then
            local character=player.Character
            local tool=character and character:FindFirstChildWhichIsA("Tool")
            equipped=tool and tool.Name
        end
        local data = equipped and rodData[equipped]
        if not data then
            -- Known capacities allow planning when the executor cannot load rod modules.
            return ({["Flimsy Rod"]=10.4,["Carbon Rod"]=600,["Steady Rod"]=100000,["Trident Rod"]=6000})[equipped]
        end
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
        D.status="Scanning fish and equipment data"
        task.spawn(function()
            local ok, err=pcall(function()
                playerData()
                if not loaded then
                    -- Require only known game-owned data modules, never downloaded scripts.
                    fishData=library("fish"); rodData=library("rods"); itemData=library("items")
                    snapshotUsed=next(fishData)==nil and type(ctx.fallbackFish)=="table" and next(ctx.fallbackFish)~=nil
                    if snapshotUsed then fishData=ctx.fallbackFish end
                    loaded=next(fishData)~=nil
                end
                refreshCatalogue()
                if not D.halted then
                    local missing={}
                    if next(fishData)==nil then missing[#missing+1]="fish" end
                    if next(rodData)==nil then missing[#missing+1]="rods" end
                    D.status=loaded and (snapshotUsed and "Historical fish data · live modules inaccessible" or "Fish data loaded")
                        or "Could not load "..table.concat(missing,", ").." data · F10 for exact error"
                    if loaded and next(rodData)==nil then D.status=D.status.." · rods data unavailable" end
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
            if D.modes.autoBest then ctx.fish(true) end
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
    function D.toggle(name,on)
        if D.modes[name]==nil or D.halted then return end
        D.modes[name]=on==true
        if name=="autoSail" and not on then D.release() end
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
        if (D.modes.autoBest or D.modes.autoBuy) and os.clock()-D.lastScan>15 then D.scan();return end
        if not loaded then
            return
        end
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
    function D.navigate(waypoint)
        if D.halted or not waypoint or not waypoint.position then return false end
        D.modes.autoSail=true
        return beginTrip({name=waypoint.name,position=waypoint.position})
    end
    D.balance=balance
    D.testing={number=number,normal=normal,chooseRod=chooseRod,rodScore=rodScore,habitatMatches=habitatMatches}
    return D
end

local function createExplorer(ctx)
    local E={esp=false,connections={},markers={},pins={},waypoint=nil,lastEvent="No sightings detected",status="Map ready"}
    local mapGui, panel, canvas, hud, pointer, playerPin, eventLabel, selectedLabel, locationList
    local listButtons={}
    local centerX,centerZ=0,0
    local viewport,mapCamera,mapWorld,mapScale
    local uiScale=0.78
    local geometry={}
    local geometryCount=0
    local extent=2000
    local restoreButton, gesture, resizeGesture
    local terrainTiles={}
    local terrainIndex=0
    local terrainParameters
    local function updateCamera()
        if not mapCamera then return end
        local height=extent*(266/318)
        local distance=height/math.tan(math.rad(20))
        mapCamera.CFrame=CFrame.lookAt(Vector3.new(centerX,130+distance,centerZ),Vector3.new(centerX,130,centerZ),Vector3.new(0,0,-1))
        terrainIndex=0
        for _,tile in ipairs(terrainTiles) do tile:Destroy() end
        terrainTiles={}
    end
    local markerPart, scanQueue, scanIndex, scanBusy=nil,{},1,false
    local islands={
        {"Moosewood",350,135,250},{"Roslit Bay",-1450,135,750},
        {"Sunstone Island",-913,138,-1133},{"Terrapin Island",-193,135,1951},
        {"Snowcap Island",2608,135,2436},{"Mushgrove Swamp",2434,132,-692},
        {"Forsaken Shores",-2491,133,1561},{"Ancient Isle",6056,195,276},
        {"Statue of Sovereignty",21,159,-1039},{"Northern Expedition",-1701,188,3945},
    }
    local records={}
    local function normalize(value) return tostring(value or ""):lower():gsub("[^%w]","") end
    local function addRecord(name,position,kind,instance)
        if not position then return end
        local key=kind..":"..name
        records[key]={name=name,position=position,kind=kind,instance=instance}
    end
    for _,entry in ipairs(islands) do addRecord(entry[1],Vector3.new(entry[2],entry[3],entry[4]),"Island") end
    local function object(class,parent,properties)
        local instance=Instance.new(class)
        for key,value in pairs(properties) do instance[key]=value end
        instance.Parent=parent
        return instance
    end
    local function connect(signal,callback)
        E.connections[#E.connections+1]=signal:Connect(callback)
    end
    local function terrainStep()
        local terrain=ctx.workspace:FindFirstChildOfClass("Terrain")
        if not mapWorld or not terrain or terrainIndex>=1360 then return end
        if not terrainParameters then
            terrainParameters=RaycastParams.new()
            terrainParameters.FilterType=Enum.RaycastFilterType.Include
            terrainParameters.FilterDescendantsInstances={terrain}
            terrainParameters.IgnoreWater=false
        end
        local width=extent*2/40
        local depth=extent*2*(266/318)/34
        for _=1,16 do
            if terrainIndex>=1360 then break end
            local column,row=terrainIndex%40,math.floor(terrainIndex/40)
            terrainIndex=terrainIndex+1
            local x=centerX-extent+(column+0.5)*width
            local z=centerZ-extent*(266/318)+(row+0.5)*depth
            local hit=ctx.workspace:Raycast(Vector3.new(x,2500,z),Vector3.new(0,-2800,0),terrainParameters)
            if hit and hit.Material~=Enum.Material.Water then
                local tile=object("Part",mapWorld,{Anchored=true,CanCollide=false,
                    Size=Vector3.new(width,2,depth),Position=hit.Position,
                    Color=terrain:GetMaterialColor(hit.Material),Material=Enum.Material.SmoothPlastic})
                terrainTiles[#terrainTiles+1]=tile
            end
        end
    end
    local function label(parent,text,position,size)
        return object("TextLabel",parent,{Text=text,Position=position,Size=size,
            BackgroundTransparency=1,TextColor3=Color3.fromRGB(235,244,245),
            TextSize=12,Font=Enum.Font.Gotham,TextWrapped=true})
    end
    local function button(parent,text,position,size,callback)
        local b=object("TextButton",parent,{Text=text,Position=position,Size=size,
            BackgroundColor3=Color3.fromRGB(38,57,65),BorderSizePixel=0,
            TextColor3=Color3.fromRGB(235,244,245),Font=Enum.Font.Gotham,TextSize=12})
        connect(b.Activated,callback)
        return b
    end
    function E.clearWaypoint()
        E.waypoint=nil
        if markerPart then markerPart:Destroy();markerPart=nil end
    end
    function E.mark(record)
        if not record then return end
        E.clearWaypoint()
        E.waypoint={name=record.name,position=record.position,kind=record.kind}
        markerPart=object("Part",ctx.workspace,{Name="FischNavigationMarker",Size=Vector3.new(1,1,1),
            Anchored=true,CanCollide=false,CanTouch=false,CanQuery=false,Transparency=1,Position=record.position})
        local billboard=object("BillboardGui",markerPart,{Size=UDim2.fromOffset(200,45),AlwaysOnTop=true,
            Adornee=markerPart,StudsOffset=Vector3.new(0,12,0)})
        label(billboard,"◆ "..record.name,UDim2.fromScale(0,0),UDim2.fromScale(1,1))
        E.status="Marked "..record.name
    end
    function E.teleport()
        if not E.waypoint then E.status="Select a map destination first";return false end
        local character=ctx.player.Character
        local root=ctx.root()
        local humanoid=character and character:FindFirstChildOfClass("Humanoid")
        if not root or not humanoid or humanoid.Health<=0 then E.status="Waiting for your character";return false end
        local target=E.waypoint.position
        local ok,err=pcall(function()
            local parameters=RaycastParams.new()
            parameters.FilterType=Enum.RaycastFilterType.Exclude
            parameters.FilterDescendantsInstances={character,markerPart}
            parameters.IgnoreWater=false
            local hit=ctx.workspace:Raycast(target+Vector3.new(0,100,0),Vector3.new(0,-220,0),parameters)
            if hit then target=hit.Position end
            ctx.stopTravel()
            humanoid.Sit=false
            task.wait(0.15)
            if not root.Parent then error("Character changed during teleport") end
            root.AssemblyLinearVelocity=Vector3.new(0,0,0)
            root.AssemblyAngularVelocity=Vector3.new(0,0,0)
            root.CFrame=CFrame.new(target+Vector3.new(0,5,0))
        end)
        E.status=ok and ("Moved to "..E.waypoint.name) or ("Teleport failed: "..tostring(err))
        return ok
    end
    local function resolveSighting(species,area)
        local wantedSpecies,wantedArea=normalize(species),normalize(area)
        local found
        for _,record in pairs(records) do
            if normalize(record.name)==wantedSpecies then return record end
            if normalize(record.name)==wantedArea then found=record end
        end
        return found
    end
    local seenAnnouncements={}
    function E.readAnnouncement(text)
        text=tostring(text):gsub("<[^>]+>","")
        local species,area=text:match("[Aa]n?%s+(.+)%s+has been spotted in%s+(.+)")
        if not species then return end
        area=area:gsub("!.*$",""):gsub("%s+$","")
        local key=species..":"..area
        if seenAnnouncements[key] then return end
        E.lastEvent=species.." · "..area
        E.sighting={species=species,area=area,at=os.clock()}
        seenAnnouncements[key]=true
        E.status="Sighting detected · Track latest to set a marker"
    end
    function E.trackSighting()
        if not E.sighting then E.status="Waiting for a spotted-fish announcement";return end
        local record=resolveSighting(E.sighting.species,E.sighting.area)
        if record then E.mark(record)
        else E.status="Sighting area is not loaded · "..E.sighting.area end
    end
    local watchedText=setmetatable({},{__mode="k"})
    local watchedCount=0
    local function consider(node)
        if node:IsA("TextLabel") or node:IsA("TextButton") then
            if not node:IsDescendantOf(mapGui) then
                if ctx.shown(node) then E.readAnnouncement(node.Text) end
                if not watchedText[node] and watchedCount<300 then
                    watchedText[node]=true;watchedCount=watchedCount+1
                    connect(node:GetPropertyChangedSignal("Text"),function()
                        if ctx.shown(node) then E.readAnnouncement(node.Text) end
                    end)
                end
            end
            return
        end
        if not node:IsA("Model") and not node:IsA("BasePart") then return end
        if ctx.player.Character and node:IsDescendantOf(ctx.player.Character) then return end
        if mapWorld and node:IsA("BasePart") and node.Anchored and (node.Transparency or 0)<0.95
            and node.CanCollide and node.Size.Magnitude>12 then
            local old=geometry[node]
            if old then old.CFrame=node.CFrame
            elseif geometryCount<1600 then
                local ok,copy=pcall(function() return node:Clone() end)
                if ok and copy then
                    for _,child in ipairs(copy:GetChildren()) do
                        if not child:IsA("DataModelMesh") and not child:IsA("Decal") and not child:IsA("Texture") and not child:IsA("SurfaceAppearance") then child:Destroy() end
                    end
                    copy.Anchored=true;copy.CanCollide=false;copy.CanTouch=false;copy.CanQuery=false
                    copy.Parent=mapWorld
                    geometry[node]=copy;geometryCount=geometryCount+1
                end
            end
        end
        local name=normalize(node.Name)
        local kind
        local displayName=tostring(node.Name):lower()
        if (displayName:match("%f[%a]rod$") or displayName:match("%f[%a]rods$"))
            and not name:find("message",1,true) and not name:find("crafting",1,true) then kind="Rod" end
        for _,word in ipairs({"relic","baitcrate","treasurechest","fishradar","divinggear"}) do
            if name:find(word,1,true) then kind="Item" end
        end
        for _,entry in ipairs(islands) do if name==normalize(entry[1]) then kind="Island" end end
        if node:IsA("Model") and node.Parent and normalize(node.Parent.Name)=="islands" then kind="Island" end
        if E.sighting and (name==normalize(E.sighting.species) or name==normalize(E.sighting.area)) then kind="Sighting" end
        if not kind then return end
        local part=node:IsA("BasePart") and node or node.PrimaryPart or node:FindFirstChildWhichIsA("BasePart",true)
        if part then addRecord(node.Name,part.Position,kind,part) end
    end
    function E.startScan()
        if scanBusy then return end
        for original,copy in pairs(geometry) do
            if not original.Parent then copy:Destroy();geometry[original]=nil;geometryCount=geometryCount-1 end
        end
        for key,record in pairs(records) do if record.instance and not record.instance.Parent then records[key]=nil end end
        scanQueue={ctx.workspace,ctx.player:FindFirstChildOfClass("PlayerGui")}
        scanIndex=1;scanBusy=true
    end
    local function scanStep()
        if not scanBusy then return end
        local stop=math.min(scanIndex+80,6000)
        while scanIndex<=#scanQueue and scanIndex<=stop do
            local node=scanQueue[scanIndex];scanIndex=scanIndex+1
            if node and node~=mapGui and node~=ctx.gui() then
                consider(node)
                for _,child in ipairs(node:GetChildren()) do
                    if #scanQueue>=6000 then break end
                    scanQueue[#scanQueue+1]=child
                end
            end
        end
        if scanIndex>#scanQueue or scanIndex>6000 then scanBusy=false end
    end
    local function pinPosition(position)
        return UDim2.fromScale(0.5+(position.X-centerX)/(extent*2),0.5+(position.Z-centerZ)/(extent*2*(266/318)))
    end
    function E.setVisible(visible)
        if panel then panel.Visible=visible end
        if restoreButton then restoreButton.Visible=not visible end
        gesture=nil;resizeGesture=nil
    end
    function E.zoom(factor,x,y)
        x,y=x or 0.5,y or 0.5
        local previous=extent
        extent=math.max(250,math.min(64000,extent*factor))
        centerX=centerX+(x-0.5)*(previous-extent)*2
        centerZ=centerZ+(y-0.5)*(previous-extent)*2*(266/318)
        updateCamera()
    end
    local function refreshPins()
        local count=0
        local sorted={}
        for key,record in pairs(records) do sorted[#sorted+1]={key=key,record=record} end
        table.sort(sorted,function(a,b)
            if a.record.kind~=b.record.kind then return a.record.kind=="Island" or (b.record.kind~="Island" and a.record.kind<b.record.kind) end
            return a.record.name<b.record.name
        end)
        for _,entry in ipairs(sorted) do
            local key,record=entry.key,entry.record
            if count>=100 then break end
            count=count+1
            local pin=E.pins[key]
            if not pin then
                pin=button(canvas,"",UDim2.fromScale(0,0),UDim2.fromOffset(16,18),function() E.mark(records[key]) end)
                pin.AnchorPoint=Vector2.new(0.5,0.5)
                object("UICorner",pin,{CornerRadius=UDim.new(1,0)})
                connect(pin.MouseEnter,function() if selectedLabel then selectedLabel.Text=record.name.." · "..record.kind end end)
                E.pins[key]=pin
            end
            pin.Text=record.kind=="Sighting" and "!" or "◆"
            pin.BackgroundTransparency=1
            pin.TextColor3=record.kind=="Island" and Color3.fromRGB(200,230,245) or Color3.fromRGB(255,196,90)
            pin.Position=pinPosition(record.position)
            pin.Visible=record.kind~="Item" and math.abs(record.position.X-centerX)<extent and math.abs(record.position.Z-centerZ)<extent*(266/318)
            if locationList then
                local item=listButtons[key]
                if not item then
                    item=button(locationList,record.name,UDim2.fromOffset(0,0),UDim2.new(1,-6,0,34),function() E.mark(records[key]) end)
                    item.TextTruncate=Enum.TextTruncate.AtEnd
                    item.TextXAlignment=Enum.TextXAlignment.Left
                    item.TextSize=11
                    listButtons[key]=item
                end
                item.Position=UDim2.fromOffset(0,(count-1)*38)
                item.Text="  "..record.name
            end
        end
        if locationList then locationList.CanvasSize=UDim2.fromOffset(0,count*38) end
        for key,pin in pairs(E.pins) do if not records[key] then pin:Destroy();E.pins[key]=nil end end
        for key,item in pairs(listButtons) do if not records[key] then item:Destroy();listButtons[key]=nil end end
    end
    function E.mount()
        if mapGui then return end
        local parent=ctx.gui() and ctx.gui().Parent
        if not parent then return end
        mapGui=object("ScreenGui",parent,{Name="FischExplorer",ResetOnSpawn=false,DisplayOrder=10000,IgnoreGuiInset=false})
        panel=object("Frame",mapGui,{Size=UDim2.fromOffset(520,458),AnchorPoint=Vector2.new(0,0),
            Position=UDim2.fromOffset(12,12),BackgroundColor3=Color3.fromRGB(19,31,43),BorderSizePixel=0})
        panel.Name="AtlasPanel"
        object("UICorner",panel,{CornerRadius=UDim.new(0,14)})
        mapScale=object("UIScale",panel,{Scale=uiScale})
        local function resize()
            local camera=ctx.workspace.CurrentCamera
            if camera then
                mapScale.Scale=math.min(uiScale,(camera.ViewportSize.X-24)/520,(camera.ViewportSize.Y-24)/458)
                panel.Position=UDim2.fromOffset(math.max(12,math.min(panel.Position.X.Offset,camera.ViewportSize.X-520*mapScale.Scale-12)),math.max(12,math.min(panel.Position.Y.Offset,camera.ViewportSize.Y-458*mapScale.Scale-12)))
            end
        end
        E.resize=function(value) uiScale=math.max(0.55,math.min(1.3,value));resize() end
        resize()
        local initialCamera=ctx.workspace.CurrentCamera
        if initialCamera then panel.Position=UDim2.fromOffset(math.max(12,initialCamera.ViewportSize.X-520*mapScale.Scale-12),math.max(12,initialCamera.ViewportSize.Y-458*mapScale.Scale-12)) end
        restoreButton=button(mapGui,"Open map [M]",UDim2.new(1,-142,1,-48),UDim2.fromOffset(130,34),function() E.setVisible(true) end)
        restoreButton.Name="OpenAtlas";restoreButton.Visible=false
        local title=label(panel,"FISCH ATLAS",UDim2.fromOffset(16,6),UDim2.fromOffset(200,32))
        title.TextSize=18;title.Font=Enum.Font.GothamBold;title.TextXAlignment=Enum.TextXAlignment.Left
        label(panel,"M · hide map",UDim2.fromOffset(345,10),UDim2.fromOffset(110,24))
        local smaller=button(panel,"UI −",UDim2.fromOffset(235,10),UDim2.fromOffset(45,26),function() E.resize(uiScale-0.1) end)
        smaller.Name="MapSmaller"
        local larger=button(panel,"UI +",UDim2.fromOffset(287,10),UDim2.fromOffset(45,26),function() E.resize(uiScale+0.1) end)
        larger.Name="MapLarger"
        button(panel,"−",UDim2.fromOffset(474,10),UDim2.fromOffset(30,26),function() E.setVisible(false) end)
        canvas=object("TextButton",panel,{Text="",AutoButtonColor=false,Size=UDim2.fromOffset(318,266),
            Position=UDim2.fromOffset(14,48),BackgroundColor3=Color3.fromRGB(13,39,54),BorderSizePixel=0,ClipsDescendants=true})
        object("UICorner",canvas,{CornerRadius=UDim.new(0,10)})
        viewport=object("ViewportFrame",canvas,{Name="LiveWorldMap",Size=UDim2.fromScale(1,1),
            BackgroundColor3=Color3.fromRGB(13,50,73),BorderSizePixel=0,
            Ambient=Color3.fromRGB(190,200,210),LightColor=Color3.fromRGB(255,246,223),LightDirection=Vector3.new(-1,-3,-1)})
        mapWorld=object("WorldModel",viewport,{Name="LoadedGeometry"})
        mapCamera=object("Camera",viewport,{FieldOfView=40})
        viewport.CurrentCamera=mapCamera
        local initialRoot=ctx.root()
        if initialRoot then centerX,centerZ=initialRoot.Position.X,initialRoot.Position.Z end
        if CFrame and CFrame.lookAt then updateCamera() end
        locationList=object("ScrollingFrame",panel,{Size=UDim2.fromOffset(160,266),Position=UDim2.fromOffset(346,48),
            BackgroundTransparency=1,BorderSizePixel=0,ScrollBarThickness=3,CanvasSize=UDim2.fromOffset(0,0)})
        label(canvas,"N",UDim2.fromOffset(150,2),UDim2.fromOffset(24,18))
        button(canvas,"+",UDim2.fromOffset(4,4),UDim2.fromOffset(22,22),function() E.zoom(0.5);refreshPins() end)
        button(canvas,"−",UDim2.fromOffset(30,4),UDim2.fromOffset(22,22),function() E.zoom(2);refreshPins() end)
        button(canvas,"Find me",UDim2.fromOffset(235,6),UDim2.fromOffset(76,24),function()
            local root=ctx.root();if root then centerX,centerZ=root.Position.X,root.Position.Z;updateCamera();refreshPins() end
        end)
        connect(canvas.InputBegan,function(input)
            if input.UserInputType==Enum.UserInputType.MouseButton1 or input.UserInputType==Enum.UserInputType.MouseButton2 or input.UserInputType==Enum.UserInputType.MouseButton3 or input.UserInputType==Enum.UserInputType.Touch then
                gesture={input=input,start=input.Position,x=centerX,z=centerZ,moved=false}
            end
        end)
        connect(canvas.InputChanged,function(input)
            if input.UserInputType==Enum.UserInputType.MouseWheel then
                local cursor=ctx.inputService:GetMouseLocation()
                E.zoom(input.Position.Z>0 and 0.8 or 1.25,(cursor.X-canvas.AbsolutePosition.X)/canvas.AbsoluteSize.X,(cursor.Y-canvas.AbsolutePosition.Y)/canvas.AbsoluteSize.Y)
                refreshPins()
            end
        end)
        local grip=button(panel,"◢",UDim2.fromOffset(490,435),UDim2.fromOffset(27,21),function() end)
        grip.Name="AtlasResizeGrip"
        connect(grip.InputBegan,function(input)
            if input.UserInputType==Enum.UserInputType.MouseButton1 or input.UserInputType==Enum.UserInputType.Touch then resizeGesture={input=input,start=input.Position,scale=mapScale.Scale};gesture=nil end
        end)
        connect(title.InputBegan,function(input)
            if input.UserInputType==Enum.UserInputType.MouseButton1 or input.UserInputType==Enum.UserInputType.Touch then
                gesture={input=input,start=input.Position,panel=true,x=panel.Position.X.Offset,y=panel.Position.Y.Offset}
            end
        end)
        title.Active=true
        connect(ctx.inputService.InputChanged,function(input)
            if input.UserInputType~=Enum.UserInputType.MouseMovement and input.UserInputType~=Enum.UserInputType.Touch then return end
            if resizeGesture then
                local dx=input.Position.X-resizeGesture.start.X
                local dy=input.Position.Y-resizeGesture.start.Y
                E.resize(resizeGesture.scale+math.max(dx/520,dy/458))
            elseif gesture then
                local dx=input.Position.X-gesture.start.X
                local dy=input.Position.Y-gesture.start.Y
                if math.abs(dx)+math.abs(dy)>5 then gesture.moved=true end
                if gesture.panel then panel.Position=UDim2.fromOffset(math.max(0,gesture.x+dx),math.max(0,gesture.y+dy))
                elseif gesture.moved then
                    centerX=gesture.x-dx/canvas.AbsoluteSize.X*extent*2
                    centerZ=gesture.z-dy/canvas.AbsoluteSize.Y*extent*2*(266/318)
                    updateCamera();refreshPins()
                end
            end
        end)
        connect(ctx.inputService.InputEnded,function(input)
            if resizeGesture and (input==resizeGesture.input or input.UserInputType==resizeGesture.input.UserInputType) then resizeGesture=nil end
            if not gesture or (input~=gesture.input and input.UserInputType~=gesture.input.UserInputType) then return end
            if not gesture.panel and not gesture.moved and (input.UserInputType==Enum.UserInputType.MouseButton1 or input.UserInputType==Enum.UserInputType.Touch) then
                local x=(input.Position.X-canvas.AbsolutePosition.X)/canvas.AbsoluteSize.X
                local z=(input.Position.Y-canvas.AbsolutePosition.Y)/canvas.AbsoluteSize.Y
                E.mark({name="Custom waypoint",position=Vector3.new(centerX+(x-0.5)*extent*2,130,centerZ+(z-0.5)*extent*2*(266/318)),kind="Waypoint"})
            end
            gesture=nil
        end)
        connect(ctx.inputService.WindowFocusReleased,function() gesture=nil;resizeGesture=nil end)
        playerPin=label(canvas,"▲ YOU",UDim2.fromScale(0.5,0.5),UDim2.fromOffset(45,18))
        playerPin.Name="PlayerLocation"
        playerPin.AnchorPoint=Vector2.new(0.5,0.5);playerPin.ZIndex=10
        playerPin.TextColor3=Color3.fromRGB(108,255,201);playerPin.Font=Enum.Font.GothamBold
        selectedLabel=label(panel,"Click the map or choose a destination",UDim2.fromOffset(16,320),UDim2.fromOffset(488,28))
        selectedLabel.TextXAlignment=Enum.TextXAlignment.Left
        local teleport=button(panel,"Teleport",UDim2.fromOffset(14,354),UDim2.fromOffset(150,36),E.teleport)
        teleport.Name="TeleportToWaypoint";teleport.BackgroundColor3=Color3.fromRGB(29,134,116)
        button(panel,"Sail",UDim2.fromOffset(174,354),UDim2.fromOffset(106,36),function()
            if E.waypoint then ctx.navigate(E.waypoint) else E.status="Click the map to place a waypoint" end
        end)
        button(panel,"Track sighting",UDim2.fromOffset(290,354),UDim2.fromOffset(126,36),E.trackSighting)
        button(panel,"Clear",UDim2.fromOffset(426,354),UDim2.fromOffset(80,36),E.clearWaypoint)
        eventLabel=label(panel,"",UDim2.fromOffset(16,398),UDim2.fromOffset(488,48))
        eventLabel.TextXAlignment=Enum.TextXAlignment.Left
        hud=label(mapGui,"",UDim2.new(0.5,-230,0,55),UDim2.fromOffset(460,40))
        hud.TextSize=15
        pointer=label(mapGui,"◆",UDim2.fromOffset(0,0),UDim2.fromOffset(120,40))
        pointer.AnchorPoint=Vector2.new(0.5,0.5);pointer.TextColor3=Color3.fromRGB(100,245,205)
        connect(ctx.inputService.InputBegan,function(input,processed)
            if not processed and input.KeyCode==Enum.KeyCode.M and not ctx.inputService:GetFocusedTextBox() then E.setVisible(not panel.Visible) end
        end)
        refreshPins();E.startScan()
        local playerGui=ctx.player:FindFirstChildOfClass("PlayerGui")
        if playerGui and playerGui.DescendantAdded then
            connect(playerGui.DescendantAdded,function(node)
                if node:IsA("TextLabel") or node:IsA("TextButton") then consider(node) end
            end)
        end
    end
    local lastRefresh,lastScan=0,-100
    function E.tick()
        E.mount()
        scanStep()
        if panel and panel.Visible then terrainStep() end
        if os.clock()-lastScan>8 then E.startScan();lastScan=os.clock() end
        if not mapGui or os.clock()-lastRefresh<0.3 then return end
        lastRefresh=os.clock()
        refreshPins()
        local age=E.sighting and (" · "..math.floor(os.clock()-E.sighting.at).."s ago") or ""
        eventLabel.Text=E.lastEvent..age.."\n"..E.status.." · loaded world geometry"
        local root=ctx.root()
        if root then
            local position=pinPosition(root.Position)
            playerPin.Position=UDim2.fromScale(math.max(0.05,math.min(0.95,position.X.Scale)),math.max(0.06,math.min(0.94,position.Y.Scale)))
        end
        if E.waypoint then selectedLabel.Text="◆ "..E.waypoint.name end
        hud.Visible=E.waypoint~=nil;pointer.Visible=false
        if E.waypoint and root then
            hud.Text=E.waypoint.name.." · "..math.floor((root.Position-E.waypoint.position).Magnitude).." studs"
            local camera=ctx.workspace.CurrentCamera
            if camera then
                local screen=camera:WorldToViewportPoint(E.waypoint.position)
                local viewport=camera.ViewportSize
                local x,y=screen.X,screen.Y
                if screen.Z<0 then x=viewport.X-x;y=viewport.Y-y end
                pointer.Position=UDim2.fromOffset(math.clamp(x,65,viewport.X-65),math.clamp(y,110,viewport.Y-65))
                pointer.Text=screen.Z<0 and "↶ Turn around" or "◆ Waypoint"
                pointer.Visible=true
            end
        end
        local total=0
        for key,record in pairs(records) do
            local existing=E.markers[key]
            local show=E.esp and record.kind~="Island" and record.instance and record.instance.Parent
                and root and (root.Position-record.position).Magnitude<6000 and total<60
            if show then
                total=total+1
                if not existing then
                    existing=object("BillboardGui",mapGui,{Adornee=record.instance,Size=UDim2.fromOffset(160,35),AlwaysOnTop=true,MaxDistance=6000})
                    label(existing,record.kind.." · "..record.name,UDim2.fromScale(0,0),UDim2.fromScale(1,1))
                    E.markers[key]=existing
                end
            elseif existing then existing:Destroy();E.markers[key]=nil end
        end
        for key,marker in pairs(E.markers) do
            if not records[key] then marker:Destroy();E.markers[key]=nil end
        end
    end
    function E.destroy()
        E.clearWaypoint()
        for _,connection in ipairs(E.connections) do connection:Disconnect() end
        if mapGui then mapGui:Destroy();mapGui=nil end
    end
    return E
end

local director = createDirector({
    storage=ReplicatedStorage, player=localPlayer, workspace=Workspace, input=VirtualInput, fallbackFish=bundledFish,
    alive=function() return state.alive end, root=rootPart, humanoid=humanoid, shown=isShown,
    gui=function() return state.gui end,
    busy=function() return state.stage=="casting" or state.stage=="waiting" or state.stage=="minigame" end,
    fish=function(on) if state.armed~=on then setArmed(on) end end,
})
local explorer=createExplorer({player=localPlayer,workspace=Workspace,root=rootPart,shown=isShown,
    gui=function() return state.gui end,inputService=UserInputService,stopTravel=function() director.stop() end,
    navigate=function(waypoint) return director.navigate(waypoint) end})
for _, row in ipairs({
    {"autoBest","Best Fish","B","Rank loaded surface fishing zones"},
    {"autoSail","Auto Sail","N","Board and pilot your spawned boat"},
    {"autoBuy","Auto Rod Upgrade","U","Buy affordable live stat upgrades"},
    {"findsEsp","Rod & Item ESP","T","Highlight nearby rods and useful items"},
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
        setText(ui.directorStatus, director.status)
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
	elseif key == "findsEsp" then
		explorer.esp=value;CFG[key]=value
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
    toggles("RODS, FISH & EXPLORATION", 6, 4)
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
    directButton("ScanData","Scan fish & equipment",GAP,inner/2-5,function() director.scan();explorer.startScan() end)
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
		local factor = math.min(0.85, vw/WIDTH, vh/(HEADER+ROW))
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
	explorer.destroy()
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

task.spawn(function()
    while state.alive do
        local ok,err=pcall(explorer.tick)
        if not ok then explorer.status="Map update failed: "..tostring(err);log(explorer.status) end
        task.wait(0.1)
    end
end)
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
	explorer = explorer,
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
