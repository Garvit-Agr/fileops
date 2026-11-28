import Foundation

/// Audio/video tags through ffmpeg stream copy: lossless, the media streams are untouched.
enum MediaMeta {
    static func read(_ url: URL) async throws -> [MetaField] {
        let info = MediaInfo.probe(url)
        var out: [MetaField] = [
            MetaField(key: "info:duration", group: "Stream", name: "Duration", value: String(format: "%.2f s", info.duration), editable: false),
        ]
        if let v = info.videoCodec { out.append(MetaField(key: "info:video", group: "Stream", name: "Video", value: "\(v) \(info.width)×\(info.height) @ \(info.fps) fps", editable: false)) }
        if let a = info.audioCodec { out.append(MetaField(key: "info:audio", group: "Stream", name: "Audio", value: "\(a) \(info.sampleRate) Hz, \(info.channels) ch", editable: false)) }
        for (k, v) in info.tags where !["major_brand", "minor_version", "compatible_brands"].contains(k) {
            out.append(MetaField(key: "media:\(k)", group: "Tags", name: k, value: v, editable: true))
        }
        return out
    }

    static func write(_ url: URL, changes: [String: String?], strip: Bool, ctx: JobContext) async throws -> URL {
        let info = MediaInfo.probe(url)
        let ext = url.pathExtension.lowercased()
        let out = ctx.outputURL(for: url, ext: ext, suffix: strip ? "-clean" : "-edited")
        var args = ["-i", url.path, "-map", "0", "-c", "copy"]
        if strip {
            // Drop global, stream and chapter tags, and the encoder string ffmpeg would add.
            args += ["-map_metadata", "-1", "-map_chapters", "-1", "-fflags", "+bitexact", "-flags:v", "+bitexact", "-flags:a", "+bitexact"]
            args += ["-map", "-0:d?", "-map", "-0:t?"]   // timecode/data tracks can carry device info
        } else {
            for (key, value) in changes where key.hasPrefix("media:") {
                args += ["-metadata", "\(key.dropFirst(6))=\(value ?? "")"]   // empty value removes the tag
            }
            if ["mp4", "mov", "m4a", "m4v"].contains(ext) { args += ["-movflags", "use_metadata_tags"] }
        }
        args.append(out.path)
        try await FFmpeg.run(args, duration: info.duration, ctx: ctx)
        return out
    }
}
