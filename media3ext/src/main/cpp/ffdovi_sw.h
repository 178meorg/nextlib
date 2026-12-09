#pragma once

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <mutex>
#include <thread>
#include <vector>

extern "C" {
#include <libavutil/dovi_meta.h>
#include <libavutil/frame.h>
}

namespace ffdovi {

constexpr float kPqM1 = 0.1593017578125f;
constexpr float kPqM2 = 78.84375f;
constexpr float kPqC1 = 0.8359375f;
constexpr float kPqC2 = 18.8515625f;
constexpr float kPqC3 = 18.6875f;
constexpr float kSdrTargetNits = 203.0f;
constexpr float kSdrScale = 10000.0f / kSdrTargetNits;

constexpr float kLmsToRgb2020[3][3] = {
    {3.0644188f, -2.1659768f, 0.10155818f},
    {-0.6561211f, 1.7855412f, -0.12943749f},
    {0.01736321f, -0.04725154f, 1.0300425f},
};

constexpr float kRgb2020To709[3][3] = {
    {1.6605f, -0.5876f, -0.0728f},
    {-0.1246f, 1.1329f, -0.0083f},
    {-0.0182f, -0.1006f, 1.1187f},
};

inline float clamp01(float v) { return v < 0.0f ? 0.0f : (v > 1.0f ? 1.0f : v); }

inline uint8_t clampU8(float v) {
    int i = static_cast<int>(v + 0.5f);
    return static_cast<uint8_t>(i < 0 ? 0 : (i > 255 ? 255 : i));
}

inline float pqToLinearExact(float e) {
    float p = std::pow(clamp01(e), 1.0f / kPqM2);
    float num = std::max(p - kPqC1, 0.0f);
    float den = kPqC2 - kPqC3 * p;
    return den > 1e-7f ? std::pow(num / den, 1.0f / kPqM1) : 0.0f;
}

inline float linearToPqExact(float y) {
    float p = std::pow(std::max(y, 0.0f), kPqM1);
    return std::pow((kPqC1 + kPqC2 * p) / (1.0f + kPqC3 * p), kPqM2);
}

inline float linearToSrgbExact(float c) {
    c = clamp01(c);
    return c <= 0.0031308f ? c * 12.92f : 1.055f * std::pow(c, 1.0f / 2.4f) - 0.055f;
}

struct StaticLuts {
    static constexpr int kSize = 4096;
    float pqToLinear[kSize];
    float linearToSrgb[kSize];

    StaticLuts() {
        for (int i = 0; i < kSize; ++i) {
            float x = static_cast<float>(i) / static_cast<float>(kSize - 1);
            pqToLinear[i] = pqToLinearExact(x);
            linearToSrgb[i] = linearToSrgbExact(x);
        }
    }

    static const StaticLuts &get() {
        static StaticLuts instance;
        return instance;
    }

    inline float lookupPqToLinear(float e) const {
        float idx = clamp01(e) * (kSize - 1);
        int i = static_cast<int>(idx);
        return pqToLinear[i];
    }

    inline float lookupLinearToSrgb(float c) const {
        float idx = clamp01(c) * (kSize - 1);
        int i = static_cast<int>(idx);
        return linearToSrgb[i];
    }
};

struct CurveData {
    int numPivots = 2;
    float pivots[AV_DOVI_MAX_PIECES + 1]{};
    int method[AV_DOVI_MAX_PIECES]{};
    int order[AV_DOVI_MAX_PIECES]{};
    float poly[AV_DOVI_MAX_PIECES][3]{};
    float mmrConst[AV_DOVI_MAX_PIECES]{};
    float mmr[AV_DOVI_MAX_PIECES][3][7]{};

    float eval(int c, float y, float u, float v) const {
        float s = (c == 0) ? y : ((c == 1) ? u : v);
        int piece = 0;
        for (int k = 1; k < numPivots - 1; ++k) {
            if (s >= pivots[k]) piece = k;
        }
        float r;
        if (method[piece] == AV_DOVI_MAPPING_POLYNOMIAL) {
            r = poly[piece][0] + poly[piece][1] * s + poly[piece][2] * s * s;
        } else {
            float sx0 = y * u, sx1 = y * v, sx2 = u * v, sx3 = y * u * v;
            const float *c0 = mmr[piece][0];
            r = mmrConst[piece] + c0[0] * y + c0[1] * u + c0[2] * v +
                c0[3] * sx0 + c0[4] * sx1 + c0[5] * sx2 + c0[6] * sx3;
            if (order[piece] >= 2) {
                const float *c1 = mmr[piece][1];
                float y2 = y * y, u2 = u * u, v2 = v * v;
                float sx02 = sx0 * sx0, sx12 = sx1 * sx1, sx22 = sx2 * sx2, sx32 = sx3 * sx3;
                r += c1[0] * y2 + c1[1] * u2 + c1[2] * v2 +
                     c1[3] * sx02 + c1[4] * sx12 + c1[5] * sx22 + c1[6] * sx32;
                if (order[piece] >= 3) {
                    const float *c2 = mmr[piece][2];
                    r += c2[0] * y2 * y + c2[1] * u2 * u + c2[2] * v2 * v +
                         c2[3] * sx02 * sx0 + c2[4] * sx12 * sx1 +
                         c2[5] * sx22 * sx2 + c2[6] * sx32 * sx3;
                }
            }
        }
        return clamp01(r);
    }
};

inline bool isProfile5Frame(const AVFrame *frame, const AVDOVIMetadata **outDovi) {
    if (!frame) return false;
    if (frame->format != AV_PIX_FMT_YUV420P10LE && frame->format != AV_PIX_FMT_YUV420P) {
        return false;
    }
    const AVFrameSideData *sd = av_frame_get_side_data(frame, AV_FRAME_DATA_DOVI_METADATA);
    if (!sd || !sd->data) return false;
    const auto *dovi = reinterpret_cast<const AVDOVIMetadata *>(sd->data);
    const AVDOVIColorMetadata *color = av_dovi_get_color(dovi);
    const AVDOVIDataMapping *mapping = av_dovi_get_mapping(dovi);
    const AVDOVIRpuDataHeader *header = av_dovi_get_header(dovi);
    if (!color || !mapping || !header) return false;
    // Profile 5 uses IPT-PQ-c2 (signal_color_space == 2).
    if (color->signal_color_space != 2) return false;
    *outDovi = dovi;
    return true;
}

inline void convertProfile5ToYuv420p(const AVFrame *src, const AVDOVIMetadata *dovi, AVFrame *dst) {
    const AVDOVIRpuDataHeader *header = av_dovi_get_header(dovi);
    const AVDOVIDataMapping *mapping = av_dovi_get_mapping(dovi);
    const AVDOVIColorMetadata *color = av_dovi_get_color(dovi);

    const bool is10Bit = (src->format == AV_PIX_FMT_YUV420P10LE);
    const float blMax = static_cast<float>((1 << header->bl_bit_depth) - 1);
    const float coefScale = 1.0f / static_cast<float>(1ULL << header->coef_log2_denom);

    CurveData curves[3];
    for (int c = 0; c < 3; ++c) {
        const AVDOVIReshapingCurve &sc = mapping->curves[c];
        CurveData &dc = curves[c];
        dc.numPivots = std::min<int>(sc.num_pivots, AV_DOVI_MAX_PIECES + 1);
        for (int i = 0; i < dc.numPivots; ++i) {
            dc.pivots[i] = static_cast<float>(sc.pivots[i]) / blMax;
        }
        for (int p = 0; p < dc.numPivots - 1; ++p) {
            dc.method[p] = sc.mapping_idc[p];
            if (sc.mapping_idc[p] == AV_DOVI_MAPPING_POLYNOMIAL) {
                dc.order[p] = sc.poly_order[p];
                for (int k = 0; k < 3; ++k) {
                    dc.poly[p][k] = static_cast<float>(sc.poly_coef[p][k]) * coefScale;
                }
            } else {
                dc.order[p] = sc.mmr_order[p];
                dc.mmrConst[p] = static_cast<float>(sc.mmr_constant[p]) * coefScale;
                for (int j = 0; j < std::min<int>(sc.mmr_order[p], 3); ++j) {
                    for (int k = 0; k < 7; ++k) {
                        dc.mmr[p][j][k] = static_cast<float>(sc.mmr_coef[p][j][k]) * coefScale;
                    }
                }
            }
        }
    }

    float ycc2lms[3][3], rgb2lms[3][3], lms2rgb[3][3], yccOff[3];
    for (int i = 0; i < 3; ++i) {
        yccOff[i] = static_cast<float>(av_q2d(color->ycc_to_rgb_offset[i]));
        for (int j = 0; j < 3; ++j) {
            ycc2lms[i][j] = static_cast<float>(av_q2d(color->ycc_to_rgb_matrix[i * 3 + j]));
            rgb2lms[i][j] = static_cast<float>(av_q2d(color->rgb_to_lms_matrix[i * 3 + j]));
        }
    }
    for (int i = 0; i < 3; ++i) {
        for (int j = 0; j < 3; ++j) {
            lms2rgb[i][j] = kLmsToRgb2020[i][0] * rgb2lms[0][j] +
                            kLmsToRgb2020[i][1] * rgb2lms[1][j] +
                            kLmsToRgb2020[i][2] * rgb2lms[2][j];
        }
    }

    // Tone-mapping parameters (BT.2390).
    float lb = clamp01(static_cast<float>(color->source_min_pq) / 4095.0f);
    if (lb > 0.1f) lb = 0.0f;
    float lw = color->source_max_pq > 0 ? static_cast<float>(color->source_max_pq) / 4095.0f : 0.7518f;
    const AVDOVIDmData *l1Ext = av_dovi_find_level(dovi, 1);
    if (l1Ext && l1Ext->l1.max_pq > 0) {
        lw = std::min(lw, static_cast<float>(l1Ext->l1.max_pq) / 4095.0f);
    }
    const float lmax = linearToPqExact(kSdrTargetNits / 10000.0f);
    const bool doToneMap = (lw > lmax && lw > lb);
    const float maxLum = doToneMap ? (lmax - lb) / (lw - lb) : 1.0f;
    const float ks = 1.5f * maxLum - 0.5f;

    // Precompute luma reshaping LUT (1024 entries for 10-bit, 256 for 8-bit).
    const int lutLen = is10Bit ? 1024 : 256;
    const float invMax = 1.0f / static_cast<float>(lutLen - 1);
    float yLut[1024];
    for (int i = 0; i < lutLen; ++i) {
        float y = static_cast<float>(i) * invMax;
        yLut[i] = curves[0].eval(0, y, 0.5f, 0.5f);
    }

    const StaticLuts &luts = StaticLuts::get();
    const int width = src->width;
    const int height = src->height;
    const int uvWidth = (width + 1) / 2;
    const int uvHeight = (height + 1) / 2;

    auto processRows = [&](int uvYStart, int uvYEnd) {
        for (int uy = uvYStart; uy < uvYEnd; ++uy) {
            const int y0 = uy * 2;
            const int y1 = std::min(y0 + 1, height - 1);
            uint8_t *dstY0 = dst->data[0] + y0 * dst->linesize[0];
            uint8_t *dstY1 = dst->data[0] + y1 * dst->linesize[0];
            uint8_t *dstU = dst->data[1] + uy * dst->linesize[1];
            uint8_t *dstV = dst->data[2] + uy * dst->linesize[2];

            for (int ux = 0; ux < uvWidth; ++ux) {
                const int x0 = ux * 2;
                const int x1 = std::min(x0 + 1, width - 1);

                int yc[4];
                float uRaw, vRaw;
                if (is10Bit) {
                    const auto *sy0 = reinterpret_cast<const uint16_t *>(src->data[0] + y0 * src->linesize[0]);
                    const auto *sy1 = reinterpret_cast<const uint16_t *>(src->data[0] + y1 * src->linesize[0]);
                    const auto *su = reinterpret_cast<const uint16_t *>(src->data[1] + uy * src->linesize[1]);
                    const auto *sv = reinterpret_cast<const uint16_t *>(src->data[2] + uy * src->linesize[2]);
                    yc[0] = sy0[x0] & 1023;
                    yc[1] = sy0[x1] & 1023;
                    yc[2] = sy1[x0] & 1023;
                    yc[3] = sy1[x1] & 1023;
                    uRaw = static_cast<float>(su[ux] & 1023) * invMax;
                    vRaw = static_cast<float>(sv[ux] & 1023) * invMax;
                } else {
                    const uint8_t *sy0 = src->data[0] + y0 * src->linesize[0];
                    const uint8_t *sy1 = src->data[0] + y1 * src->linesize[0];
                    const uint8_t *su = src->data[1] + uy * src->linesize[1];
                    const uint8_t *sv = src->data[2] + uy * src->linesize[2];
                    yc[0] = sy0[x0];
                    yc[1] = sy0[x1];
                    yc[2] = sy1[x0];
                    yc[3] = sy1[x1];
                    uRaw = static_cast<float>(su[ux]) * invMax;
                    vRaw = static_cast<float>(sv[ux]) * invMax;
                }

                const float yAvg = 0.25f * static_cast<float>(yc[0] + yc[1] + yc[2] + yc[3]) * invMax;
                const float cb = curves[1].eval(1, yAvg, uRaw, vRaw) - yccOff[1];
                const float cr = curves[2].eval(2, yAvg, uRaw, vRaw) - yccOff[2];

                float rSum = 0.0f, gSum = 0.0f, bSum = 0.0f;
                uint8_t yOut[4];
                for (int k = 0; k < 4; ++k) {
                    const float yi = yLut[yc[k]] - yccOff[0];
                    const float l = luts.lookupPqToLinear(ycc2lms[0][0] * yi + ycc2lms[0][1] * cb + ycc2lms[0][2] * cr);
                    const float m = luts.lookupPqToLinear(ycc2lms[1][0] * yi + ycc2lms[1][1] * cb + ycc2lms[1][2] * cr);
                    const float s = luts.lookupPqToLinear(ycc2lms[2][0] * yi + ycc2lms[2][1] * cb + ycc2lms[2][2] * cr);

                    float r20 = std::max(lms2rgb[0][0] * l + lms2rgb[0][1] * m + lms2rgb[0][2] * s, 0.0f);
                    float g20 = std::max(lms2rgb[1][0] * l + lms2rgb[1][1] * m + lms2rgb[1][2] * s, 0.0f);
                    float b20 = std::max(lms2rgb[2][0] * l + lms2rgb[2][1] * m + lms2rgb[2][2] * s, 0.0f);

                    // Follow jellyfin-ffmpeg vf_tonemapx.c: desaturate > 2x SDR white, then
                    // tone-map by max(r, g, b) so saturated highlights never overexpose.
                    float rHdr = r20 * kSdrScale;
                    float gHdr = g20 * kSdrScale;
                    float bHdr = b20 * kSdrScale;
                    const float luma20 = 0.2627f * rHdr + 0.6780f * gHdr + 0.0593f * bHdr;
                    if (luma20 > 2.0f) {
                        const float overbright = (luma20 - 2.0f) / luma20;
                        rHdr += (luma20 - rHdr) * overbright;
                        gHdr += (luma20 - gHdr) * overbright;
                        bHdr += (luma20 - bHdr) * overbright;
                    }
                    r20 = rHdr / kSdrScale;
                    g20 = gHdr / kSdrScale;
                    b20 = bHdr / kSdrScale;

                    if (doToneMap) {
                        const float peak = std::max(r20, std::max(g20, b20));
                        if (peak > 1e-7f) {
                            const float e = linearToPqExact(peak);
                            const float e1 = clamp01((e - lb) / (lw - lb));
                            float e2 = e1;
                            if (e1 > ks) {
                                const float t = (e1 - ks) / (1.0f - ks);
                                const float t2 = t * t;
                                const float t3 = t2 * t;
                                e2 = (2.0f * t3 - 3.0f * t2 + 1.0f) * ks +
                                     (t3 - 2.0f * t2 + t) * (1.0f - ks) +
                                     (-2.0f * t3 + 3.0f * t2) * maxLum;
                            }
                            const float scale = luts.lookupPqToLinear(e2 * (lw - lb) + lb) / peak;
                            r20 *= scale;
                            g20 *= scale;
                            b20 *= scale;
                        }
                    }

                    r20 *= kSdrScale;
                    g20 *= kSdrScale;
                    b20 *= kSdrScale;

                    float r709 = kRgb2020To709[0][0] * r20 + kRgb2020To709[0][1] * g20 + kRgb2020To709[0][2] * b20;
                    float g709 = kRgb2020To709[1][0] * r20 + kRgb2020To709[1][1] * g20 + kRgb2020To709[1][2] * b20;
                    float b709 = kRgb2020To709[2][0] * r20 + kRgb2020To709[2][1] * g20 + kRgb2020To709[2][2] * b20;

                    const float luma = 0.2126f * r709 + 0.7152f * g709 + 0.0722f * b709;
                    if (luma <= 0.0f) {
                        r709 = g709 = b709 = 0.0f;
                    } else if (luma >= 1.0f) {
                        r709 = g709 = b709 = 1.0f;
                    } else {
                        const float minC = std::min(r709, std::min(g709, b709));
                        if (minC < 0.0f) {
                            const float f = luma / (luma - minC);
                            r709 = luma + (r709 - luma) * f;
                            g709 = luma + (g709 - luma) * f;
                            b709 = luma + (b709 - luma) * f;
                        }
                        const float maxC = std::max(r709, std::max(g709, b709));
                        if (maxC > 1.0f) {
                            const float f = (1.0f - luma) / (maxC - luma);
                            r709 = luma + (r709 - luma) * f;
                            g709 = luma + (g709 - luma) * f;
                            b709 = luma + (b709 - luma) * f;
                        }
                    }

                    const float sr = luts.lookupLinearToSrgb(r709);
                    const float sg = luts.lookupLinearToSrgb(g709);
                    const float sb = luts.lookupLinearToSrgb(b709);
                    rSum += sr;
                    gSum += sg;
                    bSum += sb;
                    yOut[k] = clampU8(16.0f + 219.0f * (0.2126f * sr + 0.7152f * sg + 0.0722f * sb));
                }

                dstY0[x0] = yOut[0];
                dstY0[x1] = yOut[1];
                dstY1[x0] = yOut[2];
                dstY1[x1] = yOut[3];

                const float rAvg = 0.25f * rSum;
                const float gAvg = 0.25f * gSum;
                const float bAvg = 0.25f * bSum;
                dstU[ux] = clampU8(128.0f + 224.0f * (-0.1146f * rAvg - 0.3854f * gAvg + 0.5000f * bAvg));
                dstV[ux] = clampU8(128.0f + 224.0f * (0.5000f * rAvg - 0.4542f * gAvg - 0.0458f * bAvg));
            }
        }
    };

    const unsigned int hwThreads = std::thread::hardware_concurrency();
    const int numThreads = (uvHeight >= 270 && hwThreads > 1)
                               ? static_cast<int>(std::min(hwThreads, 4U))
                               : 1;
    if (numThreads <= 1) {
        processRows(0, uvHeight);
    } else {
        std::vector<std::thread> workers;
        workers.reserve(numThreads - 1);
        const int chunk = (uvHeight + numThreads - 1) / numThreads;
        for (int t = 1; t < numThreads; ++t) {
            const int start = t * chunk;
            const int end = std::min(start + chunk, uvHeight);
            if (start < end) {
                workers.emplace_back(processRows, start, end);
            }
        }
        processRows(0, std::min(chunk, uvHeight));
        for (auto &w : workers) w.join();
    }
}

}  // namespace ffdovi
