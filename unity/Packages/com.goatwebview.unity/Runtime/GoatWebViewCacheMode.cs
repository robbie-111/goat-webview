namespace Goat.WebView
{
    /// <summary>요청에 캐시를 쓰는 방식(UniWebViewCacheMode와 같다). <see cref="GoatWebView.SetCacheMode"/>로 정한다.</summary>
    public enum GoatWebViewCacheMode
    {
        /// <summary>캐시가 유효하면 쓰고, 아니면 네트워크에서 받는다(기본).</summary>
        Default,
        /// <summary>캐시를 쓰지 않고 항상 네트워크에서 받는다.</summary>
        NoCache,
        /// <summary>만료된 캐시라도 있으면 쓰고, 없을 때만 네트워크에서 받는다. Windows Editor에서는 Default로 동작한다.</summary>
        CacheElseLoad,
        /// <summary>캐시만 쓰고 네트워크에서 받지 않는다. 캐시가 없으면 로드가 실패한다. Windows Editor에서는 Default로 동작한다.</summary>
        CacheOnly,
    }
}
