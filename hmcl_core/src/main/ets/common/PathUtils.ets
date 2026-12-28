/**
 * POSIX path helpers for the HarmonyOS sandbox.
 *
 * All paths use '/' as separator. No Windows drive letters or backslashes are
 * produced by this module. The `resolveWithin*` helpers provide defence in
 * depth against path traversal when handling archive entries or user input.
 */
export class PathUtils {
  private constructor() {
  }

  public static isAbsolute(path: string): boolean {
    return path.length > 0 && path.charAt(0) === '/';
  }

  /**
   * Normalise a POSIX path: collapse repeated separators, resolve '.' and '..'.
   * For absolute paths '..' never escapes above '/'; for relative paths leading
   * '..' segments are preserved.
   */
  public static normalize(path: string): string {
    if (path.length === 0) {
      return '.';
    }
    const absolute: boolean = PathUtils.isAbsolute(path);
    const segments: string[] = path.split('/');
    const stack: string[] = [];
    for (const segment of segments) {
      if (segment.length === 0 || segment === '.') {
        continue;
      }
      if (segment === '..') {
        if (stack.length > 0 && stack[stack.length - 1] !== '..') {
          stack.pop();
        } else if (!absolute) {
          stack.push('..');
        }
        continue;
      }
      stack.push(segment);
    }
    if (absolute) {
      return '/' + stack.join('/');
    }
    if (stack.length === 0) {
      return '.';
    }
    return stack.join('/');
  }

  /**
   * Join path segments with '/' and normalise the result.
   */
  public static join(...parts: string[]): string {
    const nonEmpty: string[] = [];
    for (const part of parts) {
      if (part.length > 0) {
        nonEmpty.push(part);
      }
    }
    if (nonEmpty.length === 0) {
      return '.';
    }
    return PathUtils.normalize(nonEmpty.join('/'));
  }

  /**
   * POSIX dirname semantics, e.g. '/a/b/c' -> '/a/b', '/a' -> '/', 'a' -> '.'.
   */
  public static dirname(path: string): string {
    if (path.length === 0) {
      return '.';
    }
    let end: number = path.length;
    while (end > 1 && path.charAt(end - 1) === '/') {
      end = end - 1;
    }
    if (end === 1 && path.charAt(0) === '/') {
      return '/';
    }
    let slashIndex: number = -1;
    for (let i = end - 1; i >= 0; i--) {
      if (path.charAt(i) === '/') {
        slashIndex = i;
        break;
      }
    }
    if (slashIndex < 0) {
      return '.';
    }
    if (slashIndex === 0) {
      return '/';
    }
    let dirEnd: number = slashIndex;
    while (dirEnd > 1 && path.charAt(dirEnd - 1) === '/') {
      dirEnd = dirEnd - 1;
    }
    return path.substring(0, dirEnd);
  }

  /**
   * POSIX basename semantics. Optionally strips a trailing extension.
   */
  public static basename(path: string, ext: string = ''): string {
    if (path.length === 0) {
      return '';
    }
    let end: number = path.length;
    while (end > 1 && path.charAt(end - 1) === '/') {
      end = end - 1;
    }
    if (end === 1 && path.charAt(0) === '/') {
      return '';
    }
    let slashIndex: number = -1;
    for (let i = end - 1; i >= 0; i--) {
      if (path.charAt(i) === '/') {
        slashIndex = i;
        break;
      }
    }
    let base: string = path.substring(slashIndex + 1, end);
    if (ext.length > 0 && base.length > ext.length && base.endsWith(ext)) {
      base = base.substring(0, base.length - ext.length);
    }
    return base;
  }

  /**
   * POSIX extname semantics. Leading dots do not start an extension.
   */
  public static extname(path: string): string {
    const base: string = PathUtils.basename(path);
    if (base.length === 0 || base === '.' || base === '..') {
      return '';
    }
    let dotIndex: number = -1;
    for (let i = base.length - 1; i >= 0; i--) {
      if (base.charAt(i) === '.') {
        dotIndex = i;
        break;
      }
    }
    if (dotIndex <= 0) {
      return '';
    }
    return base.substring(dotIndex);
  }

  /**
   * Resolve `inputPath` against `baseDir`. Absolute inputs are normalised as-is.
   */
  public static resolve(baseDir: string, inputPath: string): string {
    if (PathUtils.isAbsolute(inputPath)) {
      return PathUtils.normalize(inputPath);
    }
    const normalizedBase: string = PathUtils.normalize(baseDir);
    if (inputPath.length === 0) {
      return normalizedBase;
    }
    return PathUtils.normalize(normalizedBase + '/' + inputPath);
  }

  /**
   * True when `targetPath` is `rootDir` itself or lies below it on a path
   * segment boundary (so '/root2' is NOT inside '/root').
   */
  public static isWithin(rootDir: string, targetPath: string): boolean {
    const root: string = PathUtils.normalize(rootDir);
    const target: string = PathUtils.normalize(targetPath);
    if (root === target) {
      return true;
    }
    if (root === '/') {
      return target.length > 0 && target.charAt(0) === '/';
    }
    const prefix: string = root + '/';
    return target.length > prefix.length && target.startsWith(prefix);
  }

  /**
   * True when any segment of the input is a parent-directory reference ('..').
   * A non-throwing helper for callers that want to reject suspicious input
   * before constructing a path.
   */
  public static hasParentTraversal(inputPath: string): boolean {
    const normalizedInput: string = PathUtils.toPosixSeparators(inputPath);
    const segments: string[] = normalizedInput.split('/');
    for (const segment of segments) {
      if (segment === '..') {
        return true;
      }
    }
    return false;
  }

  /**
   * Resolve `candidatePath` inside `rootDir` and throw an Error when the final
   * path would escape the root or contains a NUL byte.
   *
   * Backslashes are treated as separators during the containment check as a
   * defence-in-depth measure for archives created on Windows.
   */
  public static resolveWithin(rootDir: string, candidatePath: string): string {
    if (rootDir.length === 0) {
      throw new Error('Path traversal rejected: root directory is empty');
    }
    if (candidatePath.indexOf('\0') >= 0) {
      throw new Error('Path traversal rejected: NUL byte in path');
    }
    const root: string = PathUtils.normalize(rootDir);
    const safeCandidate: string = PathUtils.toPosixSeparators(candidatePath);
    const target: string = PathUtils.resolve(root, safeCandidate);
    if (!PathUtils.isWithin(root, target)) {
      throw new Error(`Path traversal rejected: "${candidatePath}" escapes "${rootDir}"`);
    }
    return target;
  }

  /**
   * Same containment guarantee as resolveWithin() but returns undefined instead
   * of throwing. Handy for validating many entries during archive extraction.
   */
  public static tryResolveWithin(rootDir: string, candidatePath: string): string | undefined {
    try {
      return PathUtils.resolveWithin(rootDir, candidatePath);
    } catch (error) {
      return undefined;
    }
  }

  /**
   * Convert backslashes to '/' for defensive containment checks only.
   */
  private static toPosixSeparators(inputPath: string): string {
    const segments: string[] = inputPath.split('\\');
    return segments.join('/');
  }
}
