import Foundation

/// 요청에 캐시를 쓰는 방식(UniWebViewCacheMode, Android `CacheMode`와 같은 값).
public enum CacheMode: Int {
    /// 캐시가 유효하면 쓰고 아니면 네트워크에서 받는다(기본).
    case `default`
    /// 항상 네트워크에서 받는다.
    case noCache
    /// 만료된 캐시라도 있으면 쓰고, 없을 때만 네트워크에서 받는다.
    case cacheElseLoad
    /// 캐시만 쓴다. 없으면 로드가 실패한다.
    case cacheOnly

    var cachePolicy: URLRequest.CachePolicy {
        switch self {
        case .default: return .useProtocolCachePolicy
        case .noCache: return .reloadIgnoringLocalCacheData
        case .cacheElseLoad: return .returnCacheDataElseLoad
        case .cacheOnly: return .returnCacheDataDontLoad
        }
    }
}
