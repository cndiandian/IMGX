import Testing
import Foundation
@testable import IMGX

@Test func fixedWidthPresetsPreserveRatioAndIgnoreCustomDimensions() throws {
    for preset in [SizePreset.width128, .width256, .width512, .width1024] {
        var settings = ConversionSettings()
        settings.size = preset
        settings.width = "invalid"
        settings.height = "invalid"
        let expected = try #require(Int(preset.rawValue))
        for source in [(2048, 1024), (100, 200), (4000, 3000), (1, 1)] {
            let (width, height) = try settings.outputSize(width: source.0, height: source.1)
            #expect(width == expected)
            #expect(height == max(1, Int((Double(source.1) * Double(expected) / Double(source.0)).rounded())))
        }
        #expect(throws: CodecError.imageTooLarge) { try settings.outputSize(width: 1, height: 16383) }
    }
}

@MainActor @Test func fixedWidthPreviewAndExportUseTheSameDimensions() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("source.png")
    var settings = ConversionSettings()
    settings.format = .png
    try ImageCodec.encode(image: fixture(), settings: settings).write(to: file)
    let model = AppModel()
    await model.add([file])
    model.settings.format = .png
    for preset in [SizePreset.width128, .width256, .width512, .width1024] {
        model.settings.size = preset
        try await waitForPreview(model)
        let preview = try #require(model.preview)
        let width = try #require(Int(preset.rawValue))
        #expect(preview.decoded.width == width && preview.decoded.height == width / 2)
        let output = directory.appendingPathComponent(preset.rawValue, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        await model.export(to: output)
        #expect(try Data(contentsOf: output.appendingPathComponent("source.png")) == preview.data)
    }
}
