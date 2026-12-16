import Foundation

/// Decisions are scoped to one scan. Deferrals follow unchanged proposals
/// across scans, but a changed source always needs a fresh decision.
public struct ReviewQueue: Sendable {
    public typealias Row = FolderAudit.Proposal
    public enum Stage: Sendable { case pending, later, done }
    public enum Outcome: Sendable { case copied, renamed, kept, trashed, skipped }
    public struct Receipt: Identifiable, Sendable {
        public let proposal: Row
        public let outcome: Outcome
        public var id: String { proposal.id }
    }

    public private(set) var pending = [Row]()
    public private(set) var later = [Row]()
    public private(set) var done = [Receipt]()
    public private(set) var stage = Stage.pending
    public private(set) var current: Row?
    public var total: Int { pending.count + later.count + done.count }
    public var remaining: [Row] {
        switch stage {
        case .pending: pending
        case .later: later
        case .done: []
        }
    }

    public init() {}

    public mutating func refresh(_ rows: [Row]) {
        let deferred = Dictionary(later.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        self = ReviewQueue()
        var renames = [Row]()
        for row in rows {
            if deferred[row.id] == row { later.append(row) }
            else if row.action == .rename { renames.append(row) }
            else { pending.append(row) }
        }
        pending += renames
    }

    public mutating func show(_ stage: Stage) {
        self.stage = stage
        current = nil
    }

    public mutating func review(_ row: Row) {
        guard remaining.contains(row) else { return }
        current = row
    }

    public mutating func postpone(_ row: Row) {
        guard stage == .pending, let index = pending.firstIndex(of: row) else { return }
        pending.remove(at: index)
        if row.action == .copy, let firstRename = later.firstIndex(where: { $0.action == .rename }) {
            later.insert(row, at: firstRename)
        } else {
            later.append(row)
        }
        if current == row { advance(from: index) }
    }

    public mutating func complete(_ row: Row, as outcome: Outcome) {
        guard current == row, let index = remaining.firstIndex(of: row) else { return }
        if stage == .pending { pending.remove(at: index) }
        else { later.remove(at: index) }
        done.append(Receipt(proposal: row, outcome: outcome))
        advance(from: index)
    }

    private mutating func advance(from index: Int) {
        current = remaining.indices.contains(index) ? remaining[index] : remaining.first
    }
}
