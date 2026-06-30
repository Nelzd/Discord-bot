--!strict
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")
local HttpService = game:GetService("HttpService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Remotes = require(Shared.Net.Remotes)
local BuildingConfig = require(Shared.Config.BuildingConfig)
local PlotConfig = require(Shared.Config.PlotConfig)
local Guard = require(Shared.Util.Guard)
local RateLimiter = require(Shared.Util.RateLimiter)
local Logger = require(Shared.Util.Logger)

local TAG = "PlacementService"
local VALID_ROTATIONS = { [0] = true, [90] = true, [180] = true, [270] = true }

local PlacementService = {}
PlacementService._remotes = nil
PlacementService._data = nil
PlacementService._currency = nil
PlacementService._plots = nil
PlacementService._factory = nil
PlacementService._limiter = RateLimiter.new(1, 2)

function PlacementService:Init()
	self._remotes = Remotes.Server()
end

function PlacementService:Start()
	local SSS = ServerScriptService.BrainrotServer.Services
	self._data = require(SSS.DataService)
	self._currency = require(SSS.CurrencyService)
	self._plots = require(SSS.PlotService)
	self._factory = require(SSS.FactoryService)

	self._remotes.RequestPlace.OnServerEvent:Connect(function(player, buildingId, gridX, gridZ, rotation)
		self:_onRequestPlace(player, buildingId, gridX, gridZ, rotation)
	end)
end

local function isInteger(n: any): boolean
	return Guard.isFiniteNumber(n) and n == math.floor(n)
end

-- Validate then place. Fire-and-forget: every failure path returns silently (no client feedback
-- in Phase 1). Returns true only on a successful placement.
function PlacementService:_onRequestPlace(player: Player, buildingId, gridX, gridZ, rotation): boolean
	if not self._limiter:Allow(player) then
		return false
	end
	if not Guard.isString(buildingId) then
		return false
	end
	if not (isInteger(gridX) and isInteger(gridZ) and isInteger(rotation)) then
		return false
	end
	if not VALID_ROTATIONS[rotation] then
		return false
	end

	local data = self._data:GetData(player)
	if not data then
		return false
	end
	if not self._plots:GetPlot(player) then
		return false
	end

	local unlocked = false
	for _, id in ipairs(data.UnlockedBuildings) do
		if id == buildingId then
			unlocked = true
			break
		end
	end
	if not unlocked then
		return false
	end

	local def = BuildingConfig.Buildings[buildingId]
	local cost = BuildingConfig.BuildingCost[buildingId]
	if not def or cost == nil then
		return false
	end
	if data.Cash < cost then
		return false
	end

	-- Cell occupancy: Phase 1 footprints are a single 4-stud grid cell.
	for _, rec in ipairs(data.PlacedBuildings) do
		if rec.X == gridX and rec.Z == gridZ then
			return false
		end
	end

	-- Bounds: convert the grid cell to world space with the SAME mapping RenderBuilding uses,
	-- then test the cell center against the plot baseplate footprint.
	local origin = self._plots:GetPlotOrigin(player)
	if not origin then
		return false
	end
	local cellCenter = (origin * CFrame.new(gridX * PlotConfig.GridSize, 0, gridZ * PlotConfig.GridSize)).Position
	if not self._plots:IsInsidePlot(player, cellCenter) then
		return false
	end

	-- All checks passed — commit.
	self._currency:AddCash(player, -cost)
	local record = {
		Guid = HttpService:GenerateGUID(false),
		BuildingId = buildingId,
		X = gridX,
		Z = gridZ,
		Rotation = rotation,
	}
	table.insert(data.PlacedBuildings, record)
	self._plots:RenderBuilding(player, record)
	self._factory:OnBuildingPlaced(player, record)
	Logger.info(TAG, ("%s placed %s at (%d,%d) rot %d for $%d")
		:format(player.Name, buildingId, gridX, gridZ, rotation, cost))
	return true
end

return PlacementService
