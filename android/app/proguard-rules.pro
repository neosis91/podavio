# Built from JNI in pcm_convert.cpp (analysisFinish); R8 sees no Kotlin caller.
-keep class org.podavio.app.NativeAnalysis {
    <init>(byte[], byte[], int, int);
    *;
}
