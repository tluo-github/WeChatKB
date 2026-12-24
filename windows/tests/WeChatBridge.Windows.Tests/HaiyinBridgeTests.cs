using System.IO.Compression;
using System.Text;
using System.Text.Json.Nodes;
using WeChatBridge.Windows.Core;

namespace WeChatBridge.Windows.Tests;

public sealed class HaiyinBridgeTests
{
    private const string First = "·甲\n2026年9月20日 09:10\n第一条\n";
    private const string Second = First + "\n·乙\n2026年9月20日 09:12\n第二条\n";

    private static string Zip(TempInbox fixture, string name, params (string Name, string Text)[] entries)
    {
        var path = fixture.WriteSource(name, "");
        using var stream = File.Open(path, FileMode.Create);
        using var archive = new ZipArchive(stream, ZipArchiveMode.Create);
        foreach (var entry in entries)
        {
            using var writer = new StreamWriter(
                archive.CreateEntry(entry.Name, CompressionLevel.NoCompression).Open(), new UTF8Encoding(false));
            writer.Write(entry.Text);
        }
        return path;
    }

    private static List<HaiyinHandoff> Prepare(TempInbox fixture, params (string Path, string? Chat)[] batches) =>
        HaiyinHandoff.Prepare(
            batches.Select(b => ((IReadOnlyList<string>)[b.Path], b.Chat)),
            Path.Combine(fixture.Root, "notes"), "微信流", Path.Combine(fixture.Root, "config"),
            new DateTimeOffset(2026, 9, 20, 10, 5, 0, TimeSpan.Zero));

    [Fact]
    public void HandsOverLongTermPathsAndOnlyWhatIsNew()
    {
        using var fixture = new TempInbox();
        var chat = Path.Combine(fixture.Root, "notes", "微信流", "甲群");
        var note = Path.Combine(chat, "甲群.md");

        var first = Assert.Single(Prepare(fixture, (Zip(fixture, "1.zip", ("聊天记录.txt", First), ("a.pdf", "A")), "甲群")));
        Assert.Equal("甲群", first.Chat);
        Assert.Equal([note, Path.Combine(chat, "attachments", "a.pdf")], first.Files);
        Assert.Equal(1, first.MessageCount);

        var source = Zip(fixture, "2.zip", ("聊天记录.txt", Second), ("a.pdf", "A"), ("b.pdf", "B"));
        var second = Assert.Single(Prepare(fixture, (source, "甲群")));
        Assert.Equal([note, Path.Combine(chat, "attachments", "b.pdf")], second.Files);
        Assert.Equal(1, second.MessageCount);
        var meta = JsonNode.Parse(second.MetaJson())!;
        Assert.Equal("甲群", (string?)meta["chat"]);
        Assert.Equal(1, (int?)meta["messageCount"]);
        Assert.Equal("乙", (string?)meta["senders"]![0]);
        Assert.StartsWith("2026-09-20T09:12:00", (string?)meta["timeRange"]!["start"]);

        var again = Assert.Single(Prepare(fixture, (source, "甲群")));
        Assert.Equal([note], again.Files);
        Assert.Null(JsonNode.Parse(again.MetaJson())!["messageCount"]);
    }

    [Fact]
    public void MergesBatchesOfOneChatAndSeparatesDifferentChats()
    {
        using var fixture = new TempInbox();
        var handoffs = Prepare(fixture,
            (Zip(fixture, "1.zip", ("聊天记录.txt", First)), "甲群"),
            (Zip(fixture, "2.zip", ("聊天记录.txt", First)), "乙群"),
            (Zip(fixture, "3.zip", ("聊天记录.txt", Second)), "甲群"));
        Assert.Equal(["甲群", "乙群"], handoffs.Select(h => h.Chat));
        Assert.Equal(2, handoffs[0].MessageCount);
    }

    [Fact]
    public void UnnamedFilesWithoutSendersAreNamedByTime()
    {
        using var fixture = new TempInbox();
        var handoff = Assert.Single(Prepare(fixture, (Zip(fixture, "Zip归档.zip", ("a.pdf", "A")), null)));
        Assert.Equal("微信聊天-20260920-1005", handoff.Chat);
    }

    [Fact]
    public void ArgumentsFollowTheInboxContractAndStayWithinTheCommandLineLimit()
    {
        var handoff = new HaiyinHandoff("甲 群", @"C:\n\甲.md", [@"C:\n\甲.md", @"C:\n\a.pdf"], null, null, [], 0);
        Assert.Equal(
            ["inbox", "--source", "wechatflow", "--chat", "甲 群", "--json", "--meta", "m.json", "--", @"C:\n\甲.md", @"C:\n\a.pdf"],
            HaiyinBridge.Arguments(handoff, "m.json"));
        var many = handoff with { Files = [handoff.MarkdownPath, .. Enumerable.Range(0, 400).Select(i => $@"C:\n\{new string('x', 100)}{i}.png")] };
        Assert.Equal(["--", handoff.MarkdownPath], HaiyinBridge.Arguments(many, "m.json").TakeLast(2));
    }

    [Theory]
    [InlineData(0, "{\"ok\":true,\"pending\":true,\"warnings\":[]}", "", true, null)]
    [InlineData(4, "{\"ok\":false,\"error\":\"海印没有运行\"}", "haiyin inbox：海印没有运行", false, "海印没有运行")]
    [InlineData(0, "{\"ok\":false,\"error\":\"拒收\"}", "", false, "拒收")]
    [InlineData(2, "not json", "参数有误\n详情", false, "参数有误")]
    [InlineData(0, "", "", false, "海印返回异常（0）。")]
    public void OnlyAnExplicitOkCountsAsAccepted(int code, string stdout, string stderr, bool succeeded, string? message) =>
        Assert.Equal(new HaiyinResult(succeeded, message), HaiyinBridge.Evaluate(code, stdout, stderr));
}
