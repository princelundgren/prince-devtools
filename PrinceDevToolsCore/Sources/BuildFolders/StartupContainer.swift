import Darwin
import DiskArbitration
import Foundation

enum StartupContainer {
    /// The home folder's device, or `nil` when its volume doesn't share the startup disk's APFS
    /// container or that can't be determined.
    static func homeDevice(home: String) -> dev_t? {
        guard let status = FileStatus(path: home),
              let container = apfsContainer(of: home),
              container == apfsContainer(of: "/")
        else { return nil }
        return status.identity.device
    }

    /// The BSD name of the whole disk under `path`'s volume, which for APFS is the container.
    private static func apfsContainer(of path: String) -> String? {
        var volume = statfs()
        guard statfs(path, &volume) == 0, string(volume.f_fstypename) == "apfs",
              let session = DASessionCreate(nil),
              let disk = DADiskCreateFromVolumePath(
                  nil, session, URL(fileURLWithPath: string(volume.f_mntonname), isDirectory: true) as CFURL),
              let whole = DADiskCopyWholeDisk(disk),
              let name = DADiskGetBSDName(whole)
        else { return nil }
        // `whole` owns the name.
        return withExtendedLifetime(whole) { String(cString: name) }
    }

    private static func string<Characters>(_ characters: Characters) -> String {
        withUnsafeBytes(of: characters) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
}
