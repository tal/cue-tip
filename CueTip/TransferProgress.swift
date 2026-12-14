import Foundation
import SwiftUI

/// How far a voice download is, and how fast it goes.
struct TransferProgress: Equatable {
    var received: Int64
    let total: Int64
    /// Nil until there is enough to measure.
    var bytesPerSecond: Double?

    var fraction: Double { total > 0 ? min(1, Double(received) / Double(total)) : 0 }

    /// "84 MB of 216 MB · 12.4 MB/s".
    var text: String {
        guard received < total else { return "Finishing…" }
        let amount = "\(Self.format(received)) of \(Self.format(total))"
        guard let bytesPerSecond else { return amount }
        return bytesPerSecond < 1_000 ? "\(amount) · Waiting for data…" : "\(amount) · \(Self.format(Int64(bytesPerSecond)))/s"
    }

    /// Just the speed, such as "12.4 MB/s", for a narrow place.
    var speedText: String {
        guard received < total else { return "Finishing…" }
        guard let bytesPerSecond else { return "Starting…" }
        return bytesPerSecond < 1_000 ? "Waiting…" : "\(Self.format(Int64(bytesPerSecond)))/s"
    }

    private static func format(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

/// The speed of a transfer over its last few seconds.
struct TransferSpeed {
    private static let window: TimeInterval = 5
    private static let shortest: TimeInterval = 0.9

    private var samples: [(date: Date, bytes: Int64)] = []

    /// Notes the bytes received so far and returns bytes per second, or nil when it is too early to tell.
    mutating func record(_ bytes: Int64, at date: Date) -> Double? {
        samples.append((date, bytes))
        // Keeps one sample at or beyond the window, so that the span covers all of it.
        while samples.count > 2, date.timeIntervalSince(samples[1].date) >= Self.window { samples.removeFirst() }
        guard let first = samples.first else { return nil }
        let elapsed = date.timeIntervalSince(first.date)
        guard elapsed >= Self.shortest else { return nil }
        return max(0, Double(bytes - first.bytes) / elapsed)
    }
}

/// A download's bar and percentage, with the button that cancels it.
struct TransferMeter: View {
    let progress: TransferProgress
    let cancel: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            ProgressView(value: progress.fraction).frame(width: 100)
            Text(progress.fraction.formatted(.percent.precision(.fractionLength(0))))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 40, alignment: .trailing)
            Button("Cancel", action: cancel)
        }
    }
}
