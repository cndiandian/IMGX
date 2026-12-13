import Testing
import Foundation
import CoreGraphics
@testable import IMGX

let svgFixture = """
<svg xmlns="http://www.w3.org/2000/svg" width="120" height="80" viewBox="0 0 120 80">
 <defs><linearGradient id="g"><stop stop-color="#ff0000"/><stop offset="1" stop-color="#0000ff"/></linearGradient></defs>
 <path d="M0 0H60V80H0Z" fill="url(#g)"/>
</svg>
"""

@Test func svgRendersExactPixelsTransparencyAndViewBox() throws {
    let image = try SVGRenderer.render(Data(svgFixture.utf8))
    #expect(image.width == 120 && image.height == 80)
    #expect(try rgba(image, x: 90, y: 40)[3] == 0)
    #expect(try rgba(image, x: 10, y: 40)[0] > 180)
    #expect(try rgba(image, x: 50, y: 40)[2] > 180)
    let thumbnail = try SVGRenderer.render(Data(svgFixture.utf8), maximumDimension: 96)
    #expect(thumbnail.width == 96 && thumbnail.height == 64)
    #expect(try rgba(thumbnail, x: 70, y: 32)[3] == 0)
    #expect(try rgba(thumbnail, x: 40, y: 32)[2] > 180)
    for attributes in ["viewBox=\"0 0 120 80\"", "width=\"120\" viewBox=\"0 0 120 80\"", "width=\"100%\" height=\"100%\" viewBox=\"0 0 120 80\""] {
        let svg = "<svg xmlns=\"http://www.w3.org/2000/svg\" \(attributes)><rect width=\"60\" height=\"80\" fill=\"red\"/></svg>"
        let result = try SVGRenderer.render(Data(svg.utf8))
        #expect(result.width == 120 && result.height == 80)
    }
    let inches = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"1in\" height=\"0.5in\"><rect width=\"48\" height=\"48\" fill=\"red\"/></svg>"
    let result = try SVGRenderer.render(Data(inches.utf8))
    #expect(result.width == 96 && result.height == 48)
}

@Test func svgRejectsInvalidSizesAndNonlocalContent() throws {
    for dimensions in ["width=\"0\"", "width=\"-2\"", "width=\"NaN\"", "viewBox=\"0 0 0 80\"", "width=\"1000000\" height=\"1000000\""] {
        let svg = "<svg xmlns=\"http://www.w3.org/2000/svg\" \(dimensions)/>"
        #expect(throws: (any Error).self) { try SVGRenderer.render(Data(svg.utf8)) }
    }
    for content in ["<script>alert(1)</script>", "<image href=\"file:///tmp/image.png\"/>", "<use href=\"https://example.com/icon.svg#x\"/>", "<style>@import 'https://example.com/a.css';</style>", "<rect fill=\"url(https://example.com/a.svg)\"/>", "<foreignObject/>"] {
        let svg = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"120\" height=\"80\">\(content)</svg>"
        #expect(throws: SVGError.unsupported) { try SVGRenderer.render(Data(svg.utf8)) }
    }
    for text in ["broken", "<svg>", "<!DOCTYPE svg [<!ENTITY x SYSTEM 'file:///etc/passwd'>]><svg>&x;</svg>"] {
        #expect(throws: SVGError.unsupported) { try SVGRenderer.render(Data(text.utf8)) }
    }
}

@MainActor @Test func svgFolderImportPreviewAndExportsPreserveSource() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let folder = root.appendingPathComponent("Icons/Arrows", isDirectory: true)
    let output = root.appendingPathComponent("Output", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = folder.appendingPathComponent("Icon.SVG")
    let original = Data(svgFixture.utf8)
    try original.write(to: file)
    let model = AppModel()
    await model.add([root.appendingPathComponent("Icons")])
    #expect(model.items.count == 1)
    for format in OutputFormat.allCases {
        model.settings.format = format
        model.settings.size = .half
        try await waitForPreview(model)
        let preview = try #require(model.preview)
        #expect(preview.original.width == 120 && preview.decoded.width == 60 && preview.decoded.height == 40)
        await model.export(to: output)
        let target = output.appendingPathComponent("Icons/Arrows/Icon.\(format.fileExtension)")
        #expect(try Data(contentsOf: target) == preview.data)
    }
    model.settings.format = .png
    model.settings.size = .custom
    model.settings.width = "240"
    model.settings.height = "160"
    try await waitForPreview(model)
    let enlarged = try #require(model.preview)
    #expect(enlarged.decoded.width == 240 && enlarged.decoded.height == 160)
    #expect(try rgba(enlarged.decoded, x: 180, y: 80)[3] == 0)
    #expect(try rgba(enlarged.decoded, x: 100, y: 80)[2] > 180)
    #expect(try Data(contentsOf: file) == original)
    #expect(Thumbnail.load(url: file)?.width == 96)
}


@Test func svgAcceptsOrdinaryDoctypeWithoutLoadingDTD() throws {
    let reference = try SVGRenderer.render(Data(svgFixture.utf8))
    for declaration in [
        #"<!DOCTYPE svg PUBLIC "-//W3C//DTD SVG 1.1//EN" "http://www.w3.org/Graphics/SVG/1.1/DTD/svg11.dtd">"#,
        #"<!DOCTYPE svg SYSTEM "file:///nonexistent/imgx-svg.dtd">"#,
        "<!DOCTYPE svg>",
        "<!DOCTYPE svg PUBLIC '-//W3C//DTD SVG 1.1//EN'\n 'https://example.invalid/not-loaded.dtd'>"
    ] {
        let data = Data((#"<?xml version="1.0" standalone="no"?>"# + declaration + svgFixture).utf8)
        let rendered = try SVGRenderer.render(data)
        #expect(rendered.width == reference.width && rendered.height == reference.height)
        #expect(try rgba(rendered, x: 10, y: 40) == rgba(reference, x: 10, y: 40))
        #expect(try rgba(rendered, x: 90, y: 40)[3] == 0)
    }
    for declaration in [
        #"<!DOCTYPE svg [<!ENTITY x "text">]>"#,
        #"<!DOCTYPE svg SYSTEM "https://example.invalid/a.dtd" [<!ENTITY x SYSTEM "file:///etc/passwd">]>"#
    ] {
        #expect(throws: SVGError.unsupported) { try SVGRenderer.render(Data((declaration + svgFixture).utf8)) }
    }
}
