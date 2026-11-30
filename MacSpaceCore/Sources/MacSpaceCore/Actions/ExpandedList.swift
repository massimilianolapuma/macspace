/// The largest-items list expanded to every child of a folder ("Mostra tutti", #55), loaded in
/// pages (`ScanStore.childPage`). One request is in flight at a time; a reload (the tree changed)
/// supersedes it; a page from another tree state than the rows it would extend is not appended,
/// since its rows may overlap them or leave a gap: a reload is asked for instead.
public struct ExpandedList: Sendable {
    public struct Request: Sendable, Equatable {
        public let offset: Int
        public let limit: Int
        let generation: Int
        let isReload: Bool
    }

    public enum Outcome: Sendable, Equatable {
        /// The rows changed.
        case applied
        /// The answer to a superseded request: nothing changed.
        case dropped
        /// The page belongs to another tree state: reload.
        case needsReload
    }

    /// The rows loaded, in the list's order.
    public private(set) var rows: [NodeRow] = []
    /// The tree state `rows` come from (`ChildPage.revision`); nil before the first page.
    public private(set) var revision: Int?
    /// The highest index the screen has asked for.
    public private(set) var wanted = 0
    private var generation = 0
    private var inFlight: Request?

    public init() {}

    /// Asks for the rows through `index`, at least a `page` at a time; nil when they are loaded or a
    /// request is already in flight (ask again when it lands).
    public mutating func request(through index: Int, page: Int) -> Request? {
        wanted = max(wanted, index)
        guard inFlight == nil, rows.count <= wanted else { return nil }
        let request = Request(offset: rows.count, limit: max(page, wanted + 1 - rows.count),
                              generation: generation, isReload: false)
        inFlight = request
        return request
    }

    /// Asks again for every row loaded (at least a page), from the start; supersedes any request in
    /// flight.
    public mutating func reload(page: Int) -> Request {
        generation += 1
        let request = Request(offset: 0, limit: max(page, rows.count), generation: generation, isReload: true)
        inFlight = request
        return request
    }

    /// Takes the answer to `request`.
    public mutating func receive(_ page: ChildPage, for request: Request) -> Outcome {
        guard request == inFlight else { return .dropped }
        inFlight = nil
        if request.isReload {
            rows = page.rows
            revision = page.revision
            return .applied
        }
        guard rows.count == request.offset, revision == nil || revision == page.revision else { return .needsReload }
        rows += page.rows
        revision = page.revision
        return .applied
    }
}
