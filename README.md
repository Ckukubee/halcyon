<div align="center">

# Halcyon

轻量级原生 macOS S3 对象存储客户端（SwiftUI + AppKit + CryptoKit）

**简体中文** | [English](README_EN.md)

[![Platform](https://img.shields.io/badge/macOS-14%2B-007AFF?style=flat-square&logo=apple)](https://github.com/Ckukubee/halcyon/releases)
[![Architecture](https://img.shields.io/badge/Arch-arm64%20%2B%20x86__64-4B5563?style=flat-square)](https://github.com/Ckukubee/halcyon/releases)
[![License](https://img.shields.io/badge/License-MIT-10B981?style=flat-square)](LICENSE)
[![Release](https://img.shields.io/github/v/release/Ckukubee/halcyon?style=flat-square&color=3B6CE7)](https://github.com/Ckukubee/halcyon/releases)

<br />

<img src="assets/halcyon-cover.png" alt="Halcyon macOS 原生 S3 对象存储客户端" width="100%" />

</div>

<br />

**Halcyon** 是一款专为 macOS 打造的轻量级原生 S3 / MinIO / Ceph RGW / SeaweedFS 客户端，原生支持 **Apple Silicon（M 系列）与 Intel（`x86_64`）通用架构**，提供连接文件夹分组管理、双主题切换（石板浅色 / 石墨暗色）、多会话标签页浏览、跨会话复制粘贴、服务端重命名/移动、在线预览与编辑、临时分享链接、大文件分片上传以及全局并发传输队列。

## 特性预览

<p align="center">
  <img src="assets/halcyon-clouds.png" alt="全生态公有云与自建 S3 兼容矩阵" width="100%" />
</p>

<p align="center">
  <img src="assets/halcyon-features.png" alt="Halcyon 双主题与核心生产力特性" width="100%" />
</p>

## 系统要求

- **操作系统**：macOS 14（Sonoma）及更高版本
- **处理器架构**：Universal 通用包原生支持 Apple Silicon（`arm64`）与 Intel（`x86_64`）Mac

## 下载与安装（预编译 DMG）

1. 从 [GitHub Releases](https://github.com/Ckukubee/halcyon/releases) 下载预编译通用安装包：`Halcyon-<version>-universal.dmg`（可配合同名 `.sha256` 文件校验完整性）。
2. 双击打开 `.dmg` 镜像，将 `Halcyon.app` 拖入右侧 `Applications`（应用程序）文件夹。
3. **首次打开授权说明（仅首次需要）**：由于开源预编译版使用免费 Ad-hoc 签名、未经过付费 Apple Developer 公证，首次打开时 macOS 可能会提示“无法验证开发者”或“无法验证应用是否包含可能危害 Mac 安全或泄露隐私的恶意软件”。可任选以下任一方式放行：
   - **方式一（系统设置放行，推荐）**：弹窗出现时先点 **完成**（不要点“移到废纸篓”），然后打开 **系统设置** -> **隐私与安全性**，向下滚动到安全性区域，点击 **仍要打开**，在确认弹窗中输入开机密码或使用触控 ID 即可正常运行。
   - **方式二（终端一行命令）**：将 `Halcyon.app` 拖入「应用程序」文件夹后，在终端执行：
     ```bash
     xattr -dr com.apple.quarantine /Applications/Halcyon.app
     ```

<p align="center">
  <img src="assets/halcyon-quickstart.png" alt="Halcyon 下载安装与首次放行步骤" width="100%" />
</p>

## 核心特性

- **主流公有云与自建 S3 全面兼容**：内置 **AWS S3、Cloudflare R2、阿里云 OSS、腾讯云 COS、华为云 OBS、火山引擎 TOS、Backblaze B2、DigitalOcean Spaces、Wasabi、Google Cloud Storage (HMAC)、七牛云 Kodo** 及自定义 MinIO / Ceph RGW / SeaweedFS 预设；支持跨地域 Bucket `301/307` 自动重定向重试、腾讯云 COS 全局列桶域名适配，以及可选 **STS Session Token** 临时凭证。
- **多连接分组与受限权限兼容**：支持保存多套连接及文件夹分组整理，Secret Key 与 STS Token 通过 `AES-GCM` 加密存储于 `~/Library/Application Support/S3Client/`；支持**强制 Path-Style / Virtual-Hosted 切换**、**自签 HTTPS 证书跳过**、以及选填**默认 Bucket / 初始前缀**（兼容无 `ListBuckets` 权限的子账号）。
- **多分辨率自适应字号与界面缩放**：自动识别当前窗口所在显示器的逻辑分辨率与 HiDPI 比例（支持 4K/5K/6K 屏幕自动放大及跨屏拖拽实时切换），提供 6 档缩放预设（92% 至 130%），侧边栏底部配有 `A-` / 比例菜单 / `A+` 快捷微调，列表列宽与行高同步等比缩放。
- **浏览器式多会话标签页与持久化**：顶部多 Tab 独立维护所属连接、Bucket、目录前缀、历史前进/后退栈与分页状态；退出重开自动恢复上次全部标签页与激活页面；支持一键收藏常用深层路径到左侧**快捷书签**。
- **跨会话复制粘贴与重命名/移动**：支持文件及递归文件夹重命名与移动到其他目录（服务端 `CopyObject + Delete` 零流量）；支持跨标签页复制粘贴（同连接走服务端秒拷，跨连接自动走后台流式传输）。
- **多类型在线预览与轻量编辑**：
  - 图片、文本/JSON/YAML/SQL/日志（超过 512 KB 通过 `Range` 截断预览），小体积文本支持直接在右侧检查器**在线编辑并保存写回 S3**。
  - **Word / Excel / PPT / PDF** 原生 Quick Look 与 PDFKit 内嵌预览及空格键大窗快速预览（超过 30 MB 手动按需下载，LRU 500 MB 自动淘汰与退出清理）。
  - 支持按需递归统计文件夹总体积与对象数量，一键生成 15 分钟至 7 天 Presigned URL。
- **全局并发传输队列与安全防护**：底部全局队列与标签页解耦（默认并发数 4），支持拖拽上传、冲突覆盖提醒（覆盖 / 保留两者 / 跳过）、大文件（`>= 32 MB`）自动分片并发上传及取消自动 `AbortMultipartUpload` 清理碎片。

## 常用快捷键

- `⌘N`：新建连接
- `⌘T` / `⌘W` / `⌘1`～`⌘9`：新建 / 关闭 / 切换会话标签页
- `⌘R` / `⌘F` / `⌘L`：刷新目录 / 聚焦列表过滤 / 输入路径前缀跳转
- `⌘[` / `⌘]` / `⌘↑` / `⌘↓` / `Return`：后退 / 前进 / 上级目录 / 进入文件夹
- `Space`：Quick Look 大窗快速预览
- `⇧⌘D`：切换浅色 / 暗色主题
- `⌘C` / `⌘V`（列表聚焦）或 `⇧⌘C` / `⇧⌘V`：复制 / 粘贴对象
- `⌘⌫`：删除选中对象
- `⌥⌘I`：切换右侧详情与预览栏
- `⌘=` / `⌘-` / `⌘0`：放大 / 缩小 / 重置为自动适配界面字号

## 源码构建、测试与打包

本工程直接使用 macOS 系统 Swift 工具链（无需完整 Xcode）：

```bash
# 1. 运行自动化单元测试与端到端模拟测试
swift run S3CoreTestsRunner

# 2. 编译并打包通用架构 macOS 应用（输出至 dist/Halcyon.app）
./scripts/build-app.sh
open dist/Halcyon.app

# 如仅需快速编译本机单架构用于本地调试：
UNIVERSAL=0 ./scripts/build-app.sh

# 3. 一键构建并打包可分发的 Universal DMG 安装包（输出至 dist/Halcyon-1.0.1-universal.dmg 及 .sha256）
./scripts/build-dmg.sh
```

## 开源协议

本项目基于 [MIT License](LICENSE) 开源。
