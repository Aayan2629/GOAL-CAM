import Foundation

/// Something ball-shaped that moved, in full-picture pixels.
struct BallSpot: Equatable {
    var centre: Vec2
    var diameter: Double
    /// Long side over short side. 1 is a circle, and a fast ball smears longer.
    var stretch: Double
    /// Average brightness, 0 to 255. Helps tell the ball from a head or a shirt.
    var shade: Double
}

/// Finds small round moving things by comparing each frame with a remembered picture of the empty scene.
/// It uses no trained model. The camera has to stay still with its focus locked.
final class BallFinder {
    struct Region: Equatable {
        var x: Int, y: Int, width: Int, height: Int
        init(x: Int, y: Int, width: Int, height: Int) {
            self.x = x; self.y = y; self.width = width; self.height = height
        }
    }

    private let region: Region
    private let step: Int
    private let w: Int, h: Int
    /// Remembered scene, brightness times 256.
    private var scene: [Int32]
    private var small: [UInt8]
    private var mask: [UInt8]
    private var grown: [UInt8]
    private var cleaned: [UInt8]
    private var stack: [Int32] = []
    private var frames = 0
    private var noise = 3.0
    private let minDiameter: Double, maxDiameter: Double

    /// `step` 2 looks at every 2x2 block as one pixel. Diameters are in full-picture pixels.
    init(region: Region, step: Int, minDiameter: Double, maxDiameter: Double) {
        self.region = region
        self.step = step
        w = region.width / step
        h = region.height / step
        scene = .init(repeating: 0, count: w * h)
        small = .init(repeating: 0, count: w * h)
        mask = small
        grown = small
        cleaned = small
        self.minDiameter = minDiameter
        self.maxDiameter = maxDiameter
    }

    /// `luma` is the brightness plane of a 420 video frame.
    func find(luma: UnsafePointer<UInt8>, bytesPerRow: Int) -> [BallSpot] {
        shrink(luma, bytesPerRow)
        frames += 1
        if frames == 1 {
            for i in small.indices { scene[i] = Int32(small[i]) << 8 }
            return []
        }
        followExposure()
        compare()
        close()
        // A shaking net draws moving lines across a ball lying in it. Once anything thin is rubbed out, a big
        // enough ball stands clear. Small far-off balls would be rubbed out too, so look both ways.
        clear()
        let clean = blobs(&cleaned, atLeast: 12)
        return clean + blobs(&mask, atLeast: 0).filter { s in
            !clean.contains { hypot($0.centre.x - s.centre.x, $0.centre.y - s.centre.y) < $0.diameter / 2 }
        }
    }

    private func shrink(_ luma: UnsafePointer<UInt8>, _ rowBytes: Int) {
        let step = step, w = w, h = h, half = step * step / 2, area = step * step
        small.withUnsafeMutableBufferPointer { out in
            for y in 0..<h {
                let row = luma + (region.y + y * step) * rowBytes + region.x
                if step == 1 {
                    for x in 0..<w { out[y * w + x] = row[x] }
                } else if step == 2 {
                    let next = row + rowBytes
                    for x in 0..<w {
                        let a = 2 * x
                        out[y * w + x] = UInt8((Int(row[a]) + Int(row[a + 1]) + Int(next[a]) + Int(next[a + 1]) + 2) >> 2)
                    }
                } else {
                    for x in 0..<w {
                        var sum = half
                        for j in 0..<step { for i in 0..<step { sum += Int(row[j * rowBytes + x * step + i]) } }
                        out[y * w + x] = UInt8(sum / area)
                    }
                }
            }
        }
    }

    /// The camera may brighten or darken the whole picture as the light changes. Do the same to the memory.
    private func followExposure() {
        var now = 0, before = 0
        for i in stride(from: 0, to: w * h, by: 7) where mask[i] == 0 {
            now += Int(small[i]) << 8
            before += Int(scene[i])
        }
        guard before > 0 else { return }
        let gain = Double(now) / Double(before)
        guard abs(gain - 1) > 0.003, gain > 0.5, gain < 2 else { return }
        let k = Int64(gain * 65536)
        scene.withUnsafeMutableBufferPointer { b in
            for i in b.indices { b[i] = Int32(min(65280, (Int64(b[i]) * k) >> 16)) }
        }
    }

    private func compare() {
        let count = w * h
        // Early frames learn fast. After that, still parts settle in about a second and changed parts in
        // a couple of minutes, so a ball lying in the net isn't mistaken for part of the scene.
        let quick = Int32(max(4, 256 / (frames + 1)))
        let slow = Int32(frames < 30 ? 16 : 0)
        let creep: Int32 = frames % 32 == 0 ? 1 : 0
        let limit = Int32(max(14, noise * 5) * 256)
        var total = 0, quiet = 0
        small.withUnsafeBufferPointer { s in
            scene.withUnsafeMutableBufferPointer { b in
                mask.withUnsafeMutableBufferPointer { m in
                    for i in 0..<count {
                        let d = (Int32(s[i]) << 8) - b[i]
                        let far = abs(d)
                        if far > limit {
                            m[i] = 1
                            b[i] += (d * slow) >> 8
                            b[i] += (d >> 8) * creep
                        } else {
                            m[i] = 0
                            b[i] += (d * quick) >> 8
                            total += Int(far)
                            quiet += 1
                        }
                    }
                }
            }
        }
        if quiet > 0 { noise += (Double(total) / Double(quiet) / 256 * 1.25 - noise) * 0.05 }
    }

    /// Fills the thin gaps that net cords cut through a ball.
    private func close() {
        pass(mask, &grown, grow: true)
        pass(grown, &mask, grow: false)
    }

    /// Rubs out anything thinner than about five pixels.
    private func clear() {
        pass(mask, &grown, grow: false)
        pass(grown, &cleaned, grow: false)
        pass(cleaned, &grown, grow: true)
        pass(grown, &cleaned, grow: true)
    }

    private func pass(_ from: [UInt8], _ to: inout [UInt8], grow: Bool) {
        let w = w, h = h
        from.withUnsafeBufferPointer { a in
            to.withUnsafeMutableBufferPointer { o in
                for i in 0..<w { o[i] = 0; o[(h - 1) * w + i] = 0 }
                for y in 1..<(h - 1) {
                    o[y * w] = 0; o[y * w + w - 1] = 0
                    for x in 1..<(w - 1) {
                        let i = y * w + x
                        o[i] = grow ? a[i] | a[i - 1] | a[i + 1] | a[i - w] | a[i + w]
                                    : a[i] & a[i - 1] & a[i + 1] & a[i - w] & a[i + w]
                    }
                }
            }
        }
    }

    /// `atLeast` is the smallest diameter to report, in worked pixels.
    private func blobs(_ mask: inout [UInt8], atLeast: Double) -> [BallSpot] {
        var found: [BallSpot] = []
        let w = w, h = h
        let minD = max(atLeast, minDiameter / Double(step)), maxD = maxDiameter / Double(step)
        let maxArea = Int(maxD * maxD * 6)
        mask.withUnsafeMutableBufferPointer { m in
            for start in 0..<(w * h) where m[start] == 1 {
                stack.removeAll(keepingCapacity: true)
                stack.append(Int32(start))
                m[start] = 2
                var n = 0, light = 0, sx = 0, sy = 0, sxx = 0, syy = 0, sxy = 0
                var x0 = w, x1 = 0, y0 = h, y1 = 0
                while let top = stack.popLast() {
                    let i = Int(top), x = i % w, y = i / w
                    n += 1; light += Int(small[i]); sx += x; sy += y; sxx += x * x; syy += y * y; sxy += x * y
                    x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y)
                    if x > 0, m[i - 1] == 1 { m[i - 1] = 2; stack.append(top - 1) }
                    if x < w - 1, m[i + 1] == 1 { m[i + 1] = 2; stack.append(top + 1) }
                    if y > 0, m[i - w] == 1 { m[i - w] = 2; stack.append(top - Int32(w)) }
                    if y < h - 1, m[i + w] == 1 { m[i + w] = 2; stack.append(top + Int32(w)) }
                }
                // Cut off by the edge, so its size can't be trusted.
                guard n >= 6, n <= maxArea, x0 > 1, y0 > 1, x1 < w - 2, y1 < h - 2 else { continue }
                let c = Double(n), mx = Double(sx) / c, my = Double(sy) / c
                let vx = Double(sxx) / c - mx * mx + 1.0 / 12, vy = Double(syy) / c - my * my + 1.0 / 12
                let vxy = Double(sxy) / c - mx * my
                let mid = (vx + vy) / 2, off = ((vx - vy) * (vx - vy) / 4 + vxy * vxy).squareRoot()
                let long = 4 * (mid + off).squareRoot(), short = 4 * max(mid - off, 0.02).squareRoot()
                let aspect = long / short
                // A fast ball smears into a capsule, whose short side still gives the ball's size.
                let diameter = short / (1 + 0.155 * min(1, (aspect - 1) / 3))
                let fill = c / (.pi / 4 * long * short)
                guard diameter >= minD, diameter <= maxD, aspect < 7, fill > 0.8 else { continue }
                let s = Double(step)
                found.append(.init(centre: Vec2(Double(region.x) + (mx + 0.5) * s, Double(region.y) + (my + 0.5) * s),
                                   diameter: diameter * s, stretch: aspect, shade: Double(light) / c))
            }
        }
        return found
    }
}
