import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { encodeWav, PcmFormat } from '../common/RecordingFormat';
import { checkImport } from '../common/AudioImport';
import { wavDurationSeconds } from '../common/AudioChunking';

export class RecordingItem {
  id: string = '';
  title: string = '';
  createdAt: string = '';
  durationMs: number = 0;
  transcript: string = '';
  summary: string = '';
}

const FORMAT: PcmFormat = { sampleRate: 16000, channels: 1, bitsPerSample: 16 };

export class RecordingRepository {
  private readonly root: string;
  constructor(root: string) { this.root = root; }

  async save(pcm: Uint8Array, durationMs: number): Promise<RecordingItem> {
    const id = util.generateRandomUUID();
    const item = new RecordingItem();
    item.id = id; item.title = '新录音'; item.createdAt = new Date().toISOString(); item.durationMs = durationMs;
    const directory = `${this.root}/${id}`;
    await fs.mkdir(directory);
    const file = await fs.open(`${directory}/audio.wav`, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY);
    await fs.write(file.fd, encodeWav(pcm, FORMAT).buffer);
    await fs.close(file.fd);
    await this.writeItem(item);
    return item;
  }

  async list(): Promise<RecordingItem[]> {
    const names = await fs.listFile(this.root);
    const items: RecordingItem[] = [];
    for (const name of names) {
      try {
        items.push(JSON.parse(await readText(`${this.root}/${name}/record.json`)) as RecordingItem);
      } catch (error) {
        continue;
      }
    }
    return items.sort((left, right) => right.createdAt.localeCompare(left.createdAt));
  }

  async importPhoneRecording(context: Context): Promise<RecordingItem> {
    const selected = await new picker.AudioViewPicker(context).select();
    if (selected.length === 0) {
      throw new Error('没有选择录音');
    }
    const sourcePath = selected[0];
    const stat = await fs.stat(sourcePath);
    // 只读文件头做格式校验，避免把长录音整段读进内存；WAV 再读头部算时长。
    const head = await readHead(sourcePath, 65536);
    let durationSeconds = -1;
    const check = checkImport(stat.size, head, durationSeconds);
    if (check.format !== null && check.format.extension === 'wav') {
      durationSeconds = wavDurationSeconds(head.byteLength >= stat.size ? head : await readHead(sourcePath, 1048576));
    }
    const finalCheck = durationSeconds >= 0 ? checkImport(stat.size, head, durationSeconds) : check;
    if (!finalCheck.ok || finalCheck.format === null) {
      throw new Error(finalCheck.message);
    }
    const extension = finalCheck.format.extension;
    const id = util.generateRandomUUID();
    const item = new RecordingItem();
    item.id = id;
    item.title = `手机录音 ${finalCheck.format.label}`;
    item.createdAt = new Date().toISOString();
    item.durationMs = durationSeconds > 0 ? Math.round(durationSeconds * 1000) : 0;
    const directory = `${this.root}/${id}`;
    await fs.mkdir(directory);
    const sourceFile = await fs.open(sourcePath, fs.OpenMode.READ_ONLY);
    const targetFile = await fs.open(`${directory}/audio.${extension}`,
      fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
    try {
      await fs.copyFile(sourceFile.fd, targetFile.fd);
    } finally {
      await fs.close(sourceFile.fd);
      await fs.close(targetFile.fd);
    }
    await this.writeItem(item);
    return item;
  }

  recordingDir(id: string): string {
    return `${this.root}/${id}`;
  }

  async readAudioBytes(id: string): Promise<Uint8Array> {
    return new Uint8Array(await readBytes(await this.audioPath(id)));
  }

  async audioExtensionOf(id: string): Promise<string> {
    const path = await this.audioPath(id);
    return path.substring(path.lastIndexOf('.') + 1);
  }

  async audioPath(id: string): Promise<string> {
    const names: string[] = ['audio.wav', 'audio.mp3', 'audio.aac', 'audio.m4a', 'audio.flac', 'audio.ogg', 'audio.opus', 'audio.aiff'];
    for (let index = 0; index < names.length; index++) {
      const path = `${this.root}/${id}/${names[index]}`;
      try {
        await fs.stat(path);
        return path;
      } catch (error) {
        continue;
      }
    }
    throw new Error('没有找到录音文件');
  }

  async describe(id: string): Promise<string> {
    const path = await this.audioPath(id);
    const stat = await fs.stat(path);
    const name = path.substring(path.lastIndexOf('/') + 1);
    return `${name}，${stat.size} 字节`;
  }

  async update(item: RecordingItem): Promise<void> {
    await this.writeItem(item);
  }

  private async writeItem(item: RecordingItem): Promise<void> {
    const file = await fs.open(`${this.root}/${item.id}/record.json`, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
    await fs.write(file.fd, itemToBytes(item).buffer);
    await fs.close(file.fd);
  }
}

async function readBytes(path: string): Promise<ArrayBuffer> {
  const file = await fs.open(path, fs.OpenMode.READ_ONLY);
  const stat = await fs.stat(path);
  const buffer = new ArrayBuffer(stat.size);
  await fs.read(file.fd, buffer);
  await fs.close(file.fd);
  return buffer;
}

async function readText(path: string): Promise<string> {
  const decoder = util.TextDecoder.create('utf-8');
  return decoder.decodeToString(new Uint8Array(await readBytes(path)));
}

function itemToBytes(item: RecordingItem): Uint8Array {
  const encoder = new util.TextEncoder();
  return encoder.encodeInto(JSON.stringify(item));
}

async function readHead(path: string, maxBytes: number): Promise<Uint8Array> {
  const file = await fs.open(path, fs.OpenMode.READ_ONLY);
  try {
    const stat = await fs.stat(path);
    const length = Math.min(stat.size, maxBytes);
    const buffer = new ArrayBuffer(length);
    const read = await fs.read(file.fd, buffer);
    return new Uint8Array(buffer.slice(0, read));
  } finally {
    await fs.close(file.fd);
  }
}
