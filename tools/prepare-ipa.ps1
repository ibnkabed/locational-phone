# Prepares the iPhone app for Sideloadly, in three steps:
#   1. downloads the latest IPA built by GitHub Actions ("Build IPA");
#   2. writes the PC's pairing record with the iPhone (export_pairing.py, with a Python that has pymobiledevice3);
#   3. puts it inside the app as pairing.plist  →  artifact\Locational.ipa  (drag it into Sideloadly).
# The pairing keys stay in the ignored `artifact` folder; they never reach GitHub.
# Run in PowerShell 7:  & "<this folder>\prepare-ipa.ps1" -Python "<python.exe with pymobiledevice3>"
#   -SkipDownload  uses artifact\Locational-unpaired.ipa already there.
param([switch]$SkipDownload, [string]$Python = 'python', [string]$Repo = 'ibnkabed/locational.app')

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$root = Split-Path $PSScriptRoot -Parent
$artifact = Join-Path $root 'artifact'
$python = $Python
$repo = $Repo
New-Item -ItemType Directory -Force $artifact | Out-Null

$built = Join-Path $artifact 'Locational-unpaired.ipa'
if (-not $SkipDownload) {
    Write-Output 'تنزيل آخر IPA من GitHub...'
    $run = gh run list -R $repo --workflow build.yml --status success -L 1 --json databaseId,headSha,createdAt | ConvertFrom-Json
    if (-not $run) { throw 'لا يوجد بناء ناجح بعد على GitHub (Actions ← Build IPA).' }
    $tmp = Join-Path $artifact "run-$($run[0].databaseId)"
    Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
    gh run download $run[0].databaseId -R $repo -n Locational -D $tmp
    if ($LASTEXITCODE -ne 0) { throw 'تعذّر تنزيل الـ IPA من GitHub.' }
    Copy-Item (Join-Path $tmp 'Locational-unpaired.ipa') $built -Force
    $expected = ((Get-Content (Join-Path $tmp 'Locational-unpaired.ipa.sha256') -Raw).Split(' ')[0]).Trim().ToUpper()
    $actual = (Get-FileHash $built -Algorithm SHA256).Hash
    if ($expected -ne $actual) { throw 'بصمة الـ IPA لا تطابق ما سجّله البناء.' }
    Remove-Item -Recurse -Force $tmp
    Write-Output "البناء $($run[0].databaseId) ($($run[0].createdAt))"
}
if (-not (Test-Path $built)) { throw "لا يوجد $built" }

Write-Output 'قراءة ملف الاقتران من الحاسوب...'
$pairing = Join-Path $artifact 'pairing.plist'
& $python (Join-Path $PSScriptRoot 'export_pairing.py') $pairing
if ($LASTEXITCODE -ne 0) { throw 'تعذّرت قراءة ملف الاقتران.' }

$ready = Join-Path $artifact 'Locational.ipa'
Copy-Item $built $ready -Force
Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
$zip = [System.IO.Compression.ZipFile]::Open($ready, [System.IO.Compression.ZipArchiveMode]::Update)
try {
    $app = ($zip.Entries | Where-Object { $_.FullName -match '^Payload/[^/]+\.app/Info\.plist$' } | Select-Object -First 1).FullName
    if (-not $app) { throw 'لم أجد التطبيق داخل الـ IPA.' }
    $entryName = ($app -replace 'Info\.plist$', '') + 'pairing.plist'
    $zip.Entries | Where-Object { $_.FullName -eq $entryName } | ForEach-Object { $_.Delete() }
    [void][System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $pairing, $entryName)
} finally {
    $zip.Dispose()
}
Write-Output "جاهز للتثبيت بـ Sideloadly: $ready"
