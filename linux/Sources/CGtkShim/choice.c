#include "CGtkShim.h"

// The rows that choose one of a few, as ChoiceRows makes them, in a list of rows such as a
// preferences group's: Tab and Shift+Tab stop once in their group, on its chosen row, as they do
// in GTK's own radio buttons. A row that isn't chosen passes the focus on: to the chosen one as
// Tab comes into the group, and to the first row past the group as Tab leaves it from the chosen
// one. It can't only refuse the focus: GtkListBox offers it to the row past the one that has it,
// or to its first or last row as Tab comes in, and gives up on the list when that row won't take
// it, which would leave out the group, or the rows after it, such as Block's Status. Swift can't
// give a widget a focus of its own.

#define REQLY_TYPE_CHOICE_ROW (reqly_choice_row_get_type())
G_DECLARE_FINAL_TYPE(ReqlyChoiceRow, reqly_choice_row, REQLY, CHOICE_ROW, AdwActionRow)

struct _ReqlyChoiceRow {
    AdwActionRow parent_instance;
    /// The group's first row, only ever compared, never used.
    gpointer group;
};

G_DEFINE_FINAL_TYPE(ReqlyChoiceRow, reqly_choice_row, ADW_TYPE_ACTION_ROW)

/// Whether `widget` is a row of `row`'s group.
static gboolean is_in_group(GtkWidget *widget, ReqlyChoiceRow *row) {
    return REQLY_IS_CHOICE_ROW(widget) && REQLY_CHOICE_ROW(widget)->group == row->group;
}

/// The row of `row`'s group whose check is on, or NULL.
static GtkWidget *chosen_row(ReqlyChoiceRow *row) {
    GtkWidget *list = gtk_widget_get_parent(GTK_WIDGET(row));
    for (GtkWidget *child = list ? gtk_widget_get_first_child(list) : NULL; child;
         child = gtk_widget_get_next_sibling(child)) {
        if (!is_in_group(child, row)) {
            continue;
        }
        GtkWidget *check = adw_action_row_get_activatable_widget(ADW_ACTION_ROW(child));
        if (GTK_IS_CHECK_BUTTON(check) && gtk_check_button_get_active(GTK_CHECK_BUTTON(check))) {
            return child;
        }
    }
    return NULL;
}

static gboolean choice_row_focus(GtkWidget *widget, GtkDirectionType direction) {
    ReqlyChoiceRow *row = REQLY_CHOICE_ROW(widget);
    GtkWidget *chosen = chosen_row(row);
    GtkRoot *root = gtk_widget_get_root(widget);
    GtkWidget *focus = root ? gtk_root_get_focus(root) : NULL;
    gboolean isTab = direction == GTK_DIR_TAB_FORWARD || direction == GTK_DIR_TAB_BACKWARD;
    if (!isTab || chosen == NULL || chosen == widget || focus == widget) {
        return GTK_WIDGET_CLASS(reqly_choice_row_parent_class)->focus(widget, direction);
    }
    // Coming into the group: to its chosen row.
    if (focus == NULL || (focus != chosen && !gtk_widget_is_ancestor(focus, chosen))) {
        return gtk_widget_child_focus(chosen, direction);
    }
    // Leaving it from there: to the first row past it that shows and is on, if it takes the
    // focus, or out of the list, as GtkListBox has it.
    gboolean isForward = direction == GTK_DIR_TAB_FORWARD;
    GtkWidget *next = widget;
    do {
        next = isForward ? gtk_widget_get_next_sibling(next) : gtk_widget_get_prev_sibling(next);
    } while (next != NULL && (is_in_group(next, row) || !GTK_IS_LIST_BOX_ROW(next) ||
                              !gtk_widget_get_visible(next) || !gtk_widget_get_sensitive(next)));
    return next != NULL && gtk_widget_child_focus(next, direction);
}

static void reqly_choice_row_class_init(ReqlyChoiceRowClass *class) {
    GTK_WIDGET_CLASS(class)->focus = choice_row_focus;
}

static void reqly_choice_row_init(ReqlyChoiceRow *row) { row->group = row; }

GtkWidget *reqly_choice_row_new(GtkWidget *group) {
    // GTK sets a widget's role only as it's made.
    ReqlyChoiceRow *row =
        g_object_new(REQLY_TYPE_CHOICE_ROW, "accessible-role", GTK_ACCESSIBLE_ROLE_RADIO, NULL);
    if (group != NULL) {
        row->group = REQLY_IS_CHOICE_ROW(group) ? REQLY_CHOICE_ROW(group)->group : group;
    }
    return GTK_WIDGET(row);
}

GtkWidget *reqly_choice_row_get_chosen(GtkWidget *row) {
    return REQLY_IS_CHOICE_ROW(row) ? chosen_row(REQLY_CHOICE_ROW(row)) : NULL;
}
