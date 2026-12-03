//
//  openkey.cpp
//  OpenKey for Linux: fcitx5 input method addon
//
//  Every key goes to the OpenKey engine through bridge.cpp. The word being typed is shown as the
//  preedit text and committed when it ends. Switching between Vietnamese and English is fcitx5's
//  own input method switch (Ctrl+Space by default).
//
#include "bridge.h"

#include <fcitx-config/configuration.h>
#include <fcitx-config/iniparser.h>
#include <fcitx-config/option.h>
#include <fcitx-utils/key.h>
#include <fcitx-utils/keysym.h>
#include <fcitx/addonfactory.h>
#include <fcitx/addonmanager.h>
#include <fcitx/inputcontext.h>
#include <fcitx/inputmethodengine.h>
#include <fcitx/inputpanel.h>
#include <fcitx/instance.h>
#include <fcitx/text.h>

#include <cstdlib>
#include <string>

namespace fcitx {

FCITX_CONFIGURATION(
    OpenKeyConfig,
    Option<int, IntConstrain> inputType{this, "InputType",
                                        "Kiểu gõ (0 Telex, 1 VNI, 2 Simple Telex 1, 3 Simple Telex 2)", 0,
                                        IntConstrain(0, 3)};
    Option<bool> modernOrthography{this, "ModernOrthography", "Đặt dấu oà, uý (thay vì òa, úy)", false};
    Option<bool> freeMark{this, "FreeMark", "Cho phép bỏ dấu tự do", false};
    Option<bool> checkSpelling{this, "CheckSpelling", "Kiểm tra chính tả", true};
    Option<bool> restoreWrongSpelling{this, "RestoreIfWrongSpelling", "Tự khôi phục phím với từ sai", true};
    Option<bool> englishContext{this, "EnglishContext", "Nhận diện tiếng Anh theo ngữ cảnh", false};
    Option<bool> allowConsonantZFWJ{this, "AllowConsonantZFWJ", "Cho phép z w j f làm phụ âm", false};
    Option<bool> quickTelex{this, "QuickTelex", "Gõ nhanh Telex (cc=ch, gg=gi, nn=ng...)", false};
    Option<bool> quickStartConsonant{this, "QuickStartConsonant", "Gõ tắt phụ âm đầu (f→ph, j→gi, w→qu)", false};
    Option<bool> quickEndConsonant{this, "QuickEndConsonant", "Gõ tắt phụ âm cuối (g→ng, h→nh, k→ch)", false};
    Option<bool> upperCaseFirstChar{this, "UpperCaseFirstChar", "Viết hoa chữ cái đầu câu", false};
    Option<bool> useMacro{this, "UseMacro", "Cho phép gõ tắt (~/.config/openkey/macros.txt)", true};
    Option<bool> autoCapsMacro{this, "AutoCapsMacro", "Tự viết hoa theo gõ tắt", false};);

class OpenKeyEngine final : public InputMethodEngineV2 {
public:
    explicit OpenKeyEngine(Instance* instance) : instance_(instance) {
        openkey::init();
        reloadConfig();
    }

    void keyEvent(const InputMethodEntry&, KeyEvent& event) override {
        if (event.isRelease())
            return;
        const Key key = event.key();
        InputContext* ic = event.inputContext();

        // Shift, Ctrl, Caps Lock... pressed alone must not cut the word.
        if (key.isModifier())
            return;

        const bool shortcut = key.states().test(KeyState::Ctrl) || key.states().test(KeyState::Alt) ||
                              key.states().test(KeyState::Super);
        if (shortcut) {
            show(ic, openkey::flush());
            return;
        }

        if (key.check(FcitxKey_BackSpace)) {
            openkey::Outcome out = openkey::feedBackspace();
            show(ic, out);
            if (out.handled)
                event.filterAndAccept();
            return;
        }

        const uint32_t unicode = Key::keySymToUnicode(key.sym());
        const bool printable = unicode >= 0x20 && unicode != 0x7F && !key.check(FcitxKey_Return) &&
                               !key.check(FcitxKey_KP_Enter) && !key.check(FcitxKey_Escape) &&
                               !key.check(FcitxKey_Tab);
        if (!printable) {
            // Enter, Tab, Escape, arrows, function keys: end the word, the key goes on to the application.
            show(ic, openkey::flush());
            return;
        }

        openkey::Outcome out = openkey::feedCharacter(unicode);
        show(ic, out);
        if (out.handled)
            event.filterAndAccept();
    }

    void reset(const InputMethodEntry&, InputContextEvent& event) override {
        show(event.inputContext(), openkey::flush());
    }

    void deactivate(const InputMethodEntry&, InputContextEvent& event) override {
        show(event.inputContext(), openkey::flush());
    }

    const Configuration* getConfig() const override { return &config_; }

    void setConfig(const RawConfig& raw) override {
        config_.load(raw, true);
        safeSaveAsIni(config_, "conf/openkey.conf");
        apply();
    }

    void reloadConfig() override {
        readAsIni(config_, "conf/openkey.conf");
        apply();
    }

private:
    void apply() {
        openkey::Options o;
        o.inputType = *config_.inputType;
        o.modernOrthography = *config_.modernOrthography;
        o.freeMark = *config_.freeMark;
        o.checkSpelling = *config_.checkSpelling;
        o.restoreWrongSpelling = *config_.restoreWrongSpelling;
        o.englishContext = *config_.englishContext;
        o.allowConsonantZFWJ = *config_.allowConsonantZFWJ;
        o.quickTelex = *config_.quickTelex;
        o.quickStartConsonant = *config_.quickStartConsonant;
        o.quickEndConsonant = *config_.quickEndConsonant;
        o.upperCaseFirstChar = *config_.upperCaseFirstChar;
        o.useMacro = *config_.useMacro;
        o.autoCapsMacro = *config_.autoCapsMacro;
        openkey::applyOptions(o);
        openkey::loadMacros(macroPath());
    }

    static std::string macroPath() {
        std::string dir;
        if (const char* xdg = std::getenv("XDG_CONFIG_HOME"); xdg && *xdg) {
            dir = xdg;
        } else if (const char* home = std::getenv("HOME"); home && *home) {
            dir = std::string(home) + "/.config";
        } else {
            return "";
        }
        return dir + "/openkey/macros.txt";
    }

    // Send the committed text, then show what is still being composed.
    static void show(InputContext* ic, const openkey::Outcome& out) {
        if (!out.commit.empty())
            ic->commitString(out.commit);
        InputPanel& panel = ic->inputPanel();
        panel.reset();
        if (!out.preedit.empty()) {
            Text text;
            text.append(out.preedit, TextFormatFlag::Underline);
            text.setCursor(static_cast<int>(out.preedit.size()));
            if (ic->capabilityFlags().test(CapabilityFlag::Preedit)) {
                panel.setClientPreedit(text);
            } else {
                panel.setPreedit(text);
            }
        }
        ic->updatePreedit();
        ic->updateUserInterface(UserInterfaceComponent::InputPanel);
    }

    Instance* instance_;
    OpenKeyConfig config_;
};

class OpenKeyEngineFactory : public AddonFactory {
public:
    AddonInstance* create(AddonManager* manager) override { return new OpenKeyEngine(manager->instance()); }
};

} // namespace fcitx

FCITX_ADDON_FACTORY(fcitx::OpenKeyEngineFactory);
