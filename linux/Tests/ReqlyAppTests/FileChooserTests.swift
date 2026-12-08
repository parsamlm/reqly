import Testing

@testable import ReqlyApp

/// The one critical the self-check lets pass while GTK 4.14's file dialog closes, and no other.
@MainActor @Suite struct FileChooserTests {
    @Test func knowsTheCriticalClosingLeaves() {
        #expect(
            FileChooser.isWhatClosingLeaves(
                "(ReqlyApp:812): Gtk-CRITICAL **: 09:41:02.118: gtk_box_remove: assertion "
                    + "'gtk_widget_get_parent (child) == (GtkWidget *)box' failed"))
    }

    @Test func letsNoOtherComplaintPass() {
        #expect(
            !FileChooser.isWhatClosingLeaves(
                "(ReqlyApp:812): Gtk-CRITICAL **: 09:41:02.118: gtk_widget_unparent: assertion "
                    + "'GTK_IS_WIDGET (widget)' failed"))
        #expect(
            !FileChooser.isWhatClosingLeaves(
                "(ReqlyApp:812): Gtk-WARNING **: 09:41:02.118: gtk_box_remove: assertion "
                    + "'gtk_widget_get_parent (child) == (GtkWidget *)box' failed"))
        #expect(!FileChooser.isWhatClosingLeaves("(ReqlyApp:812): Adw-CRITICAL **: gtk_box_remove: assertion"))
    }
}
