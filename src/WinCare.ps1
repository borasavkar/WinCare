#requires -Version 5.1
<#
    WinCare - WPF front end
    ---------------------------------------------------------------------------
    * Windows 11 look: system theme (light/dark), system accent color,
      dark title bar, Segoe UI Variable / Segoe Fluent Icons.
    * Every operation runs in a background runspace: the UI never freezes.
    * All text comes from ../lang/*.json. This file is ASCII-only.
    * Language / theme changes rebuild the window in place.
#>
param(
    # Screenshot mode (documentation and visual checks). Read-only: no button is
    # pressed and no setting is saved. Example:
    #   powershell -STA -File src\WinCare.ps1 -ScreenshotDir docs\screenshots -Language en -Theme dark
    [string]$ScreenshotDir = '',
    [string]$Language = '',
    [string]$Theme = '',
    # 'Live' shows a sample live panel; 'PerfCheck' runs the read-only "before you play" check; 'NetDiag' the detailed network check;
    # 'Task:<key>' opens a command's page the way the Overview's Show button does (e.g. Task:Apps)
    [string]$CapturePages = 'NavOverview,NavCleanup,NavHealth,NavDisks,NavNetwork,NavPerformance,NavActivity,NavSettings',
    [int]$Height = 0,
    [int]$Width = 0
)

$ErrorActionPreference = 'Stop'

$script:AppName    = 'WinCare'
$script:AppVersion = '1.10.0'
$script:ProjectUrl = 'https://github.com/borasavkar/WinCare'

$script:Root      = Split-Path -Parent $PSScriptRoot
$script:CorePath  = Join-Path $PSScriptRoot 'Core.psm1'
$script:LangDir   = Join-Path $script:Root 'lang'
$script:ConfigDir = $null      # set after Core is loaded (portable data folder)
$script:ConfigFile= $null

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase

if (-not (Test-Path -LiteralPath $script:CorePath) -or -not (Test-Path -LiteralPath (Join-Path $script:LangDir 'en.json'))) {
    [void][System.Windows.MessageBox]::Show("Missing files. Expected:`n$script:CorePath`n$script:LangDir\en.json", $script:AppName, 'OK', 'Error')
    exit 1
}
Import-Module $script:CorePath -Force -DisableNameChecking
$script:ConfigDir  = Get-DataDirectory
$script:ConfigFile = Join-Path $script:ConfigDir 'settings.json'

# =============================================================================
#  Settings
# =============================================================================
function Read-Settings {
    $s = [pscustomobject]@{ Language = ''; Theme = 'system' }
    try {
        if (Test-Path -LiteralPath $script:ConfigFile) {
            $j = [IO.File]::ReadAllText($script:ConfigFile, [Text.Encoding]::UTF8) | ConvertFrom-Json
            if ($j.Language) { $s.Language = [string]$j.Language }
            if ($j.Theme)    { $s.Theme    = [string]$j.Theme }
        }
    } catch { }
    if (-not $s.Language) { $s.Language = Get-DefaultLanguageCode -Directory $script:LangDir }
    $s
}

function Save-Settings {
    try {
        if (-not (Test-Path -LiteralPath $script:ConfigDir)) { New-Item -ItemType Directory -Path $script:ConfigDir -Force | Out-Null }
        $json = [pscustomobject]@{ Language = $script:Settings.Language; Theme = $script:Settings.Theme } | ConvertTo-Json
        [IO.File]::WriteAllText($script:ConfigFile, $json, (New-Object Text.UTF8Encoding($false)))
    } catch { }
}

$script:Settings = Read-Settings
if ($Language) { $script:Settings.Language = $Language }
if ($Theme)    { $script:Settings.Theme    = $Theme }
Initialize-Language -Directory $script:LangDir -Code $script:Settings.Language

if (-not $ScreenshotDir -and -not (Test-IsAdmin)) {
    [void][System.Windows.MessageBox]::Show((T 'app.needAdmin'), $script:AppName, 'OK', 'Warning')
    exit 1
}

# =============================================================================
#  Theme
# =============================================================================
function Test-SystemDark {
    try { return ((Get-ItemProperty 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Themes\Personalize' -ErrorAction Stop).AppsUseLightTheme -eq 0) }
    catch { return $true }
}

function Get-AccentColor {
    try {
        $a = (Get-ItemProperty 'HKCU:\SOFTWARE\Microsoft\Windows\DWM' -ErrorAction Stop).AccentColor
        return ('#{0:X2}{1:X2}{2:X2}' -f ($a -band 0xFF), (($a -shr 8) -band 0xFF), (($a -shr 16) -band 0xFF))
    } catch { return '#0067C0' }
}

function Get-Palette {
    $dark = switch ($script:Settings.Theme) { 'dark' { $true } 'light' { $false } default { Test-SystemDark } }
    $script:IsDark = $dark
    if ($dark) {
        $p = @{
            Bg='#202020'; Side='#1A1A1A'; Card='#2B2B2B'; CardAlt='#323232'; Stroke='#3A3A3A'; StrokeSoft='#333333'
            Text='#FFFFFF'; Text2='#C8C8C8'; Text3='#8A8A8A'; Hover='#2D2D2D'; Selected='#353535'
            Good='#6CCB5F'; GoodSoft='#1E3A1E'; Warn='#FCE100'; WarnSoft='#3D3712'; Bad='#FF99A4'; BadSoft='#442726'
            Btn='#373737'; BtnHover='#3D3D3D'; Scrim='#99000000'; Log='#1C1C1C'
        }
    } else {
        $p = @{
            Bg='#F3F3F3'; Side='#EBEBEB'; Card='#FFFFFF'; CardAlt='#F9F9F9'; Stroke='#E3E3E3'; StrokeSoft='#EDEDED'
            Text='#1B1B1B'; Text2='#5C5C5C'; Text3='#8B8B8B'; Hover='#E4E4E4'; Selected='#DCDCDC'
            Good='#0F7B0F'; GoodSoft='#DFF6DD'; Warn='#9D5D00'; WarnSoft='#FFF4CE'; Bad='#C42B1C'; BadSoft='#FDE7E9'
            Btn='#FBFBFB'; BtnHover='#F0F0F0'; Scrim='#66000000'; Log='#FAFAFA'
        }
    }
    $p.Accent = Get-AccentColor
    $p
}

# =============================================================================
#  Cleanup item type (live two-way binding, live totals)
# =============================================================================
if (-not ('WcCleanupItem' -as [type])) {
    Add-Type -ReferencedAssemblies PresentationCore, WindowsBase, System.Xaml -TypeDefinition @'
using System.ComponentModel;
using System.Windows;
public class WcCleanupItem : INotifyPropertyChanged {
    private bool _selected; private double _bytes; private string _size = "";
    public string Key { get; set; }
    public string Title { get; set; }
    public string Description { get; set; }
    public string Warning { get; set; }
    public Visibility WarningVisibility { get { return string.IsNullOrEmpty(Warning) ? Visibility.Collapsed : Visibility.Visible; } }
    public bool Selected { get { return _selected; } set { _selected = value; Raise("Selected"); } }
    public double Bytes  { get { return _bytes; }    set { _bytes = value;    Raise("Bytes"); } }
    public string SizeText { get { return _size; }   set { _size = value;     Raise("SizeText"); } }
    public event PropertyChangedEventHandler PropertyChanged;
    private void Raise(string n) { var h = PropertyChanged; if (h != null) h(this, new PropertyChangedEventArgs(n)); }
}
'@
}

if (-not ('WcTaskbar' -as [type])) {
    # Window relaunch properties: tell the taskbar that pinning this window must
    # pin WinCare.exe (name + icon), not the hosting powershell.exe.
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class WcTaskbar {
    [StructLayout(LayoutKind.Sequential, Pack = 4)]
    public struct PropertyKey { public Guid fmtid; public uint pid; }

    // PROPVARIANT is 16 bytes on x86 and 24 on x64; only vt and the pointer are used
    [StructLayout(LayoutKind.Explicit, Size = 24)]
    public struct PropVariant { [FieldOffset(0)] public ushort vt; [FieldOffset(8)] public IntPtr p; }

    [ComImport, Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IPropertyStore {
        [PreserveSig] int GetCount(out uint count);
        [PreserveSig] int GetAt(uint index, out PropertyKey key);
        [PreserveSig] int GetValue(ref PropertyKey key, out PropVariant value);
        [PreserveSig] int SetValue(ref PropertyKey key, ref PropVariant value);
        [PreserveSig] int Commit();
    }

    [DllImport("shell32.dll")]
    static extern int SHGetPropertyStoreForWindow(IntPtr hwnd, ref Guid iid, [MarshalAs(UnmanagedType.Interface)] out IPropertyStore store);
    [DllImport("ole32.dll")]
    static extern int PropVariantClear(ref PropVariant value);

    // System.AppUserModel.* property set
    static readonly Guid Fmt = new Guid("9F4C2855-9F79-4B39-A8D0-E1D42DE1D5F3");
    const uint RelaunchCommand = 2, RelaunchIcon = 3, RelaunchName = 4, AppId = 5;

    static IPropertyStore Open(IntPtr hwnd) {
        Guid iid = new Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99");
        IPropertyStore store;
        Marshal.ThrowExceptionForHR(SHGetPropertyStoreForWindow(hwnd, ref iid, out store));
        return store;
    }

    static void Put(IPropertyStore store, uint pid, string value) {
        PropertyKey key = new PropertyKey(); key.fmtid = Fmt; key.pid = pid;
        PropVariant pv = new PropVariant();
        if (value != null) { pv.vt = 31; pv.p = Marshal.StringToCoTaskMemUni(value); }   // VT_LPWSTR, else VT_EMPTY
        try { Marshal.ThrowExceptionForHR(store.SetValue(ref key, ref pv)); }
        finally { PropVariantClear(ref pv); }
    }

    public static void Set(IntPtr hwnd, string appId, string command, string name, string icon) {
        IPropertyStore store = Open(hwnd);
        try {
            Put(store, RelaunchCommand, command);
            Put(store, RelaunchName, name);
            Put(store, RelaunchIcon, icon);
            Put(store, AppId, appId);          // the relaunch values apply only with an explicit ID
            store.Commit();
        } finally { Marshal.ReleaseComObject(store); }
    }

    // Windows asks apps to remove these before the window is destroyed
    public static void Clear(IntPtr hwnd) {
        IPropertyStore store = Open(hwnd);
        try {
            Put(store, AppId, null); Put(store, RelaunchCommand, null);
            Put(store, RelaunchName, null); Put(store, RelaunchIcon, null);
            store.Commit();
        } finally { Marshal.ReleaseComObject(store); }
    }

    public static string Get(IntPtr hwnd, uint pid) {
        IPropertyStore store = Open(hwnd);
        try {
            PropertyKey key = new PropertyKey(); key.fmtid = Fmt; key.pid = pid;
            PropVariant pv;
            Marshal.ThrowExceptionForHR(store.GetValue(ref key, out pv));
            try { return pv.vt == 31 ? Marshal.PtrToStringUni(pv.p) : null; } finally { PropVariantClear(ref pv); }
        } finally { Marshal.ReleaseComObject(store); }
    }
}
'@
}

if (-not ('WcShell' -as [type])) {
    Add-Type -TypeDefinition @'
using System.Runtime.InteropServices;
public static class WcShell {
    [DllImport("shell32.dll", CharSet = CharSet.Unicode)] public static extern int SetCurrentProcessExplicitAppUserModelID(string id);
}
'@
}
# Own taskbar identity: WinCare is not grouped with other PowerShell windows
try { [void][WcShell]::SetCurrentProcessExplicitAppUserModelID('borasavkar.WinCare') } catch { }

function Reset-JumpList {
    # Windows PowerShell 5.1 adds its own "Run as Administrator" task to the
    # jump list of its process, in the background, shortly after start. Under
    # WinCare's taskbar identity that task does not work ("the item is not
    # available"). An empty WinCare jump list, applied after it, replaces it.
    try {
        $jl = New-Object System.Windows.Shell.JumpList
        $jl.ShowFrequentCategory = $false; $jl.ShowRecentCategory = $false
        $jl.Apply()
    } catch { }
}

if (-not ('WcDwm' -as [type])) {
    Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices;
public static class WcDwm {
    [DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(IntPtr h, int a, ref int v, int s);
}
'@
}

# =============================================================================
#  XAML
# =============================================================================
$script:XamlTemplate = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="@AppName@" Width="1120" Height="740" MinWidth="960" MinHeight="620"
        WindowStartupLocation="CenterScreen" Background="@Bg@"
        FontFamily="Segoe UI Variable Text, Segoe UI" FontSize="14"
        TextOptions.TextFormattingMode="Display" UseLayoutRounding="True" SnapsToDevicePixels="True">
  <Window.Resources>
    <SolidColorBrush x:Key="Bg" Color="@Bg@"/>          <SolidColorBrush x:Key="Side" Color="@Side@"/>
    <SolidColorBrush x:Key="Card" Color="@Card@"/>      <SolidColorBrush x:Key="CardAlt" Color="@CardAlt@"/>
    <SolidColorBrush x:Key="Stroke" Color="@Stroke@"/>  <SolidColorBrush x:Key="StrokeSoft" Color="@StrokeSoft@"/>
    <SolidColorBrush x:Key="Text" Color="@Text@"/>      <SolidColorBrush x:Key="Text2" Color="@Text2@"/>
    <SolidColorBrush x:Key="Text3" Color="@Text3@"/>    <SolidColorBrush x:Key="Hover" Color="@Hover@"/>
    <SolidColorBrush x:Key="Selected" Color="@Selected@"/>
    <SolidColorBrush x:Key="Accent" Color="@Accent@"/>
    <SolidColorBrush x:Key="Good" Color="@Good@"/>      <SolidColorBrush x:Key="GoodSoft" Color="@GoodSoft@"/>
    <SolidColorBrush x:Key="Warn" Color="@Warn@"/>      <SolidColorBrush x:Key="WarnSoft" Color="@WarnSoft@"/>
    <SolidColorBrush x:Key="Bad" Color="@Bad@"/>        <SolidColorBrush x:Key="BadSoft" Color="@BadSoft@"/>
    <SolidColorBrush x:Key="Btn" Color="@Btn@"/>        <SolidColorBrush x:Key="BtnHover" Color="@BtnHover@"/>
    <SolidColorBrush x:Key="Scrim" Color="@Scrim@"/>    <SolidColorBrush x:Key="Log" Color="@Log@"/>
    <FontFamily x:Key="Icons">Segoe Fluent Icons, Segoe MDL2 Assets</FontFamily>
    <FontFamily x:Key="Display">Segoe UI Variable Display, Segoe UI</FontFamily>

    <!-- Keyboard focus: a ring around the focused control, like Windows 11 -->
    <Style x:Key="FocusRing">
      <Setter Property="Control.Template"><Setter.Value>
        <ControlTemplate>
          <Border Margin="-3" CornerRadius="8" BorderThickness="2" BorderBrush="{StaticResource Text}" SnapsToDevicePixels="True"/>
        </ControlTemplate>
      </Setter.Value></Setter>
    </Style>
    <Style x:Key="H1" TargetType="TextBlock">
      <Setter Property="FontFamily" Value="{StaticResource Display}"/><Setter Property="FontSize" Value="28"/>
      <Setter Property="FontWeight" Value="SemiBold"/><Setter Property="Foreground" Value="{StaticResource Text}"/>
    </Style>
    <Style x:Key="H2" TargetType="TextBlock">
      <Setter Property="FontFamily" Value="{StaticResource Display}"/><Setter Property="FontSize" Value="16"/>
      <Setter Property="FontWeight" Value="SemiBold"/><Setter Property="Foreground" Value="{StaticResource Text}"/>
    </Style>
    <Style x:Key="Body" TargetType="TextBlock">
      <Setter Property="Foreground" Value="{StaticResource Text}"/><Setter Property="TextWrapping" Value="Wrap"/>
    </Style>
    <Style x:Key="Sub" TargetType="TextBlock">
      <Setter Property="FontSize" Value="13"/><Setter Property="Foreground" Value="{StaticResource Text2}"/>
      <Setter Property="TextWrapping" Value="Wrap"/><Setter Property="LineHeight" Value="19"/>
    </Style>
    <Style x:Key="Caption" TargetType="TextBlock">
      <Setter Property="FontSize" Value="12"/><Setter Property="Foreground" Value="{StaticResource Text3}"/>
      <Setter Property="TextWrapping" Value="Wrap"/>
    </Style>
    <Style x:Key="State" TargetType="TextBlock">
      <Setter Property="FontSize" Value="12.5"/><Setter Property="Foreground" Value="{StaticResource Text2}"/>
      <Setter Property="Margin" Value="0,6,0,0"/><Setter Property="TextWrapping" Value="Wrap"/>
      <Style.Triggers><Trigger Property="Text" Value=""><Setter Property="Visibility" Value="Collapsed"/></Trigger></Style.Triggers>
    </Style>
    <Style x:Key="Cmd" TargetType="TextBlock">
      <Setter Property="FontFamily" Value="Cascadia Mono, Consolas"/><Setter Property="FontSize" Value="11.5"/>
      <Setter Property="Foreground" Value="{StaticResource Text3}"/><Setter Property="Margin" Value="0,6,0,0"/>
      <Setter Property="TextWrapping" Value="Wrap"/>
    </Style>
    <Style x:Key="Input" TargetType="TextBox">
      <Setter Property="Foreground" Value="{StaticResource Text}"/><Setter Property="Background" Value="{StaticResource Btn}"/>
      <Setter Property="CaretBrush" Value="{StaticResource Text}"/><Setter Property="FontFamily" Value="Cascadia Mono, Consolas"/>
      <Setter Property="FontSize" Value="12.5"/><Setter Property="Padding" Value="10,7"/>
      <Setter Property="Template"><Setter.Value>
        <ControlTemplate TargetType="TextBox">
          <Border x:Name="b" Background="{TemplateBinding Background}" BorderBrush="{StaticResource Stroke}" BorderThickness="1" CornerRadius="6">
            <ScrollViewer x:Name="PART_ContentHost" Margin="{TemplateBinding Padding}" VerticalAlignment="Center"/>
          </Border>
          <ControlTemplate.Triggers>
            <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="b" Property="BorderBrush" Value="{StaticResource Accent}"/></Trigger>
            <Trigger Property="IsEnabled" Value="False"><Setter TargetName="b" Property="Opacity" Value="0.4"/></Trigger>
          </ControlTemplate.Triggers>
        </ControlTemplate>
      </Setter.Value></Setter>
    </Style>
    <Style x:Key="Pill" TargetType="RadioButton">
      <Setter Property="FocusVisualStyle" Value="{StaticResource FocusRing}"/>
      <Setter Property="Foreground" Value="{StaticResource Text}"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Margin" Value="0,0,8,8"/><Setter Property="MinWidth" Value="56"/>
      <Setter Property="Template"><Setter.Value>
        <ControlTemplate TargetType="RadioButton">
          <Border x:Name="b" CornerRadius="6" Padding="14,7" Background="{StaticResource Btn}" BorderBrush="{StaticResource Stroke}" BorderThickness="1">
            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
          </Border>
          <ControlTemplate.Triggers>
            <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="b" Property="Background" Value="{StaticResource BtnHover}"/></Trigger>
            <Trigger Property="IsChecked" Value="True">
              <Setter TargetName="b" Property="Background" Value="{StaticResource Accent}"/>
              <Setter TargetName="b" Property="BorderBrush" Value="{StaticResource Accent}"/>
              <Setter Property="Foreground" Value="White"/>
            </Trigger>
            <Trigger Property="IsEnabled" Value="False"><Setter TargetName="b" Property="Opacity" Value="0.4"/></Trigger>
          </ControlTemplate.Triggers>
        </ControlTemplate>
      </Setter.Value></Setter>
    </Style>
    <Style x:Key="Icon" TargetType="TextBlock">
      <Setter Property="FontFamily" Value="{StaticResource Icons}"/><Setter Property="FontSize" Value="16"/>
      <Setter Property="VerticalAlignment" Value="Center"/><Setter Property="Foreground" Value="{StaticResource Text2}"/>
    </Style>

    <Style x:Key="CardBox" TargetType="Border">
      <Setter Property="Background" Value="{StaticResource Card}"/><Setter Property="BorderBrush" Value="{StaticResource Stroke}"/>
      <Setter Property="BorderThickness" Value="1"/><Setter Property="CornerRadius" Value="8"/>
      <Setter Property="Padding" Value="20"/><Setter Property="Margin" Value="0,0,0,12"/>
    </Style>
    <Style x:Key="Row" TargetType="Border" BasedOn="{StaticResource CardBox}">
      <Setter Property="Padding" Value="20,16"/><Setter Property="Margin" Value="0,0,0,6"/>
    </Style>

    <Style x:Key="Primary" TargetType="Button">
      <Setter Property="FocusVisualStyle" Value="{StaticResource FocusRing}"/>
      <Setter Property="Foreground" Value="White"/><Setter Property="Background" Value="{StaticResource Accent}"/>
      <Setter Property="FontWeight" Value="SemiBold"/><Setter Property="Padding" Value="22,10"/>
      <Setter Property="MinWidth" Value="120"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value>
        <ControlTemplate TargetType="Button">
          <Border x:Name="b" Background="{TemplateBinding Background}" CornerRadius="6" Padding="{TemplateBinding Padding}">
            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
          </Border>
          <ControlTemplate.Triggers>
            <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="b" Property="Opacity" Value="0.9"/></Trigger>
            <Trigger Property="IsPressed" Value="True"><Setter TargetName="b" Property="Opacity" Value="0.75"/></Trigger>
            <Trigger Property="IsEnabled" Value="False"><Setter TargetName="b" Property="Opacity" Value="0.4"/></Trigger>
          </ControlTemplate.Triggers>
        </ControlTemplate>
      </Setter.Value></Setter>
    </Style>
    <Style x:Key="Secondary" TargetType="Button">
      <Setter Property="FocusVisualStyle" Value="{StaticResource FocusRing}"/>
      <Setter Property="Foreground" Value="{StaticResource Text}"/><Setter Property="Background" Value="{StaticResource Btn}"/>
      <Setter Property="Padding" Value="18,9"/><Setter Property="MinWidth" Value="96"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value>
        <ControlTemplate TargetType="Button">
          <Border x:Name="b" Background="{TemplateBinding Background}" BorderBrush="{StaticResource Stroke}"
                  BorderThickness="1" CornerRadius="6" Padding="{TemplateBinding Padding}">
            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
          </Border>
          <ControlTemplate.Triggers>
            <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="b" Property="Background" Value="{StaticResource BtnHover}"/></Trigger>
            <Trigger Property="IsPressed" Value="True"><Setter TargetName="b" Property="Opacity" Value="0.8"/></Trigger>
            <Trigger Property="IsEnabled" Value="False"><Setter TargetName="b" Property="Opacity" Value="0.4"/></Trigger>
          </ControlTemplate.Triggers>
        </ControlTemplate>
      </Setter.Value></Setter>
    </Style>
    <Style x:Key="Subtle" TargetType="Button">
      <Setter Property="FocusVisualStyle" Value="{StaticResource FocusRing}"/>
      <Setter Property="Foreground" Value="{StaticResource Accent}"/><Setter Property="Padding" Value="10,6"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value>
        <ControlTemplate TargetType="Button">
          <Border x:Name="b" Background="Transparent" CornerRadius="6" Padding="{TemplateBinding Padding}">
            <ContentPresenter VerticalAlignment="Center"/>
          </Border>
          <ControlTemplate.Triggers>
            <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="b" Property="Background" Value="{StaticResource Hover}"/></Trigger>
            <Trigger Property="IsEnabled" Value="False"><Setter TargetName="b" Property="Opacity" Value="0.4"/></Trigger>
          </ControlTemplate.Triggers>
        </ControlTemplate>
      </Setter.Value></Setter>
    </Style>
    <Style x:Key="Tile" TargetType="Button">
      <Setter Property="FocusVisualStyle" Value="{StaticResource FocusRing}"/>
      <Setter Property="Cursor" Value="Hand"/><Setter Property="Margin" Value="0,0,12,0"/>
      <Setter Property="HorizontalContentAlignment" Value="Stretch"/>
      <Setter Property="Template"><Setter.Value>
        <ControlTemplate TargetType="Button">
          <Border x:Name="b" Background="{StaticResource Card}" BorderBrush="{StaticResource Stroke}"
                  BorderThickness="1" CornerRadius="8" Padding="18,16">
            <ContentPresenter/>
          </Border>
          <ControlTemplate.Triggers>
            <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="b" Property="Background" Value="{StaticResource CardAlt}"/></Trigger>
          </ControlTemplate.Triggers>
        </ControlTemplate>
      </Setter.Value></Setter>
    </Style>

    <Style x:Key="Nav" TargetType="RadioButton">
      <Setter Property="FocusVisualStyle" Value="{StaticResource FocusRing}"/>
      <Setter Property="Foreground" Value="{StaticResource Text}"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Margin" Value="8,1"/><Setter Property="GroupName" Value="nav"/>
      <Setter Property="Template"><Setter.Value>
        <ControlTemplate TargetType="RadioButton">
          <Grid Height="38">
            <Border x:Name="bg" CornerRadius="6" Background="Transparent"/>
            <Border x:Name="pill" Width="3" Height="16" CornerRadius="2" Background="{StaticResource Accent}"
                    HorizontalAlignment="Left" Visibility="Collapsed"/>
            <StackPanel Orientation="Horizontal" Margin="14,0,0,0" VerticalAlignment="Center">
              <TextBlock Text="{TemplateBinding Tag}" FontFamily="{StaticResource Icons}" FontSize="16" Width="30"
                         VerticalAlignment="Center" Foreground="{TemplateBinding Foreground}"/>
              <ContentPresenter VerticalAlignment="Center"/>
            </StackPanel>
          </Grid>
          <ControlTemplate.Triggers>
            <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="bg" Property="Background" Value="{StaticResource Hover}"/></Trigger>
            <Trigger Property="IsChecked" Value="True">
              <Setter TargetName="bg" Property="Background" Value="{StaticResource Selected}"/>
              <Setter TargetName="pill" Property="Visibility" Value="Visible"/>
            </Trigger>
          </ControlTemplate.Triggers>
        </ControlTemplate>
      </Setter.Value></Setter>
    </Style>
    <Style x:Key="Choice" TargetType="RadioButton">
      <Setter Property="FocusVisualStyle" Value="{StaticResource FocusRing}"/>
      <Setter Property="Foreground" Value="{StaticResource Text}"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Margin" Value="0,0,0,4"/>
      <Setter Property="Template"><Setter.Value>
        <ControlTemplate TargetType="RadioButton">
          <Border x:Name="b" CornerRadius="6" Padding="12,10" Background="Transparent">
            <Grid>
              <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
              <Grid Width="20" Height="20" VerticalAlignment="Center">
                <Ellipse x:Name="ring" Stroke="{StaticResource Text3}" StrokeThickness="1.5"/>
                <Ellipse x:Name="dot" Width="10" Height="10" Fill="White" Visibility="Collapsed"/>
              </Grid>
              <ContentPresenter Grid.Column="1" Margin="12,0,0,0" VerticalAlignment="Center"/>
            </Grid>
          </Border>
          <ControlTemplate.Triggers>
            <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="b" Property="Background" Value="{StaticResource Hover}"/></Trigger>
            <Trigger Property="IsChecked" Value="True">
              <Setter TargetName="ring" Property="Fill" Value="{StaticResource Accent}"/>
              <Setter TargetName="ring" Property="Stroke" Value="{StaticResource Accent}"/>
              <Setter TargetName="dot" Property="Visibility" Value="Visible"/>
            </Trigger>
            <Trigger Property="IsEnabled" Value="False"><Setter TargetName="b" Property="Opacity" Value="0.4"/></Trigger>
          </ControlTemplate.Triggers>
        </ControlTemplate>
      </Setter.Value></Setter>
    </Style>

    <Style TargetType="CheckBox">
      <Setter Property="FocusVisualStyle" Value="{StaticResource FocusRing}"/>
      <Setter Property="Foreground" Value="{StaticResource Text}"/><Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value>
        <ControlTemplate TargetType="CheckBox">
          <StackPanel Orientation="Horizontal" Background="Transparent">
            <Border x:Name="box" Width="20" Height="20" CornerRadius="4" BorderThickness="1.5"
                    BorderBrush="{StaticResource Text3}" Background="Transparent" VerticalAlignment="Center">
              <TextBlock x:Name="tick" Text="&#xE73E;" FontFamily="{StaticResource Icons}" FontSize="12"
                         Foreground="White" HorizontalAlignment="Center" VerticalAlignment="Center" Visibility="Collapsed"/>
            </Border>
            <ContentPresenter x:Name="cp" Margin="12,0,0,0" VerticalAlignment="Center"/>
          </StackPanel>
          <ControlTemplate.Triggers>
            <Trigger Property="Content" Value="{x:Null}"><Setter TargetName="cp" Property="Margin" Value="0"/></Trigger>
            <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="box" Property="BorderBrush" Value="{StaticResource Text2}"/></Trigger>
            <Trigger Property="IsChecked" Value="True">
              <Setter TargetName="box" Property="Background" Value="{StaticResource Accent}"/>
              <Setter TargetName="box" Property="BorderBrush" Value="{StaticResource Accent}"/>
              <Setter TargetName="tick" Property="Visibility" Value="Visible"/>
            </Trigger>
            <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.4"/></Trigger>
          </ControlTemplate.Triggers>
        </ControlTemplate>
      </Setter.Value></Setter>
    </Style>

    <Style x:Key="Thumb" TargetType="Thumb">
      <Setter Property="Template"><Setter.Value>
        <ControlTemplate TargetType="Thumb">
          <Border x:Name="t" CornerRadius="3" Background="{StaticResource Text3}" Opacity="0.5"/>
          <ControlTemplate.Triggers>
            <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="t" Property="Opacity" Value="0.85"/></Trigger>
          </ControlTemplate.Triggers>
        </ControlTemplate>
      </Setter.Value></Setter>
    </Style>
    <Style TargetType="ScrollBar">
      <Setter Property="Width" Value="12"/><Setter Property="MinWidth" Value="12"/>
      <Setter Property="Template"><Setter.Value>
        <ControlTemplate TargetType="ScrollBar">
          <Grid Background="Transparent">
            <Track x:Name="PART_Track" IsDirectionReversed="True" Margin="3,6">
              <Track.Thumb><Thumb Style="{StaticResource Thumb}"/></Track.Thumb>
            </Track>
          </Grid>
        </ControlTemplate>
      </Setter.Value></Setter>
      <Style.Triggers>
        <Trigger Property="Orientation" Value="Horizontal">
          <Setter Property="Width" Value="Auto"/><Setter Property="MinWidth" Value="0"/>
          <Setter Property="Height" Value="12"/><Setter Property="MinHeight" Value="12"/>
          <Setter Property="Template"><Setter.Value>
            <ControlTemplate TargetType="ScrollBar">
              <Grid Background="Transparent">
                <Track x:Name="PART_Track" Margin="6,3"><Track.Thumb><Thumb Style="{StaticResource Thumb}"/></Track.Thumb></Track>
              </Grid>
            </ControlTemplate>
          </Setter.Value></Setter>
        </Trigger>
      </Style.Triggers>
    </Style>
    <Style x:Key="CaptionAuto" TargetType="TextBlock" BasedOn="{StaticResource Caption}">
      <Style.Triggers><Trigger Property="Text" Value=""><Setter Property="Visibility" Value="Collapsed"/></Trigger></Style.Triggers>
    </Style>
    <DataTemplate x:Key="CheckRow">
      <Grid Margin="0,0,0,10">
        <Grid.ColumnDefinitions><ColumnDefinition Width="30"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
        <TextBlock Text="{Binding Glyph}" FontFamily="{StaticResource Icons}" FontSize="15" Foreground="{Binding Brush}" VerticalAlignment="Top" Margin="0,2,0,0"/>
        <StackPanel Grid.Column="1">
          <TextBlock Text="{Binding Title}" Style="{StaticResource Body}"/>
          <TextBlock Text="{Binding Detail}" Style="{StaticResource CaptionAuto}" Margin="0,2,0,0"/>
        </StackPanel>
      </Grid>
    </DataTemplate>
    <DataTemplate x:Key="TaskRow">
      <Grid Margin="0,0,0,8">
        <Grid.ColumnDefinitions><ColumnDefinition Width="30"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
        <Ellipse Width="8" Height="8" Fill="{Binding Brush}" HorizontalAlignment="Left" VerticalAlignment="Top" Margin="2,7,0,0"/>
        <StackPanel Grid.Column="1" VerticalAlignment="Center">
          <TextBlock Text="{Binding Title}" Style="{StaticResource Body}"/>
          <TextBlock Text="{Binding Detail}" Style="{StaticResource CaptionAuto}" Margin="0,2,0,0"/>
        </StackPanel>
        <Button Grid.Column="2" Style="{StaticResource Subtle}" Content="[[overview.tasks.show]]" VerticalAlignment="Center" Margin="12,0,0,0"/>
      </Grid>
    </DataTemplate>
    <DataTemplate x:Key="AppRow">
      <Border BorderBrush="{StaticResource StrokeSoft}" BorderThickness="0,1,0,0" Padding="0,9">
        <Grid>
          <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/><ColumnDefinition Width="104"/></Grid.ColumnDefinitions>
          <StackPanel VerticalAlignment="Center">
            <TextBlock Text="{Binding Title}" Style="{StaticResource Body}"/>
            <TextBlock Text="{Binding Detail}" Style="{StaticResource CaptionAuto}" Margin="0,2,0,0"/>
          </StackPanel>
          <TextBlock Grid.Column="1" Text="{Binding Value}" FontWeight="SemiBold" Foreground="{StaticResource Text}" VerticalAlignment="Center" Margin="16,0,0,0"/>
          <Button Grid.Column="2" Style="{StaticResource Subtle}" Content="[[perf.close]]" ToolTip="[[perf.close.tip]]"
                  Visibility="{Binding CloseVisibility}" HorizontalAlignment="Right" VerticalAlignment="Center"/>
        </Grid>
      </Border>
    </DataTemplate>
    <Style x:Key="Page" TargetType="ScrollViewer">
      <Setter Property="VerticalScrollBarVisibility" Value="Auto"/><Setter Property="Padding" Value="36,28,24,16"/>
    </Style>
    <Style x:Key="Bar" TargetType="ProgressBar">
      <Setter Property="Height" Value="6"/><Setter Property="Maximum" Value="100"/>
      <Setter Property="Background" Value="{StaticResource StrokeSoft}"/><Setter Property="BorderThickness" Value="0"/>
      <Setter Property="Template"><Setter.Value>
        <ControlTemplate TargetType="ProgressBar">
          <Grid>
            <Border x:Name="PART_Track" CornerRadius="3" Background="{TemplateBinding Background}"/>
            <Border x:Name="PART_Indicator" CornerRadius="3" Background="{TemplateBinding Foreground}" HorizontalAlignment="Left"/>
          </Grid>
        </ControlTemplate>
      </Setter.Value></Setter>
    </Style>
  </Window.Resources>

  <Grid>
    <Grid.ColumnDefinitions><ColumnDefinition Width="248"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
    <Grid.RowDefinitions><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>

    <!-- ============ SIDEBAR ============ -->
    <Border Grid.Column="0" Grid.RowSpan="2" Background="{StaticResource Side}">
      <DockPanel>
        <StackPanel DockPanel.Dock="Top" Orientation="Horizontal" Margin="22,24,16,22">
          <Grid Width="32" Height="32">
            <Border CornerRadius="8" Background="{StaticResource Accent}">
              <TextBlock Text="&#xEA18;" FontFamily="{StaticResource Icons}" FontSize="17" Foreground="White"
                         HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <Image x:Name="LogoImage" RenderOptions.BitmapScalingMode="HighQuality"/>
          </Grid>
          <StackPanel Margin="12,0,0,0" VerticalAlignment="Center">
            <TextBlock Text="@AppName@" FontFamily="{StaticResource Display}" FontSize="17" FontWeight="SemiBold" Foreground="{StaticResource Text}"/>
            <TextBlock x:Name="TxtSideVersion" Text="" FontSize="11.5" Foreground="{StaticResource Text3}"/>
          </StackPanel>
        </StackPanel>
        <RadioButton x:Name="NavSettings" DockPanel.Dock="Bottom" Style="{StaticResource Nav}" Tag="&#xE713;" Content="[[nav.settings]]" Margin="8,1,8,14"/>
        <StackPanel>
          <RadioButton x:Name="NavOverview" Style="{StaticResource Nav}" Tag="&#xE80F;" Content="[[nav.overview]]" IsChecked="True"/>
          <RadioButton x:Name="NavCleanup"  Style="{StaticResource Nav}" Tag="&#xE74D;" Content="[[nav.cleanup]]"/>
          <RadioButton x:Name="NavHealth"   Style="{StaticResource Nav}" Tag="&#xEA18;" Content="[[nav.health]]"/>
          <RadioButton x:Name="NavDisks"    Style="{StaticResource Nav}" Tag="&#xEDA2;" Content="[[nav.disks]]"/>
          <RadioButton x:Name="NavNetwork"  Style="{StaticResource Nav}" Tag="&#xE839;" Content="[[nav.network]]"/>
          <RadioButton x:Name="NavPerformance" Style="{StaticResource Nav}" Tag="&#xE950;" Content="[[nav.performance]]"/>
          <RadioButton x:Name="NavActivity" Style="{StaticResource Nav}" Tag="&#xE81C;" Content="[[nav.activity]]"/>
        </StackPanel>
      </DockPanel>
    </Border>

    <!-- ============ PAGES ============ -->
    <Grid Grid.Column="1" Grid.Row="0">

      <!-- OVERVIEW -->
      <ScrollViewer x:Name="PageOverview" Style="{StaticResource Page}">
        <StackPanel MaxWidth="1000">
          <TextBlock Text="[[overview.title]]" Style="{StaticResource H1}" Margin="0,0,0,20"/>

          <Border Style="{StaticResource CardBox}" Padding="24">
            <Grid>
              <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
              <Border x:Name="HeroBadge" Width="56" Height="56" CornerRadius="28" Background="{StaticResource CardAlt}" VerticalAlignment="Center">
                <TextBlock x:Name="HeroIcon" Text="&#xE895;" FontFamily="{StaticResource Icons}" FontSize="26"
                           Foreground="{StaticResource Text2}" HorizontalAlignment="Center" VerticalAlignment="Center"/>
              </Border>
              <StackPanel Grid.Column="1" Margin="20,0,20,0" VerticalAlignment="Center">
                <TextBlock x:Name="HeroTitle" Text="[[overview.checking]]" FontFamily="{StaticResource Display}" FontSize="21"
                           FontWeight="SemiBold" Foreground="{StaticResource Text}" TextWrapping="Wrap"/>
                <TextBlock x:Name="HeroSub" Text="" Style="{StaticResource Sub}" Margin="0,4,0,0"/>
              </StackPanel>
              <StackPanel Grid.Column="2" Orientation="Horizontal" VerticalAlignment="Center">
                <Button x:Name="BtnDeep" Style="{StaticResource Secondary}" Content="[[overview.deep]]" Margin="0,0,8,0"
                        ToolTip="[[overview.deep.tip]]"/>
                <Button x:Name="BtnQuick" Style="{StaticResource Primary}" Content="[[overview.quick]]"
                        ToolTip="[[overview.quick.tip]]"/>
              </StackPanel>
            </Grid>
          </Border>

          <Grid Margin="0,0,-12,12">
            <Grid.ColumnDefinitions>
              <ColumnDefinition Width="*"/><ColumnDefinition Width="*"/><ColumnDefinition Width="*"/><ColumnDefinition Width="*"/>
            </Grid.ColumnDefinitions>
            <Button x:Name="TileClean" Grid.Column="0" Style="{StaticResource Tile}">
              <StackPanel>
                <StackPanel Orientation="Horizontal">
                  <TextBlock Text="&#xE74D;" Style="{StaticResource Icon}" FontSize="14"/>
                  <TextBlock Text="[[tile.clean]]" Style="{StaticResource Caption}" Margin="8,0,0,0" VerticalAlignment="Center"/>
                </StackPanel>
                <TextBlock x:Name="TileCleanValue" Text="..." FontFamily="{StaticResource Display}" FontSize="22" FontWeight="SemiBold" Foreground="{StaticResource Text}" Margin="0,10,0,2"/>
                <TextBlock x:Name="TileCleanSub" Text="" Style="{StaticResource Caption}"/>
              </StackPanel>
            </Button>
            <Button x:Name="TileDisks" Grid.Column="1" Style="{StaticResource Tile}">
              <StackPanel>
                <StackPanel Orientation="Horizontal">
                  <TextBlock Text="&#xEDA2;" Style="{StaticResource Icon}" FontSize="14"/>
                  <TextBlock Text="[[tile.disks]]" Style="{StaticResource Caption}" Margin="8,0,0,0" VerticalAlignment="Center"/>
                </StackPanel>
                <TextBlock x:Name="TileDisksValue" Text="..." FontFamily="{StaticResource Display}" FontSize="22" FontWeight="SemiBold" Foreground="{StaticResource Text}" Margin="0,10,0,2"/>
                <TextBlock x:Name="TileDisksSub" Text="" Style="{StaticResource Caption}"/>
              </StackPanel>
            </Button>
            <Button x:Name="TileProtect" Grid.Column="2" Style="{StaticResource Tile}">
              <StackPanel>
                <StackPanel Orientation="Horizontal">
                  <TextBlock Text="&#xEA18;" Style="{StaticResource Icon}" FontSize="14"/>
                  <TextBlock Text="[[tile.protection]]" Style="{StaticResource Caption}" Margin="8,0,0,0" VerticalAlignment="Center"/>
                </StackPanel>
                <TextBlock x:Name="TileProtectValue" Text="..." FontFamily="{StaticResource Display}" FontSize="22" FontWeight="SemiBold" Foreground="{StaticResource Text}" Margin="0,10,0,2"/>
                <TextBlock x:Name="TileProtectSub" Text="" Style="{StaticResource Caption}"/>
              </StackPanel>
            </Button>
            <Button x:Name="TileNet" Grid.Column="3" Style="{StaticResource Tile}">
              <StackPanel>
                <StackPanel Orientation="Horizontal">
                  <TextBlock Text="&#xE839;" Style="{StaticResource Icon}" FontSize="14"/>
                  <TextBlock Text="[[tile.network]]" Style="{StaticResource Caption}" Margin="8,0,0,0" VerticalAlignment="Center"/>
                </StackPanel>
                <TextBlock x:Name="TileNetValue" Text="..." FontFamily="{StaticResource Display}" FontSize="22" FontWeight="SemiBold" Foreground="{StaticResource Text}" Margin="0,10,0,2"/>
                <TextBlock x:Name="TileNetSub" Text="" Style="{StaticResource Caption}"/>
              </StackPanel>
            </Button>
          </Grid>

          <Border x:Name="CardAttention" Style="{StaticResource CardBox}" Visibility="Collapsed">
            <StackPanel>
              <TextBlock Text="[[overview.attention]]" Style="{StaticResource H2}" Margin="0,0,0,12"/>
              <ItemsControl x:Name="ListAttention">
                <ItemsControl.ItemTemplate>
                  <DataTemplate>
                    <Grid Margin="0,0,0,10">
                      <Grid.ColumnDefinitions><ColumnDefinition Width="30"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
                      <TextBlock Text="{Binding Glyph}" FontFamily="{StaticResource Icons}" FontSize="15" Foreground="{Binding Brush}" VerticalAlignment="Top" Margin="0,2,0,0"/>
                      <StackPanel Grid.Column="1">
                        <TextBlock Text="{Binding Title}" Style="{StaticResource Body}"/>
                        <TextBlock Text="{Binding Detail}" Style="{StaticResource Caption}" Margin="0,2,0,0"/>
                      </StackPanel>
                    </Grid>
                  </DataTemplate>
                </ItemsControl.ItemTemplate>
              </ItemsControl>
            </StackPanel>
          </Border>

          <Border x:Name="CardTasks" Style="{StaticResource CardBox}" Visibility="Collapsed">
            <StackPanel>
              <TextBlock Text="[[overview.tasks]]" Style="{StaticResource H2}" Margin="0,0,0,12"/>
              <ItemsControl x:Name="ListTasks" ItemTemplate="{StaticResource TaskRow}"/>
            </StackPanel>
          </Border>

          <Border Style="{StaticResource CardBox}" Padding="20,16">
            <StackPanel>
            <Grid>
              <Grid.ColumnDefinitions>
                <ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/><ColumnDefinition Width="Auto"/>
              </Grid.ColumnDefinitions>
              <TextBlock Text="&#xEC4A;" Style="{StaticResource Icon}" FontSize="18"/>
              <StackPanel Grid.Column="1" VerticalAlignment="Center" Margin="14,0,16,0">
                <TextBlock Text="[[speed.title]]" Style="{StaticResource Body}" FontWeight="SemiBold"/>
                <TextBlock x:Name="OvSpeedSub" Text="[[speed.never]]" Style="{StaticResource Caption}" Margin="0,2,0,0"/>
              </StackPanel>
              <StackPanel Grid.Column="2" Orientation="Horizontal" VerticalAlignment="Center" Margin="0,0,20,0">
                <StackPanel Orientation="Horizontal" Margin="0,0,18,0" ToolTip="[[speed.down]]">
                  <TextBlock Text="&#xE896;" Style="{StaticResource Icon}" FontSize="13" Margin="0,0,6,0"/>
                  <TextBlock x:Name="OvDown" Text="-" FontFamily="{StaticResource Display}" FontSize="17" FontWeight="SemiBold" Foreground="{StaticResource Text}" VerticalAlignment="Center"/>
                  <TextBlock Text="[[speed.mbps]]" Style="{StaticResource Caption}" VerticalAlignment="Center" Margin="4,2,0,0"/>
                </StackPanel>
                <StackPanel Orientation="Horizontal" Margin="0,0,18,0" ToolTip="[[speed.up]]">
                  <TextBlock Text="&#xE898;" Style="{StaticResource Icon}" FontSize="13" Margin="0,0,6,0"/>
                  <TextBlock x:Name="OvUp" Text="-" FontFamily="{StaticResource Display}" FontSize="17" FontWeight="SemiBold" Foreground="{StaticResource Text}" VerticalAlignment="Center"/>
                  <TextBlock Text="[[speed.mbps]]" Style="{StaticResource Caption}" VerticalAlignment="Center" Margin="4,2,0,0"/>
                </StackPanel>
                <StackPanel Orientation="Horizontal" Margin="0" ToolTip="[[speed.ping]]">
                  <TextBlock Text="&#xE916;" Style="{StaticResource Icon}" FontSize="13" Margin="0,0,6,0"/>
                  <TextBlock x:Name="OvPing" Text="-" FontFamily="{StaticResource Display}" FontSize="17" FontWeight="SemiBold" Foreground="{StaticResource Text}" VerticalAlignment="Center"/>
                  <TextBlock Text="[[speed.ms]]" Style="{StaticResource Caption}" VerticalAlignment="Center" Margin="4,2,0,0"/>
                </StackPanel>
              </StackPanel>
              <Button x:Name="BtnSpeedOverview" Grid.Column="3" Style="{StaticResource Secondary}" Content="[[speed.start]]" VerticalAlignment="Center"/>
            </Grid>
            <!-- network adapter health, one line -->
            <Border BorderBrush="{StaticResource StrokeSoft}" BorderThickness="0,1,0,0" Margin="0,14,0,0" Padding="0,12,0,0">
              <Grid>
                <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
                <TextBlock x:Name="OvAdapterIcon" Text="&#xE839;" Style="{StaticResource Icon}" FontSize="15"/>
                <TextBlock x:Name="OvAdapterLine" Grid.Column="1" Text="..." Style="{StaticResource Caption}" FontSize="12.5" VerticalAlignment="Center" Margin="17,0,16,0"/>
                <Button x:Name="BtnAdapterDetails" Grid.Column="2" Style="{StaticResource Subtle}" Content="[[perf.game.details]]" VerticalAlignment="Center"/>
              </Grid>
            </Border>
            </StackPanel>
          </Border>

          <Border Style="{StaticResource CardBox}" Padding="20,16">
            <Grid>
              <Grid.ColumnDefinitions>
                <ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/><ColumnDefinition Width="Auto"/>
              </Grid.ColumnDefinitions>
              <TextBlock x:Name="OvGameIcon" Text="&#xE7FC;" Style="{StaticResource Icon}" FontSize="18"/>
              <StackPanel Grid.Column="1" VerticalAlignment="Center" Margin="14,0,16,0">
                <TextBlock Text="[[perf.game.title]]" Style="{StaticResource Body}" FontWeight="SemiBold"/>
                <TextBlock x:Name="OvGameSub" Text="[[perf.game.ovsub]]" Style="{StaticResource Caption}" Margin="0,2,0,0"/>
              </StackPanel>
              <Button x:Name="BtnGameDetails" Grid.Column="2" Style="{StaticResource Subtle}" Content="[[perf.game.details]]"
                      Margin="0,0,8,0" VerticalAlignment="Center" Visibility="Collapsed"/>
              <Button x:Name="BtnGameOverview" Grid.Column="3" Style="{StaticResource Secondary}" Content="[[perf.game.start]]" VerticalAlignment="Center"/>
            </Grid>
          </Border>

          <Border Style="{StaticResource CardBox}">
            <Grid>
              <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="*"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
              <StackPanel Grid.Column="0" Margin="0,0,12,0">
                <TextBlock Text="[[sys.os]]" Style="{StaticResource Caption}"/>
                <TextBlock x:Name="TxtOs" Text="..." Style="{StaticResource Body}" Margin="0,4,0,0"/>
              </StackPanel>
              <StackPanel Grid.Column="1" Margin="0,0,12,0">
                <TextBlock Text="[[sys.memory]]" Style="{StaticResource Caption}"/>
                <TextBlock x:Name="TxtMem" Text="..." Style="{StaticResource Body}" Margin="0,4,0,0"/>
              </StackPanel>
              <StackPanel Grid.Column="2">
                <TextBlock Text="[[sys.uptime]]" Style="{StaticResource Caption}"/>
                <TextBlock x:Name="TxtUptime" Text="..." Style="{StaticResource Body}" Margin="0,4,0,0"/>
              </StackPanel>
            </Grid>
          </Border>
        </StackPanel>
      </ScrollViewer>

      <!-- CLEANUP -->
      <Grid x:Name="PageCleanup" Visibility="Collapsed" Margin="36,28,24,16">
        <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
        <StackPanel Grid.Row="0" Margin="0,0,0,18">
          <TextBlock Text="[[cleanup.title]]" Style="{StaticResource H1}"/>
          <TextBlock Text="[[cleanup.sub]]" Style="{StaticResource Sub}" Margin="0,6,0,0"/>
        </StackPanel>
        <ScrollViewer Grid.Row="1" VerticalScrollBarVisibility="Auto" Padding="0,0,12,0">
          <ItemsControl x:Name="ListCleanup">
            <ItemsControl.ItemTemplate>
              <DataTemplate>
                <Border Style="{StaticResource Row}">
                  <Grid>
                    <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
                    <CheckBox IsChecked="{Binding Selected, Mode=TwoWay, UpdateSourceTrigger=PropertyChanged}" VerticalAlignment="Center" Margin="0,0,16,0"/>
                    <StackPanel Grid.Column="1" VerticalAlignment="Center">
                      <TextBlock Text="{Binding Title}" Style="{StaticResource Body}"/>
                      <TextBlock Text="{Binding Description}" Style="{StaticResource Caption}" Margin="0,3,0,0"/>
                      <TextBlock Text="{Binding Warning}" Visibility="{Binding WarningVisibility}" FontSize="12"
                                 Foreground="{StaticResource Warn}" TextWrapping="Wrap" Margin="0,4,0,0"/>
                    </StackPanel>
                    <TextBlock Grid.Column="2" Text="{Binding SizeText}" FontWeight="SemiBold" Foreground="{StaticResource Text}"
                               VerticalAlignment="Center" Margin="16,0,0,0"/>
                  </Grid>
                </Border>
              </DataTemplate>
            </ItemsControl.ItemTemplate>
          </ItemsControl>
        </ScrollViewer>
        <Border Grid.Row="2" Style="{StaticResource CardBox}" Margin="0,10,12,0" Padding="20,14">
          <Grid>
            <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
            <StackPanel VerticalAlignment="Center">
              <TextBlock Text="[[cleanup.selected]]" Style="{StaticResource Caption}"/>
              <TextBlock x:Name="TxtCleanTotal" Text="..." FontFamily="{StaticResource Display}" FontSize="20" FontWeight="SemiBold" Foreground="{StaticResource Text}"/>
            </StackPanel>
            <StackPanel Grid.Column="1" Orientation="Horizontal" VerticalAlignment="Center">
              <Button x:Name="BtnRemeasure" Style="{StaticResource Subtle}" Content="[[cleanup.remeasure]]" Margin="0,0,10,0"/>
              <Button x:Name="BtnClean" Style="{StaticResource Primary}" Content="[[cleanup.clean]]"/>
            </StackPanel>
          </Grid>
        </Border>
      </Grid>

      <!-- HEALTH -->
      <ScrollViewer x:Name="PageHealth" Style="{StaticResource Page}" Visibility="Collapsed">
        <StackPanel MaxWidth="1000">
          <TextBlock Text="[[health.title]]" Style="{StaticResource H1}"/>
          <TextBlock Text="[[health.sub]]" Style="{StaticResource Sub}" Margin="0,6,0,20"/>
          <TextBlock Text="[[health.sec.check]]" Style="{StaticResource H2}" Margin="0,0,0,4"/>
          <TextBlock Text="[[health.sec.check.desc]]" Style="{StaticResource Caption}" Margin="0,0,0,10"/>
          <Border Style="{StaticResource Row}">
            <Grid>
              <Grid.ColumnDefinitions><ColumnDefinition Width="36"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
              <TextBlock Text="&#xE9D2;" Style="{StaticResource Icon}" VerticalAlignment="Top" Margin="0,2,0,0"/>
              <StackPanel Grid.Column="1" Margin="0,0,16,0">
                <TextBlock Text="[[health.check]]" Style="{StaticResource Body}"/>
                <TextBlock Text="[[health.check.desc]]" Style="{StaticResource Caption}" Margin="0,3,0,0"/>
                <TextBlock Text="DISM /Online /Cleanup-Image /CheckHealth" Style="{StaticResource Cmd}"/>
                <Grid Margin="0,8,0,0">
                  <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
                  <Ellipse x:Name="HistDotCheckHealth" Width="7" Height="7" Fill="{StaticResource Text3}" VerticalAlignment="Top" Margin="0,5,8,0"/>
                  <TextBlock x:Name="HistCheckHealth" Grid.Column="1" Text="" FontSize="12" Foreground="{StaticResource Text2}" TextWrapping="Wrap"/>
                </Grid>
                <TextBlock x:Name="TxtCheckState" Text="" Style="{StaticResource State}"/>
              </StackPanel>
              <StackPanel Grid.Column="2" Orientation="Horizontal" VerticalAlignment="Top">
                <Button x:Name="BtnCheck" Style="{StaticResource Secondary}" Content="[[action.run]]"/>
              </StackPanel>
            </Grid>
          </Border>
          <Border Style="{StaticResource Row}">
            <Grid>
              <Grid.ColumnDefinitions><ColumnDefinition Width="36"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
              <TextBlock Text="&#xE721;" Style="{StaticResource Icon}" VerticalAlignment="Top" Margin="0,2,0,0"/>
              <StackPanel Grid.Column="1" Margin="0,0,16,0">
                <TextBlock Text="[[health.scan]]" Style="{StaticResource Body}"/>
                <TextBlock Text="[[health.scan.desc]]" Style="{StaticResource Caption}" Margin="0,3,0,0"/>
                <TextBlock Text="DISM /Online /Cleanup-Image /ScanHealth" Style="{StaticResource Cmd}"/>
                <Grid Margin="0,8,0,0">
                  <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
                  <Ellipse x:Name="HistDotScanHealth" Width="7" Height="7" Fill="{StaticResource Text3}" VerticalAlignment="Top" Margin="0,5,8,0"/>
                  <TextBlock x:Name="HistScanHealth" Grid.Column="1" Text="" FontSize="12" Foreground="{StaticResource Text2}" TextWrapping="Wrap"/>
                </Grid>
                <TextBlock x:Name="TxtScanState" Text="" Style="{StaticResource State}"/>
              </StackPanel>
              <StackPanel Grid.Column="2" Orientation="Horizontal" VerticalAlignment="Top">
                <Button x:Name="BtnScan" Style="{StaticResource Secondary}" Content="[[action.scan]]"/>
              </StackPanel>
            </Grid>
          </Border>
          <Border Style="{StaticResource Row}">
            <Grid>
              <Grid.ColumnDefinitions><ColumnDefinition Width="36"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
              <TextBlock Text="&#xE930;" Style="{StaticResource Icon}" VerticalAlignment="Top" Margin="0,2,0,0"/>
              <StackPanel Grid.Column="1" Margin="0,0,16,0">
                <TextBlock Text="[[health.verify]]" Style="{StaticResource Body}"/>
                <TextBlock Text="[[health.verify.desc]]" Style="{StaticResource Caption}" Margin="0,3,0,0"/>
                <TextBlock Text="sfc /verifyonly" Style="{StaticResource Cmd}"/>
                <Grid Margin="0,8,0,0">
                  <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
                  <Ellipse x:Name="HistDotSfcVerify" Width="7" Height="7" Fill="{StaticResource Text3}" VerticalAlignment="Top" Margin="0,5,8,0"/>
                  <TextBlock x:Name="HistSfcVerify" Grid.Column="1" Text="" FontSize="12" Foreground="{StaticResource Text2}" TextWrapping="Wrap"/>
                </Grid>
                <TextBlock x:Name="TxtVerifyState" Text="" Style="{StaticResource State}"/>
              </StackPanel>
              <StackPanel Grid.Column="2" Orientation="Horizontal" VerticalAlignment="Top">
                <Button x:Name="BtnVerify" Style="{StaticResource Secondary}" Content="[[action.run]]"/>
              </StackPanel>
            </Grid>
          </Border>
          <Border Style="{StaticResource Row}">
            <Grid>
              <Grid.ColumnDefinitions><ColumnDefinition Width="36"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
              <TextBlock Text="&#xE9D9;" Style="{StaticResource Icon}" VerticalAlignment="Top" Margin="0,2,0,0"/>
              <StackPanel Grid.Column="1" Margin="0,0,16,0">
                <TextBlock Text="[[health.wmi]]" Style="{StaticResource Body}"/>
                <TextBlock Text="[[health.wmi.desc]]" Style="{StaticResource Caption}" Margin="0,3,0,0"/>
                <TextBlock Text="winmgmt /verifyrepository" Style="{StaticResource Cmd}"/>
                <Grid Margin="0,8,0,0">
                  <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
                  <Ellipse x:Name="HistDotWmiVerify" Width="7" Height="7" Fill="{StaticResource Text3}" VerticalAlignment="Top" Margin="0,5,8,0"/>
                  <TextBlock x:Name="HistWmiVerify" Grid.Column="1" Text="" FontSize="12" Foreground="{StaticResource Text2}" TextWrapping="Wrap"/>
                </Grid>
                <TextBlock x:Name="TxtWmiState" Text="" Style="{StaticResource State}"/>
              </StackPanel>
              <StackPanel Grid.Column="2" Orientation="Horizontal" VerticalAlignment="Top">
                <Button x:Name="BtnWmi" Style="{StaticResource Secondary}" Content="[[action.check]]"/>
              </StackPanel>
            </Grid>
          </Border>
          <Border Style="{StaticResource Row}">
            <Grid>
              <Grid.ColumnDefinitions><ColumnDefinition Width="36"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
              <TextBlock Text="&#xECAA;" Style="{StaticResource Icon}" VerticalAlignment="Top" Margin="0,2,0,0"/>
              <StackPanel Grid.Column="1" Margin="0,0,16,0">
                <TextBlock Text="[[health.apps]]" Style="{StaticResource Body}"/>
                <TextBlock Text="[[health.apps.desc]]" Style="{StaticResource Caption}" Margin="0,3,0,0"/>
                <TextBlock Text="winget upgrade" Style="{StaticResource Cmd}"/>
                <Grid Margin="0,8,0,0">
                  <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
                  <Ellipse x:Name="HistDotApps" Width="7" Height="7" Fill="{StaticResource Text3}" VerticalAlignment="Top" Margin="0,5,8,0"/>
                  <TextBlock x:Name="HistApps" Grid.Column="1" Text="" FontSize="12" Foreground="{StaticResource Text2}" TextWrapping="Wrap"/>
                </Grid>
                <TextBlock x:Name="TxtAppsState" Text="" Style="{StaticResource State}"/>
              </StackPanel>
              <StackPanel Grid.Column="2" Orientation="Horizontal" VerticalAlignment="Top">
                <Button x:Name="BtnApps" Style="{StaticResource Secondary}" Content="[[action.check]]"/>
              </StackPanel>
            </Grid>
          </Border>
          <TextBlock Text="[[health.sec.repair]]" Style="{StaticResource H2}" Margin="0,22,0,4"/>
          <TextBlock Text="[[health.sec.repair.desc]]" Style="{StaticResource Caption}" Margin="0,0,0,10"/>
          <Border Style="{StaticResource Row}">
            <Grid>
              <Grid.ColumnDefinitions><ColumnDefinition Width="36"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
              <TextBlock Text="&#xE90F;" Style="{StaticResource Icon}" VerticalAlignment="Top" Margin="0,2,0,0"/>
              <StackPanel Grid.Column="1" Margin="0,0,16,0">
                <TextBlock Text="[[health.repair]]" Style="{StaticResource Body}"/>
                <TextBlock Text="[[health.repair.desc]]" Style="{StaticResource Caption}" Margin="0,3,0,0"/>
                <TextBlock Text="DISM /Online /Cleanup-Image /RestoreHealth" Style="{StaticResource Cmd}"/>
                <Grid Margin="0,8,0,0">
                  <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
                  <Ellipse x:Name="HistDotRestoreHealth" Width="7" Height="7" Fill="{StaticResource Text3}" VerticalAlignment="Top" Margin="0,5,8,0"/>
                  <TextBlock x:Name="HistRestoreHealth" Grid.Column="1" Text="" FontSize="12" Foreground="{StaticResource Text2}" TextWrapping="Wrap"/>
                </Grid>
                <TextBlock x:Name="TxtRepairState" Text="" Style="{StaticResource State}"/>
              </StackPanel>
              <StackPanel Grid.Column="2" Orientation="Horizontal" VerticalAlignment="Top">
                <Button x:Name="BtnRepair" Style="{StaticResource Secondary}" Content="[[action.repair]]"/>
              </StackPanel>
            </Grid>
          </Border>
          <Border Style="{StaticResource Row}">
            <Grid>
              <Grid.ColumnDefinitions><ColumnDefinition Width="36"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
              <TextBlock Text="&#xE8B7;" Style="{StaticResource Icon}" VerticalAlignment="Top" Margin="0,2,0,0"/>
              <StackPanel Grid.Column="1" Margin="0,0,16,0">
                <TextBlock Text="[[health.sfc]]" Style="{StaticResource Body}"/>
                <TextBlock Text="[[health.sfc.desc]]" Style="{StaticResource Caption}" Margin="0,3,0,0"/>
                <TextBlock Text="sfc /scannow" Style="{StaticResource Cmd}"/>
                <Grid Margin="0,8,0,0">
                  <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
                  <Ellipse x:Name="HistDotSfcScan" Width="7" Height="7" Fill="{StaticResource Text3}" VerticalAlignment="Top" Margin="0,5,8,0"/>
                  <TextBlock x:Name="HistSfcScan" Grid.Column="1" Text="" FontSize="12" Foreground="{StaticResource Text2}" TextWrapping="Wrap"/>
                </Grid>
                <TextBlock x:Name="TxtSfcState" Text="" Style="{StaticResource State}"/>
              </StackPanel>
              <StackPanel Grid.Column="2" Orientation="Horizontal" VerticalAlignment="Top">
                <Button x:Name="BtnSfc" Style="{StaticResource Secondary}" Content="[[action.repair]]"/>
              </StackPanel>
            </Grid>
          </Border>
          <Border Style="{StaticResource Row}">
            <Grid>
              <Grid.ColumnDefinitions><ColumnDefinition Width="36"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
              <TextBlock Text="&#xE8A5;" Style="{StaticResource Icon}" VerticalAlignment="Top" Margin="0,2,0,0"/>
              <StackPanel Grid.Column="1" Margin="0,0,16,0">
                <TextBlock Text="[[health.scanfile]]" Style="{StaticResource Body}"/>
                <TextBlock Text="[[health.scanfile.desc]]" Style="{StaticResource Caption}" Margin="0,3,0,0"/>
                <TextBlock Text="sfc /scanfile=&lt;file&gt;" Style="{StaticResource Cmd}"/>
                <Grid Margin="0,12,0,0">
                  <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
                  <TextBox x:Name="TxtScanPath" Style="{StaticResource Input}" Text="C:\Windows\System32\"/>
                  <Button x:Name="BtnBrowse" Grid.Column="1" Style="{StaticResource Subtle}" Content="[[action.browse]]" Margin="8,0,0,0"/>
                </Grid>
                <Grid Margin="0,8,0,0">
                  <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
                  <Ellipse x:Name="HistDotScanFile" Width="7" Height="7" Fill="{StaticResource Text3}" VerticalAlignment="Top" Margin="0,5,8,0"/>
                  <TextBlock x:Name="HistScanFile" Grid.Column="1" Text="" FontSize="12" Foreground="{StaticResource Text2}" TextWrapping="Wrap"/>
                </Grid>
                <TextBlock x:Name="TxtScanFileState" Text="" Style="{StaticResource State}"/>
              </StackPanel>
              <StackPanel Grid.Column="2" Orientation="Horizontal" VerticalAlignment="Top">
                <Button x:Name="BtnScanFile" Style="{StaticResource Secondary}" Content="[[action.scan]]"/>
              </StackPanel>
            </Grid>
          </Border>
          <Border Style="{StaticResource Row}">
            <Grid>
              <Grid.ColumnDefinitions><ColumnDefinition Width="36"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
              <TextBlock Text="&#xE90F;" Style="{StaticResource Icon}" VerticalAlignment="Top" Margin="0,2,0,0"/>
              <StackPanel Grid.Column="1" Margin="0,0,16,0">
                <TextBlock Text="[[health.wmifix]]" Style="{StaticResource Body}"/>
                <TextBlock Text="[[health.wmifix.desc]]" Style="{StaticResource Caption}" Margin="0,3,0,0"/>
                <TextBlock Text="winmgmt /salvagerepository" Style="{StaticResource Cmd}"/>
                <Grid Margin="0,8,0,0">
                  <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
                  <Ellipse x:Name="HistDotWmiSalvage" Width="7" Height="7" Fill="{StaticResource Text3}" VerticalAlignment="Top" Margin="0,5,8,0"/>
                  <TextBlock x:Name="HistWmiSalvage" Grid.Column="1" Text="" FontSize="12" Foreground="{StaticResource Text2}" TextWrapping="Wrap"/>
                </Grid>
                <TextBlock x:Name="TxtWmiFixState" Text="" Style="{StaticResource State}"/>
              </StackPanel>
              <StackPanel Grid.Column="2" Orientation="Horizontal" VerticalAlignment="Top">
                <Button x:Name="BtnWmiFix" Style="{StaticResource Secondary}" Content="[[action.repair]]"/>
              </StackPanel>
            </Grid>
          </Border>
          <TextBlock Text="[[health.sec.updates]]" Style="{StaticResource H2}" Margin="0,22,0,4"/>
          <TextBlock Text="[[health.sec.updates.desc]]" Style="{StaticResource Caption}" Margin="0,0,0,10"/>
          <Border Style="{StaticResource Row}">
            <Grid>
              <Grid.ColumnDefinitions><ColumnDefinition Width="36"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
              <TextBlock Text="&#xE896;" Style="{StaticResource Icon}" VerticalAlignment="Top" Margin="0,2,0,0"/>
              <StackPanel Grid.Column="1" Margin="0,0,16,0">
                <TextBlock Text="[[health.comp]]" Style="{StaticResource Body}"/>
                <TextBlock Text="[[health.comp.desc]]" Style="{StaticResource Caption}" Margin="0,3,0,0"/>
                <TextBlock Text="DISM /Online /Cleanup-Image /StartComponentCleanup" Style="{StaticResource Cmd}"/>
                <Grid Margin="0,8,0,0">
                  <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
                  <Ellipse x:Name="HistDotComponentCleanup" Width="7" Height="7" Fill="{StaticResource Text3}" VerticalAlignment="Top" Margin="0,5,8,0"/>
                  <TextBlock x:Name="HistComponentCleanup" Grid.Column="1" Text="" FontSize="12" Foreground="{StaticResource Text2}" TextWrapping="Wrap"/>
                </Grid>
                <TextBlock x:Name="TxtCompState" Text="" Style="{StaticResource State}"/>
              </StackPanel>
              <StackPanel Grid.Column="2" Orientation="Horizontal" VerticalAlignment="Top">
                <Button x:Name="BtnAnalyze" Style="{StaticResource Subtle}" Content="[[action.analyze]]" Margin="0,0,8,0"/>
                <Button x:Name="BtnComp" Style="{StaticResource Secondary}" Content="[[action.clean]]"/>
              </StackPanel>
            </Grid>
          </Border>
          <TextBlock Text="[[health.sec.boot]]" Style="{StaticResource H2}" Margin="0,22,0,4"/>
          <TextBlock Text="[[health.sec.boot.desc]]" Style="{StaticResource Caption}" Margin="0,0,0,10"/>
          <Border Style="{StaticResource Row}">
            <Grid>
              <Grid.ColumnDefinitions><ColumnDefinition Width="36"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
              <TextBlock Text="&#xE7E8;" Style="{StaticResource Icon}" VerticalAlignment="Top" Margin="0,2,0,0"/>
              <StackPanel Grid.Column="1" Margin="0,0,16,0">
                <TextBlock Text="[[health.boot]]" Style="{StaticResource Body}"/>
                <TextBlock x:Name="TxtBootInfo" Text="" Style="{StaticResource Caption}" Margin="0,3,0,0"/>
                <TextBox x:Name="TxtBootCmds" Style="{StaticResource Input}" IsReadOnly="True" AcceptsReturn="True" Margin="0,12,0,0"/>
                <TextBlock Text="[[health.boot.note]]" Style="{StaticResource Caption}" Margin="0,8,0,0"/>
              </StackPanel>
              <StackPanel Grid.Column="2" VerticalAlignment="Top">
                <Button x:Name="BtnRecovery" Style="{StaticResource Secondary}" Content="[[health.boot.restart]]"/>
              </StackPanel>
            </Grid>
          </Border>
        </StackPanel>
      </ScrollViewer>

      <!-- DISKS -->
      <ScrollViewer x:Name="PageDisks" Style="{StaticResource Page}" Visibility="Collapsed">
        <StackPanel MaxWidth="1000">
          <TextBlock Text="[[disks.title]]" Style="{StaticResource H1}"/>
          <TextBlock Text="[[disks.sub]]" Style="{StaticResource Sub}" Margin="0,6,0,20"/>

          <ItemsControl x:Name="ListVolumes">
            <ItemsControl.ItemTemplate>
              <DataTemplate>
                <Border Style="{StaticResource Row}">
                  <StackPanel>
                    <Grid Margin="0,0,0,10">
                      <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
                      <TextBlock Text="{Binding Title}" Style="{StaticResource Body}" FontWeight="SemiBold" VerticalAlignment="Center"/>
                      <Border Grid.Column="1" CornerRadius="4" Background="{StaticResource CardAlt}" BorderBrush="{StaticResource Stroke}"
                              BorderThickness="1" Padding="7,1" Margin="10,0,0,0" HorizontalAlignment="Left" VerticalAlignment="Center">
                        <TextBlock Text="{Binding Media}" FontSize="11" Foreground="{StaticResource Text2}"/>
                      </Border>
                      <TextBlock Grid.Column="2" Text="{Binding Detail}" Style="{StaticResource Caption}" VerticalAlignment="Center"/>
                    </Grid>
                    <ProgressBar Style="{StaticResource Bar}" Value="{Binding Used}" Foreground="{Binding BarBrush}"/>
                    <TextBlock Text="{Binding DiskLine}" Style="{StaticResource Caption}" Margin="0,8,0,0"/>
                  </StackPanel>
                </Border>
              </DataTemplate>
            </ItemsControl.ItemTemplate>
          </ItemsControl>

          <TextBlock Text="[[disks.maintenance]]" Style="{StaticResource H2}" Margin="0,22,0,10"/>
          <Border Style="{StaticResource Row}">
            <Grid>
              <Grid.ColumnDefinitions><ColumnDefinition Width="36"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
              <TextBlock Text="&#xE9F9;" Style="{StaticResource Icon}" VerticalAlignment="Top" Margin="0,2,0,0"/>
              <StackPanel Grid.Column="1" Margin="0,0,16,0">
                <TextBlock Text="[[disks.fs]]" Style="{StaticResource Body}"/>
                <TextBlock Text="[[disks.fs.desc]]" Style="{StaticResource Caption}" Margin="0,3,0,0"/>
                <Grid Margin="0,8,0,0">
                  <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
                  <Ellipse x:Name="HistDotVolumeScan" Width="7" Height="7" Fill="{StaticResource Text3}" VerticalAlignment="Top" Margin="0,5,8,0"/>
                  <TextBlock x:Name="HistVolumeScan" Grid.Column="1" Text="" FontSize="12" Foreground="{StaticResource Text2}" TextWrapping="Wrap"/>
                </Grid>
                <TextBlock x:Name="TxtFsState" Text="" Style="{StaticResource State}"/>
              </StackPanel>
              <StackPanel Grid.Column="2" Orientation="Horizontal" VerticalAlignment="Center">
                <Button x:Name="BtnFsFix" Style="{StaticResource Subtle}" Content="[[disks.fs.fix]]" Margin="0,0,8,0" Visibility="Collapsed"/>
                <Button x:Name="BtnFsScan" Style="{StaticResource Secondary}" Content="[[action.scan]]"/>
              </StackPanel>
            </Grid>
          </Border>
          <Border Style="{StaticResource Row}">
            <Grid>
              <Grid.ColumnDefinitions><ColumnDefinition Width="36"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
              <TextBlock Text="&#xE945;" Style="{StaticResource Icon}" VerticalAlignment="Top" Margin="0,2,0,0"/>
              <StackPanel Grid.Column="1" Margin="0,0,16,0">
                <TextBlock Text="[[disks.opt]]" Style="{StaticResource Body}"/>
                <TextBlock Text="[[disks.opt.desc]]" Style="{StaticResource Caption}" Margin="0,3,0,0"/>
                <Grid Margin="0,8,0,0">
                  <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
                  <Ellipse x:Name="HistDotOptimize" Width="7" Height="7" Fill="{StaticResource Text3}" VerticalAlignment="Top" Margin="0,5,8,0"/>
                  <TextBlock x:Name="HistOptimize" Grid.Column="1" Text="" FontSize="12" Foreground="{StaticResource Text2}" TextWrapping="Wrap"/>
                </Grid>
                <TextBlock x:Name="TxtOptState" Text="" Style="{StaticResource State}"/>
                <CheckBox x:Name="ChkDefrag" Content="[[disks.opt.hdd]]" Margin="0,12,0,0" FontSize="13"/>
              </StackPanel>
              <Button x:Name="BtnOptimize" Grid.Column="2" Style="{StaticResource Secondary}" Content="[[action.optimize]]" VerticalAlignment="Top"/>
            </Grid>
          </Border>
          <Border Style="{StaticResource Row}">
            <Grid>
              <Grid.ColumnDefinitions><ColumnDefinition Width="36"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
              <TextBlock Text="&#xEDA2;" Style="{StaticResource Icon}" VerticalAlignment="Top" Margin="0,2,0,0"/>
              <StackPanel Grid.Column="1" Margin="0,0,16,0">
                <TextBlock Text="[[disks.chk]]" Style="{StaticResource Body}"/>
                <TextBlock Text="[[disks.chk.desc]]" Style="{StaticResource Caption}" Margin="0,3,0,0"/>
                <TextBlock Text="[[disks.chk.drive]]" Style="{StaticResource Caption}" Margin="0,14,0,8"/>
                <WrapPanel x:Name="DrivePanel"/>
                <TextBlock Text="[[disks.chk.mode]]" Style="{StaticResource Caption}" Margin="0,6,0,4"/>
                <RadioButton x:Name="ChkModeF"   Style="{StaticResource Choice}" GroupName="chkmode" Content="[[disks.chk.f]]" IsChecked="True"/>
                <RadioButton x:Name="ChkModeR"   Style="{StaticResource Choice}" GroupName="chkmode" Content="[[disks.chk.r]]"/>
                <RadioButton x:Name="ChkModeFrx" Style="{StaticResource Choice}" GroupName="chkmode" Content="[[disks.chk.frx]]"/>
                <TextBlock x:Name="TxtChkCmd" Text="" Style="{StaticResource Cmd}" FontSize="12.5" Foreground="{StaticResource Text2}"/>
                <Grid Margin="0,8,0,0">
                  <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
                  <Ellipse x:Name="HistDotChkdsk" Width="7" Height="7" Fill="{StaticResource Text3}" VerticalAlignment="Top" Margin="0,5,8,0"/>
                  <TextBlock x:Name="HistChkdsk" Grid.Column="1" Text="" FontSize="12" Foreground="{StaticResource Text2}" TextWrapping="Wrap"/>
                </Grid>
                <TextBlock x:Name="TxtChkState" Text="" Style="{StaticResource State}"/>
              </StackPanel>
              <StackPanel Grid.Column="2" Orientation="Horizontal" VerticalAlignment="Top">
                <Button x:Name="BtnChkdsk" Style="{StaticResource Secondary}" Content="[[action.run]]"/>
              </StackPanel>
            </Grid>
          </Border>
        </StackPanel>
      </ScrollViewer>

      <!-- NETWORK -->
      <ScrollViewer x:Name="PageNetwork" Style="{StaticResource Page}" Visibility="Collapsed">
        <StackPanel MaxWidth="1000">
          <TextBlock Text="[[net.title]]" Style="{StaticResource H1}"/>
          <TextBlock Text="[[net.sub]]" Style="{StaticResource Sub}" Margin="0,6,0,20"/>
          <Border Style="{StaticResource CardBox}" Padding="24">
            <Grid>
              <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
              <Border x:Name="NetBadge" Width="48" Height="48" CornerRadius="24" Background="{StaticResource CardAlt}">
                <TextBlock x:Name="NetIcon" Text="&#xE839;" FontFamily="{StaticResource Icons}" FontSize="20" Foreground="{StaticResource Text2}"
                           HorizontalAlignment="Center" VerticalAlignment="Center"/>
              </Border>
              <StackPanel Grid.Column="1" Margin="18,0,16,0" VerticalAlignment="Center">
                <TextBlock x:Name="TxtNetMain" Text="..." FontFamily="{StaticResource Display}" FontSize="18" FontWeight="SemiBold" Foreground="{StaticResource Text}"/>
                <TextBlock x:Name="TxtNetSub" Text="" Style="{StaticResource Sub}" Margin="0,3,0,0"/>
              </StackPanel>
              <Button x:Name="BtnNetCheck" Grid.Column="2" Style="{StaticResource Secondary}" Content="[[action.recheck]]" VerticalAlignment="Center"/>
            </Grid>
          </Border>
          <Border x:Name="CardAdapter" Style="{StaticResource CardBox}" Padding="24">
            <StackPanel>
              <Grid>
                <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
                <StackPanel Margin="0,0,16,0">
                  <TextBlock Text="[[net.health.title]]" Style="{StaticResource H2}"/>
                  <TextBlock Text="[[net.health.desc]]" Style="{StaticResource Caption}" Margin="0,4,0,0"/>
                </StackPanel>
                <Button x:Name="BtnAdapterCheck" Grid.Column="1" Style="{StaticResource Secondary}" Content="[[action.recheck]]" VerticalAlignment="Top"/>
              </Grid>
              <Grid Margin="0,20,0,16">
                <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="*"/><ColumnDefinition Width="*"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
                <StackPanel Grid.Column="0">
                  <TextBlock Text="[[net.health.rx]]" Style="{StaticResource Caption}"/>
                  <TextBlock x:Name="AdpRx" Text="-" FontFamily="{StaticResource Display}" FontSize="20" FontWeight="SemiBold" Foreground="{StaticResource Text}" Margin="0,6,0,2"/>
                  <TextBlock x:Name="AdpRxSub" Text="" Style="{StaticResource Caption}"/>
                </StackPanel>
                <StackPanel Grid.Column="1">
                  <TextBlock Text="[[net.health.tx]]" Style="{StaticResource Caption}"/>
                  <TextBlock x:Name="AdpTx" Text="-" FontFamily="{StaticResource Display}" FontSize="20" FontWeight="SemiBold" Foreground="{StaticResource Text}" Margin="0,6,0,2"/>
                  <TextBlock x:Name="AdpTxSub" Text="" Style="{StaticResource Caption}"/>
                </StackPanel>
                <StackPanel Grid.Column="2">
                  <TextBlock Text="[[net.health.err]]" Style="{StaticResource Caption}"/>
                  <TextBlock x:Name="AdpErr" Text="-" FontFamily="{StaticResource Display}" FontSize="20" FontWeight="SemiBold" Foreground="{StaticResource Text}" Margin="0,6,0,2"/>
                  <TextBlock x:Name="AdpErrSub" Text="" Style="{StaticResource Caption}"/>
                </StackPanel>
                <StackPanel Grid.Column="3">
                  <TextBlock Text="[[net.health.disc]]" Style="{StaticResource Caption}"/>
                  <TextBlock x:Name="AdpDisc" Text="-" FontFamily="{StaticResource Display}" FontSize="20" FontWeight="SemiBold" Foreground="{StaticResource Text}" Margin="0,6,0,2"/>
                  <TextBlock x:Name="AdpDiscSub" Text="" Style="{StaticResource Caption}"/>
                </StackPanel>
              </Grid>
              <ItemsControl x:Name="ListAdapterChecks" ItemTemplate="{StaticResource CheckRow}"/>
              <TextBlock x:Name="TxtAdapterInfo" Text="" Style="{StaticResource CaptionAuto}" Margin="0,6,0,0"/>
            </StackPanel>
          </Border>
          <Border x:Name="CardNetDiag" Style="{StaticResource CardBox}" Padding="24">
            <StackPanel>
              <Grid>
                <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
                <StackPanel Margin="0,0,16,0">
                  <TextBlock Text="[[net.diag.title]]" Style="{StaticResource H2}"/>
                  <TextBlock Text="[[net.diag.desc]]" Style="{StaticResource Caption}" Margin="0,4,0,0"/>
                </StackPanel>
                <Button x:Name="BtnNetDiag" Grid.Column="1" Style="{StaticResource Primary}" Content="[[action.check]]" VerticalAlignment="Top"/>
              </Grid>
              <ItemsControl x:Name="ListNetDiag" ItemTemplate="{StaticResource CheckRow}" Margin="0,18,0,0"/>
              <Grid Margin="0,4,0,0">
                <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
                <Ellipse x:Name="HistDotNetDiag" Width="7" Height="7" Fill="{StaticResource Text3}" VerticalAlignment="Top" Margin="0,5,8,0"/>
                <TextBlock x:Name="HistNetDiag" Grid.Column="1" Text="" FontSize="12" Foreground="{StaticResource Text2}" TextWrapping="Wrap"/>
              </Grid>
            </StackPanel>
          </Border>
          <Border Style="{StaticResource CardBox}" Padding="24">
            <StackPanel>
              <Grid>
                <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
                <StackPanel Margin="0,0,16,0">
                  <TextBlock Text="[[speed.title]]" Style="{StaticResource H2}"/>
                  <TextBlock Text="[[speed.desc]]" Style="{StaticResource Caption}" Margin="0,4,0,0"/>
                </StackPanel>
                <Button x:Name="BtnSpeed" Grid.Column="1" Style="{StaticResource Primary}" Content="[[speed.start]]" VerticalAlignment="Top"/>
              </Grid>
              <Grid Margin="0,20,0,0">
                <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="*"/><ColumnDefinition Width="*"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
                <StackPanel Grid.Column="0">
                  <TextBlock Text="[[speed.down]]" Style="{StaticResource Caption}"/>
                  <StackPanel Orientation="Horizontal" Margin="0,6,0,0">
                    <TextBlock x:Name="SpdDown" Text="-" FontFamily="{StaticResource Display}" FontSize="26" FontWeight="SemiBold" Foreground="{StaticResource Text}"/>
                    <TextBlock Text="[[speed.mbps]]" Style="{StaticResource Caption}" VerticalAlignment="Bottom" Margin="6,0,0,5"/>
                  </StackPanel>
                </StackPanel>
                <StackPanel Grid.Column="1">
                  <TextBlock Text="[[speed.up]]" Style="{StaticResource Caption}"/>
                  <StackPanel Orientation="Horizontal" Margin="0,6,0,0">
                    <TextBlock x:Name="SpdUp" Text="-" FontFamily="{StaticResource Display}" FontSize="26" FontWeight="SemiBold" Foreground="{StaticResource Text}"/>
                    <TextBlock Text="[[speed.mbps]]" Style="{StaticResource Caption}" VerticalAlignment="Bottom" Margin="6,0,0,5"/>
                  </StackPanel>
                </StackPanel>
                <StackPanel Grid.Column="2">
                  <TextBlock Text="[[speed.ping]]" Style="{StaticResource Caption}"/>
                  <StackPanel Orientation="Horizontal" Margin="0,6,0,0">
                    <TextBlock x:Name="SpdPing" Text="-" FontFamily="{StaticResource Display}" FontSize="26" FontWeight="SemiBold" Foreground="{StaticResource Text}"/>
                    <TextBlock Text="[[speed.ms]]" Style="{StaticResource Caption}" VerticalAlignment="Bottom" Margin="6,0,0,5"/>
                  </StackPanel>
                </StackPanel>
                <StackPanel Grid.Column="3">
                  <TextBlock Text="[[speed.jitter]]" Style="{StaticResource Caption}"/>
                  <StackPanel Orientation="Horizontal" Margin="0,6,0,0">
                    <TextBlock x:Name="SpdJitter" Text="-" FontFamily="{StaticResource Display}" FontSize="26" FontWeight="SemiBold" Foreground="{StaticResource Text}"/>
                    <TextBlock Text="[[speed.ms]]" Style="{StaticResource Caption}" VerticalAlignment="Bottom" Margin="6,0,0,5"/>
                  </StackPanel>
                </StackPanel>
              </Grid>
              <TextBlock x:Name="TxtSpeedInfo" Text="" Style="{StaticResource Caption}" Margin="0,14,0,0"/>
              <Grid Margin="0,8,0,0">
                <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
                <Ellipse x:Name="HistDotSpeedTest" Width="7" Height="7" Fill="{StaticResource Text3}" VerticalAlignment="Top" Margin="0,5,8,0"/>
                <TextBlock x:Name="HistSpeedTest" Grid.Column="1" Text="" FontSize="12" Foreground="{StaticResource Text2}" TextWrapping="Wrap"/>
              </Grid>
            </StackPanel>
          </Border>
          <Border Style="{StaticResource Row}">
            <Grid>
              <Grid.ColumnDefinitions><ColumnDefinition Width="36"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
              <TextBlock Text="&#xE774;" Style="{StaticResource Icon}" VerticalAlignment="Top" Margin="0,2,0,0"/>
              <StackPanel Grid.Column="1" Margin="0,0,16,0">
                <TextBlock Text="[[net.dns]]" Style="{StaticResource Body}"/>
                <TextBlock Text="[[net.dns.desc]]" Style="{StaticResource Caption}" Margin="0,3,0,0"/>
                <Grid Margin="0,8,0,0">
                  <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
                  <Ellipse x:Name="HistDotDns" Width="7" Height="7" Fill="{StaticResource Text3}" VerticalAlignment="Top" Margin="0,5,8,0"/>
                  <TextBlock x:Name="HistDns" Grid.Column="1" Text="" FontSize="12" Foreground="{StaticResource Text2}" TextWrapping="Wrap"/>
                </Grid>
              </StackPanel>
              <Button x:Name="BtnDns" Grid.Column="2" Style="{StaticResource Secondary}" Content="[[action.clear]]" VerticalAlignment="Center"/>
            </Grid>
          </Border>
          <Border Style="{StaticResource Row}">
            <Grid>
              <Grid.ColumnDefinitions><ColumnDefinition Width="36"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
              <TextBlock Text="&#xE72C;" Style="{StaticResource Icon}" VerticalAlignment="Top" Margin="0,2,0,0"/>
              <StackPanel Grid.Column="1" Margin="0,0,16,0">
                <TextBlock Text="[[net.adapter]]" Style="{StaticResource Body}"/>
                <TextBlock Text="[[net.adapter.desc]]" Style="{StaticResource Caption}" Margin="0,3,0,0"/>
                <Grid Margin="0,8,0,0">
                  <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
                  <Ellipse x:Name="HistDotAdapter" Width="7" Height="7" Fill="{StaticResource Text3}" VerticalAlignment="Top" Margin="0,5,8,0"/>
                  <TextBlock x:Name="HistAdapter" Grid.Column="1" Text="" FontSize="12" Foreground="{StaticResource Text2}" TextWrapping="Wrap"/>
                </Grid>
              </StackPanel>
              <Button x:Name="BtnAdapter" Grid.Column="2" Style="{StaticResource Secondary}" Content="[[action.restart]]" VerticalAlignment="Center"/>
            </Grid>
          </Border>
          <TextBlock Text="[[net.advanced]]" Style="{StaticResource H2}" Margin="0,22,0,4"/>
          <TextBlock Text="[[net.advanced.desc]]" Style="{StaticResource Caption}" Margin="0,0,0,10"/>
          <Border Style="{StaticResource Row}">
            <Grid>
              <Grid.ColumnDefinitions><ColumnDefinition Width="36"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
              <TextBlock Text="&#xE968;" Style="{StaticResource Icon}" Foreground="{StaticResource Warn}" VerticalAlignment="Top" Margin="0,2,0,0"/>
              <StackPanel Grid.Column="1" Margin="0,0,16,0">
                <TextBlock Text="[[net.winsock]]" Style="{StaticResource Body}"/>
                <TextBlock Text="[[net.winsock.desc]]" Style="{StaticResource Caption}" Margin="0,3,0,0"/>
                <TextBlock Text="netsh winsock reset" Style="{StaticResource Cmd}"/>
                <Grid Margin="0,8,0,0">
                  <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
                  <Ellipse x:Name="HistDotWinsock" Width="7" Height="7" Fill="{StaticResource Text3}" VerticalAlignment="Top" Margin="0,5,8,0"/>
                  <TextBlock x:Name="HistWinsock" Grid.Column="1" Text="" FontSize="12" Foreground="{StaticResource Text2}" TextWrapping="Wrap"/>
                </Grid>
                <TextBlock x:Name="TxtWinsockState" Text="" Style="{StaticResource State}"/>
              </StackPanel>
              <StackPanel Grid.Column="2" Orientation="Horizontal" VerticalAlignment="Top">
                <Button x:Name="BtnWinsock" Style="{StaticResource Secondary}" Content="[[action.reset]]"/>
              </StackPanel>
            </Grid>
          </Border>
          <Border Style="{StaticResource Row}">
            <Grid>
              <Grid.ColumnDefinitions><ColumnDefinition Width="36"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
              <TextBlock Text="&#xE839;" Style="{StaticResource Icon}" Foreground="{StaticResource Warn}" VerticalAlignment="Top" Margin="0,2,0,0"/>
              <StackPanel Grid.Column="1" Margin="0,0,16,0">
                <TextBlock Text="[[net.ipreset]]" Style="{StaticResource Body}"/>
                <TextBlock Text="[[net.ipreset.desc]]" Style="{StaticResource Caption}" Margin="0,3,0,0"/>
                <TextBlock Text="netsh int ip reset" Style="{StaticResource Cmd}"/>
                <Grid Margin="0,8,0,0">
                  <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
                  <Ellipse x:Name="HistDotIpReset" Width="7" Height="7" Fill="{StaticResource Text3}" VerticalAlignment="Top" Margin="0,5,8,0"/>
                  <TextBlock x:Name="HistIpReset" Grid.Column="1" Text="" FontSize="12" Foreground="{StaticResource Text2}" TextWrapping="Wrap"/>
                </Grid>
                <TextBlock x:Name="TxtIpState" Text="" Style="{StaticResource State}"/>
              </StackPanel>
              <StackPanel Grid.Column="2" Orientation="Horizontal" VerticalAlignment="Top">
                <Button x:Name="BtnIpReset" Style="{StaticResource Secondary}" Content="[[action.reset]]"/>
              </StackPanel>
            </Grid>
          </Border>
        </StackPanel>
      </ScrollViewer>

      <!-- PERFORMANCE -->
      <ScrollViewer x:Name="PagePerformance" Style="{StaticResource Page}" Visibility="Collapsed">
        <StackPanel MaxWidth="1000">
          <TextBlock Text="[[perf.title]]" Style="{StaticResource H1}"/>
          <TextBlock Text="[[perf.sub]]" Style="{StaticResource Sub}" Margin="0,6,0,20"/>

          <TextBlock Text="[[perf.mem.title]]" Style="{StaticResource H2}" Margin="0,0,0,4"/>
          <TextBlock Text="[[perf.mem.desc]]" Style="{StaticResource Caption}" Margin="0,0,0,10"/>
          <Border Style="{StaticResource CardBox}" Padding="24">
            <StackPanel>
              <Grid>
                <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
                <Border x:Name="MemBadge" Width="48" Height="48" CornerRadius="24" Background="{StaticResource CardAlt}">
                  <TextBlock x:Name="MemIcon" Text="&#xE964;" FontFamily="{StaticResource Icons}" FontSize="20" Foreground="{StaticResource Text2}"
                             HorizontalAlignment="Center" VerticalAlignment="Center"/>
                </Border>
                <StackPanel Grid.Column="1" Margin="18,0,16,0" VerticalAlignment="Center">
                  <TextBlock x:Name="TxtMemMain" Text="..." FontFamily="{StaticResource Display}" FontSize="18" FontWeight="SemiBold" Foreground="{StaticResource Text}" TextWrapping="Wrap"/>
                  <TextBlock x:Name="TxtMemSub" Text="" Style="{StaticResource Sub}" Margin="0,3,0,0"/>
                </StackPanel>
                <Button x:Name="BtnMemCheck" Grid.Column="2" Style="{StaticResource Secondary}" Content="[[action.recheck]]" VerticalAlignment="Center"/>
              </Grid>
              <Grid Margin="0,22,0,0">
                <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="*"/><ColumnDefinition Width="*"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
                <StackPanel Grid.Column="0" Margin="0,0,12,0" Background="Transparent" ToolTip="[[perf.mem.avail.tip]]">
                  <TextBlock Text="[[perf.mem.avail]]" Style="{StaticResource Caption}"/>
                  <TextBlock x:Name="MemAvail" Text="-" FontFamily="{StaticResource Display}" FontSize="22" FontWeight="SemiBold" Foreground="{StaticResource Text}" Margin="0,6,0,2"/>
                  <TextBlock x:Name="MemAvailSub" Text="" Style="{StaticResource Caption}"/>
                </StackPanel>
                <StackPanel Grid.Column="1" Margin="0,0,12,0" Background="Transparent" ToolTip="[[perf.mem.commit.tip]]">
                  <TextBlock Text="[[perf.mem.commit]]" Style="{StaticResource Caption}"/>
                  <TextBlock x:Name="MemCommit" Text="-" FontFamily="{StaticResource Display}" FontSize="22" FontWeight="SemiBold" Foreground="{StaticResource Text}" Margin="0,6,0,2"/>
                  <TextBlock x:Name="MemCommitSub" Text="" Style="{StaticResource Caption}"/>
                </StackPanel>
                <StackPanel Grid.Column="2" Margin="0,0,12,0" Background="Transparent" ToolTip="[[perf.mem.cache.tip]]">
                  <TextBlock Text="[[perf.mem.cache]]" Style="{StaticResource Caption}"/>
                  <TextBlock x:Name="MemCache" Text="-" FontFamily="{StaticResource Display}" FontSize="22" FontWeight="SemiBold" Foreground="{StaticResource Text}" Margin="0,6,0,2"/>
                  <TextBlock Text="[[perf.mem.cache.sub]]" Style="{StaticResource Caption}"/>
                </StackPanel>
                <StackPanel Grid.Column="3" Background="Transparent" ToolTip="[[perf.mem.driver.tip]]">
                  <TextBlock Text="[[perf.mem.driver]]" Style="{StaticResource Caption}"/>
                  <TextBlock x:Name="MemDriver" Text="-" FontFamily="{StaticResource Display}" FontSize="22" FontWeight="SemiBold" Foreground="{StaticResource Text}" Margin="0,6,0,2"/>
                  <TextBlock Text="[[perf.mem.driver.sub]]" Style="{StaticResource Caption}"/>
                </StackPanel>
              </Grid>
              <TextBlock x:Name="TxtMemModules" Text="" Style="{StaticResource CaptionAuto}" Margin="0,16,0,0"/>
              <TextBlock Text="[[perf.mem.top]]" Style="{StaticResource H2}" FontSize="14" Margin="0,22,0,6"/>
              <ItemsControl x:Name="ListMemTop" ItemTemplate="{StaticResource AppRow}"/>
              <Border BorderBrush="{StaticResource StrokeSoft}" BorderThickness="0,1,0,0" Padding="0,14,0,0">
                <Grid>
                  <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
                  <TextBlock Text="[[perf.mem.diag]]" Style="{StaticResource Caption}" VerticalAlignment="Center" Margin="0,0,16,0"/>
                  <Button x:Name="BtnMemDiag" Grid.Column="1" Style="{StaticResource Subtle}" Content="[[perf.mem.diag.open]]" VerticalAlignment="Center"/>
                </Grid>
              </Border>
            </StackPanel>
          </Border>

          <TextBlock Text="[[perf.game.title]]" Style="{StaticResource H2}" Margin="0,22,0,4"/>
          <TextBlock Text="[[perf.game.desc]]" Style="{StaticResource Caption}" Margin="0,0,0,10"/>
          <Border Style="{StaticResource CardBox}" Padding="24">
            <StackPanel>
              <Grid>
                <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
                <Border x:Name="GameBadge" Width="48" Height="48" CornerRadius="24" Background="{StaticResource CardAlt}">
                  <TextBlock x:Name="GameIcon" Text="&#xE7FC;" FontFamily="{StaticResource Icons}" FontSize="20" Foreground="{StaticResource Text2}"
                             HorizontalAlignment="Center" VerticalAlignment="Center"/>
                </Border>
                <StackPanel Grid.Column="1" Margin="18,0,16,0" VerticalAlignment="Center">
                  <TextBlock x:Name="TxtGameMain" Text="[[perf.game.never]]" FontFamily="{StaticResource Display}" FontSize="18" FontWeight="SemiBold" Foreground="{StaticResource Text}" TextWrapping="Wrap"/>
                  <TextBlock x:Name="TxtGameSub" Text="[[perf.game.hint]]" Style="{StaticResource Sub}" Margin="0,3,0,0"/>
                </StackPanel>
                <Button x:Name="BtnGameCheck" Grid.Column="2" Style="{StaticResource Primary}" Content="[[perf.game.start]]" VerticalAlignment="Center"/>
              </Grid>
              <ItemsControl x:Name="ListGameChecks" ItemTemplate="{StaticResource CheckRow}" Margin="0,20,0,0"/>
              <StackPanel x:Name="GameAppsPanel" Visibility="Collapsed" Margin="0,8,0,0">
                <TextBlock Text="[[perf.game.busy]]" Style="{StaticResource H2}" FontSize="14" Margin="0,0,0,6"/>
                <ItemsControl x:Name="ListGameApps" ItemTemplate="{StaticResource AppRow}"/>
              </StackPanel>
              <Grid Margin="0,12,0,0">
                <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
                <Ellipse x:Name="HistDotGameCheck" Width="7" Height="7" Fill="{StaticResource Text3}" VerticalAlignment="Top" Margin="0,5,8,0"/>
                <TextBlock x:Name="HistGameCheck" Grid.Column="1" Text="" FontSize="12" Foreground="{StaticResource Text2}" TextWrapping="Wrap"/>
              </Grid>
              <Border BorderBrush="{StaticResource StrokeSoft}" BorderThickness="0,1,0,0" Padding="0,14,0,0" Margin="0,14,0,0">
                <Grid>
                  <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
                  <TextBlock Text="[[perf.game.note]]" Style="{StaticResource Caption}" VerticalAlignment="Center" Margin="0,0,16,0"/>
                  <Button x:Name="BtnGameSettings" Grid.Column="1" Style="{StaticResource Subtle}" Content="[[perf.game.settings]]" VerticalAlignment="Center"/>
                </Grid>
              </Border>
            </StackPanel>
          </Border>
        </StackPanel>
      </ScrollViewer>

      <!-- ACTIVITY -->
      <Grid x:Name="PageActivity" Visibility="Collapsed" Margin="36,28,24,16">
        <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/></Grid.RowDefinitions>
        <Grid Margin="0,0,12,18">
          <StackPanel>
            <TextBlock Text="[[activity.title]]" Style="{StaticResource H1}"/>
            <TextBlock Text="[[activity.sub]]" Style="{StaticResource Sub}" Margin="0,6,0,0"/>
          </StackPanel>
          <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" VerticalAlignment="Bottom">
            <Button x:Name="BtnClearLog" Style="{StaticResource Subtle}" Content="[[activity.clear]]" Margin="0,0,8,0"/>
            <Button x:Name="BtnSaveLog" Style="{StaticResource Secondary}" Content="[[activity.save]]"/>
          </StackPanel>
        </Grid>
        <Border Grid.Row="1" Background="{StaticResource Card}" BorderBrush="{StaticResource Stroke}" BorderThickness="1" CornerRadius="8" Margin="0,0,12,0">
          <ScrollViewer x:Name="LogScroll" VerticalScrollBarVisibility="Auto" Padding="6">
            <ItemsControl x:Name="ListLog">
              <ItemsControl.ItemTemplate>
                <DataTemplate>
                  <Grid Margin="12,7">
                    <Grid.ColumnDefinitions><ColumnDefinition Width="70"/><ColumnDefinition Width="28"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
                    <TextBlock Text="{Binding Time}" FontFamily="Cascadia Mono, Consolas" FontSize="12" Foreground="{StaticResource Text3}" VerticalAlignment="Top" Margin="0,1,0,0"/>
                    <TextBlock Grid.Column="1" Text="{Binding Glyph}" FontFamily="{StaticResource Icons}" FontSize="13" Foreground="{Binding Brush}" VerticalAlignment="Top" Margin="0,2,0,0"/>
                    <TextBlock Grid.Column="2" Text="{Binding Text}" Style="{StaticResource Body}" FontSize="13"/>
                  </Grid>
                </DataTemplate>
              </ItemsControl.ItemTemplate>
            </ItemsControl>
          </ScrollViewer>
        </Border>
      </Grid>

      <!-- SETTINGS -->
      <ScrollViewer x:Name="PageSettings" Style="{StaticResource Page}" Visibility="Collapsed">
        <StackPanel MaxWidth="1000">
          <TextBlock Text="[[settings.title]]" Style="{StaticResource H1}" Margin="0,0,0,20"/>
          <Border Style="{StaticResource CardBox}">
            <StackPanel>
              <TextBlock Text="[[settings.language]]" Style="{StaticResource H2}"/>
              <TextBlock Text="[[settings.language.desc]]" Style="{StaticResource Caption}" Margin="0,4,0,12"/>
              <StackPanel x:Name="LangPanel"/>
            </StackPanel>
          </Border>
          <Border Style="{StaticResource CardBox}">
            <StackPanel>
              <TextBlock Text="[[settings.theme]]" Style="{StaticResource H2}"/>
              <TextBlock Text="[[settings.theme.desc]]" Style="{StaticResource Caption}" Margin="0,4,0,12"/>
              <RadioButton x:Name="ThemeSystem" Style="{StaticResource Choice}" GroupName="theme" Content="[[settings.theme.system]]"/>
              <RadioButton x:Name="ThemeLight"  Style="{StaticResource Choice}" GroupName="theme" Content="[[settings.theme.light]]"/>
              <RadioButton x:Name="ThemeDark"   Style="{StaticResource Choice}" GroupName="theme" Content="[[settings.theme.dark]]"/>
            </StackPanel>
          </Border>
          <Border Style="{StaticResource CardBox}">
            <StackPanel>
              <TextBlock Text="[[settings.about]]" Style="{StaticResource H2}"/>
              <TextBlock x:Name="TxtAbout" Text="" Style="{StaticResource Sub}" Margin="0,8,0,0"/>
              <TextBlock Text="[[settings.about.desc]]" Style="{StaticResource Caption}" Margin="0,8,0,0"/>
              <TextBlock x:Name="TxtProject" Text="" FontSize="13" Foreground="{StaticResource Accent}" Margin="0,10,0,0" Cursor="Hand"/>
            </StackPanel>
          </Border>
        </StackPanel>
      </ScrollViewer>
    </Grid>

    <!-- ============ STATUS BAR + LIVE OUTPUT ============ -->
    <Border Grid.Column="1" Grid.Row="1" Background="{StaticResource Bg}" BorderBrush="{StaticResource StrokeSoft}" BorderThickness="0,1,0,0" Padding="36,10,36,12">
      <StackPanel>
        <Border x:Name="LivePanel" Visibility="Collapsed" Background="{StaticResource Log}" BorderBrush="{StaticResource Stroke}"
                BorderThickness="1" CornerRadius="8" Padding="16,12,16,12" Margin="0,4,0,10">
          <StackPanel>
            <Grid>
              <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
              <TextBlock Text="&#xE756;" FontFamily="{StaticResource Icons}" FontSize="13" Foreground="{StaticResource Accent}" VerticalAlignment="Center" Margin="0,0,10,0"/>
              <TextBlock x:Name="LiveCmd" Grid.Column="1" Text="" FontFamily="Cascadia Mono, Consolas" FontSize="12.5" FontWeight="SemiBold"
                         Foreground="{StaticResource Text}" TextTrimming="CharacterEllipsis" VerticalAlignment="Center"/>
              <TextBlock x:Name="LiveTime" Grid.Column="2" Text="00:00" FontFamily="Cascadia Mono, Consolas" FontSize="12"
                         Foreground="{StaticResource Text3}" VerticalAlignment="Center" Margin="12,0,0,0"/>
            </Grid>
            <Grid x:Name="LiveBarRow" Margin="0,12,0,2" Visibility="Collapsed">
              <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
              <ProgressBar x:Name="LiveBar" Style="{StaticResource Bar}" Foreground="{StaticResource Accent}" VerticalAlignment="Center"/>
              <TextBlock x:Name="LivePct" Grid.Column="1" Text="" FontSize="12.5" FontWeight="SemiBold" Foreground="{StaticResource Text}"
                         MinWidth="48" TextAlignment="Right" Margin="12,0,0,0"/>
            </Grid>
            <TextBlock x:Name="LiveLines" Text="" FontFamily="Cascadia Mono, Consolas" FontSize="11.5" Foreground="{StaticResource Text2}"
                       TextWrapping="NoWrap" TextTrimming="CharacterEllipsis" LineHeight="18" Margin="26,10,0,0"/>
            <TextBlock x:Name="LiveRaw" Text="" FontFamily="Cascadia Mono, Consolas" FontSize="11.5" Foreground="{StaticResource Text3}"
                       TextTrimming="CharacterEllipsis" Margin="26,2,0,0"/>
          </StackPanel>
        </Border>
        <Grid>
          <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
          <TextBlock x:Name="StatusIcon" Text="&#xE73E;" FontFamily="{StaticResource Icons}" FontSize="13" Foreground="{StaticResource Good}" VerticalAlignment="Center" Margin="0,0,10,0"/>
          <StackPanel Grid.Column="1" VerticalAlignment="Center">
            <TextBlock x:Name="StatusText" Text="[[status.ready]]" FontSize="12.5" Foreground="{StaticResource Text2}" TextTrimming="CharacterEllipsis"/>
            <ProgressBar x:Name="StatusBar" IsIndeterminate="True" Height="2" Margin="0,6,0,0" Visibility="Collapsed"
                         Foreground="{StaticResource Accent}" Background="Transparent" BorderThickness="0"/>
          </StackPanel>
          <Button x:Name="BtnLiveToggle" Grid.Column="2" Style="{StaticResource Subtle}" Content="[[live.hide]]" Visibility="Collapsed" Margin="12,0,0,0"/>
          <Button x:Name="BtnStop" Grid.Column="3" Style="{StaticResource Subtle}" Content="[[status.stop]]" Visibility="Collapsed" Margin="4,0,0,0"/>
        </Grid>
      </StackPanel>
    </Border>

    <!-- ============ DIALOG ============ -->
    <Grid x:Name="Dialog" Grid.ColumnSpan="2" Grid.RowSpan="2" Background="{StaticResource Scrim}" Visibility="Collapsed"
          KeyboardNavigation.TabNavigation="Cycle" KeyboardNavigation.ControlTabNavigation="Cycle" KeyboardNavigation.DirectionalNavigation="Cycle">
      <Border Background="{StaticResource Card}" BorderBrush="{StaticResource Stroke}" BorderThickness="1" CornerRadius="10"
              Width="460" HorizontalAlignment="Center" VerticalAlignment="Center">
        <StackPanel>
          <StackPanel Margin="26,24,26,22">
            <TextBlock x:Name="DlgTitle" Text="" Style="{StaticResource H2}" FontSize="19"/>
            <TextBlock x:Name="DlgText" Text="" Style="{StaticResource Sub}" FontSize="13.5" Margin="0,12,0,0"/>
          </StackPanel>
          <Border Background="{StaticResource CardAlt}" CornerRadius="0,0,10,10" BorderBrush="{StaticResource StrokeSoft}" BorderThickness="0,1,0,0" Padding="22,18">
            <Grid>
              <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="10"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
              <Button x:Name="DlgOk" Grid.Column="0" Style="{StaticResource Primary}" Content="OK"/>
              <Button x:Name="DlgCancel" Grid.Column="2" Style="{StaticResource Secondary}" Content="Cancel"/>
            </Grid>
          </Border>
        </StackPanel>
      </Border>
    </Grid>
  </Grid>
</Window>
'@

# =============================================================================
#  Background work (runspace + queue pumped by a DispatcherTimer)
# =============================================================================
$script:Shared = [hashtable]::Synchronized(@{
    Queue = [System.Collections.Queue]::Synchronized((New-Object System.Collections.Queue))
    Busy = $false; Done = $false; Result = $null
})
$script:LiveHidden = $false; $script:LiveStart = $null; $script:LiveBuffer = $null; $script:LiveTitle = ''
$script:Job = $null; $script:JobHandle = $null; $script:OnDone = $null; $script:OnDoneHistory = ''; $script:Stopped = $false; $script:History = $null
$script:DriveButtons = @(); $script:SelectedDrive = $null; $script:RestartRecovery = $false

$script:ActionButtons = @('BtnQuick','BtnDeep','BtnClean','BtnRemeasure','BtnCheck','BtnScan','BtnRepair','BtnSfc',
                          'BtnApps','BtnAnalyze','BtnComp','BtnFsScan','BtnFsFix','BtnOptimize','BtnNetCheck','BtnDns',
                          'BtnAdapter','ThemeSystem','ThemeLight','ThemeDark','BtnVerify','BtnWmi','BtnWmiFix','BtnBrowse',
                          'BtnScanFile','BtnChkdsk','BtnWinsock','BtnIpReset','BtnRecovery','BtnSpeed','BtnSpeedOverview','ChkModeF','ChkModeR','ChkModeFrx','TxtScanPath',
                          'BtnMemCheck','BtnGameCheck','ListMemTop','ListGameApps','BtnGameOverview','BtnAdapterCheck','BtnNetDiag')

function Get-Brush([string]$Key) { $script:Win.FindResource($Key) }

function Set-Busy([bool]$Busy, [string]$Text) {
    foreach ($n in $script:ActionButtons) { if ($script:Ui[$n]) { $script:Ui[$n].IsEnabled = -not $Busy } }
    foreach ($rb in $script:LangButtons) { $rb.IsEnabled = -not $Busy }
    foreach ($rb in $script:DriveButtons) { $rb.IsEnabled = -not $Busy }
    $script:Ui.StatusBar.Visibility = if ($Busy) { 'Visible' } else { 'Collapsed' }
    $script:Ui.BtnStop.Visibility   = if ($Busy) { 'Visible' } else { 'Collapsed' }
    $script:Ui.BtnLiveToggle.Visibility = if ($Busy) { 'Visible' } else { 'Collapsed' }
    if (-not $Busy) { $script:Ui.LivePanel.Visibility = 'Collapsed'; $script:LiveStart = $null }
    $script:Ui.StatusIcon.Text       = if ($Busy) { [string][char]0xE895 } else { [string][char]0xE73E }
    $script:Ui.StatusIcon.Foreground = if ($Busy) { Get-Brush 'Accent' } else { Get-Brush 'Good' }
    if ($Text) { $script:Ui.StatusText.Text = $Text }
}

function Add-Log([string]$Text, [string]$Kind = 'info') {
    $map = @{
        ok    = @([char]0xE73E, 'Good'); warn = @([char]0xE7BA, 'Warn'); error = @([char]0xEA39, 'Bad')
        step  = @([char]0xE76C, 'Accent'); info = @([char]0xE946, 'Text3')
    }
    $m = $map[$Kind]; if (-not $m) { $m = $map['info'] }
    $script:LogItems.Add([pscustomobject]@{
        Time = (Get-Date).ToString('HH:mm:ss'); Glyph = [string]$m[0]; Brush = (Get-Brush $m[1]); Text = $Text; Kind = $Kind
    })
    $script:LogStore.Add([pscustomobject]@{ Time = (Get-Date).ToString('HH:mm:ss'); Kind = $Kind; Text = $Text })
    if ($script:Ui.LogScroll) { $script:Ui.LogScroll.ScrollToEnd() }
}

# --- Live output panel -----------------------------------------------------
function Start-LiveSection([string]$Title) {
    $script:LiveTitle = $Title
    $script:LiveBuffer = New-Object System.Collections.Generic.List[string]
    $script:LiveStart = Get-Date
    $script:Ui.LiveCmd.Text = $Title
    $script:Ui.LiveLines.Text = ''
    $script:Ui.LiveRaw.Text = ''
    $script:Ui.LivePct.Text = ''
    $script:Ui.LiveBar.Value = 0
    $script:Ui.LiveBarRow.Visibility = 'Collapsed'
    $script:Ui.LiveTime.Text = '00:00'
    if (-not $script:LiveHidden) { $script:Ui.LivePanel.Visibility = 'Visible' }
}

function Add-LiveLine([string]$Line) {
    # $null check, not -not: an EMPTY list is falsy in PowerShell and would never fill up
    if ($null -eq $script:LiveBuffer -or -not $Line) { return }
    $script:LiveBuffer.Add($Line.Trim())
    while ($script:LiveBuffer.Count -gt 5) { $script:LiveBuffer.RemoveAt(0) }
    $script:Ui.LiveLines.Text = ($script:LiveBuffer -join "`n")
}

function Set-LivePercent([double]$Percent, [string]$Raw) {
    $script:Ui.LiveBarRow.Visibility = 'Visible'
    $script:Ui.LiveBar.Value = $Percent
    $script:Ui.LivePct.Text = T 'live.percent' ([math]::Round($Percent))
    if ($Raw) { $script:Ui.LiveRaw.Text = $Raw }
    $script:Ui.StatusText.Text = "$($script:LiveTitle)   $($script:Ui.LivePct.Text)"
}

function Receive-Message($m) {
    if ($m.Kind -eq 'proc') { $script:ActiveProc = $(if ($m.Pid) { $m } else { $null }); return }
    if ($m.Kind -eq 'live') {
        if ($null -ne $m.Percent) { Set-LivePercent ([double]$m.Percent) $m.Text }
        elseif ($m.Text) { Add-LiveLine $m.Text }
        return
    }
    Add-Log $m.Text $m.Kind
    switch ($m.Kind) {
        'step'  { Start-LiveSection ($m.Text -replace '^>\s*', ''); $script:Ui.StatusText.Text = $m.Text }
        'info'  { Add-LiveLine $m.Text }
        default { Add-LiveLine $m.Text; $script:Ui.StatusText.Text = $m.Text }
    }
}

function Invoke-Background {
    param([Parameter(Mandatory)][scriptblock]$Work, [string]$Title, [scriptblock]$Done, [hashtable]$Params = @{}, [string]$History = '')
    if ($script:Shared.Busy) { return }
    $script:Shared.Busy = $true; $script:Shared.Done = $false; $script:Shared.Result = $null
    $script:OnDone = $Done
    $script:OnDoneHistory = $History
    Set-Busy $true $Title
    if ($Title) { Add-Log $Title 'step'; Start-LiveSection $Title }

    $rs = [runspacefactory]::CreateRunspace()
    $rs.ApartmentState = 'MTA'; $rs.ThreadOptions = 'ReuseThread'; $rs.Open()
    $rs.SessionStateProxy.SetVariable('Shared', $script:Shared)
    $rs.SessionStateProxy.SetVariable('CorePath', $script:CorePath)
    $rs.SessionStateProxy.SetVariable('LangDir', $script:LangDir)
    $rs.SessionStateProxy.SetVariable('LangCode', $script:Settings.Language)
    $rs.SessionStateProxy.SetVariable('Params', $Params)

    $wrapper = {
        param($Body)
        try {
            Import-Module $CorePath -Force -DisableNameChecking -ErrorAction Stop
            Initialize-Language -Directory $LangDir -Code $LangCode
            $Notify = { param($m) $Shared.Queue.Enqueue($m) }
            $Shared.Result = & ([scriptblock]::Create($Body)) $Notify $Params
        } catch {
            $Shared.Queue.Enqueue([pscustomobject]@{ Text = "$($_.Exception.Message)"; Kind = 'error'; Time = Get-Date })
        } finally { $Shared.Done = $true }
    }
    $ps = [powershell]::Create(); $ps.Runspace = $rs
    [void]$ps.AddScript($wrapper).AddArgument($Work.ToString())
    $script:Job = $ps; $script:JobHandle = $ps.BeginInvoke()
}

function Invoke-Pump {
    if ($script:LiveStart -and $script:Ui.LivePanel.Visibility -eq 'Visible') {
        $e = (Get-Date) - $script:LiveStart
        $script:Ui.LiveTime.Text = if ($e.TotalHours -ge 1) { $e.ToString('h\:mm\:ss') } else { $e.ToString('mm\:ss') }
    }
    while ($script:Shared.Queue.Count -gt 0) {
        $m = $script:Shared.Queue.Dequeue()
        if ($m) { Receive-Message $m }
    }
    if ($script:Shared.Busy -and $script:Shared.Done) {
        $script:Shared.Busy = $false
        try { $script:Job.EndInvoke($script:JobHandle) } catch { }
        try { $script:Job.Runspace.Close(); $script:Job.Dispose() } catch { }
        $script:Job = $null
        Set-Busy $false (T 'status.ready')
        $script:ActiveProc = $null
        if ($script:OnDoneHistory -and -not $script:Stopped) { Save-Run $script:OnDoneHistory (Get-ResultOk $script:Shared.Result) }
        $script:OnDoneHistory = ''; $script:Stopped = $false
        $cb = $script:OnDone; $script:OnDone = $null
        if ($cb) { try { & $cb $script:Shared.Result } catch { Add-Log $_.Exception.Message 'error' } }
    }
}

# =============================================================================
#  Dialog
# =============================================================================
function Show-Dialog {
    param([string]$Title, [string]$Text, [string]$Ok, [string]$Cancel, [scriptblock]$OnOk)
    $script:Ui.DlgTitle.Text = $Title
    $script:Ui.DlgText.Text  = $Text
    $script:Ui.DlgOk.Content = if ($Ok) { $Ok } else { T 'dialog.ok' }
    if ($Cancel) { $script:Ui.DlgCancel.Content = $Cancel; $script:Ui.DlgCancel.Visibility = 'Visible'; [System.Windows.Controls.Grid]::SetColumnSpan($script:Ui.DlgOk, 1) }
    else { $script:Ui.DlgCancel.Visibility = 'Collapsed'; [System.Windows.Controls.Grid]::SetColumnSpan($script:Ui.DlgOk, 3) }
    $script:DialogAction = $OnOk
    $script:Ui.Dialog.Visibility = 'Visible'
    [void]$script:Ui.DlgOk.Focus()
}
function Close-Dialog([bool]$Confirmed) {
    $script:Ui.Dialog.Visibility = 'Collapsed'
    $a = $script:DialogAction; $script:DialogAction = $null
    if ($Confirmed -and $a) { & $a }
}
function Confirm-Action([string]$Title, [string]$Text, [string]$Ok, [scriptblock]$OnOk) {
    Show-Dialog -Title $Title -Text $Text -Ok $Ok -Cancel (T 'dialog.cancel') -OnOk $OnOk
}

# =============================================================================
#  Data -> UI
# =============================================================================
function Format-Duration([timespan]$t) {
    if ($t.TotalDays -ge 1) { return (T 'time.daysHours' $t.Days $t.Hours) }
    T 'time.hoursMinutes' $t.Hours $t.Minutes
}

function Show-Page([string]$Name) {
    foreach ($p in $script:Pages.Values) { $script:Ui[$p].Visibility = 'Collapsed' }
    $script:Ui[$script:Pages[$Name]].Visibility = 'Visible'
}

function Update-CleanupTotal {
    $sum = [double]0; $n = 0
    foreach ($i in $script:CleanItems) { if ($i.Selected) { $sum += $i.Bytes; $n++ } }
    $script:Ui.TxtCleanTotal.Text = Format-Size $sum
    $script:Ui.BtnClean.IsEnabled = (-not $script:Shared.Busy) -and ($n -gt 0)
}

function New-CleanupItems {
    $list = New-Object System.Collections.ObjectModel.ObservableCollection[object]
    $keys = @((Get-CleanupTargets | ForEach-Object { $_.Key }) + 'Delivery' + 'RecycleBin')
    foreach ($k in $keys) {
        $i = New-Object WcCleanupItem
        $i.Key = $k; $i.Title = T "clean.$k.name"; $i.Description = T "clean.$k.desc"
        if ($k -eq 'RecycleBin') { $i.Warning = T 'clean.RecycleBin.warn'; $i.Selected = $false } else { $i.Selected = $true }
        $i.SizeText = '...'
        $i.add_PropertyChanged({ param($s, $e) if ($e.PropertyName -eq 'Selected') { Update-CleanupTotal } })
        $list.Add($i)
    }
    $script:CleanItems = $list
    $script:Ui.ListCleanup.ItemsSource = $list
}

function Set-CleanupSizes($Data) {
    $bytes = @{}
    foreach ($r in @($Data.Cleanup)) { $bytes[$r.Key] = $r.Bytes }
    $bytes['Delivery'] = $Data.Delivery.Bytes
    $bytes['RecycleBin'] = $Data.Recycle.Bytes
    foreach ($i in $script:CleanItems) {
        $b = [double]$bytes[$i.Key]
        $i.Bytes = $b
        $i.SizeText = if ($b -gt 0) { Format-Size $b } else { T 'cleanup.empty' }
    }
    Update-CleanupTotal
}

function Update-FromRefresh($Data) {
    if (-not $Data) { return }
    $script:LastData = $Data
    $sys = $Data.System; $sec = $Data.Security; $net = $Data.Network

    # System
    $script:Ui.TxtOs.Text = if ($sys.DisplayVersion) { "$($sys.OsName) $($sys.DisplayVersion)" } else { $sys.OsName }
    $script:Ui.TxtMem.Text = T 'sys.memory.value' (Format-Size $sys.RamBytes) $sys.MemoryPercent
    $script:Ui.TxtUptime.Text = Format-Duration $sys.Uptime
    $script:Ui.TxtSideVersion.Text = "v$($script:AppVersion)"
    $script:Ui.TxtAbout.Text = T 'settings.about.version' $script:AppVersion "$($sys.OsName) $($sys.DisplayVersion)" $sys.Build

    # Cleanup
    Set-CleanupSizes $Data
    $reclaim = [double]0
    foreach ($i in $script:CleanItems) { if ($i.Key -ne 'RecycleBin') { $reclaim += $i.Bytes } }
    $script:Ui.TileCleanValue.Text = Format-Size $reclaim
    $script:Ui.TileCleanSub.Text = T 'tile.clean.sub'

    # Disks
    $disks = @($Data.Disks); $bad = @($disks | Where-Object { $_.Problem })
    $script:Ui.TileDisksValue.Text = T 'tile.disks.value' ($disks.Count - $bad.Count) $disks.Count
    $sysVol = @($Data.Volumes) | Where-Object { $_.Letter -eq $env:SystemDrive.TrimEnd(':') } | Select-Object -First 1
    $script:Ui.TileDisksSub.Text = if ($sysVol) { T 'tile.disks.sub' $sysVol.Letter (Format-Size $sysVol.Free) } else { '' }

    $vols = New-Object System.Collections.ObjectModel.ObservableCollection[object]
    foreach ($v in @($Data.Volumes)) {
        $mediaText = switch ($v.Media) { 'SSD' { 'SSD' } 'HDD' { 'HDD' } default { T 'disks.media.unknown' } }
        $lineParts = @()
        $vd = $disks | Where-Object { "$($_.Id)" -eq "$($v.DiskId)" } | Select-Object -First 1
        if ($vd) {
            $lineParts += $vd.Name
            if ($null -ne $vd.Temperature) { $lineParts += (T 'disks.temp' $vd.Temperature) }
            if ($null -ne $vd.Wear) { $lineParts += (T 'disks.wear' $vd.Wear) }
            $lineParts += if ($vd.Problem) { T 'disks.health.bad' } else { T 'disks.health.ok' }
        }
        $barKey = if ($v.UsedPercent -ge 90) { 'Bad' } elseif ($v.UsedPercent -ge 80) { 'Warn' } else { 'Accent' }
        $title = if ($v.Label) { "$($v.Letter):  $($v.Label)" } else { "$($v.Letter):" }
        $vols.Add([pscustomobject]@{
            Title = $title; Media = $mediaText; Used = $v.UsedPercent; BarBrush = (Get-Brush $barKey)
            Detail = T 'disks.free' (Format-Size $v.Free) (Format-Size $v.Total)
            DiskLine = ($lineParts -join '  |  ')
        })
    }
    $script:Ui.ListVolumes.ItemsSource = $vols

    Update-DrivePills @($Data.Volumes)
    $fw = if ($sys.Firmware) { $sys.Firmware } else { 'UEFI' }
    $script:Ui.TxtBootInfo.Text = T 'health.boot.desc' $fw
    $cmds = @('bootrec /scanos', 'bootrec /rebuildbcd', 'bcdboot C:\Windows')
    if ($fw -ne 'UEFI') { $cmds = @('bootrec /fixmbr', 'bootrec /fixboot') + $cmds }
    $script:Ui.TxtBootCmds.Text = $cmds -join "`r`n"

    $opt = $Data.Optimize
    $script:Ui.TxtOptState.Text = if ($opt.Known) { T 'disks.opt.last' ($opt.LastRun.ToString('d', (Get-AppCulture))) $opt.DaysAgo } else { '' }

    # Protection
    if ($null -eq $sec.ProtectionOn) {
        $script:Ui.TileProtectValue.Text = T 'tile.protection.unknown'; $script:Ui.TileProtectSub.Text = T 'tile.protection.thirdparty'
    } elseif ($sec.ProtectionOn) {
        $script:Ui.TileProtectValue.Text = T 'tile.protection.on'; $script:Ui.TileProtectSub.Text = T 'tile.protection.sig' $sec.SignatureAge
    } else {
        $script:Ui.TileProtectValue.Text = T 'tile.protection.off'; $script:Ui.TileProtectSub.Text = T 'tile.protection.offsub'
    }

    # Network
    Update-Network $net

    # Memory (Performance page) and network adapter (Overview line + Network page)
    Update-MemoryView $Data.Memory
    Update-AdapterView $Data.Adapter

    # Attention
    $att = New-Object System.Collections.ObjectModel.ObservableCollection[object]
    $add = { param($g, $b, $t, $d) $att.Add([pscustomobject]@{ Glyph = [string][char]$g; Brush = (Get-Brush $b); Title = $t; Detail = $d }) }
    foreach ($d in $bad) { & $add 0xE7BA 'Bad' (T 'att.disk' $d.Name) ((@($d.Warnings) + $d.Health) -join ' | ') }
    foreach ($v in @($Data.Volumes | Where-Object { $_.Low })) { & $add 0xE7BA 'Warn' (T 'att.lowspace' $v.Letter $v.FreePercent) (T 'att.lowspace.d') }
    if ($sec.ProtectionOn -eq $false) { & $add 0xE7BA 'Bad' (T 'att.protection') (T 'att.protection.d') }
    elseif ($sec.SignatureAge -gt 3) { & $add 0xE7BA 'Warn' (T 'att.signature' $sec.SignatureAge) (T 'att.signature.d') }
    if ($sec.RebootRequired) { & $add 0xE7BA 'Warn' (T 'att.reboot') ($sec.RebootReasons -join ', ') }
    if ($net.Status -ne 'OK') { & $add 0xE7BA 'Bad' (T 'att.network') (T "net.state.$($net.Status)") }
    if ($sys.Uptime.TotalDays -gt 7) { & $add 0xE946 'Text3' (T 'att.uptime' ([int]$sys.Uptime.TotalDays)) (T 'att.uptime.d') }
    if ($sec.UnexpectedShutdowns -gt 0) { & $add 0xE946 'Warn' (T 'att.shutdown' $sec.UnexpectedShutdowns) (T 'att.shutdown.d') }
    if ($Data.Memory -and $Data.Memory.Pressure) { & $add 0xE7BA 'Warn' (T 'perf.mem.bad') (Get-MemPressureText $Data.Memory) }
    if ($Data.Adapter -and $Data.Adapter.Problem) { & $add 0xE7BA 'Warn' (T 'net.health.att' $Data.Adapter.Name) $script:Ui.OvAdapterLine.Text }
    $script:Ui.ListAttention.ItemsSource = $att
    $script:Ui.CardAttention.Visibility = if ($att.Count) { 'Visible' } else { 'Collapsed' }

    $serious = @($att | Where-Object { $_.Glyph -eq [string][char]0xE7BA }).Count
    if ($serious -eq 0) {
        $script:Ui.HeroTitle.Text = T 'overview.healthy'
        $script:Ui.HeroIcon.Text = [string][char]0xE73E
        $script:Ui.HeroIcon.Foreground = Get-Brush 'Good'; $script:Ui.HeroBadge.Background = Get-Brush 'GoodSoft'
    } else {
        $script:Ui.HeroTitle.Text = T 'overview.issues' $serious
        $script:Ui.HeroIcon.Text = [string][char]0xE7BA
        $script:Ui.HeroIcon.Foreground = Get-Brush 'Warn'; $script:Ui.HeroBadge.Background = Get-Brush 'WarnSoft'
    }
    $script:Ui.HeroSub.Text = T 'overview.lastcheck' ((Get-Date).ToString('t', (Get-AppCulture)))
    Update-HistoryView
}

function Update-DrivePills($Volumes) {
    $prev = $script:SelectedDrive
    $script:Ui.DrivePanel.Children.Clear()
    $script:DriveButtons = New-Object System.Collections.Generic.List[object]
    $style = $script:Win.FindResource('Pill')
    foreach ($v in $Volumes) {
        if ($v.FileSystem -ne 'NTFS') { continue }
        $rb = New-Object System.Windows.Controls.RadioButton
        $rb.Style = $style; $rb.GroupName = 'drive'; $rb.Tag = $v.Letter
        $rb.Content = if ($v.Label) { "$($v.Letter):  $($v.Label)" } else { "$($v.Letter):" }
        $rb.IsChecked = if ($prev) { $v.Letter -eq $prev } else { $v.IsSystem }
        $rb.IsEnabled = -not $script:Shared.Busy
        $rb.Add_Checked({ param($s, $e) $script:SelectedDrive = [string]$s.Tag; Update-ChkPreview })
        [void]$script:Ui.DrivePanel.Children.Add($rb)
        $script:DriveButtons.Add($rb)
    }
    if (-not $prev) { $sys = $Volumes | Where-Object { $_.IsSystem } | Select-Object -First 1; if ($sys) { $script:SelectedDrive = $sys.Letter } }
    Update-ChkPreview
}

function Get-ChkMode {
    if ($script:Ui.ChkModeR.IsChecked) { return 'r' }
    if ($script:Ui.ChkModeFrx.IsChecked) { return 'frx' }
    'f'
}

function Update-ChkPreview {
    $sw = switch (Get-ChkMode) { 'r' { '/r' } 'frx' { '/f /r /x' } default { '/f' } }
    $d = if ($script:SelectedDrive) { $script:SelectedDrive } else { $env:SystemDrive.TrimEnd(':') }
    $script:Ui.TxtChkCmd.Text = "chkdsk ${d}: $sw"
}

function Request-Restart([string]$Title, [string]$Text, [switch]$Recovery) {
    Show-Dialog -Title $Title -Text $Text -Ok (T 'restart.now') -Cancel (T 'restart.later') -OnOk {
        $a = if ($script:RestartRecovery) { @('/r', '/o', '/t', '5') } else { @('/r', '/t', '5') }
        try { Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\shutdown.exe') -ArgumentList $a -WindowStyle Hidden }
        catch { Add-Log $_.Exception.Message 'error' }
    }
    $script:RestartRecovery = [bool]$Recovery
}

# =============================================================================
#  Run history and advice ("when did it last run, is it needed now?")
# =============================================================================
$script:HistoryKeys = @('CheckHealth','ScanHealth','SfcVerify','WmiVerify','Apps','RestoreHealth','SfcScan','ScanFile',
                        'WmiSalvage','ComponentCleanup','VolumeScan','Optimize','Chkdsk','Dns','Adapter','Winsock','IpReset','SpeedTest','GameCheck','NetDiag')

function Get-ResultOk($Result) {
    $items = @($Result | Where-Object { $null -ne $_ })
    if (-not $items.Count) { return $null }
    if ($items.Count -gt 1 -and -not @($items | Where-Object { -not $_.PSObject.Properties['Ok'] }).Count) {
        return -not @($items | Where-Object { -not $_.Ok }).Count          # e.g. optimize: every drive OK
    }
    $x = $items[-1]
    if ($x -is [bool]) { return $x }
    if ($x.PSObject.Properties['Scheduled'] -and $x.Scheduled) { return $true }
    foreach ($p in 'Ok', 'Healthy', 'Consistent', 'Clean') {
        if ($x.PSObject.Properties[$p]) { if ($null -eq $x.$p) { return $null }; return [bool]$x.$p }
    }
    if ($x.PSObject.Properties['Supported']) { if (-not $x.Supported -or $x.TimedOut) { return $null }; return ($x.Count -eq 0) }
    if ($x.PSObject.Properties['Status']) { return ($x.Status -eq 'OK') }
    if ($x.PSObject.Properties['Code']) { return ($x.Code -le 1) }
    $null
}

function Save-Run([string]$Key, $Ok) {
    Write-RunRecord -Key $Key -Ok $Ok
    $script:History = Read-RunHistory
    Update-HistoryView
}

function Format-Ago($Time) {
    if (-not $Time) { return (T 'hist.never') }
    $days = [int]((Get-Date).Date - $Time.Date).TotalDays
    if ($days -le 0) { return (T 'hist.today' $Time.ToString('t', (Get-AppCulture))) }
    if ($days -eq 1) { return (T 'hist.yesterday') }
    T 'hist.daysAgo' $days
}

function Test-NewerFailure([string]$CheckKey, [string]$FixKey) {
    # True when CheckKey's latest run found a problem that FixKey has not run after.
    $c = $script:History[$CheckKey]
    if (-not $c -or $c.Ok -ne $false) { return $false }
    $f = $script:History[$FixKey]
    return (-not $f -or $f.Time -lt $c.Time)
}

function Get-Advice([string]$Key) {
    $h = $script:History[$Key]
    $age = if ($h) { ((Get-Date) - $h.Time).TotalDays } else { [double]::MaxValue }
    $due = {
        param([int]$Days)
        if (-not $h) { return @('due', (T 'rec.never')) }
        if ($age -gt $Days) { return @('due', (T 'rec.due' ([int]$age))) }
        @('ok', (T 'rec.ok'))
    }
    $data = $script:LastData
    $netBad = ($data -and $data.Network -and $data.Network.Status -ne 'OK')
    # A repair also performs the matching check: sfc /scannow verifies every file
    # (= sfc /verifyonly), DISM /RestoreHealth scans the store (= /ScanHealth).
    # A newer successful repair (e.g. from Deep care) therefore satisfies the check.
    $coveredBy = @{ SfcVerify = 'SfcScan'; ScanHealth = 'RestoreHealth' }
    if ($coveredBy.ContainsKey($Key)) {
        $sup = $script:History[$coveredBy[$Key]]
        if ($sup -and $sup.Ok -eq $true -and (-not $h -or $sup.Time -gt $h.Time) -and ((Get-Date) - $sup.Time).TotalDays -le 30) {
            return @('ok', (T 'rec.coveredBy' (T $script:TaskInfo[$coveredBy[$Key]][0]) (Format-Ago $sup.Time)))
        }
    }
    $checks = 'CheckHealth', 'ScanHealth', 'SfcVerify', 'WmiVerify', 'VolumeScan'
    if ($checks -contains $Key -and $h -and $h.Ok -eq $false) { return @('warn', (T 'rec.problem')) }

    switch ($Key) {
        'CheckHealth' { return & $due 7 }
        'ScanHealth'  { return & $due 30 }
        'SfcVerify'   { return & $due 30 }
        'WmiVerify'   { return & $due 90 }
        'VolumeScan'  { return & $due 30 }
        'Apps'        { return & $due 7 }
        'RestoreHealth' {
            if ((Test-NewerFailure 'CheckHealth' 'RestoreHealth') -or (Test-NewerFailure 'ScanHealth' 'RestoreHealth')) { return @('due', (T 'rec.afterFailure')) }
            return @('cond', (T 'rec.onlyOnProblem'))
        }
        'SfcScan' {
            if (Test-NewerFailure 'SfcVerify' 'SfcScan') { return @('due', (T 'rec.afterFailure')) }
            $rh = $script:History['RestoreHealth']
            if ($rh -and $rh.Ok -and (-not $h -or $h.Time -lt $rh.Time)) { return @('due', (T 'rec.afterRepair')) }
            return @('cond', (T 'rec.onlyOnProblem'))
        }
        'WmiSalvage' {
            if (Test-NewerFailure 'WmiVerify' 'WmiSalvage') { return @('due', (T 'rec.afterFailure')) }
            return @('cond', (T 'rec.onlyOnProblem'))
        }
        'Chkdsk' {
            if (Test-NewerFailure 'VolumeScan' 'Chkdsk') { return @('due', (T 'rec.afterFailure')) }
            return @('cond', (T 'rec.onlyOnProblem'))
        }
        'ScanFile' { return @('cond', (T 'rec.onDemand')) }
        'SpeedTest' { return @('cond', (T 'rec.speed')) }
        'GameCheck' { return @('cond', (T 'rec.game')) }
        'NetDiag'   { return @('cond', (T 'rec.netdiag')) }
        'ComponentCleanup' {
            $lastClean = $null
            if ($h) { $lastClean = $h.Time }
            if ($data -and $data.WinCompTask -and (-not $lastClean -or $data.WinCompTask -gt $lastClean)) { $lastClean = $data.WinCompTask }
            $upd = if ($data) { $data.LastUpdate } else { $null }
            if ($upd -and (-not $lastClean -or $upd.Date -gt $lastClean.Date)) {
                return @('due', (T 'rec.update' $upd.ToString('d', (Get-AppCulture))))
            }
            if ($data -and $data.WinCompTask -and (-not $h -or $data.WinCompTask -gt $h.Time)) {
                return @('ok', (T 'rec.windowsDid' (Format-Ago $data.WinCompTask)))
            }
            return @('ok', (T 'rec.ok'))
        }
        'Optimize' {
            if ($data -and $data.Optimize.Known -and $data.Optimize.DaysAgo -le 7) { return @('ok', (T 'rec.windowsDid' (Format-Ago $data.Optimize.LastRun))) }
            return & $due 7
        }
        { $_ -in 'Dns', 'Adapter', 'Winsock', 'IpReset' } {
            if ($netBad) { return @('due', (T 'rec.netNow')) }
            return @('cond', (T 'rec.netOnly'))
        }
    }
    @('cond', '')
}

function Start-SpeedTest {
    Invoke-Background -Title (T 'speed.running') -Work { param($n, $p) Test-InternetSpeed -Notify $n } -Done {
        param($r)
        if (-not $r) { return }
        if ($r.Ok) {
            $detail = [pscustomobject]@{ Down = $r.DownMbps; Up = $r.UpMbps; Ping = $r.PingMs; Jitter = $r.JitterMs; Server = $r.Server
                                         DownMB = [math]::Round($r.DownBytes / 1MB); UpMB = [math]::Round($r.UpBytes / 1MB) }
        } else {
            # A failed attempt (e.g. offline) must not erase the last good result
            $prev = $script:History['SpeedTest']
            $detail = if ($prev) { $prev.Detail } else { $null }
        }
        Write-RunRecord -Key 'SpeedTest' -Ok $r.Ok -Detail $detail
        $script:History = Read-RunHistory
        Update-HistoryView
    }
}

function Update-SpeedView {
    # One test, one history record, two views: Network page and Overview card.
    # Screenshots are published: they never show the line speed or server location.
    $h = if ($ScreenshotDir) { $null } else { $script:History['SpeedTest'] }
    if (-not $h) { $script:Ui.OvSpeedSub.Text = T 'speed.never'; return }
    $when = Format-Ago $h.Time
    $d = $h.Detail
    if ($d) {
        $c = Get-AppCulture
        $ping = if ($null -ne $d.Ping)   { ([double]$d.Ping).ToString('N0', $c) } else { '-' }
        $jit  = if ($null -ne $d.Jitter) { ([double]$d.Jitter).ToString('N0', $c) } else { '-' }
        $srv  = if ($d.Server) { $d.Server } else { '-' }
        $script:Ui.SpdDown.Text = Format-Mbps $d.Down;  $script:Ui.OvDown.Text = Format-Mbps $d.Down
        $script:Ui.SpdUp.Text   = Format-Mbps $d.Up;    $script:Ui.OvUp.Text   = Format-Mbps $d.Up
        $script:Ui.SpdPing.Text = $ping;                $script:Ui.OvPing.Text = $ping
        $script:Ui.SpdJitter.Text = $jit
        $script:Ui.TxtSpeedInfo.Text = T 'speed.info' $srv $d.DownMB $d.UpMB
        $script:Ui.OvSpeedSub.Text = T 'speed.last' $when $srv
    }
    if ($h.Ok -eq $false) {
        # Previous good values stay on screen; say that the latest attempt failed
        $script:Ui.OvSpeedSub.Text = T 'speed.lastFailed' $when
        $script:Ui.TxtSpeedInfo.Text = T 'speed.lastFailed' $when
    }
}

# Where each command lives: its name (language key) and the page that runs it
$script:TaskInfo = @{
    CheckHealth = @('health.check', 'NavHealth');  ScanHealth = @('health.scan', 'NavHealth')
    SfcVerify   = @('health.verify', 'NavHealth'); WmiVerify  = @('health.wmi', 'NavHealth')
    Apps        = @('health.apps', 'NavHealth');   RestoreHealth = @('health.repair', 'NavHealth')
    SfcScan     = @('health.sfc', 'NavHealth');    ScanFile   = @('health.scanfile', 'NavHealth')
    WmiSalvage  = @('health.wmifix', 'NavHealth'); ComponentCleanup = @('health.comp', 'NavHealth')
    VolumeScan  = @('disks.fs', 'NavDisks');       Optimize   = @('disks.opt', 'NavDisks')
    Chkdsk      = @('disks.chk', 'NavDisks');      Dns        = @('net.dns', 'NavNetwork')
    Adapter     = @('net.adapter', 'NavNetwork');  Winsock    = @('net.winsock', 'NavNetwork')
    IpReset     = @('net.ipreset', 'NavNetwork');  SpeedTest  = @('speed.title', 'NavNetwork')
    GameCheck   = @('perf.game.title', 'NavPerformance');   NetDiag = @('net.diag.title', 'NavNetwork')
}

function Show-Task([string]$Key) {
    # Opens the page of a recommended command and scrolls its row into view
    $info = $script:TaskInfo[$Key]
    if (-not $info) { return }
    $script:Ui[$info[1]].IsChecked = $true
    $el = $script:Ui["Hist$Key"]
    while ($el -and -not ($el -is [System.Windows.Controls.Border])) { $el = $el.Parent }
    $script:ScrollTarget = $el
    if ($el) {
        # after the page has been laid out, otherwise there is nothing to scroll yet
        [void]$script:Win.Dispatcher.BeginInvoke([System.Windows.Threading.DispatcherPriority]::Loaded,
            [Action]{ if ($script:ScrollTarget) { $script:ScrollTarget.BringIntoView(); $script:ScrollTarget = $null } })
    }
}

function Update-HistoryView {
    if (-not $script:Ui) { return }
    if ($null -eq $script:History) { $script:History = Read-RunHistory }
    $dueCount = 0
    $tasks = New-Object System.Collections.ObjectModel.ObservableCollection[object]
    foreach ($k in $script:HistoryKeys) {
        $txt = $script:Ui["Hist$k"]; $dot = $script:Ui["HistDot$k"]
        if (-not $txt) { continue }
        $adv = Get-Advice $k
        $h = $script:History[$k]
        $when = Format-Ago $(if ($h) { $h.Time } else { $null })
        $last = if ($k -eq 'SpeedTest') { T 'hist.last' $when }
                elseif ($h -and $h.Ok -eq $true) { T 'hist.lastOk' $when }
                elseif ($h -and $h.Ok -eq $false) { T 'hist.lastProblem' $when }
                else { T 'hist.last' $when }
        $txt.Text = if ($adv[1]) { "$($adv[1])   |   $last" } else { $last }
        $dot.Fill = Get-Brush $(switch ($adv[0]) { 'due' { 'Accent' } 'warn' { 'Warn' } 'ok' { 'Good' } default { 'Text3' } })
        if ($adv[0] -in 'due', 'warn') {
            $dueCount++
            # The Overview lists what it counts, so "2 tasks recommended" is never a mystery
            $info = $script:TaskInfo[$k]
            if ($info) {
                $tasks.Add([pscustomobject]@{ Key = $k; Title = (T $info[0]); Detail = "$($adv[1])   |   $last"
                                              Brush = (Get-Brush $(if ($adv[0] -eq 'warn') { 'Warn' } else { 'Accent' })) })
            }
        }
    }
    $script:Ui.ListTasks.ItemsSource = $tasks
    $script:Ui.CardTasks.Visibility = if ($tasks.Count -and $script:LastData) { 'Visible' } else { 'Collapsed' }
    Update-SpeedView
    if ($script:LastData -and $script:Ui.HeroSub) {
        $base = T 'overview.lastcheck' ((Get-Date).ToString('t', (Get-AppCulture)))
        $script:Ui.HeroSub.Text = if ($dueCount) { "$base   |   $(T 'overview.recommended' $dueCount)" } else { "$base   |   $(T 'overview.uptodate')" }
    }
}

function Update-Network($net) {
    $script:Ui.TxtNetMain.Text = T "net.state.$($net.Status)"
    # Screenshots are published: they never show the real address
    $ip = if ($ScreenshotDir -and $net.IP) { $net.IP -replace '\d+\.\d+$', 'x.x' } else { $net.IP }
    $parts = @(); if ($net.Description) { $parts += $net.Description }; if ($ip) { $parts += $ip }; if ($net.Speed) { $parts += $net.Speed }
    $script:Ui.TxtNetSub.Text = $parts -join '  |  '
    $ok = ($net.Status -eq 'OK')
    $script:Ui.NetBadge.Background = Get-Brush ($(if ($ok) { 'GoodSoft' } else { 'BadSoft' }))
    $script:Ui.NetIcon.Foreground  = Get-Brush ($(if ($ok) { 'Good' } else { 'Bad' }))
    $script:Ui.TileNetValue.Text = if ($ok) { T 'tile.network.ok' } else { T 'tile.network.bad' }
    $script:Ui.TileNetSub.Text = if ($ip) { $ip } else { T "net.state.$($net.Status)" }
}

# =============================================================================
#  Performance page (memory, "before you play", closing an app on request)
# =============================================================================
function Set-Badge($Badge, $Icon, [string]$State) {
    switch ($State) {
        'good'  { $Badge.Background = Get-Brush 'GoodSoft'; $Icon.Foreground = Get-Brush 'Good' }
        'warn'  { $Badge.Background = Get-Brush 'WarnSoft'; $Icon.Foreground = Get-Brush 'Warn' }
        default { $Badge.Background = Get-Brush 'CardAlt';  $Icon.Foreground = Get-Brush 'Text2' }
    }
}

function Get-MemPressureText($m) {
    if ($m.PressureReason -eq 'commit') { return (T 'perf.mem.bad.commit' (Format-Size $m.CommitBytes) (Format-Size $m.CommitLimitBytes)) }
    T 'perf.mem.bad.avail' (Format-Size $m.AvailableBytes) (Format-Size $m.TotalBytes)
}

function New-AppRow($App, [switch]$Cpu) {
    # Row for the app lists; Id is the process WinCare may ask to close (0 = none)
    $parts = @()
    if ($Cpu) { $parts += (T 'perf.app.mem' (Format-Size $App.Bytes)) }
    if ($App.Count -gt 1) { $parts += (T 'perf.app.procs' $App.Count) }
    if ($App.Hint) { $parts += (T "perf.hint.$($App.Hint)") }
    [pscustomobject]@{
        Title = $App.Title; Detail = ($parts -join '  |  '); Id = [int]$App.CloseId
        Value = $(if ($Cpu) { T 'perf.app.cpu' $App.CpuPercent } else { Format-Size $App.Bytes })
        CloseVisibility = $(if ($App.CloseId) { [System.Windows.Visibility]::Visible } else { [System.Windows.Visibility]::Collapsed })
    }
}

function Update-MemoryView($m) {
    if (-not $m -or -not $script:Ui) { return }
    if ($script:LastData) { $script:LastData.Memory = $m }
    $u = $script:Ui; $c = Get-AppCulture
    $avail = Format-Size $m.AvailableBytes; $total = Format-Size $m.TotalBytes
    if ($m.Pressure) {
        $u.TxtMemMain.Text = T 'perf.mem.bad'
        $sub = Get-MemPressureText $m
        Set-Badge $u.MemBadge $u.MemIcon 'warn'
    } else {
        $u.TxtMemMain.Text = T 'perf.mem.ok'
        $sub = T 'perf.mem.ok.sub' $avail $total
        Set-Badge $u.MemBadge $u.MemIcon 'good'
    }
    $u.TxtMemSub.Text = "$sub   |   $(T 'perf.mem.measured' ($m.Time.ToString('t', $c)))"
    $u.MemAvail.Text = $avail
    $u.MemAvailSub.Text = T 'perf.mem.ofTotal' ([math]::Round($m.AvailablePercent)) $total
    $u.MemCommit.Text = Format-Size $m.CommitBytes
    $u.MemCommitSub.Text = T 'perf.mem.limit' (Format-Size $m.CommitLimitBytes) ([math]::Round($m.CommitPercent))
    $u.MemCache.Text  = if ($null -ne $m.CacheBytes)  { Format-Size $m.CacheBytes }  else { '-' }
    $u.MemDriver.Text = if ($null -ne $m.DriverBytes) { Format-Size $m.DriverBytes } else { '-' }

    $line = ''
    $mods = @($m.Modules | Where-Object { $_ -gt 0 })
    if ($mods.Count) {
        $sizes = @($mods | ForEach-Object { [math]::Round($_ / 1GB) } | Sort-Object -Unique)
        $size = if ($sizes.Count -eq 1) { T 'perf.mem.kit' $mods.Count $sizes[0] } else { Format-Size (($mods | Measure-Object -Sum).Sum) }
        $line = if ($m.SpeedMts) { T 'perf.mem.modules' $size $m.SpeedMts } else { $size }
        if ($m.SpeedMts -and $m.RatedMts -and $m.RatedMts -gt $m.SpeedMts) { $line += '   |   ' + (T 'perf.mem.slower' $m.RatedMts $m.SpeedMts) }
    }
    $u.TxtMemModules.Text = $line

    $list = New-Object System.Collections.ObjectModel.ObservableCollection[object]
    foreach ($a in @($m.TopApps)) { $list.Add((New-AppRow $a)) }
    $script:MemAppItems = $list
    $u.ListMemTop.ItemsSource = $list
}

function Update-GameView($g) {
    if (-not $g -or -not $script:Ui) { return }
    $script:LastGame = $g
    $u = $script:Ui; $c = Get-AppCulture
    $items = New-Object System.Collections.ObjectModel.ObservableCollection[object]
    $add = {
        param([string]$Kind, [string]$Title, [string]$Detail)
        $k = @{ ok = @(0xE73E, 'Good'); warn = @(0xE7BA, 'Warn'); info = @(0xE946, 'Text3') }[$Kind]
        $items.Add([pscustomobject]@{ Glyph = [string][char]$k[0]; Brush = (Get-Brush $k[1]); Title = $Title; Detail = $Detail })
    }
    if ($g.Busy) { & $add 'warn' (T 'perf.chk.cpu.bad' $g.Busy) (T 'perf.chk.cpu.bad.d') }
    else         { & $add 'ok' (T 'perf.chk.cpu.ok') (T 'perf.chk.cpu.ok.d' ([math]::Round($g.CpuPercent))) }
    $mem = $g.Memory
    if ($mem.Pressure) { & $add 'warn' (T 'perf.mem.bad') (Get-MemPressureText $mem) }
    else { & $add 'ok' (T 'perf.chk.mem.ok') (T 'perf.mem.ok.sub' (Format-Size $mem.AvailableBytes) (Format-Size $mem.TotalBytes)) }
    if (@($g.RebootReasons).Count) { & $add 'warn' (T 'perf.chk.reboot.bad') (T 'perf.chk.reboot.bad.d') }
    else { & $add 'ok' (T 'perf.chk.reboot.ok') '' }
    if ($g.HasBattery) {
        if ($g.OnBattery) { & $add 'warn' (T 'perf.chk.power.battery') (T 'perf.chk.power.battery.d') }
        else { & $add 'ok' (T 'perf.chk.power.ac') '' }
    }
    $low = @($g.LowVolumes)
    if ($low.Count) { foreach ($v in $low) { & $add 'warn' (T 'att.lowspace' $v.Letter $v.FreePercent) (T 'att.lowspace.d') } }
    else { & $add 'ok' (T 'perf.chk.disk.ok') '' }
    if ($g.GameMode) { & $add 'ok' (T 'perf.chk.gamemode.on') (T 'perf.chk.gamemode.on.d') }
    else { & $add 'info' (T 'perf.chk.gamemode.off') (T 'perf.chk.gamemode.off.d') }
    if ($g.BackgroundRecording) { & $add 'info' (T 'perf.chk.rec.on') (T 'perf.chk.rec.on.d') }
    else { & $add 'ok' (T 'perf.chk.rec.off') '' }
    if ($null -ne $g.PingMs) {
        & $add 'info' (T 'perf.chk.ping' (([double]$g.PingMs).ToString('N0', $c)) (([double]$g.JitterMs).ToString('N0', $c))) (T 'perf.chk.ping.d' $g.PingTarget)
    } else { & $add 'info' (T 'perf.chk.ping.fail') (T 'perf.chk.ping.fail.d') }

    if ($g.Ok) { $u.TxtGameMain.Text = T 'perf.game.ok'; Set-Badge $u.GameBadge $u.GameIcon 'good' }
    else { $u.TxtGameMain.Text = T 'perf.game.issues' $g.Warnings; Set-Badge $u.GameBadge $u.GameIcon 'warn' }
    $u.TxtGameSub.Text = T 'perf.game.checked' ($g.Time.ToString('t', $c))
    # Same check, two views: the Overview card shows the verdict, Details opens the full list
    $u.OvGameSub.Text = "$($u.TxtGameMain.Text)   |   $($u.TxtGameSub.Text)"
    $u.OvGameIcon.Foreground = Get-Brush $(if ($g.Ok) { 'Good' } else { 'Warn' })
    $u.BtnGameDetails.Visibility = 'Visible'
    $u.ListGameChecks.ItemsSource = $items

    $apps = New-Object System.Collections.ObjectModel.ObservableCollection[object]
    foreach ($a in @($g.Apps)) { $apps.Add((New-AppRow $a -Cpu)) }
    $script:GameAppItems = $apps
    $u.ListGameApps.ItemsSource = $apps
    $u.GameAppsPanel.Visibility = if ($apps.Count) { 'Visible' } else { 'Collapsed' }
}

function Update-AdapterView($a) {
    # Network adapter health: one line on the Overview, the full card on the Network page
    if (-not $a -or -not $script:Ui) { return }
    if ($script:LastData -and $script:LastData.PSObject.Properties['Adapter']) { $script:LastData.Adapter = $a }
    $u = $script:Ui; $c = Get-AppCulture
    $n = { param($x) ([double]$x).ToString('N0', $c) }
    if (-not $a.Found) {
        $u.OvAdapterLine.Text = T 'net.health.none'; $u.OvAdapterIcon.Foreground = Get-Brush 'Text3'
        foreach ($k in 'AdpRx', 'AdpTx', 'AdpErr', 'AdpDisc') { $u[$k].Text = '-'; $u["${k}Sub"].Text = '' }
        $u.ListAdapterChecks.ItemsSource = $null
        $u.TxtAdapterInfo.Text = T 'net.health.none'
        return
    }
    $errs = $a.RxErrors + $a.TxErrors
    $discs = $a.RxDiscards + $a.TxDiscards
    $errTitle = if ($errs -gt 0) { T 'net.health.errors.bad' (& $n $errs) } else { T 'net.health.errors.ok' }
    $u.OvAdapterLine.Text = T 'net.health.ov' $a.Name (Format-LinkSpeed $a.LinkBps) $errTitle
    $u.OvAdapterIcon.Foreground = Get-Brush $(if ($a.Problem) { 'Warn' } else { 'Good' })

    $u.AdpRx.Text = Format-Size $a.RxBytes;  $u.AdpRxSub.Text = T 'net.health.packets' (& $n $a.RxPackets)
    $u.AdpTx.Text = Format-Size $a.TxBytes;  $u.AdpTxSub.Text = T 'net.health.packets' (& $n $a.TxPackets)
    $u.AdpErr.Text = & $n $errs;             $u.AdpErrSub.Text = T 'net.health.split' (& $n $a.RxErrors) (& $n $a.TxErrors)
    $u.AdpErr.Foreground = Get-Brush $(if ($errs -gt 0) { 'Warn' } else { 'Text' })
    $u.AdpDisc.Text = & $n $discs;           $u.AdpDiscSub.Text = T 'net.health.split' (& $n $a.RxDiscards) (& $n $a.TxDiscards)

    $items = New-Object System.Collections.ObjectModel.ObservableCollection[object]
    $add = {
        param([string]$Kind, [string]$Title, [string]$Detail)
        $k = @{ ok = @(0xE73E, 'Good'); warn = @(0xE7BA, 'Warn'); info = @(0xE946, 'Text3') }[$Kind]
        $items.Add([pscustomobject]@{ Glyph = [string][char]$k[0]; Brush = (Get-Brush $k[1]); Title = $Title; Detail = $Detail })
    }
    if ($errs -gt 0) { & $add 'warn' $errTitle (T 'net.health.errors.bad.d' (& $n $a.RxErrors) (& $n $a.TxErrors)) }
    else { & $add 'ok' $errTitle (T 'net.health.errors.ok.d' (& $n ($a.RxPackets + $a.TxPackets))) }
    if ($a.FullDuplex -eq $false) { & $add 'warn' (T 'net.health.duplex.bad') (T 'net.health.duplex.bad.d') }
    elseif ($a.FullDuplex -eq $true) { & $add 'ok' (T 'net.health.duplex.ok') '' }
    $link = Format-LinkSpeed $a.LinkBps
    if ($a.MaxBps -and $a.MaxBps -gt $a.LinkBps) { & $add 'info' (T 'net.health.speed' $link) (T 'net.health.speed.max.d' (Format-LinkSpeed $a.MaxBps) $link) }
    else { & $add 'ok' (T 'net.health.speed' $link) '' }
    if ($discs -gt 0) { & $add 'info' (T 'net.health.discards' (& $n $discs)) (T 'net.health.discards.d') }
    $u.ListAdapterChecks.ItemsSource = $items

    $date = if ($a.DriverDate) { $a.DriverDate.ToString('d', $c) } else { '-' }
    $u.TxtAdapterInfo.Text = T 'net.health.info' $a.Description $a.Driver $date ($a.Time.ToString('t', $c))
}

function Update-NetDiagView($d) {
    if (-not $d -or -not $script:Ui) { return }
    $script:LastNetDiag = $d
    $c = Get-AppCulture
    $items = New-Object System.Collections.ObjectModel.ObservableCollection[object]
    $add = {
        param([string]$Kind, [string]$Title, [string]$Detail)
        $k = @{ ok = @(0xE73E, 'Good'); warn = @(0xE7BA, 'Warn'); info = @(0xE946, 'Text3') }[$Kind]
        $items.Add([pscustomobject]@{ Glyph = [string][char]$k[0]; Brush = (Get-Brush $k[1]); Title = $Title; Detail = $Detail })
    }
    $ms = { param($v) if ($null -eq $v) { '-' } else { ([double]$v).ToString('N0', $c) } }
    $answered = { param($p) T 'net.diag.received' $p.Received $p.Sent }
    $gw = $d.GatewayPing; $inet = $d.InternetPing
    $gwLoss = ($gw -and $gw.Received -gt 0 -and $gw.Lost -gt 0)
    $inetLoss = ($inet -and $inet.Received -gt 0 -and $inet.Lost -gt 0)

    # Router. Its own answers are a weak signal (routers answer pings to themselves
    # with low priority); loss counts only when traffic through it is lost too.
    if (-not $d.Gateway) { & $add 'warn' (T 'net.diag.nogw') '' }
    elseif ($gw.Received -eq 0) { & $add 'info' (T 'net.diag.gw.noreply' $d.Gateway) (T 'net.diag.gw.noreply.d') }
    else {
        $detail = & $answered $gw
        $kind = 'ok'
        if ($gwLoss -and $inetLoss) { $detail += ' ' + (T 'net.diag.loss.home'); $kind = 'warn' }
        elseif ($gwLoss) { $detail += ' ' + (T 'net.diag.loss.gwonly'); $kind = 'info' }
        & $add $kind (T 'net.diag.gw' $d.Gateway (& $ms $gw.PingMs) (& $ms $gw.JitterMs)) $detail
    }
    # Internet
    if ($inet.Received -eq 0) { & $add 'warn' (T 'net.diag.inet.noreply') (T 'net.diag.inet.noreply.d') }
    else {
        $detail = & $answered $inet
        if ($inetLoss -and -not $gwLoss) { $detail += ' ' + (T 'net.diag.loss.isp') }
        & $add $(if ($inetLoss) { 'warn' } else { 'ok' }) (T 'net.diag.inet' $inet.Target (& $ms $inet.PingMs) (& $ms $inet.JitterMs)) $detail
    }
    # DNS
    if (-not @($d.Dns).Count) { & $add 'warn' (T 'net.diag.dns.none') '' }
    foreach ($s in @($d.Dns)) {
        if ($s.Ok) { & $add 'ok' (T 'net.diag.dns' $s.Server (& $ms $s.Ms)) (T 'net.diag.dns.d') }
        else { & $add 'warn' (T 'net.diag.dns.fail' $s.Server) (T 'net.diag.dns.fail.d') }
    }
    if (@($d.DnsV6).Count) { & $add 'info' (T 'net.diag.dns.v6' (@($d.DnsV6) -join ', ')) '' }
    # Proxy
    if (-not $d.ProxyUser -and -not $d.ProxyPac -and -not $d.ProxyWinHttp) { & $add 'ok' (T 'net.diag.proxy.none') (T 'net.diag.proxy.none.d') }
    if ($d.ProxyUser)    { & $add 'info' (T 'net.diag.proxy.user' $d.ProxyUser) (T 'net.diag.proxy.user.d') }
    if ($d.ProxyPac)     { & $add 'info' (T 'net.diag.proxy.pac' $d.ProxyPac) (T 'net.diag.proxy.user.d') }
    if ($d.ProxyWinHttp) { & $add 'info' (T 'net.diag.proxy.winhttp' $d.ProxyWinHttp) (T 'net.diag.proxy.winhttp.d') }
    # Power saving on the adapter
    $ps = @($d.PowerSaving)
    if ($d.TurnOff) { $ps += (T 'net.diag.power.turnoff') }
    if ($ps.Count) { & $add 'info' (T 'net.diag.power.on' ($ps -join ', ')) (T 'net.diag.power.on.d') }
    elseif ($d.Adapter) { & $add 'ok' (T 'net.diag.power.none') '' }

    $script:Ui.ListNetDiag.ItemsSource = $items
}

function Start-NetDiag {
    # Screenshot mode stays read-only: the check runs but is not written to the run history
    $hist = if ($ScreenshotDir) { '' } else { 'NetDiag' }
    Invoke-Background -History $hist -Title (T 'net.diag.running') -Work { param($n, $p) Get-NetworkDiagnostics -Notify $n } -Done {
        param($r) $x = @($r)[-1]; if ($x) { Update-NetDiagView $x }
    }
}

function Start-AdapterCheck {
    Invoke-Background -Title (T 'net.health.running') -Work { param($n, $p) Get-NetworkAdapterHealth } -Done { param($r) $x = @($r)[-1]; if ($x) { Update-AdapterView $x } }
}

function Start-MemoryCheck {
    Invoke-Background -Title (T 'perf.mem.running') -Work { param($n, $p) Get-MemoryStatus } -Done { param($r) if ($r) { Update-MemoryView @($r)[-1] } }
}

function Start-GameCheck {
    # Screenshot mode stays read-only: the check runs but is not written to the run history
    $hist = if ($ScreenshotDir) { '' } else { 'GameCheck' }
    Invoke-Background -History $hist -Title (T 'perf.game.running') -Work { param($n, $p) Get-GamingReadiness -Notify $n } -Done {
        param($r)
        $g = @($r)[-1]
        if ($g) { Update-GameView $g; Update-MemoryView $g.Memory }
    }
}

function Remove-AppRows([int]$Id) {
    foreach ($col in $script:MemAppItems, $script:GameAppItems) {
        if ($null -eq $col) { continue }
        for ($i = $col.Count - 1; $i -ge 0; $i--) { if ($col[$i].Id -eq $Id) { $col.RemoveAt($i) } }
    }
    if ($script:LastGame) { $script:LastGame.Apps = @($script:LastGame.Apps | Where-Object { $_.CloseId -ne $Id }) }
    if ($null -ne $script:GameAppItems -and $script:GameAppItems.Count -eq 0) { $script:Ui.GameAppsPanel.Visibility = 'Collapsed' }
}

function Request-CloseApp($Row) {
    # Always asks first. Closing = the app's own X button; it can still ask to save.
    if (-not $Row -or -not $Row.Id) { return }
    $script:CloseTarget = $Row
    Confirm-Action (T 'close.confirm.title' $Row.Title) (T 'close.confirm.text' $Row.Title) (T 'perf.close') {
        $p = @{ Id = [int]$script:CloseTarget.Id; Name = [string]$script:CloseTarget.Title }
        Invoke-Background -Title (T 'msg.close.running' $p.Name) -Params $p -Work { param($n, $p) Close-AppGracefully -Id $p.Id -Name $p.Name -Notify $n } -Done {
            param($r)
            $x = @($r)[-1]
            if ($x -and $x.State -in 'closed', 'gone') { Remove-AppRows $x.Id }
            Start-MemoryCheck
        }
    }
}

function Get-SystemTool([string]$Name) {
    # A 32-bit host sees SysWOW64 as System32; Sysnative reaches the real one
    $p = Join-Path $env:SystemRoot "System32\$Name"
    if (Test-Path -LiteralPath $p) { return $p }
    Join-Path $env:SystemRoot "Sysnative\$Name"
}

# Shared background bodies (strings, because they run in another runspace)
$script:RefreshWork = {
    param($Notify, $P)
    # Three independent groups run side by side (storage / network and security /
    # system); together they take about as long as the slowest group instead of the sum.
    $groups = @(
        '[ordered]@{ Disks = @(Get-DiskHealth); Volumes = @(Get-VolumeInfo); Optimize = Get-OptimizeStatus
                     Cleanup = @(foreach ($t in Get-CleanupTargets) { Invoke-CleanupTarget -Target $t })
                     Delivery = Get-DeliveryCacheSize; Recycle = Get-RecycleBinSize }'
        '[ordered]@{ Network = Test-Network; Adapter = Get-NetworkAdapterHealth; Security = Get-SecurityStatus }'
        '[ordered]@{ System = Get-SystemInfo; LastUpdate = Get-LastUpdateDate; WinCompTask = Get-ComponentCleanupTask; Memory = Get-MemoryStatus }'
    )
    $pool = [runspacefactory]::CreateRunspacePool(1, $groups.Count)
    $pool.Open()
    $jobs = foreach ($g in $groups) {
        $ps = [powershell]::Create(); $ps.RunspacePool = $pool
        [void]$ps.AddScript({
            param($Core, $Dir, $Lang, $Body)
            $ProgressPreference = 'SilentlyContinue'
            Import-Module $Core -Force -DisableNameChecking
            Initialize-Language -Directory $Dir -Code $Lang
            & ([scriptblock]::Create($Body))
        }).AddArgument($CorePath).AddArgument($LangDir).AddArgument($LangCode).AddArgument($g)
        @{ PS = $ps; Handle = $ps.BeginInvoke() }
    }
    $all = [ordered]@{}
    foreach ($j in $jobs) {
        try { foreach ($o in $j.PS.EndInvoke($j.Handle)) { if ($o -is [Collections.IDictionary]) { foreach ($k in $o.Keys) { $all[$k] = $o[$k] } } } }
        catch { } finally { $j.PS.Dispose() }
    }
    $pool.Close(); $pool.Dispose()
    [pscustomobject]$all
}

function Start-Refresh([string]$Title) {
    if (-not $Title) { $Title = T 'status.refreshing' }
    Invoke-Background -Title $Title -Work $script:RefreshWork -Done { param($r) Update-FromRefresh $r; if ($r) { Add-Log $script:Ui.HeroTitle.Text 'ok' } }
}

$script:CleanWork = {
    param($Notify, $P)
    $before = Get-FreeSpace
    $count = 0; $bytes = [double]0
    $svc = $false
    if ($P.Keys -contains 'WUCache') { $svc = Stop-UpdateServices -Notify $Notify }
    try {
        foreach ($t in Get-CleanupTargets) {
            if ($P.Keys -notcontains $t.Key) { continue }
            $r = Invoke-CleanupTarget -Target $t -Apply -Notify $Notify
            $count += $r.Count; $bytes += $r.Bytes
        }
    } finally { if ($svc) { Start-UpdateServices -Notify $Notify } }   # also on an error or Stop
    if ($P.Keys -contains 'Delivery')   { $r = Clear-DeliveryCache -Notify $Notify; $count += $r.Count; $bytes += $r.Bytes }
    if ($P.Keys -contains 'RecycleBin') { $r = Clear-RecycleBinSafe -Notify $Notify; $count += $r.Count; $bytes += $r.Bytes }
    if ($P.Dns) { Clear-DnsCache -Notify $Notify | Out-Null }
    if ($P.Check) { $c = Test-ComponentStore -Notify $Notify } else { $c = $null }
    [pscustomobject]@{ Ok = $true; Count = $count; Bytes = $bytes; Check = $c }
}

$script:DeepWork = {
    param($Notify, $P)
    $count = 0; $bytes = [double]0
    $svc = Stop-UpdateServices -Notify $Notify
    try {
        foreach ($t in Get-CleanupTargets) { $r = Invoke-CleanupTarget -Target $t -Apply -Notify $Notify; $count += $r.Count; $bytes += $r.Bytes }
    } finally { if ($svc) { Start-UpdateServices -Notify $Notify } }   # also on an error or Stop
    $r = Clear-DeliveryCache -Notify $Notify; $count += $r.Count; $bytes += $r.Bytes
    Clear-DnsCache -Notify $Notify | Out-Null
    $check = Test-ComponentStore -Notify $Notify
    $repair = $null
    if ($check.Healthy -eq $false) { $repair = Repair-ComponentStore -Notify $Notify }
    $sfc = Invoke-Sfc -Mode scannow -Notify $Notify
    # Old update files are removed only from a healthy (or freshly repaired) store
    $comp = $null
    if ($check.Healthy -or ($repair -and $repair.Ok)) { $comp = Invoke-ComponentCleanup -Notify $Notify; $bytes += $comp.Bytes }
    $vol = Test-VolumeHealth -Notify $Notify
    foreach ($v in Get-VolumeInfo) { if ($v.Media -eq 'SSD') { Invoke-Optimize -Letter $v.Letter -Notify $Notify | Out-Null } }
    $net = Test-Network
    if ($net.Status -eq 'OK') { Send-Progress $Notify (T 'msg.net.ok') 'ok' } else { Send-Progress $Notify (T 'msg.net.bad' (T "net.state.$($net.Status)")) 'warn' }
    [pscustomobject]@{ Count = $count; Bytes = $bytes; Check = $check; Repair = $repair; Sfc = $sfc; Comp = $comp; Volume = $vol; Network = $net }
}

# =============================================================================
#  Window construction
# =============================================================================
function New-MainWindow {
    $script:Initializing = $true
    $pal = Get-Palette
    $script:Palette = $pal
    $x = $script:XamlTemplate.Replace('@AppName@', $script:AppName)
    foreach ($k in $pal.Keys) { $x = $x.Replace("@$k@", $pal[$k]) }
    $x = [regex]::Replace($x, '\[\[([A-Za-z0-9_.]+)\]\]', [Text.RegularExpressions.MatchEvaluator]{
        param($m) [Security.SecurityElement]::Escape((T $m.Groups[1].Value))
    })

    [xml]$doc = $x
    $script:Win = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $doc))

    # Named elements. Names are read from the XAML text: XmlNode.Name can return
    # the tag name instead of x:Name. Template-internal names resolve to null.
    $script:Ui = @{}
    foreach ($m in [regex]::Matches($x, 'x:Name="([^"]+)"')) {
        $n = $m.Groups[1].Value
        if (-not $script:Ui.ContainsKey($n)) { $el = $script:Win.FindName($n); if ($null -ne $el) { $script:Ui[$n] = $el } }
    }

    # App icon (window, taskbar, sidebar). Missing assets are not fatal.
    try {
        $icoPath = Join-Path $script:Root 'assets\WinCare.ico'
        $pngPath = Join-Path $script:Root 'assets\icon-256.png'
        if (Test-Path -LiteralPath $icoPath) {
            $script:Win.Icon = [System.Windows.Media.Imaging.BitmapFrame]::Create((New-Object Uri $icoPath))
        }
        if (Test-Path -LiteralPath $pngPath) {
            $bi = New-Object System.Windows.Media.Imaging.BitmapImage
            $bi.BeginInit(); $bi.CacheOption = 'OnLoad'; $bi.UriSource = New-Object Uri $pngPath; $bi.EndInit()
            $script:Ui.LogoImage.Source = $bi
        }
    } catch { }

    if ($script:Bounds) {
        $script:Win.WindowStartupLocation = 'Manual'
        $script:Win.Left = $script:Bounds.Left; $script:Win.Top = $script:Bounds.Top
        $script:Win.Width = $script:Bounds.Width; $script:Win.Height = $script:Bounds.Height
        if ($script:Bounds.Max) { $script:Win.WindowState = 'Maximized' }
    }

    $script:Win.Add_SourceInitialized({
        try {
            $h = (New-Object System.Windows.Interop.WindowInteropHelper($script:Win)).Handle
            $dark = [int]$(if ($script:IsDark) { 1 } else { 0 })
            [void][WcDwm]::DwmSetWindowAttribute($h, 20, [ref]$dark, 4)          # immersive dark title bar
            $c = [System.Windows.Media.ColorConverter]::ConvertFromString($script:Palette.Bg)
            $colorRef = [int]($c.R) -bor ([int]($c.G) -shl 8) -bor ([int]($c.B) -shl 16)
            [void][WcDwm]::DwmSetWindowAttribute($h, 35, [ref]$colorRef, 4)      # caption color = background
        } catch { }
        try {
            $t = Get-RelaunchTarget
            [WcTaskbar]::Set($h, 'borasavkar.WinCare', $t.Command, $script:AppName, $t.Icon)
        } catch { Add-Log "Taskbar pin properties: $($_.Exception.Message)" 'warn' }
    })

    # Logs survive rebuilds
    if (-not $script:LogStore) { $script:LogStore = New-Object System.Collections.Generic.List[object] }
    $script:LogItems = New-Object System.Collections.ObjectModel.ObservableCollection[object]
    $script:Ui.ListLog.ItemsSource = $script:LogItems
    $old = $script:LogStore.ToArray(); $script:LogStore.Clear()   # @() on a List[object] throws in PS 5.1
    foreach ($e in $old) { Add-Log $e.Text $e.Kind }

    # Navigation
    $script:Pages = [ordered]@{
        NavOverview = 'PageOverview'; NavCleanup = 'PageCleanup'; NavHealth = 'PageHealth'; NavDisks = 'PageDisks'
        NavNetwork = 'PageNetwork'; NavPerformance = 'PagePerformance'; NavActivity = 'PageActivity'; NavSettings = 'PageSettings'
    }
    foreach ($n in $script:Pages.Keys) {
        $script:Ui[$n].Add_Checked({ param($s, $e) Show-Page $s.Name })
    }
    $script:Ui.TileClean.Add_Click({ $script:Ui.NavCleanup.IsChecked = $true })
    $script:Ui.TileDisks.Add_Click({ $script:Ui.NavDisks.IsChecked = $true })
    $script:Ui.TileProtect.Add_Click({ $script:Ui.NavHealth.IsChecked = $true })
    $script:Ui.TileNet.Add_Click({ $script:Ui.NavNetwork.IsChecked = $true })

    # Dialog
    $script:Ui.DlgOk.Add_Click({ Close-Dialog $true })
    $script:Ui.DlgCancel.Add_Click({ Close-Dialog $false })
    $script:Win.Add_PreviewKeyDown({
        param($s, $e)
        if ($script:Ui.Dialog.Visibility -ne 'Visible') { return }
        if ($e.Key -eq 'Escape') { Close-Dialog $false; $e.Handled = $true }
        elseif ($e.Key -eq 'Return') {
            $cancel = ($script:Ui.DlgCancel.Visibility -eq 'Visible' -and $script:Ui.DlgCancel.IsKeyboardFocused)
            Close-Dialog (-not $cancel); $e.Handled = $true
        }
    })

    Register-Handlers

    # Settings page
    $script:LangButtons = New-Object System.Collections.Generic.List[object]
    $style = $script:Win.FindResource('Choice')
    foreach ($l in (Get-AvailableLanguages -Directory $script:LangDir)) {
        $rb = New-Object System.Windows.Controls.RadioButton
        $rb.Style = $style; $rb.GroupName = 'lang'; $rb.Tag = $l.Code
        $rb.Content = if ($l.NativeName -and $l.NativeName -ne $l.Name) { "$($l.NativeName)  ($($l.Name))" } else { $l.Name }
        $rb.IsChecked = ($l.Code -eq $script:Settings.Language)
        $rb.Add_Checked({ param($s, $e)
            if ($script:Initializing -or $s.Tag -eq $script:Settings.Language) { return }
            $script:Settings.Language = [string]$s.Tag; Save-Settings; Request-Rebuild
        })
        [void]$script:Ui.LangPanel.Children.Add($rb)
        $script:LangButtons.Add($rb)
    }
    switch ($script:Settings.Theme) { 'light' { $script:Ui.ThemeLight.IsChecked = $true } 'dark' { $script:Ui.ThemeDark.IsChecked = $true } default { $script:Ui.ThemeSystem.IsChecked = $true } }
    foreach ($pair in @(@('ThemeSystem','system'), @('ThemeLight','light'), @('ThemeDark','dark'))) {
        $script:Ui[$pair[0]].Tag = $pair[1]
        $script:Ui[$pair[0]].Add_Checked({ param($s, $e)
            if ($script:Initializing -or $s.Tag -eq $script:Settings.Theme) { return }
            $script:Settings.Theme = [string]$s.Tag; Save-Settings; Request-Rebuild
        })
    }
    $script:Ui.TxtProject.Text = $script:ProjectUrl
    $script:Ui.TxtProject.Add_MouseLeftButtonUp({ try { Start-Process $script:ProjectUrl } catch { } })

    # Cleanup items + pump
    New-CleanupItems
    $script:Timer = New-Object System.Windows.Threading.DispatcherTimer
    $script:Timer.Interval = [TimeSpan]::FromMilliseconds(100)
    $script:Timer.Add_Tick({ Invoke-Pump })
    $script:Timer.Start()

    $script:Win.Add_Closing({
        try { [WcTaskbar]::Clear((New-Object System.Windows.Interop.WindowInteropHelper($script:Win)).Handle) } catch { }
        $script:Bounds = @{ Left = $script:Win.RestoreBounds.Left; Top = $script:Win.RestoreBounds.Top
                            Width = $script:Win.RestoreBounds.Width; Height = $script:Win.RestoreBounds.Height
                            Max = ($script:Win.WindowState -eq 'Maximized') }
    })
    $script:Win.Add_Closed({
        try { $script:Timer.Stop() } catch { }
        if ($script:Job) { try { $script:Job.Stop(); $script:Job.Dispose() } catch { } ; $script:Job = $null; $script:Shared.Busy = $false }
    })

    if ($script:ReturnToSettings) { $script:Ui.NavSettings.IsChecked = $true; $script:ReturnToSettings = $false }
    $script:Initializing = $false
    Update-CleanupTotal
}

function Register-Screenshots {
    if (-not (Test-Path -LiteralPath $ScreenshotDir)) { New-Item -ItemType Directory -Path $ScreenshotDir -Force | Out-Null }
    if ($Width -gt 0) { $script:Win.Width = $Width }
    if ($Height -gt 0) { $script:Win.WindowStartupLocation = 'Manual'; $script:Win.Top = 0; $script:Win.MaxHeight = 6000; $script:Win.Height = $Height }
    $script:ShotPages = @($CapturePages.Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    $script:ShotIndex = -1; $script:ShotWait = 0
    $script:ShotTimer = New-Object System.Windows.Threading.DispatcherTimer
    $script:ShotTimer.Interval = [TimeSpan]::FromMilliseconds(700)
    $script:ShotTimer.Add_Tick({
        if ((-not $script:LastData -or $script:Shared.Busy) -and $script:ShotWait -lt 150) { $script:ShotWait++; return }
        if ($script:ShotIndex -ge 0) {
            $pg = $script:ShotPages[$script:ShotIndex]
            $name = '{0}-{1}-{2}.png' -f $script:Settings.Language, $script:Settings.Theme, ($pg -replace '^Nav', '' -replace '[^A-Za-z0-9]', '-').ToLowerInvariant()
            Save-WindowImage (Join-Path $ScreenshotDir $name)
            # Text dump of the run-history lines, for automated checks
            $lines = foreach ($k in $script:HistoryKeys) { if ($script:Ui["Hist$k"]) { "{0,-17} {1}" -f $k, $script:Ui["Hist$k"].Text } }
            [IO.File]::WriteAllLines((Join-Path $ScreenshotDir ($name -replace '\.png$', '-history.txt')), [string[]]$lines, (New-Object Text.UTF8Encoding($true)))
            if ($script:ShotIndex -eq 0) {
                $hw = (New-Object System.Windows.Interop.WindowInteropHelper($script:Win)).Handle
                $tb = foreach ($pid2 in 5, 2, 4, 3) { '{0} = {1}' -f @{ 5 = 'AppUserModel.ID'; 2 = 'RelaunchCommand'; 4 = 'RelaunchDisplayName'; 3 = 'RelaunchIcon' }[$pid2], [WcTaskbar]::Get($hw, $pid2) }
                [IO.File]::WriteAllLines((Join-Path $ScreenshotDir 'taskbar-properties.txt'), [string[]]$tb, (New-Object Text.UTF8Encoding($true)))
            }
        }
        $script:ShotIndex++
        if ($script:ShotIndex -ge $script:ShotPages.Count) { $script:ShotTimer.Stop(); $script:Rebuild = $false; $script:Win.Close(); return }
        if ($script:ShotIndex -gt 0 -and $script:ShotPages[$script:ShotIndex - 1] -eq 'Live') { Set-Busy $false 'Ready' }
        $next = $script:ShotPages[$script:ShotIndex]
        if ($next -eq 'Live') { Show-LiveDemo }
        elseif ($next -eq 'PerfCheck') { $script:Ui.NavPerformance.IsChecked = $true; Start-GameCheck }
        elseif ($next -eq 'NetDiag') { $script:Ui.NavNetwork.IsChecked = $true; Start-NetDiag }
        elseif ($next.StartsWith('Task:', [StringComparison]::Ordinal)) { Show-Task $next.Substring(5) }   # as the Show button does
        else { $script:Ui[$next].IsChecked = $true }
    })
    $script:Win.Add_ContentRendered({ $script:ShotTimer.Start() })
}

function Show-LiveDemo {
    # Screenshot mode only: shows the live panel with sample output (nothing is run)
    Set-Busy $true ''
    Start-LiveSection 'DISM /Online /Cleanup-Image /RestoreHealth'
    $script:LiveStart = (Get-Date).AddSeconds(-252)
    $script:Ui.LiveTime.Text = '04:12'
    foreach ($l in 'Deployment Image Servicing and Management tool', 'Version: 10.0.26100.1', 'Image Version: 10.0.26300.9550') { Add-LiveLine $l }
    Set-LivePercent 42 '[=====================42.0%                          ]'
}

function Save-WindowImage([string]$Path) {
    $script:Win.UpdateLayout()
    $c = $script:Win.Content; $w = [int]$c.ActualWidth; $h = [int]$c.ActualHeight
    $dv = New-Object System.Windows.Media.DrawingVisual; $dc = $dv.RenderOpen()
    $dc.DrawRectangle($script:Win.Background, $null, (New-Object System.Windows.Rect 0, 0, $w, $h))
    # 1:1 mapping: by default a VisualBrush scales the visual's full bounds, including
    # parts that overflow the window (clipped on screen), which squashed the image.
    $vb = New-Object System.Windows.Media.VisualBrush $c
    $vb.Stretch = 'None'; $vb.AlignmentX = 'Left'; $vb.AlignmentY = 'Top'
    $vb.ViewboxUnits = 'Absolute'; $vb.Viewbox = New-Object System.Windows.Rect 0, 0, $w, $h
    $vb.ViewportUnits = 'Absolute'; $vb.Viewport = New-Object System.Windows.Rect 0, 0, $w, $h
    $dc.DrawRectangle($vb, $null, (New-Object System.Windows.Rect 0, 0, $w, $h))
    $dc.Close()
    $bmp = New-Object System.Windows.Media.Imaging.RenderTargetBitmap $w, $h, 96, 96, ([System.Windows.Media.PixelFormats]::Pbgra32)
    $bmp.Render($dv)
    $enc = New-Object System.Windows.Media.Imaging.PngBitmapEncoder
    $enc.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($bmp))
    $fs = [IO.File]::Create($Path); try { $enc.Save($fs) } finally { $fs.Close() }
}

function Get-RelaunchTarget {
    # Pin target: WinCare.exe when it exists (release), WinCare.bat when running from source
    $exe = Join-Path $script:Root 'WinCare.exe'
    if (Test-Path -LiteralPath $exe) { return @{ Command = "`"$exe`""; Icon = "$exe,0" } }
    $bat = Join-Path $script:Root 'WinCare.bat'
    @{ Command = "`"$bat`""; Icon = "$(Join-Path $script:Root 'assets\WinCare.ico'),0" }
}

# Results and inputs shown on the pages, kept when the window is rebuilt for a
# new language or theme. Result texts are in the old language, so they are kept
# only when the language stays the same.
$script:KeepTexts  = @('TxtCheckState','TxtScanState','TxtVerifyState','TxtWmiState','TxtAppsState','TxtRepairState','TxtSfcState',
                       'TxtScanFileState','TxtWmiFixState','TxtCompState','TxtFsState','TxtOptState','TxtChkState','TxtWinsockState','TxtIpState')
$script:KeepInputs = @('TxtScanPath')
$script:KeepChecks = @('ChkDefrag','ChkModeF','ChkModeR','ChkModeFrx')

function Save-PageState {
    $st = @{ Lang = $script:Settings.Language; Texts = @{}; Inputs = @{}; Checks = @{}; FsFix = $script:Ui.BtnFsFix.Visibility }
    foreach ($n in $script:KeepTexts)  { if ($script:Ui[$n]) { $st.Texts[$n]  = $script:Ui[$n].Text } }
    foreach ($n in $script:KeepInputs) { if ($script:Ui[$n]) { $st.Inputs[$n] = $script:Ui[$n].Text } }
    foreach ($n in $script:KeepChecks) { if ($script:Ui[$n]) { $st.Checks[$n] = $script:Ui[$n].IsChecked } }
    $script:PageState = $st
}

function Restore-PageState {
    $st = $script:PageState; $script:PageState = $null
    if (-not $st) { return }
    foreach ($n in $st.Inputs.Keys) { if ($script:Ui[$n]) { $script:Ui[$n].Text = $st.Inputs[$n] } }
    foreach ($n in $st.Checks.Keys) { if ($script:Ui[$n]) { $script:Ui[$n].IsChecked = $st.Checks[$n] } }
    if ($st.Lang -eq $script:Settings.Language) {
        foreach ($n in $st.Texts.Keys) { if ($script:Ui[$n] -and $st.Texts[$n]) { $script:Ui[$n].Text = $st.Texts[$n] } }
        $script:Ui.BtnFsFix.Visibility = $st.FsFix
    }
}

function Request-Rebuild {
    Save-PageState
    $script:Rebuild = $true
    $script:ReturnToSettings = $true
    $script:Win.Close()
}

# =============================================================================
#  Event handlers
# =============================================================================
function Register-Handlers {
    $u = $script:Ui

    $u.BtnLiveToggle.Add_Click({
        $script:LiveHidden = -not $script:LiveHidden
        $script:Ui.LivePanel.Visibility = if ($script:LiveHidden) { 'Collapsed' } else { 'Visible' }
        $script:Ui.BtnLiveToggle.Content = if ($script:LiveHidden) { T 'live.show' } else { T 'live.hide' }
    })

    $u.BtnStop.Add_Click({
        $ap = $script:ActiveProc
        if ($ap -and -not $ap.Stoppable) {
            # DISM /RestoreHealth, sfc /scannow, chkdsk... change system files: let them finish
            Show-Dialog -Title (T 'stop.blocked.title') -Text (T 'stop.blocked.text' $ap.Command)
            return
        }
        if ($ap) { try { Stop-Process -Id $ap.Pid -Force -ErrorAction Stop } catch { } }
        $script:ActiveProc = $null
        if ($script:Job) { try { $script:Job.Stop() } catch { }; $script:Stopped = $true; Add-Log (T 'status.stopped') 'warn'; $script:Shared.Done = $true }
    })

    $u.BtnQuick.Add_Click({
        $keys = @{}; foreach ($i in $script:CleanItems) { if ($i.Key -ne 'RecycleBin') { $keys[$i.Key] = $true } }
        $keys['Dns'] = $true; $keys['Check'] = $true
        Invoke-Background -Title (T 'quick.running') -Work $script:CleanWork -Params $keys -Done {
            param($r)
            if (-not $r) { return }
            Save-Run 'Cleanup' $true; Save-Run 'Dns' $true; Save-Run 'QuickCare' $true
            if ($r.Check) { Save-Run 'CheckHealth' $r.Check.Healthy }
            Add-Log (T 'quick.done' (Format-Size $r.Bytes) $r.Count) 'ok'
            $chk = if ($r.Check.Healthy -eq $false) { T 'quick.done.checkbad' } else { T 'quick.done.checkok' }
            Show-Dialog -Title (T 'quick.done.title') -Text ((T 'quick.done' (Format-Size $r.Bytes) $r.Count) + "`n`n" + $chk)
            Start-Refresh
        }
    })

    $u.BtnDeep.Add_Click({
        Confirm-Action (T 'deep.confirm.title') (T 'deep.confirm.text') (T 'deep.confirm.ok') {
            Invoke-Background -Title (T 'deep.running') -Work $script:DeepWork -Done {
                param($r)
                if (-not $r) { return }
                $lines = @(
                    (T 'deep.result.space' (Format-Size $r.Bytes))
                    (T 'deep.result.store' $(if ($r.Check.Healthy -ne $false) { T 'result.ok' } elseif ($r.Repair.Ok) { T 'result.repaired' } else { T 'result.problem' }))
                    (T 'deep.result.sfc'   $(if ($r.Sfc.Ok) { T 'result.ok' } else { T 'result.problem' }))
                    (T 'deep.result.updates' $(if ($r.Comp -and $r.Comp.Ok) { T 'result.cleaned' } elseif ($r.Comp) { T 'result.problem' } else { T 'result.skipped' }))
                    (T 'deep.result.disk'  $(if ($r.Volume.Clean -ne $false) { T 'result.ok' } else { T 'result.problem' }))
                    (T 'deep.result.net'   (T "net.state.$($r.Network.Status)"))
                )
                Save-Run 'Cleanup' $true; Save-Run 'Dns' $true; Save-Run 'DeepCare' $true
                if ($r.Check)  { Save-Run 'CheckHealth' $r.Check.Healthy }
                if ($r.Repair) { Save-Run 'RestoreHealth' $r.Repair.Ok }
                if ($r.Sfc)    { Save-Run 'SfcScan' $r.Sfc.Ok }
                if ($r.Comp)   { Save-Run 'ComponentCleanup' $r.Comp.Ok }
                if ($r.Volume) { Save-Run 'VolumeScan' $r.Volume.Clean }
                Save-Run 'Optimize' $true
                Add-Log (T 'deep.done') 'ok'
                Show-Dialog -Title (T 'deep.done') -Text ($lines -join "`n")
                Start-Refresh
            }
        }
    })

    $u.BtnRemeasure.Add_Click({ Start-Refresh (T 'cleanup.measuring') })

    $u.BtnClean.Add_Click({
        $keys = @{}; foreach ($i in $script:CleanItems) { if ($i.Selected) { $keys[$i.Key] = $true } }
        if ($keys.Count -eq 0) { return }
        $run = {
            $k = @{}; foreach ($i in $script:CleanItems) { if ($i.Selected) { $k[$i.Key] = $true } }
            Invoke-Background -History 'Cleanup' -Title (T 'cleanup.running') -Work $script:CleanWork -Params $k -Done {
                param($r)
                if (-not $r) { return }
                Show-Dialog -Title (T 'cleanup.done.title') -Text (T 'cleanup.done.text' (Format-Size $r.Bytes) $r.Count)
                Start-Refresh (T 'cleanup.measuring')
            }
        }
        if ($keys.ContainsKey('RecycleBin')) {
            $rb = $script:CleanItems | Where-Object { $_.Key -eq 'RecycleBin' } | Select-Object -First 1
            Confirm-Action (T 'recycle.confirm.title') (T 'recycle.confirm.text' (Format-Size $rb.Bytes)) (T 'recycle.confirm.ok') $run
        } else { & $run }
    })

    $u.BtnCheck.Add_Click({
        Invoke-Background -History 'CheckHealth' -Title (T 'msg.check.running') -Work { param($n,$p) Test-ComponentStore -Notify $n } -Done {
            param($r) if (-not $r) { return }
            $script:Ui.TxtCheckState.Text = if ($r.Healthy) { T 'health.check.ok' } else { T 'health.check.bad' $r.Code }
        }
    })
    $u.BtnScan.Add_Click({
        Invoke-Background -History 'ScanHealth' -Title (T 'msg.scan.running') -Work { param($n,$p) Invoke-ScanHealth -Notify $n } -Done {
            param($r) if (-not $r) { return }
            $script:Ui.TxtScanState.Text = if ($r.Healthy) { T 'health.scan.ok' } else { T 'health.scan.bad' }
        }
    })
    $u.BtnRepair.Add_Click({
        Confirm-Action (T 'repair.confirm.title') (T 'repair.confirm.text') (T 'action.repair') {
            Invoke-Background -History 'RestoreHealth' -Title (T 'msg.repair.running') -Work { param($n,$p) Repair-ComponentStore -Notify $n } -Done {
                param($r) if (-not $r) { return }
                $script:Ui.TxtRepairState.Text = if ($r.Ok) { T 'health.repair.ok' } else { T 'health.repair.bad' $r.Code }
            }
        }
    })
    $u.BtnSfc.Add_Click({
        Invoke-Background -History 'SfcScan' -Title (T 'msg.sfc.running') -Work { param($n,$p) Invoke-Sfc -Mode scannow -Notify $n } -Done {
            param($r) if (-not $r) { return }
            $script:Ui.TxtSfcState.Text = if ($r.Ok) { T 'health.sfc.ok' } else { T 'health.sfc.bad' $r.Code }
        }
    })
    $u.BtnApps.Add_Click({
        Invoke-Background -History 'Apps' -Title (T 'msg.apps.running') -Work { param($n,$p) Get-OutdatedApps } -Done {
            param($r) if (-not $r) { return }
            $script:Ui.TxtAppsState.Text =
                if (-not $r.Supported) { T 'health.apps.nowinget' }
                elseif ($r.TimedOut)   { T 'health.apps.timeout' }
                elseif ($r.Count -gt 0) { T 'health.apps.some' $r.Count }
                else { T 'health.apps.none' }
            Add-Log $script:Ui.TxtAppsState.Text $(if ($r.Count -gt 0) { 'warn' } else { 'ok' })
        }
    })
    $u.BtnAnalyze.Add_Click({
        Invoke-Background -Title (T 'msg.analyze.running') -Work { param($n,$p) Get-ComponentStoreAnalysis -Notify $n } -Done {
            param($r)
            $lines = @($r | Where-Object { $_ })
            # DISM often keeps reporting a few reclaimable packages that cleanup cannot remove
            $script:Ui.TxtCompState.Text = if ($lines.Count) { ($lines -join "`n") + "`n`n" + (T 'health.comp.note') } else { '' }
        }
    })
    $u.BtnComp.Add_Click({
        Confirm-Action (T 'comp.confirm.title') (T 'comp.confirm.text') (T 'action.clean') {
            Invoke-Background -History 'ComponentCleanup' -Title (T 'msg.comp.running') -Work { param($n,$p) Invoke-ComponentCleanup -Notify $n } -Done {
                param($r) if (-not $r) { return }
                $script:Ui.TxtCompState.Text = if (-not $r.Ok) { T 'msg.comp.bad' $r.Code }
                                               elseif ($r.Bytes -ge 1MB) { T 'msg.comp.ok' (Format-Size $r.Bytes) }
                                               else { T 'msg.comp.none' }
            }
        }
    })

    $u.BtnFsScan.Add_Click({
        Invoke-Background -History 'VolumeScan' -Title (T 'msg.vol.running' $env:SystemDrive.TrimEnd(':')) -Work { param($n,$p) Test-VolumeHealth -Notify $n } -Done {
            param($r) if (-not $r) { return }
            if ($r.Clean -eq $true) { $script:Ui.TxtFsState.Text = T 'disks.fs.ok'; $script:Ui.BtnFsFix.Visibility = 'Collapsed' }
            elseif ($r.Clean -eq $false) { $script:Ui.TxtFsState.Text = T 'disks.fs.bad'; $script:Ui.BtnFsFix.Visibility = 'Visible' }
            else { $script:Ui.TxtFsState.Text = T 'disks.fs.fail' }
        }
    })
    $u.BtnFsFix.Add_Click({
        Confirm-Action (T 'spotfix.confirm.title') (T 'spotfix.confirm.text') (T 'spotfix.confirm.ok') {
            Invoke-Background -Title (T 'disks.fs.fix') -Work { param($n,$p) Repair-VolumeSpotFix -Notify $n } -Done {
                param($r)
                $x = @($r)[-1]
                if ($x -and $x.Ok) { $script:Ui.TxtFsState.Text = T 'disks.fs.scheduled'; $script:Ui.BtnFsFix.Visibility = 'Collapsed' }
                else { $script:Ui.TxtFsState.Text = T 'msg.spotfix.fail' $(if ($x) { $x.Error } else { '' }) }
            }
        }
    })
    $u.BtnOptimize.Add_Click({
        $p = @{ Defrag = [bool]$script:Ui.ChkDefrag.IsChecked }
        Invoke-Background -History 'Optimize' -Title (T 'msg.opt.running') -Params $p -Work {
            param($n, $p)
            $res = @(); foreach ($v in Get-VolumeInfo) { $res += Invoke-Optimize -Letter $v.Letter -Defrag:$p.Defrag -Notify $n }; $res
        } -Done {
            param($r)
            $ssd = @($r | Where-Object { $_.Action -eq 'trim' -and $_.Ok }).Count
            $hdd = @($r | Where-Object { $_.Action -eq 'defrag' -and $_.Ok }).Count
            $script:Ui.TxtOptState.Text = T 'disks.opt.done' $ssd $hdd
            Add-Log $script:Ui.TxtOptState.Text 'ok'
        }
    })

    $u.BtnNetCheck.Add_Click({
        Invoke-Background -Title (T 'net.checking') -Work { param($n,$p) Test-Network } -Done { param($r) if ($r) { Update-Network $r; Add-Log (T "net.state.$($r.Status)") $(if ($r.Status -eq 'OK') { 'ok' } else { 'warn' }) } }
    })
    $u.BtnDns.Add_Click({ Invoke-Background -History 'Dns' -Title (T 'net.dns') -Work { param($n,$p) Clear-DnsCache -Notify $n } })
    $u.BtnAdapter.Add_Click({
        Confirm-Action (T 'adapter.confirm.title') (T 'adapter.confirm.text') (T 'action.restart') {
            Invoke-Background -History 'Adapter' -Title (T 'net.adapter') -Work { param($n,$p) Restart-NetworkAdapter -Notify $n; Test-Network } -Done {
                param($r) $last = @($r)[-1]; if ($last -and $last.PSObject.Properties['Status']) { Update-Network $last }
            }
        }
    })

    $u.BtnVerify.Add_Click({
        Invoke-Background -History 'SfcVerify' -Title (T 'msg.verify.running') -Work { param($n,$p) Invoke-Sfc -Mode verifyonly -Notify $n } -Done {
            param($r) if (-not $r) { return }
            $script:Ui.TxtVerifyState.Text = if ($r.Ok) { T 'health.verify.ok' } else { T 'health.verify.bad' $r.Code }
        }
    })
    $u.BtnWmi.Add_Click({
        Invoke-Background -History 'WmiVerify' -Title (T 'msg.wmi.running') -Work { param($n,$p) Test-WmiRepository -Notify $n } -Done {
            param($r) if (-not $r) { return }
            $script:Ui.TxtWmiState.Text = if ($r.Consistent) { T 'health.wmi.ok' } else { T 'health.wmi.bad' $r.Code }
        }
    })
    $u.BtnWmiFix.Add_Click({
        Confirm-Action (T 'wmifix.confirm.title') (T 'wmifix.confirm.text') (T 'action.repair') {
            Invoke-Background -History 'WmiSalvage' -Title (T 'msg.wmifix.running') -Work { param($n,$p) Repair-WmiRepository -Notify $n } -Done {
                param($r) if (-not $r) { return }
                $script:Ui.TxtWmiFixState.Text = if ($r.Ok) { T 'msg.wmifix.ok' } else { T 'msg.wmifix.bad' $r.Code }
            }
        }
    })
    $u.BtnBrowse.Add_Click({
        $dlg = New-Object Microsoft.Win32.OpenFileDialog
        $dlg.InitialDirectory = Join-Path $env:SystemRoot 'System32'
        $dlg.Filter = (T 'health.scanfile.filter') + '|*.dll;*.exe;*.sys;*.ocx;*.cpl;*.mui|*.*|*.*'
        if ($dlg.ShowDialog($script:Win)) { $script:Ui.TxtScanPath.Text = $dlg.FileName }
    })
    $u.BtnScanFile.Add_Click({
        $path = $script:Ui.TxtScanPath.Text.Trim().Trim('"')
        if (-not $path -or -not (Test-Path -LiteralPath $path -PathType Leaf)) { $script:Ui.TxtScanFileState.Text = T 'msg.scanfile.missing' $path; return }
        Invoke-Background -History 'ScanFile' -Title (T 'msg.scanfile.running') -Params @{ Path = $path } -Work { param($n,$p) Invoke-SfcScanFile -Path $p.Path -Notify $n } -Done {
            param($r) if (-not $r) { return }
            $script:Ui.TxtScanFileState.Text = if ($r.Ok) { T 'msg.scanfile.ok' $r.Path } else { T 'msg.scanfile.bad' $r.Path $r.Code }
        }
    })
    foreach ($m in 'ChkModeF', 'ChkModeR', 'ChkModeFrx') { $u[$m].Add_Checked({ Update-ChkPreview }) }
    $u.BtnChkdsk.Add_Click({
        $d = if ($script:SelectedDrive) { $script:SelectedDrive } else { $env:SystemDrive.TrimEnd(':') }
        $mode = Get-ChkMode
        $isSys = ($d -ieq $env:SystemDrive.TrimEnd(':'))
        $text = if ($isSys) { T 'chkdsk.confirm.system' $script:Ui.TxtChkCmd.Text } else { T 'chkdsk.confirm.data' $script:Ui.TxtChkCmd.Text $d }
        if ($mode -ne 'f') { $text += "`n`n" + (T 'chkdsk.confirm.slow') }
        Confirm-Action (T 'chkdsk.confirm.title') $text (T 'action.run') {
            $p = @{ Letter = $script:SelectedDrive; Mode = (Get-ChkMode) }
            if (-not $p.Letter) { $p.Letter = $env:SystemDrive.TrimEnd(':') }
            Invoke-Background -History 'Chkdsk' -Title $script:Ui.TxtChkCmd.Text -Params $p -Work { param($n,$p) Invoke-Chkdsk -Letter $p.Letter -Mode $p.Mode -Notify $n } -Done {
                param($r) if (-not $r) { return }
                if ($r.Scheduled) {
                    $script:Ui.TxtChkState.Text = T 'msg.chkdsk.scheduled' $r.Letter
                    Request-Restart (T 'chkdsk.restart.title') (T 'chkdsk.restart.text')
                } else {
                    $script:Ui.TxtChkState.Text = if ($r.Code -le 1) { T 'msg.chkdsk.done' $r.Letter } else { T 'msg.chkdsk.bad' $r.Letter $r.Code }
                }
            }
        }
    })
    $u.BtnWinsock.Add_Click({
        Confirm-Action (T 'netreset.confirm.title') (T 'netreset.confirm.text' 'netsh winsock reset') (T 'action.reset') {
            Invoke-Background -History 'Winsock' -Title 'netsh winsock reset' -Params @{ Part = 'winsock' } -Work { param($n,$p) Reset-NetworkStack -Part $p.Part -Notify $n } -Done {
                param($r) if (-not $r) { return }
                $script:Ui.TxtWinsockState.Text = if ($r.Ok) { T 'msg.netreset.ok' } else { T 'msg.netreset.bad' $r.Code }
                if ($r.Ok) { Request-Restart (T 'netreset.restart.title') (T 'netreset.restart.text') }
            }
        }
    })
    $u.BtnIpReset.Add_Click({
        Confirm-Action (T 'netreset.confirm.title') (T 'netreset.confirm.text' 'netsh int ip reset') (T 'action.reset') {
            Invoke-Background -History 'IpReset' -Title 'netsh int ip reset' -Params @{ Part = 'ip' } -Work { param($n,$p) Reset-NetworkStack -Part $p.Part -Notify $n } -Done {
                param($r) if (-not $r) { return }
                $script:Ui.TxtIpState.Text = if ($r.Ok) { T 'msg.netreset.ok' } else { T 'msg.netreset.bad' $r.Code }
                if ($r.Ok) { Request-Restart (T 'netreset.restart.title') (T 'netreset.restart.text') }
            }
        }
    })
    $u.BtnRecovery.Add_Click({
        Request-Restart (T 'recovery.confirm.title') (T 'recovery.confirm.text') -Recovery
    })

    $u.BtnSpeed.Add_Click({ Start-SpeedTest })
    $u.BtnSpeedOverview.Add_Click({ Start-SpeedTest })

    $u.BtnMemCheck.Add_Click({ Start-MemoryCheck })
    $u.BtnGameCheck.Add_Click({ Start-GameCheck })
    $u.BtnGameOverview.Add_Click({ Start-GameCheck })
    $u.BtnGameDetails.Add_Click({ $script:Ui.NavPerformance.IsChecked = $true })
    $u.BtnAdapterCheck.Add_Click({ Start-AdapterCheck })
    $u.BtnNetDiag.Add_Click({ Start-NetDiag })
    $u.BtnAdapterDetails.Add_Click({
        $script:Ui.NavNetwork.IsChecked = $true
        $script:ScrollTarget = $script:Ui.CardAdapter
        [void]$script:Win.Dispatcher.BeginInvoke([System.Windows.Threading.DispatcherPriority]::Loaded,
            [Action]{ if ($script:ScrollTarget) { $script:ScrollTarget.BringIntoView(); $script:ScrollTarget = $null } })
    })
    $u.ListTasks.AddHandler([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent, [System.Windows.RoutedEventHandler]{
        param($s, $e)
        if ($e.OriginalSource -is [System.Windows.Controls.Button]) { Show-Task $e.OriginalSource.DataContext.Key }
    })
    # Windows' own tools: Memory Diagnostic asks the user itself before restarting
    $u.BtnMemDiag.Add_Click({ try { Start-Process -FilePath (Get-SystemTool 'mdsched.exe') } catch { Add-Log $_.Exception.Message 'error' } })
    $u.BtnGameSettings.Add_Click({ try { Start-Process 'ms-settings:gaming-gamemode' } catch { Add-Log $_.Exception.Message 'error' } })
    # "Close" buttons live inside the list templates; one handler per list
    $closeClick = [System.Windows.RoutedEventHandler]{
        param($s, $e)
        if ($e.OriginalSource -is [System.Windows.Controls.Button]) { Request-CloseApp $e.OriginalSource.DataContext }
    }
    $u.ListMemTop.AddHandler([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent, $closeClick)
    $u.ListGameApps.AddHandler([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent, $closeClick)

    $u.BtnClearLog.Add_Click({ $script:LogItems.Clear(); $script:LogStore.Clear() })
    $u.BtnSaveLog.Add_Click({
        try {
            $desk = [Environment]::GetFolderPath('Desktop'); if (-not $desk) { $desk = $env:USERPROFILE }
            $path = Join-Path $desk ("{0}-report-{1}.txt" -f $script:AppName, (Get-Date -Format 'yyyyMMdd-HHmmss'))
            $sb = New-Object System.Text.StringBuilder
            [void]$sb.AppendLine("$($script:AppName) $($script:AppVersion) - $(T 'report.title')")
            [void]$sb.AppendLine("$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $env:COMPUTERNAME")
            [void]$sb.AppendLine(('-' * 60))
            foreach ($e in $script:LogStore) { [void]$sb.AppendLine(("{0}  {1,-5}  {2}" -f $e.Time, $e.Kind.ToUpper(), $e.Text)) }
            [IO.File]::WriteAllText($path, $sb.ToString(), (New-Object Text.UTF8Encoding($true)))
            Show-Dialog -Title (T 'report.saved') -Text $path
        } catch { Show-Dialog -Title (T 'report.failed') -Text $_.Exception.Message }
    })
}

# =============================================================================
#  Main loop (rebuilds the window on language / theme change)
# =============================================================================
$script:Rebuild = $true
$first = $true
while ($script:Rebuild) {
    $script:Rebuild = $false
    Initialize-Language -Directory $script:LangDir -Code $script:Settings.Language
    New-MainWindow
    if ($first) { Add-Log (T 'app.started' $script:AppVersion) 'info'; $first = $false }
    if ($script:LastData) { Update-FromRefresh $script:LastData }
    if ($script:LastGame) { Update-GameView $script:LastGame }
    if ($script:LastNetDiag) { Update-NetDiagView $script:LastNetDiag }
    Restore-PageState
    $script:Win.Add_ContentRendered({ if (-not $script:LastData) { Start-Refresh } })
    if (-not $script:JumpListTimer) {
        # twice (after 3 and 15 seconds): PowerShell writes its list at an unknown moment
        $script:JumpListTicks = 0
        $script:JumpListTimer = New-Object System.Windows.Threading.DispatcherTimer
        $script:JumpListTimer.Interval = [TimeSpan]::FromSeconds(3)
        $script:JumpListTimer.Add_Tick({
            Reset-JumpList
            $script:JumpListTicks++
            if ($script:JumpListTicks -ge 2) { $script:JumpListTimer.Stop() } else { $script:JumpListTimer.Interval = [TimeSpan]::FromSeconds(12) }
        })
        $script:JumpListTimer.Start()
    }
    if ($ScreenshotDir) { Register-Screenshots }
    [void]$script:Win.ShowDialog()
}
