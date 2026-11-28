/// A file of the scan that may have identical copies elsewhere in it (#42): big enough, not
/// protected, not cloud-only, counted once per file on disk. `DuplicateFinder` reads it.
public struct DuplicateCandidate: Sendable, Equatable {
    public let node: NodeID
    public let path: String
    public let device: Int32
    public let inode: UInt64
    public let level: SafetyLevel
    /// Below a folder that holds a `.git`: a copy here is shown but never ticked by default.
    public let inProject: Bool

    public init(node: NodeID, path: String, device: Int32, inode: UInt64, level: SafetyLevel, inProject: Bool) {
        self.node = node
        self.path = path
        self.device = device
        self.inode = inode
        self.level = level
        self.inProject = inProject
    }
}
