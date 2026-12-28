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

export const majorVersion: number = 21;
export const moduleName: string = 'runtime_jdk21';
export const nativeLibDir: string = '/data/storage/el1/bundle/runtime_jdk21/libs/arm64';
export const capabilities: RuntimeHspCapabilities = {
  architecture: 'arm64',
  libc: 'musl',
  jvmEntryLibrary: 'libjvm.so',
  signedNativeLibraries: true,
  modulesInSandbox: true,
  configurationInSandbox: true,
  minecraftScope: 'Minecraft 1.20.5 ~ 1.21.x'
};
export const runtimeHspInfo: RuntimeHspInfo = {
  majorVersion: majorVersion,
  moduleName: moduleName,
  nativeLibDir: nativeLibDir,
  capabilities: capabilities
};
