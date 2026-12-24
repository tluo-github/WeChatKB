using System.Globalization;
using System.Text;
using System.Text.RegularExpressions;

namespace WeChatBridge.Windows.Core;

/// <summary>
/// Turns one verified WeChat archive into a self-contained, standard Markdown
/// document matching macOS <c>MarkdownNote</c> (<c>ObsidianNote.swift</c>):
/// standard CommonMark links under <c>attachments/</c> and no raw ZIP copy.
/// </summary>
public static class ObsidianNote
{
    public const string AttachmentsDirectoryName = "attachments";

    /// <summary>The rendered message header line a note carries per record.</summary>
    private static readonly Regex MessageHeader = new(
        @"^\*\*(?<sender>.+?)\*\* · (?<stamp>\d{4}-\d{2}-\d{2} \d{2}:\d{2})$",
        RegexOptions.Multiline | RegexOptions.Compiled);

    /// <summary>What <see cref="TryMerge"/> decided for an existing note.</summary>
    public enum MergeOutcome
    {
        /// <summary>Not a note this writer produced (or no records to merge) — the caller should pick a fresh file name.</summary>
        NotApplicable,
        /// <summary>Every incoming record is already in the note — leave it untouched.</summary>
        NothingNew,
        /// <summary>New records were appended; the out parameter holds the full replacement markdown.</summary>
        Merged,
    }

    private static readonly HashSet<string> ImageExtensions = new(StringComparer.OrdinalIgnoreCase)
    {
        "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "bmp", "tif", "tiff", "svg", "avif",
    };

    /// <summary>
    /// A clean chat title and folder name matching macOS <c>MarkdownNote.title</c>.
    /// The name captured from WeChat's title bar wins; transcript participants
    /// are only a fallback when OCR/UIA found nothing.
    /// </summary>
    public static string Title(
        string? chatName,
        WeChatNativeArchive.Transcript? transcript,
        string archiveName)
    {
        if (Usable(chatName) is { } usable)
            return usable;
        var participants = OrderedParticipants(transcript);
        switch (participants.Count)
        {
            case 1:
                return $"{participants[0]}的聊天";
            case 2:
                return $"{participants[0]}与{participants[1]}的聊天";
            case > 2:
                return $"{participants[0]}等{participants.Count}人的聊天";
            default:
                break;
        }
        return Path.GetFileNameWithoutExtension(archiveName);
    }

    public static string Render(
        string title,
        string? chatName,
        string? sceneName,
        DateTimeOffset createdAt,
        WeChatNativeArchive.Transcript? transcript,
        string archiveName = "",
        IReadOnlyDictionary<string, string>? attachments = null,
        TimeZoneInfo? timeZone = null,
        bool archiveIsStandaloneFile = false)
    {
        var zone = timeZone ?? TimeZoneInfo.Local;
        string Stamp(DateTimeOffset value) => StampFor(value, zone);

        var yaml = new List<string>
        {
            "---",
            $"title: {Quoted(title)}",
            "source: WeChat",
        };
        if (Usable(chatName) is { } cleanChat)
            yaml.Add($"chat: {Quoted(cleanChat)}");
        if (Usable(sceneName) is { } cleanScene)
            yaml.Add($"scene: {Quoted(cleanScene)}");
        yaml.Add($"exported: {Stamp(createdAt)}");
        if (transcript?.Records is { } counted)
            yaml.Add($"messages: {counted.Count}");
        if (archiveIsStandaloneFile && !string.IsNullOrEmpty(archiveName))
            yaml.Add($"archive: {Quoted($"{AttachmentsDirectoryName}/{archiveName}")}");
        yaml.Add("---");

        var lines = new List<string>(yaml)
        {
            "",
            $"# {title}",
            "",
            archiveIsStandaloneFile && !string.IsNullOrEmpty(archiveName)
                ? $"> 来源：微信 · 原始文件：{MarkdownLink(archiveName, AttachmentsDirectoryName, preferImageEmbed: false)}"
                : "> 来源：微信",
        };

        var emittedAttachments = new HashSet<string>(StringComparer.Ordinal);
        if (transcript is not null)
        {
            lines.Add("");
            lines.Add("## 聊天记录");
            if (transcript.Records is { Count: > 0 } records)
            {
                foreach (var record in records)
                {
                    lines.Add("");
                    lines.Add($"**{record.Sender}** · {Stamp(record.Date)}");
                    lines.Add("");
                    lines.Add(record.Text);
                    foreach (var attachment in ReferencedAttachments(record.Text, attachments))
                    {
                        emittedAttachments.Add(attachment);
                        lines.Add("");
                        lines.Add(AttachmentLink(attachment));
                    }
                }
            }
            else
            {
                lines.Add("");
                lines.Add(transcript.Body);
            }
        }
        else if (archiveIsStandaloneFile && !string.IsNullOrEmpty(archiveName))
        {
            lines.Add("");
            lines.Add("## 附件");
            lines.Add("");
            lines.Add(AttachmentLink(archiveName));
        }
        else
        {
            lines.Add("");
            lines.Add("未能从原始归档中解析聊天文本。");
        }

        var remaining = UnreferencedAttachments(attachments, emittedAttachments);
        if (remaining.Count > 0)
        {
            lines.Add("");
            lines.Add("## 其他附件");
            foreach (var attachment in remaining)
            {
                lines.Add("");
                lines.Add(AttachmentLink(attachment));
            }
        }

        lines.Add("");
        return string.Join('\n', lines);
    }

    /// <summary>
    /// 找出这次导出中尚未出现在已有笔记里的新消息；返回 null 表示该文件不是微信流生成的笔记或无结构化消息。
    /// </summary>
    public static List<WeChatTranscriptRecord>? FreshRecords(
        string existingMarkdown,
        WeChatNativeArchive.Transcript transcript,
        TimeZoneInfo? timeZone = null)
    {
        var zone = timeZone ?? TimeZoneInfo.Local;
        var parsed = ParseExistingForMerge(existingMarkdown, transcript, zone);
        return parsed?.Fresh;
    }

    /// <summary>
    /// Adds only records that are not already present in a note generated by
    /// WeChatKB. A user's unrelated same-named note is never rewritten.
    /// </summary>
    public static MergeOutcome TryMerge(
        string existingMarkdown,
        WeChatNativeArchive.Transcript transcript,
        IReadOnlyDictionary<string, string>? attachments,
        string? archiveName,
        string? chatName,
        string? sceneName,
        DateTimeOffset mergedAt,
        out string? mergedMarkdown,
        TimeZoneInfo? timeZone = null)
    {
        mergedMarkdown = null;
        var zone = timeZone ?? TimeZoneInfo.Local;
        var parsed = ParseExistingForMerge(existingMarkdown, transcript, zone);
        if (parsed is null)
            return MergeOutcome.NotApplicable;

        var fresh = parsed.Fresh;
        if (fresh.Count == 0)
            return MergeOutcome.NothingNew;

        var frontLines = parsed.FrontMatter;
        void Upsert(string name, string line)
        {
            var at = frontLines.FindIndex(l => l.StartsWith(name + ":", StringComparison.Ordinal));
            if (at >= 0) frontLines[at] = line; else frontLines.Add(line);
        }
        Upsert("exported", $"exported: {StampFor(mergedAt, zone)}");
        Upsert("messages", $"messages: {parsed.ExistingCount + fresh.Count}");
        if (Usable(chatName) is { } cleanChat
            && !frontLines.Any(l => l.StartsWith("chat:", StringComparison.Ordinal)))
            frontLines.Add($"chat: {Quoted(cleanChat)}");
        if (Usable(sceneName) is { } cleanScene
            && !frontLines.Any(l => l.StartsWith("scene:", StringComparison.Ordinal)))
            frontLines.Add($"scene: {Quoted(cleanScene)}");

        var merged = new StringBuilder(parsed.Body.Length + 256);
        merged.Append("---\n").AppendJoin('\n', frontLines).Append("\n---");
        merged.Append(parsed.Body.TrimEnd('\n'));
        merged.Append('\n');
        if (!parsed.Body.Contains("\n## 聊天记录\n", StringComparison.Ordinal))
            merged.Append("\n## 聊天记录\n");
        merged.Append("\n> 追加记录（").Append(StampFor(mergedAt, zone)).Append("）\n");

        var emittedAttachments = new HashSet<string>(StringComparer.Ordinal);
        foreach (var record in fresh)
        {
            merged.Append("\n**").Append(record.Sender).Append("** · ")
                .Append(StampFor(record.Date, zone)).Append("\n\n")
                .Append(record.Text).Append('\n');
            foreach (var attachment in ReferencedAttachments(record.Text, attachments))
            {
                emittedAttachments.Add(attachment);
                merged.Append('\n').Append(AttachmentLink(attachment)).Append('\n');
            }
        }

        var remaining = UnreferencedAttachments(attachments, emittedAttachments);
        if (remaining.Count > 0)
        {
            merged.Append("\n### 追加附件\n");
            foreach (var attachment in remaining)
                merged.Append('\n').Append(AttachmentLink(attachment)).Append('\n');
        }

        mergedMarkdown = merged.ToString();
        return MergeOutcome.Merged;
    }

    private sealed record ExistingMergeContext(
        List<string> FrontMatter,
        string Body,
        int ExistingCount,
        List<WeChatTranscriptRecord> Fresh);

    private static ExistingMergeContext? ParseExistingForMerge(
        string existingMarkdown,
        WeChatNativeArchive.Transcript transcript,
        TimeZoneInfo zone)
    {
        if (transcript.Records is not { Count: > 0 } records)
            return null;
        var normalized = existingMarkdown
            .TrimStart('\uFEFF')
            .Replace("\r\n", "\n", StringComparison.Ordinal);
        if (!normalized.StartsWith("---\n", StringComparison.Ordinal))
            return null;
        var closing = normalized.IndexOf("\n---", 3, StringComparison.Ordinal);
        if (closing < 0)
            return null;

        var frontLines = normalized[4..closing].Split('\n').ToList();
        if (!frontLines.Contains("source: WeChat"))
            return null;

        var headers = MessageHeader.Matches(normalized);
        var known = new HashSet<string>(StringComparer.Ordinal);
        for (var index = 0; index < headers.Count; index++)
        {
            var bodyStart = headers[index].Index + headers[index].Length;
            var bodyEnd = index + 1 < headers.Count ? headers[index + 1].Index : normalized.Length;
            known.Add(MessageKey(
                headers[index].Groups["sender"].Value,
                headers[index].Groups["stamp"].Value,
                normalized[bodyStart..bodyEnd]));
        }

        var fresh = records
            .Where(record => !known.Contains(
                MessageKey(record.Sender, StampFor(record.Date, zone), record.Text)))
            .ToList();

        return new ExistingMergeContext(
            frontLines,
            normalized[(closing + 4)..],
            headers.Count,
            fresh);
    }

    /// <summary>
    /// One record's identity in a note: sender, minute, and the body stripped
    /// of blank edges, attachment link lines (both legacy wiki-links and
    /// standard Markdown links), and backfilled red-packet amount suffixes.
    /// </summary>
    private static string MessageKey(string sender, string stamp, string body)
    {
        var lines = body.Replace("\r\n", "\n", StringComparison.Ordinal).Split('\n')
            .Select(line => RedPacketBackfill.StripBackfillSuffix(line.Trim()))
            .Where(line => line.Length > 0
                && !line.StartsWith("![[", StringComparison.Ordinal)
                && !line.StartsWith("[[", StringComparison.Ordinal)
                && !line.StartsWith("> 追加归档：", StringComparison.Ordinal)
                && !line.StartsWith("> 追加记录（", StringComparison.Ordinal)
                && !string.Equals(line, "## 其他附件", StringComparison.Ordinal)
                && !string.Equals(line, "### 追加附件", StringComparison.Ordinal)
                && !IsAttachmentLinkLine(line))
            .ToList();
        return $"{sender.Trim()}\n{stamp}\n{string.Join('\n', lines)}";
    }

    private static bool IsAttachmentLinkLine(string line)
    {
        var prefix = line.StartsWith("![", StringComparison.Ordinal) || line.StartsWith("[", StringComparison.Ordinal);
        return prefix
            && line.Contains($"]({AttachmentsDirectoryName}/", StringComparison.Ordinal)
            && line.EndsWith(")", StringComparison.Ordinal);
    }

    private static string StampFor(DateTimeOffset value, TimeZoneInfo zone) =>
        TimeZoneInfo.ConvertTime(value, zone)
            .ToString("yyyy-MM-dd HH:mm", CultureInfo.InvariantCulture);

    /// <summary>
    /// Longest UTF-8 name wins: 图片_1.jpg must not steal the hit that belongs
    /// to 图片_11.jpg sitting inside the same message.
    /// </summary>
    private static List<string> ReferencedAttachments(
        string text,
        IReadOnlyDictionary<string, string>? available)
    {
        var result = new List<string>();
        if (available is null || available.Count == 0)
            return result;
        var remaining = text;
        var ordered = available.Keys
            .OrderByDescending(k => Encoding.UTF8.GetByteCount(k))
            .ThenBy(k => k, StringComparer.Ordinal);
        foreach (var name in ordered)
        {
            if (name.Length == 0
                || !remaining.Contains(name, StringComparison.Ordinal)
                || !available.TryGetValue(name, out var saved))
            {
                continue;
            }
            result.Add(saved);
            remaining = remaining.Replace(name, "", StringComparison.Ordinal);
        }
        return result;
    }

    private static List<string> UnreferencedAttachments(
        IReadOnlyDictionary<string, string>? available,
        HashSet<string> emitted)
    {
        var result = new List<string>();
        if (available is null || available.Count == 0)
            return result;
        var seen = new HashSet<string>(emitted, StringComparer.Ordinal);
        foreach (var key in available.Keys.OrderBy(k => k, StringComparer.Ordinal))
        {
            if (available.TryGetValue(key, out var saved) && seen.Add(saved))
                result.Add(saved);
        }
        return result;
    }

    public static string AttachmentLink(string name) =>
        MarkdownLink(name, AttachmentsDirectoryName, preferImageEmbed: true);

    private static string MarkdownLink(string name, string folder, bool preferImageEmbed)
    {
        var label = name
            .Replace("\\", "\\\\", StringComparison.Ordinal)
            .Replace("[", "\\[", StringComparison.Ordinal)
            .Replace("]", "\\]", StringComparison.Ordinal);
        var encoded = EncodePathComponent(name);
        var target = $"{folder}/{encoded}";
        var extension = Path.GetExtension(name).TrimStart('.');
        return preferImageEmbed && ImageExtensions.Contains(extension)
            ? $"![{label}]({target})"
            : $"[{label}]({target})";
    }

    private static string EncodePathComponent(string name)
    {
        var sb = new StringBuilder(name.Length + 8);
        foreach (var ch in name)
        {
            switch (ch)
            {
                case ' ': sb.Append("%20"); break;
                case '%': sb.Append("%25"); break;
                case '(': sb.Append("%28"); break;
                case ')': sb.Append("%29"); break;
                case '#': sb.Append("%23"); break;
                case '?': sb.Append("%3F"); break;
                case '[': sb.Append("%5B"); break;
                case ']': sb.Append("%5D"); break;
                case '<': sb.Append("%3C"); break;
                case '>': sb.Append("%3E"); break;
                default: sb.Append(ch); break;
            }
        }
        return sb.ToString();
    }

    private static string Quoted(string value) =>
        "\"" + value
            .Replace("\\", "\\\\", StringComparison.Ordinal)
            .Replace("\"", "\\\"", StringComparison.Ordinal)
            .Replace("\n", "\\n", StringComparison.Ordinal) + "\"";

    private static List<string> OrderedParticipants(WeChatNativeArchive.Transcript? transcript)
    {
        var seen = new HashSet<string>(StringComparer.Ordinal);
        var result = new List<string>();
        if (transcript?.Records is null)
            return result;
        foreach (var record in transcript.Records)
        {
            var sender = record.Sender.Trim();
            if (sender.Length > 0 && seen.Add(sender))
                result.Add(sender);
        }
        return result;
    }

    private static string? Usable(string? value)
    {
        var trimmed = value?.Trim();
        return string.IsNullOrEmpty(trimmed) ? null : trimmed;
    }
}
