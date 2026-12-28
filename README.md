<p align="center"><img src="./hhmcl_icon.png" width="140" alt="HHMCL Icon" /></p>

# HHMCL 1.0.0 — Hello!Harmony MCL

**Hello!Harmony Minecraft Launcher（HHMCL）** 是面向 **HarmonyOS 7（API 26）** 的原生 Minecraft: Java Edition 启动器与运行环境。界面使用 ArkTS / ArkUI V2，核心业务使用 ArkTS HAR，游戏拉起、图形、音频与输入由 C++ NAPI 原生层实现。

当前版本：**1.0.0** · 开源协议：**GNU General Public License v3.0（GPL-3.0）**

**##作者本人说**：本启动器由本人进行神秘的许愿式编程（Gemini 4 Neon主Agent，由DeepSeek V4.1 Flash 1214协同）完成，测试环境有限，不保证本人以后会维护，因为我不会自己写代码（）；不保证其他设备运行没有问题，因为我自己只有一台Pura 70（）；不保证低版本下不出问题，因为本人现在只测试了26.2-26.4.1的原版和Fabric版本（）

## 实机预览

<table>
  <tr>
    <td align="center" width="34%">
      <img src="./docs/images/preview_launcher_home.jpg" width="240" alt="HHMCL 启动器主界面" /><br />
      <sub>启动器主界面（HarmonyOS 7 · ArkUI V2）</sub>
    </td>
    <td align="center" width="66%">
      <img src="./docs/images/preview_ingame_framegen.jpg" width="520" alt="Minecraft 26.3 实机画面与华为硬件超帧" /><br />
      <sub>Minecraft 26.3 实机运行（FCL 触控 + 华为硬件超帧 40 → 79 FPS）</sub>
    </td>
  </tr>
</table>

## 核心特性

- **HarmonyOS 7 原生架构**：ArkUI V2 声明式界面、HAR/HAP 模块化工程、C++ NAPI 原生运行时，深度适配鸿蒙窗口、安全区、旋转方向与系统栏。
- **OpenJDK 25 运行时**：集成 ARM64 OpenJDK 25 + LWJGL，借助 Embeddable HotSpot 与 JNI/JVMTI 拉起 Minecraft: Java Edition；同时提供可选的 runtime_jdk17 / runtime_jdk21 兼容模块。
- **MobileGlues / Vulkan 图形栈**：通过 MobileGlues 将 OpenGL ES 调用桥接到目标设备图形能力，支持 Vulkan 渲染路径与自定义分辨率缩放，在保持游戏像素锐利的同时降低渲染负载。
- **华为 GameServiceKit 性能调度与硬件超帧**：调用 `GameServiceKit` 上报游戏场景、温控与 GPU 状态；通过动态加载 `libframegeneration.so` 接入华为硬件超帧引擎，支持关闭 / 插帧 / 外插模式、目标帧率 60/90/120 FPS、原生与输出 FPS 实时显示及游戏内切换。
- **多版本装载器安装**：支持 Vanilla、Fabric、Forge、NeoForge 的版本与依赖安装，以及对应 Java 运行时选择。
- **整合包导入导出**：支持 Modpack 的检查、导入、导出与临时文件管理。
- **多种账号登录**：支持微软正版登录、外置（Authlib-Injector）登录与离线登录；皮肤与账号信息保存在本地。
- **FCL 风格触控操作**：提供可编辑的虚拟按键 HUD、方向键、动作键、物品栏、视角/指针模式、触控板双指滚动、键位布局导入导出与缩放控制。
- **游戏内聊天输入法适配**：支持中英文输入、中文拼音候选、指令输入、退格与发送；键盘弹出时平滑顶起游戏画面并保持原生聊天框可见。
- **原生音频与输入**：OHAudio 音频输出、OpenAL 空间音效、SDL3 与 GLFW 兼容输入层、原生游戏内文本注入。
- **完整启动器体验**：版本隔离、内存设置、下载源切换、日志查看、运行环境诊断、主题切换与预检弹窗。

## 系统要求

- 设备：已开启开发者模式的 HarmonyOS 7（API 26）真机；推荐使用 HUAWEI Pura 70 或同级设备。
- 开发环境：DevEco Studio 26.0.0+，HarmonyOS 7 / API 26 SDK 与 Native NDK。
- 原生运行时签名请使用华为开发者账号自行配置；若启用 OpenJDK JIT，还需申请可写可执行内存权限（详见下方构建指引）。

## 模块架构

```text
<Repo_Root>
├── AppScope/                 应用级配置、应用名称与 app_icon 资源
├── entry/                    HAP 主模块：ArkUI V2 页面、启动器状态与原生运行入口
├── hmcl_core/                HAR 核心库：认证、下载、版本/加载器安装、Mod 与 LaunchSpec 生成
├── native_runtime/           C++ NAPI 原生运行时与 HAR 封装
├── runtime_jdk17/            OpenJDK 17 ARM64 运行时 HSP
├── runtime_jdk21/            OpenJDK 21 ARM64 运行时 HSP
├── runtime_jdk25/            OpenJDK 25 ARM64 运行时 HSP
├── tools/                    构建辅助、图标生成与运行环境工具
├── docs/                     架构与构建说明
├── LICENSE                   GPL-3.0 官方英文协议原文
└── hhmcl_icon.png            应用图标
```

### 运行时分层

- **界面层（`entry`）**：ArkUI V2 页面（首页、版本、下载、Mod、账号、设置、游戏页），以及 HmclNavigationShell、设置页、游戏内控制面板等。
- **业务层（`hmcl_core`）**：与界面解耦的启动器核心，负责微软/外置/离线认证、版本与 Java 清单、下载调度、Fabric/Forge/NeoForge 安装、Mod 管理、整合包导入导出与 `LaunchSpec` 生成。
- **原生层（`native_runtime`）**：
  - JVM 启动器：`JvmLauncher`、内嵌 OpenJDK 25、JNI/JVMTI 启动与输出重定向。
  - 窗口/呈现：`XComponentBridge`、OHNativeWindow 生命周期、分辨率缩放、SDL/EGL 呈现桥接。
  - 图形：MobileGlues 与 Vulkan / EGL 兼容层；华为超帧与 FSR 呈现路径。
  - 音频：OHAudio 输出、OpenAL 1.1 实现（含 3D 空间衰减）。
  - 输入：GLFW 兼容 shim、SDL3 事件注入、键盘/鼠标/滚轮/文本输入（`sendTextInput`）。
  - GameServiceKit：性能场景上报、温控/GPU 状态、目标帧率与硬件超帧控制。

## 本地编译指引

### 1. 准备环境

建议安装 DevEco Studio 26.0.0+（含 HarmonyOS 7 SDK、Native NDK 与 ohpm/hvigor 命令行工具），并准备 Git、Node.js（DevEco Studio 自带即可）与 Python 3（仅重新生成图标时需要）。在仓库根目录 `<Repo_Root>` 执行：

```powershell
cd <Repo_Root>
ohpm install
```

如需重新生成应用图标，可运行仅依赖 Python 3 标准库的脚本（不使用 Pillow）。通过 `--jar` 或 `MINECRAFT_JAR` 指定包含橡木原木纹理的 Minecraft jar；默认仅写入仓库内资源，外部副本通过 `--export-dir` 显式指定：

```powershell
python tools/generate_oak_log_icon.py --jar <path-to-minecraft.jar>
```

### 2. 编译前同步（3 步）

以下大体积上游源码与运行时 `.so` 不纳入 Git；请在 `ohpm install` 后、`hvigorw` 构建前依次完成：

1. 拉取锁定的 MobileGlues 上游并自动应用华为超帧/色彩修复补丁：

   ```powershell
   node tools/sync_mobileglues.mjs
   ```

   脚本会幂等克隆上游、检出 `7cf33a1`、初始化递归子模块、复制自研 `gl/ohos_framegen.h/.cpp` 并应用 `patches/mobileglues/hhmcl_ohos_framegen_and_egl.patch`。补丁包含华为硬件超帧（`libframegeneration.so` GLES 引擎）、`EGL_GL_COLORSPACE_LINEAR` 修复 Maleoon 910 双重 Gamma 泛白，以及 `ensureOpaquePresentAlpha` 修复 XComponent RGBA8888 alpha 冲淡画面。可用 `node tools/sync_mobileglues.mjs --check` 只读校验。
2. 同步 19 个游戏原生 `.so`：

   ```powershell
   node --use-system-ca tools/sync_game_native_libs.mjs
   ```
3. 同步 OpenJDK 25 的 `.so`：

   ```powershell
   node --use-system-ca tools/sync_jdk_hsp_libs.mjs --versions 25
   ```

   `runtime_jdk17` / `runtime_jdk21` 为可选按需同步模块，可按需运行 `--versions 17,21`（或 `--versions 17` / `--versions 21`）。同步产物（`entry/libs/arm64-v8a/`、`runtime_jdk*/libs/arm64-v8a/`、缓存）均被 `.gitignore` 忽略。

### 3. 配置签名与 JIT 权限（务必本地保管）

本仓库的 `build-profile.json5` 默认 `signingConfigs` 为空，不包含任何密码或密钥。请在本地自行配置华为 DevEco 调试/发布签名，并**不要提交**以下内容：

- 本地签名材料目录及本地签名配置文件（`.gitignore` 已屏蔽相关路径）
- `*.jks`、`*.keystore`、`*.p12`、`*.p7b`、`*.cer`、`*.csr`
- `build-profile.json5` 中若未来加入 `signingConfigs` 密码，请改用本地配置或模板，不要直接提交敏感信息
- `build/`、`runtime_jdk*/build/`、`runtime_jdk*/.cxx/`、`oh_modules/`、`.hvigor/`、`.cxx/`、`*.hap`、`*.hsp`、`*.so`

相关规则已写入 `.gitignore`。

**OpenJDK JIT 可写可执行内存权限**：若需启用 JIT，请自行在 `entry/src/main/module.json5` 取消注释 `ohos.permission.kernel.ALLOW_WRITABLE_CODE_MEMORY`，并在华为开发者后台 / 调试 Profile 中为应用申请对应的受限权限。若受限权限未获批准，HotSpot JIT 会被内核阻止，可退回 `-Xint` 纯解释器模式。

### 4. 构建 HAP

```powershell
$env:DEVECO_SDK_HOME='<DevEco_Studio_Path>/sdk'
$env:PATH='<DevEco_Studio_Path>/tools/node;<DevEco_Studio_Path>/tools/ohpm/bin;<DevEco_Studio_Path>/tools/hvigor/bin;' + $env:PATH
cd <Repo_Root>
hvigorw assembleHap --mode module -p module=entry@default -p product=default -p buildMode=debug --no-daemon
```

构建产物默认位于：

- `entry/build/default/outputs/default/entry-default-signed.hap`
- `runtime_jdk25/build/default/outputs/default/runtime_jdk25-default-signed.hsp`

### 5. 安装到真机

连接开启开发者模式的 HarmonyOS 7 设备后：

```powershell
$hdc='<DevEco_Studio_Path>/sdk/default/openharmony/toolchains/hdc.exe'
& $hdc shell 'aa force-stop com.hmcl.harmony'
& $hdc install -r '<Repo_Root>/entry/build/default/outputs/default/entry-default-signed.hap' '<Repo_Root>/runtime_jdk25/build/default/outputs/default/runtime_jdk25-default-signed.hsp'
```

> 若设备锁屏，请先手动解锁。`native_runtime` 的 C++ 运行时依赖 MobileGlues、游戏原生库与 OpenJDK HSP 原生库，请先按上文第 2 步执行对应同步脚本；MobileGlues 自研补丁位于 `patches/mobileglues/`，其说明见 `patches/mobileglues/UPSTREAM.md`。首次构建需要自行配置签名与 NDK 路径，且 `runtime_jdk*` 的同步原生库不会提交到仓库。

## 版本信息

- `AppScope/app.json5`: `versionName = 1.0.0`, `versionCode = 1000000`
- `entry` / `hmcl_core` / `native_runtime` 包版本：`1.0.0`
- 启动参数与 User-Agent 统一使用 `HHMCL/1.0.0`
- 应用显示名称：`Hello!Harmony MCL`
- 开源协议：`GPL-3.0`

## 开源协议（GPL-3.0）

本项目以 **GNU General Public License v3.0（GPL-3.0）** 发布。完整英文协议原文见仓库根目录 [`LICENSE`](./LICENSE)。

你可以自由使用、学习、修改与再分发本软件；任何修改版本或衍生作品均须保留原始版权声明，并以同等的 GPL-3.0 协议开源。分发目标代码时，须按 GPL-3.0 要求提供对应的完整源代码。本软件按“现状”提供，不附带任何明示或默示的担保（NO WARRANTY）。

- GPL-3.0 官方文档：<https://www.gnu.org/licenses/gpl-3.0.html>
- 协议原文：<https://www.gnu.org/licenses/gpl-3.0.txt>

## 上游与开源致谢

感谢以下开源项目与社区（排名不分先后）：

- [HMCL（Hello Minecraft! Launcher）](https://github.com/HMCL-dev/HMCL)
- **Fold Craft Launcher（FCL）**
- **MobileGlues**
- **LWJGL**
- **OpenJDK**
- 以及 Minecraft 社区中提供模组加载器、下载源与工具支持的开源贡献者

本项目并非这些上游项目的官方版本；其各自的代码、名称与商标归相应作者或组织所有。

## 免责声明

**Minecraft** 是 **Mojang Synergies AB / Microsoft** 的商标。本项目为独立社区开源项目，与 Mojang、Microsoft 或华为均**无官方隶属、赞助或背书关系**。使用本项目或参与游戏需要你自行拥有合法有效的 Minecraft: Java Edition 账号或离线使用权限（取决于具体场景），并遵守相应最终用户许可协议。

## 贡献

欢迎提交 Issue 与 Pull Request。提交代码前请确认：

- 未加入任何签名密钥、密码、个人设备标识或未获授权的二进制文件
- 保留 GPL-3.0 版权与许可声明
- 修改经过 `hvigorw assembleHap` 编译验证
- 新增第三方代码/资源时注明来源与许可证

-本Readme由AI编写
