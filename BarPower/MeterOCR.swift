import SwiftUI
import UIKit
import Vision
import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO

struct OCRCandidate: Identifiable, Hashable {
    var id: String { text }
    let text: String
    let score: Float
}

enum MeterOCR {
    private static let context = CIContext(options: [.useSoftwareRenderer: false])

    static func recognize(_ image: UIImage) async -> [OCRCandidate] {
        await Task.detached(priority: .userInitiated) { () -> [OCRCandidate] in
            let normalized = normalize(image)
            guard let cg = normalized.cgImage else { return [] }
            if let exact = readSegments(cg) {
                return [OCRCandidate(text: exact, score: 2)]
            }
            var best: [String: Float] = [:]
            let roi = CGRect(x: 0.06, y: 0.19, width: 0.88, height: 0.65)
            let display = CGRect(x: 0.23, y: 0.30, width: 0.54, height: 0.40)
            let enhanced = processed(cg)
            let variants: [(CGImage, CGRect)] =
                [(cg, .init(x: 0, y: 0, width: 1, height: 1)), (cg, roi), (cg, display)]
                + enhanced.map { ($0, roi) } + enhanced.map { ($0, display) }
            for (input, region) in variants {
                if Task.isCancelled { return [] }
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.usesLanguageCorrection = false
                request.recognitionLanguages = ["en-US"]
                request.minimumTextHeight = 0.015
                request.regionOfInterest = region
                let handler = VNImageRequestHandler(cgImage: input, orientation: .up, options: [:])
                do { try handler.perform([request]) } catch { continue }
                for observation in request.results ?? [] {
                    for recognized in observation.topCandidates(3) {
                        let text = recognized.string
                        let compact = text.replacingOccurrences(of: " ", with: "")
                            .replacingOccurrences(of: "，", with: ".")
                            .replacingOccurrences(of: ",", with: ".")
                            .replacingOccurrences(of: "·", with: ".")
                        let box = observation.boundingBox
                        let centerBonus: Float = (box.midY > 0.25 && box.midY < 0.8) ? 0.08 : 0
                        let sizeBonus = Float(min(0.15, box.height * 1.7))
                        for number in numericCandidates(compact) {
                            guard let value = AmountParser.value(number), value >= 0 else { continue }
                            let decimalBonus: Float = number.contains(".") ? 0.30 : 0
                            let displayBonus: Float = region.width < 0.60 ? 0.12 : 0
                            let score = recognized.confidence + decimalBonus + centerBonus + sizeBonus + displayBonus
                            let cleaned: String
                            if number.contains(".") {
                                let segments = number.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
                                cleaned = (segments.first.flatMap { Int($0) }.map(String.init) ?? "0") + "." + (segments.count > 1 ? String(segments[1]) : "")
                            } else {
                                cleaned = Int(number).map(String.init) ?? number
                            }
                            best[cleaned] = max(best[cleaned] ?? 0, score)
                        }
                    }
                }
            }
            return best.map { OCRCandidate(text: $0.key, score: $0.value) }
                .sorted { $0.score > $1.score }.prefix(6).map { $0 }
        }.value
    }

    private static func readSegments(_ image: CGImage) -> String? {
        let w = image.width, h = image.height
        guard w > 0, h > 0, w <= 2400, h <= 2400 else { return nil }
        let flags = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: 4 * w, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: flags),
              let data = context.data else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let hundredths = withExtendedLifetime(context) {
            BPReadDisplay(data.assumingMemoryBound(to: UInt8.self), Int32(w), Int32(h))
        }
        guard hundredths >= 0 else { return nil }
        return String(format: "%d.%02d", hundredths / 100, hundredths % 100)
    }

    private static func numericCandidates(_ text: String) -> [String] {
        let pattern = #"(?<![0-9])\d{1,7}(?:\.\d{1,3})?(?![0-9])"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap {
            guard let r = Range($0.range, in: text) else { return nil }
            return String(text[r])
        }
    }

    // Saturated red displays can confuse OCR. Keep full-color recognition and add a
    // high-contrast green-channel version to emphasize pale, glowing digit strokes.
    private static func processed(_ cg: CGImage) -> [CGImage] {
        let source = CIImage(cgImage: cg)
        let green = CIVector(x: 0, y: 1, z: 0, w: 0)
        let mono = source.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": green, "inputGVector": green, "inputBVector": green
        ])
        let contrast = mono.applyingFilter("CIColorControls", parameters: [
            kCIInputSaturationKey: 0.0, kCIInputContrastKey: 2.6, kCIInputBrightnessKey: 0.08
        ])
        let inverted = contrast.applyingFilter("CIColorInvert")
        return [contrast, inverted].compactMap { context.createCGImage($0, from: $0.extent) }
    }

    private static func normalize(_ image: UIImage) -> UIImage {
        let factor = min(1, 1800 / max(image.size.width, image.size.height))
        let size = CGSize(width: image.size.width * factor, height: image.size.height * factor)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }
}

struct CameraCapture: UIViewControllerRepresentable {
    var onPhoto: (UIImage) -> Void
    var onCancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.cameraCaptureMode = .photo
        picker.allowsEditing = false
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}
    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraCapture
        init(parent: CameraCapture) { self.parent = parent }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.onCancel() }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            guard let image = info[.originalImage] as? UIImage else { parent.onCancel(); return }
            parent.onPhoto(image)
        }
    }
}
