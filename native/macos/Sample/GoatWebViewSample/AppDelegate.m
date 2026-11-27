#import <Cocoa/Cocoa.h>
#import "EditorWebView.h"

static NSString *const DefaultURL = @"https://example.com";

/// 주소 입력줄, Unity Editor와 같은 방식으로 그린 웹뷰, 플러그인 메시지 로그를 가진 창 하나.
@interface AppDelegate : NSObject <NSApplicationDelegate>
@end

@implementation AppDelegate {
    NSWindow *_window;
    NSTextField *_urlField;
    EditorWebView *_webView;
    NSTextView *_logView;
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification
{
    [self buildMenu];

    _window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 1000, 760)
                                          styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
                                                    | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable
                                            backing:NSBackingStoreBuffered
                                              defer:NO];
    _window.title = @"Goat WebView (Editor 렌더링)";
    NSView *content = _window.contentView;
    CGFloat width = content.bounds.size.width;
    CGFloat height = content.bounds.size.height;
    const CGFloat barHeight = 44, logHeight = 160;

    // 위: 주소 입력과 이동 버튼
    NSView *bar = [[NSView alloc] initWithFrame:NSMakeRect(0, height - barHeight, width, barHeight)];
    bar.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin;
    NSArray *buttons = @[@[@"◀", @"goBack:"], @[@"▶", @"goForward:"], @[@"↻", @"reload:"]];
    CGFloat x = 8;
    for (NSArray *item in buttons) {
        NSButton *button = [NSButton buttonWithTitle:item[0] target:self action:NSSelectorFromString(item[1])];
        button.frame = NSMakeRect(x, 8, 40, 28);
        [bar addSubview:button];
        x += 44;
    }
    NSButton *load = [NSButton buttonWithTitle:@"Load" target:self action:@selector(load:)];
    load.frame = NSMakeRect(width - 80, 8, 72, 28);
    load.autoresizingMask = NSViewMinXMargin;
    [bar addSubview:load];
    _urlField = [NSTextField textFieldWithString:DefaultURL];
    _urlField.frame = NSMakeRect(x + 4, 11, width - x - 92, 22);
    _urlField.autoresizingMask = NSViewWidthSizable;
    _urlField.target = self;
    _urlField.action = @selector(load:);
    [bar addSubview:_urlField];
    [content addSubview:bar];

    // 아래: 플러그인 메시지 로그
    NSScrollView *logScroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, width, logHeight)];
    logScroll.autoresizingMask = NSViewWidthSizable | NSViewMaxYMargin;
    logScroll.hasVerticalScroller = YES;
    _logView = [[NSTextView alloc] initWithFrame:logScroll.bounds];
    _logView.editable = NO;
    _logView.font = [NSFont monospacedSystemFontOfSize:11 weight:NSFontWeightRegular];
    _logView.autoresizingMask = NSViewWidthSizable;
    logScroll.documentView = _logView;
    [content addSubview:logScroll];

    // 가운데: 웹뷰
    _webView = [[EditorWebView alloc] initWithFrame:NSMakeRect(0, logHeight, width, height - barHeight - logHeight)];
    _webView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    __weak typeof(self) weakSelf = self;
    _webView.onMessage = ^(NSString *message) { [weakSelf appendLog:message]; };
    [content addSubview:_webView];

    [_window center];
    [_window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    [_webView loadURL:DefaultURL];
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender
{
    return YES;
}

- (void)applicationWillTerminate:(NSNotification *)notification
{
    [_webView destroy];
}

- (void)load:(id)sender
{
    [_webView loadURL:[_urlField.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet]];
}

- (void)goBack:(id)sender
{
    [_webView goBack];
}

- (void)goForward:(id)sender
{
    [_webView goForward];
}

- (void)reload:(id)sender
{
    [_webView reload];
}

- (void)appendLog:(NSString *)message
{
    NSString *line = [message stringByAppendingString:@"\n"];
    [_logView.textStorage appendAttributedString:[[NSAttributedString alloc] initWithString:line
                                                                                 attributes:@{NSFontAttributeName: _logView.font,
                                                                                              NSForegroundColorAttributeName: NSColor.textColor}]];
    [_logView scrollToEndOfDocument:nil];
}

// 종료(⌘Q)와 주소 입력줄의 복사·붙여넣기만 있는 최소 메뉴
- (void)buildMenu
{
    NSMenu *mainMenu = [NSMenu new];
    NSMenu *appMenu = [NSMenu new];
    [appMenu addItemWithTitle:@"Quit" action:@selector(terminate:) keyEquivalent:@"q"];
    [mainMenu addItemWithTitle:@"" action:nil keyEquivalent:@""].submenu = appMenu;

    NSMenu *editMenu = [[NSMenu alloc] initWithTitle:@"Edit"];
    [editMenu addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
    [editMenu addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
    [editMenu addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
    [editMenu addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
    [mainMenu addItemWithTitle:@"Edit" action:nil keyEquivalent:@""].submenu = editMenu;
    NSApp.mainMenu = mainMenu;
}

@end

int main(int argc, const char *argv[])
{
    @autoreleasepool {
        NSApplication *application = [NSApplication sharedApplication];
        AppDelegate *delegate = [AppDelegate new];
        application.delegate = delegate;
        [application setActivationPolicy:NSApplicationActivationPolicyRegular];
        [application run];
    }
    return 0;
}
