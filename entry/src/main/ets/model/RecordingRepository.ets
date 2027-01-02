import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { encodeWav, PcmFormat } from '../common/RecordingFormat';
import { CHUNK_TARGET_BYTES, CHUNK_TARGET_SECONDS, checkImport } from '../common/AudioImport';
import { m4aInfo, mp4DurationSeconds, wavDurationSeconds } from '../common/AudioChunking';
import { NoteFolder, NoteSection, OrganizableNote, TodoItem, clearFolderFromNotes } from '../common/NoteOrganization';
import { normalizeNoteFields } from '../common/SummaryProtocol';
import { ExportNote, quickNoteTitle } from '../common/NoteExport';
import { TranscriptSegment } from '../common/Transcript';
import { atomicWriteText, readText, readTextWithRecovery } from './SafeFile';
import { normalizeMarkers } from '../common/Playback';

export class RecordingItem implements OrganizableNote, ExportNote {
  id: string = '';
  title: string = '';
  createdAt: string = '';
  durationMs: number = 0;
  transcript: string = '';
  summary: string = '';
  templateId: string = '';
  gist: string = '';
  tags: string[] = [];
  folderId: string = '';
  todos: TodoItem[] = [];
  cleanedText: string = '';
  sections: NoteSection[] = [];
  aiMeta: string = '';
  // 'audio' 录音/导入，'text' 文字速记；旧 record.json 无此字段，按录音处理。
  source: string = 'audio';
  // 分段转写（时间/说话人/修正标记）；旧记录无此字段，list 时补空数组。
  segments: TranscriptSegment[] = [];
  // 录音关键点标记（累计时长毫秒）；旧记录无此字段，list 时补空数组。
  markersMs: number[] = [];
}

const FORMAT: PcmFormat = { sampleRate: 16000, channels: 1, bitsPerSample: 16 };

export class RecordingRepository {
  private readonly root: string;
  // 最近一次 list() 的损坏恢复/隔离提示，界面展示后清空。
  warnings: string[] = [];
  constructor(root: string) { this.root = root; }

  rootPath(): string {
    return this.root;
  }

  async save(pcm: Uint8Array, durationMs: number, markersMs: number[] = []): Promise<RecordingItem> {
    const id = util.generateRandomUUID();
    const item = new RecordingItem();
    item.id = id; item.title = '新录音'; item.createdAt = new Date().toISOString(); item.durationMs = durationMs;
    item.markersMs = normalizeMarkers(markersMs, durationMs);
    const directory = `${this.root}/${id}`;
    await fs.mkdir(directory);
    const file = await fs.open(`${directory}/audio.wav`, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY);
    await fs.write(file.fd, encodeWav(pcm, FORMAT).buffer);
    await fs.close(file.fd);
    await this.writeItem(item);
    return item;
  }

  // 文字速记与录音共用同一数据模型：正文存 transcript，无音频文件，可直接提炼/导出/分享。
  async saveText(text: string): Promise<RecordingItem> {
    const body = text.trim();
    if (body.length === 0) {
      throw new Error('先写点内容再保存');
    }
    const id = util.generateRandomUUID();
    const item = new RecordingItem();
    item.id = id;
    item.title = quickNoteTitle(body);
    item.createdAt = new Date().toISOString();
    item.durationMs = 0;
    item.transcript = body;
    item.source = 'text';
    await fs.mkdir(`${this.root}/${id}`);
    await this.writeItem(item);
    return item;
  }

  async list(): Promise<RecordingItem[]> {
    const names = await fs.listFile(this.root).catch((): string[] => []);
    const items: RecordingItem[] = [];
    this.warnings = [];
    for (const name of names) {
      const recovered = await readTextWithRecovery(`${this.root}/${name}/record.json`, '一条录音记录');
      if (recovered.warning.length > 0) {
        this.warnings.push(recovered.warning);
      }
      if (recovered.text !== null) {
        try {
          const item = JSON.parse(recovered.text) as RecordingItem;
          normalizeNoteFields(item);
          if (!item.segments) {
            item.segments = [];
          }
          if (!item.source) {
            item.source = 'audio';
          }
          item.markersMs = normalizeMarkers(item.markersMs, item.durationMs);
          items.push(item);
        } catch (error) {
          continue;
        }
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
    if (check.format !== null && check.format.extension === 'm4a') {
      // moov 常在文件尾：按顶层 box 头定位只读 moov，拿到时长并确认是可分片的 AAC，
      // 长录音导入时就知道要分几片，而不是转写时整段被服务端拒。
      const moov = await readMoov(sourcePath, stat.size);
      if (moov !== null) {
        durationSeconds = mp4DurationSeconds(moov);
        const info = m4aInfo(moov);
        if (info !== null && durationSeconds < 0) {
          durationSeconds = info.durationSeconds;
        }
        if (info === null &&
          (stat.size > CHUNK_TARGET_BYTES || durationSeconds > CHUNK_TARGET_SECONDS)) {
          throw new Error('这段 M4A 不是常见的 AAC 编码，长录音没法在应用内分片。' +
            '可以先转成 MP3、AAC 或 WAV 再导入。');
        }
      } else if (stat.size > CHUNK_TARGET_BYTES) {
        throw new Error('这段 M4A 的结构不完整或为分片 MP4，长录音没法在应用内分片。' +
          '可以先转成 MP3、AAC 或 WAV 再导入。');
      }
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

  async listFolders(): Promise<NoteFolder[]> {
    try {
      const parsed = JSON.parse(await readText(`${this.root}/folders.json`)) as NoteFolder[];
      const folders: NoteFolder[] = [];
      for (let index = 0; index < parsed.length; index++) {
        const folder = new NoteFolder();
        folder.id = parsed[index].id ?? '';
        folder.name = (parsed[index].name ?? '').trim();
        folder.createdAt = parsed[index].createdAt ?? '';
        folder.sortOrder = parsed[index].sortOrder ?? index;
        if (folder.id.length > 0 && folder.name.length > 0) {
          folders.push(folder);
        }
      }
      return folders.sort((left, right) => left.sortOrder - right.sortOrder);
    } catch (error) {
      return [];
    }
  }

  async createFolder(name: string): Promise<NoteFolder> {
    const trimmed = name.trim().slice(0, 24);
    if (trimmed.length === 0) {
      throw new Error('文件夹名字不能为空');
    }
    const folders = await this.listFolders();
    for (let index = 0; index < folders.length; index++) {
      if (folders[index].name === trimmed) {
        throw new Error('已经有同名文件夹了');
      }
    }
    const folder = new NoteFolder();
    folder.id = util.generateRandomUUID();
    folder.name = trimmed;
    folder.createdAt = new Date().toISOString();
    folder.sortOrder = folders.length;
    folders.push(folder);
    await this.writeFolders(folders);
    return folder;
  }

  // 删文件夹不删笔记：受影响笔记 folderId 置空并落盘。
  async deleteFolder(folderId: string): Promise<number> {
    const folders = await this.listFolders();
    const kept: NoteFolder[] = [];
    for (let index = 0; index < folders.length; index++) {
      if (folders[index].id !== folderId) {
        kept.push(folders[index]);
      }
    }
    const items = await this.list();
    const affected: RecordingItem[] = [];
    for (let index = 0; index < items.length; index++) {
      if (items[index].folderId === folderId) {
        affected.push(items[index]);
      }
    }
    const changed = clearFolderFromNotes(items, folderId);
    for (let index = 0; index < affected.length; index++) {
      await this.writeItem(affected[index]);
    }
    await this.writeFolders(kept);
    return changed;
  }

  private async writeFolders(folders: NoteFolder[]): Promise<void> {
    const file = await fs.open(`${this.root}/folders.json`,
      fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
    const encoder = new util.TextEncoder();
    await fs.write(file.fd, encoder.encodeInto(JSON.stringify(folders)).buffer);
    await fs.close(file.fd);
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

  // 旧版导入的录音 durationMs 可能为 0（moov 在文件尾没读到），
  // 打开详情时按文件真值补探一次，播放条才有总时长。
  async probeDurationMs(id: string): Promise<number> {
    try {
      const path = await this.audioPath(id);
      const stat = await fs.stat(path);
      if (path.endsWith('.m4a')) {
        const moov = await readMoov(path, stat.size);
        if (moov !== null) {
          const container = mp4DurationSeconds(moov);
          const info = m4aInfo(moov);
          const seconds = Math.max(container, info !== null ? info.durationSeconds : 0);
          return seconds > 0 ? Math.round(seconds * 1000) : 0;
        }
        return 0;
      }
      if (path.endsWith('.wav')) {
        const head = await readHead(path, 1048576);
        const seconds = wavDurationSeconds(head);
        return seconds > 0 ? Math.round(seconds * 1000) : 0;
      }
      return 0;
    } catch (error) {
      return 0;
    }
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

  // 删除整条笔记：录音、转写、纪要、任务记录一并删，不可恢复。
  // id 只接受仓储生成的单段目录名，拒绝路径穿越。
  async delete(id: string): Promise<void> {
    if (id.length === 0 || id.includes('/') || id.includes('\\') || id === '.' || id === '..') {
      throw new Error('笔记标识不合法');
    }
    const directory = `${this.root}/${id}`;
    const names = await fs.listFile(directory).catch((): string[] => []);
    for (let index = 0; index < names.length; index++) {
      await fs.unlink(`${directory}/${names[index]}`).catch(() => undefined);
    }
    await fs.rmdir(directory);
  }

  private async writeItem(item: RecordingItem): Promise<void> {
    await atomicWriteText(`${this.root}/${item.id}/record.json`, JSON.stringify(item));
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

// 按顶层 box 头走一遍文件，只把 moov 读进内存（样本表，远小于音频数据）。
async function readMoov(path: string, fileSize: number): Promise<Uint8Array | null> {
  const file = await fs.open(path, fs.OpenMode.READ_ONLY);
  try {
    let offset = 0;
    while (offset + 8 <= fileSize) {
      const headerBuffer = new ArrayBuffer(16);
      const headerRead = await fs.read(file.fd, headerBuffer, { offset: offset });
      if (headerRead < 8) {
        return null;
      }
      const header = new Uint8Array(headerBuffer);
      let size = ((header[0] << 24) | (header[1] << 16) | (header[2] << 8) | header[3]) >>> 0;
      const type = String.fromCharCode(header[4], header[5], header[6], header[7]);
      if (size === 1) {
        if (headerRead < 16) {
          return null;
        }
        size = (((header[8] << 24) | (header[9] << 16) | (header[10] << 8) | header[11]) >>> 0) *
          4294967296 +
          (((header[12] << 24) | (header[13] << 16) | (header[14] << 8) | header[15]) >>> 0);
      } else if (size === 0) {
        size = fileSize - offset;
      }
      if (size < 8 || offset + size > fileSize) {
        return null;
      }
      if (type === 'moov') {
        if (size > 64 * 1024 * 1024) {
          return null;
        }
        const buffer = new ArrayBuffer(size);
        const read = await fs.read(file.fd, buffer, { offset: offset });
        return read === size ? new Uint8Array(buffer) : null;
      }
      offset += size;
    }
    return null;
  } finally {
    await fs.close(file.fd);
  }
}
