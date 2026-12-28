import { image } from '@kit.ImageKit';
import { AccountProfile, AccountType } from 'hmcl_core';

const STEVE_FACE_COLORS: string[][] = [
  ['#2F200D', '#2B1E0D', '#2F1F0F', '#281C0B', '#241808', '#261A0A', '#2B1E0D', '#2A1D0D'],
  ['#2B1E0D', '#2B1E0D', '#2B1E0D', '#332411', '#422A12', '#3F2A15', '#2C1E0E', '#281C0B'],
  ['#2B1E0D', '#B6896C', '#BD8E72', '#C69680', '#BD8B72', '#BD8E74', '#AC765A', '#342512'],
  ['#AA7D66', '#B4846D', '#AA7D66', '#AD806D', '#9C725C', '#BB8972', '#9C694C', '#9C694C'],
  ['#B4846D', '#FFFFFF', '#523D89', '#B57B67', '#BB8972', '#523D89', '#FFFFFF', '#AA7D66'],
  ['#9C6346', '#B37B62', '#B78272', '#6A4030', '#6A4030', '#BE886C', '#A26A47', '#805334'],
  ['#905E43', '#965F40', '#774235', '#774235', '#774235', '#774235', '#8F5E3E', '#815339'],
  ['#6F452C', '#6D432A', '#815339', '#815339', '#7A4E33', '#83553B', '#83553B', '#7A4E33']
];

/**
 * Pixel-crisp Minecraft avatar.
 *
 * Online accounts with a cached skin draw the 8x8 face layer and the 8x8 hat
 * layer from the 64x64 skin texture. Offline accounts, missing cache files and
 * decode failures draw a classic 8x8 Steve face directly on the Canvas.
 */
@ComponentV2
export struct MinecraftAvatar {
  @Param account: AccountProfile | undefined = undefined;
  @Param avatarSize: number = 46;
  @Param skinPath: string = '';
  @Param cornerRadius: number = 0;

  private settings: RenderingContextSettings = new RenderingContextSettings(false);
  private context: CanvasRenderingContext2D = new CanvasRenderingContext2D(this.settings);
  private ready: boolean = false;
  private faceRgba: Uint8Array | undefined = undefined;
  private faceGrid: number = 0;
  private loadToken: number = 0;

  @Monitor('skinPath')
  onSkinPathChanged(): void {
    this.refreshSkin();
  }

  @Monitor('account')
  onAccountChanged(): void {
    this.refreshSkin();
  }

  @Monitor('avatarSize')
  onSizeChanged(): void {
    this.refreshSkin();
  }

  private refreshSkin(): void {
    if (!this.ready) {
      return;
    }
    this.loadToken += 1;
    const token: number = this.loadToken;
    const account: AccountProfile | undefined = this.account;
    const path: string = this.skinPath;
    this.context.imageSmoothingEnabled = false;
    if (account === undefined || account.type === AccountType.OFFLINE || path.length === 0) {
      this.faceRgba = undefined;
      this.faceGrid = 0;
      this.drawFallback();
      return;
    }
    this.loadSkin(path, token);
  }

  private async loadSkin(path: string, token: number): Promise<void> {
    let source: image.ImageSource | undefined = undefined;
    let map: image.PixelMap | undefined = undefined;
    try {
      source = image.createImageSource(path);
      const options: image.DecodingOptions = {
        desiredPixelFormat: image.PixelMapFormat.RGBA_8888,
        editable: false
      };
      map = await source.createPixelMap(options);
      if (token !== this.loadToken) {
        return;
      }
      const info: image.ImageInfo = await map.getImageInfo();
      const imgW: number = info.size.width;
      const imgH: number = info.size.height;
      if (imgW < 8 || imgH < 8) {
        this.faceRgba = undefined;
        this.faceGrid = 0;
        this.drawFallback();
        return;
      }
      const byteCount: number = map.getPixelBytesNumber();
      if (byteCount <= 0) {
        this.faceRgba = undefined;
        this.faceGrid = 0;
        this.drawFallback();
        return;
      }
      const buffer: ArrayBuffer = new ArrayBuffer(byteCount);
      await map.readPixelsToBuffer(buffer);
      if (token !== this.loadToken) {
        return;
      }
      const pixels: Uint8Array = new Uint8Array(buffer);
      const stride: number = info.stride > 0 ? info.stride : imgW * 4;
      const swapRB: boolean = info.pixelFormat === image.PixelMapFormat.BGRA_8888;
      const unit: number = Math.floor(imgW / 8);
      if (unit < 1 || unit * 2 > imgH) {
        this.faceRgba = undefined;
        this.faceGrid = 0;
        this.drawFallback();
        return;
      }
      const grid: number = Math.min(unit, 32);
      const composited: Uint8Array = new Uint8Array(grid * grid * 4);

      // 1. Sample base face layer at (unit, unit) of size unit x unit.
      for (let row: number = 0; row < grid; row++) {
        const sy: number = unit + Math.floor((row * unit) / grid);
        for (let col: number = 0; col < grid; col++) {
          const sx: number = unit + Math.floor((col * unit) / grid);
          const srcIdx: number = sy * stride + sx * 4;
          const dstIdx: number = (row * grid + col) * 4;
          if (srcIdx + 3 >= pixels.length) {
            composited[dstIdx] = 0x28;
            composited[dstIdx + 1] = 0x34;
            composited[dstIdx + 2] = 0x46;
            composited[dstIdx + 3] = 255;
            continue;
          }
          const c0: number = pixels[srcIdx];
          const c1: number = pixels[srcIdx + 1];
          const c2: number = pixels[srcIdx + 2];
          const a: number = pixels[srcIdx + 3];
          const r: number = swapRB ? c2 : c0;
          const b: number = swapRB ? c0 : c2;
          if (a === 0) {
            composited[dstIdx] = 0x28;
            composited[dstIdx + 1] = 0x34;
            composited[dstIdx + 2] = 0x46;
            composited[dstIdx + 3] = 255;
          } else if (a < 255) {
            const alpha: number = a / 255;
            const inv: number = 1 - alpha;
            composited[dstIdx] = Math.round(r * alpha + 0x28 * inv);
            composited[dstIdx + 1] = Math.round(c1 * alpha + 0x34 * inv);
            composited[dstIdx + 2] = Math.round(b * alpha + 0x46 * inv);
            composited[dstIdx + 3] = 255;
          } else {
            composited[dstIdx] = r;
            composited[dstIdx + 1] = c1;
            composited[dstIdx + 2] = b;
            composited[dstIdx + 3] = 255;
          }
        }
      }

      // 2. Alpha-composite hat/overlay layer at (unit * 5, unit) unless it is a solid unused fill.
      if (unit * 6 <= imgW && unit * 2 <= imgH) {
        let hatAllOpaqueSame: boolean = true;
        let hasHatPixel: boolean = false;
        let firstR: number = 0;
        let firstG: number = 0;
        let firstB: number = 0;
        for (let row: number = 0; row < grid; row++) {
          const sy: number = unit + Math.floor((row * unit) / grid);
          for (let col: number = 0; col < grid; col++) {
            const sx: number = unit * 5 + Math.floor((col * unit) / grid);
            const srcIdx: number = sy * stride + sx * 4;
            if (srcIdx + 3 >= pixels.length) {
              hatAllOpaqueSame = false;
              continue;
            }
            const a: number = pixels[srcIdx + 3];
            if (a !== 255) {
              hatAllOpaqueSame = false;
              break;
            }
            const r: number = swapRB ? pixels[srcIdx + 2] : pixels[srcIdx];
            const g: number = pixels[srcIdx + 1];
            const b: number = swapRB ? pixels[srcIdx] : pixels[srcIdx + 2];
            if (!hasHatPixel) {
              hasHatPixel = true;
              firstR = r;
              firstG = g;
              firstB = b;
            } else if (r !== firstR || g !== firstG || b !== firstB) {
              hatAllOpaqueSame = false;
              break;
            }
          }
          if (!hatAllOpaqueSame) {
            break;
          }
        }

        if (!hatAllOpaqueSame) {
          for (let row: number = 0; row < grid; row++) {
            const sy: number = unit + Math.floor((row * unit) / grid);
            for (let col: number = 0; col < grid; col++) {
              const sx: number = unit * 5 + Math.floor((col * unit) / grid);
              const srcIdx: number = sy * stride + sx * 4;
              if (srcIdx + 3 >= pixels.length) {
                continue;
              }
              const ha: number = pixels[srcIdx + 3];
              if (ha === 0) {
                continue;
              }
              const hr: number = swapRB ? pixels[srcIdx + 2] : pixels[srcIdx];
              const hg: number = pixels[srcIdx + 1];
              const hb: number = swapRB ? pixels[srcIdx] : pixels[srcIdx + 2];
              const dstIdx: number = (row * grid + col) * 4;
              if (ha >= 255) {
                composited[dstIdx] = hr;
                composited[dstIdx + 1] = hg;
                composited[dstIdx + 2] = hb;
                composited[dstIdx + 3] = 255;
              } else {
                const alpha: number = ha / 255;
                const inv: number = 1 - alpha;
                composited[dstIdx] = Math.round(hr * alpha + composited[dstIdx] * inv);
                composited[dstIdx + 1] = Math.round(hg * alpha + composited[dstIdx + 1] * inv);
                composited[dstIdx + 2] = Math.round(hb * alpha + composited[dstIdx + 2] * inv);
                composited[dstIdx + 3] = 255;
              }
            }
          }
        }
      }

      this.faceRgba = composited;
      this.faceGrid = grid;
      this.drawLoadedSkin();
    } catch (error) {
      if (token === this.loadToken) {
        this.faceRgba = undefined;
        this.faceGrid = 0;
        this.drawFallback();
      }
    } finally {
      if (map !== undefined) {
        try {
          await map.release();
        } catch (error) {
          // Releasing the pixel map is best effort.
        }
      }
      if (source !== undefined) {
        try {
          await source.release();
        } catch (error) {
          // Releasing the decoder is best effort.
        }
      }
    }
  }

  private drawLoadedSkin(): void {
    const rgba: Uint8Array | undefined = this.faceRgba;
    const grid: number = this.faceGrid;
    if (rgba === undefined || grid <= 0) {
      this.drawFallback();
      return;
    }
    const ctx: CanvasRenderingContext2D = this.context;
    const width: number = this.avatarSize;
    ctx.imageSmoothingEnabled = false;
    ctx.clearRect(0, 0, width, width);
    ctx.fillStyle = '#283446';
    ctx.fillRect(0, 0, width, width);
    const cell: number = width / grid;
    for (let row: number = 0; row < grid; row++) {
      const y0: number = Math.floor(row * cell);
      const y1: number = Math.ceil((row + 1) * cell);
      const h: number = Math.max(1, y1 - y0);
      for (let col: number = 0; col < grid; col++) {
        const idx: number = (row * grid + col) * 4;
        const r: number = rgba[idx];
        const g: number = rgba[idx + 1];
        const b: number = rgba[idx + 2];
        const x0: number = Math.floor(col * cell);
        const x1: number = Math.ceil((col + 1) * cell);
        ctx.fillStyle = `rgb(${r},${g},${b})`;
        ctx.fillRect(x0, y0, Math.max(1, x1 - x0), h);
      }
    }
  }

  private drawFallback(): void {
    const ctx: CanvasRenderingContext2D = this.context;
    const width: number = this.avatarSize;
    ctx.imageSmoothingEnabled = false;
    ctx.clearRect(0, 0, width, width);
    ctx.fillStyle = '#B4846D';
    ctx.fillRect(0, 0, width, width);
    const cell: number = width / 8;
    for (let row: number = 0; row < 8; row++) {
      for (let col: number = 0; col < 8; col++) {
        const x0: number = Math.floor(col * cell);
        const x1: number = Math.ceil((col + 1) * cell);
        const y0: number = Math.floor(row * cell);
        const y1: number = Math.ceil((row + 1) * cell);
        ctx.fillStyle = STEVE_FACE_COLORS[row][col];
        ctx.fillRect(x0, y0, Math.max(1, x1 - x0), Math.max(1, y1 - y0));
      }
    }
  }

  build() {
    Canvas(this.context)
      .width(this.avatarSize)
      .height(this.avatarSize)
      .backgroundColor('#B4846D')
      .borderRadius(this.cornerRadius)
      .onReady(() => {
        this.ready = true;
        this.refreshSkin();
      })
  }
}
