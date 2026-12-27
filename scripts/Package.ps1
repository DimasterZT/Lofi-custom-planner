param([string]$Version = 'dev')
$ErrorActionPreference = 'Stop'
if ($Version -notmatch '^(dev|v?\d+\.\d+\.\d+(?:-[A-Za-z0-9.-]+)?)$') { throw 'Use dev or a semantic version such as v0.1.0' }
$repoRoot = Split-Path $PSScriptRoot -Parent
$dist = Join-Path $repoRoot 'dist'
New-Item -ItemType Directory -Path $dist -Force | Out-Null
$zipPath = Join-Path $dist "Lofi-custom-planner-$Version-windows.zip"
$files = @('src/Plan.ps1','src/PlannerStore.psm1','src/OrcaPlan.psm1','src/FindingsStore.psm1','src/PlannerIcon.psm1','src/assets/grab.cur','src/assets/icons/planner.ico','src/assets/icons/pink.ico','src/assets/icons/moon.ico','src/assets/icons/light.ico','src/assets/grabbing.cur','scripts/Add-PlannerBlock.ps1','Run.ps1','README.md','CHANGELOG.md','THIRD_PARTY_NOTICES.md')
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
if (Test-Path -LiteralPath $zipPath) { Remove-Item -LiteralPath $zipPath -Force }
$zip = [IO.Compression.ZipFile]::Open($zipPath,[IO.Compression.ZipArchiveMode]::Create)
try {
    foreach ($entry in $files) {
        [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip,(Join-Path $repoRoot $entry),$entry)
    }
} finally { $zip.Dispose() }
$archive = [IO.Compression.ZipFile]::OpenRead($zipPath)
try {
    if ($archive.Entries.Count -ne $files.Count -or (Compare-Object $files @($archive.Entries.FullName) -CaseSensitive)) { throw 'Unexpected or private content in the release ZIP' }
} finally { $archive.Dispose() }
$hash = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash.ToLowerInvariant()
[IO.File]::WriteAllText($zipPath + '.sha256', ($hash + '  ' + [IO.Path]::GetFileName($zipPath) + [Environment]::NewLine),[Text.UTF8Encoding]::new($false))
"PASS: release package with $($files.Count) allowlisted files and SHA256: $zipPath"
