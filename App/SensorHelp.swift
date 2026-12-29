import SwiftUI
import UIKit

/// This view only needs the diagnostic counters. Even the sharing action has
/// no access to a camera buffer, the project, a device ID or the GPS fix.
struct SensorHelp: View {
    let feed: FeedHealth
    let advice: SensorAdvice
    let version: String
    let status: String
    let direct: Bool
    var needsMotion = false
    @AppStorage("captureDiagnostics") private var includeHistory=true
    @State private var share:DrivePackage?
    @State private var temporary:DrivePackage?
    @State private var shareIssue=false
    private func exportSensor() {
        let snapshot=SensorReport(feed,reason:advice,direct:direct,needsMotion:needsMotion,
                                  now:ProcessInfo.processInfo.systemUptime,includeHistory:includeHistory)
        do {
            let file=try DrivePackage.sensor(snapshot)
            temporary=file
            share=file
        } catch {shareIssue=true}
    }

    private var title: String {
        needsMotion ? "Bewegungsdaten fehlen" : advice.title
    }
    private var help: String {
        if needsMotion {
            return "Für den Standscan braucht RaumScan die Drehung des iPhones. Halte es kurz ruhig. Ohne Bewegungsdaten den Standscan ausschalten und eine Ecke anvisieren."
        }
        return advice.suggestion(direct:direct)
    }
    private var valid: Bool { advice == .ready && !needsMotion }
    private var summary: String {
        let message = status == title ? title : title+" · "+status
        return feed.summary(version:version,direct:direct,status:message)
    }

    var body: some View {
        List {
            Section {
                VStack(alignment:.leading,spacing:9) {
                    Label(title,systemImage:valid ? "checkmark.circle.fill":"exclamationmark.triangle.fill")
                        .foregroundStyle(valid ? Color.accentColor:Color.orange).font(.headline)
                    Text(help).font(.subheadline)
                    if advice == .permission {
                        Button("Einstellungen öffnen") {
                            if let url=URL(string:UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                        }.buttonStyle(.bordered)
                    }
                }.padding(.vertical,4)
            } header: {
                Text(direct ? "LiDAR S/W":"Automatische Aufnahme")
            }
            if let probe=feed.range,probe.count>0,advice != .stopped {
                Section {
                    ProbeBar(probe:probe)
                } header: {
                    Text("Tiefensignal")
                } footer: {
                    Text("Stichprobe aus \(probe.count) Bildpunkten. Außerhalb von 20 cm bis 5 m verwirft RaumScan die Messwerte.")
                }
            }
            Section("Live-Status") {
                LabeledContent("Quelle",value:feed.source)
                LabeledContent("Tiefenbild",value:feed.dimensions)
                LabeledContent("Gültige Punkte",value:feed.samples)
                LabeledContent("Kalibrierung",value:feed.calibration)
                LabeledContent("Tracking",value:feed.tracking)
                LabeledContent("Bewegung",value:feed.orientation ? "Verfügbar":"Wartet")
                LabeledContent("RaumScan",value:version)
            }
            Section {
                Button(action:exportSensor) {
                    Label("Protokoll für Drive",systemImage:"doc.badge.arrow.up")
                }.accessibilityIdentifier("sensor.shareLog")
                ShareLink(item:summary) {
                    Label("Sensorstatus als Text teilen",systemImage:"square.and.arrow.up")
                }
            } footer: {
                Text(includeHistory ? "JSON mit bis zu 30 Sekunden Sensorwerten. Ohne Bilder, Standort oder Gerätekennung." : "JSON mit dem aktuellen Sensorstatus. Ohne Verlauf, Bilder, Standort oder Gerätekennung.")
            }
            Section("Kurz erklärt") {
                guide("Schwarzes Bild", "moon.fill",
                      "Wähle vor dem Start in den Optionen „LiDAR S/W“. Halte Rückkamera und Sensor frei. Richte das iPhone auf eine Ecke in 1 bis 3 m Abstand. Nahe Flächen erscheinen hell. Die Taschenlampe oben rechts unterstützt Farbaufnahmen. Ohne Tiefensignal kann RaumScan keine Punkte speichern.")
                guide("Raum aufnehmen", "viewfinder",
                      "Wähle „Raum“ und tippe auf den roten Knopf. Gehe langsam weiter, sodass immer ein Teil der letzten Ansicht im Bild bleibt. Bei Trackingverlust zur letzten Ecke zurückkehren. Mit Stopp sicherst du das Projekt.")
                guide("Am festen Standort drehen", "arrow.triangle.2.circlepath.camera",
                      "Unter „LiDAR S/W“ und „Raum“ kannst du den Standscan einschalten. Richte das iPhone auf einem Stativ aus. Drehe es langsam um die Kameraachse am selben Ort. Der Standscan setzt die Verschiebung auf null. Schalte ihn zum Gehen aus.")
                guide("Objekt für den 3D-Druck", "cube",
                      "Beleuchte das Objekt, wähle „Objekt“ und halte das Objekt in der Bildmitte. Gehe in mehreren Höhen um das Motiv. Nach dem Stopp unter „Punkte bearbeiten“ den Tisch entfernen. Unter „3D-Druck“ Größe, Sockel und Farben einstellen. 3MF für Farben oder STL für die Form wählen.")
                guide("Punkte in Revit öffnen", "building.2",
                      "Exportiere die Punktwolke als E57. In Autodesk ReCap in Metern importieren, indexieren und als RCP speichern. Den zugehörigen Ordner mit den RCS-Dateien behalten. In Revit über Einfügen und Punktwolke verknüpfen. Prüfe den Ursprung und ein bekanntes Maß.")
                guide("Ohne Kamera ausprobieren", "folder",
                      "Öffne „Projekte“ und dort „Sortieren und filtern“. Mit dem Übungsprojekt kannst du Fotos, Mesh und 3D-Druck testen. Der Übungsraum eignet sich für Grundrisse und IFC, die Übungsfläche für Gefälle und Unebenheiten.")
            }
        }
        .sheet(item:$share,onDismiss:{temporary?.remove();temporary=nil}) { item in
            DriveShare(packet:item) {_ in share=nil}
        }
        .alert("Protokoll konnte nicht erstellt werden",isPresented:$shareIssue) {
            Button("OK",role:.cancel){}
        }
        .navigationTitle("Sensorcheck und Hilfe")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func guide(_ title:String,_ symbol:String,_ text:String) -> some View {
        DisclosureGroup {
            Text(text).font(.subheadline).padding(.vertical,5)
        } label: { Label(title,systemImage:symbol) }
    }
}

private struct ProbeBar: View {
    let probe:RangeProbe
    private struct Reading:Identifiable {
        let id:String
        let count:Int
        let color:Color
        init(_ text:String,_ count:Int,_ color:Color) {id=text;self.count=count;self.color=color}
    }
    private var values:[Reading] {
        [Reading("Gültig",probe.accepted,Color(red:0.72,green:0.72,blue:0.97)),
         Reading("Zu nah",probe.near,Color(red:0.85,green:0.70,blue:0.83)),
         Reading("Zu weit",probe.far,Color(red:0.52,green:0.50,blue:0.76)),
         Reading("Unsicher",probe.rejected,Color(red:0.63,green:0.64,blue:0.72)),
         Reading("Ohne Messwert",probe.empty,Color(white:0.38))]
            .filter { $0.count>0 || $0.id=="Gültig" }
    }
    var body:some View {
        VStack(alignment:.leading,spacing:9) {
            GeometryReader { area in
                HStack(spacing:0) {
                    ForEach(values) { item in
                        item.color.frame(width:area.size.width*CGFloat(item.count)/CGFloat(max(1,probe.count)))
                    }
                }.clipShape(Capsule())
            }.frame(height:12).accessibilityHidden(true)
            ForEach(values) { item in
                HStack {
                    Circle().fill(item.color).frame(width:9,height:9)
                    Text(item.id)
                    Spacer()
                    Text(item.count.formatted()).monospacedDigit()
                }.font(.subheadline).accessibilityElement(children:.combine)
            }
        }.padding(.vertical,5)
    }
}

struct SensorPanel:View {
    @ObservedObject var scanner:Scanner
    let version:String
    let fixed:Bool
    var body:some View {
        SensorHelp(feed:scanner.health,advice:scanner.advice,version:version,status:scanner.status,
                   direct:scanner.direct,needsMotion:fixed && scanner.ready && !scanner.health.orientation)
    }
}
