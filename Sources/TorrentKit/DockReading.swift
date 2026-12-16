import Foundation

/// One pass over the same queue as the Mac app. SAB reports a single aggregate speed.
public struct DockReading: Equatable, Sendable {
    public enum Metric: String, CaseIterable, Sendable { case both, download, upload, eta }
    public private(set) var count = 0
    public private(set) var download: Int64 = 0
    public private(set) var upload: Int64 = 0
    private var remaining: Double = 0

    public init() {}

    public mutating func includeTorrent(_ transfer: Transfer) {
        guard transfer.job == nil else { return }
        download += max(0, transfer.rateDownload)
        upload += max(0, transfer.rateUpload)
        guard transfer.status == 4, transfer.percentDone < 0.999 else { return }
        count += 1
        remaining += max(0, transfer.leftUntilDone.map(Double.init)
            ?? Double(transfer.sizeWhenDone) * (1 - transfer.percentDone))
    }

    public mutating func includeUsenet(_ queue: SABQueue) {
        download += max(0, queue.bytesPerSecond)
        guard !queue.paused else { return }
        for job in queue.slots where job.status.lowercased() == "downloading" && job.progress < 0.999 {
            count += 1
            remaining += Double(job.remainingBytes ?? 0)
        }
    }

    public func lines(_ metric: Metric) -> (String, String?) {
        switch metric {
        case .both: ("↓ \(Self.rate(download))/s", "↑ \(Self.rate(upload))/s")
        case .download: ("↓ \(Self.rate(download))/s", nil)
        case .upload: ("↑ \(Self.rate(upload))/s", nil)
        case .eta: ("ETA", eta)
        }
    }

    private var eta: String {
        guard download > 0 else { return "Waiting…" }
        guard remaining > 0 else { return "Done" }
        let seconds = Int(min(Double(Int.max / 2), (remaining / Double(download)).rounded()))
        if seconds >= 3600 { return "\(seconds / 3600)h \(seconds % 3600 / 60)m" }
        return seconds >= 60 ? "\(seconds / 60)m" : "\(seconds)s"
    }

    static func rate(_ bytes: Int64) -> String {
        let value = Double(bytes)
        if bytes >= 1 << 30 { return String(format: "%.1fG", (value / 1_073_741_824 * 10).rounded() / 10) }
        if bytes >= 1 << 20 { return String(format: "%.1fM", (value / 1_048_576 * 10).rounded() / 10) }
        if bytes >= 1024 { return "\(Int((value / 1024).rounded()))K" }
        return "\(bytes)B"
    }
}
