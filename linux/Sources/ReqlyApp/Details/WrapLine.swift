import CGtk
import GtkBinding

/// Two widgets on a line, the first taking the room the second leaves, or the second under the
/// first where the first would get less than its share: as the Messages page's filter and its
/// direction, or a Welcome step's words and its button. It asks for the height of the way it lays
/// them out at each width, so the details' scroller, which gives each page its smallest height
/// once the page is taller than it, never squeezes the two lines into one line's height, and it
/// follows the text's size, as it measures the widgets themselves. A line may lead with a widget
/// of its own, such as a step's number, beside both ways: in it, rather than beside it in a box,
/// as GTK 4.18's boxes ask a line for its height at its narrowest, one under the other, but for
/// its natural height at the width it gets, side by side, and say the two don't agree.
enum WrapLine {
    private static let key = "reqly-wrap-line"

    /// A line of its own, with `spacing` between the widgets appended to it, each way, and the
    /// second under the first where the first would get less than `share` times the second's
    /// width beside it. With `leads`, the first widget appended goes before both, at its own
    /// width, and the two after it are the ones laid out so.
    @MainActor
    static func make(spacing: Int32, share: Double, leads: Bool = false) -> Widget {
        let line = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0)!
        let packed = (leads ? 1 << 30 : 0) | Int(spacing) << 16 | Int((share * 100).rounded())
        g_object_set_data(cast(line), key, UnsafeMutableRawPointer(bitPattern: packed))
        let layout = gtk_custom_layout_new(
            { _ in GTK_SIZE_REQUEST_HEIGHT_FOR_WIDTH },
            { widget, orientation, forSize, minimum, natural, _, _ in
                guard let widget else { return }
                let (least, most) = WrapLine.measure(widget, orientation, forSize)
                minimum?.pointee = least
                natural?.pointee = max(least, most)
            },
            { widget, width, height, _ in
                guard let widget else { return }
                WrapLine.allocate(widget, width, height)
            })
        gtk_widget_set_layout_manager(line, layout)
        return line
    }

    /// Whether `line`'s two widgets are side by side at its width now.
    @MainActor
    static func isOneLine(_ line: Widget) -> Bool {
        let parts = parts(of: line)
        guard let second = parts.second else { return true }
        return fitsBeside(parts, second, width: gtk_widget_get_width(line) - parts.leadWidth)
    }

    // MARK: - Layout

    private struct Parts {
        /// The widget before both, and the width it takes with the spacing after it.
        var lead: Widget?
        var leadWidth: Int32 = 0
        var first: Widget?
        var second: Widget?
        /// A second widget with nothing in it, which still gets a size, of none, as GTK draws only
        /// what has one.
        var empty: Widget?
        var spacing: Int32
        var share: Double
    }

    private static func parts(of line: Widget) -> Parts {
        let packed = Int(bitPattern: g_object_get_data(cast(line), key))
        var shown: [Widget] = []
        var child = gtk_widget_get_first_child(line)
        while let widget = child {
            if gtk_widget_should_layout(widget) != 0 {
                shown.append(widget)
            }
            child = gtk_widget_get_next_sibling(widget)
        }
        let spacing = Int32((packed >> 16) & 0x3FFF)
        var parts = Parts(spacing: spacing, share: Double(packed & 0xFFFF) / 100)
        if packed & 1 << 30 != 0, let lead = shown.first {
            shown.removeFirst()
            parts.lead = lead
            parts.leadWidth = size(lead, GTK_ORIENTATION_HORIZONTAL, -1).natural + spacing
        }
        // A second widget with nothing in it, such as a step with no button, takes no room.
        let second = shown.dropFirst().first.flatMap { size($0, GTK_ORIENTATION_HORIZONTAL, -1).natural > 0 ? $0 : nil }
        parts.first = shown.first
        parts.second = second
        parts.empty = second == nil ? shown.dropFirst().first : nil
        return parts
    }

    private static func size(_ widget: Widget, _ orientation: GtkOrientation, _ forSize: Int32) -> (
        minimum: Int32, natural: Int32
    ) {
        var minimum: Int32 = 0
        var natural: Int32 = 0
        gtk_widget_measure(widget, orientation, forSize, &minimum, &natural, nil, nil)
        return (minimum, natural)
    }

    /// Whether the first widget gets its share beside the second at `width`.
    private static func fitsBeside(_ parts: Parts, _ second: Widget, width: Int32) -> Bool {
        let secondWidth = size(second, GTK_ORIENTATION_HORIZONTAL, -1).natural
        let firstLeast = parts.first.map { size($0, GTK_ORIENTATION_HORIZONTAL, -1).minimum } ?? 0
        let room = width - parts.spacing - secondWidth
        return room >= max(firstLeast, Int32((Double(secondWidth) * parts.share).rounded()))
    }

    private static func measure(_ line: Widget, _ orientation: GtkOrientation, _ forSize: Int32) -> (Int32, Int32) {
        let parts = parts(of: line)
        let (least, most) = measureTwo(parts, orientation, forSize < 0 ? -1 : max(0, forSize - parts.leadWidth))
        guard let lead = parts.lead else { return (least, most) }
        let leading = size(lead, orientation, -1)
        if orientation == GTK_ORIENTATION_HORIZONTAL {
            return (parts.leadWidth + least, parts.leadWidth + most)
        }
        return (max(leading.minimum, least), max(leading.natural, most))
    }

    /// The two widgets' sizes, as they're laid out in `forSize`.
    private static func measureTwo(_ parts: Parts, _ orientation: GtkOrientation, _ forSize: Int32) -> (Int32, Int32) {
        guard let first = parts.first else { return (0, 0) }
        guard let second = parts.second else { return size(first, orientation, forSize) }
        if orientation == GTK_ORIENTATION_HORIZONTAL {
            // As narrow as the wider of the two, one under the other; as wide as both side by side.
            let one = size(first, orientation, -1)
            let two = size(second, orientation, -1)
            return (max(one.minimum, two.minimum), one.natural + parts.spacing + two.natural)
        }
        // A height for a width not given is the taller way, one under the other, at their own
        // widths.
        if forSize >= 0, fitsBeside(parts, second, width: forSize) {
            let secondWidth = size(second, GTK_ORIENTATION_HORIZONTAL, -1).natural
            let one = size(first, orientation, forSize - parts.spacing - secondWidth)
            let two = size(second, orientation, secondWidth)
            return (max(one.minimum, two.minimum), max(one.natural, two.natural))
        }
        let one = size(first, orientation, forSize)
        let two = size(
            second, orientation, forSize < 0 ? -1 : min(forSize, size(second, GTK_ORIENTATION_HORIZONTAL, -1).natural))
        return (one.minimum + parts.spacing + two.minimum, one.natural + parts.spacing + two.natural)
    }

    private static func allocate(_ line: Widget, _ fullWidth: Int32, _ height: Int32) {
        let parts = parts(of: line)
        if let lead = parts.lead {
            let width = parts.leadWidth - parts.spacing
            _ = size(lead, GTK_ORIENTATION_VERTICAL, width)
            gtk_widget_size_allocate(lead, [GtkAllocation(x: 0, y: 0, width: width, height: height)], -1)
        }
        let x = parts.leadWidth
        let width = max(0, fullWidth - x)
        guard let first = parts.first else { return }
        // Measured before it's given its size, as GTK asks.
        _ = size(first, GTK_ORIENTATION_HORIZONTAL, -1)
        guard let second = parts.second else {
            gtk_widget_size_allocate(first, [GtkAllocation(x: x, y: 0, width: width, height: height)], -1)
            if let empty = parts.empty {
                _ = size(empty, GTK_ORIENTATION_VERTICAL, 0)
                gtk_widget_size_allocate(empty, [GtkAllocation(x: x + width, y: 0, width: 0, height: height)], -1)
            }
            return
        }
        let secondWidth = size(second, GTK_ORIENTATION_HORIZONTAL, -1).natural
        if fitsBeside(parts, second, width: width) {
            let firstWidth = width - parts.spacing - secondWidth
            _ = size(first, GTK_ORIENTATION_VERTICAL, firstWidth)
            _ = size(second, GTK_ORIENTATION_VERTICAL, secondWidth)
            gtk_widget_size_allocate(first, [GtkAllocation(x: x, y: 0, width: firstWidth, height: height)], -1)
            gtk_widget_size_allocate(
                second, [GtkAllocation(x: x + width - secondWidth, y: 0, width: secondWidth, height: height)], -1)
            return
        }
        let firstHeight = size(first, GTK_ORIENTATION_VERTICAL, width).natural
        let narrowest = min(width, secondWidth)
        let secondHeight = size(second, GTK_ORIENTATION_VERTICAL, narrowest).natural
        let top = min(firstHeight, max(0, height - parts.spacing - secondHeight))
        gtk_widget_size_allocate(first, [GtkAllocation(x: x, y: 0, width: width, height: top)], -1)
        gtk_widget_size_allocate(
            second, [GtkAllocation(x: x, y: top + parts.spacing, width: narrowest, height: secondHeight)], -1)
    }
}
