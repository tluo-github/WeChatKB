using System.Net;
using System.Security.Cryptography;
using System.Text;
using WeChatBridge.Windows.Core.Updates;

namespace WeChatBridge.Windows.Tests;

public sealed class AppUpdaterTests
{
    private const string ManifestUrl = "https://zaiyinwen.com/updates/wechatkb/windows-x86_64.json";
    private const string Setup120Url = "https://zaiyinwen.oss-cn-shanghai.aliyuncs.com/software/wechatkb/wechatkb-1.2.0-windows-x64-setup.exe";
    private const string SampleHash = "a665a45920422f9d417e4867efdc4fb8a04a1f3fff1fa07e998e86f7f7a27ae3";

    private static string MakeManifestJson(
        string version = "1.2.0",
        string url = Setup120Url,
        string sha256 = SampleHash,
        string notes = "新增在线升级",
        string downloadPage = "https://zaiyinwen.com/apps/wechatkb/") =>
        $$"""
        {
          "version": "{{version}}",
          "build": 18,
          "notes": "{{notes}}",
          "pub_date": "2026-12-28T04:00:00.000Z",
          "url": "{{url}}",
          "sha256": "{{sha256}}",
          "size": 12345678,
          "download_page": "{{downloadPage}}"
        }
        """;

    [Fact]
    public void ParseManifestAcceptsValidPayloadAndDefaultsDownloadPage()
    {
        var release = AppUpdater.ParseManifest(MakeManifestJson());
        Assert.Equal(new Version(1, 2, 0), release.Version);
        Assert.Equal("wechatkb-1.2.0-windows-x64-setup.exe", release.FileName);
        Assert.Equal(SampleHash, release.Sha256);
        Assert.Equal(new Uri(Setup120Url), release.DownloadUrl);
        Assert.Equal(new Uri("https://zaiyinwen.com/apps/wechatkb/"), release.DownloadPage);

        var untrustedPage = AppUpdater.ParseManifest(MakeManifestJson(downloadPage: "https://evil.example/"));
        Assert.Equal(AppUpdater.DownloadPageUrl, untrustedPage.DownloadPage);
    }

    [Theory]
    [InlineData("http://zaiyinwen.oss-cn-shanghai.aliyuncs.com/software/wechatkb/wechatkb-1.2.0-windows-x64-setup.exe")]
    [InlineData("https://zaiyinwen.com/updates/wechatkb/wechatkb-1.2.0-windows-x64-setup.exe")]
    [InlineData("https://github.com/updates/wechatkb/wechatkb-1.2.0-windows-x64-setup.exe")]
    [InlineData("https://zaiyinwen.oss-cn-shanghai.aliyuncs.com.evil.com/software/wechatkb/wechatkb-1.2.0-windows-x64-setup.exe")]
    [InlineData("https://cdn.zaiyinwen.oss-cn-shanghai.aliyuncs.com/software/wechatkb/wechatkb-1.2.0-windows-x64-setup.exe")]
    [InlineData("https://zaiyinwen.oss-cn-shanghai.aliyuncs.com:8443/software/wechatkb/wechatkb-1.2.0-windows-x64-setup.exe")]
    [InlineData("https://user@zaiyinwen.oss-cn-shanghai.aliyuncs.com/software/wechatkb/wechatkb-1.2.0-windows-x64-setup.exe")]
    [InlineData("https://zaiyinwen.oss-cn-shanghai.aliyuncs.com/software/wechatkb/wechatkb-1.2.0-windows-x64-setup.exe?x=1")]
    [InlineData("https://zaiyinwen.oss-cn-shanghai.aliyuncs.com/software/wechatkb/../haiyin/wechatkb-1.2.0-windows-x64-setup.exe")]
    [InlineData("https://zaiyinwen.oss-cn-shanghai.aliyuncs.com/software/wechatkb/wechatkb-1.1.0-windows-x64-setup.exe")]
    [InlineData("https://zaiyinwen.oss-cn-shanghai.aliyuncs.com/software/wechatkb/wechatkb-1.2.0-macos-arm64.dmg")]
    public void ParseManifestRejectsDisallowedOrMismatchedUrls(string badUrl)
    {
        Assert.Throws<UpdateException>(() => AppUpdater.ParseManifest(MakeManifestJson(url: badUrl)));
    }

    [Fact]
    public void ParseManifestRejectsInvalidShaOrVersion()
    {
        Assert.Throws<UpdateException>(() => AppUpdater.ParseManifest(MakeManifestJson(sha256: SampleHash.ToUpperInvariant())));
        Assert.Throws<UpdateException>(() => AppUpdater.ParseManifest(MakeManifestJson(version: "1.2")));
    }

    [Fact]
    public async Task CheckAsyncDetectsNewVersionUpToDateAndNotFound()
    {
        var handler = new StubHandler();
        handler.Routes[ManifestUrl] = () => Ok(Encoding.UTF8.GetBytes(MakeManifestJson(version: "1.2.0")));

        using var updater = new AppUpdater(handler, "WeChatKB-Test/1.1.3");
        var available = await updater.CheckAsync(new Version(1, 1, 3));
        Assert.True(available.HasUpdate);
        Assert.Equal(new Version(1, 2, 0), available.Release?.Version);

        var current = await updater.CheckAsync(new Version(1, 2, 0));
        Assert.False(current.HasUpdate);

        handler.Routes[ManifestUrl] = () => new HttpResponseMessage(HttpStatusCode.NotFound);
        var notPublished = await updater.CheckAsync(new Version(1, 1, 3));
        Assert.False(notPublished.HasUpdate);
    }

    [Fact]
    public async Task RedirectGuardAllowsSameHostAndBlocksExternalRedirect()
    {
        var sameHost = new StubHandler();
        sameHost.Routes[ManifestUrl] = () => Redirect("/updates/wechatkb/moved.json");
        sameHost.Routes["https://zaiyinwen.com/updates/wechatkb/moved.json"] = () =>
            Ok(Encoding.UTF8.GetBytes(MakeManifestJson()));

        using (var updater = new AppUpdater(sameHost, "WeChatKB-Test/1.1.3"))
        {
            var result = await updater.CheckAsync(new Version(1, 1, 3));
            Assert.True(result.HasUpdate);
        }

        foreach (var target in new[]
                 {
                     "https://evil.com/windows-x86_64.json",
                     "http://zaiyinwen.com/updates/wechatkb/windows-x86_64.json",
                 })
        {
            var bad = new StubHandler();
            bad.Routes[ManifestUrl] = () => Redirect(target);
            using var updater = new AppUpdater(bad, "WeChatKB-Test/1.1.3");
            await Assert.ThrowsAsync<UpdateException>(() => updater.CheckAsync(new Version(1, 1, 3)));
        }
    }

    [Fact]
    public async Task DirectNetworkFailureFallsBackToProxyHandler()
    {
        var direct = new StubHandler();
        direct.Routes[ManifestUrl] = () => throw new HttpRequestException("direct offline");
        var proxy = new StubHandler();
        proxy.Routes[ManifestUrl] = () => Ok(Encoding.UTF8.GetBytes(MakeManifestJson()));

        using var updater = new AppUpdater(direct, "WeChatKB-Test/1.1.3", proxy);
        var result = await updater.CheckAsync(new Version(1, 1, 3));
        Assert.True(result.HasUpdate);
    }

    [Fact]
    public async Task DownloadAsyncVerifiesSha256AndCleansUpOnMismatch()
    {
        var payload = Encoding.UTF8.GetBytes("123");
        var expectedSha = Convert.ToHexString(SHA256.HashData(payload)).ToLowerInvariant();
        Assert.Equal(SampleHash, expectedSha);

        var tempDir = Path.Combine(Path.GetTempPath(), "wechatkb-updater-test-" + Guid.NewGuid().ToString("N"));
        try
        {
            var handler = new StubHandler();
            handler.Routes[Setup120Url] = () => Ok(payload);
            var release = AppUpdater.ParseManifest(MakeManifestJson(sha256: expectedSha));

            using var updater = new AppUpdater(handler, "WeChatKB-Test/1.1.3");
            var path = await updater.DownloadAsync(release, tempDir);
            Assert.True(File.Exists(path));
            Assert.Equal(payload, await File.ReadAllBytesAsync(path));

            handler.Routes[Setup120Url] = () => Ok(Encoding.UTF8.GetBytes("tampered"));
            await Assert.ThrowsAsync<UpdateException>(() => updater.DownloadAsync(release, tempDir));
            Assert.False(File.Exists(path + ".part"));
        }
        finally
        {
            if (Directory.Exists(tempDir))
                Directory.Delete(tempDir, recursive: true);
        }
    }

    private static HttpResponseMessage Ok(byte[] bytes) =>
        new(HttpStatusCode.OK) { Content = new ByteArrayContent(bytes) };

    private static HttpResponseMessage Redirect(string location)
    {
        var response = new HttpResponseMessage(HttpStatusCode.Found);
        response.Headers.Location = new Uri(location, UriKind.RelativeOrAbsolute);
        return response;
    }

    private sealed class StubHandler : HttpMessageHandler
    {
        public Dictionary<string, Func<HttpResponseMessage>> Routes { get; } = new(StringComparer.Ordinal);

        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            var key = request.RequestUri?.AbsoluteUri ?? string.Empty;
            if (!Routes.TryGetValue(key, out var factory))
                return Task.FromResult(new HttpResponseMessage(HttpStatusCode.NotFound));
            return Task.FromResult(factory());
        }
    }
}
