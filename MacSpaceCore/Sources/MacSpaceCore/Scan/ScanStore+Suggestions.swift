/// Ready-made findings built from the safety verdicts.
extension ScanStore {
    /// Leftovers, caches and installers worth at least `SafetyRules.suggestionMinSize`, safe or
    /// caution only, then large downloaded cloud files (`cloudCopies`), in that order; empty
    /// groups are omitted. May be called mid-scan (provisional). Never a folder the scan read only
    /// in part (`.partlyRead`, #85): its size is a floor, and the Trash always refuses it.
    public func suggestions() -> [Suggestion] {
        let home = SafetyTables.normalized(environment.home)
        let lib = home + "/Library"
        var seen = Set<NodeID>()

        func item(_ id: NodeID, reasons: Set<SafetyReason>) -> SuggestionItem? {
            let flags = tree.flags(id)
            guard !flags.contains(.removed), !flags.contains(.dataless), !flags.contains(.partlyRead),
                  tree.size(id) >= SafetyRules.suggestionMinSize else { return nil }
            let verdict = judged(id)
            guard verdict.level == .safe || verdict.level == .caution, reasons.contains(verdict.reason),
                  seen.insert(id).inserted else { return nil }
            return SuggestionItem(id: id, name: tree.name(id), path: tree.path(of: id),
                                  size: tree.size(id), verdict: verdict,
                                  preview: PreviewRules.availability(kind: tree.kind(id), flags: flags))
        }
        func children(ofFolder path: String, reasons: Set<SafetyReason>) -> [SuggestionItem] {
            guard let folder = tree.node(atPath: path) else { return [] }
            // In `children(of:)` order, but only those big enough to suggest get sorted: `item`
            // turns the others down before anything with a side effect.
            var candidates: [NodeID] = []
            tree.forEachChild(of: folder) { child in
                if tree.size(child) >= SafetyRules.suggestionMinSize { candidates.append(child) }
            }
            tree.sortLikeChildren(&candidates)
            return candidates.compactMap { item($0, reasons: reasons) }
        }

        let leftoverReasons: Set<SafetyReason> = [.leftover, .recentLeftover, .vendorLeftover, .leftoverLaunchAgent]
        let cacheReasons: Set<SafetyReason> = [.cacheOfApp, .cacheOfRunningApp, .appleCache]
        var leftovers: [SuggestionItem] = []
        for location in LibraryLocation.allCases {
            leftovers += children(ofFolder: lib + "/" + location.rawValue, reasons: leftoverReasons)
        }
        var caches = children(ofFolder: lib + "/" + LibraryLocation.caches.rawValue, reasons: cacheReasons)
        for root in SafetyTables.developerCaches(home: home) {
            guard let id = tree.node(atPath: root.path) else { continue }
            if judged(id).reason == .developerCache {
                if let found = item(id, reasons: [.developerCache]) { caches.append(found) }
            } else {
                caches += children(ofFolder: root.path, reasons: [.developerCache])
            }
        }
        let installers = installerIDs.compactMap { item($0, reasons: [.installer]) }

        // Large downloaded cloud files, under iCloud Drive (and the home folders it syncs) and the
        // File Providers' folders. A folder smaller than the minimum holds no file big enough.
        var cloudCopies: [SuggestionItem] = []
        let cloudRoots = [lib + "/Mobile Documents", lib + "/CloudStorage"]
            + environment.syncedHomeFolders.map(SafetyTables.normalized).sorted()
        var stack = cloudRoots.compactMap { tree.node(atPath: $0) }
        while let node = stack.popLast() {
            guard tree.size(node) >= SafetyRules.cloudCopyMinSize, !tree.flags(node).contains(.removed) else { continue }
            if tree.kind(node) == .directory {
                tree.forEachChild(of: node) { stack.append($0) }
            } else if tree.kind(node) == .file, let found = item(node, reasons: [.cloudSynced]) {
                cloudCopies.append(found)
            }
        }
        cloudCopies = Array(cloudCopies.sorted { $0.size > $1.size }.prefix(SafetyRules.cloudCopyMaxItems))

        return [(SuggestionKind.leftovers, leftovers), (.caches, caches), (.installers, installers),
                (.cloudCopies, cloudCopies)]
            .filter { !$0.1.isEmpty }
            .map { Suggestion(kind: $0.0, items: $0.1) }
    }
}
