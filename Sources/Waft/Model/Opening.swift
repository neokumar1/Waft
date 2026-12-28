import Foundation
import os

/// The moments between starting Waft and seeing the Mac, for Instruments. A debug build also
/// prints them, in milliseconds since the process began, if WAFT_TIMES is set.
enum Opening {
    private static let signposter = OSSignposter(subsystem: "dev.waft.Waft", category: "Opening")

    static func mark(_ moment: StaticString) {
        signposter.emitEvent(moment)
        #if DEBUG
        guard ProcessInfo.processInfo.environment["WAFT_TIMES"] != nil else { return }
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var path = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        sysctl(&path, 4, &info, &size, nil, 0)
        let began = info.kp_proc.p_starttime
        let elapsed = Date.now.timeIntervalSince1970 - Double(began.tv_sec) - Double(began.tv_usec) / 1e6
        FileHandle.standardError.write(Data("\(moment) \(Int(elapsed * 1000))\n".utf8))
        #endif
    }
}
