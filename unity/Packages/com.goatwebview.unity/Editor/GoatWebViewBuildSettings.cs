using UnityEditor;
using UnityEngine;
using Goat.WebView;

namespace Goat.WebView.Editor
{
    /// <summary>
    /// 빌드 후처리(GoatWebViewPostGenerateGradleAndroidProject, GoatWebViewPostprocessBuildIOS)가 읽는 옵션. ProjectSettings/GoatWebViewSettings.asset에 저장되며
    /// Edit > Project Settings > Player > Goat WebView 에서 바꾼다.
    /// </summary>
    [FilePath("ProjectSettings/GoatWebViewSettings.asset", FilePathAttribute.Location.ProjectFolder)]
    public class GoatWebViewBuildSettings : ScriptableSingleton<GoatWebViewBuildSettings>
    {
        [Tooltip("Android: http:// 페이지 허용(usesCleartextTraffic). 기본 꺼짐. 개발용이다.")]
        public bool allowCleartextTraffic;

        [Tooltip("iOS: Info.plist에 NSCameraUsageDescription이 없으면 추가(8개 언어). 기본 꺼짐. 파일 첨부 페이지를 iOS 18.4 미만에서 열면 필요하다.")]
        public bool addCameraUsageDescription;

        /// <summary>
        /// 웹뷰로 파일 첨부 페이지를 여는 패키지가 Editor 스크립트의 [InitializeOnLoadMethod]에서 부른다.
        /// 프로젝트 설정과 상관없이 iOS 빌드에 NSCameraUsageDescription을 넣는다. 값은 저장하지 않는다.
        /// 패키지마다 자체 후처리를 두면 같은 키를 여러 번 쓰므로, 후처리는 이 패키지 한 곳에서만 한다.
        /// </summary>
        public static void RequireCameraUsageDescription() => CameraUsageDescriptionRequired = true;

        internal static bool CameraUsageDescriptionRequired { get; private set; }

        /// <summary>빌드에 적용할 cleartext 허용 여부.</summary>
        internal bool CleartextTrafficEnabled => allowCleartextTraffic;

        /// <summary>빌드에 적용할 카메라 문구 여부. 의존 패키지가 요청했으면 켠다.</summary>
        internal bool CameraUsageDescriptionEnabled => addCameraUsageDescription || CameraUsageDescriptionRequired;

        public void Save()
        {
            Save(true);
        }
    }

    static class GoatWebViewSettingsProvider
    {
        static GUIStyle sectionStyle;
        static GUIStyle labelStyle;
        static GUIStyle labelOnStyle;
        static GUIStyle descriptionStyle;

        // Project Settings 트리에서 Player 아래 하위 항목으로 보인다(경로에 "/"로 중첩).
        [SettingsProvider]
        static SettingsProvider Create() => new SettingsProvider("Project/Player/Goat WebView", SettingsScope.Project)
        {
            label = "Goat WebView",
            guiHandler = _ => Draw(),
            keywords = new[] { "webview", "android", "manifest", "cleartext", "http", "hardwareAccelerated", "ios", "camera", "info.plist", "NSCameraUsageDescription" },
        };

        static void EnsureStyles()
        {
            if (sectionStyle != null) return;
            sectionStyle = new GUIStyle(EditorStyles.boldLabel) { margin = new RectOffset(0, 0, 8, 4) };
            labelStyle = new GUIStyle(EditorStyles.label);
            labelOnStyle = new GUIStyle(EditorStyles.label);
            labelOnStyle.normal.textColor = EditorGUIUtility.isProSkin ? new Color(0.49f, 0.68f, 1f) : new Color(0.05f, 0.33f, 0.76f);
            descriptionStyle = new GUIStyle(EditorStyles.miniLabel) { wordWrap = true, margin = new RectOffset(16, 0, 0, 8) };
            descriptionStyle.normal.textColor = EditorStyles.miniLabel.normal.textColor * 0.85f;
        }

        static void Draw()
        {
            EnsureStyles();
            var settings = GoatWebViewBuildSettings.instance;

            using (new EditorGUILayout.VerticalScope(new GUIStyle { margin = new RectOffset(10, 10, 0, 0) }))
            {
                GUILayout.Label("Android", sectionStyle);
                if (Option("Uses Cleartext Traffic", "Allows loading http:// pages.", settings.CleartextTrafficEnabled, out var allow))
                {
                    settings.allowCleartextTraffic = allow;
                    settings.Save();
                }

                // 옵션이 아니라 고정 동작이므로 옵션과 분리해 안내 상자로 보여 준다.
                GUILayout.Space(8);
                EditorGUILayout.HelpBox("hardwareAccelerated is always enabled (required by WebView).", MessageType.Info);

                GUILayout.Label("iOS", sectionStyle);
                // 의존 패키지가 요청했으면 켜진 상태로 잠근다.
                bool required = GoatWebViewBuildSettings.CameraUsageDescriptionRequired;
                using (new EditorGUI.DisabledScope(required))
                {
                    string description = "Adds a localized NSCameraUsageDescription if not set. Needed below iOS 18.4 when a page has file upload."
                        + (required ? " Required by a package that depends on Goat WebView." : "");
                    if (Option("Camera Usage Description", description, settings.CameraUsageDescriptionEnabled, out var camera) && required is false)
                    {
                        settings.addCameraUsageDescription = camera;
                        settings.Save();
                    }
                }
            }
        }

        // UniWebView 설정 화면과 같은 한 줄 구성: 라벨(켜지면 강조색) + 오른쪽 체크박스, 아래 줄 설명. 값이 바뀌면 true.
        static bool Option(string label, string description, bool value, out bool newValue)
        {
            using (new EditorGUILayout.HorizontalScope())
            {
                GUILayout.Label(label, value ? labelOnStyle : labelStyle);
                GUILayout.FlexibleSpace();
                newValue = EditorGUILayout.Toggle(value, GUILayout.Width(18));
            }
            GUILayout.Label(description, descriptionStyle);
            return newValue != value;
        }
    }
}
