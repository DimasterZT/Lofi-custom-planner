$ErrorActionPreference = 'Stop'
$appPath = Join-Path $PSScriptRoot 'src\Plan.ps1'
if (-not (Test-Path -LiteralPath $appPath)) { throw 'src\Plan.ps1 was not found. Extract the complete release first.' }
if (-not ('LofiPlannerLauncher' -as [type])) {
    Add-Type @'
using System;
using System.Runtime.InteropServices;

public static class LofiPlannerLauncher {
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern IntPtr FindWindow(string className, string title);

    [DllImport("user32.dll")]
    private static extern bool IsIconic(IntPtr window);

    [DllImport("user32.dll")]
    private static extern bool IsWindowVisible(IntPtr window);

    [DllImport("user32.dll")]
    private static extern bool ShowWindowAsync(IntPtr window, int command);

    [DllImport("user32.dll")]
    private static extern bool SetForegroundWindow(IntPtr window);

    public static bool ShowExisting() {
        IntPtr window = FindWindow(null, "Lofi custom planner");
        if (window == IntPtr.Zero || !IsWindowVisible(window)) return false;
        if (IsIconic(window)) ShowWindowAsync(window, 9);
        SetForegroundWindow(window);
        return true;
    }
}
'@
}

if ([LofiPlannerLauncher]::ShowExisting()) {
    'Lofi Planner уже відкритий. Вікно можна вибрати через Alt+Tab.'
    return
}

$powershellExe = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
$plannerArguments = '-NoProfile -STA -WindowStyle Hidden -ExecutionPolicy Bypass -File "' + $appPath + '"'
# A terminal, script or agent that runs this launcher can end its whole process tree when it closes.
# Windows Management creates the planner outside that tree, so the planner keeps running on its own.
$planner = $null
$created = $null
try {
    $startup = New-CimInstance -ClassName Win32_ProcessStartup -ClientOnly -Property @{ ShowWindow = [uint16]0 }
    $created = Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{
        CommandLine = '"' + $powershellExe + '" ' + $plannerArguments
        CurrentDirectory = $PSScriptRoot
        ProcessStartupInformation = $startup
    }
    if ($created.ReturnValue -ne 0) { throw "Win32_Process.Create returned $($created.ReturnValue)." }
    $planner = [Diagnostics.Process]::GetProcessById([int]$created.ProcessId)
    # Holding the handle keeps the exit code readable even if the planner stops right away.
    $null = $planner.Handle
} catch {
    # Start directly only when Windows Management did not start anything, so the planner never opens twice.
    if ($null -eq $created -or $created.ReturnValue -ne 0) {
        $planner = Start-Process -FilePath $powershellExe -ArgumentList $plannerArguments -WorkingDirectory $PSScriptRoot -WindowStyle Hidden -PassThru
    }
}
for ($attempt = 0; $attempt -lt 30; $attempt++) {
    if ([LofiPlannerLauncher]::ShowExisting()) { 'Lofi Planner відкрито.'; return }
    if ($planner -and $planner.HasExited -and $planner.ExitCode -notin @(0, 17)) { throw "Lofi Planner завершився з кодом $($planner.ExitCode). Подробиці: src\planner-data\logs\planner.log" }
    Start-Sleep -Milliseconds 150
}
if ($planner -and $planner.HasExited -and $planner.ExitCode -eq 17) {
    throw 'Lofi Planner уже працює, але його вікно недоступне на цьому робочому столі Windows.'
}
if ($null -eq $planner -or $planner.HasExited) { throw 'Lofi Planner завершився, а відкрите вікно не знайдено. Подробиці: src\planner-data\logs\planner.log' }
'Lofi Planner запущено. Якщо вікна ще не видно, натисни Alt+Tab.'
