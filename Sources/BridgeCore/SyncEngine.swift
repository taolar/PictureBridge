import Foundation

public actor SyncEngine {
    private let journal: Journal
    private let photos: any PhotoDestination
    private let staging: URL
    private var settings: Settings
    private var state=EngineSnapshot()
    private var scanning=false
    private var scanAgain=false
    private var pumping=false
    private var stopping=false
    private var recovered=false
    private var syncedAlbumName:String?
    private var stability:[String:(String,Date)]=[:]
    private var cycle: Task<Void,Never>?
    private var delayedScan: Task<Void,Never>?
    private var stopWaiters: [CheckedContinuation<Void,Never>]=[]
    private var batchSize=24
    public init(journal:Journal,photos:any PhotoDestination,staging:URL,settings:Settings) throws {
        self.journal=journal;self.photos=photos;self.staging=staging;self.settings=settings
        if settings.albumID != nil && !settings.albumName.isEmpty { self.syncedAlbumName = settings.albumName }
        try FileManager.default.createDirectory(at:staging,withIntermediateDirectories:true)
        // Staged files are disposable copies; receipts remain in the journal.
        for item in try FileManager.default.contentsOfDirectory(at:staging,includingPropertiesForKeys:nil) { try? FileManager.default.removeItem(at:item) }
    }
    public func start() {
        guard cycle==nil else { return }
        cycle=Task { [weak self] in
            while !Task.isCancelled {
                await self?.scan()
                try? await Task.sleep(nanoseconds:30_000_000_000)
            }
        }
    }
    public func update(_ value:Settings) {
        let nameChanged = value.albumName != settings.albumName
        settings=value
        if nameChanged { Task {await self.refreshAlbumName()} }
        if !value.paused { Task {await self.scan()} }
    }
    private func refreshAlbumName() async {
        guard !pumping,!stopping,let id=settings.albumID else{return}
        let name=settings.albumName
        guard !name.isEmpty, name != syncedAlbumName, await photos.authorized() else{return}
        do {
            let current=try await photos.ensureAlbum(id:id,name:name)
            if settings.albumID != current {settings.albumID=current;try journal.saveSettings(settings)}
            syncedAlbumName = name
        }catch{state.message="相簿名更新未完成：\(error.localizedDescription)"}
    }
    public func snapshot() throws -> EngineSnapshot {
        let counts=try journal.counts()
        state.imported=counts[.imported,default:0]
        state.pending=try journal.records(states:[.pending,.committing],limit:100_000).filter{isIncluded($0)}.count
        state.attention=counts[.failed,default:0]+counts[.uncertain,default:0]
        state.busy=pumping;state.scanning=scanning
        state.recent=try journal.records()
        return state
    }
    public func retry(_ id:Int64) async {
        do { try journal.retry(id:id);await scan() } catch {state.message=error.localizedDescription}
    }
    public func scan() async {
        guard !stopping else{return}
        if scanning || pumping {scanAgain=true;return}
        scanning=true;state.folderMessages=[:]
        defer {
            scanning=false
            if scanAgain {scanAgain=false;Task {await self.scan()}}
            completeStopIfReady()
        }
        guard !settings.paused else {state.message="已暂停，原图和相册中的图片均保留";return}
        do {
            if !recovered, await photos.authorized() {
                let unfinished=try journal.records(states:[.committing],limit:100_000)
                let existing=try await photos.existingAssets(unfinished.compactMap(\.assetID))
                for item in unfinished {
                    if let id=item.assetID,existing.contains(id) {try journal.finish(id:item.id,assetID:id)}
                    else {try journal.mark(id:item.id,state:.uncertain,message:"上次导入被中断，未能确认结果。请先在相册核对；确认未导入后再重试。")}
                }
                // 启动时做一次相簿归属自愈：若旧版曾误绑到顶层同名副本，自动并回并改绑 devices 下的规范相簿
                if let boundID=settings.albumID, !settings.albumName.isEmpty,
                   let canonical=try? await photos.ensureAlbum(id:boundID, name:settings.albumName) {
                    if settings.albumID != canonical {
                        settings.albumID=canonical
                        try journal.saveSettings(settings)
                    }
                    syncedAlbumName=settings.albumName
                }
                recovered=true
            }
            let roots=settings.folders.filter(\.enabled),zone=TimeZone(identifier:settings.timeZoneID) ?? .current
            if roots.isEmpty {state.message="添加文件夹，开始连接你的图片与相册";return}
            let previous = try journal.folderEntries()
            let byPath = Dictionary(uniqueKeysWithValues: previous.map { ($0.path, $0) })
            let byIdentity = Dictionary(previous.map { ($0.identity, $0) }, uniquingKeysWith: { first, _ in first })
            var visible: [String: Candidate] = [:]
            var completeRoots: [WatchedFolder] = []
            var folderErrors: [UUID: [String]] = [:]
            for root in roots {
                let excluded = staging.path
                let result = await Task.detached(priority: .utility) { FileScanner.scan(folder: root, excluding: [excluded]) }.value
                guard !stopping, !settings.paused, roots == settings.folders.filter(\.enabled) else { return }
                for file in result.candidates where visible[file.path] == nil { visible[file.path] = file }
                folderErrors[root.id] = result.errors
                if result.downloading > 0 {
                    state.folderMessages[root.id] = "\(result.downloading) 张图片等待下载到本机"
                } else if result.errors.isEmpty {
                    completeRoots.append(root)
                }
            }

            let identities = Set(visible.values.map(\.identity))
            var unstable = false
            for file in visible.values {
                guard !stopping, !settings.paused, roots == settings.folders.filter(\.enabled) else { return }
                // A continuously occupied name is already in the folder, including
                // an editor's atomic replacement. A rename followed by a new file
                // at the old name is different: the old identity is visible elsewhere.
                let entry = byIdentity[file.identity] ?? byPath[file.path].flatMap {
                    identities.contains($0.identity) ? nil : $0
                }
                if let entry, try journal.observe(file, entry: entry) { continue }
                let observed = stability[file.path]
                if observed?.0 != file.revision { stability[file.path] = (file.revision, Date()) }
                let stableFor = Date().timeIntervalSince(stability[file.path]?.1 ?? Date())
                if file.size <= 0 || (Date().timeIntervalSince(file.modified) < 1.2 && stableFor < 1.2) {
                    unstable = true
                    continue
                }
                do {
                    let (digest,time) = try await Task.detached(priority: .utility) {
                        try FileProcessor.inspect(file, timeZone: zone)
                    }.value
                    guard !stopping, !settings.paused, roots == settings.folders.filter(\.enabled) else { return }
                    try journal.enqueue(file, digest: digest, capture: time.date, source: time.source, existing: entry)
                    stability.removeValue(forKey: file.path)
                } catch {
                    folderErrors[file.folderID, default: []].append("\(URL(fileURLWithPath: file.path).lastPathComponent)：\(error.localizedDescription)")
                }
            }
            // Only a complete folder listing is evidence that a file disappeared.
            // Receipts survive removal, so an existing photo never needs a cloud reimport.
            try journal.forgetMissing(previous.filter { entry in
                visible[entry.path] == nil && completeRoots.contains { $0.includes(entry.path) }
            })
            stability = stability.filter { visible[$0.key] != nil }
            for (id, errors) in folderErrors where !errors.isEmpty {
                state.folderMessages[id] = "\(errors.count) 个问题 · \(errors.prefix(3).joined(separator: "；"))"
            }
            state.lastScan=Date()
            if unstable {
                delayedScan?.cancel();delayedScan=Task {[weak self] in
                    try? await Task.sleep(nanoseconds:2_000_000_000)
                    if !Task.isCancelled {await self?.scan()}
                }
            }
            if !(await photos.authorized()) {state.message="等待授权照片图库，已发现的图片会留在队列中";return}
            if !pumping {Task {await self.pump()}}
        } catch {state.message=error.localizedDescription}
    }
    private func pump() async {
        guard !pumping,!scanning,!stopping,!settings.paused,!settings.albumName.isEmpty else{return}
        pumping=true
        defer {
            pumping=false;completeStopIfReady()
            if scanAgain {scanAgain=false;Task {await self.scan()}}
            if settings.albumName != syncedAlbumName { Task{await self.refreshAlbumName()} }
        }
        guard await photos.authorized() else{return}
        do {
            while !stopping && !settings.paused {
                let pending=try journal.records(states:[.pending],limit:100_000).filter{isIncluded($0)}
                guard !pending.isEmpty else {
                    state.message=state.folderMessages.isEmpty ? "正在监听，新图片会自动导入" : "部分文件夹需要处理，请查看下方提示"
                    return
                }
                let name=settings.albumName
                guard !name.isEmpty else {state.message="请先填写这台 Mac 的相簿名";return}
                let album=try await photos.ensureAlbum(id:settings.albumID,name:name)
                if settings.albumID != album {
                    settings.albumID=album;try journal.saveSettings(settings)
                }
                syncedAlbumName=name
                var prepared:[PreparedImage]=[]
                // One Photos transaction for a batch reduces fragmented import work.
                // Photos decides how its Imports view groups these transactions.
                for item in pending.prefix(batchSize) {
                    if stopping || settings.paused {break}
                    do {
                        let image=try await Task.detached(priority:.utility) {try FileProcessor.stage(item,in:self.staging)}.value
                        // A folder can be removed while its file is being staged.
                        if isIncluded(item) {prepared.append(image)}
                        else {try? FileManager.default.removeItem(at:image.url.deletingLastPathComponent())}
                    } catch {try journal.mark(id:item.id,state:.failed,message:error.localizedDescription)}
                }
                guard !prepared.isEmpty else {continue}
                defer {for image in prepared {try? FileManager.default.removeItem(at:image.url.deletingLastPathComponent())}}
                if stopping || settings.paused {return}
                state.message="正在导入 \(prepared.count) 张图片到“\(name)”"
                do {
                    let journal=self.journal
                    // Persist an intent even before PhotoKit allocates IDs. A
                    // disk/receipt failure can never leave an auto-retryable row
                    // for a Photos transaction that might already have committed.
                    try journal.beginBatch(prepared.map{$0.record.id})
                    let ids=try await photos.importImages(prepared,albumID:album) {id,assetID in try journal.prepare(id:id,assetID:assetID)}
                    let existing=try await photos.existingAssets(Array(ids.values))
                    for item in prepared {
                        if let asset=ids[item.record.id],existing.contains(asset) {try journal.finish(id:item.record.id,assetID:asset)}
                        else {try journal.mark(id:item.record.id,state:.uncertain,message:"苹果已返回完成，但尚未核对到图片。请在相册确认后处理，程序不会自动重复提交。")}
                    }
                } catch {
                    // A successful Photos commit followed by a receipt error is
                    // recovered by its persisted placeholder ID, never blindly sent again.
                    let unfinished=try journal.records(states:[.committing],limit:100_000)
                    let live=try? await photos.existingAssets(unfinished.compactMap(\.assetID))
                    for image in prepared {
                        if let record=unfinished.first(where:{$0.id==image.record.id}),let id=record.assetID,live?.contains(id)==true {try journal.finish(id:record.id,assetID:id)}
                        else {
                            let uncertain=unfinished.contains(where:{$0.id==image.record.id}) && (live == nil || !(error is RejectedPhotoTransaction))
                            try journal.mark(id:image.record.id,state:uncertain ? .uncertain : .failed,message:error.localizedDescription)
                        }
                    }
                    if error is RejectedPhotoTransaction,live != nil,prepared.count>1 {
                        // PhotoKit rejected the atomic batch. Retry it once as
                        // individual requests so one unsupported file cannot block
                        // every otherwise valid picture in that batch.
                        batchSize=1
                        for image in prepared where image.record.attempts<2 {try journal.retry(id:image.record.id)}
                    }
                    state.message="本批导入未完成：\(error.localizedDescription)"
                    // Isolate a bad input so one unsupported picture does not
                    // indefinitely block other batches; failed inputs need explicit retry.
                }
            }
        } catch {recovered=false;state.message=error.localizedDescription}
    }
    private func isIncluded(_ record:ImportRecord) -> Bool {
        settings.folders.contains { $0.enabled && $0.includes(record.path) }
    }
    public func shutdown() async {
        stopping=true;cycle?.cancel();delayedScan?.cancel()
        if !pumping && !scanning {return}
        await withCheckedContinuation {stopWaiters.append($0)}
    }
    private func completeStopIfReady() {
        if stopping && !pumping && !scanning {
            let waiters=stopWaiters;stopWaiters=[];waiters.forEach{$0.resume()}
        }
    }
}
