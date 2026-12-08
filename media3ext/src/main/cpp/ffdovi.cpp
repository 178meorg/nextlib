#include <jni.h>
#include <cstddef>
#include <cstdint>

extern "C" int32_t lzc_dovi_parse_nalu(const uint8_t *data, size_t len, float *out, size_t out_len);
extern "C" size_t lzc_dovi_output_size();

#define DOVI_METHOD(name) Java_io_github_anilbeesetti_nextlib_media3ext_dovi_DoviRpuParser_##name

extern "C" JNIEXPORT jint JNICALL DOVI_METHOD(nativeOutputSize)(JNIEnv *, jclass) {
    return static_cast<jint>(lzc_dovi_output_size());
}

extern "C" JNIEXPORT jint JNICALL DOVI_METHOD(nativeParse)(
        JNIEnv *env, jclass, jbyteArray data, jint offset, jint length, jfloatArray out) {
    if (data == nullptr || out == nullptr || offset < 0 || length <= 0 ||
        offset + length > env->GetArrayLength(data)) {
        return -1;
    }
    jsize out_len = env->GetArrayLength(out);
    auto *bytes = static_cast<jbyte *>(env->GetPrimitiveArrayCritical(data, nullptr));
    if (bytes == nullptr) return -1;
    auto *floats = static_cast<jfloat *>(env->GetPrimitiveArrayCritical(out, nullptr));
    if (floats == nullptr) {
        env->ReleasePrimitiveArrayCritical(data, bytes, JNI_ABORT);
        return -1;
    }
    int32_t result = lzc_dovi_parse_nalu(reinterpret_cast<const uint8_t *>(bytes) + offset,
                                         static_cast<size_t>(length), floats,
                                         static_cast<size_t>(out_len));
    env->ReleasePrimitiveArrayCritical(out, floats, 0);
    env->ReleasePrimitiveArrayCritical(data, bytes, JNI_ABORT);
    return result;
}
