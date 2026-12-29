-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Shared adapter for direct, read-only browsing. Authentication stays with the
-- individual client. The only files Lua reads are a login image, list and book.
local UI = require("ui/uimanager")
local Buttons = require("ui/widget/buttondialog")
local Confirm = require("ui/widget/confirmbox")
local Info = require("ui/widget/infomessage")
local Network = require("ui/network/manager")
local Registry = require("document/documentregistry")
local Job = require("clouddrive_process")
local JSON = require("json")
local util = require("util")
local lfs = require("libs/libkoreader-lfs")
local Drive = {connected=Job.connected,supported=Job.supported}

local function message(text) UI:show(Info:new{text=text}) end
local function safeName(s)
    return type(s)=="string" and s~="" and s~="." and s~=".." and not s:find("[/\\%c]")
end
local function parse(job, path, folders, displayPath)
    local file=io.open(job.dir.."/list.json","rb")
    if not file then return end
    local data=file:read(16777217)
    file:close()
    if not data or #data>16777216 then return end
    local ok,entries=pcall(JSON.decode,data)
    if not ok or type(entries)~="table" then return end
    local result={}
    for _,v in ipairs(entries) do
        local name=type(v)=="table" and v.name
        if safeName(name) then
            local remotePath=(displayPath or path):gsub("/+$","").."/"..name
            local id=type(v.id)=="string" and v.id:match("^[%w_-]+$")
            local url=id and "/"..id or remotePath
            local downloadKey=remotePath
            if id and v.duplicate then downloadKey=remotePath.."\31"..id end
            if v.dir then
                if folders then table.insert(result,{is_folder=true,text=name.."/",url=url,
                    clouddrive_display_path=remotePath}) end
            elseif G_reader_settings:isTrue("show_unsupported") or Registry:hasProvider(name) then
                local size=tonumber(v.size) or 0
                table.insert(result,{is_file=true,text=name,url=url,filesize=size,
                    clouddrive_download_key=downloadKey,
                    modification=tonumber(v.mtime),suffix=util.getFileNameSuffix(name),
                    mandatory=util.getFriendlySize(size)})
            end
        end
    end
    return result
end
local function list(page,slot,path,folders,displayPath)
    local job=Job.start(page,slot.id,"list",path=="" and "/" or path)
    if not job then return nil,1 end
    local code=job:wait(45)
    local result=code==0 and parse(job,path,folders,displayPath) or nil
    local account
    if result and path=="" then
        local profile=io.open(job.dir.."/account.json","rb")
        if profile then
            local raw=profile:read(4097)
            profile:close()
            if raw and #raw<=4096 then
                local ok,value=pcall(JSON.decode,raw)
                if ok and type(value)=="table" then account=value end
            end
        end
    end
    job:finish()
    return result,code,account
end
local function commit(src,dest)
    local size=lfs.attributes(src,"size")
    if not size or size==0 then return end
    if os.rename(src,dest) then return 200 end
    -- On another volume copy to a temporary sibling before replacing an old book.
    local tmp=dest..".part-"..require("random").uuid()
    if not require("ffi/util").copyFile(src,tmp) and lfs.attributes(tmp,"size")==size
        and os.rename(tmp,dest) then return 200 end
    os.remove(tmp)
end
local function session(page,slot,first,account)
    local provider={name=slot.name,type="clouddrive_"..slot.id}
    function provider.run(callback)
        if not Network:willRerunWhenConnected(function() provider.run(callback) end) then return callback() end
    end
    local displayPaths={}
    if slot.id=="google" then
        function provider.displayPath(path)
            return displayPaths[path] or path
        end
    end
    function provider.listFolder(path,folders)
        local entries,code
        if first and path=="" and folders then
            entries,first=first,nil
        else
            entries,code=list(page,slot,path,folders,displayPaths[path])
        end
        if provider.displayPath and entries then
            for _,item in ipairs(entries) do
                if item.is_folder then displayPaths[item.url]=item.clouddrive_display_path end
            end
        end
        return entries,code
    end
    function provider.downloadFile(url,dest,progress)
        local job=Job.start(page,slot.id,"get",url)
        if not job then return end
        local code=job:wait(1800,progress)
        local result
        if code==0 then result=commit(job.dir.."/book.part",dest) end
        job:finish()
        return result
    end
    function provider.startDownload(url)
        local job=Job.start(page,slot.id,"get",url)
        if job then job.source=job.dir.."/book.part" end
        return job
    end
    if slot.id=="baidu" then
        function provider.uploadFile(directory,file,_,_,progress)
            local job=Job.start(page,slot.id,"put",directory=="" and "/" or directory,file)
            if not job then return end
            local result=job:wait(1800,progress)
            job:finish()
            if result==0 then return 200 end
            if result==13 then return 409 end
        end
    end
    return {id=slot.id,provider=provider,server={type=provider.type,name=slot.name,url="",address=slot.name,
        clouddrive_account=account}}
end

local function unavailable()
    message("无法启动网盘组件。请确认使用 Apple 芯片 Mac，并完整安装了插件。")
end
local function canAuthorize(slot)
    if not require("clouddrive_library").hasDownloads("clouddrive_"..slot.id) then return true end
    message("这个网盘还有下载任务。请等待完成，或长按正在下载的文件取消。")
    return false
end
local function retry(page,slot,text)
    UI:show(Confirm:new{text=text,ok_text=slot.id=="baidu" and "重新扫码" or "重新授权",
        ok_callback=function() Drive.login(page,slot) end})
end
function Drive.open(page,slot)
    if not Job.supported(page,slot.id) then return unavailable() end
    if Network:willRerunWhenConnected(function() Drive.open(page,slot) end) then return end
    local busy=Info:new{text="正在读取"..slot.name.."…"}
    UI:show(busy)
    UI:forceRePaint()
    local first,code,account=list(page,slot,"",true)
    UI:close(busy)
    if not first then
        if code==1 then return unavailable() end
        return retry(page,slot,code==4 and "登录状态失效，请重新登录。"
            or "无法读取"..slot.name.."。请检查网络，或重新授权。")
    end
    page.session=session(page,slot,first,account)
    page:refresh()
    page:openAccount(0)
end
local function chooseConfig(onConfirm)
    local directory=require("apps/filemanager/filemanagerutil").getHomeFolder()
    local localConfig=os.getenv("HOME")
    if localConfig then
        localConfig=localConfig.."/.config/rclone"
        if lfs.attributes(localConfig,"mode")=="directory" then directory=localConfig end
    end
    UI:show(require("ui/widget/pathchooser"):new{
        title="选择已授权的 rclone 配置",
        select_file=true,select_directory=false,path=directory,
        file_filter=function(name) return name:lower():match("%.conf$") end,
        onConfirm=onConfirm,
    })
end

function Drive.importProfile(page,slot)
    if not canAuthorize(slot) then return end
    if not Job.supported(page,slot.id) then return unavailable() end
    chooseConfig(function(file)
        local job=Job.start(page,slot.id,"read_profiles",file)
        if not job then return unavailable() end
        local code=job:wait(10)
        local handle=code==0 and io.open(job.dir.."/profiles.json","rb")
        local raw
        if handle then raw=handle:read(1048577) handle:close() end
        job:finish()
        local ok,names=pcall(JSON.decode,raw or "")
        if not ok or type(names)~="table" or #names==0 then
            return message("配置中找不到已授权的 "..slot.name.."。请选择未加密的 rclone 配置。")
        end
        local function import(name)
            local transfer=Job.start(page,slot.id,"import",file,name)
            if not transfer then return unavailable() end
            local result=transfer:wait(10)
            transfer:finish()
            if result~=0 then return message("无法导入此授权配置。") end
            page:refresh()
            return Drive.open(page,slot)
        end
        if #names==1 then return import(names[1]) end
        local menu
        local items={}
        for _,name in ipairs(names) do
            table.insert(items,{text=name,callback=function() UI:close(menu) import(name) end})
        end
        menu=require("ui/widget/menu"):new{title=slot.name.." · 选择账号",item_table=items,is_popout=false}
        UI:show(menu)
    end)
end

local function chooseGoogleClient(page,slot)
    local directory=require("apps/filemanager/filemanagerutil").getHomeFolder()
    UI:show(require("ui/widget/pathchooser"):new{
        title="Google Drive · 选择桌面 OAuth 客户端 JSON",
        select_file=true,select_directory=false,path=directory,
        file_filter=function(name) return name:lower():match("%.json$") end,
        onConfirm=function(file) Drive.login(page,slot,file) end,
    })
end

function Drive.importGoogle(page,slot)
    if not canAuthorize(slot) then return end
    if not Job.supported(page,slot.id) then return unavailable() end
    local directory=require("apps/filemanager/filemanagerutil").getHomeFolder()
    local home=os.getenv("HOME")
    if home and lfs.attributes(home.."/.config/gcloud","mode")=="directory" then
        directory=home.."/.config/gcloud"
    end
    UI:show(require("ui/widget/pathchooser"):new{
        title="Google Drive · 选择授权 JSON",
        select_file=true,select_directory=false,path=directory,
        file_filter=function(name) return name:lower():match("%.json$") end,
        onConfirm=function(file)
            local job=Job.start(page,slot.id,"import_google",file)
            if not job then return unavailable() end
            local working=Info:new{text="正在验证 Google Drive 授权…"}
            UI:show(working)
            UI:forceRePaint()
            local code=job:wait(40)
            job:finish()
            UI:close(working)
            if code==0 then
                page:refresh()
                return Drive.open(page,slot)
            end
            if code==12 then return message("请选择已完成 Google 授权的 authorized_user JSON，例如 application_default_credentials.json。OAuth 客户端配置 JSON 需要先完成授权。") end
            if code==4 then return message("Google 授权无效，或缺少 Google Drive 文件读取权限。") end
            return message("无法验证 Google Drive 授权。请检查网络与本机目录权限。")
        end,
    })
end

local function chooseMicrosoftApp(page,slot)
    local dialog
    local function submit()
        local id=util.trim(dialog:getInputText())
        if #id~=36 or not id:match("^[%da-fA-F%-]+$") then
            return message("请输入 Microsoft Entra 应用的客户端 ID。")
        end
        UI:close(dialog)
        Drive.login(page,slot,id)
    end
    dialog=require("ui/widget/inputdialog"):new{
        title="OneDrive · 应用客户端 ID",
        description="使用已在 Microsoft Entra 注册的桌面应用，回调地址为 https://login.microsoftonline.com/common/oauth2/nativeclient。",
        input_hint="应用（客户端）ID",
        buttons={
            {{text="导入已授权配置",callback=function() UI:close(dialog) Drive.importProfile(page,slot) end}},
            {{text="取消",id="close",callback=function() UI:close(dialog) end},
             {text="继续",is_enter_default=true,callback=submit}},
        },
    }
    UI:show(dialog)
    dialog:onShowKeyboard()
end

function Drive.login(page,slot,clientID)
    if not canAuthorize(slot) then return end
    if slot.id=="onedrive" and not clientID then return chooseMicrosoftApp(page,slot) end
    if not Job.supported(page,slot.id) then return unavailable() end
    if slot.id=="google" and not clientID and not Job.connected(slot.id) then
        return chooseGoogleClient(page,slot)
    end
    if Network:willRerunWhenConnected(function() Drive.login(page,slot,clientID) end) then return end
    local job=Job.start(page,slot.id,"login",clientID)
    if not job then return unavailable() end
    UI:show(require("clouddrive_login"):new{slot=slot,job=job,owner=page,complete=function(code)
        page:refresh()
        if code==0 and Job.connected(slot.id) then return Drive.open(page,slot) end
        local text=slot.id=="baidu" and "二维码已过期、取消或无法连接百度。请检查网络后重试。"
            or "未完成"..slot.name.."授权。请检查网络后重试。"
        if slot.id=="google" and code==12 then
            if not clientID then return chooseGoogleClient(page,slot) end
            return UI:show(Confirm:new{text="请选择 Google Cloud 中下载的「桌面应用」OAuth 客户端 JSON。",
                ok_text="重新选择",ok_callback=function() chooseGoogleClient(page,slot) end})
        end
        if slot.id=="onedrive" then
            text="未完成 OneDrive 授权。请检查 Microsoft Entra 的客户端 ID 和桌面回调地址。"
            if code==10 then text="请在 KOReader 主窗口打开 OneDrive 授权面板。" end
        end
        if slot.id=="dropbox" and code==3 then text="Dropbox 授权未完成或授权码已过期，请重新扫码。" end
        if slot.id=="nutstore" then
            text="坚果云登录未完成。请检查网络和坚果云登录面板。"
            if code==10 then text="请在 KOReader 主窗口打开坚果云登录。此功能需要 macOS 14 或更新版本。" end
            if code==11 then text="坚果云返回了无法识别的账号数据，请稍后重试。" end
            if code==7 then return end
        end
        if code==2 then text="无法在本机安全保存登录状态，请检查数据目录权限和可用空间。" end
        retry(page,slot,text)
    end})
end
function Drive.manage(page,slot)
    local dialog
    local rows={}
    local function add(text,fn)
        table.insert(rows,{{text=text,callback=function() UI:close(dialog) fn() end}})
    end
    if slot.id=="google" then
        add("在 Google 网页授权",function() Drive.login(page,slot) end)
        if Job.connected(slot.id) then
            add("更换 Google OAuth 客户端",function() chooseGoogleClient(page,slot) end)
        end
        add("导入 Google Drive 授权",function() Drive.importGoogle(page,slot) end)
    else
        local loginLabel=(slot.id=="baidu" or slot.id=="dropbox") and "扫码授权" or "重新授权"
        add(loginLabel,function() Drive.login(page,slot) end)
        if slot.id=="onedrive" then
            add("导入已授权配置",function() Drive.importProfile(page,slot) end)
        end
    end
    if Job.connected(slot.id) then
        add("退出本机登录",function()
            if not canAuthorize(slot) then return end
            UI:show(Confirm:new{text="清除这台设备上的"..slot.name.."登录状态？已下载的文件会保留。",
                ok_text="退出登录",ok_callback=function()
                    local job=Job.start(page,slot.id,"logout")
                    if not job then return unavailable() end
                    local code=job:wait(12)
                    job:finish()
                    page.session=nil
                    page:refresh()
                    if code~=0 then message("无法清除登录状态，请关闭网盘窗口后重试。") end
                end})
        end)
    end
    dialog=Buttons:new{title=slot.name,title_align="center",width_factor=0.82,buttons=rows}
    UI:show(dialog)
end
return Drive
