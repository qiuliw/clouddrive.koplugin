-- SPDX-License-Identifier: AGPL-3.0-or-later
-- One process per action. Only fixed executables are used, with a literal argv.
local ffi = require("ffi")
local ffiUtil = require("ffi/util")
local lfs = require("libs/libkoreader-lfs")
local storage = require("datastorage")
local uuid = require("random").uuid
require("ffi/posix_h")
local C = ffi.C
local isAndroid = pcall(require, "android")
local Job = {}
Job.__index = Job
local supported = ffi.os == "OSX" or ffi.os == "Linux"
if supported then
    ffi.cdef[[
        int chmod(const char *, unsigned int);
        int posix_spawn_file_actions_init(void *);
        int posix_spawn_file_actions_destroy(void *);
        int posix_spawn_file_actions_adddup2(void *, int, int);
        int posix_spawn_file_actions_addclose(void *, int);
        int posix_spawn(int *, const char *, const void *, const void *,
                        const char *const [], const char *const []);
    ]]
end
local function exe(page, id)
    local program = id == "baidu" and "clouddrive-pan" or "clouddrive-drives"
    return page.icon_dir:gsub("/icons$","").."/engine/"..program
end
local function prepareExe(page, id)
    local src = exe(page, id)
    if not isAndroid then return src end
    local srcAttr = lfs.attributes(src)
    if not srcAttr or srcAttr.mode ~= "file" then return end
    local program = id == "baidu" and "clouddrive-pan" or "clouddrive-drives"
    local dir = lfs.currentdir() .. "/.clouddrive-bin"
    if lfs.attributes(dir, "mode") ~= "directory" then
        lfs.mkdir(dir)
    end
    local dst = dir .. "/" .. program
    local dstAttr = lfs.attributes(dst)
    if not dstAttr or dstAttr.mode ~= "file" or dstAttr.size ~= srcAttr.size
        or (dstAttr.modification or 0) < (srcAttr.modification or 0) then
        local tmp = dst .. ".tmp"
        os.remove(tmp)
        if ffiUtil.copyFile(src, tmp) then
            os.remove(tmp)
            return
        end
        C.chmod(tmp, 448) -- 0700
        if not os.rename(tmp, dst) then
            os.remove(tmp)
            return
        end
    end
    C.chmod(dst, 448) -- 0700
    return dst
end
local function root(id)
    return storage:getFullDataDir().."/.clouddrive-"..id
end
function Job.supported(page, id)
    return supported and lfs.attributes(exe(page,id),"mode")=="file"
end
function Job.connected(id)
    if not supported then return false end
    if id=="google" and (lfs.attributes(root(id).."/google-auth.json","size") or 0)>0 then return true end
    local name = id=="baidu" and "pcs_config.json" or "rclone.conf"
    return (lfs.attributes(root(id).."/"..name,"size") or 0)>0
end
local function strings(t)
    local a = ffi.new("const char *[?]",#t+1)
    for i,v in ipairs(t) do a[i-1]=v end
    return a
end
function Job.start(page, id, action, path, remote)
    if not Job.supported(page,id) then return end
    local bin = prepareExe(page, id)
    if not bin then return end
    local base, token = root(id), uuid()
    local argv = {bin,action,base,token,path,remote}
    local env = {"HOME="..(os.getenv("HOME") or base),
                 "PATH="..(isAndroid and "/system/bin:/system/xbin:/usr/bin:/bin" or "/usr/bin:/bin:/usr/sbin:/sbin"),
                 "LANG=zh_CN.UTF-8",
                 "RCLONE_CONFIG="..base.."/rclone.conf"}
    if isAndroid then
        table.insert(env, "ANDROID_ROOT="..(os.getenv("ANDROID_ROOT") or "/system"))
        table.insert(env, "SSL_CERT_DIR=/apex/com.android.conscrypt/cacerts:/system/etc/security/cacerts")
    end
    local pid = ffi.new("int[1]")
    local status, writer
    local args,environment=strings(argv),strings(env)
    if action=="login" and (id=="dropbox" or id=="onedrive") then
        local pipe=ffi.new("int[2]")
        if C.pipe(pipe)~=0 then return end
        local reader=pipe[0]
        writer=pipe[1]
        local actions=ffi.new("uint8_t[256]")
        if reader<=2 or writer<=2
            or (ffi.os=="OSX" and C.fcntl(writer,73,ffi.new("int",1))~=0) -- F_SETNOSIGPIPE on macOS
            or C.posix_spawn_file_actions_init(actions)~=0 then
            C.close(reader)
            C.close(writer)
            return
        end
        status=C.posix_spawn_file_actions_adddup2(actions,reader,0)
        if status==0 then status=C.posix_spawn_file_actions_addclose(actions,reader) end
        if status==0 then status=C.posix_spawn_file_actions_addclose(actions,writer) end
        if status==0 then status=C.posix_spawn(pid,argv[1],actions,nil,args,environment) end
        C.posix_spawn_file_actions_destroy(actions)
        C.close(reader)
    else
        status=C.posix_spawn(pid,argv[1],nil,nil,args,environment)
    end
    if status~=0 then
        if writer then C.close(writer) end
        return
    end
    return setmetatable({pid=pid[0],writer=writer,dir=base.."/"..token,status=ffi.new("int[1]")},Job)
end
function Job:submit(text)
    if not self.writer or not text or #text>4096 or text:find("[\r\n%z]") then return false end
    local value=text.."\n"
    local sent=C.write(self.writer,value,#value)
    C.close(self.writer)
    self.writer=nil
    return tonumber(sent)==#value
end
function Job:poll(wait)
    if not self.pid then return self.code end
    local n
    repeat
        n = C.waitpid(self.pid,self.status,wait and 0 or C.WNOHANG)
    until n>=0 or ffi.errno()~=4 -- EINTR on Darwin
    if n==0 then return end
    self.pid = nil
    self.code = (n<0 or self.status[0]%128~=0) and 9 or math.floor(self.status[0]/256)%256
    return self.code
end
function Job:finish()
    if self.writer then C.close(self.writer) self.writer=nil end
    if not self:poll() then
        C.kill(self.pid,9)
        self:poll(true)
    end
    for _,file in ipairs({"qrcode.png","pcs_config.json","pcs_uploading.json","rclone.conf","list.json","book.part",
                            "auth.json","auth.json.tmp","profiles.json","profiles.json.tmp","account.json","account.json.tmp","google-auth.json","google-auth.json.tmp","list.json.tmp"}) do
        os.remove(self.dir.."/"..file)
    end
    lfs.rmdir(self.dir)
end
function Job:progress()
    return lfs.attributes(self.dir.."/book.part","size") or 0
end
function Job:wait(timeout,progress)
    local deadline = os.time()+timeout
    local code=self:poll()
    while code==nil do
        if os.time()>deadline then return 8 end
        if progress and progress(self:progress())==false then return 7 end
        C.usleep(50000)
        code=self:poll()
    end
    return code
end

-- A blocking Lua transport or a cross-volume copy runs away from the UI loop.
-- The one-byte reply is read only after the child has exited.
function Job.background(work, path)
    local pid,fd=ffiUtil.runInSubProcess(function(_,writer)
        local ok,success=pcall(work)
        C.write(writer,ok and success and "1" or "0",1)
    end,true)
    if not pid then return end
    local function collect()
        local value=ffiUtil.readAllFromFD(fd)
        fd=nil
        return value=="1" and 0 or 6
    end
    return {
        source=path,
        poll=function(self)
            if fd and ffiUtil.isSubProcessDone(pid) then self.code=collect() end
            return self.code
        end,
        progress=function()
            return lfs.attributes(path,"size") or 0
        end,
        finish=function(self)
            if not fd then return end
            C.kill(pid,9)
            ffiUtil.isSubProcessDone(pid,true)
            self.code=collect()
        end,
    }
end
return Job
