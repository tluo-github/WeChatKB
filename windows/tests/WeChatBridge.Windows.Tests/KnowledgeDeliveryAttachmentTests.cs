using System.IO.Compression;
using System.Text;
using WeChatBridge.Windows.Core;

namespace WeChatBridge.Windows.Tests;

/// <summary>附件要么落盘，要么明确失败——绝不能写完笔记却悄悄少了文件。</summary>
public sealed class KnowledgeDeliveryAttachmentTests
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

    private static List<string> Deliver(TempInbox fixture, string source, string output) =>
        KnowledgeDelivery.Deliver([source], output, "", "甲群", null, configDirectory: Path.Combine(fixture.Root, "config"));

    private static string Output(TempInbox fixture) =>
        Directory.CreateDirectory(Path.Combine(fixture.Root, "notes")).FullName;

    [Fact]
    public void CorruptAttachmentFailsWithoutWritingANoteAndCanBeRetried()
    {
        using var fixture = new TempInbox();
        var output = Output(fixture);
        var good = Zip(fixture, "good.zip", ("聊天记录.txt", First), ("a.pdf", "ATTACHMENT-BYTES"));
        var bytes = File.ReadAllBytes(good);
        var at = bytes.AsSpan().IndexOf("ATTACHMENT-BYTES"u8);
        Assert.True(at > 0);
        bytes[at] ^= 0xFF;
        var bad = Path.Combine(fixture.Root, "bad.zip");
        File.WriteAllBytes(bad, bytes);

        var error = Assert.Throws<KnowledgeDelivery.FailureException>(() => Deliver(fixture, bad, output));
        Assert.Equal(KnowledgeDelivery.FailureKind.UnreadableArchive, error.Kind);
        Assert.Empty(Directory.GetFiles(output, "*", SearchOption.AllDirectories));

        Deliver(fixture, good, output);
        Assert.Equal("ATTACHMENT-BYTES", File.ReadAllText(Path.Combine(output, "甲群", "attachments", "a.pdf")));
    }

    [Fact]
    public void UnreadableZipFailsInsteadOfWritingAnEmptyNote()
    {
        using var fixture = new TempInbox();
        var output = Output(fixture);
        Assert.Throws<KnowledgeDelivery.FailureException>(
            () => Deliver(fixture, fixture.WriteSource("broken.zip", "not a zip"), output));
        Assert.Empty(Directory.GetFiles(output, "*", SearchOption.AllDirectories));
    }

    [Fact]
    public void ZipWithoutTranscriptStillKeepsItsAttachments()
    {
        using var fixture = new TempInbox();
        var output = Output(fixture);
        var note = Assert.Single(Deliver(fixture, Zip(fixture, "files.zip", ("a.pdf", "one")), output));
        Assert.True(File.Exists(Path.Combine(output, "甲群", "attachments", "a.pdf")));
        Assert.Contains("attachments/a.pdf", File.ReadAllText(note));
    }

    [Fact]
    public void MergeKeepsUnreferencedNewAttachmentsAndSkipsIdenticalOnes()
    {
        using var fixture = new TempInbox();
        var output = Output(fixture);
        Deliver(fixture, Zip(fixture, "one.zip", ("聊天记录.txt", First), ("a.pdf", "one")), output);
        var note = Assert.Single(Deliver(fixture, Zip(fixture, "two.zip",
            ("聊天记录.txt", Second), ("a.pdf", "one"), ("b.pdf", "two")), output));
        Assert.Equal(["a.pdf", "b.pdf"], Directory.GetFiles(Path.Combine(output, "甲群", "attachments"))
            .Select(Path.GetFileName).Order());
        Assert.Contains("attachments/b.pdf", File.ReadAllText(note));
    }
}
