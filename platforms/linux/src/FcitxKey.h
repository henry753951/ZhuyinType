#pragma once
#include "Keys.h"
#include <fcitx-utils/key.h>

namespace zhuyintype {
inline std::optional<BrokerKey> translateKey(fcitx::Key input) {
    using fcitx::KeyState;
    const auto states = input.states();
    int mods = 0;
    if (states.test(KeyState::Shift)) mods |= 0x02000000;
    if (states.test(KeyState::Ctrl)) mods |= 0x04000000;
    if (states.test(KeyState::Alt)) mods |= 0x08000000;
    if (states.test(KeyState::Super) || states.test(KeyState::Meta)) mods |= 0x10000000;
    return translateKey(static_cast<uint32_t>(input.sym()), mods); // Fcitx's key symbols are X keysyms.
}
}
