//
//  bridge.h
//  OpenKey for Linux (fcitx5)
//
//  The only place that touches the OpenKey engine. It keeps the word being typed as a preedit
//  string and applies the engine's "delete N characters, type these" answers to it, the same way
//  the engine tests keep a simulated text field. It includes nothing from fcitx so that the
//  engine's headers (macros, using-directives) never meet fcitx's.
//
#ifndef OPENKEY_FCITX5_BRIDGE_H
#define OPENKEY_FCITX5_BRIDGE_H

#include <cstdint>
#include <string>

namespace openkey {

struct Options {
    int inputType = 0; // 0 Telex, 1 VNI, 2 Simple Telex 1, 3 Simple Telex 2
    bool modernOrthography = false;
    bool freeMark = false;
    bool checkSpelling = true;
    bool restoreWrongSpelling = true;
    bool englishContext = false;
    bool quickTelex = false;
    bool allowConsonantZFWJ = false;
    bool upperCaseFirstChar = false;
    bool quickStartConsonant = false;
    bool quickEndConsonant = false;
    bool useMacro = true;
    bool autoCapsMacro = false;
};

struct Outcome {
    bool handled = false;   // the key was consumed, do not let the application see it
    std::string commit;     // text to send to the application, UTF-8
    std::string preedit;    // the word still being composed, UTF-8
};

// What it takes to turn the text an application already has into another text: delete the last
// `deleteCount` characters, then type `insert`. Both strings are UTF-8.
struct TextEdit {
    size_t deleteCount = 0;
    std::string insert;
};
TextEdit makeEdit(const std::string& shown, const std::string& target);

void init();
void applyOptions(const Options& options);
// Reads lines "abbreviation:expansion". Missing file means no macros.
void loadMacros(const std::string& path);

// A key that types the character `unicode`.
Outcome feedCharacter(uint32_t unicode);
// The Backspace key.
Outcome feedBackspace();
// End the current word (focus change, arrow key, shortcut...): everything composed is committed.
Outcome flush();

} // namespace openkey

#endif
