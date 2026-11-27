package com.goatwebview.sdk

import android.content.Context
import android.os.Looper
import android.webkit.CookieManager
import android.webkit.WebStorage
import android.webkit.WebView
import androidx.annotation.MainThread

/**
 * 앱의 모든 WebView가 공유하는 데이터를 지운다. 개발·테스트용이다.
 * 열려 있는 웹뷰에는 다시 로드한 뒤 반영된다.
 */
object WebViewData {
    /** 메모리·디스크 리소스 캐시와 웹 저장소(localStorage, Web SQL 등)를 지운다. 쿠키는 그대로 둔다. */
    @MainThread
    fun clear(context: Context) {
        check(Looper.myLooper() == Looper.getMainLooper()) { "웹뷰 데이터는 메인 스레드에서 초기화해야 합니다." }

        // 웹뷰가 없을 때도 부를 수 있도록 임시 인스턴스로 앱 공용 캐시를 비운다.
        val webView = WebView(context)
        try {
            webView.clearCache(true)
        } finally {
            webView.destroy()
        }
        WebStorage.getInstance().deleteAllData()
    }

    /** 쿠키를 모두 지우고 디스크에 반영한다. */
    fun clearCookies() {
        CookieManager.getInstance().run {
            removeAllCookies(null)
            flush()
        }
    }
}
