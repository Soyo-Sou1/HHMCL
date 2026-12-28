#ifndef HMCL_RUNTIME_CONTRACT_H
#define HMCL_RUNTIME_CONTRACT_H

#include <cstdint>
#include <string>
#include <vector>

namespace hmcl_runtime {

struct EnvironmentProbeResult {
    std::string abi;
    std::string libcType;
    bool jitMemoryWritableAndExecutable;
    int64_t totalMemoryMb;
    int64_t pageSizeBytes;
    std::string phase;
    std::string diagnostics;
};

struct LaunchValidationResult {
    bool valid;
    std::string summary;
    std::string errorCode;
};

enum class GameRunState {
    IDLE = 0,
    STARTING = 1,
    RUNNING = 2,
    EXITED = 3,
    FAILED = 4
};

struct GameStatusSnapshot {
    GameRunState state;
    int32_t exitCode;
    std::string sessionId;
    std::string versionId;
    std::string lastError;
    bool surfaceReady;
    uint64_t surfaceWidth;
    uint64_t surfaceHeight;
    uint64_t totalLogLines;
};

enum class InputEventKind {
    KEY = 1,
    MOUSE_BUTTON = 2,
    MOUSE_MOTION = 3,
    POINTER_ABS = 4,
    MOUSE_WHEEL = 5,
    QUIT = 6,
    TEXT_CHAR = 7
};

struct GameInputEvent {
    InputEventKind kind;
    int32_t code;       // GLFW key code or mouse button (0=L, 1=R, 2=M)
    bool pressed;       // For KEY / MOUSE_BUTTON
    double dx;          // For MOUSE_MOTION
    double dy;          // For MOUSE_MOTION
    int64_t timestampMs;
};

// Shared logging ring buffer accessible by both JVM runner and XComponent bridge.
void AppendGameLogLine(const std::string &line, bool mirrorToFile = true);
std::vector<std::string> DrainGameLogLines(size_t maxLines);
void ClearGameLogLines();
uint64_t GetTotalGameLogCount();
std::string EscapeJsonString(const std::string &input);

} // namespace hmcl_runtime

#endif // HMCL_RUNTIME_CONTRACT_H
