import UIKit

extension DeviationMap {
    var horizontal:Bool { abs(plane.normal.y)>0.75 }
    var directionText:String {
        if horizontal { return "Positive Werte liegen höher. Rechts ist +X, oben ist +Y in der Projektebene." }
        return "Positive Werte liegen auf der Seite des Scanursprungs. Oben zeigt zur höheren Seite der Fläche."
    }
    var referenceText:String {
        switch options.reference {
        case .level: return "Waagerecht auf mittlerer Höhe (Median)"
        case .vertical: return "Lotrecht durch die mittlere Wandlage"
        case .fit: return "An die Messpunkte angepasste Ebene"
        case .manual: return "Ebene durch die drei Messpunkte"
        }
    }
    static func number(_ format:String,_ value:Double) -> String {
        String(format:format,value).replacingOccurrences(of:".",with:",")
    }
    static func mm(_ value:Double) -> String {
        abs(value)<0.00005 ? "0,0 mm" : number("%+.1f mm",value*1000)
    }
    var trend:String {
        if horizontal { return Self.number("%.2f %%",tan(measured.slope*Double.pi/180)*100) }
        return Self.number("%.2f°",90-measured.slope)
    }
    var trendTitle:String { horizontal ? "Gefälle" : "Aus dem Lot" }
    var trendDirection:String {
        let n=measured.normal
        if horizontal {
            guard abs(n.y)>0.001 else {return "Blickrichtung prüfen"}
            return Self.number("Höhenänderung pro Meter   X  %+.1f mm",-n.x/n.y*1000)
                + Self.number("    Y  %+.1f mm",n.z/n.y*1000)
        }
        let offset = -n.y/max(1e-10,sqrt(n.x*n.x+n.z*n.z))
        return Self.number("Versatz je Meter Höhe  %+.1f mm",offset*1000)
    }
    func image(_ scale:Double) throws -> CGImage {
        var bytes=[UInt8](repeating:0,count:width*height*4)
        for i in 0..<(width*height) {
            bytes[i*4]=27; bytes[i*4+1]=35; bytes[i*4+2]=44; bytes[i*4+3]=255
        }
        for item in cells {
            let i=(item.key%width+(height-1-item.key/width)*width)*4
            let c=Self.color(item.d,scale:scale)
            bytes[i]=c.x; bytes[i+1]=c.y; bytes[i+2]=c.z
        }
        guard let provider=CGDataProvider(data:Data(bytes) as CFData),
              let space=CGColorSpace(name:CGColorSpace.sRGB),
              let map=CGImage(width:width,height:height,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:4*width,
                     space:space,bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.noneSkipLast.rawValue),
                     provider:provider,decode:nil,shouldInterpolate:false,intent:.defaultIntent) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return map
    }
    func fitted(in size:CGSize) -> CGSize {
        let factor=min(size.width/CGFloat(width),size.height/CGFloat(height))
        return CGSize(width:CGFloat(width)*factor,height:CGFloat(height)*factor)
    }
    enum FileFormat: String {case pdf, csv, e57}
    func write(_ format:FileFormat,project:Project,scale:Double,to url:URL) throws {
        switch format {
        case .csv: try csv().write(to:url,options:.atomic)
        case .e57: _ = try project.e57(points(scale:scale),to:url)
        case .pdf:
            let picture=UIImage(cgImage:try image(scale))
            let sheet=UIGraphicsPDFRenderer(bounds:CGRect(x:0,y:0,width:595,height:842))
            try sheet.writePDF(to:url) { renderer in
                renderer.beginPage()
                let c=renderer.cgContext
                let ink=UIColor(red:0.06,green:0.13,blue:0.19,alpha:1)
                let muted=UIColor(red:0.27,green:0.33,blue:0.4,alpha:1)
                let teal=UIColor(red:0,green:0.39,blue:0.36,alpha:1)
                func label(_ text:String,_ x:CGFloat,_ y:CGFloat,_ width:CGFloat,_ size:CGFloat,
                           _ color:UIColor,_ weight:UIFont.Weight = .regular,_ align:NSTextAlignment = .left) {
                    let style=NSMutableParagraphStyle()
                    style.lineBreakMode = .byTruncatingTail
                    style.alignment=align
                    let attrs:[NSAttributedString.Key:Any]=[.font:UIFont.systemFont(ofSize:size,weight:weight),
                                                              .foregroundColor:color,.paragraphStyle:style]
                    (text as NSString).draw(in:CGRect(x:x,y:y,width:width,height:size*1.6),withAttributes:attrs)
                }
                func rule(_ y:CGFloat) {
                    c.setFillColor(ink.withAlphaComponent(0.18).cgColor)
                    c.fill(CGRect(x:34,y:y,width:527,height:0.8))
                }
                label("RAUMSCAN    /    FLÄCHENPRÜFUNG",34,27,370,10,teal,.bold)
                label("X · Y · Z nach oben",382,27,179,10,muted,.regular,.right)
                let title=project.name.components(separatedBy:.newlines).joined(separator:" ")
                label(title,34,45,527,22,ink,.bold)
                label(options.source.rawValue+"    /    "+referenceText,34,78,527,12,ink,.medium)
                rule(103)
                let box=CGRect(x:34,y:119,width:527,height:308)
                let size=fitted(in:box.size)
                let rect=CGRect(x:box.midX-size.width/2,y:box.midY-size.height/2,width:size.width,height:size.height)
                c.interpolationQuality = .none
                picture.draw(in:rect)
                for i in 0...260 {
                    let sample=Self.color((Double(i)/130-1)*scale,scale:scale)
                    c.setFillColor(red:CGFloat(sample.x)/255,green:CGFloat(sample.y)/255,blue:CGFloat(sample.z)/255,alpha:1)
                    c.fill(CGRect(x:167+CGFloat(i),y:447,width:1.02,height:10))
                }
                label(Self.mm(-scale),51,444,107,11,ink,.medium,.right)
                label(Self.mm(scale),438,444,102,11,ink,.medium)
                label("0",262,459,71,10,muted,.medium,.center)
                label(directionText,34,482,527,10,ink)
                label("Dunkelgrau bedeutet keine Messung. Außerhalb der Skala bleibt die jeweilige Randfarbe.",34,498,527,10,muted)
                rule(523)
                let values=[(trendTitle,trend),("Minimum",Self.mm(low)),("Median",Self.mm(median)),("Maximum",Self.mm(high))]
                for (i,pair) in values.enumerated() {
                    let x=34+CGFloat(i)*134
                    label(pair.0,x,539,126,10,muted)
                    label(pair.1,x,555,126,17,ink,.semibold)
                }
                label(trendDirection,34,589,527,11,teal,.medium)
                let spread="Mittlere 90 %     "+Self.mm(p05)+" bis "+Self.mm(p95)
                label(spread+Self.number("        Quadratisches Mittel   %.1f mm",rms*1000),34,609,527,10.5,ink)
                let filled="\(cells.count) belegte Felder von \(width*height)   ·   \(included) Messpunkte"
                label(filled+Self.number("   ·   Raster %.1f cm",grid*100),34,628,527,10.5,ink)
                let normal=plane.normal
                let unit=String(format:"Bezugsebene    n = (%.4f   %.4f   %.4f)",normal.x,-normal.z,normal.y)
                let value=(normal*plane.anchor).sum()
                label(unit.replacingOccurrences(of:".",with:",")+Self.number("   ·   n · P = %.4f m",value),34,647,527,10.5,ink)
                let band=Self.number("Messbereich ±%.0f cm senkrecht zur Ebene. Pro Feld zählt ein mittlerer Messpunkt.",options.band*100)
                label(band,34,666,527,10.5,ink)
                rule(697)
                label("Einordnung",34,714,527,11,ink,.bold)
                label("Das Gefälle bzw. die Neigung stammt aus der robusten Ausgleichsebene. Die Farbkarte",34,734,527,10,muted)
                label("bezieht sich auf den gewählten Bezug. Unebenheiten und Möbel können die Werte verändern.",34,749,527,10,muted)
                label("Die Einheit Millimeter beschreibt die Anzeige. Die Genauigkeit hängt vom Scan ab.",34,764,527,10,muted)
                label("Vor Ort kontrollieren. Kein Nachweis für eine Bauabnahme.",34,779,527,10,ink,.medium)
                label("RaumScan     /     Lokales Projektkoordinatensystem",34,807,415,9,teal,.semibold)
                label("1  /  1",480,807,81,9,ink,.regular,.right)
            }
        }
    }
}
