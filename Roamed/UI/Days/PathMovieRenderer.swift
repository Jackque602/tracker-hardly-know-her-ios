import AVFoundation
import CoreGraphics
import MapKit
import Photos
import UIKit
import RoamedCore

struct MovieError: Error, CustomStringConvertible {
    let message: String
    init(_ message: String) { self.message = message }
    var description: String { message }
    var localizedDescription: String { message }
}

/**
 Everything a frame needs, flattened to pixels before any of it leaves the main thread.

 MapKit's snapshot and its coordinate projection are not safe to carry onto another thread, and
 the frame writer has no business knowing about maps anyway. So the map is taken once, every fix
 is projected to a screen point once, and what the writer gets is an image and some arrays.
 */
struct PathFrames {
    let background: CGImage
    let size: CGSize
    /// Screen points for each leg, in the leg order ``DayPath`` reports.
    let legs: [[CGPoint]]
    /// The two ends of each gap, so the video shows the holes as well as the path.
    let gaps: [(from: CGPoint, to: CGPoint)]
}

/// Turns a day's path into a video file, and puts it in the photo library.
enum PathMovieRenderer {

    static let framesPerSecond: Int32 = 30

    /// 1080 square: it plays well in Photos, and a map is as tall as it is wide.
    static let pixelSize = CGSize(width: 1080, height: 1080)

    // MARK: - Taking the map

    /**
     Snapshots the map behind the path and projects every fix onto it.

     Runs on the main actor because `MKMapSnapshotter` insists, and hands back only plain values
     so the writing can happen anywhere else.
     */
    @MainActor
    static func prepare(day: DayPath, dark: Bool) async throws -> PathFrames {
        guard let bounds = day.bounds() else { throw MovieError("That day has no path to draw.") }

        let options = MKMapSnapshotter.Options()
        options.mapRect = framedRect(for: bounds)
        options.size = pixelSize
        options.scale = 1
        options.pointOfInterestFilter = .excludingAll
        options.traitCollection = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)

        let snapshot = try await MKMapSnapshotter(options: options).start()
        guard let background = snapshot.image.cgImage else {
            throw MovieError("The map snapshot came back empty.")
        }
        return PathFrames(
            background: background,
            size: pixelSize,
            legs: day.legs.map { leg in
                leg.points.map {
                    snapshot.point(
                        for: CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)
                    )
                }
            },
            gaps: day.gaps.map { gap in
                (
                    snapshot.point(
                        for: CLLocationCoordinate2D(
                            latitude: gap.from.latitude, longitude: gap.from.longitude
                        )
                    ),
                    snapshot.point(
                        for: CLLocationCoordinate2D(
                            latitude: gap.to.latitude, longitude: gap.to.longitude
                        )
                    )
                )
            }
        )
    }

    /// The day's box with a margin, kept square so nothing is cropped by the video's shape.
    static func framedRect(for bounds: GeoBounds) -> MKMapRect {
        let topLeft = MKMapPoint(
            CLLocationCoordinate2D(latitude: bounds.north, longitude: bounds.west)
        )
        var bottomRight = MKMapPoint(
            CLLocationCoordinate2D(latitude: bounds.south, longitude: bounds.east)
        )
        if bounds.crossesAntimeridian { bottomRight.x += MKMapSize.world.width }
        // A day spent in one place still needs a frame with something in it.
        let floor = MKMapSize.world.width / 16_384
        let side = max(bottomRight.x - topLeft.x, bottomRight.y - topLeft.y, floor) * 1.25
        let centreX = (topLeft.x + bottomRight.x) / 2
        let centreY = (topLeft.y + bottomRight.y) / 2
        return MKMapRect(
            x: centreX - side / 2, y: centreY - side / 2, width: side, height: side
        )
    }

    // MARK: - Writing the file

    /**
     Writes the animation out as H.264 and returns the file.

     Frames are drawn straight into the pixel buffers the writer hands back rather than through
     `UIImage`, because a fifteen-second video is four hundred and fifty frames and the copies
     would dominate.
     */
    static func write(
        day: DayPath,
        frames: PathFrames,
        seconds: Double,
        to url: URL
    ) throws {
        try? FileManager.default.removeItem(at: url)

        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: Int(frames.size.width),
                AVVideoHeightKey: Int(frames.size.height),
            ]
        )
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
                kCVPixelBufferWidthKey as String: Int(frames.size.width),
                kCVPixelBufferHeightKey as String: Int(frames.size.height),
            ]
        )
        guard writer.canAdd(input) else { throw MovieError("Could not start the video writer.") }
        writer.add(input)
        guard writer.startWriting() else {
            throw MovieError(writer.error.map { "\($0)" } ?? "The video writer refused to start.")
        }
        writer.startSession(atSourceTime: .zero)

        let total = max(1, Int(seconds * Double(framesPerSecond)))
        // A beat at the end so the finished path is on screen rather than gone the instant it
        // completes - the last frame is the one anybody screenshots.
        let holdFrames = Int(framesPerSecond)

        for frame in 0...(total + holdFrames) {
            while !input.isReadyForMoreMediaData {
                Thread.sleep(forTimeInterval: 0.01)
            }
            guard let pool = adaptor.pixelBufferPool else {
                throw MovieError("The video writer gave us nowhere to draw.")
            }
            var buffer: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess,
                  let pixels = buffer
            else { throw MovieError("Ran out of room for video frames.") }

            let progress = min(1.0, Double(frame) / Double(total))
            draw(day: day, frames: frames, progress: progress, into: pixels)

            let time = CMTime(value: CMTimeValue(frame), timescale: framesPerSecond)
            guard adaptor.append(pixels, withPresentationTime: time) else {
                throw MovieError(writer.error.map { "\($0)" } ?? "A frame could not be written.")
            }
        }

        input.markAsFinished()
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        if writer.status != .completed {
            throw MovieError(writer.error.map { "\($0)" } ?? "The video did not finish writing.")
        }
    }

    private static func draw(
        day: DayPath, frames: PathFrames, progress: Double, into pixels: CVPixelBuffer
    ) {
        CVPixelBufferLockBaseAddress(pixels, [])
        defer { CVPixelBufferUnlockBaseAddress(pixels, []) }

        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(pixels),
            width: CVPixelBufferGetWidth(pixels),
            height: CVPixelBufferGetHeight(pixels),
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(pixels),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue
                | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return }

        let frame = CGRect(origin: .zero, size: frames.size)
        // Core Graphics draws from the bottom left and the snapshot was taken from the top left.
        context.saveGState()
        context.translateBy(x: 0, y: frames.size.height)
        context.scaleBy(x: 1, y: -1)
        context.draw(frames.background, in: frame)
        context.restoreGState()
        context.translateBy(x: 0, y: frames.size.height)
        context.scaleBy(x: 1, y: -1)

        // The whole day, faint, so you can see where the dot is heading.
        context.setLineWidth(6)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setStrokeColor(red: 0.88, green: 0.57, blue: 0.16, alpha: 0.28)
        for leg in frames.legs where leg.count > 1 {
            context.addLines(between: leg)
            context.strokePath()
        }

        // The holes, dashed, so the video does not quietly imply a route nobody recorded.
        context.saveGState()
        context.setLineWidth(4)
        context.setLineDash(phase: 0, lengths: [14, 12])
        context.setStrokeColor(red: 0.85, green: 0.3, blue: 0.3, alpha: 0.5)
        for gap in frames.gaps {
            context.addLines(between: [gap.from, gap.to])
            context.strokePath()
        }
        context.restoreGState()

        guard let cursor = day.cursor(atPlaybackSecond: progress * day.playbackSeconds) else {
            return
        }
        let head = headPoint(frames: frames, day: day, cursor: cursor)

        context.setLineWidth(9)
        context.setStrokeColor(red: 0.88, green: 0.57, blue: 0.16, alpha: 1.0)
        for index in 0...cursor.legIndex where index < frames.legs.count {
            var points = frames.legs[index]
            if index == cursor.legIndex {
                points = Array(points.prefix(cursor.pointIndex + 1))
                if let head { points.append(head) }
            }
            guard points.count > 1 else { continue }
            context.addLines(between: points)
            context.strokePath()
        }

        if let head {
            context.setFillColor(red: 0.12, green: 0.56, blue: 1.0, alpha: 0.25)
            context.fillEllipse(in: CGRect(x: head.x - 26, y: head.y - 26, width: 52, height: 52))
            context.setFillColor(red: 0.12, green: 0.56, blue: 1.0, alpha: 1.0)
            context.fillEllipse(in: CGRect(x: head.x - 12, y: head.y - 12, width: 24, height: 24))
            context.setLineWidth(4)
            context.setStrokeColor(red: 1, green: 1, blue: 1, alpha: 1)
            context.strokeEllipse(in: CGRect(x: head.x - 12, y: head.y - 12, width: 24, height: 24))
        }
    }

    /**
     Where the moving dot is, in pixels.

     Interpolated between the two projected fixes it sits between rather than projected afresh.
     Over the few hundred metres between one fix and the next the two are the same answer, and
     this one needs no map.
     */
    private static func headPoint(
        frames: PathFrames, day: DayPath, cursor: PathCursor
    ) -> CGPoint? {
        guard cursor.legIndex < frames.legs.count else { return nil }
        let points = frames.legs[cursor.legIndex]
        guard cursor.pointIndex < points.count else { return nil }
        let leg = day.legs[cursor.legIndex]
        guard cursor.pointIndex + 1 < points.count, cursor.pointIndex + 1 < leg.points.count else {
            return points[cursor.pointIndex]
        }
        let before = leg.points[cursor.pointIndex]
        let after = leg.points[cursor.pointIndex + 1]
        let span = Double(after.timestamp - before.timestamp)
        let fraction = span > 0
            ? min(max(Double(cursor.timestamp - before.timestamp) / span, 0), 1)
            : 0
        let start = points[cursor.pointIndex]
        let end = points[cursor.pointIndex + 1]
        return CGPoint(
            x: start.x + (end.x - start.x) * fraction,
            y: start.y + (end.y - start.y) * fraction
        )
    }

    // MARK: - The photo library

    /// Asks for permission to add, and only to add: this never needs to read your photos.
    static func saveToPhotos(_ url: URL) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw MovieError(
                "Roamed has not been allowed to add to your photo library. "
                    + "Settings → Roamed → Photos will let it."
            )
        }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: url, options: nil)
        }
    }
}
