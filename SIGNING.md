# Signierung und Store

## Gerätetest am Mac

Im geklonten Projekt `RaumScan.xcodeproj` öffnen. Das Schema **RaumScan** und das per Kabel verbundene iPhone als Ziel auswählen. Im App-Target unter **Signing & Capabilities** ist die automatische Signierung bereits aktiv. Mit dem Apple-Entwicklerkonto für das passende Team anmelden. Vor dem Update wichtige Projekte sichern. **⌘R** baut die App lokal und installiert sie als Entwicklungsversion.

- Bei einer Vertrauensabfrage auf dem iPhone „Vertrauen“ wählen. Falls iOS es verlangt, unter **Einstellungen → Datenschutz & Sicherheit → Entwicklermodus** aktivieren und den Hinweisen auf dem Gerät folgen.
- Falls Xcode den Metal-Compiler vermisst, unter **Xcode → Settings → Components** die Metal Toolchain installieren.
- Bei einer abweichenden Signatur die vorhandene App behalten. Für das Update Team und App-ID `de.p1337.raumscan` prüfen. Bestehende Zertifikate bleiben erhalten.
- Für den lokalen Gerätetest werden keine GitHub-Actions-Minuten verbraucht. Ein vorhandener Entwicklungszugang zum Team genügt. Xcode kann das passende Entwicklungsprofil verwalten.

Der [Mac-Download](https://p1337.github.io/3D-Scanner/?mac=6#mac) enthält außerdem `RaumScan-IPA.command`. Zum freiwilligen Erstellen einer Ad-hoc-IPA muss der private Verteilungsschlüssel im macOS-Schlüsselbund vorliegen. Das Skript prüft die Projektdateien sowie das vorhandene Ad-hoc-Profil mit seinen registrierten Geräten. Es legt das Ergebnis in „Downloads“ ab. Der private Schlüssel verbleibt im Schlüsselbund. Das eingebettete Profil in der IPA enthält die freigegebenen Geräte-IDs.

## Signierung über GitHub Actions

Push oder Pull Request startet die Swift-Tests und den unsignierten Gerätebuild. Der erzeugte Build ohne Signatur ist nicht installierbar.

Für Ad-hoc-Verteilung über GitHub ist eine Apple-Developer-Program-Mitgliedschaft nötig. Unter Settings → Environments das Environment `apple-signing` auf main beschränken, nach Möglichkeit Freigabe aktivieren. Drei Environment-Secrets direkt in GitHub setzen, niemals im Chat oder Git ablegen.

* P12_BASE64 — Apple-Distribution-Zertifikat mit privatem Schlüssel als passwortgeschützte .p12, auf dem Mac mit `base64 -i Datei.p12 | pbcopy` kopieren.
* P12_PASSWORD — Passwort dieser Datei.
* PROFILE_BASE64 — passendes Ad-hoc-Profil mit expliziter App-ID und registrierter Geräte-UDID, mit `base64 -i Datei.mobileprovision | pbcopy` kopieren.

Actions → iOS → Run workflow auf main mit sign. Die IPA aus dem Artefakt entpacken und über Apple Configurator auf dem registrierten Gerät installieren. Nur vertrauenswürdigen Code signieren. Actions-Minuten auf macOS können je nach Kontingent Kosten verursachen.

## Store

https://p1337.github.io/3D-Scanner/ wird zunächst vom Branch gh-pages bereitgestellt. Für den optionalen automatischen Store-Upload unter Settings → Pages die Quelle auf GitHub Actions umstellen und für das Environment github-pages den Release-Branch main zulassen. Der Schalter sign erzeugt nur das kurzlebige Build-Artefakt. publish signiert und veröffentlicht die IPA samt Manifest öffentlich. Die IPA enthält das eingebettete Profil mit den registrierten Geräte-IDs. Nur aktivieren, wenn die Veröffentlichung dieser Daten zulässig ist. Ad-hoc-Installation funktioniert nur auf Geräten im Profil.

## Nur mit dem iPhone einrichten

Falls bereits eine passende .p12 samt Passwort vorliegt, die vorhandene Identität wie oben nutzen. Ein .cer enthält ausschließlich das öffentliche Zertifikat.

Ohne private Schlüsselkopie zuerst bei Apple prüfen, ob eine weitere Apple-Distribution-Identität verfügbar ist. Keine bestehende Identität widerrufen. Auf [Apple-Einrichtung](https://p1337.github.io/3D-Scanner/apple.html) erzeugt Safari lokal eine PKCS#10-Anfrage und eine mit PBES2 verschlüsselte PKCS#8-Datei. Diese Seite nutzt Web Crypto, keine externen Skripte und keine Uploads. Schlüsseldatei und Passwort separat sichern. Der öffentliche Antrag (.certSigningRequest) gehört zu Apple. Für die neu ausgestellte Identität anschließend ein eigenes Ad-hoc-Profil mit der exakten App-ID und den gewünschten Geräten anlegen.

Drei Actions-Secrets im Scanner-Repository oder im geschützten Environment apple-signing hinterlegen.

* RAUMSCAN_KEY_BASE64 enthält nur den Base64-Wert der verschlüsselten .p8.enc-Datei.
* RAUMSCAN_KEY_PASSWORD enthält das eigens gewählte Exportpasswort.
* PROFILE_BASE64 enthält das aktualisierte Geräteprofil.

Bei gesetztem RAUMSCAN_KEY_BASE64 hat dieser Weg Vorrang. Beim Signieren prüft der Runner die Übereinstimmung des öffentlichen Schlüssels mit dem Zertifikat im Profil. Die temporäre Schlüsseldatei und der Schlüsselbund werden beim Beenden entfernt. Der Workflow „Apple-Profil prüfen“ benötigt kein Schlüsselmaterial und prüft die Anwesenheit der Secret-Namen sowie Typ und App-ID des Profils. Für einen End-to-End-Test in einer lokalen Entwicklungsumgebung mit Chromium, Playwright, Python und OpenSSL dient `python3 Tests/apple_setup.py`. Der Test benutzt ausschließlich Testschlüssel.
