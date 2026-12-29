-- SPDX-License-Identifier: AGPL-3.0-or-later
local BB = require("ffi/blitbuffer")
local Button = require("ui/widget/button")
local Center = require("ui/widget/container/centercontainer")
local Device = require("device")
local Focus = require("ui/widget/focusmanager")
local Font = require("ui/font")
local Frame = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local Image = require("ui/widget/imagewidget")
local Text = require("ui/widget/textwidget")
local UI = require("ui/uimanager")
local Input = require("ui/widget/inputdialog")
local Job = require("clouddrive_process")
local JSON = require("json")
local QR = require("ui/widget/qrwidget")
local Horizontal = require("ui/widget/horizontalgroup")
local HGap = require("ui/widget/horizontalspan")
local Vertical = require("ui/widget/verticalgroup")
local Gap = require("ui/widget/verticalspan")
local lfs = require("libs/libkoreader-lfs")
local T = require("clouddrive_i18n")

local Login = Focus:extend{ name="clouddrive_login", modal=true, covers_fullscreen=true }
function Login:init()
    if Device:hasKeys() then self.key_events.Close = {{Device.input.group.Back}} end
    self.deadline=os.time()+(self.slot.id=="baidu" and 200 or 330)
    self:build()
    self.tick=function()
        if self.closed then return end
        local code=self.job:poll()
        if not code and os.time()>self.deadline then code=8 end
        if code then
            UI:close(self,"ui")
            self.complete(code)
            return
        end
        if self.slot.id=="baidu" and not self.qr then
            local file=self.job.dir.."/qrcode.png"
            local size=lfs.attributes(file,"size")
            if size and size>32 and size==self.prev_size then
                self.qr=file
                self:build()
                UI:setDirty(self,"ui")
            end
            self.prev_size=size
        end
        local mode=self.slot.id
        if (mode=="dropbox" or mode=="onedrive" or mode=="google") and not self.authorization then
            local file=io.open(self.job.dir.."/auth.json","rb")
            if file then
                local raw=file:read(8193)
                file:close()
                local ok,value=pcall(JSON.decode,raw or "")
                if ok and type(value)=="table" and type(value.url)=="string" and #value.url<2000 then
                    local pattern=mode=="dropbox" and "^https://www%.dropbox%.com/oauth2/authorize%?"
                        or "^https://login%.microsoftonline%.com/common/oauth2/v2%.0/authorize%?"
                    if mode=="google" then pattern="^https://accounts%.google%.com/o/oauth2/v2/auth%?" end
                    if value.url:match(pattern) then self.authorization=value.url end
                end
                if not self.authorization then
                    UI:close(self,"ui")
                    self.complete(3)
                    return
                end
                if mode=="google" and not Device:openLink(self.authorization) then
                    UI:close(self,"ui")
                    self.complete(3)
                    return
                end
                self:build()
                UI:setDirty(self,"ui")
            end
        end
        UI:scheduleIn(0.25,self.tick)
    end
    UI:scheduleIn(0.2,self.tick)
end
function Login:enterCode()
    local dialog
    local function submit()
        local code=dialog:getInputText():match("^%s*(.-)%s*$")
        if #code==0 or #code>4096 or code:find("%s") then return end
        self.codeDialog=nil
        UI:close(dialog)
        if not self.job:submit(code) then
            UI:close(self,"ui")
            self.complete(3)
            return
        end
        self.submitted=true
        self:build()
        UI:setDirty(self,"ui")
    end
    local isOneDrive=self.slot.id=="onedrive"
    dialog=Input:new{
        title=isOneDrive and T("OneDrive 回调链接") or T("Dropbox 一次性授权码"),
        input_hint=isOneDrive and T("粘贴授权后浏览器跳转的完整链接") or T("输入手机上显示的授权码"),
        text_type=isOneDrive and "text" or "password",
        buttons={{
            {text=T("取消"),id="close",callback=function() self.codeDialog=nil UI:close(dialog) end},
            {text=T("确认"),is_enter_default=true,callback=submit},
        }}}
    self.codeDialog=dialog
    UI:show(dialog)
    dialog:onShowKeyboard()
end

function Login:build()
    if self[1] then self[1]:free() end
    local w,h=Device.screen:getWidth(),Device.screen:getHeight()
    local scale=math.min(w,h)/600
    local function px(n) return math.floor(scale*n) end
    local function label(text,size,bold)
        return Text:new{text=text, face=Font:getFace("cfont",size), bold=bold, max_width=w-px(22),
            fgcolor=bold and BB.COLOR_BLACK or BB.COLOR_GRAY_4}
    end
    local content=Vertical:new{align="center"}
    local function add(widget,space)
        if space then table.insert(content,Gap:new{width=px(space)}) end
        table.insert(content,widget)
    end
    add(label(self.slot.name,24,true))
    local baidu=self.slot.id=="baidu"
    local dropbox=self.slot.id=="dropbox"
    local onedrive=self.slot.id=="onedrive"
    local qrSize=math.min(px(290), math.floor(h*0.47))
    if self.qr then
        add(Image:new{file=self.qr,file_do_cache=false,width=qrSize,height=qrSize,scale_factor=0},20)
        add(label(T("请用百度网盘 App 扫码并确认"),19,true),14)
    elseif (dropbox or onedrive) and self.authorization and not self.submitted then
        local qr=QR:new{text=self.authorization,width=qrSize,height=qrSize}
        add(Frame:new{background=BB.COLOR_WHITE,bordersize=0,padding=px(15),qr},20)
        if dropbox then
            add(label(T("用手机扫码授权 Dropbox"),19,true),12)
            add(label(T("授权后，把手机显示的一次性授权码填回来"),15,false),8)
        else
            add(label(T("扫码或在浏览器授权 OneDrive"),19,true),12)
            add(label(T("授权后，把跳转后的完整回调链接填回来"),15,false),8)
        end
    else
        local status=T("正在准备授权…")
        if baidu then status=T("正在获取二维码…") end
        if self.slot.id=="google" and self.authorization then status=T("请在浏览器中完成 Google 授权") end
        if self.submitted then status=T("正在确认授权…") end
        add(label(status,19,true),42)
    end
    local cancel=Button:new{text=T("取消"),width=px(140),radius=px(10),show_parent=self,
        callback=function() self:onClose() end}
    if (dropbox or onedrive) and self.authorization and not self.submitted then
        local enter=Button:new{text=onedrive and T("输入回调链接") or T("输入授权码"),
            width=px(150),radius=px(10),show_parent=self,
            callback=function() self:enterCode() end}
        if onedrive and Device.canOpenLink and Device:canOpenLink() then
            local browser=Button:new{text=T("打开浏览器"),width=px(140),radius=px(10),show_parent=self,
                callback=function() Device:openLink(self.authorization) end}
            add(Horizontal:new{cancel,HGap:new{width=px(10)},browser,HGap:new{width=px(10)},enter},30)
            self.layout={{cancel,browser,enter}}
        else
            add(Horizontal:new{cancel,HGap:new{width=px(12)},enter},30)
            self.layout={{cancel,enter}}
        end
    else
        add(cancel,30)
        self.layout={{cancel}}
    end
    self.dimen=Geom:new{w=w,h=h}
    self[1]=Frame:new{background=BB.COLOR_WHITE,bordersize=0,padding=0,
        Center:new{dimen=Geom:new{w=w,h=h},content}}
    self:refocusWidget()
end
function Login:onScreenResize()
    self:build()
    UI:setDirty(self,"ui")
    return false
end
function Login:onClose()
    UI:close(self,"ui")
    return true
end
function Login:onCloseWidget()
    if self.closed then return end
    self.closed=true
    if self.codeDialog then
        UI:close(self.codeDialog)
        self.codeDialog=nil
    end
    UI:unschedule(self.tick)
    self.job:finish()
end
return Login
