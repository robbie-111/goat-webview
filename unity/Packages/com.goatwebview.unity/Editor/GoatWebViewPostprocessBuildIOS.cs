#if UNITY_IOS
using System.IO;
using System.Text;
using UnityEditor;
using UnityEditor.Build;
using UnityEditor.Build.Reporting;
using UnityEditor.iOS.Xcode;
using Goat.WebView;

namespace Goat.WebView.Editor
{
    /// <summary>
    /// iOS 빌드 직후 Xcode 프로젝트에 카메라 권한 문구를 넣는다. UnityEditor.iOS.Xcode는 iOS 빌드 모듈이 있을 때만 있으므로 UNITY_IOS에서만 컴파일한다.
    /// 옵션이 켜져 있거나 의존 패키지가 요청했고(RequireCameraUsageDescription) Info.plist에 NSCameraUsageDescription이 없으면 영어 문구를 넣고, 언어별 {lang}.lproj/InfoPlist.strings를 메인 타깃에 추가한다.
    /// Player Settings나 다른 플러그인이 넣은 값이 있으면 아무것도 하지 않는다.
    /// </summary>
    class GoatWebViewPostprocessBuildIOS : IPostprocessBuildWithReport
    {
        private const string CAMERA_USAGE_KEY = "NSCameraUsageDescription";
        private const string INFO_PLIST_STRINGS = "InfoPlist.strings";

        // 첫 항목(en)은 Info.plist 기본값으로도 쓴다.
        private static readonly (string language, string description)[] CAMERA_USAGE_DESCRIPTIONS =
        {
            ("en", "This app uses the camera to attach photos or videos on web pages."),
            ("ko", "웹 페이지에 사진이나 동영상을 첨부하기 위해 카메라 권한을 사용합니다."),
            ("ja", "ウェブページに写真や動画を添付するためにカメラを使用します。"),
            ("zh-Hans", "此应用使用相机为网页附加照片或视频。"),
            ("zh-Hant", "此應用程式會使用相機以便為網頁附加照片或影片。"),
            ("de", "Diese App verwendet die Kamera, um Fotos oder Videos auf Webseiten anzuhängen."),
            ("es", "Esta aplicación usa la cámara para adjuntar fotos o videos en páginas web."),
            ("fr", "Cette application utilise l'appareil photo pour joindre des photos ou des vidéos sur des pages web."),
        };

        int IOrderedCallback.callbackOrder => 100;

        public void OnPostprocessBuild(BuildReport report)
        {
            if (report.summary.platform != BuildTarget.iOS || GoatWebViewBuildSettings.instance.CameraUsageDescriptionEnabled is false)
            {
                return;
            }

            string outputPath = report.summary.outputPath;
            string plistPath = Path.Combine(outputPath, "Info.plist");
            if (File.Exists(plistPath) is false)
            {
                GoatWebViewLog.Warning($"Could not find Info.plist file at: {plistPath}");
                return;
            }

            PlistDocument plist = new PlistDocument();
            plist.ReadFromFile(plistPath);
            if (plist.root[CAMERA_USAGE_KEY] is PlistElementString existing && string.IsNullOrWhiteSpace(existing.value) is false)
            {
                return;
            }

            plist.root.SetString(CAMERA_USAGE_KEY, CAMERA_USAGE_DESCRIPTIONS[0].description);
            plist.WriteToFile(plistPath);

            string projectPath = PBXProject.GetPBXProjectPath(outputPath);
            PBXProject project = new PBXProject();
            project.ReadFromFile(projectPath);
            string targetGuid = project.GetUnityMainTargetGuid();
            foreach (var (language, description) in CAMERA_USAGE_DESCRIPTIONS)
            {
                string stringsPath = $"{language}.lproj/{INFO_PLIST_STRINGS}";
                string fullPath = Path.Combine(outputPath, stringsPath);
                Directory.CreateDirectory(Path.GetDirectoryName(fullPath));
                UpsertString(fullPath, CAMERA_USAGE_KEY, description);
                project.AddFileToBuild(targetGuid, project.AddFile(stringsPath, stringsPath));
            }
            project.WriteToFile(projectPath);
            GoatWebViewLog.Info($"Added {CAMERA_USAGE_KEY} to Info.plist and {CAMERA_USAGE_DESCRIPTIONS.Length} localizations.");
        }

        // .strings 파일에서 key 줄만 바꾸거나 추가한다. 다른 키는 그대로 둔다.
        private static void UpsertString(string path, string key, string value)
        {
            string entry = $"\"{key}\" = \"{value.Replace("\\", "\\\\").Replace("\"", "\\\"")}\";";
            StringBuilder content = new StringBuilder();
            bool replaced = false;
            if (File.Exists(path))
            {
                foreach (string line in File.ReadAllLines(path))
                {
                    bool isKey = line.TrimStart().StartsWith($"\"{key}\"");
                    content.AppendLine(isKey ? entry : line);
                    replaced |= isKey;
                }
            }
            if (replaced is false)
            {
                content.AppendLine(entry);
            }
            File.WriteAllText(path, content.ToString());
        }
    }
}
#endif
