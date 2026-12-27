Set-StrictMode -Version 2.0
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase

if (-not ('LofiPlannerShell' -as [type])) {
    Add-Type @'
using System;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;
using System.Text;

public static class LofiPlannerShell {
    [StructLayout(LayoutKind.Sequential, Pack = 4)]
    private struct PropertyKey { public Guid Format; public uint Id; public PropertyKey(Guid format, uint id) { Format = format; Id = id; } }

    [StructLayout(LayoutKind.Explicit, Size = 24)]
    private struct PropVariant { [FieldOffset(0)] public ushort Type; [FieldOffset(8)] public IntPtr Value; }

    [ComImport, Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IPropertyStore {
        [PreserveSig] int GetCount(out uint count);
        [PreserveSig] int GetAt(uint index, out PropertyKey key);
        [PreserveSig] int GetValue(ref PropertyKey key, out PropVariant value);
        [PreserveSig] int SetValue(ref PropertyKey key, ref PropVariant value);
        [PreserveSig] int Commit();
    }

    [ComImport, Guid("000214F9-0000-0000-C000-000000000046"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IShellLinkW {
        void GetPath([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder file, int size, IntPtr data, uint flags);
        void GetIDList(out IntPtr list);
        void SetIDList(IntPtr list);
        void GetDescription([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder text, int size);
        void SetDescription([MarshalAs(UnmanagedType.LPWStr)] string text);
        void GetWorkingDirectory([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder path, int size);
        void SetWorkingDirectory([MarshalAs(UnmanagedType.LPWStr)] string path);
        void GetArguments([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder text, int size);
        void SetArguments([MarshalAs(UnmanagedType.LPWStr)] string text);
        void GetHotkey(out short key);
        void SetHotkey(short key);
        void GetShowCmd(out int command);
        void SetShowCmd(int command);
        void GetIconLocation([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder path, int size, out int index);
        void SetIconLocation([MarshalAs(UnmanagedType.LPWStr)] string path, int index);
        void SetRelativePath([MarshalAs(UnmanagedType.LPWStr)] string path, uint reserved);
        void Resolve(IntPtr window, uint flags);
        void SetPath([MarshalAs(UnmanagedType.LPWStr)] string path);
    }

    [ComImport, Guid("00021401-0000-0000-C000-000000000046")]
    private class ShellLink { }

    [DllImport("shell32.dll")]
    private static extern int SHGetPropertyStoreForWindow(IntPtr window, ref Guid iid, [MarshalAs(UnmanagedType.Interface)] out IPropertyStore store);

    [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
    private static extern void SHChangeNotify(int eventId, uint flags, string first, IntPtr second);

    [DllImport("ole32.dll")]
    private static extern int PropVariantClear(ref PropVariant value);

    private static readonly Guid AppModel = new Guid("9F4C2855-9F79-4B39-A8D0-E1D42DE1D5F3");
    private static PropertyKey RelaunchCommand = new PropertyKey(AppModel, 2);
    private static PropertyKey RelaunchIcon = new PropertyKey(AppModel, 3);
    private static PropertyKey RelaunchName = new PropertyKey(AppModel, 4);
    private static PropertyKey AppId = new PropertyKey(AppModel, 5);

    private static void SetText(IPropertyStore store, PropertyKey key, string text) {
        PropVariant value = new PropVariant();
        if (!String.IsNullOrEmpty(text)) { value.Type = 31; value.Value = Marshal.StringToCoTaskMemUni(text); }
        try { Marshal.ThrowExceptionForHR(store.SetValue(ref key, ref value)); }
        finally { PropVariantClear(ref value); }
    }

    private static string GetText(IPropertyStore store, PropertyKey key) {
        PropVariant value;
        if (store.GetValue(ref key, out value) != 0) return null;
        try { return value.Type == 31 ? Marshal.PtrToStringUni(value.Value) : null; }
        finally { PropVariantClear(ref value); }
    }

    // The taskbar groups windows by this ID and pins the relaunch command with its icon instead of powershell.exe.
    public static void SetWindowIdentity(IntPtr window, string appId, string command, string name, string icon) {
        Guid iid = typeof(IPropertyStore).GUID;
        IPropertyStore store;
        Marshal.ThrowExceptionForHR(SHGetPropertyStoreForWindow(window, ref iid, out store));
        try {
            SetText(store, RelaunchCommand, command);
            SetText(store, RelaunchName, name);
            SetText(store, RelaunchIcon, icon);
            SetText(store, AppId, appId);
        } finally { Marshal.ReleaseComObject(store); }
    }

    public static void SaveShortcut(string path, string target, string arguments, string folder, string icon, string appId, string description) {
        object link = new ShellLink();
        try {
            IShellLinkW shell = (IShellLinkW)link;
            shell.SetPath(target);
            shell.SetArguments(arguments);
            shell.SetWorkingDirectory(folder);
            shell.SetIconLocation(icon, 0);
            shell.SetDescription(description);
            shell.SetShowCmd(7);
            IPropertyStore store = (IPropertyStore)link;
            SetText(store, AppId, appId);
            Marshal.ThrowExceptionForHR(store.Commit());
            ((IPersistFile)link).Save(path, true);
        } finally { Marshal.ReleaseComObject(link); }
        Notify(path);
    }

    // Returns target, arguments, icon path and AppUserModelID of an existing shortcut.
    public static string[] ReadShortcut(string path) {
        object link = new ShellLink();
        try {
            ((IPersistFile)link).Load(path, 0);
            IShellLinkW shell = (IShellLinkW)link;
            StringBuilder target = new StringBuilder(1024), arguments = new StringBuilder(4096), icon = new StringBuilder(1024);
            int index;
            shell.GetPath(target, target.Capacity, IntPtr.Zero, 4);
            shell.GetArguments(arguments, arguments.Capacity);
            shell.GetIconLocation(icon, icon.Capacity, out index);
            return new string[] { target.ToString(), arguments.ToString(), icon.ToString(), GetText((IPropertyStore)link, AppId) };
        } finally { Marshal.ReleaseComObject(link); }
    }

    public static void SetShortcutIcon(string path, string icon) {
        object link = new ShellLink();
        try {
            ((IPersistFile)link).Load(path, 2);
            ((IShellLinkW)link).SetIconLocation(icon, 0);
            ((IPersistFile)link).Save(path, true);
        } finally { Marshal.ReleaseComObject(link); }
        Notify(path);
    }

    public static void Notify(string path) {
        SHChangeNotify(0x2000, 0x0005, path, IntPtr.Zero);
        SHChangeNotify(0x08000000, 0, null, IntPtr.Zero);
    }
}
'@
}

$script:IconSizes = @(16, 20, 24, 32, 40, 48, 64, 128, 256)

function ConvertTo-PlannerIconBytes {
    <# Builds a Windows .ico from a renderer that returns a square BitmapSource for each requested pixel size. #>
    param([Parameter(Mandatory)][scriptblock]$Render)
    $images = foreach ($size in $script:IconSizes) {
        $frame = [Windows.Media.Imaging.FormatConvertedBitmap]::new((& $Render $size), [Windows.Media.PixelFormats]::Bgra32, $null, 0)
        if ($frame.PixelWidth -ne $size -or $frame.PixelHeight -ne $size) { throw "Icon frame $size has the wrong size." }
        $stride = $size * 4
        $pixels = [byte[]]::new($stride * $size)
        $frame.CopyPixels($pixels, $stride, 0)
        $data = [IO.MemoryStream]::new()
        if ($size -ge 256) {
            $encoder = [Windows.Media.Imaging.PngBitmapEncoder]::new()
            $encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($frame))
            $encoder.Save($data)
        } else {
            # Classic 32-bit DIB entries keep small sizes sharp in every shell surface.
            $writer = [IO.BinaryWriter]::new($data)
            $writer.Write([int]40); $writer.Write([int]$size); $writer.Write([int]($size * 2))
            $writer.Write([int16]1); $writer.Write([int16]32); $writer.Write([int]0); $writer.Write([int]($stride * $size))
            $writer.Write([int]0); $writer.Write([int]0); $writer.Write([int]0); $writer.Write([int]0)
            for ($row = $size - 1; $row -ge 0; $row--) { $writer.Write($pixels, $row * $stride, $stride) }
            $maskStride = [int]([Math]::Ceiling($size / 32.0) * 4)
            $writer.Write([byte[]]::new($maskStride * $size))
            $writer.Flush()
        }
        @{ Size = $size; Bytes = $data.ToArray() }
    }
    $output = [IO.MemoryStream]::new()
    $writer = [IO.BinaryWriter]::new($output)
    $writer.Write([int16]0); $writer.Write([int16]1); $writer.Write([int16]$images.Count)
    $offset = 6 + 16 * $images.Count
    foreach ($image in $images) {
        $edge = if ($image.Size -ge 256) { 0 } else { $image.Size }
        $writer.Write([byte]$edge); $writer.Write([byte]$edge); $writer.Write([byte]0); $writer.Write([byte]0)
        $writer.Write([int16]1); $writer.Write([int16]32); $writer.Write([int]$image.Bytes.Length); $writer.Write([int]$offset)
        $offset += $image.Bytes.Length
    }
    foreach ($image in $images) { $writer.Write($image.Bytes) }
    $writer.Flush()
    , $output.ToArray()
}

function Read-PlannerIcon {
    <# Decodes an .ico file without locking it and returns the decoder, so WPF can pick each frame size. #>
    param([Parameter(Mandatory)][string]$Path)
    $info = [IO.FileInfo]::new($Path)
    if (-not $info.Exists) { throw 'The icon file was not found.' }
    if ($info.Length -gt 4MB) { throw 'The icon file is larger than 4 MB.' }
    $stream = [IO.MemoryStream]::new([IO.File]::ReadAllBytes($Path))
    $decoder = [Windows.Media.Imaging.BitmapDecoder]::Create($stream, 'None', 'OnLoad')
    if ($decoder -isnot [Windows.Media.Imaging.IconBitmapDecoder] -or $decoder.Frames.Count -lt 1) { throw 'The file is not a Windows icon.' }
    $decoder
}

function Get-PlannerIconPreview {
    <# The closest frame to the requested size, for showing an icon inside the planner. #>
    param([Parameter(Mandatory)]$Decoder, [int]$Size = 32)
    $best = $null
    foreach ($frame in $Decoder.Frames) {
        if ($null -eq $best) { $best = $frame; continue }
        $better = if ($best.PixelWidth -lt $Size) { $frame.PixelWidth -gt $best.PixelWidth } else { $frame.PixelWidth -ge $Size -and $frame.PixelWidth -lt $best.PixelWidth }
        if ($better) { $best = $frame }
    }
    $best
}

function ConvertTo-PlannerIconFromImage {
    <# Turns a PNG or ICO file into planner icon bytes; PNG images are centred on a transparent square. #>
    param([Parameter(Mandatory)][string]$Path)
    $info = [IO.FileInfo]::new($Path)
    if (-not $info.Exists) { throw 'The image was not found.' }
    if ($info.Length -gt 16MB) { throw 'The image is larger than 16 MB.' }
    $bytes = [IO.File]::ReadAllBytes($Path)
    $decoder = [Windows.Media.Imaging.BitmapDecoder]::Create([IO.MemoryStream]::new($bytes), 'PreservePixelFormat', 'OnLoad')
    if ($decoder -is [Windows.Media.Imaging.IconBitmapDecoder]) {
        if ($bytes.Length -gt 4MB) { throw 'The icon file is larger than 4 MB.' }
        return , $bytes
    }
    if ($decoder -isnot [Windows.Media.Imaging.PngBitmapDecoder]) { throw 'Choose a PNG or ICO file.' }
    $source = $decoder.Frames[0]
    if ($source.PixelWidth -lt 1 -or $source.PixelHeight -lt 1 -or $source.PixelWidth * [long]$source.PixelHeight -gt 64000000) { throw 'The image size is not supported.' }
    ConvertTo-PlannerIconBytes -Render {
        param($size)
        $edge = [Math]::Max($source.PixelWidth, $source.PixelHeight)
        $width = $size * $source.PixelWidth / $edge; $height = $size * $source.PixelHeight / $edge
        $image = $source
        # Halve large images first so tiny frames stay smooth instead of aliased.
        while ($image.PixelWidth -ge $width * 4 -and $image.PixelHeight -ge $height * 4 -and $image.PixelWidth -gt 2) {
            $image = [Windows.Media.Imaging.TransformedBitmap]::new($image, [Windows.Media.ScaleTransform]::new(0.5, 0.5))
        }
        $visual = [Windows.Media.DrawingVisual]::new()
        [Windows.Media.RenderOptions]::SetBitmapScalingMode($visual, 'HighQuality')
        $drawing = $visual.RenderOpen()
        try { $drawing.DrawImage($image, [Windows.Rect]::new(($size - $width) / 2, ($size - $height) / 2, $width, $height)) } finally { $drawing.Close() }
        $bitmap = [Windows.Media.Imaging.RenderTargetBitmap]::new($size, $size, 96, 96, [Windows.Media.PixelFormats]::Pbgra32)
        $bitmap.Render($visual)
        $bitmap
    }
}

function Set-PlannerWindowIdentity {
    param([Parameter(Mandatory)][IntPtr]$Handle, [Parameter(Mandatory)][string]$AppId, [string]$Command, [string]$Name, [string]$IconPath, [switch]$Refresh)
    # The taskbar keeps the first icon of an AppUserModelID window; clearing the ID makes it read the new one.
    if ($Refresh) { [LofiPlannerShell]::SetWindowIdentity($Handle, '', '', '', '') }
    [LofiPlannerShell]::SetWindowIdentity($Handle, $AppId, $Command, $Name, $(if ($IconPath) { "$IconPath,0" } else { '' }))
}

function New-PlannerShortcut {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Target, [string]$Arguments = '', [string]$WorkingDirectory = '',
        [Parameter(Mandatory)][string]$IconPath, [Parameter(Mandatory)][string]$AppId, [string]$Description = '')
    [LofiPlannerShell]::SaveShortcut($Path, $Target, $Arguments, $WorkingDirectory, $IconPath, $AppId, $Description)
}

function Read-PlannerShortcut {
    param([Parameter(Mandatory)][string]$Path)
    $values = [LofiPlannerShell]::ReadShortcut($Path)
    [pscustomobject]@{ Target = $values[0]; Arguments = $values[1]; IconPath = $values[2]; AppId = $values[3] }
}

function Test-PlannerShortcut {
    <# True when a shortcut starts this planner copy or carries its AppUserModelID. #>
    param([Parameter(Mandatory)]$Shortcut, [Parameter(Mandatory)][string]$AppId, [string[]]$ScriptPaths = @())
    if ($Shortcut.AppId -and $Shortcut.AppId -ceq $AppId) { return $true }
    foreach ($script in $ScriptPaths) {
        if ($script -and $Shortcut.Arguments.IndexOf($script, [StringComparison]::OrdinalIgnoreCase) -ge 0) { return $true }
    }
    $false
}

function Update-PlannerShortcuts {
    <# Points every shortcut of this planner in the given folders at the icon and returns how many were updated. #>
    param([string[]]$Folders = @(), [Parameter(Mandatory)][string]$IconPath, [Parameter(Mandatory)][string]$AppId, [string[]]$ScriptPaths = @())
    $updated = 0
    foreach ($folder in $Folders) {
        if (-not $folder -or -not [IO.Directory]::Exists($folder)) { continue }
        foreach ($file in [IO.Directory]::GetFiles($folder, '*.lnk')) {
            try {
                $shortcut = Read-PlannerShortcut $file
                if (-not (Test-PlannerShortcut $shortcut $AppId $ScriptPaths)) { continue }
                if ($shortcut.IconPath -cne $IconPath) { [LofiPlannerShell]::SetShortcutIcon($file, $IconPath) }
                $updated++
            } catch { Write-Verbose "Skipped shortcut ${file}: $($_.Exception.Message)" }
        }
    }
    $updated
}

Export-ModuleMember -Function ConvertTo-PlannerIconBytes, Read-PlannerIcon, Get-PlannerIconPreview, ConvertTo-PlannerIconFromImage,
    Set-PlannerWindowIdentity, New-PlannerShortcut, Read-PlannerShortcut, Test-PlannerShortcut, Update-PlannerShortcuts
