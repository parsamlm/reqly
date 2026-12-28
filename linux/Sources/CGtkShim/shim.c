#define _GNU_SOURCE
#include "CGtkShim.h"

#include <stdint.h>
#include <stdio.h>
#include <unistd.h>

// One marshaller for every closure: the call Swift gave rides along as the meta marshal's data.
static void marshal(GClosure *closure, GValue *result, guint count, const GValue *params, gpointer hint,
                    gpointer call) {
    (void) hint;
    ((ReqlyClosureCall) call)(closure->data, result, count, params);
}

GClosure *reqly_closure_new(gpointer context, ReqlyClosureCall call, GDestroyNotify release) {
    GClosure *closure = g_closure_new_simple(sizeof(GClosure), context);
    g_closure_set_meta_marshal(closure, (gpointer) call, marshal);
    // The context goes with the notifier itself: while GLib runs finalize notifiers, it puts each
    // notifier's own data in closure->data. A GDestroyNotify takes that data as its one parameter,
    // as GLib's own code casts them.
    g_closure_add_finalize_notifier(closure, context, (GClosureNotify) (void (*)(void)) release);
    return closure;
}

// libdispatch's hooks for a run loop that isn't its own, which Foundation's RunLoop uses too: the
// main queue rings an eventfd when it has work, and the callback runs the work, on the main thread.
extern int _dispatch_get_main_queue_handle_4CF(void);
extern void _dispatch_main_queue_callback_4CF(void *message);

typedef struct {
    GSource source;
    int fd;
} MainQueueSource;

static gboolean run_main_queue(GSource *source, GSourceFunc callback, gpointer data) {
    (void) callback;
    (void) data;
    uint64_t rings;
    // Quiet the eventfd first, so work queued while this runs rings it again.
    if (read(((MainQueueSource *) source)->fd, &rings, sizeof rings) < 0) {
        // Nothing was waiting: another wake-up already took it.
    }
    _dispatch_main_queue_callback_4CF(NULL);
    return G_SOURCE_CONTINUE;
}

// With no prepare or check, GLib runs the source whenever its file descriptor is readable.
static GSourceFuncs main_queue_funcs = {NULL, NULL, run_main_queue, NULL, NULL, NULL};

guint reqly_attach_main_queue(gint priority) {
    GSource *source = g_source_new(&main_queue_funcs, sizeof(MainQueueSource));
    MainQueueSource *queue = (MainQueueSource *) source;
    queue->fd = _dispatch_get_main_queue_handle_4CF();
    g_source_add_unix_fd(source, queue->fd, G_IO_IN);
    g_source_set_priority(source, priority);
    g_source_set_name(source, "Swift's main queue");
    guint id = g_source_attach(source, NULL);
    g_source_unref(source);
    return id;
}

GType reqly_type_boolean(void) { return G_TYPE_BOOLEAN; }
GType reqly_type_int(void) { return G_TYPE_INT; }
GType reqly_type_uint(void) { return G_TYPE_UINT; }
GType reqly_type_int64(void) { return G_TYPE_INT64; }
GType reqly_type_double(void) { return G_TYPE_DOUBLE; }
GType reqly_type_string(void) { return G_TYPE_STRING; }
GType reqly_type_object(void) { return G_TYPE_OBJECT; }
GType reqly_type_variant(void) { return G_TYPE_VARIANT; }

GType reqly_object_type(gpointer object) { return G_OBJECT_TYPE(object); }

void reqly_accessible_set_label(GtkWidget *widget, const char *label) {
    gtk_accessible_update_property(GTK_ACCESSIBLE(widget), GTK_ACCESSIBLE_PROPERTY_LABEL, label, -1);
}

void reqly_accessible_set_relation_list(GtkWidget *widget, GtkAccessibleRelation relation, GtkWidget *const *widgets,
                                        guint count) {
    GList *list = NULL;
    for (guint index = count; index > 0; index--) {
        list = g_list_prepend(list, widgets[index - 1]);
    }
    GValue value = G_VALUE_INIT;
    gtk_accessible_relation_init_value(relation, &value);
    if (G_VALUE_HOLDS_POINTER(&value)) {
        // GTK 4.14 keeps the list itself.
        g_value_set_pointer(&value, list);
    } else {
        // A newer GTK's GtkAccessibleList, which copies it. 4.14's from an array refuses any.
        g_value_take_boxed(&value, gtk_accessible_list_new_from_list(list));
        g_list_free(list);
    }
    gtk_accessible_update_relation_value(GTK_ACCESSIBLE(widget), 1, &relation, &value);
    g_value_unset(&value);
}

void reqly_emit(gpointer instance, const char *signal) { g_signal_emit_by_name(instance, signal); }

gboolean reqly_is_main_thread(void) { return gettid() == getpid(); }

const gchar *reqly_type_name(gpointer object) { return G_OBJECT_TYPE_NAME(object); }

void reqly_line_buffered_stdout(void) { setvbuf(stdout, NULL, _IOLBF, 0); }

// What g_log_set_always_fatal() had, with G_DEBUG's fatal-warnings and fatal-criticals, as the
// writer was set. GLib reads G_DEBUG as it loads.
static GLogLevelFlags always_fatal;

// As g_log_writer_default() writes where the journal isn't the standard error. GLib itself ends the
// program after a G_LOG_FATAL_MASK message, and after a fatal one through the old g_log() API.
static GLogWriterOutput write_to_standard_streams(GLogLevelFlags level, const GLogField *fields, gsize count,
                                                  gpointer data) {
    const char *domain = NULL;
    for (gsize index = 0; index < count; index++) {
        if (g_strcmp0(fields[index].key, "GLIB_DOMAIN") == 0) {
            domain = fields[index].value;
            break;
        }
    }
    if (g_log_writer_default_would_drop(level, domain)) {
        return G_LOG_WRITER_HANDLED;
    }
    gboolean old_api =
        count > 0 && g_strcmp0(fields[0].key, "GLIB_OLD_LOG_API") == 0 && g_strcmp0(fields[0].value, "1") == 0;
    if ((level & always_fatal) && !old_api) {
        level |= G_LOG_FLAG_FATAL;
    }
    if (g_log_writer_standard_streams(level, fields, count, data) != G_LOG_WRITER_HANDLED) {
        return G_LOG_WRITER_UNHANDLED;
    }
    if (level & G_LOG_FLAG_FATAL) {
        // As GLib ends it: a breakpoint's trap, unless the message came while another was written.
        if (level & G_LOG_FLAG_RECURSION) {
            g_abort();
        }
        G_BREAKPOINT();
    }
    return G_LOG_WRITER_HANDLED;
}

void reqly_log_to_standard_streams(void) {
    // Read by setting it, and put back at once. GLib makes errors fatal whatever it's given.
    always_fatal = g_log_set_always_fatal(G_LOG_LEVEL_ERROR);
    g_log_set_always_fatal(always_fatal);
    g_log_set_writer_func(write_to_standard_streams, NULL, NULL);
}
