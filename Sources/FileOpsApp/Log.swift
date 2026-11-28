import os
import Foundation

/// Unified-log channel for diagnosing the drag → wheel → drop flow.
/// View with: log stream --level info --predicate 'subsystem == "local.fileops.FileOps"'
/// Only file extensions and counts are logged, never names or paths.
let flowLog = Logger(subsystem: "local.fileops.FileOps", category: "flow")

func describe(_ urls: [URL]) -> String {
    urls.isEmpty ? "0 files" : "\(urls.count) file(s): " + urls.map { $0.pathExtension.isEmpty ? "(folder)" : $0.pathExtension.lowercased() }.joined(separator: ",")
}
