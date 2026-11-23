param([switch]$Preview, [switch]$Verify)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName System.Windows.Forms
if (-not $Verify) {
    $created = $false
    $instanceMutex = New-Object Threading.Mutex($true, 'Local\LofiCustomPlanner', [ref]$created)
    if (-not $created) { $instanceMutex.Dispose(); exit 17 }
}
Import-Module (Join-Path $PSScriptRoot 'PlannerStore.psm1') -ErrorAction Stop
$dataRoot = Join-Path $PSScriptRoot 'planner-data'
$settingsPath = Join-Path $PSScriptRoot 'appearance.json'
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
    [void][Windows.MessageBox]::Show("Не вдалося відкрити дані планера. Файли збережено для відновлення.`n`n$dataRoot`n`n$($_.Exception.Message)", 'Lofi custom planner', 'OK', 'Error')
    $instanceMutex.ReleaseMutex(); $instanceMutex.Dispose()
    exit 1
}
function Read-Preferences {
    $prefs = @{ Theme='Dark'; Accent='#EC4899'; LightCanvas='#F7F5FA'; DarkCanvas='#1D1B25'; Rounded=$true; Topmost=$true; BackgroundImage=$null; BackgroundBlur=0 }
    if (-not [IO.File]::Exists($settingsPath)) { return $prefs }
    try {
        $loaded = Get-Content -LiteralPath $settingsPath -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($key in @('Accent','LightCanvas','DarkCanvas')) { if ($loaded.$key -match '^#[0-9A-Fa-f]{6}$') { $prefs[$key] = [string]$loaded.$key } }
        if ($loaded.Theme -in @('Light','Dark')) { $prefs.Theme = [string]$loaded.Theme }
        foreach ($key in @('Rounded','Topmost')) { if ($loaded.$key -is [bool]) { $prefs[$key] = $loaded.$key } }
        foreach ($key in @('WindowLeft','WindowTop')) {
            if ($null -ne $loaded.$key -and $loaded.$key -is [ValueType]) {
                $number = [double]$loaded.$key
                if (-not [double]::IsNaN($number) -and -not [double]::IsInfinity($number)) { $prefs[$key] = $number }
            }
        }
        if ($loaded.BackgroundImage -is [string] -and $loaded.BackgroundImage -cmatch '^[a-f0-9]{32}\.(png|jpg)$') { $prefs.BackgroundImage = $loaded.BackgroundImage }
        if ($loaded.BackgroundBlur -is [int] -and $loaded.BackgroundBlur -ge 0 -and $loaded.BackgroundBlur -le 100) { $prefs.BackgroundBlur = $loaded.BackgroundBlur }
    } catch {}
    $prefs
}
$script:prefs = Read-Preferences
$backgroundRoot = Join-Path $dataRoot 'backgrounds'
[xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
 Title="Lofi custom planner" Width="430" Height="540" MinWidth="340" MinHeight="420"
 WindowStyle="None" AllowsTransparency="True" Background="Transparent" ResizeMode="NoResize" FontFamily="Segoe UI" WindowStartupLocation="Manual">
 <Window.Resources>
  <SolidColorBrush x:Key="Accent" Color="#EC4899"/><SolidColorBrush x:Key="Tick" Color="White"/>
  <SolidColorBrush x:Key="Canvas" Color="#1D1B25"/><SolidColorBrush x:Key="Ink" Color="#F6F3FA"/>
  <SolidColorBrush x:Key="Muted" Color="#ABA5BA"/><SolidColorBrush x:Key="Line" Color="#46404F"/>
  <SolidColorBrush x:Key="Soft" Color="#292532"/>
  <Style TargetType="Button">
   <Setter Property="Foreground" Value="{DynamicResource Accent}"/><Setter Property="Background" Value="Transparent"/>
   <Setter Property="BorderBrush" Value="{DynamicResource Line}"/><Setter Property="Padding" Value="9,6"/>
   <Setter Property="HorizontalContentAlignment" Value="Center"/>
   <Setter Property="Cursor" Value="Hand"/><Setter Property="FontSize" Value="14"/>
   <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
    <Border x:Name="B" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="8" Padding="{TemplateBinding Padding}">
     <ContentPresenter HorizontalAlignment="{TemplateBinding HorizontalContentAlignment}" VerticalAlignment="Center"/>
    </Border>
    <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="B" Property="Background" Value="{DynamicResource Soft}"/></Trigger>
     <Trigger Property="IsPressed" Value="True"><Setter TargetName="B" Property="Opacity" Value="0.65"/></Trigger>
     <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="B" Property="BorderBrush" Value="{DynamicResource Accent}"/></Trigger>
    </ControlTemplate.Triggers>
   </ControlTemplate></Setter.Value></Setter>
  </Style>
  <Style TargetType="CheckBox">
   <Setter Property="Foreground" Value="{DynamicResource Ink}"/><Setter Property="FontSize" Value="14"/>
   <Setter Property="Margin" Value="0,7,0,7"/><Setter Property="Cursor" Value="Hand"/>
   <Setter Property="HorizontalContentAlignment" Value="Stretch"/>
   <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="CheckBox">
    <Grid><Grid.ColumnDefinitions><ColumnDefinition Width="26"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
     <Border x:Name="Box" Width="17" Height="17" CornerRadius="4" BorderThickness="1.5" BorderBrush="{DynamicResource Line}" Background="Transparent" HorizontalAlignment="Left" VerticalAlignment="Top" Margin="0,2,0,0">
      <Path x:Name="Mark" Data="M 1,5 L 4,8 L 10,1" Stroke="{DynamicResource Tick}" StrokeThickness="2" StrokeStartLineCap="Round" StrokeEndLineCap="Round" Width="11" Height="9" Stretch="Uniform" Visibility="Collapsed"/>
     </Border>
     <ContentPresenter x:Name="Words" Grid.Column="1" HorizontalAlignment="Stretch" VerticalAlignment="Top"/>
    </Grid>
    <ControlTemplate.Triggers>
     <Trigger Property="IsChecked" Value="True"><Setter TargetName="Box" Property="Background" Value="{DynamicResource Accent}"/><Setter TargetName="Box" Property="BorderBrush" Value="{DynamicResource Accent}"/><Setter TargetName="Mark" Property="Visibility" Value="Visible"/><Setter TargetName="Words" Property="Opacity" Value="0.55"/></Trigger>
     <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Box" Property="BorderBrush" Value="{DynamicResource Accent}"/></Trigger>
     <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="Box" Property="BorderBrush" Value="{DynamicResource Accent}"/><Setter TargetName="Box" Property="BorderThickness" Value="2.5"/></Trigger>
    </ControlTemplate.Triggers>
   </ControlTemplate></Setter.Value></Setter>
  </Style>
 </Window.Resources>
 <Grid x:Name="Root" Margin="5">
  <Border x:Name="Glass" CornerRadius="22" BorderThickness="1" Padding="3">
   <Border.Effect><DropShadowEffect Color="#EC4899" BlurRadius="10" ShadowDepth="0" Opacity="0.10"/></Border.Effect>
   <Border x:Name="Paper" CornerRadius="18" Background="{DynamicResource Canvas}">
    <Grid>
     <Grid x:Name="BackgroundLayer" IsHitTestVisible="False" Visibility="Collapsed" ClipToBounds="True">
      <Image x:Name="BackgroundPhoto" Stretch="UniformToFill" RenderOptions.BitmapScalingMode="HighQuality"/>
      <Border Background="{DynamicResource Canvas}" Opacity="0.76"/>
     </Grid>
    <Grid Margin="20,15,20,14">
     <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
     <Grid x:Name="DragHeader" Background="Transparent" Margin="0,0,0,13">
      <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/><ColumnDefinition Width="Auto"/><ColumnDefinition Width="Auto"/><ColumnDefinition Width="Auto"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
      <Grid Background="Transparent" ToolTip="Потягни за заголовок, щоб перемістити вікно">
       <Thumb x:Name="MoveHandle" Cursor="SizeAll"><Thumb.Template><ControlTemplate TargetType="Thumb"><Border Background="Transparent"/></ControlTemplate></Thumb.Template></Thumb>
       <StackPanel VerticalAlignment="Center" IsHitTestVisible="False"><TextBlock Text="МІЙ ПЛАН" Foreground="{DynamicResource Accent}" FontSize="10" FontWeight="Bold"/><TextBlock x:Name="DayLabel" Text="Сьогодні" Foreground="{DynamicResource Ink}" FontSize="22" FontWeight="SemiBold" TextTrimming="CharacterEllipsis" Margin="0,2,0,0"/></StackPanel>
      </Grid>
      <Button x:Name="CalendarButton" Grid.Column="1" Width="32" Height="31" Padding="0" ToolTip="Календар" AutomationProperties.Name="Календар" Margin="3,0">
       <Path Data="M 3,4 H 15 V 15 H 3 Z M 3,8 H 15 M 6,2 V 6 M 12,2 V 6 M 6,11 H 8 M 10,11 H 12" Stroke="{DynamicResource Accent}" StrokeThickness="1.4" Stretch="Uniform" Width="14" Height="16"/>
      </Button>
      <Button x:Name="ThemeButton" Grid.Column="2" Content="☀" Width="32" Height="31" Padding="0" ToolTip="Світла / темна тема" Margin="3,0"/>
      <Button x:Name="SettingsButton" Grid.Column="3" Content="⚙" Width="32" Height="31" Padding="0" ToolTip="Налаштування" Margin="3,0"/>
      <Button x:Name="MinimizeButton" Grid.Column="4" Content="−" Width="25" Height="31" Padding="0" BorderThickness="0" ToolTip="Згорнути" Margin="3,0"/>
      <Button x:Name="CloseButton" Grid.Column="5" Content="×" Width="25" Height="31" Padding="0" BorderThickness="0" ToolTip="Закрити"/>
     </Grid>
     <Grid x:Name="DayToolbar" Grid.Row="1" Margin="0,0,0,8">
      <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
      <TextBlock x:Name="DateLabel" Text="Сьогодні" Foreground="{DynamicResource Muted}" FontSize="12" VerticalAlignment="Center"/>
      <TextBlock x:Name="TaskCount" Grid.Column="1" Foreground="{DynamicResource Muted}" FontSize="12" VerticalAlignment="Center" Margin="0,0,10,0"/>
      <Button x:Name="AddButton" Grid.Column="2" Content="+" Width="29" Height="27" Padding="0" FontSize="20" ToolTip="Додати задачу або нотатку" AutomationProperties.Name="Додати задачу або нотатку"/>
      <Button x:Name="BackToCalendar" Grid.Column="2" Content="←" Width="29" Height="27" Padding="0" ToolTip="До календаря" AutomationProperties.Name="До календаря" Visibility="Collapsed"/>
      <Popup x:Name="AddMenu" PlacementTarget="{Binding ElementName=AddButton}" Placement="Bottom" StaysOpen="False" AllowsTransparency="True">
       <Border Background="{DynamicResource Canvas}" BorderBrush="{DynamicResource Line}" BorderThickness="1" CornerRadius="8" Padding="5">
        <StackPanel><Button x:Name="AddTaskType" Content="Задача" Margin="0,0,0,3"/><Button x:Name="AddNoteType" Content="Нотатка" Margin="0,0,0,3"/><Button x:Name="AddBlockType" Content="Блок"/></StackPanel>
       </Border>
      </Popup>
     </Grid>
     <ScrollViewer x:Name="TaskScroll" Grid.Row="2" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled" Padding="0,0,7,0">
      <StackPanel x:Name="Tasks"><StackPanel.LayoutTransform><ScaleTransform x:Name="TaskScale" ScaleX="1" ScaleY="1"/></StackPanel.LayoutTransform>
       <TextBlock x:Name="EmptyDay" Text="Планер поки порожній. Натисни +, щоб почати." Foreground="{DynamicResource Muted}" FontSize="14" TextWrapping="Wrap" Margin="0,10"/>
       <StackPanel x:Name="TaskList"/>
       <StackPanel x:Name="BlockList"/>
       <StackPanel x:Name="NotesSection" Visibility="Collapsed" Margin="0,12,0,0">
        <TextBlock Text="НОТАТКИ" Foreground="{DynamicResource Accent}" FontSize="10" FontWeight="SemiBold" Margin="0,0,0,6"/>
        <StackPanel x:Name="NotesList"/>
       </StackPanel>
      </StackPanel>
     </ScrollViewer>
     <Grid x:Name="CalendarPanel" Grid.Row="1" Grid.RowSpan="2" Visibility="Collapsed">
      <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
      <DockPanel Margin="0,0,0,10" LastChildFill="False">
       <Button x:Name="JournalButton" DockPanel.Dock="Right" Width="33" Height="31" Padding="0" ToolTip="Завантажити історію задач (JSONL)" AutomationProperties.Name="Завантажити історію задач">
        <Path Data="M 8,2 V 10 M 5,7 L 8,10 L 11,7 M 3,10 V 14 H 13 V 10" Stroke="{DynamicResource Accent}" StrokeThickness="1.5" Width="15" Height="17" Stretch="Uniform"/>
       </Button>
       <Button x:Name="TodayButton" Content="← Сьогодні" DockPanel.Dock="Left"/>
      </DockPanel>
      <ScrollViewer x:Name="CalendarScroll" Grid.Row="1" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled" Padding="0,0,7,0">
       <StackPanel>
        <TextBlock x:Name="EmptyCalendar" Text="Тут з’являться планери минулих днів." Foreground="{DynamicResource Muted}" FontSize="14" TextWrapping="Wrap" Margin="0,10"/>
        <UniformGrid x:Name="CalendarCards" Columns="2"/>
       </StackPanel>
      </ScrollViewer>
      <TextBlock x:Name="CalendarTotal" Grid.Row="2" Foreground="{DynamicResource Ink}" FontWeight="SemiBold" Margin="0,12,0,0" TextWrapping="Wrap"/>
     </Grid>
     <Border x:Name="SettingsPanel" Grid.Row="1" Grid.RowSpan="2" Visibility="Collapsed">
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
       <CheckBox x:Name="RoundedToggle"><TextBlock Text="Заокруглені кути" TextWrapping="Wrap"/></CheckBox>
       <TextBlock Text="Вимкни для прямих кутів вікна" Foreground="{DynamicResource Muted}" FontSize="11" Margin="26,0,0,12"/>
      </StackPanel></ScrollViewer>
       <Button x:Name="SettingsDone" Grid.Row="1" Content="Готово" HorizontalAlignment="Right" Margin="0,7,0,0" Padding="20,7"/>
      </Grid>
     </Border>
     <Border x:Name="NoteEditorPanel" Grid.Row="2" Background="{DynamicResource Canvas}" Visibility="Collapsed">
      <Grid><Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
       <TextBlock x:Name="EditorTitle" FontSize="18" FontWeight="SemiBold" Foreground="{DynamicResource Ink}" Margin="0,0,0,12"/>
       <Border Grid.Row="1" BorderBrush="{DynamicResource Accent}" BorderThickness="1" CornerRadius="8" Padding="10" Background="{DynamicResource Soft}">
        <TextBox x:Name="NoteInput" AcceptsReturn="True" TextWrapping="Wrap" VerticalScrollBarVisibility="Auto" Background="Transparent" Foreground="{DynamicResource Ink}" CaretBrush="{DynamicResource Accent}" BorderThickness="0" FontFamily="Segoe UI" FontSize="14" MaxLength="10000" ToolTip="Напиши текст нотатки"/>
       </Border>
       <TextBlock x:Name="NoteError" Grid.Row="2" Foreground="{DynamicResource Accent}" FontSize="11" TextWrapping="Wrap" Margin="0,7,0,7"/>
       <StackPanel Grid.Row="3" Orientation="Horizontal" HorizontalAlignment="Right">
        <Button x:Name="NoteCancel" Content="Скасувати" Margin="0,0,8,0"/>
        <Button x:Name="NoteSave" Content="Додати"/>
       </StackPanel>
      </Grid>
     </Border>
     <StackPanel Grid.Row="3" Margin="0,11,0,0">
      <StackPanel x:Name="ProgressPanel">
      <Grid><TextBlock x:Name="Progress" Foreground="{DynamicResource Muted}" FontSize="11"/><TextBlock Text="↘ потягни за край" Foreground="{DynamicResource Muted}" FontSize="10" HorizontalAlignment="Right"/></Grid>
      <ProgressBar x:Name="ProgressBar" Height="3" Foreground="{DynamicResource Accent}" Background="{DynamicResource Soft}" BorderThickness="0" Margin="0,7,0,6"/>
      </StackPanel>
      <CheckBox x:Name="KeepOnTop" FontSize="11" Margin="0,3,0,3"><TextBlock Text="Поверх інших вікон"/></CheckBox>
      <TextBlock x:Name="SaveStatus" Text="Зміни зберігаються автоматично" Foreground="{DynamicResource Muted}" FontSize="9" TextWrapping="Wrap"/>
     </StackPanel>
    </Grid>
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
foreach ($name in @('Glass','Paper','ThemeButton','SettingsButton','MinimizeButton','CloseButton','DragHeader','MoveHandle','TaskScale','Tasks','TaskScroll','SettingsPanel','AccentButton','CanvasButton','AccentValue','CanvasValue','RoundedToggle','SettingsDone','Progress','ProgressBar','KeepOnTop','SaveStatus','DateLabel','DayLabel','TaskCount','TaskList','EmptyDay','AddButton','AddMenu','AddTaskType','AddNoteType','NotesSection','NotesList','NoteEditorPanel','EditorTitle','NoteInput','NoteError','NoteCancel','NoteSave')) {
    Set-Variable -Name $name -Value $window.FindName($name)
}
foreach ($name in @('DayToolbar','ProgressPanel','CalendarButton','BackToCalendar','CalendarPanel','TodayButton','JournalButton','CalendarScroll','EmptyCalendar','CalendarCards','CalendarTotal')) {
    Set-Variable -Name $name -Value $window.FindName($name)
}
foreach ($name in @('BackgroundLayer','BackgroundPhoto','BackgroundChoose','BackgroundRemove','BlurControls','BlurSlider','BlurValue','SettingsScroll')) {
    Set-Variable -Name $name -Value $window.FindName($name)
}
$AddBlockType = $window.FindName('AddBlockType')
$BlockList = $window.FindName('BlockList')
$culture=[cultureinfo]::GetCultureInfo('uk-UA')
$script:editorAction = 'create_note'
$script:editorBlock = $null
$script:editorDate = $script:planner.ActiveDate
$script:currentView = 'today'
$script:settingsReturn = 'today'
$script:archiveDate = ''
$script:clockProblem = ''
$script:pendingBlur = $null
$script:loadingBlur = $false
$blurTimer = [Windows.Threading.DispatcherTimer]::new()
$blurTimer.Interval = [TimeSpan]::FromMilliseconds(320)
function Brush([string]$hex) { return [Windows.Media.BrushConverter]::new().ConvertFromString($hex) }
function Update-Progress($day) {
    $items = @(Get-DayTasks $day)
    $count = $items.Count
    $done = @($items | Where-Object IsCompleted).Count
    $TaskCount.Text = "Задачі: $count"
    $Progress.Text = "Виконано $done із $count"
    $ProgressBar.Maximum = [Math]::Max(1, $count)
    $ProgressBar.Value = $done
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
function New-TaskRow($task, $target, [bool]$editable) {
        $row = [Windows.Controls.DockPanel]::new()
        if ($editable) {
            $delete = [Windows.Controls.Button]::new()
            $delete.Content = '×'; $delete.Width = 27; $delete.Height = 26
            $delete.Padding = [Windows.Thickness]::new(0); $delete.Margin = [Windows.Thickness]::new(5,0,0,0)
            $delete.ToolTip = 'Видалити задачу'; $delete.Tag = $target
            [Windows.Automation.AutomationProperties]::SetName($delete, "Видалити задачу: $($task.Text)")
            [Windows.Controls.DockPanel]::SetDock($delete, 'Right')
            $delete.Add_Click({ param($sender)
                if ($sender.Tag.BlockId) { Change-BlockRow 'delete_subtask' $sender.Tag }
                else { Change-TaskRow 'delete_task' $sender.Tag }
            })
            [void]$row.Children.Add($delete)
        }
        $box = [Windows.Controls.CheckBox]::new()
        $box.IsChecked = $task.IsCompleted; $box.Tag = $target
        $label = [Windows.Controls.TextBlock]::new()
        $label.Text = $task.Text; $label.TextWrapping = 'Wrap'
        $box.Content = $label
        [Windows.Automation.AutomationProperties]::SetName($box, $task.Text)
        if ($editable) {
            $box.Add_Click({ param($sender)
                if ($sender.Tag.BlockId) {
                    $action = if ($sender.IsChecked) { 'complete' } else { 'uncomplete' }
                    Change-BlockRow $action $sender.Tag $sender
                } else {
                    $action = if ($sender.IsChecked) { 'complete_task' } else { 'reopen_task' }
                    Change-TaskRow $action $sender.Tag $sender
                }
            })
        } else { $box.IsEnabled = $false; $box.IsHitTestVisible = $false; $box.Focusable = $false; $box.IsTabStop = $false }
        [void]$row.Children.Add($box)
        $row
}
function New-BlockCard($block, [string]$dayDate, [bool]$editable) {
    $card = [Windows.Controls.Border]::new()
    $card.SetResourceReference([Windows.Controls.Border]::BackgroundProperty, 'Soft')
    $card.CornerRadius = [Windows.CornerRadius]::new(9)
    $card.Margin = [Windows.Thickness]::new(0,5,0,5)
    $card.Padding = [Windows.Thickness]::new(8)
    $contents = [Windows.Controls.StackPanel]::new()
    $card.Child = $contents

    $target = @{ Date = $dayDate; BlockId = $block.Id }
    $header = [Windows.Controls.DockPanel]::new()
    $toggle = [Windows.Controls.Button]::new()
    $toggle.HorizontalContentAlignment = 'Stretch'
    $toggle.Padding = [Windows.Thickness]::new(6,4,6,4)
    $toggleText = [Windows.Controls.TextBlock]::new()
    $toggleText.TextWrapping = 'Wrap'
    $done = @($block.Subtasks | Where-Object IsCompleted).Count
    $summary = "$($block.Title) · $done/$($block.Subtasks.Count)"
    $caret = if ($block.IsCollapsed) { '▸' } else { '▾' }
    $toggleText.Text = "$caret $summary"
    $toggleText.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, 'Ink')
    $toggle.Content = $toggleText
    [Windows.Automation.AutomationProperties]::SetName($toggle, "Розгорнути або згорнути: $summary")

    $body = [Windows.Controls.StackPanel]::new()
    $body.Margin = [Windows.Thickness]::new(4,4,0,0)
    $body.Visibility = if ($block.IsCollapsed) { 'Collapsed' } else { 'Visible' }
    $toggle.Tag = @{ Target = $target; Body = $body; Label = $toggleText; Summary = $summary; Editable = $editable }
    $toggle.Add_Click({ param($sender)
        $view = $sender.Tag
        if ($view.Editable -and -not (Change-BlockRow 'toggle' $view.Target)) { return }
        $opening = $view.Body.Visibility -eq 'Collapsed'
        $view.Body.Visibility = if ($opening) { 'Visible' } else { 'Collapsed' }
        $arrow = if ($opening) { '▾' } else { '▸' }
        $view.Label.Text = "$arrow $($view.Summary)"
    })
    if ($editable) {
        $remove = [Windows.Controls.Button]::new()
        $remove.Content = '×'; $remove.Width = 27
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
        $add.Content = '+ Підзадача'; $add.Tag = $target; $add.HorizontalAlignment = 'Left'
        $add.Margin = [Windows.Thickness]::new(0,4,0,0)
        $add.Add_Click({ param($sender) Show-Editor 'add_subtask' $sender.Tag })
        [void]$body.Children.Add($add)
    }
    [void]$contents.Children.Add($body)
    $card
}
function Render-Day($day, [bool]$editable = $true) {
    $date = Convert-PlannerDate $day.Date
    $DayLabel.Text = $culture.TextInfo.ToTitleCase($date.ToString('dddd', $culture))
    $DateLabel.Text = $date.ToString('d MMMM yyyy', $culture)
    $TaskList.Children.Clear()
    foreach ($task in $day.Tasks) { [void]$TaskList.Children.Add((New-TaskRow $task @{ Id = $task.Id; Date = $day.Date } $editable)) }
    $BlockList.Children.Clear()
    foreach ($block in $day.Blocks) { [void]$BlockList.Children.Add((New-BlockCard $block $day.Date $editable)) }
    $EmptyDay.Text = if ($editable) { 'Планер поки порожній. Натисни +, щоб почати.' } else { 'Цей планер порожній.' }
    $EmptyDay.Visibility = if ($day.Tasks.Count -eq 0 -and $day.Notes.Count -eq 0 -and $day.Blocks.Count -eq 0) { 'Visible' } else { 'Collapsed' }
    Render-Notes $day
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
    $archived = [DateTimeOffset]::Parse($day.ArchivedAt, [cultureinfo]::InvariantCulture)
    $card.ToolTip = "$date`nАрхівовано: $($archived.ToString('d MMMM yyyy, HH:mm', $culture))"
    [Windows.Automation.AutomationProperties]::SetName($card, "Планер за $date")
    $card.Add_Click({ param($sender) $script:archiveDate = [string]$sender.Tag; Show-PlannerView 'archive' })

    $preview = [Windows.Controls.StackPanel]::new()
    $heading = [Windows.Controls.TextBlock]::new()
    $heading.Text = (Convert-PlannerDate $day.Date).ToString('d MMM', $culture)
    $heading.FontSize = 14; $heading.FontWeight = 'SemiBold'
    $heading.SetResourceReference([Windows.Controls.TextBlock]::ForegroundProperty, 'Ink')
    [void]$preview.Children.Add($heading)
    $items = @(Get-DayTasks $day)
    $done = @($items | Where-Object IsCompleted).Count
    $summary = [Windows.Controls.TextBlock]::new()
    $summary.Text = "$done із $($items.Count) виконано"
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
    $CalendarTotal.Text = "Усього виконано задач: $(Get-PlannerCompletedTotal $script:planner)"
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
    if ($script:currentView -eq 'settings' -and $view -ne 'settings' -and -not (Save-PendingBlur)) { return }
    $script:currentView = $view
    $AddMenu.IsOpen = $false
    $dayVisible = $view -in @('today', 'archive')
    $DayToolbar.Visibility = if ($dayVisible -or $view -eq 'editor') { 'Visible' } else { 'Collapsed' }
    $ProgressPanel.Visibility = if ($dayVisible) { 'Visible' } else { 'Collapsed' }
    $TaskScroll.Visibility = if ($dayVisible) { 'Visible' } else { 'Collapsed' }
    $CalendarPanel.Visibility = if ($view -eq 'calendar') { 'Visible' } else { 'Collapsed' }
    $SettingsPanel.Visibility = if ($view -eq 'settings') { 'Visible' } else { 'Collapsed' }
    $NoteEditorPanel.Visibility = if ($view -eq 'editor') { 'Visible' } else { 'Collapsed' }
    $AddButton.Visibility = if ($view -eq 'today') { 'Visible' } else { 'Collapsed' }
    $BackToCalendar.Visibility = if ($view -eq 'archive') { 'Visible' } else { 'Collapsed' }
    switch ($view) {
        today { Render-Day $script:planner.Days[$script:planner.ActiveDate]; $TaskScroll.ScrollToTop() }
        archive { Render-Day $script:planner.Days[$script:archiveDate] $false; $TaskScroll.ScrollToTop() }
        calendar { $DayLabel.Text = 'Календар'; Render-Calendar }
        settings { $DayLabel.Text = 'Налаштування' }
        editor {
            $day = $script:planner.Days[$script:planner.ActiveDate]
            $date = Convert-PlannerDate $day.Date
            $DayLabel.Text = $culture.TextInfo.ToTitleCase($date.ToString('dddd', $culture))
            $DateLabel.Text = $date.ToString('d MMMM yyyy', $culture)
            Update-Progress $day
            [void]$NoteInput.Focus()
        }
    }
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
    $script:editorDate = $script:planner.ActiveDate
    if ($NoteInput.Text) { $NoteError.Text = 'Настав новий день. Чернетку буде додано до дати, показаної вище.' }
    if ($script:editorAction -eq 'add_subtask' -and $script:editorBlock.Date -cne $script:editorDate) {
        $script:editorAction = 'create_task'
        $script:editorBlock = $null
        $EditorTitle.Text = 'Нова задача'
        $NoteInput.MaxLength = 10000
        $NoteInput.AcceptsReturn = $true
        $NoteError.Text = 'Блок в архіві. Чернетку можна зберегти як задачу нового дня.'
    }
    if ($script:currentView -eq 'editor') { Show-PlannerView 'editor' }
    elseif ($script:currentView -ne 'settings') { Show-PlannerView 'today' }
    $SaveStatus.Text = 'Попередній день додано до календаря'
    return 'changed'
}
function Change-TaskRow([string]$action, $target, $box = $null) {
    $now = Get-PlannerNow
    $status = Sync-ActiveDay $now
    if ($status -ne 'ready' -or $target.Date -cne $script:planner.ActiveDate) {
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
    if ($status -ne 'ready' -or $target.Date -cne $script:planner.ActiveDate) {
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
function Show-Editor([string]$action, $target = $null) {
    $status = Sync-ActiveDay
    if ($status -eq 'blocked' -or ($target -and $target.Date -cne $script:planner.ActiveDate)) { return }
    if ($action -ne $script:editorAction -or $target.BlockId -cne $script:editorBlock.BlockId) { $NoteInput.Clear() }
    $script:editorAction = $action
    $script:editorBlock = $target
    $script:editorDate = $script:planner.ActiveDate
    $EditorTitle.Text = switch ($action) {
        create_task { 'Нова задача' }
        create_block { 'Новий блок' }
        add_subtask { 'Нова підзадача' }
        default { 'Нова нотатка' }
    }
    $NoteInput.MaxLength = switch ($action) { create_block { 160 }; add_subtask { 1000 }; default { 10000 } }
    $NoteInput.AcceptsReturn = $action -ne 'create_block'
    $NoteInput.ToolTip = 'Введи текст'
    $NoteError.Text = ''
    Show-PlannerView 'editor'
}
function Close-Editor {
    $NoteInput.Clear(); $NoteError.Text = ''
    Show-PlannerView 'today'
}
function Save-Editor {
    $now = Get-PlannerNow
    if ((Sync-ActiveDay $now) -ne 'ready') { return }
    $value = $NoteInput.Text.Trim()
    if ([string]::IsNullOrWhiteSpace($value)) { $NoteError.Text = 'Спершу введи текст.'; return }
    try {
        if ($script:editorAction -in @('create_block', 'add_subtask')) {
            $action = if ($script:editorAction -eq 'create_block') { 'create' } else { 'add' }
            $script:planner = Set-PlannerBlock -Root $dataRoot -State $script:planner -Date $script:editorDate -Now $now -Action $action -Text $value -BlockId $script:editorBlock.BlockId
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
        if ($script:currentView -eq 'today') { Render-Day $script:planner.Days[$script:planner.ActiveDate] }
        elseif ($script:currentView -eq 'calendar') { Render-Calendar }
        elseif ($script:currentView -eq 'editor') { Update-Progress $script:planner.Days[$script:planner.ActiveDate] }
        $SaveStatus.Text = "Імпортовано блоків: $($result.Imported)"
    }
    if ($result.Rejected) { $SaveStatus.Text = 'Некоректний файл блоку позначено як відхилений.' }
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
function Apply-Appearance {
    $canvasHex = if ($script:prefs.Theme -eq 'Dark') { $script:prefs.DarkCanvas } else { $script:prefs.LightCanvas }
    $canvasColor = [Windows.Media.ColorConverter]::ConvertFromString($canvasHex)
    $bright = (0.2126*$canvasColor.R + 0.7152*$canvasColor.G + 0.0722*$canvasColor.B) -gt 140
    $window.Resources['Canvas'] = Brush $canvasHex
    $window.Resources['Accent'] = Brush $script:prefs.Accent
    $accentColor = [Windows.Media.ColorConverter]::ConvertFromString($script:prefs.Accent)
    $accentBright = (0.2126*$accentColor.R + 0.7152*$accentColor.G + 0.0722*$accentColor.B) -gt 155
    $window.Resources['Tick'] = Brush $(if ($accentBright) { '#19151E' } else { '#FFFFFF' })
    if ($bright) {
        $window.Resources['Ink'] = Brush '#24202D'; $window.Resources['Muted'] = Brush '#746A80'; $window.Resources['Line'] = Brush '#C5BBCE'; $window.Resources['Soft'] = Brush '#EAE5F0'
        if ($BackgroundPhoto.Source) { $window.Resources['Muted'] = Brush '#494153'; $window.Resources['Line'] = Brush '#6A6075' }
    } else {
        $window.Resources['Ink'] = Brush '#F5F0FA'; $window.Resources['Muted'] = Brush '#B0A5BC'; $window.Resources['Line'] = Brush '#64576F'; $window.Resources['Soft'] = Brush '#302936'
        if ($BackgroundPhoto.Source) { $window.Resources['Muted'] = Brush '#DED6E7'; $window.Resources['Line'] = Brush '#AEA1BB' }
    }
    $gradient = [Windows.Media.LinearGradientBrush]::new()
    $gradient.StartPoint = [Windows.Point]::new(0,0); $gradient.EndPoint = [Windows.Point]::new(1,1)
    $gradient.GradientStops.Add([Windows.Media.GradientStop]::new([Windows.Media.ColorConverter]::ConvertFromString('#C0FFFFFF'),0))
    $gradient.GradientStops.Add([Windows.Media.GradientStop]::new([Windows.Media.ColorConverter]::ConvertFromString('#A0' + $script:prefs.Accent.Substring(1)),0.4))
    $gradient.GradientStops.Add([Windows.Media.GradientStop]::new([Windows.Media.ColorConverter]::ConvertFromString('#25FFFFFF'),0.7))
    $gradient.GradientStops.Add([Windows.Media.GradientStop]::new($accentColor,1))
    $Glass.BorderBrush = $gradient
    $Glass.Background = Brush ('#18' + $script:prefs.Accent.Substring(1))
    $Glass.Effect.Color = $accentColor
    $Glass.CornerRadius = [Windows.CornerRadius]::new($(if ($script:prefs.Rounded) { 22 } else { 0 }))
    $Paper.CornerRadius = [Windows.CornerRadius]::new($(if ($script:prefs.Rounded) { 18 } else { 0 }))
    Update-BackgroundBounds
    $RoundedToggle.IsChecked = $script:prefs.Rounded
    $KeepOnTop.IsChecked = $script:prefs.Topmost; $window.Topmost = $script:prefs.Topmost
    $ThemeButton.Content = if ($script:prefs.Theme -eq 'Dark') { '☀' } else { '☾' }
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
$BackToCalendar.Add_Click({ Show-PlannerView 'calendar' })
$TodayButton.Add_Click({ Show-PlannerView 'today' })
$JournalButton.Add_Click({ Save-Journal })
$AddButton.Add_Click({ $AddMenu.IsOpen = -not $AddMenu.IsOpen; if ($AddMenu.IsOpen) { [void]$AddTaskType.Focus() } })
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
$BlurSlider.Add_ValueChanged({
    if ($script:loadingBlur) { return }
    $script:pendingBlur = [int]$BlurSlider.Value
    Update-BackgroundEffect
    $blurTimer.Stop(); $blurTimer.Start()
})
$blurTimer.Add_Tick({ [void](Save-PendingBlur) })
$Paper.Add_SizeChanged({ Update-BackgroundBounds })
$window.Add_Closing({ param($sender, $eventArgs) if (-not (Save-PendingBlur)) { $eventArgs.Cancel = $true } })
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
    $box = $TaskList.Children[0].Children[1]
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
    if ($window.Left -ne $oldLeft-45 -or $window.Top -ne $oldTop+25) { throw 'Window drag failed' }
    $endMove=[Windows.Controls.Primitives.DragCompletedEventArgs]::new(-45,25,$false)
    $endMove.RoutedEvent=[Windows.Controls.Primitives.Thumb]::DragCompletedEvent
    $MoveHandle.RaiseEvent($endMove)
    $savedPrefs=Get-Content -LiteralPath $settingsPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($savedPrefs.WindowLeft -ne $window.Left -or $savedPrefs.WindowTop -ne $window.Top) { throw 'Window position persistence failed' }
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
        $box = $TaskList.Children[$TaskList.Children.Count - 1].Children[1]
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
    $box = $TaskList.Children[0].Children[1]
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
        $AddButton.Visibility -ne 'Collapsed' -or -not [object]::ReferenceEquals($script:planner, $calendarState)) { throw 'Read-only archived planner failed.' }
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
    $box = $TaskList.Children[0].Children[1]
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
    $box = $body.Children[0].Children[1]
    $box.IsChecked = $true
    $box.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $header = $BlockList.Children[0].Child.Children[0]
    $toggle = $header.Children[1]
    if ($toggle.Content.Text -notmatch '1/2$') { throw 'Block progress did not update.' }
    $toggle.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    if ($toggle.Tag.Body.Visibility -ne 'Collapsed' -or -not (Open-PlannerStore -Root $dataRoot -Now $script:testNow).Days[$active].Blocks[0].IsCollapsed) {
        throw 'Block did not persist collapse.'
    }
    $toggle.RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $body = $toggle.Tag.Body
    $box = $body.Children[0].Children[1]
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
    if ($script:planner.Days[$newDate].Blocks[0].Id -ne 'verify-closed' -or $script:planner.Days[$newDate].Tasks.Count -ne 0 -or
        $script:planner.Days[$active].Blocks[0].Id -ne $importId -or (Get-PlannerCompletedTotal $script:planner) -ne 4) { throw 'Startup inbox or archive failed.' }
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
    $BlockList.Children[0].Child.Children[0].Children[0].RaiseEvent([Windows.RoutedEventArgs]::new($click))
    $null = Submit-VerifyBlock
    Update-PlannerInbox
    if ($script:planner.Days[$newDate].Blocks.Count -ne 0) { throw 'Deleted ID was accepted again.' }
    $fixture = Join-Path $PSScriptRoot 'block-fixture.json'
    $null = Submit-VerifyBlock
    Update-PlannerInbox
    if ($script:planner.Days[$newDate].Blocks.Count -ne 0) { throw 'Earlier day ID was accepted again.' }
    $invalidFixture = Join-Path $PSScriptRoot 'bad-block.json'
    Write-PlannerText $invalidFixture '{"Id":"bad","Title":"Bad","Subtasks":[{"Text":"bad","IsCompleted":"false"}]}'
    $invalidResult = Start-Process -FilePath $psExe -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -File "' + $importer + '" -File "' + $invalidFixture + '"') -WindowStyle Hidden -Wait -PassThru -RedirectStandardError (Join-Path $PSScriptRoot 'bad-block.log')
    if ($invalidResult.ExitCode -eq 0 -or (Test-Path -LiteralPath (Join-Path $dataRoot 'block-inbox\block-bad.json'))) { throw 'Invalid block data was queued.' }
    Export-PlannerJournal -State $script:planner -Path $journalPath
    $subtaskJournal = @(Get-Content -LiteralPath $journalPath -Encoding UTF8 | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object BlockId -EQ $importId)
    if ($subtaskJournal.Count -ne 3 -or $subtaskJournal[1].Type -ne 'completed') { throw 'Subtask JSONL export failed.' }

    $window.Close()
    'PASS: repeatable WPF task lifecycle, notes, atomic save failure, legacy migration, protected corrupt data, window appearance and position'
    'PASS: WPF timer midnight transition, missed days, draft preservation, read-only calendar, hover metadata and completed total'
    'PASS: calendar JSONL export across three dates, deleted tasks, Unicode, cancel, empty history, replacement and write failure'
    'PASS: PNG and JPEG backgrounds, live blur, persistence, all views, invalid image replacement, fallback and removal'
    'PASS: schema v1 backup and migration, block UI lifecycle, calendar preview, read-only archive and subtask journal'
    'PASS: companion script, live inbox, failed write retry, duplicate IDs, invalid input and queued import on startup'
    return
}
$dayTimer = New-PlannerDayTimer ([TimeSpan]::FromSeconds(1))
$window.Add_Activated({ [void](Sync-ActiveDay) })
$window.Add_Closed({ $dayTimer.Stop() })
$window.Add_ContentRendered({ $window.Activate() | Out-Null })
try { $dayTimer.Start(); [void]$window.ShowDialog() } finally { $dayTimer.Stop(); $instanceMutex.ReleaseMutex(); $instanceMutex.Dispose() }
