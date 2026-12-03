# This prevents the names of native methods from being obfuscated.
-keepclasseswithmembernames class * {
    native <methods>;
}
# Native code looks up these callbacks by name and JVM descriptor.
-keep,includedescriptorclasses class io.github.anilbeesetti.nextlib.media3ext.ffdecoder.FfmpegAudioDecoder {
    private java.nio.ByteBuffer growOutputBuffer(androidx.media3.decoder.SimpleDecoderOutputBuffer, int);
}
-keepclassmembers class io.github.anilbeesetti.nextlib.media3ext.ffextractor.FfmpegDemuxer {
    private int readAt(long, byte[]);
    private void onTrack(int, java.lang.String, int, int, int, int, byte[], int, int, int);
    private void onReady(long);
    private void onSample(int, byte[], long, boolean);
}
-keep class androidx.media3.decoder.VideoDecoderOutputBuffer {
    *;
}
