--[[======================================================================
 |  WUBER TABLET -- single file build
 |  Feature 1: rate-limited bulk invites + auto-accept (no popup)
 |  Feature 2: your Wuber summon spot forced to index #1 of every list
 |  Feature 3: keep-alive "bump" re-fires add/update/sync so spot is freshest
 |  Feature 4: record + replay any Wuber call N times / looped
 |  Slash  : /wt   /wtablet   /wtz
 ======================================================================]]

local ADDON_NAME = "WuberTablet"
_G[ADDON_NAME]   = _G[ADDON_NAME] or {}
local WA         = _G[ADDON_NAME]

---------------------------------------------------------------- locals
local tinsert, tremove = table.insert, table.remove
local floor, ceil      = math.floor, math.ceil
local Min = function(a, b) return a < b and a or b end
local Max = function(a, b) return a > b and a or b end
local unpack = (_G.table and _G.table.unpack) or _G.unpack

-- WoW Forever / retail aliases: only create a global when the client lacks it.
-- (Locals would bust Lua's 200-locals-per-chunk limit in this single file, and writing
-- globals Blizzard secure code reads can carry this file's taint into protected calls
-- such as SetPreferredGamepadInteractTarget at VARIABLES_LOADED. On clients that still
-- provide these, this file writes no globals at all; tinsert/tremove above are locals.)
if _G.strlower == nil then _G.strlower = string.lower end
if _G.strupper == nil then _G.strupper = string.upper end
if _G.strsub   == nil then _G.strsub   = string.sub   end
if _G.strfind  == nil then _G.strfind  = string.find  end
if _G.gsub     == nil then _G.gsub     = string.gsub  end
if _G.gmatch   == nil then _G.gmatch   = string.gmatch end

WA.Name, WA.Version = ADDON_NAME, "2.0.3"
WA.Modules, WA.Log, WA.Bus, WA.Tickers = {}, {}, {}, {}
WA.LogMax = 300
WA.UIRefresh = false
WA.Session = { invites = 0, errors = 0, bumps = 0, replays = 0, forced = 0 }

-------------------------------------------------------------- event frame
WA.EventFrame = CreateFrame("Frame")
WA.EventFrame:SetScript("OnEvent", function(_, event, ...)
    if event == "ADDON_LOADED" then
        local who = ...
        if who == ADDON_NAME then
            WA.Bootstrap()
        end
        -- no work on Wuber's ADDON_LOADED: timers/module init wait for PLAYER_LOGIN
        -- (after VARIABLES_LOADED), so this file's closures never run inside that
        -- cascade and taint Blizzard's protected login calls.
    elseif event == "PLAYER_LOGIN" then
        WA._pinfo = nil
        if WA.InitDB then WA.InitDB() end
        if WA.StartModules then WA.StartModules() end
    end
    WA.Fire(event, ...)
end)
WA.EventFrame:RegisterEvent("ADDON_LOADED")
WA.EventFrame:RegisterEvent("PLAYER_LOGIN")

----------------------------------------------------------------- output
function WA.Dump(v, depth, limit)
    if type(v) ~= "table" then
        if type(v) == "string" and #v > 48 then return '"' .. v:sub(1, 48) .. '..."' end
        return tostring(v)
    end
    depth, limit = depth or 0, limit or 6
    if depth >= 3 then return "{...}" end
    local out, i = {}, 0
    for k, val in pairs(v) do
        i = i + 1
        if i > limit then out[#out + 1] = "..."; break end
        out[#out + 1] = tostring(k) .. "=" .. WA.Dump(val, depth + 1, limit)
    end
    return "{" .. table.concat(out, ", ") .. "}"
end

function WA.Print(...)
    local parts = {}
    for i = 1, select("#", ...) do
        local v = select(i, ...)
        parts[i] = (type(v) == "table") and WA.Dump(v) or tostring(v)
    end
    print("|cffF9C53EWuber Tablet|r|cff6F6990:|r " .. table.concat(parts, " "))
end

function WA.LogAdd(msg)
    local L = WA.Log
    tinsert(L, string.format("|cff6F6990%s|r %s", date("%H:%M:%S"), tostring(msg)))
    while #L > WA.LogMax do tremove(L, 1) end
    WA.UIRefresh = true
end

---------------------------------------------------------------- helpers
function WA.Call(fn, ...)
    if type(fn) ~= "function" then return nil end
    local res = { pcall(fn, ...) }
    if not tremove(res, 1) then
        WA.Session.errors = WA.Session.errors + 1
        WA.LogAdd("|cffFF5C7Aerr|r " .. tostring(res[1]))
        return nil
    end
    return unpack(res)
end

function WA.Try(list, ...)
    if type(list) ~= "table" then return nil end
    for i = 1, #list do
        if type(list[i]) == "function" then
            local res = { pcall(list[i], ...) }
            if res[1] then return unpack(res, 2) end
        end
    end
    return nil
end

function WA.Copy(src)
    if type(src) ~= "table" then return src end
    local dst = {}
    for k, v in pairs(src) do dst[k] = WA.Copy(v) end
    return dst
end

function WA.Merge(dst, defaults)
    if type(dst) ~= "table" or type(defaults) ~= "table" then return dst end
    for k, v in pairs(defaults) do
        if dst[k] == nil then
            dst[k] = (type(v) == "table") and WA.Copy(v) or v
        elseif type(v) == "table" and type(dst[k]) == "table" then
            WA.Merge(dst[k], v)
        end
    end
    return dst
end

function WA.IsLoaded(name)
    if C_AddOns and C_AddOns.IsAddOnLoaded then return C_AddOns.IsAddOnLoaded(name) end
    if _G.IsAddOnLoaded then return _G.IsAddOnLoaded(name) end
    return _G[name] ~= nil
end

-- Timers/tickers are NOT started at file-load / ADDON_LOADED time: our closures firing
-- during the VARIABLES_LOADED + PLAYER_LOGIN cascade put this file's taint into that
-- execution window, and Blizzard protected calls in it (e.g. the gamepad interact
-- target setup in MainActionBarFrame) then fail with ADDON_ACTION_FORBIDDEN blaming
-- WuberTablet. Everything queues here and starts on PLAYER_LOGIN (WA.StartModules).
function WA._Defer(kind, sec, fn)
    WA._deferred = WA._deferred or {}
    WA._deferred[#WA._deferred + 1] = { kind = kind, sec = sec, fn = fn }
end

function WA._StartTimers()
    if WA._started then return end
    WA._started = true
    local pending = WA._deferred or {}
    WA._deferred = {}
    for _, t in ipairs(pending) do
        if t.kind == "every" then WA.Every(t.sec, t.fn)
        elseif C_Timer and C_Timer.After then C_Timer.After(t.sec, t.fn) end
    end
end

function WA.After(sec, fn)
    if not WA._started then WA._Defer("after", sec, fn) return end
    if C_Timer and C_Timer.After then return C_Timer.After(sec, fn) end
    local f, acc = CreateFrame("Frame"), 0
    f:SetScript("OnUpdate", function(_, e)
        acc = acc + e
        if acc >= sec then f:SetScript("OnUpdate", nil); f:Hide(); fn() end
    end)
    tinsert(WA.Tickers, f)
end

function WA.Every(sec, fn)
    if not WA._started then WA._Defer("every", sec, fn) return function() end end
    sec = Max(sec or 0.05, 0.01)
    if C_Timer and C_Timer.NewTicker then
        local h = C_Timer.NewTicker(sec, fn)
        return function() if h then h:Cancel() end end
    end
    local f, acc = CreateFrame("Frame"), 0
    f:SetScript("OnUpdate", function(_, e)
        acc = acc + e
        while acc >= sec do acc = acc - sec; fn() end
    end)
    tinsert(WA.Tickers, f)
    return function() f:SetScript("OnUpdate", nil) end
end

----------------------------------------------------------------- player
function WA.PlayerInfo()
    if WA._pinfo then return WA._pinfo end
    local name, realm = UnitName("player")
    if not name or name == "" then return nil end
    local nrealm = realm or ""
    if _G.GetNormalizedRealmName then
        local ok, nr = pcall(_G.GetNormalizedRealmName)
        if ok and nr and nr ~= "" then nrealm = nr end
    end
    WA._pinfo = { name = name, realm = nrealm,
                  full = (nrealm ~= "") and (name .. "-" .. nrealm) or name,
                  key  = strlower(name .. "-" .. nrealm) }
    return WA._pinfo
end

function WA.ProfileKey()
    local p = WA.PlayerInfo()
    return p and p.key or "unknown"
end

------------------------------------------------------------------- bus
function WA.On(event, fn)
    WA.Bus[event] = WA.Bus[event] or {}
    tinsert(WA.Bus[event], fn)
end

function WA.Fire(event, ...)
    local subs = WA.Bus[event]
    if not subs then return end
    for i = 1, #subs do WA.Call(subs[i], ...) end
end

function WA.Register(mod)
    mod.name = mod.name or ("mod#" .. (#WA.Modules + 1))
    WA.Modules[mod.name] = mod
    if mod.events then
        for _, ev in ipairs(mod.events) do WA.EventFrame:RegisterEvent(ev) end
    end
    return mod
end

--=======================================================================
--  CONFIG
--=======================================================================
local DEFAULTS = {
    enabled = true,

    invite = {
        enabled       = true,
        rate          = 8,
        burst         = 4,
        tick          = 0.10,
        maxMembers    = 0,
        autoAccept    = true,
        autoRaid      = false,
        dedupe        = true,
        logChat       = false,
        whisperFilter = "",
        sources       = { whisper = true, party = true, lfg = true,
                          wuber = true, friends = false, guild = false },
    },

    spot = {
        enabled       = true,
        forceFirst    = true,
        autoSelect    = true,
        bump          = 2.0,
        priorityValue = 999999,
        ownerKeys = { "owner", "ownerName", "player", "playerName", "summoner",
                      "summonerName", "caster", "creator", "author", "name", "nick", "unit", "char" },
        nameKeys  = { "name", "fullName", "playerName", "ownerName", "summonerName", "unit" },
        prioKeys  = { "priority", "weight", "score", "value", "rank", "sort", "order", "rating" },
        refreshLabels = "refresh|update|sync|ping|keepalive|keep|touch|add|create|upsert|save|register|set",
        selectLabels  = "select|use|join|goto|go|enter|accept|confirm|teleport|tp|travel|start|cast",
    },

    hook = {
        enabled   = false,   -- OFF by default: wrapping Wuber functions taints its secure buttons
        wrapLabels = "refresh|update|sync|add|create|upsert|save|register|sorted|sort|list|openfor|demand|summary|full|heard|now|select|use|join|goto|go|enter|accept|confirm|teleport|travel|start|cast",
        log       = true,
        storeArgs = true,
        depth     = 2,
        postSort  = true,
        maxCalls  = 600,
        prefixes  = { "wuber", "wb" },
        skip      = "db,DB,config,Config,cfg,media,Media,texture,textures,icons,colors,fonts,sounds,defaults,Defaults,api,API",
    },

    play = { delay = 0.05, count = 5, loop = false },
    sniper = {
        enabled    = true,   -- aggressive public-chat sniper: instant whisper + invite on summon requests
        whisper    = true,
        invite     = true,
        gap        = 0.75,   -- min seconds between whisper-backs (chat throttle safety)
        repeatMins = 3,      -- whisper the same asker again after this many minutes
        undercutPct = 5,     -- undercut the spot's market fare by this % in the offer
        blacklist  = "",     -- comma-separated names never to snipe
        alert      = true,   -- print/log each snipe
        channels   = { trade = true, general = true, lfg = true, world = true, say = true, yell = true },
    },
    advisor = { alert = true },
    sim  = { place = "", locks = 1, clickers = 2, summonTime = 10, clickRate = 10, speed = 1,
             autoSummon = true, autoClick = true, snipe = true, snipeAggro = 100, running = false },
    ui   = { minimap = true, w = 1040, h = 720 },
}

local function BuildSkipSet()
    WA._skip = {}
    for w in gmatch(tostring(WA.db.hook.skip), "[^,]+") do
        local t = gsub(gsub(w, "^%s+", ""), "%s+$", "")
        if t ~= "" then WA._skip[t] = true end
    end
end

-- the UI is created at file load (before SavedVariables exist and before WA.Bootstrap runs),
-- so give the widgets a default table to read; WA.InitDB swaps in the real profile later
WA.db = WA.Merge({}, WA.Copy(DEFAULTS))

function WA.InitDB()
    WuberTabletDB     = WuberTabletDB     or {}
    WuberTabletCharDB = WuberTabletCharDB or {}
    WuberTabletDB.profiles = WuberTabletDB.profiles or {}

    local key  = WA.ProfileKey()
    local prof = WuberTabletDB.profiles[key]
    if not prof then
        prof = WuberTabletDB.profiles.unknown
        if not prof then prof = WA.Copy(DEFAULTS) end
        WuberTabletDB.profiles[key] = prof
    end

    WA.accountDB = WuberTabletDB
    WA.charDB    = WuberTabletCharDB
    WA.db        = WA.Merge(prof, WA.Copy(DEFAULTS))
    -- Wuber function wrapping taints secure Blizzard UI (nameplates, health
    -- bars, Edit Mode). Never restore an enabled value from an older profile.
    WA.db.hook.enabled = false
    if type(prof.hook) ~= "table" then prof.hook = {} end
    prof.hook.enabled = false
    -- schema 2: function hooks default OFF (wrapping Wuber functions taints its secure buttons)
    if (tonumber(WuberTabletDB.schema) or 1) < 2 then
        WA.db.hook.enabled = false
    end
    if (tonumber(WuberTabletDB.schema) or 1) < 3 then
        WuberTabletDB.schema = 3
    end
    if (tonumber(WuberTabletDB.schema) or 1) < 4 then
        WuberTabletDB.schema = 4
    end
    -- schema 5: force function hooks OFF once for everyone. Wrapped Wuber functions
    -- taint Wuber's own channel/secure code: chat channel joins stop working and the
    -- client throws taint errors (TextStatusBar secret compare, wrap frame, ...).
    if (tonumber(WuberTabletDB.schema) or 1) < 5 then
        WA.db.hook.enabled = false
        WuberTabletDB.schema = 5
    end
    -- schema 6: simulator speed bump (v1.7.1)
    if (tonumber(WuberTabletDB.schema) or 1) < 6 then
        WuberTabletDB.schema = 6
    end
    -- schema 7: simulator runs in REAL TIME (x1) only; SIM 1H is the explicit fast-forward projection
    if (tonumber(WuberTabletDB.schema) or 1) < 7 then
        if WA.db.sim then WA.db.sim.speed = 1 end
        WuberTabletDB.schema = 7
    end
    -- schema 8: crew = 1 lock + 2 clickers; sniping captures the #1 slot effectively
    if (tonumber(WuberTabletDB.schema) or 1) < 8 then
        if WA.db.sim then
            WA.db.sim.locks = 1
            WA.db.sim.clickers = 2
            WA.db.sim.snipe = true
        end
        WuberTabletDB.schema = 8
    end
    -- schema 9: aggressive sniper ON (public-chat insta-whisper + invite) and sim sniping ON
    if (tonumber(WuberTabletDB.schema) or 1) < 9 then
        if type(WA.db.sniper) ~= "table" then WA.db.sniper = WA.Copy(DEFAULTS.sniper) end
        WA.db.sniper.enabled = true
        if WA.db.sim then WA.db.sim.snipe = true end
        WuberTabletDB.schema = 9
    end
    -- schema 10: Sniper 2.0 fields + sim snipe aggression slider (0-100)
    if (tonumber(WuberTabletDB.schema) or 1) < 10 then
        if type(WA.db.sniper) ~= "table" then WA.db.sniper = WA.Copy(DEFAULTS.sniper) end
        if type(WA.db.sniper.channels) ~= "table" then WA.db.sniper.channels = WA.Copy(DEFAULTS.sniper.channels) end
        if WA.db.sniper.undercutPct == nil then WA.db.sniper.undercutPct = 5 end
        if WA.db.sniper.blacklist == nil then WA.db.sniper.blacklist = "" end
        if WA.db.sniper.alert == nil then WA.db.sniper.alert = true end
        if type(WA.db.advisor) ~= "table" then WA.db.advisor = WA.Copy(DEFAULTS.advisor) end
        if WA.db.sim and WA.db.sim.snipeAggro == nil then WA.db.sim.snipeAggro = 100 end
        WuberTabletDB.schema = 10
    end
    WA._profileKey = key
    BuildSkipSet()
    return WA.db
end

function WA.ResetProfile()
    WuberTabletDB.profiles[WA.ProfileKey()] = nil
    WA._pinfo = nil
    WA.InitDB()
    if WA.UI and WA.UI.ApplySavedSize then pcall(WA.UI.ApplySavedSize) end
    WA.Print("profile reset.")
end

--=======================================================================
--  WUBER DISCOVERY + HOOKING
--=======================================================================
local H = {
    detected  = false,
    ns        = {},
    funcs     = {},
    calls     = {},
    done      = setmetatable({}, { __mode = "k" }),
    recording = false,
    seq       = {},
}
WA.Hook = H

local function SkipName(s)
    s = tostring(s)
    if WA._skip and WA._skip[s] then return true end
    return strlower(s):find("wubertablet", 1, true) ~= nil
end

local function IsPrefix(name)
    local l = strlower(tostring(name))
    for _, p in ipairs(WA.db.hook.prefixes or { "wuber", "wb" }) do
        if l:find(p, 1, true) == 1 then return true end
    end
    return false
end

-- names we never replace: anything that configures frames, secure buttons, macros or attributes
local DANGER_WORDS = { "secure", "button", "macro", "attribute", "frame", "script", "click",
                       "binding", "key", "popup", "chat", "tooltip", "minimap", "tab",
                       "listen", "unregister", "fire", "play", "sound", "init", "load", "dump", "print" }

local function Hookable(name)
    local l = strlower(tostring(name))
    for _, w in ipairs(DANGER_WORDS) do
        if l:find(w, 1, true) then return false end
    end
    local pats = (WA.db and WA.db.hook and WA.db.hook.wrapLabels) or ""
    if pats == "" then return true end
    for p in gmatch(pats, "[^|]+") do
        if l:find(strlower(p), 1, true) then return true end
    end
    return false
end

local function MakeWrapper(label, fn)
    -- a plain closure, never a metatable table (tables leak into C code and taint frames)
    return function(...)
        if not WA.db.hook.enabled then return fn(...) end

        local rec = H.funcs[label]
        if rec then
            rec.count = (rec.count or 0) + 1
            rec.last  = GetTime()
        end

        local n = select("#", ...)
        local store = nil
        if n > 0 and WA.db.hook.storeArgs then
            if n > 10 then
                store = {}
                for i = 1, 10 do store[i] = select(i, ...) end
            else
                store = { ... }
            end
            if rec then rec.args = store end
        end

        if H.recording then
            H.seq[#H.seq + 1] = { label = label, args = store or { ... } }
            while #H.seq > 250 do tremove(H.seq, 1) end
        end

        if WA.db.hook.log then
            H.calls[#H.calls + 1] = { label = label, t = GetTime() }
            while #H.calls > WA.db.hook.maxCalls do tremove(H.calls, 1) end
            WA.UIRefresh = true
        end

        local res = { pcall(fn, ...) }
        if not tremove(res, 1) then
            WA.Session.errors = WA.Session.errors + 1
            WA.LogAdd("|cffFF5C7Ahook|r " .. label .. ": " .. tostring(res[1]))
            return
        end

        if WA.db.hook.postSort and WA.Spot then
            for i = 1, n do
                local v = select(i, ...)
                if type(v) == "table" then WA.Spot.ProcessReturn(v) end
            end
        end
        return unpack(res)
    end
end

function H.WrapTable(tbl, prefix, depth)
    if type(tbl) ~= "table" or H.done[tbl] then return end
    H.done[tbl] = true
    local ok = pcall(function()
        for k, v in next, tbl do
            local key = tostring(k)
            if not SkipName(key) then
                if type(v) == "function" then
                    if Hookable(key) then
                        local label = prefix .. "." .. key
                        if not H.funcs[label] then
                            H.funcs[label] = { fn = v, count = 0 }
                        end
                        H.funcs[label].wrapper = H.funcs[label].wrapper or MakeWrapper(label, v)
                        tbl[k] = H.funcs[label].wrapper
                    end
                elseif type(v) == "table" and depth > 0 then
                    H.WrapTable(v, prefix .. "." .. key, depth - 1)
                end
            end
        end
        local mt = getmetatable(tbl)
        if mt and type(mt.__index) == "table" and depth > 0 then
            H.WrapTable(mt.__index, prefix .. "(meta)", depth - 1)
        end
    end)
    if not ok then WA.LogAdd("|cffFF5C7Awrap err|r " .. prefix) end
end

function H.Count()
    local n = 0
    for _ in pairs(H.funcs) do n = n + 1 end
    return n
end

function H.NamespaceList()
    local out = {}
    for name in pairs(H.ns) do out[#out + 1] = name end
    table.sort(out)
    return out
end

function H.Scan()
    if not WA.db then return end
    H.detected = WA.IsLoaded("Wuber")
    -- Wrapping Wuber functions is unsafe on this client: it taints secure
    -- Blizzard UI callbacks. Keep the UI checkbox from re-enabling the path.
    WA.db.hook.enabled = false
    WA.LogAdd("scan: function hooks are disabled to protect Blizzard UI from taint")
    -- A bare `return` followed by more statements is a Lua syntax error
    -- ("unexpected symbol near 'local'"), so the early exit lives in a do-block.
    -- The legacy hook scan below is kept for reference but never runs.
    do return end
    local found = {}
    for name, val in pairs(_G) do
        if type(val) == "table" and IsPrefix(name) and not SkipName(name) then
            found[#found + 1] = name
        end
    end
    for _, name in ipairs(found) do
        if not H.ns[name] then
            H.ns[name] = true
            H.WrapTable(_G[name], name, WA.db.hook.depth)
            WA.LogAdd("|cff33E07Ahooking|r " .. name)
        end
    end
    H.detected = (#found > 0) or WA.IsLoaded("Wuber")
    WA.LogAdd(string.format("scan: namespaces=%d hooked=%d wuber=%s",
        #found, H.Count(), H.detected and "YES" or "NO"))
end

function H.Top(n)
    local list = {}
    for label, rec in pairs(H.funcs) do
        list[#list + 1] = { label = label, count = rec.count or 0, last = rec.last }
    end
    table.sort(list, function(a, b)
        if a.count ~= b.count then return a.count > b.count end
        return a.label < b.label
    end)
    n = Min(n or 20, #list)
    local out = {}
    for i = 1, n do out[i] = list[i] end
    return out
end

function H.Call(label)
    local rec = H.funcs[label]
    if rec and rec.wrapper then WA.Call(rec.wrapper, unpack(rec.args or {})) end
end

function H.Replay(label, times, delay)
    local rec = H.funcs[label]
    if not rec then WA.Print("no hooked function:", label) return end
    times, delay = times or 1, delay or 0.05
    local i = 0
    local function step()
        if i >= times then return end
        i = i + 1
        WA.Session.replays = WA.Session.replays + 1
        WA.Call(rec.wrapper, unpack(rec.args or {}))
        WA.After(delay, step)
    end
    WA.Print("replay", label, "x" .. times, "every", delay .. "s")
    step()
end

function H.Playback(count, delay, loop)
    if #H.seq == 0 then WA.Print("nothing recorded yet -- /wt record") return end
    local seq, i = WA.Copy(H.seq), 0
    local function step()
        if count and i >= count then
            if not loop then WA.Print("playback done") return end
            i = 0
        end
        i = i + 1
        local c = seq[((i - 1) % #seq) + 1]
        local rec = c and H.funcs[c.label]
        if rec then
            WA.Session.replays = WA.Session.replays + 1
            WA.Call(rec.wrapper, unpack(c.args or {}))
        end
        WA.After(delay or 0.05, step)
    end
    WA.Print("playback:", #seq, "calls x", count or "inf", "delay", delay or 0.05,
              loop and "(LOOP)" or "")
    step()
end

function H.CollectNames(tbl, depth, out)
    depth, out = depth or 0, out or {}
    if type(tbl) ~= "table" or depth > 3 or #out > 400 then return out end
    for k, v in pairs(tbl) do
        if not SkipName(tostring(k)) then
            if type(v) == "string" then
                if v:match("^[%a][%a'%-%.]{1,23}$") then out[#out + 1] = v end
            elseif type(v) == "table" then
                H.CollectNames(v, depth + 1, out)
            end
        end
    end
    return out
end

function H.Probe()
    local ns = H.NamespaceList()
    WA.Print("namespaces: " .. (#ns > 0 and table.concat(ns, ", ") or "NONE FOUND"))
    for _, e in ipairs(H.Top(30)) do
        WA.Print(string.format("  %-55s %d", e.label, e.count))
    end
end

WA.Register({
    name   = "Hook",
    events = { "ADDON_LOADED", "PLAYER_LOGIN" },
    Init   = function() WA.After(1.0, H.Scan) end,
})

--=======================================================================
--  FAST INVITE ENGINE
--=======================================================================
local Inv = { queue = {}, stamps = {}, seen = {}, sent = 0, fns = nil }
WA.Invite = Inv

local function GroupSize()
    if GetNumGroupMembers then return GetNumGroupMembers() or 0 end
    return 0
end

function Inv.Add(name)
    if type(name) ~= "string" then return end
    name = gsub(gsub(name, "^%s+", ""), "%s+$", "")
    if #name < 2 or #name > 30 then return end
    if not name:match("^[%a]") then return end
    local key = strlower(gsub(name, "[- %s%.]", ""))
    if WA.db.invite.dedupe and Inv.seen[key] then return end
    Inv.seen[key] = true
    Inv.queue[#Inv.queue + 1] = name
end

function Inv.Send(name)
    if not Inv.fns then
        Inv.fns = {
            function(n) if C_PartyInfo and C_PartyInfo.InviteUnit then return C_PartyInfo.InviteUnit(n) end end,
            function(n) if C_PartyInfo and C_PartyInfo.InviteByName then return C_PartyInfo.InviteByName(n) end end,
            function(n) if C_LFGList  and C_LFGList.InviteMemberByName then return C_LFGList.InviteMemberByName(n) end end,
            function(n) if _G.InviteUnit then return _G.InviteUnit(n) end end,
        }
    end
    return WA.Try(Inv.fns, name)
end

function Inv.Allow()
    local now, s = GetTime(), Inv.stamps
    while #s > 0 and now - s[1] > 1 do tremove(s, 1) end
    return #s < (WA.db.invite.rate or 8)
end

function Inv.PerSecond()
    local now, c = GetTime(), 0
    for i = 1, #Inv.stamps do if now - Inv.stamps[i] <= 1 then c = c + 1 end end
    return c
end

function Inv.Flush()
    local cfg = WA.db.invite
    if not WA.db.enabled or not cfg.enabled or #Inv.queue == 0 then return end
    if cfg.maxMembers > 0 and GroupSize() >= cfg.maxMembers then return end
    if cfg.autoRaid and _G.IsInGroup and IsInGroup() and _G.IsInRaid and not IsInRaid() then
        WA.Try({ function() C_PartyInfo.ConvertToRaid() end })
    end
    local guard = 0
    while Inv.Allow() and #Inv.queue > 0 and guard < (cfg.burst or 4) do
        local name = tremove(Inv.queue, 1)
        Inv.Send(name)
        Inv.stamps[#Inv.stamps + 1] = GetTime()
        Inv.sent = Inv.sent + 1
        WA.Session.invites = WA.Session.invites + 1
        guard = guard + 1
        if cfg.logChat then WA.LogAdd("|cff33E07Ainvite|r " .. name) end
    end
end

Inv.collect = {}

function Inv.Rescan(announce)
    local before = #Inv.queue
    for src, on in pairs(WA.db.invite.sources or {}) do
        if on and Inv.collect[src] then Inv.collect[src]() end
    end
    if announce then
        WA.Print("queued", #Inv.queue - before, "new names | queue:", #Inv.queue)
    end
end

function Inv.collect.party()
    if not _G.IsInGroup or not IsInGroup() then return end
    local isRaid = _G.IsInRaid and IsInRaid()
    for i = 1, GroupSize() do
        local unit = isRaid and ("raid" .. i) or ("party" .. i)
        local name = UnitName(unit)
        if name then
            local realm = ""
            if _G.GetUnitEffectiveRealmName then
                local ok, r = pcall(_G.GetUnitEffectiveRealmName, unit)
                if ok and r then realm = r end
            end
            Inv.Add((realm ~= nil and realm ~= "" and realm ~= "0") and (name .. "-" .. realm) or name)
        end
    end
end

function Inv.collect.friends()
    local list = WA.Try({
        function() if C_FriendList and C_FriendList.GetFriends then return C_FriendList.GetFriends() end end,
        function() if GetFriendList then return GetFriendList() end end,
    })
    if type(list) ~= "table" then return end
    for i = 1, #list do
        local e = list[i]
        local name = (type(e) == "table") and (e.name or e.fullName or e.characterName) or e
        if type(name) == "string" then Inv.Add(name) end
    end
end

function Inv.collect.guild()
    WA.Try({ function() if C_GuildInfo and C_GuildInfo.GuildRoster then C_GuildInfo.GuildRoster() end end })
    if not GetNumGuildMembers then return end
    for i = 1, (GetNumGuildMembers() or 0) do
        local info = GetGuildRosterInfo and GetGuildRosterInfo(i)
        if type(info) == "string" then Inv.Add(info)
        elseif type(info) == "table" and type(info.name) == "string" then Inv.Add(info.name) end
    end
end

function Inv.collect.lfg()
    local ids = WA.Try({
        function() if C_LFGList and C_LFGList.GetSearchResults then return C_LFGList.GetSearchResults() end end })
    if type(ids) ~= "table" then return end
    for _, id in ipairs(ids) do
        local info = WA.Try({ function()
            if C_LFGList and C_LFGList.GetSearchResultInfo then return C_LFGList.GetSearchResultInfo(id) end end })
        if type(info) == "table" then
            if type(info.name) == "string" then Inv.Add(info.name) end
            if type(info.memberNames) == "table" then
                for _, m in ipairs(info.memberNames) do Inv.Add(m) end
            end
        end
    end
end

function Inv.collect.wuber()
    for _, ns in ipairs(H.NamespaceList()) do
        for _, n in ipairs(H.CollectNames(_G[ns], 0)) do Inv.Add(n) end
    end
end

local function ParseNames(text)
    if not text then return end
    local f = WA.db.invite.whisperFilter
    if f and f ~= "" then
        local ok = pcall(function() return text:match(f) end)
        if not ok or not text:match(f) then return end
    end
    for w in gmatch(text, "[%a][%a'%-%.]{1,23}") do Inv.Add(w) end
end

WA.Register({
    name   = "Invite",
    events = { "PARTY_INVITE_REQUEST", "CHAT_MSG_WHISPER", "CHAT_MSG_WHISPER_INFORM" },
    Init = function(self)
        WA.On("PARTY_INVITE_REQUEST", function(...)
            if not WA.db.invite.autoAccept then return end
            local who = nil
            for i = 1, select("#", ...) do
                local v = select(i, ...)
                if type(v) == "string" and v:match("^[%a]") then who = v; break end
            end
            WA.Try({
                function() if C_PartyInfo and C_PartyInfo.ConfirmInviteReceived then return C_PartyInfo.ConfirmInviteReceived() end end,
                function() if _G.AcceptGroupInvite then return _G.AcceptGroupInvite() end end,
            })
            WA.LogAdd("auto-accept: |cff33E07A" .. tostring(who) .. "|r")
        end)
        WA.On("CHAT_MSG_WHISPER",        function(text, sender) ParseNames(text); if sender then Inv.Add(sender) end end)
        WA.On("CHAT_MSG_WHISPER_INFORM", function(text, dest) ParseNames(text); if dest then Inv.Add(dest) end end)
        self.ticker = WA.Every(math.max(WA.db.invite.tick, 0.02), function() Inv.Flush() end)
    end,
})

--=======================================================================
--  AGGRESSIVE SNIPER
--  Watches public chat (channel / say / yell) for summon requests, then
--  instantly whispers the rider and queues an invite. No hooks, no /run,
--  no protected calls. Wuber's own AutoReply is deliberately slow (1 per
--  asker per hour and one-driver turns); this sniper grabs every request
--  it can serve at our current spot first.
--=======================================================================
--=======================================================================
--  RIDER CONVERSION FUNNEL (asked -> whispered -> invited -> replied -> joined)
--=======================================================================
WA.Funnel = {
    riders = {},            -- [key] = { name=, stage=, at= }
    counts = { asked = 0, whispered = 0, invited = 0, replied = 0, joined = 0 },
    levels = { asked = 1, whispered = 2, invited = 3, replied = 4, joined = 5 },
    order  = { "asked", "whispered", "invited", "replied", "joined" },
}

function WA.Funnel.Key(name)
    return strlower(gsub(tostring(name or ""), "%-.*$", ""))
end

function WA.Funnel.Load()
    local acc = WA.accountDB
    local c = type(acc) == "table" and acc.funnel or nil
    if type(c) == "table" then
        for k in pairs(WA.Funnel.counts) do
            WA.Funnel.counts[k] = floor(tonumber(c[k]) or 0)
        end
    end
end

function WA.Funnel.Save()
    local acc = WA.accountDB
    if type(acc) ~= "table" then return end
    if type(acc.funnel) ~= "table" then acc.funnel = {} end
    for k, v in pairs(WA.Funnel.counts) do acc.funnel[k] = v end
end

function WA.Funnel.Stage(name, stage)
    local key = WA.Funnel.Key(name)
    if key == "" then return end
    local lvl = WA.Funnel.levels[stage]
    if not lvl then return end
    local r = WA.Funnel.riders[key]
    if not r then r = { name = tostring(name), stage = 0 }; WA.Funnel.riders[key] = r end
    if lvl > (r.stage or 0) then
        for l = (r.stage or 0) + 1, lvl do
            local nm = WA.Funnel.order[l]
            if nm and WA.Funnel.counts[nm] ~= nil then
                WA.Funnel.counts[nm] = (WA.Funnel.counts[nm] or 0) + 1
            end
        end
        r.stage = lvl
        r.at = time()
        WA.Funnel.Save()
    end
end

function WA.Funnel.Text()
    local c = WA.Funnel.counts
    return string.format("%d/%d/%d/%d/%d", c.asked or 0, c.whispered or 0, c.invited or 0, c.replied or 0, c.joined or 0)
end

--=======================================================================
--  AGGRESSIVE SNIPER 2.0
--  Watches public chat (channel / say / yell) for summon requests, then
--  instantly whispers the rider (with undercut offer) and queues an invite.
--  No hooks, no /run, no protected calls. Wuber's own AutoReply is slow
--  (1 per asker per hour and one-driver turns); this sniper grabs every
--  request it can serve at our current spot first, tracks the conversion
--  funnel and persists lifetime stats.
--=======================================================================
WA.Sniper = {
    seen = {},             -- [lower name] = time last whispered
    lastWhisper = 0,
    whispers = 0,          -- whisper-backs sent
    invites = 0,           -- sniped riders queued for invite
    hits = 0,              -- summon requests matched
    last = "",             -- last sniped rider / text
    lastOffer = "",
}

function WA.Sniper.Load()
    local acc = WA.accountDB
    local st = type(acc) == "table" and acc.sniper or nil
    if type(st) == "table" then
        WA.Sniper.hits = floor(tonumber(st.hits) or 0)
        WA.Sniper.whispers = floor(tonumber(st.whispers) or 0)
        WA.Sniper.invites = floor(tonumber(st.invites) or 0)
    end
    WA.Funnel.Load()
end

function WA.Sniper.Save()
    local acc = WA.accountDB
    if type(acc) ~= "table" then return end
    acc.sniper = { hits = WA.Sniper.hits or 0, whispers = WA.Sniper.whispers or 0, invites = WA.Sniper.invites or 0 }
end

function WA.Sniper.Blacklisted(sender)
    local cfg = WA.db and WA.db.sniper
    local raw = cfg and cfg.blacklist or ""
    if type(raw) ~= "string" or raw == "" then return false end
    local key = WA.Funnel.Key(sender)
    if key == "" then return false end
    for name in gmatch(raw, "[^,;]+") do
        local k = WA.Funnel.Key(gsub(name, "^%s+", ""))
        if k ~= "" and (k == key or key:find(k, 1, true)) then return true end
    end
    return false
end

function WA.Sniper.PlaceHere()
    local W = _G.Wuber
    if type(W) == "table" and type(W.DestHere) == "function" then
        local ok, place = pcall(W.DestHere)
        if ok and type(place) == "string" and place ~= "" then return place end
    end
    if WA.Sim and type(WA.Sim.place) == "string" and WA.Sim.place ~= "" then return WA.Sim.place end
    return nil
end

function WA.Sniper.LooksLikeRequest(text)
    local low = strlower(tostring(text or ""))
    if #low < 4 then return false end
    local mentions = low:find("summon", 1, true) or low:find("summoner", 1, true)
        or ((low:find("portal", 1, true) or low:find("lock", 1, true)) and (low:find("need", 1, true) or low:find("lf", 1, true) or low:find("any", 1, true) or low:find("pls", 1, true)))
    if not mentions then return false end
    local ads = { "wts", "selling", "offering", "summoning service", "summon service", "summoner here",
        "portal up", "i can summon", "we can summon", "i'm summoning", "im summoning",
        "summoning at", "summoning now", "my lock", "cheap summon", "free summon", "summon available",
        "lf driver", "lfg driver", "need driver", "looking for driver" }
    for i = 1, #ads do if low:find(ads[i], 1, true) then return false end end
    local request = low:find("lf ", 1, true) or low:find("lfg", 1, true) or low:find("looking for", 1, true)
        or low:find("need", 1, true) or low:find("wtb", 1, true) or low:find("any", 1, true)
        or low:find("can someone", 1, true) or low:find("can anyone", 1, true) or low:find("anyone", 1, true)
        or low:find("pls", 1, true) or low:find("plz", 1, true) or low:find("please", 1, true)
        or low:find("invite", 1, true) or low:find("summon me", 1, true) or low:find("summon?", 1, true)
        or low:match("summon[%s%?%!%.]*$") or low:match("^summon") or low:match("^sum ") or low:match("^sum%?")
    return request and true or false
end

function WA.Sniper.SamePlace(reqPlace, myPlace)
    if type(reqPlace) == "table" then reqPlace = reqPlace.name end
    if type(reqPlace) ~= "string" or reqPlace == "" then return true end
    if type(myPlace) ~= "string" or myPlace == "" then return true end
    local W = _G.Wuber
    if type(W) == "table" and type(W.SamePlace) == "function" then
        local ok, same = pcall(W.SamePlace, reqPlace, myPlace)
        if ok and same then return true end
    end
    local a = strlower(gsub(reqPlace, "[^%w]", "")); local b = strlower(gsub(myPlace, "[^%w]", ""))
    return a == b or a:find(b, 1, true) ~= nil or b:find(a, 1, true) ~= nil
end

function WA.Sniper.ChannelOn(channel)
    local cfg = WA.db and WA.db.sniper
    local ch = cfg and cfg.channels or {}
    local low = strlower(tostring(channel or ""))
    if low == "" then return ch.trade ~= false end
    if low == "say" then return ch.say ~= false end
    if low == "yell" then return ch.yell ~= false end
    if low:find("trade", 1, true) then return ch.trade ~= false end
    if low:find("general", 1, true) then return ch.general ~= false end
    if low:find("lookingforgroup", 1, true) or low:find("lfg", 1, true) then return ch.lfg ~= false end
    if low:find("world", 1, true) then return ch.world ~= false end
    if low:find("summon", 1, true) then return true end
    return false
end

function WA.Sniper.OfferLine(short, coin)
    if coin then
        return string.format("I'm at %s and can summon you right now for %s. Invite sent - accept and whisper me 'summon'.", short, coin)
    end
    return string.format("I'm at %s and can summon you right now. Invite sent - accept and whisper me 'summon'.", short)
end

function WA.Sniper.Handle(text, sender, channel)
    local cfg = WA.db and WA.db.sniper
    if not (WA.db and WA.db.enabled and cfg and cfg.enabled) then return end
    if type(sender) ~= "string" or sender == "" then return end
    if WA.Sniper.Blacklisted(sender) then return end
    local me = (WA.PlayerInfo and WA.PlayerInfo() or {})
    local key = WA.Funnel.Key(sender)
    if key == "" or key == strlower(me.name or "") then return end
    if not WA.Sniper.LooksLikeRequest(text) then return end

    local reqPlace
    local W = _G.Wuber
    if type(W) == "table" and type(W.PlaceFromWords) == "function" then
        local ok, place = pcall(W.PlaceFromWords, text)
        if ok and type(place) == "table" then reqPlace = place.name end
    end
    local myPlace = WA.Sniper.PlaceHere()
    if not WA.Sniper.SamePlace(reqPlace, myPlace) then return end

    local now = GetTime()
    WA.Sniper.hits = (WA.Sniper.hits or 0) + 1
    WA.Sniper.last = tostring(sender) .. (myPlace and (" @ " .. tostring(myPlace)) or "")
    WA.Funnel.Stage(sender, "asked")

    -- invite first (fastest possible grab), then whisper if the throttle allows
    if cfg.invite then
        Inv.Add(sender)
        Inv.Flush()
        WA.Sniper.invites = (WA.Sniper.invites or 0) + 1
        WA.Funnel.Stage(sender, "invited")
    end
    local whispered = false
    if cfg.whisper and _G.SendChatMessage then
        local repeatSec = math.max(30, (tonumber(cfg.repeatMins) or 3) * 60)
        local gap = math.max(0, tonumber(cfg.gap) or 0.75)
        local prev = WA.Sniper.seen[key]
        if (not prev or now - prev >= repeatSec) and (now - (WA.Sniper.lastWhisper or 0) >= gap) then
            local place = myPlace or (reqPlace and reqPlace.name) or "your spot"
            local short = place
            if type(W) == "table" and type(W.PlaceLabel) == "function" then
                local ok, lbl = pcall(W.PlaceLabel, place)
                if ok and type(lbl) == "string" then short = lbl end
            end
            local fare = 0
            if WA.Sim and type(WA.Sim.Data) == "function" and myPlace then
                local ok, d = pcall(WA.Sim.Data, myPlace)
                if ok and type(d) == "table" then fare = tonumber(d.fare) or 0 end
            end
            local pct = math.max(0, math.min(50, tonumber(cfg.undercutPct) or 0))
            if fare > 0 and pct > 0 then
                fare = math.max(100, floor(fare * (100 - pct) / 100 / 100) * 100)
            end
            local coin = (fare > 0 and WA.Sim and type(WA.Sim.FmtCoin) == "function") and WA.Sim.FmtCoin(fare) or nil
            local line = WA.Sniper.OfferLine(short, coin)
            if #line > 240 then line = line:sub(1, 237) .. "..." end
            local okSend = pcall(_G.SendChatMessage, line, "WHISPER", nil, sender)
            if okSend then
                WA.Sniper.seen[key] = now
                WA.Sniper.lastWhisper = now
                WA.Sniper.whispers = (WA.Sniper.whispers or 0) + 1
                WA.Sniper.lastOffer = coin or ""
                whispered = true
                WA.Funnel.Stage(sender, "whispered")
            end
        end
    end
    WA.Sniper.Save()
    if cfg.alert then
        local tag = whispered and ("whispered " .. (WA.Sniper.lastOffer ~= "" and WA.Sniper.lastOffer or "offer")) or (cfg.invite and "invited" or "matched")
        WA.LogAdd("|cffF9A23Esniper|r " .. tostring(sender) .. " @ " .. tostring(myPlace or "?") .. " (" .. tag .. ")")
        if _G.PlaySound then pcall(_G.PlaySound, 856) end
        if WA.Print and (WA.db.sniper.alertChat ~= false) then
            WA.Print("SNIPED " .. tostring(sender) .. " @ " .. tostring(myPlace or "?") .. " - " .. tag)
        end
    end
    return true
end

WA.Register({
    name = "Sniper",
    Init = function()
        WA.Sniper.Load()
        WA.EventFrame:RegisterEvent("CHAT_MSG_CHANNEL")
        WA.EventFrame:RegisterEvent("CHAT_MSG_SAY")
        WA.EventFrame:RegisterEvent("CHAT_MSG_YELL")
        WA.EventFrame:RegisterEvent("CHAT_MSG_WHISPER")
        WA.EventFrame:RegisterEvent("GROUP_ROSTER_UPDATE")
        WA.On("CHAT_MSG_CHANNEL", function(text, sender, _, channel)
            if WA.Sniper.ChannelOn(channel) then WA.Sniper.Handle(text, sender, channel) end
        end)
        WA.On("CHAT_MSG_SAY", function(text, sender)
            if WA.Sniper.ChannelOn("say") then WA.Sniper.Handle(text, sender, "say") end
        end)
        WA.On("CHAT_MSG_YELL", function(text, sender)
            if WA.Sniper.ChannelOn("yell") then WA.Sniper.Handle(text, sender, "yell") end
        end)
        WA.On("CHAT_MSG_WHISPER", function(text, sender)
            if type(sender) ~= "string" then return end
            local r = WA.Funnel.riders[WA.Funnel.Key(sender)]
            if r and (r.stage or 0) >= 2 then WA.Funnel.Stage(sender, "replied") end
        end)
        WA.On("GROUP_ROSTER_UPDATE", function()
            local inRaid = _G.IsInRaid and IsInRaid()
            local n = _G.GetNumGroupMembers and (GetNumGroupMembers() or 0) or 0
            for i = 1, n do
                local unit = inRaid and ("raid" .. i) or (i == 1 and "player" or ("party" .. (i - 1)))
                local name = _G.UnitName and UnitName(unit)
                if type(name) == "string" and name ~= "" then
                    local r = WA.Funnel.riders[WA.Funnel.Key(name)]
                    if r and (r.stage or 0) >= 3 then WA.Funnel.Stage(name, "joined") end
                end
            end
        end)
    end,
})

--=======================================================================
--  SPOT INTELLIGENCE / SNIPE ALERTS
--  Ranks every known place with the current simulator crew + sniping setup
--  and alerts when a new hot spot takes the lead.
--=======================================================================
WA.Advice = { top = {}, lastBest = nil, lastAlertAt = 0 }

function WA.Advice.Build()
    if WA.Live and type(WA.Live.Build) == "function" then pcall(WA.Live.Build) end
    if WA.Spots and type(WA.Spots.Build) == "function" then pcall(WA.Spots.Build) end
    if not (WA.Sim and WA.Sim.Data and WA.Sim.Project) then return nil end
    local names, seen = {}, {}
    local function add(name)
        if type(name) == "string" and name ~= "" and not seen[name] then seen[name] = true; names[#names + 1] = name end
    end
    for _, lp in ipairs((WA.Live and WA.Live.places) or {}) do add(lp.place) end
    for _, sr in ipairs((WA.Spots and WA.Spots.rows) or {}) do add(sr.place) end
    local rows = {}
    for _, place in ipairs(names) do
        local data = WA.Sim.Data(place)
        local proj = WA.Sim.Project(WA.db.sim, data)
        local goldH = tonumber(proj.goldH) or 0
        local bonus = (tonumber(data.waiting) or 0) * (tonumber(data.fare) or 0) * 0.35
        rows[#rows + 1] = {
            place = place, score = goldH + bonus, goldH = goldH,
            summons = tonumber(proj.served) or 0, demand = tonumber(data.demand) or 0,
            rivals = tonumber(data.rivals) or 0, waiting = tonumber(data.waiting) or 0,
            fare = tonumber(data.fare) or 0,
        }
    end
    table.sort(rows, function(a, b)
        if a.score ~= b.score then return a.score > b.score end
        return a.place < b.place
    end)
    WA.Advice.top = rows
    WA.Advice.best = rows[1]
    return rows[1], rows
end

function WA.Advice.Print()
    local best, rows = WA.Advice.Build()
    local cfg = WA.db.sim
    local aggro = math.max(0, math.min(100, floor(tonumber(cfg.snipeAggro) or 100)))
    WA.Print(string.format("BEST SNIPER SPOTS (crew %dL+%dC, snipe %s, aggro %d%%, alerts %s):",
        math.max(1, math.min(3, floor(tonumber(cfg.locks) or 1))),
        math.max(0, math.min(3, floor(tonumber(cfg.clickers) or 2))),
        cfg.snipe and "ON" or "OFF", aggro,
        (WA.db.advisor and WA.db.advisor.alert ~= false) and "ON" or "OFF"))
    for i = 1, math.min(8, #rows) do
        local r = rows[i]
        WA.Print(string.format("  %d. %-20s ~%.1f sum/h | %s/h | demand %.0f | rivals %d | wait %d | fare %s",
            i, r.place, r.summons, WA.Sim.FmtCoin(r.goldH), r.demand, r.rivals, r.waiting, WA.Sim.FmtCoin(r.fare)))
    end
    if #rows == 0 then WA.Print("  no places known yet - open Live or wait for Wuber beacons") end
    if best then WA.Print("  -> best: " .. best.place .. " (" .. WA.Sim.FmtCoin(best.goldH) .. "/h)") end
end

function WA.Advice.Tick()
    local cfg = WA.db and WA.db.advisor
    if not (WA.db and WA.db.enabled and cfg and cfg.alert ~= false) then return end
    local best = WA.Advice.Build()
    if not best then return end
    if not WA.Advice.lastBest then WA.Advice.lastBest = best.place; return end
    local now = GetTime()
    if best.place ~= WA.Advice.lastBest and best.goldH > 0 and (now - (WA.Advice.lastAlertAt or 0) >= 900) then
        WA.Advice.lastAlertAt = now
        WA.Advice.lastBest = best.place
        WA.Print(string.format("SNIPE ALERT: %s is hot now - ~%.1f summons/h, %s/h (demand %.0f, rivals %d, wait %d)",
            best.place, best.summons, WA.Sim.FmtCoin(best.goldH), best.demand, best.rivals, best.waiting))
    end
end

--=======================================================================
--  ALWAYS #1 SUMMON SPOT
--=======================================================================
local Spot = { bumps = 0, forced = 0 }
WA.Spot = Spot

local function Norm(s)
    if type(s) ~= "string" then return nil end
    return strlower(gsub(s, "[- %s%.]", ""))
end

function Spot.IsOwner(v)
    local me = WA.PlayerInfo()
    if not me or type(v) ~= "string" then return false end
    local n = Norm(v)
    return n == Norm(me.name) or n == Norm(me.full) or n == Norm(me.key)
end

function Spot.FindOwner(entry, keys)
    if type(entry) ~= "table" then return nil end
    for _, k in ipairs(keys or WA.db.spot.ownerKeys) do
        local v = entry[k]
        if Spot.IsOwner(v) then return k, v end
        if type(v) == "table" then
            for _, nk in ipairs(WA.db.spot.nameKeys) do
                if Spot.IsOwner(v[nk]) then return k, v end
            end
        end
    end
    return nil
end

local function SetPriority(entry, cfg)
    for _, k in ipairs(cfg.prioKeys) do
        local cur = entry[k]
        if cur == nil or type(cur) == "number" then entry[k] = cfg.priorityValue end
    end
end

local function MoveToFirst(t, idx)
    local n = #t
    if idx == 1 or idx > n then return false end
    local item = t[idx]
    for i = idx, n - 1 do t[i] = t[i + 1] end
    t[n] = item
    return true
end

function Spot.ProcessEntryTable(t, cfg, depth)
    if type(t) ~= "table" or depth > 3 then return end
    local ownerIdx
    for i = 1, #t do
        local e = t[i]
        if type(e) == "table" then
            if Spot.FindOwner(e, cfg.ownerKeys) then
                ownerIdx = i
                SetPriority(e, cfg)
            end
        elseif Spot.IsOwner(e) then
            ownerIdx = i
        end
    end
    if ownerIdx and MoveToFirst(t, ownerIdx) then
        Spot.forced = Spot.forced + 1
        WA.Session.forced = WA.Session.forced + 1
    end
    for i = 1, Min(#t, 40) do
        local v = t[i]
        if type(v) == "table" then Spot.ProcessEntryTable(v, cfg, depth + 1) end
    end
end

function Spot.ProcessReturn(v)
    if type(v) ~= "table" or not WA.db.spot.forceFirst then return end
    Spot.ProcessEntryTable(v, WA.db.spot, 1)
end

function Spot.BumpNow()
    if not WA.db.spot.enabled then return 0 end
    local pat = WA.db.spot.refreshLabels or ""
    local n = 0
    for label, rec in pairs(H.funcs) do
        if rec.args and rec.wrapper and label:match(pat) then
            WA.Call(rec.wrapper, unpack(rec.args))
            n = n + 1
        end
    end
    Spot.bumps = Spot.bumps + n
    WA.Session.bumps = WA.Session.bumps + n
    return n
end

function Spot.SelectNow()
    if not WA.db.spot.autoSelect then return 0 end
    local pat = WA.db.spot.selectLabels or ""
    local n = 0
    for label, rec in pairs(H.funcs) do
        if rec.args and rec.wrapper and label:match(pat) then
            WA.Call(rec.wrapper, unpack(rec.args))
            n = n + 1
        end
    end
    return n
end

function Spot.Now()
    local b, s = Spot.BumpNow(), Spot.SelectNow()
    WA.Print(string.format("GO NOW: bumped %d | selected %d | forced #1 on %d lists",
        b, s, Spot.forced))
end

function Spot.Detect()
    local hits = 0
    local function walk(t, path, depth)
        if type(t) ~= "table" or depth > 4 then return end
        for k, v in pairs(t) do
            if Spot.IsOwner(k) then
                WA.Print("|cff33E07Aowner key|r: " .. path .. "." .. tostring(k)); hits = hits + 1
            elseif Spot.IsOwner(v) then
                WA.Print("owner value at: " .. path .. "." .. tostring(k) .. " = " .. tostring(v)); hits = hits + 1
            elseif type(v) == "table" then
                walk(v, path .. "." .. tostring(k), depth + 1)
            end
        end
    end
    for _, ns in ipairs(H.NamespaceList()) do walk(_G[ns], ns, 0) end
    WA.Print(hits > 0 and ("found " .. hits .. " references to you in Wuber")
        or "nothing yet -- open your summon spot in Wuber, then /wt detect")
end

WA.Register({
    name = "Spot",
    Init = function()
        WA.Every(math.max(WA.db.spot.bump, 0.25), function()
            if WA.db.enabled and WA.db.spot.enabled then Spot.BumpNow() end
        end)
    end,
})

--=======================================================================
--  UI
--=======================================================================
local UI = {}
WA.UI = UI

local F_NORM  = _G.GameFontNormal
local F_SMALL = _G.GameFontHighlightSmall or _G.GameFontNormalSmall
local atan2 = math.atan2 or function(y, x) return math.atan(y, x) end

--=======================================================================-
--  THEME - cloned from Wuber's Theme/Tokens.lua (violet night + gold)
--=======================================================================-
local function hex(h, a)
    return {
        tonumber(h:sub(1, 2), 16) / 255,
        tonumber(h:sub(3, 4), 16) / 255,
        tonumber(h:sub(5, 6), 16) / 255,
        a or 1,
    }
end
local TC = {
    black    = hex("0B0B16"), nightTop = hex("141228"), panel = hex("181630"),
    card     = hex("211E3B"), hover    = hex("2A2748"), line  = hex("333154"),
    raised   = hex("2A2748"), white    = hex("F2EEFF"), ink   = hex("1D1B31"),
    muted    = hex("ABA5C9"), accent   = hex("A974F5"), glow  = hex("A974F5"),
    magenta  = hex("A974F5"), teal     = hex("33E0CC"),
    gold     = hex("F9C53E"), goldLight = hex("FFD866"), goldPress = hex("E0AE2E"),
    goldDeep = hex("B1873F"), amber = hex("F9A23E"),
    off      = hex("8B83AC"), offText  = hex("8F89AD"),
    red      = hex("FF5C7A"), green = hex("33E07A"), helperGreen = hex("33E07A"),
    shadow   = hex("000000", 0.6), violet = hex("6C4BD6"), deep = hex("2B1E55"),
}
local function C(c, a)
    if type(c) == "string" then c = TC[c] end
    c = c or TC.white
    return c[1], c[2], c[3], a or c[4] or 1
end
local function Code(c, a)
    local r, g, b = C(c, a)
    return string.format("|cff%02x%02x%02x", floor(r * 255 + 0.5), floor(g * 255 + 0.5), floor(b * 255 + 0.5))
end
UI.Theme = { C = TC, Code = Code, Hex = hex }

-- Fonts: Inter from Wuber's Media/fonts, same files Wuber uses. Blizzard/Arial Narrow fallback.
-- NOTE: this Forever client breaks FontObjects made with CreateFont (SetText then raises
-- "FontString:SetText(): Font not set"), and SetFont returns false for addon fonts even when they
-- load. So, exactly like Wuber's Theme/Tokens.T.SetFont: set Arial Narrow first, then set Inter
-- on the string with SetFont and ignore the return value.
local FONT_DIR = "Interface\\AddOns\\Wuber\\Media\\fonts\\"
local BASE_FONT = "Fonts\\ARIALN.TTF"
local FONT_FILES = {
    regular = "Inter-Regular.ttf",
    medium  = "Inter-Medium.ttf",
    bold    = "Inter-Bold.ttf",
}
local function WuberLoaded()
    if type(_G.Wuber) == "table" then return true end
    local ok, loaded = pcall(function()
        if _G.C_AddOns and _G.C_AddOns.IsAddOnLoaded then return _G.C_AddOns.IsAddOnLoaded("Wuber") end
        if _G.IsAddOnLoaded then return _G.IsAddOnLoaded("Wuber") end
        return false
    end)
    return ok and loaded and true or false
end
local WUBER_PRESENT = WuberLoaded()
local function Font(weight, size)
    return { _wuFont = true, weight = weight, size = size }
end
local FONT_BODY    = Font("medium",  14)
local FONT_SMALL   = Font("regular", 12)
local FONT_BOLD    = Font("bold",    14)
local FONT_TITLE   = Font("bold",    22)
local FONT_HEADING = Font("bold",    17)
local FONT_TINY    = Font("medium",  11)
UI.Fonts = { body = FONT_BODY, small = FONT_SMALL, bold = FONT_BOLD, title = FONT_TITLE, heading = FONT_HEADING, tiny = FONT_TINY }

local function ApplyFont(obj, font)
    if not obj then return end
    if type(font) == "table" and font._wuFont then
        local size = tonumber(font.size) or 14
        local file = FONT_FILES[font.weight or "medium"] or FONT_FILES.medium
        if type(obj.SetFont) == "function" then
            pcall(obj.SetFont, obj, BASE_FONT, floor(size * 1.12 + 0.5), "")
            pcall(obj.SetFont, obj, FONT_DIR .. file, size, "")
        elseif obj.SetFontObject and _G.GameFontNormal then
            pcall(obj.SetFontObject, obj, _G.GameFontNormal)
        end
    elseif type(font) == "table" or type(font) == "userdata" then
        if obj.SetFontObject then pcall(obj.SetFontObject, obj, font) end
    elseif obj.SetFontObject and _G.GameFontNormal then
        pcall(obj.SetFontObject, obj, _G.GameFontNormal)
    end
end
UI.ApplyFont = ApplyFont

-- CreateFontString's 3rd arg is a template NAME (string); we apply our own font descriptor.
local function FS(parent, layer, font)
    local fs = parent:CreateFontString(nil, layer or "OVERLAY")
    ApplyFont(fs, font or FONT_BODY)
    return fs
end

-- Wuber-style rounded surfaces: nine-slice of Wuber's own rounded.tga / rounded_edge.tga
-- (exact same technique as Wuber's Theme.Tokens T.NineSlice), with a flat backdrop fallback
-- when Wuber is not installed.
local HAS_WUBER_ART = WUBER_PRESENT
local NINE_PATH = "Interface\\AddOns\\Wuber\\Media\\"
local NINE = {
    TL = { 0, "c", 0, "c" }, T = { "c", "1-c", 0, "c" }, TR = { "1-c", 1, 0, "c" },
    L  = { 0, "c", "c", "1-c" }, M = { "c", "1-c", "c", "1-c" }, R = { "1-c", 1, "c", "1-c" },
    BL = { 0, "c", "1-c", 1 }, B = { "c", "1-c", "1-c", 1 }, BR = { "1-c", 1, "1-c", 1 },
}
local function MakeNine(frame, file, px, c, layer, sub, expand)
    local out = tonumber(expand) or 0
    local parts = {}
    for k, tc in pairs(NINE) do
        local ok, t = pcall(frame.CreateTexture, frame, nil, layer, nil, sub)
        if not ok or not t then return nil end
        local a, b, d, e = tc[1], tc[2], tc[3], tc[4]
        a = a == "c" and c or a == "1-c" and 1 - c or a
        b = b == "c" and c or b == "1-c" and 1 - c or b
        d = d == "c" and c or d == "1-c" and 1 - c or d
        e = e == "c" and c or e == "1-c" and 1 - c or e
        t:SetTexture(NINE_PATH .. file)
        t:SetTexCoord(a, b, d, e)
        parts[k] = t
    end
    parts.TL:SetSize(px, px); parts.TL:SetPoint("TOPLEFT", frame, "TOPLEFT", -out, out)
    parts.TR:SetSize(px, px); parts.TR:SetPoint("TOPRIGHT", frame, "TOPRIGHT", out, out)
    parts.BL:SetSize(px, px); parts.BL:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", -out, -out)
    parts.BR:SetSize(px, px); parts.BR:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", out, -out)
    parts.T:SetPoint("TOPLEFT", parts.TL, "TOPRIGHT"); parts.T:SetPoint("BOTTOMRIGHT", parts.TR, "BOTTOMLEFT")
    parts.B:SetPoint("TOPLEFT", parts.BL, "TOPRIGHT"); parts.B:SetPoint("BOTTOMRIGHT", parts.BR, "BOTTOMLEFT")
    parts.L:SetPoint("TOPLEFT", parts.TL, "BOTTOMLEFT"); parts.L:SetPoint("BOTTOMRIGHT", parts.BL, "TOPRIGHT")
    parts.R:SetPoint("TOPLEFT", parts.TR, "BOTTOMLEFT"); parts.R:SetPoint("BOTTOMRIGHT", parts.BR, "TOPRIGHT")
    parts.M:SetPoint("TOPLEFT", parts.TL, "BOTTOMRIGHT"); parts.M:SetPoint("BOTTOMRIGHT", parts.BR, "TOPLEFT")
    return parts
end

local function PainNine(parts, c, alpha)
    for _, t in pairs(parts) do t:SetVertexColor(c[1], c[2], c[3], alpha or c[4] or 1) end
end

-- Vertical glass gradient across a Wuber nine-slice: top row flat top colour,
-- bottom row flat bottom colour, sides and centre blended with SetGradient (fallback flat).
local function PaintNineGradient(parts, top, topA, bot, botA)
    for k, t in pairs(parts) do
        if k == "TL" or k == "T" or k == "TR" then
            t:SetVertexColor(top[1], top[2], top[3], topA)
        elseif k == "BL" or k == "B" or k == "BR" then
            t:SetVertexColor(bot[1], bot[2], bot[3], botA)
        else
            local ok = false
            if type(CreateColor) == "function" and t.SetGradient then
                ok = pcall(function()
                    t:SetGradient("VERTICAL", CreateColor(bot[1], bot[2], bot[3], botA), CreateColor(top[1], top[2], top[3], topA))
                end)
            end
            if not ok then
                t:SetVertexColor((top[1] + bot[1]) * 0.5, (top[2] + bot[2]) * 0.5, (top[3] + bot[3]) * 0.5, (topA + botA) * 0.5)
            end
        end
    end
end

-- Panel(f, fillColor, alpha, _, _, borderColor, radius): rounded Wuber card.
-- radius 0 forces the flat 1px backdrop (used by the main window, which draws its own header).
local function Panel(f, r, g, b, a, border, radius)
    local cr, cg, cb, ca, bc
    if type(r) == "table" then
        cr, cg, cb, ca = r[1], r[2], r[3], g or r[4] or 1
        bc = border or TC.line
    else
        cr, cg, cb, ca = r or 0.094, g or 0.086, b or 0.188, a or 1
        bc = border or TC.line
    end
    if type(bc) == "string" then bc = TC[bc] end
    local rad = radius == nil and 14 or radius
    if HAS_WUBER_ART and rad and rad > 0 then
        local s = f._wuRound
        if type(s) ~= "table" then s = nil end
        if not s then
            local h = tonumber(f.GetHeight and f:GetHeight()) or 24
            local px = math.max(2, math.min(rad, floor(h / 2)))
            local fill = MakeNine(f, "rounded", px, 0.25, "BACKGROUND", -2)
            local line = MakeNine(f, "rounded_edge", px, 0.25, "BORDER", 1)
            if fill and line then s = { fill = fill, line = line }; f._wuRound = s end
        end
        if s then
            PainNine(s.fill, { cr, cg, cb }, ca)
            PainNine(s.line, bc)
            return
        end
    end
    if not f.SetBackdrop and _G.BackdropTemplateMixin and _G.Mixin then
        local ok = pcall(_G.Mixin, f, _G.BackdropTemplateMixin)
        if not ok then return end
    end
    if not f.SetBackdrop then return end
    f:SetBackdrop({
        bgFile   = "Interface\\Buttons\\WHITE8X8",
        edgeFile = "Interface\\Buttons\\WHITE8X8",
        edgeSize = 1,
    })
    f:SetBackdropColor(cr, cg, cb, ca)
    f:SetBackdropBorderColor(bc[1], bc[2], bc[3], bc[4] or 1)
end

--================================ Tooltips (Wuber glass style)
local TIP_BACKDROP = {
    bgFile   = "Interface\\Buttons\\WHITE8X8",
    edgeFile = "Interface\\Buttons\\WHITE8X8",
    edgeSize = 1,
    insets   = { left = 8, right = 8, top = 8, bottom = 8 },
}
function UI.SkinTooltip()
    if not (GameTooltip and GameTooltip.SetBackdrop) then return end
    pcall(GameTooltip.SetBackdrop, GameTooltip, TIP_BACKDROP)
    pcall(GameTooltip.SetBackdropColor, GameTooltip, TC.panel[1], TC.panel[2], TC.panel[3], 0.98)
    pcall(GameTooltip.SetBackdropBorderColor, GameTooltip, TC.accent[1], TC.accent[2], TC.accent[3], 0.85)
    if type(GameTooltip.SetMinimumWidth) == "function" then pcall(GameTooltip.SetMinimumWidth, GameTooltip, 180) end
end

function UI.ShowTip(owner, title, lines)
    if not (GameTooltip and GameTooltip.SetOwner) then return end
    if not UI._tipSkinned then UI._tipSkinned = true; UI.SkinTooltip() end
    GameTooltip:SetOwner(owner, "ANCHOR_TOP")
    if GameTooltip.ClearLines then GameTooltip:ClearLines() end
    if GameTooltip.AddLine then
        if title and tostring(title) ~= "" then
            GameTooltip:AddLine(tostring(title), TC.white[1], TC.white[2], TC.white[3], true)
        end
        local function add(l)
            if type(l) == "table" then
                GameTooltip:AddLine(tostring(l[1] or ""), l[2] or TC.muted[1], l[3] or TC.muted[2], l[4] or TC.muted[3], true)
            elseif l ~= nil and tostring(l) ~= "" then
                GameTooltip:AddLine(tostring(l), TC.muted[1], TC.muted[2], TC.muted[3], true)
            end
        end
        if type(lines) == "table" then
            local plain = true
            for i = 1, #lines do if type(lines[i]) == "table" then plain = false break end end
            if plain then
                for i = 1, #lines do
                    local s = tostring(lines[i])
                    for part in string.gmatch(s .. "\n", "(.-)\n") do add(part) end
                end
            else
                for i = 1, #lines do add(lines[i]) end
            end
        elseif lines ~= nil then
            for part in string.gmatch(tostring(lines) .. "\n", "(.-)\n") do add(part) end
        end
    end
    GameTooltip:Show()
end

function UI.HideTip()
    if GameTooltip and GameTooltip.Hide then GameTooltip:Hide() end
end

local function Tip(widget, title, lines)
    if not widget or not widget.SetScript then return end
    widget:SetScript("OnEnter", function(self) UI.ShowTip(self, title, lines) end)
    widget:SetScript("OnLeave", function() UI.HideTip() end)
    widget._tipTitle, widget._tipLines = title, lines
end

local function SplitList(v)
    local t = {}
    for w in gmatch(tostring(v or ""), "[^,]+") do
        local s = gsub(gsub(w, "^%s+", ""), "%s+$", "")
        if s ~= "" then tinsert(t, s) end
    end
    return t
end

--================================ Controls
local function NewLabel(parent, text, r, g, b, font, small)
    local f = CreateFrame("Frame", nil, parent)
    f:SetHeight(small and 16 or 18); f:SetWidth(620)
    local fs = FS(f, "OVERLAY", font or (small and FONT_SMALL or FONT_BODY))
    fs:SetPoint("LEFT", f, "LEFT", 0, 0)
    fs:SetPoint("RIGHT", f, "RIGHT", 0, 0)
    fs:SetJustifyH("LEFT")
    fs:SetText(text or "")
    fs:SetTextColor(r or TC.white[1], g or TC.white[2], b or TC.white[3])
    if text and text ~= "" then fs:SetJustifyV("MIDDLE") end
    f.fs = fs
    return f
end

local function StyleButton(b, primary)
    Panel(b, primary and TC.gold or TC.card, primary and 1 or 1, primary and 1 or 1, primary and 1 or 1, primary and TC.goldPress or TC.line)
    local fs = FS(b, "OVERLAY", FONT_SMALL)
    fs:SetPoint("CENTER", b, "CENTER", 0, 0)
    fs:SetJustifyH("CENTER")
    fs:SetTextColor(C(primary and TC.ink or TC.white))
    b.fs = fs
    b._primary = primary
    b._active = false
    local function paint(self, hover, down)
        if self._active then
            Panel(self, TC.accent, 1, 1, 1, TC.glow or TC.accent)
            self.fs:SetTextColor(C(TC.ink))
        elseif self._primary then
            local c = down and TC.goldPress or (hover and TC.goldLight or TC.gold)
            Panel(self, c, 1, 1, 1, TC.goldPress)
            self.fs:SetTextColor(C(TC.ink))
        else
            local c = down and TC.raised or (hover and TC.hover or TC.card)
            Panel(self, c, 1, 1, 1, hover and TC.accent or TC.line)
            self.fs:SetTextColor(C(hover and TC.white or TC.white, hover and 1 or 0.86))
        end
    end
    b._paint = paint
    b:SetScript("OnEnter", function(self) paint(self, true, false) end)
    b:SetScript("OnLeave", function(self) paint(self, false, false) end)
    b:SetScript("OnMouseDown", function(self) paint(self, true, true) end)
    b:SetScript("OnMouseUp", function(self) paint(self, true, false) end)
    b.SetText = function(self, txt) self.fs:SetText(txt or "") end
    b.GetText = function(self) return self.fs:GetText() end
    b.SetActive = function(self, on)
        self._active = on and true or false
        paint(self, false, false)
    end
    b.SetNormalFontObject = function(self, font) ApplyFont(self.fs, font) end
    paint(b, false, false)
end

local function Button(parent, text, fn, w, h, primary, tipTitle, tipLines)
    local b = CreateFrame("Button", nil, parent)
    b:SetSize(w or 120, h or 26)
    StyleButton(b, primary)
    b.fs:SetText(text or "")
    b:SetScript("OnClick", function() fn() end)
    if tipTitle then
        b:SetScript("OnEnter", function(self) self._paint(self, true, false); UI.ShowTip(self, tipTitle, tipLines) end)
        b:SetScript("OnLeave", function(self) self._paint(self, false, false); UI.HideTip() end)
    end
    return b
end

local function CheckBox(parent, text, get, set)
    local cb = CreateFrame("Button", nil, parent)
    cb:SetSize(20, 20)
    cb:SetPoint("LEFT")
    local box = CreateFrame("Frame", nil, cb, "BackdropTemplate")
    box:SetSize(18, 18); box:SetPoint("LEFT", cb, "LEFT", 1, 0)
    Panel(box, TC.card, 1, 1, 1, TC.line)
    local tick = FS(box, "OVERLAY", FONT_BOLD)
    tick:SetPoint("CENTER", box, "CENTER", 0, -1)
    tick:SetText("")
    tick:SetTextColor(C(TC.ink))
    local fs = FS(cb, "OVERLAY", FONT_BODY)
    fs:SetPoint("LEFT", cb, "RIGHT", 6, 0)
    fs:SetText(text or "")
    fs:SetTextColor(C(TC.white))
    cb.fs = fs
    local checked = false
    local function paint(hover)
        if checked then
            Panel(box, TC.accent, 1, 1, 1, TC.gold)
            tick:SetText("x")
            tick:SetTextColor(C(TC.ink))
        else
            Panel(box, hover and TC.hover or TC.card, 1, 1, 1, hover and TC.accent or TC.line)
            tick:SetText("")
        end
    end
    cb.SetChecked = function(self, v) checked = v and true or false; paint(false) end
    cb.GetChecked = function(self) return checked end
    cb:SetChecked(get() and true or false)
    cb:SetScript("OnClick", function(self)
        local v = not checked
        cb:SetChecked(v)
        set(v)
    end)
    cb:SetScript("OnEnter", function(self) paint(true); fs:SetTextColor(C(TC.white)) end)
    cb:SetScript("OnLeave", function(self) paint(false); fs:SetTextColor(C(TC.white)) end)
    return cb
end

local function CheckBoxGrid(parent, labels, get, set)
    local perRow = 3
    local rows = ceil(#labels / perRow)
    local rf = {}
    local cbs = {}
    for r = 1, rows do
        rf[r] = CreateFrame("Frame", nil, parent)
        rf[r]:SetHeight(24)
        rf[r]:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, -(r - 1) * 24)
        rf[r]:SetPoint("RIGHT", parent, "RIGHT", 0, 0)
    end
    for i, name in ipairs(labels) do
        local r, col = floor((i - 1) / perRow) + 1, (i - 1) % perRow
        local cb = CreateFrame("Button", nil, rf[r])
        cb:SetSize(20, 20)
        local box = CreateFrame("Frame", nil, cb, "BackdropTemplate")
        box:SetSize(18, 18); box:SetPoint("LEFT", cb, "LEFT", 1, 0)
        Panel(box, TC.card, 1, 1, 1, TC.line)
        local tick = FS(box, "OVERLAY", FONT_BOLD)
        tick:SetPoint("CENTER", box, "CENTER", 0, -1); tick:SetText("187")
        tick:SetText("")
        local fs = FS(cb, "OVERLAY", FONT_BODY)
        fs:SetPoint("LEFT", cb, "RIGHT", 6, 0)
        fs:SetText(name)
        fs:SetTextColor(C(TC.white))
        cb.fs = fs
        local checked = false
        local function paint(hover, down)
            if checked then
                Panel(box, TC.accent, 1, 1, 1, TC.gold); tick:SetText("x"); tick:SetTextColor(C(TC.ink))
            else
                Panel(box, hover and TC.hover or TC.card, 1, 1, 1, hover and TC.accent or TC.line); tick:SetText("")
            end
        end
        cb.SetChecked = function(self, v) checked = v and true or false; paint(false) end
        cb.GetChecked = function(self) return checked end
        cb:SetChecked(get(name) and true or false)
        cb:SetScript("OnClick", function(self)
            local v = not checked
            cb:SetChecked(v)
            set(name, v)
        end)
        cb:SetScript("OnEnter", function() paint(true) end)
        cb:SetScript("OnLeave", function() paint(false) end)
        cbs[r] = cbs[r] or {}
        cbs[r][col + 1] = cb
    end
    rf._reflow = function(w)
        local colW = floor(w / perRow)
        for r = 1, rows do
            for c = 1, perRow do
                local cb = cbs[r] and cbs[r][c]
                if cb then
                    cb:ClearAllPoints()
                    cb:SetPoint("LEFT", rf[r], "LEFT", (c - 1) * colW, 0)
                end
            end
        end
    end
    parent:SetHeight(rows * 24)
    parent._reflow = rf._reflow
    return parent
end

local function Slider(parent, text, minV, maxV, step, get, set, fmt, tipLines)
    local f = CreateFrame("Frame", nil, parent)
    f:SetHeight(46); f:SetWidth(620)
    local lbl = FS(f, "OVERLAY", FONT_BODY)
    lbl:SetPoint("TOPLEFT", f, "TOPLEFT", 0, -2); lbl:SetText(text or "")
    lbl:SetTextColor(C(TC.white))
    if tipLines then Tip(lbl, text, tipLines) end
    local s = CreateFrame("Slider", nil, f)
    s:SetSize(300, 18); s:SetPoint("TOPLEFT", lbl, "BOTTOMLEFT", 0, -7)
    if s.SetOrientation then s:SetOrientation("HORIZONTAL") end
    s:EnableMouse(true)
    local track = CreateFrame("Frame", nil, s, "BackdropTemplate")
    track:SetPoint("LEFT", s, "LEFT", 0, 0); track:SetPoint("RIGHT", s, "RIGHT", 0, 0)
    track:SetHeight(6)
    Panel(track, TC.card, 1, 1, 1, TC.line)
    local fill = track:CreateTexture(nil, "ARTWORK")
    fill:SetPoint("LEFT", track, "LEFT", 0, 0); fill:SetHeight(4)
    fill:SetColorTexture(TC.accent[1], TC.accent[2], TC.accent[3], 0.9)
    local thumb = CreateFrame("Frame", nil, s, "BackdropTemplate")
    thumb:SetSize(12, 18)
    Panel(thumb, TC.gold, 1, 1, 1, TC.goldLight)
    s:SetMinMaxValues(minV, maxV); s:SetValueStep(step); s:SetObeyStepOnDrag(true)
    local vt = FS(f, "OVERLAY", FONT_SMALL)
    vt:SetPoint("RIGHT", f, "RIGHT", -6, -25)
    vt:SetWidth(90); vt:SetJustifyH("RIGHT")
    vt:SetTextColor(C(TC.goldLight))
    local function draw(v)
        vt:SetText(fmt and fmt(v) or string.format("%.2f", v))
        local sw = (tonumber(s:GetWidth()) or 300)
        local range = maxV - minV
        local frac = range > 0 and ((tonumber(v) or minV) - minV) / range or 0
        if frac < 0 then frac = 0 elseif frac > 1 then frac = 1 end
        local tw = math.max(1, floor((sw - 12) * frac) + 6)
        fill:SetWidth(tw)
        thumb:ClearAllPoints()
        thumb:SetPoint("CENTER", s, "LEFT", 6 + frac * (sw - 12), 0)
    end
    s:SetScript("OnValueChanged", function(_, v) draw(v); set(v) end)
    s.Refresh = function() s:SetValue(get()); draw(get()) end
    s._draw = draw
    s.Refresh()
    f.slider = s
    f._reflow = function(width)
        local sw = math.max(140, math.min(400, width * 0.55))
        s:SetWidth(sw)
        draw(tonumber(s:GetValue()) or get())
    end
    f._tip = tipLines
    return f
end

local function TextBox(parent, text, get, set, w, tipLines)
    local f = CreateFrame("Frame", nil, parent)
    f:SetHeight(48); f:SetWidth(620)
    local lbl = FS(f, "OVERLAY", FONT_BODY)
    lbl:SetPoint("TOPLEFT", f, "TOPLEFT", 0, -2); lbl:SetText(text or "")
    lbl:SetTextColor(C(TC.white))
    if tipLines then Tip(lbl, text, tipLines) end
    local box = CreateFrame("Frame", nil, f, "BackdropTemplate")
    box:SetPoint("TOPLEFT", lbl, "BOTTOMLEFT", 0, -7); box:SetSize(w or 520, 24)
    Panel(box, TC.card, 1, 1, 1, TC.line)
    local eb = CreateFrame("EditBox", nil, box, "BackdropTemplate")
    eb:SetPoint("LEFT", box, "LEFT", 8, 0); eb:SetPoint("RIGHT", box, "RIGHT", -8, 0); eb:SetHeight(20)
    eb:SetAutoFocus(false)
    ApplyFont(eb, FONT_SMALL)
    eb:SetTextColor(C(TC.white))
    eb:SetText(tostring(get() ~= nil and get() or ""))
    eb:SetScript("OnEnterPressed", function(self)
        set(self:GetText()); self:ClearFocus(); self:SetText(tostring(get()))
    end)
    eb:SetScript("OnEscapePressed", function(self) self:ClearFocus(); self:SetText(tostring(get())) end)
    eb:SetScript("OnEditFocusGained", function() Panel(box, TC.card, 1, 1, 1, TC.accent) end)
    eb:SetScript("OnEditFocusLost", function() Panel(box, TC.card, 1, 1, 1, TC.line) end)
    f.box = eb; f.field = box
    f._reflow = function(width) box:SetWidth(math.max(160, width - 80)) end
    return f
end

local function Stack(parent, topOffset, xOffset)
    local st = { last = nil, off = topOffset or -6, x = xOffset or 14, rows = {} }
    function st.Add(h)
        local f = CreateFrame("Frame", nil, parent)
        f:SetHeight(h or 26); f:SetWidth(620)
        if st.last then f:SetPoint("TOPLEFT", st.last, "BOTTOMLEFT", 0, -4)
        else           f:SetPoint("TOPLEFT", parent, "TOPLEFT", st.x, st.off) end
        st.last = f
        st.rows[#st.rows + 1] = f
        return f
    end
    function st:Resize(w)
        for _, r in ipairs(self.rows) do
            r:SetWidth(w)
            if r._reflow then r._reflow(w) end
        end
        self.width = w
    end
    return st
end

--================================ Chart engine (TradingView-style area chart)
local function niceCeil(v)
    if v <= 0 then return 1 end
    local e = floor(math.log(v) / math.log(10))
    local p = 10 ^ e
    local f = v / p
    local n
    if f <= 1 then n = 1 elseif f <= 2 then n = 2 elseif f <= 2.5 then n = 2.5
    elseif f <= 5 then n = 5 else n = 10 end
    return n * p
end

local function coinShort(c)
    c = tonumber(c) or 0
    if c >= 10000 then return string.format("%.1fg", c / 10000) end
    if c >= 100 then return string.format("%ds", floor(c / 100 + 0.5)) end
    return tostring(floor(c + 0.5)) .. "c"
end

local function axisFmt(v, mode)
    if mode == "coin" then return coinShort(v)
    elseif mode == "float" then
        if v == floor(v) then return tostring(floor(v)) end
        return string.format("%.1f", v)
    end
    return tostring(floor(v + 0.5))
end

local function MakeChart(parent, height, width, opts)
    opts = opts or {}
    local chart = CreateFrame("Frame", nil, parent, "BackdropTemplate")
    chart:SetSize(width or 620, height or 140)
    Panel(chart, TC.panel, 0.94, 1, 1, TC.line)

    chart.opts = {
        fmt  = opts.fmt or "int",
        name = opts.name or "Value",
        color = opts.color or TC.accent,
    }
    local ax = chart.opts.color
    chart._color = { ax[1] or ax.r or 0.66, ax[2] or ax.g or 0.45, ax[3] or ax.b or 0.96 }

    chart.data = {}
    chart._pool = { grid = {}, ylbl = {}, xlbl = {}, fill = {}, seg = {}, dot = {}, hit = {} }

    chart.legend = FS(chart, "OVERLAY", FONT_SMALL)
    chart.legend:SetPoint("TOPLEFT", chart, "TOPLEFT", 12, -8)
    chart.legend:SetTextColor(C(TC.white))
    chart.legend:SetJustifyH("LEFT")

    chart.valueLbl = FS(chart, "OVERLAY", FONT_SMALL)
    chart.valueLbl:SetPoint("TOPRIGHT", chart, "TOPRIGHT", -12, -8)
    chart.valueLbl:SetJustifyH("RIGHT")
    chart.valueLbl:SetTextColor(C(TC.muted))

    chart.emptyLbl = FS(chart, "OVERLAY", FONT_SMALL)
    chart.emptyLbl:SetPoint("CENTER", chart, "CENTER", 0, 4)
    chart.emptyLbl:SetTextColor(C(TC.off))
    chart.emptyLbl:SetText("No data yet")
    chart.emptyLbl:Hide()

    chart.vline = chart:CreateTexture(nil, "OVERLAY")
    chart.vline:SetColorTexture(TC.white[1], TC.white[2], TC.white[3], 0.28)
    chart.vline:Hide()
    chart.hline = chart:CreateTexture(nil, "OVERLAY")
    chart.hline:SetColorTexture(TC.gold[1], TC.gold[2], TC.gold[3], 0.38)
    chart.hline:Hide()
    chart.hdot = chart:CreateTexture(nil, "OVERLAY")
    chart.hdot:SetColorTexture(TC.white[1], TC.white[2], TC.white[3], 1)
    chart.hdot:SetSize(7, 7)
    chart.hdot:Hide()
    chart.areaGlow = chart:CreateTexture(nil, "BACKGROUND")
    chart.areaGlow:SetPoint("TOPLEFT", chart, "TOPLEFT", 0, 0)
    chart.areaGlow:SetPoint("BOTTOMRIGHT", chart, "BOTTOMRIGHT", 0, 0)
    chart.areaGlow:SetColorTexture(TC.accent[1], TC.accent[2], TC.accent[3], 0.04)

    chart:SetScript("OnHide", function() UI.HideTip() end)

    local P = chart._pool
    local function hideAll()
        for _, list in pairs(P) do
            for i = 1, #list do
                local o = list[i]
                if o and o.Hide then o:Hide() end
            end
        end
    end
    local function get(list, i, factory)
        local o = list[i]
        if not o then o = factory(); list[i] = o end
        if o.Show then o:Show() end
        return o
    end

    function chart:RestoreLegend()
        local rows = self.data
        local last = rows[#rows]
        local cc = Code(self._color)
        local txt = cc .. "\226\151\143|r  " .. (self.opts.name or "Value")
        if last then
            txt = txt .. "   " .. Code(TC.white) .. tostring(last.disp or axisFmt(tonumber(last.v) or 0, self.opts.fmt)) .. "|r"
            if last.label then txt = txt .. "   " .. Code(TC.muted) .. tostring(last.label) .. "|r" end
        end
        self.legend:SetText(txt)
        self.valueLbl:SetText(self.opts.name or "")
    end

    function chart:Draw()
        local w = tonumber(self:GetWidth()) or 620
        local h = tonumber(self:GetHeight()) or 140
        if w < 40 then w = 620 end
        if h < 30 then h = 140 end
        hideAll()
        self.vline:Hide(); self.hline:Hide(); self.hdot:Hide()
        if not self:IsShown() and false then return end

        local rows = self.data or {}
        local n = #rows
        local mode = self.opts.fmt or "int"
        local cr, cg, cb = self._color[1], self._color[2], self._color[3]

        local x0, x1 = 48, w - 14
        local y0, y1 = 28, h - 24
        if x1 - x0 < 40 then x0 = 8; x1 = w - 6 end
        if y1 - y0 < 20 then y0 = 4; y1 = h - 4 end
        local plotW, plotH = x1 - x0, y1 - y0

        local maxV = 0
        for i = 1, n do
            local v = tonumber(rows[i].v) or 0
            if v > maxV then maxV = v end
        end
        local topV
        if maxV <= 0 then
            topV = (mode == "int") and 4 or 1
        elseif mode == "int" then
            if maxV <= 4 then topV = 4 else topV = ceil(ceil(maxV * 1.1) / 4) * 4 end
        else
            topV = niceCeil(maxV * 1.08)
            if topV <= 0 then topV = 1 end
        end

        -- Horizontal grid + y axis labels
        for i = 0, 4 do
            local frac = i / 4
            local gy = y0 + plotH * frac
            local line = get(P.grid, i + 1, function()
                local t = self:CreateTexture(nil, "BACKGROUND"); return t
            end)
            line:ClearAllPoints()
            line:SetPoint("BOTTOMLEFT", self, "BOTTOMLEFT", x0, gy)
            line:SetSize(plotW, 1)
            local a = (i == 0) and 0.85 or 0.34
            line:SetColorTexture(TC.line[1], TC.line[2], TC.line[3], a)

            local lbl = get(P.ylbl, i + 1, function()
                local f = FS(self, "OVERLAY", FONT_TINY)
                f:SetWidth(x0 - 8); f:SetJustifyH("RIGHT"); f:SetHeight(14); return f
            end)
            lbl:ClearAllPoints()
            lbl:SetPoint("RIGHT", self, "BOTTOMLEFT", x0 - 7, gy - 7)
            lbl:SetText(axisFmt(topV * frac, mode))
            lbl:SetTextColor(C(TC.off))
        end

        if n == 0 then
            self.emptyLbl:SetText("No data yet")
            self.emptyLbl:Show()
            self:RestoreLegend()
            return
        end

        local seen = false
        for i = 1, n do if (tonumber(rows[i].v) or 0) > 0 then seen = true break end end
        if not seen then
            self.emptyLbl:SetText("No activity recorded in this period")
            self.emptyLbl:Show()
        else
            self.emptyLbl:Hide()
        end

        local slotW = plotW / n
        local pts = {}
        for i = 1, n do
            local v = tonumber(rows[i].v) or 0
            local cx = x0 + (i - 0.5) * slotW
            local vy = y0 + (v > 0 and math.max(1, v / topV) or 0) * plotH
            pts[i] = { x = cx, y = vy, v = v }
        end

        -- Area fills (one gradient column per slot => smooth silhouette under the line)
        local hasGrad = (type(CreateColor) == "function" and type(UIParent) ~= "nil")
        for i = 1, n do
            local p = pts[i]
            if p.y > y0 then
                local fill = get(P.fill, i, function()
                    local t = self:CreateTexture(nil, "BACKGROUND"); return t
                end)
                fill:ClearAllPoints()
                fill:SetPoint("BOTTOMLEFT", self, "BOTTOMLEFT", x0 + (i - 1) * slotW, y0)
                fill:SetSize(slotW + 0.6, p.y - y0)
                local ok = false
                if hasGrad and fill.SetGradient then
                    ok = pcall(function()
                        -- first colour is the bottom edge, second the top edge (line side stays strongest)
                        fill:SetGradient("VERTICAL", CreateColor(cr, cg, cb, 0.02), CreateColor(cr, cg, cb, 0.38))
                    end)
                end
                if not ok then fill:SetColorTexture(cr, cg, cb, 0.15) end
            end
        end

        -- Line segments between points
        for i = 1, n - 1 do
            local a, b = pts[i], pts[i + 1]
            if a.y > y0 or b.y > y0 then
                local dx, dy = b.x - a.x, b.y - a.y
                local len = math.sqrt(dx * dx + dy * dy)
                if len > 0.1 then
                    local seg = get(P.seg, i, function()
                        local t = self:CreateTexture(nil, "ARTWORK"); return t
                    end)
                    seg:ClearAllPoints()
                    seg:SetSize(len + 1, 2)
                    seg:SetPoint("CENTER", self, "BOTTOMLEFT", (a.x + b.x) / 2, (a.y + b.y) / 2)
                    seg:SetColorTexture(cr, cg, cb, 0.95)
                    if seg.SetRotation then
                        -- positive SetRotation is counter-clockwise in UI coordinates (y up)
                        pcall(seg.SetRotation, seg, atan2(dy, dx))
                    end
                end
            end
        end

        -- Point markers
        for i = 1, n do
            local p = pts[i]
            if p.v > 0 then
                local dot = get(P.dot, i, function()
                    local t = self:CreateTexture(nil, "OVERLAY"); return t
                end)
                dot:ClearAllPoints()
                dot:SetSize(5, 5)
                dot:SetPoint("CENTER", self, "BOTTOMLEFT", p.x, p.y)
                dot:SetColorTexture(TC.white[1], TC.white[2], TC.white[3], 0.95)
            end
        end

        -- Vertical grid + x labels
        local maxLabels = math.max(2, floor(plotW / 74))
        local step = math.max(1, ceil(n / maxLabels))
        local xi = 0
        for i = 1, n do
            if (i - 1) % step == 0 or i == n then
                local p = pts[i]
                local row = rows[i]
                if i > 1 then
                    xi = xi + 1
                    local vline = get(P.grid, 5 + xi, function()
                        local t = self:CreateTexture(nil, "BACKGROUND"); return t
                    end)
                    vline:ClearAllPoints()
                    vline:SetPoint("BOTTOMLEFT", self, "BOTTOMLEFT", p.x, y0)
                    vline:SetSize(1, plotH)
                    vline:SetColorTexture(TC.line[1], TC.line[2], TC.line[3], 0.24)
                end
                local lbl = get(P.xlbl, xi + 1, function()
                    local f = FS(self, "OVERLAY", FONT_TINY)
                    f:SetWidth(46); f:SetHeight(14); f:SetJustifyH("CENTER"); return f
                end)
                lbl:ClearAllPoints()
                lbl:SetPoint("TOP", self, "BOTTOMLEFT", p.x, y0 - 5)
                lbl:SetText(tostring(row.label or i))
                lbl:SetTextColor(C(TC.off))
                xi = xi + 1
            end
        end

        -- Hover hit zones: crosshair + tooltip
        for i = 1, n do
            local p = pts[i]
            local row = rows[i]
            local hit = get(P.hit, i, function()
                local f = CreateFrame("Frame", nil, self)
                f:EnableMouse(true)
                return f
            end)
            hit:ClearAllPoints()
            hit:SetPoint("BOTTOMLEFT", self, "BOTTOMLEFT", x0 + (i - 1) * slotW, y0)
            hit:SetSize(math.max(1, slotW), plotH)
            local disp = tostring(row.disp or axisFmt(p.v, mode))
            local title = (self.opts.name or "Value") .. "  -  " .. tostring(row.label or "")
            hit:SetScript("OnEnter", function(f)
                self.vline:ClearAllPoints()
                self.vline:SetPoint("BOTTOMLEFT", self, "BOTTOMLEFT", p.x - 0.5, y0)
                self.vline:SetSize(1, plotH); self.vline:Show()
                if p.y > y0 then
                    self.hline:ClearAllPoints()
                    self.hline:SetPoint("BOTTOMLEFT", self, "BOTTOMLEFT", x0, p.y - 0.5)
                    self.hline:SetSize(plotW, 1); self.hline:Show()
                    self.hdot:ClearAllPoints()
                    self.hdot:SetPoint("CENTER", self, "BOTTOMLEFT", p.x, p.y); self.hdot:Show()
                else
                    self.hline:Hide(); self.hdot:Hide()
                end
                local cc = Code(self._color)
                local txt = cc .. "\226\151\143|r  " .. (self.opts.name or "Value") .. "   " .. Code(TC.white) .. disp .. "|r"
                if row.label then txt = txt .. "   " .. Code(TC.muted) .. tostring(row.label) .. "|r" end
                self.legend:SetText(txt)
                local body = row.tip
                if body == nil then body = disp end
                UI.ShowTip(f, tostring(row.tipTitle or title), body)
            end)
            hit:SetScript("OnLeave", function()
                self.vline:Hide(); self.hline:Hide(); self.hdot:Hide()
                self:RestoreLegend()
                UI.HideTip()
            end)
        end
        self._n = n
        self:RestoreLegend()
    end

    function chart:SetData(rows, name, fmt)
        self.data = rows or {}
        if name then self.opts.name = name end
        if fmt then self.opts.fmt = fmt end
        self:Draw()
    end

    function chart:Resize(w, h)
        self:SetSize(math.max(60, w), math.max(50, h))
        self:Draw()
    end

    return chart
end

-- Wuber-style bar-chart helper (same engine, area/line visuals)
local function MakeBars(parent, y, count, height, width, r, g, b, opts)
    opts = opts or {}
    local chart = MakeChart(parent, (opts.h or height) + 18, width, {
        fmt = opts.fmt or "int",
        name = opts.name or "Value",
        color = { r or TC.accent[1], g or TC.accent[2], b or TC.accent[3] },
    })
    chart:SetPoint("TOPLEFT", parent, "TOPLEFT", 14, y)
    return chart
end

local function DrawBars(chart, rows, name, fmt)
    if chart then chart:SetData(rows, name, fmt) end
end

----------------------------------------------------------------- window (Wuber tablet)
local WIN_MIN_W, WIN_MIN_H = 860, 600
local WIN_MAX_W, WIN_MAX_H = 1800, 1200
local WIN_DEF_W, WIN_DEF_H = 1040, 720

local function ClampSize(w, h)
    w = tonumber(w) or WIN_DEF_W; h = tonumber(h) or WIN_DEF_H
    if w < WIN_MIN_W then w = WIN_MIN_W elseif w > WIN_MAX_W then w = WIN_MAX_W end
    if h < WIN_MIN_H then h = WIN_MIN_H elseif h > WIN_MAX_H then h = WIN_MAX_H end
    return floor(w + 0.5), floor(h + 0.5)
end

local initW, initH = WIN_DEF_W, WIN_DEF_H
if WA.db and WA.db.ui then initW, initH = ClampSize(WA.db.ui.w, WA.db.ui.h) end

local frame = CreateFrame("Frame", "WuberTabletWindow", UIParent, "BackdropTemplate")
frame:SetSize(initW, initH)
frame:SetPoint("CENTER")
frame:SetFrameStrata("MEDIUM")
frame:SetMovable(true); frame:EnableMouse(true)
frame:RegisterForDrag("LeftButton")
frame:SetScript("OnDragStart", function(self) self:StartMoving() end)
frame:SetScript("OnDragStop", function(self) self:StopMovingOrSizing() end)
frame:SetClampedToScreen(true)
frame:SetResizable(true)
if frame.SetResizeBounds then
    pcall(frame.SetResizeBounds, frame, WIN_MIN_W, WIN_MIN_H, WIN_MAX_W, WIN_MAX_H)
else
    if frame.SetMinResize then pcall(frame.SetMinResize, frame, WIN_MIN_W, WIN_MIN_H) end
    if frame.SetMaxResize then pcall(frame.SetMaxResize, frame, WIN_MAX_W, WIN_MAX_H) end
end
-- Wuber glass tablet chrome: soft shadow, dark bezel, rounded night-glass gradient
-- (mix look: 22% see-through), top sheen and rim light, all from Wuber's own art.
local WIN_RADIUS, WIN_BEZEL, WIN_OUT = 26, 3, 16
if HAS_WUBER_ART then
    local sh = MakeNine(frame, "shadow", 30, 0.5, "BACKGROUND", -8, WIN_OUT)
    if sh then PainNine(sh, { 0, 0, 0 }, 0.62) end
end
local bez = MakeNine(frame, "rounded", WIN_RADIUS, 0.25, "BACKGROUND", -7)
if bez then PainNine(bez, { 7/255, 6/255, 13/255 }, 1) end
local glass9 = MakeNine(frame, "rounded", WIN_RADIUS - WIN_BEZEL, 0.25, "BACKGROUND", -5, -WIN_BEZEL)
if glass9 then PaintNineGradient(glass9, { 35/255, 28/255, 61/255 }, 0.80, { 11/255, 11/255, 22/255 }, 0.88) end
local sheen = frame:CreateTexture(nil, "BACKGROUND", nil, -4)
sheen:SetPoint("TOPLEFT", frame, "TOPLEFT", 22, -6)
sheen:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -22, -6)
sheen:SetHeight(110)
do
    sheen:SetTexture("Interface\\Buttons\\WHITE8X8")
    local ok = false
    if type(CreateColor) == "function" and sheen.SetGradient then
        ok = pcall(function()
            sheen:SetGradient("VERTICAL", CreateColor(1, 1, 1, 0), CreateColor(0.9, 0.85, 1, 0.075))
        end)
    end
    if not ok then sheen:SetColorTexture(1, 1, 1, 0.035) end
end
if HAS_WUBER_ART then
    local rim = MakeNine(frame, "rounded_edge", WIN_RADIUS, 0.25, "ARTWORK", 2)
    if rim then PainNine(rim, { 1, 1, 1 }, 0.18) end
end
frame:Hide()
if _G.UISpecialFrames then tinsert(UISpecialFrames, "WuberTabletWindow") end

-- safe frame level helper (some older clients/mocks don't expose GetFrameLevel)
local frameLv = 0
if type(frame.GetFrameLevel) == "function" then
    local ok, lv = pcall(frame.GetFrameLevel, frame)
    if ok and type(lv) == "number" then frameLv = lv end
end
local function SetLv(f, n)
    if type(f.SetFrameLevel) == "function" then pcall(f.SetFrameLevel, f, frameLv + n) end
end

-- tablet status bar: clock + brand (left), Dynamic Island (centre), signal + battery (right)
local topBar = CreateFrame("Frame", nil, frame)
topBar:SetPoint("TOPLEFT", frame, "TOPLEFT", 18, -5)
topBar:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -18, -5)
topBar:SetHeight(20)
SetLv(topBar, 2)
topBar:EnableMouse(false)

local clockLbl = FS(topBar, "OVERLAY", FONT_SMALL)
clockLbl:SetPoint("LEFT", topBar, "LEFT", 4, 0)
clockLbl:SetTextColor(C(TC.white))
clockLbl:SetText(date("%H:%M"))

local title = FS(topBar, "OVERLAY", FONT_HEADING)
title:SetPoint("LEFT", clockLbl, "RIGHT", 12, 0)
title:SetText("|cffA974F5\226\151\143|r  Wuber Tablet")
title:SetTextColor(C(TC.white))
local versionLbl = FS(topBar, "OVERLAY", FONT_TINY)
versionLbl:SetPoint("LEFT", title, "RIGHT", 7, -1)
versionLbl:SetTextColor(C(TC.off))
versionLbl:SetText("v" .. WA.Version .. "  TABLET")

-- Dynamic Island pill showing the active tab
local island = CreateFrame("Frame", nil, topBar)
island:SetSize(124, 18)
island:SetPoint("CENTER", topBar, "CENTER", 0, 0)
Panel(island, TC.black, 0.94, 1, 1, { 0, 0, 0 }, 9)
local islandDot = island:CreateTexture(nil, "OVERLAY")
if HAS_WUBER_ART then
    islandDot:SetTexture(NINE_PATH .. "circle")
    islandDot:SetVertexColor(TC.accent[1], TC.accent[2], TC.accent[3], 1)
else
    islandDot:SetColorTexture(TC.accent[1], TC.accent[2], TC.accent[3], 1)
end
islandDot:SetSize(5, 5)
islandDot:SetPoint("LEFT", island, "LEFT", 12, 0)
local islandTxt = FS(island, "OVERLAY", FONT_TINY)
islandTxt:SetPoint("LEFT", islandDot, "RIGHT", 6, 0)
islandTxt:SetTextColor(C(TC.muted))
islandTxt:SetText("GENERAL")

-- right ear: signal bars + battery (Wuber art)
local right = CreateFrame("Frame", nil, topBar)
right:SetSize(60, 16)
right:SetPoint("RIGHT", topBar, "RIGHT", -26, 0) -- leaves room for the X close button

local sigBtn = CreateFrame("Button", nil, right)
sigBtn:SetSize(18, 11)
sigBtn:SetPoint("LEFT", right, "LEFT", 0, 0)
local sigDim = sigBtn:CreateTexture(nil, "ARTWORK")
local sigLit = sigBtn:CreateTexture(nil, "OVERLAY")
if HAS_WUBER_ART then
    sigDim:SetTexture(NINE_PATH .. "signal")
    sigLit:SetTexture(NINE_PATH .. "signal")
    sigDim:SetAllPoints(sigBtn)
    sigLit:SetPoint("TOPLEFT", sigBtn, "TOPLEFT", 0, 0)
    sigLit:SetPoint("BOTTOMLEFT", sigBtn, "BOTTOMLEFT", 0, 0)
    sigDim:SetVertexColor(1, 1, 1, 0.28)
else
    for i = 1, 4 do
        local b = sigBtn:CreateTexture(nil, "ARTWORK")
        b:SetColorTexture(1, 1, 1, 0.28)
        b:SetSize(3, 3 + i * 2)
        b:SetPoint("BOTTOMLEFT", sigBtn, "BOTTOMLEFT", (i - 1) * 5, 0)
    end
end
local function UpdateSignal()
    local up = WuberLoaded()
    local bars = up and 4 or 2
    local col = up and TC.green or TC.amber
    if HAS_WUBER_ART then
        sigLit:SetWidth(18 * bars / 4)
        sigLit:SetTexCoord(0, bars / 4, 0, 1)
        sigLit:SetVertexColor(col[1], col[2], col[3], 1)
    end
end
UpdateSignal()
Tip(sigBtn, "Wuber signal", "4 bars = Wuber connected. 2 amber bars = Wuber not loaded.")

local battBtn = CreateFrame("Button", nil, right)
battBtn:SetSize(26, 12)
battBtn:SetPoint("LEFT", sigBtn, "RIGHT", 6, 0)
if HAS_WUBER_ART then
    local battOut = battBtn:CreateTexture(nil, "ARTWORK")
    battOut:SetTexture(NINE_PATH .. "icons")
    battOut:SetTexCoord(274/512, 338/512, 446/512, 478/512)
    battOut:SetAllPoints(battBtn)
    battOut:SetVertexColor(1, 1, 1, 0.55)
    local battFill = battBtn:CreateTexture(nil, "OVERLAY")
    battFill:SetTexture(NINE_PATH .. "battery_fill")
    battFill:SetPoint("TOPLEFT", battBtn, "TOPLEFT", 0, 0)
    battFill:SetPoint("BOTTOMLEFT", battBtn, "BOTTOMLEFT", 0, 0)
    battFill:SetWidth(26 * 0.72)
    battFill:SetTexCoord(0, 0.72, 0, 1)
    battFill:SetVertexColor(TC.white[1], TC.white[2], TC.white[3], 1)
else
    local battOut = battBtn:CreateTexture(nil, "ARTWORK")
    battOut:SetColorTexture(1, 1, 1, 0.35)
    battOut:SetAllPoints(battBtn)
end
Tip(battBtn, "Battery", "Tablet battery: 72% charge, matching Wuber's status bar.")

-- close button (top-right X): tap to hide the window, same as the bottom home pill.
-- Locals live in a do-block: the main chunk is ~197 locals and Lua 5.1 allows 200.
do
    local closeBtn = CreateFrame("Button", nil, topBar)
    closeBtn:SetSize(22, 16)
    closeBtn:SetPoint("RIGHT", topBar, "RIGHT", -2, 0)
    SetLv(closeBtn, 6)
    local closeX = FS(closeBtn, "OVERLAY", Font("bold", 13))
    closeX:SetPoint("CENTER", closeBtn, "CENTER", 0, -1)
    closeX:SetText("\195\151")
    local function PaintClose(hover, down)
        local fill = down and TC.gold or (hover and TC.red or TC.card)
        local border = down and TC.goldPress or (hover and TC.red or TC.line)
        Panel(closeBtn, fill, 1, 1, 1, border, 8)
        local r, g, b = C(TC.white)
        closeX:SetTextColor(r, g, b, hover and 1 or 0.85)
    end
    PaintClose(false, false)
    closeBtn:SetScript("OnEnter", function(self)
        PaintClose(true, false)
        UI.ShowTip(self, "Close", "Hide Wuber Tablet. The minimap W or /wt opens it again.")
    end)
    closeBtn:SetScript("OnLeave", function()
        PaintClose(false, false)
        UI.HideTip()
    end)
    closeBtn:SetScript("OnMouseDown", function() PaintClose(true, true) end)
    closeBtn:SetScript("OnMouseUp", function() PaintClose(true, false) end)
    closeBtn:SetScript("OnClick", function()
        UI.HideTip()
        frame:Hide()
    end)
end

-- resize grip: drag the lower-right corner
local grip = CreateFrame("Button", nil, frame)
grip:SetSize(18, 18)
grip:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -5, 5)
grip:EnableMouse(true)
Panel(grip, TC.card, 1, 1, 1, TC.line)
for i = 1, 3 do
    local dot = grip:CreateTexture(nil, "ARTWORK")
    dot:SetSize(2, 2)
    dot:SetPoint("BOTTOMRIGHT", grip, "BOTTOMRIGHT", -(i * 3 + 1), i * 3 + 1)
    dot:SetColorTexture(TC.accent[1], TC.accent[2], TC.accent[3], 0.95)
end
grip:SetScript("OnMouseDown", function() frame:StartSizing("BOTTOMRIGHT") end)
grip:SetScript("OnMouseUp", function() frame:StopMovingOrSizing() end)
grip:SetScript("OnEnter", function(self) UI.ShowTip(self, "Resize window", "Drag to resize Wuber Tablet. The layout adapts to the new size and is saved per profile.") end)
grip:SetScript("OnLeave", function() UI.HideTip() end)

-- home indicator (tablet close): tap the bottom pill to hide the window
local homeBtn = CreateFrame("Button", nil, frame)
homeBtn:SetSize(170, 18)
homeBtn:SetPoint("BOTTOM", frame, "BOTTOM", 0, 2)
SetLv(homeBtn, 3)
local homePill = CreateFrame("Frame", nil, homeBtn)
homePill:SetSize(112, 4)
homePill:SetPoint("CENTER", homeBtn, "CENTER", 0, 0)
Panel(homePill, { 1, 1, 1 }, 0.72, 1, 1, { 1, 1, 1 }, 2)
homeBtn:SetScript("OnClick", function() frame:Hide() end)
homeBtn:SetScript("OnEnter", function(self)
    Panel(homePill, { 1, 1, 1 }, 1, 1, 1, { 1, 1, 1 }, 2)
    UI.ShowTip(self, "Close", "Hide Wuber Tablet. The minimap W or /wt opens it again.")
end)
homeBtn:SetScript("OnLeave", function()
    Panel(homePill, { 1, 1, 1 }, 0.72, 1, 1, { 1, 1, 1 }, 2)
    UI.HideTip()
end)

local tabRule = frame:CreateTexture(nil, "ARTWORK")
tabRule:SetColorTexture(TC.line[1], TC.line[2], TC.line[3], 0.45)

-- slim Wuber scrollbar helpers (shared by grids + the Wuber recording list)
local function ScrollMax(sf)
    if not (sf and sf.GetVerticalScrollRange) then return 0 end
    local a, b = sf:GetVerticalScrollRange()
    if type(a) == "number" and type(b) == "number" then return Max(a, b) end
    return tonumber(a) or tonumber(b) or 0
end

-- Slim Wuber scrollbar: hides ScrollFrameTemplate's Blizzard art and overlays a 4px track + violet thumb.
local function SkinScrollSF(sf, trackParent, width)
    local w = width or 4
    local sbar = sf.ScrollBar
    if not sbar and sf.GetName then
        local nm = sf:GetName()
        if nm then sbar = _G[nm .. "ScrollBar"] end
    end
    if sbar and (type(sbar) == "table" or type(sbar) == "userdata") and sbar.Hide then pcall(sbar.Hide, sbar) end
    local track = CreateFrame("Frame", nil, trackParent or sf)
    track:SetWidth(w)
    track:SetHeight(10)
    local bg = track:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints(track)
    bg:SetColorTexture(TC.card[1], TC.card[2], TC.card[3], 0.9)
    local thumb = track:CreateTexture(nil, "ARTWORK")
    thumb:SetWidth(w)
    thumb:SetHeight(20)
    thumb:SetColorTexture(TC.accent[1], TC.accent[2], TC.accent[3], 0.95)
    thumb:SetPoint("TOPLEFT", track, "TOPLEFT", 0, 0)
    track:Hide()
    local function update()
        local range = ScrollMax(sf)
        local th = tonumber(track:GetHeight()) or 0
        if range <= 0 or th <= 0 then track:Hide(); return end
        local cur = tonumber(sf:GetVerticalScroll()) or 0
        if cur < 0 then cur = 0 elseif cur > range then cur = range end
        local contentH = th + range
        local thumbH = math.max(18, floor(th * th / contentH + 0.5))
        if thumbH > th then thumbH = th end
        thumb:ClearAllPoints()
        thumb:SetSize(w, thumbH)
        thumb:SetPoint("TOPLEFT", track, "TOPLEFT", 0, -floor((th - thumbH) * (cur / range) + 0.5))
        track:Show()
    end
    track:SetScript("OnSizeChanged", function() update() end)
    sf._slimUpdate = update
    sf:SetScript("OnVerticalScroll", function() update() end)
    sf:SetScript("OnSizeChanged", function() update() end)
    return track, update
end

----------------------------------------------------------------- pages
local TABS = { "General", "Invite", "Spot", "Live", "Crew", "Riders", "Verified", "Customers", "Spots", "Wuber", "Help" }
local TAB_TIPS = {
    General   = "Master switch, Wuber connection info, hook settings (keep hooks OFF), profile reset.",
    Invite    = "Bulk invite engine: rate, burst, group cap, auto-accept, name sources and queue status.",
    Spot      = "Your own summon spot: force #1, keep-alive bump interval, priority value and label patterns.",
    Live      = "Drivers online + places right now, with a 24h orders-per-hour chart for the selected place.",
    Crew      = "Tracked drivers: summons/hour, gold, uptime and a 14-day gold chart.",
    Riders    = "Per-rider summons/gold, averages, peak hour, 12h summons chart and best locations overview.",
    Verified  = "Every verified summon (Wuber counter increase) as its own row: timestamp, driver, customer nick, place, fare and gold.",
    Customers = "Live customers with status, plus paid / finished history and driver payouts.",
    Spots     = "Best places to stand right now: est gold/h, 24h gold curve and your own daily gold.",
    Wuber     = "Record Wuber calls and replay them (x1, xN or loop).",
    Help      = "Slash commands, macro usage and how the addon works.",
}
local pages, tabBtns = {}, {}
local TAB_GAP = 5
local activeTab = "General"

local function ShowTab(name)
    activeTab = name
    for n, p in pairs(pages) do p:Hide() end
    for n, b in pairs(tabBtns) do
        if b.SetActive then b:SetActive(n == name) end
    end
    if pages[name] then pages[name]:Show() end
    if islandTxt then islandTxt:SetText(string.upper(name)) end
    if UI.Layout then UI.Layout() end
    if name == "Crew" and WA.Crew and WA.Crew.Refresh then
        WA.Crew.lastRefresh = 0
        WA.Crew.Refresh()
    elseif name == "Spots" and WA.Spots and WA.Spots.Refresh then
        WA.Spots.lastRefresh = 0
        WA.Spots.Refresh()
    elseif name == "Riders" and WA.Riders and WA.Riders.Refresh then
        WA.Riders.lastRefresh = 0
        WA.Riders.Refresh()
    elseif name == "Customers" and WA.Customers and WA.Customers.Refresh then
        WA.Customers.lastRefresh = 0
        WA.Customers.Refresh()
    elseif name == "Verified" and WA.Verified and WA.Verified.Refresh then
        WA.Verified.lastRefresh = 0
        WA.Verified.Refresh()
    end
    WA.UIRefresh = true
end

local function NewPage(name)
    local p = CreateFrame("Frame", nil, frame)
    p:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, -62)
    p:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 30)
    p:Hide()
    pages[name] = p
    return p
end

for i, name in ipairs(TABS) do
    local b = Button(frame, name, function() ShowTab(name) end, 70, 26, false, name, TAB_TIPS[name] or "Open this tab.")
    tabBtns[name] = b
    b:SetActive(name == activeTab)
end

---------------------------------------------------------------- General
local info1, info2
do
    local p = NewPage("General")
    local st = Stack(p, -6)

    local r = st.Add(26)
    CheckBox(r, "Enable Wuber Tablet (master switch)",
        function() return WA.db.enabled end, function(v) WA.db.enabled = v end)

    r = st.Add(26)
    CheckBox(r, "Wuber function hooks disabled (prevents taint in Blizzard UI)",
        function() return false end, function() WA.db.hook.enabled = false end)

    r = st.Add(44)
    Slider(r, "Wuber hook depth (how deep to walk Wuber tables)", 0, 4, 1,
        function() return WA.db.hook.depth end,
        function(v) WA.db.hook.depth = floor(v) end,
        function(v) return floor(v) .. " levels" end)

    r = st.Add(26)
    CheckBox(r, "Log hooked Wuber calls",
        function() return WA.db.hook.log end, function(v) WA.db.hook.log = v end)
    r = st.Add(26)
    CheckBox(r, "Store last args (needed for bump + replay)",
        function() return WA.db.hook.storeArgs end, function(v) WA.db.hook.storeArgs = v end)

    r = st.Add(30)
    local b1 = Button(r, "Scan Wuber now", function() H.Scan() end, 140); b1:SetPoint("LEFT")
    local b2 = Button(r, "Probe / dump", function() H.Probe() end, 130)
    b2:SetPoint("LEFT", b1, "RIGHT", 6, 0)
    local b3 = Button(r, "Find my spot", function() Spot.Detect() end, 130)
    b3:SetPoint("LEFT", b2, "RIGHT", 6, 0)
    local b4 = Button(r, "Reset profile", function() WA.ResetProfile() end, 110)
    b4:SetPoint("LEFT", b3, "RIGHT", 6, 0)

    r = st.Add(20)
    info1 = NewLabel(r, "", 0.7, 0.85, 1)
    r = st.Add(20)
    info2 = NewLabel(r, "", 0.7, 0.85, 1)

    UI.RefreshGeneral = function()
        info1.fs:SetFormattedText("Wuber: %s | namespaces: %d | hooked fns: %d | errors: %d",
            H.detected and "|cff33E07ADETECTED|r" or "|cffFF5C7ANOT FOUND|r",
            #H.NamespaceList(), H.Count(), WA.Session.errors)
        info2.fs:SetFormattedText("invites: %d | bumps: %d | forced #1: %d | replays: %d",
            WA.Session.invites, WA.Session.bumps, WA.Session.forced, WA.Session.replays)
    end
    p.layout = function(w, h) st:Resize(math.max(200, w - 28)) end
end

---------------------------------------------------------------- Invite + Summon Simulator
local invStat
do
    local p = NewPage("Invite")
    local st = Stack(p, -4)

    local r = st.Add(26)
    CheckBox(r, "Auto invite (rate-limited bulk invites)",
        function() return WA.db.invite.enabled end, function(v) WA.db.invite.enabled = v end)

    r = st.Add(44)
    Slider(r, "Invite rate (per second)", 1, 40, 1,
        function() return WA.db.invite.rate end,
        function(v) WA.db.invite.rate = floor(v) end,
        function(v) return floor(v) .. " / sec" end,
        { "How many invites per second the engine is allowed to send.",
          "Wuber/Blizzard throttle bursts: keep 6-12/sec for smooth bulk inviting." })

    r = st.Add(44)
    Slider(r, "Burst (max per tick)", 1, 20, 1,
        function() return WA.db.invite.burst end,
        function(v) WA.db.invite.burst = floor(v) end,
        function(v) return tostring(floor(v)) end,
        { "Maximum number of invites sent in one flush tick." })

    r = st.Add(44)
    Slider(r, "Flush interval (s)", 0.02, 1.00, 0.01,
        function() return WA.db.invite.tick end,
        function(v) WA.db.invite.tick = v end,
        function(v) return string.format("%.2f s", v) end,
        { "How often the invite queue is flushed.",
          "Lower = smoother rate. The timer starts on PLAYER_LOGIN." })

    r = st.Add(44)
    Slider(r, "Stop inviting at group size (0 = off)", 0, 40, 1,
        function() return WA.db.invite.maxMembers end,
        function(v) WA.db.invite.maxMembers = floor(v) end,
        function(v) return floor(v) == 0 and "off" or floor(v) .. " members" end,
        { "Stop sending invites when the party/raid reaches this size.", "0 = no limit." })

    r = st.Add(26)
    CheckBox(r, "Auto-accept incoming invites (no popup)",
        function() return WA.db.invite.autoAccept end, function(v) WA.db.invite.autoAccept = v end)
    r = st.Add(26)
    CheckBox(r, "Auto convert to raid",
        function() return WA.db.invite.autoRaid end, function(v) WA.db.invite.autoRaid = v end)
    r = st.Add(26)
    CheckBox(r, "De-duplicate names",
        function() return WA.db.invite.dedupe end, function(v) WA.db.invite.dedupe = v end)

    r = st.Add(52)
    CheckBoxGrid(r, { "whisper", "party", "lfg", "wuber", "friends", "guild" },
        function(n) return WA.db.invite.sources[n] end,
        function(n, v) WA.db.invite.sources[n] = v end)

    r = st.Add(30)
    local bQ = Button(r, "Rescan names", function() Inv.Rescan(true) end, 130); bQ:SetPoint("LEFT")
    local bC = Button(r, "Clear queue", function() Inv.queue, Inv.seen = {}, {} end, 110)
    bC:SetPoint("LEFT", bQ, "RIGHT", 6, 0)
    local bS = Button(r, "GO NOW", function() Inv.Rescan(false); Inv.Flush(); Spot.Now() end, 110, 26, true, "GO NOW", "Rescan names, flush the invite queue and force your spot to #1 in every Wuber list.")
    bS:SetPoint("LEFT", bC, "RIGHT", 6, 0)

    r = st.Add(20)
    invStat = NewLabel(r, "", 0.7, 0.85, 1)
    r = st.Add(26)
    local cbSniper = CheckBox(r, "AGGRESSIVE SNIPER: insta-whisper + invite summon requests",
        function() return WA.db.sniper.enabled end, function(v) WA.db.sniper.enabled = v end)
    Tip(cbSniper, "Aggressive sniper", "ON: watches Trade/General/LFG/World plus Say/Yell for summon requests at your spot and instantly whispers the rider + queues an invite. Re-whispers the same asker every few minutes instead of Wuber's once-per-hour/turn rules. Toggle with /wt sniper on | off.")

    UI.RefreshInvite = function()
        local sn = WA.Sniper or {}
        local fc = (WA.Funnel and WA.Funnel.counts) or {}
        invStat.fs:SetFormattedText("q:%d sent:%d | SNIPER %s hit %d w %d inv %d | replied %d joined %d | undercut %d%%",
            #Inv.queue, Inv.sent,
            (WA.db.sniper and WA.db.sniper.enabled) and "ON" or "OFF",
            sn.hits or 0, sn.whispers or 0, sn.invites or 0,
            fc.replied or 0, fc.joined or 0, floor(tonumber(WA.db.sniper and WA.db.sniper.undercutPct) or 0))
        if WA.SimUi and WA.SimUi.Refresh and WA.SimUi.page and WA.SimUi.page:IsShown() then
            WA.SimUi.Refresh()
        end
    end

    -- ============================================================ SIMULATOR STATE (engine functions attach later)
    WA.Sim = WA.Sim or { locks = { { stage = 0, t = 0, dur = 0 }, { stage = 0, t = 0, dur = 0 }, { stage = 0, t = 0, dur = 0 } },
        events = {}, history = {}, elapsed = 0, gold = 0, summons = 0, lost = 0, snipes = 0, orders = 0,
        orderAcc = 0, snipeTimer = 18, chartDirty = true }
    function WA.Sim.FmtTime(sec)
        sec = floor(tonumber(sec) or 0)
        if sec >= 3600 then
            return string.format("%d:%02d:%02d", floor(sec / 3600), floor((sec % 3600) / 60), sec % 60)
        end
        return string.format("%02d:%02d", floor(sec / 60), sec % 60)
    end
    function WA.Sim.FmtCoin(c)
        c = floor(tonumber(c) or 0)
        if c < 0 then c = 0 end
        local g = floor(c / 10000)
        local s = floor((c % 10000) / 100)
        local cc = c % 100
        if g > 0 then return string.format("%dg %ds", g, s) end
        if s > 0 then return string.format("%ds %dc", s, cc) end
        return string.format("%dc", cc)
    end

    WA.SimUi = { lockBox = {}, ev = {} }
    function WA.SimUi.Build(page)
        local U = WA.SimUi
        U.page = page
        U.card = CreateFrame("Frame", nil, page, "BackdropTemplate")
        Panel(U.card, TC.panel, 0.92, 1, 1, TC.line)

        U.title = NewLabel(U.card, "SIMULATOR  |  WHAT IF I HAD A SUMMONER CREW AT THIS SPOT?", TC.gold[1], TC.gold[2], TC.gold[3], FONT_SMALL)
        Tip(U.title, "Summon simulator", "Virtual Wuber market for the selected spot built from your tracked orders/hour, fare and rivals. Nothing in game is cast, clicked or invited - it is a sandbox to test summon/click/sniping setups before you have 3 Warlocks ready.")

        U.prev = Button(U.card, "<", function() if WA.Sim.CyclePlace then WA.Sim.CyclePlace(-1) end end, 28, 24, false, "Previous spot", "Select the previous location.")
        U.spot = Button(U.card, "SPOT", function() if WA.Sim.CyclePlace then WA.Sim.CyclePlace(1) end end, 200, 24, false, "Target spot", "Spot the simulated crew summons at. Click to cycle places, or use < > and BEST.")
        U.next = Button(U.card, ">", function() if WA.Sim.CyclePlace then WA.Sim.CyclePlace(1) end end, 28, 24, false, "Next spot", "Select the next location.")
        U.best = Button(U.card, "BEST", function() if WA.Sim.BestPlace then WA.Sim.BestPlace() end end, 54, 24, false, "Best spot now", "Picks the location with the highest projected gold/hour for the current simulator settings.")

        U.info = NewLabel(U.card, "", TC.white[1], TC.white[2], TC.white[3], FONT_SMALL)
        Tip(U.info, "Spot data + projection", "Demand = orders per hour from tracked history / live Wuber. Fare = live or last observed fare. Rivals = other drivers at the spot. Est = projected gold/hour with the current simulator toggles.")

        U.autoSummon = Button(U.card, "SUMMON:ON", function()
            WA.db.sim.autoSummon = not WA.db.sim.autoSummon
            if WA.Sim.Event then WA.Sim.Event("Auto Summon " .. (WA.db.sim.autoSummon and "ON" or "OFF")) end
        end, 94, 24, false, "Auto Summon (simulated)", "ON: your crew auto-starts summon casts with no wasted seconds. OFF: manual casts take ~60% longer and sometimes fail.")
        U.autoClick = Button(U.card, "CLICK:ON", function()
            WA.db.sim.autoClick = not WA.db.sim.autoClick
            if WA.Sim.Event then WA.Sim.Event("Auto Click " .. (WA.db.sim.autoClick and "ON" or "OFF")) end
        end, 84, 24, false, "Auto Click (simulated)", "ON: clicks accept invite / confirm summon instantly (faster invite, no declined invites). OFF: manual clicking has a ~9s invite wait and 25% declines.")
        U.snipe = Button(U.card, "SNIPE:ON", function()
            WA.db.sim.snipe = not WA.db.sim.snipe
            if WA.Sim.Event then WA.Sim.Event("Aggressive sniping " .. (WA.db.sim.snipe and "ON" or "OFF")) end
        end, 78, 24, false, "Aggressive snipe mode (simulated)", "ON: ULTRA-AGGRESSIVE sniping. Instantly claims every summon request at the spot and intercepts overflow riders from public chat / other spots (adds a huge sniper demand stream), captures ~100% of arrivals whenever a lock is free, and never loses a snipe. Only your crew's cast speed and clickers limit the count. SNIPES counts riders sniped.")
        U.locks = Button(U.card, "CREW 1L+2C", function()
            local cfg = WA.db.sim
            local presets = {
                { 1, 2 }, { 2, 2 }, { 3, 2 }, { 1, 1 }, { 1, 0 },
            }
            local curL, curC = floor(tonumber(cfg.locks) or 1), floor(tonumber(cfg.clickers) or 2)
            local idx = 1
            for i, pr in ipairs(presets) do if pr[1] == curL and pr[2] == curC then idx = i break end end
            local nxt = presets[(idx % #presets) + 1]
            cfg.locks, cfg.clickers = nxt[1], nxt[2]
            if WA.Sim.Event then WA.Sim.Event(string.format("Crew: %d lock(s) + %d clicker(s)", nxt[1], nxt[2])) end
        end, 104, 24, false, "Crew: locks + clickers", "Click to cycle crew presets: 1 lock + 2 clickers (standard, default) -> 2 locks + 2 clickers -> 3 locks + 2 clickers -> 1 lock + 1 clicker -> 1 lock + 0 clickers. A Wuber summon portal needs 2 clickers; with fewer the cast is much slower and often fails.")
        for i = 1, 3 do
            local box = CreateFrame("Frame", nil, U.card, "BackdropTemplate")
            Panel(box, TC.card, 0.95, 1, 1, TC.line)
            local lbl = FS(box, "OVERLAY", FONT_SMALL)
            lbl:SetPoint("TOPLEFT", box, "TOPLEFT", 8, -6)
            lbl:SetText("LOCK " .. i .. "  IDLE")
            lbl:SetTextColor(C(TC.white))
            local bar = CreateFrame("Frame", nil, box, "BackdropTemplate")
            Panel(bar, TC.ink, 0.9, 1, 1, TC.line)
            local fill = bar:CreateTexture(nil, "ARTWORK")
            fill:SetPoint("LEFT", bar, "LEFT", 0, 0)
            fill:SetHeight(4)
            fill:SetColorTexture(TC.accent[1], TC.accent[2], TC.accent[3], 0.95)
            box.lbl, box.bar, box.fill = lbl, bar, fill
            U.lockBox[i] = box
        end

        -- compact sniper aggression slider (0-100%)
        local ag = CreateFrame("Frame", nil, U.card)
        local agLbl = FS(ag, "OVERLAY", FONT_TINY)
        agLbl:SetPoint("LEFT", ag, "LEFT", 0, 0)
        agLbl:SetText("SNIPE AGGRO 100%")
        agLbl:SetTextColor(C(TC.muted))
        local agProbe = FS(ag, "OVERLAY", FONT_SMALL)
        agProbe:SetPoint("LEFT", ag, "LEFT", 0, 0); agProbe:SetText("SNIPE AGGRO 100%")
        local agLblW = math.max(90, floor((agProbe:GetStringWidth() or 120)) + 10)
        agProbe:SetText("")
        local agVal = FS(ag, "OVERLAY", FONT_SMALL)
        agVal:SetPoint("RIGHT", ag, "RIGHT", -2, 0); agVal:SetWidth(40); agVal:SetJustifyH("RIGHT")
        agVal:SetTextColor(C(TC.goldLight)); agVal:SetText("100%")
        local agS = CreateFrame("Slider", nil, ag)
        agS:SetPoint("LEFT", ag, "LEFT", agLblW, 0)
        agS:SetPoint("RIGHT", ag, "RIGHT", -48, 0)
        agS:SetHeight(16)
        if agS.SetOrientation then agS:SetOrientation("HORIZONTAL") end
        agS:EnableMouse(true)
        local agTrack = CreateFrame("Frame", nil, agS, "BackdropTemplate")
        agTrack:SetPoint("LEFT", agS, "LEFT", 0, 0); agTrack:SetPoint("RIGHT", agS, "RIGHT", 0, 0); agTrack:SetHeight(6)
        Panel(agTrack, TC.card, 1, 1, 1, TC.line)
        local agFill = agTrack:CreateTexture(nil, "ARTWORK")
        agFill:SetPoint("LEFT", agTrack, "LEFT", 0, 0); agFill:SetHeight(4)
        agFill:SetColorTexture(TC.amber[1], TC.amber[2], TC.amber[3], 0.95)
        local agThumb = CreateFrame("Frame", nil, agS, "BackdropTemplate")
        agThumb:SetSize(12, 16)
        Panel(agThumb, TC.gold, 1, 1, 1, TC.goldLight)
        agS:SetMinMaxValues(0, 100); agS:SetValueStep(5); if agS.SetObeyStepOnDrag then agS:SetObeyStepOnDrag(true) end
        local agDrawing = false
        local function agDraw(v)
            v = math.max(0, math.min(100, floor(tonumber(v) or 100)))
            agLbl:SetText("SNIPE AGGRO " .. v .. "%")
            agVal:SetText(v .. "%")
            local sw = tonumber(agS:GetWidth()) or 200
            local frac = v / 100
            agFill:SetWidth(math.max(1, floor((sw - 12) * frac) + 6))
            agThumb:ClearAllPoints()
            agThumb:SetPoint("CENTER", agS, "LEFT", 6 + frac * (sw - 12), 0)
        end
        agS:SetScript("OnValueChanged", function(_, v)
            if agDrawing then return end
            agDraw(v)
            if WA.db and WA.db.sim then WA.db.sim.snipeAggro = math.max(0, math.min(100, floor(tonumber(v) or 100))) end
        end)
        U.aggro, U.aggroSlider, U.aggroDraw, U.aggroLabel = ag, agS, agDraw, agLbl
        Tip(U.aggroLabel, "Sniper aggression", "How hard the simulated sniper works (0-100%). 100% = instant claim on every rider, ~100% capture, full overflow demand from public chat + rivals. Lower values reduce capture chance and the extra sniper demand stream.")

        U.stats = NewLabel(U.card, "", TC.gold[1], TC.gold[2], TC.gold[3], FONT_SMALL)
        Tip(U.stats, "Simulated results", "Live running totals of the simulation: sim time, gold earned, summons completed, average gold/hour, orders lost (busy/declined/failed), riders sniped, queue and current rivals.")

        U.run = Button(U.card, "START SIM", function() if WA.Sim.ToggleRun then WA.Sim.ToggleRun() end end, 118, 26, true, "Start / pause simulation", "Runs the simulator in real time (1x clock). Orders arrive from the spot's demand and are served by your simulated Warlocks.")
        U.ff = Button(U.card, "SIM 1H", function() if WA.Sim.FastForward then WA.Sim.FastForward(3600) end end, 84, 26, false, "Fast-forward 1 hour", "Instantly simulates one hour at this spot with the current toggles and fills the chart. Great for comparing spots or setups fast.")
        U.reset = Button(U.card, "RESET", function() if WA.Sim.Reset then WA.Sim.Reset() end end, 70, 26, false, "Reset simulation", "Zero the simulator: gold, summons, locks, chart and event log.")
        U.cmp = Button(U.card, "CMP", function() if WA.Sim.PrintCompare then WA.Sim.PrintCompare() end end, 52, 26, false, "Compare crew presets", "Print a comparison of 1L+2C, 2L+2C, 3L+2C, 1L+1C, 1L+0C with sniping ON and OFF at this spot: summons/h, gold/h, capacity and capture share.")

        U.chart = MakeChart(U.card, 140, 400, { fmt = "coin", name = "Sim gold/h", color = TC.green })

        U.ev[1] = NewLabel(U.card, "", 0.85, 0.82, 0.96, FONT_SMALL)
        U.ev[2] = NewLabel(U.card, "", 0.72, 0.68, 0.86, FONT_SMALL)
        U.ev[3] = NewLabel(U.card, "", 0.56, 0.53, 0.68, FONT_SMALL)
        Tip(U.ev[1], "Simulation log", "Most recent simulated events: summons completed, snipe wins, declined invites, auto-click / auto-summon changes.")
    end
    WA.SimUi.Build(p)

    function WA.SimUi.Layout(leftW, inner, h)
        local U = WA.SimUi
        if not U.card then return end
        local cardX = leftW + 10
        local cardW = math.max(260, inner - leftW - 10)
        local cardH = math.max(340, h - 4)
        U.card:ClearAllPoints()
        U.card:SetPoint("TOPLEFT", U.page, "TOPLEFT", 14 + cardX, -4)
        U.card:SetSize(cardW, cardH)
        local iw = math.max(140, cardW - 24)
        U.title:ClearAllPoints(); U.title:SetPoint("TOPLEFT", U.card, "TOPLEFT", 12, -8); U.title:SetWidth(iw)

        local rowY = -28
        U.prev:ClearAllPoints(); U.prev:SetPoint("TOPLEFT", U.card, "TOPLEFT", 12, rowY); U.prev:SetSize(28, 24)
        U.best:ClearAllPoints(); U.best:SetPoint("TOPRIGHT", U.card, "TOPRIGHT", -12, rowY); U.best:SetSize(52, 24)
        U.next:ClearAllPoints(); U.next:SetPoint("TOPRIGHT", U.card, "TOPRIGHT", -68, rowY); U.next:SetSize(28, 24)
        local spotX = 12 + 28 + 6
        local spotW = math.max(70, cardW - spotX - (12 + 52 + 6 + 28 + 6))
        U.spot:ClearAllPoints(); U.spot:SetPoint("TOPLEFT", U.card, "TOPLEFT", spotX, rowY); U.spot:SetSize(spotW, 24)

        U.info:ClearAllPoints(); U.info:SetPoint("TOPLEFT", U.card, "TOPLEFT", 12, -56); U.info:SetWidth(iw)

            local ty = -78
        local tx = 12
        local toggles = { U.autoSummon, U.autoClick, U.snipe, U.locks }
        local widths = { 98, 84, 78, 104 }
        for i = 1, #toggles do
            toggles[i]:ClearAllPoints()
            toggles[i]:SetPoint("TOPLEFT", U.card, "TOPLEFT", tx, ty)
            toggles[i]:SetSize(widths[i], 24)
            tx = tx + widths[i] + 6
        end

        U.aggro:ClearAllPoints(); U.aggro:SetPoint("TOPLEFT", U.card, "TOPLEFT", 12, -108); U.aggro:SetSize(iw, 20)
        U.aggroSlider:SetHeight(16); U.aggroDraw(tonumber(WA.db.sim.snipeAggro) or 100)

        local ly = -136
        local gap = 6
        local bw = floor((iw - gap * 2) / 3)
        for i = 1, 3 do
            local box = U.lockBox[i]
            box:ClearAllPoints()
            box:SetPoint("TOPLEFT", U.card, "TOPLEFT", 12 + (i - 1) * (bw + gap), ly)
            box:SetSize(bw, 38)
            box.lbl:SetWidth(bw - 14)
            box.bar:ClearAllPoints()
            box.bar:SetPoint("BOTTOMLEFT", box, "BOTTOMLEFT", 7, 7)
            box.bar:SetSize(bw - 14, 6)
        end

        local sy = -180
        U.stats:ClearAllPoints(); U.stats:SetPoint("TOPLEFT", U.card, "TOPLEFT", 12, sy); U.stats:SetWidth(iw)

        local ctrlY = sy - 28
        U.run:ClearAllPoints(); U.run:SetPoint("TOPLEFT", U.card, "TOPLEFT", 12, ctrlY); U.run:SetSize(118, 26)
        U.ff:ClearAllPoints(); U.ff:SetPoint("TOPLEFT", U.card, "TOPLEFT", 136, ctrlY); U.ff:SetSize(84, 26)
        U.reset:ClearAllPoints(); U.reset:SetPoint("TOPLEFT", U.card, "TOPLEFT", 226, ctrlY); U.reset:SetSize(70, 26)
        U.cmp:ClearAllPoints(); U.cmp:SetPoint("TOPLEFT", U.card, "TOPLEFT", 302, ctrlY); U.cmp:SetSize(52, 26)

        local chartTop = ctrlY - 30
        local evSpace = 68
        local chartH = math.max(60, (cardH - evSpace) + chartTop)
        U.chart:ClearAllPoints()
        U.chart:SetPoint("TOPLEFT", U.card, "TOPLEFT", 12, chartTop)
        U.chart:Resize(iw, chartH)

        U.ev[1]:ClearAllPoints(); U.ev[1]:SetPoint("BOTTOMLEFT", U.card, "BOTTOMLEFT", 12, 40); U.ev[1]:SetWidth(iw)
        U.ev[2]:ClearAllPoints(); U.ev[2]:SetPoint("BOTTOMLEFT", U.card, "BOTTOMLEFT", 12, 24); U.ev[2]:SetWidth(iw)
        U.ev[3]:ClearAllPoints(); U.ev[3]:SetPoint("BOTTOMLEFT", U.card, "BOTTOMLEFT", 12, 8); U.ev[3]:SetWidth(iw)
    end

    function WA.SimUi.Refresh()
        local U = WA.SimUi
        local S = WA.Sim
        local cfg = WA.db.sim
        if not (U and U.card and WA.Sim.Data and WA.Sim.Project) then return end
        if WA.Sim.RefreshPlace then WA.Sim.RefreshPlace() end
        local place = WA.Sim.place or cfg.place or "-"
        local data = WA.Sim.Data(place)
        local proj = WA.Sim.Project(cfg, data)

        local shown = tostring(place)
        if #shown > 22 then shown = shown:sub(1, 21) .. "." end
        U.spot:SetText("SPOT: " .. shown)
        local aggro = math.max(0, math.min(100, floor(tonumber(cfg.snipeAggro) or 100)))
        U.info.fs:SetFormattedText("Demand %.1f/h%s  |  Fare %s  |  Rivals %d  |  EST %s/h",
            data.demand or 0, cfg.snipe and (" (SNIPER " .. aggro .. "%)") or "", WA.Sim.FmtCoin(data.fare or 0), data.rivals or 0,
            WA.Sim.FmtCoin(proj.goldH or 0))
        if U.aggroSlider then
            if math.abs((tonumber(U.aggroSlider:GetValue()) or -1) - aggro) > 0.5 then
                U.aggroSlider:SetValue(aggro)
            end
            U.aggroDraw(aggro)
        end

        U.autoSummon:SetText("SUMMON:" .. (cfg.autoSummon and "ON" or "OFF"))
        U.autoSummon:SetActive(cfg.autoSummon and true or false)
        U.autoClick:SetText("CLICK:" .. (cfg.autoClick and "ON" or "OFF"))
        U.autoClick:SetActive(cfg.autoClick and true or false)
        U.snipe:SetText("SNIPE:" .. (cfg.snipe and "ON" or "OFF"))
        U.snipe:SetActive(cfg.snipe and true or false)
        local locks = math.max(1, math.min(3, floor(tonumber(cfg.locks) or 1)))
        local clickers = math.max(0, math.min(3, floor(tonumber(cfg.clickers) or 2)))
        U.locks:SetText("CREW " .. locks .. "L+" .. clickers .. "C")

        for i = 1, 3 do
            local box = U.lockBox[i]
            local L = S.locks[i] or { stage = 0, t = 0, dur = 0 }
            local bw = tonumber(box.bar:GetWidth()) or 80
            if i > locks then
                box.lbl:SetText("LOCK " .. i .. "  OFF")
                box.lbl:SetTextColor(C(TC.off))
                box.fill:SetWidth(0)
            elseif L.stage == 1 then
                local pct = L.dur > 0 and math.min(100, floor(100 * (L.t / L.dur))) or 0
                box.lbl:SetText(string.format("LOCK %d  INVITE %d%%", i, pct))
                box.lbl:SetTextColor(C(TC.accent))
                box.fill:SetColorTexture(TC.accent[1], TC.accent[2], TC.accent[3], 0.95)
                box.fill:SetWidth(math.max(1, floor(bw * pct / 100)))
            elseif L.stage == 2 then
                local pct = L.dur > 0 and math.min(100, floor(100 * (L.t / L.dur))) or 0
                box.lbl:SetText(string.format("LOCK %d  SUMMON %d%%", i, pct))
                box.lbl:SetTextColor(C(TC.gold))
                box.fill:SetColorTexture(TC.gold[1], TC.gold[2], TC.gold[3], 0.95)
                box.fill:SetWidth(math.max(1, floor(bw * pct / 100)))
            else
                box.lbl:SetText("LOCK " .. i .. "  IDLE")
                box.lbl:SetTextColor(C(TC.white))
                box.fill:SetColorTexture(TC.muted[1], TC.muted[2], TC.muted[3], 0.55)
                box.fill:SetWidth(0)
            end
        end

        local rate = S.elapsed > 0 and (S.gold / (S.elapsed / 3600)) or 0
        U.stats.fs:SetFormattedText("REAL TIME %s | Gold %s | Summons %d | Avg %s/h | Lost %d | Sniped %d | Q %d | Rivals %d",
            WA.Sim.FmtTime(S.elapsed), WA.Sim.FmtCoin(S.gold), S.summons or 0, WA.Sim.FmtCoin(rate),
            S.lost or 0, S.snipes or 0, S.queue or 0, data.rivals or 0)

        U.run:SetText(cfg.running and "PAUSE" or "START SIM")
        U.run:SetActive(cfg.running and true or false)
        U.ff:SetActive(false)
        U.reset:SetActive(false)

        for i = 1, 3 do
            local line = (S.events and S.events[i]) or ""
            U.ev[i].fs:SetText(line)
        end
        if S.chartDirty or U._lastPlace ~= place then
            U.chart:SetData(S.history or {}, "Sim gold/h", "coin")
            S.chartDirty = false
            U._lastPlace = place
        end
    end

    p.layout = function(w, h)
        local inner = math.max(200, floor(w - 28))
        local leftW = math.max(290, math.min(430, floor(inner * 0.44)))
        st:Resize(leftW)
        WA.SimUi.Layout(leftW, inner, h)
    end
end

----------------------------------------------------------------- Spot
local spotStat
do
    local p = NewPage("Spot")
    local st = Stack(p, -6)

    local r = st.Add(26)
    CheckBox(r, "Force my spot to #1 in every list Wuber returns",
        function() return WA.db.spot.forceFirst end, function(v) WA.db.spot.forceFirst = v end)
    r = st.Add(26)
    CheckBox(r, "Auto-fire select / use / teleport calls",
        function() return WA.db.spot.autoSelect end, function(v) WA.db.spot.autoSelect = v end)

    r = st.Add(44)
    Slider(r, "Keep-alive bump interval (re-fire add/update/sync)", 0.25, 15, 0.25,
        function() return WA.db.spot.bump end,
        function(v) WA.db.spot.bump = v end,
        function(v) return string.format("%.2f s", v) end)

    r = st.Add(44)
    Slider(r, "Forced priority value", 1, 999999, 1,
        function() return WA.db.spot.priorityValue end,
        function(v) WA.db.spot.priorityValue = floor(v) end,
        function(v) return tostring(floor(v)) end)

    r = st.Add(46)
    TextBox(r, "Owner field names (comma separated)",
        function() return table.concat(WA.db.spot.ownerKeys, ",") end,
        function(v) WA.db.spot.ownerKeys = SplitList(v) end)
    r = st.Add(46)
    TextBox(r, "Priority field names (comma separated)",
        function() return table.concat(WA.db.spot.prioKeys, ",") end,
        function(v) WA.db.spot.prioKeys = SplitList(v) end)

    r = st.Add(46)
    TextBox(r, "Keep-alive / refresh label pattern",
        function() return WA.db.spot.refreshLabels end,
        function(v) WA.db.spot.refreshLabels = v end)
    r = st.Add(46)
    TextBox(r, "Select / use label pattern",
        function() return WA.db.spot.selectLabels end,
        function(v) WA.db.spot.selectLabels = v end)

    r = st.Add(30)
    local b1 = Button(r, "Bump spot now", function() WA.Print("bumped", Spot.BumpNow(), "calls") end, 130)
    b1:SetPoint("LEFT")
    local b2 = Button(r, "GO NOW (bump+select+#1)", function() Spot.Now() end, 200, 26, true, "GO NOW", "Bump every keep-alive label, fire select/use calls and re-sort every Wuber list so your spot is #1.")
    b2:SetPoint("LEFT", b1, "RIGHT", 6, 0)

    r = st.Add(20)
    spotStat = NewLabel(r, "", 0.7, 0.85, 1)
    UI.RefreshSpot = function()
        spotStat.fs:SetFormattedText("bumps: %d | lists re-ordered: %d", Spot.bumps, Spot.forced)
    end
    p.layout = function(w, h) st:Resize(math.max(200, w - 28)) end
end

---------------------------------------------------------------- Wuber
local rows
do
    local p = NewPage("Wuber")
    local st = Stack(p, -6)

    local r = st.Add(30)
    local bRec
    bRec = Button(r, "Start recording", function()
        H.recording = not H.recording
        bRec:SetText(H.recording and "Stop recording" or "Start recording")
    end, 150); bRec:SetPoint("LEFT")
    local bP1 = Button(r, "Play x1", function() H.Playback(1, WA.db.play.delay) end, 80)
    bP1:SetPoint("LEFT", bRec, "RIGHT", 6, 0)
    local bPx = Button(r, "Play xN", function()
        H.Playback(WA.db.play.count, WA.db.play.delay, WA.db.play.loop)
    end, 80); bPx:SetPoint("LEFT", bP1, "RIGHT", 6, 0)
    local bLoop
    bLoop = Button(r, "Loop: OFF", function()
        WA.db.play.loop = not WA.db.play.loop
        bLoop:SetText("Loop: " .. (WA.db.play.loop and "ON" or "OFF"))
    end, 95); bLoop:SetPoint("LEFT", bPx, "RIGHT", 6, 0)

    r = st.Add(44)
    Slider(r, "Playback delay", 0.01, 1.00, 0.01,
        function() return WA.db.play.delay end,
        function(v) WA.db.play.delay = v end,
        function(v) return string.format("%.2f s", v) end)
    r = st.Add(44)
    Slider(r, "Playback count (xN)", 1, 100, 1,
        function() return WA.db.play.count end,
        function(v) WA.db.play.count = floor(v) end,
        function(v) return tostring(floor(v)) end)

    r = st.Add(190)
    local listRow = r
    local sf = CreateFrame("ScrollFrame", nil, r, "ScrollFrameTemplate")
    sf:SetPoint("TOPLEFT"); sf:SetPoint("BOTTOMRIGHT", r, "BOTTOMRIGHT", -18, 0)
    local child = CreateFrame("Frame", nil, sf)
    child:SetSize(600, 8 * 22)
    sf:SetScrollChild(child)
    local wTrack, wUpdate = SkinScrollSF(sf, r, 4)
    wTrack:ClearAllPoints()
    wTrack:SetPoint("TOPLEFT", sf, "TOPRIGHT", 8, 0)
    wTrack:SetPoint("BOTTOMLEFT", sf, "BOTTOMRIGHT", 8, 0)
    child:SetScript("OnSizeChanged", function() wUpdate() end)

    rows = {}
    for i = 1, 8 do
        local row = CreateFrame("Frame", nil, child)
        row:SetSize(600, 22)
        row:SetPoint("TOPLEFT", 0, -(i - 1) * 22)
        local fs = FS(row, "OVERLAY", FONT_SMALL)
        fs:SetPoint("LEFT", row, "LEFT", 2, 0)
        fs:SetPoint("RIGHT", row, "RIGHT", -62, 0)
        fs:SetJustifyH("LEFT")
        row.fs = fs
        local b = Button(row, "replay",
            function() H.Replay(row.label, WA.db.play.count, WA.db.play.delay) end, 56, 20)
        b:SetPoint("RIGHT", row, "RIGHT", 0, 0)
        row.btn = b
        row:Hide()
        rows[#rows + 1] = row
    end

    UI.RefreshWuber = function()
        local list = H.Top(#rows)
        for i, row in ipairs(rows) do
            local e = list[i]
            if e then
                row.label = e.label
                row.fs:SetFormattedText("%-72s |cffF9C53E%d|r", e.label, e.count)
                row:Show()
            else
                row:Hide()
            end
        end
    end
    p.layout = function(w, h)
        local inner = math.max(200, w - 28)
        st:Resize(inner)
        local top = -st.off + 30 + 4 + 46 + 4 + 48 + 4
        local listH = math.max(100, h - top - 6)
        listRow:SetHeight(listH)
        local rw = math.max(180, inner - 26)
        child:SetWidth(rw)
        for _, row in ipairs(rows) do row:SetWidth(rw) end
    end
end

----------------------------------------------------------------- Help (two-column tablet layout)
do
    local p = NewPage("Help")
    local left = Stack(p, -6, 14)
    local right = Stack(p, -6, 14)
    local lines = {
        { "SLASH COMMANDS", true },
        { "/wt            - open window" },
        { "/wt on | off   - master switch" },
        { "/wt scan       - re-scan Wuber (hooks stay off)" },
        { "/wt probe      - namespaces + top hooked functions" },
        { "/wt detect     - show where Wuber stores YOUR spot" },
        { "/wt go         - GO NOW (bump + select + force #1 + invite)" },
        { "/wt now        - force #1 spot immediately" },
        { "/wt invite     - pull names from all sources into the queue" },
        { "/wt record     - start/stop recording Wuber calls" },
        { "/wt play [n]   - playback recording n times" },
        { "/wt reset      - reset this character profile" },
        { "/wt live       - drivers online + places + orders/hour graph" },
        { "/wt places     - print top places (orders, competition, demand)" },
        { "/wt drivers    - print drivers online grouped by location" },
        { "/wt crew       - driver gold/summons/sold/uptime table + gold chart" },
        { "/wt riders     - per-driver summons/hour + Sold (verified summons) + best locations" },
        { "/wt trades [n] - verified-sales leaderboard + recent verified sales" },
        { "/wt verified   - open Verified tab: every verified summon row (time, driver, customer, place, gold)" },
        { "/wt sim [spot] - open Invite + Summon Simulator at a spot (what-if gold/hour sandbox)" },
        { "/wt simrun     - start/pause the simulator (auto-summon / auto-click / sniping)" },
        { "/wt sim1h      - fast-forward 1 simulated hour at the chosen spot" },
        { "/wt simaggro N - simulator sniper aggression 0-100 (default 100)" },
        { "/wt simcmp     - compare crew presets (summons/h + gold/h) at current spot" },
        { "/wt snipe - weak #1 spots + paper-tiger crews (crew of 3 but clickers offline / raid full)" },
        { "/wt sniper [on|off|undercut N|blacklist names] - aggressive sniper + offer tuning" },
        { "/wt advice [on|off] - rank best sniper spots + toggle hot-spot alerts" },
        { "/wt customers  - live summon customers (status) + paid history" },
        { "/wt spots      - best place + best gold/hour recommendations" },
        { " " },
        { "MACROS / KEYBINDS (slash commands only - do NOT use /run)", true },
        { "/wt now        - force #1 spot right now" },
        { "/wt invite     - rescan all sources and invite" },
        { "/wt scan       - re-scan Wuber" },
        { "/wt works inside macros and keybinds too." },
        { " " },
        { "HOW IT WORKS (function hooks are OFF by default - keep them off)", true },
        { "1. When hooks are enabled, matching Wuber functions are wrapped." },
        { "2. Any list Wuber returns is re-sorted so YOUR entry is index 1 and its" },
        { "   priority/weight/score is forced to the max value." },
        { "3. A keep-alive timer re-fires Wuber add/update/sync calls, so your spot" },
        { "   always looks newest -> always the first recommended one." },
        { "4. The invite engine bulk-invites at the configured rate and auto-accepts" },
        { "   incoming invites with no popup." },
        { "5. Record + playback replays Wuber calls faster than any human click." },
        { " " },
        { "TABLET UI", true },
        { "Drag the lower-right corner to resize. The layout, tables and charts follow." },
        { "Hover any column name or short label for its meaning." },
        { "Window size is saved per profile." },
    }
    local split = ceil(#lines / 2)
    for i, L in ipairs(lines) do
        local st = (i <= split) and left or right
        local r = st.Add(L[2] and 24 or 20)
        local lbl
        if L[2] then
            lbl = NewLabel(r, L[1] or "", TC.gold[1], TC.gold[2], TC.gold[3], FONT_HEADING)
        else
            lbl = NewLabel(r, L[1] or "", TC.white[1], TC.white[2], TC.white[3], FONT_SMALL)
        end
        lbl:SetPoint("TOPLEFT", r, "TOPLEFT")
    end
    p.layout = function(w, h)
        local colW = math.max(180, floor((w - 40) / 2))
        left:Resize(colW); right:Resize(colW)
        right.rows[1]:ClearAllPoints()
        right.rows[1]:SetPoint("TOPLEFT", p, "TOPLEFT", 14 + colW + 12, right.off)
    end
end

--=======================================================================
--  LIVE OVERVIEW + LOCAL HISTORY  (level 1 friendly, read-only on Wuber)
--=======================================================================
local Live = {
    sort = "location", asc = true,
    psort = "orders", pasc = false,
    sel = nil,
    drivers = {}, places = {},
    lastRefresh = 0,
}
WA.Live = Live

local function WuberW()
    local W = _G.Wuber
    if type(W) ~= "table" then return nil end
    return W
end

-- SavedVariables: WuberTabletDB.history = { places = { [place] = { hours = { [epochHour] = {...} } } }, seen = {...} }
function Live.Hist()
    local acc = WA.accountDB
    if type(acc) ~= "table" then return nil end
    local h = acc.history
    if type(h) ~= "table" then
        h = { places = {}, seen = {} }
        acc.history = h
    end
    if type(h.places) ~= "table" then h.places = {} end
    if type(h.seen) ~= "table" then h.seen = {} end
    return h
end

-- SavedVariables: WuberTabletDB.track = drivers (gold/summons/uptime/place history) + money snapshots
function Live.Track()
    local acc = WA.accountDB
    if type(acc) ~= "table" then return nil end
    local t = acc.track
    if type(t) ~= "table" then t = {}; acc.track = t end
    if type(t.drivers) ~= "table" then t.drivers = {} end
    if type(t.money) ~= "table" then t.money = { hours = {}, days = {} } end
    if type(t.money.hours) ~= "table" then t.money.hours = {} end
    if type(t.money.days) ~= "table" then t.money.days = {} end
    if type(t.cust) ~= "table" then t.cust = {} end
    if type(t.cust.live) ~= "table" then t.cust.live = {} end
    if type(t.cust.history) ~= "table" then t.cust.history = {} end
    -- schema 2 (v1.5.3): old versions counted every free-seat drop (invites, crew joins,
    -- declines) as a completed summon. Reset completion counters once; keep uptime/places,
    -- clear rank baselines so Wuber's verified counter starts fresh without counting lifetime.
    if (tonumber(t.version) or 0) < 2 then
        t.version = 2
        t.placeHour = nil
        if type(t.drivers) == "table" then
            for _, rec in pairs(t.drivers) do
                if type(rec) == "table" then
                    rec.summonTotal, rec.goldTotal = nil, nil
                    rec.hours, rec.placeGold, rec.placeSecs = nil, nil, nil
                    rec.prev, rec.pending, rec.events, rec.rank = nil, nil, nil, nil
                    rec._seenAt = nil
                    if type(rec.days) == "table" then
                        for _, dd in pairs(rec.days) do
                            if type(dd) == "table" then dd.summons, dd.gold = 0, 0 end
                        end
                    end
                end
            end
        end
    end
    -- schema 3 (v1.5.7): Sold now comes from Wuber's verified-summon counter (driver beacon
    -- field 22, the tooltip's "N verified summons") instead of the old disappear/reappear
    -- guess (which fired on price updates, pauses and relogs). Drop the old guessed sales;
    -- keep verified levels so the next comparison starts from Wuber's real count.
    if (tonumber(t.version) or 0) < 3 then
        t.version = 3
        t.trades = nil
        if type(t.drivers) == "table" then
            for _, rec in pairs(t.drivers) do
                if type(rec) == "table" then
                    rec.tradeCount, rec.tradeGold, rec.trades = nil, nil, nil
                    rec.saleGap, rec.listed = nil, nil
                    rec.verifiedLast = tonumber(rec.rank) or nil
                    if type(rec.days) == "table" then
                        for _, dd in pairs(rec.days) do
                            if type(dd) == "table" then dd.trades, dd.tradeGold = nil, nil end
                        end
                    end
                    if type(rec.hours) == "table" then
                        for _, hb in pairs(rec.hours) do
                            if type(hb) == "table" then hb.trades, hb.tradeGold = nil, nil end
                        end
                    end
                end
            end
        end
    end
    return t
end

local function PriceOf(W, d)
    local price = tonumber(d and d.price) or 0
    if W and type(W.OrderPrice) == "function" then
        local ok, p = pcall(W.OrderPrice, d)
        if ok and tonumber(p) then price = tonumber(p) end
    end
    return price
end
Live.PriceOf = PriceOf

local function FmtDur(sec)
    sec = floor(tonumber(sec) or 0)
    if sec < 60 then return sec .. "s" end
    if sec < 3600 then return floor(sec / 60) .. "m" end
    local h = floor(sec / 3600)
    local m = floor((sec % 3600) / 60)
    return h .. "h" .. (m > 0 and (m .. "m") or "")
end
Live.FmtDur = FmtDur

local function HourBucket(hist, place, hour)
    local p = hist.places[place]
    if type(p) ~= "table" then p = { hours = {} }; hist.places[place] = p end
    if type(p.hours) ~= "table" then p.hours = {} end
    local b = p.hours[hour]
    if type(b) ~= "table" then b = {}; p.hours[hour] = b end
    return b
end

-- one sample of live Wuber data into the hourly history (cheap, safe to call often)
function Live.Sample()
    if Live.SampleMoney then Live.SampleMoney() end
    local W = WuberW()
    local hist = Live.Hist()
    if not W or not hist then return end
    local hour = floor(time() / 3600)

    -- 1. customer orders: new asks heard (Wuber counts them in rolling 10-min buckets)
    local BZ = W.BusyZones
    local hourMap
    if type(BZ) == "table" and type(BZ.HourByPlace) == "function" then
        local ok, res = pcall(BZ.HourByPlace)
        if ok and type(res) == "table" then hourMap = res end
    end
    if hourMap then
        for place, cur in pairs(hourMap) do
            if type(place) == "string" and place ~= "" then
                cur = floor(tonumber(cur) or 0)
                local prev = hist.seen[place]
                if prev == nil then
                    hist.seen[place] = cur
                elseif cur > prev then
                    local b = HourBucket(hist, place, hour)
                    b.orders = (b.orders or 0) + (cur - prev)
                    hist.seen[place] = cur
                elseif cur < prev then
                    hist.seen[place] = cur
                end
            end
        end
        for place in pairs(hist.seen) do
            if hourMap[place] == nil then hist.seen[place] = nil end
        end
    end

    -- 2. competition + demand peaks per place (Wuber's own place summary)
    local DL = W.DriverList
    local summary
    if type(DL) == "table" and type(DL.PlaceSummary) == "function" then
        local ok, res = pcall(DL.PlaceSummary)
        if ok and type(res) == "table" then summary = res end
    end
    if summary then
        for _, e in ipairs(summary) do
            if type(e) == "table" and type(e.place) == "string" and e.place ~= "" then
                local b = HourBucket(hist, e.place, hour)
                local function up(k, v)
                    v = floor(tonumber(v) or 0)
                    if v > (b[k] or 0) then b[k] = v end
                end
                up("drivers", e.drivers)
                up("open", e.open)
                up("waiting", e.waiting)
                up("bounty", e.bountyRiders)
                up("asked", e.askedHour)
                local lo = tonumber(e.lo)
                if lo and lo > 0 and (not b.price or lo < b.price) then b.price = lo end
            end
        end
    end

    -- 3. prune: keep last 48 hours
    for place, p in pairs(hist.places) do
        if type(p) == "table" and type(p.hours) == "table" then
            local n = 0
            for h in pairs(p.hours) do
                if type(h) ~= "number" or h < hour - 48 then
                    p.hours[h] = nil
                else
                    n = n + 1
                end
            end
            if n == 0 then hist.places[place] = nil end
        end
    end
    if Live.SampleHod then Live.SampleHod() end
    if Live.SampleDrivers then Live.SampleDrivers() end
    if Live.SampleCustomers then Live.SampleCustomers() end
end

function Live.OrdersLast(place, hours, hourNow)
    local hist = Live.Hist()
    local p = hist and hist.places[place]
    if type(p) ~= "table" or type(p.hours) ~= "table" then return 0 end
    hours = hours or 24
    local sum = 0
    for h = hourNow - hours + 1, hourNow do
        local b = p.hours[h]
        if type(b) == "table" then sum = sum + (tonumber(b.orders) or 0) end
    end
    return sum
end

function Live.Series(place, count, hourNow)
    local hist = Live.Hist()
    local out = {}
    count = count or 24
    local p = hist and hist.places[place]
    local hours = type(p) == "table" and type(p.hours) == "table" and p.hours or nil
    for i = 1, count do
        local h = hourNow - count + i
        local b = hours and hours[h]
        out[i] = {
            hour     = h,
            orders   = type(b) == "table" and (tonumber(b.orders) or 0) or 0,
            drivers  = type(b) == "table" and (tonumber(b.drivers) or 0) or 0,
            waiting  = type(b) == "table" and (tonumber(b.waiting) or 0) or 0,
            bounty   = type(b) == "table" and (tonumber(b.bounty) or 0) or 0,
            price    = type(b) == "table" and tonumber(b.price) or nil,
        }
    end
    return out
end

local STATE_RANK = { open = 1, busy = 2, paused = 3 }

local DRIVER_VALUE = {
    name     = function(d) return strlower(d.name) end,
    location = function(d) return strlower(d.dest) end,
    state    = function(d) return STATE_RANK[d.state] or 4 end,
    price    = function(d) return d.price end,
    queue    = function(d) return d.queue end,
    seats    = function(d) return d.seats or 0 end,
    seen     = function(d) return d.ago or 1e12 end,
    uptime   = function(d) return d.totalSecs or 0 end,
    summons  = function(d) return d.totalSummons or 0 end,
    gold     = function(d) return d.totalGold or 0 end,
}
local PLACE_VALUE = {
    place     = function(p) return strlower(p.place) end,
    open      = function(p) return p.open end,
    busy      = function(p) return p.busy end,
    waiting   = function(p) return p.waiting end,
    askedHour = function(p) return p.askedHour end,
    bounty    = function(p) return p.bountyRiders end,
    lo        = function(p) return p.lo or math.huge end,
    mid       = function(p) return p.mid or math.huge end,
    orders    = function(p) return p.orders end,
    status    = function(p) return p.status or "" end,
}

-- pull drivers + places from Wuber and sort with the current sort choice
function Live.Build()
    local W = WuberW()
    local hourNow = floor(time() / 3600)
    local drivers, places = {}, {}

    if W then
        local DL = W.DriverList
        local list
        if type(DL) == "table" and type(DL.Sorted) == "function" then
            local ok, res = pcall(DL.Sorted, "ready")
            if ok and type(res) == "table" then list = res end
        end
        if not list then
            list = {}
            for _, d in pairs(type(W.drivers) == "table" and W.drivers or {}) do list[#list + 1] = d end
        end
        local tr = Live.Track()
        local dayKey = date("%Y%m%d", time())
        local hourKey = floor(time() / 3600)
        local now = GetTime()
        for _, d in ipairs(list) do
            if type(d) == "table" and type(d.name) == "string" then
                local price = PriceOf(W, d)
                local rec = tr and d.key and tr.drivers[d.key]
                local dd = rec and rec.days and rec.days[dayKey]
                local hb = rec and rec.hours and rec.hours[hourKey]
                drivers[#drivers + 1] = {
                    key       = d.key,
                    name      = d.name,
                    dest      = type(d.dest) == "string" and d.dest or "?",
                    state     = type(d.state) == "string" and d.state or "?",
                    price     = price,
                    queue     = (tonumber(d.ahead) or 0) + (tonumber(d.queue) or 0),
                    seats     = tonumber(d.seats),
                    team      = tonumber(d.team),
                    ahead     = tonumber(d.ahead) or 0,
                    queueN    = tonumber(d.queue) or 0,
                    told      = d.told == true or nil,
                    creator   = d.creator == true or nil,
                    rankNow   = tonumber(d.rank),
                    ago       = tonumber(d.heard) and Max(0, now - d.heard) or nil,
                    wuberHour = d.wuberHour and true or nil,
                    todaySecs = dd and (tonumber(dd.secs) or 0) or 0,
                    todaySummons = dd and (tonumber(dd.summons) or 0) or 0,
                    todayGold = dd and (tonumber(dd.gold) or 0) or 0,
                    totalSecs = rec and (tonumber(rec.secs) or 0) or 0,
                    totalSummons = rec and (tonumber(rec.summonTotal) or 0) or 0,
                    totalGold = rec and (tonumber(rec.goldTotal) or 0) or 0,
                    hourSummons = hb and (tonumber(hb.summons) or 0) or 0,
                    hourGold = hb and (tonumber(hb.gold) or 0) or 0,
                }
            end
        end

        local summary
        if type(DL) == "table" and type(DL.PlaceSummary) == "function" then
            local ok, res = pcall(DL.PlaceSummary)
            if ok and type(res) == "table" then summary = res end
        end
        local seenPlace = {}
        if type(summary) == "table" then
            for _, e in ipairs(summary) do
                if type(e) == "table" and type(e.place) == "string" and e.place ~= "" then
                    local row = {
                        place        = e.place,
                        open         = floor(tonumber(e.open) or 0),
                        busy         = floor(tonumber(e.busy) or 0),
                        drivers      = floor(tonumber(e.drivers) or 0),
                        waiting      = floor(tonumber(e.waiting) or 0),
                        askedHour    = floor(tonumber(e.askedHour) or 0),
                        bountyRiders = floor(tonumber(e.bountyRiders) or 0),
                        lo           = tonumber(e.lo),
                        mid          = tonumber(e.mid),
                        hi           = tonumber(e.hi),
                        status       = type(e.status) == "string" and e.status or "",
                        pressure     = tonumber(e.pressure) or 0,
                        orders       = Live.OrdersLast(e.place, 24, hourNow),
                    }
                    places[#places + 1] = row
                    seenPlace[e.place] = true
                end
            end
        end
        -- places with history in the last 24h but nothing live right now
        local hist = Live.Hist()
        if hist and type(hist.places) == "table" then
            for place in pairs(hist.places) do
                if type(place) == "string" and not seenPlace[place] then
                    local orders = Live.OrdersLast(place, 24, hourNow)
                    if orders > 0 then
                        places[#places + 1] = {
                            place = place, open = 0, busy = 0, drivers = 0, waiting = 0,
                            askedHour = 0, bountyRiders = 0, status = "nodriver",
                            pressure = 0, orders = orders,
                        }
                    end
                end
            end
        end
    end

    local dval = DRIVER_VALUE[Live.sort] or DRIVER_VALUE.location
    local dasc = Live.asc
    table.sort(drivers, function(a, b)
        local va, vb = dval(a), dval(b)
        if va == vb then
            if a.dest ~= b.dest then return a.dest < b.dest end
            return a.name < b.name
        end
        if dasc then return va < vb end
        return va > vb
    end)

    local pval = PLACE_VALUE[Live.psort] or PLACE_VALUE.orders
    local pasc = Live.pasc
    table.sort(places, function(a, b)
        local va, vb = pval(a), pval(b)
        if va == vb then return a.place < b.place end
        if pasc then return va < vb end
        return va > vb
    end)

    Live.drivers, Live.places = drivers, places
end

---------------------------------------------------------------- live UI
local function fmtCoin(c)
    c = tonumber(c)
    if not c or c <= 0 then return "-" end
    local g = floor(c / 10000)
    local s = floor((c % 10000) / 100)
    if g > 0 then return string.format("%dg %02ds", g, s) end
    if s > 0 then return string.format("%ds", s) end
    return string.format("%dc", c % 100)
end

local function fmtAgo(sec)
    if not sec then return "-" end
    if sec < 60 then return floor(sec) .. "s" end
    if sec < 3600 then return floor(sec / 60) .. "m" end
    return string.format("%.1fh", sec / 3600)
end

local function stateText(s)
    if s == "open" then return "|cffA974F5open|r" end
    if s == "busy" then return "|cffF9C53Ebusy|r" end
    if s == "paused" then return "|cff8B83ACpaused|r" end
    return tostring(s)
end

local function statusText(s)
    if s == "nodriver" then return "|cffFF5C7Ano driver|r" end
    if s == "busy" then return "|cffF9C53Ebusy|r" end
    if s == "crowded" then return "|cffABA5C9crowded|r" end
    if s == "open" then return "|cffA974F5calm|r" end
    return tostring(s or "")
end

local GRID_ROW_H = 17
local HOUR_SLOTS = 24

local DRIVER_COLS = {
    { key = "name",     label = "Driver",   w = 118, tip = "Driver name as shown in Wuber's driver list." },
    { key = "location", label = "Location", w = 132, tip = "Where the driver is currently offering rides (destination)." },
    { key = "state",    label = "St",       w = 44,  tip = "Driver state: open (violet) = taking customers, busy (gold) = on a summon, paused (grey)." },
    { key = "price",    label = "Price",    w = 64,  tip = "Current fare the driver charges. The H tag means a Wuber hourly price." },
    { key = "queue",    label = "Q",        w = 34,  tip = "Queue: customers ahead of you / waiting for this driver." },
    { key = "uptime",   label = "Up",       w = 52,  tip = "Uptime: how long this driver has been tracked online." },
    { key = "summons",  label = "Sum",      w = 44,  tip = "Summons: total summon rides recorded for this driver." },
    { key = "gold",     label = "Gold",     w = 86,  tip = "Gold: total recorded earnings of this driver from summons." },
    { key = "seen",     label = "Seen",     w = 46,  tip = "Seen: how long ago this driver was last heard in Wuber's beacon." },
}
local PLACE_COLS = {
    { key = "place",     label = "Place",    w = 172, tip = "Location / destination offered by Wuber drivers." },
    { key = "open",      label = "Open",     w = 44,  tip = "Open: drivers currently free and taking customers at this place." },
    { key = "busy",      label = "Busy",     w = 44,  tip = "Busy: drivers at this place who are currently on a summon." },
    { key = "waiting",   label = "Wait",     w = 44,  tip = "Wait: customers currently waiting for a summon at this place." },
    { key = "askedHour", label = "Ask/h",    w = 52,  tip = "Ask/h: summon requests (orders) heard at this place in the last hour." },
    { key = "bounty",    label = "Bounty",   w = 54,  tip = "Bounty: riders with a bounty / bonus offer at this place right now." },
    { key = "lo",        label = "Low",      w = 62,  tip = "Low: lowest fare currently offered at this place." },
    { key = "orders",    label = "Ord/24h",  w = 62,  tip = "Ord/24h: orders heard at this place in the last 24 hours (tracked by Wuber Tablet)." },
    { key = "status",    label = "Status",   w = 64,  tip = "Demand status: calm (violet) = easy, busy (gold), crowded (grey), no driver (red)." },
}

local function GridScroll(grid, delta)
    local sf = grid.sf
    local maxScroll = ScrollMax(sf)
    local cur = tonumber(sf:GetVerticalScroll()) or 0
    local v = cur - delta * GRID_ROW_H * 2
    if v < 0 then v = 0 elseif v > maxScroll then v = maxScroll end
    sf:SetVerticalScroll(v)
end

local function GridApplyColumns(grid, row)
    for j, c in ipairs(grid.cols) do
        local fs = row.fs[j]
        if fs then
            fs:ClearAllPoints()
            fs:SetPoint("LEFT", row, "LEFT", (grid.colX[j] or 0) + 2, 0)
            fs:SetWidth(math.max(12, (grid.colW[j] or c.w) - 4))
        end
    end
end

local function GridRow(grid, i)
    local row = grid.rows[i]
    if row then return row end
    row = CreateFrame("Frame", nil, grid.child)
    row:SetSize(grid.width or 620, GRID_ROW_H)
    row.fs = {}
    for j, c in ipairs(grid.cols) do
        local fs = FS(row, "OVERLAY", FONT_SMALL)
        fs:SetJustifyH("LEFT")
        fs:SetTextColor(C(TC.white))
        fs:SetHeight(GRID_ROW_H)
        if fs.SetJustifyV then fs:SetJustifyV("MIDDLE") end
        row.fs[j] = fs
    end
    GridApplyColumns(grid, row)
    row:EnableMouse(true)
    row:EnableMouseWheel(true)
    row:SetScript("OnMouseWheel", function(_, delta) GridScroll(grid, delta) end)
    row:SetScript("OnMouseDown", function()
        if grid.onRow and row.value ~= nil then grid.onRow(row.value) end
    end)
    grid.rows[i] = row
    return row
end

local function MakeGrid(parent, cols, visibleRows, onHeader, onRow)
    local g = { cols = cols, rows = {}, headers = {}, onRow = onRow, visibleRows = visibleRows or 5,
                x = 14, y = 0, width = 620, parent = parent }
    local head = CreateFrame("Frame", nil, parent)
    head:SetSize(620, 18)
    for i, c in ipairs(cols) do
        local b = CreateFrame("Button", nil, head)
        b:SetSize(c.w, 18)
        b:EnableMouse(true)
        local fs = FS(b, "OVERLAY", FONT_SMALL)
        fs:SetText(c.label)
        fs:SetJustifyH("LEFT")
        fs:SetTextColor(C(TC.muted))
        b.fs = fs
        b:SetScript("OnClick", function() if onHeader then onHeader(c.key) end end)
        Tip(b, c.label, c.tip or "Click to sort by this column.")
        g.headers[i] = b
    end
    g.head = head

    local sf = CreateFrame("ScrollFrame", nil, parent, "ScrollFrameTemplate")
    sf:EnableMouseWheel(true)
    sf:SetScript("OnMouseWheel", function(_, delta) GridScroll(g, delta) end)
    local child = CreateFrame("Frame", nil, sf)
    child:SetSize(620, 1)
    sf:SetScrollChild(child)
    local sbar, updateBar = SkinScrollSF(sf, parent, 4)
    g.sf, g.child, g.sbar, g.updateBar = sf, child, sbar, updateBar
    child:SetScript("OnSizeChanged", function() updateBar() end)
    g.colX, g.colW = {}, {}

    function g:Reflow(w)
        w = math.max(120, floor(w + 0.5))
        self.width = w
        head:SetWidth(w)
        local total = 0
        for _, c in ipairs(cols) do total = total + (c.w or 60) end
        local scale = total > 0 and (w / total) or 1
        local x = 0
        for i, c in ipairs(cols) do
            local cw = (c.w or 60) * scale
            if i == #cols then cw = math.max(24, w - x) end
            self.colX[i], self.colW[i] = x, cw
            local b = self.headers[i]
            b:ClearAllPoints()
            b:SetPoint("TOPLEFT", head, "TOPLEFT", x, 0)
            b:SetSize(cw, 18)
            b.fs:ClearAllPoints()
            b.fs:SetPoint("LEFT", b, "LEFT", i > 1 and 4 or 0, 0)
            b.fs:SetWidth(math.max(12, cw - 6))
            x = x + cw
        end
        for _, row in ipairs(self.rows) do
            row:SetWidth(w)
            GridApplyColumns(self, row)
        end
    end

    function g:Layout(x, y, w, rowsVisible)
        self.x, self.y, self.visibleRows = x, y, rowsVisible or self.visibleRows
        self:Reflow(w)
        head:ClearAllPoints()
        head:SetPoint("TOPLEFT", parent, "TOPLEFT", x, y)
        sf:ClearAllPoints()
        sf:SetPoint("TOPLEFT", parent, "TOPLEFT", x, y - 18 - 2)
        sf:SetSize(w, self.visibleRows * GRID_ROW_H + 4)
        child:SetWidth(w)
        if self.sbar then
            self.sbar:ClearAllPoints()
            self.sbar:SetPoint("TOPLEFT", parent, "TOPLEFT", x + w + 3, y - 20)
            self.sbar:SetSize(4, self.visibleRows * GRID_ROW_H + 4)
        end
        self.bottomY = y - 18 - 2 - (self.visibleRows * GRID_ROW_H + 4)
        if self.updateBar then self.updateBar() end
    end

    function g:RefreshWidths() self:Reflow(self.width) end
    return g
end

local function AddHeader(grid, onHeader)
    for i, b in ipairs(grid.headers) do
        b:SetScript("OnClick", function() onHeader(grid.cols[i].key) end)
    end
end


local livePage
local liveTopLabel
local liveDrvGrid, livePlcGrid
local liveChart
local liveGraphInfo, liveEmptyLabel

do
    local p = NewPage("Live")
    livePage = p

    liveTopLabel = NewLabel(p, "", TC.white[1], TC.white[2], TC.white[3], FONT_SMALL)
    liveTopLabel:SetPoint("TOPLEFT", p, "TOPLEFT", 14, -2)
    Tip(liveTopLabel, "Live overview", "Wuber connection, drivers online (open / busy), places seen and orders heard this hour. Read-only polling: function hooks are not needed.")

    local t1 = NewLabel(p, "DRIVERS ONLINE  |  click a column header to sort", TC.gold[1], TC.gold[2], TC.gold[3], FONT_SMALL)
    t1:SetPoint("TOPLEFT", p, "TOPLEFT", 14, -24)
    Tip(t1, "Drivers online", "Live Wuber drivers. Click a column name to sort; hover any short column name (St, Q, Up, Sum) for its meaning.")

    liveDrvGrid = MakeGrid(p, DRIVER_COLS, 6, nil, nil)
    AddHeader(liveDrvGrid, function(key)
        if Live.sort == key then Live.asc = not Live.asc else
            Live.sort, Live.asc = key, (key ~= "price" and key ~= "queue" and key ~= "seen" and key ~= "gold" and key ~= "summons" and key ~= "uptime")
        end
        Live.lastRefresh = 0
    end)

    local t2 = NewLabel(p, "PLACES  |  competition + customers  |  click a row for its 24h orders chart", TC.gold[1], TC.gold[2], TC.gold[3], FONT_SMALL)
    t2:SetPoint("TOPLEFT", p, "TOPLEFT", 14, -170)
    Tip(t2, "Places", "Locations seen in Wuber. Click a row to draw its 24h orders chart below; hover short headers (Ask/h, Ord/24h, Low) for definitions.")

    livePlcGrid = MakeGrid(p, PLACE_COLS, 5, nil, function(place)
        Live.sel = place
        Live.lastRefresh = 0
    end)
    AddHeader(livePlcGrid, function(key)
        if Live.psort == key then Live.pasc = not Live.pasc else
            Live.psort, Live.pasc = key, (key == "place" or key == "lo" or key == "mid")
        end
        Live.lastRefresh = 0
    end)

    liveGraphInfo = NewLabel(p, "", TC.white[1], TC.white[2], TC.white[3], FONT_SMALL)
    liveGraphInfo:SetPoint("TOPLEFT", p, "TOPLEFT", 14, -300)

    liveChart = MakeChart(p, 160, 620, { fmt = "int", name = "Orders", color = TC.accent })
    livePage.graph = liveChart

    liveEmptyLabel = NewLabel(p, "history builds while you are online (sampled every 5s) - open this tab later to see orders per hour", TC.off[1], TC.off[2], TC.off[3], FONT_SMALL)
    liveEmptyLabel:SetPoint("TOPLEFT", p, "TOPLEFT", 14, -330)

    p.layout = function(w, h)
        local inner = math.max(200, floor(w - 28))
        liveTopLabel:SetWidth(inner)
        t1:SetWidth(inner); t2:SetWidth(inner)
        liveDrvGrid:Layout(14, -42, inner, 6)
        livePlcGrid:Layout(14, -188, inner, 5)
        local infoY = livePlcGrid.bottomY - 8
        liveGraphInfo:ClearAllPoints()
        liveGraphInfo:SetPoint("TOPLEFT", p, "TOPLEFT", 14, infoY)
        liveGraphInfo:SetWidth(inner)
        local chartY = infoY - 22
        liveEmptyLabel:ClearAllPoints()
        liveEmptyLabel:SetPoint("TOPLEFT", p, "TOPLEFT", 28, chartY - 8)
        liveEmptyLabel:SetWidth(inner - 28)
        liveChart:ClearAllPoints()
        liveChart:SetPoint("TOPLEFT", p, "TOPLEFT", 14, chartY)
        liveChart:Resize(inner, math.max(100, h + chartY - 8))
    end
    -- hooks into Wuber (listeners exist even when Wuber loads after us; guard with pcall)
    Live.lastSample = 0
    local function HookWuber()
        local W = WuberW()
        if type(W) ~= "table" or Live.hookedW == W then return end
        Live.hookedW = W
        -- read-only polling only: no W.Listen, so Wuber's own event paths are never tainted
    end
    Live.HookWuber = HookWuber

    local function RefreshDrivers()
        local g = liveDrvGrid
        if not g then return end
        for i, c in ipairs(DRIVER_COLS) do
            local h = g.headers[i]
            local active = Live.sort == c.key
            h.fs:SetText(c.label .. (active and (Live.asc and " ^" or " v") or ""))
            h.fs:SetTextColor(active and TC.gold[1] or TC.muted[1], active and TC.gold[2] or TC.muted[2], active and TC.gold[3] or TC.muted[3])
        end
        local list = Live.drivers
        local used = 0
        for i = 1, #list do
            local e = list[i]
            local row = GridRow(g, i)
            if used ~= i - 1 then end
            row:SetPoint("TOPLEFT", g.child, "TOPLEFT", 0, -(i - 1) * GRID_ROW_H)
            row.fs[1]:SetText(e.name)
            row.fs[2]:SetText(e.dest)
            row.fs[3]:SetText(stateText(e.state))
            row.fs[4]:SetText((e.wuberHour and "|cffF9C53EH|r " or "") .. fmtCoin(e.price))
            row.fs[5]:SetText(e.queue > 0 and tostring(e.queue) or "-")
            row.fs[6]:SetText(FmtDur(e.totalSecs))
            row.fs[7]:SetText(tostring(e.totalSummons or 0))
            row.fs[8]:SetText((e.totalGold or 0) > 0 and fmtCoin(e.totalGold) or "-")
            row.fs[9]:SetText(fmtAgo(e.ago))
            row:Show()
            used = i
        end
        for i = used + 1, #g.rows do g.rows[i]:Hide() end
        g.child:SetHeight(Max(1, used * GRID_ROW_H))
    end

    local function RefreshPlaces()
        local g = livePlcGrid
        if not g then return end
        for i, c in ipairs(PLACE_COLS) do
            local h = g.headers[i]
            local active = Live.psort == c.key
            h.fs:SetText(c.label .. (active and (Live.pasc and " ^" or " v") or ""))
            h.fs:SetTextColor(active and TC.gold[1] or TC.muted[1], active and TC.gold[2] or TC.muted[2], active and TC.gold[3] or TC.muted[3])
        end
        local list = Live.places
        local used = 0
        for i = 1, #list do
            local e = list[i]
            local row = GridRow(g, i)
            row.value = e.place
            row:SetPoint("TOPLEFT", g.child, "TOPLEFT", 0, -(i - 1) * GRID_ROW_H)
            local sel = Live.sel == e.place
            row.fs[1]:SetText((sel and "|cffF9C53E> " or "") .. e.place)
            row.fs[2]:SetText(tostring(e.open))
            row.fs[3]:SetText(tostring(e.busy))
            row.fs[4]:SetText(tostring(e.waiting))
            row.fs[5]:SetText(tostring(e.askedHour))
            row.fs[6]:SetText(tostring(e.bountyRiders))
            row.fs[7]:SetText(fmtCoin(e.lo))
            row.fs[8]:SetText(tostring(e.orders))
            row.fs[9]:SetText(statusText(e.status))
            row:Show()
            used = i
        end
        for i = used + 1, #g.rows do g.rows[i]:Hide() end
        g.child:SetHeight(Max(1, used * GRID_ROW_H))
    end

    local function RefreshGraph(hourNow)
        local place = Live.sel
        if not place then
            -- default: place with most orders in last 24h
            local best
            for _, r in ipairs(Live.places) do
                if not best or r.orders > best.orders then best = r end
            end
            place = best and best.place
            Live.sel = place
        end
        local series = place and Live.Series(place, HOUR_SLOTS, hourNow) or {}
        local rows, total = {}, 0
        for i = 1, HOUR_SLOTS do
            local e = series[i] or { orders = 0 }
            local hr = e.hour or hourNow
            local orders = tonumber(e.orders) or 0
            total = total + orders
            rows[#rows + 1] = {
                v = orders,
                disp = tostring(orders),
                label = date("%H", hr * 3600),
                tipTitle = "Orders heard  -  " .. (place or "?") .. "  -  " .. date("%d %b %H:00", hr * 3600),
                tip = {
                    "Orders heard: " .. orders,
                    "Peak drivers: " .. tostring(e.drivers or 0) .. "   Peak waiting: " .. tostring(e.waiting or 0)
                        .. "   Peak bounty: " .. tostring(e.bounty or 0),
                    e.price and ("Lowest fare: " .. fmtCoin(e.price)) or nil,
                },
            }
        end
        if place then
            liveChart:SetData(rows, "Orders", "int")
            liveEmptyLabel:Hide()
            local nowRow
            for _, r in ipairs(Live.places) do if r.place == place then nowRow = r break end end
            liveGraphInfo.fs:SetText("ORDERS PER HOUR - LAST 24H  |  " .. Code(TC.gold) .. place .. "|r"
                .. "   orders: " .. Code(TC.gold) .. total .. "|r"
                .. (nowRow and ("   live: " .. nowRow.open .. " open / " .. nowRow.busy .. " busy, "
                    .. nowRow.waiting .. " waiting, " .. nowRow.bountyRiders .. " bounty") or ""))
        else
            liveChart:SetData({}, "Orders", "int")
            liveEmptyLabel:Show()
            liveGraphInfo.fs:SetText("ORDERS PER HOUR - no places seen yet: open Wuber while online")
        end
    end
    function Live.Refresh(force)
        if not livePage or not livePage:IsShown() then return end
        local t = GetTime()
        if not force and t - (Live.lastRefresh or 0) < 1.0 then return end
        Live.lastRefresh = t

        Live.HookWuber()
        Live.Sample()
        Live.Build()

        local hourNow = floor(time() / 3600)
        local open, busy, totalDrivers = 0, 0, #Live.drivers
        for i = 1, totalDrivers do
            local d = Live.drivers[i]
            if d.state == "open" then open = open + 1 elseif d.state == "busy" then busy = busy + 1 end
        end
        local ordersHour = 0
        local hist = Live.Hist()
        if hist then
            for place, p in pairs(hist.places) do
                local b = p.hours and p.hours[hourNow]
                if type(b) == "table" then ordersHour = ordersHour + (tonumber(b.orders) or 0) end
            end
        end
        local W = WuberW()
        liveTopLabel.fs:SetFormattedText(
            "Wuber: %s | drivers online: |cffF9C53E%d|r (open %d, busy %d) | places: %d | orders this hour: |cffF9C53E%d|r",
            W and "|cff33E07Aloaded|r" or "|cffFF5C7Anot loaded|r",
            totalDrivers, open, busy, #Live.places, ordersHour)

        RefreshDrivers()
        RefreshPlaces()
        RefreshGraph(hourNow)
    end

    function Live.PrintPlaces()
        Live.HookWuber()
        Live.Sample()
        Live.Build()
        local list = {}
        for i = 1, #Live.places do list[i] = Live.places[i] end
        table.sort(list, function(a, b)
            if a.orders ~= b.orders then return a.orders > b.orders end
            return a.place < b.place
        end)
        WA.Print("places (orders last 24h | open/busy | waiting | ask/h | bounty | low):")
        for i = 1, Min(12, #list) do
            local r = list[i]
            WA.Print(string.format("  %-22s ord %-3d | %d/%d | wait %d | ask/h %d | bounty %d | %s",
                r.place, r.orders, r.open, r.busy, r.waiting, r.askedHour, r.bountyRiders, fmtCoin(r.lo)))
        end
        if #list == 0 then WA.Print("  no places seen yet") end
    end

    function Live.PrintDrivers()
        Live.HookWuber()
        Live.Sample()
        Live.Build()
        local byPlace = {}
        local order = {}
        for i = 1, #Live.drivers do
            local d = Live.drivers[i]
            if not byPlace[d.dest] then byPlace[d.dest] = {}; order[#order + 1] = d.dest end
            local t = byPlace[d.dest]
            t[#t + 1] = d
        end
        table.sort(order, function(a, b)
            if #byPlace[a] ~= #byPlace[b] then return #byPlace[a] > #byPlace[b] end
            return a < b
        end)
        WA.Print("drivers online:", #Live.drivers)
        for i = 1, Min(12, #order) do
            local place = order[i]
            local list = byPlace[place]
            local parts = {}
            for j = 1, Min(6, #list) do
                local d = list[j]
                parts[#parts + 1] = string.format("%s (%s %s)", d.name, d.state, fmtCoin(d.price))
            end
            WA.Print(string.format("  %-20s x%d  %s%s", place, #list, table.concat(parts, ", "),
                #list > 6 and " ..." or ""))
        end
        if #Live.drivers == 0 then WA.Print("  none heard yet - Wuber has to be loaded") end
    end

    function Live.PrintTrades(arg)
        local tr = Live.Track()
        if not tr then WA.Print("no tracking data yet") return end
        local want = strlower(tostring(arg or ""))
        local recs = {}
        for k, rec in pairs(tr.drivers) do
            if type(rec) == "table" and ((tonumber(rec.verifiedLast) or 0) > 0 or (tonumber(rec.tradeCount) or 0) > 0) then
                recs[#recs + 1] = { key = k, name = rec.name or tostring(k), rec = rec }
            end
        end
        table.sort(recs, function(a, b)
            local na = tonumber(a.rec.verifiedLast) or tonumber(a.rec.tradeCount) or 0
            local nb = tonumber(b.rec.verifiedLast) or tonumber(b.rec.tradeCount) or 0
            if na == nb then return tostring(a.name) < tostring(b.name) end
            return na > nb
        end)
        if want == "" then
            WA.Print("sold summons (Wuber verified-summon count per rider; each increase = one completed sale):")
            for i = 1, Min(12, #recs) do
                local r = recs[i].rec
                local lt = type(r.trades) == "table" and r.trades[#r.trades] or nil
                WA.Print(string.format("  %-16s sold %-4d logged %-3d gold %s%s",
                    recs[i].name, tonumber(r.verifiedLast) or 0, tonumber(r.tradeCount) or 0, fmtCoin(r.tradeGold or 0),
                    lt and string.format(" | last: %s %s (%s ago, verified)", lt.place or lt.to or "?",
                        fmtCoin(lt.copper or lt.price or 0), FmtDur(Max(0, time() - (lt.at or time())))) or ""))
            end
            if #recs == 0 then WA.Print("  no sales yet - leave the client online while Wuber runs") end
            WA.Print("recent verified sales:")
            local list = type(tr.trades) == "table" and tr.trades or {}
            for i = Max(1, #list - 14), #list do
                local e = list[i]
                if type(e) == "table" then
                    WA.Print(string.format("  %s  %-14s cust %-14s %-18s %s  (verified #%s)",
                        date("%d %b %H:%M:%S", tonumber(e.at) or time()), e.name or "?",
                        e.customer or "-", e.place or e.to or "?",
                        fmtCoin(e.copper or e.price or 0), tostring(e.rank or "-")))
                end
            end
            if #list == 0 then WA.Print("  none yet") end
        else
            local found
            for _, r in ipairs(recs) do
                if strlower(tostring(r.name)):find(want, 1, true) then found = r break end
            end
            if not found then WA.Print("no sales for driver matching: " .. tostring(arg or "")) return end
            local rec = found.rec
            WA.Print(string.format("%s: sold %d verified summons, %d logged while tracking, gold %s", found.name,
                tonumber(rec.verifiedLast) or 0, tonumber(rec.tradeCount) or 0, fmtCoin(rec.tradeGold or 0)))
            local list = type(rec.trades) == "table" and rec.trades or {}
            for i = #list, Max(1, #list - 19), -1 do
                local e = list[i]
                if type(e) == "table" then
                    WA.Print(string.format("  %s  cust %-14s %-18s %s  (verified #%s)",
                        date("%d %b %H:%M:%S", tonumber(e.at) or time()), e.customer or "-",
                        e.place or e.to or "?", fmtCoin(e.copper or e.price or 0), tostring(e.rank or "-")))
                end
            end
        end
    end

    -- ---------------------------------------------------------- snipe / paper-tiger
    -- Wuber's real sort (Net/DriverList.lua, "best"/"offer"): RowStanding (open, then busy,
    -- then paused; first-hand before told), quiet-fare demotion, let-down demotion, then
    -- VigStanding (guild-house free 0, WUBER HOUR 2, else 4), then price weighted by riders
    -- ahead/waiting (+15% each, max 2 ahead / 4 queued), then a per-rider hash tiebreak.
    -- Crew size (`team`, 1-3) and verified rank (`rank`) decide NOTHING in that sort, and a
    -- raid stuffed with extra accounts HURTS: seats = maxGroup - groupSize - invited, so a
    -- full raid broadcasts seats 0 = busy + not FreeOnly. A full crew whose clickers are
    -- offline is worse: Wuber beacons it "busy" forever (CrewParked) or drops it entirely
    -- (CrewStops). Those are the paper tigers /wt snipe hunts: big team, high history,
    -- but not actually taking riders now.
    -- f: { team, seats, state, online, ahead, queue, told, rec } -> tag, score, why
    function Live.SnipeFlag(f)
        f = type(f) == "table" and f or {}
        local rec = type(f.rec) == "table" and f.rec or nil
        local team = tonumber(f.team) or (rec and tonumber(rec.lastTeam)) or nil
        local seats = tonumber(f.seats)
        if seats == nil and rec then seats = tonumber(rec.lastSeats) end
        local state = f.state or (rec and rec.lastState) or "?"
        local busySecs = rec and ((tonumber(rec.busy) or 0) + (tonumber(rec.paused) or 0)) or 0
        local openSecs = rec and (tonumber(rec.open) or 0) or 0
        local mostlyNotOpen = (busySecs + openSecs >= 600) and (busySecs > openSecs * 2)
        if team and team >= 3 and f.online and state == "busy" and mostlyNotOpen then
            return "PAPER", 3, "crew of 3 but mostly busy/paused: clickers likely offline (parked)"
        end
        if team and team >= 3 and not f.online and rec and (rec.lastState == "busy" or rec.lastState == "paused") then
            return "PAPER", 3, "crew of 3, last seen " .. tostring(rec.lastState) .. ", now off the list"
        end
        if team and team >= 3 and f.online and state == "paused" and mostlyNotOpen then
            return "PAPER", 2, "crew of 3 but mostly paused"
        end
        if f.online and seats ~= nil and seats <= 0 then
            return "FULL", 2, "0 free seats (group/raid full): not free to take a rider now"
        end
        if team and team >= 3 and f.online and state == "open" then
            return "CREW3", 1, "full crew in group and open (throughput, not rank)"
        end
        if team and team >= 2 and f.online then
            return "CREW" .. tostring(floor(team)), 1, "crew in group (displayed only, no rank boost)"
        end
        return "", 0, ""
    end

    function Live.PrintSnipe()
        Live.HookWuber()
        Live.Sample()
        Live.Build()
        local W = WuberW()
        WA.Print("snipe scan: weak tops + paper-tiger crews (big team on paper, not taking riders now)")
        WA.Print("  to take #1 without extra accounts: be OPEN + first-hand heard, seats > 0,")
        WA.Print("  0 ahead / 0 queued, fare at the lowest close fare of the place (Wuber shares")
        WA.Print("  close fares in turns), stay at ONE place, keep the fare steady.")
        local shown = 0
        local DL = W and W.DriverList
        if W and type(DL) == "table" and type(DL.OpenFor) == "function" and #Live.places > 0 then
            for i = 1, #Live.places do
                local place = Live.places[i].place
                local ok, list = pcall(DL.OpenFor, place)
                if ok and type(list) == "table" and #list > 0 then
                    local top = list[1]
                    local free = type(DL.FreeOnly) == "function" and DL.FreeOnly(top)
                    local rec = Live.Track() and top.key and Live.Track().drivers[top.key]
                    local tag, _, why = Live.SnipeFlag({ team = top.team, seats = top.seats, state = top.state,
                        online = true, ahead = top.ahead, queue = top.queue, told = top.told, rec = rec })
                    if not free or tag ~= "" then
                        shown = shown + 1
                        WA.Print(string.format("  SNIPE %-18s top: %s (%s, %s, team %s, seats %s, ahead %s, queue %s)%s%s",
                            place, top.name or "?", top.state or "?", fmtCoin(Live.PriceOf(W, top)),
                            tostring(top.team or "?"), tostring(top.seats or "?"),
                            tostring(top.ahead or 0), tostring(top.queue or 0),
                            free and "" or " [not free now]",
                            (tag ~= "" and (" [" .. tag .. ": " .. why .. "]")) or ""))
                    end
                end
                if shown >= 12 then break end
            end
        end
        if shown == 0 then WA.Print("  no weak top right now at tracked places") end
        local papers = {}
        for i = 1, #Live.drivers do
            local d = Live.drivers[i]
            local rec = Live.Track() and d.key and Live.Track().drivers[d.key]
            local tag, score, why = Live.SnipeFlag({ team = d.team, seats = d.seats, state = d.state,
                online = true, ahead = d.ahead, queue = d.queueN, told = d.told, rec = rec })
            if tag == "PAPER" or tag == "FULL" then
                papers[#papers + 1] = { d = d, tag = tag, why = why, score = score }
            end
        end
        table.sort(papers, function(a, b) return a.score > b.score end)
        for i = 1, Min(10, #papers) do
            local p = papers[i]
            WA.Print(string.format("  %s %-16s @ %-18s %s team %s seats %s - %s",
                p.tag, p.d.name, p.d.dest, p.d.state, tostring(p.d.team or "?"), tostring(p.d.seats or "?"), p.why))
        end
        if #papers == 0 then WA.Print("  no paper-tiger / full-raid drivers heard right now") end
    end
end

--=======================================================================
--  CREW (driver gold/summons/uptime) + SPOTS (best place/hours) + MY GOLD
--  Everything persists in SavedVariables: WuberTabletDB.track
--=======================================================================
do
    -- ---------------------------------------------------------- sampling
    -- Drivers: uptime, time per place, daily history, completed summons + gold.
    -- Two independent completion signals are merged per driver:
    --   1) Wuber's verified-summon counter (driver beacon field 22, d.rank): lifetime count that
    --      increases when a rider who booked through Wuber arrives by a summon. Delta = completed ride.
    --   2) Seat-cycle fallback (for riders without Wuber / non-app customers): a free-seat drop opens a
    --      pending invite; it only counts when seats are freed again after a real ride dwell, or after
    --      a ride-length timeout. Declined invites (seats back in <8s) are ignored.
    -- The two sources are paired one-to-one inside a 5-minute window so a verified ride is never
    -- counted twice (union of both, not sum): max(verified, seat-cycle) rather than inflated totals.
    function Live.SampleDrivers()
        local W = WuberW()
        local tr = Live.Track()
        if not tr then return end
        local MATCH_WINDOW, MIN_SEAT_DWELL = 300, 15

        local function AddEvent(rec, nowE, src)
            rec.events = type(rec.events) == "table" and rec.events or {}
            local ev = rec.events
            ev[#ev + 1] = { at = nowE, src = src }
            for i = #ev, 1, -1 do
                local e = ev[i]
                if type(e) ~= "table" or (nowE - (tonumber(e.at) or 0)) > MATCH_WINDOW then tremove(ev, i) end
            end
            while #ev > 60 do tremove(ev, 1) end
        end

        -- FIFO: take the oldest unmatched completion of the given source inside MATCH_WINDOW
        local function PopEvent(rec, nowE, wantSrc)
            local ev = rec.events
            if type(ev) ~= "table" then return false end
            for i = 1, #ev do
                local e = ev[i]
                if type(e) ~= "table" then
                    tremove(ev, i)
                elseif e.src == wantSrc then
                    local dt = math.abs(nowE - (tonumber(e.at) or 0))
                    if dt <= MATCH_WINDOW then tremove(ev, i); return true end
                end
            end
            return false
        end

        -- FIFO: take the oldest pending seat invite inside MATCH_WINDOW
        local function PopPending(rec, nowE)
            local pend = rec.pending
            if type(pend) ~= "table" then return nil end
            for i = 1, #pend do
                local p = pend[i]
                if type(p) == "table" then
                    local age = nowE - (tonumber(p.at) or nowE)
                    if age >= 0 and age <= MATCH_WINDOW then tremove(pend, i); return p end
                else
                    tremove(pend, i)
                end
            end
            return nil
        end

        local function AddSummon(rec, k, tr, count, price, nowE, source, placeOverride)
            count = floor(tonumber(count) or 0)
            if count <= 0 then return end
            price = Max(0, floor(tonumber(price) or 0))
            local gold = count * price
            local dayKey = date("%Y%m%d", nowE)
            local dd = rec.days[dayKey]
            if type(dd) ~= "table" then dd = { secs = 0, open = 0, summons = 0, gold = 0 }; rec.days[dayKey] = dd end
            rec.summonTotal = (tonumber(rec.summonTotal) or 0) + count
            rec.goldTotal = (tonumber(rec.goldTotal) or 0) + gold
            dd.summons = (tonumber(dd.summons) or 0) + count
            dd.gold = (tonumber(dd.gold) or 0) + gold
            local hk = floor(nowE / 3600)
            rec.hours = type(rec.hours) == "table" and rec.hours or {}
            local hb = rec.hours[hk]
            if type(hb) ~= "table" then hb = { summons = 0, gold = 0 }; rec.hours[hk] = hb end
            hb.summons = (tonumber(hb.summons) or 0) + count
            hb.gold = (tonumber(hb.gold) or 0) + gold
            local place = placeOverride or rec.lastPlace
            if type(place) == "string" and place ~= "" then
                tr.placeHour = type(tr.placeHour) == "table" and tr.placeHour or {}
                local pp = tr.placeHour[place]
                if type(pp) ~= "table" then pp = {}; tr.placeHour[place] = pp end
                local pb = pp[hk]
                if type(pb) ~= "table" then pb = { summons = 0, gold = 0 }; pp[hk] = pb end
                pb.summons = (tonumber(pb.summons) or 0) + count
                pb.gold = (tonumber(pb.gold) or 0) + gold
                rec.placeGold = type(rec.placeGold) == "table" and rec.placeGold or {}
                rec.placeGold[place] = (tonumber(rec.placeGold[place]) or 0) + gold
            end
            Live._summons = type(Live._summons) == "table" and Live._summons or {}
            Live._summons[#Live._summons + 1] = {
                at = nowE, driverKey = k, driver = rec.name, place = place,
                count = count, price = price, gold = gold, source = source,
            }
        end

        local function ConfirmPending(rec, k, tr, idx, nowE, fallbackPrice)
            local pend = rec.pending
            local p = type(pend) == "table" and pend[idx] or nil
            if not p then return end
            tremove(pend, idx)
            if PopEvent(rec, nowE, "rank") then return end -- already counted by Wuber verified rank
            local price = tonumber(p.price) or 0
            if price <= 0 then price = tonumber(fallbackPrice) or 0 end
            AddSummon(rec, k, tr, 1, price, nowE, "seat", p.place)
            AddEvent(rec, nowE, "seat")
        end

        -- Verified sales: each increase of Wuber's verified-summon counter (d.rank, shown in
        -- Wuber's rider tooltip as "<Title>: N verified summons") is one ride this driver
        -- actually sold and completed. No guessing from disappear/reappear: a price update,
        -- pause or relog no longer creates a fake sale.
        local function AddTrade(rec, k, tr, nowE, place, copper, customer, newRank)
            place = (type(place) == "string" and place ~= "") and place or rec.lastPlace or "?"
            copper = Max(0, floor(tonumber(copper) or 0))
            if type(customer) == "string" and customer == "" then customer = nil end
            local row = { at = nowE, from = place, to = place, place = place,
                          price = copper, copper = copper, dur = 0, why = "verified",
                          customer = customer, rank = tonumber(newRank) or nil }
            rec.trades = type(rec.trades) == "table" and rec.trades or {}
            rec.trades[#rec.trades + 1] = row
            while #rec.trades > 40 do tremove(rec.trades, 1) end
            rec.tradeCount = (tonumber(rec.tradeCount) or 0) + 1
            rec.tradeGold = (tonumber(rec.tradeGold) or 0) + copper
            local dk = date("%Y%m%d", nowE)
            local dd = rec.days[dk]
            if type(dd) ~= "table" then dd = { secs = 0, open = 0, summons = 0, gold = 0 }; rec.days[dk] = dd end
            dd.trades = (tonumber(dd.trades) or 0) + 1
            dd.tradeGold = (tonumber(dd.tradeGold) or 0) + copper
            local hk = floor(nowE / 3600)
            rec.hours = type(rec.hours) == "table" and rec.hours or {}
            local hb = rec.hours[hk]
            if type(hb) ~= "table" then hb = { summons = 0, gold = 0 }; rec.hours[hk] = hb end
            hb.trades = (tonumber(hb.trades) or 0) + 1
            hb.tradeGold = (tonumber(hb.tradeGold) or 0) + copper
            tr.trades = type(tr.trades) == "table" and tr.trades or {}
            local g = { at = nowE, key = k, name = rec.name, from = place, to = place,
                        place = place, price = copper, copper = copper, dur = 0, why = row.why,
                        customer = customer, rank = tonumber(newRank) or nil }
            tr.trades[#tr.trades + 1] = g
            while #tr.trades > 1000 do tremove(tr.trades, 1) end
            return row
        end
        -- Customer nickname is only available for OUR OWN driver queue: Wuber broadcasts
        -- every driver's lifetime verified count, but never broadcasts another driver's
        -- rider names. For our own queue we pair each verified increase with the rider
        -- who is in an arrived/paid state right now.
        local saleUsed = type(Live._saleUsed) == "table" and Live._saleUsed or {}
        Live._saleUsed = saleUsed
        local CUST_SALE_ORDER = { paid = 1, done = 1, arrived = 2, waiting = 3, summoning = 3 }
        local function ownDriverName(name)
            local me = WA.PlayerInfo and WA.PlayerInfo()
            return me and type(name) == "string" and strlower(name) == strlower(me.name)
        end
        local function ownCustomerForSale(k, name, nowE)
            if not (ownDriverName(name) or (W and W.myKey and k == W.myKey)) then return nil end
            local DR = W and type(W.Drive) == "table" and W.Drive or nil
            local customers = DR and type(DR.customers) == "table" and DR.customers or nil
            if not customers then return nil end
            for ck, at in pairs(saleUsed) do
                if nowE - (tonumber(at) or 0) > 900 then saleUsed[ck] = nil end
            end
            local best, bestScore, bestKey
            for key, c in pairs(customers) do
                if type(c) == "table" and type(c.name) == "string" and c.name ~= "" then
                    local ck = tostring(c.key or key)
                    local sc = not saleUsed[ck] and CUST_SALE_ORDER[c.state or ""] or nil
                    if sc and (not bestScore or sc < bestScore) then
                        best, bestScore, bestKey = c, sc, ck
                    end
                end
            end
            if best then saleUsed[bestKey] = nowE; return best.name end
            return nil
        end

        local list = (W and type(W.drivers) == "table") and W.drivers or {}
        local nowE = time()
        local dayKey = date("%Y%m%d", nowE)
        local seenKeys = {}
        for key, d in pairs(list) do
            if type(d) == "table" and type(d.name) == "string" then
                local k = d.key or key
                local rec = tr.drivers[k]
                if not rec then
                    rec = { first = nowE, days = {} }
                    tr.drivers[k] = rec
                end
                rec.name = d.name
                seenKeys[k] = true
                local oldPlace, oldFare, oldGuild = rec.lastPlace, rec.lastFare, rec.lastGuild
                local sinceSeen = rec._seenAt and (nowE - rec._seenAt) or 999
                if sinceSeen > 15 then rec.prev = nil end
                if sinceSeen > 60 then rec.pending = nil; rec.events = nil end
                -- keep rec.rank/rec.verifiedLast across absences so verified summons completed
                -- while the driver was briefly out of range are still counted on return.
                rec.lastSeen = nowE
                if type(d.dest) == "string" and d.dest ~= "" then rec.lastPlace = d.dest end
                rec.lastPrice = Live.PriceOf(W, d)
                -- crew / raid-fill snapshot (beacon fields: team = crew in group 1-3, seats = free seats)
                rec.lastTeam = tonumber(d.team)
                rec.lastSeats = tonumber(d.seats)
                rec.lastAhead = tonumber(d.ahead) or 0
                local st = (d.state == "open" or d.state == "busy" or d.state == "paused") and d.state or "paused"
                rec.lastState = st

                local dt = (sinceSeen > 0 and sinceSeen <= 15) and sinceSeen or 0
                rec._seenAt = nowE

                local dd = rec.days[dayKey]
                if dt > 0 or not dd then
                    if not dd then
                        dd = { secs = 0, open = 0, summons = 0, gold = 0 }
                        rec.days[dayKey] = dd
                    end
                    if dt > 0 then
                        rec.secs = (tonumber(rec.secs) or 0) + dt
                        rec[st] = (tonumber(rec[st]) or 0) + dt
                        dd.secs = (tonumber(dd.secs) or 0) + dt
                        if st == "open" then dd.open = (tonumber(dd.open) or 0) + dt end
                        if rec.lastPlace then
                            rec.places = type(rec.places) == "table" and rec.places or {}
                            rec.places[rec.lastPlace] = (tonumber(rec.places[rec.lastPlace]) or 0) + dt
                            rec.placeSecs = type(rec.placeSecs) == "table" and rec.placeSecs or {}
                            rec.placeSecs[rec.lastPlace] = (tonumber(rec.placeSecs[rec.lastPlace]) or 0) + dt
                            dd.place = rec.lastPlace
                        end
                    end
                end

                local price = (d.guildHouse == true) and 0 or Max(0, floor(tonumber(rec.lastPrice) or 0))
                rec.lastFare = price
                rec.lastGuild = (d.guildHouse == true) or nil

                local seats = tonumber(d.seats)
                local prev = rec.prev

                -- 1) seat-cycle fallback: drop opens pending invite, rise/timeout completes it
                if type(prev) == "table" then
                    if seats and prev.seats then
                        local diff = (tonumber(prev.seats) or 0) - seats
                        if diff > 0 and diff <= 4 then
                            rec.pending = type(rec.pending) == "table" and rec.pending or {}
                            for _ = 1, diff do
                                rec.pending[#rec.pending + 1] = { at = nowE, price = price, place = rec.lastPlace }
                            end
                        elseif diff < 0 and -diff <= 4 then
                            local rise = -diff
                            for _ = 1, rise do
                                local pend = rec.pending
                                if type(pend) == "table" and #pend > 0 then
                                    local age = nowE - (tonumber(pend[1].at) or nowE)
                                    if age >= MIN_SEAT_DWELL then
                                        ConfirmPending(rec, k, tr, 1, nowE, price)
                                    else
                                        tremove(pend, 1) -- declined invite / quick chair change
                                    end
                                end
                            end
                        end
                    elseif not seats and prev.state == "busy" and d.state == "open" then
                        -- old/third-party drivers with no seats field: busy -> open is the only cycle
                        if PopEvent(rec, nowE, "rank") then
                            -- already counted by verified rank
                        else
                            AddSummon(rec, k, tr, 1, price, nowE, "seat")
                            AddEvent(rec, nowE, "seat")
                        end
                    end
                end

                -- 2) Wuber verified summons counter (lifetime field 22 = the tooltip's "N verified summons")
                local rank = tonumber(d.rank)
                if rank and rank >= 1 then rank = floor(rank) else rank = nil end
                if rank then
                    rec.verifiedLast = rank -- exact lifetime verified count reported by Wuber
                    if rec.rank == nil then
                        rec.rank = rank -- first observation: baseline only, never count lifetime
                    elseif rank > rec.rank then
                        local delta = floor(rank - rec.rank)
                        rec.rank = rank
                        if delta > 50 then delta = 50 end
                        for _ = 1, delta do
                            local p = PopPending(rec, nowE)
                            if p then
                                -- rank confirms a seat invite: count once with the fare/place seen at invite
                                local pp = tonumber(p.price) or 0
                                if pp <= 0 then pp = price end
                                AddSummon(rec, k, tr, 1, pp, nowE, "rank", p.place)
                                AddTrade(rec, k, tr, nowE, p.place, pp, ownCustomerForSale(k, rec.name, nowE), rec.rank)
                            elseif PopEvent(rec, nowE, "seat") then
                                -- pair with a confirmed seat completion already counted
                                AddTrade(rec, k, tr, nowE, rec.lastPlace, price, ownCustomerForSale(k, rec.name, nowE), rec.rank)
                            else
                                AddSummon(rec, k, tr, 1, price, nowE, "rank")
                                AddEvent(rec, nowE, "rank")
                                AddTrade(rec, k, tr, nowE, rec.lastPlace, price, ownCustomerForSale(k, rec.name, nowE), rec.rank)
                            end
                        end
                    elseif rank < rec.rank then
                        rec.rank = rank
                    end
                elseif rec.rank ~= nil then
                    rec.rank = nil
                end

                -- 3) pending seat cycle timeout: rider joined/paid but driver never freed the seat
                if type(rec.pending) == "table" and #rec.pending > 0 then
                    local wait = (tonumber(d.avgSummon) or 60) + 60
                    if wait < 120 then wait = 120 elseif wait > 420 then wait = 420 end
                    local i = 1
                    while i <= #rec.pending do
                        local age = nowE - (tonumber(rec.pending[i].at) or nowE)
                        if age >= wait then
                            ConfirmPending(rec, k, tr, i, nowE, price)
                        else
                            i = i + 1
                        end
                    end
                end

                rec.prev = { seats = seats, state = d.state }
            end
        end


        -- prune: 14 days of daily history, forget drivers gone 60+ days
        local dayCut = tonumber(date("%Y%m%d", nowE - 14 * 86400)) or 0
        if type(tr.trades) == "table" then
            local cutT = nowE - 14 * 86400
            for i = #tr.trades, 1, -1 do
                local e = tr.trades[i]
                if type(e) ~= "table" or (tonumber(e.at) or 0) < cutT then tremove(tr.trades, i) end
            end
        end
        local goneCut = nowE - 60 * 86400
        local hourCut = floor(nowE / 3600) - 14 * 24
        if type(tr.placeHour) == "table" then
            for place, pp in pairs(tr.placeHour) do
                if type(pp) == "table" then
                    local n = 0
                    for hk in pairs(pp) do
                        if type(hk) ~= "number" or hk < hourCut then pp[hk] = nil else n = n + 1 end
                    end
                    if n == 0 then tr.placeHour[place] = nil end
                end
            end
        end
        for k, rec in pairs(tr.drivers) do
            if type(rec) == "table" then
                if type(rec.days) == "table" then
                    for dk in pairs(rec.days) do
                        if (tonumber(dk) or 0) < dayCut then rec.days[dk] = nil end
                    end
                end
                if type(rec.hours) == "table" then
                    for hk in pairs(rec.hours) do
                        if type(hk) ~= "number" or hk < hourCut then rec.hours[hk] = nil end
                    end
                end
                if (tonumber(rec.lastSeen) or 0) < goneCut and (type(rec.days) ~= "table" or next(rec.days) == nil) then
                    tr.drivers[k] = nil
                end
            end
        end
    end

    -- Hour-of-day persistence: current hour snapshot is finalized into byHod when the hour rolls.
    -- track.hod[place][0..23] = { orders, openMax, driversMax, waitingMax, bountyMax, priceSum, priceN, hours }
    function Live.SampleHod()
        local tr = Live.Track()
        local hist = Live.Hist()
        if not tr or not hist then return end
        local hour = floor(time() / 3600)
        if type(tr.hod) ~= "table" then tr.hod = {} end
        local cur = tr.cur
        if type(cur) ~= "table" or tonumber(cur.hour) ~= hour then
            if type(cur) == "table" and type(cur.places) == "table" and tonumber(cur.hour) then
                local ph = tonumber(cur.hour)
                local hod = tonumber(date("%H", ph * 3600)) or 0
                for place, b in pairs(cur.places) do
                    if type(b) == "table" then
                        local p = tr.hod[place]
                        if not p then p = {}; tr.hod[place] = p end
                        local a = p[hod]
                        if not a then
                            a = { orders = 0, openMax = 0, driversMax = 0, waitingMax = 0,
                                  bountyMax = 0, priceSum = 0, priceN = 0, hours = 0 }
                            p[hod] = a
                        end
                        a.orders = (tonumber(a.orders) or 0) + (tonumber(b.orders) or 0)
                        a.hours = (tonumber(a.hours) or 0) + 1
                        a.openMax = Max(tonumber(a.openMax) or 0, tonumber(b.open) or 0)
                        a.driversMax = Max(tonumber(a.driversMax) or 0, tonumber(b.drivers) or 0)
                        a.waitingMax = Max(tonumber(a.waitingMax) or 0, tonumber(b.waiting) or 0)
                        a.bountyMax = Max(tonumber(a.bountyMax) or 0, tonumber(b.bounty) or 0)
                        if tonumber(b.price) then
                            a.priceSum = (tonumber(a.priceSum) or 0) + tonumber(b.price)
                            a.priceN = (tonumber(a.priceN) or 0) + 1
                        end
                    end
                end
            end
            cur = { hour = hour, places = {} }
            tr.cur = cur
        end
        for place, p in pairs(hist.places) do
            local b = type(p) == "table" and type(p.hours) == "table" and p.hours[hour]
            if type(b) == "table" then
                cur.places[place] = {
                    orders = tonumber(b.orders) or 0,
                    open = tonumber(b.open) or 0,
                    drivers = tonumber(b.drivers) or 0,
                    waiting = tonumber(b.waiting) or 0,
                    bounty = tonumber(b.bounty) or 0,
                    price = tonumber(b.price),
                    asked = tonumber(b.asked) or 0,
                }
            end
        end
        -- cap stored places (drop the ones with the fewest observed orders)
        local n = 0
        for _ in pairs(tr.hod) do n = n + 1 end
        if n > 120 then
            local order = {}
            for place, p in pairs(tr.hod) do
                local o = 0
                for _, a in pairs(p) do o = o + (tonumber(a.orders) or 0) end
                order[#order + 1] = { place = place, orders = o }
            end
            table.sort(order, function(x, y) return x.orders < y.orders end)
            for i = 1, n - 100 do tr.hod[order[i].place] = nil end
        end
    end

    -- Player gold snapshots (current money, hourly closing, daily range)
    function Live.SampleMoney()
        local tr = Live.Track()
        if not tr or type(GetMoney) ~= "function" then return end
        local ok, copper = pcall(GetMoney)
        if not ok or type(copper) ~= "number" then return end
        local nowE = time()
        local dayKey = date("%Y%m%d", nowE)
        local hourKey = floor(nowE / 3600)
        local m = tr.money
        m.last = copper
        m.updated = nowE
        m.hours[hourKey] = copper
        local d = m.days[dayKey]
        if not d then
            d = { first = copper, last = copper, lo = copper, hi = copper }
            m.days[dayKey] = d
        end
        d.last = copper
        if not d.lo or copper < d.lo then d.lo = copper end
        if not d.hi or copper > d.hi then d.hi = copper end
        local hourCut = hourKey - 14 * 24
        for h in pairs(m.hours) do
            if type(h) ~= "number" or h < hourCut then m.hours[h] = nil end
        end
        local dayCut = (tonumber(date("%Y%m%d", nowE - 30 * 86400)) or 0) - 1
        for dk in pairs(m.days) do
            if (tonumber(dk) or 0) < dayCut then m.days[dk] = nil end
        end
    end

    -- Exact own-driver numbers from Wuber's drive log, when available
    function Live.SelfDrive()
        local W = WuberW()
        local out = {}
        local DR = type(W) == "table" and W.Drive or nil
        if type(DR) == "table" then
            if type(DR.Stats) == "function" then
                local ok, life, sess = pcall(DR.Stats)
                if ok then out.life, out.sess = life, sess end
            end
            if type(DR.LogTotals) == "function" then
                local since = 0
                if type(DR.DayStart) == "function" then
                    local ok, d = pcall(DR.DayStart)
                    if ok and tonumber(d) then since = tonumber(d) end
                end
                local ok, tot = pcall(DR.LogTotals, since)
                if ok and type(tot) == "table" then out.today = tot end
            end
        end
        return out
    end

    -- ---------------------------------------------------------- helpers
    local function fmtMoney(c)
        c = floor(tonumber(c) or 0)
        local neg = c < 0
        if neg then c = -c end
        local g = floor(c / 10000)
        local s = floor((c % 10000) / 100)
        local cc = c % 100
        local out
        if g > 0 then out = string.format("%dg %ds", g, s)
        elseif s > 0 then out = string.format("%ds %dc", s, cc)
        else out = string.format("%dc", cc) end
        return (neg and "-" or "") .. out
    end

    -- ---------------------------------------------------------- CREW
    local CREW_COLS = {
        { key = "name",     label = "Driver",   w = 116, tip = "Driver name." },
        { key = "location", label = "Location", w = 134, tip = "Last known location where this driver was seen." },
        { key = "state",    label = "St",       w = 42,  tip = "State: open (violet), busy (gold), paused (grey), offline." },
        { key = "price",    label = "Price",    w = 62,  tip = "Last fare seen for this driver." },
        { key = "sumHour",  label = "S/h",      w = 46,  tip = "S/h = completed summons in the current hour (Wuber verified-rank + seat-cycle union)." },
        { key = "uptime",   label = "Up",       w = 54,  tip = "Up = tracked uptime (total time this driver was seen online)." },
        { key = "summons",  label = "Sum",      w = 40,  tip = "Sum = completed summons: Wuber verified-rank increases merged with seat-cycle completions (declined invites ignored, verified rides never double counted)." },
        { key = "trades",   label = "Sold",     w = 44,  tip = "Sold = Wuber's verified summons count for this driver (exactly the 'N verified summons' shown in Wuber's rider tooltip). Each increase is one rider who asked through Wuber and arrived by this driver's summon - a real completed sale. No guessing from disappear/reappear; old guessed sales were cleared in v1.5.7." },
        { key = "gold",     label = "Gold",     w = 84,  tip = "Gold = estimated earnings: completed summons x fare seen when each summon completed (guild-house free rides count 0)." },
        { key = "seen",     label = "Seen",     w = 42,  tip = "Seen = how long ago this driver was last heard." },
        { key = "snipe",    label = "Team",     w = 64,  tip = "Team = Wuber crew in group (1-3) + raid-fill flag. PAPER = crew of 3 on paper but mostly busy/paused/off-list (clickers offline: Wuber parks them busy or drops them, so they are not really taking riders). FULL = 0 free seats (group/raid stuffed). Crew size and verified rank give NO rank boost in current Wuber; a full raid lowers seats and rank. Run /wt snipe for weak-top spots." },
    }

    local Crew = { sort = "gold", asc = false, sel = nil, rows = {}, lastRefresh = 0 }
    WA.Crew = Crew

    function Crew.Build()
        local W = WuberW()
        local tr = Live.Track()
        local dayKey = date("%Y%m%d", time())
        local hourKey = floor(time() / 3600)
        local now = GetTime()
        local online = {}
        if W and type(W.drivers) == "table" then
            for key, d in pairs(W.drivers) do
                if type(d) == "table" and type(d.name) == "string" then
                    local k = d.key or key
                    online[k] = {
                        name = d.name,
                        dest = type(d.dest) == "string" and d.dest or "?",
                        state = type(d.state) == "string" and d.state or "?",
                        price = Live.PriceOf(W, d),
                        queue = (tonumber(d.ahead) or 0) + (tonumber(d.queue) or 0),
                        ahead = tonumber(d.ahead) or 0,
                        queueN = tonumber(d.queue) or 0,
                        team = tonumber(d.team),
                        seats = tonumber(d.seats),
                        told = d.told == true or nil,
                        creator = d.creator == true or nil,
                        rankNow = tonumber(d.rank),
                        ago = tonumber(d.heard) and Max(0, now - d.heard) or nil,
                    }
                end
            end
        end
        local keys, seen = {}, {}
        if tr then
            for k in pairs(tr.drivers) do keys[#keys + 1] = k; seen[k] = true end
        end
        for k in pairs(online) do
            if not seen[k] then keys[#keys + 1] = k; seen[k] = true end
        end
        local rows = {}
        local onlineN, tGold, tSum, tSec, dGold, dSum, dSec, tTrades, tTradeGold = 0, 0, 0, 0, 0, 0, 0, 0, 0
        for _, k in ipairs(keys) do
            local rec = (tr and tr.drivers[k]) or {}
            local od = online[k]
            local dd = type(rec.days) == "table" and rec.days[dayKey] or nil
            local hb = type(rec.hours) == "table" and rec.hours[hourKey] or nil
            local hCount = 0
            if type(rec.hours) == "table" then
                for _ in pairs(rec.hours) do hCount = hCount + 1 end
            end
            local row = {
                key = k,
                name = (od and od.name) or rec.name or tostring(k),
                dest = (od and od.dest) or rec.lastPlace or "-",
                state = (od and od.state) or "offline",
                price = (od and od.price) or (tonumber(rec.lastPrice) or 0),
                queue = od and od.queue or 0,
                ago = od and od.ago or nil,
                todaySecs = dd and (tonumber(dd.secs) or 0) or 0,
                todaySummons = dd and (tonumber(dd.summons) or 0) or 0,
                todayGold = dd and (tonumber(dd.gold) or 0) or 0,
                totalSecs = tonumber(rec.secs) or 0,
                totalSummons = tonumber(rec.summonTotal) or 0,
                totalGold = tonumber(rec.goldTotal) or 0,
                trades = tonumber(rec.verifiedLast) or tonumber(rec.rank) or 0,
                soldLogged = tonumber(rec.tradeCount) or 0,
                tradeGold = tonumber(rec.tradeGold) or 0,
                tradeLast = type(rec.trades) == "table" and rec.trades[#rec.trades] or nil,
                hourSummons = hb and (tonumber(hb.summons) or 0) or 0,
                hourGold = hb and (tonumber(hb.gold) or 0) or 0,
                trackedHours = hCount,
                rec = rec,
                online = od ~= nil,
                team = (od and od.team) or tonumber(rec.lastTeam),
                seats = (od and od.seats ~= nil and od.seats) or tonumber(rec.lastSeats),
                ahead = (od and od.ahead) or tonumber(rec.lastAhead) or 0,
            }
            if Live.SnipeFlag then
                local tag, score, why = Live.SnipeFlag({ team = row.team, seats = row.seats,
                    state = row.state, online = row.online, ahead = row.ahead,
                    queue = od and od.queueN or 0, told = od and od.told, rec = rec })
                row.snipeTag, row.snipeScore, row.snipeWhy = tag, score, why
            else
                row.snipeTag, row.snipeScore, row.snipeWhy = "", 0, ""
            end
            rows[#rows + 1] = row
            if row.online then onlineN = onlineN + 1 end
            tGold, tSum, tSec = tGold + row.totalGold, tSum + row.totalSummons, tSec + row.totalSecs
            dGold, dSum, dSec = dGold + row.todayGold, dSum + row.todaySummons, dSec + row.todaySecs
            tTrades, tTradeGold = tTrades + row.trades, tTradeGold + row.tradeGold
        end
        local sortKey = Crew.sort
        local function val(r)
            if sortKey == "name" then return strlower(r.name)
            elseif sortKey == "location" then return strlower(r.dest)
            elseif sortKey == "state" then return STATE_RANK[r.state] or 4
            elseif sortKey == "price" then return r.price
            elseif sortKey == "sumHour" then return r.hourSummons
            elseif sortKey == "uptime" then return r.totalSecs
            elseif sortKey == "summons" then return r.totalSummons
            elseif sortKey == "trades" then return r.trades
            elseif sortKey == "seen" then return r.ago or 1e12
            elseif sortKey == "snipe" then return r.snipeScore or 0
            end
            return r.totalGold
        end
        local asc = Crew.asc
        table.sort(rows, function(a, b)
            local va, vb = val(a), val(b)
            if va == vb then return strlower(a.name) < strlower(b.name) end
            if asc then return va < vb end
            return va > vb
        end)
        Crew.rows = rows
        Crew.total = { online = onlineN, gold = tGold, summons = tSum, secs = tSec,
                       dGold = dGold, dSummons = dSum, dSecs = dSec,
                       trades = tTrades, tradeGold = tTradeGold }
        local okSel = false
        for _, r in ipairs(rows) do if r.key == Crew.sel then okSel = true break end end
        if not okSel then Crew.sel = rows[1] and rows[1].key or nil end
        local selRow
        for _, r in ipairs(rows) do if r.key == Crew.sel then selRow = r break end end
        Crew.selRow = selRow
    end

    local crewPage, crewTop, crewGrid, crewInfo, crewGraph, crewGraphLbl, crewTitle

    do
        local p = NewPage("Crew")
        crewPage = p
        crewTop = NewLabel(p, "", TC.white[1], TC.white[2], TC.white[3], FONT_SMALL)
        crewTop:SetPoint("TOPLEFT", p, "TOPLEFT", 14, -2)
        Tip(crewTop, "Crew overview", "Tracked drivers, how many are online, gold/summons/uptime today and all-time.")
        crewTitle = NewLabel(p, "DRIVERS TRACKED  |  S/h = summons this hour  |  totals = all recorded  |  est. gold/summons  |  click header to sort, row for chart", TC.gold[1], TC.gold[2], TC.gold[3], FONT_SMALL)
        crewTitle:SetPoint("TOPLEFT", p, "TOPLEFT", 14, -24)
        Tip(crewTitle, "Drivers tracked", "S/h and G/h are for the current hour. Total columns cover everything recorded. Click a column header to sort, click a row to draw that driver's 14-day gold chart. Hover any column name for its meaning.")
        crewGrid = MakeGrid(p, CREW_COLS, 7, nil, function(key)
            Crew.sel = key
            Crew.lastRefresh = 0
        end)
        AddHeader(crewGrid, function(key)
            if Crew.sort == key then Crew.asc = not Crew.asc else
                Crew.sort = key
                Crew.asc = (key == "name" or key == "location" or key == "state" or key == "price" or key == "seen")
            end
            Crew.lastRefresh = 0
        end)
        crewInfo = NewLabel(p, "", TC.white[1], TC.white[2], TC.white[3], FONT_SMALL)
        crewInfo:SetPoint("TOPLEFT", p, "TOPLEFT", 14, -190)
        crewGraphLbl = NewLabel(p, "", TC.gold[1], TC.gold[2], TC.gold[3], FONT_SMALL)
        crewGraphLbl:SetPoint("TOPLEFT", p, "TOPLEFT", 14, -212)
        crewGraph = MakeChart(p, 160, 620, { fmt = "coin", name = "Gold per day", color = TC.gold })

        p.layout = function(w, h)
            local inner = math.max(200, floor(w - 28))
            crewTop:SetWidth(inner); crewTitle:SetWidth(inner)
            crewGrid:Layout(14, -44, inner, 7)
            local infoY = crewGrid.bottomY - 8
            crewInfo:ClearAllPoints(); crewInfo:SetPoint("TOPLEFT", p, "TOPLEFT", 14, infoY); crewInfo:SetWidth(inner)
            crewGraphLbl:ClearAllPoints(); crewGraphLbl:SetPoint("TOPLEFT", p, "TOPLEFT", 14, infoY - 22); crewGraphLbl:SetWidth(inner)
            local chartY = infoY - 44
            crewGraph:ClearAllPoints(); crewGraph:SetPoint("TOPLEFT", p, "TOPLEFT", 14, chartY)
            crewGraph:Resize(inner, math.max(100, h + chartY - 8))
        end
        Crew.Refresh = function()
            if not crewPage or not crewPage:IsShown() then return end
            local t = GetTime()
            if Crew.lastRefresh and t - Crew.lastRefresh < 1.5 then return end
            Crew.lastRefresh = t
            Crew.Build()

            for i, c in ipairs(CREW_COLS) do
                local h = crewGrid.headers[i]
                local active = Crew.sort == c.key
                h.fs:SetText(c.label .. (active and (Crew.asc and " ^" or " v") or ""))
                h.fs:SetTextColor(active and TC.gold[1] or TC.muted[1], active and TC.gold[2] or TC.muted[2], active and TC.gold[3] or TC.muted[3])
            end

            local used = 0
            for i = 1, #Crew.rows do
                local e = Crew.rows[i]
                local row = GridRow(crewGrid, i)
                row.value = e.key
                row:SetPoint("TOPLEFT", crewGrid.child, "TOPLEFT", 0, -(i - 1) * GRID_ROW_H)
                local sel = Crew.sel == e.key
                row.fs[1]:SetText((sel and "|cffF9C53E> " or "") .. e.name)
                row.fs[2]:SetText(e.dest)
                row.fs[3]:SetText(e.online and stateText(e.state) or "|cff6F6990offline|r")
                row.fs[4]:SetText(fmtCoin(e.price))
                row.fs[5]:SetText((e.hourSummons or 0) > 0 and tostring(e.hourSummons) or "-")
                row.fs[6]:SetText(Live.FmtDur(e.totalSecs))
                row.fs[7]:SetText(tostring(e.totalSummons or 0))
                row.fs[8]:SetText((e.trades or 0) > 0 and tostring(e.trades) or "-")
                row.fs[9]:SetText((e.totalGold or 0) > 0 and fmtCoin(e.totalGold) or "-")
                row.fs[10]:SetText(e.online and fmtAgo(e.ago) or "-")
                row.fs[11]:SetText(e.snipeTag ~= "" and e.snipeTag or ((e.team and e.team > 1) and (tostring(floor(e.team)) .. " crew") or "-"))
                row:Show()
                used = i
            end
            for i = used + 1, #crewGrid.rows do crewGrid.rows[i]:Hide() end
            crewGrid.child:SetHeight(Max(1, used * GRID_ROW_H))

            local tot = Crew.total or {}
            crewTop.fs:SetFormattedText(
                "Tracked drivers: |cffF9C53E%d|r | online: |cff33E07A%d|r | today: %s, %d summons, up %s | all-time: %s, %d summons, up %s",
                #Crew.rows, tot.online or 0,
                fmtMoney(tot.dGold or 0), tot.dSummons or 0, Live.FmtDur(tot.dSecs or 0),
                fmtMoney(tot.gold or 0), tot.summons or 0, Live.FmtDur(tot.secs or 0))

            local selRow = Crew.selRow
            if selRow then
                local topPlace, topSec = "-", 0
                if type(selRow.rec.places) == "table" then
                    for pl, sc in pairs(selRow.rec.places) do
                        local n = tonumber(sc) or 0
                        if n > topSec then topPlace, topSec = pl, n end
                    end
                end
                local avgPerH = selRow.trackedHours > 0 and (selRow.totalSummons / selRow.trackedHours) or 0
                local lt = selRow.tradeLast
                local lastTxt = lt and string.format("last verified sale %s %s (%s ago)",
                    lt.place or lt.to or "?", fmtCoin(lt.copper or lt.price or 0), FmtDur(Max(0, time() - (lt.at or time())))) or "no verified sales logged yet"
                crewInfo.fs:SetFormattedText(
                    "%s: %s, %d sum, sold %d verified (%d logged, %s), up %s | today %s, %d sum | this hr %d sum / %s | avg %.1f sum/h | top: %s | %s%s",
                    selRow.name, fmtCoin(selRow.totalGold), selRow.totalSummons,
                    selRow.trades or 0, selRow.soldLogged or 0, fmtCoin(selRow.tradeGold or 0), Live.FmtDur(selRow.totalSecs),
                    fmtCoin(selRow.todayGold), selRow.todaySummons,
                    selRow.hourSummons or 0, fmtCoin(selRow.hourGold or 0), avgPerH, topPlace, lastTxt,
                    (selRow.snipeTag == "PAPER" or selRow.snipeTag == "FULL") and (" | " .. selRow.snipeTag .. ": " .. (selRow.snipeWhy or "")) or "")
                crewGraphLbl.fs:SetFormattedText("GOLD PER DAY (est, last 14 days) - %s", selRow.name)
                local series = {}
                local nowE = time()
                for i = 14, 1, -1 do
                    local t2 = nowE - (i - 1) * 86400
                    local dk = date("%Y%m%d", t2)
                    local dd = type(selRow.rec.days) == "table" and selRow.rec.days[dk] or nil
                    local gv = dd and (tonumber(dd.gold) or 0) or 0
                    series[#series + 1] = {
                        v = gv,
                        label = date("%d", t2),
                        tip = string.format("%s: %s (est), %d summons, up %s%s",
                            date("%d %b", t2), fmtCoin(gv), dd and (tonumber(dd.summons) or 0) or 0,
                            Live.FmtDur(dd and dd.secs or 0),
                            dd and dd.place and (" @ " .. dd.place) or ""),
                    }
                end
                DrawBars(crewGraph, series, "Gold per day", "coin")
            else
                crewInfo.fs:SetText("No drivers tracked yet - Wuber beacons are sampled every 5s.")
                crewGraphLbl.fs:SetText("GOLD PER DAY (est, last 14 days)")
                DrawBars(crewGraph, {}, "Gold per day", "coin")
            end
        end
    end

    -- ---------------------------------------------------------- SPOTS
    local SPOT_COLS = {
        { key = "place",    label = "Place",     w = 214, tip = "Location / destination. The selected row drives the 24h curve below." },
        { key = "open",     label = "Open",      w = 44,  tip = "Open: drivers currently free at this place." },
        { key = "waiting",  label = "Wait",      w = 44,  tip = "Wait: customers currently waiting for a summon at this place." },
        { key = "orders",   label = "Ask/h",     w = 50,  tip = "Ask/h: summon requests heard at this place in the last hour." },
        { key = "bestHour", label = "Best hr",   w = 54,  tip = "Best hr: the hour of day (00:00-23:00) with the highest estimated gold per hour." },
        { key = "bestGold", label = "Best g/h",  w = 96,  tip = "Best g/h: highest gold per hour across all hours of the day (observed tracked rate or demand estimate)." },
        { key = "curGold",  label = "Gold/h",    w = 108, tip = "Gold/h: observed gold per hour per tracked driver at this place (completed summons / tracked online time). Falls back to demand/h x fare / open drivers when no tracked data yet." },
    }

    local Spots = { sort = "curGold", asc = false, sel = nil, rows = {}, lastRefresh = 0 }
    WA.Spots = Spots

    function Spots.Build()
        if #Live.places == 0 then Live.Build() end
        local tr = Live.Track()
        local hist = Live.Hist()
        local hourNow = floor(time() / 3600)
        local hodNow = tonumber(date("%H", time())) or 0
        local live = {}
        for i = 1, #Live.places do live[Live.places[i].place] = Live.places[i] end
        local names, seen = {}, {}
        if hist and type(hist.places) == "table" then
            for p in pairs(hist.places) do
                if not seen[p] then seen[p] = true; names[#names + 1] = p end
            end
        end
        if tr and type(tr.hod) == "table" then
            for p in pairs(tr.hod) do
                if not seen[p] then seen[p] = true; names[#names + 1] = p end
            end
        end
        if tr and type(tr.cur) == "table" and type(tr.cur.places) == "table" then
            for p in pairs(tr.cur.places) do
                if not seen[p] then seen[p] = true; names[#names + 1] = p end
            end
        end
        for p in pairs(live) do
            if not seen[p] then seen[p] = true; names[#names + 1] = p end
        end

        local curHod = nil
        local cb = nil
        if tr and type(tr.cur) == "table" and tonumber(tr.cur.hour) then
            curHod = tonumber(date("%H", tonumber(tr.cur.hour) * 3600)) or 0
        end
        local curPlaces = (tr and type(tr.cur) == "table" and type(tr.cur.places) == "table") and tr.cur.places or {}

        -- Observed gold/hour per driver at each place from tracked completed rides / tracked online time.
        local obs = {}
        if tr and type(tr.drivers) == "table" then
            for _, rec in pairs(tr.drivers) do
                if type(rec) == "table" and type(rec.placeSecs) == "table" then
                    for place, sec in pairs(rec.placeSecs) do
                        sec = tonumber(sec) or 0
                        if type(place) == "string" and sec > 0 then
                            local o = obs[place]
                            if not o then o = { secs = 0, gold = 0, drivers = 0 }; obs[place] = o end
                            o.secs = o.secs + sec
                            o.gold = o.gold + ((type(rec.placeGold) == "table" and tonumber(rec.placeGold[place])) or 0)
                            o.drivers = o.drivers + 1
                        end
                    end
                end
            end
        end

        local rows = {}
        for _, place in ipairs(names) do
            local base = (tr and type(tr.hod) == "table" and tr.hod[place]) or {}
            local cplace = curPlaces[place]
            local lv = live[place]
            local liveOpen = lv and lv.open or 0
            local liveWait = lv and lv.waiting or 0
            local liveBounty = lv and lv.bountyRiders or 0
            local liveAsk = lv and lv.askedHour or 0
            local livePrice = lv and (tonumber(lv.mid) or tonumber(lv.lo)) or 0

            local perHour = {}
            local bestH, bestG = nil, 0
            for h = 0, 23 do
                local a = base[h]
                local isCur = (curHod == h) and cplace ~= nil
                local est = 0
                if a or isCur then
                    local orders = ((a and tonumber(a.orders)) or 0) + (isCur and (tonumber(cplace.orders) or 0) or 0)
                    local hours = ((a and tonumber(a.hours)) or 0) + (isCur and 1 or 0)
                    if orders > 0 and hours > 0 then
                        local ordersH = orders / hours
                        local wmax = Max((a and tonumber(a.waitingMax)) or 0, (isCur and tonumber(cplace.waiting)) or 0)
                        local bmax = Max((a and tonumber(a.bountyMax)) or 0, (isCur and tonumber(cplace.bounty)) or 0)
                        local demand = Max(ordersH, Max(wmax, bmax))
                        local comp = Max((a and tonumber(a.openMax)) or 0, (a and tonumber(a.driversMax)) or 0)
                        if isCur then
                            comp = Max(comp, (tonumber(cplace.open) or 0) + (tonumber(cplace.drivers) or 0))
                        end
                        comp = Max(1, comp)
                        local psum = (a and tonumber(a.priceSum)) or 0
                        local pn = (a and tonumber(a.priceN)) or 0
                        if isCur and tonumber(cplace.price) then
                            psum = psum + tonumber(cplace.price)
                            pn = pn + 1
                        end
                        local price = pn > 0 and (psum / pn) or livePrice
                        if price and price > 0 then est = demand * price / comp end
                    end
                end
                perHour[h] = est
                if est > bestG then bestG, bestH = est, h end
            end

            local ob = obs[place]
            local obsGold = (ob and ob.secs >= 1800) and (ob.gold / (ob.secs / 3600)) or 0
            local curEst = perHour[hodNow] or 0
            if liveAsk > 0 and livePrice > 0 then
                local formula = liveAsk * livePrice / Max(1, liveOpen)
                if formula > curEst then curEst = formula end
            end
            if obsGold > 0 then
                curEst = Max(curEst, obsGold)
                if obsGold > (perHour[hodNow] or 0) then perHour[hodNow] = obsGold end
                if obsGold > bestG then bestG, bestH = obsGold, hodNow end
            end
            local score = curEst
            if liveOpen == 0 and (liveWait + liveBounty) > 0 and livePrice > 0 then
                local burst = (liveWait + liveBounty) * livePrice
                if burst > score then score = burst end
            end

            rows[#rows + 1] = {
                place = place,
                open = liveOpen,
                waiting = liveWait,
                bounty = liveBounty,
                askedHour = liveAsk,
                price = livePrice,
                perHour = perHour,
                bestHour = bestH,
                bestGold = bestG,
                curGold = curEst,
                obsGold = obsGold,
                obsDrivers = ob and ob.drivers or 0,
                obsSecs = ob and ob.secs or 0,
                score = score,
            }
        end

        local sortKey = Spots.sort
        local function val(r)
            if sortKey == "place" then return strlower(r.place)
            elseif sortKey == "open" then return r.open
            elseif sortKey == "waiting" then return r.waiting
            elseif sortKey == "orders" then return r.askedHour
            elseif sortKey == "bestHour" then return r.bestHour or 99
            elseif sortKey == "bestGold" then return r.bestGold
            end
            return r.curGold
        end
        local asc = Spots.asc
        table.sort(rows, function(a, b)
            local va, vb = val(a), val(b)
            if va == vb then
                if a.score == b.score then return a.place < b.place end
                return a.score > b.score
            end
            if asc then return va < vb end
            return va > vb
        end)
        Spots.rows = rows
        local found = false
        for _, r in ipairs(rows) do if r.place == Spots.sel then found = true break end end
        if not found then Spots.sel = rows[1] and rows[1].place or nil end
        local selRow
        for _, r in ipairs(rows) do if r.place == Spots.sel then selRow = r break end end
        Spots.selRow = selRow
    end

    local spotsPage, spotsTitle, spotsGrid, spotsGraphLbl, spotsGraph, spotsGoldTop, spotsGoldChart, spotsGoldLbl, goldNote

    do
        local p = NewPage("Spots")
        spotsPage = p
        spotsTitle = NewLabel(p, "", TC.gold[1], TC.gold[2], TC.gold[3], FONT_SMALL)
        spotsTitle:SetPoint("TOPLEFT", p, "TOPLEFT", 14, -2)
        Tip(spotsTitle, "Best spots", "Gold/h = observed tracked-driver gold per hour at the place (from completed summons / tracked online time), or demand/h x fare / open drivers when there is no tracked data yet. Click a column header to sort; click a row to draw its 24h gold/hour curve below.")
        spotsGrid = MakeGrid(p, SPOT_COLS, 5, nil, function(key)
            Spots.sel = key
            Spots.lastRefresh = 0
        end)
        AddHeader(spotsGrid, function(key)
            if Spots.sort == key then Spots.asc = not Spots.asc else
                Spots.sort = key
                Spots.asc = (key == "place")
            end
            Spots.lastRefresh = 0
        end)
        spotsGraphLbl = NewLabel(p, "", TC.gold[1], TC.gold[2], TC.gold[3], FONT_SMALL)
        spotsGraphLbl:SetPoint("TOPLEFT", p, "TOPLEFT", 14, -150)
        spotsGraph = MakeChart(p, 160, 620, { fmt = "coin", name = "Est gold/hr", color = TC.accent })
        spotsGoldTop = NewLabel(p, "", TC.white[1], TC.white[2], TC.white[3], FONT_SMALL)
        spotsGoldTop:SetPoint("TOPLEFT", p, "TOPLEFT", 14, -328)
        Tip(spotsGoldTop, "Your gold", "Your current gold, today's net change, and Wuber's lifetime / session / today drive totals.")
        spotsGoldLbl = NewLabel(p, "", TC.gold[1], TC.gold[2], TC.gold[3], FONT_SMALL)
        spotsGoldLbl:SetPoint("TOPLEFT", p, "TOPLEFT", 14, -350)
        spotsGoldChart = MakeChart(p, 120, 620, { fmt = "coin", name = "Your gold", color = TC.green })
        goldNote = NewLabel(p, "gold curve = net change per day (last 14 days) from your money snapshots; hover any point for details", TC.off[1], TC.off[2], TC.off[3], FONT_SMALL)
        goldNote:SetPoint("TOPLEFT", p, "TOPLEFT", 14, -470)
        Tip(goldNote, "Your gold", "Daily net change of your own gold, built from money snapshots (PLAYER_MONEY + every 60s). Hover points on the chart for the day range.")

        p.layout = function(w, h)
            local inner = math.max(200, floor(w - 28))
            spotsTitle:SetWidth(inner)
            spotsGrid:Layout(14, -22, inner, 5)
            local lblY = spotsGrid.bottomY - 6
            spotsGraphLbl:ClearAllPoints(); spotsGraphLbl:SetPoint("TOPLEFT", p, "TOPLEFT", 14, lblY); spotsGraphLbl:SetWidth(inner)
            local c1Y = lblY - 22
            local total = math.max(200, h + c1Y - 68)
            local h1 = math.max(100, floor(total * 0.57))
            local h2 = math.max(90, total - h1)
            spotsGraph:ClearAllPoints(); spotsGraph:SetPoint("TOPLEFT", p, "TOPLEFT", 14, c1Y)
            spotsGraph:Resize(inner, h1)
            local y2 = c1Y - h1 - 8
            spotsGoldTop:ClearAllPoints(); spotsGoldTop:SetPoint("TOPLEFT", p, "TOPLEFT", 14, y2); spotsGoldTop:SetWidth(inner)
            local gy = y2 - 18 - 2
            spotsGoldLbl:ClearAllPoints(); spotsGoldLbl:SetPoint("TOPLEFT", p, "TOPLEFT", 14, gy); spotsGoldLbl:SetWidth(inner)
            local c2Y = gy - 20
            spotsGoldChart:ClearAllPoints(); spotsGoldChart:SetPoint("TOPLEFT", p, "TOPLEFT", 14, c2Y)
            spotsGoldChart:Resize(inner, h2)
            local noteY = c2Y - h2 - 4
            goldNote:ClearAllPoints(); goldNote:SetPoint("TOPLEFT", p, "TOPLEFT", 14, noteY); goldNote:SetWidth(inner)
        end
        Spots.Refresh = function()
            if not spotsPage or not spotsPage:IsShown() then return end
            local t = GetTime()
            if Spots.lastRefresh and t - Spots.lastRefresh < 1.5 then return end
            Spots.lastRefresh = t
            Spots.Build()

            spotsTitle.fs:SetText("BEST SPOTS  (gold/h = observed tracked-driver rate, else demand/h x fare / drivers; click header, row for 24h curve)")

            for i, c in ipairs(SPOT_COLS) do
                local h = spotsGrid.headers[i]
                local active = Spots.sort == c.key
                h.fs:SetText(c.label .. (active and (Spots.asc and " ^" or " v") or ""))
                h.fs:SetTextColor(active and TC.gold[1] or TC.muted[1], active and TC.gold[2] or TC.muted[2], active and TC.gold[3] or TC.muted[3])
            end

            local used = 0
            for i = 1, #Spots.rows do
                local e = Spots.rows[i]
                local row = GridRow(spotsGrid, i)
                row.value = e.place
                row:SetPoint("TOPLEFT", spotsGrid.child, "TOPLEFT", 0, -(i - 1) * GRID_ROW_H)
                local sel = Spots.sel == e.place
                row.fs[1]:SetText((sel and "|cffF9C53E> " or "") .. e.place)
                row.fs[2]:SetText(tostring(e.open or 0))
                row.fs[3]:SetText(tostring(e.waiting or 0))
                row.fs[4]:SetText(tostring(e.askedHour or 0))
                row.fs[5]:SetText(e.bestHour and string.format("%02d:00", e.bestHour) or "-")
                row.fs[6]:SetText((e.bestGold or 0) > 0 and fmtCoin(e.bestGold) or "-")
                row.fs[7]:SetText((e.curGold or 0) > 0 and fmtCoin(e.curGold) or "-")
                row:Show()
                used = i
            end
            for i = used + 1, #spotsGrid.rows do spotsGrid.rows[i]:Hide() end
            spotsGrid.child:SetHeight(Max(1, used * GRID_ROW_H))

            local selRow = Spots.selRow
            if selRow then
                local top = {}
                for h = 0, 23 do top[#top + 1] = { h = h, v = selRow.perHour[h] or 0 } end
                table.sort(top, function(a, b)
                    if a.v == b.v then return a.h < b.h end
                    return a.v > b.v
                end)
                local bestParts = {}
                for i = 1, 3 do
                    local e = top[i]
                    if e and e.v > 0 then
                        bestParts[#bestParts + 1] = string.format("%02d:00 (%s/h)", e.h, fmtCoin(e.v))
                    end
                end
                spotsGraphLbl.fs:SetFormattedText(
                    "EST GOLD/HOUR BY TIME OF DAY - %s | best: %s",
                    selRow.place, #bestParts > 0 and table.concat(bestParts, ", ") or "no hour data yet")
                local series = {}
                for h = 0, 23 do
                    local v = selRow.perHour[h] or 0
                    series[#series + 1] = {
                        v = v,
                        label = string.format("%02d", h),
                        tip = string.format("%02d:00 - %02d:00: %s/h (est)", h, h + 1, fmtCoin(v)),
                    }
                end
                DrawBars(spotsGraph, series, "Est gold/hr", "coin")
            else
                spotsGraphLbl.fs:SetText("EST GOLD/HOUR BY TIME OF DAY")
                DrawBars(spotsGraph, {}, "Est gold/hr", "coin")
            end

            -- your gold
            local tr = Live.Track()
            local m = tr and tr.money or {}
            local money = (type(GetMoney) == "function") and select(2, pcall(GetMoney)) or m.last or 0
            local dayKey = date("%Y%m%d", time())
            local d = type(m.days) == "table" and m.days[dayKey] or nil
            local todayDelta = d and ((tonumber(d.last) or 0) - (tonumber(d.first) or 0)) or 0
            local self = Live.SelfDrive()
            local parts = {}
            parts[#parts + 1] = string.format("Your gold: |cffF9C53E%s|r (today %s%s|r)",
                fmtMoney(money), todayDelta >= 0 and "|cff33E07A+" or "|cffFF5C7A", fmtMoney(todayDelta))
            if self.life then
                parts[#parts + 1] = string.format("Wuber lifetime: %s (%d rides)", fmtMoney(self.life.copper), tonumber(self.life.rides) or 0)
            end
            if self.sess then
                parts[#parts + 1] = string.format("session: %s (%d rides)", fmtMoney(self.sess.copper), tonumber(self.sess.rides) or 0)
            end
            if self.today then
                parts[#parts + 1] = string.format("today: %s (%d rides)", fmtMoney(self.today.copper), tonumber(self.today.rides) or 0)
            end
            spotsGoldTop.fs:SetText(table.concat(parts, " | "))
            spotsGoldLbl.fs:SetText("YOUR GOLD - DAILY NET CHANGE (last 14 days)")

            local gseries = {}
            local nowE = time()
            for i = 14, 1, -1 do
                local t2 = nowE - (i - 1) * 86400
                local dk = date("%Y%m%d", t2)
                local dd = type(m.days) == "table" and m.days[dk] or nil
                local delta = dd and ((tonumber(dd.last) or 0) - (tonumber(dd.first) or 0)) or 0
                gseries[#gseries + 1] = {
                    v = delta > 0 and delta or 0,
                    label = date("%d", t2),
                    tip = string.format("%s: net %s | range %s - %s",
                        date("%d %b", t2), fmtMoney(delta),
                        fmtMoney(dd and dd.lo or 0), fmtMoney(dd and dd.hi or 0)),
                }
            end
            DrawBars(spotsGoldChart, gseries, "Your gold", "coin")
        end
    end

    -- ---------------------------------------------------------- CUSTOMERS (live queue + paid history)
    -- Read-only polling of Wuber's driver queue (W.Drive.customers) and incoming requests
    -- (W.incoming). No W.Listen: Wuber's event paths stay untainted. A customer stays on
    -- the live list while he waits/is summoned; when the trade completes (state paid/done)
    -- he moves to history with the gold the driver earned, and off the live list.
    local CUST_STATUS = {
        requested = "requested", accepted = "accepted", lead = "asking",
        queued = "queued", invited = "invited", joined = "joined",
        summoning = "summoning", waiting = "summoned", arrived = "arrived",
        paid = "paid", done = "done",
    }

    local function custPlayerName()
        local p = WA.PlayerInfo and WA.PlayerInfo()
        return p and p.name or "me"
    end

    local function custPlaceOf(W, c)
        local p = c and (c.dest or c.place or c.where)
        if (type(p) ~= "string" or p == "") and type(W) == "table" and type(W.Char) == "function" then
            local ok, ch = pcall(W.Char)
            if ok and type(ch) == "table" and type(ch.dest) == "string" then p = ch.dest end
        end
        return (type(p) == "string" and p ~= "" and p) or "-"
    end

    function Live.SampleCustomers()
        local tr = Live.Track()
        if not tr then return end
        local cust = tr.cust
        local live, history = cust.live, cust.history
        local nowE = time()
        local W = WuberW()
        local me = custPlayerName()
        local seen = {}

        local function finish(key, e, status, paid, place, driver)
            live[key] = nil
            local gold = floor(tonumber(paid) or 0)
            local price = floor(tonumber(e and e.price) or 0)
            local entry = {
                at = nowE, first = e and e.first or nowE, key = key,
                name = (e and e.name) or tostring(key),
                driver = driver or (e and e.driver) or me,
                place = place or (e and e.place) or "-",
                status = status or "paid", paid = gold, price = price,
                wait = Max(0, nowE - (tonumber(e and e.first) or nowE)),
            }
            history[#history + 1] = entry
            while #history > 500 do tremove(history, 1) end
            if status == "paid" then
                Live.LinkSaleCustomer(entry.driver, entry.place, entry.name, nowE, entry.key)
            end
            -- remember the driver's earning (separate exact counter on the tracked driver)
            if status == "paid" and type(tr.drivers) == "table" and type(entry.driver) == "string" then
                local low = strlower(entry.driver)
                for _, rec in pairs(tr.drivers) do
                    if type(rec) == "table" and type(rec.name) == "string" and strlower(rec.name) == low then
                        rec.paidGold = (tonumber(rec.paidGold) or 0) + gold
                        rec.paidSummons = (tonumber(rec.paidSummons) or 0) + 1
                        rec.paidAt = nowE
                        break
                    end
                end
            end
        end

        local function touch(key, name, status, place, price, paid, driver, source, extra)
            if type(key) ~= "string" or key == "" or key == "?" then return end
            seen[key] = true
            local e = live[key]
            if not e then
                e = { key = key, first = nowE, source = source }
                live[key] = e
            end
            e.name = name or e.name or tostring(key)
            e.status = status or e.status or "requested"
            e.place = place or e.place or "-"
            e.price = tonumber(price) or e.price or 0
            e.paid = tonumber(paid) or e.paid or 0
            e.driver = driver or e.driver or me
            e.source = source or e.source or ""
            e._seen = nowE
            if extra then for k, v in pairs(extra) do e[k] = v end end
            e.changed = e.changed or nowE
        end

        if W then
            -- 1. own driver queue (the full customer lifecycle)
            local DR = type(W.Drive) == "table" and W.Drive or nil
            local customers = DR and type(DR.customers) == "table" and DR.customers or nil
            if customers then
                for key, c in pairs(customers) do
                    if type(c) == "table" and (c.name or c.key) then
                        local k = tostring(c.key or key)
                        local st = c.state or "queued"
                        local paid = tonumber(c.paid) or 0
                        local price = tonumber(c.price) or 0
                        local place = custPlaceOf(W, c)
                        local driver = type(c.caster) == "string" and c.caster ~= "" and c.caster or me
                        local doneNow = (st == "done") or (st == "paid" and not c.prepaid)
                        if doneNow then
                            seen[k] = true
                            if live[k] then
                                finish(k, live[k], "paid", paid > 0 and paid or (live[k].paid or 0) > 0 and live[k].paid or price, place, driver)
                            else
                                -- completed between polls: still record it once if not already in history
                                local dup = false
                                for i = #history, Max(1, #history - 12), -1 do
                                    local h = history[i]
                                    if type(h) == "table" and h.key == k and (nowE - (tonumber(h.at) or 0)) < 120 then dup = true break end
                                end
                                if not dup then
                                    finish(k, { name = c.name or k, price = price, first = nowE }, "paid", paid > 0 and paid or price, place, driver)
                                end
                            end
                        elseif not (live[k] and live[k]._doneAt) then
                            local status = CUST_STATUS[st] or tostring(st)
                            if st == "paid" and c.prepaid then status = "paid (prepaid)" end
                            touch(k, c.name or k, status, place, price, paid, driver, "queue", { state = st })
                        end
                    end
                end
            end

            -- 2. incoming ride requests not yet in the driver queue
            if type(W.incoming) == "table" then
                for _, r in ipairs(W.incoming) do
                    if type(r) == "table" then
                        local k = tostring(r.buyerKey or r.buyer or r.name or "?")
                        if k ~= "" and k ~= "?" and not seen[k] and not live[k] then
                            local status = (r.state == "accepted") and "accepted" or "requested"
                            touch(k, r.name or k, status, custPlaceOf(W, r), r.price, nil, me, "request")
                        end
                    end
                end
            end
        end

        -- 3. entries that vanished from Wuber without a completed trade (left, declined, expired)
        for k, e in pairs(live) do
            if type(e) == "table" and not seen[k] then
                if not e._seen then e._seen = nowE end
                if nowE - (tonumber(e._seen) or nowE) > 8 then
                    local st = e.status or "queued"
                    local outcome = (st == "invited" or st == "queued" or st == "requested" or st == "accepted" or st == "asking") and "left" or "cancelled"
                    finish(k, e, outcome, 0, e.place, e.driver)
                end
            end
        end

        -- prune customers gone for good from history (keep 30 days)
        local cut = nowE - 30 * 86400
        for i = #history, 1, -1 do
            local h = history[i]
            if type(h) ~= "table" or (tonumber(h.at) or 0) < cut then tremove(history, i) end
        end
    end

    -- Attach a customer nickname to the latest unlinked verified-sale row (same driver/place,
    -- last 15 min). Called when our own queue reports a completed ride.
    function Live.LinkSaleCustomer(driver, place, customer, nowE, ckey)
        local tr = Live.Track()
        if not tr or type(tr.trades) ~= "table" or type(customer) ~= "string" or customer == "" then return end
        nowE = nowE or time()
        local me = WA.PlayerInfo and WA.PlayerInfo()
        local own = me and type(driver) == "string" and strlower(driver) == strlower(me.name)
        local bestIdx, bestScore
        for i = #tr.trades, Max(1, #tr.trades - 80), -1 do
            local e = tr.trades[i]
            if type(e) == "table" and not e.customer and (nowE - (tonumber(e.at) or 0)) <= 900 then
                local sameDriver = type(e.name) == "string" and type(driver) == "string" and strlower(e.name) == strlower(driver)
                local samePlace = type(e.place) == "string" and type(place) == "string" and strlower(e.place) == strlower(place)
                local score = (sameDriver and 2 or 0) + (samePlace and 1 or 0)
                if (score >= 2 or (own and score >= 1)) then
                    if not bestScore or score > bestScore or ((tonumber(e.at) or 0) > (tonumber(tr.trades[bestIdx].at) or 0)) then
                        bestIdx, bestScore = i, score
                    end
                end
            end
        end
        if not bestIdx then return end
        local row = tr.trades[bestIdx]
        row.customer = customer
        row.custKey = ckey
        if type(tr.drivers) == "table" then
            for _, rec in pairs(tr.drivers) do
                if type(rec) == "table" and type(rec.trades) == "table" and type(rec.name) == "string"
                    and type(row.name) == "string" and strlower(rec.name) == strlower(row.name) then
                    for j = #rec.trades, Max(1, #rec.trades - 12), -1 do
                        local rt = rec.trades[j]
                        if type(rt) == "table" and not rt.customer and (tonumber(rt.at) or 0) == (tonumber(row.at) or 0) then
                            rt.customer = customer
                            rt.custKey = ckey
                            break
                        end
                    end
                    break
                end
            end
        end
    end

    function Live.CustomerList()
        local tr = Live.Track()
        local out = {}
        if not tr then return out end
        for _, e in pairs(tr.cust.live) do
            if type(e) == "table" then out[#out + 1] = e end
        end
        table.sort(out, function(a, b)
            local sa, sb = STATE_RANK[a.state or ""] or 9, STATE_RANK[b.state or ""] or 9
            if (a.first or 0) == (b.first or 0) then return strlower(a.name or "") < strlower(b.name or "") end
            return (a.first or 0) > (b.first or 0)
        end)
        return out
    end

    local CUST_COLS = {
        { key = "name",   label = "Customer", w = 118, tip = "Customer name from Wuber's driver queue / incoming requests." },
        { key = "driver", label = "Driver",   w = 108, tip = "Driver who is serving (or will serve) this customer." },
        { key = "place",  label = "Place",    w = 122, tip = "Location where the customer is being summoned." },
        { key = "status", label = "Status",   w = 86,  tip = "Live status: requested -> accepted -> queued -> invited -> joined -> summoning -> summoned -> arrived -> paid." },
        { key = "price",  label = "Fare",     w = 60,  tip = "Fare (price) agreed for this summon." },
        { key = "paid",   label = "Paid",     w = 72,  tip = "Paid: gold already received from this customer." },
        { key = "wait",   label = "Wait",     w = 42,  tip = "Wait: how long this customer has been waiting since the request started." },
    }
    local CUSTH_COLS = {
        { key = "name",   label = "Customer", w = 116, tip = "Customer name." },
        { key = "driver", label = "Driver",   w = 108, tip = "Driver who earned the gold for this customer." },
        { key = "place",  label = "Place",    w = 126, tip = "Where the summon took place." },
        { key = "status", label = "Status",   w = 70,  tip = "Final status: paid (credited to the driver) or cancelled/left." },
        { key = "paid",   label = "Gold",     w = 82,  tip = "Gold the driver earned from this customer (credited to driver payouts)." },
        { key = "at",     label = "When",     w = 88,  tip = "When the customer finished (date and time)." },
    }

    local Customers = { sort = "name", asc = true, lastRefresh = 0, rows = {}, hist = {}, last = {} }
    WA.Customers = Customers

    local function custStatusText(s)
        if s == "paid" or s == "done" then return "|cff33E07Apaid|r" end
        if s == "paid (prepaid)" then return "|cff33E07Apaid (prepaid)|r" end
        if s == "arrived" then return "|cff33E0CCarrived|r" end
        if s == "summoned" or s == "summoning" or s == "waiting" then return "|cffA974F5" .. s .. "|r" end
        if s == "joined" then return "|cffA974F5joined|r" end
        if s == "invited" then return "|cffF9C53Einvited|r" end
        if s == "left" or s == "cancelled" then return "|cff8B83AC" .. s .. "|r" end
        return "|cffF9C53E" .. tostring(s or "") .. "|r"
    end

    function Customers.Build()
        Live.SampleCustomers()
        local tr = Live.Track()
        local nowE = time()
        local rows = Live.CustomerList()
        local sortKey, asc = Customers.sort, Customers.asc
        local function val(e)
            if sortKey == "driver" then return strlower(e.driver or "") end
            if sortKey == "place" then return strlower(e.place or "") end
            if sortKey == "status" then return strlower(e.status or "") end
            if sortKey == "price" then return tonumber(e.price) or 0 end
            if sortKey == "paid" then return tonumber(e.paid) or 0 end
            if sortKey == "wait" then return -(tonumber(e.first) or 0) end
            return strlower(e.name or "")
        end
        table.sort(rows, function(a, b)
            local va, vb = val(a), val(b)
            if va == vb then return strlower(a.name or "") < strlower(b.name or "") end
            if asc then return va < vb end
            return va > vb
        end)
        Customers.rows = rows

        local hist = {}
        local dayKey = date("%Y%m%d", nowE)
        local todayN, todayGold, liveN = 0, 0, #rows
        local byDriver = {}
        if tr then
            for i = #tr.cust.history, 1, -1 do
                local h = tr.cust.history[i]
                if type(h) == "table" then
                    if h.status == "paid" then
                        if date("%Y%m%d", tonumber(h.at) or nowE) == dayKey then
                            todayN = todayN + 1
                            todayGold = todayGold + (tonumber(h.paid) or 0)
                        end
                        local d = byDriver[h.driver or "?"]
                        if not d then d = { n = 0, gold = 0 }; byDriver[h.driver or "?"] = d end
                        d.n = d.n + 1
                        d.gold = d.gold + (tonumber(h.paid) or 0)
                    end
                    hist[#hist + 1] = h
                end
                if #hist >= 60 then break end
            end
        end
        Customers.hist = hist
        local dparts = {}
        for dname, d in pairs(byDriver) do
            dparts[#dparts + 1] = string.format("%s %s (%d)", dname, fmtCoin(d.gold), d.n)
        end
        table.sort(dparts)
        Customers.last = { live = liveN, todayN = todayN, todayGold = todayGold, byDriver = table.concat(dparts, ", ") }
    end

    local custPage, custTop, custGrid, custInfo, custHistGrid, custNote, custTitle, custHistTitle

    do
        local p = NewPage("Customers")
        custPage = p
        custTop = NewLabel(p, "", TC.gold[1], TC.gold[2], TC.gold[3], FONT_SMALL)
        custTop:SetPoint("TOPLEFT", p, "TOPLEFT", 14, -2)
        Tip(custTop, "Customers overview", "Live customer count, paid customers today (gold + count) and driver payouts (gold + rides).")
        custTitle = NewLabel(p, "LIVE CUSTOMERS  |  status updates live; on a completed trade the customer leaves this list and stays in history below", TC.gold[1], TC.gold[2], TC.gold[3], FONT_SMALL)
        custTitle:SetPoint("TOPLEFT", p, "TOPLEFT", 14, -24)
        Tip(custTitle, "Live customers", "Customers Wuber shows to your client (your driver queue + incoming requests). Status updates live. When the trade completes the row moves to Paid / Finished History. Hover any column name for its meaning.")
        custGrid = MakeGrid(p, CUST_COLS, 6, nil, nil)
        AddHeader(custGrid, function(key)
            if Customers.sort == key then Customers.asc = not Customers.asc else
                Customers.sort = key
                Customers.asc = (key == "name" or key == "driver" or key == "place" or key == "status")
            end
            Customers.lastRefresh = 0
        end)
        custInfo = NewLabel(p, "", TC.gold[1], TC.gold[2], TC.gold[3], FONT_SMALL)
        custInfo:SetPoint("TOPLEFT", p, "TOPLEFT", 14, -186)
        custHistTitle = NewLabel(p, "PAID / FINISHED HISTORY  |  customer - driver - place - status - gold - when", TC.gold[1], TC.gold[2], TC.gold[3], FONT_SMALL)
        custHistTitle:SetPoint("TOPLEFT", p, "TOPLEFT", 14, -208)
        Tip(custHistTitle, "Paid / finished history", "Last 60 finished or cancelled customers. Paid entries credit the driver's payout total shown on the top line and on the Riders tab.")
        custHistGrid = MakeGrid(p, CUSTH_COLS, 10, nil, nil)
        AddHeader(custHistGrid, function() end)
        custNote = NewLabel(p, "history = every finished/cancelled customer with the gold his driver earned; paid entries credit driver payouts", TC.off[1], TC.off[2], TC.off[3], FONT_SMALL)
        Tip(custNote, "History", "Finished/cancelled customers with the gold the driver earned. Paid entries are credited to the driver's payout summary.")

        p.layout = function(w, h)
            local inner = math.max(200, floor(w - 28))
            custTop:SetWidth(inner); custTitle:SetWidth(inner)
            custGrid:Layout(14, -44, inner, 6)
            local infoY = custGrid.bottomY - 6
            custInfo:ClearAllPoints(); custInfo:SetPoint("TOPLEFT", p, "TOPLEFT", 14, infoY); custInfo:SetWidth(inner)
            local htY = infoY - 22
            custHistTitle:ClearAllPoints(); custHistTitle:SetPoint("TOPLEFT", p, "TOPLEFT", 14, htY); custHistTitle:SetWidth(inner)
            local histY = htY - 20
            local rows = math.max(2, math.min(14, floor((h + histY - 60) / GRID_ROW_H)))
            custHistGrid:Layout(14, histY, inner, rows)
            local noteY = custHistGrid.bottomY - 6
            custNote:ClearAllPoints(); custNote:SetPoint("TOPLEFT", p, "TOPLEFT", 14, noteY); custNote:SetWidth(inner)
        end
        Customers.Refresh = function()
            if not custPage or not custPage:IsShown() then return end
            local t = GetTime()
            if Customers.lastRefresh and t - Customers.lastRefresh < 0.8 then return end
            Customers.lastRefresh = t
            Customers.Build()

            for i, c in ipairs(CUST_COLS) do
                local h = custGrid.headers[i]
                local active = Customers.sort == c.key
                h.fs:SetText(c.label .. (active and (Customers.asc and " ^" or " v") or ""))
                h.fs:SetTextColor(active and TC.gold[1] or TC.muted[1], active and TC.gold[2] or TC.muted[2], active and TC.gold[3] or TC.muted[3])
            end
            local used = 0
            local nowE = time()
            for i = 1, #Customers.rows do
                local e = Customers.rows[i]
                local row = GridRow(custGrid, i)
                row.value = e.key
                row:SetPoint("TOPLEFT", custGrid.child, "TOPLEFT", 0, -(i - 1) * GRID_ROW_H)
                row.fs[1]:SetText(e.name or "?")
                row.fs[2]:SetText(e.driver or "-")
                row.fs[3]:SetText(e.place or "-")
                row.fs[4]:SetText(custStatusText(e.status))
                row.fs[5]:SetText(fmtCoin(e.price))
                row.fs[6]:SetText((tonumber(e.paid) or 0) > 0 and fmtCoin(e.paid) or "-")
                row.fs[7]:SetText(Live.FmtDur(Max(0, nowE - (tonumber(e.first) or nowE))))
                row:Show()
                used = i
            end
            for i = used + 1, #custGrid.rows do custGrid.rows[i]:Hide() end
            custGrid.child:SetHeight(Max(1, used * GRID_ROW_H))

            local L = Customers.last or {}
            custTop.fs:SetFormattedText(
                "Live customers: |cffF9C53E%d|r | paid today: |cff33E07A%s|r (%d rides) | driver payouts: %s",
                L.live or 0, fmtCoin(L.todayGold), L.todayN or 0,
                (L.byDriver and L.byDriver ~= "" and L.byDriver) or "none yet")
            custInfo.fs:SetFormattedText("HISTORY - last %d customers (paid, left, cancelled)", #Customers.hist)

            local usedH = 0
            for i = 1, #Customers.hist do
                local h = Customers.hist[i]
                local row = GridRow(custHistGrid, i)
                row:SetPoint("TOPLEFT", custHistGrid.child, "TOPLEFT", 0, -(i - 1) * GRID_ROW_H)
                row.fs[1]:SetText(h.name or "?")
                row.fs[2]:SetText(h.driver or "-")
                row.fs[3]:SetText(h.place or "-")
                row.fs[4]:SetText(custStatusText(h.status))
                row.fs[5]:SetText((tonumber(h.paid) or 0) > 0 and fmtCoin(h.paid) or "-")
                row.fs[6]:SetText(date("%d %b %H:%M", tonumber(h.at) or time()))
                row:Show()
                usedH = i
            end
            for i = usedH + 1, #custHistGrid.rows do custHistGrid.rows[i]:Hide() end
            custHistGrid.child:SetHeight(Max(1, usedH * GRID_ROW_H))
        end

        function Customers.Print()
            Customers.Build()
            local L = Customers.last or {}
            WA.Print(string.format("live customers: %d | paid today: %s (%d)", L.live or 0, fmtCoin(L.todayGold), L.todayN or 0))
            for i = 1, Min(12, #Customers.rows) do
                local e = Customers.rows[i]
                WA.Print(string.format("  %-16s -> %-12s @ %-18s %-10s fare %s paid %s wait %s",
                    e.name or "?", e.driver or "-", e.place or "-", e.status or "?",
                    fmtCoin(e.price), (tonumber(e.paid) or 0) > 0 and fmtCoin(e.paid) or "-",
                    Live.FmtDur(Max(0, time() - (tonumber(e.first) or time())))))
            end
            if #Customers.rows == 0 then
                WA.Print("  none live (live tracking reads Wuber's own driver queue - open Wuber drive mode to see customers)")
            end
            if (L.byDriver or "") ~= "" then WA.Print("  driver payouts: " .. L.byDriver) end
        end
    end

    -- ---------------------------------------------------------- RIDERS (per-driver summons/hour + best locations)
    local RIDER_COLS = {
        { key = "name",  label = "Rider",   w = 112, tip = "Rider (driver) name. Click a row to draw his last-12-hours summons chart." },
        { key = "loc",   label = "Location", w = 126, tip = "Current location of the rider." },
        { key = "st",    label = "St",      w = 40,  tip = "State: open (violet), busy (gold), paused (grey), off = offline." },
        { key = "sumH",  label = "S/h",     w = 42,  tip = "S/h = completed summons by this rider in the current hour (Wuber verified rank + seat-cycle union)." },
        { key = "goldH", label = "G/h",     w = 76,  tip = "G/h = estimated gold from completed summons in the current hour (fare seen at completion)." },
        { key = "avgS",  label = "Avg S/h", w = 50,  tip = "Avg S/h = total completed summons / tracked online hours (14-day tracked data)." },
        { key = "avgG",  label = "Avg G/h", w = 76,  tip = "Avg G/h = total estimated gold / tracked online hours (14-day tracked data)." },
        { key = "peak",  label = "Peak",    w = 48,  tip = "Peak = best hour: most summons this rider made in a single tracked hour." },
        { key = "sold",  label = "Sold",    w = 44,  tip = "Sold = Wuber's verified summons count for this rider (the 'N verified summons' in Wuber's tooltip). Each increase = one rider who asked through Wuber and arrived by this rider's summon; logged with the zone and fare at that moment." },
    }
    local RLOC_COLS = {
        { key = "place",  label = "Location",      w = 176, tip = "Location / destination." },
        { key = "drivers",label = "Drv",           w = 40,  tip = "Drv = number of drivers currently open or busy at this location." },
        { key = "orders", label = "Ask/h",         w = 44,  tip = "Ask/h = summon requests heard at this location in the last hour." },
        { key = "fare",   label = "Fare",          w = 62,  tip = "Fare = current fare (price) at this location." },
        { key = "sumH",   label = "Sum/h",         w = 48,  tip = "Sum/h = observed summons per hour from tracked riders here (this hour or last-12h average)." },
        { key = "goldH",  label = "Gold/h",        w = 84,  tip = "Gold/h = observed tracked-rider payouts here this hour (or avg of last 12h)." },
        { key = "est",    label = "Est g/h/driver",w = 96,  tip = "Est g/h/driver = estimated gold per hour per driver = demand x fare / drivers (Spots formula)." },
        { key = "best",   label = "Best hr",       w = 56,  tip = "Best hr = hour of day (00:00-23:00) with the highest estimated gold per hour here." },
    }

    local Riders = { sort = "goldH", asc = false, sel = nil, lastRefresh = 0, rows = {}, locs = {}, best = nil }
    WA.Riders = Riders

    function Riders.Build()
        if not (WA.Spots and WA.Spots.rows and #WA.Spots.rows > 0) and WA.Spots and WA.Spots.Build then
            Spots.Build()
        elseif WA.Spots and WA.Spots.Build then
            Spots.Build()
        end
        Crew.Build()
        local tr = Live.Track()
        local hourNow = floor(time() / 3600)
        local rows = {}
        local paidByDriver = {}
        if tr then
            for _, h in ipairs(tr.cust.history) do
                if type(h) == "table" and h.status == "paid" and type(h.driver) == "string" then
                    local d = paidByDriver[strlower(h.driver)]
                    if not d then d = { n = 0, gold = 0 }; paidByDriver[strlower(h.driver)] = d end
                    d.n = d.n + 1
                    d.gold = d.gold + (tonumber(h.paid) or 0)
                end
            end
        end
        for _, c in ipairs(Crew.rows) do
            local rec = c.rec or {}
            local hb = type(rec.hours) == "table" and rec.hours[hourNow] or nil
            local hbPrev = type(rec.hours) == "table" and rec.hours[hourNow - 1] or nil
            local upH = Max((tonumber(c.totalSecs) or 0) / 3600, 0.01)
            local activeH, peak = 0, 0
            if type(rec.hours) == "table" then
                for _, b in pairs(rec.hours) do
                    if type(b) == "table" then
                        activeH = activeH + 1
                        local s = tonumber(b.summons) or 0
                        if s > peak then peak = s end
                    end
                end
            end
            local avgS = (c.totalSecs or 0) > 0 and ((tonumber(c.totalSummons) or 0) / upH)
                or (activeH > 0 and ((tonumber(c.totalSummons) or 0) / activeH) or 0)
            local avgG = (c.totalSecs or 0) > 0 and ((tonumber(c.totalGold) or 0) / upH)
                or (activeH > 0 and ((tonumber(c.totalGold) or 0) / activeH) or 0)
            local pd = paidByDriver[strlower(c.name or "")]
            rows[#rows + 1] = {
                key = c.key, name = c.name, dest = c.dest, state = c.state,
                online = c.online, price = c.price, sumH = hb and (tonumber(hb.summons) or 0) or 0,
                goldH = hb and (tonumber(hb.gold) or 0) or 0,
                prevS = hbPrev and (tonumber(hbPrev.summons) or 0) or 0,
                avgS = avgS, avgG = avgG, peak = peak,
                sold = tonumber(rec.verifiedLast) or tonumber(rec.rank) or 0,
                soldLogged = tonumber(rec.tradeCount) or 0,
                tradeGold = tonumber(rec.tradeGold) or 0,
                tradeLast = type(rec.trades) == "table" and rec.trades[#rec.trades] or nil,
                paidGold = pd and pd.gold or 0, paidN = pd and pd.n or 0,
            }
        end
        local sortKey, asc = Riders.sort, Riders.asc
        local function val(r)
            if sortKey == "name" then return strlower(r.name or "") end
            if sortKey == "loc" then return strlower(r.dest or "") end
            if sortKey == "st" then return STATE_RANK[r.state] or 9 end
            if sortKey == "sumH" then return r.sumH end
            if sortKey == "avgS" then return r.avgS end
            if sortKey == "avgG" then return r.avgG end
            if sortKey == "peak" then return r.peak end
            if sortKey == "sold" then return r.sold end
            return r.goldH
        end
        table.sort(rows, function(a, b)
            local va, vb = val(a), val(b)
            if va == vb then return strlower(a.name or "") < strlower(b.name or "") end
            if asc then return va < vb end
            return va > vb
        end)
        Riders.rows = rows
        local found = false
        for _, r in ipairs(rows) do if r.key == Riders.sel then found = true break end end
        if not found then
            Riders.sel = nil
            for _, r in ipairs(rows) do if r.online then Riders.sel = r.key break end end
            if not Riders.sel and rows[1] then Riders.sel = rows[1].key end
        end
        local selRow
        for _, r in ipairs(rows) do if r.key == Riders.sel then selRow = r break end end
        Riders.selRow = selRow

        -- location overview: observed summons/gold from tracked riders + estimate per driver
        local locs = {}
        local liveByPlace = {}
        for _, lp in ipairs(Live.places or {}) do liveByPlace[lp.place] = lp end
        local ph = tr and type(tr.placeHour) == "table" and tr.placeHour or {}
        local spotByPlace = {}
        for _, sr in ipairs((WA.Spots and WA.Spots.rows) or {}) do spotByPlace[sr.place] = sr end
        local names, seenP = {}, {}
        for place in pairs(spotByPlace) do if not seenP[place] then seenP[place] = true; names[#names + 1] = place end end
        for place in pairs(ph) do if not seenP[place] then seenP[place] = true; names[#names + 1] = place end end
        for place in pairs(liveByPlace) do if not seenP[place] then seenP[place] = true; names[#names + 1] = place end end
        for _, place in ipairs(names) do
            local pp = ph[place]
            local curS, curG, h12S, h12G, h12N = 0, 0, 0, 0, 0
            if type(pp) == "table" then
                local cb = pp[hourNow]
                if type(cb) == "table" then
                    curS = tonumber(cb.summons) or 0
                    curG = tonumber(cb.gold) or 0
                end
                for hk, b in pairs(pp) do
                    if type(hk) == "number" and hk > hourNow - 12 and hk <= hourNow and type(b) == "table" then
                        h12S = h12S + (tonumber(b.summons) or 0)
                        h12G = h12G + (tonumber(b.gold) or 0)
                        h12N = h12N + 1
                    end
                end
            end
            local sr = spotByPlace[place]
            local lp = liveByPlace[place] or {}
            local openN = (tonumber(lp.open) or 0) + (tonumber(lp.busy) or 0)
            local avgS = h12N > 0 and (h12S / h12N) or 0
            local avgG = h12N > 0 and (h12G / h12N) or 0
            local est = sr and (tonumber(sr.curGold) or 0) or 0
            local driversN = Max(1, openN)
            if est <= 0 and (curG > 0 or avgG > 0) and openN > 0 then est = (curG > 0 and curG or avgG) / openN end
            locs[#locs + 1] = {
                place = place, drivers = openN, orders = sr and sr.askedHour or (tonumber(lp.askedHour) or 0),
                fare = (sr and tonumber(sr.price)) or (tonumber(lp.mid) or tonumber(lp.lo)) or 0,
                sumH = curS > 0 and curS or avgS, goldH = curG > 0 and curG or avgG,
                curS = curS, curG = curG, est = est, best = sr and sr.bestHour or nil,
                score = sr and (tonumber(sr.score) or 0) or 0,
            }
        end
        table.sort(locs, function(a, b)
            if a.est == b.est then return (a.goldH or 0) > (b.goldH or 0) end
            return (a.est or 0) > (b.est or 0)
        end)
        Riders.locs = locs
        Riders.best = locs[1] and locs[1].place or nil
    end

    local ridersPage, ridersTop, ridersRec, ridersGrid, ridersInfo, ridersGraphLbl, ridersGraph,
          ridersLocTitle, ridersLocGrid, ridersNote, ridersTitle

    do
        local p = NewPage("Riders")
        ridersPage = p
        ridersTop = NewLabel(p, "", TC.gold[1], TC.gold[2], TC.gold[3], FONT_SMALL)
        ridersTop:SetPoint("TOPLEFT", p, "TOPLEFT", 14, -2)
        Tip(ridersTop, "Best spot now / top rider", "Recommended location right now (estimated gold/h per driver, drivers, ask/h, fare) and the top rider this hour.")
        ridersRec = NewLabel(p, "", TC.white[1], TC.white[2], TC.white[3], FONT_SMALL)
        ridersRec:SetPoint("TOPLEFT", p, "TOPLEFT", 14, -22)
        Tip(ridersRec, "Riders overview", "Tracked riders, how many are online, locations with data and exact paid rides seen via Customers.")
        ridersTitle = NewLabel(p, "RIDERS  |  S/h + G/h = this hour  |  Avg = per hour online  |  Peak = best hour  |  Sold = Wuber verified summons  |  click a row for the hourly chart", TC.gold[1], TC.gold[2], TC.gold[3], FONT_SMALL)
        ridersTitle:SetPoint("TOPLEFT", p, "TOPLEFT", 14, -42)
        Tip(ridersTitle, "Riders", "Per-rider summons and gold this hour, averages per hour online, and peak hour. Click a row to draw that rider's last-12-hours summons chart. Hover short column names for definitions.")
        ridersGrid = MakeGrid(p, RIDER_COLS, 6, nil, function(key)
            Riders.sel = key
            Riders.lastRefresh = 0
        end)
        AddHeader(ridersGrid, function(key)
            if Riders.sort == key then Riders.asc = not Riders.asc else
                Riders.sort = key
                Riders.asc = (key == "name" or key == "loc" or key == "st")
            end
            Riders.lastRefresh = 0
        end)
        ridersInfo = NewLabel(p, "", TC.white[1], TC.white[2], TC.white[3], FONT_SMALL)
        ridersInfo:SetPoint("TOPLEFT", p, "TOPLEFT", 14, -196)
        ridersGraphLbl = NewLabel(p, "", TC.gold[1], TC.gold[2], TC.gold[3], FONT_SMALL)
        ridersGraphLbl:SetPoint("TOPLEFT", p, "TOPLEFT", 14, -218)
        ridersGraph = MakeChart(p, 160, 620, { fmt = "int", name = "Summons", color = TC.accent })
        ridersLocTitle = NewLabel(p, "", TC.gold[1], TC.gold[2], TC.gold[3], FONT_SMALL)
        ridersLocTitle:SetPoint("TOPLEFT", p, "TOPLEFT", 14, -374)
        Tip(ridersLocTitle, "Locations overview", "What riders are making per location and the best spot right now. Click a location row to select it on the Spots tab. Hover short column names for definitions.")
        ridersLocGrid = MakeGrid(p, RLOC_COLS, 4, nil, function(key)
            if WA.Spots then WA.Spots.sel = key; WA.Spots.lastRefresh = 0 end
        end)
        AddHeader(ridersLocGrid, function() end)
        ridersNote = NewLabel(p, "Gold/h = observed tracked-rider payouts this hour (or avg of last 12h)  |  Est g/h/driver = demand x fare / drivers (Spots formula)", TC.off[1], TC.off[2], TC.off[3], FONT_SMALL)
        Tip(ridersNote, "Locations overview", "Gold/h = observed tracked-rider payouts this hour (or average of the last 12 hours). Est g/h/driver uses the Spots formula: demand x fare / drivers.")

        p.layout = function(w, h)
            local inner = math.max(200, floor(w - 28))
            ridersTop:SetWidth(inner); ridersRec:SetWidth(inner); ridersTitle:SetWidth(inner)
            ridersGrid:Layout(14, -62, inner, 6)
            local infoY = ridersGrid.bottomY - 6
            ridersInfo:ClearAllPoints(); ridersInfo:SetPoint("TOPLEFT", p, "TOPLEFT", 14, infoY); ridersInfo:SetWidth(inner)
            local glY = infoY - 22
            ridersGraphLbl:ClearAllPoints(); ridersGraphLbl:SetPoint("TOPLEFT", p, "TOPLEFT", 14, glY); ridersGraphLbl:SetWidth(inner)
            local chartY = glY - 22
            local noteY = -h + 4
            ridersNote:ClearAllPoints(); ridersNote:SetPoint("TOPLEFT", p, "TOPLEFT", 14, noteY); ridersNote:SetWidth(inner)
            local locGridBottom = noteY + 16 + 6
            local locGridY = locGridBottom + 92
            local locTitleY = locGridY + 20
            ridersLocTitle:ClearAllPoints(); ridersLocTitle:SetPoint("TOPLEFT", p, "TOPLEFT", 14, locTitleY); ridersLocTitle:SetWidth(inner)
            ridersLocGrid:Layout(14, locGridY, inner, 4)
            local chartH = math.max(100, h + chartY - 164)
            ridersGraph:ClearAllPoints(); ridersGraph:SetPoint("TOPLEFT", p, "TOPLEFT", 14, chartY)
            ridersGraph:Resize(inner, chartH)
        end
        Riders.Refresh = function()
            if not ridersPage or not ridersPage:IsShown() then return end
            local t = GetTime()
            if Riders.lastRefresh and t - Riders.lastRefresh < 1.5 then return end
            Riders.lastRefresh = t
            Riders.Build()

            local best = nil
            for _, l in ipairs(Riders.rows) do
                if l.online and (not best or l.goldH > (best.goldH or 0)) then best = l end
            end
            local parts = {}
            if Riders.best then
                local b
                for _, l in ipairs(Riders.locs) do if l.place == Riders.best then b = l break end end
                if b then
                    parts[#parts + 1] = string.format("BEST SPOT NOW: |cffF9C53E%s|r (est %s/h per driver, %d drivers, ask/h %d, fare %s)",
                        b.place, fmtCoin(b.est), b.drivers or 0, b.orders or 0, fmtCoin(b.fare))
                end
            end
            if best then
                parts[#parts + 1] = string.format("top rider this hr: |cff33E07A%s|r @ %s (%d sum, %s)",
                    best.name, best.dest or "?", best.sumH or 0, fmtCoin(best.goldH))
            end
            ridersTop.fs:SetText(#parts > 0 and table.concat(parts, "  |  ") or "No rider data yet - leave the client online while Wuber runs.")
            ridersRec.fs:SetFormattedText("Tracked riders: %d | online: %d | locations with data: %d | exact paid via customers: %d rides",
                #Riders.rows, (function() local n=0 for _,r in ipairs(Riders.rows) do if r.online then n=n+1 end end return n end)(),
                #Riders.locs, (function() local n=0 for _,r in ipairs(Riders.rows) do n=n+(r.paidN or 0) end return n end)())

            for i, c in ipairs(RIDER_COLS) do
                local h = ridersGrid.headers[i]
                local active = Riders.sort == c.key
                h.fs:SetText(c.label .. (active and (Riders.asc and " ^" or " v") or ""))
                h.fs:SetTextColor(active and TC.gold[1] or TC.muted[1], active and TC.gold[2] or TC.muted[2], active and TC.gold[3] or TC.muted[3])
            end
            local used = 0
            for i = 1, #Riders.rows do
                local e = Riders.rows[i]
                local row = GridRow(ridersGrid, i)
                row.value = e.key
                row:SetPoint("TOPLEFT", ridersGrid.child, "TOPLEFT", 0, -(i - 1) * GRID_ROW_H)
                local sel = Riders.sel == e.key
                row.fs[1]:SetText((sel and "|cffF9C53E> " or "") .. e.name)
                row.fs[2]:SetText(e.dest or "-")
                row.fs[3]:SetText(e.online and stateText(e.state) or "|cff6F6990off|r")
                row.fs[4]:SetText((e.sumH or 0) > 0 and tostring(e.sumH) or "-")
                row.fs[5]:SetText((e.goldH or 0) > 0 and fmtCoin(e.goldH) or "-")
                row.fs[6]:SetText(string.format("%.1f", e.avgS or 0))
                row.fs[7]:SetText((e.avgG or 0) > 0 and fmtCoin(e.avgG) or "-")
                row.fs[8]:SetText((e.peak or 0) > 0 and tostring(e.peak) or "-")
                row.fs[9]:SetText((e.sold or 0) > 0 and tostring(e.sold) or "-")
                row:Show()
                used = i
            end
            for i = used + 1, #ridersGrid.rows do ridersGrid.rows[i]:Hide() end
            ridersGrid.child:SetHeight(Max(1, used * GRID_ROW_H))

            local selRow = Riders.selRow
            if selRow then
                local lt = selRow.tradeLast
                local lastTxt = lt and string.format("last verified sale %s %s (%s ago)",
                    lt.place or lt.to or "?", fmtCoin(lt.copper or lt.price or 0), FmtDur(Max(0, time() - (lt.at or time())))) or "no verified sales logged yet"
                ridersInfo.fs:SetFormattedText(
                    "%s @ %s: this hour %d sum / %s | paid: %s (%d) | sold %d verified (%d logged, %s) | %s | avg %.1f sum/h, %s/h",
                    selRow.name, selRow.dest or "?", selRow.sumH or 0, fmtCoin(selRow.goldH),
                    fmtCoin(selRow.paidGold or 0), selRow.paidN or 0,
                    selRow.sold or 0, selRow.soldLogged or 0, fmtCoin(selRow.tradeGold or 0), lastTxt,
                    selRow.avgS or 0, fmtCoin(selRow.avgG or 0))
                ridersGraphLbl.fs:SetFormattedText("SUMMONS PER HOUR - LAST 12 HOURS - %s", selRow.name)
                local series = {}
                local nowH = floor(time() / 3600)
                local rec = selRow.key and Live.Track().drivers[selRow.key] or nil
                for i = 12, 1, -1 do
                    local hk = nowH - (i - 1)
                    local b = rec and type(rec.hours) == "table" and rec.hours[hk] or nil
                    local s = b and (tonumber(b.summons) or 0) or 0
                    local g = b and (tonumber(b.gold) or 0) or 0
                    series[#series + 1] = {
                        v = s, label = date("%H", hk * 3600),
                        tip = string.format("%s: %d summons, %s (est)", date("%H:00", hk * 3600), s, fmtCoin(g)),
                    }
                end
                DrawBars(ridersGraph, series, "Summons", "int")
            else
                ridersInfo.fs:SetText("No riders tracked yet - Wuber beacons are sampled every 5s.")
                ridersGraphLbl.fs:SetText("SUMMONS PER HOUR - LAST 12 HOURS")
                DrawBars(ridersGraph, {}, "Summons", "int")
            end

            ridersLocTitle.fs:SetText("LOCATIONS OVERVIEW  (what riders are making, best spot = " .. (Riders.best or "-") .. ")")
            local usedL = 0
            for i = 1, #Riders.locs do
                local e = Riders.locs[i]
                local row = GridRow(ridersLocGrid, i)
                row.value = e.place
                row:SetPoint("TOPLEFT", ridersLocGrid.child, "TOPLEFT", 0, -(i - 1) * GRID_ROW_H)
                local sel = Riders.best == e.place
                row.fs[1]:SetText((sel and "|cffF9C53E* " or "") .. e.place)
                row.fs[2]:SetText(tostring(e.drivers or 0))
                row.fs[3]:SetText(tostring(e.orders or 0))
                row.fs[4]:SetText(fmtCoin(e.fare))
                row.fs[5]:SetText(string.format("%.1f", e.sumH or 0))
                row.fs[6]:SetText((e.goldH or 0) > 0 and fmtCoin(e.goldH) or "-")
                row.fs[7]:SetText((e.est or 0) > 0 and fmtCoin(e.est) or "-")
                row.fs[8]:SetText(e.best and string.format("%02d:00", e.best) or "-")
                row:Show()
                usedL = i
            end
            for i = usedL + 1, #ridersLocGrid.rows do ridersLocGrid.rows[i]:Hide() end
            ridersLocGrid.child:SetHeight(Max(1, usedL * GRID_ROW_H))
        end

        function Riders.Print()
            Riders.Build()
            WA.Print(string.format("recommended location: %s | tracked riders: %d",
                Riders.best or "-", #Riders.rows))
            for i = 1, Min(10, #Riders.rows) do
                local e = Riders.rows[i]
                WA.Print(string.format("  %-16s @ %-18s %-8s | this hr %d sum %s | avg %.1f sum/h %s/h | peak %d/h | sold %d",
                    e.name or "?", e.dest or "-", e.online and (e.state or "?") or "offline",
                    e.sumH or 0, fmtCoin(e.goldH), e.avgS or 0, fmtCoin(e.avgG), e.peak or 0, e.sold or 0))
            end
            if #Riders.locs > 0 then
                WA.Print("  locations:")
                for i = 1, Min(8, #Riders.locs) do
                    local e = Riders.locs[i]
                    WA.Print(string.format("    %-22s drv %d | ask/h %d | fare %s | sum/h %.1f | gold/h %s | est %s/h/driver",
                        e.place, e.drivers or 0, e.orders or 0, fmtCoin(e.fare), e.sumH or 0, fmtCoin(e.goldH), fmtCoin(e.est)))
                end
            end
        end
    end

    -- ---------------------------------------------------------- VERIFIED SUMMONS LOG (one row per verified sale)
    -- All state lives on WA.Verified to stay under Lua's 200-locals-per-chunk limit.
    WA.Verified = { sort = "at", asc = false, rows = {}, lastRefresh = 0, last = {}, cols = {
        { key = "at",       label = "When",     w = 108, tip = "When Wuber's verified-summon counter increased (sampled every few seconds, so timestamp is accurate to the poll interval)." },
        { key = "driver",   label = "Driver",   w = 116, tip = "Driver who completed the verified summon." },
        { key = "customer", label = "Customer", w = 122, tip = "Customer nickname. Wuber only shows rider names to the driver's own client, so your own verified sales show the nickname and other drivers' rows show '-' (their names are never broadcast)." },
        { key = "place",    label = "Place",    w = 136, tip = "Location / destination the driver was offering when this verified summon was counted." },
        { key = "fare",     label = "Fare",     w = 68,  tip = "Fare seen at the moment of the verified summon." },
        { key = "gold",     label = "Gold",     w = 82,  tip = "Gold earned from this verified summon (free / guild-house rides = 0)." },
        { key = "sum1h",    label = "1h",       w = 44,  tip = "1h = verified summons this same driver completed in the last 60 minutes. Click to sort so the busiest summoners right now come first." },
        { key = "rank",     label = "#",        w = 42,  tip = "Driver's verified-summon count after this sale (the 'N verified summons' from Wuber's tooltip)." },
    } }

    function WA.Verified.Build()
        local V = WA.Verified
        local tr = Live.Track()
        local rows = {}
        local totalGold, totalSales, todayN, todayGold = 0, 0, 0, 0
        local dayKey = date("%Y%m%d", time())
        local nowE = time()
        local hourCut = nowE - 3600
        local seenDriver = {}
        local lastHour = {}
        local list = tr and type(tr.trades) == "table" and tr.trades or {}
        for i = 1, #list do
            local e = list[i]
            if type(e) == "table" and e.why == "verified" then
                local at = tonumber(e.at) or 0
                local gold = tonumber(e.copper or e.price) or 0
                local name = e.name or e.driver or "?"
                local lk = strlower(name)
                if at >= hourCut and at <= nowE + 60 then lastHour[lk] = (lastHour[lk] or 0) + 1 end
                rows[#rows + 1] = {
                    at = at, driver = name, customer = e.customer,
                    place = e.place or e.to or "?",
                    fare = tonumber(e.price) or gold, gold = gold,
                    rank = tonumber(e.rank), lk = lk,
                }
                totalSales = totalSales + 1
                totalGold = totalGold + gold
                if date("%Y%m%d", at) == dayKey then todayN = todayN + 1; todayGold = todayGold + gold end
                seenDriver[lk] = true
            end
        end
        for i = 1, #rows do rows[i].sum1h = lastHour[rows[i].lk] or 0 end
        local sortKey, asc = V.sort, V.asc
        table.sort(rows, function(a, b)
            local va, vb
            if sortKey == "driver" then va, vb = strlower(a.driver), strlower(b.driver)
            elseif sortKey == "customer" then va, vb = strlower(a.customer or ""), strlower(b.customer or "")
            elseif sortKey == "place" then va, vb = strlower(a.place or ""), strlower(b.place or "")
            elseif sortKey == "fare" then va, vb = a.fare or 0, b.fare or 0
            elseif sortKey == "gold" then va, vb = a.gold or 0, b.gold or 0
            elseif sortKey == "sum1h" then va, vb = a.sum1h or 0, b.sum1h or 0
            elseif sortKey == "rank" then va, vb = a.rank or 0, b.rank or 0
            else va, vb = a.at or 0, b.at or 0 end
            if va == vb then
                if sortKey == "sum1h" then return strlower(a.driver or "") < strlower(b.driver or "") end
                return (a.at or 0) > (b.at or 0)
            end
            if asc then return va < vb end
            return va > vb
        end)
        V.rows = rows
        local driversN = 0
        for _ in pairs(seenDriver) do driversN = driversN + 1 end
        local h1 = 0
        for _, n in pairs(lastHour) do h1 = h1 + n end
        V.last = { sales = totalSales, gold = totalGold, drivers = driversN,
                   todayN = todayN, todayGold = todayGold, hour1 = h1 }
    end

    do
        local p = NewPage("Verified")
        local V = WA.Verified
        V.page = p
        V.top = NewLabel(p, "", TC.white[1], TC.white[2], TC.white[3], FONT_SMALL)
        V.top:SetPoint("TOPLEFT", p, "TOPLEFT", 14, -2)
        Tip(V.top, "Verified summons overview", "Every verified summon Wuber's counter confirmed since tracking started: total rows, today's rows/gold, total gold and number of drivers.")
        V.title = NewLabel(p, "VERIFIED SUMMONS  |  one row per verified Wuber summon  |  click a column header to sort", TC.gold[1], TC.gold[2], TC.gold[3], FONT_SMALL)
        V.title:SetPoint("TOPLEFT", p, "TOPLEFT", 14, -24)
        Tip(V.title, "Verified summons", "Each row is one increase of a driver's Wuber verified-summon counter (the 'N verified summons' in Wuber's rider tooltip). Hover any column name for its meaning.")
        V.grid = MakeGrid(p, V.cols, 12, nil, nil)
        AddHeader(V.grid, function(key)
            if V.sort == key then V.asc = not V.asc else
                V.sort = key
                V.asc = (key == "driver" or key == "customer" or key == "place")
            end
            V.lastRefresh = 0
        end)
        V.info = NewLabel(p, "", TC.white[1], TC.white[2], TC.white[3], FONT_SMALL)
        V.info:SetPoint("TOPLEFT", p, "TOPLEFT", 14, -190)
        V.note = NewLabel(p, "customer nickname = known for your own driver sales (Wuber only shows rider names to the driver); other drivers show '-' because Wuber never broadcasts their customers", TC.off[1], TC.off[2], TC.off[3], FONT_SMALL)
        Tip(V.note, "Customer nickname", "Wuber broadcasts only each driver's lifetime verified count, not per-summon records or rider names. For your own driver queue the addon pairs the increase with the arrived/paid rider's name; for other drivers the customer stays unknown ('-'). Timestamps are the moment the counter increase was sampled (every ~5s).")

        p.layout = function(w, h)
            local inner = math.max(200, floor(w - 28))
            V.top:SetWidth(inner); V.title:SetWidth(inner)
            local rows = math.max(5, math.min(30, floor((h + 44 - 78) / GRID_ROW_H)))
            V.grid:Layout(14, -44, inner, rows)
            local infoY = V.grid.bottomY - 8
            V.info:ClearAllPoints(); V.info:SetPoint("TOPLEFT", p, "TOPLEFT", 14, infoY); V.info:SetWidth(inner)
            V.note:ClearAllPoints(); V.note:SetPoint("TOPLEFT", p, "TOPLEFT", 14, infoY - 20); V.note:SetWidth(inner)
        end

        V.Refresh = function()
            local V = WA.Verified
            if not V.page or not V.page:IsShown() then return end
            local t = GetTime()
            if V.lastRefresh and t - V.lastRefresh < 1.0 then return end
            V.lastRefresh = t
            V.Build()
            for i, c in ipairs(V.cols) do
                local h = V.grid.headers[i]
                local active = V.sort == c.key
                h.fs:SetText(c.label .. (active and (V.asc and " ^" or " v") or ""))
                h.fs:SetTextColor(active and TC.gold[1] or TC.muted[1], active and TC.gold[2] or TC.muted[2], active and TC.gold[3] or TC.muted[3])
            end
            local used = 0
            for i = 1, #V.rows do
                local e = V.rows[i]
                local row = GridRow(V.grid, i)
                row:SetPoint("TOPLEFT", V.grid.child, "TOPLEFT", 0, -(i - 1) * GRID_ROW_H)
                row.fs[1]:SetText(date("%d %b %H:%M:%S", e.at or time()))
                row.fs[2]:SetText(e.driver or "?")
                row.fs[3]:SetText(e.customer or "-")
                row.fs[4]:SetText(e.place or "?")
                row.fs[5]:SetText(fmtCoin(e.fare or 0))
                row.fs[6]:SetText((e.gold or 0) > 0 and fmtCoin(e.gold) or "-")
                row.fs[7]:SetText(tostring(e.sum1h or 0))
                row.fs[8]:SetText(e.rank and tostring(e.rank) or "-")
                row:Show()
                used = i
            end
            for i = used + 1, #V.grid.rows do V.grid.rows[i]:Hide() end
            V.grid.child:SetHeight(Max(1, used * GRID_ROW_H))
            local L = V.last or {}
            V.top.fs:SetFormattedText(
                "Verified summons logged: |cffF9C53E%d|r | last 1h: |cffA974F5%d|r | today: |cff33E07A%d|r (%s) | all-time gold: %s | drivers: %d",
                L.sales or 0, L.hour1 or 0, L.todayN or 0, fmtCoin(L.todayGold or 0), fmtCoin(L.gold or 0), L.drivers or 0)
            V.info.fs:SetFormattedText("showing %d verified summon row(s), sorted by %s", #V.rows, V.sort)
        end

        function WA.Verified.Print()
            local V = WA.Verified
            V.Build()
            local L = V.last or {}
            WA.Print(string.format("verified summons: %d | today %d (%s) | all-time gold %s | drivers %d",
                L.sales or 0, L.todayN or 0, fmtCoin(L.todayGold or 0), fmtCoin(L.gold or 0), L.drivers or 0))
            for i = 1, Min(20, #V.rows) do
                local e = V.rows[i]
                WA.Print(string.format("  %s  %-14s  %-14s  %-18s  %s  1h:%d  (#%s)",
                    date("%d %b %H:%M:%S", e.at or time()), e.driver or "?", e.customer or "-",
                    e.place or "?", fmtCoin(e.gold or 0), e.sum1h or 0, tostring(e.rank or "-")))
            end
            if #V.rows == 0 then WA.Print("  no verified summons logged yet - leave the client online while Wuber runs") end
        end
    end

    -- ---------------------------------------------------------- SUMMON SIMULATOR ENGINE
    -- Sandbox model: estimates the current spot's order demand, fare and rivals from our
    -- tracked history + live Wuber data, then simulates a crew of 1-3 Warlocks with
    -- auto-summon, auto-click and sniping toggles. Nothing is cast/clicked/invited in game.
    function WA.Sim.Places()
        local S = WA.Sim
        local now = GetTime()
        if S._places and S._placesAt and (now - S._placesAt) < 4 then return S._places end
        local names, seen = {}, {}
        local function add(pl)
            if type(pl) == "string" and pl ~= "" and not seen[pl] then
                seen[pl] = true; names[#names + 1] = pl
            end
        end
        if type(Live.places) ~= "table" or #Live.places == 0 then pcall(Live.Build) end
        for _, lp in ipairs(Live.places or {}) do add(lp.place) end
        local tr = Live.Track()
        if tr then
            if type(tr.placeHour) == "table" then for pl in pairs(tr.placeHour) do add(pl) end end
            if type(tr.hod) == "table" then for pl in pairs(tr.hod) do add(pl) end end
            if type(tr.cur) == "table" and type(tr.cur.places) == "table" then
                for pl in pairs(tr.cur.places) do add(pl) end
            end
        end
        local hist = Live.Hist()
        if hist and type(hist.places) == "table" then for pl in pairs(hist.places) do add(pl) end end
        if Spots and type(Spots.rows) == "table" then
            for _, r in ipairs(Spots.rows) do add(r.place) end
        end
        if #names == 0 then
            for _, c in ipairs({ "Stormwind", "Orgrimmar", "Ironforge", "Darnassus", "Thunder Bluff", "Undercity" }) do add(c) end
        end
        table.sort(names)
        S._places, S._placesAt = names, now
        return names
    end

    function WA.Sim.Data(place)
        place = (type(place) == "string" and place ~= "") and place or (WA.Sim.place or "-")
        local tr = Live.Track()
        local hist = Live.Hist()
        local hourNow = floor(time() / 3600)
        local liveRow
        if type(Live.places) ~= "table" or #Live.places == 0 then pcall(Live.Build) end
        for _, lp in ipairs(Live.places or {}) do
            if lp.place == place then liveRow = lp break end
        end
        local cplace = (tr and type(tr.cur) == "table" and type(tr.cur.places) == "table") and tr.cur.places[place] or nil

        local demand = 0
        local hp = hist and type(hist.places) == "table" and hist.places[place] or nil
        if hp and type(hp.hours) == "table" then
            local sum, cnt = 0, 0
            for h = hourNow - 11, hourNow do
                local b = hp.hours[h]
                if type(b) == "table" then
                    sum = sum + (tonumber(b.orders) or 0)
                    cnt = cnt + 1
                end
            end
            if cnt > 0 then demand = sum / cnt end
            -- time-of-day curve: average the same clock hour over recorded days
            local hod = hourNow % 24
            local dsum, dcnt = 0, 0
            for h, b in pairs(hp.hours) do
                if type(b) == "table" and (tonumber(h) or 0) % 24 == hod then
                    dsum = dsum + (tonumber(b.orders) or 0)
                    dcnt = dcnt + 1
                end
            end
            if dcnt > 0 and dsum / dcnt > demand then demand = dsum / dcnt end
        end
        if liveRow then
            local ask = tonumber(liveRow.askedHour) or 0
            if ask > demand then demand = ask end
            local w = tonumber(liveRow.waiting) or 0
            if w > 0 and w * 4 > demand then demand = w * 4 end
            local ord24 = tonumber(liveRow.orders) or 0
            if ord24 / 24 > demand then demand = ord24 / 24 end
        end
        if cplace then
            local o = tonumber(cplace.orders) or 0
            if o > demand then demand = o end
        end
        if demand <= 0 then demand = 30 end

        local fare = 0
        if liveRow then fare = tonumber(liveRow.mid) or tonumber(liveRow.lo) or 0 end
        if fare <= 0 and cplace then fare = tonumber(cplace.price) or 0 end
        if fare <= 0 and type(tr.trades) == "table" then
            for i = #tr.trades, Max(1, #tr.trades - 120), -1 do
                local e = tr.trades[i]
                if type(e) == "table" and (e.place == place or e.to == place) and (tonumber(e.price) or 0) > 0 then
                    fare = tonumber(e.price); break
                end
            end
        end
        if fare <= 0 and liveRow then fare = tonumber(liveRow.lo) or 0 end
        if fare <= 0 then fare = 20000 end

        local rivals = 0
        if liveRow then
            rivals = Max(tonumber(liveRow.open) or 0, tonumber(liveRow.drivers) or 0)
            if rivals == 0 then rivals = tonumber(liveRow.busy) or 0 end
        end
        if rivals == 0 and cplace then
            rivals = Max(tonumber(cplace.open) or 0, tonumber(cplace.drivers) or 0)
        end
        -- live population sanity: every active rival at a place implies real order flow,
        -- even when Wuber's ask counter or our tracked history is still thin
        if rivals > 0 then
            local implied = rivals * 20
            if implied > demand then demand = implied end
        end
        -- aggressive sniper: public-chat interception + Wuber overflow riders from rivals/other
        -- spots adds a large extra demand stream, scaled by the 0-100 snipe aggression slider
        local baseDemand = demand
        local simcfg = WA.db and WA.db.sim
        local aggro = math.max(0, math.min(100, tonumber(simcfg and simcfg.snipeAggro) or 100)) / 100
        if simcfg and simcfg.snipe then
            demand = demand + Max(60, rivals * 25) * aggro
        end
        local waiting = liveRow and (tonumber(liveRow.waiting) or 0) or (cplace and tonumber(cplace.waiting) or 0)
        local bestHour
        if Spots and type(Spots.rows) == "table" then
            for _, sr in ipairs(Spots.rows) do
                if sr.place == place then bestHour = sr.bestHour; break end
            end
        end
        if bestHour == nil then bestHour = tonumber(date("%H", time())) or 0 end

        return { place = place, demand = demand, baseDemand = baseDemand, fare = fare, rivals = rivals,
                 waiting = waiting, bestHour = bestHour }
    end

    function WA.Sim.Project(cfg, data)
        cfg = cfg or WA.db.sim
        local locks = math.max(1, math.min(3, floor(tonumber(cfg.locks) or 1)))
        local clickers = math.max(0, math.min(3, floor(tonumber(cfg.clickers) or 2)))
        local clickRate = tonumber(cfg.clickRate) or 10
        local inviteDur = cfg.autoClick and math.max(1.0, 5.5 - clickRate * 0.3) or 9
        local summonDur = tonumber(cfg.summonTime) or 10
        if not cfg.autoSummon then summonDur = summonDur * 1.6 end
        local success = (cfg.autoClick and 1 or 0.75) * (cfg.autoSummon and 1 or 0.88)
        -- Wuber portal needs 2 clickers; fewer clickers makes the cast much slower/fails often
        if clickers < 2 then
            summonDur = summonDur * (clickers == 1 and 2.5 or 8)
            success = success * (clickers == 1 and 0.55 or 0.2)
        end
        local cycle = inviteDur + summonDur + 0.8
        local capacity = locks * (3600 / cycle) * success
        local rivals = math.max(0, tonumber(data.rivals) or 0)
        local aggro = math.max(0, math.min(100, tonumber(cfg.snipeAggro) or 100)) / 100
        local share
        if rivals <= 0 then share = 1
        elseif cfg.snipe then
            -- aggressive sniper: capture scales with aggression (100% at 100)
            share = math.min(1, 0.55 + 0.45 * aggro)
        else
            local weight = locks * 0.9 * (cfg.autoClick and 1.0 or 0.75)
            share = weight / (rivals + weight)
        end
        local avail = (cfg.snipe and (tonumber(data.demand) or 0)) or (tonumber(data.baseDemand) or tonumber(data.demand) or 0)
        local served = math.min(capacity, avail * share)
        return { served = served, goldH = served * (tonumber(data.fare) or 0),
                 share = share, capacity = capacity, cycle = cycle }
    end

    function WA.Sim.Event(text)
        local S = WA.Sim
        S.events = S.events or {}
        tinsert(S.events, 1, string.format("[%s] %s", WA.Sim.FmtTime(S.elapsed or 0), tostring(text)))
        while #S.events > 5 do tremove(S.events) end
    end

    function WA.Sim.RefreshPlace()
        local S = WA.Sim
        local cfg = WA.db.sim
        local list = WA.Sim.Places()
        local place = cfg.place
        local valid = false
        for _, pl in ipairs(list) do if pl == place then valid = true break end end
        if not valid and type(place) == "string" and place ~= "" then
            -- configured spot not in the cached list yet: rebuild the place list once
            S._placesAt = nil
            list = WA.Sim.Places()
            for _, pl in ipairs(list) do if pl == place then valid = true break end end
        end
        if not valid then
            if Spots and Spots.sel then
                for _, pl in ipairs(list) do if pl == Spots.sel then place = Spots.sel; break end end
            end
            local ok = false
            for _, pl in ipairs(list) do if pl == place then ok = true break end end
            if not ok then place = list[1] or "Stormwind" end
            cfg.place = place
        end
        if S.place ~= place then
            S.place = place
            if S.elapsed and S.elapsed > 0 then WA.Sim.Reset() end
        end
        S.place = place
        return place
    end

    function WA.Sim.SetPlace(place)
        if type(place) ~= "string" or place == "" then return end
        WA.db.sim.place = place
        WA.Sim.place = place
        WA.Sim.Reset()
        WA.Sim.Event("Spot: " .. place)
        WA.Sim._placesAt = nil
    end

    function WA.Sim.CyclePlace(dir)
        local list = WA.Sim.Places()
        if #list == 0 then return end
        WA.Sim.RefreshPlace()
        local cur = WA.Sim.place
        local idx = 1
        for i, pl in ipairs(list) do if pl == cur then idx = i break end end
        idx = (idx - 1 + (tonumber(dir) or 1)) % #list + 1
        WA.Sim.SetPlace(list[idx])
    end

    function WA.Sim.BestPlace()
        local list = WA.Sim.Places()
        local cfg = WA.db.sim
        local best, bestG
        for _, pl in ipairs(list) do
            local proj = WA.Sim.Project(cfg, WA.Sim.Data(pl))
            if not bestG or proj.goldH > bestG then best, bestG = pl, proj.goldH end
        end
        if best then
            WA.Sim.SetPlace(best)
            WA.Sim.Event(string.format("Best spot: %s (%s/h)", best, WA.Sim.FmtCoin(bestG or 0)))
        end
    end

    function WA.Sim.Reset()
        local S = WA.Sim
        for i = 1, 3 do S.locks[i] = { stage = 0, t = 0, dur = 0, fare = 0 } end
        S.elapsed, S.gold, S.summons, S.lost, S.snipes, S.orders = 0, 0, 0, 0, 0, 0
        S.orderAcc, S.snipeTimer, S.snipeBoostUntil, S.snipeDownUntil = 0, 4, nil, nil
        S.queue = 0
        S.sampleAt, S.sampleGold, S.smoothRate = 0, 0, nil
        S.history, S.events = {}, {}
        S.chartDirty = true
        if WA.db and WA.db.sim then WA.db.sim.running = false end
    end

    function WA.Sim.ToggleRun()
        WA.Sim.RefreshPlace()
        local cfg = WA.db.sim
        local S = WA.Sim
        cfg.running = not cfg.running
        if cfg.running then
            -- starter burst: a couple of waiting customers arrive immediately so
            -- START SIM visibly begins within the first refresh, even on quiet spots
            S.orderAcc = (S.orderAcc or 0) + math.max(1, math.min(3, floor(tonumber(cfg.locks) or 3)))
            WA.Sim.Event("Sim started at " .. tostring(S.place))
        else
            WA.Sim.Event("Sim paused")
        end
    end

    function WA.Sim.Advance(dt)
        local S = WA.Sim
        local cfg = WA.db.sim
        dt = tonumber(dt) or 0
        if dt <= 0 then return end
        local place = WA.Sim.RefreshPlace()
        local data = WA.Sim.Data(place)
        local locks = math.max(1, math.min(3, floor(tonumber(cfg.locks) or 1)))
        local clickers = math.max(0, math.min(3, floor(tonumber(cfg.clickers) or 2)))
        local summonTime = tonumber(cfg.summonTime) or 10
        local castMul = clickers < 2 and (clickers == 1 and 2.5 or 8) or 1
        local castFail = clickers < 2 and (clickers == 1 and 0.45 or 0.8) or 0
        local aggro = math.max(0, math.min(100, tonumber(cfg.snipeAggro) or 100)) / 100
        local snipeCapture = cfg.snipe and math.min(1, 0.55 + 0.45 * aggro) or nil
        local clickRate = tonumber(cfg.clickRate) or 10
        local inviteDur = cfg.autoClick and math.max(1.0, 5.5 - clickRate * 0.3) or 9
        local function StartLock(free, data)
            local L = S.locks[free]
            if not L then return end
            L.stage = 1
            L.t = 0
            L.fare = data.fare or 0
            L.dur = inviteDur
            if cfg.snipe then
                S.snipes = (S.snipes or 0) + 1
                WA.Sim.Event("SNIPE: rider grabbed instantly (#" .. S.snipes .. ")")
            end
        end

        S.elapsed = (S.elapsed or 0) + dt
        if S.snipeBoostUntil and S.elapsed >= S.snipeBoostUntil then S.snipeBoostUntil = nil end

        -- progress each Warlock lock: 1 = invite/accept, 2 = summon cast
        for i = 1, 3 do
            local L = S.locks[i]
            if not L then L = { stage = 0, t = 0, dur = 0 }; S.locks[i] = L end
            if i > locks then
                L.stage, L.t, L.dur = 0, 0, 0
            elseif L.stage > 0 then
                L.t = L.t + dt
                if L.t >= L.dur then
                    if L.stage == 1 then
                        if cfg.autoClick or math.random() >= 0.25 then
                            L.stage = 2
                            L.t = 0
                            L.dur = (cfg.autoSummon and summonTime or summonTime * 1.6) * castMul
                            if not cfg.autoClick then WA.Sim.Event("Manual click accepted invite (lock " .. i .. ")") end
                        else
                            L.stage, L.t, L.dur = 0, 0, 0
                            S.lost = (S.lost or 0) + 1
                            WA.Sim.Event("Invite declined - no auto-click (lock " .. i .. ")")
                        end
                    else
                        local failed = ((not cfg.autoSummon) and math.random() < 0.12)
                            or (castFail > 0 and math.random() < castFail)
                        if failed then
                            S.lost = (S.lost or 0) + 1
                            WA.Sim.Event("Summon failed - " .. (clickers < 2 and "not enough clickers" or "manual cast") .. " (lock " .. i .. ")")
                        else
                            S.gold = (S.gold or 0) + (tonumber(L.fare) or 0)
                            S.summons = (S.summons or 0) + 1
                            WA.Sim.Event(string.format("+%s  summon #%d (lock %d)",
                                WA.Sim.FmtCoin(L.fare or 0), S.summons, i))
                        end
                        L.stage, L.t, L.dur = 0, 0, 0
                    end
                end
            end
        end

        -- aggressive sniper queue: riders held while all locks were busy are summoned next
        if cfg.snipe and (S.queue or 0) > 0 then
            for i = 1, locks do
                if (S.queue or 0) > 0 and S.locks[i].stage == 0 then
                    S.queue = S.queue - 1
                    StartLock(i, data)
                end
            end
        end

        -- customer orders arrive from the spot's demand/hour
        S.orderAcc = (S.orderAcc or 0) + (tonumber(data.demand) or 0) / 3600 * dt
        while S.orderAcc >= 1 do
            S.orderAcc = S.orderAcc - 1
            S.orders = (S.orders or 0) + 1
            local free
            for i = 1, locks do
                if S.locks[i].stage == 0 then free = i break end
            end
            if free then
                local rivals = math.max(0, tonumber(data.rivals) or 0)
                local pOurs
                if rivals <= 0 then
                    pOurs = 1
                elseif cfg.snipe then
                    pOurs = snipeCapture or 1
                else
                    local weight = locks * 0.9 * (cfg.autoClick and 1.0 or 0.75)
                    pOurs = weight / (rivals + weight)
                end
                if math.random() < pOurs then
                    StartLock(free, data)
                end
            elseif cfg.snipe then
                -- all locks busy: aggressive sniper holds the rider in queue (chance = capture)
                local rivals = math.max(0, tonumber(data.rivals) or 0)
                local pQueue = rivals <= 0 and 1 or (snipeCapture or 1)
                if math.random() < pQueue and (S.queue or 0) < 60 then
                    S.queue = (S.queue or 0) + 1
                end
            else
                S.lost = (S.lost or 0) + 1
            end
        end

        -- rolling sim gold/hour chart sample every 30 simulated seconds
        if not S.sampleAt then S.sampleAt, S.sampleGold = 0, 0 end
        while S.elapsed - S.sampleAt >= 15 do
            local made = (S.gold or 0) - (S.sampleGold or 0)
            local rate = made * (3600 / 15)
            S.smoothRate = S.smoothRate and (S.smoothRate * 0.55 + rate * 0.45) or rate
            S.sampleGold = S.gold or 0
            S.sampleAt = S.sampleAt + 15
            S.history = S.history or {}
            S.history[#S.history + 1] = {
                v = S.smoothRate,
                label = WA.Sim.FmtTime(S.sampleAt),
                tip = string.format("t=%s | rate %s/h | gold %s | summons %d | lost %d | snipes %d",
                    WA.Sim.FmtTime(S.sampleAt), WA.Sim.FmtCoin(S.smoothRate), WA.Sim.FmtCoin(S.gold or 0),
                    S.summons or 0, S.lost or 0, S.snipes or 0),
            }
            while #S.history > 60 do tremove(S.history, 1) end
            S.chartDirty = true
        end
    end

    function WA.Sim.RealTick(dt)
        local cfg = WA.db.sim
        local S = WA.Sim
        if not cfg or not cfg.running then return end
        if frame and not frame:IsShown() then return end
        -- Always 1:1 real time. (Use SIM 1H for an instant projection.)
        local rem = tonumber(dt) or 0.25
        while rem > 0 do
            local st = rem < 1 and rem or 1
            S.Advance(st)
            rem = rem - st
        end
    end

    function WA.Sim.FastForward(seconds)
        WA.Sim.RefreshPlace()
        local cfg = WA.db.sim
        local was = cfg.running
        cfg.running = false
        seconds = tonumber(seconds) or 3600
        local step = 1
        local left = seconds
        while left > 0 do
            local st = left < step and left or step
            WA.Sim.Advance(st)
            left = left - st
        end
        cfg.running = was
        WA.Sim.Event(string.format("Fast-forward %s: %s, %d summons, %d lost, %d snipes",
            WA.Sim.FmtTime(seconds), WA.Sim.FmtCoin(WA.Sim.gold or 0),
            WA.Sim.summons or 0, WA.Sim.lost or 0, WA.Sim.snipes or 0))
        return { summons = WA.Sim.summons or 0, gold = WA.Sim.gold or 0, lost = WA.Sim.lost or 0, snipes = WA.Sim.snipes or 0 }
    end

    function WA.Sim.PrintCompare()
        local cfg = WA.db and WA.db.sim
        if not cfg then return nil end
        local place = WA.Sim.RefreshPlace()
        local data = WA.Sim.Data(place)
        local presets = { { 1, 2, "1L+2C" }, { 2, 2, "2L+2C" }, { 3, 2, "3L+2C" }, { 1, 1, "1L+1C" }, { 1, 0, "1L+0C" } }
        local lines, best, bestGold = {}, nil, -1
        for _, mode in ipairs({ true, false }) do
            for _, pr in ipairs(presets) do
                local c = WA.Copy(cfg)
                c.locks, c.clickers, c.snipe = pr[1], pr[2], mode
                local p = WA.Sim.Project(c, data)
                lines[#lines + 1] = string.format("  %s %-7s  %6.1f/h  %s/h  (cap %.0f/h, share %.0f%%)",
                    mode and "SNIPE" or "solo ", pr[3], p.served or 0, WA.Sim.FmtCoin(p.goldH or 0),
                    p.capacity or 0, (p.share or 0) * 100)
                if mode and (p.goldH or 0) > bestGold then
                    bestGold = p.goldH or 0
                    best = string.format("%s (%.1f/h, %s/h)", pr[3], p.served or 0, WA.Sim.FmtCoin(p.goldH or 0))
                end
            end
        end
        WA.Print(string.format("SIM COMPARE @ %s | demand %.1f/h, fare %s, rivals %d, aggro %d%%",
            tostring(place), data.demand or 0, WA.Sim.FmtCoin(data.fare or 0), data.rivals or 0,
            math.max(0, math.min(100, tonumber(cfg.snipeAggro) or 100))))
        for _, ln in ipairs(lines) do WA.Print(ln) end
        if best then WA.Print("best with sniping: " .. best) end
        WA.Sim.Event("COMPARE: " .. (best or "n/a"))
        return best
    end

    -- ---------------------------------------------------------- timers/events
    WA.EventFrame:RegisterEvent("PLAYER_MONEY")
    WA.On("PLAYER_MONEY", function()
        Live.SampleMoney()
        if Spots and Spots.lastRefresh then Spots.lastRefresh = 0 end
    end)
    WA.Every(60, function() Live.SampleMoney() end)
    WA.Every(60, function() if WA.Advice and WA.Advice.Tick then WA.Advice.Tick() end end)
    WA.Every(2, function()
        if crewPage and crewPage:IsShown() then Crew.Refresh() end
        if spotsPage and spotsPage:IsShown() then Spots.Refresh() end
        if ridersPage and ridersPage:IsShown() then Riders.Refresh() end
    end)
    WA.Every(1, function()
        Live.SampleCustomers()
        if custPage and custPage:IsShown() then Customers.Refresh() end
        local vp = WA.Verified and WA.Verified.page
        if vp and vp:IsShown() then WA.Verified.Refresh() end
    end)
    WA.Every(0.25, function()
        if WA.Sim and WA.Sim.RealTick then WA.Sim.RealTick(0.25) end
    end)
end

-- keep sampling while online (so history/competition builds even at level 1 with the UI closed)
WA.Every(5, function() Live.Sample() end)
-- refresh the Live tab while it is open
WA.Every(1, function()
    if livePage and livePage:IsShown() then Live.Refresh() end
end)

----------------------------------------------------------- responsive layout + window size
local function SaveUISize()
    if not (WA and WA.db and WA.db.ui and frame) then return end
    local w, h = tonumber(frame:GetWidth()), tonumber(frame:GetHeight())
    if w and h and w >= WIN_MIN_W - 1 and h >= WIN_MIN_H - 1 then
        WA.db.ui.w = floor(w + 0.5)
        WA.db.ui.h = floor(h + 0.5)
    end
end

function UI.Layout()
    if not frame then return end
    local w = tonumber(frame:GetWidth()) or WIN_DEF_W
    local h = tonumber(frame:GetHeight()) or WIN_DEF_H
    if w < 400 then w = WIN_DEF_W end
    if h < 300 then h = WIN_DEF_H end

    -- tabs: pill buttons that fill the tablet header width
    local n = #TABS
    local avail = w - 28
    local tabW = math.min(108, floor((avail - (n - 1) * TAB_GAP) / n))
    if tabW < 48 then tabW = 48 end
    local rowW = n * tabW + (n - 1) * TAB_GAP
    local startX = math.max(14, floor((w - rowW) / 2))
    for i, name in ipairs(TABS) do
        local b = tabBtns[name]
        if b then
            b:ClearAllPoints()
            b:SetPoint("TOPLEFT", frame, "TOPLEFT", startX + (i - 1) * (tabW + TAB_GAP), -31)
            b:SetSize(tabW, 25)
            if b.fs then
                if b.fs.SetWordWrap then b.fs:SetWordWrap(false) end
                b.fs:SetText(name)
            end
        end
    end

    if tabRule then
        tabRule:ClearAllPoints()
        tabRule:SetPoint("TOPLEFT", frame, "TOPLEFT", 18, -58)
        tabRule:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -18, -58)
        tabRule:SetHeight(1)
    end
    local pw = math.max(100, w - 24)
    local ph = math.max(100, h - 62 - 30)
    for _, p in pairs(pages) do
        if p.layout then p.layout(pw, ph) end
    end
end

function UI.ApplySavedSize()
    local ui = (WA.db and WA.db.ui) or {}
    local w, h = ClampSize(ui.w, ui.h)
    frame:SetSize(w, h)
    if WA.db and WA.db.ui then WA.db.ui.w, WA.db.ui.h = w, h end
    UI.Layout()
end

frame:SetScript("OnSizeChanged", function()
    if UI.Layout then UI.Layout() end
    SaveUISize()
end)
frame:SetScript("OnShow", function() if UI.Layout then UI.Layout() end end)
UI.Layout()

----------------------------------------------------------- status bar
local bar = CreateFrame("Frame", nil, frame, "BackdropTemplate")
bar:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 10, 4)
bar:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -28, 4)
bar:SetHeight(22)
Panel(bar, TC.panel, 0.80, 1, 1, TC.line)
local statusText = FS(bar, "OVERLAY", FONT_SMALL)
statusText:SetPoint("LEFT", bar, "LEFT", 8, 0)
statusText:SetPoint("RIGHT", bar, "RIGHT", -8, 0)
statusText:SetJustifyH("LEFT")
statusText:SetText("Wuber Tablet ready")

function UI.Refresh()
    if not frame:IsShown() then return end
    if not WA.db then return end
    if clockLbl then clockLbl:SetText(date("%H:%M")) end
    UpdateSignal()
    if UI.RefreshGeneral then UI.RefreshGeneral() end
    if UI.RefreshInvite  then UI.RefreshInvite()  end
    if UI.RefreshSpot    then UI.RefreshSpot()    end
    if UI.RefreshWuber   then UI.RefreshWuber()   end
    statusText:SetFormattedText(
        "WA %s | Wuber %s | hook %d | q %d | %.1f/s | bumps %d | #1 %d",
        WA.db.enabled and "|cff33E07AON|r" or "|cffFF5C7AOFF|r",
        H.detected and "yes" or "no", H.Count(), #Inv.queue, Inv.PerSecond(),
        Spot.bumps, Spot.forced)
    WA.UIRefresh = false
end

WA.Every(0.3, function() UI.Refresh() end)

-------------------------------------------------------------- minimap
local mm = CreateFrame("Button", "WuberTabletMinimap", Minimap)
mm:SetSize(32, 32)
mm:SetFrameStrata("MEDIUM")
mm:EnableMouse(true)
mm:RegisterForDrag("LeftButton")
mm:RegisterForClicks("LeftButtonUp", "RightButtonUp")
mm:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")
local mmBg = mm:CreateTexture(nil, "BACKGROUND")
mmBg:SetSize(18, 18); mmBg:SetPoint("CENTER"); mmBg:SetColorTexture(0.30, 0.55, 0.90, 1)
local mmTxt = FS(mm, "OVERLAY", FONT_BODY)
mmTxt:SetPoint("CENTER", mm, "CENTER", 0, 0)
mmTxt:SetText("W")

local function PlaceMinimap()
    local a = (WA.accountDB and WA.accountDB.minimapAngle) or 1.9
    mm:ClearAllPoints()
    mm:SetPoint("CENTER", Minimap, "CENTER", math.cos(a) * 58, math.sin(a) * 58)
end
PlaceMinimap()

mm:SetScript("OnClick", function()
    if frame:IsShown() then frame:Hide() else frame:Show(); ShowTab("General") end
end)
mm:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    GameTooltip:AddLine("Wuber Tablet")
    GameTooltip:AddLine("Click to open. Drag to move.", 1, 1, 1)
    GameTooltip:Show()
end)
mm:SetScript("OnLeave", function() GameTooltip:Hide() end)
mm:SetScript("OnDragStart", function(self)
    self:SetScript("OnUpdate", function()
        local x, y = Minimap:GetCenter()
        local cx, cy = GetCursorPosition()
        local sc = Minimap:GetEffectiveScale()
        if WA.accountDB then
            WA.accountDB.minimapAngle = math.atan2(cy / sc - y, cx / sc - x)
        end
        PlaceMinimap()
    end)
end)
mm:SetScript("OnDragStop", function(self) self:SetScript("OnUpdate", nil) end)

---------------------------------------------------------------- slash
function WA.Toggle()
    if frame:IsShown() then frame:Hide() else frame:Show(); ShowTab("General"); UI.Refresh() end
end

SLASH_WUBERTABLET1, SLASH_WUBERTABLET2, SLASH_WUBERTABLET3 = "/wt", "/wtablet", "/wtz"
SlashCmdList["WUBERTABLET"] = function(msg)
    local cmd, arg = tostring(msg or ""):match("^%s*(%S*)%s*(.-)%s*$")
    cmd = strlower(cmd or "")
    if cmd == "" then frame:Show(); ShowTab("General"); UI.Refresh(); return end
    if cmd == "on"     then WA.db.enabled = true;  WA.Print("ON") return end
    if cmd == "off"    then WA.db.enabled = false; WA.Print("OFF") return end
    if cmd == "scan"   then H.Scan() return end
    if cmd == "probe"  then frame:Show(); ShowTab("General"); H.Probe() return end
    if cmd == "detect" then Spot.Detect() return end
    if cmd == "go"     then Inv.Rescan(false); Inv.Flush(); Spot.Now() return end
    if cmd == "now"    then Spot.Now() return end
    if cmd == "invite" then Inv.Rescan(true); Inv.Flush() return end
    if cmd == "record" then
        H.recording = not H.recording
        WA.Print("recording", H.recording and "STARTED" or "STOPPED", "(#calls:", #H.seq, ")")
        return
    end
    if cmd == "play"  then H.Playback(tonumber(arg) or WA.db.play.count, WA.db.play.delay, WA.db.play.loop) return end
    if cmd == "reset" then WA.ResetProfile() return end
    if cmd == "live"    then frame:Show(); ShowTab("Live"); UI.Refresh(); return end
    if cmd == "crew"    then frame:Show(); ShowTab("Crew"); UI.Refresh(); return end
    if cmd == "spots" or cmd == "best" then frame:Show(); ShowTab("Spots"); UI.Refresh(); return end
    if cmd == "riders" or cmd == "recommend" then frame:Show(); ShowTab("Riders"); UI.Refresh(); return end
    if cmd == "customers" or cmd == "cust" then frame:Show(); ShowTab("Customers"); UI.Refresh(); return end
    if cmd == "verified" then frame:Show(); ShowTab("Verified"); UI.Refresh(); return end
    if cmd == "verifiedprint" then WA.Verified.Print() return end
    if cmd == "sim" then
        frame:Show(); ShowTab("Invite"); UI.Refresh()
        if arg ~= "" and WA.Sim.SetPlace then WA.Sim.SetPlace(arg) end
        return
    end
    if cmd == "simrun" then
        if WA.Sim.ToggleRun then WA.Sim.ToggleRun() end
        frame:Show(); ShowTab("Invite"); UI.Refresh(); return
    end
    if cmd == "sim1h" then
        if WA.Sim.FastForward then WA.Sim.FastForward(3600) end
        frame:Show(); ShowTab("Invite"); UI.Refresh(); return
    end
    if cmd == "places"  then Live.PrintPlaces() return end
    if cmd == "drivers" then Live.PrintDrivers() return end
    if cmd == "trades" or cmd == "sales" then Live.PrintTrades(arg) return end
    if cmd == "snipe" then Live.PrintSnipe(); WA.Print("aggressive sniper: " .. (WA.db.sniper.enabled and "ON" or "OFF") .. " | hit " .. tostring(WA.Sniper.hits or 0) .. ", whispered " .. tostring(WA.Sniper.whispers or 0) .. ", invited " .. tostring(WA.Sniper.invites or 0)) return end
    if cmd == "sniper" then
        local a = strlower(tostring(arg or ""))
        local cfg = WA.db.sniper
        if a == "on" then cfg.enabled = true; WA.Print("AGGRESSIVE SNIPER ON")
        elseif a == "off" then cfg.enabled = false; WA.Print("AGGRESSIVE SNIPER OFF")
        elseif a == "" then
            -- just show status
        elseif a:match("^undercut") then
            local n = tonumber(a:match("(%d+)"))
            if n then cfg.undercutPct = math.max(0, math.min(50, floor(n))); WA.Print("sniper undercut: " .. cfg.undercutPct .. "%") end
        elseif a:match("^blacklist") then
            local list = tostring(arg or ""):match("^%S+%s*(.*)$") or ""
            cfg.blacklist = list; WA.Print("sniper blacklist: " .. (list ~= "" and list or "(none)"))
        else
            WA.Print("usage: /wt sniper [on|off|undercut N|blacklist names]")
        end
        WA.Print(string.format("sniper: %s | undercut %d%% | blacklist %s | hit %d, whispered %d, invited %d | funnel a/w/i/r/j %s | last %s",
            cfg.enabled and "ON" or "OFF", floor(tonumber(cfg.undercutPct) or 0),
            (cfg.blacklist and cfg.blacklist ~= "") and cfg.blacklist or "-",
            WA.Sniper.hits or 0, WA.Sniper.whispers or 0, WA.Sniper.invites or 0,
            WA.Funnel and WA.Funnel.Text() or "-",
            tostring(WA.Sniper.last ~= "" and WA.Sniper.last or "-")))
        return
    end
    if cmd == "advice" or cmd == "bestspot" then
        local a = strlower(tostring(arg or ""))
        if a == "on" then WA.db.advisor.alert = true; WA.Print("snipe alerts ON")
        elseif a == "off" then WA.db.advisor.alert = false; WA.Print("snipe alerts OFF") end
        WA.Advice.Print(); return
    end
    if cmd == "simaggro" then
        local n = tonumber(tostring(arg or ""):match("(%d+)"))
        if n then
            WA.db.sim.snipeAggro = math.max(0, math.min(100, floor(n)))
            if WA.SimUi and WA.SimUi.Refresh then WA.SimUi.Refresh() end
        end
        WA.Print("sim snipe aggression: " .. tostring(WA.db.sim.snipeAggro or 100) .. "%")
        return
    end
    if cmd == "simcmp" then
        if WA.Sim.PrintCompare then WA.Sim.PrintCompare() end
        frame:Show(); ShowTab("Invite"); UI.Refresh()
        return
    end
    WA.Print("commands: on off scan probe detect go now invite live crew riders verified customers spots best places drivers trades snipe sniper [on|off|undercut N|blacklist names] advice [on|off] sim [spot] simrun sim1h simaggro N simcmp record play reset")
end

---------------------------------------------------------------- init
function WA.Bootstrap()
    -- ADDON_LOADED only: load the profile and size the window. Module Init functions
    -- (tickers, listeners, hook scan) run later in WA.StartModules on PLAYER_LOGIN,
    -- safely after VARIABLES_LOADED -- see WA.After.
    WA.InitDB()
    if UI and UI.ApplySavedSize then pcall(UI.ApplySavedSize) end
    WA.LogAdd("|cff33E07Aloaded|r v" .. WA.Version .. " | " .. H.Count() .. " hooks")
end

function WA.StartModules()
    if WA._modulesStarted then return end
    WA._modulesStarted = true
    WA._StartTimers() -- sets WA._started and registers everything queued at load time
    for _, mod in pairs(WA.Modules) do
        if mod.Init then WA.Call(mod.Init, mod) end
    end
    WA.Ready = true
    WA.Print("ready. type |cffA974F5/wt|r | |cffA974F5/wt probe|r")
end
