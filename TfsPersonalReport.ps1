<#
.SYNOPSIS
    Erzeugt eine optisch aufbereitete Personalauswertung (HTML-Dashboard) aus
    einem lokalen TFS / Azure DevOps Server.

.DESCRIPTION
    Holt ueber die REST-API:
      * Work Items (Aufgaben), die dir zugeordnet sind/waren, der letzten N Monate
      * TFVC-Changesets (Check-ins), die du committet hast

    und berechnet Kennzahlen fuer dein Personalgespraech:
      1. Geplant vs. tatsaechlich  (OriginalEstimate vs. CompletedWork, Schaetzgenauigkeit)
      2. Termintreue & Durchlaufzeit (Cycle Time)
      3. Volumen & Typen           (Anzahl, nach Typ/Prioritaet/Monat)
      4. Code-Aktivitaet aus TFVC  (Changesets, geaenderte Dateien)

    Ergebnis: eine eigenstaendige HTML-Datei (Inline-SVG-Diagramme, kein Internet
    noetig), die sich im Browser oeffnen und als PDF drucken laesst.

.PARAMETER CollectionUrl
    Basis-URL der TFS-Collection, z.B. http://tfs-server:8080/tfs/DefaultCollection
    oder https://devops.firma.local/DefaultCollection

.PARAMETER Project
    Name des Team-Projekts (wie in TFS angezeigt).

.PARAMETER Months
    Auswertungszeitraum in Monaten rueckwirkend. Standard: 12.

.PARAMETER Pat
    Optionaler Personal Access Token. Ohne Angabe wird der angemeldete
    Windows-Benutzer verwendet (integrierte Authentifizierung / NTLM).

.PARAMETER TfvcAuthor
    Autor-Kennung fuer die Changeset-Suche, z.B. DOMAENE\benutzer.
    Standard: aktueller Windows-Benutzer.

.PARAMETER ApiVersion
    REST-API-Version. Standard 5.0. Bei sehr alten Servern ggf. auf 3.0 / 2.0
    senken (TFS 2015 = 2.x, 2017 = 3.x, 2018 = 4.x, DevOps Server 2019+ = 5.x).

.PARAMETER IncludeChangesetFiles
    Holt pro Changeset die Anzahl geaenderter Dateien (zusaetzliche API-Aufrufe,
    langsamer, dafuer detaillierter).

.PARAMETER WithHandovers
    Beruecksichtigt uebernommene Aufgaben. Hintergrund: [System.AssignedTo] nennt
    immer nur den HEUTIGEN Bearbeiter, CompletedWork ist aber die Gesamtbuchung
    aller Beteiligten. Wer eine angefangene Aufgabe uebernimmt, erbt damit den
    Aufwand seines Vorgaengers und sieht in der Schaetzgenauigkeit schlechter aus,
    als er gearbeitet hat; wer abgibt, verliert seine Stunden ganz aus der Statistik.

    Mit diesem Schalter wird je geschaetzter Aufgabe die Revisionshistorie geholt
    und jede Stundenbuchung der Person zugeordnet, der die Aufgabe im Moment der
    Buchung zugewiesen war. Der Report weist die Schaetzgenauigkeit dann zusaetzlich
    nur ueber die allein bearbeiteten Aufgaben aus.

    Kostet einen API-Aufruf je geschaetzter Aufgabe (Richtwert: 500 Aufgaben
    rund 8 Minuten), deshalb optional.

.PARAMETER SkipCertCheck
    Ignoriert Zertifikatsfehler (selbstsigniertes HTTPS im Firmennetz).

.PARAMETER Demo
    Nutzt Beispieldaten statt des echten Servers - zum Ansehen des Reports.

.PARAMETER Open
    Oeffnet den fertigen Report automatisch im Standardbrowser.

.EXAMPLE
    # Erst mal nur ansehen, wie der Report aussieht:
    .\TfsPersonalReport.ps1 -Demo -Open

.EXAMPLE
    # Echte Auswertung mit angemeldetem Windows-Benutzer:
    .\TfsPersonalReport.ps1 -CollectionUrl "http://tfs:8080/tfs/DefaultCollection" -Project "MeinProjekt" -Open

.EXAMPLE
    # Mit Personal Access Token und HTTPS (selbstsigniert):
    .\TfsPersonalReport.ps1 -CollectionUrl "https://devops.firma.local/DefaultCollection" -Project "MeinProjekt" -Pat $env:TFS_PAT -SkipCertCheck -IncludeChangesetFiles -Open
#>

[CmdletBinding()]
param(
    [string]$CollectionUrl,
    [string]$Project,
    [int]$Months = 12,
    [string]$Pat,
    [System.Management.Automation.PSCredential]$Credential,
    [string]$TfvcAuthor,
    [string]$Name,
    [string]$AssignedTo = '@Me',
    [hashtable[]]$Developers,
    [object[]]$Teams,
    [switch]$ShowMembers,
    [string]$Note,
    [object[]]$Limitations,
    [switch]$Compare,
    [double]$FteHours = 40,
    [string]$ApiVersion = '5.0',
    [string]$OutFile,
    [switch]$IncludeChangesetFiles,
    [switch]$WithHandovers,
    [string]$BookedType = 'Aufgabe',
    [switch]$AllTypes,
    [switch]$SkipCertCheck,
    [switch]$Demo,
    [switch]$Open
)

$ErrorActionPreference = 'Stop'
$deDE = [System.Globalization.CultureInfo]::GetCultureInfo('de-DE')
$inv  = [System.Globalization.CultureInfo]::InvariantCulture  # fuer SVG-Koordinaten (Dezimalpunkt!)

# Aufwandsfelder werden im TFS auf den Elternvorgang hochgerechnet: eine User Story oder ein
# Fehlerbericht traegt die Summe seiner Unteraufgaben. Gebucht wird aber nur auf der untersten
# Ebene. Wer beide Ebenen in dieselbe Summe wirft, zaehlt jede Stunde zweimal - deshalb zaehlen
# alle Aufwandskennzahlen nur Vorgaenge vom gebuchten Typ. -AllTypes hebt die Einschraenkung auf,
# -BookedType benennt den Typ um, falls eine Collection ihn anders nennt (z.B. 'Task').
$script:BookedTypeName = $BookedType
$script:CountAllTypes  = [bool]$AllTypes
# Verworfene Vorgaenge: weder erledigt noch offen.
$script:RemovedStates  = @('Removed','Entfernt')

function Select-BookedItems {
    param($Items)
    $all = @($Items)
    if ($script:CountAllTypes) { return $all }
    $sel = @($all | Where-Object { $_.Type -eq $script:BookedTypeName })
    # Heisst der Typ in dieser Collection anders (englisch 'Task', eigene Prozessvorlage), waeren
    # sonst stillschweigend alle Aufwandskennzahlen null. Einmal warnen und die Typen nennen.
    if ($sel.Count -eq 0 -and $all.Count -gt 0 -and -not $script:TypeWarned) {
        $script:TypeWarned = $true
        $vorhanden = ($all | Select-Object -ExpandProperty Type -Unique | Sort-Object) -join ', '
        Write-Warning "Kein Vorgang vom Typ '$($script:BookedTypeName)' gefunden. Vorhandene Typen: $vorhanden. Mit -BookedType den richtigen Typ waehlen oder mit -AllTypes den Filter abschalten."
    }
    return $sel
}

function Get-TypeScopeNote {
    if ($script:CountAllTypes) {
        return 'Alle Vorgangsarten gezaehlt (-AllTypes). Achtung: Aufwaende von Elternvorgaengen und ihren Unteraufgaben werden dabei doppelt gezaehlt.'
    }
    return "Aufwandskennzahlen zaehlen nur Vorgaenge vom Typ '$($script:BookedTypeName)'. Elternvorgaenge tragen nur die hochgerechnete Summe ihrer Unteraufgaben und wuerden doppelt zaehlen."
}

# ---------------------------------------------------------------------------
# Hilfsfunktionen
# ---------------------------------------------------------------------------

function fmt {
    param([double]$Value, [int]$Decimals = 1)
    return $Value.ToString("N$Decimals", $deDE)
}

function Format-Metric {
    param([double]$Value, [string]$Type)
    if ($Type -eq 'int') { return [string][int][math]::Round($Value) }
    elseif ($Type -eq 'h') { return "$(fmt $Value 0) h" }
    elseif ($Type -eq 'dec') { return (fmt $Value 1) }
    else { return "$(fmt $Value 0) %" }
}

function Esc {
    param([string]$Text)
    if ($null -eq $Text) { return '' }
    return ($Text -replace '&', '&amp;' -replace '<', '&lt;' -replace '>', '&gt;' -replace '"', '&quot;')
}

function Get-MonthList {
    param([int]$Count)
    $now = Get-Date
    $list = @()
    for ($i = $Count - 1; $i -ge 0; $i--) {
        $d = $now.AddMonths(-$i)
        $list += [pscustomobject]@{
            Key   = $d.ToString('yyyy-MM')
            Label = $d.ToString('MMM yy', $deDE)
        }
    }
    return $list
}

# ---------------------------------------------------------------------------
# TFS REST-Aufruf
# ---------------------------------------------------------------------------

function Invoke-Tfs {
    param(
        [string]$Url,
        [string]$Method = 'GET',
        $Body
    )
    # Leerzeichen in Collection-/Projektnamen URL-sicher machen
    $Url = $Url -replace ' ', '%20'
    $headers = @{}
    if ($Credential) {
        # Windows-/Firmen-Konto: DOMAIN\user : passwort  -> Basic
        $plain = $Credential.GetNetworkCredential()
        $pair = "$($Credential.UserName):$($plain.Password)"
        $headers['Authorization'] = "Basic " + [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($pair))
    }
    elseif ($Pat) {
        # PAT  -> ":token"  |  Benutzer:Passwort -> "user:pass" (enthaelt bereits ':')
        $cred = if ($Pat -match ':') { $Pat } else { ":$Pat" }
        $token = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($cred))
        $headers['Authorization'] = "Basic $token"
    }
    $params = @{
        Uri         = $Url
        Method      = $Method
        Headers     = $headers
        ContentType = 'application/json'
        ErrorAction = 'Stop'
    }
    if (-not $Pat -and -not $Credential) { $params['UseDefaultCredentials'] = $true }
    if ($Body) {
        # PS 5.1 sendet einen String-Body nicht als UTF-8. Ein Umlaut in der WIQL - etwa ein
        # Anzeigename wie 'Kuehn' mit echtem ue - quittiert der Server dann mit 400 Bad Request.
        # Deshalb ausdruecklich als UTF-8-Bytes mit Zeichensatzangabe.
        $params['ContentType'] = 'application/json; charset=utf-8'
        $params['Body'] = [System.Text.Encoding]::UTF8.GetBytes(($Body | ConvertTo-Json -Depth 6))
    }
    return Invoke-RestMethod @params
}

# ---------------------------------------------------------------------------
# Daten laden: Work Items
# ---------------------------------------------------------------------------

function Get-WorkItemData {
    param([string]$Base, [string]$Proj, [int]$Days, [string]$ApiVer, [string]$AssignedTo = '@Me')

    # @Me unquoted; konkrete Person in Hochkommas (Anzeigename oder DOMAIN\konto)
    $cond = if (-not $AssignedTo -or $AssignedTo -eq '@Me') { '@Me' } else { "'" + ($AssignedTo -replace "'", "''") + "'" }
    $wiql = "SELECT [System.Id] FROM WorkItems " +
            "WHERE [System.AssignedTo] = $cond AND [System.ChangedDate] >= @Today - $Days " +
            "ORDER BY [System.ChangedDate] DESC"

    # Mit Projekt -> nur dieses Projekt; ohne Projekt -> gesamte Collection (alle Kundenprojekte)
    if ($Proj) {
        $wiqlUrl = "$Base/$Proj/_apis/wit/wiql?api-version=$ApiVer"
        Write-Host "  -> WIQL-Abfrage (Projekt '$Proj')..." -ForegroundColor DarkGray
    } else {
        $wiqlUrl = "$Base/_apis/wit/wiql?api-version=$ApiVer"
        Write-Host "  -> WIQL-Abfrage (gesamte Collection)..." -ForegroundColor DarkGray
    }
    $res = Invoke-Tfs -Url $wiqlUrl -Method POST -Body @{ query = $wiql }
    # NICHT @($res.workItems.id): Bei null Treffern macht PS 5.1 daraus @($null) mit Count 1,
    # die Leer-Pruefung greift nicht und der Folgeaufruf geht mit leerem ids= an den Server
    # ("A value is required but was not present in the request").
    $ids = @(@($res.workItems) | ForEach-Object { $_.id } | Where-Object { $null -ne $_ })
    Write-Host "     $($ids.Count) Aufgaben gefunden." -ForegroundColor DarkGray
    if ($ids.Count -eq 0) { return @() }

    $fields = @(
        'System.Id','System.Title','System.WorkItemType','System.State',
        'System.CreatedDate','System.ChangedDate',
        'Microsoft.VSTS.Scheduling.OriginalEstimate',
        'Microsoft.VSTS.Scheduling.CompletedWork',
        'Microsoft.VSTS.Scheduling.RemainingWork',
        'Microsoft.VSTS.Scheduling.DueDate',
        'Microsoft.VSTS.Common.Priority',
        'Microsoft.VSTS.Common.ClosedDate',
        'Microsoft.VSTS.Common.ResolvedDate',
        'Microsoft.VSTS.Common.StateChangeDate',
        'System.TeamProject','System.IterationPath','System.AreaPath'
    ) -join ','

    $items = @()
    for ($i = 0; $i -lt $ids.Count; $i += 200) {
        $end = [math]::Min($i + 199, $ids.Count - 1)
        $chunk = ($ids[$i..$end]) -join ','
        $wi = Invoke-Tfs -Url "$Base/_apis/wit/workitems?ids=$chunk&fields=$fields&api-version=$ApiVer"
        foreach ($w in $wi.value) {
            $f = $w.fields
            $items += [pscustomobject]@{
                Id        = $w.id
                Title     = $f.'System.Title'
                Type      = $f.'System.WorkItemType'
                State     = $f.'System.State'
                Created   = if ($f.'System.CreatedDate') { [datetime]$f.'System.CreatedDate' } else { $null }
                Changed   = if ($f.'System.ChangedDate') { [datetime]$f.'System.ChangedDate' } else { $null }
                Closed    = if ($f.'Microsoft.VSTS.Common.ClosedDate') { [datetime]$f.'Microsoft.VSTS.Common.ClosedDate' }
                            elseif ($f.'Microsoft.VSTS.Common.ResolvedDate') { [datetime]$f.'Microsoft.VSTS.Common.ResolvedDate' }
                            elseif ($f.'Microsoft.VSTS.Common.StateChangeDate') { [datetime]$f.'Microsoft.VSTS.Common.StateChangeDate' }
                            else { $null }
                Due       = if ($f.'Microsoft.VSTS.Scheduling.DueDate') { [datetime]$f.'Microsoft.VSTS.Scheduling.DueDate' } else { $null }
                Original  = [double]($f.'Microsoft.VSTS.Scheduling.OriginalEstimate')
                Completed = [double]($f.'Microsoft.VSTS.Scheduling.CompletedWork')
                Remaining = [double]($f.'Microsoft.VSTS.Scheduling.RemainingWork')
                Priority  = $f.'Microsoft.VSTS.Common.Priority'
                Project   = $f.'System.TeamProject'
                Iteration = $f.'System.IterationPath'
                Area      = $f.'System.AreaPath'
            }
        }
    }
    return $items
}

# ---------------------------------------------------------------------------
# Daten laden: Revisionshistorie (wer hat wann Stunden gebucht?)
# ---------------------------------------------------------------------------

function Get-AccountName {
    <#  "Jane Doe <DOMAENE\jdoe>" -> "jdoe"; leere Werte bleiben leer.  #>
    param([string]$Identity)
    if ([string]::IsNullOrWhiteSpace($Identity)) { return '' }
    if ($Identity -match '\\([^\\>]+)>?\s*$') { return $Matches[1].ToLower() }
    return $Identity.Trim().ToLower()
}

function Get-ItemOwnership {
    <#
      Ermittelt je Work Item, wer die gebuchten Stunden geleistet hat.

      Die Revisionshistorie liefert pro Aenderung nur die GEAENDERTEN Felder.
      System.AssignedTo taucht also nur beim Wechsel auf - der Startwert steckt
      im oldValue der ersten Aenderung. Buchungen erkennt man an der Differenz
      von CompletedWork; zugerechnet werden sie der Person, der das Item zum
      Buchungszeitpunkt zugewiesen war.

      Rueckgabe: Hashtable Id -> @{ Owner; Hours (Hashtable Konto->Stunden);
                                    Foreign; Own; Contributors }
    #>
    param([string]$Base, [string]$ApiVer, [int[]]$Ids)

    $map = @{}
    $n = 0
    foreach ($id in $Ids) {
        $n++
        if ($n % 25 -eq 0) { Write-Host ("     Historie {0}/{1} ..." -f $n, $Ids.Count) -ForegroundColor DarkGray }
        try {
            $res = Invoke-Tfs -Url "$Base/_apis/wit/workitems/$id/updates?api-version=$ApiVer"
        } catch {
            Write-Verbose "Historie fuer Work Item $id nicht ladbar: $($_.Exception.Message)"
            continue
        }

        $current = ''
        $seeded  = $false
        $hours   = @{}
        foreach ($u in ($res.value | Sort-Object rev)) {
            if (-not $u.fields) { continue }
            $names = $u.fields.PSObject.Properties.Name

            if ($names -contains 'System.AssignedTo') {
                $a = $u.fields.'System.AssignedTo'
                if (-not $seeded) { $current = Get-AccountName ([string]$a.oldValue); $seeded = $true }
                $current = Get-AccountName ([string]$a.newValue)
            }

            if ($names -contains 'Microsoft.VSTS.Scheduling.CompletedWork') {
                $c = $u.fields.'Microsoft.VSTS.Scheduling.CompletedWork'
                $old = if ($null -ne $c.oldValue) { [double]$c.oldValue } else { 0.0 }
                $new = if ($null -ne $c.newValue) { [double]$c.newValue } else { 0.0 }
                $delta = $new - $old
                if ($delta -gt 0.001 -and $current) {
                    if (-not $hours.ContainsKey($current)) { $hours[$current] = 0.0 }
                    $hours[$current] += $delta
                }
            }
        }

        # Inhaber ist, wem das Item am Ende der Historie zugewiesen ist - genau die
        # Person, ueber die auch die WIQL-Abfrage gelaufen ist.
        $owner = $current
        $own = 0.0; $foreign = 0.0
        foreach ($k in $hours.Keys) {
            if ($owner -and $k -eq $owner) { $own += $hours[$k] } else { $foreign += $hours[$k] }
        }
        # Ohne erkennbaren Inhaber laesst sich nichts zurechnen - dann gilt nichts als fremd.
        if (-not $owner) { $own = 0.0; $foreign = 0.0 }

        $map[[int]$id] = @{
            Owner        = $owner
            Hours        = $hours
            Own          = $own
            Foreign      = $foreign
            Contributors = @($hours.Keys | Where-Object { $_ -ne $owner })
        }
    }
    return $map
}

function Add-HandoverInfo {
    <#
      Haengt jedem Work Item an, wie viele der gebuchten Stunden von anderen
      stammen. Ein blosser Zuweisungswechsel zaehlt bewusst NICHT als Mitarbeit:
      In vielen Teams laeuft die Ticketverteilung ueber zwischengeschaltete Konten,
      die selbst nie Stunden buchen.

      Mit -TeamAccounts gilt die Teamsicht: Fremd ist nur, was jemand AUSSERHALB
      des Teams gebucht hat. Uebergaben innerhalb des Teams verzerren die
      Teamsumme nicht - die Stunden gehoeren dem Team so oder so.
    #>
    param($Items, [hashtable]$Ownership, [string[]]$TeamAccounts)
    $team = $null
    if ($TeamAccounts) {
        $team = @{}
        foreach ($a in $TeamAccounts) { if ($a) { $team[$a.ToLower()] = $true } }
    }
    foreach ($it in @($Items)) {
        $info = if ($Ownership -and $Ownership.ContainsKey([int]$it.Id)) { $Ownership[[int]$it.Id] } else { $null }
        $foreign = 0.0
        $contrib = @()
        if ($info -and $team) {
            foreach ($k in $info.Hours.Keys) {
                if (-not $team.ContainsKey($k)) { $foreign += [double]$info.Hours[$k]; $contrib += $k }
            }
        } elseif ($info) {
            $foreign = [double]$info.Foreign; $contrib = @($info.Contributors)
        }
        $it | Add-Member -NotePropertyName ForeignHours -NotePropertyValue $foreign -Force
        $it | Add-Member -NotePropertyName SoloWork -NotePropertyValue ($foreign -le 0.001) -Force
        $it | Add-Member -NotePropertyName Contributors -NotePropertyValue $contrib -Force
    }
}

function Get-SoloStats {
    <#  Schaetzkennzahlen nur ueber die allein bearbeiteten Aufgaben.  #>
    param($EstItems)
    $est = @($EstItems)
    $known = @($est | Where-Object { $null -ne $_.PSObject.Properties['SoloWork'] })
    if ($known.Count -eq 0) { return $null }
    $solo = @($known | Where-Object { $_.SoloWork })
    $planned = [double](($solo | Measure-Object Original -Sum).Sum)
    $actual  = [double](($solo | Measure-Object Completed -Sum).Sum)
    return [pscustomobject]@{
        Count        = $solo.Count
        TotalCount   = $known.Count
        SharedCount  = $known.Count - $solo.Count
        Planned      = $planned
        Actual       = $actual
        Accuracy     = if ($planned -gt 0) { 100 * $actual / $planned } else { 0 }
        Saldo        = $actual - $planned
        ForeignHours = [double](($known | Measure-Object ForeignHours -Sum).Sum)
    }
}

# ---------------------------------------------------------------------------
# Daten laden: TFVC-Changesets
# ---------------------------------------------------------------------------

function Get-ChangesetData {
    param([string]$Base, [string]$Author, [datetime]$From, [datetime]$To, [string]$ApiVer, [bool]$WithFiles)

    $fromS = $From.ToString('yyyy-MM-dd')
    $toS   = $To.ToString('yyyy-MM-dd')
    $authorEnc = [uri]::EscapeDataString($Author)
    $url = "$Base/_apis/tfvc/changesets?searchCriteria.author=$authorEnc&searchCriteria.fromDate=$fromS&searchCriteria.toDate=$toS&" + '$top=10000' + "&api-version=$ApiVer"

    Write-Host "  -> Changesets von '$Author'..." -ForegroundColor DarkGray
    $res = Invoke-Tfs -Url $url
    $list = @()
    foreach ($c in $res.value) {
        $files = $null
        if ($WithFiles) {
            try {
                $ch = Invoke-Tfs -Url "$Base/_apis/tfvc/changesets/$($c.changesetId)/changes?api-version=$ApiVer"
                $files = if ($ch.count) { [int]$ch.count } else { @($ch.value).Count }
            } catch { $files = $null }
        }
        $list += [pscustomobject]@{
            Id      = $c.changesetId
            Date    = [datetime]$c.createdDate
            Comment = $c.comment
            Files   = $files
        }
    }
    Write-Host "     $($list.Count) Changesets gefunden." -ForegroundColor DarkGray
    return $list
}

# ---------------------------------------------------------------------------
# Demo-Daten
# ---------------------------------------------------------------------------

function New-DemoWorkItems {
    # IdOffset: mehrere Demo-Personen in einem Team brauchen disjunkte IDs, sonst haelt
    # die Duplikatpruefung beim Zusammenfuehren ihre Vorgaenge fuer dieselben.
    param([int]$Months, [int]$Seed = 20260614, [int]$IdOffset = 0)
    $rnd = [System.Random]::new($Seed)
    # Typnamen wie in der echten Collection, damit der Demo-Modus denselben Typfilter durchlaeuft.
    $typeWeights = @('Aufgabe','Aufgabe','Aufgabe','Aufgabe','Fehler','User Story','User Story')
    $items = @()
    $id = 41200 + $IdOffset
    for ($m = $Months - 1; $m -ge 0; $m--) {
        $count = $rnd.Next(2, 7)
        for ($k = 0; $k -lt $count; $k++) {
            $created = (Get-Date).AddMonths(-$m).AddDays($rnd.Next(0, 25)).AddHours(-$rnd.Next(0, 200))
            $type = $typeWeights[$rnd.Next(0, $typeWeights.Count)]
            $orig = [math]::Round(($rnd.Next(2, 40) + $rnd.NextDouble()), 1)
            # tatsaechlich: meist nah dran, manchmal drueber/drunter
            $factor = 0.7 + $rnd.NextDouble() * 0.8
            $comp = [math]::Round($orig * $factor, 1)
            $cycle = $rnd.Next(1, 25)
            $closed = $created.AddDays($cycle).AddHours($rnd.Next(0, 8))
            $isOpen = ($m -eq 0 -and $rnd.NextDouble() -lt 0.4)
            $due = $created.AddDays($rnd.Next(5, 20))
            $id++
            $items += [pscustomobject]@{
                Id        = $id
                Title     = "$type #$id - Beispielaufgabe im Modul " + @('Auftrag','Lager','Buchhaltung','Reporting','UI','Schnittstelle')[$rnd.Next(0,6)]
                Type      = $type
                State     = if ($isOpen) { 'Active' } else { @('Closed','Done','Resolved')[$rnd.Next(0,3)] }
                Created   = $created
                Changed   = if ($isOpen) { Get-Date } else { $closed }
                Closed    = if ($isOpen) { $null } else { $closed }
                Due       = $due
                Original  = $orig
                Completed = if ($isOpen) { [math]::Round($comp * 0.5, 1) } else { $comp }
                Remaining = if ($isOpen) { [math]::Round($orig * 0.5, 1) } else { 0 }
                Priority  = $rnd.Next(1, 5)
                Project   = @('eEvolution 6','eEvolution Mobile','Mustermann GmbH','Beispiel AG','Demo Kunde KG')[$rnd.Next(0,5)]
                Iteration = "Sprint $($rnd.Next(40,60))"
                Area      = 'eEvolution\' + @('Kern','Module','Schnittstellen')[$rnd.Next(0,3)]
            }
        }
    }
    return $items
}

function New-DemoChangesets {
    param([int]$Months, [int]$Seed = 7, [int]$IdOffset = 0)
    $rnd = [System.Random]::new($Seed)
    $list = @()
    $id = 88100 + $IdOffset
    for ($m = $Months - 1; $m -ge 0; $m--) {
        $count = $rnd.Next(4, 20)
        for ($k = 0; $k -lt $count; $k++) {
            $id++
            $datum = (Get-Date).AddMonths(-$m).AddDays($rnd.Next(0, 27))
            # Zufallszahl immer ziehen, damit dieselbe Saat dieselben Daten liefert; Dateien aber nur
            # ausweisen, wenn sie wie im Echtbetrieb per -IncludeChangesetFiles angefordert wurden.
            $dateien = $rnd.Next(1, 15)
            $list += [pscustomobject]@{
                Id      = $id
                Date    = $datum
                Comment = 'Fix/Feature commit'
                Files   = if ($IncludeChangesetFiles) { $dateien } else { $null }
            }
        }
    }
    return $list
}

# ---------------------------------------------------------------------------
# SVG-Diagramme (Inline, ohne externe Abhaengigkeiten)
# ---------------------------------------------------------------------------

# Farbreihe fuer beliebig viele Entwickler; danach wiederholt sie sich.
$script:DevColors = @('#2563eb','#16a34a','#f59e0b','#db2777','#7c3aed','#0891b2','#b45309','#65a30d')
function Get-DevColor {
    param([int]$Index)
    return $script:DevColors[$Index % $script:DevColors.Count]
}

function Get-NiceMax {
    param([double]$Max)
    if ($Max -le 0) { return 1 }
    $exp = [math]::Floor([math]::Log10($Max))
    $base = [math]::Pow(10, $exp)
    $n = [math]::Ceiling($Max / $base)
    if ($n -le 1) { $n = 1 } elseif ($n -le 2) { $n = 2 } elseif ($n -le 5) { $n = 5 } else { $n = 10 }
    return $n * $base
}

# Gruppiertes Balkendiagramm fuer beliebig viele Reihen. Je Kategorie (Monat) stehen die
# Reihen nebeneinander; die Balkenbreite schrumpft mit der Reihenzahl, die Zeichenflaeche
# waechst mit, damit auch sechs Entwickler noch lesbar bleiben.
function New-MultiBarChart {
    param([string[]]$Labels, [hashtable[]]$Series, [string]$Unit = 'h')
    if (-not $Labels -or $Labels.Count -eq 0) { return '<p class="empty">Keine Daten.</p>' }
    $reihen = @($Series | Where-Object { $_ })
    if ($reihen.Count -eq 0) { return '<p class="empty">Keine Daten.</p>' }
    $n = $Labels.Count
    $k = $reihen.Count
    $w = [math]::Max(860, [int](($k * 15 + 26) * $n + 58))
    $h = 320; $padL = 44; $padR = 14; $padT = 14; $padB = 52
    $plotW = $w - $padL - $padR; $plotH = $h - $padT - $padB
    $alle = @($reihen | ForEach-Object { $_.Values })
    $max = Get-NiceMax (($alle | Measure-Object -Maximum).Maximum)
    $groupW = $plotW / $n
    $lueckeInnen = 2
    $barW = [math]::Max(3, [math]::Min(26, ($groupW - 10) / $k - $lueckeInnen))
    $blockW = $k * ($barW + $lueckeInnen) - $lueckeInnen
    $sb = [System.Text.StringBuilder]::new()
    [void]$sb.Append("<svg viewBox='0 0 $w $h' class='chart' preserveAspectRatio='xMidYMid meet'>")
    for ($g = 0; $g -le 4; $g++) {
        $yv = $max * $g / 4
        $y = $padT + $plotH - ($plotH * $g / 4)
        [void]$sb.Append("<line x1='$padL' y1='$y' x2='$($padL+$plotW)' y2='$y' class='grid'/>")
        [void]$sb.Append("<text x='$($padL-6)' y='$($y+4)' class=' axlbl' text-anchor='end'>$([int]$yv)</text>")
    }
    for ($i = 0; $i -lt $n; $i++) {
        $cx = $padL + $i * $groupW + $groupW / 2
        $x0 = $cx - $blockW / 2
        for ($j = 0; $j -lt $k; $j++) {
            $v = [double]($reihen[$j].Values[$i])
            $bh = if ($max -gt 0) { $plotH * $v / $max } else { 0 }
            $bx = $x0 + $j * ($barW + $lueckeInnen)
            $by = $padT + $plotH - $bh
            $col = if ($reihen[$j].Color) { $reihen[$j].Color } else { Get-DevColor $j }
            [void]$sb.Append("<rect x='$($bx.ToString('0.#',$inv))' y='$($by.ToString('0.#',$inv))' width='$($barW.ToString('0.#',$inv))' height='$($bh.ToString('0.#',$inv))' rx='2' fill='$col'><title>$($Labels[$i]) $($reihen[$j].Name)`: $(fmt $v) $Unit</title></rect>")
        }
        [void]$sb.Append("<text x='$($cx.ToString('0.#',$inv))' y='$($h-34)' class='axlbl' text-anchor='middle'>$($Labels[$i])</text>")
    }
    [void]$sb.Append("</svg>")
    $legend = '<div class="legend">' + (($reihen | ForEach-Object {
        $c = if ($_.Color) { $_.Color } else { '#2563eb' }
        "<span><i style='background:$c'></i>$($_.Name)</span>"
    }) -join '') + '</div>'
    return $sb.ToString() + $legend
}

# Zwei-Reihen-Variante, die es im Skript schon vorher gab (Geplant gegen Tatsaechlich).
function New-GroupedBarChart {
    param([string[]]$Labels, [double[]]$A, [double[]]$B, [string]$NameA, [string]$NameB,
          [string]$ColorA = '#2563eb', [string]$ColorB = '#f59e0b')
    return New-MultiBarChart -Labels $Labels -Series @(
        @{ Name = $NameA; Values = $A; Color = $ColorA },
        @{ Name = $NameB; Values = $B; Color = $ColorB }
    )
}

function New-BarChart {
    param([string[]]$Labels, [double[]]$Values, [string]$Color = '#2563eb')
    if (-not $Labels -or $Labels.Count -eq 0) { return '<p class="empty">Keine Daten.</p>' }
    $n = $Labels.Count
    $maxLen = ($Labels | ForEach-Object { "$_".Length } | Measure-Object -Maximum).Maximum
    $rotate = ($n -gt 6) -or ($maxLen -gt 9)
    $w = 860; $padL = 44; $padR = 14; $padT = 14; $padB = if ($rotate) { 96 } else { 46 }
    $h = $padT + 230 + $padB
    $plotW = $w - $padL - $padR; $plotH = $h - $padT - $padB
    $max = Get-NiceMax (($Values | Measure-Object -Maximum).Maximum)
    $groupW = $plotW / $n
    $barW = [math]::Min(46, $groupW - 10)
    $sb = [System.Text.StringBuilder]::new()
    [void]$sb.Append("<svg viewBox='0 0 $w $h' class='chart' preserveAspectRatio='xMidYMid meet'>")
    for ($g = 0; $g -le 4; $g++) {
        $yv = $max * $g / 4
        $y = $padT + $plotH - ($plotH * $g / 4)
        [void]$sb.Append("<line x1='$padL' y1='$y' x2='$($padL+$plotW)' y2='$y' class='grid'/>")
        [void]$sb.Append("<text x='$($padL-6)' y='$($y+4)' class='axlbl' text-anchor='end'>$([int]$yv)</text>")
    }
    $axisY = $padT + $plotH
    for ($i = 0; $i -lt $n; $i++) {
        $cx = $padL + $i * $groupW + $groupW / 2
        $bh = if ($max -gt 0) { $plotH * $Values[$i] / $max } else { 0 }
        $x = $cx - $barW / 2
        $y = $padT + $plotH - $bh
        $lbl = "$($Labels[$i])"
        if ($lbl.Length -gt 18) { $lbl = $lbl.Substring(0,17) + [char]0x2026 }
        $cxS = $cx.ToString('0.#',$inv)
        [void]$sb.Append("<rect x='$($x.ToString('0.#',$inv))' y='$($y.ToString('0.#',$inv))' width='$($barW.ToString('0.#',$inv))' height='$($bh.ToString('0.#',$inv))' rx='3' fill='$Color'><title>$(Esc $Labels[$i]): $(fmt $Values[$i])</title></rect>")
        [void]$sb.Append("<text x='$cxS' y='$($y-5)' class='barval' text-anchor='middle'>$([int]$Values[$i])</text>")
        if ($rotate) {
            [void]$sb.Append("<text x='$cxS' y='$($axisY+14)' class='axlbl' text-anchor='end' transform='rotate(-35 $cxS $($axisY+14))'>$(Esc $lbl)</text>")
        } else {
            [void]$sb.Append("<text x='$cxS' y='$($axisY+18)' class='axlbl' text-anchor='middle'>$(Esc $lbl)</text>")
        }
    }
    [void]$sb.Append("</svg>")
    return $sb.ToString()
}

# Liniendiagramm fuer beliebig viele Reihen - eine farbige Linie je Entwickler bzw. Team.
# Bei vielen Reihen und Monaten liest sich der Verlauf so besser als in gruppierten Balken
# (sechs Teams mal zwoelf Monate waeren 72 Balken). Ohne Flaechenfuellung, weil sich
# ueberlappende Flaechen gegenseitig verdecken.
function New-MultiLineChart {
    param([string[]]$Labels, [hashtable[]]$Series, [string]$Unit = '')
    if (-not $Labels -or $Labels.Count -eq 0) { return '<p class="empty">Keine Daten.</p>' }
    $reihen = @($Series | Where-Object { $_ })
    if ($reihen.Count -eq 0) { return '<p class="empty">Keine Daten.</p>' }
    $w = 860; $h = 300; $padL = 48; $padR = 16; $padT = 14; $padB = 46
    $plotW = $w - $padL - $padR; $plotH = $h - $padT - $padB
    $alle = @($reihen | ForEach-Object { $_.Values })
    $max = Get-NiceMax (($alle | Measure-Object -Maximum).Maximum)
    # Nachkommastelle, sobald der Gitterabstand keine ganze Zahl ist (Hoechstwert 10 -> Linien bei
    # 2,5 und 7,5; Hoechstwert 50 -> 12,5 und 37,5). Sonst stuende "3" an der Linie fuer 2,5.
    $gitter = $max / 4
    $achsStellen = if ([math]::Abs($gitter - [math]::Round($gitter)) -gt 1e-9) { 1 } else { 0 }
    $n = $Labels.Count
    $step = if ($n -gt 1) { $plotW / ($n - 1) } else { 0 }
    $xVon = { param($i) if ($n -gt 1) { $padL + $i * $step } else { $padL + $plotW / 2 } }
    $sb = [System.Text.StringBuilder]::new()
    [void]$sb.Append("<svg viewBox='0 0 $w $h' class='chart' preserveAspectRatio='xMidYMid meet'>")
    for ($g = 0; $g -le 4; $g++) {
        $yv = $max * $g / 4
        $y = $padT + $plotH - ($plotH * $g / 4)
        [void]$sb.Append("<line x1='$padL' y1='$y' x2='$($padL+$plotW)' y2='$y' class='grid'/>")
        [void]$sb.Append("<text x='$($padL-6)' y='$($y+4)' class='axlbl' text-anchor='end'>$(fmt $yv $achsStellen)</text>")
    }
    for ($i = 0; $i -lt $n; $i++) {
        [void]$sb.Append("<text x='$((& $xVon $i).ToString('0.#',$inv))' y='$($h-28)' class='axlbl' text-anchor='middle'>$($Labels[$i])</text>")
    }
    for ($j = 0; $j -lt $reihen.Count; $j++) {
        $r = $reihen[$j]
        $col = if ($r.Color) { $r.Color } else { Get-DevColor $j }
        $pts = @(for ($i = 0; $i -lt $n; $i++) {
            $v = [double]($r.Values[$i])
            $y = $padT + $plotH - $(if ($max -gt 0) { $plotH * $v / $max } else { 0 })
            "$((& $xVon $i).ToString('0.#',$inv)),$($y.ToString('0.#',$inv))"
        })
        [void]$sb.Append("<polyline points='$($pts -join ' ')' fill='none' stroke='$col' stroke-width='2.5' stroke-linejoin='round' stroke-linecap='round'/>")
        for ($i = 0; $i -lt $n; $i++) {
            $c = $pts[$i].Split(',')
            [void]$sb.Append("<circle cx='$($c[0])' cy='$($c[1])' r='3.2' fill='$col'><title>$($Labels[$i]) $($r.Name): $(fmt ([double]$r.Values[$i]) 1) $Unit</title></circle>")
        }
    }
    [void]$sb.Append("</svg>")
    $legend = '<div class="legend">' + (($reihen | ForEach-Object -Begin { $k = 0 } -Process {
        $c = if ($_.Color) { $_.Color } else { Get-DevColor $k }
        $k++
        "<span><i style='background:$c;width:18px;height:3px;border-radius:2px'></i>$($_.Name)</span>"
    }) -join '') + '</div>'
    return $sb.ToString() + $legend
}

function New-LineChart {
    param([string[]]$Labels, [double[]]$Values, [string]$Color = '#16a34a')
    if (-not $Labels -or $Labels.Count -eq 0) { return '<p class="empty">Keine Daten.</p>' }
    $w = 860; $h = 280; $padL = 44; $padR = 14; $padT = 14; $padB = 46
    $plotW = $w - $padL - $padR; $plotH = $h - $padT - $padB
    $max = Get-NiceMax (($Values | Measure-Object -Maximum).Maximum)
    $n = $Labels.Count
    $step = if ($n -gt 1) { $plotW / ($n - 1) } else { 0 }
    $pts = @()
    for ($i = 0; $i -lt $n; $i++) {
        $x = $padL + $i * $step
        $y = $padT + $plotH - $(if ($max -gt 0) { $plotH * $Values[$i] / $max } else { 0 })
        $pts += "$($x.ToString('0.#',$inv)),$($y.ToString('0.#',$inv))"
    }
    $sb = [System.Text.StringBuilder]::new()
    [void]$sb.Append("<svg viewBox='0 0 $w $h' class='chart' preserveAspectRatio='xMidYMid meet'>")
    for ($g = 0; $g -le 4; $g++) {
        $yv = $max * $g / 4
        $y = $padT + $plotH - ($plotH * $g / 4)
        [void]$sb.Append("<line x1='$padL' y1='$y' x2='$($padL+$plotW)' y2='$y' class='grid'/>")
        [void]$sb.Append("<text x='$($padL-6)' y='$($y+4)' class='axlbl' text-anchor='end'>$([int]$yv)</text>")
    }
    $area = "$($padL),$($padT+$plotH) " + ($pts -join ' ') + " $($padL+($n-1)*$step),$($padT+$plotH)"
    [void]$sb.Append("<polygon points='$area' fill='$Color' opacity='0.12'/>")
    [void]$sb.Append("<polyline points='$($pts -join ' ')' fill='none' stroke='$Color' stroke-width='2.5'/>")
    for ($i = 0; $i -lt $n; $i++) {
        $coords = $pts[$i].Split(',')
        [void]$sb.Append("<circle cx='$($coords[0])' cy='$($coords[1])' r='3.5' fill='$Color'><title>$($Labels[$i]): $([int]$Values[$i])</title></circle>")
        [void]$sb.Append("<text x='$($coords[0])' y='$($h-28)' class='axlbl' text-anchor='middle'>$($Labels[$i])</text>")
    }
    [void]$sb.Append("</svg>")
    return $sb.ToString()
}

function New-Donut {
    param([double]$OnTime, [double]$Late, [string]$ColorOk = '#16a34a', [string]$ColorBad = '#dc2626')
    $total = $OnTime + $Late
    if ($total -le 0) { return '<p class="empty">Keine Daten.</p>' }
    $pct = [math]::Round(100 * $OnTime / $total)
    $r = 70; $cx = 110; $cy = 110; $circ = 2 * [math]::PI * $r
    $okLen = $circ * $OnTime / $total
    $sb = [System.Text.StringBuilder]::new()
    [void]$sb.Append("<svg viewBox='0 0 220 220' class='donut'>")
    [void]$sb.Append("<circle cx='$cx' cy='$cy' r='$r' fill='none' stroke='$ColorBad' stroke-width='26'/>")
    [void]$sb.Append("<circle cx='$cx' cy='$cy' r='$r' fill='none' stroke='$ColorOk' stroke-width='26' stroke-dasharray='$($okLen.ToString('0.#',$inv)) $($circ.ToString('0.#',$inv))' transform='rotate(-90 $cx $cy)'/>")
    [void]$sb.Append("<text x='$cx' y='$($cy-2)' class='donut-num' text-anchor='middle'>$pct%</text>")
    [void]$sb.Append("<text x='$cx' y='$($cy+20)' class='donut-sub' text-anchor='middle'>termintreu</text>")
    [void]$sb.Append("</svg>")
    $legend = "<div class='legend'><span><i style='background:$ColorOk'></i>p&#252;nktlich ($([int]$OnTime))</span><span><i style='background:$ColorBad'></i>versp&#228;tet ($([int]$Late))</span></div>"
    return $sb.ToString() + $legend
}

function Get-ReportCss {
    return @'
:root{
  --bg:#eef2f7; --card:#ffffff; --ink:#0f172a; --muted:#64748b; --line:#e2e8f0;
  --blue:#2563eb; --green:#16a34a; --amber:#f59e0b; --red:#dc2626; --violet:#7c3aed;
}
*{box-sizing:border-box}
body{margin:0;background:var(--bg);color:var(--ink);
  font-family:-apple-system,"Segoe UI",Roboto,Helvetica,Arial,sans-serif;line-height:1.5}
.wrap{max-width:1080px;margin:0 auto;padding:32px 24px 64px}
header.hero{background:linear-gradient(135deg,#1e3a8a,#2563eb);color:#fff;border-radius:18px;
  padding:28px 32px;box-shadow:0 10px 30px rgba(37,99,235,.25);margin-bottom:24px}
header.hero h1{margin:0 0 4px;font-size:26px;font-weight:700}
header.hero .meta{opacity:.9;font-size:14px}
header.hero .meta b{font-weight:600}
.kpis{display:grid;grid-template-columns:repeat(4,1fr);gap:14px;margin-bottom:28px}
.kpi{background:var(--card);border-radius:14px;padding:18px 18px 16px;box-shadow:0 1px 3px rgba(15,23,42,.08);
  border-top:3px solid var(--blue)}
.kpi.good{border-top-color:var(--green)} .kpi.warn{border-top-color:var(--amber)} .kpi.bad{border-top-color:var(--red)}
.kpi-val{font-size:26px;font-weight:700;letter-spacing:-.5px}
.kpi.good .kpi-val{color:var(--green)} .kpi.warn .kpi-val{color:#b45309} .kpi.bad .kpi-val{color:var(--red)}
.kpi-lbl{font-size:13px;font-weight:600;margin-top:2px}
.kpi-sub{font-size:12px;color:var(--muted);margin-top:3px}
section.card{background:var(--card);border-radius:16px;padding:22px 24px;margin-bottom:20px;
  box-shadow:0 1px 3px rgba(15,23,42,.08)}
section.card h2{margin:0 0 4px;font-size:18px}
section.card .desc{color:var(--muted);font-size:13px;margin:0 0 16px}
.grid2{display:grid;grid-template-columns:1fr 1fr;gap:20px}
.split{display:grid;grid-template-columns:240px 1fr;gap:24px;align-items:center}
.chart{width:100%;height:auto}
.grid{stroke:var(--line);stroke-width:1}
.axlbl{fill:var(--muted);font-size:11px}
.barval{fill:var(--ink);font-size:11px;font-weight:600}
.donut{width:200px;height:200px}
.donut-num{font-size:34px;font-weight:700;fill:var(--ink)}
.donut-sub{font-size:12px;fill:var(--muted)}
.legend{display:flex;gap:18px;justify-content:center;margin-top:10px;font-size:13px;color:var(--muted)}
.legend i{display:inline-block;width:12px;height:12px;border-radius:3px;margin-right:6px;vertical-align:middle}
table{width:100%;border-collapse:collapse;font-size:13px}
th{text-align:left;color:var(--muted);font-weight:600;border-bottom:2px solid var(--line);padding:8px 10px}
td{border-bottom:1px solid var(--line);padding:8px 10px}
td.num,th.num{text-align:right;font-variant-numeric:tabular-nums}
td.id{color:var(--muted);font-variant-numeric:tabular-nums;white-space:nowrap}
td.over{color:var(--red);font-weight:600} td.under{color:var(--green);font-weight:600}
table.cmp{font-size:14px} table.cmp td,table.cmp th{padding:10px 12px}
table.cmp td:first-child{font-weight:600}
td.win{background:#dcfce7;color:#166534;font-weight:700}
.sub{font-size:11px;color:var(--muted);font-weight:400;margin-top:2px}
td.win .sub{color:#3f8f5b}
.empty{color:var(--muted);text-align:center;padding:18px}
.scroll{max-height:520px;overflow:auto;border:1px solid var(--line);border-radius:10px}
/* Vergleichstabelle: nur seitlich scrollen, wenn viele Spalten nicht passen - nie in der Hoehe abschneiden. */
.hscroll{overflow-x:auto}
.scroll table thead th{position:sticky;top:0;background:var(--card)}
footer{color:var(--muted);font-size:12px;text-align:center;margin-top:24px}
.note{background:#fff7ed;border:1px solid #fed7aa;color:#9a3412;border-radius:10px;padding:10px 14px;font-size:13px;margin-bottom:20px}
.grenzen{display:grid;grid-template-columns:repeat(auto-fit,minmax(340px,1fr));gap:6px 32px}
.grenzen h3{font-size:14px;margin:12px 0 4px}
.grenzen ul{margin:0;padding-left:18px}
.grenzen li{font-size:13.5px;margin:4px 0;line-height:1.5}
@media (max-width:780px){.kpis{grid-template-columns:repeat(2,1fr)}.grid2,.split{grid-template-columns:1fr}}
@media print{
  body{background:#fff}.wrap{max-width:none;padding:0}
  header.hero{box-shadow:none}section.card,.kpi{box-shadow:none;border:1px solid var(--line)}
  section.card{break-inside:avoid}.scroll{max-height:none;overflow:visible}
}
'@
}

function Get-DevMetrics {
    param($Name, $WorkItems, $Changesets, $MonthList, $DoneStates)
    $wi = @($WorkItems)
    foreach ($it in $wi) {
        $eff = if ($it.Closed) { $it.Closed } else { $it.Changed }
        $it | Add-Member -NotePropertyName DoneDate -NotePropertyValue $eff -Force
    }
    # Nur die gebuchte Ebene fuer alle Aufwandskennzahlen; $wi bleibt vollstaendig, weil die
    # fachliche Breite (ProjectCount) ueber alle Vorgangsarten zaehlen muss - dort entsteht
    # keine Doppelzaehlung, und eine User Story im Projekt X belegt die Einarbeitung genauso.
    $wiB  = Select-BookedItems -Items $wi
    $done = @($wiB | Where-Object { $DoneStates -contains $_.State })
    $open = @($wiB | Where-Object { $DoneStates -notcontains $_.State -and $script:RemovedStates -notcontains $_.State })
    # Schaetzgenauigkeit nur ueber ABGESCHLOSSENE Aufgaben mit Plan UND Ist. Eine offene Aufgabe hat
    # ihre Stunden noch nicht voll gebucht, eine ungebuchte gar keine - beide druecken Ist/Plan nach
    # unten, ohne dass jemand schneller war als geschaetzt.
    $est  = @($done | Where-Object { $_.Original -gt 0 -and $_.Completed -gt 0 })
    $planned = [double](($est | Measure-Object Original -Sum).Sum)
    $actual  = [double](($est | Measure-Object Completed -Sum).Sum)
    $acc = if ($planned -gt 0) { 100 * $actual / $planned } else { 0 }
    # Geliefertes Planvolumen: Schaetzsumme der ABGESCHLOSSENEN Aufgaben. Anders als die
    # Stueckzahl gewichtet sie nach Aufgabengroesse - wer grosse Aufgaben erledigt, wird
    # nicht schlechter gestellt als jemand, der viele kleine abhakt.
    $donePlanned = [double](($done | Where-Object { $_.Original -gt 0 } | Measure-Object Original -Sum).Sum)
    $onBudget = @($est | Where-Object { $_.Completed -le $_.Original * 1.10 -and $_.Completed -gt 0 }).Count
    $budgetPct = if ($est.Count -gt 0) { 100 * $onBudget / $est.Count } else { 0 }
    $solo = Get-SoloStats -EstItems $est
    $dev = $est | Where-Object { $_.Completed -gt 0 } |
        Select-Object *, @{n='Diff';e={ $_.Completed - $_.Original }} |
        Sort-Object { [math]::Abs($_.Diff) } -Descending | Select-Object -First 8

    $onTime = 0; $late = 0
    foreach ($it in $done) {
        $ok = $null
        if ($it.Due -and $it.Closed) { $ok = ($it.Closed.Date -le $it.Due.Date) }
        elseif ($it.Original -gt 0 -and $it.Completed -gt 0) { $ok = ($it.Completed -le $it.Original * 1.15) }
        if ($ok -eq $true) { $onTime++ } elseif ($ok -eq $false) { $late++ }
    }
    $ttPct = if (($onTime + $late) -gt 0) { 100 * $onTime / ($onTime + $late) } else { 0 }
    $projCount = @($wi | Where-Object { $_.Project } | Select-Object -ExpandProperty Project -Unique).Count

    $pbm = @(); $abm = @(); $cbm = @(); $csbm = @()
    foreach ($mk in $MonthList.Key) {
        $miDone = $done   | Where-Object { $_.DoneDate -and $_.DoneDate.ToString('yyyy-MM') -eq $mk }
        $miEst  = $miDone | Where-Object { $_.Original -gt 0 -and $_.Completed -gt 0 }
        $pbm  += [double](($miEst | Measure-Object Original -Sum).Sum)
        $abm  += [double](($miEst | Measure-Object Completed -Sum).Sum)
        $cbm  += [double](@($miDone).Count)
        $csbm += [double](@($Changesets | Where-Object { $_.Date.ToString('yyyy-MM') -eq $mk }).Count)
    }
    $csTotal = @($Changesets).Count
    $filesTotal = [double](($Changesets | Where-Object { $_.Files } | Measure-Object Files -Sum).Sum)
    $withFiles = @($Changesets | Where-Object { $_.Files }).Count
    $avgFiles = if ($withFiles -gt 0) { $filesTotal / $withFiles } else { 0 }
    $activeMonths = @($csbm | Where-Object { $_ -gt 0 }).Count
    $csPerMonth = if ($activeMonths -gt 0) { $csTotal / $activeMonths } else { 0 }

    return [pscustomobject]@{
        Name = $Name; WorkItems = $wi; BookedItems = $wiB; Changesets = @($Changesets)
        DoneCount = $done.Count; OpenCount = $open.Count
        TotalCount = $wi.Count; BookedCount = $wiB.Count
        Planned = $planned; Actual = $actual; Accuracy = $acc; BudgetPct = $budgetPct; EstCount = $est.Count
        DonePlanned = $donePlanned
        Solo = $solo
        OnTime = $onTime; Late = $late; TermintreuePct = $ttPct
        ProjectCount = $projCount
        CsTotal = $csTotal; FilesTotal = $filesTotal; AvgFiles = $avgFiles; CsPerMonth = $csPerMonth
        PlannedByMonth = $pbm; ActualByMonth = $abm; CountByMonth = $cbm; CsByMonth = $csbm
        Deviations = $dev
    }
}

# ---------------------------------------------------------------------------
# Teams
# ---------------------------------------------------------------------------

function Get-MemberHours {
    <#
      Wochenstunden eines Eintrags. 0 ist ein gueltiger Wert (jemand gehoert zum Team, zaehlt aber
      nicht zur Entwicklungskapazitaet) - "if ($d.Hours)" haette die 0 als fehlend gelesen.
    #>
    param($Entry, [double]$Default)
    if ($Entry -is [hashtable] -and $Entry.ContainsKey('Hours') -and $null -ne $Entry.Hours) { return [double]$Entry.Hours }
    if ($Entry -isnot [hashtable] -and $null -ne $Entry.Hours) { return [double]$Entry.Hours }
    return $Default
}

function Get-MemberAccount {
    <#  Kontoname eines Teammitglieds, wie ihn die Revisionshistorie fuehrt ("jdoe").  #>
    param($Member)
    if ($Member.Account) { return ([string]$Member.Account).ToLower() }
    if ($Member.Tfvc)    { return Get-AccountName ([string]$Member.Tfvc) }
    if (-not $Member.AssignedTo -or $Member.AssignedTo -eq '@Me') { return ([string]$env:USERNAME).ToLower() }
    return Get-AccountName ([string]$Member.AssignedTo)
}

function New-TeamMetrics {
    <#
      Ein Team ist fuer die Auswertung ein gepoolter Entwickler: Vorgaenge und
      Changesets aller Mitglieder zusammengefuehrt, Wochenstunden aufsummiert.
      Dadurch entstehen alle Kennzahlen aus TEAMSUMMEN - die Genauigkeit ist
      Summe-Ist durch Summe-Plan des Teams, nicht der Mittelwert der Quoten seiner
      Mitglieder, und Projekte zaehlen als Vereinigungsmenge, nicht als Summe.

      MemberData: je Mitglied @{ Name; Hours; Account; WorkItems; Changesets }
    #>
    param([string]$Name, $MemberData, $MonthList, $DoneStates, [double]$FteHours = 40, [switch]$WithMemberMetrics)
    $wi = New-Object System.Collections.Generic.List[object]
    $cs = New-Object System.Collections.Generic.List[object]
    $seenWi = @{}; $seenCs = @{}
    foreach ($md in @($MemberData)) {
        foreach ($x in @($md.WorkItems))  { if ($x -and -not $seenWi.ContainsKey([int]$x.Id)) { $seenWi[[int]$x.Id] = $true; $wi.Add($x) } }
        foreach ($c in @($md.Changesets)) { if ($c -and -not $seenCs.ContainsKey([int]$c.Id)) { $seenCs[[int]$c.Id] = $true; $cs.Add($c) } }
    }
    $m = Get-DevMetrics -Name $Name -WorkItems $wi.ToArray() -Changesets $cs.ToArray() -MonthList $MonthList -DoneStates $DoneStates
    $hours = [double]((@($MemberData) | ForEach-Object { [double]$_.Hours } | Measure-Object -Sum).Sum)
    $count = @($MemberData).Count
    $fte = if ($FteHours -gt 0) { $hours / $FteHours } else { 0 }
    $members = @(foreach ($md in @($MemberData)) {
        $mm = $null
        if ($WithMemberMetrics) {
            $mm = Get-DevMetrics -Name $md.Name -WorkItems @($md.WorkItems) -Changesets @($md.Changesets) -MonthList $MonthList -DoneStates $DoneStates
        }
        [pscustomobject]@{ Name = $md.Name; Hours = [double]$md.Hours; Role = [string]$md.Role; Metrics = $mm }
    })
    $personTxt = if ($count -eq 1) { '1 Person' } else { "$count Personen" }
    $m | Add-Member Hours $hours -Force
    $m | Add-Member MemberCount $count -Force
    $m | Add-Member Fte $fte -Force
    $m | Add-Member Members $members -Force
    # Geschuetzte Leerzeichen innerhalb der Angaben, damit der Kopf nur an den Punkten umbricht.
    $m | Add-Member Subtitle "$($personTxt -replace ' ', '&nbsp;') &middot; $(fmt $hours 0)&nbsp;h/Woche &middot; $(fmt $fte 1)&nbsp;VZ&#196;" -Force
    return $m
}

function Build-TeamMembersSection {
    <#
      Zusammensetzung eines Teams. Namen und Wochenstunden stehen immer da - ohne
      sie laesst sich kein Teamvergleich nachvollziehen. Leistungswerte je Person
      nur mit -ShowMembers: Der Bericht ist fuer den Vergleich von Teams gebaut,
      nicht von Personen.
    #>
    param($Team)
    $mitWerten = @($Team.Members | Where-Object { $_.Metrics }).Count -gt 0
    # Rollenspalte nur, wenn mindestens ein Mitglied eine Rolle mitbringt
    $mitRolle = @($Team.Members | Where-Object { $_.Role }).Count -gt 0
    $rolleKopf = if ($mitRolle) { '<th>Rolle</th>' } else { '' }
    $rolleZelle = { param($p) if ($mitRolle) { "<td>$(Esc $p.Role)</td>" } else { '' } }
    if ($mitWerten) {
        $kopf = "<tr><th>Mitglied</th>$rolleKopf<th class='num'>h/Woche</th><th class='num'>Aufgaben erledigt</th><th class='num'>Geplant</th><th class='num'>Sch&#228;tzgenauigkeit</th></tr>"
        $zeilen = ($Team.Members | ForEach-Object {
            $mm = $_.Metrics
            "<tr><td>$(Esc $_.Name)</td>$(& $rolleZelle $_)<td class='num'>$(fmt $_.Hours 0)</td><td class='num'>$($mm.DoneCount)</td><td class='num'>$(fmt $mm.Planned 0) h</td><td class='num'>$(fmt $mm.Accuracy 0) %</td></tr>"
        }) -join "`n"
        $hinweis = 'Leistungswerte je Person, weil -ShowMembers gesetzt ist. Aufgaben und Plan-Stunden addieren sich zu den Teamwerten; die Genauigkeit des Teams ist die Quote der Summen, nicht der Mittelwert.'
    } else {
        $kopf = "<tr><th>Mitglied</th>$rolleKopf<th class='num'>h/Woche</th></tr>"
        $zeilen = ($Team.Members | ForEach-Object { "<tr><td>$(Esc $_.Name)</td>$(& $rolleZelle $_)<td class='num'>$(fmt $_.Hours 0)</td></tr>" }) -join "`n"
        $hinweis = 'Nur die Zusammensetzung &ndash; Leistungswerte je Person zeigt der Bericht erst mit -ShowMembers.'
    }
    # Teammitglieder, die bewusst nicht zur Kapazitaet zaehlen (z.B. Consultants, Product Owner):
    # weder ihre Stunden noch ihre Aufgaben gehen in die Teamwerte ein.
    $nicht = @($Team.NotCounted | Where-Object { $_ })
    $nichtTxt = if ($nicht.Count -gt 0) {
        "<p class='desc' style='margin-top:10px'><b>Nicht in der Kapazit&#228;t:</b> $((($nicht | ForEach-Object { Esc $_ }) -join ', ')). Weder ihre Stunden noch ihre Aufgaben gehen in die Teamwerte ein.</p>"
    } else { '' }
    return @"
  <section class="card">
    <h2>Zusammensetzung &ndash; $(Esc $Team.Name)</h2>
    <p class="desc">$($Team.Subtitle). $hinweis</p>
    <table class="cmp">
      <thead>$kopf</thead>
      <tbody>$zeilen</tbody>
    </table>
    $nichtTxt
  </section>
"@
}

function Build-DevDetail {
    param($m, $MonthList)
    $chartPlanActual = New-GroupedBarChart -Labels $MonthList.Label -A $m.PlannedByMonth -B $m.ActualByMonth -NameA 'Geplant' -NameB 'Tats&#228;chlich'
    $chartDonut = New-Donut -OnTime $m.OnTime -Late $m.Late
    $devRows = ($m.Deviations | ForEach-Object {
        $sign = if ($_.Diff -gt 0) { 'over' } else { 'under' }
        $diffTxt = if ($_.Diff -gt 0) { "+$(fmt $_.Diff 1)" } else { (fmt $_.Diff 1) }
        "<tr><td class='id'>#$($_.Id)</td><td>$(Esc $_.Title)</td><td class='num'>$(fmt $_.Original 1)</td><td class='num'>$(fmt $_.Completed 1)</td><td class='num $sign'>$diffTxt h</td></tr>"
    }) -join "`n"
    if (-not $devRows) { $devRows = "<tr><td colspan='5' class='empty'>Keine gesch&#228;tzten Aufgaben.</td></tr>" }
    $allRows = ($m.WorkItems | Sort-Object Changed -Descending | ForEach-Object {
        $closedTxt = if ($_.Closed) { $_.Closed.ToString('dd.MM.yyyy') } else { '-' }
        "<tr><td class='id'>#$($_.Id)</td><td>$(Esc $_.Project)</td><td>$(Esc $_.Type)</td><td>$(Esc $_.Title)</td><td>$(Esc $_.State)</td><td class='num'>$(fmt $_.Original 1)</td><td class='num'>$(fmt $_.Completed 1)</td><td>$closedTxt</td></tr>"
    }) -join "`n"
    if (-not $allRows) { $allRows = "<tr><td colspan='8' class='empty'>Keine Aufgaben.</td></tr>" }
    $ttTxt = if (($m.OnTime + $m.Late) -gt 0) { "$([math]::Round($m.TermintreuePct)) %" } else { 'n/a' }
    return @"
  <section class="card">
    <h2>Geplant vs. tats&#228;chlich &ndash; $(Esc $m.Name)</h2>
    <p class="desc">Gesch&#228;tzter Aufwand (OriginalEstimate) gegen&#252;ber tats&#228;chlich erfasster Arbeitszeit (CompletedWork), pro Monat.
      Gesamt: <b>$(fmt $m.Planned 1) h</b> geplant, <b>$(fmt $m.Actual 1) h</b> tats&#228;chlich &rarr; Genauigkeit <b>$(fmt $m.Accuracy 0) %</b>.
      <b>$(fmt $m.BudgetPct 0) %</b> der Aufgaben lagen im Rahmen der Sch&#228;tzung (&plusmn;10 %).</p>
    $chartPlanActual
  </section>

  <section class="card">
    <h2>Gr&#246;&#223;te Sch&#228;tzabweichungen &ndash; $(Esc $m.Name)</h2>
    <p class="desc">Aufgaben mit der gr&#246;&#223;ten Differenz zwischen Plan und Ist. Negative Werte = schneller als geplant.</p>
    <table>
      <thead><tr><th>ID</th><th>Aufgabe</th><th class="num">Plan (h)</th><th class="num">Ist (h)</th><th class="num">Diff</th></tr></thead>
      <tbody>$devRows</tbody>
    </table>
  </section>

  <section class="card">
    <h2>Termintreue &ndash; $(Esc $m.Name)</h2>
    <div class="split">
      <div>$chartDonut</div>
      <div>
        <p style="font-size:15px;margin:0 0 10px"><b>$($m.OnTime) von $($m.OnTime + $m.Late)</b> bewertbaren Aufgaben wurden p&#252;nktlich abgeschlossen ($ttTxt).</p>
        <p style="color:var(--muted);font-size:13px;margin:0">Bewertbar sind Aufgaben mit F&#228;lligkeitsdatum oder gepflegter Sch&#228;tzung.</p>
      </div>
    </div>
  </section>

  <section class="card">
    <h2>Alle Aufgaben im Detail &ndash; $(Esc $m.Name)</h2>
    <p class="desc">$($m.TotalCount) Vorg&#228;nge im Zeitraum &#252;ber alle Vorgangsarten, neueste zuerst.
    In die Aufwandskennzahlen gehen davon <b>$($m.BookedCount)</b> ein &#8211; $(Esc (Get-TypeScopeNote))</p>
    <div class="scroll">
      <table>
        <thead><tr><th>ID</th><th>Projekt</th><th>Typ</th><th>Titel</th><th>Status</th><th class="num">Plan (h)</th><th class="num">Ist (h)</th><th>Abgeschlossen</th></tr></thead>
        <tbody>$allRows</tbody>
      </table>
    </div>
  </section>
"@
}

function Build-LimitationsSection {
    <#
      "Grenzen der Auswertung": Gruppen mit Titel und Punkten. Die Inhalte kommen vom Aufrufer,
      weil sie an den Daten eines Laufs haengen (Quoten, Teamnamen) und nicht ins Werkzeug gehoeren.
      Erwartet je Gruppe Titel/Punkte (oder Title/Items).
    #>
    param([object[]]$Groups)
    $gruppen = @($Groups | Where-Object { $_ })
    if ($gruppen.Count -eq 0) { return '' }
    $bloecke = ($gruppen | ForEach-Object {
        $titel  = if ($_.Titel) { [string]$_.Titel } else { [string]$_.Title }
        $punkte = if ($_.Punkte) { @($_.Punkte) } else { @($_.Items) }
        $li = ($punkte | Where-Object { $_ } | ForEach-Object { "<li>$(Esc ([string]$_))</li>" }) -join ''
        "<div><h3>$(Esc $titel)</h3><ul>$li</ul></div>"
    }) -join "`n"
    return @"
  <section class="card">
    <h2>Grenzen der Auswertung</h2>
    <p class="desc">Diese Punkte stellen einzelne Ergebnisse in Frage und geh&#246;ren zu jeder Lesart der Zahlen oben.</p>
    <div class="grenzen">
$bloecke
    </div>
  </section>
"@
}

function Build-CompareBody {
    param($Devs, $MonthList, $FteHours = 40, [string]$AfterTable = '')
    $cmp = @($Devs)
    # Teams erkennt man an MemberCount (siehe New-TeamMetrics); alles andere ist eine Person.
    $teamModus = @($cmp | Where-Object { $null -ne $_.PSObject.Properties['MemberCount'] }).Count -eq $cmp.Count
    $einheit = if ($teamModus) { 'Teams' } else { 'Entwickler' }
    # Normierungsfaktor je Spalte: Output-Kennzahlen werden auf eine Vollzeitstelle umgerechnet.
    # Bei einer Person gleicht das Teilzeit aus, bei einem Team die Teamgroesse - ein Team mit
    # fuenf Leuten liefert zwangslaeufig mehr als eines mit zwei.
    $faktor = @($cmp | ForEach-Object { if ($_.Hours -gt 0) { $FteHours / $_.Hours } else { 1 } })

    # sel = wie der Wert aus einem Entwickler-Objekt kommt; norm = auf Vollzeit hochrechnen;
    # better = welcher Wert gruen markiert wird (high | low | acc | none).
    $rowsDef = @(
        @{ label = 'Aufgaben erledigt';      sel = { param($m) $m.DoneCount };      t = 'int'; norm = $true;  better = 'high' },
        @{ label = 'Geliefertes Planvolumen'; sel = { param($m) $m.DonePlanned };   t = 'h';   norm = $true;  better = 'high' },
        @{ label = 'Offene Aufgaben';         sel = { param($m) $m.OpenCount };      t = 'int'; norm = $false; better = 'none' },
        @{ label = 'Geplant';                 sel = { param($m) $m.Planned };        t = 'h';   norm = $false; better = 'none' },
        @{ label = 'Tats&#228;chlich';        sel = { param($m) $m.Actual };         t = 'h';   norm = $false; better = 'none' },
        @{ label = 'Sch&#228;tzgenauigkeit';  sel = { param($m) $m.Accuracy };       t = 'pct'; norm = $false; better = 'acc' },
        @{ label = 'Termintreue';             sel = { param($m) $m.TermintreuePct }; t = 'pct'; norm = $false; better = 'high' },
        @{ label = 'Projekte/Kunden';         sel = { param($m) $m.ProjectCount };   t = 'int'; norm = $false; better = 'none' },
        @{ label = 'Changesets';              sel = { param($m) $m.CsTotal };        t = 'int'; norm = $true;  better = 'high' },
        @{ label = 'Ge&#228;nderte Dateien';  sel = { param($m) $m.FilesTotal };     t = 'int'; norm = $true;  better = 'high'; nurWennErhoben = $true }
    )

    # Nur mit -WithHandovers vorhanden: dieselbe Kennzahl ohne uebernommene Aufgaben.
    # Eingefuegt direkt hinter der Schaetzgenauigkeit - Position ueber das Label gesucht,
    # damit eine weitere Zeile weiter oben den Einschub nicht verschiebt.
    $alleSolo = @($cmp | Where-Object { $_.Solo }).Count -eq $cmp.Count
    if ($alleSolo) {
        $pos = 0
        for ($i = 0; $i -lt $rowsDef.Count; $i++) { if ($rowsDef[$i].label -eq 'Sch&#228;tzgenauigkeit') { $pos = $i } }
        $soloLabel   = if ($teamModus) { '&nbsp;&nbsp;davon nur im Team bearbeitet' } else { '&nbsp;&nbsp;davon allein bearbeitet' }
        $fremdLabel  = if ($teamModus) { 'Stunden teamfremder Personen' } else { 'Fremde Stunden in den Ist-Werten' }
        # PowerShell-Bereiche zaehlen rueckwaerts, wenn Start > Ende (10..9 = 10, 9) - darum absichern.
        $danach = if ($pos -lt $rowsDef.Count - 1) { @($rowsDef[($pos + 1)..($rowsDef.Count - 1)]) } else { @() }
        $rowsDef = @($rowsDef[0..$pos]) + @(
            @{ label = $soloLabel;  sel = { param($m) $m.Solo.Accuracy };     t = 'pct'; norm = $false; better = 'acc' },
            @{ label = $fremdLabel; sel = { param($m) $m.Solo.ForeignHours }; t = 'h';   norm = $false; better = 'none' }
        ) + $danach
    }

    # Teamzeilen vorneweg: Groesse und Kapazitaet, ohne die kein Teamwert einzuordnen ist.
    if ($teamModus) {
        $rowsDef = @(
            @{ label = 'Personen';                   sel = { param($m) $m.MemberCount }; t = 'int'; norm = $false; better = 'none' },
            @{ label = 'Vollzeit&#228;quivalente';   sel = { param($m) $m.Fte };         t = 'dec'; norm = $false; better = 'none' }
        ) + $rowsDef
    }

    # Zeilen, deren Werte nur mit einem eigenen Schalter erhoben werden (Dateien: -IncludeChangesetFiles),
    # ausblenden, wenn ueberall 0 steht - eine Zeile voller Nullen liest sich als "niemand hat etwas getan".
    $rowsDef = @($rowsDef | Where-Object {
        $row = $_
        if (-not $row.nurWennErhoben) { return $true }
        @($cmp | Where-Object { [double](& $row.sel $_) -ne 0 }).Count -gt 0
    })
    $tableRows = ($rowsDef | ForEach-Object {
        $row = $_
        $roh  = @(for ($i = 0; $i -lt $cmp.Count; $i++) { [double](& $row.sel $cmp[$i]) })
        $wert = @(for ($i = 0; $i -lt $cmp.Count; $i++) { if ($row.norm) { $roh[$i] * $faktor[$i] } else { $roh[$i] } })
        # Bestwert bestimmen; bei Gleichstand wird keiner hervorgehoben.
        $best = $null
        if ($row.better -eq 'high')     { $best = ($wert | Measure-Object -Maximum).Maximum }
        elseif ($row.better -eq 'low')  { $best = ($wert | Measure-Object -Minimum).Minimum }
        elseif ($row.better -eq 'acc')  {
            $abst = @($wert | ForEach-Object { [math]::Abs($_ - 100) })
            $minAbst = ($abst | Measure-Object -Minimum).Minimum
            $best = $wert[[array]::IndexOf($abst, $minAbst)]
        }
        $eindeutig = $true
        if ($null -ne $best) { $eindeutig = (@($wert | Where-Object { $_ -eq $best }).Count -eq 1) }
        $lblExtra = if ($row.norm) { " <span class='sub' style='display:inline'>(je Vollzeit)</span>" } else { '' }
        $zellen = @(for ($i = 0; $i -lt $cmp.Count; $i++) {
            $cls = if ($eindeutig -and $null -ne $best -and $wert[$i] -eq $best) { 'win' } else { '' }
            $sub = if ($row.norm) { "<div class='sub'>absolut $([int]$roh[$i])</div>" } else { '' }
            "<td class='num $cls'>$(Format-Metric $wert[$i] $row.t)$sub</td>"
        }) -join ''
        "<tr><td>$($row.label)$lblExtra</td>$zellen</tr>"
    }) -join "`n"

    # Volumen-Diagramme auf Vollzeit normiert, Stunden-Diagramm absolut (tatsaechlich geleistet)
    $reihe = {
        param($Feld, $Normieren)
        @(for ($i = 0; $i -lt $cmp.Count; $i++) {
            $f = if ($Normieren) { $faktor[$i] } else { 1 }
            @{ Name = (Esc $cmp[$i].Name); Color = (Get-DevColor $i)
               Values = @($cmp[$i].$Feld | ForEach-Object { $_ * $f }) }
        })
    }
    # Eine Linie je Spalte: Bei mehreren Entwicklern oder Teams ueber zwoelf Monate zeigen Linien
    # den Verlauf, gruppierte Balken wuerden zu einem Zaun aus Dutzenden schmaler Striche.
    $chartTasks = New-MultiLineChart -Labels $MonthList.Label -Series (& $reihe 'CountByMonth'  $true)  -Unit 'Aufgaben'
    $chartCs    = New-MultiLineChart -Labels $MonthList.Label -Series (& $reihe 'CsByMonth'     $true)  -Unit 'Changesets'
    $chartHours = New-MultiLineChart -Labels $MonthList.Label -Series (& $reihe 'ActualByMonth' $false) -Unit 'h'

    # Untertitel je Spalte: Teams bringen ihn mit (Personen, Stunden, VZAe), Personen nur die Stunden.
    $untertitel = { param($m) if ($m.Subtitle) { $m.Subtitle } else { "$($m.Hours) h/Woche" } }
    $kopfZellen = @(for ($i = 0; $i -lt $cmp.Count; $i++) {
        "<th class='num'>$(Esc $cmp[$i].Name)<div class='sub'>$(& $untertitel $cmp[$i])</div></th>"
    }) -join ''
    $werTxt = (($cmp | ForEach-Object { "<b>$(Esc $_.Name)</b> ($(& $untertitel $_))" }) -join ', ')
    $detailBloecke = (($cmp | ForEach-Object {
        $kopf = "  <h2 style=`"margin:34px 0 10px;font-size:21px;border-bottom:2px solid var(--line);padding-bottom:8px`">Detailauswertung &middot; $(Esc $_.Name)</h2>`n"
        $team = if ($teamModus) { Build-TeamMembersSection $_ } else { '' }
        $kopf + $team + (Build-DevDetail $_ $MonthList)
    }) -join "`n")

    $fteTxt = (fmt $FteHours 0)
    $normTxt = if ($teamModus) {
        "Output-Kennzahlen (Aufgaben, Planvolumen, Changesets, Dateien) sind <b>je Vollzeitstelle</b> angegeben: Teamsumme geteilt durch die Vollzeit&#228;quivalente des Teams ($fteTxt h = 1 VZ&#196;). Sonst h&#228;tte das gr&#246;&#223;ere Team automatisch die besseren Zahlen. Der tats&#228;chliche Teamwert steht klein als &bdquo;absolut&ldquo; darunter.
      <br>Alle Teamwerte entstehen aus <b>Teamsummen</b>, nicht aus Mittelwerten der Mitglieder: Die Genauigkeit eines Teams ist Summe-Ist durch Summe-Plan, Projekte z&#228;hlen als Vereinigungsmenge. &Uuml;bergaben innerhalb eines Teams verzerren nichts &ndash; die Stunden geh&#246;ren dem Team so oder so."
    } else {
        "Output-Kennzahlen (Aufgaben, Planvolumen, Changesets, Dateien) sind auf <b>$fteTxt-Std-Vollzeit hochgerechnet</b>, damit der Vergleich fair ist &ndash; der tats&#228;chliche Wert steht klein als &bdquo;absolut&ldquo; darunter."
    }
    $titel = if ($teamModus) { 'Teams im Vergleich &ndash; fair nach Kapazit&#228;t' } else { 'Kennzahlen im Vergleich &ndash; fair nach Arbeitszeit' }
    $normHinweis = if ($teamModus) { "je Vollzeitstelle ($fteTxt h)" } else { "auf $fteTxt-h-Vollzeit hochgerechnet" }
    return @"
  <section class="card">
    <h2>$titel</h2>
    <p class="desc">
      Verglichen werden $($cmp.Count) $($einheit): $werTxt.
      $normTxt
      Quoten (Genauigkeit, Termintreue) und Stundenwerte sind arbeitszeitunabh&#228;ngig und bleiben unver&#228;ndert.
      Gr&#252;n = der jeweils g&#252;nstigste Wert; bei Gleichstand wird nichts hervorgehoben.
      <br>$(Esc (Get-TypeScopeNote))
    </p>
    <div class="hscroll">
    <table class="cmp">
      <thead><tr><th>Kennzahl</th>$kopfZellen</tr></thead>
      <tbody>$tableRows</tbody>
    </table>
    </div>
  </section>
$AfterTable

  <section class="card">
    <h2>Erledigte Aufgaben pro Monat <span style="font-size:13px;color:var(--muted);font-weight:400">($normHinweis)</span></h2>
    $chartTasks
  </section>

  <section class="card">
    <h2>Changesets pro Monat <span style="font-size:13px;color:var(--muted);font-weight:400">($normHinweis)</span></h2>
    $chartCs
  </section>

  <section class="card">
    <h2>Erfasste Arbeitszeit (Ist) pro Monat <span style="font-size:13px;color:var(--muted);font-weight:400">(tats&#228;chlich geleistet, nicht hochgerechnet)</span></h2>
    $chartHours
  </section>

$detailBloecke
"@
}

# ---------------------------------------------------------------------------
# HAUPTPROGRAMM
# ---------------------------------------------------------------------------

if ($SkipCertCheck) {
    Add-Type @"
using System.Net;
using System.Security.Cryptography.X509Certificates;
public class TrustAllCerts {
    public static bool Validate(object s, X509Certificate c, X509Chain ch, System.Net.Security.SslPolicyErrors e) { return true; }
}
"@ -ErrorAction SilentlyContinue
    [System.Net.ServicePointManager]::ServerCertificateValidationCallback = [TrustAllCerts]::Validate
    [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12 -bor [System.Net.SecurityProtocolType]::Tls11 -bor [System.Net.SecurityProtocolType]::Tls
}

$days = [int]([math]::Round($Months * 30.44))
$periodFrom = (Get-Date).AddMonths(-$Months)
$periodTo = Get-Date

Write-Host ""
Write-Host "TFS Personalauswertung" -ForegroundColor Cyan
Write-Host "======================" -ForegroundColor Cyan

# Geteilte Basis
$monthList  = Get-MonthList -Count $Months
$doneStates = @('Closed','Done','Resolved','Completed','Geschlossen','Erledigt','Behoben','Abgeschlossen','Fertig')
$genDate    = (Get-Date).ToString('dd.MM.yyyy HH:mm', $deDE)
$periodTxt  = "$($periodFrom.ToString('dd.MM.yyyy', $deDE)) &ndash; $($periodTo.ToString('dd.MM.yyyy', $deDE))"

# --- Vergleichsmodus: Teams oder beliebig viele Entwickler ---
$wantTeams   = [bool]$Teams
# Ueber "powershell -File" kommt -Teams 'A','B' als EIN String "A,B" an statt als Array
# (Aufruf aus Batch-Dateien oder geplanten Aufgaben). Reine Namenslisten deshalb auftrennen.
if ($wantTeams) {
    $Teams = @(foreach ($t in $Teams) {
        if ($t -is [string] -and $t -match ',') { $t -split '\s*,\s*' | Where-Object { $_ } } else { $t }
    })
}
$wantCompare = $wantTeams -or ($Developers -and $Developers.Count -ge 2) -or ($Demo -and $Compare)
if ($wantCompare) {
    $cmp = @()
    $ausgelassen = @()
    $berichtName = 'Entwicklervergleich'
    if ($wantTeams) {
        Write-Host "[Teamvergleich]" -ForegroundColor Yellow
        if (-not $Demo) {
            if (-not $CollectionUrl) { throw "Bitte -CollectionUrl angeben (oder -Demo -Teams 'Team A','Team B' zum Ausprobieren)." }
            $base = $CollectionUrl.TrimEnd('/')
            Write-Host "Lade Daten von $base (Teamvergleich) ..." -ForegroundColor Gray
        }
        $kontoTeam = @{}   # Konto -> Team, um Doppelmitgliedschaften zu erkennen
        $teamNr = 0
        foreach ($t in $Teams) {
            $teamNr++
            # Im Demo-Modus genuegen Teamnamen (-Demo -Teams 'A','B'); die Mitglieder werden erzeugt.
            $tName = if ($t -is [string]) { $t } elseif ($t.Name) { [string]$t.Name } else { "Team $teamNr" }
            # Ausgelassene Teams (Skip = Begruendung): nicht abfragen, aber im Bericht nennen -
            # sonst fragt sich der Leser, wo das Team geblieben ist.
            if ($t -isnot [string] -and $t.Skip) {
                $anzahl = if ($t.Members) { @($t.Members).Count } else { 0 }
                $ausgelassen += [pscustomobject]@{ Name = $tName; Grund = [string]$t.Skip; Personen = $anzahl }
                Write-Host "  $tName wird ausgelassen: $($t.Skip)" -ForegroundColor DarkGray
                continue
            }
            $members = @()
            if ($Demo) {
                # Vorgegebene Mitglieder (Name, Rolle, Stunden) uebernehmen, sonst erfinden -
                # so laesst sich die Darstellung einer echten Teamliste ohne TFS pruefen.
                $vorgabe = if ($t -isnot [string] -and $t.Members) { @($t.Members) } else { @() }
                $anz = if ($vorgabe.Count) { $vorgabe.Count } else { 2 + ($teamNr % 3) }
                for ($k = 1; $k -le $anz; $k++) {
                    $seed   = 1000 * $teamNr + 17 * $k
                    $offset = 100000 * $teamNr + 10000 * $k
                    $v = if ($vorgabe.Count) { $vorgabe[$k - 1] } else { $null }
                    $stdErfunden = @(40, 40, 30, 25, 40)[($teamNr + $k) % 5]
                    $members += @{
                        Name  = if ($v -and $v.Name) { [string]$v.Name } else { "$tName $k" }
                        Hours = if ($v) { Get-MemberHours $v $stdErfunden } else { $stdErfunden }
                        Role  = if ($v) { [string]$v.Role } else { '' }
                        Account = "demo$teamNr$k"
                        WorkItems  = New-DemoWorkItems  -Months $Months -Seed $seed       -IdOffset $offset
                        Changesets = New-DemoChangesets -Months $Months -Seed ($seed + 5) -IdOffset $offset
                    }
                }
            } else {
                if ($t -is [string] -or -not $t.Members) {
                    throw "Team '$tName' hat keine Mitglieder. Aufbau: @{ Name='Team A'; Members=@( @{ Name='...'; AssignedTo='Vorname Nachname'; Tfvc='DOMAIN\user'; Hours=40 } ) }"
                }
                foreach ($d in @($t.Members)) {
                    $nm  = if ($d.Name) { $d.Name } elseif ($d.AssignedTo) { $d.AssignedTo } else { $d.Tfvc }
                    $as  = if ($d.AssignedTo) { $d.AssignedTo } else { '@Me' }
                    $tf  = if ($d.Tfvc) { $d.Tfvc } else { $as }
                    $hrs = Get-MemberHours $d $FteHours
                    Write-Host "  $tName / $nm  (AssignedTo=$as, TFVC=$tf, $hrs h/Woche)" -ForegroundColor DarkGray
                    if ($WithHandovers -and -not $d.Tfvc -and -not $d.Account) {
                        Write-Warning "$nm hat kein Tfvc-Konto. Mit -WithHandovers zaehlen seine Buchungen auf Aufgaben von Teamkollegen dann als teamfremd."
                    }
                    $wi = Get-WorkItemData -Base $base -Proj $Project -Days $days -ApiVer $ApiVersion -AssignedTo $as
                    try { $csx = Get-ChangesetData -Base $base -Author $tf -From $periodFrom -To $periodTo -ApiVer $ApiVersion -WithFiles:$IncludeChangesetFiles }
                    catch { Write-Warning "Changesets fuer $nm nicht ladbar ($($_.Exception.Message))."; $csx = @() }
                    $members += @{ Name = $nm; Hours = $hrs; Role = [string]$d.Role; Account = (Get-MemberAccount $d); WorkItems = $wi; Changesets = $csx }
                }
            }
            # Wer in zwei Teams steht, dessen Arbeit zaehlt in beiden - das muss man wissen.
            foreach ($mb in $members) {
                if ($mb.Account -and $kontoTeam.ContainsKey($mb.Account) -and $kontoTeam[$mb.Account] -ne $tName) {
                    Write-Warning "$($mb.Name) steht in '$($kontoTeam[$mb.Account])' und in '$tName' - die Arbeit zaehlt in beiden Teams."
                }
                if ($mb.Account) { $kontoTeam[$mb.Account] = $tName }
            }
            if ($members.Count -eq 1) { Write-Warning "Team '$tName' hat nur ein Mitglied - dort ist der Vergleich ein Personenvergleich." }

            # Uebergaben in Teamsicht: fremd ist nur, wer ausserhalb des Teams gebucht hat.
            if ($WithHandovers -and -not $Demo) {
                $alleWi = @($members | ForEach-Object { $_.WorkItems })
                $estIds = @(Select-BookedItems -Items $alleWi | Where-Object { $_.Original -gt 0 } | Select-Object -ExpandProperty Id -Unique)
                Write-Host "  -> Revisionshistorie fuer $($estIds.Count) geschaetzte Aufgaben von '$tName'..." -ForegroundColor DarkGray
                $konten = @($members | ForEach-Object { $_.Account } | Where-Object { $_ })
                Add-HandoverInfo -Items $alleWi -Ownership (Get-ItemOwnership -Base $base -ApiVer $ApiVersion -Ids $estIds) -TeamAccounts $konten
            }
            $tm = New-TeamMetrics -Name $tName -MemberData $members -MonthList $monthList -DoneStates $doneStates -FteHours $FteHours -WithMemberMetrics:$ShowMembers
            # Wer zum Team gehoert, aber bewusst nicht zur Kapazitaet zaehlt - im Bericht offenlegen.
            $nichtGezaehlt = if ($t -isnot [string] -and $t.NotCounted) { @($t.NotCounted | ForEach-Object { [string]$_ }) } else { @() }
            $tm | Add-Member NotCounted $nichtGezaehlt -Force
            $cmp += $tm
        }
        if ($cmp.Count -eq 0) { throw "Alle Teams sind ausgelassen (Skip) - es bleibt nichts zu vergleichen." }
        $projLabel = if ($Demo) { 'Demo-Teamvergleich' } elseif ($Project) { $Project } else { 'Alle Projekte (Collection)' }
        $berichtName = 'Teamvergleich'
    } elseif ($Demo) {
        Write-Host "[Vergleichsmodus]" -ForegroundColor Yellow
        # Drei statt zwei, damit der Demo-Lauf den Mehrpersonen-Pfad wirklich durchlaeuft.
        $demoLeute = @(
            @{ Name = 'Entwickler A (Teilzeit)'; Hours = 25; S1 = 111; S2 = 222 },
            @{ Name = 'Entwickler B (Vollzeit)'; Hours = 40; S1 = 333; S2 = 444 },
            @{ Name = 'Entwickler C (30 h)';     Hours = 30; S1 = 555; S2 = 666 }
        )
        foreach ($d in $demoLeute) {
            $m = Get-DevMetrics -Name $d.Name -WorkItems (New-DemoWorkItems -Months $Months -Seed $d.S1) -Changesets (New-DemoChangesets -Months $Months -Seed $d.S2) -MonthList $monthList -DoneStates $doneStates
            $m | Add-Member Hours $d.Hours -Force
            $cmp += $m
        }
        $projLabel = 'Demo-Vergleich'
    } else {
        Write-Host "[Vergleichsmodus]" -ForegroundColor Yellow
        if (-not $CollectionUrl) { throw "Bitte -CollectionUrl angeben (oder -Demo -Compare zum Ausprobieren)." }
        $base = $CollectionUrl.TrimEnd('/')
        $projLabel = if ($Project) { $Project } else { 'Alle Projekte (Collection)' }
        Write-Host "Lade Daten von $base (Vergleich) ..." -ForegroundColor Gray
        foreach ($d in $Developers) {
            $nm = if ($d.Name) { $d.Name } elseif ($d.AssignedTo) { $d.AssignedTo } else { $d.Tfvc }
            $as = if ($d.AssignedTo) { $d.AssignedTo } else { '@Me' }
            $tf = if ($d.Tfvc) { $d.Tfvc } else { $as }
            $hrs = Get-MemberHours $d $FteHours
            Write-Host "  Entwickler: $nm  (AssignedTo=$as, TFVC=$tf, $hrs h/Woche)" -ForegroundColor DarkGray
            $wi = Get-WorkItemData -Base $base -Proj $Project -Days $days -ApiVer $ApiVersion -AssignedTo $as
            if ($WithHandovers) {
                $estIds = @($wi | Where-Object { $_.Original -gt 0 } | Select-Object -ExpandProperty Id)
                Write-Host "  -> Revisionshistorie fuer $($estIds.Count) geschaetzte Aufgaben..." -ForegroundColor DarkGray
                Add-HandoverInfo -Items $wi -Ownership (Get-ItemOwnership -Base $base -ApiVer $ApiVersion -Ids $estIds)
            }
            try { $cs = Get-ChangesetData -Base $base -Author $tf -From $periodFrom -To $periodTo -ApiVer $ApiVersion -WithFiles:$IncludeChangesetFiles }
            catch { Write-Warning "Changesets fuer $nm nicht ladbar ($($_.Exception.Message))."; $cs = @() }
            $m = Get-DevMetrics -Name $nm -WorkItems $wi -Changesets $cs -MonthList $monthList -DoneStates $doneStates
            $m | Add-Member Hours $hrs -Force
            $cmp += $m
        }
    }
    $css = Get-ReportCss
    $bodyInner = Build-CompareBody $cmp $monthList $FteHours -AfterTable (Build-LimitationsSection $Limitations)
    $namenTxt = (($cmp | ForEach-Object { "<b>$(Esc $_.Name)</b>" }) -join ' &middot; ')
    $echtParam = if ($wantTeams) { '-Teams' } else { '-Developers' }
    $demoNote = if ($Demo) { "<div class='note'><b>Demo-Modus:</b> Beispieldaten zur Veranschaulichung. F&#252;r echte Zahlen ohne -Demo, mit $echtParam, ausf&#252;hren.</div>" } else { "" }
    $skipNote = ''
    if ($ausgelassen.Count -gt 0) {
        $punkte = ($ausgelassen | ForEach-Object {
            $wer = if ($_.Personen) { " ($($_.Personen) Personen)" } else { '' }
            "<li><b>$(Esc $_.Name)</b>$($wer): $(Esc $_.Grund)</li>"
        }) -join ''
        $skipNote = "<div class='note'><b>Nicht im Vergleich:</b><ul style='margin:6px 0 0 18px;padding:0'>$punkte</ul></div>"
    }
    # Freier Hinweis zur Methodik dieses Laufs (-Note), etwa welche Rollen zur Kapazitaet zaehlen.
    $freiNote = if ($Note) { "<div class='note'><b>Hinweis:</b> $(Esc $Note)</div>" } else { '' }
    $html = @"
<!DOCTYPE html>
<html lang="de">
<head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>$berichtName $($projLabel)</title>
<style>$css</style></head>
<body>
<div class="wrap">
  <header class="hero">
    <h1>$berichtName</h1>
    <div class="meta">$namenTxt &nbsp;|&nbsp; Projekt: <b>$($projLabel)</b> &nbsp;|&nbsp; Zeitraum: <b>$periodTxt</b> ($Months Monate) &nbsp;|&nbsp; erstellt am $genDate</div>
  </header>
  $demoNote
  $freiNote
  $skipNote
  $bodyInner
  <footer>Erstellt mit TfsPersonalReport.ps1 &middot; $genDate &middot; Tipp: Im Browser mit Strg+P als PDF speichern.</footer>
</div>
</body>
</html>
"@
    if (-not $OutFile) {
        $stamp = (Get-Date).ToString('yyyy-MM-dd')
        $OutFile = Join-Path (Get-Location) "$($berichtName)_$stamp.html"
    }
    $html | Out-File -FilePath $OutFile -Encoding utf8
    Write-Host ""
    Write-Host "Fertig! $berichtName gespeichert:" -ForegroundColor Green
    Write-Host "  $OutFile" -ForegroundColor White
    Write-Host ""
    Write-Host "Uebersicht:" -ForegroundColor Cyan
    $spalte1 = if ($wantTeams) { 'Team' } else { 'Entwickler' }
    $breite = [math]::Max(12, (($cmp | ForEach-Object { $_.Name.Length } | Measure-Object -Maximum).Maximum))
    $kopfExtra = if ($wantTeams) { ' {0} {1}' -f 'Pers.'.PadLeft(5), 'VZAe'.PadLeft(5) } else { '' }
    Write-Host ("  {0}{1} {2} {3} {4} {5}" -f $spalte1.PadRight($breite), $kopfExtra, 'h/Wo'.PadLeft(5), 'erledigt'.PadLeft(9), 'Genauigk.'.PadLeft(10), 'Changesets'.PadLeft(11)) -ForegroundColor DarkGray
    foreach ($m in $cmp) {
        $extra = if ($wantTeams) { ' {0} {1}' -f ([string]$m.MemberCount).PadLeft(5), (fmt $m.Fte 1).PadLeft(5) } else { '' }
        $zeile = "  {0}{1} {2} {3} {4} {5}" -f $m.Name.PadRight($breite), $extra, (fmt $m.Hours 0).PadLeft(5), ([string]$m.DoneCount).PadLeft(9), ((fmt $m.Accuracy 0) + ' %').PadLeft(10), ([string]$m.CsTotal).PadLeft(11)
        if ($m.Solo) {
            $soloTxt = if ($wantTeams) { 'nur im Team' } else { 'allein' }
            $zeile += "   $soloTxt $((fmt $m.Solo.Accuracy 0)) % (fremd $((fmt $m.Solo.ForeignHours 0)) h)"
        }
        Write-Host $zeile
    }
    if ($Open) { Start-Process $OutFile }
    return
}
# --- Ende Vergleichsmodus ---

if ($Demo) {
    Write-Host "[Demo-Modus] Beispieldaten werden erzeugt..." -ForegroundColor Yellow
    $workItems = New-DemoWorkItems -Months $Months
    $changesets = New-DemoChangesets -Months $Months
    $whoAmI = 'Demo-Benutzer'
    $projLabel = 'Demo-Projekt'
} else {
    if (-not $CollectionUrl) {
        throw "Bitte -CollectionUrl angeben (Projekt optional; ohne Projekt wird die gesamte Collection ausgewertet). Oder -Demo zum Ausprobieren."
    }
    $base = $CollectionUrl.TrimEnd('/')
    if (-not $TfvcAuthor) { $TfvcAuthor = "$env:USERDOMAIN\$env:USERNAME" }
    $whoAmI = $TfvcAuthor
    $projLabel = if ($Project) { $Project } else { 'Alle Projekte (Collection)' }

    Write-Host "Lade Daten von $base ..." -ForegroundColor Gray
    $workItems = Get-WorkItemData -Base $base -Proj $Project -Days $days -ApiVer $ApiVersion -AssignedTo $AssignedTo
    if ($WithHandovers) {
        # Nur die gebuchte Ebene abrufen - ein Request je Vorgang, Elternvorgaenge waeren verschwendet.
        $estIds = @(Select-BookedItems -Items $workItems | Where-Object { $_.Original -gt 0 } | Select-Object -ExpandProperty Id)
        Write-Host "  -> Revisionshistorie fuer $($estIds.Count) geschaetzte Aufgaben..." -ForegroundColor DarkGray
        Add-HandoverInfo -Items $workItems -Ownership (Get-ItemOwnership -Base $base -ApiVer $ApiVersion -Ids $estIds)
    }
    try {
        $changesets = Get-ChangesetData -Base $base -Author $TfvcAuthor -From $periodFrom -To $periodTo -ApiVer $ApiVersion -WithFiles:$IncludeChangesetFiles
    } catch {
        Write-Warning "Changesets konnten nicht geladen werden ($($_.Exception.Message)). Report wird ohne Code-Aktivitaet erstellt."
        $changesets = @()
    }
}

# ---------------------------------------------------------------------------
# Kennzahlen berechnen
# ---------------------------------------------------------------------------

$doneStates = @('Closed','Done','Resolved','Completed','Geschlossen','Erledigt','Behoben','Abgeschlossen','Fertig')
# Nur die gebuchte Ebene, sonst zaehlt jede Stunde doppelt (siehe Select-BookedItems).
# $workItems bleibt vollstaendig fuer Kennzahlen ohne Aufwandsbezug.
$bookedItems = Select-BookedItems -Items $workItems
$doneItems = @($bookedItems | Where-Object { $doneStates -contains $_.State })
$openItems = @($bookedItems | Where-Object { $doneStates -notcontains $_.State -and $script:RemovedStates -notcontains $_.State })

# 1) Geplant vs. tatsaechlich - nur abgeschlossene Aufgaben mit Plan und Ist (siehe Get-DevMetrics)
$estItems = @($doneItems | Where-Object { $_.Original -gt 0 -and $_.Completed -gt 0 })
$totalPlanned = ($estItems | Measure-Object Original -Sum).Sum
$totalActual  = ($estItems | Measure-Object Completed -Sum).Sum
$overallAccuracy = if ($totalPlanned -gt 0) { 100 * $totalActual / $totalPlanned } else { 0 }
$onBudget = @($estItems | Where-Object { $_.Completed -le $_.Original * 1.10 -and $_.Completed -gt 0 }).Count
$budgetPct = if ($estItems.Count -gt 0) { 100 * $onBudget / $estItems.Count } else { 0 }
$soloStats = Get-SoloStats -EstItems $estItems

# groesste Abweichungen
$deviations = $estItems | Where-Object { $_.Completed -gt 0 } |
    Select-Object *, @{n='Diff';e={ $_.Completed - $_.Original }} |
    Sort-Object { [math]::Abs($_.Diff) } -Descending | Select-Object -First 8

# Effektives Abschlussdatum je erledigter Aufgabe (Closed, sonst letzte Aenderung)
foreach ($it in $workItems) {
    $it | Add-Member -NotePropertyName Done -NotePropertyValue ($doneStates -contains $it.State) -Force
    $eff = if ($it.Closed) { $it.Closed } else { $it.Changed }
    $it | Add-Member -NotePropertyName DoneDate -NotePropertyValue $eff -Force
}

# 2) Termintreue
$onTime = 0; $late = 0
foreach ($it in $doneItems) {
    $ok = $null
    if ($it.Due -and $it.Closed) { $ok = ($it.Closed.Date -le $it.Due.Date) }
    elseif ($it.Original -gt 0 -and $it.Completed -gt 0) { $ok = ($it.Completed -le $it.Original * 1.15) }
    if ($ok -eq $true) { $onTime++ } elseif ($ok -eq $false) { $late++ }
}

# 3) Volumen
$projectCount = @($workItems | Where-Object { $_.Project } | Select-Object -ExpandProperty Project -Unique).Count

# Monatsreihen
$monthList = Get-MonthList -Count $Months
$monthKeys = $monthList.Key
$plannedByMonth = @(); $actualByMonth = @(); $countByMonth = @(); $csByMonth = @()
foreach ($mk in $monthKeys) {
    $miDone = $doneItems | Where-Object { $_.DoneDate -and $_.DoneDate.ToString('yyyy-MM') -eq $mk }
    $miEst  = $miDone     | Where-Object { $_.Original -gt 0 -and $_.Completed -gt 0 }
    $plannedByMonth += [double](($miEst | Measure-Object Original -Sum).Sum)
    $actualByMonth  += [double](($miEst | Measure-Object Completed -Sum).Sum)
    $countByMonth   += [double](@($miDone).Count)
    $csByMonth      += [double](@($changesets | Where-Object { $_.Date.ToString('yyyy-MM') -eq $mk }).Count)
}

# 4) Code-Aktivitaet
$csTotal = @($changesets).Count
$filesTotal = ($changesets | Where-Object { $_.Files } | Measure-Object Files -Sum).Sum
$avgFiles = if (($changesets | Where-Object { $_.Files }).Count -gt 0) { $filesTotal / ($changesets | Where-Object { $_.Files }).Count } else { 0 }
$activeMonths = @($csByMonth | Where-Object { $_ -gt 0 }).Count
$csPerMonth = if ($activeMonths -gt 0) { $csTotal / $activeMonths } else { 0 }

# ---------------------------------------------------------------------------
# HTML zusammenbauen
# ---------------------------------------------------------------------------

$accClass = if ($overallAccuracy -le 105 -and $overallAccuracy -ge 90) { 'good' } elseif ($overallAccuracy -le 120) { 'warn' } else { 'bad' }

# Hinweiskasten zu uebernommenen Aufgaben (nur mit -WithHandovers)
$soloHtml = ''
if ($soloStats) {
    $soloAccTxt = "$(fmt $soloStats.Accuracy 0) %"
    $soloSaldo  = if ($soloStats.Saldo -ge 0) { "+$(fmt $soloStats.Saldo 0)" } else { fmt $soloStats.Saldo 0 }
    $gesSaldo   = $totalActual - $totalPlanned
    $gesSaldoTxt = if ($gesSaldo -ge 0) { "+$(fmt $gesSaldo 0)" } else { fmt $gesSaldo 0 }
    $soloHtml = @"
  <section class="card">
    <h2>&#220;bernommene Aufgaben</h2>
    <p class="desc">Das Feld <code>AssignedTo</code> nennt nur den <b>heutigen</b> Bearbeiter, die gebuchten Ist-Stunden sind aber die
       Summe aller Beteiligten. Wer eine angefangene Aufgabe &#252;bernimmt, erbt den Aufwand seines Vorg&#228;ngers.
       Deshalb wurde die Revisionshistorie ausgewertet und jede Buchung der Person zugeordnet, der die Aufgabe
       zum Buchungszeitpunkt zugewiesen war. Ein blo&#223;er Zuweisungswechsel gilt dabei <b>nicht</b> als Mitarbeit.</p>
    <table>
      <tbody>
        <tr><th>Gesch&#228;tzte Aufgaben mit Historie</th><td class="num">$($soloStats.TotalCount)</td></tr>
        <tr><th>davon mit fremder Stundenbuchung</th><td class="num">$($soloStats.SharedCount)</td></tr>
        <tr><th>fremde Stunden in den eigenen Zahlen</th><td class="num">$(fmt $soloStats.ForeignHours 0) h</td></tr>
        <tr><th>Sch&#228;tzgenauigkeit, alle Aufgaben</th><td class="num">$(fmt $overallAccuracy 0) %</td></tr>
        <tr><th><b>Sch&#228;tzgenauigkeit, nur allein bearbeitet</b><br><span class="desc">$($soloStats.Count) Aufgaben, $(fmt $soloStats.Planned 0) h geplant</span></th><td class="num"><b>$soloAccTxt</b></td></tr>
        <tr><th>Saldo Ist minus Plan, alle Aufgaben</th><td class="num">$gesSaldoTxt h</td></tr>
        <tr><th><b>Saldo Ist minus Plan, nur allein bearbeitet</b></th><td class="num"><b>$soloSaldo h</b></td></tr>
      </tbody>
    </table>
    <p class="desc"><b>Grenze der Methode:</b> Sichtbar ist nur, was heute dieser Person zugewiesen ist. Eigene Arbeit auf Aufgaben,
       die inzwischen bei jemand anderem liegen, taucht in keiner Richtung auf.</p>
  </section>
"@
}

# KPI-Karten
$kpis = @(
    @{ label='Aufgaben erledigt'; value=[string]$doneItems.Count; sub="$($openItems.Count) noch offen"; cls='' },
    @{ label='Geplant (gesamt)';  value="$(fmt $totalPlanned 0) h"; sub="$($estItems.Count) erledigte Aufgaben mit Plan und Ist"; cls='' },
    @{ label='Tats&#228;chlich (gesamt)'; value="$(fmt $totalActual 0) h"; sub="erfasste Arbeitszeit"; cls='' },
    @{ label='Sch&#228;tzgenauigkeit'; value="$(fmt $overallAccuracy 0) %"; sub='Ist / Plan (100% = punktgenau)'; cls=$accClass },
    @{ label='Termintreue'; value=$(if(($onTime+$late) -gt 0){"$([math]::Round(100*$onTime/($onTime+$late))) %"}else{'n/a'}); sub="$onTime von $($onTime+$late) p&#252;nktlich"; cls='' },
    @{ label='Projekte'; value=[string]$projectCount; sub='Projekte/Kunden mit Beteiligung'; cls='' },
    @{ label='Changesets'; value=[string]$csTotal; sub="$(fmt $csPerMonth 1) / aktiver Monat"; cls='' },
    @{ label='Ge&#228;nderte Dateien'; value=$(if($filesTotal){[string][int]$filesTotal}else{'n/a'}); sub=$(if($avgFiles){"&#216; $(fmt $avgFiles 1) / Changeset"}else{'-IncludeChangesetFiles f&#252;r Details'}); cls='' }
)
$kpiHtml = ($kpis | ForEach-Object {
    "<div class='kpi $($_.cls)'><div class='kpi-val'>$($_.value)</div><div class='kpi-lbl'>$($_.label)</div><div class='kpi-sub'>$($_.sub)</div></div>"
}) -join "`n"

# Diagramme
$chartPlanActual = New-GroupedBarChart -Labels $monthList.Label -A $plannedByMonth -B $actualByMonth -NameA 'Geplant' -NameB 'Tats&#228;chlich'
$chartVolume     = New-LineChart -Labels $monthList.Label -Values $countByMonth
$chartDonut      = New-Donut -OnTime $onTime -Late $late
$chartCs         = New-BarChart -Labels $monthList.Label -Values $csByMonth -Color '#ea580c'

# Tabelle: groesste Abweichungen
$devRows = ($deviations | ForEach-Object {
    $sign = if ($_.Diff -gt 0) { 'over' } else { 'under' }
    $diffTxt = if ($_.Diff -gt 0) { "+$(fmt $_.Diff 1)" } else { (fmt $_.Diff 1) }
    "<tr><td class='id'>#$($_.Id)</td><td>$(Esc $_.Title)</td><td class='num'>$(fmt $_.Original 1)</td><td class='num'>$(fmt $_.Completed 1)</td><td class='num $sign'>$diffTxt h</td></tr>"
}) -join "`n"
if (-not $devRows) { $devRows = "<tr><td colspan='5' class='empty'>Keine gesch&#228;tzten Aufgaben im Zeitraum.</td></tr>" }

# Tabelle: alle Aufgaben
$allRows = ($workItems | Sort-Object Changed -Descending | ForEach-Object {
    $closedTxt = if ($_.Closed) { $_.Closed.ToString('dd.MM.yyyy') } else { '-' }
    "<tr><td class='id'>#$($_.Id)</td><td>$(Esc $_.Project)</td><td>$(Esc $_.Type)</td><td>$(Esc $_.Title)</td><td>$(Esc $_.State)</td><td class='num'>$(fmt $_.Original 1)</td><td class='num'>$(fmt $_.Completed 1)</td><td>$closedTxt</td></tr>"
}) -join "`n"
if (-not $allRows) { $allRows = "<tr><td colspan='8' class='empty'>Keine Aufgaben gefunden.</td></tr>" }

$genDate = (Get-Date).ToString('dd.MM.yyyy HH:mm', $deDE)
$periodTxt = "$($periodFrom.ToString('dd.MM.yyyy', $deDE)) &ndash; $($periodTo.ToString('dd.MM.yyyy', $deDE))"

$css = Get-ReportCss

$demoNote = if ($Demo) { "<div class='note'><b>Demo-Modus:</b> Dieser Report basiert auf Beispieldaten zur Veranschaulichung. F&#252;r echte Zahlen das Skript mit <code>-CollectionUrl</code> und <code>-Project</code> ausf&#252;hren.</div>" } else { "" }

$html = @"
<!DOCTYPE html>
<html lang="de">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Personalauswertung $($projLabel)</title>
<style>$css</style>
</head>
<body>
<div class="wrap">
  <header class="hero">
    <h1>Personalauswertung &middot; Leistungs&#252;berblick</h1>
    <div class="meta"><b>$($whoAmI)</b> &nbsp;|&nbsp; Projekt: <b>$($projLabel)</b> &nbsp;|&nbsp; Zeitraum: <b>$periodTxt</b> ($Months Monate) &nbsp;|&nbsp; erstellt am $genDate</div>
  </header>

  $demoNote

  <div class="kpis">
    $kpiHtml
  </div>

  <section class="card">
    <h2>1 &middot; Geplant vs. tats&#228;chlich</h2>
    <p class="desc">Gesch&#228;tzter Aufwand (OriginalEstimate) gegen&#252;ber tats&#228;chlich erfasster Arbeitszeit (CompletedWork), pro Monat.
       Gesamt: <b>$(fmt $totalPlanned 1) h</b> geplant, <b>$(fmt $totalActual 1) h</b> tats&#228;chlich &rarr; Genauigkeit <b>$(fmt $overallAccuracy 0) %</b>.
       <b>$(fmt $budgetPct 0) %</b> der Aufgaben lagen im Rahmen der Sch&#228;tzung (&plusmn;10 %).</p>
    $chartPlanActual
  </section>
$soloHtml
  <section class="card">
    <h2>Gr&#246;&#223;te Sch&#228;tzabweichungen</h2>
    <p class="desc">Aufgaben mit der gr&#246;&#223;ten Differenz zwischen Plan und Ist. Negative Werte = schneller als geplant.</p>
    <table>
      <thead><tr><th>ID</th><th>Aufgabe</th><th class="num">Plan (h)</th><th class="num">Ist (h)</th><th class="num">Diff</th></tr></thead>
      <tbody>$devRows</tbody>
    </table>
  </section>

  <section class="card">
    <h2>2 &middot; Termintreue</h2>
    <p class="desc">Anteil p&#252;nktlich abgeschlossener Aufgaben: Abschluss vor dem F&#228;lligkeitsdatum bzw. &ndash; wenn kein F&#228;lligkeitsdatum gesetzt ist &ndash; innerhalb der Sch&#228;tzung (+15 %).</p>
    <div class="split">
      <div>$chartDonut</div>
      <div>
        <p style="font-size:15px;margin:0 0 10px"><b>$onTime von $($onTime+$late)</b> bewertbaren Aufgaben wurden p&#252;nktlich abgeschlossen.</p>
        <p style="color:var(--muted);font-size:13px;margin:0">
          Bewertbar sind Aufgaben mit F&#228;lligkeitsdatum oder mit gepflegter Sch&#228;tzung.
        </p>
      </div>
    </div>
  </section>

  <section class="card">
    <h2>3 &middot; Volumen</h2>
    <p class="desc">Erledigte Aufgaben pro Monat im Zeitverlauf.</p>
    $chartVolume
  </section>

  <section class="card">
    <h2>4 &middot; Code-Aktivit&#228;t (TFVC)</h2>
    <p class="desc">Check-ins (Changesets) pro Monat. Gesamt <b>$csTotal</b> Changesets$(if($filesTotal){", <b>$([int]$filesTotal)</b> ge&#228;nderte Dateien"}else{''}) im Zeitraum.</p>
    $chartCs
  </section>

  <section class="card">
    <h2>Alle Aufgaben im Detail</h2>
    <p class="desc">$($workItems.Count) Vorg&#228;nge im Zeitraum &#252;ber alle Vorgangsarten, neueste zuerst.
    In die Aufwandskennzahlen gehen davon <b>$($bookedItems.Count)</b> ein &#8211; $(Esc (Get-TypeScopeNote))</p>
    <div class="scroll">
      <table>
        <thead><tr><th>ID</th><th>Projekt</th><th>Typ</th><th>Titel</th><th>Status</th><th class="num">Plan (h)</th><th class="num">Ist (h)</th><th>Abgeschlossen</th></tr></thead>
        <tbody>$allRows</tbody>
      </table>
    </div>
  </section>

  <footer>
    Erstellt mit TfsPersonalReport.ps1 &middot; $genDate &middot; Tipp: Im Browser mit Strg+P als PDF speichern.
  </footer>
</div>
</body>
</html>
"@

# ---------------------------------------------------------------------------
# Speichern
# ---------------------------------------------------------------------------

if (-not $OutFile) {
    $stamp = (Get-Date).ToString('yyyy-MM-dd')
    $suffix = if ($Demo) { 'Demo' } elseif ($Project) { ($Project -replace '[^\w\-]', '_') } else { 'AlleProjekte' }
    $OutFile = Join-Path (Get-Location) "Personalauswertung_${suffix}_$stamp.html"
}
$html | Out-File -FilePath $OutFile -Encoding utf8

Write-Host ""
Write-Host "Fertig! Report gespeichert:" -ForegroundColor Green
Write-Host "  $OutFile" -ForegroundColor White
Write-Host ""
Write-Host "Uebersicht:" -ForegroundColor Cyan
Write-Host ("  Aufgaben erledigt : {0}" -f $doneItems.Count)
Write-Host ("  Geplant / Ist     : {0} h / {1} h  (Genauigkeit {2} %)" -f (fmt $totalPlanned 1), (fmt $totalActual 1), (fmt $overallAccuracy 0))
if ($soloStats) {
    Write-Host ("  ohne Uebernahmen  : {0} % ueber {1} allein bearbeitete Aufgaben ({2} h fremde Stunden ausgeklammert)" -f `
        (fmt $soloStats.Accuracy 0), $soloStats.Count, (fmt $soloStats.ForeignHours 0))
}
Write-Host ("  Termintreue       : {0} von {1} puenktlich" -f $onTime, ($onTime + $late))
Write-Host ("  Projekte          : {0}" -f $projectCount)
Write-Host ("  Changesets        : {0}" -f $csTotal)

if ($Open) {
    Start-Process $OutFile
}
