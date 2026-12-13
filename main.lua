--[[
    BCS_Trainer  --  PUKEY_GODDESS_SHOT_TRICK (UE5.8 / UE4SS v4.0.0)
    外置 UI 的数据端：读 cmd.txt，把游戏状态写回 state.txt

    指令文件为纯文本 k=v 行（UI 每次点"应用"整体重写，带自增 seq）：
        seq, coin, coin_lock, amax, amax_lock, alc, alc_lock,
        fam_alc, fam_alc_lock, fam_amax, fam_amax_lock

    桥接目录：优先 %LOCALAPPDATA%\BCS_Trainer\bridge（UI 会创建），
    退化到 Mods/BCS_Trainer/bridge。Lua 的 io.open 用的是游戏进程工作目录，
    而游戏是从根目录启动器拉起的，所以绝不能依赖相对路径。

    数值来源（CXXHeaderDump/Bacchus.hpp）：
        UBCS_PlayerProgressSubsystem   CurrentCoins 0x238 / CurrentAlcoholMax 0x23C
        UBCS_DrinkerStatusComponent    AlcoholCurrent 0x124 / AlcoholMax 0x12C
        玩家 = ABCS_Drinker_Player，对手 = ABCS_Drinker_Bartender
--]]

local MOD_NAME = "BCS_Trainer"
local TICK_MS  = 150
local TickCount = 0

----------------------------------------------------------------------
-- 基础工具
----------------------------------------------------------------------
local function log(fmt, ...)
    local ok, str = pcall(string.format, fmt, ...)
    print("[" .. MOD_NAME .. "] " .. (ok and str or tostring(fmt)))
end

local function try(fn, ...)
    local ok, err = pcall(fn, ...)
    return ok, err
end

local function readFile(path)
    local f = io.open(path, "r")
    if not f then return nil end
    local ok, data = pcall(function() return f:read("*a") end)
    if not ok then data = nil end
    f:close()
    return data
end

local function writeFile(path, data)
    local f = io.open(path, "w")
    if not f then return false, "cannot open " .. path end
    local ok = pcall(function() f:write(data) end)
    f:close()
    return ok
end

local function writeAtomic(path, data)
    local tmp = path .. ".tmp"
    local ok = writeFile(tmp, data)
    if ok then
        local renamed = false
        pcall(function()
            os.remove(path)
            renamed = os.rename(tmp, path) and true or false
        end)
        if renamed then return true end
    end
    -- 退化：直接覆盖原文件
    return writeFile(path, data)
end

local function parseKV(text)
    local t = {}
    if not text then return t end
    for k, v in text:gmatch("([%w_]+)%s*=%s*([^\r\n]*)") do
        t[k] = v
    end
    return t
end

local function bool01(v) if v then return "1" end return "0" end

----------------------------------------------------------------------
-- 桥接目录解析（核心修复点）
----------------------------------------------------------------------
local BR = nil          -- { dir, cmd, state }
local BRTried = {}      -- 每次尝试的记录，供 bcs_diag 查看

local function dirWritable(dir)
    local f = io.open(dir .. "/.probe", "w")
    if not f then return false end
    local ok = pcall(function() f:write("probe") end)
    f:close()
    return ok
end

local function tryDir(label, dir)
    if not dir or dir == "" then return nil end
    local ok = dirWritable(dir)
    BRTried[#BRTried + 1] = string.format("%-16s %s  %s", label, ok and "OK  " or "FAIL", dir)
    if not ok then return nil end
    return { dir = dir, cmd = dir .. "/cmd.txt", state = dir .. "/state.txt" }
end

local function resolveBridge()
    BRTried = {}

    -- 首选 C:\Users\Public：纯 ASCII 路径，可避开中文用户名在 Lua fopen 里的编码问题
    local pub = nil
    if os.getenv then pub = os.getenv("PUBLIC") end
    if pub and pub ~= "" then
        local r = tryDir("PUBLIC", pub .. "\\BCS_Trainer\\bridge")
        if r then return r end
    end

    local appData = nil
    if os.getenv then appData = os.getenv("LOCALAPPDATA") end
    if appData and appData ~= "" then
        local r = tryDir("LOCALAPPDATA", appData .. "\\BCS_Trainer\\bridge")
        if r then return r end
    end

    local tmp = nil
    if os.getenv then tmp = os.getenv("TEMP") end
    if tmp and tmp ~= "" then
        local r = tryDir("TEMP", tmp .. "\\BCS_Trainer\\bridge")
        if r then return r end
    end

    local r = tryDir("relative", "Mods/BCS_Trainer/bridge")
    if r then return r end

    r = tryDir("relative2", "../ue4ss/Mods/BCS_Trainer/bridge")
    if r then return r end

    r = tryDir("relative3", "PUKEY_GODDESS_SHOT_TRICK/Binaries/Win64/ue4ss/Mods/BCS_Trainer/bridge")
    if r then return r end

    return nil
end

local IOOk = (type(io) == "table" and type(io.open) == "function")
if not IOOk then
    log("FATAL: io.open unavailable, file bridge disabled (console commands still work)")
end

local okResolve, res = pcall(resolveBridge)
if okResolve then
    BR = res
else
    log("resolve error: %s", tostring(res))
end

-- 拿到的目录再做一次真实写测试，排除"探测成功但实际不可写"
if BR and not writeFile(BR.dir .. "/.rw", "rw") then
    log("bridge dir not writable: %s", BR.dir)
    BR = nil
end

----------------------------------------------------------------------
-- 对象定位
----------------------------------------------------------------------
local Cache = { Sub = nil, Player = nil, Fam = nil, NextScanTick = 0 }

local function getSub()
    local sub = Cache.Sub
    if sub and sub:IsValid() then return sub end
    Cache.Sub = nil
    local list = FindAllOf("BCS_PlayerProgressSubsystem")
    if list then
        for _, obj in ipairs(list) do
            if obj:IsValid() then Cache.Sub = obj; return obj end
        end
    end
    return nil
end

-- 返回 玩家状态组件, 对手状态组件
local function getStatuses()
    local pst, fst = Cache.Player, Cache.Fam
    local pOk = pst and pst:IsValid()
    local fOk = fst and fst:IsValid()

    if not (pOk and fOk) and TickCount >= Cache.NextScanTick then
        Cache.NextScanTick = TickCount + 10
        local list = FindAllOf("BCS_Drinker") or {}
        for _, dr in ipairs(list) do
            if dr:IsValid() then
                local className = ""
                try(function() className = dr:GetClass():GetFName():ToString() end)
                local st = dr.DrinkerStatus
                if st and st:IsValid() then
                    if className:find("Player") then
                        Cache.Player, pst = st, st
                        Cache.PlayerActor = dr
                    else
                        Cache.Fam, fst = st, st
                    end
                end
            end
        end
    end

    return pOk and pst or (Cache.Player and Cache.Player:IsValid() and Cache.Player or nil),
           fOk and fst or (Cache.Fam and Cache.Fam:IsValid() and Cache.Fam or nil)
end

local function getInt(obj, prop)
    if not obj then return nil end
    local ok, v = pcall(function() return obj[prop] end)
    if ok then return v end
    return nil
end

local function getBool(obj, prop)
    if not obj then return nil end
    local v = nil
    local ok = pcall(function() v = obj[prop] end)
    if ok then return v end
    return nil
end

local function setInt(obj, prop, value)
    if not obj then return false end
    return pcall(function() obj[prop] = value end)
end

----------------------------------------------------------------------
-- 台面酒杯
--   本作实际用的是 ABP_DrinkBoard_C::"Spawned Drinks" (TArray<ABP_Drink_C*>)
--   ABCS_Glass / GlassesOnBoard 是另一套结构，本作没用到
----------------------------------------------------------------------
local BoardNames = { "BP_DrinkBoard_C", "BP_DrinkBoard" }
local DrinkNames = { "BP_Drink_C", "BP_Drink" }

local function findAny(names)
    for _, n in ipairs(names) do
        local ok, list = pcall(FindAllOf, n)
        if ok and list and #list > 0 then return list end
    end
    return nil
end

local function arrLen(arr)
    if not arr then return 0 end
    local n = 0
    pcall(function() n = #arr end)
    if n == 0 then pcall(function() n = arr:GetArrayNum() end) end
    return n or 0
end

-- 按类名找不到时，兜底扫一遍所有 Actor，挑类名里带 DrinkBoard 的（节流 ~30 秒）
local BScan = { Tick = -1000, Cache = nil }

local function getBoards()
    local list = findAny(BoardNames)
    if list then
        local out = {}
        for _, b in ipairs(list) do
            if b:IsValid() then out[#out + 1] = b end
        end
        if #out > 0 then return out end
    end

    if TickCount - BScan.Tick < 200 then return BScan.Cache end
    BScan.Tick = TickCount
    BScan.Cache = nil

    local all = nil
    pcall(function() all = FindAllOf("Actor") end)
    if all then
        local out = {}
        for _, a in ipairs(all) do
            if a:IsValid() then
                local cn = ""
                pcall(function() cn = a:GetClass():GetFName():ToString() end)
                if cn:find("DrinkBoard") then out[#out + 1] = a end
            end
        end
        if #out > 0 then
            BScan.Cache = out
            return out
        end
    end
    return nil
end

local function vecOf(obj)
    local x, y, z = 0, 0, 0
    pcall(function()
        local v = obj:K2_GetActorLocation()
        x, y, z = v.X, v.Y, v.Z
    end)
    if x == 0 and y == 0 and z == 0 then
        pcall(function()
            local v = obj:K2_GetComponentLocation()
            x, y, z = v.X, v.Y, v.Z
        end)
    end
    return x, y, z
end

local function makeFName(s)
    local f = nil
    local ok = pcall(function() f = FName(s, EFindName.FNAME_Find) end)
    if ok and f then return f end
    pcall(function() f = FName(s) end)
    return f
end

-- 瓶身数字 = 材质参数 Index（T2DArray 动画贴图第 N 格）
--   Index <= 10          -> 直接是显示的度数
--   Index >= 11          -> 游戏把字画成"?"，真实度数 = Index - 11
local function drinkDigit(d)
    for _, prop in ipairs({ "SM_DrinkPlane", "SM_DrinkPlane0", "SM_DrinkPlane1", "Plane", "Plane1" }) do
        local comp = nil
        pcall(function() comp = d[prop] end)
        if comp and comp:IsValid() then
            local mat = nil
            pcall(function() mat = comp:GetMaterial(0) end)
            if mat and mat:IsValid() then
                local v = nil
                pcall(function() v = mat:K2_GetScalarParameterValue(makeFName("Index")) end)
                if type(v) == "number" then
                    local idx = math.floor(v + 0.5)
                    if idx >= 0 and idx <= 9 then
                        return idx, idx                       -- 正常数字
                    elseif idx >= 11 and idx <= 30 then
                        return idx - 11, idx                  -- "?"状态，真值 = idx - 11
                    elseif idx == 10 then
                        -- 空白格（十位数没字），跳过继续找下一块网格
                    else
                        return nil, idx
                    end
                end
            end
        end
    end
    return nil, nil
end

local function drinkInfo(d)
    local info = { a = -1, f = -1, r = -1, def = -1, bless = -1, id = -1, name = "?" }
    local dd = nil
    pcall(function() dd = d.DrinkData end)
    if dd and dd:IsValid() then
        info.a = getInt(dd, "Alcohol") or -1
        info.f = getInt(dd, "FinalAlcohol") or -1
        info.r = getInt(dd, "ResultAlcohol") or -1
        info.def = getInt(dd, "DefaultAlcohol") or -1
        info.bless = getInt(dd, "AppliedBlessingCount") or -1
        info.id = getInt(dd, "DrinkID") or -1
        pcall(function() info.name = dd:GetFullName() end)
    end
    return info
end

-- 视觉锚点：优先用瓶身网格组件的位置（万一洗牌只动组件不动 Actor，也能跟上）
local function visualPos(d)
    local x, y, z = nil, nil, nil
    for _, prop in ipairs({ "SM_DrinkPlane0", "SM_DrinkPlane", "Plane", "Plane1", "Scale" }) do
        local c = nil
        pcall(function() c = d[prop] end)
        if c and c:IsValid() then
            x, y, z = vecOf(c)
            if x ~= 0 or y ~= 0 or z ~= 0 then return x, y, z end
        end
    end
    return vecOf(d)
end

-- 按"屏幕左→右"排：用 board 的 Points 定义横向轴（Point[1] → Point[n]）
-- 洗牌是移动酒瓶位置，数组顺序不会变，所以必须按坐标重排
local function sortByBoardAxis(drinks, board)
    local x1, y1, z1, dx, dy, dz = nil, nil, nil, nil, nil, nil

    local pts = nil
    if board then
        pcall(function() pts = board["Points"] end)
    end
    local pn = arrLen(pts)
    if pn >= 2 then
        x1, y1, z1 = vecOf(pts[1])
        local x2, y2, z2 = vecOf(pts[pn])
        dx, dy, dz = x2 - x1, y2 - y1, z2 - z1
    end

    local tmp = {}
    local i = 0
    for _, d in ipairs(drinks) do
        i = i + 1
        local x, y, z = visualPos(d)
        local key
        if dx then
            key = (x - x1) * dx + (y - y1) * dy + (z - z1) * dz
        else
            key = x
        end
        tmp[#tmp + 1] = { d = d, k = key, idx = i }
    end

    table.sort(tmp, function(a, b) return a.k < b.k end)

    local sorted, idxList = {}, {}
    for n = 1, #tmp do
        sorted[n] = tmp[n].d
        idxList[n] = tmp[n].idx          -- 原始数组下标，供 dump 对照
    end
    return sorted, idxList
end

-- 取台面上的酒对象（按槽位顺序 = 屏幕左→右）
--   "Spawned Drinks" 数组只在"摆瓶"时更新，洗牌时游戏会新建瓶子，数组里可能还是上一批
--   旧对象，所以这里不信任数组：直接按 board 的 Points 槽位坐标，找当前真正站在槽位上的瓶子
local function getBoardDrinks()
    local boards = getBoards()
    local board = boards and boards[1] or nil

    local pts = nil
    if board then
        pcall(function() pts = board["Points"] end)
    end
    local pn = arrLen(pts)

    local slots = {}
    for i = 1, pn do
        local c = nil
        pcall(function() c = pts[i] end)
        if c and c:IsValid() then
            local x, y, z = vecOf(c)
            slots[#slots + 1] = { i = #slots + 1, x = x, y = y, z = z }
        end
    end

    local drinks = findAny(DrinkNames)
    if not drinks then return nil end

    local function collect(useDistance, skipHidden)
        local out = {}
        for _, d in ipairs(drinks) do
            if d:IsValid() then
                local hidden = false
                pcall(function() hidden = d.bHidden end)
                if (not skipHidden) or (not hidden) then
                    -- 槽位匹配必须用 Actor 坐标：Points 与 Actor 完全重合，
                    -- 而瓶身网格的锚点会高出 40~50 单位，不能用来算距离
                    local x, y, z = vecOf(d)
                    local best, bestDist = nil, 1e18
                    for _, s in ipairs(slots) do
                        local dx, dy, dz = x - s.x, y - s.y, z - s.z
                        local dist = dx * dx + dy * dy + dz * dz
                        if dist < bestDist then bestDist, best = dist, s end
                    end

                    if (not useDistance) or #slots == 0 or (best and bestDist <= 60 * 60) then
                        local digit = drinkDigit(d)
                        out[#out + 1] = {
                            d = d, slot = best, dist = bestDist, x = x,
                            hasDigit = (digit ~= nil),
                        }
                    end
                end
            end
        end
        return out
    end

    -- 依次放宽：先"贴槽位且未隐藏"，再"贴槽位"，最后"全部按 X 排"
    local cand = collect(true, true)
    if #cand == 0 then cand = collect(true, false) end
    if #cand == 0 then cand = collect(false, false) end

    if #cand == 0 then return nil end

    if #slots > 0 then
        -- 同一槽位可能有多个残留对象，优先取"读得到数字"的，其次取最近的
        table.sort(cand, function(a, b)
            if a.slot.i ~= b.slot.i then return a.slot.i < b.slot.i end
            if a.hasDigit ~= b.hasDigit then return a.hasDigit end
            return a.dist < b.dist
        end)
    else
        table.sort(cand, function(a, b) return a.x < b.x end)
    end

    local out = {}
    local seen = {}
    for _, c in ipairs(cand) do
        local key = c.slot and c.slot.i or 0
        if not seen[key] then
            seen[key] = true
            out[#out + 1] = c.d
        end
    end

    return out, board
end

----------------------------------------------------------------------
-- "选杯阶段"的玻璃杯 ABP_Glass_C（继承 ABCS_Glass）
--   数字分两块面片：SM_DrinkPlane0 = 十位，SM_DrinkPlane1 = 个位（Index 10 = 空白）
--   把数字画成"?"时材质不可信，真值始终取 DrinkData.Alcohol
----------------------------------------------------------------------
local GlassNames = { "BP_Glass_C", "BP_Glass", "BCS_Glass" }

local function readMatIndex(comp)
    if not comp or not comp:IsValid() then return nil end
    local m = nil
    pcall(function() m = comp:GetMaterial(0) end)
    if not m or not m:IsValid() then return nil end
    local v = nil
    pcall(function() v = m:K2_GetScalarParameterValue(makeFName("Index")) end)
    if type(v) ~= "number" then return nil end
    return math.floor(v + 0.5)
end

local GlassSeen = {}     -- 杯子全名 -> 首次出现时的 tick，用来在新旧两批杯子中判新

local function getGlasses()
    local list = findAny(GlassNames)
    if not list then return nil end

    local raw = {}
    for _, g in ipairs(list) do
        if g:IsValid() then
            local dd = nil
            pcall(function() dd = g.DrinkData end)
            if dd and dd:IsValid() then
                local hidden = false
                pcall(function() hidden = g.bHidden end)
                if not hidden then
                    local name = ""
                    pcall(function() name = g:GetFullName() end)
                    if name ~= "" and not GlassSeen[name] then
                        GlassSeen[name] = TickCount
                    end

                    local x, y, z = vecOf(g)
                    local c0, c1 = nil, nil
                    pcall(function() c0 = g.SM_DrinkPlane0 end)
                    pcall(function() c1 = g.SM_DrinkPlane1 end)
                    local known = nil
                    pcall(function() known = g.bIsKnownToPlayer or g.bIsOpenedToPlayer end)

                    raw[#raw + 1] = {
                        g = g, dd = dd, x = x, y = y, z = z,
                        tens = readMatIndex(c0), ones = readMatIndex(c1),
                        known = known, born = GlassSeen[name] or 0, name = name,
                    }
                end
            end
        end
    end

    if #raw == 0 then return nil end
    table.sort(raw, function(a, b) return a.x < b.x end)

    -- 同一 X 位置可能同时躺着上一局和这一局的杯子：保留"较晚出现"的那只
    local out = {}
    for _, it in ipairs(raw) do
        local last = out[#out]
        if last and math.abs(it.x - last.x) < 8 then
            if it.born > last.born then out[#out] = it end
        else
            out[#out + 1] = it
        end
    end

    -- 台面固定 3 个位置，超出的只保留离中心最近的 3 只
    if #out > 3 then
        local mid = out[math.floor(#out / 2) + 1].x
        table.sort(out, function(a, b) return math.abs(a.x - mid) < math.abs(b.x - mid) end)
        while #out > 3 do table.remove(out) end
        table.sort(out, function(a, b) return a.x < b.x end)
    end

    return out
end

-- 场上是否还站着可见的酒瓶（= 选酒阶段）
local function drinksVisible()
    local list = findAny(DrinkNames)
    if not list then return false end
    for _, d in ipairs(list) do
        if d:IsValid() then
            local hidden = false
            pcall(function() hidden = d.bHidden end)
            if not hidden then
                local dd = nil
                pcall(function() dd = d.DrinkData end)
                if dd and dd:IsValid() then return true end
            end
        end
    end
    return false
end

-- 返回 主串("12,7,25"), 调试串
local function getBoardInfo()
    local glasses = getGlasses()

    if glasses and #glasses > 0 then
        -- 杯身数字面片不再是空白(Index 10) = 已经进入选杯阶段
        local revealed = false
        for _, it in ipairs(glasses) do
            if it.ones and it.ones ~= 10 then revealed = true; break end
        end

        -- 选酒阶段（酒瓶还在台上）且杯子还没画数字 → 不显示，避免把酒瓶阶段的数字当答案
        if revealed or (not drinksVisible()) then
            local parts, dbg = {}, {}
            for i, it in ipairs(glasses) do
                local a = getInt(it.dd, "Alcohol") or -1
                local f = getInt(it.dd, "FinalAlcohol") or -1
                local r = getInt(it.dd, "ResultAlcohol") or -1
                local v = a
                if v <= 0 then v = f end
                if v <= 0 then v = r end
                if v <= 0 then v = -1 end

                parts[#parts + 1] = tostring(v)
                dbg[#dbg + 1] = string.format("%d(a=%d t=%s o=%s)", v, a,
                    tostring(it.tens or "-"), tostring(it.ones or "-"))
            end
            return table.concat(parts, ","), table.concat(dbg, " ")
        end
    end

    return nil, nil
end

-- 原始明细，写盘用于校准
local function writeBoardDump()
    if not BR then return end
    local lines = {}

    -- 选杯阶段的玻璃杯
    local glasses = getGlasses()
    lines[#lines + 1] = "glasses=" .. tostring(glasses and #glasses or 0)
    if glasses then
        for i, it in ipairs(glasses) do
            lines[#lines + 1] = string.format(
                "   G%d a=%d f=%d r=%d x=%.1f z=%.1f tens=%s ones=%s known=%s %s",
                i, getInt(it.dd, "Alcohol") or -1, getInt(it.dd, "FinalAlcohol") or -1,
                getInt(it.dd, "ResultAlcohol") or -1, it.x, it.z,
                tostring(it.tens or "-"), tostring(it.ones or "-"), tostring(it.known),
                it.g:GetFullName())
        end
    end

    local boards = getBoards() or {}
    lines[#lines + 1] = "boards=" .. tostring(#boards)

    for bi, b in ipairs(boards) do
        if b:IsValid() then
            lines[#lines + 1] = string.format("board[%d] %s", bi, b:GetFullName())
            local arr = nil
            pcall(function() arr = b["Spawned Drinks"] end)
            local n = arrLen(arr)
            lines[#lines + 1] = "  Spawned Drinks n=" .. n
            for i = 1, n do
                local d = nil
                pcall(function() d = arr[i] end)
                if d and d:IsValid() then
                    local info = drinkInfo(d)
                    local digit, rawIdx = drinkDigit(d)
                    local ax, ay, az = vecOf(d)
                    local vx, vy, vz = visualPos(d)
                    lines[#lines + 1] = string.format(
                        "   #%d %s | id=%d a=%d f=%d r=%d def=%d bless=%d idx=%s digit=%s actor=(%.1f,%.1f,%.1f) vis=(%.1f,%.1f,%.1f)",
                        i, info.name, info.id, info.a, info.f, info.r, info.def, info.bless,
                        tostring(rawIdx or "-"), tostring(digit or "-"), ax, ay, az, vx, vy, vz)
                end
            end

            -- 另一个候选数据源：board 自己的 Drink Options
            local opts = nil
            pcall(function() opts = b["Drink Options"] end)
            local on = arrLen(opts)
            lines[#lines + 1] = "  Drink Options n=" .. on
            for i = 1, on do
                local o = nil
                pcall(function() o = opts[i] end)
                if o and o:IsValid() then
                    lines[#lines + 1] = string.format("   O%d a=%d f=%d r=%d def=%d %s",
                        i, getInt(o, "Alcohol") or -1, getInt(o, "FinalAlcohol") or -1,
                        getInt(o, "ResultAlcohol") or -1, getInt(o, "DefaultAlcohol") or -1,
                        o:GetFullName())
                end
            end

            local pts = nil
            pcall(function() pts = b["Points"] end)
            local pn = arrLen(pts)
            lines[#lines + 1] = "  Points n=" .. pn
            for i = 1, pn do
                local c = nil
                pcall(function() c = pts[i] end)
                if c and c:IsValid() then
                    local x, y, z = vecOf(c)
                    lines[#lines + 1] = string.format("   P%d %s pos=(%.1f,%.1f,%.1f)", i, c:GetFullName(), x, y, z)
                end
            end

            -- 当前槽位上的实际显示值
            local sorted = getBoardDrinks()
            if sorted and #sorted > 0 then
                local parts = {}
                for i = 1, #sorted do
                    local info = drinkInfo(sorted[i])
                    local digit, rawIdx = drinkDigit(sorted[i])
                    parts[#parts + 1] = string.format("slot%d=%s(idx=%s a=%d)",
                        i, tostring(digit or "?"), tostring(rawIdx or "-"), info.a)
                end
                lines[#lines + 1] = "  display L->R: " .. table.concat(parts, "  ")
            end
        end
    end

    local all = findAny(DrinkNames) or {}
    lines[#lines + 1] = "all_drinks=" .. tostring(#all)
    for i, d in ipairs(all) do
        if d:IsValid() then
            local info = drinkInfo(d)
            local x, y, z = vecOf(d)
            lines[#lines + 1] = string.format("   D%d %s | id=%d a=%d f=%d r=%d pos=(%.1f,%.1f,%.1f)",
                i, info.name, info.id, info.a, info.f, info.r, x, y, z)
        end
    end

    writeAtomic(BR.dir .. "/board_dump.txt", table.concat(lines, "\n"))
end

----------------------------------------------------------------------
-- 台面时间线：数值一变就记一条带时间戳的记录，方便和实际画面/操作对齐
----------------------------------------------------------------------
local History = {}
local LastHistKey = ""

local function recordHistory()
    if not BR then return end
    local list = getBoardDrinks()
    if not list or #list == 0 then return end

    local parts = {}
    for i = 1, #list do
        local info = drinkInfo(list[i])
        local digit, rawIdx = drinkDigit(list[i])
        parts[#parts + 1] = string.format("%d(idx=%s a=%d f=%d r=%d)",
            digit or -1, tostring(rawIdx or "-"), info.a, info.f, info.r)
    end
    local key = table.concat(parts, "  ")
    if key == LastHistKey then return end
    LastHistKey = key

    local stamp = ""
    pcall(function() stamp = os.date("%H:%M:%S") end)
    History[#History + 1] = string.format("%s  %s", stamp, key)
    if #History > 400 then table.remove(History, 1) end
    writeAtomic(BR.dir .. "/board_history.txt", table.concat(History, "\n"))
end

----------------------------------------------------------------------
-- 卡牌清单：把已加载的 SkillItem 资产 + 当前卡组写成 dump，供后续做卡牌管理
----------------------------------------------------------------------
local function textOf(ft)
    if ft == nil then return "" end
    local s = nil
    pcall(function() s = ft:ToString() end)
    if type(s) ~= "string" then s = tostring(ft) end
    return s
end

local function dumpCards()
    if not BR then return false end
    local lines = {}

    local sub = getSub()
    local deckIdx = {}
    local deckIds = {}
    local deckN = 0
    if sub then
        local arr = nil
        pcall(function() arr = sub.CurrentSkillItems end)
        local n = arrLen(arr)
        deckN = n
        lines[#lines + 1] = "deck=" .. n
        for i = 1, n do
            local c = nil
            pcall(function() c = arr[i] end)
            if c and c:IsValid() then
                local nm = nil
                pcall(function() nm = c.ItemName end)
                deckIdx[c:GetFullName()] = i
                local cid = getInt(c, "SkillItemID") or -1
                if cid >= 0 then deckIds[cid] = true end
                lines[#lines + 1] = string.format("  D%d id=%d name=%s", i,
                    getInt(c, "SkillItemID") or -1, textOf(nm))
            end
        end
    end

    local list = FindAllOf("BCS_SkillItemDataAsset") or {}
    lines[#lines + 1] = "cards=" .. #list
    for _, c in ipairs(list) do
        if c:IsValid() then
            local full = c:GetFullName()
            -- 卡组里存的是运行时副本（/Engine/Transient），列表里只保留原资产；
            -- 家族技能卡（FamSkill/）不是玩家的牌，也排除掉
            if not full:find("/Engine/Transient") and not full:find("FamSkill/") then
                local nm = nil
                pcall(function() nm = c.ItemName end)
                local decay = 0
                pcall(function() decay = c.HandCountDrawDecay end)
                local cid = getInt(c, "SkillItemID") or -1

                lines[#lines + 1] = string.format(
                    "  C id=%d enabled=%s special=%s draw=%d decay=%.2f reqAlc=%d pct=%s canSelect=%s sealed=%s inDeck=%d name=%s | %s",
                    cid,
                    tostring(getBool(c, "bIsEnabled")), tostring(getBool(c, "bIsSpecial")),
                    getInt(c, "RandomDrawRate") or -1, decay or 0,
                    getInt(c, "RequiredAlcohol") or -1,
                    tostring(getBool(c, "bRequiredAlcoholIsPercentage")),
                    tostring(getBool(c, "bCanSelect")),
                    tostring(getBool(c, "bIsSealed")),
                    (deckIds[cid] and 1 or 0),
                    textOf(nm), full)
            end
        end
    end

    writeAtomic(BR.dir .. "/cards_dump.txt", table.concat(lines, "\n"))

    -- 机器可读版本，给 UI 用。key=value 自描述，列顺序变了也不会串行
    local rows = { "deck=" .. tostring(deckN) }

    -- 持有卡组逐条（idx 从 1 开始，删除时按它定位）
    if sub then
        local arr = nil
        pcall(function() arr = sub.CurrentSkillItems end)
        local n = arrLen(arr)
        for i = 1, n do
            local c = nil
            pcall(function() c = arr[i] end)
            if c and c:IsValid() then
                local nm = nil
                pcall(function() nm = c.ItemName end)
                rows[#rows + 1] = string.format("D|idx=%d|id=%d|name=%s|path=%s",
                    i, getInt(c, "SkillItemID") or -1,
                    (textOf(nm):gsub("|", "/")), c:GetFullName())
            end
        end
    end

    for _, c in ipairs(list) do
        if c:IsValid() then
            local full = c:GetFullName()
            if not full:find("/Engine/Transient") and not full:find("FamSkill/") then
                local nm = nil
                pcall(function() nm = c.ItemName end)
                local cid = getInt(c, "SkillItemID") or -1
                rows[#rows + 1] = string.format(
                    "C|id=%d|name=%s|draw=%d|req=%d|sel=%d|en=%d|sealed=%d|deck=%d|path=%s",
                    cid,
                    (textOf(nm):gsub("|", "/")),
                    getInt(c, "RandomDrawRate") or -1,
                    getInt(c, "RequiredAlcohol") or -1,
                    (getBool(c, "bCanSelect") and 1 or 0),
                    (getBool(c, "bIsEnabled") and 1 or 0),
                    (getBool(c, "bIsSealed") and 1 or 0),
                    (deckIds[cid] and 1 or 0),
                    full)
            end
        end
    end
    writeAtomic(BR.dir .. "/cards.txt", table.concat(rows, "\n"))
    return true
end

----------------------------------------------------------------------
-- 卡牌增删（先只做"当前卡组"的进出，资产本身不动）
----------------------------------------------------------------------
local function findCardById(id)
    local list = FindAllOf("BCS_SkillItemDataAsset") or {}
    local fallback = nil
    for _, c in ipairs(list) do
        if c:IsValid() and (getInt(c, "SkillItemID") or -1) == id then
            local full = c:GetFullName()
            -- 家族技能卡（FamSkill/）的 ID 和玩家卡会撞车（比如双倍=1=查验），必须排除
            if not full:find("FamSkill/") then
                if not full:find("/Engine/Transient") then return c end   -- 优先原资产
                fallback = fallback or c
            end
        end
    end
    return fallback
end

local function doCardAdd(id)
    local sub = getSub()
    if not sub then return false, "save subsystem not found" end
    local card = findCardById(id)
    if not card then return false, "card not loaded yet (not seen in game)" end
    local ok = pcall(function() sub:AddCurrentSkillItem(card) end)
    if ok then dumpCards() end
    return ok, ok and nil or "AddCurrentSkillItem failed"
end

-- 按资产全名找卡（ID 会撞车：比如 双倍 和 查验 都是 1）
local function findCardByPath(path)
    path = tostring(path or "")
    if path == "" then return nil end
    local list = FindAllOf("BCS_SkillItemDataAsset") or {}
    for _, c in ipairs(list) do
        if c:IsValid() then
            local f = c:GetFullName()
            if f == path then return c end
            if #f >= #path and f:sub(-#path) == path then return c end
        end
    end
    return nil
end

local function doCardAddByPath(path)
    local sub = getSub()
    if not sub then return false, "save subsystem not found" end
    local card = findCardByPath(path)
    if not card then return false, "asset not found" end
    local ok = pcall(function() sub:AddCurrentSkillItem(card) end)
    if ok then dumpCards() end
    return ok, ok and nil or "AddCurrentSkillItem failed"
end

-- 删除按"卡组下标"定位：卡组里是运行时副本，按 ID 找不到同一个对象
local function doCardRemove(idx)
    local sub = getSub()
    if not sub then return false, "save subsystem not found" end
    local arr = nil
    pcall(function() arr = sub.CurrentSkillItems end)
    local n = arrLen(arr)
    if not idx or idx < 1 or idx > n then
        return false, string.format("index out of range (%d cards now)", n)
    end
    local card = nil
    pcall(function() card = arr[idx] end)
    if not card or not card:IsValid() then return false, "cannot get card" end

    local ok = pcall(function() sub:RemoveCurrentSkillItem(card) end)
    if ok then dumpCards() end
    return ok, ok and nil or "RemoveCurrentSkillItem failed"
end

-- 设置卡牌等级（rank 1~4）—— 已弃用：游戏里等级随醉酒度自动升降，不由存档 rank 决定
local function doCardRank(id, rank)
    local sub = getSub()
    if not sub then return false, "save subsystem not found" end
    if rank < 1 then rank = 1 end
    if rank > 4 then rank = 4 end
    local ok = pcall(function() sub:SetSkillRank(id, rank) end)
    if ok then dumpCards() end
    return ok, ok and nil or "SetSkillRank failed"
end

-- 试探加载：按命名规律枚举卡牌资产路径，看 pak 里到底有哪些（找不到就返回 nil）
local ScanDone = false
local function scanCards()
    if ScanDone or not BR then return end
    ScanDone = true

    local base = "/Game/Bacchus/Gameplay/MainGame/SkillItem/DA_SkillItemV2_"
    local lines = {}
    local seen = {}
    local hit = 0

    local function tryLoad(name)
        if seen[name] then return end
        seen[name] = true

        local obj = nil
        pcall(function() obj = LoadAsset(base .. name .. "." .. name) end)
        if obj and obj:IsValid() then
            hit = hit + 1
            local nm = nil
            pcall(function() nm = obj.ItemName end)
            lines[#lines + 1] = string.format("%-22s  id=%-5s  %s", name,
                tostring(getInt(obj, "SkillItemID")), textOf(nm))
        end
    end

    -- 已知的 0001~0010
    for i = 1, 10 do tryLoad(string.format("DA_SkillItemV2_%04d", i)) end
    -- 族号 + 等级：01xx..20xx，等级 1..4
    for a = 1, 20 do
        for b = 1, 4 do
            tryLoad(string.format("DA_SkillItemV2_%02d%02d", a, b))
        end
    end

    table.sort(lines)
    writeAtomic(BR.dir .. "/scan.txt",
        "hits: " .. hit .. "\n" .. table.concat(lines, "\n"))
end

-- 手牌里每张卡的 rank（游戏真正用来显示等级的地方）
local function dumpHand()
    if not BR then return end
    local dr = Cache.PlayerActor
    if not dr or not dr:IsValid() then return end

    local sc = nil
    pcall(function() sc = dr.DrinkerSkill end)
    if not sc or not sc:IsValid() then return end

    local lines = {}
    for _, arrName in ipairs({ "BuffSkills", "ActiveSkills" }) do
        local arr = nil
        pcall(function() arr = sc[arrName] end)
        local n = arrLen(arr)
        lines[#lines + 1] = arrName .. "=" .. n
        for i = 1, n do
            local e = nil
            pcall(function() e = arr[i] end)
            if e then
                local r, nm = -1, ""
                pcall(function() r = e.Rank end)
                pcall(function() nm = e.SkillData.SkillName end)
                lines[#lines + 1] = string.format("  %d  rank=%s  name=%s",
                    i, tostring(r), textOf(nm))
            end
        end
    end
    writeAtomic(BR.dir .. "/hand.txt", table.concat(lines, "\n"))
end

----------------------------------------------------------------------
-- 配置与写入动作
----------------------------------------------------------------------
local CFG = {
    coin     = { lock = false, value = 0 },
    lp       = { lock = false, value = 0 },
    amax     = { lock = false, value = 0 },
    alc      = { lock = false, value = 0 },
    fam_alc  = { lock = false, value = 0 },
    fam_amax = { lock = false, value = 0 },
}
local LastSeq = -1
local LastErr = ""

local function doSetCoin(v)
    local sub = getSub()
    if not sub then return false, "save subsystem not found (still on title screen?)" end
    if try(function() sub:SetCoin(v) end) then return true end
    if setInt(sub, "CurrentCoins", v) then return true end
    return false, "SetCoin failed"
end

-- 蜡烛 = 剩余生命数（LP）：游戏里上限 3，喝吐一次减 1
local function doSetLP(v)
    local sub = getSub()
    if not sub then return false, "save subsystem not found" end
    if try(function() sub:SetLP(v) end) then return true end
    if setInt(sub, "CurrentLP", v) then return true end
    return false, "SetLP failed"
end

-- 画面上的血条读的是百分比字段，光改 AlcoholCurrent 不会刷新，所以两个都写
local function setDrinkerAlcohol(st, v)
    if not st then return false end

    local maxv = getInt(st, "AlcoholMax") or 0
    if type(maxv) ~= "number" or maxv <= 0 then maxv = 1 end

    -- 先探明百分比字段是 0~1 还是 0~100
    local cur = getInt(st, "AlcoholCurrent") or 0
    local p = nil
    pcall(function() p = st.AlcoholCurrentPercent end)
    local scale = 1
    if type(p) == "number" and type(cur) == "number" and maxv > 0 then
        local expect = cur / maxv          -- 0~1 的预期值
        if expect > 0 and p > expect * 2 then scale = 100 end
    end

    -- true = 走带效果的分支，会触发 delegate / 刷新 UI
    local ok = try(function() st:SetCurrentAlcohol(v, true) end)
    if not ok then try(function() st:SetCurrentAlcohol(v, false) end) end

    setInt(st, "AlcoholCurrent", v)
    setInt(st, "AlcoholCurrentPercent", (v / maxv) * scale)
    return true
end

local function doSetAlcoholMax(v)
    local sub = getSub()
    local pst = getStatuses()
    if not sub and not pst then return false, "target not found" end
    if sub then
        try(function() sub:SetAlcoholMax(v) end)
        setInt(sub, "CurrentAlcoholMax", v)
        -- 实际生效值 = CurrentAlcoholMax + PersistentAlcoholMaxBonus，必须把 bonus 清零
        setInt(sub, "PersistentAlcoholMaxBonus", 0)
    end
    if pst then
        try(function() pst:SetAlcoholMax(v) end)
        setInt(pst, "AlcoholMax", v)
    end
    return true
end

local function doSetAlcoholCurrent(v)
    local pst = getStatuses()
    if not pst then return false, "not in a match" end
    setDrinkerAlcohol(pst, v)
    return true
end

local function doSetFamAlcohol(v)
    local _, fst = getStatuses()
    if not fst then return false, "opponent not found" end
    setDrinkerAlcohol(fst, v)
    return true
end

local function doSetFamAlcoholMax(v)
    local _, fst = getStatuses()
    if not fst then return false, "opponent not found" end
    try(function() fst:SetAlcoholMax(v) end)
    setInt(fst, "AlcoholMax", v)
    return true
end

-- 改单杯度数：每只杯子的 DrinkData 都是游戏单独复制的副本，改它只影响这一杯
local function doSetGlassValue(slot, value)
    local glasses = getGlasses()
    if not glasses or #glasses == 0 then return false, "no glasses on board" end

    local it = glasses[slot]
    if not it then return false, "slot out of range (" .. #glasses .. " glasses)" end

    local ok = pcall(function() it.dd.Alcohol = value end)
    -- 一并改掉派生字段，避免游戏读的是结算后的值
    pcall(function() it.dd.DefaultAlcohol = value end)
    pcall(function() it.dd.FinalAlcohol = value end)
    pcall(function() it.dd.ResultAlcohol = value end)

    if not ok then return false, "write failed" end
    return true
end

----------------------------------------------------------------------
-- 应用 UI 指令
----------------------------------------------------------------------
local function applyConfig(t)
    local function num(k)
        local v = t[k]
        if v == nil or v == "" then return nil end
        return tonumber(v)
    end
    local function flag(k) return t[k] == "1" end

    local ok, err

    local c = num("coin")
    if c then
        CFG.coin.value, CFG.coin.lock = c, flag("coin_lock")
        ok, err = doSetCoin(c)
    end

    local lp = num("lp")
    if lp then
        CFG.lp.value, CFG.lp.lock = lp, flag("lp_lock")
        ok, err = doSetLP(lp)
    end

    local a = num("amax")
    if a then
        CFG.amax.value, CFG.amax.lock = a, flag("amax_lock")
        ok, err = doSetAlcoholMax(a)
    end

    local b = num("alc")
    if b then
        CFG.alc.value, CFG.alc.lock = b, flag("alc_lock")
        ok, err = doSetAlcoholCurrent(b)
    end

    local fa = num("fam_alc")
    if fa then
        CFG.fam_alc.value, CFG.fam_alc.lock = fa, flag("fam_alc_lock")
        ok, err = doSetFamAlcohol(fa)
    end

    local fm = num("fam_amax")
    if fm then
        CFG.fam_amax.value, CFG.fam_amax.lock = fm, flag("fam_amax_lock")
        ok, err = doSetFamAlcoholMax(fm)
    end

    local gslot = num("glass")
    local gval = num("glass_val")
    if gslot and gval then
        ok, err = doSetGlassValue(gslot, gval)
    end

    -- 按资产路径加卡（推荐：ID 会重复）
    local cpath = t["card_add_path"]
    if cpath and cpath ~= "" then
        local n = 0
        for p in cpath:gmatch("[^,]+") do
            local ok2, err2 = doCardAddByPath(p)
            if ok2 then n = n + 1 else err = err2 end
        end
        if n > 0 then err = nil end
    end

    -- card_add 支持逗号分隔的批量 ID
    local cadd = t["card_add"]
    if cadd and cadd ~= "" then
        local n = 0
        for idStr in cadd:gmatch("%d+") do
            local id = tonumber(idStr)
            if id then
                local ok2, err2 = doCardAdd(id)
                if ok2 then n = n + 1 else err = err2 end
            end
        end
        if n > 0 then err = nil end
    end

    local crem = t["card_remove"]
    if crem and crem ~= "" then
        -- 支持逗号分隔的多个下标；从大到小删，避免下标错位
        local idxs = {}
        for s in crem:gmatch("%d+") do idxs[#idxs + 1] = tonumber(s) end
        table.sort(idxs, function(a, b) return a > b end)
        local n = 0
        for _, idx in ipairs(idxs) do
            local ok2, err2 = doCardRemove(idx)
            if ok2 then n = n + 1 else err = err2 end
        end
        if n > 0 then err = nil end
    end

    if err then LastErr = tostring(err) else LastErr = "" end
    log("applied seq=%s coin=%s amax=%s alc=%s fam=%s/%s",
        tostring(t.seq), tostring(c), tostring(a), tostring(b), tostring(fa), tostring(fm))
end

----------------------------------------------------------------------
-- 锁定执行
----------------------------------------------------------------------
local function enforceLocks()
    local sub = getSub()
    local pst, fst = getStatuses()

    if CFG.coin.lock and sub then
        local cur = getInt(sub, "CurrentCoins")
        if cur ~= CFG.coin.value then doSetCoin(CFG.coin.value) end
    end

    if CFG.lp.lock and sub then
        local cur = getInt(sub, "CurrentLP")
        if cur ~= CFG.lp.value then doSetLP(CFG.lp.value) end
    end

    if CFG.amax.lock and (sub or pst) then
        local cur = (pst and getInt(pst, "AlcoholMax")) or (sub and getInt(sub, "CurrentAlcoholMax"))
        if cur ~= CFG.amax.value then doSetAlcoholMax(CFG.amax.value) end
    end

    if CFG.alc.lock and pst then
        local cur = getInt(pst, "AlcoholCurrent")
        if cur ~= CFG.alc.value then doSetAlcoholCurrent(CFG.alc.value) end
    end

    if CFG.fam_alc.lock and fst then
        local cur = getInt(fst, "AlcoholCurrent")
        if cur ~= CFG.fam_alc.value then doSetFamAlcohol(CFG.fam_alc.value) end
    end

    if CFG.fam_amax.lock and fst then
        local cur = getInt(fst, "AlcoholMax")
        if cur ~= CFG.fam_amax.value then doSetFamAlcoholMax(CFG.fam_amax.value) end
    end
end

----------------------------------------------------------------------
-- 状态回写
----------------------------------------------------------------------
local function writeState()
    if not BR then return false end
    local sub = getSub()
    local pst, fst = getStatuses()
    -- 进对局后清掉"not in a match"这类过期错误，否则 UI 会一直挂着旧提示
    if LastErr == "not in a match" and pst then LastErr = "" end
    local board, boardDbg = getBoardInfo()
    local lines = {
        "seq=" .. tostring(LastSeq),
        "tick=" .. tostring(TickCount),
        "alive=" .. bool01(sub ~= nil or pst ~= nil),
        "subsystem=" .. bool01(sub ~= nil),
        "player=" .. bool01(pst ~= nil),
        "fam=" .. bool01(fst ~= nil),
        "coin=" .. tostring(getInt(sub, "CurrentCoins") or -1),
        "lp=" .. tostring(getInt(sub, "CurrentLP") or -1),
        "lp_max=" .. tostring(getInt(sub, "CurrentMaxLP") or -1),
        -- 画面上显示的上限 = CurrentAlcoholMax + PersistentAlcoholMaxBonus
        "amax=" .. tostring((getInt(sub, "CurrentAlcoholMax") or 0) + (getInt(sub, "PersistentAlcoholMaxBonus") or 0)),
        "amax_bonus=" .. tostring(getInt(sub, "PersistentAlcoholMaxBonus") or -1),
        "alc=" .. tostring(getInt(pst, "AlcoholCurrent") or -1),
        "alc_max=" .. tostring(getInt(pst, "AlcoholMax") or -1),
        "fam_alc=" .. tostring(getInt(fst, "AlcoholCurrent") or -1),
        "fam_amax=" .. tostring(getInt(fst, "AlcoholMax") or -1),
        "board=" .. (board or ""),
        "board_dbg=" .. (boardDbg or ""),
        "lock_coin=" .. bool01(CFG.coin.lock),
        "lock_lp=" .. bool01(CFG.lp.lock),
        "lock_amax=" .. bool01(CFG.amax.lock),
        "lock_alc=" .. bool01(CFG.alc.lock),
        "lock_fam_alc=" .. bool01(CFG.fam_alc.lock),
        "lock_fam_amax=" .. bool01(CFG.fam_amax.lock),
        "err=" .. ((LastErr ~= "" and LastErr) or "-"),
    }
    return writeAtomic(BR.state, table.concat(lines, "\n"))
end

----------------------------------------------------------------------
-- 主循环
----------------------------------------------------------------------
local function tickBody()
    TickCount = TickCount + 1

    -- 桥接目录还没找到时，每 10 个 tick 重试一次（UI 启动后可能才创建目录）
    if not BR and TickCount % 10 == 0 then
        BR = resolveBridge()
        if BR then
            log("bridge resolved: %s", BR.dir)
        end
    end

    if BR then
        local text = readFile(BR.cmd)
        if text then
            local t = parseKV(text)
            local seq = tonumber(t.seq or "-1")
            if seq and seq ~= LastSeq then
                LastSeq = seq
                applyConfig(t)
            end
        end
    end

    enforceLocks()

    if TickCount % 2 == 0 then
        writeState()
    end
    if TickCount % 10 == 0 then
        writeBoardDump()
        recordHistory()
    end
    if TickCount % 200 == 0 then
        dumpCards()
        dumpHand()
    end
    if TickCount == 40 then
        scanCards()
    end
end

local TickErrorLogged = false

local function tick()
    ExecuteInGameThread(function()
        local ok, err = pcall(tickBody)
        if not ok and not TickErrorLogged then
            TickErrorLogged = true
            log("tick error: %s", tostring(err))
        end
    end)
end

----------------------------------------------------------------------
-- 控制台命令（备用/调试）
----------------------------------------------------------------------
local function reg(name, fn)
    pcall(function()
        RegisterConsoleCommandHandler(name, function(full, params, output)
            local ok, msg = pcall(fn, params)
            if not ok then msg = "error: " .. tostring(msg) end
            if type(msg) == "string" and msg ~= "" then log("%s", msg) end
            return true
        end)
    end)
end

local function argNum(params, i, d)
    if params and params[i] then return tonumber(params[i]) or d end
    return d
end

reg("bcs_status", function()
    local sub = getSub()
    local pst, fst = getStatuses()
    return string.format("sub=%s player=%s fam=%s | coin=%s amax=%s | me %s/%s | fam %s/%s",
        bool01(sub ~= nil), bool01(pst ~= nil), bool01(fst ~= nil),
        tostring(getInt(sub, "CurrentCoins")), tostring(getInt(sub, "CurrentAlcoholMax")),
        tostring(getInt(pst, "AlcoholCurrent")), tostring(getInt(pst, "AlcoholMax")),
        tostring(getInt(fst, "AlcoholCurrent")), tostring(getInt(fst, "AlcoholMax")))
end)

-- 诊断：桥接目录到底解析到哪里、io/os 是否可用
reg("bcs_diag", function()
    local out = {}
    out[#out + 1] = "io=" .. type(io) .. "  os=" .. type(os) .. "  debug=" .. type(debug)
    if os.getenv then
        out[#out + 1] = "LOCALAPPDATA=" .. tostring(os.getenv("LOCALAPPDATA"))
        out[#out + 1] = "TEMP=" .. tostring(os.getenv("TEMP"))
    end
    if os.getenv then
        out[#out + 1] = "PUBLIC=" .. tostring(os.getenv("PUBLIC"))
    end
    out[#out + 1] = "chosen=" .. (BR and BR.dir or "NONE")
    for _, line in ipairs(BRTried) do
        out[#out + 1] = line
    end
    return table.concat(out, "\n")
end)

reg("bcs_coin", function(p)
    local v = argNum(p, 1, nil)
    if not v then return "usage: bcs_coin <n>" end
    local ok, err = doSetCoin(v)
    if not ok then return err end
    return string.format("coin -> %d", v)
end)

reg("bcs_lp", function(p)
    local v = argNum(p, 1, nil)
    if not v then return "usage: bcs_lp <n>  (candles = remaining lives, default max 3)" end
    local ok, err = doSetLP(v)
    if not ok then return err end
    return string.format("candles -> %d", v)
end)

reg("bcs_amax", function(p)
    local v = argNum(p, 1, nil)
    if not v then return "usage: bcs_amax <n>" end
    doSetAlcoholMax(v)
    return string.format("amax -> %d", v)
end)

reg("bcs_alc", function(p)
    local v = argNum(p, 1, nil)
    if not v then return "usage: bcs_alc <n>" end
    local ok, err = doSetAlcoholCurrent(v)
    if not ok then return err end
    return string.format("alc -> %d", v)
end)

reg("bcs_fam", function(p)
    local v = argNum(p, 1, nil)
    if not v then return "usage: bcs_fam <n>" end
    local ok, err = doSetFamAlcohol(v)
    if not ok then return err end
    return string.format("fam alc -> %d", v)
end)

reg("bcs_board", function()
    writeBoardDump()
    local list = getBoardDrinks()
    if not list then return "no glasses on board (not in drink-selection phase?)" end
    local out = { string.format("board: %d glasses", #list) }
    for i, d in ipairs(list) do
        local info = drinkInfo(d)
        local digit, rawIdx = drinkDigit(d)
        out[#out + 1] = string.format("  #%d shown=%s (material Index=%s, data Alcohol=%d, Final=%d, Result=%d)",
            i, tostring(digit or "?"), tostring(rawIdx or "-"), info.a, info.f, info.r)
    end
    return table.concat(out, "\n") .. "\nfull detail written to bridge/board_dump.txt"
end)

reg("bcs_setglass", function(p)
    local slot = argNum(p, 1, nil)
    local v = argNum(p, 2, nil)
    if not slot or not v then return "usage: bcs_setglass <1-3> <degrees>" end
    local ok, err = doSetGlassValue(slot, v)
    if not ok then return err end
    return string.format("glass %d degrees -> %d", slot, v)
end)

reg("bcs_scan", function()
    ScanDone = false
    scanCards()
    return "scan done, see bridge/scan.txt"
end)

reg("bcs_card_add", function(p)
    local id = argNum(p, 1, nil)
    if not id then return "usage: bcs_card_add <SkillItemID>" end
    local ok, err = doCardAdd(id)
    return ok and string.format("added to deck: id=%d", id) or err
end)

reg("bcs_card_remove", function(p)
    local idx = argNum(p, 1, nil)
    if not idx then return "usage: bcs_card_remove <deck index>" end
    local ok, err = doCardRemove(idx)
    return ok and string.format("removed from deck: #%d", idx) or err
end)

reg("bcs_card_dump", function()
    dumpCards()
    return "written to bridge/cards_dump.txt"
end)

reg("bcs_cards", function()
    local list = FindAllOf("BCS_SkillItemDataAsset") or {}
    local n = 0
    local out = {}
    for _, c in ipairs(list) do
        if c:IsValid() then
            n = n + 1
            out[#out + 1] = string.format("%d) ID=%s %s", n,
                tostring(getInt(c, "SkillItemID")), c:GetFullName())
        end
    end
    return string.format("cards %d\n%s", n, table.concat(out, "\n"))
end)

----------------------------------------------------------------------
-- 启动
----------------------------------------------------------------------
if BR then
    log("bridge OK -> %s", BR.dir)
else
    log("bridge NOT FOUND. expected C:\\Users\\Public\\BCS_Trainer\\bridge ; run bcs_diag in console")
end
log("console: bcs_status / bcs_diag / bcs_coin / bcs_amax / bcs_alc / bcs_fam / bcs_board / bcs_cards")

ExecuteInGameThread(writeState)
LoopAsync(TICK_MS, tick)
