--[[
    SPTS GUI  (custom dock UI, no Fluent)
    RightShift ........ open / close the dock
    Mouse wheel ....... slide between cards (while the mouse is over the dock)
    A / D or Left / Right . slide between cards
    Click a dim card .. jump to it

    Edit the TRAINING table below if an area's requirement is wrong:
    the autofarm always picks the LAST area in each list whose `req` you meet,
    so keep each list ordered worst -> best.
]]

if game.PlaceId ~= 2202352383 then return end
-- start as soon as the game is ready instead of a fixed 5 second wait
do
    local g = (getgenv and getgenv()) or _G
    g.SPTSLoading = true
end
if not game:IsLoaded() then game.Loaded:Wait() end
do (function()
    local lp = game:GetService("Players").LocalPlayer
    local pg = lp:WaitForChild("PlayerGui", 30)
    local sg = pg and pg:WaitForChild("ScreenGui", 30)
    -- the menus the script reads (stats, quests, packs) live in here
    if sg then sg:WaitForChild("MenuFrame", 15) end
end)() end

local genv = (getgenv and getgenv()) or _G
if genv.SPTSUnload then pcall(genv.SPTSUnload) end
genv.SPTSLoading = true -- lets the rejoin reload see that auto-execute already started it

------------------------------------------------------------------------
-- Services
------------------------------------------------------------------------
local Players = game:GetService("Players")
local TweenService = game:GetService("TweenService")
local RunService = game:GetService("RunService")
local UIS = game:GetService("UserInputService")
local CAS = game:GetService("ContextActionService")
local HttpService = game:GetService("HttpService")
local TeleportService = game:GetService("TeleportService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local player = Players.LocalPlayer
local Remote = ReplicatedStorage:WaitForChild("RemoteEvent")

local function fire(...)
    Remote:FireServer({ ... })
end

-- The server tells us directly when invisibility starts/ends and when shards change
-- (seen in the remote log), which is more reliable than reading parts or menu text.
local Live = { invisible = nil, shards = nil, fsWeight = 0, btWeightValue = 0, moveWeight = nil, auraToggles = 0,
    samples = {} }
-- Rate tracking for the time-to-goal estimate. Every training tick the server sends
-- "<stat>_Gained_Handler" with your new total, so per tick gain = difference between two
-- ticks and tick length = time between them (the wiki's gain-per-tick x ticks formula, but
-- with the real numbers, so presences, passes and things the wiki doesn't list are included).
function Live.push(key, value)
    local list = Live.samples[key]
    if not list then list = {}; Live.samples[key] = list end
    local now = os.clock()
    local last = list[#list]
    if last and value > last[2] and Live.onGain then pcall(Live.onGain, key, value - last[2]) end
    if last and value < last[2] then table.clear(list) end -- reset / rebirth: start over
    -- exact gain of a single tick (two ticks in a row) = the wiki's multiplier x area x presence
    if last and value > last[2] and now - last[1] < 3 then
        Live.tickGain = Live.tickGain or {}
        Live.tickGain[key] = value - last[2]
        -- separately: the gain while this stat is the one the autofarm is training (at its
        -- best spot). Side gains, like PP from meditating in a BT pool, are much smaller and
        -- would make the main quest estimate far too long.
        if Live.trainKey == key then
            Live.farmGain = Live.farmGain or {}
            Live.farmGain[key] = value - last[2]
        end
    end
    table.insert(list, { now, value })
    while #list > 2 and now - list[1][1] > 90 do table.remove(list, 1) end
end
-- returns gain per second, gain per tick, seconds per tick (nil until there are 2 ticks)
function Live.rate(key)
    local list = Live.samples[key]
    if not list or #list < 2 then return nil end
    local a, b = list[1], list[#list]
    local dt = b[1] - a[1]
    if dt <= 0 or os.clock() - b[1] > 30 then return nil end -- stale: not training it now
    local ticks = #list - 1
    return (b[2] - a[2]) / dt, (b[2] - a[2]) / ticks, dt / ticks
end
-- Conceal/Reveal Aura has no "state" message from the server, so count the toggles sent this
-- life (yours and the script's): an odd count means the aura is hidden.
-- Only the game's own presses are watched (checkcaller skips calls made by executor scripts),
-- the hook is a C closure, and the method name is read first: without that, other scripts'
-- calls such as game:HttpGet could get mixed up (that broke Infinite Yield's loader).
if type(hookmetamethod) == "function" and type(getnamecallmethod) == "function"
    and type(newcclosure) == "function" and type(checkcaller) == "function" then
    pcall(function()
        local old
        old = hookmetamethod(game, "__namecall", newcclosure(function(self, ...)
            if not checkcaller() then
                local method = getnamecallmethod()
                if method == "FireServer" and self == Remote then
                    local msg = ...
                    if type(msg) == "table" and msg[1] == "ConcealRevealAura" then
                        Live.auraToggles = Live.auraToggles + 1
                    end
                    -- The game's own anti-AFK: after 15 min with no keyboard / mouse input it asks
                    -- the server to move you to a new server ("Rejoin_Request"). While you're
                    -- farming in the background that throws you out of your spot, so it can be
                    -- held back (the script's own anti-AFK keeps Roblox from kicking you instead).
                    if type(msg) == "table" and msg[1] == "Rejoin_Request" and Live.blockGameRejoin ~= false then
                        Live.blockedRejoins = (Live.blockedRejoins or 0) + 1
                        return nil
                    end
                end
            end
            return old(self, ...)
        end))
    end)
end
Remote.OnClientEvent:Connect(function(msg)
    if type(msg) ~= "table" then return end
    local name = msg[1]
    if name == "Invisible" and msg[3] == player then
        Live.invisible = msg[2] == true
    elseif name == "Inv_Handler" and msg[2] == "ItemUpdated" and type(msg[3]) == "table" and msg[3].itemID == "Shard" then
        local new, old = tonumber(msg[3].amount), Live.shards
        Live.shards = new
        if new and old and new > old and Live.onShards then pcall(Live.onShards, new - old) end
    -- what you currently have equipped (seen in the remote log)
    elseif name == "OnEquipFSWeight" then
        Live.fsWeight = tonumber(msg[2]) or 0            -- dumbbell number, 0 = none
    elseif name == "OnEquipBTWeight" then
        Live.btWeightValue = tonumber(msg[2]) or 0       -- chain's BT requirement, 0 = none
    elseif name == "EquipWeight_Handler" then
        Live.moveWeight = tonumber(msg[2])               -- movement weight number
    elseif name == "UnequipWeight_Handler" then
        Live.moveWeight = nil
    elseif type(name) == "string" and string.match(name, "^%u%u_Gained_Handler$") then
        local total = tonumber(msg[2])                   -- your new total after this tick
        if total then Live.push(string.sub(name, 1, 2), total) end
    end
end)

------------------------------------------------------------------------
-- State
------------------------------------------------------------------------
local S = {
    Unloaded = false,
    -- died tp
    diedtp = false, tpSpeed = 20, autoInvis = false,
    fs = false, bt = false, pp = false, chains = false, dumbbell = false,
    jp = true, ws = true,
    -- autofarm
    farmOn = false, farmStat = "Fist Strength", farmMode = "Tween", farmSpeed = 20, farmTrain = true,
    -- npc
    npcArea = nil, npcMode = "Melee", keyC = false, keyR = true, keyF = false, rspam = false, stayInvis = true,
    useDumbbell = true, useChains = true, retreatHp = 35, deathFactor = 1,
    antiAfk = true, autoRejoin = true, reloadOnRejoin = true, farmInvis = true, returnSpot = true, restoreLoadout = true,
    flyMeditate = true, questMain = false, questDaily = false, questWeekly = false, questBusy = false, questTrain = false,
    shardGoal = "Off", presenceGoal = "Off", autoOpen = false, hunt = false,
    openPack = 1, openAmount = 1, keepShards = "Off", skPunch = false, skBullet = true,
    claimCollection = false, claimIndex = false, equipBest = false,
}

local Connections = {}
local function track(conn)
    table.insert(Connections, conn)
    return conn
end

local function getRoot()
    local char = player.Character
    return char and char:FindFirstChild("HumanoidRootPart")
end

-- Auto-rejoin when joining goes wrong (only sky, no map / menus). Started first thing, so it
-- still works if anything later in the script breaks. It checks for 5s after the script
-- starts: character, the game's menus actually showing on screen, and the camera being on you.
task.spawn(function()
    local REJOIN_FILE = "SPTSGui/autorejoin_" .. player.UserId .. ".txt"
    local function problem()
        local char = player.Character
        local root = char and char:FindFirstChild("HumanoidRootPart")
        if not root then return "no character" end
        local pg = player:FindFirstChild("PlayerGui")
        local sg = pg and pg:FindFirstChild("ScreenGui")
        if not (sg and sg.Enabled) then return "no game menus" end
        local btn = sg:FindFirstChild("MenuBtn")
        if btn and btn.AbsoluteSize.X < 1 then return "menus not drawn" end
        local cam = workspace.CurrentCamera
        if not cam then return "no camera" end
        if cam.CameraType ~= Enum.CameraType.Scriptable then
            if not cam.CameraSubject then return "camera not on you" end
            if (cam.CFrame.Position - root.Position).Magnitude > 1500 then return "camera far away" end
        end
        return nil
    end
    task.wait(3)
    local why
    for _ = 1, 3 do -- must be wrong at 3s, 4s and 5s
        why = problem()
        if not why or S.autoRejoin == false or S.Unloaded then return end
        task.wait(1)
    end
    why = problem()
    if not why then return end
    local function note(msg)
        warn("[SPTS] " .. msg)
        pcall(appendfile, "SPTSGui/log_" .. player.UserId .. ".txt", os.date("%H:%M:%S") .. "  [rejoin] " .. msg .. "\n")
    end
    -- up to 3 automatic rejoins a minute (it can take a couple of tries), then wait
    local recent, told
    repeat
        recent = {}
        local ok, raw = pcall(readfile, REJOIN_FILE)
        for t in string.gmatch(ok and raw or "", "%d+") do
            if os.time() - tonumber(t) < 60 then table.insert(recent, t) end
        end
        if #recent >= 3 then
            -- still stuck: keep checking, and try again once the minute is up
            if not told then
                told = true
                note("join looks broken (" .. why .. ") but already rejoined 3 times this minute - waiting")
            end
            task.wait(5)
            why = problem()
            if not why or S.Unloaded or S.autoRejoin == false then return end
        end
    until #recent < 3
    table.insert(recent, tostring(os.time()))
    pcall(writefile, REJOIN_FILE, table.concat(recent, ","))
    note("join looks broken (" .. why .. ") - rejoining (" .. #recent .. "/3)")
    pcall(function()
        game:GetService("TeleportService"):TeleportToPlaceInstance(game.PlaceId, game.JobId, player)
    end)
end)

local function waitForChildTimeout(parent, name, timeout)
    local t0 = os.clock()
    local found = parent and parent:FindFirstChild(name)
    while not found and os.clock() - t0 < timeout do
        task.wait(0.1)
        found = parent and parent:FindFirstChild(name)
    end
    return found
end

------------------------------------------------------------------------
-- Numbers / stats
------------------------------------------------------------------------
local SUFFIX = { k = 1e3, m = 1e6, b = 1e9, t = 1e12, qa = 1e15, qi = 1e18, sx = 1e21, sp = 1e24, oc = 1e27, no = 1e30,
    dc = 1e33, ud = 1e36, dd = 1e39, td = 1e42, qad = 1e45, qid = 1e48 }
local SUFFIX_ORDER = {
    { "Qid", 1e48 }, { "Qad", 1e45 }, { "Td", 1e42 }, { "Dd", 1e39 }, { "Ud", 1e36 }, { "Dc", 1e33 },
    { "No", 1e30 }, { "Oc", 1e27 }, { "Sp", 1e24 }, { "Sx", 1e21 }, { "Qi", 1e18 },
    { "Qa", 1e15 }, { "T", 1e12 }, { "B", 1e9 }, { "M", 1e6 }, { "k", 1e3 },
}

-- "Psychic Power: 1.25Qa" -> 1.25e15  (label text before the number is ignored)
local function parseStat(text)
    if type(text) ~= "string" then return nil end
    text = text:gsub("<[^>]->", ""):gsub(",", "")
    for num, suf in string.gmatch(text, "(%d+%.?%d*)%s*(%a*)") do
        local n = tonumber(num)
        if n then
            return n * (SUFFIX[suf:lower()] or 1)
        end
    end
    return nil
end

local function formatNum(n)
    if not n then return "?" end
    for _, p in ipairs(SUFFIX_ORDER) do
        if n >= p[2] then
            local v = n / p[2]
            if v >= 100 then
                return string.format("%d", math.floor(v)) .. p[1]
            end
            return string.format("%.3g", v) .. p[1]
        end
    end
    return tostring(math.floor(n))
end

local STAT_LABELS = { FS = "FSTxt", BT = "BTTxt", PP = "PPTxt", JF = "JFTxt", MS = "MSTxt" }
-- Fast path: the game keeps your exact stats in its own _G.ClientPlrData table (see its
-- input script). Reading that is a plain table lookup, no text parsing. Falls back to the
-- menu labels if the executor has no getrenv or the table isn't there yet.
local DATA_FIELDS = { FS = "FistStrength", BT = "BodyToughness", PP = "PsychicPower", MS = "MovementSpeed", JF = "JumpForce" }
local gameG = nil
local function plrData()
    if not gameG then
        if type(getrenv) ~= "function" then return nil end
        local ok, env = pcall(getrenv)
        gameG = ok and type(env) == "table" and env._G or nil
        if not gameG then return nil end
    end
    local d = gameG.ClientPlrData
    return type(d) == "table" and d or nil
end

-- The game's own training data (ReplicatedStorage.Modules.ClientDataStorage_Module, filled in
-- by the server): every training area's requirements and gains, and the chain table. Using
-- the live table means the exact numbers the game itself checks, not the wiki's.
function Live.gameData()
    local cds = Live.cds
    if cds and cds.BT_Training then return cds end
    if os.clock() - (Live.cdsTried or -99) < 10 then return nil end
    Live.cdsTried = os.clock()
    -- the copy the game's scripts are using
    if type(getgc) == "function" then
        local ok, list = pcall(getgc, true)
        if ok then
            for _, v in ipairs(list) do
                if type(v) == "table" and rawget(v, "BT_Training") ~= nil and rawget(v, "StatAbbreviations") ~= nil then
                    Live.cds = v
                    -- found late (just joined): refresh the spots from it now
                    if Live.syncAreas then task.defer(pcall, Live.syncAreas) end
                    return v
                end
            end
        end
    end
    local mods = ReplicatedStorage:FindFirstChild("Modules")
    local mod = mods and mods:FindFirstChild("ClientDataStorage_Module")
    if mod then
        local ok, r = pcall(require, mod)
        if ok and type(r) == "table" and r.BT_Training then Live.cds = r; if Live.syncAreas then task.defer(pcall, Live.syncAreas) end; return r end
    end
    return nil
end

-- Same check as the game's guide (canUseArea): the area's own requirements, and for Body
-- Toughness either 2x the area's damage (no chain) or chain.AreaStartBT x 2.65^(area-1).
function Live.btAreaReq(i, chain)
    local cds = Live.gameData()
    local list = cds and cds.BT_Training
    local area = list and list[i]
    if not area then return nil end
    if chain and chain > 0 then
        local w = cds.BT_Weight and cds.BT_Weight[chain]
        -- each chain has its own growth since the December update (2.65 if missing)
        return w and w.AreaStartBT and w.AreaStartBT * (w.ReqGrowth or 2.65) ^ (i - 1) or nil
    end
    return (area.Damage or 0) * 2
end
function Live.areaOtherReqsMet(area, d)
    local qn = d.QuestData and d.QuestData.MainQuest and (d.QuestData.MainQuest.No or 0) or 0
    for k, v in pairs(area.Req or {}) do
        if k ~= "BeInPart" then
            if k == "MainQuest" then
                if qn < v then return false end
            elseif type(d[k]) ~= "number" or type(v) ~= "number" or d[k] < v then
                return false
            end
        end
    end
    return true
end

local function readStat(key)
    local d = plrData()
    local v = d and tonumber(d[DATA_FIELDS[key]])
    if v then return v end
    local pg = player:FindFirstChild("PlayerGui")
    local sg = pg and pg:FindFirstChild("ScreenGui")
    local menu = sg and sg:FindFirstChild("MenuFrame")
    local info = menu and menu:FindFirstChild("InfoFrame")
    local lbl = info and info:FindFirstChild(STAT_LABELS[key])
    if lbl and lbl:IsA("TextLabel") then
        return parseStat(lbl.Text)
    end
    return nil
end

------------------------------------------------------------------------
-- Training areas  (ordered worst -> best inside each stat)
--   req      = stat needed (nil = never used by autofarm)
--   pos      = exact standing position
--   part     = workspace path used for the position (+ offset)
--   esp      = workspace path highlighted in Guide mode
--   thumb    = workspace path shown as the picture
------------------------------------------------------------------------
local V3 = Vector3.new
-- zone = the game's real training volume (Map.Training_Collisions): used for "am I in it" checks,
--        highlighting, and as the standing spot when no pos is given
-- warn = the game's "Require : ..." sign (Map.Training_WarnBbGuis): requirement is read from it live
local C = "Map.Training_Collisions."
local W = "Map.Training_WarnBbGuis."
local TRAINING = {
    { key = "FS", name = "Fist Strength", areas = {
        { name = "Rock",       req = 0,    mult = "x10", zone = C .. "FistStrength.TrainingArea_2",
          part = "Map.Training_Decorations.FistStrength.TrainingRock", offset = V3(0, 10, 0),
          esp = "Map.Training_Decorations.FistStrength.TrainingRock",
          thumb = "Map.Training_Decorations.FistStrength.TrainingRock" },
        { name = "Crystal",    req = 0,    mult = "x100", zone = C .. "FistStrength.TrainingArea_3",
          pos = V3(-2288, 1944, 1048),
          esp = "Map.Training_Decorations.FistStrength.TrainingCrystal",
          thumb = "Map.Training_Decorations.FistStrength.TrainingCrystal" },
        { name = "Blue Star",  req = 1e9,  mult = "x1,000", zone = C .. "FistStrength.TrainingArea_4",
          warn = W .. "FistStrength.StarFSTraining1",
          part = "Map.TrainingArea.StarFSTraining1", offset = V3(0, 10, 0),
          esp = "Map.TrainingArea.StarFSTraining1", thumb = "Map.TrainingArea.StarFSTraining1" },
        { name = "Green Star", req = 1e11, mult = "x10,000", zone = C .. "FistStrength.TrainingArea_5",
          warn = W .. "FistStrength.StarFSTraining2",
          part = "Map.TrainingArea.StarFSTraining2", offset = V3(0, 10, 0),
          esp = "Map.TrainingArea.StarFSTraining2", thumb = "Map.TrainingArea.StarFSTraining2" },
        { name = "Red Star",   req = 1e13, mult = "x100,000", zone = C .. "FistStrength.TrainingArea_6",
          warn = W .. "FistStrength.StarFSTraining3",
          part = "Map.TrainingArea.StarFSTraining3", offset = V3(0, 10, 0),
          esp = "Map.TrainingArea.StarFSTraining3", thumb = "Map.TrainingArea.StarFSTraining3" },
    } },
    { key = "BT", name = "Body Toughness", areas = {
        { name = "Ice Bath",  req = 100, mult = "x5", zone = C .. "BodyToughness.Water", warn = W .. "BodyToughness.Water",
          part = "Map.Training_Decorations.BodyToughness.ColdBath.Water", offset = V3(0, 3, 0),
          esp = "Map.Training_Decorations.BodyToughness.ColdBath",
          thumb = "Map.Training_Decorations.BodyToughness.ColdBath" },
        { name = "Fire Bath", req = 1e4, mult = "x10", zone = C .. "BodyToughness.FirePart", warn = W .. "BodyToughness.FirePart",
          pos = V3(357, 264, -494),
          esp = { "Map.Training_Decorations.BodyToughness.FireBath", W .. "BodyToughness.FirePart" },
          thumb = { region = V3(356, 262, -494), size = V3(30, 12, 24),
                    folders = { "Map.Training_Decorations", "Map.TrainingArea" },
                    fakes = { { pos = V3(356, 261.6, -493), size = V3(21, 0.6, 15), color = Color3.fromRGB(255, 90, 20),
                                tip = Color3.fromRGB(255, 220, 80), transparency = 0.3, flames = 26 },
                              { pos = V3(356, 260.6, -493), size = V3(28, 0.4, 22), color = Color3.fromRGB(45, 42, 46),
                                transparency = 0, material = Enum.Material.Slate } } } },
        { name = "Iceberg",   req = 1e5, mult = "x20", zone = C .. "BodyToughness.IcePart", warn = W .. "BodyToughness.IcePart",
          esp = { "Map.Training_Decorations.BodyToughness.IceMountain", C .. "BodyToughness.IcePart" },
          thumb = "Map.Training_Decorations.BodyToughness.IceMountain" },
        { name = "Tornado",   req = 1e6, mult = "x50", zone = C .. "BodyToughness.TornadoTouchPart",
          warn = W .. "BodyToughness.TornadoTouchPart", pos = V3(-2300, 977, 1065),
          esp = { "Map.Respawns.1", W .. "BodyToughness.TornadoTouchPart" },
          thumb = "Map.Respawns.1" },
        { name = "Volcano",   req = 1e7, mult = "x100", zone = C .. "BodyToughness.LavaPart", warn = W .. "BodyToughness.LavaPart",
          pos = V3(-2011, 715, -1820),
          esp = "Map.Training_Decorations.BodyToughness.Volcano",
          thumb = { "Map.Training_Decorations.BodyToughness.Volcano",
                    fakes = { { pos = V3(-2047, 712, -1880), size = V3(120, 1, 112), color = Color3.fromRGB(255, 150, 30),
                                tip = Color3.fromRGB(255, 235, 120), transparency = 0.15, flames = 0 } } },
          -- card: side view from behind the volcano (town off to the side); focused: straight down on the top
          view = { yaw = math.rad(-135), pitch = math.rad(32), spin = true,
                   center = V3(-2030, 680, -1860), distScale = 0.55 },
          -- focused: down inside the crater, looking across the lava like standing at its edge
          focus = { pitch = math.rad(24), dist = 75, center = V3(-2047, 714, -1880) } },
        { name = "Hellfire Pit", req = 1e9,  mult = "x2,000", zone = C .. "BodyToughness.GreenFirePart",
          warn = W .. "BodyToughness.GreenFirePart", pos = V3(-248, 287, 984),
          esp = W .. "BodyToughness.GreenFirePart", thumb = { W .. "BodyToughness.GreenFirePart",
                fakes = { { pos = V3(-250, 284.3, 979), size = V3(19, 0.6, 10), color = Color3.fromRGB(40, 255, 90),
                            tip = Color3.fromRGB(200, 255, 140), transparency = 0.3, flames = 22 } } } },
        { name = "Green Acid",   req = 1e11, mult = "x40,000", zone = C .. "BodyToughness.AcidPart",
          warn = W .. "BodyToughness.AcidPart",
          esp = W .. "BodyToughness.AcidPart", thumb = { W .. "BodyToughness.AcidPart",
                fakes = { { pos = V3(-279, 283.2, 992), size = V3(29, 0.3, 13), color = Color3.fromRGB(60, 255, 60),
                            tip = Color3.fromRGB(200, 255, 120), transparency = 0.45, flames = 30, bubbles = true, flameSize = 0.45 } } } },
        { name = "Red Acid",     req = 1e13, mult = "x800,000", zone = C .. "BodyToughness.LavaPart2",
          warn = W .. "BodyToughness.LavaPart2",
          esp = W .. "BodyToughness.LavaPart2", thumb = { W .. "BodyToughness.LavaPart2",
                fakes = { { pos = V3(-279, 283.2, 1007), size = V3(28, 0.3, 13), color = Color3.fromRGB(255, 40, 20),
                            tip = Color3.fromRGB(255, 190, 60), transparency = 0.45, flames = 30, bubbles = true, flameSize = 0.45 } } } },
    } },
    { key = "PP", name = "Psychic Power", areas = {
        { name = "Psychic 1M",    req = 1e6,    pos = V3(-2543, 5487, -538),
          zone = C .. "PsychicPower.TrainingArea_3", warn = W .. "PsychicPower.PPTrainingPart1" },
        { name = "Psychic 1B",    req = 1e9,    pos = V3(-2571, 5502, -450),
          zone = C .. "PsychicPower.TrainingArea_4", warn = W .. "PsychicPower.PPTrainingPart2" },
        { name = "Psychic 1T",    req = 1e12,   pos = V3(-2587, 5520, -506),
          zone = C .. "PsychicPower.TrainingArea_5", warn = W .. "PsychicPower.PPTrainingPart3" },
        { name = "Waterfall (1Qa)", req = 1e15, pos = V3(-2569, 5417, -499),
          zone = C .. "PsychicPower.TrainingArea_6", warn = W .. "PsychicPower.PPTrainingPart4",
          esp = "Map.Training_Decorations.PsychicPower.Waterfall",
          thumb = "Map.Training_Decorations.PsychicPower.Waterfall" },
        { name = "Psychic 100Qa", req = 1e17,   pos = V3(-2571, 5518, -542),
          zone = C .. "PsychicPower.TrainingArea_7", warn = W .. "PsychicPower.TrainingArea_7" },
        { name = "Psychic 10Qi",  req = 1e19,   pos = V3(-2589, 5517, -454),
          zone = C .. "PsychicPower.TrainingArea_8", warn = W .. "PsychicPower.TrainingArea_8" },
        { name = "Psychic 1Sx",   req = 1e21,   pos = V3(-2603, 5554, -562),
          zone = C .. "PsychicPower.TrainingArea_9", warn = W .. "PsychicPower.TrainingArea_9" },
        { name = "Psychic 250Sx", req = 2.5e23, pos = V3(-2640, 5571, -436),
          zone = C .. "PsychicPower.TrainingArea_10", warn = W .. "PsychicPower.TrainingArea_10" },
        { name = "Psychic 60Sp",  req = 6e25,   pos = V3(-2631, 5551, -505),
          zone = C .. "PsychicPower.TrainingArea_11", warn = W .. "PsychicPower.TrainingArea_11" },
        { name = "Psychic 15Oc",  req = 1.5e28, pos = V3(-2739, 5636, -535),
          zone = C .. "PsychicPower.TrainingArea_12", warn = W .. "PsychicPower.TrainingArea_12" },
    } },
}
local TRAINING_BY_KEY = {}
for _, cat in ipairs(TRAINING) do TRAINING_BY_KEY[cat.key] = cat end

local STAT_KEY_BY_NAME = { ["Fist Strength"] = "FS", ["Body Toughness"] = "BT", ["Psychic Power"] = "PP",
    ["Movement Speed"] = "MS", ["Jump Force"] = "JF", ["Fist + Body (pool)"] = "FSBT" }
local TRAIN_TOOLS = { FS = "Fist Training", BT = "Push Up", PP = "Meditate" }

local function resolvePath(path)
    if typeof(path) == "Instance" then return path end
    if type(path) ~= "string" then return nil end
    local cur = workspace
    for seg in string.gmatch(path, "[^%.]+") do
        cur = cur:FindFirstChild(seg)
        if not cur then return nil end
    end
    return cur
end

-- A path, an Instance, or a list of either -> list of Instances that exist
local function resolveMany(src)
    local out = {}
    if type(src) == "table" and src.region then
        -- a box of the map: every visible part in it (so a pool comes with its walls and floor).
        -- Walks the folders by hand: a spatial query skips parts with CanQuery off, and the
        -- pools themselves (acid, lava) are exactly those.
        local half = src.size / 2
        for _, f in ipairs(src.folders or { "Map" }) do
            local root = resolvePath(f)
            for _, part in ipairs(root and root:GetDescendants() or {}) do
                if part:IsA("BasePart") and part.Transparency < 0.95 then
                    -- only parts that sit inside the box: long walls, roofs and the ground that
                    -- just pass through it would fill the picture
                    local d = part.Position - src.region
                    if math.abs(d.X) <= half.X and math.abs(d.Y) <= half.Y and math.abs(d.Z) <= half.Z
                        and part.Size.X <= src.size.X * 1.1 and part.Size.Y <= src.size.Y * 1.1
                        and part.Size.Z <= src.size.Z * 1.1 then
                        table.insert(out, part)
                        if #out >= 700 then return out end
                    end
                end
            end
        end
        return out
    end
    if type(src) == "table" then
        for _, p in ipairs(src) do
            local i = resolvePath(p)
            if i then table.insert(out, i) end
        end
    else
        local i = resolvePath(src)
        if i then table.insert(out, i) end
    end
    return out
end

local function instPosition(inst)
    if inst:IsA("BasePart") then return inst.Position end
    if inst:IsA("Model") then return inst:GetPivot().Position end
    return nil
end

local function areaCFrame(area)
    if area.pos then return CFrame.new(area.pos) end
    local inst = resolvePath(area.part)
    local p = inst and instPosition(inst)
    if p then return CFrame.new(p + (area.offset or Vector3.zero)) end
    -- no hand-picked spot: stand near the bottom of the game's own training volume
    local z = resolvePath(area.zone)
    if z and z:IsA("BasePart") then
        local up = math.min(3, z.Size.Y / 2)
        return CFrame.new(z.Position - Vector3.new(0, z.Size.Y / 2 - up, 0))
    end
    return nil
end

-- Is a point inside a training volume (with a little slack)?
local function inZone(pos, zonePath, slack)
    local z = resolvePath(zonePath)
    if not (z and z:IsA("BasePart")) then return nil end
    slack = slack or 2
    local lp = z.CFrame:PointToObjectSpace(pos)
    local h = z.Size / 2
    return math.abs(lp.X) <= h.X + slack and math.abs(lp.Y) <= h.Y + slack + 3 and math.abs(lp.Z) <= h.Z + slack
end

-- Arrived = inside the area's real volume if we know it, otherwise within ARRIVE_DIST of the spot
local function isAtSpot(pos, cf, zonePath)
    local inside = zonePath and inZone(pos, zonePath)
    if inside ~= nil then return inside end
    return (pos - cf.Position).Magnitude <= 15
end

-- Read the live requirement from the game's own "Require : 100B+ Body Toughness" sign
local function readWarnReq(path)
    local part = resolvePath(path)
    local bb = part and part:FindFirstChild("WarnBBGui")
    local lbl = bb and bb:FindFirstChild("TextLabel")
    if not lbl then return nil end
    local raw = tonumber(lbl:GetAttribute("NumRaw"))
    if raw then return raw end
    local after = string.match(lbl.Text, ":(.*)$")
    return after and parseStat(after) or nil
end

local function refreshRequirements()
    for _, cat in ipairs(TRAINING) do
        for _, a in ipairs(cat.areas) do
            if a.warn then
                local r = readWarnReq(a.warn)
                if r and r > 0 then a.req = r end
            end
        end
    end
end
pcall(refreshRequirements)

local function bestArea(key, value, margin)
    if not TRAINING_BY_KEY[key] then return nil end
    local best = nil
    local d = plrData()
    for _, a in ipairs(TRAINING_BY_KEY[key].areas) do
        -- spots also locked behind something else in the game's data (a quest, a gear trial...)
        local other = not (a.game and d) or Live.areaOtherReqsMet(a.game, d)
        local hot = Live.tooHot and Live.tooHot[a.name] and value < Live.tooHot[a.name]
        if a.req and value >= a.req * (margin or 1) and other and not hot then best = a end
    end
    return best
end

-- FS needed for each dumbbell tier (wiki values; replaced by the game's FS_Weight data on load)
local DUMBBELLS = { 250e12, 30e15, 3e18, 300e18, 35e21, 3.5e24, 400e24 }

-- The game rebalances its training spots in updates: take each spot's requirement from its
-- own "Require : X+" sign (NumRaw) and the game's training data, and add spots that are new
-- (e.g. Psychic areas 13-18 from the December update). Runs before the menus are built.
Live.tooHot, Live.bigHit = {}, {}
function Live.syncAreas()
    local cds = Live.gameData()
    local FIELD = { FS = "FistStrength", BT = "BodyToughness", PP = "PsychicPower" }
    local changed = 0
    for _, cat in ipairs(TRAINING) do
        for _, a in ipairs(cat.key == "BT" and {} or cat.areas) do
            local w = a.warn and resolvePath(a.warn)
            local lbl = w and w:FindFirstChild("WarnBBGui") and w.WarnBBGui:FindFirstChild("TextLabel")
            local raw = lbl and tonumber(lbl:GetAttribute("NumRaw"))
            if raw and raw ~= a.req then a.req = raw; changed += 1 end
        end
        local list = cds and cds[cat.key .. "_Training"]
        local field = FIELD[cat.key]
        if type(list) == "table" and field then
            for _, g in ipairs(list) do
                local part = type(g.Req) == "table" and g.Req.BeInPart
                if typeof(part) == "Instance" then
                    local found
                    for _, a in ipairs(cat.areas) do
                        if a.zone and resolvePath(a.zone) == part then found = a break end
                    end
                    local req = tonumber(g.Req[field])
                    if found then
                        found.game = g
                        if cat.key == "BT" and tonumber(g.Damage) then req = g.Damage * 2 end
                        if req and req ~= found.req then found.req = req; changed += 1 end
                    elseif cat.key == "PP" and req and part:IsA("BasePart") then
                        local signPart = resolvePath("Map.Training_WarnBbGuis.PsychicPower." .. part.Name)
                        table.insert(cat.areas, {
                            name = "Psychic " .. formatNum(req), req = req, zone = part, game = g,
                            pos = part.Position - Vector3.new(0, part.Size.Y / 2 - 4, 0),
                            warn = signPart and ("Map.Training_WarnBbGuis.PsychicPower." .. part.Name) or nil,
                        })
                        changed += 1
                    end
                end
            end
        end
        table.sort(cat.areas, function(x, y) return (x.req or 0) < (y.req or 0) end)
        if cat.key == "FS" and cds and type(cds.FS_Weight) == "table" and #cds.FS_Weight > 0 then
            -- dumbbell tiers and their FS requirement (now 15+ of them)
            table.clear(DUMBBELLS)
            for i, w in ipairs(cds.FS_Weight) do
                DUMBBELLS[i] = tonumber(w.Req and w.Req.FistStrength) or math.huge
            end
        end
        -- "Psychic 15Oc"-style names follow the new requirement
        if cat.key == "PP" then
            for _, a in ipairs(cat.areas) do
                if a.req and string.match(a.name, "^Psychic %d") then a.name = "Psychic " .. formatNum(a.req) end
            end
        end
    end
    return changed
end
do
    local ok, n = pcall(Live.syncAreas)
    Live.areasSynced = ok and n or ("error: " .. tostring(n))
end

------------------------------------------------------------------------
-- Dumbbells (FS) and Chains (BT)  -- values from superpowertrainingsimulator.wiki
------------------------------------------------------------------------
-- FS needed for dumbbell (Weight) I..VII. Equipped with the "Fist Training2" tool.
-- (DUMBBELLS is declared above Live.syncAreas, which refreshes it from the game's data)

-- BT needed in each BT area while wearing chain I..IV ("BTWeight" tool).
-- Same order as the BT areas above: Ice, Fire, Iceberg, Tornado, Volcano, Hellfire, Green, Red.
local CHAINS = {
    { 25e12, 66.25e12, 175.5e12, 465.2e12, 1.232e15, 3.267e15, 8.657e15, 22.94e15 },
    { 60e15, 159e15, 421.3e15, 1.116e18, 2.958e18, 7.841e18, 20.77e18, 55.06e18 },
    { 150e18, 397.5e18, 1.053e21, 2.791e21, 7.397e21, 19.60e21, 51.94e21, 137.6e21 },
    { 399.9e21, 1.059e24, 2.808e24, 7.443e24, 19.72e24, 52.27e24, 138.5e24, 367.0e24 },
}

-- Dumbbells work anywhere, so FS dumbbell training goes to this hidden spot.
-- Paste the coordinates here, e.g.  V3(123, 45, -678).  nil = train where you stand.
local FS_DUMBBELL_SPOT = V3(-360, 229, 1225)
-- (it's under the map on purpose: a safe spot)
function Live.dumbbellCFrame()
    return FS_DUMBBELL_SPOT and CFrame.new(FS_DUMBBELL_SPOT) or nil
end

-- Movement weights 1..9 (100 LB .. 10M TON): { MS needed, JF needed }  -- wiki
local WEIGHTS = {
    { 0, 500 }, { 5e3, 1e4 }, { 1e4, 2e4 }, { 5e4, 5e4 }, { 2.5e5, 2.5e5 },
    { 1e6, 1e6 }, { 5e6, 5e6 }, { 2.5e7, 2.5e7 }, { 1e8, 1e8 },
}

-- Heaviest movement weight your MS *and* JF allow
local function bestWeight()
    local ms, jf = readStat("MS"), readStat("JF")
    if not ms or not jf then return nil end
    local best
    for i, w in ipairs(WEIGHTS) do
        if ms >= w[1] and jf >= w[2] then best = i end
    end
    return best
end

-- Heaviest dumbbell your FS allows
local function bestDumbbell(fs)
    fs = fs or readStat("FS")
    if not fs then return nil end
    -- same pick as the game's own findBestFSWeight: the last tier whose FS and main-quest
    -- requirements you meet (tiers come from the game's FS_Weight data)
    local d = plrData()
    local qn = d and d.QuestData and d.QuestData.MainQuest and (d.QuestData.MainQuest.No or 0) or 0
    local cds = Live.gameData()
    local list = cds and cds.FS_Weight
    local best
    for i, req in ipairs(DUMBBELLS) do
        local mq = list and list[i] and list[i].Req and tonumber(list[i].Req.MainQuest) or 0
        if fs >= req and qn >= mq then best = i end
    end
    -- one line per change, so a wrong pick shows what it was based on
    local sig = tostring(best) .. "|" .. #DUMBBELLS .. "|" .. tostring(list ~= nil)
    if sig ~= Live.lastBellSig then
        Live.lastBellSig = sig
        local nxt = best and DUMBBELLS[best + 1] or DUMBBELLS[1]
        -- (UI is declared further down, so its log is reached through Live)
        if Live.uiLog then Live.uiLog(string.format("[farm] dumbbell %s for FS %s (quest %d, %d tiers, %s data)%s", tostring(best or "none"),
            formatNum(fs), qn, #DUMBBELLS, list and "game" or "built-in",
            nxt and (" - next needs " .. formatNum(nxt)) or "")) end
    end
    return best
end

-- Heaviest chain you can wear (a chain can only be worn from its Ice Bath requirement)
local function bestChain(bt)
    bt = bt or readStat("BT")
    if not bt then return nil end
    local best
    for c, reqs in ipairs(CHAINS) do
        if bt >= reqs[1] then best = c end
    end
    return best
end

local function nextArea(key, value)
    if not TRAINING_BY_KEY[key] then return nil end
    local nxt = nil
    for _, a in ipairs(TRAINING_BY_KEY[key].areas) do
        if a.req and value < a.req and (not nxt or a.req < nxt.req) then nxt = a end
    end
    return nxt
end

------------------------------------------------------------------------
-- Noclip (reference counted so features don't fight each other)
------------------------------------------------------------------------
local Noclip = { reasons = {}, conn = nil }
local COLLIDE_PARTS = { Head = true, Torso = true, UpperTorso = true, LowerTorso = true }
function Noclip.set(reason, on)
    Noclip.reasons[reason] = on and true or nil
    local any = next(Noclip.reasons) ~= nil
    if any and not Noclip.conn then
        Noclip.conn = RunService.Stepped:Connect(function()
            local c = player.Character
            if not c then return end
            for _, p in ipairs(c:GetDescendants()) do
                if p:IsA("BasePart") then p.CanCollide = false end
            end
        end)
    elseif not any and Noclip.conn then
        Noclip.conn:Disconnect()
        Noclip.conn = nil
        local c = player.Character
        if c then
            for _, p in ipairs(c:GetDescendants()) do
                if p:IsA("BasePart") and COLLIDE_PARTS[p.Name] then p.CanCollide = true end
            end
        end
    end
end

------------------------------------------------------------------------
-- Tween travel (same stutter-tween as before)
------------------------------------------------------------------------
-- slider 6..20 (higher = slower), same mapping the old DiedTP slider used
local function sliderDuration(v)
    return 4 / (26 - math.clamp(tonumber(v) or 6, 6, 20))
end

local function tweenTo(part, targetCFrame, duration, easing)
    local tw = TweenService:Create(part, TweenInfo.new(duration, easing or Enum.EasingStyle.Linear,
        Enum.EasingDirection.InOut), { CFrame = targetCFrame })
    tw:Play()
    for _ = 1, 3 do
        task.wait(duration / 12)
        if tw.PlaybackState ~= Enum.PlaybackState.Playing then break end
        tw:Pause()
        task.wait(0.01)
        tw:Play()
    end
    local t0 = os.clock()
    local gen = Live.travelGen
    while tw.PlaybackState == Enum.PlaybackState.Playing and os.clock() - t0 < duration + 1 do
        if Live.travelGen ~= gen then tw:Cancel() break end -- a newer trip took over
        task.wait()
    end
    return tw
end

-- "Fly" travel style: actually take off with the game's own flight and fly up, across and down
-- at your real fly speed (from the game's data - fast with high JF and no leg weight). The
-- movement weight is taken off for the trip and put back after. Without flight unlocked it
-- falls back to the normal tween.
-- where to fly first for spots that are hard to fly straight into
local FLY_APPROACH = {
    -- Psychic islands: fly up to underneath them, then hop in
    { near = Vector3.new(-2600, 5500, -500), radius = 300, via = Vector3.new(-2552, 5325, -494) },
}
local function flyRoute(root, cf)
    local d = plrData()
    local flySpeed = d and tonumber(d.FlySpeed)
    if not (flySpeed and flySpeed > 0 and Live.canFly and Live.canFly()) then return false end
    if type(keypress) ~= "function" or type(keyrelease) ~= "function" then return false end
    local weight = Live.moveWeight
    if weight and weight > 0 then
        fire("EquipWeight_Request", 0)
        task.wait(0.4)
        d = plrData()
        flySpeed = (d and tonumber(d.FlySpeed)) or flySpeed
    end
    -- a flight that would take ages (slow fly speed, far away) isn't worth it: use the tween
    if (cf.Position - root.Position).Magnitude / flySpeed > (S.maxFlyTime or 12) then
        if weight and weight > 0 then fire("EquipWeight_Request", weight) end
        return false
    end
    local function flying() return gameG and gameG.Flying == true end
    if not flying() and Live.startFlying then pcall(Live.startFlying) end
    local t0 = os.clock()
    while not flying() and os.clock() - t0 < 2 do task.wait(0.05) end
    if not flying() then
        if weight and weight > 0 then fire("EquipWeight_Request", weight) end
        return false
    end

    -- Real flight, the way the game does it: while flying, holding W moves you at your fly
    -- speed in the direction the camera looks, and your character turns to face the camera.
    -- So point the camera at the destination and hold W - the game's own flight does the rest.
    root.Anchored = false
    local cam = workspace.CurrentCamera
    local oldType = cam.CameraType
    -- remember the view (angle + distance from you) to put it back after landing
    local oldRot = cam.CFrame - cam.CFrame.Position
    local oldOffset = cam.CFrame.Position - root.Position
    cam.CameraType = Enum.CameraType.Scriptable
    local to = cf.Position
    local legs = {}
    for _, ap in ipairs(FLY_APPROACH) do
        if (to - ap.near).Magnitude < ap.radius and (root.Position - ap.near).Magnitude > ap.radius then
            table.insert(legs, ap.via)
            break
        end
    end
    table.insert(legs, to)

    local ok = true
    for i, p in ipairs(legs) do
        local stopAt = math.max(4, flySpeed / 25)       -- about 2 frames of movement
        local limit = os.clock() + (p - root.Position).Magnitude / flySpeed * 2 + 3
        local best, bestAt = math.huge, os.clock()
        keypress(0x57)                                  -- W
        Live.holdingW = os.clock()
        local myGen = Live.travelGen
        -- in a pcall so an error mid-flight can never leave W held down (that flung you around)
        local okLoop = pcall(function()
            while root.Parent and flying() do
                if Live.travelGen ~= myGen then break end
                local pos = root.Position
                local dist = (p - pos).Magnitude
                if dist <= stopAt then break end
                if dist < best - 1 then best, bestAt = dist, os.clock() end
                if os.clock() > limit or os.clock() - bestAt > 1.5 then ok = false; break end -- stuck
                local dir = (p - pos).Unit
                -- camera a little behind and above you, looking at the destination
                cam.CFrame = CFrame.lookAt(pos - dir * 14 + Vector3.new(0, 4, 0), p)
                Live.holdingW = os.clock()
                RunService.RenderStepped:Wait()
            end
        end)
        if not okLoop then ok = false end
        keyrelease(0x57)
        Live.holdingW = nil
        if not ok or not root.Parent then break end
        if i < #legs then task.wait(Random.new():NextNumber(0.15, 0.4)) end
    end
    -- same angle and zoom as before the flight, just around where you are now (the camera
    -- script takes its angle from wherever the camera is when it's handed back)
    local function putBack()
        if root.Parent then cam.CFrame = CFrame.new(root.Position + oldOffset) * oldRot end
    end
    putBack()
    cam.CameraType = oldType
    putBack()
    RunService.RenderStepped:Wait()
    putBack()
    if weight and weight > 0 then fire("EquipWeight_Request", weight) end
    return ok
end

Live.travelGen = 0
function Live.cancelTravel()
    Live.travelGen = Live.travelGen + 1
end
-- W watchdog: if the flight that pressed W stopped updating (it ended some other way, or
-- the menu was opened mid-flight), let go of W so you don't keep flying off
task.spawn(function()
    while not S.Unloaded do
        task.wait(0.25)
        if Live.holdingW and os.clock() - Live.holdingW > 0.5 then
            Live.holdingW = nil
            pcall(keyrelease, 0x57)
        end
    end
    if Live.holdingW then pcall(keyrelease, 0x57) end
end)

local function travelDelay()
    local d = math.max(tonumber(S.travelDelay) or 1.5, 0.5)
    if d > 0 then task.wait(d * Random.new():NextNumber(0.7, 1.3)) end
end

-- Never end up inside a floor: if solid ground is just under (or above) the spot's feet
-- level, lift the spot so you stand on top of it.
local function standOnGround(cf, root)
    local char = root and root.Parent
    local hum = char and char:FindFirstChildOfClass("Humanoid")
    local standH = (hum and hum.HipHeight or 2) + (root and root.Size.Y / 2 or 1)
    local params = RaycastParams.new()
    params.FilterType = Enum.RaycastFilterType.Exclude
    params.FilterDescendantsInstances = { char }
    params.RespectCanCollide = true
    local hit = workspace:Raycast(cf.Position + Vector3.new(0, 4, 0), Vector3.new(0, -4 - standH - 2, 0), params)
    if hit then
        local y = hit.Position.Y + standH + 0.2
        if y > cf.Position.Y then
            return cf + Vector3.new(0, y - cf.Position.Y, 0)
        end
    end
    return cf
end

local travelling = false
-- Every trip starts with a short hop using the game's own Teleport skill (once it's unlocked:
-- main quest 9 + 10K Movement Speed), so you get its sound and flash like pressing the key.
-- Same remote and cooldown as the key; the hop is short so it's always in range.
function Live.teleportFlash(root, toPos)
    local d = plrData()
    local q = d and d.QuestData and d.QuestData.MainQuest
    if not (q and (q.No or 0) >= 9 and (tonumber(d.MovementSpeed) or 0) >= 10000) then return end
    local cd = d.Inventory and d.Inventory.x2SkillSpeed and 0.5 or 1
    if os.clock() - (Live.lastTpSkill or -99) < cd then return end
    local from = root.Position
    local off = toPos - from
    if off.Magnitude < 1 then return end
    local aim = from + off.Unit * math.min(off.Magnitude, 40)
    -- never toward somewhere under the map (the hiding spot): the game's teleport checks for
    -- that and moves you back up ("You were under the map")
    local function covered(p)
        local up = workspace:Raycast(p, Vector3.new(0, 300, 0))
        return up and up.Instance.CanCollide and up.Instance.Transparency < 0.9
    end
    if covered(toPos) or covered(aim) or covered(from) then return end
    Live.lastTpSkill = os.clock()
    -- the key sends a 3rd "true" when the mouse isn't on anything (aiming at the sky)
    if workspace:Raycast(aim + Vector3.new(0, 3, 0), Vector3.new(0, -8, 0)) then
        fire("Skill_Teleport", aim)
    else
        fire("Skill_Teleport", aim, true)
    end
    local t0 = os.clock()
    repeat task.wait(0.05) until (root.Position - from).Magnitude > 5 or os.clock() - t0 > 0.4
end

local function travelTo(cf, sliderValue, quick)
    local root = getRoot()
    if not root then return false end
    if travelling then return false end
    -- Live.cancelTravel() (switching what you farm, turning a farm off) stops this trip
    -- straight away, wait included, instead of making you sit through it first.
    local gen = Live.travelGen or 0
    cf = standOnGround(cf, root)
    travelling = true
    -- wait before moving, but give up straight away if another trip is asked for meanwhile
    -- quick = moving on to another spot while alive (switching stat): a short pause like a
    -- player deciding where to go. The full wait is for going back after dying.
    local d = quick and Random.new():NextNumber(0.3, 0.8)
        or math.max(tonumber(S.travelDelay) or 1.5, 0.5) * Random.new():NextNumber(0.7, 1.3)
    local w0 = os.clock()
    while os.clock() - w0 < d do
        if Live.travelGen ~= gen then travelling = false; return false end
        task.wait(0.05)
    end
    root = getRoot()
    if not root then travelling = false; return false end
    Noclip.set("travel", true)
    pcall(Live.teleportFlash, root, cf.Position)
    local flew = Live.travelGen == gen and S.travelStyle == "Fly" and flyRoute(root, cf)
    if not flew and Live.travelGen == gen then
        root.Anchored = true
        tweenTo(root, cf, sliderDuration(sliderValue))
    end
    if Live.travelGen ~= gen then
        -- replaced half way: stop here and let the new trip start from where you are
        if root.Parent then root.Anchored = false end
        Noclip.set("travel", false)
        travelling = false
        return false
    end
    if root.Parent then
        root.CFrame = cf
        root.AssemblyLinearVelocity = Vector3.zero
        root.Anchored = false
    end
    Noclip.set("travel", false)
    travelling = false
    return true
end

------------------------------------------------------------------------
-- GUI root
------------------------------------------------------------------------
local RGB = Color3.fromRGB
-- Each theme needs distinct colours per role (that's how live re-theming finds them).
local THEMES = {
    Midnight = {
        bg = RGB(9, 10, 14), card = RGB(19, 21, 28), cardFocus = RGB(27, 30, 40),
        item = RGB(31, 34, 45), itemHover = RGB(41, 45, 59), accent = RGB(90, 180, 255),
        text = RGB(236, 238, 243), sub = RGB(138, 144, 158), off = RGB(52, 56, 70),
        good = RGB(110, 220, 140), bad = RGB(240, 110, 110),
        panelTop = RGB(26, 29, 40), panelBottom = RGB(12, 13, 18),
    },
    Slate = {
        bg = RGB(14, 15, 21), card = RGB(36, 40, 54), cardFocus = RGB(46, 51, 68),
        item = RGB(54, 59, 78), itemHover = RGB(66, 72, 94), accent = RGB(92, 182, 255),
        text = RGB(237, 239, 244), sub = RGB(150, 155, 168), off = RGB(64, 68, 82),
        good = RGB(110, 221, 140), bad = RGB(240, 111, 110),
        panelTop = RGB(78, 88, 118), panelBottom = RGB(50, 56, 76),
    },
    Ocean = {
        bg = RGB(6, 14, 18), card = RGB(13, 30, 37), cardFocus = RGB(18, 41, 50),
        item = RGB(22, 47, 57), itemHover = RGB(30, 60, 72), accent = RGB(64, 214, 200),
        text = RGB(228, 243, 242), sub = RGB(128, 160, 164), off = RGB(42, 66, 74),
        good = RGB(112, 222, 141), bad = RGB(241, 112, 110),
        panelTop = RGB(18, 42, 52), panelBottom = RGB(7, 17, 22),
    },
    Crimson = {
        bg = RGB(14, 8, 10), card = RGB(30, 16, 20), cardFocus = RGB(42, 22, 27),
        item = RGB(48, 26, 32), itemHover = RGB(62, 33, 41), accent = RGB(255, 88, 104),
        text = RGB(244, 234, 236), sub = RGB(168, 136, 142), off = RGB(72, 46, 52),
        good = RGB(113, 223, 142), bad = RGB(255, 160, 90),
        panelTop = RGB(44, 22, 28), panelBottom = RGB(16, 9, 11),
    },
    Violet = {
        bg = RGB(11, 9, 17), card = RGB(24, 19, 36), cardFocus = RGB(33, 26, 50),
        item = RGB(38, 30, 57), itemHover = RGB(49, 39, 73), accent = RGB(172, 122, 255),
        text = RGB(239, 235, 246), sub = RGB(150, 140, 170), off = RGB(60, 52, 80),
        good = RGB(114, 224, 143), bad = RGB(242, 113, 111),
        panelTop = RGB(34, 27, 52), panelBottom = RGB(13, 11, 20),
    },
}
THEMES.Emerald = {
    bg = RGB(7, 14, 10), card = RGB(15, 30, 22), cardFocus = RGB(21, 42, 30),
    item = RGB(25, 48, 35), itemHover = RGB(33, 62, 45), accent = RGB(60, 220, 130),
    text = RGB(232, 245, 237), sub = RGB(132, 165, 146), off = RGB(44, 70, 55),
    good = RGB(120, 230, 160), bad = RGB(243, 114, 112),
    panelTop = RGB(20, 42, 30), panelBottom = RGB(8, 16, 11),
}
THEMES.Sunset = {
    bg = RGB(16, 10, 8), card = RGB(36, 21, 16), cardFocus = RGB(50, 29, 21),
    item = RGB(57, 33, 24), itemHover = RGB(73, 42, 31), accent = RGB(255, 140, 60),
    text = RGB(250, 238, 230), sub = RGB(180, 148, 132), off = RGB(84, 56, 45),
    good = RGB(115, 225, 144), bad = RGB(255, 96, 96),
    panelTop = RGB(58, 28, 20), panelBottom = RGB(20, 10, 9),
}
THEMES.Rose = {
    bg = RGB(15, 9, 13), card = RGB(33, 19, 29), cardFocus = RGB(46, 26, 40),
    item = RGB(53, 30, 46), itemHover = RGB(68, 38, 59), accent = RGB(255, 120, 190),
    text = RGB(248, 236, 244), sub = RGB(176, 142, 162), off = RGB(80, 52, 70),
    good = RGB(116, 226, 145), bad = RGB(244, 115, 113),
    panelTop = RGB(46, 24, 38), panelBottom = RGB(17, 10, 15),
}
THEMES.Gold = {
    bg = RGB(13, 12, 8), card = RGB(29, 26, 16), cardFocus = RGB(41, 36, 21),
    item = RGB(47, 42, 25), itemHover = RGB(61, 54, 32), accent = RGB(255, 200, 60),
    text = RGB(247, 242, 228), sub = RGB(170, 160, 128), off = RGB(74, 66, 44),
    good = RGB(117, 227, 146), bad = RGB(245, 116, 114),
    panelTop = RGB(42, 36, 18), panelBottom = RGB(15, 13, 8),
}
THEMES.Ice = {
    bg = RGB(8, 12, 18), card = RGB(18, 27, 40), cardFocus = RGB(25, 38, 56),
    item = RGB(30, 45, 65), itemHover = RGB(39, 58, 83), accent = RGB(150, 220, 255),
    text = RGB(238, 246, 252), sub = RGB(140, 160, 182), off = RGB(52, 68, 88),
    good = RGB(118, 228, 147), bad = RGB(246, 117, 115),
    panelTop = RGB(26, 40, 60), panelBottom = RGB(9, 13, 20),
}
THEMES.Mono = {
    bg = RGB(10, 10, 10), card = RGB(24, 24, 24), cardFocus = RGB(34, 34, 34),
    item = RGB(40, 40, 40), itemHover = RGB(52, 52, 52), accent = RGB(235, 235, 235),
    text = RGB(250, 250, 250), sub = RGB(150, 150, 150), off = RGB(66, 66, 66),
    good = RGB(119, 229, 148), bad = RGB(247, 118, 116),
    panelTop = RGB(32, 32, 32), panelBottom = RGB(12, 12, 12),
}
THEMES.Toxic = {
    bg = RGB(9, 13, 6), card = RGB(20, 28, 12), cardFocus = RGB(28, 40, 16),
    item = RGB(33, 46, 19), itemHover = RGB(43, 60, 25), accent = RGB(170, 255, 40),
    text = RGB(240, 250, 228), sub = RGB(150, 170, 122), off = RGB(58, 74, 40),
    good = RGB(121, 231, 149), bad = RGB(248, 119, 117),
    panelTop = RGB(30, 44, 14), panelBottom = RGB(10, 14, 6),
}
local THEME_ORDER = { "Midnight", "Slate", "Ocean", "Crimson", "Violet", "Emerald", "Sunset", "Rose", "Gold", "Ice", "Mono", "Toxic" }
local THEME = {}
for k, v in pairs(THEMES.Midnight) do THEME[k] = v end

-- Every Color3 property set through create() that matches a theme colour is remembered,
-- so applyTheme() can recolour the whole UI live.
local themed = {}
local function colorRole(c)
    for role, v in pairs(THEME) do
        if v == c then return role end
    end
    return nil
end

local function create(class, props, children)
    local inst = Instance.new(class)
    for k, v in pairs(props or {}) do
        if k ~= "Parent" then
            inst[k] = v
            if typeof(v) == "Color3" then
                local role = colorRole(v)
                if role then table.insert(themed, { inst, k, role }) end
            end
        end
    end
    for _, c in ipairs(children or {}) do c.Parent = inst end
    if props and props.Parent then inst.Parent = props.Parent end
    return inst
end
local function corner(r) return create("UICorner", { CornerRadius = UDim.new(0, r or 8) }) end
local function stroke(color, transp, thick)
    return create("UIStroke", { Color = color, Transparency = transp or 0.85, Thickness = thick or 1, ApplyStrokeMode = Enum.ApplyStrokeMode.Border })
end
local function tw(inst, t, props, style)
    local x = TweenService:Create(inst, TweenInfo.new(t, style or Enum.EasingStyle.Quint, Enum.EasingDirection.Out), props)
    x:Play()
    return x
end
local function text(parent, props)
    local base = {
        BackgroundTransparency = 1, Font = Enum.Font.GothamMedium, TextSize = 13,
        TextColor3 = THEME.text, TextXAlignment = Enum.TextXAlignment.Left,
        TextTruncate = Enum.TextTruncate.AtEnd, Parent = parent,
    }
    for k, v in pairs(props) do base[k] = v end
    local lbl = create("TextLabel", base)
    -- one-line labels shrink their text (down to 9) to fit instead of cutting it to "..."
    if not base.TextWrapped and not base.TextScaled then
        local max = base.TextSize
        local TS = game:GetService("TextService")
        local function fit()
            local w = lbl.AbsoluteSize.X
            if w < 4 or lbl.Text == "" then return end
            local size = max
            while size > 9 do
                local ok, b = pcall(TS.GetTextSize, TS, lbl.Text, size, lbl.Font, Vector2.new(10000, 100))
                if not ok or b.X <= w then break end
                size = size - 1
            end
            if lbl.TextSize ~= size then lbl.TextSize = size end
        end
        lbl:GetPropertyChangedSignal("Text"):Connect(fit)
        lbl:GetPropertyChangedSignal("AbsoluteSize"):Connect(fit)
        task.defer(fit)
    end
    return lbl
end

local gui = create("ScreenGui", {
    Name = "SPTSGui", ResetOnSpawn = false, IgnoreGuiInset = true,
    ZIndexBehavior = Enum.ZIndexBehavior.Sibling, DisplayOrder = 50,
})
do (function()
    local parented = false
    if gethui then parented = pcall(function() gui.Parent = gethui() end) end
    if not parented then parented = pcall(function() gui.Parent = game:GetService("CoreGui") end) end
    if not parented then gui.Parent = player:WaitForChild("PlayerGui") end
end)() end

------------------------------------------------------------------------
-- Toasts
------------------------------------------------------------------------
local DOCK_H = 286
local ITEM_H, ITEM_PAD = 32, 5
local CARD_W, CARD_H = 270, 44 + ITEM_H * 4 + ITEM_PAD * 3 + 8
local CARD_GAP = CARD_W + 14
local UI = { sections = {}, cards = {}, index = 1, open = false }
local Flags = {}

local toast = text(gui, {
    AnchorPoint = Vector2.new(0.5, 1), Position = UDim2.new(0.5, 0, 1, -24),
    Size = UDim2.fromOffset(420, 30), BackgroundTransparency = 1, BackgroundColor3 = THEME.bg,
    TextXAlignment = Enum.TextXAlignment.Center, TextTransparency = 1, ZIndex = 50,
})
corner(15).Parent = toast
-- Session log written to workspace/SPTSGui/log_<UserId>.txt (handy for debugging)
local LOG_FILE = "SPTSGui/log_" .. player.UserId .. ".txt"
local logBuf = {}
function UI.log(msg)
    table.insert(logBuf, os.date("%H:%M:%S") .. "  " .. tostring(msg))
end
Live.uiLog = function(m) UI.log(m) end
task.spawn(function()
    if type(writefile) ~= "function" then return end
    pcall(function()
        if type(isfolder) == "function" and type(makefolder) == "function" and not isfolder("SPTSGui") then makefolder("SPTSGui") end
        writefile(LOG_FILE, "=== session " .. os.date("%Y-%m-%d %H:%M:%S") .. " ===\n")
    end)
    while gui.Parent do
        task.wait(5)
        if #logBuf > 0 then
            local chunk = table.concat(logBuf, "\n") .. "\n"
            table.clear(logBuf)
            pcall(function()
                if type(appendfile) == "function" then
                    appendfile(LOG_FILE, chunk)
                else
                    writefile(LOG_FILE, (isfile(LOG_FILE) and readfile(LOG_FILE) or "") .. chunk)
                end
            end)
        end
    end
end)

local toastToken = 0
function UI.notify(msg)
    UI.log(msg)
    toastToken = toastToken + 1
    local my = toastToken
    toast.Text = msg
    toast.Position = UDim2.new(0.5, 0, 1, UI.open and -(DOCK_H + 26) or -24)
    tw(toast, 0.2, { TextTransparency = 0, BackgroundTransparency = 0.15 })
    task.delay(2.6, function()
        if toastToken == my then tw(toast, 0.4, { TextTransparency = 1, BackgroundTransparency = 1 }) end
    end)
end

------------------------------------------------------------------------
-- Guide (arrow + ESP until you arrive)
------------------------------------------------------------------------
local ARRIVE_DIST = 15
local Guide = { active = nil }

local arrow = create("Frame", {
    Name = "GuideArrow", AnchorPoint = Vector2.new(0.5, 0.5), Size = UDim2.fromOffset(40, 40),
    BackgroundTransparency = 1, Visible = false, Parent = gui,
})
for _, sign in ipairs({ 1, -1 }) do
    create("Frame", {
        AnchorPoint = Vector2.new(0.5, 0.5), Size = UDim2.fromOffset(24, 6),
        Position = UDim2.new(0.5, 2, 0.5, sign * 7), Rotation = sign * 40,
        BackgroundColor3 = THEME.accent, BorderSizePixel = 0, Parent = arrow,
    }, { corner(3) })
end
local arrowLabel = text(gui, {
    AnchorPoint = Vector2.new(0.5, 0), Size = UDim2.fromOffset(220, 18), Visible = false,
    Font = Enum.Font.GothamBold, TextXAlignment = Enum.TextXAlignment.Center,
    TextStrokeTransparency = 0.4,
})

function Guide.clear()
    local g = Guide.active
    Guide.active = nil
    arrow.Visible = false
    arrowLabel.Visible = false
    if g then
        if g.marker then g.marker:Destroy() end
        if g.att0 then g.att0:Destroy() end
    end
end

function Guide.set(id, label, cf, espPath, autoClear)
    if Guide.active and Guide.active.id == id then return end
    Guide.clear()
    local g = { id = id, label = label, cf = cf, autoClear = autoClear }
    local marker = create("Part", {
        Name = "SPTSGuideMarker", Anchored = true, CanCollide = false, CanQuery = false, CanTouch = false,
        Shape = Enum.PartType.Ball, Size = Vector3.new(3, 3, 3), Material = Enum.Material.Neon,
        Color = THEME.accent, Transparency = 0.25, CFrame = cf,
    })
    local att1 = create("Attachment", { Parent = marker })
    local bb = create("BillboardGui", {
        Size = UDim2.fromOffset(220, 40), StudsOffset = Vector3.new(0, 4, 0), AlwaysOnTop = true, Parent = marker,
    })
    g.bbLabel = text(bb, {
        Size = UDim2.fromScale(1, 1), Font = Enum.Font.GothamBold, TextSize = 15,
        TextXAlignment = Enum.TextXAlignment.Center, TextStrokeTransparency = 0.3, Text = label,
    })
    local espList = resolveMany(espPath)
    if #espList == 0 then espList = { marker } end
    for _, espInst in ipairs(espList) do
        create("Highlight", {
            Adornee = espInst, FillColor = THEME.accent, FillTransparency = 0.65,
            OutlineColor = THEME.accent, OutlineTransparency = 0,
            DepthMode = Enum.HighlightDepthMode.AlwaysOnTop, Parent = marker,
        })
    end
    g.beam = create("Beam", {
        Attachment1 = att1, FaceCamera = true, Width0 = 0.35, Width1 = 0.35,
        Color = ColorSequence.new(THEME.accent), LightEmission = 1,
        Transparency = NumberSequence.new(0.2), Parent = marker,
    })
    marker.Parent = workspace.CurrentCamera
    g.marker = marker
    Guide.active = g
end

track(RunService.RenderStepped:Connect(function()
    local g = Guide.active
    if not g then return end
    local root = getRoot()
    if not root then return end
    if not g.att0 or g.att0.Parent ~= root then
        if g.att0 then g.att0:Destroy() end
        g.att0 = create("Attachment", { Name = "SPTSGuideAtt", Parent = root })
        g.beam.Attachment0 = g.att0
    end
    local target = g.cf.Position
    local dist = (root.Position - target).Magnitude
    g.bbLabel.Text = string.format("%s\n%d studs", g.label, math.floor(dist))
    if g.autoClear and dist <= ARRIVE_DIST then
        Guide.clear()
        UI.notify("Arrived at " .. g.label)
        return
    end
    local cam = workspace.CurrentCamera
    local vp = cam.ViewportSize
    local sp = cam:WorldToViewportPoint(target)
    local center = vp / 2
    local dir = Vector2.new(sp.X, sp.Y) - center
    if sp.Z < 0 then dir = -dir end
    if dir.Magnitude < 1 then dir = Vector2.new(0, -1) end
    local ang = math.atan2(dir.Y, dir.X)
    arrow.Visible = true
    arrow.Position = UDim2.fromOffset(center.X + math.cos(ang) * 140, center.Y + math.sin(ang) * 140)
    arrow.Rotation = math.deg(ang)
    arrowLabel.Visible = true
    arrowLabel.Position = UDim2.fromOffset(center.X + math.cos(ang) * 140, center.Y + math.sin(ang) * 140 + 24)
    arrowLabel.Text = string.format("%s  %dm", g.label, math.floor(dist))
end))

------------------------------------------------------------------------
-- Thumbnails
------------------------------------------------------------------------
-- Every preview slowly spins; drag one with the mouse to rotate it yourself.
local Spinners = setmetatable({}, { __mode = "k" })

local function updateSpinCam(sp)
    local offset = (CFrame.Angles(0, sp.yaw, 0) * CFrame.Angles(-sp.pitch, 0, 0)):VectorToWorldSpace(Vector3.new(0, 0, sp.dist))
    sp.cam.CFrame = CFrame.lookAt(sp.center + offset, sp.center)
end

local function setThumb(holder, source, forceVisible)
    if not holder then return false end
    local insts = resolveMany(source)
    if #insts == 0 then return false end
    local ok = pcall(function()
        for _, c in ipairs(holder:GetChildren()) do
            if c:IsA("ViewportFrame") then c:Destroy() end
        end
        -- every source is copied into one model, keeping its real in-game rotation
        -- (re-pivoting to an empty CFrame is what turned the Crystal sideways)
        local clone = Instance.new("Model")
        for _, inst in ipairs(insts) do
            local c
            if inst.Archivable then
                c = inst:Clone()
            else
                -- player characters are not archivable; flip it for a moment so we can copy them
                inst.Archivable = true
                c = inst:Clone()
                inst.Archivable = false
            end
            if c then
                c.Parent = clone
            end
        end
        -- fire / glow is particles in the game, which previews can't draw: stand-in neon shapes
        if type(source) == "table" and source.fakes then
            for fi, f in ipairs(source.fakes) do
                local glow = Instance.new("Part")
                glow.Anchored, glow.CanCollide = true, false
                glow.Material = f.material or Enum.Material.Neon
                glow.Color, glow.Transparency = f.color, f.transparency or 0.35
                glow.Size, glow.CFrame = f.size, CFrame.new(f.pos)
                glow:SetAttribute("Fake", true)
                glow.Parent = clone
                local rnd = Random.new(fi * 7919)
                for _ = 1, f.flames or 0 do
                    local fl = Instance.new("Part")
                    fl.Anchored, fl.CanCollide = true, false
                    fl.Material = Enum.Material.Neon
                    fl.Shape = Enum.PartType.Ball
                    local sc = f.flameSize or 1
                    local h = rnd:NextNumber(1.2, 3.2) * sc
                    fl.Size = f.bubbles and Vector3.new(h, h * 0.55, h) or Vector3.new(h * 0.7, h, h * 0.7)
                    fl.Color = f.color:Lerp(f.tip or Color3.new(1, 1, 0.6), rnd:NextNumber(0, 0.8))
                    fl.Transparency = rnd:NextNumber(0.15, 0.45)
                    fl:SetAttribute("Fake", true)
                    fl.CFrame = CFrame.new(f.pos + Vector3.new(
                        rnd:NextNumber(-f.size.X / 2, f.size.X / 2) * 0.9,
                        f.size.Y / 2 + (f.bubbles and h * 0.15 or h / 2 - 0.3),
                        rnd:NextNumber(-f.size.Z / 2, f.size.Z / 2) * 0.9))
                    fl.Parent = clone
                end
            end
        end
        local hasPart = false
        for _, d in ipairs(clone:GetDescendants()) do
            if d:IsA("LuaSourceContainer") or d:IsA("Sound") then
                d:Destroy()
            else
                if d:IsA("BasePart") then
                    hasPart = true
                    -- Glass / ForceField don't show up in a preview (the green acid vanished)
                    if d.Material == Enum.Material.Glass or d.Material == Enum.Material.ForceField then
                        d.Material = Enum.Material.SmoothPlastic
                        d.Transparency = math.min(d.Transparency, 0.25)
                    end
                end
                if forceVisible then
                    -- invisible players: make the copy solid again (but keep the root part hidden)
                    -- only body parts and accessories: the BT weight's MainPart is meant to be
                    -- invisible (that was the grey box over the chest)
                    local owner = d.Parent
                    local bodyish = owner and (owner:FindFirstChildOfClass("Humanoid") or owner:IsA("Accessory"))
                    if d:IsA("BasePart") and bodyish and d.Name ~= "HumanoidRootPart" and d.Transparency >= 0.3
                        and not d:GetAttribute("PreviewHidden") then
                        d.Transparency = 0
                    elseif d:IsA("Decal") and d.Transparency >= 0.3 and owner and owner:IsA("BasePart") and owner.Name == "Head" then
                        d.Transparency = 0
                    end
                end
            end
        end
        if not hasPart then
            clone:Destroy()
            error("nothing to show")
        end
        -- trigger / touch parts are often fully see-through: show them as a ghost so there's something to see
        local allHidden = true
        for _, d in ipairs(clone:GetDescendants()) do
            if d:IsA("BasePart") and d.Transparency < 0.95 and not d:GetAttribute("Fake") then allHidden = false break end
        end
        if allHidden then
            for _, d in ipairs(clone:GetDescendants()) do
                if d:IsA("BasePart") and not d:GetAttribute("Fake") then d.Transparency = 0.4 end
            end
        end
        local vp = create("ViewportFrame", {
            Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Active = true,
            Ambient = Color3.fromRGB(200, 200, 200), LightColor = Color3.new(1, 1, 1), Parent = holder,
        }, { corner(8) })
        local bbCf, size = clone:GetBoundingBox()
        local origin = bbCf.Position
        if type(source) == "table" and source.region then
            origin, size = source.region, source.size
        end
        clone:TranslateBy(-origin)
        local center = Vector3.zero
        clone.Parent = vp
        local cam = Instance.new("Camera")
        cam.FieldOfView = 45
        cam.Parent = vp
        vp.CurrentCamera = cam
        local maxD = math.max(size.X, size.Y, size.Z)
        local sp = {
            cam = cam, center = center, vp = vp, offset = -origin,
            dist = (maxD / 2) / math.tan(math.rad(22.5)) + maxD * 0.25,
            yaw = math.rad(35), pitch = math.rad(18), dragging = false,
        }
        if type(source) == "table" and source.region then sp.pitch = math.rad(38) end -- look down into pools
        sp.homeDist, sp.homeCenter = sp.dist, sp.center
        -- player previews move with the real player (pose, animations, turning)
        if #insts == 1 and insts[1]:IsA("Model") and insts[1]:FindFirstChildOfClass("Humanoid") then
            local realRoot = insts[1]:FindFirstChild("HumanoidRootPart")
            local realParts, cloneParts = {}, {}
            for _, d in ipairs(insts[1]:GetDescendants()) do
                if d:IsA("BasePart") then table.insert(realParts, d) end
            end
            for _, d in ipairs(clone:GetDescendants()) do
                if d:IsA("BasePart") then table.insert(cloneParts, d) end
            end
            local cloneRoot = clone:FindFirstChild("HumanoidRootPart", true)
            if realRoot and cloneRoot and #realParts == #cloneParts then
                local pairsList = {}
                for i, rp in ipairs(realParts) do
                    if rp.Name == cloneParts[i].Name then table.insert(pairsList, { cloneParts[i], rp }) end
                end
                sp.live = { root = realRoot, rootPos = cloneRoot.Position, pairs = pairsList }
            end
        end
        Spinners[holder] = sp
        updateSpinCam(sp)
        vp.InputBegan:Connect(function(input)
            if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
                sp.dragging = true
                sp.last = input.Position
            end
        end)
    end)
    return ok
end

track(UIS.InputChanged:Connect(function(input)
    if input.UserInputType ~= Enum.UserInputType.MouseMovement and input.UserInputType ~= Enum.UserInputType.Touch then return end
    for _, sp in pairs(Spinners) do
        if sp.dragging and sp.last then
            local d = input.Position - sp.last
            sp.last = input.Position
            sp.yaw = sp.yaw - d.X * 0.012
            sp.pitch = math.clamp(sp.pitch + d.Y * 0.012, math.rad(-80), math.rad(80))
            updateSpinCam(sp)
        end
    end
end))
track(UIS.InputEnded:Connect(function(input)
    if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
        for _, sp in pairs(Spinners) do sp.dragging = false end
    end
end))

------------------------------------------------------------------------
-- Dock / carousel
------------------------------------------------------------------------
local OPEN_POS = UDim2.new(0.5, 0, 1, 0)
local CLOSED_POS = UDim2.new(0.5, 0, 1, DOCK_H + 20)
local dockAtTop = false

local dock = create("Frame", {
    Name = "Dock", AnchorPoint = Vector2.new(0.5, 1), Size = UDim2.new(0.72, 0, 0, DOCK_H),
    Position = CLOSED_POS, BackgroundTransparency = 1, Visible = false, Parent = gui,
}, {
    -- centred panel, not full width
    create("UISizeConstraint", { MinSize = Vector2.new(CARD_GAP * 2 + 60, DOCK_H), MaxSize = Vector2.new(CARD_GAP * 4 + 80, DOCK_H) }),
})
local modalBtn = create("TextButton", { Size = UDim2.fromOffset(0, 0), BackgroundTransparency = 1, Text = "", Parent = dock })

-- background panel attached to the bottom edge (extends below the screen so only the top corners are round)
local dockBg = create("Frame", {
    Name = "Background", Size = UDim2.new(1, 0, 1, 20), Position = UDim2.fromOffset(0, 0),
    -- white base so the gradient colours show as-is (a gradient multiplies the background colour)
    BackgroundColor3 = Color3.new(1, 1, 1), BackgroundTransparency = 0.04, ZIndex = 0, Parent = dock,
}, { corner(18), stroke(THEME.accent, 0.6, 1) })
local dockGradient = create("UIGradient", {
    Rotation = 90, Color = ColorSequence.new(THEME.panelTop, THEME.panelBottom), Parent = dockBg,
})
dockBg.Active = true

UI.repaints = {}

-- 3D previews are the slow part of loading (each one copies a model), so they are built
-- one per frame in the background after the UI is already up
local thumbQueue = {}
function UI.queueThumb(fn)
    table.insert(thumbQueue, fn)
end
task.spawn(function()
    while gui.Parent do
        local fn = table.remove(thumbQueue, 1)
        if fn then
            pcall(fn)
            task.wait()
        else
            task.wait(0.25)
        end
    end
end)
function UI.applyTheme(name)
    local t = THEMES[name]
    if not t then return end
    for k, v in pairs(t) do THEME[k] = v end
    local alive = {}
    for _, e in ipairs(themed) do
        if e[1]:IsDescendantOf(game) then
            e[1][e[2]] = THEME[e[3]]
            table.insert(alive, e)
        end
    end
    themed = alive
    dockGradient.Color = ColorSequence.new(THEME.panelTop, THEME.panelBottom)
    for _, fn in ipairs(UI.repaints) do pcall(fn) end
    UI.layout()
end

track(RunService.RenderStepped:Connect(function(dt)
    if not dock.Visible then return end
    for holder, sp in pairs(Spinners) do
        local card = holder.Parent
        -- only spin previews on cards that are actually showing
        if not sp.dragging and sp.vp.Parent and card and card:IsA("GuiObject") and card.Visible then
            if not sp.noSpin then sp.yaw = sp.yaw + dt * (UI.spinSpeed or 0.5) end
            updateSpinCam(sp)
        end
        local live = sp.live
        if live and card and card:IsA("GuiObject") and card.Visible and live.root.Parent then
            local rootPos = live.root.Position
            for _, pr in ipairs(live.pairs) do
                local real = pr[2]
                if real.Parent then pr[1].CFrame = (real.CFrame - rootPos) + live.rootPos end
            end
        end
    end
end))

local topBar = create("Frame", {
    AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(0.5, 0, 0, 8), Size = UDim2.fromOffset(0, 30),
    AutomaticSize = Enum.AutomaticSize.X, BackgroundColor3 = THEME.bg, BackgroundTransparency = 0.08, Parent = dock,
}, {
    corner(17), stroke(THEME.text, 0.9),
    create("UIPadding", { PaddingLeft = UDim.new(0, 4), PaddingRight = UDim.new(0, 4) }),
    create("UIListLayout", {
        FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 4),
        VerticalAlignment = Enum.VerticalAlignment.Center, SortOrder = Enum.SortOrder.LayoutOrder,
    }),
})

local strip = create("Frame", {
    Position = UDim2.fromOffset(8, 42), Size = UDim2.new(1, -16, 0, CARD_H + 4), BackgroundTransparency = 1,
    ClipsDescendants = true, Parent = dock,
})

-- (info bar built inside its own function to keep the main script under Luau's 200-local limit)
local statLabels, tpChip, farmNextLbl, formatFull
do (function()
-- permanent info bar under the cards: avatar, name, total power + each stat
local infoBar = create("Frame", {
    AnchorPoint = Vector2.new(0.5, 1), Position = UDim2.new(0.5, 0, 1, -8), Size = UDim2.new(1, -16, 0, 34),
    BackgroundColor3 = THEME.bg, BackgroundTransparency = 0.25, Parent = dock,
}, {
    corner(10),
    create("UIPadding", { PaddingLeft = UDim.new(0, 5), PaddingRight = UDim.new(0, 10) }),
})
local infoLeft = create("Frame", {
    Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Parent = infoBar,
}, {
    create("UIListLayout", {
        FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 8),
        VerticalAlignment = Enum.VerticalAlignment.Center, SortOrder = Enum.SortOrder.LayoutOrder,
    }),
})
local avatar = create("ImageButton", {
    Size = UDim2.fromOffset(26, 26), BackgroundColor3 = THEME.item, LayoutOrder = 1, AutoButtonColor = true,
    Parent = infoLeft,
}, { corner(13), stroke(THEME.accent, 0.3, 1) })
Live.infoAvatar = avatar
Live.infoBar = infoBar
task.spawn(function()
    local ok, img = pcall(function()
        return Players:GetUserThumbnailAsync(player.UserId, Enum.ThumbnailType.HeadShot, Enum.ThumbnailSize.Size48x48)
    end)
    if ok then avatar.Image = img; Live.myHeadshot = img end
end)
Live.infoName = text(infoLeft, {
    Size = UDim2.fromOffset(0, 26), AutomaticSize = Enum.AutomaticSize.X, LayoutOrder = 2,
    Font = Enum.Font.GothamBold, TextSize = 13, TextTruncate = Enum.TextTruncate.None,
    RichText = true,
    Text = string.format('%s <font color="#969BA8">@%s</font>', player.DisplayName, player.Name),
})
-- stat colours match the game's own "+X Fist Strength" popups
local STAT_COLORS = {
    TP = Color3.fromRGB(255, 255, 255),
    FS = Color3.fromRGB(255, 35, 35),
    BT = Color3.fromRGB(255, 92, 60),
    PP = Color3.fromRGB(70, 150, 255),
    MS = Color3.fromRGB(70, 220, 110),
    JF = Color3.fromRGB(255, 215, 40),
}
local function statChip(order, key)
    local chip = text(infoLeft, {
        Size = UDim2.fromOffset(0, 22), AutomaticSize = Enum.AutomaticSize.X, LayoutOrder = order,
        BackgroundTransparency = 0.2, BackgroundColor3 = THEME.item, TextSize = 12, RichText = true,
        TextTruncate = Enum.TextTruncate.None, TextXAlignment = Enum.TextXAlignment.Center, Text = "",
        TextColor3 = STAT_COLORS[key], Font = Enum.Font.GothamBold,
    }, nil)
    corner(11).Parent = chip
    create("UIPadding", { PaddingLeft = UDim.new(0, 8), PaddingRight = UDim.new(0, 8), Parent = chip })
    stroke(STAT_COLORS[key], 0.4, 1).Parent = chip
    local h = {}
    function h:Set(t) chip.Text = t end
    return h
end
tpChip = statChip(3, "TP")
statLabels = {
    FS = statChip(4, "FS"),
    BT = statChip(5, "BT"),
    PP = statChip(6, "PP"),
    MS = statChip(7, "MS"),
    JF = statChip(8, "JF"),
}
-- like the game's own list: 3 decimals + suffix, e.g. 12.013Sp, 8.684K
formatFull = function(n)
    if not n then return "?" end
    for _, p in ipairs(SUFFIX_ORDER) do
        if n >= p[2] then return string.format("%.3f", n / p[2]) .. p[1] end
    end
    return tostring(math.floor(n))
end
do (function()
    local lbl = text(infoBar, {
        AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, 0, 0.5, 0), Size = UDim2.fromOffset(300, 26),
        TextXAlignment = Enum.TextXAlignment.Right, TextSize = 11, TextColor3 = THEME.sub, Text = "",
    })
    lbl.TextScaled = false
    lbl.TextYAlignment = Enum.TextYAlignment.Center
    -- 1-3 lines: shrink the text so it always fits the bar
    lbl:GetPropertyChangedSignal("Text"):Connect(function()
        local n = select(2, string.gsub(lbl.Text, "\n", "")) + 1
        lbl.TextSize = n >= 3 and 8 or (n == 2 and 10 or 11)
    end)
    farmNextLbl = { Set = function(_, t) lbl.Text = t end }
end)() end

end)() end

local function cardIndex(card)
    for i, c in ipairs(UI.cards) do
        if c == card then return i end
    end
    return nil
end

function UI.layout()
    local current = UI.cards[UI.index]
    -- show every card that fits on screen (+1 each side so they slide in from the edge)
    local screenW = strip.AbsoluteSize.X
    if screenW < 10 then screenW = workspace.CurrentCamera.ViewportSize.X * 0.72 end
    local range = math.ceil((screenW / 2) / CARD_GAP) + 1
    local n = #UI.cards
    for i, c in ipairs(UI.cards) do
        -- the cards are a loop: past Settings comes Died TP again, so take the shortest way round
        local off = i - UI.index
        if off > n / 2 then off = off - n elseif off < -n / 2 then off = off + n end
        local a = math.abs(off)
        local goalPos = UDim2.new(0.5, off * CARD_GAP, 0.5, 0)
        -- a card that just wrapped to the other side jumps there instead of sliding across
        local wrapped = c.lastOff ~= nil and math.abs(off - c.lastOff) > n / 2
        c.lastOff = off
        if wrapped and c.frame.Visible then
            local side = off >= 0 and 1 or -1
            c.frame.Position = UDim2.new(0.5, (off + side) * CARD_GAP, 0.5, 0)
        end
        if a <= range then
            c.outOfRange = false
            if not c.frame.Visible then
                local side = off >= 0 and 1 or -1
                c.frame.Position = UDim2.new(0.5, (off + side) * CARD_GAP, 0.5, 0)
                c.scale.Scale = 0.9
                c.frame.Visible = true
            end
            c.frame.ZIndex = 10 - math.min(a, 9)
            -- overlay stays invisible; it only catches clicks on non-focused cards
            c.overlay.BackgroundTransparency = 1
            c.overlay.Visible = a ~= 0
            tw(c.frame, 0.35, { Position = goalPos, BackgroundColor3 = a == 0 and THEME.cardFocus or THEME.card })
            tw(c.scale, 0.35, { Scale = a == 0 and 1 or 0.94 })
            tw(c.stroke, 0.35, {
                Color = a == 0 and THEME.accent or THEME.text,
                Transparency = a == 0 and 0.2 or 0.88,
                Thickness = a == 0 and 2 or 1,
            })
        elseif c.frame.Visible then
            c.outOfRange = true
            if wrapped then c.frame.Visible = false end
            tw(c.frame, 0.3, { Position = goalPos })
            task.delay(0.3, function()
                if c.outOfRange then c.frame.Visible = false end
            end)
        end
    end
    for _, s in ipairs(UI.sections) do
        local on = current and current.section == s
        tw(s.pill, 0.2, {
            BackgroundTransparency = on and 0 or 1,
            TextColor3 = on and THEME.bg or THEME.sub,
        })
    end
end

function UI.go(delta)
    if #UI.cards == 0 then return end
    -- wraps around: left of the first card is the last one (Settings), and back again
    local n = (UI.index - 1 + delta) % #UI.cards + 1
    if n ~= UI.index then
        UI.index = n
        UI.layout()
    end
end

function UI.focusCard(card)
    local i = cardIndex(card)
    if i then
        UI.index = i
        UI.layout()
    end
end

function UI.rebuild()
    local focused = UI.cards[UI.index]
    local focusedSection = focused and focused.section
    UI.cards = {}
    for _, s in ipairs(UI.sections) do
        for _, c in ipairs(s.cards) do table.insert(UI.cards, c) end
    end
    local idx = focused and cardIndex(focused)
    if not idx and focusedSection and focusedSection.cards[1] then
        idx = cardIndex(focusedSection.cards[1])
    end
    UI.index = math.clamp(idx or 1, 1, math.max(#UI.cards, 1))
    UI.layout()
end

local function Section(name)
    local s = { name = name, cards = {} }
    s.pill = create("TextButton", {
        Size = UDim2.fromOffset(0, 26), AutomaticSize = Enum.AutomaticSize.X,
        BackgroundColor3 = THEME.accent, BackgroundTransparency = 1, AutoButtonColor = false,
        Font = Enum.Font.GothamBold, TextSize = 12, TextColor3 = THEME.sub, Text = name,
        LayoutOrder = #UI.sections + 1, Parent = topBar,
    }, { corner(13), create("UIPadding", { PaddingLeft = UDim.new(0, 12), PaddingRight = UDim.new(0, 12) }) })
    s.pill.MouseButton1Click:Connect(function()
        if s.cards[1] then UI.focusCard(s.cards[1]) end
    end)
    table.insert(UI.sections, s)
    return s
end

-- Search: the magnifier at the start of the tab bar opens a box; type anything (a card, a
-- toggle, a setting's name or even what a label says) and pick a result to jump to its card.
do (function()
    local holder = create("Frame", {
        Size = UDim2.fromOffset(26, 26), BackgroundColor3 = THEME.item, BackgroundTransparency = 0.3,
        LayoutOrder = -1, ClipsDescendants = true, Parent = topBar,
    }, { corner(13) })
    local icon = create("TextButton", {
        Size = UDim2.fromOffset(26, 26), BackgroundTransparency = 1, Text = "🔍", Font = Enum.Font.GothamBold,
        TextSize = 15, TextColor3 = THEME.sub, AutoButtonColor = false, Parent = holder,
    })
    local box = create("TextBox", {
        Position = UDim2.fromOffset(26, 0), Size = UDim2.new(1, -30, 1, 0), BackgroundTransparency = 1,
        Text = "", PlaceholderText = "Search...", PlaceholderColor3 = THEME.sub, TextColor3 = THEME.text,
        Font = Enum.Font.GothamMedium, TextSize = 12, TextXAlignment = Enum.TextXAlignment.Left,
        ClearTextOnFocus = false, Visible = false, Parent = holder,
    })
    local results = create("Frame", {
        AnchorPoint = Vector2.new(0.5, 0), Size = UDim2.fromOffset(360, 0), AutomaticSize = Enum.AutomaticSize.Y,
        BackgroundColor3 = THEME.bg, BackgroundTransparency = 0.04, Visible = false, ZIndex = 40, Parent = dock,
    }, {
        corner(10), stroke(THEME.accent, 0.4),
        create("UIPadding", { PaddingTop = UDim.new(0, 5), PaddingBottom = UDim.new(0, 5),
            PaddingLeft = UDim.new(0, 5), PaddingRight = UDim.new(0, 5) }),
        create("UIListLayout", { Padding = UDim.new(0, 3), SortOrder = Enum.SortOrder.LayoutOrder }),
    })
    local open = false
    local first = nil
    local function setOpen(v)
        open = v
        TweenService:Create(holder, TweenInfo.new(0.2, Enum.EasingStyle.Quad),
            { Size = UDim2.fromOffset(v and 190 or 26, 26) }):Play()
        if v then
            box.Visible = true
            box:CaptureFocus()
        else
            box.Text = ""
            results.Visible = false
            -- hidden while closed, or the start of "Search..." peeks out next to the icon
            task.delay(0.2, function() if not open then box.Visible = false end end)
        end
    end
    local function textsOf(card)
        local t = {}
        for _, d in ipairs(card.frame and card.frame:GetDescendants() or {}) do
            if (d:IsA("TextLabel") or d:IsA("TextButton")) and d.Text ~= "" and #d.Text < 80 then
                table.insert(t, d.Text)
            end
        end
        return t
    end
    local function go(card)
        setOpen(false)
        box:ReleaseFocus()
        UI.focusCard(card)
    end
    local function refresh()
        for _, c in ipairs(results:GetChildren()) do
            if c:IsA("TextButton") then c:Destroy() end
        end
        first = nil
        local q = string.lower(string.gsub(box.Text, "^%s+", ""))
        if q == "" then results.Visible = false return end
        local hits = {}
        for _, card in ipairs(UI.cards) do
            local title = tostring(card.title or "")
            local sec = card.section and card.section.name or ""
            local score, why
            if string.find(string.lower(title), q, 1, true) then
                score, why = 3, nil
            elseif string.find(string.lower(sec), q, 1, true) then
                score, why = 1, nil
            else
                for _, t in ipairs(textsOf(card)) do
                    if string.find(string.lower(t), q, 1, true) then score, why = 2, t break end
                end
            end
            if score then table.insert(hits, { card = card, score = score, why = why, title = title, sec = sec }) end
        end
        table.sort(hits, function(a, b) return a.score > b.score end)
        for i = 1, math.min(#hits, 8) do
            local h = hits[i]
            local b = create("TextButton", {
                Size = UDim2.new(1, 0, 0, 30), BackgroundColor3 = THEME.item, BackgroundTransparency = i == 1 and 0 or 0.4,
                AutoButtonColor = true, Text = "", LayoutOrder = i, ZIndex = 41, Parent = results,
            }, { corner(7) })
            text(b, { Position = UDim2.fromOffset(10, 2), Size = UDim2.new(1, -20, 0, 14), TextSize = 12, ZIndex = 42,
                Font = Enum.Font.GothamBold, Text = h.title ~= "" and h.title or "(card)" })
            text(b, { Position = UDim2.fromOffset(10, 15), Size = UDim2.new(1, -20, 0, 12), TextSize = 10, ZIndex = 42,
                TextColor3 = THEME.sub, Text = h.sec .. (h.why and ("  ·  " .. h.why) or "") })
            b.MouseButton1Click:Connect(function() go(h.card) end)
            if i == 1 then first = h.card end
        end
        if #hits == 0 then
            local b = create("TextButton", { Size = UDim2.new(1, 0, 0, 24), BackgroundTransparency = 1, Text = "Nothing found",
                Font = Enum.Font.GothamMedium, TextSize = 11, TextColor3 = THEME.sub, ZIndex = 41, Parent = results })
            b.AutoButtonColor = false
        end
        -- just past the tab bar, on the card side (the bar moves when the menu is at the top)
        local bar = topBar
        local barBottom = bar.AnchorPoint.Y == 1
        results.AnchorPoint = Vector2.new(0.5, barBottom and 1 or 0)
        results.Position = barBottom and UDim2.new(0.5, 0, 1, -44) or UDim2.new(0.5, 0, 0, 42)
        results.Visible = true
    end
    icon.MouseButton1Click:Connect(function() setOpen(not open) end)
    box:GetPropertyChangedSignal("Text"):Connect(refresh)
    box.FocusLost:Connect(function(enter)
        if enter and first then go(first)
        elseif box.Text == "" then setOpen(false) end
    end)
    -- Ctrl+F opens it
    track(game:GetService("UserInputService").InputBegan:Connect(function(input, gp)
        if input.KeyCode == Enum.KeyCode.F and (game:GetService("UserInputService"):IsKeyDown(Enum.KeyCode.LeftControl)
            or game:GetService("UserInputService"):IsKeyDown(Enum.KeyCode.RightControl)) and UI.open then
            setOpen(true)
        end
    end))
end)() end

local function Card(section, title, dynamic, header)
    local c = { section = section, title = title, dynamic = dynamic, count = 0 }
    c.frame = create("Frame", {
        Size = UDim2.fromOffset(CARD_W, CARD_H), AnchorPoint = Vector2.new(0.5, 0.5),
        Position = UDim2.new(0.5, 0, 0.5, 0), BackgroundColor3 = THEME.card,
        BackgroundTransparency = 0, Visible = false, Parent = strip,
    }, { corner(12) })
    c.stroke = stroke(THEME.text, 0.88)
    c.stroke.Parent = c.frame
    c.scale = create("UIScale", { Scale = 0.9, Parent = c.frame })
    c.headerLabel = text(c.frame, {
        Position = UDim2.fromOffset(12, 7), Size = UDim2.new(1, -24, 0, 12),
        Font = Enum.Font.GothamBold, TextSize = 10, TextColor3 = THEME.accent, Text = string.upper(header or section.name),
    })
    c.titleLabel = text(c.frame, {
        Position = UDim2.fromOffset(12, 20), Size = UDim2.new(1, -24, 0, 18),
        Font = Enum.Font.GothamBold, TextSize = 14, Text = title,
    })
    c.items = create("Frame", {
        Position = UDim2.fromOffset(8, 44), Size = UDim2.new(1, -16, 1, -52), BackgroundTransparency = 1, Parent = c.frame,
    }, { create("UIListLayout", { Padding = UDim.new(0, ITEM_PAD), SortOrder = Enum.SortOrder.LayoutOrder }) })
    c.overlay = create("TextButton", {
        Size = UDim2.fromScale(1, 1), BackgroundColor3 = Color3.new(0, 0, 0), BackgroundTransparency = 1,
        Text = "", AutoButtonColor = false, ZIndex = 10, Visible = false, Parent = c.frame,
    }, { corner(12) })
    c.overlay.MouseButton1Click:Connect(function() UI.focusCard(c) end)
    table.insert(section.cards, c)
    return c
end

function UI.clearDynamic(section)
    for i = #section.cards, 1, -1 do
        local c = section.cards[i]
        if c.dynamic then
            c.outOfRange = true
            c.frame:Destroy()
            table.remove(section.cards, i)
        end
    end
end

------------------------------------------------------------------------
-- Items (max 4 per card)
------------------------------------------------------------------------
local function itemBase(card, height)
    card.count = card.count + 1
    local f = create("TextButton", {
        Size = UDim2.new(1, 0, 0, height or ITEM_H), BackgroundColor3 = THEME.item, BackgroundTransparency = 0.05,
        AutoButtonColor = false, Text = "", LayoutOrder = card.count, Parent = card.items,
    }, { corner(8) })
    f.MouseEnter:Connect(function() tw(f, 0.15, { BackgroundColor3 = THEME.itemHover }) end)
    f.MouseLeave:Connect(function() tw(f, 0.15, { BackgroundColor3 = THEME.item }) end)
    return f
end

local function Toggle(card, o)
    local f = itemBase(card)
    text(f, { Position = UDim2.fromOffset(12, 0), Size = UDim2.new(1, -70, 1, 0), Text = o.title })
    local trackF = create("Frame", {
        AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -10, 0.5, 0), Size = UDim2.fromOffset(38, 20),
        BackgroundColor3 = THEME.off, Parent = f,
    }, { corner(10) })
    local knob = create("Frame", {
        AnchorPoint = Vector2.new(0, 0.5), Position = UDim2.new(0, 3, 0.5, 0), Size = UDim2.fromOffset(14, 14),
        BackgroundColor3 = Color3.new(1, 1, 1), Parent = trackF,
    }, { corner(7) })
    local h = { value = false }
    function h:Set(v)
        self.value = v and true or false
        tw(trackF, 0.2, { BackgroundColor3 = self.value and THEME.accent or THEME.off })
        tw(knob, 0.2, { Position = self.value and UDim2.new(1, -17, 0.5, 0) or UDim2.new(0, 3, 0.5, 0) })
        if o.callback then task.spawn(o.callback, self.value) end
    end
    function h:Get() return self.value end
    f.MouseButton1Click:Connect(function() h:Set(not h.value) end)
    table.insert(UI.repaints, function()
        -- tween (not a direct set) so it replaces any colour tween still running from h:Set
        tw(trackF, 0.2, { BackgroundColor3 = h.value and THEME.accent or THEME.off })
    end)
    h:Set(o.default or false)
    if o.flag then Flags[o.flag] = h end
    return h
end

local function Slider(card, o)
    local f = itemBase(card)
    local titleLbl = text(f, { Position = UDim2.fromOffset(12, 2), Size = UDim2.new(1, -80, 0, 16), Text = o.title, TextSize = 12,
        TextTruncate = Enum.TextTruncate.AtEnd })
    local valLbl = text(f, {
        AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -12, 0, 2), Size = UDim2.fromOffset(60, 16),
        TextXAlignment = Enum.TextXAlignment.Right, TextColor3 = THEME.accent, Font = Enum.Font.GothamBold, TextSize = 12,
    })
    local bar = create("Frame", {
        Position = UDim2.fromOffset(12, 22), Size = UDim2.new(1, -24, 0, 5), BackgroundColor3 = THEME.off, Parent = f,
    }, { corner(3) })
    local fill = create("Frame", { Size = UDim2.fromScale(0, 1), BackgroundColor3 = THEME.accent, Parent = bar }, { corner(3) })
    local knob = create("Frame", {
        AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0, 0.5), Size = UDim2.fromOffset(12, 12),
        BackgroundColor3 = Color3.new(1, 1, 1), Parent = bar,
    }, { corner(6) })
    local step = o.step or 1
    local h = { value = o.default }
    function h:Set(v)
        v = tonumber(v) or o.default
        v = math.clamp(math.floor((v - o.min) / step + 0.5) * step + o.min, o.min, o.max)
        if v == self.value and self.inited then return end
        self.inited = true
        self.value = v
        local a = (v - o.min) / (o.max - o.min)
        fill.Size = UDim2.fromScale(a, 1)
        knob.Position = UDim2.fromScale(a, 0.5)
        valLbl.Text = o.format and o.format(v) or tostring(v)
        -- the value gets the room it needs (e.g. "only at NPCs"), the title the rest
        local ok, size = pcall(function()
            return game:GetService("TextService"):GetTextSize(valLbl.Text, 12, Enum.Font.GothamBold, Vector2.new(1000, 16))
        end)
        local w = ok and math.ceil(size.X) + 4 or 60
        valLbl.Size = UDim2.fromOffset(math.max(w, 30), 16)
        titleLbl.Size = UDim2.new(1, -(math.max(w, 30) + 30), 0, 16)
        if o.callback then task.spawn(o.callback, v) end
    end
    function h:Get() return self.value end
    local dragging = false
    local function update(x)
        local a = math.clamp((x - bar.AbsolutePosition.X) / bar.AbsoluteSize.X, 0, 1)
        h:Set(o.min + a * (o.max - o.min))
    end
    f.InputBegan:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
            dragging = true
            update(input.Position.X)
        end
    end)
    track(UIS.InputChanged:Connect(function(input)
        if dragging and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
            update(input.Position.X)
        end
    end))
    track(UIS.InputEnded:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
            dragging = false
        end
    end))
    h:Set(o.default)
    if o.flag then Flags[o.flag] = h end
    return h
end

local function Cycle(card, o)
    local f = itemBase(card)
    -- the value box is as wide as the longest value (e.g. "Spot + Fireball" was cut to "Spot +...")
    local valW = 78
    for _, v in ipairs(o.values) do
        local ok, size = pcall(function()
            return game:GetService("TextService"):GetTextSize(tostring(v), 12, Enum.Font.GothamBold, Vector2.new(1000, 20))
        end)
        if ok then valW = math.max(valW, math.ceil(size.X) + 10) end
    end
    valW = math.min(valW, 130)
    text(f, { Position = UDim2.fromOffset(12, 0), Size = UDim2.new(1, -(valW + 74), 1, 0), Text = o.title })
    local function arrowBtn(txt, x)
        return create("TextButton", {
            AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, x, 0.5, 0), Size = UDim2.fromOffset(22, 22),
            BackgroundColor3 = THEME.off, AutoButtonColor = true, Text = txt, Font = Enum.Font.GothamBold,
            TextSize = 13, TextColor3 = THEME.text, Parent = f,
        }, { corner(6) })
    end
    local right = arrowBtn(">", -8)
    local valLbl = text(f, {
        AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -34, 0.5, 0), Size = UDim2.fromOffset(valW, 20),
        TextXAlignment = Enum.TextXAlignment.Center, TextColor3 = THEME.accent, Font = Enum.Font.GothamBold, TextSize = 12,
    })
    local left = arrowBtn("<", -(valW + 38))
    local h = { index = 1 }
    function h:Set(v)
        local idx = table.find(o.values, v) or table.find(o.values, tostring(v)) or 1
        self.index = idx
        valLbl.Text = tostring(o.values[idx])
        if o.callback then task.spawn(o.callback, o.values[idx]) end
    end
    function h:Get() return o.values[self.index] end
    local function step(d)
        local n = ((h.index - 1 + d) % #o.values) + 1
        h:Set(o.values[n])
    end
    f.MouseButton1Click:Connect(function() step(1) end)
    right.MouseButton1Click:Connect(function() step(1) end)
    left.MouseButton1Click:Connect(function() step(-1) end)
    h:Set(o.default or o.values[1])
    if o.flag then Flags[o.flag] = h end
    return h
end

-- Text box for typed values (e.g. "500K", "2.5M", "1200"); empty = off
local function Input(card, o)
    local f = itemBase(card)
    text(f, { Position = UDim2.fromOffset(12, 0), Size = UDim2.new(1, -120, 1, 0), Text = o.title })
    local box = create("TextBox", {
        AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -8, 0.5, 0), Size = UDim2.fromOffset(96, 24),
        BackgroundColor3 = THEME.bg, Text = "", PlaceholderText = o.placeholder or "off",
        PlaceholderColor3 = THEME.sub, TextColor3 = THEME.accent, Font = Enum.Font.GothamBold, TextSize = 12,
        ClearTextOnFocus = false, Parent = f,
    }, { corner(6), stroke(THEME.accent, 0.6, 1) })
    local h = { value = "" }
    function h:Set(v)
        v = tostring(v or "")
        if v == "Off" or v == "0" then v = "" end
        self.value = v
        box.Text = v
        if o.callback then task.spawn(o.callback, v) end
    end
    function h:Get() return self.value end
    box.FocusLost:Connect(function()
        local t = string.gsub(box.Text, "%s", "")
        if t ~= "" and not parseStat(t) then
            UI.notify("Type a number like 500K, 2.5M or 1200")
            t = h.value
        end
        h:Set(t)
    end)
    h:Set(o.default or "")
    if o.flag then Flags[o.flag] = h end
    return h
end

local function Button(card, o)
    local f = itemBase(card)
    local h = {}
    local x = 12
    if o.thumb ~= nil then
        h.thumbHolder = create("Frame", {
            Position = UDim2.fromOffset(3, 2), Size = UDim2.fromOffset(ITEM_H - 4, ITEM_H - 4), BackgroundColor3 = THEME.bg, Parent = f,
        }, { corner(6) })
        x = ITEM_H + 6
        if o.thumb then task.spawn(setThumb, h.thumbHolder, o.thumb) end
    end
    local titleLbl = text(f, {
        Position = UDim2.fromOffset(x, o.sub and 2 or 0), Size = UDim2.new(1, -x - 26, o.sub and 0 or 1, o.sub and 16 or 0),
        Text = o.title, TextSize = o.sub and 12 or 13,
    })
    local subLbl = text(f, {
        Position = UDim2.fromOffset(x, 17), Size = UDim2.new(1, -x - 26, 0, 12), TextSize = 10,
        TextColor3 = THEME.sub, Text = o.sub or "", Visible = o.sub ~= nil,
    })
    text(f, {
        AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -10, 0.5, 0), Size = UDim2.fromOffset(12, 20),
        Text = ">", TextColor3 = THEME.sub, Font = Enum.Font.GothamBold, TextXAlignment = Enum.TextXAlignment.Right,
    })
    local st = stroke(THEME.accent, 1, 2)
    st.Parent = f
    function h:SetText(t) titleLbl.Text = t end
    function h:SetSub(t, color)
        subLbl.Text = t
        subLbl.TextColor3 = color or THEME.sub
    end
    function h:SetActive(on) tw(st, 0.2, { Transparency = on and 0.1 or 1 }) end
    function h:SetThumb(src) return setThumb(self.thumbHolder, src) end
    -- flat icon (an image id) in the thumbnail slot
    function h:SetImage(img)
        if not self.thumbHolder then return end
        local il = self.thumbHolder:FindFirstChild("Icon")
        if not il then
            il = create("ImageLabel", { Name = "Icon", Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1,
                ScaleType = Enum.ScaleType.Fit, Parent = self.thumbHolder })
        end
        il.Image = img or ""
    end
    f.MouseButton1Click:Connect(function()
        if o.callback then task.spawn(o.callback) end
    end)
    return h
end

local function Label(card, o)
    local f = itemBase(card, o.height)
    f.Active = false
    local lbl = text(f, {
        Position = UDim2.fromOffset(12, 0), Size = UDim2.new(1, -24, 1, 0), Text = o.text or "",
        RichText = true, TextWrapped = o.wrap or false, TextColor3 = o.color or THEME.text,
        TextTruncate = o.wrap and Enum.TextTruncate.None or Enum.TextTruncate.AtEnd,
        TextSize = o.size or 13,
    })
    local h = {}
    function h:Set(t) lbl.Text = t end
    return h
end

local function ServerRow(card, srv, isCurrent, onJoin)
    local f = itemBase(card)
    text(f, {
        Position = UDim2.fromOffset(12, 2), Size = UDim2.new(1, -140, 0, 16), TextSize = 12,
        Text = string.format("%d/%d players  |  %d ms", srv.playing or 0, srv.maxPlayers or 0, srv.ping or 0),
    })
    text(f, {
        Position = UDim2.fromOffset(12, 17), Size = UDim2.new(1, -140, 0, 12), TextSize = 9,
        TextColor3 = THEME.sub, Text = tostring(srv.id),
    })
    local join = create("TextButton", {
        AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -8, 0.5, 0), Size = UDim2.fromOffset(52, 24),
        BackgroundColor3 = isCurrent and THEME.off or THEME.text, AutoButtonColor = not isCurrent,
        Text = isCurrent and "Here" or "Join", Font = Enum.Font.GothamBold, TextSize = 12,
        TextColor3 = isCurrent and THEME.sub or THEME.bg, Parent = f,
    }, { corner(6) })
    if not isCurrent then
        join.MouseButton1Click:Connect(function()
            join.Text = "..."
            onJoin(srv)
        end)
    end
    if type(setclipboard) == "function" then
        local copy = create("TextButton", {
            AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -66, 0.5, 0), Size = UDim2.fromOffset(44, 24),
            BackgroundColor3 = THEME.off, Text = "Copy", Font = Enum.Font.GothamMedium, TextSize = 11,
            TextColor3 = THEME.text, Parent = f,
        }, { corner(6) })
        copy.MouseButton1Click:Connect(function()
            setclipboard(tostring(srv.id))
            copy.Text = "Done"
            task.delay(1.2, function() if copy.Parent then copy.Text = "Copy" end end)
        end)
    end
end

------------------------------------------------------------------------
-- Showcase card: one big spinning preview that fills the card + action button
------------------------------------------------------------------------
local function Showcase(section, o)
    local c = Card(section, o.title, o.dynamic, o.header)
    -- see-through preview area: a soft glow in the theme colour rising from the bottom
    local holder = create("Frame", {
        Position = UDim2.fromOffset(6, 6), Size = UDim2.new(1, -12, 1, -48), ClipsDescendants = true,
        BackgroundColor3 = THEME.accent, BackgroundTransparency = 0, ZIndex = 1, Parent = c.frame,
    }, { corner(9) })
    local glow = create("UIGradient", {
        Rotation = -90,
        Transparency = NumberSequence.new({
            NumberSequenceKeypoint.new(0, 0.72), NumberSequenceKeypoint.new(0.45, 0.9), NumberSequenceKeypoint.new(1, 0.97),
        }),
        Parent = holder,
    })
    local holderStroke = stroke(THEME.accent, 0.78, 1)
    holderStroke.Parent = holder
    table.insert(UI.repaints, function()
        holder.BackgroundColor3 = THEME.accent
        holderStroke.Color = THEME.accent
    end)
    -- title + header float on top of the preview
    for _, lbl in ipairs({ c.headerLabel, c.titleLabel }) do
        lbl.ZIndex = 3
        lbl.TextStrokeTransparency = 0.35
    end
    c.headerLabel.Position = UDim2.fromOffset(14, 12)
    c.titleLabel.Position = UDim2.fromOffset(14, 25)
    c.titleLabel.TextSize = 16
    local image = create("ImageLabel", {
        Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, ScaleType = Enum.ScaleType.Fit,
        Visible = false, ZIndex = 1, Parent = holder,
    })
    local placeholder = text(holder, {
        Size = UDim2.fromScale(1, 1), Position = UDim2.fromOffset(0, 8), TextXAlignment = Enum.TextXAlignment.Center,
        Font = Enum.Font.GothamBold, TextSize = 34, TextColor3 = THEME.accent, TextTransparency = 0.35,
        Text = o.placeholder or "?", ZIndex = 2,
    })
    text(holder, {
        AnchorPoint = Vector2.new(1, 1), Position = UDim2.new(1, -8, 1, -4), Size = UDim2.fromOffset(120, 12),
        TextXAlignment = Enum.TextXAlignment.Right, TextSize = 9, TextColor3 = THEME.sub, ZIndex = 3,
        Text = "drag to rotate",
    })
    local subLbl = text(c.frame, {
        Position = UDim2.new(0, 12, 1, -36), Size = UDim2.new(1, -110, 0, 28), TextSize = 12,
        TextColor3 = THEME.sub, Text = o.sub or "", TextWrapped = true,
    })
    local btn = create("TextButton", {
        AnchorPoint = Vector2.new(1, 1), Position = UDim2.new(1, -8, 1, -8), Size = UDim2.fromOffset(88, 28),
        BackgroundColor3 = THEME.accent, AutoButtonColor = true, Text = o.button or "Go",
        Font = Enum.Font.GothamBold, TextSize = 13, TextColor3 = THEME.bg, Parent = c.frame,
    }, { corner(8) })
    btn.MouseButton1Click:Connect(function()
        if o.callback then task.spawn(o.callback) end
    end)
    local h = { card = c, loaded = false }
    if o.eye then
        -- round eye button, top right: grows on hover, blinks when switched
        local eb = create("TextButton", {
            AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.new(1, -26, 0, 26), Size = UDim2.fromOffset(28, 28),
            BackgroundColor3 = THEME.bg, BackgroundTransparency = 0.25, Text = "", AutoButtonColor = false,
            ZIndex = 6, Parent = c.frame,
        }, { corner(14) })
        local ebStroke = stroke(THEME.accent, 0.5, 1)
        ebStroke.Parent = eb
        local sc = create("UIScale", { Scale = 1, Parent = eb })
        local lid = create("Frame", { -- the eye's outline (an almond made from a rounded frame)
            AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromOffset(18, 10),
            BackgroundTransparency = 1, ZIndex = 7, Parent = eb,
        }, { corner(6) })
        local lidStroke = stroke(THEME.sub, 0, 1.5)
        lidStroke.Parent = lid
        local pupil = create("Frame", {
            AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromOffset(5, 5),
            BackgroundColor3 = THEME.sub, ZIndex = 8, Parent = lid,
        }, { corner(3) })
        local slash = create("Frame", {
            AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromOffset(22, 2),
            Rotation = -35, BackgroundColor3 = THEME.sub, BorderSizePixel = 0, ZIndex = 9, Parent = eb,
        })
        local on, hover = false, false
        local function tw(obj, t, props) TweenService:Create(obj, TweenInfo.new(t, Enum.EasingStyle.Quad), props):Play() end
        local function look()
            local col = on and THEME.accent or THEME.sub
            tw(sc, 0.15, { Scale = hover and 1.25 or 1 })
            tw(lidStroke, 0.2, { Color = col })
            tw(pupil, 0.2, { BackgroundColor3 = col, Size = on and UDim2.fromOffset(7, 7) or UDim2.fromOffset(5, 5) })
            tw(ebStroke, 0.2, { Color = THEME.accent, Transparency = on and 0 or 0.5 })
            tw(slash, 0.2, { Size = on and UDim2.fromOffset(0, 2) or UDim2.fromOffset(22, 2), BackgroundColor3 = col })
        end
        local function blink()
            tw(lid, 0.08, { Size = UDim2.fromOffset(18, 1) })
            task.delay(0.09, function() tw(lid, 0.12, { Size = UDim2.fromOffset(18, 10) }) end)
        end
        eb.MouseEnter:Connect(function() hover = true; look() end)
        eb.MouseLeave:Connect(function() hover = false; look() end)
        eb.MouseButton1Click:Connect(function() blink(); task.spawn(o.eye) end)
        function h:SetWatching(v)
            if v == on then return end
            on = v
            blink()
            look()
        end
        table.insert(UI.repaints, function() if eb.Parent then look() end end)
        look()
    end
    function h:SetThumb(src, forceVisible)
        local ok = setThumb(holder, src, forceVisible)
        if ok then
            placeholder.Visible = false
            image.Visible = false
            local sp = Spinners[holder]
            if sp and o.view then
                sp.yaw, sp.pitch = o.view.yaw or sp.yaw, o.view.pitch or sp.pitch
                sp.noSpin = o.view.spin == false
                sp.homeYaw, sp.homePitch = sp.yaw, sp.pitch
                -- frame the interesting part (the volcano's top), not the whole model
                if o.view.center then sp.center = o.view.center + sp.offset; sp.homeCenter = sp.center end
                if o.view.distScale then sp.dist = sp.dist * o.view.distScale; sp.homeDist = sp.dist end
                updateSpinCam(sp)
            end
        end
        self.loaded = ok
        return ok
    end
    -- flat picture shown until a 3D preview loads
    function h:SetImage(img)
        image.Image = img
        if not self.loaded then
            image.Visible = true
            placeholder.Visible = false
        end
    end
    function h:SetSub(t, color)
        subLbl.Text = t
        subLbl.TextColor3 = color or THEME.sub
    end
    function h:SetActive(on)
        self.active = on
        btn.Text = on and (o.activeButton or "Stop") or (o.button or "Go")
        btn.BackgroundColor3 = on and THEME.bad or THEME.accent
    end
    table.insert(UI.repaints, function()
        if btn.Parent then btn.BackgroundColor3 = h.active and THEME.bad or THEME.accent end
    end)
    h.thumbSrc = o.thumb
    if o.thumb then UI.queueThumb(function() h:SetThumb(o.thumb) end) end

    -- The game's own "Require : ..." signs, copied onto the preview where they stand in the
    -- world. They're re-copied when the game changes them (e.g. wearing a chain).
    h.signs = {}
    for _, path in ipairs(o.signs or {}) do
        local frame = create("CanvasGroup", {
            AnchorPoint = Vector2.new(0.5, 1), Size = UDim2.fromOffset(150, 34),
            BackgroundTransparency = 1, Visible = false, ZIndex = 4, Parent = holder,
        })
        table.insert(h.signs, { path = path, frame = frame, text = nil })
    end
    h.holder = holder
    h.focusArea = o.focusArea
    h.focusPitch, h.focusDistScale = o.focusPitch, o.focusDistScale
    h.focusDist, h.focusCenter = o.focusDist, o.focusCenter
    h.closeOnly = o.signsWhenClose
    if #h.signs > 0 or o.focusArea then UI.showcases = UI.showcases or {}; table.insert(UI.showcases, h) end
    return h
end

-- copy a sign's look (icon + text) from the game's BillboardGui into our overlay frame
function UI.refreshSign(sign)
    local part = resolvePath(sign.path)
    local bb = part and part:FindFirstChildWhichIsA("BillboardGui")
    local lbl = bb and bb:FindFirstChildWhichIsA("TextLabel", true)
    sign.part = part
    if not lbl then return end
    local txt = lbl.Text
    if txt == sign.text then return end
    sign.text = txt
    sign.frame:ClearAllChildren()
    for _, ch in ipairs(bb:GetChildren()) do
        if ch:IsA("GuiObject") then
            local cl = ch:Clone()
            for _, d in ipairs(cl:GetDescendants()) do
                if d:IsA("LuaSourceContainer") then d:Destroy() end
            end
            cl.ZIndex = 4
            -- the game animates sign colours with scripts, so a copy froze each one at a random
            -- colour: every sign text is the same white with a dark outline instead
            for _, t in ipairs({ cl, unpack(cl:GetDescendants()) }) do
                if t:IsA("TextLabel") then
                    t.TextScaled = true
                    t.RichText = false
                    t.TextColor3 = Color3.new(1, 1, 1)
                    t.TextStrokeColor3 = Color3.new(0, 0, 0)
                    t.TextStrokeTransparency = 0.3
                    for _, g in ipairs(t:GetChildren()) do
                        if g:IsA("UIGradient") or g:IsA("UIStroke") then g:Destroy() end
                    end
                end
            end
            cl.Parent = sign.frame
        end
    end
    sign.studsUp = (bb.StudsOffset and bb.StudsOffset.Y or 0) + (bb.StudsOffsetWorldSpace and bb.StudsOffsetWorldSpace.Y or 0)
end

-- where a world point shows up inside a preview (the preview camera's own projection)
function UI.projectInPreview(sp, worldPoint, size)
    local p = sp.cam.CFrame:PointToObjectSpace(worldPoint + (sp.offset or Vector3.zero))
    if p.Z >= -0.1 or size.Y < 1 then return nil end
    local tanH = math.tan(math.rad(sp.cam.FieldOfView / 2))
    local x = p.X / (-p.Z * tanH * (size.X / size.Y))
    local y = p.Y / (-p.Z * tanH)
    if math.abs(x) > 1.1 or math.abs(y) > 1.1 then return nil end
    return Vector2.new((x + 1) / 2 * size.X, (1 - y) / 2 * size.Y), -p.Z
end

task.spawn(function()
    while gui.Parent do
        for _, h in ipairs(UI.showcases or {}) do
            for _, sign in ipairs(h.signs) do pcall(UI.refreshSign, sign) end
        end
        task.wait(1)
    end
end)

track(RunService.RenderStepped:Connect(function(dt)
    if not dock.Visible then return end
    local focused = UI.cards[UI.index]
    for _, h in ipairs(UI.showcases or {}) do
        local sp = Spinners[h.holder]
        local cardFrame = h.card.frame
        if sp and cardFrame.Visible then
            local isFocus = focused == h.card
            -- zoom in on where Teleport would take you while this card is the focused one
            if h.focusArea then
                local area = h.focusArea()
                local goalCenter, goalDist, goalPitch = sp.homeCenter, sp.homeDist, sp.homePitch
                if isFocus and area and area.pos then
                    goalCenter = (h.focusCenter or area.pos) + sp.offset
                    goalDist = h.focusDist or math.max(60, sp.homeDist * (h.focusDistScale or 0.22))
                    goalPitch = h.focusPitch or goalPitch
                end
                local a = math.min(1, dt * 3)
                sp.center = sp.center:Lerp(goalCenter, a)
                sp.dist = sp.dist + (goalDist - sp.dist) * a
                if goalPitch and not sp.dragging then sp.pitch = sp.pitch + (goalPitch - sp.pitch) * a end
                -- a fixed (non-spinning) view goes back to its own angle when you leave the card
                if sp.noSpin and not isFocus and sp.homeYaw and not sp.dragging then
                    sp.yaw = sp.yaw + (sp.homeYaw - sp.yaw) * a
                end
                updateSpinCam(sp)
            end
            local size = h.holder.AbsoluteSize
            -- Psychic card: while zooming in, every other island's sign fades out and only the
            -- one for the spot you'd train at stays
            local target = h.closeOnly and isFocus and h.focusArea and h.focusArea()
            local zoom = 0
            if target and sp.homeDist then
                local goal = math.max(60, sp.homeDist * (h.focusDistScale or 0.22))
                zoom = math.clamp((sp.homeDist - sp.dist) / math.max(1, sp.homeDist - goal), 0, 1)
            end
            for _, sign in ipairs(h.signs) do
                local shown = false
                local isTarget = target and target.warn == sign.path
                if sign.part and sign.text then
                    local top = sign.part.Position + Vector3.new(0, sign.part.Size.Y / 2 + 2 + (sign.studsUp or 0), 0)
                    local pt, depth = UI.projectInPreview(sp, top, size)
                    local allowed = not h.closeOnly or (isFocus and (isTarget or zoom < 0.98))
                    if pt and allowed then
                        sign.frame.GroupTransparency = (h.closeOnly and not isTarget) and zoom or 0
                        shown = true
                        -- keep it under the card's title, and fully inside the preview
                        local sc0 = h.closeOnly and math.clamp(90 / depth, 0.55, 1) or 1
                        local x = math.clamp(pt.X, 75 * sc0, size.X - 75 * sc0)
                        local y = math.max(pt.Y, 44 + 34 * sc0)
                        sign.frame.Position = UDim2.fromOffset(x, y)
                        -- shrink with distance so far-away signs don't cover the preview
                        local sc = (h.closeOnly and not isTarget) and math.clamp(90 / depth, 0.55, 1) or 1
                        sign.frame.Size = UDim2.fromOffset(150 * sc, 34 * sc)
                    end
                end
                sign.frame.Visible = shown
            end
        end
    end
end))

do (function() -- (scoped: keeps these helpers out of the top-level local limit)
------------------------------------------------------------------------
-- Open / close + input
------------------------------------------------------------------------
local function mouseOverDock()
    local m = UIS:GetMouseLocation()
    local p, sz = dock.AbsolutePosition, dock.AbsoluteSize
    return m.X >= p.X and m.X <= p.X + sz.X and m.Y >= p.Y and m.Y <= p.Y + sz.Y
end

-- ContextActionService never sees the wheel while the mouse is over GUI, so the
-- sliding is driven from UserInputService (which always fires). The CAS bind
-- only stops the camera zooming when the wheel is used near the panel.
local function onWheel()
    if UI.open and mouseOverDock() then return Enum.ContextActionResult.Sink end
    return Enum.ContextActionResult.Pass
end
local lastWheel = 0
-- lists inside cards (leaderboards) scroll themselves instead of switching cards
UI.scrollers = {}
local function overScroller()
    local m = UIS:GetMouseLocation() -- same space as mouseOverDock (the UI ignores the inset)
    for _, sf in ipairs(UI.scrollers) do
        local ok, hit = pcall(function()
            if sf.AbsoluteCanvasSize.Y <= sf.AbsoluteWindowSize.Y + 1 then return false end
            local o = sf
            while o and o:IsA("GuiObject") do
                if not o.Visible then return false end
                o = o.Parent
            end
            local p, z = sf.AbsolutePosition, sf.AbsoluteSize
            return m.X >= p.X and m.X <= p.X + z.X and m.Y >= p.Y and m.Y <= p.Y + z.Y
        end)
        if ok and hit then return true end
    end
    return false
end
track(UIS.InputChanged:Connect(function(input)
    if input.UserInputType ~= Enum.UserInputType.MouseWheel or not UI.open or not mouseOverDock() then return end
    if overScroller() then return end
    if os.clock() - lastWheel < 0.12 then return end -- trackpads send lots of tiny scrolls
    lastWheel = os.clock()
    if input.Position.Z > 0 then UI.go(-1) elseif input.Position.Z < 0 then UI.go(1) end
end))

-- While the dock is open, keys must not reach the game:
--  1) a hidden TextBox holds focus, so the game sees every key as "typing" (gameProcessed)
--  2) a high-priority ContextAction sinks every key (stops movement / game keybinds)
local sinkBox = create("TextBox", {
    Name = "InputSink", Size = UDim2.fromOffset(1, 1), Position = UDim2.fromOffset(0, 0),
    BackgroundTransparency = 1, TextTransparency = 1, Text = "", ClearTextOnFocus = true, Parent = dock,
})
sinkBox:GetPropertyChangedSignal("Text"):Connect(function()
    if sinkBox.Text ~= "" then sinkBox.Text = "" end
end)
local KEY_LIST = {}
for _, k in ipairs(Enum.KeyCode:GetEnumItems()) do
    if k ~= Enum.KeyCode.RightShift and k ~= Enum.KeyCode.Unknown then table.insert(KEY_LIST, k) end
end
local blockSuspended = false
local function sinkAll() return Enum.ContextActionResult.Sink end
local function setBlock(on)
    if on and UIS.KeyboardEnabled then
        pcall(function()
            CAS:BindActionAtPriority("SPTSBlockKeys", sinkAll, false, Enum.ContextActionPriority.High.Value + 40, table.unpack(KEY_LIST))
        end)
        pcall(function() sinkBox:CaptureFocus() end)
    else
        pcall(function() CAS:UnbindAction("SPTSBlockKeys") end)
        if UIS:GetFocusedTextBox() == sinkBox then sinkBox:ReleaseFocus() end
    end
end
sinkBox.FocusLost:Connect(function()
    -- clicking a button steals focus; take it back (but never from the chat bar or another real textbox)
    task.defer(function()
        if UI.open and not blockSuspended and not UIS:GetFocusedTextBox() then
            pcall(function() sinkBox:CaptureFocus() end)
        end
    end)
end)
-- lets our own auto key presses (C/R/F) through for a moment
function UI.suspendBlock(fn)
    if not UI.open then return fn() end
    blockSuspended = true
    setBlock(false)
    fn()
    if UI.open then setBlock(true) end
    blockSuspended = false
end

function UI.setOpen(v)
    UI.open = v
    setBlock(v)
    if UI.hideBackpack then UI.hideBackpack(v) end
    if v then
        dock.Visible = true
        modalBtn.Modal = true
        tw(dock, 0.4, { Position = OPEN_POS })
        CAS:BindActionAtPriority("SPTSWheel", onWheel, false, Enum.ContextActionPriority.High.Value + 50, Enum.UserInputType.MouseWheel)
        UI.layout()
    else
        modalBtn.Modal = false
        pcall(function() CAS:UnbindAction("SPTSWheel") end)
        tw(dock, 0.3, { Position = CLOSED_POS })
        task.delay(0.3, function() if not UI.open then dock.Visible = false end end)
    end
end

-- Drag the tab bar to the top of the screen and let go there: the panel clips to the top.
-- Let go anywhere else and it goes back to the bottom.
function UI.setDockTop(top, instant)
    dockAtTop = top
    UI.dockAtTop = top
    if top then
        dock.AnchorPoint = Vector2.new(0.5, 0)
        OPEN_POS = UDim2.new(0.5, 0, 0, 0)
        CLOSED_POS = UDim2.new(0.5, 0, 0, -(DOCK_H + 20))
        dockBg.Position = UDim2.fromOffset(0, -20) -- round corners only at the bottom
    else
        dock.AnchorPoint = Vector2.new(0.5, 1)
        OPEN_POS = UDim2.new(0.5, 0, 1, 0)
        CLOSED_POS = UDim2.new(0.5, 0, 1, DOCK_H + 20)
        dockBg.Position = UDim2.fromOffset(0, 0)
    end
    -- clipped to the top: the tab bar moves to the bottom edge (where you'd grab it) and the
    -- name / TP bar moves up to the screen edge, so the panel reads the same way flipped
    local info = Live.infoBar
    local stripY = top and (DOCK_H - 42 - (CARD_H + 4)) or 42
    local lay = {
        { topBar, top and Vector2.new(0.5, 1) or Vector2.new(0.5, 0), top and UDim2.new(0.5, 0, 1, -8) or UDim2.new(0.5, 0, 0, 8) },
        { strip, Vector2.zero, UDim2.fromOffset(8, stripY) },
    }
    if info then
        table.insert(lay, { info, top and Vector2.new(0.5, 0) or Vector2.new(0.5, 1),
            top and UDim2.new(0.5, 0, 0, 8) or UDim2.new(0.5, 0, 1, -8) })
    end
    for _, l in ipairs(lay) do
        l[1].AnchorPoint = l[2]
        if instant then l[1].Position = l[3] else tw(l[1], 0.35, { Position = l[3] }) end
    end
    local goal = UI.open and OPEN_POS or CLOSED_POS
    if instant then dock.Position = goal else tw(dock, 0.35, { Position = goal }) end
    if UI.autosave and UI.saveConfig then task.defer(function() pcall(UI.saveConfig, true) end) end
end
do
    local drag -- { startY, dockTopY, moved }
    track(UIS.InputBegan:Connect(function(input)
        if not UI.open then return end
        if input.UserInputType ~= Enum.UserInputType.MouseButton1 and input.UserInputType ~= Enum.UserInputType.Touch then return end
        -- anywhere on the tab bar, tabs included (a click without moving still switches tab)
        local p, tp, ts = input.Position, topBar.AbsolutePosition, topBar.AbsoluteSize
        local inset = gui.IgnoreGuiInset and 0 or game:GetService("GuiService"):GetGuiInset().Y
        local y = p.Y - inset
        if p.X >= tp.X and p.X <= tp.X + ts.X and y >= tp.Y and y <= tp.Y + ts.Y then
            drag = { startY = p.Y, dockTopY = dock.AbsolutePosition.Y, moved = false }
        end
    end))
    track(UIS.InputChanged:Connect(function(input)
        if not drag then return end
        if input.UserInputType ~= Enum.UserInputType.MouseMovement and input.UserInputType ~= Enum.UserInputType.Touch then return end
        local dy = input.Position.Y - drag.startY
        if not drag.moved and math.abs(dy) < 8 then return end -- a plain click on a tab
        drag.moved = true
        -- follow the mouse
        dock.AnchorPoint = Vector2.new(0.5, 0)
        dock.Position = UDim2.new(0.5, 0, 0, drag.dockTopY + dy)
    end))
    track(UIS.InputEnded:Connect(function(input)
        if not drag then return end
        if input.UserInputType ~= Enum.UserInputType.MouseButton1 and input.UserInputType ~= Enum.UserInputType.Touch then return end
        local moved = drag.moved
        drag = nil
        if not moved then return end
        UI.setDockTop(input.Position.Y < 120)
    end))
end

track(UIS.InputBegan:Connect(function(input)
    local focused = UIS:GetFocusedTextBox()
    if focused and focused ~= sinkBox then return end
    if input.KeyCode == Enum.KeyCode.RightShift then
        UI.setOpen(not UI.open)
    elseif UI.open and (input.KeyCode == Enum.KeyCode.Left or input.KeyCode == Enum.KeyCode.A) then
        UI.go(-1)
    elseif UI.open and (input.KeyCode == Enum.KeyCode.Right or input.KeyCode == Enum.KeyCode.D) then
        UI.go(1)
    end
end))

end)() end

------------------------------------------------------------------------
-- Tools helper
------------------------------------------------------------------------
local function equipTool(name)
    local char = player.Character
    if not char then return nil, false end
    local t = char:FindFirstChild(name)
    if t then return t, false end
    local bp = player:FindFirstChild("Backpack")
    t = bp and bp:FindFirstChild(name)
    if t then
        t.Parent = char
        return t, true
    end
    return nil, false
end

------------------------------------------------------------------------
-- Skills, cast the way the game's own keys cast them: same cooldowns (halved with the
-- x2 Skill Speed pass), same unlock checks, turns you to face the target (unless flying,
-- like the game) and plays the same animation, so it looks like a normal key press.
------------------------------------------------------------------------
local Skills = { last = {}, tracks = {}, right = true }
function Skills.ready(name, cd)
    local d = plrData()
    local fast = d and d.Inventory and d.Inventory.x2SkillSpeed
    if time() - (Skills.last[name] or -math.huge) < (fast and cd / 2 or cd) then return false end
    Skills.last[name] = time()
    return true
end
function Skills.face(pos)
    local char = player.Character
    local hum = char and char:FindFirstChildOfClass("Humanoid")
    local root = char and char:FindFirstChild("HumanoidRootPart")
    if not (hum and root and hum.Health > 0) or (gameG and gameG.Flying == true) then return end
    root.CFrame = CFrame.new(root.Position, Vector3.new(pos.X, root.Position.Y, pos.Z))
end
function Skills.anim(groundName, airName)
    local char = player.Character
    local hum = char and char:FindFirstChildOfClass("Humanoid")
    local store = game:GetService("ReplicatedStorage"):FindFirstChild("AnimStorage")
    if not (hum and store) then return end
    local name = hum.FloorMaterial ~= Enum.Material.Air and groundName or airName
    local a = store:FindFirstChild(name)
    if not a then return end
    pcall(function()
        local key = hum:GetDebugId() .. name
        local track = Skills.tracks[key]
        if not track then
            local animator = hum:FindFirstChildOfClass("Animator") or hum
            track = animator:LoadAnimation(a)
            Skills.tracks[key] = track
        end
        track:Play(0.1, 1, 2)
    end)
end
local function questNo(d)
    local ok, n = pcall(function() return d.QuestData.MainQuest.No end)
    return ok and tonumber(n) or math.huge
end
function Skills.sphere(pos)
    local d = plrData()
    if d and ((tonumber(d.FistStrength) or 0) < 1000 or questNo(d) < 5) then return false end
    if not Skills.ready("sphere", 1) then return false end
    Skills.face(pos)
    Skills.anim("SpherePunchAnim", "SpherePunch_AirAnim")
    fire("Skill_SpherePunch", pos)
    return true
end
function Skills.bullet(pos)
    local d = plrData()
    if d and ((tonumber(d.FistStrength) or 0) < 100000 or questNo(d) < 11) then return false end
    if not Skills.ready("bullet", 0.5) then return false end
    Skills.face(pos)
    local side = Skills.right and "Right" or "Left"
    Skills.anim(Skills.right and "BulletPunch1Anim" or "BulletPunch2Anim",
        Skills.right and "BulletPunch1_AirAnim" or "BulletPunch2_AirAnim")
    Skills.right = not Skills.right
    fire("Skill_BulletPunch", side, pos)
    return true
end

------------------------------------------------------------------------
-- Died TP
------------------------------------------------------------------------
local lastDeathCFrame = nil
local Farm = { area = nil, arrived = false, meditating = false, status = "Off" }
-- a spot on solid ground just outside a training pool (closest to you), facing it
function Farm.poolSide(zone, root)
    local part = resolvePath(type(zone) == "table" and zone[1] or zone)
    if not (part and part:IsA("BasePart")) then return nil end
    local params = RaycastParams.new()
    params.FilterType = Enum.RaycastFilterType.Exclude
    params.FilterDescendantsInstances = { player.Character, part }
    params.RespectCanCollide = true
    local r = math.max(part.Size.X, part.Size.Z) / 2 + 10
    local best, bestD
    for k = 0, 15 do
        local a = k / 16 * math.pi * 2
        local p = part.Position + Vector3.new(math.cos(a) * r, 0, math.sin(a) * r)
        local hit = workspace:Raycast(p + Vector3.new(0, 40, 0), Vector3.new(0, -120, 0), params)
        if hit and hit.Instance.Transparency < 0.9 and not inZone(hit.Position + Vector3.new(0, 3, 0), zone) then
            local stand = hit.Position + Vector3.new(0, 3.5, 0)
            local d = (stand - root.Position).Magnitude
            if not bestD or d < bestD then best, bestD = stand, d end
        end
    end
    return best and CFrame.lookAt(best, Vector3.new(part.Position.X, best.Y, part.Position.Z)) or nil
end

-- Death training, unless you've been alive a long time: the game's AliveTime (minutes, the
-- "Stay Alive" quest) is worth more than the extra BT, so past the limit it switches to
-- normal training (best pool you meet, hides when low HP)
function Farm.deathFactor()
    local f = S.deathFactor or 1
    if f <= 1 then return 1 end
    local limit = (S.aliveGuard or 60)
    local d = plrData()
    local alive = d and tonumber(d.AliveTime) or 0
    if limit > 0 and alive >= limit then
        if not Farm.aliveSaved then
            Farm.aliveSaved = true
            UI.notify(string.format("Alive %s - death training paused so you don't lose it", Farm.duration(alive * 60)))
            UI.log("[farm] death training paused, alive " .. math.floor(alive) .. " min")
        end
        return 1
    end
    Farm.aliveSaved = nil
    return f
end

-- Next upgrade for the stat you're farming: next pool/area, dumbbell, chain or weight.
-- Returns threshold, name (or nil when there's nothing left above you).
function Farm.nextGoal(key, value)
    local bestReq, bestName
    local function consider(req, name)
        if req and req > value and (not bestReq or req < bestReq) then bestReq, bestName = req, name end
    end
    local margin = 1
    if key == "BT" and Farm.deathFactor() > 1 then margin = 1 / Farm.deathFactor() end
    if TRAINING_BY_KEY[key] then
        for _, a in ipairs(TRAINING_BY_KEY[key].areas) do
            if a.req then consider(a.req * margin, a.name) end
        end
    end
    if key == "FS" and S.useDumbbell then
        for i, req in ipairs(DUMBBELLS) do consider(req, "Dumbbell " .. i) end
    elseif key == "BT" and S.useChains then
        local cds = Live.gameData()
        if cds and cds.BT_Weight and cds.BT_Training then
            -- Only goals that beat what you get right now: once a chain spot out-trains every
            -- pool, the next plain pool (e.g. Green Acid) isn't a goal any more.
            local d = plrData()
            local nowGain = 0
            local function name(i)
                local part = cds.BT_Training[i].Req and cds.BT_Training[i].Req.BeInPart
                for _, ar in ipairs(TRAINING_BY_KEY.BT.areas) do
                    if ar.zone and resolvePath(ar.zone) == part then return ar.name end
                end
                return "BT area " .. i
            end
            local opts = {}
            for i, a in ipairs(cds.BT_Training) do
                if typeof(a.Req and a.Req.BeInPart) == "Instance" and (not d or Live.areaOtherReqsMet(a, d)) then
                    table.insert(opts, { req = Live.btAreaReq(i, 0) and Live.btAreaReq(i, 0) * margin, gain = a.Give or 0, name = name(i) })
                    local bp = player:FindFirstChild("Backpack")
                    if (player.Character and player.Character:FindFirstChild("BTWeight")) or (bp and bp:FindFirstChild("BTWeight")) then
                        for c, w in ipairs(cds.BT_Weight) do
                            table.insert(opts, { req = Live.btAreaReq(i, c), gain = (w.GiveMulti or 0) * (w.GiveGrowth or 2) ^ (i - 1),
                                name = "Chain " .. c .. " at " .. name(i) })
                        end
                    end
                end
            end
            for _, o in ipairs(opts) do
                if o.req and value >= o.req then nowGain = math.max(nowGain, o.gain) end
            end
            bestReq, bestName = nil, nil
            for _, o in ipairs(opts) do
                if o.req and o.req > value and o.gain > nowGain and (not bestReq or o.req < bestReq) then
                    bestReq, bestName = o.req, o.name
                end
            end
            return bestReq, bestName
        end
        if cds and cds.BT_Weight and cds.BT_Training then
            for c in ipairs(cds.BT_Weight) do
                for i, a in ipairs(cds.BT_Training) do
                    local part = a.Req and a.Req.BeInPart
                    if typeof(part) == "Instance" then
                        local name = "BT area " .. i
                        for _, ar in ipairs(TRAINING_BY_KEY.BT.areas) do
                            if ar.zone and resolvePath(ar.zone) == part then name = ar.name end
                        end
                        consider(Live.btAreaReq(i, c), "Chain " .. c .. " at " .. name)
                    end
                end
            end
        else
            for c, reqs in ipairs(CHAINS) do
                for i, req in ipairs(reqs) do
                    local area = TRAINING_BY_KEY.BT.areas[i]
                    consider(req, "Chain " .. c .. (area and (" at " .. area.name) or ""))
                end
            end
        end
    elseif key == "MS" or key == "JF" then
        for i, w in ipairs(WEIGHTS) do consider(w[key == "MS" and 1 or 2], "Weight " .. i) end
    end
    return bestReq, bestName
end

function Farm.duration(sec)
    if not sec or sec ~= sec or sec == math.huge then return "?" end
    if sec < 60 then return "<1m" end
    local m = math.floor(sec / 60)
    if m < 60 then return m .. "m" end
    local h = math.floor(m / 60)
    if h < 10 then return string.format("%dh %02dm", h, m % 60) end
    -- long waits: round to 10 minutes so small rate changes don't make it jump around
    if h < 48 then return string.format("~%dh %02dm", h, math.floor(m % 60 / 10) * 10) end
    return string.format("%dd %dh", math.floor(h / 24), h % 24)
end

Farm.TICK = { FS = 0.75, BT = 1.25, PP = 1.5 }

-- Passive tokens are a flat 500 per minute (none in the Safe Zone)
function Farm.tokensFor(sec)
    return 500 / 60 * sec
end

-- Gain per second for a stat by the wiki's formula: gain per tick / tick length. Gain per tick is
-- the exact amount of your last tick (so presences, passes etc. are in it). FS/BT/PP use the
-- known tick lengths; MS/JF use the measured one. Remembered per stat, so a quest can be
-- estimated for stats you aren't training right now (from the last time you trained them).
function Farm.statRate(key, farmedOnly)
    local g = (farmedOnly and Live.farmGain or Live.tickGain)
    g = g and g[key]
    if not g or g <= 0 then return nil end
    local tick = Farm.TICK[key]
    local _, _, measured = Live.rate(key)
    if measured then
        Farm.measuredTick = Farm.measuredTick or {}
        Farm.measuredTick[key] = measured
    end
    measured = Farm.measuredTick and Farm.measuredTick[key]
    if not tick then tick = measured end
    if not tick then return nil end
    -- FS / BT / PP always use the game's fixed tick (a measured tick made the rate wander)
    return g / tick, g, tick
end

-- The training spots for a stat from the game's own data: what each needs and gives per tick.
-- Lets the ETA account for moving to a better spot on the way (e.g. reaching 1Qa PP).
local STAT_FIELD = { FS = "FistStrength", BT = "BodyToughness", PP = "PsychicPower" }
function Farm.stages(key)
    if key == "BT" and S.useChains then return nil end -- chain spots are their own thing
    if key == "FS" and S.useDumbbell then return nil end -- so are dumbbells
    local cds = Live.gameData()
    local list = cds and cds[key .. "_Training"]
    local field = STAT_FIELD[key]
    if type(list) ~= "table" or not field then return nil end
    local d = plrData()
    local qn = d and d.QuestData and d.QuestData.MainQuest and (d.QuestData.MainQuest.No or 0) or 0
    local out = {}
    for i, a in ipairs(list) do
        local give = tonumber(a.Give)
        local r = type(a.Req) == "table" and a.Req or {}
        local ok = give ~= nil
        local req = tonumber(r[field]) or 0
        if key == "BT" then req = Live.btAreaReq(i, 0) or req end
        -- spots locked behind something other than this stat (a quest, another stat) that
        -- you don't have yet aren't counted
        for k, v in pairs(r) do
            if k ~= "BeInPart" and k ~= field then
                if k == "MainQuest" then
                    if qn < v then ok = false end
                elseif not d or type(d[k]) ~= "number" or type(v) ~= "number" or d[k] < v then
                    ok = false
                end
            end
        end
        if ok then table.insert(out, { req = req, give = give }) end
    end
    return #out > 1 and out or nil
end

-- seconds to gain `amount` from `value`, moving up to better spots as they unlock
function Farm.simSeconds(key, value, amount, farmedOnly)
    local perSec, perTick, tick = Farm.statRate(key, farmedOnly)
    if not perSec or amount <= 0 then return perSec and 0 or nil end
    local st = Farm.stages(key)
    local give = 0
    for _, x in ipairs(st or {}) do if x.req <= value and x.give > give then give = x.give end end
    if give <= 0 then return amount / perSec end
    local mult = perTick / give -- your multipliers, from what you get per tick right now
    local v, target, sec = value, value + amount, 0
    for _ = 1, 50 do
        if v >= target then break end
        local nxt
        for _, x in ipairs(st) do
            if x.req > v and x.give > give and (not nxt or x.req < nxt.req) then nxt = x end
        end
        local stop = nxt and math.min(nxt.req, target) or target
        sec = sec + (stop - v) / (give * mult / tick)
        v = stop
        if nxt and v >= nxt.req then give = nxt.give end
    end
    return sec
end

-- Main quest: every unfinished "Train <stat>" task, trained one after another
function Farm.questText()
    if not UI.mainQuestTasks then return nil end
    local tasks = UI.mainQuestTasks()
    if #tasks == 0 then return nil end
    local total, unknown = 0, {}
    for _, t in ipairs(tasks) do
        local key = STAT_KEY_BY_NAME[t.stat]
        local sec = key and Farm.simSeconds(key, readStat(key) or 0, t.max - t.cur, true)
        if sec then
            total = total + sec
        else
            table.insert(unknown, key or t.stat)
        end
    end
    local txt = "Main quest in " .. Farm.duration(total) .. " (+" .. formatNum(Farm.tokensFor(total)) .. " tokens)"
    if #unknown > 0 then txt = txt .. " + " .. table.concat(unknown, "/") .. " not trained yet" end
    return txt
end

-- Text for the bottom bar: "Dumbbell 4 in 2h 05m (+62.5K tokens)"
function Farm.etaText(key, value)
    if not key or key == "FSBT" or not value then return nil end
    local lines = {}
    local perSec, perTick, tick = Farm.statRate(key)
    local req, name = Farm.nextGoal(key, value)
    if req then
        if perSec then
            local sec = Farm.simSeconds(key, value, req - value) or (req - value) / perSec
            table.insert(lines, string.format("%s %s in %s (+%s tokens)", formatNum(req), key,
                Farm.duration(sec), formatNum(Farm.tokensFor(sec))))
        else
            table.insert(lines, string.format("%s %s (measuring...)", formatNum(req), key))
        end
    end
    if S.questTrain then
        local q = Farm.questText()
        if q then table.insert(lines, q) end
    end
    if perTick then
        table.insert(lines, string.format("+%s / tick, %.2fs per tick", formatNum(perTick), tick))
    end
    if #lines == 0 then return nil end
    return table.concat(lines, "\n")
end

-- Loadout = what you had before dying: equipped tools, dumbbell / chain / movement weight,
-- meditating, flying. It's sampled continuously while alive and frozen at the moment you die.
local Loadout = { current = nil, atDeath = nil }

local function chainFromValue(v)
    if not v or v <= 0 then return 0 end
    local best, bestDiff = 0, math.huge
    for c, reqs in ipairs(CHAINS) do
        local d = math.abs(math.log10(v) - math.log10(reqs[1]))
        if d < bestDiff then best, bestDiff = c, d end
    end
    return best
end

local function sampleLoadout(character)
    local tools = {}
    for _, t in ipairs(character and character.Parent and character:GetChildren() or {}) do
        if t:IsA("Tool") then table.insert(tools, t.Name) end
    end
    local g = plrData() and gameG or nil
    return {
        tools = tools,
        fsWeight = Live.fsWeight or 0,
        chain = chainFromValue(Live.btWeightValue),
        moveWeight = Live.moveWeight,
        flying = g and g.Flying == true or false,
        meditating = g and g.Meditating == true or false,
        auraHidden = Live.auraToggles % 2 == 1,
    }
end

function Loadout.describe(l)
    if not l then return "Nothing recorded yet" end
    return string.format("%s  |  Dumbbell %s  |  Chain %s  |  Weight %s%s",
        #l.tools > 0 and table.concat(l.tools, ", ") or "no tools",
        l.fsWeight > 0 and tostring(l.fsWeight) or "-", l.chain > 0 and tostring(l.chain) or "-",
        l.moveWeight and tostring(l.moveWeight) or "-", (l.flying and "  |  flying" or "") .. (l.auraHidden and "  |  aura hidden" or ""))
end

-- Start flying the way the game does. Its jump handler only starts flight when you're in the
-- air (Freefall) and your jump power isn't 0 (training tools set it to 0), so: jump first,
-- wait for Freefall, then call the game's own onJumpRequest (or press Space as a fallback).
local function findJumpHandler()
    if type(getsenv) ~= "function" then return nil end
    local ps = player:FindFirstChild("PlayerScripts")
    for _, sc in ipairs(ps and ps:GetDescendants() or {}) do
        if sc:IsA("LocalScript") then
            local ok, fn = pcall(function()
                local env = getsenv(sc)
                return env and env.onJumpRequest
            end)
            if ok and type(fn) == "function" then return fn end
        end
    end
    -- the game moved/renamed its input script in an update: look the handler up by name
    if type(getgc) == "function" and debug and debug.info then
        local ok, list = pcall(getgc, false)
        for _, f in ipairs(ok and list or {}) do
            if type(f) == "function" then
                local okN, name = pcall(debug.info, f, "n")
                if okN and (name == "onJumpRequest" or name == "OnJumpRequest") then return f end
            end
        end
    end
    return nil
end

local function startFlying()
    local g = gameG
    local function flying() return g and g.Flying == true end
    local char = player.Character
    local hum = char and char:FindFirstChildOfClass("Humanoid")
    if not hum then return false end
    local handler = findJumpHandler()
    for attempt = 1, 4 do
        if flying() then break end
        if hum.JumpPower <= 0 then hum.JumpPower = 50 end
        hum.PlatformStand = false
        hum:ChangeState(Enum.HumanoidStateType.Jumping)
        local t0 = os.clock()
        while hum:GetState() ~= Enum.HumanoidStateType.Freefall and os.clock() - t0 < 1 do task.wait() end
        task.wait(0.1)
        if handler then
            pcall(handler)
        elseif type(keypress) == "function" then
            keypress(0x20) task.wait(0.05) keyrelease(0x20)
        end
        task.wait(0.4)
    end
    UI.log("[fly] restore " .. (flying() and "worked" or "failed") .. (handler and " (game handler)" or " (space key)"))
    return flying()
end
Live.startFlying = startFlying

-- land: the game's own jump handler ends flight, but only with Meditate put away
function Live.stopFlying()
    if not (gameG and gameG.Flying == true) then return true end
    local char = player.Character
    local m = char and char:FindFirstChild("Meditate")
    if m and player:FindFirstChild("Backpack") then m.Parent = player.Backpack; task.wait(0.2) end
    local handler = findJumpHandler()
    if handler then
        pcall(handler)
    elseif type(keypress) == "function" then
        keypress(0x20) task.wait(0.05) keyrelease(0x20)
    end
    task.wait(0.3)
    return not (gameG and gameG.Flying == true)
end

local function restoreLoadout(character, l)
    if not l then return end
    if l.flying then startFlying() end
    for _, name in ipairs(l.tools) do equipTool(name) end
    if table.find(l.tools, "Fist Training2") and l.fsWeight > 0 and waitForChildTimeout(character, "Fist Training2", 5) then
        task.wait(0.3)
        fire("FistWeight_Request", l.fsWeight)
    end
    if table.find(l.tools, "BTWeight") and l.chain > 0 and waitForChildTimeout(character, "BTWeight", 5) then
        task.wait(0.3)
        fire("BTWeight_Request", l.chain)
    end
    if l.moveWeight and l.moveWeight > 0 then
        fire("EquipWeight_Request", l.moveWeight)
    elseif S.jp or S.ws then
        local w = bestWeight()
        if w then fire("EquipWeight_Request", w) end
    end
    if l.meditating and table.find(l.tools, "Meditate") then
        local m = character:FindFirstChild("Meditate")
        if m then pcall(function() m:Activate() end) end
    end
    if l.auraHidden and Live.auraToggles % 2 == 0 then
        fire("ConcealRevealAura") -- hide it again
        Live.auraToggles = Live.auraToggles + 1 -- (the hook ignores the script's own calls)
    end
end

-- The game's kill log (ReplicatedStorage.KillLogRemote): "Marks" = { [UserId] = mark } for the
-- players marked for revenge, "Data" = the log rows (Id, N = name, T = time, F/P = revenge).
task.spawn(function()
    local klr = ReplicatedStorage:WaitForChild("KillLogRemote", 30)
    if not klr then return end
    Live.killLogRemote = klr
    track(klr.OnClientEvent:Connect(function(kind, a)
        if kind == "Marks" and type(a) == "table" then
            local new = {}
            for k, v in pairs(a) do
                local id = tonumber(k)
                if id then new[id] = v end
            end
            if Live.marks then
                for id, v in pairs(new) do
                    if Live.marks[id] ~= v then Live.markChanged = { id = id, t = os.clock() } end
                end
            end
            Live.marks = new
        elseif kind == "Data" and type(a) == "table" then
            local best, bestT
            for _, row in pairs(a) do
                if type(row) == "table" and tonumber(row.Id) and ((tonumber(row.F) or 0) + (tonumber(row.P) or 0)) > 0 then
                    local t = tonumber(row.T) or 0
                    if not bestT or t > bestT then best, bestT = row, t end
                end
            end
            if best then Live.logTop = { id = tonumber(best.Id), t = os.clock(), stamp = bestT } end
        end
    end))
end)
function Live.findKiller(deathTime)
    local function fromMark()
        local m = Live.markChanged
        if m and m.t >= deathTime - 1 then return Players:GetPlayerByUserId(m.id) end
    end
    local plr = fromMark()
    if plr then return plr end
    -- ask the kill log, like opening the Defeat Log does
    local klr = Live.killLogRemote
    if not klr then return nil end
    local asked = os.clock()
    pcall(function() klr:FireServer("Get", nil) end)
    while os.clock() - asked < 2.5 do
        plr = fromMark()
        if plr then return plr end
        local top = Live.logTop
        if top and top.t >= asked then
            -- newest revenge entry, if it's recent (the log stamps are unix seconds)
            local stamp = top.stamp and (top.stamp > 1e12 and top.stamp / 1000 or top.stamp) or 0
            if stamp == 0 or math.abs(os.time() - stamp) < 120 then
                return Players:GetPlayerByUserId(top.id)
            end
            return nil
        end
        task.wait(0.1)
    end
    return nil
end

local function bindCharacter(character)
    Farm.meditating = false
    Farm.weightSent = nil
    Live.invisible = false
    Live.auraToggles = 0 -- the aura shows again after respawning
    Live.moveWeight = nil -- weights come off when you die; the weight loop puts it back on
    local humanoid = character:WaitForChild("Humanoid")
    local rootPart = character:WaitForChild("HumanoidRootPart")
    humanoid.Died:Connect(function()
        -- always remember where/how you died; Died TP and the autofarm both use it
        lastDeathCFrame = rootPart.CFrame
        Loadout.atDeath = Loadout.current
        -- who killed you: the game's "creator" tag if it sets one, else the closest player
        local killer
        local tag = humanoid:FindFirstChild("creator")
        if tag and tag:IsA("ObjectValue") and typeof(tag.Value) == "Instance" and tag.Value:IsA("Player") then
            killer = tag.Value
        else
            local best = 40
            for _, plr in ipairs(Players:GetPlayers()) do
                local r = plr ~= player and plr.Character and plr.Character:FindFirstChild("HumanoidRootPart")
                if r and (r.Position - rootPart.Position).Magnitude < best then
                    best, killer = (r.Position - rootPart.Position).Magnitude, plr
                end
            end
        end
        Live.lastKiller = killer -- best guess; replaced by the game's own answer below
        Live.deathTime = os.clock()
        Live.killCounted = false
        local diedAt, guess = os.clock(), killer
        task.delay(3, function()
            -- stats only trust the game's kill log; "someone was standing nearby" made training
            -- deaths count as player kills
            local k = Live.findKiller and Live.findKiller(diedAt)
            if Live.onDeath then pcall(Live.onDeath, k ~= nil) end
        end)
    end)
    task.spawn(function()
        while humanoid.Parent and humanoid.Health > 0 and not S.Unloaded do
            Loadout.current = sampleLoadout(character)
            task.wait(0.5)
        end
    end)

    -- Died TP, or built in while the stat / NPC autofarm is running
    local returnBack = S.diedtp or S.farmOn or S.npcArea ~= nil
    if not (lastDeathCFrame and returnBack) then return end
    local snap = Loadout.atDeath
    local deathPos = lastDeathCFrame.Position

    -- Who killed you, from the game's own kill log (the "Revenge" list): it marks your killer
    -- for revenge when you die. Falls back to the guess made when you died.
    local killer = Live.lastKiller
    if Live.deathTime and not Live.killCounted then
        Live.killCounted = true
        local fromLog = Live.findKiller and Live.findKiller(Live.deathTime)
        if fromLog then killer = fromLog end
        Live.lastKiller = killer
        if killer then
            Live.kills = Live.kills or {}
            local list = Live.kills[killer.UserId] or {}
            table.insert(list, os.clock())
            Live.kills[killer.UserId] = list
            UI.log("[death] killed by " .. killer.Name .. (fromLog and " (kill log)" or " (closest player)"))
        end
    end

    -- Killed by the same player 3 times in 10 minutes: hop to another server instead
    if killer and S.hopOnKills ~= false and Live.kills then
        local recent = 0
        for _, t in ipairs(Live.kills[killer.UserId] or {}) do
            if os.clock() - t < 600 then recent = recent + 1 end
        end
        if recent >= 3 and Live.serverHop then
            UI.notify(killer.DisplayName .. " killed you 3 times - server hopping")
            UI.log("[death] hopping, " .. killer.Name .. " killed us " .. recent .. " times")
            task.wait(2)
            Live.serverHop()
            return
        end
    end

    -- a real player doesn't run straight back: wait a while after respawning
    local respawnDelay = (tonumber(S.respawnWait) or 8) * Random.new():NextNumber(0.8, 1.3)
    local w0 = os.clock()
    while os.clock() - w0 < respawnDelay do
        if not rootPart.Parent or S.Unloaded then return end
        task.wait(0.25)
    end
    -- and not while whoever killed you is still standing there (up to 90s)
    if killer and S.waitForKiller ~= false then
        local k0, told = os.clock(), false
        while os.clock() - k0 < 90 do
            if not rootPart.Parent or S.Unloaded then return end
            local r = killer.Parent and killer.Character and killer.Character:FindFirstChild("HumanoidRootPart")
            if not r or (r.Position - deathPos).Magnitude > 150 then break end
            if not told then
                told = true
                UI.notify("Waiting for " .. killer.DisplayName .. " to leave before going back")
            end
            task.wait(1)
        end
    end
    if not rootPart.Parent then return end
    pcall(Live.teleportFlash, rootPart, lastDeathCFrame.Position)
    local flew = S.travelStyle == "Fly" and flyRoute(rootPart, lastDeathCFrame)
    if not flew then
        humanoid.PlatformStand = true
        rootPart.Anchored = true
        task.wait(Random.new():NextNumber(0.1, 0.3))
        humanoid.Jump = true
        local dur = sliderDuration(S.tpSpeed)
        tweenTo(rootPart, lastDeathCFrame, dur)
        task.wait(0.01)
        tweenTo(rootPart, lastDeathCFrame, dur)
    end
    rootPart.CFrame = lastDeathCFrame
    rootPart.Anchored = false
    humanoid.PlatformStand = false

    if S.autoInvis then fire("Skill_Invisible") end
    restoreLoadout(character, snap)
end

------------------------------------------------------------------------
-- NPC helpers
------------------------------------------------------------------------
local MonstersFolder = workspace:WaitForChild("Monsters")
local MonsterSpawnsFolder = workspace:WaitForChild("MonsterSpawns")
local FIREBALL_RANGE = 300
local NPC_SPOTS = {
    [1] = V3(601, 241, 652),
    [2] = V3(-390, 241, -65),
    [3] = V3(-283, 241, -612),
    [4] = V3(-2178, 241, 648),
    [5] = V3(-2305, 246, 1412),
    [6] = V3(856, 2677, -2865),
    [7] = V3(1078, 241, -2170),
    [8] = V3(845, 248, -2526),    -- (alt, all 3 spawns ahead: inside the volcanic spire, 980, 248, -2608)
    [9] = V3(-2227, 246, -1670),  -- inside the north rock wall, in line with both spawns
    [10] = V3(-1720, 244, -1871), -- Overlord: inside the wall
    [101] = V3(67, 247, 1378),    -- Krampus (Christmas event): middle of its 14 spawns
}

local function ParseAreaCode(spawnInstance)
    local attrNum = spawnInstance:GetAttribute("Area") or spawnInstance:GetAttribute("AreaNumber")
    local n = tonumber(attrNum) or tonumber(string.match(tostring(spawnInstance.Name), "%d+"))
    if n and ((n >= 1 and n <= 11) or n == 101) then return n end
    return nil
end

local spawnCenters = nil
-- every spawn point of every area (MonsterSpawns.<area>.*), not just the centre part:
-- the nearest spawn point is a much better guess of an NPC's area than the nearest centre
local lastSpawnScan = 0
local function getSpawnCenters()
    if spawnCenters and #spawnCenters > 0 and os.clock() - lastSpawnScan < 30 then return spawnCenters end
    lastSpawnScan = os.clock()
    spawnCenters = {}
    for _, s in ipairs(MonsterSpawnsFolder:GetChildren()) do
        local a = ParseAreaCode(s)
        if a then
            for _, d in ipairs(s:GetDescendants()) do
                if d:IsA("BasePart") then table.insert(spawnCenters, { a, d.Position }) end
            end
        end
    end
    return spawnCenters
end

-- the game's own name + recommended TP for each NPC area (from its spawn sign)
local function npcAreaInfo(area)
    local f = MonsterSpawnsFolder:FindFirstChild(tostring(area))
    local c = f and f:FindFirstChild("CenterPart")
    local bb = c and c:FindFirstChild("DropRate_BBGUI")
    local nameL = bb and bb:FindFirstChild("Name_Txt")
    local reqL = bb and bb:FindFirstChild("Req_Txt")
    local rec = reqL and (tonumber(reqL:GetAttribute("NumRaw")) or parseStat(string.match(reqL.Text, ":(.*)") or ""))
    return nameL and nameL.Text or nil, rec
end

local areaCache = setmetatable({}, { __mode = "k" })
-- NPCs are created first and only moved to their spawn a moment later, so an NPC is only
-- given an area once it has existed for a few seconds (and then the answer is cached).
local npcSeen = setmetatable({}, { __mode = "k" })
local NPC_SETTLE = 1.5
local function GetMonsterAreaNumber(model)
    if areaCache[model] then return areaCache[model] end
    npcSeen[model] = npcSeen[model] or os.clock()
    local settled = os.clock() - npcSeen[model] >= NPC_SETTLE
    local pos = model:GetPivot().Position
    local best, bestDist = nil, math.huge
    -- 1) the game's own spawn zones, when they've loaded on the client
    for _, sc in ipairs(getSpawnCenters()) do
        local d = (sc[2] - pos).Magnitude
        if d < bestDist then best, bestDist = sc[1], d end
    end
    -- 2) otherwise the nearest farm spot (each sits right next to its area's NPCs)
    if not best then
        for area, spot in pairs(NPC_SPOTS) do
            local d = (spot - pos).Magnitude
            if d < bestDist then best, bestDist = area, d end
        end
        if bestDist > 400 then best = nil end
    end
    if settled and best then areaCache[model] = best end
    return best
end

local function npcAlive(m)
    local hum = m:FindFirstChildOfClass("Humanoid")
    local r = m:FindFirstChild("HumanoidRootPart")
    return hum and r and hum.Parent and m.Parent and hum.Health > 0, r
end

local function nearestNpc(fromPos, maxDist, areaFilter)
    local best, bestDist = nil, maxDist or math.huge
    for _, m in ipairs(MonstersFolder:GetChildren()) do
        if m:IsA("Model") then
            local alive, r = npcAlive(m)
            if alive and (not areaFilter or GetMonsterAreaNumber(m) == areaFilter) then
                local d = (r.Position - fromPos).Magnitude
                if d <= bestDist then best, bestDist = m, d end
            end
        end
    end
    return best
end

local KEYCODES = { C = 0x43, R = 0x52, F = 0x46 }
local function pressKeys()
    if type(keypress) ~= "function" then return end
    local pressed = {}
    if S.keyC then table.insert(pressed, KEYCODES.C) end
    if S.keyF then table.insert(pressed, KEYCODES.F) end
    -- Punch only counts when it comes from a real key press, so press whatever key the
    -- player has bound to Punch in the game's settings (read from the game's own data)
    if S.skPunch then
        local d = plrData()
        local key = d and d.Hotkeys and d.Hotkeys.Punch
        if type(key) == "string" and #key == 1 and string.match(key, "%w") then
            local vk = string.byte(string.upper(key))
            if not table.find(pressed, vk) then table.insert(pressed, vk) end
        end
    end
    if #pressed == 0 then return end
    UI.suspendBlock(function()
        for _, k in ipairs(pressed) do keypress(k) end
        task.wait(0.08) -- hold long enough for the game to register the press
        for _, k in ipairs(pressed) do keyrelease(k) end
    end)
end

local function openFrame(name)
    local pg = player:FindFirstChild("PlayerGui")
    local sg = pg and pg:FindFirstChild("ScreenGui")
    local fr = sg and sg:FindFirstChild(name)
    if fr then fr.Visible = true else UI.notify(name .. " not found") end
end

do (function() -- (scoped: keeps these helpers out of the top-level local limit)
------------------------------------------------------------------------
-- Hide the hotbar visually only. SetCoreGuiEnabled(Backpack, false) would
-- unequip your tools, so this hides Roblox's own Backpack frame instead.
------------------------------------------------------------------------
local backpackConn = nil
local function findBackpackFrame()
    local ok, rg = pcall(function() return game:GetService("CoreGui"):FindFirstChild("RobloxGui") end)
    return ok and rg and rg:FindFirstChild("Backpack") or nil
end
local function setBackpackHidden(hidden)
    if not hidden and not backpackConn then return end
    if backpackConn then
        backpackConn:Disconnect()
        backpackConn = nil
    end
    local f = findBackpackFrame()
    if not f then
        if hidden then UI.notify("Couldn't find the backpack bar") end
        return
    end
    f.Visible = not hidden
    if hidden then
        backpackConn = f:GetPropertyChangedSignal("Visible"):Connect(function()
            if f.Visible then f.Visible = false end
        end)
    end
end
UI.hideBackpack = setBackpackHidden -- runs whenever the dock opens / closes

end)() end

------------------------------------------------------------------------
-- Teleport to an area (respects Tween / Guide mode)
------------------------------------------------------------------------
local function goToArea(area)
    local cf = areaCFrame(area)
    if not cf then
        UI.notify(area.name .. " isn't loaded / not found")
        return
    end
    if S.farmMode == "Guide" then
        Guide.set("tp:" .. area.name, area.name, cf, area.esp, true)
        UI.notify("Follow the arrow to " .. area.name)
    else
        task.spawn(travelTo, cf, S.farmSpeed, true)
    end
end

------------------------------------------------------------------------
-- BUILD UI
------------------------------------------------------------------------
-- ===== Died TP =====
local secDied = Section("Died TP")
local diedWeightLbl
do (function()
    local c1 = Card(secDied, "Teleport on Death")
    Toggle(c1, { title = "Enabled", flag = "diedtp", callback = function(v) S.diedtp = v end })
    Slider(c1, { title = "Speed (higher = slower)", min = 6, max = 20, default = 20, flag = "tpSpeed",
        callback = function(v) S.tpSpeed = v end })
    Toggle(c1, { title = "Auto Invisible", flag = "autoInvis", callback = function(v) S.autoInvis = v end })
    -- what you had (tools, weights, meditating, flying) always comes back after you respawn
    diedWeightLbl = Label(c1, { text = "", color = THEME.sub, size = 10, wrap = true, height = 30 })

    local cA = Card(secDied, "After Dying")
    Slider(cA, { title = "Wait after respawn", min = 3, max = 30, default = 8, flag = "respawnWait",
        format = function(v) return v .. "s" end, callback = function(v) S.respawnWait = v end })
    Toggle(cA, { title = "Wait for killer to leave", default = true, flag = "waitForKiller",
        callback = function(v) S.waitForKiller = v end })
    Toggle(cA, { title = "Hop if killed 3x by same player", default = true, flag = "hopOnKills",
        callback = function(v) S.hopOnKills = v end })
    Label(cA, { text = "Used by Died TP and the autofarms. Waits up\nto 90s for them to move 150 studs away.",
        color = THEME.sub, size = 10, wrap = true, height = 30 })


    local c4 = Card(secDied, "Passive Training")
    Toggle(c4, { title = "Jump Power", default = true, flag = "OptJP", callback = function(v) S.jp = v end })
    Toggle(c4, { title = "Walk Speed", default = true, flag = "OptWS", callback = function(v) S.ws = v end })
    Label(c4, { text = "While a farm is running, your heaviest\nmovement weight is worn for these.", color = THEME.sub,
        size = 11, wrap = true, height = ITEM_H })
end)() end

-- ===== Autofarm =====
local secFarm = Section("Autofarm")
local farmStatusLbl, questStatusLbl
do (function()
    local c2 = Card(secFarm, "Stat Autofarm")
    Toggle(c2, { title = "Enabled", flag = "farmOn", callback = function(v)
        if not v then Live.cancelTravel() end
        S.farmOn = v
        if not v then
            Guide.clear()
            Farm.planId = nil
        end
    end })
    Cycle(c2, { title = "Stat", values = { "Fist Strength", "Body Toughness", "Psychic Power", "Movement Speed", "Jump Force", "Fist + Body (pool)" },
        default = "Fist Strength", flag = "farmStat", callback = function(v)
            if S.farmStat ~= v then Live.cancelTravel() end -- go to the new spot straight away
            S.farmStat = v
        end })
    Toggle(c2, { title = "Train for main quest first", flag = "questTrain", callback = function(v) S.questTrain = v end })
    farmStatusLbl = Label(c2, { text = "Status: Off", color = THEME.sub, size = 11, wrap = true })

    local c3 = Card(secFarm, "Autofarm Options")
    Toggle(c3, { title = "Auto Use Training Tool", default = true, flag = "farmTrain",
        callback = function(v) S.farmTrain = v end })
    -- needs flight (Sath quest 9, 10k JF): PP meditates while flying; in BT pools (until chains)
    -- it flies in the pool and meditates too
    Toggle(c3, { title = "Fly & meditate while training", default = true, flag = "flyMeditate",
        callback = function(v) S.flyMeditate = v end })
    Toggle(c3, { title = "Stay Invisible", default = true, flag = "farmInvis", callback = function(v) S.farmInvis = v end })
    UI.questGoalLbl = Label(c3, { text = "", color = THEME.sub, size = 11 })

    local cTr = Card(secFarm, "Farm Travel")
    Cycle(cTr, { title = "Travel", values = { "Tween", "Guide" }, default = "Tween", flag = "farmMode",
        callback = function(v)
            S.farmMode = v
            if v == "Tween" then Guide.clear() end
        end })
    Slider(cTr, { title = "Tween Speed (higher = slower)", min = 6, max = 20, default = 20, flag = "farmSpeed",
        callback = function(v) S.farmSpeed = v end })

    Button(cTr, { title = "Clear Guide Arrow", callback = function() Guide.clear() end })

    local c4b = Card(secFarm, "Body Toughness")
    -- one control: 1x = stay alive, anything above = death train with pools up to that many
    -- times your BT
    -- the game lets you into a pool with 1/20 of its requirement, so 20x is the most it allows
    Slider(c4b, { title = "Death train", min = 1, max = 20, step = 1, default = 1, flag = "deathFactor",
        format = function(v) return v <= 1 and "off" or string.format("up to %dx", v) end,
        callback = function(v) S.deathFactor = v end })
    Label(c4b, { text = "Off: best pool you meet, hides when low HP.\nOn: pools up to that many times your BT,\nkeeps dying (no hiding). Chains still need full req.",
        color = THEME.sub, size = 10, wrap = true, height = 44 })
    Slider(c4b, { title = "Stop death training once alive", min = 0, max = 1440, step = 30, default = 60, flag = "aliveGuard",
        format = function(v) return v <= 0 and "never" or (v < 60 and v .. "m" or string.format("%gh", v / 60)) end,
        callback = function(v) S.aliveGuard = v end })

    local c4 = Card(secFarm, "Weights & Safety")
    Toggle(c4, { title = "Use Dumbbells (FS)", default = true, flag = "useDumbbell",
        callback = function(v) S.useDumbbell = v end })
    Toggle(c4, { title = "Use Chains (BT)", default = true, flag = "useChains",
        callback = function(v) S.useChains = v end })
    Slider(c4, { title = "BT: hide below HP", min = 10, max = 80, step = 5, default = 35, flag = "retreatHp",
        format = function(v) return v .. "%" end,
        callback = function(v) S.retreatHp = v end })
    Label(c4, { text = FS_DUMBBELL_SPOT and "Dumbbell spot: set" or "Dumbbell spot: not set (trains in place)",
        color = THEME.sub, size = 11 })

    local c5 = Card(secFarm, "Auto Quests")
    Toggle(c5, { title = "Claim Main Quest (Sath)", flag = "questMain", callback = function(v) S.questMain = v end })
    Toggle(c5, { title = "Claim Daily Quests", flag = "questDaily", callback = function(v) S.questDaily = v end })
    Toggle(c5, { title = "Claim Weekly Quests", flag = "questWeekly", callback = function(v) S.questWeekly = v end })
    questStatusLbl = Label(c5, { text = "Quests: idle", color = THEME.sub, size = 11 })

    local c6 = Card(secFarm, "Auto Claim")
    Toggle(c6, { title = "Collection rewards", flag = "claimCollection", callback = function(v) S.claimCollection = v end })
    Toggle(c6, { title = "NPC Index rewards", flag = "claimIndex", callback = function(v) S.claimIndex = v end })
    Toggle(c6, { title = "Auto Equip Best", flag = "equipBest", callback = function(v) S.equipBest = v end })
    Toggle(c6, { title = "Special Quest (Frost Wraith)", flag = "questSpecial", callback = function(v) S.questSpecial = v end })
end)() end

-- ===== Teleports =====
local secTp = Section("Teleports")
local ppHandle
for _, cat in ipairs(TRAINING) do
    if cat.key == "PP" then
        -- one card for every Psychic spot: Teleport picks the best one you've unlocked
        local waterfall = cat.areas[1]
        for _, a in ipairs(cat.areas) do
            if a.thumb then waterfall = a end
        end
        local ppSigns = {}
        for _, a in ipairs(cat.areas) do
            if a.warn then table.insert(ppSigns, a.warn) end
        end
        ppHandle = Showcase(secTp, {
            title = "Psychic Power", header = "Psychic Power  (best spot)",
            sub = "", placeholder = "PP", button = "Teleport",
            -- all the Psychic islands; zooms to your best one when you're on this card
            thumb = { region = Vector3.new(-2625, 5525, -500), size = Vector3.new(330, 300, 260) },
            signs = ppSigns, signsWhenClose = true,
            focusArea = function()
                local v = readStat("PP")
                return v and bestArea("PP", v) or cat.areas[1]
            end,
            callback = function()
                local v = readStat("PP")
                local area = v and bestArea("PP", v)
                if area then
                    goToArea(area)
                else
                    UI.notify(v and "No Psychic spot unlocked yet (needs 1M PP)" or "Can't read your PP")
                end
            end,
        })
        waterfall.handle = ppHandle -- lets the preview retry loop reload it
        continue
    end
    for i, area in ipairs(cat.areas) do
        area.handle = Showcase(secTp, {
            title = area.name,
            header = string.format("%s  %d/%d", cat.name, i, #cat.areas),
            sub = (area.mult and (area.mult .. "  ") or "") .. (area.req and ((area.req > 0 and ("needs " .. formatNum(area.req)) or "no requirement")) or ""),
            placeholder = area.req and (cat.key .. " " .. formatNum(area.req)) or cat.key,
            thumb = area.thumb,
            signs = area.warn and { area.warn } or nil,
            view = area.view,
            focusArea = area.focus and function() return area end or nil,
            focusPitch = area.focus and area.focus.pitch, focusDistScale = area.focus and area.focus.distScale,
            focusDist = area.focus and area.focus.dist, focusCenter = area.focus and area.focus.center,
            button = "Teleport",
            callback = function() goToArea(area) end,
        })
    end
end

-- ===== Players =====
local secPlayers = Section("Players")
local playerCards = {}
do (function()
    local queued = false
    local function tpToPlayer(plr)
        local char = plr.Character
        local r = char and char:FindFirstChild("HumanoidRootPart")
        if not r then
            UI.notify(plr.DisplayName .. " isn't loaded")
            return
        end
        local cf = r.CFrame * CFrame.new(0, 0, 4) -- just behind them
        if S.farmMode == "Guide" then
            Guide.set("plr:" .. plr.UserId, plr.DisplayName, cf, char, true)
            UI.notify("Follow the arrow to " .. plr.DisplayName)
        else
            task.spawn(travelTo, cf, S.farmSpeed, true)
        end
    end

    -- watching: the camera follows their character instead of yours (one at a time)
    local function setWatch(plr)
        Live.watching = plr
        local cam = workspace.CurrentCamera
        local char = plr and plr.Character or player.Character
        local hum = char and char:FindFirstChildOfClass("Humanoid")
        if hum then cam.CameraSubject = hum end
        for p, h in pairs(playerCards) do
            if h.SetWatching then h:SetWatching(p == plr) end
        end
    end
    Live.stopWatching = function() if Live.watching then setWatch(nil) end end
    track(player.CharacterAdded:Connect(function()
        -- your own respawn snaps the camera back to you; keep watching
        task.wait(0.5)
        if Live.watching then setWatch(Live.watching) end
    end))
    track(Players.PlayerRemoving:Connect(function(plr)
        if plr == Live.watching then setWatch(nil); UI.notify(plr.DisplayName .. " left") end
    end))
    gui.Destroying:Connect(function() if Live.watching then pcall(setWatch, nil) end end)

    local function rebuild()
        UI.clearDynamic(secPlayers)
        table.clear(playerCards)
        local list = {}
        for _, plr in ipairs(Players:GetPlayers()) do
            if plr ~= player and plr.Parent then table.insert(list, plr) end
        end
        table.sort(list, function(a, b) return a.DisplayName:lower() < b.DisplayName:lower() end)
        if #list == 0 then
            local c = Card(secPlayers, "No other players", true)
            Label(c, { text = "You're the only one in this server.", color = THEME.sub, size = 12 })
        end
        for i, plr in ipairs(list) do
            local h = Showcase(secPlayers, {
                title = plr.DisplayName, header = string.format("Player  %d/%d", i, #list),
                sub = "@" .. plr.Name, placeholder = string.upper(string.sub(plr.DisplayName, 1, 2)),
                button = "Teleport", dynamic = true,
                callback = function() tpToPlayer(plr) end,
                eye = function() setWatch(Live.watching ~= plr and plr or nil) end,
            })
            h.player = plr
            if Live.watching == plr then task.defer(function() h:SetWatching(true) end) end
            playerCards[plr] = h
            if plr.Character then UI.queueThumb(function() h:SetThumb(plr.Character, true) end) end
            task.spawn(function()
                local ok, img = pcall(function()
                    return Players:GetUserThumbnailAsync(plr.UserId, Enum.ThumbnailType.AvatarBust, Enum.ThumbnailSize.Size150x150)
                end)
                if ok then h:SetImage(img) end
            end)
        end
        UI.rebuild()
    end
    local function queueRebuild()
        if queued then return end
        queued = true
        task.delay(1, function()
            queued = false
            if not S.Unloaded then rebuild() end
        end)
    end
    local function hookPlayer(plr)
        if plr == player then return end
        track(plr.CharacterAdded:Connect(function(char)
            if Live.watching == plr then task.wait(0.3); setWatch(plr) end
            task.wait(1.5) -- let the avatar finish loading its clothes / accessories
            local h = playerCards[plr]
            if h then h:SetThumb(char, true) end
        end))
    end
    for _, plr in ipairs(Players:GetPlayers()) do hookPlayer(plr) end
    track(Players.PlayerAdded:Connect(function(plr)
        hookPlayer(plr)
        queueRebuild()
    end))
    track(Players.PlayerRemoving:Connect(queueRebuild))
    rebuild()
end)() end

-- ===== Squad skills =====
-- Power Sense (squad mission 2 reward) switches itself off every time you join, so this turns
-- it back on once after joining. If you switch it off yourself afterwards it stays off.
do (function()
    local c = Card(secDied, "Squad Skills")
    Toggle(c, { title = "Turn Power Sense on after joining", default = true, flag = "senseAuto",
        callback = function(v) S.senseAuto = v end })
    Toggle(c, { title = "Leaderboard places under Sense names", default = true, flag = "senseLb",
        callback = function(v) S.senseLb = v end })
    Toggle(c, { title = "Show players Sense can't (red)", default = false, flag = "senseRed",
        callback = function(v) S.senseRed = v end })
    local lbl = Label(c, { text = "Waiting for the game...", color = THEME.sub, size = 10, wrap = true, height = 30 })
    local has, on, guarding, guardedBy = nil, nil, nil, nil
    local function show()
        local t = has == false and "You don't have Power Sense (squad mission 2)"
            or ("Power Sense: " .. (on and "ON" or "OFF"))
        if guarding then t ..= "  ·  guarding " .. guarding end
        if guardedBy then t ..= "  ·  guarded by " .. guardedBy end
        lbl:Set(t)
    end
    Remote.OnClientEvent:Connect(function(msg)
        if type(msg) ~= "table" then return end
        if msg[1] == "PowerSense_Handler" then
            on = msg[2] == true
            show()
        elseif msg[1] == "GuardianState_Handler" then
            has = type(msg[9]) == "table" and msg[9].Has == true
            guarding = type(msg[5]) == "string" and msg[5] or nil
            guardedBy = type(msg[6]) == "string" and msg[6] or nil
            show()
        end
    end)
    task.spawn(function()
        local t0 = os.clock()
        repeat task.wait(1) until S.Unloaded or os.clock() - t0 > 60
            or (type(plrData()) == "table" and plrData().Finished_SetUpGuiInfo)
        task.wait(4)
        for _ = 1, 5 do
            if S.Unloaded or S.senseAuto == false or on == true then break end
            -- the game's own button is only shown when you have the skill
            local sg = player.PlayerGui:FindFirstChild("ScreenGui")
            local btn = sg and sg:FindFirstChild("PowerSense_Btn")
            if has == nil and btn then has = btn.Visible end
            if btn and on == nil then on = string.find(btn.Text, "ON") ~= nil end
            if has and not on then
                fire("PowerSense_Request", true)
                UI.log("[squad] turning Power Sense back on")
            elseif has == false then
                break
            end
            task.wait(4)
        end
        show()
    end)
end)() end

-- Sense extras: leaderboard places under the game's blue Sense names, and everyone Sense doesn't
-- show (too strong for it) drawn the same way in red.
do (function()
    local RED = Color3.fromRGB(255, 75, 75)
    local folder = Instance.new("Folder")
    folder.Name = "SPTS_SenseRed"
    folder.Parent = workspace
    local gui = create("ScreenGui", { Name = "SPTS_SenseRed", ResetOnSpawn = false, IgnoreGuiInset = true,
        DisplayOrder = -19, Parent = player:WaitForChild("PlayerGui") })
    table.insert(Connections, { Disconnect = function() folder:Destroy() gui:Destroy() end })
    local red = {} -- [player] = { tag, sub, light }
    local function byDisplay(dn)
        for _, p in ipairs(Players:GetPlayers()) do
            if p.DisplayName == dn then return p end
        end
    end
    local function places(p)
        return p and (Live.lbFind and (Live.lbFind(p.Name) or Live.lbFind(p.DisplayName))) or nil
    end
    local function dropRed(p)
        local r = red[p]
        if not r then return end
        pcall(function() r.tag:Destroy() end)
        if r.light then pcall(function() r.light:Destroy() end) end
        red[p] = nil
    end
    track(Players.PlayerRemoving:Connect(dropRed))

    -- names follow their player on screen (same rules as the game's: only past 60 studs)
    track(RunService.RenderStepped:Connect(function()
        local cam = workspace.CurrentCamera
        if not cam or next(red) == nil then return end
        for p, r in pairs(red) do
            local hrp = p.Character and p.Character:FindFirstChild("HumanoidRootPart")
            if hrp and (hrp.Position - cam.CFrame.Position).Magnitude > 60 then
                local v, on = cam:WorldToViewportPoint(hrp.Position + Vector3.new(0, 5, 0))
                r.tag.Visible = on
                r.tag.Position = UDim2.fromOffset(v.X, v.Y)
            else
                r.tag.Visible = false
            end
        end
    end))

    task.spawn(function()
        while not S.Unloaded do
            task.wait(0.5)
            pcall(function()
                local cam = workspace.CurrentCamera
                local h = math.clamp((cam and cam.ViewportSize.Y or 720) * 0.034, 16, 40)
                -- 1) places under the game's own Sense tags
                local names = player.PlayerGui:FindFirstChild("PowerSense_Names")
                for _, tag in ipairs(names and names:GetChildren() or {}) do
                    if tag:IsA("TextLabel") then
                        local sub = tag:FindFirstChild("SPTS_Places")
                        local txt = S.senseLb ~= false and places(byDisplay(tag.Text)) or nil
                        if txt and not sub then
                            sub = create("TextLabel", { Name = "SPTS_Places", AnchorPoint = Vector2.new(0.5, 0),
                                Position = UDim2.new(0.5, 0, 1, 0), Size = UDim2.new(1, 0, 0.55, 0),
                                BackgroundTransparency = 1, Font = Enum.Font.GothamBold, TextScaled = true,
                                TextColor3 = Color3.fromRGB(255, 215, 90), TextStrokeTransparency = 0.3, Parent = tag })
                        end
                        if sub then
                            sub.Visible = txt ~= nil
                            sub.Text = txt or ""
                            sub.TextTransparency = tag.TextTransparency
                        end
                    end
                end
                -- 2) red for everyone the game isn't already highlighting
                local sensed = {}
                local local_ = workspace:FindFirstChild("PowerSense_Local")
                for _, hl in ipairs(local_ and local_:GetChildren() or {}) do
                    if hl:IsA("Highlight") and hl.Adornee then sensed[hl.Adornee] = true end
                end
                for _, tag in ipairs(names and names:GetChildren() or {}) do
                    local p = tag:IsA("TextLabel") and byDisplay(tag.Text)
                    if p and p.Character then sensed[p.Character] = true end
                end
                local list = {}
                for _, p in ipairs(Players:GetPlayers()) do
                    local ch = p.Character
                    local hrp = ch and ch:FindFirstChild("HumanoidRootPart")
                    if S.senseRed and p ~= player and hrp and not sensed[ch] then
                        table.insert(list, { p, (cam and (hrp.Position - cam.CFrame.Position).Magnitude) or 0 })
                    else
                        dropRed(p)
                    end
                end
                table.sort(list, function(x, y) return x[2] < y[2] end)
                for i, e in ipairs(list) do
                    local p = e[1]
                    local r = red[p]
                    if not r then
                        local tag = create("TextLabel", { Name = "SenseRed_Tag", AnchorPoint = Vector2.new(0.5, 1),
                            BackgroundTransparency = 1, Font = Enum.Font.FredokaOne, Text = p.DisplayName,
                            TextColor3 = RED, TextScaled = true, TextStrokeColor3 = Color3.fromRGB(44, 6, 6),
                            TextStrokeTransparency = 0, Visible = false, Parent = gui })
                        local sub = create("TextLabel", { AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(0.5, 0, 1, 0),
                            Size = UDim2.new(1, 0, 0.55, 0), BackgroundTransparency = 1, Font = Enum.Font.GothamBold,
                            TextScaled = true, TextColor3 = Color3.fromRGB(255, 215, 90), TextStrokeTransparency = 0.3,
                            Text = "", Parent = tag })
                        r = { tag = tag, sub = sub }
                        red[p] = r
                    end
                    r.tag.Size = UDim2.fromOffset(h * 8, h)
                    local txt = S.senseLb ~= false and places(p) or nil
                    r.sub.Text, r.sub.Visible = txt or "", txt ~= nil
                    -- Roblox draws at most 31 highlights; the game uses up to 20, so the 10 nearest get one
                    if i <= 10 then
                        if not r.light or r.light.Adornee ~= p.Character then
                            if r.light then r.light:Destroy() end
                            r.light = create("Highlight", { Name = "SenseRed_Light", Adornee = p.Character,
                                DepthMode = Enum.HighlightDepthMode.AlwaysOnTop, FillColor = RED, OutlineColor = RED,
                                FillTransparency = 0.6, OutlineTransparency = 0.1, Parent = folder })
                        end
                    elseif r.light then
                        r.light:Destroy()
                        r.light = nil
                    end
                end
            end)
        end
    end)
end)() end

-- ===== Leaderboards =====
-- The game's boards (10 pages of 100 = #1-#1000 each): page 1 read off the board itself, pages
-- 2-10 asked from the server the same way the board's own < > buttons do (BoardPage_Request). You, your squad and your friends are
-- highlighted, anyone in this server gets a dot, and your own place on each board comes from
-- the server too (BoardPlaces), even past #1000.
do (function()
    local sec = Section("Leaderboards")
    Live.secLb = sec
    local BOARDS = {
        { key = "TP", title = "Total Power", unit = "TP", part = "TotalPowerLeaderBoardPart" },
        { key = "FS", title = "Fist Strength", unit = "FS", part = "FistStrengthLeaderBoardPart" },
        { key = "BT", title = "Body Toughness", unit = "BT", part = "BodyToughnessLeaderBoardPart" },
        { key = "PP", title = "Psychic Power", unit = "PP", part = "PsychicPowerLeaderBoardPart" },
        { key = "Hero", title = "Superheroes (REP)", unit = "REP", part = "SuperHeroREPLeaderBoardPart" },
        { key = "Villain", title = "Supervillains (REP)", unit = "REP", neg = true, part = "SuperVillainREPLeaderBoardPart" },
        -- the back of the True Grinders board: Free To Play, one list per stat (server keys F2P_TP..)
        { key = "F2P_TP", title = "Free To Play", unit = "TP", part = "FreeToPlayLeaderBoardPart", list = "TP",
            tabs = { "TP", "FS", "BT", "PP" }, tab = 1 },
        -- time spent training; only its top 100 is shown (on the board itself)
        { key = "TG", title = "True Grinders (time)", unit = "", part = "TrueGrindersLeaderBoardPart",
            onePage = true, textScore = true },
    }
    local SHORT = { F2P_TP = "F2P TP", F2P_FS = "F2P FS", F2P_BT = "F2P BT", F2P_PP = "F2P PP", TG = "TG" }
    local PAGES = 10
    local COL = {
        you = THEME.accent, squad = Color3.fromRGB(90, 170, 255), friend = Color3.fromRGB(110, 225, 130),
    }
    local data, places = {}, {}     -- data[key][page] = { rows = {{name, value}...}, at = clock }
    -- name -> "#12 TP · #340 FS" across every loaded page (used by the Sense tags)
    local index, indexAt = {}, -1e9
    local readBoardPart
    function Live.lbFind(name)
        if not name then return nil end
        if os.clock() - indexAt > 10 then
            indexAt = os.clock()
            local best = {}
            local function note(n, key, rank)
                n = string.lower(tostring(n))
                best[n] = best[n] or {}
                if not best[n][key] or rank < best[n][key] then best[n][key] = rank end
            end
            -- page 1 of every board (and every Free To Play list) straight off the boards
            for _, b in ipairs(BOARDS) do
                for _, t in ipairs(b.tabs or { false }) do
                    local key = t and ("F2P_" .. t) or b.key
                    local rows = readBoardPart({ part = b.part, list = t or nil, textScore = b.textScore })
                    for i, r in ipairs(rows or {}) do note(r[1], key, i) end
                end
            end
            for key, pages in pairs(data) do
                for p, d in pairs(pages) do
                    for i, r in ipairs(type(d.rows) == "table" and d.rows or {}) do
                        note(r[1], key, (p - 1) * 100 + i)
                    end
                end
            end
            index = {}
            for n, ks in pairs(best) do
                local t = {}
                for key, rank in pairs(ks) do table.insert(t, { key, rank }) end
                table.sort(t, function(x, y) return x[2] < y[2] end)
                local bits = {}
                for i = 1, math.min(#t, 3) do
                    table.insert(bits, "#" .. t[i][2] .. " " .. (SHORT[t[i][1]] or t[i][1]))
                end
                index[n] = table.concat(bits, " · ")
            end
        end
        return index[string.lower(name)]
    end
    local friends, friendsAt = {}, -1e9
    local function loadFriends()
        if os.clock() - friendsAt < 300 then return end
        friendsAt = os.clock()
        task.spawn(function()
            local ok, pages = pcall(function() return Players:GetFriendsAsync(player.UserId) end)
            if not ok then return end
            local set = {}
            for _ = 1, 10 do
                for _, f in ipairs(pages:GetCurrentPage()) do set[string.lower(f.Username)] = true end
                if pages.IsFinished then break end
                if not pcall(function() pages:AdvanceToNextPageAsync() end) then break end
            end
            friends = set
        end)
    end
    local function squadSet()
        local set = {}
        local sg = player.PlayerGui:FindFirstChild("ScreenGui")
        local list = sg and sg:FindFirstChild("MenuFrame") and sg.MenuFrame:FindFirstChild("SquadFrame")
        list = list and list:FindFirstChild("HaveSquad_Frame") and list.HaveSquad_Frame:FindFirstChild("MemberList_SF")
        for _, f in ipairs(list and list:GetChildren() or {}) do
            if f:IsA("Frame") then set[string.lower(f.Name)] = true end
        end
        return set
    end
    -- page 1 only exists on the physical board (the server answers pages 2-10); the boards are
    -- loaded wherever you are on the map
    function readBoardPart(b)
        local lb = workspace:FindFirstChild("Leaderboards")
        local part = b.part and lb and lb:FindFirstChild(b.part)
        local gui = part and part:FindFirstChild("SurfaceGui")
        local sf = gui and gui:FindFirstChild("ScrollingFrame")
        if gui and b.list then
            -- Free To Play keeps one list per stat, marked with a FreeList attribute
            for _, ch in ipairs(gui:GetChildren()) do
                if ch:GetAttribute("FreeList") == b.list then sf = ch break end
            end
        end
        if not sf then return nil end
        local rows = {}
        for i = 1, 100 do
            local n, s = sf:FindFirstChild("Name" .. i, true), sf:FindFirstChild("Score" .. i, true)
            if not (n and s) or n.Text == "" then break end
            local who = string.match(n.Text, "^%s*%d+%)%s*(.-)%s*$") or n.Text
            rows[i] = { who, tonumber(s:GetAttribute("NumRaw")) or parseStat(s.Text) or 0, b.textScore and s.Text or nil }
        end
        return #rows > 0 and rows or nil
    end

    local views = {}
    local repaint
    local lastAsk = 0
    local function ask(key, page)
        if page < 2 then return end
        local d = data[key] and data[key][page]
        if d and d.asked and os.clock() - d.asked < 3 then return end
        local wait = 0.7 - (os.clock() - lastAsk)
        if wait > 0 then task.wait(wait) end
        lastAsk = os.clock()
        data[key] = data[key] or {}
        data[key][page] = data[key][page] or {}
        data[key][page].asked = os.clock()
        fire("BoardPage_Request", key, page)
    end
    Remote.OnClientEvent:Connect(function(msg)
        if type(msg) ~= "table" then return end
        if msg[1] == "BoardPage" and type(msg[2]) == "string" and type(msg[3]) == "number" then
            data[msg[2]] = data[msg[2]] or {}
            local d = data[msg[2]][msg[3]] or {}
            data[msg[2]][msg[3]] = d
            d.rows = type(msg[4]) == "table" and msg[4] or false
            d.at = os.clock()
            local v = views[msg[2]]
            if v and repaint then task.defer(pcall, repaint, v) end
        elseif msg[1] == "BoardPlaces" then
            local t = {}
            for k, n in string.gmatch(tostring(msg[2] or ""), "([%w_]+):(%d+)") do t[k] = tonumber(n) end
            places = t
            for _, v in pairs(views) do task.defer(pcall, repaint, v) end
        end
    end)

    local function mkBtn(parent, txt, x, anchor)
        return create("TextButton", {
            AnchorPoint = Vector2.new(anchor or 0, 0), Position = UDim2.new(x, anchor == 1 and -4 or 4, 0, 0),
            Size = UDim2.fromOffset(26, 16), BackgroundColor3 = THEME.accent, Text = txt, Font = Enum.Font.GothamBold,
            TextSize = 11, TextColor3 = Color3.fromRGB(20, 20, 20), AutoButtonColor = true, Parent = parent,
        }, { corner(5) })
    end
    for _, b in ipairs(BOARDS) do
        local c = Card(sec, b.title)
        local f = itemBase(c, ITEM_H * 4 + ITEM_PAD * 3)
        f.AutoButtonColor = false
        local head = create("TextButton", { Position = UDim2.fromOffset(10, 3), Size = UDim2.new(1, b.tabs and -64 or -20, 0, 15),
            BackgroundTransparency = 1, Text = "Loading...", Font = Enum.Font.GothamMedium, TextSize = 11,
            TextColor3 = THEME.sub, TextXAlignment = Enum.TextXAlignment.Left, TextTruncate = Enum.TextTruncate.AtEnd,
            AutoButtonColor = false, Parent = f })
        local sf = create("ScrollingFrame", {
            Position = UDim2.fromOffset(4, 21), Size = UDim2.new(1, -8, 1, -45), BackgroundTransparency = 1,
            BorderSizePixel = 0, ScrollBarThickness = 3, ScrollBarImageColor3 = THEME.sub,
            CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.Y, Parent = f,
        }, { create("UIListLayout", { Padding = UDim.new(0, 1), SortOrder = Enum.SortOrder.LayoutOrder }) })
        table.insert(UI.scrollers, sf)
        local bar = create("Frame", { AnchorPoint = Vector2.new(0, 1), Position = UDim2.new(0, 0, 1, -4),
            Size = UDim2.new(1, 0, 0, 16), BackgroundTransparency = 1, Parent = f })
        local prev = mkBtn(bar, "<", 0)
        local nxt = mkBtn(bar, ">", 1, 1)
        local pageLbl = text(bar, { Position = UDim2.fromOffset(34, 0), Size = UDim2.new(1, -68, 1, 0), TextSize = 10,
            TextColor3 = THEME.sub, Text = "", TextXAlignment = Enum.TextXAlignment.Center })
        local v = { b = b, card = c, head = head, sf = sf, rows = {}, page = 1, pageLbl = pageLbl, prev = prev, nxt = nxt }
        views[b.key] = v
        local function go(p)
            p = math.clamp(p, 1, b.onePage and 1 or PAGES)
            if p == v.page then return end
            v.page = p
            sf.CanvasPosition = Vector2.new()
            pcall(repaint, v)
            local d = data[b.key] and data[b.key][p]
            if p > 1 and not (d and d.rows and os.clock() - (d.at or 0) < 120) then task.spawn(ask, b.key, p) end
        end
        if b.tabs then
            -- switch between the Free To Play lists
            local tabBtn = create("TextButton", { AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -6, 0, 2),
                Size = UDim2.fromOffset(48, 16), BackgroundColor3 = THEME.accent, Text = b.tabs[b.tab] .. " \u{25B8}",
                Font = Enum.Font.GothamBold, TextSize = 10, TextColor3 = Color3.fromRGB(20, 20, 20), Parent = f }, { corner(5) })
            tabBtn.MouseButton1Click:Connect(function()
                views[b.key] = nil
                b.tab = b.tab % #b.tabs + 1
                local t = b.tabs[b.tab]
                b.key, b.list, b.unit = "F2P_" .. t, t, t
                views[b.key] = v
                tabBtn.Text = t .. " \u{25B8}"
                v.page = 1
                sf.CanvasPosition = Vector2.new()
                pcall(repaint, v)
            end)
        end
        prev.MouseButton1Click:Connect(function() go(v.page - 1) end)
        nxt.MouseButton1Click:Connect(function() go(v.page + 1) end)
        -- click the top line to jump to the page with you (or the first of yours)
        head.MouseButton1Click:Connect(function() if v.jump then go(v.jump) end end)
    end

    function repaint(view)
        local b = view.b
        local squad = squadSet()
        local here = {}
        for _, p in ipairs(Players:GetPlayers()) do
            here[string.lower(p.Name)] = true
            here[string.lower(p.DisplayName)] = true
        end
        local me = string.lower(player.Name)
        local function tagOf(n)
            n = string.lower(n)
            return (n == me and "you") or (squad[n] and "squad") or (friends[n] and "friend") or nil, n
        end
        -- everyone of yours across every loaded page, for the top line
        local mine, myRank = {}, places[b.key]
        local pagesLoaded = 0
        for p = 1, b.onePage and 1 or PAGES do
            local d = data[b.key] and data[b.key][p]
            local rows = d and d.rows
            if p == 1 then rows = readBoardPart(b) end
            if rows then
                pagesLoaded += 1
                for i, r in ipairs(rows) do
                    local tag = tagOf(tostring(r[1]))
                    local rank = (p - 1) * 100 + i
                    if tag == "you" then myRank = myRank or rank
                    elseif tag then table.insert(mine, { rank = rank, name = tostring(r[1]), page = p }) end
                end
            end
        end
        -- this page
        local d = data[b.key] and data[b.key][view.page]
        local rows = d and d.rows
        if view.page == 1 then rows = readBoardPart(b) end
        local base = (view.page - 1) * 100
        for i, r in ipairs(rows or {}) do
            local row = view.rows[i]
            if not row then
                -- (a table: custom fields can't be set on the Frame itself)
                row = { f = create("Frame", { Size = UDim2.new(1, -4, 0, 17), BackgroundTransparency = 1, LayoutOrder = i, Parent = view.sf },
                    { corner(4) }) }
                row.rank = text(row.f, { Position = UDim2.fromOffset(3, 0), Size = UDim2.fromOffset(34, 17), TextSize = 10,
                    TextColor3 = THEME.sub, Text = "" })
                row.who = text(row.f, { Position = UDim2.fromOffset(38, 0), Size = UDim2.new(0.6, -38, 1, 0), TextSize = 11, Text = "" })
                row.score = text(row.f, { AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -4, 0, 0),
                    Size = UDim2.new(0.4, -4, 1, 0), TextSize = 10, TextColor3 = THEME.sub, Text = "",
                    TextXAlignment = Enum.TextXAlignment.Right })
                view.rows[i] = row
            end
            local name = tostring(r[1])
            local tag, n = tagOf(name)
            local val = tonumber(r[2]) or 0
            row.f.Visible = true
            row.rank.Text = "#" .. (base + i)
            row.who.Text = (here[n] and "\u{25CF} " or "") .. name .. (tag and tag ~= "you" and ("  (" .. tag .. ")") or "")
            row.who.TextColor3 = tag and COL[tag] or THEME.text
            row.who.Font = tag and Enum.Font.GothamBold or Enum.Font.GothamMedium
            row.score.Text = r[3] or ((b.neg and "-" or "") .. formatNum(val) .. " " .. b.unit)
            row.f.BackgroundColor3 = tag and COL[tag] or THEME.item
            row.f.BackgroundTransparency = tag and 0.82 or 1
        end
        for i = #(rows or {}) + 1, #view.rows do view.rows[i].f.Visible = false end

        local bits = { myRank and ("You: #" .. myRank) or "You're not on it" }
        for i = 1, math.min(#mine, 3) do table.insert(bits, mine[i].name .. " #" .. mine[i].rank) end
        if #mine > 3 then table.insert(bits, "+" .. (#mine - 3) .. " more") end
        view.head.Text = (pagesLoaded == 0 and not myRank) and "Loading..." or table.concat(bits, "  ·  ")
        view.head.TextColor3 = myRank and THEME.accent or THEME.sub
        view.jump = (myRank and myRank <= PAGES * 100 and math.ceil(myRank / 100)) or (mine[1] and mine[1].page) or nil

        local full = rows and #rows >= 100
        view.pageLbl.Text = rows and (#rows > 0 and string.format("#%d - #%d", base + 1, base + #rows) or "No more places")
            or (d and d.rows == false and "Still being read, try soon")
            or (view.page == 1 and "Board not loaded yet")
            or (d and d.asked and os.clock() - d.asked > 4 and "No answer from the server yet")
            or "Loading..."
        view.prev.BackgroundTransparency = view.page > 1 and 0 or 0.75
        view.nxt.BackgroundTransparency = (not b.onePage and view.page < PAGES and (rows == nil or full)) and 0 or 0.75
    end

    -- Fetch every page of every board once (spaced out), then refresh every 15 minutes.
    -- A board stops early once a page comes back with fewer than 100 places.
    task.spawn(function()
        task.wait(8)
        while not S.Unloaded do
            loadFriends()
            pcall(fire, "ChatTagBoard_Request", "Tell")   -- your own place on each board
            for _, b in ipairs(BOARDS) do
                if not b.onePage then
                    for _, t in ipairs(b.tabs or { false }) do
                        local key = t and ("F2P_" .. t) or b.key
                        for p = 2, PAGES do
                            if S.Unloaded then return end
                            ask(key, p)
                            local t0 = os.clock()
                            repeat task.wait(0.2) until (data[key][p].at or 0) >= data[key][p].asked or os.clock() - t0 > 4
                            local rows = data[key][p].rows
                            if rows and #rows < 100 then break end
                        end
                    end
                end
                local v = views[b.key]
                if v then
                    local ok, err = pcall(repaint, v)
                    if not ok then UI.log("[leaderboards] " .. tostring(err)) end
                end
            end
            for _ = 1, 90 do
                if S.Unloaded then return end
                task.wait(10)
                -- keep the dots / highlights current between fetches
                if _ % 3 == 0 then for _, v in pairs(views) do pcall(repaint, v) end end
            end
        end
    end)
end)() end

-- ===== Farm HUDs (top of screen) =====
-- One card per farm (stats / NPCs). They stack at the top of the screen, and slide down
-- below the menu when it's clipped to the top (and back up when it closes or moves away).
do (function()
    local huds = {}
    function Live.makeHud(order, tall)
        local f = create("Frame", {
            AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(0.5, 0, 0, -130),
            Size = UDim2.fromOffset(460, tall and 118 or 96), BackgroundColor3 = THEME.bg, BackgroundTransparency = 0.08,
            Visible = false, ZIndex = 30, Parent = gui,
        }, { corner(12) })
        local st = stroke(THEME.accent, 0.3, 1.5)
        st.Parent = f
        local h = { frame = f, order = order, shown = false, closed = false, y = -130, height = tall and 118 or 96 }
        h.title = text(f, { Position = UDim2.fromOffset(18, 11), Size = UDim2.new(1, -60, 0, 14), TextSize = 12,
            Font = Enum.Font.GothamBold, TextColor3 = THEME.accent, Text = "", ZIndex = 31 })
        h.status = text(f, { Position = UDim2.fromOffset(18, 30), Size = UDim2.new(1, -36, 0, 26), TextSize = 20,
            Font = Enum.Font.GothamBold, TextColor3 = THEME.text, Text = "", ZIndex = 31 })
        h.stats = text(f, { Position = UDim2.fromOffset(18, 64), Size = UDim2.new(1, -36, 0, 18), TextSize = 14,
            TextColor3 = THEME.sub, Text = "", ZIndex = 31 })
        if tall then
            h.next = text(f, { Position = UDim2.fromOffset(18, 86), Size = UDim2.new(1, -36, 0, 18), TextSize = 14,
                Font = Enum.Font.GothamBold, TextColor3 = THEME.accent, Text = "", ZIndex = 31 })
        end
        local x = create("TextButton", {
            AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -10, 0, 10), Size = UDim2.fromOffset(26, 26),
            BackgroundColor3 = THEME.item, Text = "X", Font = Enum.Font.GothamBold, TextSize = 13,
            TextColor3 = THEME.sub, AutoButtonColor = true, ZIndex = 32, Parent = f,
        }, { corner(13) })
        x.MouseButton1Click:Connect(function() h.closed = true end)
        function h:paint()
            st.Color = THEME.accent
            h.title.TextColor3 = THEME.accent
        end
        table.insert(huds, h)
        return h
    end
    -- layout: visible cards stack from the top; below the menu while it's open at the top
    task.spawn(function()
        while not S.Unloaded do
            task.wait(0.1)
            local top = 10
            if UI.dockAtTop and UI.open then
                -- the menu sits at y = 0 and is DOCK_H tall (AbsolutePosition leaves out the top bar
                -- inset, which put the card over the menu)
                top = DOCK_H + 10
            end
            table.sort(huds, function(a, b) return a.order < b.order end)
            for _, h in ipairs(huds) do
                local want = h.want and not h.closed
                local y = want and top or -150
                if want then top = top + h.height + 8 end
                if want and not h.frame.Visible then h.frame.Visible = true end
                if math.abs(y - h.y) > 1 then
                    h.y = y
                    TweenService:Create(h.frame, TweenInfo.new(0.35, Enum.EasingStyle.Quart),
                        { Position = UDim2.new(0.5, 0, 0, y) }):Play()
                    if not want then
                        task.delay(0.36, function() if h.y < 0 then h.frame.Visible = false end end)
                    end
                end
            end
        end
        for _, h in ipairs(huds) do h.frame:Destroy() end
    end)

    -- stat autofarm HUD: what it's training, status, run time, gained this run, next goal
    local readStatRaw = readStat
    local sh = Live.makeHud(1, true)
    local run
    -- readStat only knows some stats (an unknown key errored and stopped the card)
    local function readStat(k)
        local ok, v = pcall(readStatRaw, k)
        return ok and v or nil
    end
    local function tick()
            local key = S.farmOn and (Live.trainKey or S.farmStat)
            if key == "FSBT" then key = "FS" end
            if S.farmOn and not run then
                run = { start = os.clock(), key = key, from = key and readStat(key) or 0 }
                sh.closed = false
            elseif not S.farmOn then
                run = nil
            elseif key and run.key ~= key then
                run.key, run.from = key, readStat(key) or 0 -- switched stat: count from here
            end
            sh.want = run ~= nil and S.npcHud ~= false
            if sh.want and not sh.closed then
                local t = os.clock() - run.start
                local now = run.key and readStat(run.key) or 0
                local gained = math.max(0, now - (run.from or now))
                sh:paint()
                sh.title.Text = string.format("STAT FARM  ·  %s", run.key or "-")
                sh.status.Text = Farm.status or "Starting..."
                -- next spot to unlock: its name, what it needs, and how long until you get there
                -- worked out every 10s from the flat per-tick rate, then held (no live wobble)
                local eta = run.eta or ""
                if os.clock() - (run.etaAt or 0) >= 10 then
                run.etaAt = os.clock()
                eta = ""
                local okG, req, name = pcall(Farm.nextGoal, run.key, now)
                if okG and req and req > now then
                    local okS, sec = pcall(Farm.simSeconds, run.key, now, req - now)
                    eta = string.format("Next: %s (%s %s)%s", name or "?", formatNum(req), run.key,
                        okS and sec and (" in " .. Farm.duration(sec)) or "")
                end
                run.eta = eta
                end
                -- flat rate: gain per tick x ticks per hour (FS 0.75s, BT 1.25s, PP 1.5s), like the ETAs
                local okR, perSec = pcall(Farm.statRate, run.key)
                local perHour = okR and perSec and perSec * 3600 or nil
                sh.stats.Text = string.format("%s   ·   +%s %s this run   ·   %s/h", Farm.duration(t), formatNum(gained), run.key or "",
                    perHour and formatNum(perHour) or "-")
                sh.next.Text = eta ~= "" and eta or "Best spot reached"
                sh.next.TextColor3 = THEME.accent
            end
    end
    task.spawn(function()
        local logged = false
        while not S.Unloaded do
            task.wait(0.5)
            -- an error here used to stop the card for good; now it's logged once and it carries on
            local ok, err = pcall(tick)
            if not ok and not logged then
                logged = true
                UI.log("[hud] stat card error: " .. tostring(err))
            end
        end
    end)
end)() end

-- ===== NPCs =====
local secNpc = Section("NPCs")
local npcButtons = {}
local npcStatusLbl
local function setNpcArea(n)
    if S.npcArea == n then n = nil end
    S.npcArea = n
    for a, b in pairs(npcButtons) do b:SetActive(a == n) end
    UI.notify(n and ("Farming NPC area " .. n) or "Stopped NPC autofarm")
end
-- saved with the config (autosave/autoload), so a rejoin mid-farm picks the same area back up
Flags.npcArea = {
    Get = function() return S.npcArea or 0 end,
    Set = function(_, v)
        v = tonumber(v)
        if v and v > 0 and S.npcArea ~= v then
            setNpcArea(v)
        elseif (not v or v == 0) and S.npcArea then
            setNpcArea(nil)
        end
    end,
}
do (function()
    local c1 = Card(secNpc, "NPC Autofarm")
    Cycle(c1, { title = "Mode", values = { "Melee", "Spot + Fireball" }, default = "Melee", flag = "npcMode",
        callback = function(v) S.npcMode = v end })
    Toggle(c1, { title = "Stay Invisible", default = true, flag = "stayInvis", callback = function(v) S.stayInvis = v end })
    npcStatusLbl = Label(c1, { text = "Not farming", color = THEME.sub, size = 12 })
    -- every status update also goes to the HUD
    local rawSet = npcStatusLbl.Set
    npcStatusLbl.Set = function(self, t)
        Live.npcStatus = t
        return rawSet(self, t)
    end
    -- 0% = only fireball when an NPC is up (as before); up to 100% = keep fireballing the spawns
    Slider(c1, { title = "Fireball when no NPC is up", min = 0, max = 100, step = 10, default = 0, flag = "fbSpam",
        format = function(v) return v == 0 and "only at NPCs" or (v >= 100 and "spam" or v .. "%") end,
        callback = function(v) S.fbSpam = v end })

    -- NPC farm HUD: status, runtime, kills / shards this run. X hides it until the farm is
    -- started again.
    local nh = Live.makeHud(2)
    local run = nil
    task.spawn(function()
        while not S.Unloaded do
            task.wait(0.5)
            local sess = Live.statsSession and Live.statsSession() or {}
            if S.npcArea and not run then
                run = { area = S.npcArea, start = os.clock(), kills0 = sess.npcKills or 0, shards0 = sess.shards or 0, sess = sess }
                nh.closed = false
            elseif run and run.sess ~= sess then
                -- the session got swapped (saved stats loaded after a rejoin): keep this run's
                -- counts but measure from the new totals (that showed +150k shards in <1m)
                run.kills0 = (sess.npcKills or 0) - ((run.lastK or run.kills0) - run.kills0)
                run.shards0 = (sess.shards or 0) - ((run.lastS or run.shards0) - run.shards0)
                run.sess = sess
            elseif not S.npcArea then
                run = nil
            elseif run.area ~= S.npcArea then
                run.area = S.npcArea
            end
            nh.want = run ~= nil and S.npcHud ~= false
            if nh.want and not nh.closed then
                local t = os.clock() - run.start
                run.lastK, run.lastS = sess.npcKills or 0, sess.shards or 0
                local kills = (sess.npcKills or 0) - run.kills0
                local shards = (sess.shards or 0) - run.shards0
                nh:paint()
                nh.title.Text = string.format("NPC FARM  ·  AREA %d  ·  %s", run.area, string.upper(S.npcMode or ""))
                -- Soul Attack has its own status; the fireball lines only matter with fireballs on
                local status = Live.soulStatus
                if not status and S.keyR then status = Live.npcStatus end
                if not status then
                    status = S.skSoul and "Soul Attack: waiting for an NPC in reach" or (Live.npcStatus or "Starting...")
                end
                nh.status.Text = status
                nh.stats.Text = string.format("%s   ·   %d kills (%s/h)   ·   +%s shards",
                    Farm.duration(t), kills, t >= 20 and tostring(math.floor(kills / t * 3600)) or "-", formatNum(shards))
            end
        end
    end)

    -- skills are sent as the game's own commands (from its input script), so focus doesn't matter
    local c2 = Card(secNpc, "Attacks")
    Toggle(c2, { title = "Sphere Punch / fireball", default = true, flag = "keyR", callback = function(v) S.keyR = v end })
    Toggle(c2, { title = "Bullet Punch", default = true, flag = "skBullet", callback = function(v) S.skBullet = v end })
    Toggle(c2, { title = "Auto Fireball (at mouse)", flag = "rspam", callback = function(v) S.rspam = v end })
    Toggle(c2, { title = "Soul Attack (main quest 12)", default = false, flag = "skSoul", callback = function(v) S.skSoul = v end })

    local c2b = Card(secNpc, "More Options")
    Toggle(c2b, { title = "Farm HUDs at top of screen", default = true, flag = "npcHud", callback = function(v) S.npcHud = v end })
    Toggle(c2b, { title = "Auto press C", default = false, flag = "keyC", callback = function(v) S.keyC = v end })
    Toggle(c2b, { title = "Auto press F", default = false, flag = "keyF", callback = function(v) S.keyF = v end })
    -- off: always fire straight at the area's aim point (looks like a parked macro)
    Toggle(c2b, { title = "Turn to NPCs off the line", default = false, flag = "npcReaim", callback = function(v) S.npcReaim = v end })

    local c3 = Card(secNpc, "Shops")
    Button(c3, { title = "Open Shard Shop", sub = "Spend shards", callback = function() openFrame("CraftFrame") end })
    Button(c3, { title = "Open Item Shop", sub = "Second NPC shop", callback = function() openFrame("ItemShop_Frame") end })

    for n = 1, 10 do
        npcButtons[n] = Showcase(secNpc, {
            title = "NPC Area " .. n,
            header = string.format("NPC Area  %d/10", n),
            sub = n == 8 and "Spot also hits area 7" or "Preview appears once one spawns",
            placeholder = tostring(n),
            button = "Farm", activeButton = "Stop",
            callback = function() setNpcArea(n) end,
        })
    end
    -- limited-time event area: the most spawns of any area, handy for the NPC daily / weekly quests
    if MonsterSpawnsFolder:FindFirstChild("101") then
        npcButtons[101] = Showcase(secNpc, {
            title = "Krampus (Christmas)",
            header = "NPC Area  Christmas event",
            sub = "14 spawns - best for NPC kill quests",
            placeholder = "101",
            button = "Farm", activeButton = "Stop",
            callback = function() setNpcArea(101) end,
        })
    end
end)() end

-- previews are only taken from NPCs that have settled in place (see GetMonsterAreaNumber),
-- and once an area has a preview it's kept for the session
local thumbDone = {}
function UI.npcThumbDone(a) return thumbDone[a] == true end

-- The game's Index menu keeps a model of every NPC (named by its area number), loaded from the
-- start, so previews no longer depend on an NPC having spawned near you.
local function loadIndexPreviews()
    local pg = player:FindFirstChild("PlayerGui")
    local sg = pg and pg:FindFirstChild("ScreenGui")
    local mf = sg and sg:FindFirstChild("MenuFrame")
    local idx = mf and mf:FindFirstChild("IndexFrame")
    local sf = idx and idx:FindFirstChild("Container_SF")
    if not sf then return end
    for _, entry in ipairs(sf:GetChildren()) do
        local vp = entry:FindFirstChild("NPC_Frame") and entry.NPC_Frame:FindFirstChild("ViewportFrame")
        local wm = vp and vp:FindFirstChild("WorldModel")
        for _, m in ipairs(wm and wm:GetChildren() or {}) do
            local a = tonumber(m.Name)
            if m:IsA("Model") and a and npcButtons[a] and not thumbDone[a] then
                thumbDone[a] = npcButtons[a]:SetThumb(m)
            end
        end
    end
end
local function discoverNpcThumbs()
    for _, m in ipairs(MonstersFolder:GetChildren()) do
        if m:IsA("Model") then
            local a = GetMonsterAreaNumber(m)
            if a and areaCache[m] and npcButtons[a] and not thumbDone[a] then
                thumbDone[a] = npcButtons[a]:SetThumb(m)
            end
        end
    end
end
track(MonstersFolder.ChildAdded:Connect(function(child)
    if child:IsA("Model") then
        GetMonsterAreaNumber(child) -- start its settle timer
        task.delay(NPC_SETTLE + 0.2, discoverNpcThumbs)
    end
end))
UI.npcDiscover = discoverNpcThumbs
task.spawn(function()
    pcall(loadIndexPreviews)
    for _, m in ipairs(MonstersFolder:GetChildren()) do GetMonsterAreaNumber(m) end
    while not S.Unloaded do
        task.wait(NPC_SETTLE + 1)
        pcall(loadIndexPreviews) -- in case the Index menu filled in late
        local ok, err = pcall(discoverNpcThumbs)
        if not ok then UI.log("[npc previews] " .. tostring(err)) end
        task.wait(6)
    end
end)

-- ===== Shards & Packs =====
-- Packs, costs and drops come from the game's CraftFrame; shop presences from ItemShop_Frame;
-- "do I own it" from the Presence page of the Collection menu.
local Packs = { list = {}, presenceToPack = {}, names = {}, shop = {}, images = {} }
do (function()
    local function sg()
        local pg = player:FindFirstChild("PlayerGui")
        return pg and pg:FindFirstChild("ScreenGui")
    end
    local function trim(t) return (string.gsub(t or "", "^%s*(.-)%s*$", "%1")) end
    Packs.trim = trim

    function Packs.shards()
        if Live.shards then return Live.shards end
        local cf = sg() and sg():FindFirstChild("CraftFrame")
        local lbl = cf and cf:FindFirstChild("Amount_txt")
        return lbl and parseStat(lbl.Text) or nil
    end

    function Packs.packFrame(id)
        local cf = sg() and sg():FindFirstChild("CraftFrame")
        local lists = cf and cf:FindFirstChild("Container") and cf.Container:FindFirstChild("ItemLists")
        return lists and lists:FindFirstChild(tostring(id))
    end

    function Packs.scan()
        local cf = sg() and sg():FindFirstChild("CraftFrame")
        local lists = cf and cf:FindFirstChild("Container") and cf.Container:FindFirstChild("ItemLists")
        if not lists then return end
        table.clear(Packs.list)
        table.clear(Packs.presenceToPack)
        table.clear(Packs.names)
        table.clear(Packs.shop)
        for _, pack in ipairs(lists:GetChildren()) do
            local id = tonumber(pack.Name)
            if id then
                local btn = pack:FindFirstChild("Craft_x1_Btn")
                local costLbl = btn and btn:FindFirstChild("Amount_txt")
                local entry = { id = id, cost = costLbl and parseStat(costLbl.Text) or nil, presences = {}, image = "" }
                local items = pack:FindFirstChild("Item_Frame")
                for _, item in ipairs(items and items:GetChildren() or {}) do
                    local tf = item:FindFirstChild("Text_Frame")
                    local nameL = tf and tf:FindFirstChild("Name_Txt")
                    local kindL = tf and tf:FindFirstChild("Size_Txt")
                    local rarL = item:FindFirstChild("Rarity_Txt")
                    local icon = item:FindFirstChild("icon_Img")
                    local img = icon and icon:IsA("ImageLabel") and icon.Image or ""
                    if nameL and kindL and kindL.Text == "Presence" then
                        local name = trim(nameL.Text)
                        table.insert(entry.presences, { name = name, chance = rarL and rarL.Text or "?", image = img })
                        Packs.presenceToPack[name] = entry
                        Packs.images[name] = img
                    elseif kindL and kindL.Text == "Wings" and img ~= "" then
                        entry.image = img -- each pack's wings are its icon
                        entry.wings = nameL and trim(nameL.Text) or nil
                    end
                end
                Packs.list[id] = entry
            end
        end
        for id = 1, 50 do
            local e = Packs.list[id]
            if e then
                for _, pr in ipairs(e.presences) do table.insert(Packs.names, pr.name) end
            end
        end
        -- shop-only presences bought with shards
        local shop = sg() and sg():FindFirstChild("ItemShop_Frame")
        local rows = shop and shop:FindFirstChild("Container_Frame")
        rows = rows and rows:FindFirstChild("ItemList_ScrollFrame")
        for _, row in ipairs(rows and rows:GetChildren() or {}) do
            if row:GetAttribute("Type") == "Aura" then
                local info = row:FindFirstChild("Info_Frame")
                local nameL = info and info:FindFirstChild("Name_Txt")
                local buy = row:FindFirstChild("Buttons_Frame") and row.Buttons_Frame:FindFirstChild("BuyShard_TxtBtn")
                local priceL = buy and buy:FindFirstChild("BuyShardPrice_Txt")
                if nameL and buy then
                    local name = trim(nameL.Text)
                    local price = priceL and parseStat(string.gsub(priceL.Text, "Buy", "")) or nil
                    local icon = row:FindFirstChild("ItemBox_Frame") and row.ItemBox_Frame:FindFirstChild("Icon_Img")
                    Packs.shop[name] = { name = name, price = price, button = buy, image = icon and icon.Image or "" }
                    if not Packs.images[name] or Packs.images[name] == "" then Packs.images[name] = icon and icon.Image or "" end
                    if not Packs.presenceToPack[name] then table.insert(Packs.names, name .. " (shop)") end
                end
            end
        end
    end

    -- Owned = the Collection menu shows its name (unowned ones are hidden behind a "?")
    function Packs.owns(name)
        local s = sg()
        local mf = s and s:FindFirstChild("MenuFrame")
        local cont = mf and mf:FindFirstChild("CollectionFrame")
        cont = cont and cont:FindFirstChild("Container_SF")
        cont = cont and cont:FindFirstChild("Aura_Frame")
        cont = cont and cont:FindFirstChild("Container")
        if cont then
            for _, e in ipairs(cont:GetChildren()) do
                local n = e:FindFirstChild("Name_Txt")
                if n and trim(n.Text) == name then
                    local owned = e:FindFirstChild("Owned_Txt")
                    local hide = e:FindFirstChild("Hide_Img")
                    return n.Visible or (owned and owned.Visible) or (hide and not hide.Visible) or false
                end
            end
        end
        return false
    end

    -- Open a pack: x1 uses the known remote; x3 / x9 press the game's own buttons
    function Packs.open(id, amount)
        if amount == 1 then
            fire("Craft_Request", { craftID = tostring(id), Type = "Set" })
            return true
        end
        local pf = Packs.packFrame(id)
        local btn = pf and pf:FindFirstChild("Craft_x" .. amount .. "_Btn")
        if btn and UI.clickButton and UI.clickButton(btn) then return true end
        for _ = 1, amount do -- fallback: same number of single opens
            fire("Craft_Request", { craftID = tostring(id), Type = "Set" })
            task.wait(0.15)
        end
        return true
    end

    pcall(Packs.scan)
end)() end

-- Icon picker: a grid of tiles that pops up above the dock
local Picker = {}
do (function()
    local frame = create("Frame", {
        Name = "Picker", AnchorPoint = Vector2.new(0.5, 1), Position = UDim2.new(0.5, 0, 0, -10),
        Size = UDim2.fromOffset(660, 330), BackgroundColor3 = THEME.card, Visible = false, ZIndex = 20, Parent = dock,
    }, { corner(14), stroke(THEME.accent, 0.4, 1) })
    local title = text(frame, {
        Position = UDim2.fromOffset(16, 10), Size = UDim2.new(1, -80, 0, 22), Font = Enum.Font.GothamBold,
        TextSize = 16, ZIndex = 21,
    })
    local close = create("TextButton", {
        AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -10, 0, 8), Size = UDim2.fromOffset(60, 26),
        BackgroundColor3 = THEME.off, Text = "Close", Font = Enum.Font.GothamBold, TextSize = 12,
        TextColor3 = THEME.text, ZIndex = 21, Parent = frame,
    }, { corner(8) })
    local grid = create("ScrollingFrame", {
        Position = UDim2.fromOffset(10, 42), Size = UDim2.new(1, -20, 1, -52), BackgroundTransparency = 1,
        BorderSizePixel = 0, ScrollBarThickness = 5, AutomaticCanvasSize = Enum.AutomaticSize.Y,
        CanvasSize = UDim2.new(), ZIndex = 21, Parent = frame,
    }, {
        create("UIGridLayout", { CellSize = UDim2.fromOffset(98, 120), CellPadding = UDim2.fromOffset(8, 8),
            SortOrder = Enum.SortOrder.LayoutOrder }),
    })
    close.MouseButton1Click:Connect(function() frame.Visible = false end)

    -- entries: { label, image, sub, tag, tagColor, value }
    function Picker.open(titleText, entries, onPick)
        for _, c in ipairs(grid:GetChildren()) do
            if c:IsA("GuiObject") then c:Destroy() end
        end
        title.Text = titleText
        for i, e in ipairs(entries) do
            local tile = create("TextButton", {
                BackgroundColor3 = THEME.item, Text = "", AutoButtonColor = true, LayoutOrder = i, ZIndex = 22, Parent = grid,
            }, { corner(10) })
            create("ImageLabel", {
                AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(0.5, 0, 0, 6), Size = UDim2.fromOffset(68, 68),
                BackgroundTransparency = 1, Image = e.image or "", ScaleType = Enum.ScaleType.Fit, ZIndex = 23, Parent = tile,
            })
            if not e.image or e.image == "" then
                text(tile, { Position = UDim2.fromOffset(0, 18), Size = UDim2.new(1, 0, 0, 40), Text = e.icon or "-",
                    TextXAlignment = Enum.TextXAlignment.Center, Font = Enum.Font.GothamBold, TextSize = 28,
                    TextColor3 = THEME.accent, ZIndex = 23 })
            end
            text(tile, { Position = UDim2.fromOffset(4, 76), Size = UDim2.new(1, -8, 0, 16), Text = e.label,
                TextXAlignment = Enum.TextXAlignment.Center, Font = Enum.Font.GothamBold, TextSize = 11, ZIndex = 23 })
            text(tile, { Position = UDim2.fromOffset(4, 92), Size = UDim2.new(1, -8, 0, 13), Text = e.sub or "",
                TextXAlignment = Enum.TextXAlignment.Center, TextSize = 10, TextColor3 = THEME.sub, ZIndex = 23 })
            if e.tag then
                text(tile, { Position = UDim2.fromOffset(4, 105), Size = UDim2.new(1, -8, 0, 12), Text = e.tag,
                    TextXAlignment = Enum.TextXAlignment.Center, TextSize = 9, Font = Enum.Font.GothamBold,
                    TextColor3 = e.tagColor or THEME.good, ZIndex = 23 })
            end
            tile.MouseButton1Click:Connect(function()
                frame.Visible = false
                onPick(e.value)
            end)
        end
        frame.Visible = true
    end
    function Picker.close() frame.Visible = false end
end)() end

local secShards = Section("Shards")
local shardStatusLbl, presenceInfoLbl, packInfoLbl
do (function()
    -- card 1: open a chosen pack
    local c1 = Card(secShards, "Open Packs")
    Toggle(c1, { title = "Auto open", flag = "autoOpen", callback = function(v) S.autoOpen = v end })
    local packBtn
    local function packLabel()
        local e = Packs.list[S.openPack]
        return string.format("Pack %d", S.openPack), e and (formatNum(e.cost) .. " shards" .. (e.wings and ("  |  " .. e.wings) or "")) or ""
    end
    local function setPack(id)
        S.openPack = tonumber(id) or 1
        local t, sub = packLabel()
        packBtn:SetText("Pack: " .. t)
        packBtn:SetSub(sub)
        local e = Packs.list[S.openPack]
        if e and e.image ~= "" then packBtn:SetImage(e.image) end
    end
    packBtn = Button(c1, { title = "Pack: Pack 1", sub = "", thumb = false, callback = function()
        pcall(Packs.scan)
        local entries = {}
        for id = 1, 50 do
            local e = Packs.list[id]
            if e then
                table.insert(entries, {
                    label = "Pack " .. id, image = e.image, icon = tostring(id), value = id,
                    sub = formatNum(e.cost) .. " each",
                    tag = id == S.openPack and "SELECTED" or nil,
                })
            end
        end
        Picker.open("Choose a pack", entries, setPack)
    end })
    Flags.openPack = { Get = function() return S.openPack end, Set = function(_, v) setPack(v) end }
    Cycle(c1, { title = "Amount", values = { "x1", "x3", "x9" }, default = "x1", flag = "openAmount",
        callback = function(v) S.openAmount = tonumber(string.match(v, "%d+")) or 1 end })
    Input(c1, { title = "Keep at least", flag = "keepShards", callback = function(v) S.keepShards = v end })

    -- card 2: hunt a presence (packs or shop)
    local c2 = Card(secShards, "Presence Hunt")
    local presBtn
    local function setPresence(name)
        S.presenceGoal = (name and name ~= "") and name or "Off"
        if S.presenceGoal == "Off" then
            presBtn:SetText("Target: none")
            presBtn:SetSub("Click to choose a presence")
            presBtn:SetImage("")
        else
            presBtn:SetText("Target: " .. S.presenceGoal)
            local pack, shop = Packs.presenceToPack[S.presenceGoal], Packs.shop[S.presenceGoal]
            presBtn:SetSub(pack and ("Pack " .. pack.id) or (shop and ("Shop  |  " .. formatNum(shop.price))) or "")
            presBtn:SetImage(Packs.images[S.presenceGoal] or "")
        end
    end
    presBtn = Button(c2, { title = "Target: none", sub = "Click to choose a presence", thumb = false, callback = function()
        pcall(Packs.scan)
        local entries = { { label = "None", icon = "X", value = "", sub = "stop hunting" } }
        local seen = {}
        for id = 1, 50 do
            local e = Packs.list[id]
            for _, pr in ipairs(e and e.presences or {}) do
                if not seen[pr.name] then
                    seen[pr.name] = true
                    local owned = Packs.owns(pr.name)
                    table.insert(entries, { label = pr.name, image = pr.image, value = pr.name,
                        sub = "Pack " .. id .. "  " .. pr.chance,
                        tag = owned and "OWNED" or nil })
                end
            end
        end
        -- shop presences: cheapest first
        local shopList = {}
        for _, sh in pairs(Packs.shop) do table.insert(shopList, sh) end
        table.sort(shopList, function(a, b) return (a.price or math.huge) < (b.price or math.huge) end)
        for _, sh in ipairs(shopList) do
            local name = sh.name
            if not seen[name] then
                seen[name] = true
                table.insert(entries, { label = name, image = sh.image, value = name,
                    sub = "Shop " .. formatNum(sh.price),
                    tag = Packs.owns(name) and "OWNED" or nil })
            end
        end
        Picker.open("Choose a presence to hunt", entries, setPresence)
    end })
    Flags.presenceGoal = { Get = function() return S.presenceGoal end, Set = function(_, v) setPresence(v ~= "Off" and v or nil) end }
    Toggle(c2, { title = "Hunt it", flag = "hunt", callback = function(v) S.hunt = v end })
    presenceInfoLbl = Label(c2, { text = "", color = THEME.sub, size = 11, wrap = true })
    Label(c2, { text = "Opens its pack (Amount from Open Packs) or buys it\nfrom the shop when affordable, until owned.",
        color = THEME.sub, size = 10, wrap = true })

    -- card 3: shard goal + status
    local c3 = Card(secShards, "Shard Goal")
    shardStatusLbl = Label(c3, { text = "Shards: ?", size = 12 })
    Input(c3, { title = "Stop NPC farm at", flag = "shardGoal", callback = function(v) S.shardGoal = v ~= "" and v or "Off" end })
    packInfoLbl = Label(c3, { text = "", color = THEME.sub, size = 11 })
    Label(c3, { text = "Type amounts like 500K, 2.5M or 1200.\nLeave empty for off.", color = THEME.sub, size = 10, wrap = true })

    task.defer(function()
        setPack(S.openPack or 1)
        setPresence(S.presenceGoal ~= "Off" and S.presenceGoal or nil)
    end)
end)() end

-- ===== Servers =====
local secServers = Section("Servers")
do (function()
    local placeId = game.PlaceId
    local currentJobId = game.JobId
    local reqFn = request or http_request or (syn and syn.request) or (http and http.request)
    local sortMode, excludeFull = "Most Players", false
    local serversList, loadedPool, isFetching, ready = {}, nil, false, false
    local MAX_ROWS = 40

    local function fetchJson(url)
        if reqFn then
            local ok, res = pcall(reqFn, { Url = url, Method = "GET", Headers = { ["Accept"] = "application/json" } })
            if not ok or type(res) ~= "table" then return nil, tostring(res), 0 end
            if res.StatusCode ~= 200 then return nil, "HTTP " .. tostring(res.StatusCode), res.StatusCode end
            local pOk, data = pcall(function() return HttpService:JSONDecode(res.Body or "") end)
            if not pOk or type(data) ~= "table" then return nil, "JSON decode error", res.StatusCode end
            return data, nil, 200
        end
        local ok, raw = pcall(function() return game:HttpGet(url) end)
        if not ok then return nil, tostring(raw), 0 end
        local pOk, data = pcall(function() return HttpService:JSONDecode(raw) end)
        if not pOk or type(data) ~= "table" then return nil, "JSON decode error", 0 end
        return data, nil, 200
    end

    local c1 = Card(secServers, "Server Browser")
    local status

    -- join a random other public server that has room
    -- maxPlayers: only servers with at most that many players, quietest first
    function Live.serverHop(maxPlayers)
        local data = fetchJson(string.format(
            "https://games.roblox.com/v1/games/%d/servers/Public?sortOrder=%s&excludeFullGames=true&limit=100",
            placeId, maxPlayers and "Asc" or "Desc"))
        local options = {}
        for _, srv in ipairs(data and data.data or {}) do
            local n = srv.playing or 0
            if srv.id ~= currentJobId and n < (srv.maxPlayers or 0) and (not maxPlayers or n <= maxPlayers) then
                table.insert(options, srv)
            end
        end
        if #options == 0 then
            UI.notify(maxPlayers and "No quiet server found" or "No other server to hop to")
            return false
        end
        if maxPlayers then
            table.sort(options, function(a, b) return (a.playing or 0) < (b.playing or 0) end)
            while #options > 5 do table.remove(options) end -- one of the 5 quietest
        end
        local pick = options[Random.new():NextInteger(1, #options)]
        pcall(function() TeleportService:TeleportToPlaceInstance(placeId, pick.id, player) end)
        return true
    end

    local function join(srv)
        TeleportService:TeleportToPlaceInstance(placeId, srv.id, player)
    end

    local function renderList()
        local filtered = {}
        for _, srv in ipairs(serversList) do
            if not excludeFull or (srv.playing or 0) < (srv.maxPlayers or 0) then
                table.insert(filtered, srv)
            end
        end
        table.sort(filtered, function(a, b)
            local pa, pb = a.playing or 0, b.playing or 0
            local ga, gb = a.ping or 9999, b.ping or 9999
            if sortMode == "Least Players" then
                if pa ~= pb then return pa < pb end
                return ga < gb
            elseif sortMode == "Lowest Ping" then
                if ga ~= gb then return ga < gb end
                return pa > pb
            end
            if pa ~= pb then return pa > pb end
            return ga < gb
        end)
        UI.clearDynamic(secServers)
        local total = math.min(#filtered, MAX_ROWS)
        local card
        for i = 1, total do
            if (i - 1) % 4 == 0 then
                card = Card(secServers, string.format("Servers %d-%d of %d", i, math.min(i + 3, total), total), true)
            end
            ServerRow(card, filtered[i], filtered[i].id == currentJobId, join)
        end
        UI.rebuild()
        status:Set(string.format("Showing %d of %d servers", total, #filtered))
    end

    local function loadServers()
        if isFetching then return end
        isFetching = true
        status:Set("Fetching public servers...")
        local merged, seen = {}, {}
        local lastErr, lastStatus
        local function addPage(order)
            local url = string.format(
                "https://games.roblox.com/v1/games/%d/servers/Public?sortOrder=%s&excludeFullGames=%s&limit=100",
                placeId, order, tostring(excludeFull))
            local data, err, code = fetchJson(url)
            if data and type(data.data) == "table" then
                for _, srv in ipairs(data.data) do
                    if srv.id and not seen[srv.id] then
                        seen[srv.id] = true
                        table.insert(merged, srv)
                    end
                end
                return true
            end
            lastErr, lastStatus = err, code
            return false
        end
        local ok
        if sortMode == "Lowest Ping" then
            local a = addPage("Desc")
            task.wait(0.25)
            local b = addPage("Asc")
            ok = a or b
        else
            ok = addPage(sortMode == "Least Players" and "Asc" or "Desc")
        end
        isFetching = false
        if not ok then
            status:Set(lastStatus == 429 and "Rate limited - wait, then Refresh" or ("Failed: " .. tostring(lastErr)))
            return
        end
        loadedPool = sortMode
        serversList = merged
        renderList()
    end

    Cycle(c1, { title = "Sort", values = { "Most Players", "Least Players", "Lowest Ping" }, default = "Most Players",
        callback = function(v)
            sortMode = v
            if not ready then return end
            if loadedPool ~= sortMode or #serversList == 0 then task.spawn(loadServers) else renderList() end
        end })
    Toggle(c1, { title = "Exclude Full", callback = function(v)
        excludeFull = v
        if ready then task.spawn(loadServers) end
    end })
    Button(c1, { title = "Refresh", sub = "Fetch the server list again", callback = function() task.spawn(loadServers) end })
    status = Label(c1, { text = "Loading servers...", color = THEME.sub, size = 12 })
    ready = true
    task.spawn(loadServers)
end)() end

-- ===== Settings =====
-- ===== Quiet servers + anti-lag =====
do (function()
    -- players in this server who are on a strength leaderboard (not the reputation boards)
    function Live.strongPlayers()
        local boards = workspace:FindFirstChild("Leaderboards") or workspace:FindFirstChild("Leaderboards", true)
        local out = {}
        if not boards then return out end
        local texts = {}
        for _, d in ipairs(boards:GetDescendants()) do
            if d:IsA("TextLabel") and d.Text ~= "" then
                local a, board = d.Parent, nil
                while a and a ~= boards do
                    if string.find(a.Name, "LeaderBoard") then board = a.Name break end
                    a = a.Parent
                end
                if not (board and string.find(string.upper(board), "REP")) then
                    table.insert(texts, string.lower(d.Text))
                end
            end
        end
        for _, plr in ipairs(Players:GetPlayers()) do
            if plr ~= player then
                local n = string.lower(plr.Name)
                for _, t in ipairs(texts) do
                    if string.find(t, n, 1, true) then table.insert(out, plr) break end
                end
            end
        end
        return out
    end

    local cQ = Card(secServers, "Quiet Servers")
    Toggle(cQ, { title = "Only farm in quiet servers", default = false, flag = "quietOnly",
        callback = function(v) S.quietOnly = v end })
    Slider(cQ, { title = "Hop if more players than", min = 2, max = 20, default = 8, flag = "quietMax",
        callback = function(v) S.quietMax = v end })
    Slider(cQ, { title = "Hop if strong players >=", min = 1, max = 6, default = 2, flag = "quietStrong",
        callback = function(v) S.quietStrong = v end })
    local qLbl = Label(cQ, { text = "", color = THEME.sub, size = 10, wrap = true, height = 30 })
    task.spawn(function()
        local started = os.clock()
        local lastHop = -math.huge
        while not S.Unloaded do
            local count = #Players:GetPlayers()
            local strong = Live.strongPlayers()
            qLbl:Set(string.format("Here: %d players, %d on strength boards.\nOnly while an autofarm is on.", count, #strong))
            local farming = S.farmOn or S.npcArea ~= nil
            -- give the server 20s after joining (people leave, boards fill in) before judging it
            if S.quietOnly and farming and os.clock() - started > 20 and os.clock() - lastHop > 60 then
                local why
                if count > (S.quietMax or 8) then
                    why = count .. " players"
                elseif #strong >= (S.quietStrong or 2) then
                    why = #strong .. " strong players"
                end
                if why and Live.serverHop then
                    lastHop = os.clock()
                    UI.notify("Server too busy (" .. why .. ") - hopping to a quiet one")
                    UI.log("[quiet] hopping: " .. why)
                    task.wait(2)
                    Live.serverHop(S.quietMax or 8)
                end
            end
            task.wait(5)
        end
    end)

    -- Anti-lag: hides textures, flattens materials and switches off effects, including on
    -- anything added later. Everything is remembered so turning an option off puts it back.
    local saved = setmetatable({}, { __mode = "k" })
    local function remember(inst, prop)
        saved[inst] = saved[inst] or {}
        if saved[inst][prop] == nil then saved[inst][prop] = inst[prop] end
    end
    local function apply(inst)
        pcall(function()
            if S.lagTextures and (inst:IsA("Decal") or inst:IsA("Texture")) then
                remember(inst, "Transparency"); inst.Transparency = 1
            elseif S.lagMaterials and inst:IsA("BasePart") and not inst:IsA("Terrain") then
                if inst.Material ~= Enum.Material.SmoothPlastic and inst.Material ~= Enum.Material.Neon
                    and inst.Material ~= Enum.Material.Glass and inst.Material ~= Enum.Material.ForceField then
                    remember(inst, "Material"); inst.Material = Enum.Material.SmoothPlastic
                end
                if inst:IsA("MeshPart") and S.lagTextures and inst.TextureID ~= "" then
                    remember(inst, "TextureID"); inst.TextureID = ""
                end
            elseif S.lagEffects and (inst:IsA("ParticleEmitter") or inst:IsA("Trail") or inst:IsA("Beam")
                or inst:IsA("Smoke") or inst:IsA("Fire") or inst:IsA("Sparkles")) then
                remember(inst, "Enabled"); inst.Enabled = false
            end
            if S.lagTextures and inst:IsA("SurfaceAppearance") then
                -- can't be hidden by a property: park it in nil and remember where it was
                saved[inst] = saved[inst] or { Parent = inst.Parent }
                inst.Parent = nil
            end
        end)
    end
    local function restoreAll()
        for inst, props in pairs(saved) do
            pcall(function()
                for prop, v in pairs(props) do inst[prop] = v end
            end)
        end
        table.clear(saved)
    end
    local function reapply()
        restoreAll()
        if not (S.lagTextures or S.lagMaterials or S.lagEffects) then return end
        task.spawn(function()
            for i, d in ipairs(workspace:GetDescendants()) do
                apply(d)
                if i % 3000 == 0 then task.wait() end
            end
        end)
    end
    track(workspace.DescendantAdded:Connect(function(d)
        if S.lagTextures or S.lagMaterials or S.lagEffects then apply(d) end
    end))
    local cL = Card(secServers, "Anti-Lag")
    Toggle(cL, { title = "Remove textures", default = false, flag = "lagTextures",
        callback = function(v) S.lagTextures = v; reapply() end })
    Toggle(cL, { title = "Plain materials", default = false, flag = "lagMaterials",
        callback = function(v) S.lagMaterials = v; reapply() end })
    Toggle(cL, { title = "No particles / effects", default = false, flag = "lagEffects",
        callback = function(v) S.lagEffects = v; reapply() end })
    Toggle(cL, { title = "No shadows", default = false, flag = "lagShadows",
        callback = function(v)
            S.lagShadows = v
            local L = game:GetService("Lighting")
            if v then
                if Live.shadowsWere == nil then Live.shadowsWere = L.GlobalShadows end
                L.GlobalShadows = false
            elseif Live.shadowsWere ~= nil then
                L.GlobalShadows = Live.shadowsWere
            end
        end })

    -- Eye Saver: a dark layer over the game (under this menu), and optionally switch the 3D
    -- view off while Roblox isn't the window you're using
    local UIS = game:GetService("UserInputService")
    local shade = create("Frame", {
        Name = "EyeSaver", Size = UDim2.fromScale(1, 1), BackgroundColor3 = Color3.new(0, 0, 0),
        BackgroundTransparency = 1, BorderSizePixel = 0, ZIndex = 0, Active = false, Parent = gui,
    })
    local focused, dim = true, 0
    local function paint()
        local a = dim / 100
        if S.tabBlack and not focused then a = 1 end
        TweenService:Create(shade, TweenInfo.new(0.35), { BackgroundTransparency = 1 - a }):Play()
        local render = not (S.tabPause and not focused)
        pcall(function() RunService:Set3dRenderingEnabled(render) end)
    end
    track(UIS.WindowFocusReleased:Connect(function() focused = false; paint() end))
    track(UIS.WindowFocused:Connect(function() focused = true; paint() end))
    gui.Destroying:Connect(function() pcall(function() RunService:Set3dRenderingEnabled(true) end) end)
    local cE = Card(secServers, "Eye Saver")
    Slider(cE, { title = "Dim the game", min = 0, max = 85, step = 5, default = 0, flag = "eyeDim",
        format = function(v) return v .. "%" end, callback = function(v) dim = v; paint() end })
    Toggle(cE, { title = "Black screen when tabbed out", default = false, flag = "tabBlack",
        callback = function(v) S.tabBlack = v; paint() end })
    Toggle(cE, { title = "Freeze game when tabbed out", default = false, flag = "tabPause",
        callback = function(v) S.tabPause = v; paint() end })
    Label(cE, { text = "Freeze: the picture stops updating (saves GPU)\nbut the farm keeps running. Menu stays bright.",
        color = THEME.sub, size = 10, wrap = true, height = 26 })

    -- Save Resources: lowest graphics (less texture memory), a low FPS cap while tabbed out
    -- (less CPU/GPU), and no lights. All undone when switched off.
    local cR = Card(secServers, "Save Resources")
    local UGS = UserSettings():GetService("UserGameSettings")
    local qualityWas
    Toggle(cR, { title = "Lowest graphics", default = false, flag = "lowGfx", callback = function(v)
        pcall(function()
            if v then
                qualityWas = qualityWas or UGS.SavedQualityLevel
                UGS.SavedQualityLevel = Enum.SavedQualitySetting.QualityLevel1
                settings().Rendering.QualityLevel = Enum.QualityLevel.Level01
            elseif qualityWas then
                UGS.SavedQualityLevel = qualityWas
                settings().Rendering.QualityLevel = Enum.QualityLevel.Automatic
                qualityWas = nil
            end
        end)
    end })
    local capFn = setfpscap or (syn and syn.set_fps_cap)
    local function setCap(n) if capFn then pcall(capFn, n) end end
    Toggle(cR, { title = "10 FPS when tabbed out", default = false, flag = "tabFps", callback = function(v)
        S.tabFps = v
        if not v then setCap(60) end
    end })
    track(UIS.WindowFocusReleased:Connect(function() if S.tabFps then setCap(10) end end))
    track(UIS.WindowFocused:Connect(function() if S.tabFps then setCap(60) end end))
    local lightsOff = {}
    Toggle(cR, { title = "Turn off map lights", default = false, flag = "noLights", callback = function(v)
        if v then
            for _, o in ipairs(workspace:GetDescendants()) do
                if o:IsA("Light") and o.Enabled then o.Enabled = false; lightsOff[o] = true end
            end
        else
            for o in pairs(lightsOff) do pcall(function() o.Enabled = true end) end
            table.clear(lightsOff)
        end
    end })
    Label(cR, { text = capFn and "Lowest graphics saves the most here. Lights\noff helps the GPU a little." or
        "Your executor can't cap FPS.", color = THEME.sub, size = 10, wrap = true, height = 26 })
end)() end

-- ===== Player Watch (replaces the separate autowarn script) =====
-- Threats: anyone on the game's leaderboards (the strongest players), anyone the game has
-- marked for revenge (they killed you), and anyone who killed you this session.
do (function()
    local SOUND_ID = "rbxassetid://8011814794"
    local boardNames, boardsAt = {}, -math.huge
    local function refreshBoards()
        if os.clock() - boardsAt < 30 then return end
        boardsAt = os.clock()
        table.clear(boardNames)
        local boards = workspace:FindFirstChild("Leaderboards") or workspace:FindFirstChild("Leaderboards", true)
        if not boards then return end
        for _, d in ipairs(boards:GetDescendants()) do
            if d:IsA("TextLabel") and d.Text ~= "" then boardNames[string.lower(d.Text)] = true end
        end
    end
    local function onBoards(plr)
        local n = string.lower(plr.Name)
        for t in pairs(boardNames) do
            if string.find(t, n, 1, true) then return true end
        end
        return false
    end
    local function threatReason(plr)
        if plr == player then return nil end
        if Live.marks and Live.marks[plr.UserId] then return "killed you (revenge)" end
        if Live.kills and Live.kills[plr.UserId] then return "killed you this session" end
        if S.watchBoards ~= false and onBoards(plr) then return "on the leaderboards" end
        return nil
    end
    local function alertSound()
        local snd = Instance.new("Sound")
        snd.SoundId, snd.Volume = SOUND_ID, 0.5
        snd.Parent = game:GetService("SoundService")
        snd:Play()
        game:GetService("Debris"):AddItem(snd, 5)
    end

    local c = Card(secPlayers, "Player Watch")
    Toggle(c, { title = "Watch for threats", default = true, flag = "watchOn", callback = function(v) S.watchOn = v end })
    Cycle(c, { title = "When one gets close", values = { "Alert", "Go invisible", "Server hop" }, default = "Alert",
        flag = "watchAction", callback = function(v) S.watchAction = v end })
    Slider(c, { title = "Close = within", min = 50, max = 600, step = 25, default = 250, flag = "watchDist",
        format = function(v) return v .. " studs" end, callback = function(v) S.watchDist = v end })
    local lbl = Label(c, { text = "Checking...", color = THEME.sub, size = 10, wrap = true, height = 30 })

    local warnedJoin, lastAct = {}, {}
    local function checkJoin(plr)
        task.wait(4) -- give the leaderboards / kill log a moment
        refreshBoards()
        local why = S.watchOn ~= false and threatReason(plr)
        if why and not warnedJoin[plr] then
            warnedJoin[plr] = true
            UI.notify(plr.DisplayName .. " joined - " .. why)
            UI.log("[watch] " .. plr.Name .. " joined (" .. why .. ")")
            alertSound()
        end
    end
    track(Players.PlayerAdded:Connect(function(plr) task.spawn(checkJoin, plr) end))
    track(Players.PlayerRemoving:Connect(function(plr) warnedJoin[plr], lastAct[plr] = nil, nil end))
    task.spawn(function()
        task.wait(8)
        refreshBoards()
        for _, plr in ipairs(Players:GetPlayers()) do
            local why = plr ~= player and threatReason(plr)
            if why then warnedJoin[plr] = true; UI.log("[watch] in server: " .. plr.Name .. " (" .. why .. ")") end
        end
        while not S.Unloaded do
            refreshBoards()
            local root = getRoot()
            local names = {}
            for _, plr in ipairs(Players:GetPlayers()) do
                local why = threatReason(plr)
                if why then
                    table.insert(names, plr.DisplayName)
                    local r = plr.Character and plr.Character:FindFirstChild("HumanoidRootPart")
                    local close = root and r and (r.Position - root.Position).Magnitude <= (S.watchDist or 250)
                    if S.watchOn ~= false and close and os.clock() - (lastAct[plr] or -999) > 20 then
                        lastAct[plr] = os.clock()
                        local act = S.watchAction or "Alert"
                        UI.notify(plr.DisplayName .. " is close (" .. why .. ")")
                        UI.log("[watch] " .. plr.Name .. " came close - " .. act)
                        alertSound()
                        if act == "Go invisible" and not Live.invisible then
                            fire("Skill_Invisible")
                        elseif act == "Server hop" and Live.serverHop then
                            task.spawn(Live.serverHop)
                        end
                    end
                end
            end
            lbl:Set(#names == 0 and "No threats in this server"
                or ("Threats here: " .. table.concat(names, ", ")))
            task.wait(0.5)
        end
    end)
end)() end

-- ===== Stats =====
-- Counted from the game's own tick messages, saved per account, so "all time" means
-- everything gained while this script was running, across sessions.
local secStats = Section("Stats")
do (function()
    local KEYS = { "FS", "BT", "PP", "MS", "JF" }
    local FILE = "SPTSGui/stats_" .. player.UserId .. ".json"
    local function blank() return { time = 0, ticks = 0, tokens = 0, gains = {}, timeIn = {}, deathsPlayer = 0, deathsTraining = 0,
        npcKills = 0, shards = 0 } end
    local session = blank()
    local saved = { total = blank(), hours = {} }
    pcall(function()
        if isfile and isfile(FILE) then
            local d = HttpService:JSONDecode(readfile(FILE))
            if type(d) == "table" and type(d.total) == "table" then
                saved = d
                saved.hours = type(d.hours) == "table" and d.hours or {}
                for k, v in pairs(blank()) do if saved.total[k] == nil then saved.total[k] = v end end
                -- carry "This Session" over rejoins and server hops: it only starts fresh
                -- after the game's been closed for 10+ minutes
                if type(d.session) == "table" and os.time() - (tonumber(d.savedAt) or 0) < 600 then
                    session = d.session
                    for k, v in pairs(blank()) do if session[k] == nil then session[k] = v end end
                end
            end
        end
    end)
    local function bucket()
        local h = tostring(math.floor(os.time() / 3600))
        local b = saved.hours[h]
        if not b then b = blank(); saved.hours[h] = b end
        for k, v in pairs(blank()) do if b[k] == nil then b[k] = v end end
        return b
    end
    local function add(field, key, amount)
        for _, t in ipairs({ session, saved.total, bucket() }) do
            if key then
                t[field] = t[field] or {}
                t[field][key] = (t[field][key] or 0) + amount
            else
                t[field] = (t[field] or 0) + amount
            end
        end
    end
    Live.statsTotal = function() return saved.total end
    Live.statsSession = function() return session end
    -- called a few seconds after each death, once it's known whether a player did it
    Live.onDeath = function(byPlayer) add(byPlayer and "deathsPlayer" or "deathsTraining", nil, 1) end
    Live.onGain = function(key, delta)
        add("ticks", nil, 1)
        add("gains", key, delta)
    end

    local function dur(sec)
        sec = math.floor(sec or 0)
        local units = { { "y", 31536000 }, { "mo", 2592000 }, { "w", 604800 }, { "d", 86400 }, { "h", 3600 }, { "m", 60 }, { "s", 1 } }
        local parts = {}
        for _, u in ipairs(units) do
            if sec >= u[2] then
                table.insert(parts, math.floor(sec / u[2]) .. u[1])
                sec = sec % u[2]
            end
            if #parts == 3 then break end
        end
        return #parts > 0 and table.concat(parts, " ") or "0s"
    end
    local last24
    Live.stats24 = function() return last24() end
    function last24()
        local out = blank()
        -- a rolling 24 hours: the current hour, the 23 before it, and the part of the hour
        -- 24h ago that's still inside the window (whole-hour buckets made it jump down an hour
        -- every time the clock passed :00)
        local now = math.floor(os.time() / 3600)
        local edge = 1 - (os.time() % 3600) / 3600
        for h, b in pairs(saved.hours) do
            local age = now - (tonumber(h) or 0)
            local w = age < 24 and 1 or (age == 24 and edge or 0)
            if w > 0 then
                out.time, out.ticks, out.tokens = out.time + (b.time or 0) * w, out.ticks + (b.ticks or 0) * w, out.tokens + (b.tokens or 0) * w
                out.deathsPlayer = out.deathsPlayer + (b.deathsPlayer or 0) * w
                out.deathsTraining = out.deathsTraining + (b.deathsTraining or 0) * w
                out.npcKills = out.npcKills + (b.npcKills or 0) * w
                out.shards = out.shards + (b.shards or 0) * w
                for k, v in pairs(b.gains or {}) do out.gains[k] = (out.gains[k] or 0) + v * w end
                for k, v in pairs(b.timeIn or {}) do out.timeIn[k] = (out.timeIn[k] or 0) + v * w end
            end
        end
        out.deathsPlayer, out.deathsTraining = math.floor(out.deathsPlayer + 0.5), math.floor(out.deathsTraining + 0.5)
        out.npcKills, out.shards = math.floor(out.npcKills + 0.5), math.floor(out.shards + 0.5)
        return out
    end

    -- same colours as the stats bar (that table lives inside the bar's own block)
    local STAT_COLOURS = {
        TP = Color3.fromRGB(255, 255, 255), FS = Color3.fromRGB(255, 35, 35), BT = Color3.fromRGB(255, 92, 60),
        PP = Color3.fromRGB(70, 150, 255), MS = Color3.fromRGB(70, 220, 110), JF = Color3.fromRGB(255, 215, 40),
    }
    -- Card layout, matching the stats bar: three small tiles on top (time / ticks / tokens),
    -- then a chip per stat in that stat's colour. Stats with nothing gained are dimmed.
    local function panel(card, tileNames)
        local f = itemBase(card, 143)
        f.BackgroundTransparency = 1
        local g = { tiles = {}, chips = {} }
        local tw3 = 1 / #tileNames
        for i, name in ipairs(tileNames) do
            local tile = create("Frame", {
                Position = UDim2.new(tw3 * (i - 1), i > 1 and 3 or 0, 0, 0), Size = UDim2.new(tw3, -4, 0, 42),
                BackgroundColor3 = THEME.item, BackgroundTransparency = 0.1, Parent = f,
            }, { corner(8) })
            text(tile, { Position = UDim2.fromOffset(8, 4), Size = UDim2.new(1, -12, 0, 12), TextSize = 10,
                TextColor3 = THEME.sub, Text = name })
            g.tiles[name] = text(tile, { Position = UDim2.fromOffset(8, 18), Size = UDim2.new(1, -12, 0, 20),
                TextSize = 14, Font = Enum.Font.GothamBold, Text = "-", TextTruncate = Enum.TextTruncate.AtEnd })
        end
        local chipArea = create("Frame", {
            Position = UDim2.fromOffset(0, 48), Size = UDim2.new(1, 0, 1, -64), BackgroundTransparency = 1, Parent = f,
        }, { create("UIGridLayout", { CellSize = UDim2.new(0.5, -3, 0, 22), CellPadding = UDim2.fromOffset(6, 4),
            SortOrder = Enum.SortOrder.LayoutOrder }) })
        for i, k in ipairs(KEYS) do
            local col = STAT_COLOURS[k]
            local chip = create("Frame", { LayoutOrder = i, BackgroundColor3 = THEME.bg, BackgroundTransparency = 0.2,
                Parent = chipArea }, { corner(13) })
            local st = stroke(col, 0.35, 1)
            st.Parent = chip
            local lbl = text(chip, { Size = UDim2.fromScale(1, 1), TextXAlignment = Enum.TextXAlignment.Center,
                Font = Enum.Font.GothamBold, TextSize = 12, TextColor3 = col, Text = k })
            g.chips[k] = { label = lbl, stroke = st }
        end
        g.deaths = text(f, { AnchorPoint = Vector2.new(0, 1), Position = UDim2.new(0, 4, 1, 0),
            Size = UDim2.new(1, -8, 0, 14), TextSize = 10, TextColor3 = THEME.sub, Text = "" })
        return g
    end
    local function setChip(g, k, value)
        local c = g.chips[k]
        c.label.Text = k .. "  " .. (value or "-")
        local dim = value == nil
        c.label.TextTransparency = dim and 0.6 or 0
        c.stroke.Transparency = dim and 0.8 or 0.35
    end
    local SUM_TILES = { "Time", "Ticks", "Tokens" }
    local cS = Card(secStats, "This Session")
    local gS = panel(cS, SUM_TILES)
    local c24 = Card(secStats, "Past 24 Hours")
    local g24 = panel(c24, SUM_TILES)
    local cT = Card(secStats, "All Time")
    local gT = panel(cT, SUM_TILES)
    local function fill(g, t)
        g.tiles.Time.Text = dur(t.time)
        g.tiles.Ticks.Text = formatNum(t.ticks)
        g.tiles.Tokens.Text = "+" .. formatNum(t.tokens)
        for _, k in ipairs(KEYS) do
            local v = t.gains[k] or 0
            setChip(g, k, v > 0 and ("+" .. formatNum(v)) or nil)
        end
        local dp, dt2 = t.deathsPlayer or 0, t.deathsTraining or 0
        g.deaths.Text = string.format("Deaths  %d by players  ·  %d training", dp, dt2)
        g.deaths.TextTransparency = (dp + dt2) == 0 and 0.6 or 0
    end

    local cAll = Card(secStats, "All Accounts")
    local gAll = panel(cAll, SUM_TILES)

    -- NPCs killed and shards gained. Kills: an NPC dying near you while the NPC farm is on.
    Live.onShards = function(n) add("shards", nil, n) end
    local function watchNpc(m)
        if not m:IsA("Model") then return end
        local hum = m:FindFirstChildOfClass("Humanoid") or m:WaitForChild("Humanoid", 5)
        if not hum then return end
        hum.Died:Connect(function()
            local r, mr = getRoot(), m:FindFirstChild("HumanoidRootPart")
            if S.npcArea and r and mr and (r.Position - mr.Position).Magnitude < 350 then add("npcKills", nil, 1) end
        end)
    end
    local monsters = workspace:FindFirstChild("Monsters")
    if monsters then
        for _, m in ipairs(monsters:GetChildren()) do task.spawn(watchNpc, m) end
        track(monsters.ChildAdded:Connect(watchNpc))
    end
    local cN = Card(secStats, "NPCs & Shards")
    local nTiles = {}
    do
        local f = itemBase(cN, 143)
        f.BackgroundTransparency = 1
        for i, name in ipairs({ "NPCs killed", "Shards gained" }) do
            local tile = create("Frame", {
                Position = UDim2.new(0.5 * (i - 1), i > 1 and 3 or 0, 0, 0), Size = UDim2.new(0.5, -4, 0, 70),
                BackgroundColor3 = THEME.item, BackgroundTransparency = 0.1, Parent = f,
            }, { corner(8) })
            text(tile, { Position = UDim2.fromOffset(10, 6), Size = UDim2.new(1, -16, 0, 12), TextSize = 10,
                TextColor3 = THEME.sub, Text = name .. "  ·  all accounts" })
            local big = text(tile, { Position = UDim2.fromOffset(10, 22), Size = UDim2.new(1, -16, 0, 24),
                TextSize = 20, Font = Enum.Font.GothamBold, Text = "-", TextTruncate = Enum.TextTruncate.AtEnd })
            local you = text(tile, { Position = UDim2.fromOffset(10, 48), Size = UDim2.new(1, -16, 0, 14),
                TextSize = 11, TextColor3 = THEME.accent, Text = "" })
            nTiles[i] = { big = big, you = you }
        end
        nTiles.lines = text(f, { Position = UDim2.fromOffset(4, 78), Size = UDim2.new(1, -8, 0, 44), TextSize = 11,
            TextColor3 = THEME.sub, TextWrapped = true, TextYAlignment = Enum.TextYAlignment.Top, Text = "" })
    end
    local function fillNpc(all, mine, who, sess, day)
        mine = mine or saved.total
        nTiles[1].big.Text = formatNum(all.npcKills or 0)
        nTiles[1].you.Text = "(" .. (who or "you") .. " " .. formatNum(mine.npcKills or 0) .. ")"
        nTiles[2].big.Text = formatNum(all.shards or 0)
        nTiles[2].you.Text = "(" .. (who or "you") .. " " .. formatNum(mine.shards or 0) .. ")"
        local d = day or last24()
        sess = sess or session
        nTiles.lines.Text = string.format("This session  %s NPCs  ·  %s shards\nPast 24 hours  %s NPCs  ·  %s shards",
            formatNum(sess.npcKills or 0), formatNum(sess.shards or 0), formatNum(d.npcKills or 0), formatNum(d.shards or 0))
    end
    -- every account's saved totals (stats_<UserId>.json), re-read every 30s; this account live
    local others, othersAt = blank(), -math.huge
    local function allAccounts()
        if os.clock() - othersAt > 30 then
            othersAt = os.clock()
            others = blank()
            -- accounts on this PC from their files (up to date), everyone else (your friend's
            -- accounts) from the shared GitHub board
            local seen = {}
            local function addTotals(t)
                for _, f in ipairs({ "time", "ticks", "tokens", "deathsPlayer", "deathsTraining", "npcKills", "shards" }) do
                    others[f] = (others[f] or 0) + (tonumber(t[f]) or 0)
                end
                for k, v in pairs(type(t.gains) == "table" and t.gains or {}) do
                    others.gains[k] = (others.gains[k] or 0) + (tonumber(v) or 0)
                end
            end
            pcall(function()
                for _, path in ipairs(listfiles("SPTSGui")) do
                    local id = string.match(path, "stats_(%d+)%.json$")
                    if id and tonumber(id) ~= player.UserId then
                        local ok, d = pcall(function() return HttpService:JSONDecode(readfile(path)) end)
                        local t = ok and type(d) == "table" and d.total
                        if type(t) == "table" then
                            seen[tonumber(id)] = true
                            addTotals(t)
                        end
                    end
                end
            end)
            for id, p in pairs(Live.board and Live.board.players or {}) do
                id = tonumber(id)
                if id and id ~= player.UserId and not seen[id] and type(p) == "table" then addTotals(p) end
            end
        end
        local out = blank()
        local mine = saved.total
        for _, f in ipairs({ "time", "ticks", "tokens", "deathsPlayer", "deathsTraining", "npcKills", "shards" }) do
            out[f] = (others[f] or 0) + (mine[f] or 0)
        end
        for _, k in ipairs(KEYS) do out.gains[k] = (others.gains[k] or 0) + (mine.gains[k] or 0) end
        return out
    end
    local lastToken
    local savedAt = os.clock()
    -- fills the Stats cards: yours, or the player picked from the icons by your avatar
    -- (their numbers come from the shared board, as of their last sync)
    Live.refreshStats = function()
        local v = Live.viewing
        local them = v and v.id and Live.board and Live.board.players and Live.board.players[tostring(v.id)]
        if them then
            local function full(x)
                local t = blank()
                for k, val in pairs(type(x) == "table" and x or {}) do t[k] = val end
                return t
            end
            fill(gS, full(them.session))
            fill(g24, full(them.day))
            fill(gT, full(them))
            fill(gAll, allAccounts())
            fillNpc(allAccounts(), them, "them", full(them.session), full(them.day))
            return
        end
        fillNpc(allAccounts())
        fill(gS, session)
        fill(g24, last24())
        fill(gT, saved.total)
        fill(gAll, allAccounts())
    end
    task.spawn(function()
        local tickAt = os.clock()
        while not S.Unloaded do
            task.wait(1)
            -- count the real time that passed (each wait runs a little over 1s, and a busy
            -- or tabbed-out game more, so counting 1 per loop lost about an hour a day)
            local now = os.clock()
            local dt = math.clamp(now - tickAt, 0, 5)
            tickAt = now
            add("time", nil, dt)
            local k = S.farmOn and Live.trainKey
            if k == "FSBT" then
                add("timeIn", "FS", dt); add("timeIn", "BT", dt)
            elseif k then
                add("timeIn", k, dt)
            end
            -- passive MS / JF training counts too
            if S.jp then add("timeIn", "JF", dt) end
            if S.ws then add("timeIn", "MS", dt) end
            local d = plrData()
            local tk = d and tonumber(d.Token)
            if tk then
                if lastToken and tk > lastToken then add("tokens", nil, tk - lastToken) end
                lastToken = tk
            end
            Live.refreshStats()
            if os.clock() - savedAt > 10 or Live.saveStatsNow then
                Live.saveStatsNow = nil
                savedAt = os.clock()
                local nowH = math.floor(os.time() / 3600)
                for h in pairs(saved.hours) do
                    if nowH - (tonumber(h) or 0) > 48 then saved.hours[h] = nil end
                end
                pcall(function()
                    if makefolder and isfolder and not isfolder("SPTSGui") then makefolder("SPTSGui") end
                    saved.session, saved.savedAt = session, os.time()
                    writefile(FILE, HttpService:JSONEncode(saved))
                end)
            end
        end
    end)
end)() end

-- ===== Shared stats (you + your friend) =====
-- Each account uploads its all-time totals to stats/board.txt in the GitHub repo every 15 min
-- and reads everyone else's. The file is scrambled with your GitHub token, so on GitHub it's
-- unreadable: no names, no user ids. In game only avatar icons are shown, never names.
-- Setup (once per PC): put a GitHub token that can write to the repo in
-- workspace/SPTSGui/github_token.txt (both of you use the same token).
do (function()
    local API = "https://api.github.com/repos/scriptman47/hub/contents/stats/board.txt"
    local TOKEN_FILE = "SPTSGui/github_token.txt"
    local req = request or http_request or (syn and syn.request) or (http and http.request)
    local function token()
        local ok, t = pcall(function() return isfile(TOKEN_FILE) and readfile(TOKEN_FILE) end)
        t = ok and type(t) == "string" and string.gsub(t, "%s", "") or ""
        return #t > 10 and t or nil
    end
    local B = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
    local function enc64(data)
        return ((string.gsub(data, ".", function(x)
            local r, b = "", string.byte(x)
            for i = 8, 1, -1 do r = r .. (b % 2 ^ i - b % 2 ^ (i - 1) > 0 and "1" or "0") end
            return r
        end) .. "0000"):gsub("%d%d%d?%d?%d?%d?", function(x)
            if #x < 6 then return "" end
            local c = 0
            for i = 1, 6 do c = c + (string.sub(x, i, i) == "1" and 2 ^ (6 - i) or 0) end
            return string.sub(B, c + 1, c + 1)
        end) .. ({ "", "==", "=" })[#data % 3 + 1])
    end
    local function dec64(data)
        data = string.gsub(data, "[^" .. B .. "=]", "")
        return (string.gsub(string.gsub(data, ".", function(x)
            if x == "=" then return "" end
            local r, f = "", (string.find(B, x, 1, true) - 1)
            for i = 6, 1, -1 do r = r .. (f % 2 ^ i - f % 2 ^ (i - 1) > 0 and "1" or "0") end
            return r
        end), "%d%d%d?%d?%d?%d?%d?%d?", function(x)
            if #x ~= 8 then return "" end
            local c = 0
            for i = 1, 8 do c = c + (string.sub(x, i, i) == "1" and 2 ^ (8 - i) or 0) end
            return string.char(c)
        end))
    end
    -- scramble / unscramble with a keystream made from the token (same function both ways)
    local function crypt(str, key)
        local h = 2166136261
        for i = 1, #key do h = (bit32.bxor(h, string.byte(key, i)) * 16777619) % 4294967296 end
        local out = table.create(#str)
        for i = 1, #str do
            h = (h * 1103515245 + 12345) % 2147483648
            out[i] = string.char(bit32.bxor(string.byte(str, i), bit32.band(bit32.rshift(h, 16), 255)))
        end
        return table.concat(out)
    end
    local function call(method, tok, body)
        local ok, r = pcall(req, {
            -- a fresh read every time (GitHub may hand back a cached copy otherwise)
            Url = method == "GET" and (API .. "?t=" .. os.time() .. math.random(1000, 9999)) or API, Method = method, Body = body and HttpService:JSONEncode(body) or nil,
            Headers = { Authorization = "Bearer " .. tok, Accept = "application/vnd.github+json",
                ["User-Agent"] = "spts-gui", ["Content-Type"] = "application/json" },
        })
        return ok and type(r) == "table" and r or nil
    end
    local function fetch(tok)
        local r = call("GET", tok)
        if not r then return nil, nil, "no response" end
        if r.StatusCode == 404 then return { players = {} }, nil end
        if r.StatusCode ~= 200 then return nil, nil, "HTTP " .. tostring(r.StatusCode) end
        local ok, j = pcall(function() return HttpService:JSONDecode(r.Body) end)
        if not ok then return nil, nil, "bad reply" end
        local okD, board = pcall(function()
            return HttpService:JSONDecode(crypt(dec64(dec64(j.content or "")), tok))
        end)
        -- never start a fresh board over one we can't read (it was saved with a different
        -- token): that would wipe everyone else's entries
        if not okD or type(board) ~= "table" then
            return nil, nil, "can't read the shared board - every PC needs the same github_token.txt"
        end
        board.players = type(board.players) == "table" and board.players or {}
        return board, j.sha
    end

    -- Hidden: click your own avatar in the stats bar to see everyone's icons; click one to
    -- show their stats in the bar (no names anywhere). Click your own icon to go back.
    -- slides out to the right of your avatar, over the stats bar
    local popup = create("Frame", {
        AnchorPoint = Vector2.new(0, 0.5), Position = UDim2.new(0, 34, 0.5, 0), Size = UDim2.fromOffset(0, 30),
        BackgroundColor3 = THEME.bg, BackgroundTransparency = 0.05, ClipsDescendants = true,
        Visible = false, ZIndex = 20, Parent = Live.infoBar,
    }, {
        corner(15), stroke(THEME.accent, 0.5, 1),
        create("UIPadding", { PaddingLeft = UDim.new(0, 4), PaddingRight = UDim.new(0, 4) }),
        create("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 6),
            VerticalAlignment = Enum.VerticalAlignment.Center, SortOrder = Enum.SortOrder.LayoutOrder }),
    })
    local popupOpen = false
    local function setViewing(entry)
        Live.viewing = entry
        if Live.refreshStats then task.defer(Live.refreshStats) end
        if entry then
            Live.infoAvatar.Image = "rbxthumb://type=AvatarHeadShot&id=" .. tostring(entry.id) .. "&w=48&h=48"
            local mins = entry.at and math.floor((os.time() - entry.at) / 60) or nil
            Live.infoName.Text = '<font color="#969BA8">viewing  ·  ' .. (mins and (mins .. "m ago") or "?") .. "</font>"
        else
            Live.infoAvatar.Image = Live.myHeadshot or ""
            Live.infoName.Text = string.format('%s <font color="#969BA8">@%s</font>', player.DisplayName, player.Name)
        end
    end
    local function fillPopup()
        for _, ch in ipairs(popup:GetChildren()) do
            if ch:IsA("ImageButton") then ch:Destroy() end
        end
        local entries = { { id = player.UserId, me = true } }
        for id, p in pairs(Live.board and Live.board.players or {}) do
            if tonumber(id) ~= player.UserId and type(p) == "table" then
                table.insert(entries, { id = tonumber(id), now = p.now, at = p.at, data = p })
            end
        end
        for i, e in ipairs(entries) do
            local b = create("ImageButton", {
                Size = UDim2.fromOffset(0, 0), LayoutOrder = i, BackgroundColor3 = THEME.item, ZIndex = 21,
                ImageTransparency = 1,
                Image = "rbxthumb://type=AvatarHeadShot&id=" .. tostring(e.id) .. "&w=48&h=48", Parent = popup,
            }, { corner(12), stroke(e.me and THEME.accent or THEME.text, e.me and 0.2 or 0.7, 1) })
            -- each icon pops in a moment after the one before it
            task.delay(0.05 * i, function()
                if b.Parent then tw(b, 0.25, { Size = UDim2.fromOffset(24, 24), ImageTransparency = 0 }) end
            end)
            b.MouseButton1Click:Connect(function()
                setViewing(not e.me and e or nil)
                UI.toggleViewer(false)
            end)
        end
        if #entries == 1 then
            UI.notify(token() and "No one else has synced yet" or "Add your GitHub token to see others")
        end
        return #entries
    end
    function UI.toggleViewer(open)
        popupOpen = open
        if open and not Live.board and Live.readBoard and not Live.boardTried then
            Live.boardTried = true
            -- not read yet (just joined): read it first, then open
            task.spawn(function()
                pcall(Live.readBoard)
                if popupOpen then UI.toggleViewer(true) end
            end)
            return
        end
        if open then
            local n = fillPopup()
            popup.Visible = true
            popup.Size = UDim2.fromOffset(0, 30)
            -- 4px padding each side, 24px icons, 6px between them
            tw(popup, 0.3, { Size = UDim2.fromOffset(8 + n * 24 + (n - 1) * 6, 30) })
            tw(Live.infoName, 0.2, { TextTransparency = 1 })
        else
            tw(popup, 0.2, { Size = UDim2.fromOffset(0, 30) })
            tw(Live.infoName, 0.25, { TextTransparency = 0 })
            task.delay(0.2, function() if not popupOpen then popup.Visible = false end end)
        end
    end
    Live.infoAvatar.MouseButton1Click:Connect(function() UI.toggleViewer(not popupOpen) end)

    -- read the board straight away so the icons are there right after joining
    -- (uploading our own numbers waits a bit, until the stats have loaded)
    function Live.readBoard()
        local tok = token()
        if not (req and tok) then return end
        local board = fetch(tok)
        if board then Live.board = board end
    end
    task.spawn(function() task.wait(2); pcall(Live.readBoard) end)
    task.spawn(function()
        task.wait(20)
        while not S.Unloaded do
            local tok = token()
            if req and tok then
                -- read, put our own entry in, write back (retry once if someone else wrote meanwhile)
                -- several accounts write the same file: if someone else wrote it in between,
                    -- read it again and retry (up to 6 times) so nobody's entry gets lost
                for attempt = 1, 6 do
                    local board, sha, err = fetch(tok)
                    if not board then UI.log("[shared] sync failed: " .. tostring(err)) break end
                    local t = Live.statsTotal and Live.statsTotal()
                    if t then
                        local gained = 0
                        for _, v in pairs(t.gains or {}) do gained = gained + (tonumber(v) or 0) end
                        local now = {}
                        for _, k in ipairs({ "FS", "BT", "PP", "MS", "JF" }) do now[k] = readStat(k) end
                        board.players[tostring(player.UserId)] = {
                            time = t.time, ticks = t.ticks, tokens = t.tokens, gained = gained, at = os.time(), now = now,
                            gains = t.gains, deathsPlayer = t.deathsPlayer, deathsTraining = t.deathsTraining,
                            npcKills = t.npcKills, shards = t.shards,
                        }
                        -- this session and the past 24 hours too, so the Stats cards can show them
                        local function slim(x)
                            if type(x) ~= "table" then return nil end
                            return { time = x.time, ticks = x.ticks, tokens = x.tokens, gains = x.gains,
                                deathsPlayer = x.deathsPlayer, deathsTraining = x.deathsTraining,
                                npcKills = x.npcKills, shards = x.shards }
                        end
                        local me = board.players[tostring(player.UserId)]
                        me.session = slim(Live.statsSession and Live.statsSession())
                        me.day = slim(Live.stats24 and Live.stats24())
                    end
                    local file = enc64(crypt(HttpService:JSONEncode(board), tok))
                    local r = call("PUT", tok, { message = "update", content = enc64(file), sha = sha })
                    if r and (r.StatusCode == 200 or r.StatusCode == 201) then
                        Live.board = board
                        break
                    elseif r and (r.StatusCode == 409 or r.StatusCode == 422) then
                        if attempt == 6 then UI.log("[shared] gave up after 6 write clashes") end
                        task.wait(2 + math.random() * 4) -- someone else just wrote it: read again
                    else
                        UI.log("[shared] upload failed: HTTP " .. tostring(r and r.StatusCode) .. " "
                            .. string.sub(tostring(r and r.Body or ""), 1, 160))
                        Live.board = board
                        break
                    end
                end
            end
            task.wait(570 + math.random(0, 60)) -- spread out so accounts don't all write at once
        end
    end)
end)() end

local secSettings = Section("Settings")
local CFG_DIR = "SPTSGui"
-- one config per Roblox account, so two instances never overwrite each other
local CFG_FILE = CFG_DIR .. "/config_" .. player.UserId .. ".json"
local AUTO_FILE = CFG_DIR .. "/autoload_" .. player.UserId .. ".txt"   -- "0" = off, missing/"1" = on
local AUTOSAVE_FILE = CFG_DIR .. "/autosave_" .. player.UserId .. ".txt" -- "0" = off, missing/"1" = on
local LEGACY_CFG = CFG_DIR .. "/config.json"
local RELOAD_FILE = CFG_DIR .. "/spts_gui.luau"
local canFS = type(writefile) == "function" and type(readfile) == "function" and type(isfile) == "function"

local function ensureDir()
    if type(isfolder) == "function" and type(makefolder) == "function" and not isfolder(CFG_DIR) then
        makefolder(CFG_DIR)
    end
end

local function readSwitch(file)
    if not canFS then return false end
    local ok, v = pcall(function() return isfile(file) and readfile(file) or nil end)
    return not ok or v ~= "0" -- on unless explicitly turned off
end
local function writeSwitch(file, on)
    if not canFS then return end
    ensureDir()
    pcall(writefile, file, on and "1" or "0")
end

local function configJson()
    local data = {}
    for k, h in pairs(Flags) do
        local ok, v = pcall(function() return h:Get() end)
        if ok then data[k] = v end
    end
    return HttpService:JSONEncode(data)
end

local lastSavedJson = nil
local function saveConfig(quiet)
    if not canFS then
        if not quiet then UI.notify("Executor has no file functions") end
        return
    end
    ensureDir()
    local json = configJson()
    local ok = pcall(writefile, CFG_FILE, json)
    if ok then lastSavedJson = json end
    if not quiet then UI.notify(ok and ("Saved config for " .. player.Name) or "Couldn't save config") end
end
UI.saveConfig = saveConfig

local function loadConfig(quiet)
    if not canFS then return false end
    local file = isfile(CFG_FILE) and CFG_FILE or (isfile(LEGACY_CFG) and LEGACY_CFG) or nil
    if not file then
        if not quiet then UI.notify("No saved config for " .. player.Name) end
        return false
    end
    local ok, data = pcall(function() return HttpService:JSONDecode(readfile(file)) end)
    if not ok or type(data) ~= "table" then
        UI.notify("Config file is broken")
        return false
    end
    -- one bad setting must not stop the rest from loading (that left zqxm3's farm off)
    for k, v in pairs(data) do
        if Flags[k] then
            local ok, err = pcall(function() Flags[k]:Set(v) end)
            if not ok then UI.log("[config] couldn't load " .. k .. ": " .. tostring(err)) end
        end
    end
    if not quiet then UI.notify("Loaded config for " .. player.Name) end
    return true
end

do (function() -- (scoped: keeps these helpers out of the top-level local limit)
------------------------------------------------------------------------
-- Anti-AFK + reload after rejoin
------------------------------------------------------------------------
-- Roblox fires Idled after ~2 min without input and kicks at 20 min; a fake
-- right-click resets that timer.
local VirtualUser = game:GetService("VirtualUser")
local function fakeInput()
    pcall(function()
        VirtualUser:CaptureController()
        VirtualUser:ClickButton2(Vector2.new())
    end)
end
track(player.Idled:Connect(function()
    if S.antiAfk then fakeInput() end
end))
-- Some games run their own AFK timer instead of Roblox's, so also poke input every 3 minutes
task.spawn(function()
    while not S.Unloaded do
        task.wait(180)
        if S.antiAfk and not S.Unloaded then fakeInput() end
    end
end)

-- When this client teleports (game rejoin, server hop), queue the script to run
-- again in the new server. Needs the script file in the executor's workspace folder.
local queueTp = queue_on_teleport or (syn and syn.queue_on_teleport) or (fluxus and fluxus.queue_on_teleport)
-- skipped if auto-execute already started it; otherwise the saved file, or the GitHub copy
local RELOAD_CODE = string.format([[
if not game:IsLoaded() then game.Loaded:Wait() end
task.wait(6)
local g = (getgenv and getgenv()) or _G
if g.SPTSUnload or g.SPTSLoading then return end
if isfile and isfile(%q) then
    loadstring(readfile(%q))()
else
    loadstring(game:HttpGet("https://raw.githubusercontent.com/scriptman47/hub/main/sptsGui.luau"))()
end]], RELOAD_FILE, RELOAD_FILE)
local queued = false
local function queueReload()
    if queued or not queueTp or not S.reloadOnRejoin or S.Unloaded then return end
    queued = pcall(queueTp, RELOAD_CODE)
end
-- queue straight away as well as on teleport: some rejoins never fire OnTeleport on the client
task.delay(3, queueReload)
track(player.OnTeleport:Connect(function(state)
    if state == Enum.TeleportState.Started then queueReload() end
end))
-- tell the user up-front if reloading can't work
task.delay(4, function()
    if not S.reloadOnRejoin then return end
    if not queueTp then
        UI.notify("Executor has no queue_on_teleport - use auto-execute instead")
    end
end)

end)() end

local function unload()
    S.Unloaded = true
    S.farmOn = false
    S.npcArea = nil
    Guide.clear()
    if UI.hideBackpack then pcall(UI.hideBackpack, false) end
    for reason in pairs(Noclip.reasons) do Noclip.set(reason, false) end
    for _, c in ipairs(Connections) do pcall(function() c:Disconnect() end) end
    pcall(function() CAS:UnbindAction("SPTSWheel") end)
    pcall(function() CAS:UnbindAction("SPTSBlockKeys") end)
    local root = getRoot()
    if root then
        root.Anchored = false
        local bv = root:FindFirstChild("SPTSHold")
        if bv then bv:Destroy() end
    end
    gui:Destroy()
    genv.SPTSUnload = nil
end
genv.SPTSUnload = unload

do (function()
    local c1 = Card(secSettings, "Config  (" .. player.Name .. ")")
    local autoOn = readSwitch(AUTO_FILE)
    UI.autosave = readSwitch(AUTOSAVE_FILE)
    Toggle(c1, { title = "Autoload on start", default = autoOn, callback = function(v) writeSwitch(AUTO_FILE, v) end })
    Toggle(c1, { title = "Autosave changes", default = UI.autosave, callback = function(v)
        UI.autosave = v
        writeSwitch(AUTOSAVE_FILE, v)
    end })
    Button(c1, { title = "Save Now", sub = "Settings are saved per Roblox account", callback = function() saveConfig(false) end })
    Button(c1, { title = "Unload Script", sub = "Removes the UI and stops every loop", callback = unload })

    local c2 = Card(secSettings, "Controls")
    Label(c2, { text = "<b>RightShift</b>  open / close" })
    Label(c2, { text = "<b>Mouse wheel</b>  slide between cards" })
    Label(c2, { text = "<b>A / D</b> or <b>Left / Right</b>  slide between cards" })
    Label(c2, { text = "Click a side card to jump to it", color = THEME.sub, size = 12 })

    local c4 = Card(secSettings, "Session")
    Toggle(c4, { title = "Anti-AFK (stay in server)", default = true, flag = "antiAfk", callback = function(v)
        S.antiAfk = v
        -- also stops the game's 15-minute idle rejoin, which would move you to another server
        Live.blockGameRejoin = v
    end })
    Toggle(c4, { title = "Reload after rejoin / hop", default = true, flag = "reloadOnRejoin",
        callback = function(v) S.reloadOnRejoin = v end })
    Toggle(c4, { title = "Return to last spot on join", default = true, flag = "returnSpot",
        callback = function(v) S.returnSpot = v end })
    Label(c4, { text = "Uses the Died TP speed. Skipped if a farm\nis running (it moves you itself).", color = THEME.sub,
        size = 10, wrap = true })

    -- Rejoin the same server. Sometimes joining leaves you with only the sky (no map, no game
    -- menus) and a rejoin fixes it, so it can also do that by itself.
    local function rejoin()
        pcall(function() TeleportService:TeleportToPlaceInstance(game.PlaceId, game.JobId, player) end)
    end
    local cR = Card(secSettings, "Rejoin")
    Button(cR, { title = "Rejoin this server", sub = "Same server, script reloads after", callback = rejoin })
    Toggle(cR, { title = "Auto-rejoin if the map doesn't load", default = true, flag = "autoRejoin",
        callback = function(v) S.autoRejoin = v end })
    Label(cR, { text = "Rejoins when your character or the game's\nmenus or camera are wrong 5s after joining.", color = THEME.sub,
        size = 10, wrap = true })

    local cT = Card(secSettings, "Travel")
    Cycle(cT, { title = "Style", values = { "Tween", "Fly" }, default = "Tween", flag = "travelStyle",
        callback = function(v) S.travelStyle = v end })
    -- never 0: leaving the instant you respawn / arrive is what got you detected
    Slider(cT, { title = "Wait before moving", min = 5, max = 50, step = 1, default = 15, flag = "travelWait",
        format = function(v) return string.format("%.1fs", math.max(v, 5) / 10) end,
        callback = function(v) S.travelDelay = math.max(tonumber(v) or 15, 5) / 10 end })
    Label(cT, { text = "Fly: takes off with the game's flight and flies\nthere at your fly speed (weight off on the way).",
        color = THEME.sub, size = 10, wrap = true, height = 30 })

    local c3 = Card(secSettings, "Appearance")
    Cycle(c3, { title = "Theme", values = THEME_ORDER, default = "Midnight", flag = "theme",
        callback = function(v) UI.applyTheme(v) end })
    Slider(c3, { title = "Panel opacity", min = 40, max = 100, step = 5, default = 95, flag = "panelOpacity",
        format = function(v) return v .. "%" end,
        callback = function(v) dockBg.BackgroundTransparency = 1 - v / 100 end })
    Slider(c3, { title = "Preview spin speed", min = 0, max = 2, step = 0.25, default = 0.5, flag = "spinSpeed",
        format = function(v) return string.format("%.2f", v) end,
        callback = function(v) UI.spinSpeed = v end })

    -- ===== Skybox =====
    -- Only swaps the sky's pictures (the Sky object). Lighting, colours and time of day are left
    -- exactly as the game has them. Each sky is six image faces; add your own to SKIES.
    do (function()
        local Lighting = game:GetService("Lighting")
        local function six(bk, dn, ft, lf, rt, up)
            local f = function(id) return "rbxassetid://" .. id end
            return { Bk = f(bk), Dn = f(dn), Ft = f(ft), Lf = f(lf), Rt = f(rt), Up = f(up) }
        end
        local SKIES = {
            { name = "Sky 1", faces = six(144933338, 144931530, 144933262, 144933244, 144933299, 144931564) },
            { name = "Sky 2", faces = six(225469345, 225469349, 225469359, 225469364, 225469372, 225469380) },
            { name = "Stars", faces = six(2570432999, 2570433005, 2570432998, 2570433000, 2570432997, 2570432996) },
            { name = "Sky 4", faces = six(92464172, 92464250, 92464217, 92464234, 92464189, 92464157) },
        }

        -- the game's own Sky is parked (not deleted) while ours is on, and put back after
        local stashed = nil
        local function restore()
            local ours = Lighting:FindFirstChild("SPTSSky")
            if ours then ours:Destroy() end
            for _, n in ipairs({ "SPTSAtmo", "SPTSGrade" }) do -- left over from older versions
                local o = Lighting:FindFirstChild(n)
                if o then o:Destroy() end
            end
            if stashed then
                for _, ch in ipairs(stashed) do pcall(function() ch.Parent = Lighting end) end
                stashed = nil
            end
        end
        local function apply(p)
            if not stashed then
                stashed = {}
                for _, ch in ipairs(Lighting:GetChildren()) do
                    -- the game's Atmosphere paints its own colour over the lower sky (the blue
                    -- band), so it's put away with the old sky while ours is showing
                    if (ch:IsA("Sky") and ch.Name ~= "SPTSSky") or ch:IsA("Atmosphere") then
                        table.insert(stashed, ch)
                        ch.Parent = nil
                    end
                end
            end
            local sky = Lighting:FindFirstChild("SPTSSky") or Instance.new("Sky")
            sky.Name = "SPTSSky"
            local old
            for _, ch in ipairs(stashed) do if ch:IsA("Sky") then old = ch break end end
            if old then
                sky.CelestialBodiesShown, sky.StarCount = old.CelestialBodiesShown, old.StarCount
                sky.SunAngularSize, sky.MoonAngularSize = old.SunAngularSize, old.MoonAngularSize
            end
            for k, v in pairs(p.faces) do sky["Skybox" .. k] = v end
            sky.Parent = Lighting
        end

        S.skyOn = false
        S.skyIndex = 1

        -- the card: a big preview (the sky's front picture) with arrows, like the teleport cards
        local c = Card(secSettings, "Skybox")
        local holder = create("Frame", {
            Position = UDim2.fromOffset(6, 6), Size = UDim2.new(1, -12, 1, -48), BackgroundColor3 = Color3.new(0, 0, 0),
            BackgroundTransparency = 0.6, ZIndex = 1, ClipsDescendants = true, Parent = c.frame,
        }, { corner(9) })
        local img = create("ImageLabel", { Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1,
            ScaleType = Enum.ScaleType.Crop, ZIndex = 2, Parent = holder }, { corner(9) })
        for _, lbl in ipairs({ c.headerLabel, c.titleLabel }) do
            lbl.ZIndex = 3
            lbl.TextStrokeTransparency = 0.35
        end
        c.headerLabel.Position = UDim2.fromOffset(14, 12)
        c.titleLabel.Position = UDim2.fromOffset(14, 25)
        c.titleLabel.TextSize = 16
        local function arrowBtn(txt, xScale, xOff)
            return create("TextButton", {
                AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.new(xScale, xOff, 0.5, -20), Size = UDim2.fromOffset(28, 40),
                BackgroundColor3 = Color3.new(0, 0, 0), BackgroundTransparency = 0.45, Text = txt, Font = Enum.Font.GothamBold,
                TextSize = 20, TextColor3 = Color3.new(1, 1, 1), ZIndex = 4, Parent = c.frame,
            }, { corner(8) })
        end
        local left, right = arrowBtn("<", 0, 22), arrowBtn(">", 1, -22)
        local countLbl = text(c.frame, { Position = UDim2.new(0, 12, 1, -36), Size = UDim2.new(1, -110, 0, 28),
            TextSize = 12, TextColor3 = THEME.sub })
        local toggleBtn = create("TextButton", {
            AnchorPoint = Vector2.new(1, 1), Position = UDim2.new(1, -8, 1, -8), Size = UDim2.fromOffset(88, 28),
            BackgroundColor3 = THEME.accent, Text = "Turn on", Font = Enum.Font.GothamBold, TextSize = 13,
            TextColor3 = THEME.bg, Parent = c.frame,
        }, { corner(8) })

        local function refresh()
            local p = SKIES[S.skyIndex]
            c.titleLabel.Text = p.name
            img.Image = p.faces.Ft
            countLbl.Text = string.format("%d / %d  %s", S.skyIndex, #SKIES, S.skyOn and "|  ON" or "")
            toggleBtn.Text = S.skyOn and "Turn off" or "Turn on"
            toggleBtn.BackgroundColor3 = S.skyOn and THEME.bad or THEME.accent
            if S.skyOn then apply(p) end
        end
        local function step(d)
            S.skyIndex = ((S.skyIndex - 1 + d) % #SKIES) + 1
            refresh()
        end
        left.MouseButton1Click:Connect(function() step(-1) end)
        right.MouseButton1Click:Connect(function() step(1) end)
        toggleBtn.MouseButton1Click:Connect(function()
            S.skyOn = not S.skyOn
            if not S.skyOn then restore() end
            refresh()
        end)
        table.insert(UI.repaints, refresh)
        Flags.skyIndex = { Get = function() return S.skyIndex end, Set = function(_, v)
            S.skyIndex = math.clamp(tonumber(v) or 1, 1, #SKIES)
            refresh()
        end }
        Flags.skyOn = { Get = function() return S.skyOn end, Set = function(_, v)
            S.skyOn = v == true
            if not S.skyOn then restore() end
            refresh()
        end }
        restore() -- clears anything an older version left behind
        refresh()
        task.spawn(function()
            -- the game now changes the sky itself (new skies, or editing the one that's there),
            -- which quietly undid ours: keep parking its skies and putting our pictures back
            while not S.Unloaded do
                task.wait(0.5)
                if S.skyOn then
                    pcall(function()
                        local p = SKIES[S.skyIndex]
                        local ours = Lighting:FindFirstChild("SPTSSky")
                        local wrong = not ours
                        for _, ch in ipairs(Lighting:GetChildren()) do
                            if ch:IsA("Sky") and ch ~= ours then wrong = true end
                        end
                        if ours then
                            for k, v in pairs(p.faces) do
                                if ours["Skybox" .. k] ~= v then wrong = true end
                            end
                        end
                        if wrong then
                            if stashed then
                                for _, ch in ipairs(Lighting:GetChildren()) do
                                    if (ch:IsA("Sky") and ch ~= ours) or ch:IsA("Atmosphere") then
                                        table.insert(stashed, ch)
                                        ch.Parent = nil
                                    end
                                end
                            end
                            apply(p)
                        end
                    end)
                end
            end
            restore()
        end)
    end)() end

    -- Final layout: the cards are built wherever their code lives, then sorted into tabs here
    -- so related things sit together. Cards not listed stay in their own tab, after these.
    do
        local LAYOUT = {
            { secFarm, "Farm", { "Stat Autofarm", "Autofarm Options", "Farm Travel", "Body Toughness",
                "Weights & Safety", "Passive Training" } },
            { secNpc, "NPCs", { "NPC Autofarm", "Attacks", "More Options" } },
            { secShards, "Rewards", { "Auto Quests", "Auto Claim", "Shard Goal", "Open Packs", "Presence Hunt", "Shops" } },
            { secDied, "Safety", { "Teleport on Death", "After Dying", "Player Watch", "Quiet Servers", "Squad Skills" } },
            { secTp, "Teleports", {} },
            { secPlayers, "Players", {} },
            { secServers, "Servers", { "Server Browser", "Rejoin" } },
            { secStats, "Stats", {} },
            { secSettings, "Settings", { "Config", "Controls", "Session", "Travel", "Anti-Lag", "Eye Saver", "Save Resources",
                "Appearance", "Skybox" } },
        }
        if Live.secLb then
            for i, l in ipairs(LAYOUT) do
                if l[1] == secPlayers then table.insert(LAYOUT, i + 1, { Live.secLb, "Leaderboards", {} }) break end
            end
        end
        local pool, origin = {}, {}
        for _, sec in ipairs(UI.sections) do
            for _, c in ipairs(sec.cards) do
                if not c.dynamic then
                    local key = c.title == nil and "" or (string.sub(c.title, 1, 6) == "Config" and "Config" or c.title)
                    pool[key] = pool[key] or c
                    origin[c] = sec
                end
            end
        end
        local placed = {}
        local newCards = {}
        for _, l in ipairs(LAYOUT) do
            newCards[l[1]] = {}
            for _, title in ipairs(l[3]) do
                local c = pool[title]
                if c and not placed[c] then
                    placed[c] = true
                    table.insert(newCards[l[1]], c)
                end
            end
        end
        -- whatever wasn't listed keeps its tab (NPC areas, teleports, stats, live player cards...)
        for _, l in ipairs(LAYOUT) do
            for _, c in ipairs(l[1].cards) do
                if not placed[c] then
                    placed[c] = true
                    table.insert(newCards[l[1]], c)
                end
            end
        end
        local oldName = {}
        for _, sec in ipairs(UI.sections) do oldName[sec] = sec.name end
        local order = {}
        for i, l in ipairs(LAYOUT) do
            local sec, name = l[1], l[2]
            sec.name = name
            sec.pill.Text = name
            sec.pill.LayoutOrder = i
            sec.cards = newCards[sec]
            table.insert(order, sec)
            for _, c in ipairs(sec.cards) do
                local was = origin[c]
                -- only the plain tab-name header changes; custom ones (e.g. "NPC AREA 3/10") stay
                if c.headerLabel and was and c.headerLabel.Text == string.upper(oldName[was]) then
                    c.headerLabel.Text = string.upper(name)
                end
                c.section = sec
            end
        end
        UI.sections = order
        UI.rebuild()
    end

    UI.log("[startup] menus built (training spots updated from the game: " .. tostring(Live.areasSynced) .. ")")
    -- autoload first, THEN start autosaving, so the defaults never overwrite your saved settings
    task.defer(function()
        if autoOn then
            -- an error in here used to kill this thread, so nothing autosaved after it
            local okL, loaded = pcall(loadConfig, true)
            if not okL then UI.log("[config] load error: " .. tostring(loaded)) end
            if okL and loaded then UI.notify("Loaded settings for " .. player.Name) end
        end
        task.wait(1)
        lastSavedJson = configJson()

        -- remember where you are (every 5s) and go back there after a rejoin
        local POS_FILE = CFG_DIR .. "/lastpos_" .. player.UserId .. ".json"
        if canFS then
            local ok, data = pcall(function() return HttpService:JSONDecode(readfile(POS_FILE)) end)
            if S.returnSpot and ok and type(data) == "table" and data.x and os.time() - (data.t or 0) < 900
                and not S.farmOn and not S.npcArea then
                local root = player.Character and player.Character:FindFirstChild("HumanoidRootPart")
                    or (player.CharacterAdded:Wait() and player.Character:WaitForChild("HumanoidRootPart", 10))
                task.wait(2) -- let the character finish spawning
                local target = Vector3.new(data.x, data.y, data.z)
                if root and (root.Position - target).Magnitude > 20 then
                    UI.notify("Returning to where you were")
                    travelTo(CFrame.new(target), S.tpSpeed)
                end
            end
            task.spawn(function()
                while not S.Unloaded do
                    task.wait(5)
                    local r = getRoot()
                    -- only remember spots with ground under them: coming back to a spot high in
                    -- the sky (e.g. after flying up to look at the map) left you staring at the sky
                    local grounded = false
                    if r then
                        local params = RaycastParams.new()
                        params.FilterType = Enum.RaycastFilterType.Exclude
                        params.FilterDescendantsInstances = { player.Character }
                        grounded = workspace:Raycast(r.Position, Vector3.new(0, -150, 0), params) ~= nil
                    end
                    if r and grounded then
                        pcall(writefile, POS_FILE, HttpService:JSONEncode({
                            x = r.Position.X, y = r.Position.Y, z = r.Position.Z, t = os.time() }))
                    end
                end
            end)
        end
        task.spawn(function()
            while not S.Unloaded do
                task.wait(3)
                if UI.autosave and canFS then
                    local json = configJson()
                    if json ~= lastSavedJson then saveConfig(true) end
                end
            end
        end)
    end)
end)() end

UI.rebuild()
UI.setOpen(true)

-- remember whether the panel was open (saved with the config), so a rejoin keeps it closed if it was
Flags.uiOpen = {
    Get = function() return UI.open end,
    Set = function(_, v)
        v = v ~= false
        if v ~= UI.open then UI.setOpen(v) end
    end,
}

-- remember whether the panel is clipped to the top of the screen
Flags.dockTop = {
    Get = function() return dockAtTop end,
    Set = function(_, v) if (v == true) ~= dockAtTop then UI.setDockTop(v == true, true) end end,
}

-- remember which card you were looking at (saved with the config), so a rejoin opens on it
Flags.uiCard = {
    Get = function()
        local c = UI.cards[UI.index]
        return c and (c.section.name .. "|" .. tostring(c.title)) or ""
    end,
    Set = function(_, v)
        if type(v) ~= "string" or v == "" then return end
        local secName, title = string.match(v, "^(.-)|(.*)$")
        local fallback
        for _, c in ipairs(UI.cards) do
            if c.section.name == secName then
                if c.title == title then
                    UI.focusCard(c)
                    return
                end
                fallback = fallback or c
            end
        end
        -- e.g. a server list page that doesn't exist yet: open that tab instead
        if fallback then UI.focusCard(fallback) end
    end,
}

------------------------------------------------------------------------
-- LOOPS
------------------------------------------------------------------------
-- Invisibility: the skill makes your body parts transparent, so read the torso's
-- Transparency. Only re-cast when visible (casting again while invisible may cancel it).
local lastInvisCast = 0
local function isInvisible()
    if Live.invisible ~= nil then return Live.invisible end
    local c = player.Character
    local torso = c and (c:FindFirstChild("UpperTorso") or c:FindFirstChild("Torso"))
    if not torso then return true end
    return torso.Transparency >= 0.3
end
-- enabled = the caller's own "stay invisible" setting
local function keepInvisible(enabled)
    if enabled == nil then enabled = S.stayInvis end
    if not enabled or isInvisible() then return end
    if os.clock() - lastInvisCast < 2 then return end -- give the server time to apply it
    lastInvisCast = os.clock()
    fire("Skill_Invisible")
end

do (function() -- (scoped: keeps these helpers out of the top-level local limit)
-- Stat autofarm
local TRAINING_TOOL_NAMES = { "Fist Training", "Fist Training2", "Push Up", "Meditate", "BTWeight" }

-- Main quest goal: the first unfinished "Train <stat>" task on the main quest pages
local QUEST_STATS = { "Fist Strength", "Body Toughness", "Psychic Power", "Movement Speed", "Jump Force" }
local function mainQuestStat()
    local pg = player:FindFirstChild("PlayerGui")
    local sg = pg and pg:FindFirstChild("ScreenGui")
    local qf = sg and sg:FindFirstChild("MainQuestFrame")
    if not qf then return nil end
    local fallback, fallbackMax
    for _, f in ipairs(qf:GetChildren()) do
        if string.match(f.Name, "^MaxFrame%d+$") then
            local q, prog = f:FindFirstChild("QuestTxt"), f:FindFirstChild("ProgTxt")
            if q and prog and q:IsA("TextLabel") and prog:IsA("TextLabel") then
                local a, b = string.match(prog.Text, "^(.-)/(.*)$")
                local cur, max = parseStat(a or ""), parseStat(b or "")
                if cur and max and cur < max then
                    for _, stat in ipairs(QUEST_STATS) do
                        if string.find(q.Text, stat, 1, true) then
                            -- pages still at 0 can be leftovers, so prefer ones already in progress
                            if cur > 0 then return stat, max end
                            if not fallback then fallback, fallbackMax = stat, max end
                        end
                    end
                end
            end
        end
    end
    return fallback, fallbackMax
end
UI.mainQuestStat = mainQuestStat
-- the stat farm started the NPC farm for a main-quest task: turning the stat farm off stops it too
task.spawn(function()
    while not S.Unloaded do
        task.wait(0.5)
        if Live.questNpcOn and not S.farmOn then
            if S.npcArea == Live.questNpcOn then setNpcArea(Live.questNpcOn) end -- (same area = stop)
            Live.questNpcOn, Farm.questNpc = nil, nil
        end
    end
end)
-- a main-quest "Defeat <NPC>" task that isn't done yet -> that NPC's area (matched by the name on
-- its spawn sign), plus a status line
function Live.questMonsterArea()
    local pg = player:FindFirstChild("PlayerGui")
    local sg = pg and pg:FindFirstChild("ScreenGui")
    local qf = sg and sg:FindFirstChild("MainQuestFrame")
    for _, f in ipairs(qf and qf:GetChildren() or {}) do
        local q, prog = f:FindFirstChild("QuestTxt"), f:FindFirstChild("ProgTxt")
        if string.match(f.Name, "^MaxFrame%d+$") and q and prog and q:IsA("TextLabel") and prog:IsA("TextLabel") then
            local who = string.match(q.Text, "^[Dd]efeat%s+(.-)%s*$")
            local a, b = string.match(prog.Text, "^(.-)/(.*)$")
            local cur, max = parseStat(a or ""), parseStat(b or "")
            if who and cur and max and cur < max then
                -- any NPC counts for it, so use the event area (most spawns) while it's there
                if MonsterSpawnsFolder:FindFirstChild("101") and not string.find(string.lower(who), "hero")
                    and not string.find(string.lower(who), "villain") then
                    return 101, string.format("Main quest: defeat %s (%s / %s) - any NPC counts, farming Krampus",
                        who, formatNum(cur), formatNum(max))
                end
                local want = string.lower(who):gsub("s$", "")
                for _, folder in ipairs(MonsterSpawnsFolder:GetChildren()) do
                    local area = tonumber(folder.Name)
                    local name = area and npcAreaInfo(area)
                    if name and string.lower(name):gsub("s$", "") == want then
                        return area, string.format("Main quest: defeat %s (%s / %s) - NPC farm on area %d",
                            who, formatNum(cur), formatNum(max), area)
                    end
                end
            end
        end
    end
    return nil
end
-- every unfinished training task on the main quest: { stat, cur, max }
UI.mainQuestTasks = function()
    local pg = player:FindFirstChild("PlayerGui")
    local sg = pg and pg:FindFirstChild("ScreenGui")
    local qf = sg and sg:FindFirstChild("MainQuestFrame")
    local started, all = {}, {}
    for _, f in ipairs(qf and qf:GetChildren() or {}) do
        local q, prog = f:FindFirstChild("QuestTxt"), f:FindFirstChild("ProgTxt")
        if string.match(f.Name, "^MaxFrame%d+$") and q and prog and q:IsA("TextLabel") and prog:IsA("TextLabel") then
            local a, b = string.match(prog.Text, "^(.-)/(.*)$")
            local cur, max = parseStat(a or ""), parseStat(b or "")
            if cur and max and cur < max then
                for _, stat in ipairs(QUEST_STATS) do
                    if string.find(q.Text, stat, 1, true) then
                        local t = { stat = stat, cur = cur, max = max }
                        table.insert(all, t)
                        if cur > 0 then table.insert(started, t) end
                    end
                end
            end
        end
    end
    -- pages still at 0 can be leftovers, so use the in-progress ones when there are any
    return #started > 0 and started or all
end
-- Putting a weight on makes the game shuffle your tools around for a moment; a chain or
-- dumbbell that was there a few seconds ago still counts, so the farm doesn't flip to a plain
-- pool (Red Acid) and straight back to the chain spot.
local toolSeen = {}
local function hasTool(name)
    local char = player.Character
    local bp = player:FindFirstChild("Backpack")
    local t = (char and char:FindFirstChild(name)) or (bp and bp:FindFirstChild(name))
    if t then
        toolSeen[name] = os.clock()
        return t
    end
    return toolSeen[name] and os.clock() - toolSeen[name] < 6 and char ~= nil
end
Farm.hasTool = hasTool -- for the NPC farm (it lives in another block)
-- Same checks the game's own jump handler makes before it lets you fly:
-- Sath's main quest 9 done (quest no. 10+), 10k JF, 50 PP and Flight on in the game's settings.
local canFly
canFly = function()
    local d = plrData()
    if not d then return false end
    local ok, r = pcall(function()
        return d.QuestData.MainQuest.No >= 10 and (tonumber(d.JumpForce) or 0) >= 10000
            and (tonumber(d.PsychicPower) or 0) >= 50 and d.Settings.ToggleFlight ~= false
    end)
    return ok and r == true
end
Live.canFly = canFly
local function stowOtherTools(keep)
    local char, bp = player.Character, player:FindFirstChild("Backpack")
    if not char or not bp then return end
    for _, n in ipairs(TRAINING_TOOL_NAMES) do
        if n ~= keep then
            local t = char:FindFirstChild(n)
            if t and t:IsA("Tool") then t.Parent = bp end
        end
    end
end

-- Works out where to train and with what:
--   area/cf  where to stand (cf nil + area nil = train where you are)
--   tool     tool to equip, click = keep clicking it, once = click once (meditate)
--   weight   { remote, number } sent once after equipping (dumbbell / chain number)
local function farmPlan(key, value)
    if Farm.questNpc then
        -- the NPC farm is doing a main-quest kill task; nothing else runs (it used to be checked
        -- after the dumbbell / chain plans, so those kept going)
        return { id = "questnpc", name = "quest NPCs", label = Farm.questNpc }
    end
    if key == "FSBT" then
        -- The wiki notes that lifting a dumbbell while standing in a BT pool trains BOTH stats:
        -- stand in the best pool your BT allows (no chain, it's a tool) and punch / lift there.
        local fs = readStat("FS")
        local area = bestArea("BT", value)
        local tier = S.useDumbbell and hasTool("Fist Training2") and fs and bestDumbbell(fs) or nil
        return {
            id = "fsbt:" .. (area and area.name or "none") .. ":" .. tostring(tier),
            area = area, name = area and area.name, cf = area and areaCFrame(area),
            label = (area and ("FS + BT at " .. area.name) or "FS + BT (no pool unlocked)")
                .. (tier and (" with dumbbell " .. tier) or ""),
            tool = tier and "Fist Training2" or "Fist Training", click = true,
            weight = tier and { "FistWeight_Request", tier } or nil,
        }
    end
    if key == "MS" or key == "JF" then
        -- the game's AFK pads: treadmills train MS, jump pads train JF; the weight multiplies it
        local folder = resolvePath(key == "MS" and "Map.AFK_MS" or "Map.AFK_JS")
        local pad = folder and folder:FindFirstChildWhichIsA("BasePart")
        local w = bestWeight()
        local name = key == "MS" and "AFK treadmill" or "AFK jump pad"
        return {
            id = "afk" .. key .. (w or 0), name = name, zone = pad,
            cf = pad and CFrame.new(pad.Position) or nil,
            label = "Training on the " .. name .. (w and (" with weight " .. w) or ""),
            weight = w and { "EquipWeight_Request", w } or nil,
        }
    end
    -- Death training (no chain): a pool can be used well below its requirement, you just keep
    -- dying and respawning. Chains always need the full requirement, so this only affects pools.
    local margin = 1
    if (key == "BT" or key == "FSBT") and Farm.deathFactor() > 1 then
        margin = 1 / Farm.deathFactor()
    elseif key == "BT" or key == "FSBT" then
        -- 0.1% over the requirement before moving up: right at it (16.004Dc vs 16Dc) the game
        -- still hit like you were under it and killed you in two hits
        margin = 1.001
    end
    if key == "FS" and S.useDumbbell and hasTool("Fist Training2") then
        local tier = bestDumbbell(value)
        if tier then
            return {
                id = "dumbbell" .. tier, label = "Dumbbell " .. tier, name = "Dumbbell spot",
                cf = Live.dumbbellCFrame(),
                tool = "Fist Training2", click = true, weight = { "FistWeight_Request", tier },
            }
        end
    end
    if key == "BT" and S.useChains and hasTool("BTWeight") then
        -- With the game's data: exactly what its own guide picks. Each pool gives Give without a
        -- chain, and chain c in pool i gives GiveMulti x 2^(i-1) once BT >= AreaStartBT x 2.65^(i-1).
        -- A chain is only used when it beats the best pool you can stand in without one.
        local cds, d = Live.gameData(), plrData()
        if cds and cds.BT_Training and cds.BT_Weight and d then
            local base = 0
            for i, a in ipairs(cds.BT_Training) do
                local req = Live.btAreaReq(i, 0)
                local nm
                for _, ar in ipairs(TRAINING_BY_KEY.BT.areas) do
                    if a.Req and ar.zone and resolvePath(ar.zone) == a.Req.BeInPart then nm = ar.name end
                end
                if a.Req and a.Req.BeInPart and req and value >= req * margin and Live.areaOtherReqsMet(a, d)
                    and not (nm and Live.tooHot[nm] and value < Live.tooHot[nm]) then
                    base = math.max(base, a.Give or 0)
                end
            end
            local best, bestC, bestI = base, nil, nil
            for c, w in ipairs(cds.BT_Weight) do
                for i, a in ipairs(cds.BT_Training) do
                    local req = Live.btAreaReq(i, c)
                    local gain = (w.GiveMulti or 0) * (w.GiveGrowth or 2) ^ (i - 1)
                    if a.Req and typeof(a.Req.BeInPart) == "Instance" and req and value >= req * (Farm.deathFactor() > 1 and 1 or 1.001)
                        and Live.areaOtherReqsMet(a, d) and gain > best and not (Live.tooHot["chain" .. c .. ":" .. i] and value < Live.tooHot["chain" .. c .. ":" .. i]) then
                        best, bestC, bestI = gain, c, i
                    end
                end
            end
            if not bestC then
                -- no chain beats the pools yet: fall through to normal pool training below
            else
                local part = cds.BT_Training[bestI].Req.BeInPart
                local mine
                for _, ar in ipairs(TRAINING_BY_KEY.BT.areas) do
                    if ar.zone and resolvePath(ar.zone) == part then mine = ar end
                end
                local name = mine and mine.name or ("BT area " .. bestI)
                return {
                    id = "chain" .. bestC .. ":" .. bestI, label = "Chain " .. bestC .. " at " .. name,
                    area = mine, name = name, zone = part,
                    cf = mine and areaCFrame(mine) or CFrame.new(part.Position),
                    tool = "BTWeight", weight = { "BTWeight_Request", bestC },
                }
            end
        end
    end
    if key == "BT" and not Live.gameData() then
        -- Right after joining the game's data isn't there yet, and the old built-in numbers are
        -- from before the December update (they sent you into pools that killed you). Wait.
        return { id = "waitdataBT", name = "waiting", label = "Waiting for the game's BT data to load" }
    end
    local area = bestArea(key, value, margin)
    local plan = {
        id = area and area.name or ("none" .. key), area = area, name = area and area.name,
        cf = area and areaCFrame(area),
        label = area and ("Training at " .. area.name) or "No area unlocked - training in place",
    }
    if key == "FS" then
        plan.tool, plan.click = "Fist Training", true
    elseif key == "PP" then
        plan.tool, plan.once = "Meditate", true
        if S.flyMeditate and canFly() then plan.fly = true end
    elseif key == "BT" and area and S.flyMeditate and canFly() then
        -- BT pools need no tool, so fly in the pool and meditate for PP at the same time.
        -- (Not with chains: that's a different tool and you can only hold one.)
        plan.tool, plan.once, plan.fly = "Meditate", true, true
        plan.id = plan.id .. ":pp"
        plan.label = plan.label .. " + meditating (PP)"
    elseif not area then
        plan.tool, plan.click = "Push Up", true
    end
    return plan
end

task.spawn(function()
    while not S.Unloaded do
        local waitTime = 0.25
        if S.farmOn then
            local statName = S.farmStat
            if S.questTrain then
                -- follow the main quest: train whatever it still needs, else your chosen stat
                local q = mainQuestStat()
                if q then statName = q end
            end
            -- a "Defeat <NPC>" main-quest task: hand over to the NPC farm on that area until it's done
            local qa, qtxt = nil, nil
            if S.questTrain then qa, qtxt = Live.questMonsterArea() end
            if qa then
                if S.npcArea ~= qa then
                    setNpcArea(qa)
                    Live.questNpcOn = qa
                    UI.log("[farm] " .. qtxt)
                end
            elseif Live.questNpcOn then
                if S.npcArea == Live.questNpcOn then setNpcArea(Live.questNpcOn) end -- (same area = stop)
                Live.questNpcOn = nil
                UI.log("[farm] main-quest NPCs done - back to training")
            end
            Farm.questNpc = qa and qtxt or nil
            local key = STAT_KEY_BY_NAME[statName]
            Farm.trainKey = key
            Live.trainKey = key
            local value = readStat(key == "FSBT" and "BT" or key)
            local root = getRoot()
            if not value then
                Farm.status = "Can't read " .. key .. " from the menu"
            elseif root and not travelling and not S.questBusy then
                keepInvisible(S.farmInvis)
                local plan = farmPlan(key, value)
                -- a chain / dumbbell / leg weight of its own: the leg-weight loop leaves it alone
                Farm.planWeight = plan.weight and plan.weight[1] or nil
                if plan.id ~= Farm.planId then
                    Farm.planId = plan.id
                    Farm.arrived = false
                    Farm.meditating = false
                    Farm.weightSent = nil
                    -- relearn the hit size each time a spot is picked (more BT = smaller hits)
                    Live.bigHit[plan.id] = nil
                    Guide.clear()
                    stowOtherTools(plan.tool)
                end

                -- BT pools hurt: below the HP threshold hide at the dumbbell spot until ~full, then go back
                local hum = player.Character and player.Character:FindFirstChildOfClass("Humanoid")
                local hpPct = (hum and hum.MaxHealth > 0) and (hum.Health / hum.MaxHealth * 100) or 100
                -- how hard this spot hits: the biggest single drop seen here. A spot that takes 40%+
                -- in one tick is skipped for the rest of the session (it 2-shots you: half HP
                -- then dead before the retreat check could react), and with any known hit size it
                -- leaves early if the next hit could take you to ~0.
                if (key == "BT" or key == "FSBT") and Farm.arrived and not Farm.healing and hum then
                    local last = Farm.lastHp
                    Farm.lastHp = hpPct
                    if last and last - hpPct > 3 then
                        Live.bigHit[plan.id] = math.max(Live.bigHit[plan.id] or 0, last - hpPct)
                        if last - hpPct >= 40 and Farm.deathFactor() <= 1 then
                            local nm = plan.id:match("^chain") and plan.id or (plan.area and plan.area.name) or plan.id
                            Live.tooHot[nm] = (readStat("BT") or 0) * 1.03
                            UI.log(string.format("[farm] %s hits for %d%% a tick - skipping it until your BT is 3%% higher", plan.label or nm, math.floor(last - hpPct)))
                            UI.notify((plan.label or nm) .. " hits too hard - moving to a safer spot")
                            Farm.planId = nil
                        end
                    end
                else
                    Farm.lastHp = nil
                end
                local nextHit = Live.bigHit[plan.id]
                if (key == "BT" or key == "FSBT") and FS_DUMBBELL_SPOT and Farm.deathFactor() <= 1 and plan.id ~= "questnpc" then
                    if not Farm.healing and (hpPct < (S.retreatHp or 35) or (nextHit and hpPct < 95 and hpPct - nextHit * 1.2 < 8)) then
                        Farm.healing = true
                        Farm.healAt, Farm.healSpot = nil, nil
                    elseif Farm.healing and hpPct >= 95 then
                        Farm.healing = false
                        Farm.arrived = false
                        Farm.healAt, Farm.healSpot = nil, nil
                        Farm.healDumbbell = nil
                        Farm.weightSent = nil
                        Farm.meditating = false
                    end
                else
                    Farm.healing = false
                end

                if Farm.healing then
                    -- wait just outside the pool like a player would, training the best thing
                    -- you can there: dumbbell FS, else flying meditation, else meditating
                    local zone = plan.zone or (plan.area and plan.area.zone)
                    if not Farm.healSpot or Farm.healSpotFor ~= plan.id then
                        Farm.healSpot = Farm.poolSide(zone, root) or Live.dumbbellCFrame()
                        Farm.healSpotFor = plan.id
                    end
                    local hideCf = Farm.healSpot
                    local pct = math.floor(hpPct)
                    Farm.status = string.format("Low HP - waiting outside until healed (%d%%)", pct)
                    if not Farm.healAt and (root.Position - hideCf.Position).Magnitude > ARRIVE_DIST then
                        Guide.clear()
                        Farm.healDumbbell, Farm.meditating = nil, false
                        travelTo(hideCf, 6) -- always the fastest tween, even in Guide mode
                        local r2 = getRoot()
                        Farm.healAt = r2 and (r2.Position - hideCf.Position).Magnitude <= ARRIVE_DIST + 5 or nil
                    elseif S.farmTrain then
                        Farm.healAt = true
                        -- leg weight first (putting a weight on puts the held tool away)
                        local w = (S.jp or S.ws) and bestWeight()
                        if w and Live.moveWeight ~= w and os.clock() - (Farm.legTry or 0) > 8 then
                            Farm.legTry = os.clock()
                            fire("EquipWeight_Request", w)
                            Live.moveWeight = w
                            task.wait(0.5)
                            Farm.healDumbbell, Farm.meditating = nil, false
                        end
                        local tier = S.useDumbbell and hasTool("Fist Training2") and bestDumbbell()
                        if tier then
                            local tool, just = equipTool("Fist Training2")
                            if tool then
                                if just or Farm.healDumbbell ~= tier then
                                    task.wait(0.3)
                                    fire("FistWeight_Request", tier)
                                    Farm.healDumbbell = tier
                                end
                                tool:Activate()
                                waitTime = 0.1
                                Farm.status = string.format("Low HP - Dumbbell %d outside the pool (%d%%)", tier, pct)
                            end
                        else
                            local flying = gameG and gameG.Flying == true
                            if S.flyMeditate and canFly() and not flying and os.clock() - (Farm.lastFlyTry or 0) > 4 then
                                local char = player.Character
                                local m = char and char:FindFirstChild("Meditate")
                                if m and player:FindFirstChild("Backpack") then m.Parent = player.Backpack end
                                Farm.meditating = false
                                Farm.lastFlyTry = os.clock()
                                startFlying()
                            end
                            local tool, just = equipTool("Meditate")
                            if tool and (just or not Farm.meditating) then
                                tool:Activate()
                                Farm.meditating = true
                            end
                            Farm.status = string.format("Low HP - meditating%s outside the pool (%d%%)", flying and " (flying)" or "", pct)
                        end
                    end
                elseif plan.area and not plan.cf then
                    Farm.status = plan.name .. " not loaded"
                elseif plan.cf and not isAtSpot(root.Position, plan.cf, plan.zone or (plan.area and plan.area.zone)) then
                    Farm.arrived = false
                    Farm.meditating = false
                    if S.farmMode == "Tween" then
                        Guide.clear()
                        Farm.status = "Travelling to " .. plan.name
                        travelTo(plan.cf, S.farmSpeed, true)
                    else
                        Farm.status = "Follow the arrow to " .. plan.name
                        Guide.set("farm:" .. plan.id, plan.name, plan.cf, plan.area and plan.area.esp, false)
                    end
                else
                    if not Farm.arrived then
                        Farm.arrived = true
                        Guide.clear()
                    end
                    Farm.status = plan.label
                    if plan.weight and not plan.tool and Farm.weightSent ~= plan.id then
                        fire(plan.weight[1], plan.weight[2])
                        Farm.weightSent = plan.id
                    end
                    -- still flying from a Fly trip (or a respawn putting flight back) but this spot
                    -- shouldn't fly (Fly & meditate is off): land first
                    if S.farmTrain and not plan.fly and gameG and gameG.Flying == true
                        and os.clock() - (Farm.lastLandTry or 0) > 4 then
                        Farm.lastLandTry = os.clock()
                        Farm.meditating = false
                        Live.stopFlying()
                    end
                    if S.farmTrain and plan.fly and not (gameG and gameG.Flying == true) then
                        -- the game won't start flight with Meditate out, so put it away, then fly
                        local char = player.Character
                        local m = char and char:FindFirstChild("Meditate")
                        if m and player:FindFirstChild("Backpack") then
                            m.Parent = player.Backpack
                            Farm.meditating = false
                            task.wait(0.3)
                        end
                        if os.clock() - (Farm.lastFlyTry or 0) > 4 then
                            Farm.lastFlyTry = os.clock()
                            Farm.status = plan.label .. " (taking off)"
                            startFlying()
                        end
                    end
                    -- leg weight goes on FIRST: the game puts your held tool away whenever a
                    -- weight goes on, so the chain / dumbbell / meditate is (re)equipped after it
                    if S.farmTrain and plan.tool and (S.jp or S.ws) and Farm.planWeight ~= "EquipWeight_Request" then
                        local w = bestWeight()
                        if w and Live.moveWeight ~= w and os.clock() - (Farm.legTry or 0) > 8 then
                            Farm.legTry = os.clock()
                            fire("EquipWeight_Request", w)
                            Live.moveWeight = w
                            UI.log("[weight] equipped movement weight " .. w .. " (with " .. plan.tool .. ")")
                            task.wait(0.5)
                            Farm.meditating = false
                            Farm.weightSent = nil
                        end
                    end
                    if S.farmTrain and plan.tool then
                        local tool, justEquipped = equipTool(plan.tool)
                        if tool then
                            if justEquipped then
                                Farm.meditating = false
                                Farm.weightSent = nil
                            end
                            if plan.weight and Farm.weightSent ~= plan.id then
                                task.wait(0.3)
                                fire(plan.weight[1], plan.weight[2])
                                Farm.weightSent = plan.id
                            end
                            if plan.once then
                                if not Farm.meditating then
                                    tool:Activate()
                                    Farm.meditating = true
                                end
                            elseif plan.click then
                                tool:Activate()
                                waitTime = 0.1
                            end
                        else
                            Farm.status = plan.label .. " (no " .. plan.tool .. " tool)"
                        end
                    end
                end
            end
        else
            Farm.status = "Off"
            Farm.trainKey = nil
            Live.trainKey = nil
        end
        task.wait(waitTime)
    end
end)

end)() end

do (function() -- (scoped: keeps these helpers out of the top-level local limit)
-- Spot mode targets: the nearest NPC, plus the nearest one on the OTHER side of
-- you (e.g. the t8 spot sits between area 7 and area 8 groups).
-- Where to "hold the mouse" in each area, like a macro spamming R at one spot: the middle of
-- the area's spawn points (from the game's MonsterSpawns), or a set point where the spot was
-- picked to line the spawns up (area 9: aim at the far spawn, the near one is on the way).
local NPC_AIM = {
    [9] = V3(-2227, 245, -1907),
}
local aimCache = {}
local function areaAim(area)
    if NPC_AIM[area] then return NPC_AIM[area] end
    if aimCache[area] then return aimCache[area] end
    local folder = MonsterSpawnsFolder:FindFirstChild(tostring(area))
    if not folder then return nil end
    local sum, n, centre = Vector3.zero, 0, nil
    for _, d in ipairs(folder:GetDescendants()) do
        if d:IsA("BasePart") then
            if d.Name == "CenterPart" then centre = d.Position else sum += d.Position; n += 1 end
        end
    end
    aimCache[area] = n > 0 and sum / n or centre
    return aimCache[area]
end

-- how far an NPC is from the line of fire (spot -> aim, carried on to full range)
local function offLine(spot, aim, p)
    local dir = aim - spot
    dir = Vector3.new(dir.X, 0, dir.Z)
    if dir.Magnitude < 1 then return (p - aim).Magnitude end
    dir = dir.Unit
    local rel = Vector3.new(p.X - spot.X, 0, p.Z - spot.Z)
    local along = math.clamp(rel:Dot(dir), 0, FIREBALL_RANGE)
    return (rel - dir * along).Magnitude
end

local function spotTargets(fromPos)
    local list = {}
    for _, m in ipairs(MonstersFolder:GetChildren()) do
        if m:IsA("Model") then
            local alive, r = npcAlive(m)
            if alive then
                local d = (r.Position - fromPos).Magnitude
                if d <= FIREBALL_RANGE then table.insert(list, { m = m, r = r, d = d }) end
            end
        end
    end
    table.sort(list, function(a, b) return a.d < b.d end)
    local picked = {}
    if list[1] then
        table.insert(picked, list[1])
        local flat = Vector3.new(1, 0, 1)
        local dir1 = ((list[1].r.Position - fromPos) * flat)
        dir1 = dir1.Magnitude > 0 and dir1.Unit or Vector3.zero
        for i = 2, #list do
            local dir = ((list[i].r.Position - fromPos) * flat)
            if dir.Magnitude > 0 and dir.Unit:Dot(dir1) < 0.3 then
                table.insert(picked, list[i])
                break
            end
        end
    end
    return picked
end

-- Holds you still WITHOUT anchoring. An anchored root stops sending its position to
-- the server, so the server thought you were somewhere else and fireballs spawned there.
local function setHold(root, on)
    if not root then return end
    local bv = root:FindFirstChild("SPTSHold")
    if on and not bv then
        bv = Instance.new("BodyVelocity")
        bv.Name = "SPTSHold"
        bv.MaxForce = Vector3.new(1e9, 1e9, 1e9)
        bv.P = 1e5
        bv.Velocity = Vector3.zero
        bv.Parent = root
    elseif not on and bv then
        bv:Destroy()
    end
end

-- Fire the enabled skills at a target position (same commands the game's own keys send)
local function attackAt(pos)
    local fired = false
    if S.keyR then fired = Skills.sphere(pos) end
    if S.skBullet then Skills.bullet(pos) end
    if S.keyC or S.keyF or S.skPunch then pressKeys() end
    return fired
end

-- Soul Attack on NPCs, like holding the key: start on the nearest NPC in reach, keep it going
-- (facing it) until it dies or leaves reach, then let go. Reach is the game's: PP / 10,000
-- studs, at most 500. Needs main quest 12.
task.spawn(function()
    local active = nil
    local function stop()
        if active then
            fire("Skill_SoulAttack_End")
            active = nil
        end
        Live.soulStatus = nil
    end
    while not S.Unloaded do
        task.wait(0.2)
        local d = plrData()
        local root = getRoot()
        local qn = d and d.QuestData and d.QuestData.MainQuest and d.QuestData.MainQuest.No or 0
        if not (S.skSoul and S.npcArea and root and qn >= 12 and not S.questBusy) then
            stop()
            continue
        end
        local reach = math.min(500, (tonumber(d.PsychicPower) or 0) / 10000)
        if active then
            local alive, r = npcAlive(active.m)
            if not alive or (r.Position - root.Position).Magnitude > reach or os.clock() - active.t > 20 then
                stop()
            else
                -- the game turns you to face your soul-attack target every frame
                Live.soulStatus = string.format("Soul Attack on %s  ·  %dm", active.m.Name, math.floor((r.Position - root.Position).Magnitude))
                local look = Vector3.new(r.Position.X, root.Position.Y, r.Position.Z)
                if (look - root.Position).Magnitude > 1 then
                    root.CFrame = CFrame.lookAt(root.Position, look)
                end
            end
        else
            local cd = d.Inventory and d.Inventory.x2SkillSpeed and 0.5 or 1
            if os.clock() - (Farm.soulAt or 0) >= cd then
                local best, bestD
                for _, m in ipairs(MonstersFolder:GetChildren()) do
                    local alive, r = npcAlive(m)
                    if alive then
                        local dd = (r.Position - root.Position).Magnitude
                        if dd <= reach and (not bestD or dd < bestD) then best, bestD = m, dd end
                    end
                end
                if best then
                    Farm.soulAt = os.clock()
                    fire("Skill_SoulAttack_NPC", best.HumanoidRootPart)
                    active = { m = best, t = os.clock() }
                end
            end
        end
    end
    stop()
end)

-- Free FS while fighting NPCs: hold the dumbbell (heaviest your FS allows) and keep pumping it.
-- Leg weight goes on first, since putting a weight on puts your held tool away.
local npcBell = nil
local function npcDumbbell()
    if not (S.useDumbbell and Farm.hasTool and Farm.hasTool("Fist Training2")) then return end
    local tier = bestDumbbell()
    if not tier then return end
    local w = (S.jp or S.ws) and bestWeight()
    if w and Live.moveWeight ~= w and os.clock() - (Farm.legTry or 0) > 8 then
        Farm.legTry = os.clock()
        fire("EquipWeight_Request", w)
        Live.moveWeight = w
        npcBell = nil
        task.wait(0.4)
    end
    local tool, just = equipTool("Fist Training2")
    if not tool then return end
    if just or npcBell ~= tier then
        task.wait(0.3)
        fire("FistWeight_Request", tier)
        npcBell = tier
    end
    tool:Activate()
end

-- NPC autofarm
task.spawn(function()
    local anchoredBySpot = false
    local spotTurn = 0
    while not S.Unloaded do
        local area = S.npcArea
        local root = getRoot()
        if area and root and not S.questBusy then
            keepInvisible()
            local okB, errB = pcall(npcDumbbell)
            if not okB and not Farm.npcBellErr then Farm.npcBellErr = true; UI.log("[npc] dumbbell: " .. tostring(errB)) end
            if S.npcMode == "Melee" then
                Noclip.set("npcSpot", false)
                if anchoredBySpot then setHold(root, false); anchoredBySpot = false end
                local target = nearestNpc(root.Position, math.huge, area)
                if target then
                    Noclip.set("npcIdle", false)
                    npcStatusLbl:Set("Melee: " .. target.Name)
                    local _, troot = npcAlive(target)
                    repeat
                        root = getRoot()
                        if root and troot and troot.Parent then
                            root.Anchored = false
                            local np = troot.Position
                            local stand = np + Vector3.new(2, 0, 0)
                            root.CFrame = CFrame.lookAt(stand, Vector3.new(np.X, stand.Y, np.Z))
                            attackAt(np)
                            keepInvisible()
                            if os.clock() - (Farm.npcBellAt or 0) > 0.3 then
                                Farm.npcBellAt = os.clock()
                                task.spawn(pcall, npcDumbbell)
                            end
                        end
                        task.wait(0.05)
                    until not npcAlive(target) or S.npcArea ~= area or S.npcMode ~= "Melee" or S.Unloaded
                else
                    -- NPCs only spawn while a player is near their area, so go there first
                    local spot = NPC_SPOTS[area]
                    if spot and (root.Position - spot).Magnitude > 80 then
                        npcStatusLbl:Set("Going to area " .. area .. " so its NPCs spawn")
                        travelTo(CFrame.new(spot), S.farmSpeed)
                    else
                        npcStatusLbl:Set("Waiting for area " .. area .. " to respawn")
                    end
                    Noclip.set("npcIdle", true)
                    -- hold still while waiting (noclip alone would let you fall through the floor)
                    root = getRoot()
                    if root then
                        setHold(root, true)
                        anchoredBySpot = true
                    end
                end
            else
                Noclip.set("npcIdle", false)
                local spot = NPC_SPOTS[area]
                if spot then
                    Noclip.set("npcSpot", true)
                    local aim = areaAim(area)
                    -- always facing the aim point, like someone parked with the mouse on one spot
                    local face = aim and CFrame.lookAt(spot, Vector3.new(aim.X, spot.Y, aim.Z)) or CFrame.new(spot)
                    if (root.Position - spot).Magnitude > 4 or (aim and root.CFrame.LookVector:Dot(face.LookVector) < 0.98) then
                        root.CFrame = face
                    end
                    root.Anchored = false
                    root.AssemblyLinearVelocity = Vector3.zero
                    setHold(root, true)
                    anchoredBySpot = true
                    local targets = spotTargets(spot)
                    -- macro style: keep firing at the one aim point while any NPC is on (or near)
                    -- that line of fire; only turn to aim at an NPC when none is
                    local onLine, nearest = 0, nil
                    if aim then
                        for _, m in ipairs(MonstersFolder:GetChildren()) do
                            local alive, r = npcAlive(m)
                            if alive and (r.Position - spot).Magnitude <= FIREBALL_RANGE then
                                local off = offLine(spot, aim, r.Position)
                                if off <= 30 then onLine += 1 end
                                if not nearest or (r.Position - spot).Magnitude < nearest.d then
                                    nearest = { m = m, r = r, d = (r.Position - spot).Magnitude }
                                end
                            end
                        end
                    end
                    if aim and (onLine > 0 or (nearest and not S.npcReaim)) then
                        attackAt(aim)
                        npcStatusLbl:Set(string.format("Spamming R at the spawn  ·  %d NPC%s in line", onLine, onLine == 1 and "" or "s"))
                    elseif aim and nearest and S.npcReaim then
                        attackAt(nearest.r.Position)
                        npcStatusLbl:Set(string.format("Aimed at %s %dm (off the line)", nearest.m.Name, math.floor(nearest.d)))
                    elseif #targets > 0 then
                        local names = {}
                        -- one cast at a time like the real key; alternate sides when there are two groups
                        spotTurn = spotTurn % #targets + 1
                        if not attackAt(targets[spotTurn].r.Position) then
                            spotTurn = spotTurn - 1
                        end
                        for _, t in ipairs(targets) do
                            table.insert(names, string.format("%s %dm", t.m.Name, math.floor(t.d)))
                        end
                        npcStatusLbl:Set("Fireball: " .. table.concat(names, ", "))
                    elseif (S.fbSpam or 0) > 0 then
                        -- nothing up: fire at the area's spawn points anyway, more often the higher
                        -- the slider (100% = every time the skill is ready)
                        local every = 3 * (1 - S.fbSpam / 100)
                        if os.clock() - (Farm.fbSpamAt or 0) >= every then
                            local pts = {}
                            for _, c in ipairs(getSpawnCenters()) do
                                if c[1] == area and (c[2] - spot).Magnitude <= FIREBALL_RANGE then table.insert(pts, c[2]) end
                            end
                            local aimAt = areaAim(area) or (#pts > 0 and pts[math.random(#pts)])
                            if aimAt and attackAt(aimAt) then Farm.fbSpamAt = os.clock() end
                        end
                        npcStatusLbl:Set(string.format("No NPC up - fireballing spawns (%d%%)", S.fbSpam))
                    else
                        npcStatusLbl:Set("No NPC within " .. FIREBALL_RANGE .. " studs")
                    end
                end
            end
        else
            if Noclip.reasons.npcIdle or Noclip.reasons.npcSpot then
                Noclip.set("npcIdle", false)
                Noclip.set("npcSpot", false)
            end
            if anchoredBySpot then
                setHold(root, false)
                anchoredBySpot = false
            end
            npcStatusLbl:Set("Not farming")
        end
        task.wait(0.1)
    end
end)

end)() end

do (function() -- (scoped: keeps these helpers out of the top-level local limit)
-- Auto quests
------------------------------------------------------------------------
local SATH_POS = V3(487, 250, 895)

local function questFrames(frameName)
    local pg = player:FindFirstChild("PlayerGui")
    local sg = pg and pg:FindFirstChild("ScreenGui")
    local qf = sg and sg:FindFirstChild(frameName)
    local list = {}
    if not qf then return list end
    -- some quest frames (weekly) keep a second set of pages inside a "GUI" folder
    for _, holder in ipairs({ qf, qf:FindFirstChild("GUI") }) do
        for _, f in ipairs(holder:GetChildren()) do
            if string.match(f.Name, "^MaxFrame%d+$") then table.insert(list, f) end
        end
    end
    return list
end

-- "1B / 1B" -> true when done. Returns nil if the frame has no readable progress.
local function questDone(frame)
    local prog = frame:FindFirstChild("ProgTxt")
    if not (prog and prog:IsA("TextLabel")) then return nil end
    local a, b = string.match(prog.Text, "^(.-)/(.*)$")
    local cur, max = parseStat(a), parseStat(b)
    if not cur or not max then return nil end
    return cur >= max
end

-- Presses a GUI button from code, without the window needing focus or the button being on screen.
-- Firing the game's own click handler can drop the calling thread's permissions (that caused the
-- "lacking capability Plugin" error when the script next touched its own UI), so every click runs
-- in a throwaway thread and our identity is restored afterwards.
local getIdentity = getthreadidentity or get_thread_identity or (syn and syn.get_thread_identity)
local setIdentity = setthreadidentity or set_thread_identity or (syn and syn.set_thread_identity)
local myIdentity = getIdentity and select(2, pcall(getIdentity)) or nil
local function restoreIdentity()
    if setIdentity and type(myIdentity) == "number" then pcall(setIdentity, myIdentity) end
end

local function clickButton(btn)
    local fired = false
    task.spawn(function()
        for _, sigName in ipairs({ "MouseButton1Click", "Activated", "MouseButton1Down", "MouseButton1Up" }) do
            local ok, sig = pcall(function() return btn[sigName] end)
            if ok and sig then
                if type(getconnections) == "function" then
                    local conns = {}
                    pcall(function() conns = getconnections(sig) end)
                    for _, conn in ipairs(conns) do
                        fired = true
                        pcall(function()
                            if conn.Fire then conn:Fire() elseif conn.Function then conn.Function() end
                        end)
                    end
                elseif type(firesignal) == "function" then
                    fired = true
                    pcall(firesignal, sig)
                end
            end
            if fired then break end
        end
    end)
    restoreIdentity()
    return fired
end

UI.clickButton = clickButton

-- Ready when ProgTxt says "x / y" with x >= y, or when the quest's bar turns the "claimable" green.
local READY_GREEN = Color3.fromRGB(194, 255, 123)
local function isReadyGreen(obj)
    if not obj:IsA("GuiObject") then return false end
    local c = obj.BackgroundColor3
    return math.abs(c.R - READY_GREEN.R) < 0.02 and math.abs(c.G - READY_GREEN.G) < 0.02
        and math.abs(c.B - READY_GREEN.B) < 0.02
end
local function questReady(frame)
    if questDone(frame) then return true end
    if isReadyGreen(frame) then return true end
    for _, child in ipairs(frame:GetChildren()) do
        if isReadyGreen(child) then return true end
    end
    return false
end

-- Snapshot of everything visible about a quest page, so we can tell whether a click did anything
local function questState(frame)
    local parts = {}
    for _, n in ipairs({ "QuestTxt", "ProgTxt", "RewardTxt" }) do
        local o = frame:FindFirstChild(n)
        table.insert(parts, o and o:IsA("TextLabel") and o.Text or "")
    end
    local btn = frame:FindFirstChild("ClaimBtn")
    if btn and btn:IsA("GuiObject") then
        table.insert(parts, tostring(btn.Visible))
        table.insert(parts, btn:IsA("TextButton") and btn.Text or "")
        table.insert(parts, tostring(btn.BackgroundColor3))
    end
    table.insert(parts, tostring(frame.Visible))
    for _, child in ipairs(frame:GetChildren()) do
        if child:IsA("GuiObject") then table.insert(parts, tostring(child.BackgroundColor3)) end
    end
    return table.concat(parts, "|")
end

-- VIP doubles quest rewards. Without it active, ask once (per session) before claiming any
-- quest; the answer sticks until you rejoin or your VIP state changes.
function Live.vipActive()
    local d = plrData()
    local v = d and d.Inventory and d.Inventory.Vip
    if type(v) == "table" and ((tonumber(v.TimeLeft) or 0) > 0 or v.HaveVip == true) then return true end
    -- the game also marks the quest headers "VIP x2" while it's on
    local sg = player.PlayerGui:FindFirstChild("ScreenGui")
    for _, n in ipairs({ "MainQuestFrame", "DailyQuestFrame", "WeeklyQuestFrame", "SpecialQuestFrame" }) do
        local h = sg and sg:FindFirstChild(n) and sg[n]:FindFirstChild("HeaderTxt1")
        if h and h:IsA("TextLabel") and string.find(h.Text, "VIP x2", 1, true) then return true end
    end
    return false
end
local vipAnswer, vipAsking, vipWas = nil, false, nil
function Live.okToClaim()
    local vip = Live.vipActive()
    if vip ~= vipWas then vipWas, vipAnswer = vip, nil end -- VIP started/ended: ask again later
    if vip then return true end
    if vipAnswer ~= nil then return vipAnswer end
    if vipAsking then return false end
    vipAsking = true
    local shade = create("TextButton", {
        Size = UDim2.fromScale(1, 1), BackgroundColor3 = Color3.new(0, 0, 0), BackgroundTransparency = 0.45,
        Text = "", AutoButtonColor = false, ZIndex = 60, Parent = gui,
    })
    local box = create("Frame", {
        AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromOffset(380, 150),
        BackgroundColor3 = THEME.bg, ZIndex = 61, Parent = shade,
    }, { corner(14) })
    local st = stroke(THEME.accent, 0.2, 1.5)
    st.Parent = box
    text(box, { Position = UDim2.fromOffset(18, 14), Size = UDim2.new(1, -36, 0, 22), TextSize = 17, Font = Enum.Font.GothamBold,
        Text = "Claim quests without VIP?", ZIndex = 62 })
    text(box, { Position = UDim2.fromOffset(18, 42), Size = UDim2.new(1, -36, 0, 40), TextSize = 12, TextColor3 = THEME.sub,
        TextWrapped = true, TextYAlignment = Enum.TextYAlignment.Top, ZIndex = 62,
        Text = "VIP isn't active, so quest rewards won't be doubled. Claim anyway, or hold them until you have VIP?" })
    local function btn(label, x, primary, answer)
        local b = create("TextButton", {
            Position = UDim2.new(x, x == 0 and 18 or 6, 1, -50), Size = UDim2.new(0.5, -24, 0, 34),
            BackgroundColor3 = primary and THEME.accent or THEME.item, Text = label, Font = Enum.Font.GothamBold,
            TextSize = 13, TextColor3 = primary and THEME.bg or THEME.text, ZIndex = 62, Parent = box,
        }, { corner(10) })
        b.MouseButton1Click:Connect(function()
            vipAnswer, vipAsking = answer, false
            UI.log("[quests] no VIP: " .. (answer and "claiming anyway" or "holding quests until VIP"))
            shade:Destroy()
        end)
    end
    btn("Hold until VIP", 0, true, false)
    btn("Claim anyway", 0.5, false, true)
    return false
end

-- A page we already clicked is skipped until its state changes (claimed, new quest, daily reset...)
local skipState = {}
-- Daily / weekly quests straight from the game's data: a quest is ready when its progress has
-- reached its target and it isn't claimed yet; claimed with the same message the Claim button sends.
local LIST_KIND = { DailyQuestFrame = { "DailyQuest", "DLQ" }, WeeklyQuestFrame = { "WeeklyQuest", "WLQ" } }
local function readyListQuests(frameName)
    local k = LIST_KIND[frameName]
    local cds, d = Live.gameData(), plrData()
    local info = cds and cds.DailyandWeekliQuest_INFO
    local qd = d and d.QuestData and d.QuestData[k and k[1] or ""]
    if not (k and type(info) == "table" and type(qd) == "table") then return nil end
    local ready = {}
    for _, cat in pairs(info) do
        for i2, q in pairs(type(cat) == "table" and cat[k[1]] or {}) do
            local st = qd[i2]
            if type(st) == "table" and st.Claim == false and type(q) == "table"
                and (tonumber(st.Progress) or 0) >= (tonumber(q.req) or math.huge) then
                table.insert(ready, { id = i2, title = q.title, st = st })
            end
        end
    end
    return ready
end
Live.readyListQuests = readyListQuests
local function claimListQuests(frameName, label)
    local ready = readyListQuests(frameName)
    if ready then
        for _, r in ipairs(ready) do
            fire(LIST_KIND[frameName][2], r.id, "Claim")
            r.st.Claim = true -- the game's own button marks it the same way
            UI.log(string.format("[quests] claimed %s quest %s%s", label, tostring(r.id), r.title and (" (" .. r.title .. ")") or ""))
            task.wait(0.4)
        end
        if #ready > 0 then
            UI.notify(string.format("Claimed %d %s quest%s", #ready, label, #ready == 1 and "" or "s"))
        end
        return
    end
    -- no data yet: fall back to pressing the buttons
    local tried = {}
    for _, f in ipairs(questFrames(frameName)) do
        local btn = f:FindFirstChild("ClaimBtn")
        local key = frameName .. f.Name
        local state = questState(f)
        if btn and btn:IsA("GuiObject") and btn.Visible and skipState[key] ~= state and questReady(f) then
            if clickButton(btn) then
                table.insert(tried, { f = f, key = key, before = state })
            end
        end
    end
    if #tried == 0 then return end
    task.wait(1.5) -- give the server time to answer
    local claimed = 0
    for _, t in ipairs(tried) do
        local after = questState(t.f)
        if after ~= t.before then claimed = claimed + 1 end
        -- either way, don't click this page again until it changes
        skipState[t.key] = after
    end
    if claimed > 0 then
        UI.notify(string.format("Claimed %d %s quest%s", claimed, label, claimed == 1 and "" or "s"))
    end
end

------------------------------------------------------------------------
-- Collection / Index rewards and selling duplicates
------------------------------------------------------------------------
local function menu(name)
    local pg = player:FindFirstChild("PlayerGui")
    local sg = pg and pg:FindFirstChild("ScreenGui")
    local mf = sg and sg:FindFirstChild("MenuFrame")
    return mf and mf:FindFirstChild(name)
end

-- click a button once per "look" of it, so the same unclaimable button isn't spammed
local clickedState = {}
local function clickOnce(key, btn, extra)
    local st = tostring(btn.Visible) .. "|" .. (btn:IsA("TextButton") and btn.Text or "") .. "|"
        .. tostring(btn.BackgroundColor3) .. "|" .. tostring(extra or "")
    if clickedState[key] == st then return false end
    clickedState[key] = st
    return clickButton(btn)
end

local function claimCollection()
    local sf = menu("CollectionFrame")
    sf = sf and sf:FindFirstChild("Container_SF")
    if not sf then return end
    local n = 0
    for _, sect in ipairs({ "Aura_Frame", "Armor_Frame", "Wing_Frame" }) do
        local cont = sf:FindFirstChild(sect) and sf[sect]:FindFirstChild("Container")
        for _, e in ipairs(cont and cont:GetChildren() or {}) do
            local btn = e:FindFirstChild("ClaimBtn")
            -- the Claim button only appears on items whose reward is ready
            if btn and btn:IsA("GuiButton") and btn.Visible and clickOnce("col:" .. sect .. e.Name, btn) then
                n = n + 1
            end
        end
    end
    if n > 0 then UI.notify("Claimed " .. n .. " collection reward" .. (n == 1 and "" or "s")) end
end

local function claimIndex()
    local sf = menu("IndexFrame")
    sf = sf and sf:FindFirstChild("Container_SF")
    if not sf then return end
    local n = 0
    for _, e in ipairs(sf:GetChildren()) do
        local rf = e:FindFirstChild("Reward_Frame")
        local btn = rf and rf:FindFirstChild("ClaimBtn")
        local header = e:FindFirstChild("Header_Txt")
        -- "Unknown" = NPC not discovered yet, nothing to claim
        local known = header and header:IsA("TextLabel") and header.Text ~= "Unknown"
        if btn and btn:IsA("GuiButton") and btn.Visible and known
            and clickOnce("idx:" .. e.Name, btn, rf:FindFirstChild("Reward_Txt") and rf.Reward_Txt.Text) then
            n = n + 1
        end
    end
    if n > 0 then UI.notify("Tried claiming " .. n .. " NPC index reward" .. (n == 1 and "" or "s")) end
end

-- presses the inventory's own "Equip Best" button
local lastEquipBest = -math.huge
local function equipBest()
    if os.clock() - lastEquipBest < 30 then return end
    local inv = menu("InventoryFrame")
    local tsf = inv and inv:FindFirstChild("TotalStatFrame")
    local btn = tsf and tsf:FindFirstChild("EquipBest_Btn")
    if btn and btn:IsA("GuiButton") then
        lastEquipBest = os.clock()
        clickButton(btn)
    end
end

-- Main quest goes to Sathopian; the special quest to the Frost Wraith (same talk, own NPC)
local QUEST_NPCS = {
    MainQuestFrame = { pos = SATH_POS, npc = "Sath", who = "Sath", what = "Main quest" },
    SpecialQuestFrame = { pos = V3(-131, 250, 535), npc = "FrostWraith", who = "the Frost Wraith", what = "Special quest" },
}
local lastSath = {}
local function claimMainQuest(frameName)
    frameName = frameName or "MainQuestFrame"
    local q = QUEST_NPCS[frameName]
    local frames = questFrames(frameName)
    if #frames == 0 then return end
    -- The frame keeps old/unused pages (e.g. a hidden "0 / 100"), so: a page counts as finished when
    -- its "Done" tag shows or its progress is full; pages still at 0 are treated as leftovers and ignored.
    local any = false
    for _, f in ipairs(frames) do
        local tag = f:FindFirstChild("ClaimBtn")
        local tagDone = tag and tag:IsA("GuiObject") and tag.Visible and tag:IsA("TextLabel") and tag.Text == "Done"
        local prog = f:FindFirstChild("ProgTxt")
        local a = prog and string.match(prog.Text, "^(.-)/")
        local cur = a and parseStat(a)
        if tagDone or questDone(f) then
            any = true
        elseif cur and cur > 0 then
            return -- a real task is still in progress
        end
    end
    if not any or os.clock() - (lastSath[frameName] or 0) < 20 then return end
    lastSath[frameName] = os.clock()

    local root = getRoot()
    if not root then return end
    S.questBusy = true
    questStatusLbl:Set("Quests: handing in to " .. q.who .. "...")
    while travelling do task.wait(0.1) end
    local back = root.CFrame
    Guide.clear()
    travelTo(CFrame.new(q.pos), S.farmSpeed)
    task.wait(0.5)
    fire("QuestTalkStart")
    task.wait(0.6)
    fire("QuestTalkEnd", q.npc)
    task.wait(0.8)
    -- go back to where you were (the autofarms would also take you back on their own)
    if not S.farmOn and not S.npcArea then travelTo(back, S.farmSpeed) end
    S.questBusy = false
    UI.notify(q.what .. " handed in")
    UI.log("[quests] " .. q.what .. " handed in to " .. q.who)
end

task.spawn(function()
    while not S.Unloaded do
        local ok, err = pcall(function()
            -- only ask about VIP once there's actually something ready to claim
            local ready = false
            for frameName, on in pairs({ DailyQuestFrame = S.questDaily, WeeklyQuestFrame = S.questWeekly,
                MainQuestFrame = S.questMain, SpecialQuestFrame = S.questSpecial }) do
                if on and not ready then
                    local r = Live.readyListQuests(frameName)
                    if r then
                        ready = #r > 0
                    else
                        for _, f in ipairs(questFrames(frameName)) do
                            if questReady(f) then ready = true break end
                        end
                    end
                end
            end
            local okQ = ready and Live.okToClaim()
            if okQ and S.questDaily then claimListQuests("DailyQuestFrame", "daily") end
            if okQ and S.questWeekly then claimListQuests("WeeklyQuestFrame", "weekly") end
            if okQ and S.questMain then claimMainQuest("MainQuestFrame") end
            if okQ and S.questSpecial then claimMainQuest("SpecialQuestFrame") end
            if S.claimCollection then claimCollection() end
            if S.claimIndex then claimIndex() end
            if S.equipBest then equipBest() end
        end)
        restoreIdentity()
        S.questBusy = false
        if not ok then
            UI.log("[quests] error: " .. tostring(err))
            pcall(function() questStatusLbl:Set("Quests: error - " .. tostring(err)) end)
        end
        if ok and not S.questBusy then
            local canClick = type(getconnections) == "function" or type(firesignal) == "function"
            questStatusLbl:Set(canClick and "Quests: watching" or "Quests: executor can't click buttons")
        end
        task.wait(3)
    end
end)

end)() end

do (function() -- (scoped) shard goal, pack opening, presence hunt
    local lastOpen = 0
    local lastBuy = 0
    task.spawn(function()
        while not S.Unloaded do
            local ok, err = pcall(function()
                -- the game fills in pack lists over time, so rescan every 10s
                if #Packs.names == 0 or os.clock() - (Packs.lastScan or 0) > 10 then
                    Packs.lastScan = os.clock()
                    Packs.scan()
                end
                local shards = Packs.shards()
                shardStatusLbl:Set("Shards: <b>" .. formatNum(shards) .. "</b>"
                    .. (S.shardGoal ~= "Off" and ("  /  goal " .. S.shardGoal) or ""))

                -- 1) shard goal: stop farming NPCs once reached
                local goal = S.shardGoal ~= "Off" and parseStat(S.shardGoal) or nil
                if goal and shards and shards >= goal and S.npcArea then
                    setNpcArea(nil)
                    UI.notify("Shard goal reached (" .. formatNum(shards) .. ") - NPC farm stopped")
                end

                local keep = (S.keepShards and S.keepShards ~= "" and S.keepShards ~= "Off") and parseStat(S.keepShards) or 0
                local amount = S.openAmount or 1

                -- 2) presence hunt (overrides the pack choice)
                local want = S.presenceGoal
                local huntPack = nil
                if want ~= "Off" then
                    local name = string.gsub(want, " %(shop%)$", "")
                    local pack = Packs.presenceToPack[name]
                    local shop = Packs.shop[name]
                    if Packs.owns(name) then
                        presenceInfoLbl:Set(name .. " owned!")
                        if S.hunt then
                            S.hunt = false
                            if Flags.hunt then Flags.hunt:Set(false) end
                            UI.notify("You got " .. name .. "! Hunt stopped")
                        end
                    elseif pack then
                        local chance = "?"
                        for _, pr in ipairs(pack.presences) do
                            if pr.name == name then chance = pr.chance end
                        end
                        presenceInfoLbl:Set(string.format("Pack %d  |  %s each  |  %s chance", pack.id, formatNum(pack.cost), chance))
                        if S.hunt then huntPack = pack end
                    elseif shop then
                        presenceInfoLbl:Set(string.format("Shop  |  %s shards", formatNum(shop.price)))
                        if S.hunt and shop.price and shards and shards - keep >= shop.price and os.clock() - lastBuy > 5 then
                            lastBuy = os.clock()
                            if UI.clickButton then UI.clickButton(shop.button) end
                            UI.notify("Trying to buy " .. name .. " from the shop")
                        end
                    else
                        presenceInfoLbl:Set("Can't find " .. name .. " - try Rescan")
                    end
                else
                    presenceInfoLbl:Set("")
                end

                -- 3) open packs: the hunted presence's pack, or the chosen pack
                local pack = huntPack or (S.autoOpen and Packs.list[S.openPack]) or nil
                local info = Packs.list[S.openPack]
                packInfoLbl:Set(info and string.format("Pack %d costs %s (x%d = %s)", info.id, formatNum(info.cost), amount,
                    formatNum((info.cost or 0) * amount)) or "")
                if pack and pack.cost and shards and shards - keep >= pack.cost * amount
                    and os.clock() - lastOpen > (amount == 1 and 0.6 or 1.5) then
                    lastOpen = os.clock()
                    Packs.open(pack.id, amount)
                end
            end)
            if not ok then
                UI.log("[shards] error: " .. tostring(err))
                pcall(function() presenceInfoLbl:Set("Error: " .. tostring(err)) end)
            end
            task.wait(0.3)
        end
    end)
end)() end

-- UI refresh (stats, locks, status)
task.spawn(function()
    local NAMES = { FS = "Fist Strength", BT = "Body Toughness", PP = "Psychic Power" }
    local lastThumbRetry = 0
    while not S.Unloaded do
        -- previews for areas that weren't loaded yet (far away / streamed out): retry every 5s
        local myRoot = getRoot()
        for plr, h in pairs(playerCards) do
            local r = plr.Character and plr.Character:FindFirstChild("HumanoidRootPart")
            if r and myRoot then
                h:SetSub(string.format("@%s  |  %d studs away", plr.Name, math.floor((r.Position - myRoot.Position).Magnitude)))
            else
                h:SetSub("@" .. plr.Name .. "  |  not loaded")
            end
        end
        if os.clock() - lastThumbRetry > 5 then
            lastThumbRetry = os.clock()
            pcall(refreshRequirements)
            for plr, h in pairs(playerCards) do
                if not h.loaded and plr.Character then h:SetThumb(plr.Character, true) end
            end
            for _, cat in ipairs(TRAINING) do
                for _, area in ipairs(cat.areas) do
                    if area.thumb and area.handle and not area.handle.loaded then
                        area.handle:SetThumb(area.handle.thumbSrc or area.thumb)
                    end
                end
            end
        end
        local stats = {}
        local viewing = Live.viewing
        for key, lbl in pairs(statLabels) do
            stats[key] = readStat(key)
            local shown = stats[key]
            if viewing then shown = tonumber(viewing.now and viewing.now[key]) end
            lbl:Set(key .. " " .. formatFull(shown))
        end
        local total = 0
        for _, k in ipairs({ "FS", "BT", "PP", "MS", "JF" }) do
            total = total + ((viewing and tonumber(viewing.now and viewing.now[k])) or (not viewing and stats[k]) or 0)
        end
        tpChip:Set("TP " .. formatFull(total))
        for n, h in pairs(npcButtons) do
            local name, rec = npcAreaInfo(n)
            if name then
                if h.card.titleLabel.Text ~= name then h.card.titleLabel.Text = name end
                h:SetSub(string.format("Area %d  |  rec. %s TP%s", n, formatNum(rec),
                    n == 8 and "  (+ area 7)" or ""), rec and total >= rec and THEME.good or THEME.bad)
            end
        end
        for _, cat in ipairs(TRAINING) do
            local v = stats[cat.key]
            for _, area in ipairs(cat.areas) do
                if area.handle and area.req then
                    local unlocked = v and v >= area.req
                    area.handle:SetSub((area.mult and (area.mult .. "  ") or "") .. (area.req > 0 and ("needs " .. formatNum(area.req)) or "no requirement"),
                        unlocked and THEME.good or THEME.bad)
                end
            end
        end
        if ppHandle then
            local v = stats.PP
            local best = v and bestArea("PP", v)
            local nxt = v and nextArea("PP", v)
            ppHandle:SetSub(best and ("Best for you: " .. best.name .. (nxt and ("\nNext at " .. formatNum(nxt.req)) or ""))
                or "Needs 1M PP", best and THEME.good or THEME.bad)
        end
        if diedWeightLbl then
            diedWeightLbl:Set("Now: " .. Loadout.describe(Loadout.current))
        end
        local fkey = STAT_KEY_BY_NAME[S.farmStat]
        local eta
        if Farm.trainKey and S.farmOn then
            -- recalculated every 10s (or straight away when what you're training changes)
            if os.clock() - (Farm.etaAt or 0) >= 10 or Farm.etaKey ~= Farm.trainKey or not Farm.etaCache then
                Farm.etaAt, Farm.etaKey = os.clock(), Farm.trainKey
                Farm.etaCache = Farm.etaText(Farm.trainKey, stats[Farm.trainKey])
                if Farm.etaCache and string.find(Farm.etaCache, "measuring", 1, true) then Farm.etaAt = 0 end
            end
            eta = Farm.etaCache
        else
            Farm.etaCache = nil
        end
        if eta then
            farmNextLbl:Set(eta)
        else
            local nxt = stats[fkey] and nextArea(fkey, stats[fkey])
            farmNextLbl:Set(nxt and string.format("Next: %s %s", formatNum(nxt.req), fkey) or "")
        end
        farmStatusLbl:Set("Status: " .. Farm.status)
        if UI.questGoalLbl and UI.mainQuestStat then
            local q = UI.mainQuestStat()
            UI.questGoalLbl:Set(q and ("Quest needs: " .. q) or "Quest needs: no training task")
        end
        local logStatus = string.gsub(Farm.status, " %(%d+%%%)", "")
        if logStatus ~= Farm.lastLogged then
            Farm.lastLogged = logStatus
            UI.log("[farm] " .. logStatus)
        end
        task.wait(0.5)
    end
end)

-- Character binding
if player.Character then task.spawn(bindCharacter, player.Character) end
track(player.CharacterAdded:Connect(bindCharacter))

-- Movement weight: while passive JF or MS training is on, keep the heaviest weight your MS and
-- JF allow on (re-checked every 10s, so a newly unlocked weight is put on by itself)
task.spawn(function()
    while not S.Unloaded do
        -- The game puts your held tool away whenever a weight goes on, and a chain / dumbbell
        -- uses the same weight slot. So while the farm is training with one of those, the leg
        -- weight stays off (that fight took the chain off every 30s and sent the farm back).
        -- (while the farm is training it puts the leg weight on itself, before its tool)
        local farmWeight = S.farmOn and (Farm.planWeight or S.farmTrain)
        -- only while a farm (stats or NPCs) is running: not when you're just playing
        local farming = S.farmOn or S.npcArea ~= nil
        if farming and (S.jp or S.ws) and getRoot() and not farmWeight and not travelling then
            local w = bestWeight()
            local d = plrData()
            local now = d and tonumber(d.EquippedWeight) or Live.moveWeight
            if w and now ~= w then
                local char = player.Character
                local held = char and char:FindFirstChildOfClass("Tool")
                fire("EquipWeight_Request", w)
                Live.moveWeight = w -- the server confirms with EquipWeight_Handler
                UI.log("[weight] equipped movement weight " .. w)
                if held and S.farmOn then
                    -- put the farm's tool back and let it start training again
                    task.wait(0.4)
                    equipTool(held.Name)
                    Farm.arrived = false
                end
            end
        end
        task.wait(10)
    end
end)

-- Passive JF / MS / fireball spam
while not S.Unloaded do
    if S.jp then fire("Add_JF_Request") end
    if S.ws then fire("Add_MS_Request") end
    if S.rspam then
        local mouse = player:GetMouse()
        mouse.TargetFilter = player.Character
        Skills.sphere(mouse.Hit.Position)
    end
    task.wait(0.01)
end
