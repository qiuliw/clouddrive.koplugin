-- SPDX-License-Identifier: AGPL-3.0-or-later
local BB = require("ffi/blitbuffer")
local Button = require("ui/widget/button")
local Center = require("ui/widget/container/centercontainer")
local Device = require("device")
local FocusManager = require("ui/widget/focusmanager")
local Font = require("ui/font")
local Frame = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local Horizontal = require("ui/widget/horizontalgroup")
local HGap = require("ui/widget/horizontalspan")
local Icon = require("ui/widget/iconwidget")
local Line = require("ui/widget/linewidget")
local Screen = Device.screen
local Text = require("ui/widget/textwidget")
local TitleBar = require("ui/widget/titlebar")
local UI = require("ui/uimanager")
local Vertical = require("ui/widget/verticalgroup")
local VGap = require("ui/widget/verticalspan")
local Actions = require("clouddrive_accounts")
local T = require("clouddrive_i18n")
local floor, min, max = math.floor, math.min, math.max

local Page = FocusManager:extend{ name = "clouddrive_home", covers_fullscreen = true }
for name, method in pairs(Actions) do Page[name] = method end

local function center(w, h, content)
    return Center:new{ dimen = Geom:new{ w = w, h = h }, content }
end

local function label(str, size, bold, width)
    return Text:new{
        text = str, face = Font:getFace("cfont", size), bold = bold, padding = 0,
        max_width = width, fgcolor = bold and BB.COLOR_BLACK or BB.COLOR_GRAY_5,
    }
end

function Page:tile(slot, w, h, scale)
    local border = max(1, floor(1.3 * scale))
    local spacing = max(2, floor(9 * scale))
    local name = label(slot.name, 17, true, w - 2*spacing)
    local iconSize = max(8, min(floor(30*scale), h - name:getSize().h - 3*spacing))
    local stack = Vertical:new{
        align = "center",
        Icon:new{file=self.icon_dir.."/"..slot.id..".svg", width=iconSize, height=iconSize},
        VGap:new{width=spacing},
        name,
    }
    -- Keep KOReader's own hit testing, tap feedback, hold action and D-pad focus.
    local button = Button:new{
        text = slot.name, width = w, height = h-2*border, padding = 0, bordersize = border,
        radius = floor(10*scale), show_parent = self,
        callback = function() self:selectSlot(slot) end,
        hold_callback = function() self:holdSlot(slot) end,
    }
    button.label_container[1] = stack
    return button
end

function Page:init()
    self:build()
    if Device:hasKeys() then self.key_events.Close = {{Device.input.group.Back}} end
    self:refocusWidget()
end

function Page:build()
    if self[1] then self[1]:free() end
    self.slots = self:getSlots()
    local w, h = Screen:getWidth(), Screen:getHeight()
    local scale = min(w, h) / 600
    local function px(x) return max(1, floor(scale*x + 0.5)) end
    self.dimen = Geom:new{ w = w, h = h }
    local title = TitleBar:new{
        width = w, title = T("云盘"), fullscreen = true, with_bottom_line = true,
        title_top_padding = Screen:scaleBySize(6), button_padding = Screen:scaleBySize(5),
        left_icon_size_ratio = 1, right_icon_size_ratio = 1,
        left_icon = "plus", left_icon_tap_callback = function() self:bindAccounts() end,
        close_callback = function() self:onClose() end, show_parent = self,
    }
    local fw = floor(w/2)
    local manage = Button:new{
        text = T("账号管理  (%d)", self:accountCount()),
        bordersize = 0, width = fw, height = px(56), padding = 0,
        text_font_size = 18, text_font_bold = false, show_parent = self,
        callback = function() self:manage() end,
    }
    local downloads = Button:new{
        text = T("下载目录"), bordersize = 0, width = w-fw, height = px(56), padding = 0,
        text_font_size = 18, text_font_bold = false, show_parent = self,
        callback = function() self:openLibrary() end,
    }
    local bottom = Horizontal:new{manage, downloads}
    local area = h - title:getSize().h - bottom:getSize().h - px(1)
    local cols = w > h and 3 or 2
    local rows = 6/cols
    local horizontalGap = px(32)
    local verticalGap = px(21)
    local cw = min(px(141), floor((w-2*horizontalGap-(cols-1)*horizontalGap)/cols))
    local ch = min(px(97), floor((area-(rows+1)*verticalGap)/rows))
    local grid = Vertical:new{align = "center"}
    self.layout = {}
    for r = 1, rows do
        if r > 1 then table.insert(grid, VGap:new{width=verticalGap}) end
        local line = Horizontal:new{}
        self.layout[r] = {}
        for c = 1, cols do
            if c > 1 then table.insert(line, HGap:new{width=horizontalGap}) end
            local slot = self.slots[(r-1)*cols + c]
            local button = self:tile(slot, cw, ch, scale)
            self.layout[r][c] = button
            table.insert(line, button)
        end
        table.insert(grid, line)
    end
    self.layout[rows+1] = {manage, downloads}
    self[1] = Frame:new{
        background = BB.COLOR_WHITE, bordersize = 0, padding = 0,
        Vertical:new{
            align = "center", title, center(w, area, grid),
            Line:new{dimen = Geom:new{ w = w, h = px(1) }, background = BB.COLOR_DARK_GRAY},
            bottom,
        },
    }
end

function Page:refresh()
    self.selected = {x=1, y=1}
    self:build()
    self:refocusWidget()
    UI:setDirty(self, "ui")
end

function Page:onScreenResize()
    self:refresh()
    return false
end

function Page:onCloseWidget()
    self.session = nil
end

function Page:onClose()
    UI:close(self, "ui")
    return true
end

return Page
