<div align="center">

# Halcyon

A lightweight, native macOS S3 object storage client built with SwiftUI, AppKit, and CryptoKit

[简体中文](README.md) | **English**

[![Platform](https://img.shields.io/badge/macOS-14%2B-007AFF?style=flat-square&logo=apple)](https://github.com/Ckukubee/halcyon/releases)
[![Architecture](https://img.shields.io/badge/Arch-arm64%20%2B%20x86__64-4B5563?style=flat-square)](https://github.com/Ckukubee/halcyon/releases)
[![License](https://img.shields.io/badge/License-MIT-10B981?style=flat-square)](LICENSE)
[![Release](https://img.shields.io/github/v/release/Ckukubee/halcyon?style=flat-square&color=3B6CE7)](https://github.com/Ckukubee/halcyon/releases)

<br />

<img src="assets/halcyon-cover.png" alt="Halcyon native macOS S3 client" width="100%" />

</div>

<br />

**Halcyon** is a fast, native macOS client for Amazon S3, Cloudflare R2, MinIO, Ceph RGW, SeaweedFS, and major public cloud object stores. Compiled as a **Universal Binary (`arm64` + `x86_64`)** under 7 MB, it delivers grouped connection management, Slate Light and Graphite Dark themes, persistent multi-tab browsing, cross-connection copy/paste, server-side rename and move, inline text/JSON editing, Quick Look previews, presigned URL generation, multipart uploads, and a global concurrent transfer queue.

## Visual Overview

<p align="center">
  <img src="assets/halcyon-clouds.png" alt="Multi-cloud and self-hosted S3 provider presets" width="100%" />
</p>

<p align="center">
  <img src="assets/halcyon-features.png" alt="Halcyon dual themes and productivity features" width="100%" />
</p>

## System Requirements

- **OS**: macOS 14 (Sonoma) or newer
- **Architecture**: Native Universal binary supporting both Apple Silicon (`arm64`) and Intel (`x86_64`) Macs

## Download & Installation (Prebuilt DMG)

1. Download `Halcyon-<version>-universal.dmg` (along with the `.sha256` checksum file if desired) from [GitHub Releases](https://github.com/Ckukubee/halcyon/releases).
2. Double-click the `.dmg` disk image and drag `Halcyon.app` into the `Applications` folder.
3. **First-Launch Gatekeeper Notice (one-time only)**: Because this open-source build uses free ad-hoc signing rather than a paid Apple Developer notarization certificate, macOS may show an "unverified developer" or malware verification warning on first launch. You can allow it with either option below:
   - **Option 1 (System Settings, recommended)**: Click **Done** (do not move to Trash), open **System Settings** -> **Privacy & Security**, scroll down to the Security section, click **Open Anyway**, and authenticate with your password or Touch ID.
   - **Option 2 (Terminal command)**: After dragging `Halcyon.app` into `/Applications`, run:
     ```bash
     xattr -dr com.apple.quarantine /Applications/Halcyon.app
     ```

<p align="center">
  <img src="assets/halcyon-quickstart.png" alt="Halcyon download and macOS Gatekeeper setup guide" width="100%" />
</p>

## Core Features

- **12+ Public Cloud & Self-Hosted S3 Providers**: Built-in presets for **AWS S3, Cloudflare R2, Alibaba Cloud OSS, Tencent Cloud COS, Huawei Cloud OBS, Volcengine TOS, Backblaze B2, DigitalOcean Spaces, Wasabi, Google Cloud Storage (HMAC), Qiniu Kodo**, and custom **MinIO / Ceph RGW / SeaweedFS** endpoints. Includes automatic AWS `301/307` cross-region redirect retry, Tencent COS global `service.cos.myqcloud.com` `ListBuckets` handling, and optional **STS Session Token** support.
- **Connection Folders & Restricted IAM Compatibility**: Organize saved profiles inside collapsible folders. Secret Keys and STS tokens are encrypted locally with `AES-GCM` (`0600` vault key in `~/Library/Application Support/S3Client/`). Supports **Path-Style / Virtual-Hosted** switching, **self-signed HTTPS bypass**, and optional **Default Bucket / Initial Prefix** for sub-accounts without `ListBuckets` permission.
- **Multi-Resolution 4K/HiDPI Adaptive Typography**: Automatically detects the active display's logical resolution and HiDPI backing scale (live-updating when dragging windows across displays), offers 6 UI scale presets (`92%` to `130%`) plus sidebar `A-` / `A+` controls, and scales table columns, row heights, and sidebars proportionally.
- **Browser-Style Multi-Tab Workspace & Bookmarks**: Each top tab tracks its own connection, bucket, prefix, navigation history stack, and view state, and restores automatically on relaunch. Pin deep prefixes into sidebar quick bookmarks.
- **Cross-Connection Copy/Paste & Server-Side Ops**: Rename or move files and entire folder trees zero-traffic via `CopyObject + Delete`. Copy/paste across tabs uses fast server-side copies within the same connection and background streaming transfers across different clouds or accounts.
- **Inline Editing & Native Previews**:
  - Preview images, logs, YAML, SQL, and JSON (`Range` capped at 512 KB for large files), and edit small text/config files directly back to S3.
  - Inline PDFKit and Quick Look previews for **Word / Excel / PPT / PDF** plus full-window `Space` Quick Look (manual prompt over 30 MB, 500 MB LRU cache cleaned on exit).
  - Recursive folder size statistics and 15-minute to 7-day Presigned URL generator.
- **Global Concurrent Transfer Queue**: Decoupled from browser tabs (4 concurrent workers by default), supporting drag-and-drop uploads, collision prompts (`Overwrite` / `Keep Both` / `Skip`), automatic multipart uploads for files `>= 32 MB`, and `AbortMultipartUpload` cleanup on cancellation.

## Keyboard Shortcuts

- `⌘N`: New connection
- `⌘T` / `⌘W` / `⌘1` to `⌘9`: New / close / switch session tabs
- `⌘R` / `⌘F` / `⌘L`: Refresh listing / focus search filter / edit prefix path
- `⌘[` / `⌘]` / `⌘↑` / `⌘↓` / `Return`: Back / forward / parent folder / enter folder
- `Space`: Quick Look preview panel
- `⇧⌘D`: Toggle Slate Light / Graphite Dark theme
- `⌘C` / `⌘V` (focused list) or `⇧⌘C` / `⇧⌘V`: Copy / paste objects
- `⌘⌫`: Delete selected objects
- `⌥⌘I`: Toggle Object Inspector panel
- `⌘=` / `⌘-` / `⌘0`: Zoom UI text in / out / reset to Auto display scale

## Build, Test & Package from Source

Uses the standard macOS Swift toolchain (full Xcode is not required):

```bash
# 1. Run automated unit and end-to-end mock S3 tests
swift run S3CoreTestsRunner

# 2. Build universal macOS app bundle (outputs dist/Halcyon.app)
./scripts/build-app.sh
open dist/Halcyon.app

# Fast host-architecture-only build for local development:
UNIVERSAL=0 ./scripts/build-app.sh

# 3. Package distributable Universal DMG + SHA-256 (outputs dist/)
./scripts/build-dmg.sh
```

## License

Released under the [MIT License](LICENSE).
