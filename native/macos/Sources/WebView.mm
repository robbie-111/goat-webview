/*
 * Copyright (C) 2011 Keijiro Takahashi
 * Copyright (C) 2012 GREE, Inc.
 *
 * This software is provided 'as-is', without any express or implied
 * warranty.  In no event will the authors be held liable for any damages
 * arising from the use of this software.
 *
 * Permission is granted to anyone to use this software for any purpose,
 * including commercial applications, and to alter it and redistribute it
 * freely, subject to the following restrictions:
 *
 * 1. The origin of this software must not be misrepresented; you must not
 *    claim that you wrote the original software. If you use this software
 *    in a product, an acknowledgment in the product documentation would be
 *    appreciated but is not required.
 * 2. Altered source versions must be plainly marked as such, and must not be
 *    misrepresented as being the original software.
 * 3. This notice may not be removed or altered from any source distribution.
 */

// 수정됨: gree/unity-webview plugins/Mac/Sources/WebView.mm(5604a7d)을 goat-webview용으로 옮긴 파일이다(Unity Editor 전용).
// - 이벤트 이름과 JSON을 iOS·Android Unity 래퍼(UniWebView 이름)에 맞췄다.
// - JavaScript 결과를 돌려주는 _CWebViewPlugin_EvaluateJavaScript를 더했다.
// - UniWebView와 같은 캐시 모드(SetCacheMode)와 CleanCache를 더했다.
// - upstream 번들과 같은 Editor에 함께 로드돼도 겹치지 않도록 Objective-C 클래스 이름 앞에 Goat를 붙였다.
// - 스냅샷 비트맵에 빠지는 macOS 스크롤바를 숨기고, 항상 보이고 끌 수 있는 DOM 스크롤 막대로 대신한다.
// - 휠 이벤트에 넘겨받은 좌표를 넣어 커서 아래 요소(안쪽 overflow 등)가 스크롤되게 했다.

#import <Foundation/Foundation.h>
#import <AppKit/AppKit.h>
#import <WebKit/WebKit.h>
#import <Carbon/Carbon.h>
#import <CoreGraphics/CGContext.h>
#import <unistd.h>
#include <unordered_map>

// cf. https://stackoverflow.com/questions/6303377/nswindow-set-frame-higher-than-screen/6303578#6303578
@interface GoatCNSWindow : NSWindow

- (NSRect)constrainFrameRect:(NSRect)frameRect toScreen:(NSScreen *)screen;

@end

@implementation GoatCNSWindow : NSWindow

- (NSRect)constrainFrameRect:(NSRect)frameRect toScreen:(NSScreen *)screen;
{
    //return the unaltered frame, or do some other interesting things
    return frameRect;
}

// Always report the window as visible so WKWebView keeps rendering even when the window is placed offscreen.
// Otherwise the offscreen window is treated as occluded (not visible) and WebKit suppresses presentation
// updates (layer commits). As a result, content after a page transition is never committed to the
// WindowServer, and takeSnapshotWithConfiguration returns the old (pre-transition) content.
// cf. isViewVisible() in WebKit's PageClientImplMac.mm reads viewWindow.occlusionState directly.
- (NSWindowOcclusionState)occlusionState
{
    return NSWindowOcclusionStateVisible;
}

@end

// cf. https://stackoverflow.com/questions/26383031/wkwebview-causes-my-view-controller-to-leak/33365424#33365424
@interface GoatWeakScriptMessageDelegate : NSObject<WKScriptMessageHandler>

@property (nonatomic, weak) id<WKScriptMessageHandler> scriptDelegate;

- (instancetype)initWithDelegate:(id<WKScriptMessageHandler>)scriptDelegate;

@end

@implementation GoatWeakScriptMessageDelegate

- (instancetype)initWithDelegate:(id<WKScriptMessageHandler>)scriptDelegate
{
    self = [super init];
    if (self) {
        _scriptDelegate = scriptDelegate;
    }
    return self;
}

- (void)userContentController:(WKUserContentController *)userContentController didReceiveScriptMessage:(WKScriptMessage *)message
{
    [self.scriptDelegate userContentController:userContentController didReceiveScriptMessage:message];
}

@end

static BOOL s_inEditor;
static BOOL s_useMetal;

@interface GoatWebViewPlugin : NSObject<WKUIDelegate, WKNavigationDelegate, WKScriptMessageHandler, NSWindowDelegate>
{
    NSWindow *window;
    NSWindowController *windowController;
    WKWebView *webView;
    NSString *gameObject;
    NSBitmapImageRep *bitmap;
    BOOL needsDisplay;
    NSMutableDictionary *customRequestHeader;
    NSMutableArray *messages;
    NSRegularExpression *allowRegex;
    NSRegularExpression *denyRegex;
    NSRegularExpression *hookRegex;
    BOOL inRendering;
    int devicePixelRatio0;
    NSInteger eventNumber0;        // eventNumber for NSEvent (incremented each time to keep it unique)
    NSInteger clickCount0;         // click count (shared by mouse down/up; used for double-click detection)
    NSTimeInterval lastClickTime0; // timestamp of the last mouse down (for double-click detection)
    NSPoint lastClickPos0;         // position of the last mouse down (for double-click detection)
    NSInteger httpErrorStatus;     // 이번 탐색의 메인 문서 HTTP 오류 상태. OnPageFinished의 statusCode로 보낸다
    NSURLRequestCachePolicy cachePolicy; // loadURL 요청의 캐시 정책(SetCacheMode). 0은 UseProtocolCachePolicy다
}
@end

@implementation GoatWebViewPlugin

static WKProcessPool *_sharedProcessPool;
static NSMutableArray *_instances = [[NSMutableArray alloc] init];
static std::unordered_map<int, int> _nskey2cgkey{
    { NSUpArrowFunctionKey,          126 },
    { NSDownArrowFunctionKey,        125 },
    { NSLeftArrowFunctionKey,        123 },
    { NSRightArrowFunctionKey,       124 },
    { NSF1FunctionKey,                 0 },
    { NSF2FunctionKey,                 0 },
    { NSF3FunctionKey,                 0 },
    { NSF4FunctionKey,                 0 },
    { NSF5FunctionKey,                 0 },
    { NSF6FunctionKey,                 0 },
    { NSF7FunctionKey,                 0 },
    { NSF8FunctionKey,                 0 },
    { NSF9FunctionKey,                 0 },
    { NSF10FunctionKey,                0 },
    { NSF11FunctionKey,                0 },
    { NSF12FunctionKey,                0 },
    { NSF13FunctionKey,                0 },
    { NSF14FunctionKey,                0 },
    { NSF15FunctionKey,                0 },
    { NSF16FunctionKey,                0 },
    { NSF17FunctionKey,                0 },
    { NSF18FunctionKey,                0 },
    { NSF19FunctionKey,                0 },
    { NSF20FunctionKey,                0 },
    { NSF21FunctionKey,                0 },
    { NSF22FunctionKey,                0 },
    { NSF23FunctionKey,                0 },
    { NSF24FunctionKey,                0 },
    { NSF25FunctionKey,                0 },
    { NSF26FunctionKey,                0 },
    { NSF27FunctionKey,                0 },
    { NSF28FunctionKey,                0 },
    { NSF29FunctionKey,                0 },
    { NSF30FunctionKey,                0 },
    { NSF31FunctionKey,                0 },
    { NSF32FunctionKey,                0 },
    { NSF33FunctionKey,                0 },
    { NSF34FunctionKey,                0 },
    { NSF35FunctionKey,                0 },
    { NSInsertFunctionKey,             0 },
    { NSDeleteFunctionKey,             0 },
    { NSHomeFunctionKey,               0 },
    { NSBeginFunctionKey,              0 },
    { NSEndFunctionKey,                0 },
    { NSPageUpFunctionKey,             0 },
    { NSPageDownFunctionKey,           0 },
    { NSPrintScreenFunctionKey,        0 },
    { NSScrollLockFunctionKey,         0 },
    { NSPauseFunctionKey,              0 },
    { NSSysReqFunctionKey,             0 },
    { NSBreakFunctionKey,              0 },
    { NSResetFunctionKey,              0 },
    { NSStopFunctionKey,               0 },
    { NSMenuFunctionKey,               0 },
    { NSUserFunctionKey,               0 },
    { NSSystemFunctionKey,             0 },
    { NSPrintFunctionKey,              0 },
    { NSClearLineFunctionKey,          0 },
    { NSClearDisplayFunctionKey,       0 },
    { NSInsertLineFunctionKey,         0 },
    { NSDeleteLineFunctionKey,         0 },
    { NSInsertCharFunctionKey,         0 },
    { NSDeleteCharFunctionKey,         0 },
    { NSPrevFunctionKey,               0 },
    { NSNextFunctionKey,               0 },
    { NSSelectFunctionKey,             0 },
    { NSExecuteFunctionKey,            0 },
    { NSUndoFunctionKey,               0 },
    { NSRedoFunctionKey,               0 },
    { NSFindFunctionKey,               0 },
    { NSHelpFunctionKey,               0 },
    { NSModeSwitchFunctionKey,         0 },
};

- (BOOL)isInitialized
{
    return webView != nil;
}

- (id)initWithGameObject:(const char *)gameObject_ transparent:(BOOL)transparent zoom:(BOOL)zoom width:(int)width height:(int)height ua:(const char *)ua separated:(BOOL)separated
{
    self = [super init];
    @synchronized(self) {
        if (_sharedProcessPool == NULL) {
            _sharedProcessPool = [[WKProcessPool alloc] init];
        }
    }
    messages = [[NSMutableArray alloc] init];
    customRequestHeader = [[NSMutableDictionary alloc] init];
    allowRegex = nil;
    denyRegex = nil;
    hookRegex = nil;
    WKWebViewConfiguration *configuration = [[WKWebViewConfiguration alloc] init];
    WKUserContentController *controller = [[WKUserContentController alloc] init];
    WKPreferences *preferences = [[WKPreferences alloc] init];
    preferences.javaScriptEnabled = true;
    preferences.plugInsEnabled = true;
    [controller addScriptMessageHandler:[[GoatWeakScriptMessageDelegate alloc] initWithDelegate:self] name:@"unityControl"];
    {
        NSString *str = @"\
window.Unity = { \
    call: function(msg) { \
        window.webkit.messageHandlers.unityControl.postMessage(msg); \
    } \
}; \
";
        WKUserScript *script = [[WKUserScript alloc] initWithSource:str injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:YES];
        [controller addUserScript:script];
    }
    // 웹 콘솔(console.debug/log/info/warn/error)과 잡히지 않은 예외를 OnConsoleMessage로 보낸다(iOS SDK의 consoleScript와 같다).
    // Android onConsoleMessage처럼 iframe 것도 받는다. 전송 여부는 C#(GoatWebViewEditorView)이 거른다.
    [controller addScriptMessageHandler:[[GoatWeakScriptMessageDelegate alloc] initWithDelegate:self] name:@"goatConsole"];
    {
        NSString *str =
        @"(function() {\n"
        @"    var handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.goatConsole;\n"
        @"    if (!handler || window.__goatConsoleInstalled)\n"
        @"        return;\n"
        @"    window.__goatConsoleInstalled = true;\n"
        @"    var sending = false;\n"
        @"    function text(value) {\n"
        @"        if (typeof value === 'string')\n"
        @"            return value;\n"
        @"        if (value instanceof Error)\n"
        @"            return String(value);\n"
        @"        if (value !== null && typeof value === 'object') {\n"
        @"            try {\n"
        @"                var json = JSON.stringify(value);\n"
        @"                if (json !== undefined)\n"
        @"                    return json;\n"
        @"            } catch (e) {}\n"
        @"        }\n"
        @"        return String(value);\n"
        @"    }\n"
        @"    function callerLocation(stack) {\n"
        @"        var lines = String(stack || '').split('\\n');\n"
        @"        for (var i = 0; i < lines.length; i++) {\n"
        @"            var match = lines[i].match(/([a-z][a-z0-9+.-]*:[^@\\s]*):(\\d+):\\d+$/i);\n"
        @"            if (match && match[1].indexOf('user-script:') !== 0)\n"
        @"                return { source: match[1], line: Number(match[2]) };\n"
        @"        }\n"
        @"        return { source: window.location.href, line: 0 };\n"
        @"    }\n"
        @"    function send(level, message, source, line) {\n"
        @"        if (sending)\n"
        @"            return;\n"
        @"        sending = true;\n"
        @"        try {\n"
        @"            handler.postMessage({ level: level, message: message, source: source, line: line });\n"
        @"        } catch (e) {\n"
        @"        } finally {\n"
        @"            sending = false;\n"
        @"        }\n"
        @"    }\n"
        @"    var levels = { debug: 'DEBUG', log: 'LOG', info: 'LOG', warn: 'WARNING', error: 'ERROR' };\n"
        @"    Object.keys(levels).forEach(function(name) {\n"
        @"        var original = console[name];\n"
        @"        console[name] = function() {\n"
        @"            if (typeof original === 'function')\n"
        @"                original.apply(console, arguments);\n"
        @"            var where = callerLocation(new Error().stack);\n"
        @"            send(levels[name], Array.prototype.map.call(arguments, text).join(' '), where.source, where.line);\n"
        @"        };\n"
        @"    });\n"
        @"    window.addEventListener('error', function(event) {\n"
        @"        send('ERROR', event.message || text(event.error), event.filename || window.location.href, event.lineno || 0);\n"
        @"    });\n"
        @"    window.addEventListener('unhandledrejection', function(event) {\n"
        @"        send('ERROR', 'Unhandled promise rejection: ' + text(event.reason), window.location.href, 0);\n"
        @"    });\n"
        @"})();\n";
        WKUserScript *script = [[WKUserScript alloc] initWithSource:str injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:NO];
        [controller addUserScript:script];
    }
    // 비트맵은 takeSnapshot이 문서 내용만 다시 그린 것이라 macOS 스크롤바가 빠지고, 레거시 스크롤바면 그 칸이 빈 띠로 남는다.
    // 네이티브 스크롤바를 숨기고, 화면에 보이는 스크롤 요소의 DOM 막대를 항상 그려 끌어서 스크롤할 수 있게 한다.
    {
        NSString *str =
        @"(function() {\n"
        @"    if (window.__goatScrollIndicatorInstalled)\n"
        @"        return;\n"
        @"    window.__goatScrollIndicatorInstalled = true;\n"
        @"    if (document.documentElement) {\n"
        @"        var style = document.createElement('style');\n"
        @"        style.textContent = '*{scrollbar-width:none !important}::-webkit-scrollbar{display:none !important}';\n"
        @"        document.documentElement.appendChild(style);\n"
        @"    }\n"
        @"    var host = null, bar = null, target = null, last = null, drag = null;\n"
        @"    function rootElement() {\n"
        @"        return document.scrollingElement || document.documentElement;\n"
        @"    }\n"
        @"    function canScroll(el) {\n"
        @"        return !!el && el.isConnected && el.scrollHeight > el.clientHeight;\n"
        @"    }\n"
        @"    function trackOf(el) {\n"
        @"        if (el === rootElement())\n"
        @"            return { top: 0, right: el.clientWidth, height: el.clientHeight };\n"
        @"        var rect = el.getBoundingClientRect();\n"
        @"        return { top: rect.top + el.clientTop, right: rect.left + el.clientLeft + el.clientWidth, height: el.clientHeight };\n"
        @"    }\n"
        @"    function scrollableAt(x, y) {\n"
        @"        for (var el = document.elementFromPoint(x, y); el && el !== document.body && el !== document.documentElement; el = el.parentElement) {\n"
        @"            var overflowY = getComputedStyle(el).overflowY;\n"
        @"            if ((overflowY === 'auto' || overflowY === 'scroll') && canScroll(el))\n"
        @"                return el;\n"
        @"        }\n"
        @"        return canScroll(rootElement()) ? rootElement() : null;\n"
        @"    }\n"
        @"    function isShown(el) {\n"
        @"        if (!canScroll(el))\n"
        @"            return false;\n"
        @"        var track = trackOf(el);\n"
        @"        return scrollableAt(track.right - 20, track.top + track.height / 2) === el;\n"
        @"    }\n"
        @"    function place() {\n"
        @"        var track = trackOf(target);\n"
        @"        var length = track.height - 4;\n"
        @"        var thumb = Math.max(24, length * target.clientHeight / target.scrollHeight);\n"
        @"        var ratio = target.scrollTop / (target.scrollHeight - target.clientHeight);\n"
        @"        bar.style.left = (track.right - 12) + 'px';\n"
        @"        bar.style.top = (track.top + 2 + (length - thumb) * Math.min(Math.max(ratio, 0), 1)) + 'px';\n"
        @"        bar.style.height = thumb + 'px';\n"
        @"        return length - thumb;\n"
        @"    }\n"
        @"    function ensureBar() {\n"
        @"        if (bar)\n"
        @"            return;\n"
        @"        host = document.createElement('goat-scroll-indicator');\n"
        @"        host.style.cssText = 'all:initial;position:fixed;left:0;top:0;width:0;height:0;z-index:2147483647;pointer-events:none;';\n"
        @"        bar = document.createElement('div');\n"
        @"        bar.style.cssText = 'position:fixed;box-sizing:border-box;width:12px;border:3px solid transparent;border-radius:6px;'\n"
        @"            + 'background:rgba(0,0,0,0.45);background-clip:padding-box;box-shadow:inset 0 0 0 1px rgba(255,255,255,0.5);'\n"
        @"            + 'pointer-events:auto;';\n"
        @"        bar.addEventListener('mousedown', function(event) {\n"
        @"            if (!canScroll(target))\n"
        @"                return;\n"
        @"            event.preventDefault();\n"
        @"            event.stopPropagation();\n"
        @"            last = target;\n"
        @"            drag = { el: target, y: event.clientY, scrollTop: target.scrollTop,\n"
        @"                     scale: (target.scrollHeight - target.clientHeight) / Math.max(1, place()) };\n"
        @"        });\n"
        @"        bar.addEventListener('click', function(event) { event.stopPropagation(); });\n"
        @"        host.attachShadow({ mode: 'closed' }).appendChild(bar);\n"
        @"        document.documentElement.appendChild(host);\n"
        @"    }\n"
        @"    function update() {\n"
        @"        if (!drag)\n"
        @"            target = isShown(last) ? last : scrollableAt(window.innerWidth / 2, window.innerHeight / 2);\n"
        @"        if (!canScroll(target)) {\n"
        @"            if (bar)\n"
        @"                bar.style.display = 'none';\n"
        @"            return;\n"
        @"        }\n"
        @"        ensureBar();\n"
        @"        place();\n"
        @"        bar.style.display = 'block';\n"
        @"    }\n"
        @"    document.addEventListener('scroll', function(event) {\n"
        @"        if (!drag)\n"
        @"            last = (event.target === document) ? rootElement() : event.target;\n"
        @"        update();\n"
        @"    }, { capture: true, passive: true });\n"
        @"    document.addEventListener('mousemove', function(event) {\n"
        @"        if (drag)\n"
        @"            drag.el.scrollTop = drag.scrollTop + (event.clientY - drag.y) * drag.scale;\n"
        @"    }, true);\n"
        @"    document.addEventListener('mouseup', function() {\n"
        @"        if (!drag)\n"
        @"            return;\n"
        @"        drag = null;\n"
        @"        update();\n"
        @"    }, true);\n"
        @"    window.addEventListener('resize', update);\n"
        @"    setInterval(update, 250);\n"
        @"})();\n";
        WKUserScript *script = [[WKUserScript alloc] initWithSource:str injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:NO];
        [controller addUserScript:script];
    }
    if (!zoom) {
        NSString *str = @"\
(function() { \
    var meta = document.querySelector('meta[name=viewport]'); \
    if (meta == null) { \
        meta = document.createElement('meta'); \
        meta.name = 'viewport'; \
    } \
    meta.content += ((meta.content.length > 0) ? ',' : '') + 'user-scalable=no'; \
    var head = document.getElementsByTagName('head')[0]; \
    head.appendChild(meta); \
})(); \
";
        WKUserScript *script = [[WKUserScript alloc] initWithSource:str injectionTime:WKUserScriptInjectionTimeAtDocumentEnd forMainFrameOnly:YES];
        [controller addUserScript:script];
    }
    configuration.userContentController = controller;
    configuration.processPool = _sharedProcessPool;
    // configuration.preferences = preferences;
    NSRect frame = NSMakeRect(0, 0, width, height);
    webView = [[WKWebView alloc] initWithFrame:frame
                                 configuration:configuration];
    [[[webView configuration] preferences] setValue:@YES forKey:@"developerExtrasEnabled"];
    webView.UIDelegate = self;
    webView.navigationDelegate = self;
    webView.hidden = YES;
    if (transparent) {
        [webView setValue:@NO forKey:@"drawsBackground"];
    }
    // webView.translatesAutoresizingMaskIntoConstraints = NO;
    [webView setAutoresizingMask:(NSViewWidthSizable|NSViewHeightSizable)];
    // [webView setFrameLoadDelegate:(id)self];
    // [webView setPolicyDelegate:(id)self];
    [webView addObserver:self forKeyPath: @"loading" options: NSKeyValueObservingOptionNew context:nil];
    gameObject = [NSString stringWithUTF8String:gameObject_];
    if (ua != NULL && strcmp(ua, "") != 0) {
        [webView setCustomUserAgent:[NSString stringWithUTF8String:ua]];
    }
    window = [[((!separated) ? GoatCNSWindow.class : NSWindow.class) alloc]
                 initWithContentRect:frame
                           styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable|NSWindowStyleMaskResizable
                             backing:NSBackingStoreBuffered
                               defer:NO];
    [window setContentView:webView];
    [window orderFront:NSApp];
    [window setDelegate:self];
    window.titleVisibility = NSWindowTitleHidden;
    window.titlebarAppearsTransparent = YES;
    window.styleMask |= NSWindowStyleMaskFullSizeContentView;
    if (!separated) {
        window.movable = NO;
        [window setFrameOrigin:NSMakePoint(-10000, -10000)];
        //[window setLevel:NSSubmenuWindowLevel];
    }
    windowController = [[NSWindowController alloc] initWithWindow:window];
    return self;
}

- (void)dispose
{
    @synchronized(self) {
        if (webView != nil) {
            WKWebView *webView0 = webView;
            webView = nil;
            // [webView setFrameLoadDelegate:nil];
            // [webView setPolicyDelegate:nil];
            webView0.UIDelegate = nil;
            webView0.navigationDelegate = nil;
            [((WKWebView *)webView0).configuration.userContentController removeScriptMessageHandlerForName:@"unityControl"];
            [((WKWebView *)webView0).configuration.userContentController removeScriptMessageHandlerForName:@"goatConsole"];
            [webView0 stopLoading];
            [webView0 removeObserver:self forKeyPath:@"loading"];
        }
        if (window != nil) {
            [window close];
        }
        gameObject = nil;
        bitmap = nil;
        window = nil;
        windowController = nil;
        hookRegex = nil;
        denyRegex = nil;
        allowRegex = nil;
        customRequestHeader = nil;
        messages = nil;
    }
}

+ (void)resetSharedProcessPool
{
    // cf. https://stackoverflow.com/questions/33156567/getting-all-cookies-from-wkwebview/49744695#49744695
    _sharedProcessPool = [[WKProcessPool alloc] init];
    [_instances enumerateObjectsUsingBlock:^(GoatWebViewPlugin *obj, NSUInteger idx, BOOL *stop) {
        if ([obj->webView isKindOfClass:[WKWebView class]]) {
            WKWebView *webView = (WKWebView *)obj->webView;
            webView.configuration.processPool = _sharedProcessPool;
        }
    }];
}

+ (void)clearCookie:(const char *)name of:(const char *)url
{
    NSURL *nsurl = [NSURL URLWithString:[[NSString alloc] initWithUTF8String:url]];
    if (nsurl == nil) {
        return;
    }
    NSString *nsname = [NSString stringWithUTF8String:name];
    if (@available(macOS 10.11, *)) {
        WKHTTPCookieStore *cookieStore = WKWebsiteDataStore.defaultDataStore.httpCookieStore;
        [cookieStore
            getAllCookies:^(NSArray<NSHTTPCookie *> *array) {
                [array
                    enumerateObjectsUsingBlock:^(NSHTTPCookie *cookie, NSUInteger idx, BOOL *stop) {
                        if ([cookie.name isEqualToString:nsname]
                            && [cookie.domain isEqualToString:nsurl.host]
                            && [cookie.path isEqualToString:nsurl.path]) {
                            [cookieStore deleteCookie:cookie completionHandler:^{}];
                        }
                    }];
            }];
    } else {
        NSHTTPCookieStorage *cookieStorage = [NSHTTPCookieStorage sharedHTTPCookieStorage];
        if (cookieStorage == nil) {
            // cf. https://stackoverflow.com/questions/33876295/nshttpcookiestorage-sharedhttpcookiestorage-comes-up-empty-in-10-11
            cookieStorage = [NSHTTPCookieStorage sharedCookieStorageForGroupContainerIdentifier:@"Cookies"];
        }
        [[cookieStorage cookies] enumerateObjectsUsingBlock:^(NSHTTPCookie *cookie, NSUInteger idx, BOOL *stop) {
            if ([cookie.name isEqualToString:nsname]
                && [cookie.domain isEqualToString:nsurl.host]
                && [cookie.path isEqualToString:nsurl.path]) {
                [cookieStorage deleteCookie:cookie];
            }
        }];
    }
}

// 쿠키만 지운다. 개발·테스트용이다.
+ (void)clearCookies
{
    [[WKWebsiteDataStore defaultDataStore] removeDataOfTypes:[NSSet setWithObject:WKWebsiteDataTypeCookies]
                                               modifiedSince:[NSDate dateWithTimeIntervalSince1970:0]
                                           completionHandler:^{}];
}

+ (void)saveCookies
{
    [GoatWebViewPlugin resetSharedProcessPool];
}

- (void)getCookies:(const char *)url
{
    NSOperatingSystemVersion version = { 10, 11, 0 };
    if ([[NSProcessInfo processInfo] isOperatingSystemAtLeastVersion:version]) {
        NSURL *nsurl = [NSURL URLWithString:[[NSString alloc] initWithUTF8String:url]];
        WKHTTPCookieStore *cookieStore = WKWebsiteDataStore.defaultDataStore.httpCookieStore;
        [cookieStore
            getAllCookies:^(NSArray<NSHTTPCookie *> *array) {
                NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
                formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
                [formatter setDateFormat:@"EEE, dd MMM yyyy HH:mm:ss zzz"];
                NSMutableString *result = [NSMutableString string];
                [array enumerateObjectsUsingBlock:^(NSHTTPCookie *cookie, NSUInteger idx, BOOL *stop) {
                        if ([cookie.domain isEqualToString:nsurl.host]) {
                            [result appendString:[NSString stringWithFormat:@"%@=%@", cookie.name, cookie.value]];
                            if ([cookie.domain length] > 0) {
                                [result appendString:[NSString stringWithFormat:@"; "]];
                                [result appendString:[NSString stringWithFormat:@"Domain=%@", cookie.domain]];
                            }
                            if ([cookie.path length] > 0) {
                                [result appendString:[NSString stringWithFormat:@"; "]];
                                [result appendString:[NSString stringWithFormat:@"Path=%@", cookie.path]];
                            }
                            if (cookie.expiresDate != nil) {
                                [result appendString:[NSString stringWithFormat:@"; "]];
                                [result appendString:[NSString stringWithFormat:@"Expires=%@", [formatter stringFromDate:cookie.expiresDate]]];
                            }
                            [result appendString:[NSString stringWithFormat:@"; "]];
                            [result appendString:[NSString stringWithFormat:@"Version=%zd", cookie.version]];
                            [result appendString:[NSString stringWithFormat:@"\n"]];
                        }
                    }];
                [self addMessage:[NSString stringWithFormat:@"CallOnCookies:%@",result]];
            }];
    } else {
        [GoatWebViewPlugin resetSharedProcessPool];
        NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
        formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        [formatter setDateFormat:@"EEE, dd MMM yyyy HH:mm:ss zzz"];
        NSMutableString *result = [NSMutableString string];
        NSHTTPCookieStorage *cookieStorage = [NSHTTPCookieStorage sharedHTTPCookieStorage];
        if (cookieStorage == nil) {
            // cf. https://stackoverflow.com/questions/33876295/nshttpcookiestorage-sharedhttpcookiestorage-comes-up-empty-in-10-11
            cookieStorage = [NSHTTPCookieStorage sharedCookieStorageForGroupContainerIdentifier:@"Cookies"];
        }
        [[cookieStorage cookiesForURL:[NSURL URLWithString:[[NSString alloc] initWithUTF8String:url]]]
            enumerateObjectsUsingBlock:^(NSHTTPCookie *cookie, NSUInteger idx, BOOL *stop) {
                [result appendString:[NSString stringWithFormat:@"%@=%@", cookie.name, cookie.value]];
                if ([cookie.domain length] > 0) {
                    [result appendString:[NSString stringWithFormat:@"; "]];
                    [result appendString:[NSString stringWithFormat:@"Domain=%@", cookie.domain]];
                }
                if ([cookie.path length] > 0) {
                    [result appendString:[NSString stringWithFormat:@"; "]];
                    [result appendString:[NSString stringWithFormat:@"Path=%@", cookie.path]];
                }
                if (cookie.expiresDate != nil) {
                    [result appendString:[NSString stringWithFormat:@"; "]];
                    [result appendString:[NSString stringWithFormat:@"Expires=%@", [formatter stringFromDate:cookie.expiresDate]]];
                }
                [result appendString:[NSString stringWithFormat:@"; "]];
                [result appendString:[NSString stringWithFormat:@"Version=%zd", cookie.version]];
                [result appendString:[NSString stringWithFormat:@"\n"]];
            }];
        [self addMessage:[NSString stringWithFormat:@"CallOnCookies:%@",result]];
    }
}

// 0 Default, 1 NoCache, 2 CacheElseLoad, 3 CacheOnly(UniWebViewCacheMode). 범위를 벗어나면 Default다.
- (void)setCacheMode:(int)mode
{
    switch (mode) {
    case 1: cachePolicy = NSURLRequestReloadIgnoringLocalCacheData; break;
    case 2: cachePolicy = NSURLRequestReturnCacheDataElseLoad; break;
    case 3: cachePolicy = NSURLRequestReturnCacheDataDontLoad; break;
    default: cachePolicy = NSURLRequestUseProtocolCachePolicy; break;
    }
}

// 모든 웹뷰가 공유하는 리소스 캐시를, includeStorage이면 웹 저장소까지 지운다(쿠키 제외). 끝나면 OnCacheCleaned를 보낸다.
- (void)cleanCache:(int)requestId includeStorage:(BOOL)includeStorage
{
    NSMutableSet *types;
    if (includeStorage) {
        types = [[WKWebsiteDataStore allWebsiteDataTypes] mutableCopy];
        [types removeObject:WKWebsiteDataTypeCookies];
    } else {
        types = [NSMutableSet setWithObjects:WKWebsiteDataTypeMemoryCache, WKWebsiteDataTypeDiskCache, nil];
    }
    [[WKWebsiteDataStore defaultDataStore] removeDataOfTypes:types
                                               modifiedSince:[NSDate dateWithTimeIntervalSince1970:0]
                                           completionHandler:^{
                                               [self sendMessage:@"OnCacheCleaned" fields:@{@"requestId": @(requestId)}];
                                           }];
}

- (void)webViewWebContentProcessDidTerminate:(WKWebView *)webView
{
    [self sendLoadingError:@"RENDERER" code:-1 message:@"webViewWebContentProcessDidTerminate" url:nil];
}

- (void)windowWillClose:(NSNotification *)notification
{
    [self sendLoadingError:@"RENDERER" code:-1 message:@"windowWillClose" url:nil];
}

- (void)webView:(WKWebView *)webView didFailProvisionalNavigation:(WKNavigation *)navigation withError:(NSError *)error
{
    [self sendNavigationError:error];
}

- (void)webView:(WKWebView *)webView didFailNavigation:(WKNavigation *)navigation withError:(NSError *)error
{
    [self sendNavigationError:error];
}

- (void)webView:(WKWebView *)wkWebView decidePolicyForNavigationAction:(WKNavigationAction *)navigationAction decisionHandler:(void (^)(WKNavigationActionPolicy))decisionHandler
{
    if (webView == nil) {
        decisionHandler(WKNavigationActionPolicyCancel);
        return;
    }
    NSString *url = [[navigationAction.request URL] absoluteString];
    BOOL pass = YES;
    if (allowRegex != nil && [allowRegex firstMatchInString:url options:0 range:NSMakeRange(0, url.length)]) {
         pass = YES;
    } else if (denyRegex != nil && [denyRegex firstMatchInString:url options:0 range:NSMakeRange(0, url.length)]) {
         pass = NO;
    }
    if (!pass) {
        decisionHandler(WKNavigationActionPolicyCancel);
        return;
    }
    if ([url rangeOfString:@"//itunes.apple.com/"].location != NSNotFound) {
        [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:url]];
        decisionHandler(WKNavigationActionPolicyCancel);
    } else if ([url hasPrefix:@"unity:"]) {
        [self sendMessage:@"OnMessageReceived"
                   fields:@{@"message": [url substringFromIndex:6], @"origin": [self currentOrigin]}];
        decisionHandler(WKNavigationActionPolicyCancel);
    } else if (hookRegex != nil && [hookRegex firstMatchInString:url options:0 range:NSMakeRange(0, url.length)]) {
        [self addMessage:[NSString stringWithFormat:@"CallOnHooked:%@",url]];
        decisionHandler(WKNavigationActionPolicyCancel);
    } else if (navigationAction.navigationType == WKNavigationTypeLinkActivated
               && (!navigationAction.targetFrame || !navigationAction.targetFrame.isMainFrame)) {
        // cf. for target="_blank", cf. http://qiita.com/ShingoFukuyama/items/b3a1441025a36ab7659c
        [webView loadRequest:navigationAction.request];
        decisionHandler(WKNavigationActionPolicyCancel);
    } else {
        if (navigationAction.targetFrame != nil && navigationAction.targetFrame.isMainFrame) {
            // If the custom header is not attached, give it and make a request again.
            if (![self isSetupedCustomHeader:[navigationAction request]]) {
                decisionHandler(WKNavigationActionPolicyCancel);
                [webView loadRequest:[self constructionCustomHeader:navigationAction.request]];
                return;
            }
        }
        httpErrorStatus = 0;
        [self sendMessage:@"OnPageStarted" fields:@{@"url": url}];
        decisionHandler(WKNavigationActionPolicyAllow);
    }
}

- (void)webView:(WKWebView *)webView decidePolicyForNavigationResponse:(WKNavigationResponse *)navigationResponse decisionHandler:(void (^)(WKNavigationResponsePolicy))decisionHandler {

    if ([navigationResponse.response isKindOfClass:[NSHTTPURLResponse class]]) {

        NSHTTPURLResponse * response = (NSHTTPURLResponse *)navigationResponse.response;
        if (response.statusCode >= 400) {
            // Android처럼 별도 이벤트 없이 OnPageFinished의 statusCode로 알린다.
            httpErrorStatus = response.statusCode;
        }

    }
    decisionHandler(WKNavigationResponsePolicyAllow);
}

- (void)userContentController:(WKUserContentController *)userContentController
      didReceiveScriptMessage:(WKScriptMessage *)message {

    if ([message.name isEqualToString:@"goatConsole"]) {
        // iOS WebViewConsoleMessage(body:)와 같은 검사. level·message가 맞지 않으면 버린다.
        if (![message.body isKindOfClass:[NSDictionary class]])
            return;
        NSDictionary *body = message.body;
        NSString *level = body[@"level"];
        NSString *text = body[@"message"];
        if (![level isKindOfClass:[NSString class]] || ![text isKindOfClass:[NSString class]])
            return;
        if (![@[@"DEBUG", @"LOG", @"WARNING", @"ERROR"] containsObject:level])
            return;
        NSString *source = [body[@"source"] isKindOfClass:[NSString class]] ? body[@"source"] : @"";
        NSNumber *line = [body[@"line"] isKindOfClass:[NSNumber class]] ? body[@"line"] : @0;
        [self sendMessage:@"OnConsoleMessage" fields:@{@"level": level, @"message": text, @"source": source, @"line": line}];
        return;
    }
    if (![message.name isEqualToString:@"unityControl"])
        return;
    // Log out the message received
    //NSLog(@"Received event %@", message.body);
    if (![message.body isKindOfClass:[NSString class]])
        return;
    WKSecurityOrigin *securityOrigin = message.frameInfo.securityOrigin;
    NSString *origin = (securityOrigin.port == 0)
        ? [NSString stringWithFormat:@"%@://%@", securityOrigin.protocol, securityOrigin.host]
        : [NSString stringWithFormat:@"%@://%@:%ld", securityOrigin.protocol, securityOrigin.host, (long)securityOrigin.port];
    [self sendMessage:@"OnMessageReceived" fields:@{@"message": message.body, @"origin": origin}];

    /*
    // Then pull something from the device using the message body
    NSString *version = [[UIDevice currentDevice] valueForKey:message.body];

    // Execute some JavaScript using the result?
    NSString *exec_template = @"set_headline(\"received: %@\");";
    NSString *exec = [NSString stringWithFormat:exec_template, version];
    [webView evaluateJavaScript:exec completionHandler:nil];
    */
}

- (void)observeValueForKeyPath:(NSString *)keyPath
                      ofObject:(id)object
                        change:(NSDictionary *)change
                       context:(void *)context {
    if (webView == nil)
        return;

    if ([keyPath isEqualToString:@"loading"] && [[change objectForKey:NSKeyValueChangeNewKey] intValue] == 0
        && [webView URL] != nil) {
        [self sendMessage:@"OnPageFinished"
                   fields:@{@"url": [[webView URL] absoluteString], @"statusCode": @(httpErrorStatus > 0 ? httpErrorStatus : 200)}];
        httpErrorStatus = 0;
    }
}

// 이벤트 이름과 필드는 iOS·Android Unity 래퍼와 같다. C#은 첫 ':' 앞을 메서드 이름, 뒤를 JSON으로 읽는다.
- (void)sendMessage:(NSString *)method fields:(NSDictionary *)fields
{
    NSData *data = [NSJSONSerialization dataWithJSONObject:fields options:0 error:nil];
    if (data == nil)
        return;
    [self addMessage:[NSString stringWithFormat:@"%@:%@", method, [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding]]];
}

- (void)sendLoadingError:(NSString *)kind code:(NSInteger)code message:(NSString *)message url:(NSString *)url
{
    [self sendMessage:@"OnLoadingErrorReceived"
               fields:@{@"kind": kind, @"errorCode": @(code), @"errorMessage": message ?: @"", @"url": url ?: [NSNull null]}];
}

- (void)sendNavigationError:(NSError *)error
{
    NSString *url = error.userInfo[NSURLErrorFailingURLStringErrorKey];
    if (url == nil)
        url = [error.userInfo[NSURLErrorFailingURLErrorKey] absoluteString];
    [self sendLoadingError:@"NETWORK" code:error.code message:error.localizedDescription url:url];
}

- (NSString *)currentOrigin
{
    NSURL *url = [webView URL];
    if (url.scheme == nil || url.host == nil)
        return @"";
    return (url.port == nil)
        ? [NSString stringWithFormat:@"%@://%@", url.scheme, url.host]
        : [NSString stringWithFormat:@"%@://%@:%@", url.scheme, url.host, url.port];
}

- (void)addMessage:(NSString*)msg
{
    @synchronized(messages) {
        [messages addObject:msg];
    }
}

- (NSString *)getMessage
{
    NSString *ret = nil;
    @synchronized(messages) {
        if ([messages count] > 0) {
            ret = [messages[0] copy];
            [messages removeObjectAtIndex:0];
        }
    }
    return ret;
}

- (void)setRect:(int)width height:(int)height
{
    if (webView == nil)
        return;
    NSRect frame;
    frame.size.width = width;
    frame.size.height = height;
    frame.origin.x = 0;
    frame.origin.y = 0;
    webView.frame = frame;
    bitmap = nil;
    if (window != nil) {
        frame.origin = window.frame.origin;
        [window setFrame:frame display:YES];
    }
}

- (void)setVisibility:(BOOL)visibility
{
    if (webView == nil)
        return;
    webView.hidden = visibility ? NO : YES;
}

- (BOOL)isSetupedCustomHeader:(NSURLRequest *)targetRequest
{
    // Check for additional custom header.
    for (NSString *key in [customRequestHeader allKeys]) {
        if (![[[targetRequest allHTTPHeaderFields] objectForKey:key] isEqualToString:[customRequestHeader objectForKey:key]]) {
            return NO;
        }
    }
    return YES;
}

- (NSURLRequest *)constructionCustomHeader:(NSURLRequest *)originalRequest
{
    NSMutableURLRequest *convertedRequest = originalRequest.mutableCopy;
    for (NSString *key in [customRequestHeader allKeys]) {
        [convertedRequest setValue:customRequestHeader[key] forHTTPHeaderField:key];
    }
    return convertedRequest;
}

- (BOOL)setURLPattern:(const char *)allowPattern and:(const char *)denyPattern and:(const char *)hookPattern
{
    NSError *err = nil;
    NSRegularExpression *allow = nil;
    NSRegularExpression *deny = nil;
    NSRegularExpression *hook = nil;
    if (allowPattern == nil || *allowPattern == '\0') {
        allow = nil;
    } else {
        allow
            = [NSRegularExpression
                regularExpressionWithPattern:[NSString stringWithUTF8String:allowPattern]
                                     options:0
                                       error:&err];
        if (err != nil) {
            return NO;
        }
    }
    if (denyPattern == nil || *denyPattern == '\0') {
        deny = nil;
    } else {
        deny
            = [NSRegularExpression
                regularExpressionWithPattern:[NSString stringWithUTF8String:denyPattern]
                                     options:0
                                       error:&err];
        if (err != nil) {
            return NO;
        }
    }
    if (hookPattern == nil || *hookPattern == '\0') {
        hook = nil;
    } else {
        hook
            = [NSRegularExpression
                regularExpressionWithPattern:[NSString stringWithUTF8String:hookPattern]
                                     options:0
                                       error:&err];
        if (err != nil) {
            return NO;
        }
    }
    allowRegex = allow;
    denyRegex = deny;
    hookRegex = hook;
    return YES;
}

- (void)loadURL:(const char *)url
{
    if (webView == nil)
        return;
    NSString *urlStr = [NSString stringWithUTF8String:url];
    NSURL *nsurl = [NSURL URLWithString:urlStr];
    NSURLRequest *request = [NSURLRequest requestWithURL:nsurl cachePolicy:cachePolicy timeoutInterval:60];

    if ([nsurl.absoluteString hasPrefix:@"file:"]) {
        NSURL *top = [NSURL URLWithString:[[nsurl absoluteString] stringByDeletingLastPathComponent]];
        [webView loadFileURL:nsurl allowingReadAccessToURL:top];
    } else {
        [webView loadRequest:request];
    }
}

- (void)loadHTML:(const char *)html baseURL:(const char *)baseUrl
{
    if (webView == nil)
        return;
    NSString *htmlStr = [NSString stringWithUTF8String:html];
    NSString *baseStr = [NSString stringWithUTF8String:baseUrl];
    NSURL *baseNSUrl = [NSURL URLWithString:baseStr];
    [webView loadHTMLString:htmlStr baseURL:baseNSUrl];
}

- (void)evaluateJS:(const char *)js
{
    if (webView == nil)
        return;
    NSString *jsStr = [NSString stringWithUTF8String:js];
    [webView evaluateJavaScript:jsStr completionHandler:nil];
}

// 결과를 iOS·Android와 같이 OnJavaScriptResult로 보낸다. result는 JSON 문자열이며, 오류·undefined·JSON으로 쓸 수 없는 값은 null이다.
- (void)evaluateJavaScript:(const char *)js requestId:(int)requestId
{
    if (webView == nil)
        return;
    NSString *jsStr = [NSString stringWithUTF8String:js];
    [webView evaluateJavaScript:jsStr completionHandler:^(id result, NSError *error) {
        id value = [NSNull null];
        if (error == nil && result != nil && [NSJSONSerialization isValidJSONObject:@[result]]) {
            NSData *data = [NSJSONSerialization dataWithJSONObject:result options:NSJSONWritingFragmentsAllowed error:nil];
            if (data != nil)
                value = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
        }
        [self sendMessage:@"OnJavaScriptResult" fields:@{@"requestId": @(requestId), @"result": value}];
    }];
}

- (int)progress
{
    if (webView == nil)
        return 0;
    return (int)([webView estimatedProgress] * 100);
}

- (BOOL)canGoBack
{
    if (webView == nil)
        return false;
    return [webView canGoBack];
}

- (BOOL)canGoForward
{
    if (webView == nil)
        return false;
    return [webView canGoForward];
}

- (void)goBack
{
    if (webView == nil)
        return;
    [webView goBack];
}

- (void)goForward
{
    if (webView == nil)
        return;
    [webView goForward];
}

- (void)reload
{
    if (webView == nil)
        return;
    [webView reload];
}

- (void)sendMouseEvent:(int)x y:(int)y deltaY:(float)deltaY mouseState:(int)mouseState
{
    if (webView == nil)
        return;
    NSView *view = webView;
    NSGraphicsContext *context = [NSGraphicsContext currentContext];
    // use the real window number (with 0, [event window] becomes nil and breaks AppKit's event routing)
    NSInteger windowNumber = (window != nil) ? window.windowNumber : 0;
    [self runBlock:^{
            NSPoint location = NSMakePoint(x, y);
            NSTimeInterval now = GetCurrentEventTime();
            NSEvent *event;
            switch (mouseState) {
            case 1:
                // double-click detection (cf. WebKit's updateClickCountForButton; increment if within 1s at the same position)
                if (now - self->lastClickTime0 < 1.0 && NSEqualPoints(location, self->lastClickPos0)) {
                    self->clickCount0 += 1;
                } else {
                    self->clickCount0 = 1;
                }
                self->lastClickTime0 = now;
                self->lastClickPos0 = location;
                event = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown
                                           location:location modifierFlags:0
                                          timestamp:now windowNumber:windowNumber
                                            context:context eventNumber:++self->eventNumber0
                                         clickCount:self->clickCount0 pressure:1];
                // find the actual target subview via hitTest and dispatch to it (fall back to webView; cf. WebKit)
                [([view hitTest:location] ?: view) mouseDown:event];
                break;
            case 2:
                event = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDragged
                                           location:location modifierFlags:0
                                          timestamp:now windowNumber:windowNumber
                                            context:context eventNumber:++self->eventNumber0
                                         clickCount:self->clickCount0 pressure:1];
                // send drags directly to webView so drag-scrolling outside the view works (cf. WebKit)
                [view mouseDragged:event];
                break;
            case 3:
                // keep the mouse up clickCount the same as the mouse down (do not use 0)
                event = [NSEvent mouseEventWithType:NSEventTypeLeftMouseUp
                                           location:location modifierFlags:0
                                          timestamp:now windowNumber:windowNumber
                                            context:context eventNumber:++self->eventNumber0
                                         clickCount:self->clickCount0 pressure:0];
                [([view hitTest:location] ?: view) mouseUp:event];
                break;
            default:
                // mouse move (hover); skip while scrolling (deltaY != 0)
                if (deltaY == 0) {
                    event = [NSEvent mouseEventWithType:NSEventTypeMouseMoved
                                               location:location modifierFlags:0
                                              timestamp:now windowNumber:windowNumber
                                                context:context eventNumber:++self->eventNumber0
                                             clickCount:0 pressure:0];
                    // note: mouseMoved may be ignored for an offscreen WKWebView
                    [view mouseMoved:event];
                }
                break;
            }
            if (deltaY != 0) {
                CGEventRef cgEvent = CGEventCreateScrollWheelEvent(NULL, kCGScrollEventUnitLine, 1, deltaY * 3, 0);
                // 그대로 두면 실제 커서 위치로 만들어져 WebKit이 엉뚱한 곳을 스크롤한다(안쪽 overflow 요소가 안 움직임).
                // 창이 붙지 않은 이벤트는 화면 좌표가 그대로 locationInWindow가 되므로, 화면 좌표가 (x, y)가 되게 넣는다.
                CGFloat primaryHeight = NSHeight(NSScreen.screens.firstObject.frame);
                CGEventSetLocation(cgEvent, CGPointMake(location.x, primaryHeight - location.y));
                NSEvent *scrollEvent = [NSEvent eventWithCGEvent:cgEvent];
                CFRelease(cgEvent);
                [view scrollWheel:scrollEvent];
            }
        }];
}

- (void)sendKeyEvent:(int)x y:(int)y keyChars:(char *)keyChars keyCode:(unsigned short)keyCode keyState:(int)keyState
{
    if (webView == nil)
        return;
    NSView *view = webView;
    NSGraphicsContext *context = [NSGraphicsContext currentContext];
    NSString *characters = [NSString stringWithUTF8String:keyChars];
    CGKeyCode cgKeyCode = 0;
    if (0xf700 <= keyCode && keyCode <= 0xf8ff
        && _nskey2cgkey.find(keyCode) != _nskey2cgkey.end())
        cgKeyCode = _nskey2cgkey.at(keyCode);
    [self runBlock:^{
            NSEvent *event;
            switch (keyState) {
            case 1:
                event = [NSEvent keyEventWithType:NSEventTypeKeyDown
                                         location:NSMakePoint(x, y) modifierFlags:0
                                        timestamp:GetCurrentEventTime() windowNumber:0
                                          context:context
                                       characters:characters
                                 charactersIgnoringModifiers:characters
                                        isARepeat:NO keyCode:keyCode];
                [view interpretKeyEvents:[NSArray arrayWithObject:event]];
                // if (CGEventSourceKeyState(kCGEventSourceStateCombinedSessionState, cgKeyCode)) {
                //     [view keyDown:event];
                // } else {
                //     [view interpretKeyEvents:[NSArray arrayWithObject:event]];
                // }
                break;
            case 2:
                event = [NSEvent keyEventWithType:NSEventTypeKeyDown
                                         location:NSMakePoint(x, y) modifierFlags:0
                                        timestamp:GetCurrentEventTime() windowNumber:0
                                          context:context
                                       characters:characters
                                 charactersIgnoringModifiers:characters
                                        isARepeat:YES keyCode:keyCode];
                [view interpretKeyEvents:[NSArray arrayWithObject:event]];
                // if (CGEventSourceKeyState(kCGEventSourceStateCombinedSessionState, cgKeyCode)) {
                //     [view keyDown:event];
                // } else {
                //     [view interpretKeyEvents:[NSArray arrayWithObject:event]];
                // }
                break;
            case 3:
                event = [NSEvent keyEventWithType:NSEventTypeKeyUp
                                         location:NSMakePoint(x, y) modifierFlags:0
                                        timestamp:GetCurrentEventTime() windowNumber:0
                                          context:context
                                       characters:characters
                                 charactersIgnoringModifiers:characters
                                        isARepeat:NO keyCode:keyCode];
                [view interpretKeyEvents:[NSArray arrayWithObject:event]];
                // if (CGEventSourceKeyState(kCGEventSourceStateCombinedSessionState, cgKeyCode)) {
                //     [view keyDown:event];
                // } else {
                //     [view interpretKeyEvents:[NSArray arrayWithObject:event]];
                // }
                break;
            default:
                break;
            }
        }];
}

- (void)update:(BOOL)refreshBitmap with:(int)devicePixelRatio
{
    if (webView == nil)
        return;
    if (refreshBitmap) {
        @synchronized(self) {
            if (inRendering)
                return;
            inRendering = YES;
        }
        if (devicePixelRatio < 1)
            devicePixelRatio = 1;
        else if (devicePixelRatio > 2)
            devicePixelRatio = 2;
        // [webView cacheDisplayInRect:webView.frame toBitmapImageRep:bitmap];
        // bitmap = [webView bitmapImageRepForCachingDisplayInRect:webView.frame];
        NSRect rect = webView.frame;
        [self runBlock:^{
                WKSnapshotConfiguration *config = [WKSnapshotConfiguration new];
                config.rect = rect;
                config.snapshotWidth = @(rect.size.width * devicePixelRatio);
                [self->webView takeSnapshotWithConfiguration:config
                                           completionHandler:^(NSImage *nsImg, NSError *err) {
                        NSBitmapImageRep *rep = nil;
                        if (err == nil) {
                            rep = (NSBitmapImageRep *)[nsImg bestRepresentationForRect:rect context:nil hints:nil];
                            if (![rep isKindOfClass:[NSBitmapImageRep class]]) {
                                CGImageRef cgImg = [nsImg CGImageForProposedRect:NULL context:nil hints:nil];
                                rep = [[NSBitmapImageRep alloc] initWithCGImage:cgImg];
                            }
                        }
                        @synchronized(self) {
                            if (rep) {
                                self->bitmap = rep;
                            }
                            self->needsDisplay = YES;
                            self->inRendering = NO;
                        }
                    }];
            }];
    }
}

- (void)runBlock:(void (^)())block
{
    block();
    // if ([NSThread isMainThread]) {
    //     block();
    // } else {
    //     dispatch_sync(dispatch_get_main_queue(), block);
    // }
}

- (int)bitmapWide
{
    @synchronized(self) {
        return (bitmap == nil) ? 0 : (int)[bitmap pixelsWide];
    }
}

- (int)bitmapHigh
{
    @synchronized(self) {
        return (bitmap == nil) ? 0 : (int)[bitmap pixelsHigh];
    }
}

- (BOOL)bitmapARGB
{
    @synchronized(self) {
        return (bitmap == nil) ? false : (([bitmap bitmapFormat] & NSBitmapFormatAlphaFirst) ? true : false);
    }
}

- (void *)render:(void *)textureBuffer
{
    if (webView == nil)
        return nil;
    NSBitmapImageRep *bitmap0;
    @synchronized(self) {
        if (!needsDisplay)
            return nil;
        if (bitmap == nil)
            return nil;
        needsDisplay = NO;
        bitmap0 = bitmap;
    }
    if (textureBuffer == nil) {
        return (bitmap0 == nil) ? nil : (void *)[bitmap0 bitmapData];
    } else {
        unsigned char *data = [bitmap0 bitmapData];
        long size = [bitmap0 pixelsHigh] * [bitmap0 bytesPerRow];
        memcpy(textureBuffer, data, size);
        return textureBuffer;
    }
}

- (void)addCustomRequestHeader:(const char *)headerKey value:(const char *)headerValue
{
    NSString *keyString = [NSString stringWithUTF8String:headerKey];
    NSString *valueString = [NSString stringWithUTF8String:headerValue];

    [customRequestHeader setObject:valueString forKey:keyString];
}

- (void)removeCustomRequestHeader:(const char *)headerKey
{
    NSString *keyString = [NSString stringWithUTF8String:headerKey];

    if ([[customRequestHeader allKeys]containsObject:keyString]) {
        [customRequestHeader removeObjectForKey:keyString];
    }
}

- (void)clearCustomRequestHeader
{
    [customRequestHeader removeAllObjects];
}

- (const char *)getCustomRequestHeaderValue:(const char *)headerKey
{
    NSString *keyString = [NSString stringWithUTF8String:headerKey];
    NSString *result = [customRequestHeader objectForKey:keyString];
    if (!result) {
        return NULL;
    }

    const char *s = [result UTF8String];
    char *r = (char *)malloc(strlen(s) + 1);
    strcpy(r, s);
    return r;
}

@end

typedef void (*UnityRenderEventFunc)(int eventId);
#ifdef __cplusplus
extern "C" {
#endif
    const char *_CWebViewPlugin_GetAppPath(void);
    void _CWebViewPlugin_InitStatic(BOOL inEditor, BOOL useMetal);
    BOOL _CWebViewPlugin_IsInitialized(void *instance);
    void *_CWebViewPlugin_Init(
        const char *gameObject, BOOL transparent, BOOL zoom, int width, int height, const char *ua, BOOL separated);
    void _CWebViewPlugin_Destroy(void *instance);
    void _CWebViewPlugin_SetRect(void *instance, int width, int height);
    void _CWebViewPlugin_SetVisibility(void *instance, BOOL visibility);
    BOOL _CWebViewPlugin_SetURLPattern(void *instance, const char *allowPattern, const char *denyPattern, const char *hookPattern);
    void _CWebViewPlugin_LoadURL(void *instance, const char *url);
    void _CWebViewPlugin_LoadHTML(void *instance, const char *html, const char *baseUrl);
    void _CWebViewPlugin_EvaluateJS(void *instance, const char *url);
    void _CWebViewPlugin_EvaluateJavaScript(void *instance, int requestId, const char *js);
    int _CWebViewPlugin_Progress(void *instance);
    BOOL _CWebViewPlugin_CanGoBack(void *instance);
    BOOL _CWebViewPlugin_CanGoForward(void *instance);
    void _CWebViewPlugin_GoBack(void *instance);
    void _CWebViewPlugin_GoForward(void *instance);
    void _CWebViewPlugin_Reload(void *instance);
    void _CWebViewPlugin_SendMouseEvent(void *instance, int x, int y, float deltaY, int mouseState);
    void _CWebViewPlugin_SendKeyEvent(void *instance, int x, int y, char *keyChars, unsigned short keyCode, int keyState);
    void _CWebViewPlugin_Update(void *instance, BOOL refreshBitmap, int devicePixelRatio);
    int _CWebViewPlugin_BitmapWidth(void *instance);
    int _CWebViewPlugin_BitmapHeight(void *instance);
    BOOL _CWebViewPlugin_BitmapARGB(void *instance);
    void *_CWebViewPlugin_Render(void *instance, void *textureBuffer);
    void _CWebViewPlugin_AddCustomHeader(void *instance, const char *headerKey, const char *headerValue);
    void _CWebViewPlugin_RemoveCustomHeader(void *instance, const char *headerKey);
    void _CWebViewPlugin_ClearCustomHeader(void *instance);
    const char *_CWebViewPlugin_GetCustomHeaderValue(void *instance, const char *headerKey);
    void _CWebViewPlugin_ClearCookie(const char *url, const char *name);
    void _CWebViewPlugin_SetCacheMode(void *instance, int mode);
    void _CWebViewPlugin_CleanCache(void *instance, int requestId, BOOL includeStorage);
    void _CWebViewPlugin_ClearCookies();
    void _CWebViewPlugin_SaveCookies();
    void _CWebViewPlugin_GetCookies(void *instance, const char *url);
    const char *_CWebViewPlugin_GetMessage(void *instance);
#ifdef __cplusplus
}
#endif

const char *_CWebViewPlugin_GetAppPath(void)
{
    const char *s = [[[[NSBundle mainBundle] bundleURL] absoluteString] UTF8String];
    char *r = (char *)malloc(strlen(s) + 1);
    strcpy(r, s);
    return r;
}

void _CWebViewPlugin_InitStatic(BOOL inEditor, BOOL useMetal)
{
    s_inEditor = inEditor;
    s_useMetal = useMetal;
}

BOOL _CWebViewPlugin_IsInitialized(void *instance)
{
    if (instance == NULL)
        return NO;
    GoatWebViewPlugin *webViewPlugin = (__bridge GoatWebViewPlugin *)instance;
    return [webViewPlugin isInitialized];
}

void *_CWebViewPlugin_Init(
    const char *gameObject, BOOL transparent, BOOL zoom, int width, int height, const char *ua, BOOL separated)
{
    GoatWebViewPlugin *webViewPlugin = [[GoatWebViewPlugin alloc] initWithGameObject:gameObject transparent:transparent zoom:zoom width:width height:height ua:ua separated:separated];
    [_instances addObject:webViewPlugin];
    return (__bridge_retained void *)webViewPlugin;
}

void _CWebViewPlugin_Destroy(void *instance)
{
    GoatWebViewPlugin *webViewPlugin = (__bridge_transfer GoatWebViewPlugin *)instance;
    [_instances removeObject:webViewPlugin];
    [webViewPlugin dispose];
    webViewPlugin = nil;
}

void _CWebViewPlugin_SetRect(void *instance, int width, int height)
{
    GoatWebViewPlugin *webViewPlugin = (__bridge GoatWebViewPlugin *)instance;
    [webViewPlugin setRect:width height:height];
}

void _CWebViewPlugin_SetVisibility(void *instance, BOOL visibility)
{
    GoatWebViewPlugin *webViewPlugin = (__bridge GoatWebViewPlugin *)instance;
    [webViewPlugin setVisibility:visibility];
}

BOOL _CWebViewPlugin_SetURLPattern(void *instance, const char *allowPattern, const char *denyPattern, const char *hookPattern)
{
    GoatWebViewPlugin *webViewPlugin = (__bridge GoatWebViewPlugin *)instance;
    return [webViewPlugin setURLPattern:allowPattern and:denyPattern and:hookPattern];
}

void _CWebViewPlugin_LoadURL(void *instance, const char *url)
{
    GoatWebViewPlugin *webViewPlugin = (__bridge GoatWebViewPlugin *)instance;
    [webViewPlugin loadURL:url];
}

void _CWebViewPlugin_LoadHTML(void *instance, const char *html, const char *baseUrl)
{
    GoatWebViewPlugin *webViewPlugin = (__bridge GoatWebViewPlugin *)instance;
    [webViewPlugin loadHTML:html baseURL:baseUrl];
}

void _CWebViewPlugin_EvaluateJS(void *instance, const char *js)
{
    GoatWebViewPlugin *webViewPlugin = (__bridge GoatWebViewPlugin *)instance;
    [webViewPlugin evaluateJS:js];
}

void _CWebViewPlugin_EvaluateJavaScript(void *instance, int requestId, const char *js)
{
    GoatWebViewPlugin *webViewPlugin = (__bridge GoatWebViewPlugin *)instance;
    [webViewPlugin evaluateJavaScript:js requestId:requestId];
}

int _CWebViewPlugin_Progress(void *instance)
{
    GoatWebViewPlugin *webViewPlugin = (__bridge GoatWebViewPlugin *)instance;
    return [webViewPlugin progress];
}

BOOL _CWebViewPlugin_CanGoBack(void *instance)
{
    GoatWebViewPlugin *webViewPlugin = (__bridge GoatWebViewPlugin *)instance;
    return [webViewPlugin canGoBack];
}

BOOL _CWebViewPlugin_CanGoForward(void *instance)
{
    GoatWebViewPlugin *webViewPlugin = (__bridge GoatWebViewPlugin *)instance;
    return [webViewPlugin canGoForward];
}

void _CWebViewPlugin_GoBack(void *instance)
{
    GoatWebViewPlugin *webViewPlugin = (__bridge GoatWebViewPlugin *)instance;
    [webViewPlugin goBack];
}

void _CWebViewPlugin_GoForward(void *instance)
{
    GoatWebViewPlugin *webViewPlugin = (__bridge GoatWebViewPlugin *)instance;
    [webViewPlugin goForward];
}

void _CWebViewPlugin_Reload(void *instance)
{
    GoatWebViewPlugin *webViewPlugin = (__bridge GoatWebViewPlugin *)instance;
    [webViewPlugin reload];
}

void _CWebViewPlugin_SendMouseEvent(void *instance, int x, int y, float deltaY, int mouseState)
{
    GoatWebViewPlugin *webViewPlugin = (__bridge GoatWebViewPlugin *)instance;
    [webViewPlugin sendMouseEvent:x y:y deltaY:deltaY mouseState:mouseState];
}

void _CWebViewPlugin_SendKeyEvent(void *instance, int x, int y, char *keyChars, unsigned short keyCode, int keyState)
{
    GoatWebViewPlugin *webViewPlugin = (__bridge GoatWebViewPlugin *)instance;
    [webViewPlugin sendKeyEvent:x y:y keyChars:keyChars keyCode:keyCode keyState:keyState];
}

void _CWebViewPlugin_Update(void *instance, BOOL refreshBitmap, int devicePixelRatio)
{
    GoatWebViewPlugin *webViewPlugin = (__bridge GoatWebViewPlugin *)instance;
    [webViewPlugin update:refreshBitmap with:devicePixelRatio];
}

int _CWebViewPlugin_BitmapWidth(void *instance)
{
    GoatWebViewPlugin *webViewPlugin = (__bridge GoatWebViewPlugin *)instance;
    return [webViewPlugin bitmapWide];
}

int _CWebViewPlugin_BitmapHeight(void *instance)
{
    GoatWebViewPlugin *webViewPlugin = (__bridge GoatWebViewPlugin *)instance;
    return [webViewPlugin bitmapHigh];
}

BOOL _CWebViewPlugin_BitmapARGB(void *instance)
{
    GoatWebViewPlugin *webViewPlugin = (__bridge GoatWebViewPlugin *)instance;
    return [webViewPlugin bitmapARGB];
}

void *_CWebViewPlugin_Render(void *instance, void *textureBuffer)
{
    GoatWebViewPlugin *webViewPlugin = (__bridge GoatWebViewPlugin *)instance;
    return [webViewPlugin render:textureBuffer];
}

void _CWebViewPlugin_AddCustomHeader(void *instance, const char *headerKey, const char *headerValue)
{
    GoatWebViewPlugin *webViewPlugin = (__bridge GoatWebViewPlugin *)instance;
    [webViewPlugin addCustomRequestHeader:headerKey value:headerValue];
}

void _CWebViewPlugin_RemoveCustomHeader(void *instance, const char *headerKey)
{
    GoatWebViewPlugin *webViewPlugin = (__bridge GoatWebViewPlugin *)instance;
    [webViewPlugin removeCustomRequestHeader:headerKey];
}

const char *_CWebViewPlugin_GetCustomHeaderValue(void *instance, const char *headerKey)
{
    GoatWebViewPlugin *webViewPlugin = (__bridge GoatWebViewPlugin *)instance;
    return [webViewPlugin getCustomRequestHeaderValue:headerKey];
}

void _CWebViewPlugin_ClearCustomHeader(void *instance)
{
    GoatWebViewPlugin *webViewPlugin = (__bridge GoatWebViewPlugin *)instance;
    [webViewPlugin clearCustomRequestHeader];
}

void _CWebViewPlugin_ClearCookie(const char *url, const char *name)
{
    [GoatWebViewPlugin clearCookie:name of:url];
}

void _CWebViewPlugin_SetCacheMode(void *instance, int mode)
{
    GoatWebViewPlugin *webViewPlugin = (__bridge GoatWebViewPlugin *)instance;
    [webViewPlugin setCacheMode:mode];
}

void _CWebViewPlugin_CleanCache(void *instance, int requestId, BOOL includeStorage)
{
    GoatWebViewPlugin *webViewPlugin = (__bridge GoatWebViewPlugin *)instance;
    [webViewPlugin cleanCache:requestId includeStorage:includeStorage];
}

void _CWebViewPlugin_ClearCookies()
{
    [GoatWebViewPlugin clearCookies];
}

void _CWebViewPlugin_SaveCookies()
{
    [GoatWebViewPlugin saveCookies];
}

void _CWebViewPlugin_GetCookies(void *instance, const char *url)
{
    GoatWebViewPlugin *webViewPlugin = (__bridge GoatWebViewPlugin *)instance;
    [webViewPlugin getCookies:url];
}

const char *_CWebViewPlugin_GetMessage(void *instance)
{
    GoatWebViewPlugin *webViewPlugin = (__bridge GoatWebViewPlugin *)instance;
    NSString *message = [webViewPlugin getMessage];
    if (message == nil)
        return NULL;
    const char *s = [message UTF8String];
    char *r = (char *)malloc(strlen(s) + 1);
    strcpy(r, s);
    return r;
}
