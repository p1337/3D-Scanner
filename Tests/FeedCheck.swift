import Foundation

func testFeed() {
    var testFeed = FeedHealth(started:0)
    func advice(_ now:Double) -> SensorAdvice {
        testFeed.advice(now:now,permissionDenied:false,previewOnly:false,weak:false)
    }
    precondition(advice(1)==SensorAdvice.waiting && advice(5)==SensorAdvice.stopped)
    precondition(testFeed.advice(now:1,permissionDenied:true,previewOnly:false,weak:false)==SensorAdvice.permission)
    func classify(_ z:Float,confidence:UInt8=2) -> RangeProbe {
        let pixels=[Float](repeating:z,count:40*37)
        let q=[UInt8](repeating:confidence,count:48*37)
        return pixels.withUnsafeBytes { raw in
            q.withUnsafeBytes { quality in
                RangeProbe.sample(raw.baseAddress!,width:33,height:37,pitch:40*4,
                                  confidence:quality.baseAddress,qualityPitch:48,intrinsics:SIMD4<Float>(1,1,0.5,0.5))!
            }
        }
    }
    let near=classify(0.1),far=classify(6),bad=classify(1.3,confidence:0)
    precondition(near.near==near.count && near.problem==SensorAdvice.near)
    precondition(far.far==far.count && far.problem==SensorAdvice.far)
    precondition(bad.rejected==bad.count && bad.problem==SensorAdvice.lowConfidence)
    precondition(classify(4.85).far>0 && classify(4.85).accepted>0)
    precondition(classify(1.8).ratio==100)
    for value in [Float.nan,.infinity,-.infinity,-0.5,0] {
        let empty=classify(value)
        precondition(empty.problem==SensorAdvice.noReturn && empty.empty==empty.count)
    }
    func send(_ time:Double,_ probe:RangeProbe) {
        testFeed.receive(at:time,width:33,height:37,valid:probe.accepted,dim:false,grayscale:false,
                         tracking:"Test",inertial:true,calibration:"ARKit",probe:probe)
    }
    var sparse=FeedHealth(started:0)
    sparse.receive(at:0,width:256,height:192,valid:32,dim:true,grayscale:true,tracking:"Sucht",inertial:false,calibration:"LiDAR")
    precondition(sparse.samples.hasSuffix("< 1 %"))
    send(6,near)
    send(11,near)
    precondition(advice(11)==SensorAdvice.near && !testFeed.tryDirect(at:11,direct:false,recording:false))
    send(12,far)
    precondition(advice(12)==SensorAdvice.far && !testFeed.tryDirect(at:12,direct:false,recording:false))
    send(13,bad)
    precondition(advice(13)==SensorAdvice.lowConfidence && testFeed.tryDirect(at:13,direct:false,recording:false))
    precondition(!testFeed.tryDirect(at:13,direct:false,recording:true))
    send(15,classify(1.6))
    precondition(advice(15)==SensorAdvice.ready && !testFeed.tryDirect(at:15,direct:false,recording:false))
    precondition(testFeed.advice(now:15,permissionDenied:false,previewOnly:false,weak:true)==SensorAdvice.flat)
    precondition(testFeed.advice(now:15,permissionDenied:false,previewOnly:true,weak:false)==SensorAdvice.calibration)
    precondition(advice(18)==SensorAdvice.stopped)
    print("Depth help: rejected confidence, 5 m radius, near and far, dark and permission recovery OK")
    var testPixels = [Float](repeating:1.4,count:10*12)
    for (i,p) in [Float.nan,-Float.infinity,Float.infinity,-2.0,0.19,0.20,1.8,5,5.01,12].enumerated() { testPixels[i] = p }
    testPixels.withUnsafeBytes { raw in
        let data = RangePreview.render(raw.baseAddress!,width:10,height:10,stride:48)!
        precondition(data.count==100 && data[0...4].allSatisfy{$0==0} && data[5]>data[6] && data[6]>data[7])
        precondition(data[7]>0 && data[8]==0 && data[9]==0 && data[10]>0)
        precondition(RangePreview.render(raw.baseAddress!,width:10,height:10,stride:39)==nil)
    }
    var view = ViewCoverage()
    for i in 0..<12 {
        let a = Float(i)*Float.pi/6
        let pos = V(sin(a),0,cos(a))
        view.update(camera:pos,direction:pos,target:.zero)
        precondition(view.directions==0)
    }
    for i in 0..<12 {
        let a = Float(i)*Float.pi/6
        let pos = V(sin(a),0,cos(a))
        view.update(camera:pos,direction:-pos,target:.zero)
    }
    precondition(view.directions==12 && view.upper==0 && view.lower==0)
    for h in [-0.8,0.8] {
        for i in 0..<12 {
            let a = Float(i)*Float.pi/6
            let pos = V(sin(a),Float(h),cos(a))
            view.update(camera:pos,direction:-pos,target:.zero)
        }
    }
    precondition(view.upper==12 && view.lower==12 && view.directions==12)
    print("Depth-only preview, 36 camera directions and rejected backs OK")
    var monitor = FeedHealth(started:10)
    precondition(!monitor.missing(at:13.9))
    precondition(monitor.missing(at:14))
    precondition(monitor.tryDirect(at:14,direct:false,recording:false))
    precondition(!monitor.tryDirect(at:14,direct:false,recording:true))
    precondition(!monitor.tryDirect(at:14,direct:true,recording:false))
    func receive(_ now: Double,_ dim: Bool,_ valid: Int) {
        monitor.receive(at:now,width:256,height:192,valid:valid,dim:dim,grayscale:dim,
                        tracking:"Test",inertial:true,calibration:"Test")
    }
    receive(14.1,true,12)
    precondition(!monitor.tryDirect(at:15,direct:false,recording:false))
    receive(15.7,true,0)
    precondition(monitor.tryDirect(at:15.7,direct:false,recording:false))
    precondition(!monitor.tryDirect(at:15.7,direct:false,recording:true))
    receive(16,true,20_000)
    precondition(!monitor.tryDirect(at:16.5,direct:false,recording:false))
    precondition(!monitor.missing(at:17.2))
    receive(18,false,45)
    precondition(monitor.missing(at:18))
    precondition(!monitor.tryDirect(at:18,direct:false,recording:false))
    receive(18.5,false,45000)
    precondition(!monitor.missing(at:18.55) && monitor.lastGood==18.5 && monitor.darkSince==nil)
    precondition(monitor.samples.hasSuffix("91 %"))
    for t in [19.0,20.5,22.0,22.3] {
        monitor.receive(at:t,width:0,height:0,valid:0,dim:false,grayscale:false,tracking:"Sucht",inertial:true,calibration:"ARKit")
    }
    precondition(monitor.tryDirect(at:22.3,direct:false,recording:false))
    precondition(!monitor.tryDirect(at:22.3,direct:false,recording:true))
    receive(23,false,1000)
    precondition(!monitor.tryDirect(at:23,direct:false,recording:false))
    var gate = ResumeGate()
    precondition(gate.resume(now:2))
    gate.interrupt()
    precondition(!gate.ready && !gate.resume(now:2.1))
    for (time,good) in [(2.1,true),(2.18,true),(2.22,false),(2.3,true),(2.4,true)] {
        gate.observe(time:time,matched:good)
        precondition(!gate.ready)
    }
    gate.observe(time:2.52,matched:true)
    precondition(gate.ready && !gate.resume(now:3.1)) // stale
    for t in [3.2,3.8,3.91] {gate.observe(time:t,matched:true)}
    precondition(!gate.ready)
    gate.observe(time:4.03,matched:true)
    precondition(gate.ready && gate.resume(now:4.07) && !gate.required)
    let auto=DepthFilter.automatic
    receive(23.1,true,1)
    precondition(!auto.retry(monitor,at:23.2,active:false,filtered:true))
    receive(25.3,true,1)
    precondition(auto.retry(monitor,at:25.4,active:false,filtered:true))
    precondition(!auto.retry(monitor,at:25.4,active:true,filtered:true))
    precondition(!auto.retry(monitor,at:25.4,active:false,filtered:false))
    precondition(!auto.retry(monitor,at:26.8,active:false,filtered:true))
    precondition(!DepthFilter.smooth.retry(monitor,at:25.4,active:false,filtered:true))
    precondition(!DepthFilter.unfiltered.initial && auto.initial)
    receive(25.6,true,3000)
    precondition(!auto.retry(monitor,at:25.7,active:false,filtered:true))
    print("Interrupted scan rejects stale or discontinuous poses and filtering stays fixed during capture")
    var signal = TrackingSignal()
    for (i,v) in [true,false,false,true,false,false,false,false].enumerated() {
        precondition(signal.receive(at:Double(i)*0.1,valid:v)==nil)
    }
    precondition(signal.receive(at:0.80,valid:false) == .lost)
    precondition(signal.receive(at:1.55,valid:false)==nil && signal.lost)
    precondition(signal.receive(at:1.59,valid:true)==nil)
    precondition(signal.receive(at:1.67,valid:false)==nil && signal.lost)
    precondition(signal.receive(at:1.69,valid:true)==nil)
    precondition(signal.receive(at:1.91,valid:true) == .recovered)
    precondition(signal.receive(at:2.1,valid:true)==nil && !signal.lost)
    print("Black frames, stalled stream, recovered depth, timers and active recording guard OK")
}
