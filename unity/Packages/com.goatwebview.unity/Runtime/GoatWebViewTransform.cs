namespace Goat.WebView
{
    /// <summary>
    /// 웹뷰의 회전·확대(UniWebViewTransform과 같다). <see cref="GoatWebView.SetTransform"/>로 적용한다.
    /// 페이지 내용이 아니라 웹뷰 자체를 영역 중심 기준으로 바꾼다.
    /// </summary>
    public class GoatWebViewTransform
    {
        /// <summary>회전 각도(도). 양수는 시계 방향, 음수는 반시계 방향이다. 기본 0.</summary>
        public float Rotation { get; set; }
        /// <summary>X축 배율. 1은 원래 크기, 1보다 크면 확대, 작으면 축소한다. 기본 1.</summary>
        public float ScaleX { get; set; } = 1;
        /// <summary>Y축 배율. 기본 1.</summary>
        public float ScaleY { get; set; } = 1;
    }
}
