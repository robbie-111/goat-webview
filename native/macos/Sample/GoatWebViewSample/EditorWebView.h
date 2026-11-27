#import <Cocoa/Cocoa.h>

/// Unity Editor의 GoatWebViewEditorView와 같은 방식으로 플러그인 웹뷰를 띄운다.
/// 플러그인이 화면 밖 창의 WKWebView를 스냅샷한 비트맵을 매 프레임 받아 그리고, 마우스·키 입력을 좌표와 함께 넘긴다.
/// 그래서 Unity에서 보이는 문제(스크롤바 누락 등)가 그대로 재현된다.
@interface EditorWebView : NSView

/// 플러그인이 쌓은 이벤트("메서드:JSON"). 매 프레임 꺼내 전달한다.
@property (nonatomic, copy) void (^onMessage)(NSString *message);

- (void)loadURL:(NSString *)url;
- (void)goBack;
- (void)goForward;
- (void)reload;
/// 플러그인 웹뷰를 해제한다. 여러 번 불러도 된다.
- (void)destroy;

@end
