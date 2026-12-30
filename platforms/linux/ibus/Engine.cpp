// ZhuyinType as an IBus engine: IBus starts this program (data/zhuyintype-ibus.xml.in) and it relays keys, focus and
// text between IBus and the input method host over the broker (platforms/desktop/IPC.md), as the Fcitx 5 addon does
// (src/ZhuyinType.cpp).  The engine, settings and candidate window are the host's.
#include "Broker.h"
#include "Keys.h"
#include <ibus.h>
#include <glib-unix.h>
#include <array>
#include <cstdlib>
#include <functional>
#include <set>
#include <string>
#include <string_view>
#include <unistd.h>
#include <utility>

namespace zhuyintype {
namespace {
constexpr const char *busName = "org.freedesktop.IBus.ZhuyinType";
constexpr const char *engineName = "zhuyintype";
constexpr int capsLockKey = 0x01000024;

// The host's own window cannot be placed in a Wayland session: IBus (GNOME Shell) shows the list instead.
// ZT_IBUS_PANEL=1 or 0 decides (tests).
bool ibusDrawsPanel() {
    if (const char *forced = std::getenv("ZT_IBUS_PANEL"); forced && *forced) return std::string_view(forced) == "1";
    if (const char *type = std::getenv("XDG_SESSION_TYPE"); type && std::string_view(type) == "wayland") return true;
    const char *wayland = std::getenv("WAYLAND_DISPLAY");
    return wayland && *wayland;
}
IBusText *plain(const std::string &value) { return ibus_text_new_from_string(value.c_str()); }
guint characters(std::string_view value) { return static_cast<guint>(g_utf8_strlen(value.data(), static_cast<gssize>(value.size()))); }

struct MenuItem { const char *key; const char *label; const char *place; };
constexpr std::array<MenuItem, 6> menu{{{"settings", "ZhuyinType 設定…", nullptr}, {"words", "自訂詞與學到的詞…", "words"},
    {"wizard", "設定嚮導…", "wizard"}, {"tour", "新功能導覽…", "tour"}, {"feedback", "回報問題…", "feedback"},
    {"about", "關於 ZhuyinType", "about"}}};

class Session {
public:
    explicit Session(IBusEngine *engine) : engine_(engine), drawsPanel_(ibusDrawsPanel()) {}
    ~Session() { stopPolling(); stopToast(); unwatch(); }

    // `client`: what IBus calls the program (「gtk3-im:gedit」); only keeps the text typed in each apart.
    void focusIn(const char *client) {
        app_ = client ? std::string(client).substr(0, 256) : std::string();
        focused_ = true;
        registerProperties();
        open();
    }
    // IBus itself, or the program's IBus module, puts the composition shown in the field into it when focus leaves
    // (IBUS_ENGINE_PREEDIT_COMMIT); the host's copy of it on blur is not sent again.
    void focusOut() {
        close();
        focused_ = false;
    }
    void enable() {
        activated_ = true;
        // Tells the program that text around the cursor is wanted (前文).
        ibus_engine_get_surrounding_text(engine_, nullptr, nullptr, nullptr);
    }
    void disable() { close(); }
    // As on focus out, IBus commits the composition shown before it asks for a reset.
    void reset() {
        preedit_.clear();
        if (broker_.connected() && !context_.empty()) exchange("reset");
    }
    // All zero: the program has not said where its caret is (the host then shows no 中/英 badge rather than one in the
    // corner of the screen).
    void cursor(int x, int y, int width, int height) {
        if (x == 0 && y == 0 && width <= 0 && height <= 0) rect_ = {};
        else rect_ = {x, y, std::max(1, width), std::max(1, height)};
    }
    void contentType(guint purpose, guint hints) {
        const bool secure = purpose == IBUS_INPUT_PURPOSE_PASSWORD || purpose == IBUS_INPUT_PURPOSE_PIN;
        const bool isPrivate = (hints & IBUS_INPUT_HINT_PRIVATE) != 0;
        if (secure == secure_ && isPrivate == private_) return;
        const bool secureChanged = secure != secure_;
        secure_ = secure;
        private_ = isPrivate;
        if (context_.empty() || !broker_.connected()) return;
        if (secureChanged) {
            capsSynced_ = false; // Lock keys are not forwarded while protected.
            exchange("secure", {{"secure", secure_}, {"private", private_}});
        } else {
            exchange("focus", focusFields());
        }
    }
    bool key(guint sym, guint code, guint state) {
        if ((context_.empty() || !broker_.connected()) && !open()) return false;
        if (secure_) return false; // Never serialize keys or text from protected fields.
        int modifiers = 0;
        if (state & IBUS_SHIFT_MASK) modifiers |= 0x02000000;
        if (state & IBUS_CONTROL_MASK) modifiers |= 0x04000000;
        if (state & IBUS_MOD1_MASK) modifiers |= 0x08000000;
        if (state & (IBUS_MOD4_MASK | IBUS_SUPER_MASK | IBUS_META_MASK)) modifiers |= 0x10000000;
        const bool release = (state & IBUS_RELEASE_MASK) != 0;
        const guint token = code ? code : sym;
        const bool repeat = !release && !pressed_.insert(token).second;
        if (release) pressed_.erase(token);
        const auto translated = translateKey(sym, modifiers);
        if (!translated) {
            exchange("blur");
            exchange("focus", focusFields());
            return false;
        }
        if (!capsSynced_ && translated->key != capsLockKey) {
            auto initial = focusFields();
            initial["capsLock"] = (state & IBUS_LOCK_MASK) != 0;
            exchange("focus", initial);
            if (!broker_.connected()) return false;
        }
        capsSynced_ = true; // Caps Lock's own key events toggle it in the host.
        auto fields = geometry();
        fields.update({{"key", translated->key}, {"modifiers", translated->modifiers},
            {"shiftSide", translated->shiftSide}, {"release", release}, {"repeat", repeat}, {"secure", false},
            {"private", private_}});
        if (!release && preedit_.empty() && !private_) addContext(fields);
        const bool composing = !preedit_.empty();
        const bool handled = exchange("key", fields);
        // The host was lost with this key: it was the next symbol or the tone, never the character on its keycap.
        const bool lost = !broker_.connected() && composing && !release && translated->key > 0x20 &&
            translated->key < 0x7f && (translated->modifiers & ~0x02000000) == 0;
        return handled || lost;
    }
    void candidateClicked(guint row) { action("pick", static_cast<int>(row)); }
    void page(int delta) { action("page", delta); }
    void property(std::string_view name) {
        for (const auto &item : menu)
            if (name == item.key) return showSettings(item.place);
        nlohmann::json fields = nlohmann::json::object();
        if (name == "InputMode") fields["english"] = !english_;
        else if (name == "half-width") fields["fullWidth"] = !fullWidth_;
        else if (name == "simplified") fields["simplified"] = !simplified_;
        else if (name == "pause-learning") fields["learningPaused"] = !learningPaused_;
        else return;
        if (!context_.empty() && broker_.connected() && !secure_) exchange("quick", fields);
        updateProperties();
    }

private:
    nlohmann::json geometry() const { return {{"rect", {rect_[0], rect_[1], rect_[2], rect_[3]}}, {"scale", 1}}; }
    nlohmann::json focusFields() const {
        auto fields = geometry();
        fields.update({{"secure", secure_}, {"private", private_}, {"inlinePreedit", true}, {"panel", drawsPanel_}});
        return fields;
    }
    std::string surrounding(guint &cursor, guint &anchor) const {
        cursor = anchor = 0;
        if (!(engine_->client_capabilities & IBUS_CAP_SURROUNDING_TEXT)) return {};
        IBusText *value = nullptr;
        ibus_engine_get_surrounding_text(engine_, &value, &cursor, &anchor);
        if (!value) return {};
        std::string result = ibus_text_get_text(value) ? ibus_text_get_text(value) : "";
        g_object_unref(value);
        return result;
    }
    void addContext(nlohmann::json &fields) const {
        fields["app"] = app_;
        guint cursor = 0, anchor = 0;
        // Empty is what a program that never reported it looks like, too: left out (an empty 「before」 says the
        // cursor is at the start of the document).
        if (const auto value = surrounding(cursor, anchor); !value.empty()) fields["before"] = beforeCursor(value, cursor);
    }
    std::string selected() const {
        guint cursor = 0, anchor = 0;
        const auto value = surrounding(cursor, anchor);
        const auto length = characters(value);
        const guint from = std::min(cursor, anchor), to = std::min(std::max(cursor, anchor), length);
        if (from >= to) return {};
        const char *start = g_utf8_offset_to_pointer(value.c_str(), from);
        const char *end = g_utf8_offset_to_pointer(value.c_str(), to);
        return selectionText(std::string_view(start, static_cast<size_t>(end - start)));
    }
    // A fresh focus gets a fresh context token; reconnecting never replays input.
    bool open() {
        if (!context_.empty() && broker_.connected()) close();
        preedit_.clear();
        pressed_.clear();
        capsSynced_ = false;
        static uint64_t serial = 0;
        context_ = "ibus-" + std::to_string(getpid()) + "-" + std::to_string(++serial);
        if (!broker_.connect()) {
            if (!broker_.paused()) Broker::launchHost();
            context_.clear();
            return false;
        }
        auto fields = focusFields();
        if (std::exchange(activated_, false)) fields["activated"] = true;
        if (!secure_ && !private_) addContext(fields);
        exchange("focus", fields);
        return broker_.connected();
    }
    void close() {
        stopPolling();
        if (broker_.connected() && !context_.empty()) broker_.request(context_, "blur");
        watch();
        context_.clear();
        preedit_.clear();
        pressed_.clear();
    }
    void showPreedit(const nlohmann::json &response) {
        IBusText *shown = plain(preedit_);
        guint at = 0;
        for (const auto &part : preeditParts(preedit_, ranges(response, "clauses"), index(response, "focus"),
                                             index(response, "target"), ranges(response, "corrections"))) {
            const guint end = at + characters(part.text);
            const auto mark = [&](guint type, guint value) {
                ibus_text_append_attribute(shown, type, value, at, static_cast<gint>(end));
            };
            // Bold is not an IBus attribute: a double line marks the word ↓ would change, a low one a correction.
            mark(IBUS_ATTR_TYPE_UNDERLINE, part.mark == Mark::Target ? IBUS_ATTR_UNDERLINE_DOUBLE
                : part.corrected ? IBUS_ATTR_UNDERLINE_LOW : IBUS_ATTR_UNDERLINE_SINGLE);
            if (part.mark == Mark::Focus) {
                mark(IBUS_ATTR_TYPE_BACKGROUND, 0x3584e4);
                mark(IBUS_ATTR_TYPE_FOREGROUND, 0xffffff);
            }
            at = end;
        }
        const auto bytes = cursorBytes(preedit_, response["cursor"].get<size_t>()).value_or(0);
        ibus_engine_update_preedit_text_with_mode(engine_, shown, characters(std::string_view(preedit_).substr(0, static_cast<size_t>(bytes))),
            !preedit_.empty(), IBUS_ENGINE_PREEDIT_COMMIT);
    }
    void clearPreedit() {
        ibus_engine_update_preedit_text_with_mode(engine_, plain(""), 0, FALSE, IBUS_ENGINE_PREEDIT_CLEAR);
    }
    void clearPanel() {
        ibus_engine_hide_lookup_table(engine_);
        ibus_engine_hide_auxiliary_text(engine_);
    }
    // The host ended or hangs: the field keeps the composition it showed, once.
    void recover() {
        stopPolling();
        const auto known = std::exchange(preedit_, std::string());
        clearPreedit();
        clearPanel();
        if (focused_ && !secure_ && !known.empty()) ibus_engine_commit_text(engine_, plain(known));
        context_.clear();
    }
    bool exchange(std::string_view op, nlohmann::json fields = nlohmann::json::object()) {
        const auto response = broker_.request(context_, std::string(op).c_str(), std::move(fields));
        watch();
        if (!response) { recover(); return false; }
        if (secure_) { preedit_.clear(); stopPolling(); clearPreedit(); clearPanel(); return false; }
        // A screen reader runs: it reads IBus's list, not the host's window (IPC `fcitxPanel`).
        if (flag(*response, "fcitxPanel", false)) drawsPanel_ = true;
        const bool english = (*response)["english"].get<bool>();
        const bool simplified = flag(*response, "simplified", false), paused = flag(*response, "learningPaused", false);
        const bool fullWidth = flag(*response, "fullWidth", fullWidth_);
        if (english != english_ || simplified != simplified_ || paused != learningPaused_ || fullWidth != fullWidth_) {
            english_ = english;
            simplified_ = simplified;
            learningPaused_ = paused;
            fullWidth_ = fullWidth;
            updateProperties();
        }
        const auto &commit = (*response)["commit"].get_ref<const std::string &>();
        if (!commit.empty()) {
            // Hidden first: a visible composition would be committed with it by some programs.
            if (!preedit_.empty()) clearPreedit();
            ibus_engine_commit_text(engine_, plain(commit));
        }
        const bool shown = !preedit_.empty();
        preedit_ = (*response)["preedit"].get<std::string>();
        // Between keys most polls change nothing: the program is not made to redraw 50 times a second.
        auto composed = composition(*response);
        if (preedit_.empty()) {
            if (shown) clearPreedit();
        } else if (op != "poll" || !commit.empty() || composed != shown_) {
            showPreedit(*response);
        }
        shown_ = std::move(composed);
        if (drawsPanel_) {
            // Left out: unchanged since the last reply.
            if (const auto it = response->find("panel"); it != response->end() && (it->is_object() || it->is_null()))
                showPanel(*it);
            if (const auto badge = text(*response, "toast"); !badge.empty()) toast(badge);
        }
        // Only a click in the host's own window changes anything between keys.
        if ((*response)["candidates"].get<bool>() && !drawsPanel_) {
            if (!poll_) poll_ = g_timeout_add(20, [](gpointer self) { return static_cast<Session *>(self)->poll(); }, this);
        } else {
            stopPolling();
        }
        const bool handled = (*response)["handled"].get<bool>();
        // 選取的字加入自訂詞: the host asks for the selection after the command's key.
        if (op == "key" && !private_ && flag(*response, "selection", false)) exchange("selection", {{"text", selected()}});
        return handled;
    }
    gboolean poll() {
        if (!focused_ || !broker_.connected() || context_.empty()) { poll_ = 0; return G_SOURCE_REMOVE; }
        const guint id = poll_;
        exchange("poll", geometry());
        // stopPolling removed this source already when the list closed.
        return poll_ == id ? G_SOURCE_CONTINUE : G_SOURCE_REMOVE;
    }
    void stopPolling() { if (poll_) g_source_remove(std::exchange(poll_, 0)); }
    void stopToast() { if (toast_) g_source_remove(std::exchange(toast_, 0)); }
    void action(const char *kind, int value) {
        if (context_.empty() || !broker_.connected() || secure_) return;
        exchange("action", {{"action", kind}, {"value", value}});
    }
    // The host's list (IPC `panel`): this page's rows as IBus's lookup table, the reading and the hints above it.
    void showPanel(const nlohmann::json &panel) {
        stopToast();
        const auto model = panel.is_object() ? panel.find("model") : panel.end();
        if (!panel.is_object() || model == panel.end() || !model->is_object()) return clearPanel();
        std::string line = text(*model, "reading");
        const auto selected = index(*model, "selected");
        // 聯想詞 have no reading: what the list is and, until ↓ enters it, how to select from it.
        if (flag(*model, "associated", false)) line = selected ? "聯想詞" : "聯想詞・按 ↓ 選擇";
        const auto add = [&](const std::string &part) {
            if (!part.empty()) line += (line.empty() ? "" : "　") + part;
        };
        if (const auto pages = number(*model, "page_count"); pages > 1)
            add(std::to_string(number(*model, "page") + 1) + "/" + std::to_string(pages));
        const auto notice = text(*model, "notice");
        add(notice.empty() ? text(*model, "typed") : notice);
        if (line.empty()) ibus_engine_hide_auxiliary_text(engine_);
        else ibus_engine_update_auxiliary_text(engine_, plain(line), TRUE);
        const auto rows = model->find("rows");
        if (rows == model->end() || !rows->is_array() || rows->empty()) return ibus_engine_hide_lookup_table(engine_);
        // IBus shows at most 16 on a page; the host's pages have at most 10.
        const guint size = static_cast<guint>(std::min<size_t>(rows->size(), 16));
        IBusLookupTable *table = ibus_lookup_table_new(size, static_cast<guint>(selected.value_or(0)) % size, selected.has_value(), FALSE);
        const bool horizontal = panel.contains("style") && panel["style"].is_object() && text(panel["style"], "layout") == "horizontal";
        ibus_lookup_table_set_orientation(table, horizontal ? IBUS_ORIENTATION_HORIZONTAL : IBUS_ORIENTATION_VERTICAL);
        guint count = 0;
        for (const auto &row : *rows) {
            if (count == size) break;
            const auto value = row.is_object() ? text(row, "text") : std::string();
            const auto note = row.is_object() ? text(row, "annotation") : std::string();
            IBusText *candidate = plain(note.empty() ? value : value + "  " + note);
            if (!note.empty())
                ibus_text_append_attribute(candidate, IBUS_ATTR_TYPE_FOREGROUND, 0x808080, characters(value), -1);
            ibus_lookup_table_append_candidate(table, candidate);
            ibus_lookup_table_set_label(table, count++, plain(row.is_object() ? text(row, "key") : std::string()));
        }
        ibus_engine_update_lookup_table(engine_, table, TRUE);
    }
    // The 中/英 badge (「中英提示」).
    void toast(const std::string &badge) {
        stopToast();
        ibus_engine_update_auxiliary_text(engine_, plain(badge), TRUE);
        toast_ = g_timeout_add(800, [](gpointer data) -> gboolean {
            auto *self = static_cast<Session *>(data);
            self->toast_ = 0;
            ibus_engine_hide_auxiliary_text(self->engine_);
            return G_SOURCE_REMOVE;
        }, this);
    }
    IBusProperty *item(const char *key, IBusPropType type, const std::string &label, bool checked) const {
        IBusProperty *result = ibus_property_new(key, type, plain(label), nullptr, nullptr, TRUE, TRUE,
            checked ? PROP_STATE_CHECKED : PROP_STATE_UNCHECKED, nullptr);
        // GNOME shows the symbol of 「InputMode」 in the top bar.
        if (std::string_view(key) == "InputMode")
            ibus_property_set_symbol(result, plain(english_ ? "英" : simplified_ ? "简" : "中"));
        return result;
    }
    std::array<IBusProperty *, 4> quickItems() const {
        return {item("InputMode", PROP_TYPE_TOGGLE, "英文", english_), item("half-width", PROP_TYPE_TOGGLE, "半形標點", !fullWidth_),
            item("simplified", PROP_TYPE_TOGGLE, "簡體", simplified_),
            item("pause-learning", PROP_TYPE_TOGGLE, "暫停學習", learningPaused_)};
    }
    void registerProperties() {
        IBusPropList *list = ibus_prop_list_new();
        for (auto *property : quickItems()) ibus_prop_list_append(list, property);
        ibus_prop_list_append(list, item("separator", PROP_TYPE_SEPARATOR, "", false));
        for (const auto &entry : menu) ibus_prop_list_append(list, item(entry.key, PROP_TYPE_NORMAL, entry.label, false));
        ibus_engine_register_properties(engine_, list);
    }
    void updateProperties() {
        for (auto *property : quickItems()) ibus_engine_update_property(engine_, property);
    }
    void showSettings(const char *place) {
        nlohmann::json fields = nlohmann::json::object();
        if (place) fields["place"] = place;
        if (!broker_.connected() && !broker_.connect()) { Broker::launchHost(); return; }
        broker_.request("settings", "show-settings", fields);
        watch();
    }
    // The host never writes unasked: the connection becoming readable means it ended.
    void watch() {
        if (!broker_.connected()) return unwatch();
        if (hangup_ && watched_ == broker_.generation()) return;
        unwatch();
        watched_ = broker_.generation();
        hangup_ = g_unix_fd_add(broker_.fd(), static_cast<GIOCondition>(G_IO_IN | G_IO_HUP | G_IO_ERR),
            [](gint, GIOCondition, gpointer data) -> gboolean {
                auto *self = static_cast<Session *>(data);
                self->hangup_ = 0;
                self->broker_.disconnect();
                self->recover();
                return G_SOURCE_REMOVE;
            }, this);
    }
    void unwatch() { if (hangup_) g_source_remove(std::exchange(hangup_, 0)); }

    IBusEngine *engine_;
    Broker broker_;
    std::string context_, preedit_, app_;
    std::string shown_; // composition() of the last reply
    std::array<int, 4> rect_{};
    std::set<guint> pressed_;
    bool focused_ = false, secure_ = false, private_ = false, capsSynced_ = false, activated_ = false, drawsPanel_;
    bool english_ = false, simplified_ = false, learningPaused_ = false, fullWidth_ = true;
    guint poll_ = 0, toast_ = 0, hangup_ = 0;
    uint64_t watched_ = 0;
};
}
}

using zhuyintype::Session;
struct ZtEngine { IBusEngine parent; Session *session; };
struct ZtEngineClass { IBusEngineClass parent; };
G_DEFINE_TYPE(ZtEngine, zt_engine, IBUS_TYPE_ENGINE)

static Session &session(IBusEngine *engine) { return *reinterpret_cast<ZtEngine *>(engine)->session; }
static void zt_engine_init(ZtEngine *self) { self->session = new Session(&self->parent); }
static void zt_engine_destroy(IBusObject *object) {
    auto *self = reinterpret_cast<ZtEngine *>(object);
    delete std::exchange(self->session, nullptr);
    IBUS_OBJECT_CLASS(zt_engine_parent_class)->destroy(object);
}
static void zt_engine_class_init(ZtEngineClass *klass) {
    IBUS_OBJECT_CLASS(klass)->destroy = zt_engine_destroy;
    auto *engine = IBUS_ENGINE_CLASS(klass);
    engine->process_key_event = [](IBusEngine *e, guint sym, guint code, guint state) -> gboolean {
        return session(e).key(sym, code, state);
    };
    engine->focus_in = [](IBusEngine *e) { session(e).focusIn(nullptr); };
    engine->focus_out = [](IBusEngine *e) { session(e).focusOut(); };
    engine->focus_in_id = [](IBusEngine *e, const gchar *, const gchar *client) { session(e).focusIn(client); };
    engine->focus_out_id = [](IBusEngine *e, const gchar *) { session(e).focusOut(); };
    engine->enable = [](IBusEngine *e) { session(e).enable(); };
    engine->disable = [](IBusEngine *e) { session(e).disable(); };
    engine->reset = [](IBusEngine *e) { session(e).reset(); };
    engine->set_cursor_location = [](IBusEngine *e, gint x, gint y, gint w, gint h) { session(e).cursor(x, y, w, h); };
    engine->set_content_type = [](IBusEngine *e, guint purpose, guint hints) { session(e).contentType(purpose, hints); };
    engine->page_up = [](IBusEngine *e) { session(e).page(-1); };
    engine->page_down = [](IBusEngine *e) { session(e).page(1); };
    engine->candidate_clicked = [](IBusEngine *e, guint row, guint, guint) { session(e).candidateClicked(row); };
    engine->property_activate = [](IBusEngine *e, const gchar *name, guint) { session(e).property(name); };
}

int main(int argc, char **argv) {
    ibus_init();
    IBusBus *bus = ibus_bus_new();
    if (!ibus_bus_is_connected(bus)) {
        g_printerr("ibus-engine-zhuyintype：IBus 沒有在執行；這個程式由 IBus 啟動。\n");
        return 1;
    }
    g_signal_connect(bus, "disconnected", G_CALLBACK(+[](IBusBus *, gpointer) { ibus_quit(); }), nullptr);
    IBusFactory *factory = ibus_factory_new(ibus_bus_get_connection(bus));
    g_object_ref_sink(factory);
    ibus_factory_add_engine(factory, zhuyintype::engineName, zt_engine_get_type());
    // `has-focus-id` is set when the object is made: focus then says which program it is.
    g_signal_connect(factory, "create-engine", G_CALLBACK(+[](IBusFactory *owner, const gchar *, gpointer) -> IBusEngine * {
        static guint serial = 0;
        gchar *path = g_strdup_printf("/org/freedesktop/IBus/Engine/ZhuyinType/%u", ++serial);
        auto *engine = static_cast<IBusEngine *>(g_object_new(zt_engine_get_type(), "engine-name", zhuyintype::engineName,
            "object-path", path, "connection", ibus_service_get_connection(IBUS_SERVICE(owner)), "has-focus-id", TRUE, nullptr));
        g_free(path);
        return engine;
    }), nullptr);
    if (argc > 1 && std::string_view(argv[1]) == "--ibus" && ibus_bus_request_name(bus, zhuyintype::busName, 0) == 0) return 1;
    ibus_main();
    return 0;
}
