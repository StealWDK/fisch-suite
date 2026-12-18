-- fisch bench kit v2.3 -- one file, input-sim + merchant sell buttons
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

local VERSION = "2.3"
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
		if btn then
			local on = CFG[row.key] and true or false
			local text = string.format("  [%s]  %-12s  %s", row.hotkey, row.label, on and "ON" or "OFF")
			if btn.Text ~= text then btn.Text = text end
			local wantBg = on and Color3.fromRGB(20, 44, 38) or Color3.fromRGB(18, 23, 32)
			local wantFg = on and Color3.fromRGB(140, 240, 190) or Color3.fromRGB(165, 178, 192)
			if btn.BackgroundColor3 ~= wantBg then btn.BackgroundColor3 = wantBg end
			if btn.TextColor3 ~= wantFg then btn.TextColor3 = wantFg end
		end
	end
end

function refreshUi(force)
	local ui = state.ui
	if not ui or not ui.gui then return end
	local status = string.format("stage %-9s armed %s", state.stage, state.armed and "ON" or "off")
	if status ~= ui.status.Text then ui.status.Text = status end
	local extra = state.lastError ~= "" and ("  ! " .. state.lastError) or ""
	local stats = string.format("casts %d  catches %d  fails %d  shakes %d  sells %d%s", state.casts, state.catches, state.fails, state.shakes, state.sells, extra)
	if #stats > 56 then stats = string.sub(stats, 1, 56) end
	if stats ~= ui.stats.Text then ui.stats.Text = stats end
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

	local panel = Instance.new("Frame")
	panel.Name = "Panel"
	panel.Size = UDim2.fromOffset(300, 300)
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
	title.Size = UDim2.new(1, -20, 0, 20)
	title.Position = UDim2.fromOffset(12, 7)
	title.BackgroundTransparency = 1
	title.Font = Enum.Font.Code
	title.TextSize = 14
	title.TextXAlignment = Enum.TextXAlignment.Left
	title.TextColor3 = Color3.fromRGB(120, 220, 255)
	title.Text = "FISCH BENCH  v" .. VERSION
	title.Parent = panel

	local hint = Instance.new("TextLabel")
	hint.Size = UDim2.new(1, -20, 0, 14)
	hint.Position = UDim2.fromOffset(12, 26)
	hint.BackgroundTransparency = 1
	hint.Font = Enum.Font.Code
	hint.TextSize = 10
	hint.TextXAlignment = Enum.TextXAlignment.Left
	hint.TextColor3 = Color3.fromRGB(105, 120, 140)
	hint.Text = "drag header | RightShift hide | L sell all | P sell held"
	hint.Parent = panel

	-- transparent drag handle over the header
	local drag = Instance.new("TextButton")
	drag.Name = "DragHeader"
	drag.Size = UDim2.new(1, -12, 0, 36)
	drag.Position = UDim2.fromOffset(6, 4)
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
	stats.Text = "casts 0  catches 0"
	stats.Parent = panel

	local rowMap = {}
	for i = 1, #ROWS do
		local row = ROWS[i]
		local btn = Instance.new("TextButton")
		btn.Name = "Row_" .. row.key
		btn.Size = UDim2.new(1, -20, 0, 24)
		btn.Position = UDim2.fromOffset(10, 86 + (i - 1) * 26)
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

	local function makeSellBtn(name, text, x, w, fn)
		local b = Instance.new("TextButton")
		b.Name = name
		b.Size = UDim2.new(0, w, 0, 24)
		b.Position = UDim2.fromOffset(x, 220)
		b.BackgroundColor3 = Color3.fromRGB(22, 34, 44)
		b.BackgroundTransparency = 0.05
		b.AutoButtonColor = false
		b.BorderSizePixel = 0
		b.Font = Enum.Font.Code
		b.TextSize = 12
		b.TextColor3 = Color3.fromRGB(150, 225, 255)
		b.Text = text
		b.Parent = panel
		local c = Instance.new("UICorner")
		c.CornerRadius = UDim.new(0, 6)
		c.Parent = b
		b.MouseButton1Click:Connect(function() task.spawn(fn) end)
		return b
	end
	local sellAllBtn = makeSellBtn("SellAll", "  Sell all  [L]", 10, 135, sellAll)
	local sellHeldBtn = makeSellBtn("SellHeld", "  Sell held [P]", 155, 135, sellHeld)

	local termBtn = Instance.new("TextButton")
	termBtn.Name = "Terminate"
	termBtn.Size = UDim2.new(1, -20, 0, 24)
	termBtn.Position = UDim2.fromOffset(10, 250)
	termBtn.BackgroundColor3 = Color3.fromRGB(46, 18, 22)
	termBtn.BackgroundTransparency = 0.05
	termBtn.AutoButtonColor = false
	termBtn.BorderSizePixel = 0
	termBtn.Font = Enum.Font.Code
	termBtn.TextSize = 12
	termBtn.TextXAlignment = Enum.TextXAlignment.Left
	termBtn.TextColor3 = Color3.fromRGB(255, 150, 150)
	termBtn.Text = "  [X]  Terminate"
	termBtn.Parent = panel
	local termCorner = Instance.new("UICorner")
	termCorner.CornerRadius = UDim.new(0, 6)
	termCorner.Parent = termBtn
	termBtn.MouseButton1Click:Connect(function()
		log("terminate button pressed")
		task.spawn(unload)
	end)

	local footer = Instance.new("TextLabel")
	footer.Size = UDim2.new(1, -20, 0, 14)
	footer.Position = UDim2.fromOffset(12, 278)
	footer.BackgroundTransparency = 1
	footer.Font = Enum.Font.Code
	footer.TextSize = 10
	footer.TextXAlignment = Enum.TextXAlignment.Left
	footer.TextColor3 = Color3.fromRGB(95, 108, 125)
	footer.Text = "shake: Return only | sell remotes on L / P"
	footer.Parent = panel

	state.gui = gui
	state.ui = {
		gui = gui,
		panel = panel,
		status = status,
		stats = stats,
		rows = rowMap,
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

local refreshAcc, espAcc, speedAcc = 0, 0, 0
track(RunService.RenderStepped:Connect(function(dt)
	if not state.alive then return end
	dt = tonumber(dt) or 0.016
	refreshAcc = refreshAcc + dt
	espAcc = espAcc + dt
	speedAcc = speedAcc + dt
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
