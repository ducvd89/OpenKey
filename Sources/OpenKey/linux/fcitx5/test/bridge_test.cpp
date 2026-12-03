// Types key sequences through the bridge, as fcitx5 would, and checks the text the application ends
// up with: what was committed plus the word still shown as preedit.
#include "bridge.h"
#include <cstdio>
#include <string>

static std::string committed; // text the application has
static std::string preedit;   // word being composed

static void dropLastUtf8Char(std::string& s) {
    while (!s.empty()) {
        unsigned char c = s.back();
        s.pop_back();
        if ((c & 0xC0) != 0x80)
            break;
    }
}

// keys: letters are typed, '<' is Backspace.
static std::string type(const char* keys) {
    committed.clear();
    preedit.clear();
    openkey::flush();
    for (const char* p = keys; *p; p++) {
        bool backspace = *p == '<';
        openkey::Outcome out = backspace ? openkey::feedBackspace() : openkey::feedCharacter((unsigned char)*p);
        committed += out.commit;
        preedit = out.preedit;
        if (!out.handled) { // the key goes on to the application
            if (backspace)
                dropLastUtf8Char(committed);
            else
                committed += *p;
        }
    }
    return committed + preedit;
}

static int failures = 0;
static void expect(const char* keys, const char* want) {
    std::string got = type(keys);
    if (got != want) {
        printf("FAIL %-14s want \"%s\" got \"%s\"\n", keys, want, got.c_str());
        failures++;
    }
}

// The same keys through the edit-in-place path: the application text is only ever changed by
// "delete N characters, type this", and must end up the same as with preedit.
static std::string app;   // what the application holds
static std::string shown; // the word the addon has typed into it

static std::string typeInPlace(const char* keys) {
    app.clear();
    shown.clear();
    openkey::flush();
    for (const char* p = keys; *p; p++) {
        bool backspace = *p == '<';
        openkey::Outcome out = backspace ? openkey::feedBackspace() : openkey::feedCharacter((unsigned char)*p);
        openkey::TextEdit edit = openkey::makeEdit(shown, out.commit + out.preedit);
        for (size_t i = 0; i < edit.deleteCount; i++)
            dropLastUtf8Char(app);
        app += edit.insert;
        shown = out.commit.empty() ? out.preedit : std::string();
        if (!out.handled) {
            if (backspace)
                dropLastUtf8Char(app);
            else
                app += *p;
        }
    }
    return app;
}

static void expectSame(const char* keys) {
    std::string a = type(keys), b = typeInPlace(keys);
    if (a != b) {
        printf("FAIL in place %-14s preedit \"%s\" in place \"%s\"\n", keys, a.c_str(), b.c_str());
        failures++;
    }
}

int main() {
    openkey::init();
    openkey::Options o;
    openkey::applyOptions(o);

    expect("vieetj", "việt");
    expect("Vieetj Nam ", "Việt Nam ");
    expect("xin chaof ", "xin chào ");
    expect("tooi ", "tôi ");
    expect("nguoiwf ", "người ");
    expect("ddi ", "đi ");
    expect("hoaf ", "hòa ");
    expect("pass ", "pass ");     // not Vietnamese: the typed keys come back
    expect("data ", "data ");
    expect("vieetj<", "việ");     // Backspace deletes one character
    expect("a<<b", "b");          // Backspace past the word reaches the application
    expect("toi, ban", "toi, ban");

    o.inputType = 1; // VNI
    openkey::applyOptions(o);
    expect("Vie6t5 ", "Việt ");
    expect("to6i ", "tôi ");

    openkey::TextEdit e = openkey::makeEdit("viê", "việ");
    if (e.deleteCount != 1 || e.insert != "ệ") {
        printf("FAIL makeEdit replace\n");
        failures++;
    }
    e = openkey::makeEdit("việ", "việt");
    if (e.deleteCount != 0 || e.insert != "t") {
        printf("FAIL makeEdit append\n");
        failures++;
    }

    o.inputType = 0;
    openkey::applyOptions(o);
    const char* same[] = {"vieetj", "Vieetj Nam ", "xin chaof ", "nguoiwf ", "ddi ", "pass ", "data ",
                          "vieetj<", "a<<b", "toi, ban", "thaanf ", "huowng ", "quoocs gia, "};
    for (const char* keys : same)
        expectSame(keys);

    if (failures == 0)
        printf("bridge: all checks passed\n");
    return failures ? 1 : 0;
}
