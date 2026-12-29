-- SPDX-License-Identifier: AGPL-3.0-or-later
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local UIManager = require("ui/uimanager")
local Info = require("ui/widget/infomessage")
local log = require("logger")
local Plugin = WidgetContainer:extend{ name = "clouddrive", is_doc_only = false }

function Plugin:init()
    local function attach()
        if self.stopped then return end
        local root = self.path
        self.removeShortcut=require("clouddrive_shortcut").attach(self.ui.menu,root.."/icons/cloud-shortcut.svg",function()
            if not self.stopped then self:open() end
        end)
    end
    if self.ui.postInitCallback then
        table.insert(self.ui.postInitCallback, attach)
    else
        UIManager:nextTick(attach)
    end
end

function Plugin:open()
    local ok,page=pcall(function()
        local Connections=require("clouddrive_connections")
        local Grid=require("clouddrive_page")
        self.connections=self.connections or Connections.open(self.ui)
        return Grid:new{manager=self.connections,icon_dir=self.path.."/icons"}
    end)
    if ok then return UIManager:show(page) end
    log.warn("CloudDrive:",page)
    UIManager:show(Info:new{text=require("clouddrive_i18n")("无法打开网盘。请检查插件安装和 KOReader 数据目录权限。")})
end

function Plugin:onFlushSettings()
    if self.connections and self.connections.updated then self.connections:flush() end
end

function Plugin:stopPlugin()
    self.stopped = true
    if self.removeShortcut then self.removeShortcut() end
    self:onFlushSettings()
end

return Plugin
