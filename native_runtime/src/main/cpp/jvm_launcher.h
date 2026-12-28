#ifndef HMCL_JVM_LAUNCHER_H
#define HMCL_JVM_LAUNCHER_H

#include "runtime_contract.h"
#include <string>
#include <utility>
#include <vector>

namespace hmcl_runtime {

struct ParsedLaunchSpec {
    std::string versionId;
    std::string minecraftVersion;
    std::string gameDir;
    std::string assetsDir;
    std::string nativesDir;
    std::string javaHome;
    int32_t requiredJavaMajor = 0;
    std::string renderer;
    double resolutionScale = 1.0;
    std::string mainClass;
    std::vector<std::string> classpath;
    std::vector<std::string> jvmArgs;
    std::vector<std::string> gameArgs;
    std::vector<std::pair<std::string, std::string>> env;
};

class JvmLauncher {
public:
    static JvmLauncher &Instance();

    bool StartAsync(const std::string &specJson, std::string &sessionIdOut, std::string &messageOut);
    GameStatusSnapshot GetStatus() const;
    void RequestStop();
    static bool HasCreatedJvm();

private:
    JvmLauncher() = default;
    static void *JvmThreadEntry(void *arg);
    void RunJvmSession(const ParsedLaunchSpec &spec, const std::string &sessionId);
    void EnsureStdioRedirected(const std::string &gameDir);
    static void *StdioReaderEntry(void *arg);
};

} // namespace hmcl_runtime

#endif // HMCL_JVM_LAUNCHER_H
