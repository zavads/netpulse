import Foundation
var policy = BandPolicy()
func tick(_ seconds: Double, _ band: RadioBand? = .low, home: Bool = true, enabled: Bool = true) -> (Bool, Bool) {
    policy.observe(home: home, band: band, enabled: enabled, now: Date(timeIntervalSince1970: seconds))
}
for i in stride(from: 0.0, through: 120.0, by: 15) { precondition(tick(i, home: false) == (false, false)) }
for i in stride(from: 135.0, through: 180.0, by: 15) { precondition(tick(i) == (false, false)) }
precondition(tick(195) == (true,true))
precondition(tick(210) == (false,false))
precondition(tick(225,.six) == (false,false))
for i in stride(from: 240.0, through: 285.0, by: 15) { precondition(tick(i) == (false, false)) }
precondition(tick(300) == (true,false))
precondition(tick(2200) == (false,false))
for i in stride(from: 2215.0, through: 2245.0, by: 15) { precondition(tick(i) == (false, false)) }
precondition(tick(2260, enabled: false) == (true,false))
precondition(tick(2275,.five) == (false,false))
precondition(tick(2290,nil) == (false,false))
precondition(BandPolicy.preferred([(.five,-33),(.six,-62),(.six,-50)],target:nil) == 2)
precondition(BandPolicy.preferred([(.five,-39),(.six,-87)],target:nil) == 0)
precondition(BandPolicy.preferred([(.five,-39),(.six,-87)],target:.six) == nil)
precondition(BandPolicy.preferred([(.low,-30)],target:nil) == nil)
precondition(BandPolicy.preferred([(.five,-48),(.six,-53)],target:.five) == 0)
print("BandPolicy checks passed")
