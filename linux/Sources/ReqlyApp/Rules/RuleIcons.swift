/// The rule kinds' symbolic icons, which no icon theme has, drawn on a 16-pixel grid in one color,
/// as ``Icons`` writes Reqly's others: a pause in a ring for Breakpoints, a document for Map Local,
/// a turning arrow for Map Remote, a pencil for Rewrite, a no-entry sign for Block, code for
/// Scripts and a gauge for Slow Network.
enum RuleIcons {
    static let symbolic: [(name: String, svg: String)] = [
        (
            "reqly-breakpoint-symbolic",
            svg(
                #"<path fill-rule="evenodd" d="M8 1a7 7 0 1 0 0 14A7 7 0 0 0 8 1zm0 2a5 5 0 1 1 0 10A5 5 0 0 1 8 3z"/>"#
                    + #"<path d="M5.75 5h1.75v6H5.75zm2.75 0h1.75v6H8.5z"/>"#)
        ),
        ("reqly-map-local-symbolic", svg(#"<path fill-rule="evenodd" d="M3 1h6.5L13 4.5V15H3zm2 2v10h6V6H8V3z"/>"#)),
        (
            "reqly-map-remote-symbolic",
            svg(#"<path d="M3 15V9a4 4 0 0 1 4-4h4V2l4 4-4 4V7H7a2 2 0 0 0-2 2v6z"/>"#)
        ),
        (
            "reqly-rewrite-symbolic",
            svg(#"<path d="M11.5 1 15 4.5 5.5 14 1 15l1-4.5zM10 4.5 3.7 10.8l1.5 1.5L11.5 6z"/>"#)
        ),
        (
            "reqly-block-symbolic",
            svg(
                #"<path fill-rule="evenodd" d="M8 1a7 7 0 1 0 0 14A7 7 0 0 0 8 1zm0 2a5 5 0 1 1 0 10A5 5 0 0 1 8 3z"/>"#
                    + #"<path transform="rotate(45 8 8)" d="M7 2h2v12H7z"/>"#)
        ),
        (
            "reqly-script-symbolic",
            svg(
                #"<path d="M5.3 3.3 6.7 4.7 3.4 8l3.3 3.3-1.4 1.4L.6 8zm5.4 0L15.4 8l-4.7 4.7-1.4-1.4L12.6 8 9.3 4.7z"/>"#
            )
        ),
        (
            "reqly-slow-network-symbolic",
            svg(
                #"<path d="M8 3a7 7 0 0 0-7 7v3h2v-3a5 5 0 0 1 10 0v3h2v-3a7 7 0 0 0-7-7z"/>"#
                    + #"<path d="M7.2 11.8 3.6 7.4l1.1-.9 4.4 3.6a1.3 1.3 0 1 1-1.9 1.7z"/>"#)
        ),
    ]

    private static func svg(_ shapes: String) -> String {
        ##"<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16" viewBox="0 0 16 16"><g fill="#222222">"##
            + shapes + "</g></svg>\n"
    }
}
