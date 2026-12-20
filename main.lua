--[[
    FTAP Bomb Missile Launcher v8
    1. Клик по нику -> спавнятся N ракет перед тобой.
    2. Персонаж незаметно берёт их все в руки за ~250 мс.
    3. Если все взялись - сразу летят вместе, носом в игрока.
    4. Если какие-то не взялись - ждём, пока ты возьмёшь их сам. Как только
       берёшь ПОСЛЕДНЮЮ оставшуюся ракету, ВСЕ летят вместе.
    5. Летят одновременно, но врезаются и взрываются по очереди, не разом.
    Полёт - настоящая физика (BodyVelocity + BodyGyro), поэтому ракету видят все.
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
    Count = 1,             -- сколько ракет за клик
    Speed = 120,           -- скорость полёта
    RiseTime = 1,          -- секунд подъёма вверх перед полётом в игрока (меньше = быстрее начнёт наводиться)
    SpawnCooldown = 1.1,   -- сек, подожди столько после ПОСЛЕДНЕГО спавна прежде чем пробовать взять (у игры своя задержка)
    SpawnInterval = 0.85,  -- сек между спавном ракет одна за другой (~0.8-1 сек, как у игры)
    GrabWindow = 0.25,     -- сек, за столько скрипт незаметно берёт в руки ВСЕ заспавненные ракеты
    LaunchDelay = 1,       -- сек паузы после того как ВСЕ ракеты взяты, перед стартом полёта
    LaunchStagger = 0.4,   -- сек между стартом полёта каждой следующей ракеты (летят по очереди)
    ExplodeStagger = 0.15, -- доп. сек между взрывами, если несколько ракет долетели почти одновременно
    ArmDistance = 8,       -- студы: на таком расстоянии от игрока включаем колизию ракете (чтобы сработал тач/взрыв)
    HoldTime = 0.4,        -- сколько держать ракету рукой (если не взялась автоматически)
    OrbitRadius = 7,       -- студы: радиус невидимого круга над головой, где кружат ракеты в ожидании
    ToyName = "BombMissile",
    Nose = "Авто",         -- какой стороной ракета летит вперёд (кнопка в окне)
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

-- "Авто": нос = самая длинная ось детали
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


-- ===== ДИАГНОСТИКА (один раз при загрузке) =====
-- Показывает настоящие названия ремоутов хвата/бомбы в консоли (F9).
-- Если авто-хват не работает, пришли мне скриншот этого списка - я подставлю точные вызовы.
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

-- Главная деталь ракеты: самая большая видимая (а не невидимый хитбокс)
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

-- Пока ракета ждёт запуска, она кружится по невидимому кругу над головой игрока.
-- ВАЖНО: двигаем её через BodyPosition/BodyGyro (настоящая физика), а НЕ через
-- прямое присвоение .CFrame. Прямой CFrame - это локальный "телепорт", который
-- не проходит через сетевую симуляцию и поэтому виден ТОЛЬКО тебе. BodyPosition
-- на части, которой мы реально владеем (см. grab/SetNetworkOwner), физически
-- симулируется и реплицируется всем остальным.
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
                local center = myHRP.Position + Vector3.new(0, 4.5, 0)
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

-- Немедленно останавливает орбиту и убирает её физические крепления,
-- чтобы они не спорили с BodyVelocity/BodyGyro полёта.
local function stopOrbit(rocket)
    rocket.orbiting = false
    if rocket._orbitBP and rocket._orbitBP.Parent then rocket._orbitBP:Destroy() end
    if rocket._orbitBG and rocket._orbitBG.Parent then rocket._orbitBG:Destroy() end
end

-- Отправка ремоута "от нас" (чтобы логгер не показывал наши вызовы)
local function fire(ev, ...)
    STATE.ours = true
    pcall(ev.FireServer, ev, ...)
    STATE.ours = false
end

-- Разанкорить ракету. Спавнится она скорее всего ЗААНКОРЕННОЙ (как обычно
-- делают с токсичными игрушками до того, как их возьмут в руки) - пока она
-- Anchored, BodyVelocity/BodyGyro на неё вообще не действуют, и любые наши
-- CFrame-сдвиги видны ТОЛЬКО нам, а не другим (поэтому "visual, не настоящие").
local function unanchor(toy)
    for _, p in ipairs(toy:GetDescendants()) do
        if p:IsA("BasePart") then p.Anchored = false end
    end
    if toy:IsA("BasePart") then toy.Anchored = false end
end

-- Мы владелец физики этой части? Используем настоящий API Roblox
-- (GetNetworkOwner), а не угадывание - угадывание раньше всегда отвечало
-- "да" по ошибке, из-за чего скрипт был уверен, что всё под контролем,
-- хотя на деле ракета просто зависала.
local function ownerOf(part)
    local ok, owner = pcall(function() return part:GetNetworkOwner() end)
    if ok then return owner == lp end
    if isnetworkowner then
        local ok2, res = pcall(isnetworkowner, part)
        if ok2 then return res end
    end
    return false -- не можем проверить - считаем, что НЕТ (безопаснее, чем врать "да")
end

-- Берём часть под реальный сетевой контроль через родной API Roblox.
-- Большинство executor'ов позволяют это клиенту, хотя по умолчанию Roblox
-- разрешает SetNetworkOwner только серверу - в этом и есть смысл экзекьютора.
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
        -- запасной вариант - вдруг у игры есть свой ремоут для этого
        local ge = RS:FindFirstChild("GrabEvents")
        local ev = ge and ge:FindFirstChild("SetNetworkOwner")
        if ev then fire(ev, part, part.CFrame) end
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
-- Точные аргументы BombExplode неизвестны, поэтому пробуем несколько вариантов подряд.
-- Чтобы узнать настоящие: взорви обычную бомбу руками и посмотри в F9 (Debug = true).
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

-- Логгер того, что шлёт САМА игра (когда ты берёшь/взрываешь бомбу руками)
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

-- ===== ХВАТ РУКАМИ (запасной вариант) =====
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
-- Возвращает "noctrl", если ракета не слушается (физика не наша).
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
    local lastGrab = 0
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

        -- ВАЖНО: тут мы НЕ хватаем ракету повторно во время полёта -
        -- именно повторный хват каждые 0.5 сек дёргал её вверх-вниз вместо полёта.
        -- Хват делается один раз, заранее, в attemptGrabRelease().

        local el = now - start

        -- проверка: ракета реально поднимается? (если нет - физика не наша, и она бы упала)
        if not skipCheck and not checked and el >= 0.6 then
            checked = true
            if (part.Position.Y - startPos.Y) < math.max(2, CFG.Speed * 0.1) then
                cleanup(true)
                return "noctrl"
            end
        end

        local toTarget = hrp.Position - part.Position

        -- цель близко - включаем колизию обратно, чтобы сработало касание/взрыв от самой игры
        if not armed and el > CFG.RiseTime and toTarget.Magnitude <= CFG.ArmDistance then
            armed = true
            for _, p in ipairs(toy:GetDescendants()) do
                if p:IsA("BasePart") then p.CanCollide = true end
            end
            if toy:IsA("BasePart") then toy.CanCollide = true end
        end

        -- сначала вверх, потом прямо в центр игрока
        local desired = (el < CFG.RiseTime) and Vector3.yAxis or toTarget.Unit
        local mix = dirNow:Lerp(desired, 1 - math.exp(-16 * dt))
        dirNow = (mix.Magnitude > 0.01) and mix.Unit or desired

        local spd = CFG.Speed * math.clamp(0.3 + 0.7 * (el / (CFG.RiseTime + 0.6)), 0.3, 1)

        -- долетели до центра игрока
        if el > CFG.RiseTime and toTarget.Magnitude <= math.max(2.5, spd * dt * 1.2) then
            -- если летим вместе с другими ракетами - ждём свою очередь, чтобы
            -- врезались и взрывались по очереди, а не все разом в один момент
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
        bg.CFrame = aim(dirNow) -- нос ракеты смотрит туда, куда она летит (в игрока)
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

-- Незаметно пытаемся взять РЕАЛЬНОЕ сетевое владение всеми ракетами
-- (через SetNetworkOwner). Владение НЕ отпускаем - оно должно остаться
-- у нас на весь полёт, иначе движение снова станет видно только нам.
local function autoGrabAll(rockets, token)
    local n = #rockets
    local step = (n > 0) and (CFG.GrabWindow / n) or 0
    for _, r in ipairs(rockets) do
        if STATE.token ~= token then return end
        if r.part.Parent then grab(r.part) end
        task.wait(step)
    end
end

-- Ждём, пока ты сам возьмёшь оставшиеся ракеты. Как только взята последняя - выходим.
local function waitAllGrabbedManually(rockets, token, timeout)
    local t0 = tick()
    local told = false
    while STATE.alive and STATE.token == token and tick() - t0 < timeout do
        if allOwned(rockets) then return true end
        if not told then
            notify("Возьми оставшиеся ракеты в руки - полетят, когда возьмёшь последнюю")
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
            flight(target, toy, part, 
