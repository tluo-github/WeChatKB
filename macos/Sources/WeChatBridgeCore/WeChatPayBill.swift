import Foundation

/// 微信支付账单中单条红包记录的方向。
public enum WeChatRedPacketDirection: String, Codable, Equatable, Sendable {
    case sent
    case received
}

/// 从微信支付账单导出的单条红包流水（已脱敏，不含银行卡号等无关信息）。
public struct WeChatRedPacketEntry: Codable, Equatable, Sendable {
    public let transactionTime: Date
    public let transactionType: String
    public let counterparty: String
    public let rawCounterparty: String
    public let direction: WeChatRedPacketDirection
    public let amountCents: Int64
    public let status: String
    public let transactionId: String
    public let merchantOrderId: String
    public let isGroup: Bool

    public init(
        transactionTime: Date,
        transactionType: String,
        counterparty: String,
        rawCounterparty: String,
        direction: WeChatRedPacketDirection,
        amountCents: Int64,
        status: String,
        transactionId: String,
        merchantOrderId: String,
        isGroup: Bool
    ) {
        self.transactionTime = transactionTime
        self.transactionType = transactionType
        self.counterparty = counterparty
        self.rawCounterparty = rawCounterparty
        self.direction = direction
        self.amountCents = amountCents
        self.status = status
        self.transactionId = transactionId
        self.merchantOrderId = merchantOrderId
        self.isGroup = isGroup
    }

    public var formattedAmount: String {
        let major = amountCents / 100
        let minor = abs(amountCents % 100)
        return String(format: "¥%lld.%02lld", major, minor)
    }

    public var isRefunded: Bool {
        status.contains("退款")
    }

    /// 用于合并去重的稳定主键。
    public var dedupeKey: String {
        let trimmed = transactionId.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        return "\(Int64(transactionTime.timeIntervalSince1970))|\(direction.rawValue)|\(amountCents)|\(counterparty)"
    }
}

/// 单次解析微信支付账单文件得到的结果。
public struct WeChatPayBillParseResult: Equatable, Sendable {
    public let accountNickname: String?
    public let entries: [WeChatRedPacketEntry]
    public let totalBillRows: Int
    public let refundRowsSkipped: Int

    public init(
        accountNickname: String?,
        entries: [WeChatRedPacketEntry],
        totalBillRows: Int,
        refundRowsSkipped: Int
    ) {
        self.accountNickname = accountNickname
        self.entries = entries
        self.totalBillRows = totalBillRows
        self.refundRowsSkipped = refundRowsSkipped
    }
}

/// 本地持久化保存的红包账单库（纯本地 JSON，只保留红包相关条目）。
public struct WeChatPayBillStoreData: Codable, Equatable, Sendable {
    public var accountNickname: String?
    public var updatedAt: Date
    public var sourceFiles: [String]
    public var entries: [WeChatRedPacketEntry]

    public init(
        accountNickname: String? = nil,
        updatedAt: Date = Date(timeIntervalSince1970: 0),
        sourceFiles: [String] = [],
        entries: [WeChatRedPacketEntry] = []
    ) {
        self.accountNickname = accountNickname
        self.updatedAt = updatedAt
        self.sourceFiles = sourceFiles
        self.entries = entries
    }
}

/// 一次批量或单文件回填红包金额的结果汇总。
public struct RedPacketBackfillSummary: Equatable, Sendable {
    public let scannedFiles: Int
    public let updatedFiles: Int
    public let matchedMessages: Int
    public let alreadyFilledMessages: Int
    public let unmatchedMessages: Int
    public let updatedFilePaths: [String]

    public init(
        scannedFiles: Int,
        updatedFiles: Int,
        matchedMessages: Int,
        alreadyFilledMessages: Int,
        unmatchedMessages: Int,
        updatedFilePaths: [String]
    ) {
        self.scannedFiles = scannedFiles
        self.updatedFiles = updatedFiles
        self.matchedMessages = matchedMessages
        self.alreadyFilledMessages = alreadyFilledMessages
        self.unmatchedMessages = unmatchedMessages
        self.updatedFilePaths = updatedFilePaths
    }
}

public enum WeChatPayBillError: LocalizedError, Equatable, Sendable {
    case fileNotFound
    case emptyFile
    case invalidHeader
    case unreadableWorksheet

    public var errorDescription: String? {
        switch self {
        case .fileNotFound:
            return L10n.text("未找到微信支付账单文件。")
        case .emptyFile:
            return L10n.text("微信支付账单文件为空。")
        case .invalidHeader:
            return L10n.text("未识别到微信支付账单表头，请确认导入的是微信官方导出的账单文件（.xlsx 或 .csv）。")
        case .unreadableWorksheet:
            return L10n.text("无法读取账单 .xlsx 工作表内容。")
        }
    }
}

/// 零第三方依赖解析微信支付官方导出的账单流水文件（支持 .xlsx 与 .csv），
/// 仅提取红包记录，供微信流将具体金额与退款状态回填到导出的 Markdown 聊天记录中。
public enum WeChatPayBillParser {
    private struct RawCell {
        let text: String
        let isNumeric: Bool
    }

    private static let beijingTimeZone = TimeZone(secondsFromGMT: 8 * 3600)!

    private static let dateFormats = [
        "yyyy-MM-dd HH:mm:ss",
        "yyyy-MM-dd HH:mm",
        "yyyy/MM/dd HH:mm:ss",
        "yyyy/MM/dd HH:mm",
        "yyyy/M/d H:mm:ss",
        "yyyy/M/d H:mm",
        "yyyy-M-d H:mm:ss",
        "yyyy-M-d H:mm",
    ]

    public static func parseFile(at url: URL) throws -> WeChatPayBillParseResult {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw WeChatPayBillError.fileNotFound
        }
        let data = try Data(contentsOf: url)
        return try parse(data, extensionHint: url.pathExtension)
    }

    public static func parse(_ data: Data, extensionHint: String? = nil) throws -> WeChatPayBillParseResult {
        guard !data.isEmpty else { throw WeChatPayBillError.emptyFile }
        let isZip = data.count >= 4
            && data[0] == 0x50 && data[1] == 0x4B && data[2] == 0x03 && data[3] == 0x04
        let isXlsxHint = extensionHint?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) == "xlsx"
        let rows: [[RawCell]] = (isZip || isXlsxHint) ? try readXlsxRows(data) : readCsvRows(data)
        return try extractRedPackets(from: rows)
    }

    private static func extractRedPackets(from rows: [[RawCell]]) throws -> WeChatPayBillParseResult {
        var nickname: String?
        var headerIndex: Int?
        var columns: [String: Int]?

        let nickRegex = try NSRegularExpression(pattern: #"微信昵称[：:]\s*[\[【](.+?)[\]】]"#)

        for (i, row) in rows.enumerated() {
            if nickname == nil {
                for cell in row where !cell.text.isEmpty {
                    let nsRange = NSRange(cell.text.startIndex..., in: cell.text)
                    if let match = nickRegex.firstMatch(in: cell.text, range: nsRange),
                       let range = Range(match.range(at: 1), in: cell.text) {
                        let found = cell.text[range].trimmingCharacters(in: .whitespacesAndNewlines)
                        if !found.isEmpty {
                            nickname = found
                            break
                        }
                    }
                }
            }

            if let candidate = matchHeader(row) {
                headerIndex = i
                columns = candidate
                break
            }
        }

        guard let headerIndex, let columns else {
            throw WeChatPayBillError.invalidHeader
        }

        func rawAt(_ row: [RawCell], _ key: String) -> RawCell? {
            guard let idx = columns[key], idx >= 0, idx < row.count else { return nil }
            return row[idx]
        }

        func cellAt(_ row: [RawCell], _ key: String) -> String {
            guard let raw = rawAt(row, key) else { return "" }
            return cleanCell(raw.text)
        }

        var totalRows = 0
        var refundSkipped = 0
        var refundOrderIds = Set<String>()
        var rawEntries: [WeChatRedPacketEntry] = []

        if headerIndex + 1 < rows.count {
            for row in rows[(headerIndex + 1)...] {
                guard let timeCell = rawAt(row, "time") else { continue }
                let type = cellAt(row, "type")
                if timeCell.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || type.isEmpty {
                    continue
                }
                guard let txTime = parseBillTime(timeCell) else { continue }

                totalRows += 1
                guard type.contains("微信红包") else { continue }

                let txId = cellAt(row, "txId")
                let merchantId = cellAt(row, "merchantId")

                if type.contains("退款") {
                    refundSkipped += 1
                    if !txId.isEmpty { refundOrderIds.insert(txId) }
                    if !merchantId.isEmpty { refundOrderIds.insert(merchantId) }
                    continue
                }

                let directionText = cellAt(row, "direction")
                let direction: WeChatRedPacketDirection
                if directionText.contains("支出") {
                    direction = .sent
                } else if directionText.contains("收入") {
                    direction = .received
                } else {
                    continue
                }

                guard let amountCents = parseAmountCents(cellAt(row, "amount")), amountCents > 0 else {
                    continue
                }

                let rawCounterparty = cellAt(row, "counterparty")
                let counterparty = normalizeCounterparty(rawCounterparty, direction: direction)
                let status = cellAt(row, "status")
                let isGroup = type.contains("群红包")
                    || rawCounterparty == "发出群红包"
                    || (direction == .sent && counterparty.isEmpty)

                rawEntries.append(WeChatRedPacketEntry(
                    transactionTime: txTime,
                    transactionType: type,
                    counterparty: counterparty,
                    rawCounterparty: rawCounterparty,
                    direction: direction,
                    amountCents: amountCents,
                    status: status,
                    transactionId: txId,
                    merchantOrderId: merchantId,
                    isGroup: isGroup
                ))
            }
        }

        let entries = rawEntries.map { entry -> WeChatRedPacketEntry in
            if !entry.isRefunded,
               (!entry.merchantOrderId.isEmpty && refundOrderIds.contains(entry.merchantOrderId))
               || (!entry.transactionId.isEmpty && refundOrderIds.contains(entry.transactionId)) {
                return WeChatRedPacketEntry(
                    transactionTime: entry.transactionTime,
                    transactionType: entry.transactionType,
                    counterparty: entry.counterparty,
                    rawCounterparty: entry.rawCounterparty,
                    direction: entry.direction,
                    amountCents: entry.amountCents,
                    status: "已退款",
                    transactionId: entry.transactionId,
                    merchantOrderId: entry.merchantOrderId,
                    isGroup: entry.isGroup
                )
            }
            return entry
        }

        return WeChatPayBillParseResult(
            accountNickname: nickname,
            entries: entries,
            totalBillRows: totalRows,
            refundRowsSkipped: refundSkipped
        )
    }

    private static func matchHeader(_ row: [RawCell]) -> [String: Int]? {
        var map: [String: Int] = [:]
        for (i, cell) in row.enumerated() {
            let text = cleanCell(cell.text)
            if text.isEmpty { continue }
            if text == "交易时间" { map["time"] = i }
            else if text == "交易类型" { map["type"] = i }
            else if text == "交易对方" { map["counterparty"] = i }
            else if text == "商品" { map["goods"] = i }
            else if text == "收/支" { map["direction"] = i }
            else if text.hasPrefix("金额") { map["amount"] = i }
            else if text == "当前状态" { map["status"] = i }
            else if text == "交易单号" { map["txId"] = i }
            else if text == "商户单号" { map["merchantId"] = i }
        }
        guard map["time"] != nil, map["type"] != nil, map["amount"] != nil, map["direction"] != nil else {
            return nil
        }
        return map
    }

    private static func normalizeCounterparty(_ raw: String, direction: WeChatRedPacketDirection) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "/" { return "" }
        switch direction {
        case .sent:
            if trimmed == "发出群红包" { return "" }
            if trimmed.hasPrefix("发给") {
                trimmed = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        case .received:
            if trimmed.hasPrefix("来自") {
                trimmed = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return trimmed == "/" ? "" : trimmed
    }

    private static func parseBillTime(_ cell: RawCell) -> Date? {
        let text = cleanCell(cell.text)
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = beijingTimeZone
        for format in dateFormats {
            formatter.dateFormat = format
            if let date = formatter.date(from: text) {
                return date
            }
        }

        if let serial = Double(text), serial > 20_000, serial < 100_000 {
            // OpenXML/Excel 1900 日期系统基准：1899-12-30 00:00:00 (UTC+08:00)。
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = beijingTimeZone
            var baseComponents = DateComponents()
            baseComponents.year = 1899
            baseComponents.month = 12
            baseComponents.day = 30
            baseComponents.hour = 0
            baseComponents.minute = 0
            baseComponents.second = 0
            if let base = calendar.date(from: baseComponents) {
                let seconds = (serial * 86_400.0).rounded()
                return base.addingTimeInterval(seconds)
            }
        }

        return nil
    }

    private static func parseAmountCents(_ text: String) -> Int64? {
        let cleaned = text
            .replacingOccurrences(of: "¥", with: "")
            .replacingOccurrences(of: "￥", with: "")
            .replacingOccurrences(of: "元", with: "")
            .replacingOccurrences(of: ",", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let decimal = Decimal(string: cleaned, locale: Locale(identifier: "en_US_POSIX")) else {
            return nil
        }
        let absValue = decimal < 0 ? -decimal : decimal
        var scaled = absValue * 100
        var rounded = Decimal()
        NSDecimalRound(&rounded, &scaled, 0, .plain)
        return NSDecimalNumber(decimal: rounded).int64Value
    }

    private static func cleanCell(_ value: String) -> String {
        value.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\t\u{FEFF}\u{200B}")))
    }

    // MARK: - XLSX Reader (Zero Dependencies)

    private static func readXlsxRows(_ data: Data) throws -> [[RawCell]] {
        let entries: [String: Data]
        do {
            entries = try WeChatNativeArchive.readEntries(data) { name in
                let lower = name.lowercased()
                return lower == "xl/workbook.xml"
                    || lower == "xl/_rels/workbook.xml.rels"
                    || lower == "xl/sharedstrings.xml"
                    || (lower.hasPrefix("xl/worksheets/") && lower.hasSuffix(".xml"))
            }
        } catch {
            throw WeChatPayBillError.unreadableWorksheet
        }

        func entryData(named target: String) -> Data? {
            if let exact = entries[target] { return exact }
            let lower = target.lowercased()
            return entries.first(where: { $0.key.lowercased() == lower })?.value
        }

        let sharedStrings: [String]
        if let ssData = entryData(named: "xl/sharedStrings.xml") {
            let parser = SharedStringsXMLParser()
            sharedStrings = parser.parse(ssData)
        } else {
            sharedStrings = []
        }

        let sheetPath = resolveFirstWorksheetPath(entries: entries, lookup: entryData)
        guard let sheetPath, let sheetData = entryData(named: sheetPath) else {
            throw WeChatPayBillError.unreadableWorksheet
        }

        let sheetParser = WorksheetXMLParser(sharedStrings: sharedStrings)
        return sheetParser.parse(sheetData)
    }

    private static func resolveFirstWorksheetPath(
        entries: [String: Data],
        lookup: (String) -> Data?
    ) -> String? {
        if let wbData = lookup("xl/workbook.xml"),
           let relsData = lookup("xl/_rels/workbook.xml.rels") {
            let wbParser = WorkbookFirstSheetRelIDParser()
            if let relId = wbParser.parse(wbData) {
                let relParser = WorkbookRelTargetParser(relId: relId)
                if let target = relParser.parse(relsData) {
                    let normalized = target
                        .replacingOccurrences(of: "\\", with: "/")
                        .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                    return normalized.lowercased().hasPrefix("xl/") ? normalized : "xl/\(normalized)"
                }
            }
        }

        return entries.keys
            .filter {
                let lower = $0.lowercased()
                return lower.hasPrefix("xl/worksheets/sheet") && lower.hasSuffix(".xml")
            }
            .sorted()
            .first
    }

    private static func parseColumnIndex(_ cellRef: String?) -> Int? {
        guard let cellRef, !cellRef.isEmpty else { return nil }
        var index = 0
        var hasLetters = false
        for scalar in cellRef.unicodeScalars {
            if scalar.value >= 65 && scalar.value <= 90 {
                index = index * 26 + Int(scalar.value - 64)
                hasLetters = true
            } else if scalar.value >= 97 && scalar.value <= 122 {
                index = index * 26 + Int(scalar.value - 96)
                hasLetters = true
            } else {
                break
            }
        }
        return hasLetters && index > 0 ? index - 1 : nil
    }

    private final class WorkbookFirstSheetRelIDParser: NSObject, XMLParserDelegate {
        private var foundRelId: String?

        func parse(_ data: Data) -> String? {
            let parser = XMLParser(data: data)
            parser.delegate = self
            parser.parse()
            return foundRelId
        }

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?,
            attributes attributeDict: [String: String]
        ) {
            guard foundRelId == nil, localName(elementName) == "sheet" else { return }
            for (key, value) in attributeDict where localName(key) == "id" {
                foundRelId = value
                break
            }
        }
    }

    private final class WorkbookRelTargetParser: NSObject, XMLParserDelegate {
        private let relId: String
        private var target: String?

        init(relId: String) {
            self.relId = relId
        }

        func parse(_ data: Data) -> String? {
            let parser = XMLParser(data: data)
            parser.delegate = self
            parser.parse()
            return target
        }

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?,
            attributes attributeDict: [String: String]
        ) {
            guard target == nil, localName(elementName) == "Relationship" else { return }
            if attributeDict["Id"] == relId, let found = attributeDict["Target"] {
                target = found
            }
        }
    }

    private final class SharedStringsXMLParser: NSObject, XMLParserDelegate {
        private var strings: [String] = []
        private var inSI = false
        private var inT = false
        private var currentSI = ""

        func parse(_ data: Data) -> [String] {
            let parser = XMLParser(data: data)
            parser.delegate = self
            parser.parse()
            return strings
        }

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?,
            attributes attributeDict: [String: String]
        ) {
            let name = localName(elementName)
            if name == "si" {
                inSI = true
                currentSI = ""
            } else if inSI && name == "t" {
                inT = true
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if inSI && inT {
                currentSI += string
            }
        }

        func parser(
            _ parser: XMLParser,
            didEndElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?
        ) {
            let name = localName(elementName)
            if name == "t" {
                inT = false
            } else if name == "si" {
                inSI = false
                strings.append(currentSI)
            }
        }
    }

    private final class WorksheetXMLParser: NSObject, XMLParserDelegate {
        private let sharedStrings: [String]
        private var rows: [[RawCell]] = []
        private var currentRow: [RawCell] = []
        private var nextCol = 0

        private var inCell = false
        private var cellColIndex = 0
        private var cellType: String?
        private var inV = false
        private var inT = false
        private var valueBuffer = ""

        init(sharedStrings: [String]) {
            self.sharedStrings = sharedStrings
        }

        func parse(_ data: Data) -> [[RawCell]] {
            let parser = XMLParser(data: data)
            parser.delegate = self
            parser.parse()
            return rows
        }

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?,
            attributes attributeDict: [String: String]
        ) {
            let name = localName(elementName)
            if name == "row" {
                currentRow = []
                nextCol = 0
            } else if name == "c" {
                inCell = true
                cellType = attributeDict["t"]
                cellColIndex = WeChatPayBillParser.parseColumnIndex(attributeDict["r"]) ?? nextCol
                nextCol = cellColIndex + 1
                valueBuffer = ""
                inV = false
                inT = false
            } else if inCell && name == "v" {
                inV = true
            } else if inCell && name == "t" {
                inT = true
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if inCell && (inV || inT) {
                valueBuffer += string
            }
        }

        func parser(
            _ parser: XMLParser,
            didEndElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?
        ) {
            let name = localName(elementName)
            if name == "v" {
                inV = false
            } else if name == "t" {
                inT = false
            } else if name == "c" && inCell {
                inCell = false
                let cell: RawCell
                if cellType == "s" {
                    if let idx = Int(valueBuffer.trimmingCharacters(in: .whitespacesAndNewlines)),
                       idx >= 0, idx < sharedStrings.count {
                        cell = RawCell(text: sharedStrings[idx], isNumeric: false)
                    } else {
                        cell = RawCell(text: "", isNumeric: false)
                    }
                } else if cellType == "inlineStr" || cellType == "str" || cellType == "e" || cellType == "b" {
                    cell = RawCell(text: valueBuffer, isNumeric: false)
                } else {
                    cell = RawCell(text: valueBuffer, isNumeric: !valueBuffer.isEmpty)
                }

                while currentRow.count < cellColIndex {
                    currentRow.append(RawCell(text: "", isNumeric: false))
                }
                if cellColIndex < currentRow.count {
                    currentRow[cellColIndex] = cell
                } else {
                    currentRow.append(cell)
                }
            } else if name == "row" {
                if !currentRow.isEmpty {
                    rows.append(currentRow)
                }
            }
        }
    }

    private static func localName(_ element: String) -> String {
        if let colon = element.lastIndex(of: ":") {
            return String(element[element.index(after: colon)...])
        }
        return element
    }

    // MARK: - CSV Reader

    private static func readCsvRows(_ data: Data) -> [[RawCell]] {
        var text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        if text.hasPrefix("\u{FEFF}") {
            text.removeFirst()
        }

        var rows: [[RawCell]] = []
        var currentRow: [RawCell] = []
        var field = ""
        var inQuotes = false

        let chars = Array(text)
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if inQuotes {
                if ch == "\"" {
                    if i + 1 < chars.count && chars[i + 1] == "\"" {
                        field.append("\"")
                        i += 1
                    } else {
                        inQuotes = false
                    }
                } else {
                    field.append(ch)
                }
            } else if ch == "\"" && field.isEmpty {
                inQuotes = true
            } else if ch == "," {
                currentRow.append(RawCell(text: field, isNumeric: false))
                field = ""
            } else if ch == "\r" || ch == "\n" {
                if ch == "\r" && i + 1 < chars.count && chars[i + 1] == "\n" {
                    i += 1
                }
                currentRow.append(RawCell(text: field, isNumeric: false))
                field = ""
                if currentRow.contains(where: { !$0.text.isEmpty }) {
                    rows.append(currentRow)
                }
                currentRow = []
            } else {
                field.append(ch)
            }
            i += 1
        }

        if !field.isEmpty || !currentRow.isEmpty {
            currentRow.append(RawCell(text: field, isNumeric: false))
            if currentRow.contains(where: { !$0.text.isEmpty }) {
                rows.append(currentRow)
            }
        }

        return rows
    }
}

/// 持久化管理本地导入过的微信支付红包流水。
public struct WeChatRedPacketStore: Sendable {
    public static let fileName = "wechat-pay-redpackets.json"

    private let directoryURL: URL

    public init(directoryURL: URL? = nil) {
        self.directoryURL = directoryURL ?? Self.defaultDirectoryURL
    }

    public static var defaultDirectoryURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport.appendingPathComponent("WeChatKB", isDirectory: true)
    }

    private var fileURL: URL {
        directoryURL.appendingPathComponent(Self.fileName, isDirectory: false)
    }

    public func load() -> WeChatPayBillStoreData {
        guard let data = try? Data(contentsOf: fileURL) else {
            return WeChatPayBillStoreData()
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(WeChatPayBillStoreData.self, from: data)) ?? WeChatPayBillStoreData()
    }

    public func save(_ data: WeChatPayBillStoreData) throws {
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let encoded = try encoder.encode(data)
        try encoded.write(to: fileURL, options: .atomic)
    }

    @discardableResult
    public func importFile(at url: URL) throws -> (parsed: WeChatPayBillParseResult, merged: WeChatPayBillStoreData, addedCount: Int) {
        let parsed = try WeChatPayBillParser.parseFile(at: url)
        let existing = load()

        var byKey: [String: WeChatRedPacketEntry] = [:]
        for item in existing.entries {
            byKey[item.dedupeKey] = item
        }

        var added = 0
        for item in parsed.entries {
            if byKey[item.dedupeKey] == nil {
                added += 1
            }
            byKey[item.dedupeKey] = item
        }

        let mergedEntries = byKey.values.sorted { lhs, rhs in
            if lhs.transactionTime != rhs.transactionTime {
                return lhs.transactionTime > rhs.transactionTime
            }
            return lhs.transactionId < rhs.transactionId
        }

        var sources = existing.sourceFiles
        let name = url.lastPathComponent
        if !name.isEmpty && !sources.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
            sources.append(name)
        }
        if sources.count > 20 {
            sources = Array(sources.suffix(20))
        }

        let merged = WeChatPayBillStoreData(
            accountNickname: parsed.accountNickname ?? existing.accountNickname,
            updatedAt: Date(),
            sourceFiles: sources,
            entries: mergedEntries
        )
        try save(merged)
        return (parsed, merged, added)
    }

    public func clear() {
        try? FileManager.default.removeItem(at: fileURL)
    }
}

/// 将微信支付账单中的红包金额精准匹配并回填到微信流导出的 Markdown 笔记中。
public enum RedPacketBackfill {
    private static let redPacketPrefix = "[微信红包]"

    private struct NoteSlot {
        let fileIndex: Int
        let lineStartOffset: Int
        let lineLength: Int
        let originalLine: String
        let sender: String
        let messageMinuteStart: Date
        let chatName: String
        let participants: Set<String>
    }

    private struct NoteDocument {
        let url: URL?
        let normalizedMarkdown: String
        let usesCrlf: Bool
        let hasBom: Bool
        let slots: [NoteSlot]
        let alreadyFilledCount: Int
    }

    private struct CandidateMatch {
        let slot: NoteSlot
        let entry: WeChatRedPacketEntry
        let score: Int
        let absDeltaSeconds: TimeInterval
    }

    /// 剥离微信流回填的红包金额后缀，避免影响增量合并去重。
    public static func stripBackfillSuffix(_ line: String) -> String {
        guard line.hasPrefix(redPacketPrefix) else { return line }
        guard let regex = try? NSRegularExpression(pattern: #"（(?:红包实际金额[：:])?¥\d+(?:\.\d{2})?(?:，[^）]+)?）$"#) else {
            return line
        }
        let range = NSRange(line.startIndex..., in: line)
        return regex.stringByReplacingMatches(in: line, range: range, withTemplate: "")
    }

    /// 格式化追加在 `[微信红包]` 行末尾的金额标注。
    public static func formatAnnotation(for entry: WeChatRedPacketEntry) -> String {
        entry.isRefunded
            ? "（红包实际金额：\(entry.formattedAmount)，\(entry.status)）"
            : "（红包实际金额：\(entry.formattedAmount)）"
    }

    /// 对单篇 Markdown 文本做红包金额回填（供导出时即时补全与单元测试）。
    public static func applyToMarkdown(
        _ markdown: String,
        billData: WeChatPayBillStoreData,
        chatNameHint: String? = nil,
        timeZone: TimeZone = .current
    ) -> (markdown: String, matchedCount: Int, alreadyFilledCount: Int, unmatchedCount: Int) {
        guard !billData.entries.isEmpty, !markdown.isEmpty else {
            return (markdown, 0, 0, 0)
        }
        guard let doc = parseNoteDocument(url: nil, rawMarkdown: markdown, chatNameHint: chatNameHint, timeZone: timeZone, fileIndex: 0) else {
            return (markdown, 0, 0, 0)
        }
        guard !doc.slots.isEmpty else {
            return (markdown, 0, doc.alreadyFilledCount, 0)
        }

        let assignments = assignMatches(docs: [doc], billData: billData)
        guard let fileAssignments = assignments[0], !fileAssignments.isEmpty else {
            return (markdown, 0, doc.alreadyFilledCount, doc.slots.count)
        }

        let updated = rebuildMarkdown(doc: doc, assignments: fileAssignments)
        return (updated, fileAssignments.count, doc.alreadyFilledCount, doc.slots.count - fileAssignments.count)
    }

    /// 递归扫描一个或多个知识库目录中的所有微信流 Markdown 笔记，全局最佳匹配回填红包金额。
    public static func backfillDirectories(
        _ rootDirectories: [URL],
        billData: WeChatPayBillStoreData,
        timeZone: TimeZone = .current
    ) -> RedPacketBackfillSummary {
        var markdownURLs: [URL] = []
        var seenPaths = Set<String>()

        for root in rootDirectories {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue else {
                continue
            }
            for fileURL in enumerateMarkdownFiles(in: root) {
                let canonical = fileURL.standardizedFileURL.path
                if seenPaths.insert(canonical).inserted {
                    markdownURLs.append(fileURL)
                }
            }
        }

        markdownURLs.sort { $0.path.localizedCaseInsensitiveCompare($1.path) == .orderedAscending }

        var docs: [NoteDocument] = []
        var alreadyFilled = 0
        var totalSlots = 0

        for url in markdownURLs {
            guard let raw = try? String(contentsOf: url, encoding: .utf8) else { continue }
            guard let doc = parseNoteDocument(url: url, rawMarkdown: raw, chatNameHint: nil, timeZone: timeZone, fileIndex: docs.count) else {
                continue
            }
            alreadyFilled += doc.alreadyFilledCount
            totalSlots += doc.slots.count
            docs.append(doc)
        }

        guard !docs.isEmpty, !billData.entries.isEmpty else {
            return RedPacketBackfillSummary(
                scannedFiles: docs.count,
                updatedFiles: 0,
                matchedMessages: 0,
                alreadyFilledMessages: alreadyFilled,
                unmatchedMessages: totalSlots,
                updatedFilePaths: []
            )
        }

        let assignments = assignMatches(docs: docs, billData: billData)
        var updatedPaths: [String] = []
        var matchedTotal = 0

        for fileIndex in assignments.keys.sorted() {
            guard let fileAssignments = assignments[fileIndex], !fileAssignments.isEmpty else { continue }
            let doc = docs[fileIndex]
            guard let url = doc.url else { continue }
            let rewritten = rebuildMarkdown(doc: doc, assignments: fileAssignments)
            let output = doc.hasBom ? "\u{FEFF}" + rewritten : rewritten
            if let existing = try? String(contentsOf: url, encoding: .utf8), existing == output {
                continue
            }
            do {
                try Data(output.utf8).write(to: url, options: .atomic)
                updatedPaths.append(url.path)
                matchedTotal += fileAssignments.count
            } catch {
                continue
            }
        }

        return RedPacketBackfillSummary(
            scannedFiles: docs.count,
            updatedFiles: updatedPaths.count,
            matchedMessages: matchedTotal,
            alreadyFilledMessages: alreadyFilled,
            unmatchedMessages: totalSlots - matchedTotal,
            updatedFilePaths: updatedPaths
        )
    }

    private static func enumerateMarkdownFiles(in root: URL) -> [URL] {
        var result: [URL] = []
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return result }

        for case let url as URL in enumerator {
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDir {
                let name = url.lastPathComponent.lowercased()
                if name == "attachments" || name == "附件" || name == "archives" {
                    enumerator.skipDescendants()
                }
                continue
            }
            if url.pathExtension.lowercased() == "md" {
                result.append(url)
            }
        }
        return result
    }

    private static func parseNoteDocument(
        url: URL?,
        rawMarkdown: String,
        chatNameHint: String?,
        timeZone: TimeZone,
        fileIndex: Int
    ) -> NoteDocument? {
        let hasBom = rawMarkdown.hasPrefix("\u{FEFF}")
        let usesCrlf = rawMarkdown.contains("\r\n")
        let normalized = rawMarkdown
            .trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}"))
            .replacingOccurrences(of: "\r\n", with: "\n")

        guard normalized.hasPrefix("---\n"),
              let closing = normalized.range(
                  of: "\n---",
                  range: normalized.index(normalized.startIndex, offsetBy: 4)..<normalized.endIndex
              )
        else { return nil }

        let frontMatter = String(normalized[normalized.index(normalized.startIndex, offsetBy: 4)..<closing.lowerBound])
        guard frontMatter.contains("source: WeChat") else { return nil }

        let chatName = resolveChatName(frontMatter: frontMatter, hint: chatNameHint, url: url)

        guard let headerRegex = try? NSRegularExpression(
            pattern: #"(?m)^\*\*(.+?)\*\* · (\d{4}-\d{2}-\d{2} \d{2}:\d{2})$"#
        ),
              let suffixRegex = try? NSRegularExpression(
                  pattern: #"（红包实际金额[：:]¥\d+(?:\.\d{2})?(?:，[^）]+)?）$"#
              )
        else { return nil }

        let nsText = normalized as NSString
        let matches = headerRegex.matches(in: normalized, range: NSRange(location: 0, length: nsText.length))
        guard !matches.isEmpty else {
            return NoteDocument(
                url: url,
                normalizedMarkdown: normalized,
                usesCrlf: usesCrlf,
                hasBom: hasBom,
                slots: [],
                alreadyFilledCount: 0
            )
        }

        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm"

        var participants = Set<String>()
        for match in matches {
            let sender = nsText.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            participants.insert(sender)
        }

        var slots: [NoteSlot] = []
        var alreadyFilled = 0

        for (i, match) in matches.enumerated() {
            let sender = nsText.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            let stamp = nsText.substring(with: match.range(at: 2))
            guard let msgMinute = formatter.date(from: stamp) else { continue }

            let bodyStart = match.range.location + match.range.length
            let bodyEnd = i + 1 < matches.count ? matches[i + 1].range.location : nsText.length

            var cursor = bodyStart
            while cursor < bodyEnd {
                let searchRange = NSRange(location: cursor, length: bodyEnd - cursor)
                let newlineRange = nsText.range(of: "\n", options: [], range: searchRange)
                let lineEnd = newlineRange.location == NSNotFound ? bodyEnd : newlineRange.location
                let lineLen = lineEnd - cursor
                let line = nsText.substring(with: NSRange(location: cursor, length: lineLen))
                let trimmedEnd = line.replacingOccurrences(of: #"[ \t]+$"#, with: "", options: .regularExpression)

                if trimmedEnd.hasPrefix(redPacketPrefix) {
                    let checkRange = NSRange(trimmedEnd.startIndex..., in: trimmedEnd)
                    if suffixRegex.firstMatch(in: trimmedEnd, range: checkRange) != nil {
                        alreadyFilled += 1
                    } else {
                        slots.append(NoteSlot(
                            fileIndex: fileIndex,
                            lineStartOffset: cursor,
                            lineLength: lineLen,
                            originalLine: stripBackfillSuffix(trimmedEnd),
                            sender: sender,
                            messageMinuteStart: msgMinute,
                            chatName: chatName,
                            participants: participants
                        ))
                    }
                }
                cursor = lineEnd + 1
            }
        }

        return NoteDocument(
            url: url,
            normalizedMarkdown: normalized,
            usesCrlf: usesCrlf,
            hasBom: hasBom,
            slots: slots,
            alreadyFilledCount: alreadyFilled
        )
    }

    private static func assignMatches(
        docs: [NoteDocument],
        billData: WeChatPayBillStoreData
    ) -> [Int: [(slot: NoteSlot, entry: WeChatRedPacketEntry)]] {
        let nickname = billData.accountNickname?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveNickname = (nickname?.isEmpty == false) ? nickname : nil

        var candidates: [CandidateMatch] = []
        for doc in docs {
            for slot in doc.slots {
                for entry in billData.entries {
                    if let scored = scoreCandidate(slot: slot, entry: entry, accountNickname: effectiveNickname) {
                        candidates.append(scored)
                    }
                }
            }
        }

        candidates.sort { a, b in
            if a.score != b.score { return a.score > b.score }
            if a.absDeltaSeconds != b.absDeltaSeconds { return a.absDeltaSeconds < b.absDeltaSeconds }
            if a.slot.fileIndex != b.slot.fileIndex { return a.slot.fileIndex < b.slot.fileIndex }
            return a.slot.lineStartOffset < b.slot.lineStartOffset
        }

        var usedSlots = Set<String>()
        var usedEntries = Set<String>()
        var result: [Int: [(slot: NoteSlot, entry: WeChatRedPacketEntry)]] = [:]

        for candidate in candidates {
            let slotKey = "\(candidate.slot.fileIndex):\(candidate.slot.lineStartOffset)"
            let entryKey = candidate.entry.dedupeKey
            guard !usedSlots.contains(slotKey), !usedEntries.contains(entryKey) else { continue }
            usedSlots.insert(slotKey)
            usedEntries.insert(entryKey)
            result[candidate.slot.fileIndex, default: []].append((candidate.slot, candidate.entry))
        }

        return result
    }

    private static func scoreCandidate(
        slot: NoteSlot,
        entry: WeChatRedPacketEntry,
        accountNickname: String?
    ) -> CandidateMatch? {
        let windowStart = slot.messageMinuteStart
        let windowEnd = windowStart.addingTimeInterval(59)
        let txTime = entry.transactionTime

        let signedDelta: TimeInterval
        if txTime < windowStart {
            signedDelta = txTime.timeIntervalSince(windowStart)
        } else if txTime > windowEnd {
            signedDelta = txTime.timeIntervalSince(windowEnd)
        } else {
            signedDelta = 0
        }
        let absDelta = abs(signedDelta)

        let senderIsMe = accountNickname.map { namesExactMatch(slot.sender, $0) } ?? false
        let senderIsOther = accountNickname != nil && !senderIsMe

        if senderIsMe {
            guard entry.direction == .sent, absDelta <= 120 else { return nil }
            if entry.isGroup {
                let looksGroup = slot.participants.count > 2
                    || slot.chatName.contains("群")
                    || slot.chatName.range(of: #"\(\d+\)$"#, options: .regularExpression) != nil
                let score = (looksGroup ? 850 : 550) - Int(min(120, absDelta))
                return CandidateMatch(slot: slot, entry: entry, score: score, absDeltaSeconds: absDelta)
            }

            let nameScore = bestCounterpartyMatchScore(
                counterparty: entry.counterparty,
                chatName: slot.chatName,
                participants: slot.participants,
                excludeName: accountNickname
            )
            if nameScore > 0 {
                let timeBonus = absDelta == 0 ? 100 : max(0, 80 - Int(absDelta))
                return CandidateMatch(slot: slot, entry: entry, score: nameScore + timeBonus, absDeltaSeconds: absDelta)
            }
            if absDelta <= 60 {
                return CandidateMatch(slot: slot, entry: entry, score: 200 - Int(absDelta), absDeltaSeconds: absDelta)
            }
            return nil
        }

        if senderIsOther {
            guard entry.direction == .received else { return nil }
            let nameScore = compareNames(entry.counterparty, slot.sender)
            if nameScore > 0 {
                guard signedDelta >= -120 && signedDelta <= 86_400 else { return nil }
                let timePenalty = Int(min(400, absDelta / 30.0))
                let score = nameScore + (absDelta == 0 ? 100 : 0) - timePenalty
                return CandidateMatch(slot: slot, entry: entry, score: score, absDeltaSeconds: absDelta)
            }
            if absDelta <= 60 {
                return CandidateMatch(slot: slot, entry: entry, score: 180 - Int(absDelta), absDeltaSeconds: absDelta)
            }
            return nil
        }

        // 无账号昵称元信息时的兜底逻辑
        if entry.direction == .received {
            let nameScore = compareNames(entry.counterparty, slot.sender)
            if nameScore > 0, signedDelta >= -120, signedDelta <= 86_400 {
                let score = nameScore - Int(min(400, absDelta / 30.0))
                return CandidateMatch(slot: slot, entry: entry, score: score, absDeltaSeconds: absDelta)
            }
        } else {
            guard absDelta <= 120 else { return nil }
            if entry.isGroup {
                return CandidateMatch(slot: slot, entry: entry, score: 500 - Int(absDelta), absDeltaSeconds: absDelta)
            }
            let nameScore = bestCounterpartyMatchScore(
                counterparty: entry.counterparty,
                chatName: slot.chatName,
                participants: slot.participants,
                excludeName: slot.sender
            )
            if nameScore > 0 {
                return CandidateMatch(slot: slot, entry: entry, score: nameScore - Int(absDelta), absDeltaSeconds: absDelta)
            }
        }
        return nil
    }

    private static func bestCounterpartyMatchScore(
        counterparty: String,
        chatName: String,
        participants: Set<String>,
        excludeName: String?
    ) -> Int {
        var best = compareNames(counterparty, chatName)
        for participant in participants {
            if let excludeName, namesExactMatch(participant, excludeName) { continue }
            best = max(best, compareNames(counterparty, participant))
        }
        return best
    }

    private static func compareNames(_ a: String, _ b: String) -> Int {
        let ta = a.trimmingCharacters(in: .whitespacesAndNewlines)
        let tb = b.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ta.isEmpty, !tb.isEmpty else { return 0 }
        if namesExactMatch(ta, tb) { return 1000 }

        let sa = stripBracketSuffix(ta)
        let sb = stripBracketSuffix(tb)
        if !sa.isEmpty, !sb.isEmpty, namesExactMatch(sa, sb) { return 800 }

        if sa.count >= 2, sb.count >= 2,
           sa.localizedCaseInsensitiveContains(sb) || sb.localizedCaseInsensitiveContains(sa) {
            return 600
        }
        return 0
    }

    private static func namesExactMatch(_ a: String, _ b: String) -> Bool {
        normalizeName(a).caseInsensitiveCompare(normalizeName(b)) == .orderedSame
    }

    private static func normalizeName(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
    }

    private static func stripBracketSuffix(_ value: String) -> String {
        normalizeName(value)
            .replacingOccurrences(of: #"\s*[\(（][^)）]*[\)）]\s*$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func resolveChatName(frontMatter: String, hint: String?, url: URL?) -> String {
        if let hint, !hint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return cleanChatName(hint)
        }

        let lines = frontMatter.components(separatedBy: "\n")
        for prefix in ["chat:", "title:"] {
            if let line = lines.first(where: { $0.hasPrefix(prefix) }) {
                let raw = String(line.dropFirst(prefix.count))
                let unquoted = unquoteYaml(raw)
                if !unquoted.isEmpty {
                    return cleanChatName(unquoted)
                }
            }
        }

        if let url {
            return cleanChatName(url.deletingPathExtension().lastPathComponent)
        }
        return ""
    }

    private static func cleanChatName(_ raw: String) -> String {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.hasSuffix("的聊天"), name.count > 3 {
            name = String(name.dropLast(3))
        }
        return name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func unquoteYaml(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count >= 2, trimmed.hasPrefix("\""), trimmed.hasSuffix("\"") {
            return String(trimmed.dropFirst().dropLast())
                .replacingOccurrences(of: "\\\"", with: "\"")
                .replacingOccurrences(of: "\\\\", with: "\\")
        }
        if trimmed.count >= 2, trimmed.hasPrefix("'"), trimmed.hasSuffix("'") {
            return String(trimmed.dropFirst().dropLast())
                .replacingOccurrences(of: "''", with: "'")
        }
        return trimmed
    }

    private static func rebuildMarkdown(
        doc: NoteDocument,
        assignments: [(slot: NoteSlot, entry: WeChatRedPacketEntry)]
    ) -> String {
        let nsText = doc.normalizedMarkdown as NSString
        var output = ""
        output.reserveCapacity(doc.normalizedMarkdown.count + assignments.count * 16)

        var cursor = 0
        for item in assignments.sorted(by: { $0.slot.lineStartOffset < $1.slot.lineStartOffset }) {
            let prefixLen = item.slot.lineStartOffset - cursor
            if prefixLen > 0 {
                output += nsText.substring(with: NSRange(location: cursor, length: prefixLen))
            }
            output += item.slot.originalLine
            output += formatAnnotation(for: item.entry)
            cursor = item.slot.lineStartOffset + item.slot.lineLength
        }

        if cursor < nsText.length {
            output += nsText.substring(with: NSRange(location: cursor, length: nsText.length - cursor))
        }
        return doc.usesCrlf ? output.replacingOccurrences(of: "\n", with: "\r\n") : output
    }
}
