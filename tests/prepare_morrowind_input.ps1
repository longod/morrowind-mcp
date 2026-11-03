$ErrorActionPreference = "Stop"

if (-not ("MorrowindMcpVerifiedInputCapture" -as [type])) {
    Add-Type @"
using System;
using System.Runtime.InteropServices;

public static class MorrowindMcpVerifiedInputCapture {
    [StructLayout(LayoutKind.Sequential)] public struct POINT { public int X; public int Y; }
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left; public int Top; public int Right; public int Bottom; }
    [DllImport("user32.dll")] public static extern bool GetClientRect(IntPtr hWnd, out RECT lpRect);
    [DllImport("user32.dll")] public static extern bool ClientToScreen(IntPtr hWnd, ref POINT lpPoint);
    [DllImport("user32.dll")] public static extern bool GetCursorPos(out POINT lpPoint);
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int X, int Y);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool ShowWindowAsync(IntPtr hWnd, int nCmdShow);
    [DllImport("user32.dll")] public static extern IntPtr WindowFromPoint(POINT point);
    [DllImport("user32.dll")] public static extern IntPtr GetAncestor(IntPtr hWnd, uint flags);
    [DllImport("user32.dll")] public static extern void mouse_event(uint flags, uint dx, uint dy, uint data, UIntPtr extraInfo);
}
"@
}

$activated = $false
$deadline = (Get-Date).AddSeconds(10)
do {
    $process = Get-Process -Name "Morrowind" -ErrorAction SilentlyContinue |
        Where-Object { $_.MainWindowHandle -ne 0 } |
        Select-Object -First 1
    if ($process) {
        try {
            if ([MorrowindMcpVerifiedInputCapture]::IsIconic($process.MainWindowHandle)) {
                [MorrowindMcpVerifiedInputCapture]::ShowWindowAsync($process.MainWindowHandle, 9) | Out-Null
            }
            (New-Object -ComObject WScript.Shell).AppActivate($process.Id) | Out-Null
            [MorrowindMcpVerifiedInputCapture]::SetForegroundWindow($process.MainWindowHandle) | Out-Null
            if ([MorrowindMcpVerifiedInputCapture]::GetForegroundWindow() -eq $process.MainWindowHandle) {
                Write-Host "[INFO] Verified Morrowind window is in foreground." -ForegroundColor Green
                $activated = $true
                break
            }
        }
        catch {
            Write-Host "[WARN] Failed to activate Morrowind window: $($_.Exception.Message)" -ForegroundColor Yellow
        }
    }
    Start-Sleep -Milliseconds 500
} while ((Get-Date) -lt $deadline)

if (-not $process) {
    Write-Host "[ERROR] No Morrowind window is available for the input-capture click." -ForegroundColor Red
    exit 1
}

if (-not $activated) {
    Write-Host "[WARN] Morrowind foreground activation could not be verified; continuing to send the input-capture click." -ForegroundColor Yellow
}

$clientRect = [MorrowindMcpVerifiedInputCapture+RECT]::new()
if (-not [MorrowindMcpVerifiedInputCapture]::GetClientRect($process.MainWindowHandle, [ref]$clientRect)) {
    Write-Host "[ERROR] Failed to get the Morrowind client rectangle." -ForegroundColor Red
    exit 1
}

$clientCenter = [MorrowindMcpVerifiedInputCapture+POINT]::new()
$clientCenter.X = [int](($clientRect.Right - $clientRect.Left) / 2)
$clientCenter.Y = [int](($clientRect.Bottom - $clientRect.Top) / 2)
if (-not [MorrowindMcpVerifiedInputCapture]::ClientToScreen($process.MainWindowHandle, [ref]$clientCenter)) {
    Write-Host "[ERROR] Failed to resolve Morrowind client coordinates." -ForegroundColor Red
    exit 1
}

$originalCursor = [MorrowindMcpVerifiedInputCapture+POINT]::new()
$restoreCursor = [MorrowindMcpVerifiedInputCapture]::GetCursorPos([ref]$originalCursor)
if (-not [MorrowindMcpVerifiedInputCapture]::SetCursorPos($clientCenter.X, $clientCenter.Y)) {
    Write-Host "[ERROR] Failed to move the cursor to the Morrowind client area." -ForegroundColor Red
    exit 1
}

if ([MorrowindMcpVerifiedInputCapture]::GetForegroundWindow() -ne $process.MainWindowHandle -or
    [MorrowindMcpVerifiedInputCapture]::GetAncestor([MorrowindMcpVerifiedInputCapture]::WindowFromPoint($clientCenter), 2) -ne $process.MainWindowHandle) {
    Write-Host "[WARN] Foreground ownership or an uncovered client center could not be verified; sending the input-capture click anyway." -ForegroundColor Yellow
}

[MorrowindMcpVerifiedInputCapture]::mouse_event(2, 0, 0, 0, [UIntPtr]::Zero)
[MorrowindMcpVerifiedInputCapture]::mouse_event(4, 0, 0, 0, [UIntPtr]::Zero)
if ($restoreCursor) {
    [MorrowindMcpVerifiedInputCapture]::SetCursorPos($originalCursor.X, $originalCursor.Y) | Out-Null
}

if ([MorrowindMcpVerifiedInputCapture]::GetForegroundWindow() -ne $process.MainWindowHandle) {
    Write-Host "[WARN] Morrowind foreground could not be verified after the input-capture click; continuing the tests." -ForegroundColor Yellow
}
else {
    Write-Host "[INFO] Verified Morrowind window is in foreground after the input-capture click." -ForegroundColor Green
}

Write-Host "[INFO] Sent client click to request Morrowind activation and input capture. Game-state assertions must verify input reception." -ForegroundColor Green
exit 0
