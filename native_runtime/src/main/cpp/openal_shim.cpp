#define AL_DISABLE_NOEXCEPT 1
#define AL_ALEXT_PROTOTYPES 1

#include "AL/al.h"
#include "AL/alc.h"
#include "AL/alext.h"
#include "AL/efx.h"

#include <hilog/log.h>
#include <ohaudio/native_audiorenderer.h>
#include <ohaudio/native_audiostreambuilder.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <deque>
#include <dlfcn.h>
#include <limits>
#include <mutex>
#include <string>
#include <unordered_map>
#include <vector>

#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0x3200
#define LOG_TAG "HHMCLOpenAL"

#define HHMCL_OPENAL_EXPORT extern "C" __attribute__((visibility("default")))

/*
 * Phase 2.2C-2 OpenAL 1.1 / ALC 1.1 compatibility shim.
 *
 * It owns safe handle tables, returns valid OpenAL strings/enums and lets
 * LWJGL 3.4.3 create its AL/ALC capabilities. Phase 2.3 adds an OHAudio
 * 48 kHz stereo S16LE software mixer for real SoundEngine output.
 *
 * OpenAL Soft's official headers (Unlicense/public domain) are used for the
 * constants and prototypes. Every exported function deliberately uses the
 * explicit default-visibility attribute requested by the project.
 */

namespace {

constexpr const char *kDeviceName = "HHMCL HarmonyOS Audio";
constexpr char kDeviceNameList[] = "HHMCL HarmonyOS Audio\0";
constexpr const char *kCaptureDeviceName = "HHMCL HarmonyOS Capture";
constexpr char kCaptureDeviceNameList[] = "HHMCL HarmonyOS Capture\0";
constexpr const char *kAlVendor = "HHMCL";
constexpr const char *kAlVersion = "1.1";
constexpr const char *kAlRenderer = "HHMCL HarmonyOS Audio (OpenAL 1.1 shim)";
// Both spellings of the float32 extension are advertised: the original
// OpenAL name is AL_EXT_float32, while LWJGL's generated capability field
// checks the canonical uppercase token.
constexpr const char *kAlExtensions =
    "AL_EXT_FLOAT32 AL_EXT_float32 AL_EXT_SOURCE_RADIUS "
    "AL_EXT_source_distance_model AL_EXT_LINEAR_DISTANCE AL_EXT_EXPONENT_DISTANCE "
    "AL_SOFT_source_spatialize AL_SOFT_direct_channels AL_SOFT_loop_points "
    "AL_EXT_STATIC_BUFFER AL_SOFT_deferred_updates";
constexpr const char *kAlcExtensions =
    "ALC_EXT_EFX ALC_EXT_CAPTURE ALC_SOFT_HRTF ALC_SOFT_reopen_device";

std::mutex gOpenAlMutex;
std::mutex gAudioLifecycleMutex;
thread_local ALenum gAlError = AL_NO_ERROR;
thread_local ALCenum gAlcError = ALC_NO_ERROR;

void SetAlError(ALenum error) {
    if (gAlError == AL_NO_ERROR) {
        gAlError = error;
    }
}

void SetAlcError(ALCenum error) {
    if (gAlcError == ALC_NO_ERROR) {
        gAlcError = error;
    }
}

bool TokenListContains(const char *list, const char *token) {
    if (list == nullptr || token == nullptr) {
        return false;
    }
    const size_t tokenLength = std::strlen(token);
    if (tokenLength == 0) {
        return false;
    }
    const char *cursor = list;
    while (*cursor != '\0') {
        while (*cursor == ' ' || *cursor == '\t' || *cursor == '\n' || *cursor == '\r') {
            ++cursor;
        }
        const char *start = cursor;
        while (*cursor != '\0' && *cursor != ' ' && *cursor != '\t' &&
               *cursor != '\n' && *cursor != '\r') {
            ++cursor;
        }
        if (static_cast<size_t>(cursor - start) == tokenLength &&
            std::strncmp(start, token, tokenLength) == 0) {
            return true;
        }
    }
    return false;
}

// Function discovery uses a handle to this exact shared object. This keeps
// alGetProcAddress/alcGetProcAddress complete for every exported function,
// including the *Direct core variants required by LWJGL 3.4.3.
void *SelfLibraryHandle() {
    static std::once_flag once;
    static void *handle = nullptr;
    std::call_once(once, []() {
        Dl_info info{};
        if (dladdr(reinterpret_cast<const void *>(&alGetError), &info) != 0 &&
            info.dli_fname != nullptr) {
            handle = dlopen(info.dli_fname, RTLD_LAZY | RTLD_LOCAL);
        }
        if (handle == nullptr) {
            handle = dlopen(nullptr, RTLD_LAZY);
        }
    });
    return handle;
}

void *LookupOpenAlFunction(const char *name) {
    if (name == nullptr || name[0] == '\0') {
        return nullptr;
    }
    void *handle = SelfLibraryHandle();
    void *address = handle != nullptr ? dlsym(handle, name) : nullptr;
    if (address == nullptr) {
        // Secondary path for builds that imported the library with RTLD_GLOBAL
        // but could not reopen the backing file by its own path.
        address = dlsym(RTLD_DEFAULT, name);
    }
    return address;
}

struct BufferState {
    ALenum format = AL_NONE;
    ALsizei size = 0;
    ALsizei frequency = 0;
    ALint bits = 16;
    ALint channels = 1;
    ALint loopStart = 0;
    ALint loopEnd = 0;
    std::vector<int16_t> pcm;
};

struct SourceState {
    ALint state = AL_INITIAL;
    ALuint staticBuffer = 0;
    std::deque<ALuint> queue;
    ALint processed = 0;
    ALboolean looping = AL_FALSE;
    ALboolean relative = AL_FALSE;
    ALfloat gain = 1.0f;
    ALfloat pitch = 1.0f;
    ALfloat minGain = 0.0f;
    ALfloat maxGain = 1.0f;
    ALfloat referenceDistance = 1.0f;
    ALfloat rolloffFactor = 1.0f;
    ALfloat maxDistance = std::numeric_limits<ALfloat>::max();
    ALint distanceModel = 0;
    ALfloat coneInnerAngle = 360.0f;
    ALfloat coneOuterAngle = 360.0f;
    ALfloat coneOuterGain = 0.0f;
    ALfloat radius = 0.0f;
    ALfloat position[3] = {0.0f, 0.0f, 0.0f};
    ALfloat velocity[3] = {0.0f, 0.0f, 0.0f};
    ALfloat direction[3] = {0.0f, 0.0f, -1.0f};
    ALfloat secOffset = 0.0f;
    ALfloat sampleOffset = 0.0f;
    ALint byteOffset = 0;
    double cursorFrames = 0.0;
};

struct AuxiliarySlotState {
    ALint effect = 0;
    ALfloat gain = 1.0f;
    ALint auxiliarySendAuto = 0;
};

struct EffectState {
    ALint type = 0;
};

struct FilterState {
    ALint type = 0;
};

struct DeviceState {
    bool capture = false;
    ALuint frequency = 48000;
    ALuint refresh = 60;
    ALint sync = 0;
    ALint monoSources = 255;
    ALint stereoSources = 64;
    ALuint captureFrequency = 0;
    ALenum captureFormat = 0;
    ALint captureBufferSize = 0;
    bool captureRunning = false;
    OH_AudioRenderer *audioRenderer = nullptr;
    OH_AudioStreamBuilder *audioBuilder = nullptr;
    bool audioStarted = false;
};

struct ContextState {
    ALCdevice *device = nullptr;
};

std::unordered_map<ALuint, BufferState> gBuffers;
std::unordered_map<ALuint, SourceState> gSources;
std::unordered_map<ALuint, AuxiliarySlotState> gAuxiliarySlots;
std::unordered_map<ALuint, EffectState> gEffects;
std::unordered_map<ALuint, FilterState> gFilters;
ALuint gNextBuffer = 1;
ALuint gNextSource = 1;
ALuint gNextAuxiliarySlot = 1;
ALuint gNextEffect = 1;
ALuint gNextFilter = 1;

std::unordered_map<ALCdevice *, DeviceState> gDevices;
std::unordered_map<ALCcontext *, ContextState> gContexts;
std::atomic<ALCcontext *> gCurrentContext{nullptr};
uintptr_t gNextDeviceHandle = 0x10000000u;
uintptr_t gNextContextHandle = 0x20000000u;

std::unordered_map<ALenum, ALboolean> gEnabled;
ALint gDistanceModel = AL_INVERSE_DISTANCE_CLAMPED;
ALfloat gDopplerFactor = 1.0f;
ALfloat gDopplerVelocity = 1.0f;
ALfloat gSpeedOfSound = 343.3f;
ALfloat gListenerGain = 1.0f;
ALfloat gListenerPosition[3] = {0.0f, 0.0f, 0.0f};
ALfloat gListenerVelocity[3] = {0.0f, 0.0f, 0.0f};
ALfloat gListenerOrientation[6] = {0.0f, 0.0f, -1.0f, 0.0f, 1.0f, 0.0f};

template <typename State>
ALuint AllocateId(ALuint &nextId, std::unordered_map<ALuint, State> &table) {
    for (;;) {
        ALuint candidate = nextId++;
        if (candidate == 0) {
            continue;
        }
        if (table.find(candidate) == table.end()) {
            return candidate;
        }
    }
}

template <typename State>
void GenerateIds(ALsizei n, ALuint *names, ALuint &nextId,
                 std::unordered_map<ALuint, State> &table) {
    for (ALsizei i = 0; i < n; ++i) {
        const ALuint id = AllocateId(nextId, table);
        table.emplace(id, State{});
        names[i] = id;
    }
}

template <typename State>
bool ValidateIds(ALsizei n, const ALuint *names,
                 const std::unordered_map<ALuint, State> &table) {
    for (ALsizei i = 0; i < n; ++i) {
        if (names[i] == 0 || table.find(names[i]) == table.end()) {
            return false;
        }
    }
    return true;
}

template <typename State>
void EraseIds(ALsizei n, const ALuint *names, std::unordered_map<ALuint, State> &table) {
    for (ALsizei i = 0; i < n; ++i) {
        const auto it = table.find(names[i]);
        if (it != table.end()) {
            table.erase(it);
        }
    }
}

void GetFormatInfo(ALenum format, ALint &bits, ALint &channels) {
    switch (format) {
        case AL_FORMAT_MONO8:
            bits = 8;
            channels = 1;
            break;
        case AL_FORMAT_MONO16:
            bits = 16;
            channels = 1;
            break;
        case AL_FORMAT_STEREO8:
            bits = 8;
            channels = 2;
            break;
        case AL_FORMAT_STEREO16:
            bits = 16;
            channels = 2;
            break;
        case AL_FORMAT_MONO_FLOAT32:
            bits = 32;
            channels = 1;
            break;
        case AL_FORMAT_STEREO_FLOAT32:
            bits = 32;
            channels = 2;
            break;
        default:
            bits = 16;
            channels = 1;
            break;
    }
}

void ApplyListenerFloat(ALenum param, ALfloat value) {
    if (param == AL_GAIN) {
        gListenerGain = value;
    }
}

void ApplyListenerVector(ALenum param, const ALfloat *values) {
    if (param == AL_POSITION) {
        for (int i = 0; i < 3; ++i) {
            gListenerPosition[i] = values[i];
        }
    } else if (param == AL_VELOCITY) {
        for (int i = 0; i < 3; ++i) {
            gListenerVelocity[i] = values[i];
        }
    } else if (param == AL_ORIENTATION) {
        for (int i = 0; i < 6; ++i) {
            gListenerOrientation[i] = values[i];
        }
    } else if (param == AL_GAIN) {
        gListenerGain = values[0];
    }
}

ALfloat GetListenerFloat(ALenum param) {
    return param == AL_GAIN ? gListenerGain : 0.0f;
}

void GetListenerVector(ALenum param, ALfloat *values) {
    if (param == AL_POSITION) {
        for (int i = 0; i < 3; ++i) {
            values[i] = gListenerPosition[i];
        }
    } else if (param == AL_VELOCITY) {
        for (int i = 0; i < 3; ++i) {
            values[i] = gListenerVelocity[i];
        }
    } else if (param == AL_ORIENTATION) {
        for (int i = 0; i < 6; ++i) {
            values[i] = gListenerOrientation[i];
        }
    } else {
        values[0] = GetListenerFloat(param);
    }
}

bool IsSourceVectorParameter(ALenum param) {
    return param == AL_POSITION || param == AL_VELOCITY || param == AL_DIRECTION;
}

void ApplySourceFloat(SourceState &source, ALenum param, ALfloat value) {
    switch (param) {
        case AL_GAIN:
            source.gain = value;
            break;
        case AL_PITCH:
            source.pitch = value;
            break;
        case AL_MIN_GAIN:
            source.minGain = value;
            break;
        case AL_MAX_GAIN:
            source.maxGain = value;
            break;
        case AL_CONE_INNER_ANGLE:
            source.coneInnerAngle = value;
            break;
        case AL_CONE_OUTER_ANGLE:
            source.coneOuterAngle = value;
            break;
        case AL_CONE_OUTER_GAIN:
            source.coneOuterGain = value;
            break;
        case AL_REFERENCE_DISTANCE:
            source.referenceDistance = value;
            break;
        case AL_ROLLOFF_FACTOR:
            source.rolloffFactor = value;
            break;
        case AL_MAX_DISTANCE:
            source.maxDistance = value;
            break;
        case AL_SOURCE_RADIUS:
            source.radius = value;
            break;
        case AL_SEC_OFFSET:
            source.secOffset = value;
            break;
        case AL_SAMPLE_OFFSET:
            source.sampleOffset = value;
            break;
        case AL_BYTE_OFFSET:
            source.byteOffset = static_cast<ALint>(value);
            break;
        default:
            break;
    }
}

ALfloat GetSourceFloat(const SourceState &source, ALenum param) {
    switch (param) {
        case AL_GAIN:
            return source.gain;
        case AL_PITCH:
            return source.pitch;
        case AL_MIN_GAIN:
            return source.minGain;
        case AL_MAX_GAIN:
            return source.maxGain;
        case AL_CONE_INNER_ANGLE:
            return source.coneInnerAngle;
        case AL_CONE_OUTER_ANGLE:
            return source.coneOuterAngle;
        case AL_CONE_OUTER_GAIN:
            return source.coneOuterGain;
        case AL_REFERENCE_DISTANCE:
            return source.referenceDistance;
        case AL_ROLLOFF_FACTOR:
            return source.rolloffFactor;
        case AL_MAX_DISTANCE:
            return source.maxDistance;
        case AL_SOURCE_RADIUS:
            return source.radius;
        case AL_POSITION:
            return source.position[0];
        case AL_VELOCITY:
            return source.velocity[0];
        case AL_DIRECTION:
            return source.direction[0];
        case AL_SEC_OFFSET:
            return source.secOffset;
        case AL_SAMPLE_OFFSET:
            return source.sampleOffset;
        case AL_BYTE_OFFSET:
            return static_cast<ALfloat>(source.byteOffset);
        default:
            return 0.0f;
    }
}

void ApplySourceFloatVector(SourceState &source, ALenum param, const ALfloat *values) {
    if (values == nullptr) {
        return;
    }
    if (param == AL_POSITION) {
        for (int i = 0; i < 3; ++i) {
            source.position[i] = values[i];
        }
    } else if (param == AL_VELOCITY) {
        for (int i = 0; i < 3; ++i) {
            source.velocity[i] = values[i];
        }
    } else if (param == AL_DIRECTION) {
        for (int i = 0; i < 3; ++i) {
            source.direction[i] = values[i];
        }
    } else {
        ApplySourceFloat(source, param, values[0]);
    }
}

void GetSourceFloatVector(const SourceState &source, ALenum param, ALfloat *values) {
    if (values == nullptr) {
        return;
    }
    if (param == AL_POSITION) {
        for (int i = 0; i < 3; ++i) {
            values[i] = source.position[i];
        }
    } else if (param == AL_VELOCITY) {
        for (int i = 0; i < 3; ++i) {
            values[i] = source.velocity[i];
        }
    } else if (param == AL_DIRECTION) {
        for (int i = 0; i < 3; ++i) {
            values[i] = source.direction[i];
        }
    } else {
        values[0] = GetSourceFloat(source, param);
    }
}

void ApplySourceInt(SourceState &source, ALenum param, ALint value) {
    switch (param) {
        case AL_LOOPING:
            source.looping = value != 0 ? AL_TRUE : AL_FALSE;
            break;
        case AL_SOURCE_RELATIVE:
            source.relative = value != 0 ? AL_TRUE : AL_FALSE;
            break;
        case AL_DISTANCE_MODEL:
            source.distanceModel = value;
            break;
        case AL_SAMPLE_OFFSET:
            source.sampleOffset = static_cast<ALfloat>(value);
            break;
        case AL_BYTE_OFFSET:
            source.byteOffset = value;
            break;
        default:
            break;
    }
}

ALint GetSourceInt(const SourceState &source, ALenum param) {
    switch (param) {
        case AL_SOURCE_STATE:
            return source.state;
        case AL_BUFFERS_QUEUED:
            return static_cast<ALint>(source.queue.size());
        case AL_BUFFERS_PROCESSED:
            return source.processed;
        case AL_LOOPING:
            return source.looping != 0 ? 1 : 0;
        case AL_SOURCE_RELATIVE:
            return source.relative != 0 ? 1 : 0;
        case AL_DISTANCE_MODEL:
            return source.distanceModel;
        case AL_BUFFER:
            return static_cast<ALint>(source.staticBuffer);
        case AL_SOURCE_TYPE:
            if (!source.queue.empty()) {
                return AL_STREAMING;
            }
            return source.staticBuffer != 0 ? AL_STATIC : AL_UNDETERMINED;
        case AL_SAMPLE_OFFSET:
            return static_cast<ALint>(source.sampleOffset);
        case AL_BYTE_OFFSET:
            return source.byteOffset;
        case AL_SEC_OFFSET:
            return static_cast<ALint>(source.secOffset);
        default:
            return 0;
    }
}

ALint GetGlobalInt(ALenum param) {
    if (param == AL_DISTANCE_MODEL) {
        return gDistanceModel;
    }
    return static_cast<ALint>(GetSourceFloat(SourceState{}, param));
}

ALfloat GetGlobalFloat(ALenum param) {
    switch (param) {
        case AL_DOPPLER_FACTOR:
            return gDopplerFactor;
        case AL_DOPPLER_VELOCITY:
            return gDopplerVelocity;
        case AL_SPEED_OF_SOUND:
            return gSpeedOfSound;
        case AL_DISTANCE_MODEL:
            return static_cast<ALfloat>(gDistanceModel);
        default:
            return 0.0f;
    }
}

ALint BufferIntParam(const BufferState &buffer, ALenum param) {
    switch (param) {
        case AL_SIZE:
            return buffer.size;
        case AL_BITS:
            return buffer.bits;
        case AL_CHANNELS:
            return buffer.channels;
        case AL_FREQUENCY:
            return buffer.frequency;
        default:
            return 0;
    }
}

struct EnumNameValue {
    const char *name;
    int value;
};

const EnumNameValue kAlEnumNames[] = {
    {"AL_FALSE", AL_FALSE},
    {"AL_TRUE", AL_TRUE},
    {"AL_NO_ERROR", AL_NO_ERROR},
    {"AL_INVALID_NAME", AL_INVALID_NAME},
    {"AL_INVALID_ENUM", AL_INVALID_ENUM},
    {"AL_INVALID_VALUE", AL_INVALID_VALUE},
    {"AL_INVALID_OPERATION", AL_INVALID_OPERATION},
    {"AL_SOURCE_RELATIVE", AL_SOURCE_RELATIVE},
    {"AL_CONE_INNER_ANGLE", AL_CONE_INNER_ANGLE},
    {"AL_CONE_OUTER_ANGLE", AL_CONE_OUTER_ANGLE},
    {"AL_PITCH", AL_PITCH},
    {"AL_POSITION", AL_POSITION},
    {"AL_DIRECTION", AL_DIRECTION},
    {"AL_VELOCITY", AL_VELOCITY},
    {"AL_ORIENTATION", AL_ORIENTATION},
    {"AL_LOOPING", AL_LOOPING},
    {"AL_BUFFER", AL_BUFFER},
    {"AL_GAIN", AL_GAIN},
    {"AL_MIN_GAIN", AL_MIN_GAIN},
    {"AL_MAX_GAIN", AL_MAX_GAIN},
    {"AL_MAX_DISTANCE", AL_MAX_DISTANCE},
    {"AL_CONE_OUTER_GAIN", AL_CONE_OUTER_GAIN},
    {"AL_SOURCE_STATE", AL_SOURCE_STATE},
    {"AL_INITIAL", AL_INITIAL},
    {"AL_PLAYING", AL_PLAYING},
    {"AL_PAUSED", AL_PAUSED},
    {"AL_STOPPED", AL_STOPPED},
    {"AL_BUFFERS_QUEUED", AL_BUFFERS_QUEUED},
    {"AL_BUFFERS_PROCESSED", AL_BUFFERS_PROCESSED},
    {"AL_REFERENCE_DISTANCE", AL_REFERENCE_DISTANCE},
    {"AL_ROLLOFF_FACTOR", AL_ROLLOFF_FACTOR},
    {"AL_SOURCE_TYPE", AL_SOURCE_TYPE},
    {"AL_STATIC", AL_STATIC},
    {"AL_STREAMING", AL_STREAMING},
    {"AL_UNDETERMINED", AL_UNDETERMINED},
    {"AL_SEC_OFFSET", AL_SEC_OFFSET},
    {"AL_SAMPLE_OFFSET", AL_SAMPLE_OFFSET},
    {"AL_BYTE_OFFSET", AL_BYTE_OFFSET},
    {"AL_FORMAT_MONO8", AL_FORMAT_MONO8},
    {"AL_FORMAT_MONO16", AL_FORMAT_MONO16},
    {"AL_FORMAT_STEREO8", AL_FORMAT_STEREO8},
    {"AL_FORMAT_STEREO16", AL_FORMAT_STEREO16},
    {"AL_FREQUENCY", AL_FREQUENCY},
    {"AL_BITS", AL_BITS},
    {"AL_CHANNELS", AL_CHANNELS},
    {"AL_SIZE", AL_SIZE},
    {"AL_DOPPLER_FACTOR", AL_DOPPLER_FACTOR},
    {"AL_DOPPLER_VELOCITY", AL_DOPPLER_VELOCITY},
    {"AL_SPEED_OF_SOUND", AL_SPEED_OF_SOUND},
    {"AL_DISTANCE_MODEL", AL_DISTANCE_MODEL},
    {"AL_INVERSE_DISTANCE", AL_INVERSE_DISTANCE},
    {"AL_INVERSE_DISTANCE_CLAMPED", AL_INVERSE_DISTANCE_CLAMPED},
    {"AL_LINEAR_DISTANCE", AL_LINEAR_DISTANCE},
    {"AL_LINEAR_DISTANCE_CLAMPED", AL_LINEAR_DISTANCE_CLAMPED},
    {"AL_EXPONENT_DISTANCE", AL_EXPONENT_DISTANCE},
    {"AL_EXPONENT_DISTANCE_CLAMPED", AL_EXPONENT_DISTANCE_CLAMPED},
    {"AL_VENDOR", AL_VENDOR},
    {"AL_VERSION", AL_VERSION},
    {"AL_RENDERER", AL_RENDERER},
    {"AL_EXTENSIONS", AL_EXTENSIONS},
    {"AL_NONE", AL_NONE},
    {"AL_SOURCE_RADIUS", AL_SOURCE_RADIUS},
    {"AL_LOOP_POINTS_SOFT", AL_LOOP_POINTS_SOFT},
    {"AL_DIRECT_CHANNELS_SOFT", AL_DIRECT_CHANNELS_SOFT},
    {"AL_FORMAT_MONO_FLOAT32", AL_FORMAT_MONO_FLOAT32},
    {"AL_FORMAT_STEREO_FLOAT32", AL_FORMAT_STEREO_FLOAT32}
};

const EnumNameValue kAlcEnumNames[] = {
    {"ALC_FALSE", ALC_FALSE},
    {"ALC_TRUE", ALC_TRUE},
    {"ALC_NO_ERROR", ALC_NO_ERROR},
    {"ALC_INVALID_DEVICE", ALC_INVALID_DEVICE},
    {"ALC_INVALID_CONTEXT", ALC_INVALID_CONTEXT},
    {"ALC_INVALID_ENUM", ALC_INVALID_ENUM},
    {"ALC_INVALID_VALUE", ALC_INVALID_VALUE},
    {"ALC_MAJOR_VERSION", ALC_MAJOR_VERSION},
    {"ALC_MINOR_VERSION", ALC_MINOR_VERSION},
    {"ALC_ATTRIBUTES_SIZE", ALC_ATTRIBUTES_SIZE},
    {"ALC_ALL_ATTRIBUTES", ALC_ALL_ATTRIBUTES},
    {"ALC_DEFAULT_DEVICE_SPECIFIER", ALC_DEFAULT_DEVICE_SPECIFIER},
    {"ALC_DEVICE_SPECIFIER", ALC_DEVICE_SPECIFIER},
    {"ALC_EXTENSIONS", ALC_EXTENSIONS},
    {"ALC_FREQUENCY", ALC_FREQUENCY},
    {"ALC_REFRESH", ALC_REFRESH},
    {"ALC_SYNC", ALC_SYNC},
    {"ALC_MONO_SOURCES", ALC_MONO_SOURCES},
    {"ALC_STEREO_SOURCES", ALC_STEREO_SOURCES},
    {"ALC_CAPTURE_DEVICE_SPECIFIER", ALC_CAPTURE_DEVICE_SPECIFIER},
    {"ALC_CAPTURE_DEFAULT_DEVICE_SPECIFIER", ALC_CAPTURE_DEFAULT_DEVICE_SPECIFIER},
    {"ALC_CAPTURE_SAMPLES", ALC_CAPTURE_SAMPLES},
    {"ALC_HRTF_DISABLED_SOFT", ALC_HRTF_DISABLED_SOFT},
    {"ALC_HRTF_STATUS_SOFT", ALC_HRTF_STATUS_SOFT},
    {"ALC_NUM_HRTF_SPECIFIERS_SOFT", ALC_NUM_HRTF_SPECIFIERS_SOFT},
    {"ALC_HRTF_SPECIFIER_SOFT", ALC_HRTF_SPECIFIER_SOFT},
    {"ALC_HRTF_ID_SOFT", ALC_HRTF_ID_SOFT},
    {"ALC_CONNECTED", ALC_CONNECTED}
};

template <size_t N>
int FindEnumName(const EnumNameValue (&table)[N], const char *name) {
    if (name == nullptr) {
        return 0;
    }
    for (size_t i = 0; i < N; ++i) {
        if (std::strcmp(table[i].name, name) == 0) {
            return table[i].value;
        }
    }
    return 0;
}

ALCdevice *AllocateDeviceHandle() {
    ALCdevice *handle = reinterpret_cast<ALCdevice *>(gNextDeviceHandle);
    gNextDeviceHandle += 0x10u;
    return handle;
}

ALCcontext *AllocateContextHandle() {
    ALCcontext *handle = reinterpret_cast<ALCcontext *>(gNextContextHandle);
    gNextContextHandle += 0x10u;
    return handle;
}

void EraseDeviceLocked(ALCdevice *device) {
    const ALCcontext *current = gCurrentContext.load();
    for (auto it = gContexts.begin(); it != gContexts.end();) {
        if (it->second.device == device) {
            if (current == it->first) {
                gCurrentContext.store(nullptr);
            }
            it = gContexts.erase(it);
        } else {
            ++it;
        }
    }
    gDevices.erase(device);
}

constexpr int kAudioOutputSampleRate = 48000;

bool DecodePcmToInt16(ALenum format, const ALvoid *data, ALsizei size,
                      std::vector<int16_t> &out) {
    int channels = 0;
    int bytesPerSample = 0;
    switch (format) {
        case AL_FORMAT_MONO8:
            channels = 1;
            bytesPerSample = 1;
            break;
        case AL_FORMAT_STEREO8:
            channels = 2;
            bytesPerSample = 1;
            break;
        case AL_FORMAT_MONO16:
            channels = 1;
            bytesPerSample = 2;
            break;
        case AL_FORMAT_STEREO16:
            channels = 2;
            bytesPerSample = 2;
            break;
        case AL_FORMAT_MONO_FLOAT32:
            channels = 1;
            bytesPerSample = 4;
            break;
        case AL_FORMAT_STEREO_FLOAT32:
            channels = 2;
            bytesPerSample = 4;
            break;
        default:
            return false;
    }
    if (size < 0) {
        return false;
    }
    const size_t bytesPerFrame = static_cast<size_t>(channels) * static_cast<size_t>(bytesPerSample);
    const size_t frames = static_cast<size_t>(size) / bytesPerFrame;
    out.assign(frames * static_cast<size_t>(channels), 0);
    if (frames == 0) {
        return true;
    }
    if (data == nullptr) {
        return false;
    }
    const uint8_t *input = static_cast<const uint8_t *>(data);
    const size_t samples = frames * static_cast<size_t>(channels);
    if (bytesPerSample == 1) {
        for (size_t i = 0; i < samples; ++i) {
            out[i] = static_cast<int16_t>((static_cast<int>(input[i]) - 128) * 256);
        }
    } else if (bytesPerSample == 2) {
        for (size_t i = 0; i < samples; ++i) {
            const uint16_t raw = static_cast<uint16_t>(input[i * 2]) |
                (static_cast<uint16_t>(input[i * 2 + 1]) << 8);
            int16_t sample = 0;
            std::memcpy(&sample, &raw, sizeof(sample));
            out[i] = sample;
        }
    } else {
        for (size_t i = 0; i < samples; ++i) {
            const uint32_t raw = static_cast<uint32_t>(input[i * 4]) |
                (static_cast<uint32_t>(input[i * 4 + 1]) << 8) |
                (static_cast<uint32_t>(input[i * 4 + 2]) << 16) |
                (static_cast<uint32_t>(input[i * 4 + 3]) << 24);
            float value = 0.0f;
            std::memcpy(&value, &raw, sizeof(value));
            if (!std::isfinite(value)) {
                value = 0.0f;
            }
            value = std::max(-1.0f, std::min(1.0f, value));
            out[i] = static_cast<int16_t>(std::lround(value * 32767.0f));
        }
    }
    return true;
}

void ComputeListenerRightVector(float right[3]) {
    const float fx = gListenerOrientation[0];
    const float fy = gListenerOrientation[1];
    const float fz = gListenerOrientation[2];
    const float ux = gListenerOrientation[3];
    const float uy = gListenerOrientation[4];
    const float uz = gListenerOrientation[5];
    const float rx = fy * uz - fz * uy;
    const float ry = fz * ux - fx * uz;
    const float rz = fx * uy - fy * ux;
    const float length = std::sqrt(rx * rx + ry * ry + rz * rz);
    if (length > 1e-6f) {
        right[0] = rx / length;
        right[1] = ry / length;
        right[2] = rz / length;
    } else {
        right[0] = 1.0f;
        right[1] = 0.0f;
        right[2] = 0.0f;
    }
}

float ComputeSourceSpatialGain(const SourceState &source, const float right[3],
                               float &panOut) {
    float relative[3];
    if (source.relative != AL_FALSE) {
        relative[0] = source.position[0];
        relative[1] = source.position[1];
        relative[2] = source.position[2];
    } else {
        relative[0] = source.position[0] - gListenerPosition[0];
        relative[1] = source.position[1] - gListenerPosition[1];
        relative[2] = source.position[2] - gListenerPosition[2];
    }
    const float distance = std::sqrt(relative[0] * relative[0] +
                                     relative[1] * relative[1] +
                                     relative[2] * relative[2]);
    float pan = 0.0f;
    if (distance > 1e-4f) {
        pan = (relative[0] * right[0] + relative[1] * right[1] +
               relative[2] * right[2]) / distance;
        pan = std::max(-1.0f, std::min(1.0f, pan));
    }
    panOut = pan;

    const float radius = std::max(0.0f, source.radius);
    const float attenuationDistance = std::max(0.0f, distance - radius);
    const ALint model = (source.distanceModel != 0) ? source.distanceModel : gDistanceModel;
    const float refDist = std::max(0.0f, source.referenceDistance);
    const float maxDist = std::max(refDist, source.maxDistance);
    const float rolloff = std::max(0.0f, source.rolloffFactor);
    float gain = 1.0f;
    switch (model) {
        case AL_NONE:
            gain = 1.0f;
            break;
        case AL_INVERSE_DISTANCE:
        case AL_INVERSE_DISTANCE_CLAMPED: {
            const float d = (model == AL_INVERSE_DISTANCE_CLAMPED)
                ? std::max(refDist, std::min(attenuationDistance, maxDist))
                : attenuationDistance;
            if (refDist <= 0.0f || rolloff <= 0.0f) {
                gain = 1.0f;
            } else if (d > refDist) {
                gain = refDist / (refDist + rolloff * (d - refDist));
            }
            break;
        }
        case AL_LINEAR_DISTANCE:
        case AL_LINEAR_DISTANCE_CLAMPED: {
            const float d = (model == AL_LINEAR_DISTANCE_CLAMPED)
                ? std::max(refDist, std::min(attenuationDistance, maxDist))
                : std::min(attenuationDistance, maxDist);
            if (maxDist <= refDist || rolloff <= 0.0f) {
                gain = 1.0f;
            } else {
                gain = 1.0f - rolloff * (d - refDist) / (maxDist - refDist);
            }
            break;
        }
        case AL_EXPONENT_DISTANCE:
        case AL_EXPONENT_DISTANCE_CLAMPED: {
            const float d = (model == AL_EXPONENT_DISTANCE_CLAMPED)
                ? std::max(refDist, std::min(attenuationDistance, maxDist))
                : attenuationDistance;
            if (refDist <= 0.0f || d <= 0.0f || rolloff <= 0.0f) {
                gain = 1.0f;
            } else if (d > refDist) {
                gain = std::pow(d / refDist, -rolloff);
            }
            break;
        }
        default:
            gain = 1.0f;
            break;
    }
    if (!std::isfinite(gain)) {
        gain = 0.0f;
    }
    gain = std::max(0.0f, std::min(1.0f, gain));
    gain = std::max(0.0f, std::min(source.maxGain, std::max(source.minGain, gain)));
    if (!std::isfinite(gain)) {
        gain = 0.0f;
    }
    return gain;
}

float SoftClip(float value) {
    if (!std::isfinite(value)) {
        return 0.0f;
    }
    constexpr float limit = 0.97f;
    if (value > limit) {
        return limit + (1.0f - limit) * std::tanh((value - limit) / (1.0f - limit));
    }
    if (value < -limit) {
        return -limit - (1.0f - limit) * std::tanh((-value - limit) / (1.0f - limit));
    }
    return value;
}

void FetchPcmFrame(const std::vector<int16_t> &pcm, int channels, size_t frame,
                   float &left, float &right) {
    constexpr float scale = 1.0f / 32768.0f;
    if (channels == 2) {
        left = static_cast<float>(pcm[frame * 2]) * scale;
        right = static_cast<float>(pcm[frame * 2 + 1]) * scale;
    } else {
        const float value = static_cast<float>(pcm[frame]) * scale;
        left = value;
        right = value;
    }
}

void MixSourceLocked(SourceState &source, float *mix, size_t outputFrames,
                     const float rightVector[3]) {
    if (outputFrames == 0 || source.state != AL_PLAYING) {
        return;
    }
    float pan = 0.0f;
    const float spatialGain = ComputeSourceSpatialGain(source, rightVector, pan);
    const float baseGain = source.gain * gListenerGain * spatialGain;
    const bool audible = std::isfinite(baseGain) && baseGain > 0.0f;
    float leftBalance = 1.0f;
    float rightBalance = 1.0f;
    if (pan > 0.0f) {
        leftBalance = 1.0f - pan;
    } else if (pan < 0.0f) {
        rightBalance = 1.0f + pan;
    }
    const float leftGain = audible ? baseGain * leftBalance : 0.0f;
    const float rightGain = audible ? baseGain * rightBalance : 0.0f;

    size_t out = 0;
    int bufferGuard = 0;
    while (out < outputFrames && source.state == AL_PLAYING && bufferGuard++ < 4096) {
        const bool streaming = !source.queue.empty();
        const BufferState *buffer = nullptr;
        if (streaming) {
            while (source.processed < static_cast<ALint>(source.queue.size())) {
                const auto it = gBuffers.find(source.queue[static_cast<size_t>(source.processed)]);
                if (it != gBuffers.end()) {
                    buffer = &it->second;
                    break;
                }
                source.processed++;
                source.cursorFrames = 0.0;
            }
        } else {
            if (source.staticBuffer == 0) {
                source.state = AL_STOPPED;
                source.cursorFrames = 0.0;
                break;
            }
            const auto it = gBuffers.find(source.staticBuffer);
            if (it == gBuffers.end()) {
                source.state = AL_STOPPED;
                source.cursorFrames = 0.0;
                break;
            }
            buffer = &it->second;
        }

        if (buffer == nullptr) {
            if (streaming && source.looping != AL_FALSE && !source.queue.empty()) {
                source.processed = 0;
                source.cursorFrames = 0.0;
                while (source.processed < static_cast<ALint>(source.queue.size())) {
                    const auto it = gBuffers.find(source.queue[static_cast<size_t>(source.processed)]);
                    if (it != gBuffers.end()) {
                        buffer = &it->second;
                        break;
                    }
                    source.processed++;
                }
            }
            if (buffer == nullptr) {
                source.state = AL_STOPPED;
                source.cursorFrames = 0.0;
                break;
            }
        }

        const int channels = buffer->channels == 2 ? 2 : 1;
        const size_t frameCount = buffer->pcm.size() / static_cast<size_t>(channels);
        if (frameCount == 0) {
            if (streaming) {
                source.processed++;
                source.cursorFrames = 0.0;
                if (source.processed >= static_cast<ALint>(source.queue.size())) {
                    if (source.looping != AL_FALSE && !source.queue.empty()) {
                        source.processed = 0;
                    } else {
                        source.state = AL_STOPPED;
                    }
                }
                continue;
            }
            source.state = AL_STOPPED;
            source.cursorFrames = 0.0;
            break;
        }

        float frequency = static_cast<float>(buffer->frequency);
        if (!(frequency > 0.0f)) {
            frequency = static_cast<float>(kAudioOutputSampleRate);
        }
        float pitch = source.pitch;
        if (!(pitch > 0.001f)) {
            pitch = 0.001f;
        }
        if (pitch > 8.0f) {
            pitch = 8.0f;
        }
        const double step = static_cast<double>(pitch) *
            static_cast<double>(frequency) / static_cast<double>(kAudioOutputSampleRate);
        const bool loopStatic = !streaming && source.looping != AL_FALSE;
        size_t loopStart = 0;
        size_t loopEnd = frameCount;
        if (loopStatic) {
            const size_t requestedStart = buffer->loopStart > 0
                ? static_cast<size_t>(buffer->loopStart) : 0;
            const size_t requestedEnd = buffer->loopEnd > 0
                ? static_cast<size_t>(buffer->loopEnd) : frameCount;
            if (requestedStart < frameCount && requestedEnd > requestedStart &&
                requestedEnd <= frameCount) {
                loopStart = requestedStart;
                loopEnd = requestedEnd;
            }
        }
        if (source.cursorFrames < 0.0) {
            source.cursorFrames = 0.0;
        }
        if (loopStatic && source.cursorFrames >= static_cast<double>(frameCount)) {
            source.cursorFrames = static_cast<double>(loopStart);
        }

        while (out < outputFrames && source.state == AL_PLAYING) {
            if (!loopStatic && source.cursorFrames >= static_cast<double>(frameCount)) {
                break;
            }
            if (loopStatic && source.cursorFrames >= static_cast<double>(loopEnd)) {
                const double loopLength = static_cast<double>(loopEnd - loopStart);
                source.cursorFrames = static_cast<double>(loopStart) +
                    std::fmod(source.cursorFrames - static_cast<double>(loopStart), loopLength);
                if (source.cursorFrames < static_cast<double>(loopStart)) {
                    source.cursorFrames = static_cast<double>(loopStart);
                }
            }
            const size_t frame0 = static_cast<size_t>(source.cursorFrames);
            const double fraction = source.cursorFrames - static_cast<double>(frame0);
            size_t frame1 = frame0 + 1;
            if (loopStatic) {
                if (frame1 >= loopEnd) {
                    frame1 = loopStart;
                }
            } else if (frame1 >= frameCount) {
                frame1 = frameCount - 1;
            }
            float left0 = 0.0f, right0 = 0.0f, left1 = 0.0f, right1 = 0.0f;
            FetchPcmFrame(buffer->pcm, channels, frame0, left0, right0);
            FetchPcmFrame(buffer->pcm, channels, frame1, left1, right1);
            const float leftSample = left0 + (left1 - left0) * static_cast<float>(fraction);
            const float rightSample = right0 + (right1 - right0) * static_cast<float>(fraction);
            if (audible) {
                mix[out * 2] += leftSample * leftGain;
                mix[out * 2 + 1] += rightSample * rightGain;
            }
            ++out;
            source.cursorFrames += step;
            if (loopStatic && source.cursorFrames >= static_cast<double>(loopEnd)) {
                const double loopLength = static_cast<double>(loopEnd - loopStart);
                source.cursorFrames = static_cast<double>(loopStart) +
                    std::fmod(source.cursorFrames - static_cast<double>(loopStart), loopLength);
                if (source.cursorFrames < static_cast<double>(loopStart)) {
                    source.cursorFrames = static_cast<double>(loopStart);
                }
            }
        }

        if (out >= outputFrames) {
            break;
        }
        if (loopStatic) {
            // A looping static source only leaves its inner loop when the
            // output buffer is full; with out < outputFrames this is a no-op.
            continue;
        }
        if (source.cursorFrames < static_cast<double>(frameCount)) {
            // Output buffer filled in the middle of the current PCM buffer.
            break;
        }
        if (streaming) {
            source.processed++;
            source.cursorFrames = 0.0;
            if (source.processed >= static_cast<ALint>(source.queue.size())) {
                if (source.looping != AL_FALSE && !source.queue.empty()) {
                    source.processed = 0;
                } else {
                    source.state = AL_STOPPED;
                    source.cursorFrames = 0.0;
                }
            }
        } else {
            source.state = AL_STOPPED;
            source.cursorFrames = 0.0;
        }
    }
    if (bufferGuard >= 4096) {
        source.state = AL_STOPPED;
        source.cursorFrames = 0.0;
    }
}

void MixAudioLocked(void *audioData, int32_t audioDataSize) {
    if (audioData == nullptr || audioDataSize <= 0) {
        return;
    }
    const size_t frameCount = static_cast<size_t>(audioDataSize) / 4;
    if (frameCount == 0) {
        std::memset(audioData, 0, static_cast<size_t>(audioDataSize));
        return;
    }
    thread_local std::vector<float> mixBuffer;
    mixBuffer.assign(frameCount * 2, 0.0f);
    float rightVector[3] = {1.0f, 0.0f, 0.0f};
    ComputeListenerRightVector(rightVector);
    for (auto &entry : gSources) {
        SourceState &source = entry.second;
        if (source.state == AL_PLAYING) {
            MixSourceLocked(source, mixBuffer.data(), frameCount, rightVector);
        }
    }
    int16_t *output = static_cast<int16_t *>(audioData);
    for (size_t frame = 0; frame < frameCount; ++frame) {
        const float left = SoftClip(mixBuffer[frame * 2]);
        const float right = SoftClip(mixBuffer[frame * 2 + 1]);
        output[frame * 2] = static_cast<int16_t>(std::lround(left * 32767.0f));
        output[frame * 2 + 1] = static_cast<int16_t>(std::lround(right * 32767.0f));
    }
    const size_t writtenBytes = frameCount * 4;
    if (writtenBytes < static_cast<size_t>(audioDataSize)) {
        std::memset(static_cast<uint8_t *>(audioData) + writtenBytes, 0,
                    static_cast<size_t>(audioDataSize) - writtenBytes);
    }
}

OH_AudioData_Callback_Result OnAudioWriteData(OH_AudioRenderer * /*renderer*/,
                                               void * /*userData*/,
                                               void *audioData, int32_t audioDataSize) {
    if (audioData != nullptr && audioDataSize > 0) {
        std::lock_guard<std::mutex> lock(gOpenAlMutex);
        MixAudioLocked(audioData, audioDataSize);
    }
    return AUDIO_DATA_CALLBACK_RESULT_VALID;
}

bool CheckAudioResult(OH_AudioStream_Result result, const char *what) {
    if (result == AUDIOSTREAM_SUCCESS) {
        return true;
    }
    OH_LOG_ERROR(LOG_APP, "[HHMCL/OpenAL] %{public}s failed: %{public}d",
                 what, static_cast<int>(result));
    return false;
}

void ReleaseAudioHandles(OH_AudioRenderer *renderer, OH_AudioStreamBuilder *builder) {
    if (renderer != nullptr) {
        const OH_AudioStream_Result stopResult = OH_AudioRenderer_Stop(renderer);
        if (stopResult != AUDIOSTREAM_SUCCESS) {
            OH_LOG_WARN(LOG_APP, "[HHMCL/OpenAL] OH_AudioRenderer_Stop returned %{public}d",
                        static_cast<int>(stopResult));
        }
        const OH_AudioStream_Result releaseResult = OH_AudioRenderer_Release(renderer);
        if (releaseResult != AUDIOSTREAM_SUCCESS) {
            OH_LOG_WARN(LOG_APP, "[HHMCL/OpenAL] OH_AudioRenderer_Release returned %{public}d",
                        static_cast<int>(releaseResult));
        }
    }
    if (builder != nullptr) {
        const OH_AudioStream_Result destroyResult = OH_AudioStreamBuilder_Destroy(builder);
        if (destroyResult != AUDIOSTREAM_SUCCESS) {
            OH_LOG_WARN(LOG_APP, "[HHMCL/OpenAL] OH_AudioStreamBuilder_Destroy returned %{public}d",
                        static_cast<int>(destroyResult));
        }
    }
}

void StartAudioForDevice(ALCdevice *device) {
    if (device == nullptr) {
        return;
    }
    std::lock_guard<std::mutex> lifecycleLock(gAudioLifecycleMutex);
    OH_AudioRenderer *renderer = nullptr;
    bool alreadyStarted = false;
    {
        std::lock_guard<std::mutex> stateLock(gOpenAlMutex);
        const auto it = gDevices.find(device);
        if (it == gDevices.end() || it->second.capture) {
            return;
        }
        renderer = it->second.audioRenderer;
        alreadyStarted = it->second.audioStarted;
    }
    if (renderer != nullptr && alreadyStarted) {
        return;
    }

    if (renderer == nullptr) {
        OH_AudioStreamBuilder *builder = nullptr;
        if (!CheckAudioResult(
                OH_AudioStreamBuilder_Create(&builder, AUDIOSTREAM_TYPE_RENDERER),
                "OH_AudioStreamBuilder_Create") || builder == nullptr) {
            return;
        }
        bool configured = true;
        configured = configured && CheckAudioResult(
            OH_AudioStreamBuilder_SetSamplingRate(builder, kAudioOutputSampleRate),
            "SetSamplingRate");
        configured = configured && CheckAudioResult(
            OH_AudioStreamBuilder_SetChannelCount(builder, 2), "SetChannelCount");
        configured = configured && CheckAudioResult(
            OH_AudioStreamBuilder_SetSampleFormat(builder, AUDIOSTREAM_SAMPLE_S16LE),
            "SetSampleFormat");
        configured = configured && CheckAudioResult(
            OH_AudioStreamBuilder_SetEncodingType(builder, AUDIOSTREAM_ENCODING_TYPE_RAW),
            "SetEncodingType");
        configured = configured && CheckAudioResult(
            OH_AudioStreamBuilder_SetRendererInfo(builder, AUDIOSTREAM_USAGE_GAME),
            "SetRendererInfo");
        configured = configured && CheckAudioResult(
            OH_AudioStreamBuilder_SetRendererWriteDataCallback(builder, OnAudioWriteData, nullptr),
            "SetRendererWriteDataCallback");
        if (!configured) {
            OH_AudioStreamBuilder_Destroy(builder);
            return;
        }
        OH_AudioRenderer *newRenderer = nullptr;
        if (!CheckAudioResult(
                OH_AudioStreamBuilder_GenerateRenderer(builder, &newRenderer),
                "OH_AudioStreamBuilder_GenerateRenderer") || newRenderer == nullptr) {
            OH_AudioStreamBuilder_Destroy(builder);
            return;
        }
        bool stored = false;
        {
            std::lock_guard<std::mutex> stateLock(gOpenAlMutex);
            const auto it = gDevices.find(device);
            if (it != gDevices.end() && it->second.audioRenderer == nullptr) {
                it->second.audioBuilder = builder;
                it->second.audioRenderer = newRenderer;
                it->second.audioStarted = false;
                stored = true;
            }
        }
        if (!stored) {
            OH_AudioRenderer_Release(newRenderer);
            OH_AudioStreamBuilder_Destroy(builder);
            return;
        }
        renderer = newRenderer;
    }

    if (renderer == nullptr) {
        return;
    }
    const OH_AudioStream_Result startResult = OH_AudioRenderer_Start(renderer);
    if (!CheckAudioResult(startResult, "OH_AudioRenderer_Start")) {
        return;
    }
    {
        std::lock_guard<std::mutex> stateLock(gOpenAlMutex);
        const auto it = gDevices.find(device);
        if (it != gDevices.end() && it->second.audioRenderer == renderer) {
            it->second.audioStarted = true;
        }
    }
    OH_LOG_INFO(LOG_APP, "[HHMCL/OpenAL] OHAudio renderer started: 48000 Hz, stereo, S16LE, usage=GAME");
}

} // namespace

/* ------------------------------------------------------------------------- */
/* AL 1.0 / AL 1.1 core                                                      */
/* ------------------------------------------------------------------------- */

HHMCL_OPENAL_EXPORT ALenum alGetError(void) {
    const ALenum error = gAlError;
    gAlError = AL_NO_ERROR;
    return error;
}

HHMCL_OPENAL_EXPORT void alEnable(ALenum capability) {
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    gEnabled[capability] = AL_TRUE;
}

HHMCL_OPENAL_EXPORT void alDisable(ALenum capability) {
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    gEnabled[capability] = AL_FALSE;
}

HHMCL_OPENAL_EXPORT ALboolean alIsEnabled(ALenum capability) {
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    const auto it = gEnabled.find(capability);
    return it != gEnabled.end() ? it->second : AL_FALSE;
}

HHMCL_OPENAL_EXPORT void alDopplerFactor(ALfloat value) {
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    if (value >= 0.0f) {
        gDopplerFactor = value;
    } else {
        SetAlError(AL_INVALID_VALUE);
    }
}

HHMCL_OPENAL_EXPORT void alDopplerVelocity(ALfloat value) {
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    if (value >= 0.0f) {
        gDopplerVelocity = value;
    } else {
        SetAlError(AL_INVALID_VALUE);
    }
}

HHMCL_OPENAL_EXPORT void alSpeedOfSound(ALfloat value) {
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    if (value > 0.0f) {
        gSpeedOfSound = value;
    } else {
        SetAlError(AL_INVALID_VALUE);
    }
}

HHMCL_OPENAL_EXPORT void alDistanceModel(ALenum distanceModel) {
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    gDistanceModel = distanceModel;
}

HHMCL_OPENAL_EXPORT const ALchar *alGetString(ALenum param) {
    switch (param) {
        case AL_VENDOR:
            return kAlVendor;
        case AL_VERSION:
            return kAlVersion;
        case AL_RENDERER:
            return kAlRenderer;
        case AL_EXTENSIONS:
            return kAlExtensions;
        default:
            return nullptr;
    }
}

HHMCL_OPENAL_EXPORT ALboolean alIsExtensionPresent(const ALchar *extname) {
    return TokenListContains(kAlExtensions, extname) ? AL_TRUE : AL_FALSE;
}

HHMCL_OPENAL_EXPORT void *alGetProcAddress(const ALchar *fname) {
    return LookupOpenAlFunction(fname);
}

HHMCL_OPENAL_EXPORT ALenum alGetEnumValue(const ALchar *ename) {
    return static_cast<ALenum>(FindEnumName(kAlEnumNames, ename));
}

HHMCL_OPENAL_EXPORT ALboolean alGetBoolean(ALenum param) {
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    if (param == AL_DISTANCE_MODEL) {
        return gDistanceModel != AL_NONE ? AL_TRUE : AL_FALSE;
    }
    const auto it = gEnabled.find(param);
    if (it != gEnabled.end()) {
        return it->second;
    }
    return GetGlobalFloat(param) != 0.0f ? AL_TRUE : AL_FALSE;
}

HHMCL_OPENAL_EXPORT ALint alGetInteger(ALenum param) {
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    if (param == AL_DISTANCE_MODEL) {
        return gDistanceModel;
    }
    return static_cast<ALint>(GetGlobalFloat(param));
}

HHMCL_OPENAL_EXPORT ALfloat alGetFloat(ALenum param) {
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    return GetGlobalFloat(param);
}

HHMCL_OPENAL_EXPORT ALdouble alGetDouble(ALenum param) {
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    return static_cast<ALdouble>(GetGlobalFloat(param));
}

HHMCL_OPENAL_EXPORT void alGetBooleanv(ALenum param, ALboolean *values) {
    if (values == nullptr) {
        SetAlError(AL_INVALID_VALUE);
        return;
    }
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    if (param == AL_DISTANCE_MODEL) {
        values[0] = gDistanceModel != AL_NONE ? AL_TRUE : AL_FALSE;
    } else {
        values[0] = GetGlobalFloat(param) != 0.0f ? AL_TRUE : AL_FALSE;
    }
}

HHMCL_OPENAL_EXPORT void alGetIntegerv(ALenum param, ALint *values) {
    if (values == nullptr) {
        SetAlError(AL_INVALID_VALUE);
        return;
    }
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    if (param == AL_DISTANCE_MODEL) {
        values[0] = gDistanceModel;
    } else {
        values[0] = static_cast<ALint>(GetGlobalFloat(param));
    }
}

HHMCL_OPENAL_EXPORT void alGetFloatv(ALenum param, ALfloat *values) {
    if (values == nullptr) {
        SetAlError(AL_INVALID_VALUE);
        return;
    }
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    values[0] = GetGlobalFloat(param);
}

HHMCL_OPENAL_EXPORT void alGetDoublev(ALenum param, ALdouble *values) {
    if (values == nullptr) {
        SetAlError(AL_INVALID_VALUE);
        return;
    }
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    values[0] = static_cast<ALdouble>(GetGlobalFloat(param));
}

HHMCL_OPENAL_EXPORT void alListenerf(ALenum param, ALfloat value) {
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    ApplyListenerFloat(param, value);
}

HHMCL_OPENAL_EXPORT void alListener3f(ALenum param, ALfloat value1, ALfloat value2, ALfloat value3) {
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    if (param == AL_POSITION) {
        gListenerPosition[0] = value1;
        gListenerPosition[1] = value2;
        gListenerPosition[2] = value3;
    } else if (param == AL_VELOCITY) {
        gListenerVelocity[0] = value1;
        gListenerVelocity[1] = value2;
        gListenerVelocity[2] = value3;
    } else if (param == AL_GAIN) {
        gListenerGain = value1;
    }
}

HHMCL_OPENAL_EXPORT void alListenerfv(ALenum param, const ALfloat *values) {
    if (values == nullptr) {
        SetAlError(AL_INVALID_VALUE);
        return;
    }
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    ApplyListenerVector(param, values);
}

HHMCL_OPENAL_EXPORT void alListeneri(ALenum /*param*/, ALint /*value*/) {
}

HHMCL_OPENAL_EXPORT void alListener3i(ALenum /*param*/, ALint /*value1*/, ALint /*value2*/,
                                      ALint /*value3*/) {
}

HHMCL_OPENAL_EXPORT void alListeneriv(ALenum /*param*/, const ALint * /*values*/) {
}

HHMCL_OPENAL_EXPORT void alGetListenerf(ALenum param, ALfloat *value) {
    if (value == nullptr) {
        SetAlError(AL_INVALID_VALUE);
        return;
    }
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    *value = GetListenerFloat(param);
}

HHMCL_OPENAL_EXPORT void alGetListener3f(ALenum param, ALfloat *value1, ALfloat *value2,
                                         ALfloat *value3) {
    if (value1 == nullptr || value2 == nullptr || value3 == nullptr) {
        SetAlError(AL_INVALID_VALUE);
        return;
    }
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    if (param == AL_POSITION) {
        *value1 = gListenerPosition[0];
        *value2 = gListenerPosition[1];
        *value3 = gListenerPosition[2];
    } else if (param == AL_VELOCITY) {
        *value1 = gListenerVelocity[0];
        *value2 = gListenerVelocity[1];
        *value3 = gListenerVelocity[2];
    } else {
        *value1 = GetListenerFloat(param);
        *value2 = 0.0f;
        *value3 = 0.0f;
    }
}

HHMCL_OPENAL_EXPORT void alGetListenerfv(ALenum param, ALfloat *values) {
    if (values == nullptr) {
        SetAlError(AL_INVALID_VALUE);
        return;
    }
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    GetListenerVector(param, values);
}

HHMCL_OPENAL_EXPORT void alGetListeneri(ALenum /*param*/, ALint *value) {
    if (value != nullptr) {
        *value = 0;
    }
}

HHMCL_OPENAL_EXPORT void alGetListener3i(ALenum /*param*/, ALint *value1, ALint *value2,
                                         ALint *value3) {
    if (value1 != nullptr) *value1 = 0;
    if (value2 != nullptr) *value2 = 0;
    if (value3 != nullptr) *value3 = 0;
}

HHMCL_OPENAL_EXPORT void alGetListeneriv(ALenum /*param*/, ALint *values) {
    if (values != nullptr) {
        values[0] = 0;
    }
}

HHMCL_OPENAL_EXPORT void alGenSources(ALsizei n, ALuint *sources) {
    if (n < 0 || (n > 0 && sources == nullptr)) {
        SetAlError(AL_INVALID_VALUE);
        return;
    }
    if (n == 0) {
        return;
    }
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    GenerateIds(n, sources, gNextSource, gSources);
}

HHMCL_OPENAL_EXPORT void alDeleteSources(ALsizei n, const ALuint *sources) {
    if (n < 0 || (n > 0 && sources == nullptr)) {
        SetAlError(AL_INVALID_VALUE);
        return;
    }
    if (n == 0) {
        return;
    }
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    if (!ValidateIds(n, sources, gSources)) {
        SetAlError(AL_INVALID_NAME);
        return;
    }
    EraseIds(n, sources, gSources);
}

HHMCL_OPENAL_EXPORT ALboolean alIsSource(ALuint source) {
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    return gSources.find(source) != gSources.end() ? AL_TRUE : AL_FALSE;
}

HHMCL_OPENAL_EXPORT void alSourcef(ALuint source, ALenum param, ALfloat value) {
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    const auto it = gSources.find(source);
    if (it == gSources.end()) {
        SetAlError(AL_INVALID_NAME);
        return;
    }
    ApplySourceFloat(it->second, param, value);
}

HHMCL_OPENAL_EXPORT void alSource3f(ALuint source, ALenum param, ALfloat value1,
                                    ALfloat value2, ALfloat value3) {
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    const auto it = gSources.find(source);
    if (it == gSources.end()) {
        SetAlError(AL_INVALID_NAME);
        return;
    }
    if (IsSourceVectorParameter(param)) {
        const ALfloat values[3] = {value1, value2, value3};
        ApplySourceFloatVector(it->second, param, values);
    } else {
        ApplySourceFloat(it->second, param, value1);
    }
}

HHMCL_OPENAL_EXPORT void alSourcefv(ALuint source, ALenum param, const ALfloat *values) {
    if (values == nullptr) {
        SetAlError(AL_INVALID_VALUE);
        return;
    }
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    const auto it = gSources.find(source);
    if (it == gSources.end()) {
        SetAlError(AL_INVALID_NAME);
        return;
    }
    ApplySourceFloatVector(it->second, param, values);
}

HHMCL_OPENAL_EXPORT void alSourcei(ALuint source, ALenum param, ALint value) {
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    const auto it = gSources.find(source);
    if (it == gSources.end()) {
        SetAlError(AL_INVALID_NAME);
        return;
    }
    SourceState &state = it->second;
    if (param == AL_BUFFER) {
        if (value < 0) {
            SetAlError(AL_INVALID_VALUE);
            return;
        }
        if (value > 0 && gBuffers.find(static_cast<ALuint>(value)) == gBuffers.end()) {
            SetAlError(AL_INVALID_NAME);
            return;
        }
        state.staticBuffer = value > 0 ? static_cast<ALuint>(value) : 0;
        state.cursorFrames = 0.0;
        return;
    }
    ApplySourceInt(state, param, value);
}

HHMCL_OPENAL_EXPORT void alSource3i(ALuint source, ALenum param, ALint value1,
                                    ALint /*value2*/, ALint /*value3*/) {
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    const auto it = gSources.find(source);
    if (it == gSources.end()) {
        SetAlError(AL_INVALID_NAME);
        return;
    }
    ApplySourceInt(it->second, param, value1);
}

HHMCL_OPENAL_EXPORT void alSourceiv(ALuint source, ALenum param, const ALint *values) {
    if (values == nullptr) {
        SetAlError(AL_INVALID_VALUE);
        return;
    }
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    const auto it = gSources.find(source);
    if (it == gSources.end()) {
        SetAlError(AL_INVALID_NAME);
        return;
    }
    SourceState &state = it->second;
    if (param == AL_BUFFER) {
        const ALint value = values[0];
        if (value < 0) {
            SetAlError(AL_INVALID_VALUE);
            return;
        }
        if (value > 0 && gBuffers.find(static_cast<ALuint>(value)) == gBuffers.end()) {
            SetAlError(AL_INVALID_NAME);
            return;
        }
        state.staticBuffer = value > 0 ? static_cast<ALuint>(value) : 0;
        state.cursorFrames = 0.0;
        return;
    }
    ApplySourceInt(state, param, values[0]);
}

HHMCL_OPENAL_EXPORT void alGetSourcef(ALuint source, ALenum param, ALfloat *value) {
    if (value == nullptr) {
        SetAlError(AL_INVALID_VALUE);
        return;
    }
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    const auto it = gSources.find(source);
    if (it == gSources.end()) {
        SetAlError(AL_INVALID_NAME);
        *value = 0.0f;
        return;
    }
    *value = GetSourceFloat(it->second, param);
}

HHMCL_OPENAL_EXPORT void alGetSource3f(ALuint source, ALenum param, ALfloat *value1,
                                       ALfloat *value2, ALfloat *value3) {
    if (value1 == nullptr || value2 == nullptr || value3 == nullptr) {
        SetAlError(AL_INVALID_VALUE);
        return;
    }
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    const auto it = gSources.find(source);
    if (it == gSources.end()) {
        SetAlError(AL_INVALID_NAME);
        *value1 = 0.0f;
        *value2 = 0.0f;
        *value3 = 0.0f;
        return;
    }
    const SourceState &state = it->second;
    if (param == AL_POSITION) {
        *value1 = state.position[0];
        *value2 = state.position[1];
        *value3 = state.position[2];
    } else if (param == AL_VELOCITY) {
        *value1 = state.velocity[0];
        *value2 = state.velocity[1];
        *value3 = state.velocity[2];
    } else if (param == AL_DIRECTION) {
        *value1 = state.direction[0];
        *value2 = state.direction[1];
        *value3 = state.direction[2];
    } else {
        *value1 = GetSourceFloat(state, param);
        *value2 = 0.0f;
        *value3 = 0.0f;
    }
}

HHMCL_OPENAL_EXPORT void alGetSourcefv(ALuint source, ALenum param, ALfloat *values) {
    if (values == nullptr) {
        SetAlError(AL_INVALID_VALUE);
        return;
    }
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    const auto it = gSources.find(source);
    if (it == gSources.end()) {
        SetAlError(AL_INVALID_NAME);
        values[0] = 0.0f;
        return;
    }
    GetSourceFloatVector(it->second, param, values);
}

HHMCL_OPENAL_EXPORT void alGetSourcei(ALuint source, ALenum param, ALint *value) {
    if (value == nullptr) {
        SetAlError(AL_INVALID_VALUE);
        return;
    }
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    const auto it = gSources.find(source);
    if (it == gSources.end()) {
        SetAlError(AL_INVALID_NAME);
        *value = 0;
        return;
    }
    *value = GetSourceInt(it->second, param);
}

HHMCL_OPENAL_EXPORT void alGetSource3i(ALuint source, ALenum param, ALint *value1,
                                       ALint *value2, ALint *value3) {
    if (value1 == nullptr || value2 == nullptr || value3 == nullptr) {
        SetAlError(AL_INVALID_VALUE);
        return;
    }
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    const auto it = gSources.find(source);
    if (it == gSources.end()) {
        SetAlError(AL_INVALID_NAME);
        *value1 = 0;
        *value2 = 0;
        *value3 = 0;
        return;
    }
    *value1 = GetSourceInt(it->second, param);
    *value2 = 0;
    *value3 = 0;
}

HHMCL_OPENAL_EXPORT void alGetSourceiv(ALuint source, ALenum param, ALint *values) {
    if (values == nullptr) {
        SetAlError(AL_INVALID_VALUE);
        return;
    }
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    const auto it = gSources.find(source);
    if (it == gSources.end()) {
        SetAlError(AL_INVALID_NAME);
        values[0] = 0;
        return;
    }
    values[0] = GetSourceInt(it->second, param);
}

HHMCL_OPENAL_EXPORT void alSourcePlay(ALuint source) {
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    const auto it = gSources.find(source);
    if (it == gSources.end()) {
        SetAlError(AL_INVALID_NAME);
        return;
    }
    SourceState &state = it->second;
    if (state.state != AL_PLAYING && state.state != AL_PAUSED) {
        state.processed = 0;
        state.cursorFrames = 0.0;
    }
    state.state = AL_PLAYING;
}

HHMCL_OPENAL_EXPORT void alSourceStop(ALuint source) {
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    const auto it = gSources.find(source);
    if (it == gSources.end()) {
        SetAlError(AL_INVALID_NAME);
        return;
    }
    SourceState &state = it->second;
    state.state = AL_STOPPED;
    state.processed = static_cast<ALint>(state.queue.size());
    state.cursorFrames = 0.0;
}

HHMCL_OPENAL_EXPORT void alSourceRewind(ALuint source) {
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    const auto it = gSources.find(source);
    if (it == gSources.end()) {
        SetAlError(AL_INVALID_NAME);
        return;
    }
    SourceState &state = it->second;
    state.state = AL_INITIAL;
    state.processed = 0;
    state.cursorFrames = 0.0;
    state.secOffset = 0.0f;
    state.sampleOffset = 0.0f;
    state.byteOffset = 0;
}

HHMCL_OPENAL_EXPORT void alSourcePause(ALuint source) {
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    const auto it = gSources.find(source);
    if (it == gSources.end()) {
        SetAlError(AL_INVALID_NAME);
        return;
    }
    if (it->second.state == AL_PLAYING) {
        it->second.state = AL_PAUSED;
    }
}

HHMCL_OPENAL_EXPORT void alSourcePlayv(ALsizei n, const ALuint *sources) {
    if (n < 0 || (n > 0 && sources == nullptr)) {
        SetAlError(AL_INVALID_VALUE);
        return;
    }
    for (ALsizei i = 0; i < n; ++i) {
        alSourcePlay(sources[i]);
    }
}

HHMCL_OPENAL_EXPORT void alSourceStopv(ALsizei n, const ALuint *sources) {
    if (n < 0 || (n > 0 && sources == nullptr)) {
        SetAlError(AL_INVALID_VALUE);
        return;
    }
    for (ALsizei i = 0; i < n; ++i) {
        alSourceStop(sources[i]);
    }
}

HHMCL_OPENAL_EXPORT void alSourceRewindv(ALsizei n, const ALuint *sources) {
    if (n < 0 || (n > 0 && sources == nullptr)) {
        SetAlError(AL_INVALID_VALUE);
        return;
    }
    for (ALsizei i = 0; i < n; ++i) {
        alSourceRewind(sources[i]);
    }
}

HHMCL_OPENAL_EXPORT void alSourcePausev(ALsizei n, const ALuint *sources) {
    if (n < 0 || (n > 0 && sources == nullptr)) {
        SetAlError(AL_INVALID_VALUE);
        return;
    }
    for (ALsizei i = 0; i < n; ++i) {
        alSourcePause(sources[i]);
    }
}

HHMCL_OPENAL_EXPORT void alSourceQueueBuffers(ALuint source, ALsizei nb, const ALuint *buffers) {
    if (nb < 0 || (nb > 0 && buffers == nullptr)) {
        SetAlError(AL_INVALID_VALUE);
        return;
    }
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    const auto it = gSources.find(source);
    if (it == gSources.end()) {
        SetAlError(AL_INVALID_NAME);
        return;
    }
    for (ALsizei i = 0; i < nb; ++i) {
        if (buffers[i] == 0 || gBuffers.find(buffers[i]) == gBuffers.end()) {
            SetAlError(AL_INVALID_NAME);
            return;
        }
    }
    for (ALsizei i = 0; i < nb; ++i) {
        it->second.queue.push_back(buffers[i]);
    }
}

HHMCL_OPENAL_EXPORT void alSourceUnqueueBuffers(ALuint source, ALsizei nb, ALuint *buffers) {
    if (nb < 0 || (nb > 0 && buffers == nullptr)) {
        SetAlError(AL_INVALID_VALUE);
        return;
    }
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    const auto it = gSources.find(source);
    if (it == gSources.end()) {
        SetAlError(AL_INVALID_NAME);
        return;
    }
    SourceState &state = it->second;
    if (nb > state.processed || nb > static_cast<ALsizei>(state.queue.size())) {
        SetAlError(AL_INVALID_VALUE);
        return;
    }
    for (ALsizei i = 0; i < nb; ++i) {
        buffers[i] = state.queue.front();
        state.queue.pop_front();
        --state.processed;
    }
    if (state.queue.empty()) {
        state.cursorFrames = 0.0;
    }
}

HHMCL_OPENAL_EXPORT void alGenBuffers(ALsizei n, ALuint *buffers) {
    if (n < 0 || (n > 0 && buffers == nullptr)) {
        SetAlError(AL_INVALID_VALUE);
        return;
    }
    if (n == 0) {
        return;
    }
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    GenerateIds(n, buffers, gNextBuffer, gBuffers);
}

HHMCL_OPENAL_EXPORT void alDeleteBuffers(ALsizei n, const ALuint *buffers) {
    if (n < 0 || (n > 0 && buffers == nullptr)) {
        SetAlError(AL_INVALID_VALUE);
        return;
    }
    if (n == 0) {
        return;
    }
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    if (!ValidateIds(n, buffers, gBuffers)) {
        SetAlError(AL_INVALID_NAME);
        return;
    }
    EraseIds(n, buffers, gBuffers);
}

HHMCL_OPENAL_EXPORT ALboolean alIsBuffer(ALuint buffer) {
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    return gBuffers.find(buffer) != gBuffers.end() ? AL_TRUE : AL_FALSE;
}

HHMCL_OPENAL_EXPORT void alBufferData(ALuint buffer, ALenum format, const ALvoid *data,
                                      ALsizei size, ALsizei samplerate) {
    if (size < 0 || samplerate < 0) {
        SetAlError(AL_INVALID_VALUE);
        return;
    }
    std::vector<int16_t> converted;
    if (!DecodePcmToInt16(format, data, size, converted)) {
        SetAlError(AL_INVALID_ENUM);
        return;
    }
    ALint bits = 16;
    ALint channels = 1;
    GetFormatInfo(format, bits, channels);
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    const auto it = gBuffers.find(buffer);
    if (it == gBuffers.end()) {
        SetAlError(AL_INVALID_NAME);
        return;
    }
    BufferState &state = it->second;
    state.format = format;
    state.size = size;
    state.frequency = samplerate;
    state.bits = bits;
    state.channels = channels;
    state.pcm = std::move(converted);
}

HHMCL_OPENAL_EXPORT void alBufferf(ALuint buffer, ALenum /*param*/, ALfloat /*value*/) {
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    if (gBuffers.find(buffer) == gBuffers.end()) {
        SetAlError(AL_INVALID_NAME);
    }
}

HHMCL_OPENAL_EXPORT void alBuffer3f(ALuint buffer, ALenum /*param*/, ALfloat /*value1*/,
                                    ALfloat /*value2*/, ALfloat /*value3*/) {
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    if (gBuffers.find(buffer) == gBuffers.end()) {
        SetAlError(AL_INVALID_NAME);
    }
}

HHMCL_OPENAL_EXPORT void alBufferfv(ALuint buffer, ALenum /*param*/, const ALfloat * /*values*/) {
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    if (gBuffers.find(buffer) == gBuffers.end()) {
        SetAlError(AL_INVALID_NAME);
    }
}

HHMCL_OPENAL_EXPORT void alBufferi(ALuint buffer, ALenum /*param*/, ALint /*value*/) {
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    if (gBuffers.find(buffer) == gBuffers.end()) {
        SetAlError(AL_INVALID_NAME);
    }
}

HHMCL_OPENAL_EXPORT void alBuffer3i(ALuint buffer, ALenum /*param*/, ALint /*value1*/,
                                    ALint /*value2*/, ALint /*value3*/) {
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    if (gBuffers.find(buffer) == gBuffers.end()) {
        SetAlError(AL_INVALID_NAME);
    }
}

HHMCL_OPENAL_EXPORT void alBufferiv(ALuint buffer, ALenum param, const ALint *values) {
    if (values == nullptr) {
        SetAlError(AL_INVALID_VALUE);
        return;
    }
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    const auto it = gBuffers.find(buffer);
    if (it == gBuffers.end()) {
        SetAlError(AL_INVALID_NAME);
        return;
    }
    if (param == AL_LOOP_POINTS_SOFT) {
        it->second.loopStart = values[0];
        it->second.loopEnd = values[1];
    }
}

HHMCL_OPENAL_EXPORT void alGetBufferf(ALuint buffer, ALenum /*param*/, ALfloat *value) {
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    if (gBuffers.find(buffer) == gBuffers.end()) {
        SetAlError(AL_INVALID_NAME);
        return;
    }
    if (value != nullptr) {
        *value = 0.0f;
    }
}

HHMCL_OPENAL_EXPORT void alGetBuffer3f(ALuint buffer, ALenum /*param*/, ALfloat *value1,
                                       ALfloat *value2, ALfloat *value3) {
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    if (gBuffers.find(buffer) == gBuffers.end()) {
        SetAlError(AL_INVALID_NAME);
        return;
    }
    if (value1 != nullptr) *value1 = 0.0f;
    if (value2 != nullptr) *value2 = 0.0f;
    if (value3 != nullptr) *value3 = 0.0f;
}

HHMCL_OPENAL_EXPORT void alGetBufferfv(ALuint buffer, ALenum /*param*/, ALfloat *values) {
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    if (gBuffers.find(buffer) == gBuffers.end()) {
        SetAlError(AL_INVALID_NAME);
        return;
    }
    if (values != nullptr) {
        values[0] = 0.0f;
    }
}

HHMCL_OPENAL_EXPORT void alGetBufferi(ALuint buffer, ALenum param, ALint *value) {
    if (value == nullptr) {
        SetAlError(AL_INVALID_VALUE);
        return;
    }
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    const auto it = gBuffers.find(buffer);
    if (it == gBuffers.end()) {
        SetAlError(AL_INVALID_NAME);
        *value = 0;
        return;
    }
    *value = BufferIntParam(it->second, param);
}

HHMCL_OPENAL_EXPORT void alGetBuffer3i(ALuint buffer, ALenum param, ALint *value1,
                                       ALint *value2, ALint *value3) {
    if (value1 == nullptr || value2 == nullptr || value3 == nullptr) {
        SetAlError(AL_INVALID_VALUE);
        return;
    }
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    const auto it = gBuffers.find(buffer);
    if (it == gBuffers.end()) {
        SetAlError(AL_INVALID_NAME);
        *value1 = 0;
        *value2 = 0;
        *value3 = 0;
        return;
    }
    if (param == AL_LOOP_POINTS_SOFT) {
        *value1 = it->second.loopStart;
        *value2 = it->second.loopEnd;
        *value3 = 0;
    } else {
        *value1 = BufferIntParam(it->second, param);
        *value2 = 0;
        *value3 = 0;
    }
}

HHMCL_OPENAL_EXPORT void alGetBufferiv(ALuint buffer, ALenum param, ALint *values) {
    if (values == nullptr) {
        SetAlError(AL_INVALID_VALUE);
        return;
    }
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    const auto it = gBuffers.find(buffer);
    if (it == gBuffers.end()) {
        SetAlError(AL_INVALID_NAME);
        values[0] = 0;
        return;
    }
    if (param == AL_LOOP_POINTS_SOFT) {
        values[0] = it->second.loopStart;
        values[1] = it->second.loopEnd;
    } else {
        values[0] = BufferIntParam(it->second, param);
    }
}

/* ------------------------------------------------------------------------- */
/* AL_EXT_direct_context: LWJGL 3.4.3 requires these core Direct entry points */
/* ------------------------------------------------------------------------- */

HHMCL_OPENAL_EXPORT ALenum alGetErrorDirect(ALCcontext * /*context*/) { return alGetError(); }
HHMCL_OPENAL_EXPORT void alEnableDirect(ALCcontext * /*context*/, ALenum capability) { alEnable(capability); }
HHMCL_OPENAL_EXPORT void alDisableDirect(ALCcontext * /*context*/, ALenum capability) { alDisable(capability); }
HHMCL_OPENAL_EXPORT ALboolean alIsEnabledDirect(ALCcontext * /*context*/, ALenum capability) { return alIsEnabled(capability); }
HHMCL_OPENAL_EXPORT void alDopplerFactorDirect(ALCcontext * /*context*/, ALfloat value) { alDopplerFactor(value); }
HHMCL_OPENAL_EXPORT void alDopplerVelocityDirect(ALCcontext * /*context*/, ALfloat value) { alDopplerVelocity(value); }
HHMCL_OPENAL_EXPORT void alDistanceModelDirect(ALCcontext * /*context*/, ALenum distanceModel) { alDistanceModel(distanceModel); }
HHMCL_OPENAL_EXPORT const ALchar *alGetStringDirect(ALCcontext * /*context*/, ALenum param) { return alGetString(param); }
HHMCL_OPENAL_EXPORT void alGetBooleanvDirect(ALCcontext * /*context*/, ALenum param, ALboolean *values) { alGetBooleanv(param, values); }
HHMCL_OPENAL_EXPORT void alGetIntegervDirect(ALCcontext * /*context*/, ALenum param, ALint *values) { alGetIntegerv(param, values); }
HHMCL_OPENAL_EXPORT void alGetFloatvDirect(ALCcontext * /*context*/, ALenum param, ALfloat *values) { alGetFloatv(param, values); }
HHMCL_OPENAL_EXPORT void alGetDoublevDirect(ALCcontext * /*context*/, ALenum param, ALdouble *values) { alGetDoublev(param, values); }
HHMCL_OPENAL_EXPORT ALboolean alGetBooleanDirect(ALCcontext * /*context*/, ALenum param) { return alGetBoolean(param); }
HHMCL_OPENAL_EXPORT ALint alGetIntegerDirect(ALCcontext * /*context*/, ALenum param) { return alGetInteger(param); }
HHMCL_OPENAL_EXPORT ALfloat alGetFloatDirect(ALCcontext * /*context*/, ALenum param) { return alGetFloat(param); }
HHMCL_OPENAL_EXPORT ALdouble alGetDoubleDirect(ALCcontext * /*context*/, ALenum param) { return alGetDouble(param); }
HHMCL_OPENAL_EXPORT ALboolean alIsExtensionPresentDirect(ALCcontext * /*context*/, const ALchar *extname) { return alIsExtensionPresent(extname); }
HHMCL_OPENAL_EXPORT void *alGetProcAddressDirect(ALCcontext * /*context*/, const ALchar *fname) { return alGetProcAddress(fname); }
HHMCL_OPENAL_EXPORT ALenum alGetEnumValueDirect(ALCcontext * /*context*/, const ALchar *ename) { return alGetEnumValue(ename); }

HHMCL_OPENAL_EXPORT void alListenerfDirect(ALCcontext * /*context*/, ALenum param, ALfloat value) { alListenerf(param, value); }
HHMCL_OPENAL_EXPORT void alListener3fDirect(ALCcontext * /*context*/, ALenum param, ALfloat a, ALfloat b, ALfloat c) { alListener3f(param, a, b, c); }
HHMCL_OPENAL_EXPORT void alListenerfvDirect(ALCcontext * /*context*/, ALenum param, const ALfloat *values) { alListenerfv(param, values); }
HHMCL_OPENAL_EXPORT void alListeneriDirect(ALCcontext * /*context*/, ALenum param, ALint value) { alListeneri(param, value); }
HHMCL_OPENAL_EXPORT void alListener3iDirect(ALCcontext * /*context*/, ALenum param, ALint a, ALint b, ALint c) { alListener3i(param, a, b, c); }
HHMCL_OPENAL_EXPORT void alListenerivDirect(ALCcontext * /*context*/, ALenum param, const ALint *values) { alListeneriv(param, values); }
HHMCL_OPENAL_EXPORT void alGetListenerfDirect(ALCcontext * /*context*/, ALenum param, ALfloat *value) { alGetListenerf(param, value); }
HHMCL_OPENAL_EXPORT void alGetListener3fDirect(ALCcontext * /*context*/, ALenum param, ALfloat *a, ALfloat *b, ALfloat *c) { alGetListener3f(param, a, b, c); }
HHMCL_OPENAL_EXPORT void alGetListenerfvDirect(ALCcontext * /*context*/, ALenum param, ALfloat *values) { alGetListenerfv(param, values); }
HHMCL_OPENAL_EXPORT void alGetListeneriDirect(ALCcontext * /*context*/, ALenum param, ALint *value) { alGetListeneri(param, value); }
HHMCL_OPENAL_EXPORT void alGetListener3iDirect(ALCcontext * /*context*/, ALenum param, ALint *a, ALint *b, ALint *c) { alGetListener3i(param, a, b, c); }
HHMCL_OPENAL_EXPORT void alGetListenerivDirect(ALCcontext * /*context*/, ALenum param, ALint *values) { alGetListeneriv(param, values); }

HHMCL_OPENAL_EXPORT void alGenSourcesDirect(ALCcontext * /*context*/, ALsizei n, ALuint *sources) { alGenSources(n, sources); }
HHMCL_OPENAL_EXPORT void alDeleteSourcesDirect(ALCcontext * /*context*/, ALsizei n, const ALuint *sources) { alDeleteSources(n, sources); }
HHMCL_OPENAL_EXPORT ALboolean alIsSourceDirect(ALCcontext * /*context*/, ALuint source) { return alIsSource(source); }
HHMCL_OPENAL_EXPORT void alSourcefDirect(ALCcontext * /*context*/, ALuint source, ALenum param, ALfloat value) { alSourcef(source, param, value); }
HHMCL_OPENAL_EXPORT void alSource3fDirect(ALCcontext * /*context*/, ALuint source, ALenum param, ALfloat a, ALfloat b, ALfloat c) { alSource3f(source, param, a, b, c); }
HHMCL_OPENAL_EXPORT void alSourcefvDirect(ALCcontext * /*context*/, ALuint source, ALenum param, const ALfloat *values) { alSourcefv(source, param, values); }
HHMCL_OPENAL_EXPORT void alSourceiDirect(ALCcontext * /*context*/, ALuint source, ALenum param, ALint value) { alSourcei(source, param, value); }
HHMCL_OPENAL_EXPORT void alSource3iDirect(ALCcontext * /*context*/, ALuint source, ALenum param, ALint a, ALint b, ALint c) { alSource3i(source, param, a, b, c); }
HHMCL_OPENAL_EXPORT void alSourceivDirect(ALCcontext * /*context*/, ALuint source, ALenum param, const ALint *values) { alSourceiv(source, param, values); }
HHMCL_OPENAL_EXPORT void alGetSourcefDirect(ALCcontext * /*context*/, ALuint source, ALenum param, ALfloat *value) { alGetSourcef(source, param, value); }
HHMCL_OPENAL_EXPORT void alGetSource3fDirect(ALCcontext * /*context*/, ALuint source, ALenum param, ALfloat *a, ALfloat *b, ALfloat *c) { alGetSource3f(source, param, a, b, c); }
HHMCL_OPENAL_EXPORT void alGetSourcefvDirect(ALCcontext * /*context*/, ALuint source, ALenum param, ALfloat *values) { alGetSourcefv(source, param, values); }
HHMCL_OPENAL_EXPORT void alGetSourceiDirect(ALCcontext * /*context*/, ALuint source, ALenum param, ALint *value) { alGetSourcei(source, param, value); }
HHMCL_OPENAL_EXPORT void alGetSource3iDirect(ALCcontext * /*context*/, ALuint source, ALenum param, ALint *a, ALint *b, ALint *c) { alGetSource3i(source, param, a, b, c); }
HHMCL_OPENAL_EXPORT void alGetSourceivDirect(ALCcontext * /*context*/, ALuint source, ALenum param, ALint *values) { alGetSourceiv(source, param, values); }
HHMCL_OPENAL_EXPORT void alSourcePlayDirect(ALCcontext * /*context*/, ALuint source) { alSourcePlay(source); }
HHMCL_OPENAL_EXPORT void alSourceStopDirect(ALCcontext * /*context*/, ALuint source) { alSourceStop(source); }
HHMCL_OPENAL_EXPORT void alSourceRewindDirect(ALCcontext * /*context*/, ALuint source) { alSourceRewind(source); }
HHMCL_OPENAL_EXPORT void alSourcePauseDirect(ALCcontext * /*context*/, ALuint source) { alSourcePause(source); }
HHMCL_OPENAL_EXPORT void alSourcePlayvDirect(ALCcontext * /*context*/, ALsizei n, const ALuint *sources) { alSourcePlayv(n, sources); }
HHMCL_OPENAL_EXPORT void alSourceStopvDirect(ALCcontext * /*context*/, ALsizei n, const ALuint *sources) { alSourceStopv(n, sources); }
HHMCL_OPENAL_EXPORT void alSourceRewindvDirect(ALCcontext * /*context*/, ALsizei n, const ALuint *sources) { alSourceRewindv(n, sources); }
HHMCL_OPENAL_EXPORT void alSourcePausevDirect(ALCcontext * /*context*/, ALsizei n, const ALuint *sources) { alSourcePausev(n, sources); }
HHMCL_OPENAL_EXPORT void alSourceQueueBuffersDirect(ALCcontext * /*context*/, ALuint source, ALsizei nb, const ALuint *buffers) { alSourceQueueBuffers(source, nb, buffers); }
HHMCL_OPENAL_EXPORT void alSourceUnqueueBuffersDirect(ALCcontext * /*context*/, ALuint source, ALsizei nb, ALuint *buffers) { alSourceUnqueueBuffers(source, nb, buffers); }

HHMCL_OPENAL_EXPORT void alGenBuffersDirect(ALCcontext * /*context*/, ALsizei n, ALuint *buffers) { alGenBuffers(n, buffers); }
HHMCL_OPENAL_EXPORT void alDeleteBuffersDirect(ALCcontext * /*context*/, ALsizei n, const ALuint *buffers) { alDeleteBuffers(n, buffers); }
HHMCL_OPENAL_EXPORT ALboolean alIsBufferDirect(ALCcontext * /*context*/, ALuint buffer) { return alIsBuffer(buffer); }
HHMCL_OPENAL_EXPORT void alBufferDataDirect(ALCcontext * /*context*/, ALuint buffer, ALenum format, const ALvoid *data, ALsizei size, ALsizei samplerate) { alBufferData(buffer, format, data, size, samplerate); }
HHMCL_OPENAL_EXPORT void alGetBufferfDirect(ALCcontext * /*context*/, ALuint buffer, ALenum param, ALfloat *value) { alGetBufferf(buffer, param, value); }
HHMCL_OPENAL_EXPORT void alGetBufferiDirect(ALCcontext * /*context*/, ALuint buffer, ALenum param, ALint *value) { alGetBufferi(buffer, param, value); }
HHMCL_OPENAL_EXPORT void alBufferfDirect(ALCcontext * /*context*/, ALuint buffer, ALenum param, ALfloat value) { alBufferf(buffer, param, value); }
HHMCL_OPENAL_EXPORT void alBuffer3fDirect(ALCcontext * /*context*/, ALuint buffer, ALenum param, ALfloat a, ALfloat b, ALfloat c) { alBuffer3f(buffer, param, a, b, c); }
HHMCL_OPENAL_EXPORT void alBufferfvDirect(ALCcontext * /*context*/, ALuint buffer, ALenum param, const ALfloat *values) { alBufferfv(buffer, param, values); }
HHMCL_OPENAL_EXPORT void alBufferiDirect(ALCcontext * /*context*/, ALuint buffer, ALenum param, ALint value) { alBufferi(buffer, param, value); }
HHMCL_OPENAL_EXPORT void alBuffer3iDirect(ALCcontext * /*context*/, ALuint buffer, ALenum param, ALint a, ALint b, ALint c) { alBuffer3i(buffer, param, a, b, c); }
HHMCL_OPENAL_EXPORT void alBufferivDirect(ALCcontext * /*context*/, ALuint buffer, ALenum param, const ALint *values) { alBufferiv(buffer, param, values); }
HHMCL_OPENAL_EXPORT void alGetBuffer3iDirect(ALCcontext * /*context*/, ALuint buffer, ALenum param, ALint *a, ALint *b, ALint *c) { alGetBuffer3i(buffer, param, a, b, c); }
HHMCL_OPENAL_EXPORT void alGetBufferivDirect(ALCcontext * /*context*/, ALuint buffer, ALenum param, ALint *values) { alGetBufferiv(buffer, param, values); }
HHMCL_OPENAL_EXPORT void alGetBuffer3fDirect(ALCcontext * /*context*/, ALuint buffer, ALenum param, ALfloat *a, ALfloat *b, ALfloat *c) { alGetBuffer3f(buffer, param, a, b, c); }
HHMCL_OPENAL_EXPORT void alGetBufferfvDirect(ALCcontext * /*context*/, ALuint buffer, ALenum param, ALfloat *values) { alGetBufferfv(buffer, param, values); }
HHMCL_OPENAL_EXPORT void alSpeedOfSoundDirect(ALCcontext * /*context*/, ALfloat value) { alSpeedOfSound(value); }

/* ------------------------------------------------------------------------- */
/* Advertised AL extensions with extra entry points                          */
/* ------------------------------------------------------------------------- */

HHMCL_OPENAL_EXPORT void alBufferDataStatic(ALuint buffer, ALenum format, ALvoid *data,
                                            ALsizei size, ALsizei samplerate) {
    alBufferData(buffer, format, data, size, samplerate);
}

HHMCL_OPENAL_EXPORT void alBufferDataStaticDirect(ALCcontext * /*context*/, ALuint buffer,
                                                  ALenum format, ALvoid *data,
                                                  ALsizei size, ALsizei samplerate) {
    alBufferData(buffer, format, data, size, samplerate);
}

HHMCL_OPENAL_EXPORT void alDeferUpdatesSOFT(void) {
}

HHMCL_OPENAL_EXPORT void alProcessUpdatesSOFT(void) {
}

HHMCL_OPENAL_EXPORT void alDeferUpdatesDirectSOFT(ALCcontext * /*context*/) {
}

HHMCL_OPENAL_EXPORT void alProcessUpdatesDirectSOFT(ALCcontext * /*context*/) {
}

/* ------------------------------------------------------------------------- */
/* ALC 1.0 / ALC 1.1                                                         */
/* ------------------------------------------------------------------------- */

HHMCL_OPENAL_EXPORT ALCdevice *alcOpenDevice(const ALCchar * /*devicename*/) {
    ALCdevice *handle = nullptr;
    {
        std::lock_guard<std::mutex> lock(gOpenAlMutex);
        handle = AllocateDeviceHandle();
        gDevices.emplace(handle, DeviceState{});
    }
    StartAudioForDevice(handle);
    return handle;
}

HHMCL_OPENAL_EXPORT ALCboolean alcCloseDevice(ALCdevice *device) {
    std::lock_guard<std::mutex> lifecycleLock(gAudioLifecycleMutex);
    OH_AudioRenderer *renderer = nullptr;
    OH_AudioStreamBuilder *builder = nullptr;
    {
        std::lock_guard<std::mutex> stateLock(gOpenAlMutex);
        const auto it = gDevices.find(device);
        if (it == gDevices.end()) {
            SetAlcError(ALC_INVALID_DEVICE);
            return ALC_FALSE;
        }
        renderer = it->second.audioRenderer;
        builder = it->second.audioBuilder;
        EraseDeviceLocked(device);
    }
    ReleaseAudioHandles(renderer, builder);
    return ALC_TRUE;
}

HHMCL_OPENAL_EXPORT ALCcontext *alcCreateContext(ALCdevice *device, const ALCint * /*attrlist*/) {
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    if (device == nullptr || gDevices.find(device) == gDevices.end()) {
        SetAlcError(ALC_INVALID_DEVICE);
        return nullptr;
    }
    ALCcontext *context = AllocateContextHandle();
    gContexts.emplace(context, ContextState{device});
    return context;
}

HHMCL_OPENAL_EXPORT ALCboolean alcMakeContextCurrent(ALCcontext *context) {
    ALCdevice *device = nullptr;
    {
        std::lock_guard<std::mutex> lock(gOpenAlMutex);
        if (context == nullptr) {
            gCurrentContext.store(nullptr);
            return ALC_TRUE;
        }
        const auto it = gContexts.find(context);
        if (it == gContexts.end()) {
            SetAlcError(ALC_INVALID_CONTEXT);
            return ALC_FALSE;
        }
        gCurrentContext.store(context);
        device = it->second.device;
    }
    StartAudioForDevice(device);
    return ALC_TRUE;
}

HHMCL_OPENAL_EXPORT void alcProcessContext(ALCcontext *context) {
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    if (context != nullptr && gContexts.find(context) == gContexts.end()) {
        SetAlcError(ALC_INVALID_CONTEXT);
    }
}

HHMCL_OPENAL_EXPORT void alcSuspendContext(ALCcontext *context) {
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    if (context != nullptr && gContexts.find(context) == gContexts.end()) {
        SetAlcError(ALC_INVALID_CONTEXT);
    }
}

HHMCL_OPENAL_EXPORT void alcDestroyContext(ALCcontext *context) {
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    const auto it = gContexts.find(context);
    if (it == gContexts.end()) {
        SetAlcError(ALC_INVALID_CONTEXT);
        return;
    }
    if (gCurrentContext.load() == context) {
        gCurrentContext.store(nullptr);
    }
    gContexts.erase(it);
}

HHMCL_OPENAL_EXPORT ALCcontext *alcGetCurrentContext(void) {
    return gCurrentContext.load();
}

HHMCL_OPENAL_EXPORT ALCdevice *alcGetContextsDevice(ALCcontext *context) {
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    const auto it = gContexts.find(context);
    if (it == gContexts.end()) {
        SetAlcError(ALC_INVALID_CONTEXT);
        return nullptr;
    }
    return it->second.device;
}

HHMCL_OPENAL_EXPORT ALCenum alcGetError(ALCdevice * /*device*/) {
    const ALCenum error = gAlcError;
    gAlcError = ALC_NO_ERROR;
    return error;
}

HHMCL_OPENAL_EXPORT ALCboolean alcIsExtensionPresent(ALCdevice * /*device*/,
                                                     const ALCchar *extname) {
    return TokenListContains(kAlcExtensions, extname) ? ALC_TRUE : ALC_FALSE;
}

HHMCL_OPENAL_EXPORT ALCvoid *alcGetProcAddress(ALCdevice * /*device*/, const ALCchar *funcname) {
    return LookupOpenAlFunction(funcname);
}

HHMCL_OPENAL_EXPORT ALCenum alcGetEnumValue(ALCdevice * /*device*/, const ALCchar *enumname) {
    return static_cast<ALCenum>(FindEnumName(kAlcEnumNames, enumname));
}

HHMCL_OPENAL_EXPORT const ALCchar *alcGetString(ALCdevice *device, ALCenum param) {
    if (device != nullptr) {
        std::lock_guard<std::mutex> lock(gOpenAlMutex);
        if (gDevices.find(device) == gDevices.end()) {
            SetAlcError(ALC_INVALID_DEVICE);
            return nullptr;
        }
    }
    switch (param) {
        case ALC_DEFAULT_DEVICE_SPECIFIER:
            return kDeviceName;
        case ALC_DEVICE_SPECIFIER:
            return device != nullptr ? kDeviceName : kDeviceNameList;
        case ALC_EXTENSIONS:
            return kAlcExtensions;
        case ALC_CAPTURE_DEFAULT_DEVICE_SPECIFIER:
            return kCaptureDeviceName;
        case ALC_CAPTURE_DEVICE_SPECIFIER:
            return device != nullptr ? kCaptureDeviceName : kCaptureDeviceNameList;
        default:
            return nullptr;
    }
}

HHMCL_OPENAL_EXPORT void alcGetIntegerv(ALCdevice *device, ALCenum param, ALCsizei size,
                                        ALCint *values) {
    if (values == nullptr || size <= 0) {
        SetAlcError(ALC_INVALID_VALUE);
        return;
    }
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    const DeviceState *state = nullptr;
    if (device != nullptr) {
        const auto it = gDevices.find(device);
        if (it == gDevices.end()) {
            SetAlcError(ALC_INVALID_DEVICE);
            for (ALCsizei i = 0; i < size; ++i) {
                values[i] = 0;
            }
            return;
        }
        state = &it->second;
    }
    for (ALCsizei i = 0; i < size; ++i) {
        values[i] = 0;
    }
    switch (param) {
        case ALC_MAJOR_VERSION:
            values[0] = 1;
            break;
        case ALC_MINOR_VERSION:
            values[0] = 1;
            break;
        case ALC_ATTRIBUTES_SIZE:
            values[0] = 15;
            break;
        case ALC_ALL_ATTRIBUTES: {
            const ALCint attributes[] = {
                ALC_MAJOR_VERSION, 1,
                ALC_MINOR_VERSION, 1,
                ALC_FREQUENCY, static_cast<ALCint>(state != nullptr ? state->frequency : 48000),
                ALC_REFRESH, static_cast<ALCint>(state != nullptr ? state->refresh : 60),
                ALC_SYNC, 0,
                ALC_MONO_SOURCES, static_cast<ALCint>(state != nullptr ? state->monoSources : 255),
                ALC_STEREO_SOURCES, static_cast<ALCint>(state != nullptr ? state->stereoSources : 64),
                0
            };
            const ALCsizei count = static_cast<ALCsizei>(sizeof(attributes) / sizeof(attributes[0]));
            for (ALCsizei i = 0; i < size && i < count; ++i) {
                values[i] = attributes[i];
            }
            break;
        }
        case ALC_FREQUENCY:
            values[0] = static_cast<ALCint>(state != nullptr ? state->frequency : 48000);
            break;
        case ALC_REFRESH:
            values[0] = static_cast<ALCint>(state != nullptr ? state->refresh : 60);
            break;
        case ALC_SYNC:
            values[0] = state != nullptr ? state->sync : 0;
            break;
        case ALC_MONO_SOURCES:
            values[0] = state != nullptr ? state->monoSources : 255;
            break;
        case ALC_STEREO_SOURCES:
            values[0] = state != nullptr ? state->stereoSources : 64;
            break;
        case ALC_CONNECTED:
            values[0] = 1;
            break;
        case ALC_NUM_HRTF_SPECIFIERS_SOFT:
            values[0] = 1;
            break;
        case ALC_HRTF_STATUS_SOFT:
            values[0] = ALC_HRTF_DISABLED_SOFT;
            break;
        case ALC_HRTF_ID_SOFT:
            values[0] = 0;
            break;
        default:
            break;
    }
}

HHMCL_OPENAL_EXPORT ALCdevice *alcCaptureOpenDevice(const ALCchar * /*devicename*/,
                                                    ALCuint frequency, ALCenum format,
                                                    ALCsizei buffersize) {
    if (frequency == 0 || buffersize <= 0) {
        SetAlcError(ALC_INVALID_VALUE);
        return nullptr;
    }
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    ALCdevice *handle = AllocateDeviceHandle();
    DeviceState state{};
    state.capture = true;
    state.captureFrequency = frequency;
    state.captureFormat = format;
    state.captureBufferSize = buffersize;
    gDevices.emplace(handle, state);
    return handle;
}

HHMCL_OPENAL_EXPORT ALCboolean alcCaptureCloseDevice(ALCdevice *device) {
    return alcCloseDevice(device);
}

HHMCL_OPENAL_EXPORT void alcCaptureStart(ALCdevice *device) {
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    const auto it = gDevices.find(device);
    if (it == gDevices.end() || !it->second.capture) {
        SetAlcError(ALC_INVALID_DEVICE);
        return;
    }
    it->second.captureRunning = true;
}

HHMCL_OPENAL_EXPORT void alcCaptureStop(ALCdevice *device) {
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    const auto it = gDevices.find(device);
    if (it == gDevices.end() || !it->second.capture) {
        SetAlcError(ALC_INVALID_DEVICE);
        return;
    }
    it->second.captureRunning = false;
}

HHMCL_OPENAL_EXPORT void alcCaptureSamples(ALCdevice *device, ALCvoid *buffer, ALCsizei samples) {
    if (buffer == nullptr || samples < 0) {
        SetAlcError(ALC_INVALID_VALUE);
        return;
    }
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    const auto it = gDevices.find(device);
    if (it == gDevices.end() || !it->second.capture) {
        SetAlcError(ALC_INVALID_DEVICE);
        return;
    }
    ALint bits = 16;
    ALint channels = 1;
    GetFormatInfo(it->second.captureFormat, bits, channels);
    const size_t bytesPerFrame = static_cast<size_t>((bits / 8) * channels);
    const size_t totalBytes = static_cast<size_t>(samples) * bytesPerFrame;
    if (totalBytes > 0) {
        std::memset(buffer, 0, totalBytes);
    }
}

HHMCL_OPENAL_EXPORT const ALCchar *alcGetStringiSOFT(ALCdevice *device, ALCenum paramName,
                                                     ALCsizei index) {
    if (device != nullptr) {
        std::lock_guard<std::mutex> lock(gOpenAlMutex);
        if (gDevices.find(device) == gDevices.end()) {
            SetAlcError(ALC_INVALID_DEVICE);
            return nullptr;
        }
    }
    if (paramName == ALC_HRTF_SPECIFIER_SOFT && index == 0) {
        return "HHMCL Virtual HRTF";
    }
    return nullptr;
}

HHMCL_OPENAL_EXPORT ALCboolean alcResetDeviceSOFT(ALCdevice *device,
                                                  const ALCint * /*attribs*/) {
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    if (device == nullptr || gDevices.find(device) == gDevices.end()) {
        SetAlcError(ALC_INVALID_DEVICE);
        return ALC_FALSE;
    }
    return ALC_TRUE;
}

HHMCL_OPENAL_EXPORT ALCboolean alcReopenDeviceSOFT(ALCdevice *device,
                                                   const ALCchar * /*deviceName*/,
                                                   const ALCint * /*attribs*/) {
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    if (device == nullptr || gDevices.find(device) == gDevices.end()) {
        SetAlcError(ALC_INVALID_DEVICE);
        return ALC_FALSE;
    }
    return ALC_TRUE;
}

/* ------------------------------------------------------------------------- */
/* EFX basic safe stubs (ALC_EXT_EFX is intentionally not advertised)        */
/* ------------------------------------------------------------------------- */

HHMCL_OPENAL_EXPORT void alGenAuxiliaryEffectSlots(ALsizei n, ALuint *effectslots) {
    if (n < 0 || (n > 0 && effectslots == nullptr)) {
        SetAlError(AL_INVALID_VALUE);
        return;
    }
    if (n == 0) {
        return;
    }
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    GenerateIds(n, effectslots, gNextAuxiliarySlot, gAuxiliarySlots);
}

HHMCL_OPENAL_EXPORT void alDeleteAuxiliaryEffectSlots(ALsizei n, const ALuint *effectslots) {
    if (n < 0 || (n > 0 && effectslots == nullptr)) {
        SetAlError(AL_INVALID_VALUE);
        return;
    }
    if (n == 0) {
        return;
    }
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    if (!ValidateIds(n, effectslots, gAuxiliarySlots)) {
        SetAlError(AL_INVALID_NAME);
        return;
    }
    EraseIds(n, effectslots, gAuxiliarySlots);
}

HHMCL_OPENAL_EXPORT ALboolean alIsAuxiliaryEffectSlot(ALuint effectslot) {
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    return gAuxiliarySlots.find(effectslot) != gAuxiliarySlots.end() ? AL_TRUE : AL_FALSE;
}

HHMCL_OPENAL_EXPORT void alAuxiliaryEffectSloti(ALuint effectslot, ALenum param, ALint iValue) {
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    const auto it = gAuxiliarySlots.find(effectslot);
    if (it == gAuxiliarySlots.end()) {
        SetAlError(AL_INVALID_NAME);
        return;
    }
    if (param == AL_EFFECTSLOT_EFFECT) {
        it->second.effect = iValue;
    } else if (param == AL_EFFECTSLOT_AUXILIARY_SEND_AUTO) {
        it->second.auxiliarySendAuto = iValue;
    }
}

HHMCL_OPENAL_EXPORT void alAuxiliaryEffectSlotiv(ALuint effectslot, ALenum param,
                                                 const ALint *piValues) {
    if (piValues == nullptr) {
        SetAlError(AL_INVALID_VALUE);
        return;
    }
    alAuxiliaryEffectSloti(effectslot, param, piValues[0]);
}

HHMCL_OPENAL_EXPORT void alAuxiliaryEffectSlotf(ALuint effectslot, ALenum param, ALfloat flValue) {
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    const auto it = gAuxiliarySlots.find(effectslot);
    if (it == gAuxiliarySlots.end()) {
        SetAlError(AL_INVALID_NAME);
        return;
    }
    if (param == AL_EFFECTSLOT_GAIN) {
        it->second.gain = flValue;
    }
}

HHMCL_OPENAL_EXPORT void alAuxiliaryEffectSlotfv(ALuint effectslot, ALenum param,
                                                 const ALfloat *pflValues) {
    if (pflValues == nullptr) {
        SetAlError(AL_INVALID_VALUE);
        return;
    }
    alAuxiliaryEffectSlotf(effectslot, param, pflValues[0]);
}

HHMCL_OPENAL_EXPORT void alGetAuxiliaryEffectSloti(ALuint effectslot, ALenum param,
                                                   ALint *piValue) {
    if (piValue == nullptr) {
        SetAlError(AL_INVALID_VALUE);
        return;
    }
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    const auto it = gAuxiliarySlots.find(effectslot);
    if (it == gAuxiliarySlots.end()) {
        SetAlError(AL_INVALID_NAME);
        *piValue = 0;
        return;
    }
    if (param == AL_EFFECTSLOT_EFFECT) {
        *piValue = it->second.effect;
    } else if (param == AL_EFFECTSLOT_AUXILIARY_SEND_AUTO) {
        *piValue = it->second.auxiliarySendAuto;
    } else {
        *piValue = 0;
    }
}

HHMCL_OPENAL_EXPORT void alGetAuxiliaryEffectSlotiv(ALuint effectslot, ALenum param,
                                                    ALint *piValues) {
    if (piValues == nullptr) {
        SetAlError(AL_INVALID_VALUE);
        return;
    }
    alGetAuxiliaryEffectSloti(effectslot, param, piValues);
}

HHMCL_OPENAL_EXPORT void alGetAuxiliaryEffectSlotf(ALuint effectslot, ALenum param,
                                                   ALfloat *pflValue) {
    if (pflValue == nullptr) {
        SetAlError(AL_INVALID_VALUE);
        return;
    }
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    const auto it = gAuxiliarySlots.find(effectslot);
    if (it == gAuxiliarySlots.end()) {
        SetAlError(AL_INVALID_NAME);
        *pflValue = 0.0f;
        return;
    }
    *pflValue = param == AL_EFFECTSLOT_GAIN ? it->second.gain : 0.0f;
}

HHMCL_OPENAL_EXPORT void alGetAuxiliaryEffectSlotfv(ALuint effectslot, ALenum param,
                                                    ALfloat *pflValues) {
    if (pflValues == nullptr) {
        SetAlError(AL_INVALID_VALUE);
        return;
    }
    alGetAuxiliaryEffectSlotf(effectslot, param, pflValues);
}

HHMCL_OPENAL_EXPORT void alGenEffects(ALsizei n, ALuint *effects) {
    if (n < 0 || (n > 0 && effects == nullptr)) {
        SetAlError(AL_INVALID_VALUE);
        return;
    }
    if (n == 0) {
        return;
    }
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    GenerateIds(n, effects, gNextEffect, gEffects);
}

HHMCL_OPENAL_EXPORT void alDeleteEffects(ALsizei n, const ALuint *effects) {
    if (n < 0 || (n > 0 && effects == nullptr)) {
        SetAlError(AL_INVALID_VALUE);
        return;
    }
    if (n == 0) {
        return;
    }
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    if (!ValidateIds(n, effects, gEffects)) {
        SetAlError(AL_INVALID_NAME);
        return;
    }
    EraseIds(n, effects, gEffects);
}

HHMCL_OPENAL_EXPORT ALboolean alIsEffect(ALuint effect) {
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    return gEffects.find(effect) != gEffects.end() ? AL_TRUE : AL_FALSE;
}

HHMCL_OPENAL_EXPORT void alEffecti(ALuint effect, ALenum param, ALint iValue) {
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    const auto it = gEffects.find(effect);
    if (it == gEffects.end()) {
        SetAlError(AL_INVALID_NAME);
        return;
    }
    if (param == AL_EFFECT_TYPE) {
        it->second.type = iValue;
    }
}

HHMCL_OPENAL_EXPORT void alEffectiv(ALuint effect, ALenum param, const ALint *piValues) {
    if (piValues == nullptr) {
        SetAlError(AL_INVALID_VALUE);
        return;
    }
    alEffecti(effect, param, piValues[0]);
}

HHMCL_OPENAL_EXPORT void alEffectf(ALuint effect, ALenum /*param*/, ALfloat /*flValue*/) {
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    if (gEffects.find(effect) == gEffects.end()) {
        SetAlError(AL_INVALID_NAME);
    }
}

HHMCL_OPENAL_EXPORT void alEffectfv(ALuint effect, ALenum /*param*/, const ALfloat * /*pflValues*/) {
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    if (gEffects.find(effect) == gEffects.end()) {
        SetAlError(AL_INVALID_NAME);
    }
}

HHMCL_OPENAL_EXPORT void alGetEffecti(ALuint effect, ALenum param, ALint *piValue) {
    if (piValue == nullptr) {
        SetAlError(AL_INVALID_VALUE);
        return;
    }
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    const auto it = gEffects.find(effect);
    if (it == gEffects.end()) {
        SetAlError(AL_INVALID_NAME);
        *piValue = 0;
        return;
    }
    *piValue = param == AL_EFFECT_TYPE ? it->second.type : 0;
}

HHMCL_OPENAL_EXPORT void alGetEffectiv(ALuint effect, ALenum param, ALint *piValues) {
    if (piValues == nullptr) {
        SetAlError(AL_INVALID_VALUE);
        return;
    }
    alGetEffecti(effect, param, piValues);
}

HHMCL_OPENAL_EXPORT void alGetEffectf(ALuint effect, ALenum /*param*/, ALfloat *pflValue) {
    if (pflValue == nullptr) {
        SetAlError(AL_INVALID_VALUE);
        return;
    }
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    if (gEffects.find(effect) == gEffects.end()) {
        SetAlError(AL_INVALID_NAME);
    }
    *pflValue = 0.0f;
}

HHMCL_OPENAL_EXPORT void alGetEffectfv(ALuint effect, ALenum /*param*/, ALfloat *pflValues) {
    if (pflValues == nullptr) {
        SetAlError(AL_INVALID_VALUE);
        return;
    }
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    if (gEffects.find(effect) == gEffects.end()) {
        SetAlError(AL_INVALID_NAME);
    }
    pflValues[0] = 0.0f;
}

HHMCL_OPENAL_EXPORT void alGenFilters(ALsizei n, ALuint *filters) {
    if (n < 0 || (n > 0 && filters == nullptr)) {
        SetAlError(AL_INVALID_VALUE);
        return;
    }
    if (n == 0) {
        return;
    }
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    GenerateIds(n, filters, gNextFilter, gFilters);
}

HHMCL_OPENAL_EXPORT void alDeleteFilters(ALsizei n, const ALuint *filters) {
    if (n < 0 || (n > 0 && filters == nullptr)) {
        SetAlError(AL_INVALID_VALUE);
        return;
    }
    if (n == 0) {
        return;
    }
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    if (!ValidateIds(n, filters, gFilters)) {
        SetAlError(AL_INVALID_NAME);
        return;
    }
    EraseIds(n, filters, gFilters);
}

HHMCL_OPENAL_EXPORT ALboolean alIsFilter(ALuint filter) {
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    return gFilters.find(filter) != gFilters.end() ? AL_TRUE : AL_FALSE;
}

HHMCL_OPENAL_EXPORT void alFilteri(ALuint filter, ALenum param, ALint iValue) {
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    const auto it = gFilters.find(filter);
    if (it == gFilters.end()) {
        SetAlError(AL_INVALID_NAME);
        return;
    }
    if (param == AL_FILTER_TYPE) {
        it->second.type = iValue;
    }
}

HHMCL_OPENAL_EXPORT void alFilteriv(ALuint filter, ALenum param, const ALint *piValues) {
    if (piValues == nullptr) {
        SetAlError(AL_INVALID_VALUE);
        return;
    }
    alFilteri(filter, param, piValues[0]);
}

HHMCL_OPENAL_EXPORT void alFilterf(ALuint filter, ALenum /*param*/, ALfloat /*flValue*/) {
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    if (gFilters.find(filter) == gFilters.end()) {
        SetAlError(AL_INVALID_NAME);
    }
}

HHMCL_OPENAL_EXPORT void alFilterfv(ALuint filter, ALenum /*param*/, const ALfloat * /*pflValues*/) {
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    if (gFilters.find(filter) == gFilters.end()) {
        SetAlError(AL_INVALID_NAME);
    }
}

HHMCL_OPENAL_EXPORT void alGetFilteri(ALuint filter, ALenum param, ALint *piValue) {
    if (piValue == nullptr) {
        SetAlError(AL_INVALID_VALUE);
        return;
    }
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    const auto it = gFilters.find(filter);
    if (it == gFilters.end()) {
        SetAlError(AL_INVALID_NAME);
        *piValue = 0;
        return;
    }
    *piValue = param == AL_FILTER_TYPE ? it->second.type : 0;
}

HHMCL_OPENAL_EXPORT void alGetFilteriv(ALuint filter, ALenum param, ALint *piValues) {
    if (piValues == nullptr) {
        SetAlError(AL_INVALID_VALUE);
        return;
    }
    alGetFilteri(filter, param, piValues);
}

HHMCL_OPENAL_EXPORT void alGetFilterf(ALuint filter, ALenum /*param*/, ALfloat *pflValue) {
    if (pflValue == nullptr) {
        SetAlError(AL_INVALID_VALUE);
        return;
    }
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    if (gFilters.find(filter) == gFilters.end()) {
        SetAlError(AL_INVALID_NAME);
    }
    *pflValue = 0.0f;
}

HHMCL_OPENAL_EXPORT void alGetFilterfv(ALuint filter, ALenum /*param*/, ALfloat *pflValues) {
    if (pflValues == nullptr) {
        SetAlError(AL_INVALID_VALUE);
        return;
    }
    std::lock_guard<std::mutex> lock(gOpenAlMutex);
    if (gFilters.find(filter) == gFilters.end()) {
        SetAlError(AL_INVALID_NAME);
    }
    pflValues[0] = 0.0f;
}

/* ------------------------------------------------------------------------- */
/* EFX Direct entry points required when ALC_EXT_EFX is advertised            */
/* ------------------------------------------------------------------------- */

HHMCL_OPENAL_EXPORT void alGenEffectsDirect(ALCcontext * /*context*/, ALsizei n, ALuint *effects) { alGenEffects(n, effects); }
HHMCL_OPENAL_EXPORT void alDeleteEffectsDirect(ALCcontext * /*context*/, ALsizei n, const ALuint *effects) { alDeleteEffects(n, effects); }
HHMCL_OPENAL_EXPORT ALboolean alIsEffectDirect(ALCcontext * /*context*/, ALuint effect) { return alIsEffect(effect); }
HHMCL_OPENAL_EXPORT void alEffectiDirect(ALCcontext * /*context*/, ALuint effect, ALenum param, ALint value) { alEffecti(effect, param, value); }
HHMCL_OPENAL_EXPORT void alEffectivDirect(ALCcontext * /*context*/, ALuint effect, ALenum param, const ALint *values) { alEffectiv(effect, param, values); }
HHMCL_OPENAL_EXPORT void alEffectfDirect(ALCcontext * /*context*/, ALuint effect, ALenum param, ALfloat value) { alEffectf(effect, param, value); }
HHMCL_OPENAL_EXPORT void alEffectfvDirect(ALCcontext * /*context*/, ALuint effect, ALenum param, const ALfloat *values) { alEffectfv(effect, param, values); }
HHMCL_OPENAL_EXPORT void alGetEffectiDirect(ALCcontext * /*context*/, ALuint effect, ALenum param, ALint *value) { alGetEffecti(effect, param, value); }
HHMCL_OPENAL_EXPORT void alGetEffectivDirect(ALCcontext * /*context*/, ALuint effect, ALenum param, ALint *values) { alGetEffectiv(effect, param, values); }
HHMCL_OPENAL_EXPORT void alGetEffectfDirect(ALCcontext * /*context*/, ALuint effect, ALenum param, ALfloat *value) { alGetEffectf(effect, param, value); }
HHMCL_OPENAL_EXPORT void alGetEffectfvDirect(ALCcontext * /*context*/, ALuint effect, ALenum param, ALfloat *values) { alGetEffectfv(effect, param, values); }

HHMCL_OPENAL_EXPORT void alGenFiltersDirect(ALCcontext * /*context*/, ALsizei n, ALuint *filters) { alGenFilters(n, filters); }
HHMCL_OPENAL_EXPORT void alDeleteFiltersDirect(ALCcontext * /*context*/, ALsizei n, const ALuint *filters) { alDeleteFilters(n, filters); }
HHMCL_OPENAL_EXPORT ALboolean alIsFilterDirect(ALCcontext * /*context*/, ALuint filter) { return alIsFilter(filter); }
HHMCL_OPENAL_EXPORT void alFilteriDirect(ALCcontext * /*context*/, ALuint filter, ALenum param, ALint value) { alFilteri(filter, param, value); }
HHMCL_OPENAL_EXPORT void alFilterivDirect(ALCcontext * /*context*/, ALuint filter, ALenum param, const ALint *values) { alFilteriv(filter, param, values); }
HHMCL_OPENAL_EXPORT void alFilterfDirect(ALCcontext * /*context*/, ALuint filter, ALenum param, ALfloat value) { alFilterf(filter, param, value); }
HHMCL_OPENAL_EXPORT void alFilterfvDirect(ALCcontext * /*context*/, ALuint filter, ALenum param, const ALfloat *values) { alFilterfv(filter, param, values); }
HHMCL_OPENAL_EXPORT void alGetFilteriDirect(ALCcontext * /*context*/, ALuint filter, ALenum param, ALint *value) { alGetFilteri(filter, param, value); }
HHMCL_OPENAL_EXPORT void alGetFilterivDirect(ALCcontext * /*context*/, ALuint filter, ALenum param, ALint *values) { alGetFilteriv(filter, param, values); }
HHMCL_OPENAL_EXPORT void alGetFilterfDirect(ALCcontext * /*context*/, ALuint filter, ALenum param, ALfloat *value) { alGetFilterf(filter, param, value); }
HHMCL_OPENAL_EXPORT void alGetFilterfvDirect(ALCcontext * /*context*/, ALuint filter, ALenum param, ALfloat *values) { alGetFilterfv(filter, param, values); }

HHMCL_OPENAL_EXPORT void alGenAuxiliaryEffectSlotsDirect(ALCcontext * /*context*/, ALsizei n, ALuint *effectslots) { alGenAuxiliaryEffectSlots(n, effectslots); }
HHMCL_OPENAL_EXPORT void alDeleteAuxiliaryEffectSlotsDirect(ALCcontext * /*context*/, ALsizei n, const ALuint *effectslots) { alDeleteAuxiliaryEffectSlots(n, effectslots); }
HHMCL_OPENAL_EXPORT ALboolean alIsAuxiliaryEffectSlotDirect(ALCcontext * /*context*/, ALuint effectslot) { return alIsAuxiliaryEffectSlot(effectslot); }
HHMCL_OPENAL_EXPORT void alAuxiliaryEffectSlotiDirect(ALCcontext * /*context*/, ALuint effectslot, ALenum param, ALint value) { alAuxiliaryEffectSloti(effectslot, param, value); }
HHMCL_OPENAL_EXPORT void alAuxiliaryEffectSlotivDirect(ALCcontext * /*context*/, ALuint effectslot, ALenum param, const ALint *values) { alAuxiliaryEffectSlotiv(effectslot, param, values); }
HHMCL_OPENAL_EXPORT void alAuxiliaryEffectSlotfDirect(ALCcontext * /*context*/, ALuint effectslot, ALenum param, ALfloat value) { alAuxiliaryEffectSlotf(effectslot, param, value); }
HHMCL_OPENAL_EXPORT void alAuxiliaryEffectSlotfvDirect(ALCcontext * /*context*/, ALuint effectslot, ALenum param, const ALfloat *values) { alAuxiliaryEffectSlotfv(effectslot, param, values); }
HHMCL_OPENAL_EXPORT void alGetAuxiliaryEffectSlotiDirect(ALCcontext * /*context*/, ALuint effectslot, ALenum param, ALint *value) { alGetAuxiliaryEffectSloti(effectslot, param, value); }
HHMCL_OPENAL_EXPORT void alGetAuxiliaryEffectSlotivDirect(ALCcontext * /*context*/, ALuint effectslot, ALenum param, ALint *values) { alGetAuxiliaryEffectSlotiv(effectslot, param, values); }
HHMCL_OPENAL_EXPORT void alGetAuxiliaryEffectSlotfDirect(ALCcontext * /*context*/, ALuint effectslot, ALenum param, ALfloat *value) { alGetAuxiliaryEffectSlotf(effectslot, param, value); }
HHMCL_OPENAL_EXPORT void alGetAuxiliaryEffectSlotfvDirect(ALCcontext * /*context*/, ALuint effectslot, ALenum param, ALfloat *values) { alGetAuxiliaryEffectSlotfv(effectslot, param, values); }
