/// Groups results that read the same, so identical rewrites show once.
public enum ResultGrouping {
    /// Equal once the outer whitespace is trimmed. Case still matters: a lowercase rewrite, which
    /// is what the IRC preset asks for, is a real difference.
    public static func key(for text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Positions grouped by equal keys. Each group sits where its first member is, so a result
    /// joining a group never moves the ones above it. A nil key never groups.
    public static func groups<Key: Hashable>(_ keys: [Key?]) -> [[Int]] {
        var groups: [[Int]] = []
        var groupOfKey: [Key: Int] = [:]
        for (position, key) in keys.enumerated() {
            if let key, let index = groupOfKey[key] {
                groups[index].append(position)
                continue
            }
            if let key { groupOfKey[key] = groups.count }
            groups.append([position])
        }
        return groups
    }
}
