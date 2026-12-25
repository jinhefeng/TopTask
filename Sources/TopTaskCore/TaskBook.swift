import Foundation

public enum PriorityAxis: String, CaseIterable, Codable, Sendable {
    case importance, urgency
}

public enum TaskStatus: String, Codable, Sendable {
    case open, completed, cancelled
}

public struct TaskRecord: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var title: String
    public var detail: String
    public var due: Date?
    public var createdAt: Date
    public var finishedAt: Date?
    public var cancelledAt: Date?
    public var status: TaskStatus
    public var important: Bool
    public var urgent: Bool
    public init(id: UUID = UUID(), title: String, detail: String = "", due: Date? = nil, createdAt: Date = Date(), important: Bool, urgent: Bool) {
        self.id = id
        self.title = title
        self.detail = detail
        self.due = due
        self.createdAt = createdAt
        self.finishedAt = nil
        self.cancelledAt = nil
        self.status = .open
        self.important = important
        self.urgent = urgent
    }
    public func high(_ axis: PriorityAxis) -> Bool { axis == .importance ? important : urgent }
}

public struct RankPlacement: Equatable, Sendable {
    public var high: Bool
    /// Optional row to insert before in the selected partition. Nil means end of partition.
    public var before: UUID?
    public init(high: Bool, before: UUID? = nil) { self.high = high; self.before = before }
}

public enum BookError: Error, Equatable {
    case emptyTitle, missingTask, invalidPlacement, duplicateTask, corruptBook
}

public struct TaskBook: Codable, Equatable, Sendable {
    public private(set) var tasks: [TaskRecord] = []
    public private(set) var importance: [UUID] = []
    public private(set) var urgency: [UUID] = []
    public init() {}

    public func record(_ id: UUID) -> TaskRecord? { tasks.first { $0.id == id } }
    public func ordered(_ axis: PriorityAxis) -> [TaskRecord] {
        (axis == .importance ? importance : urgency).compactMap(record)
    }
    public var pending: [TaskRecord] { ordered(.importance) }
    public var topTen: [TaskRecord] { Array(pending.prefix(10)) }
    public var history: [TaskRecord] {
        tasks.filter { $0.status != .open }.sorted {
            ($0.finishedAt ?? $0.cancelledAt ?? $0.createdAt) > ($1.finishedAt ?? $1.cancelledAt ?? $1.createdAt)
        }
    }
    /// Completed rows remain historical: they never acquire priority ranks,
    /// never include cancelled tasks, and use actual completion order.
    public var completed: [TaskRecord] {
        history.filter { $0.status == .completed }
    }
    public func completedQuadrant(important: Bool, urgent: Bool) -> [TaskRecord] {
        completed.filter { $0.important == important && $0.urgent == urgent }
    }
    public func quadrant(important: Bool, urgent: Bool, sortedBy axis: PriorityAxis = .importance) -> [TaskRecord] {
        ordered(axis).filter { $0.important == important && $0.urgent == urgent }
    }
    public func rank(_ id: UUID, _ axis: PriorityAxis) -> Int? {
        (axis == .importance ? importance : urgency).firstIndex(of: id).map { $0 + 1 }
    }
    public func placementForCurrent(_ id: UUID, _ axis: PriorityAxis) -> RankPlacement? {
        let list = ordered(axis)
        guard let idx = list.firstIndex(where: { $0.id == id }) else { return nil }
        let high = list[idx].high(axis)
        let next = list.dropFirst(idx + 1).first { $0.high(axis) == high }
        return RankPlacement(high: high, before: next?.id)
    }

    public mutating func add(title: String, detail: String, due: Date?, important: RankPlacement, urgent: RankPlacement, id: UUID = UUID(), now: Date = Date()) throws -> UUID {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw BookError.emptyTitle }
        guard record(id) == nil else { throw BookError.duplicateTask }
        var next = self
        next.tasks.append(TaskRecord(id: id, title: clean, detail: detail, due: due, createdAt: now, important: important.high, urgent: urgent.high))
        try next.move(id, axis: .importance, placement: important)
        try next.move(id, axis: .urgency, placement: urgent)
        self = next
        return id
    }

    public mutating func edit(_ id: UUID, title: String, detail: String, due: Date?, importance imp: RankPlacement, urgency urg: RankPlacement) throws {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw BookError.emptyTitle }
        guard let idx = tasks.firstIndex(where: { $0.id == id && $0.status == .open }) else { throw BookError.missingTask }
        var next = self
        next.tasks[idx].title = clean
        next.tasks[idx].detail = detail
        next.tasks[idx].due = due
        try next.move(id, axis: .importance, placement: imp)
        try next.move(id, axis: .urgency, placement: urg)
        self = next
    }

    public mutating func move(_ id: UUID, axis: PriorityAxis, placement: RankPlacement) throws {
        guard let idx = tasks.firstIndex(where: { $0.id == id && $0.status == .open }) else { throw BookError.missingTask }
        if placement.before == id {
            // Dropping on oneself is a no-op, not an implicit priority change.
            guard tasks[idx].high(axis) == placement.high else { throw BookError.invalidPlacement }
            return
        }
        var order = axis == .importance ? importance : urgency
        order.removeAll { $0 == id }
        let insert: Int
        if let before = placement.before {
            guard let p = order.firstIndex(of: before), let row = record(before), row.high(axis) == placement.high else { throw BookError.invalidPlacement }
            insert = p
        } else if placement.high {
            insert = order.firstIndex { record($0)?.high(axis) == false } ?? order.endIndex
        } else {
            insert = order.endIndex
        }
        order.insert(id, at: insert)
        if axis == .importance { tasks[idx].important = placement.high; importance = order }
        else { tasks[idx].urgent = placement.high; urgency = order }
    }

    /// An explicit row or tail drop reorders the displayed axis.
    /// An empty quadrant drop changes only the classifications that differ.
    public mutating func moveToQuadrant(_ id: UUID, important: Bool, urgent: Bool, before: UUID?, sortedBy axis: PriorityAxis = .importance) throws {
        guard let row = record(id), row.status == .open else { throw BookError.missingTask }
        if before == id { return }
        if let before {
            guard let target = record(before), target.status == .open, target.important == important, target.urgent == urgent else { throw BookError.invalidPlacement }
        }
        let targetRows = quadrant(important: important, urgent: urgent, sortedBy: axis).filter { $0.id != id }
        let high = axis == .importance ? important : urgent
        let other: PriorityAxis = axis == .importance ? .urgency : .importance
        let otherHigh = other == .importance ? important : urgent
        var next = self
        if let before {
            try next.move(id, axis: axis, placement: .init(high: high, before: before))
        } else if let last = targetRows.last {
            // End of this quadrant, not end of the whole high/low tier.
            let order = ordered(axis).filter { $0.id != id }
            let following = order.firstIndex(where: {$0.id == last.id}).flatMap { index in
                order.dropFirst(index+1).first(where: {$0.high(axis) == high})
            }
            try next.move(id, axis: axis, placement: .init(high: high, before: following?.id))
        } else if row.high(axis) != high {
            try next.move(id, axis: axis, placement: .init(high: high))
        }
        if row.high(other) != otherHigh {
            try next.move(id, axis: other, placement: .init(high: otherHigh, before: before))
        }
        self = next
    }

    public mutating func finish(_ id: UUID, cancelled: Bool = false, now: Date = Date()) throws {
        guard let idx = tasks.firstIndex(where: { $0.id == id && $0.status == .open }) else { throw BookError.missingTask }
        tasks[idx].status = cancelled ? .cancelled : .completed
        tasks[idx].finishedAt = cancelled ? nil : now
        tasks[idx].cancelledAt = cancelled ? now : nil
        importance.removeAll { $0 == id }; urgency.removeAll { $0 == id }
    }
    public mutating func reopen(_ id: UUID, importance imp: RankPlacement, urgency urg: RankPlacement) throws {
        guard let idx = tasks.firstIndex(where: { $0.id == id && $0.status != .open }) else { throw BookError.missingTask }
        var next = self
        next.tasks[idx].status = .open; next.tasks[idx].finishedAt = nil; next.tasks[idx].cancelledAt = nil
        try next.move(id, axis: .importance, placement: imp)
        try next.move(id, axis: .urgency, placement: urg)
        self = next
    }

    public func validate() throws {
        let ids = tasks.map(\.id)
        guard Set(ids).count == ids.count, tasks.allSatisfy({ !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else { throw BookError.corruptBook }
        let active = Set(tasks.filter { $0.status == .open }.map(\.id))
        for axis in PriorityAxis.allCases {
            let order = axis == .importance ? importance : urgency
            guard Set(order) == active, order.count == active.count else { throw BookError.corruptBook }
            var low = false
            for id in order {
                guard let row = record(id) else { throw BookError.corruptBook }
                if !row.high(axis) { low = true }
                else if low { throw BookError.corruptBook }
            }
        }
        guard tasks.allSatisfy({ row in
            switch row.status {
            case .open: return row.finishedAt == nil && row.cancelledAt == nil
            case .completed: return row.finishedAt != nil && row.cancelledAt == nil
            case .cancelled: return row.finishedAt == nil && row.cancelledAt != nil
            }
        }) else { throw BookError.corruptBook }
    }
}

public struct BookPersistence {
    public var url: URL
    public init(url: URL) { self.url = url }
    public func load() throws -> TaskBook {
        if !FileManager.default.fileExists(atPath: url.path) { return TaskBook() }
        let book = try JSONDecoder().decode(TaskBook.self, from: Data(contentsOf: url))
        try book.validate()
        return book
    }
    public func save(_ book: TaskBook) throws {
        try book.validate()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let writer = JSONEncoder(); writer.outputFormatting = [.prettyPrinted, .sortedKeys]
        try writer.encode(book).write(to: url, options: .atomic)
    }
}


// The menu-bar window is intentionally sized for the task being performed.
// Independent of AppKit, so screen clamping and content bounds are testable.
public enum TraySurface { case top, quadrant, editor, detail, history }
public struct TrayDimensions: Equatable, Sendable {
    public let width: Double
    public let height: Double
    public init(width: Double, height: Double) { self.width = width; self.height = height }
}
public enum TraySizing {
    public static func ideal(_ surface: TraySurface, count: Int = 0, banner: Bool = false) -> TrayDimensions {
        let n = max(0,count)
        let extra: Double = banner ? 38 : 0
        switch surface {
        case .top:
            return TrayDimensions(width: 460, height: min(590, max(n == 0 ? 260 : 235, 150 + Double(min(n,10))*34) + extra))
        case .quadrant:
            // Budget for both quadrant headers, both drop targets and the
            // tray's own toolbar/footer *before* adding space for task rows.
            return TrayDimensions(width: 720, height: min(790, max(n == 0 ? 330 : 400, 300 + Double(min(n,20))*32) + extra))
        case .editor: return TrayDimensions(width: 720, height: min(800, 480 + Double(max(1,min(n,12)))*24 + extra))
        case .detail: return TrayDimensions(width: 430, height: 425 + extra)
        case .history: return TrayDimensions(width: 430, height: min(550, max(280, 145 + Double(min(n,10))*45) + extra))
        }
    }
    public static func quadrantRowHeights(available: Double, topCount: Int, bottomCount: Int) -> (Double, Double) {
        let total = max(0, available)
        let topN = max(0, topCount)
        let bottomN = max(0, bottomCount)
        let floor = min(76, total / 2)
        let a = floor + Double(topN)*32
        let b = floor + Double(bottomN)*32
        if a + b <= total {
            let slack = total - a - b
            // Empty rows stay compact and remain useful drop targets;
            // let populated rows use available space instead.
            let share = topN == 0 && bottomN == 0 ? 0.5 :
                topN == 0 ? 0 : bottomN == 0 ? 1 : Double(topN)/Double(topN+bottomN)
            let top = a + slack*share
            return (top, total-top)
        }
        let remaining = total - 2 * floor
        // Preserve all rows of the smaller non-empty partition where feasible;
        // only the overflowing partition needs to scroll.
        if topN > 0 && bottomN > 0 {
            if a <= total * 0.46 { return (a,total-a) }
            if b <= total * 0.46 { return (total-b,b) }
        }
        let demand = Double(topN+bottomN)
        let top = floor + (demand > 0 ? remaining * Double(topN) / demand : remaining / 2)
        return (top, total - top)
    }
    public static func fit(_ ideal: TrayDimensions, visible: TrayDimensions) -> TrayDimensions {
        TrayDimensions(width: min(ideal.width,max(1,visible.width-32)),
               height: min(ideal.height,max(1,visible.height-40)))
    }
}


// Fixed row metrics shared by SwiftUI and tests. Completed rows are strictly
// opportunistic: they never size a window or enter a scrolling active list.
public enum CompletionPanel: Sendable {
    case top, quadrant
    public static let activeRow: Double = 25
    public static let completedRow: Double = 24
    public static let tail: Double = 20
    public var completedSpacing: Double { self == .top ? 3 : 2 }
    public var sectionSpacing: Double { self == .top ? 3 : 4 }
    public func activeHeight(_ count: Int) -> Double {
        let n = max(0,count)
        switch self {
        case .top: return n == 0 ? 0 : Double(n)*(Self.activeRow+3)+Self.tail
        case .quadrant: return Self.tail + (n == 0 ? 0 : Double(n)*Self.activeRow+Double(n-1)*4+4)
        }
    }
    public func activeFits(available: Double, activeCount: Int) -> Bool {
        activeHeight(activeCount) <= max(0,available)
    }
    public func completedCount(available: Double, activeCount: Int, historyCount: Int) -> Int {
        guard available.isFinite, activeFits(available:available,activeCount:activeCount) else { return 0 }
        let gap = self == .top && activeCount == 0 ? 0.0 : sectionSpacing
        let remaining = available - activeHeight(activeCount) - gap
        guard remaining >= Self.completedRow else { return 0 }
        // Floor and cap before rendering. A completed row never partly fits.
        let limit = self == .top ? max(0,10-max(0,activeCount)) : max(0,historyCount)
        let count = floor((remaining + completedSpacing)/(Self.completedRow + completedSpacing))
        return min(max(0,historyCount),limit,Int(min(count,Double(Int32.max))))
    }
}

// One draft tile per axis: it is either unplaced or appears exactly once in
// the prospective order. Existing records retain their identities.
public struct RankPreviewRow: Identifiable, Equatable, Sendable {
    public let taskID: UUID?
    public let rank: Int
    public let high: Bool
    public var id: String { taskID?.uuidString ?? "draft" }
}
public enum RankPreview {
    public static func valid(_ placement: RankPlacement?, order: [TaskRecord], axis: PriorityAxis) -> RankPlacement? {
        guard let placement else { return nil }
        if let before = placement.before, !order.contains(where: {$0.id == before && $0.high(axis) == placement.high}) { return nil }
        return placement
    }
    public static func rows(order: [TaskRecord], axis: PriorityAxis, placement: RankPlacement?) -> [RankPreviewRow] {
        let placement = valid(placement,order:order,axis:axis)
        let insertion = placement.map { p in
            p.before.flatMap { id in order.firstIndex(where: {$0.id == id}) }
                ?? (p.high ? order.firstIndex(where: {!$0.high(axis)}) ?? order.count : order.count)
        }
        var entries: [(UUID?,Bool)] = order.map { ($0.id,$0.high(axis)) }
        if let insertion, let placement { entries.insert((nil,placement.high),at:insertion) }
        return entries.enumerated().map { n, entry in
            RankPreviewRow(taskID:entry.0,rank:n+1,high:entry.1)
        }
    }
}
