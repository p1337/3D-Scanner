import UIKit

struct PlanLayout {
    let center: XY
    let origin: CGPoint
    let scale: Double
    init(_ bounds: PlanBounds,rect: CGRect,scale: Double? = nil,zoom: Double = 1,shift: CGSize = .zero) {
        center = bounds.center
        origin = CGPoint(x:rect.midX+shift.width,y:rect.midY+shift.height)
        let x = Double(rect.width)/max(0.05,bounds.span.x)
        let y = Double(rect.height)/max(0.05,bounds.span.y)
        self.scale = scale ?? max(0.001,min(x,y)*zoom)
    }
    func project(_ p: XY) -> CGPoint {
        CGPoint(x:Double(origin.x)+(p.x-center.x)*scale,y:Double(origin.y)-(p.y-center.y)*scale)
    }
    func metric(_ p: CGPoint) -> XY {
        center+XY(Double(p.x-origin.x),Double(origin.y-p.y))/scale
    }
    func guide(_ preferred: Double) -> Double {
        let minimum = preferred/scale
        let factor = pow(10.0,floor(log10(minimum)))
        return ([1.0,2.0,5.0,10.0].first { $0*factor >= minimum } ?? 10.0)*factor
    }
}

struct PlanDrawing {
    let slice: PlanSection
    let trace: PlanTrace
    let lines: Bool
    var bounds: PlanBounds {
        var result = slice.bounds
        for p in trace.marks { result.add(p) }
        return result
    }

    private func text(_ title: String,position: CGPoint,color: UIColor,size: CGFloat,
                      weight: UIFont.Weight = .regular,center: Bool = false,limit: CGFloat = 9999) {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key:Any] = [
            .foregroundColor:color,.font:UIFont.systemFont(ofSize:size,weight:weight),.paragraphStyle:style
        ]
        let s = title as NSString
        let width = min(s.size(withAttributes:attributes).width.rounded(.up)+1,limit)
        s.draw(in:CGRect(x:position.x-(center ? width/2:0),y:position.y,width:width,height:size*1.6),
               withAttributes:attributes)
    }

    func draw(_ c: CGContext,rect: CGRect,layout: PlanLayout,paper: Bool) {
        let accent = paper ? UIColor(red:0,green:0.31,blue:0.34,alpha:1):UIColor.systemMint
        let ink = paper ? UIColor(white:0.24,alpha:1) : UIColor(white:0.94,alpha:1)
        let measure = paper ? UIColor(red:0.79,green:0.25,blue:0.05,alpha:1):UIColor.systemOrange
        let background = paper ? UIColor.white : UIColor(red:0.039,green:0.067,blue:0.091,alpha:1)
        c.saveGState()
        c.clip(to:rect)
        c.setFillColor(background.cgColor)
        c.fill(rect)
        UIGraphicsPushContext(c)
        defer { UIGraphicsPopContext(); c.restoreGState() }
        let step = layout.guide(paper ? 28:32)
        let low = layout.metric(CGPoint(x:rect.minX,y:rect.maxY))
        let high = layout.metric(CGPoint(x:rect.maxX,y:rect.minY))
        func segment(_ a: CGPoint,_ b: CGPoint) {
            c.move(to:a)
            c.addLine(to:b)
        }
        let grid = ink.withAlphaComponent(paper ? 0.13 : 0.14)
        c.setStrokeColor(grid.cgColor)
        c.setLineWidth(0.55)
        var x = ceil(low.x/step)*step
        while x<high.x {
            segment(layout.project(XY(x,low.y)),layout.project(XY(x,high.y)))
            x += step
        }
        var y = ceil(low.y/step)*step
        while y<high.y {
            segment(layout.project(XY(low.x,y)),layout.project(XY(high.x,y)))
            y += step
        }
        c.strokePath()
        let dot = paper ? CGFloat(0.92):CGFloat(2.15)
        c.setFillColor(ink.withAlphaComponent(lines ? 0.72:1).cgColor)
        let skip = paper ? 1:max(1,slice.points.count/32_000)
        var n = 0
        for i in stride(from:0,to:slice.points.count,by:skip) {
            let p = layout.project(slice.points[i])
            if !rect.contains(p) { continue }
            c.addRect(CGRect(x:p.x-dot*0.5,y:p.y-dot*0.5,width:dot,height:dot))
            n += 1
            if n==1000 { c.fillPath(); n = 0 }
        }
        c.fillPath()
        c.setLineCap(.round)
        if lines {
            c.setLineWidth(paper ? 1.15:2.1)
            c.setStrokeColor(accent.cgColor)
            for edge in slice.lines { segment(layout.project(edge.a),layout.project(edge.b)) }
            c.strokePath()
        }
        let zero = layout.project(.zero)
        if rect.contains(zero) {
            c.setStrokeColor(UIColor.systemRed.cgColor)
            c.setLineWidth(1.3)
            segment(CGPoint(x:zero.x-6,y:zero.y),CGPoint(x:zero.x+6,y:zero.y))
            segment(CGPoint(x:zero.x,y:zero.y-6),CGPoint(x:zero.x,y:zero.y+6))
            c.strokePath()
            text("0",position:CGPoint(x:zero.x+6,y:zero.y+2),color:ink,size:10)
        }
        if let first = trace.marks.first {
            c.setLineWidth(paper ? 1.1:2.3)
            c.setStrokeColor(measure.cgColor)
            c.setFillColor(measure.withAlphaComponent(0.13).cgColor)
            c.move(to:layout.project(first))
            for p in trace.marks.dropFirst() { c.addLine(to:layout.project(p)) }
            if trace.closed { c.closePath(); c.drawPath(using:.fillStroke) }
            else { c.strokePath() }
            c.setFillColor(measure.cgColor)
            let r: CGFloat = paper ? 2.4:4.7
            for mark in trace.marks {
                let p = layout.project(mark)
                c.fillEllipse(in:CGRect(x:p.x-r,y:p.y-r,width:2*r,height:2*r))
            }
            if trace.marks.count<=32 {
                for (u,v) in trace.edges where norm2(v-u)*layout.scale>58 {
                    let p = layout.project((u+v)/2)
                    let label = String(format:"%.3f m",norm2(v-u)).replacingOccurrences(of:".",with:",")
                    let chip = CGRect(x:p.x-28,y:p.y-9,width:56,height:18)
                    c.setFillColor(background.withAlphaComponent(0.94).cgColor)
                    c.fill(chip)
                    text(label,position:CGPoint(x:p.x,y:p.y-7),color:measure,size:10,weight:.semibold,center:true)
                }
            }
        }
        let bar = layout.guide(44)
        let x0=rect.minX+12, y0=rect.maxY-14, w=CGFloat(bar*layout.scale)
        c.setFillColor(background.withAlphaComponent(0.9).cgColor)
        c.fill(CGRect(x:x0-5,y:y0-22,width:w+12,height:31))
        c.setStrokeColor(ink.cgColor)
        c.setLineWidth(1.1)
        segment(CGPoint(x:x0,y:y0),CGPoint(x:x0+w,y:y0))
        for a in [x0,x0+w] {
            segment(CGPoint(x:a,y:y0-3),CGPoint(x:a,y:y0+3))
        }
        c.strokePath()
        let label = bar>=1 ? String(format:"%.0f m",bar):String(format:"%.0f mm",bar*1000)
        text(label,position:CGPoint(x:x0,y:y0-18),color:ink,size:10,weight:.semibold)
    }

    private var page: CGRect {
        let landscape = bounds.span.x>bounds.span.y
        let mm: CGFloat = 72/25.4
        return CGRect(x:0,y:0,width:(landscape ? 297:210)*mm,height:(landscape ? 210:297)*mm)
    }

    private func sheet(_ c: CGContext,title: String) {
        let box = page
        let rect = CGRect(x:32,y:90,width:box.width-64,height:box.height-170)
        let available = PlanLayout(bounds,rect:rect.insetBy(dx:18,dy:40)).scale
        let base = 72.0*1000.0/25.4
        var divisor = 1.0
        let steps = [1.0,2.0,5.0,10.0,20.0,25.0,50.0,75.0]
        while base/(divisor*75)>available { divisor *= 100 }
        divisor *= steps.first { base/(divisor*$0)<=available } ?? 75
        let layout = PlanLayout(bounds,rect:rect,scale:base/divisor)
        let ink = UIColor(red:0.06,green:0.13,blue:0.2,alpha:1)
        let accent = UIColor(red:0,green:0.37,blue:0.38,alpha:1)
        c.setFillColor(UIColor.white.cgColor)
        c.fill(box)
        text("RaumScan     /     "+slice.settings.axis.rawValue.uppercased(),position:CGPoint(x:32,y:20),
             color:accent,size:11,weight:.bold)
        text(title,position:CGPoint(x:32,y:39),color:ink,size:20,weight:.bold,limit:box.width-216)
        text("1 : "+String(Int(divisor)),position:CGPoint(x:box.maxX-147,y:36),color:ink,size:22,weight:.bold)
        let settings = slice.settings
        let cutLabel = String(format:"%@    %.3f m    ·    Schnittbreite %.0f mm    ·    Achsen %@",
                              settings.axis.axisName,settings.level,settings.width*1000,settings.axis.labels)
        text(cutLabel.replacingOccurrences(of:".",with:","),position:CGPoint(x:32,y:68),color:ink,size:10)
        draw(c,rect:rect,layout:layout,paper:true)
        c.setStrokeColor(ink.withAlphaComponent(0.4).cgColor)
        c.setLineWidth(0.5)
        c.stroke(rect)
        var summary = "\(slice.observations) Messpunkte"
        if lines { summary += "     ·     \(slice.lines.count) automatisch erkannte Kanten" }
        if !trace.edges.isEmpty {
            summary += String(format:"     ·     %@ %.3f m",trace.closed ? "Umfang":"Strecke",trace.length)
        }
        if let area = trace.area { summary += String(format:"     ·     Fläche %.2f m²",area) }
        text(summary.replacingOccurrences(of:".",with:","),position:CGPoint(x:32,y:box.maxY-66),color:accent,
             size:10,weight:.semibold,limit:rect.width)
        text("Punkte und Kanten prüfen. Der Maßstab gilt beim Ausdruck auf A4 mit 100 %.",position:CGPoint(x:32,y:box.maxY-45),
             color:ink,size:10)
        text("Das rote Kreuz zeigt den projizierten Scanursprung, sofern er im Ausschnitt liegt.",position:CGPoint(x:32,y:box.maxY-30),
             color:ink,size:9)
    }

    enum Format: String { case pdf,png,flat,world }
    func export(_ format: Format,title: String) throws -> URL {
        let ext = format == .pdf ? "pdf" : (format == .png ? "png":"dxf")
        let folder = try exportURL(ext).deletingLastPathComponent()
        let file = folder.appendingPathComponent("RaumScan-"+slice.settings.axis.rawValue+(format == .world ? "-3D":"")+"."+ext)
        switch format {
        case .pdf:
            let pdf = UIGraphicsPDFRenderer(bounds:page)
            try pdf.writePDF(to:file) { context in
                context.beginPage()
                sheet(context.cgContext,title:title)
            }
        case .png:
            let options = UIGraphicsImageRendererFormat()
            options.opaque = true
            options.scale = 3
            options.preferredRange = .standard
            let render = UIGraphicsImageRenderer(bounds:page,format:options)
            let data = render.pngData { context in sheet(context.cgContext,title:title) }
            try data.write(to:file,options:.atomic)
        case .flat,.world:
            try CADSection.write(slice,trace:trace,showLines:lines,spatial:format == .world,to:file)
        }
        return file
    }
}
