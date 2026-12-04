-- @author cracker
-- @uid 1
--

assert(type(lineup)=="table" and lineup.api_version==1,
    "Helper 需要 Lineup API 1。请使用更新了 Lineup API 的 neverlosecs2UPDATED(3.11).exe 重启 CS2。")
assert(type(lineup.set_angles)=="function" and type(lineup.move)=="function"
    and type(lineup.buttons)=="function" and type(lineup.command_state)=="function",
    "Lineup API 初始化失败："..tostring(lineup.initialization_error or "缺少方法"))
assert(lineup.capabilities().quantized_world_movement==true,
    "Helper 需要 Lineup API 1.0.4 世界移动修复。请使用更新后的 neverlosecs2UPDATED(3.11).exe 重启 CS2。")
assert(lineup.capabilities().movement_readiness==true,
    "Helper 需要 Lineup API 1.0.5 移动状态。请使用更新后的加载器重启。")

local sqrt, abs, min, max, floor = math.sqrt, math.abs, math.min, math.max, math.floor
local sin, cos, rad, deg, atan2 = math.sin, math.cos, math.rad, math.deg, math.atan2
local format, concat = string.format, table.concat
local band, bor, bnot, bxor = bit.band, bit.bor, bit.bnot, bit.bxor

local function normalize_yaw(a)
    a = a % 360
    if a > 180 then a = a - 360 end
    return a
end

-- ── 常量 ────────────────────────────────────────────────────────────────

local DB_NAME = "sources" -- db.save/load: scripts\data\db\<script>\sources.json

local DRAW_DIST    = 1500   -- 超过此距离不在地面绘制标记
local TEXT_DIST    = 600    -- 距离小于此值时标记显示名称
local MAX_DRAW     = 40     -- 同时显示标记的上限
local MERGE_DIST   = 20     -- 相距此值以内的点用一个标记绘制
local ACTIVE_DIST  = 30     -- 活动点半径（#106 MAX_DIST_CLOSE）
local AIM_DIST     = 700    -- 在多远距离上投射瞄准标记
local TRACE_BUDGET = 3      -- 每 tick 可见性追踪数（循环）
local LIST_REFRESH = 6      -- 标记列表重建间隔 tick 数
local DUP_POS, DUP_ANG = 2, 1 -- 隐藏重复项：位置（u）和角度（°）更近则视为重复
local STAND_EYE, DUCK_EYE = 64, 46 -- CS2 中眼睛高度（站立 / 蹲下）
-- 到达点——比此值更近（在 CS:GO 版本中为 0.1）。超过后保持 PH.hold 的余量，
-- 以使接近后的刹车不会因小步幅回到行走状态（trace r14）
local POS_TOL      = 0.15

local ICON_GAP    = 7       -- 图标到文字的间距
local GLOW_SCALE  = 2.0     -- glow 直径相对于图标高度
local BG_PAD_Y    = 5       -- 背景垂直内边距
local BG_ROUND    = 6.5

-- 瞄准标记（helper 瞄准的位置）：点、glow 和间距根据字体大小计算
local AIM_R_K      = 0.35
local AIM_GLOW_K   = 5.5
local AIM_GAP_K    = 0.6
local AIM_PAD_Y_K  = 0.4

-- CS2 中手雷的 item definition index
local WEAPON_BY_DEF = {
    [43] = "weapon_flashbang",
    [44] = "weapon_hegrenade",
    [45] = "weapon_smokegrenade",
    [46] = "weapon_molotov",
    [47] = "weapon_decoy",
    [48] = "weapon_molotov", -- incgrenade
}
local WEAPON_BY_CLASS = {
    C_Flashbang = "weapon_flashbang",
    C_HEGrenade = "weapon_hegrenade",
    C_SmokeGrenade = "weapon_smokegrenade",
    C_MolotovGrenade = "weapon_molotov",
    C_IncendiaryGrenade = "weapon_molotov",
    C_DecoyGrenade = "weapon_decoy",
    C_Knife = "weapon_knife", C_KnifeGG = "weapon_knife",
}
local WEAPON_ALIAS = { weapon_incgrenade = "weapon_molotov" }

-- 图标——内置 equipment-svg 图标（render.icon）
local ICON_NAME = {
    weapon_smokegrenade = "smokegrenade",
    weapon_flashbang    = "flashbang",
    weapon_hegrenade    = "hegrenade",
    weapon_molotov      = "molotov",
    weapon_decoy        = "decoy",
    weapon_knife        = "knife",
}

-- cmd 按钮（cheat 的全局表；若不存在则使用默认值）
local B = buttons or {
    attack = 1, jump = 2, duck = 4, forward = 8, back = 16, use = 32,
    left = 512, right = 1024, attack2 = 2048, reload = 8192, speed = 65536,
}
local MOVE_KEYS = bor(B.forward, B.back, B.left, B.right, B.jump)

local LEADING = 0.92 -- 多行标签的行间距

-- 视觉效果与 CS:GO 版本一致（2026-10-22 固定）。字体——Windows\Fonts 中的文件。
local VIS = {
    icon_size    = 23,
    icon_offset1 = -1,    -- 单行标记的图标偏移
    icon_offset  = -2,    -- 多行标记的图标偏移
    background   = 25,    -- %
    bg_width     = 10,
    aim_bg_width = 9,
    font         = nil, -- 内置菜单字体；文件名可选择自定义字体
    font_size    = 13,
    aim_size     = 12,
}

-- 输出到 cheat 控制台/聊天（print: "[lua] Helper: ..."）
local function log(...)
    print(concat({ ... }))
end

-- neverwin 回调中的错误会卸载整个脚本——所以全部包装，每个错误只写一次
-- list — 用于 Debug 追踪的最近错误（每次触发，不仅是第一次）
local seen_errors = { list = {} }
local function guard(name, fn)
    return function(...)
        local ok, err = pcall(fn, ...)
        if not ok then
            err = tostring(err)
            local list = seen_errors.list
            if #list < 100 then list[#list + 1] = name .. ": " .. err end
            if not seen_errors[err] then
                seen_errors[err] = true
                log(name, " error: ", err)
            end
        end
        return ok and err or nil
    end
end

local function forward(pitch, yaw)
    local p, y = rad(pitch), rad(yaw)
    local cp = cos(p)
    return cp * cos(y), cp * sin(y), -sin(p)
end

-- ── 菜单 ─────────────────────────────────────────────────────────────────────
-- neverwin 的元素值按"组/名"自动保存（scripts\ui\Helper.cfg），
-- 因此不修改名称。:set() 不触发回调，回调仅在用户操作时执行。

pcall(ui.sidebar, "Helper")

local G = {}
G.home_tab = ui.tab("主页")
G.locations_tab = ui.tab("位置")

G.welcome = G.home_tab:group("欢迎")
do
    local greeting = "欢迎回来！"
    if type(user) == "table" and type(user.name) == "function" then
        local ok, name = pcall(user.name)
        if ok and type(name) == "string" and name ~= "" then greeting = "欢迎回来，" .. name .. "！" end
    end
    G.welcome:label(greeting)
end
G.main = G.home_tab:group("主要")
G.vis = G.home_tab:group("视觉")

local accent = color(160, 220, 70, 255)
do
    local ok, c = pcall(ui.style, "Link Active")
    if ok and type(c) == "table" and c.r ~= nil then accent = color(c.r, c.g, c.b, 255) end
end

local menu = {
    hotkey     = G.main:keybind("热键"),
    auto_throw = G.main:checkbox("自动投掷", true),
    aim_mode   = G.main:combo("瞄准模式", { "关闭", "正常", "激进" }, 2),
    smooth     = G.main:slider_int("平滑", 1, 100, 50, "%d%%"),
    silent     = G.main:checkbox("静默投掷", true),
    fov        = G.main:slider_int("视野", 1, 180, 100, "%d\194\176"),
    hide_dups  = G.main:checkbox("隐藏重复项"),
    debug      = G.main:checkbox("调试"),

    icon_color = G.vis:color("图标 / 光晕", color(accent.r, accent.g, accent.b, 255), true),
    idle_color = G.vis:color("准星点（未就绪）", color(accent.r, accent.g, accent.b, 140), true),
    text_color = G.vis:color("文字", color(235, 235, 235, 255), true),
    trajectory_color = G.vis:color("弹道 / 光晕", color(180, 163, 255, 255), true),
}

-- 保留旧版颜色控件隐藏，用于配置迁移和回滚。
assert(type(G.vis.multi_picker)=="function", "Helper 需要 Multi Picker API；请使用更新后的加载器重启")
-- 迁移期间保留旧标签名的保存 ID。
menu.accent_legacy = {
    icon = G.vis:color("##multi_picker:12:Accent color:11:Icon / Glow", menu.icon_color:get(), true),
    trajectory = G.vis:color("##multi_picker:12:Accent color:17:Trajectory / Glow", menu.trajectory_color:get(), true),
    icon_glow = G.vis:slider_int("##multi_picker:12:Accent color:extra:11:Icon / Glow:Glow", 0, 100, 100, "%d%%"),
}
for _,control in pairs(menu.accent_legacy) do control:visible(false) end
menu.ready_color = G.vis:color("准星点（就绪）", menu.accent_legacy.icon:get(), true)
menu.background_color = G.vis:color("背景", color(8, 8, 8, 255), true)
menu.accent_color = G.vis:multi_picker("强调色", {
    {name="Icon", color=menu.accent_legacy.icon:get()},
    {name="Aim Dot (Not Ready)", color=menu.idle_color:get()},
    {name="Text", color=menu.text_color:get()},
    {name="Trajectory", color=menu.accent_legacy.trajectory:get()},
    {name="Aim Dot (Ready)", color=menu.ready_color:get()},
    {name="Background", color=menu.background_color:get()},
})
menu.glow_strength = menu.accent_color:slider("Icon", "Glow", 0, 100, menu.accent_legacy.icon_glow:get(), "%d%%")
menu.trajectory_glow_strength = menu.accent_color:slider("Trajectory", "Glow", 0, 100, 100, "%d%%")
menu.accent_color:tooltip("Icon：手雷图标及其光晕。\n"
    .. "Aim Dot (Not Ready)：投掷就绪前的准星点颜色。\n"
    .. "Text：地面和瞄准标签文字。\n"
    .. "Trajectory：预览线及其光晕。\n"
    .. "Aim Dot (Ready)：投掷就绪时的准星点颜色。\n"
    .. "Background：地面和瞄准标签的共用背景。")
menu.icon_color:visible(false)
menu.idle_color:visible(false)
menu.text_color:visible(false)
menu.trajectory_color:visible(false)
menu.ready_color:visible(false)
menu.background_color:visible(false)
menu.walls = G.vis:checkbox("穿墙显示")
menu.show_flight = G.vis:checkbox("显示弹道", true)
menu.preview_flight = G.vis:checkbox("预览弹道", true)
menu.record_flight = G.vis:checkbox("记录弹道", true)

menu.hotkey:tooltip("按住走到投掷点并投掷。\n未开启自动投掷：到达点位后按下所需鼠标按键开始投掷。")
menu.auto_throw:tooltip("到达点位后，按住热键时 helper 自动拉环并投掷。\n下一次自动投掷需要先松开热键。")
menu.aim_mode:tooltip("关闭：手动对齐准星。\n正常：按住热键时平滑瞄准投掷点。\n激进：准星在视野范围内时使用投掷角度。")
menu.smooth:tooltip("正常模式瞄准投掷点的速度。")
menu.silent:tooltip("保持相机自由，同时命令角度跟随投掷点。\n关闭：投掷时转向投掷点，然后恢复相机。")
menu.fov:tooltip("激进：允许偏离投掷点的角度。\n正常：开始平滑瞄准的范围。\n关闭和正常模式仅在 0.3 度内对齐后才释放。")
menu.hide_dups:tooltip("隐藏几乎相同的投掷点：相同手雷、点位和角度\n（通常是从不同来源导入的同一投掷点）。")
menu.idle_color:tooltip("投掷就绪前的准星点颜色；就绪后渐变为准星点（就绪）。")

-- active() 考虑绑定模式。get() 仅读取按键码：
-- 物理按键不应绕过绑定的 toggle/disabled 状态。
local hk_raw, hk_key
local function read_hotkey()
    local down = menu.hotkey:active() == true
    local key = menu.hotkey:get()
    hk_key = type(key) == "number" and key > 0 and key < 256 and key == floor(key) and key or nil
    hk_raw = "active=" .. tostring(down) .. " get=" .. tostring(key)
    return down
end

local S = {}
local function bind(key, el, fn)
    local function update()
        local v = el:get()
        if fn then v = fn(v) end
        S[key] = v
    end
    update()
    el:callback(guard("menu", update))
end

-- 颜色以 plain 表存储：绘制时只读
local function plain(c) return { r = c.r, g = c.g, b = c.b, a = c.a } end

bind("fov", menu.fov)
bind("smooth", menu.smooth)
S.aim_mode = menu.aim_mode:get()
do
    local function aim_menu()
        S.aim_mode = menu.aim_mode:get()
        menu.fov:visible(S.aim_mode ~= 0)
        menu.smooth:visible(S.aim_mode == 1)
        menu.silent:visible(true)
    end
    aim_menu()
    menu.aim_mode:callback(guard("aim mode", aim_menu))
end
bind("auto_throw", menu.auto_throw)
bind("silent", menu.silent)
S.hide_dups = menu.hide_dups:get() -- 带 rebuild 的回调——在启动时，数据库已存在
bind("icon_color", menu.icon_color, plain)
bind("idle_color", menu.idle_color, plain)
bind("text_color", menu.text_color, plain)
bind("trajectory_color", menu.trajectory_color, plain)
bind("ready_color", menu.ready_color, plain)
bind("background_color", menu.background_color, plain)
bind("glow_strength", menu.glow_strength, function(v) menu.accent_legacy.icon_glow:set(v);return v end)
bind("trajectory_glow_strength", menu.trajectory_glow_strength)
do
    local function sync_accent()
        for _,item in ipairs({
            {"icon_color", "Icon"},
            {"idle_color", "Aim Dot (Not Ready)"},
            {"text_color", "Text"},
            {"trajectory_color", "Trajectory"},
            {"ready_color", "Aim Dot (Ready)"},
            {"background_color", "Background"},
        }) do
            local c=menu.accent_color:get(item[2])
            menu[item[1]]:set(c)
            S[item[1]]=plain(c)
        end
        menu.accent_legacy.icon:set(menu.icon_color:get())
        menu.accent_legacy.trajectory:set(menu.trajectory_color:get())
    end
    sync_accent()
    menu.accent_color:callback(guard("accent color",sync_accent))
end
bind("walls", menu.walls)
bind("show_flight", menu.show_flight)
bind("preview_flight", menu.preview_flight)
bind("record_flight", menu.record_flight)
menu.show_flight:tooltip("显示最近投掷点的已记录弹道或估算预览。")
menu.preview_flight:tooltip("预测保存的序列到手雷释放状态，然后绘制其弹道。\n已记录的移动坐标优先于移动估算。\n无需试投。相机、旧的发射测量和完整弹道记录不会替代此预览。\n路径在本次访问期间保持固定；无记录坐标的加速移动仍为估算值。")
menu.trajectory_color:tooltip("弹道线及其光晕的颜色和不透明度。\n显示完整弹道的最后 70%，两端渐隐。")
menu.record_flight:tooltip("在 helper 投掷或 Record Throw 后记录你自己的手雷弹道。需要确认归属。")
bind("debug", menu.debug)
menu.debug:tooltip("在屏幕上显示投掷未开始的原因（距离、视野、拉环、蹲下、状态），\n并逐 tick 记录每次尝试到 scripts\\data\\db\\helper_fatality\\trace.json。")

S.icon_size    = VIS.icon_size
S.background   = VIS.background * 0.01
S.bg_pad       = VIS.bg_width
S.aim_bg_pad   = VIS.aim_bg_width
S.icon_offset  = VIS.icon_offset
S.icon_offset1 = VIS.icon_offset1

-- ── 状态 ────────────────────────────────────────────────────────────────

local sources = {}            -- { name, enabled, locations = { map -> 原始位置数组 } }
local cur_map = nil
local by_weapon = {}          -- weapon -> 当前地图的簇数组

local tick = 0
local cur_weapon = nil
local draw_list, draw_n = {}, 0
local fade_list, fade_n, fade_weapon = {}, 0, nil -- 上一颗手雷的标记，播放渐隐
local next_refresh, trace_cursor = 0, 0
local trace_all = false       -- 换手雷后：一次性追踪所有标记
local active = nil            -- ACTIVE_DIST 内最近的簇
local selected = nil          -- 簇中离准星最近的位置
local pb = nil                -- 当前投掷（回放）
local hotkey_down = false
local aim_list = {}           -- 瞄准标记可见或仍在渐隐的簇
local eye_pos = nil           -- 眼睛位置（来自 createmove）——用于 paint 中的距离
local dbg = nil               -- Debug 字符串（来自 createmove）——在 paint 中绘制

local update_info, reset_all, editor_tick, editor_preview, reset_session, norm_map -- 前向声明

-- ── 数据库 ─────────────────────────────────────────────────────────────────────

local function norm_weapon(w)
    return WEAPON_ALIAS[w] or w
end

local function is_num(v) return type(v) == "number" and v == v and abs(v) < math.huge end

-- 展开的帧列表 -> 原始 packed movement（{frames=...}）和它所依据的角度。
-- 仅在内存中（弱键）：导出和 db_save 将 packed 写回，因此
-- 文件格式在导入 -> 保存 -> 导出后保持不变。
local MOVE_SRC = setmetatable({}, { __mode = "k" })

-- Fatality 行和导入包中使用的紧凑 movement.frames 格式。
-- 保留源元数据；绝不修改解码后的剪贴板/文件表。
-- 第三个值为 true：不显示该行，但原样存储（weapon_wallbang），
-- 以便导出时返回完整集合。
local function normalize_import(l)
    if type(l) ~= "table" then return nil, "不是对象" end
    local out = {}
    for k, v in pairs(l) do out[k] = v end
    out.weapon = norm_weapon(out.weapon)
    if out.weapon == "weapon_wallbang" then return nil, "weapon_wallbang（保留用于导出，不显示）", true end
    local movement = out.movement
    if movement == nil then return out end
    if type(movement) ~= "table" then return nil, "movement 无效" end
    if out.settings == nil then out.settings = {} end
    if type(out.settings) ~= "table" then return nil, "movement settings 无效" end

    if movement.frames ~= nil then
        local packed, frames = movement.frames, {}
        if type(packed) ~= "table" or #packed == 0 or #packed > 8192 then
            return nil, "packed movement frames 无效"
        end
        local angles = out.viewangles
        if type(angles) ~= "table" or not is_num(angles[1]) or not is_num(angles[2]) then
            return nil, "movement 初始角度无效"
        end
        local pitch, yaw, mask = angles[1], angles[2], 0
        -- Z 在此格式中是副攻击，不是缩放。
        local keys = { F=B.forward, B=B.back, L=B.left, R=B.right,
            A=B.attack, Z=B.attack2, J=B.jump, D=B.duck, S=B.speed, U=B.use }
        local function emit(step)
            local dp, dy, changes = step[1], step[2], step[3]
            if (dp ~= nil and not is_num(dp)) or (dy ~= nil and not is_num(dy)) then
                return false, "packed movement 角度增量无效"
            end
            pitch, yaw = pitch + (dp or 0), yaw + (dy or 0)
            if not is_num(pitch) or not is_num(yaw) then return false, "packed movement 角度无效" end
            if changes ~= nil then
                if type(changes) ~= "string" then return false, "packed movement 按钮无效" end
                for i = 1, #changes do
                    local ch = changes:sub(i, i)
                    local key = keys[ch:upper()]
                    if key == nil then return false, "未知 packed movement 按钮 " .. ch end
                    if ch == ch:upper() then mask = bor(mask, key)
                    else mask = band(mask, bnot(key)) end
                end
            end
            -- 显式模拟值仅适用于此 tick。空 tick 从
            -- 锁定的按钮派生移动，与原始解码器完全一致。
            local f, side = step[4], step[5]
            if f ~= nil and (not is_num(f) or abs(f) > 450) then return false, "packed forwardmove 无效" end
            if side ~= nil and (not is_num(side) or abs(side) > 450) then return false, "packed sidemove 无效" end
            if f == nil then f = band(mask, B.forward) ~= 0 and 450 or (band(mask, B.back) ~= 0 and -450 or 0) end
            if side == nil then side = band(mask, B.right) ~= 0 and 450 or (band(mask, B.left) ~= 0 and -450 or 0) end
            frames[#frames + 1] = {viewangles={pitch, normalize_yaw(yaw)},
                forwardmove=f / 450, leftmove=-side / 450, buttons=mask}
            return true
        end
        for i = 1, #packed do
            local step = packed[i]
            if type(step) == "number" then
                if not is_num(step) or step < 0 or floor(step) ~= step or #frames + step > 8192 then
                    return nil, "packed movement 重复次数无效"
                end
                for _ = 1, step do
                    local ok, err = emit({})
                    if not ok then return nil, err end
                end
            elseif type(step) == "table" then
                if #frames >= 8192 then return nil, "movement 超过 8192 帧" end
                local ok, err = emit(step)
                if not ok then return nil, err end
            else return nil, "packed movement 帧无效" end
        end
        out.movement = frames
        MOVE_SRC[frames] = { packed = movement, pitch = angles[1], yaw = angles[2] }
    end
    return out
end

-- helper 自身添加的字段（弹道测量）。不进入导出，保留在数据库中。
local EXPORT_DROP = { flight_signature = true, flight_complete = true, detonate_position = true }

-- 文件格式字符串：packed movement 还原（如果编辑器未修改起始角度），
-- 不含空的 settings/grenade，否则 json.encode 会写成 []。
local function export_row(l, keep_meta)
    if type(l) ~= "table" then return l end
    local out = {}
    for k, v in pairs(l) do
        if keep_meta or not EXPORT_DROP[k] then out[k] = v end
    end
    local src = type(l.movement) == "table" and MOVE_SRC[l.movement] or nil
    local a = l.viewangles
    if src ~= nil and type(a) == "table" and a[1] == src.pitch and a[2] == src.yaw then
        out.movement = src.packed
    end
    if type(out.settings) == "table" and next(out.settings) == nil then out.settings = nil end
    if type(out.grenade) == "table" and next(out.grenade) == nil then out.grenade = nil end
    return out
end

-- { map -> [行] } 文件格式；extra — 存储但不显示的行
local function export_locations(locs, extra, keep_meta)
    local out = {}
    for map, list in pairs(locs or {}) do
        if type(list) == "table" and #list > 0 then
            local arr = {}
            for i = 1, #list do arr[#arr + 1] = export_row(list[i], keep_meta) end
            out[map] = arr
        end
    end
    for map, list in pairs(extra or {}) do
        if type(list) == "table" and #list > 0 then
            local arr = out[map] or {}
            out[map] = arr
            for i = 1, #list do arr[#arr + 1] = list[i] end
        end
    end
    return out
end

local function validate(l)
    if type(l) ~= "table" then return false, "不是对象" end
    local n = l.name
    if not ((type(n) == "string" and n ~= "") or (type(n) == "table" and type(n[1]) == "string")) then
        return false, "名称无效"
    end
    if l.movement ~= nil then
        if type(l.movement) ~= "table" or #l.movement == 0 or #l.movement > 8192
            or type(l.settings) ~= "table" then return false, "movement/settings 无效" end
        if l.tickrate ~= nil and (not is_num(l.tickrate) or l.tickrate < 16 or l.tickrate > 256) then
            return false, "movement tickrate 无效" end
        for i = 1, #l.movement do
            local f = l.movement[i]
            if type(f) ~= "table" or type(f.viewangles) ~= "table"
                or not is_num(f.viewangles[1]) or not is_num(f.viewangles[2]) then return false, "movement 角度无效" end
            for _, key in ipairs({ "forwardmove", "leftmove" }) do
                if f[key] ~= nil and (not is_num(f[key]) or abs(f[key]) > 1) then return false, "movement 输入无效" end
            end
            if f.buttons ~= nil and (not is_num(f.buttons) or f.buttons < 0 or f.buttons > 2147483647
                or floor(f.buttons) ~= f.buttons) then return false, "movement 按钮无效" end
        end
        for _, key in ipairs({ "autostrafer", "autostrafer_turn_angle", "autostrafer_boost" }) do
            local v = l.settings[key]
            if v ~= nil and (not is_num(v) or v < 0 or v > 100) then return false, "movement 设置无效 " .. key end
        end
        for _, key in ipairs({ "standalone_quick_stop", "jumpbug", "edge_jump" }) do
            if l.settings[key] ~= nil and type(l.settings[key]) ~= "boolean" then return false, "movement 设置无效 " .. key end
        end
    elseif l.weapon == "weapon_knife" then return false, "knife 投掷点需要 movement" end
    if type(l.weapon) ~= "string" or ICON_NAME[norm_weapon(l.weapon)] == nil then
        return false, "不支持的武器 " .. tostring(l.weapon)
    end
    local p, a = l.position, l.viewangles
    if type(p) ~= "table" or not (is_num(p[1]) and is_num(p[2]) and is_num(p[3])) then
        return false, "位置无效"
    end
    if type(a) ~= "table" or not (is_num(a[1]) and is_num(a[2])) then
        return false, "视角角度无效"
    end
    if l.grenade ~= nil and type(l.grenade) ~= "table" then return false, "grenade 无效" end
    if l.grenade ~= nil then
        local g = l.grenade
        for _, key in ipairs({ "run", "delay", "run_yaw", "recovery_yaw", "strength" }) do
            if g[key] ~= nil then
                local v = tonumber(g[key])
                if not is_num(v) then return false, "grenade." .. key .. " 无效" end
                if (key == "run" or key == "delay") and (v < 0 or v ~= floor(v)) then
                    return false, "grenade." .. key .. " 无效（应为非负 tick 数）"
                end
            end
        end
        if g.strafe_boost ~= nil and g.strafe_boost ~= false and g.strafe_boost ~= true then
            local boost = tonumber(g.strafe_boost)
            if not is_num(boost) or boost < 0 or boost > 100 then return false, "grenade.strafe_boost 无效" end
        end
        if g.super_toss ~= nil and type(g.super_toss) ~= "boolean" then return false, "grenade.super_toss 无效" end
        if g.native_special ~= nil and type(g.native_special) ~= "boolean" then return false, "grenade.native_special 无效" end
        local strength = tonumber(g.strength)
        if strength ~= nil and strength ~= 0 and strength ~= 0.5 and strength ~= 1 then
            return false, "grenade.strength 无效（应为 0、0.5 或 1）"
        end
    end
    return true
end

-- 相同的点位和角度可能需要不同的按钮、助跑或延迟。
local function throw_key(l)
    if l.movement ~= nil then return json.encode({ l.movement, l.settings, l.tickrate or 64 }) end
    local g = l.grenade or {}
    return concat({ tostring(l.duck == true), tostring(g.jump == true),
        tostring(tonumber(g.run) or 0), tostring(tonumber(g.run_yaw) or 0), tostring(g.run_speed == true),
        tostring(tonumber(g.delay) or 0), tostring(tonumber(g.strength) or 1),
        tostring(tonumber(g.recovery_yaw)), tostring(g.recovery_jump == true),
        tostring(g.recovery_duck == true), tostring(g.strafe_boost or false),
        tostring(g.super_toss == true) }, "|")
end

local function loc_key(map, l)
    local p, a = l.position, l.viewangles
    return format("%s|%s|%.2f|%.2f|%.2f|%.2f|%.2f|%s", map, norm_weapon(l.weapon),
        p[1], p[2], p[3], a[1], normalize_yaw(a[2]), throw_key(l))
end

local function db_save()
    -- 写入数据库——使用文件格式（packed movement），包含弹道测量字段
    local out = {}
    for i = 1, #sources do
        local s = sources[i]
        out[i] = { name = s.name, enabled = s.enabled,
            locations = export_locations(s.locations, nil, true),
            extra = s.extra ~= nil and next(s.extra) ~= nil and s.extra or nil }
    end
    local ok, result = pcall(db.save, DB_NAME, { sources = out })
    if not ok or result ~= true then
        error("无法保存数据库：" .. tostring(result), 0)
    end
    return true
end

local function db_load()
    sources = {}
    local ok, t = pcall(db.load, DB_NAME, nil)
    if not ok then
        log("无法读取数据库：", tostring(t))
        return
    end
    if type(t) ~= "table" or type(t.sources) ~= "table" then return end
    for i = 1, #t.sources do
        local s = t.sources[i]
        if type(s) == "table" then
            local locations = {}
            if type(s.locations) == "table" then
                for map, list in pairs(s.locations) do
                    local key = norm_map(map)
                    if key ~= nil and type(list) == "table" then
                        local dst = locations[key] or {}
                        locations[key] = dst
                        for j = 1, #list do
                            local row = normalize_import(list[j])
                            dst[#dst + 1] = row or list[j]
                        end
                    end
                end
            end
            local extra = {}
            if type(s.extra) == "table" then
                for map, list in pairs(s.extra) do
                    local key = norm_map(map)
                    if key ~= nil and type(list) == "table" then extra[key] = list end
                end
            end
            sources[#sources + 1] = {
                name = type(s.name) == "string" and s.name or "未命名",
                enabled = s.enabled ~= false,
                locations = locations,
                extra = extra,
            }
        end
    end
end

-- ── 当前地图索引 ─────────────────────────────────────────────────────

local function trim(s)
    return s:match("^%s*(.-)%s*$")
end

-- "( 2v1 )  Sandbag" -> "(2v1) Sandbag"
local function tidy(s)
    s = s:gsub("([%(%[])%s+", "%1"):gsub("%s+([%)%]])", "%1"):gsub("%s%s+", " ")
    return trim(s)
end

-- name 形如 ["起点", "目标"]（gamesense）：与 beta 一样，显示目标。
-- 单独的 description 保存并在括号中显示。
local function make_names(l)
    local name, desc = l.name, l.description
    if type(name) == "table" then
        -- beta 显示目标（gamesense 名称的第二部分）；第一部分是备用名称。
        local target = name[2]
        name = type(target) == "string" and trim(target) ~= "" and target or name[1]
    end
    name = tidy(tostring(name))

    if type(desc) == "string" then
        desc = trim(desc)
        desc = tidy(desc:match("^%((.*)%)$") or desc:match("^%[(.*)%]$") or desc)
        if desc == "" or desc:match("^%d+$") then
            desc = nil
        else
            desc = "(" .. desc .. ")"
        end
    else
        desc = nil
    end
    return name, desc
end

local function make_spot(l)
    local name, desc = make_names(l)

    local g = type(l.grenade) == "table" and l.grenade or nil
    local p, a = l.position, l.viewangles
    local pitch, yaw = a[1], a[2]
    local duck = l.duck == true
    local fx, fy, fz = forward(pitch, yaw)
    local eye_z = duck and DUCK_EYE or STAND_EYE
    -- 描点基准：有点位保存的出手点就用它（助跑横移已经体现在里面），否则用站立点位
    local aim
    local to = l.throw_origin
    if type(to) == "table" then
        local ox, oy, oz = to[1] or to.x, to[2] or to.y, to[3] or to.z
        if type(ox) == "number" and type(oy) == "number" and type(oz) == "number" then
            aim = vector(ox + fx * AIM_DIST, oy + fy * AIM_DIST, oz + fz * AIM_DIST)
        end
    end
    if aim == nil then
        aim = vector(p[1] + fx * AIM_DIST, p[2] + fy * AIM_DIST, p[3] + eye_z + fz * AIM_DIST)
    end

    local run = g ~= nil and tonumber(g.run) or nil
    if run ~= nil and run <= 0 then run = nil end
    local run_yaw = g ~= nil and tonumber(g.run_yaw) or 0
    local rec_yaw = g ~= nil and tonumber(g.recovery_yaw) or nil
    local boost = g ~= nil and g.strafe_boost or nil

    return {
        name = name,
        desc = desc,
        unsafe_marker = l.unsafe_marker == true,
        throw_key = throw_key(l),
        weapon = norm_weapon(l.weapon),
        pos = vector(p[1], p[2], p[3]),
        pitch = pitch,
        yaw = yaw,
        aim = aim,
        duck = duck,
        run = run,                                        -- 助跑 tick 数（64 tick）
        run_speed = g ~= nil and g.run_speed == true or false,
        run_yaw = run_yaw,                                -- 相对于投掷点 yaw
        run_yaw_abs = yaw + run_yaw,
        jump = g ~= nil and g.jump == true or false,
        delay = g ~= nil and tonumber(g.delay) or 0,
        strength = g ~= nil and tonumber(g.strength) or 1,
        -- beta：如果未指定方向，jump/recovery_jump 暗含向后退。
        rec_yaw_abs = rec_yaw ~= nil and (yaw + run_yaw + rec_yaw)
            or (g ~= nil and (g.jump == true or g.recovery_jump == true) and (yaw + run_yaw + 180)) or nil,
        rec_jump = g ~= nil and g.recovery_jump == true or false,
        rec_duck = g ~= nil and g.recovery_duck == true or false,
        strafe_boost = boost == true and 36 or (tonumber(boost) and tonumber(boost) > 0 and tonumber(boost) or nil),
        super_toss = g ~= nil and g.super_toss == true,
        movement = l.movement, settings = l.settings,
    }
end

-- 在 MERGE_DIST 半径内合并点：地面一个标记，名称竖排。
local function build_clusters(spots)
    local clusters = {}
    for i = 1, #spots do
        local s = spots[i]
        local c
        for j = 1, #clusters do
            if clusters[j].anchor:dist(s.pos) <= MERGE_DIST then
                c = clusters[j]
                break
            end
        end
        if c == nil then
            c = { anchor = s.pos, alpha = 0, visible = false, unsafe_names = {} }
            clusters[#clusters + 1] = c
        end
        if s.unsafe_marker then c.unsafe_names[s.name] = true end
        local dup = false
        if S.hide_dups then
            for k = 1, #c do
                local o = c[k]
                if not o.preview and not s.preview and o.throw_key == s.throw_key
                    and o.pos:dist(s.pos) < DUP_POS and abs(o.pitch - s.pitch) < DUP_ANG
                    and abs(normalize_yaw(o.yaw - s.yaw)) < DUP_ANG then
                    dup = true
                    break
                end
            end
        end
        if not dup then c[#c + 1] = s end
    end

    for j = 1, #clusters do
        local c = clusters[j]
        local x, y, z = 0, 0, 0
        local names, seen = {}, {}
        c.approach = c[1].pos
        c.only_duck = true
        for k = 1, #c do
            local p = c[k].pos
            x, y, z = x + p.x, y + p.y, z + p.z
            if not c[k].duck then c.only_duck = false end
            local n = c[k].name
            if not seen[n] then
                seen[n] = true
                names[#names + 1] = n
            end
        end
        local n = #c
        c.pos = vector(x / n, y / n, z / n)
        c.draw_pos = vector(x / n, y / n, z / n + 10)
        c.names = names
        c.lines = #names
    end
    return clusters
end

local function rebuild()
    by_weapon = {}
    draw_n, active, selected = 0, nil, nil
    next_refresh, trace_cursor = 0, 0
    for i = #draw_list, 1, -1 do draw_list[i] = nil end
    for i = #fade_list, 1, -1 do fade_list[i] = nil end
    fade_n = 0
    for i = #aim_list, 1, -1 do aim_list[i] = nil end
    if reset_all then reset_all() end

    if cur_map ~= nil then
        local spots = {}
        for si = 1, #sources do
            local src = sources[si]
            local list = src.enabled and src.locations[cur_map] or nil
            if type(list) == "table" then
                for i = 1, #list do
                    local l = list[i]
                    if validate(l) then
                        local s = make_spot(l)
                        s.src, s.raw = src, l -- 用于从编辑器删除
                        local arr = spots[s.weapon]
                        if arr == nil then
                            arr = {}
                            spots[s.weapon] = arr
                        end
                        arr[#arr + 1] = s
                    end
                end
            end
        end
        if editor_preview ~= nil then editor_preview(spots) end
        for weapon, arr in pairs(spots) do
            by_weapon[weapon] = build_clusters(arr)
        end
    end
    update_info()
end

-- "maps/de_mirage.vpk" / "de_mirage" -> "de_mirage"
function norm_map(m)
    if type(m) ~= "string" then return nil end
    m = m:lower():gsub("\\", "/")
    m = m:match("([^/]+)$") or m
    m = m:gsub("%.vpk$", ""):gsub("%.bsp$", "")
    m = trim(m)
    if m == "" or m == "<empty>" then return nil end
    return m
end

local function detect_map()
    local ok, in_game = pcall(engine.in_game)
    if not ok or not in_game then return nil end
    local ok2, m = pcall(game.map)
    return ok2 and norm_map(m) or nil
end

local function check_map()
    local m = detect_map()
    if m ~= cur_map then
        if reset_session then reset_session(nil, "地图变更") end
        cur_map = m
        rebuild()
    end
end

-- ── 导入 ───────────────────────────────────────────────────────────────────

-- 将 JSON 字符串或已解析的表导入源 src；重复项在源内检测。
-- into — 无地图名的列表所用地图（默认为当前地图）
local function db_import(data, src, into)
    local t = data
    if type(data) == "string" then
        if data == "" then return log("导入失败：没有可导入的内容") end
        local ok, parsed = pcall(json.decode, (data:gsub("^98791", "")))
        if not ok or type(parsed) ~= "table" then return log("导入失败：JSON 无效") end
        t = parsed
    end
    if type(t) ~= "table" then return log("导入失败：没有可导入的内容") end

    -- 完整的源也可以独立于 sources.json 粘贴/导出。
    if type(t.locations) == "table" then t = t.locations end
    -- 单个位置 / 位置数组 / { map: [...] }
    if t.position ~= nil or t.weapon ~= nil then t = { t } end
    local by_map = t
    if t[1] ~= nil then
        into = into or cur_map
        if into == nil then
            return log("导入失败：列表没有地图名，请先进入地图")
        end
        by_map = { [into] = t }
    end

    local locs = src.locations
    local seen = {}
    for map, list in pairs(locs) do
        if type(list) == "table" then
            for i = 1, #list do
                if validate(list[i]) then seen[loc_key(map, list[i])] = true end
            end
        end
    end

    src.extra = src.extra or {}
    local extra_seen = {}
    for map, list in pairs(src.extra) do
        for i = 1, #list do extra_seen[map .. "|" .. json.encode(list[i])] = true end
    end

    local added, dup, skipped, kept, reasons = 0, 0, 0, 0, {}
    for map, list in pairs(by_map) do
        local normalized = norm_map(map)
        if normalized == nil or type(list) ~= "table" then
            skipped = skipped + 1
            reasons["地图条目无效"] = (reasons["地图条目无效"] or 0) + 1
        else
            map = normalized
            for i = 1, #list do
                local l, err, keep_raw = normalize_import(list[i])
                local valid = false
                if l ~= nil then valid, err = validate(l) end
                if keep_raw then
                    local key = map .. "|" .. json.encode(list[i])
                    if extra_seen[key] then
                        dup = dup + 1
                    else
                        extra_seen[key] = true
                        local dst = src.extra[map] or {}
                        src.extra[map] = dst
                        dst[#dst + 1] = list[i]
                        kept = kept + 1
                    end
                elseif not valid then
                    skipped = skipped + 1
                    reasons[err] = (reasons[err] or 0) + 1
                else
                    local key = loc_key(map, l)
                    if seen[key] then
                        dup = dup + 1
                    else
                        seen[key] = true
                        local dst = locs[map]
                        if type(dst) ~= "table" then
                            dst = {}
                            locs[map] = dst
                        end
                        dst[#dst + 1] = l
                        added = added + 1
                    end
                end
            end
        end
    end

    if added > 0 or kept > 0 then
        db_save()
        rebuild()
    end
    log(format("导入到 %s：新增 %d，重复 %d，跳过 %d", src.name, added, dup, skipped))
    if kept > 0 then log(format("  保留 %d 个不支持的行（weapon_wallbang）：不显示，导出时返回", kept)) end
    for reason, n in pairs(reasons) do
        log(format("  跳过 %d：%s", n, reason))
    end
    return added + kept
end

-- rebuild 在索引重建后调用；编辑器据此更新其列表
function update_info() end

-- ── 游戏数据（schema 字段） ─────────────────────────────────────────────
-- neverwin 中的 schema 继承不解析——指定字段声明的类。
-- schema.offset 返回 nil 而非错误，因此通过 get(offset, type) 读取。

local HS
local O = {}
local function find_offset(field, ...)
    for i = 1, select("#", ...) do
        local ok, o = pcall(schema.offset, (select(i, ...)), field)
        if ok and o then return o end
    end
end

local function resolve_offsets()
    if O.ok then return true end
    O.pin = find_offset("m_bPinPulled", "C_BaseCSGrenade")
    O.throw = find_offset("m_fThrowTime", "C_BaseCSGrenade")
    O.strength = find_offset("m_flThrowStrength", "C_BaseCSGrenade")
    O.view = find_offset("m_vecViewOffset", "C_BaseModelEntity", "C_BaseEntity", "C_BasePlayerPawn")
    -- CS2 中 m_vecViewOffset 不是 3 个 float，而是 CNetworkViewOffsetVector：z 位于 m_vecZ 偏移处
    O.view_z = find_offset("m_vecZ", "CNetworkViewOffsetVector") or 0x20
    O.movesvc = find_offset("m_pMovementServices", "C_BasePlayerPawn")
    O.duck = find_offset("m_flDuckAmount", "CCSPlayer_MovementServices")
    O.movetype = find_offset("m_MoveType", "C_BaseEntity")
    O.ok = O.pin ~= nil and O.throw ~= nil and O.strength ~= nil
    if not O.ok and not O.warned then
        O.warned = true
        log("未找到 schema 字段（pin ", tostring(O.pin), " throw ", tostring(O.throw),
            " strength ", tostring(O.strength), "）——投掷已禁用")
    end
    return O.ok
end

-- 蹲下量 0..1 和眼睛高度。m_flDuckAmount 位于 MovementServices——只能通过
-- memory 读取（"allow insecure"）；否则根据 FL_DUCKING。不使用 m_vecViewOffset：游戏中站立时
-- 读出来是 55.7 而非 64
local function read_duck(me)
    if HS.motion then
        local duck=HS.motion.duck_amount
        return duck,STAND_EYE-(STAND_EYE-DUCK_EYE)*duck
    end
    local view_z
    local duck
    if memory ~= nil and O.movesvc ~= nil and O.duck ~= nil then
        local ok, ms = pcall(me.get, me, O.movesvc, "ptr")
        if ok and type(ms) == "number" and ms ~= 0 then
            local ok2, v = pcall(memory.read, "float", ms + O.duck)
            if ok2 and is_num(v) and v >= 0 and v <= 1 then duck = v end
        end
    end
    if duck == nil then duck = band(me:flags(), 2) ~= 0 and 1 or 0 end
    if view_z == nil then view_z = STAND_EYE - (STAND_EYE - DUCK_EYE) * duck end
    return duck, view_z
end

-- 手中的手雷：武器名或 nil
local function grenade_of(wpn)
    if wpn == nil then return nil end
    local w = WEAPON_BY_CLASS[wpn:class_name()]
    if w ~= nil then return w end
    local ok, info = pcall(wpn.weapon_info, wpn)
    if ok and type(info) == "table" then
        if WEAPON_BY_DEF[info.def] then return WEAPON_BY_DEF[info.def] end
        if info.def == 42 or info.def == 59 or (type(info.def) == "number" and info.def >= 500 and info.def <= 525)
            or info.type == "knife" then return "weapon_knife" end
    end
    return nil
end

-- ── 投掷逻辑（与 CS:GO 版本 helper test#19 = Grenade Helper #106 一致，含修复）──────
--
-- #106 方案：站在点位，按住热键，拉环已拔出 -> 投掷自动播放：
-- PREPARE（等待投掷力度）-> RUN（助跑）-> THROW（跳跃）-> THROWN（释放，等待
-- 飞出）-> FINISHED（后退）。已开始的投掷会播放完毕，即使热键已松开。
-- 无后退的投掷立即结束，为避免按住热键时第二颗手雷跟着飞出，
-- 新投掷等待释放攻击键（Auto Throw 时为热键）：hold_off。
--
-- CS:GO 版本中所有关于漏洞利用（DT/HS、defensive、tickbase 偏移、choke、
-- send_packet）和传送的内容已移除——CS2/neverwin 中没有这些。因 CS2 / neverwin API 而替换的部分：
--  * cmd.in_* -> button_state：cmd:press/release + 按钮 subtick 事件（sync_buttons）；
--  * cmd.move_yaw + forwardmove -> 相对于相机的按键（PH.keys / PH.combo）：CS2 中
--    方向由相机和按键设定，命令角度不影响它（trace r12）；
--  * P-调节器接近 -> 每 tick 从 8 个方向按键中选最优，距离小于 0.65u 蹲下：
--    CS2 中模拟 forwardmove 不通过；
--  * Off / Legit / Rage 和后退——来自 helper_beta.lua；输入和角度输出——CS2 API；
--  * ui.find + override -> fx_set (config.set)：在 on_createmove 中开启/关闭；
--  * Auto Throw：在点位上，helper 代替玩家按住 LMB/RMB。

local ST_PREPARE, ST_RUN, ST_THROW, ST_THROWN, ST_FINISHED = 1, 2, 3, 4, 5

local hold_off = false -- 投掷刚结束：新投掷需在释放按键后
-- auto — Auto Throw 在点位上拉环的手雷：{ weapon, strength }
HS = { intent = {}, auto = nil }
HS.editor_color={r=255,g=66,b=84,a=255}
HS.perf = { reports = 0, active = false, cfg_reads = 0 }

-- 出手速度运行时校正：保存的点位带一个起跑偏移 start_offset（沿助跑反方向，
-- 单位 u）。正=起跑点后移、增加助跑距离，使实投出手速度追上预测；负=前移。
-- 预测与回放都从偏移起跑点起步，保证预览 = 实投目标；偏移本身由每次实投后的
-- 实测初速与预测初速之差迭代修正（见 flight 模块的 adjust_launch）。
-- 挂在 HS 上而非顶层 local，避免主 chunk 局部变量超 200 上限。
function HS._start_offset_of(raw)
    local lc = raw and raw.launch_correction
    if type(lc) == "table" and is_num(lc.start_offset) then return lc.start_offset end
    return 0
end
function HS._apply_start_offset(pos, raw, run_yaw_abs, has_run)
    local off = HS._start_offset_of(raw)
    if off == 0 or not has_run or not is_num(run_yaw_abs) then return pos end
    local a = rad(run_yaw_abs)
    return vector(pos.x - cos(a) * off, pos.y - sin(a) * off, pos.z)
end
function HS._spot_start_pos(s)
    return HS._apply_start_offset(s.pos, s.raw, s.run_yaw_abs, is_num(s.run) and s.run > 0)
end
function HS._clamp_start_offset(pos, raw, run_yaw_abs, target)
    if not is_num(run_yaw_abs) or target == nil or target == 0 then return 0 end
    local a = rad(run_yaw_abs)
    local bx, by = -cos(a), -sin(a)
    if target < 0 then bx, by = -bx, -by end
    local maxd = abs(target) + 4
    local ok, r = pcall(trace.hull, pos,
        vector(pos.x + bx * maxd, pos.y + by * maxd, pos.z),
        v(-16, -16, 0), v(16, 16, 72), { skip = nil, mask = 0xC3001, layer = 4, type = 15 })
    if ok and type(r) == "table" and is_num(r.fraction) then
        local free = maxd * r.fraction - 3
        if free <= 0 then return 0 end
        if abs(target) <= free then return target end
        return (target > 0 and 1 or -1) * free
    end
    return target
end

-- 道具寻点：外部请求的一次实投（由寻点模块触发，走原 Helper 实投流程）
local AUTO = { serial = 0 }
local function auto_finish(id, released, reason)
    if AUTO.active ~= nil and AUTO.active.id == id then
        AUTO.last = { id = id, state = released and "released" or "failed", reason = reason }
        AUTO.active = nil
        HS.auto_busy = AUTO.pending ~= nil
    end
end

-- 前三个控制窗口：阶段 CPU 时间和帧时间。不写入磁盘。
function HS.perf_cmd(t0, t1, t2, t3, t4)
    if t0 == nil then return end
    local p = HS.perf
    local controlling = pb ~= nil or (hotkey_down and selected ~= nil and not hold_off)
    if not p.active and controlling then
        p.active, p.started, p.n = true, t0, 0
        p.total, p.maximum, p.data, p.config, p.logic, p.output = 0, 0, 0, 0, 0, 0
        p.paint, p.frames, p.frame, p.cfg_start = 0, 0, 0, p.read_start or p.cfg_reads
    end
    if not p.active then return end
    p.n = p.n + 1
    local elapsed = (t4 - t0) * 1000
    p.total, p.maximum = p.total + elapsed, max(p.maximum, elapsed)
    p.data, p.config = p.data + (t1 - t0) * 1000, p.config + (t2 - t1) * 1000
    p.logic, p.output = p.logic + (t3 - t2) * 1000, p.output + (t4 - t3) * 1000
    if t4 - p.started >= 2 or (not controlling and p.n >= 3) then
        local frames = max(1, p.frames)
        log(format("[helper 性能] cmd %.2f/最大 %.2f ms | 数据 %.2f 配置 %.2f 逻辑 %.2f 输出 %.2f | 绘制 %.2f 帧 %.2f ms | 配置读取 %d | %s",
            p.total / p.n, p.maximum, p.data / p.n, p.config / p.n, p.logic / p.n, p.output / p.n,
            p.paint / frames, p.frame / frames, p.cfg_reads - p.cfg_start, HS.wait or "-"))
        p.reports, p.active = p.reports + 1, false
    end
end

function HS.perf_paint(draw)
    local p = HS.perf
    if not p.active or p.reports >= 3 then return draw() end
    local t = os.clock()
    draw()
    p.paint, p.frames = p.paint + (os.clock() - t) * 1000, p.frames + 1
    p.frame = p.frame + globals.frametime() * 1000
end

function reset_all()
    HS.launch_gate=nil
    if HS.route_jump then pcall(engine.exec, "-jump") end
    HS.route_jump = nil
    if HS.special ~= nil then HS.special.restore() end
    if HS.aa then HS.aa.restore() end
    if HS.cjump ~= nil then
        pcall(engine.exec, "-jump")
        HS.cjump, HS.cjump_up, HS.cjump_retry = nil, nil, nil
    end
    if pb ~= nil then
        if pb.auto_id ~= nil then
            auto_finish(pb.auto_id, pb.released_at ~= nil, pb.released_at ~= nil and nil or "实投在释放前被取消")
        end
        if pb.released_at ~= nil then hold_off = true end
        -- 投掷在飞出前被取消：相机回到投掷前的位置
        local c = pb.aimed and pb.cam or nil
        if c ~= nil then engine.set_view_angles(vector(c[1], c[2], 0)) end
    end
    pb = nil
end

local function button_state(cmd, b, on)
    HS.intent[b] = on
    if on then cmd:press(b) else cmd:release(b) end
end

-- #106：LMB — 强投掷（1），RMB — 弱投掷（0），两者 — 中投掷（0.5）
local function set_strength(cmd, strength)
    button_state(cmd, B.attack, strength ~= 0)
    button_state(cmd, B.attack2, strength ~= 1)
end

local function feq(a, b)
    return a ~= nil and abs(a - b) <= 0.05
end

-- 每 tick 的移动累积起来在 createmove 末尾用一个 cmd:set_move 发送：每次 set_move
-- 放入一个 subtick 步，其增量是相对上一 tick 的，一个 tick 内两次调用会叠加增量
local mv = { set = false, f = 0, l = 0 }

local function set_move(f, l)
    mv.set, mv.f, mv.l = true, f, l
end

local function set_duck(cmd, on)
    button_state(cmd, B.duck, on)
end

local function clear_move(cmd)
    set_move(0, 0)
    -- 当通过控制台按跳跃时（HS.cjump），不操作跳跃键——它由游戏控制
    if HS.cjump == nil then button_state(cmd, B.jump, false) end
    button_state(cmd, B.speed, false)
end

-- 控制台输入可能延迟 1-2 个命令。最终化的原生 API 现在
-- 保留显式跳跃边沿，因此同时管理此命令和输入回退。
local function jump_press(cn)
    if HS.cjump ~= nil then return end
    HS.cjump, HS.cjump_up = cn, nil
    local ok=pcall(engine.exec, "+jump")
    HS.tr_event(cn, ok and "jump: 命令按下 + 控制台回退" or "jump: 命令按下（控制台不可用）")
end

local function jump_release(cn)
    if HS.cjump == nil then return end
    if cn == nil or cn - HS.cjump >= 3 or cn < HS.cjump then
        pcall(engine.exec, "-jump")
        HS.cjump, HS.cjump_up, HS.cjump_retry = nil, cn, nil
        if cn ~= nil then HS.tr_event(cn, "jump: -jump") end
    end
end

-- 防止空格键卡住：我们 -jump 后命令中跳跃仍被按住，而空格
-- 物理未按下——每 4 tick 重复 -jump，在释放后监视 64 tick。
-- 不触碰玩家真实的空格（input.key_down）
local function jump_watch(cn, ub)
    local up = HS.cjump_up
    if up == nil then return end
    if cn < up or cn - up > 64 then
        HS.cjump_up = nil
        return
    end
    if cn - up < 2 or band(ub, B.jump) == 0 or input.key_down(0x20) then return end
    if HS.cjump_retry ~= nil and cn - HS.cjump_retry < 4 then return end
    HS.cjump_retry = cn
    pcall(engine.exec, "-jump")
    HS.tr_event(cn, "jump: -jump 后仍按住，再次发送 -jump")
end

-- 游戏自身在命令中放入移动 subtick 步：用户未按键，但上一次
-- 移动值（我们的）非零——游戏写入增量回到 0 的步。我们的 set_move
-- 在其上方放入同一上一次值的增量，在服务器上它们经过一个 tick 互相抵消。
-- 因此在 set_move 前移除所有移动步，保留按钮步。
-- 返回移除的步数（用于 Debug）
local function strip_move_steps(cmd)
    local ok, steps = pcall(cmd.subticks, cmd)
    if not ok or type(steps) ~= "table" or #steps == 0 then return 0 end
    local keep, removed = {}, 0
    for i = 1, #steps do
        local st = steps[i]
        -- Native set_move 设 flags=0x7f：is_button=true 也出现在移动上，
        -- 但其 button 为 0。不能将零按钮恢复为真实按钮。
        if type(st.button) == "number" and st.button ~= 0 then
            keep[#keep + 1] = st
        else
            removed = removed + 1
        end
    end
    if removed == 0 then return 0 end
    cmd:clear_subticks()
    for i = 1, #keep do
        local st = keep[i]
        pcall(cmd.add_subtick, cmd, { button = st.button, pressed = st.pressed, when = st.when or 0 })
    end
    return removed
end

-- 按钮控制包含整个时间线，不仅是最终的 state1。即使 state1 不变
-- 也移除冲突事件（例如 bhop/boost 的 release）。
local SYNC = { B.attack, B.attack2, B.duck, B.jump, B.speed, B.forward, B.back, B.left, B.right, 128, 256, B.use }
local prev_buttons, prev_touched = 0, 0

local function sync_buttons(cmd, ub)
    -- "之前"是上一个 tick 的结果，不是上一帧：createmove 每帧调用，
    -- 下一帧的 remove_button 会擦除第一帧设置的转换（跳跃
    -- 按下又立即释放——trace r15）。现在相对上一 tick 的转换
    -- 在每帧重新设置
    local cn = cmd:number()
    if SYNC.cn ~= cn then
        SYNC.cn = cn
        if SYNC.final ~= nil then prev_buttons, prev_touched = SYNC.final, SYNC.touched end
    end
    local cur = cmd:buttons()
    local touched = bxor(cur, ub)
    local ok, steps = pcall(cmd.subticks, cmd)
    if not ok or type(steps) ~= "table" then steps = {} end
    for i = 1, #SYNC do
        local b = SYNC[i]
        local was, now = band(prev_buttons, b) ~= 0, band(cur, b) ~= 0
        local wanted = HS.intent[b]
        if wanted ~= nil then
            cmd:remove_button(b) -- state1/2/3 和该按钮的所有 subtick 事件
            if wanted then cmd:press(b) end
            -- 拉环未拔出前，每 tick 重复 press：第一次可能在武器就绪前到达。
            -- 释放后同样重复 release。
            local prime = wanted and HS.pin_pending and (b == B.attack or b == B.attack2)
            local releasing = not wanted and pb ~= nil and pb.released_at ~= nil
                and (b == B.attack or b == B.attack2)
            local jump_edge=b==B.jump and wanted and HS.cjump==cn
            if was ~= wanted or prime or releasing or jump_edge then
                local name=({[B.attack]="attack",[B.attack2]="attack2",[B.duck]="duck",[B.jump]="jump",
                    [B.speed]="speed",[B.forward]="forward",[B.back]="back",[B.left]="left",[B.right]="right",[B.use]="use"})[b]
                local added,err
                if name then added,err=lineup.buttons(cmd,{[name]=wanted},0)
                elseif wanted then added=cmd:add_button(b,0)
                else added=cmd:add_subtick({button=b,pressed=false,when=0}) end
                if not added then error("Lineup API 按钮转换："..tostring(err or "无空间")) end
            end
        elseif was ~= now and band(bor(touched, prev_touched), b) ~= 0 then
            local last = nil
            for j = 1, #steps do
                local st = steps[j]
                if st.is_button and st.button == b then last = st.pressed end
            end
            if last ~= now then
                if now then
                    pcall(cmd.add_button, cmd, b, 0)
                else
                    pcall(cmd.add_subtick, cmd, { button = b, pressed = false, when = 0 })
                end
            end
        end
    end
    SYNC.final, SYNC.touched = cmd:buttons(), touched
end

-- Native API 写入基础/历史角度，不临时移动相机。
function HS.write_angles(cmd, target, silent)
    local ok, count = lineup.set_angles(cmd, target, {visible=not silent})
    if not ok then error("Lineup API 角度："..tostring(count)) end
    HS.api_history_count=count
    if pb then pb.history_count=count end
end

function HS.api_can_release(cmd)
    local state, err=lineup.command_state(cmd)
    if state==nil then error("Lineup API 命令："..tostring(err)) end
    HS.api_history_count=state.history_count
    return state.has_history and state.history_matches
end


-- 从投掷开始（跳跃）到释放攻击的命令数。Fatality：12 + delay*2（strafe_boost）。
-- 我们的跳跃在开始命令执行，12 时释放落在 CS2 跳跃快照窗口内
-- （d = now + 0.1 - stash_time <= 0.2 s，neverwin_src antiaim.cpp:334）：手雷在
-- 跳跃后 0.1 s 获取玩家速度（vz ~219）并飞得更高。Fatality 记录的弹道
-- （helper_boost_calibration.json，12 次投掷，delay 0..9）约晚 2 tick 飞出，无快照
-- （delay 0 时玩家 vz ~+37）。14 使 d = 0.219 s ——快照"过期"，与 Fatality 一致。
HS.BOOST_RELEASE_BASE = 14
function HS.release_after(s)
    if s.strafe_boost then return HS.BOOST_RELEASE_BASE + (s.delay or 0) * 2 end
    return s.delay or 0
end

-- 在跳跃时立即从 AA 获取投掷点角度（movement 路由）。以前等待 jump+0.1 s
-- （64 tick 上 6 tick），CS2 投掷参数快照来得及获取 AA pitch 89.9：trace
-- cs_italy "ice cream (anti peek)" 2026-11-09，起始速度 = 1.25*v_玩家 + 675*(向下)。
function HS.aa_capture_delay()
    return 0
end
-- 跳跃/释放前的命令余量：历史角度必须在快照前匹配
HS.ANGLE_LEAD = 2
function HS.release_window(cmd)
    if HS.exit_guard and HS.exit_guard.command==cmd:number() then return true end
    if pb==nil or pb.state==ST_FINISHED then return false end
    if pb.released_at~=nil or pb.aimed then return true end
    if pb.route then return pb.release_ready==true or
        (pb.capture_ready==true and cmd:number()>=(pb.capture_at or cmd:number())) end
    if pb.start_at==nil then return false end
    local s=pb.spot
    local delay=HS.release_after(s)
    -- 在攻击释放或早期跳跃快照前拥有角度。
    -- 实际跳跃、移动和释放命令保留其保存的时序。
    -- Fatality 从第一 tick 保持投掷点角度。我们在助跑时保留 AA，但在
    -- 跳跃（jumpthrow）或攻击释放（普通投掷）前 ANGLE_LEAD 个命令获取角度。
    local capture=pb.start_at+(pb.run_ticks or 0)
    if s.jump then return cmd:number()>=capture-HS.ANGLE_LEAD end
    return cmd:number()>=capture+max(0,delay-HS.ANGLE_LEAD)
end

-- strafe_boost + 跳跃：跳跃快照和释放之间不保持角度。当 Lua 拥有
-- 角度时，LineupFinalize 丢弃角度的 subtick 增量（native.cpp sync_model, flags&0x60），
-- 而 streafer 通过 sv_quantize_movement_input 在 subtick 上设定加速方向。
-- AA 保持关闭（HS.aa 到投掷结束才恢复），命令基础 = 相机，
-- 而在捕获时将相机设为投掷点角度（boost 始终 visible）。
HS.BOOST_CAPTURE_HOLD = 2
function HS.boost_free_at(cn)
    if pb == nil or pb.route or pb.state ~= ST_THROWN or pb.released_at ~= nil or not pb.aimed then return false end
    local s = pb.spot
    if not s.strafe_boost or not s.jump or pb.jump_observed_at == nil or pb.throw_at == nil then return false end
    local release = pb.throw_at + (pb.release_after or 0)
    return cn >= pb.jump_observed_at + HS.BOOST_CAPTURE_HOLD and cn < release - HS.ANGLE_LEAD
end
function HS.boost_free(cmd) return HS.boost_free_at(cmd:number()) end

-- Streafer（在 Lua 之前）从相机 yaw 获取方向。Fatality 相对于锁定视角
-- 按住助跑按键，即沿世界助跑 yaw 加速——将相机设到那里。相机
-- 在下一命令被 streafer 读取，因此在窗口前一 tick 设置。
function HS.boost_camera(s)
    local y = s.run_yaw_abs or pb.spot.run_yaw_abs or s.yaw
    engine.set_view_angles(vector(s.pitch, normalize_yaw(y), 0))
end

local function aim(cmd, s)
    if not HS.release_window(cmd) then return true end
    if HS.boost_free(cmd) then
        HS.boost_camera(s)
        return true
    end
    if not HS.aa.begin(cmd:number()) then return false end
    -- boost 跳跃：streafer 沿相机引导，因此相机 = 投掷点角度
    local silent = pb.silent and not (s.strafe_boost and s.jump)
    local pre_free = s.strafe_boost and HS.boost_free_at(cmd:number() + 1)
    if not pb.aimed then
        local cam = engine.view_angles()
        if not silent then pb.cam = cam and { cam.x, cam.y } or nil end
        pb.aimed = true
        pb.angle_owned_at=cmd:number()
        pb.angle_reason=(pb.capture_ready or pb.spot.jump) and "跳跃参数捕获" or "攻击释放"
    end
    local v = vector(s.pitch, s.yaw, 0)
    HS.write_angles(cmd, v, silent or pre_free)
    if pre_free then HS.boost_camera(s) end
    return true
end

-- 手雷已释放并等待飞出（如 #106）
local function is_grenade_being_thrown(g, cmd)
    if g == nil or g.pin == nil then return false end
    if g.pin and not (cmd:has(B.attack) or cmd:has(B.attack2)) then return false end
    local t = g.throw
    return t ~= nil and t > 0 and t < globals.curtime() + 1
end

-- ── 按键移动 ───────────────────────────────────────────────────────
-- CS2 中方向由相机和按键设定（forwardmove/leftmove ±1 + IN_*），命令角度
-- 不影响它（trace r12：命令看向点位，玩家沿相机移动）。因此
-- 像玩家 WASD 一样移动：从相机 45° 间隔的 8 个方向。Native set_move 在
-- sv_quantize_movement_input 时发送"前进" + yaw subtick 旋转，服务器
-- 不考虑——在调用期间在客户端切换此 cvar（cvar:set_bool / :restore，
-- 仅客户端内存值），native 像键盘一样写入 forwardmove/leftmove 和 IN_*。
-- ±1 的值服务器量化不改变。
-- tick 物理——CS2 的 walk_move（restored/features/movement/engine.cpp）：摩擦，然后加速，
-- 路径——按 tick 平均速度。函数在 PH 中：主区块局部变量几乎 200 个。
-- hold — 到达点位（POS_TOL）：超过此值前它是"我们的"；
-- settle — 在 hold 以内但未到 POS_TOL 旋转这么多 tick——也视为到达
local PH = {
    accel = 5.5, friction = 5.2, stopspeed = 80, quant = true, qcv = nil, next = 0, crouch = 0.65,
    hold = 0.4, settle = 32, dec = nil,
    wasd = bor(B.forward, B.back, B.left, B.right),
}

-- 无输入下到完全停止的距离
function PH.stop_dist(v, dt)
    local d = 0
    for _ = 1, 256 do
        if v < 0.1 then break end
        local nv = max(0, v - max(v, PH.stopspeed) * PH.friction * dt)
        d = d + (v + nv) * 0.5 * dt
        v = nv
    end
    return d
end

-- 此 tick 后将停在哪里（相对 origin 的偏移）：沿 (wx, wy) 完全输入
-- 或无输入（wx = nil）；第三个——tick 结束时的速度
function PH.rest(vx, vy, wx, wy, rate, wish, dt)
    local ax, ay = vx, vy
    local sp = sqrt(vx * vx + vy * vy)
    if sp >= 0.1 then
        local k = max(0, sp - max(sp, PH.stopspeed) * PH.friction * dt) / sp
        ax, ay = vx * k, vy * k
    end
    if wx ~= nil then
        local add = wish - (ax * wx + ay * wy)
        if add > 0 then
            add = min(add, rate * dt)
            ax, ay = ax + wx * add, ay + wy * add
        end
    end
    local px, py = (vx + ax) * 0.5 * dt, (vy + ay) * 0.5 * dt
    local s2 = sqrt(ax * ax + ay * ay)
    if s2 >= 0.1 then
        local d = PH.stop_dist(s2, dt)
        px, py = px + ax / s2 * d, py + ay / s2 * d
    end
    return px, py, s2
end

local function cvar_num(name, def, lo, hi)
    local ok, cv = pcall(cvar.find, name)
    if not ok or cv == nil then return def end
    local ok2, v = pcall(cv.get_float, cv)
    if ok2 and is_num(v) and v >= lo and v <= hi then return v end
    return def
end

-- 每秒一次：服务器物理和量化 cvar（在 set_move 期间切换）
local function update_phys()
    if tick < PH.next then return end
    PH.next = tick + 64
    PH.accel = cvar_num("sv_accelerate", 5.5, 0.1, 100)
    PH.friction = cvar_num("sv_friction", 5.2, 0.1, 100)
    PH.stopspeed = cvar_num("sv_stopspeed", 80, 1, 1000)
    local ok, cv = pcall(cvar.find, "sv_quantize_movement_input")
    if ok and cv ~= nil then
        PH.qcv = cv
        local ok2, q = pcall(cv.get_bool, cv)
        if ok2 and type(q) == "boolean" then PH.quant = q end
    else
        PH.qcv, PH.quant = nil, false
    end
end

local function max_speed_now()
    local ok, v = pcall(engine.max_speed)
    if not ok or not is_num(v) or v <= 0 or v > 1000 then return 250 end
    return v
end

-- 跳跃：离地后多少 tick 到顶点（来自 sv_jump_impulse / sv_gravity：客户端
-- 棋子垂直速度为零，无法据此找顶点），以及 t tick 后相对于离地点的高度。
-- jump_lag — 控制台 +jump 多少 tick 后到达游戏（trace r17: 1）
PH.jump_lag = 1

function PH.apex_ticks()
    local dt = globals.interval()
    if not is_num(dt) or dt <= 0 or dt > 0.1 then dt = 1 / 64 end
    local impulse = cvar_num("sv_jump_impulse", 301.993377, 1, 10000)
    local gravity = cvar_num("sv_gravity", 800, 1, 10000)
    return floor(impulse / gravity / dt + 0.5), impulse, gravity, dt
end

function PH.jump_height(t)
    local _, v0, g, dt = PH.apex_ticks()
    local s = t * dt
    return v0 * s - 0.5 * g * s * s
end

-- 按键（forward, left 取自 -1/0/1），最接近方向 rel（相机度数，+ 向左）
function PH.combo(rel)
    local a = rad(floor(normalize_yaw(rel) / 45 + 0.5) * 45)
    return floor(cos(a) + 0.5), floor(sin(a) + 0.5)
end

-- 按键 -> 命令（来自 on_createmove，每帧一次，strip_move_steps 之后）
function PH.send(cmd, f, l)
    local camera=engine.view_angles()
    if camera==nil then error("Lineup API 移动：相机不可用") end
    -- 现有行走/恢复规划器输出相对于相机的 f/l。一次性恢复
    -- 预期的世界向量；API 将其转换为实际命令基础。
    local speed=min(1,sqrt(f*f+l*l))
    local world_yaw=normalize_yaw(camera.y+(speed>0 and deg(atan2(l,f)) or 0))
    local basis=HS.release_window(cmd) and "command" or "camera"
    -- 保持确认的接近规划器不变。回放需要释放前和释放期间的
    -- 精确世界移动，包括量化服务器。
    local exact=(pb~=nil and pb.state~=ST_FINISHED)
        or (HS.exit_guard~=nil and HS.exit_guard.command==cmd:number())
    local ok,result=lineup.move(cmd,world_yaw,speed,basis,{exact=exact})
    if not ok then error("Lineup API 移动："..tostring(result),0) end
    HS.api_movement=result
    HS.api_moving=speed>0.000001
    if HS.api_moving then HS.api_stop_cn=nil end
end

-- 按键接近：每 tick 从 8 个方向和"不按"中选使停止后
-- 离点位最近的。距离小于 0.65u——蹲下：一 tick 输入携带约 0.13u（蹲）
-- 而非约 0.7u（站）（蹲下立即将加速削减到 0.34）。
function PH.keys(cmd, me, origin, target, duck_spot, ub, duck_amount)
    -- 决策——每 tick 一次。createmove 每帧调用，同一 tick 的后续帧
    -- 位置已被我们自己输入的预测移动：据此重新计算会在 tick 内
    -- 来回拨动按键（trace r14）。tick 的其余帧重复第一个决策
    local cn = cmd:number()
    local dec = PH.dec
    if dec ~= nil and dec.cn == cn then
        if dec.crouch then
            set_duck(cmd, true)
        elseif not duck_spot then
            set_duck(cmd, false)
        end
        local cam=engine.view_angles()
        if dec.world_yaw and cam then
            local d=rad(normalize_yaw(dec.world_yaw-cam.y))
            return set_move(cos(d)*dec.speed,sin(d)*dec.speed)
        end
        return set_move(dec.f, dec.l)
    end

    local dx, dy = target.x - origin.x, target.y - origin.y
    local dist = sqrt(dx * dx + dy * dy)
    local crouch = dist >= POS_TOL and dist < PH.crouch
    if crouch then
        set_duck(cmd, true)
    elseif not duck_spot then
        set_duck(cmd, false)
    end

    local cam = engine.view_angles()
    local max_speed = max_speed_now()
    local dt = globals.interval()
    if not is_num(dt) or dt <= 0 or dt > 0.1 then dt = 1 / 64 end
    local vel = me:velocity()
    local vx, vy = vel.x, vel.y
    if cam == nil or not is_num(vx) or not is_num(vy) or abs(vx) == math.huge or abs(vy) == math.huge then
        return set_move(0, 0)
    end
    -- CS2 加速：按住蹲下（即使未完全过渡）——250 的 0.34，站立——到
    -- 武器速度；速度上限——取决于蹲下深度
    local duck = max(0, min(1, duck_amount or 0))
    local ducking = crouch or duck > 0 or (duck_spot and (dist < 1 or band(ub, B.duck) ~= 0))
    local wish = max_speed * (1 - 0.66 * duck)
    local rate = (ducking and 0.34 * 250 or min(250, max_speed)) * PH.accel

    local rx, ry, rs = PH.rest(vx, vy, nil, nil, rate, wish, dt)
    local best = sqrt((dx - rx) ^ 2 + (dy - ry) ^ 2)
    local bf, bl, bs = 0, 0, rs
    mv.vdes, mv.crouch = best, crouch
    for k = -3, 4 do
        local rel = k * 45
        local a = rad(cam.y + rel)
        local px, py, ps = PH.rest(vx, vy, cos(a), sin(a), rate, wish, dt)
        local e = sqrt((dx - px) ^ 2 + (dy - py) ^ 2)
        if e < best - 0.005 then
            best, bs = e, ps
            bf, bl = PH.combo(rel)
        end
    end
    mv.need, mv.pred = best, bs
    local magnitude=sqrt(bf*bf+bl*bl)
    PH.dec = { cn = cn, f = bf, l = bl, crouch = crouch,
        speed=magnitude,world_yaw=magnitude>0 and normalize_yaw(cam.y+deg(atan2(bl,bf))) or nil }
    set_move(bf, bl)
end

HS.core={version="lineup-api-v1.0.8-late-aa-preview",recording=nil}

function HS.core.launch_ready(cmd,me,s,wpn,g,duck)
    local m=HS.motion
    local reason=not m and "移动状态不可用"
        or m.duck_transition and "蹲下过渡"
        or (abs(duck-(s.duck and 1 or 0))>.001) and "蹲下"
        or m.stamina>.01 and "体力恢复"
        or m.velocity_modifier<.999 and "移动惩罚"
        or (not me:on_ground() and HS.move_type~=9) and "地面"
        or me:velocity():length()>=2 and "停止中"
        or (g and not g.pin) and "拉环"
    local gate=HS.launch_gate
    if not gate or gate.command~=cmd:number() or gate.spot~=s or gate.weapon~=wpn:address() then
        gate={command=cmd:number(),spot=s,weapon=wpn:address(),eligible=HS.first_callback and not reason}
        HS.launch_gate=gate
    end
    if reason then gate.eligible=false;return false,reason end
    if not gate.eligible then return false,"等待下一个完整命令" end
    return true
end

function HS.core.capture_exit(cmd)
    if pb==nil or not pb.aimed then return end
    local s=pb.command_spot or pb.spot
    local cam=engine.view_angles()
    local speed=mv.set and min(1,sqrt(mv.f*mv.f+mv.l*mv.l)) or 0
    local world_yaw=cam and normalize_yaw(cam.y+(speed>0 and deg(atan2(mv.l,mv.f)) or 0)) or s.yaw
    if not mv.set then
        if pb.run_ticks then speed,world_yaw=1,pb.spot.run_yaw_abs
        elseif pb.route and HS.api_movement then
            speed,world_yaw=HS.api_movement.speed or 0,HS.api_movement.world_yaw or s.yaw
        end
    end
    HS.exit_guard={command=cmd:number(),angles=vector(s.pitch,s.yaw,0),silent=pb.silent,
        restore_camera=pb.cam,duck=pb.spot.duck,
        speed=speed,world_yaw=world_yaw}
    pb.cam=nil
    HS.tr_event(cmd:number(),"手动退出：在此命令的所有回调中保持释放角度")
end

function HS.core.expire_exit(cmd)
    local g=HS.exit_guard
    if g==nil or (cmd and cmd:number()==g.command) then return end
    HS.exit_guard=nil
    HS.aa.restore(true)
    if g.restore_camera then engine.set_view_angles(vector(g.restore_camera[1],g.restore_camera[2],0)) end
end

function HS.core.apply_exit(cmd,movement)
    local g=HS.exit_guard
    if not g or g.command~=cmd:number() then return end
    if not HS.aa.begin(cmd:number()) then error("Lineup API：退出命令反自瞄覆盖失败") end
    HS.write_angles(cmd,g.angles,g.silent)
    if movement then
        local cam=engine.view_angles();local rel=rad(g.world_yaw-cam.y)
        set_move(cos(rel)*g.speed,sin(rel)*g.speed)
        button_state(cmd,B.attack,false);button_state(cmd,B.attack2,false)
        button_state(cmd,B.duck,g.duck==true)
    end
end

function HS.core.hand_exit(cmd,me,wpn,g)
    if pb == nil or pb.released_at == nil or cmd:number() <= pb.released_at then return false end
    if wpn == nil or wpn:address() ~= pb.weapon then return true end
    if g == nil then return false end
    local t=g.throw or 0
    if is_num(t) and t > 0 then pb.saw_throw_time=true; pb.spawn_time=t end
    if not g.pin and t == 0 and pb.saw_throw_time then return true end
    return HS.flight.launched(pb.launch_watch,me)
end

function HS.core.route_jump(cmd,on)
    if HS.route_jump~=on then
        pcall(engine.exec,on and "+jump" or "-jump")
        HS.route_jump=on
    end
    button_state(cmd,B.jump,on)
end

function HS.core.route_settings(settings)
    local k=HS.special.keys
    local d={}
    local function add(key,value,required)
        local ok,actual=pcall(config.get,key)
        if ok and type(actual)==type(value) then d[key]=value
        elseif required then return false,"移动设置不可用："..key end
        return true
    end
    local air=(tonumber(settings.autostrafer) or 0)>0
    local ok,reason=add(k.air,air,air)
    if not ok then return nil,reason end
    if air then
        ok,reason=add(k.boost,HS.boost_subticks(tonumber(settings.autostrafer_boost) or 100),true)
        if not ok then return nil,reason end
        -- streafer 在 Lua 之前运行，看不到记录的路由按键：方向按 view
        add(k.mkeys,true,false);add(k.view,true,false)
        add(k.holdjump,false,false);add(k.shiftstop,false,false)
    end
    for _,pair in ipairs({{k.stop,"standalone_quick_stop"},{k.jumpbug,"jumpbug"},{k.edge,"edge_jump"}}) do
        local value=settings[pair[2]]==true
        ok,reason=add(pair[1],value,value)
        if not ok then return nil,reason end
    end
    return d
end

function HS.core.release_route(cmd)
    clear_move(cmd)
    for _,key in ipairs({B.attack,B.attack2,B.jump,B.duck,B.forward,B.back,128,256,B.left,B.right,B.speed,B.use}) do
        button_state(cmd,key,false)
    end
end

function HS.core.stop_route(cmd,wpn,g,reason)
    if reason==nil and pb and pb.launch_done then HS.core.capture_exit(cmd) end
    local mask=pb and pb.route_buttons or 0
    local pending=pb and wpn and wpn:address()==pb.weapon and g and g.pin and band(mask,bor(B.attack,B.attack2))~=0
        and {weapon=wpn:address(),strength=band(mask,B.attack)==0 and 0 or (band(mask,B.attack2)==0 and 1 or .5)} or nil
    reset_all()
    HS.core.release_route(cmd)
    HS.auto,hold_off=pending,true
    if pending then set_strength(cmd,pending.strength) end
    HS.wait=reason or "移动完成"
end

function HS.core.play_route(cmd,me,wpn,wname,g,ub)
    local s,cn=pb.spot,cmd:number()
    local changed=wpn==nil or wpn:address()~=pb.weapon or wname~=s.weapon
    if not hotkey_down or (changed and (s.weapon=="weapon_knife" or pb.released_at==nil)) then
        return HS.core.stop_route(cmd,wpn,g,"移动停止")
    end
    local index=cn-pb.route_start+1
    local step=pb.route[index]
    if step==nil or index<1 then
        if index>#pb.route and pb.released_at and not pb.launch_done and cn<=pb.deadline then
            if HS.core.hand_exit(cmd,me,wpn,g) then
                pb.launch_done=true
                return HS.core.stop_route(cmd,wpn,g)
            end
            clear_move(cmd)
            button_state(cmd,B.attack,false); button_state(cmd,B.attack2,false)
            HS.core.route_jump(cmd,false)
            pb.command_spot=pb.command_spot or s
            aim(cmd,pb.command_spot)
            HS.wait="移动：等待手动退出"
            return
        end
        return HS.core.stop_route(cmd,wpn,g)
    end
    if pb.route_native==nil then
        local d,reason=HS.core.route_settings(s.settings or {})
        if not d then return HS.core.stop_route(cmd,wpn,g,reason) end
        pb.route_native={native_overrides=d}
    end
    local applied,reason=HS.special.apply(pb.route_native,cn)
    if not applied then return HS.core.stop_route(cmd,wpn,g,reason) end
    local mask=step.buttons or 0
    if changed then mask=band(mask,bnot(bor(B.attack,B.attack2))) end
    local previous=pb.route_buttons or 0
    local release=not changed and g and pb.released_at==nil
        and band(previous,bor(B.attack,B.attack2))~=0 and band(mask,bor(B.attack,B.attack2))==0
    if not changed and g and pb.released_at==nil and band(mask,B.jump)~=0
        and band(previous,B.jump)==0 and (g.pin or band(mask,bor(B.attack,B.attack2))~=0) then
        pb.capture_ready=true
        pb.capture_at=pb.capture_at or (cn+HS.aa_capture_delay())
    end
    if release and not HS.aa.prepare() then
        return HS.core.stop_route(cmd,wpn,g,"移动停止：反自瞄覆盖不可用")
    end
    if release then
        pb.release_ready=true
        local a=step.viewangles
        if not aim(cmd,{pitch=a[1],yaw=a[2]}) then
            return HS.core.stop_route(cmd,wpn,g,"移动停止：反自瞄覆盖不可用")
        end
        if not HS.api_can_release(cmd) then
            return HS.core.stop_route(cmd,wpn,g,"移动停止：输入历史不可用")
        end
    end
    for _,key in ipairs({B.attack,B.attack2,B.duck,B.forward,B.back,128,256,B.left,B.right,B.speed,B.use}) do
        button_state(cmd,key,band(mask,key)~=0)
    end
    HS.core.route_jump(cmd,band(mask,B.jump)~=0)
    if release then
        pb.released_at,pb.release_time,HS.released_cn=cn,globals.curtime(),cn
        pb.deadline=cn+max(128,#pb.route)
        HS.flight.arm(s.raw,me)
    end
    if pb.released_at and not pb.launch_done then
        pb.launch_done=HS.core.hand_exit(cmd,me,wpn,g)
    end
    local a=step.viewangles
    pb.command_spot={pitch=a[1],yaw=a[2]}
    aim(cmd,pb.command_spot)
    local cam=engine.view_angles()
    local rel=rad(a[2]-(cam and cam.y or a[2]))
    local f,l=step.forwardmove or 0,step.leftmove or 0
    local length=sqrt(f*f+l*l)
    if length>1 then f,l=f/length,l/length end
    set_move(f*cos(rel)-l*sin(rel),f*sin(rel)+l*cos(rel))
    pb.route_buttons=mask
    HS.wait=format("移动 %d/%d",index,#pb.route)
end


-- 移动记录使用与 Fatality helper 相同的帧格式。
do
    local C=HS.core
    local owned=bor(B.attack,B.attack2,B.jump,B.duck,B.forward,B.back,128,256,B.left,B.right,B.speed)
    function C.record_settings()
        local k=HS.special.keys
        local function get(key,default)
            local ok,value=pcall(config.get,key)
            if ok and type(value)==type(default) then return value end
            return default
        end
        return {autostrafer=get(k.air,false) and 10 or 0,
            autostrafer_turn_angle=50,
            autostrafer_boost=get(k.boost,100),standalone_quick_stop=get(k.stop,false),
            jumpbug=get(k.jumpbug,false),edge_jump=get(k.edge,false)}
    end
    function C.record_cancel(reason)
        C.recording,HS.recording,HS.rec_text=nil,false,nil
        if reason then log(reason) end
    end
    function C.record_finish()
        local r=C.recording
        if r==nil then return false end
        C.record_cancel()
        if not r.lineup or #r.frames==0 then log("移动记录为空") return false end
        local l=r.lineup
        l.movement,l.settings,l.points,l.tickrate=r.frames,r.settings,r.points,r.rate
        l.grenade,l.detonate_position,l.flight_complete=nil,nil,false
        l.description=format("sv_airaccelerate %.3g",r.airaccelerate)
        if r.callback then r.callback(l) end
        return true,l
    end
    function C.record_begin(name,callback)
        if pb or HS.auto or HS.recording then return false,"请先完成当前投掷或记录" end
        if HS.release_features and not HS.release_features() then return false,"正在恢复原生设置" end
        local dt=globals.interval()
        if not is_num(dt) or dt<=0 then dt=1/64 end
        C.recording={name=name or "移动",callback=callback,frames={},points={},
            settings=C.record_settings(),rate=floor(1/dt+.5),map=cur_map,
            airaccelerate=cvar_num("sv_airaccelerate",12,0,10000)}
        HS.recording,HS.rec_text=true,"REC：站立不动，然后移动；按 Record Throw 结束"
        return true
    end
    function C.record_tick(cmd,me,wname,duck_amount)
        local r=C.recording
        if r==nil then return end
        local recovery=r.lineup and r.lineup.weapon~="weapon_knife" and r.released
        if r.map~=cur_map or not me:alive() or wname==nil and not recovery then return C.record_cancel("移动记录已取消") end
        local cn=cmd:number()
        if r.last_cn==cn then return end
        if r.last_cn and cn<r.last_cn then return C.record_cancel("移动记录已取消：命令重置") end
        r.last_cn=cn
        local a=cmd:view_angles()
        if a==nil then return end
        if r.started==nil and me:velocity():length2d()<2 then
            local p=me:origin()
            r.lineup={name=r.name,weapon=wname,position={p.x,p.y,p.z},viewangles={a.x,a.y},
                duck=duck_amount>.5 or nil}
        end
        if not r.lineup then return end
        if wname~=r.lineup.weapon and not recovery then return C.record_cancel("移动记录已取消：武器变更") end
        local mask=band(cmd:buttons(),owned)
        local f,l=cmd:move()
        if band(r.previous_buttons or 0,bor(B.attack,B.attack2))~=0 and band(mask,bor(B.attack,B.attack2))==0 then r.released=true end
        r.previous_buttons=mask
        if r.started==nil and mask==0 and abs(f or 0)<.001 and abs(l or 0)<.001 then return end
        if r.started==nil then r.started=cn end
        local index=cn-r.started+1
        if index>8192 then C.record_finish() return end
        -- 缺失的命令输入未知；绝不通过追加后续帧来压缩时间。
        if index~=#r.frames+1 then return C.record_cancel("移动记录中断：命令缺失") end
        r.frames[index]={viewangles={a.x,a.y},buttons=mask~=0 and mask or nil,
            forwardmove=f~=0 and f or nil,leftmove=l~=0 and l or nil}
        local p=me:origin(); r.points[index]={p.x,p.y,p.z}
        HS.rec_text=format("REC：移动 %d 帧；按 Record Throw 结束",index)
    end
end

local function pb_start(s, wpn, cn)
    local dt = globals.interval()
    if not is_num(dt) or dt <= 0 or dt > 0.1 then dt = 1 / 64 end
    -- 助跑记录在 64 tick 上——按服务器 tickrate 缩放（如 #106 中的 tickrates）
    local run_ticks = s.run and floor(s.run / 64 / dt + 0.5) or nil
    local cam = engine.view_angles()
    local silent = S.silent == true
    HS.held, HS.near_since = nil, nil -- 投掷后再次精确接近点位
    pb = {
        spot = (function() local copy={} for k,v in pairs(s) do copy[k]=v end return copy end)(),
        native_spot = s,
        state = ST_PREPARE,
        weapon = wpn:address(),
        begin = cn,
        deadline = cn + (run_ticks or 0) * 2 + HS.release_after(s) + 128,
        route = s.movement, route_start = s.movement and cn or nil,
        run_ticks = run_ticks,
        silent = silent,
        -- 投掷后将相机恢复到哪里（仅非静默：此时 aim 转动它）
        cam = (not silent and cam ~= nil) and { cam.x, cam.y } or nil,
        rec_ticks = floor((min(32, s.run or 16) + 13 + ((s.strafe_boost or s.rec_jump) and 10 or 0)) / 64 / dt + 0.5),
    }
    local pawn=entity.local_pawn()
    pb.launch_snapshot={command=cn,position=HS.tr_vec(pawn:origin()),target={s.pos.x,s.pos.y,s.pos.z},
        angles={s.pitch,s.yaw},run_ticks=run_ticks,delay=s.delay,boost=s.strafe_boost,motion=HS.motion,
        speed=pawn:velocity():length(),camera=HS.tr_vec(cam)}
    pb.launch_watch=HS.flight.watch(entity.local_pawn(),s.weapon)
end

-- 手雷飞出：之后仅后退，相机回到投掷前的位置
local function pb_finish(cmd)
    HS.core.capture_exit(cmd)
    HS.aa.restore()
    pb.state = ST_FINISHED
    local c = pb.aimed and pb.cam or nil
    if c ~= nil then
        pb.cam = nil
        engine.set_view_angles(vector(c[1], c[2], 0))
    end
    -- 撤消已在此命令开始时应用的角度锁定，使
    -- 第三人称模型在确认手动退出后立即返回。
    local cam = not HS.exit_guard and pb.aimed and engine.view_angles() or nil
    if cmd ~= nil and cam ~= nil then
        HS.write_angles(cmd, cam, pb.silent)
    end
end

-- strafe_boost：玩家在投掷点跳跃后处于空中且手雷仍在手中
function HS.boost_air(me)
    if pb == nil or pb.route or pb.state ~= ST_THROWN or not pb.spot.strafe_boost then return false end
    if me == nil or me:on_ground() then return false end
    return pb.launch_done ~= true
end

local function recover(cmd, me, s, yaw)
    clear_move(cmd)
    local cam = engine.view_angles()
    local rel = rad(yaw - (cam and cam.y or yaw))
    set_move(cos(rel), sin(rel))
    if s.rec_jump and me:on_ground() then jump_press(cmd:number()) end
    set_duck(cmd, s.rec_duck)
end

-- Fatality 风格的命令状态机，适配此客户端的命令 API。
-- 状态机启动后，相机角度不再作为投掷目标。
local function playback(cmd, me, wpn, g, ub)
    local s, cn = pb.spot, cmd:number()
    if pb.route then return HS.core.play_route(cmd,me,wpn,grenade_of(wpn),g,ub) end
    if pb.state ~= ST_FINISHED and (wpn == nil or g == nil or wpn:address() ~= pb.weapon) then
        if pb.released_at == nil then return reset_all() end
        pb_finish(cmd)
    end
    if pb.state ~= ST_FINISHED and cn > pb.deadline then
        local pending = g and g.pin and pb.released_at == nil
            and {weapon=wpn:address(),strength=s.strength} or nil
        reset_all(); HS.auto,hold_off=pending,true
        if pending then set_strength(cmd,pending.strength) end
        HS.wait="投掷停止：发射确认超时"
        HS.tr_event(cn,HS.wait)
        return
    end
    if pb.state ~= ST_FINISHED then
        clear_move(cmd); set_duck(cmd,s.duck)
        if not aim(cmd,s) then
            if pb.released_at == nil then set_strength(cmd,s.strength) end
            HS.wait="反自瞄覆盖"
            return
        end
    end
    if s.jump and pb.throw_at and not pb.jump_observed_at and not me:on_ground()
        and me:velocity().z>0 then pb.jump_observed_at=cn end
    if pb.state == ST_PREPARE then
        set_strength(cmd,s.strength)
        HS.wait="力度 / 蹲下"
        if not g.pin or not feq(g.strength,s.strength)
            or abs(read_duck(me)-(s.duck and 1 or 0))>=.01 then return end
        pb.state,pb.start_at=ST_RUN,cn
    end
    if pb.state == ST_RUN and cn-pb.start_at >= (pb.run_ticks or 0) then
        pb.state,pb.throw_at=ST_THROWN,cn
        pb.release_after=HS.release_after(s)
        if s.jump then jump_press(cn) end
        HS.tr_event(cn,format("Fatality 投掷开始：助跑 %d，延迟 %d",pb.run_ticks or 0,pb.release_after))
    end
    if pb.state == ST_RUN or pb.state == ST_THROWN then
        if HS.boost_air(me) then
            -- 空中 strafe_boost：移动完全由 nl_movement.air_strafe（Subticks = boost）处理。
            -- 它在我们的 Lua 之前运行并放入带 view 旋转的 subtick 步。因此：
            --  * 上面的 clear_move 设置了 set_move(0,0)——我们重置它，否则 strip_move_steps +
            --    lineup.move 会擦除它的步（trace cs_italy "ice cream (anti peek)"：245 u/s）；
            --  * 不触碰移动按键：sync_buttons 中的 remove_button 会擦除它的事件。
            mv.set = false
            HS.intent[B.forward],HS.intent[B.back],HS.intent[B.left],HS.intent[B.right]=nil,nil,nil,nil
        elseif pb.run_ticks then
            local cam=engine.view_angles()
            local d=rad(s.run_yaw_abs-(cam and cam.y or s.run_yaw_abs))
            set_move(cos(d),sin(d)); button_state(cmd,B.speed,s.run_speed)
        end
        if pb.state == ST_RUN or cn-pb.throw_at < pb.release_after then
            set_strength(cmd,s.strength)
        else
            if not aim(cmd,s) then
                set_strength(cmd,s.strength);HS.wait="反自瞄覆盖";return
            end
            if pb.released_at==nil and not HS.api_can_release(cmd) then
                set_strength(cmd,s.strength)
                HS.wait="Lineup API：等待输入历史"
                return
            end
            button_state(cmd,B.attack,false); button_state(cmd,B.attack2,false)
            if pb.released_at == nil then
                pb.released_at,pb.release_time,HS.released_cn=cn,globals.curtime(),cn
                -- 超时仅是中止；绝不将猜测的时间视为手动退出。
                pb.deadline=cn+max(128,floor(2/globals.interval()))
                HS.flight.arm(s.raw,me)
                pb.diag_at=cn+2
                HS.tr_event(cn,"Fatality 释放：命令角度保持拥有直到手动退出")
            end
            -- 出手时（预测快照的同一 tick）打印真实玩家状态与预测快照的差值，
            -- 直接判断偏差来自位置还是速度。（静默 AA 下 cmd:view_angles 不是
            -- 实际投掷角度，因此不打印视角，避免误判。）
            local rp=s.raw and s.raw.release_player
            if pb.diag_at==cn and pb.diag_done~=true and type(rp)=="table"
                and type(rp.player_position)=="table" and type(rp.player_velocity)=="table" then
                pb.diag_done=true
                local o,v=me:origin(),me:velocity()
                log(format("[实测对比] 出手时玩家位置差 (%.2f, %.2f, %.2f) · 速度差 (%.1f, %.1f, %.1f) · 实测|v|=%.1f 预测|v|=%.1f",
                    o.x-rp.player_position[1],o.y-rp.player_position[2],o.z-rp.player_position[3],
                    v.x-rp.player_velocity[1],v.y-rp.player_velocity[2],v.z-rp.player_velocity[3],
                    sqrt(v.x*v.x+v.y*v.y+v.z*v.z),
                    sqrt(rp.player_velocity[1]^2+rp.player_velocity[2]^2+rp.player_velocity[3]^2)))
            end
        end
        HS.wait=pb.released_at and "等待手动退出" or "助跑 / 投掷延迟"
        if pb.released_at ~= nil and HS.core.hand_exit(cmd,me,wpn,g) then pb_finish(cmd) end
    end
    if pb.state == ST_FINISHED then
        if HS.exit_guard and HS.exit_guard.command==cn then return end
        HS.wait="恢复"
        if s.rec_yaw_abs == nil or band(ub,MOVE_KEYS) ~= 0 then return reset_all() end
        pb.rec_at=pb.rec_at or cn
        if cn-pb.rec_at > pb.rec_ticks then return reset_all() end
        recover(cmd,me,s,s.rec_yaw_abs)
    end
end

-- beta 引导到按 FOV 选择的投掷点，包括在共享标记内。
-- 地面保留 CS2 调节器；梯子使用 beta 的 Z/Y 按键分支。
local function walk_to(cmd, me, origin, c, s, ub, duck_amount)
    if band(ub, MOVE_KEYS) ~= 0 then return end
    -- 目标 = 起跑偏移后的实际起跑点（无偏移时即投掷点本身）
    local target = HS._spot_start_pos(s)
    local dist = origin:dist(target)
    local dist_2d = origin:dist2d(target)
    if dist_2d < 0.5 and dist > 0.08 and dist < 5 then dist = dist_2d end
    -- 起跑偏移时需要引导到更远的起跑点；无偏移保持原 32u 精调范围
    local reach = (HS._start_offset_of(s.raw) ~= 0) and 256 or 32
    if dist >= reach or dist < 0.05 then return end

    if HS.move_type == 9 then
        local dz, dy = target.z - origin.z, target.y - origin.y
        local f = abs(dz) > 0.45 and (dz > 0 and 1 or -1) or 0
        local l = abs(dy) > 0.45 and (dy > 0 and 1 or -1) or 0
        set_move(f, l)
        button_state(cmd, B.speed, f ~= 0 or l ~= 0)
        set_duck(cmd, f ~= 0 or l ~= 0 or s.duck)
        return
    end
    if s.duck and dist < 1 then set_duck(cmd, true) end
    if not s.duck and band(ub, B.duck) ~= 0 then set_duck(cmd, false) end
    button_state(cmd, B.speed, false)
    PH.keys(cmd, me, origin, target, s.duck, ub, duck_amount)
end

-- beta 的瞄准模式。决策对同一命令的帧重复，
-- 以使瞄准速度不依赖此 tick 中 createmove 的调用次数。
function HS.align(cmd, s)
    if S.aim_mode == 2 then return s.is_on_fov end
    local cam = engine.view_angles()
    if cam == nil then return false end
    local dp, dy = s.pitch - cam.x, normalize_yaw(s.yaw - cam.y)
    local error_angle = sqrt(dp * dp + dy * dy)
    if error_angle <= 0.3 then return true end
    if S.aim_mode ~= 1 or error_angle > S.fov then return false end
    local cached = HS.align_cache
    if cached == nil or cached.cn ~= cmd:number() or cached.spot ~= s then
        local k = min(1, error_angle / 3) * 0.5
        local step = min(error_angle, (k + error_angle * (1 - k)) * globals.interval() * S.smooth * 0.1)
        local angles = vector(cam.x + dp / error_angle * step, normalize_yaw(cam.y + dy / error_angle * step), 0)
        cached = { cn = cmd:number(), spot = s, angles = angles }
        HS.align_cache = cached
    end
    engine.set_view_angles(cached.angles)
    cmd:set_view_angles(cached.angles)
    return sqrt((s.pitch - cached.angles.x) ^ 2 + normalize_yaw(s.yaw - cached.angles.y) ^ 2) <= 0.3
end

local function logic(cmd, me, wpn, wname, g, origin, ub, duck_amount, fenced)
    -- 已开始的投掷始终播放完毕，即使没有热键（飞出后的后退也是）
    if pb ~= nil then
        local ready, reason = true, nil
        if not pb.route then ready, reason = HS.special.apply(pb.native_spot or pb.spot, cmd:number()) end
        if not ready then
            HS.wait = reason
            local pending = g ~= nil and g.pin and pb.released_at == nil
                and { weapon = wpn:address(), strength = pb.spot.strength } or nil
            reset_all()
            HS.auto = pending
            if pending then set_strength(cmd, pending.strength) end
            hold_off = true
            return
        end
        return playback(cmd, me, wpn, g, ub)
    end

    -- 道具寻点：候选已由寻点模块传送到 B 并补雷；这里仍走原 Helper 实投。
    if AUTO.pending ~= nil then
        local a = AUTO.pending
        if a.map ~= cur_map then
            AUTO.pending = nil
            HS.auto_busy = AUTO.active ~= nil
            AUTO.last = { id = a.id, state = "failed", reason = "地图已改变" }
            return
        end
        if wpn == nil or g == nil or wname ~= norm_weapon(a.raw.weapon) then
            HS.wait = "自动创建：等待补雷 / 切换手雷"
            return
        end
        local s = make_spot(a.raw)
        s.raw, s.on_position, s.is_on_fov, s.fov = a.raw, true, true, 0
        set_duck(cmd, s.duck)
        if origin:dist(s.pos) > 1.5 then HS.wait = "自动创建：等待回到 B" return end
        if not fenced then HS.wait = "自动创建：功能覆盖" return end
        local compatible, special_reason = HS.special.check(s)
        if not compatible then HS.wait = special_reason return end
        set_strength(cmd, s.strength)
        local need = s.duck and 1 or 0
        if me:velocity():length() >= 2 or abs(duck_amount - need) >= .01 then
            HS.wait = "自动创建：停止 / 蹲下"
            return
        end
        if not g.pin then HS.wait = "自动创建：拉环" return end
        local launch_ready, launch_reason = HS.core.launch_ready(cmd, me, s, wpn, g, duck_amount)
        if not launch_ready then HS.wait = launch_reason return end
        if not HS.align(cmd, s) then HS.wait = "自动创建：瞄准" return end
        local ready, reason = HS.special.apply(s, cmd:number())
        if not ready then HS.wait = reason return end
        hold_off = false
        AUTO.pending, AUTO.active = nil, a
        pb_start(s, wpn, cmd:number())
        pb.auto_id = a.id
        HS.auto = nil
        return playback(cmd, me, wpn, g, ub)
    end

    if HS.recording then HS.wait = "记录中" return end

    local mouse = band(ub, bor(B.attack, B.attack2)) ~= 0 -- 玩家自己按住按键
    local attacking = mouse or (S.auto_throw and hotkey_down)
    if hold_off and (not hotkey_down or not attacking) then
        hold_off = false
    end

    -- Auto Throw 已拉环手雷，但投掷未开始：保持它，直到玩家自己按
    -- 键或换武器——否则它会飞向相机所看方向
    local a = HS.auto
    if a ~= nil and (mouse or g == nil or wpn == nil or wpn:address() ~= a.weapon) then
        HS.auto, a = nil, nil
    end

    -- 在退出 FOV/点位时保持对已拉环 Auto Throw 手雷的拥有。
    if a ~= nil and g ~= nil then set_strength(cmd, a.strength) end

    local s = selected
    if not hotkey_down or wname == nil or s == nil then
        HS.held, HS.near_since = nil, nil
        if a ~= nil and g ~= nil and g.pin then
            set_strength(cmd, a.strength)
            HS.wait = "按住拉环（点击接手雷）"
        else
            HS.wait = not hotkey_down and "热键" or (wname == nil and "手雷" or "位置")
        end
        return
    end

    if not fenced then
        HS.wait = "功能覆盖"
        return
    end

    local compatible, special_reason = HS.special.check(s)
    if not compatible then HS.wait = special_reason return end

    if s.on_position and band(ub,MOVE_KEYS)==0 then clear_move(cmd) end

    if s.movement then
        if not s.on_position then
            HS.wait="行走"
            if me:on_ground() or HS.move_type==9 then walk_to(cmd,me,origin,active,s,ub,duck_amount) end
            return
        end
        if hold_off or not attacking then HS.wait="释放热键或按攻击键" return end
        local rate=s.raw and s.raw.tickrate or 64
        if abs(1/globals.interval()-rate)>.1 then HS.wait="移动 tickrate 不匹配此服务器" return end
        local settings,reason=HS.core.route_settings(s.settings or {})
        if not settings then HS.wait=reason return end
        if me:velocity():length()>=2 or abs(duck_amount-(s.duck and 1 or 0))>=.01 then
            set_duck(cmd,s.duck); HS.wait="停止中" return
        end
        if not HS.align(cmd,s) then HS.wait="瞄准" return end
        if s.weapon~="weapon_knife" and (not g or not g.pin) then
            if not g then HS.wait="手雷" return end
            set_strength(cmd,s.strength)
            HS.auto={weapon=wpn:address(),strength=s.strength}; HS.wait="拉环" return
        end
        local native={native_overrides=settings}
        local ready,why=HS.special.apply(native,cmd:number())
        if not ready then HS.wait=why return end
        ready,why=HS.core.launch_ready(cmd,me,s,wpn,g,duck_amount)
        if not ready then HS.wait=why return end
        pb_start(s,wpn,cmd:number()); pb.route_native=native; pb.run_ticks=nil
        HS.auto=nil
        return playback(cmd,me,wpn,g,ub)
    end
    if s.on_position then
        -- 在点位上：蹲下与投掷点一致，等待拉环和完全停止——然后开始。
        -- 点位是"我们的"（PH.hold 余量）：不再按键，站立
        HS.held, HS.near_since = s, nil
        set_duck(cmd, s.duck)
        if hold_off then
            HS.wait = S.auto_throw and "释放热键" or "释放鼠标"
            return
        end

        local pin = g.pin
        if not (attacking or pin) then
            HS.wait = s.strength == 0 and "鼠标右键" or (s.strength == 1 and "鼠标左键" or "鼠标左键+右键")
            return
        end
        local limit = S.aim_mode == 0 and 0.3 or S.fov
        if (s.fov or math.huge) > limit then HS.wait = "瞄准" return end
        set_strength(cmd, s.strength)
        if not mouse then HS.auto = { weapon = wpn:address(), strength = s.strength } end

        local speed = me:velocity():length()
        local need = s.duck and 1 or 0
        local launch_ready,launch_reason=HS.core.launch_ready(cmd,me,s,wpn,g,duck_amount)
        if pin and speed < 2 and abs(duck_amount - need) < 0.01 then
            if not launch_ready then HS.wait=launch_reason return end
            if not HS.align(cmd, s) then HS.wait = "瞄准" return end
            local ready, reason = HS.special.apply(s, cmd:number())
            if not ready then HS.wait = reason return end
            HS.auto = nil -- 之后按键由投掷控制
            pb_start(s, wpn, cmd:number())
            return playback(cmd, me, wpn, g, ub)
        end
        HS.wait = not pin and "拉环" or (speed >= 2 and "停止中" or "蹲下")
        return
    end

    -- 尚未到达点位：走向它。在 PH.hold 内旋转超过 PH.settle tick，
    -- 但未到 POS_TOL——视为到达（下一帧 on_position）：小步幅只会
    -- 拨动
    HS.wait = "行走"
    HS.held = nil
    local cn = cmd:number()
    if origin:dist2d(s.pos) < PH.hold and abs(origin.z - s.pos.z) <= 4 then
        HS.near_since = HS.near_since or cn
        if cn - HS.near_since > PH.settle then HS.held = s end
    else
        HS.near_since = nil
    end
    if me:on_ground() or HS.move_type == 9 then walk_to(cmd, me, origin, active, s, ub, duck_amount) end
    -- 修复 9：拉环已拔出——保持按键，直到 helper 接管投掷
    if not hold_off and g and (mouse or g.pin) then set_strength(cmd, a ~= nil and a.strength or s.strength) end
end


local fx_set
do
    local PATTERNS = {
        "quickstop", "autostop", "autostrafe", "strafe", "slowwalk", "autopeek", "quickpeek",
        "bunnyhop", "bhop", "subtickboost", "jumpbug", "edgejump", "highjump", "rampboost",
        "grenadereleaseenabled", "grenadepredictionsupertoss", "quickswitch",
    }
    local FX_DB = "overrides"
    local keys, saved, started_on = nil, nil, nil
    local scan_after = 0
    local verified, next_check, checked_at, menu_was_open = false, 0, nil, false

    local function read(key)
        HS.perf.cfg_reads = HS.perf.cfg_reads + 1
        return pcall(config.get, key)
    end

    local function scan()
        local ok, list = pcall(config.keys)
        if not ok or type(list) ~= "table" or next(list) == nil then
            keys = nil
            return false
        end
        keys = {}
        for k, v in pairs(list) do
            local name = type(v) == "string" and v or (type(k) == "string" and k or nil)
            if name ~= nil then
                local n = name:lower():gsub("[^%w]", "")
                for i = 1, #PATTERNS do
                    if not n:find("antiaim", 1, true) and n:find(PATTERNS[i], 1, true) then
                        local okv, val = read(name)
                        if okv and type(val) == "boolean" then keys[#keys + 1] = name end
                        break
                    end
                end
            end
        end
        table.sort(keys)

        return true
    end

    local function restore(list)
        for k in pairs(list) do pcall(config.set, k, true) end
    end

    function fx_set(on, cn, force)
        if on == nil then
            local ok, t = pcall(db.load, FX_DB, nil)
            if ok and type(t) == "table" and next(t) ~= nil then
                restore(t)
                pcall(db.save, FX_DB, {})
                log("已恢复之前的 helper 功能覆盖")
            end
            return false
        end
        if not on then
            if saved ~= nil then
                restore(saved)
                pcall(db.save, FX_DB, {})
            end
            saved, started_on, checked_at = nil, nil, nil
            HS.feature_original=nil
            verified, next_check, menu_was_open = false, 0, false
            if force then keys, scan_after = nil, 0 end
            return false
        end
        if keys == nil then
            if (cn or 0) < scan_after then return false end
            scan_after = (cn or 0) + 64
            if not scan() then return false end
        end
        if saved == nil then
            saved, started_on, verified, next_check = {}, cn, false, (cn or 0) + 1
            HS.feature_original=saved
            for i = 1, #keys do
                local k = keys[i]
                local ok, v = read(k)
                if ok and v == true then
                    saved[k] = true
                    pcall(config.set, k, false)
                end
            end
            pcall(db.save, FX_DB, saved)
            return false
        end

        local opened = type(input.menu_open) == "function" and input.menu_open()
        if opened then
            menu_was_open, verified = true, false
            return false
        elseif menu_was_open then
            menu_was_open, started_on, force = false, cn, true
        end

        -- 此 DLL 中的 config.get 遍历整个配置方案。在普通 tick 中
        -- 使用已确认状态，不重复遍历和写盘。
        if cn ~= checked_at and (force or (cn or 0) >= next_check) then
            local applied, changed, retry = true, false, false
            for i = 1, #keys do
                local k = keys[i]
                local ok, v = read(k)
                local exception = HS.special and HS.special.desired and HS.special.desired[k]
                if exception ~= nil and ok and v == exception then
                    -- 特殊适配器在投掷结束前拥有此设置。
                elseif ok and v == true and exception == nil then
                    if saved[k] == nil then saved[k], changed = true, true end
                    pcall(config.set, k, false)
                    applied, retry, started_on = false, true, cn
                elseif not ok or v ~= false then
                    applied = false
                end
            end
            if changed then pcall(db.save, FX_DB, saved) end
            verified, checked_at = applied, cn
            next_check = (cn or 0) + (retry and 1 or 16)
        end
        return verified and cn ~= nil and started_on ~= nil and cn > started_on
    end
end


-- 独占命令角度拥有：在确认退出或取消时恢复主开关。
do
    local A={key="antiaim.enabled",saved=nil,active=false,prepared=false,checked_at=nil}
    HS.aa=A
    function A.restore(force)
        if HS.exit_guard and not force then return true end
        A.active,A.prepared,A.checked_at=false,false,nil
        if A.saved==nil then return true end
        local read,value=pcall(config.get,A.key)
        if not read or value~=A.saved then
            local ok,result=pcall(config.set,A.key,A.saved)
            read,value=pcall(config.get,A.key)
            if not ok or result~=true or not read or value~=A.saved then return false end
        end
        A.saved=nil
        pcall(db.save,"antiaim_override",{})
        return true
    end
    function A.recover()
        local ok,state=pcall(db.load,"antiaim_override",nil)
        if ok and type(state)=="table" and type(state.value)=="boolean" then
            A.saved=state.value
            A.restore()
        end
    end
    function A.prepare()
        if A.prepared then return true end
        if A.saved~=nil and not A.restore() then return false end
        local read,value=pcall(config.get,A.key)
        if read and value==nil then A.prepared=true return true end
        if not read or type(value)~="boolean" then return false end
        local ok,result=pcall(db.save,"antiaim_override",{value=value})
        if not ok or result~=true then return false end
        A.saved=value
        -- 在释放前检查写入权限，不关闭反自瞄。
        if value then
            ok,result=pcall(config.set,A.key,value)
            local checked,actual=pcall(config.get,A.key)
            if not ok or result~=true or not checked or actual~=value then A.restore() return false end
        end
        A.prepared=true
        return true
    end
    function A.begin(cn)
        if A.active and A.checked_at==cn then return true end
        if not A.prepared and not A.prepare() then return false end
        local read,value=pcall(config.get,A.key)
        if read and value==nil then A.active,A.checked_at=true,cn return true end
        if not read or type(value)~="boolean" then return false end
        local ok,result=true,true
        if value then ok,result=pcall(config.set,A.key,false) end
        local checked,actual=pcall(config.get,A.key)
        if not ok or result~=true or not checked or actual~=false then A.restore() return false end
        A.active,A.checked_at=true,cn
        return true
    end

end

-- 类型化、持久化覆盖，替代 Fatality 的 get_direct()/disable_hotkeys()。
do
    local X = { saved=nil, current=nil, desired=nil, checked_at=nil, signature=nil }
    HS.special = X
    -- 活跃的 streafer 是 nl_movement.*（UI Air Strafe，"Subticks"）。遗留的 movement.airstrafe /
    -- airstrafe_boost DLL 在加载配置时迁移到 nl_movement.* 并清零
    -- （neverwin 0x1800f78da: +0x6b6f -> +0x6c18），streafer 不读取它们。2026-11-09。
    X.keys = {
        super="grenade_prediction.super_toss", air="nl_movement.air_strafe",
        boost="nl_movement.subticks",
        keyrel="nl_movement.stop_on_key_release", holdjump="nl_movement.only_while_holding_jump",
        shiftstop="nl_movement.stop_on_shift", avoid="nl_movement.avoid_collisions",
        view="nl_movement.view_angles", mkeys="nl_movement.movement_keys",
        stop="movement.quick_stop", jumpbug="movement.jumpbug", edge="movement.edge_jump",
        slow="nl_movement.slow_walk", speed="nl_movement.slow_walk_speed",
    }
    -- 旧键：仅用于从 db 恢复旧版本的值
    local LEGACY = { ["movement.airstrafe"]=true, ["movement.airstrafe_boost"]=true,
        ["movement.airstrafe_directional"]=true }
    local allowed = {}
    for _, key in pairs(X.keys) do allowed[key]=true end
    for key in pairs(LEGACY) do allowed[key]=true end
    local function valid(key, value)
        if not allowed[key] then return false end
        if key==X.keys.boost or key==X.keys.speed or key=="movement.airstrafe_boost" then return is_num(value) end
        return type(value)=="boolean"
    end
    -- Fatality strafe_boost N% -> neverwin streafer 的 Subticks N%。1:1 比例未验证：
    -- 根据 helper_boost_calibration.json 校准（玩家到飞出时的速度）。
    function HS.boost_subticks(boost)
        return max(0, min(100, floor((tonumber(boost) or 0) + 0.5)))
    end
    -- 投掷点：neverwin streafer 多少 subtick 给出加速，如 Fatality boost N。
    -- 我们的 streafer 每 tick：v' = sqrt(v^2 + N*30^2), N = floor(subticks/100*32)（air_strafe.cpp:338；
    -- trace cs_italy "Unnamed" 2026-11-09：连续 11 tick 收敛到约 2%）。它只在
    -- jump+1 .. release-3 tick 加速（之后 helper 保持角度）：11+2*delay tick。
    -- Fatality boost 36 在 12 个记录弹道中（helper_boost_calibration.json）：平均
    -- N ~= 3.85 在约 20+2*delay tick 到飞出。调整 N 使总 v^2 匹配。
    HS.FATALITY_BOOST_N_PER_PCT = 3.85 / 36
    function HS.boost_strafe_n(s)
        local boost = tonumber(s.strafe_boost) or 0
        local d = tonumber(s.delay) or 0
        local n = boost * HS.FATALITY_BOOST_N_PER_PCT * (20 + 2 * d) / (HS.BOOST_RELEASE_BASE - 3 + 2 * d)
        return max(1, min(32, floor(n + 0.5)))
    end
    function HS.boost_subticks_for(s)
        local n = HS.boost_strafe_n(s)
        -- int(sub/100*32) == n
        local sub = math.ceil(n * 100 / 32)
        if floor(sub * 32 / 100) < n then sub = sub + 1 end
        return min(100, sub)
    end
    function X.plan(s)
        if s==nil then return {} end
        if s.native_overrides then return s.native_overrides end
        local d={}
        if s.super_toss then d[X.keys.super]=true end
        if s.strafe_boost then
            -- Fatality：autostrafer + boost N。nlmove::create_move 在 Lua createmove 之前运行
            -- （neverwin_src core/hooks/create_move.cpp:652/673）：streafer 看不到 helper 按键，
            -- m.move = 玩家输入 = 0，因此方向仅 view（aim=1，相机 yaw =
            -- 投掷点角度）。关闭在无玩家输入时会抑制它的模式。
            d[X.keys.air],d[X.keys.boost]=true,HS.boost_subticks_for(s)
            d[X.keys.mkeys],d[X.keys.view]=false,true
            d[X.keys.keyrel],d[X.keys.holdjump],d[X.keys.shiftstop],d[X.keys.avoid]=false,false,false,false
        end
        return d
    end
    local function signature(d)
        local keys, parts={},{}
        for key in pairs(d) do keys[#keys+1]=key end
        table.sort(keys)
        for _,key in ipairs(keys) do parts[#parts+1]=key.."="..tostring(d[key]) end
        return concat(parts,"|")
    end
    local function equal(actual,expected)
        if type(actual)=="number" and type(expected)=="number" then
            return is_num(actual) and abs(actual-expected)<=max(.00001,abs(expected)*.000001)
        end
        return actual==expected
    end
    function X.restore()
        X.current,X.desired,X.checked_at,X.signature=nil,nil,nil,nil
        if X.saved==nil then return true end
        local failed={}
        for key,value in pairs(X.saved) do
            local ok,result=pcall(config.set,key,value)
            local read,actual=pcall(config.get,key)
            if not ok or result~=true or not read or not equal(actual,value) then failed[key]=value end
        end
        X.saved=next(failed) and failed or nil
        pcall(db.save,"special_overrides",X.saved or {})
        return X.saved==nil
    end
    function X.recover()
        local ok,saved=pcall(db.load,"special_overrides",nil)
        if not ok or type(saved)~="table" then return end
        X.saved={}
        for key,value in pairs(saved) do if valid(key,value) then X.saved[key]=value end end
        X.restore()
    end
    function X.check(s)
        for key,value in pairs(X.plan(s)) do
            if not valid(key,value) then return false,"不支持的原生覆盖："..tostring(key) end
            local ok,actual=pcall(config.get,key)
            if not ok or type(actual)~=type(value) then return false,"原生设置不可用："..key end
        end
        return true
    end
    function X.apply(s,cn)
        local desired=X.plan(s)
        local sig=signature(desired)
        if X.current==s and X.signature==sig and cn and X.checked_at
            and cn>=X.checked_at and cn-X.checked_at<16 then return true end
        local ok,reason=X.check(s)
        if not ok then X.restore() return false,reason end
        if X.current~=s and not X.restore() then return false,"正在恢复原生设置" end
        if X.saved~=nil and X.current==nil then return false,"正在恢复原生设置" end
        if next(desired)==nil then return X.restore() end
        local pending={}
        for key,value in pairs(X.saved or {}) do pending[key]=value end
        local changed=X.saved==nil
        for key in pairs(desired) do
            if pending[key]==nil then
                local read,value=pcall(config.get,key)
                if not read then return false,"无法快照原生设置" end
                -- 通用围栏可能已禁用此布尔值。快照
                -- 其原始用户值，以便恢复也能在部分失败后存活。
                if HS.feature_original and HS.feature_original[key]~=nil then value=HS.feature_original[key] end
                pending[key],changed=value,true
            end
        end
        if changed then
            local saved,result=pcall(db.save,"special_overrides",pending)
            if not saved or result~=true then return false,"无法保存原生设置" end
            X.saved=pending
        end
        X.desired=desired
        for key,value in pairs(desired) do
            local read,before=pcall(config.get,key)
            local success,result=true,true
            if not read or not equal(before,value) then success,result=pcall(config.set,key,value) end
            local checked,actual=pcall(config.get,key)
            if not success or result~=true or not checked or not equal(actual,value) then
                X.restore()
                return false,"无法应用原生设置："..key
            end
        end
        X.current,X.checked_at,X.signature=s,cn,sig
        return true
    end
end

-- 真实弹道样本，独立于 Debug。不将预测作为测量呈现。
do
    local F = { current = nil, status = "无记录弹道" }
    HS.flight = F
    local classes = {
        C_SmokeGrenadeProjectile = "weapon_smokegrenade",
        C_FlashbangProjectile = "weapon_flashbang", C_HEGrenadeProjectile = "weapon_hegrenade",
        C_MolotovProjectile = "weapon_molotov", C_IncendiaryGrenadeProjectile = "weapon_molotov",
        C_DecoyProjectile = "weapon_decoy",
    }
    function F.signature(l)
        local g = l.grenade or {}
        return concat({ norm_weapon(l.weapon) or "", tostring(l.duck == true),
            concat(l.position or {}, ","), concat(l.viewangles or {}, ","),
            tostring(g.jump == true), tostring(tonumber(g.run) or 0),
            tostring(tonumber(g.run_yaw) or 0), tostring(g.run_speed == true),
            tostring(tonumber(g.delay) or 0), tostring(tonumber(g.strength) or 1),
            tostring(g.strafe_boost == true and 36 or (tonumber(g.strafe_boost) or 0)), tostring(g.super_toss == true), l.movement and json.encode({l.movement,l.settings,l.tickrate or 64}) or "",
            -- 起跑偏移纳入签名：偏移变化时预测/已记录弹道缓存失效，预览重算
            tostring(HS._start_offset_of(l)) }, "|")
            -- boost：用另一释放基数（12 — 跳跃快照）记录的弹道已过期
            .. ((g.strafe_boost and g.strafe_boost ~= 0) and ("|rb" .. HS.BOOST_RELEASE_BASE .. "n" .. HS.boost_strafe_n({strafe_boost=g.strafe_boost==true and 36 or tonumber(g.strafe_boost) or 0,delay=tonumber(g.delay) or 0})) or "")
    end
    function F.valid_point(p)
        return type(p) == "table" and is_num(p[1]) and is_num(p[2]) and is_num(p[3])
    end
    function F.points(l)
        local points = l and (l.throw_points or (l.movement==nil and l.points))
        if type(points) ~= "table" then return nil end
        return points
    end
    function F.clear(l)
        if l.movement == nil then l.points = nil end
        l.throw_points, l.detonate_position, l.flight_complete = nil, nil, nil
        l.throw_origin = nil
        l.flight_signature = nil
    end
    local function xyz(p)
        if (type(p)=="table" or type(p)=="userdata") and is_num(p.x) and is_num(p.y) and is_num(p.z) then return {p.x,p.y,p.z} end
    end
    function F.comparison(f,complete,endpoint)
        if not f then return end
        local report={version=1,map=f.map,lineup=f.raw.name,signature=f.signature,
            build=HS.core.version,stage=f.actual_initial and "已测量初始" or (f.measurement_error and "初始不可用" or "等待弹道"),
            measurement_error=f.measurement_error,actual=f.actual_initial,predicted=f.predicted_launch,complete=complete==true,endpoint=xyz(endpoint)}
        if f.predicted_launch and f.actual_initial then
            local actual,expected=f.actual_initial,f.predicted_launch
            if actual.position and expected.position then
                report.position_error={actual.position[1]-expected.position[1],actual.position[2]-expected.position[2],actual.position[3]-expected.position[3]}
            end
            if actual.velocity and expected.velocity then
                report.velocity_error={actual.velocity[1]-expected.velocity[1],actual.velocity[2]-expected.velocity[2],actual.velocity[3]-expected.velocity[3]}
            end
        end
        F.last_comparison=report
        pcall(db.save,"trajectory_comparison",report)
    end
    local function initial(f,e)
        if f.actual_initial or (f.initial_attempts or 0)>=4 then return end
        f.initial_attempts=(f.initial_attempts or 0)+1
        local function field(name)
            local ok,value=pcall(e.get,e,"C_BaseCSGrenadeProjectile",name,"vector")
            if ok then return xyz(value) end
        end
        local p,vel=field("m_vInitialPosition"),field("m_vInitialVelocity")
        if not p or not vel or p[1]^2+p[2]^2+p[3]^2==0 or vel[1]^2+vel[2]^2+vel[3]^2<1 then
            if not f.measurement_error then f.measurement_error="弹道初始位置/速度不可用";F.comparison(f,false) end
            return
        end
        f.measurement_error=nil
        f.actual_initial={position=p,velocity=vel}
        F.comparison(f,false)
        local e=f.predicted_launch
        if e and type(e.position)=="table" and type(e.velocity)=="table" and not f.compared_printed then
            f.compared_printed=true
            local dx,dy,dz=p[1]-e.position[1],p[2]-e.position[2],p[3]-e.position[3]
            local ex,ey,ez=vel[1]-e.velocity[1],vel[2]-e.velocity[2],vel[3]-e.velocity[3]
            log(format("[实测对比] 出手点差 (%.2f, %.2f, %.2f)u · 初速差 (%.1f, %.1f, %.1f)u/s · 方向差 %.2f° · 预测|v|=%.1f 实测|v|=%.1f",
                dx,dy,dz,ex,ey,ez,
                deg(atan2(ey,ex)-atan2(e.velocity[2],e.velocity[1]))%360,
                sqrt(e.velocity[1]^2+e.velocity[2]^2+e.velocity[3]^2),
                sqrt(vel[1]^2+vel[2]^2+vel[3]^2)))
        end
    end
    local function all(weapon)
        local result, seen = {}, {}
        for class, kind in pairs(classes) do
            if kind == weapon then
                local ok, list = pcall(entity.all, class)
                if ok and type(list) == "table" then
                    for _, e in pairs(list) do
                        if not seen[e] then result[#result+1], seen[e] = e, true end
                    end
                end
            end
        end
        return result
    end
    local function address(e)
        if type(e) ~= "userdata" and type(e) ~= "table" then return nil end
        local ok, value = pcall(e.address, e)
        return ok and value or nil
    end
    local function owned(e, owner)
        for _, field in ipairs({ { "C_BaseCSGrenadeProjectile", "m_hThrower" },
            { "C_BaseGrenade", "m_hThrower" }, { "C_BaseEntity", "m_hOwnerEntity" } }) do
            local ok, h = pcall(e.get, e, field[1], field[2], "handle")
            if ok and address(h) == owner then return true end
            if ok and type(h) == "number" and h ~= 0 and h ~= 4294967295 and entity.from_handle then
                local found, pawn = pcall(entity.from_handle, h)
                if found and address(pawn) == owner then return true end
            end
        end
        return false
    end
    function F.arm(l, me)
        -- 保存的点位带预测出手基准时，即使没开记录也测量一次真实初速用于对比
        local compare_meta = type(l) == "table" and type(l.predicted_launch) == "table"
        if not (S.record_flight or (S.show_flight and S.preview_flight) or compare_meta) or me == nil or address(me) == nil or not validate(l) or norm_weapon(l.weapon) == "weapon_knife" then return end
        if F.current ~= nil then F.finish(false) end
        local baseline = {}
        for _, e in pairs(all(norm_weapon(l.weapon))) do
            local id = address(e)
            if id ~= nil then baseline[id] = true end
        end
        F.last_raw = l
        F.current = { raw = l, signature = F.signature(l), map = cur_map,
            owner = address(me), start = me:origin():clone(), begun = globals.curtime(),
            baseline = baseline, samples = {}, last_command = nil,record_path=S.record_flight==true,
            compare_only = compare_meta and not (S.record_flight or (S.show_flight and S.preview_flight)) or nil }
        local preview=HS.prediction
        local job=preview and preview.signature==preview.plan_signature(l) and preview.job
        F.current.condition_key=preview and preview.environment_key(l,pb and pb.launch_snapshot and pb.launch_snapshot.motion)
        F.current.kind=job and job.kind
        if not F.current.kind then
            local kind=({weapon_hegrenade="he",weapon_flashbang="flash",weapon_smokegrenade="smoke",weapon_molotov="molotov",weapon_decoy="decoy"})[norm_weapon(l.weapon)]
            F.current.kind=kind
        end
        if job and job.done and job.launch_position and job.launch_velocity then
            F.current.predicted_launch={position=xyz(job.launch_position),velocity=xyz(job.launch_velocity),
                movement=job.player_backend,capture_time=job.capture_time,throw_velocity=job.throw_velocity}
        elseif F.current.predicted_launch == nil and compare_meta
            and type(l.predicted_launch.position) == "table" and type(l.predicted_launch.velocity) == "table" then
            -- 回放已保存点位：预览 job 是 recorded 弹道，没有出手基准，用保存时的预测值
            F.current.predicted_launch={position=l.predicted_launch.position,velocity=l.predicted_launch.velocity,
                movement=l.predicted_launch.movement,throw_velocity=l.predicted_launch.throw_velocity,saved=true}
        end
        F.comparison(F.current,false)
        F.status = "等待你的弹道"
    end
    local function append(f, p, force)
        if p == nil or not is_num(p.x) or not is_num(p.y) or not is_num(p.z) then return end
        local points = f.samples
        local last = points[#points]
        if not force and last and (p.x-last[1])^2+(p.y-last[2])^2+(p.z-last[3])^2 < 16 then return end
        if #points >= 512 then
            local compact = {}
            for i = 1, #points, 2 do compact[#compact+1] = points[i] end
            f.samples, points = compact, compact
        end
        points[#points+1] = { p.x, p.y, p.z }
    end
    -- 出手速度运行时校正：用实测初速与预测初速之差，迭代调整起跑偏移
    -- start_offset，使实投出手速度追上预测。不覆盖预测弹道本身——预测与回放
    -- 都从同一偏移起跑点起步，预览即目标。仅处理普通站立助跑投掷。
    local function adjust_launch(f)
        if not (f and f.actual_initial and f.predicted_launch) then return end
        local raw = f.raw
        if raw.movement ~= nil then return end
        local s = make_spot(raw)
        if not (is_num(s.run) and s.run > 0) then return end
        if s.jump or s.strafe_boost or s.super_toss then return end
        local lc = raw.launch_correction
        if type(lc) == "table" and lc.converged then return end
        local av, pv = f.actual_initial.velocity, f.predicted_launch.velocity
        if type(av) ~= "table" or type(pv) ~= "table" then return end
        local a_mag = sqrt(av[1]^2 + av[2]^2 + av[3]^2)
        local p_mag = sqrt(pv[1]^2 + pv[2]^2 + pv[3]^2)
        if a_mag < 1 or p_mag < 1 then return end
        -- diff > 0：实测太慢 → 需更多助跑 → 起跑点后移（offset 增大）
        local diff = p_mag - a_mag
        local tol = 6   -- u/s 容差
        if abs(diff) < tol then
            raw.launch_correction = raw.launch_correction or { start_offset = HS._start_offset_of(raw) }
            raw.launch_correction.converged = true
            raw.launch_correction.last_error = diff
            F.status = format("出手速度已匹配预测（差 %.1f u/s）", diff)
            return
        end
        lc = raw.launch_correction
        if type(lc) ~= "table" then lc = {}; raw.launch_correction = lc end
        local cur = HS._start_offset_of(raw)
        local prev_off = is_num(lc.last_offset) and lc.last_offset or nil
        local prev_err = is_num(lc.last_error) and lc.last_error or nil
        local new_off
        if prev_off ~= nil and prev_err ~= nil and prev_err ~= diff and (cur - prev_off) ~= 0 then
            -- 割线法：由两点外推 diff=0 的偏移
            local delta = (0 - diff) * (cur - prev_off) / (diff - prev_err)
            if abs(delta) > 60 then delta = 60 * (delta < 0 and -1 or 1) end
            new_off = cur + delta
        else
            new_off = cur + (diff > 0 and 25 or -25)   -- 首次/退化：固定步长
        end
        -- 撞墙钳制：沿目标方向扫玩家 hull，遇墙钳到墙前余量
        local clamped = HS._clamp_start_offset(s.pos, raw, s.run_yaw_abs, new_off)
        -- 想后移增加助跑但后方被墙挡住：按用户要求改为前移（至少起跑点合法）
        if diff > 0 and clamped <= cur + 0.5 then
            local fwd = HS._clamp_start_offset(s.pos, raw, s.run_yaw_abs, -25)
            if fwd < -0.5 then clamped = fwd end
        end
        clamped = max(-100, min(150, clamped))
        lc.last_offset = cur
        lc.last_error = diff
        lc.iter = (lc.iter or 0) + 1
        lc.start_offset = clamped
        if lc.iter >= 6 then lc.converged = true end   -- 迭代上限，防振荡
        F.status = format("出手校正：起跑偏移 %.1f→%.1f（差 %.1f，第 %d 次）", cur, clamped, diff, lc.iter)
        log(format("[出手校正] %s |v|实测=%.1f 预测=%.1f 差=%.1f → 偏移 %.1f→%.1f",
            raw.name or "?", a_mag, p_mag, diff, cur, clamped))
        for i = 1, #sources do
            local list = sources[i].locations[cur_map]
            if type(list) == "table" then
                for j = 1, #list do
                    if list[j] == raw then pcall(db_save); return end
                end
            end
        end
    end
    function F.finish(complete, endpoint)
        local f = F.current
        if f == nil then return end
        F.current = nil
        if endpoint then append(f, endpoint, true) end
        if f.map ~= cur_map or F.signature(f.raw) ~= f.signature then
            F.status = "弹道已丢弃：投掷点变更"
            return
        end
        F.comparison(f,complete,endpoint)
        if not f.record_path then
            -- 非记录路径：用实测初速与预测初速之差迭代修正起跑偏移，
            -- 让实投出手速度追上预测（不覆盖预测弹道）。
            local before = F.status
            adjust_launch(f)
            if F.status == before then F.status = "发射已测量；完整路径记录已禁用" end
            return
        end
        if #f.samples < 2 then F.status = "未记录到确认的弹道" return end
        if f.raw.movement ~= nil then f.raw.throw_points = f.samples
        else f.raw.points, f.raw.throw_points = f.samples, nil end
        f.raw.flight_complete = complete == true
        f.raw.flight_signature = f.signature
        f.raw.detonate_position = complete and f.samples[#f.samples] or nil
        F.status = complete and "弹道已记录" or "部分弹道已记录"
        for i = 1, #sources do
            local list = sources[i].locations[cur_map]
            if type(list) == "table" then
                for j = 1, #list do
                    if list[j] == f.raw then
                        local saved, why = pcall(db_save)
                        if not saved then
                            F.status = "弹道已在内存中测量；数据库保存失败"
                            log("弹道：", tostring(why))
                        end
                        return
                    end
                end
            end
        end
    end
    function F.watch(me,weapon)
        if me==nil then return nil end
        local baseline={}
        for _,e in pairs(all(weapon)) do local id=address(e); if id then baseline[id]=true end end
        return {owner=address(me),weapon=weapon,baseline=baseline}
    end
    function F.launched(watch,me)
        if watch==nil or me==nil or address(me)~=watch.owner then return false end
        for _,e in pairs(all(watch.weapon)) do
            local id=address(e)
            local okc,cls=pcall(e.class_name,e)
            if id and okc and classes[cls]==watch.weapon and not watch.baseline[id] and owned(e,watch.owner) then
                local ok,p=pcall(e.origin,e)
                if ok and p and p:dist(me:origin())<256 then return true end
            end
        end
        return false
    end
    function F.tick(me, cn)
        local f = F.current
        if f == nil or f.last_command == cn then return end
        f.last_command = cn
        if f.map ~= cur_map or address(me) ~= f.owner then F.cancel() return end
        if not S.record_flight then f.record_path=false end
        if not f.record_path and not (S.show_flight and S.preview_flight) and not f.compare_only then F.cancel();return end
        local age = globals.curtime() - f.begun
        if age < 0 or age > 25 then F.finish(false) return end
        local found = false
        for _, e in pairs(all(norm_weapon(f.raw.weapon))) do
            local id = address(e)
            local okc, cls = pcall(e.class_name, e)
            if okc and classes[cls] == norm_weapon(f.raw.weapon) then
                local oko, p = pcall(e.origin, e)
                if oko and p then
                    if f.projectile == nil and age <= 0.75 and not f.baseline[id]
                        and p:dist(f.start) < 180 and owned(e, f.owner) then
                        f.projectile = id
                        if type(e.index) == "function" then
                            local indexed, index = pcall(e.index, e)
                            if indexed then f.projectile_index = index end
                        end
                    end
                    if f.projectile ~= nil and id == f.projectile and owned(e, f.owner) then
                        found, f.missing_since = true, nil
                        initial(f,e)
                        append(f, p)
                        F.status = "记录弹道中：" .. #f.samples .. " 个点"
                    end
                end
            end
        end
        if f.projectile == nil and age > 0.75 then
            F.status, F.current = "无确认归属的新弹道", nil
        elseif f.projectile ~= nil and not found then
            f.missing_since = f.missing_since or globals.curtime()
            if globals.curtime() - f.missing_since > 0.5 then F.finish(false) end
        end
    end
    function F.cancel()
        F.current, F.last_raw, F.status = nil, nil, "无记录弹道"
    end
    local event_weapons = {
        smokegrenade_detonate = "weapon_smokegrenade", flashbang_detonate = "weapon_flashbang",
        hegrenade_detonate = "weapon_hegrenade", decoy_started = "weapon_decoy",
        inferno_startburn = "weapon_molotov",
    }
    for event, weapon in pairs(event_weapons) do
        local expected = weapon
        events.on(event, guard("弹道事件", function(ev)
            local f = F.current
            if f == nil or f.projectile == nil or norm_weapon(f.raw.weapon) ~= expected then return end
            local ok, pawn = pcall(ev.get_pawn, ev, "userid")
            local matches = ok and address(pawn) == f.owner
            local indexed, event_index = pcall(ev.get_int, ev, "entityid")
            if expected ~= "weapon_molotov" and indexed and event_index and event_index > 0
                and f.projectile_index ~= nil and event_index ~= f.projectile_index then return end
            if not matches and entity.get then
                local oki, index = pcall(ev.get_int, ev, "entityid")
                if oki and index and index > 0 then
                    local oke, e = pcall(entity.get, index)
                    matches = oke and address(e) == f.projectile
                    if not matches and oke and e and expected == "weapon_molotov" then
                        local okc,cls=pcall(e.class_name,e)
                        matches=okc and cls=="C_Inferno" and owned(e,f.owner)
                    end
                end
            end
            if not matches then return end
            local coords = {}
            for _, key in ipairs({ "x", "y", "z" }) do
                local success, value = pcall(ev.get_float, ev, key)
                if not success or not is_num(value) then return end
                coords[#coords+1] = value
            end
            local endpoint = vector(coords[1], coords[2], coords[3])
            local last = f.samples[#f.samples]
            if last == nil or endpoint:dist(vector(last[1],last[2],last[3])) > 256 then return end
            F.finish(true, endpoint)
        end))
    end
    -- 按世界空间弧长修剪，保留每个碰撞拐角。
    function HS.trajectory_tail(points,share,end_fraction)
        if type(points)~="table" or #points<2 then return nil end
        local distances,total={},0
        for i,p in ipairs(points) do
            if not F.valid_point(p) then return nil end
            if i>1 then
                local a=points[i-1]
                local d=sqrt((p[1]-a[1])^2+(p[2]-a[2])^2+(p[3]-a[3])^2)
                distances[i]=d;total=total+d
            end
        end
        if total<.001 or not is_num(share or .7) or not is_num(end_fraction or 1) then return nil end
        local cut=total*(1-max(0,min(1,share or .7)))
        local finish=total*max(0,min(1,end_fraction or 1))
        if finish-cut<.001 then return nil end
        local travelled,tail=0,{}
        for i=2,#points do
            local a,b,d=points[i-1],points[i],distances[i]
            if d>0 and travelled+d>cut and travelled<finish then
                local t0=max(0,(cut-travelled)/d)
                local t1=min(1,(finish-travelled)/d)
                if #tail==0 then
                    tail[1]={a[1]+(b[1]-a[1])*t0,a[2]+(b[2]-a[2])*t0,a[3]+(b[3]-a[3])*t0}
                end
                tail[#tail+1]=t1==1 and b or
                    {a[1]+(b[1]-a[1])*t1,a[2]+(b[2]-a[2])*t1,a[3]+(b[3]-a[3])*t1}
            end
            travelled=travelled+d
            if travelled>=finish then break end
        end
        return tail,finish-cut
    end
    local trajectory_glow_outer={r=0,g=0,b=0,a=0}
    local trajectory_glow_inner={r=0,g=0,b=0,a=0}
    local trajectory_line_color={r=0,g=0,b=0,a=0}
    function HS.draw_trajectory(points,color,alpha,complete,bounces)
        local c=S.trajectory_color or {r=180,g=163,b=255,a=255}
        local glow=(S.trajectory_glow_strength or 100)/100
        trajectory_glow_outer.r,trajectory_glow_outer.g,trajectory_glow_outer.b=c.r,c.g,c.b
        trajectory_glow_inner.r,trajectory_glow_inner.g,trajectory_glow_inner.b=c.r,c.g,c.b
        trajectory_line_color.r,trajectory_line_color.g,trajectory_line_color.b=c.r,c.g,c.b
        alpha=(alpha or 1)*(c.a or 255)/255
        if alpha<=0 then return end
        -- 整条弧线：以前绘制长度的 20%..90% 片段，落点被截断
        local tail,total=HS.trajectory_tail(points,1,1)
        if not tail then return end
        local travelled=0
        for i=2,#tail do
            local a,b=tail[i-1],tail[i]
            local d=sqrt((b[1]-a[1])^2+(b[2]-a[2])^2+(b[3]-a[3])^2)
            local steps=max(1,math.ceil(d/(total/64)))
            local previous
            for n=0,steps do
                local t=n/steps
                local x,y=render.world_to_screen(vector(a[1]+(b[1]-a[1])*t,a[2]+(b[2]-a[2])*t,a[3]+(b[3]-a[3])*t))
                if x and y then
                    if previous then
                        local along=(travelled+d*(n-.5)/steps)/total
                        local fade=max(.25,min(1,along/.06))*alpha
                        if glow>0 then
                            trajectory_glow_outer.a=46*fade*glow
                            render.line(previous[1],previous[2],x,y,trajectory_glow_outer,7)
                            trajectory_glow_inner.a=76*fade*glow
                            render.line(previous[1],previous[2],x,y,trajectory_glow_inner,3.5)
                        end
                        trajectory_line_color.a=220*fade
                        render.line(previous[1],previous[2],x,y,trajectory_line_color,1.2)
                    end
                    previous={x,y}
                else previous=nil end
            end
            travelled=travelled+d
        end
        -- 落点 / 引爆点
        local last=tail[#tail]
        local ex,ey=render.world_to_screen(vector(last[1],last[2],last[3]))
        if ex and ey then
            trajectory_glow_outer.a=90*alpha*max(glow,.4)
            render.circle_filled(ex,ey,5,trajectory_glow_outer)
            trajectory_line_color.a=255*alpha
            render.circle_filled(ex,ey,2.5,trajectory_line_color)
        end
    end
    function F.draw(l,alpha,color)
        if not S.show_flight or not l then return end
        local points=F.points(l)
        if type(points)=="table" then HS.draw_trajectory(points,color,alpha,l.flight_complete==true or l.detonate_position~=nil) end
    end
end

-- 只读原生手雷模拟；玩家发射状态预测使用追踪。
-- 所有模拟在 createmove 中运行，绝不在 paint 中。
do
    local P={job=nil,key=nil,status="预览：无投掷点",last_command=nil}
    HS.prediction=P
    local function v(x,y,z) return vector(x,y,z) end
    local function add(a,b,k) return v(a.x+b.x*k,a.y+b.y*k,a.z+b.z*k) end
    local function finite_vec(a) return a and is_num(a.x) and is_num(a.y) and is_num(a.z) end
    local function len(a) return sqrt(a.x*a.x+a.y*a.y+a.z*a.z) end
    -- engine_sim 可用性探针：nil=未测，true=可用，false=该命令无法驱动移动
    local sim_probe = nil
    local sim_probe_warned = false
    -- 构造一条命令：run_command 内的 finalize 会从按键记录与 subtick 重建移动输入、
    -- 方向取自 moveangles，所以必须清掉继承输入并显式设置按键。
    -- moving=false 时不按任何移动键（模拟松开前进后的摩擦滑行，与回放一致）。
    local function sim_cmd(base, yaw_abs, tick_add, moving)
        if base == nil then return nil end
        if moving == nil then moving = true end
        local c = base:clone()
        c.client_tick = (c.client_tick or 0) + (tick_add or 0)
        pcall(function() c.subtick_moves:clear() end)
        pcall(function() c.moveangles = angle(0, yaw_abs, 0) end)
        c.viewangles = angle(0, yaw_abs, 0)
        c.forwardmove = moving and 1 or 0
        c.leftmove = 0
        pcall(function()
            c.in_forward.down = moving == true
            c.in_back.down = false
            c.in_moveleft.down = false
            c.in_moveright.down = false
            c.in_speed.down = false
            c.in_attack.down = false
            c.in_attack2.down = false
            c.in_jump.down = false
            c.in_duck.down = false
        end)
        return c
    end
    function P.environment_key(raw,motion)
        motion=motion or HS.motion or {}
        local values={}
        for _,name in ipairs({"sv_gravity","sv_accelerate","sv_airaccelerate","sv_air_max_wishspeed","sv_friction","sv_stopspeed",
            "sv_jump_impulse","molotov_throw_detonate_time","weapon_molotov_maxdetonateslope","sv_grenade_collision_sphere"}) do
            values[#values+1]=tostring(cvar_num(name,0,0,100000))
        end
        for _,name in ipairs({"stamina","velocity_modifier","max_speed"}) do values[#values+1]=format("%.3f",motion[name] or 0) end
        values[#values+1]=tostring(globals.interval())
        return concat(values,"|")
    end
    local function point(j,p)
        local q=j.points;local last=q[#q]
        if last and (last[1]-p.x)^2+(last[2]-p.y)^2+(last[3]-p.z)^2<.01 then return end
        if #q>=512 then local compact={} for i=1,#q,2 do compact[#compact+1]=q[i] end;j.points=compact;q=compact end
        q[#q+1]={p.x,p.y,p.z}
    end
    local function sweep(j,a,b,player)
        local mins=player and v(-16,-16,0) or v(-2,-2,-2)
        local maxs=player and v(16,16,j.duck and 54 or 72) or v(2,2,2)
        local stage=player and (b.z<a.z-10 and "落地" or "水平") or "出手"
        local ok,r=pcall(trace.hull,a,b,mins,maxs,{skip=j.me,mask=player and 1839107 or 0xC3001,layer=4,type=15})
        if not ok or type(r)~="table" then error("碰撞追踪不可用或被阻挡") end
        if r.start_solid==true then
            -- 玩家 sweep start_solid：j.me 可能未正确排除自身，用实时本地玩家重测一次
            local retry_ss, lift_ss
            if player then
                local lp=entity.local_pawn()
                if lp~=nil then
                    local ok2,r2=pcall(trace.hull,a,b,mins,maxs,{skip=lp,mask=1839107,layer=4,type=15})
                    retry_ss=(ok2 and type(r2)=="table") and tostring(r2.start_solid) or "err"
                    if ok2 and type(r2)=="table" and r2.start_solid~=true then r=r2 end
                end
                -- 仍相交：贴地数值误判时抬高复测（仅寻点平地助跑）
                -- 初始起点已抬高 2u，这里用 1u 足够应对逐帧微隆起；若 1u 仍被挡则
                -- 说明前方真有墙，应该放行 blocked 让候选自然淘汰。
                if r.start_solid==true and j.flat_ground then
                    local lift=1
                    local up=v(0,0,lift)
                    local ok3,r3=pcall(trace.hull,add(a,up,1),add(b,up,1),mins,maxs,
                        {skip=lp or j.me,mask=1839107,layer=4,type=15})
                    lift_ss=(ok3 and type(r3)=="table") and tostring(r3.start_solid) or "err"
                    if ok3 and type(r3)=="table" and r3.start_solid~=true then
                        -- trace.hull 可能返回无 position 的结果，先规范化再使用。
                        if r3.fraction==nil and r3.hit~=true then r3.fraction=1 end
                        if not finite_vec(r3.position) then r3.position=v(b.x,b.y,b.z) end
                        if is_num(r3.fraction) and r3.fraction<1 and not finite_vec(r3.normal) then r3.normal=v(0,0,1) end
                        r3.position=v(r3.position.x,r3.position.y,r3.position.z-lift)
                        r=r3
                    end
                end
            end
            if r.start_solid==true then
                local lpx,lpy,lpz
                if player then
                    local lp=entity.local_pawn()
                    if lp~=nil then
                        local oko,lo=pcall(lp.origin,lp)
                        if oko and lo~=nil then lpx,lpy,lpz=lo.x,lo.y,lo.z end
                    end
                end
                HS.block_diag={stage=stage,tick=j.player_tick,ticks=j.player_ticks,
                    ax=a.x,ay=a.y,az=a.z,bx=b.x,by=b.y,bz=b.z,
                    fraction=r.fraction,hit=r.hit,duck=j.duck and 1 or 0,
                    retry_ss=retry_ss,lift_ss=lift_ss,lpox=lpx,lpoy=lpy,lpoz=lpz,
                    jpx=j.player.x,jpy=j.player.y,jpz=j.player.z,
                    flat=j.flat_ground and 1 or 0,ground=j.ground and 1 or 0}
                error("AUTO_CANDIDATE_BLOCKED:"..stage,0)
            end
        end
-- 当前构建的无命中 Hull 可能只返回 start_solid=false；规范化为到达终点。
        if r.fraction==nil and r.hit~=true and r.start_solid==false then
            r.fraction=1;r.position=v(b.x,b.y,b.z)
        end
        if not is_num(r.fraction) or r.fraction<0 or r.fraction>1
            or not finite_vec(r.position) then error("碰撞追踪不可用或被阻挡") end
        if r.fraction<1 and not finite_vec(r.normal) then error("碰撞法线不可用") end
        return r
    end
    function P.reset()
        P.job,P.key,P.raw,P.last_command,P.retry_at,P.completed_at,P.command,P.error=nil,nil,nil,nil,nil,nil,nil,nil;P.status="预览：无投掷点"
        P.display,P.alpha,P.visible=nil,0,false
        P.environment=nil
        P.signature,P.map,P.mode=nil,nil,nil
    end
    function P.plan_signature(raw)
        return HS.flight.signature(raw)..(raw.movement and "|movement_positions:"..json.encode(raw.points or {}) or "")
    end
    -- 记录的点是每个移动帧前的棋子位置。仅使用
    -- 包含释放快照的段，绝不使用恢复尾部。
    function P.route_state(j)
        local points=j.route and j.raw.points
        if type(points)~="table" or #points<2 then return false end
        local ticks=j.capture_time/j.dt
        local index=floor(ticks+1e-8)+1;local fraction=ticks-floor(ticks+1e-8)
        if fraction<1e-8 then fraction=0 end
        local first=points[1]
        if not HS.flight.valid_point(first) or v(unpack(first)):dist(j.s.pos)>2 then return false end
        local a,b=points[index],points[index+1]
        if fraction==0 and not b and index>1 then a,b=points[index-1],points[index];fraction=1 end
        if not HS.flight.valid_point(a) or not HS.flight.valid_point(b) then return false end
        local velocity=v((b[1]-a[1])/j.dt,(b[2]-a[2])/j.dt,(b[3]-a[3])/j.dt)
        if len(velocity)>2000 then return false end
        j.player=v(a[1]+(b[1]-a[1])*fraction,a[2]+(b[2]-a[2])*fraction,a[3]+(b[3]-a[3])*fraction)
        j.velocity=velocity;j.player_tick,j.player_time=j.player_ticks,j.capture_time
        j.player_backend="saved_movement_coordinates"
        local frame=j.route[min(#j.route,index)]
        j.duck=band(frame.buttons or 0,B.duck)~=0
        return true
    end
    function P.start(raw,me,cmd)
        local ok=validate(raw);if not ok or norm_weapon(raw.weapon)=="weapon_knife" then return nil,"预览：选择手雷" end
        if type(lineup.predict_flight)~="function" then return nil,"预览：请使用 Lineup API 1.0.7 重启" end
        if type(trace)~="table" or type(trace.hull)~="function" then return nil,"预览：碰撞追踪不可用" end
        local s=make_spot(raw);local dt=globals.interval()
        if not is_num(dt) or dt<=0 or dt>.1 then return nil,"预览：tick 间隔不可用" end
        local run=s.run and floor(s.run/64/dt+.5) or 0
        local delay=HS.release_after(s)
        local windup=max(1,math.ceil(.1/dt));local release=run+delay
        local route=s.movement
        if route then
            local previous=0;release=nil
            for i,step in ipairs(route) do
                local mask=step.buttons or 0
                if band(previous,2049)~=0 and band(mask,2049)==0 then release=i-1;break end
                previous=mask
            end
            if not release then return nil,"预览：路由无释放" end
        end
        local release_time=release*dt
        -- 普通投掷：实测 release+2 tick 时克隆玩家与真实玩家的位置/速度完全一致
        -- （速度差 0.0），说明快照时刻就是这里；此前的偏差来自出手速度模型，
        -- 不是快照时刻。跳跃/空中加速/路由仍保留 0.1 s 参数快照窗口。
        local plain_throw = not (route or s.jump or s.strafe_boost or s.super_toss)
        local capture = plain_throw and (release_time + 2*dt) or (release_time + .1)
        -- CS2 复用预拉环跳跃后 0.1 s 调度的参数快照。
        -- 其位置和继承速度在延迟投掷的手动退出之前。
        local jump_at=s.jump and run or nil
        if route then
            local previous=0
            for i,f in ipairs(route) do
                local mask=f.buttons or 0
                if i-1>release then break end
                if band(mask,B.jump)~=0 and band(previous,B.jump)==0 and band(mask,2049)~=0 then jump_at=i-1 end
                previous=mask
            end
        end
        -- 快照仅在手动退出前拍摄时才生效。比较
        -- 实际手动退出时的快照年龄，而非攻击释放命令。
        local sample_source="hand_exit"
        if jump_at and release>jump_at and release_time+.1>jump_at*dt+.1
            and release_time+.1-(jump_at*dt+.1)<=.20000000298 then
            capture=jump_at*dt+.1;sample_source="primed_jump_snapshot"
        end
        local total=math.ceil(capture/dt)
        if total>2048 then return nil,"预览：路由过长" end
        local gravity=cvar_num("sv_gravity",800,1,4000)
        local speed=max_speed_now()
        local weapon=me:weapon()
        local snapshot
        if cmd and type(grenade)=="table" and type(grenade.state)=="function" then
            local good,state=pcall(grenade.state,cmd)
            if good and type(state)=="table" then snapshot=state end
        end
        local throw_velocity=snapshot and snapshot.throw_velocity
        if not is_num(throw_velocity) and weapon and type(weapon.vdata)=="function" then
            local good,value=pcall(weapon.vdata,weapon,"m_flThrowVelocity","float","CCSWeaponBaseVData")
            if good and is_num(value) and value>0 and value<=10000 then throw_velocity=value end
        end
        if not is_num(throw_velocity) or throw_velocity<=0 or throw_velocity>10000 then throw_velocity=750 end
        local eye_height=s.duck and DUCK_EYE or STAND_EYE
        if snapshot and finite_vec(snapshot.eye) and finite_vec(snapshot.origin) and HS.motion and is_num(HS.motion.duck_amount)
            and abs(HS.motion.duck_amount-(s.duck and 1 or 0))<.01 then
            local height=snapshot.eye.z-snapshot.origin.z
            if is_num(height) and height>8 and height<90 then eye_height=height end
        end
        if weapon and grenade_of(weapon)==s.weapon then
            local ok,info=pcall(weapon.weapon_info,weapon)
            if ok and type(info)=="table" and is_num(info.max_speed) and info.max_speed>0 and info.max_speed<1000 then
                speed=min(speed,info.max_speed)
            end
        else
            -- 手上不是目标手雷（例如保存后持枪预览）：不能用当前武器的最大速度，
            -- 否则跑动量会随手持武器变化，导致预测量与保存后的轨迹不一致。
            speed=250
        end
        local angle_index=route and min(#route,max(1,floor(capture/dt+1e-8)+1)) or nil
        local angle_frame=angle_index and route[angle_index]
        -- 预测起跑点 = 投掷点沿助跑反方向偏移（与回放一致）；路由投掷用记录坐标，不偏移
        local start_o = (not route) and HS._apply_start_offset(s.pos, raw, s.run_yaw_abs, run > 0) or s.pos
        local j={raw=raw,s=s,me=me,dt=dt,gravity=gravity,run=run,release=release,windup=windup,
            release_time=release_time,hand_exit_time=release_time+.1,sample_source=sample_source,
            launch_pitch=angle_frame and angle_frame.viewangles[1] or s.pitch,
            launch_yaw=angle_frame and angle_frame.viewangles[2] or s.yaw,
            player_ticks=total,player_tick=0,player_time=0,capture_time=capture,phase="player",route=route,route_buttons=0,
            player=v(start_o.x,start_o.y,start_o.z),velocity=v(0,0,0),ground=true,duck=s.duck,
            snapshot=snapshot,throw_velocity=throw_velocity,eye_height=eye_height,
            points={},time=0,steps=0,bounces=0,done=false,
            jump=cvar_num("sv_jump_impulse",301.993,1,1000),speed=speed,
            accel=cvar_num("sv_accelerate",5.5,.1,100),friction=cvar_num("sv_friction",5.2,.1,100),
            airaccel=cvar_num("sv_airaccelerate",12,0,10000),aircap=cvar_num("sv_air_max_wishspeed",30,1,1000),
            stopspeed=cvar_num("sv_stopspeed",80,1,1000),
            molotov_time=cvar_num("molotov_throw_detonate_time",2,.1,20),
            molotov_floor=cos(rad(cvar_num("weapon_molotov_maxdetonateslope",30,0,90))),
            cmd=cmd}
        -- engine_sim：用引擎原生 PlayerMove 替代自实现 player_step，消除助跑物理偏差
        -- 纯站立助跑走引擎原生 PlayerMove（与实投物理一致，且此前准星/轨迹表现正确）
        local flat_run = run > 0 and not route and not s.jump and not s.strafe_boost and not s.super_toss
            and not s.duck and not s.run_speed and s.movement == nil
        local sim_ok, sim = pcall(function()
            if flat_run and me ~= nil and me.simulation then
                local ss = me:simulation()
                if ss and ss.clone then
                    local clone = ss:clone()
                    clone:set_abs_origin(j.player)
                    -- 助跑从静止开始（回放也在投掷点起步），避免继承搜索时玩家的当前速度
                    pcall(function() clone.m_vecAbsVelocity = vector(0, 0, 0) end)
                    return clone
                end
            end
            return nil
        end)
        if sim_ok and sim then
            -- 只在首次使用时探测：确认这条命令能真正驱动克隆玩家移动。
            -- 若引擎拒绝我们的输入（finalize 覆盖按键），位移会接近 0，此时退回估算模型，
            -- 否则预测跑动量会与回放完全不一致。
            if sim_probe == nil and cmd ~= nil then
                local okp, moved = pcall(function()
                    local t = sim:clone()
                    t:set_abs_origin(j.player)
                    pcall(function() t.m_vecAbsVelocity = vector(0, 0, 0) end)
                    local c = sim_cmd(cmd, s.run_yaw_abs, 1)
                    if c == nil then return false end
                    t:run_command(c)
                    local o = t.m_vecAbsOrigin
                    local dx, dy = o.x - j.player.x, o.y - j.player.y
                    if dx * dx + dy * dy <= 1.0 then return false end  -- 完全没动：输入未生效
                    -- 方向也必须是助跑方向，否则说明引擎用了继承来的 moveangles
                    local diff = (deg(atan2(dy, dx)) - s.run_yaw_abs) % 360
                    if diff > 180 then diff = 360 - diff end
                    return diff <= 45
                end)
                sim_probe = (okp and moved == true)
                if sim_probe == false and not sim_probe_warned then
                    sim_probe_warned = true
                    pcall(print, "[helper_silent] engine_sim 无法驱动移动，助跑预测改用估算模型")
                end
            end
            if sim_probe ~= false then
                j.engine_sim = sim
                j.player_backend = "engine_sim"
            else
                j.player_backend = "estimated_movement"
            end
        else
            j.player_backend = "estimated_movement"
        end
        P.route_state(j)
        return j
    end
    local function player_step(j)
        -- engine_sim 路径：直接用引擎原生 PlayerMove 跑助跑，物理完全匹配实投
        if j.engine_sim and j.cmd then
            local s, n = j.s, j.player_tick
            -- 与回放一致：释放后继续按住助跑键（回放在 ST_THROWN 期间仍在跑），
            -- 直到引擎取快照的那一 tick。
            local moving = true
            local clone = sim_cmd(j.cmd, s.run_yaw_abs, n + 1, moving)
            if clone == nil then
                j.engine_sim = nil  -- 命令构造失败，退回下面的估算模型
            else
                -- 手雷的最大速度与“当前手持武器”无关，避免持枪预览时助跑变慢
                pcall(function() j.engine_sim.m_flMaxspeed = j.speed end)
                j.engine_sim:run_command(clone)
                -- 从 sim 读回原生状态
                local sim = j.engine_sim
                j.player = sim.m_vecAbsOrigin
                j.velocity = sim.m_vecAbsVelocity
                j.ground = band(sim.m_fFlags or 0, 1) ~= 0
                j.player_tick = n + 1
                j.player_time = j.player_time + j.dt
                return
            end
        end
        local s,n,dt=j.s,j.player_tick,min(j.dt,j.capture_time-j.player_time)
        -- 与回放一致：释放后继续按住助跑键直到快照 tick
        local moving = true
        local yaw,speed,jump=s.run_yaw_abs,(j.run>0 and moving) and 1 or 0,s.jump and n==j.run
        if j.route then
            local f=j.route[n+1] or {viewangles=j.route[#j.route].viewangles}
            local mask=f.buttons or 0;local forward_,left=f.forwardmove or 0,f.leftmove or 0
            speed=min(1,sqrt(forward_*forward_+left*left));yaw=f.viewangles[2]+(speed>0 and deg(atan2(left,forward_)) or 0)
            jump=band(mask,B.jump)~=0 and band(j.route_buttons,B.jump)==0
            j.duck=band(mask,B.duck)~=0;j.walk=band(mask,B.speed)~=0;j.route_buttons=mask
        else j.walk=s.run_speed end
        -- strafe_boost：空中 helper 不按键，由 nl_movement.air_strafe 加速
        -- （HS.boost_strafe_n）在 jump+1 .. release-3 命令上。
        local boost_air=s.strafe_boost and not j.route and not j.ground and not jump
        if boost_air then speed=0 end
        local a=rad(yaw);local wx,wy=cos(a),sin(a);local vel=j.velocity
        local wish=j.speed*(j.duck and .34 or (j.walk and .52 or 1))*speed
        if boost_air and n>=j.run+1 and n<=j.release-3 then
            local h=sqrt(vel.x*vel.x+vel.y*vel.y)
            local h2=sqrt(h*h+HS.boost_strafe_n(s)*j.aircap*j.aircap)
            if h>.001 then vel.x,vel.y=vel.x*h2/h,vel.y*h2/h else vel.x,vel.y=wx*h2,wy*h2 end
        end
        if j.ground then
            local horizontal=sqrt(vel.x*vel.x+vel.y*vel.y)
            if horizontal>0 then
                local k=max(0,horizontal-max(horizontal,j.stopspeed)*j.friction*dt)/horizontal
                vel.x,vel.y=vel.x*k,vel.y*k
            end
            local gain=min(max(0,wish-vel.x*wx-vel.y*wy),j.accel*wish*dt)
            vel.x,vel.y=vel.x+wx*gain,vel.y+wy*gain
        else
            local add_speed=min(wish,j.aircap)-vel.x*wx-vel.y*wy
            if add_speed>0 then
                local gain=min(add_speed,j.airaccel*wish*dt)
                vel.x,vel.y=vel.x+wx*gain,vel.y+wy*gain
            end
        end
        if jump and j.ground then
            -- client+0x8e9b74：站立起跳在常规空中积分前减去 gravity * 0.5 *
            -- 0.0078125。蹲跳使用另一游戏分支中未调整的冲量。
            vel.z=j.jump-(j.duck and 0 or j.gravity*.5*.0078125)
            j.ground=false
        end
        local source=v(j.player.x,j.player.y,j.player.z+.03125)
        local target=add(source,vel,dt)
        if not j.ground then target.z=target.z-j.gravity*dt*dt*.5;vel.z=vel.z-j.gravity*dt end
        local dx,dy,dz=target.x-source.x,target.y-source.y,target.z-source.z
        -- 站立或延迟期间保持已锁定的地面状态，不进行零位移 Hull 扫掠。
        if dx*dx+dy*dy+dz*dz>1e-8 then
            local hit=sweep(j,source,target,true)
            j.player=v(hit.position.x,hit.position.y,hit.position.z-.03125)
            if hit.fraction<1 then
                if hit.normal.z>.7 and vel.z<=0 then j.ground=true;vel.z=0
                else
                    local dot=vel.x*hit.normal.x+vel.y*hit.normal.y+vel.z*hit.normal.z
                    if dot<0 then vel.x,vel.y,vel.z=vel.x-dot*hit.normal.x,vel.y-dot*hit.normal.y,vel.z-dot*hit.normal.z end
                end
            end
            if j.ground and j.flat_ground then
                -- 寻点平地短助跑：z 锁在锁定 B 点高度，避免向下探地面漏检触发伪下落
                j.player.z = j.ground_z
            elseif j.ground then
                local down=sweep(j,v(j.player.x,j.player.y,j.player.z+2),v(j.player.x,j.player.y,j.player.z-18),true)
                if down.fraction<1 and down.normal.z>.7 then j.player=down.position
                else j.ground=false end
            end
        end
        j.player_tick=n+1
        j.player_time=j.player_time+dt
    end
    local function launch(j)
        local s=j.s;local pitch,yaw=j.launch_pitch,j.launch_yaw
        j.player_velocity=v(j.velocity.x,j.velocity.y,j.velocity.z)
        local eye_height=(j.player_backend=="native_movement" or j.duck==s.duck) and j.eye_height or (j.duck and DUCK_EYE or STAND_EYE)
        local eye=v(j.player.x,j.player.y,j.player.z+eye_height)
        if j.snapshot and type(grenade.launch_state)=="function" then
            local result,why=grenade.launch_state(j.snapshot,{eye=eye,angles=v(pitch,yaw,0),player_velocity=j.velocity,
                strength=s.strength,throw_velocity=j.throw_velocity,use_stash=false})
            if not result then error(tostring(why)) end
            j.position,j.direction,j.velocity=result.position,result.direction,result.velocity
            j.kind,j.launch=result.kind,result
        else
        pitch=pitch-(90-abs(pitch))*10/90
        local x,y,z=forward(pitch,yaw);local dir=v(x,y,z)
        eye.z=eye.z+s.strength*12-12
        -- ThrowGrenade：从眼睛向前 22u 的 2x2x2 外壳，起点为撞击点减 6u。
        -- 没有这个起点会近约 16u，整条弧线会偏移。
        local src=eye
        local traced,hit=pcall(sweep,j,eye,add(eye,dir,22),false)
        if traced then src=add(hit.position,dir,-6) end
        j.position=src;j.direction=dir
        local throw_speed=min(750,max(15,j.throw_velocity*.9))*(s.strength*.7+.3)
        j.velocity=v(j.velocity.x*1.25+x*throw_speed,j.velocity.y*1.25+y*throw_speed,j.velocity.z*1.25+z*throw_speed)
        end
        -- 注意：引擎实际给手雷的玩家速度继承（约 1.6×）与本模型（launch_state /
        -- 1.25× 近似）不一致，且每次差值不固定，无法用单一系数消除。这里保持模型
        -- 纯净，差值由回放时的起跑偏移运行时补偿（见 flight.adjust_launch）——
        -- 预测与回放都从同一偏移起跑点起步，使实测出手速度追上预测。
        j.phase="native";j.launch_position=v(j.position.x,j.position.y,j.position.z)
        j.launch_velocity=v(j.velocity.x,j.velocity.y,j.velocity.z);point(j,j.position)
        j.release_state={position=v(j.position.x,j.position.y,j.position.z),
            player_position=v(j.player.x,j.player.y,j.player.z),player_velocity=j.player_velocity,
            velocity=v(j.velocity.x,j.velocity.y,j.velocity.z),angles=v(pitch,yaw,0),
            time=j.capture_time,release_time=j.release_time,source=j.sample_source,movement=j.player_backend}
    end
    local function native_flight(j)
        if type(lineup.predict_flight)~="function" or not P.command then error("需要 Lineup API 1.0.7") end
        local kind=j.kind or ({weapon_hegrenade="he",weapon_flashbang="flash",weapon_smokegrenade="smoke",
            weapon_molotov="molotov",weapon_decoy="decoy"})[j.s.weapon]
        local result,why=lineup.predict_flight(P.command,{position=j.position,direction=j.direction,velocity=j.velocity,
            kind=kind,gravity=j.gravity,slope_cos=j.molotov_floor,fuse=(kind=="molotov" or kind=="incendiary") and j.molotov_time or 1.5})
        if not result then error(tostring(why)) end
        j.points,j.complete,j.bounce_indices=result.points,result.complete,result.bounces
        j.launch_position=v(unpack(j.points[1]));j.done=true;j.phase="done";j.source="native"
    end
    function P.advance(j,budget)
        for i=1,budget or 24 do
            if j.done then break end
            if j.phase=="player" and j.player_tick<j.player_ticks then player_step(j)
            elseif j.phase=="player" then launch(j)
            else native_flight(j) end
        end
        return j.done
    end
    function P.nearest(me)
        if pb and pb.spot then return pb.spot.raw end
        local at=me:origin()
        local edit=HS.ed_current and HS.ed_current()
        if edit and norm_weapon(edit.weapon)==cur_weapon and at:dist(vector(unpack(edit.position)))<=40 then return edit end
        -- 一个点位上常有多个不同角度/投掷的投掷点：显示
        -- 你瞄准其标记的那个（selected），而非距离最近的——否则弧线不对。
        local sel=selected
        if sel and sel.raw and sel.weapon==cur_weapon and at:dist(sel.pos)<=40 then return sel.raw end
        local best,distance,previous,previous_distance=nil,40,nil,nil
        for _,cluster in ipairs(by_weapon[cur_weapon] or {}) do
            for _,s in ipairs(cluster) do
                local d=at:dist(s.pos)
                if d<=40 then
                    if s.raw==P.raw then previous,previous_distance=s.raw,d end
                    if d<=distance then best,distance=s.raw,d end
                end
            end
        end
        -- 防止等距邻居在玩家移动时闪烁。
        if previous and previous_distance<=distance+12 then return previous end
        return best
    end
    function P.tick(me,cn,cmd)
        if P.last_command==cn then return end;P.last_command=cn
        if not S.show_flight then P.reset();return end
        local raw=P.nearest(me)
        if not raw then P.job=nil;P.raw=nil;P.key=nil;P.visible=false;P.signature=nil;return end
        local signature=P.plan_signature(raw)
        -- 每次访问一个已完成的预览。到达、反自瞄、武器预备和
        -- 进行中投掷的测量不能替代可见路径。
        -- 显式编辑会重建保存的释放状态。
        if P.job and P.job.done and P.signature==signature and P.map==cur_map and P.mode==S.preview_flight then
            P.raw=raw;P.display=P.job;P.visible=true;return
        end
        local environment=(pb and P.raw==raw and P.environment) or P.environment_key(raw)
        -- 点位自带保存时的预测弹道时，优先原样绘制，不再重新预测
        -- （否则预览环境差异会让保存后的弹道和寻点时的弹道不重合）。
        local points=HS.flight.points(raw)
        local recorded=points and #points>=2 and (raw.flight_signature==nil or raw.flight_signature==HS.flight.signature(raw))
        local key=tostring(cur_map).."|"..signature.."|"..tostring(S.preview_flight).."|"..environment
            .."|"..tostring(recorded and points or false).."|"..tostring(raw.flight_complete)
        if raw~=P.raw or key~=P.key then P.display=nil;P.alpha=0;P.visible=false;P.job=nil end
        P.raw,P.environment=raw,environment
        P.signature,P.map,P.mode=signature,cur_map,S.preview_flight
        if recorded then
            P.key=key;P.job={raw=raw,points=points,done=true,complete=raw.flight_complete==true,source="recorded"}
            P.display=P.job;P.visible=true;P.status="预览：已记录弹道";return
        end
        if not S.preview_flight then P.key=key;P.job=nil;P.visible=false;return end
        if key~=P.key or (not P.job and cn>=(P.retry_at or 0)) then
            P.key=key;P.retry_at=cn+16;P.error=nil;P.completed_at=nil
            local job,why=P.start(raw,me,cmd);P.job=job;P.status=why or "预览：计算中"
        end
        if P.job and not P.job.done then
            P.command=cmd
            local ok,why=pcall(P.advance,P.job,24)
            if not ok then P.job=nil;P.retry_at=cn+16;P.status="预览：计算不可用";P.error=tostring(why)
            elseif P.job.done then P.completed_at=cn;P.status=P.job.complete and "预览：估算发射 / 原生弹道" or "预览：部分弹道" end
        end
        if P.job and P.job.done then
            P.status="预览：已保存释放状态 / 原生弹道"
            P.display=P.job;P.visible=true
        elseif P.error then P.visible=false end
    end
    function P.draw()
        if not S.show_flight then return end
        local step=min(1,globals.frametime()*8)
        P.alpha=P.visible and min(1,(P.alpha or 0)+step) or max(0,(P.alpha or 0)-step)
        local j=P.display
        if not j or P.alpha<=.01 then if not P.visible then P.display=nil end;return end
        HS.draw_trajectory(j.points,nil,P.alpha,j.complete,j.bounce_indices)
    end
end

-- 命令状态不跨地图/连接/棋子保留。
function reset_session(cmd, reason)
    HS.prediction.reset()
    HS.core.expire_exit(nil)
    HS.motion,HS.callback_command,HS.first_callback=nil,nil,nil
    reset_all()
    HS.special.restore()
    HS.flight.cancel()
    HS.core.record_cancel()
    HS.recording, HS.rec_text = false, nil
    if HS.ed_reset ~= nil then HS.ed_reset() end
    pb, hold_off, HS.auto, HS.released_cn = nil, false, nil, nil
    HS.held, HS.near_since, PH.dec = nil, nil, nil
    HS.api_moving,HS.api_stop_cn=false,nil
    HS.align_cache, HS.move_type = nil, nil
    jump_release(nil) -- 不留下 +jump 按住
    HS.last_cmd, HS.last_time, HS.pawn = nil, nil, nil
    HS.watch_start, HS.watch_reported, HS.wait = nil, false, reason or "session"
    prev_buttons, prev_touched = cmd and cmd:buttons() or 0, 0
    SYNC.cn, SYNC.final, SYNC.touched = nil, nil, nil
    mv.set, mv.last_pred, mv.pred = false, nil, nil
    PH.next, O.ok = 0, nil
    fx_set(false, nil, true)
end

function HS.session(cmd, me)
    local cn, now = cmd:number(), globals.curtime()
    local id = me:address()
    local changed = (HS.last_cmd ~= nil and cn < HS.last_cmd)
        or (HS.last_time ~= nil and now + 1 < HS.last_time)
        or (HS.pawn ~= nil and id ~= HS.pawn)
    local fresh = HS.last_cmd == nil or changed
    if changed then
        reset_session(cmd, "新会话")
    end
    if fresh then check_map() end
    HS.last_cmd, HS.last_time, HS.pawn = cn, now, id
end

-- 一次快照：如果按住热键但投掷超过 1.5 秒未开始，则写入控制台和
-- scripts\data\db\helper\runtime.json——从中可以看到卡在哪一步。
function HS.observe(cmd, me, g, origin, duck_amount)
    if not hotkey_down or selected == nil or g == nil or pb ~= nil then
        HS.watch_start, HS.watch_reported = nil, false
        return
    end
    local now = globals.curtime()
    HS.watch_start = HS.watch_start or now
    if HS.watch_reported or now - HS.watch_start < 1.5 then return end
    HS.watch_reported = true
    local v, s = me:velocity(), selected
    local row = { build = HS.core.version, command = cmd:number(), time = now,
        wait = HS.wait, hotkey = hotkey_down, bind = hk_raw, auto = S.auto_throw, hold_off = hold_off,
        pin = g.pin, strength = g.strength, throw_time = g.throw, on_fov = s.is_on_fov,
        on_position = s.on_position, quant = PH.quant,
        position = { origin.x, origin.y, origin.z }, target = { s.pos.x, s.pos.y, s.pos.z },
        distance = origin:dist2d(s.pos), speed = v:length2d(), vz = v.z,
        ground = me:on_ground(), duck = duck_amount, need_duck = s.duck,
        walk_rest = mv.vdes, walk_press = mv.need }
    pcall(db.save, "runtime", row)
    log(format("[helper wait] %s | pin %s str %.2f | dist %.3f z %.2f speed %.2f | ground %s duck %.2f | fov %s pos %s",
        HS.wait or "-", tostring(g.pin), g.strength or -1, row.distance, origin.z - s.pos.z,
        row.speed, tostring(row.ground), duck_amount, tostring(s.is_on_fov), tostring(s.on_position)))
end


-- ── 尝试追踪（Debug） ────────────────────────────────────────────────────
-- 开启 Debug 时，每次尝试——从按热键到投掷/后退结束及之后约 1 秒——
-- 按 tick 写入 scripts\data\db\helper_fatality\trace.json（上一次尝试
-- 为 trace_prev.json）。一行是一个 tick：helper 看到了什么、决定了什么、命令发了什么。
-- 文件在过程中（每 3 秒）和尝试结束时重写——即使游戏中途崩溃也存在。
-- 全部在 do 块和 HS 字段中：主区块局部变量近 200 个。
do
    local TAIL, MAX_ROWS, SAVE_EVERY = 64, 1200, 192
    local LEGEND = {
        t = "命令编号", ct = "当前时间", hk = "热键激活", hkr = "热键 API 值",
        ub = "helper 修改前的用户按钮（IN_*：1 attack，2 jump，4 duck，8 forward，16 back，"
            .. "512 left，1024 right，2048 attack2，8192 reload，65536 speed）",
        org = "原点", vel = "速度", gnd = "在地面", duck = "蹲下量 0..1", fl = "pawn 标志",
        mt = "移动类型", cam = "修改前的相机角度", nade = "装备的手雷", pin = "m_bPinPulled",
        thr = "m_fThrowTime", str = "m_flThrowStrength", spot = "选中的投掷点",
        d2 = "到投掷点的 XY 距离", d3 = "到投掷点的 3D 距离", fov = "相机与投掷点的夹角",
        onf = "在 FOV 内", onp = "在点位（d < pos_tol）", cl = "到标记簇的 3D 距离",
        hold = "hold_off", auto = "Auto Throw 拥有已拉环手雷",
        fx = "冲突功能已禁用并验证", st0 = "逻辑前的投掷状态（0 空闲，1 准备，"
            .. "2 助跑，3 投掷，4 已释放，5 完成）", st = "逻辑后的状态", wait = "等待原因",
        int = "helper 按下(=1)/释放(=0)的按钮", mv = "set_move：forward, left",
        walk = "接近：无输入/有完整输入 tick 的停止误差，蹲下",
        strip = "移除的游戏移动 subtick", btn = "最终命令按钮",
        move = "最终命令 forwardmove, leftmove", ang = "最终命令角度",
        cam2 = "修改后的相机（静默：与 cam 一致）", steps = "命令 subtick",
        pr = "cmd:predicted()", tk = "cmd:tick()",
    }
    local CMD_API = {
        "number", "buttons", "set_buttons", "has", "press", "release", "move", "set_move", "view_angles",
        "set_view_angles", "lock_angles", "rotate_movement", "subticks", "add_subtick", "clear_subticks",
        "add_button", "remove_button", "upmove", "set_upmove", "predicted", "tick", "mouse_delta",
    }
    local CVARS = {
        "sv_quantize_movement_input", "sv_subtick_movement_view_angles", "sv_accelerate", "sv_friction",
        "sv_stopspeed", "sv_accelerate_use_weapon_speed", "sv_maxspeed", "sv_cheats", "sv_infinite_ammo",
    }

    local cur, prev, last_on, unsaved = nil, nil, -1, 0
    local last_spot, last_state, last_wait = false, false, false

    local function r3(v)
        if not is_num(v) then return v end
        return floor(v * 1000 + 0.5) / 1000
    end

    function HS.tr_vec(v)
        if v == nil then return nil end
        return { r3(v.x), r3(v.y), r3(v.z) }
    end
    HS.tr_n = r3

    local function env(cmd)
        local cvars = {}
        for i = 1, #CVARS do
            -- bool/int cvar 的 get_float 返回原始位——写入所有三种读取
            local ok, c = pcall(cvar.find, CVARS[i])
            local v = "缺失"
            if ok and c ~= nil then
                local okf, f = pcall(c.get_float, c)
                local oki, n = pcall(c.get_int, c)
                local okb, b = pcall(c.get_bool, c)
                v = { float = okf and f or "?", int = oki and n or "?", bool = okb and b or "?" }
            end
            cvars[CVARS[i]] = v
        end
        local missing = {}
        for i = 1, #CMD_API do
            local m = CMD_API[i]
            local ok, f = pcall(function() return cmd[m] end)
            if not (ok and type(f) == "function") then missing[#missing + 1] = m end
        end
        return {
            build = HS.core.version, map = cur_map, interval = globals.interval(), max_speed = max_speed_now(),
            insecure = memory ~= nil, auto_throw = S.auto_throw, silent = S.silent, fov_limit = S.fov, pos_tol = POS_TOL,
            cvars = cvars, cmd_missing = missing, quant = PH.quant, quant_cvar = PH.qcv ~= nil,
        }
    end

    local function flush()
        cur.errors = seen_errors.list
        pcall(db.save, "trace", cur)
        unsaved = 0
    end

    function HS.tr_event(cn, text)
        if cur == nil then return end
        local e = cur.events
        if #e < 1000 then e[#e + 1] = tostring(cn) .. " " .. text end
    end

    -- 此 tick 的行或 nil（Debug 关闭 / 无尝试）
    function HS.tr_row(cmd)
        local cn = cmd:number()
        if not S.debug then
            if cur ~= nil then
                flush()
                prev, cur = cur, nil
            end
            return nil
        end
        local on = hotkey_down or pb ~= nil or HS.auto ~= nil
        if cur ~= nil and cn < last_on then on = false end -- 新会话：命令编号已重置
        if on then last_on = cn end
        if cur == nil then
            if not on then return nil end
            if prev ~= nil then pcall(db.save, "trace_prev", prev) end
            seen_errors.list = {}
            cur = { legend = LEGEND, env = env(cmd), events = {}, errors = seen_errors.list, rows = {} }
            last_spot, last_state, last_wait = false, false, false
            log("追踪：记录中（Debug 已开启）")
        elseif not on and (cn - last_on > TAIL or cn < last_on) then
            flush()
            log(format("追踪：已保存 %d 个 tick 到 scripts\\data\\db\\helper_fatality\\trace.json", #cur.rows))
            prev, cur = cur, nil
            return nil
        end
        local rows = cur.rows
        if #rows >= MAX_ROWS then table.remove(rows, 1) end
        local row = { t = cn, ct = r3(globals.curtime()) }
        rows[#rows + 1] = row
        unsaved = unsaved + 1
        if unsaved >= SAVE_EVERY then flush() end
        return row
    end

    -- 投掷点/阶段/等待变更——写入 events（投掷点——连同数据库中的原始记录）
    function HS.tr_track(cn, s, state, wait)
        if cur == nil then return end
        local spot = s and s.name or nil
        if spot ~= last_spot then
            last_spot = spot
            local ok, js = pcall(json.encode, s and s.raw or nil)
            HS.tr_event(cn, "投掷点 " .. tostring(spot) .. (ok and js and (" " .. tostring(js)) or ""))
        end
        if state ~= last_state then
            HS.tr_event(cn, format("状态 %s -> %s", tostring(last_state), tostring(state)))
            last_state = state
        end
        if wait ~= last_wait then
            HS.tr_event(cn, "等待 " .. tostring(wait))
            last_wait = wait
        end
    end

    -- 命令的 subtick 步原样：每步的所有字段作为字符串
    function HS.tr_steps(cmd)
        local ok, steps = pcall(cmd.subticks, cmd)
        if not ok or type(steps) ~= "table" then return tostring(steps) end
        local out = {}
        for i = 1, #steps do
            local parts = {}
            for k, v in pairs(steps[i]) do
                parts[#parts + 1] = tostring(k) .. "=" .. tostring(r3(v))
            end
            table.sort(parts)
            out[#out + 1] = concat(parts, " ")
        end
        return out
    end

    -- 释放后玩家附近的弹道。客户端不发送弹道速度（r13：无事件），
    -- 因此方向根据出现点的偏移，当它飞过 8u 时：将飞出 yaw/pitch
    -- 与 release 事件中的投掷点角度比较
    local proj = {}
    function HS.tr_proj(me, cn)
        if cur == nil then return end
        local ok, list = pcall(entity.all)
        if not ok or type(list) ~= "table" then
            if not proj.warned then
                proj.warned = true
                HS.tr_event(cn, "弹道：entity.all() -> " .. type(list))
            end
            return
        end
        local at = me:origin()
        for _, e in pairs(list) do
            local okc, cls = pcall(e.class_name, e)
            if okc and type(cls) == "string" and cls:find("Projectile", 1, true) then
                local oka, addr = pcall(e.address, e)
                local oko, o = pcall(e.origin, e)
                if oka and oko and o ~= nil then
                    local p = proj[addr]
                    if p == nil then
                        if o:dist(at) < 400 then
                            proj[addr] = { x = o.x, y = o.y, z = o.z, cn = cn }
                            HS.tr_event(cn, format("弹道 %s 生成于 %.1f %.1f %.1f", cls, o.x, o.y, o.z))
                        end
                    elseif not p.done then
                        local dx, dy, dz = o.x - p.x, o.y - p.y, o.z - p.z
                        local d = sqrt(dx * dx + dy * dy + dz * dz)
                        if d > 8 then
                            p.done = true
                            HS.tr_event(cn, format("弹道 %s 飞行 yaw %.2f pitch %.2f（%.1fu，%d tick）",
                                cls, deg(atan2(dy, dx)), -deg(math.asin(max(-1, min(1, dz / d)))), d, cn - p.cn))
                        end
                    end
                end
            end
        end
    end

    function HS.tr_count()
        return cur ~= nil and #cur.rows or nil
    end

    function HS.tr_flush()
        if cur ~= nil then flush() end
    end
end


-- ── 点位选择 ──────────────────────────────────────────────────────────────

local function by_dist(a, b) return a.dist < b.dist end

local function update_world(clusters, me, origin, eye, move_type)
    if tick >= next_refresh then
        next_refresh = tick + LIST_REFRESH
        local n = 0
        for i = 1, #clusters do
            local c = clusters[i]
            local d = origin:dist(c.pos)
            c.dist = d
            if d <= DRAW_DIST then
                n = n + 1
                draw_list[n] = c
            else
                c.alpha = 0
            end
        end
        for i = #draw_list, n + 1, -1 do draw_list[i] = nil end
        if n > MAX_DRAW then
            table.sort(draw_list, by_dist)
            for i = n, MAX_DRAW + 1, -1 do
                draw_list[i].alpha = 0
                draw_list[i] = nil
            end
            n = MAX_DRAW
        end
        draw_n = n
        if trace_cursor > n then trace_cursor = 0 end
    end

    -- 可见性：每 tick 固定的追踪预算（只能在 createmove 中追踪）
    if draw_n > 0 then
        local budget = trace_all and draw_n or min(TRACE_BUDGET, draw_n)
        trace_all = false
        for _ = 1, budget do
            trace_cursor = trace_cursor % draw_n + 1
            local c = draw_list[trace_cursor]
            local ok, tr = pcall(trace.line, eye, c.draw_pos, me)
            c.visible = not ok or tr == nil or not tr.hit or (tr.fraction or 1) > 0.97
        end
    end

    local best, best_d = nil, ACTIVE_DIST
    for i = 1, draw_n do
        local c = draw_list[i]
        local d = origin:dist(c.pos)
        c.dist = d
        if d <= best_d then best, best_d = c, d end
    end
    active = best

    -- beta：选择最小 FOV；Off/Legit 的启动精度为 0.3 度
    selected = nil
    if best ~= nil then
        local cam = engine.view_angles()
        if cam == nil then return end
        local ladder = move_type == 9
        local fov_limit = S.aim_mode == 2 and S.fov or 0.3
        local bf = math.huge
        for j = 1, #best do
            local s = best[j]
            local dp, dyw = cam.x - s.pitch, normalize_yaw(cam.y - s.yaw)
            local fov = sqrt(dp * dp + dyw * dyw)
            s.fov, s.is_on_fov = fov, fov <= fov_limit
            -- 到达判断基于实际起跑点（偏移后的），而非原始投掷点
            local sp = HS._spot_start_pos(s)
            local dist = origin:dist(sp)
            local dist_2d = origin:dist2d(sp)
            if dist_2d < 1.5 and abs(origin.z - s.pos.z) <= 4 then dist = dist_2d end
            -- 到达（HS.held）——点位保持"我们的"，余量 PH.hold
            s.on_position = dist < (ladder and 0.45 or POS_TOL) or (HS.held == s and dist < PH.hold)
            if fov < bf then selected, bf = s, fov end
        end
    end
end

local function on_createmove(cmd)
    local p0 = HS.perf.reports < 3 and os.clock() or nil
    if p0 and not HS.perf.active then HS.perf.read_start = HS.perf.cfg_reads end
    tick = tick + 1
    if tick % 64 == 0 then check_map() end
    update_phys() -- 每秒一次：物理和量化 cvar（PH.send 需要）
    jump_release(cmd:number()) -- 控制台 +jump 保持 3 tick
    mv.set, mv.vdes, mv.need, mv.stripped = false, nil, nil, 0
    mv.last_pred, mv.pred = mv.pred, nil -- 上一 tick 的预测与当前速度比对
    for i = 1, #SYNC do HS.intent[SYNC[i]] = nil end

    local me = entity.local_pawn()
    if me == nil or not me:alive() or not resolve_offsets() then
        reset_session(cmd, "非活动")
        draw_n, active, selected, hotkey_down, eye_pos, dbg = 0, nil, nil, false, nil, nil
        prev_buttons, prev_touched = cmd:buttons(), 0
        SYNC.cn, SYNC.final, SYNC.touched = nil, nil, nil
        return
    end

    HS.session(cmd, me)
    HS.core.expire_exit(cmd)
    HS.first_callback=HS.callback_command~=cmd:number()
    HS.callback_command=cmd:number()
    local motion,motion_error=lineup.motion_state(cmd)
    HS.motion=motion
    local previous_error=HS.motion_error
    HS.motion_error=not motion and tostring(motion_error) or nil
    if HS.motion_error and HS.motion_error~=previous_error then
        log("Lineup API 移动状态：",HS.motion_error)
        pcall(db.save,"movement_state_error",{command=cmd:number(),error=HS.motion_error,build=HS.core.version})
    elseif previous_error and motion then pcall(db.save,"movement_state_error",{}) end
    HS.flight.tick(me, cmd:number())
    hotkey_down = read_hotkey()
    -- 绑定到 E / R：游戏并行收到 +use / +reload——移除它们及其 subtick 步
    if hotkey_down then
        local game_btn = ({ [0x45] = B.use, [0x52] = B.reload })[hk_key or 0]
        if game_btn ~= nil and cmd:has(game_btn) then pcall(cmd.remove_button, cmd, game_btn) end
    end
    local ub = cmd:buttons() -- 用户按下的（我们修改前）
    jump_watch(cmd:number(), ub)

    local origin = me:origin()
    local duck_amount, view_z = read_duck(me)
    local eye = vector(origin.x, origin.y, origin.z + view_z)
    eye_pos = eye
    local move_type = O.movetype and me:get(O.movetype, "byte") or 0
    HS.move_type = move_type

    local wpn = me:weapon()
    local wname = grenade_of(wpn)
    local g = nil
    if wname ~= nil and wname ~= "weapon_knife" then
        g = {
            pin = wpn:get(O.pin, "bool"),
            throw = wpn:get(O.throw, "float"),
            strength = wpn:get(O.strength, "float"),
        }
    end
    HS.pin_pending = g ~= nil and not g.pin and (g.throw or 0) == 0

    if wname ~= cur_weapon then
        -- 上一颗手雷的标记渐隐，新的从零出现
        fade_n = 0
        for i = 1, draw_n do
            local c = draw_list[i]
            if c.alpha > 0.01 then
                fade_n = fade_n + 1
                fade_list[fade_n] = c
            end
        end
        for i = #fade_list, fade_n + 1, -1 do fade_list[i] = nil end
        fade_weapon = cur_weapon

        local clusters = wname and by_weapon[wname]
        if clusters ~= nil then
            for i = 1, #clusters do clusters[i].alpha = 0 end
        end

        cur_weapon = wname
        draw_n = 0
        next_refresh, trace_cursor = 0, 0
        trace_all = true
    end

    if HS.preview_pending and pb == nil and HS.auto == nil and not HS.recording then
        HS.preview_pending = false
        rebuild()
    end
    local clusters = wname and by_weapon[wname]
    if clusters ~= nil then
        update_world(clusters, me, origin, eye, move_type)
    else
        draw_n, active, selected = 0, nil, nil
    end

    HS.core.record_tick(cmd,me,wname,duck_amount)
    if editor_tick then editor_tick(me, origin, wname, duck_amount, cmd:number(), ub, g) end
    HS.prediction.tick(me,cmd:number(),cmd)

    -- helper 引导、持有手雷或投掷时（CS:GO 中的 override），以及 Record Throw
    -- 进行中时，禁用读取功能——使记录的投掷与回放一致
    local p1 = p0 and os.clock()
    if HS.aa.saved ~= nil and not HS.aa.active and not HS.aa.prepared then HS.aa.restore() end
    local controlling=HS.core.recording==nil and (pb~=nil or HS.exit_guard~=nil or HS.auto~=nil or HS.recording==true
        or (hotkey_down and selected~=nil and wname~=nil))
    if not controlling and HS.special.saved~=nil then HS.special.restore() end
    local fenced = fx_set(controlling,cmd:number())
    local p2 = p0 and os.clock()

    -- Debug 追踪：helper 在逻辑前看到了什么
    local row = HS.tr_row(cmd)
    if row ~= nil then
        local s, n = selected, HS.tr_n
        row.hk, row.hkr, row.ub = hotkey_down, hk_raw, ub
        row.org, row.vel, row.gnd = HS.tr_vec(origin), HS.tr_vec(me:velocity()), me:on_ground()
        row.duck, row.fl, row.mt = n(duck_amount), me:flags(), move_type
        local cam = engine.view_angles()
        row.cam, row.nade = HS.tr_vec(cam), wname
        if g ~= nil then row.pin, row.thr, row.str = g.pin, n(g.throw), n(g.strength) end
        if s ~= nil then
            row.spot, row.d2, row.d3 = s.name, n(origin:dist2d(s.pos)), n(origin:dist(s.pos))
            row.onf, row.onp = s.is_on_fov, s.on_position
            if cam ~= nil then
                local dp, dyw = cam.x - s.pitch, normalize_yaw(cam.y - s.yaw)
                row.fov = n(sqrt(dp * dp + dyw * dyw))
            end
        end
        if active ~= nil then row.cl = n(active.dist) end
        row.hold, row.auto, row.fx, row.st0 = hold_off, HS.auto ~= nil, fenced, pb and pb.state or 0
    end

    -- 即使手中没有手雷：投掷后的后退也应播放完毕
    logic(cmd, me, wpn, wname, g, origin, ub, duck_amount, fenced)
    -- clear_move 在第一个回调中先于 jump_press。显式拥有当前命令，
    -- 不等待异步控制台输入。
    if HS.cjump~=nil then button_state(cmd,B.jump,true)
    elseif HS.cjump_up==cmd:number() then button_state(cmd,B.jump,false) end
    HS.core.apply_exit(cmd,true)
    local boosting = HS.boost_air(me)
    if boosting and row ~= nil then row.boost, row.bfree = true, HS.boost_free(cmd) end
    if boosting then
        -- 空中输入由 autostrafer 拥有：不停止也不写入移动
    elseif not mv.set and band(ub,MOVE_KEYS)==0
        and (HS.api_moving or HS.api_stop_cn==cmd:number()) then
        set_move(0,0);HS.api_stop_cn=cmd:number()
    elseif not mv.set and band(ub,MOVE_KEYS)~=0 then
        HS.api_moving,HS.api_stop_cn=false,nil
    end
    HS.observe(cmd, me, g, origin, duck_amount)
    local p3 = p0 and os.clock()

    -- 追踪：helper 决定了什么
    if row ~= nil then
        local n = HS.tr_n
        row.st, row.wait = pb and pb.state or 0, HS.wait
        local it = {}
        for i = 1, #SYNC do
            local w = HS.intent[SYNC[i]]
            if w ~= nil then it[#it + 1] = SYNC[i] .. "=" .. (w and 1 or 0) end
        end
        row.int = concat(it, " ")
        if mv.set then row.mv = { n(mv.f), n(mv.l) } end
        -- 数组内无 nil：稀疏数组 JSON 不会保存（-1 = 未计算完整 tick）
        if mv.vdes ~= nil then row.walk = { n(mv.vdes), mv.need and n(mv.need) or -1, mv.crouch == true } end
        HS.tr_track(cmd:number(), selected, pb and pb.state or 0, HS.wait)
        -- 释放后寻找弹道：它实际飞向哪里
        if HS.released_cn ~= nil and cmd:number() - HS.released_cn < 64 then HS.tr_proj(me, cmd:number()) end
    end

    -- 在确认手动退出前，保持目标角度独立于相机输入。
    -- 在序列化移动前瞄准，使非静默 yaw 变化保持其世界方向。
    if pb ~= nil and pb.state ~= ST_FINISHED then
        aim(cmd, pb.command_spot or pb.spot)
        if pb.aimed and pb.run_ticks and not pb.silent and not boosting then
            local cam = engine.view_angles()
            local d = rad(pb.spot.run_yaw_abs - (cam and cam.y or pb.spot.run_yaw_abs))
            set_move(cos(d), sin(d))
        end
    end
    if mv.set then
        mv.stripped = strip_move_steps(cmd)
        PH.send(cmd, mv.f, mv.l)
    end
    sync_buttons(cmd, ub)
    -- 在移动/按钮后序列化基础/历史角度，不写入相机。
    if pb ~= nil and pb.state ~= ST_FINISHED then aim(cmd, pb.command_spot or pb.spot) end
    HS.core.apply_exit(cmd,false)
    if p0 then HS.perf_cmd(p0, p1, p2, p3, os.clock()) end

    -- 追踪：最终命令发了什么
    if row ~= nil then
        local n = HS.tr_n
        row.strip, row.btn = mv.stripped, cmd:buttons()
        local okm, f, l = pcall(cmd.move, cmd)
        if okm then row.move = { n(f), n(l) } end
        row.ang, row.cam2 = HS.tr_vec(cmd:view_angles()), HS.tr_vec(engine.view_angles())
        -- 保持命令时序和角度拥有，与最终序列化角度并列。
        -- 这区分控制台跳跃调度和观察到的跳跃输入。
        row.jump_requested = HS.cjump
        row.exit_guard_command=HS.exit_guard and HS.exit_guard.command
        row.jump_command_input=HS.cjump~=nil and band(cmd:buttons(),B.jump)~=0
        row.aa_active = HS.aa.active == true
        if pb ~= nil then
            row.throw_start, row.released_at = pb.throw_at, pb.released_at
            row.release_after, row.spawn_time = pb.release_after, pb.spawn_time
            row.aimed, row.route = pb.aimed == true, pb.route == true
            row.jump_observed_at=pb.jump_observed_at
            row.launch_snapshot=pb.launch_snapshot
            row.angle_owned_at,row.angle_reason=pb.angle_owned_at,pb.angle_reason
        end
        row.api_history_count=HS.api_history_count
        row.api_movement=HS.api_movement
        row.api_version=lineup.version
        row.motion=HS.motion
        row.first_callback=HS.first_callback
        -- 主帧后 Lua 处理后的前一个拥有命令。
        -- 保留其自己的编号：此记录故意落后一个回调。
        row.api_final=lineup.last_finalized()
        if row.api_final then
            row.api_final.angles=HS.tr_vec(row.api_final.angles)
            row.api_final.movement_basis=HS.tr_vec(row.api_final.movement_basis)
        end
        row.steps = HS.tr_steps(cmd)
        local okp, pr = pcall(cmd.predicted, cmd)
        if okp and type(pr) ~= "table" then row.pr = pr end
        local okt, tk = pcall(cmd.tick, cmd)
        if okt and type(tk) ~= "table" then row.tk = tk end
    end

    if S.debug then
        local s = selected
        dbg = format("热键 %s [%s] | 自动 %s | 量化 %s | 手雷 %s | 点位 %s | 距离 %.2f/%.2f | fov %s pos %s | 拉环 %s | 力度 %.2f | 速度 %.1f | 蹲下 %.2f | %s | 等待 %s%s",
            tostring(hotkey_down), hk_raw or "", tostring(S.auto_throw), tostring(PH.quant),
            wname or "-", s and s.name or "-", s and origin:dist2d(s.pos) or -1, POS_TOL,
            s and tostring(s.is_on_fov) or "-", s and tostring(s.on_position) or "-",
            g and tostring(g.pin) or "-", g and g.strength or -1, me:velocity():length2d(), duck_amount,
            pb and ({ "准备", "助跑", "投掷", "已释放", "完成" })[pb.state] or "空闲",
            HS.wait or "-", hold_off and " | hold_off" or "")
        local rec = HS.tr_count()
        if rec ~= nil then dbg = format("REC %d | ", rec) .. dbg end
        if mv.vdes ~= nil then
            local sent = cmd:view_angles()
            -- rest：无输入将停在哪里，press：如果给完整 tick（到目标，u）
            dbg = dbg .. format(" | 行走 rest %.2f press %s crouch %s move %.2f %.2f yaw %.0f stripped %d | calc %s real %.1f",
                mv.vdes, mv.need and format("%.2f", mv.need) or "-", tostring(mv.crouch),
                mv.set and mv.f or 0, mv.set and mv.l or 0, sent and sent.y or 0,
                mv.stripped or 0, mv.last_pred and format("%.1f", mv.last_pred) or "-", me:velocity():length2d())
        end
        dbg=dbg..format(" | API %s history %s basis %s",lineup.version,tostring(HS.api_history_count or "-"),
            HS.api_movement and HS.api_movement.basis or "-")
    else
        dbg = nil
    end
end

-- ── 视觉 ───────────────────────────────────────────────────────────────────
-- 所有视觉在 do 块中：其局部变量仅用于绘制，块结束后不占用
-- 主区块空间（LuaJIT 限制——200 个活动局部变量）。

local on_render
do
    -- 字体异步加载（font:loaded()）；未就绪时——用菜单字体绘制文字，
    -- 不缓存测量
    local function make_font(size)
        size = max(1, tonumber(size) or 13)
        local handle
        if type(VIS.font) == "string" and VIS.font ~= "" then
            local ok, f = pcall(render.font, VIS.font, size)
            if ok then handle = f end
        end
        return { handle = handle, size = size }
    end
    local font = make_font(VIS.font_size)
    local font_aim = make_font(VIS.aim_size)
    local font_aim_small = make_font(max(1, VIS.aim_size - 2))

    local function font_ready(f)
        if f.handle == nil then return true end
        local ok, ready = pcall(f.handle.loaded, f.handle)
        return ok and ready == true
    end

    local icons = {}
    for weapon, name in pairs(ICON_NAME) do
        local ok, tex = pcall(render.icon, name, VIS.icon_size)
        if ok and tex ~= nil then
            local ok2, w, h = pcall(tex.size, tex)
            if not ok2 or w == nil then w, h = VIS.icon_size, VIS.icon_size end
            icons[weapon] = { tex = tex, w = w, h = h }
        else
            log("图标加载失败：", name)
        end
    end

    local aim_r = floor(VIS.aim_size * AIM_R_K * 2 + 0.5) * 0.5
    local aim_glow = floor(aim_r * AIM_GLOW_K + 0.5)
    local aim_gap = floor(VIS.aim_size * AIM_GAP_K + 0.5)
    local aim_pad_y = floor(VIS.aim_size * AIM_PAD_Y_K + 0.5)

    -- 可复用颜色：帧内不分配内存
    local col_glow, col_glow0 = { r = 0, g = 0, b = 0, a = 0 }, { r = 0, g = 0, b = 0, a = 0 }
    local col_icon, col_text, col_desc = { r = 0, g = 0, b = 0, a = 0 }, { r = 0, g = 0, b = 0, a = 0 }, { r = 0, g = 0, b = 0, a = 0 }
    local col_bg = { r = 8, g = 8, b = 8, a = 0 }
    local col_mix = { r = 0, g = 0, b = 0, a = 0 }

    local function approach(v, goal, step_)
        if v < goal then return min(goal, v + step_) end
        if v > goal then return max(goal, v - step_) end
        return v
    end

    local function tint(dst, src, a)
        dst.r, dst.g, dst.b, dst.a = src.r, src.g, src.b, src.a * a
        return dst
    end

    local function shade(dst, src, k, a)
        dst.r, dst.g, dst.b, dst.a = src.r * k, src.g * k, src.b * k, src.a * a
        return dst
    end

    local function mix(dst, c1, c2, k, a)
        dst.r = c1.r + (c2.r - c1.r) * k
        dst.g = c1.g + (c2.g - c1.g) * k
        dst.b = c1.b + (c2.b - c1.b) * k
        dst.a = (c1.a + (c2.a - c1.a) * k) * a
        return dst
    end

    -- 测量和渲染使用相同字体和大小，包括内置字体。
    local function measure(f, text)
        if not font_ready(f) then return nil end
        local w, h = render.text_size(text, "", f.size, f.handle)
        if w == nil or w <= 0 or h == nil or h <= 0 then return nil end
        return w, h
    end

    local function draw_text(f, x, y, col, s)
        render.text(x, y, col, s, "", f.size, f.handle)
    end

    local function draw_bg(x1, y1, x2, y2, a)
        local bg = S.background
        if bg <= 0 or a <= 0 then return end
        tint(col_bg, S.background_color, bg * a)
        render.rect_filled(x1, y1, x2 - x1, y2 - y1, col_bg, BG_ROUND)
    end

    -- 柔和光斑：中心——颜色，边缘——透明（线性衰减比二次方 NL 更亮——
    -- 因此 alpha 较低）
    local function draw_glow(x, y, size, a, src)
        a = a * (S.glow_strength or 100) / 100
        if a <= 0 then return end
        src = src or S.icon_color
        tint(col_glow, src, a * 1)
        col_glow0.r, col_glow0.g, col_glow0.b, col_glow0.a = src.r, src.g, src.b, 0
        render.circle_gradient(x, y, size * 0.5, col_glow, col_glow0, 32)
    end

    -- glow + 图标；(x, y)——图标中心，h——其高度
    local function draw_icon(x, y, icon, h, a, glow_a, color)
        color=color or S.icon_color
        draw_glow(x, y, floor(h * GLOW_SCALE), glow_a,color)
        if icon == nil then return end
        local w = icon.w * h / icon.h
        render.image(icon.tex, floor(x - w * 0.5 + 0.5), floor(y - h * 0.5 + 0.5), floor(w + 0.5), h,
            tint(col_icon, color, a))
    end

    local function icon_width(icon, h)
        return icon and floor(icon.w * h / icon.h + 0.5) or 0
    end

    -- Font Awesome Free triangle-exclamation (CC BY 4.0)；共享纹理。
    local warning_texture
    if type(render.load_svg) == "function" then
        local ok, texture = pcall(render.load_svg, "unsafe_marker.svg", 64)
        if ok then warning_texture = texture end
    end
    local warning_color = {r=255,g=196,b=64,a=255}
    local warning_size = max(10, font.size)
    local warning_gap = max(4, floor(font.size * .35 + .5))

    local function draw_warning(x, y, h, a)
        local w = h * (512 / 448)
        warning_color.a = 255 * a
        if warning_texture then
            render.image(warning_texture,x,y,w,h,warning_color)
        else
            -- 纹理尚未可用时保持指示器可见。
            render.line(x+w*.5,y,x+w,y+h,warning_color,1.3)
            render.line(x+w,y+h,x,y+h,warning_color,1.3)
            render.line(x,y+h,x+w*.5,y,warning_color,1.3)
            render.line(x+w*.5,y+h*.35,x+w*.5,y+h*.65,warning_color,1.3)
            render.circle_filled(x+w*.5,y+h*.82,1,warning_color)
        end
    end

    local function measure_ground(c)
        if c.row_metrics ~= nil then return end
        local rows, width, height = {}, 0, 0
        local gap = max(1, floor(font.size * .15 + .5))
        for i = 1, #c.names do
            local w, h = measure(font, c.names[i])
            if w == nil then return end
            local unsafe = c.unsafe_names and c.unsafe_names[c.names[i]] == true
            local rh = unsafe and max(h,warning_size) or h
            local rw = w + (unsafe and (warning_gap + warning_size*512/448) or 0)
            rows[i] = {w=w,h=h,height=rh,top=height,unsafe=unsafe}
            width, height = max(width,rw), height+rh+gap
        end
        c.row_metrics, c.tw, c.th = rows, width, max(0,height-gap)
    end

    -- 图标、文本块和背景共享完全相同的垂直中心。
    local function ground_box(c, x, y, w, h, text_a)
        local iy = y + (c.lines > 1 and S.icon_offset or S.icon_offset1)
        local left = x - w*.5
        local right, top, bottom, ttop = left+w, iy-h*.5, iy+h*.5, nil
        if text_a > 0 and c.tw ~= nil then
            ttop = iy-c.th*.5
            right = left+w+(ICON_GAP+c.tw)*text_a
            local extra = max(0,c.th-h)*.5*text_a
            top, bottom = top-extra, bottom+extra
        end
        return left, top, right, bottom, iy, ttop
    end

    local function draw_ground(c, x, y, a, text_a, icon)
        local h = S.icon_size
        local w = icon_width(icon, h)
        measure_ground(c)
        local left, top, right, bottom, iy, ttop = ground_box(c,x,y,w,h,text_a)
        draw_bg(left-S.bg_pad,top-BG_PAD_Y,right+S.bg_pad,bottom+BG_PAD_Y,a)
        local editing=false;local edited_name
        if HS.ed_matches then for _,s in ipairs(c) do
            if HS.ed_matches(s) then editing=true;edited_name=s.name;break end
        end end
        draw_icon(x,iy,icon,h,a,a*(editing and .75 or .4),editing and HS.editor_color or nil)
        if ttop ~= nil then
            local tx = left+w+ICON_GAP
            for i = 1, #c.names do
                local row = c.row_metrics[i]
                local col = tint(col_text,editing and c.names[i]==edited_name and HS.editor_color or S.text_color,a*text_a)
                draw_text(font,tx,ttop+row.top+(row.height-row.h)*.5,col,c.names[i])
                if row.unsafe then
                    draw_warning(tx+row.w+warning_gap,ttop+row.top+(row.height-warning_size)*.5,warning_size,a*text_a)
                end
            end
        end
    end

    -- 瞄准标记：[背景] 点 + 名称；点颜色过渡到"就绪"，投掷时——
    -- glow 脉动。
    local function draw_aim(s, x, y, a, state)
        x, y = floor(x + 0.5), floor(y + 0.5)

        local goal = state > 0 and 1 or 0
        local k = approach(s.ready_k or goal, goal, globals.frametime() * 5)
        s.ready_k = k
        k = k * k * (3 - 2 * k)

        mix(col_mix, S.idle_color, S.ready_color, k, 1)
        local editing=HS.ed_matches and HS.ed_matches(s)
        if editing then tint(col_mix,HS.editor_color,1) end
        local glow_a = 0.2 + 0.45 * k
        if editing then glow_a=.65 end
        if state == 2 then glow_a = glow_a + 0.25 * sin(globals.realtime() * 12) end

        if s.tw == nil then
            local mw, mh = measure(font_aim, s.name)
            local dw, dh
            if s.desc then dw, dh = measure(font_aim_small, s.desc) end
            if mw ~= nil and (s.desc == nil or dw) then
                s.tw, s.th = mw, mh
                if dw then s.dw, s.dh = dw, dh end
            end
        end

        if s.tw == nil then
            draw_glow(x, y, aim_glow, a * glow_a, col_mix)
            render.circle_filled(x, y, aim_r, tint(col_icon, col_mix, a))
            return
        end

        local show_desc = s.desc ~= nil
        local name_step = s.th + max(1, floor(font_aim.size * .15 + .5))
        local th = show_desc and (name_step + s.dh) or s.th
        local tw = show_desc and max(s.tw, s.dw) or s.tw

        local left = x - aim_r
        local text_x = x + aim_r + aim_gap
        local half_h = max(aim_r * 2, th) * 0.5
        draw_bg(left - S.aim_bg_pad, y - half_h - aim_pad_y, text_x + tw + S.aim_bg_pad, y + half_h + aim_pad_y, a)

        draw_glow(x, y, aim_glow, a * glow_a, col_mix)
        render.circle_filled(x, y, aim_r, tint(col_icon, col_mix, a))

        local top = y - th * .5
        draw_text(font_aim, text_x, top, tint(col_text, editing and HS.editor_color or S.text_color, a), s.name)
        if show_desc then
            draw_text(font_aim_small, text_x, top + name_step,
                shade(col_desc, S.text_color, 0.6, a), s.desc)
        end
    end

    local RISE = 5
    local DECLUTTER_PAD = 2

    local vis, vis_n = {}, 0
    local placed = {}

    local function prepare_cluster(c, goal, icon, cam, ft)
        local al = approach(c.alpha, goal, ft * 6)
        c.alpha = al
        if al <= 0.01 then return end
        local d = cam:dist(c.draw_pos)
        local fade = 1 - d / DRAW_DIST
        if fade <= 0 then return end
        fade = fade * fade * (3 - 2 * fade)
        local sx, sy = render.world_to_screen(c.draw_pos)
        if sx == nil then return end
        local e = al * al * (3 - 2 * al)
        c.sx = floor(sx + 0.5)
        c.sy = floor(sy + (1 - e) * RISE + 0.5)
        c.cam_d = d
        c.draw_a = e * fade
        c.text_base = min(1, max(0, (TEXT_DIST - d) / 120))
        c.icon = icon
        measure_ground(c)
        vis_n = vis_n + 1
        vis[vis_n] = c
    end

    local function by_cam_dist(a, b) return a.cam_d < b.cam_d end

    local function overlaps(x1, y1, x2, y2, n)
        for j = 1, n do
            local r = placed[j]
            if x1 < r[3] and x2 > r[1] and y1 < r[4] and y2 > r[2] then return true end
        end
        return false
    end

    -- 布局：近的优先，远的标签在占用位置折叠为图标
    local function declutter(ft)
        for i = #vis, vis_n + 1, -1 do vis[i] = nil end
        table.sort(vis, by_cam_dist)

        local h = S.icon_size
        local px, py = S.bg_pad, BG_PAD_Y
        local n = 0
        for i = 1, vis_n do

            local c = vis[i]
            local w = icon_width(c.icon, h)

            local il, it, ir, ib = ground_box(c, c.sx, c.sy, w, h, 0)
            il, it, ir, ib = il - px, it - py, ir + px, ib + py

            local m = (c.text_k or 1) > 0.5 and -DECLUTTER_PAD or DECLUTTER_PAD
            local mi = (c.dim_k or 1) > 0.7 and -DECLUTTER_PAD or DECLUTTER_PAD

            local icon_free = c == active or not overlaps(il - mi, it - mi, ir + mi, ib + mi, n)

            local text_goal = 0
            local fl, ft_, fr, fb = il, it, ir, ib
            if c.row_metrics ~= nil and c.text_base > 0 and icon_free then
                fl, ft_, fr, fb = ground_box(c, c.sx, c.sy, w, h, 1)
                fl, ft_, fr, fb = fl - px, ft_ - py, fr + px, fb + py
                if c == active or not overlaps(fl - m, ft_ - m, fr + m, fb + m, n) then
                    text_goal = 1
                end
            end

            c.text_k = approach(c.text_k or text_goal, text_goal, ft * 8)
            c.dim_k = approach(c.dim_k or 1, icon_free and 1 or 0.35, ft * 8)

            n = n + 1
            local r = placed[n]
            if r == nil then
                r = {}
                placed[n] = r
            end
            if text_goal == 1 then
                r[1], r[2], r[3], r[4] = fl, ft_, fr, fb
            else
                r[1], r[2], r[3], r[4] = il, it, ir, ib
            end
        end
    end

    local DBG_COL = { r = 255, g = 255, b = 255, a = 255 }
    local REC_COL = { r = 255, g = 90, b = 90, a = 255 }

    function on_render()
        HS.prediction.draw()
        if dbg ~= nil then
            local sw, sh = render.screen_size()
            render.text(floor(sw * 0.5), floor(sh * 0.72), DBG_COL, dbg, "cs", font.size, font.handle)
        end
        if HS.rec_text ~= nil then -- 录制投掷：当前等待记录的内容
            local sw, sh = render.screen_size()
            render.text(floor(sw * 0.5), floor(sh * 0.25), REC_COL, HS.rec_text, "cs", font_aim.size, font_aim.handle)
        end
        if HS.ed_draw ~= nil then HS.ed_draw(font) end -- 正在编辑的投掷点在世界中显示（菜单已打开）
        if draw_n == 0 and fade_n == 0 and #aim_list == 0 then return end
        local cam = eye_pos
        if cam == nil then return end

        local ft = globals.frametime()
        local walls = S.walls
        local icon = icons[cur_weapon]

        vis_n = 0

        if fade_n > 0 then
            local fade_icon = icons[fade_weapon]
            local alive = 0
            for i = 1, fade_n do
                local c = fade_list[i]
                prepare_cluster(c, 0, fade_icon, cam, ft)
                if c.alpha > 0.01 then
                    alive = alive + 1
                    fade_list[alive] = c
                end
            end
            for i = fade_n, alive + 1, -1 do fade_list[i] = nil end
            fade_n = alive
        end

        for i = 1, draw_n do
            local c = draw_list[i]
            local goal = (c.visible or c == active) and 1 or (walls and 0.35 or 0)
            prepare_cluster(c, goal, icon, cam, ft)
        end

        declutter(ft)
        for i = vis_n, 1, -1 do
            local c = vis[i]
            draw_ground(c, c.sx, c.sy, c.draw_a * c.dim_k, c.text_base * c.text_k, c.icon)
        end

        -- 准星标记：每个聚类有自己的透明度，旧的平滑淡出
        if active ~= nil and not active.in_aim then
            active.in_aim = true
            active.aim_a = 0
            aim_list[#aim_list + 1] = active
        end

        local n = 0
        for i = 1, #aim_list do
            local c = aim_list[i]
            local al = approach(c.aim_a, c == active and 1 or 0, ft * 6)
            c.aim_a = al
            if al > 0.01 or c == active then
                n = n + 1
                aim_list[n] = c
                if al > 0.01 then
                    local e = al * al * (3 - 2 * al)
                    for j = 1, #c do
                        local s = c[j]
                        local sx, sy = render.world_to_screen(s.aim)
                        if sx ~= nil then
                            sy = sy + (1 - e) * RISE
                            local is_sel = s == selected
                            local state = 0
                            if pb ~= nil and pb.spot == s and pb.state < ST_FINISHED then
                                state = 2
                            elseif is_sel and hotkey_down and s.is_on_fov and s.on_position then
                                state = 1
                            end
                            draw_aim(s, sx, sy, e * ((is_sel or state == 2) and 1 or 0.5), state)
                        end
                    end
                end
            else
                c.in_aim = nil
            end
        end
        for i = #aim_list, n + 1, -1 do aim_list[i] = nil end
    end
end

-- ── 编辑器 ─────────────────────────────────────────────────────────────────
-- 与 CS:GO 版本一样（模仿 helper_beta 的 builder），基于 neverwin 菜单元素：
--  Sources —— 来源（投掷点集合）：列表 + "+ New source"、启用、名称、创建 /
--    重命名 / 删除（再次点击确认）、通过剪贴板导出 / 导入、导入文件；
--  Lineups —— 所选来源的投掷点：手雷、搜索、所有地图、列表 + "+ New lineup"、
--    在此打开投掷点 —— 打开你在游戏中准星对准的那个投掷点；
--  Editor —— 单个投掷点：名称、描述、设置位置（从自身获取位置/角度/手雷/下蹲）、
--    投掷按键、跳跃和延迟、助跑、恢复；保存、录制投掷、通过剪贴板
--    导出 / 导入投掷点、删除。菜单打开时，正在编辑的投掷点会在世界中高亮。
-- 编辑器修改的是记录的副本：它不认识的字段（points、tickrate 等）会被保留。
-- neverwin 中的分组不会隐藏 —— 我们逐个隐藏元素（relayout）。:set() 不会触发
-- 回调，因此不需要像 pui 那样的回声防护。导入/导出文件与数据库在同一目录：
-- scripts\data\db\helper\<名称>.json。所有内容都在函数内：它有自己的局部变量限制。

do
    local function editor()
        local MAX_SOURCES = 16
        local SHORT = {
            weapon_smokegrenade = "Smoke", weapon_flashbang = "Flash", weapon_hegrenade = "HE",
            weapon_molotov = "Molotov", weapon_decoy = "Decoy", weapon_knife = "Movement",
        }
        local ORDER = { weapon_smokegrenade = 1, weapon_flashbang = 2, weapon_molotov = 3, weapon_hegrenade = 4, weapon_decoy = 5 }
        local SHOW = { "Smoke", "Flash", "Molotov", "HE", "Decoy" }
        local SHOW_WEAPON = {
            Smoke = "weapon_smokegrenade", Flash = "weapon_flashbang", Molotov = "weapon_molotov",
            HE = "weapon_hegrenade", Decoy = "weapon_decoy",
        }
        -- 方向与 helper_beta/#106 一致：助跑 —— 相对投掷点朝向，恢复 —— 相对助跑方向
        local DIRS = { "Off", "Forward", "Left", "Right", "Back", "Custom" }
        local DIR_YAW = { Forward = 0, Left = 90, Right = -90, Back = 180 }
        local STRENGTH = { [0] = 1, [1] = 0.5, [2] = 0 } -- 投掷按键（索引）-> 力度
        local NEW_SOURCE, NEW_LINEUP = "+ New source", "+ New lineup"

        local function method(obj, name)
            local ok, f = pcall(function() return obj[name] end)
            return ok and type(f) == "function" and f or nil
        end

        -- 按钮；如果 API 中没有 button —— 用复选框，点击后自动重置
        local function action(group, name, fn, tip)
            local el, is_btn = nil, false
            local f = method(group, "button")
            if f then
                local ok, e = pcall(f, group, name)
                if ok and e ~= nil then el, is_btn = e, true end
            end
            if el == nil then
                el = group:checkbox(name)
                el:set(false)
            end
            if tip then pcall(el.tooltip, el, tip) end
            el:callback(guard(name, function()
                if not is_btn then
                    if not el:get() then return end
                    el:set(false)
                end
                fn()
            end))
            return el
        end

        -- neverwin 中的输入框 —— ui.text(name, [default])；其余名称用于兼容其他构建
        local function text_input(group, name)
            for _, m in ipairs({ "text", "input", "text_input", "textbox" }) do
                local f = method(group, m)
                if f then
                    local ok, el = pcall(f, group, name, "")
                    if ok and el ~= nil then return el end
                end
            end
        end

        local function input_text(el)
            if el == nil then return nil end
            local ok, v = pcall(el.get, el)
            if not ok or type(v) ~= "string" then return nil end
            v = trim(v)
            return v ~= "" and v or nil
        end

        local function set_text(el, v)
            if el ~= nil then pcall(el.set, el, v or "") end
        end

        local function vis(el, on)
            if el ~= nil then pcall(el.visible, el, on and true or false) end
        end

        -- utils.clipboard_get/_set 在 neverwin 中如果 Lua 页面没有开启 "allow insecure" 会抛错
        -- （在 DLL 中验证过：sub_1800624C0）。之前 pcall 吞掉了错误，导致显示 "剪贴板为空"。
        local INSECURE_HINT = "请在 Lua 页面为本脚本开启 \"allow insecure\" 后重新加载"
        local function clip_error(err)
            err = tostring(err)
            if err:find("allow insecure", 1, true) then return "剪贴板被阻止：" .. INSECURE_HINT end
            return err
        end

        -- 剪贴板文本或 nil, 原因
        local function clipboard_text()
            local candidates = {
                { utils, "clipboard_get" }, { clipboard, "get" }, { clipboard, "read" }, { input, "clipboard" },
                { ui, "clipboard" }, { ui, "get_clipboard" },
            }
            local why = "API 中没有剪贴板函数"
            for i = 1, #candidates do
                local ns, name = candidates[i][1], candidates[i][2]
                local f = type(ns) == "table" and ns[name]
                if type(f) == "function" then
                    local ok, s = pcall(f)
                    if ok and type(s) == "string" then
                        if s == "" then return nil, "剪贴板为空（或不含文本）" end
                        return s
                    end
                    why = ok and "剪贴板不含文本" or clip_error(s)
                end
            end
            return nil, why
        end

        local function clipboard_put(s)
            local f = type(utils) == "table" and utils.clipboard_set or nil
            if type(f) ~= "function" then return false, "API 中没有剪贴板函数" end
            local ok, result = pcall(f, s)
            if not ok then return false, clip_error(result) end
            if result == false then return false, "系统剪贴板拒绝接收文本" end
            return true
        end

        -- 从剪贴板读取 JSON：去掉 BOM 和周围的垃圾（例如来自聊天软件的 ```）
        local function clipboard_json()
            local s, why = clipboard_text()
            if s == nil then return nil, why end
            s = s:gsub("^\239\187\191", "")
            local body = s:match("^%s*(.-)%s*$")
            local first = body:find("[%[{]")
            if first ~= nil and first > 1 then body = body:sub(first) end
            local last = body:match("^.*()[%]}]")
            if last ~= nil then body = body:sub(1, last) end
            local ok, t = pcall(json.decode, body)
            if not ok or type(t) ~= "table" then
                return nil, format("剪贴板中的 JSON 无效（%d 字符）：%s", #s, tostring(t))
            end
            return t
        end

        -- 3 秒内再次点击确认危险操作
        local armed = {}
        local function confirm(key, what)
            local now = globals.realtime()
            if armed[key] ~= nil and now - armed[key] < 3 then
                armed[key] = nil
                return true
            end
            armed[key] = now
            log("请在 3 秒内再次点击以", what)
            return false
        end

        local function r2(v) return floor(v * 100 + 0.5) / 100 end

        local function menu_open()
            local ok, v = pcall(input.menu_open)
            return ok and v == true
        end

        -- ── 元素 ──
        G.src = G.locations_tab:group("来源")
        G.list = G.locations_tab:group("投掷点")

        local w, b = {}, {}
        local init_editor, refresh_editor_lineups
        -- 新名称（Helper.cfg 按 "分组/名称" 和元素类型存储值）
        w.sources = G.src:listbox("", { NEW_SOURCE }, 0, 5)
        w.enabled = G.src:checkbox("启用")
        w.src_name = text_input(G.src, "来源名称")

        w.show = G.list:multi_combo("手雷", SHOW, { true, true, true, true, true })
        w.search = text_input(G.list, "搜索")
        w.all_maps = G.list:checkbox("所有地图")
        w.lineups = G.list:listbox("投掷点", { NEW_LINEUP }, 0, 8)

        w.enabled:tooltip("在游戏中显示此来源的投掷点。")
        w.show:tooltip("在列表中显示哪些手雷。")
        w.all_maps:tooltip("显示所有地图的投掷点（地图名在右侧）。\n在其他地图上设置位置后，保存时会将投掷点移到当前地图。")

        -- ── 状态 ──
        -- st.src: 选中来源的索引（0 —— "+ New source"）；rows: 列表行 -> 行内容。
        -- ed: 正在编辑的投掷点 —— map + idx 在 src.locations[map] 中（idx 0 —— 新建），orig ——
        -- 原始记录（不认识的字段），data —— 位置/角度/手雷/下蹲/地图
        local st = { src = #sources > 0 and 1 or 0, src_rows = { 0 }, rows = { { idx = 0 } }, map = false, filter = nil }
        local ed = { map = nil, idx = 0, orig = nil, data = {}, base = "", dirty = false }
        local set_pending, set_key_down, status_at = false, false, 0
        local preview_sig = nil
        local current_raw,current_raw_signature

        local function cur_src()
            return st.src > 0 and sources[st.src] or nil
        end
        -- 供道具寻点模块保存结果时读取当前选中的来源
        HS.selected_source = cur_src

        local function count_src(src)
            local total, here = 0, 0
            for map, list in pairs(src.locations) do
                if type(list) == "table" then
                    total = total + #list
                    if map == cur_map then here = #list end
                end
            end
            return total, here
        end

        local function refresh_sources()
            if st.src > #sources then st.src = #sources end
            local items, rows, pick = {}, {}, 0
            for i = 1, #sources do
                local s = sources[i]
                local total, here = count_src(s)
                items[i] = format("%s%s — %d 个当前地图，共 %d 个", s.name, s.enabled and "" or " (已关闭)", here, total)
                rows[i] = i
                if i == st.src then pick = i - 1 end
            end
            items[#items + 1] = NEW_SOURCE
            rows[#rows + 1] = 0
            if st.src == 0 then pick = #rows - 1 end
            st.src_rows = rows
            w.sources:items(items)
            w.sources:set(pick)
            local src = cur_src()
            if src ~= nil then w.enabled:set(src.enabled) end
        end

        local function filter_sig()
            local show = w.show:get() or {}
            local parts = { input_text(w.search) or "", tostring(w.all_maps:get()) }
            for i = 1, #SHOW do parts[#parts + 1] = show[SHOW[i]] and "1" or "0" end
            return concat(parts, "|")
        end

        -- 来源的投掷点："+ New lineup"，然后是当前地图（勾选所有地图时为全部，当前地图排第一）
        -- 按地图、手雷和名称排列；keep_map/keep_idx —— 要选中的项
        local function refresh_lineups(keep_map, keep_idx)
            local items, rows, pick = { NEW_LINEUP }, { { idx = 0 } }, 0
            local src = cur_src()
            if src ~= nil then
                local q = (input_text(w.search) or ""):lower()
                local show, all = w.show:get() or {}, w.all_maps:get()
                local found = {}
                for map, list in pairs(src.locations) do
                    if (all or map == cur_map) and type(list) == "table" then
                        for i = 1, #list do
                            local l = list[i]
                            local wpn = validate(l) and norm_weapon(l.weapon) or nil
                            local short = wpn and SHORT[wpn]
                            if short ~= nil and (wpn == "weapon_knife" or l.movement ~= nil or show[short]) then
                                local name, desc = make_names(l)
                                local text = desc ~= nil and (name .. " " .. desc) or name
                                if q == "" or text:lower():find(q, 1, true) ~= nil then
                                    found[#found + 1] = {
                                        map = map, i = i, cur = map == cur_map, order = ORDER[wpn] or 9,
                                        key = text:lower(),
                                        text = format("%s  %s%s", short, text, all and ("   \194\183 " .. map) or ""),
                                    }
                                end
                            end
                        end
                    end
                end
                table.sort(found, function(a, c)
                    if a.cur ~= c.cur then return a.cur end
                    if a.map ~= c.map then return a.map < c.map end
                    if a.order ~= c.order then return a.order < c.order end
                    return a.key < c.key
                end)
                for k = 1, #found do
                    local f = found[k]
                    items[k + 1], rows[k + 1] = f.text, { map = f.map, idx = f.i }
                    if f.map == keep_map and f.i == keep_idx then pick = k end
                end
            end
            st.rows, st.filter = rows, filter_sig()
            w.lineups:items(items)
            w.lineups:set(pick)
        end

        -- 编辑器有自己的当前地图列表，独立于位置筛选器。
        refresh_editor_lineups = function()
            if w.map_lineups == nil then return end
            local found = {}
            if cur_map ~= nil then
                for si = 1, #sources do
                    local src = sources[si]
                    local list = src.locations[cur_map]
                    if type(list) == "table" then
                        for idx = 1, #list do
                            local l = list[idx]
                            if validate(l) then
                                local name, desc = make_names(l)
                                local weapon = norm_weapon(l.weapon)
                                found[#found + 1] = {
                                    source = si, idx = idx, map = cur_map,
                                    order = ORDER[weapon] or 9, key = name:lower(),
                                    text = format("%s  %s%s   · %s%s", SHORT[weapon] or "?", name,
                                        desc and (" " .. desc) or "", src.name, src.enabled and "" or " (已关闭)"),
                                }
                            end
                        end
                    end
                end
            end
            table.sort(found, function(a, b)
                if a.order ~= b.order then return a.order < b.order end
                if a.key ~= b.key then return a.key < b.key end
                if a.source ~= b.source then return a.source < b.source end
                return a.idx < b.idx
            end)
            local items, rows, pick = { NEW_LINEUP }, { { idx = 0 } }, 0
            for i = 1, #found do
                local row = found[i]
                items[i + 1], rows[i + 1] = row.text, row
                if row.source == st.src and row.map == ed.map and row.idx == ed.idx then pick = i end
            end
            st.editor_rows = rows
            w.map_lineups:items(items)
            w.map_lineups:set(pick)
        end

        -- ── 单个投掷点的字段 ──
        local function dir_index(y)
            if y == nil then return 0 end
            y = normalize_yaw(y)
            if abs(y) < 0.5 then return 1 end
            if abs(y - 90) < 0.5 then return 2 end
            if abs(y + 90) < 0.5 then return 3 end
            if abs(abs(y) - 180) < 0.5 then return 4 end
            return 5
        end

        -- 从组合框取方向（+ 自定义用滑块）；nil —— 关闭
        local function dir_value(combo, slider)
            local i = combo:get()
            if i == 0 then return nil end
            if i == 5 then return slider:get() end
            return DIR_YAW[DIRS[i + 1]] or 0
        end

        -- 记录 -> 字段（nil —— 新投掷点的空字段）
        local function fill(l)
            local g = (l ~= nil and type(l.grenade) == "table") and l.grenade or {}
            local name, desc = "", ""
            if l ~= nil then
                local n, d = make_names(l)
                name, desc = n or "", d and (d:match("^%((.*)%)$") or d) or ""
            end
            set_text(w.name, name)
            set_text(w.desc, desc)
            w.unsafe_marker:set(l ~= nil and l.unsafe_marker == true)
            local s = tonumber(g.strength) or 1
            w.strength:set(s < 0.25 and 2 or (s > 0.75 and 0 or 1))
            w.jump:set(g.jump == true and 1 or 0)
            w.delay:set(tonumber(g.delay) or 0)
            local run = tonumber(g.run)
            if run ~= nil and run > 0 then
                local ry = tonumber(g.run_yaw) or 0
                w.run:set(dir_index(ry))
                w.run_dir:set(floor(ry + 0.5))
                w.run_ticks:set(run)
            else
                w.run:set(0)
                w.run_dir:set(0)
                w.run_ticks:set(20)
            end
            w.run_walk:set(g.run_speed == true)
            local rec = tonumber(g.recovery_yaw)
            w.rec:set(rec ~= nil and dir_index(rec) or 0)
            w.rec_dir:set(floor((rec or 0) + 0.5))
            w.rec_hop:set(g.recovery_jump == true)
            w.rec_duck:set(g.recovery_duck == true)
            w.boost:set(g.strafe_boost == true and 36 or (tonumber(g.strafe_boost) or 0))
            w.super_toss:set(g.super_toss == true)
        end

        local function data_of(l, map)
            local p, a = l.position, l.viewangles
            local to = l.throw_origin
            return {
                position = { p[1], p[2], p[3] }, viewangles = { a[1], a[2] },
                weapon = norm_weapon(l.weapon), duck = l.duck == true, map = map,
                throw_origin = type(to) == "table" and { to[1] or to.x, to[2] or to.y, to[3] or to.z } or nil,
            }
        end

        -- 单行字段状态：通过它可以看出未保存的更改
        local function snapshot()
            local d = ed.data
            local pos = d.position and format("%.2f %.2f %.2f %.2f %.2f %s %s %s", d.position[1], d.position[2],
                d.position[3], d.viewangles[1], d.viewangles[2], d.weapon, tostring(d.duck), tostring(d.map)) or "-"
            return concat({
                input_text(w.name) or "", input_text(w.desc) or "", tostring(w.unsafe_marker:get()), (w.strength:get()), (w.jump:get()),
                w.delay:get(), (w.run:get()), w.run_dir:get(), w.run_ticks:get(), tostring(w.run_walk:get()),
                (w.rec:get()), w.rec_dir:get(), tostring(w.rec_hop:get()), tostring(w.rec_duck:get()),
                tostring(w.boost:get()), tostring(w.super_toss:get()), tostring(ed.clear_flight == true), pos,
            }, "|")
        end

        local function refresh_status()
            if G.editor_tab == nil then return end
            local d = ed.data
            local src = cur_src()
            w.editor_source:set(src ~= nil and ("来源：" .. src.name) or "请在位置页选择一个来源。")
            w.editor_hint:set(src == nil and "然后选择一个投掷点或 + New lineup。"
                or (ed.idx > 0 and ("投掷点：" .. (input_text(w.name) or "未命名"))
                    or "新投掷点：设置位置后按保存投掷点。"))
            local snap = snapshot()
            ed.dirty = snap ~= ed.base
            local sig = snap .. "|" .. tostring(ed.orig) .. "|" .. tostring(cur_src()) .. "|" .. tostring(ed.dirty)
            if sig ~= preview_sig then preview_sig, HS.preview_pending = sig, true end
            local text
            if d.position == nil then
                text = "新投掷点：持雷站到点位上，瞄准，按设置位置"
            else
                local what = ed.idx > 0 and (input_text(w.name) or "未命名") or "新投掷点"
                text = format("%s \194\183 %s \194\183 %s%s%s", what, SHORT[d.weapon] or "?",
                    d.duck and "下蹲" or "站立", d.map ~= cur_map and (" \194\183 " .. tostring(d.map)) or "",
                    ed.dirty and " *" or "")
            end
            local flight = HS.flight.current
            if flight and flight.raw == ed.orig then
                text = text .. " · " .. HS.flight.status
            elseif not ed.clear_flight then
                local points = HS.flight.points(ed.orig)
                if points then text = text .. format(" · 弹道：%d 个点%s", #points,
                    ed.orig.flight_complete == false and " (不完整)" or "") end
            end
            if d.position and S.show_flight and S.preview_flight and HS.prediction then
                text=text.." · "..HS.prediction.status
            end
            pcall(w.status.set, w.status, text)
        end

        -- 显示什么：没有来源时 —— 只显示 Sources；方向 —— 仅在自定义时显示
        local function relayout()
            local has = cur_src() ~= nil
            vis(w.enabled, has)
            vis(b.create, not has)
            vis(b.rename, has)
            vis(b.delete_src, has)
            vis(b.export_src, has)
            local locations = { w.show, w.search, w.all_maps, w.lineups, b.open_here }
            for i = 1, #locations do vis(locations[i], has) end
            if G.editor_tab == nil then return end
            local list = { w.status, w.name, w.desc, w.unsafe_marker, b.set_pos, w.set_key, w.strength,
                w.jump, w.delay, w.run, w.rec, w.boost, w.super_toss, b.clear_flight, b.save, b.record, b.record_move, b.teleport, b.export_one, b.import_one }
            for i = 1, #list do vis(list[i], has) end
            local route=ed.orig and ed.orig.movement~=nil
            for _,el in ipairs({w.strength,w.jump,w.delay,w.run,w.rec,w.boost,w.super_toss}) do
                vis(el,has and not route)
            end
            local run, rec = route and 0 or (w.run:get()), route and 0 or (w.rec:get())
            vis(w.run_dir, has and run == 5)
            vis(w.run_ticks, has and run > 0)
            vis(w.run_walk, has and run > 0)
            vis(w.rec_dir, has and rec == 5)
            vis(w.rec_hop, has and rec > 0)
            vis(w.rec_duck, has and rec > 0)
            vis(b.delete_one, has and ed.idx > 0)
        end

        -- 来源的投掷点 -> 编辑器（idx = 0 或不存在：新投掷点）
        local function load(map, idx)
            if G.editor_tab == nil then return end
            local src = cur_src()
            local list = (src ~= nil and map ~= nil) and src.locations[map] or nil
            local l = (idx > 0 and type(list) == "table") and list[idx] or nil
            ed.map = l ~= nil and map or nil
            ed.idx = l ~= nil and idx or 0
            ed.orig = l
            ed.clear_flight = false
            fill(l)
            ed.data = l ~= nil and data_of(l, map) or {}
            ed.base = snapshot()
            refresh_status()
            relayout()
            refresh_editor_lineups()
        end

        -- 描述与回放使用的相同指令延迟。
        local function describe(g)
            g=g or {}
            local parts={g.strength==0 and "右键" or (g.strength==.5 and "左右键" or "左键")}
            if g.run then
                parts[#parts+1]=format("%s %d 帧%s",g.run_speed and "走" or "跑",g.run,
                    g.run_yaw and format(" 方向 %+.0f 度",g.run_yaw) or "")
            end
            if g.jump then parts[#parts+1]="跳" end
            local boost=g.strafe_boost==true or (tonumber(g.strafe_boost) or 0)>0
            local delay=tonumber(g.delay) or 0
            if boost then delay=HS.BOOST_RELEASE_BASE+delay*2 end
            parts[#parts+1]=format("投掷开始后 %d 帧松开",delay)
            if g.recovery_yaw then parts[#parts+1]=format("恢复 %+.0f 度",g.recovery_yaw) end
            return concat(parts,", ")
        end

        -- 字段 -> 记录（gamesense/#106 格式，保留原始记录中不认识的键）
        local function build()
            local o, d = ed.orig, ed.data
            local l, g = {}, {}
            if o ~= nil then
                for k, v in pairs(o) do l[k] = v end
                if type(o.grenade) == "table" then
                    for k, v in pairs(o.grenade) do g[k] = v end
                end
            end
            l.name = input_text(w.name) or (o ~= nil and o.name or nil)
            l.description = input_text(w.desc)
            l.unsafe_marker = w.unsafe_marker:get() == true or nil
            l.weapon, l.position, l.viewangles = d.weapon, d.position, d.viewangles
            l.duck = d.duck or nil

            local strength = STRENGTH[(w.strength:get())] or 1
            g.strength = strength ~= 1 and strength or nil
            local jump = (w.jump:get())
            g.jump = jump > 0 or nil
            g.apex = nil -- 旧版跳跃时机已被显式指令延迟取代。
            local delay = w.delay:get()
            g.delay = delay > 0 and delay or nil
            local run = dir_value(w.run, w.run_dir)
            if run ~= nil then
                g.run, g.run_yaw, g.run_speed = w.run_ticks:get(), run ~= 0 and run or nil, w.run_walk:get() or nil
            else
                g.run, g.run_yaw, g.run_speed = nil, nil, nil
            end
            local rec = dir_value(w.rec, w.rec_dir)
            if rec ~= nil then
                g.recovery_yaw, g.recovery_jump, g.recovery_duck = rec, w.rec_hop:get() or nil, w.rec_duck:get() or nil
            else
                g.recovery_yaw, g.recovery_jump, g.recovery_duck = nil, nil, nil
            end
            g.strafe_boost = w.boost:get() > 0 and w.boost:get() or nil
            g.super_toss = w.super_toss:get() or nil
            g.native_special = nil -- 加速时机始终遵循 Fatality 公式。
            l.grenade = l.movement == nil and next(g) ~= nil and g or nil
            if ed.clear_flight or (ed.map ~= nil and d.map ~= ed.map)
                or (o ~= nil and HS.flight.signature(l) ~= HS.flight.signature(o)) then HS.flight.clear(l) end
            return l
        end

        -- 与 beta 一样：未保存的记录在世界中可用于试投，
        -- 即使来源已关闭。原始记录在保存前仍保留在数据库中。
        function editor_preview(spots)
            local src = cur_src()
            if src == nil or not ed.dirty or ed.data.map ~= cur_map or ed.data.position == nil then return end
            local l = build()
            if l.name == nil then l.name = "未命名" end
            if not validate(l) then return end
            if ed.orig ~= nil then
                for _, arr in pairs(spots) do
                    for i = #arr, 1, -1 do
                        if arr[i].src == src and arr[i].raw == ed.orig then table.remove(arr, i) end
                    end
                end
            end
            local spot = make_spot(l)
            spot.src, spot.raw, spot.preview = src, l, true
            local arr = spots[spot.weapon] or {}
            spots[spot.weapon] = arr
            arr[#arr + 1] = spot
        end

        local function new_source(name)
            if #sources >= MAX_SOURCES then
                log("来源数量已达上限 (", MAX_SOURCES, ")")
                return nil
            end
            local taken = {}
            for i = 1, #sources do taken[sources[i].name] = true end
            local base = name or format("来源 %d", #sources + 1)
            local out, n = base, 2
            while taken[out] do
                out = format("%s (%d)", base, n)
                n = n + 1
            end
            local src = { name = out, enabled = true, locations = {}, extra = {} }
            sources[#sources + 1] = src
            st.src = #sources
            db_save()
            return src
        end

        -- ── 保存 / 删除投掷点 ──
        local function save_lineup()
            local src = cur_src()
            if src == nil then return log("编辑器：请先选择一个来源") end
            if ed.data.position == nil then
                return log("编辑器：请先按设置位置（持雷站到点位上，瞄准）")
            end
            local target = ed.data.map or cur_map
            if target == nil then return log("编辑器：请先进入一张地图") end
            local l = build()
            local list = src.locations[target]
            if type(list) ~= "table" then
                list = {}
                src.locations[target] = list
            end
            if l.name == nil or l.name == "" then
                l.name = format("%s %d", ICON_NAME[l.weapon] or "投掷点", #list + 1)
            end
            local ok, err = validate(l)
            if not ok then return log("编辑器：无法保存 —— ", err) end

            local flight = HS.flight.current
            if flight and flight.raw == ed.orig then
                if flight.map == target and HS.flight.signature(l) == flight.signature then
                    flight.raw = l
                else HS.flight.cancel() end
            end
            if HS.flight.last_raw == ed.orig then HS.flight.last_raw = l end
            local old = (ed.idx > 0 and ed.map ~= nil) and src.locations[ed.map] or nil
            if type(old) == "table" and old[ed.idx] ~= nil and ed.map == target then
                old[ed.idx] = l
            else
                if type(old) == "table" and old[ed.idx] ~= nil then
                    -- 在另一张地图上设置了位置（设置位置）：投掷点移到这里
                    table.remove(old, ed.idx)
                    if #old == 0 then src.locations[ed.map] = nil end
                end
                list[#list + 1] = l
                ed.idx = #list
            end
            ed.map = target
            db_save()
            rebuild()
            refresh_lineups(target, ed.idx)
            load(target, ed.idx)
            log(format("已保存 '%s' (%s)：%s", tostring(l.name), ICON_NAME[l.weapon] or "?", describe(l.grenade)))
        end

        local function delete_lineup()
            local src = cur_src()
            local list = (src ~= nil and ed.map ~= nil) and src.locations[ed.map] or nil
            if type(list) ~= "table" or list[ed.idx] == nil then return end
            local name = make_names(list[ed.idx])
            if not confirm("del_lineup", "删除投掷点 '" .. tostring(name) .. "'") then return end
            if HS.flight.current and HS.flight.current.raw == list[ed.idx] then HS.flight.cancel() end
            if HS.flight.last_raw == list[ed.idx] then HS.flight.last_raw = nil end
            table.remove(list, ed.idx)
            if #list == 0 then src.locations[ed.map] = nil end
            db_save()
            rebuild()
            refresh_lineups(nil, 0)
            load(nil, 0)
            log("已删除投掷点 '", tostring(name), "'")
        end

        -- ── 录制投掷：从真实投掷生成投掷点 ──
        -- 持雷站到点位上，按住左键/右键（拉环），瞄准然后自己投出：助跑
        -- W/A/S/D、跳跃、松开。我们记录：持环静止站立的点位；到按下跳跃或
        -- 松开前的助跑帧数；从跳跃指令到松开的帧数；按键方向
        -- 和 Shift；手雷的投掷力度（m_flThrowStrength）；松开瞬间的
        -- 相机角度。事件按帧记录，带事件出现的帧序号：回放
        -- 也是同样的测量方式。录制期间外挂功能关闭，与辅助投掷时一样。
        -- 录制的内容会在编辑器中打开并立即保存 —— 之后可以修改名称等。
        local REC = nil
        local ATTACK = bor(B.attack, B.attack2)

        local function rec_stop(text)
            REC, HS.recording, HS.rec_text = nil, false, nil
            if text then log(text) end
        end

        -- W/A/S/D 相对相机的角度（+ 向左）或 nil
        local function keys_angle(ub)
            local f = (band(ub, B.forward) ~= 0 and 1 or 0) - (band(ub, B.back) ~= 0 and 1 or 0)
            local l = (band(ub, B.left) ~= 0 and 1 or 0) - (band(ub, B.right) ~= 0 and 1 or 0)
            if f == 0 and l == 0 then return nil end
            return deg(atan2(l, f))
        end

        -- 在帧序号 cn 松开：从录制数据组装投掷点
        local function rec_finish(r, cn)
            local cam = engine.view_angles()
            if cam == nil then return rec_stop("录制失败：没有视角角度") end
            local yaw = normalize_yaw(cam.y)
            local g = {}
            local jumped = r.jump_edge ~= nil and r.jump_edge <= cn
            if r.run_start ~= nil then
                local stop = jumped and r.jump_edge or cn
                if stop - r.run_start > 0 then
                    g.run = stop - r.run_start
                    local ry = normalize_yaw(r.run_yaw_abs - yaw)
                    if abs(ry) >= 1 then g.run_yaw = floor(ry + 0.5) end
                    if r.walk then g.run_speed = true end
                end
            end
            if jumped then
                g.jump = true
                if cn-r.jump_edge>0 then g.delay=cn-r.jump_edge end
            end
            local s = r.strength or 1
            local strength = s < 0.25 and 0 or (s > 0.75 and 1 or 0.5)
            if strength ~= 1 then g.strength = strength end

            local l = {
                name = input_text(w.name),
                weapon = r.weapon,
                position = { r2(r.pos[1]), r2(r.pos[2]), r2(r.pos[3]) },
                viewangles = { r2(cam.x), r2(yaw) },
                grenade = next(g) ~= nil and g or nil,
            }
            if r.duck then l.duck = true end
            rec_stop()
            -- 新投掷点进入编辑器并立即入库
            ed.map, ed.idx, ed.orig = nil, 0, l
            ed.clear_flight = false
            fill(l)
            set_text(w.name, l.name or "")
            ed.data = data_of(l, cur_map)
            log("录制：", describe(l.grenade))
            save_lineup()
            if ed.orig ~= nil then HS.flight.arm(ed.orig, entity.local_pawn()) end
        end

        local function rec_tick(me, origin, wname, duck_amount, cn, ub, g)
            local r = REC
            if r.state == "ready" and (g == nil or wname ~= r.weapon) then
                return rec_stop("录制失败：松开前手雷已更换")
            end
            local held = band(ub, ATTACK) ~= 0
            if r.state == "throw" then
                if g == nil or wname ~= r.weapon then
                    return rec_stop("录制失败：松开前手雷已更换")
                end
                if cn - r.t0 > 256 then return rec_stop("录制失败：投掷耗时超过 4 秒") end
                if r.run_start == nil then
                    local a = keys_angle(ub)
                    if a ~= nil then
                        local cam = engine.view_angles()
                        r.run_start, r.run_yaw_abs = cn, (cam and cam.y or 0) + a
                    end
                end
                if r.run_start ~= nil and band(ub, B.speed) ~= 0 then r.walk = true end
                if r.jump_edge == nil and band(ub, B.jump) ~= 0 then r.jump_edge = cn end
                if r.jump_edge ~= nil and r.takeoff == nil and not me:on_ground() then r.takeoff = cn end
                if held then
                    if is_num(g.strength) then r.strength = g.strength end
                    return
                end
                return rec_finish(r, cn)
            end

            -- 等待：手雷在手、拉环已拔出、站立不动 —— 这是起始点位
            if wname == nil or g == nil then
                r.state, HS.rec_text = "wait", "REC：拿起手雷"
                return
            end
            local still = me:on_ground() and me:velocity():length2d() < 2
            local moving = band(ub, bor(PH.wasd, B.jump)) ~= 0
            if r.state == "ready" and held and g.pin and (moving or not still) then
                -- 拉环后开始移动：投掷开始
                r.state, r.t0 = "throw", cn
                HS.rec_text = "REC：正在录制投掷..."
                return rec_tick(me, origin, wname, duck_amount, cn, ub, g)
            end
            if r.state == "ready" and not held then
                return rec_finish(r, cn) -- 原地松开：原地投掷
            end
            if held and g.pin and still and not moving then
                r.state, r.weapon = "ready", wname
                r.pos, r.duck = { origin.x, origin.y, origin.z }, duck_amount > 0.5
                if is_num(g.strength) then r.strength = g.strength end
                HS.rec_text = "REC：就绪 —— 瞄准并投掷（跑 / 跳 / 松开）"
            elseif r.state ~= "ready" then
                r.state = "wait"
                HS.rec_text = g.pin and "REC：在原地停下" or "REC：站在原地并按住鼠标按键"
            end
        end

        -- ── 导入 ──
        -- 来自文件/缓冲区的表：sources.json 格式 —— 每个来源单独，否则放入 src
        local function import_table(t, label, src)
            if type(t) ~= "table" then return log("导入失败：", label, " 为空或不是 JSON") end
            if type(t.sources) == "table" then
                for i = 1, #t.sources do
                    local s = t.sources[i]
                    if type(s) == "table" and type(s.locations) == "table" then
                        local dst = new_source(type(s.name) == "string" and s.name or nil)
                        if dst == nil then break end
                        db_import(s.locations, dst)
                        if type(s.extra) == "table" and next(s.extra) ~= nil then db_import(s.extra, dst) end
                    end
                end
                return
            end
            local created = false
            if src == nil then
                src = new_source(input_text(w.src_name) or "已导入")
                if src == nil then return end
                created = true
            end
            local added = db_import(t, src) or 0
            if created and added == 0 then
                for i = #sources, 1, -1 do
                    if sources[i] == src then table.remove(sources, i) end
                end
                st.src = #sources > 0 and 1 or 0
                db_save()
            end
        end

        -- ── 来源：按钮 ──
        b.create = action(G.src, "创建来源", function()
            local src = new_source(input_text(w.src_name))
            if src == nil then return end
            set_text(w.src_name, "")
            refresh_sources()
            refresh_lineups(nil, 0)
            load(nil, 0)
            log("已创建来源 ", src.name)
        end, "按来源名称创建一个空来源。")

        b.rename = action(G.src, "重命名来源", function()
            local src, name = cur_src(), input_text(w.src_name)
            if src == nil or name == nil then return log("请选择一个来源并在来源名称中输入新名称") end
            log("已重命名 ", src.name, " -> ", name)
            src.name = name
            db_save()
            refresh_sources()
        end)

        b.delete_src = action(G.src, "删除来源", function()
            local src = cur_src()
            if src == nil then return end
            if not confirm("del_src", "删除来源 " .. src.name) then return end
            for _, list in pairs(src.locations) do
                if type(list) == "table" then
                    for _, l in ipairs(list) do
                        if HS.flight.current and HS.flight.current.raw == l then HS.flight.cancel() end
                        if HS.flight.last_raw == l then HS.flight.last_raw = nil end
                    end
                end
            end
            table.remove(sources, st.src)
            st.src = min(st.src, #sources)
            db_save()
            rebuild()
            load(nil, 0)
            log("已删除来源 ", src.name)
        end)

        b.export_src = action(G.src, "导出来源", function()
            local src = cur_src()
            if src == nil then return end
            local ok, text = pcall(json.encode, export_locations(src.locations, src.extra, false))
            if not ok then return log("导出失败：", tostring(text)) end
            local put, why = clipboard_put(text)
            if not put then return log("导出失败：", why) end
            local total = count_src(src)
            log(format("已导出来源 %s（%d 个投掷点，%d 字符）到剪贴板", src.name, total, #text))
        end, "将所选来源（所有地图）复制到剪贴板\n格式与导入文件相同：{ \"de_mirage\": [ ... ] }。")

        b.import_src = action(G.src, "导入剪贴板", function()
            local t, why = clipboard_json()
            if t == nil then return log("导入失败：", why) end
            import_table(t, "clipboard", cur_src())
            refresh_sources()
            refresh_lineups(ed.map, ed.idx)
            relayout()
        end, "将剪贴板中的投掷点粘贴到所选来源\n（\"+ New source\" 会创建一个）。支持 Fatality JSON 和打包的 movement.frames。\n没有地图名的列表会归入当前地图。")

        b.import_file = action(G.src, "导入文件", function()
            local src = cur_src()
            local name = input_text(w.src_name) or (src and src.name) or "import"
            name = name:gsub("%.[Jj][Ss][Oo][Nn]$", "")
            if not name:match("^[A-Za-z0-9_-]+$") then
                return log("导入失败：请在来源名称中输入 JSON 文件名（字母、数字、_ 或 -）")
            end
            local ok, t = pcall(db.load, name, nil)
            if not ok then return log("导入失败，读取 ", name, ".json 时出错：", tostring(t)) end
            if type(t) ~= "table" then
                return log("导入失败：", name, ".json 在此脚本的 data/db 文件夹中缺失或无效")
            end
            import_table(t, name, src)
            refresh_sources()
            refresh_lineups(ed.map, ed.idx)
            relayout()
        end, "导入 <脚本数据文件夹>\\<来源名称>.json。\n来源名称为空时使用所选来源的名称；没有选择时使用 import.json。\n支持 Fatality JSON 和打包的 movement.frames。请使用 ASCII 文件名。")

        -- ── 投掷点 ──
        b.open_here = action(G.list, "在此打开投掷点", function()
            local s = selected
            if s ~= nil and s.preview then return log("此投掷点已在编辑器中打开") end
            if s == nil or s.raw == nil or cur_map == nil then
                return log("拿起该投掷点的手雷，站在附近并看向它的准星点")
            end
            for i = 1, #sources do
                if sources[i] == s.src then st.src = i end
            end
            local list = s.src.locations[cur_map]
            local idx = 0
            for i = 1, type(list) == "table" and #list or 0 do
                if list[i] == s.raw then idx = i end
            end
            refresh_sources()
            refresh_lineups(cur_map, idx)
            init_editor()
            load(cur_map, idx)
        end, "在编辑器中打开你在游戏中选中准星点的那个投掷点。")

        -- ── 回调（仅响应用户操作）──
        w.sources:callback(guard("menu", function()
            local row = (w.sources:get())
            st.src = st.src_rows[row + 1] or 0
            local src = cur_src()
            if src ~= nil then w.enabled:set(src.enabled) end
            refresh_lineups(nil, 0)
            load(nil, 0)
        end))
        w.enabled:callback(guard("menu", function()
            local src = cur_src()
            if src == nil then return end
            src.enabled = w.enabled:get() and true or false
            db_save()
            rebuild()
        end))
        w.lineups:callback(guard("menu", function()
            local r = st.rows[(w.lineups:get()) + 1]
            if r ~= nil then load(r.map, r.idx) end
        end))
        local function refilter() refresh_lineups(ed.map, ed.idx) end
        w.show:callback(guard("menu", refilter))
        w.all_maps:callback(guard("menu", refilter))
        if w.search ~= nil then w.search:callback(guard("menu", refilter)) end
        init_editor = function()
            if G.editor_tab ~= nil then return end
            G.editor_tab = ui.tab("编辑器")
            G.editor_context = G.editor_tab:group("所选位置")
            G.edit = G.editor_tab:group("编辑器")
            -- 空分组名会回退到脚本名。## 保留一个独立的、
            -- 无标题分组；它的第一个按钮将其注册为第三个（左栏）。
            G.editor_actions = G.editor_tab:group("\n")
            w.map_lineups = G.editor_context:listbox("地图位置", { NEW_LINEUP }, 0, 8)
            w.map_lineups:callback(guard("map location", function()
                local row = st.editor_rows and st.editor_rows[(w.map_lineups:get()) + 1]
                if row == nil then return end
                if row.source ~= nil then
                    st.src = row.source
                elseif cur_src() == nil and #sources > 0 then
                    st.src = 1
                end
                refresh_sources()
                refresh_lineups(row.map, row.idx)
                load(row.map, row.idx)
            end))
            w.editor_source = G.editor_context:label("请在位置页选择一个来源。")
            w.editor_hint = G.editor_context:label("然后选择一个投掷点或 + New lineup。")
            w.status = G.edit:label("新投掷点：站到点位上按设置位置")
            w.name = text_input(G.edit, "名称")
            w.desc = text_input(G.edit, "描述")
            w.unsafe_marker = G.edit:checkbox("危险标记")
            w.unsafe_marker:tooltip("仅在该位置的地面标记名称后显示警告图标。")
            w.set_key = G.edit:keybind("设置位置快捷键")
            w.strength = G.edit:combo("投掷按键", { "左键（满力）", "左右键（中力）", "右键（短距）" }, 0)
            w.jump = G.edit:combo("跳跃", { "关闭", "开启" }, 0)
            w.delay = G.edit:slider_int("投掷延迟", 0, 64, 0, "%d")
            w.run = G.edit:combo("助跑", DIRS, 0)
            w.run_dir = G.edit:slider_int("助跑方向", -180, 180, 0, "%d\194\176")
            w.run_ticks = G.edit:slider_int("助跑帧数", 1, 256, 20, "%d")
            w.run_walk = G.edit:checkbox("助跑步行（Shift）")
            w.rec = G.edit:combo("恢复", DIRS, 0)
            w.rec_dir = G.edit:slider_int("恢复方向", -180, 180, 0, "%d\194\176")
            w.rec_hop = G.edit:checkbox("恢复连跳")
            w.rec_duck = G.edit:checkbox("恢复下蹲")
            w.boost = G.edit:slider_int("急停加速", 0, 100, 0, "%d%%")
            w.super_toss = G.edit:checkbox("超级投掷")
            w.boost:tooltip("0 禁用加速。其他值会临时设置原生空中急停加速。")

            w.set_key:tooltip("通过按键设置位置，无需打开菜单。")
            w.strength:tooltip("用哪个鼠标键投掷：左 —— 满力，左右 —— 中力，右 —— 短距。")
            w.jump:tooltip("助跑帧数结束时请求跳跃。投掷延迟从同一指令开始计时。")
            w.delay:tooltip("松开攻击前的指令数，在助跑帧数之后计算。\n"
                .. "开启急停加速时：实际延迟 = 14 + 投掷延迟 × 2（越过 CS2 跳跃快照窗口）。")
            w.run:tooltip("投掷前的助跑，相对投掷点朝向。\n以帧为单位（64 tick 录制）。")
            w.rec:tooltip("投掷后的移动方向，相对助跑方向。\n"
                .. "跳投在未指定方向时自动使用向后。")
            if w.name == nil then log("菜单 API 中没有文本输入 —— 名称将自动生成") end

            -- ── 编辑器：按钮 ──
            b.set_pos = action(G.editor_actions, "设置位置", function() set_pending = true end,
                "从自身获取位置、视角角度、手雷和下蹲状态：\n持雷站到点位上，瞄准，按下。")
            b.teleport = action(G.editor_actions, "传送到投掷点", function()
                if ed.data.position == nil or ed.data.map ~= cur_map then
                    return log("传送：请在当前地图上选择一个投掷点")
                end
                if pb ~= nil or HS.auto ~= nil or HS.recording then
                    return log("传送：请先完成当前投掷或录制")
                end
                local l = build()
                if l.name == nil then l.name = "未命名" end
                local valid, reason = validate(l)
                if not valid then return log("传送：", reason) end
                local ok, cv = pcall(cvar.find, "sv_cheats")
                local enabled, value = false, false
                if ok and cv ~= nil then enabled, value = pcall(cv.get_bool, cv) end
                if not enabled or value ~= true then return log("传送：请先在练习服务器上开启 sv_cheats") end
                local p, a = l.position, l.viewangles
                local weapon = norm_weapon(l.weapon)
                if weapon == "weapon_molotov" then weapon = "weapon_molotov; use weapon_incgrenade" end
                engine.exec(format("noclip off; setpos_exact %.6f %.6f %.6f; setang %.6f %.6f; use %s",
                    p[1], p[2], p[3], a[1], a[2], weapon))
            end, "在开启了 sv_cheats 的练习服务器上移动到此投掷点。")
            b.save = action(G.editor_actions, "保存投掷点", save_lineup)
            b.record = action(G.editor_actions, "录制投掷", function()
                if HS.core.recording ~= nil then return HS.core.record_finish() end
                if REC ~= nil then return rec_stop("录制：已取消") end
                if cur_src() == nil then return log("录制：请先选择一个来源") end
                if pb ~= nil or HS.auto ~= nil then
                    return log("录制：请先完成辅助投掷或先用鼠标接管手雷")
                end
                local pawn = entity.local_pawn()
                if pawn and grenade_of(pawn:weapon()) == "weapon_knife" then
                    local ok, reason = HS.core.record_begin(input_text(w.name) or "Movement", function(l)
                        ed.map, ed.idx, ed.orig, ed.clear_flight = nil, 0, l, false
                        ed.data = data_of(l, cur_map)
                        fill(l)
                        save_lineup()
                    end)
                    if not ok then log(reason) end
                    return
                end
                REC, HS.recording = { state = "wait" }, true
                HS.rec_text = "REC：拿起手雷并站在点位上"
                log("录制：持雷站在点位上，按住鼠标按键拉环，瞄准，")
                log("录制：然后自己投出（跑 / 跳 / 松开）。再次按录制投掷可取消。")
            end, "从你自己的投掷录制一个投掷点：站在点位上，拉环，瞄准并投出\n"
                .. "（跑、跳、松开）—— 辅助会把你做的一切保存为新投掷点。")
            b.record_move = action(G.editor_actions, "录制移动", function()
                if HS.core.recording then return HS.core.record_finish() end
                if cur_src()==nil then return log("录制：请先选择一个来源") end
                local ok,reason=HS.core.record_begin(input_text(w.name) or "Movement",function(l)
                    ed.map,ed.idx,ed.orig,ed.clear_flight=nil,0,l,false
                    ed.data=data_of(l,cur_map)
                    fill(l)
                    save_lineup()
                end)
                if not ok then log(reason) end
            end,"录制刀或手雷移动。站立不动，移动，然后再次按下以保存。")
            b.export_one = action(G.editor_actions, "导出投掷点", function()
                if ed.data.position == nil then return log("导出：请先设置位置") end
                local l = build()
                local map = ed.data.map or cur_map or "unknown"
                local ok, text = pcall(json.encode, { [map] = { export_row(l, false) } })
                if not ok then return log("导出失败：", tostring(text)) end
                local put, why = clipboard_put(text)
                if not put then return log("导出失败：", why) end
                log("已将投掷点 '", tostring(l.name), "' 导出到剪贴板")
            end, "将此投掷点（编辑器中的当前状态）复制到剪贴板\n文件格式为：{ \"<地图>\": [ 投掷点 ] }。")
            b.import_one = action(G.editor_actions, "导入投掷点", function()
                local t, why = clipboard_json()
                if t == nil then return log("导入失败：", why) end
                if type(t.locations) == "table" then t = t.locations end
                -- 单个位置 / 数组（取第一个）/ { map: [...] }（取第一张地图的第一个）
                local l, map = nil, nil
                if t.position ~= nil or t.weapon ~= nil then
                    l = t
                elseif t[1] ~= nil then
                    l = t[1]
                else
                    for m, list in pairs(t) do
                        if l == nil and type(m) == "string" and type(list) == "table" and type(list[1]) == "table" then
                            l, map = list[1], m:lower()
                        end
                    end
                end
                if l == nil then return log("导入失败：剪贴板中没有投掷点") end
                local normalized, import_err = normalize_import(l)
                if normalized == nil then return log("导入失败：", import_err) end
                l = normalized
                local valid, err = validate(l)
                if not valid then return log("导入失败：", err) end
                ed.map, ed.idx, ed.orig = nil, 0, l -- 新投掷点：仅在按保存投掷点后入库
                ed.clear_flight = false
                fill(l)
                ed.data = data_of(l, map or cur_map)
                ed.base = ""
                refresh_lineups(nil, 0)
                refresh_status()
                relayout()
                log("导入：'", tostring((make_names(l))), "' 已在编辑器中，按保存投掷点以保留")
            end, "将剪贴板中的一个投掷点作为新投掷点粘贴到编辑器中。\n按保存投掷点前不会保存任何内容。")
            b.clear_flight = action(G.editor_actions, "清除弹道", function()
                ed.clear_flight = true
                HS.preview_pending = true
                refresh_status()
                log("编辑器中弹道已清除；按保存投掷点以保留更改")
            end)
            b.delete_one = action(G.editor_actions, "删除投掷点", delete_lineup, "删除此投掷点（按两次）。")

            local function changed()
                relayout()
                refresh_status()
            end
            local fields = { w.unsafe_marker, w.strength, w.jump, w.delay, w.run, w.run_dir, w.run_ticks, w.run_walk,
                w.rec, w.rec_dir, w.rec_hop, w.rec_duck, w.boost, w.super_toss }
            for i = 1, #fields do fields[i]:callback(guard("menu", changed)) end
        end

        -- 数据库/地图已更改（rebuild 会调用 update_info）：更新列表。地图切换 ——
        -- 编辑器回到 "+ New lineup"，如果其中没有未保存的更改
        function update_info()
            local count = 0
            for i = 1, #sources do
                local src = sources[i]
                local list = src.enabled and cur_map ~= nil and src.locations[cur_map] or nil
                if type(list) == "table" then
                    for j = 1, #list do if validate(list[j]) then count = count + 1 end end
                end
            end
            if st.src > #sources then st.src = #sources end
            if cur_map ~= st.map then
                st.map = cur_map
                if not ed.dirty then
                    ed.map, ed.idx, ed.orig, ed.data = nil, 0, nil, {}
                end
            end
            refresh_sources()
            refresh_lineups(ed.map, ed.idx)
            refresh_status()
            relayout()
            refresh_editor_lineups()
        end

        function HS.ed_is_active()
            return ed.data.position~=nil and ed.data.map==cur_map and cur_src()~=nil and (menu_open() or ed.dirty)
        end
        function HS.ed_matches(s)
            return HS.ed_is_active() and s.src==cur_src() and (s.raw==ed.orig or s.preview==true)
        end
        function HS.ed_current()
            if not HS.ed_is_active() then return nil end
            if not ed.dirty and ed.orig then return ed.orig end
            if current_raw_signature~=preview_sig then
                current_raw_signature=preview_sig;current_raw=build()
                if current_raw.name==nil then current_raw.name="未命名" end
            end
            if current_raw and validate(current_raw) then return current_raw end
        end
        -- 亮红色标记/光晕取代浮动的编辑文本。
        local COL = HS.editor_color
        function HS.ed_draw(font)
            local d = ed.data
            if not HS.ed_is_active() then return end
            local p, a = d.position, d.viewangles
            local x, y = render.world_to_screen(vector(p[1], p[2], p[3]))
            if x ~= nil then
                render.circle_gradient(x,y,13,{r=COL.r,g=COL.g,b=COL.b,a=110},{r=COL.r,g=COL.g,b=COL.b,a=0},32)
                render.circle(x,y,6,COL,24,1.5)
                render.circle_filled(x, y, 3, COL)
            end
            local fx, fy, fz = forward(a[1], a[2])
            local eye = d.duck and DUCK_EYE or STAND_EYE
            -- 有出手点就以此为基准，避免助跑横移让描点与弹道横向错开
            local base = d.throw_origin
            local ax, ay
            if type(base) == "table" and type(base[1]) == "number" then
                ax, ay = render.world_to_screen(vector(base[1] + fx * AIM_DIST, base[2] + fy * AIM_DIST,
                    base[3] + fz * AIM_DIST))
            else
                ax, ay = render.world_to_screen(vector(p[1] + fx * AIM_DIST, p[2] + fy * AIM_DIST,
                    p[3] + eye + fz * AIM_DIST))
            end
            if ax ~= nil then render.circle_filled(ax, ay, 4, COL) end
        end

        function HS.ed_reset()
            HS.core.record_cancel()
            rec_stop()
            set_pending, set_key_down = false, false
        end

        -- 来自 createmove（其中实体有效）：设置位置、其快捷键、录制投掷、筛选
        function editor_tick(me, origin, wname, duck_amount, cn, ub, g)
            if REC ~= nil and cn ~= nil then rec_tick(me, origin, wname, duck_amount, cn, ub, g) end

            local key = false
            if w.set_key ~= nil then
                local ok, v = pcall(w.set_key.active, w.set_key)
                if ok and v == true and cur_src() ~= nil then key = true end
            end
            if key and not set_key_down then set_pending = true end
            set_key_down = key

            if set_pending then
                set_pending = false
                if cur_src() == nil then return log("编辑器：请先选择一个来源") end
                if cur_map == nil then return log("编辑器：请先进入一张地图") end
                if wname == nil then return log("编辑器：请拿起此投掷点的手雷") end
                if me:velocity():length() > 1 then return log("编辑器：请站立不动") end
                local cam = engine.view_angles()
                if cam == nil then return log("编辑器：没有视角角度") end
                ed.data = {
                    position = { r2(origin.x), r2(origin.y), r2(origin.z) },
                    viewangles = { r2(cam.x), r2(normalize_yaw(cam.y)) },
                    weapon = wname, duck = duck_amount > 0.5, map = cur_map,
                }
                refresh_status()
                relayout()
                log(format("编辑器：位置已设置（%s, %s）—— 按保存投掷点", SHORT[wname] or "?",
                    duck_amount > 0.5 and "下蹲" or "站立"))
            end

            -- 菜单打开时每 8 帧：搜索（文本框可能不触发回调）和 "*" 标记
            if cn ~= nil and cn - status_at >= 8 or (cn ~= nil and cn < status_at) then
                status_at = cn
                if menu_open() then
                    if filter_sig() ~= st.filter then refresh_lineups(ed.map, ed.idx) end
                    refresh_status()
                end
            end
        end

        init_editor()
        refresh_sources()
        refresh_lineups(nil, 0)
        load(nil, 0)
    end
    editor()
end

-- ── 启动 ───────────────────────────────────────────────────────────────────

HS.aa.recover()
function HS.release_features()
    if not HS.special.restore() then return false end
    fx_set(false,nil,true)
    return true
end
HS.special.recover()
fx_set(nil) -- 上一次会话在操作中途被卸载：恢复外挂功能
db_load()
cur_map = detect_map()
rebuild()

menu.hide_dups:callback(guard("menu", function()
    local v = menu.hide_dups:get()
    if v == S.hide_dups then return end
    S.hide_dups = v
    rebuild()
end))

-- 上一版脚本可能在按住 +jump 时被卸载（或热重载）—— 松开它
pcall(engine.exec, "-jump")

events.on("createmove", guard("createmove", on_createmove))
events.on("paint", guard("paint", function() HS.perf_paint(on_render) end))
-- 在操作/投掷中途被卸载 —— 立即恢复已关闭的外挂功能（类似 CS:GO 中的 shutdown）
events.on("unload", guard("unload", function()
    HS.tr_flush()
    reset_session(nil, "unload")
end))
events.on("level_init", guard("level_init", function(map)
    reset_session(nil, "level init")
    cur_map = norm_map(map) or detect_map()
    rebuild()
end))

events.on("level_shutdown", guard("level_shutdown", function()
    HS.tr_flush()
    reset_session(nil, "level shutdown")
    cur_map, cur_weapon, hotkey_down, eye_pos, dbg = nil, nil, false, nil, nil
    rebuild()
end))

do
    local total = 0
    for i = 1, #sources do
        for _, list in pairs(sources[i].locations) do
            if type(list) == "table" then total = total + #list end
        end
    end

end



---------------------------------------------------------------- 道具寻点（自动点位创建）
-- 从 AstralMisc 移植：A/B 锁定 + 分层预测搜索 + 实投验收，结果保存到“位置-来源”。
do
    local AUTO_TAB = ui.tab("道具寻点")
    local AUTO_GROUP = AUTO_TAB:group("自动点位创建")
    local HelperAuto = {}

    function HelperAuto.map()
        return cur_map
    end

    function HelperAuto.holding()
        local me = entity.local_pawn()
        return me ~= nil and grenade_of(me:weapon()) or nil
    end

    function HelperAuto.predict(raw, cmd)
        local valid, why = validate(raw)
        if not valid then return nil, why end
        local me = entity.local_pawn()
        if me == nil or not me:alive() or cmd == nil then return nil, "本地玩家或命令不可用" end
        local job, reason = HS.prediction.start(raw, me, cmd)
        if job == nil then return nil, reason end
        local options = raw.grenade or {}
        -- 寻点的平地短助跑以锁定 B 点为地面基准；跳跃/空中加速/录制移动仍用完整物理
        job.flat_ground = (tonumber(options.run) or 0) > 0 and raw.movement == nil
            and not options.jump and not options.strafe_boost and not options.super_toss
        job.ground_z = job.player.z
        -- flat_ground：玩家 hull 底面（mins.z=0）若刚好贴 B 点表面会 start_solid。
        -- 把起点整体抬高 2u，从源头消除贴地数值误判；per-frame sweep 里若仍碰撞
        -- 会靠向下探地重新落回真实地面。
        if job.flat_ground then
            job.player = vector(job.player.x, job.player.y, job.player.z + 2)
            job.ground_z = job.player.z
            -- engine_sim 的起点也要同步抬升，否则引擎模型比估算模型低 2u
            if job.engine_sim then
                pcall(function() job.engine_sim:set_abs_origin(job.player) end)
            end
        end
        HS.prediction.command = cmd
        -- 预算以实际 player_ticks 为准，避免冗余循环在密集候选搜索时触发原生 prediction 命令限制。
        local budget = max(24, job.player_ticks + 4)
        local ok, err = pcall(HS.prediction.advance, job, budget)
        if not ok then
            if tostring(err):find("AUTO_CANDIDATE_BLOCKED", 1, true) then
                HelperAuto.last_block = HS.block_diag
                return nil, "blocked"
            end
            local g = raw.grenade or {}
            local a = raw.viewangles or {}
            return nil, format("%s｜候选 run=%s jump=%s duck=%s delay=%s strength=%s pitch=%s yaw=%s",
                tostring(err), tostring(g.run or 0), tostring(g.jump == true), tostring(raw.duck == true),
                tostring(g.delay or 0), tostring(g.strength), tostring(a[1]), tostring(a[2]))
        end
        if not job.done or type(job.points) ~= "table" or #job.points < 2 then
            return nil, "原生弹道没有返回完整点列"
        end
        return job
    end

    function HelperAuto.draw_trajectory(job, alpha)
        if type(job) ~= "table" or type(job.points) ~= "table" or #job.points < 2 then return false end
        local ok, err = pcall(HS.draw_trajectory, job.points, nil, alpha or 1, job.complete, job.bounce_indices)
        if not ok then return nil, tostring(err) end
        return true
    end

    function HelperAuto.request(raw)
        if AUTO.pending ~= nil or AUTO.active ~= nil or pb ~= nil or HS.auto ~= nil or HS.recording then
            return nil, "已有投掷或录制正在进行"
        end
        local valid, why = validate(raw)
        if not valid then return nil, why end
        if cur_map == nil then return nil, "请先进入地图" end
        AUTO.serial = AUTO.serial + 1
        AUTO.pending = { id = AUTO.serial, raw = raw, map = cur_map }
        AUTO.last = nil
        HS.auto_busy = true
        return AUTO.serial
    end

    function HelperAuto.status(id)
        if AUTO.pending ~= nil and AUTO.pending.id == id then
            return { id = id, state = "pending" }
        end
        if AUTO.active ~= nil and AUTO.active.id == id then
            return { id = id, state = "active", released = pb ~= nil and pb.auto_id == id and pb.released_at ~= nil or nil }
        end
        if AUTO.last ~= nil and AUTO.last.id == id then return AUTO.last end
        return { id = id, state = "idle" }
    end

    function HelperAuto.cancel(id)
        local matched = false
        if AUTO.pending ~= nil and (id == nil or AUTO.pending.id == id) then
            AUTO.pending, matched = nil, true
        end
        if AUTO.active ~= nil and (id == nil or AUTO.active.id == id) then
            local active_id = AUTO.active.id
            matched = true
            if pb ~= nil and pb.auto_id == active_id then reset_all() else AUTO.active = nil end
            AUTO.last = { id = active_id, state = "cancelled" }
        end
        HS.special.restore()
        HS.auto_busy = AUTO.pending ~= nil or AUTO.active ~= nil
        return matched
    end

    function HelperAuto.selected_source()
        local get = HS.selected_source
        if type(get) ~= "function" then return nil, "来源编辑器尚未加载" end
        local src = get()
        if src == nil then return nil, "请先在“位置-来源”中选中已有来源，不要选“+ 新建来源”" end
        return src
    end

    function HelperAuto.save(l, destination)
        local valid, why = validate(l)
        if not valid then return nil, why end
        local map = cur_map
        if map == nil then return nil, "当前地图不可用" end
        local key = throw_key(l)
        for _, src in ipairs(sources) do
            local list = src.locations[map]
            if type(list) == "table" then
                for _, old in ipairs(list) do
                    if norm_weapon(old.weapon) == norm_weapon(l.weapon) and throw_key(old) == key
                        and type(old.position) == "table" and type(old.viewangles) == "table" then
                        local p, a = old.position, old.viewangles
                        local dp = (p[1]-l.position[1])^2 + (p[2]-l.position[2])^2 + (p[3]-l.position[3])^2
                        if dp < 4 and abs(a[1]-l.viewangles[1]) < .75
                            and abs(normalize_yaw(a[2]-l.viewangles[2])) < .75 then
                            return nil, "duplicate"
                        end
                    end
                end
            end
        end
        local dst = destination
        if dst == nil then
            local selected, select_error = HelperAuto.selected_source()
            if selected == nil then return nil, select_error end
            dst = selected
        end
        local exists = false
        for _, src in ipairs(sources) do if src == dst then exists = true break end end
        if not exists then return nil, "选中的来源已被删除，请重新选择" end
        local list = dst.locations[map]
        if type(list) ~= "table" then list = {}; dst.locations[map] = list end
        if l.name == nil or l.name == "" then l.name = format("自动创建 %d", #list+1) end
        list[#list+1] = l
        local ok, err = pcall(db_save)
        if not ok then
            table.remove(list, #list)
            return nil, tostring(err)
        end
        rebuild()
        return true, #list
    end

    -- 寻点界面单独成块加载，避免主脚本超过 Lua 5.1 的 200 个局部变量上限。
    local auto_src = [====[
G:label("流程：A 点下拉选择目标 → 到 B 持雷锁定 → 选择动作池 → 开始纯预测寻点")
G:label("开始前在“来源”中选中已有来源；完成后自动保存最佳预测到该来源")
if type(API) ~= "table" or type(API.predict) ~= "function" then
    G:label("// 需要道具助手与 Lineup API 1.0.7；自动创建未加载")
    return
end

local abs, min, max = math.abs, math.min, math.max
local sqrt, deg, atan2 = math.sqrt, math.deg, math.atan2
local band = bit.band
local format = string.format
local lock_b, start_run, stop_run, save_best
local ui
local status_label, target_label, b_label
local state = "idle"
local running = false
local run_weapon = nil
local target_lock, b_lock = nil, nil
local search_center = nil
local target_rows = {}
local last_target_refresh = 0
local target_refreshing = false
local selected_source = nil
local current, search_worker = nil, nil
local search_finished = false
local prediction_failures = 0
local current_cmd = nil
local queue = {}
local queue_selected_idx = 0  -- 候选列表当前选中索引
local plans = {}
local plan_index = 0
local predictions, trials, saved = 0, 0, 0
local search_progress, search_step = 0, 0
local display_job, best_job, best_result = nil, nil, nil
local best_distance = math.huge
-- 诊断：分别统计 run=0 与 run>0 方案的尝试/成功/最佳距离，判断助跑预测是否生效
local dbg_run = { attempted = 0, succeeded = 0, best_dist = math.huge, best = nil }
local dbg_run0 = { attempted = 0, succeeded = 0, best_dist = math.huge }
-- blocked 诊断：统计各阶段次数 + 记录首次 blocked 的 tick/位置，定位助跑预测为何全失败
local block_stage = {}
local first_block = nil
local block_tick_min, block_tick_max = -1, -1
-- 候选浏览 scrub：菜单内二维控件驱动（横=候选 0=最佳，纵=俯仰微调 ±15°）
local scrub_idx = 0          -- 0=跟随最佳；>0=queue[scrub_idx]
local scrub_pitch = 0        -- 选中候选的俯仰偏移（度），由二维控件纵轴控制
local scrub_dragging = false
local scrub_cache = nil      -- { idx=, pp=, job=, result=, raw= }
-- 可拖动浮动面板位置（nil=未初始化，首次绘制时居中到屏幕顶部）
local panel_x, panel_y = nil, nil
local panel_drag = { active = false, dx = 0, dy = 0 }
local paint_error_reported = false
local seen = {}
local cvar_saved = nil
local practice_active = false
local cleanup_until = 0
local stop_after_cleanup = nil
local status_text = "等待锁定目标"

local function now()
    local ok, value = pcall(globals.realtime)
    return ok and value or os.clock()
end

local function say(text)
    status_text = tostring(text)
    if status_label ~= nil then pcall(function() status_label:set(status_text) end) end
end

local function log(text)
    print("[自动创建] " .. tostring(text))
end

local function addr(e)
    if e == nil then return nil end
    local ok, value = pcall(e.address, e)
    return ok and value or nil
end

local function norm_yaw(a)
    a = a % 360
    if a > 180 then a = a - 360 end
    return a
end

local function dist3(a, b)
    local dx, dy, dz = a.x-b.x, a.y-b.y, a.z-b.z
    return sqrt(dx*dx + dy*dy + dz*dz)
end

local function copy_pos(p)
    return { p.x, p.y, p.z }
end

local function weapon_name()
    if running and run_weapon ~= nil then return run_weapon end
    return ui.weapon:get() == 0 and "weapon_hegrenade" or "weapon_molotov"
end

local function weapon_short()
    return weapon_name() == "weapon_hegrenade" and "HE" or "燃烧"
end

-- 当前搜索方案的中文动作描述，用于进度面板显示
local function plan_text(plan)
    if plan == nil then return "—" end
    local parts = {}
    if plan.duck then parts[#parts+1] = "下蹲" end
    if (tonumber(plan.run) or 0) > 0 then parts[#parts+1] = format("助跑%d帧", plan.run) end
    if plan.jump then parts[#parts+1] = "跳投" end
    if plan.delay then parts[#parts+1] = "延迟投掷" end
    if plan.super then parts[#parts+1] = "SuperToss" end
    if plan.air then parts[#parts+1] = "AirStrafe" end
    local strength = tonumber(plan.strength) or 1
    if strength ~= 1 then parts[#parts+1] = strength == .5 and "中力度" or "弱力度" end
    if #parts == 0 then return "站投" end
    return table.concat(parts, "+")
end

local function give_name()
    if weapon_name() == "weapon_hegrenade" then return "weapon_hegrenade" end
    local me = entity.local_pawn()
    local ok, team = pcall(me.team, me)
    return ok and team == 3 and "weapon_incgrenade" or "weapon_molotov"
end

local function pawns()
    local ok, list = pcall(entity.all, "C_CSPlayerPawn")
    return ok and type(list) == "table" and list or {}
end

local function pawn_controller(pawn)
    local ok, controller = pcall(pawn.controller, pawn)
    return ok and controller or nil
end

local function pawn_name(pawn)
    local controller = pawn_controller(pawn)
    if controller ~= nil then
        local ok, name = pcall(controller.name, controller)
        if ok and name ~= nil and name ~= "" then return tostring(name) end
    end
    return "玩家"
end

local function find_target()
    if target_lock == nil then return nil end
    for _, pawn in ipairs(pawns()) do
        if addr(pawn) == target_lock.address then return pawn end
    end
    return nil
end

local function event_pawn(ev, key)
    local ok, pawn = pcall(ev.get_pawn, ev, key)
    if ok and pawn ~= nil then return pawn end
    return type(ev) == "table" and ev[key .. "_pawn"] or nil
end

local function event_value(ev, method, key)
    local ok, value = pcall(ev[method], ev, key)
    if ok then return value end
    return type(ev) == "table" and ev[key] or nil
end

local function update_lock_labels()
    if target_label ~= nil then
        local text = target_lock == nil and "A：未锁定目标" or format("A：%s｜%.1f, %.1f, %.1f", target_lock.name,
            target_lock.position.x, target_lock.position.y, target_lock.position.z)
        pcall(function() target_label:set(text) end)
    end
    if b_label ~= nil then
        local text = b_lock == nil and "B：未锁定" or format("B：%.1f, %.1f, %.1f", b_lock.position.x, b_lock.position.y, b_lock.position.z)
        pcall(function() b_label:set(text) end)
    end
end

lock_b = function()
    if running then return say("请先停止自动创建再修改 B") end
    if target_lock == nil or find_target() == nil then return say("请先选择仍存在的 A 点目标") end
    local me = entity.local_pawn()
    if me == nil or not me:alive() then return say("锁定失败：本地玩家不在游戏中") end
    if API.holding() ~= weapon_name() then
        return say("请在 B 点手持" .. (weapon_name() == "weapon_hegrenade" and "高爆手雷" or "燃烧弹") .. "再锁定")
    end
    local p = me:origin()
    b_lock = { position = p:clone(), map = API.map() }
    if b_lock.map == nil then b_lock = nil return say("锁定失败：当前地图不可用") end
    update_lock_labels()
    say("B 点已锁定，可以开始自动创建")
end

ui = {
    a_target = G:combo("A 点目标实体", { "未选择" }, 0),
    weapon = G:combo("道具类型", { "高爆手雷", "燃烧弹" }, 0),
    actions = G:multi_combo("允许动作（自动枚举子集）", { "下蹲", "助跑", "跳投", "延迟投掷", "Super Toss", "AirStrafe", "多档力度" },
        { false, false, true, false, false, false, false }),
    max_predictions = G:slider_int("预测次数预算", 100, 600000, 50000, "%d"),
    per_tick = G:slider_int("每 Tick 预测上限", 1, 24, 6, "%d"),
    fov_only = G:checkbox("只搜初始视角 FOV30", false),
}
ui.fov_only:tooltip("开启后只在开始寻点时的实际视角 ±30° 内搜索，水平/垂直按 0.5° 精度采样，跳过全向粗搜索。\n精度很高但预测数极大（每个动作变体 121×121 个角度），请把预测预算调高到数十万。")
ui.actions:tooltip("选中表示允许参与子集组合，不会强制全部叠加；未选动作不会出现。普通满力站投始终作为基线。\nAirStrafe 只有同时选中跳投才参与；延迟投掷的 0 档始终保留。")
G:label("Super Toss：预测近似，最终由实投验收｜AirStrafe：现有校准近似")
target_label = G:label("A：未锁定目标")
b_label = G:label("B：未锁定")
G:button("锁定当前 B 点", function() lock_b() end)
G:button("开始纯预测寻点", function() start_run() end)
G:button("停止寻点（保留候选）", function() if running then stop_run("已手动停止｜候选已保留") end end)

-- 候选点位组：在搜索进行中/结束后显示所有合格候选，可选择保存哪个
local CAND = AUTO_TAB:group("候选点位")
ui.cand_list = CAND:listbox("合格候选（按误差排序）", { "暂无候选" }, 0, 32)
ui.cand_list:tooltip("搜索进行中实时更新，搜索完毕后可在列表中选择一个候选保存，或直接保存最佳。\n列表内容按 score 升序排列，score=误差 + 复杂度加权。")
ui.cand_info = CAND:label("候选：0 个")
ui.cand_save = CAND:button("保存选中候选")
ui.cand_save:tooltip("保存列表当前选中行；若列表为空或选中为“最佳”，将保存全局最佳候选。")

G:button("清空候选与轨迹", function()
    running, state = false, "idle"
    search_worker = nil
    current = nil
    display_job, best_job, best_result = nil, nil, nil
    best_distance = math.huge
    search_finished, search_progress = false, 0
    queue, seen = {}, {}
    scrub_idx, scrub_cache = 0, nil
    queue_selected_idx = 0
    refresh_candidate_list()
    say("已清空候选列表与轨迹")
end)
status_label = G:label("状态：等待锁定目标")
local old_say = say
say = function(text)
    old_say("状态：" .. tostring(text))
end

local function refresh_a_target_list()
    if ui == nil or ui.a_target == nil then return end
    local me = entity.local_pawn()
    local me_addr = me ~= nil and addr(me) or nil
    local items = { "未选择" }
    local rows = {}
    local pick = 0
    for _, pawn in ipairs(pawns()) do
        if addr(pawn) ~= me_addr then
            local oka, alive = pcall(pawn.alive, pawn)
            if oka and alive == true then
                local okp, p = pcall(pawn.origin, pawn)
                if okp and p ~= nil then
                    local a = addr(pawn)
                    local name = pawn_name(pawn)
                    items[#items + 1] = format("%s  %.0f,%.0f,%.0f", name, p.x, p.y, p.z)
                    rows[#items] = { address = a, name = name }
                    if target_lock ~= nil and target_lock.address == a then pick = #items - 1 end
                end
            end
        end
    end
    if target_lock ~= nil and pick == 0 then
        target_lock = nil
        update_lock_labels()
    end
    target_rows = rows
    target_refreshing = true
    pcall(function() ui.a_target:items(items) end)
    pcall(function() ui.a_target:set(pick) end)
    target_refreshing = false
end

local function on_a_target_changed()
    if target_refreshing or running then return end
    local i = ui.a_target:get()
    if type(i) ~= "number" then i = 0 end
    local row = target_rows[i + 1]
    if row == nil or row.address == nil then
        target_lock = nil
        update_lock_labels()
        say("已取消 A 点目标选择")
        return
    end
    local pawn = nil
    for _, p in ipairs(pawns()) do
        if addr(p) == row.address then pawn = p break end
    end
    if pawn == nil then
        target_lock = nil
        update_lock_labels()
        return say("选择的目标已不存在，请重新选择")
    end
    local okp, p = pcall(pawn.origin, pawn)
    if not okp or p == nil then
        target_lock = nil
        update_lock_labels()
        return say("无法读取目标位置")
    end
    target_lock = { address = row.address, position = p:clone(), name = row.name }
    update_lock_labels()
    say("已选择 A 点目标：" .. row.name)
    log("选择 A 点 " .. row.name)
end

ui.a_target:callback(on_a_target_changed)
refresh_a_target_list()

local function sv_cheats_on()
    local ok, cv = pcall(cvar.find, "sv_cheats")
    if not ok or cv == nil then return false end
    local okv, value = pcall(cv.get_bool, cv)
    return okv and value == true
end

local function snapshot_cvars()
    cvar_saved = {}
    for _, name in ipairs({ "sv_infinite_ammo", "ammo_grenade_limit_total", "bot_stop", "bot_dont_shoot" }) do
        local ok, cv = pcall(cvar.find, name)
        if ok and cv ~= nil then
            local okv, value = pcall(cv.get_float, cv)
            if okv and type(value) == "number" then cvar_saved[name] = value end
        end
    end
end

local function restore_cvars()
    if cvar_saved == nil then return end
    local parts = {}
    for name, value in pairs(cvar_saved) do parts[#parts+1] = format("%s %.6g", name, value) end
    cvar_saved = nil
    if #parts > 0 then pcall(engine.exec, table.concat(parts, "; ")) end
end

local function apply_practice()
    engine.exec("sv_infinite_ammo 2; ammo_grenade_limit_total 5; bot_stop 1; bot_dont_shoot 1")
end

local function cleanup_world()
    pcall(engine.exec, "ent_fire inferno extinguish")
end

stop_run = function(reason)
    if practice_active then
        if current ~= nil and current.id ~= nil then pcall(API.cancel, current.id) else pcall(API.cancel) end
        cleanup_world()
        restore_cvars()
    end
    practice_active = false
    running, state, search_worker = false, "idle", nil
    current = nil
    display_job = nil
    say(reason or "已停止")
end

local function action_flags()
    local selected = ui.actions:get() or {}
    return {
        duck = selected["下蹲"] == true,
        run = selected["助跑"] == true,
        jump = selected["跳投"] == true,
        delay = selected["延迟投掷"] == true,
        super = selected["Super Toss"] == true,
        air = selected["AirStrafe"] == true,
        strength = selected["多档力度"] == true,
    }
end

local function build_plans()
    local flags = action_flags()
    local keys = { "duck", "run", "jump", "delay", "super", "air", "strength" }
    local enabled = {}
    for _, key in ipairs(keys) do if flags[key] then enabled[#enabled+1] = key end end
    local out = {}
    for mask = 0, 2^#enabled-1 do
        local plan = { strength = 1, run = 0, complexity = 0, order = mask }
        for i, key in ipairs(enabled) do
            if band(mask, 2^(i-1)) ~= 0 then
                plan[key], plan.complexity = true, plan.complexity + 1
            end
        end
        if not plan.air or plan.jump then
            local runs = plan.run == true and { 2, 4, 6, 8, 10, 12, 14, 16, 20, 24, 28, 32, 36, 40, 44, 48, 52, 56, 60, 64 } or { 0 }
            local strengths = plan.strength == true and { .5, 0 } or { 1 }
            for _, run in ipairs(runs) do
                for _, strength in ipairs(strengths) do
                    local p = {}
                    for k, v in pairs(plan) do p[k] = v end
                    p.run, p.strength = run, strength
                    out[#out+1] = p
                end
            end
        end
    end
    table.sort(out, function(a, b)
        if a.complexity ~= b.complexity then return a.complexity < b.complexity end
        if a.order ~= b.order then return a.order < b.order end
        if a.run ~= b.run then return a.run < b.run end
        return a.strength > b.strength
    end)
    return out
end

local function make_raw(plan, pitch, yaw, delay, run_yaw_offset)
    local g = { strength = plan.strength }
    if plan.run > 0 then g.run, g.run_yaw = plan.run, run_yaw_offset or 0 end
    if plan.jump then g.jump = true end
    if plan.air then g.strafe_boost = 36 end
    if plan.super then g.super_toss = true end
    if delay ~= nil and delay > 0 then g.delay = delay end
    return {
        name = "自动候选", weapon = weapon_name(), position = copy_pos(b_lock.position),
        viewangles = { pitch, norm_yaw(yaw) }, duck = plan.duck or nil, grenade = g,
    }
end

local function candidate_key(raw)
    local g = raw.grenade
    return table.concat({ raw.weapon, raw.duck and 1 or 0, format("%.2f", raw.viewangles[1]),
        format("%.2f", norm_yaw(raw.viewangles[2])), tonumber(g.run) or 0, tonumber(g.run_yaw) or 0,
        g.jump and 1 or 0, tonumber(g.delay) or 0, tostring(g.strength), tostring(g.strafe_boost or 0),
        g.super_toss and 1 or 0 }, "|")
end

local function endpoint(job)
    local p = job.points[#job.points]
    return p ~= nil and vector(p[1], p[2], p[3]) or nil
end

local auto_tune  -- 前置声明，供 evaluate 闭包引用
local tuning = false  -- 防止 auto_tune → evaluate → auto_tune 无限递归
local function evaluate(plan, pitch, yaw, delay, run_yaw_offset)
    if predictions >= ui.max_predictions:get() then return nil, "budget" end
    pitch = max(-89, min(89, pitch))
    local raw = make_raw(plan, pitch, yaw, delay, run_yaw_offset or 0)
    local key = candidate_key(raw)
    if seen[key] then return nil end
    seen[key] = true
    predictions = predictions + 1
    local job, err = API.predict(raw, current_cmd)
    if job == nil then return nil, err end
    local last = endpoint(job)
    if last == nil then return nil, "弹道落点无效" end
    local aim = vector(target_lock.position.x, target_lock.position.y,
        target_lock.position.z + (raw.weapon == "weapon_hegrenade" and 36 or 12))
    local distance = dist3(last, aim)
    display_job = { points = job.points, complete = job.complete, bounce_indices = job.bounce_indices,
        release_state = job.release_state,
        predicted_launch = (job.launch_position ~= nil and job.launch_velocity ~= nil) and {
            position = { job.launch_position.x, job.launch_position.y, job.launch_position.z },
            velocity = { job.launch_velocity.x, job.launch_velocity.y, job.launch_velocity.z },
            movement = job.player_backend, throw_velocity = job.throw_velocity } or nil }
    local pvel = nil
    if job.release_state and type(job.release_state.player_velocity) == "table" then
        local pv = job.release_state.player_velocity
        pvel = sqrt((pv.x or 0)^2 + (pv.y or 0)^2 + (pv.z or 0)^2)
    end
    local estimate = raw.weapon == "weapon_hegrenade" and max(0, 98*(1-distance/350)) or 0
    local result = { raw = raw, plan = plan, delay = delay or 0, distance = distance, estimate = estimate,
        time = job.time or 0, score = distance + plan.complexity*1.5, approximate = plan.super or plan.air or nil,
        pvel = pvel, last_x = last.x, last_y = last.y, last_z = last.z,
        aim_x = aim.x, aim_y = aim.y, aim_z = aim.z,
        trajectory = display_job }
    -- auto-tune：仅在非 engine_sim 且非递归调用时微调，补偿自实现 player_step 的累积误差
    if plan.run > 0 and not result.approximate and not tuning and job.player_backend ~= "engine_sim" then
        local tuned = auto_tune(plan, pitch, yaw, delay, run_yaw_offset or 0, distance)
        if tuned and tuned.distance < distance - 0.5 then
            tuned.auto_tuned = true
            tuned.trajectory = tuned.trajectory or display_job
            result = tuned
        end
    end
    if result.distance < best_distance then best_distance, best_job, best_result = result.distance, result.trajectory, result end
    return result
end

-- 自动微调：搜索结果在 run ticks ±3 / run_yaw ±3° 范围内重新预测，取误差最小的版本
local function copy_plan(plan)
    return { strength = plan.strength, run = plan.run, complexity = plan.complexity, order = plan.order,
        duck = plan.duck, jump = plan.jump, delay = plan.delay, super = plan.super, air = plan.air }
end
auto_tune = function(base_plan, base_pitch, base_yaw, base_delay, base_run_yaw, base_distance)
    if predictions >= ui.max_predictions:get() - 24 then return nil end  -- 留预算
    if tuning then return nil end
    tuning = true
    local best_plan = copy_plan(base_plan)
    local best_run_yaw = base_run_yaw
    local best_d, best_result = base_distance, nil
    -- 第 1 轮：run ticks ±1~3
    for drun = -3, 3 do
        if drun ~= 0 then
            local plan_t = copy_plan(base_plan)
            plan_t.run = max(1, plan_t.run + drun)
            local r = evaluate(plan_t, base_pitch, base_yaw, base_delay, base_run_yaw)
            if r and r.distance < best_d then
                best_d, best_plan, best_result = r.distance, plan_t, r
            end
        end
    end
    -- 第 2 轮：run_yaw ±1~3°
    for dyaw = -3, 3 do
        if dyaw ~= 0 then
            local r = evaluate(best_plan, base_pitch, base_yaw, base_delay, best_run_yaw + dyaw)
            if r and r.distance < best_d then
                best_d, best_run_yaw, best_result = r.distance, best_run_yaw + dyaw, r
            end
        end
    end
    tuning = false
    return best_result
end

local function queue_radius(result)
    local radius = result.raw.weapon == "weapon_hegrenade" and 380 or 220
    if result.approximate then radius = radius*1.5 end
    return radius
end

local function queue_result(result)
    if result == nil or result.distance > queue_radius(result) then return end
    for _, old in ipairs(queue) do
        if candidate_key(old.raw) == candidate_key(result.raw) then return end
    end
    queue[#queue+1] = result
    table.sort(queue, function(a, b) return a.score < b.score end)
    refresh_candidate_list()
end

local function candidate_lineup_text(r, idx)
    local g = r.raw.grenade or {}
    local parts = { format("#%d  误差%.1f", idx, r.distance) }
    if g.run and g.run > 0 then parts[#parts+1] = format("run=%d", g.run) end
    if g.jump then parts[#parts+1] = "跳投" end
    if g.super_toss then parts[#parts+1] = "Super" end
    if g.strafe_boost then parts[#parts+1] = "Air" end
    if r.raw.duck then parts[#parts+1] = "下蹲" end
    if tonumber(g.delay) and tonumber(g.delay) > 0 then parts[#parts+1] = format("delay=%d", g.delay) end
    if r.approximate then parts[#parts+1] = "≈" end
    local a = r.raw.viewangles or {}
    parts[#parts+1] = format("(%.1f,%.1f)", a[1] or 0, a[2] or 0)
    return table.concat(parts, " ")
end

-- 把 queue 渲染成 listbox 条目；0 行放“最佳”占位，后面按 score 升序列所有候选
function refresh_candidate_list()
    if ui == nil or ui.cand_list == nil then return end
    local items = {}
    if #queue == 0 then
        items = { "暂无候选" }
    else
        items[1] = format("★ 全局最佳｜误差 %.1f｜候选 %d", best_result and best_result.distance or queue[1].distance, #queue)
        for i = 1, #queue do
            items[#items+1] = candidate_lineup_text(queue[i], i)
        end
    end
    local ok1, err1 = pcall(ui.cand_list.items, ui.cand_list, items)
    if ok1 then
        -- 保持选中不越界
        local target = 0
        if queue_selected_idx ~= nil and queue_selected_idx >= 0 and queue_selected_idx < #items then
            target = queue_selected_idx
        elseif #items > 0 then
            target = 0
        end
        queue_selected_idx = target
        pcall(ui.cand_list.set, ui.cand_list, target)
    end
    if ui.cand_info ~= nil then
        local selected = #items > 0 and items[queue_selected_idx + 1] or "暂无"
        local info = format("候选：%d｜选中：%s", #queue, selected)
        pcall(ui.cand_info.set, ui.cand_info, info)
    end
end

-- listbox 选中回调：0 = 全局最佳，>=1 = queue[idx-1]
local function on_cand_selected()
    if ui == nil or ui.cand_list == nil then return end
    local i = ui.cand_list:get()
    if type(i) ~= "number" then i = 0 end
    queue_selected_idx = i
    scrub_pitch = 0
    scrub_cache = nil  -- 每次选中都清，让 ensure_scrub 从头走 trajectory 检查
    if i == 0 then
        -- 选中全局最佳：scrub_idx 归零，回到绘制 best_job
        scrub_idx = 0
        return
    end
    if running or #queue == 0 then
        scrub_idx = 0
        return
    end
    -- 选中 queue[i-1]：scrub_idx = i，让 draw_search_paint 的 scrub_active 自动生效
    scrub_idx = i
end
ui.cand_list:callback(on_cand_selected)

-- 保存预测时的“出手状态”基准，供回放时用真实弹道（m_vInitialPosition/
-- m_vInitialVelocity）做逐项对比；没有这条基准，实测弹道无法回答
-- “到底是出手位置、速度还是角度不一致”。
local function attach_release_meta(raw, traj)
    if type(raw) ~= "table" or type(traj) ~= "table" then return end
    local function xyz(p)
        if p == nil or type(p.x) ~= "number" or type(p.y) ~= "number" or type(p.z) ~= "number" then return nil end
        return { p.x, p.y, p.z }
    end
    local pl = traj.predicted_launch
    if type(pl) ~= "table" and traj.launch_position ~= nil and traj.launch_velocity ~= nil then
        pl = { position = xyz(traj.launch_position), velocity = xyz(traj.launch_velocity),
            movement = traj.player_backend, throw_velocity = traj.throw_velocity }
    end
    if type(pl) == "table" and type(pl.position) == "table" and type(pl.velocity) == "table" then
        raw.predicted_launch = { position = pl.position, velocity = pl.velocity,
            movement = pl.movement, throw_velocity = pl.throw_velocity }
    end
    local rs = traj.release_state
    if type(rs) == "table" then
        raw.release_player = {
            player_position = xyz(rs.player_position),
            player_velocity = xyz(rs.player_velocity),
            angles = xyz(rs.angles),
            movement = rs.movement,
        }
    end
end

local save_result  -- 前置声明，供下面的 callback 闭包引用
ui.cand_save:callback(function()
    if #queue == 0 and best_result == nil then
        say("没有可保存的候选")
        return
    end
    local i = ui.cand_list:get()
    if type(i) ~= "number" then i = 0 end
    local target = (i == 0 and best_result ~= nil) and best_result or queue[math.max(1, i)]
    if target == nil then
        if best_result ~= nil then
            save_best()
        else
            say("没有可保存的候选")
        end
        return
    end
    save_result(target, false)
end)

-- 保存任意一条 result（best 或 queue 中的某一条），不自动调用
save_result = function(result, automatic)
    local function fail(message)
        say(message); return nil, message
    end
    if result == nil then return fail("没有可保存的候选") end
    if result.distance > queue_radius(result) then
        return fail(format("候选误差 %.1f 超出保存范围，请调整动作池或 B 点", result.distance))
    end
    local destination = selected_source
    if destination == nil then
        local source, source_error = API.selected_source()
        if source == nil then return fail(source_error or "请先选中来源") end
        destination, selected_source = source, source
    end
    local raw = result.raw
    -- 若当前正在用二维控件做俯仰微调预览，保存的就是屏幕上看到的那条轨迹（含俯仰偏移），
    -- 否则预览的准星/轨迹会和保存后的不一致。
    local use_traj = result.trajectory
    if scrub_cache ~= nil and scrub_cache.result == result and scrub_cache.raw ~= nil
        and math.abs(scrub_pitch or 0) > 0.01 then
        raw = scrub_cache.raw
        if scrub_cache.job ~= nil then use_traj = scrub_cache.job end
    end
    -- 原样保存搜索时的预测结果：出手点 + 弹道点列。
    -- 保存后直接绘制这份点列，不再重新预测，避免预览环境（手持武器/当前视角等）差异
    -- 导致“寻点的弹道”和“保存后的弹道”不重合。
    local tp = use_traj and use_traj.points
    if type(tp) == "table" and type(tp[1]) == "table" then
        local q = tp[1]
        local qx, qy, qz = q[1] or q.x, q[2] or q.y, q[3] or q.z
        if type(qx) == "number" and type(qy) == "number" and type(qz) == "number" then
            raw.throw_origin = { qx, qy, qz }
        end
        local pts = {}
        local step = math.max(1, math.floor(#tp / 64))
        for i = 1, #tp, step do
            local p0 = tp[i]
            local x, y, z = p0 and (p0[1] or p0.x), p0 and (p0[2] or p0.y), p0 and (p0[3] or p0.z)
            if type(x) == "number" and type(y) == "number" and type(z) == "number" then
                pts[#pts+1] = { x, y, z }
            end
        end
        local last = tp[#tp]
        local lx, ly, lz = last and (last[1] or last.x), last and (last[2] or last.y), last and (last[3] or last.z)
        if type(lx) == "number" and type(ly) == "number" and type(lz) == "number" then
            pts[#pts+1] = { lx, ly, lz }
        end
        if #pts >= 2 then
            raw.throw_points = pts
            raw.detonate_position = { lx, ly, lz }
            raw.flight_complete = use_traj.complete == true or nil
        end
    end
    attach_release_meta(raw, use_traj)
    raw.name = format("预测 %s %s", weapon_short(), os.date("%m%d_%H%M%S"))
    raw.description = format("纯预测，未实投验证｜落点误差 %.1f｜飞行 %.2fs%s",
        result.distance, result.time or 0, result.approximate and "｜含 Super Toss / AirStrafe 近似" or "")
    local ok, err = API.save(raw, destination)
    if ok then
        say(format("%s到来源「%s」：%s｜误差 %.1f｜未实投验证",
            automatic and "已自动保存" or "已保存", tostring(destination.name), raw.name, result.distance))
        log((automatic and "自动" or "手动") .. "保存候选：" .. raw.description)
        -- 清掉搜索面板残留的预览弧线：它和点位自带弹道会同时绘制，
        -- 看起来就像“保存后的弹道和寻点的不重合”。
        display_job, best_job = nil, nil
        running = false
        say(format("[诊断] 保存 yaw=%.4f pitch=%.4f run=%s run_yaw=%s pos=(%.3f,%.3f,%.3f) 弹道点=%d",
            raw.viewangles[2] or 0, raw.viewangles[1] or 0,
            tostring((raw.grenade or {}).run), tostring((raw.grenade or {}).run_yaw),
            raw.position[1], raw.position[2], raw.position[3],
            raw.throw_points and #raw.throw_points or 0))
    elseif err == "duplicate" then say("相同点位已存在，未重复保存")
    else say("保存失败：" .. tostring(err)) end
    return ok
end

local function make_search()
    local offsets = { 0, -30, 30, -60, 60, -90, 90, -120, 120, -150, 150, 180 }
    local pitches = { -75, -55, -35, -20, 0, 20, 40, 60, 75 }
    -- 先搜开始时的实际视角附近：水平/垂直 ±30°。只搜 FOV 时用 0.5° 精度，
    -- 全向搜索时保持 6° 网格以节省预算。
    local fov_only = ui.fov_only:get() == true
    local fov_step = fov_only and 0.5 or 6
    local fov_offsets = {}
    for a = -30, 30, fov_step do fov_offsets[#fov_offsets+1] = a end
    local refinements = { 6, 2 }
    local neighbours = { {-1,-1}, {0,-1}, {1,-1}, {-1,0}, {1,0}, {-1,1}, {0,1}, {1,1} }
    return coroutine.create(function()
        local dx = target_lock.position.x-b_lock.position.x
        local dy = target_lock.position.y-b_lock.position.y
        local base_yaw = deg(atan2(dy, dx))
        local center_pitch = search_center and search_center.pitch or 0
        local center_yaw = search_center and search_center.yaw or base_yaw
        for pi, plan in ipairs(plans) do
            plan_index, search_step = pi, 0
            local n_run_yaw = plan.run > 0 and 8 or 1
            local refine_est = #refinements * #neighbours
            local fov_est = n_run_yaw * #fov_offsets * #fov_offsets
            local coarse_est = fov_only and 0 or n_run_yaw * #offsets * #pitches
            local plan_total = fov_est + coarse_est + (plan.delay and 9 or 0) + refine_est
            if predictions >= ui.max_predictions:get() then return end
            local best, results = nil, {}
            local function consider(result)
                if result == nil then return end
                if best == nil or result.score < best.score then best = result end
                if result.distance <= queue_radius(result) then results[#results+1] = result end
            end
            local function test(p, y, delay, run_yaw)
                if predictions >= ui.max_predictions:get() then return nil end
                local result, err = evaluate(plan, p, y, delay, run_yaw or 0)
                if plan.run > 0 then
                    dbg_run.attempted = dbg_run.attempted + 1
                    if result ~= nil then
                        dbg_run.succeeded = dbg_run.succeeded + 1
                        if result.distance < dbg_run.best_dist then
                            dbg_run.best_dist = result.distance
                            dbg_run.best = result
                        end
                    end
                else
                    dbg_run0.attempted = dbg_run0.attempted + 1
                    if result ~= nil then
                        dbg_run0.succeeded = dbg_run0.succeeded + 1
                        if result.distance < dbg_run0.best_dist then
                            dbg_run0.best_dist = result.distance
                        end
                    end
                end
                search_step = search_step + 1
                search_progress = min(1, ((pi-1)+min(1, search_step/plan_total))/#plans)
                if err == "blocked" then
                    prediction_failures = 0
                    local d = API.last_block
                    if d ~= nil then
                        local st = tostring(d.stage or "?")
                        block_stage[st] = (block_stage[st] or 0) + 1
                        if first_block == nil then first_block = d end
                        local tk = tonumber(d.tick) or -1
                        block_tick_min = (block_tick_min < 0) and tk or min(block_tick_min, tk)
                        block_tick_max = max(block_tick_max, tk)
                    end
                    -- 原生预测失败后的碰撞状态要到下个 createmove 才恢复；
                    --  yield 并通知 resume_search 结束本 tick，避免剩余候选连续误报 blocked。
                    coroutine.yield("blocked")
                    return
                end
                if err ~= nil and err ~= "budget" then
                    prediction_failures = prediction_failures + 1
                    if prediction_failures >= 8 then error("连续预测失败：" .. tostring(err)) end
                elseif result ~= nil then
                    prediction_failures = 0
                end
                consider(result)
                coroutine.yield(err)
                return result
            end
            local run_yaw_offsets = plan.run > 0
                and { 0, 45, 90, 135, 180, 225, 270, 315 } or { 0 }
            -- 阶段一：初始视角 FOV 30° 内的密集采样，优先复现手动朝前助跑投掷。
            for _, run_yaw in ipairs(run_yaw_offsets) do
                for _, yaw_offset in ipairs(fov_offsets) do
                    for _, pitch_offset in ipairs(fov_offsets) do
                        if predictions >= ui.max_predictions:get() then return end
                        test(center_pitch+pitch_offset, center_yaw+yaw_offset, plan.delay and 4 or 0, run_yaw)
                    end
                end
            end
            -- 阶段二：朝向 A 点的全向粗搜索（只搜 FOV 时跳过），随后围绕最佳结果做 2° 精修。
            if not fov_only then
                for _, run_yaw in ipairs(run_yaw_offsets) do
                    for _, yaw_offset in ipairs(offsets) do
                        for _, pitch in ipairs(pitches) do
                            if predictions >= ui.max_predictions:get() then return end
                            test(pitch, base_yaw+yaw_offset, plan.delay and 4 or 0, run_yaw)
                        end
                    end
                end
            end
            if best ~= nil then
                local best_run_yaw = tonumber(best.raw.grenade and best.raw.grenade.run_yaw) or 0
                if plan.delay then
                    for _, delay in ipairs({ 1, 2, 3, 5, 6, 8, 10, 12 }) do
                        if predictions >= ui.max_predictions:get() then return end
                        test(best.raw.viewangles[1], best.raw.viewangles[2], delay, best_run_yaw)
                    end
                end
                for _, step in ipairs(refinements) do
                    local center = best
                    for _, d in ipairs(neighbours) do
                        if predictions >= ui.max_predictions:get() then return end
                        test(center.raw.viewangles[1]+d[1]*step, center.raw.viewangles[2]+d[2]*step, center.delay, best_run_yaw)
                    end
                end
                table.sort(results, function(a, b) return a.score < b.score end)
                local added = 0
                for _, result in ipairs(results) do
                    local separated = true
                    for i = 1, #queue do
                        local old = queue[i]
                        if old.plan.order == plan.order and old.plan.run == plan.run and old.plan.strength == plan.strength
                            and abs(old.raw.viewangles[1]-result.raw.viewangles[1]) < .75
                            and abs(norm_yaw(old.raw.viewangles[2]-result.raw.viewangles[2])) < .75 then
                            separated = false
                            break
                        end
                    end
                    if separated then queue_result(result); added = added + 1 end
                    if added >= 3 then break end
                end
                queue_result(best)
                coroutine.yield()
            end
        end
    end)
end

local function inferno_baseline()
    local result = {}
    local ok, list = pcall(entity.all, "C_Inferno")
    if ok and type(list) == "table" then
        for _, e in ipairs(list) do local id = addr(e); if id ~= nil then result[id] = true end end
    end
    return result
end

local function issue_prepare()
    if current == nil then return end
    local p = b_lock.position
    local a = current.result.raw.viewangles
    local command = format("ent_fire inferno extinguish; ent_fire player sethealth 100; bot_stop 1; bot_dont_shoot 1; give %s; setpos_exact %.6f %.6f %.6f; setang %.6f %.6f; use %s",
        give_name(), p.x, p.y, p.z, a[1], a[2], give_name())
    engine.exec(command)
    current.prepare_started = current.prepare_started or now()
    current.last_prepare = now()
    current.prepare_attempts = (current.prepare_attempts or 0) + 1
end

local function pop_candidate()
    table.sort(queue, function(a, b) return a.score < b.score end)
    return table.remove(queue, 1)
end

local function begin_trial(result)
    if result == nil then state = "search" return end
    if trials >= ui.max_trials:get() then stop_run(format("达到实投预算：保存 %d，实投 %d", saved, trials)) return end
    trials = trials + 1
    if not practice_active then
        snapshot_cvars()
        practice_active = true
    end
    apply_practice()
    current = { result = result, phase = "prepare", damage = 0, bot_burning = false,
        fire_event_near = false, inferno_confirmed = false, inferno_baseline = inferno_baseline(),
        prepare_started = nil, prepare_attempts = 0 }
    state = "trial"
    issue_prepare()
    say(format("实投 %d｜预测落点误差 %.1f｜已保存 %d", trials, result.distance, saved))
end

local function finish_trial(success, reason)
    if current == nil or current.finishing then return end
    current.finishing = true
    local finished = current
    if finished.id ~= nil then pcall(API.cancel, finished.id) end
    local save_error = nil
    if success then
        local raw = finished.result.raw
        raw.name = format("%s %d", raw.weapon == "weapon_hegrenade" and "自动 HE" or "自动 燃烧", saved+1)
        raw.description = raw.weapon == "weapon_hegrenade" and format("Bot 实投验收：生命损失 %d", finished.damage)
            or "实投验收：真实 CInferno 覆盖 / Bot 燃烧"
        local ok, err = API.save(raw)
        if ok then
            saved = saved + 1
            log(format("保存点位 #%d：%s", saved, raw.description))
        elseif err == "duplicate" then
            log("实测合格但为重复点位，未重复保存")
        else
            save_error = tostring(err)
            log("保存失败：" .. save_error)
        end
    else
        log(format("候选未通过：%s（实测伤害 %d，预测误差 %.1f）", tostring(reason), finished.damage, finished.result.distance))
    end
    current = nil
    cleanup_world()
    pcall(engine.exec, "ent_fire player sethealth 100")
    cleanup_until = now()+.45
    stop_after_cleanup = save_error
    state = "cleanup"
    say(success and format("验收通过｜已保存 %d/%d", saved, ui.wanted:get()) or ("候选未通过：" .. tostring(reason)))
end

local function validate_target_position(pawn)
    if pawn == nil or not pawn:alive() then return false, "A 点目标不存在或已死亡，请重新锁定" end
    local p = pawn:origin()
    if dist3(p, target_lock.position) > 12 then return false, "目标已离开锁定的 A 点，请重新锁定" end
    return true
end

local function tick_prepare(t)
    local me = entity.local_pawn()
    local bot = find_target()
    local valid, why = validate_target_position(bot)
    if not valid then stop_run(why) return end
    if me == nil or not me:alive() then stop_run("本地玩家死亡，已停止") return end
    local elapsed = t-current.prepare_started
    local health = bot:health()
    local at_b = dist3(me:origin(), b_lock.position) < 1.5
    local holding = API.holding() == weapon_name()
    if elapsed > .35 and health >= 100 and at_b and holding then
        local id, err = API.request(current.result.raw)
        if id == nil then
            if elapsed > 5 then stop_run("无法接管实投：" .. tostring(err)) end
            return
        end
        current.id, current.phase = id, "throw"
        current.phase_started = t
        say("Helper 实投中｜候选 " .. trials .. "｜等待释放确认")
        return
    end
    if elapsed > 6 or current.prepare_attempts >= 4 and elapsed > 4 then
        stop_run(format("现场准备失败（Bot HP %d，回 B %s，持雷 %s）；请确认练习服允许 ent_fire / give / setpos", health,
            at_b and "成功" or "失败", holding and "成功" or "失败"))
        return
    end
    if elapsed > 1.1 and t-(current.last_prepare or 0) > 1.35 then issue_prepare() end
end

local function tick_throw(t)
    local status = API.status(current.id)
    if status.released == true or status.state == "released" then
        current.phase, current.phase_started = "wait", t
        say("已释放｜等待真实 " .. (weapon_name() == "weapon_hegrenade" and "player_hurt 伤害" or "CInferno / Bot 燃烧"))
    elseif status.state == "failed" or status.state == "cancelled" then
        finish_trial(false, status.reason or "Helper 实投失败")
    elseif t-current.phase_started > 14 then
        pcall(API.cancel, current.id)
        finish_trial(false, "Helper 释放确认超时")
    end
end

local function owned_by_local(e)
    local me = entity.local_pawn()
    local ok, owner = pcall(e.owner, e)
    if ok and owner ~= nil and me ~= nil then return addr(owner) == addr(me) end
    return true
end

local function poll_inferno()
    if current == nil or current.inferno_confirmed then return end
    local bot = find_target()
    if bot == nil then return end
    local bp = bot:origin()
    local ok, list = pcall(entity.all, "C_Inferno")
    if not ok or type(list) ~= "table" then return end
    for _, e in ipairs(list) do
        local id = addr(e)
        if id ~= nil and not current.inferno_baseline[id] and owned_by_local(e) then
            local okc, count = pcall(e.get, e, "C_Inferno", "m_fireCount", "int")
            local okp, post = pcall(e.get, e, "C_Inferno", "m_bInPostEffectTime", "bool")
            if okc and type(count) == "number" and count > 0 and not (okp and post == true) then
                local okmin, lo = pcall(e.get, e, "C_Inferno", "m_minBounds", "vector")
                local okmax, hi = pcall(e.get, e, "C_Inferno", "m_maxBounds", "vector")
                if okmin and okmax and lo ~= nil and hi ~= nil
                    and bp.x >= lo.x-8 and bp.x <= hi.x+8 and bp.y >= lo.y-8 and bp.y <= hi.y+8
                    and bp.z+32 >= lo.z-16 and bp.z <= hi.z+16 then
                    current.inferno_confirmed = true
                    return
                end
                if current.fire_event_near and current.fire_position ~= nil then
                    local oke, origin = pcall(e.origin, e)
                    if oke and origin ~= nil and dist3(origin, current.fire_position) < 512 then
                        current.inferno_confirmed = true
                        return
                    end
                end
            end
        end
    end
end

local function tick_wait(t)
    if weapon_name() == "weapon_molotov" then poll_inferno() end
    if weapon_name() == "weapon_hegrenade" and current.damage >= ui.min_damage:get() then
        finish_trial(true)
        return
    end
    if weapon_name() == "weapon_molotov" and (current.inferno_confirmed or (current.bot_burning and current.fire_event_near)) then
        finish_trial(true)
        return
    end
    if t-current.phase_started > 8 then
        finish_trial(false, weapon_name() == "weapon_hegrenade"
            and format("实测伤害不足：%d < %d", current.damage, ui.min_damage:get())
            or "未确认新 CInferno 覆盖目标或 Bot 燃烧")
    end
end

local function tick_cleanup(t)
    if t < cleanup_until then return end
    if stop_after_cleanup ~= nil then stop_run("实测合格，但数据库保存失败：" .. stop_after_cleanup) return end
    if saved >= ui.wanted:get() then stop_run(format("完成：保存 %d 个点位｜实投 %d｜预测 %d", saved, trials, predictions)) return end
    if trials >= ui.max_trials:get() then stop_run(format("达到实投预算：保存 %d｜实投 %d｜预测 %d", saved, trials, predictions)) return end
    if #queue > 0 then begin_trial(pop_candidate()) return end
    if search_finished then stop_run(format("搜索完成：保存 %d｜实投 %d｜预测 %d", saved, trials, predictions)) return end
    state = "search"
end

local function tick_trial(t)
    if current == nil then state = "cleanup" return end
    if current.phase == "prepare" then tick_prepare(t)
    elseif current.phase == "throw" then tick_throw(t)
    elseif current.phase == "wait" then tick_wait(t) end
end

local function finish_pure_search()
    search_finished, search_progress = true, 1
    refresh_candidate_list()
    stop_run(format("搜索完成｜预测 %d｜候选 %d｜请从候选点位组选择保存", predictions, #queue))
end

local function resume_search()
    for _ = 1, ui.per_tick:get() do
        if not running or state ~= "search" then return end
        if search_worker == nil or coroutine.status(search_worker) == "dead" then
            finish_pure_search()
            return
        end
        local ok, yielded = coroutine.resume(search_worker)
        if not ok then stop_run("搜索错误：" .. tostring(yielded)) log(status_text) return end
        if coroutine.status(search_worker) == "dead" then
            finish_pure_search()
            return
        end
        if yielded ~= nil then
            say(format("寻点 %.1f%%｜方案 %d/%d｜预测 %d/%d｜候选 %d", search_progress*100, plan_index, #plans,
                predictions, ui.max_predictions:get(), #queue))
            return
        end
    end
    say(format("寻点 %.1f%%｜方案 %d/%d｜预测 %d/%d｜候选 %d", search_progress*100, plan_index, #plans,
        predictions, ui.max_predictions:get(), #queue))
end

start_run = function()
    if running then return say("自动创建已在运行") end
    local source, source_error = API.selected_source()
    if source == nil then return say(source_error or "请先选中来源") end
    local bot = find_target()
    local valid, why = validate_target_position(bot)
    if not valid then return say(why) end
    if b_lock == nil then return say("请先到 B 点持雷并锁定 B") end
    if b_lock.map == nil or b_lock.map ~= API.map() then return say("A/B 锁定地图与当前地图不一致，请重新锁定") end
    if API.holding() ~= weapon_name() then return say("开始请手持" .. (weapon_name() == "weapon_hegrenade" and "高爆手雷" or "燃烧弹")) end
    local me = entity.local_pawn()
    if me == nil or not me:alive() then return say("本地玩家不在游戏中") end
    if type(lineup.predict_flight) ~= "function" then return say("需要 Lineup API 1.0.7 的 predict_flight") end
    local view = engine.view_angles()
    search_center = view ~= nil and { pitch = view.x, yaw = view.y } or nil
    selected_source = source
    running, state = true, "search"
    run_weapon = ui.weapon:get() == 0 and "weapon_hegrenade" or "weapon_molotov"
    predictions, trials, saved, plan_index = 0, 0, 0, 0
    search_progress, search_step = 0, 0
    display_job, best_job, best_result = nil, nil, nil
    best_distance = math.huge
    paint_error_reported = false
    queue, seen, current = {}, {}, nil
    queue_selected_idx = 0
    search_finished, stop_after_cleanup = false, nil
    prediction_failures = 0
    scrub_idx, scrub_pitch, scrub_dragging, scrub_cache = 0, 0, false, nil
    refresh_candidate_list()
    dbg_run = { attempted = 0, succeeded = 0, best_dist = math.huge, best = nil }
    dbg_run0 = { attempted = 0, succeeded = 0, best_dist = math.huge }
    block_stage, first_block = {}, nil
    block_tick_min, block_tick_max = -1, -1
    plans = build_plans()
    search_worker = make_search()
    log(format("开始纯预测：%s｜动作方案 %d｜保存来源 %s", weapon_short(), #plans, source.name))
    say("开始只读预测搜索｜完成后自动保存到来源：" .. tostring(source.name))
end

save_best = function(automatic)
    local function fail(message)
        say(message)
        return nil, message
    end
    if running and not automatic then return fail("请先停止或等待搜索完成，再保存最佳预测") end
    if best_result == nil then return fail("没有可保存的预测候选") end
    if best_result.distance > queue_radius(best_result) then
        return fail(format("最佳候选误差 %.1f 超出保存范围，请调整动作池或 B 点", best_result.distance))
    end
    local destination = selected_source
    if destination == nil then
        local source, source_error = API.selected_source()
        if source == nil then return fail(source_error or "请先选中来源") end
        destination, selected_source = source, source
    end
    local raw = best_result.raw
    attach_release_meta(raw, best_result.trajectory)
    raw.name = format("预测 %s %s", weapon_short(), os.date("%m%d_%H%M%S"))
    raw.description = format("纯预测，未实投验证｜落点误差 %.1f｜飞行 %.2fs%s",
        best_result.distance, best_result.time or 0, best_result.approximate and "｜含 Super Toss / AirStrafe 近似" or "")
    local btp = best_result.trajectory and best_result.trajectory.points
    if type(btp) == "table" and type(btp[1]) == "table" then
        local q = btp[1]
        local qx, qy, qz = q[1] or q.x, q[2] or q.y, q[3] or q.z
        if type(qx) == "number" and type(qy) == "number" and type(qz) == "number" then
            raw.throw_origin = { qx, qy, qz }
        end
        local pts = {}
        local step = math.max(1, math.floor(#btp / 64))
        for i = 1, #btp, step do
            local p0 = btp[i]
            local x, y, z = p0 and (p0[1] or p0.x), p0 and (p0[2] or p0.y), p0 and (p0[3] or p0.z)
            if type(x) == "number" and type(y) == "number" and type(z) == "number" then
                pts[#pts+1] = { x, y, z }
            end
        end
        local last = btp[#btp]
        local lx, ly, lz = last and (last[1] or last.x), last and (last[2] or last.y), last and (last[3] or last.z)
        if type(lx) == "number" and type(ly) == "number" and type(lz) == "number" then
            pts[#pts+1] = { lx, ly, lz }
        end
        if #pts >= 2 then
            raw.throw_points = pts
            raw.detonate_position = { lx, ly, lz }
            raw.flight_complete = best_result.trajectory.complete == true or nil
        end
    end
    local ok, err = API.save(raw, destination)
    local message
    if ok then
        message = format("%s到来源「%s」：%s｜误差 %.1f｜未实投验证",
            automatic and "已自动保存" or "已保存", tostring(destination.name), raw.name, best_result.distance)
        log((automatic and "自动" or "手动") .. "保存最佳预测点位：" .. raw.description)
        display_job, best_job = nil, nil
        running = false
    elseif err == "duplicate" then
        message = "相同点位已存在，未重复保存"
    else
        message = "保存失败：" .. tostring(err)
    end
    say(message)
    return ok, message
end

events.on("createmove", function(cmd)
    current_cmd = cmd
    if not running then return end
    local ok, err = pcall(function()
        local bot = find_target()
        local valid, why = validate_target_position(bot)
        if not valid then stop_run(why) return end
        if state == "search" then
            resume_search()
        end
    end)
    if not ok then
        log("状态机错误：" .. tostring(err))
        stop_run("状态机错误，已清理：" .. tostring(err))
    end
end, "astral_auto_create")

-- 克隆候选 raw 并叠加俯仰偏移，用于二维浏览的纵向微调预览
local function clone_raw_for_pitch(raw, d_pitch)
    local g = {}
    for k, v in pairs(raw.grenade or {}) do g[k] = v end
    local va = raw.viewangles or { 0, 0 }
    return {
        name = raw.name, weapon = raw.weapon, position = raw.position,
        viewangles = { max(-89, min(89, (va[1] or 0) + d_pitch)), va[2] or 0 },
        duck = raw.duck, grenade = g,
    }
end

-- 为 scrub 选中的候选预测一次轨迹并缓存（不计入搜索预算、不走 seen 去重）
local function ensure_scrub()
    if running or scrub_idx <= 0 or scrub_idx > #queue then scrub_cache = nil return end
    local r = queue[scrub_idx]
    local pp = math.floor((scrub_pitch or 0) * 2 + 0.5) / 2  -- 按 0.5° 缓存，避免逐像素重预测
    if scrub_cache and scrub_cache.idx == scrub_idx and scrub_cache.pp == pp and scrub_cache.result == r then return end
    -- 优先用搜索时缓存的轨迹，无需重新 predict（predict 依赖 fresh current_cmd）
    if pp == 0 and type(r.trajectory) == "table" and #(r.trajectory.points or {}) >= 2 then
        scrub_cache = { idx = scrub_idx, pp = 0, job = r.trajectory, result = r }
        return
    end
    -- 俯仰微调或无缓存：尝试用当前命令重预测
    if current_cmd == nil then
        scrub_cache = { idx = scrub_idx, pp = pp, job = nil, result = r }
        return
    end
    local raw2 = clone_raw_for_pitch(r.raw, pp)
    local ok, job = pcall(API.predict, raw2, current_cmd)
    if ok and job ~= nil then
        scrub_cache = { idx = scrub_idx, pp = pp,
            job = { points = job.points, complete = job.complete, bounce_indices = job.bounce_indices,
                release_state = job.release_state, time = job.time },
            result = r, raw = raw2 }
    else
        scrub_cache = { idx = scrub_idx, pp = pp, job = nil, result = r }
    end
end

local function draw_search_paint()
    -- 候选浏览由菜单内二维控件驱动（scrub_idx / scrub_pitch）；搜索中强制归零
    if running then scrub_idx = 0; scrub_pitch = 0 end
    -- scrub 时优先绘制选中候选的轨迹
    local scrub_active = (not running) and scrub_idx > 0 and scrub_idx <= #queue
    if scrub_active then
        ensure_scrub()
        if scrub_cache and scrub_cache.job ~= nil then
            API.draw_trajectory(scrub_cache.job, .95)
        end
    end
    if not scrub_active then
        if best_job ~= nil and (not running or best_job ~= display_job) then
            API.draw_trajectory(best_job, running and .3 or .7)
        end
        if running and display_job ~= nil then API.draw_trajectory(display_job, .95) end
    end
    local menu_open = input.menu_open() == true
    local have_data = running or search_finished or #queue > 0 or best_result ~= nil
    if not have_data and not menu_open then return end

    local w, h = render.screen_size()
    if type(w) ~= "number" or w <= 0 then return end
    if type(h) ~= "number" or h <= 0 then h = 1080 end

    -- 布局常量
    local PW = 400
    local TITLE_H = 22
    local PROG_H = 8
    local LINE_H = 15
    local show_box = (not running) and #queue > 0
    local BOX_H = show_box and 100 or 0

    -- 初始化面板位置（屏幕顶部居中）
    if panel_x == nil or panel_y == nil then
        panel_x = (w - PW) * 0.5
        panel_y = 28
    end

    -- 标题栏拖动（菜单打开时；先更新位置再绘制，同帧生效）
    if menu_open then
        local mx, my = input.cursor()
        local in_title = mx >= panel_x and mx <= panel_x + PW and my >= panel_y and my <= panel_y + TITLE_H
        if in_title and input.key_pressed(1) then
            panel_drag.active = true
            panel_drag.dx, panel_drag.dy = mx, my
        end
        if not input.key_down(1) then panel_drag.active = false end
        if panel_drag.active then
            panel_x = panel_x + (mx - panel_drag.dx)
            panel_y = panel_y + (my - panel_drag.dy)
            panel_drag.dx, panel_drag.dy = mx, my
        end
    else
        panel_drag.active = false
    end
    if panel_x < 0 then panel_x = 0 elseif panel_x > w - PW then panel_x = w - PW end
    if panel_y < 0 then panel_y = 0 elseif panel_y > h - 40 then panel_y = h - 40 end

    -- 收集文本行（状态 + 调试），先定行数再算背景高度
    local lines = {}
    if not have_data then
        lines[#lines+1] = { t = status_text or "等待锁定目标", c = color(200, 210, 225, 255) }
    elseif scrub_active then
        lines[#lines+1] = { t = format("预览候选 %d/%d 俯仰 %+.1f°", scrub_idx, #queue, scrub_pitch), c = color(200, 255, 215, 255) }
    else
        local best_text = best_distance < math.huge and format("｜最佳误差 %.1f", best_distance) or ""
        lines[#lines+1] = { t = format("寻点 %.1f%%｜预测 %d｜候选 %d%s", search_progress*100, predictions, #queue, best_text), c = color(225, 232, 245, 255) }
        if running and plan_index > 0 and plans[plan_index] ~= nil then
            lines[#lines+1] = { t = format("当前动作：%s（方案 %d/%d）", plan_text(plans[plan_index]), plan_index, #plans),
                c = color(255, 220, 150, 255) }
        end
    end
    if have_data then
        local vr = scrub_active and queue[scrub_idx] or best_result
        if vr ~= nil then
            local g = vr.raw.grenade or {}
            local va = vr.raw.viewangles or { 0, 0 }
            local adj_dist, adj_dx, adj_dy, adj_dz = nil
            if scrub_active and scrub_cache ~= nil and scrub_cache.job ~= nil then
                local pts = scrub_cache.job.points
                local ep = pts and pts[#pts]
                if ep ~= nil then
                    adj_dx = (ep[1] or 0) - (vr.aim_x or 0)
                    adj_dy = (ep[2] or 0) - (vr.aim_y or 0)
                    adj_dz = (ep[3] or 0) - (vr.aim_z or 0)
                    adj_dist = sqrt(adj_dx^2 + adj_dy^2 + adj_dz^2)
                end
            end
            local pitch_off = scrub_active and scrub_pitch or 0
            local vlabel = scrub_active and format("候选%d 误差%.1f", scrub_idx, vr.distance or 0)
                or format("BEST 误差%.1f", vr.distance or 0)
            if adj_dist ~= nil then vlabel = vlabel .. format(" 微调后%.1f", adj_dist) end
            lines[#lines+1] = { c = scrub_active and color(140, 255, 170, 255) or color(180, 210, 255, 255),
                t = format("%s run=%s run_yaw=%s pitch=%.1f%s yaw=%.1f",
                    vlabel, tostring(g.run or 0), tostring(g.run_yaw or 0), va[1] or 0,
                    pitch_off ~= 0 and format("(%+.1f)", pitch_off) or "", va[2] or 0) }
            local pvel = vr.pvel
            if scrub_active and scrub_cache ~= nil and scrub_cache.job ~= nil
                and scrub_cache.job.release_state and type(scrub_cache.job.release_state.player_velocity) == "table" then
                local pv = scrub_cache.job.release_state.player_velocity
                pvel = sqrt((pv.x or 0)^2 + (pv.y or 0)^2 + (pv.z or 0)^2)
            end
            lines[#lines+1] = { c = color(pvel and pvel > 5 and 180 or 255, pvel and pvel > 5 and 255 or 120, 180, 255),
                t = format("释放速度 %.1f u/s%s", pvel or -1, (pvel and pvel <= 5) and "  ⚠助跑可能未生效" or "") }
            local dxv, dyv, dzv
            if adj_dx ~= nil then dxv, dyv, dzv = adj_dx, adj_dy, adj_dz
            else
                dxv = (vr.last_x or 0) - (vr.aim_x or 0)
                dyv = (vr.last_y or 0) - (vr.aim_y or 0)
                dzv = (vr.last_z or 0) - (vr.aim_z or 0)
            end
            lines[#lines+1] = { c = color(200, 200, 200, 255),
                t = format("落点偏差 dx=%.0f dy=%.0f dz=%.0f%s", dxv, dyv, dzv, adj_dist ~= nil and "（微调后）" or "") }
        end
        lines[#lines+1] = { c = color(dbg_run.succeeded > 0 and 180 or 255, 255, 180, 255),
            t = format("run>0 尝试 %d 成功 %d 最佳误差 %.1f", dbg_run.attempted, dbg_run.succeeded,
                dbg_run.best_dist < math.huge and dbg_run.best_dist or -1) }
        if dbg_run.best ~= nil then
            local bg = dbg_run.best.raw.grenade or {}
            local bva = dbg_run.best.raw.viewangles or { 0, 0 }
            lines[#lines+1] = { c = color(160, 255, 180, 255),
                t = format("  最佳run>0: run=%s ry=%s pitch=%.1f yaw=%.1f 速度%.1f",
                    tostring(bg.run or 0), tostring(bg.run_yaw or 0), bva[1] or 0, bva[2] or 0, dbg_run.best.pvel or -1) }
        elseif dbg_run.attempted > 0 then
            lines[#lines+1] = { c = color(255, 140, 140, 255), t = "  ⚠ run>0 全部预测失败，助跑预测链路可能有问题" }
        end
        -- blocked 诊断：阶段分布 + 首次 blocked 的 tick/位置，判断是起点 start_solid 还是跑几步撞墙
        if next(block_stage) ~= nil then
            local parts = {}
            for k, v in pairs(block_stage) do parts[#parts+1] = tostring(k) .. "=" .. tostring(v) end
            table.sort(parts)
            lines[#lines+1] = { c = color(255, 180, 140, 255), t = "blocked 阶段: " .. table.concat(parts, "  ") }
            if first_block ~= nil then
                lines[#lines+1] = { c = color(255, 200, 160, 255),
                    t = format("首次 tick=%s/%s frac=%s duck=%s", tostring(first_block.tick),
                        tostring(first_block.ticks), tostring(first_block.fraction), tostring(first_block.duck)) }
                lines[#lines+1] = { c = color(255, 200, 160, 255),
                    t = format("起点 %.0f,%.0f,%.0f tick %d~%d", first_block.ax or 0, first_block.ay or 0,
                        first_block.az or 0, block_tick_min, block_tick_max) }
                -- 决定性对照：实时 local_pawn 重测 ss + 模拟玩家(j.player) vs 真实玩家(lp) 位置
                lines[#lines+1] = { c = color(255, 220, 140, 255),
                    t = format("重测ss=%s 模拟玩家 %.0f,%.0f,%.0f", tostring(first_block.retry_ss),
                        first_block.jpx or 0, first_block.jpy or 0, first_block.jpz or 0) }
                lines[#lines+1] = { c = color(255, 220, 140, 255),
                    t = format("真实玩家 %.0f,%.0f,%.0f", first_block.lpox or 0, first_block.lpoy or 0, first_block.lpoz or 0) }
            end
        end
    end

    -- 总高度 = 标题 + 进度条 + 二维框 + 文本行 + 边距
    local PH = TITLE_H + 6 + PROG_H + 6 + BOX_H + (show_box and 6 or 0) + #lines * LINE_H + 8
    local px, py = panel_x, panel_y

    -- 背景 + 边框
    render.rect_filled(px, py, PW, PH, color(14, 16, 22, 232), 8)
    render.rect(px, py, PW, PH, color(60, 68, 88, 200), 8, 1)
    -- 标题栏（拖动把手）
    render.rect_filled(px, py, PW, TITLE_H, color(30, 36, 50, 255), 8)
    render.text(px + 8, py + 4, color(230, 236, 248, 255), "自动寻点", nil, 13)
    render.text(px + PW - 158, py + 4, color(150, 160, 180, 220),
        menu_open and "按住标题拖动移动" or "打开菜单可拖动/浏览", nil, 12)

    -- 进度条
    local prog_y = py + TITLE_H + 6
    local shown = scrub_active and (scrub_idx / #queue) or search_progress
    render.rect_filled(px + 8, prog_y, PW - 16, PROG_H, color(30, 34, 42, 225), 3)
    if shown > 0 then
        local col = scrub_active and color(140, 255, 170, 245) or color(105, 175, 255, 245)
        render.rect_filled(px + 8, prog_y, max(1, (PW - 16) * shown), PROG_H, col, 3)
    end

    local text_y = prog_y + PROG_H + 6

    -- 二维浏览框（横=候选 左=最佳，纵=俯仰 ±15°）
    if show_box then
        local bx, by = px + 8, text_y
        local bw, bh = PW - 16, BOX_H
        local n = #queue
        render.rect_filled(bx, by, bw, bh, color(28, 32, 40, 235), 4)
        render.rect(bx, by, bw, bh, color(70, 78, 96, 220), 4, 1)
        render.rect_filled(bx, by + bh*0.5 - 1, bw, 2, color(60, 66, 82, 160), 0)
        render.rect_filled(bx + bw*0.5 - 1, by, 2, bh, color(60, 66, 82, 160), 0)
        render.text(bx + 3, by + 2, color(170, 255, 190, 220), "+15", nil, 11)
        render.text(bx + 3, by + bh*0.5 - 5, color(150, 160, 180, 200), "0", nil, 11)
        render.text(bx + 3, by + bh - 12, color(170, 255, 190, 220), "-15", nil, 11)
        render.text(bx + bw - 46, by + 2, color(200, 210, 230, 220), "候选→", nil, 11)

        if menu_open then
            local mx, my = input.cursor()
            local in_box = mx >= bx and mx <= bx + bw and my >= by and my <= by + bh
            if in_box and input.key_pressed(1) then scrub_dragging = true end
            if not input.key_down(1) then scrub_dragging = false end
            if scrub_dragging then
                local fx = (mx - bx) / bw
                local fy = (my - by) / bh
                if fx < 0 then fx = 0 elseif fx > 1 then fx = 1 end
                if fy < 0 then fy = 0 elseif fy > 1 then fy = 1 end
                scrub_idx = max(0, min(n, math.floor(fx * n + 0.5)))
                scrub_pitch = (0.5 - fy) * 30
            end
        else
            scrub_dragging = false
        end

        local col_line = scrub_active and color(140, 255, 170, 150) or color(105, 175, 255, 150)
        local col_dot = scrub_active and color(140, 255, 170, 255) or color(105, 175, 255, 255)
        local cx = (scrub_idx > 0) and (bx + (scrub_idx / n) * bw) or bx
        local cy = by + (0.5 - scrub_pitch / 30) * bh
        render.rect_filled(cx - 1, by, 2, bh, col_line, 0)
        render.rect_filled(bx, cy - 1, bw, 2, col_line, 0)
        render.circle(cx, cy, 5, col_dot, 16, 2)
        render.circle_filled(cx, cy, 2, col_dot, 10)
        text_y = by + bh + 6
    end

    -- 逐行绘制调试文本
    for i = 1, #lines do
        local ln = lines[i]
        render.text(px + 8, text_y + (i - 1) * LINE_H, ln.c, ln.t, nil, 13)
    end
end

events.on("paint", function()
    local t = now()
    if t - last_target_refresh > 0.8 then
        last_target_refresh = t
        pcall(refresh_a_target_list)
    end
    local ok, err = pcall(draw_search_paint)
    if not ok and not paint_error_reported then
        paint_error_reported = true
        log("轨迹 / 进度显示错误：" .. tostring(err))
    end
end, "astral_auto_create_paint")

events.on("player_hurt", function(ev)
    if not running or current == nil or current.id == nil or current.finishing then return end
    local bot = find_target()
    local victim = event_pawn(ev, "userid")
    if bot == nil or victim == nil or addr(victim) ~= addr(bot) then return end
    local attacker = event_pawn(ev, "attacker")
    local me = entity.local_pawn()
    if attacker ~= nil and me ~= nil and addr(attacker) ~= addr(me) then return end
    local weapon = tostring(event_value(ev, "get_string", "weapon") or ""):lower()
    local damage = tonumber(event_value(ev, "get_int", "dmg_health")) or 0
    if weapon_name() == "weapon_hegrenade" and (weapon == "hegrenade" or weapon == "weapon_hegrenade") then
        current.damage = current.damage + max(0, damage)
    elseif weapon_name() == "weapon_molotov" and damage > 0
        and (weapon:find("inferno", 1, true) or weapon:find("molotov", 1, true) or weapon:find("incendiary", 1, true)) then
        current.bot_burning = true
    end
end, "astral_auto_create_hurt")

events.on("inferno_startburn", function(ev)
    if not running or current == nil or current.id == nil or current.finishing then return end
    local owner = event_pawn(ev, "userid")
    local me = entity.local_pawn()
    if owner ~= nil and me ~= nil and addr(owner) ~= addr(me) then return end
    local x = tonumber(event_value(ev, "get_float", "x"))
    local y = tonumber(event_value(ev, "get_float", "y"))
    local z = tonumber(event_value(ev, "get_float", "z"))
    if x == nil or y == nil or z == nil then return end
    local p = vector(x, y, z)
    local dx, dy, dz = x-target_lock.position.x, y-target_lock.position.y, z-target_lock.position.z
    if sqrt(dx*dx+dy*dy) <= 128 and abs(dz) <= 96 then
        current.fire_event_near, current.fire_position = true, p
    end
end, "astral_auto_create_inferno")

events.on("round_end", function()
    if running then stop_run("回合结束：已停止并清理，请确认 A/B 后重新开始") end
end, "astral_auto_create_round")
events.on("level_shutdown", function()
    if running then stop_run("地图卸载：已清理") end
end, "astral_auto_create_level")
events.on("unload", function()
    if running then stop_run("脚本卸载：已清理") end
end, "astral_auto_create_unload")
if _G.AstralMisc_prop_enabled ~= nil then
    _G.AstralMisc_prop_enabled:callback(function()
        if not _G.AstralMisc_prop_enabled:get() and running then stop_run("道具助手已关闭：自动创建已清理") end
    end)
end
update_lock_labels()
]====]
    local fn, cerr = loadstring(auto_src, "helper_silent_auto_create")
    if fn == nil then
        print("[helper_silent] 道具寻点 编译失败: " .. tostring(cerr))
    else
        if type(setfenv) == "function" then
            setfenv(fn, setmetatable({ G = AUTO_GROUP, API = HelperAuto, AUTO_TAB = AUTO_TAB }, { __index = _G }))
        end
        local ok, rerr = pcall(fn)
        if not ok then print("[helper_silent] 道具寻点 加载失败: " .. tostring(rerr)) end
    end
end