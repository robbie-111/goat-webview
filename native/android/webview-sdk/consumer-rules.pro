# 플랫폼 Fragment는 Activity 재생성 때 클래스 이름과 기본 생성자로 다시 만들어진다
-keep class com.goatwebview.sdk.FileChooserFragment { public <init>(); }
