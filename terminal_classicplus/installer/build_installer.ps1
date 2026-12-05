<#
.SYNOPSIS
  Builds the Ryzom Classic+ installer (ryzom_installer_qt) and zips it for https://ryzom.mepham.uk/download/

.DESCRIPTION
  1. renders ryzom_installer.ini.template (this folder) with the download credentials and the data sizes
     into <code>\ryzom\tools\client\ryzom_installer\res\ryzom_installer.ini, which the installer embeds (qrc /templates)
  2. builds the target ryzom_installer_qt (Ninja, Release, FINAL_VERSION, static Qt 6, native schannel TLS) in build_win32installer_qt6
  3. ALWAYS restores the committed res\ryzom_installer.ini afterwards (also on failure or Ctrl+C), so the password
     is only in the built artefact and never in the working tree of the public fork
  4. stages exe + runtime DLLs in "Ryzom Classic+ Installer" and zips it

  The credentials are the first line of the secrets file, "user:password". Never commit the rendered ini, the build
  directory or the zip.

.EXAMPLE
  # after the data archive exists, with its real sizes (bytes of the .7z, bytes once extracted):
  .\build_installer.ps1 -DataCompressedSize 6812345678 -DataUncompressedSize 7461234567
#>
[CmdletBinding()]
param(
    # bytes of classicplus_data.7z and of its content: the progress bar and the free disk space check use them, update when the archive changes
    [UInt64]$DataCompressedSize = 1521950022,
    [UInt64]$DataUncompressedSize = 7263331927,

    [string]$SecretsFile = (Join-Path $env:USERPROFILE '.ryzom_secrets\classicplus_download'),
    [string]$CodeDir = 'E:\ryzomcore_next\code',
    [string]$BuildDir = 'E:\ryzomcore_next\build_win32\installer_qt6',
    # Qt 6 static: the static Qt 5 of the externals has no TLS backend, so it can't do https. Qt 6 brings schannel (native Windows TLS)
    [string]$QtPrefix = 'E:\2026q4_external_v143_x64\qt6_static',
    [string]$EnvBat = 'E:\ryzomcore_next\build_win32\client_win64_env.bat',
    [string]$PngDll = 'E:\2026q4_external_v143_x64\libpng\bin\libpng16.dll',
    [string]$ZlibDll = 'E:\2026q4_external_v143_x64\zlib\bin\libz.dll',
    [string]$OutputZip = 'E:\ryzomcore_next\pipeline\installer_packages\RyzomClassicPlusInstaller.zip',
    # self-update files next to the zip: the installer reads installer_update.ini (version, archive, size, sha256) and downloads the archive
    [string]$OutputUpdate7z = 'E:\ryzomcore_next\pipeline\installer_packages\RyzomClassicPlusInstaller_update.7z',
    [string]$OutputUpdateIni = 'E:\ryzomcore_next\pipeline\installer_packages\installer_update.ini',
    [string]$SevenZip = 'E:\2026q4_external_v143_x64\bin\7za.exe',

    # where installer_update.ini and the update archive are published, the installer asks it with the credentials as user:password@
    [string]$DownloadBase = 'https://ryzom.mepham.uk/download',

    # product name = application name: the installation directory, config, profiles, shortcuts and Add/Remove entry are named after it.
    # Only a test build uses another one, to stay away from an installed Ryzom Classic+
    [string]$ProductName = 'Ryzom Classic+',

    # version number override (last number of 4.1.0.N, and config version), default minutes since 2026-01-01 UTC + 100
    [int]$VersionNumber = 0,

    # run cmake again even if the build directory is configured (needed after a CMakeLists.txt change)
    [switch]$Reconfigure
)

$ErrorActionPreference = 'Stop'

$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$template = Join-Path $here 'ryzom_installer.ini.template'
$installerDir = Join-Path $CodeDir 'ryzom\tools\client\ryzom_installer'
$iniPath = Join-Path $installerDir 'res\ryzom_installer.ini'
$folderName = 'Ryzom Classic+ Installer'
$exeName = 'ryzom_installer_qt_r.exe'

# --- credentials, percent-encoded because they are URL userinfo
$line = (Get-Content -LiteralPath $SecretsFile -TotalCount 1).Trim()
$sep = $line.IndexOf(':')
if ($sep -lt 1) { throw "First line of $SecretsFile must be user:password" }
$user = $line.Substring(0, $sep)
$pass = $line.Substring($sep + 1)
$credentials = [Uri]::EscapeDataString($user) + ':' + [Uri]::EscapeDataString($pass)

# --- config version: must grow with every build, a player's saved ini is replaced by the embedded one only when the embedded version is greater
# (minutes since 2026-01-01 UTC + 100, fits the int the installer reads for the next ~4000 years of minutes)
$version = [int]([DateTime]::UtcNow - [DateTime]'2026-01-01T00:00:00Z').TotalMinutes + 100
if ($VersionNumber -gt 0) { $version = $VersionNumber }
# the installer is 4.1.0.<version>: the exe, the config version and installer_update.ini all carry this number, and it must grow with every published build
$installerVersion = "4.1.0.$version"

# https://user:password@host/path
$dlParts = $DownloadBase -split '://', 2
$updateUrl = $dlParts[0] + '://' + $credentials + '@' + $dlParts[1] + '/installer_update.ini'

$rendered = (Get-Content -LiteralPath $template -Raw -Encoding UTF8).
    Replace('@VERSION@', "$version").
    Replace('@CREDENTIALS@', $credentials).
    Replace('@PRODUCT_NAME@', $ProductName).
    Replace('@INSTALLER_UPDATE_URL@', $updateUrl).
    Replace('@DATA_COMPRESSED_SIZE@', "$DataCompressedSize").
    Replace('@DATA_UNCOMPRESSED_SIZE@', "$DataUncompressedSize")
if ($rendered -match '@(VERSION|CREDENTIALS|PRODUCT_NAME|INSTALLER_UPDATE_URL|DATA_COMPRESSED_SIZE|DATA_UNCOMPRESSED_SIZE)@') { throw 'An unreplaced placeholder is left in the rendered ini' }

# --- keep the committed file byte for byte, restore it whatever happens
$original = [IO.File]::ReadAllBytes($iniPath)
$buildFailed = $null
try {
    [IO.File]::WriteAllText($iniPath, $rendered, (New-Object Text.UTF8Encoding($false)))

    # the qrc output must be rebuilt with the rendered file
    $qrc = Get-ChildItem -Path (Join-Path $BuildDir 'ryzom\tools\client\ryzom_installer') -Filter 'qrc_resources.cpp' -Recurse -ErrorAction SilentlyContinue
    $qrc | Remove-Item -Force

    $configure = ''
    if ($Reconfigure -or -not (Test-Path (Join-Path $BuildDir 'CMakeCache.txt'))) {
        New-Item -ItemType Directory -Force -Path $BuildDir | Out-Null
        # only what the installer needs: NeL misc/net/ligo/georges/sevenzip (game_share links them), no client, no server, no tools
        $configure = 'cmake -G Ninja -DCMAKE_BUILD_TYPE=Release -DCMAKE_SUPPRESS_REGENERATION=ON -DWITH_EXTERNAL=OFF -DWITH_STLPORT=OFF -DWITH_NEL_TESTS=OFF -DWITH_TESTING=OFF -DWITH_STATIC=ON -DWITH_FFMPEG=OFF -DWITH_MSQUIC=OFF -DWITH_QT=OFF -DWITH_QT5=OFF -DWITH_QT6=ON -DWITH_STATIC_LIBXML2=OFF -DWITH_STATIC_CURL=OFF -DCURL_NO_CURL_CMAKE=ON -DFINAL_VERSION=ON -DWITH_MFC=OFF -DWITH_LUA51=OFF -DWITH_LUA55=ON -DWITH_PCH=OFF -DWITH_NEL_TOOLS=OFF -DWITH_RYZOM_TOOLS=OFF -DWITH_NEL_SAMPLES=OFF -DWITH_SNOWBALLS=OFF -DWITH_NELNS=OFF -DWITH_ASSIMP=OFF -DWITH_LOGIC=OFF -DWITH_RYZOM_SERVER=OFF -DWITH_RYZOM_CLIENT=OFF -DWITH_RYZOM_PATCH=OFF -DWITH_RYZOM=ON -DWITH_RYZOM_INSTALLER=ON -DWITH_NEL_MAXPLUGIN=OFF -DWITH_3D=OFF -DWITH_SOUND=OFF -DWITH_GUI=OFF -DWITH_NET=ON -DWITH_PACS=OFF -DWITH_GEORGES=ON -DWITH_LIGO=ON "-DCMAKE_PREFIX_PATH=%RC_PREFIX_PATH%;' + $QtPrefix + '" "' + $CodeDir + '"'
    }

    # a .bat on purpose: the env bat sets up the Visual Studio and externals environment of the other Ryzom builds
    $bat = Join-Path ([IO.Path]::GetTempPath()) 'build_classicplus_installer.bat'
    $lines = @('@echo off', "call `"$EnvBat`"", "cd /d `"$BuildDir`"")
    if ($configure) { $lines += $configure; $lines += 'if errorlevel 1 exit /b 1' }
    # the version of this build (only main.cpp is compiled again for it)
    $lines += "cmake -DRYZOM_INSTALLER_BUILD_NUMBER=$version ."
    $lines += 'if errorlevel 1 exit /b 1'
    $lines += 'cmake --build . --target ryzom_installer_qt'
    $lines += 'exit /b %errorlevel%'
    Set-Content -LiteralPath $bat -Value $lines -Encoding ASCII
    # PowerShell 5.1 turns a native program's stderr lines into errors when output is redirected: rely on the exit code
    $eap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    & cmd.exe /c $bat 2>&1 | ForEach-Object { "$_" }
    $ErrorActionPreference = $eap
    if ($LASTEXITCODE -ne 0) { throw "Build failed (exit code $LASTEXITCODE)" }
}
catch { $buildFailed = $_ }
finally {
    [IO.File]::WriteAllBytes($iniPath, $original)
    Write-Host "Restored $iniPath"
}
if ($buildFailed) { throw $buildFailed }

# the working tree must not hold the password any more
$leak = Select-String -Path $iniPath -SimpleMatch $pass -Quiet
if ($leak) { throw "$iniPath still contains the password" }

# --- stage and zip
$exe = Join-Path $BuildDir "bin\$exeName"
if (-not (Test-Path $exe)) { throw "$exe not found" }
$stageRoot = Join-Path $BuildDir 'dist'
$stage = Join-Path $stageRoot $folderName
if (Test-Path $stageRoot) { Remove-Item -Recurse -Force $stageRoot }
New-Item -ItemType Directory -Force -Path $stage | Out-Null
Copy-Item $exe $stage
Copy-Item $ZlibDll $stage
Copy-Item $PngDll $stage

# VC++ runtime next to the exe: the installer copies itself and these DLLs to %TEMP% (CConfigFile::getInstallerRequiredFiles)
# and runs from there, and a clean Windows may not have the VC++ redistributable
$crt = Get-ChildItem 'C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Redist\MSVC\*\x64\Microsoft.VC143.CRT' -Directory -ErrorAction SilentlyContinue |
    Sort-Object FullName | Select-Object -Last 1
if (-not $crt) { throw 'VC143 CRT redistributable folder not found' }
foreach ($dll in 'msvcp140.dll', 'msvcp140_1.dll', 'vcruntime140.dll', 'vcruntime140_1.dll') { Copy-Item (Join-Path $crt.FullName $dll) $stage }

Set-Content -LiteralPath (Join-Path $stage 'README.txt') -Encoding ASCII -Value @(
    'Ryzom Classic+ installer',
    '',
    '1. Extract this whole folder anywhere.',
    '2. Run ryzom_installer_qt_r.exe and follow the steps. It downloads the client and the game data',
    '   (several GB) into %LOCALAPPDATA%\Ryzom Classic+ unless you pick another folder.',
    '',
    'It is separate from the official Ryzom installer and client: it does not touch your official Ryzom.',
    'https://ryzom.mepham.uk/')

New-Item -ItemType Directory -Force -Path (Split-Path -Parent $OutputZip) | Out-Null
if (Test-Path $OutputZip) { Remove-Item -Force $OutputZip }
& "$env:SystemRoot\System32\tar.exe" -a -c -f $OutputZip -C $stageRoot $folderName
if ($LASTEXITCODE -ne 0) { throw 'tar failed' }

# --- self-update files: the archive holds the exe and its DLLs, no folder and no README (the installer extracts it next to itself in %TEMP%)
$updateStage = Join-Path $stageRoot 'update'
New-Item -ItemType Directory -Force -Path $updateStage | Out-Null
Get-ChildItem $stage -File | Where-Object { $_.Name -ne 'README.txt' } | Copy-Item -Destination $updateStage
New-Item -ItemType Directory -Force -Path (Split-Path -Parent $OutputUpdate7z) | Out-Null
if (Test-Path $OutputUpdate7z) { Remove-Item -Force $OutputUpdate7z }
& $SevenZip a -t7z -mx=9 -bd $OutputUpdate7z (Join-Path $updateStage '*') | Out-Null
if ($LASTEXITCODE -ne 0) { throw '7za failed' }

$updateHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $OutputUpdate7z).Hash.ToLower()
# url is relative to this file, so the credentials of installer_update_url serve for the archive too
Set-Content -LiteralPath $OutputUpdateIni -Encoding ASCII -Value @(
    "version=$installerVersion",
    "url=$(Split-Path -Leaf $OutputUpdate7z)",
    "size=$((Get-Item $OutputUpdate7z).Length)",
    "sha256=$updateHash")

Write-Host ''
Write-Host "Installer version $installerVersion (config version $version), data sizes $DataCompressedSize / $DataUncompressedSize"
Get-Item $exe, $OutputZip, $OutputUpdate7z, $OutputUpdateIni | Format-Table FullName, Length -AutoSize
