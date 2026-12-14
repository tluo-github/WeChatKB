import Foundation

/// The small amount of structure scenes (and 海印's `--meta`) need before
/// anything is pasted: who spoke, when the exported range started and ended,
/// and how many messages it holds.
public struct WeChatBatchInsights: Equatable, Sendable {
    public var senders: Set<String>
    public var start: Date?
    public var end: Date?
    public var messageCount: Int?

    public init(senders: Set<String> = [], start: Date? = nil, end: Date? = nil, messageCount: Int? = nil) {
        self.senders = senders
        self.start = start
        self.end = end
        self.messageCount = messageCount
    }

    public mutating func merge(_ other: WeChatBatchInsights) {
        senders.formUnion(other.senders)
        if let otherStart = other.start {
            start = min(start ?? otherStart, otherStart)
        }
        if let otherEnd = other.end {
            end = max(end ?? otherEnd, otherEnd)
        }
        if let otherCount = other.messageCount {
            messageCount = (messageCount ?? 0) + otherCount
        }
    }
}

public enum WeChatBatchInsightsReader {
    public static func read(
        urls: [URL],
        timeZone: TimeZone = .current,
        checkCancellation: () throws -> Void = {}
    ) throws -> WeChatBatchInsights {
        var result = WeChatBatchInsights()
        for url in urls where url.pathExtension.lowercased() == "zip" {
            try checkCancellation()
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            guard let transcript = try? WeChatNativeArchive.transcript(data, timeZone: timeZone, checkCancellation: checkCancellation) else { continue }
            var one = WeChatBatchInsights(start: transcript.start, end: transcript.end)
            if let records = transcript.records {
                one.senders = Set(records.map(\.sender).map(GroupName.normalizeSender).filter { !$0.isEmpty })
                one.messageCount = records.count
            }
            result.merge(one)
        }
        return result
    }
}
