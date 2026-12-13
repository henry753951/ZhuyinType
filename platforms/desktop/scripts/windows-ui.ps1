# Exercise the packaged binary without registering a TSF service or changing the runner's input source.
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class NativeWindow {
    [StructLayout(LayoutKind.Sequential)]
    public struct Rect { public int left, top, right, bottom; }
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out Rect r);
    [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr h, IntPtr dc, uint flags);
}
'@
$captures = New-Item -ItemType Directory -Force -Path captures
foreach ($page in 'punctuation','mode','choosing','words','corrections') {
    $app = Start-Process -FilePath "$PWD/stage/zhuyintype.exe" -WorkingDirectory "$PWD/stage" -ArgumentList @(
        '--no-broker', '--page', $page, '--theme', 'light', '--settings-file', "temporary-$page.json"
    ) -PassThru
    try {
        $limit = [DateTime]::UtcNow.AddSeconds(40)
        do {
            Start-Sleep -Milliseconds 250
            $app.Refresh()
            if ($app.HasExited) { throw "$page exited with code $($app.ExitCode)" }
        } until ($app.MainWindowHandle -ne 0 -or [DateTime]::UtcNow -gt $limit)
        Start-Sleep -Seconds 2
        $app.Refresh()
        $h = $app.MainWindowHandle
        $rect = [NativeWindow+Rect]::new()
        if (!$app.Responding -or ![NativeWindow]::GetWindowRect($h,[ref]$rect)) { throw "$page did not open" }
        $w = $rect.right - $rect.left
        $height = $rect.bottom - $rect.top
        if ($w -lt 400 -or $height -lt 300) { throw "$page window too small" }
        $image = [Drawing.Bitmap]::new($w,$height)
        try {
            $g = [Drawing.Graphics]::FromImage($image)
            $dc = $g.GetHdc()
            try { $printed = [NativeWindow]::PrintWindow($h,$dc,2) }
            finally { $g.ReleaseHdc($dc); $g.Dispose() }
            if (!$printed) { throw "Could not capture $page" }
            $image.Save((Join-Path $captures.FullName "$page.png"),[Drawing.Imaging.ImageFormat]::Png)
            Write-Output "$page opened at $w x $height"
        } finally { $image.Dispose() }
    } finally {
        if (!$app.HasExited) { $app.Kill(); $app.WaitForExit() }
        $app.Dispose()
    }
}
