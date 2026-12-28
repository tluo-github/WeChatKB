using System.ComponentModel;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Net.Http;
using System.Reflection;
using System.Text;
using System.Windows;
using WeChatBridge.Windows.Core;
using WeChatBridge.Windows.Core.Updates;

namespace WeChatBridge.Windows;

/// <summary>
/// 「检查更新」窗口：仅在用户手动点击时打开并联网。
/// 流程：检查中 → 已是最新 / 发现新版 → 流式下载（可取消）→ SHA-256 校验通过 → 拉起 WiX 安装包覆盖升级并自动重启微信流。
/// </summary>
public partial class UpdateWindow : Window
{
    private readonly CancellationTokenSource _cts = new();
    private UpdateRelease? _release;
    private string? _installerPath;
    private Uri _downloadPage = AppUpdater.DownloadPageUrl;
    private Stage _stage = Stage.Checking;

    private enum Stage
    {
        Checking,
        Done,
        Found,
        Downloading,
        Verified,
    }

    public UpdateWindow()
    {
        InitializeComponent();
        Loaded += OnLoaded;
        Closed += (_, _) =>
        {
            _cts.Cancel();
            _cts.Dispose();
        };
    }

    private static string CurrentVersionText()
    {
        var informational = Assembly.GetExecutingAssembly()
            .GetCustomAttribute<AssemblyInformationalVersionAttribute>()?.InformationalVersion;
        return AppUpdater.ParseVersion(informational) is { } v
            ? AppUpdater.FormatVersion(v)
            : "0.1.0";
    }

    private static AppUpdater CreateUpdater() =>
        // 默认直连在音闻官网，网络失败或超时时自动走系统 / 环境代理重试一次；重定向由 AppUpdater 逐跳校验。
        new(
            new SocketsHttpHandler
            {
                AllowAutoRedirect = false,
                UseProxy = false,
                ConnectTimeout = TimeSpan.FromSeconds(10),
            },
            $"WeChatKB-Windows/{CurrentVersionText()}",
            new SocketsHttpHandler
            {
                AllowAutoRedirect = false,
                ConnectTimeout = TimeSpan.FromSeconds(10),
            });

    private async void OnLoaded(object sender, RoutedEventArgs e)
    {
        await CheckAsync();
    }

    private async Task CheckAsync()
    {
        ApplyStage(
            Stage.Checking,
            heading: L10n.Text("检查更新"),
            status: L10n.Text("正在连接在音闻官网查最新版本…"),
            showIndeterminateBar: true);

        try
        {
            using var updater = CreateUpdater();
            var current = AppUpdater.ParseVersion(CurrentVersionText()) ?? new Version(0, 0, 0);
            var result = await updater.CheckAsync(current, _cts.Token);
            if (result.Release is not { } release)
            {
                ApplyStage(
                    Stage.Done,
                    heading: L10n.Text("检查更新"),
                    status: result.Reason,
                    caption: L10n.Format($"当前版本 {AppUpdater.FormatVersion(current)}"));
                return;
            }

            _release = release;
            _downloadPage = release.DownloadPage;
            var latest = AppUpdater.FormatVersion(release.Version);
            ApplyStage(
                Stage.Found,
                heading: L10n.Format($"发现新版本 {latest}"),
                status: L10n.Format($"当前版本 {AppUpdater.FormatVersion(current)} → 最新版本 {latest}"),
                caption: L10n.Format($"{release.FileName} · 下载后会先做 SHA-256 校验，通过才安装"),
                notes: string.IsNullOrWhiteSpace(release.Notes)
                    ? L10n.Text("本次发布未提供更新说明。")
                    : release.Notes,
                showDownloadPage: true);
        }
        catch (UpdateException ex)
        {
            ApplyStage(
                Stage.Done,
                heading: L10n.Text("检查更新失败"),
                status: ex.Message,
                showDownloadPage: true);
        }
        catch (OperationCanceledException)
        {
            // 用户关闭了窗口
        }
    }

    private async void PrimaryButton_Click(object sender, RoutedEventArgs e)
    {
        try
        {
            if (_stage == Stage.Found && _release is { } release)
            {
                await DownloadAsync(release);
            }
            else if (_stage == Stage.Verified && _installerPath is { } installer)
            {
                Install(installer);
            }
        }
#pragma warning disable CA1031 // async void 事件处理器：将意外错误展示给用户而非崩进程
        catch (Exception ex)
#pragma warning restore CA1031
        {
            ApplyStage(
                Stage.Done,
                heading: L10n.Text("更新失败"),
                status: L10n.Format($"更新没能完成：{ex.Message}"),
                showDownloadPage: true);
        }
    }

    private void SecondaryButton_Click(object sender, RoutedEventArgs e)
    {
        _cts.Cancel();
        Close();
    }

    private void OpenDownloadPage_Click(object sender, RoutedEventArgs e)
    {
        if (!AppUpdater.IsAllowed(_downloadPage))
            return;
        try
        {
            Process.Start(new ProcessStartInfo
            {
                FileName = _downloadPage.AbsoluteUri,
                UseShellExecute = true,
            });
        }
        catch (Exception ex) when (ex is Win32Exception or InvalidOperationException)
        {
            // 找不到默认浏览器时不额外报错
        }
    }

    private async Task DownloadAsync(UpdateRelease release)
    {
        ApplyStage(
            Stage.Downloading,
            heading: L10n.Text("正在下载更新"),
            status: L10n.Format($"正在下载 {release.FileName}"),
            caption: L10n.Text("准备下载…"),
            showIndeterminateBar: true);

        var progress = new Progress<DownloadProgress>(p =>
        {
            if (p.Total is > 0 and var total)
            {
                DownloadProgressBar.IsIndeterminate = false;
                DownloadProgressBar.Value = Math.Clamp(p.Received * 100.0 / total, 0, 100);
                CaptionText.Text = string.Format(
                    CultureInfo.CurrentCulture,
                    "{0:0.0} / {1:0.0} MB",
                    p.Received / 1048576.0,
                    total / 1048576.0);
            }
            else
            {
                var mb = (p.Received / 1048576.0).ToString("0.0", CultureInfo.CurrentCulture);
                CaptionText.Text = L10n.Format($"已下载 {mb} MB");
            }
        });

        try
        {
            using var updater = CreateUpdater();
            var dir = Path.Combine(Path.GetTempPath(), "WeChatKBUpdate");
            _installerPath = await updater.DownloadAsync(release, dir, progress, _cts.Token);
        }
        catch (UpdateException ex)
        {
            ApplyStage(
                Stage.Done,
                heading: L10n.Text("下载失败"),
                status: ex.Message,
                showDownloadPage: true);
            return;
        }
        catch (OperationCanceledException)
        {
            return;
        }

        ApplyStage(
            Stage.Verified,
            heading: L10n.Text("准备安装"),
            status: L10n.Text("下载完成，SHA-256 校验通过。"),
            caption: L10n.Text("安装时微信流会自动关闭，装好后重新打开。"));
    }

    private void Install(string installer)
    {
        try
        {
            LaunchDetachedInstaller(installer);
        }
        catch (Win32Exception ex)
        {
            ApplyStage(
                Stage.Done,
                heading: L10n.Text("无法启动安装程序"),
                status: L10n.Format($"没能启动安装程序：{ex.Message}"),
                caption: installer,
                showDownloadPage: true);
            return;
        }

        Close();
        if (Application.Current is App app)
            app.QuitForUpdate();
        else
            Application.Current.Shutdown();
    }

    /// <summary>
    /// 启动脱钩的隐藏 PowerShell 进程运行 WiX 安装包（/passive /norestart），
    /// 安装成功后自动重新拉起新版微信流；若 PowerShell 不可用则直接拉起安装程序。
    /// </summary>
    private static void LaunchDetachedInstaller(string installer)
    {
        var appExe = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "WeChatBridge",
            "App",
            "WeChatBridge.Windows.exe");

        var escapedInstaller = installer.Replace("'", "''", StringComparison.Ordinal);
        var escapedAppExe = appExe.Replace("'", "''", StringComparison.Ordinal);
        var script = string.Join('\n',
            $"$p = Start-Process -FilePath '{escapedInstaller}' -ArgumentList '/passive','/norestart' -Wait -PassThru",
            "if ($p -and ($p.ExitCode -eq 0 -or $p.ExitCode -eq 3010)) {",
            $"  if (Test-Path -LiteralPath '{escapedAppExe}') {{ Start-Process -FilePath '{escapedAppExe}' }}",
            "}");
        var encoded = Convert.ToBase64String(Encoding.Unicode.GetBytes(script));

        var systemPowerShell = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.System),
            "WindowsPowerShell",
            "v1.0",
            "powershell.exe");

        if (File.Exists(systemPowerShell))
        {
            using var _ = Process.Start(new ProcessStartInfo
            {
                FileName = systemPowerShell,
                Arguments = $"-NoProfile -NonInteractive -WindowStyle Hidden -EncodedCommand {encoded}",
                UseShellExecute = false,
                CreateNoWindow = true,
            });
            return;
        }

        using var fallback = Process.Start(new ProcessStartInfo(installer)
        {
            UseShellExecute = true,
            Arguments = "/passive /norestart",
        });
    }

    private void ApplyStage(
        Stage stage,
        string heading,
        string status,
        string? caption = null,
        string? notes = null,
        bool showIndeterminateBar = false,
        bool showDownloadPage = false)
    {
        _stage = stage;
        HeadingText.Text = heading;
        StatusText.Text = status;

        CaptionText.Text = caption ?? string.Empty;
        CaptionText.Visibility = string.IsNullOrEmpty(caption) ? Visibility.Collapsed : Visibility.Visible;

        NotesText.Text = notes ?? string.Empty;
        NotesBorder.Visibility = string.IsNullOrEmpty(notes) ? Visibility.Collapsed : Visibility.Visible;

        DownloadProgressBar.IsIndeterminate = showIndeterminateBar;
        DownloadProgressBar.Value = 0;
        DownloadProgressBar.Visibility = stage is Stage.Checking or Stage.Downloading
            ? Visibility.Visible
            : Visibility.Collapsed;

        DownloadPageButton.Visibility = showDownloadPage ? Visibility.Visible : Visibility.Collapsed;

        var (primary, secondary) = stage switch
        {
            Stage.Found => (L10n.Text("下载并安装"), L10n.Text("暂不")),
            Stage.Downloading => (string.Empty, L10n.Text("取消下载")),
            Stage.Verified => (L10n.Text("立即安装"), L10n.Text("稍后")),
            Stage.Checking => (string.Empty, L10n.Text("取消")),
            _ => (string.Empty, L10n.Text("关闭")),
        };

        PrimaryButton.Content = primary;
        PrimaryButton.Visibility = string.IsNullOrEmpty(primary) ? Visibility.Collapsed : Visibility.Visible;
        SecondaryButton.Content = secondary;
    }
}
