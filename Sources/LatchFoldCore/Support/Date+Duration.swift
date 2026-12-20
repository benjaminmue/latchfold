import Foundation

extension Duration {
    /// Dauer in Sekunden als Gleitkommazahl, für die Rechnung mit `Date`.
    var timeInterval: TimeInterval {
        let (seconds, attoseconds) = components
        return TimeInterval(seconds) + TimeInterval(attoseconds) / 1e18
    }
}

extension Date {
    /// Zeitpunkt, der um `duration` nach diesem liegt.
    func advanced(by duration: Duration) -> Date {
        addingTimeInterval(duration.timeInterval)
    }
}
