<#
  Startet den Teamvergleich aus Teamvergleich.config.json (liegt im selben Verzeichnis).

  Die Konfiguration enthaelt Namen, Rollen und Wochenstunden und ist deshalb von Git
  ausgeschlossen. Stunden oder Zuordnungen dort aendern und dieses Skript erneut starten:

      .\Teamvergleich_starten.ps1
      .\Teamvergleich_starten.ps1 -Open

  Quelltext bewusst ASCII: PS 5.1 liest BOM-lose Skripte als ANSI. Namen mit Umlauten
  kommen deshalb aus der JSON-Datei (UTF-8), nie aus diesem Skript.
#>
param(
    [string]$ConfigFile = (Join-Path $PSScriptRoot 'Teamvergleich.config.json'),
    [switch]$ShowMembers,
    [switch]$Open
)
$ErrorActionPreference = 'Stop'
if (-not (Test-Path $ConfigFile)) { throw "Konfiguration nicht gefunden: $ConfigFile" }
# Erst in eine Variable: ConvertFrom-Json gibt in PS 5.1 ein Array als EIN Objekt in die Pipeline.
$cfg = Get-Content $ConfigFile -Raw -Encoding UTF8 | ConvertFrom-Json

$teams = @(foreach ($t in @($cfg.Teams)) {
    if ($t.Skip) { @{ Name = [string]$t.Name; Skip = [string]$t.Skip }; continue }
    @{
        Name       = [string]$t.Name
        SprintPath = [string]$t.SprintPath
        NotCounted = @(@($t.NotCounted) | Where-Object { $_ } | ForEach-Object { [string]$_ })
        Members    = @(foreach ($m in @($t.Members)) {
            @{ Name = [string]$m.Name; AssignedTo = [string]$m.Name; Tfvc = [string]$m.Konto; Hours = [double]$m.Hours; Role = [string]$m.Rolle }
        })
    }
})
$imVergleich = @($teams | Where-Object { -not $_.Skip })
$personen = ($imVergleich | ForEach-Object { $_.Members.Count } | Measure-Object -Sum).Sum
Write-Host ("{0} Teams im Vergleich, {1} Personen, {2} Teams ausgelassen" -f $imVergleich.Count, $personen, (@($teams | Where-Object { $_.Skip }).Count))

$out = Join-Path $PSScriptRoot ("Teamvergleich_{0}.html" -f (Get-Date).ToString('yyyy-MM-dd'))
$params = @{
    CollectionUrl = [string]$cfg.CollectionUrl
    ApiVersion    = [string]$cfg.ApiVersion
    FteHours      = [double]$cfg.FteHours
    Months        = [int]$cfg.Months
    Teams         = $teams
    Note          = [string]$cfg.Note
    Limitations   = @($cfg.Limitations)
    # Historie fuer Wiedereroeffnungen und Sprint-Verlaesslichkeit; "WithHistory": false spart gut zwei Minuten
    WithHistory   = if ($null -ne $cfg.WithHistory) { [bool]$cfg.WithHistory } else { $true }
    WorkDaysPerYear = if ($cfg.WorkDaysPerYear) { [double]$cfg.WorkDaysPerYear } else { 223 }
    OutFile       = $out
    ShowMembers   = [bool]$ShowMembers
    Open          = [bool]$Open
}
& (Join-Path $PSScriptRoot 'TfsPersonalReport.ps1') @params
