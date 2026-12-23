import Foundation
import AVFoundation
import AppKit
import CoreVideo

final class MirrorVideoRecorder: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.twoway.mirror.recorder")
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var startTime: Date?
    private var videoWidth: Int = 0
    private var videoHeight: Int = 0
    private var isStopped = false
    public let outputURL: URL

    init(outputURL: URL) {
        self.outputURL = outputURL
    }

    func appendJPEG(_ data: Data) {
        queue.async { [weak self] in
            guard let self, !self.isStopped else { return }
            guard let image = NSImage(data: data),
                  let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                return
            }

            let w = (cgImage.width / 2) * 2
            let h = (cgImage.height / 2) * 2
            guard w >= 16, h >= 16 else { return }

            if self.writer == nil {
                guard self.setupWriter(width: w, height: h) else { return }
            }
            guard let writer = self.writer,
                  let input = self.input,
                  let adaptor = self.adaptor,
                  writer.status == .writing,
                  input.isReadyForMoreMediaData,
                  let pool = adaptor.pixelBufferPool else {
                return
            }

            var pixelBufferOut: CVPixelBuffer?
            let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pixelBufferOut)
            guard status == kCVReturnSuccess, let pixelBuffer = pixelBufferOut else { return }

            CVPixelBufferLockBaseAddress(pixelBuffer, [])
            if let baseAddr = CVPixelBufferGetBaseAddress(pixelBuffer) {
                let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
                let colorSpace = CGColorSpaceCreateDeviceRGB()
                if let ctx = CGContext(
                    data: baseAddr,
                    width: self.videoWidth,
                    height: self.videoHeight,
                    bitsPerComponent: 8,
                    bytesPerRow: bytesPerRow,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
                ) {
                    ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: self.videoWidth, height: self.videoHeight))
                }
            }
            CVPixelBufferUnlockBaseAddress(pixelBuffer, [])

            let elapsed = Date().timeIntervalSince(self.startTime ?? Date())
            let pts = CMTime(seconds: max(0.0, elapsed), preferredTimescale: 600)
            adaptor.append(pixelBuffer, withPresentationTime: pts)
        }
    }

    func finish(completion: @escaping @Sendable (URL?) -> Void) {
        queue.async { [weak self] in
            guard let self else {
                completion(nil)
                return
            }
            self.isStopped = true
            guard let writer = self.writer, let input = self.input else {
                completion(nil)
                return
            }
            input.markAsFinished()
            let url = self.outputURL
            writer.finishWriting {
                completion(writer.status == .completed ? url : nil)
            }
        }
    }

    private func setupWriter(width: Int, height: Int) -> Bool {
        try? FileManager.default.removeItem(at: outputURL)
        guard let writer = try? AVAssetWriter(outputURL: outputURL, fileType: .mp4) else {
            return false
        }
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = true
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: attrs
        )
        guard writer.canAdd(input) else { return false }
        writer.add(input)
        guard writer.startWriting() else { return false }
        writer.startSession(atSourceTime: .zero)
        self.writer = writer
        self.input = input
        self.adaptor = adaptor
        self.startTime = Date()
        self.videoWidth = width
        self.videoHeight = height
        return true
    }
}
