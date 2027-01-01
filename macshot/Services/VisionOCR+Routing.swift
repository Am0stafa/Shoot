import CoreGraphics

/// The text of an image, and how far it can be trusted.
nonisolated struct OCRReading: Sendable {
    let lines: [OCRTextObservation]
    /// Whether the accurate model read it. The fast one stands in while that
    /// model is being prepared or doesn't answer. It misreads tokens and misses
    /// small text, so a search for something private must not take its answer
    /// for all there is.
    let isAccurate: Bool
}

// App-only entry points. VisionOCR.swift is also compiled into the OCR service,
// which must not know about the client that talks to it.
extension VisionOCR {

    /// All consumers share the same recovery path, including geometry-based tools.
    /// Pass `includeCharacterBoxes` when the caller needs `boundingBox(for:)`
    /// on substrings (PII redaction); it costs one Vision lookup per character.
    /// `emptyIsPlausible` is for one of many pieces of a picture: no text in it
    /// is then no reason to ask the fast model and to restart the service.
    /// With `waitsForAccurateModel` the answer can take minutes instead of ten
    /// seconds at most: macOS prepares the accurate model for up to a minute
    /// after an update, and a stuck service has to be replaced. Even then the
    /// fast model can have the last word, so look at `OCRReading.isAccurate`.
    nonisolated static func readText(
        in cgImage: CGImage,
        includeCharacterBoxes: Bool = false,
        emptyIsPlausible: Bool = false,
        waitsForAccurateModel: Bool = false,
        completionHandler: @escaping (Result<OCRReading, Error>) -> Void
    ) {
        OCRServiceClient.shared.recognize(cgImage: cgImage, includeCharacterBoxes: includeCharacterBoxes,
                                          emptyIsPlausible: emptyIsPlausible,
                                          waitsForAccurateModel: waitsForAccurateModel) { lines, error, route in
            if let error {
                completionHandler(.failure(error))
            } else {
                completionHandler(.success(OCRReading(lines: lines, isAccurate: route.isAccurate)))
            }
        }
    }

    /// For a caller that takes whatever text it can get within seconds.
    nonisolated static func performTextRecognition(
        cgImage: CGImage,
        completionHandler: @escaping ([OCRTextObservation], Error?) -> Void
    ) {
        readText(in: cgImage) { result in
            switch result {
            case .success(let reading): completionHandler(reading.lines, nil)
            case .failure(let error): completionHandler([], error)
            }
        }
    }

    nonisolated static func performTextAndQRCodeRecognition(
        cgImage: CGImage,
        completionHandler: @escaping (OCRScanResult) -> Void
    ) {
        performTextRecognition(cgImage: cgImage) { observations, _ in
            let pixels = CGAffineTransform(scaleX: CGFloat(cgImage.width), y: CGFloat(cgImage.height))
            let lines = observations.map {
                OCRTextLine(text: $0.text, frame: $0.boundingBox.applying(pixels))
            }
            let qrCodes = detectQRCodes(cgImage: cgImage)
            completionHandler(OCRScanResult(lines: lines, qrCodes: qrCodes))
        }
    }
}
