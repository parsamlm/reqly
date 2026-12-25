import Foundation
import Testing

@testable import DeviceBridge

#if canImport(FoundationXML)
    import FoundationXML
#endif

@Suite struct AndroidAppConfigTests {
    /// The elements of `xml`, each with its attributes, in order, if it's well formed.
    private func elements(of xml: String) -> [String]? {
        final class Reader: NSObject, XMLParserDelegate {
            var found: [String] = []
            func parser(
                _ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                attributes: [String: String] = [:]
            ) {
                let pairs = attributes.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
                found.append(([name] + pairs).joined(separator: " "))
            }
        }
        let reader = Reader()
        let parser = XMLParser(data: Data(xml.utf8))
        parser.delegate = reader
        return parser.parse() ? reader.found : nil
    }

    @Test func trustsYourCertificatesInDebugBuildsOnly() {
        #expect(
            elements(of: AndroidAppConfig.debugBuilds) == [
                "network-security-config", "debug-overrides", "trust-anchors", "certificates src=user",
            ])
        #expect(AndroidAppConfig.debugBuilds.hasPrefix(#"<?xml version="1.0" encoding="utf-8"?>"#))
    }

    @Test func trustsTheSystemsToo_inEveryBuild() {
        #expect(
            elements(of: AndroidAppConfig.allBuilds) == [
                "network-security-config", "base-config", "trust-anchors", "certificates src=system",
                "certificates src=user",
            ])
    }

    @Test func namesTheFileTheManifestLooksFor() {
        // @xml/network_security_config is res/xml/network_security_config.xml.
        #expect(AndroidAppConfig.path == "res/xml/network_security_config.xml")
        #expect(AndroidAppConfig.manifestAttribute == #"android:networkSecurityConfig="@xml/network_security_config""#)
        #expect(AndroidAppConfig.debugBuilds.contains(AndroidAppConfig.userCertificates))
        #expect(AndroidAppConfig.help.absoluteString == "https://reqly.net/docs/android-apps/")
    }
}
