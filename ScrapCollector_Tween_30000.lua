-- Toggleable Scrap Collector + Tween Movement
-- For authorized testing in an experience where you have permission.
-- Uses Shared.ItemDatabase.IsScrap() and Store ProximityPrompts.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")
local CoreGui = game:GetService("CoreGui")
local TweenService = game:GetService("TweenService")

local LocalPlayer = Players.LocalPlayer
if not LocalPlayer then
    warn("[Scrap Collector] LocalPlayer unavailable")
    return
end

-- Settings
local SCAN_INTERVAL = 0.6
local COLLECT_RADIUS = 30000
local MOVE_SPEED = 55             -- studs per second
local APPROACH_DISTANCE = 3       -- stop this far from the scrap
local ARRIVAL_TIMEOUT = 4         -- maximum wait for each movement
local ITEM_COOLDOWN = 3
local MAX_PROMPT_DISTANCE = 12

local ItemDatabase
local loaded, loadError = pcall(function()
    ItemDatabase = require(ReplicatedStorage:WaitForChild("Shared"):WaitForChild("ItemDatabase"))
end)
if not loaded or type(ItemDatabase) ~= "table" or type(ItemDatabase.IsScrap) ~= "function" then
    warn("[Scrap Collector] Could not load Shared.ItemDatabase:", loadError)
    return
end

local triggerPrompt = fireproximityprompt
if type(triggerPrompt) ~= "function" then
    warn("[Scrap Collector] fireproximityprompt() is unavailable in this executor")
    return
end

local function getCharacterParts()
    local character = LocalPlayer.Character
    if not character then return end
    local root = character:FindFirstChild("HumanoidRootPart")
    local humanoid = character:FindFirstChildOfClass("Humanoid")
    if root and humanoid and humanoid.Health > 0 then
        return character, root, humanoid
    end
end

local function isScrap(instance)
    if not instance or not (instance:IsA("Model") or instance:IsA("BasePart")) then
        return false
    end
    local ok, result = pcall(function()
        return ItemDatabase.IsScrap(instance)
    end)
    return ok and result == true
end

local function findScrapItem(prompt)
    local node = prompt.Parent
    local found = nil
    while node and node ~= Workspace do
        if isScrap(node) then
            found = node
        end
        node = node.Parent
    end
    return found
end

local function getPosition(instance)
    if instance:IsA("BasePart") then
        return instance.Position
    elseif instance:IsA("Model") then
        local part = instance.PrimaryPart or instance:FindFirstChildWhichIsA("BasePart", true)
        return part and part.Position or nil
    end
end

local function getName(item)
    local ok, value = pcall(function()
        return ItemDatabase.GetAttribute(item, "DisplayName")
    end)
    if ok and type(value) == "string" and value ~= "" then
        return value
    end
    return item.Name
end

-- Touch-friendly toggle panel
local guiParent
pcall(function()
    if type(gethui) == "function" then guiParent = gethui() end
end)
guiParent = guiParent or CoreGui

local gui = Instance.new("ScreenGui")
gui.Name = "ScrapCollectorTweenUI"
gui.ResetOnSpawn = false
gui.IgnoreGuiInset = true
local okParent = pcall(function() gui.Parent = guiParent end)
if not okParent then gui.Parent = LocalPlayer:WaitForChild("PlayerGui") end

local frame = Instance.new("Frame")
frame.Size = UDim2.fromOffset(245, 88)
frame.Position = UDim2.new(0, 14, 0.22, 0)
frame.BackgroundColor3 = Color3.fromRGB(27, 30, 38)
frame.BorderSizePixel = 0
frame.Parent = gui
Instance.new("UICorner", frame).CornerRadius = UDim.new(0, 10)

local title = Instance.new("TextLabel")
title.BackgroundTransparency = 1
title.Position = UDim2.fromOffset(10, 5)
title.Size = UDim2.new(1, -42, 0, 22)
title.Font = Enum.Font.GothamBold
title.Text = "SCRAP COLLECTOR"
title.TextColor3 = Color3.fromRGB(245, 245, 245)
title.TextSize = 14
title.TextXAlignment = Enum.TextXAlignment.Left
title.Parent = frame

local status = Instance.new("TextLabel")
status.BackgroundTransparency = 1
status.Position = UDim2.fromOffset(10, 29)
status.Size = UDim2.new(1, -20, 0, 18)
status.Font = Enum.Font.Gotham
status.Text = "OFF — press to start"
status.TextColor3 = Color3.fromRGB(190, 198, 210)
status.TextSize = 11
status.TextXAlignment = Enum.TextXAlignment.Left
status.Parent = frame

local toggle = Instance.new("TextButton")
toggle.Position = UDim2.fromOffset(10, 54)
toggle.Size = UDim2.new(1, -20, 0, 25)
toggle.BackgroundColor3 = Color3.fromRGB(130, 65, 65)
toggle.BorderSizePixel = 0
toggle.Font = Enum.Font.GothamBold
toggle.Text = "COLLECTOR: OFF"
toggle.TextColor3 = Color3.new(1, 1, 1)
toggle.TextSize = 12
toggle.Parent = frame
Instance.new("UICorner", toggle).CornerRadius = UDim.new(0, 6)

local closeButton = Instance.new("TextButton")
closeButton.Position = UDim2.new(1, -30, 0, 5)
closeButton.Size = UDim2.fromOffset(20, 20)
closeButton.BackgroundTransparency = 1
closeButton.Font = Enum.Font.GothamBold
closeButton.Text = "X"
closeButton.TextColor3 = Color3.fromRGB(220, 220, 225)
closeButton.TextSize = 13
closeButton.Parent = frame

local enabled = false -- OFF by default
local running = true
local activeTween = nil
local lastAttempt = setmetatable({}, { __mode = "k" })
local collectedCount = 0

local function stopMovement()
    if activeTween then
        pcall(function() activeTween:Cancel() end)
        activeTween = nil
    end
end

local function setEnabled(value)
    enabled = value
    if not enabled then
        stopMovement()
        toggle.Text = "COLLECTOR: OFF"
        toggle.BackgroundColor3 = Color3.fromRGB(130, 65, 65)
        status.Text = "Paused"
    else
        toggle.Text = "COLLECTOR: ON"
        toggle.BackgroundColor3 = Color3.fromRGB(55, 130, 85)
        status.Text = "Searching for nearest scrap..."
    end
end

toggle.Activated:Connect(function()
    setEnabled(not enabled)
end)

closeButton.Activated:Connect(function()
    running = false
    setEnabled(false)
    gui:Destroy()
end)

local function getCandidates(root)
    local byItem = {}
    local candidates = {}

    for _, obj in ipairs(Workspace:GetDescendants()) do
        if obj:IsA("ProximityPrompt") and obj.Enabled
            and string.lower(obj.ActionText or "") == "store" then
            local item = findScrapItem(obj)
            if item and not byItem[item] then
                local pos = getPosition(item)
                if pos then
                    local distance = (pos - root.Position).Magnitude
                    if distance <= COLLECT_RADIUS then
                        byItem[item] = true
                        table.insert(candidates, {
                            Item = item,
                            Prompt = obj,
                            Position = pos,
                            Distance = distance,
                        })
                    end
                end
            end
        end
    end

    table.sort(candidates, function(a, b)
        return a.Distance < b.Distance
    end) -- nearest scrap is always first
    return candidates
end

local function tweenToScrap(candidate)
    if not enabled or not running then return false end
    local character, root, humanoid = getCharacterParts()
    if not root then return false end
    if not candidate.Item.Parent or not candidate.Prompt.Parent then return false end

    local itemPosition = getPosition(candidate.Item)
    if not itemPosition then return false end

    -- Approach from the player's side so the character does not aim for the
    -- exact centre of the scrap model.
    local offset = root.Position - itemPosition
    local horizontal = Vector3.new(offset.X, 0, offset.Z)
    if horizontal.Magnitude < 0.05 then
        horizontal = Vector3.new(0, 0, 1)
    else
        horizontal = horizontal.Unit
    end

    local destination = itemPosition + horizontal * APPROACH_DISTANCE + Vector3.new(0, 0.5, 0)
    local distance = (destination - root.Position).Magnitude
    local duration = math.max(0.15, distance / MOVE_SPEED)
    activeTween = TweenService:Create(
        root,
        TweenInfo.new(duration, Enum.EasingStyle.Linear),
        { CFrame = CFrame.lookAt(destination, itemPosition) }
    )

    status.Text = "Moving to: " .. getName(candidate.Item)
    activeTween:Play()

    local started = os.clock()
    while enabled and running and activeTween and os.clock() - started < math.max(ARRIVAL_TIMEOUT, duration + 0.5) do
        if not candidate.Item.Parent or not root.Parent then
            stopMovement()
            return false
        end
        if (root.Position - destination).Magnitude <= 4 then
            break
        end
        task.wait(0.05)
    end

    local tween = activeTween
    if tween then
        pcall(function() tween:Cancel() end)
        activeTween = nil
    end

    if not enabled or not running then return false end
    if not candidate.Prompt.Parent or not candidate.Prompt.Enabled then return false end

    local promptPosition = candidate.Prompt.Parent:IsA("BasePart")
        and candidate.Prompt.Parent.Position or itemPosition
    if (root.Position - promptPosition).Magnitude <= MAX_PROMPT_DISTANCE then
        local ok = pcall(function()
            triggerPrompt(candidate.Prompt)
        end)
        if ok then
            collectedCount += 1
            status.Text = string.format("Store triggered: %s | %d", getName(candidate.Item), collectedCount)
            lastAttempt[candidate.Item] = os.clock()
            return true
        end
    else
        status.Text = "Couldn't reach prompt — trying again"
    end
    return false
end

while running and gui.Parent do
    if enabled then
        local _, root = getCharacterParts()
        if not root then
            status.Text = "Waiting for character..."
        else
            local candidates = getCandidates(root)
            local selected = nil
            for _, candidate in ipairs(candidates) do
                local last = lastAttempt[candidate.Item] or 0
                if os.clock() - last >= ITEM_COOLDOWN then
                    selected = candidate
                    break
                end
            end

            if selected then
                tweenToScrap(selected)
                task.wait(0.15)
            else
                status.Text = string.format("No nearby scrap | Stored prompts: %d", collectedCount)
                task.wait(SCAN_INTERVAL)
            end
        end
    else
        task.wait(0.15)
    end
end

stopMovement()
