import Foundation

struct ActivityDashboardFilter: Equatable {
    var bundleID: String?
    var projectID: UUID?
    var category: ActivityCategory?
    var rating: ActivityRating?

    func includes(_ record: ActivityRecord) -> Bool {
        (bundleID == nil || bundleID == record.bundleID)
            && (projectID == nil || projectID == record.projectID)
            && (category == nil || category == record.category)
            && (rating == nil || rating == record.rating)
    }
}

/// Uma cópia dos ciclos ocupados, independente de atualizações posteriores do SwiftData.
struct ActivityLogSpan {
    let sessionID: UUID
    let projectID: UUID?
    let updatedAt: Date
    let interval: DateInterval

    static func spans(for sessions: [Session]) -> [Self] {
        sessions.flatMap { session in
            session.occupiedWorkIntervals.map { interval in
                Self(sessionID: session.id, projectID: session.project?.id,
                     updatedAt: session.updatedAt, interval: interval)
            }
        }.sorted { $0.interval.start < $1.interval.start }
    }
}

struct ActivityTimelineRow: Identifiable {
    struct ID: Hashable {
        let recordID: UUID
        let start: Date
    }

    enum Status {
        case missing, matching, recorded, divergent, conflict
    }

    let record: ActivityRecord
    let interval: DateInterval
    let source: ActivityLogSpan?
    let status: Status
    var id: ID { ID(recordID: record.id, start: interval.start) }
    var canReview: Bool { status == .missing || status == .divergent }
}

struct ActivityReport {
    struct Application: Identifiable {
        struct Key: Hashable {
            let bundleID: String
            let name: String
            let domain: String?
            let category: ActivityCategory
            let rating: ActivityRating
        }
        let id: Key
        let duration: TimeInterval
        var domain: String? { id.domain }
    }

    struct Category: Identifiable {
        let id: ActivityCategory
        let duration: TimeInterval
    }

    private(set) var rows: [ActivityTimelineRow] = []
    private(set) var reviewRows: [ActivityTimelineRow] = []
    private(set) var applications: [Application] = []
    private(set) var categories: [Category] = []
    private(set) var monitored: TimeInterval = 0
    private(set) var productive: TimeInterval = 0
    private(set) var neutral: TimeInterval = 0
    private(set) var unproductive: TimeInterval = 0
    private(set) var missing: TimeInterval = 0
    private(set) var divergent: TimeInterval = 0

    var productivity: Double? {
        let classified = productive + neutral + unproductive
        return classified > 0 ? productive / classified : nil
    }

    init(records: [ActivityRecord], interval: DateInterval, logs: [ActivityLogSpan] = [],
         filter: ActivityDashboardFilter = .init(), now: Date = .now) {
        var byApplication: [Application.Key: TimeInterval] = [:]
        var byCategory: [ActivityCategory: TimeInterval] = [:]
        var cursor = interval.start
        var active = [ActivityLogSpan]()
        var next = 0
        rows.reserveCapacity(records.count)

        // Cada amostra em primeiro plano tem um único dono, antes de aplicar os filtros.
        for record in records.sorted(by: { $0.start < $1.start }) where record.rating != .ignored {
            let start = max(record.start, cursor)
            let end = min(record.end, interval.end, now)
            guard end > start else { continue }
            cursor = end
            guard filter.includes(record) else { continue }
            let duration = end.timeIntervalSince(start)
            let key = Application.Key(bundleID: record.bundleID, name: record.appName, domain: record.domain,
                                      category: record.category, rating: record.rating)
            byApplication[key, default: 0] += duration
            byCategory[record.category, default: 0] += duration
            monitored += duration
            switch record.rating {
            case .productive: productive += duration
            case .neutral: neutral += duration
            case .unproductive: unproductive += duration
            case .unclassified, .ignored: break
            }

            // Percorre os ciclos em ordem uma única vez. Pausas e retomadas criam
            // fronteiras mesmo quando a janela ativa não mudou.
            active.removeAll { $0.interval.end <= start }
            while next < logs.count, logs[next].interval.start < end {
                if logs[next].interval.end > start { active.append(logs[next]) }
                next += 1
            }
            append(record, start: start, end: end, intersecting: active)
        }

        categories = byCategory.map { Category(id: $0.key, duration: $0.value) }.sorted {
            $0.duration == $1.duration ? $0.id.title < $1.id.title : $0.duration > $1.duration
        }
        applications = byApplication.map { Application(id: $0.key, duration: $0.value) }.sorted {
            if $0.duration != $1.duration { return $0.duration > $1.duration }
            return ($0.id.name, $0.domain ?? "", $0.id.category.title, $0.id.rating.title, $0.id.bundleID)
                < ($1.id.name, $1.domain ?? "", $1.id.category.title, $1.id.rating.title, $1.id.bundleID)
        }
    }

    private mutating func append(_ record: ActivityRecord, start: Date, end: Date, intersecting logs: [ActivityLogSpan]) {
        // A maioria das janelas cabe inteiramente em um ciclo ou em uma lacuna.
        if logs.isEmpty || (logs.count == 1 && logs[0].interval.start <= start && logs[0].interval.end >= end) {
            append(record, interval: DateInterval(start: start, end: end), matches: logs)
            return
        }
        var cuts = [start, end]
        for log in logs {
            if log.interval.start > start { cuts.append(log.interval.start) }
            if log.interval.end < end { cuts.append(log.interval.end) }
        }
        cuts.sort()
        for (a, b) in zip(cuts, cuts.dropFirst()) where a < b {
            let interval = DateInterval(start: a, end: b)
            let matches = logs.filter { $0.interval.start <= a && b <= $0.interval.end }
            append(record, interval: interval, matches: matches)
        }
    }

    private mutating func append(_ record: ActivityRecord, interval: DateInterval, matches: [ActivityLogSpan]) {
        let source = matches.count == 1 ? matches.first : nil
        let status: ActivityTimelineRow.Status
        if matches.isEmpty {
            status = .missing
            missing += interval.duration
        } else if matches.count > 1 {
            status = .conflict
        } else if let detected = record.projectID, let logged = source?.projectID {
            status = detected == logged ? .matching : .divergent
            if status == .divergent { divergent += interval.duration }
        } else {
            status = .recorded
        }
        let row = ActivityTimelineRow(record: record, interval: interval, source: source, status: status)
        rows.append(row)
        if row.canReview { reviewRows.append(row) }
    }
}
