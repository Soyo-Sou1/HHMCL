# HHMCL 1.0.0 架构与开发规范

## 1. 模块依赖拓扑

```text
entry (HAP · ArkUI V2 界面与游戏入口)
  ├── hmcl_core (HAR · 启动器领域逻辑，不依赖 UI)
  │     └── native_runtime (HAR · C++ NAPI 原生桥接)
  ├── native_runtime
  └── runtime_jdk25 / runtime_jdk21 / runtime_jdk17 (OpenJDK ARM64 HSP)
```

- `hmcl_core` 不反向依赖 `entry`，也不引用任何 UI 组件。
- 跨模块公共类型定义在 `hmcl_core/src/main/ets/*/*Models.ets` 与 `hmcl_core/Index.ets`；新增导出需同步更新 `hmcl_core/Index.ets`。
- `entry` 负责界面与交互，通过 NAPI 调用 `native_runtime`；HSP 槽位按设备上安装的 Java 运行时选择。

## 2. 顶层目录与职责

- `AppScope/`：应用级配置、版本号与图标/名称资源。
- `entry/`：HAP 主模块；页面、状态、主题、服务，以及游戏页 `GamePage.ets`。
- `hmcl_core/`：纯 ArkTS 核心（账号认证、版本清单、下载调度、加载器安装、Mod 管理、整合包导入导出、启动参数生成）。
- `native_runtime/`：C++ NAPI 原生运行时与 HAR 封装；负责 JVM、窗口/呈现、图形、音频、输入与 GameServiceKit 协作。
- `runtime_jdk17/`、`runtime_jdk21/`、`runtime_jdk25/`：OpenJDK 17/21/25 ARM64 HSP 模块；其同步的 `.so` 不进入 Git。
- `patches/mobileglues/`：固定上游 `MobileGlues` 版本及 HHMCL 自研补丁（source of truth）。
- `tools/`：MobileGlues / 游戏原生库 / JDK HSP 的同步工具与图标生成脚本。
- `docs/`：架构与构建运行指南；`LICENSE` 为 GPL-3.0 原文；`README.md` 为发布说明。

## 3. 原生运行时分层

- **JVM 启动**：`JvmLauncher`、OpenJDK 25、HotSpot Embeddable、JNI/JVMTI 启动钩子与标准输出/错误日志落盘。
- **窗口与呈现**：`XComponentBridge` 管理 `OHNativeWindow` 生命周期、分辨率缩放、发布/租约与 SDL3 输入绑定。
- **图形**：MobileGlues → GLES 驱动桥接、Vulkan/EGL 着色器路径、FSR 与华为硬件超帧呈现。
- **音频**：OHAudio 渲染输出、OpenAL 1.1 实现（距离模型、3D 衰减、队列/静态源）。
- **输入**：GLFW 兼容 shim、SDL3 事件注入、键鼠/滚轮/双指滚动、UTF-8 文本输入（`sendTextInput`）。
- **调度与监控**：GameServiceKit 场景上报、温控与 GPU 状态、目标帧率与插帧/外插控制；状态读回通过 `NativeRuntimeClient`。

## 4. MobileGlues 上游与 HHMCL 补丁

- 上游仓库：`https://github.com/LZZLHY/MobileGlues.git`
- 锁定提交：`7cf33a1`（完整 hash `7cf33a1d57c529ecfc9fd298c754ff2870b76a7a`，含递归子模块 `glslang`、`SPIRV-Cross`、`xxhash`、`perfetto`、`ska`）。
- 同步方式：从仓库根目录运行 `node tools/sync_mobileglues.mjs`；脚本幂等克隆到 `native_runtime/src/main/cpp/third_party/MobileGlues`，检出锁定 commit，初始化递归子模块，复制 `patches/mobileglues/files/`，再应用补丁。
- 只读校验：`node tools/sync_mobileglues.mjs --check`，检查 HEAD、两个自研新增文件哈希，以及 `MobileGlues-cpp/CMakeLists.txt` / `egl/egl.cpp` 的 git diff 是否与 `patches/mobileglues/hhmcl_ohos_framegen_and_egl.patch` 完全一致。
- 上游 checkout 已被 `.gitignore` 忽略；补丁与新文件的副本在 `patches/mobileglues/` 中留档（详见 `patches/mobileglues/UPSTREAM.md`）：
  - 自研 `gl/ohos_framegen.h/.cpp`：动态加载 `libframegeneration.so` 的华为硬件超帧 GLES 引擎、控制桥与容错。
  - `CMakeLists.txt`：将超帧源文件加入 `MOBILEGLUES_CORE_SOURCES`。
  - `egl/egl.cpp`：超帧呈现接入与普通帧率统计、`EGL_GL_COLORSPACE_LINEAR` 修复 Maleoon 910 双重 Gamma 泛白、`ensureOpaquePresentAlpha` 修复 XComponent RGBA8888 alpha 冲淡。
- 构建配置在 `add_subdirectory` 前检查 MobileGlues 是否存在；缺失时 CMake 明确提示先运行同步脚本。

## 5. 同步资产与构建边界

- `node --use-system-ca tools/sync_game_native_libs.mjs`：同步 19 个游戏原生 `.so` 到 `entry/libs/arm64-v8a/`（忽略目录，不提交）。
- `node --use-system-ca tools/sync_jdk_hsp_libs.mjs --versions 25`：同步 OpenJDK 25 的 native `.so` 到 `runtime_jdk25/libs/arm64-v8a/`；`runtime_jdk17` / `runtime_jdk21` 为可选按需模块。
- 所有下载/同步产物（`.so`、`.hap`、`.hsp`、缓存、构建目录）不进入 Git。
- 本地签名配置、证书与密钥不进入 Git；`build-profile.json5` 的 `signingConfigs` 默认留空，由开发者在本机配置。

## 6. ArkTS / ArkUI V2 开发约定

1. 所有变量、参数、返回值与集合元素都使用显式类型；不使用 `any` / `unknown` 隐式推断；JSON 解析后使用明确 interface/class 断言并做空值检查。
2. 对象字面量必须有已声明的 interface/class 目标类型；不使用无类型对象字面量或内联对象类型字面量。
3. 普通对象不使用动态索引签名；键值映射使用 `Map<string, T>` 或受限 `Record<string, string>`。
4. 需要方法的模型用 `class` 或 `@ObservedV2` 类；纯 DTO 用 `interface`。
5. 不使用 `for..in`、`delete`、`Object.assign` 或对象展开；使用显式字段赋值或 `Array.forEach`。
6. catch 块中的错误按 `BusinessError` / `Object` / `String(error)` 显式转换，不抛出非错误对象。
7. 界面状态统一使用 ArkUI V2：组件 `@ComponentV2`，局部 `@Local`，外部输入 `@Param`，事件 `@Event`，跨组件响应模型 `@ObservedV2` + `@Trace`；不在同一组件混用 V1/V2 装饰器。
8. 文件路径统一使用 `PathUtils.join(...)`，避免手写 Windows 反斜杠；`@Builder` 展示动态原始属性时使用响应式子组件或 `@Param` 传递，避免按值缓存导致不刷新。
9. 所有原生输入/资产同步 API 在调用前做存在性与错误处理；不得将本机路径、设备序列号、真机标识、密钥或账号令牌写入源码、日志截图或提交内容。
