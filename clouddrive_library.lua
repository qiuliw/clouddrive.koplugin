-- SPDX-License-Identifier: AGPL-3.0-or-later
local ffi = require("ffi")
local ffiUtil = require("ffi/util")
local lfs = require("libs/libkoreader-lfs")
local DataStorage = require("datastorage")
local FileManagerUtil = require("apps/filemanager/filemanagerutil")
local Info = require("ui/widget/infomessage")
local Job = require("clouddrive_process")
local Registry = require("document/documentregistry")
local UI = require("ui/uimanager")
local util = require("util")
local uuid = require("random").uuid
local T = require("clouddrive_i18n")

local Library = {}
local index
local transfers,waiting,running={},{},{}
local scheduled
local maxTransfers=3
if ffi.os=="OSX" then ffi.cdef[[int renamex_np(const char *, const char *, unsigned int);]] end

local function message(text)
    UI:show(Info:new{text=text})
end

function Library.root()
    local home=G_reader_settings:readSetting("home_dir")
    if type(home)~="string" or home=="" then return end
    local root=ffiUtil.realpath(home)
    if root and lfs.attributes(root,"mode")=="directory" then return root end
end

function Library.chooseHomeFolder(onChosen)
    local start=Library.root() or FileManagerUtil.getDefaultDir() or os.getenv("HOME") or "/"
    UI:show(require("ui/widget/pathchooser"):new{
        title=T("设置下载目录"),
        select_file=false,
        select_directory=true,
        show_files=false,
        path=start,
        onConfirm=function(path)
            local resolved=type(path)=="string" and ffiUtil.realpath(path) or nil
            if not resolved or lfs.attributes(resolved,"mode")~="directory" then
                return message(T("所选目录无效。"))
            end
            G_reader_settings:saveSetting("home_dir",resolved)
            if G_reader_settings.flush then G_reader_settings:flush() end
            message(T("已设置下载目录：\n%s",resolved))
            if onChosen then onChosen(resolved) end
        end,
    })
end

function Library.promptHomeFolder(onChosen)
    UI:show(require("ui/widget/confirmbox"):new{
        text=T("尚未设置下载目录，是否现在设置？"),
        ok_text=T("设置目录"),
        ok_callback=function()
            Library.chooseHomeFolder(onChosen)
        end,
    })
end

local function indexFile()
    if not index then
        index=require("luasettings"):open(DataStorage:getSettingsDir().."/clouddrive-downloads.lua")
    end
    return index
end

local function cleanPart(name)
    if type(name)~="string" then return end
    local clean=util.trim(util.fixUtf8(name,"_"))
        :gsub('[/%c\\:*?"<>|]',"_"):gsub("^%.*",""):gsub("[%. ]+$","")
    if clean~="" and clean~="." and clean~=".." then return clean end
end

local function filename(name)
    local clean=cleanPart(name)
    if not clean then return end
    if #clean<=184 then return clean end
    local base,suffix=clean:match("^(.*)(%.[%w]+)$")
    base,suffix=base or clean,suffix or ""
    if #suffix>12 then suffix="" end
    return util.fixUtf8(base:sub(1,184-#suffix),"")..suffix
end

function Library.accountLabel(server)
    local account=type(server.clouddrive_account)=="table" and server.clouddrive_account or {}
    local label=cleanPart(account.name) or cleanPart(server.username) or cleanPart(server.name) or T("网盘")
    return util.fixUtf8(label:sub(1,120),""), account
end

local function accountKey(server)
    local _,account=Library.accountLabel(server)
    local address=(server.address or ""):gsub("^([%a][%w+.-]*://)[^/]*@", "%1"):gsub("[?#].*$","")
    -- Keep credentials out of the download index, including old inline WebDAV credentials.
    local id=(type(account.id)=="string" or type(account.id)=="number") and tostring(account.id) or nil
    if not id or id=="" then id=(server.username or "").."\31"..address.."\31"..(server.name or "") end
    return (server.type or "cloud").."\31"..id
end

local function accountDirectory(root, server)
    local label=Library.accountLabel(server)
    return (root=="/" and "" or root).."/"..label
end

local function realFile(path)
    return lfs.symlinkattributes(path,"mode")=="file"
end

local function lookup(key,dir)
    local record=indexFile():readSetting(key)
    if type(record)~="table" or not realFile(record.path or "") then return end
    if record.path:sub(1,#dir+1)~=dir.."/" or lfs.symlinkattributes(dir,"mode")~="directory" then return end
    if lfs.attributes(record.path,"size")~=record.size then return end
    return record
end

local function shareTitle(item,record,transfer)
    item.clouddrive_local=record
    item.clouddrive_transfer=not record and transfer or nil
    if not item.clouddrive_checked then
        item.clouddrive_mandatory=item.mandatory
        item.clouddrive_checked=true
    end
    item.mandatory=record and T("已下载") or (transfer and transfer.label) or item.clouddrive_mandatory
end

local function itemKey(account,item)
    return account.."\31"..(item.clouddrive_download_key or item.url)
end

function Library.decorate(browser, items)
    local root=Library.root()
    local server=browser.server_idx and browser.servers[browser.server_idx]
    if not root or not server or browser.choose_folder_callback then return end
    local dir,key=accountDirectory(root,server),accountKey(server)
    for _,item in ipairs(items or {}) do
        if item.is_file and type(item.url)=="string" then
            local entry=itemKey(key,item)
            shareTitle(item,lookup(entry,dir),transfers[dir.."\31"..entry])
        end
    end
end

local function freePath(directory,name)
    local base,suffix=name:match("^(.*)(%.[^%.]+)$")
    base,suffix=base or name,suffix or ""
    for i=1,9999 do
        local candidate=directory.."/"..(i==1 and name or base.." ("..i..")"..suffix)
        if not lfs.symlinkattributes(candidate) then return candidate end
    end
end

local function promote(source,dest)
    if ffi.os=="OSX" then
        -- RENAME_EXCL prevents a simultaneous Finder copy from being overwritten.
        if ffi.C.renamex_np(source,dest,4)==0 then return true end
        local reason=ffi.errno()
        if reason~=45 and reason~=78 and reason~=102 then return false end
    end
    return not lfs.symlinkattributes(dest) and os.rename(source,dest)
end

local function saveCover(record)
    if not Registry:hasProvider(record.path) then return end
    local render=require("ui/renderimage")
    local bookInfo=require("apps/filemanager/filemanagerbookinfo")
    local document,bitmap
    local ok=pcall(function()
        local reader=require("apps/reader/readerui")
        local provider=reader:extendProvider(record.path, Registry:getProvider(record.path))
        document=Registry:openDocument(record.path,provider)
        if not document or (document.loadDocument and not document:loadDocument(false)) then return end
        bitmap=bookInfo:getCoverImage(document)
        if not bitmap then return end
        local w,h=bitmap:getWidth(),bitmap:getHeight()
        local ratio=math.min(1,340/w,460/h)
        if ratio<1 then
            bitmap=render:scaleBlitBuffer(bitmap,math.max(1,math.floor(w*ratio)),math.max(1,math.floor(h*ratio)),true)
        end
        local folder=DataStorage:getDataDir().."/cache/clouddrive-covers"
        if lfs.symlinkattributes(folder,"mode")~="directory" and not lfs.mkdir(folder) then return end
        local file=folder.."/"..uuid()..".png"
        bitmap:writePNG(file)
        if realFile(file) and (lfs.attributes(file,"size") or 0)>0 then record.cover=file end
    end)
    if bitmap then bitmap:free() end
    if document then pcall(document.close,document) end
    return ok
end

local function redraw()
    for widget in UI:topdown_widgets_iter() do
        if widget.clouddrive_download_view then
            Library.decorate(widget,widget.item_table)
            widget:updateItems()
            break
        end
        if widget.covers_fullscreen and not widget.invisible then break end
    end
end

local function finish(task,record)
    if task.copy then task.copy:finish() end
    if task.worker then task.worker:finish() end
    os.remove(task.staging)
    if not record then
        if task.cancelled then
            transfers[task.id]=nil
        else
            task.label,task.failed=T("下载失败"),true
            task.fraction,task.indeterminate=nil,nil
        end
        return
    end
    transfers[task.id]=nil
    indexFile():saveSetting(task.key,record):flush()
    local chooser=task.page.manager.ui.file_chooser
    if chooser and (chooser.path==task.root or chooser.path==task.dir) then chooser:refreshPath() end
    UI:nextTick(function()
        saveCover(record)
        if record.cover then
            indexFile():saveSetting(task.key,record):flush()
            redraw()
        end
    end)
end

local function finishDownload(task)
    local file=freePath(task.dir,task.name)
    local size=realFile(task.staging) and lfs.attributes(task.staging,"size")
    if not file or not size or size<=0 or (task.expected and task.expected>0 and task.expected~=size)
        or not promote(task.staging,file) then
        return finish(task)
    end
    finish(task,{path=file,size=size})
end

local function advance(task)
    if task.cancelled or os.time()>task.deadline then
        finish(task)
        return true,true
    end
    local current=task.copy or task.worker
    local result=current:poll()
    if result~=nil then
        if result~=0 then
            finish(task)
        elseif current.source==task.staging or os.rename(current.source,task.staging) then
            finishDownload(task)
        else
            local source=current.source
            task.copy=Job.background(function() return not ffiUtil.copyFile(source,task.staging) end,task.staging)
            if task.copy then return false,false end
            finish(task)
        end
        return true,true
    end
    local bytes=current:progress() or 0
    local label=T("下载中")
    local previousStep=task.indeterminate
    if task.expected and task.expected>0 then
        local percent=math.min(99,math.floor(bytes*100/task.expected))
        task.fraction=percent/100
        label=label.." "..percent.."%"
    else
        task.indeterminate=(os.time()-task.started)%7
    end
    if task.label~=label or task.indeterminate~=previousStep then
        task.label=label
        return false,true
    end
end

local function schedule(delay,work)
    if scheduled then return end
    scheduled=true
    UI:scheduleIn(delay,work)
end

local function pump()
    scheduled=false
    local changed
    for i=#running,1,-1 do
        local done,updated=advance(running[i])
        if done then table.remove(running,i) end
        changed=changed or updated
    end
    while #running<maxTransfers and #waiting>0 do
        local task=table.remove(waiting,1)
        if not task.cancelled then
            local ok,worker=pcall(task.start)
            if ok then task.worker=worker end
        end
        if task.worker then
            task.label,task.started=T("下载中"),os.time()
            task.deadline=task.started+1800
            if task.expected and task.expected>0 then
                task.fraction=0
            else
                task.indeterminate=0
            end
            table.insert(running,task)
        else
            finish(task)
        end
        changed=true
    end
    if changed then redraw() end
    if #running>0 or #waiting>0 then schedule(0.35,pump) end
end

function Library.hasDownloads(provider)
    for _,task in pairs(transfers) do
        if task.provider==provider and not task.failed then return true end
    end
    return false
end

function Library.cancel(item)
    local task=item.clouddrive_transfer
    if not task or task.failed then return false end
    task.cancelled=true
    task.label=T("正在取消")
    task.fraction,task.indeterminate=nil,nil
    redraw()
    schedule(0,pump)
    return true
end

function Library.download(page,browser,item,selected)
    local root=Library.root()
    local server=browser.server_idx and browser.servers[browser.server_idx]
    local name=filename(item.text)
    if not root then
        if selected then return end
        return Library.promptHomeFolder(function() Library.download(page,browser,item,false) end)
    end
    if not server or not name or type(item.url)~="string" or not browser.provider or not browser.provider.downloadFile then return end
    local dir,key=accountDirectory(root,server),itemKey(accountKey(server),item)
    local existing=lookup(key,dir)
    if existing then
        if selected then return end
        if Registry:hasProvider(existing.path) then
            return FileManagerUtil.openFile(page.manager.ui,existing.path,function() browser:onClose() end,true)
        end
        return message(T("已下载\n%s",existing.path))
    end
    if lfs.symlinkattributes(dir,"mode")~="directory" then
        if lfs.symlinkattributes(dir) or not lfs.mkdir(dir) then
            return message(T("无法在下载目录创建网盘账号文件夹。"))
        end
    end
    local id=dir.."\31"..key
    if transfers[id] and not transfers[id].failed then return end
    local staging=dir.."/.clouddrive-"..uuid()..".part"
    local provider,url=browser.provider,item.url
    local connection={address=server.address,username=server.username,password=server.password}
    local task={id=id,key=key,dir=dir,root=root,page=page,staging=staging,name=name,provider=provider.type,
        expected=tonumber(item.filesize),label=T("排队中"),start=function()
            if provider.startDownload then return provider.startDownload(url) end
            return Job.background(function()
                provider.base=connection
                return tonumber(provider.downloadFile(url,staging))==200
            end,staging)
        end}
    transfers[id]=task
    table.insert(waiting,task)
    if not selected then redraw() end
    schedule(0,pump)
end

return Library
