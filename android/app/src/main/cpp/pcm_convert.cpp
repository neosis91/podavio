// Mélange mono et rééchantillonnage du PCM décodé.
//
// Même arithmétique que l’ancienne boucle Kotlin : un ratio entier
// (44 100 vers 11 025) garde une trame sur N, moyenne entière des
// canaux ; sinon interpolation linéaire. Les empreintes déjà stockées
// restent donc valables. Le code est natif pour ne pas être interprété
// par ART dans un APK debug.

#include <jni.h>

#include "analysis.h"

#include <dirent.h>
#include <sched.h>
#include <sys/resource.h>
#include <unistd.h>

#include <cstdint>
#include <cstdio>
#include <cstring>
#include <vector>

namespace {

struct State {
    int targetRate;
    int sourceRate;
    int channels;
    bool floatPcm;
    int phase;
    double cursor;
    double base;
    std::vector<double> pending;
    int size;
};

struct Sink {
    uint8_t* data;
    int cap;
    int used;
    bool overflow;
};

int16_t read_i16(const uint8_t* p) {
    return (int16_t)(p[0] | (p[1] << 8));
}

double read_f32(const uint8_t* p) {
    uint32_t bits = (uint32_t)p[0] | ((uint32_t)p[1] << 8) |
        ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
    float value;
    std::memcpy(&value, &bits, sizeof(value));
    return (double)value;
}

void emit_i16(Sink* out, int sample) {
    if (sample > 32767) sample = 32767;
    if (sample < -32768) sample = -32768;
    if (out->used + 2 > out->cap) {
        out->overflow = true;
        return;
    }
    out->data[out->used] = (uint8_t)(sample & 0xff);
    out->data[out->used + 1] = (uint8_t)((sample >> 8) & 0xff);
    out->used += 2;
}

void emit_double(Sink* out, double sample) {
    // Même troncature que Double.toInt() : NaN devient 0, l’infini est borné.
    if (sample != sample) sample = 0;
    else if (sample > 32767.0) sample = 32767.0;
    else if (sample < -32768.0) sample = -32768.0;
    emit_i16(out, (int)sample);
}

void ensure(State* state, int needed) {
    if ((int)state->pending.size() >= needed) return;
    size_t cap = state->pending.size() < 16 ? 16 : state->pending.size();
    while ((int)cap < needed) cap *= 2;
    state->pending.resize(cap);
}

void drain(State* state, Sink* out) {
    if (state->sourceRate == state->targetRate) {
        for (int index = 0; index < state->size; index++) {
            emit_double(out, state->pending[index]);
        }
        state->size = 0;
        return;
    }
    double step = (double)state->sourceRate / (double)state->targetRate;
    double end = state->base + state->size;
    while (state->cursor + 1.0 < end) {
        int index = (int)(state->cursor - state->base);
        if (index < 0 || index + 1 >= state->size) break;
        double frac = state->cursor - state->base - index;
        double left = state->pending[index];
        double right = state->pending[index + 1];
        emit_double(out, left * (1.0 - frac) + right * frac);
        state->cursor += step;
    }
    int drop = (int)(state->cursor - state->base);
    if (drop > 0) {
        int removed = drop < state->size ? drop : state->size;
        if (removed < state->size) {
            std::memmove(
                state->pending.data(),
                state->pending.data() + removed,
                (size_t)(state->size - removed) * sizeof(double));
        }
        state->size -= removed;
        state->base += removed;
        if (state->cursor < state->base) state->cursor = state->base;
    }
}

void decimate(State* state, const uint8_t* raw, int frames, int factor, Sink* out) {
    int frameBytes = 2 * state->channels;
    int offset = 0;
    for (int frame = 0; frame < frames; frame++) {
        if (state->phase == 0) {
            int sum = 0;
            int at = offset;
            for (int channel = 0; channel < state->channels; channel++) {
                sum += read_i16(raw + at);
                at += 2;
            }
            emit_i16(out, sum / state->channels);
        }
        offset += frameBytes;
        state->phase += 1;
        if (state->phase == factor) state->phase = 0;
    }
}

void mix_linear(State* state, const uint8_t* raw, int frames, Sink* out) {
    int stepBytes = state->floatPcm ? 4 : 2;
    ensure(state, state->size + frames);
    int offset = 0;
    for (int frame = 0; frame < frames; frame++) {
        double sum = 0;
        int at = offset;
        for (int channel = 0; channel < state->channels; channel++) {
            sum += state->floatPcm ? read_f32(raw + at) : (double)read_i16(raw + at);
            at += stepBytes;
        }
        state->pending[state->size] = sum / (double)state->channels;
        state->size += 1;
        offset += stepBytes * state->channels;
    }
    drain(state, out);
}

State* from(jlong handle) {
    return handle == 0 ? nullptr : reinterpret_cast<State*>(handle);
}

Sink sink_from(JNIEnv* env, jobject output) {
    Sink sink;
    sink.data = output == nullptr
        ? nullptr
        : reinterpret_cast<uint8_t*>(env->GetDirectBufferAddress(output));
    jlong cap = output == nullptr ? 0 : env->GetDirectBufferCapacity(output);
    sink.cap = cap > 0x7fffffff ? 0x7fffffff : (int)cap;
    sink.used = 0;
    sink.overflow = sink.data == nullptr;
    return sink;
}

const uint8_t* input_at(JNIEnv* env, jobject input, jint offset, jint size) {
    if (input == nullptr || offset < 0 || size < 0) return nullptr;
    auto* base = reinterpret_cast<uint8_t*>(env->GetDirectBufferAddress(input));
    if (base == nullptr) return nullptr;
    jlong cap = env->GetDirectBufferCapacity(input);
    if ((jlong)offset + (jlong)size > cap) return nullptr;
    return base + offset;
}

// 0 : cœurs rapides. 1 : tous les cœurs, priorité normale.
// 2 : tous les cœurs, priorité basse.
void apply_decode_cores(int mode) {
    int count = (int)sysconf(_SC_NPROCESSORS_ONLN);
    if (count < 1) count = 1;
    const bool fast = mode == 0;
    const int nice = mode == 0 ? -16 : mode == 1 ? 0 : 10;
    int first = fast && count > 4 ? count - 4 : 0;
    cpu_set_t set;
    CPU_ZERO(&set);
    for (int cpu = first; cpu < count; cpu++) CPU_SET(cpu, &set);
    sched_setaffinity(0, sizeof(set), &set);
    setpriority(PRIO_PROCESS, 0, nice);

    DIR* tasks = opendir("/proc/self/task");
    if (tasks == nullptr) return;
    struct dirent* entry;
    while ((entry = readdir(tasks)) != nullptr) {
        int tid = 0;
        for (const char* cursor = entry->d_name; *cursor != '\0'; cursor++) {
            if (*cursor < '0' || *cursor > '9') {
                tid = 0;
                break;
            }
            tid = tid * 10 + (*cursor - '0');
        }
        if (tid <= 0) continue;
        char path[64];
        std::snprintf(path, sizeof(path), "/proc/self/task/%d/comm", tid);
        FILE* comm = std::fopen(path, "r");
        if (comm == nullptr) continue;
        char name[32] = {};
        bool codec = std::fgets(name, sizeof(name), comm) != nullptr &&
            std::strncmp(name, "MediaCodec", 10) == 0;
        std::fclose(comm);
        if (!codec) continue;
        sched_setaffinity(tid, sizeof(set), &set);
        setpriority(PRIO_PROCESS, tid, nice);
    }
    closedir(tasks);
}

}  // namespace

extern "C" JNIEXPORT void JNICALL
Java_org_podavio_app_PcmNative_pinFastCores(JNIEnv*, jclass) {
    apply_decode_cores(0);
}

extern "C" JNIEXPORT void JNICALL
Java_org_podavio_app_PcmNative_shareCores(JNIEnv*, jclass) {
    apply_decode_cores(1);
}

extern "C" JNIEXPORT void JNICALL
Java_org_podavio_app_PcmNative_relaxCores(JNIEnv*, jclass) {
    apply_decode_cores(2);
}

extern "C" JNIEXPORT jlong JNICALL
Java_org_podavio_app_PcmNative_create(JNIEnv*, jclass, jint targetRate) {
    auto* state = new State();
    state->targetRate = targetRate > 0 ? targetRate : 11025;
    state->sourceRate = state->targetRate;
    state->channels = 1;
    state->floatPcm = false;
    state->phase = 0;
    state->cursor = 0;
    state->base = 0;
    state->size = 0;
    return reinterpret_cast<jlong>(state);
}

extern "C" JNIEXPORT jint JNICALL
Java_org_podavio_app_PcmNative_convert(
    JNIEnv* env,
    jclass,
    jlong handle,
    jobject input,
    jint offset,
    jint size,
    jint sourceRate,
    jint channels,
    jboolean floatPcm,
    jobject output) {
    State* state = from(handle);
    const uint8_t* raw = input_at(env, input, offset, size);
    if (state == nullptr || raw == nullptr) return -1;
    state->sourceRate = sourceRate > 0 ? sourceRate : 1;
    state->channels = channels > 0 ? channels : 1;
    state->floatPcm = floatPcm != JNI_FALSE;
    int frameBytes = (state->floatPcm ? 4 : 2) * state->channels;
    if (frameBytes <= 0 || size < frameBytes) return 0;
    Sink sink = sink_from(env, output);
    int frames = size / frameBytes;
    if (!state->floatPcm && state->sourceRate > state->targetRate &&
        state->sourceRate % state->targetRate == 0) {
        decimate(state, raw, frames, state->sourceRate / state->targetRate, &sink);
    } else {
        mix_linear(state, raw, frames, &sink);
    }
    if (sink.overflow) return -1;
    return sink.used / 2;
}

extern "C" JNIEXPORT jint JNICALL
Java_org_podavio_app_PcmNative_finish(JNIEnv* env, jclass, jlong handle, jobject output) {
    State* state = from(handle);
    if (state == nullptr) return -1;
    Sink sink = sink_from(env, output);
    if (state->sourceRate == state->targetRate) {
        for (int index = 0; index < state->size; index++) {
            emit_double(&sink, state->pending[index]);
        }
        state->size = 0;
    }
    if (sink.overflow) return -1;
    return sink.used / 2;
}

extern "C" JNIEXPORT void JNICALL
Java_org_podavio_app_PcmNative_destroy(JNIEnv*, jclass, jlong handle) {
    delete from(handle);
}

extern "C" JNIEXPORT jlong JNICALL
Java_org_podavio_app_PcmNative_analysisCreate(JNIEnv*, jclass) {
    return reinterpret_cast<jlong>(podavio_analysis_create());
}

extern "C" JNIEXPORT void JNICALL
Java_org_podavio_app_PcmNative_analysisAdd(
    JNIEnv* env,
    jclass,
    jlong handle,
    jbyteArray bytes,
    jint length) {
    if (handle == 0 || bytes == nullptr || length < 2) return;
    int size = env->GetArrayLength(bytes);
    if (length > size) length = size;
    jbyte* raw = env->GetByteArrayElements(bytes, nullptr);
    if (raw == nullptr) return;
    podavio_analysis_add_s16le(reinterpret_cast<PodavioAnalysis*>(handle), raw, length);
    env->ReleaseByteArrayElements(bytes, raw, JNI_ABORT);
}

extern "C" JNIEXPORT jobject JNICALL
Java_org_podavio_app_PcmNative_analysisFinish(JNIEnv* env, jclass, jlong handle) {
    if (handle == 0) return nullptr;
    jclass cls = env->FindClass("org/podavio/app/NativeAnalysis");
    if (cls == nullptr) {
        env->ExceptionClear();
        return nullptr;
    }
    jmethodID ctor = env->GetMethodID(cls, "<init>", "([B[BII)V");
    if (ctor == nullptr) {
        env->ExceptionClear();
        return nullptr;
    }
    PodavioAnalysisBytes out;
    std::memset(&out, 0, sizeof(out));
    podavio_analysis_finish(reinterpret_cast<PodavioAnalysis*>(handle), &out);
    jbyteArray fingerprint = env->NewByteArray(out.fingerprint_bytes > 0 ? out.fingerprint_bytes : 0);
    if (fingerprint != nullptr && out.fingerprint != nullptr && out.fingerprint_bytes > 0) {
        env->SetByteArrayRegion(
            fingerprint,
            0,
            out.fingerprint_bytes,
            reinterpret_cast<const jbyte*>(out.fingerprint));
    }
    jobject logMel = nullptr;
    if (out.log_mel != nullptr && out.log_mel_bytes > 0) {
        jbyteArray bytes = env->NewByteArray(out.log_mel_bytes);
        if (bytes != nullptr) {
            env->SetByteArrayRegion(
                bytes,
                0,
                out.log_mel_bytes,
                reinterpret_cast<const jbyte*>(out.log_mel));
            logMel = bytes;
        }
    }
    jobject result = env->NewObject(
        cls,
        ctor,
        fingerprint,
        logMel,
        out.fingerprint_ms,
        out.log_mel_ms);
    podavio_analysis_bytes_free(&out);
    return result;
}

extern "C" JNIEXPORT void JNICALL
Java_org_podavio_app_PcmNative_analysisDestroy(JNIEnv*, jclass, jlong handle) {
    podavio_analysis_destroy(reinterpret_cast<PodavioAnalysis*>(handle));
}
