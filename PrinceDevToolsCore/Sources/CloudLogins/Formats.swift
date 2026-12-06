import Foundation

/// Time left for tiles and notifications: narrow, at most two of days, hours and minutes, rounded
/// down (`"5h 13m"`). Under a minute it is `"<1m"` in every locale.
public func timeLeftText(_ remaining: TimeInterval, locale: Locale) -> String {
    if isUnderAMinute(remaining) { return "<1m" }
    return Duration.seconds(remaining).formatted(timeLeftStyle(width: .narrow, locale: locale))
}

/// Time left for VoiceOver: the same units in the wide style (`"5 hours, 13 minutes"`), and
/// `"less than a minute"` under a minute.
public func spokenTimeLeftText(_ remaining: TimeInterval, locale: Locale) -> String {
    if isUnderAMinute(remaining) { return "less than a minute" }
    return Duration.seconds(remaining).formatted(timeLeftStyle(width: .wide, locale: locale))
}

/// A time of day in `calendar`'s time zone, in the locale's shortened form (`"14:02"`).
public func clockTimeText(_ date: Date, locale: Locale, calendar: Calendar) -> String {
    date.formatted(
        Date.FormatStyle(
            date: .omitted, time: .shortened, locale: locale, calendar: calendar, timeZone: calendar.timeZone))
}

/// A time on another day for the middle of a sentence (`"tomorrow at 03:55"` or medium date + short
/// time), in `calendar`'s time zone.
public func dayAndTimeText(_ date: Date, locale: Locale, calendar: Calendar) -> String {
    dayAndTimeFormatter(isRelative: true, locale: locale, calendar: calendar).string(from: date)
}

/// `dayAndTimeText` after a verb, prefixing `"on "` before a non-relative date.
public func dayAndTimeAfterAVerbText(_ date: Date, locale: Locale, calendar: Calendar) -> String {
    let text = dayAndTimeText(date, locale: locale, calendar: calendar)
    let dated = dayAndTimeFormatter(isRelative: false, locale: locale, calendar: calendar).string(from: date)
    return text == dated ? "on \(text)" : text
}

/// A live check record for Settings and the Still valid sub-card (`"Checked 14:02 · valid"`).
public func liveCheckText(_ check: LiveCheckRecord, now: Date, locale: Locale, calendar: Calendar) -> String {
    let when = calendar.isDate(check.at, inSameDayAs: now)
        ? clockTimeText(check.at, locale: locale, calendar: calendar)
        : dayAndTimeText(check.at, locale: locale, calendar: calendar)
    let result = switch check.result {
    case .valid: "valid"
    case .invalid: "invalid"
    case .couldntCheck: "couldn't check"
    }
    return "Checked \(when) · \(result)"
}

/// A batch's progress (`"1 of 2"`).
public func batchProgressText(_ progress: BatchProgress) -> String {
    "\(progress.position) of \(progress.total)"
}

private func isUnderAMinute(_ remaining: TimeInterval) -> Bool {
    remaining > 0 && remaining < 60
}

private func timeLeftStyle(width: Duration.UnitsFormatStyle.UnitWidth, locale: Locale) -> Duration.UnitsFormatStyle {
    Duration.UnitsFormatStyle(
        allowedUnits: [.days, .hours, .minutes],
        width: width,
        maximumUnitCount: 2,
        fractionalPart: .hide(rounded: .down)
    ).locale(locale)
}

private func dayAndTimeFormatter(isRelative: Bool, locale: Locale, calendar: Calendar) -> DateFormatter {
    let formatter = DateFormatter()
    formatter.locale = locale
    formatter.calendar = calendar
    formatter.timeZone = calendar.timeZone
    formatter.dateStyle = .medium
    formatter.timeStyle = .short
    formatter.doesRelativeDateFormatting = isRelative
    formatter.formattingContext = .middleOfSentence
    return formatter
}
