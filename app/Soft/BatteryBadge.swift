import SwiftUI

/// The board's battery badge (drawBattery() in soft/soft.ino), pixel for pixel: a ring
/// with a flush, concentric fill, a big clipped bolt when plugged in, an angled shimmer
/// while charging, and the percentage in the 5x7 GFX font at size 2, side by side.
/// Black pixels are transparent so it sits on glass.
struct BatteryBadge: View {
    let percent: Int
    let plugged: Bool
    let charging: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !charging)) { ctx in
            if let img = BadgePixels.render(percent: percent, plugged: plugged, charging: charging, now: ctx.date) {
                Image(decorative: img, scale: 1)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: CGFloat(img.width) * 0.8, height: CGFloat(img.height) * 0.8)
            }
        }
        .accessibilityLabel("Battery \(percent)%\(charging ? ", charging" : plugged ? ", plugged in" : "")")
    }
}

private enum BadgePixels {
    static let bw = 34, bh = 18, nub = 4, tgap = 8
    static let white: UInt32 = 0xFFFF_FFFF, black: UInt32 = 0

    static let font: [Character: [Int]] = [
        "0": [0x3e, 0x51, 0x49, 0x45, 0x3e], "1": [0x00, 0x42, 0x7f, 0x40, 0x00],
        "2": [0x72, 0x49, 0x49, 0x49, 0x46], "3": [0x21, 0x41, 0x49, 0x4d, 0x33],
        "4": [0x18, 0x14, 0x12, 0x7f, 0x10], "5": [0x27, 0x45, 0x45, 0x45, 0x39],
        "6": [0x3c, 0x4a, 0x49, 0x49, 0x31], "7": [0x41, 0x21, 0x11, 0x09, 0x07],
        "8": [0x36, 0x49, 0x49, 0x49, 0x36], "9": [0x46, 0x49, 0x49, 0x29, 0x1e],
        "%": [0x23, 0x13, 0x08, 0x64, 0x62],
    ]

    struct Buf {
        let w: Int, h: Int
        var px: [UInt32]
        mutating func set(_ x: Int, _ y: Int, _ c: UInt32) { if x >= 0, y >= 0, x < w, y < h { px[y * w + x] = c } }
        mutating func vline(_ x: Int, _ y: Int, _ n: Int, _ c: UInt32) { for i in 0..<max(0, n) { set(x, y + i, c) } }
        mutating func rect(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ c: UInt32) { for i in 0..<max(0, w) { vline(x + i, y, h, c) } }

        // Adafruit_GFX::fillCircleHelper / fillRoundRect, line for line
        mutating func circleHelper(_ x0: Int, _ y0: Int, _ r: Int, _ corners: Int, _ delta0: Int, _ c: UInt32) {
            var f = 1 - r, ddx = 1, ddy = -2 * r, x = 0, y = r, px = x, py = y
            let delta = delta0 + 1
            while x < y {
                if f >= 0 { y -= 1; ddy += 2; f += ddy }
                x += 1; ddx += 2; f += ddx
                if x < y + 1 {
                    if corners & 1 != 0 { vline(x0 + x, y0 - y, 2 * y + delta, c) }
                    if corners & 2 != 0 { vline(x0 - x, y0 - y, 2 * y + delta, c) }
                }
                if y != py {
                    if corners & 1 != 0 { vline(x0 + py, y0 - px, 2 * px + delta, c) }
                    if corners & 2 != 0 { vline(x0 - py, y0 - px, 2 * px + delta, c) }
                    py = y
                }
                px = x
            }
        }

        mutating func roundRect(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ r0: Int, _ c: UInt32) {
            let r = min(r0, min(w, h) / 2)
            rect(x + r, y, w - 2 * r, h, c)
            circleHelper(x + w - r - 1, y + r, r, 1, h - 2 * r - 1, c)
            circleHelper(x + r, y + r, r, 2, h - 2 * r - 1, c)
        }
    }

    static func inTri(_ px: Double, _ py: Double, _ ax: Double, _ ay: Double, _ bx: Double, _ by: Double, _ cx: Double, _ cy: Double) -> Bool {
        let d1 = (px - bx) * (ay - by) - (ax - bx) * (py - by)
        let d2 = (px - cx) * (by - cy) - (bx - cx) * (py - cy)
        let d3 = (px - ax) * (cy - ay) - (cx - ax) * (py - ay)
        return !((d1 < 0 || d2 < 0 || d3 < 0) && (d1 > 0 || d2 > 0 || d3 > 0))
    }

    static func gray(_ v: Int) -> UInt32 { SoftEngine.to565(v, v, v) }

    static func render(percent: Int, plugged: Bool, charging: Bool, now: Date) -> CGImage? {
        let pct = max(0, min(100, percent)), txt = "\(pct)%"
        let tw = txt.count * 12 - 2
        var b = Buf(w: bw + nub + 1 + tgap + tw, h: bh, px: [])
        b.px = [UInt32](repeating: black, count: b.w * b.h)

        // ring + nub (same calls as the firmware)
        b.roundRect(0, 0, bw, bh, 5, white)
        b.roundRect(2, 2, bw - 4, bh - 4, 3, black)
        b.roundRect(bw + 1, 5, 3, bh - 10, 1, white)
        let ix = 2, iy = 2, iw = bw - 4, ih = bh - 4
        let fillEnd = ix + iw * pct / 100

        let shimmer = charging && fillEnd - ix > 2, band = 14.0, slant = 0.7
        var c = 0.0
        if shimmer {
            let t = (now.timeIntervalSince1970 * 1000).truncatingRemainder(dividingBy: 1400) / 1400
            let span = Double(fillEnd - ix) + 2 * band + slant * Double(ih)
            c = Double(ix) - band - slant * Double(ih) + t * span
        }
        let bcx = Double(ix) + Double(iw) / 2, bcy = Double(iy) + Double(ih) / 2, k = Double(ih) / 7

        for y in iy..<(iy + ih) {
            for x in ix..<(ix + iw) {
                if b.px[y * b.w + x] != black { continue }   // ring's rounded inner corners
                let filled = x < fillEnd
                var col = filled ? white : black
                if filled && shimmer {
                    let d = abs(Double(x) + 0.5 - (c + slant * Double(iy + ih - 1 - y))) / band
                    if d < 1 { col = gray(255 - Int(140 * 0.5 * (1 + cos(Double.pi * d)))) }
                }
                let px = Double(x) + 0.5 - bcx, py = Double(y) + 0.5 - bcy
                if plugged && (inTri(px, py, 1.8 * k, -5.2 * k, -3.0 * k, 1.0 * k, 0.9 * k, 1.0 * k) ||
                               inTri(px, py, -1.8 * k, 5.2 * k, 3.0 * k, -1.0 * k, -0.9 * k, -1.0 * k)) {
                    col = filled ? black : white
                }
                b.px[y * b.w + x] = col
            }
        }

        // percent, vertically centered on the battery
        var tx = bw + nub + 1 + tgap
        let ty = (bh - 14) / 2
        for ch in txt {
            guard let g = font[ch] else { continue }
            for i in 0..<5 {
                var line = g[i]
                for j in 0..<8 {
                    if line & 1 != 0 { b.rect(tx + i * 2, ty + j * 2, 2, 2, white) }
                    line >>= 1
                }
            }
            tx += 12
        }

        // black -> transparent (premultiplied RGBA)
        let rgba = b.px.map { $0 == black ? 0 : $0 }
        let data = rgba.withUnsafeBytes { Data($0) }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: b.w, height: b.h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: b.w * 4,
                       space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}
