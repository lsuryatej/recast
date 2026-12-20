import AppKit
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// Still images through ImageIO (Apple's native codec framework). WebP and AVIF go through
/// ffmpeg because ImageIO can read them but not write them.
enum ImageConverter {

    // MARK: Convert

    static func convert(input: URL, target: TargetFormat, output: URL, options: ConvertOptions) async throws {
        switch target {
        case .jpg, .png, .heic, .tiff:
            let (image, props) = try load(input, maxDimension: options.maxImageDimension)
            let quality = target == .png || target == .tiff ? nil : options.quality.jpegQuality
            let prepared = target == .jpg ? flattened(image) : image
            try write(prepared, to: output, type: utType(for: target),
                      properties: outputProperties(from: props, quality: quality, stripLocation: options.stripLocation))

        case .webp, .avif:
            try await convertViaFFmpeg(input: input, target: target, output: output, options: options)

        case .pdf:
            try makePDF(from: [input], to: output, options: options)

        default:
            throw RecastError.failed("Images can't become \(target.displayName).")
        }
    }

    private static func convertViaFFmpeg(input: URL, target: TargetFormat, output: URL, options: ConvertOptions) async throws {
        let ff = FFmpeg.shared
        guard ff.isAvailable else { throw RecastError.ffmpegMissing }

        // Decode with ImageIO first: it handles HEIC, RAW and EXIF rotation, which ffmpeg doesn't.
        // The intermediate PNG carries no metadata, so location is always dropped here.
        let (image, _) = try load(input, maxDimension: options.maxImageDimension)
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("recast-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: temp) }
        try write(image, to: temp, type: .png, properties: [:])

        var args = ["-i", temp.path]
        if target == .webp {
            args += ["-c:v", "libwebp", "-quality", "\(options.quality.webpQuality)", "-frames:v", "1"]
        } else if ff.hasEncoder("libaom-av1") {
            args += ["-c:v", "libaom-av1", "-still-picture", "1", "-crf", "\(options.quality.avifCRF)",
                     "-cpu-used", "6", "-pix_fmt", "yuv420p", "-frames:v", "1"]
        } else {
            // SVT-AV1 needs even dimensions.
            args += ["-vf", "scale=trunc(iw/2)*2:trunc(ih/2)*2", "-c:v", "libsvtav1",
                     "-crf", "\(options.quality.avifCRF)", "-pix_fmt", "yuv420p", "-frames:v", "1"]
        }
        args.append(output.path)
        try await ff.run(args, duration: nil, progress: { _ in })
    }

    // MARK: Shrink

    /// Finds the highest JPEG quality that fits, downscaling only if even low quality is too big.
    static func shrink(input: URL, output: URL, target: ShrinkTarget, options: ConvertOptions) throws {
        if isAnimated(input) {
            throw RecastError.skipped("Animated images can't be shrunk yet.")
        }
        var maxDimension = options.maxImageDimension
        let floorQuality = 0.35

        for _ in 0..<5 {
            let (raw, props) = try load(input, maxDimension: maxDimension)
            let image = flattened(raw)
            let base = outputProperties(from: props, quality: nil, stripLocation: options.stripLocation)

            func encoded(_ q: Double) throws -> Data {
                var p = base
                p[kCGImageDestinationLossyCompressionQuality] = q
                return try encode(image, type: .jpeg, properties: p)
            }

            let top = try encoded(0.92)
            if top.count <= target.bytes { try top.write(to: output); return }

            let bottom = try encoded(floorQuality)
            if bottom.count <= target.bytes {
                var lo = floorQuality, hi = 0.92, best = bottom
                for _ in 0..<6 {
                    let mid = (lo + hi) / 2
                    let data = try encoded(mid)
                    if data.count <= target.bytes { best = data; lo = mid } else { hi = mid }
                }
                try best.write(to: output)
                return
            }

            // Too big even at the quality floor: scale pixel count by the size ratio and retry.
            let ratio = (Double(target.bytes) / Double(bottom.count)).squareRoot() * 0.9
            maxDimension = max(320, Int(Double(max(image.width, image.height)) * ratio))
        }
        throw RecastError.failed("Couldn't get the image under \(target.rawValue) MB.")
    }

    // MARK: PDF

    /// One page per image, each fitted onto an A4 page in the image's orientation.
    static func makePDF(from inputs: [URL], to output: URL, options: ConvertOptions,
                        progress: (@Sendable (Double) -> Void)? = nil) throws {
        let doc = PDFDocument()
        for (index, url) in inputs.enumerated() {
            try Task.checkCancellation()
            let (cg, _) = try load(url, maxDimension: options.maxImageDimension)
            let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            let box = cg.width > cg.height ? NSRect(x: 0, y: 0, width: 842, height: 595)
                                           : NSRect(x: 0, y: 0, width: 595, height: 842)
            let pageOptions: [PDFPage.ImageInitializationOption: Any] = [
                .mediaBox: NSValue(rect: box),
                .compressionQuality: options.quality.jpegQuality,
                .upscaleIfSmaller: true
            ]
            // Bind through an explicit Optional so this compiles whether or not the SDK marks the init failable.
            let maybePage: PDFPage? = PDFPage(image: image, options: pageOptions)
            guard let page = maybePage else {
                throw RecastError.failed("Couldn't add \(url.lastPathComponent) to the PDF.")
            }
            doc.insert(page, at: doc.pageCount)
            progress?(Double(index + 1) / Double(inputs.count))
        }
        guard doc.write(to: output) else { throw RecastError.failed("Couldn't write the PDF.") }
    }

    /// Renders each PDF page to an image. Multi-page PDFs go into a folder.
    static func rasterizePDF(input: URL, target: TargetFormat, outputDirectory: URL, baseName: String,
                             options: ConvertOptions, progress: @escaping @Sendable (Double) -> Void) throws -> [URL] {
        guard let doc = PDFDocument(url: input), doc.pageCount > 0 else {
            throw RecastError.failed("Couldn't open the PDF.")
        }
        guard target == .png || target == .jpg else {
            throw RecastError.failed("PDFs can only become PNG or JPG.")
        }
        let fm = FileManager.default
        let multi = doc.pageCount > 1
        let folder = multi ? OutputNamer.uniqueURL(in: outputDirectory, base: "\(baseName) pages", ext: nil) : outputDirectory
        if multi { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }

        var outputs: [URL] = []
        do {
            for i in 0..<doc.pageCount {
                try Task.checkCancellation()
                guard let page = doc.page(at: i) else { continue }
                let bounds = page.bounds(for: .mediaBox)
                let rotated = page.rotation % 180 != 0
                let scale = options.quality.pdfRenderScale
                let size = NSSize(width: (rotated ? bounds.height : bounds.width) * scale,
                                  height: (rotated ? bounds.width : bounds.height) * scale)
                let thumb = page.thumbnail(of: size, for: .mediaBox)
                guard let cg = thumb.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                    throw RecastError.failed("Couldn't render page \(i + 1).")
                }
                let name = multi ? String(format: "page-%03d", i + 1) : baseName
                let url = multi
                    ? folder.appendingPathComponent("\(name).\(target.fileExtension)")
                    : OutputNamer.uniqueURL(in: folder, base: name, ext: target.fileExtension)
                let image = target == .jpg ? flattened(cg) : cg
                let props: [CFString: Any] = target == .jpg
                    ? [kCGImageDestinationLossyCompressionQuality: options.quality.jpegQuality] : [:]
                try write(image, to: url, type: utType(for: target), properties: props)
                outputs.append(url)
                progress(Double(i + 1) / Double(doc.pageCount))
            }
        } catch {
            if multi { try? fm.removeItem(at: folder) } else { outputs.forEach { try? fm.removeItem(at: $0) } }
            throw error
        }
        return multi ? [folder] : outputs
    }

    // MARK: ImageIO helpers

    /// Decodes with EXIF orientation applied, optionally capped to `maxDimension` on the long side.
    static func load(_ url: URL, maxDimension: Int?) throws -> (CGImage, [CFString: Any]) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetCount(source) > 0 else {
            throw RecastError.failed("Couldn't read \(url.lastPathComponent).")
        }
        let props = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]) ?? [:]
        let width = props[kCGImagePropertyPixelWidth] as? Int ?? 0
        let height = props[kCGImagePropertyPixelHeight] as? Int ?? 0
        let longSide = max(width, height)
        var limit = longSide > 0 ? longSide : 16_384
        if let maxDimension, maxDimension > 0 { limit = min(limit, maxDimension) }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: limit,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw RecastError.failed("Couldn't decode \(url.lastPathComponent).")
        }
        return (image, props)
    }

    static func isAnimated(_ url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return false }
        return CGImageSourceGetCount(source) > 1
    }

    /// Keeps the metadata worth keeping (EXIF, TIFF, IPTC, DPI), drops format-specific blocks,
    /// resets orientation (pixels are already upright) and removes GPS when asked.
    static func outputProperties(from props: [CFString: Any], quality: Double?, stripLocation: Bool) -> [CFString: Any] {
        var out: [CFString: Any] = [:]
        let keep: [CFString] = [kCGImagePropertyExifDictionary, kCGImagePropertyExifAuxDictionary,
                                kCGImagePropertyTIFFDictionary, kCGImagePropertyIPTCDictionary,
                                kCGImagePropertyDPIWidth, kCGImagePropertyDPIHeight]
        for key in keep { if let value = props[key] { out[key] = value } }
        if !stripLocation, let gps = props[kCGImagePropertyGPSDictionary] { out[kCGImagePropertyGPSDictionary] = gps }

        out[kCGImagePropertyOrientation] = 1
        if var tiff = out[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            out[kCGImagePropertyTIFFDictionary] = tiff
        }
        if var exif = out[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            exif.removeValue(forKey: kCGImagePropertyExifPixelXDimension)
            exif.removeValue(forKey: kCGImagePropertyExifPixelYDimension)
            out[kCGImagePropertyExifDictionary] = exif
        }
        if let quality { out[kCGImageDestinationLossyCompressionQuality] = quality }
        return out
    }

    static func write(_ image: CGImage, to url: URL, type: UTType, properties: [CFString: Any]) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
            throw RecastError.failed("This Mac can't write \(type.preferredFilenameExtension?.uppercased() ?? "that format").")
        }
        CGImageDestinationAddImage(dest, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw RecastError.failed("Couldn't write \(url.lastPathComponent).")
        }
    }

    static func encode(_ image: CGImage, type: UTType, properties: [CFString: Any]) throws -> Data {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, type.identifier as CFString, 1, nil) else {
            throw RecastError.failed("Couldn't create an encoder.")
        }
        CGImageDestinationAddImage(dest, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw RecastError.failed("Couldn't encode the image.") }
        return data as Data
    }

    /// JPEG has no alpha: composite transparent images onto white instead of black.
    static func flattened(_ image: CGImage) -> CGImage {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return image
        default: break
        }
        let space = (image.colorSpace?.model == .rgb ? image.colorSpace : nil) ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return image }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(rect)
        ctx.draw(image, in: rect)
        return ctx.makeImage() ?? image
    }

    static func utType(for target: TargetFormat) -> UTType {
        switch target {
        case .jpg: return .jpeg
        case .png: return .png
        case .heic: return .heic
        case .tiff: return .tiff
        case .webp: return .webP
        case .gif: return .gif
        default: return .png
        }
    }
}
