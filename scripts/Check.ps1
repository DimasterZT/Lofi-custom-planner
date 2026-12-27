$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path $PSScriptRoot -Parent
$scripts = @(Get-ChildItem -LiteralPath $repoRoot -Recurse -File | Where-Object { $_.Extension -in '.ps1','.psm1' -and $_.FullName -notmatch '[\\/](dist|planner-data)[\\/]' })
foreach ($scriptFile in $scripts) {
    $tokens = $null; $parseErrors = $null
    [void][Management.Automation.Language.Parser]::ParseFile($scriptFile.FullName,[ref]$tokens,[ref]$parseErrors)
    if ($parseErrors.Count -gt 0) { throw "PowerShell parse failure: $($scriptFile.Name): $($parseErrors.Message -join '; ')" }
}
$appPath = Join-Path $repoRoot 'src\Plan.ps1'
$source = [IO.File]::ReadAllText($appPath)
if ($source -match 'TomorrowPlan-2026|Local\\Vito|Ігор|Німеччин|C:\\Users\\Vito') { throw 'Personal prototype data was found in the public source.' }
foreach ($path in @('src/completed.json','src/appearance.json','src/notes.json','src/planner-data',':(glob)**/lofi-task-journal-*.jsonl')) {
    $tracked = @(git -C $repoRoot ls-files -- $path)
    if ($LASTEXITCODE -ne 0) { throw 'Could not verify tracked planner state' }
    if ($tracked.Count -gt 0) { throw "Local state must not be tracked: $path" }
}
$tempBase = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$testDirectory = Join-Path $tempBase ('lofi-planner-check-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $testDirectory | Out-Null
try {
    $testSource = Join-Path $testDirectory 'src'
    $testScripts = Join-Path $testDirectory 'scripts'
    [void][IO.Directory]::CreateDirectory($testSource)
    [void][IO.Directory]::CreateDirectory($testScripts)
    $isolatedApp = Join-Path $testSource 'Plan.ps1'
    Copy-Item -LiteralPath $appPath -Destination $isolatedApp
    Copy-Item -LiteralPath (Join-Path $repoRoot 'src\PlannerStore.psm1') -Destination $testSource
    Copy-Item -LiteralPath (Join-Path $repoRoot 'src\OrcaPlan.psm1') -Destination $testSource
    Copy-Item -LiteralPath (Join-Path $repoRoot 'src\FindingsStore.psm1') -Destination $testSource
    Copy-Item -LiteralPath (Join-Path $repoRoot 'src\PlannerIcon.psm1') -Destination $testSource
    $testAssets = Join-Path $testSource 'assets'
    [void][IO.Directory]::CreateDirectory($testAssets)
    foreach ($cursor in 'grab.cur','grabbing.cur') {
        Copy-Item -LiteralPath (Join-Path $repoRoot "src\assets\$cursor") -Destination $testAssets
    }
    Copy-Item -LiteralPath (Join-Path $repoRoot 'src\assets\icons') -Destination $testAssets -Recurse
    Copy-Item -LiteralPath (Join-Path $repoRoot 'scripts\Add-PlannerBlock.ps1') -Destination $testScripts
    & "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -STA -ExecutionPolicy Bypass -File $isolatedApp -Verify
    if ($LASTEXITCODE -ne 0) { throw "Planner verification exited with $LASTEXITCODE" }
    'PASS: PowerShell syntax, personal-data boundary, isolated WPF behavior and dated import verification'
} finally {
    $resolved = [IO.Path]::GetFullPath($testDirectory)
    if (-not $resolved.StartsWith($tempBase,[StringComparison]::OrdinalIgnoreCase) -or (Split-Path $resolved -Leaf) -notlike 'lofi-planner-check-*') { throw 'Refusing cleanup outside the test directory' }
    Remove-Item -LiteralPath $resolved -Recurse -Force
}
