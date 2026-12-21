--[[
    FTAP Bomb Missile Launcher v8.1
    1. Клик по нику -> спавнятся N ракет перед тобой.
    2. Авто-хват (кнопка): ВКЛ - скрипт сам забирает ракеты; ВЫКЛ - ты берёшь их сам.
    3. Если все взяты - жми "Отправить", летят вместе, носом в игрока.
    4. Летят одновременно, но врезаются и взрываются по очереди.
    5. Если взял не все - "Отправить" отменится через 60 сек (или сразу по "СТОП").
    Полёт - настоящая физика (BodyVelocity + BodyGyro), ракету видят все.
    RightShift - скрыть/показать окно. "Выгрузить" - полностью отключить.
]]

local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UIS = game:GetService("UserInputService")

local lp = Players.LocalPlayer

-- ===== НАСТРОЙКИ =====
local CFG = {
    Enabled = true,
    AutoGrab = false,      -- АВТО-ХВАТ (кнопка в окне): ВКЛ = скрипт сам берёт, ВЫКЛ = берёшь руками
    Count = 1,             -- сколько ракет за клик
    Speed = 120,           -- скорость полёта
    RiseTime = 1,          -- секунд подъёма вверх перед полётом в игрока
    RiseHeight = 15,       -- студы: на какую высоту ракета поднимается, прежде чем повернуть
    OrbitHeight = 4.5,     -- студы: высота круга над головой
    SpawnCooldown = 0.6,   -- сек, подожди столько после ПОСЛЕДНЕГО спавна
    SpawnInterval = 0.85,  -- сек между спавном ракет
    GrabWindow = 0.25,     -- сек, за столько скрипт незаметно берёт ВСЕ ракеты (при авто-хвате)
    LaunchDelay = 1,       -- сек паузы после того как ВСЕ ракеты взяты
    LaunchStagger = 0.4,   -- сек между стартом полёта каждой следующей ракеты
    ExplodeStagger = 0.15, -- доп. сек между взрывами
    ArmDistance = 8,       -- студы: на таком расстоянии от игрока включаем колизию
    HoldTime = 0.4,        -- сколько держать ракету рукой (fallback)
    OrbitRadius = 7,       -- студы: радиус круга над головой
    ToyName = "BombMissile",
    Nose = "Авто",         -- какой стороной ракета летит вперёд
    Debug = true,          -- печатать в консоль (F9) то, что игра шлёт сама
}

local STATE = { token = 0, alive = true, ours = false, pending = {}, selectedTarget = nil }
local connections = {}
local function track(c) table.insert(connections, c) return c end

-- Как повернуть модель, чтобы её "нос" смотрел по направлению полёта
local NOSE_ORDER = { "Авто", "Авто-перевернуть", "-Z", "Z", "Y", "-Y", "X", "-X" }
local NOSE = {
    ["-Z"] = CFrame.new(),
    ["Z"] = CFrame.Angles(0, math.pi, 0),
    ["Y"] = CFrame.Angles(-math.pi / 2, 0, 0),
    ["-Y"] = CFrame.Angles(math.pi / 2, 0, 0),
    ["X"] = CFrame.Angles(0, math.pi / 2, 0),
    ["-X"] = CFrame.Angles(0, -math.pi / 2, 0),
}

local function noseCF(part)
    local n = CFG.Nose
    if n == "Авто" or n == "Авто-перевернуть" then
        local flip = (n == "Авто-перевернуть")
        local s = part.Size
        if s.X >= s.Y and s.X >= s.Z then
            return flip and NOSE["-X"] or NOSE["X"]
        elseif s.Y >= s.Z then
            return flip and NOSE["-Y"] or NOSE["Y"]
        else
            return flip and NOSE["-Z"] or NOSE["Z"]
        end
    end
    return NOSE[n] or CFrame.new()
end


-- ===== ДИАГНОСТИКА =====
do
    local function dump(folder)
        if not folder then return end
        print("[BombMissile] === " .. folder:GetFullName() .. " ===")
        for _, c in ipairs(folder:GetChildren()) do
            print("  - " .. c.Name .. " (" .. c.ClassName .. ")")
        end
    end
    print("[BombMissile] ===== Список ремоутов (нажми F9, чтобы видеть) =====")
    dump(RS:FindFirstChild("GrabEvents"))
    dump(RS:FindFirstChild("BombEvents"))
    dump(RS:FindFirstChild("MenuToys"))
end

-- ===== УТИЛИТЫ =====
local function notify(text)
    pcall(function()
        game:GetService("StarterGui"):SetCore("SendNotification", {
            Title = "Bomb Missile", Text = text, Duration = 4,
        })
    end)
end

local function getHRP(plr)
    local c = plr and plr.Character
    return c and c:FindFirstChild("HumanoidRootPart")
end

local function getToyFolder()
    local f = workspace:FindFirstChild(lp.Name .. "SpawnedInToys")
    if f then return f end
    for _, c in ipairs(workspace:GetChildren()) do
        if c.Name:find("SpawnedInToys", 1, true) and c.Name:find(lp.Name, 1, true) then
            return c
        end
    end
    return nil
end

local function mainPart(toy)
    if toy:IsA("BasePart") then return toy end
    local best, bestVol = nil, -1
    for _, p in ipairs(toy:GetDescendants()) do
        if p:IsA("BasePart") then
            local vol = p.Size.X * p.Size.Y * p.Size.Z
            if p.Transparency >= 0.95 then vol = vol * 0.001 end
            if vol > bestVol then best, bestVol = p, vol end
        end
    end
    return best or toy.PrimaryPart
end

-- Орбита ракет вокруг игрока (видна если игра отдала ownership клиенту)
local function startOrbit(rocket, idx, total, token)
    rocket.orbiting = true
    for _, p in ipairs(rocket.toy:GetDescendants()) do
        if p:IsA("BasePart") then p.CanCollide = false end
    end
    if rocket.toy:IsA("BasePart") then rocket.toy.CanCollide = false end

    local part = rocket.part
    local bp = Instance.new("BodyPosition")
    bp.MaxForce = Vector3.new(1e9, 1e9, 1e9)
    bp.P = 8000
    bp.D = 400
    bp.Position = part.Position
    bp.Parent = part
    local bg = Instance.new("BodyGyro")
    bg.MaxTorque = Vector3.new(1e9, 1e9, 1e9)
    bg.P = 3000
    bg.D = 200
    bg.CFrame = part.CFrame
    bg.Parent = part
    rocket._orbitBP = bp
    rocket._orbitBG = bg

    task.spawn(function()
        local baseAngle = (idx - 1) * (2 * math.pi / math.max(total, 1))
        while rocket.orbiting and STATE.alive and STATE.token == token and part.Parent do
            local myHRP = getHRP(lp)
            if myHRP and bp.Parent then
                local angle = baseAngle + tick() * 2.2
                local center = myHRP.Position + Vector3.new(0, CFG.OrbitHeight, 0)
                local bob = math.sin(tick() * 3 + baseAngle) * 0.35
                local pos = center + Vector3.new(
                    math.cos(angle) * CFG.OrbitRadius,
                    bob,
                    math.sin(angle) * CFG.OrbitRadius
                )
                bp.Position = pos
                bg.CFrame = CFrame.new(part.Position, center)
            end
            RunService.Heartbeat:Wait()
        end
        if bp.Parent then bp:Destroy() end
        if bg.Parent then bg:Destroy() end
    end)
end

local function stopOrbit(rocket)
    rocket.orbiting = false
    if rocket._orbitBP and rocket._orbitBP.Parent then rocket._orbitBP:Destroy() end
    if rocket._orbitBG and rocket._orbitBG.Parent then rocket._orbitBG:Destroy() end
end

local function fire(ev, ...)
    STATE.ours = true
    pcall(ev.FireServer, ev, ...)
    STATE.ours = false
end

local function unanchor(toy)
    for _, p in ipairs(toy:GetDescendants()) do
        if p:IsA("BasePart") then p.Anchored = false end
    end
    if toy:IsA("BasePart") then toy.Anchored = false end
end

local function ownerOf(part)
    local ok, owner = pcall(function() return part:GetNetworkOwner() end)
    if ok then return owner == lp end
    if isnetworkowner then
        local ok2, res = pcall(isnetworkowner, part)
        if ok2 then return res end
    end
    return false
end

-- Авто-хват (используется только если CFG.AutoGrab == true)
local function grab(part)
    if not part or not part.Parent then return end
    unanchor(part.Parent)
    local ok, err = pcall(function() part:SetNetworkOwner(lp) end)
    if CFG.Debug then
        if ok then
            print("[BombMissile] SetNetworkOwner сработал на", part:GetFullName())
        else
            warn("[BombMissile] SetNetworkOwner ОШИБКА:", err)
        end
    end
    if not ok then
        local ge = RS:FindFirstChild("GrabEvents")
        local ev = ge and ge:FindFirstChild("SetNetworkOwner")
        if ev then fire(ev, part, part.CFrame) end
    end
end

local function autoGrabAll(rockets, token)
    local n = #rockets
    local step = (n > 0) and (CFG.GrabWindow / n) or 0
    for _, r in ipairs(rockets) do
        if STATE.token ~= token then return end
        if r.part.Parent then grab(r.part) end
        task.wait(step)
    end
end

-- ===== СПАВН =====
local function findNew(before)
    local folder = getToyFolder()
    if not folder then return nil end
    local fallback
    for _, v in ipairs(folder:GetChildren()) do
        if not before[v] then
            if v.Name:lower():find(CFG.ToyName:lower(), 1, true) then return v end
            fallback = fallback or v
        end
    end
    return fallback
end

local function spawnToy(cf)
    local menu = RS:FindFirstChild("MenuToys")
    local spawner = menu and menu:FindFirstChild("SpawnToyRemoteFunction")
    if not spawner then
        notify("Не найден SpawnToyRemoteFunction")
        return nil
    end

    local before = {}
    local folder = getToyFolder()
    if folder then
        for _, v in ipairs(folder:GetChildren()) do before[v] = true end
    end

    local ok, res = pcall(function()
        return spawner:InvokeServer(CFG.ToyName, cf, Vector3.new(0, 0, 0))
    end)
    if not ok then
        warn("[BombMissile] spawn error:", res)
        return nil
    end

    local t0 = tick()
    while tick() - t0 < 5 do
        local toy = (typeof(res) == "Instance" and res.Parent and res) or findNew(before)
        if toy then
            task.wait(0.15)
            local part = mainPart(toy)
            if part then
                if toy.Name ~= CFG.ToyName then
                    print("[BombMissile] заспавнился предмет с именем:", toy.Name)
                end
                return toy, part
            end
        end
        task.wait(0.05)
    end
    return nil
end

-- ===== ВЗРЫВ =====
local function explode(toy, part, pos)
    local be = RS:FindFirstChild("BombEvents")
    local ev = be and be:FindFirstChild("BombExplode")
    if not ev then
        notify("Не найден BombExplode")
        return
    end
    local hit = toy:FindFirstChild("PartHitDetector") or part
    fire(ev, { Hitbox = hit, PositionPart = hit, Radius = 15 }, pos)
    fire(ev, { Hitbox = hit, PositionPart = hit }, pos)
    fire(ev, hit, pos)
    fire(ev, toy, pos)
    fire(ev, pos)
end

-- Логгер того, что шлёт САМА игра
local LOGGED = {
    BombExplode = true, BombReplicator = true,
    CreateGrabLine = true, SetNetworkOwner = true, DestroyGrabLine = true,
}
if CFG.Debug and hookmetamethod and getnamecallmethod then
    local oldNc
    oldNc = hookmetamethod(game, "__namecall", function(self, ...)
        if STATE.alive and not STATE.ours and getnamecallmethod() == "FireServer"
            and typeof(self) == "Instance" and LOGGED[self.Name] then
            local args = { ... }
            warn("[BombMissile][DEBUG]", self.Name, "аргументов:", #args)
            for i, a in ipairs(args) do
                warn("  arg" .. i, typeof(a), tostring(a))
                if type(a) == "table" then
                    for k, v in pairs(a) do warn("    ", k, v) end
                end
            end
        end
        return oldNc(self, ...)
    end)
end

-- ===== ХВАТ РУКАМИ (fallback) =====
local function waitForGrab(part, token)
    local seenNotOwner = false
    local t0 = tick()
    local heldSince
    while STATE.alive and STATE.token == token and part.Parent and tick() - t0 < 90 do
        if not ownerOf(part) then
            seenNotOwner = true
            heldSince = nil
        elseif seenNotOwner or tick() - t0 > 2.5 then
            heldSince = heldSince or tick()
            if tick() - heldSince >= CFG.HoldTime then
                return true
            end
        end
        task.wait(0.05)
    end
    return false
end

-- ===== ПОЛЁТ =====
local function flight(target, toy, part, token, skipCheck, launchState)
    local saved = {}
    for _, p in ipairs(toy:GetDescendants()) do
        if p:IsA("BasePart") then
            saved[p] = p.CanCollide
            p.CanCollide = false
        end
    end
    if toy:IsA("BasePart") then saved[toy] = toy.CanCollide toy.CanCollide = false end

    local nose = noseCF(part)
    local dirNow = Vector3.yAxis
    local start = tick()
    local last = start
    local exploded = false
    local checked = false
    local armed = false
    local startPos = part.Position

    local bv = Instance.new("BodyVelocity")
    bv.MaxForce = Vector3.new(1e9, 1e9, 1e9)
    bv.Velocity = Vector3.zero
    bv.Parent = part

    local bg = Instance.new("BodyGyro")
    bg.MaxTorque = Vector3.new(1e9, 1e9, 1e9)
    bg.P = 1e5
    bg.D = 1e3
    bg.CFrame = part.CFrame
    bg.Parent = part

    local function cleanup(restore)
        bv:Destroy()
        bg:Destroy()
        if restore then
            for p, v in pairs(saved) do
                if p.Parent then p.CanCollide = v end
            end
        end
    end

    local function aim(dir)
        local up = (math.abs(dir.Y) > 0.98) and Vector3.zAxis or Vector3.yAxis
        return CFrame.lookAt(part.Position, part.Position + dir, up) * nose
    end

    while STATE.alive and STATE.token == token and tick() - start < 25 do
        if not toy.Parent or not part.Parent then break end
        local hrp = getHRP(target)
        if not hrp then break end

        local now = tick()
        local dt = math.clamp(now - last, 0.001, 0.1)
        last = now

        local el = now - start

        if not skipCheck and not checked and el >= 0.6 then
            checked = true
            if (part.Position.Y - startPos.Y) < math.max(2, CFG.Speed * 0.1) then
                cleanup(true)
                return "noctrl"
            end
        end

        local toTarget = hrp.Position - part.Position

        local risen = part.Position.Y - startPos.Y
        local pastRise = (el > CFG.RiseTime) or (risen >= CFG.RiseHeight)

        if not armed and pastRise and toTarget.Magnitude <= CFG.ArmDistance then
            armed = true
            for _, p in ipairs(toy:GetDescendants()) do
                if p:IsA("BasePart") then p.CanCollide = true end
            end
            if toy:IsA("BasePart") then toy.CanCollide = true end
        end

        local desired = (not pastRise) and Vector3.yAxis or toTarget.Unit
        local mix = dirNow:Lerp(desired, 1 - math.exp(-16 * dt))
        dirNow = (mix.Magnitude > 0.01) and mix.Unit or desired

        local spd = CFG.Speed * math.clamp(0.3 + 0.7 * (el / (CFG.RiseTime + 0.6)), 0.3, 1)

        if pastRise and toTarget.Magnitude <= math.max(2.5, spd * dt * 1.2) then
            if launchState then
                local mySlot = math.max(tick(), launchState.nextSlot)
                launchState.nextSlot = mySlot + CFG.ExplodeStagger
                while tick() < mySlot and STATE.alive and STATE.token == token and part.Parent do
                    local h = getHRP(target)
                    if h then
                        local d = h.Position - part.Position
                        bv.Velocity = (d.Magnitude > 0.1) and d.Unit * 20 or Vector3.zero
                    end
                    RunService.Heartbeat:Wait()
                end
            end

            for k = 1, 8 do
                local h = getHRP(target)
                if h then
                    local d = h.Position - part.Position
                    bv.Velocity = (d.Magnitude > 0.1) and d.Unit * spd or Vector3.zero
                end
                if k == 1 or k == 4 then
                    explode(toy, part, (h and h.Position) or part.Position)
                end
                RunService.Heartbeat:Wait()
            end
            exploded = true
            break
        end

        bv.Velocity = dirNow * spd
        bg.CFrame = aim(dirNow)
        RunService.Heartbeat:Wait()
    end

    if not exploded and part.Parent and STATE.alive and STATE.token == token then
        explode(toy, part, part.Position)
    end
    cleanup(false)
end

local function allOwned(rockets)
    for _, r in ipairs(rockets) do
        if r.part.Parent and not ownerOf(r.part) then return false end
    end
    return true
end

local function waitAllGrabbedManually(rockets, token, timeout)
    local t0 = tick()
    local told = false
    while STATE.alive and STATE.token == token and tick() - t0 < timeout do
        if allOwned(rockets) then return true end
        if not told then
            notify("Возьми все ракеты в руки - полетят, когда возьмёшь последнюю")
            told = true
        end
        task.wait(0.05)
    end
    return allOwned(rockets)
end

local function runRocket(target, toy, part, token, launchState)
    local res = flight(target, toy, part, token, false, launchState)
    if res == "noctrl" and STATE.alive and STATE.token == token then
        notify("Одна ракета не взялась: возьми её в руки на секунду")
        if waitForGrab(part, token) then
            flight(target, toy, part, token, true, launchState)
        end
    end
end

-- ===== СПАВН ПАРТИИ =====
local function spawnBatch(target)
    if not CFG.Enabled or not STATE.alive then return end
    local myHRP = getHRP(lp)
    if not myHRP then return end

    local token = STATE.token
    local n = CFG.Count

    STATE.selectedTarget = target
    notify("Цель: " .. target.Name .. ". Спавню " .. n .. " ракет(у)...")

    for i = 1, n do
        if STATE.token ~= token or not STATE.alive then return end
        local pos = myHRP.Position + myHRP.CFrame.LookVector * 7 + Vector3.new(0, 2, 0)

        local toy, part = spawnToy(CFrame.new(pos))
        if toy and part then
            local rocket = { toy = toy, part = part, spawnedAt = tick() }
            table.insert(STATE.pending, rocket)
            -- АВТО-ХВАТ: только если кнопка включена
            if CFG.AutoGrab then grab(part) end
            startOrbit(rocket, #STATE.pending, math.max(n, #STATE.pending), token)
        else
            notify("Ракета " .. i .. " не заспавнилась (проверь имя предмета)")
        end
        if i < n then task.wait(CFG.SpawnInterval) end
    end
    if CFG.AutoGrab then
        notify(#STATE.pending .. " ракет(ы) готовы. Жми \"Отправить\".")
    else
        notify(#STATE.pending .. " ракет(ы) готовы. Возьми их в руки и жми \"Отправить\".")
    end
end

-- ===== ОТПРАВКА =====
local function sendPending()
    if not CFG.Enabled or not STATE.alive then return end
    local target = STATE.selectedTarget
    if not target or not target.Parent then
        notify("Сначала выбери игрока из списка")
        return
    end
    local rockets = STATE.pending
    STATE.pending = {}
    if #rockets == 0 then
        notify("Нет заспавненных ракет - сначала кликни по игроку")
        return
    end

    local token = STATE.token

    task.spawn(function()
        local lastSpawn = rockets[#rockets].spawnedAt
        local waitLeft = CFG.SpawnCooldown - (tick() - lastSpawn)
        if waitLeft > 0 then task.wait(waitLeft) end
        if STATE.token ~= token or not STATE.alive then
            for _, r in ipairs(rockets) do stopOrbit(r) end
            return
        end

        -- АВТО-ХВАТ: если кнопка включена - забираем ракеты сейчас
        if CFG.AutoGrab then
            autoGrabAll(rockets, token)
            if STATE.token ~= token or not STATE.alive then
                for _, r in ipairs(rockets) do stopOrbit(r) end
                return
            end
        end

        -- Если всё ещё не все взяты - ждём ручного хвата
        if not allOwned(rockets) then
            waitAllGrabbedManually(rockets, token, 60)
        end
        if STATE.token ~= token or not STATE.alive then
            for _, r in ipairs(rockets) do stopOrbit(r) end
            return
        end
        if not allOwned(rockets) then
            notify("Не все ракеты взяты - отмена")
            for _, r in ipairs(rockets) do stopOrbit(r) end
            return
        end

        task.wait(CFG.LaunchDelay)
        if STATE.token ~= token or not STATE.alive then
  
