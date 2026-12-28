import { fileIo as fs } from '@kit.CoreFileKit';

export interface HudBuiltinState {
  id: string;
  xRatio: number;
  yRatio: number;
  scale: number;
  toggleMode: boolean;
  dragCamera: boolean;
  visible: boolean;
}

export interface HudCustomButton {
  id: string;
  label: string;
  kind: string;
  code: number;
  wheelDelta: number;
  xRatio: number;
  yRatio: number;
  scale: number;
  toggleMode: boolean;
  dragCamera: boolean;
}

export interface HudLayoutLoadResult {
  builtins: HudBuiltinState[];
  customButtons: HudCustomButton[];
  fromV1: boolean;
}

interface HudLayoutFileV2 {
  version: number;
  builtins: HudBuiltinState[];
  customButtons: HudCustomButton[];
}

interface HudLayoutPointV1 {
  id: string;
  xRatio: number;
  yRatio: number;
}

interface HudLayoutFileV1 {
  version: number;
  points: HudLayoutPointV1[];
}

/**
 * Persists the v2 FCL HUD editor state. Built-ins keep position, scale,
 * trigger mode and visibility; custom buttons additionally carry their key /
 * mouse / wheel binding. v1 position-only files are migrated on first load.
 */
export class HudLayoutStore {
  private static readonly V2_FILE_NAME: string = 'hhmcl_hud_layout_v2.json';
  private static readonly V1_FILE_NAME: string = 'hhmcl_hud_layout_v1.json';
  private static readonly V2_VERSION: number = 2;
  private static readonly V1_VERSION: number = 1;

  private static pathFor(filesDir: string, fileName: string): string {
    return `${filesDir}/${fileName}`;
  }

  private static roundScale(value: number): number {
    const clamped: number = Math.min(1.6, Math.max(0.6, value));
    return Math.round(clamped * 20) / 20;
  }

  private static defaultDragCameraForBuiltin(id: string): boolean {
    return id === 'actionJump' || id === 'actionSneak' ||
      id === 'actionAttack' || id === 'actionUse';
  }

  private static sanitizeBuiltin(raw: HudBuiltinState): HudBuiltinState | undefined {
    if (typeof raw.id !== 'string' || raw.id.length === 0 ||
      typeof raw.xRatio !== 'number' || typeof raw.yRatio !== 'number') {
      return undefined;
    }
    if (!(raw.xRatio >= 0 && raw.xRatio <= 1) || !(raw.yRatio >= 0 && raw.yRatio <= 1)) {
      return undefined;
    }
    const scale: number = typeof raw.scale === 'number' ? HudLayoutStore.roundScale(raw.scale) : 1.0;
    const dragCamera: boolean = typeof raw.dragCamera === 'boolean'
      ? raw.dragCamera
      : HudLayoutStore.defaultDragCameraForBuiltin(raw.id);
    return {
      id: raw.id,
      xRatio: raw.xRatio,
      yRatio: raw.yRatio,
      scale: scale,
      toggleMode: raw.toggleMode === true,
      dragCamera: dragCamera,
      visible: raw.visible !== false
    };
  }

  private static sanitizeCustom(raw: HudCustomButton): HudCustomButton | undefined {
    if (typeof raw.id !== 'string' || raw.id.length === 0 ||
      typeof raw.label !== 'string' || raw.label.trim().length === 0) {
      return undefined;
    }
    if (raw.kind !== 'key' && raw.kind !== 'mouse' && raw.kind !== 'wheel') {
      return undefined;
    }
    if (typeof raw.code !== 'number' || typeof raw.wheelDelta !== 'number' ||
      typeof raw.xRatio !== 'number' || typeof raw.yRatio !== 'number') {
      return undefined;
    }
    if (!(raw.xRatio >= 0 && raw.xRatio <= 1) || !(raw.yRatio >= 0 && raw.yRatio <= 1)) {
      return undefined;
    }
    const scale: number = typeof raw.scale === 'number' ? HudLayoutStore.roundScale(raw.scale) : 1.0;
    let wheelDelta: number = 0;
    if (raw.kind === 'wheel') {
      wheelDelta = raw.wheelDelta < 0 ? -1 : 1;
    }
    return {
      id: raw.id,
      label: raw.label.trim(),
      kind: raw.kind,
      code: Math.floor(raw.code),
      wheelDelta: wheelDelta,
      xRatio: raw.xRatio,
      yRatio: raw.yRatio,
      scale: scale,
      toggleMode: raw.toggleMode === true,
      dragCamera: raw.dragCamera === true
    };
  }

  private static containsBuiltin(list: HudBuiltinState[], id: string): boolean {
    for (const item of list) {
      if (item.id === id) {
        return true;
      }
    }
    return false;
  }

  private static containsCustom(list: HudCustomButton[], id: string): boolean {
    for (const item of list) {
      if (item.id === id) {
        return true;
      }
    }
    return false;
  }

  private static appendV1Builtin(list: HudBuiltinState[], id: string, xRatio: number,
    yRatio: number): void {
    if (HudLayoutStore.containsBuiltin(list, id)) {
      return;
    }
    list.push({
      id: id,
      xRatio: Math.min(1, Math.max(0, xRatio)),
      yRatio: Math.min(1, Math.max(0, yRatio)),
      scale: 1.0,
      toggleMode: false,
      dragCamera: HudLayoutStore.defaultDragCameraForBuiltin(id),
      visible: true
    });
  }

  private static tryLoadV2(filesDir: string): HudLayoutLoadResult | undefined {
    const path: string = HudLayoutStore.pathFor(filesDir, HudLayoutStore.V2_FILE_NAME);
    try {
      if (!fs.accessSync(path)) {
        return undefined;
      }
      const parsed: HudLayoutFileV2 =
        JSON.parse(fs.readTextSync(path)) as HudLayoutFileV2;
      if (parsed.version !== HudLayoutStore.V2_VERSION ||
        !Array.isArray(parsed.builtins) || !Array.isArray(parsed.customButtons)) {
        return undefined;
      }
      const builtins: HudBuiltinState[] = [];
      for (const raw of parsed.builtins) {
        const item: HudBuiltinState | undefined = HudLayoutStore.sanitizeBuiltin(raw);
        if (item === undefined || HudLayoutStore.containsBuiltin(builtins, item.id)) {
          continue;
        }
        builtins.push(item);
      }
      const customButtons: HudCustomButton[] = [];
      for (const raw of parsed.customButtons) {
        const item: HudCustomButton | undefined = HudLayoutStore.sanitizeCustom(raw);
        if (item === undefined || HudLayoutStore.containsCustom(customButtons, item.id)) {
          continue;
        }
        customButtons.push(item);
      }
      return { builtins: builtins, customButtons: customButtons, fromV1: false };
    } catch (error) {
      return undefined;
    }
  }

  private static tryLoadV1(filesDir: string, v1LeftStepRatio: number,
    v1RightStepRatio: number): HudLayoutLoadResult | undefined {
    const path: string = HudLayoutStore.pathFor(filesDir, HudLayoutStore.V1_FILE_NAME);
    try {
      if (!fs.accessSync(path)) {
        return undefined;
      }
      const parsed: HudLayoutFileV1 =
        JSON.parse(fs.readTextSync(path)) as HudLayoutFileV1;
      if (parsed.version !== HudLayoutStore.V1_VERSION || !Array.isArray(parsed.points)) {
        return undefined;
      }
      const builtins: HudBuiltinState[] = [];
      for (const point of parsed.points) {
        if (typeof point.id !== 'string' ||
          typeof point.xRatio !== 'number' || typeof point.yRatio !== 'number') {
          continue;
        }
        if (!(point.xRatio >= 0 && point.xRatio <= 1) ||
          !(point.yRatio >= 0 && point.yRatio <= 1)) {
          continue;
        }
        if (point.id === 'topLeftGroup') {
          HudLayoutStore.appendV1Builtin(builtins, 'escBtn', point.xRatio, point.yRatio);
          HudLayoutStore.appendV1Builtin(builtins, 'f3Btn',
            point.xRatio + v1LeftStepRatio, point.yRatio);
          HudLayoutStore.appendV1Builtin(builtins, 'f5Btn',
            point.xRatio + v1LeftStepRatio * 2, point.yRatio);
        } else if (point.id === 'topRightGroup') {
          HudLayoutStore.appendV1Builtin(builtins, 'tabBtn', point.xRatio, point.yRatio);
          HudLayoutStore.appendV1Builtin(builtins, 'modeBtn',
            point.xRatio + v1RightStepRatio, point.yRatio);
        } else if (point.id === 'dpad' || point.id === 'actionUse' ||
          point.id === 'actionAttack' || point.id === 'actionJump' ||
          point.id === 'actionSneak' || point.id === 'chatBtn' ||
          point.id === 'dropBtn' || point.id === 'bagBtn' ||
          point.id === 'menuBall' || point.id === 'invAssistBar') {
          HudLayoutStore.appendV1Builtin(builtins, point.id, point.xRatio, point.yRatio);
        }
      }
      return { builtins: builtins, customButtons: [], fromV1: true };
    } catch (error) {
      return undefined;
    }
  }

  public static load(filesDir: string, v1LeftStepRatio: number,
    v1RightStepRatio: number): HudLayoutLoadResult {
    if (filesDir.length === 0) {
      return { builtins: [], customButtons: [], fromV1: false };
    }
    const v2: HudLayoutLoadResult | undefined = HudLayoutStore.tryLoadV2(filesDir);
    if (v2 !== undefined) {
      return v2;
    }
    const v1: HudLayoutLoadResult | undefined =
      HudLayoutStore.tryLoadV1(filesDir, v1LeftStepRatio, v1RightStepRatio);
    if (v1 !== undefined) {
      return v1;
    }
    return { builtins: [], customButtons: [], fromV1: false };
  }

  public static save(filesDir: string, builtins: HudBuiltinState[],
    customButtons: HudCustomButton[]): boolean {
    if (filesDir.length === 0) {
      return false;
    }
    const path: string = HudLayoutStore.pathFor(filesDir, HudLayoutStore.V2_FILE_NAME);
    const payload: HudLayoutFileV2 = {
      version: HudLayoutStore.V2_VERSION,
      builtins: builtins,
      customButtons: customButtons
    };
    try {
      const text: string = JSON.stringify(payload);
      const file: fs.File = fs.openSync(
        path,
        fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC
      );
      try {
        fs.writeSync(file.fd, text);
        fs.fsyncSync(file.fd);
      } finally {
        fs.closeSync(file);
      }
      return true;
    } catch (error) {
      return false;
    }
  }
}
