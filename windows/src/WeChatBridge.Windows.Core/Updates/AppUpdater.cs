using System.Globalization;
using System.Net;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace WeChatBridge.Windows.Core.Updates;

/// <summary>
/// 微信流 Windows 应用内「检查更新」（契约见 <c>docs/website-distribution-contract.md</c>），
/// 仅在用户手动点击时联网：
/// <list type="bullet">
/// <item>读取在音闻官网 <c>/updates/wechatkb/windows-x86_64.json</c> 清单，版本比本机新才提示；</item>
/// <item>清单只许 HTTPS 访问 <c>zaiyinwen.com</c>；安装包在 OSS，地址必须正好是 <c>zaiyinwen.oss-cn-shanghai.aliyuncs.com/software/wechatkb/</c> 下该版本的文件；每一跳重定向都照此检查；</item>
/// <item>下载时流式计算 SHA-256，与清单不一致或下载失败一律删除临时文件并报错；</item>
/// <item>默认直连，网络不通或超时时自动用备用通道（系统代理）重试一次。</item>
/// </list>
/// 重定向由本类手动跟随并逐跳校验，注入的 <see cref="HttpMessageHandler"/> 必须关闭自动跳转。
/// </summary>
public sealed partial class AppUpdater : IDisposable
{
    public const string AllowedHost = "zaiyinwen.com";
    public const string UpdateDirectory = "/updates/wechatkb/";
    /// <summary>安装包所在的 OSS 域名和目录（下载流量不走网站）。</summary>
    public const string PackageHost = "zaiyinwen.oss-cn-shanghai.aliyuncs.com";
    public const string PackageDirectory = "/software/wechatkb/";
    private const int MaxRedirects = 5;
    private const int MaxManifestBytes = 256 * 1024;

    public static readonly Uri ManifestUrl = new($"https://{AllowedHost}{UpdateDirectory}windows-x86_64.json");
    public static readonly Uri DownloadPageUrl = new($"https://{AllowedHost}/apps/wechatkb/");

    private readonly HttpClient _direct;
    private readonly HttpClient? _fallback;

    public AppUpdater(HttpMessageHandler direct, string userAgent, HttpMessageHandler? fallback = null)
    {
        ArgumentNullException.ThrowIfNull(direct);
        _direct = CreateClient(direct, userAgent);
        _fallback = fallback is null ? null : CreateClient(fallback, userAgent);
    }

    private static HttpClient CreateClient(HttpMessageHandler handler, string userAgent)
    {
        var client = new HttpClient(handler) { Timeout = TimeSpan.FromSeconds(30) };
        client.DefaultRequestHeaders.UserAgent.ParseAdd(userAgent);
        return client;
    }

    public async Task<UpdateCheckResult> CheckAsync(Version current, CancellationToken cancellationToken = default)
    {
        ArgumentNullException.ThrowIfNull(current);
        string json;
        using (var response = await SendAsync(ManifestUrl, IsAllowed, cancellationToken).ConfigureAwait(false))
        {
            if (response.StatusCode == HttpStatusCode.NotFound)
            {
                return new UpdateCheckResult(current, null, L10n.Text("官网还没有发布 Windows 版更新。"));
            }
            EnsureSuccess(response);
            json = await ReadLimitedAsync(response, cancellationToken).ConfigureAwait(false);
        }
        var release = ParseManifest(json);
        return release.Version <= Normalize(current)
            ? new UpdateCheckResult(current, null, L10n.Format($"已是最新版本（{FormatVersion(current)}）。"))
            : new UpdateCheckResult(current, release, L10n.Text("发现新版本"));
    }

    /// <summary>下载到 <paramref name="directory"/> 并强制校验 SHA-256；通过返回本地路径，否则删除临时文件并抛 <see cref="UpdateException"/>。</summary>
    public async Task<string> DownloadAsync(
        UpdateRelease release,
        string directory,
        IProgress<DownloadProgress>? progress = null,
        CancellationToken cancellationToken = default)
    {
        ArgumentNullException.ThrowIfNull(release);
        if (!Sha256Regex().IsMatch(release.Sha256))
        {
            throw new UpdateException(L10n.Text("更新清单里的 SHA-256 格式不对，拒绝安装。"));
        }
        Directory.CreateDirectory(directory);
        var target = Path.Combine(directory, Path.GetFileName(release.FileName));
        var partial = target + ".part";
        try
        {
            using var response = await SendAsync(release.DownloadUrl, IsAllowedPackage, cancellationToken).ConfigureAwait(false);
            EnsureSuccess(response);
            var total = response.Content.Headers.ContentLength ?? release.Size;
            using var hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
            await using (var input = await response.Content.ReadAsStreamAsync(cancellationToken).ConfigureAwait(false))
            await using (var output = new FileStream(partial, FileMode.Create, FileAccess.Write, FileShare.None, 81920, useAsync: true))
            {
                var buffer = new byte[81920];
                long received = 0;
                int n;
                while ((n = await input.ReadAsync(buffer, cancellationToken).ConfigureAwait(false)) > 0)
                {
                    hash.AppendData(buffer, 0, n);
                    await output.WriteAsync(buffer.AsMemory(0, n), cancellationToken).ConfigureAwait(false);
                    received += n;
                    progress?.Report(new DownloadProgress(received, total));
                }
            }
            var actual = Convert.ToHexString(hash.GetHashAndReset()).ToLowerInvariant();
            if (!string.Equals(actual, release.Sha256, StringComparison.Ordinal))
            {
                throw new UpdateException(L10n.Format($"安装包校验失败（SHA-256 不一致），已删除，没有安装。\n期望 {release.Sha256}\n实际 {actual}"));
            }
            File.Move(partial, target, overwrite: true);
            return target;
        }
        catch (Exception ex) when (ex is HttpRequestException or IOException)
        {
            throw new UpdateException(L10n.Format($"下载失败：{ex.Message}"), ex);
        }
        finally
        {
            TryDelete(partial);
        }
    }

    // ---------------- 纯函数 ----------------

    /// <summary>解析并校验官网清单；缺字段、地址不在白名单、校验值格式不对都拒绝。</summary>
    public static UpdateRelease ParseManifest(string json)
    {
        try
        {
            using var doc = JsonDocument.Parse(json);
            var root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object)
            {
                throw new UpdateException(L10n.Text("官网的更新清单格式不对。"));
            }
            string? Text(string name) => root.TryGetProperty(name, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() : null;

            var version = ParseManifestVersion(Text("version")) ?? throw new UpdateException(L10n.Text("官网的更新清单里版本号不对。"));
            var sha = Text("sha256") ?? "";
            if (!Sha256Regex().IsMatch(sha))
            {
                throw new UpdateException(L10n.Text("更新清单里的 SHA-256 格式不对，拒绝安装。"));
            }
            var fileName = SetupFileName(version);
            if (!Uri.TryCreate(Text("url"), UriKind.Absolute, out var url) || !IsAllowedPackage(url)
                || url.AbsolutePath != PackageDirectory + fileName || url.Query.Length > 0)
            {
                throw new UpdateException(L10n.Text("更新清单里的安装包地址不对，拒绝下载。"));
            }
            long? size = root.TryGetProperty("size", out var s) && s.ValueKind == JsonValueKind.Number && s.TryGetInt64(out var n) && n > 0 ? n : null;
            var page = Uri.TryCreate(Text("download_page"), UriKind.Absolute, out var p) && IsAllowed(p) ? p : DownloadPageUrl;
            return new UpdateRelease(version, fileName, sha, url, size, Text("notes"), page);
        }
        catch (JsonException ex)
        {
            throw new UpdateException(L10n.Text("官网的更新清单格式不对。"), ex);
        }
    }

    /// <summary>只许 HTTPS、默认端口、主机正好是 <see cref="AllowedHost"/>（子域也不行）、不带账号密码。</summary>
    public static bool IsAllowed(Uri url) => IsSecure(url, AllowedHost);

    /// <summary>安装包地址：同样的要求，主机换成 <see cref="PackageHost"/>，且在 <see cref="PackageDirectory"/> 下。</summary>
    public static bool IsAllowedPackage(Uri url) =>
        IsSecure(url, PackageHost) && url.AbsolutePath.StartsWith(PackageDirectory, StringComparison.Ordinal);

    private static bool IsSecure(Uri url, string host) =>
        url.IsAbsoluteUri && url.Scheme == Uri.UriSchemeHttps && url.IsDefaultPort && url.UserInfo.Length == 0
        && string.Equals(url.Host, host, StringComparison.OrdinalIgnoreCase);

    public static string SetupFileName(Version version) => $"wechatkb-{FormatVersion(version)}-windows-x64-setup.exe";

    /// <summary>「v1.2.3」「1.2」「1.2.3-beta」→ 版本号（只取数字部分，补齐三段）。</summary>
    public static Version? ParseVersion(string? text)
    {
        var m = VersionRegex().Match(text ?? "");
        return m.Success ? ToVersion(m.Groups["v"].Value) : null;
    }

    /// <summary>清单里的版本号从严：只收「1.2.3」，可带 v 前缀。</summary>
    private static Version? ParseManifestVersion(string? text)
    {
        var m = ManifestVersionRegex().Match(text ?? "");
        return m.Success ? ToVersion(m.Groups["v"].Value) : null;
    }

    private static Version? ToVersion(string digits)
    {
        var parts = new int[3];
        var texts = digits.Split('.');
        for (var i = 0; i < texts.Length; i++)
        {
            if (!int.TryParse(texts[i], NumberStyles.None, CultureInfo.InvariantCulture, out parts[i]))
            {
                return null;
            }
        }
        return new Version(parts[0], parts[1], parts[2]);
    }

    public static string FormatVersion(Version v) => Normalize(v).ToString(3);

    private static Version Normalize(Version v) => new(v.Major, Math.Max(0, v.Minor), Math.Max(0, v.Build));

    // ---------------- 网络 ----------------

    /// <summary>发 GET 并手动跟随跳转，每一跳都过白名单；直连不通时整个请求换备用通道重来一次。</summary>
    private async Task<HttpResponseMessage> SendAsync(Uri url, Func<Uri, bool> allowed, CancellationToken cancellationToken)
    {
        try
        {
            try
            {
                return await SendFollowingRedirectsAsync(_direct, url, allowed, cancellationToken).ConfigureAwait(false);
            }
            catch (Exception ex) when (_fallback is not null && IsNetworkFailure(ex, cancellationToken))
            {
                return await SendFollowingRedirectsAsync(_fallback, url, allowed, cancellationToken).ConfigureAwait(false);
            }
        }
        catch (Exception ex) when (IsNetworkFailure(ex, cancellationToken))
        {
            throw new UpdateException(ex is HttpRequestException
                ? L10n.Format($"连不上在音闻官网（zaiyinwen.com），请检查网络后再试：{ex.Message}")
                : L10n.Text("连接在音闻官网（zaiyinwen.com）超时，请稍后再试。"), ex);
        }
    }

    private static bool IsNetworkFailure(Exception ex, CancellationToken cancellationToken) =>
        ex is HttpRequestException || (ex is OperationCanceledException && !cancellationToken.IsCancellationRequested);

    private static async Task<HttpResponseMessage> SendFollowingRedirectsAsync(HttpClient http, Uri url, Func<Uri, bool> allowed, CancellationToken cancellationToken)
    {
        var current = url;
        for (var hop = 0; hop <= MaxRedirects; hop++)
        {
            if (!allowed(current))
            {
                throw new UpdateException(L10n.Text("更新地址跳到了在音闻官网以外，已拦截。"));
            }
            using var request = new HttpRequestMessage(HttpMethod.Get, current);
            var response = await http.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, cancellationToken).ConfigureAwait(false);
            if ((int)response.StatusCode is < 300 or >= 400 || response.Headers.Location is not { } location)
            {
                return response;
            }
            current = location.IsAbsoluteUri ? location : new Uri(current, location);
            response.Dispose();
        }
        throw new UpdateException(L10n.Text("下载地址跳转次数太多。"));
    }

    private static void EnsureSuccess(HttpResponseMessage response)
    {
        if (!response.IsSuccessStatusCode)
        {
            throw new UpdateException(L10n.Format($"在音闻官网返回错误（HTTP {(int)response.StatusCode}），请稍后再试。"));
        }
    }

    private static async Task<string> ReadLimitedAsync(HttpResponseMessage response, CancellationToken cancellationToken)
    {
        try
        {
            await using var stream = await response.Content.ReadAsStreamAsync(cancellationToken).ConfigureAwait(false);
            using var memory = new MemoryStream();
            var buffer = new byte[8192];
            int n;
            while ((n = await stream.ReadAsync(buffer, cancellationToken).ConfigureAwait(false)) > 0)
            {
                memory.Write(buffer, 0, n);
                if (memory.Length > MaxManifestBytes)
                {
                    throw new UpdateException(L10n.Text("官网的更新清单格式不对。"));
                }
            }
            return Encoding.UTF8.GetString(memory.ToArray()).TrimStart('\uFEFF');
        }
        catch (Exception ex) when (ex is HttpRequestException or IOException)
        {
            throw new UpdateException(L10n.Format($"读取更新清单失败：{ex.Message}"), ex);
        }
    }

    private static void TryDelete(string path)
    {
        try
        {
            File.Delete(path);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
        }
    }

    public void Dispose()
    {
        _direct.Dispose();
        _fallback?.Dispose();
    }

    [GeneratedRegex(@"\A[0-9a-f]{64}\z")]
    private static partial Regex Sha256Regex();

    [GeneratedRegex(@"(?<v>\d+(?:\.\d+){0,2})")]
    private static partial Regex VersionRegex();

    [GeneratedRegex(@"\A[vV]?(?<v>[0-9]+\.[0-9]+\.[0-9]+)\z")]
    private static partial Regex ManifestVersionRegex();
}
