# Draws the iPhone app icon (1024 px, square, opaque) from the PC app's own design:
# Locational\assets\locational.png (256 px) redrawn as vectors at 4x — the iOS blue (#0A84FF),
# a white pin with a blue hole, and a white ring under its tip. iOS rounds the corners itself.
# Run: & "<this folder>\make-icon.ps1"
Add-Type -AssemblyName System.Drawing

$out = Join-Path $PSScriptRoot "..\Locational\Assets.xcassets\AppIcon.appiconset\AppIcon-1024.png"
$size = 1024
$k = $size / 256.0          # the PC icon is 256 px
$blue = [System.Drawing.Color]::FromArgb(255, 10, 132, 255)
$white = [System.Drawing.Color]::White

$bmp = New-Object System.Drawing.Bitmap $size, $size, ([System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
$g = [System.Drawing.Graphics]::FromImage($bmp)
$g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
$g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
$g.Clear($blue)

# Pin head: circle centre (127.5, 100), radius 56; tip at (127.5, 213) — measured on the 256 px icon.
$cx = 127.5 * $k; $cy = 100 * $k; $r = 56 * $k; $tipY = 213 * $k
$d = $tipY - $cy
$alpha = [Math]::Acos($r / $d)               # angle of the tangent points from the vertical
$path = New-Object System.Drawing.Drawing2D.GraphicsPath
$tx = $r * [Math]::Sin($alpha); $ty = $r * [Math]::Cos($alpha)
# arc from the right tangent point, over the top, to the left tangent point (GDI angles: 0 = east, clockwise)
$a0 = [Math]::Atan2($ty, $tx) * 180 / [Math]::PI      # right tangent point
$sweep = -(360 - 2 * (90 - $a0))
$path.AddArc([single]($cx - $r), [single]($cy - $r), [single](2 * $r), [single](2 * $r), [single]$a0, [single]$sweep)
$path.AddLine([single]($cx - $tx), [single]($cy + $ty), [single]$cx, [single]$tipY)
$path.AddLine([single]$cx, [single]$tipY, [single]($cx + $tx), [single]($cy + $ty))
$path.CloseFigure()
$g.FillPath((New-Object System.Drawing.SolidBrush $white), $path)

# Hole: radius 23 around the head's centre.
$hr = 23 * $k
$g.FillEllipse((New-Object System.Drawing.SolidBrush $blue), [single]($cx - $hr), [single]($cy - $hr), [single](2 * $hr), [single](2 * $hr))

# Ring under the tip: centre (127.5, 214.5), radii 52 x 9.5, stroke 3.5.
$pen = New-Object System.Drawing.Pen $white, ([single](3.5 * $k))
$rx = 52 * $k; $ry = 9.5 * $k; $ey = 214.5 * $k
$g.DrawEllipse($pen, [single]($cx - $rx), [single]($ey - $ry), [single](2 * $rx), [single](2 * $ry))
# the pin's tip sits over the ring's front edge, as in the PC icon
$g.FillPath((New-Object System.Drawing.SolidBrush $white), $path)
$g.FillEllipse((New-Object System.Drawing.SolidBrush $blue), [single]($cx - $hr), [single]($cy - $hr), [single](2 * $hr), [single](2 * $hr))

$g.Dispose()
$bmp.Save($out, [System.Drawing.Imaging.ImageFormat]::Png)
$bmp.Dispose()
Write-Output "Icon written: $out"
