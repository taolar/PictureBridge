import AppKit
import Photos
import SwiftUI
import Combine
import Carbon
import Darwin
import BridgeCore

@main @MainActor enum PictureBridgeApp {
    static func main(){
        if CommandLine.arguments.dropFirst().first == "--export-original" {
            do {try OriginalExport.run(CommandLine.arguments);exit(0)}
            catch {fputs(error.localizedDescription+"\n",stderr);exit(1)}
        }
        if CommandLine.arguments.dropFirst().first == "--request-photo-access" {
            PHPhotoLibrary.requestAuthorization(for:.readWrite) { status in exit(status == .authorized ? 0 : 1) }
            RunLoop.main.run()
            return
        }
        if CommandLine.arguments.dropFirst().first == ImportDiagnostics.flag {
            exit(ImportDiagnostics.run(arguments: CommandLine.arguments))
        }
        if CommandLine.arguments.dropFirst().first == AlbumMaintenance.flag {
            AlbumMaintenance.run(arguments: CommandLine.arguments)
        }
        let app=NSApplication.shared
        let delegate=AppDelegate()
        app.delegate=delegate
        app.setActivationPolicy(.accessory)
        delegate.installMainMenu()
        withExtendedLifetime(delegate){app.run()}
    }
}

@MainActor final class AppDelegate:NSObject,NSApplicationDelegate,NSMenuDelegate{
    private var model:AppModel?
    private var window:NSWindow?
    private var statusItem:NSStatusItem?
    private var settingsObservation:AnyCancellable?
    private var lockFD:Int32 = -1
    private var terminating=false
    func installMainMenu(){
        let bar=NSMenu(),appItem=NSMenuItem(),appMenu=NSMenu(title:"图桥")
        let about=NSMenuItem(title:"关于图桥",action:#selector(NSApplication.orderFrontStandardAboutPanel(_:)),keyEquivalent:"");appMenu.addItem(about)
        appMenu.addItem(.separator())
        appMenu.addItem(NSMenuItem(title:"隐藏图桥",action:#selector(NSApplication.hide(_:)),keyEquivalent:"h"))
        appMenu.addItem(.separator())
        let quit=NSMenuItem(title:"退出图桥",action:#selector(quit),keyEquivalent:"q");quit.target=self;appMenu.addItem(quit)
        appItem.submenu=appMenu;bar.addItem(appItem)
        let editItem=NSMenuItem(),edit=NSMenu(title:"编辑")
        for (title,action,key) in [("撤销","undo:","z"),("剪切","cut:","x"),("复制","copy:","c"),("粘贴","paste:","v"),("全选","selectAll:","a")]{edit.addItem(NSMenuItem(title:title,action:NSSelectorFromString(action),keyEquivalent:key))}
        editItem.submenu=edit;bar.addItem(editItem)
        let windowItem=NSMenuItem(),windows=NSMenu(title:"窗口")
        windows.addItem(NSMenuItem(title:"关闭窗口",action:#selector(NSWindow.performClose(_:)),keyEquivalent:"w"))
        windows.addItem(NSMenuItem(title:"最小化",action:#selector(NSWindow.performMiniaturize(_:)),keyEquivalent:"m"))
        windowItem.submenu=windows;bar.addItem(windowItem)
        NSApp.mainMenu=bar;NSApp.windowsMenu=windows
    }
    func applicationDidFinishLaunching(_ notification:Notification){
        let launchEvent=NSAppleEventManager.shared().currentAppleEvent
        do{
            let support=FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("PictureBridge",isDirectory:true)
            try FileManager.default.createDirectory(at:support,withIntermediateDirectories:true)
            lockFD=open(support.appendingPathComponent("instance.lock").path,O_CREAT|O_RDWR,S_IRUSR|S_IWUSR)
            guard lockFD>=0,flock(lockFD,LOCK_EX|LOCK_NB)==0 else{
                NSRunningApplication.runningApplications(withBundleIdentifier:Bundle.main.bundleIdentifier ?? "").first{$0.processIdentifier != ProcessInfo.processInfo.processIdentifier}?.activate(options:.activateIgnoringOtherApps)
                NSApp.terminate(nil);return
            }
            let model=try AppModel(support:support);self.model=model
            settingsObservation=model.$settings.map(\.showMenuBarIcon).removeDuplicates().sink { [weak self] visible in
                self?.setMenuBarIconVisible(visible)
            }
            if LaunchPresentation.shouldShowWindow(settings:model.settings,event:launchEvent,arguments:CommandLine.arguments){showWindow()}
        }catch{
            let alert=NSAlert();alert.messageText="图桥未能启动";alert.informativeText=error.localizedDescription+"\n程序没有执行任何图片导入。";alert.runModal();NSApp.terminate(nil)
        }
    }
    private func setMenuBarIconVisible(_ visible:Bool){
        if !visible {
            if let statusItem { NSStatusBar.system.removeStatusItem(statusItem);self.statusItem=nil }
            return
        }
        guard statusItem==nil else{return}
        let status=NSStatusBar.system.statusItem(withLength:NSStatusItem.squareLength)
        status.button?.image=NSImage(systemSymbolName:"photo.badge.arrow.down",accessibilityDescription:"图桥") ?? NSImage(systemSymbolName:"photo",accessibilityDescription:"图桥")
        status.button?.image?.isTemplate=true;status.button?.toolTip="图桥 · 自动导入电脑图片"
        let menu=NSMenu();menu.delegate=self;status.menu=menu;statusItem=status
    }
    @objc func showWindow(){
        guard let model else{return}
        if window==nil{
            let w=NSWindow(contentRect:NSRect(x:0,y:0,width:1000,height:760),styleMask:[.titled,.closable,.miniaturizable,.resizable],backing:.buffered,defer:false)
            w.title="图桥";w.minSize=NSSize(width:900,height:640);w.center();w.isReleasedWhenClosed=false;w.isRestorable=false
            w.contentView=NSHostingView(rootView:MainView(model:model));window=w
        }
        window?.makeKeyAndOrderFront(nil);NSApp.activate(ignoringOtherApps:true)
    }
    func applicationShouldHandleReopen(_ sender:NSApplication,hasVisibleWindows flag:Bool)->Bool{showWindow();return true}
    func menuWillOpen(_ menu:NSMenu){
        menu.removeAllItems()
        guard let model else{return}
        let status=NSMenuItem(title:model.settings.paused ? "已暂停":model.snapshot.message,action:nil,keyEquivalent:"");status.isEnabled=false;menu.addItem(status)
        let counts=NSMenuItem(title:"已导入 \(model.snapshot.imported) · 等待 \(model.snapshot.pending) · 需处理 \(model.snapshot.attention)",action:nil,keyEquivalent:"");counts.isEnabled=false;menu.addItem(counts)
        menu.addItem(.separator())
        add(menu,"打开图桥",#selector(showWindow),",")
        add(menu,"立即检查",#selector(check),"")
        add(menu,model.settings.paused ? "继续导入":"暂停导入",#selector(pause),"")
        add(menu,"打开苹果照片",#selector(openPhotos),"")
        menu.addItem(.separator());add(menu,"退出图桥",#selector(quit),"q")
    }
    private func add(_ menu:NSMenu,_ title:String,_ action:Selector,_ key:String){let item=NSMenuItem(title:title,action:action,keyEquivalent:key);item.target=self;menu.addItem(item)}
    @objc func check(){model?.check()}
    @objc func pause(){model?.pause()}
    @objc func openPhotos(){model?.openPhotos()}
    @objc func quit(){NSApp.terminate(nil)}
    func applicationShouldTerminate(_ sender:NSApplication)->NSApplication.TerminateReply{
        guard let model,!terminating else{return .terminateNow}
        terminating=true
        Task{await model.shutdown();sender.reply(toApplicationShouldTerminate:true)}
        return .terminateLater
    }
}
