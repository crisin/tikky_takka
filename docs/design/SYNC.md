# Gemeinsam protokollieren – Abgleich zwischen Geräten

Stand: 03.12.2026. Gebaut sind S-A bis S-G: Zusammenführung, Speicher,
Abgleich per Datei, Abgleich über den Server, Einladung per Link. Auf zwei
echten Geräten gegen den Server geprüft ist es noch nicht
(`docs/GERAETETEST.md` Abschnitt 4). Offene Punkte stehen in Abschnitt 9.

Beispiel: Ich habe ein Set mit Protokoll, lade Jacke ein, wir tragen beide
auf dem eigenen Handy in dieselbe Liste ein.

## 1. Grundsätze

1. **Erst lokal, dann abgleichen.** Jeder Eintrag steht sofort in der eigenen
   Datenbank. Der Abgleich läuft danach und im Hintergrund. Ohne Netz ändert
   sich an der Bedienung nichts.
2. **Additiv.** Zwei Geräte, die gleichzeitig eintragen, ergeben zwei
   Einträge. Die App legt nichts zusammen und verwirft nichts: lieber
   doppelt als gar nicht.
3. **Geteilt wird nur, was man ausdrücklich teilt:** ein Set. Alles andere
   bleibt auf dem Gerät wie bisher.
4. **Der Server kann nichts lesen.** Inhalte werden auf dem Gerät
   verschlüsselt; der Schlüssel steckt nur in der Einladung.
5. **Ein Abgleich, zwei Wege.** Übers Netz (Server) und ohne Netz (Datei über
   das Teilen-Menü) laufen durch dieselbe Zusammenführung.
6. **Nichts im Erfassungsweg.** Kein Dialog, kein Warten, kein Hinweis auf
   dem Brett. Der Zustand des Abgleichs steht nur in den Set-Optionen.

## 2. Was geteilt wird

Die Einheit ist das **geteilte Set**. Geteilt werden:

| Was | Regel |
|---|---|
| Name des Sets | wer zuletzt ändert, gewinnt |
| Szene | je Person und je Sache ein eigener Satz (dabei / nicht dabei, Platz), damit zwei gleichzeitige Ergänzungen beide bleiben |
| Personen und Sachen der Szene | Name, Farbe, Abstand, Notiz; wer zuletzt ändert, gewinnt |
| Einträge | alle, die in diesem Set entstanden sind, seit es geteilt ist |

Nicht geteilt in der ersten Fassung: Spuren (Stoppuhr, Timer, Intervall,
Zähler, Erinnerung), Sitzungen, Einstellungen, Designs. Siehe Abschnitt 8.

**Welcher Eintrag gehört zum Set?** Ein Eintrag gehört weiter zu Person und
Sache (`PROTOKOLL.md` Abschnitt 3). Neu: Entsteht er auf dem Brett eines
geteilten Sets, wird er dort als geteilt vermerkt (Abschnitt 4) und bleibt
es beim Ändern. „Nochmal“ teilt die Kopie dort, wo das Original geteilt ist.
Steht seine Person oder Sache nicht auf dem Brett („Andere“, „Anderes“),
geht sie trotzdem mit, ohne auf dem Brett der anderen zu erscheinen.

**Ältere Einträge (S2, entschieden).** Das Blatt „Teilen“ fragt einmal:
„Nur ab jetzt“ oder „Heutigen Abend mitgeben“. Beim zweiten werden alle
Einträge seit „Tag beginnt um“ geteilt, deren Person und Sache in der Szene
stehen. Früheres verlässt das Gerät nie.

**Kennungen.** Wer einlädt, gibt die Kennungen vor: Set, Personen und Sachen
kommen beim Beitreten mit ihren ids an.

**Zuordnen beim Beitreten (S3, entschieden).** Gibt es lokal schon eine
Person oder Sache mit gleichem Namen (ohne Groß- und Kleinschreibung, ohne
Leerzeichen am Rand), fragt die App einmal je Treffer: „Ist das dieselbe?“

- Ja: Die lokalen Einträge wechseln auf die geteilte Kennung, die lokale
  Person oder Sache entfällt, die Szenen der anderen Sets zeigen auf die
  geteilte. Die alten Einträge werden **nicht** geteilt und bleiben privat;
  Abstände und Zähler rechnen sie auf diesem Gerät trotzdem mit.
- Nein: Beide bleiben nebeneinander.

Ohne Treffer gibt es keine Frage. Das Zuordnen ist Einrichten, nicht
Erfassen, und lässt sich nicht rückgängig machen; deshalb steht im Blatt, was
passiert.

## 3. Der Satz – ein Format für beide Wege

Abgeglichen werden Sätze. Ein Satz ist der ganze Stand einer Sache:

```
{ "v": 1, "kind": "entry" | "person" | "thing" | "scene" | "set",
  "id": "<uuid>", "updatedAt": 1764790000000, "device": "<geräte-id>",
  "deleted": false, "data": { … wie toJson() … } }
```

Zusammenführen, je `kind` + `id`:

1. Unbekannt → übernehmen.
2. Bekannt → der Satz mit dem größeren `updatedAt` gewinnt.
3. Gleichstand → lebendig schlägt gelöscht; sonst entscheidet der Inhalt
   (einfacher Zeichenvergleich). Das sagt nicht, wer recht hat, sorgt aber
   dafür, dass alle Geräte denselben Stand wählen, egal in welcher
   Reihenfolge. Das Gerät, das gewonnen hat, schreibt seinen Stand eine
   Millisekunde später noch einmal, damit auch der Server ihn bekommt, der
   den Inhalt nicht lesen kann. `device` entscheidet nichts.
4. **Gelöscht ist ein Stand, kein Fehlen.** `deleted: true` ist ein Satz wie
   jeder andere. „Rückgängig“ schreibt einen neueren Satz mit
   `deleted: false`, auch wenn die Uhr dazwischen nicht weiterlief.

Das ist die Regel aus `BackupRepository.merge`, erweitert um Löschmarken und
den Gleichstand. Sie liegt als reine Funktion in `lib/core/sync/`
(`syncCompare`, `syncDecide`, `mergeRecords`).

Was im Satz steht: beim Eintrag Zeit, Person, Sache, Menge, Notiz; bei Person
und Sache Name, Farbe, Notiz, Abstand. **Reihenfolge und „archiviert“ gehen
nicht mit**, das bleibt Sache jedes Geräts. Ein Satz unbekannter Art wird
übersprungen, nicht als Fehler behandelt.

Uhren: `updatedAt` kommt von der Uhr des Geräts. Geht eine Uhr falsch,
gewinnt bei gleichzeitigen Änderungen derselben Sache das falsche Gerät.
Einträge selbst gehen dabei nie verloren, weil jeder seine eigene id hat.

## 4. Lokal speichern

Schema-Schritt auf Version 3, zwei neue Tabellen:

| Tabelle | Inhalt |
|---|---|
| `shared_sets` | Set-id, Geheimnis der Einladung, Server-Adresse (leer = nur per Datei), zuletzt abgeholte Nummer, geteilt seit |
| `sync_items` | je geteiltem Set und Satz: Art, id, Stand (`updatedAt`), gelöscht, noch nicht gesendet, schreibendes Gerät |

Eine Zeile in `sync_items` ist das, was eine Person, Sache oder einen Eintrag
zum Teil eines geteilten Sets macht. Der Inhalt bleibt in seiner eigenen
Tabelle; nur die Plätze auf dem Brett liegen in `sync_items` selbst, weil ein
abgeräumter Platz sonst kein Zuhause hat. Löschmarke und Outbox sind Spalten
dieser Tabelle, keine eigenen.

Der Stand in `sync_items` entscheidet beim Zusammenführen, nicht das
`updatedAt` der Inhaltszeile. Sonst würde reines Umsortieren der Personen
eine Umbenennung vom anderen Gerät überschreiben.

Wer schreibt hinein:

- `SyncJournal` (`lib/core/repo/sync_journal.dart`) wird von
  `EntryRepository`, `PeopleRepository` und `SetRepository` nach jedem
  eigenen Schreiben in derselben Transaktion aufgerufen. Ohne geteiltes Set
  ist das je Aufruf eine Anweisung, die nichts trifft.
- `SyncRepository` (`lib/core/repo/sync_repository.dart`): `share`,
  `unshare`, `join`, `records` (alles oder nur Ungesendetes), `apply`,
  `markSent`, `sameNamed` und `adopt` (S3).
- `EntryRepository.add` hat dafür `setId` (das Set des Bretts) und
  `likeEntryId` („Nochmal“).

Was beim Annehmen fremder Sätze gilt:

- Ein woanders gelöschter Eintrag wird hier gelöscht.
- Eine woanders gelöschte Person oder Sache wird hier nur **archiviert** und
  verlässt das Brett: Nie geteilte Einträge können noch auf sie zeigen. Kommt
  sie per „Rückgängig“ zurück, ist sie wieder sichtbar.
- Die Szene wird aus den Plätzen neu gebaut, nach Platz, dann nach id, damit
  alle Geräte dieselbe Reihenfolge haben.

Die Geräte-id ist eine einmal erzeugte UUID in den Einstellungen
(`sync.deviceId`, gerätelokal). Das Geheimnis liegt in der lokalen Datenbank.
Die Sicherung (`BackupData`) nimmt keine der beiden Tabellen mit, und ein
Import überschreibt die Geräte-id nicht.

Bekannte Grenzen des Speichers:

- Ein Eintrag, der in zwei geteilten Sets steht („Nochmal“ über Sets hinweg),
  wird beim Annehmen aus dem einen nicht an das andere weitergereicht.
- Ein Import einer Sicherung, der die Szene eines geteilten Sets ersetzt,
  läuft am Journal vorbei; die nächste Änderung an der Szene gleicht das aus.
- Ein gelöschtes Set vergisst das Teilen nur auf diesem Gerät.

## 5. Weg ohne Netz: Datei über das Teilen-Menü

- Set-Optionen → „Teilen“ → „Als Datei senden“. Die App schreibt eine Datei
  `<set>.tikky` (JSON) mit Kopf (Set-id, Geheimnis, Server-Adresse falls
  vorhanden) und allen Sätzen des Sets samt Löschmarken und gibt sie an das
  System (AirDrop, Quick Share, Messenger). `share_plus` ist schon da.
- Empfangen: „Datei einlesen“ im Blatt eines geteilten Sets oder
  „Geteiltes Set einlesen“ unter Einstellungen → Daten (`file_picker`). Kennt die App das Set noch nicht, ist die Datei zugleich
  die Einladung: Set, Szene, Personen, Sachen und Einträge entstehen. Kennt
  sie es, wird zusammengeführt.
- Beide Richtungen sind nötig, damit beide Geräte gleich stehen: A sendet an
  B, B sendet zurück. Die Datei ist immer der ganze Stand, nie ein Ausschnitt;
  mehrfach importieren schadet nicht.
- Die Datei ist nicht verschlüsselt, wie die Sicherung heute auch (siehe S6).

## 6. Weg übers Netz: Server

Der Server ist ein Modul im Backend von lyrics-helper (NestJS, Postgres),
gebaut nach `TIKKY_SYNC_PLAN.md` im Ordner `new-helper`
(`backend/src/tikky-sync/`). In der App: `lib/core/sync/sync_crypto.dart`
(Schlüssel, Verschlüsselung), `sync_client.dart` (die Aufrufe),
`sync_service.dart` (ein Abgleich; `SyncRunner`: wann), `sync_invite.dart`
(der Link).

**Was der Server sieht:** je Liste eine Menge von Sätzen mit Schlüssel
(undurchsichtig), Stand (`rev` = `updatedAt`) und verschlüsseltem Inhalt.
Namen, Zeiten, Personen und Sachen sieht er nicht. Er sieht, wie viele Sätze
es gibt und wann sie sich ändern.

**Schlüssel.** Die Einladung trägt ein Geheimnis (32 zufällige Bytes).
Daraus leitet das Gerät vier Werte ab (HKDF-SHA256, je Set): den Schlüssel
für die Verschlüsselung, einen für die Namen der Sätze, einen für die
Nonces und das Zugangs-Token für die Liste. Der Server kennt nur den Hash
des Tokens.

**Ein Satz auf dem Server.** `key` ist ein HMAC über `kind:id`, der Server
erfährt also auch die Art nicht. `rev` ist `updatedAt`. `blob` ist der
ganze Satz (JSON mit sortierten Schlüsseln), verschlüsselt mit
ChaCha20-Poly1305 und an Set, `key` und `rev` gebunden: Ein Blob unter
anderem Namen oder mit anderem Stand wird beim Öffnen verworfen. Die Nonce
folgt aus dem Inhalt, derselbe Stand ergibt deshalb auf jedem Gerät
denselben Blob.

**Grenze.** Ein Blob darf 8 192 Zeichen haben, das sind rund 6 000 Zeichen
Inhalt. Ein Satz, der größer ist (eine sehr lange Notiz), wird nicht
gesendet und bleibt als wartend stehen; die anderen hält er nicht auf. Per
Datei geht er mit.

**Anlegen.** Eine Liste legt an, wer ein Konto bei lyrics-helper hat, mit
dem persönlichen API-Token von dort (einmal in Einstellungen → Daten
eintragen, zusammen mit der Adresse des Servers). Wer beitritt, braucht
kein Konto, nur die Einladung. Adresse und Token bleiben auf dem Gerät; das
Token steht in keiner Sicherung.

Ein Set, das bisher nur per Datei geteilt war, kommt mit „Mit Link
einladen“ auf den Server. Wer es schon per Datei hat, tritt mit dem Link
noch einmal bei; sein Gerät sendet dann alles, was es hat.

**Abgleich.** Ein Aufruf sendet die ungesendeten Sätze aus `sync_items` und holt alles,
was seit dem letzten Stand dazukam. Ausgelöst wird er

- zwei Sekunden nach einer Änderung,
- wenn die App nach vorn kommt,
- alle zehn Sekunden, solange ein geteiltes Set offen ist.

Schlägt er fehl, bleiben die Sätze als ungesendet stehen und der nächste Versuch wartet
länger (10 s, 20 s, 40 s … bis fünf Minuten). Der Erfassungsweg merkt davon
nichts. Im Hintergrund wird nicht abgeglichen; beim Zurückkommen sofort.

Kennt der Server die Liste nicht mehr (nach einem Jahr ohne Abgleich räumt
er sie weg), steht das im Blatt des Sets. Wer das Token hat, legt sie mit
„Mit Link einladen“ wieder an; die Geräte senden dann alles neu.

**Einladung.** Ein Link auf die Web-App, Geheimnis hinter dem `#` (das
schickt der Browser nicht an den Server):

```
https://<adresse der web-app>/#join=<set-id>.<geheimnis>.<server>
```

`<server>` ist die Adresse des Servers, URL-kodiert. Die Adresse der
Web-App ist `https://crisin.github.io/tikky_takka/`; im Browser erzeugt,
nimmt der Link die Adresse, unter der die App gerade läuft.

Im Web öffnet der Link direkt das Beitreten, auch in der schon offenen App;
danach steht er nicht mehr in der Adresszeile. In den Apps: Einstellungen →
Daten → „Mit Link beitreten“ → Link einfügen (siehe S5 für QR-Code).
„Mit Link einladen“ legt den Link in die Zwischenablage.

**Neue Abhängigkeit:** `cryptography` (reines Dart, läuft auf allen vier
Plattformen) für HKDF und die Verschlüsselung. `http` für die Aufrufe.

## 7. Oberfläche

Gezeichnet sind drei Blätter in `docs/design/entwuerfe/` (abgenommen
03.12.2026):

| Entwurf | Zeigt |
|---|---|
| `6-1-teilen.html` | Blatt „Teilen“ beim ersten Mal: Auswahl aus S2, „Als Datei senden“, „Mit Link einladen“, Hinweis zur unverschlüsselten Datei (S6) |
| `6-2-geteilt.html` | Blatt für ein geteiltes Set: Zustand, Link, Datei senden, Datei einlesen, „Teilen beenden“ (S7); Zeichen „geteilt“ unter dem Set-Titel |
| `6-3-beitreten.html` | Beitreten mit der Frage aus S3 je gleichem Namen; „Beitreten“ erst, wenn jede beantwortet ist |

Gebaut ist alles daraus. Nicht gezeichnet und deshalb als gewöhnliche
Zeilen unter Einstellungen → Daten gebaut: „Mit Link beitreten“, „Server
für geteilte Sets“, „Zugangs-Token“. Nicht gebaut: die Zeile im Blatt
„Ändern“ (S4).

So ist es gebaut (`lib/features/sharing/`):

- **Wege hinein:** Blatt „Sets“ → „Mehr“ am Set → „Teilen“. Wer noch kein
  geteiltes Set hat, liest die Datei unter Einstellungen → Daten →
  „Geteiltes Set einlesen“ ein.
- **Erstes Teilen:** Das Set gilt erst als geteilt, wenn die Datei übergeben
  ist. Bricht man das Teilen-Menü ab, bleibt es ungeteilt.
- **Einlesen:** Ein unbekanntes Set entsteht und wird das aktive; ein
  bekanntes wird zusammengeführt. Die Frage aus S3 kommt bei beidem, wenn es
  Treffer gibt, und vor dem Einlesen: „Abbrechen“ nimmt nichts an.
- **Keine Vorauswahl** bei „Dieselbe / Andere“. Statt der zweigeteilten Pille
  aus dem Entwurf stehen zwei Chips von 48 nebeneinander.
- **Teilen beenden** fragt einmal nach (wie „Set löschen“).
- **Zustand:** Die Zeile steht nur bei einem Set mit Server: „Abgeglichen
  vor 12 s“, „Kein Netz“, „Der Server kennt das Set nicht mehr“, „Die Liste
  auf dem Server ist voll“ oder „Abgleich fehlgeschlagen“; darunter, wie
  viele Änderungen warten. Das Blatt zu öffnen gleicht sofort ab.
- **Mit Link einladen** ohne Server oder Token sagt, wo beides einzutragen
  ist, und teilt nichts. Schlägt das Anlegen fehl, bleibt das Set ungeteilt.
- Eine `.tikky`-Datei im Messenger antippen öffnet die App nicht; dafür
  bräuchte es je Plattform eine Dateizuordnung.

Die ganze Liste:

| Ort | Neu |
|---|---|
| Set-Optionen | Zeile „Teilen“ → Blatt mit „Einladen (Link)“, „Als Datei senden“, „Importieren“, „Teilen beenden“; darunter eine Zeile Zustand: „abgeglichen vor 12 s“ / „3 Einträge warten“ / „kein Netz“ |
| Blatt „Teilen“, beim ersten Mal | Auswahl „Nur ab jetzt“ / „Heutigen Abend mitgeben“ (S2) |
| Beitreten | je gleichnamiger Person oder Sache „Ist das dieselbe?“ mit Ja / Nein (S3) |
| Set-Titel | kleines Zeichen für „geteilt“, mit Text in der Semantik (Farbe nie allein) |
| Einstellungen → Daten | Server-Adresse und API-Token, „Beitreten“ |
| Eintrag ändern | Zeile „eingetragen auf: dieses Gerät / anderes Gerät“ (siehe S4) |

Auf dem Brett selbst ändert sich nichts. Einträge von anderen Geräten
erscheinen wie eigene; Abstände und Zähler rechnen sie mit.

## 8. Später: Spuren abgleichen

Sitzungen und Ereignisse sind schon ein Protokoll aus Zeitstempeln und lassen
sich mit demselben Satz-Format abgleichen (`kind`: `track`, `session`,
`event`). Dazu kommen Fragen, die das Protokoll nicht hat: Alarme klingeln
dann auf jedem Gerät, und zwei Geräte können dieselbe Spur gleichzeitig
starten (`_closeDuplicateOpenSessions` löst das heute für den Import).
Deshalb eigenes Paket nach dem Protokoll.

## 9. Offene Punkte

| Nr. | Frage | Vorschlag |
|---|---|---|
| S1 | **„Alles bleibt lokal“** steht in `CLAUDE.md` und `README.md`. Neu: lokal, solange man nichts teilt; ein geteiltes Set geht verschlüsselt an den eigenen Server. | **umgesetzt 03.12.2026** in `CLAUDE.md`, `README.md` und im Abschnitt „Über“ der Einstellungen |
| S2 | **Ältere Einträge mitgeben?** Beim Teilen eines Sets, das schon Einträge hat. | **entschieden 03.12.2026:** beim Teilen fragen – nur ab jetzt oder heutigen Abend mitgeben (Abschnitt 2) |
| S3 | **Doppelte Personen und Sachen** nach dem Beitreten („Jacke“ lokal und „Jacke“ geteilt). | **entschieden 03.12.2026:** beim Beitreten bei gleichem Namen zuordnen (Abschnitt 2) |
| S4 | **Wer hat eingetragen?** Die Geräte-id steckt im Satz. Anzeigen? | nur im Blatt „Ändern“, nicht auf dem Brett |
| S5 | **QR-Code** für die Einladung braucht Kamera-Zugriff und ein weiteres Paket. | erst Link, QR später |
| S6 | **Datei verschlüsseln?** Sie enthält das Geheimnis und die Einträge im Klartext. | **entschieden 03.12.2026:** Klartext wie die Sicherung, Hinweis im Blatt |
| S7 | **Jemanden wieder ausladen** geht nicht, weil alle dasselbe Geheimnis haben. | **entschieden 03.12.2026:** „Teilen beenden“ löst nur das eigene Gerät; wer angelegt hat, kann die Liste auf dem Server löschen und neu einladen. Der Aufruf ist da (`SyncClient.deleteList`), eine Zeile dafür in der App noch nicht: Die App merkt sich nicht, wer angelegt hat. |
| S8 | **Hinweis auf Doppelte:** gleiche Person und Sache von zwei Geräten innerhalb einer Minute. | kein Hinweis; wer es sieht, löscht einen |

## 10. Arbeitspakete

Reihenfolge so, dass die Zusammenführung ohne Server geprüft ist, bevor der
Server dazukommt.

| Paket | Inhalt | Dateien | Fertig, wenn |
|---|---|---|---|
| S-A | **gebaut.** **Kern:** Satz-Format, Zusammenführen als reine Funktion, Geräte-id | neu `lib/core/sync/sync_record.dart`, `sync_merge.dart`; `test/core/sync/` | Tests zeigen: Reihenfolge egal, mehrfach anwenden egal, Löschen und Rückgängig, Gleichstand |
| S-B | **gebaut.** **Speicher:** Schema 3, zwei Tabellen, Journal in den Repositories; „heutigen Abend mitgeben“ (S2) und Zuordnen einer lokalen Person oder Sache auf eine geteilte (S3) als Funktionen ohne Oberfläche | `lib/core/db/tables.dart`, `app_database.dart`, `entry_repository.dart`, `people_repository.dart`, `set_repository.dart`, neu `lib/core/repo/sync_journal.dart`, `sync_repository.dart`; Tests `test/core/repo/sync_repository_test.dart`, `test/core/db/migration_test.dart` | ein geteiltes Set liefert seinen ganzen Stand als Sätze und nimmt Sätze an; ungeteilte Sets verhalten sich wie vorher; nach dem Zuordnen zeigt kein Eintrag und keine Szene mehr auf die alte Kennung |
| S-C | **gebaut.** **Datei:** senden, einlesen, beitreten per Datei; Blatt „Teilen“ mit der Frage aus S2, Blatt „Beitreten“ mit der Frage aus S3 | `lib/core/sync/sync_file.dart`, `export_service*.dart`, `lib/features/sharing/`, `set_switcher.dart`, `settings_screen.dart`; Tests `test/core/sync/sync_file_test.dart`, `test/features/sharing/` | zwei Geräte stehen nach Hin- und Rücksenden gleich; gelöschte Einträge kommen nicht zurück |
| S-D | **gebaut.** **Server:** Modul im Backend | siehe `TIKKY_SYNC_PLAN.md` in `new-helper` | dort beschrieben |
| S-E | **gebaut.** **Netz:** Verschlüsselung, Abgleich-Dienst, Auslöser, Zustand | `lib/core/sync/sync_crypto.dart`, `sync_client.dart`, `sync_service.dart`, `sync_providers.dart`; `pubspec.yaml` (`cryptography`, `http`); Tests `test/core/sync/sync_crypto_test.dart`, `sync_service_test.dart` gegen `test/support/fake_sync_server.dart` | zwei Geräte sehen Einträge des anderen innerhalb von rund zehn Sekunden; Flugmodus ein und aus verliert nichts |
| S-F | **gebaut.** **Einladung:** Link erzeugen, im Web öffnen, in der App einfügen; Server und Token in den Einstellungen | `lib/core/sync/sync_invite.dart`, `lib/app.dart`, `lib/main.dart`, `lib/features/sharing/` (`sync_settings.dart`, `invite_url*.dart`, `share_sheet.dart`); Tests `test/features/sharing/link_sharing_test.dart` | Beitreten ohne Konto mit einem Link |
| S-G | **gebaut.** **Doku und Gerätetest:** S1 umsetzen, `GERAETETEST.md` um Teilen-Menü, Datei öffnen, zwei Geräte ergänzen | `CLAUDE.md`, `README.md`, `docs/GERAETETEST.md` | – |

Die Tests laufen gegen einen nachgebauten Server. Was nur mit dem echten
Server und zwei Geräten zu sehen ist, steht in `docs/GERAETETEST.md`.
