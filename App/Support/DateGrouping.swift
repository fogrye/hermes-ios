import Foundation
import HermesCore

/// Which date divider a chat belongs to.
nonisolated enum SessionSectionKey: Hashable, Sendable {
    case pinned
    case today
    case yesterday
    case previous7Days
    case previous30Days
    case month(year: Int, month: Int)
    case year(Int)
    /// No usable timestamp.
    case earlier
}

nonisolated struct SessionSection: Identifiable, Equatable, Sendable {
    var key: SessionSectionKey
    var title: String
    var sessions: [SessionSummary]

    var id: SessionSectionKey { key }
}

/// Pure grouping of the chat list: Pinned (backend order), then Today, Yesterday, Previous 7 days,
/// Previous 30 days, month names (current year) and years.
nonisolated enum DateGrouping {
    static func group(_ sessions: [SessionSummary], now: Date, calendar: Calendar) -> [SessionSection] {
        var pinned: [SessionSummary] = []
        var dated: [(offset: Int, session: SessionSummary)] = []
        for (offset, session) in sessions.enumerated() {
            if session.pinned { pinned.append(session) } else { dated.append((offset, session)) }
        }

        // Most recent first; the backend order breaks ties so equal timestamps never reshuffle.
        dated.sort { lhs, rhs in
            let l = activityDate(lhs.session) ?? .distantPast
            let r = activityDate(rhs.session) ?? .distantPast
            return l == r ? lhs.offset < rhs.offset : l > r
        }

        var sections: [SessionSection] = []
        if !pinned.isEmpty {
            sections.append(SessionSection(key: .pinned, title: "Pinned", sessions: pinned))
        }
        for (_, session) in dated {
            let key = key(for: activityDate(session), now: now, calendar: calendar)
            if let last = sections.last, last.key == key {
                sections[sections.count - 1].sessions.append(session)
            } else {
                sections.append(SessionSection(key: key, title: title(for: key, calendar: calendar), sessions: [session]))
            }
        }
        return sections
    }

    static func activityDate(_ session: SessionSummary) -> Date? {
        session.lastActive ?? session.startedAt
    }

    static func key(for date: Date?, now: Date, calendar: Calendar) -> SessionSectionKey {
        guard let date else { return .earlier }
        let startOfToday = calendar.startOfDay(for: now)
        if date >= startOfToday { return .today }
        guard let startOfYesterday = calendar.date(byAdding: .day, value: -1, to: startOfToday),
              let start7 = calendar.date(byAdding: .day, value: -7, to: startOfToday),
              let start30 = calendar.date(byAdding: .day, value: -30, to: startOfToday)
        else { return .earlier }
        if date >= startOfYesterday { return .yesterday }
        if date >= start7 { return .previous7Days }
        if date >= start30 { return .previous30Days }
        let components = calendar.dateComponents([.year, .month], from: date)
        let currentYear = calendar.component(.year, from: now)
        guard let year = components.year, let month = components.month else { return .earlier }
        return year == currentYear ? .month(year: year, month: month) : .year(year)
    }

    static func title(for key: SessionSectionKey, calendar: Calendar) -> String {
        switch key {
        case .pinned: "Pinned"
        case .today: "Today"
        case .yesterday: "Yesterday"
        case .previous7Days: "Previous 7 days"
        case .previous30Days: "Previous 30 days"
        case let .month(_, month): calendar.standaloneMonthSymbols[month - 1]
        case let .year(year): String(year)
        case .earlier: "Earlier"
        }
    }
}
