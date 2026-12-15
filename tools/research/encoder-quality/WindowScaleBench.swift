// WindowScaleBench: how sharp is a window scaled into a smaller Window view tile? (#138)
//
// WindowWorkspaceEngine places each window with CIImage.transformed(by:), which samples bilinearly.
// This draws a text window at 2x, scales it by f with that path and with CILanczosScaleTransform,
// and compares both with the exact area average of the source (each output pixel the mean of the
// source area it covers): the ideal antialiased downscale. No encoding: this isolates the
// resampling. Prints edge PSNR-Y and GPU time per scale.

import CoreGraphics
import CoreImage
import CoreText
import Foundation
import Metal

let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
let info = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
let args = CommandLine.arguments
let text = (try? String(contentsOfFile: args.count > 1 ? args[1] : "", encoding: .utf8)) ?? "The quick brown fox"
let lines = Array(text.components(separatedBy: "\n").prefix(60))

/// The window drawn at scale `s` (1 = the 2x source): code-editor colours on the left, a black-on-white
/// document on the right, positions and font sizes scaled exactly by `s`.
func window(_ s: CGFloat) -> CGImage {
    let w = Int((1600 * s).rounded()), h = Int((1120 * s).rounded())
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: sRGB, bitmapInfo: info)!
    ctx.setFillColor(CGColor(srgbRed: 0.12, green: 0.12, blue: 0.14, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: CGFloat(w) / 2, height: CGFloat(h)))
    ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(CGRect(x: CGFloat(w) / 2, y: 0, width: CGFloat(w) / 2, height: CGFloat(h)))
    let code = CTFontCreateWithName("Menlo-Regular" as CFString, 22 * s, nil), doc = CTFontCreateWithName("Helvetica" as CFString, 24 * s, nil)
    let colours = [CGColor(srgbRed: 0.87, green: 0.87, blue: 0.88, alpha: 1), CGColor(srgbRed: 0.99, green: 0.37, blue: 0.64, alpha: 1),
                   CGColor(srgbRed: 0.99, green: 0.42, blue: 0.36, alpha: 1)]
    for (i, line) in lines.enumerated() {
        let y = CGFloat(h) - CGFloat(i + 1) * 17.5 * s
        let a = NSAttributedString(string: line, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): code,
                                                              NSAttributedString.Key(kCTForegroundColorAttributeName as String): colours[i % 3]])
        ctx.saveGState(); ctx.clip(to: CGRect(x: 0, y: 0, width: CGFloat(w) / 2, height: CGFloat(h)))
        ctx.textPosition = CGPoint(x: 12 * s, y: y); CTLineDraw(CTLineCreateWithAttributedString(a), ctx); ctx.restoreGState()
        let b = NSAttributedString(string: line, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): doc,
                                                              NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 1)])
        ctx.saveGState(); ctx.clip(to: CGRect(x: CGFloat(w) / 2, y: 0, width: CGFloat(w) / 2, height: CGFloat(h)))
        ctx.textPosition = CGPoint(x: CGFloat(w) / 2 + 12 * s, y: y); CTLineDraw(CTLineCreateWithAttributedString(b), ctx); ctx.restoreGState()
    }
    return ctx.makeImage()!
}

/// Luma (BT.709) of a BGRA image.
func luma(_ img: CGImage) -> [Double] {
    let ctx = CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: img.width * 4, space: sRGB, bitmapInfo: info)!
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
    let p = ctx.data!.assumingMemoryBound(to: UInt8.self)
    return (0 ..< img.width * img.height).map { 0.0722 * Double(p[$0 * 4]) + 0.7152 * Double(p[$0 * 4 + 1]) + 0.2126 * Double(p[$0 * 4 + 2]) }
}

/// Exact area-average downscale by `f` (separable box filter with fractional coverage).
func areaDownscale(_ src: [Double], _ w: Int, _ h: Int, _ f: Double, _ ow: Int, _ oh: Int) -> [Double] {
    func weights(_ n: Int, _ on: Int) -> [[(Int, Double)]] {
        (0 ..< on).map { j in
            let a = Double(j) / f, b = Double(j + 1) / f
            var ws: [(Int, Double)] = []
            var i = Int(a.rounded(.down))
            while Double(i) < b && i < n {
                let o = min(b, Double(i + 1)) - max(a, Double(i))
                if o > 0 { ws.append((i, o * f)) }
                i += 1
            }
            return ws
        }
    }
    let wx = weights(w, ow), wy = weights(h, oh)
    var tmp = [Double](repeating: 0, count: ow * h), out = [Double](repeating: 0, count: ow * oh)
    for y in 0 ..< h { for x in 0 ..< ow { var v = 0.0; for (i, k) in wx[x] { v += src[y * w + i] * k }; tmp[y * ow + x] = v } }
    for y in 0 ..< oh { for x in 0 ..< ow { var v = 0.0; for (i, k) in wy[y] { v += tmp[i * ow + x] * k }; out[y * ow + x] = v } }
    return out
}

func compare(_ ref: [Double], _ out: [Double], _ w: Int, _ h: Int) -> (all: Double, edge: Double) {
    var sse = 0.0, esse = 0.0, edges = 0
    for y in 0 ..< h - 1 {
        for x in 0 ..< w - 1 {
            let i = y * w + x, d = ref[i] - out[i]
            sse += d * d
            if abs(ref[i + 1] - ref[i]) + abs(ref[i + w] - ref[i]) >= 32 { esse += d * d; edges += 1 }
        }
    }
    let p = { (e: Double, n: Int) in 10 * log10(255 * 255 / max(e / Double(n), 1e-9)) }
    return (p(sse, w * h), p(esse, edges))
}

let device = MTLCreateSystemDefaultDevice()!
let context = CIContext(mtlDevice: device, options: [.workingColorSpace: sRGB, .outputColorSpace: sRGB])
let sourceImage = window(1)
let source = CIImage(cgImage: sourceImage)
let sourceLuma = luma(sourceImage)
print("| scale | bilinear (today) edge Y / all Y | Lanczos edge Y / all Y | GPU ms bilinear / Lanczos |")
print("|--:|--:|--:|--:|")
// Every factor maps 1600x1120 to whole pixels, so no row is cut in half.
for f in [0.25, 0.3, 0.4, 0.5, 0.625, 0.75, 0.875] {
    let s = CGFloat(f)
    let ow = Int((Double(sourceImage.width) * f).rounded(.down)), oh = Int((Double(sourceImage.height) * f).rounded(.down))
    let rect = CGRect(x: 0, y: 0, width: ow, height: oh)
    func render(_ image: CIImage) -> (CGImage, Double) {
        let t0 = DispatchTime.now().uptimeNanoseconds
        var out: CGImage?
        for _ in 0 ..< 5 { out = context.createCGImage(image, from: rect) }
        return (out!, Double(DispatchTime.now().uptimeNanoseconds - t0) / 5e6)
    }
    let (bil, tb) = render(source.transformed(by: CGAffineTransform(scaleX: s, y: s)).cropped(to: rect))
    let lz = CIFilter(name: "CILanczosScaleTransform", parameters: [kCIInputImageKey: source, kCIInputScaleKey: s, kCIInputAspectRatioKey: 1.0])!
    let (lan, tl) = render(lz.outputImage!.cropped(to: rect))
    // (Halving first with a second transformed(by:) changes nothing: Core Image folds the two
    // transforms into one. A staged downscale would need an intermediate render.)
    let r = areaDownscale(sourceLuma, sourceImage.width, sourceImage.height, f, ow, oh)
    let b = compare(r, luma(bil), ow, oh), l = compare(r, luma(lan), ow, oh)
    print(String(format: "| %.3f | %.2f / %.2f | %.2f / %.2f | %.2f / %.2f |", f, b.edge, b.all, l.edge, l.all, tb, tl))
}
