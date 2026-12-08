import CGtk
import CoreInterface
import GtkBinding
import Presentation

/// The setup page's address as a QR code, as the Mac's and Windows' Devices windows show it: dark
/// on white in either style, as a QR code reads best, with its quiet zone, beside the address, which
/// you can select and copy, and what the page there has. A narrow window puts the code over the
/// words, through ``narrow(_:)``.
///
/// The code is drawn sharp: whole device pixels for each module, with Cairo's antialiasing off,
/// in a drawing area whose role is an image's, set as it's made, named "QR code for http://…".
@MainActor
final class QRCard {
    /// The code and the words, side by side, or the code over the words.
    let widget: Widget
    /// The code, an image for screen readers.
    let code: Widget
    /// The address, which you can select.
    let addressLabel: Widget
    let copyButton: Widget
    /// The address the code holds, once there is one.
    private(set) var address: String?
    private var modules: [[Bool]] = []
    /// The quiet zone around the modules, in modules, as QR codes need.
    static let quietZone = 4
    /// About how big the code is, quiet zone and all, in pixels.
    static let size = 144
    /// Runs once Copy Address has copied the address, to say so.
    var onCopied: (() -> Void)?

    init() {
        Self.addStyles()
        code = makeWidget(gtk_drawing_area_get_type(), role: GTK_ACCESSIBLE_ROLE_IMG)
        gtk_widget_set_halign(code, GTK_ALIGN_CENTER)
        gtk_widget_set_valign(code, GTK_ALIGN_CENTER)
        let frame = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!
        gtk_widget_add_css_class(frame, "qr-card")
        gtk_widget_set_halign(frame, GTK_ALIGN_CENTER)
        gtk_widget_set_valign(frame, GTK_ALIGN_CENTER)
        gtk_box_append(cast(frame), code)

        let scan = Self.label(DeviceWords.scanNote)
        addressLabel = Self.label("")
        gtk_label_set_selectable(cast(addressLabel), 1)
        gtk_widget_add_css_class(addressLabel, "monospace")
        gtk_widget_add_css_class(addressLabel, "title-4")
        gtk_label_set_wrap_mode(cast(addressLabel), PANGO_WRAP_CHAR)
        copyButton = gtk_button_new_from_icon_name("edit-copy-symbolic")
        gtk_widget_add_css_class(copyButton, "flat")
        gtk_widget_set_valign(copyButton, GTK_ALIGN_CENTER)
        gtk_widget_set_tooltip_text(copyButton, DeviceWords.copyAddress)
        setAccessibleLabel(copyButton, DeviceWords.copyAddress)
        let line = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 6)!
        gtk_widget_set_hexpand(addressLabel, 1)
        gtk_box_append(cast(line), addressLabel)
        gtk_box_append(cast(line), copyButton)
        let page = Self.label(DeviceWords.pageNote)
        gtk_widget_add_css_class(page, "dim-label")
        let words = gtk_box_new(GTK_ORIENTATION_VERTICAL, 8)!
        gtk_widget_set_valign(words, GTK_ALIGN_CENTER)
        gtk_widget_set_hexpand(words, 1)
        for part in [scan, line, page] {
            gtk_box_append(cast(words), part)
        }

        widget = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 20)
        gtk_widget_set_margin_top(widget, 12)
        gtk_widget_set_margin_bottom(widget, 12)
        gtk_widget_set_margin_start(widget, 12)
        gtk_widget_set_margin_end(widget, 12)
        gtk_box_append(cast(widget), frame)
        gtk_box_append(cast(widget), words)

        setDraw(code) { [weak self] cairo, width, height in
            self?.draw(cairo, width: width, height: height)
        }
        connect(code, "notify::scale-factor") { [weak self] in self?.resize() }
        connect(copyButton, "clicked") { [weak self] in
            guard let self, let address else { return }
            gdk_clipboard_set_text(gtk_widget_get_clipboard(copyButton), address)
            onCopied?()
        }
    }

    /// Shows `code`, the QR code of `address`.
    func show(_ address: String, code qrCode: QRCode) {
        guard address != self.address else { return }
        self.address = address
        modules = qrCode.modules
        gtk_label_set_text(cast(addressLabel), address)
        setAccessibleLabel(code, DeviceWords.codeName(address))
        resize()
        gtk_widget_queue_draw(code)
    }

    /// Puts the code over the words, in a narrow window, or beside them.
    func narrow(_ isNarrow: Bool) {
        gtk_orientable_set_orientation(cast(widget), isNarrow ? GTK_ORIENTATION_VERTICAL : GTK_ORIENTATION_HORIZONTAL)
    }

    /// How many device pixels each module takes: the most that keeps the code about
    /// ``size`` pixels, quiet zone and all, and at least 1.
    var pixelsPerModule: Int {
        let scale = Int(gtk_widget_get_scale_factor(code))
        let modules = max(modules.count + 2 * Self.quietZone, 1)
        return max(Self.size * scale / modules, 1)
    }

    /// Sizes the code to whole device pixels for each module.
    private func resize() {
        let scale = max(Int(gtk_widget_get_scale_factor(code)), 1)
        let side = (modules.count + 2 * Self.quietZone) * pixelsPerModule
        // In the widget's own pixels, which the scale makes whole device pixels.
        let size = Int32((side + scale - 1) / scale)
        gtk_drawing_area_set_content_width(cast(code), size)
        gtk_drawing_area_set_content_height(cast(code), size)
    }

    /// White, with the dark modules, each a whole number of device pixels, inside the quiet zone.
    private func draw(_ cairo: OpaquePointer?, width: Int32, height: Int32) {
        guard !modules.isEmpty else { return }
        cairo_set_antialias(cairo, CAIRO_ANTIALIAS_NONE)
        cairo_set_source_rgb(cairo, 1, 1, 1)
        cairo_paint(cairo)
        let scale = Double(max(gtk_widget_get_scale_factor(code), 1))
        let module = Double(pixelsPerModule) / scale
        let start = Double(Self.quietZone) * module
        cairo_set_source_rgb(cairo, 0, 0, 0)
        for (row, line) in modules.enumerated() {
            for (column, isDark) in line.enumerated() where isDark {
                cairo_rectangle(
                    cairo, start + Double(column) * module, start + Double(row) * module, module, module)
            }
        }
        cairo_fill(cairo)
    }

    private static func label(_ text: String) -> Widget {
        let label = gtk_label_new(text)!
        gtk_label_set_wrap(cast(label), 1)
        gtk_label_set_xalign(cast(label), 0)
        return label
    }

    // MARK: - Styles

    private static var hasStyles = false

    /// White behind the code, in either style, with rounded corners, as the Mac's.
    private static func addStyles() {
        guard !hasStyles, let display = gdk_display_get_default() else { return }
        hasStyles = true
        let provider = gtk_css_provider_new()!
        gtk_css_provider_load_from_string(
            provider, ".qr-card { background-color: white; border-radius: 10px; padding: 8px; }")
        gtk_style_context_add_provider_for_display(
            display, cast(provider), UInt32(GTK_STYLE_PROVIDER_PRIORITY_APPLICATION))
    }
}
