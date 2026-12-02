<#
.SYNOPSIS
  Pulls full Strava athlete data: activities, photos, GPS streams, country rollups.
.USAGE
  $env:STRAVA_ACCESS_TOKEN = "your_token"
  .\sync-strava.ps1
#>
param(
  [string]$Token = $env:STRAVA_ACCESS_TOKEN,
  [int]$MaxActivities = 0,
  [switch]$SkipPhotos,
  [switch]$SkipStreams
)

$ErrorActionPreference = "Stop"
$Root = $PSScriptRoot
$DataDir = Join-Path $Root "data"
$PhotoDir = Join-Path $Root "assets\photos"
New-Item -ItemType Directory -Force -Path $DataDir, $PhotoDir | Out-Null

if ([string]::IsNullOrWhiteSpace($Token)) {
  Write-Host @"

Missing Strava token.

1) Open https://www.strava.com/settings/api
2) Create an API application (callback: http://localhost)
3) Copy the Access Token (needs activity:read_all / read_all scopes)
4) Run:
   `$env:STRAVA_ACCESS_TOKEN = 'PASTE_TOKEN_HERE'
   .\sync-strava.ps1

"@
  exit 1
}

$Headers = @{
  Authorization = "Bearer $Token"
  Accept        = "application/json"
}

function Invoke-Strava {
  param([string]$Path, [hashtable]$Query = @{})
  $uri = "https://www.strava.com/api/v3$Path"
  if ($Query.Count) {
    $qs = ($Query.GetEnumerator() | ForEach-Object { "$($_.Key)=$([uri]::EscapeDataString([string]$_.Value))" }) -join "&"
    $uri = "$uri`?$qs"
  }
  return Invoke-RestMethod -Uri $uri -Headers $Headers -Method Get
}

function Get-CountryFromLatLng {
  param([double]$Lat, [double]$Lng, [hashtable]$Cache)
  $key = ("{0:N2},{1:N2}" -f $Lat, $Lng)
  if ($Cache.ContainsKey($key)) { return $Cache[$key] }
  try {
    Start-Sleep -Milliseconds 1100
    $url = "https://nominatim.openstreetmap.org/reverse?format=jsonv2&lat=$Lat&lon=$Lng&zoom=3"
    $resp = Invoke-RestMethod -Uri $url -Headers @{ "User-Agent" = "SakthivelCyclingSite/1.0 (personal portfolio sync)" }
    $country = if ($resp.address.country) { $resp.address.country } else { "Unknown" }
    $Cache[$key] = $country
    return $country
  } catch {
    $Cache[$key] = "Unknown"
    return "Unknown"
  }
}

Write-Host "Fetching athlete profile..."
$athlete = Invoke-Strava "/athlete"
$athleteId = $athlete.id
Write-Host "Athlete: $($athlete.firstname) $($athlete.lastname) (#$athleteId)"

Write-Host "Fetching stats..."
$stats = $null
try { $stats = Invoke-Strava "/athletes/$athleteId/stats" } catch { Write-Warning "Stats unavailable: $_" }

Write-Host "Listing all activities..."
$activities = @()
$page = 1
do {
  $batch = @(Invoke-Strava "/athlete/activities" @{ page = $page; per_page = 100 })
  if (-not $batch -or $batch.Count -eq 0) { break }
  $activities += $batch
  Write-Host "  page $page → $($batch.Count) activities (total $($activities.Count))"
  $page++
  if ($MaxActivities -gt 0 -and $activities.Count -ge $MaxActivities) {
    $activities = $activities | Select-Object -First $MaxActivities
    break
  }
  Start-Sleep -Milliseconds 200
} while ($batch.Count -eq 100)

$countryCache = @{}
$detailed = @()
$photosOut = @()
$i = 0

foreach ($summary in $activities) {
  $i++
  Write-Host "[$i/$($activities.Count)] $($summary.name) ($($summary.id))"
  $detail = $null
  try {
    $detail = Invoke-Strava "/activities/$($summary.id)" @{ include_all_efforts = "false" }
  } catch {
    Write-Warning "  detail failed: $_"
    $detail = $summary
  }

  $latlng = @()
  if (-not $SkipStreams -and $summary.map -and $summary.map.summary_polyline) {
    try {
      $streams = Invoke-Strava "/activities/$($summary.id)/streams" @{ keys = "latlng"; key_by_type = "true" }
      if ($streams.latlng -and $streams.latlng.data) {
        # downsample for web payload
        $raw = @($streams.latlng.data)
        $step = [Math]::Max(1, [Math]::Floor($raw.Count / 400))
        for ($s = 0; $s -lt $raw.Count; $s += $step) {
          $pt = $raw[$s]
          $latlng += ,@([double]$pt[0], [double]$pt[1])
        }
      }
    } catch {
      Write-Warning "  stream failed: $_"
    }
  }

  $country = "Unknown"
  $start = $null
  if ($detail.start_latlng -and $detail.start_latlng.Count -ge 2) {
    $start = @([double]$detail.start_latlng[0], [double]$detail.start_latlng[1])
    $country = Get-CountryFromLatLng -Lat $start[0] -Lng $start[1] -Cache $countryCache
  } elseif ($detail.location_country) {
    $country = $detail.location_country
  }

  $activityPhotos = @()
  if (-not $SkipPhotos -and $detail.total_photo_count -gt 0) {
    try {
      $ph = Invoke-Strava "/activities/$($summary.id)/photos" @{ size = 600 }
      foreach ($p in @($ph)) {
        $urls = $p.urls
        $src = $null
        if ($urls) {
          if ($urls.'600') { $src = $urls.'600' }
          elseif ($urls.PSObject.Properties.Name.Count) {
            $src = $urls.($urls.PSObject.Properties.Name | Select-Object -First 1)
          }
        }
        if (-not $src) { continue }
        $fileName = "$($summary.id)_$($p.unique_id -replace '[^a-zA-Z0-9_-]','').jpg"
        $dest = Join-Path $PhotoDir $fileName
        try {
          Invoke-WebRequest -Uri $src -OutFile $dest -UseBasicParsing
          $local = "assets/photos/$fileName"
          $activityPhotos += @{
            id       = $p.unique_id
            local    = $local
            caption  = $p.caption
            created  = $p.created_at
            source   = $src
          }
          $photosOut += @{
            activityId = $summary.id
            activityName = $summary.name
            local = $local
            caption = $p.caption
            created = $p.created_at
          }
        } catch {
          Write-Warning "  photo download failed"
        }
      }
    } catch {
      Write-Warning "  photos endpoint failed: $_"
    }
  }

  $detailed += [ordered]@{
    id                 = $summary.id
    name               = $detail.name
    type               = $detail.sport_type
    sport              = $detail.type
    date               = $detail.start_date_local
    timezone           = $detail.timezone
    distance_m         = [math]::Round([double]$detail.distance, 1)
    moving_time_s      = [int]$detail.moving_time
    elapsed_time_s     = [int]$detail.elapsed_time
    elevation_m        = [math]::Round([double]$detail.total_elevation_gain, 1)
    average_speed_mps  = [double]$detail.average_speed
    max_speed_mps      = [double]$detail.max_speed
    average_watts      = $detail.average_watts
    weighted_watts     = $detail.weighted_average_watts
    kilojoules         = $detail.kilojoules
    calories           = $detail.calories
    average_heartrate  = $detail.average_heartrate
    max_heartrate      = $detail.max_heartrate
    suffer_score       = $detail.suffer_score
    device_name        = $detail.device_name
    gear_id            = $detail.gear_id
    description        = $detail.description
    country            = $country
    city               = $detail.location_city
    state              = $detail.location_state
    start_latlng       = $start
    polyline           = if ($detail.map) { $detail.map.summary_polyline } else { $null }
    latlng             = $latlng
    photo_count        = [int]$detail.total_photo_count
    photos             = $activityPhotos
    strava_url         = "https://www.strava.com/activities/$($summary.id)"
  }

  Start-Sleep -Milliseconds 250
}

# Country rollup
$byCountry = @{}
foreach ($a in $detailed) {
  $c = if ($a.country) { $a.country } else { "Unknown" }
  if (-not $byCountry.ContainsKey($c)) {
    $byCountry[$c] = [ordered]@{ country = $c; rides = 0; distance_m = 0; elevation_m = 0; moving_time_s = 0 }
  }
  $byCountry[$c].rides++
  $byCountry[$c].distance_m += $a.distance_m
  $byCountry[$c].elevation_m += $a.elevation_m
  $byCountry[$c].moving_time_s += $a.moving_time_s
}

$countries = @($byCountry.Values | Sort-Object { -$_.distance_m })

$totals = [ordered]@{
  activities     = $detailed.Count
  distance_m     = ($detailed | Measure-Object -Property distance_m -Sum).Sum
  elevation_m    = ($detailed | Measure-Object -Property elevation_m -Sum).Sum
  moving_time_s  = ($detailed | Measure-Object -Property moving_time_s -Sum).Sum
  photos         = $photosOut.Count
  countries      = $countries.Count
}

$payload = [ordered]@{
  synced_at = (Get-Date).ToUniversalTime().ToString("o")
  athlete   = [ordered]@{
    id         = $athlete.id
    username   = $athlete.username
    firstname  = $athlete.firstname
    lastname   = $athlete.lastname
    city       = $athlete.city
    state      = $athlete.state
    country    = $athlete.country
    sex        = $athlete.sex
    weight     = $athlete.weight
    profile    = $athlete.profile
    profile_medium = $athlete.profile_medium
    bio        = $athlete.bio
    strava_url = "https://www.strava.com/athletes/$($athlete.id)"
  }
  stats     = $stats
  totals    = $totals
  countries = $countries
  photos    = $photosOut
  activities = $detailed
}

$outFile = Join-Path $DataDir "strava.json"
$payload | ConvertTo-Json -Depth 12 | Set-Content -Path $outFile -Encoding UTF8
Write-Host ""
Write-Host "Wrote $outFile"
Write-Host ("Activities: {0} | Photos: {1} | Countries: {2} | Distance: {3:N0} km" -f `
  $totals.activities, $totals.photos, $totals.countries, ($totals.distance_m / 1000))
