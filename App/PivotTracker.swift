import Foundation
import simd

/// An explicitly fixed optical center is a physical assumption rather than a
/// fallback for walking. Rotation comes directly from the gravity-corrected
/// IMU. Measured depth only validates overlap, never invents translation.
final class PivotTracker {
    private struct Key {
        let frame:DepthSnapshot
        let pose:simd_float4x4
    }
    private var reference:simd_float4x4?
    private var first:Key?
    private var anchor:Key?
    private var last:MotionReading?
    private var seen:UInt32=0
    private(set) var warning = ""
    private(set) var agreement:Float = 1
    var coverage:UInt32 {seen}

    private func compare(_ frame:DepthSnapshot,to key:Key,pose:simd_float4x4) -> RSPivotCheck {
        var relative=simd_mul(key.pose.inverse,pose)
        return withUnsafeBytes(of:&relative) { matrix in
            rsPivotCheck(key.frame.value,frame.value,matrix.bindMemory(to:Float.self).baseAddress)
        }
    }

    private func reject(_ reason:String) -> ScanPose? {
        warning=reason
        return nil
    }
    func next(depth:DepthSnapshot,time:Double,motion:MotionReading?,collect:Bool) -> ScanPose? {
        guard let motion,abs(motion.time-time)<=0.095 else {
            return reject("Standscan · auf Bewegungsdaten warten")
        }
        let rotation=motion.orientation
        let prior=last
        last=motion
        guard simd_length_squared(motion.acceleration)<2.25 else {
            return reject("Kamera am Standort halten · langsam drehen")
        }
        if let prior {
            let delta=motion.time-prior.time
            if delta>0.004 && delta<0.24 {
                let relative=simd_mul(prior.orientation.inverse,rotation)
                let cosine=(relative[0].x+relative[1].y+relative[2].z-1)*0.5
                if cosine<cos(Float(delta)*1.1+0.006) {
                    return reject("Langsamer um die Kamera drehen")
                }
            }
        }
        guard depth.value.count>=80 else {return reject("Zu wenig Tiefenwerte")}
        let origin=reference ?? DepthTracker.leveled(rotation).inverse
        var pose=simd_mul(origin,rotation)
        pose[3]=SIMD4<Float>(0,0,0,1)
        guard abs(simd_determinant(pose)-1)<0.002 else {return reject("Ungültige Drehlage")}
        let key=Key(frame:depth,pose:pose)
        if let first,let anchor {
            let test=compare(depth,to:anchor,pose:pose)
            var accepted=test.accepted==1
            var quality=test.agreement
            if first.frame !== anchor.frame && (!accepted || simd_dot(pose[2],first.pose[2])>0.90) {
                let initial=compare(depth,to:first,pose:pose)
                if initial.overlap>0.38 && initial.pairs>=76 {
                    guard initial.accepted==1 else {return reject("Zur ersten Kameraposition zurückkehren")}
                    if !accepted {
                        self.anchor=first
                        accepted=true
                        quality=initial.agreement
                    }
                }
            }
            guard accepted else {
                return reject(test.overlap<0.22 ? "Zur letzten Blickrichtung zurückdrehen":"Standort prüfen · Kamera nicht verschieben")
            }
            agreement=quality
            if simd_dot(anchor.pose[2],pose[2])<0.968 || test.overlap<0.44 {self.anchor=key}
        } else {
            reference=origin
            first=key
            anchor=key
        }
        if collect && abs(pose[2].y)<0.45 {
            let heading=atan2(-pose[2].x,pose[2].z)
            let sector=(Int((heading*12/Float.pi).rounded())+24)%24
            seen |= UInt32(1)<<sector
        }
        warning=""
        return ScanPose(camera:pose,alignment:nil,viaAR:false)
    }
}
