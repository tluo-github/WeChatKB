using System.Globalization;
using System.IO.Compression;
using System.Text;
using System.Text.RegularExpressions;
using System.Xml.Linq;

namespace WeChatBridge.Windows.Core;

/// <summary>微信支付账单中单条红包记录的方向。</summary>
public enum WeChatRedPacketDirection
{
    Sent,
    Received,
}

/// <summary>从微信支付账单导出的单条红包流水（已脱敏，不含银行卡号等无关信息）。</summary>
public sealed record WeChatRedPacketEntry(
    DateTimeOffset TransactionTime,
    string TransactionType,
    string Counterparty,
    string RawCounterparty,
    WeChatRedPacketDirection Direction,
    long AmountCents,
    string Status,
    string TransactionId,
    string MerchantOrderId,
    bool IsGroup)
{
    public string FormattedAmount =>
        string.Format(CultureInfo.InvariantCulture, "¥{0:0.00}", AmountCents / 100.0m);

    public bool IsRefunded =>
        Status.Contains("退款", StringComparison.Ordinal);

    /// <summary>用于合并去重的稳定主键。</summary>
    public string DedupeKey =>
        !string.IsNullOrWhiteSpace(TransactionId)
            ? TransactionId.Trim()
            : $"{TransactionTime.ToUnixTimeSeconds()}|{Direction}|{AmountCents}|{Counterparty}";
}

/// <summary>单次解析微信支付账单文件得到的结果。</summary>
public sealed record WeChatPayBillParseResult(
    string? AccountNickname,
    IReadOnlyList<WeChatRedPacketEntry> Entries,
    int TotalBillRows,
    int RefundRowsSkipped);

/// <summary>本地持久化保存的红包账单库（纯本地 JSON，只保留红包相关条目）。</summary>
public sealed record WeChatPayBillStoreData
{
    public string? AccountNickname { get; init; }
    public DateTimeOffset UpdatedAt { get; init; }
    public List<string> SourceFiles { get; init; } = [];
    public List<WeChatRedPacketEntry> Entries { get; init; } = [];
}

/// <summary>一次批量或单文件回填红包金额的结果汇总。</summary>
public sealed record RedPacketBackfillSummary(
    int ScannedFiles,
    int UpdatedFiles,
    int MatchedMessages,
    int AlreadyFilledMessages,
    int UnmatchedMessages,
    IReadOnlyList<string> UpdatedFilePaths);

/// <summary>
/// 零第三方依赖解析微信支付官方导出的账单流水文件（支持 .xlsx 与 .csv），
/// 仅提取红包记录，供微信流将具体金额与退款状态回填到导出的 Markdown 聊天记录中。
/// </summary>
public static class WeChatPayBillParser
{
    private static readonly TimeSpan BeijingOffset = TimeSpan.FromHours(8);

    private static readonly Regex NicknamePattern = new(
        @"微信昵称[：:]\s*[\[【](?<name>.+?)[\]】]",
        RegexOptions.Compiled);

    private static readonly string[] DateFormats =
    [
        "yyyy-MM-dd HH:mm:ss",
        "yyyy-MM-dd HH:mm",
        "yyyy/MM/dd HH:mm:ss",
        "yyyy/MM/dd HH:mm",
        "yyyy/M/d H:mm:ss",
        "yyyy/M/d H:mm",
        "yyyy-M-d H:mm:ss",
        "yyyy-M-d H:mm",
    ];

    private sealed record RawCell(string Text, bool IsNumeric);

    public static WeChatPayBillParseResult ParseFile(string path)
    {
        if (string.IsNullOrWhiteSpace(path) || !File.Exists(path))
            throw new FileNotFoundException(L10n.Text("未找到微信支付账单文件。"), path);

        var bytes = File.ReadAllBytes(path);
        return Parse(bytes, Path.GetExtension(path));
    }

    public static WeChatPayBillParseResult Parse(byte[] data, string? extensionHint = null)
    {
        if (data.Length == 0)
            throw new InvalidDataException(L10n.Text("微信支付账单文件为空。"));

        var isZip = data.Length >= 4
            && data[0] == 0x50 && data[1] == 0x4B && data[2] == 0x03 && data[3] == 0x04;
        var rows = isZip || string.Equals(extensionHint, ".xlsx", StringComparison.OrdinalIgnoreCase)
            ? ReadXlsxRows(data)
            : ReadCsvRows(data);

        return ExtractRedPackets(rows);
    }

    private static WeChatPayBillParseResult ExtractRedPackets(List<List<RawCell>> rows)
    {
        string? nickname = null;
        var headerIndex = -1;
        Dictionary<string, int>? columns = null;

        for (var i = 0; i < rows.Count; i++)
        {
            var row = rows[i];
            if (nickname is null)
            {
                foreach (var cell in row)
                {
                    if (string.IsNullOrWhiteSpace(cell.Text))
                        continue;
                    var match = NicknamePattern.Match(cell.Text);
                    if (match.Success)
                    {
                        var found = match.Groups["name"].Value.Trim();
                        if (found.Length > 0)
                            nickname = found;
                        break;
                    }
                }
            }

            var candidate = MatchHeader(row);
            if (candidate is not null)
            {
                headerIndex = i;
                columns = candidate;
                break;
            }
        }

        if (headerIndex < 0 || columns is null)
            throw new InvalidDataException(L10n.Text("未识别到微信支付账单表头，请确认导入的是微信官方导出的账单文件（.xlsx 或 .csv）。"));

        string CellAt(List<RawCell> row, string key) =>
            columns.TryGetValue(key, out var idx) && idx >= 0 && idx < row.Count
                ? CleanCell(row[idx].Text)
                : string.Empty;

        RawCell? RawAt(List<RawCell> row, string key) =>
            columns.TryGetValue(key, out var idx) && idx >= 0 && idx < row.Count
                ? row[idx]
                : null;

        var totalRows = 0;
        var refundOrderIds = new HashSet<string>(StringComparer.Ordinal);
        var refundSkipped = 0;
        var rawEntries = new List<WeChatRedPacketEntry>();

        for (var i = headerIndex + 1; i < rows.Count; i++)
        {
            var row = rows[i];
            var timeCell = RawAt(row, "time");
            var type = CellAt(row, "type");
            if (timeCell is null || string.IsNullOrEmpty(timeCell.Text.Trim()) || string.IsNullOrEmpty(type))
                continue;
            if (!TryParseBillTime(timeCell, out var txTime))
                continue;

            totalRows++;
            if (!type.Contains("微信红包", StringComparison.Ordinal))
                continue;

            var txId = CellAt(row, "txId");
            var merchantId = CellAt(row, "merchantId");

            if (type.Contains("退款", StringComparison.Ordinal))
            {
                refundSkipped++;
                if (!string.IsNullOrEmpty(txId))
                    refundOrderIds.Add(txId);
                if (!string.IsNullOrEmpty(merchantId))
                    refundOrderIds.Add(merchantId);
                continue;
            }

            var directionText = CellAt(row, "direction");
            WeChatRedPacketDirection direction;
            if (directionText.Contains("支出", StringComparison.Ordinal))
                direction = WeChatRedPacketDirection.Sent;
            else if (directionText.Contains("收入", StringComparison.Ordinal))
                direction = WeChatRedPacketDirection.Received;
            else
                continue;

            var amountText = CellAt(row, "amount");
            if (!TryParseAmountCents(amountText, out var amountCents) || amountCents <= 0)
                continue;

            var rawCounterparty = CellAt(row, "counterparty");
            var counterparty = NormalizeCounterparty(rawCounterparty, direction);
            var status = CellAt(row, "status");
            var isGroup = type.Contains("群红包", StringComparison.Ordinal)
                || string.Equals(rawCounterparty, "发出群红包", StringComparison.Ordinal)
                || (direction == WeChatRedPacketDirection.Sent && counterparty.Length == 0);

            rawEntries.Add(new WeChatRedPacketEntry(
                TransactionTime: txTime,
                TransactionType: type,
                Counterparty: counterparty,
                RawCounterparty: rawCounterparty,
                Direction: direction,
                AmountCents: amountCents,
                Status: status,
                TransactionId: txId,
                MerchantOrderId: merchantId,
                IsGroup: isGroup));
        }

        // 若某笔发出红包有对应退款单，而原行状态未显式写「退款」，补标「已退款」。
        var entries = new List<WeChatRedPacketEntry>(rawEntries.Count);
        foreach (var entry in rawEntries)
        {
            if (!entry.IsRefunded
                && (!string.IsNullOrEmpty(entry.MerchantOrderId) && refundOrderIds.Contains(entry.MerchantOrderId)
                    || !string.IsNullOrEmpty(entry.TransactionId) && refundOrderIds.Contains(entry.TransactionId)))
            {
                entries.Add(entry with { Status = "已退款" });
            }
            else
            {
                entries.Add(entry);
            }
        }

        return new WeChatPayBillParseResult(nickname, entries, totalRows, refundSkipped);
    }

    private static Dictionary<string, int>? MatchHeader(List<RawCell> row)
    {
        var map = new Dictionary<string, int>(StringComparer.Ordinal);
        for (var i = 0; i < row.Count; i++)
        {
            var text = CleanCell(row[i].Text);
            if (text.Length == 0)
                continue;
            if (text == "交易时间") map["time"] = i;
            else if (text == "交易类型") map["type"] = i;
            else if (text == "交易对方") map["counterparty"] = i;
            else if (text == "商品") map["goods"] = i;
            else if (text == "收/支") map["direction"] = i;
            else if (text.StartsWith("金额", StringComparison.Ordinal)) map["amount"] = i;
            else if (text == "当前状态") map["status"] = i;
            else if (text == "交易单号") map["txId"] = i;
            else if (text == "商户单号") map["merchantId"] = i;
        }
        return map.ContainsKey("time") && map.ContainsKey("type") && map.ContainsKey("amount") && map.ContainsKey("direction")
            ? map
            : null;
    }

    private static string NormalizeCounterparty(string raw, WeChatRedPacketDirection direction)
    {
        var trimmed = raw.Trim();
        if (trimmed.Length == 0 || trimmed == "/")
            return string.Empty;
        if (direction == WeChatRedPacketDirection.Sent)
        {
            if (trimmed == "发出群红包")
                return string.Empty;
            if (trimmed.StartsWith("发给", StringComparison.Ordinal))
                trimmed = trimmed[2..].Trim();
        }
        else
        {
            if (trimmed.StartsWith("来自", StringComparison.Ordinal))
                trimmed = trimmed[2..].Trim();
        }
        return trimmed == "/" ? string.Empty : trimmed;
    }

    private static bool TryParseBillTime(RawCell cell, out DateTimeOffset result)
    {
        var text = CleanCell(cell.Text);
        if (DateTime.TryParseExact(text, DateFormats, CultureInfo.InvariantCulture, DateTimeStyles.None, out var parsed))
        {
            result = new DateTimeOffset(DateTime.SpecifyKind(parsed, DateTimeKind.Unspecified), BeijingOffset);
            return true;
        }

        if ((cell.IsNumeric || text.Length > 0)
            && double.TryParse(text, NumberStyles.Float, CultureInfo.InvariantCulture, out var serial)
            && serial > 20000 && serial < 100000)
        {
            // OpenXML/Excel 1900 日期系统基准为 1899-12-30（已包含 1900 闰年兼容偏移）。
            var seconds = Math.Round(serial * 86400.0);
            var dt = new DateTime(1899, 12, 30, 0, 0, 0, DateTimeKind.Unspecified).AddSeconds(seconds);
            result = new DateTimeOffset(dt, BeijingOffset);
            return true;
        }

        result = default;
        return false;
    }

    private static bool TryParseAmountCents(string text, out long cents)
    {
        var cleaned = text
            .Replace("¥", "", StringComparison.Ordinal)
            .Replace("￥", "", StringComparison.Ordinal)
            .Replace("元", "", StringComparison.Ordinal)
            .Replace(",", "", StringComparison.Ordinal)
            .Trim();
        if (decimal.TryParse(cleaned, NumberStyles.Number | NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture, out var value))
        {
            cents = (long)Math.Round(Math.Abs(value) * 100m, MidpointRounding.AwayFromZero);
            return true;
        }
        cents = 0;
        return false;
    }

    private static string CleanCell(string value) =>
        value.Trim().Trim('\t', '\uFEFF', '\u200B');

    private static List<List<RawCell>> ReadXlsxRows(byte[] data)
    {
        using var stream = new MemoryStream(data, writable: false);
        using var archive = new ZipArchive(stream, ZipArchiveMode.Read, leaveOpen: false);

        var sharedStrings = ReadSharedStrings(archive);
        var sheetPath = ResolveFirstWorksheetPath(archive)
            ?? throw new InvalidDataException(L10n.Text("无法在账单 .xlsx 中找到工作表。"));

        var sheetEntry = archive.GetEntry(sheetPath)
            ?? archive.Entries.FirstOrDefault(e => string.Equals(e.FullName, sheetPath, StringComparison.OrdinalIgnoreCase))
            ?? throw new InvalidDataException(L10n.Text("无法读取账单工作表内容。"));

        using var sheetStream = sheetEntry.Open();
        var doc = XDocument.Load(sheetStream);
        var rows = new List<List<RawCell>>();

        foreach (var rowEl in doc.Descendants().Where(e => e.Name.LocalName == "row"))
        {
            var row = new List<RawCell>();
            var nextCol = 0;
            foreach (var cellEl in rowEl.Elements().Where(e => e.Name.LocalName == "c"))
            {
                var cellRef = cellEl.Attribute("r")?.Value;
                var colIndex = TryParseColumnIndex(cellRef, out var parsedCol) ? parsedCol : nextCol;
                while (row.Count < colIndex)
                    row.Add(new RawCell(string.Empty, false));
                nextCol = colIndex + 1;

                var typeAttr = cellEl.Attribute("t")?.Value;
                var (text, isNumeric) = ReadXlsxCellValue(cellEl, typeAttr, sharedStrings);
                if (colIndex < row.Count)
                    row[colIndex] = new RawCell(text, isNumeric);
                else
                    row.Add(new RawCell(text, isNumeric));
            }
            if (row.Count > 0)
                rows.Add(row);
        }

        return rows;
    }

    private static List<string> ReadSharedStrings(ZipArchive archive)
    {
        var result = new List<string>();
        var entry = archive.GetEntry("xl/sharedStrings.xml")
            ?? archive.Entries.FirstOrDefault(e => string.Equals(e.FullName, "xl/sharedStrings.xml", StringComparison.OrdinalIgnoreCase));
        if (entry is null)
            return result;

        using var stream = entry.Open();
        var doc = XDocument.Load(stream);
        foreach (var si in doc.Descendants().Where(e => e.Name.LocalName == "si"))
        {
            var sb = new StringBuilder();
            foreach (var t in si.Descendants().Where(e => e.Name.LocalName == "t"))
                sb.Append(t.Value);
            result.Add(sb.ToString());
        }
        return result;
    }

    private static string? ResolveFirstWorksheetPath(ZipArchive archive)
    {
        var workbookEntry = archive.GetEntry("xl/workbook.xml")
            ?? archive.Entries.FirstOrDefault(e => string.Equals(e.FullName, "xl/workbook.xml", StringComparison.OrdinalIgnoreCase));
        var relsEntry = archive.GetEntry("xl/_rels/workbook.xml.rels")
            ?? archive.Entries.FirstOrDefault(e => string.Equals(e.FullName, "xl/_rels/workbook.xml.rels", StringComparison.OrdinalIgnoreCase));

        if (workbookEntry is not null && relsEntry is not null)
        {
            try
            {
                using var wbStream = workbookEntry.Open();
                var wbDoc = XDocument.Load(wbStream);
                var firstSheet = wbDoc.Descendants().FirstOrDefault(e => e.Name.LocalName == "sheet");
                var relId = firstSheet?.Attributes().FirstOrDefault(a => a.Name.LocalName == "id")?.Value;
                if (!string.IsNullOrEmpty(relId))
                {
                    using var relStream = relsEntry.Open();
                    var relDoc = XDocument.Load(relStream);
                    var target = relDoc.Descendants()
                        .FirstOrDefault(e => e.Name.LocalName == "Relationship" && e.Attribute("Id")?.Value == relId)
                        ?.Attribute("Target")?.Value;
                    if (!string.IsNullOrEmpty(target))
                    {
                        var normalized = target.Replace('\\', '/').TrimStart('/');
                        return normalized.StartsWith("xl/", StringComparison.OrdinalIgnoreCase)
                            ? normalized
                            : "xl/" + normalized;
                    }
                }
            }
            catch
            {
                // 回退到扫描 xl/worksheets/sheet*.xml
            }
        }

        return archive.Entries
            .Select(e => e.FullName)
            .Where(n => n.StartsWith("xl/worksheets/sheet", StringComparison.OrdinalIgnoreCase)
                && n.EndsWith(".xml", StringComparison.OrdinalIgnoreCase))
            .OrderBy(n => n, StringComparer.OrdinalIgnoreCase)
            .FirstOrDefault();
    }

    private static (string Text, bool IsNumeric) ReadXlsxCellValue(
        XElement cellEl,
        string? typeAttr,
        List<string> sharedStrings)
    {
        if (string.Equals(typeAttr, "s", StringComparison.Ordinal))
        {
            var raw = cellEl.Elements().FirstOrDefault(e => e.Name.LocalName == "v")?.Value;
            if (int.TryParse(raw, NumberStyles.Integer, CultureInfo.InvariantCulture, out var idx)
                && idx >= 0 && idx < sharedStrings.Count)
            {
                return (sharedStrings[idx], false);
            }
            return (string.Empty, false);
        }

        if (string.Equals(typeAttr, "inlineStr", StringComparison.Ordinal))
        {
            var sb = new StringBuilder();
            foreach (var t in cellEl.Descendants().Where(e => e.Name.LocalName == "t"))
                sb.Append(t.Value);
            return (sb.ToString(), false);
        }

        if (string.Equals(typeAttr, "str", StringComparison.Ordinal)
            || string.Equals(typeAttr, "e", StringComparison.Ordinal)
            || string.Equals(typeAttr, "b", StringComparison.Ordinal))
        {
            var raw = cellEl.Elements().FirstOrDefault(e => e.Name.LocalName == "v")?.Value ?? string.Empty;
            return (raw, false);
        }

        var numeric = cellEl.Elements().FirstOrDefault(e => e.Name.LocalName == "v")?.Value ?? string.Empty;
        return (numeric, numeric.Length > 0);
    }

    private static bool TryParseColumnIndex(string? cellRef, out int columnIndex)
    {
        columnIndex = 0;
        if (string.IsNullOrEmpty(cellRef))
            return false;
        var hasLetters = false;
        foreach (var ch in cellRef)
        {
            if (ch is >= 'A' and <= 'Z')
            {
                columnIndex = columnIndex * 26 + (ch - 'A' + 1);
                hasLetters = true;
            }
            else if (ch is >= 'a' and <= 'z')
            {
                columnIndex = columnIndex * 26 + (ch - 'a' + 1);
                hasLetters = true;
            }
            else
            {
                break;
            }
        }
        if (!hasLetters)
            return false;
        columnIndex -= 1;
        return columnIndex >= 0;
    }

    private static List<List<RawCell>> ReadCsvRows(byte[] data)
    {
        var text = Encoding.UTF8.GetString(data).TrimStart('\uFEFF');
        var rows = new List<List<RawCell>>();
        var currentRow = new List<RawCell>();
        var field = new StringBuilder();
        var inQuotes = false;

        for (var i = 0; i < text.Length; i++)
        {
            var ch = text[i];
            if (inQuotes)
            {
                if (ch == '"')
                {
                    if (i + 1 < text.Length && text[i + 1] == '"')
                    {
                        field.Append('"');
                        i++;
                    }
                    else
                    {
                        inQuotes = false;
                    }
                }
                else
                {
                    field.Append(ch);
                }
                continue;
            }

            if (ch == '"' && field.Length == 0)
            {
                inQuotes = true;
            }
            else if (ch == ',')
            {
                currentRow.Add(new RawCell(field.ToString(), false));
                field.Clear();
            }
            else if (ch == '\r' || ch == '\n')
            {
                if (ch == '\r' && i + 1 < text.Length && text[i + 1] == '\n')
                    i++;
                currentRow.Add(new RawCell(field.ToString(), false));
                field.Clear();
                if (currentRow.Any(c => c.Text.Length > 0))
                    rows.Add(currentRow);
                currentRow = new List<RawCell>();
            }
            else
            {
                field.Append(ch);
            }
        }

        if (field.Length > 0 || currentRow.Count > 0)
        {
            currentRow.Add(new RawCell(field.ToString(), false));
            if (currentRow.Any(c => c.Text.Length > 0))
                rows.Add(currentRow);
        }

        return rows;
    }
}

/// <summary>持久化管理本地导入过的微信支付红包流水。</summary>
public sealed class WeChatRedPacketStore
{
    public const string FileName = "wechat-pay-redpackets.json";

    private readonly string _directory;

    public WeChatRedPacketStore(string? directory = null) =>
        _directory = directory ?? ConfigStore.DefaultDirectory;

    public WeChatPayBillStoreData Load() =>
        ConfigStore.Load<WeChatPayBillStoreData>(_directory, FileName) ?? new WeChatPayBillStoreData();

    public void Save(WeChatPayBillStoreData data) =>
        ConfigStore.Save(_directory, FileName, data);

    public (WeChatPayBillParseResult Parsed, WeChatPayBillStoreData Merged, int AddedCount) ImportFile(string path)
    {
        var parsed = WeChatPayBillParser.ParseFile(path);
        var existing = Load();

        var byKey = new Dictionary<string, WeChatRedPacketEntry>(StringComparer.Ordinal);
        foreach (var item in existing.Entries)
            byKey[item.DedupeKey] = item;

        var added = 0;
        foreach (var item in parsed.Entries)
        {
            if (!byKey.ContainsKey(item.DedupeKey))
                added++;
            // 新导入的同单号记录可能带更新后的退款状态，覆盖旧状态。
            byKey[item.DedupeKey] = item;
        }

        var mergedEntries = byKey.Values
            .OrderByDescending(e => e.TransactionTime)
            .ThenBy(e => e.TransactionId, StringComparer.Ordinal)
            .ToList();

        var sources = new List<string>(existing.SourceFiles);
        var fileName = Path.GetFileName(path);
        if (!string.IsNullOrEmpty(fileName) && !sources.Contains(fileName, StringComparer.OrdinalIgnoreCase))
            sources.Add(fileName);
        if (sources.Count > 20)
            sources = sources.GetRange(sources.Count - 20, 20);

        var merged = new WeChatPayBillStoreData
        {
            AccountNickname = parsed.AccountNickname ?? existing.AccountNickname,
            UpdatedAt = DateTimeOffset.UtcNow,
            SourceFiles = sources,
            Entries = mergedEntries,
        };
        Save(merged);
        return (parsed, merged, added);
    }

    public void Clear()
    {
        var path = Path.Combine(_directory, FileName);
        if (File.Exists(path))
            File.Delete(path);
    }
}

/// <summary>将微信支付账单中的红包金额精准匹配并回填到微信流导出的 Markdown 笔记中。</summary>
public static class RedPacketBackfill
{
    private const string RedPacketPrefix = "[微信红包]";

    private static readonly Regex MessageHeader = new(
        @"^\*\*(?<sender>.+?)\*\* · (?<stamp>\d{4}-\d{2}-\d{2} \d{2}:\d{2})$",
        RegexOptions.Multiline | RegexOptions.Compiled);

    private static readonly Regex BackfillSuffixPattern = new(
        @"（(?:红包实际金额[：:])?¥\d+(?:\.\d{2})?(?:，[^）]+)?）$",
        RegexOptions.Compiled);

    private static readonly Regex CanonicalFilledPattern = new(
        @"（红包实际金额[：:]¥\d+(?:\.\d{2})?(?:，[^）]+)?）$",
        RegexOptions.Compiled);

    private static readonly Regex ChatFrontMatterPattern = new(
        @"^chat:\s*(?<val>.+)$",
        RegexOptions.Multiline | RegexOptions.Compiled);

    private static readonly Regex TitleFrontMatterPattern = new(
        @"^title:\s*(?<val>.+)$",
        RegexOptions.Multiline | RegexOptions.Compiled);

    private static readonly Regex GroupCountSuffixPattern = new(
        @"\(\d+\)$",
        RegexOptions.Compiled);

    private static readonly Regex BracketSuffixPattern = new(
        @"\s*[\(（][^)）]*[\)）]\s*$",
        RegexOptions.Compiled);

    private sealed record NoteSlot(
        int FileIndex,
        int LineStart,
        int LineLength,
        string OriginalLine,
        string Sender,
        DateTimeOffset MessageMinuteStart,
        string ChatName,
        HashSet<string> Participants);

    private sealed record NoteDocument(
        string Path,
        string NormalizedMarkdown,
        bool UsesCrlf,
        bool HasBom,
        List<NoteSlot> Slots,
        int AlreadyFilledCount);

    private sealed record CandidateMatch(
        NoteSlot Slot,
        WeChatRedPacketEntry Entry,
        int Score,
        double AbsDeltaSeconds);

    /// <summary>剥离微信流回填的红包金额后缀，避免影响增量合并去重。</summary>
    public static string StripBackfillSuffix(string line)
    {
        if (!line.StartsWith(RedPacketPrefix, StringComparison.Ordinal))
            return line;
        return BackfillSuffixPattern.Replace(line, string.Empty);
    }

    /// <summary>格式化追加在 `[微信红包]` 行末尾的金额标注。</summary>
    public static string FormatAnnotation(WeChatRedPacketEntry entry) =>
        entry.IsRefunded
            ? $"（红包实际金额：{entry.FormattedAmount}，{entry.Status}）"
            : $"（红包实际金额：{entry.FormattedAmount}）";

    /// <summary>对单篇 Markdown 文本做红包金额回填（供导出时即时补全与单元测试）。</summary>
    public static (string Markdown, int MatchedCount, int AlreadyFilledCount, int UnmatchedCount) ApplyToMarkdown(
        string markdown,
        WeChatPayBillStoreData billData,
        string? chatNameHint = null,
        TimeZoneInfo? timeZone = null)
    {
        if (billData.Entries.Count == 0 || string.IsNullOrEmpty(markdown))
            return (markdown, 0, 0, 0);

        var zone = timeZone ?? TimeZoneInfo.Local;
        var doc = ParseNoteDocument(path: string.Empty, markdown, chatNameHint, zone, fileIndex: 0);
        if (doc is null)
            return (markdown, 0, 0, 0);

        if (doc.Slots.Count == 0)
            return (markdown, 0, doc.AlreadyFilledCount, 0);

        var assignments = AssignMatches([doc], billData, zone);
        if (!assignments.TryGetValue(0, out var fileAssignments) || fileAssignments.Count == 0)
            return (markdown, 0, doc.AlreadyFilledCount, doc.Slots.Count);

        var updated = RebuildMarkdown(doc, fileAssignments);
        return (updated, fileAssignments.Count, doc.AlreadyFilledCount, doc.Slots.Count - fileAssignments.Count);
    }

    /// <summary>递归扫描一个或多个知识库目录中的所有微信流 Markdown 笔记，全局最佳匹配回填红包金额。</summary>
    public static RedPacketBackfillSummary BackfillDirectories(
        IEnumerable<string> rootDirectories,
        WeChatPayBillStoreData billData,
        TimeZoneInfo? timeZone = null)
    {
        var zone = timeZone ?? TimeZoneInfo.Local;
        var markdownPaths = new List<string>();
        var seenPaths = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

        foreach (var root in rootDirectories)
        {
            if (string.IsNullOrWhiteSpace(root) || !Directory.Exists(root))
                continue;
            foreach (var file in EnumerateMarkdownFiles(root))
            {
                var full = Path.GetFullPath(file);
                if (seenPaths.Add(full))
                    markdownPaths.Add(full);
            }
        }

        markdownPaths.Sort(StringComparer.OrdinalIgnoreCase);
        var docs = new List<NoteDocument>();
        var alreadyFilled = 0;
        var totalSlots = 0;

        for (var i = 0; i < markdownPaths.Count; i++)
        {
            string raw;
            try
            {
                raw = File.ReadAllText(markdownPaths[i]);
            }
            catch
            {
                continue;
            }
            var doc = ParseNoteDocument(markdownPaths[i], raw, chatNameHint: null, zone, fileIndex: docs.Count);
            if (doc is null)
                continue;
            alreadyFilled += doc.AlreadyFilledCount;
            totalSlots += doc.Slots.Count;
            docs.Add(doc);
        }

        if (docs.Count == 0 || billData.Entries.Count == 0)
        {
            return new RedPacketBackfillSummary(
                ScannedFiles: docs.Count,
                UpdatedFiles: 0,
                MatchedMessages: 0,
                AlreadyFilledMessages: alreadyFilled,
                UnmatchedMessages: totalSlots,
                UpdatedFilePaths: []);
        }

        var assignments = AssignMatches(docs, billData, zone);
        var updatedPaths = new List<string>();
        var matchedTotal = 0;

        foreach (var (fileIndex, fileAssignments) in assignments.OrderBy(kv => kv.Key))
        {
            if (fileAssignments.Count == 0)
                continue;
            var doc = docs[fileIndex];
            var rewritten = RebuildMarkdown(doc, fileAssignments);
            if (string.Equals(rewritten, File.ReadAllText(doc.Path), StringComparison.Ordinal))
                continue;

            WriteAtomic(doc.Path, rewritten, doc.HasBom);
            updatedPaths.Add(doc.Path);
            matchedTotal += fileAssignments.Count;
        }

        return new RedPacketBackfillSummary(
            ScannedFiles: docs.Count,
            UpdatedFiles: updatedPaths.Count,
            MatchedMessages: matchedTotal,
            AlreadyFilledMessages: alreadyFilled,
            UnmatchedMessages: totalSlots - matchedTotal,
            UpdatedFilePaths: updatedPaths);
    }

    private static IEnumerable<string> EnumerateMarkdownFiles(string root)
    {
        var pending = new Stack<string>();
        pending.Push(root);
        while (pending.Count > 0)
        {
            var dir = pending.Pop();
            IEnumerable<string> files;
            try
            {
                files = Directory.EnumerateFiles(dir, "*.md");
            }
            catch
            {
                continue;
            }
            foreach (var file in files)
                yield return file;

            IEnumerable<string> subDirs;
            try
            {
                subDirs = Directory.EnumerateDirectories(dir);
            }
            catch
            {
                continue;
            }
            foreach (var sub in subDirs)
            {
                var name = Path.GetFileName(sub);
                if (name.StartsWith('.')
                    || string.Equals(name, "附件", StringComparison.OrdinalIgnoreCase)
                    || string.Equals(name, "attachments", StringComparison.OrdinalIgnoreCase)
                    || string.Equals(name, "archives", StringComparison.OrdinalIgnoreCase))
                {
                    continue;
                }
                pending.Push(sub);
            }
        }
    }

    private static NoteDocument? ParseNoteDocument(
        string path,
        string rawMarkdown,
        string? chatNameHint,
        TimeZoneInfo zone,
        int fileIndex)
    {
        var hasBom = rawMarkdown.StartsWith('\uFEFF');
        var usesCrlf = rawMarkdown.Contains("\r\n", StringComparison.Ordinal);
        var normalized = rawMarkdown.TrimStart('\uFEFF').Replace("\r\n", "\n", StringComparison.Ordinal);

        if (!normalized.StartsWith("---\n", StringComparison.Ordinal))
            return null;
        var closing = normalized.IndexOf("\n---", 3, StringComparison.Ordinal);
        if (closing < 0)
            return null;
        var frontMatter = normalized[4..closing];
        if (!frontMatter.Contains("source: WeChat", StringComparison.Ordinal))
            return null;

        var chatName = ResolveChatName(frontMatter, chatNameHint, path);
        var headers = MessageHeader.Matches(normalized);
        if (headers.Count == 0)
            return new NoteDocument(path, normalized, usesCrlf, hasBom, [], 0);

        var participants = new HashSet<string>(StringComparer.Ordinal);
        for (var i = 0; i < headers.Count; i++)
            participants.Add(headers[i].Groups["sender"].Value.Trim());

        var slots = new List<NoteSlot>();
        var alreadyFilled = 0;

        for (var i = 0; i < headers.Count; i++)
        {
            var header = headers[i];
            var sender = header.Groups["sender"].Value.Trim();
            var stamp = header.Groups["stamp"].Value;
            if (!DateTime.TryParseExact(stamp, "yyyy-MM-dd HH:mm", CultureInfo.InvariantCulture, DateTimeStyles.None, out var localMinute))
                continue;
            var offset = zone.GetUtcOffset(localMinute);
            var msgMinute = new DateTimeOffset(DateTime.SpecifyKind(localMinute, DateTimeKind.Unspecified), offset);

            var bodyStart = header.Index + header.Length;
            var bodyEnd = i + 1 < headers.Count ? headers[i + 1].Index : normalized.Length;

            // 扫描该消息正文里的每一行，找出以 `[微信红包]` 开头的行。
            var cursor = bodyStart;
            while (cursor < bodyEnd)
            {
                var lineEnd = normalized.IndexOf('\n', cursor);
                if (lineEnd < 0 || lineEnd > bodyEnd)
                    lineEnd = bodyEnd;
                var line = normalized[cursor..lineEnd];
                var trimmedEnd = line.TrimEnd();
                if (trimmedEnd.StartsWith(RedPacketPrefix, StringComparison.Ordinal))
                {
                    if (CanonicalFilledPattern.IsMatch(trimmedEnd))
                    {
                        alreadyFilled++;
                    }
                    else
                    {
                        slots.Add(new NoteSlot(
                            FileIndex: fileIndex,
                            LineStart: cursor,
                            LineLength: line.Length,
                            OriginalLine: StripBackfillSuffix(trimmedEnd),
                            Sender: sender,
                            MessageMinuteStart: msgMinute,
                            ChatName: chatName,
                            Participants: participants));
                    }
                }
                cursor = lineEnd + 1;
            }
        }

        return new NoteDocument(path, normalized, usesCrlf, hasBom, slots, alreadyFilled);
    }

    private static Dictionary<int, List<(NoteSlot Slot, WeChatRedPacketEntry Entry)>> AssignMatches(
        List<NoteDocument> docs,
        WeChatPayBillStoreData billData,
        TimeZoneInfo zone)
    {
        var candidates = new List<CandidateMatch>();
        var accountNickname = string.IsNullOrWhiteSpace(billData.AccountNickname)
            ? null
            : billData.AccountNickname.Trim();

        foreach (var doc in docs)
        {
            foreach (var slot in doc.Slots)
            {
                foreach (var entry in billData.Entries)
                {
                    if (TryScoreCandidate(slot, entry, accountNickname, zone, out var score, out var absDelta))
                        candidates.Add(new CandidateMatch(slot, entry, score, absDelta));
                }
            }
        }

        candidates.Sort((a, b) =>
        {
            var scoreCmp = b.Score.CompareTo(a.Score);
            if (scoreCmp != 0)
                return scoreCmp;
            var deltaCmp = a.AbsDeltaSeconds.CompareTo(b.AbsDeltaSeconds);
            if (deltaCmp != 0)
                return deltaCmp;
            return a.Slot.FileIndex != b.Slot.FileIndex
                ? a.Slot.FileIndex.CompareTo(b.Slot.FileIndex)
                : a.Slot.LineStart.CompareTo(b.Slot.LineStart);
        });

        var usedSlots = new HashSet<(int FileIndex, int LineStart)>();
        var usedEntries = new HashSet<string>(StringComparer.Ordinal);
        var result = new Dictionary<int, List<(NoteSlot, WeChatRedPacketEntry)>>();

        foreach (var candidate in candidates)
        {
            var slotKey = (candidate.Slot.FileIndex, candidate.Slot.LineStart);
            var entryKey = candidate.Entry.DedupeKey;
            if (!usedSlots.Add(slotKey))
                continue;
            if (!usedEntries.Add(entryKey))
            {
                usedSlots.Remove(slotKey);
                continue;
            }
            if (!result.TryGetValue(candidate.Slot.FileIndex, out var list))
            {
                list = [];
                result[candidate.Slot.FileIndex] = list;
            }
            list.Add((candidate.Slot, candidate.Entry));
        }

        return result;
    }

    private static bool TryScoreCandidate(
        NoteSlot slot,
        WeChatRedPacketEntry entry,
        string? accountNickname,
        TimeZoneInfo zone,
        out int score,
        out double absDeltaSeconds)
    {
        score = 0;
        var txInZone = TimeZoneInfo.ConvertTime(entry.TransactionTime, zone);
        var windowStart = slot.MessageMinuteStart;
        var windowEnd = windowStart.AddSeconds(59);

        // 聊天时间精确到分钟 [HH:mm:00, HH:mm:59]，落入同一分钟视为 0 秒误差。
        double signedDelta;
        if (txInZone < windowStart)
            signedDelta = (txInZone - windowStart).TotalSeconds;
        else if (txInZone > windowEnd)
            signedDelta = (txInZone - windowEnd).TotalSeconds;
        else
            signedDelta = 0;

        absDeltaSeconds = Math.Abs(signedDelta);

        var senderIsMe = accountNickname is not null && NamesExactMatch(slot.Sender, accountNickname);
        var senderIsOther = accountNickname is not null && !senderIsMe;

        if (senderIsMe)
        {
            if (entry.Direction != WeChatRedPacketDirection.Sent)
                return false;
            if (absDeltaSeconds > 120)
                return false;

            if (entry.IsGroup)
            {
                var looksGroup = slot.Participants.Count > 2
                    || slot.ChatName.Contains('群')
                    || GroupCountSuffixPattern.IsMatch(slot.ChatName);
                score = (looksGroup ? 850 : 550) - (int)Math.Min(120, absDeltaSeconds);
                return true;
            }

            var nameScore = BestCounterpartyMatchScore(entry.Counterparty, slot.ChatName, slot.Participants, accountNickname);
            if (nameScore > 0)
            {
                score = nameScore + (absDeltaSeconds == 0 ? 100 : Math.Max(0, 80 - (int)absDeltaSeconds));
                return true;
            }

            // 好友改了备注名导致聊天名≠账单对方名：允许同分钟内（±60s）低优先级降级匹配。
            if (absDeltaSeconds <= 60)
            {
                score = 200 - (int)absDeltaSeconds;
                return true;
            }
            return false;
        }

        if (senderIsOther)
        {
            if (entry.Direction != WeChatRedPacketDirection.Received)
                return false;

            var nameScore = CompareNames(entry.Counterparty, slot.Sender);
            if (nameScore > 0)
            {
                // 收到红包可能是在对方发出后若干分钟甚至 24 小时内才点开拆包。
                if (signedDelta < -120 || signedDelta > 86400)
                    return false;
                var timePenalty = (int)Math.Min(400, absDeltaSeconds / 30.0);
                score = nameScore + (absDeltaSeconds == 0 ? 100 : 0) - timePenalty;
                return true;
            }

            // 无名称匹配时仅允许极窄时间窗（±60s）降级匹配，防止误配群里别人未领红包。
            if (absDeltaSeconds <= 60)
            {
                score = 180 - (int)absDeltaSeconds;
                return true;
            }
            return false;
        }

        // 账单无微信昵称元信息时的兜底匹配逻辑。
        if (entry.Direction == WeChatRedPacketDirection.Received)
        {
            var nameScore = CompareNames(entry.Counterparty, slot.Sender);
            if (nameScore > 0 && signedDelta >= -120 && signedDelta <= 86400)
            {
                score = nameScore - (int)Math.Min(400, absDeltaSeconds / 30.0);
                return true;
            }
        }
        else
        {
            if (absDeltaSeconds > 120)
                return false;
            if (entry.IsGroup)
            {
                score = 500 - (int)absDeltaSeconds;
                return true;
            }
            var nameScore = BestCounterpartyMatchScore(entry.Counterparty, slot.ChatName, slot.Participants, excludeName: slot.Sender);
            if (nameScore > 0)
            {
                score = nameScore - (int)absDeltaSeconds;
                return true;
            }
        }

        return false;
    }

    private static int BestCounterpartyMatchScore(
        string counterparty,
        string chatName,
        HashSet<string> participants,
        string? excludeName)
    {
        var best = CompareNames(counterparty, chatName);
        foreach (var participant in participants)
        {
            if (excludeName is not null && NamesExactMatch(participant, excludeName))
                continue;
            best = Math.Max(best, CompareNames(counterparty, participant));
        }
        return best;
    }

    private static int CompareNames(string a, string b)
    {
        if (string.IsNullOrWhiteSpace(a) || string.IsNullOrWhiteSpace(b))
            return 0;
        if (NamesExactMatch(a, b))
            return 1000;

        var sa = StripBracketSuffix(a);
        var sb = StripBracketSuffix(b);
        if (sa.Length > 0 && sb.Length > 0 && NamesExactMatch(sa, sb))
            return 800;

        if (sa.Length >= 2 && sb.Length >= 2
            && (sa.Contains(sb, StringComparison.OrdinalIgnoreCase) || sb.Contains(sa, StringComparison.OrdinalIgnoreCase)))
        {
            return 600;
        }
        return 0;
    }

    private static bool NamesExactMatch(string a, string b) =>
        string.Equals(NormalizeName(a), NormalizeName(b), StringComparison.OrdinalIgnoreCase);

    private static string NormalizeName(string value) =>
        value.Trim().Normalize(NormalizationForm.FormC);

    private static string StripBracketSuffix(string value)
    {
        var text = NormalizeName(value);
        text = BracketSuffixPattern.Replace(text, string.Empty);
        return text.Trim();
    }

    private static string ResolveChatName(string frontMatter, string? hint, string path)
    {
        if (!string.IsNullOrWhiteSpace(hint))
            return CleanChatName(hint);

        var chatMatch = ChatFrontMatterPattern.Match(frontMatter);
        if (chatMatch.Success)
        {
            var value = UnquoteYaml(chatMatch.Groups["val"].Value);
            if (value.Length > 0)
                return CleanChatName(value);
        }

        var titleMatch = TitleFrontMatterPattern.Match(frontMatter);
        if (titleMatch.Success)
        {
            var value = UnquoteYaml(titleMatch.Groups["val"].Value);
            if (value.Length > 0)
                return CleanChatName(value);
        }

        if (!string.IsNullOrEmpty(path))
            return CleanChatName(Path.GetFileNameWithoutExtension(path));

        return string.Empty;
    }

    private static string CleanChatName(string raw)
    {
        var name = raw.Trim();
        if (name.EndsWith("的聊天", StringComparison.Ordinal) && name.Length > 3)
            name = name[..^3];
        return name.Trim();
    }

    private static string UnquoteYaml(string raw)
    {
        var trimmed = raw.Trim();
        if (trimmed.Length >= 2 && trimmed[0] == '"' && trimmed[^1] == '"')
        {
            return trimmed[1..^1]
                .Replace("\\\"", "\"", StringComparison.Ordinal)
                .Replace("\\\\", "\\", StringComparison.Ordinal);
        }
        if (trimmed.Length >= 2 && trimmed[0] == '\'' && trimmed[^1] == '\'')
            return trimmed[1..^1].Replace("''", "'", StringComparison.Ordinal);
        return trimmed;
    }

    private static string RebuildMarkdown(
        NoteDocument doc,
        List<(NoteSlot Slot, WeChatRedPacketEntry Entry)> assignments)
    {
        var sb = new StringBuilder(doc.NormalizedMarkdown.Length + assignments.Count * 16);
        var cursor = 0;
        foreach (var (slot, entry) in assignments.OrderBy(a => a.Slot.LineStart))
        {
            sb.Append(doc.NormalizedMarkdown, cursor, slot.LineStart - cursor);
            sb.Append(slot.OriginalLine);
            sb.Append(FormatAnnotation(entry));
            cursor = slot.LineStart + slot.LineLength;
        }
        sb.Append(doc.NormalizedMarkdown, cursor, doc.NormalizedMarkdown.Length - cursor);
        var result = sb.ToString();
        return doc.UsesCrlf ? result.Replace("\n", "\r\n", StringComparison.Ordinal) : result;
    }

    private static void WriteAtomic(string path, string content, bool includeBom)
    {
        var staging = path + ".tmp";
        File.WriteAllText(staging, content, new UTF8Encoding(encoderShouldEmitUTF8Identifier: includeBom));
        File.Move(staging, path, overwrite: true);
    }
}
