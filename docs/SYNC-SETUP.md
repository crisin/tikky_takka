# Geteilte Sets über den Server – Einrichten und Testen

Stand: 04.12.2026. Wie der Abgleich gebaut ist, steht in
`docs/design/SYNC.md`; die Prüfliste für zwei Geräte in
`docs/GERAETETEST.md` Abschnitt 4. Hier steht, was vorher einmal
einzurichten ist.

## 1. Was schon steht

| Teil | Stand |
|---|---|
| Server | läuft: `https://backend-production-e35c.up.railway.app` (Modul `tikky-sync` im Backend von lyrics-helper) |
| CORS für die Web-App | `https://crisin.github.io` ist erlaubt (`TIKKY_ORIGINS` auf Railway) |
| Web-App | `https://crisin.github.io/tikky_takka/`, wird bei jedem Push auf `master` gebaut |
| Android | APK aus dem Workflow „Apps“. Builds vor dem 04.12.2026 kommen nicht ins Netz (fehlende Berechtigung), also einen neueren nehmen |
| iOS | TestFlight nur von Hand: `gh workflow run apps.yml -f testflight=true` |
| Windows | `flutter run -d windows` oder Release-Build |

## 2. Einmal: Zugangs-Token anlegen

Nur das Gerät, das einlädt, braucht ein Token. Wer beitritt, braucht
nichts außer dem Link.

1. Im Lyrics Helper anmelden → Einstellungen → „Verbundene Apps“ →
   „Token erstellen“. Es wird nur einmal angezeigt.
2. In Tikky Takka: Einstellungen → Daten
   - „Server für geteilte Sets“: `https://backend-production-e35c.up.railway.app`
   - „Zugangs-Token“: das Token einfügen. Danach steht dort „eingetragen“.

Beides bleibt auf dem Gerät und steht in keiner Sicherung. Im Web liegt es
im Speicher des Browsers; ein anderer Browser oder ein privates Fenster
braucht es neu.

## 3. Einladen und beitreten

1. Gerät A: Blatt „Sets“ → „Mehr“ am Set → „Teilen“ → „Mit Link
   einladen“. Der Link liegt in der Zwischenablage.
2. Gerät B, Web: Link öffnen. Die Web-App tritt bei.
3. Gerät B, App: Einstellungen → Daten → „Mit Link beitreten“ → Link
   einfügen.

Der Link enthält das Geheimnis. Wer ihn hat, liest und schreibt mit.

Ein Link aus einer App öffnet immer die Web-App auf GitHub Pages. Ein Link,
der im Browser erzeugt wurde, öffnet die Adresse, unter der die App dort
gerade läuft.

## 4. Schnelltest an einem Rechner

Zwei „Geräte“ ohne zweites Handy:

- Windows-App und Web-App im Browser, oder
- zwei Browser-Profile (jedes hat seine eigene Datenbank). Zwei Tabs im
  selben Profil sind **ein** Gerät.

Dann die Punkte aus `docs/GERAETETEST.md` Abschnitt 4 durchgehen. Statt
Flugmodus: im Browser die Entwicklerwerkzeuge → Netzwerk → „Offline“.

## 5. Gegen ein lokales Backend

Nur nötig, wenn am Server etwas geändert wird.

1. Im Ordner `new-helper` das Backend starten (Port 3001, siehe README
   dort). Die Migration `add_tikky_sync` muss eingespielt sein.
2. Web-Build ausliefern: `python tools/serve_web.py` →
   `http://localhost:5180`. Nur diese Herkunft lässt das lokale Backend
   durch; `flutter run -d chrome` läuft auf einem anderen Port und
   scheitert an CORS.
3. In der App als Server `http://localhost:3001` eintragen (mit `http://`,
   sonst nimmt die App `https://` an). Das Token kommt aus dem lokalen
   Lyrics Helper.

Die Windows-App erreicht `http://localhost:3001` ebenfalls. Android und
iOS lassen im Release-Build kein `http://` zu; für Handys den Server auf
Railway nehmen.

## 6. Wenn es nicht geht

| Meldung | Ursache |
|---|---|
| „Um per Link einzuladen, braucht dieses Gerät einen Server …“ | Server oder Token fehlt (Abschnitt 2) |
| „Der Server nimmt das Zugangs-Token nicht an.“ | Token falsch, gelöscht oder von einem anderen Server |
| „Der Server ist nicht erreichbar.“ / „Kein Netz“ | Adresse falsch, kein Netz, im Web: Herkunft nicht in `TIKKY_ORIGINS`; Android: alter Build ohne Internet-Berechtigung |
| „Der Server kennt diese Einladung nicht (mehr).“ | Liste gelöscht oder Link abgeschnitten |
| „Der Server kennt das Set nicht mehr“ | Liste auf dem Server weg; mit Token neu „Mit Link einladen“ |
| „Abgleich fehlgeschlagen“ | Server antwortet mit einem Fehler; auch bei mehr als 60 Abgleichen je Minute von einer Adresse (viele Geräte im selben WLAN) |

Server von außen prüfen:

```
curl https://backend-production-e35c.up.railway.app/health
curl -H "Authorization: Bearer <token>" https://backend-production-e35c.up.railway.app/tikky/v1/lists
```

Das zweite zeigt die eigenen Listen mit Zahl der Sätze und letztem
Abgleich. Aufräumen nach dem Test:

```
curl -X DELETE -H "Authorization: Bearer <token>" https://backend-production-e35c.up.railway.app/tikky/v1/lists/<set-id>
```

In der App gibt es dafür noch keine Zeile (`SYNC.md` S7).

## 7. Server neu aufsetzen

Falls das Backend umzieht: Variable `TIKKY_ORIGINS=https://crisin.github.io`
setzen (ohne Schrägstrich am Ende), Migrationen einspielen, `GET /health`
prüfen. Einzelheiten in `TIKKY_SYNC_PLAN.md` im Ordner `new-helper`. Alte
Einladungslinks tragen die alte Adresse und gelten dann nicht mehr.
