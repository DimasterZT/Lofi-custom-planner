param([Parameter(Mandatory)][string]$File, [string]$Date)

$ErrorActionPreference = 'Stop'
$source = Join-Path (Split-Path $PSScriptRoot -Parent) 'src'
Import-Module (Join-Path $source 'PlannerStore.psm1') -ErrorAction Stop
$inputPath = (Resolve-Path -LiteralPath $File).ProviderPath
$options = @{ Root = (Join-Path $source 'planner-data'); File = $inputPath }
if ($PSBoundParameters.ContainsKey('Date')) { $options.Date = $Date }
Submit-PlannerBlock @options
