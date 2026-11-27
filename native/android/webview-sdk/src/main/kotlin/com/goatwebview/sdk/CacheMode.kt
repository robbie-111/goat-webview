package com.goatwebview.sdk

/**
 * 요청에 캐시를 쓰는 방식(UniWebViewCacheMode와 같은 의미). 기본은 [DEFAULT].
 * [DEFAULT] 캐시가 유효하면 쓰고 아니면 네트워크, [NO_CACHE] 항상 네트워크,
 * [CACHE_ELSE_LOAD] 만료된 캐시라도 있으면 쓰고 없을 때만 네트워크, [CACHE_ONLY] 캐시만 쓰고 없으면 실패.
 */
enum class CacheMode { DEFAULT, NO_CACHE, CACHE_ELSE_LOAD, CACHE_ONLY }
