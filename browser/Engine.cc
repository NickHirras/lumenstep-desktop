// SPDX-License-Identifier: GPL-2.0-or-later
#include "Engine.h"
#include <cstdlib>
#include <map>
#include "include/cef_app.h"
#include "include/cef_browser.h"
#include "include/cef_client.h"
#include "include/cef_parser.h"

namespace {
std::map<int, CefRefPtr<CefBrowser>> browsers;
CefRefPtr<CefBrowser> current;
int active;
bool darkAppearance = false;
CefRect bounds(0, 0, 1, 1);

bool allowed(const CefString& url) {
    CefURLParts parts;
    if (!CefParseURL(url, parts)) return false;
    CefString scheme(&parts.scheme);
    return (scheme == "http" || scheme == "https") && parts.host.length &&
           !parts.username.length && !parts.password.length;
}

// Chromium forwards subsequent invocations to the owner of this profile.
// Always handle them here so CEF never creates a separate Chrome window.
class BrowserApp final : public CefApp, public CefBrowserProcessHandler {
public:
    CefRefPtr<CefBrowserProcessHandler> GetBrowserProcessHandler() override { return this; }
    bool OnAlreadyRunningAppRelaunch(CefRefPtr<CefCommandLine> args, const CefString&) override {
        auto url = args->GetSwitchValue("lumen-open");
        pageOpen(allowed(url) ? url.ToString().c_str() : nullptr);
        return true;
    }
    IMPLEMENT_REFCOUNTING(BrowserApp);
};

// Keep image decoding in Chromium. A newer icon declaration or main-frame
// commit retires the previous request, even if its download finishes later.
class IconRequest final : public CefDownloadImageCallback {
    const int key;
    std::vector<CefString> candidates;
    size_t next = 0;
    bool cancelled = false;
public:
    IconRequest(int key, const std::vector<CefString>& urls) : key(key) {
        for (const auto& url : urls) {
            if (allowed(url) || url.ToString().starts_with("data:image/")) candidates.push_back(url);
            if (candidates.size() == 4) break;
        }
    }
    void Cancel() { cancelled = true; }
    void Fetch() {
        auto found = browsers.find(key);
        if (cancelled || found == browsers.end() || next == candidates.size()) return;
        found->second->GetHost()->DownloadImage(candidates[next++], true, 32, false, this);
    }
    void OnDownloadImageFinished(const CefString&, int status, CefRefPtr<CefImage> image) override {
        if (cancelled) return;
        if (image && !image->IsEmpty() && status < 400) {
            int w = 0, h = 0;
            auto bitmap = image->GetAsBitmap(1, CEF_COLOR_TYPE_RGBA_8888,
                                              CEF_ALPHA_TYPE_PREMULTIPLIED, w, h);
            if (bitmap && w > 0 && h > 0 && w <= 128 && h <= 128) {
                std::vector<unsigned char> bytes(w*h*4);
                if (bitmap->GetData(bytes.data(), bytes.size(), 0) == bytes.size()) {
                    pageIcon(key, bytes.data(), w, h);
                    return;
                }
            }
        }
        Fetch();
    }
    IMPLEMENT_REFCOUNTING(IconRequest);
};

class Client final : public CefClient, public CefRenderHandler,
                     public CefDisplayHandler, public CefLifeSpanHandler,
                     public CefLoadHandler, public CefRequestHandler,
                     public CefPermissionHandler, public CefDownloadHandler,
                     public CefContextMenuHandler, public CefDialogHandler, public CefJSDialogHandler {
    const int key;
    CefRect popup;
    CefRefPtr<IconRequest> icon;
    void CancelIcon() {
        if (icon) icon->Cancel();
        icon = nullptr;
    }
public:
    explicit Client(int id) : key(id) {}
    CefRefPtr<CefRenderHandler> GetRenderHandler() override { return this; }
    CefRefPtr<CefDisplayHandler> GetDisplayHandler() override { return this; }
    CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }
    CefRefPtr<CefLoadHandler> GetLoadHandler() override { return this; }
    CefRefPtr<CefRequestHandler> GetRequestHandler() override { return this; }
    CefRefPtr<CefPermissionHandler> GetPermissionHandler() override { return this; }
    CefRefPtr<CefDownloadHandler> GetDownloadHandler() override { return this; }
    CefRefPtr<CefContextMenuHandler> GetContextMenuHandler() override { return this; }
    CefRefPtr<CefDialogHandler> GetDialogHandler() override { return this; }

    CefRefPtr<CefJSDialogHandler> GetJSDialogHandler() override { return this; }

    bool OnCursorChange(CefRefPtr<CefBrowser>, CefCursorHandle, cef_cursor_type_t cursor,
                        const CefCursorInfo&) override {
        if (active == key) pageCursor(cursor == CT_IBEAM, cursor == CT_HAND);
        return true;
    }
    void GetViewRect(CefRefPtr<CefBrowser>, CefRect& rect) override { rect = bounds; }
    void OnPopupSize(CefRefPtr<CefBrowser>, const CefRect& rect) override { popup = rect; }
    void OnPopupShow(CefRefPtr<CefBrowser>, bool show) override {
        if (active == key && !show) pagePaint(nullptr, 0, 0, true, 0, 0);
    }
    void OnPaint(CefRefPtr<CefBrowser>, PaintElementType type, const RectList&,
                 const void *data, int w, int h) override {
        if (active == key) pagePaint(data, w, h, type == PET_POPUP, popup.x, popup.y);
    }
    void OnLoadStart(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame,
                     TransitionType transition) override {
        if (!frame->IsMain()) return;
        CancelIcon();
        pageIconStart(key, frame->GetURL().ToString().c_str(), transition & TT_FORWARD_BACK_FLAG);
    }
    void OnFaviconURLChange(CefRefPtr<CefBrowser>, const std::vector<CefString>& urls) override {
        CancelIcon();
        pageIcon(key, nullptr, 0, 0);
        icon = new IconRequest(key, urls);
        icon->Fetch();
    }
    void OnTitleChange(CefRefPtr<CefBrowser>, const CefString& title) override {
        pageTitle(key, title.ToString().c_str());
    }
    void OnAddressChange(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame,
                         const CefString& url) override {
        if (frame->IsMain()) pageAddress(key, url.ToString().c_str(), true);
    }
    void OnLoadingProgressChange(CefRefPtr<CefBrowser>, double progress) override {
        pageProgress(key, progress);
    }
    void OnLoadingStateChange(CefRefPtr<CefBrowser>, bool loading, bool back, bool forward) override {
        pageState(key, loading, back, forward);
    }
    bool OnBeforeBrowse(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame,
                        CefRefPtr<CefRequest> request, bool, bool) override {
        if (!frame->IsMain()) return false;
        auto url = request->GetURL();
        if (!allowed(url)) {
            pageError(key, "Only HTTP and HTTPS addresses are supported", "");
            return true;
        }
        pageAddress(key, url.ToString().c_str(), false);
        return false;
    }
    void OnLoadError(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame, ErrorCode code,
                     const CefString& error, const CefString& url) override {
        if (frame->IsMain() && code != ERR_ABORTED)
            pageError(key, error.ToString().c_str(), url.ToString().c_str());
    }
    void OnRenderProcessTerminated(CefRefPtr<CefBrowser>, TerminationStatus, int,
                                   const CefString&) override {
        pageError(key, "Page process stopped. Reload to recover.", "");
    }
    void OnBeforeClose(CefRefPtr<CefBrowser>) override {
        CancelIcon();
        browsers.erase(key);
        if (active == key) { current = nullptr; active = 0; }
    }

    // Open deliberate link gestures in a native tab without sharing an opener.
    bool OnBeforePopup(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, int, const CefString& url,
                       const CefString&, cef_window_open_disposition_t, bool gesture, const CefPopupFeatures&,
                       CefWindowInfo&, CefRefPtr<CefClient>&, CefBrowserSettings&,
                       CefRefPtr<CefDictionaryValue>&, bool*) override {
        if (gesture && key == active && allowed(url)) pageOpen(url.ToString().c_str());
        return true;
    }
    bool OnRequestMediaAccessPermission(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>,
            const CefString&, uint32_t, CefRefPtr<CefMediaAccessCallback> cb) override {
        cb->Cancel();
        return true;
    }
    bool OnShowPermissionPrompt(CefRefPtr<CefBrowser>, uint64_t, const CefString&, uint32_t,
                                CefRefPtr<CefPermissionPromptCallback> cb) override {
        cb->Continue(CEF_PERMISSION_RESULT_DENY);
        return true;
    }
    bool CanDownload(CefRefPtr<CefBrowser>, const CefString&, const CefString&) override { return false; }
    bool OnJSDialog(CefRefPtr<CefBrowser>, const CefString&, JSDialogType, const CefString&,
                    const CefString&, CefRefPtr<CefJSDialogCallback>, bool& suppress) override {
        suppress = true;
        return false;
    }
    bool OnFileDialog(CefRefPtr<CefBrowser>, FileDialogMode, const CefString&, const CefString&,
                      const std::vector<CefString>&, const std::vector<CefString>&,
                      const std::vector<CefString>&, CefRefPtr<CefFileDialogCallback> cb) override {
        cb->Cancel();
        return true;
    }
    void OnBeforeContextMenu(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>,
                             CefRefPtr<CefContextMenuParams>, CefRefPtr<CefMenuModel> model) override {
        model->Clear();
    }
    IMPLEMENT_REFCOUNTING(Client);
};

int flags(int mods) {
    return ((mods & Shift) ? EVENTFLAG_SHIFT_DOWN : 0) |
           ((mods & Control) ? EVENTFLAG_CONTROL_DOWN : 0) |
           ((mods & Alt) ? EVENTFLAG_ALT_DOWN : 0);
}
} // namespace

int engineStart(int argc, char **argv) {
    CefMainArgs args(argc, argv);
    int result = CefExecuteProcess(args, nullptr, nullptr);
    if (result >= 0) return result;
    CefSettings settings;
    settings.windowless_rendering_enabled = true;
    const char *profile = std::getenv("LUMEN_BROWSER_PROFILE");
    if (!profile || profile[0] != '/') return 1;
    CefString(&settings.root_cache_path) = profile;
    CefString(&settings.cache_path) = profile;
    CefString(&settings.log_file) = std::string(profile) + "/cef.log";
    if (CefInitialize(args, settings, new BrowserApp, nullptr)) return -1;
    int code = CefGetExitCode();
    return code == CEF_RESULT_CODE_NORMAL_EXIT_PROCESS_NOTIFIED ? 0 : code;
}

const char *engineInitialURL() {
    static const auto url = CefCommandLine::GetGlobalCommandLine()->GetSwitchValue("lumen-open");
    static const auto text = url.ToString();
    return allowed(url) ? text.c_str() : nullptr;
}

bool engineOpen(int key, const char *url) {
    if (!allowed(url)) return false;
    CefWindowInfo window;
    window.SetAsWindowless(0);
    CefBrowserSettings settings;
    settings.windowless_frame_rate = 60;
    settings.background_color = darkAppearance
        ? CefColorSetARGB(255, 0x17, 0x1a, 0x21)
        : CefColorSetARGB(255, 255, 255, 255);
    auto browser = CefBrowserHost::CreateBrowserSync(window, new Client(key), url, settings, nullptr, nullptr);
    if (!browser) return false;
    browsers.emplace(key, browser);
    return true;
}
void engineSelect(int key) {
    if (current) {
        current->GetHost()->SetFocus(false);
        current->GetHost()->WasHidden(true);
    }
    active = key;
    current = browsers.at(key);
    auto host = current->GetHost();
    host->WasHidden(false);
    host->WasResized();
    host->Invalidate(PET_VIEW);
}
void engineClose(int key) {
    auto found = browsers.find(key);
    if (found != browsers.end()) found->second->GetHost()->CloseBrowser(true);
}

void enginePump() { CefDoMessageLoopWork(); }
void engineShutdown() {
    // Hold references across synchronous and deferred OnBeforeClose callbacks.
    auto closing = browsers;
    for (const auto& [key, browser] : closing) browser->GetHost()->CloseBrowser(true);
    closing.clear();
    while (!browsers.empty()) CefDoMessageLoopWork();
    CefShutdown();
}
void engineLoad(const char *url) {
    if (!allowed(url)) pageError(active, "Enter an HTTP or HTTPS address without credentials", "");
    else if (current) current->GetMainFrame()->LoadURL(url);
}
void engineAction(Action action) {
    if (!current) return;
    auto frame = current->GetFocusedFrame();
    switch (action) {
        case Back: current->GoBack(); break;
        case Forward: current->GoForward(); break;
        case Reload: current->Reload(); break;
        case Stop: current->StopLoad(); break;
        case Copy: if (frame) frame->Copy(); break;
        case Paste: if (frame) frame->Paste(); break;
        case Cut: if (frame) frame->Cut(); break;
        case SelectAll: if (frame) frame->SelectAll(); break;
        case Undo: if (frame) frame->Undo(); break;
        case Redo: if (frame) frame->Redo(); break;
    }
}
void engineResize(int w, int h) {
    bounds = CefRect(0, 0, std::max(1, w), std::max(1, h));
    if (current) current->GetHost()->WasResized();
}
void engineAppearance(bool dark) {
    darkAppearance = dark;
    auto context = current ? current->GetHost()->GetRequestContext()
                           : CefRequestContext::GetGlobalContext();
    if (context) context->SetChromeColorScheme(
        dark ? CEF_COLOR_VARIANT_DARK : CEF_COLOR_VARIANT_LIGHT, 0);
}
void engineFocus(bool focus) {
    if (current) current->GetHost()->SetFocus(focus);
}
void enginePointer(Pointer type, int x, int y, int mods, int count, int dx, int dy) {
    if (!current) return;
    CefMouseEvent e;
    e.x = x;
    e.y = y;
    e.modifiers = flags(mods);
    auto host = current->GetHost();
    if (type == Wheel) host->SendMouseWheelEvent(e, dx, dy);
    else if (type == Move || type == Leave) {
        if (count) e.modifiers |= EVENTFLAG_LEFT_MOUSE_BUTTON;
        host->SendMouseMoveEvent(e, type == Leave);
    } else host->SendMouseClickEvent(e, MBT_LEFT, type == Up, count);
}
void engineKey(bool down, int mods, int key, int character) {
    if (!current) return;
    CefKeyEvent e;
    e.type = down ? KEYEVENT_RAWKEYDOWN : KEYEVENT_KEYUP;
    e.modifiers = flags(mods);
    e.windows_key_code = key;
    e.character = e.unmodified_character = character;
    current->GetHost()->SendKeyEvent(e);
    if (down && character && !(mods & (Control | Alt))) {
        e.type = KEYEVENT_CHAR;
        e.windows_key_code = character;
        current->GetHost()->SendKeyEvent(e);
    }
}
