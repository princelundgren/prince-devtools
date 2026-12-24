import System

/// Why a deletion didn't happen. Unless the case says otherwise, the folder is where it was.
public enum BuildFolderDeletionError: Error, Equatable, Sendable {
    /// It is no longer the folder that was scanned, or no longer a build folder.
    case changed
    /// Checked again just now; the scan's blocker may be out of date.
    case blocked(BuildFolderBlocker)
    /// Git tracks something inside it.
    case tracked
    /// Git didn't say cleanly that it tracks nothing there, or can't be asked about this path.
    case gitCheckFailed
    /// `Moving` or `Deleting`, or a folder above them, isn't a real folder that can be opened.
    case unusableCaches
    case moveFailed(Errno)
    /// Another folder was in its place when it was moved, and has been moved back.
    case replaced
    /// The move couldn't be finished or undone: whatever was moved is at `path`, in `Moving`, where
    /// nothing deletes it.
    case stranded(path: String)
}
