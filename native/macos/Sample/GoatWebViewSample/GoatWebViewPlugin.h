// Sources/WebView.mm의 extern "C" 함수 중 샘플이 쓰는 것. 시그니처는 WebView.mm과 같아야 한다.
// Unity Editor는 같은 함수를 C# DllImport로 부른다(unity/Packages/com.goatwebview.unity/Runtime/Internal/GoatWebViewEditorView.cs).

#import <Foundation/Foundation.h>

void _CWebViewPlugin_InitStatic(BOOL inEditor, BOOL useMetal);
void *_CWebViewPlugin_Init(const char *gameObject, BOOL transparent, BOOL zoom, int width, int height, const char *ua, BOOL separated);
void _CWebViewPlugin_Destroy(void *instance);
void _CWebViewPlugin_SetRect(void *instance, int width, int height);
void _CWebViewPlugin_SetVisibility(void *instance, BOOL visibility);
void _CWebViewPlugin_LoadURL(void *instance, const char *url);
void _CWebViewPlugin_GoBack(void *instance);
void _CWebViewPlugin_GoForward(void *instance);
void _CWebViewPlugin_Reload(void *instance);
void _CWebViewPlugin_SendMouseEvent(void *instance, int x, int y, float deltaY, int mouseState);
void _CWebViewPlugin_SendKeyEvent(void *instance, int x, int y, char *keyChars, unsigned short keyCode, int keyState);
void _CWebViewPlugin_Update(void *instance, BOOL refreshBitmap, int devicePixelRatio);
int _CWebViewPlugin_BitmapWidth(void *instance);
int _CWebViewPlugin_BitmapHeight(void *instance);
BOOL _CWebViewPlugin_BitmapARGB(void *instance);
void *_CWebViewPlugin_Render(void *instance, void *textureBuffer);
const char *_CWebViewPlugin_GetMessage(void *instance);
