import BodyKit
import DeviceTools
import SwiftUI

/// How your own Android app can trust Reqly's certificate: since Android 7, apps trust only the
/// system's certificates unless their network security config says otherwise. The Android
/// emulators pane and the phones pane open it.
struct AndroidAppSheet: View {
    /// The Devices window is never shorter than this and its toolbar, with room to spare, so the
    /// sheet always fits in it. The steps scroll, the words at the bottom cut off partway, so it's
    /// plain that there's more.
    static let height: CGFloat = 520

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                AndroidAppSteps()
                    .padding(24)
            }
            Divider()
            HStack {
                Link("More on reqly.net", destination: AndroidAppConfig.help)
                Spacer()
                Button("Done") {
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 16)
        }
        .frame(width: 560, height: Self.height)
        .background {
            // Escape closes it too, as the Linux and Windows apps' dialogs do. Nothing in the sheet
            // takes focus without Full Keyboard Access, so a shortcut catches it where
            // onExitCommand can't.
            Button("Done") {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)
            .hidden()
        }
    }
}

/// The steps, from the config to the debug build, and the config for release builds too.
private struct AndroidAppSteps: View {
    @State private var showsAllBuilds = false

    var body: some View {
        ScrollViewReader { proxy in
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Your Android App")
                        .font(.title2)
                        .accessibilityAddTraits(.isHeader)
                    Text(
                        "Since Android 7, apps trust only the system's certificates. Your app's debug builds can trust Reqly's too, with a network security config. Release builds go on trusting only the system's."
                    )
                }
                step("Add the Config") {
                    Text(
                        "Save this in your app's resources as \(code(AndroidAppConfig.path)), such as in \(code("app/src/main/res/xml"))."
                    )
                    SnippetBlock(
                        text: AndroidAppConfig.debugBuilds, name: "network_security_config.xml",
                        copyTitle: "Copy the Config")
                }
                step("Name It in the Manifest") {
                    Text("In \(code("AndroidManifest.xml")), add this to the \(code("<application>")) element:")
                    SnippetBlock(
                        text: AndroidAppConfig.manifestAttribute, name: "Manifest attribute",
                        copyTitle: "Copy the Manifest Attribute")
                    Text(
                        "Once your app has a network security config, Android ignores the manifest's \(code("android:usesCleartextTraffic")). If your app sends plain HTTP, as React Native's debug builds do to Metro, allow it in the config instead: More on reqly.net says how."
                    )
                    .font(.callout)
                    .foregroundStyle(.secondary)
                }
                step("Run a Debug Build") {
                    Text(
                        "Install Reqly's certificate on the device or emulator and point it at Reqly, then run your app's debug build. Its HTTPS requests to the hosts you decrypt then show up in Reqly, decrypted."
                    )
                }
                Label {
                    Text(
                        "If your app has a network security config already, add \(code(AndroidAppConfig.userCertificates)) to the trust anchors of its \(code("<debug-overrides>")). If it has no \(code("<debug-overrides>")), add the one above."
                    )
                } icon: {
                    Image(systemName: "info.circle")
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 10))
                DisclosureGroup(isExpanded: $showsAllBuilds) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(
                            "To trust Reqly's certificate in release builds as well, use this config instead. Anyone who installs a certificate could then read your app's HTTPS, so keep it out of the builds you publish."
                        )
                        SnippetBlock(
                            text: AndroidAppConfig.allBuilds, name: "Release builds config",
                            copyTitle: "Copy the Release Builds Config")
                    }
                    .padding(.top, 8)
                } label: {
                    // It looks like a heading but stays a disclosure triangle for VoiceOver, which
                    // says whether it's open. A header trait would make it a heading.
                    Text("Release Builds Too")
                        .font(.headline)
                }
                .id(Self.allBuilds)
                Text(
                    "Pins your app checks in its own code, such as with OkHttp's CertificatePinner, still apply. Flutter's HTTP client uses neither Android's proxy setting nor these certificates."
                )
                .font(.callout)
                .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onChange(of: showsAllBuilds) {
                // The config it shows is below the bottom of the sheet otherwise. It scrolls once
                // the steps are laid out with it, so it can go all the way.
                if showsAllBuilds {
                    Task { withAnimation { proxy.scrollTo(Self.allBuilds, anchor: .top) } }
                }
            }
        }
    }

    private static let allBuilds = "allBuilds"

    private func step(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            content()
        }
    }

    /// A file name or a piece of XML, inside a sentence. It stays on one line, so a line break
    /// never splits `<certificates src="user" />` or `<debug-overrides>`.
    private func code(_ text: String) -> Text {
        // A no-break space for each space, and a word joiner after each hyphen.
        Text(verbatim: text.replacing(" ", with: "\u{00A0}").replacing("-", with: "-\u{2060}")).monospaced()
    }
}

/// XML to put in your app, colored as the inspector colors it, with a button that copies it.
/// Its lines stay whole and scroll sideways, as code does elsewhere in Reqly.
private struct SnippetBlock: View {
    let text: String
    /// What VoiceOver calls the code.
    let name: String
    let copyTitle: String
    @State private var copies = 0
    @State private var isCopied = false

    var body: some View {
        ScrollView(.horizontal) {
            Text(Self.colored(text))
                .font(.callout.monospaced())
                .textSelection(.enabled)
                .fixedSize()
                .padding(10)
                // Room for the Copy button, so it never covers the end of a line.
                .padding(.trailing, 28)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color("CodeBackground"), in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
        .accessibilityLabel(name)
        .overlay(alignment: .topTrailing) {
            Button(copyTitle, systemImage: isCopied ? "checkmark" : "doc.on.doc") {
                Pasteboard.copy(text)
                isCopied = true
                copies += 1
                AccessibilityNotification.Announcement("Copied").post()
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .contentTransition(.symbolEffect(.replace))
            .help(copyTitle)
            .padding(8)
        }
        .task(id: copies) {
            // A checkmark for a moment says it's copied. Copying again keeps it a little longer.
            guard copies > 0, (try? await Task.sleep(for: .seconds(1.5))) != nil else { return }
            isCopied = false
        }
    }

    /// The text with its element names, attributes and values in the code colors. An attribute
    /// on its own, such as the manifest's, is colored as it is inside its element.
    static func colored(_ text: String) -> AttributedString {
        let units = Array(text.utf16)
        let element = "<a "
        let shift = text.hasPrefix("<") ? 0 : element.utf16.count
        let tokens = MarkupSyntax.tokens(in: shift == 0 ? text : element + text + " />")
        var colored = AttributedString()
        var position = 0
        func append(upTo end: Int, _ color: NSColor) {
            guard end > position else { return }
            var piece = AttributedString(String(decoding: units[position..<end], as: UTF16.self))
            piece.foregroundColor = Color(nsColor: color)
            colored += piece
            position = end
        }
        for token in tokens {
            let start = token.location - shift
            guard start >= position, start + token.length <= units.count else { continue }
            append(upTo: start, CodeStyle.punctuation)
            append(upTo: start + token.length, CodeStyle.color(for: token.kind))
        }
        append(upTo: units.count, CodeStyle.punctuation)
        return colored
    }
}
