<#
  Startet den Teamvergleich aus Teamvergleich.config.json (liegt im selben Verzeichnis).

  Die Konfiguration enthaelt Namen, Rollen und Wochenstunden und ist deshalb von Git
  ausgeschlossen. Stunden oder Zuordnungen dort aendern und dieses Skript erneut starten:

      .\Teamvergleich_starten.ps1
      .\Teamvergleich_starten.ps1 -Open
      .\Teamvergleich_starten.ps1 -RefreshCache

  Die Rohdaten vom Server landen im Ordner "cache" (von Git ausgeschlossen). Ein weiterer Lauf
  innerhalb von 24 Stunden ("CacheMaxAgeHours" in der Konfiguration) rechnet daraus in rund einer
  Minute statt 20 neu zu laden - fuer Text- und Layoutaenderungen. -RefreshCache laedt frisch.

  Quelltext bewusst ASCII: PS 5.1 liest BOM-lose Skripte als ANSI. Namen mit Umlauten
  kommen deshalb aus der JSON-Datei (UTF-8), nie aus diesem Skript.
#>
param(
    [string]$ConfigFile = (Join-Path $PSScriptRoot 'Teamvergleich.config.json'),
    [switch]$ShowMembers,
    [switch]$Open,
    [switch]$RefreshCache
)
$ErrorActionPreference = 'Stop'
if (-not (Test-Path $ConfigFile)) { throw "Konfiguration nicht gefunden: $ConfigFile" }
# Erst in eine Variable: ConvertFrom-Json gibt in PS 5.1 ein Array als EIN Objekt in die Pipeline.
$cfg = Get-Content $ConfigFile -Raw -Encoding UTF8 | ConvertFrom-Json

$teams = @(foreach ($t in @($cfg.Teams)) {
    # SprintPath auch bei ausgelassenen Teams: Arbeit in ihren Sprints zaehlt dann als "andere Teams"
    if ($t.Skip) { @{ Name = [string]$t.Name; Skip = [string]$t.Skip; SprintPath = [string]$t.SprintPath }; continue }
    @{
        Name       = [string]$t.Name
        SprintPath = [string]$t.SprintPath
        NotCounted = @(@($t.NotCounted) | Where-Object { $_ } | ForEach-Object { [string]$_ })
        Members    = @(foreach ($m in @($t.Members)) {
            $mitglied = @{ Name = [string]$m.Name; AssignedTo = [string]$m.Name; Tfvc = [string]$m.Konto; Role = [string]$m.Rolle }
            # Nur uebergeben, was dasteht: [double]$null waere 0 h statt der Vollzeit-Vorgabe des Werkzeugs
            if ($null -ne $m.Hours) { $mitglied.Hours = [double]$m.Hours }
            $mitglied
        })
    }
})
$imVergleich = @($teams | Where-Object { -not $_.Skip })
$personen = ($imVergleich | ForEach-Object { $_.Members.Count } | Measure-Object -Sum).Sum
Write-Host ("{0} Teams im Vergleich, {1} Personen, {2} Teams ausgelassen" -f $imVergleich.Count, $personen, (@($teams | Where-Object { $_.Skip }).Count))

$out = Join-Path $PSScriptRoot ("Teamvergleich_{0}.html" -f (Get-Date).ToString('yyyy-MM-dd'))
$params = @{
    CollectionUrl = [string]$cfg.CollectionUrl
    Teams         = $teams
    Note          = [string]$cfg.Note
    Findings      = @($cfg.Findings)
    Limitations   = @($cfg.Limitations)
    # Historie fuer Wiedereroeffnungen, Sprint-Verlaesslichkeit und umgesetzte User Storys/Fehler;
    # "WithHistory": false spart rund zehn Minuten

    WithHistory   = if ($null -ne $cfg.WithHistory) { [bool]$cfg.WithHistory } else { $true }
    WorkDaysPerYear = if ($cfg.WorkDaysPerYear) { [double]$cfg.WorkDaysPerYear } else { 223 }
    OutFile       = $out
    ShowMembers   = [bool]$ShowMembers
    Open          = [bool]$Open
    CacheDir      = Join-Path $PSScriptRoot 'cache'
    RefreshCache  = [bool]$RefreshCache
}
# Optionale Felder nur, wenn gesetzt - sonst gelten die Vorgaben des Werkzeugs (12 Monate, 40 h, api-version, 24 h).
# Ein fehlendes Feld als 0 oder leer weiterzureichen hiesse: leerer Bericht, lauter Nullen, HTTP 400.
foreach ($feld in 'ApiVersion', 'FteHours', 'Months', 'CacheMaxAgeHours') {
    if ($null -ne $cfg.$feld -and "$($cfg.$feld)" -ne '') { $params[$feld] = $cfg.$feld }
}
# Git-Repositories dieser Projekte zaehlen als eigene Zeile "Git-Commits"; "*" = alle Projekte
# (ein Projekt wie eEvolution Web rund zwei Minuten mehr, alle Projekte rund neun)
$gitProjekte = @(@($cfg.GitProjects) | Where-Object { $_ } | ForEach-Object { [string]$_ })
if ($gitProjekte.Count) { $params['GitProjects'] = $gitProjekte }
& (Join-Path $PSScriptRoot 'TfsPersonalReport.ps1') @params
