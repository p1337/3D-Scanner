import Foundation

func testFeed() {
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
    print("Black frames, stalled stream, recovered depth, timers and active recording guard OK")
}
