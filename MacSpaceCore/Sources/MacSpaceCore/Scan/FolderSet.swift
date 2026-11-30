/// A set of a tree's directories, by directory slot (`FileTree.directorySlot`): one bit each, so a
/// set of every folder of a whole disk costs a few hundred KB (#61).
struct FolderSet: Sendable, Equatable {
    private var words: [UInt64] = []
    /// How many slots are in the set.
    private(set) var count = 0

    init() {}

    /// Every slot in `0 ..< slots`.
    init(all slots: Int) {
        guard slots > 0 else { return }
        words = [UInt64](repeating: .max, count: (slots + 63) / 64)
        let extra = words.count * 64 - slots
        if extra > 0 { words[words.count - 1] >>= UInt64(extra) }
        count = slots
    }

    var isEmpty: Bool { count == 0 }

    func contains(_ slot: Int) -> Bool {
        guard slot >= 0, slot / 64 < words.count else { return false }
        return words[slot / 64] & (1 << UInt64(slot % 64)) != 0
    }

    mutating func insert(_ slot: Int) {
        guard slot >= 0 else { return }
        if slot / 64 >= words.count { words.append(contentsOf: repeatElement(0, count: slot / 64 - words.count + 1)) }
        let bit: UInt64 = 1 << UInt64(slot % 64)
        if words[slot / 64] & bit == 0 {
            words[slot / 64] |= bit
            count += 1
        }
    }

    mutating func remove(_ slot: Int) {
        guard slot >= 0, slot / 64 < words.count else { return }
        let bit: UInt64 = 1 << UInt64(slot % 64)
        if words[slot / 64] & bit != 0 {
            words[slot / 64] &= ~bit
            count -= 1
        }
    }
}
