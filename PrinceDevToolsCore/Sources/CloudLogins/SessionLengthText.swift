import Foundation

/// Why the session length field doesn't store what was typed in it.
public enum SessionLengthRefusal: Error, Equatable, Sendable {
    /// Not a positive number of hours in the locale's number format.
    case notANumberOfHours
    /// Longer than `maximumSessionLength`.
    case tooLong
    /// Shorter than `minimumSessionLength`.
    case tooShort

    public var message: String {
        switch self {
        case .notANumberOfHours: "Enter a number of hours"
        case .tooLong: TimerError.sessionLengthTooLong.message
        case .tooShort: TimerError.sessionLengthUnderAMinute.message
        }
    }
}

/// What the session length field stores for `text`, a number of hours in `locale`'s format:
/// `nil` for empty text, which makes the session length unknown, else the length in seconds,
/// rounded to the nearest second.
/// - Throws: `.notANumberOfHours` for text that isn't a positive, finite number of hours, or one
///   under a second; `.tooShort` for a length under `minimumSessionLength`; `.tooLong` for one over
///   `maximumSessionLength`.
public func sessionLength(fieldText text: String, locale: Locale) throws(SessionLengthRefusal) -> TimeInterval? {
    guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
    guard let length = sessionLengthFromHours(text, locale: locale) else { throw .notANumberOfHours }
    do throws(TimerError) {
        return try checkedSessionLength(length)
    } catch .sessionLengthNotPositive {
        throw .notANumberOfHours
    } catch .sessionLengthUnderAMinute {
        throw .tooShort
    } catch {
        throw .tooLong
    }
}

/// `length` as a number of hours in `locale`'s format, as the session length field and Set
/// Timer's Custom… show it; empty when the length is unknown. Six fraction digits, so the text
/// reads back as the same whole seconds.
public func sessionLengthHoursText(_ length: TimeInterval?, locale: Locale) -> String {
    guard let length else { return "" }
    return (length / secondsPerHour).formatted(
        .number.grouping(.never).precision(.fractionLength(0...6)).locale(locale))
}

/// `text` as a finite number of hours in `locale`'s format, zero or less included, in seconds
/// rounded to the nearest, since a decimal number of hours such as a third is never exact; `nil`
/// otherwise.
func sessionLengthFromHours(_ text: String, locale: Locale) -> TimeInterval? {
    // A whole match, since parsing takes a leading number and ignores what follows it.
    let text = text.trimmingCharacters(in: .whitespaces)
    guard let hours = text.wholeMatch(of: FloatingPointFormatStyle<Double>(locale: locale))?.output,
          hours.isFinite
    else { return nil }
    let seconds = (hours * secondsPerHour).rounded()
    guard seconds.isFinite else { return nil }
    return seconds
}

private let secondsPerHour: TimeInterval = 3600
