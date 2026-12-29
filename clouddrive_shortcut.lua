-- SPDX-License-Identifier: AGPL-3.0-or-later
local Icon = require("ui/widget/iconwidget")
local UI = require("ui/uimanager")

local Shortcut = {}
local iconName = "clouddrive.native.cloud"
local iconFile
local originalInit=Icon.init
local function iconInit(widget)
    if not widget.file and widget.icon==iconName then widget.file=iconFile end
    return originalInit(widget)
end

function Shortcut.attach(menu,file,open)
    if not menu or not menu.setUpdateItemTable then return end
    iconFile=file
    if Icon.init==originalInit then Icon.init=iconInit end
    local originalUpdate=menu.setUpdateItemTable
    local item={icon=iconName,id="clouddrive_shortcut",remember=false,
        callback=function()
            if menu.onCloseFileManagerMenu then
                menu:onCloseFileManagerMenu()
            elseif menu.onCloseReaderMenu then
                menu:onCloseReaderMenu()
            end
            UI:nextTick(open)
        end,
    }
    local function update(self,...)
        local result=originalUpdate(self,...)
        local tabs=self.tab_item_table
        if tabs then
            local position=#tabs+1
            for index,tab in ipairs(tabs) do
                if tab==item then return result end
                if tab.icon=="appbar.settings" then position=index+1 end
            end
            table.insert(tabs,position,item)
        end
        return result
    end
    menu.setUpdateItemTable=update
    menu.tab_item_table=nil
    return function()
        if menu.setUpdateItemTable==update then
            menu.setUpdateItemTable=originalUpdate
            menu.tab_item_table=nil
        end
    end
end
return Shortcut
