import { CoreError, CoreResult, ResultFactory } from '../common/CoreTypes';
import { FileSystemHelper } from '../common/FileSystemHelper';
import { HmclLogger } from '../common/HmclLogger';
import { PathUtils } from '../common/PathUtils';
import { AccountProfile, AccountType } from '../auth/AuthModels';
import { GameInstallTask } from '../download/GameInstallTask';
import {
  GameInstance,
  IGameRepository,
  ILaunchOptionsBuilder,
  LaunchAccountSummaryInfo,
  LaunchSpec,
  LibraryEntry,
  LibraryRuleOs,
  MinecraftVersionJson
} from './GameModels';
import { GameRepository } from './GameRepository';

const LAUNCHER_NAME: string = 'HHMCL';
const LAUNCHER_VERSION: string = '1.0.0';
const DEFAULT_REQUIRED_JAVA_MAJOR: number = 8;
const DEFAULT_MIN_MEMORY_MB: number = 512;
const DEFAULT_MAX_MEMORY_MB: number = 2048;
const DEFAULT_WIDTH: string = '854';
const DEFAULT_HEIGHT: string = '480';
const CLASSPATH_SEPARATOR: string = ':';

interface RawArgumentRule {
  action?: string;
  os?: LibraryRuleOs;
  features?: Record<string, boolean>;
}

interface RawConditionalArgument {
  rules?: RawArgumentRule[];
  value?: string | string[];
}

interface RawAssetObject {
  hash?: string;
  size?: number;
}

interface RawAssetIndex {
  objects?: Record<string, RawAssetObject>;
}

interface LaunchVariablePair {
  key: string;
  value: string;
}

interface FailureCarrier {
  ok: boolean;
  error?: CoreError;
}

/**
 * HMCL-style launch option builder.
 *
 * Produces a complete LaunchSpec (schemaVersion 1) containing:
 * - classpath: every allowed Maven library under <base>/libraries + client JAR
 * - JVM arguments: -Xms/-Xmx, java.library.path, extra JVM args, version JSON
 *   arguments.jvm and (for authlib-injector accounts) -javaagent
 * - game arguments: legacy minecraftArguments and modern arguments.game with
 *   full placeholder substitution
 * - diagnostic warnings instead of crashes for missing files/JDKs
 */
export class LaunchOptionsBuilder implements ILaunchOptionsBuilder {
  private readonly repository: IGameRepository | undefined;
  private readonly featureFlags: Record<string, boolean> = {
    'has_custom_resolution': false,
    'is_demo_user': false,
    'has_quick_plays_support': false,
    'is_quick_play_singleplayer': false,
    'is_quick_play_multiplayer': false,
    'is_quick_play_realms': false
  };

  public constructor(repository?: IGameRepository) {
    this.repository = repository;
  }

  public async buildLaunchSpec(
    instance: GameInstance,
    account: AccountProfile,
    javaHome: string
  ): Promise<CoreResult<LaunchSpec>> {
    const mergedResult: CoreResult<MinecraftVersionJson> =
      await this.loadMergedVersionJson(instance);
    if (!mergedResult.ok || mergedResult.data === undefined) {
      return LaunchOptionsBuilder.copyFailure<LaunchSpec>(
        mergedResult,
        'LAUNCH_VERSION_JSON_FAILED',
        `无法加载版本 JSON: ${instance.id}`
      );
    }
    const versionJson: MinecraftVersionJson = mergedResult.data;
    const mainClass: string = versionJson.mainClass.trim();
    if (mainClass.length === 0) {
      return ResultFactory.failure<LaunchSpec>(
        'LAUNCH_NO_MAIN_CLASS',
        `版本 ${instance.id} 缺少 mainClass，无法构建启动参数`
      );
    }

    const warnings: string[] = [];
    const baseDir: string = this.repository !== undefined
      ? PathUtils.normalize(this.repository.getBaseDir())
      : PathUtils.dirname(PathUtils.dirname(PathUtils.normalize(instance.versionDir)));
    const versionsDir: string = PathUtils.join(baseDir, 'versions');
    const librariesDir: string = PathUtils.join(baseDir, 'libraries');
    const assetsDir: string = PathUtils.join(baseDir, 'assets');
    const versionDir: string = PathUtils.normalize(instance.versionDir);
    const nativesDir: string = PathUtils.join(versionDir, 'natives');
    const nativesEnsure: CoreResult<boolean> = await FileSystemHelper.ensureDir(nativesDir);
    if (!nativesEnsure.ok) {
      warnings.push(`无法创建 natives 目录: ${nativesDir}`);
    }

    let assetIndexId: string = '';
    if (versionJson.assetIndex !== undefined && versionJson.assetIndex !== null &&
      versionJson.assetIndex.id !== undefined) {
      assetIndexId = versionJson.assetIndex.id.trim();
    }
    if (assetIndexId.length === 0 && versionJson.assets !== undefined) {
      assetIndexId = versionJson.assets.trim();
    }
    if (assetIndexId.length === 0) {
      assetIndexId = 'legacy';
      warnings.push('版本 JSON 缺少 assetIndex/assets 字段，已回退为 legacy 资源索引。');
    }

    // Required Java major version.
    let requiredJavaMajor: number = DEFAULT_REQUIRED_JAVA_MAJOR;
    if (versionJson.javaVersion !== undefined && versionJson.javaVersion !== null &&
      versionJson.javaVersion.majorVersion !== undefined &&
      versionJson.javaVersion.majorVersion > 0) {
      requiredJavaMajor = Math.floor(versionJson.javaVersion.majorVersion);
    }

    // Client JAR selection (Fabric/Forge child versions inherit parent's jar).
    let clientJarPath: string = PathUtils.normalize(instance.jarPath);
    if (!FileSystemHelper.isFileSync(clientJarPath)) {
      const parentJar: string = PathUtils.join(
        versionsDir,
        instance.minecraftVersion,
        instance.minecraftVersion + '.jar'
      );
      if (FileSystemHelper.isFileSync(parentJar)) {
        clientJarPath = parentJar;
      }
    }

    // Classpath: allowed Java libraries (child-first from merged JSON) + client.
    const classpath: string[] = [];
    const seenEntries: string[] = [];
    const libraries: LibraryEntry[] =
      (versionJson.libraries !== undefined && Array.isArray(versionJson.libraries))
        ? versionJson.libraries
        : [];
    for (const library of libraries) {
      if (library === undefined || library === null ||
        typeof library.name !== 'string' || library.name.length === 0) {
        continue;
      }
      if (!LaunchOptionsBuilder.isClasspathLibraryAllowed(library)) {
        continue;
      }
      const relativePath: string | undefined =
        LaunchOptionsBuilder.resolveLibraryRelativePath(library);
      if (relativePath === undefined) {
        warnings.push(`无法解析依赖库路径: ${library.name}`);
        continue;
      }
      const fullPath: string = PathUtils.join(librariesDir, relativePath);
      if (seenEntries.indexOf(fullPath) >= 0) {
        continue;
      }
      seenEntries.push(fullPath);
      classpath.push(fullPath);
      if (!FileSystemHelper.isFileSync(fullPath)) {
        warnings.push(`缺少依赖库: ${fullPath}`);
      }
    }
    if (seenEntries.indexOf(clientJarPath) < 0) {
      classpath.push(clientJarPath);
    }
    if (!FileSystemHelper.isFileSync(clientJarPath)) {
      warnings.push(`未找到客户端 JAR: ${clientJarPath}，请先安装该版本。`);
    }
    if (!FileSystemHelper.isDirectorySync(assetsDir)) {
      warnings.push(`未找到资源目录: ${assetsDir}，请先安装资源文件。`);
    } else {
      const assetIndexFile: string =
        PathUtils.join(assetsDir, 'indexes', assetIndexId + '.json');
      if (!FileSystemHelper.isFileSync(assetIndexFile)) {
        warnings.push(`未找到资源索引文件: ${assetIndexFile}`);
      } else {
        const assetIndexRead: CoreResult<string> = await FileSystemHelper.readText(assetIndexFile);
        if (assetIndexRead.ok && assetIndexRead.data !== undefined) {
          try {
            const parsedAssetIndex: RawAssetIndex = JSON.parse(assetIndexRead.data) as RawAssetIndex;
            const assetObjects: Record<string, RawAssetObject> | undefined = parsedAssetIndex.objects;
            if (assetObjects !== undefined && assetObjects !== null) {
              const assetNames: string[] = Object.keys(assetObjects);
              const seenHashes: Record<string, boolean> = {};
              let missingAssetFiles: number = 0;
              for (const assetName of assetNames) {
                const assetObject: RawAssetObject | undefined = assetObjects[assetName];
                if (assetObject === undefined) {
                  continue;
                }
                const assetHash: string | undefined = assetObject.hash;
                if (assetHash === undefined || assetHash.length < 2) {
                  continue;
                }
                if (seenHashes[assetHash] === true) {
                  continue;
                }
                seenHashes[assetHash] = true;
                const assetFile: string = PathUtils.join(
                  assetsDir, 'objects', assetHash.substring(0, 2), assetHash);
                if (!FileSystemHelper.isFileSync(assetFile)) {
                  missingAssetFiles++;
                }
              }
              if (missingAssetFiles > 0) {
                warnings.push(
                  `缺少 ${missingAssetFiles} 个游戏资源文件，请先前往「下载」页重新安装以自动补全`);
              }
            }
          } catch (error) {
            warnings.push(`无法解析资源索引文件: ${assetIndexFile}`);
          }
        } else {
          warnings.push(`无法读取资源索引文件: ${assetIndexFile}`);
        }
      }
    }

    // JDK diagnostics.
    const normalizedJavaHome: string = javaHome.trim().length > 0
      ? PathUtils.normalize(javaHome.trim())
      : '';
    if (normalizedJavaHome.length === 0) {
      warnings.push(`未配置 Java 运行时目录（需要 Java ${requiredJavaMajor}），请安装并选择 OHOS OpenJDK。`);
    } else {
      const javaBinary: string = PathUtils.join(normalizedJavaHome, 'bin', 'java');
      if (!FileSystemHelper.isFileSync(javaBinary)) {
        warnings.push(
          `未找到 Java 可执行文件: ${javaBinary}，需要 Java ${requiredJavaMajor}（请确认 OHOS OpenJDK 已正确安装）。`
        );
      } else {
        const actualMajor: number = await this.detectJavaMajor(normalizedJavaHome);
        if (actualMajor > 0 && actualMajor !== requiredJavaMajor) {
          warnings.push(
            `当前 JDK 主版本为 Java ${actualMajor}，但该版本要求 Java ${requiredJavaMajor}，可能导致启动失败。`
          );
        }
      }
    }

    // Variables used for placeholder substitution.
    const userType: string = LaunchOptionsBuilder.userTypeFor(account.type);
    const versionType: string = versionJson.type !== undefined && versionJson.type.length > 0
      ? versionJson.type
      : 'release';
    const classpathString: string = classpath.join(CLASSPATH_SEPARATOR);
    const variables: LaunchVariablePair[] = [
      { key: '${auth_player_name}', value: account.username },
      { key: '${profile_name}', value: account.username },
      { key: '${auth_uuid}', value: account.uuid },
      { key: '${auth_access_token}', value: account.accessToken },
      { key: '${auth_session}', value: 'token:' + account.accessToken + ':' + account.uuid },
      { key: '${user_type}', value: userType },
      { key: '${version_name}', value: instance.id },
      { key: '${version_type}', value: versionType },
      { key: '${game_directory}', value: PathUtils.normalize(instance.gameDir) },
      { key: '${assets_root}', value: assetsDir },
      { key: '${game_assets}', value: PathUtils.join(assetsDir, 'virtual', assetIndexId) },
      { key: '${assets_index_name}', value: assetIndexId },
      { key: '${natives_directory}', value: nativesDir },
      { key: '${library_directory}', value: librariesDir },
      { key: '${classpath}', value: classpathString },
      { key: '${classpath_separator}', value: CLASSPATH_SEPARATOR },
      { key: '${launcher_name}', value: LAUNCHER_NAME },
      { key: '${launcher_version}', value: LAUNCHER_VERSION },
      { key: '${primary_jar}', value: clientJarPath },
      { key: '${resolution_width}', value: DEFAULT_WIDTH },
      { key: '${resolution_height}', value: DEFAULT_HEIGHT },
      { key: '${user_properties}', value: '{}' }
    ];

    // JVM arguments.
    const jvmArgs: string[] = [];
    let minMemory: number = instance.settings.minMemoryMb;
    let maxMemory: number = instance.settings.maxMemoryMb;
    if (!(minMemory > 0)) {
      minMemory = DEFAULT_MIN_MEMORY_MB;
      warnings.push(`最小内存配置无效，已回退为 ${DEFAULT_MIN_MEMORY_MB}MB。`);
    }
    if (!(maxMemory > 0)) {
      maxMemory = DEFAULT_MAX_MEMORY_MB;
      warnings.push(`最大内存配置无效，已回退为 ${DEFAULT_MAX_MEMORY_MB}MB。`);
    }
    if (maxMemory < minMemory) {
      const previousMin: number = minMemory;
      minMemory = maxMemory;
      maxMemory = previousMin;
      warnings.push(`最小内存大于最大内存，已自动交换为 -Xms${minMemory}m -Xmx${maxMemory}m。`);
    }
    jvmArgs.push(`-Xms${Math.floor(minMemory)}m`);
    jvmArgs.push(`-Xmx${Math.floor(maxMemory)}m`);
    jvmArgs.push(`-Djava.library.path=${nativesDir}`);

    if (instance.settings.extraJvmArgs !== undefined) {
      for (const extraJvm of instance.settings.extraJvmArgs) {
        if (typeof extraJvm === 'string' && extraJvm.length > 0) {
          jvmArgs.push(this.substitute(extraJvm, variables));
        }
      }
    }

    // Version JSON arguments.jvm (modern versions), without duplicate
    // classpath / java.library.path tokens which are managed by LaunchSpec.
    const versionJvmArgs: string[] = [];
    if (versionJson.arguments !== undefined && versionJson.arguments !== null) {
      this.collectArgumentEntries(versionJson.arguments.jvm, variables, versionJvmArgs);
    }
    for (const arg of versionJvmArgs) {
      if (arg.length === 0) {
        continue;
      }
      if (arg === '-cp' || arg === '-classpath' || arg === '--class-path' ||
        arg === classpathString ||
        arg.indexOf('${classpath}') >= 0 ||
        arg.startsWith('-Djava.library.path=')) {
        continue;
      }
      jvmArgs.push(arg);
    }

    // authlib-injector for external login accounts.
    if (account.type === AccountType.AUTHLIB_INJECTOR) {
      const authServerUrl: string =
        account.authServerUrl !== undefined ? account.authServerUrl.trim() : '';
      if (authServerUrl.length === 0) {
        warnings.push('外置登录账号缺少 authServerUrl，无法附加 authlib-injector -javaagent 参数。');
      } else {
        const foundJar: string = await this.findAuthlibInjectorJar(baseDir);
        let agentJarPath: string = '';
        if (foundJar.length > 0) {
          agentJarPath = foundJar;
        } else {
          agentJarPath = PathUtils.join(baseDir, 'authlib-injector.jar');
          warnings.push(
            `外置登录需要 authlib-injector.jar，但未找到该文件；已生成 -javaagent 占位路径 ${agentJarPath}，请下载后放入该位置。`
          );
        }
        jvmArgs.push(`-javaagent:${agentJarPath}=${authServerUrl}`);
      }
    }

    // Game arguments.
    const gameArgs: string[] = [];
    if (versionJson.minecraftArguments !== undefined &&
      versionJson.minecraftArguments.trim().length > 0) {
      const legacyTokens: string[] = LaunchOptionsBuilder.splitWhitespace(versionJson.minecraftArguments);
      for (const token of legacyTokens) {
        gameArgs.push(this.substitute(token, variables));
      }
    }
    if (versionJson.arguments !== undefined && versionJson.arguments !== null) {
      this.collectArgumentEntries(versionJson.arguments.game, variables, gameArgs);
    }
    if (instance.settings.extraGameArgs !== undefined) {
      for (const extraGame of instance.settings.extraGameArgs) {
        if (typeof extraGame === 'string' && extraGame.length > 0) {
          gameArgs.push(this.substitute(extraGame, variables));
        }
      }
    }

    const env: Record<string, string> = {};
    const accountSummary: LaunchAccountSummaryInfo = {
      username: account.username,
      uuid: account.uuid,
      accountType: account.type
    };
    const spec: LaunchSpec = {
      schemaVersion: 1,
      versionId: instance.id,
      minecraftVersion: instance.minecraftVersion.length > 0
        ? instance.minecraftVersion
        : instance.id,
      gameDir: PathUtils.normalize(instance.gameDir),
      assetsDir: assetsDir,
      assetIndex: assetIndexId,
      nativesDir: nativesDir,
      javaHome: normalizedJavaHome,
    requiredJavaMajor: requiredJavaMajor,
    renderer: instance.settings.renderer,
    resolutionScale: instance.settings.resolutionScale !== undefined
      ? Math.min(1.0, Math.max(0.35, instance.settings.resolutionScale))
      : 1.0,
    mainClass: mainClass,
      classpath: classpath,
      jvmArgs: jvmArgs,
      gameArgs: gameArgs,
      env: env,
      accountSummary: accountSummary,
      warnings: warnings
    };
    if (warnings.length > 0) {
      HmclLogger.getInstance().warn(
        'LaunchOptionsBuilder',
        `启动参数构建完成但有 ${warnings.length} 条诊断警告: ${instance.id}`
      );
    }
    return ResultFactory.success<LaunchSpec>(spec);
  }

  // ---------------------------------------------------------------------------
  // Version JSON loading
  // ---------------------------------------------------------------------------

  private async loadMergedVersionJson(instance: GameInstance): Promise<CoreResult<MinecraftVersionJson>> {
    if (this.repository !== undefined) {
      return await this.repository.loadMergedVersionJson(instance.id);
    }
    const baseDir: string = PathUtils.dirname(PathUtils.dirname(PathUtils.normalize(instance.versionDir)));
    const repository: GameRepository = new GameRepository(baseDir);
    return await repository.loadMergedVersionJson(instance.id);
  }

  // ---------------------------------------------------------------------------
  // Argument rules and substitution
  // ---------------------------------------------------------------------------

  private collectArgumentEntries(
    entries: Array<string | Record<string, Object>> | undefined,
    variables: LaunchVariablePair[],
    output: string[]
  ): void {
    if (entries === undefined || !Array.isArray(entries)) {
      return;
    }
    for (const entry of entries) {
      if (typeof entry === 'string') {
        if (entry.length > 0) {
          output.push(this.substitute(entry, variables));
        }
        continue;
      }
      if (entry === undefined || entry === null) {
        continue;
      }
      const conditional: RawConditionalArgument = entry as RawConditionalArgument;
      if (!this.evaluateArgumentRules(conditional.rules)) {
        continue;
      }
      const value: string | string[] | undefined = conditional.value;
      if (typeof value === 'string') {
        if (value.length > 0) {
          output.push(this.substitute(value, variables));
        }
      } else if (Array.isArray(value)) {
        for (const item of value) {
          if (typeof item === 'string' && item.length > 0) {
            output.push(this.substitute(item, variables));
          }
        }
      }
    }
  }

  private evaluateArgumentRules(rules?: RawArgumentRule[]): boolean {
    if (rules === undefined || rules.length === 0) {
      return true;
    }
    for (const rule of rules) {
      if (rule === undefined || rule === null) {
        continue;
      }
      if (this.argumentRuleMatches(rule)) {
        return rule.action === 'allow';
      }
    }
    return false;
  }

  private argumentRuleMatches(rule: RawArgumentRule): boolean {
    if (!GameInstallTask.ruleOsMatches(rule.os)) {
      return false;
    }
    if (rule.features !== undefined && rule.features !== null) {
      const keys: string[] = Object.keys(rule.features);
      for (const key of keys) {
        const expected: boolean = rule.features[key] === true;
        const actual: boolean = this.featureFlags[key] === true;
        if (actual !== expected) {
          return false;
        }
      }
    }
    return true;
  }

  private substitute(input: string, variables: LaunchVariablePair[]): string {
    let result: string = input;
    for (const pair of variables) {
      if (result.indexOf(pair.key) >= 0) {
        result = result.split(pair.key).join(pair.value);
      }
    }
    return result;
  }

  // ---------------------------------------------------------------------------
  // Libraries / classpath helpers
  // ---------------------------------------------------------------------------

  private static isClasspathLibraryAllowed(library: LibraryEntry): boolean {
    if (!GameInstallTask.evaluateLibraryRules(library.rules)) {
      return false;
    }
    const parts: string[] = library.name.split(':');
    if (parts.length >= 4) {
      const classifier: string = parts[3].toLowerCase();
      if (classifier === 'natives' || classifier.startsWith('natives-')) {
        return false;
      }
    }
    if (library.natives !== undefined && library.natives !== null &&
      Object.keys(library.natives).length > 0) {
      const hasArtifact: boolean = library.downloads !== undefined &&
        library.downloads !== null && library.downloads.artifact !== undefined;
      if (!hasArtifact) {
        return false;
      }
    }
    return true;
  }

  private static resolveLibraryRelativePath(library: LibraryEntry): string | undefined {
    const artifactPath: string | undefined =
      (library.downloads !== undefined && library.downloads !== null &&
        library.downloads.artifact !== undefined && library.downloads.artifact !== null)
        ? library.downloads.artifact.path
        : undefined;
    if (artifactPath !== undefined && artifactPath.trim().length > 0) {
      const normalized: string = PathUtils.normalize(artifactPath.trim());
      if (normalized === '.' || normalized.startsWith('../') || normalized === '..' ||
        PathUtils.isAbsolute(normalized)) {
        return undefined;
      }
      return normalized;
    }
    return GameInstallTask.deriveLibraryRelativePath(library.name);
  }

  // ---------------------------------------------------------------------------
  // JDK / authlib helpers
  // ---------------------------------------------------------------------------

  private async detectJavaMajor(javaHome: string): Promise<number> {
    const releasePath: string = PathUtils.join(javaHome, 'release');
    if (!FileSystemHelper.isFileSync(releasePath)) {
      return 0;
    }
    const readResult: CoreResult<string> = await FileSystemHelper.readText(releasePath);
    if (!readResult.ok || readResult.data === undefined) {
      return 0;
    }
    const lines: string[] = readResult.data.split('\r\n').join('\n').split('\n');
    for (const line of lines) {
      const trimmed: string = line.trim();
      if (trimmed.startsWith('JAVA_VERSION=')) {
        let value: string = trimmed.substring('JAVA_VERSION='.length).trim();
        if (value.startsWith('"') && value.endsWith('"') && value.length >= 2) {
          value = value.substring(1, value.length - 1);
        } else if (value.startsWith("'") && value.endsWith("'") && value.length >= 2) {
          value = value.substring(1, value.length - 1);
        }
        return LaunchOptionsBuilder.parseJavaMajor(value);
      }
    }
    return 0;
  }

  public static parseJavaMajor(version: string): number {
    const trimmed: string = version.trim();
    if (trimmed.length === 0) {
      return 0;
    }
    let start: number = 0;
    if (trimmed.startsWith('1.')) {
      start = 2;
    }
    let digits: string = '';
    for (let i = start; i < trimmed.length; i++) {
      const ch: string = trimmed.charAt(i);
      if (ch >= '0' && ch <= '9') {
        digits += ch;
      } else {
        break;
      }
    }
    if (digits.length === 0) {
      return 0;
    }
    let value: number = 0;
    for (let i = 0; i < digits.length; i++) {
      value = value * 10 + (digits.charCodeAt(i) - 48);
    }
    return value;
  }

  private async findAuthlibInjectorJar(baseDir: string): Promise<string> {
    const rootCandidate: string = PathUtils.join(baseDir, 'authlib-injector.jar');
    if (FileSystemHelper.isFileSync(rootCandidate)) {
      return rootCandidate;
    }
    const librariesDir: string = PathUtils.join(baseDir, 'libraries');
    if (!FileSystemHelper.isDirectorySync(librariesDir)) {
      return '';
    }
    return await this.findJarRecursive(librariesDir, 0);
  }

  private async findJarRecursive(dir: string, depth: number): Promise<string> {
    if (depth > 6) {
      return '';
    }
    const listResult: CoreResult<string[]> = await FileSystemHelper.listDir(dir);
    if (!listResult.ok || listResult.data === undefined) {
      return '';
    }
    for (const name of listResult.data) {
      const fullPath: string = PathUtils.join(dir, name);
      if (FileSystemHelper.isDirectorySync(fullPath)) {
        const nested: string = await this.findJarRecursive(fullPath, depth + 1);
        if (nested.length > 0) {
          return nested;
        }
      } else {
        const lower: string = name.toLowerCase();
        if (lower.startsWith('authlib-injector') && lower.endsWith('.jar')) {
          return fullPath;
        }
      }
    }
    return '';
  }

  private static userTypeFor(accountType: AccountType): string {
    if (accountType === AccountType.MICROSOFT) {
      return 'msa';
    }
    if (accountType === AccountType.AUTHLIB_INJECTOR) {
      return 'mojang';
    }
    return 'legacy';
  }

  private static splitWhitespace(input: string): string[] {
    const tokens: string[] = [];
    let current: string = '';
    for (let i = 0; i < input.length; i++) {
      const code: number = input.charCodeAt(i);
      if (code === 32 || code === 9 || code === 10 || code === 13) {
        if (current.length > 0) {
          tokens.push(current);
          current = '';
        }
      } else {
        current += input.charAt(i);
      }
    }
    if (current.length > 0) {
      tokens.push(current);
    }
    return tokens;
  }

  private static copyFailure<T>(
    source: FailureCarrier,
    fallbackCode: string,
    fallbackMessage: string
  ): CoreResult<T> {
    if (source.error !== undefined) {
      return ResultFactory.failure<T>(source.error.code, source.error.message, source.error.detail);
    }
    return ResultFactory.failure<T>(fallbackCode, fallbackMessage);
  }
}
