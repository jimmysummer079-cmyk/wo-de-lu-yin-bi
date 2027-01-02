// 导入格式矩阵与校验（纯逻辑，无平台依赖，可单测）。
// 格式清单对齐 MiniMax asr-1.0 官方文档：wav / aiff / flac / alac(m4a) /
// mp3 / aac / opus / ogg；单次转写上限时长 500 秒、大小 50MB，超限报错不截断。

export const MAX_TRANSCRIBE_BYTES: number = 50 * 1024 * 1024;
export const MAX_TRANSCRIBE_SECONDS: number = 500;
// 分片目标留安全边际，避免贴着上限被服务端拒。
export const CHUNK_TARGET_BYTES: number = 45 * 1024 * 1024;
export const CHUNK_TARGET_SECONDS: number = 480;
// 导入总上限：可分片格式（wav/mp3/aac/m4a）允许长录音导入后分片转写；
// 不可分片的容器格式超过单次上限在导入时就拦下并说明。
export const MAX_IMPORT_BYTES: number = 128 * 1024 * 1024;

export class AudioFormatInfo {
  extension: string = '';
  mime: string = '';
  label: string = '';
  // 是否能在客户端安全分片（wav 按 PCM、mp3/aac 按帧边界、m4a 按 AAC 样本表）。
  chunkable: boolean = false;
}

const FORMATS: AudioFormatInfo[] = [
  formatOf('wav', 'audio/wav', 'WAV', true),
  formatOf('mp3', 'audio/mpeg', 'MP3', true),
  formatOf('aac', 'audio/aac', 'AAC', true),
  formatOf('m4a', 'audio/mp4', 'M4A', true),
  formatOf('flac', 'audio/flac', 'FLAC', false),
  formatOf('ogg', 'audio/ogg', 'OGG', false),
  formatOf('opus', 'audio/opus', 'Opus', false),
  formatOf('aiff', 'audio/aiff', 'AIFF', false),
];

function formatOf(extension: string, mime: string, label: string, chunkable: boolean): AudioFormatInfo {
  const info = new AudioFormatInfo();
  info.extension = extension;
  info.mime = mime;
  info.label = label;
  info.chunkable = chunkable;
  return info;
}

export function supportedFormatLabels(): string {
  const labels: string[] = [];
  for (let index = 0; index < FORMATS.length; index++) {
    labels.push(FORMATS[index].label);
  }
  return labels.join('、');
}

export function formatByExtension(extension: string): AudioFormatInfo | null {
  const wanted = extension.toLowerCase();
  for (let index = 0; index < FORMATS.length; index++) {
    if (FORMATS[index].extension === wanted) {
      return FORMATS[index];
    }
  }
  return null;
}

// 按文件头识别格式。head 至少传前 64 字节（Opus 需要看 Ogg 页内的标记）。
// 识别不了返回 null，由调用方给人话提示。
export function detectAudioFormat(head: Uint8Array): AudioFormatInfo | null {
  if (head.byteLength < 12) {
    return null;
  }
  const tag4 = textAt(head, 0, 4);
  const tag8 = textAt(head, 8, 4);
  if (tag4 === 'RIFF' && tag8 === 'WAVE') {
    return formatByExtension('wav');
  }
  if (tag4 === 'FORM' && (tag8 === 'AIFF' || tag8 === 'AIFC')) {
    return formatByExtension('aiff');
  }
  if (tag4 === 'fLaC') {
    return formatByExtension('flac');
  }
  if (tag4 === 'OggS') {
    // Ogg 容器里可能是 Vorbis（ogg）或 Opus（opus），看首个包标记。
    return containsText(head, 'OpusHead') ? formatByExtension('opus') : formatByExtension('ogg');
  }
  if (textAt(head, 4, 4) === 'ftyp') {
    const brand = textAt(head, 8, 4);
    const audioBrands: string[] = ['M4A ', 'M4B ', 'F4A ', 'mp42', 'isom', 'iso2'];
    return audioBrands.includes(brand) ? formatByExtension('m4a') : null;
  }
  if (textAt(head, 0, 3) === 'ID3') {
    return formatByExtension('mp3');
  }
  // ADTS AAC：同步字 0xFFF，layer 位恒为 0。
  if (head[0] === 0xff && (head[1] & 0xf6) === 0xf0) {
    return formatByExtension('aac');
  }
  // MP3 帧同步：0xFF 后第二字节高 3 位为 111，layer 非 0。
  if (head[0] === 0xff && (head[1] & 0xe0) === 0xe0 && ((head[1] >> 1) & 0x03) !== 0) {
    return formatByExtension('mp3');
  }
  return null;
}

export class ImportCheck {
  ok: boolean = false;
  format: AudioFormatInfo | null = null;
  // 给用户看的人话说明；ok 时为空或为分片提示。
  message: string = '';
  needsChunking: boolean = false;
}

// 导入前校验：大小 + 文件头格式。durationSeconds 已知时传（WAV 可算），
// 未知传 -1（压缩格式时长要等转写时由服务端把关，超限会给人话错误）。
export function checkImport(sizeBytes: number, head: Uint8Array, durationSeconds: number): ImportCheck {
  const result = new ImportCheck();
  if (sizeBytes <= 0) {
    result.message = '这个文件是空的，换一个录音文件再试。';
    return result;
  }
  if (sizeBytes < 1024) {
    result.message = '这个文件太小了，不像一段录音，确认选对文件了吗？';
    return result;
  }
  if (sizeBytes > MAX_IMPORT_BYTES) {
    result.message = `文件有 ${formatSize(sizeBytes)}，超过导入上限 ${formatSize(MAX_IMPORT_BYTES)}。` +
      '可以先把录音剪短或转成 MP3/AAC 再导入。';
    return result;
  }
  const format = detectAudioFormat(head);
  if (format === null) {
    result.message = `认不出这个文件的格式。目前支持 ${supportedFormatLabels()}。` +
      '如果是 AMR、MP4 视频等格式，请先转成 MP3 或 M4A 再导入。';
    return result;
  }
  result.format = format;
  const detailProblem = headerDetailProblem(format.extension, head);
  if (detailProblem.length > 0) {
    result.message = detailProblem;
    return result;
  }
  const overSize = sizeBytes > MAX_TRANSCRIBE_BYTES;
  const overDuration = durationSeconds > MAX_TRANSCRIBE_SECONDS;
  if ((overSize || overDuration) && !format.chunkable) {
    result.message = `${format.label} 文件${overSize ? `有 ${formatSize(sizeBytes)}` : ''}` +
      `${overDuration ? `时长约 ${formatDuration(durationSeconds)}` : ''}，` +
      `超过单次转写上限（${MAX_TRANSCRIBE_SECONDS} 秒 / ${formatSize(MAX_TRANSCRIBE_BYTES)}），` +
      '这种格式暂时没法在应用内分片。可以先转成 MP3、AAC 或 WAV 再导入，长录音会自动分片转写。';
    return result;
  }
  result.ok = true;
  result.needsChunking = overSize || overDuration;
  if (result.needsChunking) {
    result.message = '长录音已导入，转写时会自动分片逐段识别。';
  }
  return result;
}

export function formatSize(bytes: number): string {
  if (bytes < 1024) {
    return `${bytes} B`;
  }
  if (bytes < 1024 * 1024) {
    return `${(bytes / 1024).toFixed(1)} KB`;
  }
  return `${(bytes / 1024 / 1024).toFixed(1)} MB`;
}

export function formatDuration(seconds: number): string {
  const total = Math.round(seconds);
  const minutes = Math.floor(total / 60);
  const remain = total % 60;
  if (minutes === 0) {
    return `${remain} 秒`;
  }
  return remain === 0 ? `${minutes} 分钟` : `${minutes} 分 ${remain} 秒`;
}

function textAt(bytes: Uint8Array, offset: number, length: number): string {
  let text = '';
  for (let index = 0; index < length && offset + index < bytes.byteLength; index++) {
    text += String.fromCharCode(bytes[offset + index]);
  }
  return text;
}

function containsText(bytes: Uint8Array, needle: string): boolean {
  const limit = Math.min(bytes.byteLength, 128);
  for (let start = 0; start + needle.length <= limit; start++) {
    if (textAt(bytes, start, needle.length) === needle) {
      return true;
    }
  }
  return false;
}

// 文件头细节校验：非 PCM WAV、非 Layer III MP3 在导入时就拦下说人话。
// 头部信息不足以判断时放行（转写/分片阶段还会把关）。
function headerDetailProblem(extension: string, head: Uint8Array): string {
  if (extension === 'wav') {
    let offset = 12;
    while (offset + 8 <= head.byteLength) {
      const id = textAt(head, offset, 4);
      const size = (head[offset + 4] | (head[offset + 5] << 8) |
        (head[offset + 6] << 16) | (head[offset + 7] << 24)) >>> 0;
      if (id === 'fmt ' && offset + 10 <= head.byteLength) {
        const audioFormat = head[offset + 8] | (head[offset + 9] << 8);
        if (audioFormat !== 1) {
          return '这段 WAV 不是标准 PCM 格式，暂时没法分片转写。可以转成 MP3、AAC 或标准 WAV 再导入。';
        }
        return '';
      }
      if (id === 'data') {
        return '';
      }
      offset += 8 + size + (size % 2);
    }
    return '';
  }
  if (extension === 'mp3') {
    let offset = 0;
    if (textAt(head, 0, 3) === 'ID3' && head.byteLength >= 10) {
      const size = ((head[6] & 0x7f) << 21) | ((head[7] & 0x7f) << 14) |
        ((head[8] & 0x7f) << 7) | (head[9] & 0x7f);
      offset = 10 + size;
    }
    if (offset + 2 <= head.byteLength && head[offset] === 0xff && (head[offset + 1] & 0xe0) === 0xe0) {
      const layer = (head[offset + 1] >> 1) & 0x03;
      if (layer !== 1) {
        return '这段 MP3 不是常见的 Layer III 编码，暂时没法分片转写。可以转成标准 MP3 或 AAC 再导入。';
      }
    }
    return '';
  }
  return '';
}
