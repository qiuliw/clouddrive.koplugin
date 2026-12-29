-- SPDX-License-Identifier: AGPL-3.0-or-later
local BB = require("ffi/blitbuffer")
local Bottom = require("ui/widget/container/bottomcontainer")
local Button = require("ui/widget/button")
local ButtonDialog = require("ui/widget/buttondialog")
local Center = require("ui/widget/container/centercontainer")
local Left = require("ui/widget/container/leftcontainer")
local Device = require("device")
local Frame = require("ui/widget/container/framecontainer")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local Horizontal = require("ui/widget/horizontalgroup")
local HGap = require("ui/widget/horizontalspan")
local Image = require("ui/widget/imagewidget")
local lfs = require("libs/libkoreader-lfs")
local Icon = require("ui/widget/iconwidget")
local Overlap = require("ui/widget/overlapgroup")
local Progress = require("ui/widget/progresswidget")
local RenderImage = require("ui/renderimage")
local RenderText = require("ui/rendertext")
local Scrollable = require("ui/widget/container/scrollablecontainer")
local Text = require("ui/widget/textwidget")
local TextBox = require("ui/widget/textboxwidget")
local UI = require("ui/uimanager")
local Vertical = require("ui/widget/verticalgroup")
local VGap = require("ui/widget/verticalspan")
local util = require("util")
local T = require("clouddrive_i18n")

local Views = {}
local setting = "clouddrive_directory_view"
local filenameSetting = "clouddrive_keep_filename_suffix"
local Screen = Device.screen
local function scale(value) return Screen:scaleBySize(value) end

local function inDirectory(browser)
    return browser.server_idx and #browser.paths > 0
end

local function useGrid(browser)
    return inDirectory(browser) and not browser.choose_folder_callback
        and G_reader_settings:readSetting(setting, "grid")=="grid"
end

local function keepSuffix()
    return G_reader_settings:readSetting(filenameSetting,true)
end

local function splitFilename(name)
    local stem,suffix=util.splitFileNameSuffix(name)
    if name:lower():sub(-8)==".fb2.zip" then stem,suffix=name:sub(1,-9),name:sub(-7) end
    return stem,suffix
end

local function shortenFilename(name,fits)
    local stem,suffix=splitFilename(name)
    if stem=="" or not suffix or suffix=="" then return name end
    local tail="…."..suffix
    if not fits(tail) then return name end
    local chars=util.splitToChars(stem)
    local low,high=0,#chars
    while low<high do
        local middle=math.floor((low+high+1)/2)
        if fits(table.concat(chars,"",1,middle)..tail) then
            low=middle
        else
            high=middle-1
        end
    end
    return table.concat(chars,"",1,low)..tail
end

local function textWidth(text,face,bold)
    return RenderText:sizeUtf8Text(0,nil,face,text,true,bold).x
end

local function formatFilename(label)
    local multiline=label.lines_per_page~=nil
    if multiline and not label.line_with_ellipsis then return end
    if not multiline and not label:isTruncated() then return end
    local function fits(text)
        if not multiline then
            return textWidth(text,label.face,label.bold)<=label.max_width
        end
        local probe=TextBox:new{text=text,width=label.width,face=label.face,
            line_height=label.line_height,bold=label.bold}
        local count=probe.lines_per_page
        probe:free(true)
        return count<=label.lines_per_page
    end
    local text=shortenFilename(label.text,fits)
    if text~=label.text then
        label.line_with_ellipsis=nil
        label:setText(text)
    end
end

local openingPunctuation={["("]=true,["（"]=true,["《"]=true,["「"]=true,["【"]=true}
local closingPunctuation={
    [","]=true,["，"]=true,["。"]=true,["、"]=true,["！"]=true,["？"]=true,
    [")"]=true,["）"]=true,["》"]=true,["」"]=true,["】"]=true,
}

local function balanceTitle(label,isFile)
    local first,second=label.vertical_string_list[1],label.vertical_string_list[2]
    if not second or label.vertical_string_list[3] or first.width>=second.width then return end
    local original=label.text
    local chars=util.splitToChars(original)
    local last=#chars-1
    if isFile then
        local stem,suffix=splitFilename(original)
        if stem~="" and suffix and suffix~="" then last=#util.splitToChars(stem) end
    end
    for index=second.offset,last do
        local before,after=chars[index],chars[index+1]
        local splitsWord=before:match("^[%w_]$") and after:match("^[%w_]$")
        if not splitsWord and not openingPunctuation[before] and not closingPunctuation[after] then
            local left=table.concat(chars,"",1,index):gsub("%s+$","")
            local right=table.concat(chars,"",index+1):gsub("^%s+","")
            local leftWidth=textWidth(left,label.face,label.bold)
            if leftWidth>label.width then break end
            local rightWidth=textWidth(right,label.face,label.bold)
            if right~="" and leftWidth>=rightWidth then
                label:setText(left.."\n"..right)
                if #label.vertical_string_list~=2 then label:setText(original) end
                return
            end
        end
    end
end

local function findTextLabel(widget,text)
    if widget.text==text and widget.face and widget.setText then return widget end
    for _,child in ipairs(widget) do
        local label=findTextLabel(child,text)
        if label then return label end
    end
end

local function coverImage(file,width,height)
    if not file or lfs.symlinkattributes(file,"mode")~="file" then return end
    local bitmap=RenderImage:renderImageFile(file,false)
    if not bitmap then return end
    local imageWidth,imageHeight=bitmap:getWidth(),bitmap:getHeight()
    local ratio=math.min((width-2)/imageWidth,(height-2)/imageHeight)
    local image=Image:new{image=bitmap,image_disposable=true,
        width=math.max(1,math.floor(imageWidth*ratio)),
        height=math.max(1,math.floor(imageHeight*ratio))}
    return Frame:new{bordersize=1,padding=0,radius=0,color=BB.COLOR_GRAY_5,image}
end

local function checkBadge(size)
    return Icon:new{icon="check",width=size,height=size,alpha=true}
end

local function downloadedBadge(size,iconDir)
    local inset=math.max(2,scale(3))
    return Frame:new{padding=inset,bordersize=1,radius=math.ceil((size+2*inset+2)/2),
        color=BB.COLOR_GRAY_3,background=BB.COLOR_GRAY_3,
        Icon:new{file=iconDir.."/download-check.svg",width=size,height=size,alpha=true}}
end

local function cover(item,width,height,iconDir)
    local localBook=item.clouddrive_local
    local artwork=localBook and coverImage(localBook.cover,width,height)
    local slot=Geom:new{w=width,h=height}
    local layers={dimen=slot,allow_mirroring=false}
    local imageX,imageY,imageWidth,imageHeight
    if artwork then
        local size=artwork:getSize()
        imageWidth,imageHeight=size.w,size.h
        imageX,imageY=math.floor((width-size.w)/2),height-size.h
        layers[1]=Bottom:new{dimen=slot,artwork}
    else
        local iconSize=math.min(scale(56),math.floor(height*0.55),width-scale(8))
        local symbol=item.is_folder and "outline-folder.svg" or "outline-file.svg"
        artwork=Icon:new{file=iconDir.."/"..symbol,width=iconSize,height=iconSize,alpha=true}
        imageWidth,imageHeight=iconSize,iconSize
        imageX,imageY=math.floor((width-iconSize)/2),math.floor((height-iconSize)/2)
        layers[1]=Center:new{dimen=slot,artwork}
    end
    if localBook then
        local inset=scale(3)
        local padding=2*math.max(2,scale(3))+2
        local badgeSize=math.max(4,math.min(scale(14),imageWidth-2*inset-padding,imageHeight-2*inset-padding))
        local badge=downloadedBadge(badgeSize,iconDir)
        local size=badge:getSize()
        badge.overlap_offset={math.max(0,imageX+imageWidth-size.w-inset),imageY+inset}
        table.insert(layers,badge)
    end
    if item.dim then
        local badge=checkBadge(scale(14))
        badge.overlap_offset={0,0}
        table.insert(layers,badge)
    end
    local transfer=item.clouddrive_transfer
    if transfer and (transfer.fraction or transfer.indeterminate) then
        local bar=Progress:new{width=width,height=scale(8),margin_h=0,margin_v=0,
            radius=0,bordersize=0,bordercolor=BB.COLOR_GRAY_D,bgcolor=BB.COLOR_GRAY_D,
            fillcolor=BB.COLOR_DARK_GRAY,altcolor=BB.COLOR_DARK_GRAY,
            percentage=transfer.fraction or 0,last=100,
            alt=transfer.indeterminate and {{1+12*transfer.indeterminate,25}}}
        bar.overlap_offset={0,height-bar:getSize().h}
        table.insert(layers,bar)
    elseif transfer then
        local padding=scale(4)
        local label=Text:new{text=transfer.label,face=Font:getFace("cfont",12),
            max_width=width-2*padding,fgcolor=BB.COLOR_BLACK,bold=true}
        local banner=Frame:new{background=BB.COLOR_GRAY_D,bordersize=0,padding=padding,
            Center:new{dimen=Geom:new{w=width-2*padding,h=label:getSize().h},label}}
        banner.overlap_offset={0,height-banner:getSize().h}
        table.insert(layers,banner)
    end
    return Overlap:new(layers)
end

local function tile(browser,item,width,height,gap)
    local name=(item.text or ""):gsub("/$","")
    local face=Font:getFace("x_smallinfofont")
    local nameHeight=scale(52)
    local nameWidth=width-gap*2
    local coverWidth=math.min(scale(107),nameWidth)
    local coverHeight=math.max(scale(36),math.min(math.floor(coverWidth*1.08),height-nameHeight-scale(9)))
    local title=TextBox:new{text=name,width=nameWidth,height=nameHeight,face=face,line_height=0.18,
        alignment="center",bold=false,height_overflow_show_ellipsis=true}
    if item.is_file and keepSuffix() then formatFilename(title) end
    balanceTitle(title,item.is_file)
    local stack=Vertical:new{align="center",
        cover(item,coverWidth,coverHeight,browser.title_bar.iconDir),
        VGap:new{width=scale(7)},
        title,
    }
    local button=Button:new{text=name,width=width,height=height,padding=0,bordersize=0,
        show_parent=browser,callback=function() browser:onMenuSelect(item) end,
        hold_callback=function() browser:onMenuHold(item) end}
    button.label_container[1]=stack
    return button
end

local DirectoryHeader=Vertical:extend{}
local DirectoryTrail=Scrollable:extend{}
local NavigationButton=Button:extend{}

local function setToolbarState(button,selected)
    button.frame.background=selected and BB.COLOR_GRAY_D or BB.COLOR_WHITE
    button.frame.color=selected and BB.COLOR_DARK_GRAY or BB.COLOR_WHITE
    if button.selectionCheck then button.selectionCheck.hide=not selected end
end

local function choiceLabel(label,selected)
    return selected and label.."  ✓" or label
end

local function showSort(header)
    local browser=header.browser
    local server=browser.servers[browser.server_idx]
    local descending=server.clouddrive_descending
    if descending==nil then descending=browser.collate=="date" end
    local dialog
    local buttons={}
    local function choose(mode,reverse)
        UI:close(dialog)
        browser.collate=mode
        server.collate,server.clouddrive_descending=mode,reverse
        if server.type=="webdav" then
            browser._manager:flush()
        else
            G_reader_settings:readSetting("clouddrive_sort",{})[server.type]={collate=mode,descending=reverse}
            G_reader_settings:flush()
        end
        browser:sortItemTable(nil,browser.paths[#browser.paths].url)
        browser:switchItemTable(nil,browser.item_table,1)
    end
    for _,option in ipairs{{"strcoll",T("按名称")},{"natural",T("按名称（自然顺序）")},
        {"size",T("按大小")},{"date",T("按修改时间")},{"type",T("按文件类型")}} do
        local mode,label=option[1],option[2]
        table.insert(buttons,{{text=choiceLabel(label,browser.collate==mode),
            callback=function() choose(mode,descending) end}})
    end
    table.insert(buttons,{})
    table.insert(buttons,{
        {text=choiceLabel(T("正序"),not descending),
            callback=function() choose(browser.collate,false) end},
        {text=choiceLabel(T("倒序"),descending),
            callback=function() choose(browser.collate,true) end},
    })
    dialog=ButtonDialog:new{title=T("排序"),title_align="center",width_factor=0.82,buttons=buttons,
        onCloseWidget=function(widget)
            ButtonDialog.onCloseWidget(widget)
            header:setSortOpen(false)
        end}
    header:setSortOpen(true)
    UI:show(dialog)
end

local function showFilenameSetting(browser)
    local dialog
    local keep=keepSuffix()
    local function choose(value)
        UI:close(dialog)
        G_reader_settings:saveSetting(filenameSetting,value)
        if G_reader_settings.flush then G_reader_settings:flush() end
        browser:updateItems()
    end
    dialog=ButtonDialog:new{title=T("文件名缩略"),title_align="center",width_factor=0.82,buttons={
        {{text=choiceLabel(T("保留后缀"),keep),callback=function() choose(true) end}},
        {{text=choiceLabel(T("按长度截断"),not keep),callback=function() choose(false) end}},
    }}
    UI:show(dialog)
end

function DirectoryTrail:free(full)
    self:reset()
    Scrollable.free(self,full)
end

-- These buttons repaint through the directory view instead of flashing their frame.
function NavigationButton:onTapSelectButton()
    if self.enabled then self.callback() end
    return true
end

function DirectoryHeader:getHeight()
    return self:getSize().h
end

function DirectoryHeader:limitTitleTargets()
    local title=self[1]
    -- The stock title bar extends the icon hit areas below its own height.
    local height=title:getHeight()
    for _,button in ipairs{title.left_button,title.right_button} do
        button.dimen.h=math.min(button.dimen.h,height)
    end
end

function DirectoryHeader:setTitle(title,noRefresh)
    self[1]:setTitle(title,noRefresh)
    self:limitTitleTargets()
    self:resetLayout()
end

function DirectoryHeader:setLeftIcon(icon)
    self[1]:setLeftIcon(icon)
    self:limitTitleTargets()
end

function DirectoryHeader:generateVerticalLayout()
    local layout=self[1]:generateVerticalLayout()
    if self.grid then
        for _,crumb in ipairs(self.crumbs) do
            if crumb.enabled then table.insert(layout,{crumb}) end
        end
        table.insert(layout,{self.sort})
        table.insert(layout,{self.grid})
        table.insert(layout,{self.list})
    end
    return layout
end

function DirectoryHeader:buildTrail(width,height)
    local browser=self.browser
    local trail=Horizontal:new{align="center",allow_mirroring=false}
    for index,entry in ipairs(browser.paths) do
        local url=entry.url
        local active=index<#browser.paths
        local label=browser:directoryPath(url)
        if index>1 then label=label:match("([^/]+)/?$") or label end
        if active and label:sub(-1)~="/" then label=label.."/" end
        local crumb=NavigationButton:new{text=label,text_font_face="smallinfofont",
            text_font_size=22,text_font_bold=false,avoid_text_truncation=false,
            max_width=width,height=height,bordersize=0,padding=0,
            enabled=active,show_parent=browser,
            callback=function()
                table.insert(browser.paths,{url=url})
                browser:openCloudServer(url)
            end}
        table.insert(self.crumbs,crumb)
        table.insert(trail,crumb)
    end
    local overflow=trail:getSize().w-width
    if overflow<=0 then
        return Left:new{dimen=Geom:new{w=width,h=height},allow_mirroring=false,trail}
    end
    local barWidth=math.max(1,scale(2))
    local scroll=DirectoryTrail:new{dimen=Geom:new{w=width,h=height+3*barWidth},
        scroll_bar_width=barWidth,swipe_full_view=false,show_parent=browser,
        ignore_events={"key_pg_back","key_pg_fwd"},trail}
    scroll:setScrolledOffset(Geom:new{x=overflow,y=0})
    return scroll
end

function DirectoryHeader:setSubTitle(path)
    local browser=self.browser
    if not inDirectory(browser) then
        if self[2] then self[2]:free() end
        self[2],self.crumbs,self.grid,self.list,self.sort=nil,nil,nil,nil,nil
        self:resetLayout()
        return
    end
    local showViews=not browser.choose_folder_callback
    if self[2] then self[2]:free() end
    local function choose(mode)
        if mode==G_reader_settings:readSetting(setting,"grid") then return end
        local first=browser:getFirstVisibleItemIndex()
        G_reader_settings:saveSetting(setting,mode)
        self:markView()
        browser:_recalculateDimen(false)
        browser:switchItemTable(nil,browser.item_table,math.max(1,first or 1))
        if G_reader_settings.flush then G_reader_settings:flush() end
    end
    local height,padding,spacing=scale(38),scale(14),scale(5)
    local buttonWidth=scale(38)
    local outline=math.max(1,scale(1))
    local pathWidth=self[1].width-2*padding
    local function toolbarButton(icon,label,callback,exclusive)
        local button=NavigationButton:new{text=label,width=buttonWidth,height=height-2*outline,
            bordersize=outline,background=BB.COLOR_WHITE,padding=0,radius=scale(5),show_parent=browser,
            callback=callback}
        local size=scale(21)
        local glyph=Icon:new{file=self.iconDir.."/"..icon..".svg",
            width=size,height=size,alpha=true}
        if exclusive then
            local box=button.label_container.dimen:copy()
            local markSize=scale(10)
            local mark=Icon:new{file=self.iconDir.."/selected-check.svg",
                width=markSize,height=markSize,alpha=true,hide=true}
            mark.overlap_offset={box.w-markSize-scale(2),box.h-markSize-scale(2)}
            button.selectionCheck=mark
            glyph=Overlap:new{dimen=box,allow_mirroring=false,
                Center:new{dimen=box:copy(),glyph},mark}
        end
        button.label_container[1]=glyph
        return button
    end
    self.grid,self.list,self.sort=nil,nil,nil
    self.crumbs={}
    if showViews then
        self.sort=toolbarButton("sort",T("排序"),function() showSort(self) end)
        self.grid=toolbarButton("view-grid",T("书架"),function() choose("grid") end,true)
        self.list=toolbarButton("view-list",T("列表"),function() choose("list") end,true)
        pathWidth=pathWidth-3*buttonWidth-3*spacing
        setToolbarState(self.sort,self.sortOpen)
        self:markView()
    end
    local pathWidget
    if showViews then
        pathWidget=self:buildTrail(pathWidth,height)
    else
        pathWidget=Left:new{dimen=Geom:new{w=pathWidth,h=height},allow_mirroring=false,
            Text:new{text=path,max_width=pathWidth,truncate_left=true,
                face=Font:getFace("smallinfofont"),fgcolor=BB.COLOR_GRAY_4}}
    end
    local row=Horizontal:new{align="center",allow_mirroring=false,
        HGap:new{width=padding},pathWidget}
    if showViews then
        table.insert(row,HGap:new{width=spacing})
        table.insert(row,self.sort)
        table.insert(row,HGap:new{width=spacing})
        table.insert(row,self.grid)
        table.insert(row,HGap:new{width=spacing})
        table.insert(row,self.list)
    end
    table.insert(row,HGap:new{width=padding})
    self[2]=Vertical:new{align="left",VGap:new{width=scale(10)},row}
    self:resetLayout()
end

function DirectoryHeader:setSortOpen(open)
    self.sortOpen=open
    if self.sort then
        setToolbarState(self.sort,open)
        if UI:isWidgetShown(self.browser) then UI:setDirty(self.browser,"ui",self.sort.dimen) end
    end
end

function DirectoryHeader:markView()
    local grid=useGrid(self.browser)
    setToolbarState(self.grid,grid)
    setToolbarState(self.list,not grid)
end

function Views.attach(browser,iconDir)
    local function attachHeader()
        local title=browser.title_bar
        if title.browser==browser then return end
        title.subtitle=nil
        title.title_top_padding=nil
        title.button_padding=nil
        title.left_icon_size_ratio=nil
        title.right_icon_size_ratio=nil
        title.bottom_v_padding=nil
        title.with_bottom_line=true
        title:clear()
        title:init()
        local header=DirectoryHeader:new{align="left",browser=browser,iconDir=iconDir,title}
        header:limitTitleTargets()
        browser.title_bar=header
        browser.content_group[1]=header
        browser.content_group:resetLayout()
        browser:_recalculateDimen(false)
    end
    local baseInit=browser.init
    local baseUpdate=browser.updateItems
    local baseCalculate=browser._recalculateDimen
    local baseActions=browser.showPlusCloudDialog
    local baseFirstIndex=browser.getFirstVisibleItemIndex
    browser.init=function(self,reInit)
        baseInit(self,reInit)
        attachHeader()
    end
    browser.getFirstVisibleItemIndex=function(self)
        if self.clouddrive_layout then return (self.page-1)*self.perpage+1 end
        return baseFirstIndex(self)
    end
    browser.showPlusCloudDialog=function(self)
        if self.choose_folder_callback then return baseActions(self) end
        local dialog
        local buttons={}
        local provider=self.provider
        local url=self.paths[#self.paths].url
        local function add(text,action)
            table.insert(buttons,{{text=text,callback=function()
                UI:close(dialog)
                action()
            end}})
        end
        if provider.uploadFile then
            add(T("上传文件"),function() self:showFileUploadDialog(url) end)
            if self._manager.ui.selected_files then
                add(T("上传选中的文件"),function() self:showSelectedFilesUploadDialog(url) end)
            end
        end
        if provider.createFolder then add(T("新建文件夹"),function() self:showFolderCreateDialog(url) end) end
        if provider.info then add(T("信息"),provider.info) end
        add(T("设置下载目录"),function()
            require("clouddrive_library").chooseHomeFolder(function()
                if self.item_table then require("clouddrive_library").decorate(self,self.item_table) end
                self:updateItems()
            end)
        end)
        add(T("文件名缩略"),function() showFilenameSetting(self) end)
        dialog=ButtonDialog:new{title=T("目录"),title_align="center",width_factor=0.82,buttons=buttons}
        UI:show(dialog)
    end

    browser._recalculateDimen=function(self,noRecalculate)
        local page=self.page
        baseCalculate(self,noRecalculate and not self.clouddrive_layout)
        if not useGrid(self) then
            self.clouddrive_layout=nil
            return
        end
        local width=self.inner_dimen.w
        local columns=width>=scale(750) and 4 or (width>=scale(445) and 3 or 2)
        local gap=scale(12)
        local rows=math.max(1,math.floor((self.available_height-gap)/scale(179)))
        self.clouddrive_layout={columns=columns,rows=rows,gap=gap,
            width=math.floor((width-(columns+1)*gap)/columns),
            height=math.min(scale(173),math.floor((self.available_height-(rows+1)*gap)/rows))}
        self.perpage=columns*rows
        self.page_num=math.max(1,math.ceil(#self.item_table/self.perpage))
        self.page=math.min(self.page_num,math.max(1,page))
    end

    browser.updateItems=function(self,selectNumber,noRecalculate)
        if not useGrid(self) then
            baseUpdate(self,selectNumber,noRecalculate)
            if inDirectory(self) and not self.choose_folder_callback and keepSuffix() then
                for _,row in ipairs(self.item_group) do
                    if row.entry and row.entry.is_file then
                        local label=findTextLabel(row._underline_container or row,row.text:gsub("\n"," "))
                        if label then formatFilename(label) end
                    end
                end
            end
            return
        end
        self.layout={}
        self.item_group:clear()
        self.page_info:resetLayout()
        self.return_button:resetLayout()
        self.content_group:resetLayout()
        self:_recalculateDimen(false)
        local layout=self.clouddrive_layout
        local offset=(self.page-1)*self.perpage
        for row=1,layout.rows do
            local line=Horizontal:new{HGap:new{width=layout.gap}}
            local focus={}
            for column=1,layout.columns do
                local index=offset+(row-1)*layout.columns+column
                local item=self.item_table[index]
                if not item then break end
                item.idx=index
                if self.itemnumber==index then selectNumber=index-offset end
                local card=tile(self,item,layout.width,layout.height,layout.gap)
                table.insert(line,card)
                table.insert(line,HGap:new{width=layout.gap})
                table.insert(focus,card)
            end
            if #focus==0 then break end
            table.insert(self.item_group,VGap:new{width=layout.gap})
            table.insert(self.item_group,Left:new{
                dimen=Geom:new{w=self.inner_dimen.w,h=layout.height},line})
            table.insert(self.layout,focus)
        end
        if #self.item_table>0 then table.insert(self.item_group,VGap:new{width=layout.gap}) end
        self:updatePageInfo(selectNumber)
        self:mergeTitleBarIntoLayout()
        UI:setDirty(self.show_parent,"ui")
    end
    attachHeader()
end
return Views
