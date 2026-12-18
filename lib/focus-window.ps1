param([string]$TitleSuffix = 'DeepSeek')

$ErrorActionPreference = 'Stop'

$baseDir = if ($env:DSH_HOME -and $env:DSH_HOME.Trim().Length -gt 0) { $env:DSH_HOME.Trim() } else { Join-Path $env:USERPROFILE '.dsh' }
$logDir = Join-Path $baseDir 'dsh-taskcompletednotification-plugin'
$logPath = Join-Path $logDir 'focus.log'

function Write-Log([string]$text) {
  try {
    if (-not (Test-Path -LiteralPath $logDir)) { New-Item -ItemType Directory -Path $logDir -Force | Out-Null }
    $info = $null
    try { $info = Get-Item -LiteralPath $logPath -ErrorAction SilentlyContinue } catch { }
    if ($info -and $info.Length -gt 65536) {
      try { Move-Item -LiteralPath $logPath -Destination ($logPath + '.1') -Force } catch { }
    }
    Add-Content -LiteralPath $logPath -Encoding UTF8 -Value ((Get-Date).ToString('HH:mm:ss.fff') + ' ' + $text)
  } catch { }
}

Add-Type @'
using System;
using System.Text;
using System.Runtime.InteropServices;
public class DshWinNotifyFocusNative {
  public delegate bool EnumProc(IntPtr hWnd, IntPtr lParam);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr extra);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowText(IntPtr hWnd, StringBuilder sb, int max);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowTextLength(IntPtr hWnd);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
  [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hWnd);
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern bool AttachThreadInput(uint a, uint b, bool attach);
  [DllImport("kernel32.dll")] public static extern uint GetCurrentThreadId();
  [DllImport("user32.dll")] public static extern IntPtr SetFocus(IntPtr hWnd);
  [DllImport("user32.dll")] public static extern bool BringWindowToTop(IntPtr hWnd);
  [DllImport("user32.dll")] public static extern bool SetActiveWindow(IntPtr hWnd);
  [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
}
'@

$VK_MENU = 0x12
$KEYEVENTF_KEYUP = 0x0002
$attached = $false
$altDown = $false
$myThread = 0
$fgThread = 0
$exitCode = 4

try {
  $script:found = New-Object System.Collections.ArrayList
  $cb = [DshWinNotifyFocusNative+EnumProc]{
    param([IntPtr]$h, [IntPtr]$l)
    try {
      if ([DshWinNotifyFocusNative]::IsWindowVisible($h)) {
        $len = [DshWinNotifyFocusNative]::GetWindowTextLength($h)
        if ($len -gt 0) {
          $sb = New-Object System.Text.StringBuilder ($len + 1)
          [void][DshWinNotifyFocusNative]::GetWindowText($h, $sb, $sb.Capacity)
          $title = $sb.ToString()
          if ($title -like "*$TitleSuffix*") {
            $procId = [uint32]0
            [void][DshWinNotifyFocusNative]::GetWindowThreadProcessId($h, [ref]$procId)
            $pname = ''
            try { $p = Get-Process -Id $procId -ErrorAction SilentlyContinue; if ($p) { $pname = $p.ProcessName } } catch { }
            [void]$script:found.Add([pscustomobject]@{ Hwnd = $h; Pid = $procId; Name = $pname; Title = $title })
          }
        }
      }
    } catch { }
    return $true
  }
  [void][DshWinNotifyFocusNative]::EnumWindows($cb, [IntPtr]::Zero)

  $candidates = @($script:found)
  if ($candidates.Count -eq 0) {
    Write-Log 'no-window'
    $exitCode = 3
  } else {
    $fg = [DshWinNotifyFocusNative]::GetForegroundWindow()
    $fgPid = [uint32]0
    $fgThread = [DshWinNotifyFocusNative]::GetWindowThreadProcessId($fg, [ref]$fgPid)
    $target = $candidates | Where-Object { $_.Pid -eq $fgPid } | Select-Object -First 1
    if (-not $target) {
      $preferred = @($candidates | Where-Object { $_.Name -match 'DeepSeek|dsh' })
      if ($preferred.Count -gt 0) { $target = $preferred | Select-Object -First 1 }
      else { $target = $candidates | Select-Object -First 1 }
    }
    $h = $target.Hwnd
    $wasIconic = [DshWinNotifyFocusNative]::IsIconic($h)
    if ($wasIconic) { $null = [DshWinNotifyFocusNative]::ShowWindow($h, 9) }

    $myThread = [DshWinNotifyFocusNative]::GetCurrentThreadId()
    $steps = @()
    $ok = [DshWinNotifyFocusNative]::SetForegroundWindow($h)
    $steps += "SetForegroundWindow=$ok"

    if (-not $ok) {
      $attached = [DshWinNotifyFocusNative]::AttachThreadInput($myThread, $fgThread, $true)
      $steps += "AttachThreadInput=$attached"
      $null = [DshWinNotifyFocusNative]::BringWindowToTop($h)
      $ok = [DshWinNotifyFocusNative]::SetForegroundWindow($h)
      $steps += "SetForegroundWindow2=$ok"
      $null = [DshWinNotifyFocusNative]::SetActiveWindow($h)
      $null = [DshWinNotifyFocusNative]::SetFocus($h)
    }

    if (-not $ok) {
      [DshWinNotifyFocusNative]::keybd_event($VK_MENU, 0, 0, [UIntPtr]::Zero)
      $altDown = $true
      Start-Sleep -Milliseconds 40
      $ok = [DshWinNotifyFocusNative]::SetForegroundWindow($h)
      $steps += "alt+SetForegroundWindow=$ok"
      Start-Sleep -Milliseconds 40
    }

    if (-not $ok) {
      $null = [DshWinNotifyFocusNative]::ShowWindow($h, 6)
      Start-Sleep -Milliseconds 150
      $null = [DshWinNotifyFocusNative]::ShowWindow($h, 9)
      $steps += 'minimize+restore'
    }

    Start-Sleep -Milliseconds 250
    $nowFg = [DshWinNotifyFocusNative]::GetForegroundWindow()
    $nowPid = [uint32]0
    [void][DshWinNotifyFocusNative]::GetWindowThreadProcessId($nowFg, [ref]$nowPid)
    $isFg = ($nowFg -eq $h) -or ($nowPid -eq $target.Pid)
    $result = if ($isFg) { 'FOREGROUND' } else { 'not-foreground' }
    $exitCode = if ($isFg) { 0 } else { 4 }
    Write-Log ("targetPid=" + $target.Pid + " name=" + $target.Name + " candidates=" + $candidates.Count + " result=" + $result + " wasMinimized=$wasIconic fgPidNow=$nowPid title=[" + $target.Title + "] | " + ($steps -join ' '))
  }
} catch {
  Write-Log ("error: " + $_.Exception.Message)
  $exitCode = 5
} finally {
  if ($altDown) {
    try { [DshWinNotifyFocusNative]::keybd_event($VK_MENU, 0, $KEYEVENTF_KEYUP, [UIntPtr]::Zero) } catch { }
  }
  if ($attached) {
    try { [DshWinNotifyFocusNative]::AttachThreadInput($myThread, $fgThread, $false) } catch { }
  }
}
exit $exitCode
