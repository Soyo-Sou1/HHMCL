# HHMCL 1.0.0 编译、同步与真机运行指南

适用环境：**HarmonyOS 7（API 26.0.0）**、DevEco Studio 26.0.0+、Native NDK 与 ohpm/hvigor 命令行工具。以下命令默认在仓库根目录 `<Repo_Root>` 执行。

## 1. 环境准备

1. 安装 DevEco Studio 26.0.0 或更高版本，包含 HarmonyOS 7 / API 26 SDK、ArkTS 编译器、Native NDK 与 Hvigor。
2. 安装 Git、Node.js（DevEco Studio 自带即可）与 Python 3（仅重新生成图标时需要）。
3. 在 DevEco Studio 中打开 `<Repo_Root>`，等待或手动执行 `ohpm install` 同步 HAR/HSP 依赖。

## 2. 编译前同步（3 步）

以下资产体积大或来自独立上游，不纳入 Git；请在构建前同步：

### 2.1 MobileGlues 上游源码与 HHMCL 补丁

```powershell
node tools/sync_mobileglues.mjs
```

脚本会幂等克隆 `https://github.com/LZZLHY/MobileGlues.git` 到 `native_runtime/src/main/cpp/third_party/MobileGlues`，检出锁定 commit `7cf33a1`，执行 `git submodule update --init --recursive`，复制 `patches/mobileglues/files/` 下的自研 `gl/ohos_framegen` 文件，并应用 `patches/mobileglues/hhmcl_ohos_framegen_and_egl.patch`。已应用补丁时自动跳过；可随时只读校验：

```powershell
node tools/sync_mobileglues.mjs --check
```

补丁包含华为硬件超帧（`libframegeneration.so` GLES 引擎）、`EGL_GL_COLORSPACE_LINEAR` 的 Maleoon 910 双重 Gamma 泛白修复，以及 `ensureOpaquePresentAlpha` 的 XComponent RGBA8888 alpha 修复。`native_runtime/src/main/cpp/CMakeLists.txt` 会在目录缺失时给出 `FATAL_ERROR` 并提示先运行本脚本。

### 2.2 游戏原生 `.so`

```powershell
node --use-system-ca tools/sync_game_native_libs.mjs
```

同步 19 个 OHOS ARM64 游戏原生库到 `entry/libs/arm64-v8a/`（同步输出不提交到 Git）。可使用 `--force` 忽略本机缓存重新下载。

### 2.3 OpenJDK 25 HSP 原生库

```powershell
node --use-system-ca tools/sync_jdk_hsp_libs.mjs --versions 25
```

将 OpenJDK 25 的 `.so` 同步到 `runtime_jdk25/libs/arm64-v8a/`。`runtime_jdk17` 与 `runtime_jdk21` 是可选按需模块，仅在需要对应 Java 版本时运行 `--versions 17,21,25` 或 `--versions 17` / `--versions 21` 同步；`lib/modules`、`conf` 等纯数据由启动器在设备沙盒中下载。

> 上述同步资产与缓存已被 `.gitignore` 忽略。请勿把手动放入的 `.so`、运行时归档或缓存提交到 Git。

## 3. 签名、权限与依赖

- 在本地配置自己的华为 DevEco 调试/发布签名。仓库的 `build-profile.json5` 默认 `signingConfigs: []`，不含任何密码、私钥或证书；请勿提交本地签名目录、证书、密钥库或包含签名密码的配置。
- 如需启用 OpenJDK JIT 的可写可执行内存权限：自行在 `entry/src/main/module.json5` 中取消注释 `ohos.permission.kernel.ALLOW_WRITABLE_CODE_MEMORY`，并在华为开发者后台/Profile 中申请对应的受限权限。调试或受限权限未获批准时，HotSpot JIT 会被内核阻止，可退回 `-Xint` 纯解释器模式。
- 运行时依赖需在设备上安装对应的 `runtime_jdk25` HSP（或按需安装 17/21 版本）；首次打开工程时执行 `ohpm install`。

## 4. 构建 HAP

```powershell
$env:DEVECO_SDK_HOME='<DevEco_Studio_Path>/sdk'
$env:PATH='<DevEco_Studio_Path>/tools/node;<DevEco_Studio_Path>/tools/ohpm/bin;<DevEco_Studio_Path>/tools/hvigor/bin;' + $env:PATH
Set-Location '<Repo_Root>'
hvigorw assembleHap --mode module -p module=entry@default -p product=default -p buildMode=debug --no-daemon
```

也可在 DevEco Studio 中执行 `Build Hap(s)/APP(s)` 或运行 `entry`。`hvigorw` / `ohpm` 会在构建时同步 `BuildProfile.ets` 与 `oh-package-lock.json5`，版本字段应与 `oh-package.json5` 一致（HHMCL 1.0.0）。

构建产物（被 Git 忽略）：

- `entry/build/default/outputs/default/entry-default-signed.hap`
- `runtime_jdk25/build/default/outputs/default/runtime_jdk25-default-signed.hsp`

## 5. 安装到真机

连接开启开发者模式的 HarmonyOS 7 手机后，先确认设备在线再安装 HAP/HSP：

```powershell
$hdc='<DevEco_Studio_Path>/sdk/default/openharmony/toolchains/hdc.exe'
& $hdc list targets
& $hdc shell 'aa force-stop com.hmcl.harmony'
& $hdc install -r '<Repo_Root>\entry\build\default\outputs\default\entry-default-signed.hap' '<Repo_Root>\runtime_jdk25\build\default\outputs\default\runtime_jdk25-default-signed.hsp'
```

若设备锁屏，请先手动解锁后重试。真机上 `bundleName` 为 `com.hmcl.harmony`。

## 6. 首次运行验证

- 设置页 → Native Runtime 探针：确认 `ABI: arm64-v8a`、`Libc: musl`、内存与 JIT 权限状态。
- 账号管理：添加离线账号、外置登录或配置微软 Device Code 正版登录。
- 下载中心：切换 BMCLAPI / Mojang 下载源，拉取版本清单并下载原版、Fabric、Forge 或 NeoForge。
- Mod 管理：Modrinth 搜索、本地 `.jar` 导入与启停。
- 主页 → 启动预检：查看 `LaunchSpec`、Classpath、JVM/Game 参数与 Native 校验；首次运行 JVM 后，再次启动会按需重置进程并续接自动启动。
- 游戏内设置：分辨率缩放、HUD 键位编辑、性能目标、华为超帧状态与 FPS 悬浮胶囊、双指滚动与聊天输入法。

## 7. 常见问题

- **CMake 报 `MobileGlues is not synchronized`**：从仓库根目录运行 `node tools/sync_mobileglues.mjs`；不要只手动复制第三方目录。
- **补丁校验失败**：运行 `node tools/sync_mobileglues.mjs --check` 查看是 HEAD、新增文件哈希还是 git diff 不匹配；补丁副本位于 `patches/mobileglues/`。不要直接依赖未留档的第三方工作树修改。
- **缺少 `entry/libs/arm64-v8a/*.so` 或 `runtime_jdk25/libs/...`**：重新执行第 2 步对应的同步脚本。
- **真机提示无 JIT 权限或启动失败**：确认 `entry/src/main/module.json5` 中权限已取消注释，且所用签名/Profile 已获得受限权限；否则使用解释器模式。
- **重新生成应用图标**：`python tools/generate_oak_log_icon.py --jar <path-to-minecraft.jar>`；外部副本通过 `--export-dir <dir>` 显式指定，默认仅写入仓库内资源。
