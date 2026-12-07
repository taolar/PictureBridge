import AppKit
import SwiftUI
import Photos
import ServiceManagement
import BridgeCore

@MainActor final class AppModel:ObservableObject {
    @Published var settings:BridgeCore.Settings
    @Published var snapshot=EngineSnapshot()
    @Published var authorized=false
    @Published var loginEnabled=false
    @Published var loginNeedsApproval=false
    @Published var error:String?
    let journal:Journal
    let engine:SyncEngine
    let support:URL
    private let watcher=FolderWatcher()
    private var scopes:[URL]=[]
    private var timer:Timer?
    private var refreshing=false
    init(support:URL)throws {
        self.support=support
        let store=try Journal(url:support.appendingPathComponent("receipts.sqlite"))
        let initial=try store.loadSettings() ?? BridgeCore.Settings()
        journal=store;settings=initial
        try store.saveSettings(initial)
        engine=try SyncEngine(journal:store,photos:PhotoClient(),staging:support.appendingPathComponent("Staging",isDirectory:true),settings:initial)
        restoreAccess()
        watcher.onChange={[weak self] in Task { @MainActor in guard let self else{return};await self.engine.scan()}}
        updateWatcher()
        authorized=PHPhotoLibrary.authorizationStatus(for:.readWrite) == .authorized
        if settings.loginWanted {setLogin(true)} else {refreshLogin()}
        Task {await engine.start();await refresh()}
        timer=Timer.scheduledTimer(withTimeInterval:1.2,repeats:true){[weak self] _ in Task{@MainActor in await self?.refresh()}}
        NSWorkspace.shared.notificationCenter.addObserver(forName:NSWorkspace.didWakeNotification,object:nil,queue:.main){[weak self] _ in
            Task{@MainActor in guard let self else{return};await self.engine.scan()}
        }
    }
    private func restoreAccess() {
        var changed=false
        for i in settings.folders.indices {
            let folder=settings.folders[i]
            guard let data=folder.bookmark else{continue}
            do {
                var stale=false
                let url=try URL(resolvingBookmarkData:data,options:[.withSecurityScope,.withoutUI,.withoutMounting],relativeTo:nil,bookmarkDataIsStale:&stale)
                if url.startAccessingSecurityScopedResource(){scopes.append(url)}
                if FilePaths.canonical(url.path) != folder.path {settings.folders[i].path=FilePaths.canonical(url.path);changed=true}
                if stale {settings.folders[i].bookmark=try url.bookmarkData(options:.withSecurityScope,includingResourceValuesForKeys:nil,relativeTo:nil);changed=true}
            } catch {self.error="文件夹授权需要更新：\(folder.path)。请移除后重新添加；已有导入记录会保留。"}
        }
        if changed {do{try journal.saveSettings(settings);Task{await engine.update(settings)}}catch{self.error=error.localizedDescription}}
    }
    private func updateWatcher(){watcher.watch(settings.folders.filter(\.enabled).map(\.path))}
    func modify(_ change:(inout BridgeCore.Settings)->Void) {
        do {
            var value=try journal.loadSettings() ?? settings;change(&value)
            guard !value.albumName.isEmpty else{throw BridgeError("请填写这台 Mac 的相簿名")}
            guard TimeZone(identifier:value.timeZoneID) != nil else{throw BridgeError("截图时间的时区不正确，例如 Asia/Shanghai")}
            try journal.saveSettings(value);settings=value
            updateWatcher();Task{await engine.update(value)}
        } catch {self.error=error.localizedDescription}
    }
    func addFolders() {
        let panel=NSOpenPanel();panel.title="选择要自动导入的文件夹";panel.prompt="添加并同步"
        panel.canChooseDirectories=true;panel.canChooseFiles=false;panel.allowsMultipleSelection=true
        panel.message="文件夹中的全部图片会加入这台 Mac 的相簿。本地原图始终保留。"
        guard panel.runModal() == .OK else{return}
        var added:[WatchedFolder]=[]
        for raw in panel.urls {
            let url=raw.standardizedFileURL.resolvingSymlinksInPath()
            guard !settings.folders.contains(where:{$0.path==FilePaths.canonical(url.path)}) else{continue}
            // Do not allow watching our staging folder or a Photos library.
            guard !url.path.hasPrefix(support.path),!url.pathExtension.lowercased().hasSuffix("photoslibrary") else{error="请选择保存原始图片的文件夹";continue}
            do {
                let bookmark=try url.bookmarkData(options:.withSecurityScope,includingResourceValuesForKeys:nil,relativeTo:nil)
                if url.startAccessingSecurityScopedResource(){scopes.append(url)}
                added.append(WatchedFolder(path:url.path,bookmark:bookmark))
            } catch {self.error="无法保存文件夹访问授权：\(error.localizedDescription)"}
        }
        if !added.isEmpty {modify{$0.folders.append(contentsOf:added)}}
    }
    func removeFolder(_ id:UUID){modify{$0.folders.removeAll{$0.id==id}}}
    func recursive(_ id:UUID,_ on:Bool){modify{value in if let i=value.folders.firstIndex(where:{$0.id==id}){value.folders[i].recursive=on}}}
    func requestPhotos(){Task{
        let status=await PHPhotoLibrary.requestAuthorization(for:.readWrite)
        authorized=status == .authorized
        if authorized {await engine.scan()} else{error="需要允许访问照片图库，才能创建相簿并确认图片确实导入。"}
    }}
    func check(){Task{await engine.scan();await refresh()}}
    func pause(){modify{$0.paused.toggle()}}
    func retry(_ record:ImportRecord) {
        if record.state == .uncertain {
            let alert=NSAlert();alert.messageText="请先在相册核对这张图片";alert.informativeText="\(record.importName)\n上次导入结果不确定。确认相册里没有这张图片后，再重新导入，以免重复。"
            alert.addButton(withTitle:"确认未导入，重试");alert.addButton(withTitle:"取消")
            guard alert.runModal() == .alertFirstButtonReturn else{return}
        }
        Task{await engine.retry(record.id);await refresh()}
    }
    func refresh() async {
        guard !refreshing else{return};refreshing=true;defer{refreshing=false}
        do {
            snapshot=try await engine.snapshot()
            // The engine may have created a new album since the last UI change.
            if let latest=try journal.loadSettings(),latest.albumID != settings.albumID {settings.albumID=latest.albumID}
            authorized=PHPhotoLibrary.authorizationStatus(for:.readWrite) == .authorized
            refreshLogin()
        }catch{self.error=error.localizedDescription}
    }
    func setLogin(_ on:Bool) {
        do {
            if on && SMAppService.mainApp.status != .enabled && SMAppService.mainApp.status != .requiresApproval {try SMAppService.mainApp.register()}
            if !on && SMAppService.mainApp.status != .notRegistered {try SMAppService.mainApp.unregister()}
            modify{$0.loginWanted=on};refreshLogin()
        }catch{self.error="登录时启动设置未完成：\(error.localizedDescription)";refreshLogin()}
    }
    func refreshLogin(){
        loginEnabled=SMAppService.mainApp.status == .enabled
        loginNeedsApproval=SMAppService.mainApp.status == .requiresApproval
    }
    func openLoginSettings(){SMAppService.openSystemSettingsLoginItems()}
    func openPhotos(){NSWorkspace.shared.open(URL(fileURLWithPath:"/System/Applications/Photos.app"))}
    func openPhotoSettings(){if let url=URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Photos"){NSWorkspace.shared.open(url)}}
    func reveal(_ path:String){NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath:path)])}
    func exportDiagnostics(){
        let panel=NSSavePanel();panel.nameFieldStringValue="图桥诊断.txt"
        guard panel.runModal() == .OK,let url=panel.url else{return}
        do {
            let records=try journal.records(limit:500)
            let version=Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "开发版"
            let text="图桥 \(version)\n系统：\(ProcessInfo.processInfo.operatingSystemVersionString)\n照片权限：\(authorized)\n相簿：\(settings.albumName)\n状态：\(snapshot.message)\n\n文件夹\n"+settings.folders.map{"\($0.path) 子文件夹：\($0.recursive)"}.joined(separator:"\n")+"\n\n最近记录\n"+records.map{"\($0.state.label) | \($0.path) | \($0.importName) | \($0.dateSource) | \($0.message)"}.joined(separator:"\n")
            let collections=try ImportDiagnostics.report(assetIDs:records.compactMap(\.assetID))
            try (text+"\n\n照片公开接口的相簿能力（只读）\n"+collections+"\n").write(to:url,atomically:true,encoding:.utf8)
        }catch{self.error=error.localizedDescription}
    }
    func shutdown() async {timer?.invalidate();watcher.stop();await engine.shutdown();scopes.forEach{$0.stopAccessingSecurityScopedResource()}}
}
