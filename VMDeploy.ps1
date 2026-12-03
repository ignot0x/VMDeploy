#Requires -Version 5.1
# VMDeploy - GUI zum schnellen Bereitstellen von Windows-Test-VMs auf Hyper-V.
param([switch]$NoElevate)

# ---------------------------------------------------------------- Admin-Rechte
$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    if ($NoElevate) { throw 'VMDeploy benoetigt Administratorrechte.' }
    $path = $PSCommandPath
    $q = Split-Path -Qualifier $path -ErrorAction SilentlyContinue
    if ($q) { $d = Get-PSDrive $q.TrimEnd(':') -ErrorAction SilentlyContinue; if ($d.DisplayRoot) { $path = $path.Replace($q, $d.DisplayRoot) } }
    Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -STA -File `"$path`""
    exit
}

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms
$ErrorActionPreference = 'Stop'
$AppRoot    = $PSScriptRoot
$ModulePath = Join-Path $AppRoot 'VMDeploy.psm1'
$WingetFile = Join-Path $AppRoot 'Software\winget.txt'

function Show-Msg { param($Text, $Icon = 'Information', $Buttons = 'OK') [System.Windows.MessageBox]::Show($Text, 'VMDeploy', $Buttons, $Icon) }

try { Import-Module $ModulePath -Force } catch { Show-Msg "Modul konnte nicht geladen werden:`n$($_.Exception.Message)" 'Error'; exit 1 }
$Cfg = Get-VMDConfig

# ---------------------------------------------------------------- XAML
[xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="VMDeploy – Hyper-V Test-VMs" Width="1220" Height="820" MinWidth="980" MinHeight="640"
        WindowStartupLocation="CenterScreen" FontFamily="Segoe UI" FontSize="13" Background="#F3F4F6">
  <Window.Resources>
    <Style TargetType="Button">
      <Setter Property="Padding" Value="12,5"/>
      <Setter Property="Margin" Value="0,0,6,0"/>
      <Setter Property="MinWidth" Value="70"/>
    </Style>
    <Style x:Key="Primary" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
      <Setter Property="Background" Value="#2563EB"/>
      <Setter Property="Foreground" Value="White"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="BorderBrush" Value="#1D4ED8"/>
      <Setter Property="Padding" Value="14,8"/>
    </Style>
    <Style TargetType="TextBox"><Setter Property="Padding" Value="4,3"/><Setter Property="Margin" Value="0,2,0,6"/></Style>
    <Style TargetType="PasswordBox"><Setter Property="Padding" Value="4,3"/><Setter Property="Margin" Value="0,2,0,6"/></Style>
    <Style TargetType="ComboBox"><Setter Property="Padding" Value="4,3"/><Setter Property="Margin" Value="0,2,0,6"/></Style>
    <Style TargetType="CheckBox"><Setter Property="Margin" Value="0,3,0,3"/></Style>
    <Style TargetType="Label"><Setter Property="Padding" Value="0,4,0,0"/><Setter Property="Foreground" Value="#374151"/></Style>
    <Style TargetType="GroupBox"><Setter Property="Padding" Value="10"/><Setter Property="Margin" Value="0,0,8,0"/><Setter Property="Background" Value="White"/></Style>
    <Style TargetType="DataGrid">
      <Setter Property="AutoGenerateColumns" Value="False"/><Setter Property="IsReadOnly" Value="True"/>
      <Setter Property="HeadersVisibility" Value="Column"/><Setter Property="GridLinesVisibility" Value="Horizontal"/>
      <Setter Property="HorizontalGridLinesBrush" Value="#E5E7EB"/><Setter Property="RowHeight" Value="26"/>
      <Setter Property="Background" Value="White"/><Setter Property="BorderBrush" Value="#D1D5DB"/>
      <Setter Property="CanUserAddRows" Value="False"/>
    </Style>
  </Window.Resources>
  <Grid Margin="10">
    <Grid.RowDefinitions>
      <RowDefinition Height="*"/>
      <RowDefinition Height="5"/>
      <RowDefinition Height="190"/>
      <RowDefinition Height="Auto"/>
    </Grid.RowDefinitions>

    <TabControl Grid.Row="0" x:Name="Tabs">
      <!-- ======================= VMs ======================= -->
      <TabItem Header="  VMs bereitstellen  ">
        <Grid Margin="8">
          <Grid.ColumnDefinitions><ColumnDefinition Width="340"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
          <GroupBox Header="Neue VM" Grid.Column="0">
            <ScrollViewer VerticalScrollBarVisibility="Auto">
            <StackPanel>
              <Label Content="Template"/>
              <ComboBox x:Name="CbTemplate" DisplayMemberPath="Name"/>
              <Grid>
                <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="8"/><ColumnDefinition Width="70"/></Grid.ColumnDefinitions>
                <StackPanel Grid.Column="0"><Label Content="VM-Name"/><TextBox x:Name="TbVmName"/></StackPanel>
                <StackPanel Grid.Column="2"><Label Content="Anzahl"/><ComboBox x:Name="CbCount"/></StackPanel>
              </Grid>
              <Grid>
                <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="8"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
                <StackPanel Grid.Column="0"><Label Content="vCPUs"/><ComboBox x:Name="CbCpu"/></StackPanel>
                <StackPanel Grid.Column="2"><Label Content="RAM (GB)"/><ComboBox x:Name="CbRam"/></StackPanel>
              </Grid>
              <CheckBox x:Name="ChkDynMem" Content="Dynamischer Arbeitsspeicher"/>
              <Label Content="Netzwerk (virtueller Switch)"/>
              <ComboBox x:Name="CbSwitch"/>
              <Grid>
                <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="8"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
                <StackPanel Grid.Column="0"><Label Content="Benutzer (Admin)"/><TextBox x:Name="TbUser"/></StackPanel>
                <StackPanel Grid.Column="2"><Label Content="Passwort"/><TextBox x:Name="TbPassword"/></StackPanel>
              </Grid>
              <CheckBox x:Name="ChkLinked" Content="Linked Clone (Sekunden, spart Platz)" ToolTip="Differenzierende Disk auf dem Template. Aus = vollständige Kopie (unabhängig, dauert länger)."/>
              <CheckBox x:Name="ChkAutoLogon" Content="Automatisch anmelden"/>
              <CheckBox x:Name="ChkStart" Content="Nach Erstellung starten"/>
              <CheckBox x:Name="ChkConnect" Content="Konsole öffnen"/>
              <CheckBox x:Name="ChkCheckpoint" Content="Checkpoint 'Frisch eingerichtet' wenn fertig" ToolTip="Wartet, bis Windows eingerichtet ist und erstellt dann einen Checkpoint zum schnellen Zurücksetzen."/>
              <Button x:Name="BtnDeploy" Style="{StaticResource Primary}" Content="VM bereitstellen" Margin="0,12,0,0" HorizontalAlignment="Stretch"/>
            </StackPanel>
            </ScrollViewer>
          </GroupBox>
          <GroupBox Header="Virtuelle Maschinen" Grid.Column="1" Margin="0">
            <DockPanel>
              <StackPanel DockPanel.Dock="Bottom" Orientation="Horizontal" Margin="0,8,0,0">
                <Button x:Name="BtnConnect" Content="Verbinden"/>
                <Button x:Name="BtnStartVm" Content="Starten"/>
                <Button x:Name="BtnShutdown" Content="Herunterfahren"/>
                <Button x:Name="BtnTurnOff" Content="Ausschalten"/>
                <Button x:Name="BtnCheckpoint" Content="Checkpoint"/>
                <Button x:Name="BtnRevert" Content="Zurücksetzen" ToolTip="Auf den neuesten Checkpoint zurücksetzen"/>
                <Button x:Name="BtnDeleteVm" Content="Löschen" Foreground="#B91C1C"/>
                <CheckBox x:Name="ChkAllVms" Content="Alle Hyper-V-VMs zeigen" VerticalAlignment="Center" Margin="8,0,0,0"/>
              </StackPanel>
              <DataGrid x:Name="GridVms" SelectionMode="Extended">
                <DataGrid.Columns>
                  <DataGridTextColumn Header="Name" Binding="{Binding Name}" Width="2*"/>
                  <DataGridTextColumn Header="Status" Binding="{Binding Status}" Width="*"/>
                  <DataGridTextColumn Header="IP" Binding="{Binding IP}" Width="1.2*"/>
                  <DataGridTextColumn Header="CPU" Binding="{Binding CPU}" Width="45"/>
                  <DataGridTextColumn Header="RAM" Binding="{Binding RAM}" Width="70"/>
                  <DataGridTextColumn Header="Laufzeit" Binding="{Binding Uptime}" Width="65"/>
                  <DataGridTextColumn Header="Template" Binding="{Binding Template}" Width="1.5*"/>
                  <DataGridTextColumn Header="Benutzer" Binding="{Binding Benutzer}" Width="*"/>
                  <DataGridTextColumn Header="CP" Binding="{Binding Checkpoints}" Width="35"/>
                  <DataGridTextColumn Header="Erstellt" Binding="{Binding Erstellt}" Width="1.3*"/>
                </DataGrid.Columns>
              </DataGrid>
            </DockPanel>
          </GroupBox>
        </Grid>
      </TabItem>

      <!-- ======================= Templates ======================= -->
      <TabItem Header="  Templates  ">
        <Grid Margin="8">
          <Grid.ColumnDefinitions><ColumnDefinition Width="400"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
          <GroupBox Header="Neues Template aus ISO" Grid.Column="0">
            <DockPanel>
              <StackPanel DockPanel.Dock="Top">
                <Label Content="ISO"/>
                <DockPanel>
                  <Button x:Name="BtnBrowseIso" DockPanel.Dock="Right" Content="…" MinWidth="32" Margin="6,2,0,6"/>
                  <ComboBox x:Name="CbIso" DisplayMemberPath="Name"/>
                </DockPanel>
                <Label Content="Edition"/>
                <DockPanel>
                  <Button x:Name="BtnReadEditions" DockPanel.Dock="Right" Content="Lesen" Margin="6,2,0,6"/>
                  <ComboBox x:Name="CbEdition" DisplayMemberPath="Display"/>
                </DockPanel>
                <Label Content="Template-Name"/>
                <TextBox x:Name="TbTplName"/>
                <CheckBox x:Name="ChkUpdates" Content="Windows Updates installieren (dauert länger)"/>
                <Label Content="Software (winget-IDs, eine pro Zeile)"/>
              </StackPanel>
              <StackPanel DockPanel.Dock="Bottom">
                <TextBlock x:Name="TxtScriptsInfo" TextWrapping="Wrap" Foreground="#6B7280" Margin="0,4,0,8"/>
                <Button x:Name="BtnBuild" Style="{StaticResource Primary}" Content="Template erstellen"/>
              </StackPanel>
              <TextBox x:Name="TbSoftware" AcceptsReturn="True" VerticalScrollBarVisibility="Auto" FontFamily="Consolas" MinHeight="90"/>
            </DockPanel>
          </GroupBox>
          <GroupBox Header="Templates" Grid.Column="1" Margin="0">
            <DockPanel>
              <StackPanel DockPanel.Dock="Bottom" Orientation="Horizontal" Margin="0,8,0,0">
                <Button x:Name="BtnTplLog" Content="Build-Log"/>
                <Button x:Name="BtnTplConsole" Content="Build-VM ansehen"/>
                <Button x:Name="BtnTplFolder" Content="Ordner öffnen"/>
                <Button x:Name="BtnTplDelete" Content="Löschen" Foreground="#B91C1C"/>
              </StackPanel>
              <DataGrid x:Name="GridTpl" SelectionMode="Single">
                <DataGrid.Columns>
                  <DataGridTextColumn Header="Name" Binding="{Binding Name}" Width="1.5*"/>
                  <DataGridTextColumn Header="Status" Binding="{Binding StatusText}" Width="1.6*"/>
                  <DataGridTextColumn Header="Edition" Binding="{Binding Edition}" Width="1.3*"/>
                  <DataGridTextColumn Header="Sprache" Binding="{Binding Language}" Width="60"/>
                  <DataGridTextColumn Header="GB" Binding="{Binding SizeGB}" Width="45"/>
                  <DataGridTextColumn Header="Erstellt" Binding="{Binding Created}" Width="*"/>
                </DataGrid.Columns>
              </DataGrid>
            </DockPanel>
          </GroupBox>
        </Grid>
      </TabItem>
    </TabControl>

    <GridSplitter Grid.Row="1" HorizontalAlignment="Stretch" Background="Transparent"/>
    <TextBox Grid.Row="2" x:Name="TbLog" IsReadOnly="True" FontFamily="Consolas" FontSize="12" Margin="0"
             VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Auto" Background="#111827" Foreground="#E5E7EB" BorderThickness="0"/>
    <DockPanel Grid.Row="3" Margin="0,6,0,0">
      <TextBlock x:Name="TxtPaths" DockPanel.Dock="Right" Foreground="#6B7280"/>
      <TextBlock x:Name="TxtStatus" Foreground="#374151"/>
    </DockPanel>
  </Grid>
</Window>
'@

$window = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $xaml))
$ui = @{}
$xaml.SelectNodes('//*[@*[local-name()="Name"]]') | ForEach-Object { $n = $_.Attributes['x:Name'].Value; if ($n) { $ui[$n] = $window.FindName($n) } }

# ---------------------------------------------------------------- Log & Hintergrund-Jobs
$script:LogQueue = New-Object 'System.Collections.Concurrent.ConcurrentQueue[string]'
$script:Jobs     = New-Object System.Collections.ArrayList
$script:Tails    = @{}

function Add-Log { param([string]$Line) $script:LogQueue.Enqueue($Line) }
function Log { param([string]$m, [string]$lvl = 'INFO') Add-Log ('{0} [{1}] {2}' -f (Get-Date -Format 'HH:mm:ss'), $lvl, $m) }

function Start-UiJob {
    param([string]$Name, [scriptblock]$Script, [hashtable]$Arguments = @{}, [scriptblock]$OnComplete)
    $iss = [initialsessionstate]::CreateDefault()
    $iss.ImportPSModule(@($ModulePath))
    $rs = [runspacefactory]::CreateRunspace($iss)
    $rs.Open()
    $ps = [powershell]::Create()
    $ps.Runspace = $rs
    [void]$ps.AddScript({ param($q) Set-VMDLogQueue $q; $ErrorActionPreference = 'Stop' }).AddArgument($script:LogQueue)
    [void]$ps.AddStatement().AddScript($Script)
    foreach ($k in $Arguments.Keys) { [void]$ps.AddParameter($k, $Arguments[$k]) }
    $job = [pscustomobject]@{ Name = $Name; PS = $ps; Handle = $ps.BeginInvoke(); OnComplete = $OnComplete }
    [void]$script:Jobs.Add($job)
    Update-Status
}

function Complete-UiJobs {
    foreach ($job in @($script:Jobs)) {
        if (-not $job.Handle.IsCompleted) { continue }
        $result = $null
        try { $result = $job.PS.EndInvoke($job.Handle) }
        catch { Log "$($job.Name): $($_.Exception.InnerException.Message)$($_.Exception.Message)" 'ERROR' }
        foreach ($e in $job.PS.Streams.Error) { Log "$($job.Name): $($e.Exception.Message)" 'ERROR' }
        $job.PS.Runspace.Dispose(); $job.PS.Dispose()
        $script:Jobs.Remove($job)
        if ($job.OnComplete) { try { & $job.OnComplete $result } catch { Log "OnComplete: $($_.Exception.Message)" 'ERROR' } }
        Update-Status
    }
}

function Update-Status {
    $building = @($script:Templates | Where-Object Status -eq 'Building')
    $parts = @()
    if ($script:Jobs.Count) { $parts += "Läuft: " + (($script:Jobs | ForEach-Object Name) -join ', ') }
    if ($building.Count)    { $parts += "Template-Build: " + (($building | ForEach-Object { "$($_.Name) ($($_.Phase))" }) -join ', ') }
    $ui.TxtStatus.Text = if ($parts) { $parts -join '   |   ' } else { 'Bereit.' }
}

function Read-BuildLogs {
    foreach ($t in @($script:Templates | Where-Object { $_.Status -eq 'Building' -or $script:Tails.ContainsKey($_.Name) })) {
        $f = Join-Path $t.Folder 'build.log'
        if (-not (Test-Path $f)) { continue }
        if (-not $script:Tails.ContainsKey($t.Name)) {
            $len = (Get-Item $f).Length
            $script:Tails[$t.Name] = [math]::Max(0, $len - 6000)
        }
        try {
            $fs = [IO.File]::Open($f, 'Open', 'Read', 'ReadWrite')
            try {
                if ($fs.Length -gt $script:Tails[$t.Name]) {
                    [void]$fs.Seek($script:Tails[$t.Name], 'Begin')
                    $buf = New-Object byte[] ($fs.Length - $script:Tails[$t.Name])
                    $n = $fs.Read($buf, 0, $buf.Length)
                    $script:Tails[$t.Name] += $n
                    $text = [Text.Encoding]::UTF8.GetString($buf, 0, $n).TrimStart([char]0xFEFF)
                    foreach ($l in ($text -split "`r?`n")) { if ($l.Trim()) { Add-Log "[$($t.Name)] $l" } }
                }
            } finally { $fs.Dispose() }
        } catch {}
        if ($t.Status -ne 'Building') { $script:Tails.Remove($t.Name) }
    }
}

# ---------------------------------------------------------------- Daten laden
$script:Templates = @()

function Refresh-Templates {
    $sel = if ($ui.GridTpl.SelectedItem) { $ui.GridTpl.SelectedItem.Name }
    $script:Templates = @(Get-VMDTemplate | ForEach-Object {
        $st = switch ($_.Status) { 'Ready' {'Bereit'} 'Building' {"Build läuft – $($_.Phase)"} 'Failed' {'Fehlgeschlagen'} default { $_.Status } }
        $_ | Add-Member -NotePropertyName StatusText -NotePropertyValue $st -Force -PassThru
    })
    $ui.GridTpl.ItemsSource = $script:Templates
    if ($sel) { $ui.GridTpl.SelectedItem = $script:Templates | Where-Object Name -eq $sel | Select-Object -First 1 }
    $cur = if ($ui.CbTemplate.SelectedItem) { $ui.CbTemplate.SelectedItem.Name }
    $ready = @($script:Templates | Where-Object Status -eq 'Ready')
    $oldNames = (@($ui.CbTemplate.ItemsSource) | ForEach-Object Name) -join '|'
    if ($oldNames -ne (($ready | ForEach-Object Name) -join '|')) {
        $ui.CbTemplate.ItemsSource = $ready
        $pick = $ready | Where-Object Name -eq $cur | Select-Object -First 1
        if (-not $pick) { $pick = $ready | Select-Object -Last 1 }
        $ui.CbTemplate.SelectedItem = $pick
    }
    Update-Status
}

function Refresh-Vms {
    $selNames = @($ui.GridVms.SelectedItems | ForEach-Object Name)
    try { $vms = @(Get-VMDVirtualMachine -All:([bool]$ui.ChkAllVms.IsChecked) | Sort-Object Name) } catch { Log "VM-Liste: $($_.Exception.Message)" 'ERROR'; return }
    $ui.GridVms.ItemsSource = $vms
    foreach ($v in $vms) { if ($selNames -contains $v.Name) { [void]$ui.GridVms.SelectedItems.Add($v) } }
}

function Get-NextVmName {
    $existing = @(Get-VM | ForEach-Object Name)
    for ($i = 1; $i -lt 1000; $i++) { $n = 'Test-{0:00}' -f $i; if ($existing -notcontains $n) { return $n } }
    'Test-VM'
}

function Get-SelectedVms {
    $sel = @($ui.GridVms.SelectedItems)
    if (-not $sel.Count) { Show-Msg 'Bitte zuerst eine oder mehrere VMs auswählen.' | Out-Null }
    $sel
}

# ---------------------------------------------------------------- Initialisierung Formular
$d = $Cfg.Deploy
1..10 | ForEach-Object { [void]$ui.CbCount.Items.Add($_) }; $ui.CbCount.SelectedIndex = 0
$maxCpu = (Get-CimInstance Win32_ComputerSystem).NumberOfLogicalProcessors
1..$maxCpu | ForEach-Object { [void]$ui.CbCpu.Items.Add($_) }; $ui.CbCpu.SelectedItem = [int]$d.CPU
2, 4, 6, 8, 12, 16, 24 | ForEach-Object { [void]$ui.CbRam.Items.Add($_) }; $ui.CbRam.SelectedItem = [int]$d.MemoryGB
$ui.ChkDynMem.IsChecked    = [bool]$d.DynamicMemory
$ui.TbUser.Text            = $d.UserName
$ui.TbPassword.Text        = $d.Password
$ui.ChkLinked.IsChecked    = [bool]$d.LinkedClone
$ui.ChkAutoLogon.IsChecked = [bool]$d.AutoLogon
$ui.ChkStart.IsChecked     = [bool]$d.StartAfterDeploy
$ui.ChkConnect.IsChecked   = [bool]$d.OpenConsole
$ui.ChkCheckpoint.IsChecked = [bool]$d.CheckpointWhenReady
$ui.TbVmName.Text          = Get-NextVmName
$ui.ChkUpdates.IsChecked   = $true

$switches = @(Get-VMSwitch | ForEach-Object Name)
$ui.CbSwitch.ItemsSource = @('(kein Netzwerk)') + $switches
$ui.CbSwitch.SelectedItem = if ($switches -contains 'Default Switch') { 'Default Switch' } elseif ($switches) { $switches[0] } else { '(kein Netzwerk)' }

$ui.TbSoftware.Text = if (Test-Path $WingetFile) { (Get-Content $WingetFile -Encoding UTF8) -join "`r`n" } else { '' }
$scriptCount = @(Get-ChildItem (Join-Path $AppRoot 'Software\Scripts') -File -ErrorAction SilentlyContinue | Where-Object { $_.Extension -in '.ps1', '.cmd', '.bat' }).Count
$postCount   = @(Get-ChildItem (Join-Path $AppRoot 'Software\PostDeploy') -File -ErrorAction SilentlyContinue | Where-Object { $_.Extension -in '.ps1', '.cmd', '.bat' }).Count
$ui.TxtScriptsInfo.Text = "Zusätzlich: $scriptCount Skript(e) aus Software\Scripts laufen im Template. $postCount Skript(e) aus Software\PostDeploy laufen bei jeder neuen VM."
$ui.TxtPaths.Text = "Daten: $($Cfg.DataRoot)   ISOs: $($Cfg.IsoFolder)"

function Load-IsoList {
    try { $isos = @(Get-VMDIsoList) } catch { $isos = @() }
    if (-not $isos.Count) { Log "Keine ISOs in $($Cfg.IsoFolder) gefunden (erreichbar?). Mit '…' eine ISO wählen." 'WARN' }
    $ui.CbIso.ItemsSource = $isos
    $pref = $isos | Where-Object { $_.Name -match 'Win11' -and $_.Name -notmatch 'ARM|Tiny' } | Sort-Object LastWriteTime | Select-Object -Last 1
    if ($pref) { $ui.CbIso.SelectedItem = $pref } elseif ($isos) { $ui.CbIso.SelectedIndex = 0 }
}

function Read-Editions {
    $iso = $ui.CbIso.SelectedItem
    if (-not $iso) { return }
    $ui.CbEdition.ItemsSource = $null
    $ui.BtnReadEditions.IsEnabled = $false
    Start-UiJob -Name 'Editionen lesen' -Arguments @{ IsoPath = $iso.FullName } -Script {
        param($IsoPath) Get-VMDIsoEditions -IsoPath $IsoPath
    } -OnComplete {
        param($r)
        $ui.BtnReadEditions.IsEnabled = $true
        $eds = @($r | Where-Object { $_ } | ForEach-Object {
            $_ | Add-Member -NotePropertyName Display -NotePropertyValue ("{0}  ({1}, {2})" -f $_.Name, $_.Architecture, $_.Language) -Force -PassThru
        })
        $ui.CbEdition.ItemsSource = $eds
        $pick = $eds | Where-Object { $_.Name -match '\bPro$' -and $_.Architecture -eq 'x64' } | Select-Object -First 1
        if (-not $pick) { $pick = $eds | Where-Object Architecture -eq 'x64' | Select-Object -First 1 }
        $ui.CbEdition.SelectedItem = $pick
    }
}

function Suggest-TemplateName {
    $iso = $ui.CbIso.SelectedItem; $ed = $ui.CbEdition.SelectedItem
    if (-not $iso) { return }
    $base = [IO.Path]::GetFileNameWithoutExtension($iso.Name) -replace '_x64|_German|_EN|_\d{4}$', '' -replace '_', '-'
    if ($ed) { $base += '-' + (($ed.Name -replace '^Windows (Server )?\d+\s*', '') -replace '[^A-Za-z0-9]', '') }
    $base = ($base -replace '[^A-Za-z0-9._-]', '').Trim('-')
    $ui.TbTplName.Text = "$base-$(Get-Date -Format 'yyyyMMdd')"
}

# ---------------------------------------------------------------- Events: Templates
$ui.CbIso.Add_SelectionChanged({ $ui.CbEdition.ItemsSource = $null; Suggest-TemplateName; Read-Editions })
$ui.CbEdition.Add_SelectionChanged({ Suggest-TemplateName })
$ui.BtnReadEditions.Add_Click({ Read-Editions })
$ui.BtnBrowseIso.Add_Click({
    $dlg = New-Object System.Windows.Forms.OpenFileDialog
    $dlg.Filter = 'ISO-Dateien (*.iso)|*.iso'
    if (Test-Path $Cfg.IsoFolder) { $dlg.InitialDirectory = $Cfg.IsoFolder }
    if ($dlg.ShowDialog() -eq 'OK') {
        $f = Get-Item $dlg.FileName
        $folder = $f.DirectoryName
        if ($folder -ne $Cfg.IsoFolder -and
            (Show-Msg "Den Ordner`n$folder`nals Standard-ISO-Ordner merken?" 'Question' 'YesNo') -eq 'Yes') {
            Set-VMDLocalConfig -Name IsoFolder -Value $folder
            $script:Cfg = Get-VMDConfig
            $ui.TxtPaths.Text = "Daten: $($Cfg.DataRoot)   ISOs: $($Cfg.IsoFolder)"
            Load-IsoList
            $ui.CbIso.SelectedItem = @($ui.CbIso.ItemsSource) | Where-Object FullName -eq $f.FullName | Select-Object -First 1
        } else {
            $list = @($ui.CbIso.ItemsSource) + $f
            $ui.CbIso.ItemsSource = $list
            $ui.CbIso.SelectedItem = $f
        }
    }
})

$ui.BtnBuild.Add_Click({
    $iso = $ui.CbIso.SelectedItem; $ed = $ui.CbEdition.SelectedItem; $name = $ui.TbTplName.Text.Trim()
    if (-not $iso -or -not $ed) { Show-Msg 'Bitte ISO und Edition wählen (Editionen werden automatisch gelesen).' | Out-Null; return }
    if ($ed.Architecture -ne 'x64') { Show-Msg "Die Edition ist $($ed.Architecture) – auf diesem Host laufen nur x64-VMs." 'Warning' | Out-Null; return }
    if ($name -notmatch '^[A-Za-z0-9._-]{1,40}$') { Show-Msg 'Template-Name: nur A-Z, 0-9, Punkt, Bindestrich, Unterstrich (max. 40 Zeichen).' 'Warning' | Out-Null; return }
    $existingTpl = Get-VMDTemplate -Name $name
    if ($existingTpl) {
        if ($existingTpl.Status -in 'Ready', 'Building') { Show-Msg "Template '$name' existiert bereits." 'Warning' | Out-Null; return }
        if ((Show-Msg "Template '$name' existiert bereits (Status: $($existingTpl.Status)).`nLöschen und neu bauen?" 'Question' 'YesNo') -ne 'Yes') { return }
        try { Remove-VMDTemplate -Name $name } catch { Show-Msg "Löschen fehlgeschlagen: $($_.Exception.Message)" 'Error' | Out-Null; return }
    }
    $sw = if ($ui.CbSwitch.SelectedItem -and $ui.CbSwitch.SelectedItem -ne '(kein Netzwerk)') { $ui.CbSwitch.SelectedItem } else { $null }
    if (-not $sw) { if ((Show-Msg 'Ohne Netzwerk-Switch sind keine Updates und kein winget möglich. Trotzdem fortfahren?' 'Warning' 'YesNo') -ne 'Yes') { return } }

    Set-Content -Path $WingetFile -Value $ui.TbSoftware.Text -Encoding UTF8
    $ids = @($ui.TbSoftware.Text -split "`r?`n" | ForEach-Object { ($_ -replace '#.*$', '').Trim() } | Where-Object { $_ })
    $params = [pscustomobject]@{
        Name = $name; IsoPath = $iso.FullName; ImageIndex = $ed.Index; EditionName = $ed.Name; Language = $ed.Language
        WingetIds = $ids; InstallUpdates = [bool]$ui.ChkUpdates.IsChecked; SwitchName = $sw
    }
    $pf = Join-Path $env:TEMP "vmd-build-$name.json"
    $params | ConvertTo-Json -Depth 4 | Set-Content $pf -Encoding UTF8
    Start-Process powershell.exe -WindowStyle Hidden -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $AppRoot 'Invoke-VMDTemplateBuild.ps1')`" -ParamFile `"$pf`""
    Log "Template-Build '$name' gestartet ($($ed.Name), $($ids.Count) Pakete, Updates: $([bool]$ui.ChkUpdates.IsChecked)). Läuft im Hintergrund weiter, auch wenn dieses Fenster geschlossen wird." 'OK'
    Start-Sleep -Milliseconds 1500
    Refresh-Templates
})

$ui.BtnTplLog.Add_Click({
    $t = $ui.GridTpl.SelectedItem; if (-not $t) { return }
    $f = Join-Path $t.Folder 'build.log'
    if (Test-Path $f) { Start-Process notepad.exe $f }
    $g = Join-Path $t.Folder 'guest-setup.log'
    if (Test-Path $g) { Start-Process notepad.exe $g }
})
$ui.BtnTplFolder.Add_Click({ $t = $ui.GridTpl.SelectedItem; if ($t) { Start-Process explorer.exe $t.Folder } })
$ui.BtnTplConsole.Add_Click({
    $t = $ui.GridTpl.SelectedItem; if (-not $t) { return }
    if ($t.BuildVM -and (Get-VM -Name $t.BuildVM -ErrorAction SilentlyContinue)) { Start-Process vmconnect.exe -ArgumentList 'localhost', "`"$($t.BuildVM)`"" }
    else { Show-Msg 'Für dieses Template existiert keine Build-VM (mehr).' | Out-Null }
})
$ui.GridTpl.Add_MouseDoubleClick({ $ui.BtnTplConsole.RaiseEvent((New-Object System.Windows.RoutedEventArgs ([System.Windows.Controls.Button]::ClickEvent))) })
$ui.BtnTplDelete.Add_Click({
    $t = $ui.GridTpl.SelectedItem; if (-not $t) { return }
    $msg = "Template '$($t.Name)' wirklich löschen?"
    if ($t.Status -eq 'Building') { $msg += "`n`nACHTUNG: Der Build läuft noch – die Build-VM wird ausgeschaltet und entfernt." }
    if ((Show-Msg $msg 'Warning' 'YesNo') -ne 'Yes') { return }
    Start-UiJob -Name "Template löschen" -Arguments @{ Name = $t.Name } -Script { param($Name) Remove-VMDTemplate -Name $Name } -OnComplete { Refresh-Templates }
})

# ---------------------------------------------------------------- Events: VMs
$ui.BtnDeploy.Add_Click({
    $t = $ui.CbTemplate.SelectedItem
    if (-not $t) { Show-Msg "Noch kein fertiges Template vorhanden.`nBitte zuerst im Tab 'Templates' eines erstellen." | Out-Null; $ui.Tabs.SelectedIndex = 1; return }
    $name = $ui.TbVmName.Text.Trim(); $count = [int]$ui.CbCount.SelectedItem
    if ($name -notmatch '^[A-Za-z0-9-]{1,50}$') { Show-Msg 'VM-Name: nur A-Z, 0-9 und Bindestrich.' 'Warning' | Out-Null; return }
    $user = $ui.TbUser.Text.Trim(); $pw = $ui.TbPassword.Text
    if (-not $user -or -not $pw) { Show-Msg 'Benutzer und Passwort sind erforderlich.' 'Warning' | Out-Null; return }
    $names = if ($count -le 1) { @($name) } else { 1..$count | ForEach-Object { '{0}-{1:00}' -f $name, $_ } }
    $existing = @(Get-VM | ForEach-Object Name)
    $dupe = $names | Where-Object { $existing -contains $_ }
    if ($dupe) { Show-Msg "Existiert bereits: $($dupe -join ', ')" 'Warning' | Out-Null; return }
    $sw = if ($ui.CbSwitch.SelectedItem -ne '(kein Netzwerk)') { $ui.CbSwitch.SelectedItem } else { $null }
    $common = @{
        TemplateName = $t.Name; CPU = [int]$ui.CbCpu.SelectedItem; MemoryGB = [int]$ui.CbRam.SelectedItem
        DynamicMemory = [bool]$ui.ChkDynMem.IsChecked; SwitchName = $sw; UserName = $user; Password = $pw
        AutoLogon = [bool]$ui.ChkAutoLogon.IsChecked; LinkedClone = [bool]$ui.ChkLinked.IsChecked
        Start = [bool]$ui.ChkStart.IsChecked; Connect = [bool]$ui.ChkConnect.IsChecked; CheckpointWhenReady = [bool]$ui.ChkCheckpoint.IsChecked
    }
    foreach ($n in $names) {
        $a = $common.Clone(); $a.VMName = $n
        Start-UiJob -Name "Deploy $n" -Arguments @{ P = $a } -Script { param($P) New-VMDVirtualMachine @P } -OnComplete { Refresh-Vms }
        Start-Sleep -Milliseconds 300
    }
    Start-Sleep -Milliseconds 1500
    $ui.TbVmName.Text = Get-NextVmName
    Refresh-Vms
})

function Invoke-VmAction {
    param([string]$Label, [scriptblock]$Script, [switch]$Confirm, [switch]$Sequential)
    $sel = @(Get-SelectedVms); if (-not $sel.Count) { return }
    $names = @($sel | ForEach-Object Name)
    if ($Confirm -and (Show-Msg "$Label`: $($names -join ', ')`n`nFortfahren?" 'Warning' 'YesNo') -ne 'Yes') { return }
    Start-UiJob -Name "$Label ($($names -join ', '))" -Arguments @{ Names = $names; Action = $Script.ToString() } -Script {
        param($Names, $Action)
        $sb = [scriptblock]::Create($Action)
        foreach ($n in $Names) { try { & $sb $n } catch { Write-VMDLog "[$n] $($_.Exception.Message)" 'ERROR' } }
    } -OnComplete { Refresh-Vms }
}

$ui.BtnConnect.Add_Click({ foreach ($v in @(Get-SelectedVms)) { Start-Process vmconnect.exe -ArgumentList 'localhost', "`"$($v.Name)`"" } })
$ui.GridVms.Add_MouseDoubleClick({ $v = $ui.GridVms.SelectedItem; if ($v) { Start-Process vmconnect.exe -ArgumentList 'localhost', "`"$($v.Name)`"" } })
$ui.BtnStartVm.Add_Click({ Invoke-VmAction 'Starten' { param($n) Start-VM -Name $n; Write-VMDLog "[$n] gestartet." 'OK' } })
$ui.BtnShutdown.Add_Click({ Invoke-VmAction 'Herunterfahren' { param($n) Stop-VM -Name $n -Force; Write-VMDLog "[$n] heruntergefahren." 'OK' } })
$ui.BtnTurnOff.Add_Click({ Invoke-VmAction 'Ausschalten' { param($n) Stop-VM -Name $n -TurnOff -Force; Write-VMDLog "[$n] ausgeschaltet." 'OK' } -Confirm })
$ui.BtnCheckpoint.Add_Click({ Invoke-VmAction 'Checkpoint' { param($n) $cp = "Checkpoint $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')"; Checkpoint-VM -Name $n -SnapshotName $cp; Write-VMDLog "[$n] $cp erstellt." 'OK' } })
$ui.BtnRevert.Add_Click({ Invoke-VmAction 'Zurücksetzen auf letzten Checkpoint' {
    param($n)
    $s = Get-VMSnapshot -VMName $n | Sort-Object CreationTime | Select-Object -Last 1
    if (-not $s) { throw 'Kein Checkpoint vorhanden.' }
    Restore-VMSnapshot -VMSnapshot $s -Confirm:$false
    if ((Get-VM -Name $n).State -eq 'Off') { Start-VM -Name $n }
    Write-VMDLog "[$n] zurückgesetzt auf '$($s.Name)'." 'OK'
} -Confirm })
$ui.BtnDeleteVm.Add_Click({ Invoke-VmAction 'Löschen' { param($n) Remove-VMDVirtualMachine -Name $n } -Confirm })
$ui.ChkAllVms.Add_Click({ Refresh-Vms })

# ---------------------------------------------------------------- Timer & Start
$script:Tick = 0
$timer = New-Object System.Windows.Threading.DispatcherTimer
$timer.Interval = [TimeSpan]::FromMilliseconds(700)
$timer.Add_Tick({
    try {
        $line = $null; $added = $false
        $sb = New-Object System.Text.StringBuilder
        while ($script:LogQueue.TryDequeue([ref]$line)) { [void]$sb.AppendLine($line); $added = $true }
        if ($added) {
            $ui.TbLog.AppendText($sb.ToString())
            if ($ui.TbLog.LineCount -gt 3000) { $ui.TbLog.Text = ($ui.TbLog.Text -split "`r?`n" | Select-Object -Last 2000) -join "`r`n" }
            $ui.TbLog.ScrollToEnd()
        }
        Complete-UiJobs
        $script:Tick++
        if ($script:Tick % 5 -eq 0) { Refresh-Templates; Read-BuildLogs }
        if ($script:Tick % 7 -eq 0) { Refresh-Vms }
    } catch { }
})

$window.Add_Closing({
    param($s, $e)
    if ($script:Jobs.Count) {
        if ((Show-Msg "Es laufen noch Aufgaben ($((($script:Jobs | ForEach-Object Name) -join ', '))).`nTrotzdem schliessen? Diese werden abgebrochen.`n(Template-Builds laufen unabhängig weiter.)" 'Warning' 'YesNo') -ne 'Yes') { $e.Cancel = $true }
    }
})

$window.Add_ContentRendered({
    Log "VMDeploy gestartet. Datenordner: $($Cfg.DataRoot)"
    Refresh-Templates
    Refresh-Vms
    Read-BuildLogs
    Load-IsoList
    if (-not @($script:Templates | Where-Object Status -eq 'Ready').Count -and -not @($script:Templates | Where-Object Status -eq 'Building').Count) {
        Log "Noch kein Template vorhanden: Tab 'Templates' öffnen, ISO + Edition wählen, 'Template erstellen' klicken." 'WARN'
    }
    $timer.Start()
})

[void]$window.ShowDialog()
$timer.Stop()
