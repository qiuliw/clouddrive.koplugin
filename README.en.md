[中文](README.md) | **English**

# clouddrive.koplugin

Multi-cloud drive plugin for KOReader supporting Baidu Netdisk, Nutstore, Google Drive, OneDrive, Dropbox, and WebDAV.

| Cloud Entry | Shelf View |
| :---: | :---: |
| <img src="docs/entry.png" width="320" alt="Cloud Entry" /> | <img src="docs/shelf.png" width="320" alt="Shelf View" /> |

## Supported Drives

- **Baidu Netdisk** — QR code sign-in, download & upload
- **Nutstore** — Email & app password sign-in
- **Google Drive** — Browser authorization
- **OneDrive** — QR code or browser authorization
- **Dropbox** — Mobile QR code authorization
- **WebDAV** — Server URL & credentials, multi-account & upload

## Installation

1. Download the package for your platform from [Releases](../../releases) and unzip it:
   - **macOS (Apple Silicon)**: `clouddrive.koplugin-macos-arm64.zip`
   - **macOS (Intel)**: `clouddrive.koplugin-macos-x86_64.zip`
   - **Android (phones / BOOX, etc.)**: `clouddrive.koplugin-android-arm64.zip`
   - **Linux ARM64**: `clouddrive.koplugin-linux-arm64.zip`
   - **Kobo / Kindle / Linux ARMv7**: `clouddrive.koplugin-linux-armv7.zip`
   - **Linux x86_64**: `clouddrive.koplugin-linux-x86_64.zip`
2. Copy the extracted `clouddrive.koplugin` folder into KOReader's `plugins/` directory.
3. Fully quit and restart KOReader.

> For building from source, see [engine/src/BUILD.md](engine/src/BUILD.md).

## License

Licensed under **GPL-3.0**.
