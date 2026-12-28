import { common, Want } from '@kit.AbilityKit';
import { KeyboardAvoidMode } from '@kit.ArkUI';
import { BusinessError } from '@kit.BasicServicesKit';
import { LaunchSpec } from 'hmcl_core';
import {
  NativeFrameGenStatus,
  NativeGameLaunchResult,
  NativeGameState,
  NativeRuntimeClient
} from 'native_runtime';
import { AppChrome, appChrome } from '../state/AppChrome';
import { copyTextToClipboard, LauncherStore, launcherStore } from '../state/LauncherStore';
import {
  HudBuiltinState,
  HudCustomButton,
  HudLayoutLoadResult,
  HudLayoutStore
} from '../state/HudLayoutStore';
import { HUD_KEY_PRESETS, HudKeyPreset } from '../state/HudKeyPresets';
import { gamePerformanceService } from '../services/GamePerformanceService';

const MAX_LOG_LINES: number = 800;
const LOG_POLL_BATCH: number = 100;
const POLL_INTERVAL_MS: number = 150;

const GLFW_KEY_SPACE: number = 32;
const GLFW_KEY_A: number = 65;
const GLFW_KEY_D: number = 68;
const GLFW_KEY_E: number = 69;
const GLFW_KEY_S: number = 83;
const GLFW_KEY_W: number = 87;
const GLFW_KEY_Q: number = 81;
const GLFW_KEY_T: number = 84;
const GLFW_KEY_ESCAPE: number = 256;
const GLFW_KEY_ENTER: number = 257;
const GLFW_KEY_TAB: number = 258;
const GLFW_KEY_BACKSPACE: number = 259;
const GLFW_KEY_F3: number = 292;
const GLFW_KEY_F5: number = 294;
const GLFW_KEY_LEFT_SHIFT: number = 340;

const MOUSE_BUTTON_LEFT: number = 0;
const MOUSE_BUTTON_RIGHT: number = 1;

const INPUT_MODE_AUTO: number = 0;
const INPUT_MODE_TOUCH: number = 1;
const INPUT_MODE_VIEW: number = 2;
const LOOK_SENSITIVITY: number = 1.15;
const LOOK_MOVE_CANCEL_DISTANCE: number = 3.0;
const LOOK_TOTAL_TRAVEL_CANCEL: number = 4.5;
const LOOK_LONG_PRESS_MS: number = 360;
const LOG_AUTO_HIDE_DELAY_MS: number = 3200;

const FCL_EDGE_GAP: number = 12;
const FCL_TOP_GAP: number = 6;
const FCL_TOP_SIDE_GAP: number = 8;
const FCL_TOP_KEY_HEIGHT: number = 34;
const FCL_TOP_KEY_RADIUS: number = 10;
const FCL_TOP_KEY_GAP: number = 8;
const FCL_TOP_ESC_WIDTH: number = 54;
const FCL_TOP_SMALL_WIDTH: number = 54;
const FCL_TOP_TAB_WIDTH: number = 52;
const FCL_TOP_MODE_WIDTH: number = 56;
const FCL_TOP_Q_SIZE: number = 42;
const FCL_TOP_CHAT_WIDTH: number = 54;
const FCL_MENU_BALL_SIZE: number = 38;
const FCL_MENU_PANEL_WIDTH: number = 360;
const FCL_EDIT_BAR_WIDTH: number = 476;
const FCL_SELECTED_BAR_WIDTH: number = 380;
const FCL_ADD_PANEL_WIDTH: number = 620;
const FCL_DPAD_SIZE: number = 152;
const FCL_DPAD_CENTER_RADIUS: number = 24;
const FCL_DPAD_AXIS_RATIO: number = 0.382;
const FCL_CONTROL_SIZE: number = 48;
const FCL_CONTROL_GAP: number = 10;
const HOTBAR_KEYS: number[] = [49, 50, 51, 52, 53, 54, 55, 56, 57];
const HOTBAR_SLOT_WIDTH: number = 36;
const HOTBAR_SLOT_HEIGHT: number = 40;
const HOTBAR_FLASH_MS: number = 120;
const FCL_BAG_SIZE: number = 38;
const FCL_BAG_GAP: number = 10;
const FCL_INVENTORY_STRIP_WIDTH: number = 48;
const FCL_INVENTORY_STRIP_BUTTON_HEIGHT: number = 46;
const FCL_INVENTORY_STRIP_GAP: number = 8;
const INVENTORY_CLICK_LEFT: number = 0;
const INVENTORY_CLICK_RIGHT: number = 1;
const INVENTORY_POINTER_DIRECT: number = 0;
const INVENTORY_POINTER_TRACKPAD: number = 1;
const INVENTORY_LONG_PRESS_MS: number = 320;
const INVENTORY_DRAG_THRESHOLD: number = 5.0;
const TRACKPAD_SENSITIVITY: number = 1.2;
const TWO_FINGER_SCROLL_STEP_VP: number = 18;

const HUD_ID_DPAD: string = 'dpad';
const HUD_ID_ACTION_USE: string = 'actionUse';
const HUD_ID_ACTION_ATTACK: string = 'actionAttack';
const HUD_ID_ACTION_JUMP: string = 'actionJump';
const HUD_ID_ACTION_SNEAK: string = 'actionSneak';
const HUD_ID_ESC: string = 'escBtn';
const HUD_ID_F3: string = 'f3Btn';
const HUD_ID_F5: string = 'f5Btn';
const HUD_ID_CHAT: string = 'chatBtn';
const HUD_ID_TAB: string = 'tabBtn';
const HUD_ID_MODE: string = 'modeBtn';
const HUD_ID_DROP: string = 'dropBtn';
const HUD_ID_BAG: string = 'bagBtn';
const HUD_ID_MENU_BALL: string = 'menuBall';
const HUD_ID_INV_ASSIST: string = 'invAssistBar';
const HUD_LAYOUT_IDS: string[] = [
  HUD_ID_INV_ASSIST, HUD_ID_DPAD, HUD_ID_ACTION_USE, HUD_ID_ACTION_ATTACK,
  HUD_ID_ACTION_JUMP, HUD_ID_ACTION_SNEAK, HUD_ID_ESC, HUD_ID_F3, HUD_ID_F5,
  HUD_ID_CHAT, HUD_ID_TAB, HUD_ID_MODE, HUD_ID_DROP, HUD_ID_BAG,
  HUD_ID_MENU_BALL
];

const PRESS_ESC: number = 1 << 0;
const PRESS_F3: number = 1 << 1;
const PRESS_F5: number = 1 << 2;
const PRESS_TOP_Q: number = 1 << 3;
const PRESS_CHAT: number = 1 << 4;
const PRESS_TAB: number = 1 << 5;
const PRESS_MODE_TOP: number = 1 << 6;
// 原 PRESS_MENU_BALL 位（MenuBall 改用字符串按压态后专用于性能目标）
const PRESS_PERF_FPS_60: number = 1 << 7;
const PRESS_USE: number = 1 << 8;
const PRESS_ATTACK: number = 1 << 9;
const PRESS_JUMP: number = 1 << 10;
const PRESS_SNEAK_HOLD: number = 1 << 11;
const PRESS_BAG: number = 1 << 12;
const PRESS_INV_CLICK: number = 1 << 13;
const PRESS_INV_SHIFT: number = 1 << 14;
const PRESS_INV_Q: number = 1 << 15;
const PRESS_INV_POINTER: number = 1 << 16;
const PRESS_PANEL_CLOSE: number = 1 << 17;
const PRESS_PANEL_AUTO: number = 1 << 18;
const PRESS_PANEL_TOUCH: number = 1 << 19;
const PRESS_PANEL_VIEW: number = 1 << 20;
const PRESS_PANEL_RES_50: number = 1 << 21;
const PRESS_PANEL_RES_65: number = 1 << 22;
const PRESS_PANEL_RES_75: number = 1 << 23;
const PRESS_PANEL_RES_85: number = 1 << 24;
const PRESS_PANEL_RES_100: number = 1 << 25;
const PRESS_PANEL_LOG: number = 1 << 26;
const PRESS_PANEL_RETURN: number = 1 << 27;
const PRESS_PANEL_EXIT: number = 1 << 28;
const PRESS_PANEL_EDIT: number = 1 << 29;
// 原 PRESS_EDIT_RESET / PRESS_EDIT_SAVE 位（编辑条改用字符串按压态后专用于性能目标）
const PRESS_PERF_FPS_90: number = 1 << 30;
const PRESS_PERF_FPS_120: number = 1 << 31;

@ComponentV2
struct GamePanelToggleButton {
  @Param label: string = '';
  @Param active: boolean = false;
  @Param buttonWidth: number = 80;
  @Param buttonHeight: number = 32;
  @Param corner: number = 8;
  @Param fontSize: number = 11;
  @Event onSelect: () => void = () => {};
  @Local pressed: boolean = false;

  private updatePressed(event: TouchEvent): void {
    if (event.type === TouchType.Down) {
      this.pressed = true;
    } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
      this.pressed = false;
    }
  }

  build() {
    Button(this.label)
      .width(this.buttonWidth)
      .height(this.buttonHeight)
      .fontSize(this.fontSize)
      .fontWeight(FontWeight.Medium)
      .fontColor('#FFFFFF')
      .padding(0)
      .backgroundColor((this.pressed || this.active) ? '#4DFFFFFF' : '#1FFFFFFF')
      .border({ width: 1, color: this.active ? '#99FFFFFF' : '#59FFFFFF' })
      .borderRadius(this.corner)
      .stateEffect(false)
      .onTouch((event: TouchEvent) => {
        this.updatePressed(event);
      })
      .onClick(() => {
        this.onSelect();
      })
  }
}

@ComponentV2
struct GamePanelActionButton {
  @Param label: string = '';
  @Param buttonWidth: number = 160;
  @Param buttonHeight: number = 36;
  @Param corner: number = 10;
  @Param fontSize: number = 12;
  @Param danger: boolean = false;
  @Param accent: boolean = false;
  @Event onTrigger: () => void = () => {};
  @Local pressed: boolean = false;

  private updatePressed(event: TouchEvent): void {
    if (event.type === TouchType.Down) {
      this.pressed = true;
    } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
      this.pressed = false;
    }
  }

  build() {
    Button(this.label)
      .width(this.buttonWidth)
      .height(this.buttonHeight)
      .fontSize(this.fontSize)
      .fontWeight(this.accent ? FontWeight.Bold : FontWeight.Medium)
      .fontColor('#FFFFFF')
      .padding(0)
      .backgroundColor(this.pressed ? '#4DFFFFFF'
        : (this.accent ? '#3D60A5FA' : (this.danger ? '#66B91C1C' : '#1FFFFFFF')))
      .border({
        width: this.accent ? 1.2 : 1,
        color: this.accent ? '#CC60A5FA'
          : (this.danger ? (this.pressed ? '#99FFFFFF' : '#80FF6B6B') : '#59FFFFFF')
      })
      .borderRadius(this.corner)
      .stateEffect(false)
      .onTouch((event: TouchEvent) => {
        this.updatePressed(event);
      })
      .onClick(() => {
        this.onTrigger();
      })
  }
}

/**
 * Phase 2.1 full-screen game page.
 *
 * Layers (bottom -> top):
 *   1. XComponent SURFACE backed by the hmcl_runtime OHNativeWindow.
 *   2. Full-screen virtual controls + right-half camera touch layer.
 *   3. FCL classic portable HUD: minimal wireframe keys + always-on floating menu ball.
 *   4. Collapsible translucent real-time JVM + Minecraft log terminal.
 */
@Entry
@ComponentV2
struct GamePage {
  @Local store: LauncherStore = launcherStore;
  @Local chrome: AppChrome = appChrome;
  @Local logLines: string[] = [];
  @Local statusText: string = 'starting';
  @Local versionId: string = '';
  @Local exitCode: number = 0;
  @Local lastError: string = '';
  @Local surfaceWidth: number = 0;
  @Local surfaceHeight: number = 0;
  @Local controlsVisible: boolean = true;
  @Local logPanelVisible: boolean = true;
  @Local copyHint: string = '';
  @Local viewWidth: number = 0;
  @Local viewHeight: number = 0;
  @Local cursorGrabbed: boolean = false;
  @Local inputModeOverride: number = INPUT_MODE_AUTO;
  @Local cursorScreenX: number = -1;
  @Local cursorScreenY: number = -1;
  @Local cursorPressed: boolean = false;
  @Local inventoryClickMode: number = INVENTORY_CLICK_LEFT;
  @Local inventoryShiftLocked: boolean = false;
  @Local inventoryPointerMode: number = INVENTORY_POINTER_DIRECT;
  @Local sneakLocked: boolean = false;
  @Local dpadTouching: boolean = false;
  @Local resolutionScale: number = 1.0;
  @Local menuPanelVisible: boolean = false;
  @Local stoppingInstance: boolean = false;
  @Local hudPressedMask: number = 0;
  @Local frameGenStatus: NativeFrameGenStatus = {
    requestedMode: 0,
    activeMode: 0,
    active: 0,
    lastError: 0,
    realFrames: 0,
    generatedFrames: 0,
    nativeFps: 0,
    outputFps: 0,
    width: 0,
    height: 0,
    hasCamera: 0
  };
  @Local fpsHudVisible: boolean = true;
  @Local chatImeActive: boolean = false;
  @Local chatImeText: string = ' ';
  @Local hotbarFlashIndex: number = -1;
  @Local builtinLayout: HudBuiltinState[] = [];
  @Local customButtons: HudCustomButton[] = [];
  @Local selectedHudId: string = '';
  @Local heldHudIds: string[] = [];
  @Local latchedHudIds: string[] = [];
  @Local pressedUiKeys: string[] = [];
  @Local addPanelVisible: boolean = false;
  @Local addPresetId: string = '';
  @Local addLabelDraft: string = '';
  @Local addToggleMode: boolean = false;
  @Local addDragCamera: boolean = false;
  @Local addScalePercent: number = 100;
  @Local layoutEditMode: boolean = false;
  @Local editDragId: string = '';

  private launchRejected: boolean = false;
  private pollTimer: number = -1;
  private lastFrameGenStatusRefreshMs: number = 0;
  private scrollTimer: number = -1;
  private logScroller: Scroller = new Scroller();
  private lookTouchId: number = -1;
  private lookDownX: number = 0;
  private lookDownY: number = 0;
  private lookTotalTravel: number = 0;
  private lastLookX: number = 0;
  private lastLookY: number = 0;
  private lookMoved: boolean = false;
  private lookLongPressTimer: number = -1;
  private lookAttackHeld: boolean = false;
  private activeKeyCodes: Set<number> = new Set<number>();
  private activeMouseButtons: Set<number> = new Set<number>();
  private hudDragTouchIds: Map<string, number> = new Map<string, number>();
  private hudDragLastX: Map<string, number> = new Map<string, number>();
  private hudDragLastY: Map<string, number> = new Map<string, number>();
  private pointerTouchId: number = -1;
  private pointerDownX: number = 0;
  private pointerDownY: number = 0;
  private pointerLastX: number = 0;
  private pointerLastY: number = 0;
  private pointerMoved: boolean = false;
  private pointerLongPressTimer: number = -1;
  private pointerLongPressFired: boolean = false;
  private pointerDragButton: number = -1;
  private pointerInitialButton: number = MOUSE_BUTTON_LEFT;
  private twoFingerScrollActive: boolean = false;
  private scrollTouchIdA: number = -1;
  private scrollTouchIdB: number = -1;
  private scrollLastAx: number = 0;
  private scrollLastAy: number = 0;
  private scrollLastBx: number = 0;
  private scrollLastBy: number = 0;
  private twoFingerScrollAccumY: number = 0;
  private moveStickTouchId: number = -1;
  private moveCenterCandidate: boolean = false;
  private moveForward: boolean = false;
  private moveBackward: boolean = false;
  private moveLeft: boolean = false;
  private moveRight: boolean = false;
  private hotbarFlashTimer: number = -1;
  private layoutFilesDir: string = '';
  private layoutLoadAttempted: boolean = false;
  private builtinsInitialized: boolean = false;
  private customButtonSeq: number = 1;
  private editDragTouchId: number = -1;
  private editDragOffsetX: number = 0;
  private editDragOffsetY: number = 0;
  private autoLogHideDone: boolean = false;
  private autoLogHideScheduled: boolean = false;
  private autoLogHideTimer: number = -1;
  private inputErrorLogged: boolean = false;
  private stopRequested: boolean = false;
  private cleanExitReturning: boolean = false;
  private gamingSceneReported: boolean = false;
  private chatImeLastCommitted: string = ' ';
  private chatImeEverSawKeyboard: boolean = false;
  private chatImeController: TextInputController = new TextInputController();

  aboutToAppear(): void {
    appChrome.enterGameMode();
    try {
      this.getUIContext().setKeyboardAvoidMode(KeyboardAvoidMode.NONE);
    } catch (error) {
    }
    this.loadHudLayout();
    gamePerformanceService.enterLoadingScene(this.surfaceWidth, this.surfaceHeight);
    this.beginGameLaunch();
    this.startPolling();
  }

  aboutToDisappear(): void {
    this.closeChatIme();
    this.gamingSceneReported = false;
    gamePerformanceService.exitGamingScene();
    this.stopPolling();
    this.cancelAutoLogHideTimer();
    this.cancelLookLongPressTimer();
    this.clearHotbarFlash();
    if (this.scrollTimer !== -1) {
      clearTimeout(this.scrollTimer);
      this.scrollTimer = -1;
    }
    this.releaseAllInputs();
    this.lookTouchId = -1;
    this.pointerTouchId = -1;
    this.clearTwoFingerScrollState();
    this.store.refreshNativeGameState();
    try {
      this.getUIContext().setKeyboardAvoidMode(KeyboardAvoidMode.OFFSET);
    } catch (error) {
    }
    appChrome.exitGameMode(launcherStore.theme.isDark);
  }

  @Monitor('chrome.keyboardHeight')
  onKeyboardHeightChanged(): void {
    const keyboardHeight: number = this.chrome.keyboardHeight;
    if (this.chatImeActive && keyboardHeight > 0) {
      this.chatImeEverSawKeyboard = true;
    }
    if (this.chatImeActive && this.chatImeEverSawKeyboard && keyboardHeight === 0) {
      this.closeChatIme();
    }
  }

  // ---------------------------------------------------------------------------
  // Native JVM session lifecycle
  // ---------------------------------------------------------------------------

  private beginGameLaunch(): void {
    try {
      const existing: NativeGameState = NativeRuntimeClient.getGameState();
      if (existing.state === 'running' || existing.state === 'starting') {
        this.launchRejected = false;
        this.statusText = existing.state;
        this.exitCode = existing.exitCode;
        this.lastError = existing.lastError;
        this.surfaceWidth = existing.surfaceWidth;
        this.surfaceHeight = existing.surfaceHeight;
        const existingScaleSpec: LaunchSpec | undefined = this.store.lastLaunchSpec;
        this.resolutionScale = existingScaleSpec !== undefined &&
          existingScaleSpec.resolutionScale !== undefined
          ? existingScaleSpec.resolutionScale : 1.0;
        if (existing.versionId.length > 0) {
          this.versionId = existing.versionId;
        } else if (this.store.lastLaunchSpec !== undefined) {
          this.versionId = this.store.lastLaunchSpec.versionId;
        }
        this.logPanelVisible = false;
        this.autoLogHideDone = true;
        this.store.refreshNativeGameState();
        this.appendLocalLog(`[HHMCL/UI] 已返回运行中的游戏实例 (${this.versionId})。`);
        this.reportGamingSceneIfNeeded();
        return;
      }
    } catch (error) {
      // Fall through to fresh launch.
    }

    const spec: LaunchSpec | undefined = this.store.lastLaunchSpec;
    if (spec === undefined || spec.javaHome.length === 0) {
      this.versionId = spec !== undefined ? spec.versionId : '';
      this.failLaunch('未找到可用的启动规格或 OpenJDK 路径，请返回启动器重新预检。');
      return;
    }
    this.versionId = spec.versionId;
    this.launchRejected = false;
    this.statusText = 'starting';
    this.exitCode = 0;
    this.lastError = '';
    const launchResolutionScale: number = spec.resolutionScale !== undefined
      ? spec.resolutionScale : 1.0;
    this.resolutionScale = launchResolutionScale;
    this.appendLocalLog(`[HHMCL/UI] 正在拉起 ${spec.versionId}（Java ${spec.requiredJavaMajor}）...`);
    try {
      NativeRuntimeClient.setResolutionScale(launchResolutionScale);
      const result: NativeGameLaunchResult = NativeRuntimeClient.launchGame(JSON.stringify(spec));
      this.appendLocalLog(`[HHMCL/UI] Native launchGame: launched=${result.launched} session=${result.sessionId}`);
      if (result.message.length > 0) {
        this.appendLocalLog(`[HHMCL/UI] ${result.message}`);
      }
      if (!result.launched) {
        this.failLaunch(result.message.length > 0 ? result.message : 'Native Runtime 拒绝了启动请求');
      } else {
        this.store.refreshNativeGameState();
      }
    } catch (error) {
      this.failLaunch(`调用 Native launchGame 失败: ${String(error)}`);
    }
  }

  private reportGamingSceneIfNeeded(): void {
    if (this.gamingSceneReported || this.statusText !== 'running') {
      return;
    }
    this.gamingSceneReported = true;
    gamePerformanceService.enterGamingScene(this.surfaceWidth, this.surfaceHeight);
    if (this.resolutionScale < 0.999) {
      setTimeout(() => {
        if (!this.gamingSceneReported || this.statusText !== 'running') {
          return;
        }
        try {
          NativeRuntimeClient.setResolutionScale(this.resolutionScale);
          const snapshot: NativeGameState = NativeRuntimeClient.getGameState();
          if (snapshot.surfaceWidth > 0) {
            this.surfaceWidth = snapshot.surfaceWidth;
          }
          if (snapshot.surfaceHeight > 0) {
            this.surfaceHeight = snapshot.surfaceHeight;
          }
          gamePerformanceService.enterGamingScene(this.surfaceWidth, this.surfaceHeight);
        } catch (error) {
          this.recordInputError(String(error));
        }
      }, 400);
    }
  }

  private failLaunch(message: string): void {
    this.cancelAutoLogHideTimer();
    this.launchRejected = true;
    this.statusText = 'failed';
    this.exitCode = -1;
    this.lastError = message.length > 0 ? message : '启动失败';
    this.logPanelVisible = true;
    this.appendLocalLog(`[HHMCL/UI] 启动失败: ${this.lastError}`);
  }

  private startPolling(): void {
    this.stopPolling();
    this.pollTimer = setInterval(() => {
      this.pollRuntime();
    }, POLL_INTERVAL_MS);
  }

  private stopPolling(): void {
    if (this.pollTimer !== -1) {
      clearInterval(this.pollTimer);
      this.pollTimer = -1;
    }
  }

  private pollRuntime(): void {
    try {
      const state: NativeGameState = NativeRuntimeClient.getGameState();
      const incoming: string[] = NativeRuntimeClient.pollGameLogs(LOG_POLL_BATCH);
      if (incoming.length > 0) {
        this.appendLogLines(incoming);
      }
      const nowMs: number = Date.now();
      if (nowMs - this.lastFrameGenStatusRefreshMs >= 500) {
        this.lastFrameGenStatusRefreshMs = nowMs;
        this.refreshFrameGenStatus();
      }
      this.surfaceWidth = state.surfaceWidth;
      this.surfaceHeight = state.surfaceHeight;
      if (!this.launchRejected) {
        this.applyNativeState(state);
        this.pollCursorGrab();
        this.maybeScheduleAutoLogHide();
      }
    } catch (error) {
      this.stopPolling();
      this.exitCode = -1;
      this.statusText = 'failed';
      this.lastError = `轮询 Native Runtime 失败: ${String(error)}`;
      this.logPanelVisible = true;
      this.appendLocalLog(`[HHMCL/UI] ${this.lastError}`);
    }
  }

  private refreshFrameGenStatus(): void {
    try {
      const next: NativeFrameGenStatus = NativeRuntimeClient.getFrameGenStatus();
      this.frameGenStatus = {
        requestedMode: next.requestedMode,
        activeMode: next.activeMode,
        active: next.active,
        lastError: next.lastError,
        realFrames: next.realFrames,
        generatedFrames: next.generatedFrames,
        nativeFps: next.nativeFps,
        outputFps: next.outputFps,
        width: next.width,
        height: next.height,
        hasCamera: next.hasCamera
      };
    } catch (error) {
      // Keep the last known status if the native framegen bridge is unavailable.
    }
  }

  private applyFrameGenMode(mode: number): void {
    try {
      if (NativeRuntimeClient.setFrameGenMode(mode)) {
        this.lastFrameGenStatusRefreshMs = Date.now();
        this.refreshFrameGenStatus();
      }
    } catch (error) {
      // Keep the last known status if the native framegen bridge is unavailable.
    }
  }

  private fpsText(value: number): string {
    return value > 0 ? String(value) : '--';
  }

  private frameGenStatusText(): string {
    const status: NativeFrameGenStatus = this.frameGenStatus;
    if (status.requestedMode === 0) {
      return '华为超帧: 未开启';
    }
    if (status.lastError === 1009500003) {
      return '华为超帧: 预热中';
    }
    if (status.lastError !== 0) {
      return `华为超帧: 异常(${status.lastError})`;
    }
    if (status.activeMode === 1 && status.active !== 0) {
      return `华为超帧: 插帧中 · 原生 ${this.fpsText(status.nativeFps)} → 补帧 ${this.fpsText(status.outputFps)} FPS`;
    }
    if (status.activeMode === 2 && status.active !== 0) {
      return `华为超帧: 外插中 · 原生 ${this.fpsText(status.nativeFps)} → 补帧 ${this.fpsText(status.outputFps)} FPS`;
    }
    return '华为超帧: 预热中';
  }

  private applyNativeState(state: NativeGameState): void {
    const wasTerminalFailure: boolean = this.isTerminalFailure();
    let nextState: string = state.state;
    if (nextState === 'idle') {
      nextState = 'starting';
    }
    this.statusText = nextState;
    if (nextState === 'running') {
      this.reportGamingSceneIfNeeded();
    }
    this.exitCode = state.exitCode;
    this.lastError = state.lastError;
    if (state.versionId.length > 0) {
      this.versionId = state.versionId;
    }
    if (!wasTerminalFailure && this.isTerminalFailure()) {
      this.logPanelVisible = true;
    }
    if (this.statusText !== 'running') {
      this.cancelAutoLogHideTimer();
    }
    if (nextState === 'exited' && state.exitCode === 0 && !this.cleanExitReturning) {
      this.cleanExitReturning = true;
      this.stopPolling();
      this.releaseAllInputs();
      gamePerformanceService.exitGamingScene();
      this.store.refreshNativeGameState();
      this.store.showBanner('success', '游戏实例已正常退出');
      this.returnToLauncher();
    }
  }

  private pollCursorGrab(): void {
    if (this.launchRejected || this.statusText !== 'running') {
      if (this.cursorGrabbed) {
        this.updateCursorGrabbed(false);
      }
      return;
    }
    try {
      this.updateCursorGrabbed(NativeRuntimeClient.isCursorGrabbed());
    } catch (error) {
      // SDL has not created its window yet during the very first startup polls.
    }
  }

  private updateCursorGrabbed(grabbed: boolean): void {
    const wasViewMode: boolean = this.effectiveViewMode();
    this.cursorGrabbed = grabbed;
    const isViewMode: boolean = this.effectiveViewMode();
    if (wasViewMode !== isViewMode) {
      this.handleEffectiveModeChange(isViewMode);
    }
  }

  private isTerminalFailure(): boolean {
    return this.statusText === 'failed' || (this.statusText === 'exited' && this.exitCode !== 0);
  }

  // ---------------------------------------------------------------------------
  // Log terminal state
  // ---------------------------------------------------------------------------

  private appendLocalLog(line: string): void {
    this.appendLogLines([line]);
  }

  private appendLogLines(lines: string[]): void {
    let merged: string[] = this.logLines.concat(lines);
    if (merged.length > MAX_LOG_LINES) {
      merged = merged.slice(merged.length - MAX_LOG_LINES);
    }
    this.logLines = merged;
    if (this.logPanelVisible) {
      this.scheduleLogScroll();
    }
  }

  private scheduleLogScroll(): void {
    if (this.scrollTimer !== -1) {
      clearTimeout(this.scrollTimer);
    }
    this.scrollTimer = setTimeout(() => {
      this.scrollTimer = -1;
      if (!this.logPanelVisible) {
        return;
      }
      try {
        this.logScroller.scrollEdge(Edge.Bottom);
      } catch (error) {
        // The terminal may have been collapsed between the append and this callback.
      }
    }, 40);
  }

  private clearLogs(): void {
    if (this.scrollTimer !== -1) {
      clearTimeout(this.scrollTimer);
      this.scrollTimer = -1;
    }
    this.logLines = [];
    this.copyHint = '';
  }

  private async copyLogs(): Promise<void> {
    if (this.logLines.length === 0) {
      this.copyHint = '无日志';
      return;
    }
    const ok: boolean = await copyTextToClipboard(this.logLines.join('\n'));
    this.copyHint = ok ? '已复制' : '失败';
  }

  private toggleLogPanel(): void {
    this.cancelAutoLogHideTimer();
    this.autoLogHideDone = true;
    this.logPanelVisible = !this.logPanelVisible;
    if (this.logPanelVisible) {
      this.scheduleLogScroll();
    }
  }

  private hideLogPanelManually(): void {
    this.cancelAutoLogHideTimer();
    this.autoLogHideDone = true;
    this.logPanelVisible = false;
  }

  private cancelAutoLogHideTimer(): void {
    if (this.autoLogHideTimer !== -1) {
      clearTimeout(this.autoLogHideTimer);
      this.autoLogHideTimer = -1;
    }
    this.autoLogHideScheduled = false;
  }

  private maybeScheduleAutoLogHide(): void {
    if (this.autoLogHideDone || this.autoLogHideScheduled || this.statusText !== 'running' ||
      this.surfaceWidth <= 0 || this.surfaceHeight <= 0) {
      return;
    }
    this.autoLogHideScheduled = true;
    this.autoLogHideTimer = setTimeout(() => {
      this.autoLogHideTimer = -1;
      this.autoLogHideScheduled = false;
      if (this.statusText === 'running' && this.surfaceWidth > 0 && this.surfaceHeight > 0) {
        this.logPanelVisible = false;
        this.autoLogHideDone = true;
        this.appendLocalLog('[HHMCL/UI] 游戏已进入运行画面，自动收起日志遮罩（悬浮菜单球可再次展开）');
      }
    }, LOG_AUTO_HIDE_DELAY_MS);
  }

  private logLineColor(line: string): string {
    if (line.indexOf('[ERROR]') >= 0 || line.indexOf('[HHMCL/ERROR]') >= 0 ||
      line.indexOf('[HotSpot]') >= 0 || line.indexOf('[JVM/Hook]') >= 0 ||
      line.indexOf('Exception') >= 0 || line.indexOf('错误码') >= 0) {
      return '#FF808A';
    }
    if (line.indexOf('[WARN]') >= 0 || line.indexOf('[HHMCL/WARN]') >= 0) {
      return '#FFD17A';
    }
    if (line.indexOf('[HHMCL/Phase2.1]') >= 0 || line.indexOf('[HHMCL/Phase2.2A]') >= 0 ||
      line.indexOf('[HHMCL/Phase2.2B]') >= 0 || line.indexOf('[HHMCL/Phase2.2C]') >= 0 ||
      line.indexOf('[HHMCL/Phase2.2C2]') >= 0 || line.indexOf('[HHMCL/Phase2.2D]') >= 0 ||
      line.indexOf('[HHMCL/Surface]') >= 0) {
      return '#9CD5FF';
    }
    return '#D7E0EC';
  }

  private statusColor(): string {
    if (this.statusText === 'running') {
      return '#3DD68C';
    }
    if (this.statusText === 'failed') {
      return '#FF6B6B';
    }
    if (this.statusText === 'exited') {
      return this.exitCode === 0 ? '#B8C7D9' : '#FF7B7B';
    }
    return '#FFB547';
  }

  // ---------------------------------------------------------------------------
  // Virtual key, mouse and camera touch routing
  // ---------------------------------------------------------------------------

  private recordInputError(detail: string): void {
    if (!this.inputErrorLogged) {
      this.inputErrorLogged = true;
      this.appendLocalLog(`[HHMCL/UI] 输入事件发送失败: ${detail}`);
    }
  }

  private sendKey(code: number, pressed: boolean): void {
    if (pressed) {
      this.activeKeyCodes.add(code);
    } else {
      this.activeKeyCodes.delete(code);
    }
    try {
      NativeRuntimeClient.sendKeyEvent(code, pressed);
    } catch (error) {
      this.recordInputError(String(error));
    }
  }

  private sendMouseButton(button: number, pressed: boolean): void {
    if (pressed) {
      this.activeMouseButtons.add(button);
    } else {
      this.activeMouseButtons.delete(button);
    }
    try {
      NativeRuntimeClient.sendMouseButton(button, pressed);
    } catch (error) {
      this.recordInputError(String(error));
    }
  }

  private sendMouseMotion(dx: number, dy: number): void {
    try {
      NativeRuntimeClient.sendMouseMotion(dx, dy);
    } catch (error) {
      this.recordInputError(String(error));
    }
  }

  private sendPointerAbsolute(xNorm: number, yNorm: number): void {
    try {
      NativeRuntimeClient.sendPointerAbsolute(xNorm, yNorm);
    } catch (error) {
      this.recordInputError(String(error));
    }
  }

  private sendMouseWheel(deltaY: number): void {
    try {
      NativeRuntimeClient.sendMouseWheel(deltaY);
    } catch (error) {
      this.recordInputError(String(error));
    }
  }

  private handleKeyTouch(code: number, event: TouchEvent): void {
    if (event.type === TouchType.Down) {
      this.sendKey(code, true);
    } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
      this.sendKey(code, false);
    }
  }

  private handleMouseTouch(button: number, event: TouchEvent): void {
    if (event.type === TouchType.Down) {
      this.sendMouseButton(button, true);
    } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
      this.sendMouseButton(button, false);
    }
  }

  private effectiveViewMode(): boolean {
    if (this.inputModeOverride === INPUT_MODE_TOUCH) {
      return false;
    }
    if (this.inputModeOverride === INPUT_MODE_VIEW) {
      return true;
    }
    return this.cursorGrabbed;
  }

  private inputModeLabel(): string {
    if (this.inputModeOverride === INPUT_MODE_TOUCH) {
      return '触控';
    }
    if (this.inputModeOverride === INPUT_MODE_VIEW) {
      return '视角';
    }
    return this.cursorGrabbed ? '自动·视角' : '自动·触控';
  }

  private shortInputModeLabel(): string {
    if (this.inputModeOverride === INPUT_MODE_TOUCH) {
      return '直触';
    }
    if (this.inputModeOverride === INPUT_MODE_VIEW) {
      return '视角';
    }
    return '自动';
  }

  private setInputModeOverride(mode: number): void {
    if (mode !== INPUT_MODE_AUTO && mode !== INPUT_MODE_TOUCH && mode !== INPUT_MODE_VIEW) {
      return;
    }
    const wasViewMode: boolean = this.effectiveViewMode();
    this.inputModeOverride = mode;
    const isViewMode: boolean = this.effectiveViewMode();
    if (wasViewMode !== isViewMode) {
      this.handleEffectiveModeChange(isViewMode);
    }
    this.appendLocalLog(`[HHMCL/UI] 输入模式: ${this.inputModeLabel()}`);
  }

  private cycleInputMode(): void {
    this.setInputModeOverride((this.inputModeOverride + 1) % 3);
  }

  private cancelLookLongPressTimer(): void {
    if (this.lookLongPressTimer !== -1) {
      clearTimeout(this.lookLongPressTimer);
      this.lookLongPressTimer = -1;
    }
  }

  private resetTouchGestures(): void {
    this.cancelLookLongPressTimer();
    if (this.lookAttackHeld) {
      this.lookAttackHeld = false;
      this.sendMouseButton(MOUSE_BUTTON_LEFT, false);
    }
    this.lookTouchId = -1;
    this.lookMoved = false;
    this.lookTotalTravel = 0;
    this.hudDragTouchIds.clear();
    this.hudDragLastX.clear();
    this.hudDragLastY.clear();
    this.resetPointerGesture();
    this.releaseMovementStick();
  }

  private lookSensitivity(): number {
    let scale: number = 1.0;
    if (this.viewWidth > 0 && this.surfaceWidth > 0) {
      scale = this.surfaceWidth / this.viewWidth;
    }
    if (scale < 0.5) {
      scale = 0.5;
    }
    if (scale > 4.0) {
      scale = 4.0;
    }
    return scale * LOOK_SENSITIVITY;
  }

  private pointerNormX(x: number): number {
    const width: number = this.viewWidth > 0 ? this.viewWidth : 1;
    return Math.min(1, Math.max(0, x / width));
  }

  private pointerNormY(y: number): number {
    const height: number = this.viewHeight > 0 ? this.viewHeight : 1;
    return Math.min(1, Math.max(0, y / height));
  }

  private tapKey(code: number): void {
    this.sendKey(code, true);
    this.sendKey(code, false);
  }

  private armLookLongPress(touchId: number): void {
    this.cancelLookLongPressTimer();
    this.lookLongPressTimer = setTimeout(() => {
      this.lookLongPressTimer = -1;
      if (this.lookTouchId !== touchId || this.lookMoved ||
        !this.effectiveViewMode() || this.lookAttackHeld) {
        return;
      }
      this.lookAttackHeld = true;
      this.sendMouseButton(MOUSE_BUTTON_LEFT, true);
    }, LOOK_LONG_PRESS_MS);
  }

  private handleViewTouch(event: TouchEvent): void {
    const changed: TouchObject[] = event.changedTouches;
    if (changed.length === 0) {
      return;
    }
    const touch: TouchObject = changed[0];
    if (event.type === TouchType.Down) {
      if (this.lookTouchId !== -1) {
        return;
      }
      this.lookTouchId = touch.id;
      this.lookDownX = touch.x;
      this.lookDownY = touch.y;
      this.lastLookX = touch.x;
      this.lastLookY = touch.y;
      this.lookTotalTravel = 0;
      this.lookMoved = false;
      this.armLookLongPress(touch.id);
      event.stopPropagation();
    } else if (event.type === TouchType.Move) {
      if (touch.id !== this.lookTouchId) {
        return;
      }
      const dx: number = touch.x - this.lastLookX;
      const dy: number = touch.y - this.lastLookY;
      this.lastLookX = touch.x;
      this.lastLookY = touch.y;
      this.lookTotalTravel += Math.hypot(dx, dy);
      const distFromDown: number = Math.hypot(touch.x - this.lookDownX, touch.y - this.lookDownY);
      if (!this.lookMoved &&
        (distFromDown > LOOK_MOVE_CANCEL_DISTANCE || this.lookTotalTravel > LOOK_TOTAL_TRAVEL_CANCEL)) {
        this.lookMoved = true;
        this.cancelLookLongPressTimer();
      }
      if (dx !== 0 || dy !== 0) {
        const sensitivity: number = this.lookSensitivity();
        this.sendMouseMotion(dx * sensitivity, dy * sensitivity);
      }
      event.stopPropagation();
    } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
      if (touch.id !== this.lookTouchId) {
        return;
      }
      this.cancelLookLongPressTimer();
      if (this.lookAttackHeld) {
        this.lookAttackHeld = false;
        this.sendMouseButton(MOUSE_BUTTON_LEFT, false);
      } else if (event.type === TouchType.Up && !this.lookMoved) {
        this.sendMouseButton(MOUSE_BUTTON_LEFT, true);
        this.sendMouseButton(MOUSE_BUTTON_LEFT, false);
      }
      this.lookTouchId = -1;
      this.lookMoved = false;
      event.stopPropagation();
    }
  }

  private cancelPointerLongPressTimer(): void {
    if (this.pointerLongPressTimer !== -1) {
      clearTimeout(this.pointerLongPressTimer);
      this.pointerLongPressTimer = -1;
    }
  }

  private resetPointerGesture(): void {
    this.cancelPointerLongPressTimer();
    this.clearTwoFingerScrollState();
    if (this.pointerDragButton !== -1) {
      const button: number = this.pointerDragButton;
      this.pointerDragButton = -1;
      this.sendMouseButton(button, false);
    }
    this.pointerTouchId = -1;
    this.pointerMoved = false;
    this.pointerLongPressFired = false;
    this.cursorPressed = false;
  }

  private armPointerLongPress(touchId: number): void {
    this.cancelPointerLongPressTimer();
    this.pointerLongPressTimer = setTimeout(() => {
      this.pointerLongPressTimer = -1;
      if (this.pointerTouchId !== touchId || this.pointerMoved || this.pointerLongPressFired ||
        this.effectiveViewMode() || this.inventoryPointerMode !== INVENTORY_POINTER_DIRECT) {
        return;
      }
      this.pointerLongPressFired = true;
      this.sendPointerAbsolute(this.pointerNormX(this.pointerDownX), this.pointerNormY(this.pointerDownY));
      this.sendMouseButton(MOUSE_BUTTON_RIGHT, true);
      this.sendMouseButton(MOUSE_BUTTON_RIGHT, false);
    }, INVENTORY_LONG_PRESS_MS);
  }

  private setCursorFromView(x: number, y: number, sendPointer: boolean): void {
    const maxX: number = this.viewWidth > 0 ? this.viewWidth - 1 : 0;
    const maxY: number = this.viewHeight > 0 ? this.viewHeight - 1 : 0;
    this.cursorScreenX = Math.min(maxX, Math.max(0, x));
    this.cursorScreenY = Math.min(maxY, Math.max(0, y));
    if (sendPointer) {
      this.sendPointerAbsolute(this.pointerNormX(this.cursorScreenX), this.pointerNormY(this.cursorScreenY));
    }
  }

  private toggleInventoryShiftLock(): void {
    this.inventoryShiftLocked = !this.inventoryShiftLocked;
    this.updateShiftKeyState();
  }

  private toggleSneakLock(): void {
    this.sneakLocked = !this.sneakLocked;
    this.updateShiftKeyState();
  }

  private updateShiftKeyState(): void {
    const buttonSneak: boolean = this.heldHudIds.includes(HUD_ID_ACTION_SNEAK) ||
      this.latchedHudIds.includes(HUD_ID_ACTION_SNEAK);
    const shouldHold: boolean = this.effectiveViewMode()
      ? (this.sneakLocked || buttonSneak)
      : this.inventoryShiftLocked;
    this.sendKey(GLFW_KEY_LEFT_SHIFT, shouldHold);
  }

  private toggleInventoryPointerMode(): void {
    this.resetPointerGesture();
    this.inventoryPointerMode = this.inventoryPointerMode === INVENTORY_POINTER_DIRECT
      ? INVENTORY_POINTER_TRACKPAD : INVENTORY_POINTER_DIRECT;
  }

  private handleEffectiveModeChange(isViewMode: boolean): void {
    this.releaseAllInputs();
    if (isViewMode) {
      this.inventoryClickMode = INVENTORY_CLICK_LEFT;
    }
    this.updateShiftKeyState();
  }

  private clearTwoFingerScrollState(): void {
    this.twoFingerScrollActive = false;
    this.scrollTouchIdA = -1;
    this.scrollTouchIdB = -1;
    this.scrollLastAx = 0;
    this.scrollLastAy = 0;
    this.scrollLastBx = 0;
    this.scrollLastBy = 0;
    this.twoFingerScrollAccumY = 0;
  }

  private findTouchById(touches: TouchObject[], id: number): TouchObject | undefined {
    for (let i: number = 0; i < touches.length; i++) {
      const touch: TouchObject = touches[i];
      if (touch.id === id) {
        return touch;
      }
    }
    return undefined;
  }

  private allPointerTouchesLifted(event: TouchEvent): boolean {
    if (event.touches.length <= event.changedTouches.length) {
      return true;
    }
    let remaining: number = 0;
    for (let i: number = 0; i < event.touches.length; i++) {
      const pointer: TouchObject = event.touches[i];
      if (this.findTouchById(event.changedTouches, pointer.id) === undefined) {
        remaining++;
      }
    }
    return remaining === 0;
  }

  private activateTwoFingerScroll(event: TouchEvent): void {
    this.cancelPointerLongPressTimer();
    if (this.pointerDragButton !== -1) {
      this.sendMouseButton(this.pointerDragButton, false);
      this.pointerDragButton = -1;
    }
    this.pointerMoved = true;
    this.pointerLongPressFired = false;
    this.cursorPressed = false;
    this.pointerTouchId = -1;
    this.twoFingerScrollActive = true;
    const t0: TouchObject = event.touches[0];
    const t1: TouchObject = event.touches[1];
    this.scrollTouchIdA = t0.id;
    this.scrollTouchIdB = t1.id;
    this.scrollLastAx = t0.x;
    this.scrollLastAy = t0.y;
    this.scrollLastBx = t1.x;
    this.scrollLastBy = t1.y;
    this.twoFingerScrollAccumY = 0;
    if (this.inventoryPointerMode === INVENTORY_POINTER_DIRECT) {
      this.setCursorFromView((t0.x + t1.x) * 0.5, (t0.y + t1.y) * 0.5, true);
    }
  }

  private handleTwoFingerScrollMove(event: TouchEvent): void {
    const curA: TouchObject | undefined = this.findTouchById(event.touches, this.scrollTouchIdA);
    const curB: TouchObject | undefined = this.findTouchById(event.touches, this.scrollTouchIdB);
    if (curA === undefined || curB === undefined) {
      return;
    }
    const dyA: number = curA.y - this.scrollLastAy;
    const dyB: number = curB.y - this.scrollLastBy;
    this.scrollLastAx = curA.x;
    this.scrollLastAy = curA.y;
    this.scrollLastBx = curB.x;
    this.scrollLastBy = curB.y;
    const sameDirection: boolean = (dyA >= 0 && dyB >= 0) || (dyA <= 0 && dyB <= 0) ||
      Math.abs(dyA + dyB) >= Math.abs(dyA - dyB);
    if (!sameDirection) {
      return;
    }
    const avgDy: number = (dyA + dyB) * 0.5;
    this.twoFingerScrollAccumY += avgDy;
    while (Math.abs(this.twoFingerScrollAccumY) >= TWO_FINGER_SCROLL_STEP_VP) {
      const notch: number = this.twoFingerScrollAccumY > 0 ? 1 : -1;
      this.twoFingerScrollAccumY -= notch * TWO_FINGER_SCROLL_STEP_VP;
      this.sendMouseWheel(notch);
    }
  }

  private handlePointerTouch(event: TouchEvent): void {
    const changed: TouchObject[] = event.changedTouches;
    if (changed.length === 0) {
      return;
    }
    if (!this.twoFingerScrollActive && !this.effectiveViewMode() &&
      event.touches.length >= 2 &&
      (event.type === TouchType.Down || event.type === TouchType.Move)) {
      this.activateTwoFingerScroll(event);
      event.stopPropagation();
      return;
    }
    if (this.twoFingerScrollActive) {
      if (event.type === TouchType.Move) {
        this.handleTwoFingerScrollMove(event);
        event.stopPropagation();
        return;
      }
      if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
        if (this.allPointerTouchesLifted(event)) {
          this.clearTwoFingerScrollState();
          this.pointerTouchId = -1;
          this.pointerMoved = false;
          this.pointerLongPressFired = false;
          this.cursorPressed = false;
        }
        event.stopPropagation();
        return;
      }
      event.stopPropagation();
      return;
    }
    const touch: TouchObject = changed[0];
    if (event.type === TouchType.Down) {
      if (this.pointerTouchId !== -1 || this.effectiveViewMode() ||
        this.viewWidth <= 0 || this.viewHeight <= 0) {
        return;
      }
      this.pointerTouchId = touch.id;
      this.pointerDownX = touch.x;
      this.pointerDownY = touch.y;
      this.pointerLastX = touch.x;
      this.pointerLastY = touch.y;
      this.pointerMoved = false;
      this.pointerLongPressFired = false;
      this.pointerDragButton = -1;
      this.pointerInitialButton = this.inventoryClickMode === INVENTORY_CLICK_RIGHT
        ? MOUSE_BUTTON_RIGHT : MOUSE_BUTTON_LEFT;
      this.cursorPressed = true;
      if (this.inventoryPointerMode === INVENTORY_POINTER_DIRECT) {
        this.setCursorFromView(touch.x, touch.y, true);
        this.armPointerLongPress(touch.id);
      } else {
        this.sendPointerAbsolute(this.pointerNormX(this.cursorScreenX), this.pointerNormY(this.cursorScreenY));
      }
      event.stopPropagation();
    } else if (event.type === TouchType.Move) {
      if (touch.id !== this.pointerTouchId) {
        return;
      }
      const totalDx: number = touch.x - this.pointerDownX;
      const totalDy: number = touch.y - this.pointerDownY;
      const movedFar: boolean =
        totalDx * totalDx + totalDy * totalDy > INVENTORY_DRAG_THRESHOLD * INVENTORY_DRAG_THRESHOLD;
      if (this.inventoryPointerMode === INVENTORY_POINTER_DIRECT) {
        if (!this.pointerMoved && movedFar) {
          this.pointerMoved = true;
          this.cancelPointerLongPressTimer();
          if (!this.pointerLongPressFired) {
            this.sendPointerAbsolute(this.pointerNormX(this.pointerDownX), this.pointerNormY(this.pointerDownY));
            this.pointerDragButton = this.pointerInitialButton;
            this.sendMouseButton(this.pointerDragButton, true);
          }
        }
        this.setCursorFromView(touch.x, touch.y, true);
      } else {
        const dx: number = touch.x - this.pointerLastX;
        const dy: number = touch.y - this.pointerLastY;
        this.pointerLastX = touch.x;
        this.pointerLastY = touch.y;
        if (!this.pointerMoved && movedFar) {
          this.pointerMoved = true;
        }
        if (dx !== 0 || dy !== 0) {
          this.setCursorFromView(this.cursorScreenX + dx * TRACKPAD_SENSITIVITY,
            this.cursorScreenY + dy * TRACKPAD_SENSITIVITY, true);
        }
      }
      event.stopPropagation();
    } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
      if (touch.id !== this.pointerTouchId) {
        return;
      }
      this.cancelPointerLongPressTimer();
      if (this.pointerDragButton !== -1) {
        if (this.inventoryPointerMode === INVENTORY_POINTER_DIRECT) {
          this.setCursorFromView(touch.x, touch.y, true);
        }
        const button: number = this.pointerDragButton;
        this.pointerDragButton = -1;
        this.sendMouseButton(button, false);
      } else if (event.type === TouchType.Up && !this.pointerMoved && !this.pointerLongPressFired) {
        this.sendMouseButton(this.pointerInitialButton, true);
        this.sendMouseButton(this.pointerInitialButton, false);
      }
      this.pointerTouchId = -1;
      this.pointerMoved = false;
      this.pointerLongPressFired = false;
      this.pointerLastX = touch.x;
      this.pointerLastY = touch.y;
      this.cursorPressed = false;
      this.clearTwoFingerScrollState();
      event.stopPropagation();
    }
  }

  private updateMovementDirection(forward: boolean, backward: boolean,
    left: boolean, right: boolean): void {
    if (this.moveForward !== forward) {
      this.moveForward = forward;
      this.sendKey(GLFW_KEY_W, forward);
    }
    if (this.moveBackward !== backward) {
      this.moveBackward = backward;
      this.sendKey(GLFW_KEY_S, backward);
    }
    if (this.moveLeft !== left) {
      this.moveLeft = left;
      this.sendKey(GLFW_KEY_A, left);
    }
    if (this.moveRight !== right) {
      this.moveRight = right;
      this.sendKey(GLFW_KEY_D, right);
    }
  }

  private resetMovementDirections(): void {
    this.updateMovementDirection(false, false, false, false);
  }

  private releaseMovementStick(): void {
    this.moveStickTouchId = -1;
    this.moveCenterCandidate = false;
    this.dpadTouching = false;
    this.resetMovementDirections();
  }

  private updateMoveStickPosition(x: number, y: number): void {
    const half: number = this.hudItemWidth(HUD_ID_DPAD) / 2;
    const centerRadius: number = FCL_DPAD_CENTER_RADIUS * this.hudScale(HUD_ID_DPAD);
    const dx: number = x - half;
    const dy: number = y - half;
    const length: number = Math.sqrt(dx * dx + dy * dy);
    if (length <= centerRadius) {
      this.updateMovementDirection(false, false, false, false);
      return;
    }
    // Sliding out of the centre turns the classic FCL d-pad into an 8-way
    // direction zone, without the finger having to lift.
    this.moveCenterCandidate = false;
    const horizontal: boolean = Math.abs(dx) / length >= FCL_DPAD_AXIS_RATIO;
    const vertical: boolean = Math.abs(dy) / length >= FCL_DPAD_AXIS_RATIO;
    this.updateMovementDirection(dy < 0 && vertical, dy > 0 && vertical,
      dx < 0 && horizontal, dx > 0 && horizontal);
  }

  private handleMoveStickTouch(event: TouchEvent): void {
    const changed: TouchObject[] = event.changedTouches;
    if (changed.length === 0) {
      return;
    }
    const touch: TouchObject = changed[0];
    if (event.type === TouchType.Down) {
      if (this.moveStickTouchId !== -1 || !this.effectiveViewMode()) {
        return;
      }
      this.moveStickTouchId = touch.id;
      this.dpadTouching = true;
      const half: number = this.hudItemWidth(HUD_ID_DPAD) / 2;
      const centerRadius: number = FCL_DPAD_CENTER_RADIUS * this.hudScale(HUD_ID_DPAD);
      const dx: number = touch.x - half;
      const dy: number = touch.y - half;
      this.moveCenterCandidate = Math.sqrt(dx * dx + dy * dy) <= centerRadius;
      this.updateMoveStickPosition(touch.x, touch.y);
      event.stopPropagation();
    } else if (event.type === TouchType.Move) {
      if (touch.id !== this.moveStickTouchId) {
        return;
      }
      this.updateMoveStickPosition(touch.x, touch.y);
      event.stopPropagation();
    } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
      if (touch.id !== this.moveStickTouchId) {
        return;
      }
      if (event.type === TouchType.Up && this.moveCenterCandidate) {
        this.toggleSneakLock();
      }
      this.releaseMovementStick();
      event.stopPropagation();
    }
  }

  private resolutionPercent(): number {
    return Math.round(this.resolutionScale * 100);
  }

  private applyResolutionScale(scale: number): void {
    const normalized: number = Math.min(1.0, Math.max(0.35, Math.round(scale * 100) / 100));
    this.resolutionScale = normalized;
    let reportWidth: number = this.surfaceWidth;
    let reportHeight: number = this.surfaceHeight;
    try {
      NativeRuntimeClient.setResolutionScale(normalized);
      const snapshot: NativeGameState = NativeRuntimeClient.getGameState();
      if (snapshot.surfaceWidth > 0) {
        this.surfaceWidth = snapshot.surfaceWidth;
        reportWidth = snapshot.surfaceWidth;
      }
      if (snapshot.surfaceHeight > 0) {
        this.surfaceHeight = snapshot.surfaceHeight;
        reportHeight = snapshot.surfaceHeight;
      }
    } catch (error) {
      this.recordInputError(String(error));
    }
    if (this.store.lastLaunchSpec !== undefined) {
      this.store.lastLaunchSpec.resolutionScale = normalized;
    }
    this.appendLocalLog(`[HHMCL/UI] 渲染分辨率缩放: ${this.resolutionPercent()}%`);
    if (this.gamingSceneReported) {
      gamePerformanceService.enterGamingScene(reportWidth, reportHeight);
    }
  }

  private isResolutionChoice(scale: number): boolean {
    return Math.abs(this.resolutionScale - scale) < 0.001;
  }

  private releaseAllInputs(): void {
    this.inventoryShiftLocked = false;
    this.sneakLocked = false;
    this.hudPressedMask = 0;
    this.pressedUiKeys = [];
    this.releaseAllHudActions();
    this.resetTouchGestures();
    const keysToRelease: number[] = Array.from(this.activeKeyCodes);
    this.activeKeyCodes.clear();
    for (const code of keysToRelease) {
      try {
        NativeRuntimeClient.sendKeyEvent(code, false);
      } catch (error) {
        this.recordInputError(String(error));
      }
    }
    const buttonsToRelease: number[] = Array.from(this.activeMouseButtons);
    this.activeMouseButtons.clear();
    for (const button of buttonsToRelease) {
      try {
        NativeRuntimeClient.sendMouseButton(button, false);
      } catch (error) {
        this.recordInputError(String(error));
      }
    }
  }

  private setControlsVisible(visible: boolean): void {
    if (this.controlsVisible === visible) {
      return;
    }
    if (!visible) {
      this.releaseAllInputs();
      this.clearHotbarFlash();
    }
    this.controlsVisible = visible;
  }

  private toggleControls(): void {
    this.setControlsVisible(!this.controlsVisible);
  }

  private setHudPress(bit: number, event: TouchEvent): void {
    if (event.type === TouchType.Down) {
      this.hudPressedMask = this.hudPressedMask | bit;
    } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
      this.hudPressedMask = this.hudPressedMask & ~bit;
    }
  }

  private toggleInventoryClickMode(): void {
    this.inventoryClickMode = this.inventoryClickMode === INVENTORY_CLICK_LEFT
      ? INVENTORY_CLICK_RIGHT : INVENTORY_CLICK_LEFT;
  }

  private flashHotbarSlot(index: number): void {
    if (this.hotbarFlashTimer !== -1) {
      clearTimeout(this.hotbarFlashTimer);
    }
    this.hotbarFlashIndex = index;
    this.hotbarFlashTimer = setTimeout(() => {
      this.hotbarFlashTimer = -1;
      this.hotbarFlashIndex = -1;
    }, HOTBAR_FLASH_MS);
  }

  private clearHotbarFlash(): void {
    if (this.hotbarFlashTimer !== -1) {
      clearTimeout(this.hotbarFlashTimer);
      this.hotbarFlashTimer = -1;
    }
    this.hotbarFlashIndex = -1;
  }

  private imeLiftOffset(): number {
    if (!this.chatImeActive || this.chrome.keyboardHeight <= 0) {
      return 0;
    }
    const keyboardHeight: number = this.chrome.keyboardHeight;
    return Math.min(keyboardHeight,
      this.viewHeight > 0 ? this.viewHeight * 0.72 : keyboardHeight);
  }

  private chatImeKeyboardVisible(): boolean {
    return this.chatImeActive && this.chrome.keyboardHeight > 0;
  }

  private openChatIme(): void {
    if (this.chatImeActive) {
      this.requestChatImeFocus();
      return;
    }
    this.chatImeActive = true;
    this.chatImeText = ' ';
    this.chatImeLastCommitted = ' ';
    this.chatImeEverSawKeyboard = this.chrome.keyboardHeight > 0;
    this.requestChatImeFocus();
    setTimeout(() => {
      this.requestChatImeFocus();
    }, 60);
  }

  private closeChatIme(): void {
    if (!this.chatImeActive) {
      return;
    }
    this.chatImeActive = false;
    this.chatImeText = ' ';
    this.chatImeLastCommitted = ' ';
    this.chatImeEverSawKeyboard = false;
    try {
      this.chatImeController.stopEditing();
    } catch (error) {
    }
  }

  private requestChatImeFocus(): void {
    if (!this.chatImeActive) {
      return;
    }
    try {
      this.getUIContext().getFocusController().requestFocus('hhmcl_chat_ime_input');
    } catch (error) {
      try {
        focusControl.requestFocus('hhmcl_chat_ime_input');
      } catch (fallbackError) {
      }
    }
  }

  private chatImeCommonPrefixLength(previous: string, current: string): number {
    const limit: number = Math.min(previous.length, current.length);
    let index: number = 0;
    while (index < limit && previous.charAt(index) === current.charAt(index)) {
      index++;
    }
    return index;
  }

  private handleChatImeChange(value: string, previewText?: PreviewText): void {
    if (!this.chatImeActive) {
      return;
    }
    if (previewText !== undefined && previewText.value !== undefined &&
      previewText.value.length > 0) {
      return;
    }
    const previous: string = this.chatImeLastCommitted;
    const commonLen: number = this.chatImeCommonPrefixLength(previous, value);
    const deletedCount: number = previous.length - commonLen;
    for (let i: number = 0; i < deletedCount; i++) {
      this.tapKey(GLFW_KEY_BACKSPACE);
    }
    const added: string = value.substring(commonLen);
    if (added.length > 0) {
      NativeRuntimeClient.sendTextInput(added);
    }
    if (value.length === 0) {
      this.chatImeLastCommitted = ' ';
      this.chatImeText = ' ';
    } else {
      this.chatImeLastCommitted = value;
      this.chatImeText = value;
    }
  }

  private submitChatIme(): void {
    if (!this.chatImeActive) {
      return;
    }
    this.tapKey(GLFW_KEY_ENTER);
    this.closeChatIme();
  }

  private openMenuPanel(): void {
    if (this.menuPanelVisible) {
      return;
    }
    this.closeChatIme();
    this.releaseAllInputs();
    this.menuPanelVisible = true;
  }

  private toggleLogFromPanel(): void {
    this.toggleLogPanel();
    if (this.logPanelVisible) {
      this.menuPanelVisible = false;
    }
  }

  private closeMenuAndReturn(): void {
    this.menuPanelVisible = false;
    this.returnToLauncher();
  }

  private closeMenuAndExit(): void {
    this.exitGame();
  }

  private requestStopOnce(): void {
    if (this.stopRequested) {
      return;
    }
    this.stopRequested = true;
    try {
      NativeRuntimeClient.requestStopGame();
    } catch (error) {
      this.recordInputError(String(error));
    }
  }

  private returnToLauncher(): void {
    this.stopPolling();
    this.releaseAllInputs();
    this.store.refreshNativeGameState();
    this.getUIContext().getRouter().back();
  }

  private async exitGame(): Promise<void> {
    if (this.stoppingInstance) {
      return;
    }
    this.stoppingInstance = true;
    this.stopPolling();
    this.releaseAllInputs();
    this.requestStopOnce();
    // Allow up to about 2.5 seconds for the game to save and exit gracefully
    // before falling back to a process restart for a hung JVM.
    let exitedGracefully: boolean = false;
    for (let i: number = 0; i < 16; i++) {
      await new Promise<void>((resolve) => {
        setTimeout((): void => {
          resolve();
        }, 150);
      });
      try {
        const snapshot: NativeGameState = NativeRuntimeClient.getGameState();
        if (snapshot.state === 'exited' || snapshot.state === 'failed' ||
          snapshot.state === 'idle') {
          exitedGracefully = true;
          break;
        }
      } catch (error) {
        break;
      }
    }
    this.menuPanelVisible = false;
    if (exitedGracefully) {
      gamePerformanceService.exitGamingScene();
      this.store.refreshNativeGameState();
      this.returnToLauncher();
      return;
    }
    this.restartApplication();
  }

  private needsAppRestart(): boolean {
    if (!this.launchRejected) {
      return false;
    }
    return this.lastError.indexOf('重新启动应用') >= 0 ||
      this.lastError.indexOf('重新开启新一局') >= 0;
  }

  private restartApplication(): void {
    this.releaseAllInputs();
    try {
      const hostContext = this.getUIContext().getHostContext();
      if (hostContext === undefined) {
        this.appendLocalLog('[HHMCL/UI] 未取得 UIAbilityContext；请手动退出 HMCL 后重新打开。');
        return;
      }
      const context: common.UIAbilityContext = hostContext as common.UIAbilityContext;
      const want: Want = {
        bundleName: 'com.hmcl.harmony',
        abilityName: 'EntryAbility'
      };
      appChrome.exitGameMode(launcherStore.theme.isDark);
      try {
        context.getApplicationContext().restartApp(want);
      } catch (restartErr) {
        context.terminateSelf().catch((error: BusinessError) => {
          this.appendLocalLog(`[HHMCL/UI] 退出应用失败: ${error.code} ${error.message}`);
        });
      }
    } catch (error) {
      this.appendLocalLog(`[HHMCL/UI] 退出应用失败: ${String(error)}`);
    }
  }

  // ---------------------------------------------------------------------------
  // Responsive overlay geometry
  // ---------------------------------------------------------------------------

  private updateViewSize(newArea: Area): void {
    const widthValue: number = parseFloat(newArea.width.toString());
    const heightValue: number = parseFloat(newArea.height.toString());
    if (widthValue > 0) {
      this.viewWidth = widthValue;
      if (this.cursorScreenX < 0) {
        this.cursorScreenX = widthValue / 2;
      }
    }
    if (heightValue > 0) {
      this.viewHeight = heightValue;
      if (this.cursorScreenY < 0) {
        this.cursorScreenY = heightValue / 2;
      }
    }
    if (this.viewWidth > 0 && this.viewHeight > 0) {
      this.ensureBuiltinLayoutInitialized();
      this.loadHudLayout();
    }
  }

  private bottomInsetValue(): number {
    return Math.max(this.chrome.bottomInset, 0);
  }

  private topSafeX(): number {
    return Math.max(this.chrome.leftInset, 0) + FCL_TOP_SIDE_GAP;
  }

  private topSafeY(): number {
    return Math.max(this.chrome.topInset, 0) + FCL_TOP_GAP;
  }

  private topLeftKeysWidth(): number {
    return FCL_TOP_ESC_WIDTH + FCL_TOP_KEY_GAP + FCL_TOP_SMALL_WIDTH +
      FCL_TOP_KEY_GAP + FCL_TOP_SMALL_WIDTH;
  }

  private menuBallX(): number {
    const preferred: number = this.viewWidth * 0.32 - FCL_MENU_BALL_SIZE / 2;
    const afterLeftKeys: number = this.topSafeX() + this.topLeftKeysWidth() + 16;
    return Math.max(preferred, afterLeftKeys);
  }

  private menuBallY(): number {
    return this.topSafeY();
  }

  private dropKeyY(): number {
    const preferred: number = this.viewHeight * 0.36;
    const minimumY: number = this.topSafeY() + FCL_TOP_KEY_HEIGHT + 12;
    const maximumY: number = Math.max(this.dpadY() - FCL_TOP_Q_SIZE - 10, minimumY);
    return Math.max(minimumY, Math.min(preferred, maximumY));
  }

  private topChatX(): number {
    return Math.max((this.viewWidth - FCL_TOP_CHAT_WIDTH) / 2, 0);
  }

  private topRightGroupWidth(): number {
    return FCL_TOP_TAB_WIDTH + FCL_TOP_KEY_GAP + FCL_TOP_MODE_WIDTH;
  }

  private topRightX(): number {
    const x: number = this.viewWidth - Math.max(this.chrome.rightInset, 0) -
      FCL_TOP_SIDE_GAP - this.topRightGroupWidth();
    return Math.max(x, 0);
  }

  private fpsHudX(): number {
    const preferred: number = this.viewWidth * 0.76;
    const safeRight: number = this.topRightX() - 8 - 168;
    if (safeRight <= 0) {
      return Math.max(0, preferred);
    }
    return Math.max(0, Math.min(preferred, safeRight));
  }

  private dpadX(): number {
    return Math.max(this.chrome.leftInset, 0) + FCL_EDGE_GAP;
  }

  private dpadY(): number {
    const y: number = this.viewHeight - this.bottomInsetValue() - FCL_EDGE_GAP - FCL_DPAD_SIZE;
    return Math.max(y, 0);
  }

  private combatClusterWidth(): number {
    return FCL_CONTROL_SIZE * 2 + FCL_CONTROL_GAP;
  }

  private combatClusterHeight(): number {
    return FCL_CONTROL_SIZE * 3 + FCL_CONTROL_GAP * 2;
  }

  private combatClusterX(): number {
    const x: number = this.viewWidth - Math.max(this.chrome.rightInset, 0) -
      FCL_EDGE_GAP - this.combatClusterWidth();
    return Math.max(x, 0);
  }

  private combatClusterY(): number {
    const y: number = this.viewHeight - this.bottomInsetValue() -
      FCL_EDGE_GAP - this.combatClusterHeight();
    return Math.max(y, 0);
  }

  private combatX(column: number): number {
    return this.combatClusterX() + column * (FCL_CONTROL_SIZE + FCL_CONTROL_GAP);
  }

  private combatY(row: number): number {
    return this.combatClusterY() + row * (FCL_CONTROL_SIZE + FCL_CONTROL_GAP);
  }

  private hotbarSlotWidth(): number {
    const leftLimit: number = this.dpadX() + FCL_DPAD_SIZE + 8;
    const rightLimit: number = this.combatClusterX() - FCL_BAG_GAP - FCL_BAG_SIZE - 8;
    const available: number = Math.floor((rightLimit - leftLimit) / HOTBAR_KEYS.length);
    return Math.max(24, Math.min(HOTBAR_SLOT_WIDTH, available));
  }

  private hotbarWidth(): number {
    return HOTBAR_KEYS.length * this.hotbarSlotWidth();
  }

  private hotbarX(): number {
    return Math.max((this.viewWidth - this.hotbarWidth()) / 2, 0);
  }

  private hotbarY(): number {
    const y: number = this.viewHeight - this.bottomInsetValue() - FCL_EDGE_GAP - HOTBAR_SLOT_HEIGHT;
    return Math.max(y, 0);
  }

  private bagX(): number {
    return Math.max(this.viewWidth / 2 + this.hotbarWidth() / 2 + FCL_BAG_GAP, 0);
  }

  private bagY(): number {
    return Math.max(this.viewHeight - this.bottomInsetValue() - 44, 0);
  }

  private inventoryStripHeight(): number {
    return FCL_INVENTORY_STRIP_BUTTON_HEIGHT * 4 + FCL_INVENTORY_STRIP_GAP * 3;
  }

  private inventoryStripX(): number {
    return Math.max(this.viewWidth - Math.max(this.chrome.rightInset, 0) -
      FCL_EDGE_GAP - FCL_INVENTORY_STRIP_WIDTH, 0);
  }

  private inventoryStripY(): number {
    const centered: number = Math.max((this.viewHeight - this.inventoryStripHeight()) / 2, 0);
    const minimumTop: number = Math.max(this.chrome.topInset, 0) + 58;
    return Math.max(centered, minimumTop);
  }

  private builtinIndexOf(id: string): number {
    for (let i: number = 0; i < this.builtinLayout.length; i++) {
      if (this.builtinLayout[i].id === id) {
        return i;
      }
    }
    return -1;
  }

  private customIndexOf(id: string): number {
    for (let i: number = 0; i < this.customButtons.length; i++) {
      if (this.customButtons[i].id === id) {
        return i;
      }
    }
    return -1;
  }

  private findBuiltinState(id: string): HudBuiltinState | undefined {
    const index: number = this.builtinIndexOf(id);
    return index >= 0 ? this.builtinLayout[index] : undefined;
  }

  private findCustomButton(id: string): HudCustomButton | undefined {
    const index: number = this.customIndexOf(id);
    return index >= 0 ? this.customButtons[index] : undefined;
  }

  private isBuiltinHudId(id: string): boolean {
    for (const known of HUD_LAYOUT_IDS) {
      if (known === id) {
        return true;
      }
    }
    return false;
  }

  private hudBaseWidth(id: string): number {
    if (id === HUD_ID_DPAD) {
      return FCL_DPAD_SIZE;
    }
    if (id === HUD_ID_ACTION_USE || id === HUD_ID_ACTION_ATTACK ||
      id === HUD_ID_ACTION_JUMP || id === HUD_ID_ACTION_SNEAK) {
      return FCL_CONTROL_SIZE;
    }
    if (id === HUD_ID_ESC || id === HUD_ID_F3 || id === HUD_ID_F5) {
      return FCL_TOP_ESC_WIDTH;
    }
    if (id === HUD_ID_CHAT) {
      return FCL_TOP_CHAT_WIDTH;
    }
    if (id === HUD_ID_TAB) {
      return FCL_TOP_TAB_WIDTH;
    }
    if (id === HUD_ID_MODE) {
      return FCL_TOP_MODE_WIDTH;
    }
    if (id === HUD_ID_DROP) {
      return FCL_TOP_Q_SIZE;
    }
    if (id === HUD_ID_BAG) {
      return FCL_BAG_SIZE;
    }
    if (id === HUD_ID_MENU_BALL) {
      return FCL_MENU_BALL_SIZE;
    }
    if (id === HUD_ID_INV_ASSIST) {
      return FCL_INVENTORY_STRIP_WIDTH;
    }
    return 48;
  }

  private hudBaseHeight(id: string): number {
    if (id === HUD_ID_DPAD) {
      return FCL_DPAD_SIZE;
    }
    if (id === HUD_ID_ACTION_USE || id === HUD_ID_ACTION_ATTACK ||
      id === HUD_ID_ACTION_JUMP || id === HUD_ID_ACTION_SNEAK) {
      return FCL_CONTROL_SIZE;
    }
    if (id === HUD_ID_ESC || id === HUD_ID_F3 || id === HUD_ID_F5 ||
      id === HUD_ID_CHAT || id === HUD_ID_TAB || id === HUD_ID_MODE) {
      return FCL_TOP_KEY_HEIGHT;
    }
    if (id === HUD_ID_DROP) {
      return FCL_TOP_Q_SIZE;
    }
    if (id === HUD_ID_BAG) {
      return FCL_BAG_SIZE;
    }
    if (id === HUD_ID_MENU_BALL) {
      return FCL_MENU_BALL_SIZE;
    }
    if (id === HUD_ID_INV_ASSIST) {
      return this.inventoryStripHeight();
    }
    return 48;
  }

  private hudScale(id: string): number {
    const builtin: HudBuiltinState | undefined = this.findBuiltinState(id);
    if (builtin !== undefined) {
      return builtin.scale;
    }
    const custom: HudCustomButton | undefined = this.findCustomButton(id);
    if (custom !== undefined) {
      return custom.scale;
    }
    return 1.0;
  }

  private hudItemWidth(id: string): number {
    return this.hudBaseWidth(id) * this.hudScale(id);
  }

  private hudItemHeight(id: string): number {
    return this.hudBaseHeight(id) * this.hudScale(id);
  }

  private defaultHudDragCamera(id: string): boolean {
    return id === HUD_ID_ACTION_JUMP || id === HUD_ID_ACTION_SNEAK ||
      id === HUD_ID_ACTION_ATTACK || id === HUD_ID_ACTION_USE;
  }

  private hudDragCamera(id: string): boolean {
    const builtin: HudBuiltinState | undefined = this.findBuiltinState(id);
    if (builtin !== undefined) {
      return builtin.dragCamera;
    }
    const custom: HudCustomButton | undefined = this.findCustomButton(id);
    return custom !== undefined && custom.dragCamera;
  }

  private hudToggleMode(id: string): boolean {
    const builtin: HudBuiltinState | undefined = this.findBuiltinState(id);
    if (builtin !== undefined) {
      return builtin.toggleMode;
    }
    const custom: HudCustomButton | undefined = this.findCustomButton(id);
    return custom !== undefined && custom.toggleMode;
  }

  private hudItemVisible(id: string): boolean {
    const builtin: HudBuiltinState | undefined = this.findBuiltinState(id);
    if (builtin !== undefined) {
      return builtin.visible;
    }
    if (this.isBuiltinHudId(id)) {
      return true;
    }
    return this.findCustomButton(id) !== undefined;
  }

  private isHudLatched(id: string): boolean {
    return this.latchedHudIds.includes(id);
  }

  private isUiPressed(key: string): boolean {
    return this.pressedUiKeys.includes(key);
  }

  private setUiPress(key: string, event: TouchEvent): void {
    if (event.type === TouchType.Down) {
      if (!this.pressedUiKeys.includes(key)) {
        const next: string[] = this.pressedUiKeys.slice();
        next.push(key);
        this.pressedUiKeys = next;
      }
    } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
      const index: number = this.pressedUiKeys.indexOf(key);
      if (index >= 0) {
        const next: string[] = this.pressedUiKeys.slice();
        next.splice(index, 1);
        this.pressedUiKeys = next;
      }
    }
  }

  private customPressKey(id: string): string {
    return 'custom:' + id;
  }

  private hudCustomFontSize(label: string, baseFont: number): number {
    if (label.length <= 2) {
      return baseFont;
    }
    if (label.length <= 4) {
      return baseFont * 0.82;
    }
    if (label.length <= 6) {
      return baseFont * 0.68;
    }
    return baseFont * 0.56;
  }

  private defaultHudX(id: string): number {
    if (id === HUD_ID_DPAD) {
      return this.dpadX();
    }
    if (id === HUD_ID_ACTION_USE) {
      return this.combatX(1);
    }
    if (id === HUD_ID_ACTION_ATTACK) {
      return this.combatX(0);
    }
    if (id === HUD_ID_ACTION_JUMP) {
      return this.combatX(1);
    }
    if (id === HUD_ID_ACTION_SNEAK) {
      return this.combatX(1);
    }
    if (id === HUD_ID_ESC) {
      return this.topSafeX();
    }
    if (id === HUD_ID_F3) {
      return this.topSafeX() + FCL_TOP_ESC_WIDTH + FCL_TOP_KEY_GAP;
    }
    if (id === HUD_ID_F5) {
      return this.topSafeX() + FCL_TOP_ESC_WIDTH + FCL_TOP_KEY_GAP +
        FCL_TOP_SMALL_WIDTH + FCL_TOP_KEY_GAP;
    }
    if (id === HUD_ID_CHAT) {
      return this.topChatX();
    }
    if (id === HUD_ID_TAB) {
      return this.topRightX();
    }
    if (id === HUD_ID_MODE) {
      return this.topRightX() + FCL_TOP_TAB_WIDTH + FCL_TOP_KEY_GAP;
    }
    if (id === HUD_ID_DROP) {
      return this.topSafeX();
    }
    if (id === HUD_ID_BAG) {
      return this.bagX();
    }
    if (id === HUD_ID_MENU_BALL) {
      return this.menuBallX();
    }
    if (id === HUD_ID_INV_ASSIST) {
      return this.inventoryStripX();
    }
    return 0;
  }

  private defaultHudY(id: string): number {
    if (id === HUD_ID_DPAD) {
      return this.dpadY();
    }
    if (id === HUD_ID_ACTION_USE) {
      return this.combatY(0);
    }
    if (id === HUD_ID_ACTION_ATTACK) {
      return this.combatY(1);
    }
    if (id === HUD_ID_ACTION_JUMP) {
      return this.combatY(1);
    }
    if (id === HUD_ID_ACTION_SNEAK) {
      return this.combatY(2);
    }
    if (id === HUD_ID_ESC || id === HUD_ID_F3 || id === HUD_ID_F5 ||
      id === HUD_ID_CHAT || id === HUD_ID_TAB || id === HUD_ID_MODE ||
      id === HUD_ID_MENU_BALL) {
      return this.topSafeY();
    }
    if (id === HUD_ID_DROP) {
      return this.dropKeyY();
    }
    if (id === HUD_ID_BAG) {
      return this.bagY();
    }
    if (id === HUD_ID_INV_ASSIST) {
      return this.inventoryStripY();
    }
    return 0;
  }

  private clampHudX(id: string, x: number): number {
    const maxX: number = Math.max(this.viewWidth - this.hudItemWidth(id), 0);
    return Math.min(Math.max(x, 0), maxX);
  }

  private clampHudY(id: string, y: number): number {
    const maxY: number = Math.max(this.viewHeight - this.hudItemHeight(id), 0);
    return Math.min(Math.max(y, 0), maxY);
  }

  private hudX(id: string): number {
    const builtin: HudBuiltinState | undefined = this.findBuiltinState(id);
    if (builtin !== undefined) {
      return this.clampHudX(id, builtin.xRatio * this.viewWidth);
    }
    const custom: HudCustomButton | undefined = this.findCustomButton(id);
    if (custom !== undefined) {
      return this.clampHudX(id, custom.xRatio * this.viewWidth);
    }
    return this.clampHudX(id, this.defaultHudX(id));
  }

  private hudY(id: string): number {
    const builtin: HudBuiltinState | undefined = this.findBuiltinState(id);
    if (builtin !== undefined) {
      return this.clampHudY(id, builtin.yRatio * this.viewHeight);
    }
    const custom: HudCustomButton | undefined = this.findCustomButton(id);
    if (custom !== undefined) {
      return this.clampHudY(id, custom.yRatio * this.viewHeight);
    }
    return this.clampHudY(id, this.defaultHudY(id));
  }

  private hudItemLabel(id: string): string {
    if (id === HUD_ID_DPAD) {
      return '方向盘';
    }
    if (id === HUD_ID_ACTION_USE) {
      return '使用';
    }
    if (id === HUD_ID_ACTION_ATTACK) {
      return '攻击';
    }
    if (id === HUD_ID_ACTION_JUMP) {
      return '跳跃';
    }
    if (id === HUD_ID_ACTION_SNEAK) {
      return '潜行';
    }
    if (id === HUD_ID_ESC) {
      return 'Esc';
    }
    if (id === HUD_ID_F3) {
      return 'F3';
    }
    if (id === HUD_ID_F5) {
      return 'F5';
    }
    if (id === HUD_ID_CHAT) {
      return '聊天';
    }
    if (id === HUD_ID_TAB) {
      return 'Tab';
    }
    if (id === HUD_ID_MODE) {
      return '模式';
    }
    if (id === HUD_ID_DROP) {
      return 'Q';
    }
    if (id === HUD_ID_BAG) {
      return '背包';
    }
    if (id === HUD_ID_MENU_BALL) {
      return '菜单球';
    }
    if (id === HUD_ID_INV_ASSIST) {
      return '物品栏\n辅助条';
    }
    const custom: HudCustomButton | undefined = this.findCustomButton(id);
    return custom !== undefined ? custom.label : '';
  }

  private hudManageLabel(id: string): string {
    if (id === HUD_ID_ACTION_USE) {
      return '使用';
    }
    if (id === HUD_ID_ACTION_ATTACK) {
      return '攻击';
    }
    if (id === HUD_ID_ACTION_JUMP) {
      return '跳跃';
    }
    if (id === HUD_ID_ACTION_SNEAK) {
      return '潜行';
    }
    if (id === HUD_ID_INV_ASSIST) {
      return '物品栏条';
    }
    if (id === HUD_ID_DROP) {
      return 'Q 丢弃';
    }
    return this.hudItemLabel(id);
  }

  private hudItemLabelFontSize(id: string): number {
    if (id === HUD_ID_DPAD) {
      return 14;
    }
    if (id === HUD_ID_INV_ASSIST) {
      return 11;
    }
    const custom: HudCustomButton | undefined = this.findCustomButton(id);
    if (custom !== undefined) {
      if (custom.label.length <= 2) {
        return 12;
      }
      if (custom.label.length <= 4) {
        return 10;
      }
      return 9;
    }
    return 11;
  }

  private hudCanToggle(id: string): boolean {
    if (this.findCustomButton(id) !== undefined) {
      return true;
    }
    return id === HUD_ID_ACTION_USE || id === HUD_ID_ACTION_ATTACK ||
      id === HUD_ID_ACTION_JUMP || id === HUD_ID_ACTION_SNEAK ||
      id === HUD_ID_ESC || id === HUD_ID_F3 || id === HUD_ID_F5 ||
      id === HUD_ID_CHAT || id === HUD_ID_TAB || id === HUD_ID_DROP ||
      id === HUD_ID_BAG;
  }

  private hudActionKind(id: string): string {
    if (id === HUD_ID_ACTION_USE || id === HUD_ID_ACTION_ATTACK) {
      return 'mouse';
    }
    if (id === HUD_ID_ACTION_JUMP || id === HUD_ID_ACTION_SNEAK ||
      id === HUD_ID_ESC || id === HUD_ID_F3 || id === HUD_ID_F5 ||
      id === HUD_ID_CHAT || id === HUD_ID_TAB || id === HUD_ID_DROP ||
      id === HUD_ID_BAG) {
      return 'key';
    }
    const custom: HudCustomButton | undefined = this.findCustomButton(id);
    return custom !== undefined ? custom.kind : 'none';
  }

  private hudActionCode(id: string): number {
    if (id === HUD_ID_ACTION_USE) {
      return MOUSE_BUTTON_RIGHT;
    }
    if (id === HUD_ID_ACTION_ATTACK) {
      return MOUSE_BUTTON_LEFT;
    }
    if (id === HUD_ID_ACTION_JUMP) {
      return GLFW_KEY_SPACE;
    }
    if (id === HUD_ID_ACTION_SNEAK) {
      return GLFW_KEY_LEFT_SHIFT;
    }
    if (id === HUD_ID_ESC) {
      return GLFW_KEY_ESCAPE;
    }
    if (id === HUD_ID_F3) {
      return GLFW_KEY_F3;
    }
    if (id === HUD_ID_F5) {
      return GLFW_KEY_F5;
    }
    if (id === HUD_ID_CHAT) {
      return GLFW_KEY_T;
    }
    if (id === HUD_ID_TAB) {
      return GLFW_KEY_TAB;
    }
    if (id === HUD_ID_DROP) {
      return GLFW_KEY_Q;
    }
    if (id === HUD_ID_BAG) {
      return GLFW_KEY_E;
    }
    const custom: HudCustomButton | undefined = this.findCustomButton(id);
    return custom !== undefined ? custom.code : 0;
  }

  private hudActionWheelDelta(id: string): number {
    const custom: HudCustomButton | undefined = this.findCustomButton(id);
    return custom !== undefined ? custom.wheelDelta : 0;
  }

  private sendHudActionEdge(id: string, down: boolean): void {
    if (id === HUD_ID_ACTION_SNEAK) {
      this.updateShiftKeyState();
      return;
    }
    const kind: string = this.hudActionKind(id);
    if (kind === 'none') {
      return;
    }
    if (kind === 'wheel') {
      if (down) {
        const delta: number = this.hudActionWheelDelta(id);
        if (delta !== 0) {
          this.sendMouseWheel(delta);
        }
      }
      return;
    }
    if (kind === 'mouse') {
      this.sendMouseButton(this.hudActionCode(id), down);
      return;
    }
    this.sendKey(this.hudActionCode(id), down);
  }

  private addHudHeld(id: string): void {
    if (this.heldHudIds.includes(id)) {
      return;
    }
    const next: string[] = this.heldHudIds.slice();
    next.push(id);
    this.heldHudIds = next;
  }

  private addHudLatched(id: string): void {
    if (this.latchedHudIds.includes(id)) {
      return;
    }
    const next: string[] = this.latchedHudIds.slice();
    next.push(id);
    this.latchedHudIds = next;
  }

  private removeHudHeld(id: string): boolean {
    const index: number = this.heldHudIds.indexOf(id);
    if (index < 0) {
      return false;
    }
    const next: string[] = this.heldHudIds.slice();
    next.splice(index, 1);
    this.heldHudIds = next;
    return true;
  }

  private releaseHudAction(id: string): void {
    const held: boolean = this.heldHudIds.includes(id);
    const latched: boolean = this.latchedHudIds.includes(id);
    if (!held && !latched) {
      return;
    }
    if (held) {
      const nextHeld: string[] = this.heldHudIds.slice();
      nextHeld.splice(nextHeld.indexOf(id), 1);
      this.heldHudIds = nextHeld;
    }
    if (latched) {
      const nextLatched: string[] = this.latchedHudIds.slice();
      nextLatched.splice(nextLatched.indexOf(id), 1);
      this.latchedHudIds = nextLatched;
    }
    this.sendHudActionEdge(id, false);
  }

  private releaseAllHudActions(): void {
    const active: string[] = this.heldHudIds.concat(this.latchedHudIds);
    this.heldHudIds = [];
    this.latchedHudIds = [];
    for (const id of active) {
      if (id === HUD_ID_ACTION_SNEAK) {
        continue;
      }
      this.sendHudActionEdge(id, false);
    }
    this.updateShiftKeyState();
  }

  private handleHudActionTouch(id: string, event: TouchEvent): void {
    const dragEnabled: boolean = this.hudDragCamera(id);
    const changed: TouchObject[] = event.changedTouches;
    if (event.type === TouchType.Down &&
      (id === HUD_ID_ESC || this.hudActionCode(id) === GLFW_KEY_ESCAPE)) {
      this.closeChatIme();
    }
    if (event.type === TouchType.Down) {
      if (dragEnabled && changed.length > 0) {
        const touch: TouchObject = changed[0];
        this.hudDragTouchIds.set(id, touch.id);
        this.hudDragLastX.set(id, touch.x);
        this.hudDragLastY.set(id, touch.y);
      }
      if (this.hudToggleMode(id)) {
        if (this.latchedHudIds.includes(id)) {
          this.releaseHudAction(id);
          if (dragEnabled) {
            event.stopPropagation();
          }
          return;
        }
        this.addHudLatched(id);
        this.sendHudActionEdge(id, true);
        if (dragEnabled) {
          event.stopPropagation();
        }
        return;
      }
      if (this.heldHudIds.includes(id)) {
        if (dragEnabled) {
          event.stopPropagation();
        }
        return;
      }
      this.addHudHeld(id);
      this.sendHudActionEdge(id, true);
      if (dragEnabled) {
        event.stopPropagation();
      }
    } else if (event.type === TouchType.Move) {
      if (dragEnabled && this.effectiveViewMode()) {
        const trackedId: number | undefined = this.hudDragTouchIds.get(id);
        if (trackedId !== undefined) {
          let touch: TouchObject | undefined = undefined;
          for (const t of changed) {
            if (t.id === trackedId) {
              touch = t;
              break;
            }
          }
          if (touch === undefined) {
            for (const t of event.touches) {
              if (t.id === trackedId) {
                touch = t;
                break;
              }
            }
          }
          if (touch !== undefined) {
            const lastX: number = this.hudDragLastX.get(id) ?? touch.x;
            const lastY: number = this.hudDragLastY.get(id) ?? touch.y;
            const dx: number = touch.x - lastX;
            const dy: number = touch.y - lastY;
            this.hudDragLastX.set(id, touch.x);
            this.hudDragLastY.set(id, touch.y);
            if (dx !== 0 || dy !== 0) {
              const sensitivity: number = this.lookSensitivity();
              this.sendMouseMotion(dx * sensitivity, dy * sensitivity);
            }
          }
          event.stopPropagation();
        }
      }
    } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
      if (dragEnabled) {
        this.hudDragTouchIds.delete(id);
        this.hudDragLastX.delete(id);
        this.hudDragLastY.delete(id);
      }
      if (this.hudToggleMode(id) && this.latchedHudIds.includes(id)) {
        if (dragEnabled) {
          event.stopPropagation();
        }
        return;
      }
      if (this.removeHudHeld(id)) {
        this.sendHudActionEdge(id, false);
        if (event.type === TouchType.Up &&
          (id === HUD_ID_CHAT || this.hudActionCode(id) === GLFW_KEY_T)) {
          setTimeout(() => {
            this.openChatIme();
          }, 60);
        }
      }
      if (dragEnabled) {
        event.stopPropagation();
      }
    }
  }

  private defaultBuiltinState(id: string): HudBuiltinState {
    const width: number = this.hudBaseWidth(id);
    const height: number = this.hudBaseHeight(id);
    const x: number = Math.min(Math.max(this.defaultHudX(id), 0),
      Math.max(this.viewWidth - width, 0));
    const y: number = Math.min(Math.max(this.defaultHudY(id), 0),
      Math.max(this.viewHeight - height, 0));
    return {
      id: id,
      xRatio: this.viewWidth > 0 ? x / this.viewWidth : 0,
      yRatio: this.viewHeight > 0 ? y / this.viewHeight : 0,
      scale: 1.0,
      toggleMode: false,
      dragCamera: this.defaultHudDragCamera(id),
      visible: true
    };
  }

  private buildDefaultBuiltinLayout(): HudBuiltinState[] {
    const result: HudBuiltinState[] = [];
    if (this.viewWidth <= 0 || this.viewHeight <= 0) {
      return result;
    }
    for (const id of HUD_LAYOUT_IDS) {
      result.push(this.defaultBuiltinState(id));
    }
    return result;
  }

  private mergeBuiltinLayout(loaded: HudBuiltinState[]): HudBuiltinState[] {
    const merged: HudBuiltinState[] = [];
    for (const id of HUD_LAYOUT_IDS) {
      let found: HudBuiltinState | undefined = undefined;
      for (const item of loaded) {
        if (item.id === id) {
          found = item;
          break;
        }
      }
      if (found === undefined) {
        merged.push(this.defaultBuiltinState(id));
        continue;
      }
      merged.push({
        id: id,
        xRatio: Math.min(1, Math.max(0, found.xRatio)),
        yRatio: Math.min(1, Math.max(0, found.yRatio)),
        scale: Math.min(1.6, Math.max(0.6, Math.round(found.scale * 20) / 20)),
        toggleMode: found.toggleMode === true,
        dragCamera: typeof found.dragCamera === 'boolean'
          ? found.dragCamera : this.defaultHudDragCamera(id),
        visible: found.visible !== false
      });
    }
    return merged;
  }

  private ensureBuiltinLayoutInitialized(): void {
    if (this.builtinsInitialized || this.viewWidth <= 0 || this.viewHeight <= 0) {
      return;
    }
    this.builtinsInitialized = true;
    this.builtinLayout = this.buildDefaultBuiltinLayout();
  }

  private resolveHudFilesDir(): string {
    try {
      const hostContext = this.getUIContext().getHostContext();
      if (hostContext !== undefined) {
        const context: common.UIAbilityContext = hostContext as common.UIAbilityContext;
        return context.filesDir;
      }
    } catch (error) {
    }
    return '';
  }

  private loadHudLayout(): void {
    if (this.layoutLoadAttempted || this.viewWidth <= 0 || this.viewHeight <= 0) {
      return;
    }
    const filesDir: string = this.resolveHudFilesDir();
    if (filesDir.length === 0) {
      return;
    }
    this.layoutLoadAttempted = true;
    this.layoutFilesDir = filesDir;
    const leftStep: number = (FCL_TOP_ESC_WIDTH + FCL_TOP_KEY_GAP) / this.viewWidth;
    const rightStep: number = (FCL_TOP_TAB_WIDTH + FCL_TOP_KEY_GAP) / this.viewWidth;
    const loaded: HudLayoutLoadResult =
      HudLayoutStore.load(filesDir, leftStep, rightStep);
    if (loaded.builtins.length > 0) {
      this.builtinLayout = this.mergeBuiltinLayout(loaded.builtins);
    }
    this.customButtons = loaded.customButtons;
    if (loaded.fromV1) {
      this.saveHudLayout();
    }
  }

  private saveHudLayout(): void {
    if (this.layoutFilesDir.length === 0) {
      this.layoutFilesDir = this.resolveHudFilesDir();
    }
    if (this.layoutFilesDir.length === 0 || this.viewWidth <= 0 || this.viewHeight <= 0 ||
      this.builtinLayout.length === 0) {
      return;
    }
    if (!HudLayoutStore.save(this.layoutFilesDir, this.builtinLayout, this.customButtons)) {
      this.appendLocalLog('[HHMCL/UI] 保存 HUD 布局失败');
    }
  }

  private moveHudItemTo(id: string, rawX: number, rawY: number): void {
    if (this.viewWidth <= 0 || this.viewHeight <= 0) {
      return;
    }
    const x: number = this.clampHudX(id, rawX);
    const y: number = this.clampHudY(id, rawY);
    const xRatio: number = x / this.viewWidth;
    const yRatio: number = y / this.viewHeight;
    const builtinIndex: number = this.builtinIndexOf(id);
    if (builtinIndex >= 0) {
      const nextBuiltins: HudBuiltinState[] = this.builtinLayout.slice();
      const old: HudBuiltinState = nextBuiltins[builtinIndex];
      nextBuiltins[builtinIndex] = {
        id: old.id,
        xRatio: xRatio,
        yRatio: yRatio,
        scale: old.scale,
        toggleMode: old.toggleMode,
        dragCamera: old.dragCamera,
        visible: old.visible
      };
      this.builtinLayout = nextBuiltins;
      return;
    }
    const customIndex: number = this.customIndexOf(id);
    if (customIndex >= 0) {
      const nextCustom: HudCustomButton[] = this.customButtons.slice();
      const old: HudCustomButton = nextCustom[customIndex];
      nextCustom[customIndex] = {
        id: old.id,
        label: old.label,
        kind: old.kind,
        code: old.code,
        wheelDelta: old.wheelDelta,
        xRatio: xRatio,
        yRatio: yRatio,
        scale: old.scale,
        toggleMode: old.toggleMode,
        dragCamera: old.dragCamera
      };
      this.customButtons = nextCustom;
    }
  }

  private setHudScale(id: string, scale: number): void {
    if (this.findBuiltinState(id) === undefined && this.findCustomButton(id) === undefined) {
      return;
    }
    const normalized: number = Math.min(1.6, Math.max(0.6, Math.round(scale * 20) / 20));
    const currentX: number = this.hudX(id);
    const currentY: number = this.hudY(id);
    const builtinIndex: number = this.builtinIndexOf(id);
    if (builtinIndex >= 0) {
      const nextBuiltins: HudBuiltinState[] = this.builtinLayout.slice();
      const old: HudBuiltinState = nextBuiltins[builtinIndex];
      nextBuiltins[builtinIndex] = {
        id: old.id,
        xRatio: old.xRatio,
        yRatio: old.yRatio,
        scale: normalized,
        toggleMode: old.toggleMode,
        dragCamera: old.dragCamera,
        visible: old.visible
      };
      this.builtinLayout = nextBuiltins;
      this.moveHudItemTo(id, currentX, currentY);
      return;
    }
    const customIndex: number = this.customIndexOf(id);
    if (customIndex >= 0) {
      const nextCustom: HudCustomButton[] = this.customButtons.slice();
      const old: HudCustomButton = nextCustom[customIndex];
      nextCustom[customIndex] = {
        id: old.id,
        label: old.label,
        kind: old.kind,
        code: old.code,
        wheelDelta: old.wheelDelta,
        xRatio: old.xRatio,
        yRatio: old.yRatio,
        scale: normalized,
        toggleMode: old.toggleMode,
        dragCamera: old.dragCamera
      };
      this.customButtons = nextCustom;
      this.moveHudItemTo(id, currentX, currentY);
    }
  }

  private setHudToggleMode(id: string, toggleMode: boolean): void {
    if (!this.hudCanToggle(id)) {
      return;
    }
    this.releaseHudAction(id);
    const builtinIndex: number = this.builtinIndexOf(id);
    if (builtinIndex >= 0) {
      const nextBuiltins: HudBuiltinState[] = this.builtinLayout.slice();
      const old: HudBuiltinState = nextBuiltins[builtinIndex];
      nextBuiltins[builtinIndex] = {
        id: old.id,
        xRatio: old.xRatio,
        yRatio: old.yRatio,
        scale: old.scale,
        toggleMode: toggleMode,
        dragCamera: old.dragCamera,
        visible: old.visible
      };
      this.builtinLayout = nextBuiltins;
      this.saveHudLayout();
      return;
    }
    const customIndex: number = this.customIndexOf(id);
    if (customIndex >= 0) {
      const nextCustom: HudCustomButton[] = this.customButtons.slice();
      const old: HudCustomButton = nextCustom[customIndex];
      nextCustom[customIndex] = {
        id: old.id,
        label: old.label,
        kind: old.kind,
        code: old.code,
        wheelDelta: old.wheelDelta,
        xRatio: old.xRatio,
        yRatio: old.yRatio,
        scale: old.scale,
        toggleMode: toggleMode,
        dragCamera: old.dragCamera
      };
      this.customButtons = nextCustom;
      this.saveHudLayout();
    }
  }

  private setHudDragCamera(id: string, enabled: boolean): void {
    if (!this.hudCanToggle(id)) {
      return;
    }
    const builtinIndex: number = this.builtinIndexOf(id);
    if (builtinIndex >= 0) {
      const nextBuiltins: HudBuiltinState[] = this.builtinLayout.slice();
      const old: HudBuiltinState = nextBuiltins[builtinIndex];
      nextBuiltins[builtinIndex] = {
        id: old.id,
        xRatio: old.xRatio,
        yRatio: old.yRatio,
        scale: old.scale,
        toggleMode: old.toggleMode,
        dragCamera: enabled,
        visible: old.visible
      };
      this.builtinLayout = nextBuiltins;
      this.saveHudLayout();
      return;
    }
    const customIndex: number = this.customIndexOf(id);
    if (customIndex >= 0) {
      const nextCustom: HudCustomButton[] = this.customButtons.slice();
      const old: HudCustomButton = nextCustom[customIndex];
      nextCustom[customIndex] = {
        id: old.id,
        label: old.label,
        kind: old.kind,
        code: old.code,
        wheelDelta: old.wheelDelta,
        xRatio: old.xRatio,
        yRatio: old.yRatio,
        scale: old.scale,
        toggleMode: old.toggleMode,
        dragCamera: enabled
      };
      this.customButtons = nextCustom;
      this.saveHudLayout();
    }
  }

  private setBuiltinVisible(id: string, visible: boolean): void {
    const builtinIndex: number = this.builtinIndexOf(id);
    if (builtinIndex < 0) {
      return;
    }
    if (!visible) {
      this.releaseHudAction(id);
    }
    const nextBuiltins: HudBuiltinState[] = this.builtinLayout.slice();
    const old: HudBuiltinState = nextBuiltins[builtinIndex];
    nextBuiltins[builtinIndex] = {
      id: old.id,
      xRatio: old.xRatio,
      yRatio: old.yRatio,
      scale: old.scale,
      toggleMode: old.toggleMode,
      dragCamera: old.dragCamera,
      visible: visible
    };
    this.builtinLayout = nextBuiltins;
    this.saveHudLayout();
  }

  private toggleBuiltinVisibility(id: string): void {
    this.setBuiltinVisible(id, !this.hudItemVisible(id));
  }

  private deleteCustomButton(id: string): void {
    const customIndex: number = this.customIndexOf(id);
    if (customIndex < 0) {
      return;
    }
    this.releaseHudAction(id);
    const nextCustom: HudCustomButton[] = this.customButtons.slice();
    nextCustom.splice(customIndex, 1);
    this.customButtons = nextCustom;
    if (this.selectedHudId === id) {
      this.selectedHudId = '';
    }
    this.saveHudLayout();
  }

  private hudDrawIds(): string[] {
    const ids: string[] = [];
    for (const id of HUD_LAYOUT_IDS) {
      if (this.hudItemVisible(id)) {
        ids.push(id);
      }
    }
    for (const button of this.customButtons) {
      ids.push(button.id);
    }
    return ids;
  }

  private hudEditItemAt(x: number, y: number): string {
    const ids: string[] = this.hudDrawIds();
    for (let i: number = ids.length - 1; i >= 0; i--) {
      const id: string = ids[i];
      const itemX: number = this.hudX(id);
      const itemY: number = this.hudY(id);
      if (x >= itemX && x <= itemX + this.hudItemWidth(id) &&
        y >= itemY && y <= itemY + this.hudItemHeight(id)) {
        return id;
      }
    }
    return '';
  }

  private hudSelectedItemValid(): boolean {
    if (this.selectedHudId.length === 0) {
      return false;
    }
    return this.findBuiltinState(this.selectedHudId) !== undefined ||
      this.findCustomButton(this.selectedHudId) !== undefined;
  }

  private handleHudLayoutEditTouch(event: TouchEvent): void {
    const changed: TouchObject[] = event.changedTouches;
    if (changed.length === 0) {
      return;
    }
    const touch: TouchObject = changed[0];
    if (event.type === TouchType.Down) {
      if (this.editDragId.length > 0) {
        return;
      }
      const id: string = this.hudEditItemAt(touch.x, touch.y);
      if (id.length === 0) {
        this.selectedHudId = '';
        return;
      }
      this.selectedHudId = id;
      this.editDragId = id;
      this.editDragTouchId = touch.id;
      this.editDragOffsetX = touch.x - this.hudX(id);
      this.editDragOffsetY = touch.y - this.hudY(id);
    } else if (event.type === TouchType.Move) {
      if (this.editDragId.length === 0 || touch.id !== this.editDragTouchId) {
        return;
      }
      this.moveHudItemTo(this.editDragId, touch.x - this.editDragOffsetX,
        touch.y - this.editDragOffsetY);
    } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
      if (this.editDragId.length === 0 || touch.id !== this.editDragTouchId) {
        return;
      }
      this.editDragId = '';
      this.editDragTouchId = -1;
      if (event.type === TouchType.Up) {
        this.saveHudLayout();
      }
    }
  }

  private enterHudLayoutEdit(): void {
    if (this.layoutEditMode) {
      return;
    }
    this.releaseAllInputs();
    this.menuPanelVisible = false;
    this.hudPressedMask = 0;
    this.pressedUiKeys = [];
    this.selectedHudId = '';
    this.addPanelVisible = false;
    this.editDragId = '';
    this.editDragTouchId = -1;
    this.layoutEditMode = true;
  }

  private finishHudLayoutEdit(): void {
    this.saveHudLayout();
    this.editDragId = '';
    this.editDragTouchId = -1;
    this.selectedHudId = '';
    this.addPanelVisible = false;
    this.layoutEditMode = false;
    this.releaseAllInputs();
  }

  private resetHudLayout(): void {
    this.releaseAllInputs();
    this.builtinLayout = this.buildDefaultBuiltinLayout();
    this.customButtons = [];
    this.selectedHudId = '';
    this.addPanelVisible = false;
    this.addPresetId = '';
    this.addLabelDraft = '';
    this.addToggleMode = false;
    this.addDragCamera = false;
    this.addScalePercent = 100;
    this.editDragId = '';
    this.editDragTouchId = -1;
    this.saveHudLayout();
  }

  private openAddPanel(): void {
    this.addPresetId = '';
    this.addLabelDraft = '';
    this.addToggleMode = false;
    this.addDragCamera = false;
    this.addScalePercent = 100;
    this.addPanelVisible = true;
  }

  private closeAddPanel(): void {
    this.addPanelVisible = false;
  }

  private findPresetById(id: string): HudKeyPreset | undefined {
    for (const preset of HUD_KEY_PRESETS) {
      if (preset.id === id) {
        return preset;
      }
    }
    return undefined;
  }

  private selectAddPreset(preset: HudKeyPreset): void {
    this.addPresetId = preset.id;
    this.addLabelDraft = preset.name;
  }

  private addCustomButton(): void {
    const preset: HudKeyPreset | undefined = this.findPresetById(this.addPresetId);
    if (preset === undefined || this.viewWidth <= 0 || this.viewHeight <= 0) {
      return;
    }
    let label: string = this.addLabelDraft.trim();
    if (label.length === 0) {
      label = preset.name;
    }
    if (label.length > 6) {
      label = label.substring(0, 6);
    }
    const scale: number = Math.min(1.6, Math.max(0.6,
      Math.round(this.addScalePercent / 5) * 5 / 100));
    const width: number = 48 * scale;
    const height: number = 48 * scale;
    const x: number = Math.max((this.viewWidth - width) / 2, 0);
    const y: number = Math.max((this.viewHeight - height) / 2, 0);
    let id: string = `custom-${Date.now()}-${this.customButtonSeq}`;
    this.customButtonSeq++;
    while (this.findCustomButton(id) !== undefined) {
      id = `custom-${Date.now()}-${this.customButtonSeq}`;
      this.customButtonSeq++;
    }
    const button: HudCustomButton = {
      id: id,
      label: label,
      kind: preset.kind,
      code: preset.code,
      wheelDelta: preset.wheelDelta,
      xRatio: x / this.viewWidth,
      yRatio: y / this.viewHeight,
      scale: scale,
      toggleMode: this.addToggleMode,
      dragCamera: this.addDragCamera
    };
    const next: HudCustomButton[] = this.customButtons.slice();
    next.push(button);
    this.customButtons = next;
    this.selectedHudId = id;
    this.addPanelVisible = false;
    this.saveHudLayout();
  }

  private logPanelWidth(): number {
    const sideInsets: number = Math.max(this.chrome.leftInset, 0) + Math.max(this.chrome.rightInset, 0);
    const availableWidth: number = Math.max(this.viewWidth - sideInsets - 24, 0);
    return Math.min(availableWidth * 0.94, 980);
  }

  private logPanelHeight(): number {
    const proportionalHeight: number = this.viewHeight * 0.34;
    return Math.min(Math.max(proportionalHeight, 100), 256);
  }

  private logPanelX(): number {
    return Math.max((this.viewWidth - this.logPanelWidth()) / 2, 0);
  }

  private logPanelY(): number {
    return Math.max(this.chrome.topInset, 0) + 88;
  }

  // ---------------------------------------------------------------------------
  // UI builders
  // ---------------------------------------------------------------------------

  @Builder
  HudClickButton(label: string, bit: number, buttonWidth: number, buttonHeight: number,
    corner: number, fontSize: number, action: () => void) {
    Button(label)
      .width(buttonWidth)
      .height(buttonHeight)
      .fontSize(fontSize)
      .fontWeight(FontWeight.Medium)
      .fontColor('#FFFFFF')
      .padding(0)
      .backgroundColor((this.hudPressedMask & bit) !== 0 ? '#4DFFFFFF' : '#1FFFFFFF')
      .border({ width: 1, color: '#59FFFFFF' })
      .borderRadius(corner)
      .stateEffect(false)
      .onTouch((event: TouchEvent) => {
        this.setHudPress(bit, event);
      })
      .onClick(() => {
        action();
      })
  }

  @Builder
  HudAccentButton(label: string, bit: number, buttonWidth: number, buttonHeight: number,
    corner: number, fontSize: number, action: () => void) {
    Button(label)
      .width(buttonWidth)
      .height(buttonHeight)
      .fontSize(fontSize)
      .fontWeight(FontWeight.Bold)
      .fontColor('#FFFFFF')
      .padding(0)
      .backgroundColor((this.hudPressedMask & bit) !== 0 ? '#4DFFFFFF' : '#3D60A5FA')
      .border({ width: 1.2, color: '#CC60A5FA' })
      .borderRadius(corner)
      .stateEffect(false)
      .onTouch((event: TouchEvent) => {
        this.setHudPress(bit, event);
      })
      .onClick(() => {
        action();
      })
  }

  @Builder
  FpsHud() {
    Row() {
      if (this.frameGenStatus.requestedMode !== 0 &&
        this.frameGenStatus.lastError === 1009500003) {
        Text(`原生 ${this.fpsText(this.frameGenStatus.nativeFps)} | `)
          .fontSize(11)
          .fontWeight(FontWeight.Medium)
          .fontColor('#FFFFFF')
        Text('预热中')
          .fontSize(11)
          .fontWeight(FontWeight.Medium)
          .fontColor('#FDE68A')
      } else if (this.frameGenStatus.requestedMode === 0 || this.frameGenStatus.active === 0) {
        Text(`原生 ${this.fpsText(this.frameGenStatus.nativeFps)} FPS`)
          .fontSize(11)
          .fontWeight(FontWeight.Medium)
          .fontColor('#FFFFFF')
      } else {
        Text(`原生 ${this.fpsText(this.frameGenStatus.nativeFps)} | `)
          .fontSize(11)
          .fontWeight(FontWeight.Medium)
          .fontColor('#FFFFFF')
        Text(`补帧 ${this.fpsText(this.frameGenStatus.outputFps)} FPS`)
          .fontSize(11)
          .fontWeight(FontWeight.Bold)
          .fontColor('#4ADE80')
      }
    }
    .alignItems(VerticalAlign.Center)
    .padding({ left: 9, right: 9, top: 4, bottom: 4 })
    .backgroundColor('#A60F172A')
    .border({ width: 1, color: '#66FFFFFF' })
    .borderRadius(12)
    .position({ x: this.fpsHudX(), y: 10 })
    .hitTestBehavior(HitTestMode.None)
  }

  @Builder
  HudStringToggleButton(label: string, pressKey: string, active: boolean, buttonWidth: number,
    buttonHeight: number, corner: number, fontSize: number, action: () => void) {
    Button(label)
      .width(buttonWidth)
      .height(buttonHeight)
      .fontSize(fontSize)
      .fontWeight(FontWeight.Medium)
      .fontColor('#FFFFFF')
      .padding(0)
      .backgroundColor((this.isUiPressed(pressKey) || active) ? '#4DFFFFFF' : '#1FFFFFFF')
      .border({ width: 1, color: active ? '#99FFFFFF' : '#59FFFFFF' })
      .borderRadius(corner)
      .stateEffect(false)
      .onTouch((event: TouchEvent) => {
        this.setUiPress(pressKey, event);
      })
      .onClick(() => {
        action();
      })
  }

  @Builder
  HudToggleButton(label: string, bit: number, active: boolean, buttonWidth: number,
    buttonHeight: number, corner: number, fontSize: number, action: () => void) {
    Button(label)
      .width(buttonWidth)
      .height(buttonHeight)
      .fontSize(fontSize)
      .fontWeight(FontWeight.Medium)
      .fontColor('#FFFFFF')
      .padding(0)
      .backgroundColor((this.hudPressedMask & bit) !== 0 || active ? '#4DFFFFFF' : '#1FFFFFFF')
      .border({ width: 1, color: active ? '#99FFFFFF' : '#59FFFFFF' })
      .borderRadius(corner)
      .stateEffect(false)
      .onTouch((event: TouchEvent) => {
        this.setHudPress(bit, event);
      })
      .onClick(() => {
        action();
      })
  }

  @Builder
  HudDangerButton(label: string, bit: number, buttonWidth: number, buttonHeight: number,
    corner: number, fontSize: number, action: () => void) {
    Button(label)
      .width(buttonWidth)
      .height(buttonHeight)
      .fontSize(fontSize)
      .fontWeight(FontWeight.Medium)
      .fontColor('#FFFFFF')
      .padding(0)
      .backgroundColor((this.hudPressedMask & bit) !== 0 ? '#4DFFFFFF' : '#66B91C1C')
      .border({
        width: 1,
        color: (this.hudPressedMask & bit) !== 0 ? '#99FFFFFF' : '#80FF6B6B'
      })
      .borderRadius(corner)
      .stateEffect(false)
      .onTouch((event: TouchEvent) => {
        this.setHudPress(bit, event);
      })
      .onClick(() => {
        action();
      })
  }

  @Builder
  HudHoldKeyButton(label: string, bit: number, code: number, buttonWidth: number,
    buttonHeight: number, corner: number, fontSize: number) {
    Button(label)
      .width(buttonWidth)
      .height(buttonHeight)
      .fontSize(fontSize)
      .fontWeight(FontWeight.Medium)
      .fontColor('#FFFFFF')
      .padding(0)
      .backgroundColor((this.hudPressedMask & bit) !== 0 ? '#4DFFFFFF' : '#1FFFFFFF')
      .border({ width: 1, color: '#59FFFFFF' })
      .borderRadius(corner)
      .stateEffect(false)
      .onTouch((event: TouchEvent) => {
        this.setHudPress(bit, event);
        this.handleKeyTouch(code, event);
      })
  }

  @Builder
  HudHoldMouseButton(label: string, bit: number, mouseButton: number, buttonWidth: number,
    buttonHeight: number, corner: number, fontSize: number) {
    Button(label)
      .width(buttonWidth)
      .height(buttonHeight)
      .fontSize(fontSize)
      .fontWeight(FontWeight.Medium)
      .fontColor('#FFFFFF')
      .padding(0)
      .backgroundColor((this.hudPressedMask & bit) !== 0 ? '#4DFFFFFF' : '#1FFFFFFF')
      .border({ width: 1, color: '#59FFFFFF' })
      .borderRadius(corner)
      .stateEffect(false)
      .onTouch((event: TouchEvent) => {
        this.setHudPress(bit, event);
        this.handleMouseTouch(mouseButton, event);
      })
  }

  @Builder
  HudActionTextButton(id: string, label: string, bit: number, corner: number, fontSize: number) {
    Button(label)
      .width(this.hudItemWidth(id))
      .height(this.hudItemHeight(id))
      .fontSize(fontSize * this.hudScale(id))
      .fontWeight(FontWeight.Medium)
      .fontColor('#FFFFFF')
      .padding(0)
      .backgroundColor(this.isHudLatched(id) ? '#5960A5FA' :
        ((this.hudPressedMask & bit) !== 0 ? '#4DFFFFFF' : '#1FFFFFFF'))
      .border({
        width: this.isHudLatched(id) ? 1.5 : 1,
        color: this.isHudLatched(id) ? '#FF60A5FA' : '#59FFFFFF'
      })
      .borderRadius(corner * this.hudScale(id))
      .stateEffect(false)
      .position({ x: this.hudX(id), y: this.hudY(id) })
      .hitTestBehavior(HitTestMode.Block)
      .onTouch((event: TouchEvent) => {
        this.setHudPress(bit, event);
        this.handleHudActionTouch(id, event);
      })
  }

  @Builder
  HudUiButton(label: string, pressKey: string, active: boolean, buttonWidth: number,
    buttonHeight: number, corner: number, fontSize: number, action: () => void) {
    Button(label)
      .width(buttonWidth)
      .height(buttonHeight)
      .fontSize(fontSize)
      .fontWeight(FontWeight.Medium)
      .fontColor('#FFFFFF')
      .padding(0)
      .backgroundColor(active ? '#3D60A5FA' :
        (this.isUiPressed(pressKey) ? '#4DFFFFFF' : '#1FFFFFFF'))
      .border({ width: 1, color: active ? '#CC60A5FA' : '#59FFFFFF' })
      .borderRadius(corner)
      .stateEffect(false)
      .onTouch((event: TouchEvent) => {
        this.setUiPress(pressKey, event);
      })
      .onClick(() => {
        action();
      })
  }

  @Builder
  HudUiDangerButton(label: string, pressKey: string, buttonWidth: number, buttonHeight: number,
    corner: number, fontSize: number, action: () => void) {
    Button(label)
      .width(buttonWidth)
      .height(buttonHeight)
      .fontSize(fontSize)
      .fontWeight(FontWeight.Medium)
      .fontColor('#FFFFFF')
      .padding(0)
      .backgroundColor(this.isUiPressed(pressKey) ? '#4DFFFFFF' : '#66B91C1C')
      .border({ width: 1, color: this.isUiPressed(pressKey) ? '#99FFFFFF' : '#80FF6B6B' })
      .borderRadius(corner)
      .stateEffect(false)
      .onTouch((event: TouchEvent) => {
        this.setUiPress(pressKey, event);
      })
      .onClick(() => {
        action();
      })
  }

  @Builder
  CustomHudButton(button: HudCustomButton) {
    Button(button.label)
      .width(this.hudItemWidth(button.id))
      .height(this.hudItemHeight(button.id))
      .fontSize(this.hudCustomFontSize(button.label, 12) * this.hudScale(button.id))
      .fontWeight(FontWeight.Medium)
      .fontColor('#FFFFFF')
      .padding(0)
      .backgroundColor(this.isHudLatched(button.id) ? '#5960A5FA' :
        (this.isUiPressed(this.customPressKey(button.id)) ? '#4DFFFFFF' : '#1FFFFFFF'))
      .border({
        width: this.isHudLatched(button.id) ? 1.5 : 1,
        color: this.isHudLatched(button.id) ? '#FF60A5FA' : '#59FFFFFF'
      })
      .borderRadius(12 * this.hudScale(button.id))
      .stateEffect(false)
      .position({ x: this.hudX(button.id), y: this.hudY(button.id) })
      .hitTestBehavior(HitTestMode.Block)
      .onTouch((event: TouchEvent) => {
        this.setUiPress(this.customPressKey(button.id), event);
        this.handleHudActionTouch(button.id, event);
      })
  }

  @Builder
  CustomHudButtons() {
    ForEach(this.customButtons, (button: HudCustomButton) => {
      this.CustomHudButton(button)
    }, (button: HudCustomButton) => button.id)
  }

  @Builder
  EscKey() {
    this.HudActionTextButton(HUD_ID_ESC, 'Esc', PRESS_ESC, FCL_TOP_KEY_RADIUS, 12)
  }

  @Builder
  F3Key() {
    this.HudActionTextButton(HUD_ID_F3, 'F3', PRESS_F3, FCL_TOP_KEY_RADIUS, 12)
  }

  @Builder
  F5Key() {
    this.HudActionTextButton(HUD_ID_F5, 'F5', PRESS_F5, FCL_TOP_KEY_RADIUS, 12)
  }

  @Builder
  ChatKey() {
    this.HudActionTextButton(HUD_ID_CHAT, '聊天', PRESS_CHAT, FCL_TOP_KEY_RADIUS, 11)
  }

  @Builder
  TabKey() {
    this.HudActionTextButton(HUD_ID_TAB, 'Tab', PRESS_TAB, FCL_TOP_KEY_RADIUS, 12)
  }

  @Builder
  DropKey() {
    this.HudActionTextButton(HUD_ID_DROP, 'Q', PRESS_TOP_Q, 10, 13)
  }

  @Builder
  ModeKey() {
    Row() {
      GamePanelActionButton({
        label: this.shortInputModeLabel(),
        buttonWidth: this.hudItemWidth(HUD_ID_MODE),
        buttonHeight: this.hudItemHeight(HUD_ID_MODE),
        corner: FCL_TOP_KEY_RADIUS * this.hudScale(HUD_ID_MODE),
        fontSize: 12 * this.hudScale(HUD_ID_MODE),
        onTrigger: () => {
          this.cycleInputMode();
        }
      })
    }
    .position({ x: this.hudX(HUD_ID_MODE), y: this.hudY(HUD_ID_MODE) })
  }

  @Builder
  MenuBall() {
    Stack({ alignContent: Alignment.Center }) {
      Column({ space: 2 * this.hudScale(HUD_ID_MENU_BALL) }) {
        Row({ space: 2 * this.hudScale(HUD_ID_MENU_BALL) }) {
          Row()
            .width(6 * this.hudScale(HUD_ID_MENU_BALL))
            .height(6 * this.hudScale(HUD_ID_MENU_BALL))
            .backgroundColor('#FFFFFF')
            .borderRadius(1 * this.hudScale(HUD_ID_MENU_BALL))
          Row()
            .width(6 * this.hudScale(HUD_ID_MENU_BALL))
            .height(6 * this.hudScale(HUD_ID_MENU_BALL))
            .backgroundColor('#FFFFFF')
            .borderRadius(1 * this.hudScale(HUD_ID_MENU_BALL))
        }
        Row({ space: 2 * this.hudScale(HUD_ID_MENU_BALL) }) {
          Row()
            .width(6 * this.hudScale(HUD_ID_MENU_BALL))
            .height(6 * this.hudScale(HUD_ID_MENU_BALL))
            .backgroundColor('#FFFFFF')
            .borderRadius(1 * this.hudScale(HUD_ID_MENU_BALL))
          Row()
            .width(6 * this.hudScale(HUD_ID_MENU_BALL))
            .height(6 * this.hudScale(HUD_ID_MENU_BALL))
            .backgroundColor('#FFFFFF')
            .borderRadius(1 * this.hudScale(HUD_ID_MENU_BALL))
        }
      }
      .hitTestBehavior(HitTestMode.None)
    }
    .width(this.hudItemWidth(HUD_ID_MENU_BALL))
    .height(this.hudItemHeight(HUD_ID_MENU_BALL))
    .backgroundColor(this.isUiPressed('menuBall') ? '#4DFFFFFF' : '#B3101824')
    .border({ width: 1.4, color: '#F2FFFFFF' })
    .borderRadius(this.hudItemWidth(HUD_ID_MENU_BALL) / 2)
    .position({ x: this.hudX(HUD_ID_MENU_BALL), y: this.hudY(HUD_ID_MENU_BALL) })
    .onTouch((event: TouchEvent) => {
      this.setUiPress('menuBall', event);
    })
    .onClick(() => {
      this.openMenuPanel();
    })
  }

  @Builder
  HiddenMenuHotspot() {
    Row()
      .width(this.hudItemWidth(HUD_ID_MENU_BALL))
      .height(this.hudItemHeight(HUD_ID_MENU_BALL))
      .backgroundColor('#00000000')
      .position({ x: this.hudX(HUD_ID_MENU_BALL), y: this.hudY(HUD_ID_MENU_BALL) })
      .hitTestBehavior(HitTestMode.Block)
      .onClick(() => {
        this.openMenuPanel();
      })
  }

  @Builder
  ControlMenuPanel() {
    Stack({ alignContent: Alignment.Center }) {
      Row()
        .width('100%')
        .height('100%')
        .backgroundColor('#66000000')
        .onClick(() => {
          this.menuPanelVisible = false;
        })
      Column({ space: 8 }) {
        Row({ space: 8 }) {
          Text('控制面板')
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .fontColor('#FFFFFF')
          Blank()
          this.HudClickButton('×', PRESS_PANEL_CLOSE, 28, 28, 8, 16, () => {
            this.menuPanelVisible = false;
          })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        Scroll() {
          Column({ space: 8 }) {
        Row({ space: 6 }) {
          Text('●')
            .fontSize(10)
            .fontColor(this.statusColor())
          Text(`${this.statusText} · ${this.versionId.length > 0 ? this.versionId : '未知版本'}`)
            .fontSize(12)
            .fontWeight(FontWeight.Medium)
            .fontColor('#FFFFFF')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        Text(`渲染 ${this.surfaceWidth}×${this.surfaceHeight} (${this.resolutionPercent()}%)`)
          .fontSize(12)
          .fontColor('#C9D5E5')

        Row({ space: 8 }) {
          Text('显示/隐藏按键')
            .fontSize(12)
            .fontColor('#C9D5E5')
            .layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.controlsVisible })
            .selectedColor('#60A5FA')
            .onChange((isOn: boolean) => {
              this.setControlsVisible(isOn);
            })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        Row({ space: 8 }) {
          Text('显示帧率悬浮')
            .fontSize(12)
            .fontColor('#C9D5E5')
            .layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.fpsHudVisible })
            .selectedColor('#60A5FA')
            .onChange((isOn: boolean) => {
              this.fpsHudVisible = isOn;
            })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        Row({ space: 8 }) {
          Text('触控模式')
            .fontSize(12)
            .fontColor('#C9D5E5')
            .width(56)
          Row({ space: 6 }) {
            GamePanelToggleButton({
              label: '自动',
              active: this.inputModeOverride === INPUT_MODE_AUTO,
              buttonWidth: 82,
              buttonHeight: 32,
              corner: 9,
              fontSize: 11,
              onSelect: () => {
                this.setInputModeOverride(INPUT_MODE_AUTO);
              }
            })
            GamePanelToggleButton({
              label: '直触指针',
              active: this.inputModeOverride === INPUT_MODE_TOUCH,
              buttonWidth: 82,
              buttonHeight: 32,
              corner: 9,
              fontSize: 11,
              onSelect: () => {
                this.setInputModeOverride(INPUT_MODE_TOUCH);
              }
            })
            GamePanelToggleButton({
              label: '3D 视角',
              active: this.inputModeOverride === INPUT_MODE_VIEW,
              buttonWidth: 82,
              buttonHeight: 32,
              corner: 9,
              fontSize: 11,
              onSelect: () => {
                this.setInputModeOverride(INPUT_MODE_VIEW);
              }
            })
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        Row({ space: 6 }) {
          Text('分辨率')
            .fontSize(12)
            .fontColor('#C9D5E5')
            .width(48)
          Row({ space: 4 }) {
            GamePanelToggleButton({
              label: '50%',
              active: this.isResolutionChoice(0.50),
              buttonWidth: 46,
              buttonHeight: 30,
              corner: 8,
              fontSize: 11,
              onSelect: () => {
                this.applyResolutionScale(0.50);
              }
            })
            GamePanelToggleButton({
              label: '65%',
              active: this.isResolutionChoice(0.65),
              buttonWidth: 46,
              buttonHeight: 30,
              corner: 8,
              fontSize: 11,
              onSelect: () => {
                this.applyResolutionScale(0.65);
              }
            })
            GamePanelToggleButton({
              label: '75%',
              active: this.isResolutionChoice(0.75),
              buttonWidth: 46,
              buttonHeight: 30,
              corner: 8,
              fontSize: 11,
              onSelect: () => {
                this.applyResolutionScale(0.75);
              }
            })
            GamePanelToggleButton({
              label: '85%',
              active: this.isResolutionChoice(0.85),
              buttonWidth: 46,
              buttonHeight: 30,
              corner: 8,
              fontSize: 11,
              onSelect: () => {
                this.applyResolutionScale(0.85);
              }
            })
            GamePanelToggleButton({
              label: '100%',
              active: this.isResolutionChoice(1.0),
              buttonWidth: 46,
              buttonHeight: 30,
              corner: 8,
              fontSize: 11,
              onSelect: () => {
                this.applyResolutionScale(1.0);
              }
            })
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        Row({ space: 6 }) {
          Text('性能目标')
            .fontSize(12)
            .fontColor('#C9D5E5')
            .width(48)
          Row({ space: 4 }) {
            GamePanelToggleButton({
              label: '60 FPS',
              active: gamePerformanceService.targetFps === 60,
              buttonWidth: 84,
              buttonHeight: 30,
              corner: 8,
              fontSize: 11,
              onSelect: () => {
                gamePerformanceService.setTargetFps(60, this.surfaceWidth, this.surfaceHeight);
              }
            })
            GamePanelToggleButton({
              label: '90 FPS',
              active: gamePerformanceService.targetFps === 90,
              buttonWidth: 84,
              buttonHeight: 30,
              corner: 8,
              fontSize: 11,
              onSelect: () => {
                gamePerformanceService.setTargetFps(90, this.surfaceWidth, this.surfaceHeight);
              }
            })
            GamePanelToggleButton({
              label: '120 FPS',
              active: gamePerformanceService.targetFps === 120,
              buttonWidth: 84,
              buttonHeight: 30,
              corner: 8,
              fontSize: 11,
              onSelect: () => {
                gamePerformanceService.setTargetFps(120, this.surfaceWidth, this.surfaceHeight);
              }
            })
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        Row({ space: 6 }) {
          Text('华为超帧')
            .fontSize(12)
            .fontColor('#C9D5E5')
            .width(48)
          Row({ space: 4 }) {
            GamePanelToggleButton({
              label: '关闭',
              active: this.frameGenStatus.requestedMode === 0,
              buttonWidth: 84,
              buttonHeight: 30,
              corner: 8,
              fontSize: 11,
              onSelect: () => {
                this.applyFrameGenMode(0);
              }
            })
            GamePanelToggleButton({
              label: '插帧',
              active: this.frameGenStatus.requestedMode === 1,
              buttonWidth: 84,
              buttonHeight: 30,
              corner: 8,
              fontSize: 11,
              onSelect: () => {
                this.applyFrameGenMode(1);
              }
            })
            GamePanelToggleButton({
              label: '外插',
              active: this.frameGenStatus.requestedMode === 2,
              buttonWidth: 84,
              buttonHeight: 30,
              corner: 8,
              fontSize: 11,
              onSelect: () => {
                this.applyFrameGenMode(2);
              }
            })
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        Text(`鸿蒙调度: ${gamePerformanceService.performanceModeActive ? '已激活' : '未激活'} · 温控 ${gamePerformanceService.tempLevel > 0 ? 'L' + gamePerformanceService.tempLevel : '--'} · GPU ${gamePerformanceService.gpuLoadLevel > 0 ? (gamePerformanceService.gpuLoadLevel * 10) + '%' : '--'}${gamePerformanceService.gpuFreqMHz > 0 ? ' (' + gamePerformanceService.gpuFreqMHz + 'MHz)' : ''}`)
          .fontSize(11)
          .fontColor('#B6C8DD')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')

        Text(this.frameGenStatusText())
          .fontSize(11)
          .fontColor('#B6C8DD')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')

        GamePanelActionButton({
          label: this.logPanelVisible ? '隐藏实时日志' : '查看实时日志',
          buttonWidth: 332,
          buttonHeight: 34,
          corner: 10,
          fontSize: 12,
          onTrigger: () => {
            this.toggleLogFromPanel();
          }
        })

        GamePanelActionButton({
          label: '自定义键位布局',
          buttonWidth: 332,
          buttonHeight: 36,
          corner: 10,
          fontSize: 12,
          accent: true,
          onTrigger: () => {
            this.enterHudLayoutEdit();
          }
        })

        Row({ space: 8 }) {
          GamePanelActionButton({
            label: '返回启动器',
            buttonWidth: 162,
            buttonHeight: 36,
            corner: 10,
            fontSize: 12,
            onTrigger: () => {
              this.closeMenuAndReturn();
            }
          })
          GamePanelActionButton({
            label: this.stoppingInstance ? '正在结束...' : '结束实例',
            buttonWidth: 162,
            buttonHeight: 36,
            corner: 10,
            fontSize: 12,
            danger: true,
            onTrigger: () => {
              if (!this.stoppingInstance) {
                this.closeMenuAndExit();
              }
            }
          })
        }
        .width('100%')
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
        }
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Auto)
        .edgeEffect(EdgeEffect.Spring)
      }
      .width(FCL_MENU_PANEL_WIDTH)
      .constraintSize({ maxHeight: '90%' })
      .padding(14)
      .alignItems(HorizontalAlign.Start)
      .backgroundColor('#E6101722')
      .border({ width: 1, color: '#59FFFFFF' })
      .borderRadius(16)
      .shadow({ radius: 24, color: '#80000000', offsetX: 0, offsetY: 8 })
      .onClick(() => {
      })
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  ViewTouchLayer() {
    Row()
      .width('100%')
      .height('100%')
      .backgroundColor('#01000000')
      .hitTestBehavior(HitTestMode.Block)
      .onTouch((event: TouchEvent) => {
        this.handleViewTouch(event);
      })
  }

  @Builder
  PointerTouchLayer() {
    Row()
      .width('100%')
      .height('100%')
      .backgroundColor('#01000000')
      .hitTestBehavior(HitTestMode.Block)
      .onTouch((event: TouchEvent) => {
        this.handlePointerTouch(event);
      })
  }

  @Builder
  VirtualCursorOverlay() {
    Stack({ alignContent: Alignment.TopStart }) {
      if (this.cursorPressed) {
        Circle()
          .width(24)
          .height(24)
          .fill('#33FFFFFF')
          .stroke('#CCFFFFFF')
          .strokeWidth(1.5)
          .position({ x: -12, y: -12 })
      }
      Polygon({ width: 18, height: 22 })
        .points([[0, 0], [0, 19], [5, 14], [9, 21], [12, 19], [8, 13], [15, 13]])
        .fill('#FFFFFF')
        .stroke('#E6000000')
        .strokeWidth(1.6)
        .strokeLineJoin(LineJoinStyle.Round)
    }
    .width(24)
    .height(24)
    .position({ x: this.cursorScreenX, y: this.cursorScreenY })
    .hitTestBehavior(HitTestMode.None)
  }

  @Builder
  InventorySideBar() {
    Column({ space: FCL_INVENTORY_STRIP_GAP * this.hudScale(HUD_ID_INV_ASSIST) }) {
      GamePanelToggleButton({
        label: '左/右',
        active: this.inventoryClickMode === INVENTORY_CLICK_RIGHT,
        buttonWidth: this.hudItemWidth(HUD_ID_INV_ASSIST),
        buttonHeight: FCL_INVENTORY_STRIP_BUTTON_HEIGHT * this.hudScale(HUD_ID_INV_ASSIST),
        corner: 10 * this.hudScale(HUD_ID_INV_ASSIST),
        fontSize: 11 * this.hudScale(HUD_ID_INV_ASSIST),
        onSelect: () => {
          this.toggleInventoryClickMode();
        }
      })
      GamePanelToggleButton({
        label: 'Shift',
        active: this.inventoryShiftLocked,
        buttonWidth: this.hudItemWidth(HUD_ID_INV_ASSIST),
        buttonHeight: FCL_INVENTORY_STRIP_BUTTON_HEIGHT * this.hudScale(HUD_ID_INV_ASSIST),
        corner: 10 * this.hudScale(HUD_ID_INV_ASSIST),
        fontSize: 11 * this.hudScale(HUD_ID_INV_ASSIST),
        onSelect: () => {
          this.toggleInventoryShiftLock();
        }
      })
      Row({ space: 4 * this.hudScale(HUD_ID_INV_ASSIST) }) {
        this.HudClickButton('Q', PRESS_INV_Q,
          (this.hudItemWidth(HUD_ID_INV_ASSIST) - 4 * this.hudScale(HUD_ID_INV_ASSIST)) / 2,
          FCL_INVENTORY_STRIP_BUTTON_HEIGHT * this.hudScale(HUD_ID_INV_ASSIST),
          10 * this.hudScale(HUD_ID_INV_ASSIST),
          12 * this.hudScale(HUD_ID_INV_ASSIST), () => {
            this.tapKey(GLFW_KEY_Q);
          })
        GamePanelActionButton({
          label: '键盘',
          buttonWidth: (this.hudItemWidth(HUD_ID_INV_ASSIST) -
            4 * this.hudScale(HUD_ID_INV_ASSIST)) / 2,
          buttonHeight: FCL_INVENTORY_STRIP_BUTTON_HEIGHT * this.hudScale(HUD_ID_INV_ASSIST),
          corner: 10 * this.hudScale(HUD_ID_INV_ASSIST),
          fontSize: 10 * this.hudScale(HUD_ID_INV_ASSIST),
          onTrigger: () => {
            this.openChatIme();
          }
        })
      }
      .width(this.hudItemWidth(HUD_ID_INV_ASSIST))
      .alignItems(VerticalAlign.Center)
      GamePanelToggleButton({
        label: '直/板',
        active: this.inventoryPointerMode === INVENTORY_POINTER_TRACKPAD,
        buttonWidth: this.hudItemWidth(HUD_ID_INV_ASSIST),
        buttonHeight: FCL_INVENTORY_STRIP_BUTTON_HEIGHT * this.hudScale(HUD_ID_INV_ASSIST),
        corner: 10 * this.hudScale(HUD_ID_INV_ASSIST),
        fontSize: 11 * this.hudScale(HUD_ID_INV_ASSIST),
        onSelect: () => {
          this.toggleInventoryPointerMode();
        }
      })
    }
    .width(this.hudItemWidth(HUD_ID_INV_ASSIST))
    .height(this.hudItemHeight(HUD_ID_INV_ASSIST))
    .position({ x: this.hudX(HUD_ID_INV_ASSIST), y: this.hudY(HUD_ID_INV_ASSIST) })
  }

  @Builder
  ClassicDPad() {
    Stack({ alignContent: Alignment.Center }) {
      Stack({ alignContent: Alignment.TopStart }) {
        Polygon({ width: 28, height: 22 })
          .points([[14, 0], [0, 22], [28, 22]])
          .fill('#FFFFFF')
          .position({ x: 62, y: 10 })
          .hitTestBehavior(HitTestMode.None)
        Polygon({ width: 28, height: 22 })
          .points([[0, 0], [28, 0], [14, 22]])
          .fill('#FFFFFF')
          .position({ x: 62, y: 120 })
          .hitTestBehavior(HitTestMode.None)
        Polygon({ width: 22, height: 28 })
          .points([[0, 14], [22, 0], [22, 28]])
          .fill('#FFFFFF')
          .position({ x: 12, y: 62 })
          .hitTestBehavior(HitTestMode.None)
        Polygon({ width: 22, height: 28 })
          .points([[0, 0], [22, 14], [0, 28]])
          .fill('#FFFFFF')
          .position({ x: 118, y: 62 })
          .hitTestBehavior(HitTestMode.None)
        Polygon({ width: 26, height: 26 })
          .points([[13, 0], [26, 13], [13, 26], [0, 13]])
          .fill(this.sneakLocked ? '#FF60A5FA' : '#FFFFFF')
          .position({ x: 63, y: 63 })
          .hitTestBehavior(HitTestMode.None)
      }
      .width(FCL_DPAD_SIZE)
      .height(FCL_DPAD_SIZE)
      .scale({ x: this.hudScale(HUD_ID_DPAD), y: this.hudScale(HUD_ID_DPAD) })
      .hitTestBehavior(HitTestMode.None)
    }
    .width(this.hudItemWidth(HUD_ID_DPAD))
    .height(this.hudItemHeight(HUD_ID_DPAD))
    .backgroundColor(this.dpadTouching ? '#4DFFFFFF' : '#14FFFFFF')
    .border({ width: 1.5, color: '#59FFFFFF' })
    .borderRadius(this.hudItemWidth(HUD_ID_DPAD) / 2)
    .position({ x: this.hudX(HUD_ID_DPAD), y: this.hudY(HUD_ID_DPAD) })
    .onTouch((event: TouchEvent) => {
      this.handleMoveStickTouch(event);
    })
  }

  @Builder
  HotbarTouchStrip() {
    Row() {
      ForEach(HOTBAR_KEYS, (keyCode: number, index: number) => {
        Row()
          .width(this.hotbarSlotWidth())
          .height(HOTBAR_SLOT_HEIGHT)
          .backgroundColor('#00000000')
          .border({
            width: 1.2,
            color: this.hotbarFlashIndex === index ? '#CCFFFFFF' : '#00000000'
          })
          .borderRadius(6)
          .hitTestBehavior(HitTestMode.Block)
          .onTouch((event: TouchEvent) => {
            if (event.type === TouchType.Down) {
              this.flashHotbarSlot(index);
              this.tapKey(keyCode);
              event.stopPropagation();
            }
          })
      }, (keyCode: number) => `${keyCode}`)
    }
    .width(this.hotbarWidth())
    .height(HOTBAR_SLOT_HEIGHT)
    .backgroundColor('#00000000')
    .position({ x: this.hotbarX(), y: this.hotbarY() })
  }

  @Builder
  BagButton() {
    Button('...')
      .width(this.hudItemWidth(HUD_ID_BAG))
      .height(this.hudItemHeight(HUD_ID_BAG))
      .fontSize(18 * this.hudScale(HUD_ID_BAG))
      .fontWeight(FontWeight.Bold)
      .fontColor('#FFFFFF')
      .padding(0)
      .backgroundColor(this.isHudLatched(HUD_ID_BAG) ? '#5960A5FA' :
        ((this.hudPressedMask & PRESS_BAG) !== 0 ? '#4DFFFFFF' : '#66101824'))
      .border({
        width: this.isHudLatched(HUD_ID_BAG) ? 1.5 : 1,
        color: this.isHudLatched(HUD_ID_BAG) ? '#FF60A5FA' : '#59FFFFFF'
      })
      .borderRadius(10 * this.hudScale(HUD_ID_BAG))
      .stateEffect(false)
      .position({ x: this.hudX(HUD_ID_BAG), y: this.hudY(HUD_ID_BAG) })
      .hitTestBehavior(HitTestMode.Block)
      .onTouch((event: TouchEvent) => {
        this.setHudPress(PRESS_BAG, event);
        this.handleHudActionTouch(HUD_ID_BAG, event);
      })
  }

  @Builder
  CombatUseButton() {
    Stack({ alignContent: Alignment.Center }) {
      Circle()
        .width(22 * this.hudScale(HUD_ID_ACTION_USE))
        .height(22 * this.hudScale(HUD_ID_ACTION_USE))
        .fill('#00000000')
        .stroke('#FFFFFF')
        .strokeWidth(2.2 * this.hudScale(HUD_ID_ACTION_USE))
        .hitTestBehavior(HitTestMode.None)
    }
    .width(this.hudItemWidth(HUD_ID_ACTION_USE))
    .height(this.hudItemHeight(HUD_ID_ACTION_USE))
    .backgroundColor(this.isHudLatched(HUD_ID_ACTION_USE) ? '#5960A5FA' :
      ((this.hudPressedMask & PRESS_USE) !== 0 ? '#4DFFFFFF' : '#1FFFFFFF'))
    .border({
      width: this.isHudLatched(HUD_ID_ACTION_USE) ? 1.5 : 1,
      color: this.isHudLatched(HUD_ID_ACTION_USE) ? '#FF60A5FA' : '#59FFFFFF'
    })
    .borderRadius(12 * this.hudScale(HUD_ID_ACTION_USE))
    .position({ x: this.hudX(HUD_ID_ACTION_USE), y: this.hudY(HUD_ID_ACTION_USE) })
    .hitTestBehavior(HitTestMode.Block)
    .onTouch((event: TouchEvent) => {
      this.setHudPress(PRESS_USE, event);
      this.handleHudActionTouch(HUD_ID_ACTION_USE, event);
    })
  }

  @Builder
  CombatAttackButton() {
    Stack({ alignContent: Alignment.Center }) {
      Row()
        .width(23 * this.hudScale(HUD_ID_ACTION_ATTACK))
        .height(3 * this.hudScale(HUD_ID_ACTION_ATTACK))
        .backgroundColor('#FFFFFF')
        .borderRadius(1.5 * this.hudScale(HUD_ID_ACTION_ATTACK))
        .rotate({ angle: 45 })
        .hitTestBehavior(HitTestMode.None)
      Row()
        .width(23 * this.hudScale(HUD_ID_ACTION_ATTACK))
        .height(3 * this.hudScale(HUD_ID_ACTION_ATTACK))
        .backgroundColor('#FFFFFF')
        .borderRadius(1.5 * this.hudScale(HUD_ID_ACTION_ATTACK))
        .rotate({ angle: -45 })
        .hitTestBehavior(HitTestMode.None)
    }
    .width(this.hudItemWidth(HUD_ID_ACTION_ATTACK))
    .height(this.hudItemHeight(HUD_ID_ACTION_ATTACK))
    .backgroundColor(this.isHudLatched(HUD_ID_ACTION_ATTACK) ? '#5960A5FA' :
      ((this.hudPressedMask & PRESS_ATTACK) !== 0 ? '#4DFFFFFF' : '#1FFFFFFF'))
    .border({
      width: this.isHudLatched(HUD_ID_ACTION_ATTACK) ? 1.5 : 1,
      color: this.isHudLatched(HUD_ID_ACTION_ATTACK) ? '#FF60A5FA' : '#59FFFFFF'
    })
    .borderRadius(12 * this.hudScale(HUD_ID_ACTION_ATTACK))
    .position({ x: this.hudX(HUD_ID_ACTION_ATTACK), y: this.hudY(HUD_ID_ACTION_ATTACK) })
    .hitTestBehavior(HitTestMode.Block)
    .onTouch((event: TouchEvent) => {
      this.setHudPress(PRESS_ATTACK, event);
      this.handleHudActionTouch(HUD_ID_ACTION_ATTACK, event);
    })
  }

  @Builder
  CombatJumpButton() {
    Stack({ alignContent: Alignment.Center }) {
      Row()
        .width(20 * this.hudScale(HUD_ID_ACTION_JUMP))
        .height(20 * this.hudScale(HUD_ID_ACTION_JUMP))
        .backgroundColor('#FFFFFF')
        .borderRadius(2 * this.hudScale(HUD_ID_ACTION_JUMP))
        .hitTestBehavior(HitTestMode.None)
    }
    .width(this.hudItemWidth(HUD_ID_ACTION_JUMP))
    .height(this.hudItemHeight(HUD_ID_ACTION_JUMP))
    .backgroundColor(this.isHudLatched(HUD_ID_ACTION_JUMP) ? '#5960A5FA' :
      ((this.hudPressedMask & PRESS_JUMP) !== 0 ? '#4DFFFFFF' : '#1FFFFFFF'))
    .border({
      width: this.isHudLatched(HUD_ID_ACTION_JUMP) ? 1.5 : 1,
      color: this.isHudLatched(HUD_ID_ACTION_JUMP) ? '#FF60A5FA' : '#59FFFFFF'
    })
    .borderRadius(12 * this.hudScale(HUD_ID_ACTION_JUMP))
    .position({ x: this.hudX(HUD_ID_ACTION_JUMP), y: this.hudY(HUD_ID_ACTION_JUMP) })
    .hitTestBehavior(HitTestMode.Block)
    .onTouch((event: TouchEvent) => {
      this.setHudPress(PRESS_JUMP, event);
      this.handleHudActionTouch(HUD_ID_ACTION_JUMP, event);
    })
  }

  @Builder
  CombatSneakButton() {
    Stack({ alignContent: Alignment.Center }) {
      Polygon({ width: 26 * this.hudScale(HUD_ID_ACTION_SNEAK), height: 22 * this.hudScale(HUD_ID_ACTION_SNEAK) })
        .points([[0, 0], [26 * this.hudScale(HUD_ID_ACTION_SNEAK), 0],
          [13 * this.hudScale(HUD_ID_ACTION_SNEAK), 22 * this.hudScale(HUD_ID_ACTION_SNEAK)]])
        .fill('#FFFFFF')
        .hitTestBehavior(HitTestMode.None)
    }
    .width(this.hudItemWidth(HUD_ID_ACTION_SNEAK))
    .height(this.hudItemHeight(HUD_ID_ACTION_SNEAK))
    .backgroundColor(this.isHudLatched(HUD_ID_ACTION_SNEAK) ? '#5960A5FA' :
      ((this.hudPressedMask & PRESS_SNEAK_HOLD) !== 0 ? '#4DFFFFFF' : '#1FFFFFFF'))
    .border({
      width: this.isHudLatched(HUD_ID_ACTION_SNEAK) ? 1.5 : 1,
      color: this.isHudLatched(HUD_ID_ACTION_SNEAK) ? '#FF60A5FA' : '#59FFFFFF'
    })
    .borderRadius(12 * this.hudScale(HUD_ID_ACTION_SNEAK))
    .position({ x: this.hudX(HUD_ID_ACTION_SNEAK), y: this.hudY(HUD_ID_ACTION_SNEAK) })
    .hitTestBehavior(HitTestMode.Block)
    .onTouch((event: TouchEvent) => {
      this.setHudPress(PRESS_SNEAK_HOLD, event);
      this.handleHudActionTouch(HUD_ID_ACTION_SNEAK, event);
    })
  }

  @Builder
  HudEditItem(id: string) {
    Stack({ alignContent: Alignment.Center }) {
      Text(this.hudItemLabel(id))
        .fontSize(this.hudItemLabelFontSize(id))
        .fontWeight(FontWeight.Medium)
        .fontColor('#FFFFFF')
        .textAlign(TextAlign.Center)
        .maxLines(3)
    }
    .width(this.hudItemWidth(id))
    .height(this.hudItemHeight(id))
    .backgroundColor(this.editDragId === id || this.selectedHudId === id ? '#5960A5FA' : '#330B1A2A')
    .border({
      width: this.editDragId === id || this.selectedHudId === id ? 2 : 1.5,
      color: this.editDragId === id || this.selectedHudId === id ? '#FF60A5FA' : '#CC60A5FA',
      style: BorderStyle.Dashed
    })
    .borderRadius(12)
    .position({ x: this.hudX(id), y: this.hudY(id) })
    .hitTestBehavior(HitTestMode.None)
  }

  @Builder
  HudLayoutEditLayer() {
    Stack({ alignContent: Alignment.TopStart }) {
      ForEach(this.hudDrawIds(), (id: string) => {
        this.HudEditItem(id)
      }, (id: string) => id)
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#33000000')
    .hitTestBehavior(HitTestMode.Block)
    .onTouch((event: TouchEvent) => {
      this.handleHudLayoutEditTouch(event);
    })
  }

  @Builder
  HudSelectedItemBar() {
    Column({ space: 6 }) {
      Row({ space: 8 }) {
        Text(`已选: ${this.hudItemLabel(this.selectedHudId)}`)
          .fontSize(13)
          .fontWeight(FontWeight.Bold)
          .fontColor('#FFFFFF')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        this.HudUiButton('×', 'propClose', false, 28, 28, 8, 16, () => {
          this.selectedHudId = '';
        })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Row({ space: 6 }) {
        Text('大小')
          .fontSize(11)
          .fontColor('#C9D5E5')
          .width(32)
        Slider({
          value: Math.round(this.hudScale(this.selectedHudId) * 100),
          min: 60,
          max: 160,
          step: 5
        })
          .layoutWeight(1)
          .blockColor('#FFFFFF')
          .trackColor('#33FFFFFF')
          .selectedColor('#60A5FA')
          .onChange((value: number, mode: SliderChangeMode) => {
            this.setHudScale(this.selectedHudId, Math.round(value) / 100);
            if (mode === SliderChangeMode.End || mode === SliderChangeMode.Click) {
              this.saveHudLayout();
            }
          })
        Text(`${Math.round(this.hudScale(this.selectedHudId) * 100)}%`)
          .fontSize(11)
          .fontColor('#FFFFFF')
          .width(42)
          .textAlign(TextAlign.End)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Row({ space: 6 }) {
        if (this.hudCanToggle(this.selectedHudId)) {
          Text('触发')
            .fontSize(11)
            .fontColor('#C9D5E5')
            .width(32)
          this.HudUiButton('按住', 'propHold', !this.hudToggleMode(this.selectedHudId),
            70, 30, 8, 11, () => {
              this.setHudToggleMode(this.selectedHudId, false);
            })
          this.HudUiButton('点击保持', 'propLatch', this.hudToggleMode(this.selectedHudId),
            84, 30, 8, 11, () => {
              this.setHudToggleMode(this.selectedHudId, true);
            })
        } else {
          Text('此组件无需触发方式')
            .fontSize(10)
            .fontColor('#99B6C8DD')
        }
        Blank()
        if (this.findCustomButton(this.selectedHudId) !== undefined) {
          this.HudUiDangerButton('删除', 'propDelete', 58, 30, 8, 11, () => {
            this.deleteCustomButton(this.selectedHudId);
          })
        } else {
          this.HudUiButton(this.hudItemVisible(this.selectedHudId) ? '隐藏' : '显示',
            'propVisible', false, 58, 30, 8, 11, () => {
              this.toggleBuiltinVisibility(this.selectedHudId);
            })
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (this.hudCanToggle(this.selectedHudId)) {
        Row({ space: 6 }) {
          Text('拖视角')
            .fontSize(11)
            .fontColor('#C9D5E5')
            .width(38)
          this.HudUiButton('关闭', 'propDragOff', !this.hudDragCamera(this.selectedHudId),
            64, 28, 8, 11, () => {
              this.setHudDragCamera(this.selectedHudId, false);
            })
          this.HudUiButton('按住拖动视角', 'propDragOn', this.hudDragCamera(this.selectedHudId),
            108, 28, 8, 11, () => {
              this.setHudDragCamera(this.selectedHudId, true);
            })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      }
    }
    .width(FCL_SELECTED_BAR_WIDTH)
    .padding(10)
    .alignItems(HorizontalAlign.Start)
    .backgroundColor('#E60B1725')
    .border({ width: 1, color: '#CC60A5FA' })
    .borderRadius(14)
    .position({
      x: Math.max((this.viewWidth - FCL_SELECTED_BAR_WIDTH) / 2, 0),
      y: Math.max(this.viewHeight - this.bottomInsetValue() - 188, 0)
    })
    .onTouch((event: TouchEvent) => {
      event.stopPropagation();
    })
  }

  @Builder
  HudLayoutEditBar() {
    Row({ space: 8 }) {
      Text('拖动任意按键调整位置')
        .fontSize(12)
        .fontColor('#FFFFFF')
        .maxLines(1)
        .layoutWeight(1)
      this.HudUiButton('+ 添加按键', 'editAdd', false, 92, 32, 10, 12, () => {
        this.openAddPanel();
      })
      this.HudUiButton('重置默认', 'editReset', false, 80, 32, 10, 12, () => {
        this.resetHudLayout();
      })
      this.HudUiButton('保存完成', 'editSave', false, 80, 32, 10, 12, () => {
        this.finishHudLayoutEdit();
      })
    }
    .width(FCL_EDIT_BAR_WIDTH)
    .height(46)
    .padding({ left: 12, right: 8 })
    .alignItems(VerticalAlign.Center)
    .backgroundColor('#E60B1725')
    .border({ width: 1, color: '#CC60A5FA' })
    .borderRadius(14)
    .position({
      x: Math.max((this.viewWidth - FCL_EDIT_BAR_WIDTH) / 2, 0),
      y: this.topSafeY() + FCL_TOP_KEY_HEIGHT + 6
    })
    .onTouch((event: TouchEvent) => {
      event.stopPropagation();
    })
  }

  @Builder
  HudAddButtonPanel() {
    Stack({ alignContent: Alignment.Center }) {
      Row()
        .width('100%')
        .height('100%')
        .backgroundColor('#66000000')
        .onClick(() => {
          this.closeAddPanel();
        })
      Column({ space: 8 }) {
        Row({ space: 8 }) {
          Text('+ 添加 / 管理按键')
            .fontSize(15)
            .fontWeight(FontWeight.Bold)
            .fontColor('#FFFFFF')
          Blank()
          this.HudUiButton('×', 'addClose', false, 28, 28, 8, 16, () => {
            this.closeAddPanel();
          })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        Row({ space: 6 }) {
          Text('内置显示')
            .fontSize(11)
            .fontColor('#C9D5E5')
          Scroll() {
            Row({ space: 6 }) {
              ForEach(HUD_LAYOUT_IDS, (id: string) => {
                this.HudUiButton(this.hudManageLabel(id), 'manage:' + id,
                  this.hudItemVisible(id), 68, 30, 8, 10, () => {
                    this.toggleBuiltinVisibility(id);
                  })
              }, (id: string) => id)
            }
          }
          .scrollable(ScrollDirection.Horizontal)
          .scrollBar(BarState.Off)
          .height(32)
          .layoutWeight(1)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        Text('快捷预设')
          .fontSize(11)
          .fontColor('#C9D5E5')

        Grid() {
          ForEach(HUD_KEY_PRESETS, (preset: HudKeyPreset) => {
            GridItem() {
              this.HudUiButton(preset.caption, 'preset:' + preset.id,
                this.addPresetId === preset.id, 132, 30, 8, 10, () => {
                  this.selectAddPreset(preset);
                })
            }
          }, (preset: HudKeyPreset) => preset.id)
        }
        .columnsTemplate('1fr 1fr 1fr 1fr')
        .columnsGap(6)
        .rowsGap(6)
        .height(132)
        .width('100%')

        Row({ space: 6 }) {
          Text('名称')
            .fontSize(11)
            .fontColor('#C9D5E5')
          TextInput({ placeholder: '按钮短字', text: this.addLabelDraft })
            .width(112)
            .height(32)
            .fontSize(12)
            .fontColor('#FFFFFF')
            .placeholderColor('#99FFFFFF')
            .backgroundColor('#1AFFFFFF')
            .borderRadius(8)
            .maxLength(6)
            .onChange((value: string) => {
              this.addLabelDraft = value;
            })
          Text('大小')
            .fontSize(11)
            .fontColor('#C9D5E5')
          Slider({ value: this.addScalePercent, min: 60, max: 160, step: 5 })
            .layoutWeight(1)
            .blockColor('#FFFFFF')
            .trackColor('#33FFFFFF')
            .selectedColor('#60A5FA')
            .onChange((value: number, mode: SliderChangeMode) => {
              this.addScalePercent = Math.round(value);
            })
          Text(`${this.addScalePercent}%`)
            .fontSize(11)
            .fontColor('#FFFFFF')
            .width(42)
            .textAlign(TextAlign.End)
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)

        Row({ space: 6 }) {
          Text('触发')
            .fontSize(11)
            .fontColor('#C9D5E5')
          this.HudUiButton('按住触发', 'addHold', !this.addToggleMode, 76, 30, 8, 11, () => {
            this.addToggleMode = false;
          })
          this.HudUiButton('点击保持', 'addLatch', this.addToggleMode, 76, 30, 8, 11, () => {
            this.addToggleMode = true;
          })
          this.HudUiButton('拖动视角', 'addDragCam', this.addDragCamera, 76, 30, 8, 11, () => {
            this.addDragCamera = !this.addDragCamera;
          })
          Blank()
          this.HudUiButton('添加到屏幕', 'addSubmit', this.addPresetId.length > 0,
            104, 32, 9, 12, () => {
              this.addCustomButton();
            })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      }
      .width(FCL_ADD_PANEL_WIDTH)
      .padding(14)
      .alignItems(HorizontalAlign.Start)
      .backgroundColor('#E6101722')
      .border({ width: 1, color: '#59FFFFFF' })
      .borderRadius(16)
      .shadow({ radius: 24, color: '#80000000', offsetX: 0, offsetY: 8 })
      .onTouch((event: TouchEvent) => {
        event.stopPropagation();
      })
      .onClick(() => {
      })
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  LogPanel() {
    Column() {
      Row({ space: 6 }) {
        Text('JVM / Minecraft 实时日志')
          .fontSize(12)
          .fontWeight(FontWeight.Bold)
          .fontColor('#EAF0FA')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        Text(`${this.logLines.length}/${MAX_LOG_LINES} 行`)
          .fontSize(10)
          .fontColor('#8F9DB2')
          .maxLines(1)
        Button(this.copyHint.length > 0 ? this.copyHint : '复制')
          .height(24)
          .fontSize(10)
          .fontColor('#EAF0FA')
          .padding({ left: 8, right: 8 })
          .backgroundColor('#26FFFFFF')
          .borderRadius(12)
          .onClick(() => {
            this.copyLogs();
          })
        Button('清空')
          .height(24)
          .fontSize(10)
          .fontColor('#DCE7F5')
          .padding({ left: 8, right: 8 })
          .backgroundColor('#1AFFFFFF')
          .borderRadius(12)
          .onClick(() => {
            this.clearLogs();
          })
        Button('收起')
          .height(24)
          .fontSize(10)
          .fontColor('#DCE7F5')
          .padding({ left: 8, right: 8 })
          .backgroundColor('#1AFFFFFF')
          .borderRadius(12)
          .onClick(() => {
            this.hideLogPanelManually();
          })
      }
      .width('100%')
      .height(34)
      .padding({ left: 10, right: 6 })
      .alignItems(VerticalAlign.Center)

      if (this.isTerminalFailure()) {
        Row({ space: 8 }) {
          Text('异常退出')
            .fontSize(10)
            .fontWeight(FontWeight.Bold)
            .fontColor('#FFFFFF')
            .padding({ left: 7, right: 7, top: 3, bottom: 3 })
            .backgroundColor('#E54545')
            .borderRadius(6)
          Text(`exitCode=${this.exitCode}`)
            .fontSize(11)
            .fontWeight(FontWeight.Bold)
            .fontColor('#FFC2C2')
            .maxLines(1)
          Text(this.lastError.length > 0 ? this.lastError : 'Native Runtime 未提供 lastError')
            .fontSize(11)
            .fontColor('#FFDADA')
            .lineHeight(16)
            .layoutWeight(1)
        }
        .width('100%')
        .padding({ left: 10, right: 10, top: 2, bottom: 6 })
        .alignItems(VerticalAlign.Top)
        .backgroundColor('#33E54545')
      }

      Scroll(this.logScroller) {
        Column({ space: 0 }) {
          if (this.logLines.length === 0) {
            Text('等待 JVM / Minecraft 输出日志...')
              .fontSize(11)
              .fontColor('#7F8C9F')
              .width('100%')
              .padding({ top: 8, bottom: 8 })
          } else {
            ForEach(this.logLines, (line: string, index: number) => {
              Text(line)
                .fontSize(11)
                .fontColor(this.logLineColor(line))
                .fontFamily('monospace')
                .lineHeight(16)
                .width('100%')
                .textAlign(TextAlign.Start)
            }, (line: string, index: number) => `${index}-${line}`)
          }
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .padding({ left: 10, right: 10, top: 4, bottom: 6 })
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Auto)
    }
    .width(this.logPanelWidth())
    .height(this.logPanelHeight())
    .backgroundColor('#E60A1018')
    .borderRadius(12)
    .border({ width: 1, color: this.isTerminalFailure() ? '#FFFF6B6B' : '#4DFFFFFF' })
    .shadow({ radius: 18, color: '#66000000', offsetX: 0, offsetY: 6 })
    .clip(true)
    .position({ x: this.logPanelX(), y: this.logPanelY() })
  }

  @Builder
  RestartPrompt() {
    Column({ space: 12 }) {
      Text('需要重新启动应用')
        .fontSize(21)
        .fontWeight(FontWeight.Bold)
        .fontColor('#FFFFFF')
      Text('当前应用进程已经运行过一次 Minecraft JVM。HotSpot 不能在同一 OS 进程中再次安全初始化渲染线程。')
        .fontSize(13)
        .fontColor('#FFE3B3')
        .lineHeight(20)
        .width('100%')
      Text('请点击下面的按钮重启 HHMCL 并重新启动游戏。')
        .fontSize(13)
        .fontColor('#FFFFFF')
        .lineHeight(20)
        .width('100%')
      Button('重启 HHMCL')
        .height(42)
        .fontSize(14)
        .fontWeight(FontWeight.Bold)
        .fontColor('#FFFFFF')
        .backgroundColor('#D97706')
        .borderRadius(21)
        .onClick(() => {
          this.restartApplication();
        })
    }
    .width('86%')
    .constraintSize({ maxWidth: 460 })
    .padding(20)
    .backgroundColor('#F20A1018')
    .borderRadius(18)
    .border({ width: 1, color: '#FFB547' })
    .alignItems(HorizontalAlign.Start)
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      XComponent({
        id: 'hhmcl_game_surface',
        type: XComponentType.SURFACE,
        libraryname: 'hmcl_runtime'
      })
        .width('100%')
        .height('100%')
        .backgroundColor('#000000')
        .translate({ y: -this.imeLiftOffset() })
        .animation({ duration: 180, curve: Curve.EaseOut })

      if (this.layoutEditMode) {
        this.HudLayoutEditLayer()
        if (this.hudSelectedItemValid()) {
          this.HudSelectedItemBar()
        }
        this.HudLayoutEditBar()
        if (this.addPanelVisible) {
          this.HudAddButtonPanel()
        }
      } else {
        if (!this.isTerminalFailure()) {
          if (this.effectiveViewMode()) {
            this.ViewTouchLayer()
            if (this.controlsVisible && this.viewWidth > 0 && this.viewHeight > 0 &&
              !this.chatImeKeyboardVisible()) {
              if (this.hudItemVisible(HUD_ID_DPAD)) {
                this.ClassicDPad()
              }
              if (this.hudItemVisible(HUD_ID_ACTION_USE)) {
                this.CombatUseButton()
              }
              if (this.hudItemVisible(HUD_ID_ACTION_ATTACK)) {
                this.CombatAttackButton()
              }
              if (this.hudItemVisible(HUD_ID_ACTION_JUMP)) {
                this.CombatJumpButton()
              }
              if (this.hudItemVisible(HUD_ID_ACTION_SNEAK)) {
                this.CombatSneakButton()
              }
              this.HotbarTouchStrip()
              if (this.hudItemVisible(HUD_ID_BAG)) {
                this.BagButton()
              }
            }
          } else {
            this.PointerTouchLayer()
            if (this.controlsVisible && this.viewWidth > 0 && this.viewHeight > 0 &&
              this.hudItemVisible(HUD_ID_INV_ASSIST) && !this.chatImeKeyboardVisible()) {
              this.InventorySideBar()
            }
            if (this.viewWidth > 0 && this.viewHeight > 0 &&
              this.cursorScreenX >= 0 && this.cursorScreenY >= 0) {
              this.VirtualCursorOverlay()
            }
          }
          if (this.controlsVisible) {
            this.CustomHudButtons()
          }
        }

        if (this.controlsVisible) {
          if (this.hudItemVisible(HUD_ID_ESC)) {
            this.EscKey()
          }
          if (this.effectiveViewMode()) {
            if (this.hudItemVisible(HUD_ID_F3)) {
              this.F3Key()
            }
            if (this.hudItemVisible(HUD_ID_F5)) {
              this.F5Key()
            }
            if (this.hudItemVisible(HUD_ID_CHAT)) {
              this.ChatKey()
            }
            if (this.hudItemVisible(HUD_ID_TAB)) {
              this.TabKey()
            }
            if (this.hudItemVisible(HUD_ID_MODE)) {
              this.ModeKey()
            }
            if (this.hudItemVisible(HUD_ID_DROP)) {
              this.DropKey()
            }
          }
        }

        if (this.fpsHudVisible && !this.layoutEditMode && this.viewWidth > 0) {
          this.FpsHud()
        }

        if (this.logPanelVisible && this.viewWidth > 0) {
          this.LogPanel()
        }

        if (this.hudItemVisible(HUD_ID_MENU_BALL)) {
          this.MenuBall()
        } else {
          this.HiddenMenuHotspot()
        }

        if (this.menuPanelVisible) {
          this.ControlMenuPanel()
        }

        if (this.chatImeActive) {
          TextInput({ text: this.chatImeText, controller: this.chatImeController })
            .id('hhmcl_chat_ime_input')
            .width(1)
            .height(1)
            .opacity(0.01)
            .defaultFocus(true)
            .enterKeyType(EnterKeyType.Send)
            .enablePreviewText(true)
            .position({ x: 0, y: 0 })
            .onChange((value: string, previewText?: PreviewText) => {
              this.handleChatImeChange(value, previewText);
            })
            .onSubmit(() => {
              this.submitChatIme();
            })
          Button('收起键盘')
            .height(32)
            .fontSize(11)
            .fontColor('#FFFFFF')
            .padding({ left: 12, right: 12 })
            .backgroundColor('#B30F172A')
            .border({ width: 1, color: '#66FFFFFF' })
            .borderRadius(16)
            .stateEffect(false)
            .position({
              x: Math.max(this.viewWidth - 94, 0),
              y: Math.max(8, this.viewHeight - this.imeLiftOffset() - 42)
            })
            .onClick(() => {
              this.closeChatIme();
            })
        }
      }

      if (this.needsAppRestart()) {
        Column() {
          this.RestartPrompt()
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .backgroundColor('#99000000')
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#000000')
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM, SafeAreaEdge.START, SafeAreaEdge.END])
    .onAreaChange((_oldArea: Area, newArea: Area) => {
      this.updateViewSize(newArea);
    })
  }
}
