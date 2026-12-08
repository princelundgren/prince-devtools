import Darwin
import Foundation

public struct ProcArgs: Equatable, Sendable {
    public let argv: [String]
    public let env: [String: String]

    public init(argv: [String], env: [String: String]) {
        self.argv = argv
        self.env = env
    }
}

/// Subprocess-free kernel process inspection via `KERN_PROCARGS2` and `libproc`.
public enum ProcArgsParser {
    /// Parses a raw `KERN_PROCARGS2` buffer into `argv` and `env` dictionaries.
    public static func parseProcArgs2(_ buffer: [UInt8]) -> ProcArgs? {
        guard buffer.count > MemoryLayout<Int32>.size else { return nil }
        let argc = buffer.withUnsafeBytes { Int($0.loadUnaligned(as: Int32.self)) }
        guard argc > 0 else { return nil }

        var cursor = MemoryLayout<Int32>.size
        let end = buffer.count
        // Skip exec_path and trailing NUL padding before argv[0].
        while cursor < end && buffer[cursor] != 0 { cursor += 1 }
        while cursor < end && buffer[cursor] == 0 { cursor += 1 }

        var entries: [String] = []
        while cursor < end {
            let start = cursor
            while cursor < end && buffer[cursor] != 0 { cursor += 1 }
            let string = String(decoding: buffer[start..<cursor], as: UTF8.self)
            entries.append(string)
            cursor += 1
            // Two consecutive NULs after envp mark the end of strings; only stop once past argv.
            if entries.count > argc && string.isEmpty {
                break
            }
        }

        let argvCount = min(argc, entries.count)
        let argv = Array(entries.prefix(argvCount))
        var env: [String: String] = [:]
        for entry in entries.dropFirst(argvCount) {
            guard !entry.isEmpty, let eqIndex = entry.firstIndex(of: "=") else { continue }
            let key = String(entry[..<eqIndex])
            let value = String(entry[entry.index(after: eqIndex)...])
            if !key.isEmpty {
                env[key] = value
            }
        }
        return ProcArgs(argv: argv, env: env)
    }

    public static func readProcArgs(pid: pid_t) -> ProcArgs? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) == 0,
              size > MemoryLayout<Int32>.size
        else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, UInt32(mib.count), &buffer, &size, nil, 0) == 0,
              size > MemoryLayout<Int32>.size
        else { return nil }
        return parseProcArgs2(Array(buffer.prefix(size)))
    }

    public static func readProcessCWD(pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) {
            String(cString: $0.bindMemory(to: CChar.self).baseAddress!)
        }
        return path.isEmpty ? nil : path
    }

    public static func readParentPID(pid: pid_t) -> pid_t? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_ruid == getuid()
        else { return nil }
        return pid_t(info.pbi_ppid)
    }

    /// Reads open regular-file and directory vnode paths for a specific user-owned PID.
    public static func readOpenVnodePaths(pid: pid_t) -> [String] {
        let wanted = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard wanted > 0 else { return [] }
        let stride = MemoryLayout<proc_fdinfo>.stride
        var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(wanted) / stride + 16)
        let bytes = descriptors.withUnsafeMutableBytes {
            proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count))
        }
        guard bytes > 0 else { return [] }

        var paths: [String] = []
        let count = Int(bytes) / stride
        for index in 0..<count {
            let fd = descriptors[index]
            guard fd.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) else { continue }
            var vnodeInfo = vnode_fdinfowithpath()
            let infoSize = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
            guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDVNODEPATHINFO, &vnodeInfo, infoSize) == infoSize else {
                continue
            }
            let path = withUnsafeBytes(of: vnodeInfo.pvip.vip_path) {
                String(cString: $0.bindMemory(to: CChar.self).baseAddress!)
            }
            if !path.isEmpty {
                paths.append(path)
            }
        }
        return paths
    }
}
