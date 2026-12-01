import Foundation

/// Drops duplicate assistant turns. Measured on the real corpus (2026-12-01), **137,788 of 187,837
/// `message.id`s appear more than once**, and only 408 of those (0.3%) carry differing usage. The
/// rest are re-logs of one API response with the final usage on every copy, NOT streaming deltas;
/// keeping the largest copy instead of the earliest would add 0.35% to all-time work. Keep one per
/// id and never sum: summing roughly triples tokens and cost.
///
/// **This is defeated on purpose by a setting.** `MetricsStore.countRepeatedLogLines` (Settings →
/// "Count repeated log lines (match /stats)") passes `deduplicated: false` down to
/// `UsageScanner.scan`, which is a supported mode rather than a bug — so "the app dedups" is not
/// something a reader can assume from this file alone. `ScannerWiringTests` pins both directions.
public enum Deduplicator {

    /// Keep the first occurrence per `messageID`.
    ///
    /// `UsageScanner.merge` does **not** call this on the live path — it compacts its own array in
    /// place instead, because this returns a NEW array and holding two full copies of ~125k entries
    /// was a measurable part of the scan's peak. Kept as the readable statement of what dedup means,
    /// and as what the unit tests exercise.
    public static func deduplicated(_ entries: [UsageEntry]) -> [UsageEntry] {
        var seen = Set<MessageKey>()
        seen.reserveCapacity(entries.count)
        return entries.filter { seen.insert($0.messageID).inserted }
    }
}
