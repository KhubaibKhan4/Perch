import AppKit
import EventKit
import SwiftUI

/// A calendar event reduced to what the island needs (also lets us render previews without real events).
struct Meeting: Identifiable, Equatable {
    let id: String
    let title: String
    let start: Date
    let end: Date
    let color: Color
    let joinURL: URL?
    let location: String?

    var isOngoing: Bool { start <= Date() && end > Date() }

    /// "in 4m", "Now", "10:30"
    func shortStatus(at now: Date = Date()) -> String {
        let mins = Int((start.timeIntervalSince(now) / 60).rounded(.up))
        if start <= now { return "Now" }
        if mins <= 60 { return "in \(mins)m" }
        return start.formatted(date: .omitted, time: .shortened)
    }
}

/// Reads upcoming events from the Mac's Calendar (with the user's permission).
final class CalendarWatcher: ObservableObject {
    static let shared = CalendarWatcher()

    @Published private(set) var meetings: [Meeting] = []
    @Published private(set) var status: EKAuthorizationStatus = EKEventStore.authorizationStatus(for: .event)
    /// For previews / renders.
    var overrideMeetings: [Meeting]?

    private let store = EKEventStore()
    private var timer: Timer?

    var isAuthorized: Bool { status == .fullAccess }
    var enabled: Bool { UserDefaults.standard.bool(forKey: Prefs.showMeetings) }

    /// A meeting starting within 10 minutes, or that started less than 10 minutes ago.
    var soon: Meeting? {
        guard enabled || overrideMeetings != nil else { return nil }
        let now = Date()
        return (overrideMeetings ?? meetings).first {
            $0.start.timeIntervalSince(now) <= 600 && now.timeIntervalSince($0.start) < 600 && $0.end > now
        }
    }

    func start() {
        status = EKEventStore.authorizationStatus(for: .event)
        NotificationCenter.default.addObserver(self, selector: #selector(reload), name: .EKEventStoreChanged, object: store)
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.reload() }
        reload()
    }

    func requestAccess() {
        store.requestFullAccessToEvents { [weak self] _, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.status = EKEventStore.authorizationStatus(for: .event)
                if self.isAuthorized { UserDefaults.standard.set(true, forKey: Prefs.showMeetings) }
                self.reload()
            }
        }
    }

    func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc func reload() {
        guard isAuthorized else { objectWillChange.send(); return }
        let now = Date()
        let predicate = store.predicateForEvents(withStart: now.addingTimeInterval(-3600),
                                                 end: now.addingTimeInterval(14 * 3600), calendars: nil)
        let events = store.events(matching: predicate)
            .filter { !$0.isAllDay && $0.endDate > now }
            .sorted { $0.startDate < $1.startDate }
            .prefix(8)
        meetings = events.map { e in
            Meeting(id: e.eventIdentifier ?? UUID().uuidString,
                    title: e.title ?? "Event",
                    start: e.startDate, end: e.endDate,
                    color: e.calendar.map { Color(nsColor: $0.color) } ?? .blue,
                    joinURL: Self.joinURL(in: [e.url?.absoluteString, e.location, e.notes]),
                    location: e.location)
        }
    }

    /// Finds a Zoom / Meet / Teams / Webex link in the event's URL, location or notes.
    static func joinURL(in fields: [String?]) -> URL? {
        let pattern = #"https://[^\s<>"']*(zoom\.us/(j|my)/|meet\.google\.com/|teams\.microsoft\.com/l/meetup-join|teams\.live\.com/meet|webex\.com/|whereby\.com/|meet\.jit\.si/|facetime\.apple\.com/join)[^\s<>"']*"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return nil }
        for text in fields.compactMap({ $0 }) {
            let range = NSRange(text.startIndex..., in: text)
            if let m = regex.firstMatch(in: text, range: range), let r = Range(m.range, in: text) {
                return URL(string: String(text[r]))
            }
        }
        return nil
    }

    func join(_ meeting: Meeting) {
        guard let url = meeting.joinURL else { return }
        NotchController.shared.collapse(restoreFocus: false)
        NSWorkspace.shared.open(url)
    }
}
