local pathfinder = require("libs/pathfinder")
local pathcache  = require("libs/pathcache")
local player     = require("player")
local threads    = require("threads")
local world      = require("world")
local creator    = require("creator")
local tween      = require("libs/tween")

local state = {
    fields      = {"0", "0", "0"},
    active      = nil,
    tx          = 0,
    ty          = 0,
    tz          = 0,
    path        = nil,
    status      = "idle",
    scol        = {110, 110, 110},
    walking     = false,
    widx        = 0,
    searching   = false,
    thread_id   = nil,
    thread_result = nil,
    lastX       = nil,
    lastZ       = nil,
    smoothYaw   = nil,
    smoothPitch = nil,
    targetYaw   = nil,
    targetPitch = nil,
    stuckTicks  = 0,
    retryTimer  = 0,
    blindWalk   = false,
    nodeReduction = false,
}

local visible = true

local function resetInput()
    player.input.setPressedForward(false)
    player.input.setPressedSprinting(false)
    player.input.setPressedJump(false)
    player.input.setPressedSneak(false)
    player.input.setPressedLeft(false)
    player.input.setPressedRight(false)
end

local function stopWalk()
    state.walking     = false
    state.blindWalk   = false
    state.widx        = 0
    state.smoothYaw   = nil
    state.smoothPitch = nil
    state.targetYaw   = nil
    state.targetPitch = nil
    state.stuckTicks  = 0
    state.lastX       = nil
    state.lastZ       = nil
    resetInput()
end

local function doWalk()
    if not state.path and not state.searching then
        state.status = "find a path first"
        state.scol   = {220, 80, 80}
        return
    end
    
    if state.searching and not state.path then
        state.blindWalk = true
        state.status    = "searching & blind walking..."
        state.scol      = {220, 180, 60}
    end
    state.walking    = true
    state.stuckTicks = 0
    
    if state.path then
        local px, pz = player.getPos().x, player.getPos().z
        local bestIdx = 1
        local bestDist = math.huge
        for i = 1, math.min(#state.path, 15) do
            local n = state.path[i]
            local dSq = (n.x + 0.5 - px)^2 + (n.z + 0.5 - pz)^2
            if dSq < bestDist then
                bestDist = dSq
                bestIdx = i
            end
        end
        state.widx = bestIdx
    else
        state.widx = 1
    end

    state.status     = "walking..."
    state.scol       = {80, 220, 120}
end

local function doFind()
    if state.searching then return end

    local pos = player.getPos()
    state.tx = tonumber(state.fields[1]) or 0
    state.ty = tonumber(state.fields[2]) or 0
    state.tz = tonumber(state.fields[3]) or 0

    local sx = math.floor(pos.x)
    local sy = math.floor(pos.y)
    local sz = math.floor(pos.z)
    local ex, ey, ez = state.tx, state.ty, state.tz
    local loc = player.getRawLocation() or "unknown"

    local wasWalking = state.walking

    state.path       = nil
    if wasWalking then
        state.blindWalk  = true
        state.status     = "re-searching & blind walking..."
        state.scol       = {220, 180, 60}
    else
        state.blindWalk  = false
        stopWalk()
        state.status     = "searching..."
        state.scol       = {110, 110, 110}
    end

    state.retryTimer = 0
    state.stuckTicks = 0
    state.lastX      = nil
    state.lastZ      = nil
    state.smoothYaw   = nil
    state.smoothPitch = nil
    state.targetYaw   = nil
    state.targetPitch = nil
    
    state.searching = true

    local tx, ty, tz = ex, ey, ez
    state.thread_result = nil
    state.thread_id = threads.startThread(function()
        local path, err = pathfinder.find(loc, sx, sy, sz, tx, ty, tz)
        state.thread_result = { path=path, err=err }
    end)
end

local function backgroundFind()
    if state.searching then return end
    
    local pos = player.getPos()
    local sx = math.floor(pos.x)
    local sy = math.floor(pos.y)
    local sz = math.floor(pos.z)
    local ex, ey, ez = state.tx, state.ty, state.tz
    local loc = player.getRawLocation() or "unknown"
    
    state.searching = true
    state.thread_result = nil
    state.thread_id = threads.startThread(function()
        local path, err = pathfinder.find(loc, sx, sy, sz, ex, ey, ez)
        state.thread_result = { path=path, err=err }
    end)
end

local function angleDiff(from, to)
    return (to - from + 540) % 360 - 180
end

local function easeAngle(from, to, t)
    local diff = angleDiff(from, to)
    return from + diff * t
end

local function getTargetYaw(dx, dz)
    return math.deg(math.atan(dz, dx)) - 90
end

local function getTargetPitch(dx, dy, dz)
    local hDist = math.sqrt(dx*dx + dz*dz)
    return -math.deg(math.atan(dy, hDist))
end

local function reduceNodes(path)
    if not path or #path <= 2 then return path end
    local res = {path[1]}
    for i = 2, #path - 1 do
        local prev = res[#res]
        local curr = path[i]
        local nxt = path[i+1]
        
        local dx1, dy1, dz1 = curr.x - prev.x, curr.y - prev.y, curr.z - prev.z
        local dx2, dy2, dz2 = nxt.x - curr.x, nxt.y - curr.y, nxt.z - curr.z
        
        local cx = dy1 * dz2 - dy2 * dz1
        local cy = dz1 * dx2 - dz2 * dx1
        local cz = dx1 * dy2 - dx2 * dy1
        
        local dot = dx1 * dx2 + dy1 * dy2 + dz1 * dz2

        if cx == 0 and cy == 0 and cz == 0 and dot > 0 then
            -- nothing,dont wanna remove this im too lazy
        else
            res[#res+1] = curr
        end
    end
    res[#res+1] = path[#path]
    return res
end

local function smoothPath(path)

    return path
end

local function processRotation(dx, dy, dz, speed)
    local eYaw = getTargetYaw(dx, dz)
    local ePitch = getTargetPitch(dx, dy, dz)
    
    local cRot = player.getRotation()
    if not state.smoothYaw then state.smoothYaw = cRot.yaw end
    if not state.smoothPitch then state.smoothPitch = cRot.pitch end

    state.targetYaw = eYaw
    state.targetPitch = ePitch
end

local function walkTick()
    local pos = player.getPos()
    local entity = player.entity

    local speed = 0
    if state.lastX then
        local vx = pos.x - state.lastX
        local vz = pos.z - state.lastZ
        speed = math.sqrt(vx*vx + vz*vz)
    end
    state.lastX = pos.x
    state.lastZ = pos.z

    if state.blindWalk then
        local dx = state.tx + 0.5 - pos.x
        local dz = state.tz + 0.5 - pos.z
        local hDist = math.sqrt(dx*dx + dz*dz)

        if hDist < 2.0 then
            stopWalk()
            state.status = "arrived (blind)"
            state.scol   = {80, 220, 120}
            return
        end

        processRotation(dx, state.ty - pos.y, dz, speed)

        player.input.setPressedForward(true)
        player.input.setPressedSprinting(true)

        if entity and entity.horizontal_collision and entity.is_on_ground then
            player.input.setPressedJump(true)
        else
            player.input.setPressedJump(false)
        end

        state.retryTimer = state.retryTimer + 1
        if state.retryTimer >= 40 then
            state.retryTimer = 0
            doFind()
        end

        state.status = string.format("blind walk (%.0f blocks)", hDist)
        state.scol   = {220, 180, 60}
        return
    end

    local path = state.path
    if not path then return end
    
    local arrived = false
    -- if we go fast we make arrival distance bigger cuz slowing down isnt instant(cuz idk why not,could implement like insta slow,actually yea)
    -- TODO INSTA SLOW VIA S KEY PRESS
    local arrivalR = math.max(0.7, 0.5 + math.max(0, speed) * 3.5)
    local maxHSq = arrivalR * arrivalR

    while state.widx <= #path do
        local tgt = path[state.widx]
        local dx = tgt.x + 0.5 - pos.x
        local dy = (tgt.y + 1) - pos.y
        local dz = tgt.z + 0.5 - pos.z
        
        local hDistSq = dx*dx + dz*dz
        local closeH = hDistSq < maxHSq
        local passH = math.abs(dx) < 0.4 and math.abs(dz) < 0.4

        local verticalTolerance = speed > 0.1 and 6.0 or 3.5
        if (closeH or passH) and math.abs(dy) < verticalTolerance then
            state.widx = state.widx + 1
        else
            break
        end
    end

    if state.widx > #path then
        local tDistSq = (state.tx+0.5-pos.x)^2 + (state.ty-pos.y)^2 + (state.tz+0.5-pos.z)^2
        if tDistSq > 16.0 then
            state.status = "re-pathing..."
            state.scol   = {220, 180, 60}
            doFind()
        else
            stopWalk()
            state.status = "arrived!"
            state.scol   = {80, 220, 120}
        end
        return
    end

    local tgt = path[state.widx]
    local dx  = tgt.x + 0.5 - pos.x
    local dy  = (tgt.y + 1) - pos.y
    local dz  = tgt.z + 0.5 - pos.z
    local hDist = math.sqrt(dx*dx + dz*dz)

    local lookDx, lookDy, lookDz = dx, dy, dz
    local lookAheadIdx = math.min(state.widx + 2, #path)
    if lookAheadIdx > state.widx and hDist < 1.5 then
        local lt = path[lookAheadIdx]
        lookDx = lt.x + 0.5 - pos.x
        lookDy = (lt.y + 1) - pos.y
        lookDz = lt.z + 0.5 - pos.z
    end

    processRotation(lookDx, lookDy, lookDz, speed)

    player.input.setPressedForward(true)
    player.input.setPressedSprinting(true)

    local needJump = false
    if entity and entity.horizontal_collision and entity.is_on_ground then
        needJump = true
    end

    player.input.setPressedJump(needJump)

    if speed < 0.02 and entity and entity.is_on_ground then
        state.stuckTicks = state.stuckTicks + 1
    else
        state.stuckTicks = 0
    end

    if state.stuckTicks > 10 then
        player.input.setPressedJump(true)
    end

    if state.stuckTicks > 40 then
        state.stuckTicks = 0
        state.status = "stuck, re-pathing..."
        state.scol   = {220, 180, 60}
        doFind()
        return
    end

    state.retryTimer = state.retryTimer + 1
    if state.retryTimer >= 60 then
        state.retryTimer = 0
        local tDistSq = (state.tx+0.5-pos.x)^2 + (state.ty-pos.y)^2 + (state.tz+0.5-pos.z)^2
        if tDistSq > 16.0 and (#path - state.widx < 25) then
            backgroundFind()
        end
    end

    state.status = "step " .. state.widx .. " / " .. #path
end

registerClientTick(function()
    if state.searching and state.thread_id then
        if not threads.isAlive(state.thread_id) then
            state.searching  = false
            state.thread_id  = nil
            local res = state.thread_result
            if res then
                if res.path and #res.path > 0 then
                    state.path      = smoothPath(res.path)
                    
                    if state.walking and not state.blindWalk then
                        local px, pz = player.getPos().x, player.getPos().z
                        local bestIdx = 1
                        local bestDist = math.huge
                        for i = 1, math.min(#state.path, 10) do
                            local n = state.path[i]
                            local dSq = (n.x + 0.5 - px)^2 + (n.z + 0.5 - pz)^2
                            if dSq < bestDist then
                                bestDist = dSq
                                bestIdx = i
                            end
                        end
                        state.widx = bestIdx
                    end
                    
                    state.blindWalk = false
                    state.status    = "found " .. #state.path .. " steps"
                    state.scol      = {80, 220, 120}
                    if err == "partial" and #state.path <= 1 then
                        state.blindWalk = true
                        state.retryTimer = 0
                    end
                else
                    local err = tostring(res.err)
                    if err == "start_not_in_cache" or err == "end_not_in_cache" then
                        if state.walking then
                            state.blindWalk  = true
                            state.retryTimer = 0
                            state.status     = "blind walk (scanning...)"
                            state.scol       = {220, 180, 60}
                        else
                            state.status     = "scanning... (press G to blind walk)"
                            state.scol       = {220, 180, 60}
                        end
                    else
                        state.status = "no path: " .. err
                        state.scol   = {220, 80, 80}
                    end
                end
            end
        end
    end

    if state.walking then
        walkTick()
    end
end)

register2DRenderer(function(ctx)
    if not visible then return end

    local X, Y = 12, 12
    local W    = 180
    local LH   = 11
    local PAD  = 6
    local LBLS = {"X", "Y", "Z"}

    ctx.renderRect(X,   Y,       W,   1,   80, 200, 120, 180)
    ctx.renderRect(X,   Y+1,     1,   60,  80, 200, 120, 180)
    ctx.renderRect(X+W, Y+1,     1,   60,  80, 200, 120, 180)
    ctx.renderRect(X,   Y+61,    W+1, 1,   80, 200, 120, 180)
    ctx.renderRect(X+1, Y+1,     W-1, 59,  0, 0, 0, 200)
    ctx.renderRect(X+1, Y+1,     W-1, 14,  15, 15, 15, 240)
    ctx.renderText(X+5, Y+3, "\167aPathfinder", 255, 255, 255, 255, true, 1.0)

    local pos = player.getPos()
    ctx.renderText(X+4, Y+17,
        string.format("\1677pos \167f%.0f \1677, \167f%.0f \1677, \167f%.0f", pos.x, pos.y, pos.z),
        255, 255, 255, 255, false, 0.8)

    ctx.renderText(X+4, Y+31,
        string.format("\1677tgt \167a%.0f \1677, \167a%.0f \1677, \167a%.0f", state.tx, state.ty, state.tz),
        255, 255, 255, 255, false, 0.8)

    ctx.renderRect(X+1, Y+46, W-1, 1, 80, 200, 120, 50)
    ctx.renderText(X+4, Y+49, state.status,
        state.scol[1], state.scol[2], state.scol[3], 255, false, 0.8)
end)

registerKeyEvent(function(key, action)
    if not visible then return end
    if action ~= "Press" then return end

    if key == 71 then -- G key
        if state.walking then
            stopWalk()
            state.status = "stopped"
            state.scol   = {220, 80, 80}
        else
            doWalk()
        end
    end
end)

local lastTime = os.clock()
registerWorldRenderer(function(ctx)
    local now = os.clock()
    local dt = now - lastTime
    lastTime = now

    if state.walking and state.targetYaw and state.targetPitch then
        local cRot = player.getRotation()
        if not state.smoothYaw then state.smoothYaw = cRot.yaw end
        if not state.smoothPitch then state.smoothPitch = cRot.pitch end
        
        -- smooth cam,thanks random reddit user from 10 years ago
        local smoothTime = 0.04
        local t = 1.0 - math.exp(-dt / smoothTime)
        
        local dyaw = angleDiff(state.smoothYaw, state.targetYaw)
        local dpitch = angleDiff(state.smoothPitch, state.targetPitch)
        
        state.smoothYaw = state.smoothYaw + dyaw * t
        state.smoothPitch = state.smoothPitch + dpitch * t
        
        player.setRotation(state.smoothYaw, state.smoothPitch)
    end

    local path = state.path
    if path and #path > 0 then
        local wi = state.walking and state.widx or 1
        if wi < 1 then wi = 1 end
        if wi > #path then wi = #path end

        local tgt = path[wi]
        ctx.renderLineFromCursor(tgt.x+0.5, tgt.y+1.0, tgt.z+0.5, 80, 255, 120, 160, 2.0)

        if wi > 1 then
            local pastPts = {}
            for i = 1, math.min(wi, #path) do
                local s = path[i]
                pastPts[#pastPts+1] = {x=s.x+0.5, y=s.y+1.05, z=s.z+0.5}
            end
            if #pastPts >= 2 then
                ctx.renderLinesFromPoints(pastPts, 60, 60, 60, 40, 1.0, false)
            end
        end

        local futurePts = {}
        for i = wi, #path do
            local s = path[i]
            futurePts[#futurePts+1] = {x=s.x+0.5, y=s.y+1.05, z=s.z+0.5}
        end
        if #futurePts >= 2 then
            ctx.renderLinesFromPoints(futurePts, 40, 200, 255, 60, 6.0, false)
            ctx.renderLinesFromPoints(futurePts, 120, 255, 255, 255, 2.0, false)
        end
    end

    if state.tx ~= 0 or state.ty ~= 0 or state.tz ~= 0 then
        ctx.renderBeaconBeam(state.tx, state.ty, state.tz, 80, 255, 120)

        ctx.renderText(
            state.tx+0.5, state.ty+2.0, state.tz+0.5,
            string.format("\167a%.0f \1677, \167a%.0f \1677, \167a%.0f", state.tx, state.ty, state.tz),
            0.025, 255, 255, 255, true)

        local box = creator.createBox(state.tx, state.ty, state.tz,
                                       state.tx+1, state.ty+1, state.tz+1)
        ctx.renderOutline(box, 80, 255, 120, 200, 2.0, true)
    end

    if state.blindWalk and state.walking then
        ctx.renderLineFromCursor(state.tx+0.5, state.ty+0.5, state.tz+0.5,
            220, 180, 60, 150, 2.0)
    end
end)

registerCommand("pf", function(cmd, args)
    if args[1] == "hide" then
        visible = not visible
        player.addMessage("\1677pathfinder: " .. (visible and "\167ashown" or "\167chidden"))
    elseif args[1] == "reduce" then
        state.nodeReduction = not state.nodeReduction
        player.addMessage("\1677pathfinder node reduction: " .. (state.nodeReduction and "\167aenabled" or "\167cdisabled"))
    elseif args[1] == "stop" then
        stopWalk()
        state.status = "stopped"
        state.scol   = {220, 80, 80}
    elseif #args >= 3 then
        state.fields[1] = args[1]
        state.fields[2] = args[2]
        state.fields[3] = args[3]
        doFind()
    else
        player.addMessage("\1677/pf <x> <y> <z>  \1678|  \1677/pf hide  \1678|  \1677/pf stop")
    end
end)

registerUnloadCallback(function()
    stopWalk()
    if state.thread_id and threads.isAlive(state.thread_id) then
        threads.stopThread(state.thread_id)
    end
end)