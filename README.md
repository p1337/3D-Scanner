# RaumScan · iOS 17+

Nativer SwiftUI-Prototyp für iPhones mit LiDAR, vorgesehen für iPhone 15 Pro Max. Noch kein bestätigter Gerätebuild. Keine Server, keine App-Abos. Die App speichert lokal. iOS-Backups können die Dokumente enthalten.

## Auf dem eigenen iPhone

Auf einem Mac mit Xcode und Homebrew im Projektordner `brew install xcodegen` und `xcodegen generate` ausführen. RaumScan.xcodeproj öffnen, unter Signing & Capabilities die registrierte Bundle-ID und das passende Team auswählen, das iPhone als Ziel wählen und Run drücken. Für diese lokale Variante reicht üblicherweise eine kostenlose Apple-ID. Entwicklermodus auf dem Gerät aktivieren. Kostenlose Profile müssen normalerweise nach sieben Tagen erneuert werden. Vor dem Löschen der App Scans exportieren.

## GitHub Actions

Den **Inhalt** des Ordners einschließlich .github ins Repository übernehmen. Push oder Pull Request startet die Swift-Tests und den unsignierten Gerätebuild. Der erzeugte Build ohne Signatur ist nicht installierbar.

Für Ad-hoc-Verteilung über GitHub ist eine Apple-Developer-Program-Mitgliedschaft nötig. Unter Settings → Environments das Environment `apple-signing` auf main beschränken, nach Möglichkeit Freigabe aktivieren. Drei Environment-Secrets direkt in GitHub setzen, niemals im Chat oder Git ablegen.

* P12_BASE64 — Apple-Distribution-Zertifikat mit privatem Schlüssel als passwortgeschützte .p12, auf dem Mac mit `base64 -i Datei.p12 | pbcopy` kopieren.
* P12_PASSWORD — Passwort dieser Datei.
* PROFILE_BASE64 — passendes Ad-hoc-Profil mit expliziter App-ID und registrierter Geräte-UDID, mit `base64 -i Datei.mobileprovision | pbcopy` kopieren.

Actions → iOS → Run workflow auf main mit sign. Die IPA aus dem Artefakt entpacken und über Apple Configurator auf dem registrierten Gerät installieren. Nur vertrauenswürdigen Code signieren. Actions-Minuten auf macOS können je nach Kontingent Kosten verursachen.

## Aufnahme und Kontrolle

1. Kamera erlauben. Standort ist optional. Bei Bedarf „Genauer Standort“ in iOS ausschalten. Der letzte frische Core-Location-Wert wird mit Zeit und horizontaler Unsicherheit in project.json gesichert. Er kann auch aus WLAN oder Mobilfunk stammen und fehlt bei nicht verfügbarer Ortung. Die Exporte enthalten keine GPS-Felder.
2. Startposition wählen, Kamera möglichst waagerecht halten. Nach „Scan starten“ definiert das erste nutzbare Bild bei stabilem Tracking den Nullpunkt am Kamerazentrum. ARKit kombiniert Kamera und Inertialsensoren. Die metrische Skalierung kommt aus ARKit und LiDAR. Im Export zeigt X nach rechts, Y horizontal in Startrichtung und Z nach oben. Kein geografisches Nord oder vermessener Höhenbezug.
3. Radius bezeichnet eine Kugel um den ersten LiDAR-Treffer in der Bildmitte auf der Oberfläche. Genug Platz für die Rückseite vorsehen. Raum deaktiviert nur diese Kugel. Maximal 5 m von der jeweiligen Kamera, nicht vom Ursprung. Langsam und mit Überlappung bewegen. Bei Unterbrechung bisherigen Scan sichern.
4. Farbige Punkte erscheinen über dem Kamerabild. Pro 1-cm-Rasterzelle bleibt der erste gültige Punkt. Maximal 750.000 Punkte, keine garantierte Zentimetergenauigkeit. Spiegel, Glas, Bewegung, wechselndes Licht und Drift können Fehler verursachen.
5. Projekt sichern und öffnen. Mit zwei Fingern zoomen und durch Ziehen drehen. Zum Prüfen drei markierte Oberflächenpunkte mit bekannten Abständen verwenden, die nicht auf einer Geraden liegen. Je zwei antippen und die drei Abstände vergleichen. Die Auswahl nimmt den vordersten Punkt nahe dem Sichtstrahl. Keine automatische Markerkennung, Neuskalierung oder Vermessungsfreigabe.
6. Breite, Höhe und Tiefe mit den beiden Grenzen einstellen. Nach Loslassen wird die Ansicht neu aufgebaut. Sichern speichert die Grenzen. Zurücksetzen und Sichern hebt den Schnitt auf. Die Exporte verwenden die aktuellen Grenzen.

## Revit

PTS als ASCII mit Punktzahl in Zeile 1, danach X Y Z Intensität R G B. Intensität ist ein Platzhalter 0. In Autodesk ReCap als Meter importieren und Spalten sowie RGB prüfen, indexieren und als RCP mit zugehörigen RCS-Dateien speichern. In Revit über Einfügen → Punktwolke mit Ursprung zu Ursprung verknüpfen. Bei mehreren Scans muss für identische Ausrichtung auch die Startpose übereinstimmen. ReCap und Revit können eigene Lizenzen erfordern. Alternativ RGB-PLY etwa in CloudCompare öffnen.

## Grenzen und Tests

Kein Gaussian Splatting, keine Speicherung von Trainingsbildern oder Kameraposen, kein RTK, keine WLAN-Rohdaten, kein direkter RCP-Writer. Eine PLY-Punktwolke ist kein trainiertes Splat-Modell.

`swiftc App/Cloud.swift Tests/main.swift -o /tmp/raumcheck && /tmp/raumcheck` prüft Auswahl, Raster, Ausschnitt, Speicherung, Achsen und Export auf dem Mac. Vor produktivem Einsatz am Gerät mit bekannten Farbfeldern, Objekt vor fernem Hintergrund, Referenzstrecke, verweigertem Standort, Projektneustart und ReCap-Import prüfen. Große Scans können beim Öffnen und Zuschneiden kurz blockieren.

## Apple und Sensoren

App ID als Explicit mit `de.p1337.raumscan` anlegen. Für diese Version keine zusätzlichen Capabilities auswählen. Kamera, ARKit, Core Location und der optionale Höhenmesser verwenden die normalen iOS-Freigaben. Der magnetische Gerätekurs bei Aufnahmebeginn und der Luftdruck mit relativer Höhenänderung sind Zusatzinformationen. Kompasswerte können in Gebäuden stark abweichen. Kein Zugriff auf WLAN-Rohdaten.

## Sicherungen

Über die Wolke einen privaten Zielordner in Dateien wählen, zum Beispiel in iCloud Drive. Automatisch sichern aktualisiert bei jedem Speichern die Kopie mit identischer Projekt-ID. Bereits vorhandene Projekte über langes Drücken einzeln sichern. Die Option Auslagern liest die geschriebene Datei vor dem lokalen Entfernen zurück. Der tatsächliche Upload kann noch ausstehen. Zur Wiederherstellung eine .raumscan-Datei auswählen. Sie wird als neues Projekt geladen. Die Datei enthält Metadaten einschließlich verfügbarer Standortdaten, Zuschnitt und die vollständige Punktwolke. Exportdateien bei Bedarf neu erzeugen.

## E57

E57 direkt in der Projektansicht exportieren. Enthalten sind XYZ in Metern mit Z nach oben und RGB. In ReCap indexieren und die RCP/RCS-Datei in Revit verknüpfen. Der Writer lässt sich mit installiertem pye57 und C++17 über `python3 Tests/e57.py` testen.

## Store

https://p1337.github.io/3D-Scanner/ wird zunächst vom Branch gh-pages bereitgestellt. Für den optionalen automatischen Store-Upload unter Settings → Pages die Quelle auf GitHub Actions umstellen und für das Environment github-pages den Release-Branch main zulassen. Der Schalter sign erzeugt nur das kurzlebige Build-Artefakt. publish signiert und veröffentlicht die IPA samt Manifest öffentlich. Die IPA enthält das eingebettete Profil mit den registrierten Geräte-IDs. Nur aktivieren, wenn die Veröffentlichung dieser Daten zulässig ist. Ad-hoc-Installation funktioniert nur auf Geräten im Profil.

## Nur mit dem iPhone einrichten

Falls bereits eine passende .p12 samt Passwort vorliegt, die vorhandene Identität wie oben nutzen. Ein .cer enthält ausschließlich das öffentliche Zertifikat.

Ohne private Schlüsselkopie zuerst bei Apple prüfen, ob eine weitere Apple-Distribution-Identität verfügbar ist. Keine bestehende Identität widerrufen. Auf [Apple-Einrichtung](https://p1337.github.io/3D-Scanner/apple.html) erzeugt Safari lokal eine PKCS#10-Anfrage und eine mit PBES2 verschlüsselte PKCS#8-Datei. Diese Seite nutzt Web Crypto, keine externen Skripte und keine Uploads. Schlüsseldatei und Passwort separat sichern. Der öffentliche Antrag (.certSigningRequest) gehört zu Apple. Für die neu ausgestellte Identität anschließend ein eigenes Ad-hoc-Profil mit der exakten App-ID und den gewünschten Geräten anlegen.

Drei Actions-Secrets im Scanner-Repository oder im geschützten Environment apple-signing hinterlegen:

* RAUMSCAN_KEY_BASE64 enthält nur den Base64-Wert der verschlüsselten .p8.enc-Datei.
* RAUMSCAN_KEY_PASSWORD enthält das eigens gewählte Exportpasswort.
* PROFILE_BASE64 enthält das aktualisierte Geräteprofil.

Bei gesetztem RAUMSCAN_KEY_BASE64 hat dieser Weg Vorrang. Beim Signieren prüft der Runner die Übereinstimmung des öffentlichen Schlüssels mit dem Zertifikat im Profil. Die temporäre Schlüsseldatei und der Schlüsselbund werden beim Beenden entfernt. Der Workflow „Apple-Profil prüfen“ benötigt kein Schlüsselmaterial und prüft die Anwesenheit der Secret-Namen sowie Typ und App-ID des Profils. Für einen End-to-End-Test in einer lokalen Entwicklungsumgebung mit Chromium, Playwright, Python und OpenSSL dient `python3 Tests/apple_setup.py`. Der Test benutzt ausschließlich Testschlüssel.
