# 🌉 PictureBridge（图桥）

<p align="center">
  <img src="https://img.shields.io/badge/macOS-13%2B%20Universal%20(arm64%20%2B%20x86__64)-000000?style=flat-square&logo=apple" alt="macOS Universal" />
  <img src="https://img.shields.io/badge/Swift-Zero%20Third--Party%20Deps-F05138?style=flat-square&logo=swift&logoColor=white" alt="Zero Dependencies" />
  <img src="https://img.shields.io/badge/Apple%20Photos-Public%20PhotoKit-34C759?style=flat-square" alt="PhotoKit" />
  <img src="https://img.shields.io/badge/Version-v1.0.8-10B981?style=flat-square" alt="Version" />
  <img src="https://img.shields.io/badge/License-MIT-blue?style=flat-square" alt="MIT License" />
</p>

> **Native macOS menu-bar utility that automatically watches screenshot & image folders and syncs them into device-specific Apple Photos albums via public PhotoKit — with crash-safe SQLite WAL deduplication and zero third-party dependencies.**
>
> **图桥 PictureBridge** 是一款零第三方依赖的原生 macOS 通用应用（Apple Silicon + Intel），自动监听多个截图/图片目录，按真实拍摄/截图时间正序同步至苹果「照片」的每台 Mac 专属相簿，再经由系统 iCloud 照片无缝到达你的 iPhone 与 iPad。

---

## ✨ Highlights / 核心亮点

- **100% Public PhotoKit API**：绝不篡改 `Photos.sqlite` 私有数据库，不依赖脆弱的 AppleScript UI 点击；支持多目录独立勾选是否递归子文件夹。
- **Crash-Safe Deduplication（SQLite WAL + FULL 账本）**：
  - 导入前先持久化批次意图，拿到系统占位标识再提交，中断后可安全核对恢复，永不陷入后台无限重试；
  - 采用重启稳定文件标识，彻底避免重启 Mac 后重复导入；
  - 严格区分「同一文件不再重复导入」与「两个不同文件即使像素相同也各自保留」。
- **Smart Timestamp Extraction**：截图时间优先解析文件名时间戳，其次读取 EXIF 原始拍摄时间，最后回退文件创建时间；首次接入按从旧到新补齐历史，之后仅增量同步新增图片。
- **Self-Healing Album Hierarchy（v1.0.7–v1.0.8 加固）**：内置 `NSCocoaErrorDomain Code=134070` 瞬时繁忙退避重试与 `smartAlbumUserLibrary` 存活探针；启动自动修复顶层同名空壳相簿，并内置 `--merge-album` 命令行维护归并工具。
- **Unobtrusive Background Mode**：关窗后后台持续监听（FSEvents + 30 秒低开销兜底补查），可独立控制登录自启、静默启动与菜单栏图标显示。

## 🏗️ Architecture / 同步架构

```mermaid
flowchart LR
    DIR["Watched Folders\n(Screenshots / Exports)"] --> FW["FolderWatcher\n(FSEvents + 30s Sweep)"]
    FW --> CORE["BridgeCore SyncEngine\n(Stable Identity + Time Parser)"]
    CORE <--> DB[("SQLite WAL+FULL\nreceipts.sqlite")]
    CORE --> PNG["PNGUploadCopy\n(Unique tEXt Marker)"]
    PNG --> PK["PhotoKit Client\n(Retry + Album Self-Heal)"]
    PK --> ALBUM["Apple Photos\nDevice Album → iCloud"]
```

## 🚀 Quick Start / 构建与测试

```bash
git clone https://github.com/taolar/PictureBridge.git
cd PictureBridge

# 运行全部单元测试（零真实图库副作用）
swift test

# 编译签名 Universal 应用（arm64 + x86_64）并生成分发 ZIP
python3 scripts/build.py
# 产物位于 dist/图桥.app 与 dist/图桥-1.0.8-Mac.zip
```

### Maintenance CLI / 内置维护命令
```bash
# 查看导入分组只读诊断信息
./dist/图桥.app/Contents/MacOS/PictureBridge --inspect-import-collections

# 安全归并重复相簿（支持逗号分隔多源相簿）
./dist/图桥.app/Contents/MacOS/PictureBridge --merge-album "source_album" --into "target_album"
```

更多防重机制与实机验收细节请参阅 [VALIDATION.md](./VALIDATION.md)。

---

<p align="center">
  如果你也需要在多台 Mac 与 iPhone 之间优雅同步截图，欢迎点一颗 ⭐ <b>Star</b>！<br/>
  If PictureBridge keeps your Mac screenshots effortlessly synced with Apple Photos, please leave a ⭐ <b>Star</b>!
</p>
