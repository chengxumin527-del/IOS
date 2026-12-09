import XCTest
@testable import APKParsing

final class IPAParsingTests: XCTestCase {
    func testDetectsIPAAndAPKByContents() throws {
        let ipa = try ZipArchive(url: fixtures().appendingPathComponent("demo-xml.ipa"))
        XCTAssertEqual(PackageDetector.detect(entries: ipa.entries), .ipa)
        XCTAssertEqual(PackageDetector.ipaAppRoots(entries: ipa.entries), ["Payload/Demo.app"])

        let apk = try ZipArchive(url: fixtures().appendingPathComponent("sample.apk"))
        XCTAssertEqual(PackageDetector.detect(entries: apk.entries), .apk)
        XCTAssertTrue(PackageDetector.ipaAppRoots(entries: apk.entries).isEmpty)
    }

    func testXMLInfoPlist() throws {
        try checkDemo(named: "demo-xml.ipa", format: .xml)
    }

    func testBinaryInfoPlist() throws {
        try checkDemo(named: "demo-binary.ipa", format: .binary)
    }

    func testExistingAPKStillParsesThroughPackageInspector() throws {
        let inspection = try PackageInspector.inspect(url: fixtures().appendingPathComponent("sample.apk"))
        XCTAssertEqual(inspection.kind, .apk)
        XCTAssertNil(inspection.ipa)
        XCTAssertEqual(inspection.manifest?.package, "com.example.sample")
    }

    func testOldLibraryJSONWithoutKindDecodes() throws {
        struct Stored: Codable {
            var id: UUID
            var fileName: String
            var packageName: String?
            var versionName: String?
            var importedAt: Date
            var kind: PackageKind?
        }
        let json = """
        [{"id":"6F1C2B8E-3D4A-4E5B-9C6D-7E8F90A1B2C3","fileName":"old.apk","packageName":"com.old","importedAt":0}]
        """
        let items = try JSONDecoder().decode([Stored].self, from: Data(json.utf8))
        XCTAssertEqual(items.count, 1)
        XCTAssertNil(items[0].kind)
    }

    private func checkDemo(named name: String, format: PlistFormat) throws {
        let inspection = try PackageInspector.inspect(url: fixtures().appendingPathComponent(name))
        XCTAssertEqual(inspection.kind, .ipa)
        let ipa = try XCTUnwrap(inspection.ipa)
        XCTAssertNil(ipa.infoPlistError)
        XCTAssertEqual(ipa.infoPlistFormat, format)
        XCTAssertEqual(ipa.appBundlePath, "Payload/Demo.app")
        XCTAssertEqual(ipa.displayName, "演示 Demo")
        XCTAssertEqual(ipa.bundleName, "Demo")
        XCTAssertEqual(ipa.preferredName, "演示 Demo")
        XCTAssertEqual(ipa.bundleIdentifier, "com.example.demo")
        XCTAssertEqual(ipa.shortVersion, "2.3.4")
        XCTAssertEqual(ipa.buildNumber, "42")
        XCTAssertEqual(ipa.minimumOSVersion, "15.0")
        XCTAssertEqual(ipa.deviceFamilies, ["iPhone / iPod touch (1)", "iPad (2)"])
        XCTAssertEqual(ipa.privacyUsageDescriptions.map(\.key), [
            "NSCameraUsageDescription",
            "NSLocationWhenInUseUsageDescription",
            "NSMicrophoneUsageDescription"
        ])
        XCTAssertEqual(ipa.privacyUsageDescriptions.first?.text, "用于拍照 <测试> & 说明")
        XCTAssertEqual(ipa.urlSchemes, ["demo", "demo-share"])
        XCTAssertEqual(ipa.frameworks.map(\.name), ["DemoKit.framework"])
        XCTAssertEqual(ipa.appExtensions.map(\.name), ["DemoWidget.appex"])
        XCTAssertEqual(ipa.appExtensions.first?.bundleIdentifier, "com.example.demo.widget")

        let paths = flatten(inspection.fileTree)
        XCTAssertTrue(paths.contains("Payload/Demo.app/Info.plist"))
        XCTAssertTrue(paths.contains("Payload/Demo.app/Frameworks/DemoKit.framework"))
    }

    private func fixtures() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures")
    }

    private func flatten(_ nodes: [FileNode]) -> [String] {
        nodes.flatMap { node in
            [node.path] + flatten(node.children ?? [])
        }
    }
}
