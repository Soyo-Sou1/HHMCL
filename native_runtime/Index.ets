import nativeLib from 'libhmcl_runtime.so';

export interface NativeEnvironmentProbe {
  abi: string;
  libcType: string;
  jitAllowed: boolean;
  totalMemoryMb: number;
  pageSizeBytes: number;
  phase: string;
  diagnostics: string;
}

export interface NativeValidationResult {
  valid: boolean;
  errorCode: string;
  summary: string;
}

export interface NativeLaunchStubResult {
  launched: boolean;
  code: string;
  message: string;
}

export interface NativeGameLaunchResult {
  launched: boolean;
  sessionId: string;
  message: string;
}

export interface NativeGameState {
  state: string;
  exitCode: number;
  sessionId: string;
  versionId: string;
  lastError: string;
  surfaceReady: boolean;
  surfaceWidth: number;
  surfaceHeight: number;
  totalLogLines: number;
}

export interface NativeFrameGenStatus {
  requestedMode: number;
  activeMode: number;
  active: number;
  lastError: number;
  realFrames: number;
  generatedFrames: number;
  nativeFps: number;
  outputFps: number;
  width: number;
  height: number;
  hasCamera: number;
}

export class NativeRuntimeClient {
  public static probeEnvironment(): NativeEnvironmentProbe {
    const raw: string = nativeLib.probeEnvironment();
    return JSON.parse(raw) as NativeEnvironmentProbe;
  }

  public static validateLaunchSpec(specJson: string): NativeValidationResult {
    const raw: string = nativeLib.validateLaunchSpec(specJson);
    return JSON.parse(raw) as NativeValidationResult;
  }

  public static launchGameStub(specJson: string): NativeLaunchStubResult {
    const raw: string = nativeLib.launchGameStub(specJson);
    return JSON.parse(raw) as NativeLaunchStubResult;
  }

  public static launchGame(specJson: string): NativeGameLaunchResult {
    const raw: string = nativeLib.launchGame(specJson);
    return JSON.parse(raw) as NativeGameLaunchResult;
  }

  public static getGameState(): NativeGameState {
    const raw: string = nativeLib.getGameState();
    return JSON.parse(raw) as NativeGameState;
  }

  public static pollGameLogs(maxLines: number): string[] {
    const raw: string = nativeLib.pollGameLogs(maxLines);
    return JSON.parse(raw) as string[];
  }

  public static sendKeyEvent(glfwKey: number, pressed: boolean): void {
    nativeLib.sendKeyEvent(glfwKey, pressed);
  }

  public static sendMouseButton(button: number, pressed: boolean): void {
    nativeLib.sendMouseButton(button, pressed);
  }

  public static sendMouseMotion(dx: number, dy: number): void {
    nativeLib.sendMouseMotion(dx, dy);
  }

  public static sendPointerAbsolute(xNorm: number, yNorm: number): void {
    nativeLib.sendPointerAbsolute(xNorm, yNorm);
  }

  public static sendMouseWheel(deltaY: number): void {
    nativeLib.sendMouseWheel(deltaY);
  }

  public static sendTextInput(text: string): void {
    nativeLib.sendTextInput(text);
  }

  public static isCursorGrabbed(): boolean {
    return nativeLib.isCursorGrabbed();
  }

  public static isTextInputDemanded(): boolean {
    return nativeLib.isTextInputDemanded();
  }

  public static needsProcessRestart(): boolean {
    try {
      return nativeLib.needsProcessRestart();
    } catch (error) {
      return false;
    }
  }

  public static setResolutionScale(scale: number): void {
    nativeLib.setResolutionScale(scale);
  }

  public static requestStopGame(): void {
    nativeLib.requestStopGame();
  }

  public static setFrameGenMode(mode: number): boolean {
    return nativeLib.setFrameGenMode(mode);
  }

  public static getFrameGenStatus(): NativeFrameGenStatus {
    const raw: string = nativeLib.getFrameGenStatus();
    return JSON.parse(raw) as NativeFrameGenStatus;
  }
}
