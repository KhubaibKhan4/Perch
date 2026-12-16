import Darwin
import Foundation

/// Reads the process list straight from the kernel (libproc / sysctl) instead of launching
/// `ps` and `lsof`, which cost far more CPU than the scan itself.
enum ProcessTable {
    struct Entry {
        let pid: Int32
        let ppid: Int32
        /// Short kernel name, at most 16 characters (e.g. "node", "claude").
        let comm: String
        let startedAt: Date
    }

    /// Every process the current user can see.
    static func all() -> [Entry] {
        var count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [Int32](repeating: 0, count: Int(count) + 64)
        count = pids.withUnsafeMutableBufferPointer {
            proc_listallpids($0.baseAddress, Int32($0.count * MemoryLayout<Int32>.size))
        }
        guard count > 0 else { return [] }
        var entries: [Entry] = []
        entries.reserveCapacity(Int(count))
        for pid in pids.prefix(Int(count)) where pid > 0 {
            if let info = bsdInfo(pid) {
                let comm = withUnsafeBytes(of: info.pbi_comm) { raw in
                    String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
                }
                entries.append(Entry(pid: pid, ppid: Int32(info.pbi_ppid), comm: comm,
                                     startedAt: Date(timeIntervalSince1970: TimeInterval(info.pbi_start_tvsec))))
            }
        }
        return entries
    }

    static func parent(of pid: Int32) -> Int32? {
        bsdInfo(pid).map { Int32($0.pbi_ppid) }
    }

    /// Full path of the executable.
    static func path(of pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let n = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return n > 0 ? String(cString: buffer) : nil
    }

    /// The process's current working directory.
    static func workingDirectory(of pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        return path.isEmpty ? nil : path
    }

    /// Total CPU time used so far, in seconds.
    static func cpuTime(of pid: Int32) -> Double? {
        var info = proc_taskinfo()
        let size = Int32(MemoryLayout<proc_taskinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size) == size else { return nil }
        // These are in Mach time units (nanoseconds on Intel, ticks on Apple silicon).
        let ticks = Double(info.pti_total_user + info.pti_total_system)
        return ticks * timebase / 1_000_000_000
    }

    /// The command line, e.g. "node /usr/local/bin/claude --resume".
    static func arguments(of pid: Int32) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return [] }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return [] }
        // Layout: argc, the executable path, padding NULs, then argc NUL-terminated arguments.
        let argc = buffer.withUnsafeBytes { $0.load(as: Int32.self) }
        var i = MemoryLayout<Int32>.size
        while i < size && buffer[i] != 0 { i += 1 }
        while i < size && buffer[i] == 0 { i += 1 }
        var args: [String] = []
        while args.count < argc && i < size {
            let start = i
            while i < size && buffer[i] != 0 { i += 1 }
            args.append(String(decoding: buffer[start..<i], as: UTF8.self))
            i += 1
        }
        return args
    }

    private static func bsdInfo(_ pid: Int32) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? info : nil
    }

    private static let timebase: Double = {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        return Double(tb.numer) / Double(tb.denom)
    }()
}
