#include "Keys.h"
#include <algorithm>
#include <limits>
#include <xkbcommon/xkbcommon-keysyms.h>

namespace zhuyintype {
namespace {
size_t utf8Length(unsigned char lead) { return lead < 0x80 ? 1 : lead < 0xE0 ? 2 : lead < 0xF0 ? 3 : 4; }
}
bool validUtf8(std::string_view text) {
    for (size_t at = 0; at < text.size();) {
        const auto lead = static_cast<unsigned char>(text[at]);
        if (lead >= 0x80 && (lead < 0xC2 || lead > 0xF4)) return false;
        const size_t length = utf8Length(lead);
        if (at + length > text.size()) return false;
        for (size_t i = 1; i < length; ++i)
            if ((static_cast<unsigned char>(text[at + i]) & 0xC0) != 0x80) return false;
        // Overlong forms, surrogates and what lies past U+10FFFF differ in the second byte.
        const auto second = length > 1 ? static_cast<unsigned char>(text[at + 1]) : 0;
        if ((lead == 0xE0 && second < 0xA0) || (lead == 0xED && second > 0x9F) || (lead == 0xF0 && second < 0x90) ||
            (lead == 0xF4 && second > 0x8F)) return false;
        at += length;
    }
    return true;
}
std::string beforeCursor(std::string_view text, size_t cursor) {
    // The cursor counts characters; walk the UTF-8 to its byte offset.
    size_t offset = 0;
    for (size_t characters = 0; offset < text.size() && characters < cursor; ++characters) {
        ++offset;
        while (offset < text.size() && (static_cast<unsigned char>(text[offset]) & 0xC0) == 0x80) ++offset;
    }
    size_t start = offset > 765 ? offset - 765 : 0;
    while (start < offset && (static_cast<unsigned char>(text[start]) & 0xC0) == 0x80) ++start;
    return std::string(text.substr(start, offset - start));
}
std::string selectionText(std::string_view text) {
    size_t offset = 0, units = 0;
    while (offset < text.size()) {
        const size_t length = utf8Length(static_cast<unsigned char>(text[offset]));
        const size_t needed = length == 4 ? 2 : 1;
        if (units + needed > 32 || offset + length > text.size()) break;
        units += needed;
        offset += length;
    }
    return std::string(text.substr(0, offset));
}
std::vector<std::pair<size_t, size_t>> ranges(const nlohmann::json &response, const char *key) {
    std::vector<std::pair<size_t, size_t>> result;
    const auto it = response.find(key);
    if (it == response.end() || !it->is_array()) return result;
    for (const auto &clause : *it) {
        if (!clause.is_array() || clause.size() != 2 || !clause[0].is_number_unsigned() ||
            !clause[1].is_number_unsigned()) return {};
        result.emplace_back(clause[0].get<size_t>(), clause[1].get<size_t>());
    }
    return result;
}
std::optional<size_t> index(const nlohmann::json &response, const char *key) {
    const auto it = response.find(key);
    if (it == response.end() || !it->is_number_unsigned()) return std::nullopt;
    return it->get<size_t>();
}
std::string composition(const nlohmann::json &response) {
    auto shown = nlohmann::json::array();
    for (const auto *key : {"preedit", "cursor", "clauses", "focus", "target", "corrections"})
        shown.push_back(response.value(key, nlohmann::json()));
    return shown.dump();
}
std::string text(const nlohmann::json &object, const char *key) {
    const auto it = object.find(key);
    return it != object.end() && it->is_string() && validUtf8(it->get_ref<const std::string &>())
        ? it->get<std::string>() : std::string();
}
size_t number(const nlohmann::json &object, const char *key) {
    const auto it = object.find(key);
    return it != object.end() && it->is_number_unsigned() ? it->get<size_t>() : 0;
}
bool flag(const nlohmann::json &object, const char *key, bool fallback) {
    const auto it = object.find(key);
    return it != object.end() && it->is_boolean() ? it->get<bool>() : fallback;
}
std::optional<BrokerKey> translateKey(uint32_t sym, int mods) {
    if (sym >= XKB_KEY_KP_Space && sym <= XKB_KEY_KP_Equal) mods |= 0x20000000;
    if (sym >= XKB_KEY_KP_0 && sym <= XKB_KEY_KP_9) sym = '0' + sym - XKB_KEY_KP_0;
    switch (sym) {
    case XKB_KEY_KP_Space: sym = XKB_KEY_space; break;
    case XKB_KEY_KP_Add: sym = '+'; break;
    case XKB_KEY_KP_Subtract: sym = '-'; break;
    case XKB_KEY_KP_Multiply: sym = '*'; break;
    case XKB_KEY_KP_Divide: sym = '/'; break;
    case XKB_KEY_KP_Decimal: sym = '.'; break;
    case XKB_KEY_KP_Separator: sym = ','; break;
    case XKB_KEY_KP_Equal: sym = '='; break;
    case XKB_KEY_KP_Tab: sym = XKB_KEY_Tab; break;
    case XKB_KEY_KP_Home: sym = XKB_KEY_Home; break;
    case XKB_KEY_KP_End: sym = XKB_KEY_End; break;
    case XKB_KEY_KP_Left: sym = XKB_KEY_Left; break;
    case XKB_KEY_KP_Right: sym = XKB_KEY_Right; break;
    case XKB_KEY_KP_Up: sym = XKB_KEY_Up; break;
    case XKB_KEY_KP_Down: sym = XKB_KEY_Down; break;
    case XKB_KEY_KP_Page_Up: sym = XKB_KEY_Page_Up; break;
    case XKB_KEY_KP_Page_Down: sym = XKB_KEY_Page_Down; break;
    case XKB_KEY_KP_Insert: sym = XKB_KEY_Insert; break;
    case XKB_KEY_KP_Delete: sym = XKB_KEY_Delete; break;
    default: break;
    }
    if (sym >= 'a' && sym <= 'z') sym -= 'a' - 'A';
    if (sym >= 0x20 && sym <= 0x7e) return BrokerKey{static_cast<int>(sym), mods, 0};
    // Qt public key enum values, without linking Qt into the Fcitx process.
    int key = 0, side = 0;
    switch (sym) {
    case XKB_KEY_Escape: key = 0x01000000; break;
    case XKB_KEY_Tab: key = 0x01000001; break;
    case XKB_KEY_ISO_Left_Tab: key = 0x01000001; mods |= 0x02000000; break;
    case XKB_KEY_BackSpace: key = 0x01000003; break;
    case XKB_KEY_Return: key = 0x01000004; break;
    case XKB_KEY_KP_Enter: key = 0x01000005; break;
    case XKB_KEY_Insert: key = 0x01000006; break;
    case XKB_KEY_Delete: key = 0x01000007; break;
    case XKB_KEY_Pause: key = 0x01000008; break;
    case XKB_KEY_Print: key = 0x01000009; break;
    case XKB_KEY_Home: key = 0x01000010; break;
    case XKB_KEY_End: key = 0x01000011; break;
    case XKB_KEY_Left: key = 0x01000012; break;
    case XKB_KEY_Up: key = 0x01000013; break;
    case XKB_KEY_Right: key = 0x01000014; break;
    case XKB_KEY_Down: key = 0x01000015; break;
    case XKB_KEY_Page_Up: key = 0x01000016; break;
    case XKB_KEY_Page_Down: key = 0x01000017; break;
    case XKB_KEY_Shift_L: key = 0x01000020; side = 1; break;
    case XKB_KEY_Shift_R: key = 0x01000020; side = 2; break;
    case XKB_KEY_Control_L: case XKB_KEY_Control_R: key = 0x01000021; break;
    case XKB_KEY_Meta_L: case XKB_KEY_Meta_R: case XKB_KEY_Super_L: case XKB_KEY_Super_R: key = 0x01000022; break;
    case XKB_KEY_Alt_L: case XKB_KEY_Alt_R: key = 0x01000023; break;
    case XKB_KEY_Caps_Lock: key = 0x01000024; break;
    case XKB_KEY_Num_Lock: key = 0x01000025; break;
    case XKB_KEY_Scroll_Lock: key = 0x01000026; break;
    case XKB_KEY_ISO_Level3_Shift: key = 0x01001103; break;
    default:
        if (sym >= XKB_KEY_F1 && sym <= XKB_KEY_F35) key = 0x01000030 + sym - XKB_KEY_F1;
        else return std::nullopt;
    }
    return BrokerKey{key, mods, side};
}

std::optional<int> cursorBytes(std::string_view text, size_t utf16Offset) {
    if (text.empty()) return utf16Offset == 0 ? std::optional<int>(0) : std::nullopt;
    if (text.size() > static_cast<size_t>(std::numeric_limits<int>::max()) || !validUtf8(text)) return std::nullopt;
    size_t it = 0, units = 0;
    while (it < text.size() && units < utf16Offset) {
        const size_t length = utf8Length(static_cast<unsigned char>(text[it]));
        it += length;
        units += length == 4 ? 2 : 1;
    }
    if (units != utf16Offset) return std::nullopt;
    return static_cast<int>(it);
}
namespace {
// `parts` (which cover `preedit` in order) cut at the byte ranges of `corrections` and marked inside them.
std::vector<PreeditPart> markCorrections(std::string_view preedit, std::vector<PreeditPart> parts,
                                         const std::vector<std::pair<size_t, size_t>> &corrections) {
    std::vector<std::pair<int, int>> ranges;
    int last = 0;
    for (const auto &[first, second] : corrections) {
        const auto start = cursorBytes(preedit, first);
        const auto end = cursorBytes(preedit, second);
        if (!start || !end || *start < last || *end <= *start) return parts;
        ranges.emplace_back(*start, *end);
        last = *end;
    }
    if (ranges.empty()) return parts;
    std::vector<PreeditPart> result;
    int offset = 0;
    for (auto &part : parts) {
        const int partEnd = offset + static_cast<int>(part.text.size());
        int at = offset;
        for (const auto &[start, end] : ranges) {
            if (end <= at || start >= partEnd) continue;
            if (start > at) result.push_back({part.text.substr(at - offset, start - at), part.mark});
            const int cut = std::min(end, partEnd);
            result.push_back({part.text.substr(std::max(start, at) - offset, cut - std::max(start, at)), part.mark, true});
            at = cut;
        }
        if (at < partEnd) result.push_back({part.text.substr(at - offset), part.mark});
        offset = partEnd;
    }
    return result;
}
std::vector<PreeditPart> clauseParts(std::string_view preedit, const std::vector<std::pair<size_t, size_t>> &clauses,
                                     std::optional<size_t> focus, std::optional<size_t> target) {
    std::vector<PreeditPart> parts;
    const std::vector<PreeditPart> whole{{std::string(preedit), Mark::Word}};
    if (preedit.empty()) return {};
    int done = 0;
    for (size_t index = 0; index < clauses.size(); ++index) {
        const auto start = cursorBytes(preedit, clauses[index].first);
        const auto end = cursorBytes(preedit, clauses[index].second);
        if (!start || !end || *start < done || *end <= *start) return whole;
        if (*start > done) parts.push_back({std::string(preedit.substr(done, *start - done)), Mark::Word});
        const Mark mark = focus == index ? Mark::Focus : target == index ? Mark::Target : Mark::Word;
        parts.push_back({std::string(preedit.substr(*start, *end - *start)), mark});
        done = *end;
    }
    if (static_cast<size_t>(done) < preedit.size()) parts.push_back({std::string(preedit.substr(done)), Mark::Word});
    return parts;
}
}

std::vector<PreeditPart> preeditParts(std::string_view preedit, const std::vector<std::pair<size_t, size_t>> &clauses,
                                      std::optional<size_t> focus, std::optional<size_t> target,
                                      const std::vector<std::pair<size_t, size_t>> &corrections) {
    return markCorrections(preedit, clauseParts(preedit, clauses, focus, target), corrections);
}
std::string_view undelivered(std::string_view commit, std::string_view delivered) {
    if (delivered.empty()) return commit;
    if (commit.size() >= delivered.size() && commit.substr(commit.size() - delivered.size()) == delivered)
        return commit.substr(0, commit.size() - delivered.size());
    return {};
}
}
