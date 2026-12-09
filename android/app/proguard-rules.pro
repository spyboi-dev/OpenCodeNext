# Works around a native crash in JIT-compiled OkHttp hostname parsing by keeping the IDN table out of that method.
-keep,allowobfuscation class okhttp3.internal.idn.** { <fields>; <methods>; }

# Keep @JavascriptInterface bridges used by headless WebView agent automation.
-keepattributes JavascriptInterface,RuntimeVisibleAnnotations
-keepclassmembers class ai.opencode.feature.media.browser.agent.AgentBrowserTabPool$JsBridge {
    @android.webkit.JavascriptInterface <methods>;
}
