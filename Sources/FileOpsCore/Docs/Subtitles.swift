import Foundation

/// SRT ↔ WebVTT ↔ plain text.
struct SubtitleConverter: Converter {
    let id = "subtitles"
    struct Cue { var start: Double; var end: Double; var text: String }

    func outputs(for input: URL) -> [OutputFormat] {
        switch input.pathExtension.lowercased() {
        case "srt": return [OutputFormat("vtt"), OutputFormat("txt")]
        case "vtt": return [OutputFormat("srt"), OutputFormat("txt")]
        default: return []
        }
    }

    func convert(_ input: URL, to format: OutputFormat, params: Params, ctx: JobContext) async throws -> [URL] {
        let raw = try String(contentsOf: input, encoding: .utf8)
        let cues = Self.parse(raw)
        guard !cues.isEmpty else { throw FileOpsError.failed("No subtitle cues found") }
        let out = ctx.outputURL(for: input, ext: format.ext)
        try Self.write(cues, format: format.ext).write(to: out, atomically: true, encoding: .utf8)
        return [out]
    }

    static func parse(_ s: String) -> [Cue] {
        let text = s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\u{FEFF}", with: "")
        var cues: [Cue] = []
        for block in text.components(separatedBy: "\n\n") {
            let lines = block.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
            guard let ti = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let parts = lines[ti].components(separatedBy: "-->")
            guard parts.count == 2, let a = time(parts[0]), let b = time(parts[1].split(separator: " ").first.map(String.init) ?? parts[1]) else { continue }
            let body = lines[(ti + 1)...].joined(separator: "\n")
            cues.append(Cue(start: a, end: b, text: body))
        }
        return cues
    }

    static func time(_ s: String) -> Double? {
        Params.parseTime(s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "."))
    }

    static func stamp(_ t: Double, sep: String) -> String {
        let ms = Int((t * 1000).rounded())
        return String(format: "%02d:%02d:%02d%@%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, sep, ms % 1000)
    }

    static func write(_ cues: [Cue], format: String) -> String {
        switch format {
        case "vtt":
            return "WEBVTT\n\n" + cues.map { "\(stamp($0.start, sep: ".")) --> \(stamp($0.end, sep: "."))\n\($0.text)\n" }.joined(separator: "\n")
        case "srt":
            // Strip WebVTT-only markup like <v Speaker> or <c.class>.
            return cues.enumerated().map { i, c in
                let t = c.text.replacingOccurrences(of: #"</?(v|c|lang|ruby|rt)[^>]*>"#, with: "", options: .regularExpression)
                return "\(i + 1)\n\(stamp(c.start, sep: ",")) --> \(stamp(c.end, sep: ","))\n\(t)\n"
            }.joined(separator: "\n")
        default:
            return cues.map { $0.text.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression) }.joined(separator: "\n") + "\n"
        }
    }
}
