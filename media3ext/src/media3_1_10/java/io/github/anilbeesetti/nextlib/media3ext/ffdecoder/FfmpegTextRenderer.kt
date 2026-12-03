package io.github.anilbeesetti.nextlib.media3ext.ffdecoder

import android.content.Context
import android.os.Looper
import androidx.media3.common.Format
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.BaseRenderer
import androidx.media3.exoplayer.text.TextOutput
import java.io.File

@UnstableApi
internal abstract class VersionedBaseTextRenderer(trackType: Int) : BaseRenderer(trackType) {
    protected val currentStreamEndPositionUs: Long get() = androidx.media3.common.C.TIME_UNSET

    protected abstract fun handlePositionReset(positionUs: Long)

    override fun onPositionReset(positionUs: Long, joining: Boolean, sampleStreamIsResetToKeyFrame: Boolean) {
        handlePositionReset(positionUs)
    }
}

@UnstableApi
class FfmpegTextRenderer private constructor(renderer: NativeRenderer) :
    FfmpegTextRendererBase(renderer) {

    @JvmOverloads
    constructor(context: Context, output: TextOutput, outputLooper: Looper?, fontsDirectory: File? = null) :
        this(NativeRenderer(context.applicationContext, output, outputLooper, fontsDirectory))

    internal constructor(
        context: Context,
        output: TextOutput,
        outputLooper: Looper?,
        createDecoder: (Format) -> SubtitleDecoderSession,
    ) : this(NativeRenderer(context.applicationContext, output, outputLooper, null, createDecoder))

    override fun resetPosition(positionUs: Long, sampleStreamIsResetToKeyFrame: Boolean) {
        doResetPosition(positionUs)
        renderer.resetPosition(positionUs, sampleStreamIsResetToKeyFrame)
    }

    companion object {
        internal const val MSG_SET_VIEWPORT = FfmpegTextRendererBase.MSG_SET_VIEWPORT
    }
}
