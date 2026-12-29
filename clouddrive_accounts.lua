-- SPDX-License-Identifier: AGPL-3.0-or-later
local Connections = require("clouddrive_connections")
local CloudStorage = dofile(Connections.nativeDir.."/cloudstorage.lua")
local UI = require("ui/uimanager")
local Info = require("ui/widget/infomessage")
local Confirm = require("ui/widget/confirmbox")
local MultiInput = require("ui/widget/multiinputdialog")
local Screen = require("device").screen
local Library = require("clouddrive_library")
local Drive = require("clouddrive_providers")
local Buttons = require("ui/widget/buttondialog")
local T = require("clouddrive_i18n")
local Actions = {}
local drives = {
    {"dropbox", "Dropbox"},
    {"google", "Google Drive"},
    {"baidu", "百度网盘"},
    {"onedrive", "OneDrive"},
    {"nutstore", "坚果云"},
    {"webdav", "WebDAV"},
}

local function message(text) UI:show(Info:new{ text=text }) end
function Actions:getSlots()
    local slots = {}
    for _, row in ipairs(drives) do
        local id = row[1]
        local slot = { id=id, name=T(row[2]), accounts={}, direct=(id~="webdav" and id~="nutstore") }
        if slot.direct then slot.connected=Drive.connected(id) end
        if not slot.direct then
            for i,server in ipairs(self.manager.servers) do
                local isNut = server.clouddrive_slot=="nutstore"
                if server.type=="webdav" and ((id=="nutstore" and isNut) or (id=="webdav" and not isNut)) then
                    table.insert(slot.accounts,i)
                end
            end
            slot.provider=self.manager.providers.webdav
        end
        table.insert(slots,slot)
    end
    return slots
end

function Actions:openLibrary()
    local root=Library.root()
    if not root then
        return Library.promptHomeFolder(function() self:openLibrary() end)
    end
    local host=self.manager.ui
    self:onClose()
    if host.file_chooser then return host.file_chooser:changeToPath(root) end
    if host.document then
        if host.onClose then host:onClose() end
        local FileManager=require("apps/filemanager/filemanager")
        if FileManager.instance then return FileManager.instance.file_chooser:changeToPath(root) end
        return FileManager:showFiles(root)
    end
end

function Actions:browser(single, session)
    local m = self.manager
    if session then
        local preferences=G_reader_settings:readSetting("clouddrive_sort",{})[session.server.type]
        if preferences then
            session.server.collate=preferences.collate
            session.server.clouddrive_descending=preferences.descending
        end
    end
    local native
    native = CloudStorage:new{
        title = m.title, subtitle = "", settings = m.settings, _manager = m,
        servers = session and {session.server} or m.servers,
        providers = session and {[session.provider.type]=session.provider} or m.providers,
        close_callback = function()
            if native.choose_folder_callback then
                native:init(true)
                UI:show(native)
            elseif next(native.paths) then
                self:onClose() -- also covers "read now" after a download
            else
                self:refresh()
            end
        end,
    }
    require("clouddrive_views").attach(native,self.icon_dir)
    local nativeSort=native.sortItemTable
    local function reverse(items,first,last)
        while first<last do
            items[first],items[last]=items[last],items[first]
            first,last=first+1,last-1
        end
    end
    native.sortItemTable=function(browser,items,url)
        nativeSort(browser,items,url)
        local server=browser.servers[browser.server_idx]
        if not server or browser.choose_folder_callback or server.clouddrive_descending==nil then return end
        items=items or browser.item_table
        local firstFile=1
        while items[firstFile] and items[firstFile].is_folder do firstFile=firstFile+1 end
        if server.clouddrive_descending then reverse(items,1,firstFile-1) end
        -- The native file sorter starts newest-first for modification time.
        if server.clouddrive_descending~=(browser.collate=="date") then
            reverse(items,firstFile,#items)
        end
    end
    native.directoryPath=function(browser,url)
        local server=browser.servers[browser.server_idx]
        if browser.provider.displayPath then url=browser.provider.displayPath(url) end
        return Library.accountLabel(server).."/"..url:gsub("^/+","")
    end
    local nativeSwitch=native.switchItemTable
    native.switchItemTable=function(browser,title,items,selected,match,subtitle,...)
        if items then Library.decorate(browser,items) end
        local server=browser.server_idx and browser.servers[browser.server_idx]
        if server and #browser.paths>0 then
            if title and server.type=="webdav" then
                title = server.clouddrive_slot=="nutstore" and T("坚果云") or "WebDAV"
            end
            if subtitle then
                local paths=browser.paths
                local current=paths[#paths]
                -- The stock browser appends the target once its listing succeeds.
                -- A jump to an ancestor should leave only that branch in history.
                for index=1,#paths-1 do
                    if paths[index]==current then
                        for later=#paths,index+1,-1 do paths[later]=nil end
                        break
                    end
                end
                subtitle=browser:directoryPath(subtitle)
            end
        end
        return nativeSwitch(browser,title,items,selected,match,subtitle,...)
    end
    native.showFileDownloadDialog=function(browser,item)
        return Library.download(self,browser,item)
    end
    native.showFileUploadDialog=function(browser,url)
        -- Reuse the native picker and upload flow with CloudDrive's own upload history.
        local uploadManager=setmetatable({ui={folder_shortcuts={updateShortcut=function() end}}},
            {__newindex=m})
        local uploadView=setmetatable({_manager=uploadManager,
            openCloudServer=function(_,remote) browser:openCloudServer(remote) end},
            {__index=browser})
        return CloudStorage.showFileUploadDialog(uploadView,url)
    end
    native.clouddrive_download_view=true
    local nativeHold=native.onMenuHold
    native.onMenuHold=function(browser,item)
        if not Library.cancel(item) then return nativeHold(browser,item) end
        return true
    end
    native.showSelectedFilesDownloadDialog=function(browser)
        if not Library.root() then
            return Library.promptHomeFolder(function() browser:showSelectedFilesDownloadDialog() end)
        end
        for _,item in ipairs(browser.item_table) do
            if item.is_file and browser.remote_selected_files[item.url] then
                Library.download(self,browser,item,true)
            end
        end
        Library.decorate(browser,browser.item_table)
        browser:toggleSelectMode()
    end
    for _, provider in pairs(native.providers) do provider.base = native end
    if session then
        -- Even after a connection failure never expose the temporary row to the
        -- persistent server editor, default-server action or synchronization.
        local function dismiss() native:init(true) end
        native.showPlusRootDialog = dismiss
        native.showServerDialog = dismiss
    end
    if single then
        -- The native "back to server list" action and the up arrow both re-init the root.
        local base_init = native.init
        native.init = function(browser, at_root)
            if not at_root then return base_init(browser, at_root) end
            UI:close(browser, "ui")
            self:refresh()
        end
    end
    return native
end

function Actions:accountCount()
    local count=#self.manager.servers
    for _,slot in ipairs(self.slots) do if slot.connected then count=count+1 end end
    return count
end

function Actions:bindAccounts()
    local dialog
    local rows={}
    local function add(label,callback)
        table.insert(rows,{{text=label,callback=function() UI:close(dialog) callback() end}})
    end
    for _,slot in ipairs(self.slots) do
        if slot.id=="webdav" and slot.provider then
            add("WebDAV",function() self:addSlot(slot) end)
        elseif slot.direct and not slot.connected then
            add(slot.name,function() self:addSlot(slot) end)
        end
    end
    if #rows==0 then return message(T("当前没有可添加的连接。")) end
    dialog=Buttons:new{title=T("绑定账号"),title_align="center",width_factor=0.82,buttons=rows}
    UI:show(dialog)
end

function Actions:manage(onlyWebDAV)
    local dialog
    local rows={}
    if not onlyWebDAV then
        for _,slot in ipairs(self.slots) do
            if slot.direct and slot.connected then
                table.insert(rows,{{text=slot.name,callback=function()
                    UI:close(dialog)
                    Drive.manage(self,slot)
                end}})
            end
        end
    end
    for i,account in ipairs(self.manager.servers) do
        local isNut = account.clouddrive_slot=="nutstore"
        if not onlyWebDAV or (onlyWebDAV=="nutstore" and isNut) or (onlyWebDAV==true and not isNut) then
            local prefix = isNut and (T("坚果云").." · ") or "WebDAV · "
            table.insert(rows,{{text=prefix..account.name,callback=function()
                UI:close(dialog)
                self:manageWebDAV(i)
            end}})
        end
    end
    if #rows==0 then return message(T("暂无已绑定的账号。")) end
    local heading = onlyWebDAV=="nutstore" and T("坚果云") or (onlyWebDAV and "WebDAV" or T("账号管理"))
    dialog=Buttons:new{title=heading,
        title_align="center",width_factor=0.82,buttons=rows}
    UI:show(dialog)
end

function Actions:manageWebDAV(index)
    local account=self.manager.servers[index]
    local dialog
    dialog=Buttons:new{title=account.name,title_align="center",width_factor=0.82,buttons={
        {{text=T("编辑连接"),callback=function()
            UI:close(dialog)
            if account.clouddrive_slot=="nutstore" then
                self:editNutstore(index)
            else
                self:editWebDAV(index)
            end
        end}},
        {{text=T("移除连接"),callback=function()
            UI:close(dialog)
            UI:show(Confirm:new{text=T("移除连接「%s」？",account.name),
                ok_text=T("移除"),ok_callback=function()
                    table.remove(self.manager.servers,index)
                    self.manager:flush()
                    self:refresh()
                end})
        end}},
    }}
    UI:show(dialog)
end

function Actions:editWebDAV(index)
    local account=self.manager.servers[index] or {type="webdav"}
    local dialog
    local function save()
        local fields=dialog:getFields()
        local address=fields[2]:match("^%s*(.-)%s*$")
        if not address:match("^https?://[^/%s]+") then
            return message(T("请输入以 https:// 或 http:// 开头的 WebDAV 地址。"))
        end
        local name=fields[1]:match("^%s*(.-)%s*$")
        account.name=name~="" and name or address:match("^https?://([^/]+)")
        account.address,account.username,account.password=address,fields[3],fields[4]
        local folder=fields[5]:gsub("^/*",""):gsub("/*$","")
        account.url=folder=="" and "" or "/"..folder
        UI:close(dialog)
        if not index then return self:saveAccount(account) end
        self.manager:flush()
        self:refresh()
    end
    dialog=MultiInput:new{title=index and T("编辑 WebDAV") or "WebDAV",
        width=math.floor(math.min(Screen:getWidth(),Screen:getHeight())*0.82),
        fields={
            {text=account.name,hint=T("连接名称")},
            {text=account.address,hint=T("WebDAV 地址")},
            {text=account.username,hint=T("用户名")},
            {text=account.password,hint=T("密码"),text_type="password"},
            {text=account.url,hint=T("起始目录（可选）")},
        },
        buttons={{{text=T("取消"),id="close",callback=function() UI:close(dialog) end},
            {text=T("保存"),callback=save}}},
    }
    UI:show(dialog)
    dialog:onShowKeyboard()
end

function Actions:editNutstore(index)
    local account=self.manager.servers[index] or {
        type="webdav",
        clouddrive_slot="nutstore",
        address="https://dav.jianguoyun.com/dav/",
    }
    local dialog
    local function save()
        local fields=dialog:getFields()
        local user=fields[1]:match("^%s*(.-)%s*$")
        local pass=fields[2]
        if user=="" or pass=="" then
            return message(T("请填写坚果云邮箱与应用密码。"))
        end
        account.address="https://dav.jianguoyun.com/dav/"
        account.clouddrive_slot="nutstore"
        account.name=user
        account.username,account.password=user,pass
        local folder=fields[3]:gsub("^/*",""):gsub("/*$","")
        account.url=folder=="" and "" or "/"..folder
        UI:close(dialog)
        if not index then return self:saveAccount(account) end
        self.manager:flush()
        self:refresh()
    end
    dialog=MultiInput:new{title=index and T("编辑坚果云") or T("坚果云"),
        width=math.floor(math.min(Screen:getWidth(),Screen:getHeight())*0.82),
        fields={
            {text=account.username,hint=T("坚果云邮箱")},
            {text=account.password,hint=T("应用密码（网页端安全选项生成）"),text_type="password"},
            {text=account.url,hint=T("起始目录（可选）")},
        },
        buttons={{{text=T("取消"),id="close",callback=function() UI:close(dialog) end},
            {text=T("保存"),callback=save}}},
    }
    UI:show(dialog)
    dialog:onShowKeyboard()
end

function Actions:openAccount(index)
    local session = index == 0 and self.session
    if index == 0 and not session then return self:refresh() end
    local native = self:browser(true, session)
    local idx = session and 1 or index
    local item = native:genItemFromServer(idx)
    item.idx = idx
    -- Native selection handles both KOReader 2026.07 and newer navigation stacks.
    UI:show(native)
    native:onMenuSelect(item)
end

function Actions:selectSlot(slot)
    if slot.direct then
        if slot.connected then return Drive.open(self,slot) end
        return Drive.login(self,slot)
    end
    if #slot.accounts == 0 then return self:addSlot(slot) end
    if #slot.accounts == 1 then return self:openAccount(slot.accounts[1]) end
    local menu
    local entries = {}
    for _, index in ipairs(slot.accounts) do
        local account = self.manager.servers[index]
        table.insert(entries, {{
            text=account.name,
            callback=function() UI:close(menu) self:openAccount(index) end,
        }})
    end
    menu=Buttons:new{title=slot.name,title_align="center",width_factor=0.82,buttons=entries}
    UI:show(menu)
end

function Actions:saveAccount(server)
    if not server or not server.type then return end
    local m = self.manager
    local order = #m.servers
    for _, v in ipairs(m.servers) do order = math.max(order, v.order or 0) end
    server.order = order+1
    table.insert(m.servers, server)
    m:flush()
    self:refresh()
end

function Actions:holdSlot(slot)
    if slot.connected or slot.id=="google" then return Drive.manage(self,slot) end
    if slot.id=="nutstore" and #slot.accounts>0 then return self:manage("nutstore") end
    if slot.id=="webdav" and #slot.accounts>0 then return self:manage(true) end
    return self:addSlot(slot)
end

function Actions:addSlot(slot)
    if slot.direct then return self:selectDirectSlot(slot) end
    if slot.provider and slot.provider.config then
        if slot.id=="nutstore" then return self:editNutstore() end
        return self:editWebDAV()
    end
    message(T("请先启用 KOReader 的 WebDAV 服务。"))
end

function Actions:selectDirectSlot(slot)
    return Drive.login(self,slot)
end

return Actions
