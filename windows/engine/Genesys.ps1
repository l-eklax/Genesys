# Genesys 3.4 — WPF-интерфейс на PowerShell, без Python и без компиляции
$ErrorActionPreference = 'Stop'
$Base = $PSScriptRoot
$Data = Join-Path $env:APPDATA 'Genesys'
[void][IO.Directory]::CreateDirectory($Data)
$Log = Join-Path $Data 'error.log'
function Log($m) { try { Add-Content -Path $Log -Value ("[{0}] {1}" -f (Get-Date), $m) } catch {} }

# ---------- права администратора ----------
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    # запасной путь: обычно запуск идёт через задачу планировщика (launch.vbs) и UAC не нужен
    try {
        $self = [Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
        if ($self -like '*\Genesys.exe') {
            $sp = @{ FilePath = $self; Verb = 'RunAs' }
            if ($args.Count) { $sp.ArgumentList = ($args -join ' ') }
            Start-Process @sp
        } else {
            $a = "-NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$PSCommandPath`" " + ($args -join ' ')
            Start-Process powershell.exe -ArgumentList $a -Verb RunAs -WindowStyle Hidden
        }
    } catch {}
    exit
}

# ---------- задачи планировщика ----------
# GenesysRun  — запуск по требованию с повышенными правами (ярлыки запускают её, UAC не появляется)
# Genesys     — автозапуск при входе в Windows
$RunTask = 'GenesysRun'
$Me = "$env:USERDOMAIN\$env:USERNAME"
function New-TaskSettings {
    New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances Parallel
}
# Собрать Genesys.exe (маленький хост на C#), чтобы в диспетчере задач было имя Genesys, а не PowerShell.
# Нужен csc.exe из .NET Framework 4 (есть в Windows 10/11). Если не вышло — всё работает через PowerShell, как раньше.
function Build-Host {
    try {
        $csc = Join-Path ([Runtime.InteropServices.RuntimeEnvironment]::GetRuntimeDirectory()) 'csc.exe'
        $src = Join-Path $Base 'host\Genesys.cs'
        $out = Join-Path $Base 'Genesys.exe'
        if (-not ((Test-Path $csc) -and (Test-Path $src))) { return }
        if ((Test-Path $out) -and ((Get-Item $out).LastWriteTime -gt (Get-Item $src).LastWriteTime)) { return }
        $sma = [PSObject].Assembly.Location
        $ca = @('/nologo', '/target:winexe', '/optimize+', "/out:`"$out`"", "/win32icon:`"$Base\genesys.ico`"",
                "/win32manifest:`"$Base\host\Genesys.manifest`"", "/reference:`"$sma`"", "`"$src`"") -join ' '
        $psi = New-Object Diagnostics.ProcessStartInfo
        $psi.FileName = $csc; $psi.Arguments = $ca; $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true; $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
        $p = [Diagnostics.Process]::Start($psi)
        $o = $p.StandardOutput.ReadToEnd() + $p.StandardError.ReadToEnd()
        [void]$p.WaitForExit(120000)
        if ($p.ExitCode -ne 0) { Log ("csc: " + $o); Remove-Item $out -Force -ErrorAction SilentlyContinue }
    } catch { Log $_ }
}
# что запускать из планировщика: Genesys.exe (если собран) или wscript + vbs
function Get-Launch($extra) {
    $exe = Join-Path $Base 'Genesys.exe'
    if (Test-Path $exe) { return @{ Exe = $exe; Arg = $extra } }
    return @{ Exe = 'wscript.exe'; Arg = ("`"$Base\launch.vbs`" --direct " + $extra).Trim() }
}
function Test-SchTask($name) {
    try {
        $psi = New-Object Diagnostics.ProcessStartInfo -ArgumentList 'schtasks.exe', ('/Query /TN "' + $name + '"')
        $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
        $p = [Diagnostics.Process]::Start($psi)
        [void]$p.WaitForExit(5000)
        return ($p.ExitCode -eq 0)
    } catch { return $false }
}
function Ensure-RunTask {
    try {
        $l = Get-Launch ''
        $arg = "$($l.Arg)"
        # быстрая проверка без загрузки тяжёлого модуля ScheduledTasks
        $psi = New-Object Diagnostics.ProcessStartInfo -ArgumentList 'schtasks.exe', ('/Query /TN "' + $RunTask + '" /XML')
        $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true; $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
        $p = [Diagnostics.Process]::Start($psi)
        $xml = $p.StandardOutput.ReadToEnd()
        [void]$p.WaitForExit(5000)
        if ($p.ExitCode -eq 0 -and $xml -and $xml.Contains($l.Exe) -and $xml.Contains('HighestAvailable') -and ($xml -like "*$env:USERNAME*")) {
            if (-not $arg -or $xml.Contains($arg)) { return }
        }
        if ($arg) { $act = New-ScheduledTaskAction -Execute $l.Exe -Argument $arg } else { $act = New-ScheduledTaskAction -Execute $l.Exe }
        $prn = New-ScheduledTaskPrincipal -UserId $Me -RunLevel Highest -LogonType Interactive
        Register-ScheduledTask -TaskName $RunTask -Action $act -Principal $prn -Settings (New-TaskSettings) -Force | Out-Null
    } catch { Log $_ }
}
function Get-AutoStart { Test-SchTask 'Genesys' }
function Set-AutoStart($on) {
    try {
        if ($on) {
            $l = Get-Launch '--auto'
            $act = New-ScheduledTaskAction -Execute $l.Exe -Argument $l.Arg
            $trg = New-ScheduledTaskTrigger -AtLogOn -User $Me
            $prn = New-ScheduledTaskPrincipal -UserId $Me -RunLevel Highest -LogonType Interactive
            Register-ScheduledTask -TaskName 'Genesys' -Action $act -Trigger $trg -Principal $prn -Settings (New-TaskSettings) -Force | Out-Null
        } else {
            Unregister-ScheduledTask -TaskName 'Genesys' -Confirm:$false -ErrorAction SilentlyContinue
        }
    } catch { Log $_ }
}
# вызывается установщиком: создать задачи и выйти (без окна)
if ($args -contains '--setup-tasks') {
    Build-Host
    Ensure-RunTask
    if ($args -contains '--autostart') { Set-AutoStart $true }
    exit
}

try {
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms, System.Drawing

# 20 кадров/с для всех анимаций — для мерцания звёзд хватает, нагрузка на видеокарту втрое меньше, чем на 60
$Fps = 20
try { $c0 = Get-Content (Join-Path $Data 'config.json') -Raw -Encoding UTF8 | ConvertFrom-Json; if (@(15, 20, 30, 60) -contains [int]$c0.fps) { $Fps = [int]$c0.fps } } catch {}
try { [Windows.Media.Animation.Timeline]::DesiredFrameRateProperty.OverrideMetadata([Windows.Media.Animation.Timeline], (New-Object Windows.PropertyMetadata ([object][int]$Fps))) } catch { Log $_ }
# единый C#-блок (1 запуск csc.exe: WinAPI, HotKey, проверка перекрытия окна и тёмный трей)
try {
    Add-Type -IgnoreWarnings -ReferencedAssemblies System.Windows.Forms, System.Drawing -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Runtime.InteropServices;
using System.Windows.Forms;

namespace Genesys {
    public static class Native {
        [DllImport("shell32.dll")] public static extern int SetCurrentProcessExplicitAppUserModelID([MarshalAs(UnmanagedType.LPWStr)] string id);
        [DllImport("psapi.dll")] public static extern bool EmptyWorkingSet(IntPtr h);
    }
    public static class Hot {
        [DllImport("user32.dll")] public static extern bool RegisterHotKey(IntPtr h, int id, uint mod, uint vk);
        [DllImport("user32.dll")] public static extern bool UnregisterHotKey(IntPtr h, int id);
    }
    public static class WinState {
        [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
        [DllImport("user32.dll")] static extern IntPtr GetWindow(IntPtr h, uint cmd);
        [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
        [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);
        [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out RECT r);
        [DllImport("user32.dll")] static extern int GetWindowLong(IntPtr h, int idx);
        [DllImport("dwmapi.dll")] static extern int DwmGetWindowAttribute(IntPtr h, int attr, out int val, int sz);

        // Проверяет, перекрыто ли окно другими видимыми окнами сверху по Z-order
        public static bool IsOccluded(IntPtr hwnd) {
            if (hwnd == IntPtr.Zero || !IsWindowVisible(hwnd) || IsIconic(hwnd)) return true;
            RECT me;
            if (!GetWindowRect(hwnd, out me)) return false;
            int w = me.Right - me.Left, h = me.Bottom - me.Top;
            if (w <= 40 || h <= 40) return true;
            // внутренний прямоугольник (без прозрачной тени 18px)
            int x0 = me.Left + 24, y0 = me.Top + 24, x1 = me.Right - 24, y1 = me.Bottom - 24;
            if (x1 <= x0 || y1 <= y0) return false;

            var blockers = new List<RECT>();
            IntPtr cur = GetWindow(hwnd, 3); // GW_HWNDPREV (окна выше нас)
            int guard = 0;
            while (cur != IntPtr.Zero && guard++ < 256) {
                if (IsWindowVisible(cur) && !IsIconic(cur)) {
                    int ex = GetWindowLong(cur, -20);
                    if ((ex & 0x20) == 0) { // не WS_EX_TRANSPARENT (клик-сквозь)
                        int cloaked = 0;
                        try { DwmGetWindowAttribute(cur, 14, out cloaked, 4); } catch {}
                        if (cloaked == 0) {
                            RECT r;
                            if (GetWindowRect(cur, out r) && (r.Right - r.Left) > 40 && (r.Bottom - r.Top) > 40) {
                                if (r.Left < x1 && r.Right > x0 && r.Top < y1 && r.Bottom > y0) {
                                    // быстрое полное перекрытие одним окном
                                    if (r.Left <= x0 && r.Top <= y0 && r.Right >= x1 && r.Bottom >= y1) return true;
                                    blockers.Add(r);
                                }
                            }
                        }
                    }
                }
                cur = GetWindow(cur, 3);
            }
            if (blockers.Count == 0) return false;
            // сетка 5x5: если >= 85% точек перекрыто, считаем окно закрытым
            int hit = 0;
            for (int ix = 0; ix < 5; ix++) {
                int px = x0 + (x1 - x0) * (ix * 2 + 1) / 10;
                for (int iy = 0; iy < 5; iy++) {
                    int py = y0 + (y1 - y0) * (iy * 2 + 1) / 10;
                    for (int k = 0; k < blockers.Count; k++) {
                        RECT b = blockers[k];
                        if (px >= b.Left && px <= b.Right && py >= b.Top && py <= b.Bottom) { hit++; break; }
                    }
                }
            }
            return hit >= 21;
        }
    }
    public class DarkTrayTable : ProfessionalColorTable {
        Color _bg, _hov, _bd, _acc;
        public DarkTrayTable(Color bg, Color hov, Color bd, Color acc) { _bg = bg; _hov = hov; _bd = bd; _acc = acc; }
        public override Color ToolStripDropDownBackground { get { return _bg; } }
        public override Color ImageMarginGradientBegin { get { return _bg; } }
        public override Color ImageMarginGradientMiddle { get { return _bg; } }
        public override Color ImageMarginGradientEnd { get { return _bg; } }
        public override Color MenuBorder { get { return _bd; } }
        public override Color MenuItemBorder { get { return _acc; } }
        public override Color MenuItemSelected { get { return _hov; } }
        public override Color MenuItemSelectedGradientBegin { get { return _hov; } }
        public override Color MenuItemSelectedGradientEnd { get { return _hov; } }
        public override Color SeparatorDark { get { return _bd; } }
        public override Color SeparatorLight { get { return _bg; } }
        public override Color CheckBackground { get { return _hov; } }
        public override Color CheckSelectedBackground { get { return _hov; } }
    }
    public class DarkTrayRenderer : ToolStripProfessionalRenderer {
        Color _bg, _hov, _bd, _acc, _fg;
        public DarkTrayRenderer(string accHex, string hovHex, string bdHex)
            : base(new DarkTrayTable(
                ColorTranslator.FromHtml("#0D111A"),
                ColorTranslator.FromHtml(hovHex),
                ColorTranslator.FromHtml(bdHex),
                ColorTranslator.FromHtml(accHex))) {
            _bg = ColorTranslator.FromHtml("#0D111A");
            _hov = ColorTranslator.FromHtml(hovHex);
            _bd = ColorTranslator.FromHtml(bdHex);
            _acc = ColorTranslator.FromHtml(accHex);
            _fg = ColorTranslator.FromHtml("#F4F4F5");
            this.RoundedEdges = false;
        }
        protected override void OnRenderToolStripBackground(ToolStripRenderEventArgs e) {
            using (var br = new SolidBrush(_bg)) e.Graphics.FillRectangle(br, e.AffectedBounds);
        }
        protected override void OnRenderToolStripBorder(ToolStripRenderEventArgs e) {
            var r = new Rectangle(0, 0, e.AffectedBounds.Width - 1, e.AffectedBounds.Height - 1);
            using (var p = new Pen(_bd, 1)) e.Graphics.DrawRectangle(p, r);
        }
        protected override void OnRenderMenuItemBackground(ToolStripItemRenderEventArgs e) {
            var r = new Rectangle(4, 1, e.Item.Width - 8, e.Item.Height - 2);
            if (e.Item.Selected) {
                using (var br = new SolidBrush(_hov)) e.Graphics.FillRectangle(br, r);
                using (var p = new Pen(Color.FromArgb(140, _acc), 1)) e.Graphics.DrawRectangle(p, r);
            } else {
                using (var br = new SolidBrush(_bg)) e.Graphics.FillRectangle(br, new Rectangle(0, 0, e.Item.Width, e.Item.Height));
            }
        }
        protected override void OnRenderItemText(ToolStripItemTextRenderEventArgs e) {
            e.TextColor = e.Item.Enabled ? _fg : ColorTranslator.FromHtml("#6B7280");
            base.OnRenderItemText(e);
        }
        protected override void OnRenderArrow(ToolStripArrowRenderEventArgs e) {
            e.ArrowColor = _acc;
            base.OnRenderArrow(e);
        }
        protected override void OnRenderItemCheck(ToolStripItemImageRenderEventArgs e) {
            e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
            var r = new Rectangle(e.ImageRectangle.Left + 4, e.ImageRectangle.Top + 4, 8, 8);
            using (var br = new SolidBrush(_acc)) e.Graphics.FillEllipse(br, r);
        }
        protected override void OnRenderSeparator(ToolStripSeparatorRenderEventArgs e) {
            int y = e.Item.Height / 2;
            using (var p = new Pen(_bd, 1)) e.Graphics.DrawLine(p, 10, y, e.Item.Width - 10, y);
        }
    }
}
'@
    [void][Genesys.Native]::SetCurrentProcessExplicitAppUserModelID('Genesys.App')
} catch { Log $_ }
function Trim-Memory {
    try { [GC]::Collect(); [GC]::WaitForPendingFinalizers(); [GC]::Collect(); [void][Genesys.Native]::EmptyWorkingSet([Diagnostics.Process]::GetCurrentProcess().Handle) } catch {}
}
# дёшево проверить, запущен ли процесс (Get-Process заметно тяжелее)
function Test-Proc($name) {
    $a = [Diagnostics.Process]::GetProcessesByName($name)
    $r = $a.Length -gt 0
    foreach ($p in $a) { $p.Dispose() }
    $r
}

$Auto = $args -contains '--auto'
$ZapDir = Join-Path $Base 'zapret'
$Bin = Join-Path $ZapDir 'bin'
$Winws = Join-Path $Bin 'winws2.exe'
$WsName = 'winws2'
$Lists = Join-Path $Data 'lists'
$Tg = Join-Path $Base 'proxy\TgWsProxy.exe'
$Ico = Join-Path $Base 'genesys.ico'
$CfgPath = Join-Path $Data 'config.json'
$Version = '1.0 (v9g1)'

# ---------- один экземпляр ----------
$created = $false
$mutex = New-Object System.Threading.Mutex($true, 'Genesys_single', [ref]$created)
if (-not $created) {
    # программа уже запущена (возможно, в трее) — просим её показать окно
    if (-not $Auto) { try { $e2 = New-Object Threading.EventWaitHandle($false, [Threading.EventResetMode]::AutoReset, 'Genesys_show'); [void]$e2.Set() } catch {} }
    exit
}
$script:ShowEvt = New-Object Threading.EventWaitHandle($false, [Threading.EventResetMode]::AutoReset, 'Genesys_show')

# ---------- конфиг ----------
function New-Cfg { @{ last = 'general (ALT7)'; tg_autostart = $false; game_filter = $true; game_mode = 'all'; yt_ws = 'ws-disorder'; scene = 'space'; lang = 'auto'; ipset = 'any'; auto_connect = $false; keep_driver = $true; stars = $true; close_to_tray = $true; accent = 'blue'; bg = 'night'; win_opacity = 100; card_style = 'glass'; win_border = 'normal'; bg_bright = 'normal'; parallax = $true; pause_occluded = $true; star_count = 'high'; sats = $true; shoot = $true; neb = 'normal'; orbit = $true; fps = 20; page_anim = $true; auto_heal = $false; heal_min = 15; notify = $true; off_timer = 0; hotkey = $true; topmost = $false; sessions = 0; total_sec = 0; scan_last = @(); scan_date = '' } }
$script:Cfg = New-Cfg
function Load-Cfg {
    if (Test-Path $CfgPath) {
        try {
            $j = Get-Content $CfgPath -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($p in $j.PSObject.Properties) { $script:Cfg[$p.Name] = $p.Value }
        } catch {}
    }
    if ($j -and -not $j.PSObject.Properties['game_mode']) { $script:Cfg.game_mode = $(if ($script:Cfg.game_filter) { 'all' } else { 'off' }) }
    if (@('off', 'all', 'tcp', 'udp') -notcontains "$($script:Cfg.game_mode)") { $script:Cfg.game_mode = 'all' }
    if (@('disabled', 'ws-fake', 'ws-disorder', 'ws-disorder2') -notcontains "$($script:Cfg.yt_ws)") { $script:Cfg.yt_ws = 'ws-disorder' }
    if ("$($script:Cfg.last)".EndsWith('.bat')) { $script:Cfg.last = $script:Cfg.last.Substring(0, $script:Cfg.last.Length - 4) }
}
function Save-Cfg {
    try { [IO.File]::WriteAllText($CfgPath, ($script:Cfg | ConvertTo-Json), (New-Object Text.UTF8Encoding $false)) } catch { Log $_ }
}
Load-Cfg
$flag = Join-Path $Base 'autostart.flag'
if (Test-Path $flag) { Set-AutoStart $true; Remove-Item $flag -Force -ErrorAction SilentlyContinue }

# ---------- профили ----------
function Label($k) {
    $l = $k.Substring(7).Trim(' ()'.ToCharArray())
    if ($l -eq '') { 'Default' } else { $l }
}
$script:Strats = Get-Content (Join-Path $ZapDir 'strategies.json') -Raw -Encoding UTF8 | ConvertFrom-Json
$Keys = @($script:Strats.PSObject.Properties.Name | Sort-Object {
    if ($_ -eq 'general') { '0' } else { '1' + [regex]::Replace((Label $_).ToLower(), '\d+', { param($m) $m.Value.PadLeft(6, '0') }) }
})
$LabelToKey = @{}
foreach ($k in $Keys) { $LabelToKey[(Label $k)] = $k }
if ($Keys -notcontains $script:Cfg.last) { $script:Cfg.last = $Keys[0] }
$script:Cur = $script:Cfg.last

# ---------- списки и запуск ----------
function Write-Text($path, $text) { [IO.File]::WriteAllText($path, $text, (New-Object Text.UTF8Encoding $false)) }
function Sync-Lists {
    [void][IO.Directory]::CreateDirectory($Lists)
    foreach ($f in 'list-general.txt', 'list-google.txt', 'list-exclude.txt', 'ipset-exclude.txt') {
        Copy-Item (Join-Path $ZapDir "lists\$f") (Join-Path $Lists $f) -Force
    }
    $u = @{ 'ipset-exclude-user.txt' = "203.0.113.113/32`n"; 'list-general-user.txt' = "# Never leave this file empty`ndomain.example.abc`n"; 'list-exclude-user.txt' = "domain.example.abc`n" }
    foreach ($n in $u.Keys) { $p = Join-Path $Lists $n; if (-not (Test-Path $p)) { Write-Text $p $u[$n] } }
    $ip = Join-Path $Lists 'ipset-all.txt'
    $loaded = Join-Path $ZapDir 'lists\ipset-loaded.txt'
    switch ($script:Cfg.ipset) {
        'loaded' { if (Test-Path $loaded) { Copy-Item $loaded $ip -Force } else { Write-Text $ip "203.0.113.113/32`n" } }
        'none'   { Write-Text $ip "203.0.113.113/32`n" }
        default  { Write-Text $ip '' }
    }
}
function Q($s) { if ($s -match '[\s"]') { '"' + ($s -replace '"', '\"') + '"' } else { $s } }

$script:Wanted = $false; $script:Err = ''; $script:Proc = $null; $script:Since = $null; $script:TgGrace = [DateTime]::MinValue

function Get-GamePorts {
    $r = '1024-65535'
    switch ("$($script:Cfg.game_mode)") {
        'all' { @($r, $r) }
        'tcp' { @($r, '12') }
        'udp' { @('12', $r) }
        default { @('12', '12') }
    }
}
# YouTube WS (как в service.bat zapret 2.x): набор опций и профиль googlevideo по режиму
function Get-YtWs {
    $mode = "$($script:Cfg.yt_ws)"
    $act = $null; $extra = $null
    switch ($mode) {
        'ws-fake'      { $act = @('--lua-desync=fake:blob=gz:tcp_seq=-10000:tcp_ack=-66000:ip_id=zero:repeats=5', '--lua-desync=multidisorder:pos=1,midsld:ip_id=zero'); $extra = '--blob=gz:0x00000000' }
        'ws-disorder'  { $act = @('--lua-desync=multidisorder:pos=1,midsld-1:ip_id=zero') }
        'ws-disorder2' { $act = @('--lua-desync=multidisorder:pos=1,sld+2,midsld+2,endhost-3:ip_id=zero') }
    }
    if (-not $act) { return @{ Options = @(); Profile = @() } }
    $o = @('--wf-tcp-empty=1', '--ipcache-hostname=1', '--lua-init=@..\lua\wssize-compensate.lua', '--lua-init=@..\lua\wssize-retry.lua')
    if ($extra) { $o += $extra }
    $pr = @('--name=GooglevideoWS', '--filter-tcp=443', '--hostlist-domains=googlevideo.com', '--payload=all', '--in-range=-s1', '--lua-desync=wssize_first_retry', '--lua-desync=wssize_compensate', '--in-range=x', '--lua-desync=wssize:wsize=1:scale=1', '--payload=tls_client_hello') + $act + @('--new')
    @{ Options = $o; Profile = $pr }
}
function Get-AntiCheat {
    foreach ($n in @('EasyAntiCheat_EOS', 'EasyAntiCheat', 'FortniteClient-Win64-Shipping', 'BEService', 'vgc')) {
        if (Test-Proc $n) { return $n }
    }
    $null
}
function Unload-WinDivert {
    try { Start-Process cmd.exe -ArgumentList '/c sc stop WinDivert & sc delete WinDivert' -WindowStyle Hidden } catch {}
}
function Start-Zapret([switch]$NoSync) {
    $p = $script:Strats.PSObject.Properties[$script:Cur]
    if (-not $p -or -not (Test-Path $Winws) -or -not (Test-Path (Join-Path $ZapDir 'lua\zapret-lib.lua'))) { $script:Err = 'Не найдены файлы zapret'; return }
    Stop-Process -Name $WsName -Force -ErrorAction SilentlyContinue
    if (-not $NoSync) { Sync-Lists }
    $gp = Get-GamePorts
    $yt = Get-YtWs
    $parts = foreach ($t in $p.Value) {
        if ($t -eq '%YoutubeWSOptions%') { foreach ($x in $yt.Options) { Q $x }; continue }
        if ($t -eq '%YoutubeWSProfile%') { foreach ($x in $yt.Profile) { Q $x }; continue }
        Q ($t.Replace('%BIN%', "$Bin\").Replace('%LISTS%', "$Lists\").Replace('%LUA%', '..\lua\').Replace('%GameFilterTCP%', $gp[0]).Replace('%GameFilterUDP%', $gp[1]).Replace('%GameFilter%', $gp[0]))
    }
    $psi = New-Object Diagnostics.ProcessStartInfo
    $psi.FileName = $Winws
    $psi.Arguments = ($parts -join ' ')
    $psi.WorkingDirectory = $Bin
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $script:Err = ''
    try { $script:Proc = [Diagnostics.Process]::Start($psi); $script:Wanted = $true; $script:Since = Get-Date }
    catch {
        $ac = Get-AntiCheat
        if ($ac) { $script:Err = 'Античит (' + $ac + ') блокирует запуск. Закройте игру и включите снова' }
        else { $script:Err = 'Проверьте антивирус' }
        Log $_
    }
}
function Stop-Zapret([switch]$FullUnload) {
    $script:Wanted = $false; $script:Err = ''; $script:Since = $null
    Stop-Process -Name $WsName -Force -ErrorAction SilentlyContinue
    # В режиме совместимости с EAC/античитами не удаляем службу WinDivert при паузе/смене стратегии,
    # чтобы античит не заблокировал повторную загрузку драйвера при включении обратно
    $keep = [bool]$script:Cfg.keep_driver -or [bool](Get-AntiCheat)
    if ($FullUnload -and -not (Get-AntiCheat)) { Unload-WinDivert }
    elseif (-not $keep) { Unload-WinDivert }
}
function Restart-Zapret { if ($script:Wanted -or (Test-Proc $WsName)) { Start-Zapret } }
function Set-Tg($on) {
    $script:TgGrace = (Get-Date).AddSeconds(4)
    if ($on) {
        if (-not (Test-Path $TgCfgPath)) { Write-TgCfg (Read-TgCfg) }
        if ((Test-Path $Tg) -and -not (Test-Proc TgWsProxy)) { Start-Process $Tg -WorkingDirectory (Split-Path $Tg) }
    } else { Stop-Process -Name TgWsProxy -Force -ErrorAction SilentlyContinue }
}

# ---------- интерфейс ----------
$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Genesys" Width="540" Height="820" WindowStyle="None" AllowsTransparency="True"
        Background="Transparent" ResizeMode="NoResize" WindowStartupLocation="CenterScreen"
        FontFamily="Segoe UI Variable Display, Segoe UI" UseLayoutRounding="True" SnapsToDevicePixels="True">
  <Window.Resources>
    <SolidColorBrush x:Key="CardBg" Color="#B3101015"/>
    <SolidColorBrush x:Key="CardBd" Color="#1FFFFFFF"/>
    <Style x:Key="Card" TargetType="Border">
      <Setter Property="Background" Value="{DynamicResource CardBg}"/><Setter Property="BorderBrush" Value="{DynamicResource CardBd}"/><Setter Property="BorderThickness" Value="1"/>
      <Setter Property="CornerRadius" Value="16"/><Setter Property="Height" Value="58"/>
    </Style>
    <Style x:Key="IconBox" TargetType="Border">
      <Setter Property="Width" Value="34"/><Setter Property="Height" Value="34"/><Setter Property="CornerRadius" Value="10"/>
      <Setter Property="Background" Value="#12243D"/><Setter Property="HorizontalAlignment" Value="Left"/>
      <Setter Property="VerticalAlignment" Value="Center"/><Setter Property="Margin" Value="12,0,0,0"/>
    </Style>
    <Style x:Key="IconGlyph" TargetType="TextBlock">
      <Setter Property="FontFamily" Value="Segoe MDL2 Assets"/><Setter Property="FontSize" Value="15"/><Setter Property="Foreground" Value="#4DA3FF"/>
      <Setter Property="HorizontalAlignment" Value="Center"/><Setter Property="VerticalAlignment" Value="Center"/>
    </Style>
    <Style x:Key="RowTitle" TargetType="TextBlock">
      <Setter Property="Foreground" Value="#F4F4F5"/><Setter Property="FontSize" Value="13.5"/><Setter Property="FontWeight" Value="Medium"/>
    </Style>
    <Style x:Key="RowSub" TargetType="TextBlock">
      <Setter Property="Foreground" Value="#6B6B76"/><Setter Property="FontSize" Value="11.5"/><Setter Property="Margin" Value="0,2,0,0"/>
    </Style>
    <Style x:Key="Sec" TargetType="TextBlock">
      <Setter Property="Foreground" Value="#5E6B7C"/><Setter Property="FontSize" Value="11"/><Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Margin" Value="6,20,0,2"/>
    </Style>
    <Style x:Key="Chrome" TargetType="Button">
      <Setter Property="Width" Value="32"/><Setter Property="Height" Value="32"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Foreground" Value="#E8F0FF"/>
      <Setter Property="Template"><Setter.Value>
        <ControlTemplate TargetType="Button">
          <Border x:Name="Bd" CornerRadius="16" Background="Transparent">
            <TextBlock Text="{TemplateBinding Content}" FontFamily="Segoe MDL2 Assets" FontSize="12"
                       Foreground="{TemplateBinding Foreground}" HorizontalAlignment="Center" VerticalAlignment="Center"/>
          </Border>
          <ControlTemplate.Triggers>
            <Trigger Property="IsMouseOver" Value="True">
              <Setter TargetName="Bd" Property="Background" Value="#22FFFFFF"/><Setter Property="Foreground" Value="#FFFFFF"/>
            </Trigger>
          </ControlTemplate.Triggers>
        </ControlTemplate>
      </Setter.Value></Setter>
    </Style>
    <Style x:Key="Flat" TargetType="Button">
      <Setter Property="Height" Value="52"/><Setter Property="Cursor" Value="Hand"/><Setter Property="Foreground" Value="#F4F4F5"/>
      <Setter Property="FontSize" Value="13.5"/>
      <Setter Property="Template"><Setter.Value>
        <ControlTemplate TargetType="Button">
          <Border x:Name="Bd" CornerRadius="16" Background="{DynamicResource CardBg}" BorderBrush="{DynamicResource CardBd}" BorderThickness="1">
            <ContentPresenter VerticalAlignment="Center" HorizontalAlignment="Left" Margin="14,0,0,0"/>
          </Border>
          <ControlTemplate.Triggers>
            <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Bd" Property="Background" Value="#CC1A1A22"/></Trigger>
          </ControlTemplate.Triggers>
        </ControlTemplate>
      </Setter.Value></Setter>
    </Style>
    <Style x:Key="Pill" TargetType="Button">
      <Setter Property="Height" Value="32"/><Setter Property="MinWidth" Value="96"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Foreground" Value="#06130D"/><Setter Property="FontSize" Value="12"/><Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Template"><Setter.Value>
        <ControlTemplate TargetType="Button">
          <Border x:Name="Bd" CornerRadius="10" Background="#4DA3FF" Padding="14,0">
            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
          </Border>
          <ControlTemplate.Triggers>
            <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Bd" Property="Background" Value="#6CB8FF"/></Trigger>
          </ControlTemplate.Triggers>
        </ControlTemplate>
      </Setter.Value></Setter>
    </Style>
    <Style x:Key="PillDim" TargetType="Button" BasedOn="{StaticResource Pill}">
      <Setter Property="Foreground" Value="#E6E6EA"/>
      <Setter Property="Template"><Setter.Value>
        <ControlTemplate TargetType="Button">
          <Border x:Name="Bd" CornerRadius="10" Background="#26262F" Padding="14,0">
            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
          </Border>
          <ControlTemplate.Triggers>
            <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Bd" Property="Background" Value="#33333E"/></Trigger>
          </ControlTemplate.Triggers>
        </ControlTemplate>
      </Setter.Value></Setter>
    </Style>
    <Style x:Key="Switch" TargetType="ToggleButton">
      <Setter Property="Width" Value="42"/><Setter Property="Height" Value="24"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value>
        <ControlTemplate TargetType="ToggleButton">
          <Grid Background="Transparent">
            <Border x:Name="Track" CornerRadius="12" Background="#2B2B33"/>
            <Ellipse x:Name="Thumb" Width="18" Height="18" Fill="White" HorizontalAlignment="Left" Margin="3,0,0,0"/>
          </Grid>
          <ControlTemplate.Triggers>
            <Trigger Property="IsChecked" Value="True">
              <Setter TargetName="Track" Property="Background" Value="#4DA3FF"/>
              <Setter TargetName="Thumb" Property="Margin" Value="21,0,0,0"/>
            </Trigger>
          </ControlTemplate.Triggers>
        </ControlTemplate>
      </Setter.Value></Setter>
    </Style>
    <Style x:Key="Field" TargetType="TextBox">
      <Setter Property="Height" Value="34"/><Setter Property="Foreground" Value="#F4F4F5"/><Setter Property="FontFamily" Value="Consolas"/>
      <Setter Property="FontSize" Value="13"/><Setter Property="CaretBrush" Value="#4DA3FF"/><Setter Property="SelectionBrush" Value="#554DA3FF"/>
      <Setter Property="VerticalContentAlignment" Value="Center"/><Setter Property="Padding" Value="10,0"/>
      <Setter Property="VerticalAlignment" Value="Center"/>
      <Setter Property="Template"><Setter.Value>
        <ControlTemplate TargetType="TextBox">
          <Border x:Name="Bd" CornerRadius="10" Background="#14161C" BorderBrush="#2A2F36" BorderThickness="1" Padding="{TemplateBinding Padding}">
            <ScrollViewer x:Name="PART_ContentHost" VerticalAlignment="{TemplateBinding VerticalContentAlignment}"/>
          </Border>
          <ControlTemplate.Triggers>
            <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="Bd" Property="BorderBrush" Value="#4DA3FF"/></Trigger>
            <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.45"/></Trigger>
          </ControlTemplate.Triggers>
        </ControlTemplate>
      </Setter.Value></Setter>
    </Style>
    <Style x:Key="Seg" TargetType="RadioButton">
      <Setter Property="Cursor" Value="Hand"/><Setter Property="Foreground" Value="#8A8A95"/><Setter Property="FontSize" Value="12"/>
      <Setter Property="Template"><Setter.Value>
        <ControlTemplate TargetType="RadioButton">
          <Border x:Name="Bd" CornerRadius="8" Padding="11,5" Background="Transparent">
            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
          </Border>
          <ControlTemplate.Triggers>
            <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Bd" Property="Background" Value="#26262C"/></Trigger>
            <Trigger Property="IsChecked" Value="True">
              <Setter TargetName="Bd" Property="Background" Value="#4DA3FF"/><Setter Property="Foreground" Value="#0A0A0C"/>
            </Trigger>
          </ControlTemplate.Triggers>
        </ControlTemplate>
      </Setter.Value></Setter>
    </Style>
    <Style x:Key="Swatch" TargetType="RadioButton">
      <Setter Property="Cursor" Value="Hand"/><Setter Property="Width" Value="22"/><Setter Property="Height" Value="22"/><Setter Property="Margin" Value="1.5,0"/>
      <Setter Property="Template"><Setter.Value>
        <ControlTemplate TargetType="RadioButton">
          <Grid>
            <Ellipse x:Name="Rg" Stroke="Transparent" StrokeThickness="2"/>
            <Ellipse Fill="{TemplateBinding Background}" Margin="4"/>
          </Grid>
          <ControlTemplate.Triggers>
            <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Rg" Property="Stroke" Value="#55FFFFFF"/></Trigger>
            <Trigger Property="IsChecked" Value="True"><Setter TargetName="Rg" Property="Stroke" Value="#F4F4F5"/></Trigger>
          </ControlTemplate.Triggers>
        </ControlTemplate>
      </Setter.Value></Setter>
    </Style>
    <Style x:Key="Item" TargetType="ListBoxItem">
      <Setter Property="Foreground" Value="#D8D8DE"/><Setter Property="FontSize" Value="13.5"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value>
        <ControlTemplate TargetType="ListBoxItem">
          <Border x:Name="Bd" CornerRadius="10" Padding="12,9" Background="Transparent">
            <ContentPresenter/>
          </Border>
          <ControlTemplate.Triggers>
            <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Bd" Property="Background" Value="#1C1C22"/></Trigger>
            <Trigger Property="IsSelected" Value="True">
              <Setter TargetName="Bd" Property="Background" Value="#14233A"/><Setter Property="Foreground" Value="#4DA3FF"/>
            </Trigger>
          </ControlTemplate.Triggers>
        </ControlTemplate>
      </Setter.Value></Setter>
    </Style>
  </Window.Resources>

  <Grid Margin="18">
    <Border CornerRadius="26" Background="#070D18">
      <Border.CacheMode><BitmapCache/></Border.CacheMode>
      <Border.Effect><DropShadowEffect BlurRadius="28" ShadowDepth="0" Opacity="0.7" Color="#000000"/></Border.Effect>
    </Border>
    <Border x:Name="Shell" CornerRadius="26" BorderBrush="#1E2E44" BorderThickness="1">
      <Border.Background>
        <LinearGradientBrush StartPoint="0,0" EndPoint="0,1">
          <GradientStop Color="#0A1424" Offset="0"/><GradientStop Color="#060C16" Offset="1"/>
        </LinearGradientBrush>
      </Border.Background>
      <Grid>
        <Grid x:Name="BgLayer" IsHitTestVisible="False" Visibility="Collapsed">
          <Canvas x:Name="BgCanvas">
            <Image x:Name="BgImg" Width="620" Height="940" Canvas.Left="-58" Canvas.Top="-78" Stretch="Fill" RenderOptions.BitmapScalingMode="Linear">
              <Image.CacheMode><BitmapCache/></Image.CacheMode>
              <Image.RenderTransform><TranslateTransform x:Name="BgT"/></Image.RenderTransform>
            </Image>
            <Image x:Name="BgNeb2" Width="620" Height="940" Canvas.Left="-58" Canvas.Top="-78" Stretch="Fill" Opacity="0.8" RenderOptions.BitmapScalingMode="Linear">
              <Image.RenderTransform><TranslateTransform x:Name="BgT2"/></Image.RenderTransform>
            </Image>
            <Image x:Name="BgGlow" Width="620" Height="940" Canvas.Left="-58" Canvas.Top="-78" Stretch="Fill" Opacity="0.6">
              <Image.RenderTransform><TranslateTransform x:Name="BgGlowT"/></Image.RenderTransform>
            </Image>
          </Canvas>
          <Canvas x:Name="StarsFar" Margin="-50"/>
          <Canvas x:Name="StarsNear" Margin="-50"/>
          <Canvas x:Name="TwinkA" Margin="-50"/>
          <Canvas x:Name="TwinkB" Margin="-50"/>
          <Rectangle x:Name="Embers" Margin="-50"/>
          <Rectangle x:Name="BgShade">
            <Rectangle.Fill>
              <LinearGradientBrush StartPoint="0,0" EndPoint="0,1">
                <GradientStop Color="#10050A14" Offset="0"/><GradientStop Color="#08050A14" Offset="0.3"/><GradientStop Color="#78050A14" Offset="0.62"/><GradientStop Color="#EE050A14" Offset="1"/>
              </LinearGradientBrush>
            </Rectangle.Fill>
          </Rectangle>
        </Grid>
        <Canvas x:Name="Neb" IsHitTestVisible="False">
          <Canvas.CacheMode><BitmapCache/></Canvas.CacheMode>
          <Ellipse Width="560" Height="560" Canvas.Left="-170" Canvas.Top="-210">
            <Ellipse.Fill><RadialGradientBrush><GradientStop Color="#262F7FD0" Offset="0"/><GradientStop Color="#002F7FD0" Offset="1"/></RadialGradientBrush></Ellipse.Fill>
          </Ellipse>
          <Ellipse Width="620" Height="620" Canvas.Left="120" Canvas.Top="320">
            <Ellipse.Fill><RadialGradientBrush><GradientStop Color="#221A2D5C" Offset="0"/><GradientStop Color="#001A2D5C" Offset="1"/></RadialGradientBrush></Ellipse.Fill>
          </Ellipse>
          <Ellipse Width="420" Height="420" Canvas.Left="-120" Canvas.Top="440">
            <Ellipse.Fill><RadialGradientBrush><GradientStop Color="#1A2A6FB8" Offset="0"/><GradientStop Color="#002A6FB8" Offset="1"/></RadialGradientBrush></Ellipse.Fill>
          </Ellipse>
          <Ellipse Width="680" Height="240" Canvas.Left="-90" Canvas.Top="290" RenderTransformOrigin="0.5,0.5">
            <Ellipse.RenderTransform><RotateTransform Angle="-24"/></Ellipse.RenderTransform>
            <Ellipse.Fill><RadialGradientBrush><GradientStop Color="#404DA3FF" Offset="0"/><GradientStop Color="#1C2F7FD0" Offset="0.5"/><GradientStop Color="#002F7FD0" Offset="1"/></RadialGradientBrush></Ellipse.Fill>
          </Ellipse>
        </Canvas>
        <Canvas x:Name="Sky" IsHitTestVisible="False">
          <Rectangle x:Name="Shoot" Width="110" Height="2" RadiusX="1" RadiusY="1" Opacity="0" RenderTransformOrigin="1,0.5">
            <Rectangle.Fill>
              <LinearGradientBrush StartPoint="0,0" EndPoint="1,0">
                <GradientStop Color="#00FFFFFF" Offset="0"/><GradientStop Color="#FFFFFFFF" Offset="1"/>
              </LinearGradientBrush>
            </Rectangle.Fill>
            <Rectangle.RenderTransform>
              <TransformGroup><RotateTransform Angle="28"/><TranslateTransform x:Name="ShootT" X="0" Y="0"/></TransformGroup>
            </Rectangle.RenderTransform>
          </Rectangle>
        </Canvas>

        <Ellipse x:Name="Aura" Width="440" Height="440" VerticalAlignment="Top" Margin="0,10,0,0" Opacity="0" IsHitTestVisible="False">
          <Ellipse.Fill>
            <RadialGradientBrush>
              <GradientStop x:Name="AuraC" Color="#554DA3FF" Offset="0"/>
              <GradientStop x:Name="AuraE" Color="#004DA3FF" Offset="1"/>
            </RadialGradientBrush>
          </Ellipse.Fill>
        </Ellipse>

        <Grid>
          <Grid.RowDefinitions><RowDefinition Height="60"/><RowDefinition Height="*"/></Grid.RowDefinitions>

          <Grid x:Name="TitleBar" Grid.Row="0" Background="Transparent">
            <StackPanel Orientation="Horizontal" VerticalAlignment="Center" Margin="24,0,0,0">
              <Image x:Name="LogoImg" Width="22" Height="22" Margin="0,0,10,0"/>
              <TextBlock Text="G E N E S Y S" FontSize="12" FontWeight="SemiBold" Foreground="#8A97A8" VerticalAlignment="Center"/>
            </StackPanel>
            <Border HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,10,0" Padding="4,2" CornerRadius="14" Background="#D9060A12" BorderBrush="#55A8D8FF" BorderThickness="1" TextElement.Foreground="#FFFFFF">
              <StackPanel Orientation="Horizontal" >
              <Button x:Name="BtnGear" Style="{StaticResource Chrome}" Content="&#xE713;"/>
              <Button x:Name="BtnPin" Style="{StaticResource Chrome}" Content="&#xE718;" ToolTip="Закрепить поверх окон"/>
              <Button x:Name="BtnTray" Style="{StaticResource Chrome}" Content="&#xE896;" ToolTip="Свернуть в трей"/>
              <Button x:Name="BtnMin" Style="{StaticResource Chrome}" Content="&#xE921;"/>
              <Button x:Name="BtnClose" Style="{StaticResource Chrome}" Content="&#xE8BB;"/>
            </StackPanel>
            </Border>
          </Grid>

          <Grid Grid.Row="1">
            <!-- ================= ГЛАВНАЯ ================= -->
            <Grid x:Name="PageMain">
              <ScrollViewer VerticalScrollBarVisibility="Hidden" HorizontalScrollBarVisibility="Disabled" Focusable="False">
                <StackPanel HorizontalAlignment="Center" Width="420" Margin="0,0,0,24">
                  <Grid x:Name="PowerBtn" Width="380" Height="330" Margin="0,2,0,0" Cursor="Hand" Background="Transparent" RenderTransformOrigin="0.5,0.5" HorizontalAlignment="Center">
                    <Grid.RenderTransform><ScaleTransform x:Name="BtnScale" ScaleX="1" ScaleY="1"/></Grid.RenderTransform>
                    <Ellipse x:Name="Glow" Width="372" Height="324" HorizontalAlignment="Center" VerticalAlignment="Center" Opacity="0" IsHitTestVisible="False">
                      <Ellipse.Fill>
                        <RadialGradientBrush>
                          <GradientStop x:Name="GlowB" Color="#8C4DA3FF" Offset="0"/>
                          <GradientStop x:Name="GlowE" Color="#004DA3FF" Offset="1"/>
                        </RadialGradientBrush>
                      </Ellipse.Fill>
                    </Ellipse>
                    <Canvas x:Name="SatStage" Width="560" Height="360" HorizontalAlignment="Center" VerticalAlignment="Center" IsHitTestVisible="False" RenderTransformOrigin="0.5,0.5"><Canvas.RenderTransform><ScaleTransform ScaleX="0.85" ScaleY="0.85"/></Canvas.RenderTransform><Canvas x:Name="SigW" Opacity="0"><Ellipse x:Name="Sig1" Canvas.Left="130" Canvas.Top="-50" Width="300" Height="300" Opacity="0" Stroke="#FF6CB8FF" StrokeThickness="1.4" RenderTransformOrigin="0.5,0.5"><Ellipse.RenderTransform><ScaleTransform x:Name="SigS1" ScaleX="0.08" ScaleY="0.08"/></Ellipse.RenderTransform></Ellipse><Ellipse x:Name="Sig2" Canvas.Left="130" Canvas.Top="-50" Width="300" Height="300" Opacity="0" Stroke="#FF6CB8FF" StrokeThickness="1.4" RenderTransformOrigin="0.5,0.5"><Ellipse.RenderTransform><ScaleTransform x:Name="SigS2" ScaleX="0.08" ScaleY="0.08"/></Ellipse.RenderTransform></Ellipse><Ellipse x:Name="Sig3" Canvas.Left="130" Canvas.Top="-50" Width="300" Height="300" Opacity="0" Stroke="#FF6CB8FF" StrokeThickness="1.4" RenderTransformOrigin="0.5,0.5"><Ellipse.RenderTransform><ScaleTransform x:Name="SigS3" ScaleX="0.08" ScaleY="0.08"/></Ellipse.RenderTransform></Ellipse></Canvas><Canvas><Canvas.RenderTransform><ScaleTransform ScaleX="1.15" ScaleY="1.15" CenterX="280" CenterY="180"/></Canvas.RenderTransform><Canvas x:Name="SatSway"><Canvas.CacheMode><BitmapCache/></Canvas.CacheMode><Canvas.RenderTransform><TransformGroup><RotateTransform x:Name="SwayRot" Angle="-2.5" CenterX="280" CenterY="180"/><TranslateTransform x:Name="SwayY" Y="0"/></TransformGroup></Canvas.RenderTransform><Canvas><Canvas.RenderTransform><ScaleTransform x:Name="WrS" ScaleX="0.13" ScaleY="1" CenterX="318" CenterY="180"/></Canvas.RenderTransform><Rectangle Canvas.Left="318" Canvas.Top="164" Width="22" Height="32" RadiusX="3" RadiusY="3" Stroke="#FFA8B9CF" StrokeThickness="0.8"><Rectangle.Fill><LinearGradientBrush StartPoint="0,0" EndPoint="1,1"><GradientStop Color="#FF5A6C86" Offset="0"/><GradientStop Color="#FF2A3546" Offset="1"/></LinearGradientBrush></Rectangle.Fill></Rectangle><Ellipse Canvas.Left="322" Canvas.Top="173" Width="14" Height="14" Stroke="#FFF2A93B" StrokeThickness="1.3" Fill="#FF161E2B"/><Ellipse Canvas.Left="326.4" Canvas.Top="177.4" Width="5.2" Height="5.2" Fill="#FF8CA0B8"/><Ellipse Canvas.Left="320.9" Canvas.Top="166.9" Width="2.2" Height="2.2" Fill="#FFB7C7DB"/><Ellipse Canvas.Left="334.9" Canvas.Top="166.9" Width="2.2" Height="2.2" Fill="#FFB7C7DB"/><Ellipse Canvas.Left="320.9" Canvas.Top="190.9" Width="2.2" Height="2.2" Fill="#FFB7C7DB"/><Ellipse Canvas.Left="334.9" Canvas.Top="190.9" Width="2.2" Height="2.2" Fill="#FFB7C7DB"/><Rectangle Canvas.Left="340" Canvas.Top="173.5" Width="140" Height="2.2" Fill="#FF9FB1C8"/><Rectangle Canvas.Left="340" Canvas.Top="184.3" Width="140" Height="2.2" Fill="#FF9FB1C8"/><Path Data="M338,176 L346,186 L354,176 L362,186 L370,176 L378,186 L386,176 L394,186 L402,176 L410,186 L418,176 L426,186 L434,176 L442,186 L450,176 L458,186 L466,176 L474,186 L482,176" Stroke="#FF7E92AD" StrokeThickness="1"/><Path Data="M338,174 V188 M354,174 V188 M370,174 V188 M386,174 V188 M402,174 V188 M418,174 V188 M434,174 V188 M450,174 V188 M466,174 V188 M482,174 V188" Stroke="#FF7E92AD" StrokeThickness="0.8"/><Rectangle Canvas.Left="478" Canvas.Top="170" Width="6" Height="20" RadiusX="1.5" RadiusY="1.5" Stroke="#FFA8B9CF" StrokeThickness="0.6"><Rectangle.Fill><LinearGradientBrush StartPoint="0,0" EndPoint="1,1"><GradientStop Color="#FF5A6C86" Offset="0"/><GradientStop Color="#FF2A3546" Offset="1"/></LinearGradientBrush></Rectangle.Fill></Rectangle><Ellipse x:Name="Blk1" Canvas.Left="484.6" Canvas.Top="177.6" Width="4.8" Height="4.8" Fill="#FFF2A93B"/><Rectangle Canvas.Left="342" Canvas.Top="134" Width="40" Height="38" Stroke="#FFB4C5DA" StrokeThickness="1.4" Fill="#FF12356D"/><Path Data="M344,134 V172 M352,134 V172 M360,134 V172 M368,134 V172 M376,134 V172 M342,135 H382 M342,144 H382 M342,153 H382 M342,162 H382 M342,171 H382" Stroke="#FF050F24" StrokeThickness="0.9"/><Path Data="M348,134 V172 M356,134 V172 M364,134 V172 M372,134 V172 M380,134 V172 M342,139.5 H382 M342,148.5 H382 M342,157.5 H382 M342,166.5 H382" Stroke="#FF2A5CA8" StrokeThickness="0.3"/><Rectangle Canvas.Left="342" Canvas.Top="134" Width="40" Height="38"><Rectangle.Fill><LinearGradientBrush StartPoint="0,0" EndPoint="1,1"><GradientStop Color="#00FFFFFF" Offset="0"/><GradientStop Color="#57FFFFFF" Offset="0.26"/><GradientStop Color="#08FFFFFF" Offset="0.36"/><GradientStop Color="#80000000" Offset="1"/></LinearGradientBrush></Rectangle.Fill></Rectangle><Rectangle Canvas.Left="342" Canvas.Top="188" Width="40" Height="38" Stroke="#FFB4C5DA" StrokeThickness="1.4" Fill="#FF12356D"/><Path Data="M344,188 V226 M352,188 V226 M360,188 V226 M368,188 V226 M376,188 V226 M342,189 H382 M342,198 H382 M342,207 H382 M342,216 H382 M342,225 H382" Stroke="#FF050F24" StrokeThickness="0.9"/><Path Data="M348,188 V226 M356,188 V226 M364,188 V226 M372,188 V226 M380,188 V226 M342,193.5 H382 M342,202.5 H382 M342,211.5 H382 M342,220.5 H382" Stroke="#FF2A5CA8" StrokeThickness="0.3"/><Rectangle Canvas.Left="342" Canvas.Top="188" Width="40" Height="38"><Rectangle.Fill><LinearGradientBrush StartPoint="0,0" EndPoint="1,1"><GradientStop Color="#00FFFFFF" Offset="0"/><GradientStop Color="#57FFFFFF" Offset="0.26"/><GradientStop Color="#08FFFFFF" Offset="0.36"/><GradientStop Color="#80000000" Offset="1"/></LinearGradientBrush></Rectangle.Fill></Rectangle><Rectangle Canvas.Left="386" Canvas.Top="134" Width="40" Height="38" Stroke="#FFB4C5DA" StrokeThickness="1.4" Fill="#FF12356D"/><Path Data="M392,134 V172 M400,134 V172 M408,134 V172 M416,134 V172 M424,134 V172 M386,135 H426 M386,144 H426 M386,153 H426 M386,162 H426 M386,171 H426" Stroke="#FF050F24" StrokeThickness="0.9"/><Path Data="M388,134 V172 M396,134 V172 M404,134 V172 M412,134 V172 M420,134 V172 M386,139.5 H426 M386,148.5 H426 M386,157.5 H426 M386,166.5 H426" Stroke="#FF2A5CA8" StrokeThickness="0.3"/><Rectangle Canvas.Left="386" Canvas.Top="134" Width="40" Height="38"><Rectangle.Fill><LinearGradientBrush StartPoint="0,0" EndPoint="1,1"><GradientStop Color="#00FFFFFF" Offset="0"/><GradientStop Color="#57FFFFFF" Offset="0.26"/><GradientStop Color="#08FFFFFF" Offset="0.36"/><GradientStop Color="#80000000" Offset="1"/></LinearGradientBrush></Rectangle.Fill></Rectangle><Rectangle Canvas.Left="386" Canvas.Top="188" Width="40" Height="38" Stroke="#FFB4C5DA" StrokeThickness="1.4" Fill="#FF12356D"/><Path Data="M392,188 V226 M400,188 V226 M408,188 V226 M416,188 V226 M424,188 V226 M386,189 H426 M386,198 H426 M386,207 H426 M386,216 H426 M386,225 H426" Stroke="#FF050F24" StrokeThickness="0.9"/><Path Data="M388,188 V226 M396,188 V226 M404,188 V226 M412,188 V226 M420,188 V226 M386,193.5 H426 M386,202.5 H426 M386,211.5 H426 M386,220.5 H426" Stroke="#FF2A5CA8" StrokeThickness="0.3"/><Rectangle Canvas.Left="386" Canvas.Top="188" Width="40" Height="38"><Rectangle.Fill><LinearGradientBrush StartPoint="0,0" EndPoint="1,1"><GradientStop Color="#00FFFFFF" Offset="0"/><GradientStop Color="#57FFFFFF" Offset="0.26"/><GradientStop Color="#08FFFFFF" Offset="0.36"/><GradientStop Color="#80000000" Offset="1"/></LinearGradientBrush></Rectangle.Fill></Rectangle><Rectangle Canvas.Left="430" Canvas.Top="134" Width="40" Height="38" Stroke="#FFB4C5DA" StrokeThickness="1.4" Fill="#FF12356D"/><Path Data="M432,134 V172 M440,134 V172 M448,134 V172 M456,134 V172 M464,134 V172 M430,135 H470 M430,144 H470 M430,153 H470 M430,162 H470 M430,171 H470" Stroke="#FF050F24" StrokeThickness="0.9"/><Path Data="M436,134 V172 M444,134 V172 M452,134 V172 M460,134 V172 M468,134 V172 M430,139.5 H470 M430,148.5 H470 M430,157.5 H470 M430,166.5 H470" Stroke="#FF2A5CA8" StrokeThickness="0.3"/><Rectangle Canvas.Left="430" Canvas.Top="134" Width="40" Height="38"><Rectangle.Fill><LinearGradientBrush StartPoint="0,0" EndPoint="1,1"><GradientStop Color="#00FFFFFF" Offset="0"/><GradientStop Color="#57FFFFFF" Offset="0.26"/><GradientStop Color="#08FFFFFF" Offset="0.36"/><GradientStop Color="#80000000" Offset="1"/></LinearGradientBrush></Rectangle.Fill></Rectangle><Rectangle Canvas.Left="430" Canvas.Top="188" Width="40" Height="38" Stroke="#FFB4C5DA" StrokeThickness="1.4" Fill="#FF12356D"/><Path Data="M432,188 V226 M440,188 V226 M448,188 V226 M456,188 V226 M464,188 V226 M430,189 H470 M430,198 H470 M430,207 H470 M430,216 H470 M430,225 H470" Stroke="#FF050F24" StrokeThickness="0.9"/><Path Data="M436,188 V226 M444,188 V226 M452,188 V226 M460,188 V226 M468,188 V226 M430,193.5 H470 M430,202.5 H470 M430,211.5 H470 M430,220.5 H470" Stroke="#FF2A5CA8" StrokeThickness="0.3"/><Rectangle Canvas.Left="430" Canvas.Top="188" Width="40" Height="38"><Rectangle.Fill><LinearGradientBrush StartPoint="0,0" EndPoint="1,1"><GradientStop Color="#00FFFFFF" Offset="0"/><GradientStop Color="#57FFFFFF" Offset="0.26"/><GradientStop Color="#08FFFFFF" Offset="0.36"/><GradientStop Color="#80000000" Offset="1"/></LinearGradientBrush></Rectangle.Fill></Rectangle><Path Data="M362,172 V174 M406,172 V174 M450,172 V174 M362,186 V188 M406,186 V188 M450,186 V188" Stroke="#FF9FB1C8" StrokeThickness="1"/><Ellipse Canvas.Left="344.1" Canvas.Top="136.1" Width="1.8" Height="1.8" Fill="#FFB7C7DB"/><Ellipse Canvas.Left="344.1" Canvas.Top="222.1" Width="1.8" Height="1.8" Fill="#FFB7C7DB"/><Ellipse Canvas.Left="378.1" Canvas.Top="136.1" Width="1.8" Height="1.8" Fill="#FFB7C7DB"/><Ellipse Canvas.Left="378.1" Canvas.Top="222.1" Width="1.8" Height="1.8" Fill="#FFB7C7DB"/><Ellipse Canvas.Left="388.1" Canvas.Top="136.1" Width="1.8" Height="1.8" Fill="#FFB7C7DB"/><Ellipse Canvas.Left="388.1" Canvas.Top="222.1" Width="1.8" Height="1.8" Fill="#FFB7C7DB"/><Ellipse Canvas.Left="422.1" Canvas.Top="136.1" Width="1.8" Height="1.8" Fill="#FFB7C7DB"/><Ellipse Canvas.Left="422.1" Canvas.Top="222.1" Width="1.8" Height="1.8" Fill="#FFB7C7DB"/><Ellipse Canvas.Left="432.1" Canvas.Top="136.1" Width="1.8" Height="1.8" Fill="#FFB7C7DB"/><Ellipse Canvas.Left="432.1" Canvas.Top="222.1" Width="1.8" Height="1.8" Fill="#FFB7C7DB"/><Ellipse Canvas.Left="466.1" Canvas.Top="136.1" Width="1.8" Height="1.8" Fill="#FFB7C7DB"/><Ellipse Canvas.Left="466.1" Canvas.Top="222.1" Width="1.8" Height="1.8" Fill="#FFB7C7DB"/></Canvas><Canvas><Canvas.RenderTransform><ScaleTransform x:Name="WlS" ScaleX="0.13" ScaleY="1" CenterX="242" CenterY="180"/></Canvas.RenderTransform><Canvas><Canvas.RenderTransform><MatrixTransform Matrix="-1,0,0,1,560,0"/></Canvas.RenderTransform><Rectangle Canvas.Left="318" Canvas.Top="164" Width="22" Height="32" RadiusX="3" RadiusY="3" Stroke="#FFA8B9CF" StrokeThickness="0.8"><Rectangle.Fill><LinearGradientBrush StartPoint="0,0" EndPoint="1,1"><GradientStop Color="#FF5A6C86" Offset="0"/><GradientStop Color="#FF2A3546" Offset="1"/></LinearGradientBrush></Rectangle.Fill></Rectangle><Ellipse Canvas.Left="322" Canvas.Top="173" Width="14" Height="14" Stroke="#FFF2A93B" StrokeThickness="1.3" Fill="#FF161E2B"/><Ellipse Canvas.Left="326.4" Canvas.Top="177.4" Width="5.2" Height="5.2" Fill="#FF8CA0B8"/><Ellipse Canvas.Left="320.9" Canvas.Top="166.9" Width="2.2" Height="2.2" Fill="#FFB7C7DB"/><Ellipse Canvas.Left="334.9" Canvas.Top="166.9" Width="2.2" Height="2.2" Fill="#FFB7C7DB"/><Ellipse Canvas.Left="320.9" Canvas.Top="190.9" Width="2.2" Height="2.2" Fill="#FFB7C7DB"/><Ellipse Canvas.Left="334.9" Canvas.Top="190.9" Width="2.2" Height="2.2" Fill="#FFB7C7DB"/><Rectangle Canvas.Left="340" Canvas.Top="173.5" Width="140" Height="2.2" Fill="#FF9FB1C8"/><Rectangle Canvas.Left="340" Canvas.Top="184.3" Width="140" Height="2.2" Fill="#FF9FB1C8"/><Path Data="M338,176 L346,186 L354,176 L362,186 L370,176 L378,186 L386,176 L394,186 L402,176 L410,186 L418,176 L426,186 L434,176 L442,186 L450,176 L458,186 L466,176 L474,186 L482,176" Stroke="#FF7E92AD" StrokeThickness="1"/><Path Data="M338,174 V188 M354,174 V188 M370,174 V188 M386,174 V188 M402,174 V188 M418,174 V188 M434,174 V188 M450,174 V188 M466,174 V188 M482,174 V188" Stroke="#FF7E92AD" StrokeThickness="0.8"/><Rectangle Canvas.Left="478" Canvas.Top="170" Width="6" Height="20" RadiusX="1.5" RadiusY="1.5" Stroke="#FFA8B9CF" StrokeThickness="0.6"><Rectangle.Fill><LinearGradientBrush StartPoint="0,0" EndPoint="1,1"><GradientStop Color="#FF5A6C86" Offset="0"/><GradientStop Color="#FF2A3546" Offset="1"/></LinearGradientBrush></Rectangle.Fill></Rectangle><Ellipse x:Name="Blk2" Canvas.Left="484.6" Canvas.Top="177.6" Width="4.8" Height="4.8" Fill="#FFF2A93B"/><Rectangle Canvas.Left="342" Canvas.Top="134" Width="40" Height="38" Stroke="#FFB4C5DA" StrokeThickness="1.4" Fill="#FF12356D"/><Path Data="M344,134 V172 M352,134 V172 M360,134 V172 M368,134 V172 M376,134 V172 M342,135 H382 M342,144 H382 M342,153 H382 M342,162 H382 M342,171 H382" Stroke="#FF050F24" StrokeThickness="0.9"/><Path Data="M348,134 V172 M356,134 V172 M364,134 V172 M372,134 V172 M380,134 V172 M342,139.5 H382 M342,148.5 H382 M342,157.5 H382 M342,166.5 H382" Stroke="#FF2A5CA8" StrokeThickness="0.3"/><Rectangle Canvas.Left="342" Canvas.Top="134" Width="40" Height="38"><Rectangle.Fill><LinearGradientBrush StartPoint="0,0" EndPoint="1,1"><GradientStop Color="#00FFFFFF" Offset="0"/><GradientStop Color="#57FFFFFF" Offset="0.26"/><GradientStop Color="#08FFFFFF" Offset="0.36"/><GradientStop Color="#80000000" Offset="1"/></LinearGradientBrush></Rectangle.Fill></Rectangle><Rectangle Canvas.Left="342" Canvas.Top="188" Width="40" Height="38" Stroke="#FFB4C5DA" StrokeThickness="1.4" Fill="#FF12356D"/><Path Data="M344,188 V226 M352,188 V226 M360,188 V226 M368,188 V226 M376,188 V226 M342,189 H382 M342,198 H382 M342,207 H382 M342,216 H382 M342,225 H382" Stroke="#FF050F24" StrokeThickness="0.9"/><Path Data="M348,188 V226 M356,188 V226 M364,188 V226 M372,188 V226 M380,188 V226 M342,193.5 H382 M342,202.5 H382 M342,211.5 H382 M342,220.5 H382" Stroke="#FF2A5CA8" StrokeThickness="0.3"/><Rectangle Canvas.Left="342" Canvas.Top="188" Width="40" Height="38"><Rectangle.Fill><LinearGradientBrush StartPoint="0,0" EndPoint="1,1"><GradientStop Color="#00FFFFFF" Offset="0"/><GradientStop Color="#57FFFFFF" Offset="0.26"/><GradientStop Color="#08FFFFFF" Offset="0.36"/><GradientStop Color="#80000000" Offset="1"/></LinearGradientBrush></Rectangle.Fill></Rectangle><Rectangle Canvas.Left="386" Canvas.Top="134" Width="40" Height="38" Stroke="#FFB4C5DA" StrokeThickness="1.4" Fill="#FF12356D"/><Path Data="M392,134 V172 M400,134 V172 M408,134 V172 M416,134 V172 M424,134 V172 M386,135 H426 M386,144 H426 M386,153 H426 M386,162 H426 M386,171 H426" Stroke="#FF050F24" StrokeThickness="0.9"/><Path Data="M388,134 V172 M396,134 V172 M404,134 V172 M412,134 V172 M420,134 V172 M386,139.5 H426 M386,148.5 H426 M386,157.5 H426 M386,166.5 H426" Stroke="#FF2A5CA8" StrokeThickness="0.3"/><Rectangle Canvas.Left="386" Canvas.Top="134" Width="40" Height="38"><Rectangle.Fill><LinearGradientBrush StartPoint="0,0" EndPoint="1,1"><GradientStop Color="#00FFFFFF" Offset="0"/><GradientStop Color="#57FFFFFF" Offset="0.26"/><GradientStop Color="#08FFFFFF" Offset="0.36"/><GradientStop Color="#80000000" Offset="1"/></LinearGradientBrush></Rectangle.Fill></Rectangle><Rectangle Canvas.Left="386" Canvas.Top="188" Width="40" Height="38" Stroke="#FFB4C5DA" StrokeThickness="1.4" Fill="#FF12356D"/><Path Data="M392,188 V226 M400,188 V226 M408,188 V226 M416,188 V226 M424,188 V226 M386,189 H426 M386,198 H426 M386,207 H426 M386,216 H426 M386,225 H426" Stroke="#FF050F24" StrokeThickness="0.9"/><Path Data="M388,188 V226 M396,188 V226 M404,188 V226 M412,188 V226 M420,188 V226 M386,193.5 H426 M386,202.5 H426 M386,211.5 H426 M386,220.5 H426" Stroke="#FF2A5CA8" StrokeThickness="0.3"/><Rectangle Canvas.Left="386" Canvas.Top="188" Width="40" Height="38"><Rectangle.Fill><LinearGradientBrush StartPoint="0,0" EndPoint="1,1"><GradientStop Color="#00FFFFFF" Offset="0"/><GradientStop Color="#57FFFFFF" Offset="0.26"/><GradientStop Color="#08FFFFFF" Offset="0.36"/><GradientStop Color="#80000000" Offset="1"/></LinearGradientBrush></Rectangle.Fill></Rectangle><Rectangle Canvas.Left="430" Canvas.Top="134" Width="40" Height="38" Stroke="#FFB4C5DA" StrokeThickness="1.4" Fill="#FF12356D"/><Path Data="M432,134 V172 M440,134 V172 M448,134 V172 M456,134 V172 M464,134 V172 M430,135 H470 M430,144 H470 M430,153 H470 M430,162 H470 M430,171 H470" Stroke="#FF050F24" StrokeThickness="0.9"/><Path Data="M436,134 V172 M444,134 V172 M452,134 V172 M460,134 V172 M468,134 V172 M430,139.5 H470 M430,148.5 H470 M430,157.5 H470 M430,166.5 H470" Stroke="#FF2A5CA8" StrokeThickness="0.3"/><Rectangle Canvas.Left="430" Canvas.Top="134" Width="40" Height="38"><Rectangle.Fill><LinearGradientBrush StartPoint="0,0" EndPoint="1,1"><GradientStop Color="#00FFFFFF" Offset="0"/><GradientStop Color="#57FFFFFF" Offset="0.26"/><GradientStop Color="#08FFFFFF" Offset="0.36"/><GradientStop Color="#80000000" Offset="1"/></LinearGradientBrush></Rectangle.Fill></Rectangle><Rectangle Canvas.Left="430" Canvas.Top="188" Width="40" Height="38" Stroke="#FFB4C5DA" StrokeThickness="1.4" Fill="#FF12356D"/><Path Data="M432,188 V226 M440,188 V226 M448,188 V226 M456,188 V226 M464,188 V226 M430,189 H470 M430,198 H470 M430,207 H470 M430,216 H470 M430,225 H470" Stroke="#FF050F24" StrokeThickness="0.9"/><Path Data="M436,188 V226 M444,188 V226 M452,188 V226 M460,188 V226 M468,188 V226 M430,193.5 H470 M430,202.5 H470 M430,211.5 H470 M430,220.5 H470" Stroke="#FF2A5CA8" StrokeThickness="0.3"/><Rectangle Canvas.Left="430" Canvas.Top="188" Width="40" Height="38"><Rectangle.Fill><LinearGradientBrush StartPoint="0,0" EndPoint="1,1"><GradientStop Color="#00FFFFFF" Offset="0"/><GradientStop Color="#57FFFFFF" Offset="0.26"/><GradientStop Color="#08FFFFFF" Offset="0.36"/><GradientStop Color="#80000000" Offset="1"/></LinearGradientBrush></Rectangle.Fill></Rectangle><Path Data="M362,172 V174 M406,172 V174 M450,172 V174 M362,186 V188 M406,186 V188 M450,186 V188" Stroke="#FF9FB1C8" StrokeThickness="1"/><Ellipse Canvas.Left="344.1" Canvas.Top="136.1" Width="1.8" Height="1.8" Fill="#FFB7C7DB"/><Ellipse Canvas.Left="344.1" Canvas.Top="222.1" Width="1.8" Height="1.8" Fill="#FFB7C7DB"/><Ellipse Canvas.Left="378.1" Canvas.Top="136.1" Width="1.8" Height="1.8" Fill="#FFB7C7DB"/><Ellipse Canvas.Left="378.1" Canvas.Top="222.1" Width="1.8" Height="1.8" Fill="#FFB7C7DB"/><Ellipse Canvas.Left="388.1" Canvas.Top="136.1" Width="1.8" Height="1.8" Fill="#FFB7C7DB"/><Ellipse Canvas.Left="388.1" Canvas.Top="222.1" Width="1.8" Height="1.8" Fill="#FFB7C7DB"/><Ellipse Canvas.Left="422.1" Canvas.Top="136.1" Width="1.8" Height="1.8" Fill="#FFB7C7DB"/><Ellipse Canvas.Left="422.1" Canvas.Top="222.1" Width="1.8" Height="1.8" Fill="#FFB7C7DB"/><Ellipse Canvas.Left="432.1" Canvas.Top="136.1" Width="1.8" Height="1.8" Fill="#FFB7C7DB"/><Ellipse Canvas.Left="432.1" Canvas.Top="222.1" Width="1.8" Height="1.8" Fill="#FFB7C7DB"/><Ellipse Canvas.Left="466.1" Canvas.Top="136.1" Width="1.8" Height="1.8" Fill="#FFB7C7DB"/><Ellipse Canvas.Left="466.1" Canvas.Top="222.1" Width="1.8" Height="1.8" Fill="#FFB7C7DB"/></Canvas></Canvas><Path Data="M306,150 L336,100 M254,150 L232,118" Stroke="#FF9FB1C8" StrokeThickness="1.6"/><Ellipse x:Name="Blk3" Canvas.Left="333.4" Canvas.Top="95.4" Width="5.2" Height="5.2" Fill="#FFF2A93B"/><Ellipse Canvas.Left="228.2" Canvas.Top="113.2" Width="5.6" Height="5.6" Stroke="#FFB7C7DB" StrokeThickness="0.6" Fill="#FF7E92AD"/><Rectangle Canvas.Left="256" Canvas.Top="214" Width="48" Height="8" RadiusX="1.5" RadiusY="1.5" Stroke="#FF8CA0B8" StrokeThickness="0.7" Fill="#FF232D3D"/><Path Data="M261,222 h12 l2,9 h-16 z M274,222 h12 l2,9 h-16 z M287,222 h12 l2,9 h-16 z" Stroke="#FF8CA0B8" StrokeThickness="0.6" Fill="#FF3A475C"/><Canvas x:Name="SatFlames"><Ellipse Canvas.Left="262.5" Canvas.Top="231" Width="9" Height="18"><Ellipse.Fill><RadialGradientBrush><GradientStop Color="#FFFFFFFF" Offset="0"/><GradientStop Color="#CCA8D8FF" Offset="0.45"/><GradientStop Color="#004DA3FF" Offset="1"/></RadialGradientBrush></Ellipse.Fill></Ellipse><Ellipse Canvas.Left="274.5" Canvas.Top="230" Width="11" Height="24"><Ellipse.Fill><RadialGradientBrush><GradientStop Color="#FFFFFFFF" Offset="0"/><GradientStop Color="#CCA8D8FF" Offset="0.45"/><GradientStop Color="#004DA3FF" Offset="1"/></RadialGradientBrush></Ellipse.Fill></Ellipse><Ellipse Canvas.Left="288.5" Canvas.Top="231" Width="9" Height="18"><Ellipse.Fill><RadialGradientBrush><GradientStop Color="#FFFFFFFF" Offset="0"/><GradientStop Color="#CCA8D8FF" Offset="0.45"/><GradientStop Color="#004DA3FF" Offset="1"/></RadialGradientBrush></Ellipse.Fill></Ellipse></Canvas><Canvas><Canvas.RenderTransform><RotateTransform x:Name="DishRot" Angle="38" CenterX="280" CenterY="134"/></Canvas.RenderTransform><Canvas><Canvas.RenderTransform><TransformGroup><RotateTransform x:Name="TrkRot" Angle="0" CenterX="280" CenterY="134"/><RotateTransform x:Name="TrkOsc" Angle="0" CenterX="280" CenterY="134"/></TransformGroup></Canvas.RenderTransform><Path Data="M270,148 L274,138 H286 L290,148 z" Stroke="#FFA8B9CF" StrokeThickness="0.7"><Path.Fill><LinearGradientBrush StartPoint="0,0" EndPoint="1,1"><GradientStop Color="#FF5A6C86" Offset="0"/><GradientStop Color="#FF2A3546" Offset="1"/></LinearGradientBrush></Path.Fill></Path><Ellipse Canvas.Left="274.5" Canvas.Top="128.5" Width="11" Height="11" Stroke="#FFF2A93B" StrokeThickness="1.2" Fill="#FF161E2B"/><Ellipse Canvas.Left="241" Canvas.Top="110.5" Width="78" Height="27" Fill="#FF141C28"/><Ellipse Canvas.Left="241" Canvas.Top="108.5" Width="78" Height="27" Stroke="#FFB7C7DB" StrokeThickness="1.6" Fill="#FF2B3648"/><Ellipse Canvas.Left="249" Canvas.Top="113" Width="62" Height="20" Stroke="#FF55667E" StrokeThickness="0.8"/><Ellipse Canvas.Left="259" Canvas.Top="117" Width="42" Height="13" Stroke="#FF55667E" StrokeThickness="0.8"/><Ellipse Canvas.Left="270" Canvas.Top="121" Width="20" Height="6" Stroke="#FF55667E" StrokeThickness="0.7" Fill="#FF1B2330"/><Path Data="M280,123 L241,122 M280,123 L248,114 M280,123 L264,109 M280,123 L296,109 M280,123 L312,114 M280,123 L319,122 M280,123 L252,132 M280,123 L308,132" Stroke="#FF55667E" StrokeThickness="0.6"/><Path Data="M243,116 a39,13.5 0 0 1 24,-9" Stroke="#B3FFFFFF" StrokeThickness="1.3" StrokeStartLineCap="Round" StrokeEndLineCap="Round" StrokeLineJoin="Round"/><Path Data="M250,118 L278,88 M310,118 L282,88 M280,133 L280,88" Stroke="#FFB7C7DB" StrokeThickness="1"/><Rectangle Canvas.Left="275.5" Canvas.Top="82" Width="9" Height="9" RadiusX="2" RadiusY="2" Stroke="#FFB7C7DB" StrokeThickness="0.8" Fill="#FF4A5A72"/><Ellipse x:Name="Blk4" Canvas.Left="278" Canvas.Top="84.5" Width="4" Height="4" Fill="#FF6FC0FF"/></Canvas></Canvas><Path Data="M252,148 H308 L318,158 V204 L308,214 H252 L242,204 V158 Z" Stroke="#FFB7C7DB" StrokeThickness="1"><Path.Fill><LinearGradientBrush StartPoint="0,0" EndPoint="0,1"><GradientStop Color="#FF7B8EA8" Offset="0"/><GradientStop Color="#FF4A5A72" Offset="0.35"/><GradientStop Color="#FF1D2634" Offset="1"/></LinearGradientBrush></Path.Fill></Path><Path Data="M255,152 H305 L314,160 V202 L305,210 H255 L246,202 V160 Z" Stroke="#FF9FB1C8" StrokeThickness="0.7" Opacity="0.5"/><Path Data="M246,168 H314 M246,194 H314" Stroke="#FF141C28" StrokeThickness="0.9" Opacity="0.8"/><Path Data="M262,148 V152 M298,148 V152" Stroke="#FF141C28" StrokeThickness="1.2"/><Path Data="M252,183 h12 M252,186.5 h12 M252,190 h12 M296,183 h12 M296,186.5 h12 M296,190 h12" Stroke="#FF0F1622" StrokeThickness="1.1" StrokeStartLineCap="Round" StrokeEndLineCap="Round" StrokeLineJoin="Round"/><Rectangle Canvas.Left="244" Canvas.Top="204" Width="72" Height="6" Fill="#FF161E2B"/><Path Data="M244,210 L247,204 L252,204 L249,210 Z M254,210 L257,204 L262,204 L259,210 Z M264,210 L267,204 L272,204 L269,210 Z M274,210 L277,204 L282,204 L279,210 Z M284,210 L287,204 L292,204 L289,210 Z M294,210 L297,204 L302,204 L299,210 Z M304,210 L307,204 L312,204 L309,210 Z" Fill="#FFF2A93B"/><TextBlock Canvas.Left="250" Canvas.Top="195" Width="60" TextAlignment="Center" Text="G E N E S Y S" FontFamily="Segoe UI" FontSize="5.2" FontWeight="Bold" Foreground="#D9C9D6E8"/><Ellipse Canvas.Left="248.9" Canvas.Top="154.9" Width="2.2" Height="2.2" Fill="#FFB7C7DB"/><Ellipse Canvas.Left="308.9" Canvas.Top="154.9" Width="2.2" Height="2.2" Fill="#FFB7C7DB"/><Ellipse Canvas.Left="248.9" Canvas.Top="198.9" Width="2.2" Height="2.2" Fill="#FFB7C7DB"/><Ellipse Canvas.Left="308.9" Canvas.Top="198.9" Width="2.2" Height="2.2" Fill="#FFB7C7DB"/><Ellipse Canvas.Left="261" Canvas.Top="153" Width="38" Height="38" Stroke="#FFC9D6E8" StrokeThickness="1.5" Fill="#FF2A3547"/><Ellipse Canvas.Left="294.1" Canvas.Top="170.9" Width="2.2" Height="2.2" Fill="#FFB7C7DB"/><Ellipse Canvas.Left="289.65" Canvas.Top="181.65" Width="2.2" Height="2.2" Fill="#FFB7C7DB"/><Ellipse Canvas.Left="278.9" Canvas.Top="186.1" Width="2.2" Height="2.2" Fill="#FFB7C7DB"/><Ellipse Canvas.Left="268.15" Canvas.Top="181.65" Width="2.2" Height="2.2" Fill="#FFB7C7DB"/><Ellipse Canvas.Left="263.7" Canvas.Top="170.9" Width="2.2" Height="2.2" Fill="#FFB7C7DB"/><Ellipse Canvas.Left="268.15" Canvas.Top="160.15" Width="2.2" Height="2.2" Fill="#FFB7C7DB"/><Ellipse Canvas.Left="278.9" Canvas.Top="155.7" Width="2.2" Height="2.2" Fill="#FFB7C7DB"/><Ellipse Canvas.Left="289.65" Canvas.Top="160.15" Width="2.2" Height="2.2" Fill="#FFB7C7DB"/><Ellipse Canvas.Left="268.5" Canvas.Top="160.5" Width="23" Height="23" Stroke="#FF0F1622" StrokeThickness="1" Fill="#FF0B1426"/><Canvas x:Name="SatEye" Opacity="0.12"><Ellipse Canvas.Left="269.5" Canvas.Top="161.5" Width="21" Height="21"><Ellipse.Fill><RadialGradientBrush GradientOrigin="0.38,0.34" Center="0.38,0.34"><GradientStop Color="#FFE4F6FF" Offset="0"/><GradientStop Color="#FF6CB8FF" Offset="0.3"/><GradientStop Color="#FF1B58C0" Offset="0.7"/><GradientStop Color="#FF0A2A66" Offset="1"/></RadialGradientBrush></Ellipse.Fill></Ellipse><Path Data="M270,172 H290 M280,162 V182" Stroke="#73CFEAFF" StrokeThickness="0.5"/><Ellipse Canvas.Left="274.5" Canvas.Top="166.5" Width="11" Height="11" Stroke="#99CFEAFF" StrokeThickness="0.7"/></Canvas><Path Data="M271.5,166 a10.5,10.5 0 0 1 7,-4" Stroke="#D9FFFFFF" StrokeThickness="1.3" StrokeStartLineCap="Round" StrokeEndLineCap="Round" StrokeLineJoin="Round"/><Canvas x:Name="SatLeds" Opacity="0.25"><Ellipse Canvas.Left="254" Canvas.Top="173" Width="4" Height="4" Fill="#FF4DA3FF"/><Ellipse Canvas.Left="254" Canvas.Top="166" Width="4" Height="4" Fill="#FF6CB8FF"/><Ellipse Canvas.Left="302" Canvas.Top="173" Width="4" Height="4" Fill="#FF4DA3FF"/></Canvas><Ellipse Canvas.Left="302" Canvas.Top="166" Width="4" Height="4" Fill="#FFF2A93B"/><Path Data="M246,162 L252,148" Stroke="#B3FFFFFF" StrokeThickness="1.2"/><Path Opacity="0" x:Name="SatRim" Data="M242,204 L252,214 H308 L318,204" Stroke="#FFA8D8FF" StrokeThickness="1.7" StrokeStartLineCap="Round" StrokeEndLineCap="Round" StrokeLineJoin="Round"/></Canvas></Canvas><Ellipse x:Name="SatShock" Canvas.Left="240" Canvas.Top="140" Width="80" Height="80" Opacity="0" Stroke="#FFA8D8FF" StrokeThickness="2"/></Canvas>
                  </Grid>
                  <TextBlock x:Name="StatusText" Text="Выключено" FontSize="26" FontWeight="SemiBold" Foreground="#F4F4F5" HorizontalAlignment="Center" Margin="0,2,0,0"/>
                  <TextBlock x:Name="SubText" Text="Нажмите, чтобы включить" FontSize="13" Foreground="#7A8798" HorizontalAlignment="Center" Margin="0,6,0,0"/>

                  <StackPanel Orientation="Horizontal" HorizontalAlignment="Center" Margin="0,16,0,0">
                    <Border Background="#99101015" BorderBrush="#1FFFFFFF" BorderThickness="1" CornerRadius="13" Padding="11,5" Margin="0,0,8,0">
                      <StackPanel Orientation="Horizontal">
                        <Ellipse x:Name="DotGame" Width="6" Height="6" Fill="#4DA3FF" Margin="0,0,7,0"/>
                        <TextBlock x:Name="ChipGame" FontSize="11.5" Foreground="#A8B4C4"/>
                      </StackPanel>
                    </Border>
                    <Border Background="#99101015" BorderBrush="#1FFFFFFF" BorderThickness="1" CornerRadius="13" Padding="11,5">
                      <StackPanel Orientation="Horizontal">
                        <Ellipse Width="6" Height="6" Fill="#6C8CFF" Margin="0,0,7,0"/>
                        <TextBlock x:Name="ChipIp" FontSize="11.5" Foreground="#A8B4C4"/>
                      </StackPanel>
                    </Border>
                  </StackPanel>

                  <Border x:Name="ProfileCard" Style="{StaticResource Card}" Margin="0,22,0,0" Cursor="Hand">
                    <Grid>
                      <Border Style="{StaticResource IconBox}"><TextBlock Text="&#xE72E;" Style="{StaticResource IconGlyph}"/></Border>
                      <StackPanel VerticalAlignment="Center" Margin="58,0,40,0">
                        <TextBlock Text="Профиль" Style="{StaticResource RowTitle}"/>
                        <TextBlock x:Name="ProfileName" Foreground="#4DA3FF" FontSize="12" FontWeight="SemiBold" Margin="0,2,0,0" TextTrimming="CharacterEllipsis"/>
                      </StackPanel>
                      <TextBlock Text="&#xE70D;" FontFamily="Segoe MDL2 Assets" FontSize="11" Foreground="#7A7A86" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,18,0"/>
                    </Grid>
                  </Border>
                  <Border x:Name="RowAuto" Style="{StaticResource Card}" Margin="0,10,0,0">
                    <Grid>
                      <Border Style="{StaticResource IconBox}"><TextBlock Text="&#xE721;" Style="{StaticResource IconGlyph}"/></Border>
                      <StackPanel VerticalAlignment="Center" Margin="58,0,130,0">
                        <TextBlock Text="Автоподбор" Style="{StaticResource RowTitle}"/>
                        <TextBlock x:Name="AutoSub" Text="Найти лучший профиль для вашей сети" Style="{StaticResource RowSub}" TextTrimming="CharacterEllipsis"/>
                      </StackPanel>
                      <Button x:Name="BtnAuto" Style="{StaticResource Pill}" Content="Подобрать" HorizontalAlignment="Right" Margin="0,0,14,0"/>
                    </Grid>
                  </Border>
                  <Border x:Name="RowDiag" Style="{StaticResource Card}" Margin="0,10,0,0" Cursor="Hand">
                    <Grid>
                      <Border Style="{StaticResource IconBox}"><TextBlock Text="&#xE9D9;" Style="{StaticResource IconGlyph}"/></Border>
                      <StackPanel VerticalAlignment="Center" Margin="58,0,0,0">
                        <TextBlock Text="Диагностика" Style="{StaticResource RowTitle}"/>
                        <TextBlock Text="Система, связь, журнал, статистика" Style="{StaticResource RowSub}"/>
                      </StackPanel>
                      <TextBlock Text="&#xE76C;" FontFamily="Segoe MDL2 Assets" FontSize="12" Foreground="#7A7A86" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,20,0"/>
                    </Grid>
                  </Border>
                  <Border x:Name="RowTg" Style="{StaticResource Card}" Margin="0,10,0,0">
                    <Grid>
                      <Border Style="{StaticResource IconBox}"><TextBlock Text="&#xE724;" Style="{StaticResource IconGlyph}"/></Border>
                      <StackPanel VerticalAlignment="Center" Margin="58,0,0,0">
                        <TextBlock Text="Telegram прокси" Style="{StaticResource RowTitle}"/>
                        <TextBlock x:Name="TgSub" Style="{StaticResource RowSub}"/>
                      </StackPanel>
                      <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,8,0">
                        <ToggleButton x:Name="TgSw" Style="{StaticResource Switch}" Margin="0,0,6,0"/>
                        <Button x:Name="TgNav" Style="{StaticResource Chrome}" Content="&#xE76C;"/>
                      </StackPanel>
                    </Grid>
                  </Border>
                  <Border Style="{StaticResource Card}" Margin="0,10,0,0">
                    <Grid>
                      <Border Style="{StaticResource IconBox}"><TextBlock Text="&#xE768;" Style="{StaticResource IconGlyph}"/></Border>
                      <StackPanel VerticalAlignment="Center" Margin="58,0,0,0">
                        <TextBlock Text="Запуск с Windows" Style="{StaticResource RowTitle}"/>
                        <TextBlock Text="Защита включается при входе" Style="{StaticResource RowSub}"/>
                      </StackPanel>
                      <ToggleButton x:Name="AutoSw" Style="{StaticResource Switch}" HorizontalAlignment="Right" Margin="0,0,16,0"/>
                    </Grid>
                  </Border>
                </StackPanel>
              </ScrollViewer>

              <Popup x:Name="ProfilePop" Placement="Top" StaysOpen="False"
                     AllowsTransparency="True" PopupAnimation="Fade" VerticalOffset="-8">
                <Border Background="#F2131317" BorderBrush="#2A2A32" BorderThickness="1" CornerRadius="16" Padding="6">
                  <ListBox x:Name="ProfileList" Background="Transparent" BorderThickness="0" MaxHeight="280"
                           ScrollViewer.HorizontalScrollBarVisibility="Disabled" ScrollViewer.VerticalScrollBarVisibility="Hidden"
                           ItemContainerStyle="{StaticResource Item}"/>
                </Border>
              </Popup>

            </Grid>

            <!-- ================= НАСТРОЙКИ ================= -->
            <Grid x:Name="PageSet" Visibility="Collapsed">
              <ScrollViewer VerticalScrollBarVisibility="Hidden" HorizontalScrollBarVisibility="Disabled" Focusable="False">
                <StackPanel HorizontalAlignment="Center" Width="420" Margin="0,6,0,28">
                  <TextBlock Text="Настройки" FontSize="26" FontWeight="SemiBold" Foreground="#F4F4F5" Margin="4,0,0,0"/>
                  <Border Background="#1A1A20" CornerRadius="12" Padding="3" Margin="0,14,0,0">
                    <UniformGrid Columns="3">
                      <RadioButton x:Name="TabMain" GroupName="stab" Content="Основные" Style="{StaticResource Seg}" IsChecked="True"/>
                      <RadioButton x:Name="TabStyle" GroupName="stab" Content="Оформление" Style="{StaticResource Seg}"/>
                      <RadioButton x:Name="TabAbout" GroupName="stab" Content="О приложении" Style="{StaticResource Seg}"/>
                    </UniformGrid>
                  </Border>
                  <StackPanel x:Name="SetMain">

                  <TextBlock Text="ЯЗЫК" Style="{StaticResource Sec}"/>
                  <Border Style="{StaticResource Card}" Margin="0,8,0,0">
                    <Grid>
                      <Border Style="{StaticResource IconBox}"><TextBlock Text="&#xE775;" Style="{StaticResource IconGlyph}"/></Border>
                      <StackPanel VerticalAlignment="Center" Margin="58,0,0,0">
                        <TextBlock Text="Язык интерфейса" Style="{StaticResource RowTitle}"/>
                        <TextBlock Text="Авто или выбор вручную" Style="{StaticResource RowSub}"/>
                      </StackPanel>
                      <Border Background="#1A1A20" CornerRadius="10" Padding="2" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,12,0">
                        <StackPanel Orientation="Horizontal">
                          <RadioButton x:Name="RbLangRu" GroupName="lg" Tag="ru" Content="RU" Style="{StaticResource Seg}"/>
                          <RadioButton x:Name="RbLangEn" GroupName="lg" Tag="en" Content="EN" Style="{StaticResource Seg}"/>
                          <RadioButton x:Name="RbLangTr" GroupName="lg" Tag="tr" Content="TR" Style="{StaticResource Seg}"/>
                          <RadioButton x:Name="RbLangFa" GroupName="lg" Tag="fa" Content="FA" Style="{StaticResource Seg}"/>
                          <RadioButton x:Name="RbLangZh" GroupName="lg" Tag="zh" Content="中文" Style="{StaticResource Seg}"/>
                        </StackPanel>
                      </Border>
                    </Grid>
                  </Border>

                  <TextBlock Text="ЗАЩИТА" Style="{StaticResource Sec}"/>
                  <Border Style="{StaticResource Card}" Margin="0,8,0,0">
                    <Grid>
                      <Border Style="{StaticResource IconBox}"><TextBlock Text="&#xE7E8;" Style="{StaticResource IconGlyph}"/></Border>
                      <StackPanel VerticalAlignment="Center" Margin="58,0,0,0">
                        <TextBlock Text="Включать при запуске" Style="{StaticResource RowTitle}"/>
                        <TextBlock Text="Защита стартует вместе с программой" Style="{StaticResource RowSub}"/>
                      </StackPanel>
                      <ToggleButton x:Name="AutoConnSw" Style="{StaticResource Switch}" HorizontalAlignment="Right" Margin="0,0,16,0"/>
                    </Grid>
                  </Border>
                  <Border Style="{StaticResource Card}" Margin="0,8,0,0">
                    <Grid>
                      <Border Style="{StaticResource IconBox}"><TextBlock Text="&#xE7FC;" Style="{StaticResource IconGlyph}"/></Border>
                      <StackPanel VerticalAlignment="Center" Margin="58,0,0,0">
                        <TextBlock Text="Игровой фильтр" Style="{StaticResource RowTitle}"/>
                        <TextBlock Text="Порты 1024–65535" Style="{StaticResource RowSub}"/>
                      </StackPanel>
                      <Border Background="#1A1A20" CornerRadius="10" Padding="2" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,12,0">
                        <StackPanel Orientation="Horizontal">
                          <RadioButton x:Name="RbGOff" GroupName="gm" Content="Выкл" Style="{StaticResource Seg}"/>
                          <RadioButton x:Name="RbGAll" GroupName="gm" Content="TCP+UDP" Style="{StaticResource Seg}"/>
                          <RadioButton x:Name="RbGTcp" GroupName="gm" Content="TCP" Style="{StaticResource Seg}"/>
                          <RadioButton x:Name="RbGUdp" GroupName="gm" Content="UDP" Style="{StaticResource Seg}"/>
                        </StackPanel>
                      </Border>
                    </Grid>
                  </Border>
                  <Border Style="{StaticResource Card}" Margin="0,8,0,0">
                    <Grid>
                      <Border Style="{StaticResource IconBox}"><TextBlock Text="&#xE774;" Style="{StaticResource IconGlyph}"/></Border>
                      <StackPanel VerticalAlignment="Center" Margin="58,0,0,0">
                        <TextBlock Text="IPSet" Style="{StaticResource RowTitle}"/>
                        <TextBlock Text="Список адресов" Style="{StaticResource RowSub}"/>
                      </StackPanel>
                      <Border Background="#1A1A20" CornerRadius="10" Padding="2" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,12,0">
                        <StackPanel Orientation="Horizontal">
                          <RadioButton x:Name="RbAny" GroupName="ip" Content="Любой" Style="{StaticResource Seg}"/>
                          <RadioButton x:Name="RbLoaded" GroupName="ip" Content="Список" Style="{StaticResource Seg}"/>
                          <RadioButton x:Name="RbNone" GroupName="ip" Content="Выкл" Style="{StaticResource Seg}"/>
                        </StackPanel>
                      </Border>
                    </Grid>
                  </Border>

                  <Border Style="{StaticResource Card}" Margin="0,8,0,0">
                    <Grid>
                      <Border Style="{StaticResource IconBox}"><TextBlock Text="&#xE714;" Style="{StaticResource IconGlyph}"/></Border>
                      <StackPanel VerticalAlignment="Center" Margin="58,0,0,0">
                        <TextBlock Text="YouTube WS" Style="{StaticResource RowTitle}"/>
                        <TextBlock Text="Режим обхода googlevideo" Style="{StaticResource RowSub}"/>
                      </StackPanel>
                      <Border Background="#1A1A20" CornerRadius="10" Padding="2" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,12,0">
                        <StackPanel Orientation="Horizontal">
                          <RadioButton x:Name="RbYOff" GroupName="yt" Content="Выкл" Style="{StaticResource Seg}"/>
                          <RadioButton x:Name="RbYFake" GroupName="yt" Content="Fake" Style="{StaticResource Seg}"/>
                          <RadioButton x:Name="RbYDis" GroupName="yt" Content="Disorder" Style="{StaticResource Seg}"/>
                          <RadioButton x:Name="RbYDis2" GroupName="yt" Content="Dis. 2" Style="{StaticResource Seg}"/>
                        </StackPanel>
                      </Border>
                    </Grid>
                  </Border>
                  <Border Style="{StaticResource Card}" Margin="0,8,0,0">
                    <Grid>
                      <Border Style="{StaticResource IconBox}"><TextBlock Text="&#xEA18;" Style="{StaticResource IconGlyph}"/></Border>
                      <StackPanel VerticalAlignment="Center" Margin="58,0,0,0">
                        <TextBlock Text="Совместимость с античитами" Style="{StaticResource RowTitle}"/>
                        <TextBlock Text="Не выгружать драйвер при паузе (EAC)" Style="{StaticResource RowSub}"/>
                      </StackPanel>
                      <ToggleButton x:Name="KeepDrvSw" Style="{StaticResource Switch}" HorizontalAlignment="Right" Margin="0,0,16,0"/>
                    </Grid>
                  </Border>

                  <TextBlock Text="АВТОМАТИКА" Style="{StaticResource Sec}"/>
                  <Border Style="{StaticResource Card}" Margin="0,8,0,0">
                    <Grid>
                      <Border Style="{StaticResource IconBox}"><TextBlock Text="&#xE895;" Style="{StaticResource IconGlyph}"/></Border>
                      <StackPanel VerticalAlignment="Center" Margin="58,0,0,0">
                        <TextBlock Text="Авто-восстановление" Style="{StaticResource RowTitle}"/>
                        <TextBlock Text="Сменить профиль, если связь пропала" Style="{StaticResource RowSub}"/>
                      </StackPanel>
                      <ToggleButton x:Name="AutoHealSw" Style="{StaticResource Switch}" HorizontalAlignment="Right" Margin="0,0,16,0"/>
                    </Grid>
                  </Border>
                  <Border Style="{StaticResource Card}" Margin="0,8,0,0">
                    <Grid>
                      <Border Style="{StaticResource IconBox}"><TextBlock Text="&#xE916;" Style="{StaticResource IconGlyph}"/></Border>
                      <StackPanel VerticalAlignment="Center" Margin="58,0,0,0">
                        <TextBlock Text="Проверять каждые" Style="{StaticResource RowTitle}"/>
                        <TextBlock Text="Как часто смотреть, работает ли связь" Style="{StaticResource RowSub}"/>
                      </StackPanel>
                      <Border Background="#1A1A20" CornerRadius="10" Padding="2" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,12,0">
                        <StackPanel Orientation="Horizontal"><RadioButton x:Name="HealRb5" GroupName="heal" Content="5 м" Tag="5" Style="{StaticResource Seg}"/><RadioButton x:Name="HealRb15" GroupName="heal" Content="15 м" Tag="15" Style="{StaticResource Seg}"/><RadioButton x:Name="HealRb30" GroupName="heal" Content="30 м" Tag="30" Style="{StaticResource Seg}"/></StackPanel>
                      </Border>
                    </Grid>
                  </Border>
                  <Border Style="{StaticResource Card}" Margin="0,8,0,0">
                    <Grid>
                      <Border Style="{StaticResource IconBox}"><TextBlock Text="&#xE787;" Style="{StaticResource IconGlyph}"/></Border>
                      <StackPanel VerticalAlignment="Center" Margin="58,0,0,0">
                        <TextBlock Text="Таймер отключения" Style="{StaticResource RowTitle}"/>
                        <TextBlock Text="Выключить защиту через заданное время" Style="{StaticResource RowSub}"/>
                      </StackPanel>
                      <Border Background="#1A1A20" CornerRadius="10" Padding="2" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,12,0">
                        <StackPanel Orientation="Horizontal"><RadioButton x:Name="OffRb0" GroupName="offt" Content="Нет" Tag="0" Style="{StaticResource Seg}"/><RadioButton x:Name="OffRb60" GroupName="offt" Content="1 ч" Tag="60" Style="{StaticResource Seg}"/><RadioButton x:Name="OffRb120" GroupName="offt" Content="2 ч" Tag="120" Style="{StaticResource Seg}"/><RadioButton x:Name="OffRb240" GroupName="offt" Content="4 ч" Tag="240" Style="{StaticResource Seg}"/></StackPanel>
                      </Border>
                    </Grid>
                  </Border>
                  <Border Style="{StaticResource Card}" Margin="0,8,0,0">
                    <Grid>
                      <Border Style="{StaticResource IconBox}"><TextBlock Text="&#xEA8F;" Style="{StaticResource IconGlyph}"/></Border>
                      <StackPanel VerticalAlignment="Center" Margin="58,0,0,0">
                        <TextBlock Text="Уведомления" Style="{StaticResource RowTitle}"/>
                        <TextBlock Text="Показывать подсказки из трея" Style="{StaticResource RowSub}"/>
                      </StackPanel>
                      <ToggleButton x:Name="NotifySw" Style="{StaticResource Switch}" HorizontalAlignment="Right" Margin="0,0,16,0"/>
                    </Grid>
                  </Border>
                  <Border Style="{StaticResource Card}" Margin="0,8,0,0">
                    <Grid>
                      <Border Style="{StaticResource IconBox}"><TextBlock Text="&#xE765;" Style="{StaticResource IconGlyph}"/></Border>
                      <StackPanel VerticalAlignment="Center" Margin="58,0,0,0">
                        <TextBlock Text="Горячая клавиша" Style="{StaticResource RowTitle}"/>
                        <TextBlock Text="Ctrl + Alt + G — включить / выключить" Style="{StaticResource RowSub}"/>
                      </StackPanel>
                      <ToggleButton x:Name="HotkeySw" Style="{StaticResource Switch}" HorizontalAlignment="Right" Margin="0,0,16,0"/>
                    </Grid>
                  </Border>
                  <Border Style="{StaticResource Card}" Margin="0,8,0,0">
                    <Grid>
                      <Border Style="{StaticResource IconBox}"><TextBlock Text="&#xE718;" Style="{StaticResource IconGlyph}"/></Border>
                      <StackPanel VerticalAlignment="Center" Margin="58,0,0,0">
                        <TextBlock Text="Поверх всех окон" Style="{StaticResource RowTitle}"/>
                        <TextBlock Text="Окно всегда сверху" Style="{StaticResource RowSub}"/>
                      </StackPanel>
                      <ToggleButton x:Name="TopSw" Style="{StaticResource Switch}" HorizontalAlignment="Right" Margin="0,0,16,0"/>
                    </Grid>
                  </Border>

                  <TextBlock Text="ОКНО" Style="{StaticResource Sec}"/>
                                    <Border Style="{StaticResource Card}" Margin="0,8,0,0">
                    <Grid>
                      <Border Style="{StaticResource IconBox}"><TextBlock Text="&#xE8BB;" Style="{StaticResource IconGlyph}"/></Border>
                      <StackPanel VerticalAlignment="Center" Margin="58,0,0,0">
                        <TextBlock Text="При закрытии окна" Style="{StaticResource RowTitle}"/>
                        <TextBlock Text="Свернуть или выйти" Style="{StaticResource RowSub}"/>
                      </StackPanel>
                      <Border Background="#1A1A20" CornerRadius="10" Padding="2" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,12,0">
                        <StackPanel Orientation="Horizontal">
                          <RadioButton x:Name="RbTray" GroupName="cl" Content="В трей" Style="{StaticResource Seg}"/>
                          <RadioButton x:Name="RbExit" GroupName="cl" Content="Выход" Style="{StaticResource Seg}"/>
                        </StackPanel>
                      </Border>
                    </Grid>
                  </Border>

                  <TextBlock x:Name="SecTg" Text="TELEGRAM" Style="{StaticResource Sec}"/>
                  <Button x:Name="BtnTgPage" Style="{StaticResource Flat}" Margin="0,8,0,0">
                    <StackPanel Orientation="Horizontal">
                      <TextBlock Text="&#xE724;" FontFamily="Segoe MDL2 Assets" FontSize="15" Foreground="#4DA3FF" Width="30" VerticalAlignment="Center"/>
                      <TextBlock Text="Telegram прокси: ссылка и настройки" Foreground="#F4F4F5" VerticalAlignment="Center"/>
                    </StackPanel>
                  </Button>

                  <TextBlock Text="ДАННЫЕ" Style="{StaticResource Sec}"/>
                  <Button x:Name="BtnExport" Style="{StaticResource Flat}" Margin="0,8,0,0">
                    <StackPanel Orientation="Horizontal">
                      <TextBlock Text="&#xE74E;" FontFamily="Segoe MDL2 Assets" FontSize="15" Foreground="#4DA3FF" Width="30" VerticalAlignment="Center"/>
                      <TextBlock Text="Сохранить настройки в файл" Foreground="#F4F4F5" VerticalAlignment="Center"/>
                    </StackPanel>
                  </Button>
                  <Button x:Name="BtnImport" Style="{StaticResource Flat}" Margin="0,8,0,0">
                    <StackPanel Orientation="Horizontal">
                      <TextBlock Text="&#xE8E5;" FontFamily="Segoe MDL2 Assets" FontSize="15" Foreground="#4DA3FF" Width="30" VerticalAlignment="Center"/>
                      <TextBlock Text="Загрузить настройки из файла" Foreground="#F4F4F5" VerticalAlignment="Center"/>
                    </StackPanel>
                  </Button>
                  <Button x:Name="BtnDomains" Style="{StaticResource Flat}" Margin="0,8,0,0">
                    <StackPanel Orientation="Horizontal">
                      <TextBlock Text="&#xE70F;" FontFamily="Segoe MDL2 Assets" FontSize="15" Foreground="#4DA3FF" Width="30" VerticalAlignment="Center"/>
                      <TextBlock Text="Свои домены" Foreground="#F4F4F5" VerticalAlignment="Center"/>
                    </StackPanel>
                  </Button>
                  <Button x:Name="BtnData" Style="{StaticResource Flat}" Margin="0,8,0,0">
                    <StackPanel Orientation="Horizontal">
                      <TextBlock Text="&#xE838;" FontFamily="Segoe MDL2 Assets" FontSize="15" Foreground="#4DA3FF" Width="30" VerticalAlignment="Center"/>
                      <TextBlock Text="Папка с данными" Foreground="#F4F4F5" VerticalAlignment="Center"/>
                    </StackPanel>
                  </Button>
                  <Button x:Name="BtnApp" Style="{StaticResource Flat}" Margin="0,8,0,0">
                    <StackPanel Orientation="Horizontal">
                      <TextBlock Text="&#xE838;" FontFamily="Segoe MDL2 Assets" FontSize="15" Foreground="#4DA3FF" Width="30" VerticalAlignment="Center"/>
                      <TextBlock Text="Папка программы" Foreground="#F4F4F5" VerticalAlignment="Center"/>
                    </StackPanel>
                  </Button>
                  <Button x:Name="BtnLog" Style="{StaticResource Flat}" Margin="0,8,0,0">
                    <StackPanel Orientation="Horizontal">
                      <TextBlock Text="&#xE8A5;" FontFamily="Segoe MDL2 Assets" FontSize="15" Foreground="#4DA3FF" Width="30" VerticalAlignment="Center"/>
                      <TextBlock Text="Журнал ошибок" Foreground="#F4F4F5" VerticalAlignment="Center"/>
                    </StackPanel>
                  </Button>
                  <Button x:Name="BtnReset" Style="{StaticResource Flat}" Margin="0,8,0,0">
                    <StackPanel Orientation="Horizontal">
                      <TextBlock Text="&#xE72C;" FontFamily="Segoe MDL2 Assets" FontSize="15" Foreground="#FF5C6C" Width="30" VerticalAlignment="Center"/>
                      <TextBlock Text="Сбросить настройки" Foreground="#FF8C98" VerticalAlignment="Center"/>
                    </StackPanel>
                  </Button>
                  </StackPanel>
                  <StackPanel x:Name="SetStyle" Visibility="Collapsed">
                  <TextBlock Text="ЦВЕТА" Style="{StaticResource Sec}"/>
                  <Border Style="{StaticResource Card}" Margin="0,8,0,0">
                    <Grid>
                      <Border Style="{StaticResource IconBox}"><TextBlock Text="&#xE790;" Style="{StaticResource IconGlyph}"/></Border>
                      <StackPanel VerticalAlignment="Center" Margin="58,0,0,0">
                        <TextBlock Text="Цвет акцента" Style="{StaticResource RowTitle}"/>
                        <TextBlock Text="Нужен перезапуск" Style="{StaticResource RowSub}"/>
                      </StackPanel>
                      <Border HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,10,0">
                        <StackPanel Orientation="Horizontal">
                          <RadioButton x:Name="Sw_blue" GroupName="acc" Style="{StaticResource Swatch}"/>
                          <RadioButton x:Name="Sw_cyan" GroupName="acc" Style="{StaticResource Swatch}"/>
                          <RadioButton x:Name="Sw_teal" GroupName="acc" Style="{StaticResource Swatch}"/>
                          <RadioButton x:Name="Sw_green" GroupName="acc" Style="{StaticResource Swatch}"/>
                          <RadioButton x:Name="Sw_gold" GroupName="acc" Style="{StaticResource Swatch}"/>
                          <RadioButton x:Name="Sw_orange" GroupName="acc" Style="{StaticResource Swatch}"/>
                          <RadioButton x:Name="Sw_pink" GroupName="acc" Style="{StaticResource Swatch}"/>
                          <RadioButton x:Name="Sw_crimson" GroupName="acc" Style="{StaticResource Swatch}"/>
                          <RadioButton x:Name="Sw_violet" GroupName="acc" Style="{StaticResource Swatch}"/>
                        </StackPanel>
                      </Border>
                    </Grid>
                  </Border>
                  <Border Style="{StaticResource Card}" Margin="0,8,0,0">
                    <Grid>
                      <Border Style="{StaticResource IconBox}"><TextBlock Text="&#xE8B9;" Style="{StaticResource IconGlyph}"/></Border>
                      <StackPanel VerticalAlignment="Center" Margin="58,0,0,0">
                        <TextBlock Text="Фон окна" Style="{StaticResource RowTitle}"/>
                        <TextBlock Text="Тон космоса" Style="{StaticResource RowSub}"/>
                      </StackPanel>
                      <Border Background="#1A1A20" CornerRadius="10" Padding="2" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,12,0">
                        <StackPanel Orientation="Horizontal">
                          <RadioButton x:Name="RbBgNight" GroupName="bg" Tag="night" Content="Ночь" Style="{StaticResource Seg}"/>
                          <RadioButton x:Name="RbBgDeep" GroupName="bg" Tag="deep" Content="Глубина" Style="{StaticResource Seg}"/>
                          <RadioButton x:Name="RbBgBlack" GroupName="bg" Tag="black" Content="Чёрный" Style="{StaticResource Seg}"/>
                        </StackPanel>
                      </Border>
                    </Grid>
                  </Border>
                  <Border Style="{StaticResource Card}" Margin="0,8,0,0">
                    <Grid>
                      <Border Style="{StaticResource IconBox}"><TextBlock Text="&#xE7B3;" Style="{StaticResource IconGlyph}"/></Border>
                      <StackPanel VerticalAlignment="Center" Margin="58,0,0,0">
                        <TextBlock Text="Прозрачность окна" Style="{StaticResource RowTitle}"/>
                        <TextBlock Text="Насколько видно рабочий стол" Style="{StaticResource RowSub}"/>
                      </StackPanel>
                      <Border Background="#1A1A20" CornerRadius="10" Padding="2" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,12,0">
                        <StackPanel Orientation="Horizontal">
                          <RadioButton x:Name="RbOp100" GroupName="op" Tag="100" Content="100" Style="{StaticResource Seg}"/>
                          <RadioButton x:Name="RbOp90" GroupName="op" Tag="90" Content="90" Style="{StaticResource Seg}"/>
                          <RadioButton x:Name="RbOp80" GroupName="op" Tag="80" Content="80" Style="{StaticResource Seg}"/>
                          <RadioButton x:Name="RbOp70" GroupName="op" Tag="70" Content="70" Style="{StaticResource Seg}"/>
                        </StackPanel>
                      </Border>
                    </Grid>
                  </Border>
                  <Border Style="{StaticResource Card}" Margin="0,8,0,0">
                    <Grid>
                      <Border Style="{StaticResource IconBox}"><TextBlock Text="&#xE706;" Style="{StaticResource IconGlyph}"/></Border>
                      <StackPanel VerticalAlignment="Center" Margin="58,0,0,0">
                        <TextBlock Text="Фон" Style="{StaticResource RowTitle}"/>
                        <TextBlock Text="Стиль космоса" Style="{StaticResource RowSub}"/>
                      </StackPanel>
                      <Border Background="#1A1A20" CornerRadius="10" Padding="2" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,12,0">
                        <StackPanel Orientation="Horizontal">
                          <RadioButton x:Name="RbSceneMin" GroupName="scene" Tag="min" Content="Минимал" Style="{StaticResource Seg}"/>
                          <RadioButton x:Name="RbSceneSpace" GroupName="scene" Tag="space" Content="Космос" Style="{StaticResource Seg}"/>
                        </StackPanel>
                      </Border>
                    </Grid>
                  </Border>
                  <Border Style="{StaticResource Card}" Margin="0,8,0,0">
                    <Grid>
                      <Border Style="{StaticResource IconBox}"><TextBlock Text="&#xE706;" Style="{StaticResource IconGlyph}"/></Border>
                      <StackPanel VerticalAlignment="Center" Margin="58,0,0,0">
                        <TextBlock Text="Яркость космоса" Style="{StaticResource RowTitle}"/>
                        <TextBlock Text="Контраст фоновой сцены" Style="{StaticResource RowSub}"/>
                      </StackPanel>
                      <Border Background="#1A1A20" CornerRadius="10" Padding="2" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,12,0">
                        <StackPanel Orientation="Horizontal">
                          <RadioButton x:Name="RbBrDim" GroupName="br" Tag="dim" Content="Тускло" Style="{StaticResource Seg}"/>
                          <RadioButton x:Name="RbBrNorm" GroupName="br" Tag="normal" Content="Норма" Style="{StaticResource Seg}"/>
                          <RadioButton x:Name="RbBrHigh" GroupName="br" Tag="bright" Content="Ярко" Style="{StaticResource Seg}"/>
                        </StackPanel>
                      </Border>
                    </Grid>
                  </Border>
                  <Border Style="{StaticResource Card}" Margin="0,8,0,0">
                    <Grid>
                      <Border Style="{StaticResource IconBox}"><TextBlock Text="&#xE80A;" Style="{StaticResource IconGlyph}"/></Border>
                      <StackPanel VerticalAlignment="Center" Margin="58,0,0,0">
                        <TextBlock Text="Стиль карточек" Style="{StaticResource RowTitle}"/>
                        <TextBlock Text="Плотность подложки блоков" Style="{StaticResource RowSub}"/>
                      </StackPanel>
                      <Border Background="#1A1A20" CornerRadius="10" Padding="2" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,12,0">
                        <StackPanel Orientation="Horizontal">
                          <RadioButton x:Name="RbCsGlass" GroupName="cs" Tag="glass" Content="Стекло" Style="{StaticResource Seg}"/>
                          <RadioButton x:Name="RbCsDark" GroupName="cs" Tag="dark" Content="Тёмные" Style="{StaticResource Seg}"/>
                          <RadioButton x:Name="RbCsClear" GroupName="cs" Tag="clear" Content="Лёгкие" Style="{StaticResource Seg}"/>
                        </StackPanel>
                      </Border>
                    </Grid>
                  </Border>
                  <Border Style="{StaticResource Card}" Margin="0,8,0,0">
                    <Grid>
                      <Border Style="{StaticResource IconBox}"><TextBlock Text="&#xE739;" Style="{StaticResource IconGlyph}"/></Border>
                      <StackPanel VerticalAlignment="Center" Margin="58,0,0,0">
                        <TextBlock Text="Рамка окна" Style="{StaticResource RowTitle}"/>
                        <TextBlock Text="Обводка по контуру" Style="{StaticResource RowSub}"/>
                      </StackPanel>
                      <Border Background="#1A1A20" CornerRadius="10" Padding="2" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,12,0">
                        <StackPanel Orientation="Horizontal">
                          <RadioButton x:Name="RbWbNorm" GroupName="wb" Tag="normal" Content="Обычная" Style="{StaticResource Seg}"/>
                          <RadioButton x:Name="RbWbAcc" GroupName="wb" Tag="accent" Content="Акцент" Style="{StaticResource Seg}"/>
                          <RadioButton x:Name="RbWbOff" GroupName="wb" Tag="none" Content="Нет" Style="{StaticResource Seg}"/>
                        </StackPanel>
                      </Border>
                    </Grid>
                  </Border>
                  <Border Style="{StaticResource Card}" Margin="0,8,0,0">
                    <Grid>
                      <Border Style="{StaticResource IconBox}"><TextBlock Text="&#xE706;" Style="{StaticResource IconGlyph}"/></Border>
                      <StackPanel VerticalAlignment="Center" Margin="58,0,0,0">
                        <TextBlock Text="Туманности" Style="{StaticResource RowTitle}"/>
                        <TextBlock Text="Цветные облака на фоне" Style="{StaticResource RowSub}"/>
                      </StackPanel>
                      <Border Background="#1A1A20" CornerRadius="10" Padding="2" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,12,0">
                        <StackPanel Orientation="Horizontal">
                          <RadioButton x:Name="RbNbOff" GroupName="nb" Tag="off" Content="Выкл" Style="{StaticResource Seg}"/>
                          <RadioButton x:Name="RbNbSoft" GroupName="nb" Tag="soft" Content="Мягко" Style="{StaticResource Seg}"/>
                          <RadioButton x:Name="RbNbNorm" GroupName="nb" Tag="normal" Content="Ярко" Style="{StaticResource Seg}"/>
                        </StackPanel>
                      </Border>
                    </Grid>
                  </Border>
                  <TextBlock Text="ГРАФИКА" Style="{StaticResource Sec}"/>
                  <Border Style="{StaticResource Card}" Margin="0,8,0,0">
                    <Grid>
                      <Border Style="{StaticResource IconBox}"><TextBlock Text="&#xE734;" Style="{StaticResource IconGlyph}"/></Border>
                      <StackPanel VerticalAlignment="Center" Margin="58,0,0,0">
                        <TextBlock Text="Космос на фоне" Style="{StaticResource RowTitle}"/>
                        <TextBlock Text="Анимация звёзд" Style="{StaticResource RowSub}"/>
                      </StackPanel>
                      <ToggleButton x:Name="StarsSw" Style="{StaticResource Switch}" HorizontalAlignment="Right" Margin="0,0,16,0"/>
                    </Grid>
                  </Border>
                  <Border Style="{StaticResource Card}" Margin="0,8,0,0">
                    <Grid>
                      <Border Style="{StaticResource IconBox}"><TextBlock Text="&#xE735;" Style="{StaticResource IconGlyph}"/></Border>
                      <StackPanel VerticalAlignment="Center" Margin="58,0,0,0">
                        <TextBlock Text="Количество звёзд" Style="{StaticResource RowTitle}"/>
                        <TextBlock Text="Больше — красивее" Style="{StaticResource RowSub}"/>
                      </StackPanel>
                      <Border Background="#1A1A20" CornerRadius="10" Padding="2" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,12,0">
                        <StackPanel Orientation="Horizontal">
                          <RadioButton x:Name="RbScLow" GroupName="sc" Tag="low" Content="Мало" Style="{StaticResource Seg}"/>
                          <RadioButton x:Name="RbScMid" GroupName="sc" Tag="mid" Content="Средне" Style="{StaticResource Seg}"/>
                          <RadioButton x:Name="RbScHigh" GroupName="sc" Tag="high" Content="Много" Style="{StaticResource Seg}"/>
                        </StackPanel>
                      </Border>
                    </Grid>
                  </Border>
                  <Border Style="{StaticResource Card}" Margin="0,8,0,0">
                    <Grid>
                      <Border Style="{StaticResource IconBox}"><TextBlock Text="&#xE774;" Style="{StaticResource IconGlyph}"/></Border>
                      <StackPanel VerticalAlignment="Center" Margin="58,0,0,0">
                        <TextBlock Text="Спутники" Style="{StaticResource RowTitle}"/>
                        <TextBlock Text="Пролетают по небу" Style="{StaticResource RowSub}"/>
                      </StackPanel>
                      <ToggleButton x:Name="SatSw" Style="{StaticResource Switch}" HorizontalAlignment="Right" Margin="0,0,16,0"/>
                    </Grid>
                  </Border>
                  <Border Style="{StaticResource Card}" Margin="0,8,0,0">
                    <Grid>
                      <Border Style="{StaticResource IconBox}"><TextBlock Text="&#xE81E;" Style="{StaticResource IconGlyph}"/></Border>
                      <StackPanel VerticalAlignment="Center" Margin="58,0,0,0">
                        <TextBlock Text="Падающие звёзды" Style="{StaticResource RowTitle}"/>
                        <TextBlock Text="Изредка, по диагонали" Style="{StaticResource RowSub}"/>
                      </StackPanel>
                      <ToggleButton x:Name="ShootSw" Style="{StaticResource Switch}" HorizontalAlignment="Right" Margin="0,0,16,0"/>
                    </Grid>
                  </Border>
                  <Border Style="{StaticResource Card}" Margin="0,8,0,0">
                    <Grid>
                      <Border Style="{StaticResource IconBox}"><TextBlock Text="&#xE895;" Style="{StaticResource IconGlyph}"/></Border>
                      <StackPanel VerticalAlignment="Center" Margin="58,0,0,0">
                        <TextBlock Text="Парение спутника" Style="{StaticResource RowTitle}"/>
                        <TextBlock Text="Спутник на главной плавно покачивается" Style="{StaticResource RowSub}"/>
                      </StackPanel>
                      <ToggleButton x:Name="OrbitSw" Style="{StaticResource Switch}" HorizontalAlignment="Right" Margin="0,0,16,0"/>
                    </Grid>
                  </Border>
                  <Border Style="{StaticResource Card}" Margin="0,8,0,0">
                    <Grid>
                      <Border Style="{StaticResource IconBox}"><TextBlock Text="&#xE8B0;" Style="{StaticResource IconGlyph}"/></Border>
                      <StackPanel VerticalAlignment="Center" Margin="58,0,0,0">
                        <TextBlock Text="Параллакс за курсором" Style="{StaticResource RowTitle}"/>
                        <TextBlock Text="Смещение слоёв космоса за мышкой" Style="{StaticResource RowSub}"/>
                      </StackPanel>
                      <ToggleButton x:Name="ParSw" Style="{StaticResource Switch}" HorizontalAlignment="Right" Margin="0,0,16,0"/>
                    </Grid>
                  </Border>
                  <Border Style="{StaticResource Card}" Margin="0,8,0,0">
                    <Grid>
                      <Border Style="{StaticResource IconBox}"><TextBlock Text="&#xE769;" Style="{StaticResource IconGlyph}"/></Border>
                      <StackPanel VerticalAlignment="Center" Margin="58,0,0,0">
                        <TextBlock Text="Пауза при перекрытии" Style="{StaticResource RowTitle}"/>
                        <TextBlock Text="0% GPU, если окно закрыто другим окном" Style="{StaticResource RowSub}"/>
                      </StackPanel>
                      <ToggleButton x:Name="PauseOccSw" Style="{StaticResource Switch}" HorizontalAlignment="Right" Margin="0,0,16,0"/>
                    </Grid>
                  </Border>
                  <Border Style="{StaticResource Card}" Margin="0,8,0,0">
                    <Grid>
                      <Border Style="{StaticResource IconBox}"><TextBlock Text="&#xE8A0;" Style="{StaticResource IconGlyph}"/></Border>
                      <StackPanel VerticalAlignment="Center" Margin="58,0,0,0">
                        <TextBlock Text="Плавные переходы" Style="{StaticResource RowTitle}"/>
                        <TextBlock Text="Появление страниц" Style="{StaticResource RowSub}"/>
                      </StackPanel>
                      <ToggleButton x:Name="PageAnimSw" Style="{StaticResource Switch}" HorizontalAlignment="Right" Margin="0,0,16,0"/>
                    </Grid>
                  </Border>
                  <Border Style="{StaticResource Card}" Margin="0,8,0,0">
                    <Grid>
                      <Border Style="{StaticResource IconBox}"><TextBlock Text="&#xE916;" Style="{StaticResource IconGlyph}"/></Border>
                      <StackPanel VerticalAlignment="Center" Margin="58,0,0,0">
                        <TextBlock Text="Кадров в секунду" Style="{StaticResource RowTitle}"/>
                        <TextBlock Text="Ниже — меньше нагрузка" Style="{StaticResource RowSub}"/>
                      </StackPanel>
                      <Border Background="#1A1A20" CornerRadius="10" Padding="2" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,12,0">
                        <StackPanel Orientation="Horizontal">
                          <RadioButton x:Name="RbFps15" GroupName="fp" Tag="15" Content="15" Style="{StaticResource Seg}"/>
                          <RadioButton x:Name="RbFps20" GroupName="fp" Tag="20" Content="20" Style="{StaticResource Seg}"/>
                          <RadioButton x:Name="RbFps30" GroupName="fp" Tag="30" Content="30" Style="{StaticResource Seg}"/>
                          <RadioButton x:Name="RbFps60" GroupName="fp" Tag="60" Content="60" Style="{StaticResource Seg}"/>
                        </StackPanel>
                      </Border>
                    </Grid>
                  </Border>
                  <Border x:Name="RestartCard" Style="{StaticResource Card}" Margin="0,14,0,0" Visibility="Collapsed">
                    <Grid>
                      <StackPanel VerticalAlignment="Center" Margin="16,0,0,0">
                        <TextBlock Text="Нужен перезапуск" Style="{StaticResource RowTitle}"/>
                        <TextBlock Text="Цвет или частота кадров изменились" Style="{StaticResource RowSub}"/>
                      </StackPanel>
                      <Button x:Name="BtnRestart" Style="{StaticResource Pill}" Content="Перезапустить" HorizontalAlignment="Right" Margin="0,0,14,0"/>
                    </Grid>
                  </Border>
                  </StackPanel>
                  <StackPanel x:Name="SetAbout" Visibility="Collapsed">
                  <Border Style="{StaticResource Card}" Height="Auto" Margin="0,8,0,0" Padding="16,14,16,16">
                    <StackPanel>
                      <StackPanel Orientation="Horizontal">
                        <Image x:Name="AboutLogo" Width="52" Height="52"/>
                        <StackPanel VerticalAlignment="Center" Margin="14,0,0,0">
                          <TextBlock Text="Genesys" Foreground="#F4F4F5" FontSize="20" FontWeight="SemiBold"/>
                          <TextBlock x:Name="AboutVer" Style="{StaticResource RowSub}"/>
                        </StackPanel>
                      </StackPanel>
                      <TextBlock Text="Простая программа для обхода блокировок Discord, YouTube и других сервисов, со встроенным Telegram-прокси. Интерфейс, установщик и оболочка Genesys написаны с нуля." Style="{StaticResource RowSub}" TextWrapping="Wrap" FontSize="12.5" Margin="0,14,0,0"/>
                    </StackPanel>
                  </Border>
                  <TextBlock Text="ЧТО НОВОГО В 1.0 (v9g1)" Style="{StaticResource Sec}"/>
                  <Border Style="{StaticResource Card}" Height="Auto" Margin="0,8,0,0" Padding="16,12,16,12">
                    <TextBlock Foreground="#A8B4C4" FontSize="12" LineHeight="19" TextWrapping="Wrap" Text="• Релиз 1.0 (v9g1): оптимизированы запуск, ОЗУ и 0% GPU при перекрытии окна&#10;• Тёмное меню трея в цветах выбранной темы + кнопка закрепления поверх окон&#10;• Мультиязычность: Русский, English, Türkçe, فارسی (RTL), 简体中文&#10;• Быстрый автоподбор стратегий с приоритетом популярных профилей&#10;• Режим совместимости с античитами (EAC) — драйвер WinDivert не выгружается при паузе&#10;• Расширенное оформление: 9 цветов акцента, стиль карточек, рамка окна, яркость космоса и параллакс"/>
                  </Border>
                  <TextBlock Text="ИСПОЛЬЗУЕМЫЕ РАБОТЫ" Style="{StaticResource Sec}"/>
                  <Border Style="{StaticResource Card}" Height="Auto" Margin="0,8,0,0" Padding="16,2,16,16">
                    <StackPanel>
                      <TextBlock Text="Flowseal" Foreground="#F4F4F5" FontSize="14" FontWeight="SemiBold" Margin="0,12,0,0"/>
                      <TextBlock Text="zapret-discord-youtube 2.0: готовые профили и сборка движка обхода (zapret2), а также TgWsProxy: Telegram-прокси через WebSocket (MIT)." Style="{StaticResource RowSub}" TextWrapping="Wrap" FontSize="12"/>
                      <TextBlock Text="bol-van (bolvan)" Foreground="#F4F4F5" FontSize="14" FontWeight="SemiBold" Margin="0,12,0,0"/>
                      <TextBlock Text="zapret2: движок winws2 (Lua-стратегии) и методы обхода DPI, на которых построен весь обход блокировок в Genesys." Style="{StaticResource RowSub}" TextWrapping="Wrap" FontSize="12"/>
                      <TextBlock Text="basil00" Foreground="#F4F4F5" FontSize="14" FontWeight="SemiBold" Margin="0,12,0,0"/>
                      <TextBlock Text="WinDivert: драйвер перехвата сетевых пакетов в Windows, который использует winws2." Style="{StaticResource RowSub}" TextWrapping="Wrap" FontSize="12"/>
                    </StackPanel>
                  </Border>
                  <TextBlock Text="ССЫЛКИ" Style="{StaticResource Sec}"/>
                  <Button x:Name="LnkFlowseal" Style="{StaticResource Flat}" Margin="0,8,0,0">
                    <StackPanel Orientation="Horizontal">
                      <TextBlock Text="&#xE71B;" FontFamily="Segoe MDL2 Assets" FontSize="15" Foreground="#4DA3FF" Width="30" VerticalAlignment="Center"/>
                      <TextBlock Text="Flowseal на GitHub" Foreground="#F4F4F5" VerticalAlignment="Center"/>
                    </StackPanel>
                  </Button>
                  <Button x:Name="LnkBolvan" Style="{StaticResource Flat}" Margin="0,8,0,0">
                    <StackPanel Orientation="Horizontal">
                      <TextBlock Text="&#xE71B;" FontFamily="Segoe MDL2 Assets" FontSize="15" Foreground="#4DA3FF" Width="30" VerticalAlignment="Center"/>
                      <TextBlock Text="bol-van / zapret на GitHub" Foreground="#F4F4F5" VerticalAlignment="Center"/>
                    </StackPanel>
                  </Button>
                  <Button x:Name="LnkDivert" Style="{StaticResource Flat}" Margin="0,8,0,0">
                    <StackPanel Orientation="Horizontal">
                      <TextBlock Text="&#xE71B;" FontFamily="Segoe MDL2 Assets" FontSize="15" Foreground="#4DA3FF" Width="30" VerticalAlignment="Center"/>
                      <TextBlock Text="WinDivert на GitHub" Foreground="#F4F4F5" VerticalAlignment="Center"/>
                    </StackPanel>
                  </Button>
                  <TextBlock Text="Все права на указанные работы принадлежат их авторам. Genesys — независимый проект и не связан с ними." Foreground="#4A5568" FontSize="11" TextWrapping="Wrap" Margin="4,16,4,0"/>
                  </StackPanel>
                  <TextBlock x:Name="VerText" FontSize="11" Foreground="#4A5568" HorizontalAlignment="Center" Margin="0,22,0,0"/>
                </StackPanel>
              </ScrollViewer>
            </Grid>

            <!-- ================= TELEGRAM ================= -->
            <Grid x:Name="PageDiag" Visibility="Collapsed">
              <ScrollViewer VerticalScrollBarVisibility="Hidden" HorizontalScrollBarVisibility="Disabled" Focusable="False">
                <StackPanel HorizontalAlignment="Center" Width="420" Margin="0,6,0,28">
                  <TextBlock Text="Диагностика" FontSize="26" FontWeight="SemiBold" Foreground="#F4F4F5" Margin="4,0,0,0"/>
                  <TextBlock Text="Проверка системы, связи и журнал событий" FontSize="12.5" Foreground="#6B7688" Margin="4,4,0,8"/>

                  <Border Style="{StaticResource Card}" Height="Auto" Margin="0,10,0,0" Padding="16,12,16,14">
                    <StackPanel>
                      <Grid>
                        <TextBlock Text="Система" Style="{StaticResource RowTitle}" VerticalAlignment="Center"/>
                        <Button x:Name="BtnDiagRun" Style="{StaticResource Pill}" Content="Проверить" HorizontalAlignment="Right"/>
                      </Grid>
                      <StackPanel x:Name="DiagList" Margin="0,6,0,0"/>
                      <StackPanel Orientation="Horizontal" Margin="0,12,0,0">
                        <Button x:Name="BtnKillSvc" Style="{StaticResource PillDim}" Content="Удалить службу zapret" Margin="0,0,8,0" Visibility="Collapsed"/>
                        <Button x:Name="BtnFlushDns" Style="{StaticResource PillDim}" Content="Сбросить DNS-кэш" Margin="0,0,8,0"/>
                        <Button x:Name="BtnUnloadWd" Style="{StaticResource PillDim}" Content="Выгрузить WinDivert"/>
                      </StackPanel>
                    </StackPanel>
                  </Border>

                  <Border Style="{StaticResource Card}" Height="Auto" Margin="0,8,0,0" Padding="16,12,16,14">
                    <StackPanel>
                      <Grid>
                        <TextBlock Text="Связь" Style="{StaticResource RowTitle}" VerticalAlignment="Center"/>
                        <Button x:Name="BtnConnRun" Style="{StaticResource Pill}" Content="Проверить" HorizontalAlignment="Right"/>
                      </Grid>
                      <TextBlock x:Name="ConnList" Foreground="#A8B4C4" FontSize="12.5" LineHeight="19" TextWrapping="Wrap" Margin="0,8,0,0" Text="Нажмите «Проверить», чтобы открыть список адресов"/>
                      <Button x:Name="BtnDiagTargets" Style="{StaticResource PillDim}" Content="Свои адреса для проверки" HorizontalAlignment="Left" Margin="0,12,0,0"/>
                    </StackPanel>
                  </Border>

                  <Border Style="{StaticResource Card}" Height="Auto" Margin="0,8,0,0" Padding="16,12,16,14">
                    <StackPanel>
                      <Grid>
                        <TextBlock Text="Последний автоподбор" Style="{StaticResource RowTitle}" VerticalAlignment="Center"/>
                      </Grid>
                      <TextBlock x:Name="ScanText" Foreground="#A8B4C4" FontSize="12.5" LineHeight="19" TextWrapping="Wrap" Margin="0,8,0,0"/>
                    </StackPanel>
                  </Border>

                  <Border Style="{StaticResource Card}" Height="Auto" Margin="0,8,0,0" Padding="16,12,16,14">
                    <StackPanel>
                      <TextBlock Text="Статистика" Style="{StaticResource RowTitle}"/>
                      <TextBlock x:Name="StatsText" Foreground="#A8B4C4" FontSize="12.5" TextWrapping="Wrap" Margin="0,8,0,0"/>
                      <Button x:Name="BtnStatReset" Style="{StaticResource PillDim}" Content="Сбросить" HorizontalAlignment="Left" Margin="0,12,0,0"/>
                    </StackPanel>
                  </Border>

                  <Border Style="{StaticResource Card}" Height="Auto" Margin="0,8,0,0" Padding="16,12,16,14">
                    <StackPanel>
                      <TextBlock Text="Журнал событий" Style="{StaticResource RowTitle}"/>
                      <TextBox x:Name="EvtBox" Style="{StaticResource Field}" Height="150" IsReadOnly="True" AcceptsReturn="True" TextWrapping="Wrap" VerticalContentAlignment="Top" VerticalScrollBarVisibility="Auto" Margin="0,8,0,0"/>
                      <StackPanel Orientation="Horizontal" Margin="0,12,0,0">
                        <Button x:Name="BtnEvtCopy" Style="{StaticResource PillDim}" Content="Копировать" Margin="0,0,8,0"/>
                        <Button x:Name="BtnEvtClear" Style="{StaticResource PillDim}" Content="Очистить"/>
                      </StackPanel>
                    </StackPanel>
                  </Border>
                </StackPanel>
              </ScrollViewer>
            </Grid>

            <Grid x:Name="PageTg" Visibility="Collapsed">
              <ScrollViewer VerticalScrollBarVisibility="Hidden" HorizontalScrollBarVisibility="Disabled" Focusable="False">
                <StackPanel HorizontalAlignment="Center" Width="420" Margin="0,6,0,28">
                  <TextBlock Text="Telegram прокси" FontSize="26" FontWeight="SemiBold" Foreground="#F4F4F5" Margin="4,0,0,0"/>
                  <TextBlock Text="MTProto-прокси через WebSocket (TgWsProxy)" FontSize="12.5" Foreground="#6B7688" Margin="4,4,0,8"/>

                  <Border Style="{StaticResource Card}" Margin="0,10,0,0">
                    <Grid>
                      <Border Style="{StaticResource IconBox}"><TextBlock Text="&#xE724;" Style="{StaticResource IconGlyph}"/></Border>
                      <StackPanel VerticalAlignment="Center" Margin="58,0,0,0">
                        <TextBlock Text="Прокси" Style="{StaticResource RowTitle}"/>
                        <TextBlock x:Name="TgPageStatus" Style="{StaticResource RowSub}"/>
                      </StackPanel>
                      <ToggleButton x:Name="TgSw2" Style="{StaticResource Switch}" HorizontalAlignment="Right" Margin="0,0,16,0"/>
                    </Grid>
                  </Border>

                  <Border Style="{StaticResource Card}" Height="Auto" Margin="0,8,0,0" Padding="16,12,16,14">
                    <StackPanel>
                      <TextBlock Text="Ссылка для Telegram" Style="{StaticResource RowSub}" Margin="0,0,0,4"/>
                      <TextBlock x:Name="TgLink" Foreground="#BFDDF5" FontSize="12" FontFamily="Consolas" TextWrapping="Wrap"/>
                      <StackPanel Orientation="Horizontal" Margin="0,12,0,0">
                        <Button x:Name="BtnOpenTg" Style="{StaticResource Pill}" Content="Открыть в Telegram" Margin="0,0,8,0"/>
                        <Button x:Name="BtnCopyLink" Style="{StaticResource PillDim}" Content="Копировать ссылку"/>
                      </StackPanel>
                    </StackPanel>
                  </Border>

                  <TextBlock Text="ПОДКЛЮЧЕНИЕ" Style="{StaticResource Sec}"/>
                  <Border Style="{StaticResource Card}" Margin="0,8,0,0">
                    <Grid>
                      <StackPanel VerticalAlignment="Center" Margin="16,0,0,0">
                        <TextBlock Text="Порт" Style="{StaticResource RowTitle}"/>
                        <TextBlock Text="По умолчанию 1443" Style="{StaticResource RowSub}"/>
                      </StackPanel>
                      <TextBox x:Name="TgPortBox" Style="{StaticResource Field}" Width="96" HorizontalAlignment="Right" Margin="0,0,14,0" MaxLength="5"/>
                    </Grid>
                  </Border>
                  <Border Style="{StaticResource Card}" Margin="0,8,0,0">
                    <Grid>
                      <StackPanel VerticalAlignment="Center" Margin="16,0,0,0">
                        <TextBlock Text="Адрес" Style="{StaticResource RowTitle}"/>
                        <TextBlock Text="127.0.0.1 — только этот компьютер" Style="{StaticResource RowSub}"/>
                      </StackPanel>
                      <TextBox x:Name="TgHostBox" Style="{StaticResource Field}" Width="130" HorizontalAlignment="Right" Margin="0,0,14,0"/>
                    </Grid>
                  </Border>
                  <Border Style="{StaticResource Card}" Height="Auto" Margin="0,8,0,0" Padding="16,12,14,14">
                    <StackPanel>
                      <TextBlock Text="Секрет (32 символа hex)" Style="{StaticResource RowSub}" Margin="0,0,0,6"/>
                      <TextBox x:Name="TgSecretBox" Style="{StaticResource Field}" MaxLength="32"/>
                      <StackPanel Orientation="Horizontal" Margin="0,10,0,0">
                        <Button x:Name="BtnNewSecret" Style="{StaticResource PillDim}" Content="Сгенерировать новый" Margin="0,0,8,0"/>
                        <Button x:Name="BtnCopySecret" Style="{StaticResource PillDim}" Content="Копировать"/>
                      </StackPanel>
                    </StackPanel>
                  </Border>

                  <TextBlock Text="СЕРВЕРЫ TELEGRAM (DC)" Style="{StaticResource Sec}"/>
                  <Border Style="{StaticResource Card}" Height="Auto" Margin="0,8,0,0" Padding="16,12,14,14">
                    <StackPanel>
                      <TextBlock Text="По одному в строке, формат  DC:IP" Style="{StaticResource RowSub}" Margin="0,0,0,6"/>
                      <TextBox x:Name="TgDcBox" Style="{StaticResource Field}" Height="76" AcceptsReturn="True" VerticalContentAlignment="Top" VerticalScrollBarVisibility="Auto"/>
                      <Button x:Name="BtnDcReset" Style="{StaticResource PillDim}" Content="Вернуть стандартные" HorizontalAlignment="Left" Margin="0,10,0,0"/>
                    </StackPanel>
                  </Border>

                  <TextBlock Text="ДОПОЛНИТЕЛЬНО" Style="{StaticResource Sec}"/>
                  <Border Style="{StaticResource Card}" Margin="0,8,0,0">
                    <Grid>
                      <Border Style="{StaticResource IconBox}"><TextBlock Text="&#xE753;" Style="{StaticResource IconGlyph}"/></Border>
                      <StackPanel VerticalAlignment="Center" Margin="58,0,0,0">
                        <TextBlock Text="Cloudflare-запасной путь" Style="{StaticResource RowTitle}"/>
                        <TextBlock Text="Если прямое соединение не вышло" Style="{StaticResource RowSub}"/>
                      </StackPanel>
                      <ToggleButton x:Name="TgCfSw" Style="{StaticResource Switch}" HorizontalAlignment="Right" Margin="0,0,16,0"/>
                    </Grid>
                  </Border>
                  <Border Style="{StaticResource Card}" Height="Auto" Margin="0,8,0,0" Padding="0,0,0,12">
                    <StackPanel>
                      <Grid Height="58">
                        <Border Style="{StaticResource IconBox}"><TextBlock Text="&#xE774;" Style="{StaticResource IconGlyph}"/></Border>
                        <StackPanel VerticalAlignment="Center" Margin="58,0,0,0">
                          <TextBlock Text="Свой Cloudflare-домен" Style="{StaticResource RowTitle}"/>
                          <TextBlock Text="Свой домен вместо общего списка" Style="{StaticResource RowSub}"/>
                        </StackPanel>
                        <ToggleButton x:Name="TgCfDomSw" Style="{StaticResource Switch}" HorizontalAlignment="Right" Margin="0,0,16,0"/>
                      </Grid>
                      <TextBox x:Name="TgCfDomBox" Style="{StaticResource Field}" Margin="16,0,14,0"/>
                    </StackPanel>
                  </Border>
                  <Border Style="{StaticResource Card}" Margin="0,8,0,0">
                    <Grid>
                      <Border Style="{StaticResource IconBox}"><TextBlock Text="&#xE9D9;" Style="{StaticResource IconGlyph}"/></Border>
                      <StackPanel VerticalAlignment="Center" Margin="58,0,0,0">
                        <TextBlock Text="Подробный журнал" Style="{StaticResource RowTitle}"/>
                        <TextBlock Text="Только для поиска проблем" Style="{StaticResource RowSub}"/>
                      </StackPanel>
                      <ToggleButton x:Name="TgVerbSw" Style="{StaticResource Switch}" HorizontalAlignment="Right" Margin="0,0,16,0"/>
                    </Grid>
                  </Border>
                  <Border Style="{StaticResource Card}" Margin="0,8,0,0">
                    <Grid>
                      <Border Style="{StaticResource IconBox}"><TextBlock Text="&#xE7E8;" Style="{StaticResource IconGlyph}"/></Border>
                      <StackPanel VerticalAlignment="Center" Margin="58,0,0,0">
                        <TextBlock Text="Запускать вместе с защитой" Style="{StaticResource RowTitle}"/>
                        <TextBlock Text="Прокси стартует при автозапуске" Style="{StaticResource RowSub}"/>
                      </StackPanel>
                      <ToggleButton x:Name="TgAutoSw" Style="{StaticResource Switch}" HorizontalAlignment="Right" Margin="0,0,16,0"/>
                    </Grid>
                  </Border>
                  <StackPanel Orientation="Horizontal" Margin="0,12,0,0">
                    <Button x:Name="BtnTgLog" Style="{StaticResource PillDim}" Content="Журнал прокси" Margin="0,0,8,0"/>
                    <Button x:Name="BtnTgReset" Style="{StaticResource PillDim}" Content="Сбросить настройки прокси"/>
                  </StackPanel>

                  <Border Style="{StaticResource Card}" Height="Auto" Margin="0,16,0,0" Padding="16,12,16,14" Background="#80101A2A">
                    <StackPanel>
                      <TextBlock Text="Как подключить" Foreground="#4DA3FF" FontSize="12.5" FontWeight="SemiBold"/>
                      <TextBlock Foreground="#9AA7B7" FontSize="12" TextWrapping="Wrap" Margin="0,6,0,0"
                                 Text="Включите прокси и нажмите «Открыть в Telegram» — Telegram сам предложит добавить прокси. Вручную: Настройки → Продвинутые → Тип соединения → Прокси → MTProto, сервер/порт/секрет — как выше (секрет с приставкой dd). Изменения применяются сразу."/>
                    </StackPanel>
                  </Border>
                </StackPanel>
              </ScrollViewer>
            </Grid>
          </Grid>
        </Grid>
      </Grid>
    </Border>
  </Grid>
</Window>
'@

# ---------- цветовые темы ----------
$Pal = @{
    blue    = @{ Acc = '#4DA3FF'; Lt = '#A8D8FF'; Md = '#6CB8FF'; Dim = '#2E4A6B'; Hov = '#14233A'; Bd = '#1E2E44'; Ib = '#12243D'; N1 = '#2F7FD0'; N2 = '#2A6FB8' }
    cyan    = @{ Acc = '#38E8FF'; Lt = '#B8F7FF'; Md = '#6CEEFF'; Dim = '#235A66'; Hov = '#0F2C36'; Bd = '#1A3E4A'; Ib = '#0E2933'; N1 = '#18A8C4'; N2 = '#148EA8' }
    teal    = @{ Acc = '#2DD4BF'; Lt = '#A7F3E8'; Md = '#5EEAD4'; Dim = '#2A5A55'; Hov = '#12302E'; Bd = '#1E3A38'; Ib = '#11302D'; N1 = '#14907F'; N2 = '#17806F' }
    green   = @{ Acc = '#3DDC97'; Lt = '#A6FFD6'; Md = '#62E9AE'; Dim = '#2E4A3F'; Hov = '#16241E'; Bd = '#1E2A27'; Ib = '#14241E'; N1 = '#1A8A5E'; N2 = '#12705A' }
    gold    = @{ Acc = '#F5C451'; Lt = '#FFE8A3'; Md = '#F8D47A'; Dim = '#665224'; Hov = '#2B2312'; Bd = '#3D321B'; Ib = '#2A2210'; N1 = '#C99626'; N2 = '#AD7E1C' }
    orange  = @{ Acc = '#FF9A3D'; Lt = '#FFD3A0'; Md = '#FFB066'; Dim = '#6B4A2E'; Hov = '#2A1E14'; Bd = '#3A2E22'; Ib = '#2A1D12'; N1 = '#D07020'; N2 = '#B86020' }
    pink    = @{ Acc = '#FF6EA8'; Lt = '#FFC0DB'; Md = '#FF8FBF'; Dim = '#6B3A52'; Hov = '#2A1624'; Bd = '#3A2433'; Ib = '#2A1622'; N1 = '#C0457A'; N2 = '#A03A6A' }
    crimson = @{ Acc = '#FF4D6D'; Lt = '#FFB3C1'; Md = '#FF758F'; Dim = '#6B2433'; Hov = '#2B1219'; Bd = '#3F1C26'; Ib = '#291017'; N1 = '#C92A47'; N2 = '#A8203A' }
    violet  = @{ Acc = '#9B7BFF'; Lt = '#D3C4FF'; Md = '#B59CFF'; Dim = '#4A3E7A'; Hov = '#1E1A3A'; Bd = '#2E2A4E'; Ib = '#1D1840'; N1 = '#6A4CD0'; N2 = '#5A3FB8' }
}
$script:AccentLoaded = "$($script:Cfg.accent)"
if (-not $Pal.ContainsKey($script:AccentLoaded)) { $script:AccentLoaded = 'blue' }
$script:FpsLoaded = [int]$Fps
$Th = $Pal[$script:AccentLoaded]
if ($script:AccentLoaded -ne 'blue') {
    $ThBase = $Pal['blue']
    foreach ($k in 'Acc', 'Lt', 'Md', 'Dim', 'Hov', 'Bd', 'Ib', 'N1', 'N2') { $xaml = $xaml.Replace($ThBase[$k].Substring(1), $Th[$k].Substring(1)) }
}

$WinH = [int][Math]::Max(660, [Math]::Min(820, [Windows.SystemParameters]::WorkArea.Height - 8))
$SkyW = 502; $SkyH = $WinH - 38

$script:Win = [Windows.Markup.XamlReader]::Load((New-Object Xml.XmlNodeReader ([xml]$xaml)))
function N($n) { $script:Win.FindName($n) }
$win = $script:Win
$win.Height = $WinH

# значок окна (для панели задач) и логотип в шапке — берём самый большой кадр из .ico
$script:IcoFrame = $null
try {
    $dec = New-Object Windows.Media.Imaging.IconBitmapDecoder -ArgumentList (New-Object Uri $Ico), ([Windows.Media.Imaging.BitmapCreateOptions]::None), ([Windows.Media.Imaging.BitmapCacheOption]::OnLoad)
    $script:IcoFrame = @($dec.Frames | Sort-Object PixelWidth -Descending)[0]
    $win.Icon = $script:IcoFrame
    (N 'LogoImg').Source = $script:IcoFrame
} catch { Log $_ }

$PageMain = N 'PageMain'; $PageSet = N 'PageSet'; $PageTg = N 'PageTg'; $PageDiag = N 'PageDiag'; $BtnGear = N 'BtnGear'; $BtnPin = N 'BtnPin'
$PowerBtn = N 'PowerBtn'; $BtnScale = N 'BtnScale'
$Glow = N 'Glow'; $GlowB = N 'GlowB'; $GlowE = N 'GlowE'; $Neb = N 'Neb'; $BgLayer = N 'BgLayer'; $BgImg = N 'BgImg'; $BgNeb2 = N 'BgNeb2'; $StarsFar = N 'StarsFar'; $StarsNear = N 'StarsNear'; $BgT = N 'BgT'; $BgT2 = N 'BgT2'; $BgGlow = N 'BgGlow'; $BgGlowT = N 'BgGlowT'; $TwinkA = N 'TwinkA'; $TwinkB = N 'TwinkB'; $Embers = N 'Embers'; $BgCanvas = N 'BgCanvas'; $BgShade = N 'BgShade'
$Aura = N 'Aura'; $AuraC = N 'AuraC'; $AuraE = N 'AuraE'
$StatusText = N 'StatusText'; $SubText = N 'SubText'
$ProfileCard = N 'ProfileCard'; $ProfileName = N 'ProfileName'; $ProfilePop = N 'ProfilePop'; $ProfileList = N 'ProfileList'
$TgSw = N 'TgSw'; $TgSw2 = N 'TgSw2'; $AutoSw = N 'AutoSw'; $TgAutoSw = N 'TgAutoSw';
$AutoConnSw = N 'AutoConnSw'; $StarsSw = N 'StarsSw'
$Shell = N 'Shell'
$SetMain = N 'SetMain'; $SetStyle = N 'SetStyle'; $SetAbout = N 'SetAbout'
$TabMain = N 'TabMain'; $TabStyle = N 'TabStyle'; $TabAbout = N 'TabAbout'
$SatSw = N 'SatSw'; $ShootSw = N 'ShootSw'; $OrbitSw = N 'OrbitSw'; $PageAnimSw = N 'PageAnimSw'; $ParSw = N 'ParSw'; $PauseOccSw = N 'PauseOccSw'; $KeepDrvSw = N 'KeepDrvSw'
$RestartCard = N 'RestartCard'
$AutoSub = N 'AutoSub'; $BtnAuto = N 'BtnAuto'
$SwAcc = @{}
foreach ($k in $Pal.Keys) { $SwAcc[$k] = N "Sw_$k"; $SwAcc[$k].Background = (New-Object Windows.Media.SolidColorBrush ([Windows.Media.ColorConverter]::ConvertFromString($Pal[$k].Acc))); $SwAcc[$k].Tag = $k }
$RbBg = @{ night = (N 'RbBgNight'); deep = (N 'RbBgDeep'); black = (N 'RbBgBlack') }
$RbOp = @{ '100' = (N 'RbOp100'); '90' = (N 'RbOp90'); '80' = (N 'RbOp80'); '70' = (N 'RbOp70') }
$RbBr = @{ dim = (N 'RbBrDim'); normal = (N 'RbBrNorm'); bright = (N 'RbBrHigh') }
$RbCs = @{ glass = (N 'RbCsGlass'); dark = (N 'RbCsDark'); clear = (N 'RbCsClear') }
$RbWb = @{ normal = (N 'RbWbNorm'); accent = (N 'RbWbAcc'); none = (N 'RbWbOff') }
$RbScene = @{ min = (N 'RbSceneMin'); space = (N 'RbSceneSpace') }
$RbLang = @{ ru = (N 'RbLangRu'); en = (N 'RbLangEn'); tr = (N 'RbLangTr'); fa = (N 'RbLangFa'); zh = (N 'RbLangZh') }

# ---------- локализация (assets\lang\*.json) ----------
$script:LangMap = @{}
$script:OrigNodes = New-Object Collections.Generic.List[object]
function Resolve-Lang {
    $l = "$($script:Cfg.lang)".ToLower()
    if ($l -eq 'auto' -or -not $RbLang.ContainsKey($l)) {
        $sys = [Globalization.CultureInfo]::CurrentUICulture.TwoLetterISOLanguageName.ToLower()
        if ($RbLang.ContainsKey($sys)) { $l = $sys } else { $l = 'en' }
    }
    $l
}
function T([string]$s) {
    if ($script:LangMap.ContainsKey($s)) { return $script:LangMap[$s] }
    $s
}
function Collect-OrigNodes($node) {
    if ($null -eq $node) { return }
    if ($node -is [Windows.Controls.TextBlock] -and $node.Text) {
        $script:OrigNodes.Add(@{ O = $node; P = 'Text'; V = [string]$node.Text })
    } elseif ($node -is [Windows.Controls.ContentControl] -and ($node.Content -is [string]) -and $node.Content) {
        $script:OrigNodes.Add(@{ O = $node; P = 'Content'; V = [string]$node.Content })
    }
    if ($node -is [Windows.FrameworkElement] -and ($node.ToolTip -is [string]) -and $node.ToolTip) {
        $script:OrigNodes.Add(@{ O = $node; P = 'ToolTip'; V = [string]$node.ToolTip })
    }
    if ($node -is [Windows.DependencyObject]) {
        foreach ($ch in [Windows.LogicalTreeHelper]::GetChildren($node)) { Collect-OrigNodes $ch }
    }
}
Collect-OrigNodes $win
function Apply-Lang {
    $code = Resolve-Lang
    $script:LangMap = @{}
    $lf = Join-Path $Base "assets\lang\$code.json"
    if (Test-Path $lf) {
        try {
            $j = Get-Content $lf -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($p in $j.PSObject.Properties) { $script:LangMap[$p.Name] = [string]$p.Value }
        } catch { Log $_ }
    }
    foreach ($it in $script:OrigNodes) {
        $val = T $it.V
        switch ($it.P) {
            'Text'    { $it.O.Text = $val }
            'Content' { $it.O.Content = $val }
            'ToolTip' { $it.O.ToolTip = $val }
        }
    }
    $script:Win.FlowDirection = $(if ($code -eq 'fa') { 'RightToLeft' } else { 'LeftToRight' })
    if ($RbLang.ContainsKey($code)) { $RbLang[$code].IsChecked = $true }
    try { Refresh-Chips } catch {}
    try { Fill-TrayList } catch {}
    if ($script:AppReady) { try { $script:State = ''; Update-UI } catch {} }
}
$RbNb = @{ off = (N 'RbNbOff'); soft = (N 'RbNbSoft'); normal = (N 'RbNbNorm') }
$RbSc = @{ low = (N 'RbScLow'); mid = (N 'RbScMid'); high = (N 'RbScHigh') }
$RbFp = @{ '15' = (N 'RbFps15'); '20' = (N 'RbFps20'); '30' = (N 'RbFps30'); '60' = (N 'RbFps60') }
$RbGOff = N 'RbGOff'; $RbGAll = N 'RbGAll'; $RbGTcp = N 'RbGTcp'; $RbGUdp = N 'RbGUdp'; $RbYOff = N 'RbYOff'; $RbYFake = N 'RbYFake'; $RbYDis = N 'RbYDis'; $RbYDis2 = N 'RbYDis2'
$RowAuto = N 'RowAuto'
$RbAny = N 'RbAny'; $RbLoaded = N 'RbLoaded'; $RbNone = N 'RbNone'; $RbTray = N 'RbTray'; $RbExit = N 'RbExit'
$TgSub = N 'TgSub'; $TgPageStatus = N 'TgPageStatus'; $TgLink = N 'TgLink'
$TgPortBox = N 'TgPortBox'; $TgHostBox = N 'TgHostBox'; $TgSecretBox = N 'TgSecretBox'; $TgDcBox = N 'TgDcBox'
$TgCfSw = N 'TgCfSw'; $TgCfDomSw = N 'TgCfDomSw'; $TgCfDomBox = N 'TgCfDomBox'; $TgVerbSw = N 'TgVerbSw'
$DotGame = N 'DotGame'; $ChipGame = N 'ChipGame'; $ChipIp = N 'ChipIp'
$Sky = N 'Sky'; $ShootEl = N 'Shoot'; $ShootT = N 'ShootT'

# ---------- анимации ----------
function Br($hex) { New-Object Windows.Media.SolidColorBrush ([Windows.Media.ColorConverter]::ConvertFromString($hex)) }
function Col($hex) { [Windows.Media.Color][Windows.Media.ColorConverter]::ConvertFromString($hex) }
function Anim-Color($obj, $hex, $ms = 380) {
    $a = New-Object Windows.Media.Animation.ColorAnimation
    $a.To = Col $hex
    $a.Duration = [TimeSpan]::FromMilliseconds($ms)
    $obj.BeginAnimation([Windows.Media.SolidColorBrush]::ColorProperty, $a)
}
function Anim-Stop-Color($obj, $hex, $ms = 380) {
    $a = New-Object Windows.Media.Animation.ColorAnimation
    $a.To = Col $hex
    $a.Duration = [TimeSpan]::FromMilliseconds($ms)
    $obj.BeginAnimation([Windows.Media.GradientStop]::ColorProperty, $a)
}
function Anim-Num($obj, $prop, $to, $ms = 300) {
    $a = New-Object Windows.Media.Animation.DoubleAnimation
    $a.To = [double]$to
    $a.Duration = [TimeSpan]::FromMilliseconds($ms)
    $a.EasingFunction = New-Object Windows.Media.Animation.CubicEase
    $obj.BeginAnimation($prop, $a)
}
function Scale-To($v, $ms = 160) {
    Anim-Num $BtnScale ([Windows.Media.ScaleTransform]::ScaleXProperty) $v $ms
    Anim-Num $BtnScale ([Windows.Media.ScaleTransform]::ScaleYProperty) $v $ms
}
$script:EaseIO = New-Object Windows.Media.Animation.CubicEase; $script:EaseIO.EasingMode = 'EaseInOut'; $script:EaseIO.Freeze()
$script:EaseSine = New-Object Windows.Media.Animation.SineEase; $script:EaseSine.EasingMode = 'EaseInOut'; $script:EaseSine.Freeze()
$script:EaseQuad = New-Object Windows.Media.Animation.QuadraticEase; $script:EaseQuad.EasingMode = 'EaseOut'; $script:EaseQuad.Freeze()
function Set-Pulse($on, $steady) {
    $op = [Windows.UIElement]::OpacityProperty
    $cur = $Glow.Opacity
    Loop-Stop 'glow'
    $Glow.BeginAnimation($op, $null); $Glow.Opacity = $cur
    if ($on) {
        Loop-Add 'glow' $Glow $op (Loop-Anim 0.55 0.95 1800 $true $script:EaseSine)
        World-Motion
    } else {
        Anim-Num $Glow $op $steady 1600
    }
}
function Set-Orbit($on) { World-Motion }

# ---------- v5g3: спутник-кнопка (перенесён из HTML-дизайна) ----------
$QWrS = N 'WrS'; $QWlS = N 'WlS'; $QDish = N 'DishRot'; $QTrk = N 'TrkRot'; $QOsc = N 'TrkOsc'
$QEye = N 'SatEye'; $QLeds = N 'SatLeds'; $QRim = N 'SatRim'; $QFl = N 'SatFlames'; $QSigW = N 'SigW'; $QShock = N 'SatShock'
$QSwayRot = N 'SwayRot'; $QSwayY = N 'SwayY'
$QSig = @((N 'Sig1'), (N 'Sig2'), (N 'Sig3')); $QSigS = @((N 'SigS1'), (N 'SigS2'), (N 'SigS3'))
$QBlk = @((N 'Blk1'), (N 'Blk2'), (N 'Blk3'), (N 'Blk4'))
$script:LoopRec = New-Object Collections.ArrayList
$script:SatGen = 0
$script:SatTAct = $null

function Anim-Ex($obj, $prop, $to, $ms, $delay = 0, $ease = $null) {
    $a = New-Object Windows.Media.Animation.DoubleAnimation
    $a.To = [double]$to; $a.Duration = [TimeSpan]::FromMilliseconds($ms)
    if ($delay -gt 0) { $a.BeginTime = [TimeSpan]::FromMilliseconds($delay) }
    if (-not $ease) { $ease = New-Object Windows.Media.Animation.CubicEase }
    $a.EasingFunction = $ease
    $obj.BeginAnimation($prop, $a)
}
function Ease-IO { $script:EaseIO }
function Ease-Sine { $script:EaseSine }
function Ease-Quad { $script:EaseQuad }
# циклические анимации ведём через часы (clock) — их можно ставить на паузу, когда окно скрыто
function Loop-Add($kind, $obj, $prop, $anim) {
    $clk = $anim.CreateClock()
    $obj.ApplyAnimationClock($prop, $clk)
    [void]$script:LoopRec.Add(@{ C = $clk; O = $obj; P = $prop; K = $kind })
}
function Loop-Stop($kind) {
    $keep = New-Object Collections.ArrayList
    foreach ($r in $script:LoopRec) {
        if ($r.K -eq $kind) { try { $r.O.ApplyAnimationClock($r.P, $null) } catch { } }
        else { [void]$keep.Add($r) }
    }
    $script:LoopRec = $keep
}
function Loop-Anim($from, $to, $ms, $half = $true, $ease = $null, $delay = 0) {
    $a = New-Object Windows.Media.Animation.DoubleAnimation
    $a.From = [double]$from; $a.To = [double]$to; $a.Duration = [TimeSpan]::FromMilliseconds($ms)
    $a.AutoReverse = $half; $a.RepeatBehavior = [Windows.Media.Animation.RepeatBehavior]::Forever
    if ($delay -gt 0) { $a.BeginTime = [TimeSpan]::FromMilliseconds($delay) }
    if ($ease) { $a.EasingFunction = $ease }
    $a
}
$script:Occluded = $false
function Is-WinPaused {
    if (-not $script:Win.IsVisible -or $script:Win.WindowState -eq 'Minimized') { return $true }
    if ([bool]$script:Cfg.pause_occluded) {
        if (-not $script:Win.IsActive -or $script:Occluded) { return $true }
    }
    $false
}
function Check-Occlusion {
    try {
        if (-not $script:Win.IsVisible -or $script:Win.WindowState -eq 'Minimized') { $script:Occluded = $true; return }
        if (-not $script:Hwnd -or $script:Hwnd -eq [IntPtr]::Zero) { $script:Occluded = $false; return }
        $occ = [Genesys.WinState]::IsOccluded($script:Hwnd)
        if ($occ -ne $script:Occluded) {
            $script:Occluded = $occ
            On-VisChange
        }
    } catch { $script:Occluded = $false }
}
function World-Motion {
    try {
        $vis = -not (Is-WinPaused)
        $sway = $vis -and [bool]$script:Cfg.orbit
        $bgRun = $vis -and ("$($script:Cfg.scene)" -ne 'min')
        foreach ($r in $script:LoopRec) {
            $run = switch ($r.K) { 'sway' { $sway } 'bg' { $bgRun } default { $vis } }
            if ($run -and $r.C.IsPaused) { $r.C.Controller.Resume() }
            elseif (-not $run -and -not $r.C.IsPaused) { $r.C.Controller.Pause() }
        }
    } catch { Log $_ }
}
$script:SatT = New-Object Windows.Threading.DispatcherTimer
$script:SatT.Add_Tick({ $script:SatT.Stop(); $act = $script:SatTAct; $script:SatTAct = $null; if ($act) { try { & $act } catch { Log $_ } } })
function Sat-Later($ms, $block) {
    $script:SatT.Stop(); $script:SatTAct = $block
    $script:SatT.Interval = [TimeSpan]::FromMilliseconds($ms); $script:SatT.Start()
}
function Init-Sat {
    try {
        $op = [Windows.UIElement]::OpacityProperty
        $se = Ease-Sine
        # лёгкое покачивание спутника (всегда)
        Loop-Add 'sway' $QSwayRot ([Windows.Media.RotateTransform]::AngleProperty) (Loop-Anim -2.5 1.5 4500 $true $se)
        Loop-Add 'sway' $QSwayY ([Windows.Media.TranslateTransform]::YProperty) (Loop-Anim 0 -7 4500 $true $se)
        # маячки и огонь двигателей (как в HTML: горят всегда)
        foreach ($b in $QBlk) { Loop-Add 'base' $b $op (Loop-Anim 1 0.3 800 $true $se) }
        Loop-Add 'base' $QFl $op (Loop-Anim 0.6 1 250 $true $se)
        World-Motion
    } catch { Log $_ }
}
function Shock-Ring {
    $wp = [Windows.FrameworkElement]::WidthProperty; $hp = [Windows.FrameworkElement]::HeightProperty
    $lp = [Windows.Controls.Canvas]::LeftProperty; $tp = [Windows.Controls.Canvas]::TopProperty
    $op = [Windows.UIElement]::OpacityProperty
    foreach ($p in @($wp, $hp, $op)) { $QShock.BeginAnimation($p, $null) }
    $QShock.BeginAnimation($lp, $null); $QShock.BeginAnimation($tp, $null)
    $QShock.Width = 80.0; $QShock.Height = 80.0; [Windows.Controls.Canvas]::SetLeft($QShock, 240.0); [Windows.Controls.Canvas]::SetTop($QShock, 140.0)
    $eo = Ease-Quad
    Anim-Ex $QShock $wp 400 2200 0 $eo; Anim-Ex $QShock $hp 400 2200 0 $eo
    Anim-Ex $QShock $lp 80 2200 0 $eo; Anim-Ex $QShock $tp -20 2200 0 $eo
    $a = New-Object Windows.Media.Animation.DoubleAnimation
    $a.From = 0.9; $a.To = 0.0; $a.Duration = [TimeSpan]::FromMilliseconds(2200); $a.EasingFunction = $eo
    $QShock.BeginAnimation($op, $a)
}
function Sat-On {
    $script:SatGen++; $script:SatT.Stop(); $script:SatTAct = $null
    Loop-Stop 'led'; Loop-Stop 'ring'; Loop-Stop 'osc'
    $QOsc.Angle = 0.0
    $op = [Windows.UIElement]::OpacityProperty
    $scx = [Windows.Media.ScaleTransform]::ScaleXProperty
    $rot = [Windows.Media.RotateTransform]::AngleProperty
    $io = Ease-IO
    # крылья раскрываются, тарелка разворачивается
    Anim-Ex $QWrS $scx 1.0 2000 0
    Anim-Ex $QWlS $scx 1.0 2000 0
    Anim-Ex $QDish $rot ([double]-8) 2200 500 $io
    # тарелка начинает «следить» (ведущий угол + плавное качание)
    Anim-Ex $QTrk $rot ([double]-10) 2700 0 $io
    Loop-Add 'osc' $QOsc $rot (Loop-Anim 0 16 7000 $true (Ease-Sine) 2700)
    # линза, диоды, кромка, сигнальные кольца
    Anim-Ex $QEye $op 1.0 1200 600 $io
    Anim-Ex $QRim $op 1.0 1200 600 $io
    Anim-Ex $QSigW $op 1.0 1200 600 $io
    Loop-Add 'led' $QLeds $op (Loop-Anim 1 0.3 900 $true (Ease-Sine))
    $eq = Ease-Quad
    for ($i = 0; $i -lt 3; $i++) {
        $dl = 1300 * $i
        Loop-Add 'ring' $QSig[$i] $op (Loop-Anim 0.8 0 4000 $false $eq $dl)
        Loop-Add 'ring' $QSigS[$i] ([Windows.Media.ScaleTransform]::ScaleXProperty) (Loop-Anim 0.08 1 4000 $false $eq $dl)
        Loop-Add 'ring' $QSigS[$i] ([Windows.Media.ScaleTransform]::ScaleYProperty) (Loop-Anim 0.08 1 4000 $false $eq $dl)
    }
    Shock-Ring
    World-Motion
}
function Sat-Off {
    $script:SatGen++
    $op = [Windows.UIElement]::OpacityProperty
    $scx = [Windows.Media.ScaleTransform]::ScaleXProperty
    $rot = [Windows.Media.RotateTransform]::AngleProperty
    $io = Ease-IO
    $tot = [double]$QTrk.Angle + [double]$QOsc.Angle
    Loop-Stop 'led'; Loop-Stop 'osc'
    $QOsc.Angle = 0.0
    $QTrk.BeginAnimation($rot, $null); $QTrk.Angle = $tot
    Anim-Ex $QTrk $rot 0.0 1200 0 $io
    Anim-Ex $QWrS $scx 0.13 2000 0
    Anim-Ex $QWlS $scx 0.13 2000 0
    Anim-Ex $QDish $rot ([double]38) 2200 500 $io
    Anim-Ex $QEye $op 0.12 1200 600 $io
    Anim-Ex $QRim $op 0.0 1200 600 $io
    Anim-Ex $QSigW $op 0.0 1200 600 $io
    Sat-Later 1900 { Loop-Stop 'ring' }
    World-Motion
}
function Set-World($state, $old) {
    try {
        if ($state -eq 'on') { Sat-On }
        elseif ($old -eq 'on') { Sat-Off }
    } catch { Log $_ }
}
Init-Sat

# ---------- космос: звёзды ----------
$script:NebBlobs = @($Neb.Children | ForEach-Object { $_ })
$script:Dust = New-Object Collections.ArrayList
# звёздная пыль: много мелких статичных звёзд в кэшируемом слое (почти не нагружает видеокарту)
$dr = New-Object Random 7
for ($i = 0; $i -lt 70; $i++) {
    $d = $dr.NextDouble()
    $sz = if ($d -gt 0.9) { 1.8 } elseif ($d -gt 0.55) { 1.3 } else { 0.9 }
    $e = New-Object Windows.Shapes.Ellipse
    $e.Width = $sz; $e.Height = $sz; $e.IsHitTestVisible = $false
    $e.Fill = Br $(if ($dr.NextDouble() -gt 0.5) { '#B8D4FF' } else { '#E6F0FF' })
    $e.Opacity = 0.2 + 0.5 * $dr.NextDouble()
    [Windows.Controls.Canvas]::SetLeft($e, 6 + $dr.NextDouble() * ($SkyW - 12))
    [Windows.Controls.Canvas]::SetTop($e, 6 + $dr.NextDouble() * ($SkyH - 12))
    [void]$Neb.Children.Add($e)
    [void]$script:Dust.Add($e)
}
function GS($hex, $off) { New-Object Windows.Media.GradientStop -ArgumentList (Col $hex), ([double]$off) }
$script:Rnd = New-Object Random 11
$script:Stars = New-Object Collections.ArrayList
for ($i = 0; $i -lt 72; $i++) {
    $r = $script:Rnd
    $big = ($i -lt 10)
    $sz = if ($big) { 2.6 + $r.NextDouble() * 1.6 } else { 1.0 + $r.NextDouble() * 1.4 }
    $x = 12 + $r.NextDouble() * ($SkyW - 24)
    $y = 12 + $r.NextDouble() * ($SkyH - 24)
    $halo = $null
    if ($big) {
        $hs = $sz * 7
        $halo = New-Object Windows.Shapes.Ellipse
        $halo.Width = $hs; $halo.Height = $hs; $halo.Opacity = 0.1; $halo.IsHitTestVisible = $false
        $g = New-Object Windows.Media.RadialGradientBrush
        [void]$g.GradientStops.Add((GS ('#99' + $Th.Lt.Substring(1)) 0))
        [void]$g.GradientStops.Add((GS ('#00' + $Th.Lt.Substring(1)) 1))
        $halo.Fill = $g
        [Windows.Controls.Canvas]::SetLeft($halo, $x + $sz / 2 - $hs / 2)
        [Windows.Controls.Canvas]::SetTop($halo, $y + $sz / 2 - $hs / 2)
        [void]$Sky.Children.Add($halo)
    }
    $br = Br '#C9D6FF'
    $el = New-Object Windows.Shapes.Ellipse
    $el.Width = $sz; $el.Height = $sz; $el.Fill = $br; $el.Opacity = 0.3; $el.IsHitTestVisible = $false
    [Windows.Controls.Canvas]::SetLeft($el, $x)
    [Windows.Controls.Canvas]::SetTop($el, $y)
    [void]$Sky.Children.Add($el)
    [void]$script:Stars.Add([pscustomobject]@{ Idx = $i; Mv = ($i % 3 -eq 0); El = $el; Br = $br; Halo = $halo; A = $r.NextDouble(); B = $r.NextDouble(); C = $r.NextDouble(); D = $r.NextDouble() })
}
function Twinkle($el, $from, $to, $dur, $delay, $ease) {
    $a = New-Object Windows.Media.Animation.DoubleAnimation
    $a.From = [double]$from; $a.To = [double]$to
    $a.Duration = [TimeSpan]::FromMilliseconds($dur)
    $a.BeginTime = [TimeSpan]::FromMilliseconds($delay)
    $a.AutoReverse = $true
    $a.RepeatBehavior = [Windows.Media.Animation.RepeatBehavior]::Forever
    $a.EasingFunction = $ease
    $el.Opacity = [double]$from
    $el.BeginAnimation([Windows.UIElement]::OpacityProperty, $a)
}
function Stars-Active { (-not (Is-WinPaused)) -and [bool]$script:Cfg.stars }
# ---------- спутники: медленно пролетают через небо ----------
$script:Sats = New-Object Collections.ArrayList
function Sat-Poly($cv, $fill, $edge, $pts) {
    $pg = New-Object Windows.Shapes.Polygon
    $pc = New-Object Windows.Media.PointCollection
    for ($i = 0; $i -lt $pts.Count; $i += 2) { $pc.Add((New-Object Windows.Point ([double]$pts[$i]), ([double]$pts[($i + 1)]))) }
    $pg.Points = $pc; $pg.Fill = Br $fill
    if ($edge) { $pg.Stroke = Br $edge; $pg.StrokeThickness = 0.5 }
    [void]$cv.Children.Add($pg)
}
function Sat-Ln($cv, $x1, $y1, $x2, $y2, $col, $wd) {
    $ln = New-Object Windows.Shapes.Line
    $ln.X1 = $x1; $ln.Y1 = $y1; $ln.X2 = $x2; $ln.Y2 = $y2; $ln.Stroke = Br $col; $ln.StrokeThickness = $wd
    [void]$cv.Children.Add($ln)
}
function Sat-Oval($cv, $x, $y, $w, $h, $fill, $stroke) {
    $ov = New-Object Windows.Shapes.Ellipse
    $ov.Width = $w; $ov.Height = $h
    if ($fill) { $ov.Fill = $fill }
    if ($stroke) { $ov.Stroke = Br $stroke; $ov.StrokeThickness = 0.8 }
    [Windows.Controls.Canvas]::SetLeft($ov, $x); [Windows.Controls.Canvas]::SetTop($ov, $y)
    [void]$cv.Children.Add($ov)
}
function Sat-Rect($cv, $x, $y, $w, $h, $fill) {
    $rc = New-Object Windows.Shapes.Rectangle
    $rc.Width = $w; $rc.Height = $h; $rc.Fill = Br $fill
    [Windows.Controls.Canvas]::SetLeft($rc, $x); [Windows.Controls.Canvas]::SetTop($rc, $y)
    [void]$cv.Children.Add($rc)
}
function Sat-Panel($cv, $pts, $gx1, $gy1, $gx2, $gy2) {
    Sat-Poly $cv '#2A4DA6' '#9DB6E8' $pts
    # сетка ячеек: 3 линии вдоль середины панели
    for ($k = 1; $k -le 3; $k++) {
        $t = $k / 4.0
        Sat-Ln $cv ($pts[0] + ($pts[6] - $pts[0]) * $t) ($pts[1] + ($pts[7] - $pts[1]) * $t) ($pts[2] + ($pts[4] - $pts[2]) * $t) ($pts[3] + ($pts[5] - $pts[3]) * $t) '#6F93E0' 0.4
    }
}
function Load-BgImg($name, $decW = 0) {
    $f = Join-Path $Base "assets\bg\$name"
    if (-not (Test-Path $f)) { return $null }
    $bi = New-Object Windows.Media.Imaging.BitmapImage
    $bi.BeginInit(); $bi.UriSource = New-Object Uri $f; $bi.CacheOption = [Windows.Media.Imaging.BitmapCacheOption]::OnLoad
    if ($decW -gt 0) { $bi.DecodePixelWidth = [int]$decW }
    $bi.EndInit(); $bi.Freeze()
    $bi
}
# спутники: готовые спрайты assets\bg\sat_*.png (нос всегда вправо), кинд: 0 Вояджер, 1 Спутник-1, 2 связной, 3 телескоп
$script:SatKinds = @(
    @{ Img = 'sat_voyager'; W = 78; Lx = 160; Ly = 126 },
    @{ Img = 'sat_sputnik'; W = 66; Lx = 236; Ly = 83 },
    @{ Img = 'sat_comsat'; W = 62; Lx = 150; Ly = 100 },
    @{ Img = 'sat_hubble'; W = 74; Lx = 60; Ly = 100 }
)
$script:SatImgs = @{}
function New-Sat($x0, $y0, $x1, $y1, $sec, $begin, $kind) {
    $k = $script:SatKinds[[int]$kind]
    if (-not $script:SatImgs.ContainsKey($k.Img)) { $script:SatImgs[$k.Img] = Load-BgImg ($k.Img + '.png') 140 }
    $src = $script:SatImgs[$k.Img]
    if (-not $src) { return }
    $sc = $k.W / 360.0
    $wd = 360 * $sc; $ht = 200 * $sc
    $c = New-Object Windows.Controls.Canvas
    $c.Width = $wd; $c.Height = $ht; $c.Opacity = 0.96; $c.IsHitTestVisible = $false
    $c.CacheMode = New-Object Windows.Media.BitmapCache
    $c.RenderTransformOrigin = New-Object Windows.Point 0.5, 0.5
    $im = New-Object Windows.Controls.Image
    $im.Source = $src; $im.Width = $wd; $im.Height = $ht
    [Windows.Media.RenderOptions]::SetBitmapScalingMode($im, [Windows.Media.BitmapScalingMode]::Linear)
    [void]$c.Children.Add($im)
    $l = New-Object Windows.Shapes.Ellipse; $l.Width = 2.6; $l.Height = 2.6; $l.Fill = Br $Th.Lt
    [Windows.Controls.Canvas]::SetLeft($l, $k.Lx * $sc - 1.3); [Windows.Controls.Canvas]::SetTop($l, $k.Ly * $sc - 1.3)
    [void]$c.Children.Add($l)
    $ang = [Math]::Atan2($y1 - $y0, $x1 - $x0) * 180 / [Math]::PI
    $c.RenderTransform = New-Object Windows.Media.RotateTransform ($ang)
    [Windows.Controls.Canvas]::SetLeft($c, $x0); [Windows.Controls.Canvas]::SetTop($c, $y0)
    [void]$Sky.Children.Add($c)
    [void]$script:Sats.Add([pscustomobject]@{ El = $c; Lamp = $l; X0 = $x0; Y0 = $y0; X1 = $x1; Y1 = $y1; Sec = $sec; Begin = $begin })
}
function Init-Sats {
    if ($script:Sats.Count -gt 0) { return }
    New-Sat -60 90 ($SkyW + 60) 330 70 0 0
    New-Sat ($SkyW + 60) 520 -60 370 95 -30 1
    New-Sat -60 ($SkyH - 110) ($SkyW + 60) ($SkyH - 290) 55 -20 2
    New-Sat ($SkyW + 60) 40 -60 200 120 -60 3
    Apply-Sats
}
function Apply-Sats {
    $active = (Stars-Active) -and [bool]$script:Cfg.sats
    foreach ($s in $script:Sats) {
        $s.El.BeginAnimation([Windows.Controls.Canvas]::LeftProperty, $null)
        $s.El.BeginAnimation([Windows.Controls.Canvas]::TopProperty, $null)
        $s.Lamp.BeginAnimation([Windows.UIElement]::OpacityProperty, $null)
        $s.El.Visibility = $(if ([bool]$script:Cfg.stars -and [bool]$script:Cfg.sats) { 'Visible' } else { 'Collapsed' })
        if (-not $active) { continue }
        $ax = New-Object Windows.Media.Animation.DoubleAnimation; $ax.From = [double]$s.X0; $ax.To = [double]$s.X1
        $ay = New-Object Windows.Media.Animation.DoubleAnimation; $ay.From = [double]$s.Y0; $ay.To = [double]$s.Y1
        foreach ($a in $ax, $ay) {
            $a.Duration = [TimeSpan]::FromSeconds($s.Sec); $a.BeginTime = [TimeSpan]::FromSeconds($s.Begin)
            $a.RepeatBehavior = [Windows.Media.Animation.RepeatBehavior]::Forever
        }
        $s.El.BeginAnimation([Windows.Controls.Canvas]::LeftProperty, $ax)
        $s.El.BeginAnimation([Windows.Controls.Canvas]::TopProperty, $ay)
        $lo = New-Object Windows.Media.Animation.DoubleAnimation; $lo.From = 0.1; $lo.To = 1.0
        $lo.Duration = [TimeSpan]::FromMilliseconds(700); $lo.AutoReverse = $true
        $lo.RepeatBehavior = [Windows.Media.Animation.RepeatBehavior]::Forever
        $s.Lamp.BeginAnimation([Windows.UIElement]::OpacityProperty, $lo)
    }
}
function Get-StarCounts {
    switch ("$($script:Cfg.star_count)") { 'low' { 24, 50 } 'mid' { 48, 110 } default { 72, 170 } }
}
function Apply-Neb {
    $f = switch ("$($script:Cfg.neb)") { 'off' { 0.0 } 'soft' { 0.5 } default { 1.0 } }
    foreach ($b in $script:NebBlobs) { $b.Opacity = $f }
}
function Apply-Bg {
    $pr = switch ("$($script:Cfg.bg)") { 'black' { '#05070A', '#000000' } 'deep' { '#0B1A33', '#050E20' } default { '#0A1424', '#060C16' } }
    $g = New-Object Windows.Media.LinearGradientBrush
    $g.StartPoint = New-Object Windows.Point 0, 0; $g.EndPoint = New-Object Windows.Point 0, 1
    [void]$g.GradientStops.Add((GS $pr[0] 0)); [void]$g.GradientStops.Add((GS $pr[1] 1))
    $Shell.Background = $g
}
function Apply-CardStyle {
    $cs = switch ("$($script:Cfg.card_style)") {
        'dark'  { @('#E00B0D14', '#26FFFFFF') }
        'clear' { @('#660A0D14', '#18FFFFFF') }
        default { @('#B3101015', '#1FFFFFFF') }
    }
    try {
        $bg = $script:Win.Resources['CardBg']
        $bd = $script:Win.Resources['CardBd']
        if ($bg -and -not $bg.IsFrozen) { $bg.Color = Col $cs[0] }
        if ($bd -and -not $bd.IsFrozen) { $bd.Color = Col $cs[1] }
    } catch { Log $_ }
}
function Apply-WinBorder {
    switch ("$($script:Cfg.win_border)") {
        'accent' { $Shell.BorderBrush = Br $Th.Acc; $Shell.BorderThickness = New-Object Windows.Thickness 1.5 }
        'none'   { $Shell.BorderBrush = Br '#00000000'; $Shell.BorderThickness = New-Object Windows.Thickness 0 }
        default  { $Shell.BorderBrush = Br $Th.Bd; $Shell.BorderThickness = New-Object Windows.Thickness 1 }
    }
}
function Apply-BgBright {
    switch ("$($script:Cfg.bg_bright)") {
        'dim'    { $BgImg.Opacity = 0.55; $BgShade.Opacity = 1.0 }
        'bright' { $BgImg.Opacity = 1.0;  $BgShade.Opacity = 0.55 }
        default  { $BgImg.Opacity = 0.9;  $BgShade.Opacity = 0.85 }
    }
}
function Get-WinOp {
    $v = [double]$script:Cfg.win_opacity / 100
    if ($v -lt 0.5 -or $v -gt 1) { 1.0 } else { $v }
}
function Apply-WinOpacity {
    $script:Win.BeginAnimation([Windows.UIElement]::OpacityProperty, $null)
    $script:Win.Opacity = [double](Get-WinOp)
}
function Check-Restart {
    $need = ("$($script:Cfg.accent)" -ne $script:AccentLoaded) -or ([int]$script:Cfg.fps -ne $script:FpsLoaded)
    $RestartCard.Visibility = $(if ($need) { 'Visible' } else { 'Collapsed' })
}
function Apply-Scene {
    if (-not $script:BgReady) { return }
    $space = "$($script:Cfg.scene)" -ne 'min'
    # в трее/свёрнутом виде фон не рисуется
    $shown = $script:Win.IsVisible -and ($script:Win.WindowState -ne 'Minimized')
    $BgLayer.Visibility = $(if ($space -and $shown) { 'Visible' } else { 'Collapsed' })
    foreach ($b in $script:NebBlobs) { $b.Visibility = $(if ($space) { 'Collapsed' } else { 'Visible' }) }
}
function Apply-Stars {
    $cnt = Get-StarCounts
    for ($i = 0; $i -lt $script:Dust.Count; $i++) { $script:Dust[$i].Visibility = $(if ($i -lt $cnt[1]) { 'Visible' } else { 'Collapsed' }) }
    Apply-Sats
    World-Motion
    Apply-Scene
    $op = [Windows.UIElement]::OpacityProperty
    $on = ($script:State -eq 'on')
    $active = Stars-Active
    $tint = if ($on) { $Th.Lt } else { '#C9D6FF' }
    $ease = New-Object Windows.Media.Animation.SineEase; $ease.EasingMode = 'EaseInOut'
    foreach ($s in $script:Stars) {
        $s.El.BeginAnimation($op, $null)
        if ($s.Halo) { $s.Halo.BeginAnimation($op, $null) }
        $vis = $(if ($s.Idx -lt $cnt[0]) { 'Visible' } else { 'Collapsed' })
        $s.El.Visibility = $vis
        if ($s.Halo) { $s.Halo.Visibility = $vis }
        if ($vis -eq 'Collapsed') { continue }
        Anim-Color $s.Br $tint 900
        if (-not $active -or (-not $s.Mv -and -not $on)) {
            $s.El.Opacity = $(if ($on) { 0.75 } else { 0.3 })
            if ($s.Halo) { $s.Halo.Opacity = $(if ($on) { 0.5 } else { 0.08 }) }
            continue
        }
        if ($on) {
            Twinkle $s.El (0.40 + 0.25 * $s.A) (0.85 + 0.15 * $s.B) (900 + 1700 * $s.C) (2000 * $s.D) $ease
            if ($s.Halo) { Twinkle $s.Halo (0.35 + 0.2 * $s.A) (0.8 + 0.2 * $s.B) (1500 + 1800 * $s.C) (1500 * $s.D) $ease }
        } else {
            Twinkle $s.El (0.08 + 0.14 * $s.A) (0.35 + 0.3 * $s.B) (1800 + 3200 * $s.C) (2500 * $s.D) $ease
            if ($s.Halo) { Twinkle $s.Halo 0.0 (0.10 + 0.16 * $s.B) (2600 + 3000 * $s.C) (2500 * $s.D) $ease }
        }
    }
}
function Shoot-Star {
    if (-not (Stars-Active) -or -not [bool]$script:Cfg.shoot) { return }
    $r = $script:Rnd
    [Windows.Controls.Canvas]::SetLeft($ShootEl, 30 + $r.NextDouble() * ($SkyW * 0.55))
    [Windows.Controls.Canvas]::SetTop($ShootEl, 20 + $r.NextDouble() * ($SkyH * 0.30))
    $dur = [TimeSpan]::FromMilliseconds(650)
    $ax = New-Object Windows.Media.Animation.DoubleAnimation; $ax.From = 0.0; $ax.To = 260.0; $ax.Duration = $dur
    $ay = New-Object Windows.Media.Animation.DoubleAnimation; $ay.From = 0.0; $ay.To = 138.0; $ay.Duration = $dur
    $ao = New-Object Windows.Media.Animation.DoubleAnimation; $ao.From = 0.95; $ao.To = 0.0; $ao.Duration = $dur
    $ShootT.BeginAnimation([Windows.Media.TranslateTransform]::XProperty, $ax)
    $ShootT.BeginAnimation([Windows.Media.TranslateTransform]::YProperty, $ay)
    $ShootEl.BeginAnimation([Windows.UIElement]::OpacityProperty, $ao)
}

# ---------- страницы ----------
$script:Page = 'main'
$script:Pages = @{ main = $PageMain; set = $PageSet; tg = $PageTg; diag = $PageDiag }
function Show-Page($name) {
    foreach ($pg in $PageMain, $PageSet, $PageTg, $PageDiag) { $pg.Visibility = 'Collapsed' }
    $script:Page = $name
    if ($name -eq 'tg') { Refresh-Tg }
    if ($name -eq 'diag') { try { Refresh-Diag } catch { Log $_ } }
    $page = $script:Pages[$name]
    $page.BeginAnimation([Windows.UIElement]::OpacityProperty, $null)
    if ([bool]$script:Cfg.page_anim) { $page.Opacity = 0; $page.Visibility = 'Visible'; Anim-Num $page ([Windows.UIElement]::OpacityProperty) 1 240 } else { $page.Opacity = 1; $page.Visibility = 'Visible' }
    $BtnGear.Content = $(if ($name -eq 'main') { [string][char]0xE713 } else { [string][char]0xE72B })
}

# ---------- Telegram: настройки TgWsProxy (конфиг %APPDATA%\TgWsProxy\config.json) ----------
$TgDir = Join-Path $env:APPDATA 'TgWsProxy'
$TgCfgPath = Join-Path $TgDir 'config.json'
$DcDefault = @('2:149.154.167.220', '4:149.154.167.220')
function New-Secret {
    $b = New-Object byte[] 16
    $g = [Security.Cryptography.RandomNumberGenerator]::Create(); $g.GetBytes($b); $g.Dispose()
    -join ($b | ForEach-Object { $_.ToString('x2') })
}
function Read-TgCfg {
    $h = @{}
    try {
        if (Test-Path $TgCfgPath) {
            $j = Get-Content $TgCfgPath -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($p in $j.PSObject.Properties) { $h[$p.Name] = $p.Value }
        }
    } catch { Log $_ }
    $d = @{ port = 1443; host = '127.0.0.1'; dc_ip = $DcDefault; verbose = $false; cfproxy = $true; cfproxy_user_domain_enabled = $false; cfproxy_user_domain = '' }
    foreach ($k in $d.Keys) { if (-not $h.ContainsKey($k) -or $null -eq $h[$k]) { $h[$k] = $d[$k] } }
    if ("$($h.secret)" -notmatch '^[0-9a-fA-F]{32}$') { $h.secret = New-Secret }
    if (-not ($h.port -as [int])) { $h.port = 1443 }
    $h
}
function Write-TgCfg($h) {
    try {
        [void][IO.Directory]::CreateDirectory($TgDir)
        $h.dc_ip = [string[]]@($h.dc_ip)
        foreach ($k in 'verbose', 'cfproxy', 'cfproxy_user_domain_enabled') { $h[$k] = [bool]$h[$k] }
        $h.port = [int]$h.port
        $h.check_updates = $false   # прокси не показывает свои окна об обновлении
        $h.autostart = $false       # автозапуском занимается Genesys
        Write-Text $TgCfgPath ($h | ConvertTo-Json -Depth 4)
        $m = Join-Path $TgDir '.first_run_done_mtproto'   # без стартового окна прокси
        if (-not (Test-Path $m)) { Write-Text $m '' }
    } catch { Log $_ }
}
function Get-TgSig($c) { "$($c.port)|$($c.host)|$($c.secret)|$(@($c.dc_ip) -join ',')|$($c.cfproxy)|$($c.cfproxy_user_domain_enabled)|$($c.cfproxy_user_domain)|$($c.verbose)" }
function Get-TgInfo {
    $c = Read-TgCfg
    $h = "$($c.host)".Trim()
    if (-not $h -or $h -eq '0.0.0.0' -or $h -eq '::') { $h = '127.0.0.1' }
    $q = "server=$h&port=$($c.port)&secret=dd$($c.secret)"
    [pscustomobject]@{ Cfg = $c; Host = $h; Port = [int]$c.port; Secret = "$($c.secret)"; Link = "tg://proxy?$q"; Web = "https://t.me/proxy?$q" }
}
# первый запуск: создать конфиг со своим секретом
if ((Test-Path $Tg) -and -not (Test-Path $TgCfgPath)) { Write-TgCfg (Read-TgCfg) }
$script:TgI = Get-TgInfo
$script:TgLoading = $false
function Set-Box($box, $v) { if ($box.Text -ne $v) { $box.Text = $v } }
function Refresh-Tg {
    $script:TgI = Get-TgInfo
    $c = $script:TgI.Cfg
    $script:TgLoading = $true
    $TgLink.Text = $script:TgI.Link
    Set-Box $TgPortBox ([string]$c.port)
    Set-Box $TgHostBox "$($c.host)"
    Set-Box $TgSecretBox "$($c.secret)"
    Set-Box $TgDcBox (@($c.dc_ip) -join "`r`n")
    Set-Box $TgCfDomBox "$($c.cfproxy_user_domain)"
    $TgCfSw.IsChecked = [bool]$c.cfproxy
    $TgCfDomSw.IsChecked = [bool]$c.cfproxy_user_domain_enabled
    $TgCfDomBox.IsEnabled = [bool]$c.cfproxy_user_domain_enabled
    $TgVerbSw.IsChecked = [bool]$c.verbose
    $script:TgLoading = $false
}
function Restart-Tg {
    if (-not (Test-Proc TgWsProxy)) { return }
    Set-Tg $false
    Start-Sleep -Milliseconds 500
    Set-Tg $true
}
# прочитать поля, проверить, сохранить; если прокси работает — перезапустить
function Apply-Tg {
    if ($script:TgLoading) { return }
    $c = Read-TgCfg
    $before = Get-TgSig $c
    $p = 0
    if ([int]::TryParse($TgPortBox.Text.Trim(), [ref]$p) -and $p -ge 1 -and $p -le 65535) { $c.port = $p }
    $hs = $TgHostBox.Text.Trim(); if ($hs -match '^[0-9A-Za-z\.\-:]+$') { $c.host = $hs }
    $sc = $TgSecretBox.Text.Trim(); if ($sc -match '^[0-9a-fA-F]{32}$') { $c.secret = $sc.ToLower() }
    $dc = @($TgDcBox.Text -split '[\r\n,;]+' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    if ($dc.Count -gt 0 -and -not @($dc | Where-Object { $_ -notmatch '^\d{1,3}:(\d{1,3}\.){3}\d{1,3}$' }).Count) { $c.dc_ip = $dc }
    $c.cfproxy = [bool]$TgCfSw.IsChecked
    $c.cfproxy_user_domain_enabled = [bool]$TgCfDomSw.IsChecked
    $c.cfproxy_user_domain = $TgCfDomBox.Text.Trim()
    $c.verbose = [bool]$TgVerbSw.IsChecked
    if ((Get-TgSig $c) -ne $before) { Write-TgCfg $c; Refresh-Tg; Restart-Tg } else { Refresh-Tg }
}
function Copy-Text($text, $btn, $label) {
    $ok = $false
    foreach ($i in 1..3) {
        try { [Windows.Clipboard]::SetText([string]$text); $ok = $true; break } catch { Start-Sleep -Milliseconds 80 }
    }
    if (-not $ok) { Log 'clipboard failed'; return }
    $btn.Content = 'Скопировано ✓'
    $t = New-Object Windows.Threading.DispatcherTimer
    $t.Interval = [TimeSpan]::FromMilliseconds(1600)
    $t.Tag = @($btn, $label)
    $t.Add_Tick({ param($s, $e) $s.Stop(); $s.Tag[0].Content = $s.Tag[1] })
    $t.Start()
}

# ---------- плашки ----------
function Refresh-Chips {
    $g = ("$($script:Cfg.game_mode)" -ne 'off')
    $ChipGame.Text = T $(switch ("$($script:Cfg.game_mode)") { 'all' { 'Игры: вкл' } 'tcp' { 'Игры: TCP' } 'udp' { 'Игры: UDP' } default { 'Игры: выкл' } })
    $DotGame.Fill = Br $(if ($g) { $Th.Acc } else { '#4A4A54' })
    $ChipIp.Text = T $(switch ($script:Cfg.ipset) { 'loaded' { 'IPSet: список' } 'none' { 'IPSet: выкл' } default { 'IPSet: любой' } })
}

# ---------- обновление состояния ----------
$script:State = ''
function Update-UI {
    Check-Occlusion
    $act = Label $script:Cur
    $run = (Test-Proc $WsName)
    if ($script:Proc -and $script:Proc.HasExited -and -not $run -and $script:Wanted) {
        $ac = Get-AntiCheat
        if ($ac) { $script:Err = 'Античит (' + $ac + ') блокирует WinDivert — закройте игру и включите снова' }
        else { $script:Err = 'Процесс остановился. Проверьте антивирус' }
        $script:Wanted = $false; $script:Proc = $null
    }
    if ($run -and -not $script:Since) { $script:Since = Get-Date }
    if (-not $run) { $script:Since = $null }

    $state = if ($script:Err) { 'err' } elseif ($run) { 'on' } else { 'off' }
    if ($state -ne $script:State) {
        $old = $script:State
        $script:State = $state
        if (-not $script:Scan) {
            if ($state -eq 'on') { $script:Cfg.sessions = [int]$script:Cfg.sessions + 1; Set-OffTimer; Add-Evt ('Защита включена: ' + $act); Notify ('Защита включена · ' + $act) }
            elseif ($state -eq 'err') { $script:OffAt = $null; Add-Evt ('Ошибка: ' + $script:Err); Notify 'Защита не запустилась' }
            else { $script:OffAt = $null; if ($old -eq 'on') { Add-Evt 'Защита выключена'; Notify 'Защита выключена' } }
        }
        switch ($state) {
            'on'  { $c = $Th.Acc; $au = 1.0 }
            'err' { $c = '#FF5C6C'; $au = 0.6 }
            default { $c = $Th.Acc; $au = 0.0 }
        }
        Anim-Stop-Color $GlowB ('#8C' + $c.Substring(1)); Anim-Stop-Color $GlowE ('#00' + $c.Substring(1))
        Anim-Stop-Color $AuraC ($(if ($state -eq 'err') { '#55FF5C6C' } else { ('#55' + $Th.Acc.Substring(1)) }))
        Anim-Stop-Color $AuraE ($(if ($state -eq 'err') { '#00FF5C6C' } else { ('#00' + $Th.Acc.Substring(1)) }))
        Anim-Num $Aura ([Windows.UIElement]::OpacityProperty) $au 600
        if ($state -eq 'on') { Set-Pulse $true 0 } elseif ($state -eq 'err') { Set-Pulse $false 0.45 } else { Set-Pulse $false 0.3 }
        Set-World $state $old
        Set-Orbit ($state -eq 'on')
        Apply-Stars
        $StatusText.Foreground = Br $(if ($state -eq 'err') { '#FF5C6C' } else { '#F4F4F5' })
        $StatusText.Text = T $(switch ($state) { 'on' { 'Защита включена' } 'err' { 'Не запустилось' } default { 'Выключено' } })
    }
    if ($script:Scan) { }
    elseif ($state -eq 'on') {
        $ts = (Get-Date) - $script:Since
        $SubText.Text = '{0}  ·  {1:00}:{2:00}:{3:00}' -f $act, [int][Math]::Floor($ts.TotalHours), $ts.Minutes, $ts.Seconds
    } elseif ($state -eq 'err') { $SubText.Text = $script:Err }
    else { $SubText.Text = T 'Нажмите, чтобы включить' }

    $t = (Test-Proc TgWsProxy)
    if ((Get-Date) -gt $script:TgGrace) {
        if ($TgSw.IsChecked -ne $t) { $TgSw.IsChecked = $t }
        if ($TgSw2.IsChecked -ne $t) { $TgSw2.IsChecked = $t }
    }
    $word = (T $(if ($t) { 'Работает' } else { 'Выключен' })).ToLower()
    $TgSub.Text = '{0}:{1}  ·  {2}' -f $script:TgI.Host, $script:TgI.Port, $word
    $TgPageStatus.Text = T $(if ($t) { 'Работает' } else { 'Выключен' })

    $now = Get-Date
    if ($script:LastTick -and $state -eq 'on' -and -not $script:Scan) { $dt = ($now - $script:LastTick).TotalSeconds; if ($dt -gt 0 -and $dt -lt 30) { $script:Cfg.total_sec = [double]$script:Cfg.total_sec + $dt } }
    $script:LastTick = $now
    if (($now - $script:LastSave).TotalSeconds -gt 60) { $script:LastSave = $now; if ($state -eq 'on') { Save-Cfg } }
    if ($script:OffAt -and $now -gt $script:OffAt) { $script:OffAt = $null; Add-Evt 'Сработал таймер отключения'; Notify 'Сработал таймер: защита выключена'; Stop-Zapret }
    if ($script:Page -eq 'diag') { Show-Stats }

    # второй запуск программы просит показать окно
    if ($script:ShowEvt -and $script:ShowEvt.WaitOne(0)) { Show-Win }
}

function Toggle-Zapret {
    if ($script:Scan) { Scan-Stop; return }
    if ((Test-Proc $WsName) -or $script:Wanted) { Stop-Zapret } else { Start-Zapret }
    Update-UI
}

# ---------- значения и события ----------
$hasTg = Test-Path $Tg
if (-not $hasTg) { (N 'RowTg').Visibility = 'Collapsed'; (N 'SecTg').Visibility = 'Collapsed'; (N 'BtnTgPage').Visibility = 'Collapsed' }
foreach ($k in $Keys) { [void]$ProfileList.Items.Add((Label $k)) }
$ProfilePop.PlacementTarget = $ProfileCard
function Apply-CfgToUI {
    $ProfileName.Text = Label $script:Cur
    $ProfileList.SelectedItem = Label $script:Cur
    $TgAutoSw.IsChecked = [bool]$script:Cfg.tg_autostart
    switch ("$($script:Cfg.game_mode)") { 'all' { $RbGAll.IsChecked = $true } 'tcp' { $RbGTcp.IsChecked = $true } 'udp' { $RbGUdp.IsChecked = $true } default { $RbGOff.IsChecked = $true } }
    switch ("$($script:Cfg.yt_ws)") { 'ws-fake' { $RbYFake.IsChecked = $true } 'ws-disorder2' { $RbYDis2.IsChecked = $true } 'disabled' { $RbYOff.IsChecked = $true } default { $RbYDis.IsChecked = $true } }
    $AutoConnSw.IsChecked = [bool]$script:Cfg.auto_connect
    $KeepDrvSw.IsChecked = [bool]$script:Cfg.keep_driver
    $StarsSw.IsChecked = [bool]$script:Cfg.stars
    $RbScene[$(if ("$($script:Cfg.scene)" -eq 'min') { 'min' } else { 'space' })].IsChecked = $true
    switch ($script:Cfg.ipset) { 'loaded' { $RbLoaded.IsChecked = $true } 'none' { $RbNone.IsChecked = $true } default { $RbAny.IsChecked = $true } }
    if ($script:Cfg.close_to_tray) { $RbTray.IsChecked = $true } else { $RbExit.IsChecked = $true }
    $ak = "$($script:Cfg.accent)"; if (-not $SwAcc.ContainsKey($ak)) { $ak = 'blue' }
    $SwAcc[$ak].IsChecked = $true
    foreach ($pair in @(@($RbBg, $script:Cfg.bg, 'night'), @($RbOp, $script:Cfg.win_opacity, '100'), @($RbBr, $script:Cfg.bg_bright, 'normal'), @($RbCs, $script:Cfg.card_style, 'glass'), @($RbWb, $script:Cfg.win_border, 'normal'), @($RbNb, $script:Cfg.neb, 'normal'), @($RbSc, $script:Cfg.star_count, 'high'), @($RbFp, $script:Cfg.fps, '20'))) {
        $key = "$($pair[1])"; if (-not $pair[0].ContainsKey($key)) { $key = $pair[2] }
        $pair[0][$key].IsChecked = $true
    }
    $SatSw.IsChecked = [bool]$script:Cfg.sats; $ShootSw.IsChecked = [bool]$script:Cfg.shoot
    $OrbitSw.IsChecked = [bool]$script:Cfg.orbit; $PageAnimSw.IsChecked = [bool]$script:Cfg.page_anim
    $ParSw.IsChecked = [bool]$script:Cfg.parallax; $PauseOccSw.IsChecked = [bool]$script:Cfg.pause_occluded
    Refresh-Chips
}
function Apply-Look {
    Apply-Bg; Apply-Neb; Apply-CardStyle; Apply-WinBorder; Apply-BgBright; Apply-WinOpacity; Check-Restart
    Set-Orbit ($script:State -eq 'on')
    Apply-Stars
}
$AutoSw.IsChecked = Get-AutoStart
Apply-CfgToUI
(N 'VerText').Text = "Genesys $Version  ·  zapret 2.0"
(N 'AboutVer').Text = "Genesys $Version  ·  zapret 2.0"
try { (N 'AboutLogo').Source = $script:IcoFrame } catch {}
Apply-Bg; Apply-Neb; Apply-CardStyle; Apply-WinBorder; Apply-BgBright; Check-Restart
Refresh-Tg

(N 'TitleBar').Add_MouseLeftButtonDown({ try { $script:Win.DragMove() } catch {} })
function Apply-Topmost {
    $on = [bool]$script:Cfg.topmost
    $script:Win.Topmost = $on
    if ($TopSw) { $TopSw.IsChecked = $on }
    if ($BtnPin) { $BtnPin.Foreground = Br $(if ($on) { $Th.Acc } else { '#E8F0FF' }) }
}
$BtnPin.Add_Click({ $script:Cfg.topmost = -not [bool]$script:Cfg.topmost; Save-Cfg; Apply-Topmost })
(N 'BtnTray').Add_Click({ $script:Win.Hide() })
(N 'BtnMin').Add_Click({ $script:Win.WindowState = 'Minimized' })
(N 'BtnClose').Add_Click({ $script:Win.Close() })
$BtnGear.Add_Click({ if ($script:Page -eq 'main') { Show-Page 'set' } else { Show-Page 'main' } })
(N 'TgNav').Add_Click({ Show-Page 'tg' })
(N 'BtnTgPage').Add_Click({ Show-Page 'tg' })

$PowerBtn.Add_MouseEnter({ Scale-To 1.04 })
$PowerBtn.Add_MouseLeave({ Scale-To 1.0 })
$PowerBtn.Add_MouseLeftButtonDown({ Scale-To 0.95 90 })
$PowerBtn.Add_MouseLeftButtonUp({ Scale-To 1.04; Toggle-Zapret })

$ProfileCard.Add_MouseEnter({ $ProfileCard.Background = Br '#CC1A1A22' })
$ProfileCard.Add_MouseLeave({ $ProfileCard.ClearValue([Windows.Controls.Border]::BackgroundProperty) })
$ProfileCard.Add_MouseLeftButtonUp({
    $ProfileList.Width = [Math]::Max(180, $ProfileCard.ActualWidth - 14)
    $ProfilePop.IsOpen = $true
})
$ProfileList.Add_SelectionChanged({
    $sel = $ProfileList.SelectedItem
    if (-not $sel -or $script:Scan) { return }
    $key = $LabelToKey[[string]$sel]
    $ProfilePop.IsOpen = $false
    if ($key -and $key -ne $script:Cur) {
        $script:Cur = $key; $script:Cfg.last = $key; Save-Cfg
        $ProfileName.Text = [string]$sel
        Restart-Zapret
    }
})

$TgSw.Add_Click({ $v = [bool]$TgSw.IsChecked; $TgSw2.IsChecked = $v; Set-Tg $v })
$TgSw2.Add_Click({ $v = [bool]$TgSw2.IsChecked; $TgSw.IsChecked = $v; Set-Tg $v })
$AutoSw.Add_Click({ Set-AutoStart ([bool]$AutoSw.IsChecked) })
$TgAutoSw.Add_Click({ $script:Cfg.tg_autostart = [bool]$TgAutoSw.IsChecked; Save-Cfg })
$AutoConnSw.Add_Click({ $script:Cfg.auto_connect = [bool]$AutoConnSw.IsChecked; Save-Cfg })
$KeepDrvSw.Add_Click({ $script:Cfg.keep_driver = [bool]$KeepDrvSw.IsChecked; Save-Cfg })
foreach ($rb in $RbGOff, $RbGAll, $RbGTcp, $RbGUdp) {
    $rb.Add_Click({ param($s, $e)
        $script:Cfg.game_mode = @{ RbGOff = 'off'; RbGAll = 'all'; RbGTcp = 'tcp'; RbGUdp = 'udp' }[$s.Name]
        $script:Cfg.game_filter = ($script:Cfg.game_mode -ne 'off')
        Save-Cfg; Refresh-Chips; Restart-Zapret
    })
}
foreach ($rb in $RbYOff, $RbYFake, $RbYDis, $RbYDis2) {
    $rb.Add_Click({ param($s, $e)
        $script:Cfg.yt_ws = @{ RbYOff = 'disabled'; RbYFake = 'ws-fake'; RbYDis = 'ws-disorder'; RbYDis2 = 'ws-disorder2' }[$s.Name]
        Save-Cfg; Restart-Zapret
    })
}
$StarsSw.Add_Click({ $script:Cfg.stars = [bool]$StarsSw.IsChecked; Save-Cfg; Apply-Stars })

# ---------- вкладки настроек и оформление ----------
function Show-SetTab($n) {
    $SetMain.Visibility = $(if ($n -eq 'TabMain') { 'Visible' } else { 'Collapsed' })
    $SetStyle.Visibility = $(if ($n -eq 'TabStyle') { 'Visible' } else { 'Collapsed' })
    $SetAbout.Visibility = $(if ($n -eq 'TabAbout') { 'Visible' } else { 'Collapsed' })
}
foreach ($t in $TabMain, $TabStyle, $TabAbout) { $t.Add_Click({ param($s, $e) Show-SetTab $s.Name }) }
foreach ($k in $Pal.Keys) { $SwAcc[$k].Add_Click({ param($s, $e) $script:Cfg.accent = [string]$s.Tag; Save-Cfg; Check-Restart }) }
foreach ($rb in $RbBg.Values) { $rb.Add_Click({ param($s, $e) $script:Cfg.bg = [string]$s.Tag; Save-Cfg; Apply-Bg }) }
foreach ($rb in $RbOp.Values) { $rb.Add_Click({ param($s, $e) $script:Cfg.win_opacity = [int]$s.Tag; Save-Cfg; Apply-WinOpacity }) }
foreach ($rb in $RbBr.Values) { $rb.Add_Click({ param($s, $e) $script:Cfg.bg_bright = [string]$s.Tag; Save-Cfg; Apply-BgBright }) }
foreach ($rb in $RbCs.Values) { $rb.Add_Click({ param($s, $e) $script:Cfg.card_style = [string]$s.Tag; Save-Cfg; Apply-CardStyle }) }
foreach ($rb in $RbWb.Values) { $rb.Add_Click({ param($s, $e) $script:Cfg.win_border = [string]$s.Tag; Save-Cfg; Apply-WinBorder }) }
foreach ($rb in $RbScene.Values) { $rb.Add_Click({ param($s, $e) $script:Cfg.scene = [string]$s.Tag; Save-Cfg; Apply-Scene }) }
foreach ($rb in $RbLang.Values) { $rb.Add_Click({ param($s, $e) $script:Cfg.lang = [string]$s.Tag; Save-Cfg; Apply-Lang }) }
foreach ($rb in $RbNb.Values) { $rb.Add_Click({ param($s, $e) $script:Cfg.neb = [string]$s.Tag; Save-Cfg; Apply-Neb }) }
foreach ($rb in $RbSc.Values) { $rb.Add_Click({ param($s, $e) $script:Cfg.star_count = [string]$s.Tag; Save-Cfg; Apply-Stars }) }
foreach ($rb in $RbFp.Values) { $rb.Add_Click({ param($s, $e) $script:Cfg.fps = [int]$s.Tag; Save-Cfg; Check-Restart }) }
$SatSw.Add_Click({ $script:Cfg.sats = [bool]$SatSw.IsChecked; Save-Cfg; Apply-Sats })
$ShootSw.Add_Click({ $script:Cfg.shoot = [bool]$ShootSw.IsChecked; Save-Cfg })
$OrbitSw.Add_Click({ $script:Cfg.orbit = [bool]$OrbitSw.IsChecked; Save-Cfg; Set-Orbit ($script:State -eq 'on') })
$PageAnimSw.Add_Click({ $script:Cfg.page_anim = [bool]$PageAnimSw.IsChecked; Save-Cfg })
$ParSw.Add_Click({ $script:Cfg.parallax = [bool]$ParSw.IsChecked; Save-Cfg; if (-not $script:Cfg.parallax) { Move-Par 0 0 } })
$PauseOccSw.Add_Click({ $script:Cfg.pause_occluded = [bool]$PauseOccSw.IsChecked; Save-Cfg; On-VisChange })
function Open-Url($u) { try { Start-Process explorer.exe -ArgumentList $u } catch { Log $_ } }
(N 'LnkFlowseal').Add_Click({ Open-Url 'https://github.com/Flowseal' })
(N 'LnkBolvan').Add_Click({ Open-Url 'https://github.com/bol-van/zapret' })
(N 'LnkDivert').Add_Click({ Open-Url 'https://github.com/basil00/WinDivert' })
function Restart-App {
    try {
        $l = Get-Launch ''
        if ((Test-Proc $WsName) -or $script:Wanted) { Write-Text (Join-Path $Data 'restart.flag') '' }
        if (Test-SchTask $RunTask) { $cmd = "schtasks.exe /Run /TN $RunTask" } else { $cmd = ('"' + $l.Exe + '" ' + $l.Arg) }
        Start-Process cmd.exe -ArgumentList ('/c ping -n 3 127.0.0.1 >nul & ' + $cmd) -WindowStyle Hidden
    } catch { Log $_ }
    Quit-App
}
(N 'BtnRestart').Add_Click({ Restart-App })
foreach ($rb in $RbAny, $RbLoaded, $RbNone) {
    $rb.Add_Click({ param($s, $e)
        $script:Cfg.ipset = @{ RbAny = 'any'; RbLoaded = 'loaded'; RbNone = 'none' }[$s.Name]
        Save-Cfg; Sync-Lists; Refresh-Chips; Restart-Zapret
    })
}
foreach ($rb in $RbTray, $RbExit) {
    $rb.Add_Click({ param($s, $e) $script:Cfg.close_to_tray = ($s.Name -eq 'RbTray'); Save-Cfg })
}

# --- Telegram: поля применяются сразу (при выходе из поля / Enter / переключателе) ---
foreach ($b in $TgPortBox, $TgHostBox, $TgSecretBox, $TgDcBox, $TgCfDomBox) {
    $b.Add_LostFocus({ Apply-Tg })
}
foreach ($b in $TgPortBox, $TgHostBox, $TgSecretBox, $TgCfDomBox) {
    $b.Add_KeyDown({ param($s, $e) if ($e.Key -eq 'Return') { Apply-Tg; [void]$s.MoveFocus((New-Object Windows.Input.TraversalRequest 'Next')) } })
}
foreach ($sw in $TgCfSw, $TgCfDomSw, $TgVerbSw) { $sw.Add_Click({ Apply-Tg }) }
(N 'BtnNewSecret').Add_Click({ $TgSecretBox.Text = New-Secret; Apply-Tg })
(N 'BtnCopySecret').Add_Click({ param($s, $e) Copy-Text ('dd' + $script:TgI.Secret) $s 'Копировать' })
(N 'BtnDcReset').Add_Click({ $TgDcBox.Text = ($DcDefault -join "`r`n"); Apply-Tg })
(N 'BtnCopyLink').Add_Click({ param($s, $e) Copy-Text $script:TgI.Web $s 'Копировать ссылку' })
(N 'BtnOpenTg').Add_Click({ Apply-Tg; try { Start-Process explorer.exe $script:TgI.Link } catch { Log $_ } })
(N 'BtnTgLog').Add_Click({
    $f = Join-Path $TgDir 'proxy.log'
    if (-not (Test-Path $f)) { Write-Text $f "Журнал пока пуст.`r`n" }
    Start-Process notepad.exe $f
})
(N 'BtnTgReset').Add_Click({
    $r = [Windows.MessageBox]::Show($script:Win, 'Сбросить настройки прокси (порт, секрет, серверы)? Секрет изменится — ссылку в Telegram нужно будет добавить заново.', 'Genesys', 'YesNo', 'Question')
    if ($r -ne 'Yes') { return }
    Remove-Item $TgCfgPath -Force -ErrorAction SilentlyContinue
    Write-TgCfg (Read-TgCfg)
    Refresh-Tg; Restart-Tg
})

(N 'BtnDomains').Add_Click({ Sync-Lists; Start-Process notepad.exe (Join-Path $Lists 'list-general-user.txt') })
(N 'BtnData').Add_Click({ Start-Process explorer.exe $Data })
(N 'BtnApp').Add_Click({ Start-Process explorer.exe $Base })
(N 'BtnLog').Add_Click({
    if (-not (Test-Path $Log)) { Write-Text $Log "Ошибок нет.`r`n" }
    Start-Process notepad.exe $Log
})
(N 'BtnReset').Add_Click({
    $r = [Windows.MessageBox]::Show($script:Win, 'Сбросить все настройки Genesys к стандартным?', 'Genesys', 'YesNo', 'Question')
    if ($r -ne 'Yes') { return }
    $script:Cfg = New-Cfg
    if ($Keys -notcontains $script:Cfg.last) { $script:Cfg.last = $Keys[0] }
    $script:Cur = $script:Cfg.last
    Save-Cfg
    Apply-CfgToUI
    Apply-CfgV4
    Show-Stats; Show-ScanResults
    Apply-Look
    Sync-Lists
    Restart-Zapret
})

# ---------- v4g2: события, проверки, автоподбор, диагностика ----------
$script:HttpLoaded = $false
function Ensure-Http { if (-not $script:HttpLoaded) { try { Add-Type -AssemblyName System.Net.Http } catch { Log $_ }; $script:HttpLoaded = $true } }
$DiagList = N 'DiagList'; $ConnList = N 'ConnList'; $StatsText = N 'StatsText'; $ScanText = N 'ScanText'; $EvtBox = N 'EvtBox'
$BtnDiagRun = N 'BtnDiagRun'; $BtnConnRun = N 'BtnConnRun'; $BtnKillSvc = N 'BtnKillSvc'; $BtnFlushDns = N 'BtnFlushDns'
$AutoHealSw = N 'AutoHealSw'; $NotifySw = N 'NotifySw'; $HotkeySw = N 'HotkeySw'; $TopSw = N 'TopSw'
$RbHeal = @{ '5' = (N 'HealRb5'); '15' = (N 'HealRb15'); '30' = (N 'HealRb30') }
$RbOff = @{ '0' = (N 'OffRb0'); '60' = (N 'OffRb60'); '120' = (N 'OffRb120'); '240' = (N 'OffRb240') }
$TargetsPath = Join-Path $Data 'targets.txt'
$DefTargets = @('https://discord.com', 'https://gateway.discord.com', 'https://cdn.discordapp.com', 'https://www.youtube.com', 'https://i.ytimg.com', 'https://www.google.com')
$script:LastTick = $null; $script:LastSave = Get-Date; $script:OffAt = $null; $script:HealFail = 0
$script:Scan = $null; $script:Probe = $null; $script:Hwnd = $null; $script:DiagBad = 0
$script:Evts = New-Object 'Collections.Generic.List[string]'

function Add-Evt($m) {
    try {
        $script:Evts.Add(('{0:HH:mm:ss}  {1}' -f (Get-Date), $m))
        while ($script:Evts.Count -gt 150) { $script:Evts.RemoveAt(0) }
        if ($script:Page -eq 'diag') { $EvtBox.Text = ($script:Evts -join "`r`n"); $EvtBox.ScrollToEnd() }
    } catch {}
}
function Notify($m) {
    try { if ($script:Cfg.notify -and $ni -and -not $script:Win.IsVisible) { $ni.ShowBalloonTip(2500, 'Genesys', [string]$m, [Windows.Forms.ToolTipIcon]::Info) } } catch {}
}
function Get-Targets {
    $r = @()
    if (Test-Path $TargetsPath) {
        try { foreach ($ln in (Get-Content $TargetsPath -Encoding UTF8)) { $t = "$ln".Trim(); if ($t -match '^https?://\S+$') { $r += $t } } } catch {}
    }
    if ($r.Count -eq 0) { $r = $DefTargets }
    $r
}
function Ensure-Targets {
    if (-not (Test-Path $TargetsPath)) { Write-Text $TargetsPath ("# Адреса для проверки связи: по одному в строке, начиная с https://`r`n" + ($DefTargets -join "`r`n") + "`r`n") }
}
function Set-OffTimer {
    $mn = [int]$script:Cfg.off_timer
    if ($mn -gt 0 -and $script:State -eq 'on') { $script:OffAt = (Get-Date).AddMinutes($mn) } else { $script:OffAt = $null }
}
function Show-Stats {
    $t = [int][double]$script:Cfg.total_sec
    $StatsText.Text = 'Запусков защиты: {0}   ·   Всего защищено: {1} ч {2} мин' -f [int]$script:Cfg.sessions, [int][Math]::Floor($t / 3600), [int][Math]::Floor(($t % 3600) / 60)
}
function Show-ScanResults {
    $sl = @($script:Cfg.scan_last)
    if ($sl.Count -eq 0 -or "$($sl[0])" -eq '') { $ScanText.Text = 'Подбор ещё не запускался'; return }
    $lines = @("$($script:Cfg.scan_date)")
    foreach ($e in $sl) { $f = "$e".Split('|'); if ($f.Count -ge 4) { $lines += ('{0}  ·  {1} из {2}  ·  {3} мс' -f $f[0], $f[1], $f[2], $f[3]) } }
    $ScanText.Text = ($lines -join "`r`n")
}
function Refresh-Diag {
    Show-Stats; Show-ScanResults
    $EvtBox.Text = ($script:Evts -join "`r`n"); $EvtBox.ScrollToEnd()
    if ($DiagList.Children.Count -eq 0) { Add-DiagRow 2 'Нажмите «Проверить», чтобы просканировать систему' }
}
function Set-Profile($key) {
    if (-not $key -or $key -eq $script:Cur -or $script:Scan) { return }
    $script:Cur = $key; $script:Cfg.last = $key; Save-Cfg
    $ProfileName.Text = Label $key; $ProfileList.SelectedItem = Label $key
    Add-Evt ('Профиль: ' + (Label $key))
    Restart-Zapret
}

# --- быстрый автоподбор профиля v2 ---
function Get-ScanOrder {
    # сначала проверяем текущий и самые результативные профили — обычно рабочий находится за 3-6 сек
    $prioLabels = @((Label $script:Cur), 'ALT7', 'ALT', 'ALT2', 'ALT3', 'ALT4', 'ALT5', 'ALT6', 'FAKE TLS AUTO', 'ALT8', 'ALT9', 'ALT10', 'ALT11', 'Default')
    $out = New-Object Collections.Generic.List[string]
    foreach ($pl in $prioLabels) {
        if ($LabelToKey.ContainsKey($pl)) {
            $k = $LabelToKey[$pl]
            if (-not $out.Contains($k)) { $out.Add($k) }
        }
    }
    foreach ($k in $Keys) { if (-not $out.Contains($k)) { $out.Add($k) } }
    @($out)
}
function New-ScanClient([double]$sec) {
    Ensure-Http
    $hd = New-Object Net.Http.HttpClientHandler
    $hd.AllowAutoRedirect = $false
    $hd.UseCookies = $false
    $hd.UseProxy = $false
    $h = New-Object Net.Http.HttpClient -ArgumentList $hd, $true
    $h.Timeout = [TimeSpan]::FromSeconds($sec)
    $h.DefaultRequestHeaders.ConnectionClose = $true
    $h.DefaultRequestHeaders.TryAddWithoutValidation('User-Agent', 'Mozilla/5.0') | Out-Null
    $h
}
function Test-HttpValid($task, [string]$origUrl) {
    if ($task.Status -ne 'RanToCompletion') { return $false }
    try {
        $resp = $task.Result
        $code = [int]$resp.StatusCode
        if ($code -ge 500) { return $false }
        # защита от редиректов на страницу-заглушку провайдера
        if ($code -ge 300 -and $code -lt 400 -and $resp.Headers.Location) {
            $loc = $resp.Headers.Location
            if ($loc.IsAbsoluteUri) {
                $oh = ([Uri]$origUrl).Host.ToLower()
                $lh = $loc.Host.ToLower()
                $oBase = ($oh -split '\.')[-2..-1] -join '.'
                if ($lh -notlike "*$oBase" -and $lh -notlike '*google.*' -and $lh -notlike '*youtube.*' -and $lh -notlike '*discord*') { return $false }
            }
        }
        return $true
    } catch { return $false }
}
function Scan-Next {
    $sc = $script:Scan
    if ($sc.Idx -ge $sc.Plist.Count) { Scan-Finish; return }
    $k = $sc.Plist[$sc.Idx]
    $script:Cur = $k
    Start-Zapret -NoSync
    $AutoSub.Text = '{0} {1}/{2}: {3}' -f (T 'Проверка'), ($sc.Idx + 1), $sc.Plist.Count, (Label $k)
    $sc.Phase = 'wait'; $sc.T0 = Get-Date
}
function Scan-Tick {
    $sc = $script:Scan
    if (-not $sc) { return }
    if ($sc.Phase -eq 'wait') {
        $el = ((Get-Date) - $sc.T0).TotalMilliseconds
        if ($el -lt 650) { return }
        if (-not (Test-Proc $WsName)) { $sc.Scores[$sc.Plist[$sc.Idx]] = -1; $sc.Idx++; Scan-Next; return }
        $h = New-ScanClient 2.2
        $sc.Client = $h
        $sc.Tasks = @(foreach ($u in $sc.Targets) {
            $req = New-Object Net.Http.HttpRequestMessage -ArgumentList ([Net.Http.HttpMethod]::Head), $u
            $h.SendAsync($req, [Net.Http.HttpCompletionOption]::ResponseHeadersRead)
        })
        $sc.Phase = 'test'; $sc.T0 = Get-Date
        return
    }
    if ($sc.Phase -eq 'test') {
        $done = 0; $ok = 0; $fail = 0
        for ($i = 0; $i -lt $sc.Tasks.Count; $i++) {
            $tk = $sc.Tasks[$i]
            if ($tk.IsCompleted) {
                $done++
                if (Test-HttpValid $tk $sc.Targets[$i]) { $ok++ } else { $fail++ }
            }
        }
        $el = ((Get-Date) - $sc.T0).TotalMilliseconds
        # ранний сброс: если за 1.2с уже есть 2+ сброса от DPI и 0 успехов — не ждём полный таймаут
        $earlyDead = ($el -ge 1200 -and $ok -eq 0 -and $fail -ge 2)
        if ($done -lt $sc.Tasks.Count -and $el -lt 2600 -and -not $earlyDead) { return }
        $key = $sc.Plist[$sc.Idx]
        $sc.Scores[$key] = $ok; $sc.Ms[$key] = [int]$el
        try { $sc.Client.Dispose() } catch {}
        $sc.Idx++
        if ($ok -eq $sc.Tasks.Count) { Scan-Finish; return }
        Scan-Next
    }
}
function Scan-Finish {
    $sc = $script:Scan
    $script:ScanT.Stop()
    $total = $sc.Targets.Count
    $rank = @($sc.Plist | Where-Object { $sc.Scores.ContainsKey($_) } | Sort-Object @{ Expression = { $sc.Scores[$_] }; Descending = $true }, @{ Expression = { $sc.Ms[$_] }; Descending = $false })
    $best = $null
    if ($rank.Count -gt 0 -and $sc.Scores[$rank[0]] -gt 0) { $best = $rank[0] }
    $script:Cfg.scan_last = @($rank | Select-Object -First 8 | ForEach-Object { '{0}|{1}|{2}|{3}' -f (Label $_), ($sc.Scores[$_]), $total, ([int]$sc.Ms[$_]) })
    $script:Cfg.scan_date = Get-Date -Format 'dd.MM.yyyy HH:mm'
    $silent = $sc.Silent; $orig = $sc.Orig
    $script:Scan = $null
    $BtnAuto.Content = T 'Подобрать'
    if ($best) {
        $bs = $sc.Scores[$best]
        $script:Cur = $best; $script:Cfg.last = $best
        $ProfileName.Text = Label $best; $ProfileList.SelectedItem = Label $best
        Start-Zapret -NoSync
        $AutoSub.Text = '{0}: {1}/{2} ({3} мс)' -f (Label $best), $bs, $total, ([int]$sc.Ms[$best])
        Add-Evt ('Автоподбор: выбран {0} ({1} из {2}, {3} мс)' -f (Label $best), $bs, $total, ([int]$sc.Ms[$best]))
        Notify ('Подобран профиль ' + (Label $best))
    } else {
        $script:Cur = $orig
        if ($silent) { Start-Zapret -NoSync } else { Stop-Zapret }
        $AutoSub.Text = T 'Рабочий профиль не найден'
        Add-Evt 'Автоподбор: рабочий профиль не найден'
        Notify 'Автоподбор: рабочий профиль не найден'
    }
    Save-Cfg
    Update-UI
    if ($script:Page -eq 'diag') { Show-ScanResults }
}
function Scan-Stop {
    if (-not $script:Scan) { return }
    $script:ScanT.Stop()
    try { $script:Scan.Client.Dispose() } catch {}
    $script:Cur = $script:Scan.Orig
    $script:Scan = $null
    Stop-Zapret
    $BtnAuto.Content = T 'Подобрать'
    $AutoSub.Text = T 'Подбор остановлен'
    Add-Evt 'Автоподбор остановлен'
    Update-UI
}
function Scan-Start($silent = $false) {
    if ($script:Scan -or $script:Probe) { return }
    Sync-Lists
    $plist = Get-ScanOrder
    $script:Scan = @{ Plist = $plist; Idx = 0; Scores = @{}; Ms = @{}; Phase = 'wait'; T0 = Get-Date; Tasks = @(); Client = $null; Orig = $script:Cur; Silent = [bool]$silent; Targets = @(Get-Targets) }
    $BtnAuto.Content = T 'Стоп'
    Add-Evt $(if ($silent) { 'Автоподбор (авто-восстановление) запущен' } else { 'Автоподбор запущен' })
    Stop-Process -Name $WsName -Force -ErrorAction SilentlyContinue
    Scan-Next
    $script:ScanT.Start()
}
$script:ScanT = New-Object Windows.Threading.DispatcherTimer
$script:ScanT.Interval = [TimeSpan]::FromMilliseconds(150)
$script:ScanT.Add_Tick({ try { Scan-Tick } catch { Log $_; Scan-Stop } })
$BtnAuto.Add_Click({ if ($script:Scan) { Scan-Stop } else { Scan-Start } })

# --- проверка связи (диагностика и авто-восстановление) ---
function Probe-Start($mode) {
    if ($script:Probe -or $script:Scan) { return }
    Ensure-Targets
    $tg = @(Get-Targets)
    Ensure-Http
    $h = New-Object Net.Http.HttpClient
    $h.Timeout = [TimeSpan]::FromSeconds(6)
    $tasks = @(foreach ($u in $tg) { $h.GetAsync($u, [Net.Http.HttpCompletionOption]::ResponseHeadersRead) })
    $script:Probe = @{ Mode = $mode; Client = $h; Targets = $tg; Tasks = $tasks; T0 = Get-Date; Ms = @{} }
    if ($mode -eq 'diag') { $BtnConnRun.Content = 'Проверяю…'; $BtnConnRun.IsEnabled = $false }
    $script:ProbeT.Start()
}
function Probe-Tick {
    $pr = $script:Probe
    if (-not $pr) { $script:ProbeT.Stop(); return }
    $el = ((Get-Date) - $pr.T0).TotalMilliseconds
    for ($i = 0; $i -lt $pr.Tasks.Count; $i++) { if ($pr.Tasks[$i].IsCompleted -and -not $pr.Ms.ContainsKey($i)) { $pr.Ms[$i] = [int]$el } }
    if ($pr.Ms.Count -lt $pr.Tasks.Count -and $el -lt 7000) { return }
    $script:ProbeT.Stop()
    $script:Probe = $null
    $ok = 0; $lines = @()
    for ($i = 0; $i -lt $pr.Tasks.Count; $i++) {
        $hn = ([Uri]$pr.Targets[$i]).Host
        if ($pr.Tasks[$i].Status -eq 'RanToCompletion') { $ok++; $lines += ('✓  {0}  ·  {1} мс' -f $hn, [int]$pr.Ms[$i]) } else { $lines += ('✗  {0}  ·  нет ответа' -f $hn) }
    }
    try { $pr.Client.Dispose() } catch {}
    $tot = $pr.Tasks.Count
    if ($pr.Mode -eq 'diag') {
        $ConnList.Text = ($lines -join "`r`n")
        $BtnConnRun.Content = 'Проверить'; $BtnConnRun.IsEnabled = $true
        Add-Evt ('Проверка связи: {0} из {1}' -f $ok, $tot)
    } else {
        if ($ok * 2 -lt $tot) {
            $script:HealFail++
            Add-Evt ('Авто-проверка: открылось {0} из {1} ({2}/2)' -f $ok, $tot, $script:HealFail)
            if ($script:HealFail -ge 2 -and $script:State -eq 'on' -and -not $script:Scan) {
                $script:HealFail = 0
                Notify 'Связь пропала — подбираю другой профиль'
                Scan-Start $true
            }
        } else { $script:HealFail = 0 }
    }
}
$script:ProbeT = New-Object Windows.Threading.DispatcherTimer
$script:ProbeT.Interval = [TimeSpan]::FromMilliseconds(150)
$script:ProbeT.Add_Tick({ try { Probe-Tick } catch { Log $_; $script:Probe = $null; $script:ProbeT.Stop(); $BtnConnRun.IsEnabled = $true; $BtnConnRun.Content = 'Проверить' } })
$script:HealT = New-Object Windows.Threading.DispatcherTimer
$script:HealT.Add_Tick({ try { if ($script:State -eq 'on' -and -not $script:Scan -and -not $script:Probe) { Probe-Start 'heal' } } catch { Log $_ } })
function Apply-Heal {
    $script:HealT.Stop(); $script:HealFail = 0
    if ($script:Cfg.auto_heal) {
        $mn = [int]$script:Cfg.heal_min; if ($mn -lt 1) { $mn = 15 }
        $script:HealT.Interval = [TimeSpan]::FromMinutes($mn); $script:HealT.Start()
    }
}

# --- проверка системы ---
function Add-DiagRow($lvl, $text) {
    $tb = New-Object Windows.Controls.TextBlock
    $tb.TextWrapping = 'Wrap'; $tb.FontSize = 12.5
    $tb.Margin = New-Object Windows.Thickness(0, 4, 0, 0)
    if ($lvl -eq 1) { $mark = '✓'; $c = $Th.Acc } elseif ($lvl -eq 0) { $mark = '✗'; $c = '#FF5C6C'; $script:DiagBad++ } else { $mark = '!'; $c = '#F2B84B'; $script:DiagBad++ }
    $tb.Text = "$mark  $text"
    $tb.Foreground = Br $c
    [void]$DiagList.Children.Add($tb)
}
function Run-Diag {
    $DiagList.Children.Clear(); $script:DiagBad = 0
    $adm = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if ($adm) { Add-DiagRow 1 'Права администратора есть' } else { Add-DiagRow 0 'Нет прав администратора — защита не заработает' }
    $miss = @(@('winws2.exe', 'WinDivert.dll', 'WinDivert64.sys', 'cygwin1.dll') | Where-Object { -not (Test-Path (Join-Path $Bin $_)) }) + @(@('blobs.lua', 'zapret-lib.lua', 'zapret-antidpi.lua', 'wssize-compensate.lua', 'wssize-retry.lua') | Where-Object { -not (Test-Path (Join-Path $ZapDir "lua\$_")) })
    if ($miss.Count -eq 0) { Add-DiagRow 1 'Файлы движка на месте' } else { Add-DiagRow 0 ('Не найдены файлы: ' + ($miss -join ', ') + ' (возможно, удалил антивирус)') }
    $svc = Get-Service -Name 'zapret' -ErrorAction SilentlyContinue
    if ($svc) { Add-DiagRow 2 ('Найдена служба zapret (' + $svc.Status + ') — она конфликтует с Genesys'); $BtnKillSvc.Visibility = 'Visible' } else { Add-DiagRow 1 'Старой службы zapret нет'; $BtnKillSvc.Visibility = 'Collapsed' }
    $ext = @([Diagnostics.Process]::GetProcessesByName($WsName) + [Diagnostics.Process]::GetProcessesByName('winws') | Where-Object { try { $_.MainModule.FileName -ne $Winws } catch { $false } })
    if ($ext.Count -gt 0) { Add-DiagRow 2 'Запущен сторонний winws/winws2 — закройте его' } else { Add-DiagRow 1 'Сторонних winws нет' }
    if (Test-Proc goodbyedpi) { Add-DiagRow 2 'Запущен GoodbyeDPI — он может мешать' }
    $wd = Get-Service -Name 'WinDivert' -ErrorAction SilentlyContinue
    if ($wd) { Add-DiagRow 1 ('Драйвер WinDivert: ' + $wd.Status) } else { Add-DiagRow 1 'Драйвер WinDivert не загружен (появится при включении защиты)' }
    $ac = Get-AntiCheat
    if ($ac) { Add-DiagRow 2 ('Активен античит (' + $ac + ') — включён безопасный режим WinDivert') } else { Add-DiagRow 1 'Конфликтующих античитов не запущено' }
    try {
        $ar = [Net.Dns]::BeginGetHostAddresses('discord.com', $null, $null)
        if ($ar.AsyncWaitHandle.WaitOne(3500)) { $ad = [Net.Dns]::EndGetHostAddresses($ar); Add-DiagRow 1 ('DNS: discord.com → ' + $ad[0]) } else { Add-DiagRow 2 'DNS: discord.com не отвечает больше 3 секунд' }
    } catch { Add-DiagRow 0 'DNS: не удалось определить адрес discord.com' }
    if ($hasTg) {
        $tgRun = Test-Proc TgWsProxy
        $listen = $false
        try { $listen = @([Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().GetActiveTcpListeners() | Where-Object { $_.Port -eq [int]$script:TgI.Port }).Count -gt 0 } catch {}
        if ($tgRun -and $listen) { Add-DiagRow 1 ('Telegram прокси слушает порт ' + $script:TgI.Port) }
        elseif ($tgRun) { Add-DiagRow 2 ('Telegram прокси запущен, но порт ' + $script:TgI.Port + ' не слушается') }
        else { Add-DiagRow 1 'Telegram прокси выключен' }
    }
    Add-DiagRow 1 ('Windows ' + [Environment]::OSVersion.Version + '  ·  PowerShell ' + $PSVersionTable.PSVersion)
    Add-Evt ('Диагностика: замечаний {0}' -f $script:DiagBad)
}
$BtnDiagRun.Add_Click({ try { Run-Diag } catch { Log $_ } })
$BtnConnRun.Add_Click({ try { Probe-Start 'diag' } catch { Log $_; $BtnConnRun.IsEnabled = $true } })
$BtnKillSvc.Add_Click({
    $r = [Windows.MessageBox]::Show('Остановить и удалить старую службу zapret? Она конфликтует с Genesys.', 'Genesys', 'YesNo', 'Question')
    if ($r -eq 'Yes') {
        try { Start-Process sc.exe -ArgumentList 'stop zapret' -WindowStyle Hidden -Wait; Start-Process sc.exe -ArgumentList 'delete zapret' -WindowStyle Hidden -Wait; Add-Evt 'Служба zapret удалена' } catch { Log $_ }
        Run-Diag
    }
})
$BtnFlushDns.Add_Click({ try { Start-Process ipconfig.exe -ArgumentList '/flushdns' -WindowStyle Hidden; $BtnFlushDns.Content = T 'Готово'; Add-Evt 'DNS-кэш сброшен' } catch { Log $_ } })
(N 'BtnUnloadWd').Add_Click({ if (Get-AntiCheat) { [void][Windows.MessageBox]::Show('Сначала закройте игру с античитом.', 'Genesys'); return }; Stop-Zapret -FullUnload; Add-Evt 'Драйвер WinDivert выгружен'; Run-Diag })
(N 'BtnDiagTargets').Add_Click({ try { Ensure-Targets; Start-Process notepad.exe $TargetsPath } catch { Log $_ } })
(N 'BtnStatReset').Add_Click({ $script:Cfg.sessions = 0; $script:Cfg.total_sec = 0; Save-Cfg; Show-Stats })
(N 'BtnEvtCopy').Add_Click({ param($s, $e) Copy-Text ($script:Evts -join "`r`n") $s 'Копировать' })
(N 'BtnEvtClear').Add_Click({ $script:Evts.Clear(); $EvtBox.Text = '' })
$RowDiag = N 'RowDiag'
$RowDiag.Add_MouseEnter({ $RowDiag.Background = Br '#CC1A1A22' })
$RowDiag.Add_MouseLeave({ $RowDiag.ClearValue([Windows.Controls.Border]::BackgroundProperty) })
$RowDiag.Add_MouseLeftButtonUp({ Show-Page 'diag' })

# --- горячая клавиша ---
function Apply-Hotkey {
    try {
        if (-not $script:Hwnd) { return }
        [void][Genesys.Hot]::UnregisterHotKey($script:Hwnd, 9001)
        if ($script:Cfg.hotkey) {
            $okh = [Genesys.Hot]::RegisterHotKey($script:Hwnd, 9001, 0x4003, 0x47)
            if (-not $okh) { Add-Evt 'Горячая клавиша Ctrl+Alt+G занята другой программой' }
        }
    } catch { Log $_ }
}
function Init-Hotkey {
    try {
        $script:Hwnd = (New-Object Windows.Interop.WindowInteropHelper $script:Win).EnsureHandle()
        $src = [Windows.Interop.HwndSource]::FromHwnd($script:Hwnd)
        $script:HotHook = [Windows.Interop.HwndSourceHook]{
            param($hw, $msg, $wp, $lp, [ref]$hd)
            if ($msg -eq 0x312 -and $wp.ToInt32() -eq 9001) { try { [void](Toggle-Zapret) } catch {}; $hd.Value = $true }
            [IntPtr]::Zero
        }
        $src.AddHook($script:HotHook)
        Apply-Hotkey
    } catch { Log $_ }
}

# --- настройки: экспорт / импорт ---
function Export-Cfg {
    $d = New-Object Windows.Forms.SaveFileDialog
    $d.Filter = 'Настройки Genesys (*.json)|*.json'; $d.FileName = 'genesys-settings.json'
    if ($d.ShowDialog() -eq 'OK') { try { Save-Cfg; Copy-Item $CfgPath $d.FileName -Force; Add-Evt 'Настройки сохранены в файл' } catch { Log $_ } }
}
function Import-Cfg {
    $d = New-Object Windows.Forms.OpenFileDialog
    $d.Filter = 'Настройки Genesys (*.json)|*.json'
    if ($d.ShowDialog() -eq 'OK') {
        try {
            $j = Get-Content $d.FileName -Raw -Encoding UTF8 | ConvertFrom-Json
            $def = New-Cfg
            foreach ($pp in $j.PSObject.Properties) { if ($def.ContainsKey($pp.Name) -and $pp.Name -notin 'sessions', 'total_sec') { $script:Cfg[$pp.Name] = $pp.Value } }
            Save-Cfg; Restart-App
        } catch { Log $_; [void][Windows.MessageBox]::Show('Не удалось прочитать файл настроек', 'Genesys') }
    }
}
(N 'BtnExport').Add_Click({ Export-Cfg })
(N 'BtnImport').Add_Click({ Import-Cfg })

# --- настройки автоматики ---
function Apply-CfgV4 {
    $AutoHealSw.IsChecked = [bool]$script:Cfg.auto_heal; $NotifySw.IsChecked = [bool]$script:Cfg.notify
    $HotkeySw.IsChecked = [bool]$script:Cfg.hotkey; $TopSw.IsChecked = [bool]$script:Cfg.topmost
    foreach ($pair in @(@($RbHeal, $script:Cfg.heal_min, '15'), @($RbOff, $script:Cfg.off_timer, '0'))) {
        $key = "$($pair[1])"; if (-not $pair[0].ContainsKey($key)) { $key = $pair[2] }
        $pair[0][$key].IsChecked = $true
    }
    Apply-Topmost
    Apply-Heal
}
$AutoHealSw.Add_Click({ $script:Cfg.auto_heal = [bool]$AutoHealSw.IsChecked; Save-Cfg; Apply-Heal; Add-Evt $(if ($script:Cfg.auto_heal) { 'Авто-восстановление включено' } else { 'Авто-восстановление выключено' }) })
foreach ($rb in $RbHeal.Values) { $rb.Add_Click({ param($s, $e) $script:Cfg.heal_min = [int]$s.Tag; Save-Cfg; Apply-Heal }) }
foreach ($rb in $RbOff.Values) { $rb.Add_Click({ param($s, $e) $script:Cfg.off_timer = [int]$s.Tag; Save-Cfg; Set-OffTimer }) }
$NotifySw.Add_Click({ $script:Cfg.notify = [bool]$NotifySw.IsChecked; Save-Cfg })
$HotkeySw.Add_Click({ $script:Cfg.hotkey = [bool]$HotkeySw.IsChecked; Save-Cfg; Apply-Hotkey })
$TopSw.Add_Click({ $script:Cfg.topmost = [bool]$TopSw.IsChecked; Save-Cfg; Apply-Topmost })
Apply-CfgV4
Show-ScanResults

# ---------- трей ----------
$ni = New-Object Windows.Forms.NotifyIcon
try { $ni.Icon = New-Object Drawing.Icon($Ico) } catch { $ni.Icon = [Drawing.SystemIcons]::Application }
$ni.Text = 'Genesys'
function Show-Win { $script:Win.Show(); $script:Win.WindowState = 'Normal'; [void]$script:Win.Activate() }
function Quit-App {
    $script:Quit = $true
    try { $script:ScanT.Stop(); $script:ProbeT.Stop(); $script:HealT.Stop() } catch {}
    try { Save-Cfg; [void][Genesys.Hot]::UnregisterHotKey($script:Hwnd, 9001) } catch {}
    Stop-Zapret -FullUnload; Stop-Process -Name TgWsProxy -Force -ErrorAction SilentlyContinue
    $ni.Visible = $false; $ni.Dispose()
    $app.Shutdown()
}
$cm = New-Object Windows.Forms.ContextMenuStrip
$cm.ShowImageMargin = $true
$cm.Font = New-Object Drawing.Font -ArgumentList 'Segoe UI', ([single]9.5)
$cm.BackColor = [Drawing.ColorTranslator]::FromHtml('#0D111A')
$cm.ForeColor = [Drawing.ColorTranslator]::FromHtml('#F4F4F5')
try { $cm.Renderer = New-Object Genesys.DarkTrayRenderer -ArgumentList $Th.Acc, $Th.Hov, $Th.Bd } catch { Log $_ }
$script:miOpen = $cm.Items.Add('Открыть', $null, { Show-Win })
$script:miToggle = $cm.Items.Add('Вкл / выкл', $null, { Toggle-Zapret })
[void]$cm.Items.Add((New-Object Windows.Forms.ToolStripSeparator))
function Fill-TrayList {
    $script:miOpen.Text = T 'Открыть'
    $script:miToggle.Text = T 'Вкл / выкл'
    $script:miProf.Text = T 'Профиль'
    $script:miScan.Text = T 'Автоподбор профиля'
    $script:miTg.Text = T 'Telegram прокси'
    $script:miQuit.Text = T 'Выход'
    $script:miProf.DropDownItems.Clear()
    $script:miProf.DropDown.BackColor = $cm.BackColor
    $script:miProf.DropDown.ForeColor = $cm.ForeColor
    try { $script:miProf.DropDown.Renderer = $cm.Renderer } catch {}
    foreach ($kk in $Keys) {
        $mi = New-Object Windows.Forms.ToolStripMenuItem (Label $kk)
        $mi.Tag = $kk; $mi.Checked = ($kk -eq $script:Cur)
        $mi.ForeColor = $cm.ForeColor
        $mi.Add_Click({ param($s, $e) try { Set-Profile ([string]$s.Tag) } catch { Log $_ } })
        [void]$script:miProf.DropDownItems.Add($mi)
    }
}
$script:miProf = New-Object Windows.Forms.ToolStripMenuItem 'Профиль'
[void]$cm.Items.Add($script:miProf)
$script:miScan = $cm.Items.Add('Автоподбор профиля', $null, { if (-not $script:Scan) { Scan-Start } })
$script:miTg = New-Object Windows.Forms.ToolStripMenuItem 'Telegram прокси'
$script:miTg.Add_Click({ Set-Tg (-not (Test-Proc TgWsProxy)) })
if ($hasTg) { [void]$cm.Items.Add($script:miTg) }
[void]$cm.Items.Add((New-Object Windows.Forms.ToolStripSeparator))
$script:miQuit = $cm.Items.Add('Выход', $null, { Quit-App })
Fill-TrayList
$cm.Add_Opening({
    try { Fill-TrayList } catch { Log $_ }
    $script:miTg.Checked = (Test-Proc TgWsProxy)
})
$ni.ContextMenuStrip = $cm
$ni.Add_MouseClick({ param($s, $e) if ($e.Button -eq 'Left') { Show-Win } })
$ni.Visible = $true

$script:Quit = $false
$win.Add_Closing({
    param($s, $e)
    if ($script:Quit) { return }
    $e.Cancel = $true
    if ($script:Cfg.close_to_tray) { $s.Hide() } else { Quit-App }
})
$script:TrimT = New-Object Windows.Threading.DispatcherTimer
$script:TrimT.Interval = [TimeSpan]::FromSeconds(3)
$script:TrimT.Add_Tick({ $script:TrimT.Stop(); Trim-Memory })
function On-VisChange {
    Apply-Stars
    $hid = Is-WinPaused
    $timer.Interval = [TimeSpan]::FromMilliseconds($(if ($hid) { 3000 } else { 1000 }))
    $script:TrimT.Stop()
    if ($hid) { $script:TrimT.Start() }
}
$win.Add_IsVisibleChanged({ On-VisChange })
$win.Add_StateChanged({ On-VisChange })
$win.Add_Activated({ On-VisChange })
$win.Add_Deactivated({ On-VisChange })

# ---------- запуск ----------
$app = New-Object Windows.Application
$app.ShutdownMode = 'OnExplicitShutdown'
$app.Add_DispatcherUnhandledException({ param($s, $e) $e.Handled = $true; Log $e.Exception.ToString() })

$timer = New-Object Windows.Threading.DispatcherTimer
$timer.Interval = [TimeSpan]::FromMilliseconds(1000)
$timer.Add_Tick({ try { Update-UI } catch { Log $_ } })
$timer.Start()

$script:ShTimer = New-Object Windows.Threading.DispatcherTimer
$script:ShTimer.Interval = [TimeSpan]::FromSeconds(8)
$script:ShTimer.Add_Tick({
    try { Shoot-Star } catch { Log $_ }
    $lo = $(if ($script:State -eq 'on') { 4 } else { 9 })
    $script:ShTimer.Interval = [TimeSpan]::FromSeconds($lo + 7 * $script:Rnd.NextDouble())
})
$script:ShTimer.Start()

function Anim-Drift($tt, $ax, $ay, $sec) {
    $x = New-Object Windows.Media.Animation.DoubleAnimation -ArgumentList ([double](-$ax)), ([double]$ax), (New-Object Windows.Duration ([TimeSpan]::FromSeconds($sec)))
    $x.AutoReverse = $true; $x.RepeatBehavior = [Windows.Media.Animation.RepeatBehavior]::Forever; $x.EasingFunction = $script:EaseSine
    $y = New-Object Windows.Media.Animation.DoubleAnimation -ArgumentList ([double]$ay), ([double](-$ay)), (New-Object Windows.Duration ([TimeSpan]::FromSeconds($sec * 1.3)))
    $y.AutoReverse = $true; $y.RepeatBehavior = [Windows.Media.Animation.RepeatBehavior]::Forever; $y.EasingFunction = $script:EaseSine
    Loop-Add 'bg' $tt ([Windows.Media.TranslateTransform]::XProperty) $x
    Loop-Add 'bg' $tt ([Windows.Media.TranslateTransform]::YProperty) $y
}
function Make-StarTile($hostCv, $img, $sec) {
    # 2 кэшированных Image вместо тайлового ImageBrush — GPU двигает готовую текстуру без пересборки на каждом кадре
    $w = [double]$img.PixelWidth; $h = [double]$img.PixelHeight
    $inner = New-Object Windows.Controls.Canvas
    $inner.Width = $w; $inner.Height = $h * 2; $inner.IsHitTestVisible = $false
    $inner.CacheMode = New-Object Windows.Media.BitmapCache
    foreach ($yy in @(0.0, -$h)) {
        $im = New-Object Windows.Controls.Image
        $im.Source = $img; $im.Width = $w; $im.Height = $h; $im.Stretch = [Windows.Media.Stretch]::Fill
        [Windows.Media.RenderOptions]::SetBitmapScalingMode($im, [Windows.Media.BitmapScalingMode]::LowQuality)
        [Windows.Controls.Canvas]::SetLeft($im, 0.0); [Windows.Controls.Canvas]::SetTop($im, $yy)
        [void]$inner.Children.Add($im)
    }
    $tt = New-Object Windows.Media.TranslateTransform
    $inner.RenderTransform = $tt
    $hostCv.Children.Clear()
    [void]$hostCv.Children.Add($inner)
    $an = New-Object Windows.Media.Animation.DoubleAnimation -ArgumentList 0.0, $h, (New-Object Windows.Duration ([TimeSpan]::FromSeconds($sec)))
    $an.RepeatBehavior = [Windows.Media.Animation.RepeatBehavior]::Forever
    Loop-Add 'bg' $tt ([Windows.Media.TranslateTransform]::YProperty) $an
}
function Anim-Pulse($el, $from, $to, $sec) {
    $a = New-Object Windows.Media.Animation.DoubleAnimation -ArgumentList ([double]$from), ([double]$to), (New-Object Windows.Duration ([TimeSpan]::FromSeconds($sec)))
    $a.AutoReverse = $true; $a.RepeatBehavior = [Windows.Media.Animation.RepeatBehavior]::Forever
    $a.EasingFunction = $script:EaseSine
    Loop-Add 'bg' $el ([Windows.UIElement]::OpacityProperty) $a
}
# параллакс: слои смещаются за курсором, ближние сильнее
function Move-Par($nx, $ny) {
    if (-not $script:BgReady -or $BgLayer.Visibility -ne 'Visible' -or -not [bool]$script:Cfg.parallax) { return }
    $dur = New-Object Windows.Duration ([TimeSpan]::FromMilliseconds(600))
    foreach ($p in $script:Par) {
        $ax = New-Object Windows.Media.Animation.DoubleAnimation -ArgumentList ([double]($nx * $p.D)), $dur
        $ax.EasingFunction = $script:EaseQuad
        $ay = New-Object Windows.Media.Animation.DoubleAnimation -ArgumentList ([double]($ny * $p.D)), $dur
        $ay.EasingFunction = $script:EaseQuad
        $p.T.BeginAnimation([Windows.Media.TranslateTransform]::XProperty, $ax)
        $p.T.BeginAnimation([Windows.Media.TranslateTransform]::YProperty, $ay)
    }
}
function Init-Par {
    $script:Par = @(foreach ($layer in @(@($BgCanvas, 14), @($StarsFar, 22), @($TwinkA, 30), @($StarsNear, 40), @($TwinkB, 48))) {
        $tt = New-Object Windows.Media.TranslateTransform
        $layer[0].RenderTransform = $tt
        @{ T = $tt; D = $layer[1] }
    })
    $script:ParClock = [Diagnostics.Stopwatch]::StartNew()
    $script:Win.Add_MouseMove({ param($s, $e)
        if ($script:ParClock.ElapsedMilliseconds -lt 60) { return }
        $script:ParClock.Restart()
        $pt = $e.GetPosition($script:Win)
        Move-Par (1 - 2 * $pt.X / $script:Win.ActualWidth) (1 - 2 * $pt.Y / $script:Win.ActualHeight)
    })
    $script:Win.Add_MouseLeave({ Move-Par 0 0 })
}
function Init-Bg {
    $b1 = Load-BgImg 'space.jpg'
    if (-not $b1) { Init-Sats; return }
    $BgImg.Source = $b1
    $rc = New-Object Windows.Media.RectangleGeometry -ArgumentList (New-Object Windows.Rect -ArgumentList 0, 0, $Sky.ActualWidth, $Sky.ActualHeight), 25.0, 25.0
    $rc.Freeze()
    $BgLayer.Clip = $rc
    $BgLayer.Visibility = 'Visible'
    foreach ($b in $script:NebBlobs) { $b.Visibility = 'Collapsed' }
    $sf = Load-BgImg 'stars_far.png'; if ($sf) { Make-StarTile $StarsFar $sf 260 }
    $sn = Load-BgImg 'stars_near.png'; if ($sn) { Make-StarTile $StarsNear $sn 130 }
    Anim-Drift $BgT 8 10 75
    if ($BgNeb2.Source) { Anim-Drift $BgT2 38 44 52 }
    Init-Par
    $ta = Load-BgImg 'twinkle_a.png'; if ($ta) { Make-StarTile $TwinkA $ta 190; Anim-Pulse $TwinkA 0.1 1.0 1.9 }
    $tb = Load-BgImg 'twinkle_b.png'; if ($tb) { Make-StarTile $TwinkB $tb 165; Anim-Pulse $TwinkB 1.0 0.15 3.1 }
    $script:BgReady = $true
    Init-Sats
    Apply-Scene
    World-Motion
}
$win.Opacity = 0
$win.Add_Loaded({
    try {
        $clip = New-Object Windows.Media.RectangleGeometry -ArgumentList (New-Object Windows.Rect -ArgumentList 0, 0, $Sky.ActualWidth, $Sky.ActualHeight), 25.0, 25.0
        $clip.Freeze()
        $Sky.Clip = $clip
        $Neb.Clip = $clip
    } catch { Log $_ }
    Init-Hotkey
    Anim-Num $script:Win ([Windows.UIElement]::OpacityProperty) (Get-WinOp) 450
    if ($Auto) { $script:Win.Hide(); $script:Win.Opacity = [double](Get-WinOp) }
    # фоновые слои и спутники подгружаются сразу после первого кадра окна — старт заметно быстрее
    [void]$script:Win.Dispatcher.BeginInvoke([Windows.Threading.DispatcherPriority]::Loaded, [Action]{
        try { Init-Bg } catch { Log $_ }
        $script:TrimT.Stop(); $script:TrimT.Start()
    })
    # создаём задачу «быстрого запуска без UAC» уже после показа окна
    [void]$script:Win.Dispatcher.BeginInvoke([Windows.Threading.DispatcherPriority]::ApplicationIdle, [Action]{ Build-Host; Ensure-RunTask })
})
$rf = Join-Path $Data 'restart.flag'
$restored = Test-Path $rf
if ($restored) { Remove-Item $rf -Force -ErrorAction SilentlyContinue }
if ($Auto -or $script:Cfg.auto_connect -or $restored) {
    if (-not (Test-Proc $WsName)) { Start-Zapret }
    if ($Auto -and $script:Cfg.tg_autostart -and $hasTg) { Set-Tg $true }
}
$script:AppReady = $true
Apply-Lang
Update-UI
[void]$app.Run($win)
} catch {
    Log $_.Exception.ToString()
    try { [Windows.MessageBox]::Show("Ошибка запуска Genesys:`n$($_.Exception.Message)`n`nЛог: $Log", 'Genesys') | Out-Null } catch {}
}
