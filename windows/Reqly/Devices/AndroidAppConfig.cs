namespace Reqly.Devices;

/// <summary>
/// What your own Android app needs to trust the certificates you install, such as Reqly's, so
/// that Reqly can show its HTTPS: a network security config, and the attribute in the app's
/// manifest that names it. Since Android 7, apps trust only the system's certificates unless they
/// say otherwise. The Devices window shows these, each with Copy.
/// </summary>
/// <remarks>
/// The source is the core's, in core/Sources/DeviceBridge/AndroidAppConfig.swift, which the Mac
/// and Linux apps and reqly.net show too: this is the same text, character for character, so
/// change both together. ReqlyCore's tests compare them. Each line ends with "\n" alone, whatever
/// line endings a checkout gives this file, and the last has none, as in the core.
/// </remarks>
public static class AndroidAppConfig
{
    /// <summary>Where the config goes, in the app's resources.</summary>
    public const string Path = "res/xml/network_security_config.xml";

    /// <summary>
    /// A config that trusts the certificates you install in debug builds only: Android ignores
    /// <c>&lt;debug-overrides&gt;</c> in a build that isn't debuggable, as an app store's always is.
    /// </summary>
    public const string DebugBuilds =
        "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n" +
        "<network-security-config>\n" +
        "    <debug-overrides>\n" +
        "        <trust-anchors>\n" +
        "            <certificates src=\"user\" />\n" +
        "        </trust-anchors>\n" +
        "    </debug-overrides>\n" +
        "</network-security-config>";

    /// <summary>
    /// A config that trusts them in release builds too, besides the system's certificates. Anyone
    /// who installs a certificate could then read the release build's HTTPS.
    /// </summary>
    public const string AllBuilds =
        "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n" +
        "<network-security-config>\n" +
        "    <base-config>\n" +
        "        <trust-anchors>\n" +
        "            <certificates src=\"system\" />\n" +
        "            <certificates src=\"user\" />\n" +
        "        </trust-anchors>\n" +
        "    </base-config>\n" +
        "</network-security-config>";

    /// <summary>The attribute that goes on the manifest's <c>&lt;application&gt;</c> element.</summary>
    public const string ManifestAttribute = "android:networkSecurityConfig=\"@xml/network_security_config\"";

    /// <summary>What an app with a config of its own adds to the trust anchors of its <c>&lt;debug-overrides&gt;</c>.</summary>
    public const string UserCertificates = "<certificates src=\"user\" />";

    /// <summary>reqly.net's page on it.</summary>
    public static readonly Uri Help = new("https://reqly.net/docs/android-apps/");
}
