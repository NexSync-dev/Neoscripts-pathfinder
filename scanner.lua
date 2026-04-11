local world  = require("world")
local player = require("player")

local pathcache = {}

local CACHE_DIR = "config/neoscripts/scripts/scan/cache/"

local function mkdirs(pathStr)
    local f = luajava.newInstance("java.io.File", pathStr)
    f:mkdirs()
end

local function writeBytes(pathStr, bytes)
    local parent = pathStr:match("^(.*)/[^/]+$")
    if parent then
        luajava.newInstance("java.io.File", parent):mkdirs()
    end
    local fos = luajava.newInstance("java.io.FileOutputStream", pathStr, false)
    for i = 1, #bytes do fos:write(bytes[i]) end
    fos:flush()
    fos:close()
end

local function readBytes(pathStr)
    local f = luajava.newInstance("java.io.File", pathStr)
    if not f:exists() then return nil end
    local fis   = luajava.newInstance("java.io.FileInputStream", pathStr)
    local bytes = {}
    local b     = fis:read()
    while b ~= -1 do
        bytes[#bytes + 1] = b
        b = fis:read()
    end
    fis:close()
    return bytes
end

local CFG = {
    chunk_size      = 16,
    chunk_height    = 16,
    render_distance = 4,
    evict_distance  = 6,
    flush_interval  = 200,
    scan_rows_tick  = 4,
    version         = 1,
}

local WEIGHTS = {
    ["block.minecraft.grass_block"]            = 1,
    ["block.minecraft.dirt"]                   = 1,
    ["block.minecraft.coarse_dirt"]            = 1,
    ["block.minecraft.podzol"]                 = 1,
    ["block.minecraft.stone"]                  = 1,
    ["block.minecraft.cobblestone"]            = 1,
    ["block.minecraft.mossy_cobblestone"]      = 1,
    ["block.minecraft.netherrack"]             = 1,
    ["block.minecraft.end_stone"]              = 1,
    ["block.minecraft.mycelium"]               = 1,
    ["block.minecraft.dirt_path"]              = 1,
    ["block.minecraft.packed_ice"]             = 1,
    ["block.minecraft.blue_ice"]               = 1,
    ["block.minecraft.sand"]                   = 2,
    ["block.minecraft.red_sand"]               = 2,
    ["block.minecraft.gravel"]                 = 2,
    ["block.minecraft.snow_block"]             = 2,
    ["block.minecraft.oak_slab"]               = 1,
    ["block.minecraft.stone_slab"]             = 1,
    ["block.minecraft.cobblestone_slab"]       = 1,
    ["block.minecraft.oak_stairs"]             = 2,
    ["block.minecraft.stone_stairs"]           = 2,
    ["block.minecraft.cobblestone_stairs"]     = 2,
    ["block.minecraft.white_carpet"]           = 1,
    ["block.minecraft.orange_carpet"]          = 1,
    ["block.minecraft.magenta_carpet"]         = 1,
    ["block.minecraft.light_blue_carpet"]      = 1,
    ["block.minecraft.yellow_carpet"]          = 1,
    ["block.minecraft.lime_carpet"]            = 1,
    ["block.minecraft.pink_carpet"]            = 1,
    ["block.minecraft.gray_carpet"]            = 1,
    ["block.minecraft.light_gray_carpet"]      = 1,
    ["block.minecraft.cyan_carpet"]            = 1,
    ["block.minecraft.purple_carpet"]          = 1,
    ["block.minecraft.blue_carpet"]            = 1,
    ["block.minecraft.brown_carpet"]           = 1,
    ["block.minecraft.green_carpet"]           = 1,
    ["block.minecraft.red_carpet"]             = 1,
    ["block.minecraft.black_carpet"]           = 1,
    ["block.minecraft.soul_sand"]              = 4,
    ["block.minecraft.soul_soil"]              = 4,
    ["block.minecraft.lily_pad"]               = 1,
    ["block.minecraft.oak_fence_gate"]         = 1,
    ["block.minecraft.spruce_fence_gate"]      = 1,
    ["block.minecraft.birch_fence_gate"]       = 1,
    ["block.minecraft.jungle_fence_gate"]      = 1,
    ["block.minecraft.acacia_fence_gate"]      = 1,
    ["block.minecraft.dark_oak_fence_gate"]    = 1,
    ["block.minecraft.water"]                  = 8,
    ["block.minecraft.lava"]                   = false,
    ["block.minecraft.oak_fence"]              = false,
    ["block.minecraft.spruce_fence"]           = false,
    ["block.minecraft.birch_fence"]            = false,
    ["block.minecraft.jungle_fence"]           = false,
    ["block.minecraft.acacia_fence"]           = false,
    ["block.minecraft.dark_oak_fence"]         = false,
    ["block.minecraft.nether_brick_fence"]     = false,
    ["block.minecraft.iron_bars"]              = false,
    ["block.minecraft.cobblestone_wall"]       = false,
    ["block.minecraft.mossy_cobblestone_wall"] = false,
    ["block.minecraft.cactus"]                 = false,
    ["block.minecraft.sweet_berry_bush"]       = false,
    ["block.minecraft.wither_rose"]            = false,
    ["block.minecraft.magma_block"]            = false,
}

local function getWeight(block)
    if not block or block.is_air then return nil end
    local w = WEIGHTS[block.name]
    if w == false then return nil end
    if w ~= nil   then return w   end
    if block.is_liquid    then return 8   end
    if not block.is_solid then return nil end
    return 1
end

local CS = CFG.chunk_size
local CH = CFG.chunk_height

local function worldToChunk(x, y, z)
    return math.floor(x / CS), math.floor(y / CH), math.floor(z / CS)
end

local function chunkKey(cx, cy, cz) return cx .. "," .. cy .. "," .. cz end
local function nodeKey(lx, ly, lz)  return lx .. "," .. ly .. "," .. lz end

local function safeLocation(loc)
    return (loc or "unknown"):gsub("[^%w%-_]", "_")
end

local function locationFilePath(location)
    return CACHE_DIR .. safeLocation(location) .. ".bin"
end

local MAGIC    = { string.byte("N"), string.byte("M"), string.byte("A"), string.byte("P") }
local END_MARK = { 0xFF, 0xFF, 0xFF, 0xFF }

local function i32le(n)
    n = math.floor(n) & 0xFFFFFFFF
    return { n&0xFF, (n>>8)&0xFF, (n>>16)&0xFF, (n>>24)&0xFF }
end

local function readI32(b, i)
    return b[i] | (b[i+1]<<8) | (b[i+2]<<16) | (b[i+3]<<24)
end

local function encodeAll(chunks)
    local out = {}
    for _, v in ipairs(MAGIC) do out[#out+1] = v end
    out[#out+1] = CFG.version
    out[#out+1] = 0

    for _, chunk in pairs(chunks) do
        local nodes = {}
        for nk, weight in pairs(chunk.nodes) do
            local lx, ly, lz = nk:match("(%d+),(%d+),(%d+)")
            nodes[#nodes+1] = { lx=tonumber(lx), ly=tonumber(ly), lz=tonumber(lz), weight=weight }
        end
        if #nodes == 0 then goto skipchunk end

        for _, v in ipairs(i32le(chunk.cx)) do out[#out+1] = v end
        for _, v in ipairs(i32le(chunk.cy)) do out[#out+1] = v end
        for _, v in ipairs(i32le(chunk.cz)) do out[#out+1] = v end
        for _, v in ipairs(i32le(#nodes))   do out[#out+1] = v end
        for _, n in ipairs(nodes) do
            out[#out+1] = n.lx
            out[#out+1] = n.ly
            out[#out+1] = n.lz
            out[#out+1] = math.min(n.weight, 255)
        end
        ::skipchunk::
    end

    for _, v in ipairs(END_MARK) do out[#out+1] = v end
    return out
end

local function decodeAll(bytes)
    local chunks = {}
    if #bytes < 6 then return chunks end

    if bytes[1]~=MAGIC[1] or bytes[2]~=MAGIC[2] or
       bytes[3]~=MAGIC[3] or bytes[4]~=MAGIC[4] then
        return chunks
    end
    if bytes[5] ~= CFG.version then return chunks end

    local i = 7
    while i + 3 <= #bytes do
        if bytes[i]==0xFF and bytes[i+1]==0xFF and
           bytes[i+2]==0xFF and bytes[i+3]==0xFF then break end
        if i + 15 > #bytes then break end

        local cx    = readI32(bytes, i) ; i = i + 4
        local cy    = readI32(bytes, i) ; i = i + 4
        local cz    = readI32(bytes, i) ; i = i + 4
        local count = readI32(bytes, i) ; i = i + 4

        local chunk = { cx=cx, cy=cy, cz=cz, nodes={}, dirty=false }
        for _ = 1, count do
            if i + 3 > #bytes then break end
            local lx = bytes[i] ; i = i + 1
            local ly = bytes[i] ; i = i + 1
            local lz = bytes[i] ; i = i + 1
            local w  = bytes[i] ; i = i + 1
            chunk.nodes[nodeKey(lx, ly, lz)] = w
        end

        chunks[chunkKey(cx, cy, cz)] = chunk
    end

    return chunks
end

local hotChunks       = {}
local loadedLocations = {}

local function ensureLocationLoaded(location)
    local sl = safeLocation(location)
    if loadedLocations[sl] then return end
    loadedLocations[sl] = true

    local bytes = readBytes(locationFilePath(location))
    if not bytes then return end

    local decoded = decodeAll(bytes)
    for k, chunk in pairs(decoded) do
        if not hotChunks[k] then hotChunks[k] = chunk end
    end
end

local function getOrCreateChunk(location, cx, cy, cz)
    ensureLocationLoaded(location)
    local k = chunkKey(cx, cy, cz)
    if not hotChunks[k] then
        hotChunks[k] = { cx=cx, cy=cy, cz=cz, nodes={}, dirty=false }
    end
    return hotChunks[k]
end

local function flushMerged(location)
    local path  = locationFilePath(location)
    local bytes = readBytes(path)

    local merged = {}
    if bytes then
        merged = decodeAll(bytes)
    end

    for k, chunk in pairs(hotChunks) do
        merged[k] = chunk
    end

    mkdirs(CACHE_DIR)
    writeBytes(path, encodeAll(merged))
end

function pathcache.flush(location)
    local anyDirty = false
    for _, chunk in pairs(hotChunks) do
        if chunk.dirty then anyDirty = true ; break end
    end
    if not anyDirty then return end

    local ok, err = pcall(flushMerged, location)
    if ok then
        for _, chunk in pairs(hotChunks) do chunk.dirty = false end
    else
        print("[pathcache] flush error: " .. tostring(err))
    end
end

function pathcache.evict(location, pcx, pcy, pcz)
    local dist    = CFG.evict_distance
    local evicted = false
    for k, chunk in pairs(hotChunks) do
        if math.abs(chunk.cx - pcx) > dist or math.abs(chunk.cz - pcz) > dist then
            hotChunks[k] = nil
            evicted = true
        end
    end
    if evicted then pathcache.flush(location) end
end


local scanQueue = {}

local function stepScanJob(job)
    local chunk  = getOrCreateChunk(job.location, job.cx, job.cy, job.cz)
    local baseX  = job.cx * CS
    local baseY  = job.cy * CH
    local baseZ  = job.cz * CS
    local changed = false
    local endLX  = math.min(job.lx + CFG.scan_rows_tick - 1, CS - 1)

    for lx = job.lx, endLX do
        for lz = 0, CS - 1 do
            for ly = 0, CH - 1 do
                local wx, wy, wz = baseX+lx, baseY+ly, baseZ+lz
                if not world.isBlockLoaded(wx, wy, wz) then goto cont end

                local block  = world.getBlockState(wx, wy, wz)
                local weight = getWeight(block)
                local nk     = nodeKey(lx, ly, lz)

                if weight then
                    local a1    = world.getBlock(wx, wy+1, wz)
                    local a2    = world.getBlock(wx, wy+2, wz)
                    local clear = (not a1 or a1.is_air or not a1.is_solid)
                               and (not a2 or a2.is_air or not a2.is_solid)
                    if clear then
                        if chunk.nodes[nk] ~= weight then
                            chunk.nodes[nk] = weight
                            changed = true
                        end
                    elseif chunk.nodes[nk] then
                        chunk.nodes[nk] = nil ; changed = true
                    end
                elseif chunk.nodes[nk] then
                    chunk.nodes[nk] = nil ; changed = true
                end

                ::cont::
            end
        end
    end

    if changed then chunk.dirty = true end

    job.lx = endLX + 1
    return job.lx >= CS
end

function pathcache.isChunkScanned(cx, cy, cz)
    return hotChunks[chunkKey(cx, cy, cz)] ~= nil
end

function pathcache.getWeight(location, wx, wy, wz)
    local cx, cy, cz = worldToChunk(wx, wy, wz)
    local chunk = hotChunks[chunkKey(cx, cy, cz)]
    if not chunk then return nil end
    local lx = wx - cx * CS
    local ly = wy - cy * CH
    local lz = wz - cz * CS
    return chunk.nodes[nodeKey(lx, ly, lz)]
end

function pathcache.getNeighbours(location, wx, wy, wz)
    local out = {}
    for dx = -1, 1 do
        for dz = -1, 1 do
            for dy = -1, 1 do
                local nx, ny, nz = wx+dx, wy+dy, wz+dz
                local w = pathcache.getWeight(location, nx, ny, nz)
                if w then out[#out+1] = { x=nx, y=ny, z=nz, weight=w } end
            end
        end
    end
    return out
end

local flushTimer   = 0
local scannedSet   = {}  -- chunkKey -> true so we don't re-queue already scanned chunks

function pathcache.tick()
    local location       = player.getRawLocation() or "unknown"
    local pos            = player.getPos()
    local pcx, pcy, pcz = worldToChunk(pos.x, pos.y, pos.z)

    ensureLocationLoaded(location)

    if #scanQueue == 0 then
        local rd = CFG.render_distance
        for dx = -rd, rd do
            for dz = -rd, rd do
                for dy = -1, 1 do
                    local cx, cy, cz = pcx+dx, pcy+dy, pcz+dz
                    local k = chunkKey(cx, cy, cz)
                    if not scannedSet[k] then
                        scanQueue[#scanQueue+1] = {
                            cx=cx, cy=cy, cz=cz,
                            location=location, lx=0
                        }
                        scannedSet[k] = true
                    end
                end
            end
        end
    end

    if #scanQueue > 0 then
        local ok, done = pcall(stepScanJob, scanQueue[1])
        if not ok or done then
            table.remove(scanQueue, 1)
        end
    end

    flushTimer = flushTimer + 1
    if flushTimer >= CFG.flush_interval then
        flushTimer = 0
        pathcache.flush(location)
        pathcache.evict(location, pcx, pcy, pcz)
    end
end

registerBlockUpdate(function(info)
    local bp = info.postion
    if not bp then return end

    local location   = player.getRawLocation() or "unknown"
    local cx, cy, cz = worldToChunk(bp.x, bp.y, bp.z)
    local chunk      = hotChunks[chunkKey(cx, cy, cz)]
    if not chunk then return end

    local lx = bp.x - cx * CS
    local ly = bp.y - cy * CH
    local lz = bp.z - cz * CS
    local nk = nodeKey(lx, ly, lz)

    local block  = world.getBlockState(bp.x, bp.y, bp.z)
    local weight = getWeight(block)
    local a1     = world.getBlock(bp.x, bp.y+1, bp.z)
    local a2     = world.getBlock(bp.x, bp.y+2, bp.z)
    local clear  = (not a1 or a1.is_air or not a1.is_solid)
               and (not a2 or a2.is_air or not a2.is_solid)

    chunk.nodes[nk] = (weight and clear) and weight or nil
    chunk.dirty = true
end)

mkdirs(CACHE_DIR)

registerClientTick(pathcache.tick)

registerUnloadCallback(function()
    pathcache.flush(player.getRawLocation() or "unknown")
end)

return pathcache
