import Foundation

private func fmt(_ t: Double) -> String { String(format: "%.3f", t) }

/// Shared runner: re-encode `input` keeping its container, with extra filter args.
private func reencode(_ input: URL, suffix: String, ctx: JobContext, pre: [String] = [], filters: [String] = [],
                      copyVideo: Bool = false, duration: Double? = nil) async throws -> URL {
    let info = MediaInfo.probe(input)
    let ext = Encoding.outExt(input, info: info)
    let out = ctx.outputURL(for: input, ext: ext, suffix: suffix)
    var codec = Encoding.same(input, info: info)
    if copyVideo, info.hasVideo {
        // Keep the picture untouched; only the audio is re-encoded.
        let audioOnly = Encoding.audio(ext == "webm" ? "opus" : ext == "avi" ? "mp3" : ext == "wmv" ? "wma" : "m4a")
            .filter { $0 != "-f" && $0 != "asf" }
        codec = ["-c:v", "copy"] + audioOnly
    }
    try await FFmpeg.run(pre + ["-i", input.path] + filters + codec + [out.path], duration: duration ?? info.duration, ctx: ctx)
    return out
}

// MARK: Trim

struct MediaTrimTool: FileTool {
    let id = "media.trim", title = "Trim", symbol = "scissors"
    let category = ToolCategory.media
    let editor = EditorKind.mediaTrim
    var params: [ParamSpec] {[
        .text(key: "start", label: "Start (s or m:ss)", placeholder: "0:00", defaultValue: "0"),
        .text(key: "end", label: "End (empty = to the end)", placeholder: "1:30"),
        .toggle(key: "precise", label: "Frame-accurate (re-encode; slower)", defaultValue: true),
    ]}
    func accepts(_ url: URL) -> Bool { isMedia(url) }
    func run(_ inputs: [URL], params: Params, ctx: JobContext) async throws -> [URL] {
        let input = inputs[0]
        let info = MediaInfo.probe(input)
        let start = params.time("start") ?? 0
        let end = params.time("end").flatMap { $0 > start ? min($0, info.duration > 0 ? info.duration : $0) : nil } ?? info.duration
        guard end > start else { throw FileOpsError.failed("End must be after start") }
        let ext = Encoding.outExt(input, info: info)
        let out = ctx.outputURL(for: input, ext: ext, suffix: "-trimmed")
        let codec = params.bool("precise", true) ? Encoding.same(input, info: info) : ["-c", "copy", "-map", "0"]
        try await FFmpeg.run(["-ss", fmt(start), "-to", fmt(end), "-i", input.path] + codec + [out.path], duration: end - start, ctx: ctx)
        return [out]
    }
}

// MARK: Split

struct MediaSplitTool: FileTool {
    let id = "media.split", title = "Split", symbol = "square.split.2x1"
    let category = ToolCategory.media
    let editor = EditorKind.mediaSplit
    var params: [ParamSpec] {[
        .choice(key: "mode", label: "Split", options: [("parts", "Into equal parts"), ("every", "Every N seconds"), ("at", "At times")], defaultValue: "parts"),
        .number(key: "parts", label: "Number of parts", min: 2, max: 50, step: 1, defaultValue: 2),
        .number(key: "every", label: "Segment length", min: 1, max: 7200, step: 1, defaultValue: 60, unit: "s"),
        .text(key: "at", label: "Split points (comma separated)", placeholder: "0:30, 1:45"),
        .toggle(key: "precise", label: "Frame-accurate (re-encode)", defaultValue: true),
    ]}
    func accepts(_ url: URL) -> Bool { isMedia(url) }
    func run(_ inputs: [URL], params: Params, ctx: JobContext) async throws -> [URL] {
        let input = inputs[0]
        let info = MediaInfo.probe(input)
        let total = info.duration
        guard total > 0 else { throw FileOpsError.failed("Unknown duration") }
        var cuts: [Double]
        switch params.string("mode", "parts") {
        case "every":
            let n = max(1, params.double("every", 60))
            cuts = Array(stride(from: n, to: total, by: n))
        case "at":
            cuts = params.string("at", "").split(separator: ",").compactMap { Params.parseTime($0.trimmingCharacters(in: .whitespaces)) }
                .filter { $0 > 0 && $0 < total }.sorted()
        default:
            let n = max(2, params.int("parts", 2))
            cuts = (1..<n).map { total * Double($0) / Double(n) }
        }
        let bounds = [0] + cuts + [total]
        let ext = Encoding.outExt(input, info: info)
        let folder = try ctx.outputFolder(for: input, suffix: " parts")
        let codec = params.bool("precise", true) ? Encoding.same(input, info: info) : ["-c", "copy", "-map", "0"]
        var outs: [URL] = []
        let base = input.deletingPathExtension().lastPathComponent
        for i in 0..<(bounds.count - 1) {
            ctx.progress(Double(i) / Double(bounds.count - 1), "Part \(i + 1)")
            let out = folder.appendingPathComponent(String(format: "%@ %02d.%@", base, i + 1, ext))
            try await FFmpeg.run(["-ss", fmt(bounds[i]), "-to", fmt(bounds[i + 1]), "-i", input.path] + codec + [out.path], ctx: ctx)
            outs.append(out)
        }
        return [folder]
    }
}

// MARK: Join

struct MediaJoinTool: FileTool {
    let id = "media.join", title = "Join", symbol = "link"
    let category = ToolCategory.media
    let multiInput = MultiInput.combined
    func accepts(_ url: URL) -> Bool { isMedia(url) }
    func run(_ inputs: [URL], params: Params, ctx: JobContext) async throws -> [URL] {
        guard inputs.count >= 2 else { throw FileOpsError.failed("Select two or more files to join") }
        let infos = inputs.map(MediaInfo.probe)
        let video = infos.allSatisfy(\.hasVideo)
        let audio = infos.allSatisfy(\.hasAudio)
        guard video || audio else { throw FileOpsError.failed("Mix of video and audio-only files can't be joined") }
        let first = infos[0]
        let W = max(2, first.width / 2 * 2), H = max(2, first.height / 2 * 2)
        var graph = ""
        for i in inputs.indices {
            if video {
                graph += "[\(i):v]scale=\(W):\(H):force_original_aspect_ratio=decrease,pad=\(W):\(H):(ow-iw)/2:(oh-ih)/2,setsar=1,fps=\(Int(first.fps.rounded())),format=yuv420p[v\(i)];"
            }
            if audio { graph += "[\(i):a]aresample=48000,aformat=sample_fmts=fltp:channel_layouts=stereo[a\(i)];" }
        }
        for i in inputs.indices { graph += (video ? "[v\(i)]" : "") + (audio ? "[a\(i)]" : "") }
        graph += "concat=n=\(inputs.count):v=\(video ? 1 : 0):a=\(audio ? 1 : 0)" + (video ? "[v]" : "") + (audio ? "[a]" : "")
        let ext = video ? Encoding.outExt(inputs[0], info: first) : Encoding.outExt(inputs[0], info: first)
        let out = ctx.outputURL(named: inputs[0].deletingPathExtension().lastPathComponent + " joined", ext: ext, near: inputs[0])
        var args: [String] = inputs.flatMap { ["-i", $0.path] } + ["-filter_complex", graph]
        if video { args += ["-map", "[v]"] }
        if audio { args += ["-map", "[a]"] }
        var info = first; if !audio { info.audioCodec = nil }
        args += video ? Encoding.video(ext, info: info) : Encoding.audio(ext)
        try await FFmpeg.run(args + [out.path], duration: infos.map(\.duration).reduce(0, +), ctx: ctx)
        return [out]
    }
}

// MARK: Video crop / speed / snapshot / redact / mute

struct VideoCropTool: FileTool {
    let id = "video.crop", title = "Crop Video", symbol = "crop"
    let category = ToolCategory.video
    let editor = EditorKind.videoCrop
    var params: [ParamSpec] {[ .text(key: "rect", label: "Crop (x,y,w,h px from top-left)", placeholder: "0,0,1280,720") ]}
    func accepts(_ url: URL) -> Bool { isVideo(url) }
    func run(_ inputs: [URL], params: Params, ctx: JobContext) async throws -> [URL] {
        guard let r = params.rect("rect"), r.width >= 2, r.height >= 2 else { throw FileOpsError.failed("Choose a crop area") }
        let w = Int(r.width) / 2 * 2, h = Int(r.height) / 2 * 2
        return [try await reencode(inputs[0], suffix: "-cropped", ctx: ctx, filters: ["-vf", "crop=\(w):\(h):\(Int(r.minX)):\(Int(r.minY))"])]
    }
}

struct MediaSpeedTool: FileTool {
    let id = "media.speed", title = "Speed", symbol = "gauge.with.dots.needle.67percent"
    let category = ToolCategory.media
    var params: [ParamSpec] {[
        .choice(key: "factor", label: "Speed", options: [("0.25", "0.25×"), ("0.5", "0.5×"), ("0.75", "0.75×"), ("1.25", "1.25×"),
                                                         ("1.5", "1.5×"), ("2", "2×"), ("3", "3×"), ("4", "4×")], defaultValue: "2"),
    ]}
    func accepts(_ url: URL) -> Bool { isMedia(url) }
    func run(_ inputs: [URL], params: Params, ctx: JobContext) async throws -> [URL] {
        let f = min(max(params.double("factor", 2), 0.25), 4)
        let info = MediaInfo.probe(inputs[0])
        // atempo accepts 0.5…2 per stage; chain stages for larger changes.
        var stages: [Double] = []
        var rest = f
        while rest > 2 { stages.append(2); rest /= 2 }
        while rest < 0.5 { stages.append(0.5); rest /= 0.5 }
        stages.append(rest)
        let atempo = stages.map { "atempo=\(String(format: "%.4f", $0))" }.joined(separator: ",")
        var filters: [String] = []
        if info.hasVideo { filters += ["-filter:v", "setpts=PTS/\(f)"] }
        if info.hasAudio { filters += ["-filter:a", atempo] }
        let label = f == f.rounded() ? "\(Int(f))x" : "\(f)x"
        return [try await reencode(inputs[0], suffix: "-\(label)", ctx: ctx, filters: filters, duration: info.duration / f)]
    }
}

struct VideoSnapshotTool: FileTool {
    let id = "video.snapshot", title = "Snapshot", symbol = "camera"
    let category = ToolCategory.video
    var params: [ParamSpec] {[
        .choice(key: "mode", label: "Take", options: [("at", "One frame at a time"), ("every", "A frame every N seconds")], defaultValue: "at"),
        .text(key: "at", label: "Time", placeholder: "0:05", defaultValue: "0"),
        .number(key: "every", label: "Every", min: 1, max: 600, step: 1, defaultValue: 10, unit: "s"),
        .choice(key: "format", label: "Format", options: [("png", "PNG"), ("jpg", "JPEG")], defaultValue: "png"),
    ]}
    func accepts(_ url: URL) -> Bool { isVideo(url) }
    func run(_ inputs: [URL], params: Params, ctx: JobContext) async throws -> [URL] {
        let input = inputs[0]
        let ext = params.string("format", "png")
        let q = ext == "jpg" ? ["-q:v", "2"] : []
        if params.string("mode", "at") == "every" {
            let folder = try ctx.outputFolder(for: input, suffix: " frames")
            let pattern = folder.appendingPathComponent("\(input.deletingPathExtension().lastPathComponent) %03d.\(ext)").path
            try await FFmpeg.run(["-i", input.path, "-vf", "fps=1/\(max(1, params.int("every", 10)))"] + q + [pattern],
                                 duration: MediaInfo.probe(input).duration, ctx: ctx)
            return [folder]
        }
        let t = params.time("at") ?? 0
        let out = ctx.outputURL(for: input, ext: ext, suffix: " \(String(format: "%.1f", t))s")
        try await FFmpeg.run(["-ss", fmt(t), "-i", input.path, "-frames:v", "1"] + q + [out.path], ctx: ctx)
        return [out]
    }
}

struct VideoRedactTool: FileTool {
    let id = "video.redact", title = "Redact Video", symbol = "rectangle.inset.filled"
    let category = ToolCategory.video
    let editor = EditorKind.videoRedact
    var params: [ParamSpec] {[
        .text(key: "rects", label: "Areas (x,y,w,h;… px)", placeholder: "100,50,300,80"),
        .choice(key: "style", label: "Style", options: [("black", "Solid box"), ("pixelate", "Heavy pixelation")], defaultValue: "black"),
        .text(key: "from", label: "From (empty = start)", placeholder: "0:00"),
        .text(key: "to", label: "To (empty = end)", placeholder: "0:10"),
    ]}
    func accepts(_ url: URL) -> Bool { isVideo(url) }
    func run(_ inputs: [URL], params: Params, ctx: JobContext) async throws -> [URL] {
        let rects = params.rects("rects")
        guard !rects.isEmpty else { throw FileOpsError.failed("Mark at least one area") }
        let from = params.time("from"), to = params.time("to")
        let enable = (from != nil || to != nil) ? ":enable='between(t,\(fmt(from ?? 0)),\(fmt(to ?? 1e9)))'" : ""
        var graph: String
        if ["pixelate", "blur"].contains(params.string("style", "black")) {
            graph = "[0:v]null[base0];"
            for (i, r) in rects.enumerated() {
                let w = max(2, Int(r.width)), h = max(2, Int(r.height))
                graph += "[base\(i)]split[b\(i)][c\(i)];[c\(i)]crop=\(w):\(h):\(Int(r.minX)):\(Int(r.minY)),scale=\(max(1, w / block(w, h))):\(max(1, h / block(w, h))),scale=\(w):\(h):flags=neighbor[bl\(i)];"
                graph += "[b\(i)][bl\(i)]overlay=\(Int(r.minX)):\(Int(r.minY))\(enable)[base\(i + 1)];"
            }
            graph += "[base\(rects.count)]null[v]"
        } else {
            graph = "[0:v]" + rects.map { "drawbox=x=\(Int($0.minX)):y=\(Int($0.minY)):w=\(Int($0.width)):h=\(Int($0.height)):color=black:t=fill\(enable)" }
                .joined(separator: ",") + "[v]"
        }
        // Redacted copies drop all metadata (titles, GPS, device info).
        return [try await reencode(inputs[0], suffix: "-redacted", ctx: ctx,
                                   filters: ["-filter_complex", graph, "-map", "[v]", "-map", "0:a?", "-map_metadata", "-1"])]
    }
}

/// Pixel block size: at least 1/6 of the box's short side, so text and faces can't be read back.
private func block(_ w: Int, _ h: Int) -> Int { max(8, min(w, h) / 6) }

struct VideoMuteTool: FileTool {
    let id = "video.mute", title = "Remove Audio", symbol = "speaker.slash"
    let category = ToolCategory.video
    func accepts(_ url: URL) -> Bool { isVideo(url) }
    func run(_ inputs: [URL], params: Params, ctx: JobContext) async throws -> [URL] {
        let info = MediaInfo.probe(inputs[0])
        let out = ctx.outputURL(for: inputs[0], ext: Encoding.outExt(inputs[0], info: info), suffix: "-muted")
        try await FFmpeg.run(["-i", inputs[0].path, "-map", "0:v", "-c:v", "copy", "-an", out.path], duration: info.duration, ctx: ctx)
        return [out]
    }
}

// MARK: Audio: normalize, bleep, channels

struct AudioNormalizeTool: FileTool {
    let id = "audio.normalize", title = "Normalize", symbol = "waveform.badge.plus"
    let category = ToolCategory.audio
    var params: [ParamSpec] {[
        .choice(key: "mode", label: "Method", options: [("loudness", "Loudness (EBU R128)"), ("peak", "Peak")], defaultValue: "loudness"),
        .number(key: "lufs", label: "Target loudness", min: -30, max: -8, step: 1, defaultValue: -16, unit: "LUFS"),
        .number(key: "peak", label: "Target peak", min: -12, max: 0, step: 0.5, defaultValue: -1, unit: "dBFS"),
    ]}
    func accepts(_ url: URL) -> Bool { isMedia(url) }
    func run(_ inputs: [URL], params: Params, ctx: JobContext) async throws -> [URL] {
        let input = inputs[0]
        let filter: String
        if params.string("mode", "loudness") == "peak" {
            // Measure the peak first, then apply the exact gain.
            let log = try await FFmpeg.run(["-loglevel", "info", "-i", input.path, "-af", "volumedetect", "-vn", "-f", "null", "-"], ctx: ctx)
            guard let r = log.range(of: #"max_volume: (-?[\d.]+) dB"#, options: .regularExpression),
                  let peak = Double(log[r].split(separator: " ")[1]) else { throw FileOpsError.failed("Couldn't measure peak") }
            filter = "volume=\(String(format: "%.2f", params.double("peak", -1) - peak))dB"
        } else {
            filter = "loudnorm=I=\(params.int("lufs", -16)):TP=-1.5:LRA=11"
        }
        let info = MediaInfo.probe(input)
        return [try await reencode(input, suffix: "-normalized", ctx: ctx,
                                   filters: ["-af", filter + ",aresample=\(info.sampleRate)"], copyVideo: true)]
    }
}

struct AudioBleepTool: FileTool {
    let id = "audio.bleep", title = "Bleep", symbol = "speaker.wave.2.bubble"
    let category = ToolCategory.audio
    let editor = EditorKind.audioBleep
    var params: [ParamSpec] {[
        .text(key: "ranges", label: "Ranges (start-end; …)", placeholder: "1.2-1.8; 4-4.5"),
        .choice(key: "sound", label: "Replace with", options: [("tone", "1 kHz bleep"), ("silence", "Silence")], defaultValue: "tone"),
    ]}
    func accepts(_ url: URL) -> Bool { isMedia(url) }
    func run(_ inputs: [URL], params: Params, ctx: JobContext) async throws -> [URL] {
        let ranges: [(Double, Double)] = params.string("ranges", "").split(separator: ";").compactMap { part in
            let ab = part.split(separator: "-").map { Params.parseTime($0.trimmingCharacters(in: .whitespaces)) }
            guard ab.count == 2, let a = ab[0], let b = ab[1], b > a else { return nil }
            return (a, b)
        }
        guard !ranges.isEmpty else { throw FileOpsError.failed("Give at least one range like 1.2-1.8") }
        let info = MediaInfo.probe(inputs[0])
        let cond = ranges.map { "between(t,\(fmt($0.0)),\(fmt($0.1)))" }.joined(separator: "+")
        var graph = "[0:a]volume=volume=0:enable='\(cond)'[muted]"
        if params.string("sound", "tone") == "tone" {
            graph += ";sine=frequency=1000:sample_rate=\(info.sampleRate):duration=\(fmt(info.duration)),volume=0.25,volume=volume=0:enable='not(\(cond))'[tone]"
            graph += ";[muted][tone]amix=inputs=2:duration=first:normalize=0[a]"
        } else {
            graph += ";[muted]anull[a]"
        }
        let mapVideo = info.hasVideo ? ["-map", "0:v"] : []
        return [try await reencode(inputs[0], suffix: "-bleeped", ctx: ctx,
                                   filters: ["-filter_complex", graph] + mapVideo + ["-map", "[a]"], copyVideo: true)]
    }
}

struct AudioChannelsTool: FileTool {
    let id = "audio.channels", title = "Channels", symbol = "hifispeaker.2"
    let category = ToolCategory.audio
    var params: [ParamSpec] {[
        .choice(key: "to", label: "Make it", options: [("mono", "Mono"), ("stereo", "Stereo"), ("left", "Left channel only"),
                                                       ("right", "Right channel only"), ("swap", "Swap left/right")], defaultValue: "mono"),
    ]}
    func accepts(_ url: URL) -> Bool { isMedia(url) }
    func run(_ inputs: [URL], params: Params, ctx: JobContext) async throws -> [URL] {
        let to = params.string("to", "mono")
        let filter: [String]
        switch to {
        case "stereo": filter = ["-ac", "2"]
        case "left": filter = ["-af", "pan=mono|c0=FL"]
        case "right": filter = ["-af", "pan=mono|c0=FR"]
        case "swap": filter = ["-af", "pan=stereo|c0=FR|c1=FL"]
        default: filter = ["-ac", "1"]
        }
        return [try await reencode(inputs[0], suffix: "-\(to)", ctx: ctx, filters: filter, copyVideo: true)]
    }
}

// MARK: Compress

struct MediaCompressTool: FileTool {
    let id = "media.compress", title = "Compress", symbol = "arrow.down.right.and.arrow.up.left"
    let category = ToolCategory.media
    var params: [ParamSpec] {[
        .choice(key: "mode", label: "Goal", options: [("percent", "Reduce by percentage"), ("target", "Target file size")], defaultValue: "percent"),
        .number(key: "percent", label: "Make it smaller by", min: 10, max: 95, step: 5, defaultValue: 50, unit: "%"),
        .number(key: "target_mb", label: "Target size", min: 0.1, max: 10000, step: 0.1, defaultValue: 10, unit: "MB"),
        .choice(key: "maxHeight", label: "Max resolution (video)", options: [("0", "Keep"), ("1080", "1080p"), ("720", "720p"), ("480", "480p")], defaultValue: "0"),
    ]}
    func accepts(_ url: URL) -> Bool { isMedia(url) }
    func run(_ inputs: [URL], params: Params, ctx: JobContext) async throws -> [URL] {
        let input = inputs[0]
        let info = MediaInfo.probe(input)
        guard info.duration > 0 else { throw FileOpsError.failed("Unknown duration") }
        let size = Double(fileSize(input))
        let targetBytes = params.string("mode", "percent") == "target"
            ? params.double("target_mb", 10) * 1_000_000
            : size * (1 - params.double("percent", 50) / 100)
        // Total kbit/s budget with 3% container overhead.
        let totalKbps = max(16, targetBytes * 8 / 1000 / info.duration * 0.97)
        let ext = Encoding.outExt(input, info: info)
        let out = ctx.outputURL(for: input, ext: ext, suffix: "-compressed")
        var args = ["-i", input.path]
        if info.hasVideo {
            let audioKbps = info.hasAudio ? min(128, max(32, totalKbps * 0.12)) : 0
            let videoKbps = max(50, totalKbps - audioKbps)
            let maxH = params.int("maxHeight", 0)
            // Pick a sensible resolution for very low bitrates.
            var h = maxH > 0 ? min(maxH, info.height) : info.height
            if videoKbps < 600 { h = min(h, 480) } else if videoKbps < 1500 { h = min(h, 720) }
            if h < info.height { args += ["-vf", "scale=-2:\(h / 2 * 2)"] }
            args += ["-map", "0:v:0", "-map", "0:a:0?"]
            args += Encoding.video(ext, info: info, videoBitrate: Int(videoKbps), audioBitrate: Int(audioKbps))
            if ext.hasPrefix("mp4") || ext == "mov" || ext == "m4v" { args += ["-maxrate", "\(Int(videoKbps * 1.3))k", "-bufsize", "\(Int(videoKbps * 2))k"] }
        } else {
            // Lossless/uncompressed audio becomes AAC (or MP3 if it was MP3) at the computed bitrate.
            let kbps = Int(min(320, max(24, totalKbps)))
            let lossy = ["mp3", "ogg", "opus", "m4a", "wma"].contains(ext)
            let outExt = lossy ? ext : "m4a"
            let o = ctx.outputURL(for: input, ext: outExt, suffix: "-compressed")
            try await FFmpeg.run(args + ["-vn"] + Encoding.audio(outExt, bitrate: kbps) + [o.path], duration: info.duration, ctx: ctx)
            return [o]
        }
        try await FFmpeg.run(args + [out.path], duration: info.duration, ctx: ctx)
        return [out]
    }
}
