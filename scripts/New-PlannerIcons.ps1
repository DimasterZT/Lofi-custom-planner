param([string]$OutputFolder = (Join-Path (Split-Path $PSScriptRoot -Parent) 'src\assets\icons'), [string]$PreviewPath = '')
# Draws the built-in planner icons as multi-size .ico files (16-256 px). Run again after changing a design.
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework
Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'src\PlannerIcon.psm1') -Force

function Get-Color([string]$hex) { [Windows.Media.ColorConverter]::ConvertFromString($hex) }
function New-Gradient([string]$from, [string]$to) {
    $brush = [Windows.Media.LinearGradientBrush]::new((Get-Color $from), (Get-Color $to), [Windows.Point]::new(0, 0), [Windows.Point]::new(1, 1))
    $brush.Freeze(); $brush
}
function New-Pen($brush, [double]$width) {
    $pen = [Windows.Media.Pen]::new($brush, $width)
    $pen.StartLineCap = 'Round'; $pen.EndLineCap = 'Round'; $pen.LineJoin = 'Round'
    $pen.Freeze(); $pen
}
function Draw-Tile($drawing, [string]$from, [string]$to, [string]$edge) {
    $drawing.DrawRoundedRectangle((New-Gradient $from $to), (New-Pen ([Windows.Media.SolidColorBrush]::new((Get-Color $edge))) 6), [Windows.Rect]::new(7, 7, 242, 242), 58, 58)
}
function Draw-Calendar($drawing, [string]$from, [string]$to, [string]$ink) {
    $inkBrush = [Windows.Media.SolidColorBrush]::new((Get-Color $ink))
    $drawing.DrawRoundedRectangle((New-Gradient $from $to), $null, [Windows.Rect]::new(50, 66, 156, 142), 28, 28)
    $drawing.DrawLine((New-Pen ([Windows.Media.SolidColorBrush]::new((Get-Color ('#66' + $ink.Substring(1))))) 7), [Windows.Point]::new(70, 106), [Windows.Point]::new(186, 106))
    foreach ($x in 90, 166) { $drawing.DrawLine((New-Pen $inkBrush 18), [Windows.Point]::new($x, 50), [Windows.Point]::new($x, 80)) }
    $check = [Windows.Media.StreamGeometry]::Parse('M 94 154 L 118 178 L 164 130')
    $drawing.DrawGeometry($null, (New-Pen $inkBrush 21), $check)
}

$designs = [ordered]@{
    planner = {
        param($drawing)
        Draw-Tile $drawing '#25222F' '#0E0D14' '#590180FE'
        Draw-Calendar $drawing '#3EA0FF' '#0168DC' '#FFFFFF'
    }
    pink = {
        param($drawing)
        Draw-Tile $drawing '#25222F' '#0E0D14' '#59EC4899'
        Draw-Calendar $drawing '#F57BBE' '#D61F72' '#FFFFFF'
    }
    moon = {
        param($drawing)
        Draw-Tile $drawing '#1E2444' '#0A0C18' '#594F7CFF'
        $moon = [Windows.Media.CombinedGeometry]::new('Exclude',
            [Windows.Media.EllipseGeometry]::new([Windows.Point]::new(122, 134), 74, 74),
            [Windows.Media.EllipseGeometry]::new([Windows.Point]::new(162, 100), 64, 64))
        $drawing.DrawGeometry((New-Gradient '#FFE29A' '#F5A524'), $null, $moon)
        $star = [Windows.Media.SolidColorBrush]::new((Get-Color '#8CC6FF'))
        $drawing.DrawGeometry($star, $null, [Windows.Media.StreamGeometry]::Parse('M 186 136 L 194 160 L 218 168 L 194 176 L 186 200 L 178 176 L 154 168 L 178 160 Z'))
        $drawing.DrawEllipse($star, $null, [Windows.Point]::new(204, 82), 9, 9)
    }
    light = {
        param($drawing)
        Draw-Tile $drawing '#FFFFFF' '#E6E1EE' '#C5BBCE'
        Draw-Calendar $drawing '#3EA0FF' '#0168DC' '#FFFFFF'
    }
}

[void][IO.Directory]::CreateDirectory($OutputFolder)
$previews = @()
foreach ($name in $designs.Keys) {
    $design = $designs[$name]
    $render = {
        param($size)
        $visual = [Windows.Media.DrawingVisual]::new()
        $drawing = $visual.RenderOpen()
        try {
            $drawing.PushTransform([Windows.Media.ScaleTransform]::new($size / 256.0, $size / 256.0))
            & $design $drawing
            $drawing.Pop()
        } finally { $drawing.Close() }
        $bitmap = [Windows.Media.Imaging.RenderTargetBitmap]::new($size, $size, 96, 96, [Windows.Media.PixelFormats]::Pbgra32)
        $bitmap.Render($visual)
        $bitmap
    }
    $path = Join-Path $OutputFolder "$name.ico"
    [IO.File]::WriteAllBytes($path, (ConvertTo-PlannerIconBytes -Render $render))
    $decoder = Read-PlannerIcon $path
    $previews += , @($decoder.Frames)
    "Wrote $path ($($decoder.Frames.Count) sizes)"
}

if ($PreviewPath) {
    # A contact sheet of every size on dark and light backgrounds, for checking the designs by eye.
    $visual = [Windows.Media.DrawingVisual]::new()
    $drawing = $visual.RenderOpen()
    $width = 700; $height = 300 * $previews.Count
    $drawing.DrawRectangle([Windows.Media.SolidColorBrush]::new((Get-Color '#202020')), $null, [Windows.Rect]::new(0, 0, $width, $height))
    $drawing.DrawRectangle([Windows.Media.SolidColorBrush]::new((Get-Color '#F3F3F3')), $null, [Windows.Rect]::new(0, 0, 120, $height))
    for ($row = 0; $row -lt $previews.Count; $row++) {
        $x = 130
        foreach ($frame in $previews[$row]) {
            $drawing.DrawImage($frame, [Windows.Rect]::new($x, $row * 300 + 20, $frame.PixelWidth, $frame.PixelHeight))
            if ($frame.PixelWidth -le 48) { $drawing.DrawImage($frame, [Windows.Rect]::new(10 + ($frame.PixelWidth % 40), $row * 300 + 20 + $frame.PixelWidth * 2, $frame.PixelWidth, $frame.PixelHeight)) }
            $x += $frame.PixelWidth + 8
        }
    }
    $drawing.Close()
    $sheet = [Windows.Media.Imaging.RenderTargetBitmap]::new($width, $height, 96, 96, [Windows.Media.PixelFormats]::Pbgra32)
    $sheet.Render($visual)
    $encoder = [Windows.Media.Imaging.PngBitmapEncoder]::new()
    $encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($sheet))
    $stream = [IO.File]::Create($PreviewPath)
    try { $encoder.Save($stream) } finally { $stream.Dispose() }
    "Preview: $PreviewPath"
}
