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

// 수정됨: gree/unity-webview plugins/iOS/WebView.mm(CWebViewPlugin)을 Swift로 옮기고 고친 파일이다.
// - 구형 웹뷰 경로를 빼고 WKWebView만 남겼다. Unity 엔진 API 호출(메시지 전송, GL 뷰 컨트롤러 조회)은
//   delegate와 호스트가 넘기는 parentView로 바꿨다.
// - 메시지 수신에 메인 프레임·허용 출처 검사를, 로드 전후에 네이티브 폴백 화면을, 상단 safe area 띠를 추가했다.
// - 서버 리다이렉트도 로드 시작으로 알린다.
// - Android와 맞춰 스크롤 바운스 설정, 리소스 캐시 초기화, 모서리 반경, 웹 콘솔 메시지 전달을 추가했다.
// - UniWebView와 맞춰 캐시 모드, 줌 허용(ignoresViewportScaleLimits), 회전·확대 변환을 추가했다.

import PhotosUI
import UIKit
import UniformTypeIdentifiers
import WebKit

// MARK: - WebViewPlugin

/// WKWebView 한 개를 소유한다. upstream CWebViewPlugin에 대응한다.
///
/// `parentView` 안에 컨테이너를 붙이고, 그 안에 폴백 화면과 웹뷰를 겹쳐 둔다.
/// 메인 문서 로드가 끝나야 웹뷰가 폴백 화면을 덮고, 로드에 실패하면 다시 폴백 화면(닫기 버튼)이 드러난다.
/// upstream처럼 처음에는 숨겨져 있으므로 `setVisibility(true)`로 보여 준다.
/// 모든 API는 메인 스레드에서 호출하며, 다 쓰면 `dispose()`를 호출한다.
@MainActor
public final class WebViewPlugin: NSObject {
    static let messageHandlerName = "unityControl"
    static let consoleHandlerName = "goatConsole"

    public weak var delegate: WebViewPluginDelegate?

    private(set) var webView: WKWebView?
    private(set) var containerView: ContainerView?
    private(set) var fallbackView: FallbackView?
    private var navigationHandler: NavigationHandler?
    private var filePickerHandler: FilePickerHandler?
    private var allowedOrigins: Set<String>?
    // 지금 메인 프레임 탐색을 실패로 봤는지(HTTP 오류, 로드 실패). 켜져 있으면 로드가 끝나도
    // 웹뷰를 드러내지 않고, 다음 탐색이 시작되면 끈다.
    private var currentNavigationFailed = false
    // 지금 탐색이 메인 문서 응답을 받았는지와, 받은 응답이 HTTP 오류라면 그 상태 코드
    private var receivedMainFrameResponse = false
    private var currentHTTPErrorStatus: Int?
    // HTTP 오류 문서였던 방문 기록 항목과 상태 코드. 뒤로·앞으로 캐시에서 복원한 문서는 응답을 다시 받지 않으므로 여기서 찾는다.
    private let httpErrorItems = NSMapTable<WKBackForwardListItem, NSNumber>.weakToStrongObjects()
    // 마지막으로 delegate에 넘긴 메시지의 출처. Unity 래퍼가 OnMessageReceived의 origin으로 쓴다.
    private(set) var lastMessageOrigin = ""
    // loadURL 요청의 캐시 정책
    private(set) var cacheMode = CacheMode.default
    // 페이지 viewport 제한을 무시하고 확대를 허용하는지(setZoomEnabled). 기본은 꺼짐이며 꺼지면 페이지 viewport를 따른다.
    private(set) var zoomEnabled = false
    // 마지막 로드 요청. 줌 설정을 바꿔 웹뷰를 다시 만들 때 같은 페이지를 다시 로드한다.
    private enum LoadRequest {
        case url(String)
        case html(String, baseURL: String?)
    }
    private var lastLoad: LoadRequest?

    /// - Parameters:
    ///   - parentView: 웹뷰를 붙일 뷰 (upstream에서는 Unity GL 뷰 컨트롤러의 view)
    ///   - allowedOrigins: `Unity.call`을 허용할 출처(`https://example.com` 형식).
    ///     `nil`이면 upstream처럼 출처를 제한하지 않는다. 어떤 경우든 메인 프레임 메시지만 받는다.
    public init(parentView: UIView, allowedOrigins: [String]? = nil) {
        self.allowedOrigins = allowedOrigins.map { Set($0.compactMap(WebViewPlugin.normalizedOrigin(_:))) }
        super.init()

        let configuration = WKWebViewConfiguration()
        let controller = WKUserContentController()
        controller.add(WeakScriptMessageHandler(delegate: self), name: WebViewPlugin.messageHandlerName)
        controller.add(WeakScriptMessageHandler(delegate: self), name: WebViewPlugin.consoleHandlerName)
        installUserScripts(controller)
        configuration.userContentController = controller
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.websiteDataStore = .default()

        let containerView = ContainerView(frame: parentView.bounds)
        containerView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        containerView.isHidden = true

        let fallbackView = FallbackView(frame: containerView.contentView.bounds)
        fallbackView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        fallbackView.closeHandler = { [weak self] in
            self?.close()
        }

        let navigationHandler = NavigationHandler(plugin: self)
        // <input type="file">을 iOS 18.4+에서 시스템 메뉴 없이 사진 보관함으로 바로 연다.
        let filePickerHandler = FilePickerHandler()
        let webView = WebViewPlugin.makeWebView(frame: containerView.contentView.bounds, configuration: configuration,
                                                navigationHandler: navigationHandler, filePickerHandler: filePickerHandler)

        // 폴백 화면과 웹뷰는 웹 콘텐츠 영역에 겹쳐 두고 autoresizing으로 채운다.
        containerView.contentView.addSubview(fallbackView)
        containerView.contentView.addSubview(webView)
        parentView.addSubview(containerView)

        self.webView = webView
        self.containerView = containerView
        self.fallbackView = fallbackView
        self.navigationHandler = navigationHandler
        self.filePickerHandler = filePickerHandler
    }

    // 처음 만들 때와 줌 설정을 바꿔 다시 만들 때 같은 설정으로 WKWebView를 만든다. 로드가 끝나야 드러나므로 숨겨 둔다.
    private static func makeWebView(frame: CGRect, configuration: WKWebViewConfiguration,
                                    navigationHandler: NavigationHandler, filePickerHandler: FilePickerHandler) -> WKWebView {
        let webView = WKWebView(frame: frame, configuration: configuration)
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        webView.isHidden = true
        // cf. https://rick38yip.medium.com/wkwebview-weird-spacing-issue-in-ios-13-54a4fc686f72
        webView.scrollView.contentInsetAdjustmentBehavior = .never
#if DEBUG
        if #available(iOS 16.4, *) {
            webView.isInspectable = true
        }
#endif
        webView.navigationDelegate = navigationHandler
        webView.uiDelegate = filePickerHandler
        return webView
    }

    // Swift 5 언어 모드의 deinit은 메인 액터 밖에서 돌므로 뷰 정리는 메인 액터에서 한다.
    deinit {
        // dispose() 없이 놓았을 때도 웹뷰가 부모 뷰에 남아 페이지가 계속 돌지 않게 한다.
        guard let containerView, let webView else { return }
        let cleanUp: @MainActor @Sendable () -> Void = {
            webView.stopLoading()
            containerView.removeFromSuperview()
        }
        if Thread.isMainThread {
            MainActor.assumeIsolated(cleanUp)
        } else {
            Task { @MainActor in
                cleanUp()
            }
        }
    }

    /// 폴백 화면(로드 전·실패 시 보이는 화면과 닫기 버튼) 테마. 기본 `.light`.
    public func setFallbackTheme(_ theme: FallbackTheme) {
        fallbackView?.theme = theme
    }

    /// `Unity.call`을 허용할 출처를 바꾼다. 지금 페이지에는 적용되지 않고 다음 탐색부터 적용된다.
    /// `nil`이면 출처를 제한하지 않고, 빈 배열이면 브리지를 설치하지 않는다.
    public func setAllowedOrigins(_ origins: [String]?) {
        guard let controller = webView?.configuration.userContentController else { return }
        allowedOrigins = origins.map { Set($0.compactMap(WebViewPlugin.normalizedOrigin(_:))) }
        controller.removeAllUserScripts()
        installUserScripts(controller)
    }

    private func installUserScripts(_ controller: WKUserContentController) {
        controller.addUserScript(WKUserScript(
            source: WebViewPlugin.bridgeScript(allowedOrigins: allowedOrigins),
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true))
        // 웹 콘솔은 Android onConsoleMessage처럼 iframe 것도 받는다. 전송 여부는 네이티브가 정하므로 스크립트는 항상 설치한다.
        controller.addUserScript(WKUserScript(
            source: WebViewPlugin.consoleScript(),
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false))
    }

    // MARK: - Loading

    /// http(s) URL만 받는다. 그 밖의 URL은 `didFailWithError`와 폴백 실패 화면으로 알린다.
    public func loadURL(_ url: String) {
        guard let webView else { return }
        guard let requestURL = WebViewPlugin.webURL(url) else {
            fail(with: WebViewPluginError.invalidURL(url))
            return
        }
        lastLoad = .url(url)
        webView.load(URLRequest(url: requestURL, cachePolicy: cacheMode.cachePolicy))
    }

    /// `baseURL`을 주면 상대 경로와 메시지 출처 판정에 쓴다. http(s)만 받는다.
    public func loadHTML(_ html: String, baseURL: String? = nil) {
        guard let webView else { return }
        var base: URL?
        if let baseURL {
            guard let url = WebViewPlugin.webURL(baseURL) else {
                fail(with: WebViewPluginError.invalidURL(baseURL))
                return
            }
            base = url
        }
        lastLoad = .html(html, baseURL: baseURL)
        webView.loadHTMLString(html, baseURL: base)
    }

    // MARK: - JavaScript

    /// 결과를 JSON 문자열로 넘긴다. 오류, `undefined`, JSON으로 표현할 수 없는 값은 `nil`이다.
    public func evaluateJS(_ js: String, completionHandler: ((String?) -> Void)? = nil) {
        guard let webView else { return }
        webView.evaluateJavaScript(js) { [weak self] result, error in
            guard let self, self.webView != nil else { return }
            completionHandler?(error == nil ? WebViewPlugin.json(result) : nil)
        }
    }

    // MARK: - Navigation

    public var canGoBack: Bool {
        webView?.canGoBack ?? false
    }

    public var canGoForward: Bool {
        webView?.canGoForward ?? false
    }

    public func goBack() {
        webView?.goBack()
    }

    public func goForward() {
        webView?.goForward()
    }

    public func reload() {
        webView?.reload()
    }

    public func stopLoading() {
        webView?.stopLoading()
    }

    // MARK: - Layout

    public func setVisibility(_ visible: Bool) {
        containerView?.isHidden = !visible
    }

    /// 컨테이너 위쪽 safe area(상태바·노치 영역)를 (r, g, b, a) 색으로 칠한다. 폴백 화면과 웹뷰는 색과 상관없이 그 아래부터 채운다.
    /// 각 값은 0...1이며 `a`가 0이면(기본값) 칠하지 않고 투명하게 비운다. 아래쪽 safe area(홈 인디케이터)와 좌우는 칠하지 않는다.
    /// Unity C#의 `Color`를 변환 없이 넘길 수 있도록 Android와 같은 원시 타입을 받는다. 상태바 아이콘 색은 호스트의 뷰 컨트롤러가 정한다.
    public func setStatusBarColor(r: Float, g: Float, b: Float, a: Float) {
        containerView?.statusBarColor = a <= 0
            ? nil
            : UIColor(red: CGFloat(r), green: CGFloat(g), blue: CGFloat(b), alpha: CGFloat(a))
    }

    /// 상단 띠 아래 콘텐츠(폴백 화면, 웹뷰)의 모서리를 둥글게 자른다. 띠는 자르지 않는다. UniWebView의 SetRoundCornerRadius에 대응한다.
    /// 풀스크린에서도 띠 아래 웹 영역의 위쪽 모서리가 둥글게 보이며, 팝업처럼 safe area와 겹치지 않으면 컨테이너 모서리와 같다.
    /// 단위는 포인트이며 0 미만(NaN 포함)은 0으로 본다. 0인 모서리는 각지게 두고, 반경은 콘텐츠 짧은 변의 절반을 넘지 않는다.
    public func setRoundCornerRadius(topLeft: CGFloat, topRight: CGFloat, bottomLeft: CGFloat, bottomRight: CGFloat) {
        func clamped(_ value: CGFloat) -> CGFloat {
            value.isNaN ? 0 : max(value, 0)
        }
        containerView?.cornerRadii = ContainerView.CornerRadii(
            topLeft: clamped(topLeft), topRight: clamped(topRight),
            bottomLeft: clamped(bottomLeft), bottomRight: clamped(bottomRight))
    }

    /// 네 모서리에 같은 반경(포인트)을 쓴다.
    public func setRoundCornerRadius(_ radius: CGFloat) {
        setRoundCornerRadius(topLeft: radius, topRight: radius, bottomLeft: radius, bottomRight: radius)
    }

    /// 미디어 재생을 멈추거나 다시 시작한다 (upstream SetSuspended).
    public func setSuspended(_ suspended: Bool) {
        webView?.setAllMediaPlaybackSuspended(suspended)
    }

    /// 사용자가 페이지 viewport 제한(`user-scalable=no`, `maximum-scale`)을 넘어 핀치로 확대할 수 있는지(UniWebView SetZoomEnabled).
    /// 기본은 꺼짐이며, 꺼져 있으면 페이지 viewport를 따른다(페이지가 허용하면 확대된다). viewport meta는 바꾸지 않는다.
    /// WKWebView의 `ignoresViewportScaleLimits`는 만들 때만 정할 수 있어, 값이 바뀌면 웹뷰를 같은 설정으로 다시 만들고
    /// 마지막으로 로드한 페이지를 다시 로드한다(방문 기록은 사라진다). 그래서 로드 전에 부르는 것이 좋다.
    public func setZoomEnabled(_ enabled: Bool) {
        guard enabled != zoomEnabled, let old = webView, let containerView, let navigationHandler, let filePickerHandler else { return }
        zoomEnabled = enabled
        // 복사본이지만 userContentController(메시지 핸들러, user script)는 같은 인스턴스를 쓴다.
        let configuration = old.configuration
        configuration.ignoresViewportScaleLimits = enabled
        let replacement = WebViewPlugin.makeWebView(frame: old.frame, configuration: configuration,
                                                    navigationHandler: navigationHandler, filePickerHandler: filePickerHandler)
        replacement.scrollView.bounces = old.scrollView.bounces
        old.navigationDelegate = nil
        old.uiDelegate = nil
        old.stopLoading()
        containerView.contentView.insertSubview(replacement, aboveSubview: old)
        old.removeFromSuperview()
        webView = replacement
        switch lastLoad {
        case .url(let url): loadURL(url)
        case .html(let html, let baseURL): loadHTML(html, baseURL: baseURL)
        case nil: break
        }
    }

    /// 컨테이너를 중앙 기준으로 회전·확대한다(UniWebView SetTransform). 페이지 내용이 아니라 뷰 자체를 바꾸며 터치 판정도 함께 바뀐다.
    /// `rotation`은 도 단위이고 양수가 시계 방향, 배율 1은 원래 크기다. 위치·크기는 그대로 두고 그 중심을 기준으로 바꾼다.
    public func setTransform(rotation: CGFloat, scaleX: CGFloat, scaleY: CGFloat) {
        containerView?.transform = CGAffineTransform(rotationAngle: rotation * .pi / 180).scaledBy(x: scaleX, y: scaleY)
    }

    /// 콘텐츠 끝에서 튕기는 스크롤 효과를 켜고 끈다. 기본은 켜짐(iOS 기본 동작)이며 Android `setScrollBounceEnabled`와 같다.
    public func setScrollBounceEnabled(_ enabled: Bool) {
        webView?.scrollView.bounces = enabled
    }

    // MARK: - Cache

    /// `loadURL` 요청의 캐시 사용 방식. 기본 `.default`. 다음 `loadURL`부터 적용된다.
    public func setCacheMode(_ mode: CacheMode) {
        cacheMode = mode
    }

    /// 앱의 모든 웹뷰가 함께 쓰는 메모리·디스크 리소스 캐시를 비운다(UniWebView CleanCache).
    /// `includeStorage`이면 웹 저장소(localStorage, IndexedDB 등)도 지운다. 쿠키는 지우지 않는다.
    public func cleanCache(includeStorage: Bool = false, completion: (@MainActor @Sendable () -> Void)? = nil) {
        if includeStorage {
            WebViewPlugin.clearData(completion: completion)
        } else {
            WebViewPlugin.clearCache(includeDiskFiles: true, completion: completion)
        }
    }

    /// 기본 데이터 저장소의 리소스 캐시를 비운다. 메모리 캐시는 항상, `includeDiskFiles`이면 디스크 캐시도 비운다.
    /// 쿠키와 웹 저장소(localStorage 등)는 그대로 둔다(Android `WebViewCache.clear`와 같다).
    /// 웹뷰를 만들기 전에도 부를 수 있으며, 다 지우면 메인 스레드에서 `completion`을 부른다.
    public static func clearCache(includeDiskFiles: Bool = true, completion: (@MainActor @Sendable () -> Void)? = nil) {
        var types: Set<String> = [WKWebsiteDataTypeMemoryCache]
        if includeDiskFiles {
            types.insert(WKWebsiteDataTypeDiskCache)
        }
        WKWebsiteDataStore.default().removeData(ofTypes: types, modifiedSince: .distantPast) {
            completion?()
        }
    }

    /// 기본 데이터 저장소에서 쿠키를 뺀 모든 웹 데이터(리소스 캐시, localStorage, IndexedDB 등)를 지운다. 개발·테스트용이다.
    /// 웹뷰를 만들기 전에도 부를 수 있으며, 열려 있는 웹뷰에는 다시 로드한 뒤 반영된다.
    public static func clearData(completion: (@MainActor @Sendable () -> Void)? = nil) {
        let types = WKWebsiteDataStore.allWebsiteDataTypes().subtracting([WKWebsiteDataTypeCookies])
        WKWebsiteDataStore.default().removeData(ofTypes: types, modifiedSince: .distantPast) {
            completion?()
        }
    }

    /// 기본 데이터 저장소의 쿠키를 모두 지운다. 개발·테스트용이다.
    public static func clearCookies(completion: (@MainActor @Sendable () -> Void)? = nil) {
        WKWebsiteDataStore.default().removeData(ofTypes: [WKWebsiteDataTypeCookies], modifiedSince: .distantPast) {
            completion?()
        }
    }

    // MARK: - Dispose

    /// 여러 번 호출해도 안전하다. 이후에는 어떤 콜백도 보내지 않는다.
    /// 부르지 않고 놓아도 해제될 때 웹뷰를 부모 뷰에서 떼지만, 콜백을 멈추는 시점을 정하려면 직접 부른다.
    public func dispose() {
        guard let webView0 = webView else { return }
        webView = nil
        webView0.stopLoading()
        webView0.navigationDelegate = nil
        webView0.uiDelegate = nil
        webView0.configuration.userContentController.removeScriptMessageHandler(forName: WebViewPlugin.messageHandlerName)
        webView0.configuration.userContentController.removeScriptMessageHandler(forName: WebViewPlugin.consoleHandlerName)
        webView0.configuration.userContentController.removeAllUserScripts()
        containerView?.removeFromSuperview()
        containerView = nil
        fallbackView = nil
        navigationHandler = nil
        // 사진 보관함이 열려 있으면 닫고 취소로 끝낸다.
        filePickerHandler?.cancel()
        filePickerHandler = nil
        delegate = nil
    }

    // MARK: - Internal

    var statusBarView: UIView? {
        containerView?.statusBarView
    }

    var isWebViewVisible: Bool {
        webView.map { !$0.isHidden } ?? false
    }

    // 폴백 화면의 닫기 버튼. 웹뷰를 해제한 뒤 알린다(dispose가 delegate를 비우므로 먼저 잡아 둔다).
    private func close() {
        guard webView != nil else { return }
        let delegate = self.delegate
        dispose()
        delegate?.webViewPluginDidClose(self)
    }

    private func reveal() {
        webView?.isHidden = false
        fallbackView?.state = .loaded
    }

    private func showFailure() {
        currentNavigationFailed = true
        webView?.isHidden = true
        fallbackView?.state = .failed
    }

    private func fail(with error: Error) {
        showFailure()
        delegate?.webViewPlugin(self, didFailWithError: error)
    }

    fileprivate func didReceiveScriptMessage(_ message: WKScriptMessage) {
        guard webView != nil else { return }
        if message.name == WebViewPlugin.consoleHandlerName {
            // 출처·프레임 제한 없이 넘긴다. 토큰 등이 포함될 수 있으므로 출력 여부는 호스트가 정한다.
            if let consoleMessage = WebViewConsoleMessage(body: message.body) {
                delegate?.webViewPlugin(self, didReceiveConsoleMessage: consoleMessage)
            }
            return
        }
        guard message.name == WebViewPlugin.messageHandlerName else { return }
        // upstream은 프레임과 출처를 확인하지 않는다. iframe이나 허용하지 않은 출처의 메시지는 버린다.
        guard message.frameInfo.isMainFrame, let body = message.body as? String else { return }
        let origin = WebViewPlugin.origin(of: message.frameInfo.securityOrigin)
        if let allowedOrigins, !allowedOrigins.contains(origin) {
            return
        }
        lastMessageOrigin = origin
        delegate?.webViewPlugin(self, didReceiveMessage: body)
    }

    fileprivate func didStartProvisionalNavigation(_ webView: WKWebView) {
        guard self.webView != nil else { return }
        currentNavigationFailed = false
        receivedMainFrameResponse = false
        currentHTTPErrorStatus = nil
        if webView.isHidden {
            fallbackView?.state = .loading
        }
        delegate?.webViewPlugin(self, didStartLoading: webView.url?.absoluteString ?? "")
    }

    // 같은 탐색이므로 실패 판정은 그대로 둔다. 호스트가 문서가 열리기 전에 목적지를 검사할 수 있게 한다.
    fileprivate func didReceiveServerRedirect(_ webView: WKWebView) {
        guard self.webView != nil else { return }
        delegate?.webViewPlugin(self, didStartLoading: webView.url?.absoluteString ?? "")
    }

    fileprivate func didReceiveMainFrameResponse(_ response: URLResponse) {
        guard webView != nil else { return }
        receivedMainFrameResponse = true
        guard let response = response as? HTTPURLResponse, response.statusCode >= 400 else { return }
        currentHTTPErrorStatus = response.statusCode
        showFailure()
        delegate?.webViewPlugin(self, didReceiveHTTPError: response.statusCode, url: response.url?.absoluteString ?? "")
    }

    fileprivate func didFinishNavigation(_ webView: WKWebView) {
        guard self.webView != nil else { return }
        if let item = webView.backForwardList.currentItem {
            if receivedMainFrameResponse {
                // 새로 받은 응답으로 이 방문 기록 항목의 결과를 바꾼다.
                if let status = currentHTTPErrorStatus {
                    httpErrorItems.setObject(NSNumber(value: status), forKey: item)
                } else {
                    httpErrorItems.removeObject(forKey: item)
                }
            } else if let status = httpErrorItems.object(forKey: item)?.intValue {
                // 뒤로·앞으로 캐시에서 복원한 오류 문서다. 응답 정책을 거치지 않으므로 기억해 둔 오류를 다시 알린다.
                showFailure()
                delegate?.webViewPlugin(self, didReceiveHTTPError: status, url: webView.url?.absoluteString ?? "")
            }
        }
        if !currentNavigationFailed {
            reveal()
        }
        delegate?.webViewPlugin(self, didFinishLoading: webView.url?.absoluteString ?? "")
    }

    fileprivate func didFailNavigation(_ error: Error) {
        guard let webView else { return }
        let error = error as NSError
        // 새 탐색이 이전 탐색을 취소했거나(-999), 정책 결정으로 로드가 중단된(102) 경우는 실패로 알리지 않는다.
        let isCancelled = (error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled)
            || (error.domain == "WebKitErrorDomain" && error.code == 102)
        if isCancelled {
            // 이어지는 탐색 없이 멈췄다면(stopLoading, window.stop) 끝나지 않을 로딩 표시를 실패 화면으로 바꾼다.
            // 새 탐색이 시작될 수 있으므로 실패 판정(currentNavigationFailed)은 켜지 않는다.
            if webView.isHidden, !webView.isLoading {
                fallbackView?.state = .failed
            }
            return
        }
        fail(with: error)
    }

    func webContentProcessDidTerminate() {
        guard webView != nil else { return }
        fail(with: WebViewPluginError.webContentProcessTerminated)
    }
}

// MARK: - WeakScriptMessageHandler

// WKUserContentController가 handler를 강하게 잡아 생기는 순환 참조를 끊는다 (upstream WeakScriptMessageDelegate).
// cf. https://stackoverflow.com/questions/26383031/wkwebview-causes-my-view-controller-to-leak/33365424#33365424
private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var delegate: WebViewPlugin?

    init(delegate: WebViewPlugin) {
        self.delegate = delegate
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        delegate?.didReceiveScriptMessage(message)
    }
}

// MARK: - NavigationHandler

// WKNavigationDelegate 메서드가 WebViewPlugin의 공개 API로 드러나지 않도록 따로 둔다.
private final class NavigationHandler: NSObject, WKNavigationDelegate {
    weak var plugin: WebViewPlugin?

    init(plugin: WebViewPlugin) {
        self.plugin = plugin
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        plugin?.didStartProvisionalNavigation(webView)
    }

    func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
        plugin?.didReceiveServerRedirect(webView)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void) {
        if navigationResponse.isForMainFrame {
            plugin?.didReceiveMainFrameResponse(navigationResponse.response)
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        plugin?.didFinishNavigation(webView)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        plugin?.didFailNavigation(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        plugin?.didFailNavigation(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        plugin?.webContentProcessDidTerminate()
    }
}

// MARK: - FilePickerHandler

// <input type="file">을 누르면 WKWebView는 사진 보관함·사진 또는 비디오 찍기·파일 선택 메뉴를 띄운다.
// iOS 18.4부터 공개된 runOpenPanel을 구현해 메뉴 없이 사진 보관함(PHPicker)을 바로 연다.
// 그 미만에서는 이 메서드가 불리지 않아 시스템 메뉴가 그대로 뜬다.
// 공개 API로는 accept 값을 알 수 없어 사진과 영상만 고를 수 있다.
@MainActor
private final class FilePickerHandler: NSObject, WKUIDelegate, PHPickerViewControllerDelegate {
    private var completionHandler: (([URL]?) -> Void)?
    private weak var picker: PHPickerViewController?

    @available(iOS 18.4, *)
    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping @MainActor @Sendable ([URL]?) -> Void) {
        // 이전 요청이 남아 있으면 취소로 끝낸다.
        finish(nil)
        guard let presenter = Self.topViewController(of: webView) else {
            completionHandler(nil)
            return
        }
        var configuration = PHPickerConfiguration()
        configuration.filter = .any(of: [.images, .videos])
        configuration.selectionLimit = parameters.allowsMultipleSelection ? 0 : 1
        // 서버 호환을 위해 HEIC는 JPEG, HEVC는 H.264로 받는다.
        configuration.preferredAssetRepresentationMode = .compatible
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = self
        self.completionHandler = completionHandler
        self.picker = picker
        presenter.present(picker, animated: true)
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard !results.isEmpty else {
            finish(nil)
            return
        }
        Self.copyFiles(from: results) { [weak self] urls in
            self?.finish(urls.isEmpty ? nil : urls)
        }
    }

    // 웹뷰를 해제할 때 부른다.
    func cancel() {
        picker?.dismiss(animated: false)
        finish(nil)
    }

    // 완료 핸들러는 정확히 한 번만 부른다.
    private func finish(_ urls: [URL]?) {
        guard let handler = completionHandler else { return }
        completionHandler = nil
        picker = nil
        handler(urls)
    }

    // PHPicker가 넘긴 임시 파일은 콜백이 끝나면 지워지므로 앱 임시 폴더로 복사한다.
    // 폼 제출 때까지 필요하므로 바로 지우지 않고 시스템의 임시 폴더 정리에 맡긴다. 선택 순서를 유지한다.
    private static func copyFiles(from results: [PHPickerResult], completion: @escaping @MainActor ([URL]) -> Void) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("goat_webview_uploads", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let group = DispatchGroup()
        let lock = NSLock()
        var copied = [Int: URL]()
        for (index, result) in results.enumerated() {
            let provider = result.itemProvider
            let type: UTType = provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier) ? .movie : .image
            guard provider.hasItemConformingToTypeIdentifier(type.identifier) else { continue }
            group.enter()
            provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in
                defer { group.leave() }
                guard let url else { return }
                // 같은 이름 파일이 여러 개일 수 있어 항목마다 하위 폴더를 둔다.
                let folder = directory.appendingPathComponent(String(index), isDirectory: true)
                let destination = folder.appendingPathComponent(url.lastPathComponent)
                do {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try FileManager.default.copyItem(at: url, to: destination)
                    lock.lock()
                    copied[index] = destination
                    lock.unlock()
                } catch {
                    return
                }
            }
        }
        group.notify(queue: .main) {
            let urls = copied.keys.sorted().compactMap { copied[$0] }
            MainActor.assumeIsolated {
                completion(urls)
            }
        }
    }

    private static func topViewController(of view: UIView) -> UIViewController? {
        var top = view.window?.rootViewController
        while let presented = top?.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        return top
    }
}
