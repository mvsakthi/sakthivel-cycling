<#
.SYNOPSIS
  Import a FREE Strava bulk export (no subscription / no API needed).
.USAGE
  .\import-strava-export.ps1 -Path ".\export_117895728"
#>
param(
  [Parameter(Mandatory = $true)]
  [string]$Path,
  [int]$MaxGpsPoints = 350
)

$ErrorActionPreference = "Stop"
$Root = $PSScriptRoot
$DataDir = Join-Path $Root "data"
$PhotoDir = Join-Path $Root "assets\photos"
New-Item -ItemType Directory -Force -Path $DataDir, $PhotoDir | Out-Null

function Expand-IfZip {
  param([string]$InputPath)
  if ((Get-Item $InputPath).PSIsContainer) { return (Resolve-Path $InputPath).Path }
  if ($InputPath -notmatch '\.zip$') { throw "Path must be a .zip or extracted folder: $InputPath" }
  $dest = Join-Path $env:TEMP ("strava_export_" + [guid]::NewGuid().ToString("N"))
  New-Item -ItemType Directory -Force -Path $dest | Out-Null
  Write-Host "Extracting ZIP to $dest ..."
  Expand-Archive -Path $InputPath -DestinationPath $dest -Force
  $csv = Get-ChildItem -Path $dest -Filter "activities.csv" -Recurse -File | Select-Object -First 1
  if (-not $csv) { throw "activities.csv not found inside ZIP" }
  return $csv.Directory.FullName
}

function Import-CsvDedup {
  param([string]$CsvPath)
  # Strava activities.csv repeats some headers (Distance, Elapsed Time, etc.)
  Add-Type -AssemblyName Microsoft.VisualBasic
  $parser = New-Object Microsoft.VisualBasic.FileIO.TextFieldParser($CsvPath)
  $parser.TextFieldType = [Microsoft.VisualBasic.FileIO.FieldType]::Delimited
  $parser.SetDelimiters(",")
  $parser.HasFieldsEnclosedInQuotes = $true
  $rawHeaders = $parser.ReadFields()
  $headers = @()
  $seen = @{}
  foreach ($h in $rawHeaders) {
    $name = $h
    if ($seen.ContainsKey($name)) {
      $seen[$name]++
      $name = "$name`_$($seen[$name])"
    } else {
      $seen[$name] = 1
    }
    $headers += $name
  }
  $rows = @()
  while (-not $parser.EndOfData) {
    $fields = $parser.ReadFields()
    $obj = [ordered]@{}
    for ($i = 0; $i -lt $headers.Count; $i++) {
      $val = if ($i -lt $fields.Count) { $fields[$i] } else { "" }
      $obj[$headers[$i]] = $val
    }
    $rows += [pscustomobject]$obj
  }
  $parser.Close()
  return @{ Headers = $headers; Rows = $rows }
}

function Get-Num {
  param($Value)
  if ($null -eq $Value -or $Value -eq "") { return 0.0 }
  $n = 0.0
  if ([double]::TryParse([string]$Value, [ref]$n)) { return $n }
  return 0.0
}

function Expand-GzToTemp {
  param([string]$GzPath)
  $out = $GzPath -replace '\.gz$', ''
  if (-not (Test-Path $out)) {
    $inStream = [IO.File]::OpenRead($GzPath)
    try {
      $gzip = New-Object IO.Compression.GzipStream($inStream, [IO.Compression.CompressionMode]::Decompress)
      $outStream = [IO.File]::Create($out)
      try { $gzip.CopyTo($outStream) } finally { $outStream.Dispose(); $gzip.Dispose() }
    } finally { $inStream.Dispose() }
  }
  return $out
}

function Get-LatLngFromGpx {
  param([string]$GpxPath, [int]$MaxPoints)
  try {
    # Stream parse lat/lon attributes to avoid huge DOM on big files
    $pts = New-Object System.Collections.Generic.List[object]
    $reader = [System.Xml.XmlReader]::Create($GpxPath)
    try {
      while ($reader.Read()) {
        if ($reader.NodeType -eq [System.Xml.XmlNodeType]::Element -and ($reader.Name -eq "trkpt" -or $reader.LocalName -eq "trkpt")) {
          $lat = $reader.GetAttribute("lat")
          $lon = $reader.GetAttribute("lon")
          if ($lat -and $lon) {
            $pts.Add(@([double]$lat, [double]$lon))
          }
        }
      }
    } finally { $reader.Close() }
    if ($pts.Count -eq 0) { return @() }
    $step = [Math]::Max(1, [Math]::Floor($pts.Count / [Math]::Max(1, $MaxPoints)))
    $out = @()
    for ($i = 0; $i -lt $pts.Count; $i += $step) {
      $out += , $pts[$i]
    }
    # always include last point
    $last = $pts[$pts.Count - 1]
    if ($out.Count -eq 0 -or $out[-1][0] -ne $last[0] -or $out[-1][1] -ne $last[1]) {
      $out += , $last
    }
    return $out
  } catch {
    Write-Warning "GPX parse failed for $GpxPath : $_"
    return @()
  }
}

function Guess-CountryFromPoints {
  param($LatLng)
  if (-not $LatLng -or $LatLng.Count -eq 0) { return "Unknown" }
  $lat = [double]$LatLng[0][0]
  $lng = [double]$LatLng[0][1]
  # coarse boxes for this athlete's known regions
  if ($lat -ge 33.0 -and $lat -le 39.0 -and $lng -ge 124.0 -and $lng -le 132.0) { return "South Korea" }
  if ($lat -ge 6.0 -and $lat -le 37.5 -and $lng -ge 68.0 -and $lng -le 97.5) { return "India" }
  return "Unknown"
}

$exportRoot = Expand-IfZip -InputPath $Path
$activitiesCsv = Join-Path $exportRoot "activities.csv"
if (-not (Test-Path $activitiesCsv)) { throw "Missing activities.csv in $exportRoot" }

Write-Host "Reading activities (dedup headers)..."
$parsed = Import-CsvDedup -CsvPath $activitiesCsv
$rows = $parsed.Rows
Write-Host "Found $($rows.Count) activities"
Write-Host "Sample headers: $($parsed.Headers[0..20] -join ', ')"

# Profile
$athlete = [ordered]@{
  id         = 117895728
  firstname  = "Dr. Sakthivel"
  lastname   = "Velusamy"
  city       = "Chennai"
  state      = ""
  country    = "India"
  strava_url = "https://www.strava.com/athletes/117895728"
  profile    = "assets/sakthivel-ride.jpg"
  bio        = "Road cyclist. Associate Professor & Assistant Director (SDC) at VIT Chennai. Rides logged across India and South Korea."
}
$profileCsv = Join-Path $exportRoot "profile.csv"
if (Test-Path $profileCsv) {
  $p = Import-Csv $profileCsv | Select-Object -First 1
  if ($p) {
    if ($p.'First Name') { $athlete.firstname = $p.'First Name' }
    if ($p.'Last Name') { $athlete.lastname = $p.'Last Name' }
    if ($p.City) { $athlete.city = $p.City }
    if ($p.State) { $athlete.state = $p.State }
    if ($p.Country) { $athlete.country = $p.Country }
    if ($p.Description) { $athlete.bio = $p.Description }
    if ($p.Weight) { $athlete.weight = $p.Weight }
    if ($p.Sex) { $athlete.sex = $p.Sex }
  }
}
# Prefer user-provided ride photo; fall back to export profile
if (-not (Test-Path (Join-Path $Root "assets\sakthivel-ride.jpg"))) {
  $profileJpg = Join-Path $exportRoot "profile.jpg"
  if (Test-Path $profileJpg) {
    Copy-Item $profileJpg (Join-Path $Root "assets\profile.jpg") -Force
    $athlete.profile = "assets/profile.jpg"
  }
}

# Media captions
$captionMap = @{}
$mediaCsv = Join-Path $exportRoot "media.csv"
if (Test-Path $mediaCsv) {
  foreach ($m in Import-Csv $mediaCsv) {
    $fn = $m.'Media Filename'
    if ($fn) { $captionMap[$fn] = $m.'Media Caption' }
  }
}

$detailed = @()
$photosOut = @()
$i = 0

foreach ($row in $rows) {
  $i++
  $id = $row.'Activity ID'
  $name = $row.'Activity Name'
  if (-not $id) { continue }
  Write-Host "[$i/$($rows.Count)] $name"

  $type = $row.'Activity Type'
  $desc = $row.'Activity Description'
  $date = $row.'Activity Date'
  $filename = $row.Filename

  # Prefer duplicate numeric columns (meters / seconds)
  $distance = Get-Num $row.Distance_2
  if ($distance -le 0) { $distance = Get-Num $row.Distance }
  if ($distance -gt 0 -and $distance -lt 1000 -and $type -match 'Ride|Run|Walk|Virtual|Ride') {
    # first Distance column is often kilometers
    if ((Get-Num $row.Distance) -gt 0 -and (Get-Num $row.Distance) -lt 1000 -and (Get-Num $row.Distance_2) -le 0) {
      $distance = (Get-Num $row.Distance) * 1000
    }
  }

  $moving = [int](Get-Num $row.'Moving Time')
  $elapsed = [int](Get-Num $row.'Elapsed Time_2')
  if ($elapsed -le 0) { $elapsed = [int](Get-Num $row.'Elapsed Time') }
  $elev = Get-Num $row.'Elevation Gain'
  $avgSpeed = Get-Num $row.'Average Speed'
  $maxSpeed = Get-Num $row.'Max Speed'
  # Strava export often stores speeds in m/s already (e.g. 5.174). If value looks like km/h, convert.
  if ($avgSpeed -gt 20) { $avgSpeed = $avgSpeed / 3.6 }
  if ($maxSpeed -gt 30) { $maxSpeed = $maxSpeed / 3.6 }
  $calories = Get-Num $row.Calories
  $mediaCol = $row.Media
  $tag = $row.Tag

  $latlng = @()
  if ($filename) {
    $filePath = Join-Path $exportRoot ($filename -replace '/', '\')
    if (-not (Test-Path $filePath)) {
      $leaf = Split-Path ($filename -replace '/', '\') -Leaf
      $hit = Get-ChildItem (Join-Path $exportRoot "activities") -Filter $leaf -File -ErrorAction SilentlyContinue | Select-Object -First 1
      if ($hit) { $filePath = $hit.FullName }
    }
    if (Test-Path $filePath) {
      $work = $filePath
      if ($work -match '\.gz$') {
        try { $work = Expand-GzToTemp -GzPath $work } catch { $work = $null }
      }
      if ($work -and ($work -match '\.gpx$')) {
        $latlng = @(Get-LatLngFromGpx -GpxPath $work -MaxPoints $MaxGpsPoints)
      }
    }
  }

  $country = Guess-CountryFromPoints -LatLng $latlng
  # enrich from tag/name when useful
  if ($country -eq "Unknown") {
    if ("$name $desc $tag" -match 'Seoul|Korea|Han River|Busan') { $country = "South Korea" }
    elseif ("$name $desc $tag" -match 'Chennai|VIT|ECR|OMR|India|Tamil') { $country = "India" }
    else { $country = $athlete.country }
  }

  $activityPhotos = @()
  if ($mediaCol) {
    foreach ($part in ($mediaCol -split '\|')) {
      $part = $part.Trim()
      if (-not $part) { continue }
      $src = Join-Path $exportRoot ($part -replace '/', '\')
      if (-not (Test-Path $src)) {
        $leaf = Split-Path ($part -replace '/', '\') -Leaf
        $hit = Get-ChildItem (Join-Path $exportRoot "media") -Recurse -File -Filter $leaf -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($hit) { $src = $hit.FullName } else { continue }
      }
      $ext = [IO.Path]::GetExtension($src).ToLower()
      if ($ext -notin @(".jpg", ".jpeg", ".png", ".webp", ".gif")) { continue }
      $destName = "${id}_$([IO.Path]::GetFileName($src))"
      $dest = Join-Path $PhotoDir $destName
      if (-not (Test-Path $dest)) { Copy-Item $src $dest -Force }
      $local = "assets/photos/$destName"
      $cap = $null
      if ($captionMap.ContainsKey($part)) { $cap = $captionMap[$part] }
      $activityPhotos += @{ id = $destName; local = $local; caption = $cap; created = $date; source = $part }
      $photosOut += @{ activityId = $id; activityName = $name; local = $local; caption = $cap; created = $date }
    }
  }

  $start = $null
  if ($latlng.Count -gt 0) { $start = @([double]$latlng[0][0], [double]$latlng[0][1]) }

  $detailed += [ordered]@{
    id                = [long]$id
    name              = $name
    type              = $type
    sport             = $type
    date              = $date
    distance_m        = [math]::Round($distance, 1)
    moving_time_s     = $moving
    elapsed_time_s    = $elapsed
    elevation_m       = [math]::Round($elev, 1)
    average_speed_mps = [math]::Round($avgSpeed, 3)
    max_speed_mps     = [math]::Round($maxSpeed, 3)
    calories          = [math]::Round($calories, 0)
    description       = $desc
    tags              = $tag
    country           = $country
    city              = $null
    state             = $null
    start_latlng      = $start
    polyline          = $null
    latlng            = $latlng
    photo_count       = $activityPhotos.Count
    photos            = $activityPhotos
    filename          = $filename
    strava_url        = "https://www.strava.com/activities/$id"
  }
}

$byCountry = @{}
foreach ($a in $detailed) {
  $c = if ($a.country) { $a.country } else { "Unknown" }
  if (-not $byCountry.ContainsKey($c)) {
    $byCountry[$c] = [ordered]@{ country = $c; rides = 0; distance_m = 0.0; elevation_m = 0.0; moving_time_s = 0 }
  }
  $byCountry[$c].rides++
  $byCountry[$c].distance_m += $a.distance_m
  $byCountry[$c].elevation_m += $a.elevation_m
  $byCountry[$c].moving_time_s += $a.moving_time_s
}
$countries = @($byCountry.Values | Sort-Object { -$_.distance_m })

$sumDist = 0.0; $sumElev = 0.0; $sumMove = 0; $gpsCount = 0
foreach ($a in $detailed) {
  $sumDist += [double]$a.distance_m
  $sumElev += [double]$a.elevation_m
  $sumMove += [int]$a.moving_time_s
  if ($a.latlng -and $a.latlng.Count -gt 1) { $gpsCount++ }
}
$totals = [ordered]@{
  activities      = $detailed.Count
  distance_m      = $sumDist
  elevation_m     = $sumElev
  moving_time_s   = $sumMove
  photos          = $photosOut.Count
  countries       = $countries.Count
  routes_with_gps = $gpsCount
}

$payload = [ordered]@{
  synced_at  = (Get-Date).ToUniversalTime().ToString("o")
  source     = "strava_bulk_export"
  athlete    = $athlete
  totals     = $totals
  countries  = $countries
  photos     = $photosOut
  activities = $detailed
}

$outFile = Join-Path $DataDir "strava.json"
# ConvertTo-Json can struggle with huge nested arrays; write via .NET for stability
$json = $payload | ConvertTo-Json -Depth 12 -Compress:$false
[IO.File]::WriteAllText($outFile, $json, [Text.UTF8Encoding]::new($false))

Write-Host ""
Write-Host "Import complete → $outFile"
Write-Host ("Activities: {0} | Photos: {1} | Countries: {2} | GPS routes: {3} | Distance: {4:N0} km" -f `
  $totals.activities, $totals.photos, $totals.countries, $totals.routes_with_gps, ($totals.distance_m / 1000))
Write-Host ("File size: {0:N1} MB" -f ((Get-Item $outFile).Length / 1MB))
