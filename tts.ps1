<#
.SYNOPSIS
  Озвучує всі .txt з папки в окремі MP3 через gTTS (голос Google Перекладача) і/або edge-tts.

.DESCRIPTION
  Результат: <OutDir>\gtts\<назва>.mp3 і <OutDir>\edge\<назва>.mp3 — зручно порівнювати.
  Вхідні файли можуть бути в UTF-8 (з BOM чи без) або Windows-1251 — визначається автоматично.
  Уже готові MP3 пропускаються (перезапис — з -Force), тож скрипт можна просто перезапустити після збою.

.EXAMPLE
  .\tts.ps1
  .\tts.ps1 -SourceDir .\texts -OutDir .\audio -Engine edge -EdgeVoice uk-UA-OstapNeural -EdgeRate "+15%"
  .\tts.ps1 -Clean -Force
#>
[CmdletBinding()]
param(
    [string]$SourceDir = ".\texts",
    [string]$OutDir = ".\audio",
    [ValidateSet("gtts", "edge", "both")]
    [string]$Engine = "both",
    [string]$Lang = "uk",                       # мова для gTTS
    [string]$EdgeVoice = "uk-UA-PolinaNeural",  # список: edge-tts --list-voices | Select-String uk-UA
    [string]$EdgeRate = "+0%",                  # напр. "+15%" або "-10%"
    [int]$DelaySec = 3,                         # пауза між запитами, щоб не впертися в ліміти
    [int]$Retries = 3,
    [switch]$Clean,                             # базова чистка тексту (URL, переноси, markdown-символи)
    [switch]$Force                              # перезаписувати наявні MP3
)

$ErrorActionPreference = "Stop"

function Test-Tool([string]$Name, [string]$Install) {
    if (-not (Get-Command $Name -ErrorAction SilentlyContinue)) {
        throw "Не знайдено '$Name'. Встановіть: $Install"
    }
}

# Читає файл як UTF-8; якщо байти не є валідним UTF-8 — як Windows-1251.
function Read-TextAuto([string]$Path) {
    $bytes = [System.IO.File]::ReadAllBytes($Path)
    $utf8Strict = New-Object System.Text.UTF8Encoding($false, $true)
    try {
        $text = $utf8Strict.GetString($bytes)
    }
    catch {
        # PowerShell 7 (.NET Core) потребує реєстрації кодових сторінок; у 5.1 цього типу немає і він не потрібен.
        try { [System.Text.Encoding]::RegisterProvider([System.Text.CodePagesEncodingProvider]::Instance) } catch {}
        Write-Warning "  не UTF-8, читаю як Windows-1251"
        $text = [System.Text.Encoding]::GetEncoding(1251).GetString($bytes)
    }
    return $text.TrimStart([char]0xFEFF)
}

function Clear-Text([string]$Text) {
    $t = $Text -replace "`r`n", "`n"
    $t = $t -creplace '­', ''                          # м'які переноси
    $t = $t -creplace '(?<=\p{L})-\n(?=\p{Ll})', ''         # "інтер-\nнет" -> "інтернет"
    $t = $t -creplace 'https?://\S+|www\.\S+', ''           # URL
    $t = $t -creplace '[*_#`>|~]+', ' '                     # markdown/службові символи
    $t = $t -creplace '[ \t]+', ' '
    $t = $t -creplace '\n{3,}', "`n`n"
    return $t.Trim()
}

function Invoke-Tts([string]$Label, [string]$Exe, [string[]]$ArgList, [string]$OutFile) {
    for ($i = 1; $i -le $Retries; $i++) {
        & $Exe @ArgList | Out-Host
        $ok = ($LASTEXITCODE -eq 0) -and (Test-Path -LiteralPath $OutFile) -and ((Get-Item -LiteralPath $OutFile).Length -gt 0)
        if ($ok) { return $true }
        # edge-tts при збої лишає порожній файл — прибираємо, щоб не вважати його готовим
        if (Test-Path -LiteralPath $OutFile) { Remove-Item -LiteralPath $OutFile -Force }
        if ($i -lt $Retries) {
            $wait = [int]($DelaySec * [math]::Pow(2, $i))
            Write-Warning "  ${Label}: спроба $i/$Retries не вдалася, чекаю $wait с"
            Start-Sleep -Seconds $wait
        }
    }
    return $false
}

# --- Перевірки ---
$engines = if ($Engine -eq "both") { @("gtts", "edge") } else { @($Engine) }
if ($engines -contains "gtts") { Test-Tool "gtts-cli" "pip install gTTS" }
if ($engines -contains "edge") { Test-Tool "edge-tts" "pip install edge-tts" }

if (-not (Test-Path -LiteralPath $SourceDir -PathType Container)) { throw "Папку не знайдено: $SourceDir" }
$files = @(Get-ChildItem -LiteralPath $SourceDir -Filter *.txt -File | Sort-Object Name)
if ($files.Count -eq 0) { throw "У '$SourceDir' немає .txt" }

# Абсолютний шлях: зовнішні програми не знають про поточну теку PowerShell.
$OutDir = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutDir)
foreach ($e in $engines) { New-Item -ItemType Directory -Force -Path (Join-Path $OutDir $e) | Out-Null }

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$failed = New-Object System.Collections.Generic.List[string]
$n = 0

# --- Обробка ---
foreach ($f in $files) {
    $n++
    Write-Host "[$n/$($files.Count)] $($f.Name)" -ForegroundColor Cyan

    $text = Read-TextAuto $f.FullName
    if ($Clean) { $text = Clear-Text $text }
    if ([string]::IsNullOrWhiteSpace($text)) { Write-Warning "  порожній файл, пропускаю"; continue }

    # Обидва рушії читають --file як UTF-8, тому віддаємо їм нормалізовану тимчасову копію.
    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("tts_" + [guid]::NewGuid().ToString("N") + ".txt")
    [System.IO.File]::WriteAllText($tmp, $text, $utf8NoBom)

    try {
        foreach ($e in $engines) {
            $out = Join-Path (Join-Path $OutDir $e) ($f.BaseName + ".mp3")
            if ((Test-Path -LiteralPath $out) -and -not $Force) {
                Write-Host "  ${e}: вже є, пропускаю" -ForegroundColor DarkGray
                continue
            }

            if ($e -eq "gtts") {
                $exe = "gtts-cli"
                $argList = @("-f", $tmp, "-l", $Lang, "-o", $out)
            }
            else {
                $exe = "edge-tts"
                # "--rate=..." через "=", інакше від'ємне значення (-10%) argparse сприймає як опцію
                $argList = @("-f", $tmp, "-v", $EdgeVoice, "--rate=$EdgeRate", "--write-media", $out)
            }

            $sw = [System.Diagnostics.Stopwatch]::StartNew()
            if (Invoke-Tts $e $exe $argList $out) {
                Write-Host ("  {0}: OK, {1:N0} с" -f $e, $sw.Elapsed.TotalSeconds) -ForegroundColor Green
            }
            else {
                Write-Host "  ${e}: ПОМИЛКА" -ForegroundColor Red
                $failed.Add("$e / $($f.Name)")
            }
            Start-Sleep -Seconds $DelaySec
        }
    }
    finally {
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ""
if ($failed.Count -gt 0) {
    Write-Host "Не вдалося ($($failed.Count)):" -ForegroundColor Red
    $failed | ForEach-Object { Write-Host "  $_" }
    Write-Host "Перезапустіть скрипт — готові файли буде пропущено."
    exit 1
}
Write-Host "Готово: $OutDir" -ForegroundColor Green
