#include "ZhuyinType.h"
#include <fcitx/inputcontext.h>
#include <fcitx/inputcontextmanager.h>
#include <fcitx/candidatelist.h>
#include <fcitx/inputpanel.h>
#include <fcitx/userinterfacemanager.h>
#include <iostream>
#include <atomic>
#include <chrono>
#include <algorithm>
#include <cstdlib>
#include <stdexcept>
#include <string_view>
#include <poll.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <thread>
#include <unistd.h>

#define CHECK(x) do { if (!(x)) throw std::runtime_error("check failed at line " + std::to_string(__LINE__)); } while (false)
namespace {
class TestInstance final : public fcitx::Instance {
public:
    TestInstance(int argc, char **argv) : Instance(argc, argv) { initialize(); }
};
class Client final : public fcitx::InputContext {
public:
    std::vector<std::string> commits;
    explicit Client(fcitx::InputContextManager &manager) : InputContext(manager,"zt-broker-test") {
        created(); setCapabilityFlags(fcitx::CapabilityFlag::Preedit); focusIn();
    }
    ~Client() override { destroy(); }
    const char *frontend() const override { return "zhuyintype-test"; }
    std::string preedit() { return inputPanel().clientPreedit().toString(); }
private:
    void commitStringImpl(const std::string &text) override { commits.push_back(text); }
    void deleteSurroundingTextImpl(int,unsigned int) override { throw std::runtime_error("unexpected surrounding text access"); }
    void forwardKeyImpl(const fcitx::ForwardKeyEvent &) override {}
    void updatePreeditImpl() override {}
};
sockaddr_un address(const std::string &path) {
    sockaddr_un result{};
    result.sun_family = AF_UNIX;
    if (path.size() >= sizeof(result.sun_path)) throw std::runtime_error("socket path too long");
    std::copy(path.begin(), path.end(), result.sun_path);
    return result;
}
// Between the addon and the real host: holds back each reply for `delay` ms, as a busy computer does.
class SlowHost {
public:
    std::string path = "/tmp/zt-slow-host-" + std::to_string(getpid());
    std::atomic<int> delay{0};
    explicit SlowHost(std::string host) : host_(std::move(host)), listener_(socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0)) {
        const auto name = address(path);
        unlink(path.c_str());
        CHECK(bind(listener_, reinterpret_cast<const sockaddr *>(&name), sizeof(name)) == 0);
        CHECK(listen(listener_, 4) == 0);
        worker_ = std::thread([this] { serve(); });
    }
    ~SlowHost() { stop_ = true; worker_.join(); close(listener_); unlink(path.c_str()); }
private:
    bool readable(int fd) { pollfd p{fd, POLLIN, 0}; return ::poll(&p, 1, 5) > 0; }
    static bool forward(int from, int to) {
        char buffer[65536];
        const auto n = recv(from, buffer, sizeof(buffer), 0);
        return n > 0 && send(to, buffer, static_cast<size_t>(n), MSG_NOSIGNAL) == n;
    }
    void serve() {
        while (!stop_) {
            if (!readable(listener_)) continue;
            const int addon = accept(listener_, nullptr, nullptr);
            const int host = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
            const auto name = address(host_);
            bool open = connect(host, reinterpret_cast<const sockaddr *>(&name), sizeof(name)) == 0;
            while (open && !stop_) {
                if (readable(addon)) open = forward(addon, host);
                if (open && readable(host)) {
                    std::this_thread::sleep_for(std::chrono::milliseconds(delay));
                    open = forward(host, addon);
                }
            }
            close(host);
            close(addon);
        }
    }
    std::string host_;
    int listener_;
    std::atomic<bool> stop_{false};
    std::thread worker_;
};
}
int main(int argc, char **argv) {
    // A legacy setting must not show a list after Enter or interfere with automatic mixed typing.
    const bool mixedUpgrade = argc > 1 && std::string_view(argv[1]) == "mixed-upgrade";
    // `picker`: only the 符號與 Emoji checks, in Fcitx's own list (a Wayland session).
    const bool pickerOnly = argc > 1 && std::string_view(argv[1]) == "picker";
    // `slow`: only what happens to a key whose reply is late.
    const bool slowOnly = argc > 1 && std::string_view(argv[1]) == "slow";
    try {
        {
            zhuyintype::Broker broker;
            CHECK(broker.connect());
            CHECK(broker.request("no-inline-presentation", "focus", {{"secure",false}, {"inlinePreedit",false}}));
            const auto response = broker.request("no-inline-presentation", "key", {{"secure",false}, {"key",'S'},
                {"modifiers",0}, {"release",false}, {"repeat",false}});
            CHECK(response && !(*response)["preedit"].get<std::string>().empty());
            CHECK((*response)["candidates"].get<bool>()); // Real Qt popup owns composition-only presentation.
            CHECK(broker.request("no-inline-presentation", "reset"));
            CHECK(broker.request("no-inline-presentation", "blur"));
        }
        char name[]="native-test", disable[]="--disable=all";
        char *args[]={name,disable,nullptr};
        TestInstance instance(2,args);
        zhuyintype::ZhuyinType addon(instance);
        Client a(instance.inputContextManager());
        Client b(instance.inputContextManager());
        fcitx::InputMethodEntry entry{"zhuyintype","ZhuyinType","zh_TW","zhuyintype"};
        const auto activate=[&](Client &ic) { ic.focusIn(); fcitx::FocusInEvent e(&ic); addon.activate(entry,e); };
        const auto key=[&](Client &ic,fcitx::KeySym sym,bool release=false,fcitx::KeyStates mods=fcitx::KeyStates()) {
            fcitx::KeyEvent e(&ic,fcitx::Key(sym,mods),release); addon.keyEvent(entry,e); return e.accepted();
        };
        const auto type=[&](Client &ic,std::string_view s) {
            for(char c:s) if (!key(ic,static_cast<fcitx::KeySym>(c)))
                throw std::runtime_error("key '" + std::string(1,c) + "' of \"" + std::string(s) + "\" was not accepted");
        };
        if (slowOnly) {
            SlowHost slow(std::getenv("ZT_IME_SOCKET"));
            setenv("ZT_IME_SOCKET", slow.path.c_str(), 1);
            Client c(instance.inputContextManager());
            activate(c);
            // The tone converts, the slowest key: a late reply is still the reply, and 3 is ˇ, not a digit.
            type(c,"su");
            const auto symbols = c.preedit();
            slow.delay = 300;
            CHECK(key(c,FcitxKey_3));
            CHECK(c.preedit() == "你" && c.commits.empty());
            slow.delay = 0;
            CHECK(key(c,FcitxKey_Return));
            CHECK(c.commits == std::vector<std::string>{"你"});
            // No reply at all: the field keeps the symbols it showed, and the tone does not follow them as "3".
            type(c,"su");
            slow.delay = 1500;
            const auto start = std::chrono::steady_clock::now();
            CHECK(key(c,FcitxKey_3));
            CHECK(c.commits.size() == 2 && c.commits.back() == symbols && c.preedit().empty());
            // Until the host has had a moment, keys go to the application at once instead of waiting again.
            CHECK(!key(c,FcitxKey_a));
            CHECK(std::chrono::steady_clock::now() - start < std::chrono::milliseconds(1300));
            slow.delay = 0;
            std::this_thread::sleep_for(std::chrono::milliseconds(1600));
            type(c,"su3");
            CHECK(c.preedit() == "你");
            CHECK(key(c,FcitxKey_Return));
            std::cout << "PASS real host broker: late replies keep the composition, a lost tone key is not a digit\n";
            return 0;
        }
        if (mixedUpgrade) {
            setenv("ZT_FCITX_PANEL", "1", 1);
            Client c(instance.inputContextManager());
            activate(c);
            type(c,"su3cl3");
            CHECK(key(c,FcitxKey_Return));
            CHECK(c.commits == std::vector<std::string>{"你好"});
            CHECK(c.preedit().empty() && !c.inputPanel().candidateList());
            // No composition: the second Return belongs to the application.
            CHECK(!key(c,FcitxKey_Return));
            CHECK(c.commits.size() == 1);
            type(c,"su3apisu3");
            CHECK(c.preedit() == "你api你");
            CHECK(key(c,FcitxKey_Return));
            CHECK(c.commits.size() == 2 && c.commits.back() == "你api你");
            CHECK(!c.inputPanel().candidateList());
            // The ordinary list on an English spelling must offer the whole span, not the final letter.
            type(c,"api");
            CHECK(key(c,FcitxKey_Down));
            const auto list = c.inputPanel().candidateList();
            CHECK(list && list->size() >= 2);
            CHECK(list->candidate(0).text().toString() == "api");
            CHECK(list->candidate(1).text().toString() == "ㄇㄣㄛ");
            CHECK(key(c,FcitxKey_2));
            CHECK(c.preedit() == "ㄇㄣㄛ");
            CHECK(key(c,FcitxKey_Return));
            CHECK(c.commits.size() == 3 && c.commits.back() == "ㄇㄣㄛ");
            // The keypad picks from the open list, too.
            type(c,"api");
            CHECK(key(c,FcitxKey_Down));
            const auto rows = c.inputPanel().candidateList();
            CHECK(rows && rows->size() >= 2);
            const auto second = rows->candidate(1).text().toString();
            CHECK(key(c,FcitxKey_KP_2));
            CHECK(c.preedit() == second && c.commits.size() == 3);
            // With no list it sends the visible text first, then leaves the original key to the app.
            const auto visible = c.preedit();
            CHECK(!visible.empty() && !c.inputPanel().candidateList());
            CHECK(!key(c,FcitxKey_KP_2));
            CHECK(c.commits.size() == 4 && c.commits.back() == visible);
            CHECK(c.preedit().empty() && !c.inputPanel().candidateList());
            CHECK(!key(c,FcitxKey_KP_Decimal));
            CHECK(!key(c,FcitxKey_KP_0));
            CHECK(c.commits.size() == 4 && c.preedit().empty());
            // Control-period must keep the number and end the sentence even at half width.
            CHECK(key(c,FcitxKey_space,false,fcitx::KeyState::Shift));
            type(c,"20");
            CHECK(key(c,FcitxKey_period,false,fcitx::KeyState::Ctrl));
            CHECK(c.preedit() == "20。");
            CHECK(key(c,FcitxKey_Return));
            CHECK(c.commits.size() == 5 && c.commits.back() == "20。");
            unsetenv("ZT_FCITX_PANEL");
            std::cout << "PASS real host broker: automatic mixed typing, recovery and Enter after upgrade\n";
            return 0;
        }
        if (pickerOnly) {
            // 符號與 Emoji in Fcitx's list: it opens on the search, which takes every typing key, digits included
            // (ㄞˋ is 9 4): no key labels until ↓ moves into the grid, where 2 sends the second symbol.
            setenv("ZT_FCITX_PANEL", "1", 1);
            Client c(instance.inputContextManager());
            activate(c);
            CHECK(key(c,FcitxKey_slash,false,fcitx::KeyStates{fcitx::KeyState::Ctrl,fcitx::KeyState::Shift}));
            CHECK(c.inputPanel().candidateList());
            CHECK(key(c,FcitxKey_9)); CHECK(key(c,FcitxKey_4));
            CHECK(c.commits.empty() && c.preedit().empty());
            const auto searched = c.inputPanel().candidateList();
            CHECK(searched && searched->size() >= 2);
            for (int i = 0; i < searched->size(); ++i) CHECK(searched->label(i).toString().empty());
            const auto second = searched->candidate(1).text().toString();
            CHECK(c.inputPanel().auxDown().toString().find("ㄞˋ") != std::string::npos);
            CHECK(key(c,FcitxKey_Down));
            const auto grid = c.inputPanel().candidateList();
            CHECK(grid && grid->label(1).toString() == "2. ");
            CHECK(key(c,FcitxKey_2)); CHECK(!c.commits.empty() && c.commits.back() == second);
            CHECK(!c.inputPanel().candidateList());
            unsetenv("ZT_FCITX_PANEL");
            std::cout << "PASS real host broker: 符號與 Emoji in Fcitx's list (digits search, ↓ then 2 inserts)\n";
            return 0;
        }
        const std::string endpoint = std::getenv("ZT_IME_SOCKET");
        setenv("ZT_IME_SOCKET", "/tmp/zhuyintype-missing-test-endpoint", 1);
        const auto before = std::chrono::steady_clock::now();
        activate(a);
        CHECK(!key(a,FcitxKey_s));
        CHECK(std::chrono::steady_clock::now() - before < std::chrono::milliseconds(200));
        CHECK(a.preedit().empty()); CHECK(a.commits.empty());
        setenv("ZT_IME_SOCKET", endpoint.c_str(), 1);
        type(a,"su3cl3"); // next key reconnects without reloading the addon

        CHECK(a.preedit()=="你好");
        CHECK(a.inputPanel().clientPreedit().cursor()==6);
        CHECK(!a.inputPanel().candidateList());
        CHECK(key(a,FcitxKey_Return));
        CHECK(a.commits==std::vector<std::string>{"你好"});
        CHECK(a.preedit().empty());
        type(a,"su3");
        fcitx::InputContextEvent reset(&a,fcitx::EventType::InputContextReset); addon.reset(entry,reset);
        CHECK(a.preedit().empty()); CHECK(a.commits.size()==1);
        type(a,"su3");
        activate(b); // adapter must blur a before focusing b even if deactivate was omitted
        CHECK(a.commits.size()==2); CHECK(a.commits.back()=="你"); CHECK(b.commits.empty());
        type(b,"cl3"); CHECK(b.preedit()=="好");
        b.setCapabilityFlags(fcitx::CapabilityFlags{fcitx::CapabilityFlag::Preedit,fcitx::CapabilityFlag::Password});
        CHECK(b.preedit().empty()); CHECK(!key(b,FcitxKey_s)); CHECK(b.commits.empty());
        CHECK(!key(b,FcitxKey_Caps_Lock)); // Protected fields never serialize actual keys.
        b.setCapabilityFlags(fcitx::CapabilityFlag::Preedit);
        CHECK(!key(b,FcitxKey_s,false,fcitx::KeyState::CapsLock));
        CHECK(b.preedit().empty()); CHECK(b.commits.empty());
        CHECK(!key(b,FcitxKey_Caps_Lock,false,fcitx::KeyState::CapsLock));
        CHECK(!key(b,FcitxKey_Caps_Lock,true));
        type(b,"su3");
        // Focus leaving: Fcitx (or the application's module) commits the composition the field shows, so the addon
        // does not send it again (it would be typed twice, or into the field focus moved to).
        CHECK(b.preedit()=="你");
        fcitx::FocusOutEvent blur(&b); addon.deactivate(entry,blur);
        CHECK(b.commits.empty());
        // Switching to another input method: nothing else commits, so the addon does.
        activate(b);
        type(b,"su3");
        fcitx::InputContextSwitchInputMethodEvent switched(fcitx::InputMethodSwitchedReason::Trigger, "zhuyintype", &b);
        addon.deactivate(entry,switched);
        CHECK(b.commits==std::vector<std::string>{"你"});
        // A private field (Sensitive: a private window) types Chinese; only learning and 前文 stop.
        activate(b);
        b.setCapabilityFlags(fcitx::CapabilityFlags{fcitx::CapabilityFlag::Preedit,fcitx::CapabilityFlag::Sensitive});
        type(b,"cl3"); CHECK(b.preedit()=="好");
        CHECK(key(b,FcitxKey_Return)); CHECK(b.commits.back()=="好");
        b.setCapabilityFlags(fcitx::CapabilityFlag::Preedit);
        fcitx::FocusOutEvent leavePrivate(&b); addon.deactivate(entry,leavePrivate);
        activate(a);
        // A short Shift tap is handled by the shared controller, including releases.
        CHECK(!key(a,FcitxKey_Shift_L,false,fcitx::KeyState::Shift));
        CHECK(!key(a,FcitxKey_Shift_L,true));
        CHECK(!key(a,FcitxKey_s)); CHECK(a.preedit().empty());
        CHECK(!key(a,FcitxKey_Shift_L,false,fcitx::KeyState::Shift));
        CHECK(!key(a,FcitxKey_Shift_L,true));
        type(a,"su3"); CHECK(!key(a,FcitxKey_c,false,fcitx::KeyState::Ctrl));
        CHECK(a.preedit().empty()); CHECK(a.commits.size()==3);
        a.setCapabilityFlags(fcitx::CapabilityFlags());
        activate(a);
        type(a,"su3cl3");
        CHECK(a.preedit().empty()); CHECK(a.inputPanel().preedit().empty()); CHECK(!a.inputPanel().candidateList());
        CHECK(key(a,FcitxKey_Return)); CHECK(a.commits.back()=="你好");
        // Without inline composition the field shows nothing that Fcitx could commit on focus out: the addon does.
        type(a,"su3");
        const auto beforeFocusOut = a.commits.size();
        fcitx::FocusOutEvent leaveNoInline(&a); addon.deactivate(entry,leaveNoInline);
        CHECK(a.commits.size()==beforeFocusOut+1); CHECK(a.commits.back()=="你");
        activate(a);
        a.setCapabilityFlags(fcitx::CapabilityFlag::Preedit);
        type(a,"su3"); CHECK(!a.preedit().empty());
        a.setCapabilityFlags(fcitx::CapabilityFlags());
        CHECK(a.preedit().empty()); CHECK(a.inputPanel().preedit().empty());
        CHECK(key(a,FcitxKey_Return)); CHECK(a.commits.back()=="你");
        a.setCapabilityFlags(fcitx::CapabilityFlag::Preedit);
        activate(a);
        CHECK(!key(a,FcitxKey_s,false,fcitx::KeyState::CapsLock));
        CHECK(a.preedit().empty());
        CHECK(!key(a,FcitxKey_Caps_Lock,false,fcitx::KeyState::CapsLock));
        CHECK(!key(a,FcitxKey_Caps_Lock,true));
        type(a,"su3");
        addon.reset(entry,reset);
        std::vector<double> timings;
        for (int i=0;i<200;++i) {
            const auto start=std::chrono::steady_clock::now();
            CHECK(!key(a,FcitxKey_Control_L));
            timings.push_back(std::chrono::duration<double,std::milli>(std::chrono::steady_clock::now()-start).count());
        }
        std::sort(timings.begin(),timings.end());
        std::cout << "Broker Fcitx key roundtrip ms (200 modifier presses): p50=" << timings[99]
            << " p95=" << timings[189] << " p99=" << timings[197] << '\n';
        {
            // The Linux/Windows keys (DESIGN.md §2.1): Ctrl+← moves in the composition and Ctrl+⌫ deletes a word; the
            // Alt keys of 0.7.1 are no command's now, so Alt+← sends the composition and goes to the application.
            type(a,"su3cl3");
            const auto typed=a.preedit();
            CHECK(key(a,FcitxKey_Left,false,fcitx::KeyState::Ctrl)); CHECK(a.preedit()==typed);
            CHECK(key(a,FcitxKey_Right,false,fcitx::KeyState::Ctrl));
            CHECK(key(a,FcitxKey_BackSpace,false,fcitx::KeyState::Ctrl)); CHECK(a.preedit().size()<typed.size());
            const auto sent=a.commits.size();
            type(a,"su3");
            CHECK(!key(a,FcitxKey_Left,false,fcitx::KeyState::Alt));
            CHECK(a.commits.size()==sent+1); CHECK(a.preedit().empty());
        }
        const auto deliveredBeforeDestroy = a.commits.size();
        {
            Client destroyed(instance.inputContextManager());
            activate(destroyed);
            type(destroyed,"su3");
        }
        activate(a);
        CHECK(a.preedit().empty()); CHECK(a.commits.size()==deliveredBeforeDestroy);
        {
            // 快速設定 in the input method's menu (IPC `quick`): check items that follow the host, and 简 for 簡體.
            auto &ui = instance.userInterfaceManager();
            const auto item = [&](const char *name) { auto *action = ui.lookupAction(name); CHECK(action); return action; };
            CHECK(addon.subModeLabelImpl(entry,a) == "中");
            CHECK(!item("zhuyintype-quick-simplified")->isChecked(&a));
            item("zhuyintype-quick-simplified")->activate(&a);
            CHECK(item("zhuyintype-quick-simplified")->isChecked(&a));
            CHECK(addon.subModeLabelImpl(entry,a) == "简");
            item("zhuyintype-quick-pause-learning")->activate(&a);
            CHECK(item("zhuyintype-quick-pause-learning")->isChecked(&a));
            CHECK(addon.subMode(entry,a) == "簡體中文（暫停學習）");
            item("zhuyintype-quick-half-width")->activate(&a);
            CHECK(item("zhuyintype-quick-half-width")->isChecked(&a));
            item("zhuyintype-quick-english")->activate(&a);
            CHECK(item("zhuyintype-quick-english")->isChecked(&a) && addon.subModeLabelImpl(entry,a) == "英");
            for (const char *name : {"zhuyintype-quick-english", "zhuyintype-quick-half-width",
                     "zhuyintype-quick-simplified", "zhuyintype-quick-pause-learning"}) {
                item(name)->activate(&a);
                CHECK(!item(name)->isChecked(&a));
            }
            CHECK(addon.subModeLabelImpl(entry,a) == "中" && addon.subMode(entry,a) == "中文");
            CHECK(ui.lookupAction("zhuyintype-quick-separator")->isSeparator());
        }
        {
            // Fcitx draws the list (a Wayland session): the host's list becomes Fcitx's candidate list, and a click
            // in it picks through the host.
            setenv("ZT_FCITX_PANEL", "1", 1);
            Client drawn(instance.inputContextManager());
            activate(drawn);
            type(drawn,"su3");
            CHECK(!drawn.inputPanel().candidateList());
            CHECK(key(drawn,FcitxKey_Down));
            const auto list = drawn.inputPanel().candidateList();
            CHECK(list && list->size() >= 2 && list->cursorIndex() == 0);
            CHECK(list->label(0).toString() == "1. ");
            int other = -1;
            for (int i = 0; i < list->size(); ++i) if (list->candidate(i).text().toString() == "妳") other = i;
            CHECK(other > 0);
            list->candidate(other).select(&drawn);
            CHECK(drawn.preedit() == "妳"); CHECK(!drawn.inputPanel().candidateList());
            CHECK(key(drawn,FcitxKey_Return)); CHECK(drawn.commits == std::vector<std::string>{"妳"});
            // The 中/英 badge goes to Fcitx too (a short Shift tap).
            CHECK(!key(drawn,FcitxKey_Shift_L,false,fcitx::KeyState::Shift));
            CHECK(!key(drawn,FcitxKey_Shift_L,true));
            unsetenv("ZT_FCITX_PANEL");
        }
        std::cout << "PASS real host broker: Fcitx preedit/commit, reset, focus isolation, secure transition, Shift release, shortcuts, quick settings\n";
    } catch(const std::exception &e) { std::cerr << e.what() << '\n'; return 1; }
}
