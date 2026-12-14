param(
    [Parameter(Position = 0)]
    [string]$pageUrl
)

$outDir = $PWD.Path

$headers = @{
    "Referer"    = "https://4read.org/"
    "User-Agent" = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"
}

$links = @()

if (Test-Path ".\link.txt") {
    Write-Host "Знайдено link.txt, читаємо посилання з файлу..." -ForegroundColor Cyan
    $links = Get-Content -Path ".\link.txt"
} else {
    if ([string]::IsNullOrWhiteSpace($pageUrl)) {
        Write-Host "Використання: download <URL> (або покладіть файл link.txt у поточну папку)" -ForegroundColor Yellow
        return
    }

    Write-Host "Отримуємо сторінку книги..." -ForegroundColor Cyan
    $html = (Invoke-WebRequest -Uri $pageUrl -Headers $headers).Content -replace '\\/', '/'

    # Дозволяємо пробіли всередині лапок, якщо в HTML вони не закодовані в %20
    $audioRegex = 'https?://[^"''<>]+\.(?:mp3|m4a|ogg|aac)(?:\?[^"''<>]+)?'
    $links = @([regex]::Matches($html, $audioRegex) | ForEach-Object { [System.Net.WebUtility]::HtmlDecode($_.Value) })

    if ($links.Count -eq 0) {
        $m3uMatch = [regex]::Match($html, 'https?://[^"''\s<>]+\.m3u')
        $m3uUrl = if ($m3uMatch.Success) { $m3uMatch.Value } else { $pageUrl -replace '4read\.org/(.+)\.html$', '4read.org/m33u2/$1.m3u' }

        Write-Host "Шукаємо плейлист: $m3uUrl" -ForegroundColor Cyan
        try {
            $m3uResp = Invoke-WebRequest -Uri $m3uUrl -Headers $headers
            $m3uText = if ($m3uResp.Content -is [byte[]]) {
                [System.Text.Encoding]::UTF8.GetString($m3uResp.Content)
            } else {
                [string]$m3uResp.Content
            }

            # Парсимо .m3u порядково: кожен рядок, що починається з http, — це посилання
            $links = @(
                $m3uText -split "`r?`n" |
                ForEach-Object { $_.Trim() } |
                Where-Object { $_ -match '^https?://' }
            )
        } catch {
            Write-Host "Не вдалося отримати плейлист автоматично: $_" -ForegroundColor Red
        }
    }
}

$links = @($links | ForEach-Object { $_.Trim() } | Where-Object { $_ -match '^https?://' } | Select-Object -Unique)

if ($links.Count -eq 0) {
    Write-Host "Посилань не знайдено. Збережіть їх з DevTools у файл link.txt у папці $outDir і запустіть download ще раз." -ForegroundColor Red
    return
}

Write-Host "Знайдено унікальних файлів: $($links.Count)" -ForegroundColor Cyan

$i = 1
foreach ($link in $links) {
    # Кодуємо можливі сирі пробіли в URL, щоб Invoke-WebRequest не впав
    $safeUrl = $link -replace ' ', '%20'

    # Визначаємо розширення (за замовчуванням .mp3) і формуємо чисте ім'я 001.mp3
    $ext = [System.IO.Path]::GetExtension(([System.Uri]$safeUrl).LocalPath)
    if ([string]::IsNullOrWhiteSpace($ext)) { $ext = ".mp3" }
    $fileName = "{0:D3}{1}" -f $i, $ext

    if ((Test-Path $fileName) -and ((Get-Item $fileName).Length -gt 0)) {
        Write-Host "Файл $fileName вже є, пропускаємо..." -ForegroundColor DarkGray
        $i++
        continue
    }

    Write-Host "Завантаження $fileName..."
    try {
        Invoke-WebRequest -Uri $safeUrl -Headers $headers -OutFile $fileName
        Write-Host "Успішно: $fileName" -ForegroundColor Green
    } catch {
        Write-Host "Помилка завантаження $($fileName): $_" -ForegroundColor Red
    }
    $i++
    Start-Sleep -Seconds 1
}