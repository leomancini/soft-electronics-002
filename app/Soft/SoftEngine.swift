import CoreGraphics
import Foundation

/// A copy of the firmware's visualizations (soft/soft.ino), with the same integer math so
/// the app's previews match the board's screen pixel for pixel. If you change a `draw*()`
/// function, `hsv()` or `buildLut()` in the firmware, change this to match.
enum SoftEngine {
    static let W = 135, H = 240
    static let wrap = 4096.0   // phase wraps here; every time term repeats within it

    static let sinT: [Int] = (0..<256).map { Int(127 * sin(Double($0) * 2 * Double.pi / 256)) }
    @inline(__always) static func isin(_ a: Int) -> Int { sinT[a & 255] }

    // tables built once, as in initTables()
    static let fallTab: [Int] = (0..<H).map { d in let g = 255 - ((d * 3) >> 1); return g > 0 ? (g * g) >> 8 : 0 }
    static let tunDist: [Int] = (0..<(120 * 68)).map { i in
        let dx = 2 * (i % 68), dy = 2 * (i / 68) + 1
        return Int(sqrt(Double(dx * dx + dy * dy)))
    }
    static let tunAng: [Int] = (0..<(120 * 68)).map { i in
        let dx = 2 * (i % 68), dy = 2 * (i / 68) + 1
        return Int(atan2(Double(dy), Double(dx)) * 128 / Double.pi)
    }
    static let noiseT: [Int] = {
        var r: UInt32 = 12345
        return (0..<256).map { _ in r = r &* 1103515245 &+ 12345; return Int((r >> 16) & 255) }
    }()
    static let smooth32: [Int] = (0..<32).map { i in (i * i * (96 - 2 * i) * 256) / 32768 }
    static let cellOf: [Int] = (0..<600).map { $0 / cell + 1 }
    static let pairSqrt: [Int] = (0..<1500).map { Int(sqrt(Double($0 * 16)) / 4) }
    static let pairInv: [Int] = (0..<64).map { 2048 / (8 * $0 + 1) }
    static let threadProf = [60, 140, 195, 230, 250, 255, 255, 250, 230, 195, 140, 60]

    // MARK: color

    /// Integer HSV -> RGB (h wraps at 256).
    static func hsv(_ h: Int, _ s: Int, _ v: Int) -> (Int, Int, Int) {
        let h = h & 255
        let region = h / 43, rem = (h - region * 43) * 6
        let p = (v * (255 - s)) >> 8
        let q = (v * (255 - ((s * rem) >> 8))) >> 8
        let t = (v * (255 - ((s * (255 - rem)) >> 8))) >> 8
        switch region {
        case 0: return (v, t, p)
        case 1: return (q, v, p)
        case 2: return (p, v, t)
        case 3: return (p, q, v)
        case 4: return (t, p, v)
        default: return (v, p, q)
        }
    }

    /// RGB565 like the panel, expanded back to 8 bits, as RGBX bytes in a UInt32.
    static func to565(_ r: Int, _ g: Int, _ b: Int) -> UInt32 {
        let r = r & 0xF8, g = g & 0xFC, b = b & 0xF8
        return UInt32(r | r >> 5) | UInt32(g | g >> 6) << 8 | UInt32(b | b >> 5) << 16 | 0xFF00_0000
    }

    /// The 256-entry color table for a style in the given hue. Topo (no stops) is built
    /// from a formula: terraces with a contour line at each step.
    static func buildLut(_ stops: [[Int]], hue: Int) -> [UInt32] {
        var L = [UInt32](repeating: 0, count: 256)
        if stops.count < 2 {
            for i in 0..<256 {
                let band = i >> 5, w = i & 31
                let c = w < 2 ? hsv(hue + 16, 50, 255) : hsv(hue + band * 5, 230 - band * 20, 40 + band * 26)
                L[i] = to565(c.0, c.1, c.2)
            }
            return L
        }
        let c = stops.map { hsv(hue + $0[1], $0[2], $0[3]) }
        var j = 0
        for i in 0..<256 {
            while j < stops.count - 2 && i > stops[j + 1][0] { j += 1 }
            let span = stops[j + 1][0] - stops[j][0], f = i - stops[j][0]
            let a = c[j], b = c[j + 1]
            L[i] = to565(a.0 + (b.0 - a.0) * f / span, a.1 + (b.1 - a.1) * f / span, a.2 + (b.2 - a.2) * f / span)
        }
        return L
    }

    // MARK: visualizations

    /// Fills out[] with a palette index per pixel. t = whole phase units, zoom as on the board.
    static func draw(_ viz: Int, _ out: UnsafeMutablePointer<UInt8>, t: Int, zoom: Double) {
        let zf = Float(zoom)
        let kq = Int(Float(256) / zf)
        switch viz {
        case 0: plasma(out, t, zf)
        case 1: silk(out, t, kq)
        case 2: lava(out, t, kq)
        case 3: ripples(out, t, kq)
        case 4: aurora(out, t, kq)
        case 5: tunnel(out, t, kq)
        case 6: kaleido(out, t, kq)
        case 7: topo(out, t, kq)
        case 8: bloom(out, t, kq)
        case 9: groovy(out, t, kq)
        case 10: swirl(out, t, kq)
        case 11: weave(out, t, kq)
        case 12: cells(out, t, kq)
        case 13: fog(out, t, kq)
        case 14: wobble(out, t, kq)
        default: dots(out, t, kq)
        }
    }

    static func plasma(_ out: UnsafeMutablePointer<UInt8>, _ t: Int, _ zoom: Float) {
        let k = Float(1) / zoom, t2 = t >> 1
        var col = [Int](repeating: 0, count: W), row = [Int](repeating: 0, count: H), diag = [Int](repeating: 0, count: W + H)
        for x in 0..<W { col[x] = isin(Int(Float(x * 3) * k) + t) }
        for y in 0..<H { row[y] = isin(Int(Float(y * 2) * k) - t) + isin(Int(Float(y) * k / 2) + t2) }
        for i in 0..<(W + H) { diag[i] = isin(Int(Float(i * 2) * k) + t2) }
        var o = 0
        for y in 0..<H {
            for x in 0..<W {
                out[o] = UInt8((((col[x] + row[y] + diag[x + y]) >> 2) + t) & 255); o += 1
            }
        }
    }

    static func silk(_ out: UnsafeMutablePointer<UInt8>, _ t: Int, _ kq: Int) {
        var o = 0
        for y in 0..<H {
            let sy = (y * kq) >> 8, wy = isin(sy * 2 - t) >> 1
            for x in 0..<W {
                let sx = (x * kq) >> 8
                let a = sx * 2 + sy * 3 - t + wy + (isin(sx * 3 + (t >> 1)) >> 1) + isin(((sx + sy) >> 1) + (t >> 2))
                out[o] = UInt8(isin(a) + 128); o += 1
            }
        }
    }

    static func lava(_ out: UnsafeMutablePointer<UInt8>, _ t: Int, _ kq: Int) {
        let n = 5
        var bx = [Int](repeating: 0, count: n), by = bx, r2 = bx, dy2 = bx
        for i in 0..<n {
            bx[i] = 67 + ((isin((t >> 2) * (1 + i % 3) + i * 51) * 50) >> 7)
            by[i] = 120 + ((isin((t >> 3) * (1 + i % 2) + i * 97 + 64) * 95) >> 7)
            let r = ((16 + i * 3) * 256) / kq
            r2[i] = r * r * 64
        }
        var o = 0
        for y in 0..<H {
            for i in 0..<n { dy2[i] = (y - by[i]) * (y - by[i]) }
            for x in 0..<W {
                var s = 0
                for i in 0..<n { let dx = x - bx[i]; s += r2[i] / (dx * dx + dy2[i] + 1) }
                out[o] = UInt8(s > 127 ? 255 : s * 2); o += 1
            }
        }
    }

    static func ripples(_ out: UnsafeMutablePointer<UInt8>, _ t: Int, _ kq: Int) {
        let ax = 67 + ((isin((t >> 2) + 10) * 45) >> 7), ay = 120 + ((isin((t >> 3) + 64) * 85) >> 7)
        let bx = 67 + ((isin((t >> 2) * 2 + 140) * 50) >> 7), by = 120 + ((isin((t >> 3) * 3 + 200) * 90) >> 7)
        let m = kq * 10
        var o = 0
        for y in 0..<H {
            let day = (y - ay) * (y - ay), dby = (y - by) * (y - by)
            // floor(sqrt()) of each distance, stepped along the row
            var d0 = Int(sqrt(Double(ax * ax + day))), d1 = Int(sqrt(Double(bx * bx + dby)))
            for x in 0..<W {
                let n0 = (x - ax) * (x - ax) + day, n1 = (x - bx) * (x - bx) + dby
                while d0 * d0 > n0 { d0 -= 1 }
                while (d0 + 1) * (d0 + 1) <= n0 { d0 += 1 }
                while d1 * d1 > n1 { d1 -= 1 }
                while (d1 + 1) * (d1 + 1) <= n1 { d1 += 1 }
                let v = isin(((d0 * m) >> 8) - t * 2) + isin(((d1 * m) >> 8) - t * 2)
                out[o] = UInt8((v >> 1) + 128); o += 1
            }
        }
    }

    static func aurora(_ out: UnsafeMutablePointer<UInt8>, _ t: Int, _ kq: Int) {
        var top = [Int](repeating: 0, count: W), amp = top
        for x in 0..<W {
            let s = (x * kq) >> 8
            top[x] = 175 + ((isin(s * 2 + (t >> 1)) * 30) >> 7) + ((isin(s * 5 - t) * 10) >> 7)
            let a = 150 + ((isin(s * 7 + t) * 50) >> 7) + ((isin(s * 3 - (t >> 1) + 40) * 50) >> 7) + ((isin(s * 19 + (t >> 2)) * 25) >> 7)
            amp[x] = min(255, max(0, a))
        }
        var o = 0
        for y in 0..<H {
            for x in 0..<W {
                let dy = top[x] - y
                let f: Int
                if dy >= 0 { f = fallTab[dy < H ? dy : H - 1] } else { let g = 255 + dy * 26; f = g > 0 ? (g * g) >> 8 : 0 }
                out[o] = UInt8((amp[x] * f) >> 8); o += 1
            }
        }
    }

    static func tunnel(_ out: UnsafeMutablePointer<UInt8>, _ t: Int, _ kq: Int) {
        var o = 0
        for y in 0..<H {
            let down = y >= 120, ay = down ? y - 120 : 119 - y
            for x in 0..<W {
                let right = x >= 67, ax = right ? x - 67 : 67 - x
                let a = tunAng[ay * 68 + ax], d = tunDist[ay * 68 + ax]
                let ang = (right ? (down ? a : 256 - a) : (down ? 128 - a : 128 + a)) & 255
                out[o] = d >= 16 ? UInt8(((kq * 48) / (d + 6) + t * 2 + ang + (isin(ang * 3 + t) >> 3)) & 255) : 0
                o += 1
            }
        }
    }

    static func kaleido(_ out: UnsafeMutablePointer<UInt8>, _ t: Int, _ kq: Int) {
        var o = 0
        for y in 0..<H {
            for x in 0..<W {
                var fx = abs(x - 67), fy = abs(y - 120)
                if fx > fy { swap(&fx, &fy) }
                let u = (fx * kq) >> 8, w = (fy * kq) >> 8
                let v = isin(u * 3 + t) + isin(w * 2 - t + (isin(u * 2 + (t >> 1)) >> 2)) + isin(((u * w) >> 4) + (t >> 1))
                out[o] = UInt8(((v >> 1) + t) & 255); o += 1
            }
        }
    }

    static func topo(_ out: UnsafeMutablePointer<UInt8>, _ t: Int, _ kq: Int) {
        var o = 0
        for y in 0..<H {
            let sy = (y * kq) >> 8, ry = isin(((sy * 3) >> 1) - (t >> 2))
            for x in 0..<W {
                let sx = (x * kq) >> 8
                let v = isin(sx * 2 + (t >> 2)) + ry + isin(sx + sy + (t >> 3)) + isin((((sx - sy) * 3) >> 1) + (t >> 2) + 100)
                out[o] = UInt8((v >> 2) + 128); o += 1
            }
        }
    }
    static func bloom(_ out: UnsafeMutablePointer<UInt8>, _ t: Int, _ kq: Int) {
        var o = 0
        for y in 0..<H {
            let down = y >= 120, ay = down ? y - 120 : 119 - y
            for x in 0..<W {
                let right = x >= 67, ax = right ? x - 67 : 67 - x
                let a = tunAng[ay * 68 + ax], d = tunDist[ay * 68 + ax]
                let ang = (right ? (down ? a : 256 - a) : (down ? 128 - a : 128 + a)) & 255
                let petal = isin(ang * 6 + (t >> 2))
                let ring = isin(((d * kq) >> 6) - t * 2 + (petal >> 1))
                out[o] = UInt8((((ring + (petal >> 1)) * 170) >> 8) + 128); o += 1
            }
        }
    }

    static func groovy(_ out: UnsafeMutablePointer<UInt8>, _ t: Int, _ kq: Int) {
        var o = 0
        for y in 0..<H {
            let sy = (y * kq) >> 8, wy = isin(sy * 2 + t) >> 1
            for x in 0..<W {
                let sx = (x * kq) >> 8
                let w = sy * 2 + (isin(sx * 2 + wy - t) >> 1) + (isin(sx + sy + (isin(sx * 3 - (t >> 1)) >> 2) + (t >> 1)) >> 1)
                out[o] = UInt8((w - t * 2) & 255); o += 1
            }
        }
    }

    static func swirl(_ out: UnsafeMutablePointer<UInt8>, _ t: Int, _ kq: Int) {
        var o = 0
        for y in 0..<H {
            let down = y >= 120, ay = down ? y - 120 : 119 - y
            for x in 0..<W {
                let right = x >= 67, ax = right ? x - 67 : 67 - x
                let a = tunAng[ay * 68 + ax], d = tunDist[ay * 68 + ax]
                let ang = (right ? (down ? a : 256 - a) : (down ? 128 - a : 128 + a)) & 255
                let s = (d * kq) >> 8, twist = isin((s >> 1) - t) >> 2
                out[o] = UInt8((ang * 3 + s * 2 + twist - t * 3) & 255); o += 1
            }
        }
    }

    static func weave(_ out: UnsafeMutablePointer<UInt8>, _ t: Int, _ kq: Int) {
        var o = 0
        for y in 0..<H {
            let sy = (y * kq) >> 8
            for x in 0..<W {
                let sx = (x * kq) >> 8
                let yy = sy + (isin(sx * 2 + t) >> 4) + (t >> 3), xx = sx + (isin(sy * 2 - t + 64) >> 4)
                let hy = yy & 15, vx = xx & 15
                let inH = hy < 12, inV = vx < 12
                var idx = 8
                if inH && inV {
                    let hTop = (((yy >> 4) + (xx >> 4)) & 1) == 0
                    idx = hTop ? 40 + ((threadProf[hy] * 100) >> 8) : 150 + ((threadProf[vx] * 100) >> 8)
                } else if inH { idx = 40 + ((threadProf[hy] * 100) >> 8) }
                else if inV { idx = 150 + ((threadProf[vx] * 100) >> 8) }
                out[o] = UInt8(idx); o += 1
            }
        }
    }

    static let cell = 40, cgx = 12, cgy = 19
    static func cells(_ out: UnsafeMutablePointer<UInt8>, _ t: Int, _ kq: Int) {
        var cx = [Int](repeating: 0, count: cgx * cgy), cy = cx
        for j in 0..<cgy {
            for i in 0..<cgx {
                let h = (i * 73 + j * 151) & 255
                cx[j * cgx + i] = (i - 1) * cell + cell / 2 + ((isin((t >> 2) + h) * 14) >> 7)
                cy[j * cgx + i] = (j - 1) * cell + cell / 2 + ((isin((t >> 2) * 2 + h * 3 + 64) * 14) >> 7)
            }
        }
        var pa = [Int](repeating: 0, count: W / 2 + 1), pb = pa
        for y in 0..<H {
            let sy = (y * kq) >> 8
            if y & 1 == 0 {
                let cj = cellOf[sy]
                for x in stride(from: 0, to: W, by: 2) {
                    let sx = (x * kq) >> 8, ci = cellOf[sx]
                    var d1 = 1 << 30, d2 = 1 << 30, n1 = 0, n2 = 0
                    for r in 0..<3 {
                        let n0 = (cj + (r == 0 ? 0 : r == 1 ? -1 : 1)) * cgx + ci - 1
                        for n in n0..<(n0 + 3) {
                            let dx = sx - cx[n], dy = sy - cy[n], d = dx * dx + dy * dy
                            if d < d1 { d2 = d1; n2 = n1; d1 = d; n1 = n } else if d < d2 { d2 = d; n2 = n }
                        }
                    }
                    pa[x >> 1] = n1; pb[x >> 1] = n2
                }
            }
            for x in 0..<W {
                let sx = (x * kq) >> 8, a = pa[x >> 1], b = pb[x >> 1]
                let ax = sx - cx[a], ay = sy - cy[a], bx = sx - cx[b], by = sy - cy[b]
                let da = ax * ax + ay * ay, db = bx * bx + by * by
                let d1 = da < db ? da : db, d2 = da < db ? db : da
                let px = cx[a] - cx[b], py = cy[a] - cy[b]
                let edge = ((d2 - d1) * pairInv[pairSqrt[(px * px + py * py) >> 4]]) >> 8
                let inside = min(130, 20 + (d1 >> 3)), web = 255 - edge * 3
                out[y * W + x] = UInt8(web > inside ? web : inside)
            }
        }
    }

    static func fogRow(_ outRow: inout [Int], _ y: Int, _ x0: Int, _ kq: Int, _ sh: Int) {
        let m = (1 << sh) - 1, cy = (y >> sh) & 15, fy = smooth32[((y & m) << 5) >> sh]
        let r0 = cy * 16, r1 = ((cy + 1) & 15) * 16
        var col = [Int](repeating: 0, count: 17)
        for c in 0..<16 { col[c] = noiseT[r0 + c] + (((noiseT[r1 + c] - noiseT[r0 + c]) * fy) >> 8) }
        col[16] = col[0]
        for x in 0..<W {
            let sx = ((x * kq) >> 8) + x0, cx = (sx >> sh) & 15, fx = smooth32[((sx & m) << 5) >> sh]
            outRow[x] = col[cx] + (((col[cx + 1] - col[cx]) * fx) >> 8)
        }
    }

    static func fog(_ out: UnsafeMutablePointer<UInt8>, _ t: Int, _ kq: Int) {
        var a = [Int](repeating: 0, count: W), b = a
        for y in 0..<H {
            let sy = (y * kq) >> 8
            fogRow(&a, sy + (t >> 2), t >> 2, kq, 6)
            fogRow(&b, sy + (t >> 3) + 100, -(t >> 1), kq, 5)
            for x in 0..<W { out[y * W + x] = UInt8((a[x] * 2 + b[x]) / 3) }
        }
    }

    static func wobble(_ out: UnsafeMutablePointer<UInt8>, _ t: Int, _ kq: Int) {
        var o = 0
        for y in 0..<H {
            let sy = (y * kq) >> 8
            for x in 0..<W {
                let sx = (x * kq) >> 8
                let u = sx + (isin(sy * 2 + t) >> 3) + (isin(sx + sy - (t >> 1)) >> 4) + (t >> 2)
                let v = sy + (isin(sx * 3 - t) >> 3) + (isin(sy - sx + (t >> 1)) >> 4) - (t >> 3)
                let c = ((u >> 5) ^ (v >> 5)) & 1, shade = ((u & 31) + (v & 31)) * 2
                out[o] = UInt8(c != 0 ? 128 + shade : 127 - shade); o += 1
            }
        }
    }

    static func dots(_ out: UnsafeMutablePointer<UInt8>, _ t: Int, _ kq: Int) {
        let S = 11 * 256, half = S / 2, rmax = (half * 15) / 16
        var o = 0
        for y in 0..<H {
            let Y = y * kq, row = Y / S, ly = Y - row * S - half
            let shift = (row & 1) != 0 ? half : 0
            for x in 0..<W {
                let X = x * kq + shift, col = X / S, lx = X - col * S - half
                let f = 128 + (isin(col * 9 + t) + isin(row * 7 - t) + isin((col + row) * 5 + (t >> 1))) / 3
                let rr = (f * rmax) >> 8, d = lx * lx + ly * ly
                var cov = (((rr * rr - d) / (2 * rr + 1)) * 256) / kq + 128
                cov = cov < 0 ? 0 : cov > 255 ? 255 : cov
                let fg = 70 + ((f * 185) >> 8)
                out[o] = UInt8(12 + ((cov * (fg - 12)) >> 8)); o += 1
            }
        }
    }
}

/// Renders one style into a 135x240 CGImage.
final class SoftRenderer {
    private var idx = [UInt8](repeating: 0, count: SoftEngine.W * SoftEngine.H)
    private var px = [UInt32](repeating: 0, count: SoftEngine.W * SoftEngine.H)
    private var lut: [UInt32] = []
    private var lutKey: (Int, Int, [[Int]], Double, Double)?

    /// `warmth` (0...1) undoes a warm phone display (Night Shift) and `saturation` (1 = as is)
    /// scales colorfulness; 0 and 1 give the board's exact colors.
    func render(viz: Int, stops: [[Int]], hue: Int, phase: Double, zoom: Double,
                warmth: Double = 0, saturation: Double = 1) -> CGImage? {
        if lutKey == nil || lutKey!.0 != viz || lutKey!.1 != hue || lutKey!.2 != stops
            || lutKey!.3 != warmth || lutKey!.4 != saturation {
            lut = SoftEngine.buildLut(stops, hue: hue)
            if warmth > 0 || saturation != 1 { lut = lut.map { SoftRenderer.cool($0, warmth, saturation) } }
            lutKey = (viz, hue, stops, warmth, saturation)
        }
        idx.withUnsafeMutableBufferPointer { SoftEngine.draw(viz, $0.baseAddress!, t: Int(phase), zoom: zoom) }
        for i in 0..<idx.count { px[i] = lut[Int(idx[i])] }
        let data = px.withUnsafeBytes { Data($0) }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: SoftEngine.W, height: SoftEngine.H, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: SoftEngine.W * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Undo a warm display: Night Shift lowers the white point from 6500 K to as low as
    /// ~2000 K (`w` 0...1), scaling each channel in linear light. Apply the inverse of that,
    /// then restore the color's luminance. Colors a warm display can't show that bright are
    /// dimmed (hue stays right), except near-whites, which are corrected less (brightness stays).
    static func cool(_ c: UInt32, _ w: Double, _ sat: Double = 1) -> UInt32 {
        let inv = inverseGains(w)
        func lin(_ v: UInt32) -> Double { let x = Double(v) / 255; return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
        func enc(_ x: Double) -> UInt32 {
            let v = x <= 0.0031308 ? 12.92 * x : 1.055 * pow(x, 1 / 2.4) - 0.055
            return UInt32(min(255, max(0, (v * 255).rounded())))
        }
        let r = lin(c & 0xFF), g = lin(c >> 8 & 0xFF), b = lin(c >> 16 & 0xFF)
        let y0 = 0.2126 * r + 0.7152 * g + 0.0722 * b
        var r1 = r * inv.0, g1 = g * inv.1, b1 = b * inv.2
        let y1 = 0.2126 * r1 + 0.7152 * g1 + 0.0722 * b1
        let k = y1 > 0 ? y0 / y1 : 1
        r1 *= k; g1 *= k; b1 *= k
        // saturation: push away from (or toward) the gray of the same luminance
        r1 = y0 + sat * (r1 - y0); g1 = y0 + sat * (g1 - y0); b1 = y0 + sat * (b1 - y0)
        // Past full scale, a warm screen can't show the color at its brightness. Two ways out:
        // dim it (keeps the hue: a vivid blue stays blue) or blend toward the gray of the same
        // luminance (keeps the brightness: white stays bright). Colored pixels take the first,
        // near-whites the second.
        for v in [r1, g1, b1] where v < 0 {
            let s = y0 / (y0 - v)
            r1 = y0 + s * (r1 - y0); g1 = y0 + s * (g1 - y0); b1 = y0 + s * (b1 - y0)
        }
        let peak = max(r1, g1, b1)
        if peak > 1 {
            let dim = (r1 / peak, g1 / peak, b1 / peak)
            let s = (1 - y0) / (peak - y0)
            let gray = (y0 + s * (r1 - y0), y0 + s * (g1 - y0), y0 + s * (b1 - y0))
            // hue wins for anything with real color; only near-whites keep their brightness
            let hi = max(r, g, b), sat = hi > 0 ? min(1, 4 * (hi - min(r, g, b)) / hi) : 0
            r1 = sat * dim.0 + (1 - sat) * gray.0
            g1 = sat * dim.1 + (1 - sat) * gray.1
            b1 = sat * dim.2 + (1 - sat) * gray.2
        }
        return enc(r1) | enc(g1) << 8 | enc(b1) << 16 | 0xFF00_0000
    }

    /// Per-channel linear gains that undo a white point of 6500 K -> T (T from `w`).
    private static var gainCache: (Double, (Double, Double, Double))?
    static func inverseGains(_ w: Double) -> (Double, Double, Double) {
        if let c = gainCache, c.0 == w { return c.1 }
        func lin(_ v: Double) -> Double { let x = min(1, max(0, v / 255)); return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
        // blackbody white in sRGB (Tanner Helland's fit), valid 1000-40000 K
        func white(_ kelvin: Double) -> (Double, Double, Double) {
            let t = kelvin / 100
            let r = t <= 66 ? 255 : 329.698727446 * pow(t - 60, -0.1332047592)
            let g = t <= 66 ? 99.4708025861 * log(t) - 161.1195681661 : 288.1221695283 * pow(t - 60, -0.0755148492)
            let b = t >= 66 ? 255 : t <= 19 ? 0 : 138.5177312231 * log(t - 10) - 305.0447927307
            return (lin(r), lin(g), lin(b))
        }
        let ref = white(6500), cur = white(6500 - w * 4500)   // 6500 K (off) to 2000 K
        // Near the warm end almost no blue is left to undo; capping the boost keeps the tiny
        // blue in dark colors from blowing up into noise.
        func cap(_ v: Double) -> Double { min(40, v) }
        let g = (cap(ref.0 / cur.0), cap(ref.1 / cur.1), cap(ref.2 / cur.2))
        gainCache = (w, g)
        return g
    }
}
