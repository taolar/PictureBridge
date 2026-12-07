import SwiftUI
import BridgeCore

private let accent=Color(red:0.12,green:0.48,blue:0.49)
private enum Page:String,CaseIterable {
    case overview="概览",folders="同步文件夹",history="导入记录",settings="设置"
    var icon:String {switch self{case .overview:return "square.grid.2x2";case .folders:return "folder";case .history:return "clock.arrow.circlepath";case .settings:return "slider.horizontal.3"}}
}

struct MainView:View {
    @ObservedObject var model:AppModel
    @State private var page=Page.overview
    var body:some View {
        HStack(spacing:0){
            VStack(alignment:.leading,spacing:28){
                HStack(spacing:11){
                    Image(systemName:"photo.on.rectangle.angled").font(.system(size:27,weight:.medium)).foregroundStyle(accent)
                    VStack(alignment:.leading,spacing:3){Text("图桥").font(.system(size:24,weight:.semibold));Text("连接图片与相册").font(.caption).foregroundStyle(.secondary)}
                }.padding(.top,16)
                VStack(spacing:7){ForEach(Page.allCases,id:\.self){item in
                    Button{page=item}label:{
                        Label(item.rawValue,systemImage:item.icon).font(.system(size:14,weight:page==item ? .semibold:.regular)).frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,13).padding(.vertical,11)
                    }.buttonStyle(.plain).foregroundStyle(page==item ? accent:Color.primary).background(page==item ? accent.opacity(0.10):.clear,in:RoundedRectangle(cornerRadius:10))
                }}
                Spacer()
                VStack(alignment:.leading,spacing:12){
                    Label(model.settings.paused ? "已暂停":"后台运行中",systemImage:model.settings.paused ? "pause.circle":"checkmark.circle").font(.caption).foregroundStyle(.secondary)
                    Button("打开苹果照片",systemImage:"arrow.up.right.square",action:model.openPhotos).buttonStyle(.plain).font(.caption).foregroundStyle(accent)
                    Text("关闭窗口后会继续同步").font(.system(size:11)).foregroundStyle(.tertiary)
                }
            }.padding(22).frame(width:190).background(Color(nsColor:.windowBackgroundColor))
            Divider()
            ScrollView{
                VStack(alignment:.leading,spacing:24){
                    header
                    switch page{case .overview:overview;case .folders:folders;case .history:history;case .settings:SettingsView(model:model)}
                    Text("图片导入 Mac 照片图库后，由 iCloud 照片继续同步到其他设备。").font(.caption).foregroundStyle(.secondary).frame(maxWidth:.infinity,alignment:.leading)
                }.padding(30).frame(maxWidth:1000,alignment:.leading).frame(maxWidth:.infinity)
            }.background(Color(nsColor:.controlBackgroundColor))
        }.tint(accent)
        .alert("需要处理",isPresented:Binding(get:{model.error != nil},set:{if !$0{model.error=nil}})){
            Button("知道了",role:.cancel){model.error=nil}
        }message:{Text(model.error ?? "")}
    }
    private var header:some View{
        HStack(alignment:.top){
            VStack(alignment:.leading,spacing:6){Text(page.rawValue).font(.system(size:27,weight:.semibold));Text("这台 Mac 的相簿 · \(model.settings.albumName)").font(.system(size:13)).foregroundStyle(.secondary)}
            Spacer()
            if model.snapshot.busy || model.snapshot.scanning {ProgressView().controlSize(.small).padding(.top,8)}
            Button(model.settings.paused ? "继续":"暂停",systemImage:model.settings.paused ? "play":"pause",action:model.pause).controlSize(.large)
        }
    }
    private var overview:some View{
        VStack(alignment:.leading,spacing:22){
            VStack(alignment:.leading,spacing:14){
                HStack{
                    Image(systemName:statusIcon).font(.system(size:29)).foregroundStyle(accent)
                    Spacer()
                    Text(model.settings.paused ? "已暂停":model.authorized ? "自动同步":"等待设置").font(.caption.weight(.medium)).padding(.horizontal,10).padding(.vertical,6).background(.white.opacity(0.6),in:Capsule())
                }
                Text(model.snapshot.message).font(.system(size:19,weight:.medium)).fixedSize(horizontal:false,vertical:true)
                if let date=model.snapshot.lastScan{Text("上次检查 \(date.formatted(date:.omitted,time:.standard))").font(.caption).foregroundStyle(.secondary)}
                HStack(spacing:12){
                    if !model.authorized{Button("授权照片图库",systemImage:"photo.badge.checkmark",action:model.requestPhotos).buttonStyle(.borderedProminent)}
                    Button("添加文件夹",systemImage:"plus",action:model.addFolders).buttonStyle(.bordered)
                    if model.authorized{Button("立即检查",systemImage:"arrow.clockwise",action:model.check)}
                }.controlSize(.large)
            }.padding(24).frame(maxWidth:.infinity,alignment:.leading).background(LinearGradient(colors:[accent.opacity(0.12),Color(red:0.83,green:0.89,blue:0.96).opacity(0.45)],startPoint:.topLeading,endPoint:.bottomTrailing),in:RoundedRectangle(cornerRadius:18))
            HStack(spacing:12){stat("已导入",value:model.snapshot.imported,icon:"checkmark.circle");stat("等待导入",value:model.snapshot.pending,icon:"tray.and.arrow.down");stat("需要处理",value:model.snapshot.attention,icon:"exclamationmark.circle")}
            if model.settings.folders.isEmpty{
                VStack(alignment:.leading,spacing:12){
                    Text("从一个文件夹开始").font(.headline)
                    Text("可以添加多个文件夹，系统截图和 Snipaste 图片可以放在一起。已有图片先补齐，新图片随后自动导入。").foregroundStyle(.secondary)
                    Text("先到“设置”为这台 Mac 取一个相簿名。另一台 Mac 可以使用自己的名字。").font(.callout).foregroundStyle(.secondary)
                }.card()
            }else{folderList}
            if model.snapshot.attention>0 {Button("查看需要处理的导入记录"){page = .history}.buttonStyle(.link)}
            VStack(alignment:.leading,spacing:9){
                Label("两端独立，原图保留",systemImage:"lock.shield").font(.headline)
                Text("本地删除不会删除相册图片；相册删除也不会删除本地原图，程序不会自动补回已导入后被删除的图片。").font(.callout).foregroundStyle(.secondary)
            }.card()
        }
    }
    private var statusIcon:String {model.settings.paused ? "pause.circle":model.snapshot.busy ? "arrow.down.circle":"photo.badge.arrow.down"}
    private func stat(_ title:String,value:Int,icon:String)->some View{
        VStack(alignment:.leading,spacing:12){HStack{Text(title).font(.caption).foregroundStyle(.secondary);Spacer();Image(systemName:icon).foregroundStyle(accent)};Text(value.formatted()).font(.system(size:29,weight:.semibold,design:.rounded)).monospacedDigit()}.card().frame(maxWidth:.infinity)
    }
    private var folders:some View{
        VStack(alignment:.leading,spacing:18){
            HStack{Text("首次添加时导入已有图片，以后只导入新加的图片。每个文件夹可单独选择是否包含子文件夹。").font(.callout).foregroundStyle(.secondary);Spacer();Button("添加",systemImage:"plus",action:model.addFolders).buttonStyle(.borderedProminent)}
            if model.settings.folders.isEmpty{Text("还没有同步文件夹").foregroundStyle(.secondary).padding(40).frame(maxWidth:.infinity).card()}else{folderList}
            Text("移除文件夹只会停止后续导入，已有图片和导入记录仍会保留。文件正在写入时，程序会等它稳定后再处理。").font(.caption).foregroundStyle(.secondary)
        }
    }
    private var folderList:some View{
        VStack(spacing:0){ForEach(model.settings.folders){folder in
            VStack(alignment:.leading,spacing:11){
                HStack(alignment:.top,spacing:12){
                    Image(systemName:"folder.fill").font(.system(size:24)).foregroundStyle(accent.opacity(0.7))
                    VStack(alignment:.leading,spacing:5){Text(URL(fileURLWithPath:folder.path).lastPathComponent).font(.system(size:14,weight:.semibold));Text(folder.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)}
                    Spacer()
                    Button{model.reveal(folder.path)}label:{Image(systemName:"arrow.up.forward.square")}.help("在访达中显示")
                    Button(role:.destructive){model.removeFolder(folder.id)}label:{Image(systemName:"minus.circle")}.help("停止同步这个文件夹")
                }
                Toggle("包含子文件夹",isOn:Binding(get:{folder.recursive},set:{model.recursive(folder.id,$0)})).toggleStyle(.checkbox).font(.caption).padding(.leading,36)
                if let text=model.snapshot.folderMessages[folder.id]{Label(text,systemImage:"exclamationmark.circle").font(.caption).foregroundStyle(.orange).textSelection(.enabled)}
            }.padding(18)
            if folder.id != model.settings.folders.last?.id{Divider().padding(.horizontal,18)}
        }}.background(Color(nsColor:.windowBackgroundColor),in:RoundedRectangle(cornerRadius:14)).overlay(RoundedRectangle(cornerRadius:14).stroke(.primary.opacity(0.06)))
    }
    private var history:some View{
        VStack(alignment:.leading,spacing:16){
            Text("保留最近 200 条记录供查看；完整导入记录会持续保存，重启后仍然有效。").font(.caption).foregroundStyle(.secondary)
            if model.snapshot.recent.isEmpty{Text("导入记录会出现在这里").foregroundStyle(.secondary).padding(45).frame(maxWidth:.infinity).card()}
            ForEach(model.snapshot.recent){record in
                VStack(alignment:.leading,spacing:9){
                    HStack(alignment:.top){
                        VStack(alignment:.leading,spacing:5){Text(record.importName).font(.system(size:13,weight:.medium)).lineLimit(2).textSelection(.enabled);Text(record.captureDate.formatted(date:.numeric,time:.standard)+" · "+record.dateSource).font(.caption).foregroundStyle(.secondary)}
                        Spacer()
                        Text(record.state.label).font(.caption.weight(.medium)).foregroundStyle(record.state == .imported ? accent:record.state == .failed || record.state == .uncertain ? .orange:.secondary)
                    }
                    if !record.message.isEmpty{Text(record.message).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)}
                    HStack{Button("显示原文件"){model.reveal(record.path)}.buttonStyle(.link);Spacer();if record.state == .failed || record.state == .uncertain{Button(record.state == .uncertain ? "核对并重试":"重试"){model.retry(record)}}}.font(.caption)
                }.card()
            }
        }
    }
}

private struct SettingsView:View{
    @ObservedObject var model:AppModel
    @State private var nickname=""
    @State private var zone=""
    var body:some View{
        VStack(alignment:.leading,spacing:20){
            VStack(alignment:.leading,spacing:15){
                Text("这台 Mac 的相簿").font(.headline)
                Text("每台 Mac 单独对应一个相簿。修改昵称时，会给本机原来的相簿改名。").font(.callout).foregroundStyle(.secondary)
                HStack{TextField("例如：工作 Mac",text:$nickname).textFieldStyle(.roundedBorder);Button("保存昵称"){model.modify{$0.nickname=nickname}}.disabled(nickname.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || nickname==model.settings.nickname)}
            }.card()
            VStack(alignment:.leading,spacing:14){
                Text("启动与后台显示").font(.headline)
                Toggle("登录后自动启动",isOn:Binding(get:{model.loginEnabled || model.loginNeedsApproval},set:model.setLogin))
                if model.loginNeedsApproval{Button("前往系统设置允许启动",action:model.openLoginSettings).foregroundStyle(.orange)}
                Toggle("登录启动时显示窗口",isOn:Binding(get:{model.settings.showWindowAtLogin},set:{value in model.modify{$0.showWindowAtLogin=value}}))
                Text("关闭后，开机登录只在后台同步；主动打开图桥仍会显示管理窗口。").font(.caption).foregroundStyle(.secondary)
                Divider()
                Toggle("显示菜单栏图标",isOn:Binding(get:{model.settings.showMenuBarIcon},set:{value in model.modify{$0.showMenuBarIcon=value}}))
                Text("关闭后继续后台同步。需要设置时，在访达或 Spotlight 中打开“图桥”。关闭管理窗口不会退出程序。").font(.caption).foregroundStyle(.secondary)
            }.card()
            VStack(alignment:.leading,spacing:14){
                HStack{Text("照片图库访问").font(.headline);Spacer();Text(model.authorized ? "已允许":"未允许").font(.caption).foregroundStyle(model.authorized ? accent:.secondary)}
                Text("用于创建本机相簿、导入图片并核对导入结果。iCloud 照片需在苹果照片中开启。").font(.callout).foregroundStyle(.secondary)
                HStack{if !model.authorized{Button("授权照片图库",action:model.requestPhotos)};Button("系统照片权限",action:model.openPhotoSettings);Button("打开苹果照片",action:model.openPhotos)}
            }.card()
            VStack(alignment:.leading,spacing:14){
                Text("截图时间").font(.headline)
                Text("优先取文件名里的截图时间，再读取图片原始拍摄时间。两者都缺失时使用文件创建时间，并在导入记录里注明。").font(.callout).foregroundStyle(.secondary)
                HStack{Text("文件名中的时间属于").font(.caption);TextField("Asia/Shanghai",text:$zone).textFieldStyle(.roundedBorder);Button("保存时区"){model.modify{$0.timeZoneID=zone}}.disabled(zone==model.settings.timeZoneID)}
                Text("修改时区只影响以后发现的图片，不会更改相册里已经导入的时间。").font(.caption).foregroundStyle(.secondary)
            }.card()
            VStack(alignment:.leading,spacing:12){
                Text("图桥 \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "开发版")").font(.headline)
                Text("相同内容的不同文件会照常导入。同名图片在导入时添加 _2、_3 区分，本地文件名和原图保持不变。PNG 上传副本附带独立识别信息，像素与画质不变，尽量减少“导入项目”记录。").font(.caption).foregroundStyle(.secondary)
                Button("导出诊断信息",action:model.exportDiagnostics)

            }.card()
        }.onAppear{nickname=model.settings.nickname;zone=model.settings.timeZoneID}
    }
}

private extension View{
    func card()->some View{self.padding(18).frame(maxWidth:.infinity,alignment:.leading).background(Color(nsColor:.windowBackgroundColor),in:RoundedRectangle(cornerRadius:14)).overlay(RoundedRectangle(cornerRadius:14).stroke(.primary.opacity(0.06)))}
}
