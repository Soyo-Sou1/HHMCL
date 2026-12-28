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

export const majorVersion: number = 25;
export const moduleName: string = 'runtime_jdk25';
export const nativeLibDir: string = '/data/storage/el1/bundle/runtime_jdk25/libs/arm64';
export const capabilities: RuntimeHspCapabilities = {
  architecture: 'arm64',
  libc: 'musl',
  jvmEntryLibrary: 'libjvm.so',
  signedNativeLibraries: true,
  modulesInSandbox: true,
  configurationInSandbox: true,
  minecraftScope: 'Minecraft 26.4.1+'
};
export const runtimeHspInfo: RuntimeHspInfo = {
  majorVersion: majorVersion,
  moduleName: moduleName,
  nativeLibDir: nativeLibDir,
  capabilities: capabilities
};
