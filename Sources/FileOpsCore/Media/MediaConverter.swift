import Foundation

func isVideo(_ url: URL) -> Bool { fileKind(of: url) == .video }
func isAudio(_ url: URL) -> Bool { fileKind(of: url) == .audio }
func isMedia(_ url: URL) -> Bool { isVideo(url) || isAudio(url) }

struct MediaConverter: Converter {
    let id = "media"

    func outputs(for input: URL) -> [OutputFormat] {
        guard FFmpeg.isAvailable else { return [] }
        let e = input.pathExtension.lowercased()
        let norm = e == "aif" ? "aiff" : e == "oga" ? "ogg" : e
        if isVideo(input) {
            return (["mp4", "mov", "mkv", "webm", "avi", "wmv", "gif"].filter { $0 != norm }.map { OutputFormat($0) })
                + [OutputFormat("mp3"), OutputFormat("m4a"), OutputFormat("wav")]
        }
        if isAudio(input) {
            return Encoding.audioContainers.filter { $0 != norm }.map { OutputFormat($0) }
        }
        if e == "gif" { return [OutputFormat("mp4"), OutputFormat("webm")] }   // animated GIF → video
        return []
    }

    func convert(_ input: URL, to format: OutputFormat, params: Params, ctx: JobContext) async throws -> [URL] {
        let info = MediaInfo.probe(input)
        let ext = format.ext
        let out = ctx.outputURL(for: input, ext: ext)
        var args = ["-i", input.path]
        switch ext {
        case "gif":
            let fps = params.int("fps", 12), width = params.int("width", 640)
            args += ["-filter_complex",
                     "[0:v]fps=\(fps),scale='min(\(width),iw)':-2:flags=lanczos,split[a][b];[a]palettegen=stats_mode=diff[p];[b][p]paletteuse=dither=bayer:bayer_scale=4",
                     "-loop", "0"]
        case _ where Encoding.audioContainers.contains(ext):
            args += ["-vn", "-map", "0:a:0?"] + Encoding.audio(ext, bitrate: params["bitrate"].flatMap(Int.init))
            if !info.hasAudio { throw FileOpsError.failed("\(input.lastPathComponent) has no audio track") }
        default:
            if fileKind(of: input) == .image {   // animated GIF in
                args += ["-movflags", "+faststart", "-pix_fmt", "yuv420p", "-vf", "scale=trunc(iw/2)*2:trunc(ih/2)*2"]
                args += ext == "webm" ? ["-c:v", "libvpx-vp9", "-crf", "33", "-b:v", "0"] : ["-c:v", "h264_videotoolbox", "-q:v", "65"]
            } else if Encoding.canCopy(info, to: ext) && !params.bool("reencode", false) {
                args += ["-map", "0", "-c", "copy"] + (["mp4", "mov", "m4v"].contains(ext) ? ["-movflags", "+faststart"] : [])
                args += ext == "mkv" ? [] : ["-map", "-0:s?", "-map", "-0:d?", "-map", "-0:t?"]   // drop streams the target can't hold
            } else {
                args += ["-map", "0:v:0", "-map", "0:a:0?"] + Encoding.video(ext, info: info)
            }
        }
        args += [out.path]
        try await FFmpeg.run(args, duration: info.duration, ctx: ctx)
        return [out]
    }
}
