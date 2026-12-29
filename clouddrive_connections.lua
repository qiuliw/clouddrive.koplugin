-- SPDX-License-Identifier: AGPL-3.0-or-later
local DataStorage=require("datastorage")
local LuaSettings=require("luasettings")
local ffi=require("ffi")
local lfs=require("libs/libkoreader-lfs")
require("ffi/posix_h")
ffi.cdef[[
    int mkdir(const char *, mode_t);
    int chmod(const char *, mode_t);
]]

local Connections={}
Connections.__index=Connections
Connections.nativeDir="plugins/cloudstorage.koplugin"

local settings
function Connections.open(ui)
    if not settings then
        local dir=DataStorage:getFullDataDir().."/.clouddrive-webdav"
        if not lfs.symlinkattributes(dir) then ffi.C.mkdir(dir,448) end -- 0700
        assert(lfs.symlinkattributes(dir,"mode")=="directory","WebDAV data directory unavailable")
        assert(ffi.C.chmod(dir,448)==0,"Cannot protect WebDAV data directory")
        settings=LuaSettings:open(dir.."/accounts.lua")
    end
    return setmetatable({ui=ui,title="WebDAV",settings=settings,
        servers=settings:readSetting("cs_servers",{}),
        providers={webdav=dofile(Connections.nativeDir.."/providers/webdav.lua")}},Connections)
end

function Connections:flush()
    self.settings:flush()
    for _,file in ipairs{self.settings.file,self.settings.file..".old"} do
        if lfs.symlinkattributes(file,"mode")=="file" then ffi.C.chmod(file,384) end -- 0600
    end
    self.updated=nil
end

function Connections:getDownloadDir()
    return self.settings:readSetting("download_dir")
        or require("clouddrive_library").root()
        or require("apps/filemanager/filemanagerutil").getHomeFolder()
end

return Connections
