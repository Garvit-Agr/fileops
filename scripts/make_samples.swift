// Generates synthetic test files (no network, nothing personal).
// usage: swift scripts/make_samples.swift Tests/samples
import AppKit
import ImageIO
import CoreImage
import AVFoundation

let dir = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Tests/samples")
try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

func canvas(_ w: Int, _ h: Int, alpha: Bool = false, _ draw: (CGContext) -> Void) -> CGImage {
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: sRGB,
                      bitmapInfo: (alpha ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
    draw(c)
    NSGraphicsContext.restoreGraphicsState()
    return c.makeImage()!
}

func text(_ s: String, _ size: CGFloat, at p: CGPoint, color: NSColor = .black) {
    (s as NSString).draw(at: p, withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: .bold), .foregroundColor: color])
}

func save(_ img: CGImage, _ name: String, _ type: String, props: [String: Any] = [:]) {
    let d = CGImageDestinationCreateWithURL(dir.appendingPathComponent(name) as CFURL, type as CFString, 1, nil)!
    CGImageDestinationAddImage(d, img, props as CFDictionary)
    CGImageDestinationFinalize(d)
}

// 1. A "photo" JPEG with camera EXIF and GPS, to test conversion and metadata stripping.
let photo = canvas(2400, 1600) { c in
    let g = CGGradient(colorsSpace: sRGB, colors: [NSColor.systemTeal.cgColor, NSColor.systemIndigo.cgColor] as CFArray, locations: [0, 1])!
    c.drawLinearGradient(g, start: .zero, end: CGPoint(x: 2400, y: 1600), options: [])
    for i in 0..<40 {
        c.setFillColor(NSColor(hue: CGFloat(i) / 40, saturation: 0.7, brightness: 0.95, alpha: 0.8).cgColor)
        c.fillEllipse(in: CGRect(x: (i * 211) % 2200, y: (i * 137) % 1400, width: 160, height: 160))
    }
    text("FileOps sample photo", 110, at: CGPoint(x: 120, y: 700), color: .white)
}
save(photo, "photo.jpg", "public.jpeg", props: [
    kCGImageDestinationLossyCompressionQuality as String: 0.92,
    kCGImagePropertyOrientation as String: 1,
    kCGImagePropertyTIFFDictionary as String: [kCGImagePropertyTIFFMake as String: "SampleCam", kCGImagePropertyTIFFModel as String: "X100",
                                               kCGImagePropertyTIFFArtist as String: "Test Person", kCGImagePropertyTIFFSoftware as String: "make_samples"],
    kCGImagePropertyExifDictionary as String: [kCGImagePropertyExifDateTimeOriginal as String: "2026:01:02 03:04:05",
                                               kCGImagePropertyExifLensModel as String: "Test Lens 35mm"],
    kCGImagePropertyGPSDictionary as String: [kCGImagePropertyGPSLatitude as String: 51.4779, kCGImagePropertyGPSLatitudeRef as String: "N",
                                              kCGImagePropertyGPSLongitude as String: 0.0015, kCGImagePropertyGPSLongitudeRef as String: "W"],
])

// 2. A transparent PNG logo.
let logo = canvas(800, 800, alpha: true) { c in
    c.setFillColor(NSColor.systemOrange.cgColor)
    c.fillEllipse(in: CGRect(x: 100, y: 100, width: 600, height: 600))
    text("PNG", 160, at: CGPoint(x: 230, y: 300), color: .white)
}
save(logo, "logo.png", "public.png")

// 3. A QR code (payload is plain text; nothing is fetched).
let qrFilter = CIFilter(name: "CIQRCodeGenerator", parameters: ["inputMessage": Data("FILEOPS-QR-TEST-42".utf8), "inputCorrectionLevel": "M"])!
let qrCI = qrFilter.outputImage!.transformed(by: CGAffineTransform(scaleX: 20, y: 20))
let qrCG = CIContext().createCGImage(qrCI, from: qrCI.extent)!
let qr = canvas(qrCG.width + 80, qrCG.height + 80) { c in
    c.setFillColor(.white); c.fill(CGRect(x: 0, y: 0, width: qrCG.width + 80, height: qrCG.height + 80))
    c.draw(qrCG, in: CGRect(x: 40, y: 40, width: qrCG.width, height: qrCG.height))
}
save(qr, "qr.png", "public.png")

// 4. A document scan with text, for OCR / redaction.
let scan = canvas(1700, 2200) { c in
    c.setFillColor(.white); c.fill(CGRect(x: 0, y: 0, width: 1700, height: 2200))
    let lines = ["CONFIDENTIAL MEMO", "Account number: 1234 5678 9012", "Name: Sample Person", "The quick brown fox jumps over the lazy dog.",
                 "Meeting at 10:30 in room 204.", "Total: 4,250.00"]
    for (i, l) in lines.enumerated() { text(l, 64, at: CGPoint(x: 120, y: 1900 - CGFloat(i) * 150)) }
}
save(scan, "scan.png", "public.png")

// 5. A small SVG.
try! """
<svg xmlns="http://www.w3.org/2000/svg" width="300" height="200" viewBox="0 0 300 200">
  <rect width="300" height="200" rx="24" fill="#2E86AB"/>
  <circle cx="90" cy="100" r="55" fill="#F6C85F"/>
  <text x="160" y="115" font-family="Helvetica" font-size="42" fill="white">SVG</text>
</svg>
""".write(to: dir.appendingPathComponent("drawing.svg"), atomically: true, encoding: .utf8)

// 6. A 4-second H.264 test clip with a moving square and a 440 Hz tone.
func makeVideo() {
    let url = dir.appendingPathComponent("clip.mov")
    try? FileManager.default.removeItem(at: url)
    let w = try! AVAssetWriter(outputURL: url, fileType: .mov)
    let vIn = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 640, AVVideoHeightKey: 360])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: vIn, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 640, kCVPixelBufferHeightKey as String: 360])
    let aIn = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128000])
    w.add(vIn); w.add(aIn)
    w.metadata = [{ let m = AVMutableMetadataItem(); m.identifier = .commonIdentifierTitle; m.value = "Sample Clip" as NSString; return m }(),
                  { let m = AVMutableMetadataItem(); m.identifier = .quickTimeMetadataLocationISO6709; m.value = "+51.4779-000.0015/" as NSString; return m }()]
    w.startWriting(); w.startSession(atSourceTime: .zero)
    let fps: Int32 = 30
    // Audio: 4 s of a 440 Hz sine, interleaved float32 stereo, appended alongside the video so the
    // writer can interleave (writing all video first would stall it).
    let rate = 44100.0, frames = 4 * 44100
    var fmt = AudioStreamBasicDescription(mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
                                          mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, mBytesPerPacket: 8,
                                          mFramesPerPacket: 1, mBytesPerFrame: 8, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
    var desc: CMAudioFormatDescription?
    CMAudioFormatDescriptionCreate(allocator: nil, asbd: &fmt, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &desc)
    var audioPos = 0
    func appendAudio(upTo end: Int) {
        while audioPos < min(end, frames) {
            while !aIn.isReadyForMoreMediaData { usleep(500) }
            let chunk = min(1470, frames - audioPos)
            var samples = [Float](repeating: 0, count: chunk * 2)
            for i in 0..<chunk { let v = Float(sin(2 * .pi * 440 * Double(audioPos + i) / rate) * 0.3); samples[2 * i] = v; samples[2 * i + 1] = v }
            var block: CMBlockBuffer?
            let bytes = samples.count * 4
            CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil, customBlockSource: nil,
                                               offsetToData: 0, dataLength: bytes, flags: 0, blockBufferOut: &block)
            samples.withUnsafeBytes { _ = CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block!, offsetIntoDestination: 0, dataLength: bytes) }
            var sb: CMSampleBuffer?
            CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block!, formatDescription: desc!, sampleCount: chunk,
                                                                 presentationTimeStamp: CMTime(value: CMTimeValue(audioPos), timescale: 44100),
                                                                 packetDescriptions: nil, sampleBufferOut: &sb)
            aIn.append(sb!)
            audioPos += chunk
        }
    }
    for f in 0..<(4 * Int(fps)) {
        appendAudio(upTo: (f + 1) * 44100 / Int(fps))
        while !vIn.isReadyForMoreMediaData { usleep(500) }
        var pb: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &pb)
        CVPixelBufferLockBaseAddress(pb!, [])
        let c = CGContext(data: CVPixelBufferGetBaseAddress(pb!), width: 640, height: 360, bitsPerComponent: 8,
                          bytesPerRow: CVPixelBufferGetBytesPerRow(pb!), space: sRGB,
                          bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        c.setFillColor(NSColor(hue: CGFloat(f) / 120, saturation: 0.5, brightness: 0.4, alpha: 1).cgColor)
        c.fill(CGRect(x: 0, y: 0, width: 640, height: 360))
        c.setFillColor(NSColor.white.cgColor)
        c.fill(CGRect(x: 20 + f * 4, y: 140, width: 80, height: 80))
        CVPixelBufferUnlockBaseAddress(pb!, [])
        adaptor.append(pb!, withPresentationTime: CMTime(value: CMTimeValue(f), timescale: fps))
    }
    appendAudio(upTo: frames)
    vIn.markAsFinished()
    aIn.markAsFinished()
    let sem = DispatchSemaphore(value: 0)
    w.finishWriting { sem.signal() }
    sem.wait()
    if w.status != .completed { print("video failed: \(String(describing: w.error))") }
}
makeVideo()
print("samples in \(dir.path)")
