import Darwin
import Foundation

/// Launch measurement: logs, once each, how long after the *process start*
/// (the kernel's start time, not the first line of our code) a startup
/// milestone was reached. Only milliseconds and a fixed milestone name are
/// logged. See docs/COLD_LAUNCH_QA.md.
@MainActor
enum LaunchTimeline {
    enum Milestone: String {
        case didFinishLaunching = "didFinishLaunching entered"
        case appReady = "app ready (didFinishLaunching returned)"
        case idleInteractionReady = "idle notch interaction ready (proximity monitor armed)"
        case captureArmed = "notification capture armed (AX observers attached)"
    }

    private static var reached: Set<Milestone> = []

    static func mark(_ milestone: Milestone) {
        guard reached.insert(milestone).inserted, let start = processStart else { return }
        let ms = Int((Date().timeIntervalSince(start) * 1000).rounded())
        Log.app.notice("[Launch] +\(ms, privacy: .public) ms \(milestone.rawValue, privacy: .public)")
    }

    /// The kernel's start time of this process.
    static let processStart: Date? = {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0 else { return nil }
        let time = info.kp_proc.p_un.__p_starttime
        return Date(timeIntervalSince1970: TimeInterval(time.tv_sec) + TimeInterval(time.tv_usec) / 1_000_000)
    }()
}
