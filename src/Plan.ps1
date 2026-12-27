param([switch]$Preview, [switch]$Verify)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName System.Windows.Forms
if (-not $Verify) {
    $created = $false
    $instanceMutex = New-Object Threading.Mutex($true, 'Local\LofiCustomPlanner', [ref]$created)
    if (-not $created) { $instanceMutex.Dispose(); exit 17 }
}
# A short run log: every start, normal exit and failure. A start without a matching exit means Windows or
# another program ended the planner from outside, for example a terminal that closed with its child processes.
$plannerLogPath = Join-Path $PSScriptRoot 'planner-data\logs\planner.log'
function Write-PlannerLog([string]$message) {
    try {
        [void][IO.Directory]::CreateDirectory((Split-Path $plannerLogPath -Parent))
        if ([IO.File]::Exists($plannerLogPath) -and [IO.FileInfo]::new($plannerLogPath).Length -gt 512KB) {
            [IO.File]::Copy($plannerLogPath, "$plannerLogPath.old", $true)
            [IO.File]::Delete($plannerLogPath)
        }
        $line = '{0} [pid {1}] {2}' -f [DateTimeOffset]::Now.ToString('yyyy-MM-dd HH:mm:ss.fff zzz', [cultureinfo]::InvariantCulture), $PID, ($message -replace '\s*\r?\n\s*', ' | ')
        [IO.File]::AppendAllText($plannerLogPath, $line + [Environment]::NewLine, [Text.UTF8Encoding]::new($false))
    } catch { Write-Verbose "Could not write the planner log: $($_.Exception.Message)" }
}
function Format-PlannerError($failure) {
    $exception = if ($failure -is [Management.Automation.ErrorRecord]) { $failure.Exception } else { $failure }
    $text = "$($exception.GetType().FullName): $($exception.Message)"
    $record = if ($failure -is [Management.Automation.ErrorRecord]) { $failure } elseif ($exception -is [Management.Automation.IContainsErrorRecord]) { $exception.ErrorRecord }
    if ($record -and $record.ScriptStackTrace) { $text += " | $($record.ScriptStackTrace)" }
    $text
}
trap {
    Write-PlannerLog ('Планер зупинився через помилку: ' + (Format-PlannerError $_))
    break
}
if (-not $Verify) {
    $launcher = 'невідомо'
    try {
        $parentId = (Get-CimInstance -ClassName Win32_Process -Filter "ProcessId=$PID").ParentProcessId
        $parent = Get-CimInstance -ClassName Win32_Process -Filter "ProcessId=$parentId"
        $launcher = if ($parent) { "$($parent.Name) (pid $parentId)" } else { "pid $parentId, уже завершився" }
    } catch { Write-Verbose "Could not read the parent process: $($_.Exception.Message)" }
    Write-PlannerLog "Запуск. Батьківський процес: $launcher"
}
Import-Module (Join-Path $PSScriptRoot 'PlannerStore.psm1') -ErrorAction Stop
Import-Module (Join-Path $PSScriptRoot 'PlannerIcon.psm1') -ErrorAction Stop
$orcaPlanModule = Join-Path $PSScriptRoot 'OrcaPlan.psm1'
$dataRoot = Join-Path $PSScriptRoot 'planner-data'
$settingsPath = Join-Path $PSScriptRoot 'appearance.json'
# The window carries its own AppUserModelID and icon, so Windows shows and pins the planner apart from PowerShell.
$plannerAppId = 'LofiCustomPlanner.Planner'
$plannerIconRoot = Join-Path $PSScriptRoot 'assets\icons'
$customIconRoot = Join-Path $dataRoot 'icons'
$plannerIconPresets = [ordered]@{ planner = 'Синя'; pink = 'Рожева'; moon = 'Нічна'; light = 'Світла' }
$powershellExe = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
$plannerLauncher = Join-Path (Split-Path $PSScriptRoot -Parent) 'Run.ps1'
$plannerScriptPaths = @($PSCommandPath)
if ([IO.File]::Exists($plannerLauncher)) {
    $plannerScriptPaths += $plannerLauncher
    $relaunchArguments = '-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "' + $plannerLauncher + '"'
} else {
    $plannerLauncher = $PSCommandPath
    $relaunchArguments = '-NoProfile -STA -WindowStyle Hidden -ExecutionPolicy Bypass -File "' + $PSCommandPath + '"'
}
$script:desktopFolder = [Environment]::GetFolderPath('Desktop')
$script:shortcutFolders = if ($Verify) { @() } else {
    @($script:desktopFolder, (Join-Path $env:APPDATA 'Microsoft\Internet Explorer\Quick Launch\User Pinned\TaskBar'), [Environment]::GetFolderPath('Programs'))
}
$legacyTasks = @(
    @{ Id = 'call-0900'; Text = '09:00 · Спланувати день' }
    @{ Id = 'food'; Text = 'Вийти на прогулянку' }
    @{ Id = 'contact-call'; Text = 'Подзвонити колезі' }
    @{ Id = 'call-1400'; Text = '14:00 · Зосередитися на головному' }
    @{ Id = 'github-project'; Text = 'Попрацювати над власним проєктом' }
    @{ Id = 'friend-2000'; Text = '20:00 · Відпочити та підбити підсумки' }
)
$script:plannerClock = { [DateTimeOffset]::Now }
function Get-PlannerNow { & $script:plannerClock }
try {
    $script:planner = Open-PlannerStore -Root $dataRoot -Now (Get-PlannerNow) -LegacyTasks $legacyTasks
} catch {
    if ($Verify) { throw }
    Write-PlannerLog ('Не вдалося відкрити дані планера: ' + (Format-PlannerError $_))
    [void][Windows.MessageBox]::Show("Не вдалося відкрити дані планера. Файли збережено для відновлення.`n`n$dataRoot`n`n$($_.Exception.Message)", 'Lofi custom planner', 'OK', 'Error')
    $instanceMutex.ReleaseMutex(); $instanceMutex.Dispose()
    exit 1
}
function Read-Preferences {
    $prefs = @{ Theme='Dark'; Accent='#EC4899'; LightCanvas='#F7F5FA'; DarkCanvas='#1D1B25'; Rounded=$true; Topmost=$true; BackgroundImage=$null; BackgroundBlur=0; CarryoverCollapsed=$false; AppIcon='planner' }
    if (-not [IO.File]::Exists($settingsPath)) { return $prefs }
    try {
        $loaded = Get-Content -LiteralPath $settingsPath -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($key in @('Accent','LightCanvas','DarkCanvas')) { if ($loaded.$key -match '^#[0-9A-Fa-f]{6}$') { $prefs[$key] = [string]$loaded.$key } }
        if ($loaded.Theme -in @('Light','Dark')) { $prefs.Theme = [string]$loaded.Theme }
        foreach ($key in @('Rounded','Topmost','CarryoverCollapsed')) { if ($loaded.$key -is [bool]) { $prefs[$key] = $loaded.$key } }
        foreach ($key in @('WindowLeft','WindowTop')) {
            if ($null -ne $loaded.$key -and $loaded.$key -is [ValueType]) {
                $number = [double]$loaded.$key
                if (-not [double]::IsNaN($number) -and -not [double]::IsInfinity($number)) { $prefs[$key] = $number }
            }
        }
        if ($loaded.BackgroundImage -is [string] -and $loaded.BackgroundImage -cmatch '^[a-f0-9]{32}\.(png|jpg)$') { $prefs.BackgroundImage = $loaded.BackgroundImage }
        if ($loaded.AppIcon -is [string] -and ($plannerIconPresets.Contains($loaded.AppIcon) -or $loaded.AppIcon -cmatch '^[a-f0-9]{32}\.ico$')) { $prefs.AppIcon = $loaded.AppIcon }
        if ($loaded.BackgroundBlur -is [int] -and $loaded.BackgroundBlur -ge 0 -and $loaded.BackgroundBlur -le 100) { $prefs.BackgroundBlur = $loaded.BackgroundBlur }
    } catch {}
    $prefs
}
$script:prefs = Read-Preferences
$backgroundRoot = Join-Path $dataRoot 'backgrounds'
# The section for saved projects and events. Its name is set here only, so renaming it is a one-line change.
$findingsName = 'Знахідки'
Import-Module (Join-Path $PSScriptRoot 'FindingsStore.psm1') -ErrorAction Stop
[xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
 Title="Lofi custom planner" Width="430" Height="540" MinWidth="340" MinHeight="420"
 WindowStyle="None" AllowsTransparency="True" Background="Transparent" ResizeMode="NoResize" FontFamily="Segoe UI" WindowStartupLocation="Manual">
 <Window.Resources>
  <SolidColorBrush x:Key="Accent" Color="#EC4899"/><SolidColorBrush x:Key="Tick" Color="White"/>
  <SolidColorBrush x:Key="Carried" Color="#F5A524"/><SolidColorBrush x:Key="CarriedTick" Color="#1D1B25"/>
  <SolidColorBrush x:Key="Canvas" Color="#1D1B25"/><SolidColorBrush x:Key="Ink" Color="#F6F3FA"/>
  <SolidColorBrush x:Key="Muted" Color="#ABA5BA"/><SolidColorBrush x:Key="Line" Color="#46404F"/>
  <SolidColorBrush x:Key="Soft" Color="#292532"/>
  <SolidColorBrush x:Key="UtilitySurface" Color="#24212D"/>
  <SolidColorBrush x:Key="BlockSurface" Color="#A5181620"/>
  <SolidColorBrush x:Key="BlockOutline" Color="#46EC4899"/>
  <SolidColorBrush x:Key="DragSurface" Color="#D51B1821"/>
  <SolidColorBrush x:Key="DragOutline" Color="#A8EC4899"/>
  <SolidColorBrush x:Key="OnAccent" Color="#141016"/>
  <SolidColorBrush x:Key="PriorityUrgent" Color="#FFA6AD"/>
  <SolidColorBrush x:Key="PriorityHigh" Color="#FFC390"/>
  <SolidColorBrush x:Key="PriorityMedium" Color="#DEC1FC"/>
  <SolidColorBrush x:Key="PriorityLow" Color="#B8D5C6"/>
  <!-- Lucide 0.468.0 paths, converted to WPF. See THIRD_PARTY_NOTICES.md. -->
  <StreamGeometry x:Key="IconSettings">M 12.22 2 h -.44 a 2 2 0 0 0 -2 2 v .18 a 2 2 0 0 1 -1 1.73 l -.43 .25 a 2 2 0 0 1 -2 0 l -.15 -.08 a 2 2 0 0 0 -2.73 .73 l -.22 .38 a 2 2 0 0 0 .73 2.73 l .15 .1 a 2 2 0 0 1 1 1.72 v .51 a 2 2 0 0 1 -1 1.74 l -.15 .09 a 2 2 0 0 0 -.73 2.73 l .22 .38 a 2 2 0 0 0 2.73 .73 l .15 -.08 a 2 2 0 0 1 2 0 l .43 .25 a 2 2 0 0 1 1 1.73 V 20 a 2 2 0 0 0 2 2 h .44 a 2 2 0 0 0 2 -2 v -.18 a 2 2 0 0 1 1 -1.73 l .43 -.25 a 2 2 0 0 1 2 0 l .15 .08 a 2 2 0 0 0 2.73 -.73 l .22 -.39 a 2 2 0 0 0 -.73 -2.73 l -.15 -.08 a 2 2 0 0 1 -1 -1.74 v -.5 a 2 2 0 0 1 1 -1.74 l .15 -.09 a 2 2 0 0 0 .73 -2.73 l -.22 -.38 a 2 2 0 0 0 -2.73 -.73 l -.15 .08 a 2 2 0 0 1 -2 0 l -.43 -.25 a 2 2 0 0 1 -1 -1.73 V 4 a 2 2 0 0 0 -2 -2 z M 9 12 A 3 3 0 1 1 15 12 A 3 3 0 1 1 9 12 Z</StreamGeometry>
  <StreamGeometry x:Key="IconPin">M 12 17 v 5 M 9 10.76 a 2 2 0 0 1 -1.11 1.79 l -1.78 .9 A 2 2 0 0 0 5 15.24 V 16 a 1 1 0 0 0 1 1 h 12 a 1 1 0 0 0 1 -1 v -.76 a 2 2 0 0 0 -1.11 -1.79 l -1.78 -.9 A 2 2 0 0 1 15 10.76 V 7 a 1 1 0 0 1 1 -1 2 2 0 0 0 0 -4 H 8 a 2 2 0 0 0 0 4 1 1 0 0 1 1 1 z</StreamGeometry>
  <StreamGeometry x:Key="IconPinOff">M 12 17 v 5 M 15 9.34 V 7 a 1 1 0 0 1 1 -1 2 2 0 0 0 0 -4 H 7.89 M 2 2 l 20 20 M 9 9 v 1.76 a 2 2 0 0 1 -1.11 1.79 l -1.78 .9 A 2 2 0 0 0 5 15.24 V 16 a 1 1 0 0 0 1 1 h 11</StreamGeometry>
  <StreamGeometry x:Key="IconCalendarDays">M 8 2 v 4 M 16 2 v 4 M 5 4 H 19 A 2 2 0 0 1 21 6 V 20 A 2 2 0 0 1 19 22 H 5 A 2 2 0 0 1 3 20 V 6 A 2 2 0 0 1 5 4 Z M 3 10 h 18 M 8 14 h .01 M 12 14 h .01 M 16 14 h .01 M 8 18 h .01 M 12 18 h .01 M 16 18 h .01</StreamGeometry>
  <StreamGeometry x:Key="IconSun">M 8 12 A 4 4 0 1 1 16 12 A 4 4 0 1 1 8 12 Z M 12 2 v 2 M 12 20 v 2 M 4.93 4.93 l 1.41 1.41 M 17.66 17.66 l 1.41 1.41 M 2 12 h 2 M 20 12 h 2 M 6.34 17.66 l -1.41 1.41 M 19.07 4.93 l -1.41 1.41</StreamGeometry>
  <StreamGeometry x:Key="IconMoon">M 12 3 a 6 6 0 0 0 9 9 9 9 0 1 1 -9 -9 Z</StreamGeometry>
  <StreamGeometry x:Key="IconDownload">M 21 15 v 4 a 2 2 0 0 1 -2 2 H 5 a 2 2 0 0 1 -2 -2 v -4 M 7 10 L 12 15 17 10 M 12 15 L 12 3</StreamGeometry>
  <StreamGeometry x:Key="IconPlus">M 5 12 h 14 M 12 5 v 14</StreamGeometry>
  <StreamGeometry x:Key="IconMinus">M 5 12 h 14</StreamGeometry>
  <StreamGeometry x:Key="IconX">M 18 6 6 18 M 6 6 l 12 12</StreamGeometry>
  <StreamGeometry x:Key="IconArrowLeft">M 12 19 l -7 -7 7 -7 M 19 12 H 5</StreamGeometry>
  <StreamGeometry x:Key="IconTrash2">M 3 6 h 18 M 19 6 v 14 c 0 1 -1 2 -2 2 H 7 c -1 0 -2 -1 -2 -2 V 6 M 8 6 V 4 c 0 -1 1 -2 2 -2 h 4 c 1 0 2 1 2 2 v 2 M 10 11 L 10 17 M 14 11 L 14 17</StreamGeometry>
  <StreamGeometry x:Key="IconPencil">M 16 4 l 4 4 M 3 21 l 1 -5 L 17 3 a 2.83 2.83 0 0 1 4 4 L 8 20 Z</StreamGeometry>
  <StreamGeometry x:Key="IconChevronDown">M 6 9 l 6 6 6 -6</StreamGeometry>
  <StreamGeometry x:Key="IconChevronRight">M 9 18 l 6 -6 -6 -6</StreamGeometry>
  <StreamGeometry x:Key="IconCheck">M 20 6 9 17 l -5 -5</StreamGeometry>
  <StreamGeometry x:Key="IconBookmark">M 19 21 l -7 -4 -7 4 V 5 a 2 2 0 0 1 2 -2 h 10 a 2 2 0 0 1 2 2 v 16 z</StreamGeometry>
  <StreamGeometry x:Key="IconExternalLink">M 15 3 h 6 v 6 M 10 14 L 21 3 M 18 13 v 6 a 2 2 0 0 1 -2 2 H 5 a 2 2 0 0 1 -2 -2 V 8 a 2 2 0 0 1 2 -2 h 6</StreamGeometry>
  <DataTemplate x:Key="IconGlyph">
   <Viewbox Width="17" Height="17" Focusable="False" IsHitTestVisible="False">
    <Canvas Width="24" Height="24">
     <Path Data="{Binding}" Stroke="{Binding Foreground, RelativeSource={RelativeSource AncestorType=ButtonBase}}" StrokeThickness="2" StrokeStartLineCap="Round" StrokeEndLineCap="Round" StrokeLineJoin="Round"/>
    </Canvas>
   </Viewbox>
  </DataTemplate>
  <ControlTemplate x:Key="ButtonChrome" TargetType="ButtonBase">
   <Border x:Name="B" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="9">
    <Grid>
     <Border x:Name="Feedback" Background="{TemplateBinding Foreground}" Opacity="0" CornerRadius="8" IsHitTestVisible="False"/>
     <ContentPresenter Margin="{TemplateBinding Padding}" HorizontalAlignment="{TemplateBinding HorizontalContentAlignment}" VerticalAlignment="Center"/>
    </Grid>
   </Border>
   <ControlTemplate.Triggers>
    <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Feedback" Property="Opacity" Value="0.10"/></Trigger>
    <Trigger Property="IsPressed" Value="True"><Setter TargetName="Feedback" Property="Opacity" Value="0.18"/></Trigger>
    <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{Binding Foreground, RelativeSource={RelativeSource TemplatedParent}}"/><Setter TargetName="B" Property="BorderThickness" Value="1"/></Trigger>
    <Trigger Property="IsEnabled" Value="False"><Setter TargetName="B" Property="Opacity" Value="0.55"/></Trigger>
   </ControlTemplate.Triggers>
  </ControlTemplate>
  <Style TargetType="Button">
   <Setter Property="Foreground" Value="{DynamicResource Ink}"/><Setter Property="Background" Value="Transparent"/>
   <Setter Property="BorderBrush" Value="{DynamicResource Line}"/><Setter Property="BorderThickness" Value="1"/><Setter Property="Padding" Value="9,6"/>
   <Setter Property="HorizontalContentAlignment" Value="Center"/>
   <Setter Property="Cursor" Value="Hand"/><Setter Property="FontSize" Value="14"/>
   <Setter Property="Template" Value="{StaticResource ButtonChrome}"/>
  </Style>
  <Style x:Key="IconButton" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
   <Setter Property="Width" Value="33"/><Setter Property="Height" Value="33"/><Setter Property="Padding" Value="0"/>
   <Setter Property="BorderBrush" Value="Transparent"/><Setter Property="ContentTemplate" Value="{StaticResource IconGlyph}"/>
  </Style>
  <Style x:Key="TaskDragGrip" TargetType="Thumb">
   <Setter Property="Width" Value="24"/><Setter Property="MinHeight" Value="28"/>
   <Setter Property="Foreground" Value="{DynamicResource Muted}"/><Setter Property="Cursor" Value="{DynamicResource TaskGrabCursor}"/>
   <Setter Property="Focusable" Value="True"/><Setter Property="IsTabStop" Value="False"/>
   <Setter Property="Template"><Setter.Value>
    <ControlTemplate TargetType="Thumb">
     <Border x:Name="Grip" Background="Transparent" CornerRadius="5">
      <TextBlock Text="⠿" FontFamily="Segoe UI Symbol" FontSize="16" Foreground="{TemplateBinding Foreground}" HorizontalAlignment="Center" VerticalAlignment="Center"/>
     </Border>
     <ControlTemplate.Triggers>
      <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Grip" Property="Background" Value="{DynamicResource Soft}"/></Trigger>
      <Trigger Property="IsDragging" Value="True"><Setter Property="Foreground" Value="{DynamicResource Accent}"/></Trigger>
     </ControlTemplate.Triggers>
    </ControlTemplate>
   </Setter.Value></Setter>
  </Style>
  <Style x:Key="PrimaryButton" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
   <Setter Property="Foreground" Value="{DynamicResource OnAccent}"/><Setter Property="Background" Value="{DynamicResource Accent}"/>
   <Setter Property="BorderBrush" Value="{DynamicResource OnAccent}"/><Setter Property="FontWeight" Value="SemiBold"/>
   <Setter Property="Padding" Value="11,6"/>
  </Style>
  <Style x:Key="PinButton" TargetType="ToggleButton">
   <Setter Property="Width" Value="33"/><Setter Property="Height" Value="33"/>
   <Setter Property="Cursor" Value="Hand"/><Setter Property="HorizontalContentAlignment" Value="Center"/>
   <Setter Property="Foreground" Value="{DynamicResource Ink}"/><Setter Property="Background" Value="Transparent"/>
   <Setter Property="BorderBrush" Value="Transparent"/><Setter Property="BorderThickness" Value="1"/>
   <Setter Property="Content" Value="{StaticResource IconPinOff}"/><Setter Property="ContentTemplate" Value="{StaticResource IconGlyph}"/>
   <Setter Property="ToolTip" Value="Закріпити поверх інших вікон"/><Setter Property="Template" Value="{StaticResource ButtonChrome}"/>
   <Style.Triggers>
    <Trigger Property="IsChecked" Value="True">
     <Setter Property="Content" Value="{StaticResource IconPin}"/><Setter Property="Foreground" Value="{DynamicResource OnAccent}"/>
     <Setter Property="Background" Value="{DynamicResource Accent}"/><Setter Property="BorderBrush" Value="{DynamicResource OnAccent}"/>
     <Setter Property="ToolTip" Value="Вимкнути режим поверх інших вікон"/>
    </Trigger>
   </Style.Triggers>
  </Style>
  <Style x:Key="SegmentButton" TargetType="ToggleButton">
   <Setter Property="Foreground" Value="{DynamicResource Ink}"/><Setter Property="Background" Value="Transparent"/>
   <Setter Property="BorderBrush" Value="{DynamicResource Line}"/><Setter Property="BorderThickness" Value="1"/>
   <Setter Property="Padding" Value="12,5"/><Setter Property="FontSize" Value="13"/><Setter Property="Cursor" Value="Hand"/>
   <Setter Property="HorizontalContentAlignment" Value="Center"/><Setter Property="Template" Value="{StaticResource ButtonChrome}"/>
   <Style.Triggers>
    <Trigger Property="IsChecked" Value="True">
     <Setter Property="Foreground" Value="{DynamicResource OnAccent}"/><Setter Property="Background" Value="{DynamicResource Accent}"/>
     <Setter Property="BorderBrush" Value="{DynamicResource OnAccent}"/><Setter Property="FontWeight" Value="SemiBold"/>
    </Trigger>
   </Style.Triggers>
  </Style>
  <Style x:Key="FieldBox" TargetType="TextBox">
   <Setter Property="Foreground" Value="{DynamicResource Ink}"/><Setter Property="Background" Value="{DynamicResource Soft}"/>
   <Setter Property="BorderBrush" Value="{DynamicResource Line}"/><Setter Property="BorderThickness" Value="1"/>
   <Setter Property="CaretBrush" Value="{DynamicResource Accent}"/><Setter Property="SelectionBrush" Value="{DynamicResource Accent}"/>
   <Setter Property="Padding" Value="5,4"/><Setter Property="FontSize" Value="13"/><Setter Property="Margin" Value="0,0,0,10"/>
   <Setter Property="Template"><Setter.Value>
    <ControlTemplate TargetType="TextBox">
     <Border x:Name="Field" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="8">
      <ScrollViewer x:Name="PART_ContentHost" Margin="{TemplateBinding Padding}" Focusable="False" HorizontalScrollBarVisibility="Hidden" VerticalScrollBarVisibility="Auto"/>
     </Border>
     <ControlTemplate.Triggers>
      <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="Field" Property="BorderBrush" Value="{DynamicResource Accent}"/></Trigger>
     </ControlTemplate.Triggers>
    </ControlTemplate>
   </Setter.Value></Setter>
  </Style>
  <Style x:Key="FieldLabel" TargetType="TextBlock">
   <Setter Property="Foreground" Value="{DynamicResource Muted}"/><Setter Property="FontSize" Value="11"/><Setter Property="Margin" Value="2,0,0,4"/>
  </Style>
  <!-- Background is the checked fill and BorderBrush the tick, so earlier-day tasks can swap both to the carryover colours. -->
  <Style TargetType="CheckBox">
   <Setter Property="Foreground" Value="{DynamicResource Ink}"/><Setter Property="FontSize" Value="14"/>
   <Setter Property="Background" Value="{DynamicResource Accent}"/><Setter Property="BorderBrush" Value="{DynamicResource Tick}"/>
   <Setter Property="Margin" Value="0,7,0,7"/><Setter Property="Cursor" Value="Hand"/>
   <Setter Property="HorizontalContentAlignment" Value="Stretch"/>
   <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="CheckBox">
    <Grid><Grid.ColumnDefinitions><ColumnDefinition Width="26"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
     <Border x:Name="Box" Width="17" Height="17" CornerRadius="4" BorderThickness="1.5" BorderBrush="{DynamicResource Line}" Background="Transparent" HorizontalAlignment="Left" VerticalAlignment="Top" Margin="0,2,0,0">
      <Path x:Name="Mark" Data="{StaticResource IconCheck}" Stroke="{TemplateBinding BorderBrush}" StrokeThickness="2" StrokeStartLineCap="Round" StrokeEndLineCap="Round" StrokeLineJoin="Round" Width="11" Height="9" Stretch="Uniform" Visibility="Collapsed"/>
     </Border>
     <ContentPresenter x:Name="Words" Grid.Column="1" HorizontalAlignment="Stretch" VerticalAlignment="Top"/>
    </Grid>
    <ControlTemplate.Triggers>
     <Trigger Property="IsChecked" Value="True"><Setter TargetName="Box" Property="Background" Value="{Binding Background, RelativeSource={RelativeSource TemplatedParent}}"/><Setter TargetName="Box" Property="BorderBrush" Value="{Binding Background, RelativeSource={RelativeSource TemplatedParent}}"/><Setter TargetName="Mark" Property="Visibility" Value="Visible"/><Setter TargetName="Words" Property="Opacity" Value="0.55"/></Trigger>
     <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Box" Property="BorderBrush" Value="{Binding Background, RelativeSource={RelativeSource TemplatedParent}}"/></Trigger>
     <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="Box" Property="BorderBrush" Value="{Binding Background, RelativeSource={RelativeSource TemplatedParent}}"/><Setter TargetName="Box" Property="BorderThickness" Value="2.5"/></Trigger>
    </ControlTemplate.Triggers>
   </ControlTemplate></Setter.Value></Setter>
  </Style>
  <ControlTemplate x:Key="ScrollbarPage" TargetType="RepeatButton">
   <Border Background="Transparent"/>
  </ControlTemplate>
  <ControlTemplate x:Key="ThinVerticalScrollbar" TargetType="ScrollBar">
   <Grid Background="Transparent">
    <Border Width="2" Margin="0,1" Background="{DynamicResource Line}" CornerRadius="1" Opacity="0.55" IsHitTestVisible="False"/>
    <Track x:Name="PART_Track" Orientation="Vertical" IsDirectionReversed="True"
     Minimum="{TemplateBinding Minimum}" Maximum="{TemplateBinding Maximum}"
     Value="{TemplateBinding Value}" ViewportSize="{TemplateBinding ViewportSize}">
     <Track.DecreaseRepeatButton>
      <RepeatButton Focusable="False" Command="{x:Static ScrollBar.PageUpCommand}" Template="{StaticResource ScrollbarPage}"/>
     </Track.DecreaseRepeatButton>
     <Track.Thumb>
      <Thumb MinHeight="18" Focusable="False">
       <Thumb.Template>
        <ControlTemplate TargetType="Thumb">
         <Border Background="Transparent">
          <Border x:Name="Handle" Margin="1,1" Background="{DynamicResource Canvas}"
           BorderBrush="{DynamicResource Muted}" BorderThickness="1" CornerRadius="3"/>
         </Border>
         <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Handle" Property="BorderBrush" Value="{DynamicResource Ink}"/></Trigger>
          <Trigger Property="IsDragging" Value="True"><Setter TargetName="Handle" Property="BorderBrush" Value="{DynamicResource Ink}"/></Trigger>
         </ControlTemplate.Triggers>
        </ControlTemplate>
       </Thumb.Template>
      </Thumb>
     </Track.Thumb>
     <Track.IncreaseRepeatButton>
      <RepeatButton Focusable="False" Command="{x:Static ScrollBar.PageDownCommand}" Template="{StaticResource ScrollbarPage}"/>
     </Track.IncreaseRepeatButton>
    </Track>
   </Grid>
  </ControlTemplate>
  <Style TargetType="ScrollBar">
   <Style.Triggers>
    <Trigger Property="Orientation" Value="Vertical">
     <Setter Property="MinWidth" Value="0"/>
     <Setter Property="Width" Value="9"/>
     <Setter Property="Template" Value="{StaticResource ThinVerticalScrollbar}"/>
    </Trigger>
   </Style.Triggers>
  </Style>
 </Window.Resources>
 <Grid x:Name="Root" Margin="5">
  <Border x:Name="Glass" CornerRadius="22" BorderThickness="1" Padding="3">
   <Border.Effect><DropShadowEffect Color="#EC4899" BlurRadius="10" ShadowDepth="0" Opacity="0.10"/></Border.Effect>
   <Border x:Name="Paper" CornerRadius="18" Background="{DynamicResource Canvas}">
    <Grid>
     <Grid.RowDefinitions><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
     <Grid x:Name="BackgroundLayer" Grid.RowSpan="2" IsHitTestVisible="False" Visibility="Collapsed" ClipToBounds="True">
      <Image x:Name="BackgroundPhoto" Stretch="UniformToFill" RenderOptions.BitmapScalingMode="HighQuality"/>
      <Border Background="{DynamicResource Canvas}" Opacity="0.76"/>
     </Grid>
    <Grid Margin="18,15,18,9">
     <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
     <Grid x:Name="DragHeader" Background="Transparent" Margin="0,0,0,12">
      <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/><ColumnDefinition Width="Auto"/><ColumnDefinition Width="Auto"/><ColumnDefinition Width="Auto"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
      <Grid Background="Transparent" ToolTip="Потягни за заголовок, щоб перемістити вікно">
       <Thumb x:Name="MoveHandle" Cursor="SizeAll"><Thumb.Template><ControlTemplate TargetType="Thumb"><Border Background="Transparent"/></ControlTemplate></Thumb.Template></Thumb>
       <StackPanel VerticalAlignment="Center" IsHitTestVisible="False" Margin="0,0,4,0"><TextBlock Text="МІЙ ПЛАН" Foreground="{DynamicResource Muted}" FontSize="10" FontWeight="SemiBold"/><TextBlock x:Name="DayLabel" Text="Сьогодні" Foreground="{DynamicResource Ink}" FontSize="22" FontWeight="SemiBold" TextTrimming="CharacterEllipsis" Margin="0,2,0,0"/></StackPanel>
      </Grid>
      <Button x:Name="FindingsButton" Grid.Column="1" Style="{StaticResource IconButton}" Content="{StaticResource IconBookmark}"/>
      <Button x:Name="CalendarButton" Grid.Column="2" Style="{StaticResource IconButton}" Content="{StaticResource IconCalendarDays}" ToolTip="Календар" AutomationProperties.Name="Календар"/>
      <Button x:Name="ThemeButton" Grid.Column="3" Style="{StaticResource IconButton}" Content="{StaticResource IconSun}" ToolTip="Світла / темна тема" AutomationProperties.Name="Перемкнути тему"/>
      <Button x:Name="MinimizeButton" Grid.Column="4" Style="{StaticResource IconButton}" Content="{StaticResource IconMinus}" Width="27" ToolTip="Згорнути" AutomationProperties.Name="Згорнути вікно"/>
      <Button x:Name="CloseButton" Grid.Column="5" Style="{StaticResource IconButton}" Content="{StaticResource IconX}" Width="27" ToolTip="Закрити" AutomationProperties.Name="Закрити вікно"/>
     </Grid>
     <Grid x:Name="DayToolbar" Grid.Row="1" Margin="0,0,0,8">
       <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/><ColumnDefinition Width="Auto"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
      <TextBlock x:Name="DateLabel" Text="Сьогодні" Foreground="{DynamicResource Muted}" FontSize="12" VerticalAlignment="Center" TextTrimming="CharacterEllipsis" Margin="0,0,5,0"/>
      <Button x:Name="TodayButton" HorizontalAlignment="Left" Visibility="Collapsed" Padding="8,5" AutomationProperties.Name="До сьогоднішнього планера">
       <StackPanel Orientation="Horizontal">
        <ContentControl Content="{StaticResource IconArrowLeft}" ContentTemplate="{StaticResource IconGlyph}" Margin="0,0,4,0" Focusable="False"/>
        <TextBlock Text="Сьогодні" VerticalAlignment="Center" FontSize="12"/>
       </StackPanel>
      </Button>
      <StackPanel Grid.Column="1" Orientation="Horizontal" Margin="0,0,6,0" VerticalAlignment="Center">
       <TextBlock x:Name="TaskCount" Foreground="{DynamicResource Muted}" FontSize="12" VerticalAlignment="Center"/>
       <Button x:Name="BackToCalendar" Style="{StaticResource IconButton}" Content="{StaticResource IconArrowLeft}" ToolTip="До календаря" AutomationProperties.Name="До календаря" Visibility="Collapsed"/>
       <Button x:Name="JournalButton" Style="{StaticResource IconButton}" Content="{StaticResource IconDownload}" ToolTip="Завантажити історію задач (JSONL)" AutomationProperties.Name="Завантажити історію задач" Visibility="Collapsed"/>
      </StackPanel>
      <Button x:Name="CheckTasksButton" Grid.Column="2" Content="Перевірити задачі" FontSize="12" Margin="0,0,6,0" MinHeight="34" ToolTip="Запросити пропозиції від агента Orca"/>
      <Button x:Name="AddButton" Grid.Column="3" Style="{StaticResource PrimaryButton}" MinHeight="34" ToolTip="Додати до сьогоднішнього планера" AutomationProperties.Name="Додати задачу, нотатку або блок">
       <StackPanel Orientation="Horizontal">
        <ContentControl Content="{StaticResource IconPlus}" ContentTemplate="{StaticResource IconGlyph}" Margin="0,0,6,0" Focusable="False"/>
        <TextBlock Text="Додати" VerticalAlignment="Center"/>
       </StackPanel>
      </Button>
      <Popup x:Name="AddMenu" PlacementTarget="{Binding ElementName=AddButton}" Placement="Bottom" StaysOpen="False" AllowsTransparency="True">
       <Border Background="{DynamicResource UtilitySurface}" BorderBrush="{DynamicResource Line}" BorderThickness="1" CornerRadius="10" Padding="6" MinWidth="108">
        <StackPanel><Button x:Name="AddTaskType" Content="Задача" Margin="0,0,0,3"/><Button x:Name="AddNoteType" Content="Нотатка" Margin="0,0,0,3"/><Button x:Name="AddBlockType" Content="Блок"/></StackPanel>
       </Border>
      </Popup>
     </Grid>
     <ScrollViewer x:Name="TaskScroll" Grid.Row="2" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled" Padding="0,0,7,0">
      <StackPanel x:Name="Tasks"><StackPanel.LayoutTransform><ScaleTransform x:Name="TaskScale" ScaleX="1" ScaleY="1"/></StackPanel.LayoutTransform>
       <TextBlock x:Name="EmptyDay" Text="Планер поки порожній. Натисни +, щоб почати." Foreground="{DynamicResource Muted}" FontSize="14" TextWrapping="Wrap" Margin="0,10"/>
       <StackPanel x:Name="CarryoverSection" Visibility="Collapsed" Margin="0,0,0,10">
        <Button x:Name="CarryoverToggle" BorderThickness="0" Padding="2,4" HorizontalContentAlignment="Stretch" Margin="0,0,0,2">
         <DockPanel>
          <ContentControl x:Name="CarryoverGlyph" Content="{StaticResource IconChevronDown}" ContentTemplate="{StaticResource IconGlyph}" Focusable="False" Margin="0,0,4,0"/>
          <TextBlock x:Name="CarryoverCount" DockPanel.Dock="Right" Foreground="{DynamicResource Muted}" FontSize="11" VerticalAlignment="Center"/>
          <TextBlock Text="З МИНУЛИХ ДНІВ" Foreground="{DynamicResource Accent}" FontSize="10" FontWeight="SemiBold" VerticalAlignment="Center"/>
         </DockPanel>
        </Button>
        <StackPanel x:Name="CarryoverList"/>
       </StackPanel>
       <TextBlock x:Name="TodayHeader" Text="СЬОГОДНІ" Visibility="Collapsed" Foreground="{DynamicResource Accent}" FontSize="10" FontWeight="SemiBold" Margin="2,0,0,6"/>
       <TextBlock x:Name="TodayEmpty" Text="Нових задач на сьогодні ще немає. Натисни +, щоб додати." Visibility="Collapsed" Foreground="{DynamicResource Muted}" FontSize="12" TextWrapping="Wrap" Margin="2,0,0,6"/>
       <StackPanel x:Name="TaskList"/>
       <StackPanel x:Name="BlockList"/>
       <StackPanel x:Name="NotesSection" Visibility="Collapsed" Margin="0,12,0,0">
        <TextBlock Text="НОТАТКИ" Foreground="{DynamicResource Accent}" FontSize="10" FontWeight="SemiBold" Margin="0,0,0,6"/>
        <StackPanel x:Name="NotesList"/>
       </StackPanel>
       <StackPanel x:Name="FindingsHomeSection" Visibility="Collapsed" Margin="0,12,0,0">
        <Button x:Name="FindingsHomeHeader" BorderThickness="0" Padding="2,4" HorizontalContentAlignment="Stretch" Margin="0,0,0,2">
         <DockPanel>
          <ContentControl DockPanel.Dock="Right" Content="{StaticResource IconChevronRight}" ContentTemplate="{StaticResource IconGlyph}" Focusable="False"/>
          <TextBlock x:Name="FindingsHomeTitle" Foreground="{DynamicResource Accent}" FontSize="10" FontWeight="SemiBold" VerticalAlignment="Center"/>
         </DockPanel>
        </Button>
        <StackPanel x:Name="FindingsHomeList"/>
       </StackPanel>
      </StackPanel>
     </ScrollViewer>
     <ScrollViewer x:Name="FindingsPanel" Grid.Row="2" Visibility="Collapsed" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled" Padding="0,0,7,0">
      <StackPanel>
       <TextBlock x:Name="FindingsEmpty" Foreground="{DynamicResource Muted}" FontSize="13" TextWrapping="Wrap" Margin="0,6,0,0"/>
       <StackPanel x:Name="FindingsList"/>
      </StackPanel>
     </ScrollViewer>
     <Grid x:Name="FindingEditorPanel" Grid.Row="2" Visibility="Collapsed">
      <Grid.RowDefinitions><RowDefinition Height="*"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
      <ScrollViewer x:Name="FindingEditorScroll" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled" Padding="0,0,7,0">
       <StackPanel>
        <TextBlock x:Name="FindingEditorTitle" FontSize="18" FontWeight="SemiBold" Foreground="{DynamicResource Ink}" Margin="0,0,0,10"/>
        <StackPanel Orientation="Horizontal" Margin="0,0,0,10">
         <ToggleButton x:Name="FindingKindProject" Style="{StaticResource SegmentButton}" Content="Проєкт" Margin="0,0,6,0"/>
         <ToggleButton x:Name="FindingKindEvent" Style="{StaticResource SegmentButton}" Content="Подія"/>
        </StackPanel>
        <DockPanel Margin="0,0,0,10">
         <Border x:Name="FindingImageFrame" DockPanel.Dock="Left" Width="52" Height="52" CornerRadius="12" Margin="0,0,10,0" ClipToBounds="True"/>
         <StackPanel VerticalAlignment="Center">
          <TextBlock Text="Іконка або картинка" Style="{StaticResource FieldLabel}"/>
          <WrapPanel>
           <Button x:Name="FindingImageChoose" Content="Вибрати файл…" FontSize="12" Margin="0,0,6,4" ToolTip="PNG, JPG, ICO або GIF до 10 МБ. Планер збереже свою копію"/>
           <Button x:Name="FindingImageRemove" Content="Прибрати" FontSize="12" Margin="0,0,0,4" AutomationProperties.Name="Прибрати картинку"/>
          </WrapPanel>
         </StackPanel>
        </DockPanel>
        <TextBlock Text="Назва" Style="{StaticResource FieldLabel}"/>
        <TextBox x:Name="FindingTitleInput" Style="{StaticResource FieldBox}" MaxLength="120" AutomationProperties.Name="Назва"/>
        <TextBlock Text="Коротко" Style="{StaticResource FieldLabel}"/>
        <TextBox x:Name="FindingSummaryInput" Style="{StaticResource FieldBox}" MaxLength="300" AcceptsReturn="True" TextWrapping="Wrap" MinHeight="58" MaxHeight="96" AutomationProperties.Name="Коротка інформація"/>
        <TextBlock Text="Посилання" Style="{StaticResource FieldLabel}"/>
        <TextBox x:Name="FindingUrlInput" Style="{StaticResource FieldBox}" MaxLength="2000" AutomationProperties.Name="Посилання" ToolTip="Наприклад, https://github.com/…"/>
        <StackPanel x:Name="FindingDateRow">
         <TextBlock Text="Дата події (необов'язково), ДД.ММ.РРРР" Style="{StaticResource FieldLabel}"/>
         <DockPanel>
          <Button x:Name="FindingDatePick" DockPanel.Dock="Right" Style="{StaticResource IconButton}" Content="{StaticResource IconCalendarDays}" Margin="6,0,0,10" ToolTip="Вибрати дату" AutomationProperties.Name="Вибрати дату події"/>
          <TextBox x:Name="FindingDateInput" Style="{StaticResource FieldBox}" MaxLength="10" AutomationProperties.Name="Дата події"/>
         </DockPanel>
         <Popup x:Name="FindingDateMenu" PlacementTarget="{Binding ElementName=FindingDatePick}" Placement="Left" StaysOpen="False" AllowsTransparency="True">
          <Border Background="{DynamicResource UtilitySurface}" BorderBrush="{DynamicResource Line}" BorderThickness="1" CornerRadius="10" Padding="8">
           <Calendar x:Name="FindingDateCalendar" Language="uk-UA" SelectionMode="SingleDate"/>
          </Border>
         </Popup>
        </StackPanel>
        <CheckBox x:Name="FindingPinnedInput"><TextBlock x:Name="FindingPinnedLabel" TextWrapping="Wrap"/></CheckBox>
       </StackPanel>
      </ScrollViewer>
      <TextBlock x:Name="FindingError" Grid.Row="1" Foreground="{DynamicResource Accent}" FontSize="11" TextWrapping="Wrap" Margin="0,5,0,5"/>
      <StackPanel Grid.Row="2" Orientation="Horizontal" HorizontalAlignment="Right">
       <Button x:Name="FindingCancel" Content="Скасувати" Margin="0,0,8,0"/>
       <Button x:Name="FindingSave" Style="{StaticResource PrimaryButton}" Content="Зберегти"/>
      </StackPanel>
     </Grid>
     <Grid x:Name="RecommendationsPanel" Grid.Row="2" Visibility="Collapsed">
      <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
      <DockPanel Margin="0,0,0,7">
       <Button x:Name="RecommendationsRefresh" DockPanel.Dock="Right" Content="Оновити" FontSize="12" Margin="6,0,0,0"/>
       <Button x:Name="RecommendationsBack" DockPanel.Dock="Left" Content="← Сьогодні" FontSize="12" HorizontalAlignment="Left" Margin="0,0,6,0"/>
       <ProgressBar x:Name="RecommendationsProgress" Height="3" VerticalAlignment="Center" IsIndeterminate="True" Visibility="Collapsed" Foreground="{DynamicResource Accent}"/>
      </DockPanel>
      <TextBlock x:Name="RecommendationsNotice" Grid.Row="1" Foreground="{DynamicResource Muted}" TextWrapping="Wrap" Margin="0,0,0,5"/>
      <ScrollViewer Grid.Row="2" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled" Padding="0,0,7,0">
       <StackPanel x:Name="RecommendationsList"/>
      </ScrollViewer>
      <Grid Grid.Row="3" Margin="0,7,0,0">
       <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
       <TextBlock x:Name="RecommendationsCount" Foreground="{DynamicResource Muted}" TextWrapping="Wrap" VerticalAlignment="Center" Margin="0,0,5,0"/>
       <Button x:Name="RecommendationsAdd" Grid.Column="1" Content="Додати на сьогодні" Style="{StaticResource PrimaryButton}" FontSize="12" IsEnabled="False"/>
      </Grid>
     </Grid>
     <Grid x:Name="CalendarPanel" Grid.Row="2" Visibility="Collapsed">
      <Grid.RowDefinitions><RowDefinition Height="*"/><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
      <DockPanel>
       <TextBlock DockPanel.Dock="Top" Text="Минулі дні" Foreground="{DynamicResource Ink}" FontSize="13" FontWeight="SemiBold" Margin="0,0,0,6"/>
       <ScrollViewer x:Name="CalendarScroll" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled" Padding="0,0,3,0">
        <StackPanel>
         <TextBlock x:Name="EmptyCalendar" Text="Архів поки порожній." Foreground="{DynamicResource Muted}" TextWrapping="Wrap" Margin="0,3,0,0"/>
         <UniformGrid x:Name="CalendarCards" Columns="2"/>
        </StackPanel>
       </ScrollViewer>
      </DockPanel>
      <Border Grid.Row="1" Height="1" Margin="0,6" Background="{DynamicResource Line}"/>
      <DockPanel Grid.Row="2">
       <Grid DockPanel.Dock="Top" Margin="0,0,0,6">
        <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
        <TextBlock Text="Майбутні дні" Foreground="{DynamicResource Ink}" FontSize="13" FontWeight="SemiBold" VerticalAlignment="Center"/>
        <Button x:Name="PlanButton" Grid.Column="1" Content="Plan" Padding="9,3" FontSize="12" AutomationProperties.Name="Plan — запланувати майбутній день"/>
        <Popup x:Name="PlanDateMenu" PlacementTarget="{Binding ElementName=PlanButton}" Placement="Left" StaysOpen="False" AllowsTransparency="True">
         <Border Background="{DynamicResource UtilitySurface}" BorderBrush="{DynamicResource Line}" BorderThickness="1" CornerRadius="10" Padding="8">
          <StackPanel>
           <Calendar x:Name="PlanDateCalendar" Language="uk-UA" SelectionMode="SingleDate"/>
           <Button x:Name="OpenPlannedDay" Content="Відкрити план" Style="{StaticResource PrimaryButton}" Margin="0,6,0,0"/>
          </StackPanel>
         </Border>
        </Popup>
       </Grid>
       <ScrollViewer x:Name="FutureCalendarScroll" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled" Padding="0,0,3,0">
        <StackPanel>
         <TextBlock x:Name="EmptyFutureCalendar" Text="Планів наперед ще немає." Foreground="{DynamicResource Muted}" TextWrapping="Wrap" Margin="0,3,0,0"/>
         <UniformGrid x:Name="FutureCalendarCards" Columns="2"/>
        </StackPanel>
       </ScrollViewer>
      </DockPanel>
      <TextBlock x:Name="CalendarTotal" Grid.Row="3" Foreground="{DynamicResource Ink}" FontWeight="SemiBold" Margin="0,7,0,0" TextWrapping="Wrap"/>
     </Grid>
     <Border x:Name="SettingsPanel" Grid.Row="2" Visibility="Collapsed">
      <Grid>
       <Grid.RowDefinitions><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
      <ScrollViewer x:Name="SettingsScroll" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled" Padding="0,0,6,0"><StackPanel>
       <TextBlock Text="Основний колір" Foreground="{DynamicResource Ink}" FontSize="13"/>
       <TextBlock Text="Рамка, галочки, значки та кнопки" Foreground="{DynamicResource Muted}" FontSize="11" Margin="0,3,0,7"/>
       <Button x:Name="AccentButton" HorizontalAlignment="Stretch" Margin="0,0,0,14"><StackPanel Orientation="Horizontal"><Border Width="16" Height="16" CornerRadius="4" Background="{DynamicResource Accent}" Margin="0,0,9,0"/><TextBlock x:Name="AccentValue" Text="#EC4899"/></StackPanel></Button>
       <TextBlock Text="Додатковий колір" Foreground="{DynamicResource Ink}" FontSize="13"/>
       <TextBlock Text="Полотно задач у поточній темі" Foreground="{DynamicResource Muted}" FontSize="11" Margin="0,3,0,7"/>
       <Button x:Name="CanvasButton" HorizontalAlignment="Stretch" Margin="0,0,0,12"><StackPanel Orientation="Horizontal"><Border Width="16" Height="16" CornerRadius="4" Background="{DynamicResource Canvas}" BorderBrush="{DynamicResource Line}" BorderThickness="1" Margin="0,0,9,0"/><TextBlock x:Name="CanvasValue"/></StackPanel></Button>
       <TextBlock Text="Фонова картинка" Foreground="{DynamicResource Ink}" FontSize="13" Margin="0,0,0,7"/>
       <WrapPanel Margin="0,0,0,8">
        <Button x:Name="BackgroundChoose" Content="Вибрати картинку" Margin="0,0,6,4"/>
        <Button x:Name="BackgroundRemove" Content="Прибрати" Margin="0,0,0,4" AutomationProperties.Name="Прибрати фонову картинку"/>
       </WrapPanel>
       <StackPanel x:Name="BlurControls" Visibility="Collapsed" Margin="0,0,0,10">
        <DockPanel><TextBlock x:Name="BlurValue" DockPanel.Dock="Right" Margin="8,0,0,0" Foreground="{DynamicResource Muted}"/><TextBlock Text="Розмиття" Foreground="{DynamicResource Ink}"/></DockPanel>
        <Slider x:Name="BlurSlider" Minimum="0" Maximum="100" TickFrequency="1" IsSnapToTickEnabled="True" SmallChange="1" LargeChange="10" Margin="0,4,0,0" AutomationProperties.Name="Розмиття фонової картинки"/>
       </StackPanel>
       <TextBlock Text="Іконка планера" Foreground="{DynamicResource Ink}" FontSize="13"/>
       <TextBlock Text="Панель задач, Alt+Tab і ярлики планера" Foreground="{DynamicResource Muted}" FontSize="11" Margin="0,3,0,7"/>
       <WrapPanel x:Name="IconChoices" Margin="0,0,0,2"/>
       <WrapPanel Margin="0,0,0,12">
        <Button x:Name="IconChoose" Content="Вибрати свій файл…" Margin="0,0,6,4" ToolTip="Іконка ICO або картинка PNG"/>
        <Button x:Name="IconReset" Content="Скинути на стандартну" Margin="0,0,6,4"/>
        <Button x:Name="IconShortcut" Content="Ярлик на робочий стіл" Margin="0,0,0,4" ToolTip="Ярлик «Lofi Planner» з цією іконкою. Його можна закріпити на панелі задач"/>
       </WrapPanel>
       <CheckBox x:Name="RoundedToggle"><TextBlock Text="Заокруглені кути" TextWrapping="Wrap"/></CheckBox>
       <TextBlock Text="Вимкни для прямих кутів вікна" Foreground="{DynamicResource Muted}" FontSize="11" Margin="26,0,0,12"/>
      </StackPanel></ScrollViewer>
       <Button x:Name="SettingsDone" Grid.Row="1" Content="Готово" HorizontalAlignment="Right" Margin="0,7,0,0" Padding="20,7"/>
      </Grid>
     </Border>
     <Border x:Name="NoteEditorPanel" Grid.Row="2" Visibility="Collapsed">
      <Grid><Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
       <TextBlock x:Name="EditorTitle" FontSize="18" FontWeight="SemiBold" Foreground="{DynamicResource Ink}" Margin="0,0,0,12"/>
       <Border Grid.Row="1" BorderBrush="{DynamicResource Accent}" BorderThickness="1" CornerRadius="8" Padding="10" Background="{DynamicResource Soft}">
        <TextBox x:Name="NoteInput" AcceptsReturn="True" TextWrapping="Wrap" VerticalScrollBarVisibility="Auto" Background="Transparent" Foreground="{DynamicResource Ink}" CaretBrush="{DynamicResource Accent}" BorderThickness="0" FontFamily="Segoe UI" FontSize="14" MaxLength="10000" ToolTip="Напиши текст нотатки"/>
       </Border>
       <TextBlock x:Name="NoteError" Grid.Row="2" Foreground="{DynamicResource Accent}" FontSize="11" TextWrapping="Wrap" Margin="0,7,0,7"/>
       <StackPanel Grid.Row="3" Orientation="Horizontal" HorizontalAlignment="Right">
        <Button x:Name="NoteCancel" Content="Скасувати" Margin="0,0,8,0"/>
        <Button x:Name="NoteSave" Style="{StaticResource PrimaryButton}" Content="Зберегти"/>
       </StackPanel>
      </Grid>
     </Border>
     <StackPanel x:Name="ProgressPanel" Grid.Row="3" Margin="0,10,0,0">
      <TextBlock x:Name="Progress" Foreground="{DynamicResource Muted}" FontSize="11"/>
      <Grid Margin="0,5,0,0">
       <!-- The back bar shows every completed task in the accent colour; the front bar paints the
            earlier-day share from the left in the carryover colour, so today's share stays visible after it. -->
       <ProgressBar x:Name="ProgressBar" Height="3" Foreground="{DynamicResource Accent}" Background="{DynamicResource Soft}" BorderThickness="0"/>
       <ProgressBar x:Name="CarriedProgressBar" Height="3" Foreground="{DynamicResource Carried}" Background="Transparent" BorderThickness="0" IsHitTestVisible="False"/>
      </Grid>
     </StackPanel>
    </Grid>
    <Border x:Name="UtilityBar" Grid.Row="1" CornerRadius="0,0,18,18" Background="{DynamicResource UtilitySurface}" BorderBrush="{DynamicResource Line}" BorderThickness="0,1,0,0" Padding="17,5,18,6">
     <Grid>
      <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
      <TextBlock x:Name="SaveStatus" Text="Зміни зберігаються автоматично" Foreground="{DynamicResource Muted}" FontSize="11" TextWrapping="Wrap" VerticalAlignment="Center" Margin="0,0,8,0"/>
      <ToggleButton x:Name="KeepOnTop" Grid.Column="1" Style="{StaticResource PinButton}" AutomationProperties.Name="Поверх інших вікон" Margin="0,0,5,0"/>
      <Button x:Name="SettingsButton" Grid.Column="2" Style="{StaticResource IconButton}" Content="{StaticResource IconSettings}" ToolTip="Налаштування" AutomationProperties.Name="Налаштування"/>
     </Grid>
    </Border>
    </Grid>
   </Border>
  </Border>
  <Thumb x:Name="ResizeLeft" Width="7" HorizontalAlignment="Left" Cursor="SizeWE" Tag="Left"/>
  <Thumb x:Name="ResizeRight" Width="7" HorizontalAlignment="Right" Cursor="SizeWE" Tag="Right"/>
  <Thumb x:Name="ResizeTop" Height="7" VerticalAlignment="Top" Cursor="SizeNS" Tag="Top"/>
  <Thumb x:Name="ResizeBottom" Height="7" VerticalAlignment="Bottom" Cursor="SizeNS" Tag="Bottom"/>
  <Thumb x:Name="ResizeCorner" Width="17" Height="17" HorizontalAlignment="Right" VerticalAlignment="Bottom" Cursor="SizeNWSE" Tag="Corner"/>
 </Grid>
</Window>
'@
$window = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $xaml))
$window.Resources['TaskGrabCursor'] = [Windows.Input.Cursor]::new((Join-Path $PSScriptRoot 'assets\grab.cur'), $true)
$window.Resources['TaskGrabbingCursor'] = [Windows.Input.Cursor]::new((Join-Path $PSScriptRoot 'assets\grabbing.cur'), $true)
foreach ($name in @('Glass','Paper','ThemeButton','SettingsButton','MinimizeButton','CloseButton','DragHeader','MoveHandle','TaskScale','Tasks','TaskScroll','SettingsPanel','AccentButton','CanvasButton','AccentValue','CanvasValue','RoundedToggle','SettingsDone','Progress','ProgressBar','KeepOnTop','SaveStatus','DateLabel','DayLabel','TaskCount','TaskList','EmptyDay','AddButton','AddMenu','AddTaskType','AddNoteType','NotesSection','NotesList','NoteEditorPanel','EditorTitle','NoteInput','NoteError','NoteCancel','NoteSave')) {
    Set-Variable -Name $name -Value $window.FindName($name)
}
foreach ($name in @('DayToolbar','ProgressPanel','CalendarButton','BackToCalendar','CalendarPanel','TodayButton','JournalButton','CalendarScroll','EmptyCalendar','CalendarCards','CalendarTotal','PlanButton','PlanDateMenu','PlanDateCalendar','OpenPlannedDay','FutureCalendarScroll','EmptyFutureCalendar','FutureCalendarCards')) {
    Set-Variable -Name $name -Value $window.FindName($name)
}
foreach ($name in @('BackgroundLayer','BackgroundPhoto','BackgroundChoose','BackgroundRemove','BlurControls','BlurSlider','BlurValue','SettingsScroll','IconChoices','IconChoose','IconReset','IconShortcut')) {
    Set-Variable -Name $name -Value $window.FindName($name)
}
$AddBlockType = $window.FindName('AddBlockType')
foreach ($name in @('CheckTasksButton','RecommendationsPanel','RecommendationsBack','RecommendationsRefresh','RecommendationsProgress','RecommendationsNotice','RecommendationsList','RecommendationsCount','RecommendationsAdd')) {
    Set-Variable -Name $name -Value $window.FindName($name)
}
$BlockList = $window.FindName('BlockList')
foreach ($name in @('FindingsButton','FindingsHomeSection','FindingsHomeHeader','FindingsHomeTitle','FindingsHomeList','FindingsPanel','FindingsEmpty','FindingsList',
    'FindingEditorPanel','FindingEditorScroll','FindingEditorTitle','FindingKindProject','FindingKindEvent','FindingImageFrame','FindingImageChoose','FindingImageRemove',
    'FindingTitleInput','FindingSummaryInput','FindingUrlInput','FindingDateRow','FindingDatePick','FindingDateInput','FindingDateMenu','FindingDateCalendar',
    'FindingPinnedInput','FindingPinnedLabel','FindingError','FindingCancel','FindingSave')) {
    Set-Variable -Name $name -Value $window.FindName($name)
}
$FindingsButton.ToolTip = $findingsName
[Windows.Automation.AutomationProperties]::SetName($FindingsButton, $findingsName)
$FindingsHomeTitle.Text = $findingsName.ToUpper([cultureinfo]::GetCultureInfo('uk-UA'))
$FindingsHomeHeader.ToolTip = "Відкрити розділ «$findingsName»"
$FindingPinnedLabel.Text = 'Показувати на головній ★'
$FindingsEmpty.Text = "Тут поки порожньо. Натисни «Додати», щоб зберегти проєкт або подію з картинкою, посиланням і коротким описом."
$script:findingsError = ''
try { $script:findings = Read-PlannerFindings $dataRoot }
catch {
    if ($Verify) { throw }
    $script:findings = @()
    $script:findingsError = "Не вдалося прочитати $(Get-PlannerFindingsPath $dataRoot). Файл не змінено, а додавання вимкнено, щоб нічого не загубити."
}
if (-not $script:findingsError -and [IO.Directory]::Exists((Get-PlannerFindingImageRoot $dataRoot))) {
    # Pictures picked in an editor that was never saved are tidied up on the next start.
    $usedImages = @($script:findings | ForEach-Object { $_.Image } | Where-Object { $_ })
    foreach ($file in [IO.Directory]::GetFiles((Get-PlannerFindingImageRoot $dataRoot))) {
        $leaf = [IO.Path]::GetFileName($file)
        if ($usedImages -cnotcontains $leaf) { Remove-PlannerFindingImage $dataRoot $leaf }
    }
}
$script:findingEditor = @{ Id = ''; Original = ''; Image = ''; Imported = [Collections.Generic.List[string]]::new() }
$script:findingImageCache = @{}
$script:findingConfirmId = ''
$script:openFindingLink = { param([string]$url) Start-Process -FilePath $url }
foreach ($name in @('CarryoverSection','CarryoverToggle','CarryoverGlyph','CarryoverCount','CarryoverList','TodayHeader','TodayEmpty','CarriedProgressBar')) {
    Set-Variable -Name $name -Value $window.FindName($name)
}
$script:carryover = @{ Date = ''; Ids = @{} }
$UtilityBar = $window.FindName('UtilityBar')
$culture=[cultureinfo]::GetCultureInfo('uk-UA')
$script:editorAction = 'create_note'
$script:editorTarget = $null
$script:editorDate = $script:planner.ActiveDate
$script:currentView = 'today'
$script:taskDrag = $null
$script:orcaPlanJob = $null
$script:orcaPlanResult = $null
$script:orcaPlanError = $null
$script:orcaPlanRunner = {
    param($modulePath, $date, $keys)
    $ErrorActionPreference = 'Stop'
    Import-Module $modulePath -ErrorAction Stop
    Get-OrcaDailyPlan $date $keys
}
$script:settingsReturn = 'today'
$script:archiveDate = ''
$script:futureDate = ''
$script:clockProblem = ''
$script:pendingBlur = $null
$script:identityApplied = $false
$script:loadingBlur = $false
$blurTimer = [Windows.Threading.DispatcherTimer]::new()
$blurTimer.Interval = [TimeSpan]::FromMilliseconds(320)
$orcaPlanTimer = [Windows.Threading.DispatcherTimer]::new()
$orcaPlanTimer.Interval = [TimeSpan]::FromMilliseconds(250)
$orcaPlanTimer.Add_Tick({ Complete-OrcaPlan })
$taskDragTimer = [Windows.Threading.DispatcherTimer]::new()
$taskDragTimer.Interval = [TimeSpan]::FromMilliseconds(20)
$taskDragTimer.Add_Tick({ Update-TaskDragScroll })
function Brush([string]$hex) { return [Windows.Media.BrushConverter]::new().ConvertFromString($hex) }
function Update-Progress($day) {
    $items = @(Get-DayTasks $day)
    $count = $items.Count
    $done = @($items | Where-Object IsCompleted).Count
    $TaskCount.Text = "Задачі: $count"
    $carriedDone = 0
    if ($script:carryover.Date -ceq $day.Date -and $script:carryover.Ids.Count) {
        $carriedDone = @($day.Tasks | Where-Object { $_.IsCompleted -and $script:carryover.Ids.ContainsKey([string]$_.Id) }).Count
    }
    $Progress.Inlines.Clear()
    $Progress.Inlines.Add([Windows.Documents.Run]::new("Виконано $done із $count"))
    if ($carriedDone) {
        $part = [Windows.Documents.Run]::new(" · $carriedDone з минулих")
        $part.SetResourceReference([Windows.Documents.TextElement]::ForegroundProperty, 'Carried')
        $Progress.Inlines.Add($part)
        if ($done -gt $carriedDone) {
            $part = [Windows.Documents.Run]::new(" · $($done - $carriedDone) сьогодні")
            $part.SetResourceReference([Windows.Documents.TextElement]::ForegroundProperty, 'Accent')
            $Progress.Inlines.Add($part)
        }
    }
    $ProgressBar.Maximum = [Math]::Max(1, $count)
    $ProgressBar.Value = $done
    $CarriedProgressBar.Maximum = $ProgressBar.Maximum
    $CarriedProgressBar.Value = $carriedDone
    if ($script:carryover.Date -ceq $day.Date -and $script:carryover.Ids.Count) {
        $open = @($day.Tasks | Where-Object { -not $_.IsCompleted -and $script:carryover.Ids.ContainsKey([string]$_.Id) }).Count
        $CarryoverCount.Text = "$open"
        $CarryoverCount.ToolTip = "Невиконаних задач з минулих днів: $open"
        [Windows.Automation.AutomationProperties]::SetName($CarryoverToggle, "Згорнути або розгорнути задачі з минулих днів, невиконаних: $open")
    }
}
function Format-CarryoverDate([string]$date) {
    $value = Convert-PlannerDate $date
    # .NET's uk-UA short months are capitalised and unpunctuated ("Гру"), so spell the usual abbreviations out.
    $months = @('січ.','лют.','бер.','квіт.','трав.','черв.','лип.','серп.','вер.','жовт.','лист.','груд.')
    $text = "з $($value.Day) $($months[$value.Month - 1])"
    if ($value.Year -ne (Convert-PlannerDate $script:planner.ActiveDate).Year) { $text += " $($value.Year)" }
    $text
}
function Set-CarryoverCollapsed([bool]$collapsed) {
    $CarryoverList.Visibility = if ($collapsed) { 'Collapsed' } else { 'Visible' }
    $CarryoverGlyph.Content = $window.Resources[$(if ($collapsed) { 'IconChevronRight' } else { 'IconChevronDown' })]
    $CarryoverToggle.ToolTip = if ($collapsed) { 'Розгорнути задачі з минулих днів' } else { 'Згорнути задачі з минулих днів' }
}
function Save-Preferences {
    try { Write-Preferences $script:prefs; $SaveStatus.Text = 'Зміни зберігаються автоматично' }
    catch { $SaveStatus.Text = 'Не вдалося зберегти оформлення'; if ($Verify) { throw } }
}
function Write-Preferences([hashtable]$prefs) {
    Write-PlannerText -Path $settingsPath -Text (ConvertTo-Json -InputObject $prefs -Depth 4)
}
function Render-Notes($day) {
    $NotesList.Children.Clear()
    foreach ($note in $day.Notes) {
        $card = [Windows.Controls.Border]::new()
        $card.CornerRadius = [Windows.CornerRadius]::new(8)
        $card.Padding = [Windows.Thickness]::new(10)
        $card.Margin = [Windows.Thickness]::new(0,0,0,7)
        $card.SetResourceReference([Windows.Controls.Border]::BackgroundProperty,'Soft')
        $text = [Windows.Controls.TextBlock]::new()
        $text.Text = [string]$note.Text
        $text.TextWrapping = 'Wrap'; $text.FontSize = 14
        $text.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty,'Ink')
        $card.Child = $text
        [void]$NotesList.Children.Add($card)
    }
    $NotesSection.Visibility = if ($day.Notes.Count -gt 0) { 'Visible' } else { 'Collapsed' }
}
function Convert-PlannerDate([string]$date) { [datetime]::ParseExact($date, 'yyyy-MM-dd', [cultureinfo]::InvariantCulture) }
function Get-DayTasks($day) {
    $day.Tasks
    foreach ($block in $day.Blocks) { $block.Subtasks }
}
function New-IconGlyph([string]$name) {
    $glyph = [Windows.Controls.ContentControl]::new()
    $glyph.Content = $window.Resources[$name]
    $glyph.ContentTemplate = $window.Resources['IconGlyph']
    $glyph.Focusable = $false
    $glyph.Margin = [Windows.Thickness]::new(0,0,4,0)
    $glyph
}
function New-PriorityBadge([string]$priority) {
    $icon, $label, $color = switch ($priority) {
        urgent { '◆', 'Терміновий', 'PriorityUrgent' }
        high { '▲', 'Високий', 'PriorityHigh' }
        medium { '■', 'Середній', 'PriorityMedium' }
        low { '▼', 'Низький', 'PriorityLow' }
    }
    $badge = [Windows.Controls.TextBlock]::new()
    $badge.Text = $icon
    $badge.FontSize = 12
    $badge.VerticalAlignment = 'Top'
    $badge.Margin = [Windows.Thickness]::new(0,2,6,0)
    $badge.ToolTip = $label
    $badge.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, $color)
    [Windows.Automation.AutomationProperties]::SetName($badge, "Пріоритет: $label")
    $badge
}
function New-TaskRow($task, $target, [bool]$editable, [string]$since = '') {
        $row = [Windows.Controls.DockPanel]::new()
        $row.Tag = $target
        if ($editable) {
            $delete = [Windows.Controls.Button]::new()
            $delete.Style = $window.Resources['IconButton']
            $delete.Content = $window.Resources['IconTrash2']; $delete.Width = 28; $delete.Height = 28
            $delete.Padding = [Windows.Thickness]::new(0); $delete.Margin = [Windows.Thickness]::new(5,0,0,0)
            $delete.ToolTip = if ($target.BlockId) { 'Видалити підзадачу' } else { 'Видалити задачу' }
            $delete.Tag = $target
            [Windows.Automation.AutomationProperties]::SetName($delete, "$($delete.ToolTip): $($task.Text)")
            [Windows.Controls.DockPanel]::SetDock($delete, 'Right')
            $delete.Add_Click({ param($sender)
                if ($sender.Tag.BlockId) { Change-BlockRow 'delete_subtask' $sender.Tag }
                else { Change-TaskRow 'delete_task' $sender.Tag }
            })
            [void]$row.Children.Add($delete)
        }
        if ($editable -and $target.Date -ceq $script:planner.ActiveDate -and $script:currentView -eq 'today') {
            $grip = [Windows.Controls.Primitives.Thumb]::new()
            $grip.Style = $window.Resources['TaskDragGrip']
            $grip.Tag = $row
            $grip.ToolTip = if ($target.BlockId) { 'Перетягнути підзадачу' } else { 'Перетягнути задачу' }
            [Windows.Automation.AutomationProperties]::SetName($grip, "$($grip.ToolTip): $($task.Text)")
            [Windows.Controls.DockPanel]::SetDock($grip, 'Left')
            $grip.Add_DragStarted({
                param($sender)
                Start-TaskDrag $sender ([Windows.Input.Mouse]::GetPosition($sender.Tag.Parent).Y)
            })
            $grip.Add_DragDelta({
                if ($script:taskDrag) { Update-TaskDrag ([Windows.Input.Mouse]::GetPosition($script:taskDrag.List).Y) }
            })
            $grip.Add_DragCompleted({
                param($sender, $eventArgs)
                if (-not $script:taskDrag) { return }
                $point = [Windows.Input.Mouse]::GetPosition($script:taskDrag.List)
                $inViewport = Test-TaskDragBounds $script:taskDrag.Viewport ([Windows.Input.Mouse]::GetPosition($script:taskDrag.Viewport))
                $valid = -not $eventArgs.Canceled -and $inViewport -and (Test-TaskDragListBounds $script:taskDrag $point)
                Complete-TaskDrag $valid $point.Y
            })
            [void]$row.Children.Add($grip)
        }
        if ($editable) {
            $edit = [Windows.Controls.Button]::new()
            $edit.Style = $window.Resources['IconButton']
            $edit.Content = $window.Resources['IconPencil']; $edit.Width = 28; $edit.Height = 28
            $edit.Padding = [Windows.Thickness]::new(0); $edit.Margin = [Windows.Thickness]::new(5,0,0,0)
            $edit.ToolTip = if ($target.BlockId) { 'Редагувати підзадачу' } else { 'Редагувати задачу' }
            $edit.Tag = $target
            [Windows.Automation.AutomationProperties]::SetName($edit, "$($edit.ToolTip): $($task.Text)")
            [Windows.Controls.DockPanel]::SetDock($edit, 'Right')
            $edit.Add_Click({ param($sender) Show-Editor 'edit_task' $sender.Tag })
            [void]$row.Children.Add($edit)
        }
        $box = [Windows.Controls.CheckBox]::new()
        $box.IsChecked = $task.IsCompleted; $box.Tag = $target
        if ($since) {
            # Same colour as the earlier-day share of the progress bar.
            $box.SetResourceReference([Windows.Controls.Control]::BackgroundProperty, 'Carried')
            $box.SetResourceReference([Windows.Controls.Control]::BorderBrushProperty, 'CarriedTick')
        }
        $label = [Windows.Controls.TextBlock]::new()
        $label.Text = $task.Text; $label.TextWrapping = 'Wrap'
        if ($since) {
            $age = [Windows.Controls.TextBlock]::new()
            $age.Text = Format-CarryoverDate $since
            $age.FontSize = 11
            $age.Margin = [Windows.Thickness]::new(0,1,0,0)
            $age.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, 'Muted')
            $age.ToolTip = 'Задача переходить з дня ' + (Convert-PlannerDate $since).ToString('d MMMM yyyy', $culture)
            $stack = [Windows.Controls.StackPanel]::new()
            [void]$stack.Children.Add($label)
            [void]$stack.Children.Add($age)
            $label = $stack
        }
        if ($task.Recommendation) {
            $content = [Windows.Controls.DockPanel]::new()
            $badge = New-PriorityBadge $task.Recommendation.Priority
            $badge.ToolTip = "$($badge.ToolTip) · $($task.Recommendation.Project)`n$($task.Recommendation.Reason)`n$($task.Recommendation.Source)"
            [void]$content.Children.Add($badge)
            [void]$content.Children.Add($label)
            $box.Content = $content
            [Windows.Automation.AutomationProperties]::SetName($box, "$($task.Text). $([Windows.Automation.AutomationProperties]::GetName($badge))")
        } else {
            $box.Content = $label
            [Windows.Automation.AutomationProperties]::SetName($box, $task.Text)
        }
        if ($editable -and $target.Date -ceq $script:planner.ActiveDate) {
            $box.Add_Click({ param($sender)
                if ($sender.Tag.BlockId) {
                    $action = if ($sender.IsChecked) { 'complete' } else { 'uncomplete' }
                    Change-BlockRow $action $sender.Tag $sender
                } else {
                    $action = if ($sender.IsChecked) { 'complete_task' } else { 'reopen_task' }
                    Change-TaskRow $action $sender.Tag $sender
                }
            })
        } else {
            $box.IsEnabled = $false; $box.Focusable = $false; $box.IsTabStop = $false
            if ($editable) {
                $box.ToolTip = 'Відмітити виконання можна в запланований день.'
                [Windows.Controls.ToolTipService]::SetShowOnDisabled($box, $true)
            }
        }
        [void]$row.Children.Add($box)
        $row
}
function New-BlockCard($block, [string]$dayDate, [bool]$editable) {
    $card = [Windows.Controls.Border]::new()
    $card.SetResourceReference([Windows.Controls.Border]::BackgroundProperty, 'BlockSurface')
    $card.SetResourceReference([Windows.Controls.Border]::BorderBrushProperty, 'BlockOutline')
    $card.BorderThickness = [Windows.Thickness]::new(1)
    $card.CornerRadius = [Windows.CornerRadius]::new(9)
    $card.Margin = [Windows.Thickness]::new(0,5,0,5)
    $card.Padding = [Windows.Thickness]::new(8)
    $contents = [Windows.Controls.StackPanel]::new()
    $card.Child = $contents

    $target = @{ Date = $dayDate; BlockId = $block.Id }
    $header = [Windows.Controls.DockPanel]::new()
    $toggle = [Windows.Controls.Button]::new()
    $toggle.HorizontalContentAlignment = 'Stretch'
    $toggle.BorderThickness = [Windows.Thickness]::new(0)
    $toggle.Padding = [Windows.Thickness]::new(6,4,6,4)
    $toggleText = [Windows.Controls.TextBlock]::new()
    $toggleText.TextWrapping = 'Wrap'
    $toggleText.FontWeight = 'SemiBold'
    $done = @($block.Subtasks | Where-Object IsCompleted).Count
    $summary = "$($block.Title) · $done/$($block.Subtasks.Count)"
    $glyph = New-IconGlyph $(if ($block.IsCollapsed) { 'IconChevronRight' } else { 'IconChevronDown' })
    $toggleText.Text = $summary
    $toggleText.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, 'Ink')
    $toggleLayout = [Windows.Controls.DockPanel]::new()
    [void]$toggleLayout.Children.Add($glyph)
    [void]$toggleLayout.Children.Add($toggleText)
    $toggle.Content = $toggleLayout
    [Windows.Automation.AutomationProperties]::SetName($toggle, "Розгорнути або згорнути: $summary")

    $body = [Windows.Controls.StackPanel]::new()
    $body.Margin = [Windows.Thickness]::new(4,4,0,0)
    $body.Visibility = if ($block.IsCollapsed) { 'Collapsed' } else { 'Visible' }
    $toggle.Tag = @{ Target = $target; Body = $body; Glyph = $glyph; Editable = $editable }
    $toggle.Add_Click({ param($sender)
        $view = $sender.Tag
        if ($view.Editable -and -not (Change-BlockRow 'toggle' $view.Target)) { return }
        $opening = $view.Body.Visibility -eq 'Collapsed'
        $view.Body.Visibility = if ($opening) { 'Visible' } else { 'Collapsed' }
        $icon = if ($opening) { 'IconChevronDown' } else { 'IconChevronRight' }
        $view.Glyph.Content = $window.Resources[$icon]
    })
    if ($editable) {
        $remove = [Windows.Controls.Button]::new()
        $remove.Style = $window.Resources['IconButton']
        $remove.Content = $window.Resources['IconTrash2']; $remove.Width = 28
        $remove.Padding = [Windows.Thickness]::new(0)
        $remove.Margin = [Windows.Thickness]::new(6,0,0,0)
        $remove.ToolTip = 'Видалити блок'; $remove.Tag = $target
        [Windows.Automation.AutomationProperties]::SetName($remove, "Видалити блок: $($block.Title)")
        [Windows.Controls.DockPanel]::SetDock($remove, 'Right')
        $remove.Add_Click({ param($sender) [void](Change-BlockRow 'delete_block' $sender.Tag) })
        [void]$header.Children.Add($remove)
    }
    [void]$header.Children.Add($toggle)
    [void]$contents.Children.Add($header)
    foreach ($task in $block.Subtasks) {
        [void]$body.Children.Add((New-TaskRow $task @{ Date = $dayDate; BlockId = $block.Id; Id = $task.Id } $editable))
    }
    if ($editable) {
        $add = [Windows.Controls.Button]::new()
        $addLayout = [Windows.Controls.StackPanel]::new()
        $addLayout.Orientation = 'Horizontal'
        [void]$addLayout.Children.Add((New-IconGlyph 'IconPlus'))
        $addLabel = [Windows.Controls.TextBlock]::new()
        $addLabel.Text = 'Підзадача'
        [void]$addLayout.Children.Add($addLabel)
        $add.Content = $addLayout; $add.Tag = $target; $add.HorizontalAlignment = 'Left'
        [Windows.Automation.AutomationProperties]::SetName($add, 'Додати підзадачу')
        $add.Margin = [Windows.Thickness]::new(0,4,0,0)
        $add.Add_Click({ param($sender) Show-Editor 'add_subtask' $sender.Tag })
        [void]$body.Children.Add($add)
    }
    [void]$contents.Children.Add($body)
    $card
}
function Animate-TaskOffset($row, [double]$offset) {
    $transform = $row.RenderTransform
    $from = $transform.Y
    $transform.BeginAnimation([Windows.Media.TranslateTransform]::YProperty, $null)
    $transform.Y = $offset
    if ([math]::Abs($from - $offset) -lt 0.5 -or -not [Windows.SystemParameters]::ClientAreaAnimation) { return }
    $motion = [Windows.Media.Animation.DoubleAnimation]::new($from, $offset, [Windows.Duration]::new([TimeSpan]::FromMilliseconds(130)))
    $ease = [Windows.Media.Animation.CubicEase]::new()
    $ease.EasingMode = 'EaseOut'
    $motion.EasingFunction = $ease
    $motion.FillBehavior = 'Stop'
    $transform.BeginAnimation([Windows.Media.TranslateTransform]::YProperty, $motion)
}
function Test-TaskDragBounds($control, [Windows.Point]$point) {
    $point.X -ge 0 -and $point.X -le $control.ActualWidth -and
        $point.Y -ge 0 -and $point.Y -le $control.ActualHeight
}
function Test-TaskDragListBounds($drag, [Windows.Point]$point) {
    $last = $drag.Rows.Count - 1
    (Test-TaskDragBounds $drag.List $point) -and
        $point.Y -ge $drag.Tops[0] -and $point.Y -le ($drag.Tops[$last] + $drag.Rows[$last].ActualHeight)
}
function New-TaskDragSurface($row) {
    $bounds = [Windows.Rect]::new(0.5, 0.5, [math]::Max(0, $row.ActualWidth - 1), [math]::Max(0, $row.ActualHeight - 1))
    $geometry = [Windows.Media.RectangleGeometry]::new($bounds, 7, 7)
    $pen = [Windows.Media.Pen]::new($window.Resources['DragOutline'], 1)
    $drawing = [Windows.Media.GeometryDrawing]::new($window.Resources['DragSurface'], $pen, $geometry)
    [Windows.Media.DrawingBrush]::new($drawing)
}
function Start-TaskDrag($grip, [double]$pointerY) {
    if ($script:taskDrag -or $script:currentView -ne 'today') { return }
    $row = $grip.Tag
    $list = $row.Parent
    if ($list -isnot [Windows.Controls.StackPanel]) { return }
    $rows = @($list.Children | Where-Object { $_ -is [Windows.Controls.DockPanel] })
    $from = [Array]::IndexOf($rows, $row)
    if ($rows.Count -lt 2 -or $from -lt 0 -or $row.ActualHeight -le 0) { return }
    $tops = @(foreach ($item in $rows) {
        $item.RenderTransform = [Windows.Media.TranslateTransform]::new()
        $item.TranslatePoint([Windows.Point]::new(0,0), $list).Y
    })
    $viewport = $TaskScroll.Template.FindName('PART_ScrollContentPresenter', $TaskScroll)
    if (-not $viewport) { $viewport = $TaskScroll }
    $script:taskDrag = @{
        Rows = $rows; Tops = $tops; Row = $row; Grip = $grip; Viewport = $viewport; List = $list
        From = $from; To = $from; StartY = $pointerY; Height = $row.ActualHeight; Background = $row.Background
        Cursor = [Windows.Input.Mouse]::OverrideCursor
    }
    $row.Background = New-TaskDragSurface $row
    [Windows.Input.Mouse]::OverrideCursor = $window.Resources['TaskGrabbingCursor']
    [Windows.Controls.Panel]::SetZIndex($row, 1)
    [void]$grip.Focus()
    $taskDragTimer.Start()
}
function Update-TaskDrag([double]$pointerY) {
    $drag = $script:taskDrag
    if (-not $drag) { return }
    $drag.Row.RenderTransform.Y = $pointerY - $drag.StartY
    $to = 0
    for ($i = 0; $i -lt $drag.Rows.Count; $i++) {
        if ($i -ne $drag.From -and $pointerY -gt $drag.Tops[$i] + $drag.Rows[$i].ActualHeight / 2) { $to++ }
    }
    if ($to -eq $drag.To) { return }
    $drag.To = $to
    for ($i = 0; $i -lt $drag.Rows.Count; $i++) {
        if ($i -eq $drag.From) { continue }
        $offset = if ($i -ge $to -and $i -lt $drag.From) { $drag.Height }
            elseif ($i -gt $drag.From -and $i -le $to) { -$drag.Height } else { 0 }
        Animate-TaskOffset $drag.Rows[$i] $offset
    }
}
function Get-TaskDragScrollStep([double]$y, [double]$height) {
    $edge = [math]::Min(48, $height / 3)
    if ($edge -le 0) { return 0 }
    if ($y -lt $edge) { return -18 * ($edge - $y) / $edge }
    if ($y -gt $height - $edge) { return 18 * ($y - $height + $edge) / $edge }
    0
}
function Update-TaskDragScroll($point = $null, $listPoint = $null) {
    $drag = $script:taskDrag
    if (-not $drag) { return }
    if ($null -eq $point) { $point = [Windows.Input.Mouse]::GetPosition($drag.Viewport) }
    if ($null -eq $listPoint) { $listPoint = [Windows.Input.Mouse]::GetPosition($drag.List) }
    if ((Test-TaskDragBounds $drag.Viewport $point) -and (Test-TaskDragListBounds $drag $listPoint)) {
        $step = Get-TaskDragScrollStep $point.Y $drag.Viewport.ActualHeight
        if ($step) { $TaskScroll.ScrollToVerticalOffset($TaskScroll.VerticalOffset + $step) }
    }
    Update-TaskDrag $listPoint.Y
}
function Stop-TaskDrag {
    $drag = $script:taskDrag
    if (-not $drag) { return }
    $script:taskDrag = $null
    $taskDragTimer.Stop()
    [Windows.Input.Mouse]::OverrideCursor = $drag.Cursor
    $drag.Row.Background = $drag.Background
    [Windows.Controls.Panel]::SetZIndex($drag.Row, 0)
    if ($drag.Grip.IsDragging) { $drag.Grip.CancelDrag() }
    foreach ($row in $drag.Rows) { Animate-TaskOffset $row 0 }
}
function Complete-TaskDrag([bool]$valid, [double]$pointerY) {
    if (-not $script:taskDrag) { return }
    if (-not $valid) { Stop-TaskDrag; return }
    Update-TaskDrag $pointerY
    $drag = $script:taskDrag
    $list = $drag.List
    $before = @(foreach ($row in $drag.Rows) { $row.TranslatePoint([Windows.Point]::new(0,0), $list).Y })
    Stop-TaskDrag
    if ($drag.From -eq $drag.To) { return }
    $now = Get-PlannerNow
    if ((Sync-ActiveDay $now) -ne 'ready' -or $script:currentView -ne 'today' -or
        -not $list.IsVisible -or $list.Children.IndexOf($drag.Row) -ne $drag.From) { return }
    # A list can show only part of the stored tasks (today vs. earlier days), so drop next to the
    # task now at the target slot: its stored index keeps the rest of the order unchanged.
    $stored = $script:planner.Days[$drag.Row.Tag.Date].Tasks
    if ($drag.Row.Tag.BlockId) { $stored = ($script:planner.Days[$drag.Row.Tag.Date].Blocks | Where-Object Id -CEQ $drag.Row.Tag.BlockId | Select-Object -First 1).Subtasks }
    $index = [Array]::IndexOf([string[]]@($stored | ForEach-Object { [string]$_.Id }), [string]$drag.Rows[$drag.To].Tag.Id)
    if ($index -lt 0) { return }
    try {
        $state = Move-PlannerTask -Root $dataRoot -State $script:planner -Date $drag.Row.Tag.Date -Now $now -TaskId $drag.Row.Tag.Id -Index $index -BlockId $drag.Row.Tag.BlockId
        if ([object]::ReferenceEquals($state, $script:planner)) { return }
        $script:planner = $state
    } catch {
        $SaveStatus.Text = 'Не вдалося зберегти порядок задач.'
        return
    }
    foreach ($row in $drag.Rows) { $row.RenderTransform = [Windows.Media.TranslateTransform]::new() }
    $list.Children.RemoveAt($drag.From)
    $list.Children.Insert($drag.To, $drag.Row)
    $list.UpdateLayout()
    for ($i = 0; $i -lt $drag.Rows.Count; $i++) {
        $row = $drag.Rows[$i]
        $row.RenderTransform.Y = $before[$i] - $row.TranslatePoint([Windows.Point]::new(0,0), $list).Y
        Animate-TaskOffset $row 0
    }
    $SaveStatus.Text = 'Порядок задач збережено'
}
function Render-Day($day, [bool]$editable = $true) {
    Stop-TaskDrag
    $date = Convert-PlannerDate $day.Date
    $DayLabel.Text = $culture.TextInfo.ToTitleCase($date.ToString('dddd', $culture))
    $DateLabel.Text = $date.ToString('d MMMM yyyy', $culture)
    $TaskList.Children.Clear()
    $CarryoverList.Children.Clear()
    # Only today's live plan separates tasks left over from earlier days; archives and future plans stay as one list.
    $origins = if ($editable -and $day.Date -ceq $script:planner.ActiveDate) { Get-PlannerCarryover $script:planner $day.Date } else { @{} }
    $script:carryover = @{ Date = $day.Date; Ids = $origins }
    foreach ($task in $day.Tasks) {
        $since = [string]$origins[[string]$task.Id]
        $list = if ($since) { $CarryoverList } else { $TaskList }
        [void]$list.Children.Add((New-TaskRow $task @{ Id = $task.Id; Date = $day.Date } $editable $since))
    }
    $hasCarryover = $CarryoverList.Children.Count -gt 0
    $CarryoverSection.Visibility = if ($hasCarryover) { 'Visible' } else { 'Collapsed' }
    $TodayHeader.Visibility = $CarryoverSection.Visibility
    $TodayEmpty.Visibility = if ($hasCarryover -and $TaskList.Children.Count -eq 0) { 'Visible' } else { 'Collapsed' }
    Set-CarryoverCollapsed ($script:prefs.CarryoverCollapsed -eq $true)
    $BlockList.Children.Clear()
    foreach ($block in $day.Blocks) { [void]$BlockList.Children.Add((New-BlockCard $block $day.Date $editable)) }
    $EmptyDay.Text = if ($editable) { 'Планер поки порожній. Натисни +, щоб почати.' } else { 'Цей планер порожній.' }
    $EmptyDay.Visibility = if ($day.Tasks.Count -eq 0 -and $day.Notes.Count -eq 0 -and $day.Blocks.Count -eq 0) { 'Visible' } else { 'Collapsed' }
    Render-Notes $day
    Render-FindingsHome ($editable -and $day.Date -ceq $script:planner.ActiveDate)
    Update-Progress $day
}
function New-CalendarCard($day) {
    $card = [Windows.Controls.Button]::new()
    $card.Tag = $day.Date
    $card.HorizontalContentAlignment = 'Stretch'
    $card.Padding = [Windows.Thickness]::new(10)
    $card.Margin = [Windows.Thickness]::new(0,0,6,7)
    $card.SetResourceReference([Windows.Controls.Control]::BackgroundProperty, 'Soft')
    $date = (Convert-PlannerDate $day.Date).ToString('d MMMM yyyy', $culture)
    if ($day.ArchivedAt) {
        $archived = [DateTimeOffset]::Parse($day.ArchivedAt, [cultureinfo]::InvariantCulture)
        $card.ToolTip = $date + [Environment]::NewLine + "Архівовано: $($archived.ToString('d MMMM yyyy, HH:mm', $culture))"
    } else { $card.ToolTip = $date + [Environment]::NewLine + 'Запланований день' }
    [Windows.Automation.AutomationProperties]::SetName($card, "Планер за $date")
    $card.Add_Click({ param($sender)
        [void](Sync-ActiveDay)
        $selected = $script:planner.Days[[string]$sender.Tag]
        if ($selected.Date -ceq $script:planner.ActiveDate) { Show-PlannerView 'today' }
        elseif ($selected.ArchivedAt) { $script:archiveDate = $selected.Date; Show-PlannerView 'archive' }
        else { $script:futureDate = $selected.Date; Show-PlannerView 'future' }
    })

    $preview = [Windows.Controls.StackPanel]::new()
    $heading = [Windows.Controls.TextBlock]::new()
    $heading.Text = (Convert-PlannerDate $day.Date).ToString('d MMM yyyy', $culture)
    $heading.FontSize = 14; $heading.FontWeight = 'SemiBold'
    $heading.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, 'Ink')
    [void]$preview.Children.Add($heading)
    $items = @(Get-DayTasks $day)
    $done = @($items | Where-Object IsCompleted).Count
    $summary = [Windows.Controls.TextBlock]::new()
    $summary.Text = if ($day.ArchivedAt) { "$done із $($items.Count) виконано" } else { "Заплановано задач: $($items.Count)" }
    $summary.FontSize = 11; $summary.Margin = [Windows.Thickness]::new(0,3,0,6)
    $summary.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, 'Muted')
    [void]$preview.Children.Add($summary)
    $snippets = @(foreach ($block in ($day.Blocks | Select-Object -First 2)) {
        $finished = @($block.Subtasks | Where-Object IsCompleted).Count
        "▸ $($block.Title -replace '\s+', ' ') · $finished/$($block.Subtasks.Count)"
    })
    $snippets += @(foreach ($task in ($day.Tasks | Select-Object -First (2 - $snippets.Count))) {
        $mark = if ($task.IsCompleted) { '✓' } else { '○' }
        "$mark $($task.Text -replace '\s+', ' ')"
    })
    if ($snippets.Count -eq 0) {
        $snippets = @(if ($day.Notes.Count) { $day.Notes[0].Text -replace '\s+', ' ' } else { 'Порожній день' })
    }
    foreach ($snippet in $snippets) {
        $line = [Windows.Controls.TextBlock]::new()
        $line.Text = $snippet; $line.TextTrimming = 'CharacterEllipsis'; $line.FontSize = 11
        $line.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, 'Ink')
        [void]$preview.Children.Add($line)
    }
    $card.Content = $preview
    $card
}
function Render-Calendar {
    $CalendarCards.Children.Clear()
    $archived = @($script:planner.Days.Values | Where-Object ArchivedAt | Sort-Object Date -Descending)
    foreach ($day in $archived) { [void]$CalendarCards.Children.Add((New-CalendarCard $day)) }
    $EmptyCalendar.Visibility = if ($archived.Count) { 'Collapsed' } else { 'Visible' }
    $FutureCalendarCards.Children.Clear()
    $future = @($script:planner.Days.Values | Where-Object { [string]::CompareOrdinal($_.Date, $script:planner.ActiveDate) -gt 0 } | Sort-Object Date)
    foreach ($day in $future) { [void]$FutureCalendarCards.Children.Add((New-CalendarCard $day)) }
    $EmptyFutureCalendar.Visibility = if ($future.Count) { 'Collapsed' } else { 'Visible' }
    $CalendarTotal.Text = "Усього виконано задач: $(Get-PlannerCompletedTotal $script:planner)"
}
function Get-FindingImage([string]$name) {
    if (-not $name) { return $null }
    if ($script:findingImageCache.ContainsKey($name)) { return $script:findingImageCache[$name] }
    $image = $null
    try {
        $stream = [IO.File]::Open((Join-Path (Get-PlannerFindingImageRoot $dataRoot) $name), 'Open', 'Read', 'Read')
        try {
            $decoder = [Windows.Media.Imaging.BitmapDecoder]::Create($stream, 'None', 'OnLoad')
            # An ICO holds several sizes; the largest one stays sharp on scaled displays.
            $source = $decoder.Frames | Sort-Object PixelWidth -Descending | Select-Object -First 1
            $longest = [Math]::Max($source.PixelWidth, $source.PixelHeight)
            if ($longest -gt 128) { $source = [Windows.Media.Imaging.TransformedBitmap]::new($source, [Windows.Media.ScaleTransform]::new(128.0 / $longest, 128.0 / $longest)) }
            $image = [Windows.Media.Imaging.WriteableBitmap]::new($source)
            $image.Freeze()
        } finally { $stream.Dispose() }
    } catch { $image = $null }
    $script:findingImageCache[$name] = $image
    $image
}
function Set-FindingIconContent($frame, [string]$title, [string]$imageName) {
    $frame.Child = $null
    $image = Get-FindingImage $imageName
    if ($image) {
        $brush = [Windows.Media.ImageBrush]::new($image)
        $brush.Stretch = 'UniformToFill'
        [Windows.Media.RenderOptions]::SetBitmapScalingMode($brush, 'HighQuality')
        $frame.Background = $brush
        return
    }
    # Without a picture the card shows its first letter on a soft colour picked from the title.
    $palette = @('#F9A8D4', '#C4B5FD', '#93C5FD', '#86EFAC', '#FCD34D', '#FDBA74')
    $text = $title.Trim()
    $sum = 0
    foreach ($char in $text.ToCharArray()) { $sum += [int]$char }
    $frame.Background = Brush $palette[$sum % $palette.Count]
    $letter = [Windows.Controls.TextBlock]::new()
    $letter.Text = if ($text) { [Globalization.StringInfo]::GetNextTextElement($text).ToUpper($culture) } else { '?' }
    $letter.FontSize = [Math]::Round($frame.Width * 0.46)
    $letter.FontWeight = 'SemiBold'
    $letter.Foreground = Brush '#1D1B25'
    $letter.HorizontalAlignment = 'Center'; $letter.VerticalAlignment = 'Center'
    $frame.Child = $letter
}
function New-FindingIcon($finding, [double]$size) {
    $frame = [Windows.Controls.Border]::new()
    $frame.Width = $size; $frame.Height = $size
    $frame.CornerRadius = [Windows.CornerRadius]::new([Math]::Round($size * 0.24))
    $frame.VerticalAlignment = 'Top'
    $frame.ClipToBounds = $true
    Set-FindingIconContent $frame $finding.Title $finding.Image
    $frame
}
function Format-FindingDate([string]$date, [string]$format = 'd MMMM yyyy') {
    if (-not $date) { return '' }
    (Convert-PlannerDate $date).ToString($format, $culture)
}
function Format-FindingLink([string]$url) {
    $uri = [Uri]$url
    $label = $uri.Host -replace '^www\.', ''
    $path = $uri.AbsolutePath.TrimEnd('/')
    if ($path) { $label += [Uri]::UnescapeDataString($path) }
    $label
}
function Open-FindingLink([string]$url) {
    try {
        & $script:openFindingLink (ConvertTo-PlannerFindingUrl $url)
        $SaveStatus.Text = 'Посилання відкрито в браузері'
    } catch { $SaveStatus.Text = 'Не вдалося відкрити посилання.' }
}
function New-FindingText([string]$text, [double]$size, [string]$brush) {
    $block = [Windows.Controls.TextBlock]::new()
    $block.Text = $text
    $block.FontSize = $size
    $block.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, $brush)
    $block
}
function New-FindingButton([string]$icon, [string]$tip, [string]$name) {
    $button = [Windows.Controls.Button]::new()
    $button.Style = $window.Resources['IconButton']
    $button.Content = $window.Resources[$icon]
    $button.Width = 27; $button.Height = 27; $button.Padding = [Windows.Thickness]::new(0)
    $button.ToolTip = $tip
    [Windows.Automation.AutomationProperties]::SetName($button, "${tip}: $name")
    $button
}
function New-FindingLinkButton($finding) {
    $link = [Windows.Controls.Button]::new()
    $link.BorderThickness = [Windows.Thickness]::new(0)
    $link.Padding = [Windows.Thickness]::new(2,2,4,2)
    $link.Margin = [Windows.Thickness]::new(-2,4,0,0)
    $link.HorizontalContentAlignment = 'Left'
    $link.Tag = $finding.Url
    $link.ToolTip = $finding.Url
    [Windows.Automation.AutomationProperties]::SetName($link, "Відкрити посилання: $($finding.Title)")
    $layout = [Windows.Controls.DockPanel]::new()
    $glyph = [Windows.Controls.ContentControl]::new()
    $glyph.Content = $window.Resources['IconExternalLink']
    $glyph.ContentTemplate = $window.Resources['IconGlyph']
    $glyph.Focusable = $false
    $glyph.LayoutTransform = [Windows.Media.ScaleTransform]::new(0.75, 0.75)
    $glyph.Margin = [Windows.Thickness]::new(0,0,4,0)
    [void]$layout.Children.Add($glyph)
    $label = New-FindingText (Format-FindingLink $finding.Url) 12 'Accent'
    $label.TextTrimming = 'CharacterEllipsis'
    $label.VerticalAlignment = 'Center'
    [void]$layout.Children.Add($label)
    $link.Content = $layout
    $link.Add_Click({ param($sender) Open-FindingLink ([string]$sender.Tag) })
    $link
}
function New-FindingCard($finding) {
    $card = [Windows.Controls.Border]::new()
    $card.SetResourceReference([Windows.Controls.Border]::BackgroundProperty, 'BlockSurface')
    $card.SetResourceReference([Windows.Controls.Border]::BorderBrushProperty, 'BlockOutline')
    $card.BorderThickness = [Windows.Thickness]::new(1)
    $card.CornerRadius = [Windows.CornerRadius]::new(10)
    $card.Margin = [Windows.Thickness]::new(0,0,0,8)
    $card.Padding = [Windows.Thickness]::new(10,10,6,10)
    $card.Tag = $finding.Id
    $layout = [Windows.Controls.DockPanel]::new()
    $card.Child = $layout
    $icon = New-FindingIcon $finding 44
    $icon.Margin = [Windows.Thickness]::new(0,0,10,0)
    [Windows.Controls.DockPanel]::SetDock($icon, 'Left')
    [void]$layout.Children.Add($icon)

    $actions = [Windows.Controls.StackPanel]::new()
    $actions.Margin = [Windows.Thickness]::new(4,-2,0,0)
    [Windows.Controls.DockPanel]::SetDock($actions, 'Right')
    $pin = [Windows.Controls.Button]::new()
    $pin.Width = 27; $pin.Height = 27; $pin.Padding = [Windows.Thickness]::new(0)
    $pin.BorderBrush = [Windows.Media.Brushes]::Transparent
    $pin.FontFamily = 'Segoe UI Symbol'; $pin.FontSize = 15
    $pin.Content = if ($finding.Pinned) { '★' } else { '☆' }
    $pin.SetResourceReference([Windows.Controls.Control]::ForegroundProperty, $(if ($finding.Pinned) { 'Accent' } else { 'Muted' }))
    $pin.ToolTip = if ($finding.Pinned) { 'Прибрати з головної' } else { 'Показувати на головній' }
    [Windows.Automation.AutomationProperties]::SetName($pin, "$($pin.ToolTip): $($finding.Title)")
    $pin.Tag = $finding.Id
    $pin.Add_Click({ param($sender) Set-FindingPinned ([string]$sender.Tag) })
    $edit = New-FindingButton 'IconPencil' 'Редагувати картку' $finding.Title
    $edit.Tag = $finding.Id
    $edit.Add_Click({ param($sender) Show-FindingEditor ([string]$sender.Tag) })
    $remove = New-FindingButton 'IconTrash2' 'Видалити картку' $finding.Title
    $remove.Tag = $finding.Id
    $remove.Add_Click({ param($sender) $script:findingConfirmId = [string]$sender.Tag; Render-Findings })
    foreach ($button in $pin, $edit, $remove) { [void]$actions.Children.Add($button) }
    [void]$layout.Children.Add($actions)

    $body = [Windows.Controls.StackPanel]::new()
    $title = New-FindingText $finding.Title 14 'Ink'
    $title.FontWeight = 'SemiBold'; $title.TextWrapping = 'Wrap'
    $title.MaxHeight = 40; $title.TextTrimming = 'CharacterEllipsis'
    $title.ToolTip = $finding.Title
    [void]$body.Children.Add($title)
    $meta = if ($finding.Kind -eq 'event') { 'Подія' } else { 'Проєкт' }
    if ($finding.Date) { $meta += ' · ' + (Format-FindingDate $finding.Date) }
    $kind = New-FindingText $meta 11 'Muted'
    $kind.Margin = [Windows.Thickness]::new(0,1,0,0)
    [void]$body.Children.Add($kind)
    if ($finding.Summary) {
        # Up to three lines here; the whole text stays in the tooltip and the editor.
        $summary = New-FindingText $finding.Summary 12 'Ink'
        $summary.TextWrapping = 'Wrap'; $summary.TextTrimming = 'CharacterEllipsis'
        $summary.LineStackingStrategy = 'BlockLineHeight'; $summary.LineHeight = 16; $summary.MaxHeight = 48
        $summary.Margin = [Windows.Thickness]::new(0,5,0,0)
        $summary.ToolTip = $finding.Summary
        [void]$body.Children.Add($summary)
    }
    if ($finding.Url) { [void]$body.Children.Add((New-FindingLinkButton $finding)) }
    if ($script:findingConfirmId -ceq $finding.Id) {
        $confirm = [Windows.Controls.WrapPanel]::new()
        $confirm.Margin = [Windows.Thickness]::new(0,8,0,0)
        $question = New-FindingText 'Видалити цю картку?' 12 'Ink'
        $question.VerticalAlignment = 'Center'; $question.Margin = [Windows.Thickness]::new(0,0,8,4)
        $yes = [Windows.Controls.Button]::new()
        $yes.Style = $window.Resources['PrimaryButton']
        $yes.Content = 'Видалити'; $yes.FontSize = 12; $yes.Margin = [Windows.Thickness]::new(0,0,6,4); $yes.Tag = $finding.Id
        [Windows.Automation.AutomationProperties]::SetName($yes, "Так, видалити: $($finding.Title)")
        $yes.Add_Click({ param($sender) Remove-FindingCard ([string]$sender.Tag) })
        $no = [Windows.Controls.Button]::new()
        $no.Content = 'Скасувати'; $no.FontSize = 12; $no.Margin = [Windows.Thickness]::new(0,0,0,4)
        $no.Add_Click({ $script:findingConfirmId = ''; Render-Findings })
        foreach ($part in $question, $yes, $no) { [void]$confirm.Children.Add($part) }
        [void]$body.Children.Add($confirm)
        $card.Tag = @{ Id = $finding.Id; Confirm = $yes; Cancel = $no }
    }
    [void]$layout.Children.Add($body)
    $card
}
function Render-Findings {
    $FindingsList.Children.Clear()
    $items = @(Get-PlannerFindingsOrder $script:findings)
    foreach ($finding in $items) { [void]$FindingsList.Children.Add((New-FindingCard $finding)) }
    $FindingsEmpty.Text = if ($script:findingsError) { $script:findingsError } else { 'Тут поки порожньо. Натисни «Додати», щоб зберегти проєкт або подію з картинкою, посиланням і коротким описом.' }
    $FindingsEmpty.Visibility = if ($script:findingsError -or $items.Count -eq 0) { 'Visible' } else { 'Collapsed' }
    $projects = @($items | Where-Object Kind -EQ 'project').Count
    $TaskCount.Text = "Карток: $($items.Count)"
    $TaskCount.ToolTip = "Проєктів: $projects · Подій: $($items.Count - $projects)"
}
function New-FindingHomeRow($finding) {
    $row = [Windows.Controls.Button]::new()
    $row.BorderThickness = [Windows.Thickness]::new(0)
    $row.Padding = [Windows.Thickness]::new(4)
    $row.Margin = [Windows.Thickness]::new(0,0,0,2)
    $row.HorizontalContentAlignment = 'Stretch'
    $row.Tag = $finding.Url
    $layout = [Windows.Controls.DockPanel]::new()
    $icon = New-FindingIcon $finding 30
    $icon.Margin = [Windows.Thickness]::new(0,0,9,0)
    [Windows.Controls.DockPanel]::SetDock($icon, 'Left')
    [void]$layout.Children.Add($icon)
    if ($finding.Url) {
        $glyph = [Windows.Controls.ContentControl]::new()
        $glyph.Content = $window.Resources['IconExternalLink']
        $glyph.ContentTemplate = $window.Resources['IconGlyph']
        $glyph.Focusable = $false; $glyph.Opacity = 0.7
        $glyph.LayoutTransform = [Windows.Media.ScaleTransform]::new(0.8, 0.8)
        $glyph.Margin = [Windows.Thickness]::new(6,0,2,0)
        [Windows.Controls.DockPanel]::SetDock($glyph, 'Right')
        [void]$layout.Children.Add($glyph)
    }
    $text = [Windows.Controls.StackPanel]::new()
    $text.VerticalAlignment = 'Center'
    $title = New-FindingText $finding.Title 13 'Ink'
    $title.FontWeight = 'SemiBold'; $title.TextTrimming = 'CharacterEllipsis'
    [void]$text.Children.Add($title)
    $details = @()
    if ($finding.Date) { $details += Format-FindingDate $finding.Date 'd MMMM' }
    if ($finding.Summary) { $details += ($finding.Summary -replace '\s+', ' ') }
    if ($details.Count) {
        $line = New-FindingText ($details -join ' · ') 11 'Muted'
        $line.TextTrimming = 'CharacterEllipsis'
        [void]$text.Children.Add($line)
    }
    [void]$layout.Children.Add($text)
    $row.Content = $layout
    $tip = @($finding.Title)
    if ($finding.Summary) { $tip += $finding.Summary }
    $tip += if ($finding.Url) { $finding.Url } else { "Відкрити розділ «$findingsName»" }
    $row.ToolTip = $tip -join [Environment]::NewLine
    [Windows.Automation.AutomationProperties]::SetName($row, $(if ($finding.Url) { "Відкрити посилання: $($finding.Title)" } else { "$($finding.Title). Відкрити розділ $findingsName" }))
    $row.Add_Click({ param($sender) if ($sender.Tag) { Open-FindingLink ([string]$sender.Tag) } else { Show-PlannerView 'findings' } })
    $row
}
function Render-FindingsHome([bool]$visible) {
    $FindingsHomeList.Children.Clear()
    $items = @(Get-PlannerFindingsOrder $script:findings)
    # Pinned cards first, topped up with the newest ones: at least three rows, and up to five when more are pinned.
    $count = [Math]::Min(5, [Math]::Max(3, @($items | Where-Object Pinned).Count))
    foreach ($finding in ($items | Select-Object -First $count)) { [void]$FindingsHomeList.Children.Add((New-FindingHomeRow $finding)) }
    $FindingsHomeSection.Visibility = if ($visible -and $items.Count) { 'Visible' } else { 'Collapsed' }
}
function Update-FindingEditorImage {
    Set-FindingIconContent $FindingImageFrame $FindingTitleInput.Text $script:findingEditor.Image
    $FindingImageRemove.Visibility = if ($script:findingEditor.Image) { 'Visible' } else { 'Collapsed' }
}
function Set-FindingKind([string]$kind) {
    $FindingKindProject.IsChecked = $kind -ne 'event'
    $FindingKindEvent.IsChecked = $kind -eq 'event'
    $FindingDateRow.Visibility = if ($kind -eq 'event') { 'Visible' } else { 'Collapsed' }
}
function Clear-FindingImports([string]$keep = '') {
    foreach ($name in @($script:findingEditor.Imported)) {
        if ($name -cne $keep) { Remove-PlannerFindingImage $dataRoot $name; $script:findingImageCache.Remove($name) }
    }
    $script:findingEditor.Imported = [Collections.Generic.List[string]]::new()
}
function Show-FindingEditor([string]$id = '') {
    if ($script:findingsError) { $SaveStatus.Text = 'Розділ лише для читання: файл карток не вдалося прочитати.'; return }
    $finding = if ($id) { $script:findings | Where-Object Id -CEQ $id | Select-Object -First 1 } else { $null }
    if ($id -and -not $finding) { return }
    Clear-FindingImports
    $script:findingEditor = @{ Id = $id; Original = [string]$finding.Image; Image = [string]$finding.Image; Imported = [Collections.Generic.List[string]]::new() }
    $FindingEditorTitle.Text = if ($finding) { 'Редагувати картку' } else { 'Нова картка' }
    $FindingTitleInput.Text = [string]$finding.Title
    $FindingSummaryInput.Text = [string]$finding.Summary
    $FindingUrlInput.Text = [string]$finding.Url
    $FindingDateInput.Text = Format-FindingDate ([string]$finding.Date) 'dd.MM.yyyy'
    $FindingPinnedInput.IsChecked = $finding.Pinned -eq $true
    Set-FindingKind ([string]$finding.Kind)
    $FindingError.Text = ''
    $FindingSave.IsEnabled = $true
    Update-FindingEditorImage
    Show-PlannerView 'finding-editor'
    $FindingEditorScroll.ScrollToTop()
    [void]$FindingTitleInput.Focus()
}
function Set-FindingEditorImage([string]$sourcePath) {
    if ($sourcePath) {
        try {
            $name = Import-PlannerFindingImage $dataRoot $sourcePath
            $script:findingEditor.Imported.Add($name)
            if (-not (Get-FindingImage $name)) { throw 'The picture could not be shown.' }
        } catch {
            $FindingError.Text = 'Не вдалося використати файл. Обери картинку PNG, JPG, ICO або GIF до 10 МБ.'
            return
        }
        $script:findingEditor.Image = $name
    } else { $script:findingEditor.Image = '' }
    $FindingError.Text = ''
    Update-FindingEditorImage
}
function Close-FindingEditor {
    Clear-FindingImports
    $FindingDateMenu.IsOpen = $false
    Show-PlannerView 'findings'
}
function Save-FindingEditor {
    $editor = $script:findingEditor
    $title = ($FindingTitleInput.Text -replace '\s+', ' ').Trim()
    if (-not $title) { $FindingError.Text = 'Додай назву.'; [void]$FindingTitleInput.Focus(); return }
    try { $url = ConvertTo-PlannerFindingUrl $FindingUrlInput.Text }
    catch { $FindingError.Text = 'Посилання має бути адресою сайту, наприклад https://example.com.'; [void]$FindingUrlInput.Focus(); return }
    $kind = if ($FindingKindEvent.IsChecked -eq $true) { 'event' } else { 'project' }
    $date = ''
    $dateText = $FindingDateInput.Text.Trim()
    if ($kind -eq 'event' -and $dateText) {
        $parsed = [datetime]::MinValue
        if (-not [datetime]::TryParseExact($dateText, [string[]]@('d.M.yyyy', 'dd.MM.yyyy', 'yyyy-MM-dd'), [cultureinfo]::InvariantCulture, 'None', [ref]$parsed)) {
            $FindingError.Text = 'Дату записуй як ДД.ММ.РРРР або вибери її в календарі.'; [void]$FindingDateInput.Focus(); return
        }
        $date = $parsed.ToString('yyyy-MM-dd', [cultureinfo]::InvariantCulture)
    }
    $finding = @{ Id = $editor.Id; Kind = $kind; Title = $title; Summary = $FindingSummaryInput.Text; Url = $url; Date = $date; Image = $editor.Image; Pinned = $FindingPinnedInput.IsChecked -eq $true }
    try { $result = Set-PlannerFinding -Root $dataRoot -Items $script:findings -Finding $finding -Now (Get-PlannerNow) }
    catch { $FindingError.Text = 'Не вдалося зберегти. Усе введене залишилося в полях — спробуй ще раз.'; return }
    $script:findings = $result.Items
    Clear-FindingImports $result.Finding.Image
    if ($editor.Original -and $editor.Original -cne $result.Finding.Image) {
        Remove-PlannerFindingImage $dataRoot $editor.Original
        $script:findingImageCache.Remove($editor.Original)
    }
    Close-FindingEditor
    $SaveStatus.Text = 'Картку збережено'
}
function Set-FindingPinned([string]$id) {
    $finding = $script:findings | Where-Object Id -CEQ $id | Select-Object -First 1
    if (-not $finding -or $script:findingsError) { return }
    $next = @{} + $finding
    $next.Pinned = -not $finding.Pinned
    try { $script:findings = (Set-PlannerFinding -Root $dataRoot -Items $script:findings -Finding $next -Now (Get-PlannerNow)).Items }
    catch { $SaveStatus.Text = 'Не вдалося зберегти зміну. Спробуй ще раз.'; return }
    Render-Findings
    $SaveStatus.Text = if ($next.Pinned) { 'Картку показано на головній' } else { 'Картку прибрано з головної' }
}
function Remove-FindingCard([string]$id) {
    try { $result = Remove-PlannerFinding -Root $dataRoot -Items $script:findings -Id $id }
    catch { $SaveStatus.Text = 'Не вдалося видалити картку. Спробуй ще раз.'; return }
    $script:findings = $result.Items
    $script:findingConfirmId = ''
    if ($result.Removed.Image) { $script:findingImageCache.Remove($result.Removed.Image) }
    Render-Findings
    $SaveStatus.Text = 'Картку видалено'
}
function Show-PlanDatePicker {
    if ((Sync-ActiveDay) -eq 'blocked') { return }
    if ($script:currentView -ne 'calendar') { Show-PlannerView 'calendar' }
    $earliest = (Convert-PlannerDate $script:planner.ActiveDate).AddDays(1)
    $PlanDateCalendar.SelectedDate = $null
    $PlanDateCalendar.DisplayDateStart = $earliest
    $PlanDateCalendar.DisplayDate = $earliest
    $PlanDateCalendar.SelectedDate = $earliest
    $PlanDateMenu.IsOpen = $true
    [void]$PlanDateCalendar.Focus()
}
function Open-FuturePlan {
    if ($null -eq $PlanDateCalendar.SelectedDate) { return }
    $date = $PlanDateCalendar.SelectedDate.ToString('yyyy-MM-dd', [cultureinfo]::InvariantCulture)
    $now = Get-PlannerNow
    if ((Sync-ActiveDay $now) -eq 'blocked') { return }
    if ([string]::CompareOrdinal($date, $script:planner.ActiveDate) -le 0) {
        $SaveStatus.Text = 'Обери дату після сьогоднішньої.'
        return
    }
    try { $script:planner = New-PlannerFutureDay -Root $dataRoot -State $script:planner -Date $date -Now $now }
    catch { $SaveStatus.Text = 'Не вдалося зберегти майбутній план.'; return }
    $script:futureDate = $date
    Show-PlannerView 'future'
}
function Save-Journal([scriptblock]$choosePath = {
    $dialog = [Microsoft.Win32.SaveFileDialog]::new()
    $dialog.Title = 'Завантажити історію задач'
    $dialog.Filter = 'Історія задач JSONL (*.jsonl)|*.jsonl'
    $dialog.DefaultExt = '.jsonl'; $dialog.AddExtension = $true
    $dialog.FileName = 'lofi-task-journal-{0}.jsonl' -f $script:planner.ActiveDate
    if ($dialog.ShowDialog($window)) { $dialog.FileName }
}) {
    try {
        $path = & $choosePath
        if (-not $path) { return }
        Export-PlannerJournal -State $script:planner -Path $path
        $SaveStatus.Text = 'Історію задач збережено'
    } catch { $SaveStatus.Text = 'Не вдалося зберегти історію задач. Перевір обрану папку й назву файла.' }
}
function Show-PlannerView([string]$view) {
    Stop-TaskDrag
    if ($script:currentView -eq 'settings' -and $view -ne 'settings' -and -not (Save-PendingBlur)) { return }
    if ($view -eq 'future') {
        if ($script:futureDate -ceq $script:planner.ActiveDate) { $view = 'today' }
        elseif ($script:planner.Days[$script:futureDate].ArchivedAt) {
            $script:archiveDate = $script:futureDate
            $view = 'archive'
        }
    }
    $script:currentView = $view
    $AddMenu.IsOpen = $false
    $PlanDateMenu.IsOpen = $false
    $dayVisible = $view -in @('today', 'archive', 'future')
    $DateLabel.Visibility = if ($view -in @('calendar', 'findings')) { 'Collapsed' } else { 'Visible' }
    $TaskCount.Visibility = if ($view -in @('today', 'editor', 'findings')) { 'Visible' } else { 'Collapsed' }
    $TodayButton.Visibility = if ($view -in @('calendar', 'findings')) { 'Visible' } else { 'Collapsed' }
    $JournalButton.Visibility = if ($view -eq 'calendar') { 'Visible' } else { 'Collapsed' }
    $FindingsPanel.Visibility = if ($view -eq 'findings') { 'Visible' } else { 'Collapsed' }
    $FindingEditorPanel.Visibility = if ($view -eq 'finding-editor') { 'Visible' } else { 'Collapsed' }
    $FindingDateMenu.IsOpen = $false
    $TaskCount.ToolTip = $null
    $ProgressPanel.Visibility = if ($dayVisible) { 'Visible' } else { 'Collapsed' }
    $TaskScroll.Visibility = if ($dayVisible) { 'Visible' } else { 'Collapsed' }
    $CalendarPanel.Visibility = if ($view -eq 'calendar') { 'Visible' } else { 'Collapsed' }
    $SettingsPanel.Visibility = if ($view -eq 'settings') { 'Visible' } else { 'Collapsed' }
    $NoteEditorPanel.Visibility = if ($view -eq 'editor') { 'Visible' } else { 'Collapsed' }
    $CheckTasksButton.Visibility = if ($view -eq 'today') { 'Visible' } else { 'Collapsed' }
    $RecommendationsPanel.Visibility = if ($view -eq 'recommendations') { 'Visible' } else { 'Collapsed' }
    $AddButton.Visibility = if ($view -eq 'recommendations') { 'Collapsed' } else { 'Visible' }
    $AddButton.IsEnabled = $view -notin @('editor', 'finding-editor') -and -not ($view -eq 'findings' -and $script:findingsError)
    $AddButton.ToolTip = if ($view -eq 'future') { 'Додати до запланованого дня' } elseif ($view -eq 'findings') { "Додати картку в «$findingsName»" } else { 'Додати до сьогоднішнього планера' }
    $BackToCalendar.Visibility = if ($view -in @('archive', 'future')) { 'Visible' } else { 'Collapsed' }
    switch ($view) {
        today { Render-Day $script:planner.Days[$script:planner.ActiveDate]; $TaskScroll.ScrollToTop() }
        archive { Render-Day $script:planner.Days[$script:archiveDate] $false; $TaskScroll.ScrollToTop() }
        future {
            Render-Day $script:planner.Days[$script:futureDate]
            $DayLabel.Text = 'Заплановано'
            $TaskScroll.ScrollToTop()
        }
        calendar { $DayLabel.Text = 'Календар'; Render-Calendar }
        settings { $DayLabel.Text = 'Налаштування'; $DateLabel.Text = 'Оформлення планера' }
        'findings' { $DayLabel.Text = $findingsName; $script:findingConfirmId = ''; Render-Findings; $FindingsPanel.ScrollToTop() }
        'finding-editor' { $DayLabel.Text = $findingsName; $DateLabel.Text = 'Проєкт або подія' }
        recommendations {
            $DayLabel.Text = 'Задачі на сьогодні'
            $DateLabel.Text = 'Пропозиції Orca'
        }
        editor {
            $day = $script:planner.Days[$script:editorDate]
            $date = Convert-PlannerDate $day.Date
            $DayLabel.Text = if ($day.Date -ceq $script:planner.ActiveDate) { $culture.TextInfo.ToTitleCase($date.ToString('dddd', $culture)) } else { 'Заплановано' }
            $DateLabel.Text = $date.ToString('d MMMM yyyy', $culture)
            Update-Progress $day
            [void]$NoteInput.Focus()
        }
    }
}
function Update-OrcaPlanSelection {
    $boxes = @($RecommendationsList.Children | Where-Object { $_ -is [Windows.Controls.CheckBox] })
    $selected = @($boxes | Where-Object { $_.IsChecked -eq $true }).Count
    $alreadyAdded = @(Get-PlannerRecommendationKeys $script:planner $script:planner.ActiveDate).Count
    $remaining = [Math]::Max(0, 5 - $alreadyAdded)
    foreach ($box in $boxes) { $box.IsEnabled = $box.IsChecked -eq $true -or $selected -lt $remaining }
    $RecommendationsCount.Text = if ($remaining -eq 0) { 'На сьогодні вже додано 5 із 5' }
        elseif ($boxes.Count) { "Вибрано $selected із $remaining" } else { '' }
    $RecommendationsAdd.IsEnabled = $selected -gt 0 -and $selected -le $remaining
}
function Render-OrcaPlan {
    $RecommendationsList.Children.Clear()
    $loading = $null -ne $script:orcaPlanJob
    $RecommendationsProgress.Visibility = if ($loading) { 'Visible' } else { 'Collapsed' }
    $RecommendationsRefresh.IsEnabled = -not $loading
    $plan = $script:orcaPlanResult
    $notice = if ($loading) { 'Orca переглядає проєкти й готує задачі на сьогодні…' }
        elseif ($script:orcaPlanError) { $script:orcaPlanError }
        elseif ($plan -and $plan.Date -ceq $script:planner.ActiveDate) {
            $keys = @(Get-PlannerRecommendationKeys $script:planner $plan.Date)
            foreach ($item in $plan.Items) {
                if ($item.Key -in $keys) { continue }
                $box = [Windows.Controls.CheckBox]::new()
                $box.Tag = $item
                $row = [Windows.Controls.DockPanel]::new()
                $badge = New-PriorityBadge $item.Priority
                [void]$row.Children.Add($badge)
                $details = [Windows.Controls.StackPanel]::new()
                foreach ($text in @($item.Title, $item.Reason, "$($item.Project) · $($item.Source)")) {
                    $line = [Windows.Controls.TextBlock]::new()
                    $line.Text = $text
                    $line.TextWrapping = 'Wrap'
                    if ($details.Children.Count -eq 0) { $line.FontWeight = 'SemiBold' }
                    else {
                        $line.FontSize = 11
                        $line.Margin = [Windows.Thickness]::new(0,3,0,0)
                        $line.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, 'Muted')
                    }
                    [void]$details.Children.Add($line)
                }
                [void]$row.Children.Add($details)
                $box.Content = $row
                $box.Margin = [Windows.Thickness]::new(0,0,0,7)
                [Windows.Automation.AutomationProperties]::SetName($box, "$($item.Title). $($item.Project). $([Windows.Automation.AutomationProperties]::GetName($badge))")
                $box.Add_Checked({ Update-OrcaPlanSelection })
                $box.Add_Unchecked({ Update-OrcaPlanSelection })
                [void]$RecommendationsList.Children.Add($box)
            }
            $messages = @()
            if (-not $RecommendationsList.Children.Count) { $messages += 'Немає рекомендацій на сьогодні.' }
            if ($plan.UnavailableProjects.Count) { $messages += ('Не вдалося перевірити: ' + ($plan.UnavailableProjects -join ', ') + '.') }
            if ($plan.SkippedCount) { $messages += "Пропущено пропозицій через формат: $($plan.SkippedCount)." }
            $messages -join ' '
        } else { 'Запроси актуальні задачі на сьогодні.' }
    $RecommendationsNotice.Text = $notice
    $RecommendationsNotice.Visibility = if ($notice) { 'Visible' } else { 'Collapsed' }
    Update-OrcaPlanSelection
}
function Start-OrcaPlan {
    if ($script:orcaPlanJob) { return }
    $date = $script:planner.ActiveDate
    $script:orcaPlanResult = $null
    $script:orcaPlanError = $null
    $worker = [PowerShell]::Create()
    try {
        [void]$worker.AddScript($script:orcaPlanRunner.ToString()).AddArgument($orcaPlanModule).AddArgument($date).
            AddArgument(@(Get-PlannerRecommendationKeys $script:planner $date))
        $script:orcaPlanJob = @{ Worker = $worker; Operation = $worker.BeginInvoke(); Date = $date }
        $orcaPlanTimer.Start()
    } catch {
        $worker.Dispose()
        $script:orcaPlanError = 'Не вдалося запустити перевірку Orca. Спробуй ще раз.'
    }
    Render-OrcaPlan
}
function Complete-OrcaPlan {
    $job = $script:orcaPlanJob
    if (-not $job -or -not $job.Operation.IsCompleted) { return }
    $orcaPlanTimer.Stop()
    $script:orcaPlanJob = $null
    try {
        $result = @($job.Worker.EndInvoke($job.Operation))
        if ($job.Worker.Streams.Error.Count) { throw $job.Worker.Streams.Error[0] }
        if ($job.Date -cne (Get-PlannerDateKey (Get-PlannerNow))) {
            $script:orcaPlanError = 'Почався новий день. Онови пропозиції для нього.'
        } elseif ($result.Count -eq 1 -and $result[0].Date -ceq $job.Date) {
            $script:orcaPlanResult = $result[0]
        } else { $script:orcaPlanError = 'Orca не повернула список задач. Спробуй ще раз.' }
    } catch {
        $errorRecord = $job.Worker.Streams.Error | Select-Object -Last 1
        $script:orcaPlanError = if ($errorRecord) { $errorRecord.Exception.Message } else { $_.Exception.GetBaseException().Message }
    } finally { $job.Worker.Dispose() }
    if ($script:currentView -eq 'recommendations') { Render-OrcaPlan }
}
function Open-OrcaPlan([bool]$refresh = $false) {
    if ((Sync-ActiveDay) -eq 'blocked') { return }
    Show-PlannerView 'recommendations'
    if (-not $script:orcaPlanJob -and ($refresh -or $script:orcaPlanResult.Date -cne $script:planner.ActiveDate)) { Start-OrcaPlan }
    else { Render-OrcaPlan }
    [void]$RecommendationsBack.Focus()
}
function Save-OrcaPlanSelection {
    $now = Get-PlannerNow
    if ((Sync-ActiveDay $now) -ne 'ready' -or $script:orcaPlanResult.Date -cne $script:planner.ActiveDate) { return }
    $selected = @($RecommendationsList.Children | Where-Object { $_.IsChecked -eq $true } | ForEach-Object { $_.Tag })
    if (-not $selected.Count) { return }
    try {
        $script:planner = Add-PlannerRecommendations -Root $dataRoot -State $script:planner -Date $script:orcaPlanResult.Date -Now $now -Items $selected
    } catch {
        if ($Verify) { throw }
        $RecommendationsNotice.Text = 'Не вдалося додати вибране. Перевір доступ до папки планера та спробуй ще раз.'
        $RecommendationsNotice.Visibility = 'Visible'
        return
    }
    Show-PlannerView 'today'
    $SaveStatus.Text = "Додано задач Orca: $($selected.Count)"
}
function Sync-ActiveDay([DateTimeOffset]$now = (Get-PlannerNow)) {
    $date = Get-PlannerDateKey $now
    $order = [string]::CompareOrdinal($date, $script:planner.ActiveDate)
    if ($order -lt 0) {
        $script:clockProblem = 'Дата Windows передує активному дню. Перевір системну дату, щоб продовжити зміни.'
        $SaveStatus.Text = $script:clockProblem
        return 'blocked'
    }
    if ($order -eq 0) {
        if ($script:clockProblem) { $script:clockProblem = ''; $SaveStatus.Text = 'Зміни зберігаються автоматично' }
        return 'ready'
    }
    try {
        $script:planner = Sync-PlannerDay -Root $dataRoot -State $script:planner -Now $now
    } catch {
        $script:clockProblem = 'Не вдалося архівувати день. Планер повторить спробу.'
        $SaveStatus.Text = $script:clockProblem
        return 'blocked'
    }
    $script:clockProblem = ''
    if ([string]::CompareOrdinal($script:editorDate, $date) -lt 0) {
        if ($script:editorAction -eq 'edit_task' -and $script:editorTarget) {
            if (Find-EditorTask $script:planner.Days[$date] $script:editorTarget) {
                $script:editorDate = $date
                $NoteError.Text = 'Задачу перенесено на новий день. Зміни буде збережено в плані на сьогодні.'
            } else {
                $NoteSave.IsEnabled = $false
                $NoteError.Text = 'Задача залишилася в архіві. Текст чернетки можна скопіювати.'
            }
        } else {
            $script:editorDate = $date
            if ($NoteInput.Text) { $NoteError.Text = 'Настав новий день. Чернетку буде додано до дати, показаної вище.' }
            if ($script:editorAction -eq 'add_subtask' -and $script:planner.Days[$date].Blocks.Id -cnotcontains $script:editorTarget.BlockId) {
                $script:editorAction = 'create_task'
                $script:editorTarget = $null
                $EditorTitle.Text = 'Нова задача'
                $NoteInput.MaxLength = 10000
                $NoteInput.AcceptsReturn = $true
                $NoteError.Text = 'Блок в архіві. Чернетку можна зберегти як задачу нового дня.'
            }
        }
    }
    if ($script:currentView -in @('editor', 'calendar', 'future', 'today')) { Show-PlannerView $script:currentView }
    if ($script:currentView -eq 'recommendations') { Show-PlannerView 'today' }
    $SaveStatus.Text = 'План на сьогодні оновлено'
    return 'changed'
}
function Change-TaskRow([string]$action, $target, $box = $null) {
    $now = Get-PlannerNow
    $status = Sync-ActiveDay $now
    if ($status -ne 'ready' -or -not (Test-PlannerDayWritable $script:planner $target.Date $now ($action -ne 'delete_task'))) {
        if ($status -eq 'blocked' -and $null -ne $box) {
            $savedTask = $script:planner.Days[$target.Date].Tasks | Where-Object Id -CEQ $target.Id
            $box.IsChecked = $savedTask.IsCompleted
        }
        return
    }
    try {
        $script:planner = Invoke-PlannerChange -Root $dataRoot -State $script:planner -ExpectedDate $target.Date -Action $action -TaskId $target.Id -Now $now
        $day = $script:planner.Days[$target.Date]
        if ($action -eq 'delete_task') { Render-Day $day } else { Update-Progress $day }
        $SaveStatus.Text = if ($action -eq 'delete_task') { 'Задачу видалено' } else { 'Зміни збережено' }
    } catch {
        if ($null -ne $box) {
            $savedTask = $script:planner.Days[$target.Date].Tasks | Where-Object Id -CEQ $target.Id
            $box.IsChecked = $savedTask.IsCompleted
        }
        $SaveStatus.Text = 'Не вдалося зберегти зміни. Спробуй ще раз.'
        if ($Verify) { throw }
    }
}
function Change-BlockRow([string]$action, $target, $box = $null) {
    $now = Get-PlannerNow
    $status = Sync-ActiveDay $now
    if ($status -ne 'ready' -or -not (Test-PlannerDayWritable $script:planner $target.Date $now ($action -in @('complete', 'uncomplete')))) {
        if ($status -eq 'blocked' -and $box) { $box.IsChecked = -not $box.IsChecked }
        return $false
    }
    try {
        $script:planner = Set-PlannerBlock -Root $dataRoot -State $script:planner -Date $target.Date -Now $now -Action $action -BlockId $target.BlockId -TaskId $target.Id
        if ($action -ne 'toggle') { Render-Day $script:planner.Days[$target.Date] }
        $SaveStatus.Text = 'Зміни блоку збережено'
        return $true
    } catch {
        if ($box) { $box.IsChecked = -not $box.IsChecked }
        $SaveStatus.Text = 'Не вдалося зберегти зміни блоку.'
        if ($Verify) { throw }
        return $false
    }
}
function Find-EditorTask($day, $target) {
    $tasks = $day.Tasks
    if ($target.BlockId) {
        $block = $day.Blocks | Where-Object Id -CEQ $target.BlockId | Select-Object -First 1
        $tasks = $block.Subtasks
    }
    $tasks | Where-Object Id -CEQ $target.Id | Select-Object -First 1
}
function Show-Editor([string]$action, $target = $null) {
    $now = Get-PlannerNow
    if ((Sync-ActiveDay $now) -eq 'blocked') { return }
    $date = if ($target) { $target.Date } elseif ($script:currentView -eq 'future') { $script:futureDate } else { $script:planner.ActiveDate }
    if (-not (Test-PlannerDayWritable $script:planner $date $now)) { return }
    $sameEditor = $date -ceq $script:editorDate -and $action -eq $script:editorAction -and
        $target.BlockId -ceq $script:editorTarget.BlockId -and $target.Id -ceq $script:editorTarget.Id
    if ($action -eq 'edit_task') {
        $task = Find-EditorTask $script:planner.Days[$date] $target
        if ($null -eq $task) { return }
        if (-not $sameEditor) {
            $NoteInput.Text = $task.Text
            $NoteInput.CaretIndex = $NoteInput.Text.Length
        }
    } elseif (-not $sameEditor) {
        $NoteInput.Clear()
    }
    $script:editorAction = $action
    $script:editorTarget = $target
    $script:editorDate = $date
    $EditorTitle.Text = switch ($action) {
        create_task { 'Нова задача' }
        edit_task { if ($target.BlockId) { 'Редагувати підзадачу' } else { 'Редагувати задачу' } }
        create_block { 'Новий блок' }
        add_subtask { 'Нова підзадача' }
        default { 'Нова нотатка' }
    }
    $NoteInput.MaxLength = if ($action -eq 'create_block') { 160 } elseif ($target.BlockId) { 1000 } else { 10000 }
    $NoteInput.AcceptsReturn = $action -ne 'create_block'
    $NoteInput.ToolTip = 'Введи текст'
    $NoteSave.IsEnabled = $true
    $NoteError.Text = ''
    Show-PlannerView 'editor'
}
function Close-Editor {
    $NoteInput.Clear(); $NoteError.Text = ''
    if ($script:editorAction -eq 'edit_task') { $script:editorTarget = $null }
    if ([string]::CompareOrdinal($script:editorDate, $script:planner.ActiveDate) -le 0) { Show-PlannerView 'today' }
    else {
        $script:futureDate = $script:editorDate
        Show-PlannerView 'future'
    }
}
function Save-Editor {
    $now = Get-PlannerNow
    if ((Sync-ActiveDay $now) -ne 'ready' -or -not $NoteSave.IsEnabled) { return }
    $value = $NoteInput.Text.Trim()
    if ([string]::IsNullOrWhiteSpace($value)) { $NoteError.Text = 'Спершу введи текст.'; return }
    try {
        if ($script:editorAction -eq 'edit_task') {
            $script:planner = Edit-PlannerTask -Root $dataRoot -State $script:planner -Date $script:editorDate -Now $now `
                -TaskId $script:editorTarget.Id -BlockId $script:editorTarget.BlockId -Text $value
        } elseif ($script:editorAction -in @('create_block', 'add_subtask')) {
            $action = if ($script:editorAction -eq 'create_block') { 'create' } else { 'add' }
            $script:planner = Set-PlannerBlock -Root $dataRoot -State $script:planner -Date $script:editorDate -Now $now -Action $action -Text $value -BlockId $script:editorTarget.BlockId
        } else {
            $script:planner = Invoke-PlannerChange -Root $dataRoot -State $script:planner -ExpectedDate $script:editorDate -Action $script:editorAction -Text $value -Now $now
        }
    } catch { $NoteError.Text = 'Не вдалося зберегти. Текст залишився у полі — спробуй ще раз.'; return }
    Close-Editor
    $SaveStatus.Text = 'Зміни збережено'
    if ($script:editorAction -eq 'create_note') { $window.UpdateLayout(); $TaskScroll.ScrollToEnd() }
}
function Update-PlannerInbox {
    $now = Get-PlannerNow
    if ((Sync-ActiveDay $now) -eq 'blocked') { return }
    try { $result = Receive-PlannerBlock -Root $dataRoot -State $script:planner -Now $now }
    catch { $SaveStatus.Text = 'Не вдалося відкрити чергу імпорту блоків.'; return }
    $script:planner = $result.State
    if ($result.Imported) {
        if ($script:currentView -eq 'today' -and $result.ImportedDates -contains $script:planner.ActiveDate) { Render-Day $script:planner.Days[$script:planner.ActiveDate] }
        elseif ($script:currentView -eq 'future' -and $result.ImportedDates -contains $script:futureDate) {
            Render-Day $script:planner.Days[$script:futureDate]
            $DayLabel.Text = 'Заплановано'
        }
        elseif ($script:currentView -eq 'calendar') { Render-Calendar }
        elseif ($script:currentView -eq 'editor' -and $result.ImportedDates -contains $script:editorDate) { Update-Progress $script:planner.Days[$script:editorDate] }
        $SaveStatus.Text = "Імпортовано блоків: $($result.Imported)"
    }
    if ($result.Rejected) { $SaveStatus.Text = "Імпорт відхилено: $($result.Rejection)" }
    if ($result.Error) { $SaveStatus.Text = 'Імпорт блоків буде повторено. Перевір доступ до папки даних.' }
}
function New-PlannerDayTimer([TimeSpan]$interval) {
    $timer = [Windows.Threading.DispatcherTimer]::new()
    $timer.Interval = $interval
    $timer.Add_Tick({ Update-PlannerInbox })
    $timer
}
function Read-BackgroundImage([string]$path) {
    $stream = [IO.File]::Open($path, 'Open', 'Read', 'Read')
    try {
        $decoder = [Windows.Media.Imaging.BitmapDecoder]::Create($stream, 'PreservePixelFormat', 'None')
        $extension = if ($decoder -is [Windows.Media.Imaging.PngBitmapDecoder]) { 'png' }
            elseif ($decoder -is [Windows.Media.Imaging.JpegBitmapDecoder]) { 'jpg' }
            else { throw 'The image must be PNG or JPEG.' }
        $width = $decoder.Frames[0].PixelWidth
        $height = $decoder.Frames[0].PixelHeight
        $stream.Position = 0
        $bitmap = [Windows.Media.Imaging.BitmapImage]::new()
        $bitmap.BeginInit()
        $bitmap.CacheOption = 'OnLoad'
        $bitmap.StreamSource = $stream
        if ($width -ge $height -and $width -gt 2000) { $bitmap.DecodePixelWidth = 2000 }
        elseif ($height -gt 2000) { $bitmap.DecodePixelHeight = 2000 }
        $bitmap.EndInit()
        $bitmap.Freeze()
        @{ Bitmap = $bitmap; Extension = $extension }
    } finally { $stream.Dispose() }
}
function Update-BackgroundBounds {
    $radius = $Paper.CornerRadius.TopLeft
    $BackgroundLayer.Clip = [Windows.Media.RectangleGeometry]::new([Windows.Rect]::new(0,0,$Paper.ActualWidth,$Paper.ActualHeight), $radius, $radius)
}
function Update-BackgroundEffect {
    $value = if ($null -ne $script:pendingBlur) { $script:pendingBlur } else { $script:prefs.BackgroundBlur }
    $BlurValue.Text = [string]$value
    if ($value -eq 0 -or $null -eq $BackgroundPhoto.Source) { $BackgroundPhoto.Effect = $null; return }
    if ($null -eq $BackgroundPhoto.Effect) { $BackgroundPhoto.Effect = [Windows.Media.Effects.BlurEffect]::new() }
    $BackgroundPhoto.Effect.Radius = $value * 0.4
}
function Show-Background($bitmap) {
    $BackgroundPhoto.Source = $bitmap
    $BackgroundLayer.Visibility = if ($null -ne $bitmap) { 'Visible' } else { 'Collapsed' }
    $BlurControls.Visibility = $BackgroundLayer.Visibility
    $BackgroundRemove.Visibility = if ($script:prefs.BackgroundImage) { 'Visible' } else { 'Collapsed' }
    $script:loadingBlur = $true
    try { $BlurSlider.Value = $script:prefs.BackgroundBlur } finally { $script:loadingBlur = $false }
    Update-BackgroundEffect
    Apply-Appearance
}
function Restore-Background {
    $bitmap = $null
    $notice = $false
    if ($script:prefs.BackgroundImage) {
        try { $bitmap = (Read-BackgroundImage (Join-Path $backgroundRoot $script:prefs.BackgroundImage)).Bitmap }
        catch { $notice = $true }
    }
    Show-Background $bitmap
    if ($notice) { $SaveStatus.Text = 'Фонову картинку не знайдено або пошкоджено. Використано колір полотна.' }
}
function Save-PendingBlur {
    $blurTimer.Stop()
    if ($null -eq $script:pendingBlur) { return $true }
    $next = $script:prefs.Clone()
    $next.BackgroundBlur = $script:pendingBlur
    try { Write-Preferences $next }
    catch { $SaveStatus.Text = 'Не вдалося зберегти розмиття. Спробуй ще раз.'; return $false }
    $script:prefs = $next
    $script:pendingBlur = $null
    $SaveStatus.Text = 'Розмиття збережено'
    $true
}
function Set-BackgroundImage([string]$sourcePath) {
    $old = $script:prefs.BackgroundImage
    $next = $script:prefs.Clone()
    if ($null -ne $script:pendingBlur) { $next.BackgroundBlur = $script:pendingBlur }
    $bitmap = $null
    $copied = $null
    $temp = $null
    try {
        $next.BackgroundImage = $null
        if ($sourcePath) {
            [void][IO.Directory]::CreateDirectory($backgroundRoot)
            $key = [guid]::NewGuid().ToString('N')
            $temp = Join-Path $backgroundRoot ('.lofi-' + $key + '.tmp')
            [IO.File]::Copy($sourcePath, $temp)
            $loaded = Read-BackgroundImage $temp
            $next.BackgroundImage = "$key.$($loaded.Extension)"
            $copied = Join-Path $backgroundRoot $next.BackgroundImage
            [IO.File]::Move($temp, $copied)
            $bitmap = $loaded.Bitmap
        }
        Write-Preferences $next
    } catch {
        Remove-BackgroundFile $copied
        $SaveStatus.Text = 'Не вдалося зберегти фон. Обери файл PNG або JPEG і перевір доступ до папки.'
        return
    } finally {
        Remove-BackgroundFile $temp
    }
    $blurTimer.Stop()
    $script:prefs = $next
    $script:pendingBlur = $null
    Show-Background $bitmap
    if ($old) { Remove-BackgroundFile (Join-Path $backgroundRoot $old) }
    $SaveStatus.Text = if ($sourcePath) { 'Фонову картинку збережено' } else { 'Фонову картинку прибрано' }
}
function Remove-BackgroundFile([string]$path) {
    if ($path) { try { [IO.File]::Delete($path) } catch { Write-Verbose "Could not remove unused background file: $($_.Exception.Message)" } }
}
function Get-PlannerIconPath([string]$key) {
    if ($plannerIconPresets.Contains($key)) { Join-Path $plannerIconRoot "$key.ico" } else { Join-Path $customIconRoot $key }
}
function New-IconChoice([string]$key, [string]$label) {
    $button = [Windows.Controls.Button]::new()
    $button.Width = 46; $button.Height = 46; $button.Padding = [Windows.Thickness]::new(0); $button.Margin = [Windows.Thickness]::new(0,0,6,6)
    $button.Tag = $key; $button.ToolTip = $label
    [Windows.Automation.AutomationProperties]::SetName($button, "Іконка: $label")
    $image = [Windows.Controls.Image]::new(); $image.Width = 30; $image.Height = 30
    [Windows.Media.RenderOptions]::SetBitmapScalingMode($image, 'HighQuality')
    try { $image.Source = Get-PlannerIconPreview (Read-PlannerIcon (Get-PlannerIconPath $key)) 64 } catch { $button.Content = '?' }
    if ($image.Source) { $button.Content = $image }
    if ($key -ceq $script:prefs.AppIcon) {
        $button.SetResourceReference([Windows.Controls.Control]::BorderBrushProperty, 'Accent')
        $button.BorderThickness = [Windows.Thickness]::new(2)
        $button.ToolTip = "$label (вибрано)"
    }
    $button.Add_Click({ param($sender) Set-PlannerIcon ([string]$sender.Tag) })
    $button
}
function Render-IconChoices {
    $IconChoices.Children.Clear()
    foreach ($key in $plannerIconPresets.Keys) { [void]$IconChoices.Children.Add((New-IconChoice $key $plannerIconPresets[$key])) }
    if (-not $plannerIconPresets.Contains($script:prefs.AppIcon)) { [void]$IconChoices.Children.Add((New-IconChoice $script:prefs.AppIcon 'Свій файл')) }
    $IconReset.IsEnabled = $script:prefs.AppIcon -cne 'planner'
}
function Apply-PlannerIcon {
    $path = Get-PlannerIconPath $script:prefs.AppIcon
    try { $decoder = Read-PlannerIcon $path }
    catch {
        $path = Get-PlannerIconPath 'planner'
        $decoder = Read-PlannerIcon $path
        $SaveStatus.Text = 'Іконку планера не знайдено або пошкоджено. Показано стандартну.'
    }
    # A frame from the icon decoder lets WPF pick the matching size for the taskbar, Alt+Tab and title.
    $window.Icon = $decoder.Frames[0]
    $script:plannerIconPath = $path
    try {
        Set-PlannerWindowIdentity -Handle $script:windowHandle -AppId $plannerAppId -Command ('"' + $powershellExe + '" ' + $relaunchArguments) -Name 'Lofi Planner' -IconPath $path -Refresh:$script:identityApplied
        # The taskbar keeps the first icon of a running button; re-adding the button shows the new one without a restart.
        if ($script:identityApplied -and $window.IsVisible) { $window.ShowInTaskbar = $false; $window.ShowInTaskbar = $true }
        $script:identityApplied = $true
    } catch { if ($Verify) { throw }; Write-Verbose "Could not set the taskbar identity: $($_.Exception.Message)" }
    Render-IconChoices
}
function Sync-PlannerShortcuts {
    try { Update-PlannerShortcuts -Folders $script:shortcutFolders -IconPath $script:plannerIconPath -AppId $plannerAppId -ScriptPaths $plannerScriptPaths }
    catch { Write-Verbose "Could not update planner shortcuts: $($_.Exception.Message)"; 0 }
}
function Set-PlannerIcon([string]$key, [string]$sourcePath = '') {
    $old = $script:prefs.AppIcon
    if (-not $sourcePath -and $key -ceq $old) { return }
    $created = $null
    try {
        if ($sourcePath) {
            $bytes = ConvertTo-PlannerIconFromImage $sourcePath
            [void][IO.Directory]::CreateDirectory($customIconRoot)
            $key = [guid]::NewGuid().ToString('N') + '.ico'
            $created = Join-Path $customIconRoot $key
            [IO.File]::WriteAllBytes($created, $bytes)
        }
        [void](Read-PlannerIcon (Get-PlannerIconPath $key))
        $next = $script:prefs.Clone()
        $next.AppIcon = $key
        Write-Preferences $next
    } catch {
        Remove-BackgroundFile $created
        $SaveStatus.Text = if ($sourcePath) { 'Не вдалося використати файл. Обери іконку ICO або картинку PNG.' } else { 'Не вдалося змінити іконку. Перевір доступ до папки планера.' }
        return
    }
    $script:prefs = $next
    Apply-PlannerIcon
    $updated = Sync-PlannerShortcuts
    if ($old -cmatch '\.ico$' -and $old -cne $key) { Remove-BackgroundFile (Join-Path $customIconRoot $old) }
    $SaveStatus.Text = if ($updated -gt 0) { "Іконку змінено. Оновлено ярликів: $updated" } else { 'Іконку планера змінено' }
}
function New-DesktopPlannerShortcut {
    $path = Join-Path $script:desktopFolder 'Lofi Planner.lnk'
    try {
        if ([IO.File]::Exists($path) -and -not (Test-PlannerShortcut (Read-PlannerShortcut $path) $plannerAppId $plannerScriptPaths)) {
            $SaveStatus.Text = 'На робочому столі вже є інший ярлик «Lofi Planner». Його не змінено.'
            return
        }
        New-PlannerShortcut -Path $path -Target $powershellExe -Arguments $relaunchArguments -WorkingDirectory (Split-Path $plannerLauncher -Parent) `
            -IconPath $script:plannerIconPath -AppId $plannerAppId -Description 'Lofi custom planner'
        $SaveStatus.Text = 'Ярлик «Lofi Planner» є на робочому столі. Його можна закріпити на панелі задач.'
    } catch { $SaveStatus.Text = 'Не вдалося створити ярлик на робочому столі.' }
}
function Get-ContrastForeground([Windows.Media.Color]$color) {
    $linear = @(foreach ($channel in @($color.R, $color.G, $color.B)) {
        $value = $channel / 255.0
        if ($value -le 0.04045) { $value / 12.92 }
        else { [Math]::Pow(($value + 0.055) / 1.055, 2.4) }
    })
    $luminance = 0.2126 * $linear[0] + 0.7152 * $linear[1] + 0.0722 * $linear[2]
    if ($luminance -gt 0.179) { '#000000' } else { '#FFFFFF' }
}
function New-ThemeLayer([Windows.Media.Color]$color, [double]$shade, [byte]$alpha) {
    $tone = [Windows.Media.Color]::FromArgb($alpha,
        [byte]($color.R * $shade), [byte]($color.G * $shade), [byte]($color.B * $shade))
    [Windows.Media.SolidColorBrush]::new($tone)
}
function Apply-Appearance {
    $canvasHex = if ($script:prefs.Theme -eq 'Dark') { $script:prefs.DarkCanvas } else { $script:prefs.LightCanvas }
    $canvasColor = [Windows.Media.ColorConverter]::ConvertFromString($canvasHex)
    $bright = (0.2126*$canvasColor.R + 0.7152*$canvasColor.G + 0.0722*$canvasColor.B) -gt 140
    $window.Resources['Canvas'] = Brush $canvasHex
    $window.Resources['Accent'] = Brush $script:prefs.Accent
    $accentColor = [Windows.Media.ColorConverter]::ConvertFromString($script:prefs.Accent)
    $window.Resources['BlockSurface'] = New-ThemeLayer $canvasColor 0.84 $(if ($bright) { 214 } else { 176 })
    $window.Resources['BlockOutline'] = New-ThemeLayer $accentColor 1 62
    $window.Resources['DragSurface'] = New-ThemeLayer $canvasColor 0.81 $(if ($bright) { 238 } else { 220 })
    $window.Resources['DragOutline'] = New-ThemeLayer $accentColor 1 154
    $accentInk = Brush (Get-ContrastForeground $accentColor)
    $window.Resources['Tick'] = $accentInk
    $window.Resources['OnAccent'] = $accentInk
    # Warm amber for work finished from earlier days; it stays distinct from the usual pink or blue accents.
    $carriedHex = if ($bright) { '#B45309' } else { '#F5A524' }
    $window.Resources['Carried'] = Brush $carriedHex
    $window.Resources['CarriedTick'] = Brush (Get-ContrastForeground ([Windows.Media.ColorConverter]::ConvertFromString($carriedHex)))
    if ($bright) {
        $window.Resources['Ink'] = Brush '#24202D'; $window.Resources['Muted'] = Brush '#746A80'; $window.Resources['Line'] = Brush '#C5BBCE'; $window.Resources['Soft'] = Brush '#EAE5F0'
        $window.Resources['UtilitySurface'] = Brush '#EFEAF4'
        $window.Resources['PriorityUrgent'] = Brush '#A32E43'; $window.Resources['PriorityHigh'] = Brush '#904211'
        $window.Resources['PriorityMedium'] = Brush '#694095'; $window.Resources['PriorityLow'] = Brush '#32674D'
        if ($BackgroundPhoto.Source) { $window.Resources['Muted'] = Brush '#494153'; $window.Resources['Line'] = Brush '#6A6075' }
    } else {
        $window.Resources['Ink'] = Brush '#F5F0FA'; $window.Resources['Muted'] = Brush '#B0A5BC'; $window.Resources['Line'] = Brush '#64576F'; $window.Resources['Soft'] = Brush '#302936'
        $window.Resources['UtilitySurface'] = Brush '#24212D'
        $window.Resources['PriorityUrgent'] = Brush '#FFA6AD'; $window.Resources['PriorityHigh'] = Brush '#FFC390'
        $window.Resources['PriorityMedium'] = Brush '#DEC1FC'; $window.Resources['PriorityLow'] = Brush '#B8D5C6'
        if ($BackgroundPhoto.Source) { $window.Resources['Muted'] = Brush '#DED6E7'; $window.Resources['Line'] = Brush '#AEA1BB' }
    }
    $gradient = [Windows.Media.LinearGradientBrush]::new()
    $gradient.StartPoint = [Windows.Point]::new(0,0); $gradient.EndPoint = [Windows.Point]::new(1,1)
    $gradient.GradientStops.Add([Windows.Media.GradientStop]::new([Windows.Media.ColorConverter]::ConvertFromString('#55FFFFFF'),0))
    $gradient.GradientStops.Add([Windows.Media.GradientStop]::new([Windows.Media.ColorConverter]::ConvertFromString('#60' + $script:prefs.Accent.Substring(1)),0.4))
    $gradient.GradientStops.Add([Windows.Media.GradientStop]::new([Windows.Media.ColorConverter]::ConvertFromString('#25FFFFFF'),0.7))
    $gradient.GradientStops.Add([Windows.Media.GradientStop]::new([Windows.Media.ColorConverter]::ConvertFromString('#80' + $script:prefs.Accent.Substring(1)),1))
    $Glass.BorderBrush = $gradient
    $Glass.Background = Brush ('#18' + $script:prefs.Accent.Substring(1))
    $Glass.Effect.Color = $accentColor
    $Glass.CornerRadius = [Windows.CornerRadius]::new($(if ($script:prefs.Rounded) { 22 } else { 0 }))
    $Paper.CornerRadius = [Windows.CornerRadius]::new($(if ($script:prefs.Rounded) { 18 } else { 0 }))
    $lowerRadius = $Paper.CornerRadius.BottomRight
    $UtilityBar.CornerRadius = [Windows.CornerRadius]::new(0,0,$lowerRadius,$lowerRadius)
    Update-BackgroundBounds
    $RoundedToggle.IsChecked = $script:prefs.Rounded
    $KeepOnTop.IsChecked = $script:prefs.Topmost; $window.Topmost = $script:prefs.Topmost
    $themeIcon = if ($script:prefs.Theme -eq 'Dark') { 'IconSun' } else { 'IconMoon' }
    $ThemeButton.Content = $window.Resources[$themeIcon]
    $AccentValue.Text = $script:prefs.Accent; $CanvasValue.Text = $canvasHex
}
function Choose-Color([bool]$isAccent) {
    $key = if ($isAccent) { 'Accent' } elseif ($script:prefs.Theme -eq 'Dark') { 'DarkCanvas' } else { 'LightCanvas' }
    $dialog = [Windows.Forms.ColorDialog]::new()
    $dialog.FullOpen = $true; $dialog.Color = [Drawing.ColorTranslator]::FromHtml($script:prefs[$key])
    $wasTopmost = $window.Topmost; $window.Topmost = $false
    try {
        if ($dialog.ShowDialog() -eq [Windows.Forms.DialogResult]::OK) {
            $script:prefs[$key] = '#{0:X2}{1:X2}{2:X2}' -f $dialog.Color.R,$dialog.Color.G,$dialog.Color.B
            Apply-Appearance; Save-Preferences
        }
    } finally { $dialog.Dispose(); $window.Topmost = $wasTopmost; $window.Activate() | Out-Null }
}
$ThemeButton.Add_Click({ $script:prefs.Theme = if ($script:prefs.Theme -eq 'Dark') { 'Light' } else { 'Dark' }; Apply-Appearance; Save-Preferences })
$SettingsButton.Add_Click({
    if ($script:currentView -eq 'settings') { Show-PlannerView $script:settingsReturn }
    else { $script:settingsReturn = $script:currentView; Show-PlannerView 'settings' }
})
$CalendarButton.Add_Click({
    if ($script:currentView -eq 'calendar') { Show-PlannerView 'today' } else { Show-PlannerView 'calendar' }
})
$FindingsButton.Add_Click({
    if ($script:currentView -in @('findings', 'finding-editor')) { Show-PlannerView 'today' } else { Show-PlannerView 'findings' }
})
$FindingsHomeHeader.Add_Click({ Show-PlannerView 'findings' })
$FindingKindProject.Add_Click({ Set-FindingKind 'project' })
$FindingKindEvent.Add_Click({ Set-FindingKind 'event' })
$FindingTitleInput.Add_TextChanged({ if (-not $script:findingEditor.Image) { Update-FindingEditorImage } })
$FindingImageChoose.Add_Click({
    $dialog = [Microsoft.Win32.OpenFileDialog]::new()
    $dialog.Title = 'Вибрати іконку або картинку'
    $dialog.Filter = 'Картинки (*.png;*.jpg;*.jpeg;*.ico;*.gif)|*.png;*.jpg;*.jpeg;*.ico;*.gif'
    if ($dialog.ShowDialog($window)) { Set-FindingEditorImage $dialog.FileName }
})
$FindingImageRemove.Add_Click({ Set-FindingEditorImage '' })
$FindingDatePick.Add_Click({
    $parsed = [datetime]::MinValue
    $FindingDateCalendar.SelectedDate = $null
    if ([datetime]::TryParseExact($FindingDateInput.Text.Trim(), [string[]]@('d.M.yyyy', 'dd.MM.yyyy'), [cultureinfo]::InvariantCulture, 'None', [ref]$parsed)) {
        $FindingDateCalendar.SelectedDate = $parsed; $FindingDateCalendar.DisplayDate = $parsed
    } else { $FindingDateCalendar.DisplayDate = (Get-PlannerNow).Date }
    $FindingDateMenu.IsOpen = $true
    [void]$FindingDateCalendar.Focus()
})
$FindingDateCalendar.Add_SelectedDatesChanged({
    if ($null -eq $FindingDateCalendar.SelectedDate -or -not $FindingDateMenu.IsOpen) { return }
    $FindingDateInput.Text = $FindingDateCalendar.SelectedDate.ToString('dd.MM.yyyy', [cultureinfo]::InvariantCulture)
    $FindingDateMenu.IsOpen = $false
    [void]$FindingDateInput.Focus()
})
$FindingDateMenu.Add_PreviewKeyDown({
    param($sender, $eventArgs)
    if ($eventArgs.Key -eq 'Escape') { $FindingDateMenu.IsOpen = $false; [void]$FindingDatePick.Focus(); $eventArgs.Handled = $true }
})
$FindingSave.Add_Click({ Save-FindingEditor })
$FindingCancel.Add_Click({ Close-FindingEditor })
$BackToCalendar.Add_Click({ Show-PlannerView 'calendar' })
$TodayButton.Add_Click({ Show-PlannerView 'today' })
$PlanButton.Add_Click({ Show-PlanDatePicker })
$OpenPlannedDay.Add_Click({ Open-FuturePlan })
$PlanDateMenu.Add_PreviewKeyDown({
    param($sender, $eventArgs)
    if ($eventArgs.Key -eq 'Escape') { $PlanDateMenu.IsOpen = $false; [void]$PlanButton.Focus(); $eventArgs.Handled = $true }
})
$JournalButton.Add_Click({ Save-Journal })
$CheckTasksButton.Add_Click({ Open-OrcaPlan })
$CarryoverToggle.Add_Click({
    $script:prefs.CarryoverCollapsed = $CarryoverList.Visibility -eq 'Visible'
    Set-CarryoverCollapsed $script:prefs.CarryoverCollapsed
    Save-Preferences
})
$RecommendationsRefresh.Add_Click({ Open-OrcaPlan $true })
$RecommendationsBack.Add_Click({ Show-PlannerView 'today'; [void]$CheckTasksButton.Focus() })
$RecommendationsAdd.Add_Click({ Save-OrcaPlanSelection })
$AddButton.Add_Click({ if ($script:currentView -eq 'findings') { Show-FindingEditor; return }; $AddMenu.IsOpen = -not $AddMenu.IsOpen; if ($AddMenu.IsOpen) { [void]$AddTaskType.Focus() } })
$AddMenu.Add_KeyDown({ param($sender, $eventArgs) if ($eventArgs.Key -eq 'Escape') { $AddMenu.IsOpen = $false; [void]$AddButton.Focus() } })
$AddTaskType.Add_Click({ $AddMenu.IsOpen = $false; Show-Editor 'create_task' })
$AddNoteType.Add_Click({ $AddMenu.IsOpen = $false; Show-Editor 'create_note' })
$AddBlockType.Add_Click({ $AddMenu.IsOpen = $false; Show-Editor 'create_block' })
$NoteSave.Add_Click({ Save-Editor })
$NoteCancel.Add_Click({ Close-Editor })
$SettingsDone.Add_Click({ Show-PlannerView $script:settingsReturn })
$BackgroundChoose.Add_Click({
    $dialog = [Microsoft.Win32.OpenFileDialog]::new()
    $dialog.Title = 'Вибрати фонову картинку'
    $dialog.Filter = 'Зображення (*.png;*.jpg;*.jpeg)|*.png;*.jpg;*.jpeg'
    if ($dialog.ShowDialog($window)) { Set-BackgroundImage $dialog.FileName }
})
$BackgroundRemove.Add_Click({ Set-BackgroundImage '' })
$IconChoose.Add_Click({
    $dialog = [Microsoft.Win32.OpenFileDialog]::new()
    $dialog.Title = 'Вибрати іконку планера'
    $dialog.Filter = 'Іконка або PNG (*.ico;*.png)|*.ico;*.png'
    if ($dialog.ShowDialog($window)) { Set-PlannerIcon '' $dialog.FileName }
})
$IconReset.Add_Click({ Set-PlannerIcon 'planner' })
$IconShortcut.Add_Click({ New-DesktopPlannerShortcut })
$BlurSlider.Add_ValueChanged({
    if ($script:loadingBlur) { return }
    $script:pendingBlur = [int]$BlurSlider.Value
    Update-BackgroundEffect
    $blurTimer.Stop(); $blurTimer.Start()
})
$blurTimer.Add_Tick({ [void](Save-PendingBlur) })
$Paper.Add_SizeChanged({ Update-BackgroundBounds })
$window.Add_Closing({ param($sender, $eventArgs) if (-not (Save-PendingBlur)) { $eventArgs.Cancel = $true } })
$window.Add_PreviewKeyDown({
    param($sender, $eventArgs)
    if ($script:taskDrag -and $eventArgs.Key -eq 'Escape') {
        Stop-TaskDrag
        $eventArgs.Handled = $true
    }
})
$AccentButton.Add_Click({ Choose-Color $true }); $CanvasButton.Add_Click({ Choose-Color $false })
$RoundedToggle.Add_Click({ $script:prefs.Rounded = $RoundedToggle.IsChecked -eq $true; Apply-Appearance; Save-Preferences })
$KeepOnTop.Add_Click({ $script:prefs.Topmost = $KeepOnTop.IsChecked -eq $true; Apply-Appearance; Save-Preferences })
$CloseButton.Add_Click({ $window.Close() }); $MinimizeButton.Add_Click({ $window.WindowState = 'Minimized' })
$MoveHandle.Add_DragDelta({ param($sender,$eventArgs)
    $window.Left += $eventArgs.HorizontalChange
    $window.Top += $eventArgs.VerticalChange
})
$MoveHandle.Add_DragCompleted({
    $script:prefs.WindowLeft=$window.Left; $script:prefs.WindowTop=$window.Top
    Save-Preferences
})
$window.Add_SizeChanged({
    $factor = [Math]::Max(0.78,[Math]::Min(1.8,[Math]::Sqrt(($window.ActualWidth/430.0)*($window.ActualHeight/540.0))))
    $TaskScale.ScaleX = $factor; $TaskScale.ScaleY = $factor
})
foreach ($gripName in @('ResizeLeft','ResizeRight','ResizeTop','ResizeBottom','ResizeCorner')) {
    $grip = $window.FindName($gripName)
    $template = [Windows.Controls.ControlTemplate]::new([Windows.Controls.Primitives.Thumb])
    $factory = [Windows.FrameworkElementFactory]::new([Windows.Controls.Border])
    $factory.SetValue([Windows.Controls.Border]::BackgroundProperty,[Windows.Media.Brushes]::Transparent)
    $template.VisualTree = $factory; $grip.Template = $template
    $grip.Add_DragDelta({
        $direction = [string]$this.Tag
        if ($direction -in @('Right','Corner')) { $window.Width = [Math]::Max($window.MinWidth,$window.Width + $_.HorizontalChange) }
        if ($direction -in @('Bottom','Corner')) { $window.Height = [Math]::Max($window.MinHeight,$window.Height + $_.VerticalChange) }
        if ($direction -eq 'Left') { $old = $window.Width; $window.Width = [Math]::Max($window.MinWidth,$old - $_.HorizontalChange); $window.Left += $old-$window.Width }
        if ($direction -eq 'Top') { $old = $window.Height; $window.Height = [Math]::Max($window.MinHeight,$old - $_.VerticalChange); $window.Top += $old-$window.Height }
    })
}
$script:uiFailures = 0
function Register-PlannerUiFailure($exception) {
    # A failed button, timer or file action is logged and the planner stays open; saves are atomic, so data stays whole.
    $script:uiFailures++
    if ($script:uiFailures -le 20) { Write-PlannerLog ('Помилка в інтерфейсі, планер працює далі: ' + (Format-PlannerError $exception)) }
    $SaveStatus.Text = 'Сталася помилка. Планер працює далі, подробиці в planner-data\logs\planner.log'
}
$window.Dispatcher.Add_UnhandledException({
    param($sender, $eventArgs)
    Register-PlannerUiFailure $eventArgs.Exception
    # Checks keep failing loudly; the everyday planner keeps running.
    $eventArgs.Handled = -not $Verify
    # WPF does not reschedule a timer whose tick threw, so the day timer and the others are restarted here.
    foreach ($timerName in 'dayTimer', 'orcaPlanTimer', 'blurTimer', 'taskDragTimer') {
        $timer = Get-Variable -Name $timerName -Scope Script -ValueOnly -ErrorAction SilentlyContinue
        if ($timer -and $timer.IsEnabled) { $timer.Stop(); $timer.Start() }
    }
})
# Registered after the blur handler, so a cancelled close is not logged.
$window.Add_Closing({ param($sender, $eventArgs) if (-not $eventArgs.Cancel) { Write-PlannerLog 'Вікно закривається: кнопка закриття, Alt+F4 або вихід із Windows.' } })
$script:windowHandle = [Windows.Interop.WindowInteropHelper]::new($window).EnsureHandle()
Apply-PlannerIcon
Restore-Background
Show-PlannerView 'today'
[void](Sync-ActiveDay)
$area = [Windows.SystemParameters]::WorkArea
$window.Left = [Math]::Max($area.Left,$area.Right-$window.Width-20); $window.Top=$area.Top+24
if ($script:prefs.ContainsKey('WindowLeft') -and $script:prefs.ContainsKey('WindowTop')) {
    $window.Left=[Math]::Max([Windows.SystemParameters]::VirtualScreenLeft,[Math]::Min($script:prefs.WindowLeft,[Windows.SystemParameters]::VirtualScreenLeft+[Windows.SystemParameters]::VirtualScreenWidth-$window.Width))
    $window.Top=[Math]::Max([Windows.SystemParameters]::VirtualScreenTop,[Math]::Min($script:prefs.WindowTop,[Windows.SystemParameters]::VirtualScreenTop+[Windows.SystemParameters]::VirtualScreenHeight-$window.Height))
}
if ($Verify) {
    $window.Show(); $window.UpdateLayout()
    $click = [Windows.Controls.Primitives.ButtonBase]::ClickEvent
    $date = $script:planner.ActiveDate
    if ($TaskList.Children.Count -ne 0 -or $EmptyDay.Visibility -ne 'Visible') { throw 'Fresh planner must be empty.' }
    $AddButton.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    if (-not $AddMenu.IsOpen) { throw 'Add menu did not open.' }
    $AddTaskType.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $NoteInput.Text='   '
    $NoteSave.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    if ($TaskList.Children.Count -ne 0 -or -not $NoteError.Text) { throw 'Blank task validation failed.' }
    $taskText = "Підготувати `"звіт`"`nПеревірити результати"
    $NoteInput.Text = $taskText
    $NoteSave.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    if ($TaskList.Children.Count -ne 1) { throw "Task creation failed: $($NoteError.Text)" }
    $taskId = $script:planner.Days[$date].Tasks[0].Id
    $box = $TaskList.Children[0].Children[3]
    $box.IsChecked = $true; $box.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    if ($ProgressBar.Value -ne 1 -or $ProgressBar.Maximum -ne 1) { throw 'Task progress failed.' }
    $reloaded = Open-PlannerStore -Root $dataRoot -Now (Get-PlannerNow)
    if (-not $reloaded.Days[$date].Tasks[0].IsCompleted -or $reloaded.Days[$date].Tasks[0].Text -ne $taskText) { throw 'Task persistence failed.' }
    $box.IsChecked = $false; $box.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $TaskList.Children[0].Children[0].RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $reloaded = Open-PlannerStore -Root $dataRoot -Now (Get-PlannerNow)
    if ($reloaded.Days[$date].Tasks.Count -ne 0 -or ($reloaded.Events.Type -join ',') -ne 'created,completed,reopened,deleted' -or
        @($reloaded.Events | Where-Object { $_.TaskId -ne $taskId -or $_.PlanDate -ne $date -or $_.Text -ne $taskText }).Count -gt 0 -or
        @($reloaded.Events.Id | Select-Object -Unique).Count -ne 4) { throw 'Task event history failed.' }

    $AddNoteType.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $NoteInput.Text="Українська нотатка <tag> & текст`nДругий рядок"
    $NoteSave.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $savedNotes = (Open-PlannerStore -Root $dataRoot -Now (Get-PlannerNow)).Days[$date].Notes
    if ($savedNotes.Count -ne 1 -or $savedNotes[0].Text -ne "Українська нотатка <tag> & текст`nДругий рядок" -or $NotesList.Children.Count -ne 1) { throw 'Unicode multiline note save/render failed' }
    $AddNoteType.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $NoteInput.Text='Скасована нотатка'
    $NoteCancel.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    if ($script:planner.Days[$date].Notes.Count -ne 1 -or $NoteInput.Text -ne '') { throw 'Cancel note failed' }

    $stateFile = Join-Path $dataRoot 'state.json'
    $lock = [IO.File]::Open($stateFile, 'Open', 'Read', 'Read')
    try {
        $AddTaskType.RaiseEvent([Windows.RoutedEventArgs]::new($click))
        $NoteInput.Text = 'Незбережена задача'
        $NoteSave.RaiseEvent([Windows.RoutedEventArgs]::new($click))
        if (-not $NoteError.Text -or $NoteInput.Text -ne 'Незбережена задача' -or $script:planner.Events.Count -ne 4) { throw 'Write failure was not handled.' }
        $NoteCancel.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    } finally { $lock.Dispose() }

    $legacyFixture = Join-Path $PSScriptRoot 'verify-legacy'
    [void][IO.Directory]::CreateDirectory($legacyFixture)
    $legacyData = Join-Path $legacyFixture 'planner-data'
    Write-PlannerText -Path (Join-Path $legacyFixture 'completed.json') -Text '["food"]'
    Write-PlannerText -Path (Join-Path $legacyFixture 'notes.json') -Text '[{"Id":"old","Text":"Збережена нотатка","Created":"2025-08-01T09:00:00.0000000+03:00"}]'
    Write-PlannerText -Path (Join-Path $legacyFixture 'appearance.json') -Text '{"Theme":"Light"}'
    $migrated = Open-PlannerStore -Root $legacyData -Now (Get-PlannerNow) -LegacyTasks $legacyTasks
    $migratedDay = $migrated.Days[$migrated.ActiveDate]
    if ($migratedDay.Tasks.Count -ne 6 -or -not $migratedDay.Tasks[1].IsCompleted -or $migratedDay.Tasks[1].CreatedAt -or
        $migratedDay.Notes[0].Text -ne 'Збережена нотатка' -or @($migrated.Events | Where-Object Type -NE 'imported').Count -ne 0 -or
        @(Get-ChildItem -LiteralPath (Join-Path $legacyData 'legacy') -File).Count -ne 3) { throw 'Legacy migration failed.' }
    if ((Open-PlannerStore -Root $legacyData -Now (Get-PlannerNow) -LegacyTasks $legacyTasks).Events.Count -ne 6) { throw 'Repeated legacy import.' }
    $invalid = Join-Path $legacyData 'state.json'
    Write-PlannerText -Path $invalid -Text '{broken'
    $rejected = $false
    try { $null = Open-PlannerStore -Root $legacyData -Now (Get-PlannerNow) } catch { $rejected = $true }
    if (-not $rejected -or (Get-Content -LiteralPath $invalid -Raw) -ne '{broken') { throw 'Damaged data was overwritten.' }
    $oldLeft=$window.Left; $oldTop=$window.Top
    $moveArgs=[Windows.Controls.Primitives.DragDeltaEventArgs]::new(-45,25)
    $moveArgs.RoutedEvent=[Windows.Controls.Primitives.Thumb]::DragDeltaEvent
    $MoveHandle.RaiseEvent($moveArgs)
    # Windows snaps the position to device pixels, so at 125% scaling a move can land up to one DIP away.
    if ([Math]::Abs($window.Left - ($oldLeft-45)) -gt 1 -or [Math]::Abs($window.Top - ($oldTop+25)) -gt 1) { throw 'Window drag failed' }
    $endMove=[Windows.Controls.Primitives.DragCompletedEventArgs]::new(-45,25,$false)
    $endMove.RoutedEvent=[Windows.Controls.Primitives.Thumb]::DragCompletedEvent
    $MoveHandle.RaiseEvent($endMove)
    $savedPrefs=Get-Content -LiteralPath $settingsPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if ([Math]::Abs($savedPrefs.WindowLeft - $window.Left) -gt 0.01 -or [Math]::Abs($savedPrefs.WindowTop - $window.Top) -gt 0.01) { throw 'Window position persistence failed' }
    foreach ($size in @(@(430,540),@(340,420),@(860,1080))) {
        $window.Width=$size[0]; $window.Height=$size[1]; $window.UpdateLayout()
        if ($Tasks.ActualWidth -le 0 -or $NotesList.Children.Count -ne 1) { throw 'Planner layout failed' }
    }
    $window.Width=430; $window.Height=540; $window.UpdateLayout()
    $ThemeButton.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Primitives.ButtonBase]::ClickEvent))
    if ($script:prefs.Theme -ne 'Light') { throw 'Theme toggle failed' }
    $ThemeButton.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Primitives.ButtonBase]::ClickEvent))
    $RoundedToggle.IsChecked=$false; $RoundedToggle.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Primitives.ButtonBase]::ClickEvent))
    if ($Glass.CornerRadius.TopLeft -ne 0) { throw 'Square mode failed' }
    $RoundedToggle.IsChecked=$true; $RoundedToggle.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Primitives.ButtonBase]::ClickEvent))

    $CalendarButton.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    if ($CalendarCards.Children.Count -ne 0 -or $CalendarTotal.Text -notmatch '0$') { throw 'Empty calendar failed.' }
    $TodayButton.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $script:testNow = [DateTimeOffset]::Parse("${date}T23:59:00+03:00", [cultureinfo]::InvariantCulture)
    $script:plannerClock = { $script:testNow }
    foreach ($title in @('Архівна задача А', 'Архівна задача Б')) {
        $AddTaskType.RaiseEvent([Windows.RoutedEventArgs]::new($click)); $NoteInput.Text = $title
        $NoteSave.RaiseEvent([Windows.RoutedEventArgs]::new($click))
        $box = $TaskList.Children[$TaskList.Children.Count - 1].Children[3]
        $box.IsChecked = $true; $box.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    }
    $staleRow = $box
    $AddTaskType.RaiseEvent([Windows.RoutedEventArgs]::new($click)); $NoteInput.Text = 'Чернетка на межі дня'
    $script:testNow = $script:testNow.AddMinutes(1)
    $tomorrow = Get-PlannerDateKey $script:testNow
    $lock = [IO.File]::Open($stateFile, 'Open', 'Read', 'Read')
    try {
        if ((Sync-ActiveDay) -ne 'blocked' -or $script:planner.ActiveDate -ne $date) { throw 'Failed rollover changed active date.' }
    } finally { $lock.Dispose() }
    $testTimer = New-PlannerDayTimer ([TimeSpan]::FromMilliseconds(20))
    $script:verifyFrame = [Windows.Threading.DispatcherFrame]::new()
    $testTimer.Add_Tick({ $script:verifyFrame.Continue = $false })
    try { $testTimer.Start(); [Windows.Threading.Dispatcher]::PushFrame($script:verifyFrame) } finally { $testTimer.Stop() }
    if ($script:planner.ActiveDate -ne $tomorrow -or $script:planner.Days[$tomorrow].Tasks.Count -ne 0 -or
        $script:planner.Days[$tomorrow].Notes.Count -ne 0 -or $NoteInput.Text -ne 'Чернетка на межі дня' -or
        $script:editorDate -ne $tomorrow -or -not $NoteError.Text) { throw 'Automatic midnight transition or draft preservation failed.' }
    $staleRow.IsChecked = $false; $staleRow.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    if ((Get-PlannerCompletedTotal $script:planner) -ne 2 -or (Sync-ActiveDay) -ne 'ready' -or $script:planner.Days.Count -ne 2) { throw 'Rollover was not idempotent.' }
    $NoteSave.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $box = $TaskList.Children[0].Children[3]
    $box.IsChecked = $true; $box.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    if ((Get-PlannerCompletedTotal $script:planner) -ne 3) { throw 'Completed total must include current day.' }
    $box.IsChecked = $false; $box.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    if ((Get-PlannerCompletedTotal $script:planner) -ne 2) { throw 'Completed total did not reflect reopening.' }
    $box.IsChecked = $true; $box.RaiseEvent([Windows.RoutedEventArgs]::new($click))

    $CalendarButton.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $window.Width = 340; $window.Height = 420; $window.UpdateLayout()
    if ($CalendarCards.Children.Count -ne 1 -or $CalendarCards.Children[0].Tag -ne $date -or
        $CalendarTotal.Text -notmatch '3$' -or $CalendarScroll.ActualHeight -le 0 -or
        $CalendarCards.Children[0].ToolTip -notmatch '00:00') { throw 'Calendar layout, date or total failed.' }
    $calendarState = $script:planner
    $CalendarCards.Children[0].RaiseEvent([Windows.RoutedEventArgs]::new($click))
    if ($script:currentView -ne 'archive' -or $TaskList.Children.Count -ne 2 -or $TaskList.Children[0].Children.Count -ne 1 -or
        -not $TaskList.Children[0].Children[0].IsChecked -or $NotesList.Children.Count -ne 1 -or
        -not $AddButton.IsVisible -or -not $AddButton.IsEnabled -or -not [object]::ReferenceEquals($script:planner, $calendarState)) { throw 'Read-only archived planner failed.' }
    $BackToCalendar.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    if ($script:currentView -ne 'calendar') { throw 'Archive navigation failed.' }
    $TodayButton.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $window.Width = 430; $window.Height = 540

    $script:testNow = $script:testNow.AddDays(4).AddHours(9)
    $reloaded = Open-PlannerStore -Root $dataRoot -Now $script:testNow
    $script:planner = $reloaded
    if ((Sync-ActiveDay) -ne 'changed' -or $script:planner.Days.Count -ne 3 -or
        $script:planner.Days[$tomorrow].ArchivedAt -ne $script:testNow.ToString('o') -or
        (Get-PlannerCompletedTotal $script:planner) -ne 3 -or $TaskList.Children.Count -ne 0) { throw 'Startup or resume catch-up failed.' }

    $AddTaskType.RaiseEvent([Windows.RoutedEventArgs]::new($click)); $NoteInput.Text = 'Видалена виконана задача'
    $NoteSave.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $box = $TaskList.Children[0].Children[3]
    $box.IsChecked = $true; $box.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $deletedId = $box.Tag.Id
    if ((Get-PlannerCompletedTotal $script:planner) -ne 4) { throw 'Completed current task did not increase total.' }
    $TaskList.Children[0].Children[0].RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $CalendarButton.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    if ($CalendarTotal.Text -notmatch '3$' -or -not $JournalButton.IsVisible) { throw 'Calendar export button or deleted task total failed.' }
    $journalPath = Join-Path $PSScriptRoot 'lofi-task-journal-verify.jsonl'
    $beforeCancel = $SaveStatus.Text
    Save-Journal {}
    if ($SaveStatus.Text -ne $beforeCancel -or (Test-Path -LiteralPath $journalPath)) { throw 'Cancelled export changed state.' }
    Save-Journal { $journalPath }
    Save-Journal { $journalPath }
    $lines = [IO.File]::ReadAllLines($journalPath, [Text.Encoding]::UTF8)
    $decoded = @($lines | ForEach-Object { $_ | ConvertFrom-Json })
    $original = $decoded | Where-Object { $_.TaskId -eq $taskId -and $_.Type -eq 'created' }
    $currentEvents = @($decoded | Where-Object TaskId -EQ $deletedId)
    if ($decoded.Count -ne $script:planner.Events.Count -or $decoded.Count -ne $lines.Length -or $original.Text -ne $taskText -or
        ($currentEvents.Type -join ',') -ne 'created,completed,deleted' -or $currentEvents[0].PlanDate -ne $script:planner.ActiveDate -or
        $currentEvents[0].OccurredAt -notmatch '\+03:00$' -or ($decoded.PlanDate | Sort-Object -Unique).Count -ne 3) { throw 'Full UTF-8 JSONL export failed.' }
    Save-Journal { Join-Path $PSScriptRoot 'missing-folder\test.jsonl' }
    if ($SaveStatus.Text -notmatch '^Не вдалося') { throw 'Export failure was not reported.' }
    $emptyExport = Join-Path $PSScriptRoot 'empty.jsonl'
    Export-PlannerJournal -State @{ Events = @() } -Path $emptyExport
    if ((Get-Item -LiteralPath $emptyExport).Length -ne 0) { throw 'Empty journal export failed.' }
    $TodayButton.RaiseEvent([Windows.RoutedEventArgs]::new($click))

    function Write-VerificationBitmap($bitmap, [string]$path, [bool]$jpeg = $false) {
        $encoder = if ($jpeg) { [Windows.Media.Imaging.JpegBitmapEncoder]::new() } else { [Windows.Media.Imaging.PngBitmapEncoder]::new() }
        $encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bitmap))
        $stream = [IO.File]::Create($path)
        try { $encoder.Save($stream) } finally { $stream.Dispose() }
    }
    function Save-VerificationPreview([string]$name) {
        $window.UpdateLayout()
        $bitmap = [Windows.Media.Imaging.RenderTargetBitmap]::new([int]$window.Width,[int]$window.Height,96,96,[Windows.Media.PixelFormats]::Pbgra32)
        $bitmap.Render($window)
        Write-VerificationBitmap $bitmap (Join-Path $PSScriptRoot $name)
    }
    $sourceVisual = [Windows.Media.DrawingVisual]::new()
    $drawing = $sourceVisual.RenderOpen()
    try {
        $backgroundGradient = [Windows.Media.LinearGradientBrush]::new([Windows.Media.Colors]::MidnightBlue,[Windows.Media.Colors]::DarkMagenta,35)
        $drawing.DrawRectangle($backgroundGradient,$null,[Windows.Rect]::new(0,0,160,120))
        $drawing.DrawEllipse([Windows.Media.Brushes]::Goldenrod,$null,[Windows.Point]::new(110,38),28,28)
        $drawing.DrawRectangle([Windows.Media.Brushes]::Teal,$null,[Windows.Rect]::new(2,75,156,35))
    } finally { $drawing.Close() }
    $fixtureBitmap = [Windows.Media.Imaging.RenderTargetBitmap]::new(160,120,96,96,[Windows.Media.PixelFormats]::Pbgra32)
    $fixtureBitmap.Render($sourceVisual)
    $photoPng = Join-Path $PSScriptRoot 'fixture.png'
    $photoJpeg = Join-Path $PSScriptRoot 'fixture.jpeg'
    Write-VerificationBitmap $fixtureBitmap $photoPng
    Write-VerificationBitmap $fixtureBitmap $photoJpeg $true
    $SettingsButton.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    Set-BackgroundImage $photoJpeg
    if ($BackgroundLayer.Visibility -ne 'Visible' -or $script:prefs.BackgroundImage -notmatch '\.jpg$') { throw "JPEG background import failed: $($SaveStatus.Text)" }
    Set-BackgroundImage $photoPng
    if ($script:prefs.BackgroundImage -notmatch '\.png$' -or $BackgroundPhoto.Source.PixelWidth -ne 160 -or
        $BlurControls.Visibility -ne 'Visible' -or $null -ne $BackgroundPhoto.Effect) { throw "PNG background import failed: $($SaveStatus.Text)" }
    $BlurSlider.Value = 100
    if ($BackgroundPhoto.Effect.Radius -ne 40 -or $BlurValue.Text -ne '100') { throw 'Blur preview failed.' }
    $BlurSlider.Value = 0
    if ($null -ne $BackgroundPhoto.Effect) { throw 'Zero blur did not turn off the effect.' }
    $BlurSlider.Value = 35
    if ($BackgroundPhoto.Effect.Radius -ne 14 -or $BlurValue.Text -ne '35') { throw 'Intermediate blur failed.' }
    Save-VerificationPreview 'preview-settings.png'

    $shortcutDesktop = Join-Path $PSScriptRoot 'shortcut-desktop'
    $shortcutPinned = Join-Path $PSScriptRoot 'shortcut-pinned'
    foreach ($folder in $shortcutDesktop, $shortcutPinned) { [void][IO.Directory]::CreateDirectory($folder) }
    $script:desktopFolder = $shortcutDesktop
    $script:shortcutFolders = @($shortcutDesktop, $shortcutPinned)
    $foreignShortcut = Join-Path $shortcutPinned 'Other.lnk'
    New-PlannerShortcut -Path $foreignShortcut -Target $powershellExe -Arguments '-File "C:\Other\Plan.ps1"' -IconPath "$env:WINDIR\System32\shell32.dll" -AppId 'Other.App'
    $presetPaths = @($IconChoices.Children | ForEach-Object { Get-PlannerIconPath ([string]$_.Tag) })
    if ($script:prefs.AppIcon -cne 'planner' -or $IconChoices.Children.Count -ne 4 -or $IconReset.IsEnabled -or $null -eq $window.Icon -or
        $script:plannerIconPath -cne (Get-PlannerIconPath 'planner') -or @($presetPaths | Where-Object { -not (Test-Path -LiteralPath $_) }).Count) { throw 'Default planner icon was not applied.' }
    foreach ($path in $presetPaths) {
        $sizes = @((Read-PlannerIcon $path).Frames | ForEach-Object PixelWidth | Sort-Object -Unique)
        if ($sizes[0] -ne 16 -or $sizes[-1] -ne 256 -or $sizes -notcontains 32 -or $sizes -notcontains 48) { throw "Preset icon sizes are incomplete: $path" }
    }
    $IconShortcut.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $desktopShortcut = Join-Path $shortcutDesktop 'Lofi Planner.lnk'
    $savedShortcut = Read-PlannerShortcut $desktopShortcut
    if ($savedShortcut.AppId -cne $plannerAppId -or $savedShortcut.IconPath -cne $script:plannerIconPath -or
        $savedShortcut.Arguments.IndexOf($PSCommandPath, [StringComparison]::OrdinalIgnoreCase) -lt 0) { throw 'Desktop shortcut lacks the planner identity.' }
    $IconChoices.Children[2].RaiseEvent([Windows.RoutedEventArgs]::new($click))
    if ($script:prefs.AppIcon -cne 'moon' -or (Read-Preferences).AppIcon -cne 'moon' -or $script:plannerIconPath -cne (Get-PlannerIconPath 'moon') -or
        -not $IconReset.IsEnabled -or $IconChoices.Children[2].BorderThickness.Left -ne 2 -or $SaveStatus.Text -notmatch 'ярликів: 1') { throw "Preset icon choice failed: $($SaveStatus.Text)" }
    if (-not $window.ShowInTaskbar -or -not $window.IsVisible -or -not $window.Topmost) { throw 'Refreshing the taskbar icon hid the window.' }
    if ((Read-PlannerShortcut $desktopShortcut).IconPath -cne $script:plannerIconPath -or (Read-PlannerShortcut $foreignShortcut).IconPath -notmatch 'shell32') { throw 'Shortcut icons were not synced safely.' }
    $pngIcon = Join-Path $PSScriptRoot 'custom-icon.png'
    Write-VerificationBitmap $fixtureBitmap $pngIcon
    Set-PlannerIcon '' $pngIcon
    $customIcon = $script:prefs.AppIcon
    $customPath = Join-Path $customIconRoot $customIcon
    $customSizes = @((Read-PlannerIcon $customPath).Frames | ForEach-Object PixelWidth | Sort-Object -Unique)
    if ($customIcon -notmatch '^[a-f0-9]{32}\.ico$' -or (Read-Preferences).AppIcon -cne $customIcon -or $customSizes[0] -ne 16 -or $customSizes[-1] -ne 256 -or
        $IconChoices.Children.Count -ne 5 -or (Read-PlannerShortcut $desktopShortcut).IconPath -cne $customPath) { throw "PNG icon conversion failed: $($SaveStatus.Text)" }
    $script:prefs = Read-Preferences
    Apply-PlannerIcon
    if ($script:plannerIconPath -cne $customPath) { throw 'Custom icon did not persist.' }
    Set-PlannerIcon '' (Join-Path $PSScriptRoot 'assets\icons\light.ico')
    $copiedIcon = $script:prefs.AppIcon
    if ($copiedIcon -ceq $customIcon -or (Test-Path -LiteralPath $customPath) -or
        [Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $customIconRoot $copiedIcon))) -cne [Convert]::ToBase64String([IO.File]::ReadAllBytes((Get-PlannerIconPath 'light')))) { throw 'ICO import failed.' }
    $SettingsScroll.ScrollToEnd(); $IconChoices.BringIntoView()
    Save-VerificationPreview 'preview-settings-icon.png'
    Set-PlannerIcon '' $photoJpeg
    if ($script:prefs.AppIcon -cne $copiedIcon -or $SaveStatus.Text -notmatch 'ICO' -or @([IO.Directory]::GetFiles($customIconRoot)).Count -ne 1) { throw 'Invalid icon file was accepted.' }
    [IO.File]::WriteAllText((Join-Path $customIconRoot $copiedIcon), 'broken')
    Apply-PlannerIcon
    if ($script:plannerIconPath -cne (Get-PlannerIconPath 'planner') -or $null -eq $window.Icon) { throw 'Broken icon did not fall back to the default.' }
    $IconReset.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    if ($script:prefs.AppIcon -cne 'planner' -or $IconReset.IsEnabled -or @([IO.Directory]::GetFiles($customIconRoot)).Count -ne 0 -or
        (Read-PlannerShortcut $desktopShortcut).IconPath -cne (Get-PlannerIconPath 'planner')) { throw 'Resetting the icon failed.' }
    [IO.File]::WriteAllText($desktopShortcut, 'not a shortcut')
    $IconShortcut.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    if ([IO.File]::ReadAllText($desktopShortcut) -cne 'not a shortcut' -or $SaveStatus.Text -notmatch '^Не вдалося') { throw 'An unrelated desktop file was overwritten.' }
    $script:shortcutFolders = @()
    $window.Width = 340; $window.Height = 420; $window.UpdateLayout()
    $BlurSlider.BringIntoView(); $window.UpdateLayout()
    if ($SettingsScroll.ActualHeight -le 0 -or -not $SettingsDone.IsVisible -or $SettingsDone.ActualHeight -le 0) { throw 'Minimum settings layout failed.' }
    $window.Width = 430; $window.Height = 540
    $SettingsDone.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    if ($script:currentView -ne 'today' -or (Read-Preferences).BackgroundBlur -ne 35) { throw 'Leaving settings did not save blur.' }
    [IO.File]::Move($photoPng, (Join-Path $PSScriptRoot 'moved-fixture.png'))
    $storedImage = $script:prefs.BackgroundImage
    $script:prefs = Read-Preferences
    Restore-Background
    if ($script:prefs.BackgroundImage -ne $storedImage -or $BackgroundPhoto.Effect.Radius -ne 14 -or $BackgroundLayer.Visibility -ne 'Visible') { throw 'Background did not reload from its local copy.' }
    $AddTaskType.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    if (-not $NoteEditorPanel.IsVisible -or $null -ne $NoteEditorPanel.Background -or $BackgroundLayer.Visibility -ne 'Visible') {
        throw 'The task editor must leave the shared background visible around the input.'
    }
    $NoteCancel.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $badPhoto = Join-Path $PSScriptRoot 'broken.png'
    [IO.File]::WriteAllText($badPhoto, 'not an image')
    Set-BackgroundImage $badPhoto
    if ($script:prefs.BackgroundImage -ne $storedImage -or $SaveStatus.Text -notmatch '^Не вдалося' -or
        @(Get-ChildItem -LiteralPath $backgroundRoot -File).Count -ne 1) { throw 'Invalid replacement changed the background.' }
    $SaveStatus.Text = 'Зміни зберігаються автоматично'

    $CalendarButton.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $window.Width = 340; $window.Height = 420
    if ($BackgroundLayer.Visibility -ne 'Visible' -or $CalendarCards.Children[0].Tag -ne $tomorrow) { throw 'Calendar background or archive order failed.' }
    Save-VerificationPreview 'preview-calendar.png'
    $CalendarCards.Children[0].RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $ThemeButton.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    if ($script:prefs.Theme -ne 'Light' -or $BackgroundLayer.Visibility -ne 'Visible') { throw 'Light theme archive background failed.' }
    Save-VerificationPreview 'preview-archive.png'
    $ThemeButton.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $window.Width = 430; $window.Height = 540
    [IO.File]::Delete((Join-Path $backgroundRoot $storedImage))
    Restore-Background
    if ($BackgroundLayer.Visibility -ne 'Collapsed' -or $null -ne $BackgroundPhoto.Source) { throw 'Missing image did not fall back to plain canvas.' }
    $SettingsButton.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $BackgroundRemove.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $script:prefs = Read-Preferences
    Restore-Background
    if ($script:prefs.BackgroundImage -or $BackgroundRemove.Visibility -ne 'Collapsed') { throw 'Background removal did not persist.' }
    Show-PlannerView 'today'
    Save-VerificationPreview 'preview.png'

    $migrationRoot = Join-Path $PSScriptRoot 'verify-schema'
    [void][IO.Directory]::CreateDirectory($migrationRoot)
    $migrationPath = Join-Path $migrationRoot 'state.json'
    $oldDays = @{}
    foreach ($savedDay in $script:planner.Days.Values) {
        $oldDays[$savedDay.Date] = $savedDay | Select-Object Date,ArchivedAt,Tasks,Notes
    }
    $oldState = @{ SchemaVersion = 1; ActiveDate = $script:planner.ActiveDate; Days = $oldDays; Events = $script:planner.Events }
    $oldJson = ConvertTo-Json $oldState -Depth 10
    Write-PlannerText $migrationPath $oldJson
    $migrationLock = [IO.File]::Open($migrationPath, 'Open', 'Read', 'Read')
    try {
        $failed = $false
        try { $null = Open-PlannerStore -Root $migrationRoot -Now $script:testNow } catch { $failed = $true }
        if (-not $failed -or [IO.File]::ReadAllText($migrationPath) -cne $oldJson) { throw 'Failed migration changed the source.' }
    } finally { $migrationLock.Dispose() }
    for ($i = 0; $i -lt 2; $i++) {
        $newState = Open-PlannerStore -Root $migrationRoot -Now $script:testNow
        $newDay = $newState.Days[$date]
        if ($newState.SchemaVersion -ne 2 -or $newState.ActiveDate -ne $oldState.ActiveDate -or $newDay.Blocks.Count -ne 0 -or
            $newDay.Tasks[0].Id -ne $oldDays[$date].Tasks[0].Id -or $newDay.Notes[0].Text -ne $oldDays[$date].Notes[0].Text -or
            $newDay.ArchivedAt -ne $oldDays[$date].ArchivedAt -or ($newState.Events.Id -join ',') -ne ($oldState.Events.Id -join ',')) { throw 'Migration did not preserve data.' }
    }
    $backups = @(Get-ChildItem -LiteralPath $migrationRoot -Filter 'state.schema-v1.*.bak')
    if ($backups.Count -ne 2 -or @($backups | Where-Object { [IO.File]::ReadAllText($_.FullName) -cne $oldJson }).Count -ne 0) { throw 'Migration backup changed or repeated.' }

    $AddBlockType.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $NoteInput.Text = '  '
    $NoteSave.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    if (-not $NoteError.Text) { throw 'Blank block title was accepted.' }
    $NoteInput.Text = 'Перевірка блоку'
    $NoteSave.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $active = $script:planner.ActiveDate
    $manualId = $script:planner.Days[$active].Blocks[0].Id
    foreach ($taskName in @('Підзадача один','Підзадача два')) {
        $body = $BlockList.Children[0].Child.Children[1]
        $body.Children[$body.Children.Count - 1].RaiseEvent([Windows.RoutedEventArgs]::new($click))
        $NoteInput.Text = $taskName
        $NoteSave.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    }
    $body = $BlockList.Children[0].Child.Children[1]
    $subtaskGrip = $body.Children[0].Children[1]
    $window.UpdateLayout()
    Start-TaskDrag $subtaskGrip 12
    $draggedSubtask = $script:taskDrag.Row
    if (-not $script:taskDrag -or
        $subtaskGrip.Cursor -ne $window.Resources['TaskGrabCursor'] -or
        [Windows.Input.Mouse]::OverrideCursor -ne $window.Resources['TaskGrabbingCursor'] -or
        $draggedSubtask.Background.Drawing.Brush -ne $window.Resources['DragSurface'] -or
        $draggedSubtask.Background.Drawing.Pen.Brush -ne $window.Resources['DragOutline']) {
        throw 'A dragged subtask did not use the hand cursor and theme outline.'
    }
    Stop-TaskDrag
    $box = $body.Children[0].Children[3]
    $box.IsChecked = $true
    $box.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $header = $BlockList.Children[0].Child.Children[0]
    $toggle = $header.Children[1]
    if ($toggle.Content.Children[1].Text -notmatch '1/2$') { throw 'Block progress did not update.' }
    $toggle.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    if ($toggle.Tag.Body.Visibility -ne 'Collapsed' -or -not (Open-PlannerStore -Root $dataRoot -Now $script:testNow).Days[$active].Blocks[0].IsCollapsed) {
        throw 'Block did not persist collapse.'
    }
    $toggle.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $body = $toggle.Tag.Body
    $box = $body.Children[0].Children[3]
    $box.IsChecked = $false
    $box.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $BlockList.Children[0].Child.Children[1].Children[0].Children[0].RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $BlockList.Children[0].Child.Children[0].Children[0].RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $manualEvents = @($script:planner.Events | Where-Object BlockId -EQ $manualId)
    if ($BlockList.Children.Count -ne 0 -or ($manualEvents.Type -join ',') -ne 'created,created,completed,uncompleted,deleted,deleted') { throw 'Manual block lifecycle failed.' }

    $importer = Join-Path (Split-Path $PSScriptRoot -Parent) 'scripts\Add-PlannerBlock.ps1'
    $psExe = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $fixture = Join-Path $PSScriptRoot 'block-fixture.json'
    $importId = 'verify-open'
    Write-PlannerText $fixture '{"Id":"verify-open","Title":"Імпортований блок","Subtasks":[{"Text":"Зроблено","IsCompleted":true},{"Text":"У черзі"}]}'
    function Submit-VerifyBlock {
        $response = & $psExe -NoProfile -ExecutionPolicy Bypass -File $importer -File $fixture
        if ($LASTEXITCODE -ne 0) { throw "Block importer failed: $response" }
        $response
    }
    $fileBefore = [IO.File]::ReadAllText($stateFile)
    if ((Submit-VerifyBlock) -notmatch 'Queued' -or (Submit-VerifyBlock) -notmatch 'already queued' -or
        [IO.File]::ReadAllText($stateFile) -cne $fileBefore -or -not $window.IsVisible) { throw 'Importer must only queue data.' }
    $lock = [IO.File]::Open($stateFile, 'Open', 'Read', 'Read')
    try {
        Update-PlannerInbox
        if (-not (Test-Path -LiteralPath (Join-Path $dataRoot 'block-inbox\block-verify-open.json')) -or $BlockList.Children.Count -ne 0) { throw 'Failed import lost its request.' }
    } finally { $lock.Dispose() }
    $AddTaskType.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $NoteInput.Text = 'Дія користувача під час імпорту'
    $NoteSave.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $inboxTimer = New-PlannerDayTimer ([TimeSpan]::FromMilliseconds(20))
    $script:verifyFrame = [Windows.Threading.DispatcherFrame]::new()
    $inboxTimer.Add_Tick({ $script:verifyFrame.Continue = $false })
    try { $inboxTimer.Start(); [Windows.Threading.Dispatcher]::PushFrame($script:verifyFrame) } finally { $inboxTimer.Stop() }
    $blockEvents = @($script:planner.Events | Where-Object BlockId -EQ $importId)
    if ($BlockList.Children.Count -ne 1 -or $TaskList.Children.Count -ne 1 -or ($blockEvents.Type -join ',') -ne 'created,completed,created' -or
        $blockEvents[0].TaskId -ne $blockEvents[1].TaskId -or $blockEvents[0].PlanDate -ne $active -or (Get-PlannerCompletedTotal $script:planner) -ne 4) {
        throw 'Import into open planner did not preserve both changes.'
    }
    $null = Submit-VerifyBlock
    Update-PlannerInbox
    if (@($script:planner.Events | Where-Object BlockId -EQ $importId).Count -ne 3) { throw 'Repeated import duplicated events.' }

    $closedFixture = Join-Path $PSScriptRoot 'closed-fixture.json'
    Write-PlannerText $closedFixture '{"Id":"verify-closed","Title":"Після запуску","Subtasks":[]}'
    $window.Hide()
    $fixture = $closedFixture
    $null = Submit-VerifyBlock
    $script:testNow = $script:testNow.AddDays(1)
    $script:planner = Open-PlannerStore -Root $dataRoot -Now $script:testNow
    Update-PlannerInbox
    $window.Show()
    $newDate = $script:planner.ActiveDate
    $resumedDay = $script:planner.Days[$newDate]
    $archivedImport = $script:planner.Days[$active].Blocks[0]
    if (($resumedDay.Blocks.Id -join ',') -cne "$importId,verify-closed" -or
        $resumedDay.Tasks.Count -ne 1 -or $resumedDay.Tasks[0].Id -ne $script:planner.Days[$active].Tasks[0].Id -or
        $archivedImport.Id -ne $importId -or $archivedImport.Subtasks.Count -ne 2 -or
        $resumedDay.Blocks[0].Subtasks.Count -ne 1 -or $resumedDay.Blocks[0].Subtasks[0].Id -ne $archivedImport.Subtasks[1].Id -or
        (Get-PlannerCompletedTotal $script:planner) -ne 4) { throw 'Startup did not carry the original open tasks alongside the queued block.' }
    $script:planner = Open-PlannerStore -Root $dataRoot -Now $script:testNow
    $CalendarButton.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $archivedCard = $CalendarCards.Children[0]
    if ($archivedCard.Content.Children[2].Text -notmatch 'Імпортований блок.*1/2') { throw 'Calendar thumbnail omitted the block.' }
    $archivedCard.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $archivedBlock = $BlockList.Children[0].Child
    if ($archivedBlock.Children[0].Children.Count -ne 1 -or $archivedBlock.Children[1].Children[0].Children[0].IsEnabled -or
        -not $archivedBlock.Children[1].Children[0].Children[0].IsChecked) { throw 'Archive block must display the saved checkbox without editing.' }
    $archivedBlock.Children[0].Children[0].RaiseEvent([Windows.RoutedEventArgs]::new($click))
    if ($archivedBlock.Children[1].Visibility -ne 'Collapsed') { throw 'Archive block cannot collapse.' }
    Show-PlannerView 'today'
    $BlockList.Children[1].Child.Children[0].Children[0].RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $null = Submit-VerifyBlock
    Update-PlannerInbox
    if ($script:planner.Days[$newDate].Blocks.Count -ne 1) { throw 'Deleted ID was accepted again.' }
    $fixture = Join-Path $PSScriptRoot 'block-fixture.json'
    $null = Submit-VerifyBlock
    Update-PlannerInbox
    if ($script:planner.Days[$newDate].Blocks.Count -ne 1) { throw 'Earlier day ID was accepted again.' }
    $carriedBox = $BlockList.Children[0].Child.Children[1].Children[0].Children[3]
    $carriedBox.IsChecked = $true; $carriedBox.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    if ((Get-PlannerCompletedTotal $script:planner) -ne 5 -or $script:planner.Days[$active].Blocks[0].Subtasks[1].IsCompleted) {
        throw 'Completing a carried subtask did not update the total independently of the archive.'
    }
    $BlockList.Children[0].Child.Children[0].Children[0].RaiseEvent([Windows.RoutedEventArgs]::new($click))
    if ($TaskList.Children.Count -ne 0 -or $CarryoverList.Children.Count -ne 1 -or $CarryoverSection.Visibility -ne 'Visible' -or
        $TodayEmpty.Visibility -ne 'Visible' -or $CarryoverList.Children[0].Tag.Id -cne $resumedDay.Tasks[0].Id) { throw 'A carried task was not shown in the earlier-days section.' }
    $CarryoverList.Children[0].Children[0].RaiseEvent([Windows.RoutedEventArgs]::new($click))
    if ($CarryoverSection.Visibility -ne 'Collapsed' -or $TodayHeader.Visibility -ne 'Collapsed') { throw 'An empty earlier-days section stayed visible.' }
    $invalidFixture = Join-Path $PSScriptRoot 'bad-block.json'
    Write-PlannerText $invalidFixture '{"Id":"bad","Title":"Bad","Subtasks":[{"Text":"bad","IsCompleted":"false"}]}'
    $invalidResult = Start-Process -FilePath $psExe -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -File "' + $importer + '" -File "' + $invalidFixture + '"') -WindowStyle Hidden -Wait -PassThru -RedirectStandardError (Join-Path $PSScriptRoot 'bad-block.log')
    if ($invalidResult.ExitCode -eq 0 -or (Test-Path -LiteralPath (Join-Path $dataRoot 'block-inbox\block-bad.json'))) { throw 'Invalid block data was queued.' }
    Export-PlannerJournal -State $script:planner -Path $journalPath
    $subtaskJournal = @(Get-Content -LiteralPath $journalPath -Encoding UTF8 | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object BlockId -EQ $importId)
    if (($subtaskJournal.Type -join ',') -cne 'created,completed,created,completed,deleted' -or
        $subtaskJournal[3].TaskId -ne $subtaskJournal[2].TaskId -or $subtaskJournal[3].PlanDate -ne $newDate) {
        throw 'Subtask JSONL export failed across rollover.'
    }

    $window.Width = 340; $window.Height = 420
    foreach ($key in ($window.Resources.Keys | Where-Object { $window.Resources[$_] -is [Windows.Media.StreamGeometry] })) {
        $bounds = $window.Resources[$key].Bounds
        if ($bounds.IsEmpty -or $bounds.Left -lt 0 -or $bounds.Top -lt 0 -or $bounds.Right -gt 24 -or $bounds.Bottom -gt 24) {
            throw "Icon $key has geometry outside its viewport."
        }
    }
    foreach ($viewName in @('today','calendar','settings')) {
        Show-PlannerView $viewName
        $window.UpdateLayout()
        if (-not $AddButton.IsVisible -or -not $AddButton.IsEnabled -or $AddButton.ActualWidth -lt 85 -or
            $AddButton.ActualHeight -lt 34 -or [Math]::Abs($UtilityBar.ActualWidth - $Paper.ActualWidth) -gt 0.5) {
            throw "The add button or bottom bar does not fit $viewName at minimum size."
        }
        $settingsPosition = $SettingsButton.TranslatePoint([Windows.Point]::new(0,0), $UtilityBar)
        $pinPosition = $KeepOnTop.TranslatePoint([Windows.Point]::new(0,0), $UtilityBar)
        if (-not $SettingsButton.IsVisible -or -not $KeepOnTop.IsVisible -or $settingsPosition.X -le $pinPosition.X -or
            $settingsPosition.X + $SettingsButton.ActualWidth -gt $UtilityBar.ActualWidth) { throw 'Footer controls did not fit on the right.' }
    }
    $keepOnTopBefore = $window.Topmost
    $KeepOnTop.IsChecked = -not $keepOnTopBefore
    $KeepOnTop.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    if ($window.Topmost -eq $keepOnTopBefore -or (Read-Preferences).Topmost -ne $window.Topmost) { throw 'Footer pin did not persist.' }
    $KeepOnTop.IsChecked = $keepOnTopBefore
    $KeepOnTop.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    Show-PlannerView 'calendar'
    $AddButton.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    if (-not $AddMenu.IsOpen) { throw 'Add menu did not open from calendar.' }
    $AddBlockType.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    if ($script:currentView -ne 'editor' -or $script:editorDate -ne $newDate -or $AddButton.IsEnabled) { throw 'Calendar add did not target the open day.' }
    $NoteCancel.RaiseEvent([Windows.RoutedEventArgs]::new($click))

    # The same WPF controls and an injected local clock exercise the new date flow.
    Show-PlannerView 'calendar'
    $PlanButton.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    if (-not $PlanDateMenu.IsOpen -or $PlanDateCalendar.DisplayDateStart -ne $script:testNow.Date.AddDays(1)) {
        throw 'Plan did not open with today and earlier dates unavailable.'
    }
    $plannedDate = Get-PlannerDateKey ($script:testNow.AddDays(1))
    $OpenPlannedDay.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    if ($script:currentView -ne 'future' -or $script:futureDate -ne $plannedDate -or $script:planner.SchemaVersion -ne 3 -or
        $script:planner.ActiveDate -ne $newDate -or @(Get-ChildItem -LiteralPath $dataRoot -Filter 'state.schema-v2.*.bak').Count -ne 1) {
        throw 'Future plan creation or schema backup failed.'
    }
    foreach ($item in @(
        @{ Button = $AddTaskType; Text = 'Запланована задача' }
        @{ Button = $AddTaskType; Text = 'Невиконана задача' }
        @{ Button = $AddNoteType; Text = 'Запланована нотатка' }
        @{ Button = $AddBlockType; Text = 'Запланований блок' }
    )) {
        $item.Button.RaiseEvent([Windows.RoutedEventArgs]::new($click))
        $NoteInput.Text = $item.Text
        $NoteSave.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    }
    $body = $BlockList.Children[0].Child.Children[1]
    $body.Children[0].RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $NoteInput.Text = 'Запланована підзадача'
    $NoteSave.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $futureEdits = @(
        @{ Subtask = $false; Before = 'Запланована задача'; After = 'Уточнена запланована задача' }
        @{ Subtask = $true; Before = 'Запланована підзадача'; After = 'Уточнена запланована підзадача' }
    )
    foreach ($edit in $futureEdits) {
        $row = if ($edit.Subtask) { $BlockList.Children[0].Child.Children[1].Children[0] } else { $TaskList.Children[0] }
        $row.Children[1].RaiseEvent([Windows.RoutedEventArgs]::new($click))
        if ($script:currentView -ne 'editor' -or $script:editorDate -ne $plannedDate -or $NoteInput.Text -cne $edit.Before) {
            throw 'Future task editor did not open the selected task.'
        }
        $NoteInput.Text = $edit.After
        $NoteSave.RaiseEvent([Windows.RoutedEventArgs]::new($click))
        if ($script:currentView -ne 'future') { throw 'Editing did not return to the future plan.' }
    }
    $futureTask = $script:planner.Days[$plannedDate].Tasks[0]
    $plannedBlock = $script:planner.Days[$plannedDate].Blocks[0]
    $futureSubtask = $plannedBlock.Subtasks[0]
    $futureSaved = (Open-PlannerStore -Root $dataRoot -Now $script:testNow).Days[$plannedDate]
    if ($futureSaved.Tasks[0].Text -cne $futureEdits[0].After -or $futureSaved.Blocks[0].Subtasks[0].Text -cne $futureEdits[1].After -or
        $script:planner.Events[-1].BlockId -cne $plannedBlock.Id) { throw 'Future task and subtask edits did not persist.' }
    $subtaskBox = $BlockList.Children[0].Child.Children[1].Children[0].Children[2]
    if ($TaskList.Children[0].Children[2].IsEnabled -or $subtaskBox.IsEnabled -or
        $script:planner.Days[$plannedDate].Notes[0].Text -ne 'Запланована нотатка' -or $script:planner.Days[$newDate].Tasks.Count -ne 0) {
        throw 'Future edits or locked checkboxes failed.'
    }
    $attempt = Invoke-PlannerChange -Root $dataRoot -State $script:planner -ExpectedDate $plannedDate -Action complete_task -Now $script:testNow -TaskId $futureTask.Id
    if (-not [object]::ReferenceEquals($attempt, $script:planner)) { throw 'Future task completed before its date.' }
    $attempt = Set-PlannerBlock -Root $dataRoot -State $script:planner -Date $plannedDate -Now $script:testNow -Action complete -BlockId $plannedBlock.Id -TaskId $futureSubtask.Id
    if (-not [object]::ReferenceEquals($attempt, $script:planner)) { throw 'Future subtask completed before its date.' }

    $script:planner = Open-PlannerStore -Root $dataRoot -Now $script:testNow
    $BackToCalendar.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $window.UpdateLayout()
    if ($FutureCalendarCards.Children.Count -ne 1 -or $FutureCalendarCards.Children[0].Tag -ne $plannedDate -or
        $FutureCalendarScroll.ActualHeight -le 0 -or $CalendarScroll.ActualHeight -le 0 -or -not $PlanButton.IsVisible) { throw 'Calendar sections did not fit or restore the saved plan.' }
    $FutureCalendarCards.Children[0].RaiseEvent([Windows.RoutedEventArgs]::new($click))
    if ($script:currentView -ne 'future' -or $TaskList.Children.Count -ne 2) { throw 'Future calendar card did not reopen the plan.' }
    $countBefore = $script:planner.Days.Count
    $BackToCalendar.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $PlanButton.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $OpenPlannedDay.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    if ($script:planner.Days.Count -ne $countBefore -or $TaskList.Children.Count -ne 2) { throw 'Existing date was duplicated or overwritten.' }

    $skippedDate = Get-PlannerDateKey ($script:testNow.AddDays(2))
    $script:planner = New-PlannerFutureDay -Root $dataRoot -State $script:planner -Date $skippedDate -Now $script:testNow
    $script:planner = Invoke-PlannerChange -Root $dataRoot -State $script:planner -ExpectedDate $skippedDate -Action create_task -Now $script:testNow -Text 'План пропущеного дня'
    Show-PlannerView 'today'
    $script:testNow = [DateTimeOffset]::new($script:testNow.Date.AddDays(1), $script:testNow.Offset)
    Update-PlannerInbox
    if ($script:planner.ActiveDate -ne $plannedDate -or $TaskList.Children.Count -ne 2 -or -not $TaskList.Children[0].Children[3].IsEnabled -or
        $script:planner.Days[$plannedDate].Tasks[0].Id -ne $futureTask.Id) { throw 'Planned tasks did not appear on the home screen on their date.' }
    $box = $TaskList.Children[0].Children[3]
    $box.IsChecked = $true; $box.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $subtaskBox = $BlockList.Children[0].Child.Children[1].Children[0].Children[3]
    $subtaskBox.IsChecked = $true; $subtaskBox.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $AddTaskType.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $NoteInput.Text = 'Додано в сам день'
    $NoteSave.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $box = $TaskList.Children[2].Children[3]
    $box.IsChecked = $true; $box.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $script:testNow = $script:testNow.AddDays(2)
    $script:planner = Open-PlannerStore -Root $dataRoot -Now $script:testNow
    Update-PlannerInbox
    Show-PlannerView 'calendar'
    $archivedPlan = $script:planner.Days[$plannedDate]
    $skippedPlan = $script:planner.Days[$skippedDate]
    $resumedDay = $script:planner.Days[$script:planner.ActiveDate]
    if ($FutureCalendarCards.Children.Count -ne 0 -or $CalendarCards.Children[0].Tag -ne $skippedDate -or
        -not $skippedPlan.ArchivedAt -or $skippedPlan.Tasks[0].IsCompleted -or -not $archivedPlan.ArchivedAt -or
        ($archivedPlan.Tasks.IsCompleted -join ',') -ne 'True,False,True' -or -not $archivedPlan.Blocks[0].Subtasks[0].IsCompleted -or
        $CalendarCards.Children[1].Content.Children[1].Text -ne '3 із 4 виконано') { throw 'Planned and same-day work did not archive with actual completion.' }
    if (($resumedDay.Tasks.Id -join ',') -cne (@($archivedPlan.Tasks[1].Id, $skippedPlan.Tasks[0].Id) -join ',') -or
        $resumedDay.Notes.Count -or $resumedDay.Blocks.Count) { throw 'Missed days did not carry only unfinished work.' }
    $script:planner = Open-PlannerStore -Root $dataRoot -Now $script:testNow
    if ((($script:planner.Events | Where-Object { $_.TaskId -eq $futureTask.Id -and $_.PlanDate -eq $plannedDate }).Type -join ',') -ne 'created,edited,completed') {
        throw 'Planned task activity lost or duplicated its history.'
    }

    # Isolate the dated CLI cases from the earlier simulated clock and store.
    $datedRoot = Join-Path $PSScriptRoot 'verify-dated-import'
    $datedSource = Join-Path $datedRoot 'src'
    $datedScripts = Join-Path $datedRoot 'scripts'
    [void][IO.Directory]::CreateDirectory($datedSource)
    [void][IO.Directory]::CreateDirectory($datedScripts)
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'PlannerStore.psm1') -Destination $datedSource
    Copy-Item -LiteralPath $importer -Destination $datedScripts
    $datedImporter = Join-Path $datedScripts 'Add-PlannerBlock.ps1'
    $datedFixture = Join-Path $datedRoot 'block.json'
    $dataRoot = Join-Path $datedSource 'planner-data'
    $script:testNow = [DateTimeOffset]::Now
    $script:planner = Open-PlannerStore -Root $dataRoot -Now $script:testNow
    $datedToday = $script:planner.ActiveDate
    $datedFuture = Get-PlannerDateKey ($script:testNow.AddDays(1))
    $datedOther = Get-PlannerDateKey ($script:testNow.AddDays(2))
    $datedPast = Get-PlannerDateKey ($script:testNow.AddDays(-1))
    function Submit-VerifyDatedBlock([string]$targetDate, [string]$errorPattern) {
        $outputPath = Join-Path $datedRoot 'submit.out'
        $errorPath = Join-Path $datedRoot 'submit.err'
        $argsForImport = '-NoProfile -ExecutionPolicy Bypass -File "' + $datedImporter + '" -File "' + $datedFixture + '" -Date "' + $targetDate + '"'
        $submission = Start-Process -FilePath $psExe -ArgumentList $argsForImport -WindowStyle Hidden -Wait -PassThru -RedirectStandardOutput $outputPath -RedirectStandardError $errorPath
        $errorText = Get-Content -LiteralPath $errorPath -Raw
        if ($errorPattern) {
            if ($submission.ExitCode -eq 0 -or $errorText -notmatch $errorPattern) { throw "Unexpected result for $targetDate." }
        } elseif ($submission.ExitCode -ne 0 -or (Get-Content -LiteralPath $outputPath -Raw) -notmatch 'Queued|already queued') {
            throw "Dated import submission failed: $errorText"
        }
    }
    Write-PlannerText $datedFixture '{"Id":"dated-today","Title":"Блок на сьогодні","Subtasks":[{"Text":"Готово","IsCompleted":true}]}'
    Submit-VerifyDatedBlock $datedPast 'in the past'
    Submit-VerifyDatedBlock '2026-02-30' 'YYYY-MM-DD'
    Submit-VerifyDatedBlock $datedFuture 'Future subtasks'
    if ((Test-Path -LiteralPath (Join-Path $dataRoot 'block-inbox'))) { throw 'Invalid date or completion flag queued a request.' }
    Submit-VerifyDatedBlock $datedToday
    $datedInbox = Join-Path $dataRoot 'block-inbox'
    if (@(Get-ChildItem -LiteralPath $datedInbox -File -Filter '*.json').Count -ne 0 -or
        -not (Test-Path -LiteralPath (Join-Path $datedInbox 'block-dated-today.dated'))) { throw 'An older planner could consume a dated request.' }
    Show-PlannerView 'today'
    Update-PlannerInbox
    if ($BlockList.Children.Count -ne 1 -or -not $script:planner.Days[$datedToday].Blocks[0].Subtasks[0].IsCompleted) {
        throw 'Explicit today did not update the open day.'
    }

    Write-PlannerText $datedFixture '{"Id":"dated-future","Title":"Майбутній блок","Subtasks":[{"Text":"Один"},{"Text":"Два"},{"Text":"Три"}]}'
    Submit-VerifyDatedBlock $datedFuture
    Submit-VerifyDatedBlock $datedOther
    $datedStatePath = Join-Path $dataRoot 'state.json'
    $datedLock = [IO.File]::Open($datedStatePath, 'Open', 'Read', 'Read')
    try {
        Update-PlannerInbox
        if ($script:planner.Days.ContainsKey($datedFuture) -or $script:planner.Days.ContainsKey($datedOther)) { throw 'Failed import created an empty future day.' }
    } finally { $datedLock.Dispose() }
    Show-PlannerView 'calendar'
    Update-PlannerInbox
    $afterImport = Open-PlannerStore -Root $dataRoot -Now $script:testNow
    if ($FutureCalendarCards.Children.Count -ne 1 -or $FutureCalendarCards.Children[0].Tag -ne $datedFuture -or
        $afterImport.Days[$datedFuture].Blocks[0].Subtasks.Count -ne 3 -or $afterImport.ActiveDate -ne $datedToday -or
        $afterImport.SchemaVersion -ne 3 -or $afterImport.Days.ContainsKey($datedOther)) { throw 'Dated import did not create the right future plan.' }

    Submit-VerifyDatedBlock $datedOther
    Update-PlannerInbox
    if ($script:planner.Days.ContainsKey($datedOther) -or
        @($script:planner.Events | Where-Object BlockId -EQ 'dated-future').Count -ne 3) { throw 'Duplicate ID modified plans or history.' }
    $FutureCalendarCards.Children[0].RaiseEvent([Windows.RoutedEventArgs]::new($click))
    Write-PlannerText $datedFixture '{"Id":"dated-append","Title":"Додано до відкритого плану","Subtasks":[]}'
    Submit-VerifyDatedBlock $datedFuture
    Update-PlannerInbox
    if ($script:currentView -ne 'future' -or $BlockList.Children.Count -ne 2) { throw 'Existing future plan did not refresh live.' }

    Write-PlannerText $datedFixture '{"Id":"dated-expired","Title":"Запит прострочено","Subtasks":[]}'
    Submit-VerifyDatedBlock $datedToday
    $script:testNow = $script:testNow.AddDays(1)
    Update-PlannerInbox
    if ($script:planner.BlockIds -contains 'dated-expired' -or $SaveStatus.Text -notmatch 'in the past' -or
        -not (Get-ChildItem -LiteralPath (Join-Path $dataRoot 'block-inbox') -Filter 'block-dated-expired*.rejected') -or
        $script:planner.Days[$datedFuture].Blocks.Count -ne 2) { throw 'Elapsed dated request was moved instead of rejected.' }

    Import-Module $orcaPlanModule -ErrorAction Stop
    $orcaDate = $script:planner.ActiveDate
    $orcaRequest = 'verify-test'
    $orcaFixture = Join-Path $PSScriptRoot 'orca-verify.json'
    $orcaItems = @(foreach ($i in 1..8) {
        [pscustomobject]@{
            key = "linear:app-$i"; title = "Перевірити крок $i"; project = 'Demo App'
            priority = @('low','urgent','high','medium')[$i % 4]; reason = 'Можна завершити сьогодні'
            source = "APP-$i"
        }
    })
    $orcaItems[0].key = 'linear:app- 1'
    $orcaItems += [pscustomobject]@{ key = 'invalid@@key'; project = 'Demo App' }
    $orcaPayload = [pscustomobject]@{ requestId = $orcaRequest; date = $orcaDate; unavailableProjects = @('Demo Platform'); items = $orcaItems }
    Write-PlannerText $orcaFixture (ConvertTo-Json -InputObject $orcaPayload -Depth 4)
    $invalidPlan = $false
    try { [void](ConvertFrom-OrcaDailyPlan ([IO.File]::ReadAllText($orcaFixture)) 'wrong-request' $orcaDate @('Demo App','Demo Platform')) } catch { $invalidPlan = $true }
    if (-not $invalidPlan) { throw 'Orca accepted a response from another request.' }
    $script:orcaPlanRunner = { throw 'Orca verification access failure' }
    function Complete-VerifyOrcaPlan {
        if (-not $script:orcaPlanJob.Operation.AsyncWaitHandle.WaitOne(10000)) { throw 'Orca verification worker timed out.' }
        Complete-OrcaPlan
    }
    Show-PlannerView 'today'
    $CheckTasksButton.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
    if ($script:currentView -ne 'recommendations' -or $RecommendationsAdd.IsEnabled -or
        $RecommendationsRefresh.IsEnabled -or $RecommendationsProgress.Visibility -ne 'Visible') { throw 'Orca loading view did not render.' }
    Complete-VerifyOrcaPlan
    if ($RecommendationsNotice.Text -notmatch 'verification access failure' -or -not $RecommendationsRefresh.IsEnabled) { throw 'Orca failure did not allow a retry.' }
    $script:orcaPlanRunner = {
        param($modulePath, $date, $keys)
        Import-Module $modulePath -ErrorAction Stop
        $fixture = Join-Path (Split-Path $modulePath -Parent) 'orca-verify.json'
        ConvertFrom-OrcaDailyPlan ([IO.File]::ReadAllText($fixture)) 'verify-test' $date @('Demo App','Demo Platform')
    }
    $RecommendationsRefresh.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
    Complete-VerifyOrcaPlan
    if ($RecommendationsList.Children.Count -ne 8 -or $RecommendationsList.Children[0].Tag.Priority -ne 'urgent' -or
        $RecommendationsList.Children[0].Tag.Key -ne 'linear:app-1' -or $RecommendationsList.Children[7].Tag.Priority -ne 'low' -or
        $RecommendationsNotice.Text -notmatch 'Demo Platform' -or $RecommendationsNotice.Text -notmatch 'Пропущено' -or
        @($RecommendationsList.Children | Where-Object IsChecked).Count -or $RecommendationsAdd.IsEnabled) {
        throw "Unexpected Orca picker state. Rows: $($RecommendationsList.Children.Count). Notice: $($RecommendationsNotice.Text). Confirm enabled: $($RecommendationsAdd.IsEnabled)."
    }
    $null = $RecommendationsList.Children[0].IsChecked = $true
    $null = $RecommendationsList.Children[2].IsChecked = $true
    $null = $RecommendationsList.Children[4].IsChecked = $true
    $firstSelected = $RecommendationsList.Children[0].Tag
    $RecommendationsAdd.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
    $savedOrca = @($script:planner.Days[$orcaDate].Tasks | Where-Object Origin -EQ 'orca')
    $priorityRows = @($TaskList.Children | ForEach-Object { $_.Children } | Where-Object { $_ -is [Windows.Controls.CheckBox] -and $_.Content -is [Windows.Controls.DockPanel] })
    if ($script:currentView -ne 'today' -or $savedOrca.Count -ne 3 -or $savedOrca[0].Recommendation.Key -ne $firstSelected.Key -or $priorityRows.Count -ne 3) {
        throw "The Orca selection did not render on today. View: $($script:currentView). Saved: $($savedOrca.Count). Priority rows: $($priorityRows.Count)."
    }
    $duplicateRejected = $false
    try {
        [void](Add-PlannerRecommendations -Root $dataRoot -State $script:planner -Date $orcaDate -Now $script:testNow -Items @($firstSelected))
    } catch { $duplicateRejected = $_.Exception.Message -match 'already been added' }
    if (-not $duplicateRejected) { throw 'The store accepted a duplicate Orca recommendation.' }
    Change-TaskRow 'complete_task' @{ Id = $savedOrca[0].Id; Date = $orcaDate }
    $originalOrca = $savedOrca[0]
    $editRow = $TaskList.Children | Where-Object { $_.Tag.Id -ceq $originalOrca.Id }
    $editButton = $editRow.Children[2]
    $editButton.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    if ($script:currentView -ne 'editor' -or $NoteInput.Text -cne $originalOrca.Text) { throw 'The pencil did not open a prefilled editor.' }
    $NoteInput.Text = '  '
    $NoteSave.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    if (-not $NoteError.Text -or $script:currentView -ne 'editor') { throw 'A blank edit was accepted.' }
    $NoteCancel.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    ($TaskList.Children | Where-Object { $_.Tag.Id -ceq $originalOrca.Id }).Children[2].RaiseEvent([Windows.RoutedEventArgs]::new($click))
    if ($NoteInput.Text -cne $originalOrca.Text) { throw 'Cancel changed the task or kept the cancelled edit.' }
    $eventCountBeforeEdit = $script:planner.Events.Count
    $NoteSave.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    if ($script:planner.Events.Count -ne $eventCountBeforeEdit) { throw 'Saving identical text created a journal event.' }
    ($TaskList.Children | Where-Object { $_.Tag.Id -ceq $originalOrca.Id }).Children[2].RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $editedOrcaText = "Уточнена задача Orca`nДругий рядок"
    $NoteInput.Text = $editedOrcaText
    $lock = [IO.File]::Open((Join-Path $dataRoot 'state.json'), 'Open', 'Read', 'Read')
    try {
        $NoteSave.RaiseEvent([Windows.RoutedEventArgs]::new($click))
        if (-not $NoteError.Text -or $NoteInput.Text -cne $editedOrcaText -or $script:planner.Events.Count -ne $eventCountBeforeEdit) {
            throw "A failed edit lost its draft or mutated state. Error shown: $([bool]$NoteError.Text). Draft matches: $($NoteInput.Text -ceq $editedOrcaText). Event count: $($script:planner.Events.Count)/$eventCountBeforeEdit."
        }
    } finally { $lock.Dispose() }
    $NoteSave.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $savedOrca = @((Open-PlannerStore -Root $dataRoot -Now $script:testNow).Days[$orcaDate].Tasks | Where-Object Origin -EQ 'orca')
    $editEvent = $script:planner.Events[-1]
    if ($script:currentView -ne 'today' -or $savedOrca[0].Text -cne $editedOrcaText -or -not $savedOrca[0].IsCompleted -or
        $savedOrca[0].Id -cne $originalOrca.Id -or $savedOrca[0].CreatedAt -cne $originalOrca.CreatedAt -or
        $savedOrca[0].Recommendation.Priority -ne 'urgent' -or $savedOrca[0].Recommendation.Key -cne $firstSelected.Key -or
        $editEvent.Type -cne 'edited' -or $editEvent.PreviousText -cne $originalOrca.Text -or $editEvent.Text -cne $editedOrcaText -or
        $editEvent.NewState -cne 'completed' -or $editEvent.RecommendationKey -cne $firstSelected.Key) { throw 'Editing did not preserve task metadata and history.' }
    Open-OrcaPlan
    if ($RecommendationsList.Children.Count -ne 5) { throw 'Already added tasks were offered again.' }
    $RecommendationsList.Children[0].IsChecked = $true
    $RecommendationsList.Children[2].IsChecked = $true
    if ($RecommendationsList.Children[1].IsEnabled -or -not $RecommendationsAdd.IsEnabled) { throw 'Picker did not enforce remaining capacity.' }
    Save-OrcaPlanSelection
    if (@(Get-PlannerRecommendationKeys $script:planner $orcaDate).Count -ne 5) { throw 'The store did not count all Orca selections for today.' }
    Change-TaskRow 'delete_task' @{ Id = $savedOrca[0].Id; Date = $orcaDate }
    Open-OrcaPlan
    if (@($RecommendationsList.Children | Where-Object IsEnabled).Count -or $RecommendationsAdd.IsEnabled) { throw 'The daily Orca limit reset after deletion.' }
    $limitRejected = $false
    try {
        [void](Add-PlannerRecommendations -Root $dataRoot -State $script:planner -Date $orcaDate -Now $script:testNow -Items @($RecommendationsList.Children[0].Tag))
    } catch { $limitRejected = $_.Exception.Message -match 'daily limit' }
    if (-not $limitRejected) { throw 'The Orca daily limit is missing from the store.' }
    $script:testNow = $script:testNow.AddDays(1)
    Save-OrcaPlanSelection
    if ($script:currentView -ne 'today' -or @(Get-PlannerRecommendationKeys $script:planner $script:planner.ActiveDate).Count) { throw 'The recommendation selection leaked into the next day.' }
    $script:orcaPlanResult = [pscustomobject]@{ Date = $script:planner.ActiveDate; Items = @(); UnavailableProjects = @() }
    Open-OrcaPlan
    if ($RecommendationsList.Children.Count -or $RecommendationsAdd.IsEnabled -or $RecommendationsNotice.Text -notmatch 'Немає рекомендацій') { throw 'The empty recommendation state is missing.' }
    $script:orcaPlanResult.Items = @($firstSelected)
    Open-OrcaPlan
    if ($RecommendationsList.Children.Count -ne 1 -or $RecommendationsList.Children[0].IsChecked -or $RecommendationsAdd.IsEnabled) {
        throw 'A single recommendation must still require the user to choose it.'
    }
    $RecommendationsList.Children[0].IsChecked = $true
    if (-not $RecommendationsAdd.IsEnabled) { throw 'The user could not choose the only recommendation.' }

    Save-OrcaPlanSelection
    $dragDate = $script:planner.ActiveDate
    foreach ($i in 1..10) {
        $taskText = "Тестова задача $i " + ('з довгим заголовком для перевірки перенесення та прокрутки. ' * 2)
        $script:planner = Invoke-PlannerChange -Root $dataRoot -State $script:planner -ExpectedDate $dragDate -Action create_task -Now $script:testNow -Text $taskText
    }
    # Open Orca tasks from the previous day stay in the earlier-days section and keep their stored place.
    $carriedOrigins = Get-PlannerCarryover $script:planner $dragDate
    $prefix = @($script:planner.Days[$dragDate].Tasks.Id | Where-Object { $carriedOrigins.ContainsKey($_) })
    $initialOrder = @($script:planner.Days[$dragDate].Tasks.Id | Where-Object { -not $carriedOrigins.ContainsKey($_) })
    if ($prefix.Count -lt 2 -or (($script:planner.Days[$dragDate].Tasks.Id) -join ',') -cne (($prefix + $initialOrder) -join ',')) { throw 'The drag fixture needs carried tasks before today tasks.' }
    function Get-VerifyTask([string]$id) { $script:planner.Days[$dragDate].Tasks | Where-Object Id -CEQ $id }
    $draggedPriority = (Get-VerifyTask $initialOrder[0]).Recommendation.Priority
    $lastIndex = $initialOrder.Count - 1
    $script:planner = Invoke-PlannerChange -Root $dataRoot -State $script:planner -ExpectedDate $dragDate -Action complete_task -Now $script:testNow -TaskId $initialOrder[1]
    $initialEventCount = $script:planner.Events.Count
    Show-PlannerView 'today'
    $dayItems = @(Get-DayTasks $script:planner.Days[$dragDate])
    if ($dayItems.Count -lt $prefix.Count + $initialOrder.Count) { throw 'Day counters must include both task sections.' }
    $sinceLabel = $CarryoverList.Children[0].Children[3].Content
    if ($sinceLabel -is [Windows.Controls.DockPanel]) { $sinceLabel = $sinceLabel.Children[1] }
    $sinceLabel = $sinceLabel.Children[1]
    if ($CarryoverSection.Visibility -ne 'Visible' -or $TodayHeader.Visibility -ne 'Visible' -or $CarryoverList.Children.Count -ne $prefix.Count -or
        $TaskList.Children.Count -ne $initialOrder.Count -or $CarryoverCount.Text -ne "$($prefix.Count)" -or
        $TaskCount.Text -ne "Задачі: $($dayItems.Count)" -or $Progress.Text -ne "Виконано $(@($dayItems | Where-Object IsCompleted).Count) із $($dayItems.Count)" -or
        $sinceLabel.Text -cne (Format-CarryoverDate $carriedOrigins[$prefix[0]]) -or $sinceLabel.Text -cnotmatch '\Aз \d{1,2} \p{Ll}+\.( \d{4})?\z') { throw "Earlier-day and today sections or their counters are wrong: $($CarryoverSection.Visibility) $($CarryoverList.Children.Count)/$($prefix.Count) $($TaskList.Children.Count)/$($initialOrder.Count) [$($CarryoverCount.Text)] [$($TaskCount.Text)] [$($Progress.Text)] [$($sinceLabel.Text)]" }
    $CarryoverToggle.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    if ($CarryoverList.Visibility -ne 'Collapsed' -or -not (Read-Preferences).CarryoverCollapsed) { throw 'The earlier-days section did not collapse and persist.' }
    Show-PlannerView 'today'
    if ($CarryoverList.Visibility -ne 'Collapsed') { throw 'The collapsed earlier-days section reopened.' }
    $CarryoverToggle.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    if ($CarryoverList.Visibility -ne 'Visible' -or (Read-Preferences).CarryoverCollapsed) { throw 'The earlier-days section did not expand.' }
    $carriedBox = $CarryoverList.Children[0].Children[3]
    $carriedBox.IsChecked = $true; $carriedBox.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $dayItems = @(Get-DayTasks $script:planner.Days[$dragDate])
    $doneNow = @($dayItems | Where-Object IsCompleted).Count
    if ($Progress.Text -cne "Виконано $doneNow із $($dayItems.Count) · 1 з минулих · $($doneNow - 1) сьогодні" -or
        $CarriedProgressBar.Value -ne 1 -or $ProgressBar.Value -ne $doneNow -or $CarriedProgressBar.Maximum -ne $ProgressBar.Maximum -or
        $carriedBox.Background -ne $window.Resources['Carried'] -or $TaskList.Children[1].Children[3].Background -ne $window.Resources['Accent'] -or
        $CarryoverCount.Text -ne "$($prefix.Count - 1)") { throw "Completed earlier-day work was not coloured separately: [$($Progress.Text)] $($CarriedProgressBar.Value)" }
    $carriedBox.IsChecked = $false; $carriedBox.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    if ($CarriedProgressBar.Value -ne 0 -or $Progress.Text -cne "Виконано $($doneNow - 1) із $($dayItems.Count)") { throw 'Reopening an earlier-day task kept its progress colour.' }
    $initialEventCount = $script:planner.Events.Count
    $window.UpdateLayout()
    Start-TaskDrag $CarryoverList.Children[0].Children[1] 12
    Complete-TaskDrag $true ($CarryoverList.ActualHeight - 1)
    $carriedMoved = @($prefix[1..($prefix.Count - 1)]) + $prefix[0]
    if (($script:planner.Days[$dragDate].Tasks.Id -join ',') -cne (($carriedMoved + $initialOrder) -join ',') -or
        $CarryoverList.Children[$prefix.Count - 1].Tag.Id -cne $prefix[0]) { throw 'Reordering earlier-day tasks failed.' }
    Start-TaskDrag $CarryoverList.Children[$prefix.Count - 1].Children[1] ($CarryoverList.ActualHeight - 1)
    Complete-TaskDrag $true 1
    if (($script:planner.Days[$dragDate].Tasks.Id -join ',') -cne (($prefix + $initialOrder) -join ',')) { throw 'Earlier-day tasks did not return to their order.' }
    $window.Width = 340; $window.Height = 420; $window.UpdateLayout()
    $grip = $TaskList.Children[0].Children[1]
    Start-TaskDrag $grip 12
    if (-not $script:taskDrag -or -not $taskDragTimer.IsEnabled) { throw 'Today task handle did not start the drag.' }
    $viewport = $script:taskDrag.Viewport
    $atBottom = [Windows.Point]::new(20, $viewport.ActualHeight - 2)
    Update-TaskDragScroll $atBottom ($viewport.TranslatePoint($atBottom, $TaskList))
    $window.UpdateLayout()
    if ($TaskScroll.VerticalOffset -le 0 -or (Get-TaskDragScrollStep 6 $viewport.ActualHeight) -ge 0 -or
        (Get-TaskDragScrollStep ($viewport.ActualHeight / 2) $viewport.ActualHeight) -ne 0) { throw 'Drag edge scrolling failed.' }
    $lastY = $TaskList.ActualHeight - 1
    Update-TaskDrag $lastY
    if ($script:taskDrag.To -ne $lastIndex -or $script:taskDrag.Row.RenderTransform.Y -le 0 -or
        $TaskList.Children[1].RenderTransform.GetAnimationBaseValue([Windows.Media.TranslateTransform]::YProperty) -ge 0) {
        throw 'Dragging down did not move the row and open a gap.'
    }
    Complete-TaskDrag $true $lastY
    $order = @($script:planner.Days[$dragDate].Tasks.Id)
    if (($order -join ',') -cne (($prefix + @($initialOrder[1..$lastIndex]) + $initialOrder[0]) -join ',') -or
        $TaskList.Children[$lastIndex].Tag.Id -cne $initialOrder[0] -or $taskDragTimer.IsEnabled) { throw 'Dropping at the end did not update the stored and rendered order.' }

    Start-TaskDrag $TaskList.Children[$lastIndex].Children[1] $lastY
    $middleY = $script:taskDrag.Tops[3] + 1
    Complete-TaskDrag $true $middleY
    if ($script:planner.Days[$dragDate].Tasks[$prefix.Count + 3].Id -cne $initialOrder[0]) { throw 'Dropping in the middle failed.' }
    Start-TaskDrag $TaskList.Children[3].Children[1] $middleY
    Complete-TaskDrag $true 1
    $loaded = Open-PlannerStore -Root $dataRoot -Now $script:testNow
    $loadedFirst = $loaded.Days[$dragDate].Tasks | Where-Object Id -CEQ $initialOrder[0]
    if (($loaded.Days[$dragDate].Tasks.Id -join ',') -cne (($prefix + $initialOrder) -join ',') -or
        -not ($loaded.Days[$dragDate].Tasks | Where-Object Id -CEQ $initialOrder[1]).IsCompleted -or
        -not $draggedPriority -or $loadedFirst.Recommendation.Priority -ne $draggedPriority -or
        $loaded.Events.Count -ne $initialEventCount) { throw 'Dropping at the start did not persist the order and metadata.' }

    Start-TaskDrag $TaskList.Children[0].Children[1] 12
    Update-TaskDrag $lastY
    $outside = [Windows.Point]::new(-1, $lastY)
    Complete-TaskDrag (Test-TaskDragBounds $TaskList $outside) $lastY
    if ($script:taskDrag -or ($script:planner.Days[$dragDate].Tasks.Id -join ',') -cne (($prefix + $initialOrder) -join ',')) { throw 'An outside drop changed the order.' }
    $grip = $TaskList.Children[0].Children[1]
    Start-TaskDrag $grip 12
    Update-TaskDrag $lastY
    $escape = [Windows.Input.KeyEventArgs]::new([Windows.Input.Keyboard]::PrimaryDevice, [Windows.PresentationSource]::FromVisual($grip), [Environment]::TickCount, [Windows.Input.Key]::Escape)
    $escape.RoutedEvent = [Windows.Input.Keyboard]::PreviewKeyDownEvent
    $grip.RaiseEvent($escape)
    if (-not $escape.Handled -or $script:taskDrag -or $taskDragTimer.IsEnabled -or
        ($script:planner.Days[$dragDate].Tasks.Id -join ',') -cne (($prefix + $initialOrder) -join ',')) { throw 'Escape did not cancel the drag.' }

    Start-TaskDrag $TaskList.Children[0].Children[1] 12
    $script:testNow = $script:testNow.AddDays(1)
    Complete-TaskDrag $true $lastY
    $script:archiveDate = $dragDate
    Show-PlannerView 'archive'
    if ($TaskList.Children[0].Children.Count -ne 1 -or $script:taskDrag -or
        ($script:planner.Days[$dragDate].Tasks.Id -join ',') -cne (($prefix + $initialOrder) -join ',')) { throw 'Rollover during a drag changed the archived tasks.' }

    $carriedDate = $script:planner.ActiveDate
    $script:planner = Open-PlannerStore -Root $dataRoot -Now $script:testNow
    Show-PlannerView 'today'
    $expectedCarry = @(($prefix + $initialOrder) | Where-Object { $_ -cne $initialOrder[1] })
    if (($script:planner.Days[$carriedDate].Tasks.Id -join ',') -cne ($expectedCarry -join ',') -or $TaskList.Children.Count -ne 0 -or
        $CarryoverList.Children.Count -ne $expectedCarry.Count -or $TodayEmpty.Visibility -ne 'Visible' -or $script:planner.Events.Count -ne $initialEventCount) {
        throw 'Rollover did not preserve the open task IDs, order and journal after reopening.'
    }
    $completedBeforeCarry = Get-PlannerCompletedTotal $script:planner
    $box = $CarryoverList.Children[0].Children[3]
    $box.IsChecked = $true; $box.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $upcomingDate = Get-PlannerDateKey ($script:testNow.AddDays(1))
    $script:planner = New-PlannerFutureDay -Root $dataRoot -State $script:planner -Date $upcomingDate -Now $script:testNow
    $script:planner = Invoke-PlannerChange -Root $dataRoot -State $script:planner -ExpectedDate $upcomingDate -Action create_task -Now $script:testNow -Text 'Заплановано на завтра'
    $scheduledId = $script:planner.Days[$upcomingDate].Tasks[0].Id
    $expectedNextIds = @($scheduledId) + $expectedCarry[1..($expectedCarry.Count - 1)]
    $script:testNow = $script:testNow.AddDays(1)
    $script:verifyFrame = [Windows.Threading.DispatcherFrame]::new()
    try { $testTimer.Start(); [Windows.Threading.Dispatcher]::PushFrame($script:verifyFrame) } finally { $testTimer.Stop() }
    if ($script:planner.ActiveDate -cne $upcomingDate -or (Sync-ActiveDay) -ne 'ready' -or
        ($script:planner.Days[$upcomingDate].Tasks.Id -join ',') -cne ($expectedNextIds -join ',') -or
        $TaskList.Children.Count -ne 1 -or $TaskList.Children[0].Tag.Id -cne $scheduledId -or
        $CarryoverList.Children.Count -ne ($expectedNextIds.Count - 1)) {
        throw 'The next day did not merge scheduled and open tasks in the main plan.'
    }
    if ($script:planner.Days[$dragDate].Tasks[0].IsCompleted -or
        (Get-PlannerCompletedTotal $script:planner) -ne ($completedBeforeCarry + 1)) {
        throw 'Completing a carried task changed the archived status or counted it more than once.'
    }

    $TaskList.Children[0].Children[2].RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $beforeRollover = $NoteInput.Text
    $NoteInput.Text = 'Чернетка редагування на межі дня'
    $script:testNow = $script:testNow.AddDays(1)
    [void](Sync-ActiveDay)
    $NoteSave.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $afterRollover = $script:planner.ActiveDate
    $savedTask = $script:planner.Days[$afterRollover].Tasks | Where-Object Id -CEQ $scheduledId
    if ($script:currentView -ne 'today' -or $savedTask.Text -cne 'Чернетка редагування на межі дня' -or
        $script:planner.Days[$upcomingDate].Tasks[0].Text -cne $beforeRollover) { throw 'A carried edit was lost or changed the archive.' }

    $box = $CarryoverList.Children[0].Children[3]
    if ($CarryoverList.Children[0].Tag.Id -cne $scheduledId) { throw 'A planned task left unfinished did not move to earlier days.' }
    $box.IsChecked = $true; $box.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $CarryoverList.Children[0].Children[2].RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $NoteInput.Text = 'Чернетка виконаної задачі'
    $script:testNow = $script:testNow.AddDays(1)
    [void](Sync-ActiveDay)
    if ($NoteSave.IsEnabled -or -not $NoteError.Text -or $NoteInput.Text -cne 'Чернетка виконаної задачі') {
        throw 'An archived edit could still save or lost its draft.'
    }
    $NoteCancel.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    if ($script:currentView -ne 'today' -or $script:planner.Days[$afterRollover].Tasks[0].Text -cne $savedTask.Text) {
        throw 'Closing an archived edit did not preserve the archive and return to today.'
    }

    $findingImages = Get-PlannerFindingImageRoot $dataRoot
    function Get-VerifyFindingFiles { if ([IO.Directory]::Exists($findingImages)) { @([IO.Directory]::GetFiles($findingImages) | ForEach-Object { [IO.Path]::GetFileName($_) }) } else { @() } }
    $openedLinks = [Collections.Generic.List[string]]::new()
    $script:openFindingLink = { param([string]$url) $openedLinks.Add($url) }
    $window.Width = 430; $window.Height = 540
    Show-PlannerView 'today'; $window.UpdateLayout()
    if ($FindingsHomeSection.Visibility -ne 'Collapsed' -or $FindingsButton.ToolTip -cne $findingsName) { throw 'An empty findings section must stay off the home page.' }
    $FindingsButton.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    if ($script:currentView -ne 'findings' -or $DayLabel.Text -cne $findingsName -or $FindingsEmpty.Visibility -ne 'Visible' -or
        $TodayButton.Visibility -ne 'Visible' -or $JournalButton.Visibility -ne 'Collapsed') { throw 'The findings tab did not open empty.' }
    $AddButton.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    if ($script:currentView -ne 'finding-editor' -or $AddMenu.IsOpen -or $FindingKindProject.IsChecked -ne $true -or $FindingDateRow.Visibility -ne 'Collapsed' -or
        $FindingImageFrame.Child -isnot [Windows.Controls.TextBlock]) { throw 'Add did not open a blank project editor.' }
    $FindingSave.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    if ($script:currentView -ne 'finding-editor' -or -not $FindingError.Text -or [IO.File]::Exists((Get-PlannerFindingsPath $dataRoot))) { throw 'A card without a title was accepted.' }
    $longWord = 'Довжелезнесловобезпробілів' * 6
    $longSummary = ("$longWord " + ('Коротка інформація про проєкт, яка явно довша за три рядки картки. ' * 4)).Substring(0, 300)
    $FindingTitleInput.Text = 'Lofi radio — ' + ('дуже довга назва проєкту ' * 4).Trim()
    $FindingSummaryInput.Text = $longSummary
    $FindingUrlInput.Text = 'javascript:alert(1)'
    $FindingSave.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    if ($script:findings.Count -ne 0 -or $FindingError.Text -notmatch 'https') { throw 'An unsafe link was accepted.' }
    $FindingUrlInput.Text = 'github.com/example/lofi'
    $findingPng = Join-Path $PSScriptRoot 'finding.png'
    Write-VerificationBitmap $fixtureBitmap $findingPng
    $badFinding = Join-Path $PSScriptRoot 'finding-broken.png'
    [IO.File]::WriteAllText($badFinding, 'not an image')
    Set-FindingEditorImage $badFinding
    if ($script:findingEditor.Image -or $FindingError.Text -notmatch 'PNG' -or (Get-VerifyFindingFiles).Count) { throw 'A broken picture was accepted.' }
    Set-FindingEditorImage $findingPng
    $firstImage = $script:findingEditor.Image
    if ($firstImage -notmatch '^[a-f0-9]{32}\.png$' -or $FindingImageFrame.Background -isnot [Windows.Media.ImageBrush] -or $FindingImageRemove.Visibility -ne 'Visible') { throw 'The picture preview failed.' }
    Save-VerificationPreview 'preview-finding-editor.png'
    $FindingSave.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $first = $script:findings[0]
    if ($script:currentView -ne 'findings' -or $script:findings.Count -ne 1 -or $first.Url -cne 'https://github.com/example/lofi' -or $first.Summary -cne $longSummary -or
        $first.Kind -ne 'project' -or $first.Image -cne $firstImage -or ((Get-VerifyFindingFiles) -join ',') -cne $firstImage -or $FindingsList.Children.Count -ne 1) { throw "Saving a project card failed: $($FindingError.Text)" }
    [IO.File]::Delete($findingPng)
    $script:findingImageCache = @{}
    Render-Findings
    if ($FindingsList.Children[0].Child.Children[0].Background -isnot [Windows.Media.ImageBrush]) { throw 'The card picture depends on the original file.' }

    $AddButton.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $FindingKindEvent.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    if ($FindingKindProject.IsChecked -or $FindingDateRow.Visibility -ne 'Visible') { throw 'Switching to an event failed.' }
    $FindingTitleInput.Text = 'ёлка у друзів'
    $FindingSummaryInput.Text = "Зустріч`r`nо 19:00"
    $FindingDateInput.Text = '31.02.2027'
    $FindingSave.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    if ($script:findings.Count -ne 1 -or $FindingError.Text -notmatch 'ДД.ММ.РРРР') { throw 'An invalid event date was accepted.' }
    $FindingDateInput.Text = '14.1.2027'
    $FindingPinnedInput.IsChecked = $true
    $FindingSave.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $eventCard = $script:findings | Where-Object Kind -EQ 'event'
    $topCard = $FindingsList.Children[0].Child
    if ($script:findings.Count -ne 2 -or $eventCard.Date -cne '2027-01-14' -or -not $eventCard.Pinned -or $eventCard.Url -or $eventCard.Image -or
        $topCard.Children[0].Child.Text -cne 'Ё' -or $topCard.Children[2].Children[1].Text -notmatch '^Подія · 14 січня 2027$' -or $topCard.Children[2].Children.Count -ne 3) { throw 'The pinned event without a picture or link was not shown first.' }

    $AddButton.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $FindingTitleInput.Text = 'Скасована картка'
    $findingGif = Join-Path $PSScriptRoot 'finding.gif'
    $gifEncoder = [Windows.Media.Imaging.GifBitmapEncoder]::new()
    $gifEncoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($fixtureBitmap))
    $gifStream = [IO.File]::Create($findingGif)
    try { $gifEncoder.Save($gifStream) } finally { $gifStream.Dispose() }
    Set-FindingEditorImage $findingGif
    if ($script:findingEditor.Image -notmatch '\.gif$' -or (Get-VerifyFindingFiles).Count -ne 2) { throw 'GIF import failed.' }
    $FindingCancel.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    if ($script:findings.Count -ne 2 -or ((Get-VerifyFindingFiles) -join ',') -cne $firstImage -or $script:currentView -ne 'findings') { throw 'Cancel kept the card or its picture.' }

    $projectRow = @($FindingsList.Children | Where-Object { $_.Tag -ceq $first.Id })[0]
    $projectRow.Child.Children[1].Children[1].RaiseEvent([Windows.RoutedEventArgs]::new($click))
    if ($script:currentView -ne 'finding-editor' -or $FindingTitleInput.Text -cne $first.Title -or $FindingUrlInput.Text -cne $first.Url -or
        $FindingSummaryInput.Text -cne $longSummary -or $script:findingEditor.Image -cne $firstImage) { throw 'The editor did not open with the saved card.' }
    $FindingTitleInput.Text = 'Lofi radio'
    Set-FindingEditorImage $photoJpeg
    $secondImage = $script:findingEditor.Image
    $FindingSave.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $first = $script:findings | Where-Object Id -CEQ $first.Id
    if ($first.Title -cne 'Lofi radio' -or $first.Image -cne $secondImage -or $secondImage -notmatch '\.jpg$' -or ((Get-VerifyFindingFiles) -join ',') -cne $secondImage -or
        $script:findings.Count -ne 2) { throw 'Editing did not replace the card and its picture.' }

    $projectRow = @($FindingsList.Children | Where-Object { $_.Tag -ceq $first.Id })[0]
    $projectRow.Child.Children[2].Children[3].RaiseEvent([Windows.RoutedEventArgs]::new($click))
    if (($openedLinks -join ',') -cne 'https://github.com/example/lofi') { throw 'The card link did not open.' }
    $window.Width = 340; $window.Height = 420; $window.UpdateLayout()
    foreach ($row in $FindingsList.Children) {
        $summaryLine = @($row.Child.Children[2].Children | Where-Object { $_.ToolTip -ceq $longSummary })
        if ($row.ActualWidth -gt $FindingsList.ActualWidth + 0.5 -or $row.Child.Children[1].ActualWidth -le 0 -or
            ($summaryLine.Count -and $summaryLine[0].ActualHeight -gt 48.5)) { throw 'A long card broke the layout at the minimum size.' }
    }
    Save-VerificationPreview 'preview-findings-small.png'
    $window.Width = 430; $window.Height = 540; $window.UpdateLayout()
    Save-VerificationPreview 'preview-findings.png'

    $projectRow.Child.Children[1].Children[0].RaiseEvent([Windows.RoutedEventArgs]::new($click))
    if (-not ($script:findings | Where-Object Id -CEQ $first.Id).Pinned -or -not ((Read-PlannerFindings $dataRoot) | Where-Object Id -CEQ $first.Id).Pinned) { throw "Pinning did not persist: $($SaveStatus.Text)" }
    $TodayButton.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $window.UpdateLayout()
    if ($script:currentView -ne 'today' -or $FindingsHomeSection.Visibility -ne 'Visible' -or $FindingsHomeList.Children.Count -ne 2 -or
        $FindingsHomeTitle.Text -cne $findingsName.ToUpper($culture) -or $TaskScroll.Visibility -ne 'Visible' -or
        [Array]::IndexOf(@($Tasks.Children), $FindingsHomeSection) -le [Array]::IndexOf(@($Tasks.Children), $NotesSection)) { throw 'The home page does not list the cards after the plan.' }
    $FindingsHomeSection.BringIntoView(); $window.UpdateLayout()
    Save-VerificationPreview 'preview-findings-home.png'
    $homeEvent = @($FindingsHomeList.Children | Where-Object { -not $_.Tag })[0]
    $homeEvent.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    if ($script:currentView -ne 'findings') { throw 'A card without a link did not open the tab.' }
    $TodayButton.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    @($FindingsHomeList.Children | Where-Object { $_.Tag })[0].RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $FindingsHomeHeader.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    if ($openedLinks.Count -ne 2 -or $script:currentView -ne 'findings') { throw 'The home rows or heading did not open their targets.' }
    Show-PlannerView 'archive'
    if ($FindingsHomeSection.Visibility -ne 'Collapsed') { throw 'Findings leaked into an archived day.' }
    Show-PlannerView 'findings'

    $reloadedFindings = Read-PlannerFindings $dataRoot
    if ($reloadedFindings.Count -ne 2 -or ($reloadedFindings | Where-Object Kind -EQ 'event').Summary -cne "Зустріч`nо 19:00" -or
        ($reloadedFindings | Where-Object Id -CEQ $first.Id).Image -cne $secondImage) { throw 'Cards did not survive a restart.' }
    $script:findings = $reloadedFindings; $script:findingImageCache = @{}
    Render-Findings

    $eventRow = @($FindingsList.Children | Where-Object { $_.Tag -ceq $eventCard.Id })[0]
    $eventRow.Child.Children[1].Children[2].RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $eventRow = @($FindingsList.Children | Where-Object { $_.Tag.Id -ceq $eventCard.Id })[0]
    if (-not $eventRow -or $script:findings.Count -ne 2) { throw 'Delete did not ask for confirmation.' }
    $eventRow.Tag.Cancel.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    if ($script:findings.Count -ne 2 -or @($FindingsList.Children | Where-Object { $_.Tag -is [hashtable] }).Count) { throw 'Cancelling a delete changed the cards.' }
    $projectRow = @($FindingsList.Children | Where-Object { $_.Tag -ceq $first.Id })[0]
    $projectRow.Child.Children[1].Children[2].RaiseEvent([Windows.RoutedEventArgs]::new($click))
    @($FindingsList.Children | Where-Object { $_.Tag -is [hashtable] })[0].Tag.Confirm.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    if ($script:findings.Count -ne 1 -or (Read-PlannerFindings $dataRoot).Count -ne 1 -or (Get-VerifyFindingFiles).Count -ne 0 -or $SaveStatus.Text -cne 'Картку видалено') { throw 'Confirmed delete did not remove the card and picture.' }

    $findingsFile = Get-PlannerFindingsPath $dataRoot
    $findingsLock = [IO.File]::Open($findingsFile, 'Open', 'Read', 'Read')
    try {
        $AddButton.RaiseEvent([Windows.RoutedEventArgs]::new($click))
        $FindingTitleInput.Text = 'Не збережеться'
        $FindingSave.RaiseEvent([Windows.RoutedEventArgs]::new($click))
        if ($script:currentView -ne 'finding-editor' -or $FindingTitleInput.Text -cne 'Не збережеться' -or $script:findings.Count -ne 1) { throw 'A failed card save lost the draft.' }
    } finally { $findingsLock.Dispose() }
    $FindingCancel.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    [IO.File]::WriteAllText($findingsFile, '{broken')
    $rejected = $false
    try { $null = Read-PlannerFindings $dataRoot } catch { $rejected = $true }
    if (-not $rejected -or [IO.File]::ReadAllText($findingsFile) -cne '{broken') { throw 'A damaged findings file was not protected.' }
    'PASS: findings tab and home block: add, edit, pin, confirmed delete, project and event cards, local PNG/JPEG/GIF copies, placeholder letter, safe links, long text at minimum size, restart and damaged file'

    Register-PlannerUiFailure ([InvalidOperationException]::new("Перевірка журналу`nдругий рядок"))
    $logLines = @([IO.File]::ReadAllLines($plannerLogPath, [Text.Encoding]::UTF8))
    if ($logLines[-1] -notmatch "\[pid $PID\] Помилка в інтерфейсі, планер працює далі: System\.InvalidOperationException: Перевірка журналу \| другий рядок$" -or
        $SaveStatus.Text -notmatch 'planner\.log' -or $script:uiFailures -ne 1) { throw 'A UI failure was not written to the planner log.' }
    [IO.File]::WriteAllText($plannerLogPath, ('x' * 600KB))
    Write-PlannerLog 'Після ротації'
    if (-not [IO.File]::Exists("$plannerLogPath.old") -or @([IO.File]::ReadAllLines($plannerLogPath)).Count -ne 1) { throw 'The planner log did not rotate.' }
    $window.Close()
    if (@([IO.File]::ReadAllLines($plannerLogPath, [Text.Encoding]::UTF8))[-1] -notmatch 'Вікно закривається') { throw 'Closing the window was not logged.' }
    'PASS: planner run log with UI failures, rotation and window close'
    'PASS: repeatable WPF task lifecycle, notes, atomic save failure, legacy migration, protected corrupt data, window appearance and position'
    'PASS: WPF timer midnight transition, missed days, draft preservation, read-only calendar, hover metadata and completed total'
    'PASS: calendar JSONL export across three dates, deleted tasks, Unicode, cancel, empty history, replacement and write failure'
    'PASS: PNG and JPEG backgrounds, live blur, persistence, task editor background, invalid image replacement, fallback and removal'
    'PASS: schema v1 backup and migration, block UI lifecycle, calendar preview, read-only archive and subtask journal'
    'PASS: companion script, live inbox, failed write retry, duplicate IDs, invalid input and queued import on startup'
    'PASS: visible add action at minimum size, calendar-to-current-day editor, full-width footer and pinned window preference'
    'PASS: future date picker, one saved plan per date, locked completion before the day, daily activation and accurate archive after missed days'
    'PASS: dated CLI import for today and future, expired requests, failed-write recovery, duplicate ID and live future plan refresh'
    'PASS: Orca recommendation loading, retry, ranking, partial and empty states, explicit choice, daily limit, persistence and date rollover'
    'PASS: earlier-days and today sections, collapse, counters, per-section reorder, animated spacing, edge scrolling, outside drop, Escape, persistence with priority and completion, and rollover'
    'PASS: unfinished task and subtask carryover, restart, preserved archive and single completion count'
    'PASS: task and subtask editing, future plans, cancel, no-op, save retry, Orca metadata, history and rollover'
    'PASS: planner icon presets 16-256 px, PNG and ICO import, invalid file, broken fallback, reset, persistence, taskbar identity and shortcut sync'
    return
}
$dayTimer = New-PlannerDayTimer ([TimeSpan]::FromSeconds(1))
$window.Add_Activated({ [void](Sync-ActiveDay) })
$window.Add_Closed({
    $dayTimer.Stop()
    $orcaPlanTimer.Stop()
    Stop-TaskDrag
    if ($script:orcaPlanJob) { [void]$script:orcaPlanJob.Worker.BeginStop($null, $null) }
})
$window.Add_ContentRendered({ $window.Activate() | Out-Null })
try { $dayTimer.Start(); [void]$window.ShowDialog() } finally {
    $dayTimer.Stop(); $instanceMutex.ReleaseMutex(); $instanceMutex.Dispose()
    Write-PlannerLog 'Планер завершено.'
}
