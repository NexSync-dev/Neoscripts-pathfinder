local world   = require("world")
local player  = require("player")
local threads = require("threads")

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
    local bos = luajava.newInstance("java.io.BufferedOutputStream", fos, 8192)
    for i = 1, #bytes do bos:write(bytes[i]) end
    bos:flush()
    bos:close()
end

local function readBytes(pathStr)
    local f = luajava.newInstance("java.io.File", pathStr)
    if not f:exists() then return nil end
    local fis = luajava.newInstance("java.io.FileInputStream", pathStr)
    local bis = luajava.newInstance("java.io.BufferedInputStream", fis, 8192)
    local bytes = {}
    local b = bis:read()
    while b ~= -1 do
        bytes[#bytes + 1] = b
        b = bis:read()
    end
    bis:close()
    return bytes
end

local CFG = {
    chunk_size      = 16,
    chunk_height    = 16,
    render_distance = 4,
    evict_distance  = 6,
    flush_interval  = 200,
    scan_rows_tick  = 8,
    scan_rows_fast  = 16,
    idle_threshold  = 0.01,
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
    ["block.minecraft.water"]                  = false,
    ["block.minecraft.lava"]                   = false,
    ["block.minecraft.ice"]                    = false,
    ["block.minecraft.frosted_ice"]            = false,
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
    ["block.minecraft.powder_snow"]            = false,
}

local function getWeight(block)
    if not block or block.is_air then return nil end
    local w = WEIGHTS[block.name]
    if w == false then return nil end
    if w ~= nil   then return w   end
    if block.is_liquid then return nil end
    if not block.is_solid then return nil end
    return 1
end

local CS = CFG.chunk_size
local CH = CFG.chunk_height

local function worldToChunk(x, y, z)
    return math.floor(x / CS), math.floor(y / CH), math.floor(z / CS)
end

local function chunkKey(cx, cy, cz) return cx .. "," .. cy .. "," .. cz end

local function nodeKey(lx, ly, lz)
    return lx * 256 + ly * 16 + lz
end

local function unpackNodeKey(nk)
    local lx = math.floor(nk / 256)
    local rem = nk % 256
    local ly = math.floor(rem / 16)
    local lz = rem % 16
    return lx, ly, lz
end

local function safeLocation(loc)
    return (loc or "unknown"):gsub("[^%w%-_]", "_")
end

local function locationFilePath(location)
    return CACHE_DIR .. safeLocation(location) .. ".bin"
end

local MAGIC    = { string.byte("N"), string.byte("M"), string.byte("A"), string.byte("P") }
local END_MARK = { 0xFF, 0xFF, 0xFF, 0xFF }

local function i32le(n)
    n = math.floor(n) % 0x100000000
    local b0 = n % 256
    local b1 = math.floor(n / 256) % 256
    local b2 = math.floor(n / 65536) % 256
    local b3 = math.floor(n / 16777216) % 256
    return { b0, b1, b2, b3 }
end

local function readI32(b, i)
    local n = b[i] + b[i+1]*256 + b[i+2]*65536 + b[i+3]*16777216
    if n >= 0x80000000 then n = n - 0x100000000 end
    return n
end

local function encodeAll(chunks)
    local out = {}
    for _, v in ipairs(MAGIC) do out[#out+1] = v end
    out[#out+1] = CFG.version
    out[#out+1] = 0

    for _, chunk in pairs(chunks) do
        local nodes = {}
        for nk, weight in pairs(chunk.nodes) do
            local lx, ly, lz = unpackNodeKey(nk)
            nodes[#nodes+1] = { lx=lx, ly=ly, lz=lz, weight=weight }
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

local flushThreadId   = nil
local flushInProgress = false

local function snapshotDirtyChunks()
    local snap = {}
    for k, chunk in pairs(hotChunks) do
        if chunk.dirty then
            local nodesCopy = {}
            for nk, w in pairs(chunk.nodes) do
                nodesCopy[nk] = w
            end
            snap[k] = { cx=chunk.cx, cy=chunk.cy, cz=chunk.cz, nodes=nodesCopy, dirty=false }
        end
    end
    return snap
end

local function flushMergedSync(location, dirtySnapshot)
    local path  = locationFilePath(location)
    local bytes = readBytes(path)

    local merged = {}
    if bytes then
        merged = decodeAll(bytes)
    end

    for k, chunk in pairs(dirtySnapshot) do
        merged[k] = chunk
    end

    mkdirs(CACHE_DIR)
    writeBytes(path, encodeAll(merged))
end

function pathcache.flush(location)
    if flushInProgress then return end

    local anyDirty = false
    for _, chunk in pairs(hotChunks) do
        if chunk.dirty then anyDirty = true ; break end
    end
    if not anyDirty then return end

    local snapshot = snapshotDirtyChunks()
    for _, chunk in pairs(hotChunks) do chunk.dirty = false end

    flushInProgress = true
    flushThreadId = threads.startThread(function()
        local ok, err = pcall(flushMergedSync, location, snapshot)
        if not ok then
            print("[pathcache] flush error: " .. tostring(err))
        end
        flushInProgress = false
    end)
end

function pathcache.flushSync(location)
    local anyDirty = false
    for _, chunk in pairs(hotChunks) do
        if chunk.dirty then anyDirty = true ; break end
    end
    if not anyDirty then return end

    local snapshot = snapshotDirtyChunks()
    for _, chunk in pairs(hotChunks) do chunk.dirty = false end

    local ok, err = pcall(flushMergedSync, location, snapshot)
    if not ok then
        print("[pathcache] flush error: " .. tostring(err))
    end
end

function pathcache.evict(location, pcx, pcy, pcz)
    -- Eviction permanently drops chunks from RAM and breaks long distance routing.
    -- Removed functionality so hotChunks grows cleanly for infinite map roaming.
end

local scanQueue = {}

local function stepScanJob(job, rowsThisTick)
    local chunk  = getOrCreateChunk(job.location, job.cx, job.cy, job.cz)
    local baseX  = job.cx * CS
    local baseY  = job.cy * CH
    local baseZ  = job.cz * CS
    local changed = false
    local endLX  = math.min(job.lx + rowsThisTick - 1, CS - 1)

    for lx = job.lx, endLX do
        for lz = 0, CS - 1 do
            for ly = 0, CH - 1 do
                local wx, wy, wz = baseX+lx, baseY+ly, baseZ+lz
                if not world.isBlockLoaded(wx, wy, wz) then goto cont end

                local block  = world.getBlockState(wx, wy, wz)
                local weight = getWeight(block)
                local nk     = nodeKey(lx, ly, lz)

                if weight then
                    local a1 = world.getBlock(wx, wy+1, wz)
                    local a2 = world.getBlock(wx, wy+2, wz)
                    local a1ok = a1 and (a1.is_air or not a1.is_solid)
                    local a2ok = a2 and (a2.is_air or not a2.is_solid)
                    local clear = a1ok and a2ok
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

function pathcache.findNearestNode(location, wx, wy, wz, radius)
    radius = radius or 3
    local best, bestDist = nil, math.huge
    for dx = -radius, radius do
        for dz = -radius, radius do
            for dy = -radius, radius do
                local nx, ny, nz = wx+dx, wy+dy, wz+dz
                local w = pathcache.getWeight(location, nx, ny, nz)
                if w then
                    local d = dx*dx + dy*dy*2 + dz*dz
                    if d < bestDist then
                        bestDist = d
                        best = {x=nx, y=ny, z=nz}
                    end
                end
            end
        end
    end
    return best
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

function pathcache.lineOfSight(location, x0, y0, z0, x1, y1, z1)
    local dx = math.abs(x1 - x0)
    local dy = math.abs(y1 - y0)
    local dz = math.abs(z1 - z0)
    local sx = (x0 < x1) and 1 or -1
    local sy = (y0 < y1) and 1 or -1
    local sz = (z0 < z1) and 1 or -1
    
    if dx >= dy and dx >= dz then
        local p1 = 2 * dy - dx
        local p2 = 2 * dz - dx
        while x0 ~= x1 do
            x0 = x0 + sx
            if p1 >= 0 then y0 = y0 + sy ; p1 = p1 - 2 * dx end
            if p2 >= 0 then z0 = z0 + sz ; p2 = p2 - 2 * dx end
            p1 = p1 + 2 * dy
            p2 = p2 + 2 * dz
            if not pathcache.getWeight(location, x0, y0, z0) then return false end
        end
    elseif dy >= dx and dy >= dz then
        local p1 = 2 * dx - dy
        local p2 = 2 * dz - dy
        while y0 ~= y1 do
            y0 = y0 + sy
            if p1 >= 0 then x0 = x0 + sx ; p1 = p1 - 2 * dy end
            if p2 >= 0 then z0 = z0 + sz ; p2 = p2 - 2 * dy end
            p1 = p1 + 2 * dx
            p2 = p2 + 2 * dz
            if not pathcache.getWeight(location, x0, y0, z0) then return false end
        end
    else
        local p1 = 2 * dy - dz
        local p2 = 2 * dx - dz
        while z0 ~= z1 do
            z0 = z0 + sz
            if p1 >= 0 then y0 = y0 + sy ; p1 = p1 - 2 * dz end
            if p2 >= 0 then x0 = x0 + sx ; p2 = p2 - 2 * dz end
            p1 = p1 + 2 * dy
            p2 = p2 + 2 * dx
            if not pathcache.getWeight(location, x0, y0, z0) then return false end
        end
    end
    return true
end

local flushTimer   = 0
local scannedSet   = {}
local rescanAge    = 600
local globalTick   = 0
local lastPos      = nil

function pathcache.tick()
    local location       = player.getRawLocation() or "unknown"
    local pos            = player.getPos()
    local pcx, pcy, pcz = worldToChunk(pos.x, pos.y, pos.z)

    ensureLocationLoaded(location)
    globalTick = globalTick + 1

    local velSq = 0
    if lastPos then
        local dx = pos.x - lastPos.x
        local dz = pos.z - lastPos.z
        velSq = dx*dx + dz*dz
    end
    lastPos = { x=pos.x, y=pos.y, z=pos.z }
    local rowsThisTick = velSq < CFG.idle_threshold and CFG.scan_rows_fast or CFG.scan_rows_tick

    if globalTick % 20 == 0 or #scanQueue == 0 then
        local rd = CFG.render_distance
        local pending = {}
        
        -- Retain existing jobs and recalculate their distances
        for i = 2, #scanQueue do
            local j = scanQueue[i]
            j.dist = (j.cx * CFG.chunk_size - pos.x)^2 + (j.cz * CFG.chunk_size - pos.z)^2
            pending[#pending+1] = j
        end
        for dx = -rd, rd do
            for dz = -rd, rd do
                for dy = -1, 1 do
                    local cx, cy, cz = pcx+dx, pcy+dy, pcz+dz
                    local k = chunkKey(cx, cy, cz)
                    if not scannedSet[k] or (globalTick - scannedSet[k]) > rescanAge then
                        local dist = dx*dx + dz*dz + dy*dy*4
                        pending[#pending+1] = {
                            cx=cx, cy=cy, cz=cz,
                            location=location, lx=0, dist=dist
                        }
                        scannedSet[k] = globalTick
                    end
                end
            end
        end
        table.sort(pending, function(a, b) return a.dist < b.dist end)
        
        local currentJob = scanQueue[1]
        scanQueue = {}
        if currentJob then scanQueue[1] = currentJob end
        
        for _, job in ipairs(pending) do
            scanQueue[#scanQueue+1] = job
        end
    end

    if #scanQueue > 0 then
        local ok, done = pcall(stepScanJob, scanQueue[1], rowsThisTick)
        if not ok or done then
            table.remove(scanQueue, 1)
        end
    end

    if flushThreadId and not threads.isAlive(flushThreadId) then
        flushThreadId   = nil
        flushInProgress = false
    end

    flushTimer = flushTimer + 1
    if flushTimer >= CFG.flush_interval then
        flushTimer = 0
        pathcache.flush(location)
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
    local a1ok   = a1 and (a1.is_air or not a1.is_solid)
    local a2ok   = a2 and (a2.is_air or not a2.is_solid)
    local clear  = a1ok and a2ok

    chunk.nodes[nk] = (weight and clear) and weight or nil
    chunk.dirty = true
end)

mkdirs(CACHE_DIR)

registerClientTick(pathcache.tick)

registerUnloadCallback(function()
    if flushThreadId and threads.isAlive(flushThreadId) then
        threads.joinThread(flushThreadId)
    end
    pathcache.flushSync(player.getRawLocation() or "unknown")
end)

return pathcache