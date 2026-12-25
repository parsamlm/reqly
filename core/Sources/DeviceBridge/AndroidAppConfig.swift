import Foundation

/// What your own Android app needs to trust the certificates you install, such as Reqly's, so
/// that Reqly can show its HTTPS: a network security config, and the attribute in the app's
/// manifest that names it. Since Android 7, apps trust only the system's certificates unless they
/// say otherwise. The Devices window shows these, each with Copy, and so does reqly.net.
public enum AndroidAppConfig {
    /// Where the config goes, in the app's resources.
    public static let path = "res/xml/network_security_config.xml"

    /// A config that trusts the certificates you install in debug builds only: Android ignores
    /// `<debug-overrides>` in a build that isn't debuggable, as an app store's always is.
    public static let debugBuilds = """
        <?xml version="1.0" encoding="utf-8"?>
        <network-security-config>
            <debug-overrides>
                <trust-anchors>
                    <certificates src="user" />
                </trust-anchors>
            </debug-overrides>
        </network-security-config>
        """

    /// A config that trusts them in release builds too, besides the system's certificates. Anyone
    /// who installs a certificate could then read the release build's HTTPS.
    public static let allBuilds = """
        <?xml version="1.0" encoding="utf-8"?>
        <network-security-config>
            <base-config>
                <trust-anchors>
                    <certificates src="system" />
                    <certificates src="user" />
                </trust-anchors>
            </base-config>
        </network-security-config>
        """

    /// The attribute that goes on the manifest's `<application>` element.
    public static let manifestAttribute = #"android:networkSecurityConfig="@xml/network_security_config""#

    /// What an app with a config of its own adds to the trust anchors of its `<debug-overrides>`.
    public static let userCertificates = #"<certificates src="user" />"#

    /// reqly.net's page on it.
    public static let help = URL(string: "https://reqly.net/docs/android-apps/")!
}
