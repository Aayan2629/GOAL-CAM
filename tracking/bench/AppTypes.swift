import Foundation

// The bits of the app that Positions.swift needs, so the bench builds by itself. Not for the app.

enum Side: String, Codable { case a = "A", b = "B" }

func localNow() -> Double { ProcessInfo.processInfo.systemUptime }
