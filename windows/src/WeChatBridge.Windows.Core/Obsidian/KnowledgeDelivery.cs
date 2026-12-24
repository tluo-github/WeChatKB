using System.Text;

namespace WeChatBridge.Windows.Core;

/// <summary>
/// Writes a WeChat archive into a local Markdown knowledge base, archived in a
/// dedicated folder per chat — matching macOS <c>KnowledgeDelivery.swift</c>:
///
/// <code>
/// &lt;vaultPath&gt;/&lt;subfolder&gt;/&lt;chatName&gt;/
/// ├── &lt;chatName&gt;.md
/// └── attachments/     # unpacked images, videos, PDFs, documents (no raw ZIP)
/// </code>
/// </summary>
public static class KnowledgeDelivery
{
    public enum FailureKind
    {
        NotConfigured,
        UnreadableArchive,
    }

    public sealed class FailureException : Exception
    {
        public FailureException(FailureKind kind, Exception? inner = null)
            : base(Describe(kind), inner) => Kind = kind;

        public FailureKind Kind { get; }

        private static string Describe(FailureKind kind) => kind switch
        {
            FailureKind.NotConfigured => L10n.Text("还没有选择 Obsidian 知识库文件夹。"),
            FailureKind.UnreadableArchive => L10n.Text("微信导出的文件无法读取，原始文件已保留。"),
            _ => L10n.Text("微信导出的文件无法读取，原始文件已保留。"),
        };
    }

    /// <summary>
    /// 计算实际聊天根目录（<c>&lt;folderPath&gt;/&lt;subfolder&gt;</c>）。
    /// </summary>
    public static string RootDirectory(string folderPath, string subfolder)
    {
        var sub = DisplayName.SubfolderPath(subfolder);
        return sub.Length == 0 ? folderPath : Path.Combine(folderPath, sub);
    }

    /// <summary>
    /// Delivers using the vault configured in
    /// <c>%LOCALAPPDATA%\WeChatKB\Config\obsidian.json</c> (or
    /// <paramref name="configDirectory"/> in tests).
    /// </summary>
    public static List<string> Deliver(
        IReadOnlyList<string> paths,
        string? chatName,
        string? sceneName,
        string? configDirectory = null,
        CancellationToken cancellationToken = default)
    {
        var settings = new ObsidianSettingsStore(configDirectory).Load();
        if (string.IsNullOrEmpty(settings.VaultPath))
            throw new FailureException(FailureKind.NotConfigured);
        return Deliver(paths, settings.VaultPath, settings.Subfolder, chatName, sceneName, cancellationToken, configDirectory);
    }

    public static List<string> Deliver(
        IReadOnlyList<string> paths,
        string vaultPath,
        string subfolder,
        string? chatName,
        string? sceneName,
        CancellationToken cancellationToken = default,
        string? configDirectory = null) =>
        DeliverDetailed(paths, vaultPath, subfolder, chatName, sceneName, cancellationToken, configDirectory)
            .Select(n => n.MarkdownPath).Distinct(StringComparer.OrdinalIgnoreCase).ToList();

    /// <summary>一个文件归档后的结果：写入的笔记，以及这次新增的附件和消息。</summary>
    public sealed record DeliveredNote(
        string MarkdownPath,
        IReadOnlyList<string> AddedAttachments,
        IReadOnlyList<WeChatTranscriptRecord> FreshRecords);

    public static List<DeliveredNote> DeliverDetailed(
        IReadOnlyList<string> paths,
        string vaultPath,
        string subfolder,
        string? chatName,
        string? sceneName,
        CancellationToken cancellationToken = default,
        string? configDirectory = null)
    {
        if (paths.Count == 0)
            throw new FailureException(FailureKind.UnreadableArchive);
        FolderDelivery.ValidateFolder(vaultPath);

        var billData = new WeChatRedPacketStore(configDirectory).Load();
        var root = RootDirectory(vaultPath, subfolder);
        Directory.CreateDirectory(root);

        var written = new List<DeliveredNote>();

        foreach (var path in paths)
        {
            cancellationToken.ThrowIfCancellationRequested();
            var added = new List<string>();
            var data = File.ReadAllBytes(path);
            var isZip = string.Equals(Path.GetExtension(path), ".zip", StringComparison.OrdinalIgnoreCase);

            WeChatNativeArchive.Transcript? transcript = null;
            if (isZip)
            {
                try
                {
                    transcript = WeChatNativeArchive.GetTranscript(data, cancellationToken);
                }
                catch (WeChatReadException error)
                {
                    // 归档本身读不了：明确失败，不能写一篇空笔记冒充成功。
                    throw new FailureException(FailureKind.UnreadableArchive, error);
                }
            }

            var title = ObsidianNote.Title(
                chatName,
                transcript,
                archiveName: Path.GetFileName(path));
            var safeTitle = DisplayName.Sanitize(title);
            var chatDir = Path.Combine(root, safeTitle);
            var attachmentsDir = Path.Combine(chatDir, ObsidianNote.AttachmentsDirectoryName);
            Directory.CreateDirectory(chatDir);
            Directory.CreateDirectory(attachmentsDir);

            var preferred = Path.Combine(chatDir, safeTitle + ".md");

            if (isZip && transcript is not null && File.Exists(preferred))
            {
                var existing = File.ReadAllText(preferred);
                var fresh = ObsidianNote.FreshRecords(existing, transcript);
                if (fresh is not null)
                {
                    if (fresh.Count == 0)
                    {
                        // 全部消息已在笔记中：不重复写文件、不重复拷附件；若已导入账单则顺手补全已有红包金额。
                        if (billData.Entries.Count > 0)
                        {
                            var backfilled = RedPacketBackfill.ApplyToMarkdown(existing, billData, chatName);
                            if (backfilled.MatchedCount > 0)
                                WriteAtomic(preferred, backfilled.Markdown);
                        }
                        written.Add(new(preferred, [], []));
                        continue;
                    }

                    var media = ExtractMedia(data, transcript, attachmentsDir, fresh, added, cancellationToken);
                    var merge = ObsidianNote.TryMerge(
                        existing, transcript, media,
                        archiveName: null, chatName, sceneName,
                        DateTimeOffset.Now, out var mergedMarkdown);
                    if (merge == ObsidianNote.MergeOutcome.Merged)
                    {
                        var output = billData.Entries.Count > 0
                            ? RedPacketBackfill.ApplyToMarkdown(mergedMarkdown!, billData, chatName).Markdown
                            : mergedMarkdown!;
                        WriteAtomic(preferred, output);
                        written.Add(new(preferred, added, fresh));
                        continue;
                    }
                }
            }

            string savedStandaloneName;
            Dictionary<string, string> extractedMedia;
            if (isZip)
            {
                // 与 macOS 一致：不再保留原始 ZIP，仅解包其中的图片、视频和文档到 attachments/。
                savedStandaloneName = string.Empty;
                extractedMedia = ExtractMedia(data, transcript, attachmentsDir, freshRecords: null, added, cancellationToken);
            }
            else
            {
                var saved = FolderDelivery.Save([path], attachmentsDir, cancellationToken).FirstOrDefault()
                    ?? throw new FailureException(FailureKind.UnreadableArchive);
                savedStandaloneName = Path.GetFileName(saved);
                added.Add(saved);
                extractedMedia = new Dictionary<string, string>(StringComparer.Ordinal);
            }

            var markdown = ObsidianNote.Render(
                title,
                chatName,
                sceneName,
                createdAt: DateTimeOffset.Now,
                transcript,
                archiveName: savedStandaloneName,
                attachments: extractedMedia,
                archiveIsStandaloneFile: !isZip);
            if (billData.Entries.Count > 0)
                markdown = RedPacketBackfill.ApplyToMarkdown(markdown, billData, chatName).Markdown;

            var note = UniquePath(chatDir, safeTitle + ".md");
            WriteAtomic(note, markdown);
            written.Add(new(note, added, transcript?.Records ?? []));
        }

        return written;
    }

    /// <summary>Write beside the note then move: a reader never sees half a file.</summary>
    private static void WriteAtomic(string note, string markdown)
    {
        var staging = note + ".tmp";
        File.WriteAllText(staging, markdown, new UTF8Encoding(false));
        File.Move(staging, note, overwrite: true);
    }

    /// <summary>
    /// Media extracted into the chat's <c>attachments/</c> folder. When merging
    /// incrementally, attachments already saved with identical bytes are skipped,
    /// matching macOS. Any failure propagates: once the note is written its
    /// messages dedupe, so a swallowed error would lose the attachments for good.
    /// </summary>
    private static Dictionary<string, string> ExtractMedia(
        byte[] data,
        WeChatNativeArchive.Transcript? transcript,
        string attachmentsDir,
        IReadOnlyList<WeChatTranscriptRecord>? freshRecords,
        List<string> added,
        CancellationToken cancellationToken)
    {
        var result = new Dictionary<string, string>(StringComparer.Ordinal);
        var staging = Path.Combine(
            Path.GetTempPath(),
            "wechatbridge-media-" + Guid.NewGuid().ToString("N"));
        try
        {
            Directory.CreateDirectory(staging);
            var sources = WeChatNativeArchive.Extract(data, staging, cancellationToken)
                .Where(name => !string.Equals(name, transcript?.Path, StringComparison.Ordinal))
                .Select(name => Path.Combine(staging, name.Replace('/', Path.DirectorySeparatorChar)))
                .Where(path => !Directory.Exists(path) && File.Exists(path))
                .ToList();

            if (freshRecords is not null)
            {
                var combinedText = string.Join('\n', freshRecords.Select(r => r.Text));
                var pending = new List<string>();
                foreach (var source in sources)
                {
                    var name = Path.GetFileName(source);
                    var existingName = DisplayName.Sanitize(name);
                    if (!HasSameContents(source, Path.Combine(attachmentsDir, existingName)))
                        pending.Add(source);
                    else if (combinedText.Contains(name, StringComparison.Ordinal))
                        result[name] = existingName;
                }
                sources = pending;
            }

            if (sources.Count == 0)
                return result;

            var saved = FolderDelivery.Save(sources, attachmentsDir, cancellationToken);
            added.AddRange(saved);
            for (var index = 0; index < sources.Count && index < saved.Count; index++)
                result[Path.GetFileName(sources[index])] = Path.GetFileName(saved[index]);
            return result;
        }
        catch (WeChatReadException error)
        {
            throw new FailureException(FailureKind.UnreadableArchive, error);
        }
        finally
        {
            try
            {
                if (Directory.Exists(staging))
                    Directory.Delete(staging, recursive: true);
            }
            catch
            {
                // A leftover temp folder is debris, not a delivery failure.
            }
        }
    }

    private static bool HasSameContents(string source, string existing)
    {
        var info = new FileInfo(existing);
        if (!info.Exists || info.Length != new FileInfo(source).Length)
            return false;
        using var left = File.OpenRead(source);
        using var right = File.OpenRead(existing);
        return System.Security.Cryptography.SHA256.HashData(left).AsSpan()
            .SequenceEqual(System.Security.Cryptography.SHA256.HashData(right));
    }

    private static string UniquePath(string folder, string name)
    {
        var extension = Path.GetExtension(name);
        var stem = name[..^extension.Length];
        var number = 1;
        while (true)
        {
            var suffix = number == 1 ? string.Empty : $" {number}";
            var candidate = Path.Combine(folder, $"{stem}{suffix}{extension}");
            if (!File.Exists(candidate) && !Directory.Exists(candidate))
                return candidate;
            number++;
        }
    }
}
