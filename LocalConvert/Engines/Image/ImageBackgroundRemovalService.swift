import Foundation
import CoreGraphics

// MARK: - Image Background Removal Service (Compatibility & Sync Bridge to VisionBackgroundRemovalEngine)

enum ImageBackgroundRemovalService {

    /// Synchronous Vision segmentation + compositing entry point used inside ImageProcessingService pipelines.
    static func removeBackground(
        cgImage: CGImage,
        config: ImageBackgroundRemovalConfig
    ) throws -> CGImage {
        guard config.enabled else { return cgImage }
        let rawMask = try computeRawMaskCGImage(cgImage: cgImage)
        return try compositeWithMask(cgImage: cgImage, rawMaskCGImage: rawMask, config: config)
    }

    static func computeRawMaskCGImage(cgImage: CGImage) throws -> CGImage {
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else {
            throw ConversionError.invalidInput(String(localized: "Cannot remove background from a zero-sized image."))
        }

        final class Box: @unchecked Sendable {
            var result: Result<CGImage, Error>?
        }
        let box = Box()
        let semaphore = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            do {
                let mask = try await VisionBackgroundRemovalEngine.computeSubjectMask(cgImage: cgImage)
                box.result = .success(mask)
            } catch {
                box.result = .failure(error)
            }
            semaphore.signal()
        }
        semaphore.wait()

        switch box.result {
        case .success(let mask):
            return mask
        case .failure(let error):
            throw error
        case .none:
            throw ConversionError.engineExecutionFailed(
                String(localized: "Failed to rasterize foreground segmentation mask."),
                underlyingError: nil
            )
        }
    }

    static func compositeWithMask(
        cgImage: CGImage,
        rawMaskCGImage: CGImage,
        config: ImageBackgroundRemovalConfig
    ) throws -> CGImage {
        try VisionBackgroundRemovalEngine.composite(
            cgImage: cgImage,
            rawMaskCGImage: rawMaskCGImage,
            config: config
        ).cgImage
    }
}
