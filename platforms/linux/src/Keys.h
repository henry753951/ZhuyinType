#pragma once
#include <nlohmann/json.hpp>
#include <cstdint>
#include <optional>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

// What the Fcitx 5 addon and the IBus engine share; neither framework is included here.
namespace zhuyintype {
struct BrokerKey { int key; int modifiers; int shiftSide; };
// An X keysym and the Qt modifier flags held with it (IPC.md `key`); the numeric keypad's flag is added here.
std::optional<BrokerKey> translateKey(uint32_t sym, int modifiers);
bool validUtf8(std::string_view text);
// 前文 (IPC.md): up to 255 characters of `text` before `cursor` (counted in characters).
std::string beforeCursor(std::string_view text, size_t cursor);
// 選取的字加入自訂詞 (IPC `selection`): `text` cut at 32 UTF-16 units.
std::string selectionText(std::string_view text);
// Fields of the host's replies; left out by older hosts, ignored when malformed.
std::vector<std::pair<size_t, size_t>> ranges(const nlohmann::json &response, const char *key);
std::optional<size_t> index(const nlohmann::json &response, const char *key);
std::string text(const nlohmann::json &object, const char *key);
size_t number(const nlohmann::json &object, const char *key);
bool flag(const nlohmann::json &object, const char *key, bool fallback);
// The composition a reply shows, with its cursor and marks: a `poll` that brings the same one redraws nothing.
std::string composition(const nlohmann::json &response);
// Broker offsets are UTF-16 units; the result is a UTF-8 byte offset.
std::optional<int> cursorBytes(std::string_view text, size_t utf16Offset);
// How the composition is marked (IPC.md): every word underlined, the word the candidate list replaces (`focus`)
// highlighted, the word ↓ would change (`target`) in bold; `corrected`: shown through an automatic correction
// (`corrections`, 「標示自動修正」).
enum class Mark { Word, Focus, Target };
struct PreeditPart { std::string text; Mark mark; bool corrected = false; };
// The preedit cut at the words' UTF-16 `clauses`; the whole of it as one word when they do not fit it.  The parts
// are cut again at the UTF-16 `corrections` (left out when they do not fit).
// What of the host's `commit` is still to be sent when `delivered` (the composition shown in the field) was already
// committed there: the text committed before it (a mouse pick the field has not received yet), or nothing when the
// host's text ends differently (the field keeps the text the user saw).
std::string_view undelivered(std::string_view commit, std::string_view delivered);
std::vector<PreeditPart> preeditParts(std::string_view preedit, const std::vector<std::pair<size_t, size_t>> &clauses,
                                      std::optional<size_t> focus, std::optional<size_t> target,
                                      const std::vector<std::pair<size_t, size_t>> &corrections = {});
}
