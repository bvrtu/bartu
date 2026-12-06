import AppKit
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// File conversions offered on the shelf — only those the running macOS
/// can actually perform (ImageIO's writable types are queried at runtime).
/// Results go to the shelf's own cache folder; originals are never touched.
enum ShelfConversion: String, CaseIterable, Identifiable, Sendable {
    case png, jpeg, heic, imagesToPDF, pdfToPNG

    var id: String { rawValue }

    var title: String {
        switch self {
        case .png: "Convert to PNG"
        case .jpeg: "Convert to JPEG"
        case .heic: "Convert to HEIC"
        case .imagesToPDF: "Combine into PDF"
        case .pdfToPNG: "PDF pages to PNG"
        }
    }

    var outputType: UTType {
        switch self {
        case .png, .pdfToPNG: .png
        case .jpeg: .jpeg
        case .heic: .heic
        case .imagesToPDF: .pdf
        }
    }
}

enum ShelfConverter {
    /// Image types ImageIO can write on this macOS build.
    static var writableImageTypes: Set<String> {
        Set((CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? [])
    }

    static func type(of url: URL) -> UTType? {
        (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType ?? UTType(filenameExtension: url.pathExtension)
    }

    /// Conversions that apply to *all* of `urls` and are supported here.
    static func available(for urls: [URL], writable: Set<String> = writableImageTypes) -> [ShelfConversion] {
        guard !urls.isEmpty else { return [] }
        let types = urls.map { type(of: $0) }
        let allImages = types.allSatisfy { $0?.conforms(to: .image) == true && $0?.conforms(to: .pdf) == false }
        let allPDFs = types.allSatisfy { $0?.conforms(to: .pdf) == true }
        var result: [ShelfConversion] = []
        if allImages {
            for conversion in [ShelfConversion.png, .jpeg, .heic]
            where writable.contains(conversion.outputType.identifier)
                && !types.allSatisfy({ $0 == conversion.outputType }) {
                result.append(conversion)
            }
            result.append(.imagesToPDF)
        }
        if allPDFs, writable.contains(UTType.png.identifier) { result.append(.pdfToPNG) }
        return result
    }

    /// Runs off the main thread; returns the created files.
    static func convert(_ urls: [URL], with conversion: ShelfConversion, into directory: URL) throws -> [URL] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        switch conversion {
        case .png, .jpeg, .heic:
            return try urls.map { try convertImage($0, to: conversion.outputType, into: directory) }
        case .imagesToPDF:
            let document = PDFDocument()
            for url in urls {
                guard let image = NSImage(contentsOf: url), let page = PDFPage(image: image) else { throw ConversionError.unreadable(url.lastPathComponent) }
                document.insert(page, at: document.pageCount)
            }
            let output = uniqueURL(in: directory, name: urls.count == 1 ? urls[0].deletingPathExtension().lastPathComponent : "Combined", ext: "pdf")
            guard document.write(to: output) else { throw ConversionError.writeFailed }
            return [output]
        case .pdfToPNG:
            return try urls.flatMap { try renderPDF($0, into: directory) }
        }
    }

    enum ConversionError: LocalizedError {
        case unreadable(String), writeFailed
        var errorDescription: String? {
            switch self {
            case .unreadable(let name): "Couldn't read \(name)"
            case .writeFailed: "Couldn't write the converted file"
            }
        }
    }

    private static func convertImage(_ url: URL, to type: UTType, into directory: URL) throws -> URL {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw ConversionError.unreadable(url.lastPathComponent) }
        let output = uniqueURL(in: directory, name: url.deletingPathExtension().lastPathComponent, ext: type.preferredFilenameExtension ?? "img")
        guard let destination = CGImageDestinationCreateWithURL(output as CFURL, type.identifier as CFString, 1, nil) else { throw ConversionError.writeFailed }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        var options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.9]
        if let orientation = properties[kCGImagePropertyOrientation] { options[kCGImagePropertyOrientation] = orientation }
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw ConversionError.writeFailed }
        return output
    }

    private static func renderPDF(_ url: URL, into directory: URL) throws -> [URL] {
        guard let document = PDFDocument(url: url) else { throw ConversionError.unreadable(url.lastPathComponent) }
        let base = url.deletingPathExtension().lastPathComponent
        return try (0..<min(document.pageCount, 50)).compactMap { index in
            guard let page = document.page(at: index) else { return nil }
            let bounds = page.bounds(for: .mediaBox)
            let scale: CGFloat = 2
            let image = page.thumbnail(of: CGSize(width: bounds.width * scale, height: bounds.height * scale), for: .mediaBox)
            guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                  let png = rep.representation(using: .png, properties: [:]) else { throw ConversionError.writeFailed }
            let output = uniqueURL(in: directory, name: document.pageCount == 1 ? base : "\(base) – \(index + 1)", ext: "png")
            try png.write(to: output)
            return output
        }
    }

    static func uniqueURL(in directory: URL, name: String, ext: String) -> URL {
        var candidate = directory.appendingPathComponent(name).appendingPathExtension(ext)
        var counter = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(name) \(counter)").appendingPathExtension(ext)
            counter += 1
        }
        return candidate
    }
}
