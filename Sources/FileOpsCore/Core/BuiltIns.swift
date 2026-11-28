import Foundation

/// Every converter and tool that ships with FileOps. Order matters: earlier converters win and
/// their formats appear first in the wheel.
enum BuiltIns {
    static func converters() -> [Converter] {
        [
            ImageConverter(),
            MediaConverter(),
            PDFConverter(),
            DocConverter(),
            SheetConverter(),
            SubtitleConverter(),
            SlideConverter(),
            ArchiveConverter(),
        ]
    }

    static func tools() -> [FileTool] {
        [
            // Images
            ImageCompressTool(), ImageResizeTool(), ImageCropTool(), ImageAdjustTool(), ImageAnnotateTool(),
            ImageRedactTool(), ImageQRTool(), ImagesToPDFTool(), ImageCollageTool(),
            // Audio / video
            MediaCompressTool(), MediaTrimTool(), MediaSplitTool(), MediaJoinTool(), MediaSpeedTool(),
            VideoCropTool(), VideoSnapshotTool(), VideoRedactTool(), VideoMuteTool(),
            AudioNormalizeTool(), AudioBleepTool(), AudioChannelsTool(),
            // PDF
            PDFCompressTool(), PDFMergeTool(), PDFSplitTool(), PDFPagesTool(), PDFRedactTool(),
            // Archives
            ArchiveCreateTool(),
            // Metadata (all kinds)
            MetadataEditTool(), MetadataStripTool(), MetadataViewTool(),
        ]
    }
}
