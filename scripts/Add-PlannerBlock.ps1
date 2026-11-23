param([Parameter(Mandatory)][string]$File)

$ErrorActionPreference = 'Stop'
$source = Join-Path (Split-Path $PSScriptRoot -Parent) 'src'
Import-Module (Join-Path $source 'PlannerStore.psm1') -ErrorAction Stop
$inputPath = (Resolve-Path -LiteralPath $File).ProviderPath
Submit-PlannerBlock -Root (Join-Path $source 'planner-data') -File $inputPath
