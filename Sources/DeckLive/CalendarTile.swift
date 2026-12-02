import EventKit
import Foundation

struct CalendarTile: Equatable {
    let heading: String
    let title: String
    var detail: String? = nil

    static let permission = Self(heading: "Calendar", title: "Allow access")
    static let empty = Self(heading: "Calendar", title: "No upcoming events", detail: "Next 30 days")

    static func nextEvent(in store: EKEventStore, after now: Date) -> EKEvent? {
        let end = Calendar.autoupdatingCurrent.date(byAdding: .day, value: 30, to: now)
            ?? now.addingTimeInterval(30 * 86_400)
        let predicate = store.predicateForEvents(withStart: now, end: end, calendars: nil)
        return nextEvent(from: store.events(matching: predicate), after: now)
    }

    static func nextEvent(from events: [EKEvent], after now: Date) -> EKEvent? {
        events.lazy.filter { event in
            guard let start = event.startDate else { return false }
            return start > now && event.status != .canceled &&
                !(event.attendees?.contains { $0.isCurrentUser && $0.participantStatus == .declined } ?? false)
        }.min {
            if $0.startDate != $1.startDate { return $0.startDate < $1.startDate }
            return ($0.title ?? "") < ($1.title ?? "")
        }
    }

    init(heading: String, title: String, detail: String? = nil) {
        self.heading = heading
        self.title = title
        self.detail = detail
    }

    init?(event: EKEvent, now: Date) {
        guard let start = event.startDate else { return nil }
        let today = Calendar.autoupdatingCurrent.isDate(start, inSameDayAs: now)
        heading = today ? "Today" : start.formatted(.dateTime.month(.abbreviated).day())
        let words = (event.title ?? "").split(whereSeparator: \.isWhitespace)
        title = words.isEmpty ? "Untitled event" : String(words.joined(separator: " ").prefix(120))
        detail = event.isAllDay ? "All day" : start.formatted(date: .omitted, time: .shortened)
    }
}
