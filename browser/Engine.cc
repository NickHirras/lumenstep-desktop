// SPDX-License-Identifier: GPL-2.0-or-later
#include "Engine.h"
#include "include/cef_app.h"
#include "include/cef_browser.h"
#include "include/cef_client.h"
#include "include/cef_parser.h"

namespace {
CefRefPtr<CefBrowser> current;
CefRect bounds(0, 0, 1, 1);

bool allowed(const CefString& url) {
    CefURLParts parts;
    if (!CefParseURL(url, parts)) return false;
    CefString scheme(&parts.scheme);
    return (scheme == "http" || scheme == "https") && parts.host.length &&
           !parts.username.length && !parts.password.length;
}

class Client final : public CefClient, public CefRenderHandler,
                     public CefDisplayHandler, public CefLifeSpanHandler,
                     public CefLoadHandler, public CefRequestHandler,
                     public CefPermissionHandler, public CefDownloadHandler,
                     public CefContextMenuHandler, public CefDialogHandler, public CefJSDialogHandler {
    CefRect popup;
public:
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
        pageCursor(cursor == CT_IBEAM, cursor == CT_HAND);
        return true;
    }
    void GetViewRect(CefRefPtr<CefBrowser>, CefRect& rect) override { rect = bounds; }
    void OnPopupSize(CefRefPtr<CefBrowser>, const CefRect& rect) override { popup = rect; }
    void OnPopupShow(CefRefPtr<CefBrowser>, bool show) override {
        if (!show) pagePaint(nullptr, 0, 0, true, 0, 0);
    }
    void OnPaint(CefRefPtr<CefBrowser>, PaintElementType type, const RectList&,
                 const void *data, int w, int h) override {
        pagePaint(data, w, h, type == PET_POPUP, popup.x, popup.y);
    }
    void OnTitleChange(CefRefPtr<CefBrowser>, const CefString& title) override {
        pageTitle(title.ToString().c_str());
    }
    void OnAddressChange(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame,
                         const CefString& url) override {
        if (frame->IsMain()) pageAddress(url.ToString().c_str(), true);
    }
    void OnLoadingStateChange(CefRefPtr<CefBrowser>, bool loading, bool back, bool forward) override {
        pageState(loading, back, forward);
    }
    bool OnBeforeBrowse(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame,
                        CefRefPtr<CefRequest> request, bool, bool) override {
        if (!frame->IsMain()) return false;
        auto url = request->GetURL();
        if (!allowed(url)) {
            pageError("Only HTTP and HTTPS addresses are supported", "");
            return true;
        }
        pageAddress(url.ToString().c_str(), false);
        return false;
    }
    void OnLoadError(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame, ErrorCode code,
                     const CefString& error, const CefString& url) override {
        if (frame->IsMain() && code != ERR_ABORTED)
            pageError(error.ToString().c_str(), url.ToString().c_str());
    }
    void OnRenderProcessTerminated(CefRefPtr<CefBrowser>, TerminationStatus, int,
                                   const CefString&) override {
        pageError("Page process stopped. Reload to recover.", "");
    }
    void OnBeforeClose(CefRefPtr<CefBrowser>) override { current = nullptr; }

    // The prototype has no trusted UI for these requests.
    bool OnBeforePopup(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, int, const CefString&,
                       const CefString&, cef_window_open_disposition_t, bool, const CefPopupFeatures&,
                       CefWindowInfo&, CefRefPtr<CefClient>&, CefBrowserSettings&,
                       CefRefPtr<CefDictionaryValue>&, bool*) override { return true; }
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
    CefString(&settings.root_cache_path) = "/tmp/lumen-browser";
    return CefInitialize(args, settings, nullptr, nullptr) ? -1 : CefGetExitCode();
}

bool engineOpen(const char *url) {
    if (!allowed(url)) return false;
    CefWindowInfo window;
    window.SetAsWindowless(0);
    CefBrowserSettings settings;
    settings.windowless_frame_rate = 60;
    settings.background_color = CefColorSetARGB(255, 255, 255, 255);
    current = CefBrowserHost::CreateBrowserSync(window, new Client, url, settings, nullptr, nullptr);
    return !!current;
}

void enginePump() { CefDoMessageLoopWork(); }
void engineShutdown() {
    if (current) current->GetHost()->CloseBrowser(true);
    while (current) CefDoMessageLoopWork();
    CefShutdown();
}
void engineLoad(const char *url) {
    if (!allowed(url)) pageError("Enter an HTTP or HTTPS address without credentials", "");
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
    if (current) current->GetHost()->GetRequestContext()->SetChromeColorScheme(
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
