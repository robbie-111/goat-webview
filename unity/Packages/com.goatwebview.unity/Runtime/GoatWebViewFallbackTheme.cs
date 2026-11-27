namespace Goat.WebView
{
    /// <summary>폴백 화면(로드 전·실패 시 웹뷰 자리에 보이는 화면과 닫기 버튼)의 테마.</summary>
    internal enum GoatWebViewFallbackTheme
    {
        /// <summary>밝은 테마(기본).</summary>
        Light,
        /// <summary>어두운 테마.</summary>
        Dark,
        /// <summary>기기의 다크 모드 설정을 따르고, 실행 중에 바뀌어도 반영한다.</summary>
        System,
    }
}
