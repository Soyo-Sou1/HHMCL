export interface RuntimeHspCapabilities {
  architecture: string;
  libc: string;
  jvmEntryLibrary: string;
  signedNativeLibraries: boolean;
  modulesInSandbox: boolean;
  configurationInSandbox: boolean;
  minecraftScope: string;
}

export interface RuntimeHspInfo {
  majorVersion: number;
  moduleName: string;
  nativeLibDir: string;
  capabilities: RuntimeHspCapabilities;
}

export const majorVersion: number = 17;
export const moduleName: string = 'runtime_jdk17';
export const nativeLibDir: string = '/data/storage/el1/bundle/runtime_jdk17/libs/arm64';
export const capabilities: RuntimeHspCapabilities = {
  architecture: 'arm64',
  libc: 'musl',
  jvmEntryLibrary: 'libjvm.so',
  signedNativeLibraries: true,
  modulesInSandbox: true,
  configurationInSandbox: true,
  minecraftScope: 'Minecraft 1.17 ~ 1.20.4'
};
export const runtimeHspInfo: RuntimeHspInfo = {
  majorVersion: majorVersion,
  moduleName: moduleName,
  nativeLibDir: nativeLibDir,
  capabilities: capabilities
};
