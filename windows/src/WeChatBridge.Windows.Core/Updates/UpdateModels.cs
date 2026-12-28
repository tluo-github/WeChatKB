namespace WeChatBridge.Windows.Core.Updates;

/// <summary>在音闻官网更新清单里的新版 Windows 安装包信息。</summary>
public sealed record UpdateRelease(
    Version Version,
    string FileName,
    string Sha256,
    Uri DownloadUrl,
    long? Size,
    string? Notes,
    Uri DownloadPage);

/// <summary>检查结果：<see cref="Release"/> 为 null 表示无需更新（<see cref="Reason"/> 说明原因）。</summary>
public sealed record UpdateCheckResult(Version Current, UpdateRelease? Release, string Reason)
{
    public bool HasUpdate => Release is not null;
}

/// <summary>下载进度：已下载 / 总字节（总数未知为 null）。</summary>
public readonly record struct DownloadProgress(long Received, long? Total);

/// <summary>更新失败（网络、校验、发布内容异常），消息可直接展示给用户。</summary>
public sealed class UpdateException(string message, Exception? inner = null) : Exception(message, inner);
