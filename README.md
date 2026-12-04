# TFS Personalauswertung

Erzeugt aus einem **lokalen TFS / Azure DevOps Server** (mit TFVC) einen optisch
aufbereiteten **HTML-Report** als Leistungsüberblick – für eine eigene Standortbestimmung
oder den Vergleich von Teams. Reines PowerShell, keine Installation, keine externen
Abhängigkeiten; die Diagramme sind Inline-SVG (funktioniert offline, druckbar als PDF).

Zusätzlich gibt es einen **Vergleichsmodus für Entwickler und Teams** mit fairer
Normierung auf Vollzeit (Teilzeit/Vollzeit, kleine/große Teams vergleichbar).

> Hinweis: Die generierten HTML-Reports enthalten echte Projekt-/Personendaten und
> gehören **nicht** ins Repository (siehe `.gitignore`).

## Voraussetzungen

- Windows mit **PowerShell 5.1+**
- Zugang zu einem **TFS / Azure DevOps Server** (on-premise) mit **TFVC**
- Gepflegte Work-Item-Felder `OriginalEstimate` / `CompletedWork` (für die Aufwands-Kennzahlen)

## Schnellstart

```powershell
# Layout mit Beispieldaten ansehen (kein Server nötig):
.\TfsPersonalReport.ps1 -Demo -Open

# Vergleichslayout mit Beispieldaten:
.\TfsPersonalReport.ps1 -Demo -Compare -Open
```

## Einzel-Report

```powershell
# Mit angemeldetem Windows-Benutzer (integrierte Authentifizierung):
.\TfsPersonalReport.ps1 -CollectionUrl "http://tfs-server:8080/tfs/DefaultCollection" -Project "MeinProjekt" -Open

# Ohne -Project: über die gesamte Collection (alle Projekte)
.\TfsPersonalReport.ps1 -CollectionUrl "http://tfs-server:8080/tfs/DefaultCollection" -Open
```

Der Report enthält: KPI-Karten, „Geplant vs. tatsächlich" pro Monat, größte
Schätzabweichungen, Termintreue, erledigte Aufgaben pro Monat, Code-Aktivität (TFVC)
und eine Detailtabelle aller Aufgaben.

## Mehrere Entwickler vergleichen

`-Developers` nimmt **beliebig viele** Einträge – ab zwei schaltet das Skript in den
Vergleichsmodus. Tabelle, Diagramme und Detailblöcke wachsen mit.

```powershell
$cred = Get-Credential   # falls Windows-Login nicht greift (Basic-Auth)
.\TfsPersonalReport.ps1 -CollectionUrl "http://tfs-server:8080/tfs/DefaultCollection" -Credential $cred -Open -Developers @(
  @{ Name='Ich';          AssignedTo='@Me';               Tfvc='DOMAIN\usera'; Hours=25 },
  @{ Name='Kollege B';    AssignedTo='Vorname Nachname';  Tfvc='DOMAIN\userb'; Hours=40 },
  @{ Name='Kollegin C';   AssignedTo='Vorname Nachname2'; Tfvc='DOMAIN\userc'; Hours=30 },
  @{ Name='Kollege D';    AssignedTo='Vorname Nachname3'; Tfvc='DOMAIN\userd'; Hours=40 }
)
```

Jeder Eintrag:
- `Name` – Anzeige im Report
- `AssignedTo` – Wert für die Work-Item-Abfrage (Anzeigename oder `@Me`)
- `Tfvc` – TFVC-Konto für die Changeset-Suche (z. B. `DOMAIN\user`)
- `Hours` – Wochenarbeitszeit (für die faire Normierung)

**Faire Normierung:** Output-Kennzahlen (Aufgaben, Changesets, Dateien) werden auf
Vollzeit hochgerechnet (Standard 40 h, änderbar via `-FteHours`), damit Teilzeit und
Vollzeit fair vergleichbar sind. Der absolute Wert bleibt sichtbar. Quoten
(Schätzgenauigkeit, Termintreue) und Stundenwerte werden **nicht** hochgerechnet.
Zusätzlich enthält der Vergleichsreport pro Entwickler einen vollständigen Detailblock.

**Grün markiert** ist jeweils der günstigste Wert über alle Beteiligten; bei Gleichstand
wird nichts hervorgehoben. Die Farbreihe der Diagramme reicht für acht Personen und
wiederholt sich danach. Ein Probelauf ohne TFS-Zugang:

```powershell
.\TfsPersonalReport.ps1 -Demo -Compare -Open
```

Jede weitere Person kostet einen vollständigen Datenabruf – bei `-WithHandovers`
zusätzlich einen Request je erledigter Aufgabe mit Plan und Ist (entfällt mit `-WithHistory`). Bei mehr als vier Personen lohnt es
sich, den Zeitraum über `-Months` klein zu halten.

## Teams vergleichen

`-Teams` vergleicht Teams statt Personen. Jedes Team nennt seine Mitglieder im selben
Format wie `-Developers`:

```powershell
.\TfsPersonalReport.ps1 -CollectionUrl "http://tfs-server:8080/tfs/DefaultCollection" -Open -Teams @(
  @{ Name='Classic'; Members=@(
      @{ Name='Person A'; AssignedTo='Vorname Nachname';  Tfvc='DOMAIN\usera'; Hours=40 },
      @{ Name='Person B'; AssignedTo='Vorname Nachname2'; Tfvc='DOMAIN\userb'; Hours=25 } ) },
  @{ Name='Web'; Members=@(
      @{ Name='Person C'; AssignedTo='Vorname Nachname3'; Tfvc='DOMAIN\userc'; Hours=40 },
      @{ Name='Person D'; AssignedTo='Vorname Nachname4'; Tfvc='DOMAIN\userd'; Hours=40 },
      @{ Name='Person E'; AssignedTo='Vorname Nachname5'; Tfvc='DOMAIN\usere'; Hours=30 } ) }
)
```

Probelauf ohne TFS-Zugang – im Demo-Modus genügen Teamnamen, die Mitglieder werden erzeugt:

```powershell
.\TfsPersonalReport.ps1 -Demo -Teams 'Classic','Web','Support' -Open
```

**Wie gerechnet wird:**

- **Teamwerte sind Summen, keine Mittelwerte.** Das Skript führt Vorgänge und Changesets
  aller Mitglieder zusammen und rechnet jede Kennzahl daraus. Die Schätzgenauigkeit eines
  Teams ist Summe-Ist durch Summe-Plan – nicht der Durchschnitt der Quoten seiner
  Mitglieder, der kleine und große Aufgabenmengen gleich gewichten würde. Projekte zählen
  als Vereinigungsmenge: Zwei Mitglieder im selben Kundenprojekt ergeben ein Projekt.
- **Normiert wird je Vollzeitstelle.** Aufgaben, Planvolumen, Changesets und Dateien stehen
  je Vollzeitäquivalent (Teamstunden ÷ `-FteHours`), sonst hätte das größere Team
  automatisch die besseren Zahlen. Der absolute Teamwert steht klein darunter.
- **Übergaben innerhalb eines Teams verzerren nichts** – die Stunden gehören dem Team so
  oder so. Mit `-WithHandovers` gilt deshalb nur als fremd, was jemand *außerhalb* des
  Teams gebucht hat. Dafür muss bei jedem Mitglied `Tfvc` mit dem Domänenkonto gesetzt
  sein; die Revisionshistorie führt Konten, keine Anzeigenamen.

**Personenwerte bleiben standardmäßig verborgen.** Der Bericht zeigt je Team nur die
Zusammensetzung (Namen und Wochenstunden) – ohne sie ließe sich der Vergleich nicht
nachvollziehen. Leistungswerte je Person erscheinen erst mit `-ShowMembers`.

Das Skript warnt, wenn jemand in zwei Teams steht (seine Arbeit zählte doppelt) und
wenn ein Team nur ein Mitglied hat (dort ist der Vergleich ein Personenvergleich).

**Wochenstunden** fehlen im TFS. Ohne `Hours` gilt `-FteHours` (Standard 40). `Hours=0`
ist erlaubt und nimmt jemanden aus der Kapazität, ohne ihn aus dem Team zu streichen —
etwa eine koordinierende Rolle, die selbst kaum Aufgaben bucht. Seine Vorgänge zählen
weiter zum Team.

**Teams auslassen:** Ein Team mit `Skip='<Begründung>'` wird nicht abgefragt und nicht
verglichen, erscheint im Bericht aber mit Begründung unter „Nicht im Vergleich". Sinnvoll
für ein Team, das seine Zeit nicht in TFS-Aufgaben führt – seine Kennzahlen sähen aus,
als hätte es nichts getan:

```powershell
@{ Name='Logistik'; Skip='Führt seine Arbeitszeit nicht in TFS-Aufgaben.'; SprintPath='Teams\ROL_Logistik'; Members=@( ... ) }
```

Ein `SprintPath` am ausgelassenen Team ist optional: Arbeit anderer Teams in seinen Sprints zählt
dann in „Arbeit in eigenen Sprints" als *andere Teams* statt als *sonst*.

**Rollen offenlegen:** Ein Mitglied kann `Role='Softwareentwickler'` mitbringen; die
Zusammensetzung zeigt dann eine Rollenspalte. Wer zum Team gehört, aber bewusst nicht
verglichen wird (etwa Consultants oder Product Owner, die kaum in Aufgaben buchen), steht
in `NotCounted` und erscheint im Bericht unter „Nicht in der Kapazität" – so sieht der
Leser, dass das Team größer ist als die gezählte Gruppe. `-Note '<Text>'` setzt einen
Hinweis zur Methodik oben in den Bericht.

**Erkenntnisse und Grenzen:** `-Findings` setzt direkt unter die Vergleichstabelle einen
Abschnitt „Erkenntnisse aus den Daten", `-Limitations` darunter die Einschränkungen dieses Laufs –
dort, wo der Leser die Zahlen gerade gelesen hat, nicht erst hinter den Detailtabellen. Beide
erwarten Gruppen mit Titel und Punkten; bei `-Findings` wird ein reiner Text als hervorgehobene
Kernaussage darübergesetzt. Die Inhalte hängen an den Zahlen eines Laufs und stehen deshalb in
der Konfiguration, nicht im Skript:

```powershell
-Findings @(
  'Die Zahlen sagen mehr über die Arbeitsweise als über die Produktivität.',
  @{ Titel='Trends';   Punkte=@('Team A plant verlässlicher als im Vorjahr.') },
  @{ Titel='Probleme'; Punkte=@('Große Aufgaben laufen deutlich über.') }
)
-Limitations @(
  @{ Titel='Messgrundlage'; Punkte=@('Gezählt wird nur, was als gebuchte Aufgabe im TFS steht.') },
  @{ Titel='Kapazität';     Punkte=@('Wochenstunden sind angenommen, nicht aus der Personalverwaltung.') }
)
```

```powershell
@{ Name='Team A'; NotCounted=@('Max Muster (Consultant)');
   Members=@( @{ Name='...'; AssignedTo='...'; Tfvc='DOMAIN\user'; Hours=40; Role='Softwareentwickler' } ) }
```

Die Kapazität sollte sich nach der **Aufgabe einer Person** richten, nicht nach ihrem
Buchungsverhalten. Wer „nur zählt, wer bucht", nimmt schwache Werte aus dem Nenner und
lässt jedes Team effizient aussehen.

**Sprintbaum und Historie:** Mit `SprintPath` (z. B. `'Teams\Enigma'`) je Team und dem
Schalter `-WithHistory` kommen Sprint-Verlässlichkeit, wiedereröffnete Aufgaben und die
Prüfung dazu, wo die Arbeit eines Teams liegt (siehe nächster Abschnitt):

```powershell
@{ Name='Enigma'; SprintPath='Teams\Enigma'; Members=@( ... ) }
```

`Teamvergleich_starten.ps1` baut den Aufruf aus einer lokalen `Teamvergleich.config.json`
(Namen, Rollen, Stunden, Sprintpfade – deshalb von Git ausgeschlossen).

## Kennzahlen für einen fairen Vergleich

Der Vergleich zeigt nicht nur Leistung, sondern auch, **wie belastbar** jede Spalte ist.
Die Tabelle ist in Gruppen geteilt; **grün** markiert den günstigsten Wert, **gelb** eine
dünne Datengrundlage, „–" heißt nicht erhoben. Unter der Tabelle erklärt eine Lesehilfe jede
Zeile.

| Kennzahl | Wie gerechnet | Warum |
|---|---|---|
| **Abdeckung der Arbeitszeit** | gebuchte Stunden erledigter Aufgaben ÷ Arbeitszeit im Zeitraum (Wochenstunden, `-WorkDaysPerYear` Arbeitstage, Standard 223) | Zeigt, wie viel der Arbeit die übrigen Kennzahlen überhaupt sehen. Gelb unter 25 %. |
| **Planvolumen nach Aktivität** | Schätzsumme erledigter Aufgaben, aufgeteilt nach dem Feld *Aktivität* (Entwicklung, Test, Anforderungen/Bereitstellung, ohne Aktivität) | Ordnet die **Arbeit** ein statt der Person: Anforderungsarbeit steht nicht gegen Entwicklungsleistung. |
| **Schätzgenauigkeit** | Ist ÷ Plan über **erledigte Aufgaben mit Plan und Ist** | Offene und ungebuchte Aufgaben drückten die Quote sonst nach unten. |
| **… Aufgaben bis / über 8 h** | dieselbe Quote, getrennt nach Aufgabengröße | Laufen große Aufgaben stärker über, lohnt es, sie zu teilen. |
| **Durchlaufzeit (Median)** | Tage von der Anlage bis zum Abschluss erledigter Aufgaben | Zeigt, wie ein Team Aufgaben nutzt (Sprintarbeit oder Sammelaufgabe), nicht wie schnell es arbeitet. |
| **Sprint-Verlässlichkeit** | Anteil der Aufgaben, die am Ende des ersten Sprinttags im Sprint lagen und am Ende des letzten erledigt waren | Planbarkeit des Teams; alle Aufgaben im Sprint, gleich wer sie bearbeitet. |
| **Im Sprint nachgeschoben** | Anteil der Aufgaben am Sprintende, die erst während des Sprints dazukamen | Wie stabil die Planung ist. |
| **Arbeit in eigenen Sprints** | Anteil der gebuchten Stunden im Sprintbaum des eigenen Teams | Prüft die Zuordnung über die Personen (Teamwechsel, Aushilfe). |
| **Sprintarbeit Nicht-Gezählter** | Anteil der Stunden in den Teamsprints, die Personen außerhalb der Kapazität gebucht haben | Macht sichtbar, was Product Owner, Consultants oder andere Teams beitragen. |
| **Umgesetzte User Storys und Fehler** | im Zeitraum geschlossen, zugeordnet der Person mit der längsten Zeit im Zustand „Aktiv" – ohne QS (`-QaRolePattern`), weil die QS Vorgänge oft zuletzt hält; Typen über `-DeliveryTypes` | Lieferung unabhängig von gebuchten Stunden: zählt auch Arbeit direkt am Vorgang ohne Unteraufgaben. |
| **QS-Abnahmen** | geschlossene User Storys und Fehler, an denen die QS des Teams beteiligt war, davon für andere Teams; ohne QS-Rolle (`-QaRolePattern`) ein Strich | Macht Abnahmearbeit sichtbar, die sonst in keiner Kennzahl steckt. |
| **Git-Commits** | Commits in den Git-Repositories der Projekte aus `-GitProjects` (`'*'` = alle), über alle aktuellen Zweige, nach Autordatum; ohne aus TFVC portierte Changesets (git-tfs) und ohne Merges mit Git-Standardtext; zugeordnet über den Kontonamen in der E-Mail, ersatzweise den Namen | Code-Arbeit außerhalb von TFVC – ohne die Zeile wirken Teams, die in Git arbeiten, inaktiv. |
| **Wiedereröffnete Aufgaben** | erledigte Aufgaben, die im Zeitraum aus „erledigt" zurück in Arbeit gingen | Qualitätssignal – mit Vorbehalt, wenn Nacharbeit als neuer Fehler angelegt wird. |
| **Offene Aufgaben, Medianalter** | heute offen und im Zeitraum bearbeitet; Alter seit Anlage | Wie lange Aufgaben offen mitlaufen. Unberührte Altbestände (etwa Hunderte offene Aufgaben aus einem Testprojekt von 2009) bleiben bewusst außen vor. |
| **Datenpflege** | Anteil erledigter Aufgaben mit Buchung, mit Schätzung, mit Aktivität | Lücken drücken die Leistungswerte, ohne dass weniger gearbeitet wurde. Gelb unter 50 %. |

Dazu zwei Abschnitte: **„Wofür die gebuchte Zeit verwendet wurde"** (Anteile der Aktivitäten
je Team als gestapelter Balken) und **„Verlauf je Quartal"** (Planvolumen je Vollzeitstelle und
Monat, Schätzgenauigkeit, Abdeckung, Sprint-Verlässlichkeit, Anteil gebuchter Aufgaben, Anteil
Entwicklung an den Stunden – angebrochene Quartale je Monat gerechnet und mit * markiert, der
laufende Monat fehlt, bis er vollständig ist).

**Erledigt** heißt: im Zeitraum abgeschlossen. Die Abfrage läuft über das Änderungsdatum; eine
vor Jahren geschlossene Aufgabe, die jemand nachträglich verschoben hat, zählt nicht mit.
Aufgaben im Zustand *Entfernt/Removed* sind weder erledigt noch offen.

**Historie (`-WithHistory`):** Wiedereröffnungen und Sprintstände brauchen die
Revisionshistorie. Das Skript holt sie in **einem Durchgang** über die Reporting-API
(`_apis/wit/reporting/workitemrevisions`, rund 1000 Revisionen je Request, jede mit vollem
Feldstand) statt einer Anfrage je Aufgabe – ohne `-Project` über die ganze Collection. Richtwert:
nur Aufgaben 120.000 Revisionen in gut zwei Minuten; mit den Lieferungstypen (`-DeliveryTypes`,
Standard User Story und Fehler) rund 280.000 Revisionen in etwa zehn Minuten. Den Sprint-Zeitplan liefert der Iterationsbaum des
Projekts (`classificationnodes/iterations`, Start- und Enddatum je Sprint).

**Git (`-GitProjects`):** Die Commit-Liste der REST-API liefert ohne Zweigangabe alles, was der
Server je gesehen hat – auch gelöschte Zweige und Rebase-Kopien, rund das Dreifache. Das Skript
holt deshalb je Repository den Standardzweig und für jeden Zweig mit eigenen Commits
(`stats/branches`) nur die Commits, die nicht im Standardzweig sind (`commitsbatch` mit
`compareVersion`). Richtwert: gut 200 Zweige in rund zwei Minuten. Mit `'*'` kommen alle
Repositories der Collection dazu; eines, in dem im Zeitraum kein Zweig geändert wurde, kostet nur die
Zweigstatistik (383 Repositories, davon 74 aktiv: rund neun Minuten). Forks teilen die Historie mit
ihrem Original – die Commit-Id entdoppelt sie. Aus TFVC portierte Changesets
erkennt es am TFVC-Pfad am Textanfang (`[$/…]`) – die `git-tfs-id` am Textende kürzt die Liste weg.

**Zwischenspeicher (`-CacheDir`):** Ein voller Teamvergleich lädt rund 20 Minuten – gut die Hälfte
für die Revisionshistorie, gut ein Drittel für Git. Mit `-CacheDir` legt das Skript die Rohdaten je
Quelle ab (Historie, Git, Aufgaben und Changesets je Person, Sprint-Zeitplan) und rechnet beim
nächsten Lauf daraus, solange der Stand höchstens `-CacheMaxAgeHours` alt ist (Standard 24).
Text- und Layoutänderungen brauchen so keinen Neuabruf. `-RefreshCache` lädt frisch; der Bericht
nennt in der Kopfzeile den Datenstand, wenn er aus dem Zwischenspeicher kommt. `Teamvergleich_starten.ps1`
nutzt den Ordner `cache` – er enthält echte Namen und Vorgänge und ist von Git ausgeschlossen.

## Parameter (Auswahl)

| Parameter | Bedeutung | Standard |
|---|---|---|
| `-CollectionUrl` | Basis-URL der Collection | – (Pflicht, außer `-Demo`) |
| `-Project` | Team-Projekt (weglassen = ganze Collection) | – |
| `-Months` | Zeitraum rückwirkend in Monaten | `12` |
| `-Credential` | `PSCredential` für Basic-Auth (Benutzer:Passwort) | – |
| `-Pat` | Personal Access Token (Alternative zu Credential) | – |
| `-TfvcAuthor` | TFVC-Autor für Einzel-Report | aktueller Windows-Benutzer |
| `-Developers` | Liste von Entwicklern (ab zwei) → Personenvergleich | – |
| `-Teams` | Liste von Teams mit Mitgliedern → Teamvergleich (siehe unten) | – |
| `-ShowMembers` | Teamvergleich: Leistungswerte je Mitglied zusätzlich ausweisen | aus |
| `-Findings` / `-Limitations` | Abschnitte „Erkenntnisse aus den Daten" und „Grenzen der Auswertung" unter der Tabelle | – |
| `-FteHours` | Vollzeit-Referenz für die Normierung | `40` |
| `-ApiVersion` | REST-API-Version | `5.0` |
| `-IncludeChangesetFiles` | zählt geänderte Dateien je Changeset (langsamer) | aus |
| `-WithHandovers` | rechnet übernommene Aufgaben heraus (siehe unten, deutlich langsamer) | aus |
| `-WithHistory` | Vergleich: Revisionshistorie für Wiedereröffnungen und Sprint-Verlässlichkeit | aus |
| `-WorkDaysPerYear` | Arbeitstage je Jahr nach Urlaub und Feiertagen (Grundlage der Abdeckung) | `223` |
| `-DeliveryTypes` | Vorgangsarten, die als Lieferung gezählt werden (mit `-WithHistory`) | `'User Story','Fehler'` |
| `-QaRolePattern` | Rolle der Qualitätssicherung: gilt nicht als Umsetzer, zählt als QS-Abnahme | `'Qualit\|\bQS\b\|Tester'` |
| `-GitProjects` | Projekte, deren Git-Repositories als Zeile „Git-Commits" zählen (Vergleichsmodus); `'*'` für alle Projekte der Collection | – (keine Git-Zeile) |
| `-CacheDir` / `-CacheMaxAgeHours` / `-RefreshCache` | Zwischenspeicher der Rohdaten, Höchstalter in Stunden, frisch laden | – / `24` / aus |
| `-BookedType` | Vorgangsart, auf die Zeit gebucht wird (siehe unten) | `Aufgabe` |
| `-AllTypes` | schaltet den Typfilter ab – zählt alle Vorgangsarten | aus |
| `-SkipCertCheck` | ignoriert Zertifikatsfehler (selbstsigniertes HTTPS) | aus |
| `-Demo` / `-Compare` | Beispieldaten / Vergleichslayout | aus |
| `-Open` | Report nach Erstellung öffnen | aus |

## Nur die gebuchte Ebene zählt (`-BookedType`)

Im TFS werden die Aufwandsfelder `OriginalEstimate` und `CompletedWork` auf den
Elternvorgang **hochgerechnet**: Eine User Story oder ein Fehlerbericht trägt die Summe
seiner Unteraufgaben. Gebucht wird aber nur auf der untersten Ebene. Wer beide Ebenen in
dieselbe Summe wirft, **zählt jede Stunde zweimal** — mit Abweichungen von über 100 %
in den Kennzahlen.

Deshalb zählen alle Aufwandskennzahlen nur Vorgänge vom Typ **`Aufgabe`**. Der Report
weist die Zahl der berücksichtigten Vorgänge aus und nennt den Grund.

Nicht betroffen ist die **fachliche Breite** (Anzahl bedienter Projekte): Dort entsteht
keine Doppelzählung, und eine User Story im Projekt X belegt die Einarbeitung genauso wie
ihre Unteraufgabe. Diese Kennzahl zählt weiterhin über alle Vorgangsarten.

Heißt der Typ in der eigenen Collection anders — englische Prozessvorlagen nennen ihn
`Task` —, meldet das Skript das beim Lauf und nennt die vorhandenen Typen:

```powershell
.\TfsPersonalReport.ps1 -CollectionUrl "http://tfs:8080/tfs/DefaultCollection" -BookedType "Task"
```

`-AllTypes` schaltet den Filter ab. Das ist nur sinnvoll, wenn in der Collection
tatsächlich auf jeder Ebene direkt gebucht wird; sonst sind die Ergebnisse doppelt gezählt.

## Übernommene Aufgaben (`-WithHandovers`)

`[System.AssignedTo]` nennt immer nur den **heutigen** Bearbeiter, `CompletedWork` ist
dagegen die **Gesamtbuchung aller Beteiligten**. Wer eine angefangene Aufgabe übernimmt,
erbt damit den Aufwand seines Vorgängers und sieht in der Schätzgenauigkeit schlechter
aus, als er gearbeitet hat — wer abgibt, verliert seine Stunden ganz aus der Statistik.

Mit `-WithHandovers` holt das Skript je erledigter Aufgabe mit Plan und Ist die Revisionshistorie
(`_apis/wit/workitems/{id}/updates`) und ordnet jede Stundenbuchung der Person zu, der
die Aufgabe **zum Buchungszeitpunkt** zugewiesen war. Der Report zeigt die
Schätzgenauigkeit dann zusätzlich nur über die allein bearbeiteten Aufgaben.

Wichtig: Ein bloßer Zuweisungswechsel zählt **nicht** als Mitarbeit. Läuft die
Ticketverteilung über ein zwischengeschaltetes Konto, hält dieses viele Aufgaben, bucht
darauf aber nie Stunden. Maßgeblich ist deshalb allein, ob jemand anderes *Stunden
gebucht* hat.

Kosten: ein API-Aufruf je solcher Aufgabe — rund **8 Minuten für 500 Aufgaben**.
Deshalb optional. Zusammen mit `-WithHistory` entfallen diese Aufrufe: Dann stammen die
Buchungen je Bearbeiter aus der schon geladenen Historie (Reporting-API, voller Feldstand je
Revision). Buchungen vor deren Beginn gehören dort dem ersten bekannten Bearbeiter.

Grenze: Sichtbar ist nur, was heute der ausgewerteten Person zugewiesen ist. Eigene
Arbeit auf Aufgaben, die inzwischen bei jemand anderem liegen, taucht in keiner
Richtung auf.

```powershell
.\TfsPersonalReport.ps1 -CollectionUrl "http://tfs:8080/tfs/DefaultCollection" -WithHandovers -Open
```

## Authentifizierung

- **Integriert (Standard):** angemeldeter Windows-Benutzer, per NTLM, wenn der Server es
  anbietet, sonst per Negotiate (Kerberos). `Invoke-Tfs` reiht dafür Negotiate hinter NTLM ein
  (`Set-NtlmBeforeNegotiate`): Ist der Domänencontroller nicht erreichbar, etwa ohne VPN,
  wartete sonst der erste Aufruf je Prozess rund 45 s auf Kerberos. Das gilt für den ganzen
  PowerShell-Prozess, in einer Shell mit punktgeladenem Skript also auch für andere Webaufrufe.
- **Personal Access Token:** `-Pat "<token>"` (TFS 2017+).
- **Basic (Benutzer:Passwort):** `-Credential (Get-Credential)` – nötig, wenn der
  Server nur `Basic` anbietet (z. B. extern erreichbare Server ohne NTLM).

## Troubleshooting

- **ExecutionPolicy:** `powershell -ExecutionPolicy Bypass -File .\TfsPersonalReport.ps1 -Demo -Open`
- **Alte Server / API-Fehler:** `-ApiVersion` senken (TFS 2015 → `2.0`, 2017 → `3.0`, 2018 → `4.1`, DevOps Server 2019+ → `5.0`).
- **HTTPS-Zertifikat:** `-SkipCertCheck`.
- **Deutsche Status:** „Geschlossen/Erledigt/Behoben/Abgeschlossen/Fertig" gelten als erledigt, „Entfernt/Removed" als verworfen; weitere bei Bedarf in `$script:DoneStates` bzw. `$script:RemovedStates` ergänzen.
- **Aktivitäten:** Deutsche und englische Werte der Standardvorlagen werden gruppiert (`$script:ActivityGroups`); unbekannte Werte erscheinen als „Sonstige".
- **Changesets leer:** `-TfvcAuthor` exakt auf die TFVC-Kennung (`DOMAIN\konto`) setzen.

## Web-Oberfläche (Browser)

Zusätzlich zum PowerShell-Skript gibt es eine Weboberfläche: TFS-Adresse eingeben →
**„Entwickler laden"** → zwei Entwickler + Wochenstunden wählen → **„Vergleich starten"**.
Der Report (faire, auf Vollzeit normierte Kennzahlen + Monatsdiagramme) erscheint direkt
auf der Seite.

Wie das PowerShell-Skript zählt die Weboberfläche Aufwände nur auf der **gebuchten
Vorgangsart** (Feld „Gebuchte Vorgangsart", Standard `Aufgabe`, englische Vorlagen `Task`) –
User Storys und Fehler tragen nur die Summe ihrer Aufgaben und würden doppelt zählen. „Alle
Vorgangsarten zählen" hebt den Filter auf. Kommt der eingetragene Typ nicht vor, nennt der
Bericht die vorhandenen Typen.

Aufbau (zwei Teile):
- **`docs/`** – statisches Frontend (HTML/CSS/JS), für **GitHub Pages** geeignet.
- **`server/`** – kleiner **Proxy-Backend** (Node, abhängigkeitsfrei).

**Warum ein Backend?** GitHub Pages liefert nur statische Dateien, und ein Browser darf
einen internen TFS-Server wegen **CORS** normalerweise nicht direkt per JavaScript abfragen.
Der Proxy setzt CORS-Header und spricht serverseitig per REST mit dem TFS. Zugangsdaten
werden nur durchgereicht (TFS Basic-Auth), **nie gespeichert**.

> 🔒 Den Proxy **selbst hosten** (lokal oder im Firmennetz) – nicht öffentlich anbieten,
> da er TFS-Zugangsdaten entgegennimmt.

### Lokal starten (Frontend + Backend in einem Prozess)

```bash
cd server
node server.js
# dann im Browser: http://localhost:8787
```

Tipp: Die **Demo-Modus**-Checkbox zeigt die Oberfläche mit Beispieldaten – ganz ohne TFS.

### GitHub Pages + separat gehostetes Backend

1. Pages aktivieren: Repo → *Settings → Pages* → Branch `main`, Ordner `/docs`.
2. Den Proxy (`server/server.js`) irgendwo erreichbar hosten (lokal, Firmenserver, VM/Container).
3. Auf der Pages-Seite im Feld **„Backend-URL"** die Adresse deines Proxys eintragen.

> Status: Die Web-UI zeigt die Vergleichs-Kennzahlen + drei Monatsdiagramme. Die
> ausführlichen Einzel-Detailblöcke (Schätzabweichungen, Detailtabellen) gibt es derzeit
> nur im PowerShell-Report – sie lassen sich später nachziehen.

## Lizenz

[MIT](LICENSE)
