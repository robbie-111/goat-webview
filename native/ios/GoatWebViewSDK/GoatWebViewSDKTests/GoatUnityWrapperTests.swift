import XCTest
@testable import GoatWebViewSDK

/// Unity C#이 부를 C 진입점. 래퍼는 키 윈도의 루트 뷰에 웹뷰를 붙이므로 테스트 윈도를 키 윈도로 만든다.
/// Unity가 없으므로 GoatUnityWrapper.sendMessage를 바꿔 끼워 C#에 갈 메시지를 기록한다.
@MainActor
final class GoatUnityWrapperTests: XCTestCase {
    private struct Message {
        let gameObjectName: String
        let method: String
        let fields: NSDictionary
    }

    private static let baseURL = "https://example.com/"

    private var messages: [Message] = []
    private var window: UIWindow?
    private var originalSendMessage: (@MainActor (String, String, String) -> Void)?

    override func setUp() async throws {
        let window = UIWindow(windowScene: try await windowScene())
        window.rootViewController = UIViewController()
        window.makeKeyAndVisible()
        self.window = window
        messages = []
        originalSendMessage = GoatUnityWrapper.sendMessage
        GoatUnityWrapper.sendMessage = { [weak self] name, method, json in
            guard let fields = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? NSDictionary else {
                XCTFail("payload가 JSON 객체가 아니다: \(json)")
                return
            }
            self?.messages.append(Message(gameObjectName: name, method: method, fields: fields))
        }
    }

    override func tearDown() async throws {
        for gameObjectName in GoatUnityWrapper.wrappers.keys {
            goatwebview_dispose(gameObjectName)
        }
        if let originalSendMessage {
            GoatUnityWrapper.sendMessage = originalSendMessage
        }
        window?.isHidden = true
        window = nil
    }

    private func messages(_ method: String, _ gameObjectName: String) -> [Message] {
        messages.filter { $0.method == method && $0.gameObjectName == gameObjectName }
    }

    private func fields(_ method: String, _ gameObjectName: String) -> [NSDictionary] {
        messages(method, gameObjectName).map(\.fields)
    }

    func testCreateAttachesToKeyWindowAndSendsMessagesToGameObject() async throws {
        XCTAssertTrue(goatwebview_create("a"))
        goatwebview_set_allowed_message_origins("a", "https://example.com")
        let plugin = try XCTUnwrap(GoatUnityWrapper.wrappers["a"]?.plugin)
        XCTAssertTrue(plugin.containerView?.superview === window?.rootViewController?.view)

        goatwebview_set_visibility("a", true)
        goatwebview_load_html("a", "<script>Unity.call('hello');</script>", Self.baseURL)
        try await waitUntil { !self.messages("OnPageFinished", "a").isEmpty }
        try await waitUntil { !self.messages("OnMessageReceived", "a").isEmpty }
        XCTAssertEqual(fields("OnMessageReceived", "a"), [["message": "hello", "origin": "https://example.com"]])
        XCTAssertEqual(fields("OnPageStarted", "a"), [["url": Self.baseURL]])
        XCTAssertEqual(fields("OnPageFinished", "a"), [["url": Self.baseURL, "statusCode": 200]])
    }

    func testAllowedOriginsAreSeparatedByNewline() async throws {
        XCTAssertTrue(goatwebview_create("a"))
        XCTAssertTrue(goatwebview_create("b"))
        goatwebview_set_allowed_message_origins("a", "https://a.example\nhttps://example.com")
        goatwebview_set_allowed_message_origins("b", "https://other.example")
        for gameObjectName in ["a", "b"] {
            goatwebview_load_html(gameObjectName, "<script>window.Unity && Unity.call('hello');</script>", Self.baseURL)
        }
        try await waitUntil { !self.messages("OnMessageReceived", "a").isEmpty && !self.messages("OnPageFinished", "b").isEmpty }
        try await pause(0.3)
        XCTAssertEqual(fields("OnMessageReceived", "a").map { $0["message"] as? String }, ["hello"])
        XCTAssertTrue(messages("OnMessageReceived", "b").isEmpty, "허용하지 않은 출처의 메시지는 보내지 않는다")
    }

    func testEvaluateJSSendsResultWithRequestId() async throws {
        XCTAssertTrue(goatwebview_create("a"))
        goatwebview_load_html("a", "<p>eval</p>", Self.baseURL)
        try await waitUntil { !self.messages("OnPageFinished", "a").isEmpty }

        goatwebview_evaluate_js("a", 1, "1 + 1")
        goatwebview_evaluate_js("a", 2, "undefined")
        try await waitUntil { self.messages("OnJavaScriptResult", "a").count == 2 }
        let results = fields("OnJavaScriptResult", "a").sorted { ($0["requestId"] as? Int ?? 0) < ($1["requestId"] as? Int ?? 0) }
        XCTAssertEqual(results, [["requestId": 1, "result": "2"], ["requestId": 2, "result": NSNull()]], "결과가 없으면 null이다")
    }

    func testInvalidURLSendsInvalidCall() throws {
        XCTAssertTrue(goatwebview_create("a"))
        goatwebview_load_url("a", "ftp://example.com/file")
        XCTAssertEqual(fields("OnLoadingErrorReceived", "a"), [[
            "kind": "INVALID_CALL", "errorCode": -1,
            "errorMessage": "HTTP(S) URL만 사용할 수 있습니다: ftp://example.com/file", "url": NSNull(),
        ]])
    }

    func testFallbackCloseButtonDestroysWebViewAndSendsOnClosed() throws {
        XCTAssertTrue(goatwebview_create("a"))
        goatwebview_set_allowed_message_origins("a", "https://example.com")
        let plugin = try XCTUnwrap(GoatUnityWrapper.wrappers["a"]?.plugin)
        let container = try XCTUnwrap(plugin.containerView)

        plugin.fallbackView?.closeButton.sendActions(for: .touchUpInside)
        XCTAssertNil(container.superview, "백판과 웹뷰를 함께 해제한다")
        XCTAssertNil(GoatUnityWrapper.wrappers["a"])
        XCTAssertEqual(messages.map { $0.method }, ["OnClosed"], "닫힘을 Unity에 알린다")
        XCTAssertTrue(goatwebview_create("a"), "같은 이름으로 다시 만들 수 있다")
    }

    func testInvalidIdentifiersAndNullArgumentsAreIgnored() throws {
        XCTAssertTrue(goatwebview_create("a"))
        XCTAssertFalse(goatwebview_create("a"), "이미 쓰는 GameObject 이름")
        XCTAssertFalse(goatwebview_create(nil))

        // 없는 GameObject 이름과 NULL 인자는 아무 일도 하지 않는다.
        goatwebview_load_url("missing", "https://example.com/")
        goatwebview_load_url("a", nil)
        goatwebview_load_html("a", nil, nil)
        goatwebview_evaluate_js("a", 1, nil)
        goatwebview_go_back(nil)
        goatwebview_set_frame("missing", 0, 0, 1, 1)
        XCTAssertFalse(goatwebview_can_go_back("missing"))
        XCTAssertFalse(goatwebview_can_go_forward(nil))
        goatwebview_dispose("missing")
        goatwebview_dispose(nil)
        XCTAssertTrue(messages.isEmpty)
    }

    func testDisposeRemovesWebViewAndStopsMessages() async throws {
        XCTAssertTrue(goatwebview_create("a"))
        goatwebview_set_allowed_message_origins("a", "https://example.com")
        let container = try XCTUnwrap(GoatUnityWrapper.wrappers["a"]?.plugin.containerView)
        goatwebview_load_html("a", "<script>setTimeout(function() { Unity.call('late'); }, 200);</script>", Self.baseURL)
        goatwebview_evaluate_js("a", 1, "1")

        goatwebview_dispose("a")
        goatwebview_dispose("a")
        XCTAssertNil(GoatUnityWrapper.wrappers["a"])
        XCTAssertNil(container.superview)
        try await pause(0.6)
        XCTAssertTrue(messages.isEmpty)
        XCTAssertTrue(goatwebview_create("a"), "해제한 GameObject 이름은 다시 쓸 수 있다")
    }

    func testSetFrameUsesRatiosBelowTopSafeArea() throws {
        XCTAssertTrue(goatwebview_create("a"))
        let wrapper = try XCTUnwrap(GoatUnityWrapper.wrappers["a"])
        let container = try XCTUnwrap(wrapper.plugin.containerView)
        let bounds = wrapper.parentView.bounds
        let safeTop = min(wrapper.parentView.safeAreaInsets.top, bounds.height)
        let available = bounds.height - safeTop

        goatwebview_set_frame("a", 0.1, 0.2, 0.5, 0.25)
        let top = safeTop + 0.2 * available
        XCTAssertEqual(container.frame.minX, floor(bounds.width * 0.1))
        XCTAssertEqual(container.frame.minY, floor(top))
        XCTAssertEqual(container.frame.width, floor(bounds.width * 0.5), accuracy: 1)
        XCTAssertEqual(container.frame.height, floor(available * 0.25), accuracy: 1)

        // (0, 0, 1, 1)은 컨테이너가 safe area를 덮고(맨 위부터) 띠는 ContainerView가 그린다
        goatwebview_set_frame("a", 0, 0, 1, 1)
        XCTAssertEqual(container.frame, CGRect(x: 0, y: 0, width: floor(bounds.width), height: floor(bounds.height)))
        goatwebview_set_frame("missing", 0, 0, 1, 1)
        XCTAssertTrue(messages.isEmpty)

        // 음수 크기는 0이다.
        goatwebview_set_frame("a", 0, 0, -1, -1)
        XCTAssertEqual(container.frame.size, .zero)
    }

    func testGetUrlReturnsCurrentUrlOrNull() async throws {
        XCTAssertNil(goatwebview_get_url("missing"))
        XCTAssertTrue(goatwebview_create("a"))
        XCTAssertNil(goatwebview_get_url("a"), "로드 전에는 URL이 없다")

        goatwebview_load_html("a", "<p>url</p>", Self.baseURL)
        try await waitUntil { !self.messages("OnPageFinished", "a").isEmpty }
        let pointer = try XCTUnwrap(goatwebview_get_url("a"))
        defer { free(pointer) }
        XCTAssertEqual(String(cString: pointer), Self.baseURL)
    }

    func testContentAreaAlwaysSkipsTopSafeAreaAndHoldsFallbackAndWebView() throws {
        XCTAssertTrue(goatwebview_create("a"))
        let plugin = try XCTUnwrap(GoatUnityWrapper.wrappers["a"]?.plugin)
        let container = try XCTUnwrap(plugin.containerView)
        let webView = try XCTUnwrap(plugin.webView)
        let fallbackView = try XCTUnwrap(plugin.fallbackView)
        container.layoutIfNeeded()
        XCTAssertTrue(webView.superview === container.contentView)
        XCTAssertTrue(fallbackView.superview === container.contentView)
        XCTAssertEqual(container.contentView.subviews, [fallbackView, webView], "폴백 화면이 아래, 웹뷰가 위다")

        // 풀스크린(루트 뷰 전체)이면 띠 색이 없어도 상태바 영역을 비워, 폴백 화면의 닫기 버튼이 상태바에 가리지 않는다.
        let safeTop = container.safeAreaInsets.top
        XCTAssertGreaterThan(safeTop, 0)
        XCTAssertTrue(container.statusBarView.isHidden)
        XCTAssertEqual(container.contentView.frame.minY, safeTop)
        XCTAssertEqual(container.contentView.frame.maxY, container.bounds.maxY, "아래(홈 인디케이터) 뒤는 채운다")
        XCTAssertEqual(webView.frame, container.contentView.bounds)
        XCTAssertEqual(fallbackView.frame, container.contentView.bounds)

        // 띠 색을 켜도 콘텐츠 위치는 같고 띠만 칠한다.
        goatwebview_set_status_bar_color("a", 0, 0, 0, 1)
        container.layoutIfNeeded()
        XCTAssertFalse(container.statusBarView.isHidden)
        XCTAssertEqual(container.statusBarView.frame.height, safeTop)
        XCTAssertEqual(container.contentView.frame.minY, safeTop)

        // safe area 아래에 놓인 팝업형 프레임은 줄이지 않는다.
        goatwebview_set_frame("a", 0.1, 0.1, 0.8, 0.5)
        container.layoutIfNeeded()
        XCTAssertEqual(container.contentView.frame, container.bounds)
    }

    func testSideInsetsSkipOnlyTheNotchSideInLandscape() {
        // 가로에서 UIKit은 양쪽에 같은 inset을 준다. 노치 쪽만 비우고 반대쪽은 채운다.
        let insets = UIEdgeInsets(top: 0, left: 47, bottom: 21, right: 47)
        var side = ContainerView.sideInsets(insets, orientation: .landscapeLeft)
        XCTAssertEqual(side.left, 0, "landscapeLeft는 노치가 오른쪽")
        XCTAssertEqual(side.right, 47)
        side = ContainerView.sideInsets(insets, orientation: .landscapeRight)
        XCTAssertEqual(side.left, 47, "landscapeRight는 노치가 왼쪽")
        XCTAssertEqual(side.right, 0)
        // 세로·알 수 없음은 그대로 둔다(세로는 어차피 좌우 inset이 0).
        side = ContainerView.sideInsets(insets, orientation: .portrait)
        XCTAssertEqual(side.left, 47)
        XCTAssertEqual(side.right, 47)
        side = ContainerView.sideInsets(insets, orientation: .unknown)
        XCTAssertEqual(side.left, 47)
        XCTAssertEqual(side.right, 47)
    }

    func testSetRoundCornerRadiusConvertsPixelsAndClipsContentBelowStrip() throws {
        XCTAssertTrue(goatwebview_create("a"))
        let wrapper = try XCTUnwrap(GoatUnityWrapper.wrappers["a"])
        let plugin = wrapper.plugin
        let container = try XCTUnwrap(plugin.containerView)
        let content = container.contentView
        wrapper.parentView.contentScaleFactor = 3
        container.layoutIfNeeded()
        XCTAssertNil(content.layer.mask, "기본은 각진 모서리")
        XCTAssertFalse(content.layer.masksToBounds)

        // 픽셀 → 포인트, 0 미만은 0. 값이 다르면 모서리별 마스크로 자른다.
        goatwebview_set_round_corner_radius("a", 30, 60, -9, 0)
        XCTAssertEqual(container.cornerRadii, ContainerView.CornerRadii(topLeft: 10, topRight: 20, bottomLeft: 0, bottomRight: 0))
        goatwebview_set_status_bar_color("a", 0, 0, 0, 1)
        container.layoutIfNeeded()
        // 띠와 컨테이너는 자르지 않고 웹 콘텐츠 영역(폴백 화면·웹뷰)만 자른다.
        XCTAssertNil(container.layer.mask)
        XCTAssertNil(container.statusBarView.layer.mask)
        let mask = try XCTUnwrap(content.layer.mask as? CAShapeLayer)
        XCTAssertEqual(mask.frame, content.bounds)
        let box = try XCTUnwrap(mask.path?.boundingBox)
        XCTAssertEqual(box.width, content.bounds.width, accuracy: 0.001)
        XCTAssertEqual(box.height, content.bounds.height, accuracy: 0.001)

        // 같은 반경은 레이어 cornerRadius로 자른다. NaN은 0이다.
        plugin.setRoundCornerRadius(.nan)
        XCTAssertEqual(container.cornerRadii, ContainerView.CornerRadii())
        plugin.setRoundCornerRadius(12)
        container.layoutIfNeeded()
        XCTAssertNil(content.layer.mask)
        XCTAssertEqual(content.layer.cornerRadius, 12)
        XCTAssertTrue(content.layer.masksToBounds)

        goatwebview_set_round_corner_radius("a", 0, 0, 0, 0)
        container.layoutIfNeeded()
        XCTAssertNil(content.layer.mask, "0이면 자르지 않는다")
        XCTAssertFalse(content.layer.masksToBounds)
        goatwebview_set_round_corner_radius("missing", 1, 1, 1, 1)
        XCTAssertTrue(messages.isEmpty)
    }

    func testRoundedPathClampsRadiusToHalfOfShorterSide() {
        let rect = CGRect(x: 0, y: 0, width: 100, height: 40)
        let path = ContainerView.roundedPath(in: rect, radii: .init(topLeft: 100, topRight: 100, bottomLeft: 100, bottomRight: 100))
        XCTAssertEqual(path.bounds, rect)
        // 반경이 20으로 줄면 왼쪽 끝 가운데는 경로 안이고, 모서리 바깥은 밖이다.
        XCTAssertTrue(path.contains(CGPoint(x: 1, y: 20)))
        XCTAssertFalse(path.contains(CGPoint(x: 2, y: 2)))
        XCTAssertTrue(path.contains(CGPoint(x: 50, y: 1)))
    }

    func testSetScrollBounceEnabledTogglesBounce() throws {
        XCTAssertTrue(goatwebview_create("a"))
        let webView = try XCTUnwrap(GoatUnityWrapper.wrappers["a"]?.plugin.webView)
        XCTAssertTrue(webView.scrollView.bounces, "기본은 켜짐")

        goatwebview_set_scroll_bounce_enabled("a", false)
        XCTAssertFalse(webView.scrollView.bounces)
        goatwebview_set_scroll_bounce_enabled("a", true)
        XCTAssertTrue(webView.scrollView.bounces)
        goatwebview_set_scroll_bounce_enabled("missing", false)
        XCTAssertTrue(messages.isEmpty)
    }

    func testClearCacheWorksWithoutWebViewAndKeepsWebView() async throws {
        // 웹뷰가 없어도 비울 수 있다.
        let cleared = Flag()
        WebViewPlugin.clearCache(includeDiskFiles: true) { cleared.value = true }
        try await waitUntil { cleared.value }

        XCTAssertTrue(goatwebview_create("a"))
        goatwebview_load_html("a", "<p>cache</p>", Self.baseURL)
        try await waitUntil { !self.messages("OnPageFinished", "a").isEmpty }

        goatwebview_clean_cache("a", 7, true)
        try await waitUntil { !self.messages("OnCacheCleaned", "a").isEmpty }
        XCTAssertEqual(fields("OnCacheCleaned", "a"), [["requestId": 7]])
        goatwebview_clean_cache("missing", 8, false)
        goatwebview_evaluate_js("a", 1, "document.body.textContent")
        try await waitUntil { !self.messages("OnJavaScriptResult", "a").isEmpty }
        XCTAssertEqual(fields("OnJavaScriptResult", "a"), [["requestId": 1, "result": "\"cache\""]], "열린 문서는 그대로다")
    }

    func testCacheModeIsUsedForLoadUrlAndInvalidModeIsReported() async throws {
        XCTAssertTrue(goatwebview_create("a"))
        let plugin = try XCTUnwrap(GoatUnityWrapper.wrappers["a"]?.plugin)
        XCTAssertEqual(plugin.cacheMode, .default)
        goatwebview_set_cache_mode("a", 3)
        XCTAssertEqual(plugin.cacheMode, .cacheOnly)
        XCTAssertEqual(CacheMode.cacheOnly.cachePolicy, .returnCacheDataDontLoad)
        XCTAssertEqual(CacheMode.noCache.cachePolicy, .reloadIgnoringLocalCacheData)
        XCTAssertEqual(CacheMode.cacheElseLoad.cachePolicy, .returnCacheDataElseLoad)
        goatwebview_set_cache_mode("a", 9)
        XCTAssertEqual(plugin.cacheMode, .cacheOnly)
        XCTAssertEqual(fields("OnLoadingErrorReceived", "a").first?["kind"] as? String, "INVALID_CALL")
    }

    func testZoomEnabledRecreatesWebViewIgnoringViewportLimits() async throws {
        XCTAssertTrue(goatwebview_create("a"))
        goatwebview_set_allowed_message_origins("a", "https://example.com")
        goatwebview_set_visibility("a", true)
        let plugin = try XCTUnwrap(GoatUnityWrapper.wrappers["a"]?.plugin)
        let initial = try XCTUnwrap(plugin.webView)
        XCTAssertFalse(initial.configuration.ignoresViewportScaleLimits, "기본은 페이지 viewport를 따른다")
        // 개발 공지 페이지(Next.js)와 같은 viewport
        let page = "<meta name='viewport' content='width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no'>"
            + "<script>Unity.call('loaded')</script><p>zoom</p>"
        goatwebview_load_html("a", page, Self.baseURL)
        try await waitUntil { self.messages("OnPageFinished", "a").count == 1 }
        try await pause(0.5)
        XCTAssertEqual(initial.scrollView.maximumZoomScale, initial.scrollView.minimumZoomScale, "페이지가 확대를 막는다")

        // 켜면 웹뷰를 다시 만들고 같은 페이지를 다시 로드한다. 메시지 브리지도 그대로다.
        goatwebview_set_zoom_enabled("a", true)
        let zoomable = try XCTUnwrap(plugin.webView)
        XCTAssertFalse(zoomable === initial)
        XCTAssertNil(initial.superview)
        XCTAssertTrue(zoomable.configuration.ignoresViewportScaleLimits)
        try await waitUntil { self.messages("OnPageFinished", "a").count == 2 }
        try await waitUntil { self.messages("OnMessageReceived", "a").count == 2 }
        try await pause(0.5)
        XCTAssertGreaterThan(zoomable.scrollView.maximumZoomScale, zoomable.scrollView.minimumZoomScale, "viewport 제한을 넘어 확대할 수 있다")
        goatwebview_evaluate_js("a", 1, "document.body.textContent")
        try await waitUntil { !self.messages("OnJavaScriptResult", "a").isEmpty }
        XCTAssertEqual(fields("OnJavaScriptResult", "a"), [["requestId": 1, "result": "\"zoom\""]])

        // 같은 값이면 다시 만들지 않는다.
        goatwebview_set_zoom_enabled("a", true)
        XCTAssertTrue(plugin.webView === zoomable)

        // 끄면 다시 페이지 viewport를 따른다.
        goatwebview_set_zoom_enabled("a", false)
        let following = try XCTUnwrap(plugin.webView)
        XCTAssertFalse(following.configuration.ignoresViewportScaleLimits)
        try await waitUntil { self.messages("OnPageFinished", "a").count == 3 }
        try await pause(0.5)
        XCTAssertEqual(following.scrollView.maximumZoomScale, following.scrollView.minimumZoomScale)
    }

    func testTransformRotatesAndScalesAroundTheFrameCenter() throws {
        XCTAssertTrue(goatwebview_create("a"))
        let container = try XCTUnwrap(GoatUnityWrapper.wrappers["a"]?.plugin.containerView)
        goatwebview_set_frame("a", 0, 0.5, 0.5, 0.5)
        let center = container.center
        let size = container.bounds.size

        goatwebview_set_transform("a", 90, 2, 0.5)
        XCTAssertEqual(container.transform, CGAffineTransform(rotationAngle: .pi / 2).scaledBy(x: 2, y: 0.5))
        // 변환이 있어도 set_frame은 위치·크기를 바꾸지 않고 그 중심을 기준으로 둔다.
        goatwebview_set_frame("a", 0, 0.5, 0.5, 0.5)
        XCTAssertEqual(container.center, center)
        XCTAssertEqual(container.bounds.size, size)

        goatwebview_set_transform("a", 0, 1, 1)
        XCTAssertEqual(container.transform, .identity)
        goatwebview_set_transform("missing", 90, 1, 1)
        XCTAssertTrue(messages.isEmpty)
    }

    func testClearDataRemovesWebStorageButKeepsCookiesUntilClearCookies() async throws {
        XCTAssertTrue(goatwebview_create("a"))
        goatwebview_load_html("a", "<script>localStorage.setItem('k', 'v'); document.cookie = 'c=1; max-age=3600'</script>", Self.baseURL)
        try await waitUntil { !self.messages("OnPageFinished", "a").isEmpty }

        let done = Flag()
        WebViewPlugin.clearData { done.value = true }
        try await waitUntil { done.value }
        // 열려 있는 문서에는 다시 로드한 뒤 반영된다.
        goatwebview_load_html("a", "<p>reloaded</p>", Self.baseURL)
        try await waitUntil { self.messages("OnPageFinished", "a").count == 2 }
        goatwebview_evaluate_js("a", 1, "String(localStorage.getItem('k')) + '|' + document.cookie")
        try await waitUntil { self.messages("OnJavaScriptResult", "a").count == 1 }
        let afterData = try XCTUnwrap(fields("OnJavaScriptResult", "a").last?["result"] as? String)
        XCTAssertTrue(afterData.hasPrefix("\"null|"), "웹 저장소는 지워진다: \(afterData)")
        XCTAssertTrue(afterData.contains("c=1"), "쿠키는 남는다: \(afterData)")

        done.value = false
        WebViewPlugin.clearCookies { done.value = true }
        try await waitUntil { done.value }
        goatwebview_evaluate_js("a", 2, "document.cookie")
        try await waitUntil { self.messages("OnJavaScriptResult", "a").count == 2 }
        let afterCookies = try XCTUnwrap(fields("OnJavaScriptResult", "a").last?["result"] as? String)
        XCTAssertFalse(afterCookies.contains("c=1"), "쿠키가 지워진다: \(afterCookies)")
    }

    // MARK: - 도우미

    private struct TimeoutError: Error {}

    // @Sendable 완료 콜백에서 바꿀 값
    func testConsoleMessagesAreSentOnlyWhenEnabled() async throws {
        XCTAssertTrue(goatwebview_create("a"))
        goatwebview_load_html("a", "<script>console.warn('off')</script>", Self.baseURL + "off")
        try await waitUntil { !self.messages("OnPageFinished", "a").isEmpty }
        try await pause(0.3)
        XCTAssertTrue(messages("OnConsoleMessage", "a").isEmpty, "기본으로는 보내지 않는다")

        goatwebview_set_console_message_enabled("a", true)
        goatwebview_load_html("a", "<script>console.warn('on')</script>", Self.baseURL + "on")
        try await waitUntil { !self.messages("OnConsoleMessage", "a").isEmpty }
        let received = fields("OnConsoleMessage", "a")
        XCTAssertEqual(received.map { [$0["level"], $0["message"], $0["source"]] as? [String] }, [["WARNING", "on", Self.baseURL + "on"]])
    }

    func testConsoleMessagesMapLevelsAndSerializeArguments() async throws {
        XCTAssertTrue(goatwebview_create("a"))
        goatwebview_set_console_message_enabled("a", true)
        goatwebview_load_html("a", """
            <script>
            console.debug('d'); console.log('l', 1, {a: [1, 'x']}, null); console.info('i');
            console.warn('w'); console.error(new Error('e'));
            setTimeout(function() { throw new Error('thrown'); }, 0);
            </script>
            """, Self.baseURL)
        try await waitUntil { self.messages("OnConsoleMessage", "a").count == 6 }
        let received = fields("OnConsoleMessage", "a")
        XCTAssertEqual(received.map { "\($0["level"]!) \($0["message"]!)" }, [
            "DEBUG d", "LOG l 1 {\"a\":[1,\"x\"]} null", "LOG i", "WARNING w", "ERROR Error: e", "ERROR Error: thrown",
        ])
        XCTAssertEqual(received.prefix(5).map { $0["line"] as? Int }, [2, 2, 2, 3, 3], "console을 부른 줄이다")
        XCTAssertTrue(received.allSatisfy { $0["source"] as? String == Self.baseURL })
    }

    // JavaScriptCore가 호출자 프레임을 남기지 않을 때(짧은 인라인 스크립트 등)도 콘솔 스크립트 자신의 위치(user-script)는 쓰지 않는다.
    func testConsoleMessageLocationNeverPointsToInjectedScript() async throws {
        XCTAssertTrue(goatwebview_create("a"))
        goatwebview_set_console_message_enabled("a", true)
        goatwebview_load_html("a", "<script>console.log('last')</script>", Self.baseURL + "last")
        try await waitUntil { !self.messages("OnConsoleMessage", "a").isEmpty }
        let received = try XCTUnwrap(fields("OnConsoleMessage", "a").first)
        XCTAssertEqual(received["source"] as? String, Self.baseURL + "last")
        XCTAssertTrue([0, 1].contains(received["line"] as? Int), "알 수 없으면 0이다")
    }

    @MainActor
    private final class Flag {
        var value = false
    }

    // TestHost의 장면이 연결될 때까지 기다린다.
    private func windowScene() async throws -> UIWindowScene {
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
                return scene
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        throw TimeoutError()
    }

    /// 조건이 참이 될 때까지 기다린다. 기다리는 동안 메인 런루프가 돌아 WebKit 콜백이 들어온다.
    private func waitUntil(timeout: TimeInterval = 15,
                           file: StaticString = #filePath,
                           line: UInt = #line,
                           _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else {
                XCTFail("\(timeout)초 안에 조건을 만족하지 못했다", file: file, line: line)
                throw TimeoutError()
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    /// 일어나지 않아야 하는 일을 확인할 때, 들어올 콜백이 있다면 들어오도록 잠시 기다린다.
    private func pause(_ seconds: TimeInterval) async throws {
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }
}
