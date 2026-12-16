// EncoderQualityBench: encodes representative desktop scenes with MeowDisplay's VideoToolbox
// settings (Mac/MacSenderVideoEncoder.swift), decodes them, and measures quality, size and encode
// latency per frame. Research tool, not shipped. Build and run with run-bench.sh.
//
// The scenes are drawn by this program, so every run is identical and each decoded frame can be
// compared with its exact source. The reference is the source in full-resolution 4:4:4 YCbCr
// (BT.709, video range), so the 4:2:0 loss counts against a variant just as it does on screen.

import CoreGraphics
import CoreMedia
import CoreText
import CoreVideo
import Foundation
import VideoToolbox

// MARK: - Options

struct Options {
    var width = 2560, height = 1600, fps = 60
    /// Motion frames show every `step`-th source frame: the same motion speed at 60 / step fps.
    var step = 1
    /// Keyframe budget experiments: `keyBoost` multiplies the bitrate for the keyframe and the
    /// `keyBoostFrames` after it; `rateLimit` sets DataRateLimits to that multiple of the bitrate over 1 s.
    var keyBoost = 1.0, keyBoostFrames = 0, rateLimit: Double?
    var bitrate = 18_000_000
    var codec = "hevc"          // hevc | h264
    var speed = true            // kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality
    var lowLatency = true       // kVTVideoEncoderSpecification_EnableLowLatencyRateControl
    var maxQP: Int?             // kVTCompressionPropertyKey_MaxAllowedFrameQP
    var spatialAQ: Int?         // kVTCompressionPropertyKey_SpatialAdaptiveQPLevel
    var raster = 1.0            // encode at this fraction of the size, scale back up for display
    var fourTwoTwo = false      // HEVC Main 4:2:2 10, from 10-bit 4:2:2 input
    var ceiling = false         // measure only the 4:2:0 round trip, no encoding
    var repeats = 8             // re-encode a scene's last frame this many times
    var scenes = ["static", "type", "scroll", "drag", "video", "pan"]
    var label = "base"
    var out = "bench.csv"
    var codeFile = "", docFile = ""

    init(_ args: [String]) {
        var i = 1
        func next() -> String { i += 1; return args[i] }
        while i < args.count {
            switch args[i] {
            case "--size": let p = next().split(separator: "x"); width = Int(p[0])!; height = Int(p[1])!
            case "--fps": fps = Int(next())!
            case "--step": step = Int(next())!
            case "--key-boost": let p = next().split(separator: ":"); keyBoost = Double(p[0])!; keyBoostFrames = Int(p[1])!
            case "--rate-limit": rateLimit = Double(next())!
            case "--bitrate": bitrate = Int(next())!
            case "--codec": codec = next()
            case "--speed": speed = next() == "1"
            case "--low-latency": lowLatency = next() == "1"
            case "--max-qp": maxQP = Int(next())
            case "--spatial-aq": spatialAQ = Int(next())
            case "--raster": raster = Double(next())!
            case "--422": fourTwoTwo = next() == "1"
            case "--ceiling": ceiling = next() == "1"
            case "--repeats": repeats = Int(next())!
            case "--scenes": scenes = next().split(separator: ",").map(String.init)
            case "--label": label = next()
            case "--out": out = next()
            case "--code": codeFile = next()
            case "--doc": docFile = next()
            default: fatalError("unknown option \(args[i])")
            }
            i += 1
        }
    }
}

// MARK: - Deterministic content

struct SplitMix { var s: UInt64
    mutating func next() -> UInt64 { s &+= 0x9E37_79B9_7F4A_7C15; var z = s
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9; z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB; return z ^ (z >> 31) }
    mutating func unit() -> CGFloat { CGFloat(next() >> 11) / CGFloat(1 << 53) }
}

let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
let bgraInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: sRGB, components: [CGFloat((hex >> 16) & 255) / 255, CGFloat((hex >> 8) & 255) / 255,
                                            CGFloat(hex & 255) / 255, a])!
}
func bitmap(_ w: Int, _ h: Int) -> CGContext {
    CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: sRGB, bitmapInfo: bgraInfo)!
}
func font(_ name: String, _ size: CGFloat) -> CTFont { CTFontCreateWithName(name as CFString, size, nil) }
func attributed(_ s: String, _ f: CTFont, _ c: CGColor) -> NSMutableAttributedString {
    NSMutableAttributedString(string: s, attributes: [
        NSAttributedString.Key(kCTFontAttributeName as String): f,
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): c,
    ])
}
func drawLine(_ ctx: CGContext, _ s: NSAttributedString, _ x: CGFloat, _ y: CGFloat) {
    ctx.textPosition = CGPoint(x: x, y: y)
    CTLineDraw(CTLineCreateWithAttributedString(s as CFAttributedString), ctx)
}
func addNoise(_ ctx: CGContext, amplitude: Int, seed: UInt64) {
    var rng = SplitMix(s: seed)
    let p = ctx.data!.assumingMemoryBound(to: UInt8.self)
    for y in 0 ..< ctx.height {
        let row = p + y * ctx.bytesPerRow
        for x in 0 ..< ctx.width {
            let n = Int(rng.next() % UInt64(2 * amplitude + 1)) - amplitude
            for c in 0 ..< 3 { row[x * 4 + c] = UInt8(clamping: Int(row[x * 4 + c]) + n) }
        }
    }
}

/// The desktop: wallpaper, a menu bar, a dark code editor (syntax colours), a light document with a
/// small-text sidebar, a dock, and a photo-like texture for video and full-screen motion.
final class Desktop {
    let w: Int, h: Int
    let wallpaper: CGImage, photo: CGImage, codePage: CGImage, docPage: CGImage, chrome: CGImage
    let codeRect: CGRect, docSize: CGSize, videoRect: CGRect
    let titleH: CGFloat
    let typed = "Measured text sharpness after the scroll stops: refine the last frame while idle."

    init(w: Int, h: Int, code: String, doc: String) {
        self.w = w; self.h = h
        let W = CGFloat(w), H = CGFloat(h)
        titleH = (H * 0.035).rounded()
        var rng = SplitMix(s: 42)

        // Wallpaper: soft colour fields with grain, like a photo.
        let wp = bitmap(w, h)
        wp.drawLinearGradient(CGGradient(colorsSpace: sRGB, colors: [color(0x1B3A5C), color(0x6A4C93), color(0xD98E73)] as CFArray,
                                         locations: [0, 0.55, 1])!, start: .zero, end: CGPoint(x: W, y: H), options: [])
        for _ in 0 ..< 14 {
            let c = CGPoint(x: rng.unit() * W, y: rng.unit() * H), r = (0.1 + rng.unit() * 0.3) * W
            let g = CGGradient(colorsSpace: sRGB, colors: [color(UInt32(rng.next() & 0xFFFFFF), 0.35), color(0, 0)] as CFArray, locations: [0, 1])!
            wp.drawRadialGradient(g, startCenter: c, startRadius: 0, endCenter: c, endRadius: r, options: [])
        }
        addNoise(wp, amplitude: 4, seed: 7)
        wallpaper = wp.makeImage()!

        // Photo-like texture, twice the screen: blobs, hard-edged shapes, lines, grain.
        let pw = 2 * w, ph = 2 * h, pc = bitmap(pw, ph)
        pc.setFillColor(color(0x405060)); pc.fill(CGRect(x: 0, y: 0, width: pw, height: ph))
        for _ in 0 ..< 220 {
            let c = CGPoint(x: rng.unit() * CGFloat(pw), y: rng.unit() * CGFloat(ph)), r = (0.02 + rng.unit() * 0.12) * W
            let g = CGGradient(colorsSpace: sRGB, colors: [color(UInt32(rng.next() & 0xFFFFFF), 0.8), color(UInt32(rng.next() & 0xFFFFFF), 0)] as CFArray, locations: [0, 1])!
            pc.drawRadialGradient(g, startCenter: c, startRadius: 0, endCenter: c, endRadius: r, options: [])
        }
        for _ in 0 ..< 400 {
            pc.setFillColor(color(UInt32(rng.next() & 0xFFFFFF), 0.6))
            pc.fill(CGRect(x: rng.unit() * CGFloat(pw), y: rng.unit() * CGFloat(ph), width: 8 + rng.unit() * 120, height: 8 + rng.unit() * 120))
            pc.setStrokeColor(color(UInt32(rng.next() & 0xFFFFFF))); pc.setLineWidth(1 + rng.unit() * 3)
            pc.strokeLineSegments(between: [CGPoint(x: rng.unit() * CGFloat(pw), y: rng.unit() * CGFloat(ph)),
                                            CGPoint(x: rng.unit() * CGFloat(pw), y: rng.unit() * CGFloat(ph))])
        }
        addNoise(pc, amplitude: 10, seed: 9)
        photo = pc.makeImage()!

        // Code editor page: Menlo at 13 pt on a 2x display, Xcode's dark colours.
        codeRect = CGRect(x: (W * 0.03).rounded(), y: (H * 0.12).rounded(), width: (W * 0.52).rounded(), height: (H * 0.80).rounded())
        let codeFont = font("Menlo-Regular", (H * 0.0163).rounded()), lineH = (H * 0.0215).rounded()
        var codeLines = code.components(separatedBy: "\n")
        while codeLines.count < 420 { codeLines += codeLines }
        codeLines = Array(codeLines.prefix(420))
        let cw = Int(codeRect.width), chH = Int(CGFloat(codeLines.count) * lineH + lineH)
        let cc = bitmap(cw, chH)
        cc.setFillColor(color(0x1F1F24)); cc.fill(CGRect(x: 0, y: 0, width: cw, height: chH))
        let keywords = try! NSRegularExpression(pattern: "\\b(func|let|var|if|guard|else|return|struct|final|class|static|private|import|self|case|switch|for|in|while|true|false|nil|init|enum|extension)\\b")
        let numbers = try! NSRegularExpression(pattern: "\\b[0-9][0-9_.]*\\b"), strings = try! NSRegularExpression(pattern: "\"[^\"]*\"")
        for (i, line) in codeLines.enumerated() {
            let s = attributed(String(format: "%4d  ", i + 1) + line, codeFont, color(0xDFDFE0)), ns = s.string as NSString
            let fg = NSAttributedString.Key(kCTForegroundColorAttributeName as String)
            s.addAttribute(fg, value: color(0x6C7986), range: NSRange(location: 0, length: 6))
            for (re, c) in [(keywords, color(0xFC5FA3)), (numbers, color(0xD0BF69)), (strings, color(0xFC6A5D))] {
                for m in re.matches(in: s.string, range: NSRange(location: 6, length: ns.length - 6)) { s.addAttribute(fg, value: c, range: m.range) }
            }
            let comment = ns.range(of: "//")
            if comment.location != NSNotFound { s.addAttribute(fg, value: color(0x6C9A5E), range: NSRange(location: comment.location, length: ns.length - comment.location)) }
            drawLine(cc, s, 12, CGFloat(chH) - CGFloat(i + 1) * lineH)
        }
        codePage = cc.makeImage()!

        // Document page: body text, headings, blue code and links, a small-text sidebar.
        docSize = CGSize(width: (W * 0.46).rounded(), height: (H * 0.72).rounded())
        let dw = Int(docSize.width), dh = Int(docSize.height) - Int(titleH), dc = bitmap(dw, dh)
        dc.setFillColor(color(0xFFFFFF)); dc.fill(CGRect(x: 0, y: 0, width: dw, height: dh))
        let side = (CGFloat(dw) * 0.24).rounded()
        dc.setFillColor(color(0xF2F2F7)); dc.fill(CGRect(x: 0, y: 0, width: side, height: CGFloat(dh)))
        let small = font("Helvetica", (H * 0.0078).rounded()), smallH = (H * 0.0135).rounded()
        for i in 0 ..< Int(CGFloat(dh) / smallH) - 1 {
            let y = CGFloat(dh) - CGFloat(i + 1) * smallH - 4
            dc.setFillColor(color(UInt32(rng.next() & 0xFFFFFF))); dc.fillEllipse(in: CGRect(x: 10, y: y, width: smallH * 0.55, height: smallH * 0.55))
            drawLine(dc, attributed("Sidebar item \(i + 1) — \(["Inbox", "Projects", "Recent", "Shared", "Archive"][i % 5])", small, color(0x6E6E73)),
                     12 + smallH * 0.7, y)
        }
        let body = attributed("", font("Helvetica", (H * 0.0175).rounded()), color(0x1D1D1F))
        let bodyFont = font("Helvetica", (H * 0.0175).rounded()), headFont = font("Helvetica-Bold", (H * 0.022).rounded())
        for line in doc.components(separatedBy: "\n").prefix(160) {
            let isHead = line.hasPrefix("#")
            body.append(attributed(line + "\n", isHead ? headFont : bodyFont, color(0x1D1D1F)))
        }
        let ticks = try! NSRegularExpression(pattern: "`[^`]*`|\\[[^\\]]*\\]")
        for m in ticks.matches(in: body.string, range: NSRange(location: 0, length: (body.string as NSString).length)) {
            body.addAttribute(NSAttributedString.Key(kCTForegroundColorAttributeName as String), value: color(0x0066CC), range: m.range)
        }
        let setter = CTFramesetterCreateWithAttributedString(body as CFAttributedString)
        let frame = CTFramesetterCreateFrame(setter, CFRange(location: 0, length: 0),
                                             CGPath(rect: CGRect(x: side + 24, y: 24, width: CGFloat(dw) - side - 48, height: CGFloat(dh) - 110), transform: nil), nil)
        CTFrameDraw(frame, dc)
        docPage = dc.makeImage()!

        // Window title bar with its three coloured buttons.
        let tc = bitmap(dw, Int(titleH))
        tc.setFillColor(color(0xE8E8E8)); tc.fill(CGRect(x: 0, y: 0, width: dw, height: Int(titleH)))
        for (i, c) in [0xFF5F57, 0xFEBC2E, 0x28C840].enumerated() {
            tc.setFillColor(color(UInt32(c))); tc.fillEllipse(in: CGRect(x: 18 + CGFloat(i) * titleH * 0.6, y: titleH * 0.3, width: titleH * 0.4, height: titleH * 0.4))
        }
        drawLine(tc, attributed("adaptive-streaming.md", font("Helvetica-Bold", titleH * 0.4), color(0x3C3C43)), CGFloat(dw) * 0.4, titleH * 0.33)
        chrome = tc.makeImage()!

        let vw = (W * 0.5).rounded()
        videoRect = CGRect(x: (W * 0.25).rounded(), y: (H * 0.2).rounded(), width: vw, height: (vw * 9 / 16).rounded())
    }

    /// Draws frame `t` of `scene` into a top-to-bottom BGRA buffer.
    func render(_ scene: String, _ t: Int, into ctx: CGContext) {
        let W = CGFloat(w), H = CGFloat(h)
        ctx.interpolationQuality = .high
        if scene == "pan" {
            let x = CGFloat(t * 24).truncatingRemainder(dividingBy: CGFloat(photo.width - w))
            ctx.draw(photo.cropping(to: CGRect(x: x, y: CGFloat(t * 6), width: W, height: H))!, in: CGRect(x: 0, y: 0, width: W, height: H))
        } else {
            ctx.draw(wallpaper, in: CGRect(x: 0, y: 0, width: W, height: H))
            // Code editor (scrolls in "scroll").
            let scroll = scene == "scroll" ? CGFloat(t * 10) : 0
            ctx.setFillColor(color(0x2B2B30)); ctx.fill(CGRect(x: codeRect.minX, y: codeRect.maxY, width: codeRect.width, height: titleH))
            ctx.draw(codePage.cropping(to: CGRect(x: 0, y: scroll, width: codeRect.width, height: codeRect.height))!, in: codeRect)
            // Document window (moves in "drag", receives typing in "type").
            let off = scene == "drag" ? CGPoint(x: CGFloat(-12 * t), y: CGFloat(-5 * t)) : .zero
            let origin = CGPoint(x: (W * 0.5).rounded() + off.x, y: (H * 0.1).rounded() + off.y)
            ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 30, color: color(0, 0.45))
            ctx.draw(docPage, in: CGRect(x: origin.x, y: origin.y, width: docSize.width, height: docSize.height - titleH))
            ctx.setShadow(offset: .zero, blur: 0, color: nil)
            ctx.draw(chrome, in: CGRect(x: origin.x, y: origin.y + docSize.height - titleH, width: docSize.width, height: titleH))
            if scene == "type" {
                let s = String(typed.prefix(min(t + 1, typed.count)))
                drawLine(ctx, attributed(s + "|", font("Helvetica", (H * 0.0175).rounded()), color(0x1D1D1F)),
                         origin.x + docSize.width * 0.24 + 24, origin.y + 40)
            }
            if scene == "video" {
                let z = 1 + 0.004 * CGFloat(t)
                let src = CGRect(x: CGFloat(t * 37 % (photo.width - Int(videoRect.width * 1.5))), y: CGFloat(t * 23 % (photo.height - Int(videoRect.height * 1.5))),
                                 width: videoRect.width * z, height: videoRect.height * z)
                ctx.draw(photo.cropping(to: src)!, in: videoRect)
            }
            // Dock.
            for i in 0 ..< 12 {
                ctx.setFillColor(color([0x0A84FF, 0x30D158, 0xFF9F0A, 0xFF375F, 0xBF5AF2, 0x64D2FF][i % 6]))
                ctx.addPath(CGPath(roundedRect: CGRect(x: W * 0.28 + CGFloat(i) * H * 0.04, y: H * 0.012, width: H * 0.034, height: H * 0.034),
                                   cornerWidth: H * 0.008, cornerHeight: H * 0.008, transform: nil))
                ctx.fillPath()
            }
        }
        // Menu bar.
        ctx.setFillColor(color(0xF6F6F6, 0.85)); ctx.fill(CGRect(x: 0, y: H - titleH * 0.75, width: W, height: titleH * 0.75))
        drawLine(ctx, attributed("Finder   File   Edit   View   Go   Window   Help", font("Helvetica", titleH * 0.36), color(0x1D1D1F)), 60, H - titleH * 0.5)
        drawLine(ctx, attributed("Mon 15 Dec  21:04", font("Helvetica", titleH * 0.36), color(0x1D1D1F)), W - titleH * 6, H - titleH * 0.5)
    }
}

// MARK: - Pixel buffers and conversion

func makePool(_ w: Int, _ h: Int, _ format: OSType) -> CVPixelBufferPool {
    var pool: CVPixelBufferPool?
    let attrs: [CFString: Any] = [kCVPixelBufferPixelFormatTypeKey: format, kCVPixelBufferWidthKey: w, kCVPixelBufferHeightKey: h,
                                  kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary]
    precondition(CVPixelBufferPoolCreate(nil, nil, attrs as CFDictionary, &pool) == kCVReturnSuccess)
    return pool!
}
func buffer(_ pool: CVPixelBufferPool) -> CVPixelBuffer {
    var pb: CVPixelBuffer?
    precondition(CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb) == kCVReturnSuccess)
    tag(pb!)
    return pb!
}
func tag(_ pb: CVPixelBuffer) {
    CVBufferSetAttachment(pb, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
    CVBufferSetAttachment(pb, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
    CVBufferSetAttachment(pb, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
}
func transferSession() -> VTPixelTransferSession {
    var s: VTPixelTransferSession?
    VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &s)
    VTSessionSetProperty(s!, key: kVTPixelTransferPropertyKey_DestinationYCbCrMatrix, value: kCVImageBufferYCbCrMatrix_ITU_R_709_2)
    VTSessionSetProperty(s!, key: kVTPixelTransferPropertyKey_DestinationColorPrimaries, value: kCVImageBufferColorPrimaries_ITU_R_709_2)
    VTSessionSetProperty(s!, key: kVTPixelTransferPropertyKey_DestinationTransferFunction, value: kCVImageBufferTransferFunction_ITU_R_709_2)
    VTSessionSetProperty(s!, key: kVTPixelTransferPropertyKey_DownsamplingMode, value: kVTDownsamplingMode_Average)
    return s!
}
func withContext(_ pb: CVPixelBuffer, _ body: (CGContext) -> Void) {
    CVPixelBufferLockBaseAddress(pb, [])
    let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: CVPixelBufferGetWidth(pb), height: CVPixelBufferGetHeight(pb),
                        bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pb), space: sRGB, bitmapInfo: bgraInfo)!
    body(ctx)
    CVPixelBufferUnlockBaseAddress(pb, [])
}

// MARK: - Metrics on 4:4:4 8-bit biplanar buffers

struct Quality { var psnrY = 0.0, psnrC = 0.0, ssimY = 0.0, edgePsnrY = 0.0, edgePsnrC = 0.0 }
func psnr(_ sse: Double, _ n: Int) -> Double { n == 0 ? 0 : (sse == 0 ? 99 : min(99, 10 * log10(255 * 255 / (sse / Double(n))))) }

func measure(ref: CVPixelBuffer, out: CVPixelBuffer) -> Quality {
    CVPixelBufferLockBaseAddress(ref, .readOnly); CVPixelBufferLockBaseAddress(out, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(ref, .readOnly); CVPixelBufferUnlockBaseAddress(out, .readOnly) }
    let w = CVPixelBufferGetWidth(ref), h = CVPixelBufferGetHeight(ref)
    let ry = CVPixelBufferGetBaseAddressOfPlane(ref, 0)!.assumingMemoryBound(to: UInt8.self), rys = CVPixelBufferGetBytesPerRowOfPlane(ref, 0)
    let oy = CVPixelBufferGetBaseAddressOfPlane(out, 0)!.assumingMemoryBound(to: UInt8.self), oys = CVPixelBufferGetBytesPerRowOfPlane(out, 0)
    let rc = CVPixelBufferGetBaseAddressOfPlane(ref, 1)!.assumingMemoryBound(to: UInt8.self), rcs = CVPixelBufferGetBytesPerRowOfPlane(ref, 1)
    let oc = CVPixelBufferGetBaseAddressOfPlane(out, 1)!.assumingMemoryBound(to: UInt8.self), ocs = CVPixelBufferGetBytesPerRowOfPlane(out, 1)
    var sseY = 0.0, sseC = 0.0, eY = 0.0, eC = 0.0, edges = 0
    for y in 0 ..< h {
        let r = ry + y * rys, o = oy + y * oys, r2 = rc + y * rcs, o2 = oc + y * ocs
        let below = ry + min(y + 1, h - 1) * rys
        for x in 0 ..< w {
            let d = Double(Int(r[x]) - Int(o[x])), dy = d * d
            let du = Double(Int(r2[2 * x]) - Int(o2[2 * x])), dv = Double(Int(r2[2 * x + 1]) - Int(o2[2 * x + 1])), dc = du * du + dv * dv
            sseY += dy; sseC += dc
            // An edge pixel: text strokes, UI lines and shape borders in the source.
            let g = abs(Int(r[min(x + 1, w - 1)]) - Int(r[x])) + abs(Int(below[x]) - Int(r[x]))
            if g >= 32 { eY += dy; eC += dc; edges += 1 }
        }
    }
    // SSIM on luma over 8x8 blocks.
    let c1 = 6.5025, c2 = 58.5225
    var ssim = 0.0, blocks = 0
    for by in stride(from: 0, to: h - 7, by: 8) {
        for bx in stride(from: 0, to: w - 7, by: 8) {
            var sx = 0.0, sy = 0.0, sxx = 0.0, syy = 0.0, sxy = 0.0
            for y in by ..< by + 8 {
                let r = ry + y * rys, o = oy + y * oys
                for x in bx ..< bx + 8 { let a = Double(r[x]), b = Double(o[x]); sx += a; sy += b; sxx += a * a; syy += b * b; sxy += a * b }
            }
            let mx = sx / 64, my = sy / 64, vx = sxx / 64 - mx * mx, vy = syy / 64 - my * my, cxy = sxy / 64 - mx * my
            ssim += ((2 * mx * my + c1) * (2 * cxy + c2)) / ((mx * mx + my * my + c1) * (vx + vy + c2)); blocks += 1
        }
    }
    return Quality(psnrY: psnr(sseY, w * h), psnrC: psnr(sseC, 2 * w * h), ssimY: ssim / Double(blocks),
                   edgePsnrY: psnr(eY, edges), edgePsnrC: psnr(eC, 2 * edges))
}

// MARK: - Encoding

final class Collected: @unchecked Sendable {
    let lock = NSLock()
    var samples: [(index: Int, sample: CMSampleBuffer, latencyMs: Double)] = []
    var submitted: [Int: UInt64] = [:]
    var dropped = 0
    var droppedAt: [Int] = []
}

func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

func makeEncoder(_ o: Options, _ ew: Int, _ eh: Int) -> VTCompressionSession {
    let spec: CFDictionary? = o.lowLatency ? [kVTVideoEncoderSpecification_EnableLowLatencyRateControl: kCFBooleanTrue] as CFDictionary : nil
    var s: VTCompressionSession?
    let st = VTCompressionSessionCreate(allocator: nil, width: Int32(ew), height: Int32(eh),
                                        codecType: o.codec == "h264" ? kCMVideoCodecType_H264 : kCMVideoCodecType_HEVC,
                                        encoderSpecification: spec, imageBufferAttributes: nil, compressedDataAllocator: nil,
                                        outputCallback: nil, refcon: nil, compressionSessionOut: &s)
    guard st == noErr, let s else { fatalError("VTCompressionSessionCreate \(st)") }
    func set(_ k: CFString, _ v: CFTypeRef) {
        let r = VTSessionSetProperty(s, key: k, value: v)
        if r != noErr { FileHandle.standardError.write("[\(o.label)] \(k) refused: \(r)\n".data(using: .utf8)!) }
    }
    // MacSenderVideoEncoder.create, property for property.
    set(kVTCompressionPropertyKey_RealTime, kCFBooleanTrue)
    set(kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse)
    set(kVTCompressionPropertyKey_ProfileLevel, o.codec == "h264" ? kVTProfileLevel_H264_High_AutoLevel
        : (o.fourTwoTwo ? kVTProfileLevel_HEVC_Main42210_AutoLevel : kVTProfileLevel_HEVC_Main_AutoLevel))
    set(kVTCompressionPropertyKey_MaxKeyFrameInterval, 3600 as CFNumber)
    set(kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, 60 as CFNumber)
    set(kVTCompressionPropertyKey_MaxFrameDelayCount, 0 as CFNumber)
    set(kVTCompressionPropertyKey_AverageBitRate, o.bitrate as CFNumber)
    set(kVTCompressionPropertyKey_ExpectedFrameRate, o.fps as CFNumber)
    set(kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality, o.speed ? kCFBooleanTrue : kCFBooleanFalse)
    // Variants.
    if let q = o.maxQP { set(kVTCompressionPropertyKey_MaxAllowedFrameQP, q as CFNumber) }
    if let a = o.spatialAQ { set(kVTCompressionPropertyKey_SpatialAdaptiveQPLevel, a as CFNumber) }
    if let f = o.rateLimit { set(kVTCompressionPropertyKey_DataRateLimits, [Double(o.bitrate) * f / 8, 1.0] as CFArray) }
    if o.keyBoost != 1 { set(kVTCompressionPropertyKey_AverageBitRate, Int(Double(o.bitrate) * o.keyBoost) as CFNumber) }
    VTCompressionSessionPrepareToEncodeFrames(s)
    return s
}

struct Row { var scene: String, phase: String, index: Int, bytes: Int, key: Bool, latencyMs: Double, q: Quality }

func run(_ o: Options, _ desk: Desktop) -> [Row] {
    let ew = Int((Double(o.width) * o.raster / 2).rounded()) * 2, eh = Int((Double(o.height) * o.raster / 2).rounded()) * 2
    let inFormat = o.fourTwoTwo ? kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    let srcPool = makePool(o.width, o.height, kCVPixelFormatType_32BGRA), inPool = makePool(ew, eh, inFormat)
    let refPool = makePool(o.width, o.height, kCVPixelFormatType_444YpCbCr8BiPlanarVideoRange)
    let xfer = transferSession()
    var rows: [Row] = []

    func source(_ scene: String, _ t: Int) -> CVPixelBuffer {
        let pb = buffer(srcPool)
        withContext(pb) { desk.render(scene, t, into: $0) }
        return pb
    }

    if o.ceiling {
        // The loss of the 4:2:0 round trip alone: the best any 4:2:0 encode could do.
        let ref = buffer(refPool), shown = buffer(refPool), input = buffer(inPool)
        for scene in o.scenes {
            let src = source(scene, 0)
            VTPixelTransferSessionTransferImage(xfer, from: src, to: ref)
            VTPixelTransferSessionTransferImage(xfer, from: src, to: input)
            VTPixelTransferSessionTransferImage(xfer, from: input, to: shown)
            rows.append(Row(scene: scene, phase: "ceiling", index: 0, bytes: 0, key: true, latencyMs: 0, q: measure(ref: ref, out: shown)))
        }
        return rows
    }
    for scene in o.scenes {
        let motion = ["static": 1, "type": 30, "scroll": 60, "drag": 60, "video": 90, "pan": 60][scene]! / (scene == "static" ? 1 : o.step)
        // Typing changes the screen ten times a second; everything else moves every refresh.
        let interval = scene == "type" ? 0.1 : 1.0 / Double(o.fps)
        let enc = makeEncoder(o, ew, eh)
        if scene == o.scenes[0] {
            // Low-latency rate control selects the rtvc encoder, which has no
            // UsingHardwareAcceleratedVideoEncoder property; report the encoder by its ID.
            var idRef: Unmanaged<CFTypeRef>?
            _ = withUnsafeMutablePointer(to: &idRef) {
                VTSessionCopyProperty(enc, key: kVTCompressionPropertyKey_EncoderID, allocator: nil, valueOut: UnsafeMutableRawPointer($0))
            }
            FileHandle.standardError.write("[\(o.label)] encoder \(idRef.map { "\($0.takeRetainedValue())" } ?? "?") \(ew)x\(eh)\n".data(using: .utf8)!)
        }
        let got = Collected()
        let start = now()
        var last: CVPixelBuffer?
        for i in 0 ..< motion + o.repeats {
            let due = start + UInt64(Double(i) * interval * 1e9)
            if now() < due { usleep(UInt32((due - now()) / 1000)) }
            let input: CVPixelBuffer
            if i < motion {
                input = buffer(inPool)
                VTPixelTransferSessionTransferImage(xfer, from: source(scene, i * o.step), to: input)
                last = input
            } else {
                input = last!   // the sender replays its last pixel buffer the same way
            }
            got.lock.lock(); got.submitted[i] = now(); got.lock.unlock()
            let pts = CMTime(value: Int64(Double(i) * interval * 1_000_000), timescale: 1_000_000)
            let props: CFDictionary? = i == 0 ? [kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue] as CFDictionary : nil
            if o.keyBoost != 1 && i == o.keyBoostFrames + 1 {
                VTSessionSetProperty(enc, key: kVTCompressionPropertyKey_AverageBitRate, value: o.bitrate as CFNumber)
            }
            VTCompressionSessionEncodeFrame(enc, imageBuffer: input, presentationTimeStamp: pts, duration: .invalid,
                                            frameProperties: props, infoFlagsOut: nil) { status, flags, sample in
                let t = now()
                got.lock.lock(); defer { got.lock.unlock() }
                guard status == noErr, let sample, !flags.contains(.frameDropped) else { got.dropped += 1; got.droppedAt.append(i); return }
                got.samples.append((i, sample, Double(t - got.submitted[i]!) / 1e6))
            }
        }
        VTCompressionSessionCompleteFrames(enc, untilPresentationTimeStamp: .invalid)
        VTCompressionSessionInvalidate(enc)
        if got.dropped > 0 {
            FileHandle.standardError.write("[\(o.label)] \(scene): \(got.dropped) frames dropped at \(got.droppedAt.sorted())\n".data(using: .utf8)!)
        }

        // Decode in order and compare each frame with its source.
        let samples = got.samples.sorted { $0.index < $1.index }
        var dec: VTDecompressionSession?
        VTDecompressionSessionCreate(allocator: nil, formatDescription: CMSampleBufferGetFormatDescription(samples[0].sample)!,
                                     decoderSpecification: nil, imageBufferAttributes: nil, outputCallback: nil, decompressionSessionOut: &dec)
        var refIndex = -1
        let ref = buffer(refPool), shown = buffer(refPool)
        for s in samples {
            var decoded: CVPixelBuffer?
            VTDecompressionSessionDecodeFrame(dec!, sampleBuffer: s.sample, flags: [], infoFlagsOut: nil) { st, _, image, _, _ in
                if st == noErr { decoded = image }
            }
            VTDecompressionSessionWaitForAsynchronousFrames(dec!)
            guard let decoded else { FileHandle.standardError.write("decode failed at \(scene) \(s.index)\n".data(using: .utf8)!); continue }
            let srcIndex = min(s.index, motion - 1)
            if srcIndex != refIndex { VTPixelTransferSessionTransferImage(xfer, from: source(scene, srcIndex * o.step), to: ref); refIndex = srcIndex }
            VTPixelTransferSessionTransferImage(xfer, from: decoded, to: shown)
            let notSync = (CMSampleBufferGetSampleAttachmentsArray(s.sample, createIfNecessary: false) as? [[CFString: Any]])?
                .first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false
            rows.append(Row(scene: scene, phase: s.index < motion ? "motion" : "repeat", index: s.index,
                            bytes: CMSampleBufferGetTotalSampleSize(s.sample), key: !notSync, latencyMs: s.latencyMs,
                            q: measure(ref: ref, out: shown)))
        }
        VTDecompressionSessionInvalidate(dec!)
    }
    return rows
}

// MARK: - Main

// Other tools compile this file with their own main.swift to reuse the scenes and the encoder set-up.
// Run as a single-file program, the global below runs the bench; linked into another tool, nothing
// reads it, so it never runs. (Swift rejects top-level statements in a non-main file even inside an
// inactive #if.)
func benchMain() {
    let o = Options(CommandLine.arguments)
    let desk = Desktop(w: o.width, h: o.height, code: (try? String(contentsOfFile: o.codeFile, encoding: .utf8)) ?? "let x = 1",
                       doc: (try? String(contentsOfFile: o.docFile, encoding: .utf8)) ?? "# Doc")
    let rows = run(o, desk)
    var csv = "label,size,codec,bitrate,raster,speed,maxqp,aq,scene,phase,index,bytes,key,latency_ms,psnr_y,psnr_c,ssim_y,edge_psnr_y,edge_psnr_c\n"
    for r in rows {
        csv += "\(o.label),\(o.width)x\(o.height),\(o.codec)\(o.fourTwoTwo ? "422" : ""),\(o.bitrate),\(o.raster),\(o.speed ? 1 : 0),\(o.maxQP ?? 0),\(o.spatialAQ ?? -1),"
        csv += "\(r.scene),\(r.phase),\(r.index),\(r.bytes),\(r.key ? 1 : 0),"
        csv += String(format: "%.2f,%.3f,%.3f,%.5f,%.3f,%.3f\n", r.latencyMs, r.q.psnrY, r.q.psnrC, r.q.ssimY, r.q.edgePsnrY, r.q.edgePsnrC)
    }
    try! csv.write(toFile: o.out, atomically: true, encoding: .utf8)
    print("\(o.label): \(rows.count) frames -> \(o.out)")
}

let benchMainRan: Void = benchMain()
