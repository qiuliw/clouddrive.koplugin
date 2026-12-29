-- SPDX-License-Identifier: AGPL-3.0-or-later
local function isChinese()
    local lang = G_reader_settings and G_reader_settings:readSetting("language")
    if type(lang) ~= "string" or lang == "" then
        lang = os.getenv("LC_ALL") or os.getenv("LC_MESSAGES") or os.getenv("LANG") or ""
    end
    return lang:lower():match("^zh") ~= nil
end

local en = {
    -- Meta & Home
    ["云盘"] = "Cloud Drive",
    ["独立的网盘入口，支持百度网盘、坚果云、Dropbox、Google Drive、OneDrive 与 WebDAV，提供书架和列表视图。"] = "Standalone cloud drive hub for Baidu Netdisk, Nutstore, Dropbox, Google Drive, OneDrive, and WebDAV with shelf and list views.",
    ["百度网盘"] = "Baidu Netdisk",
    ["坚果云"] = "Nutstore",
    ["账号管理"] = "Accounts",
    ["账号管理  (%d)"] = "Accounts (%d)",
    ["下载目录"] = "Downloads",
    ["网盘"] = "Cloud Drive",

    -- Accounts & WebDAV / Nutstore
    ["当前没有可添加的连接。"] = "No available connections to add.",
    ["绑定账号"] = "Add Account",
    ["暂无已绑定的账号。"] = "No linked accounts yet.",
    ["编辑连接"] = "Edit connection",
    ["移除连接"] = "Remove connection",
    ["移除连接「%s」？"] = "Remove connection \"%s\"?",
    ["移除"] = "Remove",
    ["请输入以 https:// 或 http:// 开头的 WebDAV 地址。"] = "Please enter a WebDAV URL starting with https:// or http://.",
    ["编辑 WebDAV"] = "Edit WebDAV",
    ["连接名称"] = "Connection name",
    ["WebDAV 地址"] = "WebDAV URL",
    ["用户名"] = "Username",
    ["密码"] = "Password",
    ["起始目录（可选）"] = "Start folder (optional)",
    ["取消"] = "Cancel",
    ["保存"] = "Save",
    ["确认"] = "Confirm",
    ["继续"] = "Continue",
    ["请填写坚果云邮箱与应用密码。"] = "Please enter your Nutstore email and app password.",
    ["编辑坚果云"] = "Edit Nutstore",
    ["坚果云邮箱"] = "Nutstore email",
    ["应用密码（网页端安全选项生成）"] = "App password (generated in web settings)",
    ["请先启用 KOReader 的 WebDAV 服务。"] = "Please enable KOReader's WebDAV support first.",
    ["无法打开网盘。请检查插件安装和 KOReader 数据目录权限。"] = "Unable to open Cloud Drive. Please check plugin installation and KOReader data directory permissions.",

    -- Downloads & Library
    ["设置下载目录"] = "Set download folder",
    ["所选目录无效。"] = "Invalid folder selected.",
    ["已设置下载目录：\n%s"] = "Download folder set to:\n%s",
    ["尚未设置下载目录，是否现在设置？"] = "Download folder is not set yet. Set it now?",
    ["设置目录"] = "Choose folder",
    ["已下载"] = "Downloaded",
    ["已下载\n%s"] = "Downloaded\n%s",
    ["下载失败"] = "Failed",
    ["下载中"] = "Downloading",
    ["正在取消"] = "Canceling",
    ["排队中"] = "Queued",
    ["无法在下载目录创建网盘账号文件夹。"] = "Unable to create account subfolder in the download directory.",

    -- Login UI
    ["OneDrive 回调链接"] = "OneDrive callback URL",
    ["Dropbox 一次性授权码"] = "Dropbox authorization code",
    ["粘贴授权后浏览器跳转的完整链接"] = "Paste the full redirect URL after signing in",
    ["输入手机上显示的授权码"] = "Enter the code shown on your phone",
    ["请用百度网盘 App 扫码并确认"] = "Scan with the Baidu Netdisk app to confirm",
    ["用手机扫码授权 Dropbox"] = "Scan to authorize Dropbox",
    ["授权后，把手机显示的一次性授权码填回来"] = "Enter the one-time code after authorizing",
    ["扫码或在浏览器授权 OneDrive"] = "Scan or open browser to authorize OneDrive",
    ["授权后，把跳转后的完整回调链接填回来"] = "Paste the full redirect URL after authorizing",
    ["正在准备授权…"] = "Preparing authorization…",
    ["正在获取二维码…"] = "Fetching QR code…",
    ["请在浏览器中完成 Google 授权"] = "Complete Google sign-in in your browser",
    ["正在确认授权…"] = "Verifying authorization…",
    ["输入回调链接"] = "Paste URL",
    ["输入授权码"] = "Enter code",
    ["打开浏览器"] = "Open browser",

    -- Providers
    ["无法启动网盘组件。请确认下载了对应当前平台的插件包。"] = "Unable to start cloud helper. Please make sure you installed the package for your platform.",
    ["这个网盘还有下载任务。请等待完成，或长按正在下载的文件取消。"] = "This drive has active downloads. Wait for them to finish or long-press to cancel.",
    ["重新扫码"] = "Scan again",
    ["重新授权"] = "Re-authorize",
    ["正在读取%s…"] = "Loading %s…",
    ["登录状态失效，请重新登录。"] = "Session expired. Please sign in again.",
    ["无法读取%s。请检查网络，或重新授权。"] = "Unable to read %s. Check your network or sign in again.",
    ["选择已授权的 rclone 配置"] = "Choose authorized rclone config",
    ["配置中找不到已授权的 %s。请选择未加密的 rclone 配置。"] = "No authorized %s found in config. Please select an unencrypted rclone config.",
    ["无法导入此授权配置。"] = "Unable to import this config.",
    ["%s · 选择账号"] = "%s · Choose account",
    ["Google Drive · 选择桌面 OAuth 客户端 JSON"] = "Google Drive · Select Desktop OAuth Client JSON",
    ["Google Drive · 选择授权 JSON"] = "Google Drive · Select Authorized JSON",
    ["正在验证 Google Drive 授权…"] = "Verifying Google Drive authorization…",
    ["请选择已完成 Google 授权的 authorized_user JSON，例如 application_default_credentials.json。OAuth 客户端配置 JSON 需要先完成授权。"] = "Please select an authorized_user JSON (e.g. application_default_credentials.json). An OAuth client JSON must be authorized first.",
    ["Google 授权无效，或缺少 Google Drive 文件读取权限。"] = "Google authorization is invalid or missing Drive read scope.",
    ["无法验证 Google Drive 授权。请检查网络与本机目录权限。"] = "Unable to verify Google Drive authorization. Check network and local permissions.",
    ["请输入 Microsoft Entra 应用的客户端 ID。"] = "Please enter the Microsoft Entra application client ID.",
    ["OneDrive · 应用客户端 ID"] = "OneDrive · Application Client ID",
    ["使用已在 Microsoft Entra 注册的桌面应用，回调地址为 https://login.microsoftonline.com/common/oauth2/nativeclient。"] = "Use a desktop app registered in Microsoft Entra with redirect URI https://login.microsoftonline.com/common/oauth2/nativeclient.",
    ["应用（客户端）ID"] = "Application (client) ID",
    ["导入已授权配置"] = "Import rclone config",
    ["二维码已过期、取消或无法连接百度。请检查网络后重试。"] = "QR code expired, canceled, or unable to reach Baidu. Check your network and retry.",
    ["未完成%s授权。请检查网络后重试。"] = "%s authorization incomplete. Check your network and retry.",
    ["请选择 Google Cloud 中下载的「桌面应用」OAuth 客户端 JSON。"] = "Please select a Desktop App OAuth client JSON downloaded from Google Cloud.",
    ["重新选择"] = "Choose again",
    ["未完成 OneDrive 授权。请检查 Microsoft Entra 的客户端 ID 和桌面回调地址。"] = "OneDrive authorization failed. Check your client ID and redirect URI.",
    ["Dropbox 授权未完成或授权码已过期，请重新扫码。"] = "Dropbox authorization failed or code expired. Please scan again.",
    ["无法在本机安全保存登录状态，请检查数据目录权限和可用空间。"] = "Unable to save credentials locally. Check data directory permissions and free space.",
    ["在 Google 网页授权"] = "Authorize in browser",
    ["更换 Google OAuth 客户端"] = "Change Google OAuth client",
    ["导入 Google Drive 授权"] = "Import Google Drive auth",
    ["扫码授权"] = "Scan QR to sign in",
    ["退出本机登录"] = "Sign out",
    ["清除这台设备上的%s登录状态？已下载的文件会保留。"] = "Sign out of %s on this device? Downloaded books will be kept.",
    ["退出登录"] = "Sign out",
    ["无法清除登录状态，请关闭网盘窗口后重试。"] = "Unable to clear credentials. Close cloud views and try again.",

    -- Directory views & sorting
    ["按名称"] = "Name",
    ["按名称（自然顺序）"] = "Name (natural)",
    ["按大小"] = "Size",
    ["按修改时间"] = "Date modified",
    ["按文件类型"] = "File type",
    ["正序"] = "Ascending",
    ["倒序"] = "Descending",
    ["排序"] = "Sort",
    ["文件名缩略"] = "Filename truncation",
    ["保留后缀"] = "Keep extension",
    ["按长度截断"] = "Truncate by length",
    ["书架"] = "Shelf",
    ["列表"] = "List",
    ["上传文件"] = "Upload file",
    ["上传选中的文件"] = "Upload selected files",
    ["新建文件夹"] = "New folder",
    ["信息"] = "Info",
    ["目录"] = "Folder",
}

local function T(text, ...)
    local out = isChinese() and text or (en[text] or text)
    if select("#", ...) > 0 then
        return string.format(out, ...)
    end
    return out
end

return T
