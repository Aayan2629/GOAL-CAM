import Foundation

let args = CommandLine.arguments
func value(_ name: String) -> String? { args.firstIndex(of: name).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }

switch args.dropFirst().first {
case "goals": testGoals()
case "people": testPeople()
case "camera": testCamera()
case "video": watchVideo()
case "twice": testTwice()
case "follow": followDetections()
case "sample": writeSample()
default: print("Usage: trackbench goals|people|camera|video|sample|follow|twice. See README.md.")
}
