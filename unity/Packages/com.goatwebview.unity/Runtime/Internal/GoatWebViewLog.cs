using System.Runtime.CompilerServices;
using UnityEngine;

[assembly: InternalsVisibleTo("Goat.WebView.Editor")]

namespace Goat.WebView
{
    /// <summary>패키지 로그. 모든 메시지 앞에 [GoatWebView]를 붙여 Unity 콘솔에 남긴다. 샘플 코드는 이 클래스를 쓰지 않는다.</summary>
    internal static class GoatWebViewLog
    {
        const string Tag = "[GoatWebView] ";

        [HideInCallstack]
        public static void Info(string message) => Debug.Log(Tag + message);

        [HideInCallstack]
        public static void Warning(string message) => Debug.LogWarning(Tag + message);

        [HideInCallstack]
        public static void Error(string message) => Debug.LogError(Tag + message);
    }
}
