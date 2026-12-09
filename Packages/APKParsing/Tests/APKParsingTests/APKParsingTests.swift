import XCTest
@testable import APKParsing

final class APKParsingTests: XCTestCase {
    func testCRC32KnownVector() {
        let bytes = Array("123456789".utf8)
        XCTAssertEqual(CRC32.checksum(bytes), 0xCBF43926)
    }

    func testDeflateMatchesZlib() throws {
        let directory = fixtures().appendingPathComponent("deflate")
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        let compressedFiles = files.filter { $0.pathExtension == "deflate" }
        XCTAssertGreaterThanOrEqual(compressedFiles.count, 5)
        for url in compressedFiles {
            let rawURL = url.deletingPathExtension().appendingPathExtension("bin")
            let actual = try Inflate.decompress(Data(contentsOf: url))
            let expected = try Data(contentsOf: rawURL)
            XCTAssertEqual(actual, expected, url.lastPathComponent)
        }
    }

    func testEncryptedEntryIsRefused() throws {
        let archive = try ZipArchive(url: fixtures().appendingPathComponent("encrypted.zip"))
        XCTAssertThrowsError(try archive.extract(path: "secret.txt")) { error in
            guard let apkError = error as? APKError else {
                return XCTFail("unexpected error \(error)")
            }
            if case .encrypted = apkError {
                XCTAssertFalse(apkError.description.contains("TOP-SECRET"))
            } else {
                XCTFail("expected encrypted error, got \(apkError)")
            }
        }
    }

    func testRealAndroguardAPK() throws {
        let inspection = try APKInspector.inspect(url: fixtures().appendingPathComponent("TestActivity.apk"))
        let manifest = try XCTUnwrap(inspection.manifest)
        XCTAssertEqual(manifest.package, "tests.androguard")
        XCTAssertEqual(manifest.versionName, "1.0")
        XCTAssertEqual(manifest.versionCode, "1")
        XCTAssertEqual(manifest.minSdk, "9")
        XCTAssertEqual(manifest.targetSdk, "16")
        XCTAssertEqual(manifest.debuggable, true)
        XCTAssertEqual(manifest.allowBackup, false)
        XCTAssertEqual(manifest.label, "TestsAndroguardApplication")
        XCTAssertEqual(manifest.activities.map(\.name), ["tests.androguard.TestActivity"])
        XCTAssertEqual(manifest.activities.first?.actions, ["android.intent.action.MAIN"])
        XCTAssertEqual(manifest.activities.first?.categories, ["android.intent.category.LAUNCHER"])
        XCTAssertTrue(manifest.permissions.isEmpty)
        XCTAssertTrue(manifest.services.isEmpty)
        XCTAssertTrue(manifest.receivers.isEmpty)
        XCTAssertTrue(manifest.providers.isEmpty)

        let xml = try XCTUnwrap(inspection.manifestXML)
        XCTAssertTrue(xml.contains("package=\"tests.androguard\""))
        XCTAssertTrue(xml.contains("android:minSdkVersion=\"9\""))
        XCTAssertTrue(xml.contains("android:targetSdkVersion=\"16\""))

        XCTAssertEqual(inspection.strings.first { $0.name == "hello" }?.value, "Hello World, TestActivity! kikoololmodif")
        XCTAssertEqual(inspection.strings.first { $0.name == "app_name" }?.value, "TestsAndroguardApplication")
        XCTAssertTrue(inspection.iconPath?.contains("icon.png") == true)

        let layoutXML = try inspection.xmlText(at: "res/layout/main.xml")
        XCTAssertTrue(layoutXML.contains("LinearLayout"))
        XCTAssertTrue(layoutXML.contains("TextView"))
        XCTAssertTrue(layoutXML.contains("vertical"))
        XCTAssertTrue(layoutXML.contains("match_parent"))
        XCTAssertTrue(layoutXML.contains("@string/hello"))
        let layout = try inspection.layoutTree(at: "res/layout/main.xml")
        XCTAssertEqual(layout.name, "LinearLayout")
        XCTAssertEqual(layout.children.first?.name, "TextView")

        let dex = try inspection.data(at: "classes.dex")
        XCTAssertEqual(dex.count, 614592)
        XCTAssertTrue(dex.prefix(4) == Data("dex\n".utf8))
        XCTAssertTrue(flatten(inspection.fileTree).contains("AndroidManifest.xml"))
        XCTAssertTrue(flatten(inspection.fileTree).contains("res/layout/main.xml"))
        XCTAssertTrue(inspection.nativeLibraries.isEmpty)
        XCTAssertNil(inspection.manifestError)
        XCTAssertNil(inspection.resourceError)
    }

    func testGeneratedSampleAPK() throws {
        let inspection = try APKInspector.inspect(url: fixtures().appendingPathComponent("sample.apk"))
        let manifest = try XCTUnwrap(inspection.manifest)
        XCTAssertEqual(manifest.package, "com.example.sample")
        XCTAssertEqual(manifest.versionName, "1.2.3")
        XCTAssertEqual(manifest.versionCode, "4")
        XCTAssertEqual(manifest.minSdk, "24")
        XCTAssertEqual(manifest.targetSdk, "34")
        XCTAssertEqual(manifest.permissions.map(\.name), [
            "android.permission.INTERNET",
            "android.permission.CAMERA"
        ])
        XCTAssertEqual(manifest.activities.map(\.name), ["com.example.sample.MainActivity"])
        XCTAssertEqual(manifest.activities.first?.exported, "true")
        XCTAssertEqual(manifest.activities.first?.actions, ["android.intent.action.MAIN"])
        XCTAssertEqual(manifest.activities.first?.categories, ["android.intent.category.LAUNCHER"])
        XCTAssertEqual(manifest.services.map(\.name), ["com.example.sample.SyncService"])
        XCTAssertEqual(manifest.receivers.map(\.name), ["com.example.sample.BootReceiver"])
        XCTAssertEqual(manifest.providers.map(\.name), ["com.example.sample.DemoProvider"])
        XCTAssertEqual(manifest.providers.first?.authorities, "com.example.sample.provider")
        XCTAssertEqual(manifest.label, "Sample")
        XCTAssertEqual(inspection.strings.first { $0.name == "hello" }?.value, "Hello APK")
        XCTAssertEqual(inspection.iconPath, "res/mipmap-hdpi/ic_launcher.png")

        let layout = try inspection.layoutTree(at: "res/layout/activity_main.xml")
        XCTAssertEqual(layout.name, "LinearLayout")
        XCTAssertEqual(layout.value(for: "orientation"), "vertical")
        XCTAssertEqual(layout.children.map(\.name), ["TextView", "Button"])
        XCTAssertEqual(layout.children[1].value(for: "text"), "Go")

        XCTAssertEqual(inspection.nativeLibraries.map(\.elfArch), ["AArch64"])
        XCTAssertEqual(inspection.nativeLibraries.first?.abi, "arm64-v8a")
        XCTAssertEqual(try inspection.data(at: "assets/readme.txt"), Data("hello from assets".utf8))
        XCTAssertEqual(try inspection.data(at: "assets/stored.txt"), Data("stored-entry".utf8))
        XCTAssertTrue(flatten(inspection.fileTree).contains("lib/arm64-v8a/libdemo.so"))
        XCTAssertTrue(flatten(inspection.fileTree).contains("classes.dex"))
        XCTAssertNil(inspection.manifestError)
        XCTAssertNil(inspection.resourceError)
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
