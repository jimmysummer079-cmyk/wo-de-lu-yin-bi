import { fileIo as fs } from '@kit.CoreFileKit';
import {
  BackupEntry, BackupManifest, BackupVerifyResult, Sha256, buildManifest, isExcludedFromBackup, verifyManifest
} from '../common/DataSafety';
import { atomicWriteText, copyByFd, exists, readText } from './SafeFile';

// 备份：只复制录音数据（record.json / audio.* / task.json），生成 manifest.json
// 记录相对路径、大小、SHA-256；API Key 与模型配置不进备份（排除规则双重把关）。
export class BackupManager {
  private readonly recordingsRoot: string;
  private readonly backupRoot: string;

  constructor(recordingsRoot: string, backupRoot: string) {
    this.recordingsRoot = recordingsRoot;
    this.backupRoot = backupRoot;
  }

  async createBackup(): Promise<BackupManifest> {
    await fs.mkdir(this.backupRoot).catch(() => undefined);
    const entries: BackupEntry[] = [];
    const recordingIds = await fs.listFile(this.recordingsRoot).catch((): string[] => []);
    for (let index = 0; index < recordingIds.length; index++) {
      const id = recordingIds[index];
      const sourceDir = `${this.recordingsRoot}/${id}`;
      const names = await fs.listFile(sourceDir).catch((): string[] => []);
      for (let inner = 0; inner < names.length; inner++) {
        const name = names[inner];
        const relative = `${id}/${name}`;
        if (isExcludedFromBackup(relative) || !isBackupFile(name)) {
          continue;
        }
        const targetDir = `${this.backupRoot}/${id}`;
        await fs.mkdir(targetDir).catch(() => undefined);
        await copyByFd(`${sourceDir}/${name}`, `${targetDir}/${name}`);
        const entry = await hashFile(`${targetDir}/${name}`, relative);
        entries.push(entry);
      }
    }
    const manifest = buildManifest(entries, new Date().toISOString());
    await atomicWriteText(`${this.backupRoot}/manifest.json`, JSON.stringify(manifest));
    return manifest;
  }

  async verifyBackup(): Promise<BackupVerifyResult> {
    const result = new BackupVerifyResult();
    if (!(await exists(`${this.backupRoot}/manifest.json`))) {
      result.problems.push('还没有备份，先创建一次备份。');
      return result;
    }
    let manifest: BackupManifest;
    try {
      manifest = JSON.parse(await readText(`${this.backupRoot}/manifest.json`)) as BackupManifest;
    } catch (error) {
      result.problems.push('备份清单已损坏，重新创建一次备份。');
      return result;
    }
    const actual: BackupEntry[] = [];
    for (let index = 0; index < manifest.entries.length; index++) {
      const expected = manifest.entries[index];
      const path = `${this.backupRoot}/${expected.path}`;
      if (await exists(path)) {
        actual.push(await hashFile(path, expected.path));
      }
    }
    return verifyManifest(manifest, actual);
  }
}

function isBackupFile(name: string): boolean {
  return name === 'record.json' || name === 'task.json' || name.startsWith('audio.');
}

async function hashFile(path: string, relativePath: string): Promise<BackupEntry> {
  const stat = await fs.stat(path);
  const hash = new Sha256();
  const file = await fs.open(path, fs.OpenMode.READ_ONLY);
  try {
    let offset = 0;
    while (offset < stat.size) {
      const length = Math.min(1024 * 1024, stat.size - offset);
      const buffer = new ArrayBuffer(length);
      const read = await fs.read(file.fd, buffer, { offset: offset, length: length });
      if (read <= 0) {
        break;
      }
      hash.update(new Uint8Array(buffer.slice(0, read)));
      offset += read;
    }
  } finally {
    await fs.close(file.fd);
  }
  const entry = new BackupEntry();
  entry.path = relativePath;
  entry.size = stat.size;
  entry.sha256 = hash.digestHex();
  return entry;
}
