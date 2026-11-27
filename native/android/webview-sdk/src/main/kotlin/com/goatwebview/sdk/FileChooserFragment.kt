package com.goatwebview.sdk

import android.annotation.SuppressLint
import android.app.Activity
import android.app.Fragment
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.ext.SdkExtensions
import android.provider.MediaStore
import android.webkit.ValueCallback
import android.webkit.WebChromeClient

/**
 * `<input type="file">`을 누르면 갤러리(사진·동영상)만 연다. 카메라와 일반 파일 선택은 보이지 않는다.
 *
 * 호스트 Activity(Unity의 UnityPlayerActivity 등)에 화면 없는 Fragment로 붙어 선택 결과를 받는다.
 * 선택 화면이 준 content:// Uri의 읽기 권한은 결과를 받은 Activity에 묶이므로, 오래 사는 호스트 Activity에 붙어야
 * WebView가 나중에(폼 제출 때) 읽을 수 있다. 호스트가 androidx Fragment를 지원한다고 보장할 수 없어 `android.app.Fragment`를 쓴다.
 * 시스템이 Activity 재생성 때 다시 만들 수 있도록 public이며 인자 없는 생성자만 둔다(SDK 사용자가 직접 쓰는 API는 아니다).
 * 대기 중인 선택은 한 번에 하나다.
 */
@Suppress("DEPRECATION")
class FileChooserFragment : Fragment() {
    private var callback: ValueCallback<Array<Uri>>? = null

    @Deprecated("호스트가 Activity Result API를 지원한다고 보장할 수 없어 기존 API를 쓴다.")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode != REQUEST_CODE) {
            super.onActivityResult(requestCode, resultCode, data)
            return
        }
        deliver(if (resultCode == Activity.RESULT_OK) resultUris(data) else null)
    }

    // 콜백은 정확히 한 번만 부른다.
    private fun deliver(result: Array<Uri>?) {
        val pending = callback ?: return
        callback = null
        pending.onReceiveValue(result)
    }

    private fun resultUris(data: Intent?): Array<Uri>? {
        val clip = data?.clipData
        val single = data?.data
        return when {
            clip != null && clip.itemCount > 0 -> Array(clip.itemCount) { clip.getItemAt(it).uri }
            single != null -> arrayOf(single)
            else -> null
        }
    }

    companion object {
        private const val TAG = "GoatWebViewFileChooser"
        private const val REQUEST_CODE = 0x5057

        /**
         * 갤러리를 연다. 열지 못하면 콜백을 부르지 않고 false를 반환한다(WebView 규약).
         * 이전 선택이 남아 있으면 취소로 끝낸다.
         */
        internal fun start(activity: Activity, callback: ValueCallback<Array<Uri>>, params: WebChromeClient.FileChooserParams): Boolean {
            if (activity.isFinishing || activity.isDestroyed) return false
            return try {
                val fragment = attach(activity)
                fragment.deliver(null)
                fragment.callback = callback
                fragment.startActivityForResult(galleryIntent(params), REQUEST_CODE)
                true
            } catch (_: Exception) {
                (activity.fragmentManager.findFragmentByTag(TAG) as? FileChooserFragment)?.callback = null
                false
            }
        }

        /** [callback]이 대기 중이면 취소로 끝낸다. 웹뷰를 해제할 때 쓴다. */
        internal fun cancel(activity: Activity, callback: ValueCallback<Array<Uri>>) {
            val fragment = activity.fragmentManager.findFragmentByTag(TAG) as? FileChooserFragment ?: return
            if (fragment.callback === callback) fragment.deliver(null)
        }

        private fun attach(activity: Activity): FileChooserFragment {
            val manager = activity.fragmentManager
            (manager.findFragmentByTag(TAG) as? FileChooserFragment)?.let { return it }
            val fragment = FileChooserFragment()
            manager.beginTransaction().add(fragment, TAG).commitAllowingStateLoss()
            manager.executePendingTransactions()
            return fragment
        }

        /**
         * 사진·동영상만 고르는 인텐트. accept가 이미지만이면 사진, 영상만이면 동영상, 그 밖에는 둘 다.
         * 시스템 포토 피커(Android 13+, 또는 업데이트된 Android 11·12)를 쓰고, 없으면 미디어 형식만 허용한 문서 선택으로 대신한다.
         */
        private fun galleryIntent(params: WebChromeClient.FileChooserParams): Intent {
            val mediaType = mediaType(params.acceptTypes?.toList().orEmpty())
            val multiple = params.mode == WebChromeClient.FileChooserParams.MODE_OPEN_MULTIPLE
            if (isPhotoPickerAvailable()) {
                return photoPickerIntent(mediaType, multiple)
            }
            return Intent(Intent.ACTION_GET_CONTENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = mediaType ?: "*/*"
                if (mediaType == null) putExtra(Intent.EXTRA_MIME_TYPES, arrayOf(IMAGE, VIDEO))
                if (multiple) putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
            }
        }

        // isPhotoPickerAvailable()로 확인한 뒤에만 부른다.
        @SuppressLint("NewApi")
        private fun photoPickerIntent(mediaType: String?, multiple: Boolean) = Intent(MediaStore.ACTION_PICK_IMAGES).apply {
            if (mediaType != null) type = mediaType
            if (multiple) putExtra(MediaStore.EXTRA_PICK_IMAGES_MAX, MediaStore.getPickImagesMaxLimit())
        }

        private fun isPhotoPickerAvailable(): Boolean = when {
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU -> true
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.R -> SdkExtensions.getExtensionVersion(Build.VERSION_CODES.R) >= 2
            else -> false
        }

        /** 이미지 또는 동영상 MIME 와일드카드([IMAGE], [VIDEO]). 둘 다 허용하거나 판단할 수 없으면 null. */
        internal fun mediaType(acceptTypes: List<String>): String? {
            val types = acceptTypes.map { it.trim().lowercase() }.filter { it.isNotEmpty() }
            val image = types.any { it.startsWith("image/") }
            val video = types.any { it.startsWith("video/") }
            return when {
                image && !video -> IMAGE
                video && !image -> VIDEO
                else -> null
            }
        }

        private const val IMAGE = "image/*"
        private const val VIDEO = "video/*"
    }
}
