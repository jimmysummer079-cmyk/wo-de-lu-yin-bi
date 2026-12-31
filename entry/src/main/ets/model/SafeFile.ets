import { fileIo as fs } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { quarantineName } from '../common/DataSafety';

// 原子写 + .bak 备份 + 损坏隔离。
// 写：先写 .tmp 并落盘，旧文件复制为 .bak，再 rename 替换，任何一步中断都不会写坏原文件。
// 读：主文件损坏先用 .bak 恢复；都坏则把损坏文件隔离改名保留现场，返回 null 不崩。

export async function atomicWriteText(path: string, text: string): Promise<void> {
  const tmpPath = `${path}.tmp`;
  const encoder = new util.TextEncoder();
  const file = await fs.open(tmpPath, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
  try {
    await fs.write(file.fd, encoder.encodeInto(text).buffer);
    try {
      await fs.fsync(file.fd);
    } catch (error) {
      // 个别文件系统不支持 fsync，不阻断写入。
    }
  } finally {
    await fs.close(file.fd);
  }
  if (await exists(path)) {
    await copyByFd(path, `${path}.bak`);
  }
  await fs.rename(tmpPath, path);
}

export class RecoveredText {
  text: string | null = null;
  // 人话提示：恢复/隔离发生时非空，界面可直接展示。
  warning: string = '';
}

export async function readTextWithRecovery(path: string, label: string): Promise<RecoveredText> {
  const result = new RecoveredText();
  try {
    result.text = await readText(path);
    JSON.parse(result.text);
    return result;
  } catch (error) {
    // 主文件缺失或损坏，往下走恢复。
  }
  const bakPath = `${path}.bak`;
  try {
    const bakText = await readText(bakPath);
    JSON.parse(bakText);
    await atomicWriteText(path, bakText);
    result.text = bakText;
    result.warning = `${label}已损坏，已从备份恢复。`;
    return result;
  } catch (error) {
    // 备份也不可用，隔离损坏文件。
  }
  if (await exists(path)) {
    const dir = path.substring(0, path.lastIndexOf('/'));
    const name = path.substring(path.lastIndexOf('/') + 1);
    try {
      await fs.rename(path, `${dir}/${quarantineName(name, Date.now())}`);
      result.warning = `${label}已损坏且无法恢复，损坏文件已隔离保留，其他录音不受影响。`;
    } catch (error) {
      result.warning = `${label}已损坏且无法恢复，其他录音不受影响。`;
    }
  }
  return result;
}

export async function copyByFd(sourcePath: string, targetPath: string): Promise<void> {
  const source = await fs.open(sourcePath, fs.OpenMode.READ_ONLY);
  const target = await fs.open(targetPath, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
  try {
    await fs.copyFile(source.fd, target.fd);
  } finally {
    await fs.close(source.fd);
    await fs.close(target.fd);
  }
}

export async function exists(path: string): Promise<boolean> {
  try {
    await fs.stat(path);
    return true;
  } catch (error) {
    return false;
  }
}

export async function readText(path: string): Promise<string> {
  const file = await fs.open(path, fs.OpenMode.READ_ONLY);
  try {
    const stat = await fs.stat(path);
    const buffer = new ArrayBuffer(stat.size);
    const read = await fs.read(file.fd, buffer);
    const decoder = util.TextDecoder.create('utf-8');
    return decoder.decodeToString(new Uint8Array(buffer.slice(0, read)));
  } finally {
    await fs.close(file.fd);
  }
}
