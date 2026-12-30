local ok, T = pcall(require, "clouddrive_i18n")
if not ok then T = function(s) return s end end
return {
    fullname = T("云盘"),
    description = T("独立的网盘入口，支持百度网盘、坚果云、Dropbox、Google Drive、OneDrive 与 WebDAV，提供书架和列表视图。"),
    version = "0.0.5",
}
