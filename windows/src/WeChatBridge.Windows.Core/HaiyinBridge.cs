using System.Diagnostics;
using System.Globalization;
using System.Text;
using System.Text.Encodings.Web;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace WeChatBridge.Windows.Core;

/// <summary>
/// 交给海印的一个聊天：笔记和本次新增附件的长期路径，外加本次新增消息的概要。
/// 对应 macOS 的 <c>HaiyinHandoff</c>；只记路径和数量，不含聊天正文。
/// </summary>
public sealed record HaiyinHandoff(
    string Chat,
    string MarkdownPath,
    IReadOnlyList<string> Files,
    DateTimeOffset? Start,
    DateTimeOffset? End,
    IReadOnlyList<string> Senders,
    int MessageCount)
{
    /// <summary>
    /// 先照常导出到 Markdown 知识库，再按聊天各整理成一单：海印一单只认一个聊天文件夹。
    /// </summary>
    public static List<HaiyinHandoff> Prepare(
        IEnumerable<(IReadOnlyList<string> Paths, string? ChatName)> batches,
        string folderPath,
        string subfolder,
        string? configDirectory = null,
        DateTimeOffset? now = null)
    {
        FolderDelivery.EnsureFolder(folderPath);
        var notes = new List<KnowledgeDelivery.DeliveredNote>();
        foreach (var (paths, chatName) in batches)
        {
            var name = chatName;
            // 群名和发送人都没有时用时间命名，不拿压缩包名当聊天名。
            if (string.IsNullOrWhiteSpace(name) && WeChatBatchInsightsReader.Read(paths).Senders.Count == 0)
                name = L10n.Format($"微信聊天-{(now ?? DateTimeOffset.Now).ToString("yyyyMMdd-HHmm", CultureInfo.InvariantCulture)}");
            notes.AddRange(KnowledgeDelivery.DeliverDetailed(
                paths, folderPath, subfolder, name, null, configDirectory: configDirectory));
        }

        return notes
            .GroupBy(n => n.MarkdownPath, StringComparer.OrdinalIgnoreCase)
            .Select(group =>
            {
                var records = group.SelectMany(n => n.FreshRecords).ToList();
                return new HaiyinHandoff(
                    Path.GetFileNameWithoutExtension(group.Key),
                    group.Key,
                    group.SelectMany(n => n.AddedAttachments).Prepend(group.Key)
                        .Distinct(StringComparer.OrdinalIgnoreCase).ToList(),
                    records.Count == 0 ? null : records.Min(r => r.Date),
                    records.Count == 0 ? null : records.Max(r => r.Date),
                    records.Select(r => GroupName.NormalizeSender(r.Sender)).Where(s => s.Length > 0)
                        .Distinct(StringComparer.Ordinal).Order(StringComparer.Ordinal).ToList(),
                    records.Count);
            })
            .ToList();
    }

    /// <summary><c>--meta</c> 的内容。没有新增消息时不写数量，由海印按自己的记录计算。</summary>
    public string MetaJson()
    {
        var meta = new JsonObject { ["chat"] = Chat };
        if (Start is { } start && End is { } end)
            meta["timeRange"] = new JsonObject
            {
                ["start"] = start.ToString("yyyy-MM-ddTHH:mm:sszzz", CultureInfo.InvariantCulture),
                ["end"] = end.ToString("yyyy-MM-ddTHH:mm:sszzz", CultureInfo.InvariantCulture),
            };
        if (Senders.Count > 0)
            meta["senders"] = new JsonArray(Senders.Select(s => (JsonNode?)JsonValue.Create(s)).ToArray());
        if (MessageCount > 0)
            meta["messageCount"] = MessageCount;
        return meta.ToJsonString(new JsonSerializerOptions { Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping });
    }
}

public sealed record HaiyinResult(bool Succeeded, string? Message = null);

/// <summary>调用本机海印的 <c>haiyin inbox</c>。技能、AI 和账号都由海印的收件窗选择。</summary>
public static class HaiyinBridge
{
    public static readonly TimeSpan Timeout = TimeSpan.FromSeconds(15);

    /// <summary>Windows 命令行上限 32767 字符，留出余量。</summary>
    private const int MaxCommandLineLength = 30000;

    /// <summary>海印 App 启动时把命令行部署到这里；<c>HAIYIN_BASE_DIR</c> 与海印自身的约定一致。</summary>
    public static string ExecutablePath
    {
        get
        {
            var root = Environment.GetEnvironmentVariable("HAIYIN_BASE_DIR");
            if (string.IsNullOrWhiteSpace(root))
                root = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".haiyin");
            return Path.Combine(root, "bin", "haiyin.exe");
        }
    }

    public static bool IsInstalled => File.Exists(ExecutablePath);

    public static List<string> Arguments(HaiyinHandoff handoff, string metaPath)
    {
        List<string> head = ["inbox", "--source", "wechatflow", "--chat", handoff.Chat, "--json", "--meta", metaPath, "--"];
        // 附件多到命令行放不下时只交笔记：海印会自己扫描笔记所在文件夹里的附件。
        var length = head.Concat(handoff.Files).Sum(a => a.Length + 3);
        return [.. head, .. length > MaxCommandLineLength ? [handoff.MarkdownPath] : handoff.Files];
    }

    /// <summary>只调用一次、不自动重试，避免海印弹出两份收件。</summary>
    public static async Task<HaiyinResult> SubmitAsync(HaiyinHandoff handoff)
    {
        if (!IsInstalled)
            return new(false, L10n.Text("没有找到海印，请先安装并打开一次海印。"));

        var metaPath = Path.Combine(Path.GetTempPath(), "wechatflow-haiyin-" + Guid.NewGuid().ToString("N") + ".json");
        try
        {
            await File.WriteAllTextAsync(metaPath, handoff.MetaJson(), new UTF8Encoding(false));
            var start = new ProcessStartInfo(ExecutablePath)
            {
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                StandardOutputEncoding = Encoding.UTF8,
                StandardErrorEncoding = Encoding.UTF8,
            };
            foreach (var argument in Arguments(handoff, metaPath))
                start.ArgumentList.Add(argument);

            using var process = Process.Start(start)
                ?? throw new InvalidOperationException(L10n.Text("海印没有响应。"));
            var stdout = process.StandardOutput.ReadToEndAsync();
            var stderr = process.StandardError.ReadToEndAsync();
            using var timeout = new CancellationTokenSource(Timeout);
            try
            {
                await process.WaitForExitAsync(timeout.Token);
            }
            catch (OperationCanceledException)
            {
                // 只结束命令行本身，不动它可能刚拉起的海印 App。
                try { process.Kill(); } catch (InvalidOperationException) { }
                return new(false, L10n.Text("海印没有及时回应，请看看海印里是否已收到。"));
            }
            return Evaluate(process.ExitCode, await Drain(stdout), await Drain(stderr));
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException
            or InvalidOperationException or System.ComponentModel.Win32Exception)
        {
            return new(false, error.Message);
        }
        finally
        {
            try { File.Delete(metaPath); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        }
    }

    public static HaiyinResult Evaluate(int exitCode, string stdout, string stderr)
    {
        bool? ok = null;
        string? error = null;
        try
        {
            if (JsonNode.Parse(stdout) is JsonObject json)
            {
                ok = (bool?)json["ok"];
                error = (string?)json["error"];
            }
        }
        catch (Exception e) when (e is JsonException or InvalidOperationException or FormatException) { }

        if (exitCode == 0 && ok == true)
            return new(true);
        if (string.IsNullOrWhiteSpace(error))
            error = stderr.Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries).FirstOrDefault();
        return new(false, string.IsNullOrWhiteSpace(error) ? L10n.Format($"海印返回异常（{exitCode}）。") : error);
    }

    /// <summary>海印 App 可能继承了输出句柄；命令已退出就不再久等管道关闭。</summary>
    private static async Task<string> Drain(Task<string> reader)
    {
        try { return await reader.WaitAsync(TimeSpan.FromSeconds(1)); }
        catch (TimeoutException) { return string.Empty; }
    }
}
