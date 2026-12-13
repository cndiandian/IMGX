import AppKit
import Foundation

/// 本机 SVG 静态栅格化，独立位图上下文确保像素尺寸不随 Retina 倍率变化。
enum SVGRenderer {
    static func render(_ data: Data, maximumDimension: Int? = nil, outputSize: CGSize? = nil) throws -> CGImage {
        guard data.count <= 16 * 1024 * 1024, let text = String(data: data, encoding: .utf8) else { throw SVGError.unsupported }
        // SVG 图标常带标准 PUBLIC/SYSTEM 文档类型声明。移除声明后交给两个解析器，
        // 避免把它误判为外部图片，也确保原生渲染器没有机会加载远程 DTD。
        // 只接受不含内部子集的普通声明；实体声明仍不支持。
        let declaration = #"<!DOCTYPE\s+svg(?:\s+(?:PUBLIC\s+(?:"[^"]*"|'[^']*')\s+(?:"[^"]*"|'[^']*')|SYSTEM\s+(?:"[^"]*"|'[^']*')))?\s*>"#
        let sanitized = text.replacingOccurrences(of: declaration, with: "", options: .regularExpression)
        guard !sanitized.localizedCaseInsensitiveContains("<!DOCTYPE"),
              !sanitized.localizedCaseInsensitiveContains("<!ENTITY") else { throw SVGError.unsupported }
        let renderData = Data(sanitized.utf8)
        let metadata = SVGMetadata()
        let parser = XMLParser(data: renderData)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = metadata
        guard parser.parse(), metadata.isSVG, !metadata.unsupported else { throw SVGError.unsupported }
        let size = try metadata.size()
        var width = outputSize?.width ?? size.width, height = outputSize?.height ?? size.height
        guard width.isFinite, height.isFinite, width > 0, height > 0,
              width <= Double(ImageSizing.maximumDimension), height <= Double(ImageSizing.maximumDimension),
              width * height <= Double(ImageSizing.maximumPixelCount) else { throw CodecError.imageTooLarge }
        if let maximumDimension {
            let scale = min(1, Double(maximumDimension) / max(width, height))
            width *= scale; height *= scale
        }
        let w = Int(width.rounded(.up)), h = Int(height.rounded(.up))
        guard w > 0, h > 0, w <= ImageSizing.maximumPixelCount / h,
              let image = NSImage(data: renderData), !image.representations.isEmpty,
              let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: ImageCodec.colorSpace,
                                      bitmapInfo: ImageCodec.bitmapInfo) else { throw CodecError.decode }
        image.size = NSSize(width: size.width, height: size.height)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        image.draw(in: NSRect(x: 0, y: 0, width: w, height: h),
                   from: NSRect(origin: .zero, size: image.size), operation: .copy, fraction: 1,
                   respectFlipped: false, hints: [.interpolation: NSImageInterpolation.high])
        guard let raster = context.makeImage() else { throw CodecError.decode }
        return raster
    }
}

private final class SVGMetadata: NSObject, XMLParserDelegate {
    var isSVG = false
    var unsupported = false
    private var rootSeen = false
    private var attributes: [String: String] = [:]
    private var styleDepth = 0
    private var css = ""

    func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        if !rootSeen {
            rootSeen = true
            isSVG = element == "svg" && (namespaceURI == nil || namespaceURI == "" || namespaceURI == "http://www.w3.org/2000/svg")
            self.attributes = attributes
        }
        let name = element.lowercased()
        // 原生渲染不需要脚本或外部资源；拒绝这些内容，绝不启动 WebView 或网络加载。
        if ["script", "foreignobject", "image", "feimage", "animate", "animatetransform", "animatemotion", "set"].contains(name) { unsupported = true }
        if name == "style" { styleDepth += 1 }
        for (key, value) in attributes {
            let key = key.lowercased().split(separator: ":").last.map(String.init) ?? key.lowercased()
            if key.hasPrefix("on") || (key == "href" && !value.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("#")) { unsupported = true }
            if !Self.localReferencesOnly(value) { unsupported = true }
        }
        if unsupported { parser.abortParsing() }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { if styleDepth > 0 { css += string } }
    func parser(_ parser: XMLParser, foundCDATA data: Data) {
        if styleDepth > 0 { css += String(data: data, encoding: .utf8) ?? "@import" }
    }
    func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
        if element.lowercased() == "style" {
            styleDepth -= 1
            if !Self.localReferencesOnly(css) { unsupported = true; parser.abortParsing() }
        }
    }
    func parser(_ parser: XMLParser, foundProcessingInstructionWithTarget target: String, data: String?) {
        unsupported = true; parser.abortParsing()
    }

    private static func localReferencesOnly(_ value: String) -> Bool {
        let value = value.lowercased()
        guard !value.contains("@import"), !value.contains("\\"), !value.contains("/*") else { return false }
        let pattern = #"url\s*\(\s*['\"]?\s*#[^)'\"]+['\"]?\s*\)"#
        let localRemoved = value.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        return !localRemoved.contains("url(") && localRemoved.range(of: #"url\s*\("#, options: .regularExpression) == nil
    }

    func size() throws -> CGSize {
        var box: [Double] = []
        if let value = attributes["viewBox"] {
            box = value.split(whereSeparator: { $0.isWhitespace || $0 == "," }).compactMap { Double($0) }
            guard box.count == 4, box.allSatisfy(\.isFinite), box[2] > 0, box[3] > 0 else { throw CodecError.invalidDimensions }
        }
        let width = try Self.length(attributes["width"])
        let height = try Self.length(attributes["height"])
        let ratio = box.isEmpty ? nil : box[2] / box[3]
        let w = width ?? (height.flatMap { h in ratio.map { h * $0 } }) ?? (box.isEmpty ? 300 : box[2])
        let h = height ?? (width.flatMap { w in ratio.map { w / $0 } }) ?? (box.isEmpty ? 150 : box[3])
        return CGSize(width: w, height: h)
    }

    private static func length(_ value: String?) throws -> Double? {
        guard let input = value else { return nil }
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value.hasSuffix("%") { return nil }
        let units: [(String, Double)] = [("px", 1), ("pt", 96 / 72), ("pc", 16), ("in", 96), ("cm", 96 / 2.54), ("mm", 96 / 25.4)]
        let unit = units.first { value.hasSuffix($0.0) }
        let number = unit.map { String(value.dropLast($0.0.count)) } ?? value
        guard let length = Double(number), length.isFinite, length > 0 else { throw CodecError.invalidDimensions }
        return length * (unit?.1 ?? 1)
    }
}

enum SVGError: LocalizedError {
    case unsupported
    var errorDescription: String? { L10n.text(.svgUnsupported) }
}
