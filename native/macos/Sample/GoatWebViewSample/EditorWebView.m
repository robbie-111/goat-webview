#import "EditorWebView.h"
#import "GoatWebViewPlugin.h"

@implementation EditorWebView {
    void *_instance;
    NSTimer *_timer;
    CGImageRef _image;
    NSTrackingArea *_trackingArea;
    NSPoint _lastMousePoint;
}

- (instancetype)initWithFrame:(NSRect)frame
{
    self = [super initWithFrame:frame];
    if (self) {
        // Unity Editor와 같은 순서: 정적 초기화 → 인스턴스 생성 → 보이기
        _CWebViewPlugin_InitStatic(YES, NO);
        _instance = _CWebViewPlugin_Init("GoatWebViewSample", NO, NO, (int)frame.size.width, (int)frame.size.height, NULL, NO);
        _CWebViewPlugin_SetVisibility(_instance, YES);
        // Unity의 Update처럼 매 프레임 메시지를 꺼내고 비트맵을 갱신한다. 창을 끄는 중에도 돌도록 common 모드에 둔다.
        _timer = [NSTimer timerWithTimeInterval:1.0 / 60 target:self selector:@selector(tick) userInfo:nil repeats:YES];
        [[NSRunLoop currentRunLoop] addTimer:_timer forMode:NSRunLoopCommonModes];
    }
    return self;
}

- (void)dealloc
{
    [self destroy];
}

- (void)destroy
{
    [_timer invalidate];
    _timer = nil;
    if (_instance) {
        _CWebViewPlugin_Destroy(_instance);
        _instance = NULL;
    }
    if (_image) {
        CGImageRelease(_image);
        _image = NULL;
    }
}

- (void)loadURL:(NSString *)url
{
    if (_instance && url.length > 0) _CWebViewPlugin_LoadURL(_instance, url.UTF8String);
}

- (void)goBack
{
    if (_instance) _CWebViewPlugin_GoBack(_instance);
}

- (void)goForward
{
    if (_instance) _CWebViewPlugin_GoForward(_instance);
}

- (void)reload
{
    if (_instance) _CWebViewPlugin_Reload(_instance);
}

#pragma mark - 프레임

- (void)tick
{
    if (!_instance) return;

    // 플러그인이 malloc한 문자열이므로 읽은 뒤 해제한다(Unity는 string 반환 마샬링이 해제).
    const char *message;
    while ((message = _CWebViewPlugin_GetMessage(_instance)) != NULL) {
        NSString *text = [NSString stringWithUTF8String:message];
        free((void *)message);
        if (text && self.onMessage) self.onMessage(text);
    }

    CGFloat scale = self.window.backingScaleFactor > 0 ? self.window.backingScaleFactor : 1;
    _CWebViewPlugin_Update(_instance, YES, (int)scale);
    // 새 비트맵이 있을 때만 포인터를 준다.
    void *pixels = _CWebViewPlugin_Render(_instance, NULL);
    if (!pixels) return;
    int width = _CWebViewPlugin_BitmapWidth(_instance);
    int height = _CWebViewPlugin_BitmapHeight(_instance);
    if (width <= 0 || height <= 0) return;

    // Unity와 같이 한 행이 width * 4바이트라고 보고 읽는다. 위→아래 행 순서다.
    size_t bytesPerRow = (size_t)width * 4;
    CFDataRef data = CFDataCreate(NULL, pixels, (CFIndex)(bytesPerRow * height));
    CGDataProviderRef provider = CGDataProviderCreateWithCFData(data);
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
    CGBitmapInfo info = kCGBitmapByteOrder32Big
        | (_CWebViewPlugin_BitmapARGB(_instance) ? kCGImageAlphaPremultipliedFirst : kCGImageAlphaPremultipliedLast);
    CGImageRef image = CGImageCreate(width, height, 8, 32, bytesPerRow, colorSpace, info, provider, NULL, false, kCGRenderingIntentDefault);
    CGColorSpaceRelease(colorSpace);
    CGDataProviderRelease(provider);
    CFRelease(data);

    if (_image) CGImageRelease(_image);
    _image = image;
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirtyRect
{
    [[NSColor windowBackgroundColor] setFill];
    NSRectFill(dirtyRect);
    if (_image) CGContextDrawImage(NSGraphicsContext.currentContext.CGContext, self.bounds, _image);
}

- (void)setFrameSize:(NSSize)newSize
{
    [super setFrameSize:newSize];
    if (_instance) _CWebViewPlugin_SetRect(_instance, (int)newSize.width, (int)newSize.height);
}

#pragma mark - 입력 (좌표는 Unity와 같이 뷰 좌하단 원점, 포인트 단위)

- (BOOL)acceptsFirstResponder
{
    return YES;
}

- (BOOL)acceptsFirstMouse:(NSEvent *)event
{
    return YES;
}

- (void)updateTrackingAreas
{
    [super updateTrackingAreas];
    if (_trackingArea) [self removeTrackingArea:_trackingArea];
    _trackingArea = [[NSTrackingArea alloc] initWithRect:self.bounds
                                                 options:NSTrackingMouseMoved | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect
                                                   owner:self
                                                userInfo:nil];
    [self addTrackingArea:_trackingArea];
}

// mouseState: 0 이동·휠, 1 누름, 2 드래그, 3 뗌 (GoatWebViewEditorView와 같다)
- (void)sendMouse:(NSEvent *)event state:(int)state deltaY:(float)deltaY
{
    if (!_instance) return;
    _lastMousePoint = [self convertPoint:event.locationInWindow fromView:nil];
    _CWebViewPlugin_SendMouseEvent(_instance, (int)_lastMousePoint.x, (int)_lastMousePoint.y, deltaY, state);
}

- (void)mouseDown:(NSEvent *)event
{
    [self.window makeFirstResponder:self];
    [self sendMouse:event state:1 deltaY:0];
}

- (void)mouseDragged:(NSEvent *)event
{
    [self sendMouse:event state:2 deltaY:0];
}

- (void)mouseUp:(NSEvent *)event
{
    [self sendMouse:event state:3 deltaY:0];
}

- (void)mouseMoved:(NSEvent *)event
{
    [self sendMouse:event state:0 deltaY:0];
}

- (void)scrollWheel:(NSEvent *)event
{
    // 플러그인은 위로 스크롤이 양수인 줄 단위 값을 받는다(Unity는 -Event.delta.y를 넘긴다).
    if (event.deltaY != 0) [self sendMouse:event state:0 deltaY:event.deltaY];
}

- (void)keyDown:(NSEvent *)event
{
    if (!_instance) return;
    // Unity처럼 입력 문자를 한 글자씩 넘기고, keyCode에는 그 문자 코드를 넣는다.
    NSString *characters = event.characters;
    for (NSUInteger i = 0; i < characters.length; i++) {
        NSString *character = [characters substringWithRange:NSMakeRange(i, 1)];
        _CWebViewPlugin_SendKeyEvent(_instance, (int)_lastMousePoint.x, (int)_lastMousePoint.y,
                                     (char *)character.UTF8String, [character characterAtIndex:0], 1);
    }
}

@end
