import Foundation
import os

/// One place for the handful of things worth knowing went wrong, and nothing that leaves the phone.
enum RoamedLog {
    private static let logger = Logger(subsystem: "dev.jackque.roamed", category: "roamed")

    static func warn(_ message: String, _ error: Error? = nil) {
        if let error {
            logger.warning("\(message, privacy: .public): \(String(describing: error), privacy: .public)")
        } else {
            logger.warning("\(message, privacy: .public)")
        }
    }
}

/**
 Local calendar dates, as the `daily_stat` table keys them.

 Deliberately the device's own time zone rather than UTC: "days out and about" means days as you
 lived them, and a 9pm walk in California is not the next day.
 */
enum LocalDate {

    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static let lock = NSLock()

    static func of(epochMillis: Int64) -> String {
        lock.lock(); defer { lock.unlock() }
        return formatter.string(from: Date(timeIntervalSince1970: Double(epochMillis) / 1000.0))
    }

    static func today() -> String {
        of(epochMillis: Int64(Date().timeIntervalSince1970 * 1000))
    }

    /**
     The window a local date covers, as epoch milliseconds: midnight to the next midnight.

     Built through `Calendar` rather than by adding 86,400,000, so the day a clock goes forward
     or back is still exactly one day long.
     */
    static func range(of date: String) -> (start: Int64, end: Int64)? {
        lock.lock()
        let midnight = formatter.date(from: date)
        lock.unlock()
        guard let midnight else { return nil }
        let start = Calendar.current.startOfDay(for: midnight)
        guard let next = Calendar.current.date(byAdding: .day, value: 1, to: start) else {
            return nil
        }
        return (
            Int64(start.timeIntervalSince1970 * 1000),
            Int64(next.timeIntervalSince1970 * 1000)
        )
    }

    /// The first of January, as a key the `date >= ?` query can compare against.
    static func startOfYear(_ now: Date = Date()) -> String {
        let year = Calendar.current.component(.year, from: now)
        return String(format: "%04d-01-01", year)
    }
}
