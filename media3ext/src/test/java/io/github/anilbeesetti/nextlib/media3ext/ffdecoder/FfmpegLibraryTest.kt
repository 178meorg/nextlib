package io.github.anilbeesetti.nextlib.media3ext.ffdecoder

import androidx.media3.common.MimeTypes
import androidx.media3.common.util.UnstableApi
import org.junit.Assert.assertEquals
import org.junit.Test

@UnstableApi
class FfmpegLibraryTest {
    @Test
    fun subtitleAndVideoCodecsSelectExpectedDecoders() {
        assertEquals("pgssub", FfmpegLibrary.getCodecName(MimeTypes.APPLICATION_PGS))
        assertEquals("dvdsub", FfmpegLibrary.getCodecName(MimeTypes.APPLICATION_VOBSUB))
        assertEquals("dvbsub", FfmpegLibrary.getCodecName(MimeTypes.APPLICATION_DVBSUBS))
        assertEquals("libdav1d", FfmpegLibrary.getCodecName(MimeTypes.VIDEO_AV1))
        assertEquals("mpeg1video", FfmpegLibrary.getCodecName(MimeTypes.VIDEO_MPEG))
        assertEquals("mpeg4", FfmpegLibrary.getCodecName(MimeTypes.VIDEO_MP4V))
        assertEquals("wmv2", FfmpegLibrary.getCodecName("video/x-ms-wmv2"))
        assertEquals("wmv3", FfmpegLibrary.getCodecName("video/x-ms-wmv3"))
        assertEquals("vc1", FfmpegLibrary.getCodecName(MimeTypes.VIDEO_VC1))
        assertEquals("wmav2", FfmpegLibrary.getCodecName("audio/x-ms-wmav2"))
        assertEquals("pcm_dvd", FfmpegLibrary.getCodecName("audio/x-pcm-dvd"))
    }

    @Test
    fun realMediaCodecsRemainMapped() {
        assertEquals("rv10", FfmpegLibrary.getCodecName("video/x-nextlib-rv10"))
        assertEquals("rv20", FfmpegLibrary.getCodecName("video/x-nextlib-rv20"))
        assertEquals("rv30", FfmpegLibrary.getCodecName("video/x-nextlib-rv30"))
        assertEquals("rv40", FfmpegLibrary.getCodecName("video/x-nextlib-rv40"))
        assertEquals("cook", FfmpegLibrary.getCodecName("audio/x-nextlib-cook"))
        assertEquals("sipr", FfmpegLibrary.getCodecName("audio/x-nextlib-sipr"))
        assertEquals("real_144", FfmpegLibrary.getCodecName("audio/x-nextlib-ra144"))
        assertEquals("real_288", FfmpegLibrary.getCodecName("audio/x-nextlib-ra288"))
        assertEquals("atrac3", FfmpegLibrary.getCodecName("audio/x-nextlib-atrac3"))
    }
}
