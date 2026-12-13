import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { audioExtension, encodeWav, PcmFormat } from '../common/RecordingFormat';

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
      items.push(JSON.parse(await readText(`${this.root}/${name}/record.json`)) as RecordingItem);
    }
    return items.sort((left, right) => right.createdAt.localeCompare(left.createdAt));
  }

  async importPhoneRecording(context: Context): Promise<RecordingItem> {
    const selected = await new picker.AudioViewPicker(context).select();
    if (selected.length === 0) {
      throw new Error('没有选择录音');
    }
    const source = await fs.open(selected[0], fs.OpenMode.READ_ONLY);
    const stat = await fs.stat(selected[0]);
    const bytes = new ArrayBuffer(stat.size);
    await fs.read(source.fd, bytes);
    await fs.close(source.fd);
    const extension = audioExtension(new Uint8Array(bytes));
    const id = util.generateRandomUUID();
    const item = new RecordingItem();
    item.id = id;
    item.title = extension === 'm4a' ? '手机录音 M4A' : '手机录音';
    item.createdAt = new Date().toISOString();
    const directory = `${this.root}/${id}`;
    await fs.mkdir(directory);
    const target = await fs.open(`${directory}/audio.${extension}`, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY);
    await fs.write(target.fd, bytes);
    await fs.close(target.fd);
    await this.writeItem(item);
    return item;
  }

  async audioPath(id: string): Promise<string> {
    const names: string[] = ['audio.m4a', 'audio.mp3', 'audio.aac', 'audio.flac', 'audio.ogg', 'audio.wav'];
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
