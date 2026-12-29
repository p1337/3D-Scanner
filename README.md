# RaumScan für iPhone mit LiDAR

[**In Safari installieren**](https://p1337.github.io/3D-Scanner/) · [In Xcode öffnen](#direkt-in-xcode) · [Übungsprojekt laden](https://p1337.github.io/3D-Scanner/demo/Orbit.raumscan) · [Orbit in 3D öffnen](https://p1337.github.io/3D-Scanner/demo/Orbit.usdz) · [Sockel live anpassen](https://p1337.github.io/3D-Scanner/druck/?scan=orbit&sockel=1&v=7) · [3MF mit Sockel](https://p1337.github.io/3D-Scanner/demo/Orbit-Rund.3mf)

Kostenlose native iPhone-App ab iOS 17. Der Scan, die Bilderkennung, die Modellberechnung und der Export laufen auf dem Gerät. Die App hat kein Abo und keinen Scanserver. Für die Verteilung per Ad-hoc-Profil sind ein Apple-Entwicklerkonto und ein im Profil registriertes Gerät erforderlich. Der Store zeigt die derzeit signierte Version. Im Hauptzweig können bereits neuere Funktionen enthalten sein.

## Sofort im Browser testen

[Bei Dunkelheit](https://p1337.github.io/3D-Scanner/ansicht/?scan=dunkel) · [Farbe](https://p1337.github.io/3D-Scanner/ansicht/?scan=figur) · [Standscan](https://p1337.github.io/3D-Scanner/ansicht/?scan=stand) · [Raum](https://p1337.github.io/3D-Scanner/ansicht/?scan=raum) · [Gefälle](https://p1337.github.io/3D-Scanner/ansicht/?scan=boden)

Diese simulierten Projekte kannst du ohne Installation drehen und vermessen. Wähle **Öffnen** für eine eigene Datei im Format RAUMSCAN-2. Der Browser liest nur die Metadaten und den Punkteblock lokal. Ein Schnitt ändert die Ansicht und lässt die Datei unberührt. Bei großen Projekten ohne WebGL kann die Vorschau ausgedünnt erscheinen. Für den LiDAR-Sensor, die Nachberechnung und das Speichern von Änderungen brauchst du die iPhone-App.

## Erster Test auf dem iPhone

1. Den Store in Safari öffnen. **Installieren / Aktualisieren** antippen und die iOS-Abfrage bestätigen. Beim Aktualisieren die vorhandene App auf dem Gerät lassen. Vor dem Löschen der App wichtige Projekte sichern.
2. Unter **Optionen → Sensorcheck und Hilfe** die installierte Version prüfen. Kamera erlauben. Die Standortfreigabe ist freiwillig.
3. Ohne Kamera lässt sich das Beispiel über **Projekte → Filtermenü → Übungsprojekt öffnen** ausprobieren. Bei leerer Bibliothek gibt es dafür einen eigenen Knopf. Ab Build 11 kann man das oben verlinkte Projekt auch über **Projekte → Dateien → Projekt aus Datei laden** aus den Downloads importieren.
4. Für den ersten Scan eine Zimmerecke mit einem Möbelstück ins Bild nehmen. Über das dritte Symbol **Maske → Raum** wählen und den roten Aufnahmeknopf antippen. Langsam seitwärts bewegen. Zum Sichern auf das rote Quadrat tippen.
5. Die erste Oberfläche ist eine Vorschau. **3D-Modell berechnen** verbindet die Tiefenaufnahmen, verfeinert die Oberfläche und legt passende Fotos darüber. Mit einem Finger drehen, mit zwei Fingern zoomen. **Messen** öffnet die Messwerkzeuge. **Teilen → USDZ** erstellt ein Modell für das iOS-Teilen-Menü. Über das AR-Symbol öffnet sich die Vorschau.

**Orbit** ist ein selbst erzeugter, 364 mm hoher Spielzeugastronaut mit 23.734 Punkten und 28 simulierten RGB-D-Ansichten. An ihm lassen sich Kamerapositionen, Einzelbilder, Tiefenfusion, Splats und Druck unabhängig von Licht und Sensoren prüfen. Das Druckbeispiel hat 110 mm Motivhöhe und einen 5 mm hohen Sockel. Die Testdaten gelangen ausschließlich über das geöffnete Beispiel in die Projektliste.

**Atelier** öffnet über **Projekte → Filtermenü → Übungsraum öffnen** einen weiteren Testscan. Der Raum ist 5,20 m breit, 3,60 m tief und 2,70 m hoch. Er hat eine Tür, ein Fenster und einen Tisch. Die Grundfläche ist 18,72 m². Die Kamera befindet sich am Ursprung auf 1,45 m Höhe. Unter **Grundriss und Schnitt** lässt sich bei Z = −0,30 m durch Tür und Fenster schneiden. Die Messpunkte sind synthetisch und ausschließlich für Funktionsprüfungen geeignet.

Nach **Stopp** bleibt das Modell während der Berechnung in der Hauptansicht. Über das Menü links oben wechselst du zwischen Punkten, Oberfläche und Splats. Unter **Optionen** kannst du **Nach Stopp vollständig berechnen** einschalten. **Fototextur beim Berechnen** verwendet geeignete Farbaufnahmen. Bei unvollständiger Tiefenabdeckung baut die App die Oberfläche aus der Punktwolke auf.


### Berechnen und zurückgehen

1. Auf **3D-Modell berechnen** tippen. Bei **HD**, **Fein** oder **Max** kannst du den Aufwand ändern. **Neu berechnen** erstellt einen weiteren Stand. Die Anzeige am Modell nennt das verwendete Raster in Millimetern. Das ist keine Angabe zur Messgenauigkeit.
2. Über das **Uhrsymbol** oben öffnest du den Verlauf. Neben den Originalpunkten und der Vorschau findest du dort je nach Scan die Tiefenfusion, die geglättete Oberfläche, die Fototextur und weitere Bearbeitungen. Ein Antippen lädt den gewählten Stand. Eine neue Berechnung ab diesem Stand lässt spätere Ergebnisse bestehen.
3. **Aus Tiefenbildern neu aufbauen** richtet die ausgewählten gespeicherten Tiefenbilder nochmals aus und erzeugt eine eigenständige Kopie. Bereinigte Punkte können dabei wieder auftauchen. Zusammengefügte Scans und Standscans behalten ihre festen Kamerapositionen. Im Verlauf kannst du auch zwischen lokalen verwandten Kopien wechseln.
4. Über das Menü oben links **Einpassen** wählen, um nach dem Zoomen zum Ausgangsausschnitt zurückzukehren. Mit den diagonalen Pfeilen lassen sich die Werkzeuge ausblenden.

Die App nutzt bei der Tiefenfusion bis zu 160, 240 oder 320 Ansichten und für die Textur bis zu 64 geeignete Farbfotos. Ein gröberes Raster kann bei knappem Platz oder fehlender Abdeckung ein vollständigeres Modell liefern. Der Verlauf hält die Einstellungen und die Messdaten fest. Bei Bedarf berechnet die App das gewählte Ergebnis neu. Ein vollständiges **.raumscan**-Archiv enthält die Stände des jeweiligen Projekts. Eigenständige Kopien sicherst du separat.

Ab Version 0.26.0 berücksichtigt die automatische Berechnung bei Raumscans auch Flächen, die nur in einem der gespeicherten Tiefenbilder sichtbar sind. Dazu müssen weitere Messungen aus der laufenden Aufnahme sowohl Abstand als auch Flächenrichtung bestätigen. Mindestens ein benachbarter Messpunkt muss in drei oder mehr Bildern erkannt worden sein. Das Verfahren setzt mindestens zwei nutzbare Tiefenbilder im Projekt voraus und ergänzt keine Bereiche ohne Tiefenmessung. Maskierte, bereinigte oder zusammengefügte Projekte bleiben bei der strengeren Prüfung mit zwei gespeicherten Ansichten. Die Abdeckung zählt nur noch Punkte in der Nähe tatsächlich aufgebauter Dreiecke. Ältere Berechnungen behalten ihr ursprüngliches Verfahren.

**Optionen → Darstellung → Akzentfarbe** bietet Tiefblau, Kornblume, Salbei, Pflaume und Graphit. Die Auswahl bleibt auf dem Gerät gespeichert. Rot für Aufnahme und die Farben für die Messqualität sind unabhängig davon. [Farben vergleichen](https://p1337.github.io/3D-Scanner/demo/palette.png)

## Direkt im Sucher

Unter **Optionen → Kamera** wählst du **Automatisch** oder **LiDAR S/W**. **Ganzes Kamerabild** nutzt die vollständige Breite der Weitwinkelaufnahme. Das Sichtfeld richtet sich nach der Gerätekalibrierung. **Display füllen** beschneidet das Bild seitlich. Die vier Symbole öffnen jeweils eine Einstellung. Erneut auf das Symbol oder daneben tippen, um den Regler einzuklappen.

* **Qualität** lässt alle Messungen, mindestens mittlere oder nur hohe LiDAR-Vertrauenswerte zu. Beim direkten Sensorzugriff ohne Vertrauenskarte steht hier die Glättung.
* **Reichweite** begrenzt die Entfernung zur Kamera auf 0,3 bis 5 m. Flächen außerhalb werden vor dem Start abgedunkelt. Die Positionsermittlung kann für mehr Halt auch weiter entfernte Konturen nutzen.
* **Maske** trennt den Raum, ein anvisiertes Objekt oder eine Person. Die Personenerkennung braucht das Kamerabild und ausreichend Licht. Bei fehlender Personenmaske wartet RaumScan.
* **Punktabstand** reicht von 5 bis 50 mm. 5 mm ist das feinste Speicherraster. Messgenauigkeit und Detail hängen auch vom Abstand und von der Oberfläche ab.
* **Während der Aufnahme** reicht die Farbe von blassem Lavendel bei groben Messungen bis zu Violett auf bestätigten Flächen. Das Auge schaltet die Abdeckung um. Unter den drei Punkten findest du Aufnahmeinformationen und die Anzeigen **Qualität**, **Tiefe** und **Flächen**. Die Stabilisierung richtet den Farbverlauf am letzten Tiefenbild aus und lässt verdeckte oder ungemessene Bereiche frei. Gespeicherte Farben bleiben unverändert.
* **Bei einer zweiten Annäherung** vergleicht RaumScan die Tiefe mit der bisherigen Punktwolke und korrigiert kleine Versätze bei ausreichender Überlappung. Widersprechen mehrere zuverlässigere Nahmessungen einer groben Schicht, kann diese aus dem erneut gesehenen Bereich verschwinden. Verdeckte Bereiche bleiben stehen. Große Trackingfehler sind weiterhin möglich.
* **Rückseiten ausblenden** blendet in der Punktvorschau Rückseiten aus. So siehst du von außen die gegenüberliegende Innenwand. Zum Prüfen beider Seiten schaltest du die Option aus. Gespeicherte Messpunkte bleiben erhalten. Bei älteren Raumscans wird die Blickrichtung geschätzt.

## Im Dunkeln scannen

Ein [simulierter Tiefenscan](https://p1337.github.io/3D-Scanner/demo/Dunkel.raumscan) mit 156.245 Punkten und fünf Tiefenbildern lässt sich über **Projekte → Dateien → Projekt aus Datei laden** einlesen. Ist die automatische Sicherung aktiviert, heißt der Menüpunkt **Auto**.

* **Optionen → Kamera → LiDAR S/W** wählen, rechts oben bei Bedarf die Taschenlampe einschalten. Nahe Flächen erscheinen hell, entfernte dunkel. Die Vorschau schattiert lokale Flächenneigungen. Der gespeicherte Tiefenwert bleibt metrisch.
* Im Modus **Auto** wertet die App die Kamerahelligkeit aus. Bei schwachem Licht zeigt sie ein Tiefenbild. Bleibt die Tiefe bei Dunkelheit aus oder liefert die Kamera keine Bilder, kann sie vor Scanbeginn zum direkten LiDAR-Zugriff wechseln. **Auto** schaltet zurück zur Kamera mit Farbaufnahme.
* Für einen stabilen geometrischen Abgleich langsam um eine Ecke oder ein Objekt mit mehreren Kanten gehen. Eine glatte Wand allein bestimmt die Bewegung längs der Wand nicht eindeutig. Bei zu wenig Struktur verwirft die App den neuen Standpunkt. Zum zuletzt erfassten Bereich zurückkehren.
* Bleibt die Anzeige schwarz, den Abstand im Bereich von 20 cm bis 5 m prüfen. Stark reflektierende, transparente oder infrarotabsorbierende Oberflächen können unbrauchbare Tiefen liefern. Unter **Optionen → Sensorcheck und Hilfe** stehen Auflösung, gültige Messungen pro Bild, Kalibrierung und Bewegungsdaten. **Sensorstatus teilen** erstellt nur einen Text mit Betriebsdaten.
* Ein Wechsel des Aufnahmesystems während eines Scans ist gesperrt. Bei Unterbrechungen den bisherigen Scan sichern. Die Glättung von Tiefenmessungen und die Bewegungsverfolgung ersetzen keine extern vermessenen Referenzen.

**Sensorcheck** lässt sich auch mit einem Tipp auf den abgedunkelten Startknopf öffnen. Die Zahl der gültigen Punkte stammt aus der gesamten Tiefenkarte. Ein kleineres Raster von Stichproben unterscheidet zu kurze, zu lange, fehlende und von ARKit als unsicher markierte Entfernungen. Der direkte Sensor liefert keine separate ARKit-Vertrauenskarte. Bei fehlender Kalibrierung bleibt die unkalibrierte Vorschau sichtbar, bis ein räumlich auswertbares Bild eintrifft. Die Kurzinfos zu Dunkelheit, Standscan, Druck und Revit sind offline lesbar.

**Optionale Scanübersicht** zeigt eine verteilte Stichprobe von bis zu 24.576 bereits erfassten Punkten. Zum Drehen wischen, zum Zoomen zwei Finger verwenden und zum Zurücksetzen doppelt tippen. Unter **Optionen → Scanübersicht anzeigen** lässt sie sich einblenden und zwischen 3D und Draufsicht umstellen. Die Vorschau verändert weder die erfassten Punkte noch den Ursprung. Bei langen Aufnahmen im Raummodus kann die separat einstellbare Rasteranpassung die gespeicherte Punktwolke vergröbern.

### Standscan ab Build 17

1. **Optionen → Kamera → LiDAR S/W**, dann **Maske → Raum** wählen. Unter **Optionen** den **Standscan** einschalten. Die Kamera möglichst über dem Drehpunkt eines Stativs positionieren und den roten Knopf drücken.
2. Langsam am selben Ort drehen. Die Anzeige zählt 24 horizontale Richtungen. Zusätzlich höher und tiefer zielen, um Boden und Decke zu erfassen. Die 24 Richtungen sind keine Garantie für eine lückenlose Oberfläche.
3. Der Ursprung bleibt fest. Das Gyroskop und die gravitationskorrigierte Lage liefern die Drehung. Stimmen überlappende Tiefenbilder nicht überein, wartet die App auf die letzte passende Ansicht. Seitliche Bewegung vor einer glatten Wand ist nicht immer erkennbar. Beim Gehen den Standscan ausschalten.
4. Eine Kameratrennung oder der Wechsel in den Hintergrund pausiert den Scan. Vor **Weiter** zur letzten erfassten Position zurückkehren. Falls die Zuordnung ausbleibt, den bisherigen Scan sichern und später mit einem weiteren Projekt verbinden.

Unter **Optionen → LiDAR-Glättung** sind **Auto**, **Glatt** und **Ohne** verfügbar. Glättung füllt einzelne Lücken, kann aber Kanten bei Bewegung verwischen. **Auto** versucht es vor dem Start bei dauerhaft zu wenigen gültigen Messpunkten mit dem ungeglätteten Signal.

## Maßstab, Ausrichtung und Reichweite

Bei **Raum** sucht die App nach Stopp einen ausreichend großen Boden und geradlinige Wände. Wenn die Messungen eindeutig sind, setzt sie den Boden im Punktwolkenexport auf **Z = 0** und dreht die horizontalen Achsen parallel zu den stärksten Wandrichtungen. Die Startkamera bleibt als Referenz erhalten. **Werkzeuge → Scanqualität** zeigt die Höhe über dem erkannten Boden an. Für einen festen Ursprung an der Startkamera unter **Optionen → Projektdaten** die automatische Ausrichtung ausschalten. Beim Standscan und bei Objekten bleibt der Startbezug erhalten.

**Werkzeuge → Ausrichten** erlaubt die Korrektur von Hand. Wähle **Wand**, **Boden** oder **Standfläche** und tippe mitten auf die gewünschte Fläche. RaumScan passt eine Ebene an benachbarte Messpunkte an. Mit **Drehen** kannst du den Winkel fein einstellen. Über das Menü kannst du das Modell horizontal zentrieren oder zu den Achsen bei Scanstart zurückkehren. **Als Kopie sichern** übernimmt die neue Ausrichtung und die zugehörigen Bildpositionen in ein eigenes Projekt. Das [ausgerichtete Atelier](https://p1337.github.io/3D-Scanner/demo/Atelier-Z0.raumscan) hat Z = 0 am Boden und die Kamera 1,45 m darüber. Die Ausrichtung ist lokal, ohne geodätischen Höhenbezug. Die Reichweite gilt ab der jeweiligen Kamera, maximal 5 m.

Im **Objekt**-Modus setzt der erste Treffer in der Bildmitte den Mittelpunkt einer Kugel mit 0,5 m, 1 m oder 2 m Radius. Genug Platz für die Rückseite vorsehen. Bei Licht kann Apple Vision das anvisierte Objekt zusätzlich freistellen. Im Modus **Raum** entfällt diese Kugel. Die optionale Karte zeigt den zurückgelegten Weg, den Ursprung und beim Objekt die besuchten Blickrichtungen. Die Sektoren sagen nichts über verdeckte Flächen aus.

Die metrische Geometrie kommt von LiDAR und Kamerakalibrierung. **Maßstab prüfen** vergleicht zwei bis drei Referenzpunkte oder geschätzte Mittelpunkte gleich großer Kugeln. Für drei Referenzen ein möglichst großes Dreieck bilden, alle drei bekannten Strecken in Millimetern eintragen und den Restfehler prüfen. Alternativ eindeutige Würfelecken als Punkte auswählen. Eine Kopie erhält genau einen Skalierungsfaktor um den unveränderten Ursprung. Lokale Verformungen durch Drift bleiben bestehen. Die Rasterweite beschreibt die Speicherung und ist keine Genauigkeitsgarantie.

### Übung mit drei Kugeln

[3D-Ansicht im Browser](https://p1337.github.io/3D-Scanner/ansicht/?scan=kugeln) · [Übungsprojekt](https://p1337.github.io/3D-Scanner/demo/Kugeln.raumscan) · [Anleitung und Maßzeichnung](https://p1337.github.io/3D-Scanner/demo/Referenz.pdf) · [Druckplatte 3MF](https://p1337.github.io/3D-Scanner/demo/Referenz.3mf) · [STL einzeln im ZIP](https://p1337.github.io/3D-Scanner/demo/Referenz-STL.zip)

In **Maßstab prüfen → 3 Referenzen → Kugelmitten** den Durchmesser 100 mm wählen. Vorne mittig A (orange), B (mint) und C (rosa) antippen. Die Sollmaße lauten A–B 800 mm, A–C 600 mm und B–C 1000 mm. Für die geometrisch simulierten 20.964 Punkte ergibt sich der Faktor 1,000. Das Lineal im Browser trifft Oberflächenpunkte. Die Schätzung der Kugelmitten erfolgt in der App.

Für einen physischen Aufbau die Druckplatte dreimal drucken. Sie enthält eine Kappe, das Unterteil mit Standfuß und einen Zentrierstift. Gedruckt wird bei 100 % mit beiden flachen Klebeflächen auf dem Druckbett. Das Modell ist digital auf geschlossene Volumenkörper, Abmessungen und Abstände geprüft. Drucktoleranzen, Passung und optisches Verhalten des Filaments sind am Gerät zu prüfen. Für den echten Scan die tatsächlich gemessenen Abstände und den gemessenen Durchmesser verwenden.

## Bilder und Nachberechnung

In den Optionen 1, 2 oder 4 Aufnahmen je Sekunde als Obergrenze wählen oder **Manuell** wählen. Über die zusätzliche Kamerataste im Sucher lässt sich bei stabiler Position ein Bild gezielt sichern. Bei direktem LiDAR erhält man ein Tiefenbild als PNG. Im Menü **Auswahl** der Galerie können ähnliche Blickrichtungen zusammengefasst werden. Manuelle Bilder bleiben bei dieser Auswahl erhalten. Die erste Auswahl lässt sich vor der Neuberechnung rückgängig machen. Bei Wärme oder ausgelastetem Bildencoder kann die tatsächliche Rate niedriger sein. Für den Live-Scan werden davon unabhängig mehr Tiefenbilder verarbeitet. Bis zu 750.000 Punkte sind im Arbeitsspeicher vorgesehen. Wenn **Raster für große Räume anpassen** aktiviert ist, vergrößert sich der Abstand bei Bedarf schrittweise bis 80 mm. Jede verbleibende Messung behält Position und Farbe. Die gesicherten Tiefenbilder behalten ihre Auflösung. Über die Einzelbilder lässt sich ein kleinerer Bereich mit feinerem Raster berechnen.

* **Einzelbilder** öffnet die Galerie. Ein Bild antippen, um es separat zu teilen und lokal Motive, Text oder Barcodes zu erkennen. Übernommene Begriffe sind in der Projektliste durchsuchbar.
* **Berechnen** erzeugt eine eigene Punktwolke aus ausgewählten Aufnahmen. Punktabstand, Messqualität, Tiefenkanten, Objektmaske und Zuschnitt sind einstellbar. Neu berechnete Kopien behalten die ursprünglichen Bilder für weitere Bearbeitungen.
* **3D-Modell** erstellt eine schnelle farbige Oberfläche aus den Punkten. **Tiefenfusion** integriert bis zu 160 zeitlich verteilte RGB-D-Bilder in ein Distanzfeld (TSDF). Jede rekonstruierte Stelle benötigt mindestens zwei Beobachtungen. Die zuletzt berechnete Oberfläche wird für den Modellexport verwendet. Bei wenig Überlappung die schnelle Oberfläche wählen.
* **Fototextur berechnen** steht nach der Oberflächenberechnung im Modell zur Verfügung. Die App prüft die Kamerawinkel und Sichtbarkeit anhand von bis zu 64 gespeicherten RGB-D-Aufnahmen. Sie überträgt die Kamerafotos auf eine Textur mit bis zu 4096 × 4096 Pixeln. Für fehlende Bereiche gelten die gemessenen Punktfarben. Der angezeigte Anteil zählt Dreiecke, keine Quadratmeter. Einzelne Nähte können bei unterschiedlichen Belichtungen oder Positionsfehlern sichtbar werden. Erzeugte Oberflächen und Texturen bei Bedarf exportieren. Beim erneuten Öffnen können sie aus den Originaldaten rekonstruiert werden.
* **Punkte bearbeiten** entfernt automatisch eine untere Auflagefläche oder eine angetippte, leicht geneigte Ebene. **Objekt** behält eine zusammenhängende Punktgruppe. Unter **Inseln** wählt man die Mindestzahl verknüpfter Punkte. **Radierer** entfernt die Punkte in einem einstellbaren 3D-Radius. Bis zu zwölf Schritte lassen sich zurücknehmen. **Als Kopie sichern** erhält das Original. Wer später aus den vollständigen Einzelbildern neu rechnet, kann dabei manuell entfernte Bereiche wiederherstellen.
* **Splats** erzeugt aus der lokalen Oberflächengeometrie anisotrope 3D-Gaußverteilungen. Bei passenden Kamerabildern optimiert die App Farbe und Deckkraft anhand der Bildfehler. Positionen und Form bleiben in der Optimierung fest, Farben sind unabhängig vom Blickwinkel. Das Vorschaufenster rendert mit Metal. Die Regler für Größe und Hintergrund ändern nur die Anzeige.
* **Breite, Höhe, Tiefe** begrenzen den sichtbaren Ausschnitt. Die zwei Regler legen je Achse Unter- und Obergrenze fest. **Sichern** merkt sich die Grenzen. **Zurücksetzen** und **Sichern** hebt den Zuschnitt wieder auf.

### Wenn das Originalfoto schwarz bleibt

**Einzelbilder → Bild → Auto** zeigt bei gespeicherten Aufnahmen im Dunkelmodus die schattierte LiDAR-Tiefenkarte. Über **Original** und **Tiefe** kannst du beide Ansichten vergleichen. Die App verändert die JPEGs dabei nicht. [Schwarzes Testfoto mit gespeicherten Tiefen](https://p1337.github.io/3D-Scanner/demo/Licht-aus.raumscan)

Unter **Motiv freistellen** ein Bild mit einer gut erkennbaren Fläche wählen und die Fläche antippen. Im Modus **Auto** wertet die App bei Farbfotos zusätzlich die Vordergrundmasken von Apple Vision aus. **Nur Tiefe** verfolgt zusammenhängende Flächen anhand ihrer Tiefensprünge. Bei sich berührenden Objekten können angrenzende Bereiche mit ausgewählt werden. Mit **Radius** begrenzt du die Entfernung vom gewählten Punkt und mit **Dahinter** die Tiefe hinter der ausgewählten Oberfläche. Prüfe die Vorschau in 3D. Die neue Kopie enthält die vollständigen Bilder und zusätzliche Masken für die Neuberechnung. Das ursprüngliche Projekt bleibt erhalten.

### RGB-D nach Open3D übertragen

**Einzelbilder → Export → 16-Bit-Tiefe und RGB als PNG** erstellt pro aktiver Aufnahme ein ausgerichtetes RGB-Bild, eine 16-Bit-Tiefe in Millimetern entlang der optischen Achse und eine 8-Bit-Karte der Messqualität. Null bedeutet ungültig. Werte 1 und 2 stehen für mittleres und hohes Vertrauen, 3 für fehlende Qualitätsangaben. In `cameras.json` stehen Brennweiten und Hauptpunkt in Pixeln sowie die Transformation aus dem Kamerasystem von OpenCV ins Projekt mit Z nach oben. Der Wert `depth_scale` berücksichtigt eine eventuelle Maßstabskorrektur pro Aufnahme.

[Beispielarchiv mit 28 Ansichten](https://p1337.github.io/3D-Scanner/demo/Orbit-RGBD.zip)

```sh
python3 -m pip install open3d opencv-python-headless numpy
python3 Scripts/rgbd_open3d.py Orbit-RGBD.zip Orbit-Messungen.ply
```

Der Konverter gibt jede gültige Beobachtung in Projektmetern aus. Mehrfach erfasste Oberflächen enthalten so mehrere Punkte. Das Beispiel ergibt 200.682 Beobachtungen. Die Umrechnung nach 16 Bit rundet den Tiefenwert auf Millimeter. Die tatsächliche Sensorgenauigkeit ist davon unabhängig. Die Bilder beachten Zuschnitt und Tiefenmasken. Mit dem Radierer entfernte Punkte und in einem separaten Fotoexport geschwärzte Bereiche können weiterhin in den Messdaten enthalten sein.

## Fotos messen, durchsuchen und für die Weitergabe vorbereiten

* **Einzelbilder → Bild → Im Bild messen** arbeitet mit der gespeicherten Tiefe pro Aufnahme. Zwei Punkte liefern die räumliche Strecke. Wähle weitere Punkte für eine Kette oder eine ebene Fläche. Die Pfeile wechseln das Bild. Die Messpunkte bleiben im selben Koordinatensystem und werden bei Verdeckung ausgeblendet. Die 2×-Ansicht vergrößert den Bereich um den letzten Punkt. **Sichern** legt das Ergebnis unter **3D messen** ab. Ein Tiefensprung oder die Kante eines dünnen Objekts kann zur Ablehnung der Messung führen. Gespeicherte Einzelbilder enthalten auch Teile, die man anschließend aus der Punktwolke gelöscht hat.
* **Einzelbilder → Fotos lokal durchsuchen** wählt bis zu 8, 24 oder 64 unterschiedliche Ansichten aus den markierten Farbfotos. Apple Vision klassifiziert Szenen und einzelne Motive und kann Schrift und Codes lesen. Es kann Bereiche übersehen und Begriffe falsch zuordnen. Reine S/W-Tiefenbilder werden übersprungen. Sucheingaben und die Ergebnisliste bleiben während der Suche im Arbeitsspeicher. Ein als Suchbegriff oder benannter 3D-Punkt übernommener Treffer wird im Projekt gesichert und kann in dessen Sicherung gelangen. Der Punkt bezeichnet eine sichtbare Oberfläche im Rahmen. Die Koordinaten vor der Weiterverwendung prüfen.
* **Einzelbilder → Export → Fotos schwärzen** sucht auf dem iPhone nach Gesichtern, Schrift und Codes. Eigene Rechtecke lassen sich ziehen. Unter **Entfernen** einzelne Flächen antippen. Jede Änderung hebt die Freigabe des Bildes für den ZIP-Export auf. Nur über **Geprüft ins ZIP** ausgewählte Aufnahmen werden als neu kodierte JPEGs mit bis zu 4.096 Pixeln Kantenlänge geteilt. Auch eine einzelne Kopie lässt sich separat teilen. Die automatisch erkannten Bereiche sind Vorschläge, keine Garantie für Anonymität. Prüfe auch Spiegelungen und Hintergründe.
* **Wichtig für den Datenschutz** – Schwärzungen gelten nur für diesen Fotoexport. Originalbilder, vollständige Projektdateien, Rohdatenpakete, Farben der Punktwolke, Texturen und Videos können weiterhin Personen und Beschriftungen zeigen. Das ZIP mit geprüften Kopien enthält keine Kamerapositionen, GPS-Koordinaten oder Tiefendaten.

## 3D messen und mehrere Scans verbinden

* **3D messen** öffnet die Ansicht im Vollbild. Mit einem Finger die Perspektive drehen, mit zwei Fingern zoomen. **Oben**, **Vorne** und **Rechts** verwenden parallele Projektion. Über das Ansichtsmenü lassen sich Höhenfarben, Punktgröße und Drahtgitter einstellen. **AR** unter dem Modell öffnet die erstellte USDZ-Datei in Apple Quick Look.
* Für eine Strecke zwei Messpunkte antippen. Ab drei Punkten berechnet RaumScan auch Winkel und für ebene, nicht überschneidende Konturen die eingeschlossene Fläche. Die horizontale Projektion einer geneigten Fläche kann kleiner sein. Im Modellmodus treffen Markierungen die ursprünglichen Messpunkte. Bis zu 48 Messketten mit je 100 Punkten bleiben im Projekt erhalten. **Liste und Export** gibt ausgewählte oder alle Maße als CSV oder 3D-DXF aus.
* **Scans verbinden** öffnet den Vergleich mit einem zweiten Projekt. Drei bis sechs markante, möglichst weit auseinanderliegende Punkte in beiden Scans in derselben Reihenfolge auswählen. Mindestens drei Punkte müssen ein Dreieck aufspannen. Alternativ Kugelmitten mit bekanntem Durchmesser verwenden. Die Ausrichtung ändert keinen Maßstab. Prüfe diesen vorher mit **Maßstab prüfen**.
* Beim automatischen Verfeinern werden nahe überlappende Oberflächen abgeglichen. Die App verwirft Änderungen, die zu weit von den Marken abweichen. Die mintfarbene und orangefarbene Überlagerung vor dem Speichern aus mehreren Blickwinkeln kontrollieren. Die neue Kopie behält Koordinatensystem und Standort des ersten Projekts. Auf Wunsch werden auch die unbeschnittenen Einzelbilder beider Projekte samt Kamerapositionen übernommen. Die Originalprojekte bleiben erhalten.

## Grundrisse, Schnitte und Maße

Mit **Grundriss und Schnitt** entsteht ein horizontales oder vertikales Schnittband aus dem aktuell sichtbaren Teil der Punktwolke. Das Schnittmaß bezieht sich auf den lokalen Kameranullpunkt. Die grauen Punkte zeigen örtlich zusammengefasste Messungen. Türkise Linien sind Vorschläge aus einem geometrischen Ausgleich. Eine Kante kann auch ein Schrank oder eine Tischplatte sein. Überprüfe Kanten und Öffnungen am Original.

1. Zwischen **Grundriss**, **Vorne** und **Seite** wählen. Höhe und Breite so einstellen, dass die gesuchten Kanten gut sichtbar sind.
2. In der 2D-Ansicht zoomen und verschieben. Mit aktivem **Einrasten** werden erkannte Ecken, Endpunkte oder nahe Messpunkte bevorzugt. Durch Antippen entsteht eine Messkette. **Fläche schließen** zeigt Umfang und Fläche in der Schnittebene.
3. Über **Sichern** eine benannte Ansicht mit Messung im Projekt ablegen. Bis zu 48 Schnitte bleiben in der Projektsicherung erhalten. Eine Maßstabskorrektur passt sie mit an. Gesicherte Ansichten beziehen sich auf das Koordinatensystem des Projekts. Liegt ein Schnitt außerhalb eines neuen Zuschnitts, zuerst den Zuschnitt zurücksetzen.
4. Über das Teilen-Symbol maßstäblich als A4-PDF exportieren. Für den angegebenen Maßstab mit 100 % ohne Seitenanpassung drucken. Als Bild wird ein PNG erzeugt.
5. Die DXF-Datei enthält Meter. **Flach** legt die Projektion in Z = 0 ab. **Im 3D-Projekt** erhält die Lage im gemeinsamen System der Punktwolke und projiziert alle Punkte auf die Schnittebene. Die Layer RS_POINTS, RS_EDGES, RS_MEASURE und RS_ORIGIN trennen Projektionspunkte, erkannte Linien, Messkette und Projektnullpunkt.

## Flächen prüfen

Über **Projekte → Filtermenü → Übungsfläche öffnen** die synthetische Fläche „Gefälle“ laden, dann **Fläche prüfen** wählen. Die 46.565 Punkte enthalten 2 % Neigung, eine 42 mm hohe Erhebung und eine Lücke. [Beispielprojekt](https://p1337.github.io/3D-Scanner/demo/Gefaelle.raumscan) · [PDF mit Gefälle](https://p1337.github.io/3D-Scanner/demo/Gefaelle.pdf) · [PDF mit Ausgleichsebene](https://p1337.github.io/3D-Scanner/demo/Ausgleich.pdf).

* **Boden** und **Decke** suchen eine häufig belegte Höhenlage. Bei Hindernissen die Punkte vorher zuschneiden. Mit **3 Punkte** eine Wand oder beliebige Fläche durch drei möglichst weit auseinanderliegende Messpunkte markieren.
* **Waagerecht** und **Lotrecht** zeigen die Abweichung von einer horizontalen oder vertikalen Ebene. **Ausgleich** passt eine Ebene robust an die erfassten Messfelder an. So wird z. B. eine lokale Erhebung auf einer Rampe sichtbar. Mit **Durch 3 Punkte** dienen die gewählten Marken selbst als Bezug.
* Raster, Messbereich und Farbskala sind unabhängig einstellbar. Pro belegtem Feld wird ein mittlerer gemessener Punkt ausgewertet. Dunkle Lücken werden nicht aufgefüllt. Einen Bereich antippen, um Messwerte zu lesen, oder die Abweichungen in 3D ansehen.
* PDF, CSV und E57 verwenden dieselbe Auswahl. Der Farbbereich kann die Darstellung begrenzen. Die numerischen Werte bleiben vollständig. Koordinaten in Metern mit Z nach oben, Abweichungen in Millimetern. Das Vorzeichen folgt der im Bericht beschriebenen Normalen.
* Gegenmessung vor Ort erforderlich. Anzeige in Millimetern bedeutet keine Millimetergenauigkeit des Sensors. Fehler durch Drift, Material, Licht und Möbel im Messbereich sind möglich. Die Auswertung eignet sich zur Orientierung und ist kein Nachweis für eine Bauabnahme.

## Zwei IFC4-Exporte

* **Teilen → Weitere 3D-Formate → IFC4 · 3D-Referenz für BIM** erzeugt ein trianguliertes Referenzobjekt aus der aktuellen Oberfläche. Die Farbe jeder Fläche stammt aus den Punktfarben. IFC-Programme können die Farbtabelle ignorieren. Eine Fototextur ist in USDZ, GLB und OBJ verfügbar.
* **Grundriss und Schnitt → Grundriss → Umriss schließen → Wände und Öffnungen** erzeugt einen Innenraum mit ebenem Boden, konstanter Höhe und optionalen Wänden. Bodenhöhe relativ zum Ursprung und lichte Höhe prüfen. Wandstärke in Metern nach außen eingeben. 15 cm sind ein Startwert. Ein Innenscan allein kann die Wandstärke nicht messen.
* Unter **Öffnungen** eine Wand wählen oder **Öffnungen suchen** antippen. Vorschläge einzeln bestätigen und Breite, Höhe, Brüstung und Abstand zum Wandanfang prüfen. Fehlende Messungen an Glas oder hinter Möbeln können wie Öffnungen aussehen. Öffnungen werden als Aussparungen erzeugt. Türblätter und Rahmen sind keine Messdaten.
* Als IFC4 exportieren oder **Übernehmen** wählen und den Grundriss sichern. Die Parameter werden mit der Ansicht gespeichert. [Atelier mit Öffnungen](https://p1337.github.io/3D-Scanner/demo/Atelier.raumscan) und [IFC-Beispiel](https://p1337.github.io/3D-Scanner/demo/Atelier-BIM.ifc) verwenden denselben Ursprung. Die zwei Öffnungen im Beispiel messen 0,90 × 2,12 m und 1,82 × 1,34 m. Der Innenraum umfasst 50,544 m³. Den Export als IFC verknüpfen und die Lage kontrollieren.

## Export für Revit und andere Programme

| Ziel | Format und Bezug |
| --- | --- |
| Autodesk ReCap und Revit | E57 mit RGB oder ASCII-PTS mit XYZ, Intensitätsplatzhalter 0 und RGB. Meter, Z nach oben |
| BIM-Referenz oder Raum | IFC4 mit Dreiecksnetz oder Wänden, Öffnungen und Raumvolumen. Meter, Z nach oben |
| CloudCompare | RGB-PLY oder E57, Meter, Z nach oben |
| Apple Quick Look und AR | USDZ mit Farbtextur, Meter, Y nach oben |
| 3D-Austausch | GLB (glTF 2.0) oder ZIP mit OBJ, MTL und PNG. Meter, Y nach oben |
| Schnitte | DXF in Metern, A4-PDF mit Maßstab oder PNG |
| Video | H.264 im MP4, 30 Bilder/s, Filmstudio bis 4K oder direkte 360°-Drehung |
| Gaussian Splatting | Binäre Gaussian-PLY mit Z nach oben oder SPLAT mit 32 Byte je Element. Die hohen SH-Koeffizienten der PLY sind null |
| 3D-Druck | 3MF mit Millimeterangabe oder binäres STL mit Zahlenwerten in Millimetern, Z nach oben |
| Eigene Nachberechnung | ZIP mit separaten Bildern, optional RGB-D-Rastern, Kalibrierung und Posen. Für Farbbilder zusätzlich transforms.json im Nerfstudio-Format |

**Beispieldaten** für denselben Ursprung gibt es als [Projekt](https://p1337.github.io/3D-Scanner/demo/Atelier.raumscan), [E57](https://p1337.github.io/3D-Scanner/demo/Atelier.e57), [3D-Schnitt](https://p1337.github.io/3D-Scanner/demo/Atelier-3D.dxf), [Messpunkte](https://p1337.github.io/3D-Scanner/demo/Atelier-Masse.dxf), [CSV](https://p1337.github.io/3D-Scanner/demo/Atelier-Masse.csv) und [PDF](https://p1337.github.io/3D-Scanner/demo/Atelier.pdf). Der Nullpunkt liegt 1,45 m über dem Boden. Die Tür misst 90 cm. Das vorab ausgefüllte Download-Projekt enthält einen Schnitt und zwei 3D-Messungen.

**Revit** verknüpft indexierte Punktwolken. Zuerst E57 in Autodesk ReCap mit der Einheit Meter importieren und indexieren. Das RCP-Projekt und den Ordner mit den RCS-Dateien zusammen aufbewahren. Anschließend in Revit **Einfügen → Punktwolke → Ursprung zu Ursprung** verwenden. Bei mehreren Aufnahmen müssen die Koordinatensysteme vorher zueinander ausgerichtet werden. Die Autodesk-Produkte können eigene Lizenzen erfordern.

### Vom Einzelobjekt zum Druck

[In Safari selbst berechnen](https://p1337.github.io/3D-Scanner/druck/) · [Mit Orbit testen](https://p1337.github.io/3D-Scanner/druck/?scan=orbit&sockel=1&v=7) · [Vier geprüfte Dateien](https://p1337.github.io/3D-Scanner/#druckmodell)

1. Das Objekt von allen Seiten erfassen. Boden und Umgebung freistellen und die Standfläche nach unten ausrichten. Beim Drucken bleibt der größte zusammenhängende Körper.
2. In der App ab 0.28.0 das **Zahnrad rechts neben Berechnen** öffnen. **Löcher schließen** aktiviert das Druckmodell. **Runder Sockel** schließt die Oberfläche automatisch. Beim Abschalten bleibt die Figur geschlossen.
3. **Motivhöhe** prüfen und bei Bedarf in Millimetern eingeben. Ab 0.29.3 richtet sich der Vorschlag beim ersten Öffnen nach dem sichtbaren Ausschnitt und ist auf 180 mm begrenzt. Die Motivhöhe bleibt beim Ändern des Sockels gleich.
4. Unter **Größe & Dicke** ab 0.30.0 oder am Sockelsymbol im Browser den runden Sockel direkt am Modell einstellen. **Konturfaktor** bezieht sich auf den kleinsten Kreis um den Schatten in Draufsicht. Die Untergrenze richtet sich nach der Auflagefläche, die Obergrenze ist 2,5×. **Dicke** erhöht das Gesamtmaß um 1 bis 30 mm. Zurücksetzen stellt 1,5× und 5 mm ein. „Ohne Sockel“ entfernt die Scheibe.
5. **Berechnen** antippen. Das fertige Modell lässt sich drehen und direkt als **3MF** oder **STL** teilen. Der Verlauf merkt sich Ausschnitt, Druckeinstellungen und Farben. Die Messdaten und das Fotomodell behalten ihren Maßstab.

In Safari genügt **Teilen → RaumScan-Projekt teilen → Nur sichtbare Punkte und Farben → In Dateien sichern**. Alternativ funktionieren **Teilen → PLY · RGB** und **PTS · ReCap / Revit** aus RaumScan. Beide enthalten nur Punkte und Farben. Für den ursprünglichen Punktabstand wähle das Projekt. Das Druckwerkzeug akzeptiert auch vollständige Projekte und die kompakte RaumScan-Diagnose als ZIP oder binäres PLY. Es liest nur die ersten zwei Projektblöcke und lädt keine Scans hoch. Die Website verwendet denselben C++-Code für die geschlossene Oberfläche, die Topologieprüfung und beide Dateiformate. Über die Maßangabe lassen sich die Farben des 3MF ändern.

Ab 0.30.1 prüft RaumScan nach dem Glätten, ob das Motiv noch zusammenhängt. Falls eine dünne Verbindung abreißt, verwendet es dort die belegten Zellen vor dem Glätten. Der Sockel wird erst danach angepasst. Prüfe dünne Griffe, freistehende Teile und nicht erfasste Seiten in der Vorschau. Auch ein geschlossenes Druckmodell kann unvollständig sein.

Beim Öffnen der Sockelvorschau nutzt die App ab 0.30.2 die bereits nach Farbe sortierten Dreiecke. Die Kamera berücksichtigt beim Einpassen den größten möglichen Sockel. Wenn du einen Regler verschiebst, bleibt dein Blickwinkel erhalten. Mit dem Symbol oben rechts passt du die Vorschau wieder ein.

**Querschnitt** zeigt waagerechte Schnitte direkt aus dem Druckmodell. In der App ab 0.29.0 die Maßzeile antippen. Im Web nach dem Antippen der Maße „Querschnitt“ wählen. „Sockel“ schneidet auf halber Sockelhöhe, „Kontakt“ 0,1 mm über der Auflagefläche. Die gestrichelte Linie markiert den Rand des Sockels. Innenaussparungen zählen bei der Fläche negativ. Das Bild zeigt die Geometrie vor der Wahl von Wandstärke und Füllung im Slicer.

Bei **Orbit** im Slicer **Stützmaterial** aktivieren. In PrusaSlicer 2.9.2 wurden beide 3MF und beide STL als jeweils ein geschlossener Körper erkannt. Mit 0,2 mm Schichthöhe und 0,4-mm-Düse warnt der Slicer bei deaktivierten Stützen vor langen Brücken und Überhängen. Mit automatischen Stützen ergaben STL und 3MF die gleichen Schichthöhen, jeweils bis 110 mm ohne Sockel und 115 mm mit Sockel. Auch bei sechs weiteren LiDAR-Objekten ließen sich alle 24 Dateien mit automatischen Stützen ohne Warnung in Druckbahnen umwandeln. Für große Objekte wurde eine virtuelle Druckfläche von 640 × 640 mm verwendet. Es wurde kein physischer Testdruck durchgeführt.

**Lückenschluss** ergänzt fehlende Flächen. Bei fehlenden Streifen versucht die App zuerst, nahe Teile zu verbinden. Für das Hauptmotiv bestimmt sie das Raster nach dem Entfernen entfernter Ausreißer erneut. Dadurch hängen Auflösung, Farben und Sockeldurchmesser vom verbleibenden Objekt ab. „Klein“ schont kleine Öffnungen. „Normal“ und „Stark“ prüfen zusätzlich, ob eine Vertiefung in mehreren Richtungen von Material umgeben ist. Fehlende Geometrie wird angenähert. Maße, Zwischenräume, Standfestigkeit und Stützbedarf im Slicer kontrollieren.

**Mehrfarbiges 3MF** fasst die gemessenen Punktfarben zu maximal acht Materialien zusammen. Du kannst jeden Farbkreis ändern. Der Sockel übernimmt die dunkelste Ausgangsfarbe. Manche Slicer importieren nur die Geometrie. Filamente vor dem Druck zuordnen. Das binäre STL enthält nur die Form, in Millimetern mit Z nach oben.

## Oberfläche bearbeiten

Unter **Werkzeuge → Modell bearbeiten** gibt es drei Wege.

* **Schnell** erzeugt ein Modell aus den sichtbaren Punkten und nutzt bis zu 16 Fotos für die Farbe.
* **HD** nutzt bei geeigneten Projekten die gespeicherten Tiefenbilder, glättet leicht und berücksichtigt bis zu 64 Fotos. Bei bereinigten Projekten startet die Berechnung mit den sichtbaren Punkten.
* **Anpassen** lässt dich Modell, Punkte oder verfügbare Tiefenbilder als Basis wählen. Stelle Glättung, Anteil der Dreiecke und Fototextur getrennt ein. Offene Ränder und scharfe Kanten können die erreichbare Reduktion begrenzen.

Mit **Berechnen** siehst du die Vorschau. Vergleiche vorher und nachher oder schalte Raster und Drahtmodell zu. **Übernehmen** speichert das Ergebnis am Projekt. Die Messpunkte bleiben erhalten. Die vollständige Projektsicherung enthält die Bearbeitungsschritte. Beim Neuaufbau aus Tiefenbildern können zuvor entfernte Punkte wieder erscheinen.

## Filmstudio

Im Editor **Teilen → MP4 · Filmstudio** öffnen. Das Modell bleibt in der Vorschau im gewählten Bildformat. Über **MP4 exportieren** öffnet sich nach der Berechnung das iOS-Teilen-Menü. Mit **Teilen → 360° · Sofortvideo** erhältst du direkt eine kurze Drehung.

| Bewegung | Funktion |
| --- | --- |
| 360° | Die Kamera umrundet das Modell. Ziehen ändert die Startansicht, zwei Finger regeln den Zoom. |
| Bogen | Zeigt einen frei gewählten Winkel, auf Wunsch hin und zurück. |
| Panorama | Dreht den Blick vom Standort im Modell aus. Für Raumscans eignet sich der Scanstart als Standort. |
| Pfad | Folgt dem Scanweg oder einer selbst aufgenommenen Fahrt. Anfang und Ende, Richtung, Rückfahrt und Glättung lassen sich einstellen. |

* Der **Scanweg** verwendet die gespeicherten Kamerapositionen. Übergänge zwischen kombinierten Projekten und große Sprünge werden geschnitten. Die [Testfahrt um Orbit](https://p1337.github.io/3D-Scanner/demo/Fahrt.mp4) nutzt 28 simulierte Ansichten. Fehlende Flächen bleiben im Modell sichtbar.
* Über **Pfad → Aufnehmen** kannst du dich selbst im Modell bewegen, eine eigene Kamerafahrt speichern und wieder auswählen. Das geht auch ohne gespeicherten Scanweg. Eigene Fahrten liegen im vollständigen Projekt, getrennt von den Einzelbildern.
* Wähle 16:9, 9:16, 1:1 oder 3:4, Normal, HD oder 4K sowie 2 bis 60 Sekunden. Vor dem Export siehst du die Pixelgröße und den geschätzten Platzbedarf. Die App erzeugt ein stummes MP4 mit H.264 und 30 Bildern pro Sekunde. Das Originalprojekt behält seine Fotos und Tiefenwerte.
* Hintergrund, Bildwinkel, Startansicht, Wiederholungen und Zoom-Puls lassen sich anpassen. „Normalen einblenden“ färbt Flächen nach ihrer Richtung ein. Das Wasserzeichen ist freiwillig. Lass RaumScan beim Export im Vordergrund. Bei knappem Speicher oder hoher Gerätetemperatur hilft ein kürzerer Film in HD.

## Räumlicher Zuschnitt

**Werkzeuge → Zuschneiden** zeigt die Punktwolke mit einem Bodenraster. Die gelbe Vorschau markiert den Teil, der beim Anwenden entfällt. Wechsle zwischen Perspektive und geraden Ansichten für präzise Schnitte.

* **Box** hat sechs einzeln verschiebbare Seiten. Wähle eine Seite und ziehe am weißen Griff oder am Millimeterlineal.
* **Ebene** trennt an einer Achse oder an einer angetippten Fläche. **Kugel** übernimmt den angetippten Punkt als Mittelpunkt. Wähle jeweils, welche Seite erhalten bleibt.
* **Pinsel** wirkt zunächst auf sichtbare Punkte. „Durch alle Schichten“ bezieht auch verdeckte Punkte ein. Über Rückgängig und Wiederholen kannst du mehrere Schritte vergleichen.

**Als Kopie sichern** lässt das Original stehen. Die Kopie enthält weiterhin die Einzelbilder und Tiefendaten. Für die Weitergabe ohne ursprüngliche Bilder und verworfene Messpunkte **Teilen → RaumScan-Projekt teilen → Nur sichtbare Punkte und Farben** wählen.

## Google Drive

### Mit der installierbaren Version 0.20.0 (Build 29)

Im Menü **Sicherungen** gibt es in dieser Fassung nur **iCloud Drive oder Dateien**. Unter **Ordner auswählen** öffnet sich die iOS-Dateiauswahl. In der App „Dateien“ Google Drive über **Durchsuchen → … → Bearbeiten** aktivieren. Wenn Google Drive die Ordnerwahl erlaubt, einen privaten Ordner wählen, **Automatisch sichern** einschalten und **Nach iCloud-Upload auslagern** ausgeschaltet lassen. Eine eigene Zeile „Google Drive“ gibt es erst in der neueren App-Fassung. Bereits vorhandene Projekte einzeln über „Teilen“ sichern.

Im Projekt unter **Teilen → RaumScan-Projekt teilen** die vollständige Sicherung oder nur sichtbare Punkte und Farben auswählen. Über das Teilen-Menü Google Drive und einen privaten Ordner wählen. Speichere die vollständige Datei nur, wenn du auch enthaltene Fotos und ggf. Standortdaten ablegen möchtest.

[Diagnose in Safari](https://p1337.github.io/3D-Scanner/ansicht/?drive=1) liest zunächst den Kopf und die Punktwolke eines Projekts ab Dateiformat 2. Die Auswertung läuft lokal ohne Upload. Bei Bedarf unten links auf das Diagramm tippen. Gespeicherte Messwerte aus den Bildbeschreibungen wie gültige Tiefe oder Überlappung fließen dann in das Protokoll ein. Bei mehr als 512 Bildern wird eine gleichmäßig verteilte Stichprobe ausgewertet. Fotos und Tiefenbilder werden dabei übersprungen. Der Browser erzeugt wahlweise ein ZIP mit RGB-Punktwolke, zwei berechneten Ansichten und einem JSON-Protokoll oder nur das JSON. Tippe auf **Teilen** und wähle Drive. Bietet der Browser **Datei laden** an, öffne den Download in „Dateien“ und teile ihn von dort. Über **Scan öffnen** kannst du eine kompakte ZIP aus Drive oder die zugehörige Punktwolke.ply erneut lokal ansehen, drehen und messen. Die Ansicht prüft alle drei ZIP-Einträge. Sie öffnet auch die farbigen PLY- und PTS-Exporte aus RaumScan. Diese Dateien enthalten keine Angaben zur Aufnahmequalität. Bei einem neuen Export werden die Vorschaubilder aus den Punkten neu erzeugt. Zum Neuberechnen oder Zurückspielen in die App brauchst du die vollständige Projektdatei. Ältere Scans enthalten nur die damals gespeicherten Werte.

Zur lokalen Prüfung mit Python 3 liest `python3 Scripts/scan_report.py DATEI` die Zahlen aus dem JSON, dem Diagnose-ZIP oder dem Kopf der vollständigen .raumscan-Datei. Der Bericht gibt keine Projektnamen, Fotos oder Koordinaten aus. Er zeigt, sofern verfügbar, Zeitabschnitte mit Trackingverlust sowie die Abweichung vor und nach der Ausrichtung. Diese Abweichung ist kein Maß für die absolute Genauigkeit.

### Direkte Drive-Auswahl in der App ab Version 0.21.1

Ab Version 0.27.0 öffnet **Projekte → Google Drive** direkt die Liste deiner lokalen Scans. Wähle einen Scan und den Inhalt aus. Über das Zahnrad oben rechts erreichst du die automatische Sicherung und den Import. Alternativ führt **Sicherungen → Google Drive → Scan sichern** zur selben Liste.

* **Einmalig** öffnet **Teilen → Google Drive** das Menü für das aktuelle Projekt. Unter **An Drive-App übergeben** im iOS-Teilen-Menü Google Drive auswählen. Alternativ über **In Dateien sichern** einen Ordner wählen. Ein langer Druck auf einen Scan in **Projekte** führt ebenfalls zur Drive-Auswahl.
* **Automatisch** in der App „Dateien“ unter **Durchsuchen → … → Bearbeiten** Google Drive aktivieren. Dann in RaumScan **Projekte → Sicherungen → Google Drive → Ordner in Drive auswählen** öffnen, einen privaten Ordner in Drive wählen und **Automatisch sichern** bestätigen. **Diagnose und Ansicht** fügt Zusatzdateien hinzu. Ob die App länger auf einen Ordner zugreifen darf, entscheidet der iOS-Dateianbieter. Wenn die Ordnerwahl gesperrt ist, nutze den einmaligen Export.
* **Öffnen** unter **Projekt aus Drive laden** eine Datei mit der Endung **.raumscan** wählen. Das zurückgespielte Projekt erhält eine eigene ID. Bei verbundenem Ordner ist die Liste **Gesicherte Projekte** verfügbar.
* **Ordner trennen** beendet die Verwendung dieses Ziels. Bereits in Drive vorhandene Dateien bleiben dort. Die Drive-Funktion löscht keine lokalen Projekte. Die optionale iCloud-Auslagerung ist davon unabhängig.

**Nur Projekt** enthält Messpunkte, den Verlauf, die gespeicherten Einzelbilder, Tiefen und eventuell Standortdaten. **Projekt + Diagnose** ergänzt ein JSON-Protokoll sowie eine JPEG-Vorschau mit zwei Ansichten der aktuellen Punktwolke. Bei Projektdateien über 150 MB kommt eine binäre PLY-Datei der sichtbaren Punkte in Metern mit Z nach oben hinzu. Alle Dateien eines Scans tragen die gleiche Kennung. Im verbundenen Ordner wird die Sicherung desselben Projekts aktualisiert.

**Kompakte Diagnose** ab Version 0.22.0 enthält immer das Protokoll, die Punktwolke des sichtbaren Ausschnitts und zwei berechnete Ansichten. Fotos und Standort bleiben auf dem Gerät. Räume oder Gegenstände können in der farbigen Geometrie erkennbar sein. Bei automatischer Sicherung merkt sich die App ausstehende Projekte. Beim erneuten Öffnen verwendet sie die aktuelle lokale Fassung und prüft Zielordner und Freigabe der Diagnose erneut.

Ab Version 0.24.0 bündelt **An Drive-App übergeben** die kompakte Diagnose in einer ZIP mit den gleichen drei Dateien wie Safari. **In Dateien sichern** und der gewählte Sicherungsordner behalten die Einzeldokumente.

**Nur Protokoll** enthält technische Zähler, keine Fotos, Namen, absoluten Orte, Kamerapositionen oder Punktkoordinaten. Neu aufgenommene Scans können zusätzlich zeitlich zusammengefasste Tracking- und Messwerte liefern. Die lokale Aufzeichnung lässt sich unter **Google Drive → Lokale Messstatistik** für künftige Aufnahmen abschalten. Ältere Projekte unterstützen den Export mit den verfügbaren Daten.

**Ohne gespeicherten Scan** gibt es ab Version 0.25.0 unter **Optionen → Sensorcheck und Hilfe → Protokoll für Drive** eine kleine JSON-Datei. Sie enthält den Zustand des Sensors und, bei aktivierter Messstatistik, bis zu 30 Sekunden Messwerte seit dem letzten Kamerastart. Weder Bilder noch Positionen, Gerätekennungen oder frei eingegebene Texte werden übertragen. Der Verlauf bleibt bis zum manuellen Teilen im Arbeitsspeicher. Bei ausgeschalteter Statistik wird nur der aktuelle Zustand geteilt.

RaumScan nutzt die Anmeldung des iOS-Dateianbieters. Die App hat keinen eigenen Google-Zugang und gibt keine Ordner frei. Ein erfolgreicher Dateivorgang bestätigt die lokale Übergabe. Prüfe den tatsächlichen Upload in Google Drive, bevor du lokale Daten entfernst. Wer Zugriff auf den Zielordner hat, kann die dort abgelegten Dateien lesen.

## Projekte, iCloud Drive und Datenschutz

Ab Version 0.12.0 kannst du eine **.raumscan**-Datei in „Dateien“ direkt antippen. RaumScan legt nach der Prüfung eine neue Kopie an. In **Projekte → Dateien** (bei Automatik **Auto**) führt **Gesicherte Projekte** zur Suche im gewählten Ordner. Entfernte iCloud-Dateien müssen vor der Wiederherstellung geladen werden. Die App prüft jedes Datenpaket vor dem Übernehmen.

Unter **Teilen → RaumScan-Projekt teilen** hast du zwei Möglichkeiten.

* **Nur sichtbare Punkte und Farben** speichert einen neuen Projektnamen, eine neue ID, Erstellzeit, Punktabstand, Umfang und die ausgewählten Punkte im bisherigen Koordinatensystem. Die Datei enthält keine Fotos, Kamerapositionen, Ortsangaben, Notizen oder Messungen. Sichtbare Geometrie kann trotzdem Rückschlüsse auf einen Ort zulassen. [Beispiel mit 11.676 Punkten](https://p1337.github.io/3D-Scanner/demo/Orbit-Ausschnitt.raumscan)
* **Vollständiges Projekt** überträgt alle Quelldaten, auch ausgeblendete Bilder, Punkte außerhalb des Zuschnitts und gespeicherte Standortdaten. Vor dem Teilen den Empfänger und die Auswahl prüfen.

Bis zu 400 MB lokale Modellspeicherung beschleunigen das erneute Öffnen. Die App prüft die Messdaten, den Zuschnitt und die Rechenparameter beim Laden. Bei wenig Platz, einer beschädigten Datei oder einer Löschung durch iOS steht die Punktwolke weiterhin zur Verfügung. Tippe unter dem 3D-Modell auf **Modell lokal zwischengespeichert**, um den Eintrag zu entfernen. Beim Löschen oder Auslagern eines Projekts wird er ebenfalls entfernt. Eine Sicherung enthält alle Quelldaten, der Zwischenspeicher wird nicht übertragen.

Projekte liegen im App-Speicher. **Projekte → Sicherungen** öffnet die Speichereinstellungen. Ein privater Ordner in iCloud Drive ermöglicht Sicherungen ohne app-eigenen iCloud-Container. Ein Projekt lange drücken, um es einzeln zu sichern oder auszulagern. Automatische Sicherungen aktualisieren die Kopie unter der Projekt-ID. Das zusätzliche automatische Auslagern erfordert einen bestätigten iCloud-Upload und einen erfolgreichen Vergleich aller Daten beim nächsten Öffnen der Übersicht. Bei anderen Dateidiensten kann die App nur die lokale Datei vergleichen. Die Wiederherstellung erzeugt eine neue Projekt-ID. iOS-Gerätebackups können ebenfalls App-Dokumente enthalten.

* Kamerabilder sind unbeschnittene JPEG-Dateien, im direkten Tiefenmodus entstehen Graustufen-PNGs. Personen und Hintergrund bleiben in den Bildern sichtbar, selbst nach einem 3D-Zuschnitt.
* Standort ist optional und wird mit Genauigkeitsangabe lokal abgelegt. Das System kann GNSS, Mobilfunk und WLAN kombinieren. Die App misst keine WLAN-Laufzeiten oder Kanalzustände und bietet kein RTK.
* Vollständige Sicherungen enthalten Metadaten einschließlich vorhandener Position, Kompass, Luftdruck, Höhenänderung, Messpunkten und aller Bilder. Punktwolken und Bildpaket enthalten keine separaten GPS-Felder.
* Die normale Kamera verwendet ARKit mit LiDAR. Bei fehlender visueller Pose erfolgt ein geometrischer Punkt-zu-Ebene-Abgleich mit Bewegungsdaten. Metal berechnet die Farbprojektion. Mehrere CPU-Kerne bearbeiten das Raumraster. Die Objekterkennung bevorzugt die Neural Engine, wenn Vision diese Recheneinheit für die Anfrage freigibt. Die tatsächliche Zuteilung und thermischen Grenzen steuert iOS.

## Bauen und prüfen

### Direkt in Xcode

1. In Xcode „Clone Git Repository“ wählen und `https://github.com/p1337/3D-Scanner.git` einfügen. Für RaumScan einen eigenen Ordner verwenden.
2. `RaumScan.xcodeproj` öffnen und das angeschlossene iPhone als Ziel auswählen. Unter „Signing & Capabilities“ das passende Apple-Team prüfen. Für ein Update müssen Team und App-ID zur vorhandenen Installation passen.
3. Scans sichern, die vorhandene App behalten und **⌘R** drücken. Das iPhone benötigt für den direkten Test gegebenenfalls den Entwicklermodus. Für Updates in Xcode **Pull** wählen und erneut **⌘R** drücken.

**[Mac-Download für 0.30.2](https://p1337.github.io/3D-Scanner/RaumScan-Mac-0.30.2.zip?v=1)** enthält eine einzelne Version mit demselben Xcode-Projekt. Nach dem Entpacken bei Schritt 2 beginnen. Details zur [lokalen Signierung](SIGNING.md) stehen auch in „Lies-mich.txt“.

Wer eine schlanke Arbeitskopie ohne Videobeispiele möchte, kann im Terminal Folgendes ausführen. Der Zielordner muss dafür frei sein.

```sh
git clone --filter=blob:none --single-branch --depth=1 --sparse https://github.com/p1337/3D-Scanner.git RaumScan &&
  cd RaumScan &&
  git sparse-checkout set App RaumScan.xcodeproj Scripts Tests &&
  open RaumScan.xcodeproj
```

Das Projekt enthält das gemeinsame Schema und alle App-Quellen. Nach Änderungen an der Dateiliste oder an `project.yml` das Projekt mit `bash Scripts/generate.sh` neu erzeugen, prüfen und mit den Quellen einchecken. Das Skript prüft den Hash von XcodeGen. Persönliche Xcode-Einstellungen, private Schlüssel und Geräteprofile bleiben lokal.

GitHub Actions **iOS** baut ein unsigniertes iPhone-Release und führt Swift-Tests aus. Der manuelle Workflow **iOS Simulator** prüft native Ansichten und Dateien mit synthetischen Testdaten. Die Testansichten sind nur in Debug-Builds für den Simulator nach einem expliziten Startargument zugänglich. Die optionale Übungsdatei bleibt über die Projektliste verfügbar. Ein erfolgreicher Gerätebuild bestätigt die Kompilierung, die tatsächlichen LiDAR-, iCloud- und Druckergebnisse müssen am Gerät geprüft werden.

Ein Ad-hoc-Build braucht ein gültiges Profil und eine dazu passende Apple-Distribution-Identität samt privatem Schlüssel. Eine .cer-Datei allein reicht nicht aus. Für eine getrennte Einrichtung siehe [Signierung und Store](SIGNING.md). Zugriff auf Schlüsselmaterial auf vertrauenswürdige manuelle Releases beschränken. Die öffentliche IPA enthält das eingebettete Profil mit den freigeschalteten Geräte-IDs.

### Prüfungen für Dunkelmodus, Fotoexport und Maßstab

Die manuelle iOS-Simulator-Suite **release** verwendet synthetische Eingaben. Sie dokumentiert Kameraunterbrechung und Wiederaufnahme, eine absichtlich schwarze JPEG-Datei mit gültiger Tiefe, den maskierten Neuberechnungspfad sowie die Videovorschau. Das Artefakt enthält vier Screenshots und die Exporte im Ordner `export`. Mit dessen Pfad in `QA` lassen sich die Inhalte am Rechner prüfen.

```sh
python3 Tests/flight.py "$QA/export"
python3 Tests/open3d_check.py App/Assets.xcassets/Practice.dataset/Orbit.raumscan "$QA/export/Orbit-RGBD.zip" "$QA/export/Licht-aus.raumscan" "$QA/export/Dunkel-RGBD.zip"
bash Tests/reference_targets.sh
python3 Tests/targets.py
python3 Tests/web_view.py
python3 Tests/web_view.py --webkit
```

Der Videotest braucht FFmpeg, FFprobe und NumPy. Für den RGB-D-Test sind OpenCV und Open3D nötig. Zum Prüfen der Druckdateien werden trimesh, lib3mf, SciPy und manifold3d verwendet. Zum Neubauen des WebAssembly-Moduls mit Emscripten 4.0.20 dient <code>bash Scripts/build-print-web.sh</code>. Der Browser-Test braucht Playwright, Pillow und Chromium, dessen Pfad sich über `CHROMIUM` setzen lässt. Mit `--webkit` prüft er zusätzlich den WebKit-Browser von Playwright. Beide Varianten kontrollieren die sichtbaren Punkte nach dem Projektwechsel. Der Test öffnet außerdem eine lokale Datei und prüft, dass dabei keine weiteren Netzwerkanfragen entstehen.

### Lokale Regressionsprüfungen

Swift, Python 3, C++17 und zlib werden vorausgesetzt. Für die externen Dateileser werden je nach Test NumPy, IfcOpenShell, Pillow, pye57, usd-core, trimesh, lib3mf, ezdxf und plyfile benötigt. Für die glTF-Prüfung dient das npm-Paket gltf-validator.

```sh
python3 Tests/xcode_checkout.py
swiftc App/Cloud.swift App/Draft.swift Tests/main.swift -o /tmp/raumcheck
/tmp/raumcheck
bash Tests/data.sh
bash Tests/cache.sh
bash Tests/replay.sh docs/demo/Dunkel.raumscan
root="$(mktemp -d)"
bash Tests/ifc.sh "$root/mesh"
python3 Tests/ifc.py "$root/mesh"
bash Tests/room.sh "$root/room"
python3 Tests/room_ifc.py "$root/room"
python3 Tests/register.py
bash Tests/replay.sh App/Assets.xcassets/Practice.dataset/Orbit.raumscan
python3 Tests/odometry.py
python3 Tests/frame_pixels.py
python3 Tests/fusion.py
python3 Tests/e57.py
python3 Tests/surface.py
python3 Tests/splats.py
python3 Tests/print_mesh.py
python3 Tests/print_colors.py
python3 Tests/round_stand.py "$root/druck"
# Optional mit PrusaSlicer 2.9.2, ausführbare Datei bei Bedarf über PSLICER angeben
python3 Tests/print_slice.py "$root/druck" --editor
python3 Tests/print_sections.py
python3 Tests/print_refit.py
c++ -std=c++17 -O2 -IApp Tests/print_capacity.cpp App/Printer.cpp App/PrintFiles.cpp -lz -o "$root/print-capacity"
"$root/print-capacity" "$root/Capacity"
node Tests/text_points.mjs --large
python3 Tests/web_print.py --solid
python3 Tests/web_print.py --webkit --solid
python3 Tests/web_stand.py --out "$root/stand"
python3 Tests/web_stand.py --webkit --out "$root/stand"
python3 Tests/stand_sizes.py --web "$root/stand/webkit-compact"
python3 Tests/practice.py
python3 Tests/cleanup.py
python3 Tests/plan.py
python3 Tests/models.py
python3 Tests/paint.py
```
