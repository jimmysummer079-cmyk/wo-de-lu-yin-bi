// 长录音分片（纯逻辑）：WAV 按 PCM 切片重封装，MP3/AAC 按帧边界切片。
// 每片控制在 CHUNK_TARGET_SECONDS / CHUNK_TARGET_BYTES 内，逐片转写后按序合并。
import { CHUNK_TARGET_BYTES, CHUNK_TARGET_SECONDS } from './AudioImport';
import { encodeWav, PcmFormat } from './RecordingFormat';

export class AudioChunk {
  index: number = 0;
  bytes: Uint8Array = new Uint8Array(0);
  durationSeconds: number = 0;
}

export class WavInfo {
  format: PcmFormat = { sampleRate: 16000, channels: 1, bitsPerSample: 16 };
  dataOffset: number = 0;
  dataLength: number = 0;
  declaredDataLength: number = 0;
  durationSeconds: number = 0;
}

// 解析 WAV 头（fmt + data 块）。不是 PCM WAV 返回 null。
export function parseWav(bytes: Uint8Array): WavInfo | null {
  if (bytes.byteLength < 44 || textAt(bytes, 0, 4) !== 'RIFF' || textAt(bytes, 8, 4) !== 'WAVE') {
    return null;
  }
  const info = new WavInfo();
  let offset = 12;
  let foundFormat = false;
  while (offset + 8 <= bytes.byteLength) {
    const id = textAt(bytes, offset, 4);
    const size = readUint32(bytes, offset + 4);
    if (id === 'fmt ' && size >= 16 && offset + 8 + 16 <= bytes.byteLength) {
      const audioFormat = readUint16(bytes, offset + 8);
      if (audioFormat !== 1) {
        return null; // 非 PCM（如浮点/压缩 WAV）不切片
      }
      info.format.channels = readUint16(bytes, offset + 10);
      info.format.sampleRate = readUint32(bytes, offset + 12);
      info.format.bitsPerSample = readUint16(bytes, offset + 22);
      foundFormat = true;
    } else if (id === 'data') {
      info.dataOffset = offset + 8;
      info.declaredDataLength = size;
      info.dataLength = Math.min(size, bytes.byteLength - info.dataOffset);
      break;
    }
    offset += 8 + size + (size % 2);
  }
  if (!foundFormat || info.dataLength <= 0 || info.format.sampleRate <= 0 || info.format.channels <= 0) {
    return null;
  }
  const bytesPerSecond = info.format.sampleRate * info.format.channels * info.format.bitsPerSample / 8;
  // 时长按声明的 data 大小算：只读文件头时 dataLength 被截断，不能拿它算时长。
  info.durationSeconds = bytesPerSecond > 0 ? info.declaredDataLength / bytesPerSecond : 0;
  return info;
}

export function wavDurationSeconds(bytes: Uint8Array): number {
  const info = parseWav(bytes);
  return info === null ? -1 : info.durationSeconds;
}

export function chunkWav(bytes: Uint8Array): AudioChunk[] {
  const info = parseWav(bytes);
  if (info === null) {
    throw new Error('这段 WAV 不是标准 PCM 格式，没法分片。可以转成 MP3 或 AAC 再导入。');
  }
  const blockAlign = info.format.channels * info.format.bitsPerSample / 8;
  const bytesPerSecond = info.format.sampleRate * blockAlign;
  const maxPcmBytes = Math.min(
    Math.floor(CHUNK_TARGET_SECONDS * bytesPerSecond),
    CHUNK_TARGET_BYTES - 44);
  const chunkPcmBytes = Math.max(blockAlign, Math.floor(maxPcmBytes / blockAlign) * blockAlign);
  const chunks: AudioChunk[] = [];
  let consumed = 0;
  while (consumed < info.dataLength) {
    const length = Math.min(chunkPcmBytes, info.dataLength - consumed);
    const aligned = length - (length % blockAlign);
    const take = aligned > 0 ? aligned : length;
    const pcm = bytes.slice(info.dataOffset + consumed, info.dataOffset + consumed + take);
    const chunk = new AudioChunk();
    chunk.index = chunks.length;
    chunk.bytes = encodeWav(pcm, info.format);
    chunk.durationSeconds = take / bytesPerSecond;
    chunks.push(chunk);
    consumed += take;
  }
  return chunks;
}

// ---- MP3 帧扫描 ----
const MP3_BITRATES_V1_L3: number[] = [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 0];
const MP3_BITRATES_V2_L3: number[] = [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160, 0];
const MP3_SAMPLE_RATES: number[][] = [
  [11025, 12000, 8000, 0], // MPEG2.5
  [0, 0, 0, 0], // reserved
  [22050, 24000, 16000, 0], // MPEG2
  [44100, 48000, 32000, 0], // MPEG1
];

class FrameSpan {
  offset: number = 0;
  length: number = 0;
  durationSeconds: number = 0;
}

function mp3FrameAt(bytes: Uint8Array, offset: number): FrameSpan | null {
  if (offset + 4 > bytes.byteLength || bytes[offset] !== 0xff || (bytes[offset + 1] & 0xe0) !== 0xe0) {
    return null;
  }
  const version = (bytes[offset + 1] >> 3) & 0x03;
  const layer = (bytes[offset + 1] >> 1) & 0x03;
  if (version === 1 || layer !== 1) {
    return null; // 只处理 Layer III
  }
  const bitrateIndex = (bytes[offset + 2] >> 4) & 0x0f;
  const sampleRateIndex = (bytes[offset + 2] >> 2) & 0x03;
  const padding = (bytes[offset + 2] >> 1) & 0x01;
  const bitrateKbps = version === 3 ? MP3_BITRATES_V1_L3[bitrateIndex] : MP3_BITRATES_V2_L3[bitrateIndex];
  const sampleRate = MP3_SAMPLE_RATES[version][sampleRateIndex];
  if (bitrateKbps <= 0 || sampleRate <= 0) {
    return null;
  }
  const coefficient = version === 3 ? 144 : 72;
  const frameLength = Math.floor(coefficient * bitrateKbps * 1000 / sampleRate) + padding;
  if (frameLength < 4 || offset + frameLength > bytes.byteLength) {
    return null;
  }
  const span = new FrameSpan();
  span.offset = offset;
  span.length = frameLength;
  span.durationSeconds = (version === 3 ? 1152 : 576) / sampleRate;
  return span;
}

function skipId3v2(bytes: Uint8Array): number {
  if (bytes.byteLength < 10 || textAt(bytes, 0, 3) !== 'ID3') {
    return 0;
  }
  const size = ((bytes[6] & 0x7f) << 21) | ((bytes[7] & 0x7f) << 14) |
    ((bytes[8] & 0x7f) << 7) | (bytes[9] & 0x7f);
  return Math.min(bytes.byteLength, 10 + size);
}

export function chunkMp3(bytes: Uint8Array): AudioChunk[] {
  const frames: FrameSpan[] = [];
  let offset = skipId3v2(bytes);
  while (offset + 4 <= bytes.byteLength) {
    const frame = mp3FrameAt(bytes, offset);
    if (frame === null) {
      offset++; // 跳过杂字节重新同步
      continue;
    }
    frames.push(frame);
    offset += frame.length;
  }
  if (frames.length === 0) {
    throw new Error('这段 MP3 读不出音频帧，可能文件已损坏，换一个文件再试。');
  }
  return groupFrames(bytes, frames);
}

// ---- AAC ADTS 帧扫描 ----
const AAC_SAMPLE_RATES: number[] = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350, 0, 0, 0];

function aacFrameAt(bytes: Uint8Array, offset: number): FrameSpan | null {
  if (offset + 7 > bytes.byteLength || bytes[offset] !== 0xff || (bytes[offset + 1] & 0xf6) !== 0xf0) {
    return null;
  }
  const sampleRateIndex = (bytes[offset + 2] >> 2) & 0x0f;
  const sampleRate = AAC_SAMPLE_RATES[sampleRateIndex];
  const frameLength = ((bytes[offset + 3] & 0x03) << 11) | (bytes[offset + 4] << 3) | ((bytes[offset + 5] >> 5) & 0x07);
  if (sampleRate <= 0 || frameLength < 7 || offset + frameLength > bytes.byteLength) {
    return null;
  }
  const span = new FrameSpan();
  span.offset = offset;
  span.length = frameLength;
  span.durationSeconds = 1024 / sampleRate;
  return span;
}

export function chunkAac(bytes: Uint8Array): AudioChunk[] {
  const frames: FrameSpan[] = [];
  let offset = skipId3v2(bytes);
  while (offset + 7 <= bytes.byteLength) {
    const frame = aacFrameAt(bytes, offset);
    if (frame === null) {
      offset++;
      continue;
    }
    frames.push(frame);
    offset += frame.length;
  }
  if (frames.length === 0) {
    throw new Error('这段 AAC 读不出音频帧，可能文件已损坏，换一个文件再试。');
  }
  return groupFrames(bytes, frames);
}

function groupFrames(bytes: Uint8Array, frames: FrameSpan[]): AudioChunk[] {
  const chunks: AudioChunk[] = [];
  let start = 0;
  while (start < frames.length) {
    let end = start;
    let duration = 0;
    let size = 0;
    while (end < frames.length) {
      const next = frames[end];
      if (end > start &&
        (duration + next.durationSeconds > CHUNK_TARGET_SECONDS || size + next.length > CHUNK_TARGET_BYTES)) {
        break;
      }
      duration += next.durationSeconds;
      size += next.length;
      end++;
    }
    const from = frames[start].offset;
    const to = frames[end - 1].offset + frames[end - 1].length;
    const chunk = new AudioChunk();
    chunk.index = chunks.length;
    chunk.bytes = bytes.slice(from, to);
    chunk.durationSeconds = duration;
    chunks.push(chunk);
    start = end;
  }
  return chunks;
}

// 按扩展名分片；不可分片格式返回单片（调用方已做超限校验）。
export function chunkAudio(extension: string, bytes: Uint8Array): AudioChunk[] {
  if (extension === 'wav') {
    return chunkWav(bytes);
  }
  if (extension === 'mp3') {
    return chunkMp3(bytes);
  }
  if (extension === 'aac') {
    return chunkAac(bytes);
  }
  const chunk = new AudioChunk();
  chunk.index = 0;
  chunk.bytes = bytes;
  chunk.durationSeconds = -1;
  return [chunk];
}

function textAt(bytes: Uint8Array, offset: number, length: number): string {
  let text = '';
  for (let index = 0; index < length && offset + index < bytes.byteLength; index++) {
    text += String.fromCharCode(bytes[offset + index]);
  }
  return text;
}

function readUint16(bytes: Uint8Array, offset: number): number {
  return bytes[offset] | (bytes[offset + 1] << 8);
}

function readUint32(bytes: Uint8Array, offset: number): number {
  return (bytes[offset] | (bytes[offset + 1] << 8) | (bytes[offset + 2] << 16) |
    (bytes[offset + 3] << 24)) >>> 0;
}
