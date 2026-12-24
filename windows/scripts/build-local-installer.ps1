<#
.SYNOPSIS
在本机打一个 Setup.exe，不发布、不改动系统信任的证书。
.EXAMPLE
pwsh windows\scripts\build-local-installer.ps1 -Version 1.1.2 -OutputDirectory "$HOME\Documents\安装包\微信流"
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Version,
    [Parameter(Mandatory)][string]$OutputDirectory
)
$ErrorActionPreference = 'Stop'
$artifacts = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\artifacts'))
$tools = Join-Path $artifacts 'tools'
$dist = Join-Path $artifacts 'local-installer'
New-Item -ItemType Directory -Force -Path $tools | Out-Null

# 用户级安装的 SDK 不在 PATH 里；wix.exe 也靠 DOTNET_ROOT 找运行时。
if (-not (Get-Command dotnet -ErrorAction Ignore)) {
    $env:DOTNET_ROOT = Join-Path $env:LOCALAPPDATA 'Microsoft\dotnet'
    $env:PATH = "$env:DOTNET_ROOT;$env:PATH"
}
$env:DOTNET_ROLL_FORWARD = 'Major'
$signTool = Get-ChildItem "${env:ProgramFiles(x86)}\Windows Kits\10\bin\*\x64\signtool.exe" | Sort-Object FullName -Descending | Select-Object -First 1
if (-not $signTool) { throw '没有找到 Windows SDK 的 signtool.exe。' }

# 版本与 .github/workflows/release-windows.yml 保持一致，只下载到 artifacts\tools。
$wixVersion = '6.0.0'
$wixDirectory = Join-Path $tools 'wix'
if (-not (Test-Path (Join-Path $wixDirectory 'wix.exe'))) {
    & dotnet tool install wix --version $wixVersion --tool-path $wixDirectory
    if ($LASTEXITCODE -ne 0) { throw 'WiX 安装失败。' }
}
$extensions = Join-Path $tools 'wixext'
foreach ($package in 'wixtoolset.util.wixext', 'wixtoolset.ui.wixext', 'wixtoolset.bal.wixext', 'wixtoolset.netfx.wixext') {
    $target = Join-Path $extensions $package
    if (Test-Path (Join-Path $target 'wixext6')) { continue }
    New-Item -ItemType Directory -Force -Path $extensions | Out-Null
    $archive = Join-Path $extensions "$package.zip"
    Invoke-WebRequest "https://api.nuget.org/v3-flatcontainer/$package/$wixVersion/$package.$wixVersion.nupkg" -OutFile $archive
    Expand-Archive -LiteralPath $archive -DestinationPath $target -Force
    Remove-Item -LiteralPath $archive
}
$env:PATH = "$wixDirectory;$($signTool.DirectoryName);$env:PATH"

if (Test-Path $dist) { Remove-Item -LiteralPath $dist -Recurse -Force }
$certificate = New-SelfSignedCertificate -Type Custom -Subject 'CN=WeChatKB Windows' -KeyUsage DigitalSignature `
    -FriendlyName 'WeChatKB Windows Local' -CertStoreLocation 'Cert:\CurrentUser\My' `
    -TextExtension @('2.5.29.37={text}1.3.6.1.5.5.7.3.3', '2.5.29.19={text}') -NotAfter (Get-Date).AddYears(5)
try {
    & (Join-Path $PSScriptRoot 'build-installer.ps1') -Version $Version -DistDirectory $dist `
        -WixExtensionDirectory $extensions -SigningThumbprint $certificate.Thumbprint -AllowUntrustedSigner
}
finally {
    # 私钥用完即删：安装后这张证书会被系统信任，不能留着私钥。
    Remove-Item -LiteralPath "Cert:\CurrentUser\My\$($certificate.Thumbprint)" -DeleteKey
}
New-Item -ItemType Directory -Force -Path $OutputDirectory | Out-Null
$setup = Join-Path $OutputDirectory "WeChatKB-$Version-win-x64-Setup.exe"
Copy-Item -LiteralPath (Join-Path $dist "WeChatBridge-$Version-Windows-Setup.exe") -Destination $setup -Force
Write-Output "已生成：$setup"
