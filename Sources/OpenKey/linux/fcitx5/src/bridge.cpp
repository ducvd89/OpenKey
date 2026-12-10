//
//  bridge.cpp
//  OpenKey for Linux (fcitx5)
//
#include "bridge.h"

#include "Engine.h"
#include "Macro.h"
#include "Vietnamese.h"

#include <fstream>

// Settings the host application owns (see engine/tests/engine_test.cpp for the full list).
int vLanguage = 1;
int vInputType = 0;
int vFreeMark = 0;
int vCodeTable = 0;
int vSwitchKeyStatus = 0;
int vCheckSpelling = 1;
int vUseModernOrthography = 0;
int vQuickTelex = 0;
int vRestoreIfWrongSpelling = 1;
int vFixRecommendBrowser = 0;
int vUseMacro = 1;
int vUseMacroInEnglishMode = 0;
int vAutoCapsMacro = 0;
int vUseSmartSwitchKey = 0;
int vUpperCaseFirstChar = 0;
int vTempOffSpelling = 0;
int vAllowConsonantZFWJ = 0;
int vQuickStartConsonant = 0;
int vQuickEndConsonant = 0;
int vRememberCode = 0;
int vOtherLanguage = 0;
int vTempOffOpenKey = 0;

namespace openkey {

namespace {

vKeyHookState* state = nullptr;
std::u32string word; // what the user sees as the preedit

void appendUtf8(std::string& out, uint32_t c) {
    if (c < 0x80) {
        out += (char)c;
    } else if (c < 0x800) {
        out += (char)(0xC0 | (c >> 6));
        out += (char)(0x80 | (c & 0x3F));
    } else if (c < 0x10000) {
        out += (char)(0xE0 | (c >> 12));
        out += (char)(0x80 | ((c >> 6) & 0x3F));
        out += (char)(0x80 | (c & 0x3F));
    } else {
        out += (char)(0xF0 | (c >> 18));
        out += (char)(0x80 | ((c >> 12) & 0x3F));
        out += (char)(0x80 | ((c >> 6) & 0x3F));
        out += (char)(0x80 | (c & 0x3F));
    }
}

std::string toUtf8(const std::u32string& text) {
    std::string out;
    for (size_t i = 0; i < text.size(); i++)
        appendUtf8(out, text[i]);
    return out;
}

std::u32string fromUtf8(const std::string& text) {
    std::u32string out;
    for (size_t i = 0; i < text.size();) {
        unsigned char c = text[i];
        int extra = c >= 0xF0 ? 3 : c >= 0xE0 ? 2 : c >= 0xC0 ? 1 : 0;
        char32_t cp = extra == 0 ? c : (c & (0x3F >> extra));
        for (int k = 1; k <= extra && i + k < text.size(); k++)
            cp = (cp << 6) | ((unsigned char)text[i + k] & 0x3F);
        out += cp;
        i += extra + 1;
    }
    return out;
}

// Same conversion the engine tests use to read the engine's character data (code table 0, Unicode).
char32_t toChar(Uint32 data) {
    if (data & (PURE_CHARACTER_MASK | CHAR_CODE_MASK))
        return (char32_t)(data & CHAR_MASK);
    char32_t c = (char32_t)keyCodeToCharacter(data);
    return c ? c : U'�';
}

void erase(int count) {
    if (count < 0)
        return;
    if ((size_t)count > word.size())
        count = (int)word.size();
    word.erase(word.size() - count);
}

Outcome finish(bool handled, bool commitWord) {
    Outcome out;
    out.handled = handled;
    if (commitWord) {
        out.commit = toUtf8(word);
        word.clear();
    }
    out.preedit = toUtf8(word);
    return out;
}

// Apply what the engine answered to the word. rawChar is what the key types when the engine
// leaves it alone, 0 for keys that type nothing.
Outcome apply(char32_t rawChar) {
    bool commitWord = false;
    switch (state->code) {
        case vDoNothing:
            if (rawChar == 0) {
                // Backspace
                if (!word.empty())
                    word.pop_back();
            } else {
                word += rawChar;
                commitWord = state->extCode == 1; // a word break ends the word
            }
            break;
        case vWillProcess:
        case vRestore:
        case vRestoreAndStartNewSession:
            if (state->backspaceCount > 0 && state->backspaceCount < MAX_BUFF)
                erase(state->backspaceCount);
            if (state->newCharCount <= MAX_BUFF) {
                for (int i = state->newCharCount - 1; i >= 0; i--)
                    word += toChar(state->charData[i]);
            }
            if (state->code != vWillProcess && rawChar)
                word += rawChar;
            if (state->code == vRestoreAndStartNewSession) {
                commitWord = true;
                startNewSession();
            }
            break;
        case vReplaceMaro:
            erase(state->backspaceCount);
            for (size_t i = 0; i < state->macroData.size(); i++)
                word += toChar(state->macroData[i]);
            if (rawChar)
                word += rawChar;
            commitWord = true;
            break;
    }
    return finish(true, commitWord);
}

} // namespace

TextEdit makeEdit(const std::string& shown, const std::string& target) {
    std::u32string a = fromUtf8(shown), b = fromUtf8(target);
    size_t common = 0;
    while (common < a.size() && common < b.size() && a[common] == b[common])
        common++;
    TextEdit edit;
    edit.deleteCount = a.size() - common;
    edit.insert = toUtf8(b.substr(common));
    return edit;
}

void init() {
    state = (vKeyHookState*)vKeyInit();
    initMacroMap((const Byte*)"\0\0", 2);
    startNewSession();
    word.clear();
}

void applyOptions(const Options& o) {
    vLanguage = 1;
    vCodeTable = 0; // always Unicode: the text goes through fcitx, not through key events
    vInputType = o.inputType;
    vUseModernOrthography = o.modernOrthography;
    vFreeMark = o.freeMark;
    vCheckSpelling = o.checkSpelling;
    vRestoreIfWrongSpelling = o.restoreWrongSpelling;
    vEnglishContext = o.englishContext;
    vQuickTelex = o.quickTelex;
    vAllowConsonantZFWJ = o.allowConsonantZFWJ;
    vUpperCaseFirstChar = o.upperCaseFirstChar;
    vQuickStartConsonant = o.quickStartConsonant;
    vQuickEndConsonant = o.quickEndConsonant;
    vUseMacro = o.useMacro;
    vAutoCapsMacro = o.autoCapsMacro;
    vSetCheckSpelling();
}

void loadMacros(const std::string& path) {
    initMacroMap((const Byte*)"\0\0", 2); // clears the table
    std::ifstream file(path.c_str());
    std::string line;
    while (std::getline(file, line)) {
        if (!line.empty() && line.back() == '\r')
            line.pop_back();
        if (line.empty() || line[0] == '#')
            continue;
        size_t pos = line.find(':');
        if (pos == std::string::npos || pos == 0)
            continue;
        std::string name = line.substr(0, pos);
        if (!hasMacro(name))
            addMacro(name, line.substr(pos + 1));
    }
}

Outcome feedCharacter(uint32_t unicode) {
    auto it = _characterMap.find(unicode);
    if (it == _characterMap.end()) {
        // Not a key the engine knows (another layout's letter, a symbol): it ends the word.
        word += (char32_t)unicode;
        Outcome out = finish(true, true);
        startNewSession();
        return out;
    }
    Uint32 code = it->second;
    vKeyHandleEvent(vKeyEvent::Keyboard, vKeyEventState::KeyDown, (Uint16)code,
                    (code & CAPS_MASK) ? 1 : 0, false);
    return apply((char32_t)unicode);
}

Outcome feedBackspace() {
    if (word.empty()) {
        // Nothing of ours to edit: the application deletes, and the engine forgets the old word.
        startNewSession();
        return finish(false, false);
    }
    vKeyHandleEvent(vKeyEvent::Keyboard, vKeyEventState::KeyDown, KEY_DELETE, 0, false);
    return apply(0);
}

Outcome flush() {
    Outcome out = finish(false, true);
    startNewSession();
    return out;
}

} // namespace openkey
