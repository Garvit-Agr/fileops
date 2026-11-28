import Foundation

/// What ffmpeg says about a media file's streams and tags.
public struct MediaInfo: Sendable {
    public var duration: Double = 0
    public var videoCodec: String?
    public var audioCodec: String?
    public var width = 0, height = 0
    public var fps: Double = 30
    public var sampleRate = 48000
    public var channels = 2
    public var bitrate: Int = 0          // total kb/s
    public var tags: [(String, String)] = []
    public var hasVideo: Bool { videoCodec != nil }
    public var hasAudio: Bool { audioCodec != nil }

    public static func probe(_ url: URL) -> MediaInfo {
        parse(FFmpeg.header(url))
    }

    static func parse(_ s: String) -> MediaInfo {
        var info = MediaInfo()
        var inGlobalMeta = false
        var seenStream = false
        for raw in s.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let indent = line.prefix { $0 == " " }.count
            if trimmed.hasPrefix("Duration:") {
                inGlobalMeta = false
                let parts = trimmed.components(separatedBy: ", ")
                if let d = parts.first?.dropFirst("Duration: ".count) { info.duration = Params.parseTime(String(d)) ?? 0 }
                if let b = parts.first(where: { $0.hasPrefix("bitrate:") }) {
                    info.bitrate = Int(b.replacingOccurrences(of: "bitrate: ", with: "").replacingOccurrences(of: " kb/s", with: "")) ?? 0
                }
                continue
            }
            if trimmed == "Metadata:" && indent == 2 && !seenStream { inGlobalMeta = true; continue }
            if inGlobalMeta {
                if indent >= 4, let colon = trimmed.range(of: " : ") ?? trimmed.range(of: ": ") {
                    let k = trimmed[..<colon.lowerBound].trimmingCharacters(in: .whitespaces)
                    let v = trimmed[colon.upperBound...].trimmingCharacters(in: .whitespaces)
                    info.tags.append((k, v))
                    continue
                }
                inGlobalMeta = false
            }
            guard trimmed.hasPrefix("Stream #") else { continue }
            seenStream = true
            if let r = trimmed.range(of: "Video: "), !trimmed.contains("(attached pic)"), info.videoCodec == nil {
                let rest = String(trimmed[r.upperBound...])
                info.videoCodec = rest.split(separator: " ").first.map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: ",")) }
                if let m = rest.range(of: #"(\d{2,5})x(\d{2,5})"#, options: .regularExpression) {
                    let dims = rest[m].split(separator: "x")
                    info.width = Int(dims[0]) ?? 0; info.height = Int(dims[1]) ?? 0
                }
                if let m = rest.range(of: #"([\d.]+) fps"#, options: .regularExpression) {
                    info.fps = Double(rest[m].split(separator: " ")[0]) ?? 30
                }
            } else if let r = trimmed.range(of: "Audio: "), info.audioCodec == nil {
                let rest = String(trimmed[r.upperBound...])
                info.audioCodec = rest.split(separator: " ").first.map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: ",")) }
                if let m = rest.range(of: #"(\d+) Hz"#, options: .regularExpression) { info.sampleRate = Int(rest[m].split(separator: " ")[0]) ?? 48000 }
                if rest.contains("mono") { info.channels = 1 }
                else if rest.contains("5.1") { info.channels = 6 }
            }
        }
        return info
    }
}

/// Per-container encoder choices. Everything is LGPL-clean: H.264/HEVC use Apple's VideoToolbox.
enum Encoding {
    static let videoContainers = ["mp4", "mov", "m4v", "mkv", "webm", "avi", "wmv"]
    static let audioContainers = ["mp3", "m4a", "wav", "flac", "ogg", "opus", "aiff", "wma"]

    /// Video + audio codec args for a full re-encode into `ext`.
    static func video(_ ext: String, info: MediaInfo, quality: Int = 65, videoBitrate: Int? = nil, audioBitrate: Int? = nil) -> [String] {
        var v: [String], a: [String]
        let vb = videoBitrate.map { ["-b:v", "\($0)k"] }
        switch ext {
        case "webm":
            v = ["-c:v", "libvpx-vp9", "-row-mt", "1", "-deadline", "good", "-cpu-used", "4"] + (vb ?? ["-crf", "33", "-b:v", "0"])
            a = ["-c:a", "libopus", "-b:a", "\(audioBitrate ?? 128)k"]
        case "avi":
            v = ["-c:v", "mpeg4", "-vtag", "XVID"] + (vb ?? ["-q:v", "4"])
            a = ["-c:a", "libmp3lame", "-b:a", "\(audioBitrate ?? 192)k"]
        case "wmv":
            v = ["-c:v", "wmv2"] + (vb ?? ["-b:v", "\(max(1000, info.width * info.height * 6 / 1000))k"])
            a = ["-c:a", "wmav2", "-b:a", "\(audioBitrate ?? 192)k"]
        default:   // mp4, mov, m4v, mkv
            v = ["-c:v", "h264_videotoolbox", "-pix_fmt", "yuv420p"] + (vb ?? ["-q:v", "\(quality)"])
            a = ["-c:a", "aac", "-b:a", "\(audioBitrate ?? 160)k"]
            if ext != "mkv" { v += ["-movflags", "+faststart"] }
        }
        if !info.hasAudio { a = ["-an"] }
        return v + a
    }

    /// Stream copy is possible (lossless, fast) when the target container accepts the existing codecs.
    static func canCopy(_ info: MediaInfo, to ext: String) -> Bool {
        let vc = info.videoCodec ?? "", ac = info.audioCodec ?? ""
        let audioOK: (Set<String>) -> Bool = { !info.hasAudio || $0.contains(ac) }
        switch ext {
        case "mp4", "m4v", "mov": return ["h264", "hevc", "mpeg4"].contains(vc) && audioOK(["aac", "mp3", "alac", "ac3"])
        case "mkv": return info.hasVideo && !["rawvideo", "wmv1", "wmv2", "wmv3", "vc1"].contains(vc) && audioOK(["aac", "mp3", "opus", "vorbis", "flac", "ac3", "eac3", "alac", "pcm_s16le"])
        case "webm": return ["vp8", "vp9"].contains(vc) && audioOK(["opus", "vorbis"])
        default: return false
        }
    }

    static func audio(_ ext: String, bitrate: Int? = nil) -> [String] {
        switch ext {
        case "mp3": return ["-c:a", "libmp3lame"] + (bitrate.map { ["-b:a", "\($0)k"] } ?? ["-q:a", "2"])
        case "m4a": return ["-c:a", "aac", "-b:a", "\(bitrate ?? 256)k"]
        case "wav": return ["-c:a", "pcm_s16le"]
        case "aiff": return ["-c:a", "pcm_s16be"]
        case "flac": return ["-c:a", "flac"]
        case "ogg": return ["-c:a", "libvorbis"] + (bitrate.map { ["-b:a", "\($0)k"] } ?? ["-q:a", "6"])
        case "opus": return ["-c:a", "libopus", "-b:a", "\(bitrate ?? 128)k"]
        case "wma": return ["-c:a", "wmav2", "-b:a", "\(bitrate ?? 192)k", "-f", "asf"]
        default: return ["-c:a", "aac"]
        }
    }

    /// Re-encode args for whatever kind `url` is, keeping its container.
    static func same(_ url: URL, info: MediaInfo) -> [String] {
        let ext = outExt(url, info: info)
        return info.hasVideo ? video(ext, info: info) : audio(ext) + ["-vn"]
    }

    /// Output extension for a re-encode of `url` (exotic containers fall back to mp4/m4a).
    static func outExt(_ url: URL, info: MediaInfo) -> String {
        let ext = url.pathExtension.lowercased()
        if info.hasVideo { return videoContainers.contains(ext) ? ext : "mp4" }
        return audioContainers.contains(ext) ? ext : (ext == "aif" ? "aiff" : "m4a")
    }
}
