# 第一版验证记录

验证日期：2026-11-07。当前部署：用户 Applications 文件夹中的图桥 1.0.2。

- 22 项核心自动化测试全部通过，0 项失败。
- 覆盖截图时间与时区、无效日期、子文件夹、符号链接、重叠目录、同内容不同文件、同名后缀、移动与修改时间、原图不变、设置持久化、重启、暂停、照片被删除后不补回、中断恢复、尚未分配照片标识时中断、结果不确定时不盲目重发，以及批量失败后逐张处理。
- arm64 与 x86_64 通用二进制已生成，最低系统 macOS 13。签名和应用包结构检查通过，安装副本与分发副本的可执行文件内容一致。
- 已实际启动并检查管理窗口、设置页、文件夹选择器和子文件夹开关；登录后自动启动显示为开启。
- 使用临时目录实际验证系统文件监听：新增一张图片后约 3.49 秒进入等待队列，成功识别文件名中的截图时间。这是“发现并入队”的时间，不是 iCloud 上传时间。
- 强制结束后重开，临时文件夹授权书签、子文件夹设置及待处理记录正常恢复。
- 测试目录和测试导入记录已清理，应用保留在首次设置状态。

## 首次交付时的验证边界

首次交付时没有授予真实照片库权限，也没有向个人照片图库写入测试图片。之后用户自行完成授权并选择 Screenshot 文件夹，实测结果补充如下。iCloud 到手机的实际到达情况仍未直接验证，相簿改名也未在真实图库中测试。

另一台 Mac 尚未部署。ZIP 中仅含程序，不含本机文件夹书签和导入收据；第二台机器首次运行时需要独立授权并设置昵称和文件夹。

## “导入项目”差异调查

用户确认本次设置图桥后没有另行手动导入或合并重复项目。以下调查只读访问应用收据、照片数据库和系统日志，没有提交照片修改、删除或重导请求。

- 174 条收据均为 imported、attempts=1；对应 174 个照片资产全部仍在本机相簿 `mbp14-m3max`。174 个本地文件的 SHA-256 全部与首次导入时记录一致。
- 2026-11-07 00:46:12–00:46:18，图桥通过同一条 PhotoKit 路径创建图片。
- 164 张没有关联导入分组，来源为图桥；10 张关联导入分组，来源字段为 `com.apple.Photos`。
- 这 10 张所关联的云端原图（CloudMaster）带着 2026 年 7 月至 10 月的历史导入时间、旧文件名和旧导入批次标识。4 个本地导入分组的批次标识与这些云端历史标识逐一相同，数量为 7、1、1、1。
- Core Data 持久变更历史中，4 个导入分组的创建事务分别是 174391、174394、174399；发生于 00:47:36.576–00:47:37.573，事务上下文均为 `CPL library: -[PLCloudBatchDownloader handleIncomingBatch:]`。10 个受影响资产在该时段的更新也都来自相同云端下载上下文。系统日志同步记录了云端 master 变更下载。因此，这些分组由云端旧元数据回传触发，不是本轮手动导入或图桥额外导入触发。
- 这解释了本次显示差异；苹果内部选择保留哪套原图元数据的完整冲突算法没有公开，不能仅据此承诺今后所有图片都不出现。
- 本机公开 PhotoKit 检查：`.albumImported` 查询返回 0 个集合；对全部 174 张查找关联相簿，仅返回图桥创建的普通相簿。上述 4 个系统导入分组未通过这些公开集合查询暴露，未找到可仅移除它们而保留照片的公开操作。没有尝试修改私有数据库或调用私有接口。

1.0.1 保留原有导入路径，新增只读诊断能力，并改为从应用包读取版本号；没有宣称实现“隐藏导入项目”。22 项原有测试再次全部通过，双架构打包与签名校验通过。更新后 UI 确认照片访问仍获授权、登录自启开启、174 张已导入且等待/异常均为 0。

本次本地证据保存在 `diagnostics/`，不包含图片内容，不随分发 ZIP 打包。

## 1.0.2：减少旧导入记录回传（2026-11-07）

互联网核查：

- Apple 的公开 `PHAssetCreationRequest` / `PHAssetResourceCreationOptions` 没有控制“导入项目”成员关系的选项：https://developer.apple.com/documentation/photos/phassetcreationrequest 。
- osxphotos 的讨论提到直接改 SQLite，但没有验证清除 import session 能跨 iCloud 持续同步；作者验证的是时区字段，提问者之后报告 added date 仍不同步。不能把它当成可靠的云端清理方案：https://github.com/RhetTbull/osxphotos/discussions/941 。
- PNG 标准允许独立于图像数据的 tEXt 信息块：https://www.w3.org/TR/png-3/#11tEXt 。
- Apple 的“隐藏照片”也会从普通图库和相簿隐藏，不符合只消除“导入项目”的要求：https://support.apple.com/en-la/104987 。

临时对照实验使用 4 张人工生成的 384×256 PNG，不使用用户图片。先用私有创建字段给人工基准设置 Photos 来源和导入批次，再分别通过公开文件 URL、公开 Data、带标准 tEXt 识别信息的文件 URL 创建其余 3 张。基准不是一次真正的手动 UI 导入；先前 UI 导入尝试未提交。测试源码留在 diagnostics，不进入正式应用。

03:17 创建后到 03:24 的本机记录：

| 方式 | 云端原图记录 | 本地导入批次 |
| --- | --- | --- |
| 人工基准 | A | 805 |
| 原始文件 URL | 复用 A | 无 |
| 原始 Data | 复用 A | 无 |
| PNG 增加 tEXt | 独立 B，无旧批次 | 无 |

Photos 界面也仅显示 03:16 的 1 张人工基准。对照中的另外 3 张均未出现在导入项目。因此，这个实验确认了添加 tEXt 能阻断原图记录复用，**没有单独重现原始导入必定进入导入项目**；冲突结果受苹果同步机制影响，不能宣称 tEXt 是苹果认可或永久有效的隐藏开关。手机端显示尚未核验。

正式修改：只对已经复制和校验的 PNG 工作副本添加识别块，不重新编码，不写本地原图，不修改 Photos 数据库。识别值按相簿、收据和原始摘要稳定生成，重试不变；不同文件分别生成。现有信息块逐字节保留，校验不完整的文件在 PhotoKit 提交前明确失败。非 PNG 沿用原方式；不会自动重导任何既有照片。临时实验入口、私有查询与私有创建代码已从生产源文件移除。

验证：26 项自动化测试通过，包括新加的像素和原有块保留、原图不变、不同 Mac/文件标识分离、重试幂等、畸形 PNG 拒绝和非 PNG 不变。额外只读检查用户实际 174 张 PNG：所有原有块完整保留，附加标记后 ImageIO 均可解码。174 个本地原图的 SHA-256 仍与导入收据一致，截图时间全部相符。

替换前核验：10 张受影响照片均未隐藏、未收藏、无调整记录，且仅属于本机图桥相簿。清单保存在 `diagnostics/import-experiments/existing-assets-review.json`。用户确认系统删除弹窗后，4 张人工测试图均已进入最近删除，测试相簿已清理；未清空最近删除。1.0.2 已安装到用户 Applications 文件夹并实际启动，UI 显示版本正确、174 张已导入、等待与异常均为 0、照片授权与开机自启保持正常。10 张的替换清单保存在 `diagnostics/import-experiments/replacement-plan.json`。用户随后明确同意删除旧副本，执行结果见下。

本阶段 diagnostics 新增人工测试 PNG 及实验源码，不随应用 ZIP 分发。


## 10 张旧副本替换完成（2026-11-07 03:39，Asia/Shanghai）

用户确认：“处理是什么意思？你可以删除。”执行前再次说明先保留等效新副本，再将旧云端副本移到最近删除。本地原图不动。

- 从 Photos 实际导出 10 张旧原图，SHA-256 与本地原图完全一致；核对无标题、说明、关键词、位置或后期调整需要迁移。
- 通过生产版 PhotoClient / PNGUploadCopy 创建 10 张新副本，保留截图时间与本机相簿归属。再从 Photos 导出新原图，摘要与计划中的上传副本逐一一致；PNG 原有数据区块、尺寸与截图时间保持一致。
- 03:37:35 系统日志记录 `Transport successfully uploaded`（10 resources uploaded），并逐一将这 10 个新 CloudMaster 标为 uploaded。随后下载回传包含 10 个新 master / asset 的批次。回传后 10 张新资产均无 import session，且各自使用独立于旧副本的 cloud master。
- 云端检查通过后，仅通过公开 PhotoKit 将计划里的 10 个旧资产移到最近删除；没有清空最近删除，没有修改 Photos 内部数据库。应用导入收据逐一指向已验证的新资产，数量仍为 174，不会重复导入。
- 最终只读核对：本机相簿有 174 张有效图片；174 条导入收据均正常；当前这 174 张关联“导入项目”的数量为 0；174 个本地源文件摘要均未改变；10 张旧副本均处于最近删除。
- Photos“导入项目”界面原先 00:46 的四组（7、1、1、1）已消失，人工测试组也已清理。此时界面最新分组仍是用户原有的 11 月 5 日导入记录。
- 已移除临时维护入口、恢复并启动签名一致的正式 1.0.2。UI 显示 174 / 0 / 0，照片授权与开机自启正常。

证据：`replacement-progress.json`、`replacement-sync-log.txt`、`replacement-cloud-after-roundtrip.json`、`replacement-final-verification.json`（均在 diagnostics/import-experiments 中）。验证导出的图片只保存在本机 diagnostics，不随分发包发送。这里证明的是本次 Mac 和同步日志中的结果；手机界面未直接操作核验，也不构成对未来苹果系统行为的保证。

## 更早版本搜索与标记位置核验（2026-11-07）

用户要求找到更早匹配的照片并标出，供其自行删除。全库只读交叉搜索旧 CloudMaster 关联、原始文件名、截图时间和尺寸、ZINTERNALRESOURCE 资源指纹及原图稳定哈希，未找到另一套更早的照片资产。匹配结果仅包括这次刚替换掉、已处于最近删除的 10 张，以及保留的 10 张新副本；旧云端原图记录上仍有历史导入元数据。

未创建空的待删除相簿，也未将保留的新副本误标为旧图。用户可读清单在 `diagnostics/10张截图旧版本核对清单.txt`。搜索证据为 `older-matching-assets-search.json`、`older-matching-assets-secondary-search.json`、`older-matching-assets-fingerprint-search.json`。搜索包含本机系统图库所有资产行，包括隐藏、最近删除以及两个图库范围；未进行跨所有云端备份、其他离线照片图库的取证。

应明确区分历史云端原图记录与目前仍存在的照片项目；不能从前者推断图库里还存在可供删除的旧照片。

从 Photos 导出的 10 张新资源逐一解析确认：标记位于标准 tEXt 块、IEND 前，键名 PictureBridge-Resource-ID，值为 64 个十六进制字符。每张增加 102 字节，原有 PNG 区块逐字节一致，位置证据在 `png-marker-locations.json`。本程序用 SHA-256 生成标记；这不代表苹果使用相同算法或专门识别这一自定义键名。

Apple 的 [iCloud data security overview](https://support.apple.com/en-us/102651) 明确说明使用文件/照片校验值帮助去重和优化存储，并列出 Photos 的 raw byte checksum。本次“追加标准 PNG 文本块改变文件内容，从而避免复用旧云端原图记录”的解释与官方描述及实测结果一致；具体 CloudMaster 匹配、冲突合并和导入分组规则并未由该文档完整说明。PNG 文本块规范见 [W3C PNG 11.3.3.2](https://www.w3.org/TR/png-3/#11tEXt)。

## 相簿改名与日期排序（2026-11-07）

用户将昵称更新为 `screenshot-mbp14-2023`。核对应用保存的 nickname、Photos 相簿名和界面，三者已一致；沿用原来的相簿标识 CB1BEC52-29F3-4FF3-8520-32BB0B72584A/L0/040。PNG 独立标识按相簿标识生成，改名不会改变这部分输入。

重导的 10 张排在末尾，是因为普通相簿保留添加/自定义顺序。通过 Photos“显示 → 排序 → 最旧的排最前”切换为日期升序；界面中 7 月 16 日 03:29 的新副本回到 03:02 与 03:32 之间，末尾恢复为 11 月 6 日截图。只读核对排序键从 0 变为 1、升序为 1。此为 Photos 的持久日期排序设置，并未重写相簿的手动位置列表；其他设备若使用自定义排序显示，需要在该设备选择日期排序。未重导、移除、删除或修改图片。

随后正常退出并重开图桥，昵称、目标相簿、文件夹授权和同步状态保持；手动“立即检查”后仍为 174 / 0 / 0，没有重复导入。后台监听、照片授权与开机自启保持开启。174 张截图日期均与收据相符，原始文件摘要不变；相簿中这 174 张关联导入分组的数量仍为 0，Photos“导入项目”最新分组仍为原有的 11 月 5 日记录。

本轮使用已有 1.0.2，无程序代码改动。记录保存在 `diagnostics/album-name-sort-check.json`。本轮验证的是 Mac 的显示和运行状态，未直接检查 iPhone 排序设置。官方日期排序说明：https://support.apple.com/zh-cn/guide/photos/pht6d60a1f1/mac 。


### 2026-11-07 — Full chronological reimport (user requested)

Reimported the current 174 PNG screenshots through public PhotoKit, one awaited creation transaction per screenshot in strictly increasing capture-time order. Preserved the existing album ID/name, original filenames, capture dates, pixel dimensions, and the one favorite. Exported and SHA-256 verified all 174 old originals and 174 newly created originals before deleting any old copy. Cloud logs confirmed 164 new resource uploads; the other 10 reused the previously verified clean resources. Successful upload batches totaled 174 asset additions, followed by cloud pull; Photos displayed synced. All 174 new assets have no Imports membership/session, including after the cloud round trip.

After the user accepted the macOS deletion prompt, the exact 174 superseded assets were moved to Recently Deleted and all 174 receipts remapped. The album contains 174 active assets, and both actual album positions and added dates follow capture-time order. Local originals remain byte-identical; receipt fields other than assetID, filename reservations, and folder settings are unchanged. The maintenance harness was removed; installed app, distribution app, ZIP and stable source were restored to 1.0.2. Automatic sync and login start resumed; a fresh scan remained 174 imported, 0 pending, 0 attention. All 26 tests passed. Evidence and recovery backups: `diagnostics/full-reimport-20261107/`.


### 2026-11-07 — 1.0.3 quiet login and optional menu icon

Added persistent, independent settings for showing the window at login and showing the menu bar icon. The status item is created/removed immediately as the setting changes. Fixed launch detection to read the keyAEPropData enum from the open-application event; explicit Finder/Spotlight launches and reopen events remain able to show settings with both options off. The window opts out of automatic restoration. Existing settings decode without the new keys, preserving album ID, folder bookmarks, recursion, login preference and receipts.

31 tests passed: 26 prior tests, 2 settings migration/persistence tests, and 3 tests using actual NSAppleEventDescriptor fixtures for login/manual/service/background launch decisions. Signed arm64/x86_64 build installed at the existing application path with the same bundle ID/designated requirement. UI verified both options off, login start still on, settings retained after application restart, and Finder reopening successful with the icon hidden. Status remains 190 imported, 0 pending, 0 attention. Existing 190 receipts and previous settings are unchanged. No logout/reboot was performed; login behavior was tested using event fixtures. Evidence: `diagnostics/quiet-start-1.0.3/`.
