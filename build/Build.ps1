# Baut VMDeploy.exe (Rust/GPUI-App, siehe app\) und optional ein Release-ZIP.
#   .\build\Build.ps1            -> VMDeploy.exe im Repo-Stamm
#   .\build\Build.ps1 -Release   -> zusaetzlich dist\VMDeploy-<Version>.zip
# Voraussetzungen: Rust (rustup, MSVC-Toolchain) und Visual Studio Build Tools (C++).
param([switch]$Release, [string]$Version = '2.0.0')
$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot -Parent
if (-not (Get-Command cargo -ErrorAction SilentlyContinue)) { throw 'cargo nicht gefunden - Rust installieren: https://rustup.rs' }
Add-Type -AssemblyName System.Drawing

# ---------- Icon erzeugen (ICO mit PNG-Eintraegen 16..256 px)
function New-IconPng([int]$s) {
    $bmp = New-Object System.Drawing.Bitmap $s, $s
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = 'AntiAlias'; $g.TextRenderingHint = 'AntiAliasGridFit'
    $r = [int][math]::Max(2, $s * 0.18)
    $path = New-Object System.Drawing.Drawing2D.GraphicsPath
    $w = $s - 1
    $path.AddArc(0, 0, 2*$r, 2*$r, 180, 90); $path.AddArc($w-2*$r, 0, 2*$r, 2*$r, 270, 90)
    $path.AddArc($w-2*$r, $w-2*$r, 2*$r, 2*$r, 0, 90); $path.AddArc(0, $w-2*$r, 2*$r, 2*$r, 90, 90); $path.CloseFigure()
    $brush = New-Object System.Drawing.Drawing2D.LinearGradientBrush((New-Object System.Drawing.Point 0,0), (New-Object System.Drawing.Point $s,$s),
              [System.Drawing.Color]::FromArgb(124,127,245), [System.Drawing.Color]::FromArgb(79,70,229))
    $g.FillPath($brush, $path)
    # vier "Fenster"-Kacheln = mehrere VMs
    $pad = $s * 0.22; $gap = $s * 0.06; $tile = ($s - 2*$pad - $gap) / 2
    $white = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(235,255,255,255))
    foreach ($ix in 0,1) { foreach ($iy in 0,1) {
        $g.FillRectangle($white, [float]($pad + $ix*($tile+$gap)), [float]($pad + $iy*($tile+$gap)), [float]$tile, [float]$tile)
    } }
    $g.Dispose()
    $ms = New-Object IO.MemoryStream
    if ($s -ge 256) {
        $bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
    } else {
        # klassischer DIB-Eintrag (32 bpp BGRA, bottom-up + leere AND-Maske) - von allen Windows-Komponenten lesbar
        $bw2 = New-Object IO.BinaryWriter $ms
        $maskRow = [int]([math]::Ceiling($s / 32.0) * 4)
        $bw2.Write([uint32]40); $bw2.Write([int32]$s); $bw2.Write([int32]($s * 2)); $bw2.Write([uint16]1); $bw2.Write([uint16]32)
        $bw2.Write([uint32]0); $bw2.Write([uint32]($s * $s * 4 + $maskRow * $s)); $bw2.Write([int32]0); $bw2.Write([int32]0); $bw2.Write([uint32]0); $bw2.Write([uint32]0)
        for ($y = $s - 1; $y -ge 0; $y--) { for ($x = 0; $x -lt $s; $x++) {
            $px = $bmp.GetPixel($x, $y); $bw2.Write([byte]$px.B); $bw2.Write([byte]$px.G); $bw2.Write([byte]$px.R); $bw2.Write([byte]$px.A)
        } }
        $bw2.Write((New-Object byte[] ($maskRow * $s)))
        $bw2.Flush()
    }
    $bmp.Dispose()
    ,$ms.ToArray()
}
$sizes = 16, 24, 32, 48, 64, 128, 256
$pngs = $sizes | ForEach-Object { ,(New-IconPng $_) }
$ico = Join-Path $PSScriptRoot 'VMDeploy.ico'
$fs = [IO.File]::Create($ico); $bw = New-Object IO.BinaryWriter $fs
$bw.Write([uint16]0); $bw.Write([uint16]1); $bw.Write([uint16]$sizes.Count)
$offset = 6 + 16 * $sizes.Count
for ($i = 0; $i -lt $sizes.Count; $i++) {
    $sz = $sizes[$i]; $b = if ($sz -ge 256) { 0 } else { $sz }
    $bw.Write([byte]$b); $bw.Write([byte]$b); $bw.Write([byte]0); $bw.Write([byte]0)
    $bw.Write([uint16]1); $bw.Write([uint16]32); $bw.Write([uint32]$pngs[$i].Length); $bw.Write([uint32]$offset)
    $offset += $pngs[$i].Length
}
foreach ($p in $pngs) { $bw.Write([byte[]]$p) }
$bw.Dispose()
Write-Host "Icon: $ico"

# ---------- EXE kompilieren (kurzer Target-Ordner: lange Pfade brechen den MSVC-Linker)
$exe = Join-Path $repo 'VMDeploy.exe'
$target = if ($env:CARGO_TARGET_DIR) { $env:CARGO_TARGET_DIR } else { Join-Path $env:LOCALAPPDATA 'VMDeploy-build' }
Push-Location (Join-Path $repo 'app')
try {
    cargo build --release --target-dir $target
    if ($LASTEXITCODE -ne 0) { throw 'cargo build fehlgeschlagen.' }
} finally { Pop-Location }
Copy-Item (Join-Path $target 'release\VMDeploy.exe') $exe -Force
Write-Host "EXE:  $exe"
# ---------- Release-ZIP
if ($Release) {
    $dist = Join-Path $repo 'dist'; New-Item -ItemType Directory $dist -Force | Out-Null
    $stage = Join-Path $env:TEMP "VMDeploy-$Version"
    if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }
    New-Item -ItemType Directory $stage | Out-Null
    $include = 'VMDeploy.exe', 'Backend.ps1', 'VMDeploy.ps1', 'VMDeploy.psm1', 'Invoke-VMDTemplateBuild.ps1', 'Start-VMDeploy.cmd',
               'config.json', 'README.md', 'LICENSE', 'Guest', 'Software'
    foreach ($i in $include) { Copy-Item (Join-Path $repo $i) $stage -Recurse }
    $zip = Join-Path $dist "VMDeploy-$Version.zip"
    if (Test-Path $zip) { Remove-Item $zip -Force }
    Compress-Archive -Path "$stage\*" -DestinationPath $zip
    Remove-Item $stage -Recurse -Force
    Write-Host "ZIP:  $zip"
}
