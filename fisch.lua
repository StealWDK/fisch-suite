-- fisch bench kit v3.0 -- one file, input-sim + merchant sell buttons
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

local VERSION = "3.0"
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
			remote:InvokeServer(unlua())
		elseif remote:IsA("RemoteEvent") then
			remote:FireServer(unlua())
		elseif type(remote.InvokeServer) == "function" then
			remote:InvokeServer()
		end
	end)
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

local function doSell(kind)
	local targets = sellTargets(kind)
	if #targets == 0 then
		state.lastError = "no sell remote found"
		notify("sell: no remote found")
		return false
	end
	local sent, lastErr = 0, nil
	for i = 1, #targets do
		local ok, err = sellInvoke(targets[i])
		if ok then sent = sent + 1 else lastErr = err end
	end
	if sent == 0 then
		state.lastError = "sell rejected: " .. tostring(lastErr)
		notify("sell: rejected")
		return false
	end
	state.lastError = ""
	state.sells = state.sells + 1
	state.lastSell = os.clock()
	notify(string.format("sold (%s) via %d remote%s", kind, sent, sent == 1 and "" or "s"))
	return true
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
local ROWS = {
	{ key = "autoFish", label = "Auto fish", hotkey = "F" },
	{ key = "autoShake", label = "Auto shake", hotkey = "G" },
	{ key = "equipRod", label = "Equip rod", hotkey = "H" },
	{ key = "bobberEsp", label = "Bobber ESP", hotkey = "J" },
	{ key = "speed", label = "Speed boost", hotkey = "K" },
}

local refreshRows, refreshUi, setArmed, setOption
local dragState = { active = false, offsetX = 0, offsetY = 0 }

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

local function refreshRows()
	local ui = state.ui
	if not ui then return end
	for i = 1, #ROWS do
		local row = ROWS[i]
		local btn = ui.rows[row.key]
		local sw = ui.switches and ui.switches[row.key]
		if btn then
			local on = CFG[row.key] and true or false
			if sw then
				sw.target = on and 1 or 0
				local trackColor = on and Color3.fromRGB(24, 58, 46) or Color3.fromRGB(22, 28, 37)
				if sw.track.BackgroundColor3 ~= trackColor then sw.track.BackgroundColor3 = trackColor end
				local strokeColor = on and Color3.fromRGB(58, 210, 140) or Color3.fromRGB(44, 56, 70)
				if sw.stroke.Color ~= strokeColor then sw.stroke.Color = strokeColor end
				local knobColor = on and Color3.fromRGB(120, 245, 180) or Color3.fromRGB(120, 134, 150)
				if sw.knob.BackgroundColor3 ~= knobColor then sw.knob.BackgroundColor3 = knobColor end
				if sw.state and sw.state.Text ~= (on and "ON" or "OFF") then
					sw.state.Text = on and "ON" or "OFF"
					sw.state.TextColor3 = on and Color3.fromRGB(120, 240, 180) or Color3.fromRGB(110, 124, 140)
				end
			end
			if btn.BackgroundColor3 ~= (on and Color3.fromRGB(15, 25, 30) or Color3.fromRGB(14, 18, 25)) then
				btn.BackgroundColor3 = on and Color3.fromRGB(15, 25, 30) or Color3.fromRGB(14, 18, 25)
			end
		end
	end
end

local function statText(v)
	v = tonumber(v) or 0
	if v >= 1000000 then return string.format("%.1fm", v / 1000000) end
	if v >= 10000 then return string.format("%.1fk", v / 1000) end
	return tostring(v)
end

function refreshUi(force)
	local ui = state.ui
	if not ui or not ui.gui then return end
	local stage = tostring(state.stage)
	if ui.stagePill and ui.stagePill.Text ~= stage then ui.stagePill.Text = stage end
	local armed = state.armed and "running" or "paused"
	if ui.armedLabel and ui.armedLabel.Text ~= armed then ui.armedLabel.Text = armed end
	if ui.dot then
		ui.dot.TextColor3 = state.armed and Color3.fromRGB(90, 235, 160) or Color3.fromRGB(110, 124, 140)
	end
	local vals = ui.statVals
	if vals then
		if vals.casts and vals.casts.Text ~= statText(state.casts) then vals.casts.Text = statText(state.casts) end
		if vals.catches and vals.catches.Text ~= statText(state.catches) then vals.catches.Text = statText(state.catches) end
		if vals.shakes and vals.shakes.Text ~= statText(state.shakes) then vals.shakes.Text = statText(state.shakes) end
		if vals.sells and vals.sells.Text ~= statText(state.sells) then vals.sells.Text = statText(state.sells) end
	end
	if ui.errLabel then
		local err = state.lastError ~= "" and state.lastError or "no errors"
		if ui.errLabel.Text ~= err then ui.errLabel.Text = err end
		ui.errLabel.TextColor3 = state.lastError ~= "" and Color3.fromRGB(255, 140, 140) or Color3.fromRGB(96, 110, 126)
	end
	if force then refreshRows() end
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
					task.wait(randRange(CFG.postCastDelayMin, CFG.postCastDelayMax))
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
		state.bobberAt = 0
		if value then updateEsp() else clearEsp() end
	elseif key == "speed" then
		CFG.speed = value
		applySpeed()
	end
	refreshRows()
	refreshUi(false)
end

local unload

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

	local C = {
		bg = Color3.fromRGB(10, 13, 18),
		card = Color3.fromRGB(14, 19, 26),
		row = Color3.fromRGB(14, 18, 25),
		rowOn = Color3.fromRGB(15, 26, 31),
		stroke = Color3.fromRGB(34, 46, 60),
		text = Color3.fromRGB(228, 238, 248),
		dim = Color3.fromRGB(122, 138, 156),
		accent = Color3.fromRGB(84, 214, 255),
		green = Color3.fromRGB(96, 236, 166),
		red = Color3.fromRGB(255, 118, 128),
	}

	local function corner(inst, r)
		local c = Instance.new("UICorner")
		c.CornerRadius = UDim.new(0, r)
		c.Parent = inst
		return c
	end
	local function strokeOn(inst, color, thickness, transparency)
		local s = Instance.new("UIStroke")
		s.Color = color
		s.Thickness = thickness or 1
		s.Transparency = transparency or 0
		s.Parent = inst
		return s
	end
	local function gradient(inst, from, to, rot)
		pcall(function()
			local g = Instance.new("UIGradient")
			g.Color = ColorSequence.new(from, to)
			g.Rotation = rot or 90
			g.Parent = inst
		end)
	end

	local panel = Instance.new("Frame")
	panel.Name = "Panel"
	panel.Size = UDim2.fromOffset(340, 448)
	panel.Position = UDim2.new(1, -18, 1, -18)
	panel.AnchorPoint = Vector2.new(1, 1)
	panel.BackgroundColor3 = C.bg
	panel.BackgroundTransparency = 0.03
	panel.BorderSizePixel = 0
	panel.ClipsDescendants = false
	panel.Parent = gui
	corner(panel, 14)
	strokeOn(panel, C.stroke, 1, 0.15)
	gradient(panel, Color3.fromRGB(16, 22, 30), Color3.fromRGB(8, 11, 15), 90)

	-- accent hairline along the top edge
	local accent = Instance.new("Frame")
	accent.Name = "Accent"
	accent.Size = UDim2.new(1, -28, 0, 2)
	accent.Position = UDim2.fromOffset(14, 0)
	accent.BackgroundColor3 = C.accent
	accent.BorderSizePixel = 0
	accent.ZIndex = 2
	accent.Parent = panel
	corner(accent, 2)
	gradient(accent, Color3.fromRGB(84, 214, 255), Color3.fromRGB(96, 236, 166), 0)

	-- logo tile
	local logo = Instance.new("Frame")
	logo.Name = "Logo"
	logo.Size = UDim2.fromOffset(26, 26)
	logo.Position = UDim2.fromOffset(14, 14)
	logo.BackgroundColor3 = Color3.fromRGB(22, 40, 52)
	logo.BorderSizePixel = 0
	logo.Parent = panel
	corner(logo, 8)
	strokeOn(logo, Color3.fromRGB(58, 150, 180), 1, 0.2)
	local logoText = Instance.new("TextLabel")
	logoText.Size = UDim2.fromScale(1, 1)
	logoText.BackgroundTransparency = 1
	logoText.Font = Enum.Font.GothamBold
	logoText.TextSize = 14
	logoText.TextColor3 = C.accent
	logoText.Text = "F"
	logoText.Parent = logo

	local title = Instance.new("TextLabel")
	title.Size = UDim2.fromOffset(180, 18)
	title.Position = UDim2.fromOffset(48, 12)
	title.BackgroundTransparency = 1
	title.Font = Enum.Font.GothamBold
	title.TextSize = 14
	title.TextXAlignment = Enum.TextXAlignment.Left
	title.TextColor3 = C.text
	title.Text = "FISCH BENCH"
	title.Parent = panel

	local sub = Instance.new("TextLabel")
	sub.Size = UDim2.fromOffset(180, 14)
	sub.Position = UDim2.fromOffset(48, 29)
	sub.BackgroundTransparency = 1
	sub.Font = Enum.Font.Gotham
	sub.TextSize = 9
	sub.TextXAlignment = Enum.TextXAlignment.Left
	sub.TextColor3 = C.dim
	sub.Text = "input macro suite"
	sub.Parent = panel

	local verPill = Instance.new("Frame")
	verPill.Size = UDim2.fromOffset(40, 18)
	verPill.Position = UDim2.fromOffset(222, 14)
	verPill.BackgroundColor3 = Color3.fromRGB(18, 30, 40)
	verPill.BorderSizePixel = 0
	verPill.Parent = panel
	corner(verPill, 6)
	local verText = Instance.new("TextLabel")
	verText.Size = UDim2.fromScale(1, 1)
	verText.BackgroundTransparency = 1
	verText.Font = Enum.Font.GothamMedium
	verText.TextSize = 9
	verText.TextColor3 = C.accent
	verText.Text = "v" .. VERSION
	verText.Parent = verPill

	local hideBtn = Instance.new("TextButton")
	hideBtn.Name = "Hide"
	hideBtn.Size = UDim2.fromOffset(28, 22)
	hideBtn.Position = UDim2.fromOffset(298, 13)
	hideBtn.BackgroundColor3 = Color3.fromRGB(20, 26, 34)
	hideBtn.AutoButtonColor = false
	hideBtn.BorderSizePixel = 0
	hideBtn.Font = Enum.Font.GothamBold
	hideBtn.TextSize = 12
	hideBtn.TextColor3 = C.dim
	hideBtn.Text = "-"
	hideBtn.Parent = panel
	corner(hideBtn, 6)
	strokeOn(hideBtn, C.stroke, 1, 0.3)

	-- transparent drag handle over the header
	local drag = Instance.new("TextButton")
	drag.Name = "DragHeader"
	drag.Size = UDim2.new(1, -12, 0, 44)
	drag.Position = UDim2.fromOffset(6, 6)
	drag.BackgroundTransparency = 1
	drag.Text = ""
	drag.AutoButtonColor = false
	drag.Parent = panel
	drag.InputBegan:Connect(function(input)
		local t = input and input.UserInputType
		if t ~= Enum.UserInputType.MouseButton1 and t ~= Enum.UserInputType.Touch then return end
		local ok, pos = pcall(function() return panel.AbsolutePosition end)
		if not ok or not pos then return end
		panel.AnchorPoint = Vector2.new(0, 0)
		panel.Position = UDim2.fromOffset(pos.X, pos.Y)
		dragState.active = true
		dragState.offsetX = (input.Position and input.Position.X or pos.X) - pos.X
		dragState.offsetY = (input.Position and input.Position.Y or pos.Y) - pos.Y
	end)

	-- status card
	local card = Instance.new("Frame")
	card.Name = "StatusCard"
	card.Size = UDim2.new(1, -20, 0, 66)
	card.Position = UDim2.fromOffset(10, 58)
	card.BackgroundColor3 = C.card
	card.BackgroundTransparency = 0.05
	card.BorderSizePixel = 0
	card.Parent = panel
	corner(card, 10)
	strokeOn(card, C.stroke, 1, 0.35)

	local stagePill = Instance.new("Frame")
	stagePill.Name = "StagePill"
	stagePill.Size = UDim2.fromOffset(76, 18)
	stagePill.Position = UDim2.fromOffset(10, 9)
	stagePill.BackgroundColor3 = Color3.fromRGB(20, 34, 44)
	stagePill.BorderSizePixel = 0
	stagePill.Parent = card
	corner(stagePill, 9)
	local stageText = Instance.new("TextLabel")
	stageText.Size = UDim2.fromScale(1, 1)
	stageText.BackgroundTransparency = 1
	stageText.Font = Enum.Font.GothamMedium
	stageText.TextSize = 9
	stageText.TextColor3 = C.accent
	stageText.Text = "idle"
	stageText.Parent = stagePill

	local dot = Instance.new("TextLabel")
	dot.Size = UDim2.fromOffset(14, 18)
	dot.Position = UDim2.fromOffset(92, 9)
	dot.BackgroundTransparency = 1
	dot.Font = Enum.Font.GothamBold
	dot.TextSize = 12
	dot.TextColor3 = C.dim
	dot.Text = "•"
	dot.Parent = card

	local armedLabel = Instance.new("TextLabel")
	armedLabel.Size = UDim2.fromOffset(110, 18)
	armedLabel.Position = UDim2.fromOffset(200, 9)
	armedLabel.BackgroundTransparency = 1
	armedLabel.Font = Enum.Font.GothamMedium
	armedLabel.TextSize = 9
	armedLabel.TextXAlignment = Enum.TextXAlignment.Right
	armedLabel.TextColor3 = C.dim
	armedLabel.Text = "paused"
	armedLabel.Parent = card

	local statVals = {}
	local statDefs = {
		{ key = "casts", label = "CASTS" },
		{ key = "catches", label = "CATCHES" },
		{ key = "shakes", label = "SHAKES" },
		{ key = "sells", label = "SELLS" },
	}
	for i = 1, #statDefs do
		local def = statDefs[i]
		local cell = Instance.new("Frame")
		cell.Name = "Stat_" .. def.key
		cell.Size = UDim2.fromOffset(72, 30)
		cell.Position = UDim2.fromOffset(8 + (i - 1) * 76, 31)
		cell.BackgroundTransparency = 1
		cell.Parent = card
		local value = Instance.new("TextLabel")
		value.Size = UDim2.new(1, 0, 0, 16)
		value.BackgroundTransparency = 1
		value.Font = Enum.Font.GothamBold
		value.TextSize = 14
		value.TextXAlignment = Enum.TextXAlignment.Left
		value.TextColor3 = C.text
		value.Text = "0"
		value.Parent = cell
		local cap = Instance.new("TextLabel")
		cap.Size = UDim2.new(1, 0, 0, 12)
		cap.Position = UDim2.fromOffset(0, 15)
		cap.BackgroundTransparency = 1
		cap.Font = Enum.Font.Gotham
		cap.TextSize = 8
		cap.TextXAlignment = Enum.TextXAlignment.Left
		cap.TextColor3 = C.dim
		cap.Text = def.label
		cap.Parent = cell
		statVals[def.key] = value
	end

	local rowMap, switches = {}, {}
	for i = 1, #ROWS do
		local row = ROWS[i]
		local btn = Instance.new("TextButton")
		btn.Name = "Row_" .. row.key
		btn.Size = UDim2.new(1, -20, 0, 38)
		btn.Position = UDim2.fromOffset(10, 132 + (i - 1) * 44)
		btn.BackgroundColor3 = C.row
		btn.BackgroundTransparency = 0.02
		btn.AutoButtonColor = false
		btn.BorderSizePixel = 0
		btn.Text = ""
		btn.Parent = panel
		corner(btn, 9)
		local rowStroke = strokeOn(btn, C.stroke, 1, 0.5)

		local badge = Instance.new("Frame")
		badge.Size = UDim2.fromOffset(22, 18)
		badge.Position = UDim2.fromOffset(10, 10)
		badge.BackgroundColor3 = Color3.fromRGB(20, 28, 38)
		badge.BorderSizePixel = 0
		badge.Parent = btn
		corner(badge, 5)
		local badgeText = Instance.new("TextLabel")
		badgeText.Size = UDim2.fromScale(1, 1)
		badgeText.BackgroundTransparency = 1
		badgeText.Font = Enum.Font.GothamBold
		badgeText.TextSize = 10
		badgeText.TextColor3 = Color3.fromRGB(150, 176, 196)
		badgeText.Text = row.hotkey
		badgeText.Parent = badge

		local label = Instance.new("TextLabel")
		label.Size = UDim2.fromOffset(150, 20)
		label.Position = UDim2.fromOffset(40, 9)
		label.BackgroundTransparency = 1
		label.Font = Enum.Font.GothamMedium
		label.TextSize = 12
		label.TextXAlignment = Enum.TextXAlignment.Left
		label.TextColor3 = C.text
		label.Text = row.label
		label.Parent = btn

		local state = Instance.new("TextLabel")
		state.Size = UDim2.fromOffset(36, 18)
		state.Position = UDim2.fromOffset(228, 10)
		state.BackgroundTransparency = 1
		state.Font = Enum.Font.GothamMedium
		state.TextSize = 9
		state.TextXAlignment = Enum.TextXAlignment.Right
		state.TextColor3 = C.dim
		state.Text = "OFF"
		state.Parent = btn

		local track = Instance.new("Frame")
		track.Size = UDim2.fromOffset(36, 18)
		track.Position = UDim2.fromOffset(272, 10)
		track.BackgroundColor3 = Color3.fromRGB(22, 28, 37)
		track.BorderSizePixel = 0
		track.Parent = btn
		corner(track, 9)
		local trackStroke = strokeOn(track, Color3.fromRGB(44, 56, 70), 1, 0.1)
		local knob = Instance.new("Frame")
		knob.Size = UDim2.fromOffset(14, 14)
		knob.Position = UDim2.fromOffset(2, 2)
		knob.BackgroundColor3 = Color3.fromRGB(120, 134, 150)
		knob.BorderSizePixel = 0
		knob.Parent = track
		corner(knob, 7)

		btn.MouseButton1Click:Connect(function()
			setOption(row.key, not CFG[row.key])
		end)
		btn.MouseEnter:Connect(function()
			pcall(function() rowStroke.Transparency = 0.1 end)
		end)
		btn.MouseLeave:Connect(function()
			pcall(function() rowStroke.Transparency = 0.5 end)
		end)

		rowMap[row.key] = btn
		switches[row.key] = { track = track, knob = knob, stroke = trackStroke, state = state, cur = 0, target = 0 }
	end

	-- sell buttons
	local function makeSellBtn(name, text, x, w, fn, tint, edge)
		local b = Instance.new("TextButton")
		b.Name = name
		b.Size = UDim2.new(0, w, 0, 32)
		b.Position = UDim2.fromOffset(x, 360)
		b.BackgroundColor3 = tint
		b.BackgroundTransparency = 0.05
		b.AutoButtonColor = false
		b.BorderSizePixel = 0
		b.Font = Enum.Font.GothamMedium
		b.TextSize = 11
		b.TextColor3 = Color3.fromRGB(170, 232, 250)
		b.Text = text
		b.Parent = panel
		corner(b, 8)
		local st = strokeOn(b, edge, 1, 0.2)
		b.MouseButton1Click:Connect(function() task.spawn(fn) end)
		b.MouseEnter:Connect(function() pcall(function() st.Transparency = 0 end) end)
		b.MouseLeave:Connect(function() pcall(function() st.Transparency = 0.2 end) end)
		return b
	end
	local sellAllBtn = makeSellBtn("SellAll", "Sell all   [L]", 10, 156, sellAll, Color3.fromRGB(16, 38, 46), Color3.fromRGB(46, 140, 168))
	local sellHeldBtn = makeSellBtn("SellHeld", "Sell held  [P]", 174, 156, sellHeld, Color3.fromRGB(16, 38, 46), Color3.fromRGB(46, 140, 168))

	local termBtn = Instance.new("TextButton")
	termBtn.Name = "Terminate"
	termBtn.Size = UDim2.new(1, -20, 0, 26)
	termBtn.Position = UDim2.fromOffset(10, 398)
	termBtn.BackgroundColor3 = Color3.fromRGB(32, 15, 19)
	termBtn.BackgroundTransparency = 0.02
	termBtn.AutoButtonColor = false
	termBtn.BorderSizePixel = 0
	termBtn.Font = Enum.Font.GothamMedium
	termBtn.TextSize = 11
	termBtn.TextXAlignment = Enum.TextXAlignment.Left
	termBtn.TextColor3 = C.red
	termBtn.Text = "   Terminate cheat"
	termBtn.Parent = panel
	corner(termBtn, 8)
	local termStroke = strokeOn(termBtn, Color3.fromRGB(88, 34, 44), 1, 0.15)
	termBtn.MouseEnter:Connect(function() pcall(function() termStroke.Transparency = 0 end) end)
	termBtn.MouseLeave:Connect(function() pcall(function() termStroke.Transparency = 0.15 end) end)
	local termKey = Instance.new("TextLabel")
	termKey.Size = UDim2.fromOffset(30, 26)
	termKey.Position = UDim2.fromOffset(280, 0)
	termKey.BackgroundTransparency = 1
	termKey.Font = Enum.Font.GothamBold
	termKey.TextSize = 9
	termKey.TextXAlignment = Enum.TextXAlignment.Right
	termKey.TextColor3 = Color3.fromRGB(150, 78, 88)
	termKey.Text = "END"
	termKey.Parent = termBtn
	termBtn.MouseButton1Click:Connect(function()
		log("terminate button pressed")
		task.spawn(unload)
	end)

	local errLabel = Instance.new("TextLabel")
	errLabel.Size = UDim2.new(1, -28, 0, 12)
	errLabel.Position = UDim2.fromOffset(14, 428)
	errLabel.BackgroundTransparency = 1
	errLabel.Font = Enum.Font.Gotham
	errLabel.TextSize = 8
	errLabel.TextXAlignment = Enum.TextXAlignment.Left
	errLabel.TextColor3 = Color3.fromRGB(96, 110, 126)
	errLabel.Text = "no errors"
	errLabel.Parent = panel

	local footer = Instance.new("TextLabel")
	footer.Size = UDim2.new(1, -28, 0, 12)
	footer.Position = UDim2.fromOffset(14, 440)
	footer.BackgroundTransparency = 1
	footer.Font = Enum.Font.Gotham
	footer.TextSize = 8
	footer.TextXAlignment = Enum.TextXAlignment.Left
	footer.TextColor3 = Color3.fromRGB(80, 92, 108)
	footer.Text = "drag header to move  ·  RightShift hide  ·  F10 probe"
	footer.Parent = panel

	hideBtn.MouseButton1Click:Connect(function()
		state.ui.hidden = true
		gui.Enabled = false
	end)

	state.gui = gui
	state.ui = {
		gui = gui,
		panel = panel,
		stagePill = stageText,
		armedLabel = armedLabel,
		dot = dot,
		statVals = statVals,
		errLabel = errLabel,
		rows = rowMap,
		switches = switches,
		terminate = termBtn,
		sellAll = sellAllBtn,
		sellHeld = sellHeldBtn,
		hidden = false,
	}
	refreshUi(true)
	log("panel mounted")
end

-- drag move / release on the shared input service
track(UserInputService.InputChanged:Connect(function(input)
	if not dragState.active then return end
	local t = input and input.UserInputType
	if t ~= Enum.UserInputType.MouseMovement and t ~= Enum.UserInputType.Touch then return end
	local ui = state.ui
	if not (ui and ui.panel and ui.panel.Parent) then dragState.active = false; return end
	local vp = Workspace.CurrentCamera and Workspace.CurrentCamera.ViewportSize
	local vw = (vp and vp.X) or 1280
	local vh = (vp and vp.Y) or 720
	local p = input.Position
	local px = (p and p.X or 0) - dragState.offsetX
	local py = (p and p.Y or 0) - dragState.offsetY
	local size = ui.panel.AbsoluteSize
	local w = (size and size.X > 0) and size.X or 300
	local h = (size and size.Y > 0) and size.Y or 272
	px = clamp(px, 0, math.max(0, vw - w))
	py = clamp(py, 0, math.max(0, vh - h))
	ui.panel.AnchorPoint = Vector2.new(0, 0)
	ui.panel.Position = UDim2.fromOffset(px, py)
end))

track(UserInputService.InputEnded:Connect(function(input)
	if not dragState.active then return end
	local t = input and input.UserInputType
	if t == Enum.UserInputType.MouseButton1 or t == Enum.UserInputType.Touch then
		dragState.active = false
	end
end))

-- ======================================================================
-- probe dump (F10)
-- ======================================================================
local function probe()
	log("--- probe ---")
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
	state.alive = false
	state.armed = false
	CFG.autoFish = false
	state.workerRun = state.workerRun + 1
	dragState.active = false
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
local KEY_ACTIONS = {
	[Enum.KeyCode.F] = function() setOption("autoFish", not CFG.autoFish) end,
	[Enum.KeyCode.G] = function() setOption("autoShake", not CFG.autoShake) end,
	[Enum.KeyCode.H] = function() setOption("equipRod", not CFG.equipRod) end,
	[Enum.KeyCode.J] = function() setOption("bobberEsp", not CFG.bobberEsp) end,
	[Enum.KeyCode.K] = function() setOption("speed", not CFG.speed) end,
	[Enum.KeyCode.L] = function() sellAll() end,
	[Enum.KeyCode.P] = function() sellHeld() end,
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

local refreshAcc, espAcc, speedAcc, pulseT = 0, 0, 0, 0
track(RunService.RenderStepped:Connect(function(dt)
	if not state.alive then return end
	dt = tonumber(dt) or 0.016
	refreshAcc = refreshAcc + dt
	espAcc = espAcc + dt
	speedAcc = speedAcc + dt
	pulseT = pulseT + dt
	local ui = state.ui
	if ui and ui.switches then
		local k = math.min(1, dt * 12)
		for _, sw in pairs(ui.switches) do
			if sw.cur ~= sw.target then
				sw.cur = sw.cur + (sw.target - sw.cur) * k
				if math.abs(sw.target - sw.cur) < 0.01 then sw.cur = sw.target end
				sw.knob.Position = UDim2.fromOffset(2 + sw.cur * 18, 2)
			end
		end
	end
	if ui and ui.dot then
		local t = 0.25 + 0.45 * math.abs(math.sin(pulseT * 2.6))
		ui.dot.TextTransparency = state.armed and t or 0.65
	end
	if refreshAcc >= CFG.uiRefresh then
		refreshAcc = 0
		refreshUi(false)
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
refreshUi(true)

local api = {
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
