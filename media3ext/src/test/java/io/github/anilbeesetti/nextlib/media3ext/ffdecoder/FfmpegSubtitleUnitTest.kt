package io.github.anilbeesetti.nextlib.media3ext.ffdecoder

import android.content.Context
import android.graphics.Bitmap
import androidx.media3.common.C
import androidx.media3.common.Format
import androidx.media3.common.MimeTypes
import androidx.media3.common.text.Cue
import androidx.media3.common.text.CueGroup
import androidx.media3.common.util.Clock
import androidx.media3.common.util.UnstableApi
import androidx.media3.decoder.DecoderInputBuffer
import androidx.media3.exoplayer.FormatHolder
import androidx.media3.exoplayer.RendererConfiguration
import androidx.media3.exoplayer.analytics.PlayerId
import androidx.media3.exoplayer.source.MediaSource
import androidx.media3.exoplayer.source.SampleStream
import androidx.media3.exoplayer.text.TextOutput
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import java.nio.ByteBuffer

@UnstableApi
@RunWith(RobolectricTestRunner::class)
class FfmpegSubtitleUnitTest {
    private val context: Context = RuntimeEnvironment.getApplication()

    private class FakeSession(val format: Format) : SubtitleDecoderSession {
        val decoded = mutableListOf<Triple<ByteArray, Long, Long>>()
        var invalidated = false
        var closed = false

        override fun decode(data: ByteBuffer, timeUs: Long, subsampleOffsetUs: Long): Boolean {
            val bytes = ByteArray(data.remaining())
            data.get(bytes)
            decoded += Triple(bytes, timeUs, subsampleOffsetUs)
            return true
        }

        override fun render(timeUs: Long, width: Int, height: Int): List<Cue>? {
            if (decoded.isEmpty()) return null
            if (timeUs in 1_000_000L until 3_000_000L) {
                val bmp = Bitmap.createBitmap(16, 16, Bitmap.Config.ARGB_8888)
                return listOf(
                    Cue.Builder()
                        .setBitmap(bmp)
                        .setPosition(0.1f)
                        .setPositionAnchor(Cue.ANCHOR_TYPE_START)
                        .setLine(0.8f, Cue.LINE_TYPE_FRACTION)
                        .setLineAnchor(Cue.ANCHOR_TYPE_START)
                        .setSize(0.2f)
                        .setBitmapHeight(0.1f)
                        .build()
                )
            }
            return emptyList()
        }

        override fun invalidateOutput() {
            invalidated = true
        }

        override fun endTimeUs(): Long = 3_000_000L

        override fun close() {
            closed = true
        }
    }

    private class SingleSampleStream(
        private val format: Format,
        private val payload: ByteArray,
        private val timeUs: Long,
    ) : SampleStream {
        private var stage = 0
        override fun isReady() = true
        override fun maybeThrowError() = Unit
        override fun skipData(positionUs: Long) = 0
        override fun readData(holder: FormatHolder, buffer: DecoderInputBuffer, readFlags: Int): Int {
            return when (stage) {
                0 -> {
                    stage = 1
                    holder.format = format
                    C.RESULT_FORMAT_READ
                }
                1 -> {
                    stage = 2
                    buffer.ensureSpaceForWrite(payload.size)
                    buffer.data!!.put(payload)
                    buffer.timeUs = timeUs
                    C.RESULT_BUFFER_READ
                }
                else -> {
                    buffer.addFlag(C.BUFFER_FLAG_END_OF_STREAM)
                    C.RESULT_BUFFER_READ
                }
            }
        }
    }

    @Test
    fun rendererForwardsRawPacketInitDataBitmapCueAndClearEvent() {
        val initHeader = "ScriptType: v4.00+".toByteArray()
        val format = Format.Builder()
            .setSampleMimeType(MimeTypes.TEXT_SSA)
            .setInitializationData(listOf(byteArrayOf(), initHeader))
            .setSubsampleOffsetUs(0L)
            .build()
        val payload = "Dialogue: 0:00:01.00,0:00:03.00,Default,,0,0,0,,Hello".toByteArray()

        val outputs = mutableListOf<CueGroup>()
        var session: FakeSession? = null
        val renderer = FfmpegTextRenderer(
            context,
            object : TextOutput {
                @Deprecated("Deprecated in Java")
                override fun onCues(cues: MutableList<Cue>) = Unit
                override fun onCues(cueGroup: CueGroup) {
                    outputs += cueGroup
                }
            },
            null,
        ) { fmt -> FakeSession(fmt).also { session = it } }

        renderer.init(0, PlayerId("test"), Clock.DEFAULT)
        val stream = SingleSampleStream(format, payload, 1_000_000L)
        renderer.enable(
            RendererConfiguration.DEFAULT,
            arrayOf(format),
            stream,
            0L,
            false,
            false,
            0L,
            0L,
            MediaSource.MediaPeriodId(Any()),
        )

        val deadline = System.currentTimeMillis() + 3000L
        while (outputs.none { it.cues.isNotEmpty() } && System.currentTimeMillis() < deadline) {
            renderer.render(1_500_000L, 0L)
            Thread.sleep(10)
        }

        val activeSession = session
        assertNotNull(activeSession)
        assertArrayEquals(initHeader, activeSession!!.format.initializationData[1])
        assertEquals(1, activeSession.decoded.size)
        assertArrayEquals(payload, activeSession.decoded[0].first)
        assertEquals(1_000_000L, activeSession.decoded[0].second)

        val bitmapGroup = outputs.last { it.cues.isNotEmpty() }
        assertNotNull(bitmapGroup.cues.single().bitmap)
        assertEquals(1_500_000L, bitmapGroup.presentationTimeUs)

        // Render past end time -> clears cue list.
        renderer.render(3_500_000L, 0L)
        assertTrue(outputs.last().cues.isEmpty())

        // Disable -> closes decoder and emits clear event.
        renderer.disable()
        assertTrue(activeSession.closed)
        assertTrue(outputs.last().cues.isEmpty())
    }

    @Test
    fun textFormatsStayOnMedia3WhileSubtitleMimesRemainDistinct() {
        assertFalse(usesNativeSubtitles(MimeTypes.TEXT_VTT))
        assertFalse(usesNativeSubtitles(MimeTypes.APPLICATION_SUBRIP))
        assertFalse(usesNativeSubtitles(MimeTypes.APPLICATION_TTML))
    }
}
