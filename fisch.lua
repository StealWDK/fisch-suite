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
	refreshRows(ui)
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
