<#
.SYNOPSIS
    Erzeugt eine optisch aufbereitete Personalauswertung (HTML-Dashboard) aus
    einem lokalen TFS / Azure DevOps Server.

.DESCRIPTION
    Holt ueber die REST-API:
      * Work Items (Aufgaben), die dir zugeordnet sind/waren, der letzten N Monate
      * TFVC-Changesets (Check-ins), die du committet hast

    und berechnet Kennzahlen fuer einen Leistungsueberblick:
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

    Kostet einen API-Aufruf je erledigter Aufgabe mit Plan und Ist (Richtwert: 500
    Aufgaben rund 8 Minuten), deshalb optional. Zusammen mit -WithHistory entfallen
    diese Aufrufe: Dann stammen die Buchungen aus der schon geladenen Historie.

.PARAMETER WithHistory
    Vergleichsmodus: holt die Revisionshistorie aller Aufgaben des Zeitraums in einem
    Durchgang ueber die Reporting-API (rund 1000 Revisionen je Request). Daraus entstehen
    der Anteil wiedereroeffneter Aufgaben und - bei Teams mit SprintPath - die
    Sprint-Verlaesslichkeit, mit -DeliveryTypes auch die umgesetzten User Storys und Fehler.
    Ohne -Project laeuft der Durchgang ueber die ganze Collection (Richtwert: nur Aufgaben
    120.000 Revisionen in 2 1/2 Minuten, mit User Storys und Fehlern 280.000 in 10 Minuten).

.PARAMETER DeliveryTypes
    Vorgangsarten, die als Lieferung zaehlen (Standard 'User Story','Fehler'). Mit -WithHistory
    zaehlt der Vergleich, wer sie umgesetzt hat - unabhaengig von gebuchten Stunden, denn an
    User Storys und Fehlern wird oft ohne Unteraufgaben und ohne Buchung gearbeitet.

.PARAMETER QaRolePattern
    Regulaerer Ausdruck fuer die Rolle der Qualitaetssicherung (Standard 'Qualit|\bQS\b|Tester').
    Wer so eine Rolle hat, gilt nicht als Umsetzer - die QS haelt Vorgaenge oft zuletzt -, seine
    Beteiligung zaehlt als QS-Abnahme seines Teams.

.PARAMETER WorkDaysPerYear
    Arbeitstage je Jahr nach Urlaub und Feiertagen, Grundlage der Kapazitaet fuer die
    Abdeckung (gebuchte Stunden im Verhaeltnis zur Arbeitszeit). Standard 223 =
    261 Wochentage - 10 Feiertage - 28 Urlaubstage. Krankheit ist nicht abgezogen.

.PARAMETER GitProjects
    Vergleichsmodus: Projekte, deren Git-Repositories mitgezaehlt werden (z.B. 'eEvolution Web'),
    '*' fuer alle Projekte der Collection. Die Zeile "Git-Commits" zaehlt Commits ueber alle aktuellen
    Zweige nach Autordatum; aus TFVC portierte Changesets (git-tfs) und Merges mit Git-Standardtext
    zaehlen nicht. Zuordnung ueber den Kontonamen vor dem @ der E-Mail, ersatzweise ueber den Namen.
    Ohne Angabe keine Git-Zeile. Kostet je Repository die Zweigstatistik und je Zweig mit eigenen
    Commits einen Aufruf (Richtwert: eEvolution Web mit gut 200 Zweigen rund 2 Minuten, alle 383
    Repositories der Collection rund 9 Minuten).

.PARAMETER CacheDir
    Vergleichsmodus: Ordner fuer einen Zwischenspeicher der Rohdaten vom Server (Revisionshistorie,
    Git-Commits, Aufgaben und Changesets je Person, Sprint-Zeitplan). Ein zweiter Lauf fuer Text- oder
    Layoutaenderungen rechnet dann aus den gespeicherten Daten statt 20 Minuten neu zu laden. Ohne
    Angabe wird nichts gespeichert. Die Dateien enthalten echte Namen und Vorgaenge: lokal halten und
    von Git ausschliessen. Der Bericht nennt den Datenstand, wenn er aus dem Zwischenspeicher kommt.

.PARAMETER CacheMaxAgeHours
    Hoechstalter eines gespeicherten Stands in Stunden (Standard 24); aelteres wird neu geladen.

.PARAMETER RefreshCache
    Laedt alles frisch vom Server und ueberschreibt den Zwischenspeicher.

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
    [object[]]$Findings,
    [object[]]$Limitations,
    [switch]$Compare,
    [double]$FteHours = 40,
    [string]$ApiVersion = '5.0',
    [string]$OutFile,
    [switch]$IncludeChangesetFiles,
    [switch]$WithHandovers,
    [switch]$WithHistory,
    [double]$WorkDaysPerYear = 223,
    [string[]]$DeliveryTypes = @('User Story', 'Fehler'),
    [string]$QaRolePattern = 'Qualit|\bQS\b|Tester',
    [string[]]$GitProjects = @(),
    [string]$CacheDir,
    [double]$CacheMaxAgeHours = 24,
    [switch]$RefreshCache,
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
$script:DoneStates     = @('Closed','Done','Resolved','Completed','Geschlossen','Erledigt','Behoben','Abgeschlossen','Fertig')
# Verworfene Vorgaenge: weder erledigt noch offen.
$script:RemovedStates  = @('Removed','Entfernt')
# In Bearbeitung: Wer einen Vorgang in diesem Zustand haelt, setzt ihn um (siehe Get-DeliveryAttribution).
$script:ActiveStates   = @('Aktiv','Active','In Bearbeitung','In Progress','Committed','Zugesagt')

# Aktivitaet einer Aufgabe (Feld Microsoft.VSTS.Common.Activity), zu wenigen Gruppen zusammengefasst.
# Sie klassifiziert die ARBEIT statt der Person: Anforderungsarbeit eines Consultants steht dann nicht
# gegen die Entwicklungsleistung eines anderen Teams. Deutsche und englische Werte der Standard-
# vorlagen; unbekannte Werte landen unter 'Sonstige', leere unter 'ohne Aktivitaet'.
$script:ActivityGroups = [ordered]@{
    'Entwicklung'                  = @('Entwicklung','Entwurf','Development','Design')
    'Test'                         = @('Test','Testing')
    'Anforderungen/Bereitstellung' = @('Anforderungen','Bereitstellung','Dokumentation','Requirements','Deployment','Documentation')
}
$script:ActivityDev    = 'Entwicklung'   # Gruppe fuer den Entwicklungsanteil im Quartalsverlauf
$script:ActivityOther  = 'Sonstige'
$script:ActivityNone   = 'ohne Aktivit&#228;t'
$script:ActivityColors = @{
    'Entwicklung' = '#2563eb'; 'Test' = '#0d9488'; 'Anforderungen/Bereitstellung' = '#ea580c'
    'Sonstige' = '#a855f7'; 'ohne Aktivit&#228;t' = '#cbd5e1'
}

function Get-ActivityGroup {
    param([string]$Activity)
    if ([string]::IsNullOrWhiteSpace($Activity)) { return $script:ActivityNone }
    $a = $Activity.Trim()
    foreach ($g in $script:ActivityGroups.Keys) { if ($script:ActivityGroups[$g] -contains $a) { return $g } }
    return $script:ActivityOther
}

function Get-ActivityGroupNames {
    return @(@($script:ActivityGroups.Keys) + @($script:ActivityOther, $script:ActivityNone))
}

# Schwellen, unter denen eine Zelle gelb wird: Dort stehen die uebrigen Kennzahlen auf duenner Grundlage.
$script:CoverageWarnPct    = 25
$script:DataQualityWarnPct = 50
# Ab diesem Alter gilt eine offene Aufgabe als liegen geblieben.
$script:OpenAgeDays        = 90
# Ab dieser Schaetzung gilt eine Aufgabe als gross - ueber einem Arbeitstag laufen Schaetzungen oft aus dem Ruder.
$script:LargeTaskHours     = 8
# Grundbreite der Diagramme (SVG-viewBox) fuer eine volle Kartenbreite. Die SVGs skalieren auf die Karte -
# passt die Grundbreite nicht zur Karte, wachsen Schrift und Hoehe mit. Der Vergleich ist breiter (siehe .wide).
$script:ChartW             = 860
$script:ChartWWide         = 1480
# Zwischenspeicher der Rohdaten (-CacheDir). CacheStand = aeltester verwendete Stand, fuer den Bericht.
$script:CacheDir           = [string]$CacheDir
$script:CacheMaxAgeHours   = $CacheMaxAgeHours
$script:RefreshCache       = [bool]$RefreshCache
$script:CacheStand         = $null
if ($script:CacheDir -and -not (Test-Path $script:CacheDir)) { New-Item -ItemType Directory -Path $script:CacheDir | Out-Null }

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
    # Liefert HTML (Umlaute als Entitaeten - der Quelltext bleibt ASCII, siehe Teamvergleich_starten.ps1).
    if ($script:CountAllTypes) {
        return 'Alle Vorgangsarten gez&auml;hlt (-AllTypes). Achtung: Aufw&auml;nde von Elternvorg&auml;ngen und ihren Unteraufgaben werden dabei doppelt gez&auml;hlt.'
    }
    return "Aufwandskennzahlen z&auml;hlen nur Vorg&auml;nge vom Typ &bdquo;$(Esc $script:BookedTypeName)&ldquo;. Elternvorg&auml;nge wie User Storys tragen nur die hochgerechnete Summe ihrer Unteraufgaben und w&uuml;rden doppelt z&auml;hlen."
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
    elseif ($Type -eq 'd') { if ([math]::Round($Value) -eq 1) { return '1 Tag' } else { return "$(fmt $Value 0) Tage" } }
    else { return "$(fmt $Value 0) %" }
}

function Get-CapacityHours {
    <#  Arbeitszeit in Stunden fuer einen Zeitraum: Wochenstunden auf Arbeitstage verteilt. Grundlage der Abdeckung.  #>
    param([double]$WeeklyHours, [double]$Months, [double]$WorkDaysPerYear)
    return $WeeklyHours / 5 * $WorkDaysPerYear * $Months / 12
}

function ConvertTo-UtcDate {
    <#
      Datum eines Zeitpunkts in UTC. Sprintgrenzen kommen als UTC-Mitternacht; PS 5.1 rechnet sie beim Umwandeln
      in Ortszeit um - westlich von UTC waere .Date dann der Vortag.
    #>
    param($Value)
    $d = [datetime]$Value
    if ($d.Kind -eq [System.DateTimeKind]::Local) { $d = $d.ToUniversalTime() }
    return $d.Date
}

function Get-MedianValue {
    param([double[]]$Values)
    $s = @($Values | Sort-Object)
    if ($s.Count -eq 0) { return 0 }
    $mitte = [int][math]::Floor($s.Count / 2)
    if ($s.Count % 2) { return $s[$mitte] }
    return ($s[$mitte - 1] + $s[$mitte]) / 2
}

function Get-Pct {
    <#  Anteil in Prozent; ohne Grundmenge $null, damit die Tabelle "-" zeigt statt einer 0.  #>
    param([double]$Part, [double]$Whole)
    if ($Whole -le 0) { return $null }
    return 100 * $Part / $Whole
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

function Get-QuarterKey {
    param([datetime]$Date)
    return "$($Date.Year)-Q$([int][math]::Ceiling($Date.Month / 3))"
}

function Get-QuarterList {
    <#
      Quartale des Zeitraums mit den Indizes ihrer Monate in der Monatsliste und der Zahl der Monate
      darin. Der laufende Monat bleibt draussen: Hochgerechnet ergaebe ein einziger Tag am Quartalsbeginn
      einen Monatswert mal dreissig, ungerechnet saehe er wie ein Einbruch aus. Quartale mit weniger als
      drei vollstaendigen Monaten tragen ein * im Label.
    #>
    param($MonthList)
    $heute = Get-Date
    $liste = New-Object System.Collections.Generic.List[object]
    $i = 0
    foreach ($mo in @($MonthList)) {
        $d = [datetime]::ParseExact($mo.Key, 'yyyy-MM', $inv)
        if ($d.Year -eq $heute.Year -and $d.Month -eq $heute.Month) { $i++; continue }
        $key = Get-QuarterKey $d
        $letzte = if ($liste.Count -gt 0) { $liste[$liste.Count - 1] } else { $null }
        if (-not $letzte -or $letzte.Key -ne $key) {
            $letzte = [pscustomobject]@{
                Key = $key; Label = "Q$([int][math]::Ceiling($d.Month / 3)) $($d.ToString('yy'))"
                Indizes = New-Object System.Collections.Generic.List[int]; Monate = 0.0
            }
            $liste.Add($letzte)
        }
        $letzte.Indizes.Add($i)
        $letzte.Monate += 1
        $i++
    }
    foreach ($q in $liste) { if ($q.Indizes.Count -lt 3) { $q.Label += '*' } }
    return $liste.ToArray()
}

# ---------------------------------------------------------------------------
# TFS REST-Aufruf
# ---------------------------------------------------------------------------

function Set-NtlmBeforeNegotiate {
    <#
      Windows-Anmeldung lieber per NTLM als per Negotiate. Mit Negotiate versucht Windows erst Kerberos,
      und ist der Domaenencontroller nicht erreichbar (etwa ohne VPN), wartet der erste Aufruf je Prozess
      rund 45 s; mit NTLM dauert er unter 1 s (gemessen 3.12.2026). .NET nimmt das erste angemeldete
      Verfahren, das der Server anbietet. Negotiate rueckt deshalb ans Ende: Bietet der Server NTLM an,
      gilt das, sonst weiter Negotiate. Gilt fuer den ganzen Prozess; ein zweiter Aufruf aendert nichts.
    #>
    $module = @([System.Net.AuthenticationManager]::RegisteredModules | ForEach-Object { $_ })
    $negotiate = $module | Where-Object { $_.AuthenticationType -eq 'Negotiate' }
    if ($negotiate -and $module[-1].AuthenticationType -ne 'Negotiate') {
        [System.Net.AuthenticationManager]::Unregister($negotiate)
        [System.Net.AuthenticationManager]::Register($negotiate)
    }
}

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
    if (-not $Pat -and -not $Credential) {
        $params['UseDefaultCredentials'] = $true
        Set-NtlmBeforeNegotiate
    }
    if ($Body) {
        # PS 5.1 sendet einen String-Body nicht als UTF-8. Ein Umlaut in der WIQL - etwa ein
        # Anzeigename mit echtem ue - quittiert der Server dann mit 400 Bad Request.
        # Deshalb ausdruecklich als UTF-8-Bytes mit Zeichensatzangabe.
        $params['ContentType'] = 'application/json; charset=utf-8'
        $params['Body'] = [System.Text.Encoding]::UTF8.GetBytes(($Body | ConvertTo-Json -Depth 6))
    }
    # Antworten immer selbst als UTF-8 lesen: Die Reporting-API antwortet mit "application/json;
    # api-version=3.0" ohne charset, und PS 5.1 dekodiert das als ISO-8859-1 - aus einem Sprint "Daenemark"
    # (mit echtem ae) wird "D" + zwei Fremdzeichen + "nemark", der Pfad passt zu keinem Sprint mehr. Gilt fuer jeden Endpunkt ohne
    # charset, deshalb hier und nicht als Sonderfall. ConvertFrom-Json schafft auch Antworten ueber 5 MB.
    # Ohne Fortschrittsanzeige: Sie macht Invoke-WebRequest in PS 5.1 um ein Vielfaches langsamer.
    $ProgressPreference = 'SilentlyContinue'
    # Verbindungsabbrueche ohne HTTP-Antwort bis zu zweimal wiederholen: Bei Hunderten Aufrufen in Folge
    # (Git-Zweige) verweigert der Server gelegentlich eine Verbindung. Alle Aufrufe hier lesen nur.
    for ($versuch = 1; ; $versuch++) {
        try { $antwort = Invoke-WebRequest @params -UseBasicParsing; break }
        catch [System.Net.WebException] {
            if ($_.Exception.Response -or $versuch -ge 3) { throw }
            Start-Sleep -Seconds (3 * $versuch)
        }
    }
    $json = [System.Text.Encoding]::UTF8.GetString($antwort.RawContentStream.ToArray())
    if ([string]::IsNullOrWhiteSpace($json)) { return $null }
    return ($json | ConvertFrom-Json)
}

function Invoke-Cached {
    <#
      Ergebnis von -Loader - mit $script:CacheDir aus dem Zwischenspeicher, solange der Stand zu -Key
      hoechstens $script:CacheMaxAgeHours alt ist; -RefreshCache laedt immer neu. Der Schluessel muss alles
      enthalten, was das Ergebnis bestimmt (Quelle, Person, Zeitraum, Typen) - nicht aber das Datum: Ob
      ein Stand noch taugt, entscheidet sein Alter.
      Clixml, weil Datum, Zahl und Hashtable mit ihrem Typ zurueckkommen. Die Huelle @{ Wert } speichert
      auch "kein Ergebnis"; die Tiefe reicht fuer Historie -> Revisionsliste -> Revision -> Feld.
      Lokale Namen mit Praefix "cache": Der Loader sieht per dynamischem Scope die Variablen dieser Funktion.
    #>
    param([string]$Key, [scriptblock]$Loader)
    if (-not $script:CacheDir) { return (& $Loader) }
    $cacheHash  = [BitConverter]::ToString([System.Security.Cryptography.SHA1]::Create().ComputeHash([Text.Encoding]::UTF8.GetBytes($Key))).Replace('-', '').Substring(0, 10)
    $cacheName  = (($Key -replace 'https?://[^|]*', '') -replace '[^A-Za-z0-9._-]+', '_').Trim('_')
    if ($cacheName.Length -gt 80) { $cacheName = $cacheName.Substring(0, 80) }
    $cacheDatei = Join-Path $script:CacheDir "$cacheName-$cacheHash.clixml"
    if (-not $script:RefreshCache -and (Test-Path $cacheDatei)) {
        $cacheZeit = (Get-Item $cacheDatei).LastWriteTime
        if (((Get-Date) - $cacheZeit).TotalHours -le $script:CacheMaxAgeHours) {
            if (-not $script:CacheStand -or $cacheZeit -lt $script:CacheStand) { $script:CacheStand = $cacheZeit }
            Write-Host "     aus dem Zwischenspeicher (Stand $($cacheZeit.ToString('dd.MM. HH:mm')))" -ForegroundColor DarkGray
            return (Import-Clixml -Path $cacheDatei).Wert
        }
    }
    $cacheWert = & $Loader
    # Keine Ausgabe ergibt AutomationNull - in der Huelle als leeres Objekt gespeichert, kaeme sie als ein
    # Vorgang ohne Felder zurueck. Ein echtes $null wird als Nil gespeichert.
    if ($null -eq $cacheWert) { $cacheWert = $null }
    Export-Clixml -InputObject @{ Wert = $cacheWert } -Path $cacheDatei -Depth 8
    return $cacheWert
}

# ---------------------------------------------------------------------------
# Daten laden: Work Items
# ---------------------------------------------------------------------------

function Get-WorkItemData {
    param([string]$Base, [string]$Proj, [int]$Days, [string]$ApiVer, [string]$AssignedTo = '@Me')

    # @Me unquoted; konkrete Person in Hochkommas (Anzeigename oder DOMAIN\konto)
    $cond = if (-not $AssignedTo -or $AssignedTo -eq '@Me') { '@Me' } else { "'" + ($AssignedTo -replace "'", "''") + "'" }
    # Bewusst nur Vorgaenge, die im Zeitraum geaendert wurden - auch bei den offenen. Unberuehrt offene
    # Altbestaende gehoeren nicht zur Arbeit des Jahres: In der Collection liegen z.B. Hunderte offene
    # Aufgaben von 2009 in einem alten Testprojekt bei einer einzigen Person (geprueft 24.9.2026).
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
        'Microsoft.VSTS.Common.Activity',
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
                Activity  = [string]$f.'Microsoft.VSTS.Common.Activity'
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

function Get-ItemOwnershipFromRevisions {
    <#
      Wie Get-ItemOwnership, aber aus den mit -WithHistory schon geladenen Revisionen (Get-TaskRevisions)
      statt einer Anfrage je Aufgabe. Jede Revision traegt Bearbeiter und Stundenstand; die Zunahme von
      CompletedWork gehoert dem Bearbeiter dieser Revision. Beginnt die geladene Historie nach Rev 1, gehoert
      der Stundenstand der ersten Revision deren Bearbeiter - aeltere Buchungen sind nicht aufloesbar.
    #>
    param([hashtable]$Revisions, [int[]]$Ids)
    $map = @{}
    foreach ($id in $Ids) {
        $revs = $Revisions[[int]$id]
        if (-not $revs) { continue }
        $hours = @{}
        $vorher = 0.0
        foreach ($r in $revs) {
            $delta = $r.Completed - $vorher
            if ($delta -gt 0.001 -and $r.Account) {
                if (-not $hours.ContainsKey($r.Account)) { $hours[$r.Account] = 0.0 }
                $hours[$r.Account] += $delta
            }
            $vorher = $r.Completed
        }
        $owner = $revs[$revs.Count - 1].Account
        $own = 0.0; $foreign = 0.0
        foreach ($k in $hours.Keys) { if ($owner -and $k -eq $owner) { $own += $hours[$k] } else { $foreign += $hours[$k] } }
        if (-not $owner) { $own = 0.0; $foreign = 0.0 }
        $map[[int]$id] = @{ Owner = $owner; Hours = $hours; Own = $own; Foreign = $foreign; Contributors = @($hours.Keys | Where-Object { $_ -ne $owner }) }
    }
    return $map
}

function Get-SoloCandidateIds {
    <#
      Vorgaenge, die in die Schaetzgenauigkeit eingehen: gebuchter Typ, im Zeitraum erledigt, mit Plan und Ist
      (siehe Get-DevMetrics). Nur fuer sie lohnt die Revisionshistorie der Uebergaben.
    #>
    param($Items, [datetime]$From)
    return @(Select-BookedItems -Items $Items | Where-Object {
        $abschluss = if ($_.Closed) { $_.Closed } else { $_.Changed }
        $script:DoneStates -contains $_.State -and $abschluss -ge $From -and $_.Original -gt 0 -and $_.Completed -gt 0
    } | Select-Object -ExpandProperty Id -Unique)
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
        Accuracy     = $(if ($planned -gt 0) { 100 * $actual / $planned })
        Saldo        = $actual - $planned
        ForeignHours = [double](($known | Measure-Object ForeignHours -Sum).Sum)
    }
}

# ---------------------------------------------------------------------------
# Daten laden: Historie aller Aufgaben (Reporting-API) und Sprint-Zeitplan
# ---------------------------------------------------------------------------

function Get-TaskRevisions {
    <#
      Alle Revisionen von Vorgaengen des gebuchten Typs seit einem Stichtag, in EINEM Durchgang ueber
      die Reporting-API (_apis/wit/reporting/workitemrevisions, rund 1000 je Request). Anders als die
      updates-Schnittstelle traegt jede Revision den vollstaendigen Feldstand - daraus laesst sich fuer
      jeden Zeitpunkt ablesen, in welchem Sprint und Zustand eine Aufgabe war.

      Types: weitere Vorgangsarten im selben Durchgang (etwa User Story und Fehler fuer die Lieferung);
      der gebuchte Typ ist immer dabei.

      Rueckgabe: Hashtable Id -> nach Revision sortiertes Array von
                 @{ Rev; Type; Changed; State; Iteration; Account; Original; Completed; Closed }
    #>
    param([string]$Base, [string]$Proj, [datetime]$From, [string]$ApiVer, [string[]]$Types)
    $felder = @('System.Id','System.Rev','System.WorkItemType','System.State','System.IterationPath','System.ChangedDate',
                'System.AssignedTo','Microsoft.VSTS.Scheduling.OriginalEstimate','Microsoft.VSTS.Scheduling.CompletedWork',
                'Microsoft.VSTS.Common.ClosedDate') -join ','
    # Mit -AllTypes zaehlen auch Elternvorgaenge als erledigt - dann braucht es auch ihre Historie,
    # sonst koennten sie nie als wiedereroeffnet gelten.
    $typen = @(@($script:BookedTypeName) + @($Types) | Where-Object { $_ } | Select-Object -Unique)
    $typFilter = if ($script:CountAllTypes) { '' } else { '&types=' + (($typen | ForEach-Object { [uri]::EscapeDataString($_) }) -join ',') }
    $start  = $From.ToUniversalTime().ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", $inv)
    $wurzel = if ($Proj) { "$Base/$Proj" } else { $Base }
    $url    = "$wurzel/_apis/wit/reporting/workitemrevisions?fields=$felder$typFilter&startDateTime=$start&api-version=$ApiVer"
    $bereich = if ($Proj) { "Projekt '$Proj'" } else { 'gesamte Collection' }
    $welche = if ($script:CountAllTypes) { 'aller Vorgaenge' } else { $typen -join ', ' }
    Write-Host "  -> Revisionshistorie ($welche) seit $($From.ToString('dd.MM.yyyy')), $bereich..." -ForegroundColor DarkGray
    $map = @{}
    $unsortiert = @{}
    $seiten = 0; $anzahl = 0
    while ($url) {
        $r = Invoke-Tfs -Url $url
        $seiten++
        foreach ($v in @($r.values)) {
            $f = $v.fields
            if (-not $f -or -not $f.'System.ChangedDate') { continue }
            $id = [int]$v.id
            $liste = $map[$id]
            if ($null -eq $liste) { $liste = New-Object System.Collections.Generic.List[object]; $map[$id] = $liste }
            $rev = [int]$v.rev
            if ($liste.Count -gt 0 -and $liste[$liste.Count - 1].Rev -gt $rev) { $unsortiert[$id] = $true }
            $liste.Add([pscustomobject]@{
                Rev       = $rev
                Type      = [string]$f.'System.WorkItemType'
                Changed   = [datetime]$f.'System.ChangedDate'
                State     = [string]$f.'System.State'
                Iteration = [string]$f.'System.IterationPath'
                Account   = Get-AccountName ([string]$f.'System.AssignedTo')
                Original  = [double]$f.'Microsoft.VSTS.Scheduling.OriginalEstimate'
                Completed = [double]$f.'Microsoft.VSTS.Scheduling.CompletedWork'
                Closed    = if ($f.'Microsoft.VSTS.Common.ClosedDate') { [datetime]$f.'Microsoft.VSTS.Common.ClosedDate' } else { $null }
            })
            $anzahl++
        }
        if ($seiten % 10 -eq 0) { Write-Host ("     {0} Revisionen ..." -f $anzahl) -ForegroundColor DarkGray }
        $url = if ($r.isLastBatch -or -not $r.nextLink) { $null } else { [string]$r.nextLink }
    }
    # Die API liefert nach Aenderungszeit, die Revisionen eines Vorgangs kommen also fast immer schon
    # in Reihenfolge. Nur die Ausnahmen sortieren - Sort-Object auf jeder der Listen kostete Sekunden.
    $ergebnis = @{}
    foreach ($id in $map.Keys) {
        $ergebnis[$id] = if ($unsortiert.ContainsKey($id)) { @($map[$id] | Sort-Object Rev) } else { $map[$id].ToArray() }
    }
    Write-Host "     $anzahl Revisionen von $($ergebnis.Count) Vorgaengen geladen." -ForegroundColor DarkGray
    return $ergebnis
}

function Get-ReopenedIds {
    <#
      Aufgaben, die im Zeitraum aus einem erledigten Zustand wieder geoeffnet wurden. Ein Wechsel nach
      "Entfernt" zaehlt nicht - verworfen ist nicht nachgebessert.
    #>
    param([hashtable]$Revisions, [datetime]$From)
    $set = @{}
    foreach ($id in $Revisions.Keys) {
        $vorher = $null
        foreach ($r in $Revisions[$id]) {
            if ($vorher -and $r.Changed -ge $From -and
                $script:DoneStates -contains $vorher.State -and
                $script:DoneStates -notcontains $r.State -and $script:RemovedStates -notcontains $r.State) {
                $set[[int]$id] = $true
                break
            }
            $vorher = $r
        }
    }
    return $set
}

function Select-RevisionsByType {
    <#  Teilmenge der Historie: nur Vorgaenge, deren letzte Revision einen der Typen traegt.  #>
    param([hashtable]$Revisions, [string[]]$Types)
    $teil = @{}
    foreach ($id in $Revisions.Keys) {
        $revs = $Revisions[$id]
        if ($Types -contains $revs[$revs.Count - 1].Type) { $teil[$id] = $revs }
    }
    return $teil
}

function Get-DeliveryAttribution {
    <#
      Wer hat die im Zeitraum erledigten User Storys und Fehler umgesetzt? Der heutige Bearbeiter ist dafuer
      untauglich: Am Ende haelt oft die QS den Vorgang. Umsetzer ist, wer ihn im Zustand "Aktiv" am laengsten
      hatte, ohne QS-Konten; ohne Aktiv-Phase der letzte Bearbeiter, der nicht zur QS gehoert. Zusaetzlich die
      QS-Konten, die beteiligt waren - das ist die Abnahmearbeit.
      Gezaehlt wird die Zeit innerhalb der geladenen Historie; wer davor schon lange daran sass, faellt weg.
    #>
    param([hashtable]$Revisions, [datetime]$From, [string[]]$QaAccounts)
    $qa = @{}
    foreach ($a in @($QaAccounts)) { if ($a) { $qa[$a.ToLower()] = $true } }
    $ergebnis = New-Object System.Collections.Generic.List[object]
    foreach ($id in $Revisions.Keys) {
        $revs = $Revisions[$id]
        $letzte = $revs[$revs.Count - 1]
        if ($script:DoneStates -notcontains $letzte.State) { continue }
        $abschluss = if ($letzte.Closed) { $letzte.Closed } else { $letzte.Changed }
        if ($abschluss -lt $From) { continue }
        $dauer = @{}; $beteiligteQs = @{}; $letzterNichtQs = ''
        for ($k = 0; $k -lt $revs.Count; $k++) {
            $r = $revs[$k]
            if (-not $r.Account) { continue }
            if ($qa.ContainsKey($r.Account)) { $beteiligteQs[$r.Account] = $true; continue }
            $letzterNichtQs = $r.Account
            if ($script:ActiveStates -contains $r.State -and $k -lt $revs.Count - 1) {
                $dauer[$r.Account] = [double]$dauer[$r.Account] + ($revs[$k + 1].Changed - $r.Changed).TotalHours
            }
        }
        $umsetzer = if ($dauer.Count -gt 0) { @($dauer.GetEnumerator() | Sort-Object Value -Descending)[0].Key } else { $letzterNichtQs }
        $ergebnis.Add([pscustomobject]@{ Id = [int]$id; Type = $letzte.Type; Implementer = $umsetzer; QaInvolved = @($beteiligteQs.Keys) })
    }
    return $ergebnis.ToArray()
}

function Get-DeliveryStats {
    <#
      Lieferung eines Teams (oder einer Person) aus der Zuordnung von Get-DeliveryAttribution: wie viele
      User Storys und Fehler es umgesetzt hat, an wie vielen seine QS beteiligt war und wie viele davon
      andere umgesetzt haben. Ohne QS-Rolle bleiben die Abnahmen $null (im Bericht ein Strich) - eine 0
      laese sich als "nichts abgenommen".
    #>
    param($Attribution, [string[]]$Accounts, [string[]]$QaAccounts)
    $eigene = @{}; foreach ($a in @($Accounts)) { if ($a) { $eigene[$a.ToLower()] = $true } }
    $qs = @{}; foreach ($a in @($QaAccounts)) { if ($a) { $qs[$a.ToLower()] = $true } }
    $umgesetzt = @($Attribution | Where-Object { $_.Implementer -and $eigene.ContainsKey($_.Implementer) })
    $abnahmen = @($Attribution | Where-Object { @($_.QaInvolved | Where-Object { $qs.ContainsKey($_) }).Count -gt 0 })
    $mitQs = $qs.Count -gt 0
    return [pscustomobject]@{
        Delivered      = $umgesetzt.Count
        DeliveredTypes = (($umgesetzt | Group-Object Type | Sort-Object Name | ForEach-Object { "$($_.Name) $($_.Count)" }) -join ', ')
        # $( ): PS 5.1 parst ein if ohne else als Wert im Hashliteral nicht
        QaAcceptances  = $(if ($mitQs) { $abnahmen.Count })
        QaForOthers    = $(if ($mitQs) { @($abnahmen | Where-Object { -not ($_.Implementer -and $eigene.ContainsKey($_.Implementer)) }).Count })
    }
}

function Get-IterationSchedule {
    <#  Iterationen eines Projekts mit Start- und Enddatum, als flache Liste mit vollem Pfad (Projekt\Team\Sprint).  #>
    param([string]$Base, [string]$Proj, [string]$ApiVer)
    Write-Host "  -> Sprint-Zeitplan des Projekts '$Proj'..." -ForegroundColor DarkGray
    $wurzel = Invoke-Tfs -Url ("$Base/$Proj/_apis/wit/classificationnodes/iterations?" + '$depth=10' + "&api-version=$ApiVer")
    $liste = New-Object System.Collections.Generic.List[object]
    $offen = New-Object System.Collections.Generic.Stack[object]
    $offen.Push(@($wurzel, [string]$wurzel.name))
    while ($offen.Count -gt 0) {
        $e = $offen.Pop()
        $knoten = $e[0]; $pfad = [string]$e[1]
        $att = $knoten.attributes
        if ($att -and $att.startDate -and $att.finishDate) {
            $liste.Add([pscustomobject]@{
                Path = $pfad; Name = [string]$knoten.name
                Start = (ConvertTo-UtcDate $att.startDate); Finish = (ConvertTo-UtcDate $att.finishDate)
            })
        }
        foreach ($k in @($knoten.children)) { if ($k) { $offen.Push(@($k, "$pfad\$($k.name)")) } }
    }
    return $liste.ToArray()
}

function Get-IterationIndex {
    <#  Sprintpfad (klein geschrieben) -> Ids der Aufgaben, die je darin lagen. Spart je Team den Lauf ueber alle Aufgaben.  #>
    param([hashtable]$Revisions)
    $index = @{}
    foreach ($id in $Revisions.Keys) {
        $gesehen = @{}
        foreach ($r in $Revisions[$id]) {
            $p = $r.Iteration.ToLower()
            if ($gesehen.ContainsKey($p)) { continue }
            $gesehen[$p] = $true
            if (-not $index.ContainsKey($p)) { $index[$p] = New-Object System.Collections.Generic.List[int] }
            $index[$p].Add([int]$id)
        }
    }
    return $index
}

function Get-RevisionAt {
    <#  Stand eines Vorgangs zu einem Zeitpunkt: die letzte Revision davor, sonst $null.  #>
    param($Revisions, [datetime]$At)
    $treffer = $null
    foreach ($r in $Revisions) { if ($r.Changed -le $At) { $treffer = $r } else { break } }
    return $treffer
}

function ConvertTo-SprintSummary {
    <#  Fasst Sprintergebnisse eines Teams zusammen - aus Summen, nicht aus Mittelwerten je Sprint.  #>
    param([object[]]$Sprints)
    $liste = @($Sprints | Where-Object { $_ -and ($_.Zugesagt + $_.AmEnde) -gt 0 } | Sort-Object Finish)
    if ($liste.Count -eq 0) { return $null }
    $zu = [double](($liste | Measure-Object Zugesagt -Sum).Sum)
    $er = [double](($liste | Measure-Object Erledigt -Sum).Sum)
    $am = [double](($liste | Measure-Object AmEnde -Sum).Sum)
    $na = [double](($liste | Measure-Object Nachgeschoben -Sum).Sum)
    return [pscustomobject]@{
        Sprints = $liste; Count = $liste.Count
        Committed = $zu; Completed = $er; AtEnd = $am; Added = $na
        Reliability = (Get-Pct $er $zu)
        AddedPct    = (Get-Pct $na $am)
    }
}

function Get-SprintStats {
    <#
      Sprint-Verlaesslichkeit eines Teams: Welcher Anteil der Aufgaben, die am Ende des ersten Sprinttags
      im Sprint lagen, war am Ende des letzten Sprinttags erledigt? Dazu, wie viele Aufgaben erst waehrend
      des Sprints hinzukamen. Gezaehlt werden alle Aufgaben im Sprint, gleich wer sie bearbeitet - die
      Planung gehoert dem Team. Am Sprintende entfernte Aufgaben zaehlen weder als zugesagt noch als verfehlt.
    #>
    # HistoryFrom: Beginn der geladenen Historie (siehe Get-TaskRevisions)
    param([hashtable]$Revisions, [hashtable]$Index, $Schedule, [string]$SprintPath, [datetime]$From, [datetime]$To,
          [datetime]$HistoryFrom = [datetime]::MinValue)
    $praefix = $SprintPath.TrimEnd('\') + '\'
    $jePfad = @{}
    foreach ($s in @($Schedule)) {
        if (-not $s.Path.StartsWith($praefix, [System.StringComparison]::OrdinalIgnoreCase)) { continue }
        # Nur Sprints, die im Zeitraum zu Ende gegangen sind
        if ($s.Finish -lt $From.Date -or $s.Finish -ge $To.Date) { continue }
        $jePfad[$s.Path.ToLower()] = [pscustomobject]@{
            Name = $s.Name; Finish = $s.Finish
            Commit = $s.Start.AddDays(1); Ende = $s.Finish.AddDays(1)
            Zugesagt = 0; Erledigt = 0; Nachgeschoben = 0; AmEnde = 0
        }
    }
    foreach ($p in $jePfad.Keys) {
        if (-not $Index.ContainsKey($p)) { continue }
        $e = $jePfad[$p]
        foreach ($id in $Index[$p]) {
            $revs = $Revisions[$id]
            $beiEnde = Get-RevisionAt $revs $e.Ende
            if (-not $beiEnde -or $script:RemovedStates -contains $beiEnde.State) { continue }
            $beiStart = Get-RevisionAt $revs $e.Commit
            # Keine geladene Revision vor dem Sprintstart, die Aufgabe ist aber aelter: Ihre letzte Aenderung
            # davor liegt vor Beginn der Historie. Wer eine Aufgabe einplant, aendert sie - lag der Sprintstart
            # also weit genug hinter dem Historienbeginn, war sie damals nicht im Sprint (spaeter eingeplant =
            # nachgeschoben). Nahe am Historienbeginn laesst sich das nicht sagen: dann auslassen.
            if (-not $beiStart -and $revs[0].Rev -gt 1 -and ($e.Commit - $HistoryFrom).TotalDays -lt 28) { continue }
            $zugesagt = $beiStart -and $beiStart.Iteration.ToLower() -eq $p -and $script:RemovedStates -notcontains $beiStart.State
            if ($zugesagt) {
                $e.Zugesagt++
                if ($script:DoneStates -contains $beiEnde.State) { $e.Erledigt++ }
            }
            if ($beiEnde.Iteration.ToLower() -eq $p) {
                $e.AmEnde++
                if (-not $zugesagt) { $e.Nachgeschoben++ }
            }
        }
    }
    return ConvertTo-SprintSummary -Sprints @($jePfad.Values)
}

function Get-SprintForeignHours {
    <#
      Wie viel der in den Sprints eines Teams gebuchten Zeit von Personen ausserhalb der gezaehlten
      Kapazitaet stammt: Product Owner, Consultants, Kolleginnen und Kollegen anderer Teams. Diese Arbeit
      geht nicht in die Teamwerte ein - die Zeile zeigt, wie viel das ist. Grundlage ist der letzte Stand
      jeder Aufgabe, die im Zeitraum erledigt wurde und im Sprintbaum des Teams liegt.
    #>
    param([hashtable]$Revisions, [hashtable]$Index, [string]$SprintPath, [string[]]$TeamAccounts, [datetime]$From)
    $praefix = ($SprintPath.TrimEnd('\') + '\').ToLower()
    $team = @{}
    foreach ($a in @($TeamAccounts)) { if ($a) { $team[$a.ToLower()] = $true } }
    $ids = @{}
    foreach ($p in $Index.Keys) {
        if (($p + '\').StartsWith($praefix, [System.StringComparison]::Ordinal)) { foreach ($id in $Index[$p]) { $ids[$id] = $true } }
    }
    $gesamt = 0.0; $fremd = 0.0
    foreach ($id in $ids.Keys) {
        $revs = $Revisions[$id]
        $letzte = $revs[$revs.Count - 1]
        if (-not (($letzte.Iteration.ToLower() + '\').StartsWith($praefix, [System.StringComparison]::Ordinal))) { continue }
        if ($script:DoneStates -notcontains $letzte.State -or $letzte.Completed -le 0) { continue }
        # Abschlussdatum aus dem Feld, wenn gepflegt - sonst die erste Revision der letzten Folge erledigter
        # Staende. Ohne Feld und mit lauter erledigten Revisionen ab Rev > 1 ist der Abschluss unbekannt.
        if ($letzte.Closed) {
            if ($letzte.Closed -lt $From) { continue }
        } else {
            $k = $revs.Count - 1
            while ($k -gt 0 -and $script:DoneStates -contains $revs[$k - 1].State) { $k-- }
            if ($k -eq 0 -and $revs[0].Rev -gt 1) { continue }
            if ($revs[$k].Changed -lt $From) { continue }
        }
        $gesamt += $letzte.Completed
        if (-not $team.ContainsKey($letzte.Account)) { $fremd += $letzte.Completed }
    }
    return [pscustomobject]@{ TreeHours = $gesamt; ForeignHours = $fremd; ForeignPct = (Get-Pct $fremd $gesamt) }
}

function Get-SprintShare {
    <#
      Wo die gebuchten Stunden eines Teams liegen: in den eigenen Sprints, in denen eines anderen Teams im
      Vergleich oder ausserhalb (Kundenprojekte, Iterationen ohne Team). Prueft die Zuordnung ueber die
      Personen: Liegt fast alles im eigenen Sprintbaum, stimmt sie.
    #>
    param($Items, [string]$OwnPath, [string[]]$OtherPaths)
    $ord = [System.StringComparison]::Ordinal
    $eigen = ($OwnPath.TrimEnd('\') + '\').ToLower()
    $andere = @($OtherPaths | Where-Object { $_ } | ForEach-Object { ($_.TrimEnd('\') + '\').ToLower() } | Where-Object { $_ -ne $eigen })
    $own = 0.0; $other = 0.0; $outside = 0.0
    foreach ($it in @($Items)) {
        $std = [double]$it.Completed
        if ($std -le 0) { continue }
        $pfad = ([string]$it.Iteration + '\').ToLower()
        if ($pfad.StartsWith($eigen, $ord)) { $own += $std }
        elseif (@($andere | Where-Object { $pfad.StartsWith($_, $ord) }).Count -gt 0) { $other += $std }
        else { $outside += $std }
    }
    $summe = $own + $other + $outside
    return [pscustomobject]@{
        Own = $own; Other = $other; Outside = $outside; Total = $summe
        OwnPct = (Get-Pct $own $summe); OtherPct = (Get-Pct $other $summe); OutsidePct = (Get-Pct $outside $summe)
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
# Daten laden: Git-Commits
# ---------------------------------------------------------------------------

function ConvertTo-GitAuthorKey {
    <#  Vergleichsschluessel fuer Namen: Zusatz in Klammern weg ("Name (Firma)"), "Nachname, Vorname"
        gedreht, Kleinschreibung, Unicode NFC, Leerraum vereinheitlicht.  #>
    param([string]$Name)
    if ([string]::IsNullOrWhiteSpace($Name)) { return '' }
    $n = $Name -replace '\s*\([^)]*\)', ' '
    if ($n -match '^\s*([^,]+),\s*(.+)$') { $n = "$($Matches[2]) $($Matches[1])" }
    return (($n.Normalize([Text.NormalizationForm]::FormC).ToLowerInvariant() -split '\s+') | Where-Object { $_ }) -join ' '
}

function Get-GitCommits {
    <#
      Git-Commits der Repositories in -Projects, ueber alle aktuellen Zweige: der Standardzweig und je
      weiterem Zweig die Commits, die nicht im Standardzweig sind (commitsbatch mit compareVersion).
      Abgefragt werden nur Zweige mit eigenen Commits und einer Aenderung im Zeitraum (stats/branches),
      nach Commit-Id entdoppelt. Ohne Zweig liefert die Commit-Liste alles, was der Server je gesehen
      hat - auch geloeschte Zweige und Rebase-Kopien, rund das Dreifache.

      Nicht gezaehlt:
        * aus TFVC portierte Changesets (git-tfs): Ihr Text beginnt mit dem TFVC-Pfad "[$/...]", und sie
          stecken schon in den Changesets. Die git-tfs-id am Textende taugt nicht - die Liste kuerzt Texte.
        * Merges mit Git-Standardtext ("Merge branch ...", "Merge remote-tracking branch ..."). Die Liste
          nennt keine Eltern; "Merged PR ..." bleibt drin, weil es meist ein Squash mit echtem Inhalt ist.
      Der Zeitraum gilt fuer das Autordatum. Der Server filtert fromDate nach dem Commit-Datum - nach
      einem Rebase liegt das Autordatum davor.
      Fehler gehen an den Aufrufer: Ein halb geladenes Ergebnis saehe aus wie echte, niedrige Zahlen.
      '*' in -Projects steht fuer alle Projekte der Collection. Je Repository kommt zuerst die
      Zweigstatistik; ein ruhendes Repository (kein Zweig im Zeitraum geaendert) kostet nur diesen Aufruf.
      Forks teilen die Historie mit ihrem Original - die Commit-Id entdoppelt sie.
    #>
    param([string]$Base, [string[]]$Projects, [datetime]$From, [datetime]$To, [string]$ApiVer)
    $vonTxt = $From.ToString('yyyy-MM-dd')
    $gesehen = @{}
    $ergebnis = New-Object System.Collections.Generic.List[object]
    $projekte = @($Projects | Where-Object { $_ })
    $alleProjekte = $projekte -contains '*'
    $quellen = if ($alleProjekte) { @("$Base/_apis/git/repositories?api-version=$ApiVer") }
               else { @($projekte | ForEach-Object { "$Base/$([uri]::EscapeDataString($_))/_apis/git/repositories?api-version=$ApiVer" }) }
    $repos = @(foreach ($q in $quellen) { @((Invoke-Tfs -Url $q).value) })
    $bereich = if ($alleProjekte) { 'alle Projekte' } else { $projekte -join ', ' }
    Write-Host "  -> Git-Commits aus $($repos.Count) Repositories ($bereich, alle Zweige)..." -ForegroundColor DarkGray
    $aktiv = 0
    foreach ($r in $repos) {
        if (-not $r.defaultBranch) { continue }   # leeres Repository
        $repoUrl  = "$Base/_apis/git/repositories/$($r.id)"
        $standard = $r.defaultBranch -replace '^refs/heads/', ''
        $zweige = @(@((Invoke-Tfs -Url "$repoUrl/stats/branches?api-version=$ApiVer").value) | Where-Object {
            $_.commit.committer.date -and [datetime]$_.commit.committer.date -ge $From })
        if (-not $zweige.Count) { continue }
        $aktiv++
        $roh = New-Object System.Collections.Generic.List[object]
        if (@($zweige | Where-Object { $_.name -eq $standard }).Count) {
            # $top wirkt in api-version 3.0 nur ohne das Praefix "searchCriteria." - mit ihm bleibt es bei 100
            $skip = 0
            do {
                $url = "$repoUrl/commits?searchCriteria.itemVersion.version=$([uri]::EscapeDataString($standard))&searchCriteria.itemVersion.versionType=branch&searchCriteria.fromDate=$vonTxt&`$top=1000&`$skip=$skip&api-version=$ApiVer"
                $seite = @((Invoke-Tfs -Url $url).value)
                foreach ($c in $seite) { $roh.Add($c) }
                $skip += $seite.Count
            } while ($seite.Count -eq 1000)
        }
        foreach ($z in @($zweige | Where-Object { $_.aheadCount -gt 0 })) {
            $skip = 0
            do {
                $body = @{ itemVersion    = @{ version = $standard; versionType = 'branch' }
                           compareVersion = @{ version = [string]$z.name; versionType = 'branch' }
                           fromDate = $vonTxt; '$top' = 1000; '$skip' = $skip }
                $seite = @((Invoke-Tfs -Url "$repoUrl/commitsbatch?api-version=$ApiVer" -Method Post -Body $body).value)
                foreach ($c in $seite) { $roh.Add($c) }
                $skip += $seite.Count
            } while ($seite.Count -eq 1000)
        }
        foreach ($c in $roh) {
            if ($gesehen.ContainsKey($c.commitId)) { continue }
            $gesehen[$c.commitId] = $true
            $text = [string]$c.comment
            if ($text -match '^\s*\[\$/' -or $text -match '^Merge (remote-tracking )?(branch|commit) ') { continue }
            if (-not $c.author.date) { continue }
            $datum = [datetime]$c.author.date
            if ($datum -lt $From -or $datum -gt $To) { continue }
            $ergebnis.Add([pscustomobject]@{
                Id     = [string]$c.commitId
                Login  = ((([string]$c.author.email) -split '@')[0] -split '\\')[-1].ToLowerInvariant()
                Author = ConvertTo-GitAuthorKey ([string]$c.author.name)
                Date   = $datum
            })
        }
    }
    Write-Host "     $($ergebnis.Count) Git-Commits aus $aktiv im Zeitraum geaenderten Repositories (ohne portierte TFVC-Changesets und Standard-Merges)." -ForegroundColor DarkGray
    return $ergebnis.ToArray()
}

function Get-GitCommitCount {
    <#
      Git-Commits einer Person oder eines Teams: zugeordnet ueber den Kontonamen vor dem @ der E-Mail -
      die Domain wechselt etwa nach einer Umfirmierung, der Kontoname bleibt -, ersatzweise ueber den Namen.
    #>
    param($Commits, [string[]]$Accounts, [string[]]$Names)
    $logins = @{}; foreach ($a in @($Accounts)) { if ($a) { $logins[(Get-AccountName $a)] = $true } }
    $namen  = @{}; foreach ($n in @($Names))    { $k = ConvertTo-GitAuthorKey $n; if ($k) { $namen[$k] = $true } }
    return @($Commits | Where-Object { $logins.ContainsKey($_.Login) -or $namen.ContainsKey($_.Author) }).Count
}

# ---------------------------------------------------------------------------
# Demo-Daten
# ---------------------------------------------------------------------------

function New-DemoWorkItems {
    # IdOffset: mehrere Demo-Personen in einem Team brauchen disjunkte IDs, sonst haelt
    # die Duplikatpruefung beim Zusammenfuehren ihre Vorgaenge fuer dieselben.
    # SprintPath: Sprintbaum des Demo-Teams - neun von zehn Aufgaben liegen darin, der Rest in Kundenprojekten.
    param([int]$Months, [int]$Seed = 20260614, [int]$IdOffset = 0, [string]$SprintPath)
    $rnd = [System.Random]::new($Seed)
    # Typnamen wie in der echten Collection, damit der Demo-Modus denselben Typfilter durchlaeuft.
    $typeWeights = @('Aufgabe','Aufgabe','Aufgabe','Aufgabe','Fehler','User Story','User Story')
    # Aktivitaeten ungefaehr so verteilt wie in einer echten Collection, mit einem Rest ohne Angabe.
    $aktivitaeten = @('Entwicklung','Entwicklung','Entwicklung','Entwicklung','Entwicklung','Entwicklung','Test','Anforderungen','Bereitstellung','')
    $kunden = @('Mustermann GmbH','Beispiel AG','Demo Kunde KG')
    $items = @()
    $id = 41200 + $IdOffset
    for ($m = $Months - 1; $m -ge 0; $m--) {
        $count = $rnd.Next(2, 7)
        for ($k = 0; $k -lt $count; $k++) {
            $created = (Get-Date).AddMonths(-$m).AddDays($rnd.Next(0, 25)).AddHours(-$rnd.Next(0, 200))
            # Im laufenden Monat laege das Datum sonst teils in der Zukunft
            if ($created -gt (Get-Date)) { $created = (Get-Date).AddDays(-$rnd.Next(1, 20)) }
            $type = $typeWeights[$rnd.Next(0, $typeWeights.Count)]
            $orig = [math]::Round(($rnd.Next(2, 40) + $rnd.NextDouble()), 1)
            # tatsaechlich: meist nah dran, manchmal drueber/drunter
            $factor = 0.7 + $rnd.NextDouble() * 0.8
            $comp = [math]::Round($orig * $factor, 1)
            $cycle = $rnd.Next(1, 25)
            $closed = $created.AddDays($cycle).AddHours($rnd.Next(0, 8))
            if ($closed -gt (Get-Date)) { $closed = (Get-Date).AddHours(-$rnd.Next(1, 48)) }
            # Offen: im laufenden Monat haeufig, aelter selten - die liegen gebliebenen Aufgaben
            $isOpen = ($m -eq 0 -and $rnd.NextDouble() -lt 0.4) -or ($m -ge 3 -and $rnd.NextDouble() -lt 0.04)
            $due = $created.AddDays($rnd.Next(5, 20))
            # Wie im Echtbetrieb: manche Aufgaben ohne Buchung, ohne Schaetzung oder ohne Aktivitaet
            $aktivitaet = $aktivitaeten[$rnd.Next(0, $aktivitaeten.Count)]
            $ohneBuchung = $rnd.NextDouble() -lt 0.12
            $ohneSchaetzung = $rnd.NextDouble() -lt 0.08
            $iteration = if (-not $SprintPath) { "Sprint $($rnd.Next(40,60))" }
                         elseif ($rnd.NextDouble() -lt 0.9) { "$SprintPath\Sprint $($rnd.Next(40,60))" }
                         else { $kunden[$rnd.Next(0, $kunden.Count)] }
            $id++
            $items += [pscustomobject]@{
                Id        = $id
                Title     = "$type #$id - Beispielaufgabe im Modul " + @('Auftrag','Lager','Buchhaltung','Reporting','UI','Schnittstelle')[$rnd.Next(0,6)]
                Type      = $type
                State     = if ($isOpen) { 'Active' } else { @('Closed','Done','Resolved')[$rnd.Next(0,3)] }
                Created   = $created
                Changed   = if ($isOpen -and $m -eq 0) { Get-Date } elseif ($isOpen) { $created.AddDays($cycle) } else { $closed }
                Closed    = if ($isOpen) { $null } else { $closed }
                Due       = $due
                Original  = if ($ohneSchaetzung) { 0 } else { $orig }
                Completed = if ($isOpen) { [math]::Round($comp * 0.5, 1) } elseif ($ohneBuchung) { 0 } else { $comp }
                Remaining = if ($isOpen) { [math]::Round($orig * 0.5, 1) } else { 0 }
                Priority  = $rnd.Next(1, 5)
                Activity  = $aktivitaet
                Project   = @('eEvolution 6','eEvolution Mobile','Mustermann GmbH','Beispiel AG','Demo Kunde KG')[$rnd.Next(0,5)]
                Iteration = $iteration
                Area      = 'eEvolution\' + @('Kern','Module','Schnittstellen')[$rnd.Next(0,3)]
            }
        }
    }
    return $items
}

function New-DemoReopened {
    <#  Zufaellig ausgewaehlte Demo-Aufgaben gelten als wiedereroeffnet - so zeigt der Demo-Lauf die Zeile.  #>
    param($Items, [int]$Seed, [double]$Rate = 0.06)
    $rnd = [System.Random]::new($Seed)
    $set = @{}
    foreach ($it in @($Items)) { if ($it -and $rnd.NextDouble() -lt $Rate) { $set[[int]$it.Id] = $true } }
    return $set
}

function New-DemoSprintStats {
    <#  Sprintergebnisse zum Ansehen des Layouts: Zweiwochensprints ueber den Zeitraum.  #>
    param([int]$Months, [int]$Seed)
    $rnd = [System.Random]::new($Seed)
    $ende = (Get-Date).Date
    $s = $ende.AddMonths(-$Months)
    $liste = @(); $n = 0
    while ($s.AddDays(14) -le $ende) {
        $n++
        $zu = $rnd.Next(12, 40)
        $er = [int][math]::Round($zu * (0.62 + $rnd.NextDouble() * 0.36))
        $na = $rnd.Next(1, 12)
        $liste += [pscustomobject]@{ Name = "Sprint $n"; Finish = $s.AddDays(13); Zugesagt = $zu; Erledigt = $er; Nachgeschoben = $na; AmEnde = $zu + $na - $rnd.Next(0, 4) }
        $s = $s.AddDays(14)
    }
    return ConvertTo-SprintSummary -Sprints $liste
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
    $w = [math]::Max($script:ChartW, [int](($k * 15 + 26) * $n + 58))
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
    $w = $script:ChartW; $padL = 44; $padR = 14; $padT = 14; $padB = if ($rotate) { 96 } else { 46 }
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
    # Werte duerfen $null sein (nicht erhoben, etwa ein Quartal ohne geschaetzte Aufgabe): Dort setzt
    # die Linie aus, statt auf null zu fallen. RefLine zeichnet eine gestrichelte Bezugslinie (100 %).
    param([string[]]$Labels, [hashtable[]]$Series, [string]$Unit = '', [int]$Width = $script:ChartW, [int]$Height = 300,
          [double]$RefLine = -1)
    if (-not $Labels -or $Labels.Count -eq 0) { return '<p class="empty">Keine Daten.</p>' }
    $reihen = @($Series | Where-Object { $_ })
    if ($reihen.Count -eq 0) { return '<p class="empty">Keine Daten.</p>' }
    $w = $Width; $h = $Height; $padL = 48; $padR = 16; $padT = 14; $padB = 46
    $plotW = $w - $padL - $padR; $plotH = $h - $padT - $padB
    $alle = @($reihen | ForEach-Object { $_.Values } | Where-Object { $null -ne $_ })
    if ($alle.Count -eq 0) { return '<p class="empty">Keine Daten.</p>' }
    $max = Get-NiceMax ([math]::Max([double](($alle | Measure-Object -Maximum).Maximum), $RefLine))
    # So viele Nachkommastellen, wie der Gitterabstand braucht (Hoechstwert 10 -> 2,5 und 7,5;
    # Hoechstwert 5 -> 1,25 und 3,75). Sonst stuende "1,3" an der Linie fuer 1,25.
    $gitter = $max / 4
    $achsStellen = 0
    while ($achsStellen -lt 2 -and [math]::Abs($gitter * [math]::Pow(10, $achsStellen) - [math]::Round($gitter * [math]::Pow(10, $achsStellen))) -gt 1e-9) { $achsStellen++ }
    $n = $Labels.Count
    # Punkte mittig in gleich breiten Feldern: Die aeusseren Beschriftungen ragen so nicht ueber den Rand.
    $step = $plotW / $n
    $xVon = { param($i) $padL + ($i + 0.5) * $step }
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
    if ($RefLine -ge 0 -and $max -gt 0) {
        $yRef = ($padT + $plotH - $plotH * $RefLine / $max).ToString('0.#', $inv)
        [void]$sb.Append("<line x1='$padL' y1='$yRef' x2='$($padL+$plotW)' y2='$yRef' stroke='#64748b' stroke-width='1.2' stroke-dasharray='5 4'/>")
    }
    for ($j = 0; $j -lt $reihen.Count; $j++) {
        $r = $reihen[$j]
        $col = if ($r.Color) { $r.Color } else { Get-DevColor $j }
        # Punkte je Wert, $null fuer fehlende; die Linie besteht aus den zusammenhaengenden Stuecken.
        $pts = New-Object object[] $n
        for ($i = 0; $i -lt $n; $i++) {
            if ($null -eq $r.Values[$i]) { continue }
            $v = [double]($r.Values[$i])
            $y = $padT + $plotH - $(if ($max -gt 0) { $plotH * $v / $max } else { 0 })
            $pts[$i] = "$((& $xVon $i).ToString('0.#',$inv)),$($y.ToString('0.#',$inv))"
        }
        $stueck = New-Object System.Collections.Generic.List[string]
        for ($i = 0; $i -le $n; $i++) {
            if ($i -lt $n -and $pts[$i]) { $stueck.Add($pts[$i]); continue }
            if ($stueck.Count -gt 1) {
                [void]$sb.Append("<polyline points='$($stueck -join ' ')' fill='none' stroke='$col' stroke-width='2.5' stroke-linejoin='round' stroke-linecap='round'/>")
            }
            $stueck.Clear()
        }
        for ($i = 0; $i -lt $n; $i++) {
            if (-not $pts[$i]) { continue }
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

# Gestapelte 100-%-Balken, ein Balken je Zeile (Team), ein Segment je Kategorie. Zeigt Anteile; rechts
# steht die Summe, damit die Groessenordnung sichtbar bleibt. Segments: @{ Name; Color; Dark } (Dark =
# helle Schrift auf dem Segment); Values: je Zeile ein Array mit einem Wert je Segment.
function New-StackedBarChart {
    param([string[]]$Rows, [hashtable[]]$Segments, [object[]]$Values, [string]$Unit = 'h')
    if (-not $Rows -or $Rows.Count -eq 0 -or -not $Segments) { return '<p class="empty">Keine Daten.</p>' }
    $labelW = 190; $sumW = 100; $barW = $script:ChartW - $labelW - $sumW; $rowH = 38; $barH = 26; $padT = 6
    $w = $labelW + $barW + $sumW; $h = $padT * 2 + $Rows.Count * $rowH
    $sb = [System.Text.StringBuilder]::new()
    [void]$sb.Append("<svg viewBox='0 0 $w $h' class='chart' preserveAspectRatio='xMidYMid meet'>")
    for ($i = 0; $i -lt $Rows.Count; $i++) {
        $y = $padT + $i * $rowH + ($rowH - $barH) / 2
        $yText = ($y + $barH / 2 + 4).ToString('0.#', $inv)
        $vals = @($Values[$i])
        $summe = [double](($vals | Measure-Object -Sum).Sum)
        [void]$sb.Append("<text x='$($labelW - 10)' y='$yText' text-anchor='end' style='font-size:13px;font-weight:600;fill:var(--ink)'>$($Rows[$i])</text>")
        if ($summe -le 0) {
            [void]$sb.Append("<text x='$labelW' y='$yText' class='axlbl'>keine gebuchten Stunden</text>")
            continue
        }
        $x = [double]$labelW
        for ($j = 0; $j -lt $Segments.Count; $j++) {
            $v = [double]$vals[$j]
            if ($v -le 0) { continue }
            $sw = $barW * $v / $summe
            $pct = 100 * $v / $summe
            $seg = $Segments[$j]
            [void]$sb.Append("<rect x='$($x.ToString('0.##',$inv))' y='$($y.ToString('0.#',$inv))' width='$($sw.ToString('0.##',$inv))' height='$barH' fill='$($seg.Color)'><title>$($Rows[$i]) &middot; $($seg.Name): $(fmt $v 0) $Unit ($(fmt $pct 0) %)</title></rect>")
            # Beschriftung nur, wo sie ins Segment passt; der Rest steht im Tooltip
            if ($sw -ge 36) {
                $tc = if ($seg.Dark) { '#ffffff' } else { '#0f172a' }
                [void]$sb.Append("<text x='$(($x + $sw / 2).ToString('0.#',$inv))' y='$yText' text-anchor='middle' style='font-size:11.5px;font-weight:600;fill:$tc'>$(fmt $pct 0) %</text>")
            }
            $x += $sw
        }
        [void]$sb.Append("<text x='$($labelW + $barW + 10)' y='$yText' class='axlbl' style='font-size:12px'>$(fmt $summe 0) $Unit</text>")
    }
    [void]$sb.Append('</svg>')
    $legend = '<div class="legend">' + (($Segments | ForEach-Object { "<span><i style='background:$($_.Color)'></i>$($_.Name)</span>" }) -join '') + '</div>'
    return $sb.ToString() + $legend
}

function New-LineChart {
    param([string[]]$Labels, [double[]]$Values, [string]$Color = '#16a34a')
    if (-not $Labels -or $Labels.Count -eq 0) { return '<p class="empty">Keine Daten.</p>' }
    $w = $script:ChartW; $h = 280; $padL = 44; $padR = 14; $padT = 14; $padB = 46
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
.wrap.wide{max-width:1600px}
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
.grid3{display:grid;grid-template-columns:repeat(3,1fr);gap:20px}
.split{display:grid;grid-template-columns:240px 1fr;gap:24px;align-items:center}
.chart{width:100%;height:auto}
.grid{stroke:var(--line);stroke-width:1}
.axlbl{fill:var(--muted);font-size:11px}
.barval{fill:var(--ink);font-size:11px;font-weight:600}
.donut{width:200px;height:200px}
.donut-num{font-size:34px;font-weight:700;fill:var(--ink)}
.donut-sub{font-size:12px;fill:var(--muted)}
.legend{display:flex;flex-wrap:wrap;gap:6px 18px;justify-content:center;margin-top:10px;font-size:13px;color:var(--muted)}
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
td.warn{background:#fef3c7;color:#92400e;font-weight:700}
td.na{color:var(--muted)}
table.cmp td.ind{padding-left:30px;font-weight:500;color:#334155}
table.cmp tr.grp td{background:#f1f5f9;color:#334155;font-size:11.5px;font-weight:700;text-transform:uppercase;letter-spacing:.05em;padding:7px 12px}
.sub{font-size:11px;color:var(--muted);font-weight:400;margin-top:2px}
td.win .sub{color:#3f8f5b}
td.warn .sub{color:#a16207}
.chart-h{font-size:14px;margin:8px 0 2px}
.lesehilfe{display:grid;grid-template-columns:repeat(auto-fit,minmax(360px,1fr));gap:5px 32px;margin-top:16px;font-size:12.5px;color:var(--muted);line-height:1.45}
.lesehilfe b{color:var(--ink)}
.empty{color:var(--muted);text-align:center;padding:18px}
.scroll{max-height:520px;overflow:auto;border:1px solid var(--line);border-radius:10px}
/* Vergleichstabelle: nur seitlich scrollen, wenn viele Spalten nicht passen - nie in der Hoehe abschneiden. */
.hscroll{overflow-x:auto}
.scroll table thead th{position:sticky;top:0;background:var(--card)}
footer{color:var(--muted);font-size:12px;text-align:center;margin-top:24px}
.note{background:#fff7ed;border:1px solid #fed7aa;color:#9a3412;border-radius:10px;padding:10px 14px;font-size:13px;margin-bottom:20px}
.punkte{display:grid;grid-template-columns:repeat(auto-fit,minmax(340px,1fr));gap:6px 32px}
.punkte h3{font-size:14px;margin:12px 0 4px}
.punkte ul{margin:0;padding-left:18px}
.punkte li{font-size:13.5px;margin:4px 0;line-height:1.5}
.punkte.tabellen{margin-bottom:10px}
.punkte.tabellen ul,.punkte.tabellen .gruppentext{max-width:1100px}
.punkte .gruppentext{font-size:13.5px;margin:4px 0 8px;line-height:1.5}
table.mini{width:auto;min-width:560px;margin:4px 0 10px}
.kern{font-size:15px;font-weight:600;margin:4px 0 12px;padding:10px 14px;background:#eff6ff;border-left:4px solid var(--blue);border-radius:6px}
@media (max-width:1400px){.grid3{grid-template-columns:1fr 1fr}}
@media (max-width:780px){.kpis{grid-template-columns:repeat(2,1fr)}.grid2,.grid3,.split{grid-template-columns:1fr}}
@media print{
  body{background:#fff}.wrap{max-width:none;padding:0}
  header.hero{box-shadow:none}section.card,.kpi{box-shadow:none;border:1px solid var(--line)}
  section.card{break-inside:avoid}.scroll{max-height:none;overflow:visible}
}
'@
}

function Get-DevMetrics {
    <#
      Kennzahlen einer Person oder eines gepoolten Teams.
      PeriodFrom: erledigt zaehlt nur, was ab hier abgeschlossen wurde.
      Reopened:   Hashtable Id -> $true aus der Revisionshistorie; ohne sie bleibt die Kennzahl leer.
    #>
    param($Name, $WorkItems, $Changesets, $MonthList, $DoneStates,
          [datetime]$PeriodFrom = [datetime]::MinValue, [hashtable]$Reopened)
    $wi = @($WorkItems | Where-Object { $_ })
    foreach ($it in $wi) {
        $eff = if ($it.Closed) { $it.Closed } else { $it.Changed }
        $it | Add-Member -NotePropertyName DoneDate -NotePropertyValue $eff -Force
    }
    $csListe = @($Changesets | Where-Object { $_ })
    # Nur die gebuchte Ebene fuer alle Aufwandskennzahlen; $wi bleibt vollstaendig, weil die
    # fachliche Breite (ProjectCount) ueber alle Vorgangsarten zaehlen muss - dort entsteht
    # keine Doppelzaehlung, und eine User Story im Projekt X belegt die Einarbeitung genauso.
    $wiB  = Select-BookedItems -Items $wi
    # Erledigt heisst: im Zeitraum abgeschlossen. Die Abfrage laeuft ueber das Aenderungsdatum - eine
    # vor Jahren geschlossene Aufgabe, die jemand nachtraeglich verschoben hat, zaehlte sonst mit.
    $erledigtAlle = @($wiB | Where-Object { $DoneStates -contains $_.State })
    $done = @($erledigtAlle | Where-Object { $_.DoneDate -and $_.DoneDate -ge $PeriodFrom })
    $open = @($wiB | Where-Object { $DoneStates -notcontains $_.State -and $script:RemovedStates -notcontains $_.State })
    # Schaetzgenauigkeit nur ueber ABGESCHLOSSENE Aufgaben mit Plan UND Ist. Eine offene Aufgabe hat
    # ihre Stunden noch nicht voll gebucht, eine ungebuchte gar keine - beide druecken Ist/Plan nach
    # unten, ohne dass jemand schneller war als geschaetzt.
    $est  = @($done | Where-Object { $_.Original -gt 0 -and $_.Completed -gt 0 })
    $planned = [double](($est | Measure-Object Original -Sum).Sum)
    $actual  = [double](($est | Measure-Object Completed -Sum).Sum)
    # Ohne Grundlage $null (im Vergleich ein Strich): Eine 0 laese sich als katastrophale Genauigkeit
    $acc = if ($planned -gt 0) { 100 * $actual / $planned } else { $null }
    # Genauigkeit nach Aufgabengroesse: Laufen grosse Aufgaben staerker ueber, lohnt es, sie zu teilen.
    $quote = { param($liste) $p = [double](($liste | Measure-Object Original -Sum).Sum); if ($p -gt 0) { 100 * [double](($liste | Measure-Object Completed -Sum).Sum) / $p } }
    $klein = @($est | Where-Object { $_.Original -le $script:LargeTaskHours })
    $gross = @($est | Where-Object { $_.Original -gt $script:LargeTaskHours })
    # Durchlaufzeit von der Anlage bis zum Abschluss - zeigt, wie ein Team Aufgaben nutzt
    $durchlauf = @($done | Where-Object { $_.Created -and $_.Closed } | ForEach-Object { [math]::Max(0, ($_.Closed - $_.Created).TotalDays) })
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
    $ttPct = if (($onTime + $late) -gt 0) { 100 * $onTime / ($onTime + $late) } else { $null }
    $projCount = @($wi | Where-Object { $_.Project } | Select-Object -ExpandProperty Project -Unique).Count

    # Wofuer die Zeit verwendet wurde: gebuchte Stunden und Planvolumen je Aktivitaetsgruppe
    $aktStunden = [ordered]@{}; $aktPlan = [ordered]@{}
    foreach ($g in Get-ActivityGroupNames) { $aktStunden[$g] = 0.0; $aktPlan[$g] = 0.0 }
    foreach ($it in $done) {
        $g = Get-ActivityGroup $it.Activity
        $aktStunden[$g] += [double]$it.Completed
        if ($it.Original -gt 0) { $aktPlan[$g] += [double]$it.Original }
    }

    # Datenpflege: Wie viele erledigte Aufgaben tragen Buchung, Schaetzung und Aktivitaet?
    $mitBuchung    = @($done | Where-Object { $_.Completed -gt 0 }).Count
    $mitSchaetzung = @($done | Where-Object { $_.Original -gt 0 }).Count
    $mitAktivitaet = @($done | Where-Object { -not [string]::IsNullOrWhiteSpace($_.Activity) }).Count
    $gebucht       = [double](($done | Measure-Object Completed -Sum).Sum)

    # Alter der offenen Aufgaben seit ihrer Anlage
    $jetzt = Get-Date
    $alter = @($open | Where-Object { $_.Created } | ForEach-Object { [math]::Max(0, ($jetzt - $_.Created).TotalDays) })
    $altOffen = @($alter | Where-Object { $_ -gt $script:OpenAgeDays }).Count

    # Wiedereroeffnet - nur mit Revisionshistorie bekannt, sonst $null (Tabelle zeigt dann nichts)
    $wiederOffen = if ($null -ne $Reopened) { @($done | Where-Object { $Reopened.ContainsKey([int]$_.Id) }).Count } else { $null }

    # Monatsreihen in einem Durchlauf statt je Monat ueber alle Vorgaenge
    $n = @($MonthList).Count
    $pos = @{}; $k = 0
    foreach ($mk in @($MonthList.Key)) { $pos[$mk] = $k; $k++ }
    $pbm  = New-Object double[] $n; $abm = New-Object double[] $n; $cbm = New-Object double[] $n
    $csbm = New-Object double[] $n; $dpbm = New-Object double[] $n; $bbm = New-Object double[] $n
    $gbm  = New-Object double[] $n; $ebm = New-Object double[] $n
    foreach ($it in $done) {
        $mk = $it.DoneDate.ToString('yyyy-MM')
        if (-not $pos.ContainsKey($mk)) { continue }
        $i = $pos[$mk]
        $cbm[$i] += 1
        $bbm[$i] += [double]$it.Completed
        if ($it.Completed -gt 0) { $gbm[$i] += 1 }
        if ((Get-ActivityGroup $it.Activity) -eq $script:ActivityDev) { $ebm[$i] += [double]$it.Completed }
        if ($it.Original -gt 0) {
            $dpbm[$i] += [double]$it.Original
            if ($it.Completed -gt 0) { $pbm[$i] += [double]$it.Original; $abm[$i] += [double]$it.Completed }
        }
    }
    foreach ($c in $csListe) {
        $mk = $c.Date.ToString('yyyy-MM')
        if ($pos.ContainsKey($mk)) { $csbm[$pos[$mk]] += 1 }
    }
    $csTotal = $csListe.Count
    $filesTotal = [double](($csListe | Where-Object { $_.Files } | Measure-Object Files -Sum).Sum)
    $withFiles = @($csListe | Where-Object { $_.Files }).Count
    $avgFiles = if ($withFiles -gt 0) { $filesTotal / $withFiles } else { 0 }
    $activeMonths = @($csbm | Where-Object { $_ -gt 0 }).Count
    $csPerMonth = if ($activeMonths -gt 0) { $csTotal / $activeMonths } else { 0 }

    return [pscustomobject]@{
        Name = $Name; WorkItems = $wi; BookedItems = $wiB; DoneItems = $done; Changesets = $csListe
        DoneCount = $done.Count; OpenCount = $open.Count; DoneBeforePeriod = $erledigtAlle.Count - $done.Count
        TotalCount = $wi.Count; BookedCount = $wiB.Count
        Planned = $planned; Actual = $actual; Accuracy = $acc; BudgetPct = $budgetPct; EstCount = $est.Count
        AccSmall = (& $quote $klein); AccLarge = (& $quote $gross); EstSmallCount = $klein.Count; EstLargeCount = $gross.Count
        CycleMedian = (Get-MedianValue $durchlauf); CycleCount = $durchlauf.Count
        DonePlanned = $donePlanned; BookedHours = $gebucht
        ActivityHours = $aktStunden; ActivityPlanned = $aktPlan
        DoneWithBooking = $mitBuchung; DoneWithEstimate = $mitSchaetzung; DoneWithActivity = $mitAktivitaet
        OpenAgeMedian = (Get-MedianValue $alter); OpenWithAge = $alter.Count; OpenOld = $altOffen
        ReopenedCount = $wiederOffen
        Solo = $solo
        OnTime = $onTime; Late = $late; TermintreuePct = $ttPct
        ProjectCount = $projCount
        CsTotal = $csTotal; FilesTotal = $filesTotal; AvgFiles = $avgFiles; CsPerMonth = $csPerMonth
        PlannedByMonth = $pbm; ActualByMonth = $abm; CountByMonth = $cbm; CsByMonth = $csbm
        DonePlannedByMonth = $dpbm; BookedByMonth = $bbm; BookedCountByMonth = $gbm; DevHoursByMonth = $ebm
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
    param([string]$Name, $MemberData, $MonthList, $DoneStates, [double]$FteHours = 40, [switch]$WithMemberMetrics,
          [datetime]$PeriodFrom = [datetime]::MinValue, [hashtable]$Reopened)
    $wi = New-Object System.Collections.Generic.List[object]
    $cs = New-Object System.Collections.Generic.List[object]
    $seenWi = @{}; $seenCs = @{}
    foreach ($md in @($MemberData)) {
        foreach ($x in @($md.WorkItems))  { if ($x -and -not $seenWi.ContainsKey([int]$x.Id)) { $seenWi[[int]$x.Id] = $true; $wi.Add($x) } }
        foreach ($c in @($md.Changesets)) { if ($c -and -not $seenCs.ContainsKey([int]$c.Id)) { $seenCs[[int]$c.Id] = $true; $cs.Add($c) } }
    }
    $m = Get-DevMetrics -Name $Name -WorkItems $wi.ToArray() -Changesets $cs.ToArray() -MonthList $MonthList -DoneStates $DoneStates -PeriodFrom $PeriodFrom -Reopened $Reopened
    $hours = [double]((@($MemberData) | ForEach-Object { [double]$_.Hours } | Measure-Object -Sum).Sum)
    $count = @($MemberData).Count
    $fte = if ($FteHours -gt 0) { $hours / $FteHours } else { 0 }
    $members = @(foreach ($md in @($MemberData)) {
        $mm = $null
        if ($WithMemberMetrics) {
            $mm = Get-DevMetrics -Name $md.Name -WorkItems @($md.WorkItems) -Changesets @($md.Changesets) -MonthList $MonthList -DoneStates $DoneStates -PeriodFrom $PeriodFrom -Reopened $Reopened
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
            "<tr><td>$(Esc $_.Name)</td>$(& $rolleZelle $_)<td class='num'>$(fmt $_.Hours 0)</td><td class='num'>$($mm.DoneCount)</td><td class='num'>$(fmt $mm.Planned 0) h</td><td class='num'>$(if ($null -ne $mm.Accuracy) { "$(fmt $mm.Accuracy 0) %" } else { '&ndash;' })</td></tr>"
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

function Get-CountedItemsNote {
    <#  Wie viele Vorgaenge in die Aufwandskennzahlen eingehen - und welche in der Liste stehen, aber nicht zaehlen.  #>
    param($Metrics)
    $txt = "In die Aufwandskennzahlen gehen davon <b>$($Metrics.DoneCount + $Metrics.OpenCount)</b> ein (im Zeitraum erledigt oder offen)"
    if ($Metrics.DoneBeforePeriod -gt 0) {
        $txt += "; $($Metrics.DoneBeforePeriod) vor dem Zeitraum geschlossene stehen in der Liste, z&auml;hlen aber nicht"
    }
    return $txt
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
    $genauTxt = if ($null -ne $m.Accuracy) {
        "Gesamt: <b>$(fmt $m.Planned 1) h</b> geplant, <b>$(fmt $m.Actual 1) h</b> tats&#228;chlich &rarr; Genauigkeit <b>$(fmt $m.Accuracy 0) %</b>. <b>$(fmt $m.BudgetPct 0) %</b> der Aufgaben lagen im Rahmen der Sch&#228;tzung (&plusmn;10 %)."
    } else { "Keine erledigte Aufgabe hat Sch&#228;tzung und gebuchte Zeit &ndash; eine Genauigkeit l&#228;sst sich nicht bestimmen." }
    return @"
  <section class="card">
    <h2>Geplant vs. tats&#228;chlich &ndash; $(Esc $m.Name)</h2>
    <p class="desc">Gesch&#228;tzter Aufwand (OriginalEstimate) gegen&#252;ber tats&#228;chlich erfasster Arbeitszeit (CompletedWork), pro Monat.
      $genauTxt</p>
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
    $(Get-CountedItemsNote $m) &#8211; $(Get-TypeScopeNote)</p>
    <div class="scroll">
      <table>
        <thead><tr><th>ID</th><th>Projekt</th><th>Typ</th><th>Titel</th><th>Status</th><th class="num">Plan (h)</th><th class="num">Ist (h)</th><th>Abgeschlossen</th></tr></thead>
        <tbody>$allRows</tbody>
      </table>
    </div>
  </section>
"@
}

function Build-PointsSection {
    <#
      Abschnitt aus Gruppen mit Titel und Punkten - fuer Erkenntnisse und Grenzen einer Auswertung. Die Inhalte
      kommen vom Aufrufer, weil sie an den Daten eines Laufs haengen (Quoten, Teamnamen) und nicht ins
      Werkzeug gehoeren. Je Gruppe Titel/Punkte (oder Title/Items), optional Text davor und eine Tabelle
      (Tabelle.Spalten, Tabelle.Zeilen); ein reiner Text wird als Kernaussage vor die Gruppen gesetzt.
    #>
    param([string]$Title, [string]$Description, [object[]]$Groups)
    $eintraege = @($Groups | Where-Object { $_ })
    if ($eintraege.Count -eq 0) { return '' }
    $kern = ($eintraege | Where-Object { $_ -is [string] } | ForEach-Object { "<p class='kern'>$(Esc $_)</p>" }) -join "`n"
    $gruppen = @($eintraege | Where-Object { $_ -isnot [string] } | ForEach-Object {
        $titel  = if ($_.Titel) { [string]$_.Titel } else { [string]$_.Title }
        $punkte = if ($_.Punkte) { @($_.Punkte) } else { @($_.Items) }
        $li = ($punkte | Where-Object { $_ } | ForEach-Object { "<li>$(Esc ([string]$_))</li>" }) -join ''
        $liste = if ($li) { "<ul>$li</ul>" } else { '' }
        $text = if ($_.Text) { "<p class='gruppentext'>$(Esc ([string]$_.Text))</p>" } else { '' }
        $tabelle = if ($_.Tabelle) { ConvertTo-PointsTable $_.Tabelle } else { '' }
        [pscustomobject]@{ Html = "<div><h3>$(Esc $titel)</h3>$text$tabelle$liste</div>"; MitTabelle = [bool]$tabelle }
    })
    # Gruppen mit Tabelle in einem eigenen Raster oben: Im gemeinsamen Raster erzwaenge eine Gruppe ueber die
    # volle Breite so viele Spalten, dass die Listen daneben schmal wuerden und die halbe Breite leer bliebe.
    $mitTabelle = ($gruppen | Where-Object { $_.MitTabelle } | ForEach-Object { $_.Html }) -join "`n"
    $ohneTabelle = ($gruppen | Where-Object { -not $_.MitTabelle } | ForEach-Object { $_.Html }) -join "`n"
    $tabellenRaster = if ($mitTabelle) { "<div class='punkte tabellen'>$mitTabelle</div>" } else { '' }
    return @"
  <section class="card">
    <h2>$Title</h2>
    <p class="desc">$Description</p>
    $kern
    $tabellenRaster
    <div class="punkte">
$ohneTabelle
    </div>
  </section>
"@
}

function ConvertTo-PointsTable {
    <#  Tabelle einer Punkte-Gruppe: Spalten = Kopfzeile, Zeilen = Listen von Zellen; ab der zweiten Spalte rechtsbuendig.  #>
    param($Tabelle)
    $i = 0
    $kopf = (@($Tabelle.Spalten) | ForEach-Object { $cls = if ($i++ -gt 0) { " class='num'" } else { '' }; "<th$cls>$(Esc ([string]$_))</th>" }) -join ''
    $zeilen = (@($Tabelle.Zeilen) | ForEach-Object {
        $j = 0
        '<tr>' + ((@($_) | ForEach-Object { $cls = if ($j++ -gt 0) { " class='num'" } else { '' }; "<td$cls>$(Esc ([string]$_))</td>" }) -join '') + '</tr>'
    }) -join ''
    return "<table class='mini'><thead><tr>$kopf</tr></thead><tbody>$zeilen</tbody></table>"
}

function Build-FindingsSection {
    param([object[]]$Groups)
    return Build-PointsSection -Title 'Erkenntnisse aus den Daten' -Groups $Groups `
        -Description 'Deutung der Tabelle oben und der Diagramme unten. Die Ursachen sind Hypothesen, die mit den Teams zu pr&uuml;fen sind &ndash; keine Bewertung einzelner Personen.'
}

function Build-LimitationsSection {
    param([object[]]$Groups)
    return Build-PointsSection -Title 'Grenzen der Auswertung' -Groups $Groups `
        -Description 'Diese Punkte stellen einzelne Ergebnisse in Frage und geh&#246;ren zu jeder Lesart der Zahlen oben.'
}

function Build-CompareBody {
    param($Devs, $MonthList, $FteHours = 40, [string]$AfterTable = '', [double]$WorkDaysPerYear = 223, [string[]]$GitProjects = @())
    $cmp = @($Devs)
    # Teams erkennt man an MemberCount (siehe New-TeamMetrics); alles andere ist eine Person.
    $teamModus = @($cmp | Where-Object { $null -ne $_.PSObject.Properties['MemberCount'] }).Count -eq $cmp.Count
    $einheit = if ($teamModus) { 'Teams' } else { 'Entwickler' }
    # Normierungsfaktor je Spalte: Output-Kennzahlen werden auf eine Vollzeitstelle umgerechnet.
    # Bei einer Person gleicht das Teilzeit aus, bei einem Team die Teamgroesse - ein Team mit
    # fuenf Leuten liefert zwangslaeufig mehr als eines mit zwei.
    $faktor = @($cmp | ForEach-Object { if ($_.Hours -gt 0) { $FteHours / $_.Hours } else { 1 } })
    # Monate des Zeitraums - fuer die Arbeitszeit (Get-CapacityHours), Grundlage der Abdeckung
    $monate = @($MonthList).Count
    $mitSprints = @($cmp | Where-Object { $_.SprintStats -or $_.SprintShare -or $_.SprintForeign }).Count -gt 0

    # Zeilen der Vergleichstabelle, in Gruppen. Je Zeile:
    #   sel       = Wert aus einem Entwickler- oder Team-Objekt; $null = nicht erhoben (Zelle zeigt "-")
    #   norm      = auf eine Vollzeitstelle umrechnen
    #   better    = welcher Wert gruen markiert wird (high | low | acc | none)
    #   warnBelow = Schwelle, unter der die Zelle gelb wird: duenne Datengrundlage
    #   sub       = Zusatzzeile in der Zelle
    #   nurWennErhoben / nurWennDa = Zeile ausblenden, wenn ueberall 0 bzw. nirgends ein Wert steht
    $von = { param($teil, $ganz) "$(fmt $teil 0) von $(fmt $ganz 0)" }
    $zeilen = New-Object System.Collections.Generic.List[object]
    $zeilen.Add(@{ group = 'Kapazit&#228;t und Abdeckung' })
    if ($teamModus) {
        $zeilen.Add(@{ label = 'Personen';                 sel = { param($m) $m.MemberCount }; t = 'int'; better = 'none' })
        $zeilen.Add(@{ label = 'Vollzeit&#228;quivalente'; sel = { param($m) $m.Fte };         t = 'dec'; better = 'none' })
    }
    $zeilen.Add(@{ label = 'Abdeckung der Arbeitszeit'; t = 'pct'; better = 'none'; warnBelow = $script:CoverageWarnPct
        sel = { param($m) Get-Pct $m.BookedHours (Get-CapacityHours $m.Hours $monate $WorkDaysPerYear) }
        sub = { param($m) "$(& $von $m.BookedHours (Get-CapacityHours $m.Hours $monate $WorkDaysPerYear)) h" } })

    $zeilen.Add(@{ group = 'Leistung' })
    $zeilen.Add(@{ label = 'Aufgaben erledigt';       sel = { param($m) $m.DoneCount };   t = 'int'; norm = $true; better = 'high' })
    $zeilen.Add(@{ label = 'Geliefertes Planvolumen'; sel = { param($m) $m.DonePlanned }; t = 'h';   norm = $true; better = 'high' })
    # Planvolumen nach Art der Arbeit (Aktivitaet der Aufgabe) - beschreibend, deshalb ohne Gruen
    foreach ($g in Get-ActivityGroupNames) {
        $zeilen.Add(@{ label = "davon $g"; indent = $true; grp = $g; t = 'h'; norm = $true; better = 'none'; nurWennErhoben = $true
            sel = { param($m, $row) if ($m.ActivityPlanned) { $m.ActivityPlanned[$row.grp] } }
            sub = { param($m, $row, $roh) $p = Get-Pct $roh $m.DonePlanned; if ($null -ne $p) { "absolut $(fmt $roh 0) &middot; $(fmt $p 0) %" } } })
    }
    # Lieferung unabhaengig von gebuchten Stunden - an User Storys und Fehlern wird oft ohne Unteraufgaben gearbeitet
    $zeilen.Add(@{ label = 'Umgesetzte User Storys und Fehler'; t = 'int'; norm = $true; better = 'high'; nurWennDa = $true
        sel = { param($m) if ($m.Delivery) { $m.Delivery.Delivered } }
        sub = { param($m, $row, $roh) "absolut $(fmt $roh 0)" + $(if ($m.Delivery.DeliveredTypes) { " &middot; $($m.Delivery.DeliveredTypes)" } else { '' }) } })
    $zeilen.Add(@{ label = 'QS-Abnahmen'; t = 'int'; better = 'none'; nurWennErhoben = $true
        sel = { param($m) if ($m.Delivery) { $m.Delivery.QaAcceptances } }
        sub = { param($m) if ($m.Delivery.QaAcceptances -gt 0) { "davon f&uuml;r andere Teams $($m.Delivery.QaForOthers)" } } })
    $zeilen.Add(@{ label = 'Changesets';            sel = { param($m) $m.CsTotal };      t = 'int'; norm = $true; better = 'high' })
    $zeilen.Add(@{ label = 'Git-Commits';           sel = { param($m) $m.GitCommits };   t = 'int'; norm = $true; better = 'high'; nurWennDa = $true })
    $zeilen.Add(@{ label = 'Ge&#228;nderte Dateien'; sel = { param($m) $m.FilesTotal };  t = 'int'; norm = $true; better = 'high'; nurWennErhoben = $true })
    $zeilen.Add(@{ label = 'Projekte/Kunden';       sel = { param($m) $m.ProjectCount }; t = 'int'; better = 'none' })

    $zeilen.Add(@{ group = 'Sch&#228;tzung und Termine' })
    $zeilen.Add(@{ label = 'Geplant';          sel = { param($m) $m.Planned }; t = 'h'; better = 'none' })
    $zeilen.Add(@{ label = 'Tats&#228;chlich'; sel = { param($m) $m.Actual };  t = 'h'; better = 'none' })
    $zeilen.Add(@{ label = 'Sch&#228;tzgenauigkeit'; sel = { param($m) $m.Accuracy }; t = 'pct'; better = 'acc'
        sub = { param($m) "$($m.EstCount) Aufgaben" } })
    # Genauigkeit nach Aufgabengroesse - laufen grosse Aufgaben staerker ueber, lohnt es, sie zu teilen
    $zeilen.Add(@{ label = "Aufgaben bis $($script:LargeTaskHours) h"; indent = $true; t = 'pct'; better = 'none'; nurWennDa = $true
        sel = { param($m) $m.AccSmall }; sub = { param($m) "$($m.EstSmallCount) Aufgaben" } })
    $zeilen.Add(@{ label = "Aufgaben &uuml;ber $($script:LargeTaskHours) h"; indent = $true; t = 'pct'; better = 'none'; nurWennDa = $true
        sel = { param($m) $m.AccLarge }; sub = { param($m) "$($m.EstLargeCount) Aufgaben" } })
    $zeilen.Add(@{ label = 'Termintreue'; sel = { param($m) $m.TermintreuePct }; t = 'pct'; better = 'high' })
    $zeilen.Add(@{ label = 'Durchlaufzeit (Median)'; t = 'd'; better = 'none'; nurWennDa = $true
        sel = { param($m) if ($m.CycleCount -gt 0) { $m.CycleMedian } } })

    if ($mitSprints) {
        $zeilen.Add(@{ group = 'Sprints' })
        $zeilen.Add(@{ label = 'Sprint-Verl&#228;sslichkeit'; t = 'pct'; better = 'high'; nurWennDa = $true
            sel = { param($m) if ($m.SprintStats) { $m.SprintStats.Reliability } }
            sub = { param($m) "$(& $von $m.SprintStats.Completed $m.SprintStats.Committed) &middot; $($m.SprintStats.Count) Sprints" } })
        $zeilen.Add(@{ label = 'Im Sprint nachgeschoben'; t = 'pct'; better = 'none'; nurWennDa = $true
            sel = { param($m) if ($m.SprintStats) { $m.SprintStats.AddedPct } }
            sub = { param($m) "$(& $von $m.SprintStats.Added $m.SprintStats.AtEnd) Aufgaben" } })
        $zeilen.Add(@{ label = 'Arbeit in eigenen Sprints'; t = 'pct'; better = 'none'; nurWennDa = $true
            sel = { param($m) if ($m.SprintShare) { $m.SprintShare.OwnPct } }
            sub = { param($m) "andere&nbsp;Teams&nbsp;$(fmt ([double]$m.SprintShare.OtherPct) 0)&nbsp;% &middot; sonst&nbsp;$(fmt ([double]$m.SprintShare.OutsidePct) 0)&nbsp;%" } })
        $zeilen.Add(@{ label = 'Sprintarbeit Nicht-Gez&#228;hlter'; t = 'pct'; better = 'none'; nurWennDa = $true
            sel = { param($m) if ($m.SprintForeign) { $m.SprintForeign.ForeignPct } }
            sub = { param($m) "$(& $von $m.SprintForeign.ForeignHours $m.SprintForeign.TreeHours) h" } })
    }

    $zeilen.Add(@{ group = 'Qualit&#228;t und Bestand' })
    $zeilen.Add(@{ label = 'Wiederer&#246;ffnete Aufgaben'; t = 'pct'; better = 'none'; nurWennDa = $true
        sel = { param($m) if ($null -ne $m.ReopenedCount) { Get-Pct $m.ReopenedCount $m.DoneCount } }
        sub = { param($m) & $von $m.ReopenedCount $m.DoneCount } })
    $zeilen.Add(@{ label = 'Offene Aufgaben'; sel = { param($m) $m.OpenCount }; t = 'int'; norm = $true; better = 'none' })
    $zeilen.Add(@{ label = 'Medianalter'; indent = $true; t = 'd'; better = 'none'; nurWennDa = $true
        sel = { param($m) if ($m.OpenWithAge -gt 0) { $m.OpenAgeMedian } } })
    $zeilen.Add(@{ label = "l&#228;nger als $($script:OpenAgeDays) Tage offen"; indent = $true; t = 'pct'; better = 'none'; nurWennDa = $true
        sel = { param($m) Get-Pct $m.OpenOld $m.OpenWithAge }
        sub = { param($m) & $von $m.OpenOld $m.OpenWithAge } })

    $zeilen.Add(@{ group = 'Datenpflege der erledigten Aufgaben' })
    $zeilen.Add(@{ label = 'mit gebuchter Zeit'; t = 'pct'; better = 'none'; warnBelow = $script:DataQualityWarnPct
        sel = { param($m) Get-Pct $m.DoneWithBooking $m.DoneCount };  sub = { param($m) & $von $m.DoneWithBooking $m.DoneCount } })
    $zeilen.Add(@{ label = 'mit Sch&#228;tzung'; t = 'pct'; better = 'none'; warnBelow = $script:DataQualityWarnPct
        sel = { param($m) Get-Pct $m.DoneWithEstimate $m.DoneCount }; sub = { param($m) & $von $m.DoneWithEstimate $m.DoneCount } })
    $zeilen.Add(@{ label = 'mit Aktivit&#228;t'; t = 'pct'; better = 'none'; warnBelow = $script:DataQualityWarnPct
        sel = { param($m) Get-Pct $m.DoneWithActivity $m.DoneCount }; sub = { param($m) & $von $m.DoneWithActivity $m.DoneCount } })
    # ToArray statt @(): @() ueber eine List[object] mit Hashtables wirft in PS 5.1 "Argumenttypen stimmen nicht ueberein".
    $rowsDef = $zeilen.ToArray()

    # Nur mit -WithHandovers vorhanden: dieselbe Kennzahl ohne uebernommene Aufgaben.
    # Eingefuegt direkt hinter der Schaetzgenauigkeit - Position ueber das Label gesucht,
    # damit eine weitere Zeile weiter oben den Einschub nicht verschiebt.
    $alleSolo = @($cmp | Where-Object { $_.Solo }).Count -eq $cmp.Count
    if ($alleSolo) {
        $pos = 0
        for ($i = 0; $i -lt $rowsDef.Count; $i++) { if ($rowsDef[$i].label -eq 'Sch&#228;tzgenauigkeit') { $pos = $i } }
        $soloLabel   = if ($teamModus) { 'davon nur im Team bearbeitet' } else { 'davon allein bearbeitet' }
        $fremdLabel  = if ($teamModus) { 'Stunden teamfremder Personen' } else { 'Fremde Stunden in den Ist-Werten' }
        # PowerShell-Bereiche zaehlen rueckwaerts, wenn Start > Ende (10..9 = 10, 9) - darum absichern.
        $danach = if ($pos -lt $rowsDef.Count - 1) { @($rowsDef[($pos + 1)..($rowsDef.Count - 1)]) } else { @() }
        $rowsDef = @($rowsDef[0..$pos]) + @(
            @{ label = $soloLabel;  indent = $true; sel = { param($m) $m.Solo.Accuracy }; t = 'pct'; better = 'acc' },
            @{ label = $fremdLabel; sel = { param($m) $m.Solo.ForeignHours }; t = 'h';   better = 'none' }
        ) + $danach
    }

    # Zeilen ausblenden, deren Werte nicht erhoben wurden: ueberall 0 (Dateien ohne -IncludeChangesetFiles,
    # eine Aktivitaet, die niemand nutzt) oder nirgends ein Wert (Sprints ohne Historie). Eine Zeile voller
    # Nullen liest sich als "niemand hat etwas getan".
    $sichtbar = New-Object System.Collections.Generic.List[object]
    foreach ($row in $rowsDef) {
        if (-not $row.group) {
            $werte = @($cmp | ForEach-Object { & $row.sel $_ $row } | Where-Object { $null -ne $_ })
            if ($row.nurWennDa -and $werte.Count -eq 0) { continue }
            if ($row.nurWennErhoben -and @($werte | Where-Object { [double]$_ -ne 0 }).Count -eq 0) { continue }
        }
        $sichtbar.Add($row)
    }
    # Gruppenkoepfe ohne sichtbare Zeile darunter entfallen
    $rowsDef = @(for ($i = 0; $i -lt $sichtbar.Count; $i++) {
        if ($sichtbar[$i].group -and ($i -eq $sichtbar.Count - 1 -or $sichtbar[$i + 1].group)) { continue }
        $sichtbar[$i]
    })

    $spalten = $cmp.Count
    $tableRows = ($rowsDef | ForEach-Object {
        $row = $_
        if ($row.group) { return "<tr class='grp'><td colspan='$($spalten + 1)'>$($row.group)</td></tr>" }
        $roh  = New-Object object[] $spalten
        $wert = New-Object object[] $spalten
        for ($i = 0; $i -lt $spalten; $i++) {
            $v = & $row.sel $cmp[$i] $row
            if ($null -eq $v) { continue }
            $roh[$i]  = [double]$v
            $wert[$i] = if ($row.norm) { [double]$v * $faktor[$i] } else { [double]$v }
        }
        # Bestwert unter den vorhandenen Werten; bei Gleichstand wird keiner hervorgehoben.
        $da = @($wert | Where-Object { $null -ne $_ })
        $best = $null
        if ($da.Count -gt 1) {
            if ($row.better -eq 'high')    { $best = ($da | Measure-Object -Maximum).Maximum }
            elseif ($row.better -eq 'low') { $best = ($da | Measure-Object -Minimum).Minimum }
            elseif ($row.better -eq 'acc') {
                $abst = @($da | ForEach-Object { [math]::Abs($_ - 100) })
                $best = $da[[array]::IndexOf($abst, ($abst | Measure-Object -Minimum).Minimum)]
            }
            if ($null -ne $best -and @($da | Where-Object { $_ -eq $best }).Count -ne 1) { $best = $null }
        }
        # Eingerueckte Unterzeilen erben die Einheit ihrer Hauptzeile - "(je Vollzeit)" steht nur dort.
        $lblExtra = if ($row.norm -and -not $row.indent) { " <span class='sub' style='display:inline'>(je Vollzeit)</span>" } else { '' }
        $lblKlasse = if ($row.indent) { " class='ind'" } else { '' }
        $zellen = @(for ($i = 0; $i -lt $spalten; $i++) {
            if ($null -eq $wert[$i]) { "<td class='num na'>&ndash;</td>"; continue }
            $cls = if ($null -ne $best -and $wert[$i] -eq $best) { 'win' }
                   elseif ($row.warnBelow -and $wert[$i] -lt $row.warnBelow) { 'warn' }
                   else { '' }
            $subTxt = if ($row.sub) { & $row.sub $cmp[$i] $row $roh[$i] } elseif ($row.norm) { "absolut $(fmt $roh[$i] 0)" } else { '' }
            $sub = if ($subTxt) { "<div class='sub'>$subTxt</div>" } else { '' }
            "<td class='num $cls'>$(Format-Metric $wert[$i] $row.t)$sub</td>"
        }) -join ''
        "<tr><td$lblKlasse>$($row.label)$lblExtra</td>$zellen</tr>"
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
    # Alle gebuchten Stunden erledigter Aufgaben, auch ungeschaetzte - das ist die erfasste Arbeitszeit.
    $chartHours = New-MultiLineChart -Labels $MonthList.Label -Series (& $reihe 'BookedByMonth' $false) -Unit 'h'

    # Aktivitaetsprofil: Anteil der gebuchten Stunden je Aktivitaet, ein Balken je Spalte. Nur Aktivitaeten,
    # die irgendwo vorkommen - ein leeres Segment in der Legende verwirrt.
    $segNamen = @(Get-ActivityGroupNames | Where-Object {
        $g = $_
        @($cmp | Where-Object { $_.ActivityHours -and $_.ActivityHours[$g] -gt 0 }).Count -gt 0
    })
    $segmente = @($segNamen | ForEach-Object { @{ Name = $_; Color = $script:ActivityColors[$_]; Dark = ($_ -ne $script:ActivityNone) } })
    $aktWerte = @($cmp | ForEach-Object { $m = $_; ,@($segNamen | ForEach-Object { [double]$m.ActivityHours[$_] }) })
    $chartAkt = New-StackedBarChart -Rows @($cmp | ForEach-Object { Esc $_.Name }) -Segments $segmente -Values $aktWerte -Unit 'h'

    # Verlauf je Quartal: dieselben Kennzahlen statt als Jahreswert. Werte je Monat, damit angebrochene
    # Quartale vergleichbar bleiben; ohne Grundlage (kein geschaetzter Abschluss, kein Sprint) $null.
    $quartale = @(Get-QuarterList -MonthList $MonthList)
    $qLabels  = @($quartale | ForEach-Object { $_.Label })
    $qSumme   = { param($arr, $q) $s = 0.0; foreach ($i in $q.Indizes) { $s += [double]$arr[$i] }; $s }
    $qReihe   = {
        param([scriptblock]$Wert)
        @(for ($j = 0; $j -lt $cmp.Count; $j++) {
            $vals = New-Object object[] $quartale.Count
            for ($k = 0; $k -lt $quartale.Count; $k++) { $vals[$k] = & $Wert $cmp[$j] $j $quartale[$k] }
            @{ Name = (Esc $cmp[$j].Name); Color = (Get-DevColor $j); Values = $vals }
        })
    }
    $qB = 520; $qH = 250
    $chartQPlan = New-MultiLineChart -Labels $qLabels -Unit 'h' -Width $qB -Height $qH -Series (& $qReihe {
        param($m, $j, $q) if ($q.Monate -gt 0) { (& $qSumme $m.DonePlannedByMonth $q) * $faktor[$j] / $q.Monate } })
    $chartQAcc = New-MultiLineChart -Labels $qLabels -Unit '%' -Width $qB -Height $qH -RefLine 100 -Series (& $qReihe {
        param($m, $j, $q) $p = & $qSumme $m.PlannedByMonth $q; if ($p -gt 0) { 100 * (& $qSumme $m.ActualByMonth $q) / $p } })
    $chartQCov = New-MultiLineChart -Labels $qLabels -Unit '%' -Width $qB -Height $qH -Series (& $qReihe {
        param($m, $j, $q) $kap = Get-CapacityHours $m.Hours $q.Monate $WorkDaysPerYear; if ($kap -gt 0) { 100 * (& $qSumme $m.BookedByMonth $q) / $kap } })
    $sprintQuartal = ''
    if (@($cmp | Where-Object { $_.SprintStats }).Count -gt 0) {
        $chartQSprint = New-MultiLineChart -Labels $qLabels -Unit '%' -Width $qB -Height $qH -Series (& $qReihe {
            param($m, $j, $q)
            if (-not $m.SprintStats) { return }
            $imQuartal = @($m.SprintStats.Sprints | Where-Object { (Get-QuarterKey $_.Finish) -eq $q.Key })
            $zu = [double](($imQuartal | Measure-Object Zugesagt -Sum).Sum)
            if ($zu -gt 0) { 100 * [double](($imQuartal | Measure-Object Erledigt -Sum).Sum) / $zu } })
        $sprintQuartal = "<div><h3 class='chart-h'>Sprint-Verl&#228;sslichkeit</h3>$chartQSprint</div>"
    }
    # Verschiebt sich die Datenpflege oder die Art der Arbeit? Beides erklaert Spruenge in den Kurven oben.
    $chartQBuchung = New-MultiLineChart -Labels $qLabels -Unit '%' -Width $qB -Height $qH -Series (& $qReihe {
        param($m, $j, $q) $anzahl = & $qSumme $m.CountByMonth $q; if ($anzahl -gt 0) { 100 * (& $qSumme $m.BookedCountByMonth $q) / $anzahl } })
    $chartQEntw = New-MultiLineChart -Labels $qLabels -Unit '%' -Width $qB -Height $qH -Series (& $qReihe {
        param($m, $j, $q) $std = & $qSumme $m.BookedByMonth $q; if ($std -gt 0) { 100 * (& $qSumme $m.DevHoursByMonth $q) / $std } })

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
        "Mengen (Aufgaben, Planvolumen, Changesets, Git-Commits, Dateien, offene Aufgaben) sind <b>je Vollzeitstelle</b> angegeben: Teamsumme geteilt durch die Vollzeit&#228;quivalente des Teams ($fteTxt h = 1 VZ&#196;). Sonst h&#228;tte das gr&#246;&#223;ere Team automatisch die besseren Zahlen. Der tats&#228;chliche Teamwert steht klein als &bdquo;absolut&ldquo; darunter.
      <br>Alle Teamwerte entstehen aus <b>Teamsummen</b>, nicht aus Mittelwerten der Mitglieder: Die Genauigkeit eines Teams ist Summe-Ist durch Summe-Plan, Projekte z&#228;hlen als Vereinigungsmenge. &Uuml;bergaben innerhalb eines Teams verzerren nichts &ndash; die Stunden geh&#246;ren dem Team so oder so."
    } else {
        "Mengen (Aufgaben, Planvolumen, Changesets, Git-Commits, Dateien, offene Aufgaben) sind auf <b>$fteTxt-Std-Vollzeit hochgerechnet</b>, damit der Vergleich fair ist &ndash; der tats&#228;chliche Wert steht klein als &bdquo;absolut&ldquo; darunter."
    }
    $titel = if ($teamModus) { 'Teams im Vergleich &ndash; fair nach Kapazit&#228;t' } else { 'Kennzahlen im Vergleich &ndash; fair nach Arbeitszeit' }
    $normHinweis = if ($teamModus) { "je Vollzeitstelle ($fteTxt h)" } else { "auf $fteTxt-h-Vollzeit hochgerechnet" }

    # Lesehilfe unter der Tabelle: wie jede Zeile entsteht. Nur fuer Zeilen, die im Bericht stehen.
    $sichtbareLabels = @($rowsDef | Where-Object { $_.label } | ForEach-Object { $_.label })
    $lesehilfe = New-Object System.Collections.Generic.List[string]
    $lesehilfe.Add("<div><b>Abdeckung der Arbeitszeit</b> &ndash; gebuchte Stunden erledigter Aufgaben geteilt durch die Arbeitszeit im Zeitraum (Wochenstunden, $(fmt $WorkDaysPerYear 0) Arbeitstage im Jahr nach Urlaub und Feiertagen, Krankheit nicht abgezogen). Zeigt, wie viel der Arbeit die &uuml;brigen Kennzahlen &uuml;berhaupt sehen. Gelb unter $($script:CoverageWarnPct) %.</div>")
    $lesehilfe.Add("<div><b>Geliefertes Planvolumen</b> &ndash; Summe der Sch&auml;tzungen aller im Zeitraum erledigten Aufgaben; gewichtet nach Aufgabengr&ouml;&szlig;e statt nach St&uuml;ckzahl. <b>davon &hellip;</b> teilt es nach der Aktivit&auml;t der Aufgabe auf: Das ordnet die Arbeit ein, nicht die Person.</div>")
    $lesehilfe.Add("<div><b>Sch&auml;tzgenauigkeit</b> &ndash; Ist durch Plan &uuml;ber die erledigten Aufgaben mit Plan und Ist; 100 % = punktgenau, dar&uuml;ber mehr Aufwand als gesch&auml;tzt. <b>Geplant</b> und <b>Tats&auml;chlich</b> sind die Summen dieser Aufgaben. <b>Aufgaben bis/&uuml;ber $($script:LargeTaskHours) h</b> teilen die Genauigkeit nach Gr&ouml;&szlig;e: Laufen gro&szlig;e Aufgaben st&auml;rker &uuml;ber, lohnt es, sie zu teilen. <b>Termintreue</b> &ndash; Abschluss vor dem F&auml;lligkeitsdatum, ohne Datum innerhalb der Sch&auml;tzung plus 15 %.</div>")
    if ($sichtbareLabels -contains 'Umgesetzte User Storys und Fehler') {
        $lesehilfe.Add("<div><b>Umgesetzte User Storys und Fehler</b> &ndash; im Zeitraum geschlossen, zugeordnet der Person, die sie im Zustand &bdquo;Aktiv&ldquo; am l&auml;ngsten hatte; die QS z&auml;hlt dabei nicht, weil sie Vorg&auml;nge oft zuletzt h&auml;lt. Unabh&auml;ngig von gebuchten Stunden &ndash; z&auml;hlt auch Arbeit direkt am Vorgang ohne Unteraufgaben. Jeder Vorgang z&auml;hlt gleich, egal wie gro&szlig;. <b>QS-Abnahmen</b> &ndash; geschlossene User Storys und Fehler, an denen die QS des Teams beteiligt war; <i>f&uuml;r andere Teams</i> hei&szlig;t: umgesetzt von jemandem au&szlig;erhalb des Teams. Ohne QS-Rolle steht ein Strich.</div>")
    }
    if ($sichtbareLabels -contains 'Git-Commits') {
        $gitQuelle = if (@($GitProjects) -contains '*') { 'aller Projekte der Collection' }
                     elseif ($GitProjects) { "der Projekte " + ((@($GitProjects) | ForEach-Object { "&bdquo;$(Esc $_)&ldquo;" }) -join ', ') }
                     else { 'der ausgewerteten Projekte' }
        $lesehilfe.Add("<div><b>Git-Commits</b> &ndash; Commits in den Git-Repositories $gitQuelle &uuml;ber alle aktuellen Zweige, nach Autordatum im Zeitraum. Aus TFVC portierte Changesets z&auml;hlen nicht &ndash; sie stecken schon in den Changesets &ndash;, Merges mit Git-Standardtext auch nicht. Zugeordnet &uuml;ber den Kontonamen in der E-Mail, ersatzweise &uuml;ber den Namen. Wie Changesets ein Aktivit&auml;tsma&szlig;: Wer in kleinen Schritten committet, hat mehr; wer nach einem Squash-Merge den Zweig l&ouml;scht, beh&auml;lt einen Commit je Pull Request.</div>")
    }
    if ($sichtbareLabels -contains 'Durchlaufzeit (Median)') {
        $lesehilfe.Add("<div><b>Durchlaufzeit</b> &ndash; Median der Tage von der Anlage bis zum Abschluss erledigter Aufgaben. Sie zeigt, wie ein Team Aufgaben nutzt &ndash; kurz f&uuml;r Sprintarbeit, lang f&uuml;r Sammelaufgaben &uuml;ber Wochen &ndash;, nicht wie schnell gearbeitet wird.</div>")
    }
    if ($sichtbareLabels -contains 'Sprint-Verl&#228;sslichkeit') {
        $lesehilfe.Add("<div><b>Sprint-Verl&auml;sslichkeit</b> &ndash; Anteil der Aufgaben, die am Ende des ersten Sprinttags im Sprint lagen und am Ende des letzten erledigt waren; alle Aufgaben im Sprint, gleich wer sie bearbeitet. <b>Nachgeschoben</b> &ndash; Anteil der Aufgaben am Sprintende, die erst w&auml;hrend des Sprints dazukamen.</div>")
    }
    if ($sichtbareLabels -contains 'Arbeit in eigenen Sprints') {
        $lesehilfe.Add("<div><b>Arbeit in eigenen Sprints</b> &ndash; Anteil der gebuchten Stunden, die im Sprintbaum des eigenen Teams liegen; pr&uuml;ft die Zuordnung &uuml;ber die Personen. <i>Andere Teams</i> sind alle Teams mit bekanntem Sprintbaum, auch ausgelassene; <i>sonst</i> sind Kundenprojekte und Iterationen ohne Team. <b>Sprintarbeit Nicht-Gez&auml;hlter</b> &ndash; Anteil der Stunden in den Teamsprints, die Personen au&szlig;erhalb der gez&auml;hlten Kapazit&auml;t gebucht haben (Product Owner, Consultants, andere Teams); sie gehen nicht in die Teamwerte ein.</div>")
    }
    if ($sichtbareLabels -contains 'Wiederer&#246;ffnete Aufgaben') {
        $lesehilfe.Add("<div><b>Wiederer&ouml;ffnete Aufgaben</b> &ndash; erledigte Aufgaben, die im Zeitraum mindestens einmal aus &bdquo;erledigt&ldquo; zur&uuml;ck in Arbeit gingen. Ein Qualit&auml;tssignal mit Vorbehalt: Wer Nacharbeit als neuen Fehler anlegt, statt die Aufgabe wieder zu &ouml;ffnen, taucht hier nicht auf.</div>")
    }
    $lesehilfe.Add("<div><b>Offene Aufgaben</b> &ndash; heute offen und im Zeitraum bearbeitet; im ganzen Zeitraum unber&uuml;hrte Altbest&auml;nde bleiben au&szlig;en vor. <b>Medianalter</b> seit Anlage: Ein hoher Wert hei&szlig;t, dass Aufgaben lange offen mitlaufen &ndash; etwa in Kundenprojekten &ndash;, nicht, dass langsam gearbeitet wird.</div>")
    $lesehilfe.Add("<div><b>Datenpflege</b> &ndash; Anteil der erledigten Aufgaben mit gebuchter Zeit, mit Sch&auml;tzung und mit Aktivit&auml;t. L&uuml;cken dr&uuml;cken die Leistungswerte, ohne dass weniger gearbeitet wurde. Gelb unter $($script:DataQualityWarnPct) %.</div>")

    return @"
  <section class="card">
    <h2>$titel</h2>
    <p class="desc">
      Verglichen werden $($cmp.Count) $($einheit): $werTxt.
      $normTxt
      Quoten und Stundenwerte sind arbeitszeitunabh&#228;ngig und bleiben unver&#228;ndert.
      <b style="color:#166534">Gr&#252;n</b> = der jeweils g&#252;nstigste Wert, bei Gleichstand keiner.
      <b style="color:#92400e">Gelb</b> = d&#252;nne Datengrundlage: Die &uuml;brigen Werte dieser Spalte beruhen auf einem kleinen Teil der Arbeit.
      &ndash; = nicht erhoben.
      <br>$(Get-TypeScopeNote)
    </p>
    <div class="hscroll">
    <table class="cmp">
      <thead><tr><th>Kennzahl</th>$kopfZellen</tr></thead>
      <tbody>$tableRows</tbody>
    </table>
    </div>
    <div class="lesehilfe">
$($lesehilfe -join "`n")
    </div>
  </section>
$AfterTable

  <section class="card">
    <h2>Wof&#252;r die gebuchte Zeit verwendet wurde</h2>
    <p class="desc">Anteil der gebuchten Stunden erledigter Aufgaben je Aktivit&auml;t (Feld &bdquo;Aktivit&auml;t&ldquo; der Aufgabe).
      Das beschreibt die Art der Arbeit und wertet nicht: Wer viel Anforderungsarbeit leistet, leistet keine schlechtere Entwicklung, sondern eine andere.
      Ein gro&szlig;er grauer Anteil hei&szlig;t, dass das Feld kaum gepflegt ist &ndash; dann bleibt offen, woran gearbeitet wurde.
      Die Aufteilung des Planvolumens steht in der Tabelle unter &bdquo;davon&ldquo;.</p>
    $chartAkt
  </section>

  <section class="card">
    <h2>Verlauf je Quartal</h2>
    <p class="desc">Dieselben Kennzahlen je Quartal statt als Jahreswert: So wird sichtbar, ob sich etwas entwickelt oder ein einzelnes Quartal das Jahr pr&auml;gt.
      Planvolumen und Abdeckung sind je Monat gerechnet, damit angebrochene Quartale (*) vergleichbar bleiben; der laufende Monat fehlt, bis er vollst&auml;ndig ist.
      Die Kapazit&auml;t ist die heutige &ndash; wer erst im Laufe des Jahres dazukam, dr&uuml;ckt die fr&uuml;hen Quartale.
      Sprints z&auml;hlen im Quartal, in dem sie endeten. L&uuml;cken in einer Linie: im Quartal nicht erhoben.
      Buchungs- und Entwicklungsanteil zeigen, ob sich Datenpflege oder Art der Arbeit verschieben &ndash; beides erkl&auml;rt Spr&uuml;nge in den anderen Kurven.</p>
    <div class="grid3">
      <div><h3 class="chart-h">Geliefertes Planvolumen je Monat ($normHinweis)</h3>$chartQPlan</div>
      <div><h3 class="chart-h">Sch&auml;tzgenauigkeit (gestrichelt: 100 % = punktgenau)</h3>$chartQAcc</div>
      <div><h3 class="chart-h">Abdeckung der Arbeitszeit</h3>$chartQCov</div>
      $sprintQuartal
      <div><h3 class="chart-h">Erledigte Aufgaben mit gebuchter Zeit</h3>$chartQBuchung</div>
      <div><h3 class="chart-h">Anteil Entwicklung an den gebuchten Stunden</h3>$chartQEntw</div>
    </div>
  </section>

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
$doneStates = $script:DoneStates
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
        # Sprintbaum je Team (SprintPath, z.B. 'Teams\Enigma'); im Demo-Modus einer je Team erfunden.
        $sprintPfadVon = {
            param($t, [string]$Name)
            if ($t -isnot [string] -and $t.SprintPath) { [string]$t.SprintPath } elseif ($Demo) { "Demo\$Name" } else { '' }
        }
        # Auch ausgelassene Teams mit SprintPath: Arbeit in ihren Sprints ist Arbeit fuer ein anderes Team,
        # nicht "sonst" (Kundenprojekte, Iterationen ohne Team).
        $alleSprintPfade = @(@(for ($i = 0; $i -lt $Teams.Count; $i++) {
            $t = $Teams[$i]
            $nm = if ($t -is [string]) { $t } elseif ($t.Name) { [string]$t.Name } else { "Team $($i + 1)" }
            & $sprintPfadVon $t $nm
        }) | Where-Object { $_ })
        # Historie und Sprint-Zeitplan einmal fuer alle Teams (-WithHistory): ein Durchgang statt je Team.
        $historie = $null; $iterIndex = $null; $zeitplan = @(); $wiederOffen = $null; $lieferung = $null
        # QS-Konten aller Teams: Die QS gilt nicht als Umsetzer (sie haelt Vorgaenge oft zuletzt), ihre
        # Beteiligung zaehlt als QS-Abnahme ihres Teams.
        $qaKonten = @(foreach ($t in $Teams) {
            if ($t -is [string] -or $t.Skip) { continue }
            foreach ($mb in @($t.Members)) { if ([string]$mb.Role -match $QaRolePattern) { Get-MemberAccount $mb } }
        })
        if ($WithHistory -and -not $Demo) {
            # Einen Monat Vorlauf, damit der Stand am Beginn der ersten Sprints bekannt ist
            $historieAb  = $periodFrom.AddMonths(-1)
            $alleRevisionen = Invoke-Cached -Key "revisionen|$base|$Project|$Months|$($DeliveryTypes -join ',')|$($script:BookedTypeName)|$($script:CountAllTypes)" -Loader {
                Get-TaskRevisions -Base $base -Proj $Project -From $historieAb -ApiVer $ApiVersion -Types $DeliveryTypes }
            $historie    = if ($script:CountAllTypes) { $alleRevisionen } else { Select-RevisionsByType -Revisions $alleRevisionen -Types @($script:BookedTypeName) }
            $lieferung   = Get-DeliveryAttribution -Revisions (Select-RevisionsByType -Revisions $alleRevisionen -Types $DeliveryTypes) -From $periodFrom -QaAccounts $qaKonten
            Write-Host "     $(@($lieferung).Count) im Zeitraum erledigte Vorgaenge ($($DeliveryTypes -join ', ')) ihren Umsetzern zugeordnet." -ForegroundColor DarkGray
            $wiederOffen = Get-ReopenedIds -Revisions $historie -From $periodFrom
            $iterIndex   = Get-IterationIndex -Revisions $historie
            $projekte = @($alleSprintPfade | ForEach-Object { ($_ -split '\\')[0] } | Where-Object { $_ } | Select-Object -Unique)
            $zeitplan = @(foreach ($p in $projekte) {
                try { Invoke-Cached -Key "sprints|$base|$p" -Loader { Get-IterationSchedule -Base $base -Proj $p -ApiVer $ApiVersion } }
                catch { Write-Warning "Sprint-Zeitplan von '$p' nicht ladbar ($($_.Exception.Message))." }
            })
        }
        # Git-Commits einmal fuer alle Teams (-GitProjects); @() haelt ein leeres Ergebnis von $null auseinander.
        # Scheitert das Laden, entfaellt die Zeile - ein halbes Ergebnis saehe aus wie echte Zahlen.
        $gitCommits = $null
        if ($GitProjects -and -not $Demo) {
            try { $gitCommits = @(Invoke-Cached -Key "git|$base|$($GitProjects -join ',')|$Months" -Loader {
                    Get-GitCommits -Base $base -Projects $GitProjects -From $periodFrom -To $periodTo -ApiVer $ApiVersion }) }
            catch { Write-Warning "Git-Commits nicht ladbar ($($_.Exception.Message)) - die Zeile Git-Commits entfaellt." }
        }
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
            $sprintPfad = & $sprintPfadVon $t $tName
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
                        WorkItems  = New-DemoWorkItems  -Months $Months -Seed $seed       -IdOffset $offset -SprintPath $sprintPfad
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
                    $wi = Invoke-Cached -Key "aufgaben|$base|$Project|$as|$days" -Loader { Get-WorkItemData -Base $base -Proj $Project -Days $days -ApiVer $ApiVersion -AssignedTo $as }
                    try { $csx = Invoke-Cached -Key "changesets|$base|$tf|$Months|$IncludeChangesetFiles" -Loader {
                            Get-ChangesetData -Base $base -Author $tf -From $periodFrom -To $periodTo -ApiVer $ApiVersion -WithFiles:$IncludeChangesetFiles } }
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
                $estIds = Get-SoloCandidateIds -Items $alleWi -From $periodFrom
                $konten = @($members | ForEach-Object { $_.Account } | Where-Object { $_ })
                # Mit -WithHistory liegen die Revisionen schon vor - dann keine Anfrage je Aufgabe
                $besitz = if ($historie) {
                    Write-Host "  -> Uebergaben fuer $(@($estIds).Count) Aufgaben von '$tName' aus der geladenen Historie..." -ForegroundColor DarkGray
                    Get-ItemOwnershipFromRevisions -Revisions $historie -Ids $estIds
                } else {
                    Write-Host "  -> Revisionshistorie fuer $(@($estIds).Count) Aufgaben von '$tName'..." -ForegroundColor DarkGray
                    Get-ItemOwnership -Base $base -ApiVer $ApiVersion -Ids $estIds
                }
                Add-HandoverInfo -Items $alleWi -Ownership $besitz -TeamAccounts $konten
            }
            $teamWiederOffen = if ($Demo) { New-DemoReopened -Items @($members | ForEach-Object { $_.WorkItems }) -Seed (4242 + $teamNr) } else { $wiederOffen }
            $tm = New-TeamMetrics -Name $tName -MemberData $members -MonthList $monthList -DoneStates $doneStates -FteHours $FteHours -WithMemberMetrics:$ShowMembers -PeriodFrom $periodFrom -Reopened $teamWiederOffen
            if ($tm.DoneBeforePeriod -gt 0) {
                Write-Host "     $($tm.DoneBeforePeriod) Aufgaben vor dem Zeitraum geschlossen und nur nachtraeglich geaendert - nicht gezaehlt." -ForegroundColor DarkGray
            }
            # Wer zum Team gehoert, aber bewusst nicht zur Kapazitaet zaehlt - im Bericht offenlegen.
            $nichtGezaehlt = if ($t -isnot [string] -and $t.NotCounted) { @($t.NotCounted | ForEach-Object { [string]$_ }) } else { @() }
            $tm | Add-Member NotCounted $nichtGezaehlt -Force
            # Lieferung unabhaengig von gebuchten Stunden: umgesetzte User Storys und Fehler, QS-Abnahmen
            if ($lieferung) {
                $teamKonten = @($members | ForEach-Object { $_.Account } | Where-Object { $_ })
                $teamQs = @($members | Where-Object { [string]$_.Role -match $QaRolePattern } | ForEach-Object { $_.Account } | Where-Object { $_ })
                $tm | Add-Member Delivery (Get-DeliveryStats -Attribution $lieferung -Accounts $teamKonten -QaAccounts $teamQs) -Force
            } elseif ($Demo) {
                $qsDemo = if ($teamNr -eq 1) { 60 }
                $tm | Add-Member Delivery ([pscustomobject]@{ Delivered = 8 * $members.Count + 5 * $teamNr; DeliveredTypes = ''
                                                             QaAcceptances = $qsDemo; QaForOthers = $(if ($qsDemo) { [int]($qsDemo * 0.7) }) }) -Force
            }
            # Code-Arbeit in Git (-GitProjects), neben den TFVC-Changesets
            if ($null -ne $gitCommits) {
                $tm | Add-Member GitCommits (Get-GitCommitCount -Commits $gitCommits -Accounts @($members | ForEach-Object { $_.Account }) -Names @($members | ForEach-Object { $_.Name })) -Force
            } elseif ($Demo) {
                $tm | Add-Member GitCommits (12 * $members.Count + 9 * $teamNr) -Force
            }
            # Sprints: wo die Arbeit des Teams liegt, wie verlaesslich es plant, wie viel Sprintarbeit andere leisten
            if ($sprintPfad) {
                $tm | Add-Member SprintPath $sprintPfad -Force
                $tm | Add-Member SprintShare (Get-SprintShare -Items $tm.DoneItems -OwnPath $sprintPfad -OtherPaths $alleSprintPfade) -Force
                if ($Demo) {
                    $tm | Add-Member SprintStats (New-DemoSprintStats -Months $Months -Seed (777 + $teamNr)) -Force
                    $fremdAnteil = 0.05 + 0.04 * ($teamNr % 4)
                    $baum = $tm.SprintShare.Own / (1 - $fremdAnteil)
                    $tm | Add-Member SprintForeign ([pscustomobject]@{ TreeHours = $baum; ForeignHours = $baum - $tm.SprintShare.Own; ForeignPct = 100 * $fremdAnteil }) -Force
                } elseif ($historie) {
                    $tm | Add-Member SprintStats (Get-SprintStats -Revisions $historie -Index $iterIndex -Schedule $zeitplan -SprintPath $sprintPfad -From $periodFrom -To $periodTo -HistoryFrom $historieAb) -Force
                    if (-not $tm.SprintStats) {
                        # Ursache nennen - sonst sieht ein gescheiterter Zeitplan aus wie ein Team ohne Sprints
                        $imBaum = @($zeitplan | Where-Object { $_.Path.StartsWith($sprintPfad.TrimEnd('\') + '\', [System.StringComparison]::OrdinalIgnoreCase) })
                        $imZeitraum = @($imBaum | Where-Object { $_.Finish -ge $periodFrom.Date -and $_.Finish -lt $periodTo.Date })
                        $grund = if ($zeitplan.Count -eq 0) { 'der Sprint-Zeitplan konnte nicht geladen werden' }
                                 elseif ($imBaum.Count -eq 0) { "der Iterationsbaum kennt keinen Sprint unter '$sprintPfad' (SprintPath pruefen)" }
                                 elseif ($imZeitraum.Count -eq 0) { "unter '$sprintPfad' endete im Zeitraum kein Sprint" }
                                 else { 'die geladene Historie enthaelt keine Aufgabe aus diesen Sprints (-Project zu eng?)' }
                        Write-Warning "Keine Sprint-Verlaesslichkeit fuer '$tName': $grund."
                    }
                    $konten = @($members | ForEach-Object { $_.Account } | Where-Object { $_ })
                    $tm | Add-Member SprintForeign (Get-SprintForeignHours -Revisions $historie -Index $iterIndex -SprintPath $sprintPfad -TeamAccounts $konten -From $periodFrom) -Force
                }
            }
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
            $wiDemo = New-DemoWorkItems -Months $Months -Seed $d.S1
            $m = Get-DevMetrics -Name $d.Name -WorkItems $wiDemo -Changesets (New-DemoChangesets -Months $Months -Seed $d.S2) -MonthList $monthList -DoneStates $doneStates -PeriodFrom $periodFrom -Reopened (New-DemoReopened -Items $wiDemo -Seed $d.S1)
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
        $wiederOffen = $null; $lieferung = $null
        if ($WithHistory) {
            $alleRevisionen = Invoke-Cached -Key "revisionen|$base|$Project|$Months|$($DeliveryTypes -join ',')|$($script:BookedTypeName)|$($script:CountAllTypes)" -Loader {
                Get-TaskRevisions -Base $base -Proj $Project -From $periodFrom.AddMonths(-1) -ApiVer $ApiVersion -Types $DeliveryTypes }
            $historie    = if ($script:CountAllTypes) { $alleRevisionen } else { Select-RevisionsByType -Revisions $alleRevisionen -Types @($script:BookedTypeName) }
            $qaKonten    = @(foreach ($d in $Developers) { if ([string]$d.Role -match $QaRolePattern) { Get-MemberAccount $d } })
            $lieferung   = Get-DeliveryAttribution -Revisions (Select-RevisionsByType -Revisions $alleRevisionen -Types $DeliveryTypes) -From $periodFrom -QaAccounts $qaKonten
            $wiederOffen = Get-ReopenedIds -Revisions $historie -From $periodFrom
        }
        $gitCommits = $null
        if ($GitProjects) {
            try { $gitCommits = @(Invoke-Cached -Key "git|$base|$($GitProjects -join ',')|$Months" -Loader {
                    Get-GitCommits -Base $base -Projects $GitProjects -From $periodFrom -To $periodTo -ApiVer $ApiVersion }) }
            catch { Write-Warning "Git-Commits nicht ladbar ($($_.Exception.Message)) - die Zeile Git-Commits entfaellt." }
        }
        foreach ($d in $Developers) {
            $nm = if ($d.Name) { $d.Name } elseif ($d.AssignedTo) { $d.AssignedTo } else { $d.Tfvc }
            $as = if ($d.AssignedTo) { $d.AssignedTo } else { '@Me' }
            $tf = if ($d.Tfvc) { $d.Tfvc } else { $as }
            $hrs = Get-MemberHours $d $FteHours
            Write-Host "  Entwickler: $nm  (AssignedTo=$as, TFVC=$tf, $hrs h/Woche)" -ForegroundColor DarkGray
            $wi = Invoke-Cached -Key "aufgaben|$base|$Project|$as|$days" -Loader { Get-WorkItemData -Base $base -Proj $Project -Days $days -ApiVer $ApiVersion -AssignedTo $as }
            if ($WithHandovers) {
                $estIds = Get-SoloCandidateIds -Items $wi -From $periodFrom
                $besitz = if ($historie) {
                    Write-Host "  -> Uebergaben fuer $(@($estIds).Count) Aufgaben aus der geladenen Historie..." -ForegroundColor DarkGray
                    Get-ItemOwnershipFromRevisions -Revisions $historie -Ids $estIds
                } else {
                    Write-Host "  -> Revisionshistorie fuer $(@($estIds).Count) Aufgaben..." -ForegroundColor DarkGray
                    Get-ItemOwnership -Base $base -ApiVer $ApiVersion -Ids $estIds
                }
                Add-HandoverInfo -Items $wi -Ownership $besitz
            }
            try { $cs = Invoke-Cached -Key "changesets|$base|$tf|$Months|$IncludeChangesetFiles" -Loader {
                    Get-ChangesetData -Base $base -Author $tf -From $periodFrom -To $periodTo -ApiVer $ApiVersion -WithFiles:$IncludeChangesetFiles } }
            catch { Write-Warning "Changesets fuer $nm nicht ladbar ($($_.Exception.Message))."; $cs = @() }
            $m = Get-DevMetrics -Name $nm -WorkItems $wi -Changesets $cs -MonthList $monthList -DoneStates $doneStates -PeriodFrom $periodFrom -Reopened $wiederOffen
            $m | Add-Member Hours $hrs -Force
            if ($lieferung) {
                $eigenesQs = @(if ([string]$d.Role -match $QaRolePattern) { Get-MemberAccount $d })
                $m | Add-Member Delivery (Get-DeliveryStats -Attribution $lieferung -Accounts @(Get-MemberAccount $d) -QaAccounts $eigenesQs) -Force
            }
            if ($null -ne $gitCommits) { $m | Add-Member GitCommits (Get-GitCommitCount -Commits $gitCommits -Accounts @(Get-MemberAccount $d) -Names @($nm)) -Force }
            $cmp += $m
        }
    }
    $css = Get-ReportCss
    # Vergleich: breite Desktop-Ansicht (.wrap.wide), Diagramme mit passender Grundbreite
    $script:ChartW = $script:ChartWWide
    # Unter der Tabelle: erst die Deutung der Zahlen, dann ihre Grenzen
    $unterTabelle = (Build-FindingsSection $Findings) + (Build-LimitationsSection $Limitations)
    $bodyInner = Build-CompareBody $cmp $monthList $FteHours -AfterTable $unterTabelle -WorkDaysPerYear $WorkDaysPerYear -GitProjects $GitProjects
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
    # Aus dem Zwischenspeicher gerechnet: Der Leser soll sehen, wie alt die Daten sind
    $standTxt = if ($script:CacheStand) { " &nbsp;|&nbsp; Daten vom $($script:CacheStand.ToString('dd.MM.yyyy HH:mm', $deDE))" } else { '' }
    $html = @"
<!DOCTYPE html>
<html lang="de">
<head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>$berichtName $($projLabel)</title>
<style>$css</style></head>
<body>
<div class="wrap wide">
  <header class="hero">
    <h1>$berichtName</h1>
    <div class="meta">$namenTxt &nbsp;|&nbsp; Projekt: <b>$($projLabel)</b> &nbsp;|&nbsp; Zeitraum: <b>$periodTxt</b> ($Months Monate) &nbsp;|&nbsp; erstellt am $genDate$standTxt</div>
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
    if ($script:CacheStand) { Write-Host "  Daten aus dem Zwischenspeicher, Stand $($script:CacheStand.ToString('dd.MM.yyyy HH:mm')) - frisch laden mit -RefreshCache" -ForegroundColor DarkGray }
    Write-Host ""
    Write-Host "Uebersicht:" -ForegroundColor Cyan
    $spalte1 = if ($wantTeams) { 'Team' } else { 'Entwickler' }
    $breite = [math]::Max(12, (($cmp | ForEach-Object { $_.Name.Length } | Measure-Object -Maximum).Maximum))
    $kopfExtra = if ($wantTeams) { ' {0} {1}' -f 'Pers.'.PadLeft(5), 'VZAe'.PadLeft(5) } else { '' }
    Write-Host ("  {0}{1} {2} {3} {4} {5} {6}" -f $spalte1.PadRight($breite), $kopfExtra, 'h/Wo'.PadLeft(5), 'Abdeck.'.PadLeft(8), 'erledigt'.PadLeft(9), 'Genauigk.'.PadLeft(10), 'Changesets'.PadLeft(11)) -ForegroundColor DarkGray
    foreach ($m in $cmp) {
        $extra = if ($wantTeams) { ' {0} {1}' -f ([string]$m.MemberCount).PadLeft(5), (fmt $m.Fte 1).PadLeft(5) } else { '' }
        $abdeckung = Get-Pct $m.BookedHours (Get-CapacityHours $m.Hours $Months $WorkDaysPerYear)
        $abdTxt = if ($null -ne $abdeckung) { (fmt $abdeckung 0) + ' %' } else { '-' }
        $zeile = "  {0}{1} {2} {3} {4} {5} {6}" -f $m.Name.PadRight($breite), $extra, (fmt $m.Hours 0).PadLeft(5), $abdTxt.PadLeft(8), ([string]$m.DoneCount).PadLeft(9), $(if ($null -ne $m.Accuracy) { (fmt $m.Accuracy 0) + ' %' } else { '-' }).PadLeft(10), ([string]$m.CsTotal).PadLeft(11)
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
        $estIds = Get-SoloCandidateIds -Items $workItems -From $periodFrom
        Write-Host "  -> Revisionshistorie fuer $(@($estIds).Count) Aufgaben..." -ForegroundColor DarkGray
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

# Dieselbe Rechnung wie im Vergleich (Get-DevMetrics) - eine Stelle fuer jede Korrektur statt zwei.
$doneStates = $script:DoneStates
$einzel = Get-DevMetrics -Name $whoAmI -WorkItems $workItems -Changesets $changesets -MonthList $monthList -DoneStates $doneStates -PeriodFrom $periodFrom
$doneItems       = $einzel.DoneItems
$openCount       = $einzel.OpenCount
$estCount        = $einzel.EstCount
$totalPlanned    = $einzel.Planned
$totalActual     = $einzel.Actual
$overallAccuracy = $einzel.Accuracy
$budgetPct       = $einzel.BudgetPct
$soloStats       = $einzel.Solo
$deviations      = $einzel.Deviations
$onTime          = $einzel.OnTime
$late            = $einzel.Late
$projectCount    = $einzel.ProjectCount
$plannedByMonth  = $einzel.PlannedByMonth
$actualByMonth   = $einzel.ActualByMonth
$countByMonth    = $einzel.CountByMonth
$csByMonth       = $einzel.CsByMonth
$csTotal         = $einzel.CsTotal
$filesTotal      = $einzel.FilesTotal
$avgFiles        = $einzel.AvgFiles
$csPerMonth      = $einzel.CsPerMonth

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
    @{ label='Aufgaben erledigt'; value=[string]$doneItems.Count; sub="$openCount noch offen"; cls='' },
    @{ label='Geplant (gesamt)';  value="$(fmt $totalPlanned 0) h"; sub="$estCount erledigte Aufgaben mit Plan und Ist"; cls='' },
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
    $(Get-CountedItemsNote $einzel) &#8211; $(Get-TypeScopeNote)</p>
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
