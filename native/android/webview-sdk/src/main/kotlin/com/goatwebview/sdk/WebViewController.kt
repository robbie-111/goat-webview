package com.goatwebview.sdk

import android.annotation.SuppressLint
import android.app.Activity
import android.content.Context
import android.content.ContextWrapper
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Outline
import android.graphics.Path
import android.graphics.RectF
import android.net.Uri
import android.os.Build
import android.os.Looper
import android.util.Log
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.ViewOutlineProvider
import android.webkit.ConsoleMessage
import android.webkit.RenderProcessGoneDetail
import android.webkit.ValueCallback
import android.webkit.WebChromeClient
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebStorage
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.FrameLayout
import androidx.annotation.MainThread
import androidx.core.graphics.Insets
import androidx.core.net.toUri
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import androidx.webkit.WebMessageCompat
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import androidx.webkit.ScriptHandler
import kotlin.math.roundToInt

/**
 * Unity에 의존하지 않는 웹뷰 한 개의 소유자.
 *
 * 생성과 모든 공개 API 호출은 메인 스레드에서 수행한다.
 * 호스트가 [view]를 ViewGroup에 추가하고 Activity 생명주기에 맞춰 pause/resume/destroy를 호출한다.
 * [view]는 웹 콘텐츠 영역(폴백 화면과 WebView)과 상단 safe area 띠([setStatusBarColor])를 담는 컨테이너다.
 * 폴백 화면은 로드 중·실패 때 WebView 대신 보이며 닫기 버튼이 있다. 닫기 버튼을 누르면 SDK가 해제한 뒤 [WebViewEvent.Closed]를 보낸다.
 * 웹 콘텐츠 영역은 항상 상단 safe area(상태바·컷아웃) 중 컨테이너와 겹치는 부분을 비우고 그 아래부터 채운다.
 * safe area와 겹치지 않는 팝업형 컨테이너는 어느 방향으로도 줄이지 않는다.
 * 웹 콘텐츠 영역은 3버튼 내비게이션 바와 측면 디스플레이 컷아웃 중 컨테이너와 겹치는 만큼만 피하고, 제스처 내비게이션 핸들 뒤까지는 채운다.
 * JavaScript 평가 결과는 Android WebView가 반환한 JSON 문자열이며 오류/undefined는 null일 수 있다.
 */
@MainThread
@SuppressLint("SetJavaScriptEnabled")
class WebViewController(
    context: Context,
    config: WebViewConfig = WebViewConfig(),
    eventListener: (WebViewEvent) -> Unit,
) {
    private val webView: WebView
    // 폴백 화면(아래)과 WebView(위)를 겹쳐 담는 웹 콘텐츠 영역. safe area를 피해 배치하고 모서리는 이 뷰를 자른다.
    private val contentView: FrameLayout
    private val fallbackView: FallbackView
    private val containerView: FrameLayout
    private val statusBarView: View
    // 상태바(디스플레이 컷아웃 포함) 위쪽 inset과, 비운 영역을 칠할지 여부. 비우는 것은 항상 한다.
    private var topSafeAreaInset = 0
    private var statusBarColored = false
    // 컨테이너의 window 기준 위치. layout 때 갱신하고 다음 measure에서 쓴다.
    private val containerLocation = IntArray(2)
    // 3버튼 내비게이션 바와 측면 컷아웃 크기. 제스처 핸들은 터치 대상이 아니라 0이다.
    private var sideSafeAreaInsets = Insets.NONE
    private var listener: ((WebViewEvent) -> Unit)? = eventListener
    private var bridgeInstalled = false
    // 지금 메인 문서의 HTTP 상태. 새 탐색이 시작되면 200으로 되돌린다.
    private var mainFrameStatus = 200
    // 지금 메인 프레임 탐색을 실패로 봤는지(네트워크 오류, HTTP 400 이상). 켜져 있으면 로드가 끝나도 WebView를 드러내지 않는다.
    private var currentNavigationFailed = false
    private val scriptHandlers = mutableListOf<ScriptHandler>()
    private val documentStartScripts = config.documentStartScripts
    // 컨테이너 모서리 반경(px). 순서는 좌상, 우상, 좌하, 우하다.
    private val cornerRadii = FloatArray(4)
    private val cornerPath = Path()
    private val cornerRect = RectF()
    // 이 웹뷰가 연 갤러리 선택. 해제할 때 대기 중이면 취소한다.
    private var pendingFileChooser: Pair<Activity, ValueCallback<Array<Uri>>>? = null

    @Volatile
    var isDestroyed: Boolean = false
        private set

    val view: View
        get() {
            checkActive()
            return containerView
        }

    var isMessageBridgeAvailable: Boolean = false
        private set

    val currentUrl: String?
        get() {
            checkActive()
            return webView.url
        }

    init {
        checkMainThread()
        // 메인 문서 로드가 실패 없이 끝나야 WebView가 폴백 화면을 덮는다(iOS WebViewPlugin과 같음).
        webView = WebView(context).apply { visibility = View.INVISIBLE }
        // 닫기 버튼은 SDK가 웹뷰를 해제한 뒤 Closed를 보낸다(destroy가 listener를 비우므로 먼저 잡아 둔다).
        fallbackView = FallbackView(context) {
            val callback = listener
            destroy()
            callback?.invoke(WebViewEvent.Closed)
        }
        contentView = FrameLayout(context).apply {
            addView(fallbackView, FrameLayout.LayoutParams(FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT))
            addView(webView, FrameLayout.LayoutParams(FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT))
        }
        statusBarView = View(context).apply { visibility = View.GONE }
        // safe area와 겹치는 크기는 컨테이너의 window 위치에 달려 있으므로 직접 measure·layout한다.
        // measure와 layout이 같은 결과를 쓰게 해 WebView 크기가 레이아웃마다 바뀌지 않게 한다(스크롤·fixed 요소 깜박임 방지).
        containerView = object : FrameLayout(context) {
            override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
                val width = MeasureSpec.getSize(widthMeasureSpec)
                val height = MeasureSpec.getSize(heightMeasureSpec)
                setMeasuredDimension(width, height)
                measureInsideSafeArea(width, height)
            }

            override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
                layoutInsideSafeArea(right - left, bottom - top)
            }

            // API 33 미만에서 모서리마다 반경이 다르면 outline으로 자를 수 없어 웹 콘텐츠 영역을 path로 잘라 그린다.
            override fun drawChild(canvas: Canvas, child: View, drawingTime: Long): Boolean {
                if (child !== contentView || !clipsCornersByCanvas()) return super.drawChild(canvas, child, drawingTime)
                val count = canvas.save()
                canvas.translate(child.left.toFloat(), child.top.toFloat())
                canvas.clipPath(cornerPathFor(child.width, child.height))
                canvas.translate(-child.left.toFloat(), -child.top.toFloat())
                val drawn = super.drawChild(canvas, child, drawingTime)
                canvas.restoreToCount(count)
                return drawn
            }
        }.apply {
            addView(contentView, FrameLayout.LayoutParams(FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT))
            addView(statusBarView, FrameLayout.LayoutParams(FrameLayout.LayoutParams.MATCH_PARENT, 0, Gravity.TOP))
        }
        // 모서리는 상단 띠가 아니라 웹 콘텐츠 영역(폴백 화면, WebView)에서 자른다. 크기가 바뀌면 View가 outline을 다시 구한다.
        contentView.outlineProvider = object : ViewOutlineProvider() {
            override fun getOutline(view: View, outline: Outline) {
                val width = view.width
                val height = view.height
                when {
                    cornerRadii.all { it == cornerRadii[0] } ->
                        outline.setRoundRect(0, 0, width, height, clampedRadius(cornerRadii[0], width, height))
                    // 반경이 다를 때 path로 자르는 것은 API 33부터 지원한다. 그 아래는 컨테이너의 drawChild가 자른다.
                    Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU -> outline.setPath(cornerPathFor(width, height))
                    else -> outline.setRect(0, 0, width, height)
                }
            }
        }
        // insets는 소비하지 않고 그대로 하위 뷰에 넘긴다.
        ViewCompat.setOnApplyWindowInsetsListener(containerView) { _, insets ->
            topSafeAreaInset = insets.getInsets(
                WindowInsetsCompat.Type.statusBars() or WindowInsetsCompat.Type.displayCutout(),
            ).top
            // 3버튼 내비게이션 바와 측면 컷아웃만 피한다. 제스처 핸들 뒤는 웹이 채운다.
            // immersive로 바를 숨긴 호스트(Unity 등)에서는 일부 기기가 숨긴 바의 tappableElement를 그대로 돌려주므로,
            // 내비게이션 바가 보일 때만 그 값을 쓴다.
            val navigationBarVisible = insets.isVisible(WindowInsetsCompat.Type.navigationBars())
            sideSafeAreaInsets = insets.getInsets(
                (if (navigationBarVisible) WindowInsetsCompat.Type.tappableElement() else 0) or
                    WindowInsetsCompat.Type.displayCutout(),
            )
            updateSafeArea()
            insets
        }
        val origins = config.allowedMessageOrigins.toSet()
        val interceptor = config.requestInterceptor

        webView.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = true
            allowFileAccess = false
            allowContentAccess = false
            mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
            setSupportMultipleWindows(false)
            javaScriptCanOpenWindowsAutomatically = false
            // 핀치 줌은 setZoomEnabled로 켠다(기본 꺼짐, UniWebView와 같음). 화면 확대 버튼은 항상 숨긴다.
            setSupportZoom(false)
            builtInZoomControls = false
            displayZoomControls = false
        }

        webView.webChromeClient = object : WebChromeClient() {
            // SDK는 웹 콘솔을 직접 출력하지 않고 이벤트로만 넘긴다. 토큰 등이 포함될 수 있으므로 출력 여부는 호스트가 정한다.
            // true를 반환해 WebView 기본 logcat 출력(chromium 태그)도 막는다.
            override fun onConsoleMessage(message: ConsoleMessage): Boolean {
                val level = when (message.messageLevel()) {
                    ConsoleMessage.MessageLevel.ERROR -> WebViewEvent.ConsoleMessage.Level.ERROR
                    ConsoleMessage.MessageLevel.WARNING -> WebViewEvent.ConsoleMessage.Level.WARNING
                    ConsoleMessage.MessageLevel.DEBUG -> WebViewEvent.ConsoleMessage.Level.DEBUG
                    else -> WebViewEvent.ConsoleMessage.Level.LOG
                }
                emit(WebViewEvent.ConsoleMessage(level, message.message().orEmpty(), message.sourceId().orEmpty(), message.lineNumber()))
                return true
            }

            // <input type="file">. 갤러리(사진·동영상)만 열고, 고른 Uri를 페이지에 넘긴다.
            // 호스트 Activity가 있어야 열 수 있으며, 없으면 false를 반환해 선택을 막는다.
            override fun onShowFileChooser(
                webView: WebView,
                filePathCallback: ValueCallback<Array<Uri>>,
                fileChooserParams: FileChooserParams,
            ): Boolean {
                if (isDestroyed) return false
                val activity = webView.context.findActivity() ?: return false
                if (!FileChooserFragment.start(activity, filePathCallback, fileChooserParams)) return false
                pendingFileChooser = activity to filePathCallback
                return true
            }
        }

        webView.webViewClient = object : WebViewClient() {
            override fun shouldInterceptRequest(
                view: WebView,
                request: WebResourceRequest,
            ): WebResourceResponse? = if (isDestroyed) null else interceptor?.invoke(request)

            override fun onPageStarted(view: WebView, url: String, favicon: Bitmap?) {
                mainFrameStatus = 200
                currentNavigationFailed = false
                // WebView가 한 번 보인 뒤의 탐색 중에는 이전 페이지를 계속 보여 준다.
                if (webView.visibility != View.VISIBLE) fallbackView.state = FallbackView.State.LOADING
                emit(WebViewEvent.PageStarted(url))
                emitNavigation()
            }

            override fun onPageFinished(view: WebView, url: String) {
                if (!isDestroyed && !currentNavigationFailed) reveal()
                emit(WebViewEvent.PageFinished(url, mainFrameStatus))
                emitNavigation()
            }

            override fun doUpdateVisitedHistory(view: WebView, url: String?, isReload: Boolean) {
                emitNavigation()
            }

            override fun onReceivedError(
                view: WebView,
                request: WebResourceRequest,
                error: WebResourceError,
            ) {
                if (request.isForMainFrame) {
                    showFailure()
                    emit(WebViewEvent.LoadingErrorReceived(
                        WebViewEvent.LoadingErrorReceived.Kind.NETWORK,
                        error.errorCode,
                        error.description.toString(),
                        request.url.toString(),
                    ))
                }
            }

            override fun onReceivedHttpError(
                view: WebView,
                request: WebResourceRequest,
                errorResponse: WebResourceResponse,
            ) {
                // HTTP 오류 문서도 로드는 끝나므로 PageFinished의 statusCode로 알리고, WebView 대신 실패 화면을 보인다.
                if (request.isForMainFrame) {
                    mainFrameStatus = errorResponse.statusCode
                    if (errorResponse.statusCode >= 400) showFailure()
                }
            }

            override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
                val callback = listener
                destroy()
                callback?.invoke(WebViewEvent.LoadingErrorReceived(
                    WebViewEvent.LoadingErrorReceived.Kind.RENDERER,
                    -1,
                    "웹 콘텐츠 프로세스가 종료되었습니다. 새 웹뷰를 생성하세요.",
                ))
                return true
            }
        }

        installMessageBridge(origins)
    }

    /** 폴백 화면(로드 전·실패 시 보이는 화면과 닫기 버튼) 테마. 기본 [FallbackTheme.LIGHT]. */
    fun setFallbackTheme(theme: FallbackTheme) {
        checkActive()
        fallbackView.theme = theme
    }

    /**
     * 메시지를 받을 출처를 바꾼다. 지금 페이지에는 적용되지 않고 다음 탐색부터 적용된다.
     * 문서 시작 스크립트도 새 출처로 다시 건다. 빈 집합이면 메시지 브리지와 문서 시작 스크립트를 내린다.
     */
    fun setAllowedMessageOrigins(origins: Set<String>) {
        checkActive()
        WebViewConfig.requireValidOrigins(origins)
        removeMessageBridge()
        installMessageBridge(origins.toSet())
    }

    private fun installMessageBridge(origins: Set<String>) {
        val supportsMessages = WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER)
        val supportsScripts = documentStartScripts.isEmpty() ||
            WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT)
        // lint(RequiresFeature)는 변수에 담은 검사를 추적하지 못하므로 조건에서 직접 확인한다.
        isMessageBridgeAvailable = if (origins.isNotEmpty() && supportsScripts &&
            WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER)) {
            WebViewCompat.addWebMessageListener(webView, BRIDGE_NAME, origins) {
                    _, message, origin, isMainFrame, _ ->
                if (isMainFrame && message.type == WebMessageCompat.TYPE_STRING) {
                    emit(WebViewEvent.MessageReceived(message.data.orEmpty(), origin.toString()))
                }
            }
            bridgeInstalled = true
            if (WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT)) {
                for (script in documentStartScripts) {
                    scriptHandlers.add(WebViewCompat.addDocumentStartJavaScript(webView, script, origins))
                }
            }
            true
        } else {
            if (origins.isNotEmpty()) {
                emit(WebViewEvent.MessageBridgeUnavailable(
                    if (!supportsMessages) "설치된 Android System WebView가 메시지 수신을 지원하지 않습니다."
                    else "설치된 Android System WebView가 문서 시작 스크립트를 지원하지 않습니다.",
                ))
            }
            false
        }
    }

    private fun removeMessageBridge() {
        if (WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT)) {
            for (script in scriptHandlers) script.remove()
        }
        scriptHandlers.clear()
        if (bridgeInstalled && WebViewFeature.isFeatureSupported(WebViewFeature.WEB_MESSAGE_LISTENER)) {
            WebViewCompat.removeWebMessageListener(webView, BRIDGE_NAME)
            bridgeInstalled = false
        }
        isMessageBridgeAvailable = false
    }

    fun loadUrl(url: String) {
        checkActive()
        require(url.toUri().scheme?.lowercase() in setOf("https", "http")) {
            "HTTP(S) URL만 사용할 수 있습니다."
        }
        webView.loadUrl(url)
    }

    /** baseUrl을 지정하면 상대 경로 및 메시지 출처 판정에 사용한다. */
    fun loadHtml(html: String, baseUrl: String? = null) {
        checkActive()
        require(baseUrl == null || baseUrl.toUri().scheme?.lowercase() in setOf("https", "http")) {
            "baseUrl은 HTTP(S) URL이어야 합니다."
        }
        webView.loadDataWithBaseURL(baseUrl, html, "text/html", "UTF-8", null)
    }

    fun evaluateJavaScript(script: String, onResult: (String?) -> Unit = {}) {
        checkActive()
        webView.evaluateJavascript(script) { result ->
            if (!isDestroyed) onResult(result)
        }
    }

    fun goBack() {
        checkActive()
        if (webView.canGoBack()) webView.goBack()
    }

    fun goForward() {
        checkActive()
        if (webView.canGoForward()) webView.goForward()
    }

    fun reload() {
        checkActive()
        webView.reload()
    }

    fun stopLoading() {
        checkActive()
        webView.stopLoading()
    }

    fun setVisible(visible: Boolean) {
        checkActive()
        containerView.visibility = if (visible) View.VISIBLE else View.INVISIBLE
    }

    /** 오버스크롤 효과를 켜거나 끈다. 기본값은 WebView 기본 동작(켜짐)이다. */
    fun setScrollBounceEnabled(enabled: Boolean) {
        checkActive()
        webView.overScrollMode = if (enabled) View.OVER_SCROLL_IF_CONTENT_SCROLLS else View.OVER_SCROLL_NEVER
    }

    /** 요청에 캐시를 쓰는 방식. 기본 [CacheMode.DEFAULT]. 다음 로드부터 적용된다. */
    fun setCacheMode(mode: CacheMode) {
        checkActive()
        webView.settings.cacheMode = when (mode) {
            CacheMode.DEFAULT -> WebSettings.LOAD_DEFAULT
            CacheMode.NO_CACHE -> WebSettings.LOAD_NO_CACHE
            CacheMode.CACHE_ELSE_LOAD -> WebSettings.LOAD_CACHE_ELSE_NETWORK
            CacheMode.CACHE_ONLY -> WebSettings.LOAD_CACHE_ONLY
        }
    }

    /** 현재 캐시 사용 방식([WebSettings.getCacheMode] 값). 테스트에서 확인한다. */
    internal val cacheModeSetting: Int
        get() = webView.settings.cacheMode

    /**
     * 앱의 모든 WebView가 공유하는 메모리·디스크 리소스 캐시를 비운다(UniWebView CleanCache).
     * [includeStorage]가 true면 웹 저장소(localStorage, IndexedDB 등)도 지운다. 쿠키는 지우지 않는다.
     */
    fun cleanCache(includeStorage: Boolean) {
        checkActive()
        webView.clearCache(true)
        if (includeStorage) WebStorage.getInstance().deleteAllData()
    }

    /** 핀치 줌으로 콘텐츠 크기를 바꿀 수 있는지. 기본 false. 확대 버튼은 보이지 않는다. */
    fun setZoomEnabled(enabled: Boolean) {
        checkActive()
        webView.settings.setSupportZoom(enabled)
        webView.settings.builtInZoomControls = enabled
        webView.settings.displayZoomControls = false
    }

    /** 핀치 줌 허용 여부. 테스트에서 확인한다. */
    internal val isZoomEnabled: Boolean
        get() = webView.settings.supportZoom() && webView.settings.builtInZoomControls

    /**
     * 웹뷰 컨테이너를 중앙 기준으로 회전·확대한다(UniWebView SetTransform). 페이지 내용이 아니라 뷰 자체를 바꾸며
     * 호스트가 정한 레이아웃 크기는 그대로 두고 그리기와 터치 판정만 바뀐다. [rotation]은 도 단위이고 양수가 시계 방향, 배율 1은 원래 크기다.
     */
    fun setTransform(rotation: Float, scaleX: Float, scaleY: Float) {
        checkActive()
        containerView.rotation = rotation
        containerView.scaleX = scaleX
        containerView.scaleY = scaleY
    }

    /**
     * WebView가 비워 둔 위쪽 상태바(디스플레이 컷아웃 포함) 영역을 (r, g, b, a) 색으로 칠한다.
     * WebView는 색과 관계없이 항상 그 아래부터 채우며, 각 값은 0..1이고 [a]가 0이면(기본값) 칠하지 않아 투명하다.
     * 아래쪽 시스템 바와 좌우는 칠하지 않는다.
     * Unity C#의 Color를 변환 없이 넘길 수 있도록 iOS와 같은 원시 타입을 받는다. 상태바 아이콘 색은 호스트(Activity)가 정한다.
     */
    fun setStatusBarColor(r: Float, g: Float, b: Float, a: Float) {
        checkActive()
        statusBarColored = a > 0f
        // Float 버전 Color.argb는 API 26부터라 0..255 정수로 바꿔 쓴다.
        if (statusBarColored) statusBarView.setBackgroundColor(Color.argb(channel(a), channel(r), channel(g), channel(b)))
        updateSafeArea()
        ViewCompat.requestApplyInsets(containerView)
        Log.d(LOG_TAG, "setStatusBarColor colored=$statusBarColored topSafeAreaInset=${topSafeAreaInset}px attached=${containerView.isAttachedToWindow}")
    }

    /**
     * 웹 콘텐츠 영역(상단 safe area 띠 아래의 폴백 화면과 WebView)의 모서리를 둥글게 자른다. 띠는 자르지 않는다. UniWebView의 SetRoundCornerRadius에 대응한다.
     * 풀스크린에서도 띠 아래 웹 영역의 위쪽 모서리가 둥글게 보이며, 팝업처럼 safe area와 겹치지 않으면 컨테이너 모서리와 같다.
     * 단위는 px이며 0 미만은 0으로 본다. 0인 모서리는 각지게 두고, 반경은 웹 콘텐츠 영역 짧은 변의 절반을 넘지 않는다.
     * 네 값이 같으면 모든 API에서 outline으로 매끄럽게 자른다. 값이 다르면 API 33 이상은 outline으로,
     * 그 아래는 그리기 영역을 path로 자르므로 경계가 계단처럼 보일 수 있다.
     */
    fun setRoundCornerRadius(topLeft: Float, topRight: Float, bottomLeft: Float, bottomRight: Float) {
        checkActive()
        floatArrayOf(topLeft, topRight, bottomLeft, bottomRight).forEachIndexed { index, radius ->
            cornerRadii[index] = if (radius.isNaN()) 0f else radius.coerceAtLeast(0f)
        }
        contentView.clipToOutline = cornerRadii.any { it > 0f } && !clipsCornersByCanvas()
        contentView.invalidateOutline()
        containerView.invalidate()
    }

    /** 네 모서리에 같은 반경(px)을 쓴다. */
    fun setRoundCornerRadius(radius: Float) = setRoundCornerRadius(radius, radius, radius, radius)

    /** 좌상, 우상, 좌하, 우하 순서의 모서리 반경(px). 테스트에서 확인한다. */
    internal val roundCornerRadii: List<Float>
        get() = cornerRadii.toList()

    fun pause() {
        checkActive()
        webView.onPause()
    }

    fun resume() {
        checkActive()
        webView.onResume()
    }

    /** 재호출해도 안전하며 이 시점부터 이벤트와 평가 결과를 전달하지 않는다. */
    fun destroy() {
        checkMainThread()
        if (isDestroyed) return
        isDestroyed = true
        listener = null
        pendingFileChooser?.let { (activity, callback) -> FileChooserFragment.cancel(activity, callback) }
        pendingFileChooser = null
        removeMessageBridge()
        ViewCompat.setOnApplyWindowInsetsListener(containerView, null)
        (containerView.parent as? ViewGroup)?.removeView(containerView)
        contentView.removeView(webView)
        webView.stopLoading()
        webView.webChromeClient = null
        webView.webViewClient = WebViewClient()
        webView.removeAllViews()
        webView.destroy()
    }

    /** inset이나 색이 바뀌면 띠 표시 여부를 갱신하고 다시 배치한다. 위치 계산은 [safeAreaFor]가 한다. */
    private fun updateSafeArea() {
        statusBarView.visibility = if (statusBarColored) View.VISIBLE else View.GONE
        containerView.requestLayout()
    }

    /** 컨테이너 안에서 웹 콘텐츠 영역(폴백 화면, WebView)이 놓일 영역. 각 값은 컨테이너가 safe area와 겹쳐서 비우는 크기다. */
    private class SafeArea(val left: Int, val top: Int, val right: Int, val bottom: Int, val width: Int, val height: Int)

    /**
     * 컨테이너가 safe area와 겹치는 만큼만 비운 영역을 계산한다.
     * 풀스크린이면 상태바·3버튼 바·컷아웃을 피하고, safe area와 겹치지 않는 팝업은 컨테이너를 그대로 쓴다.
     */
    private fun safeAreaFor(width: Int, height: Int): SafeArea {
        val window = containerView.rootView
        val x = containerLocation[0]
        val y = containerLocation[1]
        val side = sideSafeAreaInsets
        val top = (topSafeAreaInset - y).coerceIn(0, height)
        val bottom = (side.bottom - (window.height - (y + height))).coerceIn(0, height - top)
        val left = (side.left - x).coerceIn(0, width)
        val right = (side.right - (window.width - (x + width))).coerceIn(0, width - left)
        return SafeArea(left, top, right, bottom, width - left - right, height - top - bottom)
    }

    /** 마지막으로 알려진 컨테이너 위치로 웹 콘텐츠 영역과 띠를 한 번만 measure한다. */
    private fun measureInsideSafeArea(width: Int, height: Int) {
        val area = safeAreaFor(width, height)
        contentView.measure(exactly(area.width), exactly(area.height))
        statusBarView.measure(exactly(width), exactly(area.top))
    }

    /** 현재 위치로 다시 계산해, 위치가 바뀌어 크기가 달라졌을 때만 다시 measure하고 한 번만 layout한다. */
    private fun layoutInsideSafeArea(width: Int, height: Int) {
        containerView.getLocationInWindow(containerLocation)
        val area = safeAreaFor(width, height)
        if (contentView.measuredWidth != area.width || contentView.measuredHeight != area.height) {
            contentView.measure(exactly(area.width), exactly(area.height))
        }
        contentView.layout(area.left, area.top, area.left + area.width, area.top + area.height)
        if (statusBarView.measuredWidth != width || statusBarView.measuredHeight != area.top) {
            statusBarView.measure(exactly(width), exactly(area.top))
        }
        statusBarView.layout(0, 0, width, area.top)
    }

    private fun reveal() {
        webView.visibility = View.VISIBLE
        fallbackView.state = FallbackView.State.LOADED
    }

    private fun showFailure() {
        if (isDestroyed) return
        currentNavigationFailed = true
        webView.visibility = View.INVISIBLE
        fallbackView.state = FallbackView.State.FAILED
    }

    private fun channel(value: Float) = (value.coerceIn(0f, 1f) * 255f).roundToInt()

    // 반경이 모서리마다 다르고 outline path로 자를 수 없는 API(33 미만)인지
    private fun clipsCornersByCanvas(): Boolean =
        Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU && cornerRadii.any { it != cornerRadii[0] }

    private fun clampedRadius(radius: Float, width: Int, height: Int) = radius.coerceAtMost(minOf(width, height) / 2f)

    private fun cornerPathFor(width: Int, height: Int): Path {
        val (topLeft, topRight, bottomLeft, bottomRight) = cornerRadii.map { clampedRadius(it, width, height) }
        cornerRect.set(0f, 0f, width.toFloat(), height.toFloat())
        cornerPath.reset()
        // addRoundRect의 반경 순서는 좌상, 우상, 우하, 좌하이며 각각 (x, y)다.
        cornerPath.addRoundRect(
            cornerRect,
            floatArrayOf(topLeft, topLeft, topRight, topRight, bottomRight, bottomRight, bottomLeft, bottomLeft),
            Path.Direction.CW,
        )
        return cornerPath
    }

    private tailrec fun Context.findActivity(): Activity? = when (this) {
        is Activity -> this
        is ContextWrapper -> baseContext?.findActivity()
        else -> null
    }

    private fun exactly(size: Int) = View.MeasureSpec.makeMeasureSpec(size, View.MeasureSpec.EXACTLY)

    private fun emit(event: WebViewEvent) {
        if (!isDestroyed) listener?.invoke(event)
    }

    private fun emitNavigation() {
        if (!isDestroyed) {
            emit(WebViewEvent.NavigationChanged(webView.url, webView.canGoBack(), webView.canGoForward()))
        }
    }

    private fun checkActive() {
        checkMainThread()
        check(!isDestroyed) { "해제된 웹뷰입니다. 새 WebViewController를 생성하세요." }
    }

    private fun checkMainThread() {
        check(Looper.myLooper() == Looper.getMainLooper()) { "웹뷰 API는 메인 스레드에서 호출해야 합니다." }
    }

    companion object {
        const val BRIDGE_NAME = "WebViewKit"
        private const val LOG_TAG = "GoatWebView"
    }
}
