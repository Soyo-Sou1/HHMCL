#include "jvm_launcher.h"
#include "xcomponent_bridge.h"
#include "ohos_fg_bridge_abi.h"
#include "include/jni.h"
#include "jvmti.h"
#include "hilog/log.h"

#include <algorithm>
#include <atomic>
#include <cerrno>
#include <cctype>
#include <cmath>
#include <cstdarg>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <dirent.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <fstream>
#include <mutex>
#include <pthread.h>
#include <signal.h>
#include <sstream>
#include <sys/stat.h>
#include <unistd.h>

#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0x3200
#define LOG_TAG "HHMCLJvm"

// OpenJDK OHOS builds query dlsym(RTLD_DEFAULT, "amcl_jvm_is_embedded") inside
// os::init_system_properties_values(). Only when this symbol resolves globally
// and returns 1 will HotSpot honor getenv("JAVA_HOME") and
// getenv("SUN_BOOT_LIBRARY_PATH") instead of deriving java_home from
// dladdr(libjvm.so) (which points to /data/storage/el1/bundle without lib/modules).
extern "C" __attribute__((visibility("default"))) __attribute__((used))
int amcl_jvm_is_embedded(void) {
    return 1;
}

HhmclFgBridgeBlock *GetFgBridgeBlock() {
    static HhmclFgBridgeBlock block;
    static std::once_flag once;
    std::call_once(once, []() {
        block.magic = HHMCL_FG_BRIDGE_MAGIC;
        block.version = HHMCL_FG_BRIDGE_VERSION;
        block.requestedMode.store(0, std::memory_order_relaxed);
        block.activeMode.store(0, std::memory_order_relaxed);
        block.active.store(0, std::memory_order_relaxed);
        block.lastError.store(0, std::memory_order_relaxed);
        block.hasCamera.store(0, std::memory_order_relaxed);
        block.realFrames.store(0, std::memory_order_relaxed);
        block.generatedFrames.store(0, std::memory_order_relaxed);
        block.width.store(0, std::memory_order_relaxed);
        block.height.store(0, std::memory_order_relaxed);
        block.nativeFps.store(0, std::memory_order_relaxed);
        block.outputFps.store(0, std::memory_order_relaxed);
        block.lastPresentSteadyMs.store(0, std::memory_order_relaxed);
    });
    return &block;
}

namespace hmcl_runtime {

// ============================================================================
// Shared log buffer & JSON helpers
// ============================================================================

namespace {

std::mutex gLogMutex;
std::deque<std::string> gLogQueue;
uint64_t gTotalLogLines = 0;
constexpr size_t kMaxBufferedLogs = 2000;

std::mutex gStateMutex;
GameRunState gRunState = GameRunState::IDLE;
int32_t gExitCode = 0;
std::string gSessionId;
std::string gVersionId;
std::string gLastError;
std::atomic<uint64_t> gSessionCounter{0};
std::atomic<bool> gStopRequested{false};

JavaVM *gCreatedJvm = nullptr;
static std::atomic<bool> gHasCreatedJvm{false};
std::atomic<bool> gStdioRedirected{false};
int gStdioPipeReadFd = -1;
std::mutex gJvmOutputFileMutex;
int gJvmOutputFileFd = -1;
std::atomic<bool> gJvmCreateInProgress{false};

struct ThreadPayload {
    ParsedLaunchSpec spec;
    std::string sessionId;
};

bool FileExists(const std::string &path) {
    struct stat st{};
    return !path.empty() && stat(path.c_str(), &st) == 0 && S_ISREG(st.st_mode);
}

bool DirExists(const std::string &path) {
    struct stat st{};
    return !path.empty() && stat(path.c_str(), &st) == 0 && S_ISDIR(st.st_mode);
}

std::string JoinPath(const std::string &a, const std::string &b) {
    if (a.empty()) return b;
    if (a.back() == '/') return a + b;
    return a + "/" + b;
}

constexpr const char *kBundleNativeRoot = "/data/storage/el1/bundle";

// ============================================================================
// Minimal, strict RFC-8259 JSON parser tailored for LaunchSpec
// ============================================================================

class MiniJsonParser {
public:
    explicit MiniJsonParser(const std::string &src) : s_(src), pos_(0) {}

    bool ParseLaunchSpec(ParsedLaunchSpec &out, std::string &errOut) {
        SkipWs();
        if (!Consume('{')) {
            errOut = "LaunchSpec JSON 必须以 '{' 开头";
            return false;
        }
        SkipWs();
        if (Peek() == '}') {
            pos_++;
            return true;
        }
        while (pos_ < s_.size()) {
            SkipWs();
            std::string key;
            if (!ParseString(key)) {
                errOut = "解析 LaunchSpec 键名失败";
                return false;
            }
            SkipWs();
            if (!Consume(':')) {
                errOut = "缺少冒号分隔符";
                return false;
            }
            SkipWs();
            if (key == "versionId") {
                if (!ParseString(out.versionId)) return Fail(errOut, key);
            } else if (key == "minecraftVersion") {
                if (!ParseString(out.minecraftVersion)) return Fail(errOut, key);
            } else if (key == "gameDir") {
                if (!ParseString(out.gameDir)) return Fail(errOut, key);
            } else if (key == "assetsDir") {
                if (!ParseString(out.assetsDir)) return Fail(errOut, key);
            } else if (key == "nativesDir") {
                if (!ParseString(out.nativesDir)) return Fail(errOut, key);
            } else if (key == "javaHome") {
                if (!ParseString(out.javaHome)) return Fail(errOut, key);
            } else if (key == "requiredJavaMajor") {
                if (!ParseInt32(out.requiredJavaMajor)) return Fail(errOut, key);
            } else if (key == "renderer") {
                if (!ParseString(out.renderer)) return Fail(errOut, key);
            } else if (key == "resolutionScale") {
                if (!ParseDouble(out.resolutionScale)) return Fail(errOut, key);
            } else if (key == "mainClass") {
                if (!ParseString(out.mainClass)) return Fail(errOut, key);
            } else if (key == "classpath") {
                if (!ParseStringArray(out.classpath)) return Fail(errOut, key);
            } else if (key == "jvmArgs") {
                if (!ParseStringArray(out.jvmArgs)) return Fail(errOut, key);
            } else if (key == "gameArgs") {
                if (!ParseStringArray(out.gameArgs)) return Fail(errOut, key);
            } else if (key == "env") {
                if (!ParseStringMap(out.env)) return Fail(errOut, key);
            } else {
                if (!SkipValue()) {
                    errOut = "跳过未知字段失败: " + key;
                    return false;
                }
            }
            SkipWs();
            if (Consume(',')) {
                continue;
            }
            if (Consume('}')) {
                return true;
            }
            errOut = "JSON 对象缺少 ',' 或 '}'";
            return false;
        }
        errOut = "JSON 对象未正常闭合";
        return false;
    }

private:
    const std::string &s_;
    size_t pos_;

    bool Fail(std::string &errOut, const std::string &key) {
        errOut = "字段格式无效: " + key;
        return false;
    }

    char Peek() const {
        return pos_ < s_.size() ? s_[pos_] : '\0';
    }

    void SkipWs() {
        while (pos_ < s_.size() && std::isspace(static_cast<unsigned char>(s_[pos_]))) {
            pos_++;
        }
    }

    bool Consume(char ch) {
        if (pos_ < s_.size() && s_[pos_] == ch) {
            pos_++;
            return true;
        }
        return false;
    }

    bool ParseString(std::string &out) {
        SkipWs();
        if (!Consume('"')) return false;
        out.clear();
        while (pos_ < s_.size()) {
            char c = s_[pos_++];
            if (c == '"') return true;
            if (c == '\\') {
                if (pos_ >= s_.size()) return false;
                char esc = s_[pos_++];
                switch (esc) {
                    case '"': out.push_back('"'); break;
                    case '\\': out.push_back('\\'); break;
                    case '/': out.push_back('/'); break;
                    case 'b': out.push_back('\b'); break;
                    case 'f': out.push_back('\f'); break;
                    case 'n': out.push_back('\n'); break;
                    case 'r': out.push_back('\r'); break;
                    case 't': out.push_back('\t'); break;
                    case 'u': {
                        if (pos_ + 4 > s_.size()) return false;
                        unsigned int code = 0;
                        for (int i = 0; i < 4; ++i) {
                            char h = s_[pos_++];
                            code <<= 4;
                            if (h >= '0' && h <= '9') code |= static_cast<unsigned int>(h - '0');
                            else if (h >= 'a' && h <= 'f') code |= static_cast<unsigned int>(h - 'a' + 10);
                            else if (h >= 'A' && h <= 'F') code |= static_cast<unsigned int>(h - 'A' + 10);
                            else return false;
                        }
                        if (code <= 0x7F) {
                            out.push_back(static_cast<char>(code));
                        } else if (code <= 0x7FF) {
                            out.push_back(static_cast<char>(0xC0 | ((code >> 6) & 0x1F)));
                            out.push_back(static_cast<char>(0x80 | (code & 0x3F)));
                        } else {
                            out.push_back(static_cast<char>(0xE0 | ((code >> 12) & 0x0F)));
                            out.push_back(static_cast<char>(0x80 | ((code >> 6) & 0x3F)));
                            out.push_back(static_cast<char>(0x80 | (code & 0x3F)));
                        }
                        break;
                    }
                    default:
                        out.push_back(esc);
                        break;
                }
            } else {
                out.push_back(c);
            }
        }
        return false;
    }

    bool ParseStringArray(std::vector<std::string> &out) {
        SkipWs();
        if (!Consume('[')) return false;
        out.clear();
        SkipWs();
        if (Consume(']')) return true;
        while (pos_ < s_.size()) {
            std::string item;
            if (!ParseString(item)) return false;
            out.push_back(item);
            SkipWs();
            if (Consume(',')) continue;
            if (Consume(']')) return true;
            return false;
        }
        return false;
    }

    bool ParseInt32(int32_t &out) {
        SkipWs();
        bool negative = false;
        if (Consume('-')) {
            negative = true;
        }
        if (pos_ >= s_.size() || !std::isdigit(static_cast<unsigned char>(s_[pos_]))) {
            return false;
        }
        int64_t value = 0;
        while (pos_ < s_.size() && std::isdigit(static_cast<unsigned char>(s_[pos_]))) {
            value = value * 10 + static_cast<int64_t>(s_[pos_] - '0');
            pos_++;
            if (value > 1000000) {
                return false;
            }
        }
        out = static_cast<int32_t>(negative ? -value : value);
        return true;
    }

    bool ParseDouble(double &out) {
        SkipWs();
        const char *begin = s_.c_str() + pos_;
        char *end = nullptr;
        errno = 0;
        const double value = std::strtod(begin, &end);
        if (end == begin || !std::isfinite(value)) {
            return false;
        }
        pos_ += static_cast<size_t>(end - begin);
        out = value;
        return true;
    }

    bool ParseStringMap(std::vector<std::pair<std::string, std::string>> &out) {
        SkipWs();
        if (!Consume('{')) return false;
        out.clear();
        SkipWs();
        if (Consume('}')) return true;
        while (pos_ < s_.size()) {
            std::string k;
            std::string v;
            if (!ParseString(k)) return false;
            SkipWs();
            if (!Consume(':')) return false;
            if (!ParseString(v)) return false;
            out.emplace_back(k, v);
            SkipWs();
            if (Consume(',')) continue;
            if (Consume('}')) return true;
            return false;
        }
        return false;
    }

    bool SkipValue() {
        SkipWs();
        char c = Peek();
        if (c == '"') {
            std::string tmp;
            return ParseString(tmp);
        }
        if (c == '{') {
            pos_++;
            SkipWs();
            if (Consume('}')) return true;
            while (pos_ < s_.size()) {
                std::string k;
                if (!ParseString(k)) return false;
                SkipWs();
                if (!Consume(':')) return false;
                if (!SkipValue()) return false;
                SkipWs();
                if (Consume(',')) continue;
                if (Consume('}')) return true;
                return false;
            }
            return false;
        }
        if (c == '[') {
            pos_++;
            SkipWs();
            if (Consume(']')) return true;
            while (pos_ < s_.size()) {
                if (!SkipValue()) return false;
                SkipWs();
                if (Consume(',')) continue;
                if (Consume(']')) return true;
                return false;
            }
            return false;
        }
        if (s_.compare(pos_, 4, "true") == 0) { pos_ += 4; return true; }
        if (s_.compare(pos_, 5, "false") == 0) { pos_ += 5; return true; }
        if (s_.compare(pos_, 4, "null") == 0) { pos_ += 4; return true; }
        if (c == '-' || std::isdigit(static_cast<unsigned char>(c))) {
            if (c == '-') pos_++;
            while (pos_ < s_.size() && (std::isdigit(static_cast<unsigned char>(s_[pos_])) ||
                   s_[pos_] == '.' || s_[pos_] == 'e' || s_[pos_] == 'E' ||
                   s_[pos_] == '+' || s_[pos_] == '-')) {
                pos_++;
            }
            return true;
        }
        return false;
    }
};

int32_t ParseJavaMajorPrefix(const std::string &text) {
    size_t i = 0;
    while (i < text.size() && std::isspace(static_cast<unsigned char>(text[i]))) {
        i++;
    }
    if (i + 1 < text.size() && text[i] == '1' && text[i + 1] == '.') {
        i += 2;
    }
    if (i >= text.size() || !std::isdigit(static_cast<unsigned char>(text[i]))) {
        return 0;
    }
    int32_t value = 0;
    while (i < text.size() && std::isdigit(static_cast<unsigned char>(text[i]))) {
        value = value * 10 + static_cast<int32_t>(text[i] - '0');
        i++;
        if (value > 999) {
            return 0;
        }
    }
    return value;
}

int32_t InferJavaMajorFromJavaHome(const std::string &javaHome) {
    // The runtime installer keeps the sandbox data files under
    // files/runtimes/jdk<major>-...; the release file is the most reliable source.
    std::ifstream releaseFile(JoinPath(javaHome, "release"));
    if (releaseFile.is_open()) {
        std::string line;
        while (std::getline(releaseFile, line)) {
            if (line.rfind("JAVA_VERSION=", 0) != 0) {
                continue;
            }
            std::string value = line.substr(std::strlen("JAVA_VERSION="));
            size_t first = value.find_first_not_of(" \t\r\n");
            size_t last = value.find_last_not_of(" \t\r\n");
            if (first == std::string::npos || last == std::string::npos || first > last) {
                continue;
            }
            value = value.substr(first, last - first + 1);
            if (value.size() >= 2 &&
                ((value.front() == '"' && value.back() == '"') ||
                 (value.front() == '\'' && value.back() == '\''))) {
                value = value.substr(1, value.size() - 2);
            }
            const int32_t major = ParseJavaMajorPrefix(value);
            if (major >= 8) {
                return major;
            }
        }
    }

    std::string lower = javaHome;
    for (char &c : lower) {
        c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
    }
    for (size_t i = 0; i < lower.size(); ++i) {
        size_t prefixLength = 0;
        if (lower.compare(i, 7, "runtime_jdk") == 0) {
            prefixLength = 7;
        } else if (lower.compare(i, 3, "jdk") == 0) {
            prefixLength = 3;
        } else if (lower.compare(i, 4, "java") == 0) {
            prefixLength = 4;
        }
        if (prefixLength == 0) {
            continue;
        }
        size_t p = i + prefixLength;
        if (p < lower.size() && (lower[p] == '-' || lower[p] == '_')) {
            p++;
        }
        if (p >= lower.size() || !std::isdigit(static_cast<unsigned char>(lower[p]))) {
            continue;
        }
        int32_t value = 0;
        while (p < lower.size() && std::isdigit(static_cast<unsigned char>(lower[p]))) {
            value = value * 10 + static_cast<int32_t>(lower[p] - '0');
            p++;
        }
        if (value >= 8) {
            return value;
        }
    }
    return 0;
}

// Only signed native-library directories below /data/storage/el1/bundle are
// probed. Unsigned .so files inside the sandbox files/runtimes tree are never
// passed to dlopen: HarmonyOS rejects those loads at runtime.
std::string LocateLibJvm(int32_t requiredJavaMajor, std::string &signedLibDirOut) {
    signedLibDirOut.clear();
    std::vector<std::string> candidateDirs;
    if (requiredJavaMajor > 0) {
        candidateDirs.push_back(std::string(kBundleNativeRoot) + "/runtime_jdk" +
                                std::to_string(requiredJavaMajor) + "/libs/arm64");
    }
    candidateDirs.push_back(std::string(kBundleNativeRoot) + "/libs/arm64");

    for (const auto &dir : candidateDirs) {
        const std::string libJvmPath = JoinPath(dir, "libjvm.so");
        if (FileExists(libJvmPath)) {
            signedLibDirOut = dir;
            return libJvmPath;
        }
    }
    return "";
}

std::vector<std::string> ListInstalledRuntimeHsps() {
    std::vector<std::string> names;
    DIR *bundleDir = opendir(kBundleNativeRoot);
    if (bundleDir == nullptr) {
        return names;
    }
    struct dirent *entry = nullptr;
    while ((entry = readdir(bundleDir)) != nullptr) {
        const std::string name = entry->d_name;
        if (name.rfind("runtime_jdk", 0) != 0) {
            continue;
        }
        const std::string libDir = std::string(kBundleNativeRoot) + "/" + name + "/libs/arm64";
        if (FileExists(JoinPath(libDir, "libjvm.so"))) {
            names.push_back(name);
        }
    }
    closedir(bundleDir);
    std::sort(names.begin(), names.end());
    return names;
}

void DumpJavaException(JNIEnv *env) {
    if (env == nullptr || !env->ExceptionCheck()) {
        return;
    }
    jthrowable exc = env->ExceptionOccurred();
    env->ExceptionClear();
    if (exc == nullptr) {
        return;
    }
    jclass swCls = env->FindClass("java/io/StringWriter");
    jclass pwCls = env->FindClass("java/io/PrintWriter");
    jclass thCls = env->FindClass("java/lang/Throwable");
    if (swCls != nullptr && pwCls != nullptr && thCls != nullptr) {
        jmethodID swInit = env->GetMethodID(swCls, "<init>", "()V");
        jmethodID pwInit = env->GetMethodID(pwCls, "<init>", "(Ljava/io/Writer;)V");
        jmethodID printSt = env->GetMethodID(thCls, "printStackTrace", "(Ljava/io/PrintWriter;)V");
        jmethodID swToStr = env->GetMethodID(swCls, "toString", "()Ljava/lang/String;");
        if (swInit && pwInit && printSt && swToStr) {
            jobject sw = env->NewObject(swCls, swInit);
            jobject pw = env->NewObject(pwCls, pwInit, sw);
            if (sw && pw) {
                env->CallVoidMethod(exc, printSt, pw);
                auto jstr = static_cast<jstring>(env->CallObjectMethod(sw, swToStr));
                if (jstr != nullptr) {
                    const char *utf = env->GetStringUTFChars(jstr, nullptr);
                    if (utf != nullptr) {
                        std::istringstream iss(utf);
                        std::string line;
                        while (std::getline(iss, line)) {
                            if (!line.empty() && line.back() == '\r') line.pop_back();
                            AppendGameLogLine("[Java/Exception] " + line);
                        }
                        env->ReleaseStringUTFChars(jstr, utf);
                    }
                    env->DeleteLocalRef(jstr);
                }
                env->DeleteLocalRef(pw);
                env->DeleteLocalRef(sw);
                env->DeleteLocalRef(exc);
                return;
            }
        }
    }
    AppendGameLogLine("[Java/Exception] 发生未捕获 Java 异常（无法展开详细堆栈）");
    env->DeleteLocalRef(exc);
}

void SetRunState(GameRunState state, int32_t exitCode, const std::string &err) {
    std::lock_guard<std::mutex> lock(gStateMutex);
    gRunState = state;
    gExitCode = exitCode;
    if (!err.empty()) {
        gLastError = err;
    }
}

// ---------------------------------------------------------------------------
// Synchronous JVM output file (last_jvm_output.log)
// ---------------------------------------------------------------------------

bool OpenJvmOutputLogFile(const std::string &gameDir, std::string &pathOut, int &errorOut) {
    pathOut = gameDir.empty() ? std::string("last_jvm_output.log")
                              : JoinPath(gameDir, "last_jvm_output.log");
    errorOut = 0;
    std::lock_guard<std::mutex> lock(gJvmOutputFileMutex);
    if (gJvmOutputFileFd >= 0) {
        close(gJvmOutputFileFd);
        gJvmOutputFileFd = -1;
    }
    gJvmOutputFileFd = open(pathOut.c_str(), O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (gJvmOutputFileFd < 0) {
        errorOut = errno;
        return false;
    }
    return true;
}

void WriteJvmOutputRaw(const char *data, size_t length) {
    if (data == nullptr || length == 0) {
        return;
    }
    std::lock_guard<std::mutex> lock(gJvmOutputFileMutex);
    if (gJvmOutputFileFd < 0) {
        return;
    }
    size_t written = 0;
    while (written < length) {
        const ssize_t n = write(gJvmOutputFileFd, data + written, length - written);
        if (n < 0) {
            if (errno == EINTR) {
                continue;
            }
            break;
        }
        if (n == 0) {
            break;
        }
        written += static_cast<size_t>(n);
    }
    if (written > 0) {
        fsync(gJvmOutputFileFd);
    }
}

void AppendDurableHookError(const std::string &line) {
    std::string output = line;
    output.push_back('\n');
    WriteJvmOutputRaw(output.data(), output.size());
    OH_LOG_ERROR(LOG_APP, "%{public}s", line.c_str());
    AppendGameLogLine(line, false);
}

// ---------------------------------------------------------------------------
// HarmonyOS 7 HotSpot initialization hardening
// ---------------------------------------------------------------------------

bool HasUserOptionPrefix(const std::vector<std::string> &args, const std::string &prefix) {
    for (const auto &arg : args) {
        if (arg.rfind(prefix, 0) == 0) {
            return true;
        }
    }
    return false;
}

bool HasBooleanUserFlag(const std::vector<std::string> &args, const std::string &flagName) {
    return HasUserOptionPrefix(args, "-XX:+" + flagName) ||
           HasUserOptionPrefix(args, "-XX:-" + flagName);
}

bool HasUserGcSelection(const std::vector<std::string> &args) {
    for (const auto &arg : args) {
        if ((arg.rfind("-XX:+Use", 0) == 0 || arg.rfind("-XX:-Use", 0) == 0) &&
            arg.size() >= 2 && arg.compare(arg.size() - 2, 2, "GC") == 0) {
            return true;
        }
    }
    return false;
}

void AppendHarmonyOSHotSpotOptions(const ParsedLaunchSpec &spec,
                                   std::vector<std::string> &optionStrings) {
    if (!HasBooleanUserFlag(spec.jvmArgs, "UnlockExperimentalVMOptions")) {
        optionStrings.push_back("-XX:+UnlockExperimentalVMOptions");
    }
    if (!HasBooleanUserFlag(spec.jvmArgs, "UnlockDiagnosticVMOptions")) {
        optionStrings.push_back("-XX:+UnlockDiagnosticVMOptions");
    }
    if (!HasUserGcSelection(spec.jvmArgs)) {
        optionStrings.push_back("-XX:+UseParallelGC");
    }
    if (!HasBooleanUserFlag(spec.jvmArgs, "UseCompressedOops")) {
        optionStrings.push_back("-XX:-UseCompressedOops");
    }
    if (!HasBooleanUserFlag(spec.jvmArgs, "UsePerfData")) {
        optionStrings.push_back("-XX:-UsePerfData");
    }
    if (!HasBooleanUserFlag(spec.jvmArgs, "DisableAttachMechanism")) {
        optionStrings.push_back("-XX:+DisableAttachMechanism");
    }
    if (!HasUserOptionPrefix(spec.jvmArgs, "-XX:UseSVE=") &&
        !HasBooleanUserFlag(spec.jvmArgs, "UseSVE")) {
        optionStrings.push_back("-XX:UseSVE=0");
    }
    if (!HasBooleanUserFlag(spec.jvmArgs, "DisablePrimordialThreadGuardPages")) {
        optionStrings.push_back("-XX:+DisablePrimordialThreadGuardPages");
    }
    if (!HasUserOptionPrefix(spec.jvmArgs, "-XX:ActiveProcessorCount=")) {
        optionStrings.push_back("-XX:ActiveProcessorCount=8");
    }

    const std::string tmpDir = JoinPath(spec.gameDir, "tmp");
    errno = 0;
    const int mkdirResult = mkdir(tmpDir.c_str(), 0755);
    const int mkdirErrno = errno;
    const bool tmpReady = (mkdirResult == 0) || (mkdirErrno == EEXIST && DirExists(tmpDir));
    if (tmpReady) {
        AppendGameLogLine("[HHMCL/Phase2.2B] JVM tmp 目录就绪: " + tmpDir);
    } else {
        AppendGameLogLine("[HHMCL/WARN] 无法创建 JVM tmp 目录: " + tmpDir +
                          " errno=" + std::to_string(mkdirErrno));
    }
    if (!HasUserOptionPrefix(spec.jvmArgs, "-Djava.io.tmpdir=")) {
        optionStrings.push_back("-Djava.io.tmpdir=" + tmpDir);
    }
}

bool ParseJvmMemoryMb(const std::string &value, double &mbOut) {
    size_t i = 0;
    double number = 0.0;
    bool hasDigit = false;
    bool seenDot = false;
    while (i < value.size()) {
        const char c = value[i];
        if (c >= '0' && c <= '9') {
            hasDigit = true;
            number = number * 10.0 + static_cast<double>(c - '0');
            i++;
        } else if (c == '.' && !seenDot) {
            seenDot = true;
            i++;
        } else {
            break;
        }
    }
    if (!hasDigit) {
        return false;
    }
    while (i < value.size() && std::isspace(static_cast<unsigned char>(value[i]))) {
        i++;
    }
    char unit = 'm';
    if (i < value.size()) {
        unit = static_cast<char>(std::tolower(static_cast<unsigned char>(value[i])));
        i++;
        while (i < value.size() && std::isspace(static_cast<unsigned char>(value[i]))) {
            i++;
        }
        if (i != value.size()) {
            return false;
        }
    }
    switch (unit) {
        case 'k':
            number /= 1024.0;
            break;
        case 'm':
            break;
        case 'g':
            number *= 1024.0;
            break;
        case 't':
            number *= 1048576.0;
            break;
        default:
            return false;
    }
    mbOut = number;
    return true;
}

void LogUserHeapConfiguration(const std::vector<std::string> &jvmArgs) {
    std::string xmsRaw;
    std::string xmxRaw;
    double xmxMb = 0.0;
    bool hasXms = false;
    bool hasXmx = false;
    bool xmxParsed = false;
    for (const auto &arg : jvmArgs) {
        if (arg.rfind("-Xms", 0) == 0) {
            hasXms = true;
            xmsRaw = arg.substr(4);
        } else if (arg.rfind("-Xmx", 0) == 0) {
            hasXmx = true;
            xmxRaw = arg.substr(4);
            xmxParsed = ParseJvmMemoryMb(xmxRaw, xmxMb);
        }
    }
    std::string line = "[HHMCL/Phase2.2B] 用户堆配置（最后一次 -Xms/-Xmx 生效）: ";
    if (hasXms) {
        line += "-Xms" + xmsRaw;
    } else {
        line += "-Xms 未指定";
    }
    line += "，";
    if (hasXmx) {
        line += "-Xmx" + xmxRaw;
    } else {
        line += "-Xmx 未指定";
    }
    AppendGameLogLine(line);
    if (hasXmx && xmxParsed && xmxMb > 1536.0) {
        AppendGameLogLine("[HHMCL/WARN] -Xmx" + xmxRaw +
                          " 超过 1536m；当前调试稳定性阶段不强行改写用户值，"
                          "如 JNI_CreateJavaVM 报保留地址空间失败，请手动调低 -Xmx。");
    }
}

std::string RedactSensitiveOption(const std::string &option) {
    const size_t equalsPos = option.find('=');
    std::string keyPart = equalsPos == std::string::npos ? option : option.substr(0, equalsPos);
    for (char &c : keyPart) {
        c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
    }
    const char *const sensitiveKeys[] = {
        "token", "access_token", "accesstoken", "session", "password", "passwd",
        "secret", "authorization", "cookie", "apikey", "api_key"
    };
    for (const char *key : sensitiveKeys) {
        if (keyPart.find(key) != std::string::npos) {
            if (equalsPos == std::string::npos) {
                return "***";
            }
            return option.substr(0, equalsPos + 1) + "***";
        }
    }

    // Also mask inline token-like parameters in values, e.g.
    // -Dfoo=https://host/path?token=secret&x=1
    std::string redacted = option;
    const char *const valueKeys[] = {
        "access_token=", "accesstoken=", "token=", "session=", "password=", "passwd=", "secret="
    };
    for (const char *pattern : valueKeys) {
        const std::string needle(pattern);
        size_t searchFrom = 0;
        while (searchFrom < redacted.size()) {
            std::string lowerOption = redacted;
            for (char &c : lowerOption) {
                c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
            }
            const size_t pos = lowerOption.find(needle, searchFrom);
            if (pos == std::string::npos) {
                break;
            }
            const size_t valueStart = pos + needle.size();
            size_t valueEnd = valueStart;
            while (valueEnd < redacted.size()) {
                const char c = redacted[valueEnd];
                if (c == '&' || c == ';' || c == ',' || c == '"' || c == '\'' ||
                    std::isspace(static_cast<unsigned char>(c))) {
                    break;
                }
                valueEnd++;
            }
            if (valueEnd <= valueStart) {
                searchFrom = valueStart;
                continue;
            }
            redacted.replace(valueStart, valueEnd - valueStart, "***");
            searchFrom = valueStart + 3;
        }
    }
    return redacted;
}

void NormalizeFatalSignalDispositions() {
    const int fatalSignals[] = { SIGSEGV, SIGBUS, SIGILL, SIGFPE };
    int restoredCount = 0;
    for (int sig : fatalSignals) {
        struct sigaction current{};
        if (sigaction(sig, nullptr, &current) != 0) {
            AppendGameLogLine("[HHMCL/WARN] 读取信号 " + std::to_string(sig) +
                              " 处置失败: errno=" + std::to_string(errno));
            continue;
        }
        if (current.sa_handler != SIG_IGN) {
            continue;
        }
        struct sigaction resetAction{};
        resetAction.sa_handler = SIG_DFL;
        sigemptyset(&resetAction.sa_mask);
        resetAction.sa_flags = 0;
        if (sigaction(sig, &resetAction, nullptr) == 0) {
            restoredCount++;
            AppendGameLogLine("[HHMCL/Phase2.2B] 信号 " + std::to_string(sig) +
                              " 原为 SIG_IGN，已恢复为 SIG_DFL");
        } else {
            AppendGameLogLine("[HHMCL/WARN] 恢复信号 " + std::to_string(sig) +
                              " 为 SIG_DFL 失败: errno=" + std::to_string(errno));
        }
    }
    AppendGameLogLine("[HHMCL/Phase2.2B] 致命信号处置检查完成（SIGSEGV/SIGBUS/SIGILL/SIGFPE）；"
                      "本次恢复 SIG_IGN: " + std::to_string(restoredCount) + " 项");
}

// ---------------------------------------------------------------------------
// Phase 2.2C-1: OHOS game native library compatibility
// ---------------------------------------------------------------------------

const char *const kGameNativeLibraryNames[] = {
    // JNA
    "libjnidispatch.so", "libjnidispatch_v6.so", "libjnidispatch_v5.so",
    // LWJGL 3.4.3-mojang
    "liblwjgl.so", "liblwjgl_opengl.so", "liblwjgl_opengles.so",
    "liblwjgl_stb.so", "liblwjgl_tinyfd.so", "liblwjgl_vma.so",
    "libamcl_lwjgl_jemalloc.so", "libshaderc.so", "libspirv-cross.so",
    // Phase 2.2C-2: signed in-process OpenAL compatibility shim
    "libopenal.so",
    // Phase 2.2D: signed MobileGlues OpenGL -> GLES translator
    "libmobileglues.so",
    // SDL3
    "libSDL3.so",
    // Render backends / Mesa dependencies
    "libgl4es.so", "libEGL_mesa.so", "libgallium.so", "libglapi.so",
    "libdrm.so", "libexpat.so"
};

std::string ToLowerCopy(const std::string &input) {
    std::string lower = input;
    for (char &c : lower) {
        c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
    }
    return lower;
}

bool HasUserSystemProperty(const std::vector<std::string> &args, const std::string &propertyName) {
    if (HasUserOptionPrefix(args, "-D" + propertyName + "=")) {
        return true;
    }
    const std::string bareProperty = "-D" + propertyName;
    for (const auto &arg : args) {
        if (arg == bareProperty) {
            return true;
        }
    }
    return false;
}

bool HasUserFlagValue(const std::vector<std::string> &args, const std::string &flagName,
                      const std::string &value) {
    const std::string combined = flagName + "=" + value;
    for (size_t i = 0; i < args.size(); ++i) {
        if (args[i] == combined) {
            return true;
        }
        if (args[i] == flagName && (i + 1) < args.size() && args[i + 1] == value) {
            return true;
        }
    }
    return false;
}

void AppendSystemPropertyIfMissing(const ParsedLaunchSpec &spec,
                                   std::vector<std::string> &optionStrings,
                                   const std::string &propertyName, const std::string &value) {
    if (HasUserSystemProperty(spec.jvmArgs, propertyName)) {
        return;
    }
    optionStrings.push_back("-D" + propertyName + "=" + value);
}

void AppendFlagValueIfMissing(const ParsedLaunchSpec &spec, std::vector<std::string> &optionStrings,
                              const std::string &flagName, const std::string &value) {
    if (HasUserFlagValue(spec.jvmArgs, flagName, value)) {
        return;
    }
    optionStrings.push_back(flagName + "=" + value);
}

enum class NativeRendererKind {
    GL4ES,
    MOBILE_GLUES,
    ZINK_VULKAN
};

constexpr const char *kMobileGluesPresetId = "mobileglues-2.0-android-parity-ohos-v3";

// Mirrors the shipping AMCL OHOS parity preset for MobileGlues 2.0.x.
// Keys/types verified against MobileGlues-cpp/config/settings.cpp at
// amcl/2.0.1-ohos. enableANGLE=2 is ForceDisable (OHOS ships no ANGLE);
// customGLVersion=0 keeps MG's default GL 4.0 (DEFAULT_GL_VERSION=40).
constexpr const char *kMobileGluesDefaultConfig =
    "{\n"
    "  \"_amclPreset\": \"mobileglues-2.0-android-parity-ohos-v3\",\n"
    "  \"enableANGLE\": 2,\n"
    "  \"enableNoError\": 0,\n"
    "  \"enableExtComputeShader\": 0,\n"
    "  \"enableExtTimerQuery\": 1,\n"
    "  \"enableExtDirectStateAccess\": 0,\n"
    "  \"maxGlslCacheSize\": 32,\n"
    "  \"angleDepthClearFixMode\": 0,\n"
    "  \"customGLVersion\": 0,\n"
    "  \"fsr1Setting\": 0,\n"
    "  \"hideMGEnvLevel\": 0,\n"
    "  \"bufferCoherentAsFlush\": 0,\n"
    "  \"bufferUploadMode\": 0,\n"
    "  \"multidrawOrder\": \"native,multiindirect,multibasevertex,multiarrays,indirect,basevertex,unroll,compute\"\n"
    "}\n";

NativeRendererKind ResolveNativeRendererKind(const ParsedLaunchSpec &spec,
                                             const std::string &bundleLibs) {
    const std::string lower = ToLowerCopy(spec.renderer);
    const bool mobileGluesAvailable =
        FileExists(JoinPath(bundleLibs, "libmobileglues.so"));

    if (lower == "mobile_glues" || lower == "mobileglues") {
        return mobileGluesAvailable ? NativeRendererKind::MOBILE_GLUES
                                    : NativeRendererKind::GL4ES;
    }
    if (lower == "zink_vulkan" || lower == "zink") {
        return NativeRendererKind::ZINK_VULKAN;
    }
    if (lower == "gl4es") {
        // Java 17+ Minecraft (1.17 through 26.4.1) needs an OpenGL 3.2+ Core
        // Profile; legacy GL4ES tops out at OpenGL 2.1. Prefer the signed
        // MobileGlues translator automatically when it is available.
        if (spec.requiredJavaMajor >= 17 && mobileGluesAvailable) {
            return NativeRendererKind::MOBILE_GLUES;
        }
        return NativeRendererKind::GL4ES;
    }
    // Unknown/legacy renderer strings retain the historical GL4ES/default path.
    return NativeRendererKind::GL4ES;
}

bool ClasspathContainsName(const std::vector<std::string> &classpath,
                           const std::string &needle) {
    const std::string lowerNeedle = ToLowerCopy(needle);
    for (const auto &entry : classpath) {
        if (ToLowerCopy(entry).find(lowerNeedle) != std::string::npos) {
            return true;
        }
    }
    return false;
}

int DetectJnaMinorVersion(const std::string &classpathEntry) {
    const std::string lower = ToLowerCopy(classpathEntry);
    size_t digitStart = 0;
    const size_t hyphenPos = lower.find("jna-5.");
    if (hyphenPos != std::string::npos) {
        digitStart = hyphenPos + std::strlen("jna-5.");
    } else {
        const size_t repoPos = lower.find("/jna/5.");
        if (repoPos == std::string::npos) {
            return 0;
        }
        digitStart = repoPos + std::strlen("/jna/5.");
    }
    int minor = 0;
    bool hasDigit = false;
    while (digitStart < lower.size() &&
           std::isdigit(static_cast<unsigned char>(lower[digitStart]))) {
        hasDigit = true;
        minor = minor * 10 + static_cast<int>(lower[digitStart] - '0');
        digitStart++;
    }
    return hasDigit ? minor : 0;
}

std::string DetectJnaBootLibraryName(const ParsedLaunchSpec &spec, const std::string &bundleLibs) {
    int minor = 0;
    std::string matchedEntry;
    for (const auto &entry : spec.classpath) {
        const int value = DetectJnaMinorVersion(entry);
        if (value > 0) {
            minor = value;
            matchedEntry = entry;
            break;
        }
    }
    std::string candidate = "jnidispatch";
    if (minor >= 12 && minor <= 14) {
        candidate = "jnidispatch_v6";
    }
    if (candidate != "jnidispatch" &&
        !FileExists(JoinPath(bundleLibs, "lib" + candidate + ".so"))) {
        AppendGameLogLine("[HHMCL/WARN] JNA minor=" + std::to_string(minor) +
                          " 建议 jnidispatch_v6，但缺少 " +
                          JoinPath(bundleLibs, "libjnidispatch_v6.so") +
                          "；回退到 jnidispatch");
        candidate = "jnidispatch";
    }
    if (minor > 0) {
        AppendGameLogLine("[HHMCL/Phase2.2C] JNA classpath 检测: minor=" +
                          std::to_string(minor) + " (" + matchedEntry +
                          ") -> boot library name=" + candidate);
    } else {
        AppendGameLogLine("[HHMCL/Phase2.2C] classpath 未检测到 jna-5.*，"
                          "boot library name=jnidispatch");
    }
    return candidate;
}

void LogGameNativeLibraryInventory(const std::string &bundleLibs) {
    AppendGameLogLine("[HHMCL/Phase2.2C] 签名游戏原生库目录: " + bundleLibs);
    const int total = static_cast<int>(
        sizeof(kGameNativeLibraryNames) / sizeof(kGameNativeLibraryNames[0]));
    int found = 0;
    for (const char *name : kGameNativeLibraryNames) {
        const std::string path = JoinPath(bundleLibs, name);
        if (FileExists(path)) {
            struct stat st{};
            stat(path.c_str(), &st);
            AppendGameLogLine("[HHMCL/Phase2.2C]   [FOUND] " + std::string(name) +
                              " (" + std::to_string(st.st_size) + " bytes)");
            found++;
        } else {
            AppendGameLogLine("[HHMCL/Phase2.2C]   [MISSING] " + std::string(name));
        }
    }
    AppendGameLogLine("[HHMCL/Phase2.2C] 游戏原生库清单: " + std::to_string(found) + "/" +
                      std::to_string(total) + " 个已就绪");

    const std::string freetypePath = JoinPath(bundleLibs, "libfreetype.so");
    struct stat ftStat{};
    if (stat(freetypePath.c_str(), &ftStat) == 0 && S_ISREG(ftStat.st_mode)) {
        AppendGameLogLine("[HHMCL/Phase2.2C] libfreetype.so 可复用（JDK 提供）: " +
                          freetypePath + " (" + std::to_string(ftStat.st_size) + " bytes)");
    } else {
        AppendGameLogLine("[HHMCL/Phase2.2C] libfreetype.so 不存在于 " + bundleLibs +
                          "，不注入 org.lwjgl.freetype.libname");
    }
}

void EnsureMobileGluesEnvironment(const ParsedLaunchSpec &spec,
                                  const std::string &bundleLibs,
                                  const std::string &mobileGluesPath) {
    const std::string mgDir = JoinPath(spec.gameDir, "mobileglues");
    if (!DirExists(mgDir)) {
        if (mkdir(mgDir.c_str(), 0755) != 0 && errno != EEXIST) {
            AppendGameLogLine("[HHMCL/WARN] 无法创建 MobileGlues 目录: " + mgDir +
                              " (errno=" + std::to_string(errno) + ")");
        }
    }

    const std::string configPath = JoinPath(mgDir, "config.json");
    if (FileExists(configPath)) {
        AppendGameLogLine("[HHMCL/Phase2.2D] 保留已有 MobileGlues 配置: " + configPath);
    } else {
        std::ofstream configOut(configPath, std::ios::binary | std::ios::trunc);
        bool writeOk = false;
        if (configOut.is_open()) {
            configOut << kMobileGluesDefaultConfig;
            writeOk = configOut.good();
            configOut.close();
        }
        if (writeOk) {
            AppendGameLogLine(std::string("[HHMCL/Phase2.2D] 已写入 MobileGlues 默认配置: ") +
                              configPath + " (_amclPreset=" + kMobileGluesPresetId +
                              ", enableANGLE=2, enableNoError=0, maxGlslCacheSize=32)");
        } else {
            AppendGameLogLine("[HHMCL/WARN] 写入 MobileGlues 默认配置失败: " + configPath);
        }
    }

    setenv("MG_DIR_PATH", mgDir.c_str(), 1);
    // AMCL OHOS parity: no ANGLE libraries are shipped, so also clear the
    // Android probe path. enableANGLE=2 in the preset already force-disables it.
    setenv("MG_ANGLE_DIR", "", 1);
    setenv("SDL_OPENGL_LIBRARY", mobileGluesPath.c_str(), 1);
    // libmobileglues.so exports eglGetDisplay/eglInitialize/eglCreateContext/
    // eglMakeCurrent/eglSwapBuffers/eglGetProcAddress, so SDL may load it as
    // the EGL provider instead of the system libEGL.so.
    setenv("SDL_EGL_LIBRARY", mobileGluesPath.c_str(), 1);
    // MC 26.4.1 GlDevice creates a hidden probe SDL window before creating the main
    // presented window; enable OpenHarmony auxiliary pbuffer mode so the probe uses
    // a pbuffer and the main window claims the XComponent OHNativeWindow presented slot.
    setenv("SDL_OPENHARMONY_AUXILIARY_WINDOW_MODE", "pbuffer", 1);
    // Do NOT set AMCL_GRAPHICS_PROFILE or AMCL_GRAPHICS_RUNTIME_V1: libSDL3.so
    // treats either env var as requiring the AMCL frozen graphics runtime struct.
    // Leaving both unset lets SDL3 load SDL_OPENGL_LIBRARY / SDL_EGL_LIBRARY directly.
    unsetenv("AMCL_GRAPHICS_PROFILE");
    unsetenv("AMCL_GRAPHICS_RUNTIME_V1");
    AppendGameLogLine("[HHMCL/Phase2.2D] MobileGlues 环境: MG_DIR_PATH=" + mgDir +
                      ", SDL_OPENGL_LIBRARY=" + mobileGluesPath +
                      ", SDL_EGL_LIBRARY=" + mobileGluesPath +
                      ", SDL_OPENHARMONY_AUXILIARY_WINDOW_MODE=pbuffer" +
                      ", AMCL_GRAPHICS_PROFILE=(unset), MG_ANGLE_DIR=\"\"");
}

void ApplyGameNativeEnvironment(const ParsedLaunchSpec &spec, const std::string &bundleLibs) {
    setenv("LC_ALL", "C.UTF-8", 1);
    setenv("LANG", "C.UTF-8", 1);
    AppendGameLogLine("[HHMCL/Phase2.2C] 环境变量: LC_ALL=C.UTF-8, LANG=C.UTF-8");

    const NativeRendererKind renderer = ResolveNativeRendererKind(spec, bundleLibs);
    const std::string requestedLower = ToLowerCopy(spec.renderer);
    const std::string mgPath = JoinPath(bundleLibs, "libmobileglues.so");
    const std::string gl4esPath = JoinPath(bundleLibs, "libgl4es.so");
    if (renderer == NativeRendererKind::MOBILE_GLUES && requestedLower == "gl4es" &&
        spec.requiredJavaMajor >= 17) {
        AppendGameLogLine("[HHMCL/Phase2.2D] 自动兼容: renderer=gl4es，但 requiredJavaMajor=" +
                          std::to_string(spec.requiredJavaMajor) +
                          " 需要 OpenGL 3.2+ Core Profile；检测到 libmobileglues.so，"
                          "已将本次实例升级为 MobileGlues");
    } else if ((requestedLower == "mobile_glues" || requestedLower == "mobileglues") &&
               renderer == NativeRendererKind::GL4ES) {
        AppendGameLogLine("[HHMCL/WARN] renderer 选择 MobileGlues，但缺少 " + mgPath +
                          "；本次回退到 GL4ES");
    }
    const char *rendererLabel =
        renderer == NativeRendererKind::ZINK_VULKAN
            ? "zink"
            : (renderer == NativeRendererKind::MOBILE_GLUES ? "mobileglues" : "gl4es/default");
    AppendGameLogLine("[HHMCL/Phase2.2C] renderer=" + spec.renderer + " -> " +
                      std::string(rendererLabel));
    setenv("HHMCL_RENDERER",
           renderer == NativeRendererKind::ZINK_VULKAN
               ? "zink_vulkan"
               : (renderer == NativeRendererKind::MOBILE_GLUES ? "mobile_glues" : "gl4es"),
           1);

    if (renderer == NativeRendererKind::ZINK_VULKAN) {
        if (FileExists(JoinPath(bundleLibs, "libEGL_mesa.so"))) {
            setenv("MESA_LOADER_DRIVER_OVERRIDE", "zink", 1);
            setenv("GALLIUM_DRIVER", "zink", 1);
            setenv("MESA_GL_VERSION_OVERRIDE", "4.6", 1);
            setenv("MESA_GLSL_VERSION_OVERRIDE", "460", 1);
            setenv("LIBGL_DRIVERS_PATH", bundleLibs.c_str(), 1);
            AppendGameLogLine("[HHMCL/Phase2.2C] Zink 环境: MESA_LOADER_DRIVER_OVERRIDE=zink, "
                              "GALLIUM_DRIVER=zink, MESA_GL_VERSION_OVERRIDE=4.6, "
                              "MESA_GLSL_VERSION_OVERRIDE=460, LIBGL_DRIVERS_PATH=" + bundleLibs);
        } else {
            AppendGameLogLine("[HHMCL/WARN] renderer 为 zink，但缺少 libEGL_mesa.so；"
                              "未设置 Mesa/Zink 环境变量");
        }
        // MC 26.2+ eagerly runs org.lwjgl.opengl.GL.<clinit>() even on the Vulkan
        // path; initialize MobileGlues config/env when bundled so loading it succeeds.
        if (FileExists(mgPath)) {
            EnsureMobileGluesEnvironment(spec, bundleLibs, mgPath);
        }
    } else if (renderer == NativeRendererKind::MOBILE_GLUES) {
        EnsureMobileGluesEnvironment(spec, bundleLibs, mgPath);
    } else if (FileExists(gl4esPath)) {
        setenv("LIBGL_GLES", "libGLESv3.so", 1);
        setenv("LIBGL_EGL", "libEGL.so", 1);
        setenv("LIBGL_ES", "3", 1);
        setenv("LIBGL_GL", "33", 1);
        setenv("LIBGL_FB", "4", 1);
        setenv("LIBGL_MIPMAP", "3", 1);
        setenv("LIBGL_SILENTSTUB", "1", 1);
        setenv("LIBGL_NOERROR", "1", 1);
        AppendGameLogLine("[HHMCL/Phase2.2C] GL4ES 环境: LIBGL_GLES=libGLESv3.so, "
                          "LIBGL_EGL=libEGL.so, LIBGL_ES=3, LIBGL_GL=33, LIBGL_FB=4, "
                          "LIBGL_MIPMAP=3, LIBGL_SILENTSTUB=1, LIBGL_NOERROR=1");
    } else {
        AppendGameLogLine("[HHMCL/WARN] 缺少 libgl4es.so；未设置 GL4ES 环境变量");
    }
    LogGameNativeLibraryInventory(bundleLibs);
}

void AppendGameNativeCompatibilityOptions(const ParsedLaunchSpec &spec,
                                          const std::string &bundleLibs,
                                          std::vector<std::string> &optionStrings) {
    // Linux ARM64 identity / generic OHOS compatibility properties.
    AppendSystemPropertyIfMissing(spec, optionStrings, "os.name", "Linux");
    AppendSystemPropertyIfMissing(spec, optionStrings, "os.arch", "aarch64");
    AppendSystemPropertyIfMissing(spec, optionStrings, "file.encoding", "UTF-8");
    AppendSystemPropertyIfMissing(spec, optionStrings, "sun.jnu.encoding", "UTF-8");
    AppendSystemPropertyIfMissing(spec, optionStrings, "java.security.egd", "file:/dev/./urandom");
    AppendSystemPropertyIfMissing(spec, optionStrings, "sodium.checks.issue2561", "false");

    const char *const addOpensTargets[] = {
        "java.base/java.lang=ALL-UNNAMED",
        "java.base/java.lang.reflect=ALL-UNNAMED",
        "java.base/java.util=ALL-UNNAMED",
        "java.base/java.io=ALL-UNNAMED",
        "java.base/java.net=ALL-UNNAMED",
        "java.base/java.nio=ALL-UNNAMED"
    };
    for (const char *target : addOpensTargets) {
        AppendFlagValueIfMissing(spec, optionStrings, "--add-opens", target);
    }
    // MC 26.4.1 uses lwjgl-sdl rather than lwjgl-glfw. Only register the
    // org.lwjgl.glfw read edge when the classpath actually contains GLFW.
    if (ClasspathContainsName(spec.classpath, "lwjgl-glfw")) {
        AppendFlagValueIfMissing(spec, optionStrings, "--add-reads",
                                 "org.lwjgl.glfw=jdk.unsupported");
    }

    // JNA: only use the signed boot library, never unpack a jar into the sandbox.
    AppendSystemPropertyIfMissing(spec, optionStrings, "jna.boot.library.path", bundleLibs);
    const std::string jnaBootName = DetectJnaBootLibraryName(spec, bundleLibs);
    AppendSystemPropertyIfMissing(spec, optionStrings, "jna.boot.library.name", jnaBootName);
    AppendSystemPropertyIfMissing(spec, optionStrings, "jna.nosys", "false");
    AppendSystemPropertyIfMissing(spec, optionStrings, "jna.nounpack", "true");
    AppendSystemPropertyIfMissing(spec, optionStrings, "jna.noclasspath", "true");

    // LWJGL 3.4.3 + SDL3 + optional native library names. A missing library
    // simply leaves LWJGL on its fallback path instead of pointing it at an
    // empty name.
    const std::string sdlPath = JoinPath(bundleLibs, "libSDL3.so");
    if (FileExists(sdlPath)) {
        AppendSystemPropertyIfMissing(spec, optionStrings, "org.lwjgl.sdl.libname", sdlPath);
    }
    // Use the system (libc) memory allocator by default on HarmonyOS so LWJGL's
    // MemoryUtil never crashes trying to load libjemalloc.so before Vulkan/GL init.
    // Also expose both jemalloc property names in case a caller loads JEmalloc directly.
    AppendSystemPropertyIfMissing(spec, optionStrings, "org.lwjgl.system.allocator", "system");
    const std::string jemallocPath = JoinPath(bundleLibs, "libamcl_lwjgl_jemalloc.so");
    if (FileExists(jemallocPath)) {
        AppendSystemPropertyIfMissing(spec, optionStrings, "org.lwjgl.jemalloc.libname", jemallocPath);
        AppendSystemPropertyIfMissing(spec, optionStrings, "org.lwjgl.system.jemalloc.libname", jemallocPath);
    }
    const std::string freetypePath = JoinPath(bundleLibs, "libfreetype.so");
    if (FileExists(freetypePath)) {
        AppendSystemPropertyIfMissing(spec, optionStrings, "org.lwjgl.freetype.libname", freetypePath);
    }
    const std::string shadercPath = JoinPath(bundleLibs, "libshaderc.so");
    if (FileExists(shadercPath)) {
        AppendSystemPropertyIfMissing(spec, optionStrings, "org.lwjgl.shaderc.libname", shadercPath);
    }
    const std::string spvcPath = JoinPath(bundleLibs, "libspirv-cross.so");
    if (FileExists(spvcPath)) {
        AppendSystemPropertyIfMissing(spec, optionStrings, "org.lwjgl.spvc.libname", spvcPath);
    }
    const std::string openalPath = JoinPath(bundleLibs, "libopenal.so");
    if (FileExists(openalPath)) {
        AppendSystemPropertyIfMissing(spec, optionStrings, "org.lwjgl.openal.libname", openalPath);
    }
    // HarmonyOS NDK exposes libvulkan.so (not the Linux libvulkan.so.1 soname).
    // When our signed libvk_hhmcl_shim.so is bundled, use it to bridge/emulate
    // VK_EXT_vertex_attribute_divisor on Maleoon 910 so MC 26.2+ Vulkan can initialize.
    const std::string vkShimPath = JoinPath(bundleLibs, "libvk_hhmcl_shim.so");
    const std::string vkLibPath = FileExists(vkShimPath) ? vkShimPath : "libvulkan.so";
    AppendSystemPropertyIfMissing(spec, optionStrings, "org.lwjgl.vulkan.libname", vkLibPath);
    setenv("HHMCL_GLFW_VK_LIB", vkLibPath.c_str(), 1);

    const std::string glfwPath = JoinPath(bundleLibs, "libglfw.so");
    if (FileExists(glfwPath)) {
        AppendSystemPropertyIfMissing(spec, optionStrings, "org.lwjgl.glfw.libname", glfwPath);
    }

    const NativeRendererKind renderer = ResolveNativeRendererKind(spec, bundleLibs);
    if (renderer == NativeRendererKind::MOBILE_GLUES) {
        const std::string mobileGluesPath = JoinPath(bundleLibs, "libmobileglues.so");
        setenv("HHMCL_GLFW_EGL_LIB", mobileGluesPath.c_str(), 1);
        setenv("HHMCL_GLFW_GL_LIB", mobileGluesPath.c_str(), 1);
        AppendSystemPropertyIfMissing(spec, optionStrings, "org.lwjgl.opengl.libname", mobileGluesPath);
        AppendSystemPropertyIfMissing(spec, optionStrings, "org.lwjgl.egl.libname", mobileGluesPath);
    } else if (renderer == NativeRendererKind::ZINK_VULKAN) {
        const std::string mobileGluesPath = JoinPath(bundleLibs, "libmobileglues.so");
        const std::string eglMesaPath = JoinPath(bundleLibs, "libEGL_mesa.so");
        const std::string gl4esPath = JoinPath(bundleLibs, "libgl4es.so");
        const std::string galliumPath = JoinPath(bundleLibs, "libgallium.so");
        if (FileExists(mobileGluesPath)) {
            // libmobileglues.so exports glXGetProcAddress, eglGetProcAddress and gl*
            // so MC 26.2+'s eager org.lwjgl.opengl.GL.create() succeeds while native
            // Vulkan 1.2 runs via libvk_hhmcl_shim.so + libglfw.so.
            setenv("HHMCL_GLFW_EGL_LIB", mobileGluesPath.c_str(), 1);
            setenv("HHMCL_GLFW_GL_LIB", mobileGluesPath.c_str(), 1);
            AppendSystemPropertyIfMissing(spec, optionStrings, "org.lwjgl.opengl.libname", mobileGluesPath);
            AppendSystemPropertyIfMissing(spec, optionStrings, "org.lwjgl.egl.libname", mobileGluesPath);
        } else {
            const std::string fallbackEgl = FileExists(eglMesaPath) ? eglMesaPath : "libEGL.so";
            setenv("HHMCL_GLFW_EGL_LIB", fallbackEgl.c_str(), 1);
            AppendSystemPropertyIfMissing(spec, optionStrings, "org.lwjgl.egl.libname", fallbackEgl);
            if (FileExists(gl4esPath)) {
                setenv("HHMCL_GLFW_GL_LIB", gl4esPath.c_str(), 1);
                AppendSystemPropertyIfMissing(spec, optionStrings, "org.lwjgl.opengl.libname", gl4esPath);
            } else {
                setenv("HHMCL_GLFW_GL_LIB", FileExists(galliumPath) ? galliumPath.c_str() : "libGLESv3.so", 1);
            }
        }
    } else if (renderer == NativeRendererKind::GL4ES) {
        const std::string gl4esPath = JoinPath(bundleLibs, "libgl4es.so");
        setenv("HHMCL_GLFW_EGL_LIB", "libEGL.so", 1);
        setenv("HHMCL_GLFW_GL_LIB", FileExists(gl4esPath) ? gl4esPath.c_str() : "libGLESv3.so", 1);
        AppendSystemPropertyIfMissing(spec, optionStrings, "org.lwjgl.egl.libname", "libEGL.so");
        if (FileExists(gl4esPath)) {
            AppendSystemPropertyIfMissing(spec, optionStrings, "org.lwjgl.opengl.libname", gl4esPath);
        }
    }
    AppendGameLogLine("[HHMCL/Phase2.2C] 平台伪装、add-opens、JNA、LWJGL/SDL3 与渲染后端"
                      "参数已按需注入（用户显式同名参数优先）");
}

} // namespace

void AppendGameLogLine(const std::string &line, bool mirrorToFile) {
    OH_LOG_INFO(LOG_APP, "%{public}s", line.c_str());
    {
        std::lock_guard<std::mutex> lock(gLogMutex);
        if (gLogQueue.size() >= kMaxBufferedLogs) {
            gLogQueue.pop_front();
        }
        gLogQueue.push_back(line);
        gTotalLogLines++;
    }
    if (mirrorToFile) {
        std::string fileOutput = line;
        fileOutput.push_back('\n');
        WriteJvmOutputRaw(fileOutput.data(), fileOutput.size());
    }
}

std::vector<std::string> DrainGameLogLines(size_t maxLines) {
    std::lock_guard<std::mutex> lock(gLogMutex);
    std::vector<std::string> out;
    size_t count = maxLines == 0 ? gLogQueue.size() : std::min(maxLines, gLogQueue.size());
    out.reserve(count);
    for (size_t i = 0; i < count; ++i) {
        out.push_back(std::move(gLogQueue.front()));
        gLogQueue.pop_front();
    }
    return out;
}

void ClearGameLogLines() {
    std::lock_guard<std::mutex> lock(gLogMutex);
    gLogQueue.clear();
}

uint64_t GetTotalGameLogCount() {
    std::lock_guard<std::mutex> lock(gLogMutex);
    return gTotalLogLines;
}

std::string EscapeJsonString(const std::string &input) {
    std::ostringstream oss;
    for (unsigned char c : input) {
        switch (c) {
            case '\"': oss << "\\\""; break;
            case '\\': oss << "\\\\"; break;
            case '\b': oss << "\\b"; break;
            case '\f': oss << "\\f"; break;
            case '\n': oss << "\\n"; break;
            case '\r': oss << "\\r"; break;
            case '\t': oss << "\\t"; break;
            default:
                if (c < 0x20) {
                    char buf[8];
                    std::snprintf(buf, sizeof(buf), "\\u%04x", c);
                    oss << buf;
                } else {
                    oss << static_cast<char>(c);
                }
                break;
        }
    }
    return oss.str();
}

// ---------------------------------------------------------------------------
// HotSpot JNI_CreateJavaVM synchronous hooks
// ---------------------------------------------------------------------------

extern "C" jint JNICALL JvmVfprintfHook(FILE * /*stream*/, const char *format, va_list args) {
    if (format == nullptr) {
        return 0;
    }
    char smallBuffer[1024];
    va_list firstCopy;
    va_copy(firstCopy, args);
    const int needed = vsnprintf(smallBuffer, sizeof(smallBuffer), format, firstCopy);
    va_end(firstCopy);
    if (needed < 0) {
        return 0;
    }

    std::string message;
    if (static_cast<size_t>(needed) < sizeof(smallBuffer)) {
        message.assign(smallBuffer, static_cast<size_t>(needed));
    } else {
        std::vector<char> largeBuffer(static_cast<size_t>(needed) + 1, '\0');
        va_list secondCopy;
        va_copy(secondCopy, args);
        vsnprintf(largeBuffer.data(), largeBuffer.size(), format, secondCopy);
        va_end(secondCopy);
        message.assign(largeBuffer.data(), static_cast<size_t>(needed));
    }
    if (message.empty()) {
        return needed;
    }

    std::string fileOutput = message;
    if (fileOutput.back() != '\n') {
        fileOutput.push_back('\n');
    }
    WriteJvmOutputRaw(fileOutput.data(), fileOutput.size());

    size_t start = 0;
    while (start < message.size()) {
        size_t end = message.find('\n', start);
        if (end == std::string::npos) {
            end = message.size();
        }
        size_t trimmedEnd = end;
        if (trimmedEnd > start && message[trimmedEnd - 1] == '\r') {
            trimmedEnd--;
        }
        if (trimmedEnd > start) {
            const std::string line = "[HotSpot] " + message.substr(start, trimmedEnd - start);
            OH_LOG_ERROR(LOG_APP, "%{public}s", line.c_str());
            AppendGameLogLine(line, false);
        }
        if (end >= message.size()) {
            break;
        }
        start = end + 1;
    }
    return needed;
}

extern "C" void JNICALL JvmExitHook(jint code) {
    const bool duringCreate = gJvmCreateInProgress.exchange(false);
    const int32_t exitCode = static_cast<int32_t>(code);
    {
        std::lock_guard<std::mutex> lock(gStateMutex);
        if (!duringCreate && gRunState == GameRunState::EXITED && gExitCode == 0 && exitCode != 0) {
            AppendGameLogLine("[JVM/Hook] 游戏主线程已正常退出(exitCode=0)，忽略后台延迟触发的 exit(" +
                              std::to_string(exitCode) + ")");
            pthread_exit(nullptr);
        }
    }
    std::ostringstream messageStream;
    if (duringCreate) {
        messageStream << "[JVM/Hook] HotSpot 在 JNI_CreateJavaVM 初始化期间调用 exit("
                      << exitCode << ")；已阻止进程退出并结束 JVM 线程。";
    } else {
        messageStream << "[JVM/Hook] HotSpot exit hook 被调用: exit(" << exitCode << ")";
    }
    const std::string message = messageStream.str();
    AppendDurableHookError(message);

    if (duringCreate) {
        SetRunState(GameRunState::FAILED, exitCode,
                    "HotSpot 初始化期间调用 exit hook: exitCode=" + std::to_string(exitCode) +
                    "；详情见 [HotSpot] 日志与 last_jvm_output.log");
    } else if (exitCode == 0) {
        SetRunState(GameRunState::EXITED, 0, "");
    } else {
        SetRunState(GameRunState::EXITED, exitCode,
                    "HotSpot exit hook: exitCode=" + std::to_string(exitCode));
    }
    pthread_exit(nullptr);
}

extern "C" void JNICALL JvmAbortHook(void) {
    const bool duringCreate = gJvmCreateInProgress.exchange(false);
    const std::string message = duringCreate
        ? "[JVM/Hook] HotSpot 在 JNI_CreateJavaVM 初始化期间调用 abort hook；已阻止进程终止并结束 JVM 线程。"
        : "[JVM/Hook] HotSpot abort hook 被调用：运行期触发致命错误；已阻止进程终止并结束 JVM 线程。";
    AppendDurableHookError(message);
    SetRunState(GameRunState::FAILED, 134,
                duringCreate
                    ? "HotSpot 初始化期间调用 abort hook；详情见 [HotSpot] 日志与 last_jvm_output.log"
                    : "HotSpot abort hook 被调用；详情见 [HotSpot] 日志与 last_jvm_output.log");
    pthread_exit(nullptr);
}

// ============================================================================
// JvmLauncher implementation
// ============================================================================

JvmLauncher &JvmLauncher::Instance() {
    static JvmLauncher instance;
    return instance;
}

bool JvmLauncher::HasCreatedJvm() {
    return gHasCreatedJvm.load(std::memory_order_acquire);
}

void JvmLauncher::EnsureStdioRedirected(const std::string &gameDir) {
    bool expected = false;
    if (!gStdioRedirected.compare_exchange_strong(expected, true)) {
        return;
    }
    std::string outputLogPath;
    int outputOpenErrno = 0;
    if (OpenJvmOutputLogFile(gameDir, outputLogPath, outputOpenErrno)) {
        AppendGameLogLine("[HHMCL/Phase2.2B] JVM stdout/stderr 原始输出同步落盘: " + outputLogPath);
    } else {
        AppendGameLogLine("[HHMCL/WARN] 无法打开 last_jvm_output.log: " + outputLogPath +
                          " errno=" + std::to_string(outputOpenErrno));
    }
    int fds[2] = {-1, -1};
    if (pipe(fds) != 0) {
        const int pipeErrno = errno;
        gStdioRedirected.store(false);
        AppendGameLogLine("[HHMCL/WARN] 创建 stdout/stderr pipe 失败: errno=" +
                          std::to_string(pipeErrno));
        return;
    }
    gStdioPipeReadFd = fds[0];
    setvbuf(stdout, nullptr, _IOLBF, 0);
    setvbuf(stderr, nullptr, _IONBF, 0);
    dup2(fds[1], STDOUT_FILENO);
    dup2(fds[1], STDERR_FILENO);
    close(fds[1]);

    pthread_t readerThread{};
    pthread_attr_t attr{};
    pthread_attr_init(&attr);
    pthread_attr_setdetachstate(&attr, PTHREAD_CREATE_DETACHED);
    pthread_create(&readerThread, &attr, &JvmLauncher::StdioReaderEntry, nullptr);
    pthread_attr_destroy(&attr);
}

void *JvmLauncher::StdioReaderEntry(void * /*arg*/) {
    char buf[2048];
    std::string pending;
    while (gStdioPipeReadFd >= 0) {
        ssize_t n = read(gStdioPipeReadFd, buf, sizeof(buf) - 1);
        if (n <= 0) {
            break;
        }
        // Persist the raw bytes synchronously before parsing/buffering so an
        // exit() inside HotSpot cannot lose its final stderr lines.
        WriteJvmOutputRaw(buf, static_cast<size_t>(n));
        pending.append(buf, static_cast<size_t>(n));
        size_t pos = 0;
        while (true) {
            size_t nl = pending.find('\n', pos);
            if (nl == std::string::npos) {
                break;
            }
            std::string line = pending.substr(pos, nl - pos);
            if (!line.empty() && line.back() == '\r') {
                line.pop_back();
            }
            if (!line.empty()) {
                AppendGameLogLine(line, false);
            }
            pos = nl + 1;
        }
        if (pos > 0) {
            pending.erase(0, pos);
        }
        if (pending.size() > 8192) {
            AppendGameLogLine(pending, false);
            pending.clear();
        }
    }
    return nullptr;
}

bool JvmLauncher::StartAsync(const std::string &specJson, std::string &sessionIdOut, std::string &messageOut) {
    {
        std::lock_guard<std::mutex> lock(gStateMutex);
        if (gRunState == GameRunState::STARTING || gRunState == GameRunState::RUNNING) {
            sessionIdOut = gSessionId;
            messageOut = "已有游戏实例正在运行中，请先停止当前会话";
            return false;
        }
        if (gCreatedJvm != nullptr) {
            sessionIdOut = gSessionId;
            messageOut = "当前应用进程已运行过一次 Minecraft JVM，不能在同一进程内安全重启；"
                         "请点击重新启动应用以开启新一局。";
            return false;
        }
    }

    ParsedLaunchSpec parsed;
    std::string parseErr;
    MiniJsonParser parser(specJson);
    if (!parser.ParseLaunchSpec(parsed, parseErr)) {
        messageOut = "解析 LaunchSpec 失败: " + parseErr;
        return false;
    }
    if (parsed.javaHome.empty()) {
        messageOut = "未配置 OpenJDK 路径 (javaHome 为空)，请先一键下载配置 OpenJDK";
        return false;
    }
    if (parsed.requiredJavaMajor <= 0) {
        parsed.requiredJavaMajor = InferJavaMajorFromJavaHome(parsed.javaHome);
    }
    if (!std::isfinite(parsed.resolutionScale)) {
        parsed.resolutionScale = 1.0;
    }
    if (parsed.resolutionScale < 0.35) {
        parsed.resolutionScale = 0.35;
    }
    if (parsed.resolutionScale > 1.0) {
        parsed.resolutionScale = 1.0;
    }
    if (parsed.mainClass.empty() || parsed.classpath.empty()) {
        messageOut = "LaunchSpec 缺少 mainClass 或 classpath";
        return false;
    }

    uint64_t seq = ++gSessionCounter;
    sessionIdOut = "jvm-session-" + std::to_string(seq);
    gStopRequested.store(false);
    ClearGameLogLines();

    {
        std::lock_guard<std::mutex> lock(gStateMutex);
        gRunState = GameRunState::STARTING;
        gExitCode = 0;
        gSessionId = sessionIdOut;
        gVersionId = parsed.versionId;
        gLastError.clear();
    }

    auto *payload = new ThreadPayload{std::move(parsed), sessionIdOut};
    pthread_t jvmThread{};
    pthread_attr_t attr{};
    pthread_attr_init(&attr);
    // HotSpot JVM requires an ample stack (8 MB); default musl stack (128 KB) will crash.
    pthread_attr_setstacksize(&attr, 8 * 1024 * 1024);
    pthread_attr_setdetachstate(&attr, PTHREAD_CREATE_DETACHED);
    int rc = pthread_create(&jvmThread, &attr, &JvmLauncher::JvmThreadEntry, payload);
    pthread_attr_destroy(&attr);
    if (rc != 0) {
        delete payload;
        SetRunState(GameRunState::FAILED, -1, "创建 JVM 原生线程失败");
        messageOut = "pthread_create 失败: errno=" + std::to_string(rc);
        return false;
    }

    messageOut = "已启动独立 8MB 栈 JVM 线程，正在加载 OpenJDK...";
    return true;
}

void *JvmLauncher::JvmThreadEntry(void *arg) {
    auto *payload = static_cast<ThreadPayload *>(arg);
    if (payload != nullptr) {
        JvmLauncher::Instance().RunJvmSession(payload->spec, payload->sessionId);
        delete payload;
    }
    return nullptr;
}

void BindSdlInputFunctionsFromHandle(void *sdlHandle) {
    if (sdlHandle == nullptr) {
        return;
    }
    constexpr const char *kFunctionNames[6] = {
        "SDL_PushEvent", "SDL_GetWindows", "SDL_GetWindowID",
        "SDL_GetWindowSize", "SDL_GetWindowRelativeMouseMode", "SDL_free"
    };
    uintptr_t addresses[6] = {0, 0, 0, 0, 0, 0};
    for (int i = 0; i < 6; ++i) {
        addresses[i] = reinterpret_cast<uintptr_t>(dlsym(sdlHandle, kFunctionNames[i]));
    }
    const bool allBound = XComponentBridge::Instance().BindSdlInputFunctions(
        addresses[0], addresses[1], addresses[2], addresses[3], addresses[4], addresses[5]);
    if (allBound) {
        AppendGameLogLine("[HHMCL/Phase2.3] 原生 libSDL3.so 输入函数绑定成功 (6/6): "
                          "SDL_PushEvent, SDL_GetWindows, SDL_GetWindowID, SDL_GetWindowSize, "
                          "SDL_GetWindowRelativeMouseMode, SDL_free");
    } else {
        std::string missing;
        for (int i = 0; i < 6; ++i) {
            if (addresses[i] == 0) {
                if (!missing.empty()) {
                    missing += ", ";
                }
                missing += kFunctionNames[i];
            }
        }
        AppendGameLogLine("[HHMCL/WARN] 原生 libSDL3.so 输入函数绑定不完整；缺失: " +
                          (missing.empty() ? std::string("unknown") : missing));
    }
}

static std::atomic<bool> gSdlBoundViaJvmti{false};

void BindSdlFromLwjglClass(JNIEnv *env, jclass sdlClass, bool callSetMainReady) {
    if (env == nullptr || sdlClass == nullptr) {
        return;
    }
    constexpr const char *kFunctionNames[6] = {
        "SDL_PushEvent", "SDL_GetWindows", "SDL_GetWindowID",
        "SDL_GetWindowSize", "SDL_GetWindowRelativeMouseMode", "SDL_free"
    };
    uintptr_t addresses[6] = {0, 0, 0, 0, 0, 0};

    jmethodID getLibraryMethod = env->GetStaticMethodID(
        sdlClass, "getLibrary", "()Lorg/lwjgl/system/SharedLibrary;");
    if (getLibraryMethod == nullptr) {
        if (env->ExceptionCheck()) {
            env->ExceptionClear();
        }
        AppendGameLogLine("[HHMCL/WARN] org.lwjgl.sdl.SDL.getLibrary() 签名不可用，无法绑定 SDL3 输入函数");
        return;
    }
    jobject sdlLibrary = env->CallStaticObjectMethod(sdlClass, getLibraryMethod);
    if (sdlLibrary == nullptr || env->ExceptionCheck()) {
        if (env->ExceptionCheck()) {
            env->ExceptionClear();
        }
        AppendGameLogLine("[HHMCL/WARN] 获取 JVM 内 SDL SharedLibrary 失败，无法绑定 SDL3 输入函数");
        return;
    }

    jclass sharedLibraryClass = env->GetObjectClass(sdlLibrary);
    jmethodID getFunctionMethod = nullptr;
    if (sharedLibraryClass != nullptr) {
        getFunctionMethod = env->GetMethodID(
            sharedLibraryClass, "getFunctionAddress", "(Ljava/lang/CharSequence;)J");
        if (getFunctionMethod == nullptr) {
            if (env->ExceptionCheck()) {
                env->ExceptionClear();
            }
            jclass providerClass = env->FindClass("org/lwjgl/system/FunctionProvider");
            if (providerClass != nullptr) {
                getFunctionMethod = env->GetMethodID(
                    providerClass, "getFunctionAddress", "(Ljava/lang/CharSequence;)J");
                env->DeleteLocalRef(providerClass);
            }
            if (getFunctionMethod == nullptr && env->ExceptionCheck()) {
                env->ExceptionClear();
            }
        }
    }
    if (getFunctionMethod == nullptr) {
        if (sharedLibraryClass != nullptr) {
            env->DeleteLocalRef(sharedLibraryClass);
        }
        env->DeleteLocalRef(sdlLibrary);
        AppendGameLogLine("[HHMCL/WARN] SharedLibrary.getFunctionAddress(CharSequence) 不可用");
        return;
    }

    if (callSetMainReady) {
        jstring setMainReadyName = env->NewStringUTF("SDL_SetMainReady");
        jlong setMainReadyAddr = 0;
        if (setMainReadyName != nullptr) {
            setMainReadyAddr = env->CallLongMethod(sdlLibrary, getFunctionMethod, setMainReadyName);
            if (env->ExceptionCheck()) {
                env->ExceptionClear();
                setMainReadyAddr = 0;
            }
            env->DeleteLocalRef(setMainReadyName);
        } else if (env->ExceptionCheck()) {
            env->ExceptionClear();
        }
        if (setMainReadyAddr != 0) {
            reinterpret_cast<void (*)(void)>(setMainReadyAddr)();
            AppendGameLogLine("[HHMCL/Phase2.2C2] 已通过 LWJGL SharedLibrary 调用 SDL_SetMainReady() (addr=" +
                              std::to_string(setMainReadyAddr) + ")");
        } else {
            AppendGameLogLine("[HHMCL/WARN] 通过 LWJGL SharedLibrary 获取 SDL_SetMainReady 地址失败");
        }
    }

    for (int i = 0; i < 6; ++i) {
        jstring jName = env->NewStringUTF(kFunctionNames[i]);
        jlong address = 0;
        if (jName != nullptr) {
            address = env->CallLongMethod(sdlLibrary, getFunctionMethod, jName);
            if (env->ExceptionCheck()) {
                env->ExceptionClear();
                address = 0;
            }
            env->DeleteLocalRef(jName);
        } else if (env->ExceptionCheck()) {
            env->ExceptionClear();
        }
        addresses[i] = static_cast<uintptr_t>(address);
    }
    env->DeleteLocalRef(sharedLibraryClass);
    env->DeleteLocalRef(sdlLibrary);

    const bool allBound = XComponentBridge::Instance().BindSdlInputFunctions(
        addresses[0], addresses[1], addresses[2], addresses[3], addresses[4], addresses[5]);
    if (allBound) {
        AppendGameLogLine("[HHMCL/Phase2.3] JVM 内 SDL3 输入函数绑定成功 (6/6): "
                          "SDL_PushEvent, SDL_GetWindows, SDL_GetWindowID, SDL_GetWindowSize, "
                          "SDL_GetWindowRelativeMouseMode, SDL_free");
    } else {
        std::string missing;
        for (int i = 0; i < 6; ++i) {
            if (addresses[i] == 0) {
                if (!missing.empty()) {
                    missing += ", ";
                }
                missing += kFunctionNames[i];
            }
        }
        AppendGameLogLine("[HHMCL/WARN] JVM 内 SDL3 输入函数绑定不完整；缺失: " +
                          (missing.empty() ? std::string("unknown") : missing));
    }
}

static void JNICALL OnJvmtiClassPrepare(
    jvmtiEnv *jvmti, JNIEnv *env, jthread thread, jclass klass) {
    (void)thread;
    if (jvmti == nullptr || env == nullptr || klass == nullptr) {
        return;
    }
    if (gSdlBoundViaJvmti.load()) {
        return;
    }
    char *signature = nullptr;
    jvmtiError signatureError = jvmti->GetClassSignature(klass, &signature, nullptr);
    if (signatureError != JVMTI_ERROR_NONE || signature == nullptr) {
        if (signature != nullptr) {
            jvmti->Deallocate(reinterpret_cast<unsigned char *>(signature));
        }
        return;
    }
    const bool matched = std::strcmp(signature, "Lorg/lwjgl/sdl/SDLInit;") == 0 ||
                         std::strcmp(signature, "Lorg/lwjgl/sdl/SDLVideo;") == 0;
    if (!matched) {
        jvmti->Deallocate(reinterpret_cast<unsigned char *>(signature));
        return;
    }
    if (gSdlBoundViaJvmti.exchange(true)) {
        jvmti->Deallocate(reinterpret_cast<unsigned char *>(signature));
        return;
    }
    AppendGameLogLine(std::string("[HHMCL/Phase2.2C3] JVMTI ClassPrepare 命中 ") + signature +
                      "，准备使用其自身 ClassLoader 绑定 LWJGL 的 SDL3 实例");
    jvmti->Deallocate(reinterpret_cast<unsigned char *>(signature));

    jvmtiError disableError = jvmti->SetEventNotificationMode(
        JVMTI_DISABLE, JVMTI_EVENT_CLASS_PREPARE, nullptr);
    if (disableError != JVMTI_ERROR_NONE) {
        AppendGameLogLine("[HHMCL/WARN] JVMTI 禁用 CLASS_PREPARE 事件失败，错误码=" +
                          std::to_string(static_cast<int>(disableError)));
    }

    jobject loader = nullptr;
    jvmtiError loaderError = jvmti->GetClassLoader(klass, &loader);
    if (loaderError != JVMTI_ERROR_NONE) {
        AppendGameLogLine("[HHMCL/WARN] JVMTI GetClassLoader 失败，错误码=" +
                          std::to_string(static_cast<int>(loaderError)));
    }
    jclass sdlClass = nullptr;
    if (loader != nullptr) {
        jclass classLoaderClass = env->FindClass("java/lang/ClassLoader");
        if (classLoaderClass != nullptr) {
            jmethodID loadClassMethod = env->GetMethodID(
                classLoaderClass, "loadClass", "(Ljava/lang/String;)Ljava/lang/Class;");
            if (loadClassMethod != nullptr) {
                jstring sdlName = env->NewStringUTF("org.lwjgl.sdl.SDL");
                if (sdlName != nullptr) {
                    jobject loaded = env->CallObjectMethod(loader, loadClassMethod, sdlName);
                    if (env->ExceptionCheck()) {
                        env->ExceptionClear();
                        loaded = nullptr;
                    }
                    sdlClass = reinterpret_cast<jclass>(loaded);
                    env->DeleteLocalRef(sdlName);
                } else if (env->ExceptionCheck()) {
                    env->ExceptionClear();
                }
            } else if (env->ExceptionCheck()) {
                env->ExceptionClear();
            }
            env->DeleteLocalRef(classLoaderClass);
        } else if (env->ExceptionCheck()) {
            env->ExceptionClear();
        }
    } else {
        sdlClass = env->FindClass("org/lwjgl/sdl/SDL");
    }
    if (sdlClass == nullptr && env->ExceptionCheck()) {
        env->ExceptionClear();
    }
    if (sdlClass != nullptr) {
        BindSdlFromLwjglClass(env, sdlClass, true);
        env->DeleteLocalRef(sdlClass);
    } else {
        AppendGameLogLine("[HHMCL/WARN] JVMTI ClassPrepare 未能获取 org.lwjgl.sdl.SDL，跳过 SDL3 JVM 内绑定");
    }
    if (loader != nullptr) {
        env->DeleteLocalRef(loader);
    }
    if (env->ExceptionCheck()) {
        env->ExceptionClear();
    }
}

void BindSdlInputFunctionsFromLwjgl(JNIEnv *env) {
    if (env == nullptr) {
        return;
    }
    jclass sdlClass = env->FindClass("org/lwjgl/sdl/SDL");
    if (sdlClass == nullptr) {
        if (env->ExceptionCheck()) {
            env->ExceptionClear();
        }
        AppendGameLogLine("[HHMCL/WARN] 找不到 org.lwjgl.sdl.SDL，无法绑定 JVM 内 SDL3 输入函数");
        return;
    }
    BindSdlFromLwjglClass(env, sdlClass, false);
    env->DeleteLocalRef(sdlClass);
}

void JvmLauncher::RunJvmSession(const ParsedLaunchSpec &spec, const std::string &sessionId) {
    EnsureStdioRedirected(spec.gameDir);

    AppendGameLogLine("========================================");
    AppendGameLogLine("[HHMCL/Phase2.1] 启动会话: " + sessionId);
    AppendGameLogLine("[HHMCL/Phase2.1] 游戏版本: " + spec.versionId + " (MC " + spec.minecraftVersion + ")");
    AppendGameLogLine("[HHMCL/Phase2.1] JAVA_HOME: " + spec.javaHome);
    AppendGameLogLine("[HHMCL/Phase2.1] MainClass: " + spec.mainClass);
    AppendGameLogLine("[HHMCL/Phase2.1] Classpath 条目: " + std::to_string(spec.classpath.size()));
    AppendGameLogLine("[HHMCL/Phase2.1] 渲染后端: " + spec.renderer);
    AppendGameLogLine("[HHMCL/Phase2.2A] 所需 Java 主版本: " + std::to_string(spec.requiredJavaMajor));
    LogUserHeapConfiguration(spec.jvmArgs);

    HhmclFgBridgeBlock *fgBridge = GetFgBridgeBlock();
    fgBridge->activeMode.store(0, std::memory_order_relaxed);
    fgBridge->active.store(0, std::memory_order_relaxed);
    fgBridge->lastError.store(0, std::memory_order_relaxed);
    fgBridge->hasCamera.store(0, std::memory_order_relaxed);
    fgBridge->realFrames.store(0, std::memory_order_relaxed);
    fgBridge->generatedFrames.store(0, std::memory_order_relaxed);
    fgBridge->width.store(0, std::memory_order_relaxed);
    fgBridge->height.store(0, std::memory_order_relaxed);
    fgBridge->nativeFps.store(0, std::memory_order_relaxed);
    fgBridge->outputFps.store(0, std::memory_order_relaxed);
    fgBridge->lastPresentSteadyMs.store(0, std::memory_order_relaxed);
    char fgBridgeEnv[64];
    std::snprintf(fgBridgeEnv, sizeof(fgBridgeEnv), "1:0x%llx",
                  static_cast<unsigned long long>(reinterpret_cast<uintptr_t>(fgBridge)));
    setenv("HHMCL_FG_BRIDGE", fgBridgeEnv, 1);
    AppendGameLogLine(std::string("[HHMCL/FG] 控制桥已发布: HHMCL_FG_BRIDGE=") + fgBridgeEnv);

    // Wait briefly for XComponent OHNativeWindow if GamePage is still transitioning.
    for (int waitIdx = 0; waitIdx < 20 && !XComponentBridge::Instance().IsSurfaceReady(); ++waitIdx) {
        usleep(50 * 1000);
    }
    XComponentBridge::Instance().SetResolutionScale(spec.resolutionScale);
    AppendGameLogLine("[HHMCL/Phase2.4] 分辨率缩放: " +
                      std::to_string(std::lround(spec.resolutionScale * 100.0)) + "%");
    uint64_t surfW = 0;
    uint64_t surfH = 0;
    XComponentBridge::Instance().GetSurfaceSize(surfW, surfH);
    AppendGameLogLine("[HHMCL/Phase2.1] XComponent 表面状态: " +
                      std::string(XComponentBridge::Instance().IsSurfaceReady() ? "就绪" : "未就绪") +
                      " (" + std::to_string(surfW) + "x" + std::to_string(surfH) + ")");
    XComponentBridge::Instance().PublishWindowBrokerEnv();
    const char *leaseBrokerEnv = std::getenv("AMCL_NATIVE_WINDOW_LEASE_BROKER");
    uint64_t leaseWidth = 0;
    uint64_t leaseHeight = 0;
    XComponentBridge::Instance().GetSurfaceSize(leaseWidth, leaseHeight);
    AppendGameLogLine(std::string("[HHMCL/Phase2.2C2] 窗口租约环境已发布: "
                                  "AMCL_NATIVE_WINDOW_LEASE_BROKER=") +
                      (leaseBrokerEnv != nullptr ? leaseBrokerEnv : "(未设置)") +
                      "，AMCL_WINDOW_WIDTH=" + std::to_string(leaseWidth) +
                      "，AMCL_WINDOW_HEIGHT=" + std::to_string(leaseHeight));

    if (spec.requiredJavaMajor <= 0) {
        const std::string err =
            "无法确定所需 Java 主版本：LaunchSpec 缺少有效的 requiredJavaMajor，"
            "且 javaHome 中未找到可用于推断的 release 版本信息。";
        AppendGameLogLine("[HHMCL/ERROR] " + err);
        SetRunState(GameRunState::FAILED, -2, err);
        return;
    }

    const std::vector<std::string> installedHspNames = ListInstalledRuntimeHsps();
    if (!installedHspNames.empty()) {
        AppendGameLogLine("[HHMCL/Phase2.2A] 已安装的签名 HSP 清单:");
        for (const auto &hspName : installedHspNames) {
            AppendGameLogLine("[HHMCL/Phase2.2A]   " + hspName + " -> " +
                              std::string(kBundleNativeRoot) + "/" + hspName + "/libs/arm64/libjvm.so");
        }
    } else {
        AppendGameLogLine("[HHMCL/Phase2.2A] 未发现已安装的 runtime_jdk* 签名 HSP");
    }

    const std::string majorText = std::to_string(spec.requiredJavaMajor);
    const std::string expectedHspDir =
        std::string(kBundleNativeRoot) + "/runtime_jdk" + majorText + "/libs/arm64";
    std::string signedLibDir;
    std::string libJvmPath = LocateLibJvm(spec.requiredJavaMajor, signedLibDir);
    if (libJvmPath.empty()) {
        const std::string err =
            "未找到 Java " + majorText + " 的已签名 libjvm.so（期望路径: " + expectedHspDir +
            "/libjvm.so）。请先安装对应 runtime_jdk" + majorText +
            ".hsp，并在 DevEco Studio 的 Run/Debug Configuration 中开启 Deploy Multi Hap/Hsp；"
            "不会尝试 dlopen 沙箱 files/runtimes/ 下未签名的 .so。";
        AppendGameLogLine("[HHMCL/ERROR] " + err);
        SetRunState(GameRunState::FAILED, -2, err);
        return;
    }
    AppendGameLogLine("[HHMCL/Phase2.2A] 命中已签名原生库目录: " + signedLibDir);
    AppendGameLogLine("[HHMCL/Phase2.2A] 已定位已签名 libjvm.so: " + libJvmPath);

    const std::string modulesPath = JoinPath(spec.javaHome, "lib/modules");
    struct stat modulesStat{};
    const bool modulesExists =
        stat(modulesPath.c_str(), &modulesStat) == 0 && S_ISREG(modulesStat.st_mode);
    if (modulesExists) {
        AppendGameLogLine("[HHMCL/Phase2.2B] JAVA_HOME lib/modules 存在: " + modulesPath +
                          " (" + std::to_string(modulesStat.st_size) + " bytes)");
    } else {
        AppendGameLogLine("[HHMCL/ERROR] JAVA_HOME lib/modules 缺失或不可读: " + modulesPath +
                          "（签名 HSP 仅提供 .so，请确认沙箱 files/runtimes 的纯数据文件已完整解压）");
    }

    // Prepare environment variables and working directory.
    setenv("JAVA_HOME", spec.javaHome.c_str(), 1);
    setenv("_ALT_JAVA_HOME_DIR", spec.javaHome.c_str(), 1);
    setenv("SUN_BOOT_LIBRARY_PATH", signedLibDir.c_str(), 1);
    setenv("HHMCL_RENDERER", spec.renderer.c_str(), 1);

    // ArkTS loads NAPI libraries with RTLD_LOCAL; promote libhmcl_runtime.so to
    // RTLD_GLOBAL so libjvm.so can find amcl_jvm_is_embedded via dlsym(RTLD_DEFAULT, ...).
    Dl_info selfInfo{};
    const char *selfLibPath = nullptr;
    if (dladdr(reinterpret_cast<const void *>(&amcl_jvm_is_embedded), &selfInfo) != 0 &&
        selfInfo.dli_fname != nullptr && selfInfo.dli_fname[0] != '\0') {
        selfLibPath = selfInfo.dli_fname;
    } else {
        selfLibPath = "libhmcl_runtime.so";
    }
    void *selfGlobalHandle = dlopen(selfLibPath, RTLD_NOW | RTLD_GLOBAL);
    if (selfGlobalHandle != nullptr) {
        using EmbeddedCheckFn = int (*)(void);
        auto checkFn = reinterpret_cast<EmbeddedCheckFn>(dlsym(RTLD_DEFAULT, "amcl_jvm_is_embedded"));
        const int checkVal = checkFn != nullptr ? checkFn() : -1;
        AppendGameLogLine("[HHMCL/Phase2.2B] amcl_jvm_is_embedded 全局符号就绪: path=" +
                          std::string(selfLibPath) + " resolved=" +
                          std::string(checkFn != nullptr ? "true" : "false") +
                          " ret=" + std::to_string(checkVal));
    } else {
        const char *selfErr = dlerror();
        AppendGameLogLine("[HHMCL/WARN] 提升 libhmcl_runtime.so 为 RTLD_GLOBAL 失败: " +
                          std::string(selfErr != nullptr ? selfErr : "unknown"));
    }
    AppendGameLogLine("[HHMCL/Phase2.2B] SUN_BOOT_LIBRARY_PATH=" + signedLibDir);
    if (!spec.gameDir.empty()) {
        setenv("HOME", spec.gameDir.c_str(), 1);
        if (chdir(spec.gameDir.c_str()) == 0) {
            AppendGameLogLine("[HHMCL/Phase2.1] 工作目录已切换: " + spec.gameDir);
        }
    }
    for (const auto &kv : spec.env) {
        if (!kv.first.empty()) {
            setenv(kv.first.c_str(), kv.second.c_str(), 1);
        }
    }

    const std::string bundleLibs = std::string(kBundleNativeRoot) + "/libs/arm64";
    // Phase 2.2C environment: UTF-8 locale + the selected GL4ES/Zink profile.
    // Applied before building options so the sodium allocator and LWJGL lookups
    // below use the same signed-library directory.
    ApplyGameNativeEnvironment(spec, bundleLibs);
    std::vector<std::string> runtimeSearchDirs;
    auto addSearchDir = [&runtimeSearchDirs](const std::string &dir) {
        if (dir.empty()) {
            return;
        }
        if (std::find(runtimeSearchDirs.begin(), runtimeSearchDirs.end(), dir) ==
            runtimeSearchDirs.end()) {
            runtimeSearchDirs.push_back(dir);
        }
    };
    addSearchDir(signedLibDir);
    addSearchDir(bundleLibs);
    addSearchDir(spec.nativesDir);

    std::ostringstream ldPathStream;
    for (size_t i = 0; i < runtimeSearchDirs.size(); ++i) {
        if (i > 0) {
            ldPathStream << ":";
        }
        ldPathStream << runtimeSearchDirs[i];
    }
    std::string finalLdPath = ldPathStream.str();
    setenv("LD_LIBRARY_PATH", finalLdPath.c_str(), 1);
    AppendGameLogLine("[HHMCL/Phase2.2A] LD_LIBRARY_PATH=" + finalLdPath);
    AppendGameLogLine("[HHMCL/Phase2.2A] -Dsun.boot.library.path=" + signedLibDir);
    AppendGameLogLine("[HHMCL/Phase2.2A] -Djava.library.path=" + finalLdPath);

    // Flattened JDK libraries live next to libjvm.so in signedLibDir. Preload
    // the base libraries that other native JDK libraries may depend on.
    const char *const preloadNames[] = {
        "libjli.so", "libverify.so", "libjava.so", "libzip.so", "libjimage.so"
    };
    for (const char *libName : preloadNames) {
        const std::string preloadPath = JoinPath(signedLibDir, libName);
        if (!FileExists(preloadPath)) {
            AppendGameLogLine("[HHMCL/Phase2.2B] 预加载 " + std::string(libName) +
                              " 跳过: 文件不存在（" + preloadPath + "）");
            continue;
        }
        void *preloadHandle = dlopen(preloadPath.c_str(), RTLD_LAZY | RTLD_GLOBAL);
        if (preloadHandle != nullptr) {
            AppendGameLogLine("[HHMCL/Phase2.2B] 预加载 " + std::string(libName) +
                              " 成功: " + preloadPath);
        } else {
            const char *preloadError = dlerror();
            AppendGameLogLine("[HHMCL/WARN] 预加载 " + std::string(libName) + " 失败: " +
                              std::string(preloadError != nullptr ? preloadError : "unknown"));
        }
    }

    AppendGameLogLine("[HHMCL/Phase2.2A] 正在 dlopen(已签名 libjvm.so)...");
    void *jvmHandle = dlopen(libJvmPath.c_str(), RTLD_NOW | RTLD_GLOBAL);
    if (jvmHandle == nullptr) {
        const char *dlErr = dlerror();
        std::string err = "dlopen(libjvm.so) 失败: " + std::string(dlErr != nullptr ? dlErr : "unknown");
        AppendGameLogLine("[HHMCL/ERROR] " + err);
        SetRunState(GameRunState::FAILED, -3, err);
        return;
    }
    AppendGameLogLine("[HHMCL/Phase2.2A] dlopen(libjvm.so) 成功！");

    // SDL3 requires SDL_SetMainReady() when the host does not enter through SDL_main().
    const std::string sdlPreloadPath = JoinPath(bundleLibs, "libSDL3.so");
    if (FileExists(sdlPreloadPath)) {
        if (getenv("SDL_LOGGING") == nullptr) {
            setenv("SDL_LOGGING", "info", 0);
        }
        void *sdlHandle = dlopen(sdlPreloadPath.c_str(), RTLD_NOW | RTLD_GLOBAL);
        if (sdlHandle != nullptr) {
            using SdlSetMainReadyFn = void (*)(void);
            auto setMainReadyFn = reinterpret_cast<SdlSetMainReadyFn>(dlsym(sdlHandle, "SDL_SetMainReady"));
            if (setMainReadyFn != nullptr) {
                setMainReadyFn();
                AppendGameLogLine("[HHMCL/Phase2.2C2] libSDL3.so 预加载成功并已调用 SDL_SetMainReady()");
            } else {
                AppendGameLogLine("[HHMCL/WARN] libSDL3.so 中未找到 SDL_SetMainReady 符号");
            }
            BindSdlInputFunctionsFromHandle(sdlHandle);
        } else {
            const char *sdlErr = dlerror();
            AppendGameLogLine("[HHMCL/WARN] 预加载 libSDL3.so 失败: " +
                              std::string(sdlErr != nullptr ? sdlErr : "unknown"));
        }
    }

    using CreateJavaVMFn = jint (*)(JavaVM **, void **, void *);
    auto createJvmFn = reinterpret_cast<CreateJavaVMFn>(dlsym(jvmHandle, "JNI_CreateJavaVM"));
    if (createJvmFn == nullptr) {
        const char *dlErr = dlerror();
        std::string err = "dlsym(JNI_CreateJavaVM) 失败: " + std::string(dlErr != nullptr ? dlErr : "unknown");
        AppendGameLogLine("[HHMCL/ERROR] " + err);
        SetRunState(GameRunState::FAILED, -4, err);
        return;
    }

    // Build JVM option strings.
    std::vector<std::string> optionStrings;
    // HarmonyOS 7 HotSpot hardening options go first. Explicit user jvmArgs
    // for the same option always win.
    AppendHarmonyOSHotSpotOptions(spec, optionStrings);
    // Phase 2.2C-1: Linux ARM64 identity, JNA zero-unpack, LWJGL 3.4.3/SDL3
    // and renderer settings. Every property is skipped when the user supplied
    // the same property explicitly in spec.jvmArgs.
    AppendGameNativeCompatibilityOptions(spec, bundleLibs, optionStrings);
    std::ostringstream cpStream;
    cpStream << "-Djava.class.path=";
    for (size_t i = 0; i < spec.classpath.size(); ++i) {
        if (i > 0) cpStream << ":";
        cpStream << spec.classpath[i];
    }
    optionStrings.push_back(cpStream.str());
    optionStrings.push_back("-Djava.home=" + spec.javaHome);
    optionStrings.push_back("-Dsun.boot.library.path=" + signedLibDir);
    optionStrings.push_back("-Djava.library.path=" + finalLdPath);
    optionStrings.push_back("-Dorg.lwjgl.librarypath=" + finalLdPath);
    optionStrings.push_back("-Dorg.lwjgl.util.Debug=true");
    optionStrings.push_back("-Dorg.lwjgl.util.DebugLoader=true");
    optionStrings.push_back("-Djava.awt.headless=true");
    optionStrings.push_back("-Duser.home=" + spec.gameDir);
    optionStrings.push_back("-Duser.dir=" + spec.gameDir);

    // Pass user/version JVM arguments (skip -cp/-classpath which we already built cleanly).
    // Also merge two-token module flags (--add-exports <val>, etc.) into single
    // --flag=value options because JNI_CreateJavaVM does not perform CLI launcher merging.
    auto isTwoTokenModuleFlag = [](const std::string &flag) -> bool {
        return flag == "--add-exports" ||
               flag == "--add-opens" ||
               flag == "--add-reads" ||
               flag == "--add-modules" ||
               flag == "--limit-modules" ||
               flag == "--enable-native-access" ||
               flag == "--patch-module" ||
               flag == "--upgrade-module-path" ||
               flag == "--module-path";
    };
    for (size_t i = 0; i < spec.jvmArgs.size(); ++i) {
        const std::string &arg = spec.jvmArgs[i];
        if (arg == "-cp" || arg == "-classpath") {
            ++i; // Skip its value.
            continue;
        }
        if (arg.rfind("-Djava.library.path=", 0) == 0 ||
            arg.rfind("-Dorg.lwjgl.librarypath=", 0) == 0 ||
            arg.rfind("-Djava.home=", 0) == 0 ||
            arg.rfind("-Dsun.boot.library.path=", 0) == 0) {
            continue;
        }
        if (isTwoTokenModuleFlag(arg) && (i + 1) < spec.jvmArgs.size() && !spec.jvmArgs[i + 1].empty()) {
            optionStrings.push_back(arg + "=" + spec.jvmArgs[i + 1]);
            ++i;
            continue;
        }
        if (!arg.empty()) {
            optionStrings.push_back(arg);
        }
    }

    std::vector<JavaVMOption> vmOptions;
    vmOptions.reserve(optionStrings.size() + 3);
    for (auto &s : optionStrings) {
        JavaVMOption opt{};
        opt.optionString = const_cast<char *>(s.c_str());
        opt.extraInfo = nullptr;
        vmOptions.push_back(opt);
    }
    auto addHookOption = [&vmOptions](const char *name, void *hook) {
        JavaVMOption hookOption{};
        hookOption.optionString = const_cast<char *>(name);
        hookOption.extraInfo = hook;
        vmOptions.push_back(hookOption);
    };
    addHookOption("vfprintf", reinterpret_cast<void *>(&JvmVfprintfHook));
    addHookOption("exit", reinterpret_cast<void *>(&JvmExitHook));
    addHookOption("abort", reinterpret_cast<void *>(&JvmAbortHook));

    JNIEnv *env = nullptr;
    if (gCreatedJvm != nullptr) {
        const std::string err =
            "当前应用进程已运行过一次 Minecraft JVM，不能在同一进程内安全重启；"
            "请点击重新启动应用以开启新一局。";
        AppendGameLogLine("[HHMCL/ERROR] " + err);
        SetRunState(GameRunState::FAILED, -5, err);
        return;
    }
    {
        JavaVMInitArgs vmArgs{};
        vmArgs.version = JNI_VERSION_1_8;
        vmArgs.nOptions = static_cast<jint>(vmOptions.size());
        vmArgs.options = vmOptions.data();
        vmArgs.ignoreUnrecognized = JNI_TRUE;

        AppendGameLogLine("[HHMCL/Phase2.2B] 即将传入 JNI_CreateJavaVM 的完整选项（共 " +
                          std::to_string(vmOptions.size()) + " 项；敏感 token 值已屏蔽）:");
        for (size_t i = 0; i < vmOptions.size(); ++i) {
            const std::string raw = vmOptions[i].optionString != nullptr
                ? std::string(vmOptions[i].optionString) : std::string("(null)");
            std::string entry = "[HHMCL/Phase2.2B] JVM option[" + std::to_string(i) + "]: " +
                                RedactSensitiveOption(raw);
            if (vmOptions[i].extraInfo != nullptr) {
                if (raw == "vfprintf") {
                    entry += " {extraInfo=JvmVfprintfHook}";
                } else if (raw == "exit") {
                    entry += " {extraInfo=JvmExitHook}";
                } else if (raw == "abort") {
                    entry += " {extraInfo=JvmAbortHook}";
                } else {
                    entry += " {extraInfo=non-null}";
                }
            }
            AppendGameLogLine(entry);
        }
        NormalizeFatalSignalDispositions();
        AppendGameLogLine("[HHMCL/Phase2.1] 正在调用 JNI_CreateJavaVM（参数数: " +
                          std::to_string(vmOptions.size()) + "）...");
        gJvmCreateInProgress.store(true);
        JavaVM *jvm = nullptr;
        jint rc = createJvmFn(&jvm, reinterpret_cast<void **>(&env), &vmArgs);
        gJvmCreateInProgress.store(false);
        if (rc != JNI_OK || jvm == nullptr || env == nullptr) {
            std::string err = "JNI_CreateJavaVM 失败，错误码: " + std::to_string(rc);
            AppendGameLogLine("[HHMCL/ERROR] " + err);
            SetRunState(GameRunState::FAILED, rc, err);
            return;
        }
        gCreatedJvm = jvm;
        gHasCreatedJvm.store(true, std::memory_order_release);
        AppendGameLogLine("[HHMCL/Phase2.1] HotSpot OpenJDK JVM 创建成功！");
        if (spec.mainClass != "net.minecraft.client.main.Main") {
            gSdlBoundViaJvmti.store(false);
            jvmtiEnv *jvmti = nullptr;
            jint jvmtiRc = jvm->GetEnv(reinterpret_cast<void **>(&jvmti), JVMTI_VERSION_1_2);
            if (jvmtiRc != JNI_OK || jvmti == nullptr) {
                AppendGameLogLine("[HHMCL/WARN] JVMTI GetEnv 失败，无法启用 ClassPrepare 钩子；错误码=" +
                                  std::to_string(jvmtiRc));
            } else {
                static jvmtiEventCallbacks cb{};
                cb.ClassPrepare = &OnJvmtiClassPrepare;
                jvmtiError callbacksError =
                    jvmti->SetEventCallbacks(&cb, static_cast<jint>(sizeof(cb)));
                if (callbacksError != JVMTI_ERROR_NONE) {
                    AppendGameLogLine("[HHMCL/WARN] JVMTI SetEventCallbacks 失败，错误码=" +
                                      std::to_string(static_cast<int>(callbacksError)));
                } else {
                    jvmtiError enableError = jvmti->SetEventNotificationMode(
                        JVMTI_ENABLE, JVMTI_EVENT_CLASS_PREPARE, nullptr);
                    if (enableError != JVMTI_ERROR_NONE) {
                        AppendGameLogLine("[HHMCL/WARN] JVMTI SetEventNotificationMode(CLASS_PREPARE) 失败，错误码=" +
                                          std::to_string(static_cast<int>(enableError)));
                    } else {
                        AppendGameLogLine("[HHMCL/Phase2.2C3] JVMTI ClassPrepare 钩子已启用，等待 LWJGL SDL 类准备");
                    }
                }
            }
        }
    }

    SetRunState(GameRunState::RUNNING, 0, "");

    std::string jniClassName = spec.mainClass;
    for (char &c : jniClassName) {
        if (c == '.') c = '/';
    }
    AppendGameLogLine("[HHMCL/Phase2.1] 正在查找主类: " + jniClassName);
    jclass mainCls = env->FindClass(jniClassName.c_str());
    if (mainCls == nullptr) {
        DumpJavaException(env);
        std::string err = "找不到 Minecraft 主类: " + spec.mainClass;
        AppendGameLogLine("[HHMCL/ERROR] " + err);
        SetRunState(GameRunState::FAILED, -6, err);
        return;
    }

    jmethodID mainMid = env->GetStaticMethodID(mainCls, "main", "([Ljava/lang/String;)V");
    if (mainMid == nullptr) {
        DumpJavaException(env);
        std::string err = "未找到 public static void main(String[]) 方法";
        AppendGameLogLine("[HHMCL/ERROR] " + err);
        SetRunState(GameRunState::FAILED, -7, err);
        return;
    }

    jclass strCls = env->FindClass("java/lang/String");
    jobjectArray argsArray = env->NewObjectArray(static_cast<jsize>(spec.gameArgs.size()), strCls, nullptr);
    for (size_t i = 0; i < spec.gameArgs.size(); ++i) {
        jstring jArg = env->NewStringUTF(spec.gameArgs[i].c_str());
        env->SetObjectArrayElement(argsArray, static_cast<jsize>(i), jArg);
        env->DeleteLocalRef(jArg);
    }

    if (spec.mainClass == "net.minecraft.client.main.Main") {
        // For vanilla LWJGL 3.4+ SDL3 games, call SDL_SetMainReady() through LWJGL's
        // own loaded libSDL3.so instance on this exact main/render thread so HarmonyOS
        // linker namespace separation cannot leave LWJGL's SDL_MainIsReady == 0.
        jclass sdlMainCls = env->FindClass("org/lwjgl/sdl/SDLMain");
        if (sdlMainCls != nullptr) {
            jmethodID setMainReadyMid = env->GetStaticMethodID(sdlMainCls, "SDL_SetMainReady", "()V");
            if (setMainReadyMid != nullptr) {
                env->CallStaticVoidMethod(sdlMainCls, setMainReadyMid);
                if (env->ExceptionCheck()) {
                    AppendGameLogLine("[HHMCL/WARN] JNI 调用 org.lwjgl.sdl.SDLMain.SDL_SetMainReady() 异常：");
                    DumpJavaException(env);
                } else {
                    AppendGameLogLine("[HHMCL/Phase2.2C2] JNI 已在 JVM 实例中成功调用 org.lwjgl.sdl.SDLMain.SDL_SetMainReady()");
                }
            } else {
                env->ExceptionClear();
            }
            env->DeleteLocalRef(sdlMainCls);
        } else {
            env->ExceptionClear();
        }

        BindSdlInputFunctionsFromLwjgl(env);
    } else {
        AppendGameLogLine("[HHMCL/Phase2.2C2] 非原版启动器主类 " + spec.mainClass +
                          "：跳过 JNI org.lwjgl.sdl.SDLMain/SDL 调用；由 JVMTI ClassPrepare 钩子使用 LWJGL 自身 ClassLoader 的 SharedLibrary 绑定 SDL3，避免 liblwjgl.so 在 AppClassLoader 与模组加载器子 ClassLoader 之间重复加载");
    }

    AppendGameLogLine("[HHMCL/Phase2.1] 正在调用 " + spec.mainClass + ".main(" +
                      std::to_string(spec.gameArgs.size()) + " args)...");
    env->CallStaticVoidMethod(mainCls, mainMid, argsArray);

    if (env->ExceptionCheck()) {
        AppendGameLogLine("[HHMCL/Phase2.1] Minecraft 主线程抛出异常，完整堆栈如下：");
        DumpJavaException(env);
        SetRunState(GameRunState::EXITED, 1, "Minecraft 主线程因异常退出（请查看实时日志，通常是缺少 Phase 2.2 LWJGL/GLFW 渲染库或版本兼容提示）");
    } else {
        // Disarm Minecraft's 15-second post-main ClientShutdownWatchdog daemon thread
        // because our embedded HotSpot JVM stays alive inside the HarmonyOS launcher process.
        jclass watchdogCls = env->FindClass("com/mojang/blaze3d/platform/ClientShutdownWatchdog");
        if (watchdogCls == nullptr && env->ExceptionCheck()) {
            env->ExceptionClear();
        }
        if (watchdogCls != nullptr) {
            jfieldID counterFid = env->GetStaticFieldID(
                watchdogCls, "THREAD_COUNTER", "Ljava/util/concurrent/atomic/AtomicInteger;");
            if (counterFid != nullptr) {
                jobject counterObj = env->GetStaticObjectField(watchdogCls, counterFid);
                if (counterObj != nullptr) {
                    jclass atomicCls = env->FindClass("java/util/concurrent/atomic/AtomicInteger");
                    if (atomicCls != nullptr) {
                        jmethodID setMid = env->GetMethodID(atomicCls, "set", "(I)V");
                        if (setMid != nullptr) {
                            env->CallVoidMethod(counterObj, setMid, static_cast<jint>(INT32_MIN));
                            AppendGameLogLine("[HHMCL/Phase2.1] 已解除 ClientShutdownWatchdog 15s 超时守卫，避免嵌入式 JVM 误报 exit(-8)。");
                        }
                        env->DeleteLocalRef(atomicCls);
                    }
                    env->DeleteLocalRef(counterObj);
                }
            }
            env->DeleteLocalRef(watchdogCls);
        }
        if (env->ExceptionCheck()) {
            env->ExceptionClear();
        }

        AppendGameLogLine("[HHMCL/Phase2.1] Minecraft main() 已正常返回。");
        SetRunState(GameRunState::EXITED, 0, "");
    }

    env->DeleteLocalRef(argsArray);
    env->DeleteLocalRef(strCls);
    env->DeleteLocalRef(mainCls);
}

GameStatusSnapshot JvmLauncher::GetStatus() const {
    GameStatusSnapshot snap{};
    {
        std::lock_guard<std::mutex> lock(gStateMutex);
        snap.state = gRunState;
        snap.exitCode = gExitCode;
        snap.sessionId = gSessionId;
        snap.versionId = gVersionId;
        snap.lastError = gLastError;
    }
    snap.surfaceReady = XComponentBridge::Instance().IsSurfaceReady();
    XComponentBridge::Instance().GetSurfaceSize(snap.surfaceWidth, snap.surfaceHeight);
    snap.totalLogLines = GetTotalGameLogCount();
    return snap;
}

void JvmLauncher::RequestStop() {
    gStopRequested.store(true);
    AppendGameLogLine("[HHMCL/Phase2.1] 收到结束实例请求（发送 SDL 窗口关闭与退出事件）");
    XComponentBridge::Instance().PushQuitEvent();
}

} // namespace hmcl_runtime
