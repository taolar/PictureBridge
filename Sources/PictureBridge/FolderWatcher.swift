import Foundation
import CoreServices

final class FolderWatcher {
    private var stream:FSEventStreamRef?
    private let queue = DispatchQueue.main
    private var work:DispatchWorkItem?
    var onChange:(()->Void)?
    func watch(_ paths:[String]) {
        stop()
        guard !paths.isEmpty else{return}
        var context=FSEventStreamContext(version:0,info:Unmanaged.passUnretained(self).toOpaque(),retain:nil,release:nil,copyDescription:nil)
        let callback:FSEventStreamCallback={_,info,_,_,_,_ in
            guard let info else{return}
            Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue().changed()
        }
        stream=FSEventStreamCreate(nil,callback,&context,paths as CFArray,FSEventStreamEventId(kFSEventStreamEventIdSinceNow),0.4,FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents|kFSEventStreamCreateFlagWatchRoot|kFSEventStreamCreateFlagNoDefer))
        if let stream {FSEventStreamSetDispatchQueue(stream,queue);FSEventStreamStart(stream)}
    }
    private func changed() {
        guard work == nil else { return }
        let item = DispatchWorkItem { [weak self] in
            self?.work = nil
            self?.onChange?()
        }
        work = item
        queue.asyncAfter(deadline: .now() + 0.3, execute: item)
    }
    func stop() {
        work?.cancel();work=nil
        if let stream {FSEventStreamStop(stream);FSEventStreamInvalidate(stream);FSEventStreamRelease(stream)}
        stream=nil
    }
    deinit {stop()}
}
