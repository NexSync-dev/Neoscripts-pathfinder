local pathcache = require("libs/pathcache")
local tween     = require("libs/tween")

local pathfinder = {}

local function nodeId(x, y, z)
    return ((x + 1048576) * 4294967296) + ((z + 1048576) * 4096) + y
end

local function heuristic(ax, ay, az, bx, by, bz)
    local dx = math.abs(ax-bx)
    local dz = math.abs(az-bz)
    local diag = math.min(dx, dz)
    local straight = dx + dz - (2 * diag)
    
    local verticalCost = 0
    if by > ay then
        verticalCost = (by - ay) * 20 
    else
        verticalCost = (ay - by) * 2
    end
    -- True Euclidean-like A* cost for proper line paths
    return (straight * 10 + diag * 14 + verticalCost) * 1.001
end

local DIRS = {}
for dx = -1, 1 do
    for dz = -1, 1 do
        for dy = -4, 1 do
            if not (dx==0 and dy==0 and dz==0) then
                -- no diagonal jumps cuz can touch nodes its not supposed to yet
                if dy > 0 and (math.abs(dx) + math.abs(dz) > 1) then goto skip_dir end

                local cost = 10
                if dx ~= 0 and dz ~= 0 then cost = 14 end
                if dy > 0 then 
                    cost = cost + 20 
                elseif dy < 0 then
                    cost = cost + math.abs(dy) * 2 -- small penalty for fall damage
                end
                DIRS[#DIRS+1] = { dx=dx, dy=dy, dz=dz, base_cost=cost }
                
                ::skip_dir::
            end
        end
    end
end

local function heapPush(heap, node)
    heap[#heap+1] = node
    local i = #heap
    while i > 1 do
        local p = math.floor(i / 2)
        if heap[p].f > heap[i].f then
            heap[p], heap[i] = heap[i], heap[p]
            i = p
        else break end
    end
end

local function heapPop(heap)
    local top  = heap[1]
    local last = table.remove(heap)
    if #heap == 0 then return top end
    heap[1] = last
    local i = 1
    local n = #heap
    while true do
        local l, r, s = i*2, i*2+1, i
        if l <= n and heap[l].f < heap[s].f then s = l end
        if r <= n and heap[r].f < heap[s].f then s = r end
        if s == i then break end
        heap[i], heap[s] = heap[s], heap[i]
        i = s
    end
    return top
end

local function reconstructPath(cameFrom, current)
    local path = {}
    while current do
        path[#path+1] = { x=current.x, y=current.y, z=current.z }
        current = cameFrom[nodeId(current.x, current.y, current.z)]
    end
    for i = 1, math.floor(#path / 2) do
        path[i], path[#path+1-i] = path[#path+1-i], path[i]
    end
    return path
end

local function getWeight(location, wx, wy, wz)
    return pathcache.getWeight(location, wx, wy, wz)
end

function pathfinder.find(location, sx, sy, sz, ex, ey, ez, max_nodes)
    max_nodes = max_nodes or 50000

    local snapStart = pathcache.findNearestNode(location, sx, sy, sz, 3)
    if not snapStart then return nil, "start_not_in_cache" end

    local snapEnd = pathcache.findNearestNode(location, ex, ey, ez, 3)
    local targetIsCached = snapEnd ~= nil

    sx, sy, sz = snapStart.x, snapStart.y, snapStart.z
    if targetIsCached then
        ex, ey, ez = snapEnd.x, snapEnd.y, snapEnd.z
    end

    local startNid = nodeId(sx, sy, sz)
    local endNid   = targetIsCached and nodeId(ex, ey, ez) or -1

    local gScore   = { [startNid] = 0 }
    local cameFrom = {}
    local closed   = {}
    local heap     = {}

    local startH = heuristic(sx,sy,sz,ex,ey,ez)
    local bestNode = { x=sx, y=sy, z=sz }
    local bestH = startH

    heapPush(heap, { x=sx, y=sy, z=sz, f=startH, dx=0, dz=0 })

    local visited = 0

    while #heap > 0 do
        local current = heapPop(heap)
        local cid     = nodeId(current.x, current.y, current.z)

        if closed[cid] then goto nextnode end

        local hDist = heuristic(current.x, current.y, current.z, ex, ey, ez)
        if hDist < bestH then
            bestH = hDist
            bestNode = current
        end

        visited = visited + 1
        if visited > max_nodes then 
            return reconstructPath(cameFrom, bestNode), visited 
        end

        if targetIsCached and cid == endNid then
            return reconstructPath(cameFrom, current), visited
        end

        if hDist == 0 then
            return reconstructPath(cameFrom, current), visited
        end

        closed[cid] = true
        local cg = gScore[cid] or math.huge

        for _, d in ipairs(DIRS) do
            local nx, ny, nz = current.x+d.dx, current.y+d.dy, current.z+d.dz
            local nid = nodeId(nx, ny, nz)
            if not closed[nid] then
                local w = getWeight(location, nx, ny, nz)
                if w then
                    local tg = cg + d.base_cost * w
                    
                    -- stay away from walls
                    local wallPenalty = 0
                    if not getWeight(location, nx+1, ny, nz) then wallPenalty = wallPenalty + 3 end
                    if not getWeight(location, nx-1, ny, nz) then wallPenalty = wallPenalty + 3 end
                    if not getWeight(location, nx, ny, nz+1) then wallPenalty = wallPenalty + 3 end
                    if not getWeight(location, nx, ny, nz-1) then wallPenalty = wallPenalty + 3 end
                    tg = tg + wallPenalty
                    
                    -- straight lines over zig zag
                    if current.dx ~= nil then
                        if current.dx ~= d.dx or current.dz ~= d.dz or current.dy ~= d.dy then
                            tg = tg + 2
                        end
                    end
                    
                    -- no diagonal corner cutting
                    if d.dx ~= 0 and d.dz ~= 0 then
                        local checkY = math.max(current.y, ny)
                        local w1 = getWeight(location, current.x+d.dx, checkY, current.z)
                        local w2 = getWeight(location, current.x, checkY, current.z+d.dz)
                        if not w1 and not w2 then
                            tg = math.huge 
                        elseif not w1 or not w2 then
                            tg = tg + 25
                        end
                    end

                    if tg < (gScore[nid] or math.huge) then
                        cameFrom[nid] = current
                        gScore[nid]   = tg
                        heapPush(heap, { 
                            x=nx, y=ny, z=nz,
                            dx=d.dx, dz=d.dz,
                            f = tg + heuristic(nx,ny,nz,ex,ey,ez) 
                        })
                    end
                end
            end
        end

        ::nextnode::
    end

    return reconstructPath(cameFrom, bestNode), "partial"
end

return pathfinder
