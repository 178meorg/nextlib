package io.github.anilbeesetti.nextlib.media3ext.dovi

import androidx.media3.common.util.UnstableApi
import io.github.anilbeesetti.nextlib.media3ext.ffdecoder.FfmpegLibrary

/**
 * Parses Dolby Vision RPU NAL units (HEVC type 62, UNSPEC62) through libdovi.
 *
 * The output is a flat float array described by the constants below. Values are already
 * normalized: pivots to `[0, 1]` of the base-layer code range, PQ levels to `[0, 1]`, and
 * reshaping coefficients to real numbers.
 */
@UnstableApi
object DoviRpuParser {
  const val LAYOUT_VERSION = 1
  const val MAX_PIVOTS = 9
  const val MAX_PIECES = MAX_PIVOTS - 1
  const val MMR_COEFFS = 7
  const val PIECE_STRIDE = 3 + 3 * MMR_COEFFS
  const val COMPONENT_STRIDE = 1 + MAX_PIVOTS + MAX_PIECES * PIECE_STRIDE
  const val HEADER_SIZE = 32
  const val OUTPUT_SIZE = HEADER_SIZE + 3 * COMPONENT_STRIDE

  const val INDEX_VERSION = 0
  const val INDEX_FLAGS = 1
  const val INDEX_PROFILE = 2
  const val INDEX_FULL_RANGE = 3
  /** Row-major 3x3 YCbCr to nonlinear LMS matrix. */
  const val INDEX_YCC_TO_RGB = 4
  const val INDEX_YCC_OFFSET = 13
  /** Row-major 3x3 linear RGB (BT.2020) to LMS matrix. */
  const val INDEX_RGB_TO_LMS = 16
  const val INDEX_SOURCE_MIN_PQ = 25
  const val INDEX_SOURCE_MAX_PQ = 26
  const val INDEX_L1_MIN_PQ = 27
  const val INDEX_L1_MAX_PQ = 28
  const val INDEX_L1_AVG_PQ = 29

  /** Within a component block: pivot count, pivots, then pieces. */
  const val COMPONENT_PIVOT_COUNT = 0
  const val COMPONENT_PIVOTS = 1
  const val COMPONENT_PIECES = 1 + MAX_PIVOTS

  /** Within a piece block: method (0 polynomial, 1 MMR), order, MMR constant, coefficients. */
  const val PIECE_METHOD = 0
  const val PIECE_ORDER = 1
  const val PIECE_CONSTANT = 2
  const val PIECE_COEFFS = 3

  const val FLAG_MAPPING = 1
  const val FLAG_COLOR = 2
  const val FLAG_L1 = 4

  const val RESULT_OK = 0
  const val RESULT_INVALID_ARGUMENT = -1
  const val RESULT_PARSE_ERROR = -2
  const val RESULT_UNSUPPORTED = -3
  const val RESULT_INTERNAL_ERROR = -4
  const val RESULT_UNAVAILABLE = -100

  /** Whether the native parser is loaded and matches this layout. */
  val isAvailable: Boolean by lazy {
    FfmpegLibrary.isAvailable() && runCatching { nativeOutputSize() == OUTPUT_SIZE }.getOrDefault(false)
  }

  /**
   * Parses a NAL unit starting at its two-byte header (`0x7C 0x01`), without start code. Emulation
   * prevention bytes may still be present.
   *
   * @return [RESULT_OK] on success, otherwise a negative error code; [out] is undefined on error.
   */
  fun parse(data: ByteArray, offset: Int, length: Int, out: FloatArray): Int {
    require(out.size >= OUTPUT_SIZE) { "out must hold $OUTPUT_SIZE floats" }
    if (!isAvailable) return RESULT_UNAVAILABLE
    return nativeParse(data, offset, length, out)
  }

  @JvmStatic private external fun nativeOutputSize(): Int

  @JvmStatic
  private external fun nativeParse(data: ByteArray, offset: Int, length: Int, out: FloatArray): Int
}
