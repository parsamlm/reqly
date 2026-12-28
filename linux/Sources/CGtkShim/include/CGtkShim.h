// What Swift can't write itself on top of GTK's C API: GObject's macros as functions, one
// marshaller that hands every signal to Swift, the hook that runs Swift's main queue, and with it
// the main actor, from GLib's main loop, and the types with an interface or a method of their own,
// which Swift can't give a GObject type: a list of numbers (numbers.c) and ChoiceRows' rows
// (choice.c).

#ifndef CGTKSHIM_H
#define CGTKSHIM_H

#include <adwaita.h>

/// Swift's side of a closure: called with the closure's context, its return value (NULL when the
/// signal returns nothing) and its parameters, the first of them the instance.
typedef void (*ReqlyClosureCall)(gpointer context, GValue *result, guint count, const GValue *params);

/// A closure that calls `call` with `context`, and `release` with it once GLib is done with it.
GClosure *reqly_closure_new(gpointer context, ReqlyClosureCall call, GDestroyNotify release);

/// Runs Swift's main queue whenever it has work, from the thread's default GLib main context, at
/// `priority`. Call once, on the main thread, before the main loop runs.
guint reqly_attach_main_queue(gint priority);

/// Fundamental types, which GLib names with macros.
GType reqly_type_boolean(void);
GType reqly_type_int(void);
GType reqly_type_uint(void);
GType reqly_type_int64(void);
GType reqly_type_double(void);
GType reqly_type_string(void);
GType reqly_type_object(void);
GType reqly_type_variant(void);

/// G_OBJECT_TYPE: an object's own type.
GType reqly_object_type(gpointer object);

/// gtk_accessible_update_property for a widget's label, which C passes as variadic arguments.
void reqly_accessible_set_label(GtkWidget *widget, const char *label);

/// gtk_accessible_update_relation for a relation to `count` widgets, such as labelled-by, in the
/// form the running GTK takes: GTK 4.14's GList, or a newer one's GtkAccessibleList.
void reqly_accessible_set_relation_list(GtkWidget *widget, GtkAccessibleRelation relation, GtkWidget *const *widgets,
                                        guint count);

/// g_signal_emit_by_name for a signal with no parameters that returns nothing, such as a button's
/// "clicked", which C passes as variadic arguments.
void reqly_emit(gpointer instance, const char *signal);

/// A list of the numbers from 0 to `count` less one, each a GtkStringObject of its digits, made
/// only as a list view asks for it, for lists too long to hold an object for each row (numbers.c).
GListModel *reqly_numbers_new(guint count);

/// Makes the list `count` long, adding or taking numbers at its end.
void reqly_numbers_set_count(GListModel *numbers, guint count);

/// A new row that chooses one of a few, as ChoiceRows makes them: an AdwActionRow that screen
/// readers call a radio button, whose activatable widget is its check, and one of the rows of
/// `group`, the group's first row, or NULL for the first itself. Tab and Shift+Tab stop once in
/// the group, on the row whose check is on (choice.c).
GtkWidget *reqly_choice_row_new(GtkWidget *group);

/// The row of `row`'s group whose check is on, found among the rows of the list `row` is in, or
/// NULL, as when `row` is in none.
GtkWidget *reqly_choice_row_get_chosen(GtkWidget *row);

/// Whether this is the process's main thread: its thread ID is the process's.
gboolean reqly_is_main_thread(void);

/// G_OBJECT_TYPE_NAME.
const gchar *reqly_type_name(gpointer object);

/// Standard output a line at a time. Swift 6 won't touch C's stdout, a global it can't check.
void reqly_line_buffered_stdout(void);

/// From now on, GLib's messages go to the standard error, or for its info and debug messages the
/// standard output, as GLib's own writer sends them where the systemd journal isn't the standard
/// error: never to the journal. GLib's writer asks only once, at its first message, whether the
/// standard error is the journal's, so after a desktop's launch, which gives an app the journal's,
/// the messages of a run's file that takes the standard error later would go on to the journal.
/// Otherwise as GLib's writer: what G_MESSAGES_DEBUG leaves out goes, and a message G_DEBUG makes
/// fatal ends the program. Call once, from the program, never a library.
void reqly_log_to_standard_streams(void);

#endif
