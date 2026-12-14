# Собирает release-APK локально (ключ подписи остаётся только на этом ПК)
# и готовит файл для ручной загрузки в GitHub Releases.
#
# Использование:
#   powershell -ExecutionPolicy Bypass -File scripts\release_apk.ps1
#   powershell -ExecutionPolicy Bypass -File scripts\release_apk.ps1 -OpenReleases
#   powershell -ExecutionPolicy Bypass -File scripts\release_apk.ps1 -SkipBuild   # уже собрано
#
# Скрипт НЕ пушит теги и НЕ создаёт релиз: только сборка, переименование
# (KumaFlow-Mobile-<версия>.apk), SHA-256 и напоминание, что нажать на GitHub.
param(
    [string]$Version = '',
    [switch]$SkipBuild,
    [switch]$OpenReleases
)

$ErrorActionPreference = 'Stop'
Push-Location (Join-Path $PSScriptRoot '..')

try {
    # --- версия из pubspec -------------------------------------------------
    $line = Select-String -Path 'pubspec.yaml' -Pattern '^version:\s*(\S+)' |
        Select-Object -First 1
    if (-not $line) { throw 'В pubspec.yaml не найдена строка version:' }
    $full = $line.Matches[0].Groups[1].Value
    $pubVersion = ($full -split '\+')[0]
    if ([string]::IsNullOrWhiteSpace($Version)) { $Version = $pubVersion }
    if ($Version -ne $pubVersion) {
        throw "Версия '$Version' не совпадает с pubspec.yaml ($pubVersion). Сначала обнови version: $Version+BUILD и закоммить."
    }
    Write-Host "Версия: $pubVersion ($full)" -ForegroundColor Cyan

    # --- сборка ------------------------------------------------------------
    if (-not $SkipBuild) {
        $flutter = (Get-Command flutter -ErrorAction SilentlyContinue).Source
        if (-not $flutter -and (Test-Path 'D:\flutter\bin\flutter.bat')) {
            $flutter = 'D:\flutter\bin\flutter.bat'
        }
        if (-not $flutter) { throw 'flutter не найден в PATH' }
        Write-Host "Сборка release APK ($flutter)..." -ForegroundColor Yellow
        & $flutter build apk --release
        if ($LASTEXITCODE -ne 0) { throw "flutter build завершился с кодом $LASTEXITCODE" }
    }

    $src = 'build/app/outputs/flutter-apk/app-release.apk'
    if (-not (Test-Path $src)) {
        throw "Нет $src — соберите APK (без -SkipBuild)."
    }

    # --- копия под именем релиза ------------------------------------------
    $distDir = Join-Path (Get-Location) 'dist'
    New-Item -ItemType Directory -Force -Path $distDir | Out-Null
    $assetName = "KumaFlow-Mobile-$Version.apk"
    $dst = Join-Path $distDir $assetName
    Copy-Item $src $dst -Force

    $sizeMb = [math]::Round((Get-Item $dst).Length / 1MB, 1)
    $sha = (Get-FileHash $dst -Algorithm SHA256).Hash.ToLowerInvariant()

    # --- проверка внутренней версии APK (если есть aapt2) -------------------
    $sdk = Join-Path $env:LOCALAPPDATA 'Android\Sdk'
    $aapt = Get-ChildItem (Join-Path $sdk 'build-tools') -Filter 'aapt2.exe' `
        -Recurse -ErrorAction SilentlyContinue |
        Sort-Object FullName -Descending | Select-Object -First 1
    $apkVersion = $null
    if ($aapt) {
        $badging = & $aapt.FullName dump badging $dst 2>$null
        $m = ($badging | Select-String -Pattern 'versionName=' |
                Select-Object -First 1)
        if ($m) {
            $apkVersion = ($m.Line -split "versionName='")[1].Split("'")[0]
        }
    }

    Write-Host ''
    Write-Host '--- APK готов ---' -ForegroundColor Green
    Write-Host "Файл:    $dst"
    Write-Host "Размер:  $sizeMb МБ"
    Write-Host "SHA-256: $sha"
    if ($apkVersion) { Write-Host "Внутри:  versionName=$apkVersion" }

    $tag = "v$Version"
    $hasTag = (git tag --list $tag) -ne ''
    $tagRemote = (git ls-remote --tags origin "refs/tags/$tag" 2>$null)
    if (-not $hasTag) {
        Write-Host ''
        Write-Host "Тега $tag локально нет. Создать и запушить:" -ForegroundColor Yellow
        Write-Host "  git tag -a $tag -m `"KumaFlow Mobile $Version`""
        Write-Host "  git push origin $tag"
    } elseif (-not $tagRemote) {
        Write-Host ''
        Write-Host "Тег $tag не запушен. Выполнить:" -ForegroundColor Yellow
        Write-Host "  git push origin $tag"
    }

    $newReleaseUrl = "https://github.com/mrSaT13/KumaFlow_mobile/releases/new?tag=$tag"
    Write-Host ''
    Write-Host '--- Оформление релиза на GitHub ---' -ForegroundColor Cyan
    Write-Host "1) Открыть: $newReleaseUrl"
    Write-Host "2) Title:   KumaFlow Mobile $Version"
    Write-Host "3) Attach:  $assetName  (из папки dist)"
    Write-Host "4) Убедиться, что НЕ стоит Draft / Pre-release, нажать Publish release."
    Write-Host ''
    Write-Host ('В описание можно вставить: SHA-256 ' + $sha)

    if ($OpenReleases) { Start-Process $newReleaseUrl }
}
finally {
    Pop-Location
}
