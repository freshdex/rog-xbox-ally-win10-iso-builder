<#
.SYNOPSIS
    Modern dark-mode WPF GUI for Windows 10 22H2 ISO & Bootable USB Builder.

.DESCRIPTION
    Provides a full graphical interface over Build-Win10Iso.ps1, Write-BootableUsb.ps1,
    and Download-RogXboxAllyDrivers.ps1 with live streaming logs, quick presets,
    USB disk detection, and native safety confirmations. Works on Windows PowerShell 5.1
    and PowerShell 7+. Launch via Win10-ISO-Builder-GUI.bat (auto-elevates with -STA).
#>

[CmdletBinding()]
param(
    [switch]$SmokeTest
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$scriptRoot = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }

# Ensure Administrator privileges (skip auto-relaunch during SmokeTest)
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator
)
if (-not $isAdmin -and -not $SmokeTest) {
    $exe = (Get-Process -Id $PID).Path
    Start-Process -FilePath $exe -ArgumentList @("-NoProfile", "-ExecutionPolicy", "Bypass", "-STA", "-WindowStyle", "Hidden", "-File", "`"$PSCommandPath`"") -Verb RunAs
    exit 0
}

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase
Add-Type -AssemblyName System.Windows.Forms

# Thread-safe native C# process runner so background stdout/stderr never touch PowerShell runspaces
if (-not ("Win10GuiProcRunner" -as [type])) {
    Add-Type -TypeDefinition @"
using System;
using System.Collections.Concurrent;
using System.Diagnostics;
using System.Text;

public class Win10GuiProcRunner {
    private Process _proc;
    private readonly ConcurrentQueue<string> _lines = new ConcurrentQueue<string>();
    private string _lastLine = null;
    public volatile bool Running = false;
    public volatile int ExitCode = -1;
    public int ProcessId { get { return _proc != null ? _proc.Id : -1; } }

    private void EnqueueLine(string line) {
        if (line == null) return;
        string trimmed = line.Trim();
        // Deduplicate consecutive identical DISM/wimlib progress bar refreshes like [====69.0%====]
        if (trimmed.Length > 0 && trimmed == _lastLine && (trimmed.StartsWith("[=") || trimmed.EndsWith("%]"))) {
            return;
        }
        _lastLine = trimmed;
        _lines.Enqueue(line);
    }

    public void Start(string fileName, string arguments, string workingDir) {
        if (Running) throw new InvalidOperationException("Process already running.");
        Running = true;
        ExitCode = -1;
        _lastLine = null;

        var psi = new ProcessStartInfo();
        psi.FileName = fileName;
        psi.Arguments = arguments;
        psi.WorkingDirectory = workingDir;
        psi.UseShellExecute = false;
        psi.CreateNoWindow = true;
        psi.RedirectStandardOutput = true;
        psi.RedirectStandardError = true;
        psi.StandardOutputEncoding = Encoding.UTF8;
        psi.StandardErrorEncoding = Encoding.UTF8;

        _proc = new Process();
        _proc.StartInfo = psi;
        _proc.EnableRaisingEvents = true;
        _proc.OutputDataReceived += (s, e) => {
            if (e.Data != null) EnqueueLine(e.Data);
        };
        _proc.ErrorDataReceived += (s, e) => {
            if (e.Data != null) EnqueueLine("[ERR] " + e.Data);
        };
        _proc.Exited += (s, e) => {
            try { ExitCode = _proc.ExitCode; } catch { ExitCode = -1; }
            Running = false;
        };

        _proc.Start();
        _proc.BeginOutputReadLine();
        _proc.BeginErrorReadLine();
    }

    public string Drain() {
        if (_lines.IsEmpty) return null;
        var sb = new StringBuilder();
        string line;
        int count = 0;
        while (count < 200 && _lines.TryDequeue(out line)) {
            sb.AppendLine(line);
            count++;
        }
        return sb.Length > 0 ? sb.ToString() : null;
    }

    public void KillTree() {
        try {
            if (_proc != null && !_proc.HasExited) {
                var killer = new ProcessStartInfo("taskkill.exe", "/F /T /PID " + _proc.Id);
                killer.CreateNoWindow = true;
                killer.UseShellExecute = false;
                var kp = Process.Start(killer);
                if (kp != null) kp.WaitForExit(5000);
            }
        } catch { }
        Running = false;
    }
}
"@ -Language CSharp -ErrorAction Stop
}

# Pick best PowerShell host for running child build/USB scripts
function Get-ChildPowerShellExe {
    $candidates = @(
        (Get-Command "pwsh.exe" -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source -ErrorAction SilentlyContinue),
        (Join-Path $env:ProgramFiles "PowerShell\7\pwsh.exe"),
        (Join-Path $env:ProgramFiles "PowerShell\7-preview\pwsh.exe"),
        (Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe")
    )
    foreach ($c in $candidates) {
        if ($c -and (Test-Path -LiteralPath $c)) { return $c }
    }
    return "powershell.exe"
}

$script:ChildPsExe = Get-ChildPowerShellExe
$script:Runner = New-Object Win10GuiProcRunner
$script:ActiveAction = ""

[xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Windows 10 22H2 ISO &amp; Bootable USB Builder"
        Width="1220" Height="780" MinWidth="1040" MinHeight="660"
        WindowStartupLocation="CenterScreen"
        Background="#101318" Foreground="#E6EDF3"
        FontFamily="Segoe UI" FontSize="13">

    <Window.Resources>
        <SolidColorBrush x:Key="BgBase" Color="#101318"/>
        <SolidColorBrush x:Key="BgCard" Color="#171C24"/>
        <SolidColorBrush x:Key="BgInput" Color="#202632"/>
        <SolidColorBrush x:Key="BgHover" Color="#2A3242"/>
        <SolidColorBrush x:Key="BorderSubtle" Color="#2D3646"/>
        <SolidColorBrush x:Key="TextPrimary" Color="#E6EDF3"/>
        <SolidColorBrush x:Key="TextMuted" Color="#8B949E"/>
        <SolidColorBrush x:Key="AccentBlue" Color="#2F81F7"/>
        <SolidColorBrush x:Key="AccentGreen" Color="#238636"/>
        <SolidColorBrush x:Key="AccentRed" Color="#DA3633"/>

        <Style TargetType="TextBlock">
            <Setter Property="Foreground" Value="{StaticResource TextPrimary}"/>
            <Setter Property="VerticalAlignment" Value="Center"/>
        </Style>

        <Style TargetType="TextBox">
            <Setter Property="Background" Value="{StaticResource BgInput}"/>
            <Setter Property="Foreground" Value="{StaticResource TextPrimary}"/>
            <Setter Property="BorderBrush" Value="{StaticResource BorderSubtle}"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="Padding" Value="8,5"/>
            <Setter Property="CaretBrush" Value="#E6EDF3"/>
            <Setter Property="VerticalContentAlignment" Value="Center"/>
        </Style>

        <Style TargetType="CheckBox">
            <Setter Property="Foreground" Value="{StaticResource TextPrimary}"/>
            <Setter Property="Margin" Value="0,4,0,4"/>
            <Setter Property="VerticalContentAlignment" Value="Center"/>
        </Style>

        <Style TargetType="RadioButton">
            <Setter Property="Foreground" Value="{StaticResource TextPrimary}"/>
            <Setter Property="Margin" Value="0,0,16,0"/>
            <Setter Property="VerticalContentAlignment" Value="Center"/>
        </Style>

        <Style TargetType="ComboBox">
            <Setter Property="Background" Value="{StaticResource BgInput}"/>
            <Setter Property="Foreground" Value="#111111"/>
            <Setter Property="BorderBrush" Value="{StaticResource BorderSubtle}"/>
            <Setter Property="Padding" Value="8,5"/>
            <Setter Property="Height" Value="30"/>
        </Style>

        <Style TargetType="ComboBoxItem">
            <Setter Property="Background" Value="#1E242E"/>
            <Setter Property="Foreground" Value="#E6EDF3"/>
            <Setter Property="Padding" Value="8,5"/>
        </Style>

        <Style TargetType="Button">
            <Setter Property="Background" Value="{StaticResource BgInput}"/>
            <Setter Property="Foreground" Value="{StaticResource TextPrimary}"/>
            <Setter Property="BorderBrush" Value="{StaticResource BorderSubtle}"/>
            <Setter Property="BorderThickness" Value="1"/>
            <Setter Property="Padding" Value="12,6"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Border x:Name="bd" Background="{TemplateBinding Background}"
                                BorderBrush="{TemplateBinding BorderBrush}"
                                BorderThickness="{TemplateBinding BorderThickness}"
                                CornerRadius="5" Padding="{TemplateBinding Padding}">
                            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="bd" Property="Opacity" Value="0.88"/>
                            </Trigger>
                            <Trigger Property="IsEnabled" Value="False">
                                <Setter TargetName="bd" Property="Opacity" Value="0.42"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <Style TargetType="TabControl">
            <Setter Property="Background" Value="{StaticResource BgCard}"/>
            <Setter Property="BorderBrush" Value="{StaticResource BorderSubtle}"/>
            <Setter Property="BorderThickness" Value="1"/>
        </Style>

        <Style TargetType="TabItem">
            <Setter Property="Foreground" Value="{StaticResource TextMuted}"/>
            <Setter Property="Background" Value="#131720"/>
            <Setter Property="Padding" Value="12,7"/>
            <Setter Property="FontWeight" Value="SemiBold"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="TabItem">
                        <Border x:Name="tabBd" Background="{TemplateBinding Background}"
                                BorderBrush="{StaticResource BorderSubtle}" BorderThickness="1,1,1,0"
                                CornerRadius="5,5,0,0" Margin="0,0,4,0" Padding="{TemplateBinding Padding}">
                            <ContentPresenter ContentSource="Header" HorizontalAlignment="Center" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsSelected" Value="True">
                                <Setter TargetName="tabBd" Property="Background" Value="{StaticResource BgCard}"/>
                                <Setter TargetName="tabBd" Property="BorderBrush" Value="{StaticResource AccentBlue}"/>
                                <Setter Property="Foreground" Value="{StaticResource TextPrimary}"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>
    </Window.Resources>

    <Grid Margin="14">
        <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>

        <!-- Header & Quick Presets -->
        <Border Grid.Row="0" Background="{StaticResource BgCard}" BorderBrush="{StaticResource BorderSubtle}"
                BorderThickness="1" CornerRadius="8" Padding="14,10" Margin="0,0,0,12">
            <Grid>
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>
                <StackPanel Grid.Column="0">
                    <TextBlock Text="Windows 10 22H2 ISO &amp; Bootable USB Builder" FontSize="19" FontWeight="Bold"/>
                    <TextBlock x:Name="TxtSubtitle" Text="ESU Updates • Ultra Debloat • Stasix Ultra Performance • Optional Software • Native USB Creator"
                               Foreground="{StaticResource TextMuted}" FontSize="12" Margin="0,2,0,0"/>
                </StackPanel>
                <StackPanel Grid.Column="1" Orientation="Horizontal" VerticalAlignment="Center">
                    <TextBlock Text="Presets:" Foreground="{StaticResource TextMuted}" Margin="0,0,8,0"/>
                    <Button x:Name="BtnPresetUltimate" Content="Ultimate Gaming" Background="#1F6FEB" BorderBrush="#388BFD" Margin="0,0,6,0"/>
                    <Button x:Name="BtnPresetFastIso" Content="Fast Local ISO" Margin="0,0,6,0"/>
                    <Button x:Name="BtnPresetMinimal" Content="Minimal ESU"/>
                </StackPanel>
            </Grid>
        </Border>

        <!-- Main 2-Column Workspace -->
        <Grid Grid.Row="1">
            <Grid.ColumnDefinitions>
                <ColumnDefinition Width="530"/>
                <ColumnDefinition Width="12"/>
                <ColumnDefinition Width="*"/>
            </Grid.ColumnDefinitions>

            <!-- LEFT: Configuration Tabs -->
            <TabControl Grid.Column="0" x:Name="MainTabs">
                <!-- TAB 1: Source & Image -->
                <TabItem Header="Source &amp; Image">
                    <ScrollViewer VerticalScrollBarVisibility="Auto" Padding="14">
                        <StackPanel>
                            <TextBlock Text="SOURCE MEDIA" FontSize="11" FontWeight="Bold" Foreground="{StaticResource TextMuted}" Margin="0,0,0,6"/>
                            <StackPanel Orientation="Horizontal" Margin="0,0,0,10">
                                <RadioButton x:Name="RbSourceUup" Content="UUP dump (Latest ESU)" IsChecked="True"/>
                                <RadioButton x:Name="RbSourceIso" Content="Existing ISO"/>
                                <RadioButton x:Name="RbSourceFolder" Content="Unpacked Folder"/>
                            </StackPanel>

                            <!-- UUP Panel -->
                            <StackPanel x:Name="PanelUup" Margin="0,0,0,10">
                                <TextBlock Text="Pin Specific Build Number (blank = latest Windows 10 22H2 ESU):" Foreground="{StaticResource TextMuted}" FontSize="12" Margin="0,0,0,4"/>
                                <TextBox x:Name="TxtBuildNumber" ToolTip="Example: 19045.7940 (leave blank for latest)"/>
                            </StackPanel>

                            <!-- Local ISO Panel -->
                            <StackPanel x:Name="PanelIso" Visibility="Collapsed" Margin="0,0,0,10">
                                <TextBlock Text="Select Base ISO (output\ ISOs auto-listed or Browse):" Foreground="{StaticResource TextMuted}" FontSize="12" Margin="0,0,0,4"/>
                                <Grid>
                                    <Grid.ColumnDefinitions>
                                        <ColumnDefinition Width="*"/>
                                        <ColumnDefinition Width="Auto"/>
                                    </Grid.ColumnDefinitions>
                                    <ComboBox x:Name="CmbBaseIso" Grid.Column="0" IsEditable="True"/>
                                    <Button x:Name="BtnBrowseIso" Grid.Column="1" Content="Browse..." Margin="6,0,0,0"/>
                                </Grid>
                            </StackPanel>

                            <!-- Unpacked Folder Panel -->
                            <StackPanel x:Name="PanelFolder" Visibility="Collapsed" Margin="0,0,0,10">
                                <TextBlock Text="Unpacked ISO Folder (containing sources\install.wim):" Foreground="{StaticResource TextMuted}" FontSize="12" Margin="0,0,0,4"/>
                                <Grid>
                                    <Grid.ColumnDefinitions>
                                        <ColumnDefinition Width="*"/>
                                        <ColumnDefinition Width="Auto"/>
                                    </Grid.ColumnDefinitions>
                                    <TextBox x:Name="TxtExistingFolder" Grid.Column="0"/>
                                    <Button x:Name="BtnBrowseFolder" Grid.Column="1" Content="Browse..." Margin="6,0,0,0"/>
                                </Grid>
                            </StackPanel>

                            <Separator Background="{StaticResource BorderSubtle}" Margin="0,4,0,12"/>

                            <TextBlock Text="EDITION &amp; ARCHITECTURE" FontSize="11" FontWeight="Bold" Foreground="{StaticResource TextMuted}" Margin="0,0,0,6"/>
                            <Grid Margin="0,0,0,12">
                                <Grid.ColumnDefinitions>
                                    <ColumnDefinition Width="*"/>
                                    <ColumnDefinition Width="10"/>
                                    <ColumnDefinition Width="110"/>
                                    <ColumnDefinition Width="10"/>
                                    <ColumnDefinition Width="95"/>
                                </Grid.ColumnDefinitions>
                                <StackPanel Grid.Column="0">
                                    <TextBlock Text="Edition" Foreground="{StaticResource TextMuted}" FontSize="12" Margin="0,0,0,4"/>
                                    <ComboBox x:Name="CmbEdition" SelectedIndex="0">
                                        <ComboBoxItem Content="professional"/>
                                        <ComboBoxItem Content="core"/>
                                        <ComboBoxItem Content="professionaln"/>
                                        <ComboBoxItem Content="coren"/>
                                    </ComboBox>
                                </StackPanel>
                                <StackPanel Grid.Column="2">
                                    <TextBlock Text="Arch" Foreground="{StaticResource TextMuted}" FontSize="12" Margin="0,0,0,4"/>
                                    <ComboBox x:Name="CmbArch" SelectedIndex="0">
                                        <ComboBoxItem Content="amd64"/>
                                        <ComboBoxItem Content="x86"/>
                                        <ComboBoxItem Content="arm64"/>
                                    </ComboBox>
                                </StackPanel>
                                <StackPanel Grid.Column="4">
                                    <TextBlock Text="Language" Foreground="{StaticResource TextMuted}" FontSize="12" Margin="0,0,0,4"/>
                                    <TextBox x:Name="TxtLanguage" Text="en-us" Height="30"/>
                                </StackPanel>
                            </Grid>

                            <Separator Background="{StaticResource BorderSubtle}" Margin="0,0,0,12"/>

                            <TextBlock Text="IMAGE OPTIONS" FontSize="11" FontWeight="Bold" Foreground="{StaticResource TextMuted}" Margin="0,0,0,6"/>
                            <CheckBox x:Name="ChkNetFx3" Content="Include .NET Framework 3.5 (NetFx3)"/>
                            <CheckBox x:Name="ChkConvertEsd" Content="Compress to install.esd (smaller ISO, slower export)"/>
                            <CheckBox x:Name="ChkSkipCleanup" Content="Keep work\ directory after build (for debugging)"/>

                            <TextBlock Text="Custom Output ISO Filename Tag (optional, blank = auto):" Foreground="{StaticResource TextMuted}" FontSize="12" Margin="0,10,0,4"/>
                            <TextBox x:Name="TxtOutputTag" ToolTip="Example: _ROGAllyUltimate"/>
                        </StackPanel>
                    </ScrollViewer>
                </TabItem>

                <!-- TAB 2: Debloat & Stasix Perf -->
                <TabItem Header="Debloat &amp; Perf">
                    <ScrollViewer VerticalScrollBarVisibility="Auto" Padding="14">
                        <StackPanel>
                            <TextBlock Text="DEEP DEBLOAT" FontSize="11" FontWeight="Bold" Foreground="{StaticResource TextMuted}" Margin="0,0,0,6"/>
                            <CheckBox x:Name="ChkUltraDebloat" Content="Enable Ultra Debloat (telemetry, ads, Cortana, News, Meet Now, bloat features)" IsChecked="True" FontWeight="SemiBold"/>
                            <Border x:Name="BorderDebloatOpts" Background="#131720" BorderBrush="{StaticResource BorderSubtle}" BorderThickness="1" CornerRadius="6" Padding="12,8" Margin="18,4,0,14">
                                <StackPanel>
                                    <CheckBox x:Name="ChkRemoveDefender" Content="Fully remove Microsoft Defender, WdFilter/WdBoot drivers &amp; Security Center" IsChecked="True"/>
                                    <CheckBox x:Name="ChkRemoveOneDrive" Content="Fully remove OneDrive installer, startup entry &amp; Explorer pin" IsChecked="True"/>
                                    <CheckBox x:Name="ChkRemoveEdge" Content="Remove Microsoft Edge browser &amp; updater (preserves WebView2)" IsChecked="True"/>
                                </StackPanel>
                            </Border>

                            <TextBlock Text="STASIX ULTRA PERFORMANCE" FontSize="11" FontWeight="Bold" Foreground="{StaticResource TextMuted}" Margin="0,0,0,6"/>
                            <CheckBox x:Name="ChkStasixPerf" Content="Apply ALL Stasix Ultra Performance changes to ISO" IsChecked="True" FontWeight="SemiBold"/>
                            <Border Background="#131720" BorderBrush="{StaticResource BorderSubtle}" BorderThickness="1" CornerRadius="6" Padding="12,10" Margin="0,6,0,0">
                                <StackPanel>
                                    <TextBlock Text="Included automatically when enabled:" FontWeight="SemiBold" Margin="0,0,0,6"/>
                                    <TextBlock Text="• Exact Services allowlist (37 locked + 94 kept; keeps Store, Xbox, SysMain Prefetch)" Foreground="{StaticResource TextMuted}" TextWrapping="Wrap" Margin="0,2"/>
                                    <TextBlock Text="• Ultimate Performance power plan (Stasix GUID, PCIe ASPM=0, Disk Idle=0)" Foreground="{StaticResource TextMuted}" TextWrapping="Wrap" Margin="0,2"/>
                                    <TextBlock Text="• Fast Startup (reduced hiberfile), WPAD proxy off, MPO off, Lock Screen off" Foreground="{StaticResource TextMuted}" TextWrapping="Wrap" Margin="0,2"/>
                                    <TextBlock Text="• Fast Shutdown (2s), Startup Delay off, Quiet Boot, Firewall off (mpssvc kept)" Foreground="{StaticResource TextMuted}" TextWrapping="Wrap" Margin="0,2"/>
                                    <TextBlock Text="• All 8 NTFS/HDD tweaks + WSearch off + RAM-gated kernel-in-RAM (>=8 GB)" Foreground="{StaticResource TextMuted}" TextWrapping="Wrap" Margin="0,2"/>
                                    <TextBlock Text="• BCD speedups (legacy menu, IgnoreAllFailures, Hypervisor/VBS off, fwtimeout 0)" Foreground="{StaticResource TextMuted}" TextWrapping="Wrap" Margin="0,2"/>
                                    <TextBlock Text="• Game Bar / GameDVR disabled; auto NVIDIA DRS (18) &amp; Lenovo BIOS (23) if present" Foreground="{StaticResource TextMuted}" TextWrapping="Wrap" Margin="0,2"/>
                                </StackPanel>
                            </Border>
                        </StackPanel>
                    </ScrollViewer>
                </TabItem>

                <!-- TAB 3: Drivers & Software -->
                <TabItem Header="Drivers &amp; Apps">
                    <ScrollViewer VerticalScrollBarVisibility="Auto" Padding="14">
                        <StackPanel>
                            <TextBlock Text="OFFLINE HARDWARE DRIVERS" FontSize="11" FontWeight="Bold" Foreground="{StaticResource TextMuted}" Margin="0,0,0,6"/>
                            <TextBlock Text="Drivers Folder (.inf files injected offline into install.wim):" Foreground="{StaticResource TextMuted}" FontSize="12" Margin="0,0,0,4"/>
                            <Grid Margin="0,0,0,8">
                                <Grid.ColumnDefinitions>
                                    <ColumnDefinition Width="*"/>
                                    <ColumnDefinition Width="Auto"/>
                                </Grid.ColumnDefinitions>
                                <TextBox x:Name="TxtDriversDir" Grid.Column="0"/>
                                <Button x:Name="BtnBrowseDrivers" Grid.Column="1" Content="Browse..." Margin="6,0,0,0"/>
                            </Grid>
                            <StackPanel Orientation="Horizontal" Margin="0,0,0,10">
                                <Button x:Name="BtnUseRogDrivers" Content="Use ROG Ally (RC73YA)" Margin="0,0,6,0"/>
                                <Button x:Name="BtnClearDrivers" Content="Clear" Margin="0,0,6,0"/>
                                <Button x:Name="BtnDownloadRogDrivers" Content="Download ROG Ally Drivers"/>
                            </StackPanel>
                            <CheckBox x:Name="ChkWifiFix" Content="Include ROG Xbox Ally Win10 MediaTek Wi-Fi Fix (CDSSync + power plans)"/>

                            <Separator Background="{StaticResource BorderSubtle}" Margin="0,12,0,12"/>

                            <TextBlock Text="OPTIONAL SOFTWARE (CACHED IN SoftwareCache\)" FontSize="11" FontWeight="Bold" Foreground="{StaticResource TextMuted}" Margin="0,0,0,6"/>
                            <Border Background="#131720" BorderBrush="{StaticResource BorderSubtle}" BorderThickness="1" CornerRadius="6" Padding="12,10">
                                <StackPanel>
                                    <CheckBox x:Name="ChkTermCanary" Content="Windows Terminal Canary (latest .msixbundle + UI.Xaml 2.8 + VCLibs)"/>
                                    <CheckBox x:Name="ChkPwshPreview" Content="PowerShell Preview (latest GitHub prerelease -> Program Files + PATH + Start Menu)"/>
                                    <CheckBox x:Name="ChkChrome" Content="Google Chrome (official Standalone Enterprise MSI, silent install + cleanup)"/>
                                </StackPanel>
                            </Border>
                        </StackPanel>
                    </ScrollViewer>
                </TabItem>

                <!-- TAB 4: Bootable USB -->
                <TabItem Header="Bootable USB">
                    <ScrollViewer VerticalScrollBarVisibility="Auto" Padding="14">
                        <StackPanel>
                            <TextBlock Text="NATIVE BOOTABLE USB CREATOR (NO RUFUS NEEDED)" FontSize="11" FontWeight="Bold" Foreground="{StaticResource TextMuted}" Margin="0,0,0,6"/>
                            <CheckBox x:Name="ChkCreateUsb" Content="Create Bootable USB Stick automatically after building ISO" FontWeight="SemiBold"/>

                            <Border Background="#131720" BorderBrush="{StaticResource BorderSubtle}" BorderThickness="1" CornerRadius="6" Padding="12,10" Margin="0,8,0,12">
                                <StackPanel>
                                    <TextBlock Text="Target USB Flash Drive (only non-system USB disks shown):" Foreground="{StaticResource TextMuted}" FontSize="12" Margin="0,0,0,4"/>
                                    <Grid Margin="0,0,0,10">
                                        <Grid.ColumnDefinitions>
                                            <ColumnDefinition Width="*"/>
                                            <ColumnDefinition Width="Auto"/>
                                        </Grid.ColumnDefinitions>
                                        <ComboBox x:Name="CmbUsbDisk" Grid.Column="0"/>
                                        <Button x:Name="BtnRefreshUsb" Grid.Column="1" Content="Refresh" Margin="6,0,0,0"/>
                                    </Grid>

                                    <Grid Margin="0,0,0,10">
                                        <Grid.ColumnDefinitions>
                                            <ColumnDefinition Width="*"/>
                                            <ColumnDefinition Width="12"/>
                                            <ColumnDefinition Width="150"/>
                                        </Grid.ColumnDefinitions>
                                        <StackPanel Grid.Column="0">
                                            <TextBlock Text="Partition Scheme" Foreground="{StaticResource TextMuted}" FontSize="12" Margin="0,0,0,4"/>
                                            <ComboBox x:Name="CmbUsbScheme" SelectedIndex="0">
                                                <ComboBoxItem Content="MBR (UEFI Secure Boot + Legacy BIOS)" Tag="MBR"/>
                                                <ComboBoxItem Content="GPT (UEFI Only)" Tag="GPT"/>
                                            </ComboBox>
                                        </StackPanel>
                                        <StackPanel Grid.Column="2">
                                            <TextBlock Text="Volume Label" Foreground="{StaticResource TextMuted}" FontSize="12" Margin="0,0,0,4"/>
                                            <TextBox x:Name="TxtUsbLabel" Text="WIN10_22H2" MaxLength="11" Height="30"/>
                                        </StackPanel>
                                    </Grid>

                                    <CheckBox x:Name="ChkUsbDual" Content="Dual Partition (1 GB FAT32 Boot + NTFS Data — no WIM splitting)"/>
                                    <TextBlock Text="Default single-partition FAT32 auto-splits >4 GB install.wim via DISM (/Split-Image) and works on 100% of UEFI Secure Boot &amp; Legacy BIOS systems."
                                               Foreground="{StaticResource TextMuted}" FontSize="11.5" TextWrapping="Wrap" Margin="0,4,0,0"/>
                                </StackPanel>
                            </Border>

                            <Separator Background="{StaticResource BorderSubtle}" Margin="0,4,0,12"/>
                            <TextBlock Text="FLASH AN EXISTING ISO IMMEDIATELY" FontSize="11" FontWeight="Bold" Foreground="{StaticResource TextMuted}" Margin="0,0,0,6"/>
                            <Grid Margin="0,0,0,8">
                                <Grid.ColumnDefinitions>
                                    <ColumnDefinition Width="*"/>
                                    <ColumnDefinition Width="Auto"/>
                                </Grid.ColumnDefinitions>
                                <ComboBox x:Name="CmbFlashIso" Grid.Column="0" IsEditable="True"/>
                                <Button x:Name="BtnBrowseFlashIso" Grid.Column="1" Content="Browse..." Margin="6,0,0,0"/>
                            </Grid>
                            <Button x:Name="BtnFlashUsbNow" Content="Flash Selected ISO to USB Stick Now" Background="#9E6A03" BorderBrush="#D29922" FontWeight="SemiBold" Height="34"/>
                        </StackPanel>
                    </ScrollViewer>
                </TabItem>
            </TabControl>

            <!-- RIGHT: Command Preview & Live Output Console -->
            <Border Grid.Column="2" Background="{StaticResource BgCard}" BorderBrush="{StaticResource BorderSubtle}"
                    BorderThickness="1" CornerRadius="8" Padding="12">
                <Grid>
                    <Grid.RowDefinitions>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="*"/>
                        <RowDefinition Height="Auto"/>
                    </Grid.RowDefinitions>

                    <Grid Grid.Row="0" Margin="0,0,0,4">
                        <TextBlock Text="COMMAND PREVIEW" FontSize="11" FontWeight="Bold" Foreground="{StaticResource TextMuted}"/>
                        <Button x:Name="BtnCopyCmd" Content="Copy Command" HorizontalAlignment="Right" Padding="8,3" FontSize="11.5"/>
                    </Grid>

                    <TextBox Grid.Row="1" x:Name="TxtCmdPreview" IsReadOnly="True" TextWrapping="Wrap"
                             FontFamily="Consolas" FontSize="11.5" Height="64" VerticalScrollBarVisibility="Auto"
                             Background="#0D1117" Foreground="#79C0FF" Margin="0,0,0,10"/>

                    <Grid Grid.Row="2" Margin="0,0,0,4">
                        <TextBlock Text="LIVE BUILD &amp; USB LOG" FontSize="11" FontWeight="Bold" Foreground="{StaticResource TextMuted}"/>
                        <Button x:Name="BtnClearLog" Content="Clear Log" HorizontalAlignment="Right" Padding="8,3" FontSize="11.5"/>
                    </Grid>

                    <TextBox Grid.Row="3" x:Name="TxtLog" IsReadOnly="True" TextWrapping="Wrap"
                             FontFamily="Consolas" FontSize="12"
                             VerticalScrollBarVisibility="Auto"
                             Background="#0D1117" Foreground="#D0D7DE" Padding="8"/>

                    <Grid Grid.Row="4" Margin="0,10,0,0">
                        <Grid.ColumnDefinitions>
                            <ColumnDefinition Width="*"/>
                            <ColumnDefinition Width="Auto"/>
                        </Grid.ColumnDefinitions>
                        <ProgressBar Grid.Column="0" x:Name="ProgressBar" Height="10" VerticalAlignment="Center"
                                     Background="#202632" Foreground="{StaticResource AccentBlue}" BorderBrush="{StaticResource BorderSubtle}"/>
                        <TextBlock Grid.Column="1" x:Name="TxtStatus" Text="Ready" Foreground="{StaticResource TextMuted}"
                                   FontWeight="SemiBold" Margin="10,0,0,0"/>
                    </Grid>
                </Grid>
            </Border>
        </Grid>

        <!-- Bottom Action Bar -->
        <Border Grid.Row="2" Background="{StaticResource BgCard}" BorderBrush="{StaticResource BorderSubtle}"
                BorderThickness="1" CornerRadius="8" Padding="12,9" Margin="0,12,0,0">
            <Grid>
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="Auto"/>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>
                <StackPanel Grid.Column="0" Orientation="Horizontal">
                    <Button x:Name="BtnOpenOutput" Content="Open output\ Folder" Margin="0,0,8,0"/>
                    <TextBlock x:Name="TxtHostInfo" Foreground="{StaticResource TextMuted}" FontSize="11.5"/>
                </StackPanel>
                <StackPanel Grid.Column="2" Orientation="Horizontal">
                    <Button x:Name="BtnCancel" Content="Cancel Running Task" Background="{StaticResource AccentRed}" BorderBrush="#F85149" IsEnabled="False" Margin="0,0,10,0" MinWidth="140"/>
                    <Button x:Name="BtnStartBuild" Content="Build Windows 10 ISO" Background="{StaticResource AccentGreen}" BorderBrush="#2EA043" FontWeight="Bold" FontSize="14" Padding="20,7" MinWidth="190"/>
                </StackPanel>
            </Grid>
        </Border>
    </Grid>
</Window>
'@

$reader = New-Object System.Xml.XmlNodeReader $xaml
$window = [Windows.Markup.XamlReader]::Load($reader)

# Bind controls
$ctrlNames = @(
    "BtnPresetUltimate", "BtnPresetFastIso", "BtnPresetMinimal",
    "RbSourceUup", "RbSourceIso", "RbSourceFolder",
    "PanelUup", "PanelIso", "PanelFolder",
    "TxtBuildNumber", "CmbBaseIso", "BtnBrowseIso", "TxtExistingFolder", "BtnBrowseFolder",
    "CmbEdition", "CmbArch", "TxtLanguage",
    "ChkNetFx3", "ChkConvertEsd", "ChkSkipCleanup", "TxtOutputTag",
    "ChkUltraDebloat", "BorderDebloatOpts", "ChkRemoveDefender", "ChkRemoveOneDrive", "ChkRemoveEdge",
    "ChkStasixPerf",
    "TxtDriversDir", "BtnBrowseDrivers", "BtnUseRogDrivers", "BtnClearDrivers", "BtnDownloadRogDrivers",
    "ChkWifiFix", "ChkTermCanary", "ChkPwshPreview", "ChkChrome",
    "ChkCreateUsb", "CmbUsbDisk", "BtnRefreshUsb", "CmbUsbScheme", "TxtUsbLabel", "ChkUsbDual",
    "CmbFlashIso", "BtnBrowseFlashIso", "BtnFlashUsbNow",
    "TxtCmdPreview", "BtnCopyCmd", "TxtLog", "BtnClearLog", "ProgressBar", "TxtStatus",
    "BtnOpenOutput", "TxtHostInfo", "BtnCancel", "BtnStartBuild"
)
$ui = @{}
foreach ($n in $ctrlNames) {
    $ui[$n] = $window.FindName($n)
    if ($null -eq $ui[$n]) { throw "Missing XAML control: $n" }
}

$ui.TxtHostInfo.Text = "Runner: $(Split-Path $script:ChildPsExe -Leaf)"

# ---- Helper Functions ----
function Append-Log {
    param([string]$Text)
    if (-not $Text) { return }
    $ui.TxtLog.AppendText($Text)
    if (-not $Text.EndsWith("`n")) { $ui.TxtLog.AppendText("`r`n") }
    $ui.TxtLog.ScrollToEnd()
}

function Populate-LocalIsos {
    $outDir = Join-Path $scriptRoot "output"
    $isos = @()
    if (Test-Path -LiteralPath $outDir) {
        $isos = @(Get-ChildItem -LiteralPath $outDir -Filter "*.iso" -File -ErrorAction SilentlyContinue |
            Sort-Object LastWriteTime -Descending |
            ForEach-Object FullName)
    }
    foreach ($cmb in @($ui.CmbBaseIso, $ui.CmbFlashIso)) {
        $prev = $cmb.Text
        $cmb.Items.Clear()
        foreach ($iso in $isos) { [void]$cmb.Items.Add($iso) }
        if ($prev -and (Test-Path -LiteralPath $prev)) {
            $cmb.Text = $prev
        } elseif ($isos.Count -gt 0) {
            $cmb.SelectedIndex = 0
        }
    }
}

$script:UsbDiskMap = @()
function Populate-UsbDisks {
    $ui.CmbUsbDisk.Items.Clear()
    $script:UsbDiskMap = @()
    try {
        $disks = @(Get-Disk | Where-Object { $_.BusType -eq 'USB' -and (-not $_.IsSystem) -and (-not $_.IsBoot) } | Sort-Object Number)
        foreach ($d in $disks) {
            $vols = @(Get-Partition -DiskNumber $d.Number -ErrorAction SilentlyContinue | Where-Object { $_.DriveLetter } | ForEach-Object {
                $v = Get-Volume -Partition $_ -ErrorAction SilentlyContinue
                if ($v -and $v.FileSystemLabel) { "$($_.DriveLetter): ($($v.FileSystemLabel))" } else { "$($_.DriveLetter):" }
            })
            $volStr = if ($vols.Count -gt 0) { " [" + ($vols -join ", ") + "]" } else { "" }
            $sizeGB = [math]::Round($d.Size / 1GB, 1)
            $label = "Disk $($d.Number) — $($d.FriendlyName) ($sizeGB GB)$volStr"
            $script:UsbDiskMap += [pscustomobject]@{ DiskNumber = $d.Number; Label = $label; SizeGB = $sizeGB; FriendlyName = $d.FriendlyName }
            [void]$ui.CmbUsbDisk.Items.Add($label)
        }
    } catch {
        Append-Log "[WARN] Could not enumerate USB disks: $_"
    }

    if ($ui.CmbUsbDisk.Items.Count -eq 0) {
        [void]$ui.CmbUsbDisk.Items.Add("(No eligible USB flash drive detected)")
    }
    $ui.CmbUsbDisk.SelectedIndex = 0
}

function Get-SelectedUsbDisk {
    $idx = $ui.CmbUsbDisk.SelectedIndex
    if ($idx -ge 0 -and $idx -lt $script:UsbDiskMap.Count) {
        return $script:UsbDiskMap[$idx]
    }
    return $null
}

function Get-ComboText {
    param($Combo)
    if ($Combo.SelectedItem -is [System.Windows.Controls.ComboBoxItem]) {
        return [string]$Combo.SelectedItem.Content
    }
    return [string]$Combo.Text
}

function Get-SelectedUsbScheme {
    $item = $ui.CmbUsbScheme.SelectedItem
    if ($item -and $item.Tag) { return [string]$item.Tag }
    return "MBR"
}

function Build-IsoArguments {
    param([switch]$IncludeForceForUsb)

    $argsList = [System.Collections.Generic.List[string]]::new()
    $argsList.Add("-NoProfile")
    $argsList.Add("-ExecutionPolicy")
    $argsList.Add("Bypass")
    $argsList.Add("-File")
    $argsList.Add('"' + (Join-Path $scriptRoot "Build-Win10Iso.ps1") + '"')

    $edition = Get-ComboText $ui.CmbEdition
    $arch    = Get-ComboText $ui.CmbArch
    $lang    = $ui.TxtLanguage.Text.Trim()
    if (-not $lang) { $lang = "en-us" }

    $argsList.Add("-Edition"); $argsList.Add($edition)
    $argsList.Add("-Arch"); $argsList.Add($arch)
    $argsList.Add("-Language"); $argsList.Add($lang)

    if ($ui.RbSourceIso.IsChecked) {
        $iso = $ui.CmbBaseIso.Text.Trim()
        if ($iso) { $argsList.Add("-BaseIsoPath"); $argsList.Add('"' + $iso + '"') }
    } elseif ($ui.RbSourceFolder.IsChecked) {
        $fld = $ui.TxtExistingFolder.Text.Trim()
        if ($fld) { $argsList.Add("-ExistingIsoFolder"); $argsList.Add('"' + $fld + '"') }
    } else {
        $bn = $ui.TxtBuildNumber.Text.Trim()
        if ($bn) { $argsList.Add("-BuildNumber"); $argsList.Add('"' + $bn + '"') }
    }

    $drv = $ui.TxtDriversDir.Text.Trim()
    if ($drv) { $argsList.Add("-DriversDir"); $argsList.Add('"' + $drv + '"') }
    if ($ui.ChkWifiFix.IsChecked) { $argsList.Add("-IncludeRogXboxAllyWifiFix") }

    if ($ui.ChkUltraDebloat.IsChecked) {
        $argsList.Add("-UltraDebloat")
        if (-not $ui.ChkRemoveDefender.IsChecked) { $argsList.Add("-KeepDefender") }
        if (-not $ui.ChkRemoveOneDrive.IsChecked) { $argsList.Add("-KeepOneDrive") }
        if (-not $ui.ChkRemoveEdge.IsChecked)     { $argsList.Add("-KeepEdge") }
    } elseif (-not $ui.ChkRemoveDefender.IsChecked -and $ui.ChkStasixPerf.IsChecked) {
        $argsList.Add("-KeepDefender")
    }

    if ($ui.ChkStasixPerf.IsChecked)  { $argsList.Add("-ApplyStasixUltraPerformance") }
    if ($ui.ChkTermCanary.IsChecked)  { $argsList.Add("-IncludeTerminalCanary") }
    if ($ui.ChkPwshPreview.IsChecked) { $argsList.Add("-IncludePowerShellPreview") }
    if ($ui.ChkChrome.IsChecked)      { $argsList.Add("-IncludeChrome") }
    if ($ui.ChkNetFx3.IsChecked)      { $argsList.Add("-IncludeNetFx3") }
    if ($ui.ChkConvertEsd.IsChecked)  { $argsList.Add("-ConvertToEsd") }
    if ($ui.ChkSkipCleanup.IsChecked) { $argsList.Add("-SkipCleanupWorkDir") }

    $tag = $ui.TxtOutputTag.Text.Trim()
    if ($tag) { $argsList.Add("-OutputTag"); $argsList.Add('"' + $tag + '"') }

    if ($ui.ChkCreateUsb.IsChecked) {
        $argsList.Add("-CreateUsb")
        $usb = Get-SelectedUsbDisk
        if ($usb) {
            $argsList.Add("-UsbDiskNumber"); $argsList.Add([string]$usb.DiskNumber)
        }
        $argsList.Add("-UsbPartitionScheme"); $argsList.Add((Get-SelectedUsbScheme))
        $lbl = $ui.TxtUsbLabel.Text.Trim()
        if ($lbl) { $argsList.Add("-UsbVolumeLabel"); $argsList.Add('"' + $lbl + '"') }
        if ($ui.ChkUsbDual.IsChecked) { $argsList.Add("-UsbUseDualPartition") }
        if ($IncludeForceForUsb) { $argsList.Add("-ForceUsbFormat") }
    }

    return ($argsList -join " ")
}

function Update-UiState {
    $ui.PanelUup.Visibility    = if ($ui.RbSourceUup.IsChecked)    { "Visible" } else { "Collapsed" }
    $ui.PanelIso.Visibility    = if ($ui.RbSourceIso.IsChecked)    { "Visible" } else { "Collapsed" }
    $ui.PanelFolder.Visibility = if ($ui.RbSourceFolder.IsChecked) { "Visible" } else { "Collapsed" }

    $ui.BorderDebloatOpts.IsEnabled = [bool]$ui.ChkUltraDebloat.IsChecked
    $ui.BtnStartBuild.Content = if ($ui.ChkCreateUsb.IsChecked) { "Build ISO + Flash USB" } else { "Build Windows 10 ISO" }

    $argStr = Build-IsoArguments
    $ui.TxtCmdPreview.Text = '"' + $script:ChildPsExe + '" ' + $argStr
}

function Set-RunningState {
    param([bool]$IsRunning, [string]$StatusText = "Ready")
    $ui.BtnStartBuild.IsEnabled         = (-not $IsRunning)
    $ui.BtnFlashUsbNow.IsEnabled        = (-not $IsRunning)
    $ui.BtnDownloadRogDrivers.IsEnabled = (-not $IsRunning)
    $ui.BtnPresetUltimate.IsEnabled     = (-not $IsRunning)
    $ui.BtnPresetFastIso.IsEnabled      = (-not $IsRunning)
    $ui.BtnPresetMinimal.IsEnabled      = (-not $IsRunning)
    $ui.BtnCancel.IsEnabled             = $IsRunning
    $ui.ProgressBar.IsIndeterminate     = $IsRunning
    if (-not $IsRunning) { $ui.ProgressBar.Value = 0 }
    $ui.TxtStatus.Text = $StatusText
}

function Start-BackgroundProcess {
    param([string]$ActionLabel, [string]$Arguments)
    $script:ActiveAction = $ActionLabel
    Set-RunningState -IsRunning $true -StatusText "$ActionLabel..."
    Append-Log "======================================================================"
    Append-Log "[$((Get-Date).ToString('HH:mm:ss'))] Starting: $ActionLabel"
    Append-Log "Command: `"$script:ChildPsExe`" $Arguments"
    Append-Log "======================================================================"
    try {
        $script:Runner.Start($script:ChildPsExe, $Arguments, $scriptRoot)
        $script:Timer.Start()
    } catch {
        Set-RunningState -IsRunning $false -StatusText "Failed to start"
        Append-Log "[ERROR] Failed to launch process: $_"
    }
}

# ---- DispatcherTimer to stream stdout/stderr cleanly on UI thread ----
$script:Timer = New-Object System.Windows.Threading.DispatcherTimer
$script:Timer.Interval = [TimeSpan]::FromMilliseconds(100)
$script:Timer.Add_Tick({
    $chunk = $script:Runner.Drain()
    if ($chunk) {
        $ui.TxtLog.AppendText($chunk)
        $ui.TxtLog.ScrollToEnd()
    }
    if (-not $script:Runner.Running) {
        # Final drain
        $rem = $script:Runner.Drain()
        if ($rem) {
            $ui.TxtLog.AppendText($rem)
            $ui.TxtLog.ScrollToEnd()
        }
        $script:Timer.Stop()
        $ec = $script:Runner.ExitCode
        if ($ec -eq 0) {
            Set-RunningState -IsRunning $false -StatusText "$($script:ActiveAction) — Complete!"
            Append-Log "`r`n[ OK ] $($script:ActiveAction) finished successfully (exit code 0)."
            Populate-LocalIsos
            Populate-UsbDisks
        } else {
            Set-RunningState -IsRunning $false -StatusText "$($script:ActiveAction) — Failed (exit $ec)"
            Append-Log "`r`n[ERROR] $($script:ActiveAction) exited with code $ec."
        }
    }
})

# ---- Wire Events ----
foreach ($rb in @($ui.RbSourceUup, $ui.RbSourceIso, $ui.RbSourceFolder)) {
    $rb.Add_Checked({ Update-UiState })
}
foreach ($chk in @(
    $ui.ChkNetFx3, $ui.ChkConvertEsd, $ui.ChkSkipCleanup,
    $ui.ChkUltraDebloat, $ui.ChkRemoveDefender, $ui.ChkRemoveOneDrive, $ui.ChkRemoveEdge,
    $ui.ChkStasixPerf, $ui.ChkWifiFix, $ui.ChkTermCanary, $ui.ChkPwshPreview, $ui.ChkChrome,
    $ui.ChkCreateUsb, $ui.ChkUsbDual
)) {
    $chk.Add_Checked({ Update-UiState })
    $chk.Add_Unchecked({ Update-UiState })
}
foreach ($tb in @($ui.TxtBuildNumber, $ui.TxtExistingFolder, $ui.TxtLanguage, $ui.TxtOutputTag, $ui.TxtDriversDir, $ui.TxtUsbLabel)) {
    $tb.Add_TextChanged({ Update-UiState })
}
foreach ($cb in @($ui.CmbBaseIso, $ui.CmbEdition, $ui.CmbArch, $ui.CmbUsbDisk, $ui.CmbUsbScheme)) {
    $cb.Add_SelectionChanged({ Update-UiState })
}
$ui.CmbBaseIso.Add_LostFocus({ Update-UiState })

# Presets
$ui.BtnPresetUltimate.Add_Click({
    $ui.RbSourceUup.IsChecked = $true
    $rogDir = Join-Path $scriptRoot "Drivers\RC73YA"
    if (Test-Path -LiteralPath $rogDir) { $ui.TxtDriversDir.Text = $rogDir }
    $ui.ChkWifiFix.IsChecked        = $true
    $ui.ChkUltraDebloat.IsChecked   = $true
    $ui.ChkRemoveDefender.IsChecked = $true
    $ui.ChkRemoveOneDrive.IsChecked = $true
    $ui.ChkRemoveEdge.IsChecked     = $true
    $ui.ChkStasixPerf.IsChecked     = $true
    $ui.ChkTermCanary.IsChecked     = $true
    $ui.ChkPwshPreview.IsChecked    = $true
    $ui.ChkChrome.IsChecked         = $true
    Update-UiState
    Append-Log "[INFO] Applied preset: Ultimate Gaming (ESU + ROG Ally Drivers + Wi-Fi Fix + Ultra Debloat + Stasix Perf + Terminal Canary + PowerShell Preview + Chrome)."
})

$ui.BtnPresetFastIso.Add_Click({
    Populate-LocalIsos
    $ui.RbSourceIso.IsChecked       = $true
    $ui.TxtDriversDir.Text          = ""
    $ui.ChkWifiFix.IsChecked        = $false
    $ui.ChkUltraDebloat.IsChecked   = $true
    $ui.ChkRemoveDefender.IsChecked = $true
    $ui.ChkRemoveOneDrive.IsChecked = $true
    $ui.ChkRemoveEdge.IsChecked     = $true
    $ui.ChkStasixPerf.IsChecked     = $true
    Update-UiState
    Append-Log "[INFO] Applied preset: Fast Rebuild from Local ISO (Ultra Debloat + Stasix Ultra Performance)."
})

$ui.BtnPresetMinimal.Add_Click({
    $ui.RbSourceUup.IsChecked       = $true
    $ui.TxtDriversDir.Text          = ""
    $ui.ChkWifiFix.IsChecked        = $false
    $ui.ChkUltraDebloat.IsChecked   = $false
    $ui.ChkRemoveDefender.IsChecked = $false
    $ui.ChkRemoveOneDrive.IsChecked = $false
    $ui.ChkRemoveEdge.IsChecked     = $false
    $ui.ChkStasixPerf.IsChecked     = $false
    $ui.ChkTermCanary.IsChecked     = $false
    $ui.ChkPwshPreview.IsChecked    = $false
    $ui.ChkChrome.IsChecked         = $false
    Update-UiState
    Append-Log "[INFO] Applied preset: Clean Minimal ESU (No Store Apps only)."
})

# File / Folder Browsers
$ui.BtnBrowseIso.Add_Click({
    $dlg = New-Object Microsoft.Win32.OpenFileDialog
    $dlg.Filter = "ISO Images (*.iso)|*.iso|All Files (*.*)|*.*"
    $outDir = Join-Path $scriptRoot "output"
    if (Test-Path -LiteralPath $outDir) { $dlg.InitialDirectory = $outDir }
    if ($dlg.ShowDialog()) { $ui.CmbBaseIso.Text = $dlg.FileName; Update-UiState }
})

$ui.BtnBrowseFlashIso.Add_Click({
    $dlg = New-Object Microsoft.Win32.OpenFileDialog
    $dlg.Filter = "ISO Images (*.iso)|*.iso|All Files (*.*)|*.*"
    $outDir = Join-Path $scriptRoot "output"
    if (Test-Path -LiteralPath $outDir) { $dlg.InitialDirectory = $outDir }
    if ($dlg.ShowDialog()) { $ui.CmbFlashIso.Text = $dlg.FileName }
})

$ui.BtnBrowseFolder.Add_Click({
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = "Select unpacked Windows ISO folder (containing sources\install.wim)"
    if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        $ui.TxtExistingFolder.Text = $dlg.SelectedPath
        Update-UiState
    }
})

$ui.BtnBrowseDrivers.Add_Click({
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = "Select folder containing .inf driver packages"
    if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        $ui.TxtDriversDir.Text = $dlg.SelectedPath
        Update-UiState
    }
})

$ui.BtnUseRogDrivers.Add_Click({
    $ui.TxtDriversDir.Text = Join-Path $scriptRoot "Drivers\RC73YA"
    Update-UiState
})
$ui.BtnClearDrivers.Add_Click({
    $ui.TxtDriversDir.Text = ""
    Update-UiState
})

$ui.BtnRefreshUsb.Add_Click({
    Populate-UsbDisks
    Update-UiState
    Append-Log "[INFO] Refreshed USB drive list ($($script:UsbDiskMap.Count) eligible USB disk(s) found)."
})

$ui.BtnCopyCmd.Add_Click({
    [System.Windows.Clipboard]::SetText($ui.TxtCmdPreview.Text)
    Append-Log "[INFO] Command copied to clipboard."
})

$ui.BtnClearLog.Add_Click({ $ui.TxtLog.Clear() })

$ui.BtnOpenOutput.Add_Click({
    $outDir = Join-Path $scriptRoot "output"
    if (-not (Test-Path -LiteralPath $outDir)) { New-Item -ItemType Directory -Path $outDir -Force | Out-Null }
    Start-Process "explorer.exe" -ArgumentList "`"$outDir`""
})

$ui.BtnCancel.Add_Click({
    $res = [System.Windows.MessageBox]::Show(
        "Terminate the running task now?",
        "Cancel Task",
        [System.Windows.MessageBoxButton]::YesNo,
        [System.Windows.MessageBoxImage]::Warning
    )
    if ($res -eq [System.Windows.MessageBoxResult]::Yes) {
        $script:Runner.KillTree()
        Append-Log "[WARN] Task cancelled by user."
    }
})

$ui.BtnDownloadRogDrivers.Add_Click({
    $dlScript = Join-Path $scriptRoot "Download-RogXboxAllyDrivers.ps1"
    if (-not (Test-Path -LiteralPath $dlScript)) {
        [System.Windows.MessageBox]::Show("Script not found: $dlScript", "Error", "OK", "Error") | Out-Null
        return
    }
    Start-BackgroundProcess -ActionLabel "Download ROG Ally Drivers" `
        -Arguments "-NoProfile -ExecutionPolicy Bypass -File `"$dlScript`""
})

$ui.BtnFlashUsbNow.Add_Click({
    $iso = $ui.CmbFlashIso.Text.Trim()
    if (-not $iso -or -not (Test-Path -LiteralPath $iso)) {
        [System.Windows.MessageBox]::Show("Please select a valid .iso file to flash.", "Missing ISO", "OK", "Warning") | Out-Null
        return
    }
    $usb = Get-SelectedUsbDisk
    if (-not $usb) {
        [System.Windows.MessageBox]::Show("No eligible USB flash drive is selected. Plug in an 8 GB+ USB drive and click Refresh.", "No USB Drive", "OK", "Warning") | Out-Null
        return
    }
    $scheme = Get-SelectedUsbScheme
    $lbl = $ui.TxtUsbLabel.Text.Trim()
    if (-not $lbl) { $lbl = "WIN10_22H2" }

    $confirm = [System.Windows.MessageBox]::Show(
        "WARNING: ALL DATA ON THIS USB DRIVE WILL BE PERMANENTLY ERASED!`n`nTarget: $($usb.Label)`nISO: $(Split-Path $iso -Leaf)`nScheme: $scheme$(if ($ui.ChkUsbDual.IsChecked) { ' (Dual FAT32+NTFS)' } else { ' (Single FAT32 + Auto SWM Split)' })`n`nProceed to wipe and create bootable USB?",
        "Confirm USB Erase",
        [System.Windows.MessageBoxButton]::YesNo,
        [System.Windows.MessageBoxImage]::Warning
    )
    if ($confirm -ne [System.Windows.MessageBoxResult]::Yes) { return }

    $usbScript = Join-Path $scriptRoot "Write-BootableUsb.ps1"
    $argsStr = "-NoProfile -ExecutionPolicy Bypass -File `"$usbScript`" -IsoPath `"$iso`" -DiskNumber $($usb.DiskNumber) -PartitionScheme $scheme -VolumeLabel `"$lbl`" -Force"
    if ($ui.ChkUsbDual.IsChecked) { $argsStr += " -UseDualPartition" }
    Start-BackgroundProcess -ActionLabel "Flash Bootable USB (Disk $($usb.DiskNumber))" -Arguments $argsStr
})

$ui.BtnStartBuild.Add_Click({
    if ($ui.RbSourceIso.IsChecked) {
        $iso = $ui.CmbBaseIso.Text.Trim()
        if (-not $iso -or -not (Test-Path -LiteralPath $iso)) {
            [System.Windows.MessageBox]::Show("Source Mode is 'Existing ISO', please choose a valid .iso file.", "Missing Base ISO", "OK", "Warning") | Out-Null
            return
        }
    } elseif ($ui.RbSourceFolder.IsChecked) {
        $fld = $ui.TxtExistingFolder.Text.Trim()
        if (-not $fld -or -not (Test-Path -LiteralPath (Join-Path $fld "sources\install.wim"))) {
            [System.Windows.MessageBox]::Show("Source Mode is 'Unpacked Folder', please select a folder containing sources\install.wim.", "Invalid Folder", "OK", "Warning") | Out-Null
            return
        }
    }

    if ($ui.ChkCreateUsb.IsChecked) {
        $usb = Get-SelectedUsbDisk
        if (-not $usb) {
            [System.Windows.MessageBox]::Show("Create Bootable USB is checked, but no eligible USB flash drive was detected. Plug in a USB drive and click Refresh on the Bootable USB tab.", "No USB Drive", "OK", "Warning") | Out-Null
            return
        }
        $confirm = [System.Windows.MessageBox]::Show(
            "After building the ISO, ALL DATA ON THIS USB DRIVE WILL BE PERMANENTLY ERASED:`n`n$($usb.Label)`n`nContinue with ISO build + USB creation?",
            "Confirm Build & USB Erase",
            [System.Windows.MessageBoxButton]::YesNo,
            [System.Windows.MessageBoxImage]::Warning
        )
        if ($confirm -ne [System.Windows.MessageBoxResult]::Yes) { return }
    }

    $argsStr = Build-IsoArguments -IncludeForceForUsb
    $label = if ($ui.ChkCreateUsb.IsChecked) { "Build ISO + Bootable USB" } else { "Build Windows 10 ISO" }
    Start-BackgroundProcess -ActionLabel $label -Arguments $argsStr
})

$window.Add_Closing({
    param($s, $e)
    if ($script:Runner.Running) {
        $res = [System.Windows.MessageBox]::Show(
            "A build or USB task is still running. Cancel it and exit?",
            "Task Still Running",
            [System.Windows.MessageBoxButton]::YesNo,
            [System.Windows.MessageBoxImage]::Warning
        )
        if ($res -ne [System.Windows.MessageBoxResult]::Yes) {
            $e.Cancel = $true
        } else {
            $script:Runner.KillTree()
        }
    }
})

# ---- Initial Populate ----
$defaultRogDrivers = Join-Path $scriptRoot "Drivers\RC73YA"
if (Test-Path -LiteralPath $defaultRogDrivers) {
    $ui.TxtDriversDir.Text = $defaultRogDrivers
}
Populate-LocalIsos
Populate-UsbDisks
Update-UiState

if ($SmokeTest) {
    Write-Output "[OK] WPF GUI loaded cleanly ($($ui.Count) controls bound, $($script:UsbDiskMap.Count) USB disk(s) detected)."
    Write-Output "[OK] Command preview: $($ui.TxtCmdPreview.Text)"
    exit 0
}

[void]$window.ShowDialog()
