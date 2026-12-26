// The host's candidate list as IBus's own lookup table (ibus.sh panel; what a Wayland session uses): an IBus client
// without a window sends keys and reads what the engine shows.
#include <ibus.h>
#include <cstdio>
#include <functional>
#include <string>

namespace {
struct Seen {
    std::string preedit, commit, first, second, label, auxiliary, mode;
    guint rows = 0, cursor = 0;
    bool table = false;
} seen;
IBusInputContext *context;

void settle(int milliseconds) {
    bool done = false;
    g_timeout_add(static_cast<guint>(milliseconds), [](gpointer data) -> gboolean { *static_cast<bool *>(data) = true; return G_SOURCE_REMOVE; }, &done);
    while (!done) g_main_context_iteration(nullptr, TRUE);
}
bool wait(const std::function<bool()> &condition) {
    for (int attempt = 0; attempt < 100 && !condition(); ++attempt) settle(20);
    return condition();
}
bool press(guint sym) {
    const bool handled = ibus_input_context_process_key_event(context, sym, 0, 0);
    ibus_input_context_process_key_event(context, sym, 0, IBUS_RELEASE_MASK);
    return handled;
}
int fail(const char *what) {
    std::fprintf(stderr, "FAIL %s: preedit=%s commit=%s table=%d rows=%u cursor=%u first=%s label=%s auxiliary=%s mode=%s\n", what,
        seen.preedit.c_str(), seen.commit.c_str(), seen.table, seen.rows, seen.cursor, seen.first.c_str(), seen.label.c_str(),
        seen.auxiliary.c_str(), seen.mode.c_str());
    return 1;
}
const char *text(IBusText *value) { return value ? ibus_text_get_text(value) : ""; }
}

int main() {
    ibus_init();
    IBusBus *bus = ibus_bus_new();
    if (!ibus_bus_is_connected(bus)) return fail("no bus");
    context = ibus_bus_create_input_context(bus, "panel-probe");
    ibus_input_context_set_capabilities(context, IBUS_CAP_PREEDIT_TEXT | IBUS_CAP_FOCUS | IBUS_CAP_LOOKUP_TABLE | IBUS_CAP_AUXILIARY_TEXT | IBUS_CAP_PROPERTY);
    g_signal_connect(context, "commit-text", G_CALLBACK(+[](IBusInputContext *, IBusText *value, gpointer) { seen.commit += text(value); }), nullptr);
    g_signal_connect(context, "update-preedit-text", G_CALLBACK(+[](IBusInputContext *, IBusText *value, guint, gboolean visible, gpointer) {
        seen.preedit = visible ? text(value) : "";
    }), nullptr);
    g_signal_connect(context, "update-auxiliary-text", G_CALLBACK(+[](IBusInputContext *, IBusText *value, gboolean visible, gpointer) {
        seen.auxiliary = visible ? text(value) : "";
    }), nullptr);
    g_signal_connect(context, "update-lookup-table", G_CALLBACK(+[](IBusInputContext *, IBusLookupTable *table, gboolean visible, gpointer) {
        seen.table = visible;
        seen.rows = ibus_lookup_table_get_number_of_candidates(table);
        seen.cursor = ibus_lookup_table_get_cursor_pos(table);
        seen.first = text(ibus_lookup_table_get_candidate(table, 0));
        seen.second = seen.rows > 1 ? text(ibus_lookup_table_get_candidate(table, 1)) : "";
        seen.label = text(ibus_lookup_table_get_label(table, 0));
    }), nullptr);
    g_signal_connect(context, "hide-lookup-table", G_CALLBACK(+[](IBusInputContext *, gpointer) { seen.table = false; }), nullptr);
    const auto mode = +[](IBusProperty *property) {
        if (std::string(ibus_property_get_key(property)) == "InputMode") seen.mode = text(ibus_property_get_symbol(property));
    };
    g_signal_connect(context, "update-property", G_CALLBACK(+[](IBusInputContext *, IBusProperty *property, gpointer data) {
        reinterpret_cast<void (*)(IBusProperty *)>(data)(property);
    }), reinterpret_cast<gpointer>(mode));
    ibus_input_context_focus_in(context);
    ibus_bus_set_global_engine(bus, "zhuyintype");
    const auto active = [bus] {
        IBusEngineDesc *engine = ibus_bus_get_global_engine(bus);
        const bool result = engine && std::string(ibus_engine_desc_get_name(engine)) == "zhuyintype";
        if (engine) g_object_unref(engine);
        return result;
    };
    if (!wait(active)) return fail("engine");
    settle(200);
    for (const guint sym : {guint('s'), guint('u'), guint('3')}) if (!press(sym)) return fail("a key was not handled");
    if (!wait([] { return seen.preedit == "你"; })) return fail("composition");
    press(IBUS_KEY_Down);
    if (!wait([] { return seen.table && seen.rows == 2; })) return fail("candidate list");
    if (seen.first.rfind("你", 0) != 0 || seen.label != "1") return fail("first row");
    // By its label: the panel's clicks come from the desktop, not from a program.
    const auto wanted = seen.second.substr(0, 3);
    press('2');
    if (!wait([&] { return seen.preedit == wanted; })) return fail("pick");
    press(IBUS_KEY_Return);
    if (!wait([&] { return seen.commit == wanted && seen.preedit.empty(); })) return fail("commit");
    ibus_input_context_property_activate(context, "InputMode", PROP_STATE_CHECKED);
    if (!wait([] { return seen.mode == "英"; })) return fail("English from the menu");
    if (press('a')) return fail("English keys belong to the program");
    std::printf("PASS IBus list: composition, rows and labels, pick, commit and the 中/英 menu\n");
    return 0;
}
