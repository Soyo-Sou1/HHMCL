export interface HudKeyPreset {
  id: string;
  name: string;
  caption: string;
  kind: string;
  code: number;
  wheelDelta: number;
}

/**
 * Quick presets for the FCL-style custom key dialog. Codes match the GLFW
 * values already accepted by xcomponent_bridge.cpp's MapGlfwKeyToSdl:
 * A-Z = 65..90, 1..9 = 49..57, Space 32, Esc 256, Tab 258, F1..F5 = 290..294,
 * LeftShift 340, LeftControl 341, LeftAlt 342, mouse 0/1/2.
 */
export const HUD_KEY_PRESETS: HudKeyPreset[] = [
  { id: 'ctrl', name: 'Ctrl', caption: 'Ctrl (疾跑)', kind: 'key', code: 341, wheelDelta: 0 },
  { id: 'shift', name: 'Shift', caption: 'Shift (潜行)', kind: 'key', code: 340, wheelDelta: 0 },
  { id: 'space', name: 'Space', caption: 'Space (跳跃)', kind: 'key', code: 32, wheelDelta: 0 },
  { id: 'w', name: 'W', caption: 'W', kind: 'key', code: 87, wheelDelta: 0 },
  { id: 'a', name: 'A', caption: 'A', kind: 'key', code: 65, wheelDelta: 0 },
  { id: 's', name: 'S', caption: 'S', kind: 'key', code: 83, wheelDelta: 0 },
  { id: 'd', name: 'D', caption: 'D', kind: 'key', code: 68, wheelDelta: 0 },
  { id: 'e', name: 'E', caption: 'E (背包)', kind: 'key', code: 69, wheelDelta: 0 },
  { id: 'q', name: 'Q', caption: 'Q (丢弃)', kind: 'key', code: 81, wheelDelta: 0 },
  { id: 'f', name: 'F', caption: 'F (副手交换)', kind: 'key', code: 70, wheelDelta: 0 },
  { id: 't', name: 'T', caption: 'T (聊天)', kind: 'key', code: 84, wheelDelta: 0 },
  { id: 'tab', name: 'Tab', caption: 'Tab', kind: 'key', code: 258, wheelDelta: 0 },
  { id: 'esc', name: 'Esc', caption: 'Esc', kind: 'key', code: 256, wheelDelta: 0 },
  { id: 'f1', name: 'F1', caption: 'F1 (隐藏HUD)', kind: 'key', code: 290, wheelDelta: 0 },
  { id: 'f2', name: 'F2', caption: 'F2 (截图)', kind: 'key', code: 291, wheelDelta: 0 },
  { id: 'f3', name: 'F3', caption: 'F3', kind: 'key', code: 292, wheelDelta: 0 },
  { id: 'f5', name: 'F5', caption: 'F5', kind: 'key', code: 294, wheelDelta: 0 },
  { id: '1', name: '1', caption: '1', kind: 'key', code: 49, wheelDelta: 0 },
  { id: '2', name: '2', caption: '2', kind: 'key', code: 50, wheelDelta: 0 },
  { id: '3', name: '3', caption: '3', kind: 'key', code: 51, wheelDelta: 0 },
  { id: '4', name: '4', caption: '4', kind: 'key', code: 52, wheelDelta: 0 },
  { id: '5', name: '5', caption: '5', kind: 'key', code: 53, wheelDelta: 0 },
  { id: '6', name: '6', caption: '6', kind: 'key', code: 54, wheelDelta: 0 },
  { id: '7', name: '7', caption: '7', kind: 'key', code: 55, wheelDelta: 0 },
  { id: '8', name: '8', caption: '8', kind: 'key', code: 56, wheelDelta: 0 },
  { id: '9', name: '9', caption: '9', kind: 'key', code: 57, wheelDelta: 0 },
  { id: 'c', name: 'C', caption: 'C', kind: 'key', code: 67, wheelDelta: 0 },
  { id: 'r', name: 'R', caption: 'R', kind: 'key', code: 82, wheelDelta: 0 },
  { id: 'g', name: 'G', caption: 'G', kind: 'key', code: 71, wheelDelta: 0 },
  { id: 'v', name: 'V', caption: 'V', kind: 'key', code: 86, wheelDelta: 0 },
  { id: 'b', name: 'B', caption: 'B', kind: 'key', code: 66, wheelDelta: 0 },
  { id: 'm', name: 'M', caption: 'M', kind: 'key', code: 77, wheelDelta: 0 },
  { id: 'k', name: 'K', caption: 'K', kind: 'key', code: 75, wheelDelta: 0 },
  { id: 'l', name: 'L', caption: 'L', kind: 'key', code: 76, wheelDelta: 0 },
  { id: 'x', name: 'X', caption: 'X', kind: 'key', code: 88, wheelDelta: 0 },
  { id: 'z', name: 'Z', caption: 'Z', kind: 'key', code: 90, wheelDelta: 0 },
  { id: 'mouseLeft', name: '左键', caption: '鼠标左键', kind: 'mouse', code: 0, wheelDelta: 0 },
  { id: 'mouseRight', name: '右键', caption: '鼠标右键', kind: 'mouse', code: 1, wheelDelta: 0 },
  {
    id: 'mouseMiddle', name: '中键', caption: '鼠标中键 (选取方块)', kind: 'mouse',
    code: 2, wheelDelta: 0
  },
  { id: 'wheelUp', name: '滚轮上', caption: '滚轮上', kind: 'wheel', code: 0, wheelDelta: 1 },
  { id: 'wheelDown', name: '滚轮下', caption: '滚轮下', kind: 'wheel', code: 0, wheelDelta: -1 }
];
