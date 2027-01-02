// 长录音分片（纯逻辑）：WAV 按 PCM 切片重封装，MP3/AAC 按帧边界切片，
// M4A（AAC in MP4）按样本表提取 AAC 样本、逐片封装为 ADTS AAC。
// 每片控制在 CHUNK_TARGET_SECONDS / CHUNK_TARGET_BYTES 内，逐片转写后按序合并。
import { CHUNK_TARGET_BYTES, CHUNK_TARGET_SECONDS } from './AudioImport';
import { encodeWav, PcmFormat } from './RecordingFormat';

export class AudioChunk {
  index: number = 0;
  bytes: Uint8Array = new Uint8Array(0);
  durationSeconds: number = 0;
  // 本片实际格式（分片重封装后可能与原文件扩展名不同）。
  extension: string = '';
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
    chunk.extension = 'wav';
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
  return groupFrames(bytes, frames, 'mp3');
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
  return groupFrames(bytes, frames, 'aac');
}

function groupFrames(bytes: Uint8Array, frames: FrameSpan[], extension: string): AudioChunk[] {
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
    chunk.extension = extension;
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
  if (extension === 'm4a') {
    return chunkM4a(bytes);
  }
  const chunk = new AudioChunk();
  chunk.index = 0;
  chunk.bytes = bytes;
  chunk.durationSeconds = -1;
  chunk.extension = extension;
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

// ---- M4A（AAC in MP4）样本提取 ----
// 手机录音的 M4A 是 MP4 容器 + AAC 样本。整段送转写会被服务端按
// 500 秒 / 50MB 拒；这里按 stbl 样本表定位每个 AAC 样本，
// 按 <480 秒且 <45MB 分组，逐片重封装成带明确时长的 .m4a 分片逐片转写
//（ADTS 无容器时长，服务端按码率估算可能高估越限，故不用）。
// 非 AAC 编码（如 ALAC）或分片 MP4（moof）解析不了，返回 null / 抛人话错误，
// 绝不把超限整段原样送出。

export class M4aInfo {
  durationSeconds: number = 0;
  sampleRate: number = 0;
  channels: number = 0;
  sampleCount: number = 0;
}

class Mp4Box {
  type: string = '';
  start: number = 0; // box 头起始
  contentStart: number = 0;
  end: number = 0; // 不含
}

class M4aTrack {
  timescale: number = 0;
  durationUnits: number = 0;
  sampleRate: number = 0;
  channels: number = 0;
  profile: number = 1; // ADTS profile：AAC LC=1
  samplingIndex: number = 4; // 44100
  frameSeconds: number = 0; // 每帧真实秒数（HE-AAC/SBR 一帧输出 2048 样本）
  sampleSizes: number[] = [];
  sampleDurations: number[] = []; // 每样本时长（timescale 单位）
  chunkOffsets: number[] = [];
  samplesPerChunk: number[] = []; // 与 chunkOffsets 等长
  stsdEntry: Uint8Array = new Uint8Array(0); // 原 mp4a 样本条目，分片重封装时原样带上
  hdlrBox: Uint8Array = new Uint8Array(0);
  ftypBox: Uint8Array = new Uint8Array(0);
}

function readUint32BE(bytes: Uint8Array, offset: number): number {
  return ((bytes[offset] << 24) | (bytes[offset + 1] << 16) |
    (bytes[offset + 2] << 8) | bytes[offset + 3]) >>> 0;
}

function readUint16BE(bytes: Uint8Array, offset: number): number {
  return (bytes[offset] << 8) | bytes[offset + 1];
}

// 枚举 [start,end) 内的子 box；结构不合法时停在坏 box 前。
function childBoxes(bytes: Uint8Array, start: number, end: number): Mp4Box[] {
  const boxes: Mp4Box[] = [];
  let offset = start;
  while (offset + 8 <= end && offset + 8 <= bytes.byteLength) {
    let size = readUint32BE(bytes, offset);
    const type = textAt(bytes, offset + 4, 4);
    let header = 8;
    if (size === 1) {
      if (offset + 16 > bytes.byteLength) {
        break;
      }
      const high = readUint32BE(bytes, offset + 8);
      const low = readUint32BE(bytes, offset + 12);
      size = high * 4294967296 + low;
      header = 16;
    } else if (size === 0) {
      size = end - offset;
    }
    if (size < header || offset + size > end) {
      break;
    }
    const box = new Mp4Box();
    box.type = type;
    box.start = offset;
    box.contentStart = offset + header;
    box.end = offset + size;
    boxes.push(box);
    offset += size;
  }
  return boxes;
}

function findBox(boxes: Mp4Box[], type: string): Mp4Box | null {
  for (let index = 0; index < boxes.length; index++) {
    if (boxes[index].type === type) {
      return boxes[index];
    }
  }
  return null;
}

// 在 esds 里找 AudioSpecificConfig（descriptor tag 0x05）。
function audioSpecificConfig(bytes: Uint8Array, start: number, end: number): Uint8Array | null {
  let offset = start + 4; // version/flags
  while (offset < end) {
    const tag = bytes[offset];
    offset++;
    let length = 0;
    let lengthBytes = 0;
    while (offset < end && lengthBytes < 4) {
      const value = bytes[offset];
      offset++;
      lengthBytes++;
      length = (length << 7) | (value & 0x7f);
      if ((value & 0x80) === 0) {
        break;
      }
    }
    if (offset + length > end) {
      return null;
    }
    if (tag === 0x05) {
      return bytes.slice(offset, offset + length);
    }
    if (tag === 0x03) {
      // ES_Descriptor：ES_ID(2) + flags(1)，按 flags 跳过可选字段后继续读子 descriptor。
      if (length < 3) {
        return null;
      }
      const flags = bytes[offset + 2];
      let inner = offset + 3;
      if ((flags & 0x80) !== 0) {
        inner += 2;
      }
      if ((flags & 0x40) !== 0) {
        inner += 1 + bytes[inner];
      }
      if ((flags & 0x20) !== 0) {
        inner += 2;
      }
      offset = inner;
      continue;
    }
    if (tag === 0x04) {
      // DecoderConfigDescriptor 固定 13 字节，其后是子 descriptor。
      if (length < 13) {
        return null;
      }
      offset += 13;
      continue;
    }
    offset += length;
  }
  return null;
}

class BitReader {
  private readonly bytes: Uint8Array;
  private position: number = 0;
  constructor(bytes: Uint8Array) {
    this.bytes = bytes;
  }
  read(count: number): number {
    let value = 0;
    for (let index = 0; index < count; index++) {
      const byteIndex = Math.floor(this.position / 8);
      if (byteIndex >= this.bytes.byteLength) {
        return value << (count - index);
      }
      const bit = (this.bytes[byteIndex] >> (7 - (this.position % 8))) & 0x01;
      value = (value << 1) | bit;
      this.position++;
    }
    return value;
  }
}

// 解析音频轨样本表。bytes 可以是完整文件，也可以只是 moov box（导入校验用，
// 此时样本数据不在其中，只取时长/编码信息）。不是 AAC 音频轨返回 null。
function parseM4aTrack(bytes: Uint8Array): M4aTrack | null {
  const top = childBoxes(bytes, 0, bytes.byteLength);
  const moov = findBox(top, 'moov');
  const ftyp = findBox(top, 'ftyp');
  if (moov === null) {
    return null;
  }
  const traks = childBoxes(bytes, moov.contentStart, moov.end);
  for (let trakIndex = 0; trakIndex < traks.length; trakIndex++) {
    if (traks[trakIndex].type !== 'trak') {
      continue;
    }
    const track = parseTrak(bytes, traks[trakIndex]);
    if (track !== null) {
      if (ftyp !== null) {
        track.ftypBox = bytes.slice(ftyp.start, ftyp.end);
      }
      return track;
    }
  }
  return null;
}

function parseTrak(bytes: Uint8Array, trak: Mp4Box): M4aTrack | null {
  const mdia = findBox(childBoxes(bytes, trak.contentStart, trak.end), 'mdia');
  if (mdia === null) {
    return null;
  }
  const mdiaChildren = childBoxes(bytes, mdia.contentStart, mdia.end);
  const track = new M4aTrack();
  const mdhd = findBox(mdiaChildren, 'mdhd');
  if (mdhd !== null && mdhd.contentStart + 4 <= mdhd.end) {
    const version = bytes[mdhd.contentStart];
    if (version === 1 && mdhd.contentStart + 32 <= mdhd.end) {
      track.timescale = readUint32BE(bytes, mdhd.contentStart + 20);
      track.durationUnits = readUint32BE(bytes, mdhd.contentStart + 24) * 4294967296 +
        readUint32BE(bytes, mdhd.contentStart + 28);
    } else if (version === 0 && mdhd.contentStart + 20 <= mdhd.end) {
      track.timescale = readUint32BE(bytes, mdhd.contentStart + 12);
      track.durationUnits = readUint32BE(bytes, mdhd.contentStart + 16);
    }
  }
  const hdlr = findBox(mdiaChildren, 'hdlr');
  if (hdlr !== null) {
    track.hdlrBox = bytes.slice(hdlr.start, hdlr.end);
  }
  const minf = findBox(mdiaChildren, 'minf');
  if (minf === null) {
    return null;
  }
  const stbl = findBox(childBoxes(bytes, minf.contentStart, minf.end), 'stbl');
  if (stbl === null) {
    return null;
  }
  const tables = childBoxes(bytes, stbl.contentStart, stbl.end);
  if (!parseStsd(bytes, tables, track)) {
    return null;
  }
  if (!parseStts(bytes, tables, track) || !parseStsz(bytes, tables, track) ||
    !parseChunkOffsets(bytes, tables, track)) {
    return null;
  }
  if (track.sampleSizes.length === 0 || track.sampleDurations.length !== track.sampleSizes.length) {
    return null;
  }
  if (track.timescale <= 0) {
    track.timescale = track.sampleRate;
  }
  return track.timescale > 0 ? track : null;
}

function parseStsd(bytes: Uint8Array, tables: Mp4Box[], track: M4aTrack): boolean {
  const stsd = findBox(tables, 'stsd');
  if (stsd === null || stsd.contentStart + 8 > stsd.end) {
    return false;
  }
  const entries = childBoxes(bytes, stsd.contentStart + 8, stsd.end);
  if (entries.length === 0 || entries[0].type !== 'mp4a') {
    return false; // 不是 AAC 音频样本条目（如 ALAC 的 alac、视频轨）
  }
  const entry = entries[0];
  track.stsdEntry = bytes.slice(entry.start, entry.end);
  // AudioSampleEntry v0：保留(6)+dataRef(2)+保留(8)+声道(2)+位深(2)+保留(4)+采样率(4,16.16)
  if (entry.contentStart + 28 <= entry.end) {
    track.channels = readUint16BE(bytes, entry.contentStart + 16);
    track.sampleRate = readUint32BE(bytes, entry.contentStart + 24) >> 16;
  }
  const entryRate = track.sampleRate;
  const entryChildren = childBoxes(bytes, entry.contentStart + 28, entry.end);
  const esds = findBox(entryChildren, 'esds');
  if (esds !== null) {
    const asc = audioSpecificConfig(bytes, esds.contentStart, esds.end);
    if (asc !== null && asc.byteLength >= 2) {
      const reader = new BitReader(asc);
      let objectType = reader.read(5);
      if (objectType === 31) {
        objectType = 32 + reader.read(6);
      }
      const samplingIndex = reader.read(4);
      if (samplingIndex === 15) {
        track.sampleRate = reader.read(24);
        track.samplingIndex = samplingIndexForRate(track.sampleRate);
      } else {
        track.samplingIndex = samplingIndex;
        if (samplingIndex < AAC_SAMPLE_RATES.length && AAC_SAMPLE_RATES[samplingIndex] > 0) {
          track.sampleRate = AAC_SAMPLE_RATES[samplingIndex];
        }
      }
      const channelConfig = reader.read(4);
      if (channelConfig > 0) {
        track.channels = channelConfig;
      }
      // HE-AAC/SBR：一帧输出 2048 样本。显式 SBR（objectType 5/29）ASC
      // 后面跟扩展采样率（输出率）；隐式 SBR 的 mp4a 条目采样率是
      // ASC 输出率的一半。mdhd/stts/mvhd 可能按输出率写 1024，
      // 算出来只有真实时长一半（真机 45 分钟显示 21 分钟、只切 3 片），
      // 故按帧真实秒数兜底校准。
      if (objectType === 5 || objectType === 29) {
        const extIndex = reader.read(4);
        let outputRate = track.sampleRate * 2;
        if (extIndex === 15) {
          outputRate = reader.read(24);
        } else if (extIndex < AAC_SAMPLE_RATES.length && AAC_SAMPLE_RATES[extIndex] > 0) {
          outputRate = AAC_SAMPLE_RATES[extIndex];
        }
        if (outputRate > 0) {
          track.frameSeconds = 2048 / outputRate;
        }
      } else if (entryRate > 0 && track.sampleRate === entryRate * 2) {
        track.frameSeconds = 2048 / track.sampleRate;
      } else if (track.sampleRate > 0) {
        track.frameSeconds = 1024 / track.sampleRate;
      }
      // ADTS profile = objectType-1；HE-AAC(SBR=5/PS=29) 在 ADTS 里按 LC 标，
      // 解码端靠隐式 SBR 识别。无法用 ADTS 表达的类型直接判不可分片。
      if (objectType === 5 || objectType === 29) {
        track.profile = 1;
      } else if (objectType >= 1 && objectType <= 4) {
        track.profile = objectType - 1;
      } else {
        return false;
      }
    }
  }
  if (track.sampleRate <= 0 || track.channels <= 0) {
    return false;
  }
  if (track.samplingIndex < 0 || track.samplingIndex >= AAC_SAMPLE_RATES.length ||
    AAC_SAMPLE_RATES[track.samplingIndex] <= 0) {
    track.samplingIndex = samplingIndexForRate(track.sampleRate);
  }
  return track.samplingIndex >= 0;
}

function samplingIndexForRate(sampleRate: number): number {
  for (let index = 0; index < AAC_SAMPLE_RATES.length; index++) {
    if (AAC_SAMPLE_RATES[index] === sampleRate) {
      return index;
    }
  }
  return -1;
}

function parseStts(bytes: Uint8Array, tables: Mp4Box[], track: M4aTrack): boolean {
  const stts = findBox(tables, 'stts');
  if (stts === null || stts.contentStart + 8 > stts.end) {
    return false;
  }
  const count = readUint32BE(bytes, stts.contentStart + 4);
  let offset = stts.contentStart + 8;
  for (let index = 0; index < count; index++) {
    if (offset + 8 > stts.end) {
      return false;
    }
    const sampleCount = readUint32BE(bytes, offset);
    const delta = readUint32BE(bytes, offset + 4);
    offset += 8;
    for (let sample = 0; sample < sampleCount; sample++) {
      track.sampleDurations.push(delta);
    }
  }
  return track.sampleDurations.length > 0;
}

function parseStsz(bytes: Uint8Array, tables: Mp4Box[], track: M4aTrack): boolean {
  const stsz = findBox(tables, 'stsz');
  if (stsz === null || stsz.contentStart + 12 > stsz.end) {
    return false;
  }
  const fixedSize = readUint32BE(bytes, stsz.contentStart + 4);
  const count = readUint32BE(bytes, stsz.contentStart + 8);
  let offset = stsz.contentStart + 12;
  for (let index = 0; index < count; index++) {
    if (fixedSize > 0) {
      track.sampleSizes.push(fixedSize);
    } else {
      if (offset + 4 > stsz.end) {
        return false;
      }
      track.sampleSizes.push(readUint32BE(bytes, offset));
      offset += 4;
    }
  }
  return track.sampleSizes.length > 0;
}

function parseChunkOffsets(bytes: Uint8Array, tables: Mp4Box[], track: M4aTrack): boolean {
  const stsc = findBox(tables, 'stsc');
  if (stsc === null || stsc.contentStart + 8 > stsc.end) {
    return false;
  }
  const stscCount = readUint32BE(bytes, stsc.contentStart + 4);
  const firstChunks: number[] = [];
  const perChunk: number[] = [];
  let offset = stsc.contentStart + 8;
  for (let index = 0; index < stscCount; index++) {
    if (offset + 12 > stsc.end) {
      return false;
    }
    firstChunks.push(readUint32BE(bytes, offset));
    perChunk.push(readUint32BE(bytes, offset + 4));
    offset += 12;
  }
  const stco = findBox(tables, 'stco');
  const co64 = findBox(tables, 'co64');
  const table = stco !== null ? stco : co64;
  if (table === null || table.contentStart + 8 > table.end) {
    return false;
  }
  const chunkCount = readUint32BE(bytes, table.contentStart + 4);
  offset = table.contentStart + 8;
  for (let chunk = 1; chunk <= chunkCount; chunk++) {
    if (stco !== null) {
      if (offset + 4 > table.end) {
        return false;
      }
      track.chunkOffsets.push(readUint32BE(bytes, offset));
      offset += 4;
    } else {
      if (offset + 8 > table.end) {
        return false;
      }
      track.chunkOffsets.push(readUint32BE(bytes, offset) * 4294967296 + readUint32BE(bytes, offset + 4));
      offset += 8;
    }
    let samples = 0;
    for (let index = 0; index < firstChunks.length; index++) {
      if (firstChunks[index] <= chunk) {
        samples = perChunk[index];
      }
    }
    track.samplesPerChunk.push(samples);
  }
  return track.chunkOffsets.length > 0;
}

export function m4aInfo(bytes: Uint8Array): M4aInfo | null {
  const track = parseM4aTrack(bytes);
  if (track === null) {
    return null;
  }
  const info = new M4aInfo();
  let units = 0;
  for (let index = 0; index < track.sampleDurations.length; index++) {
    units += track.sampleDurations[index];
  }
  // 样本表时长与容器 mvhd 时长取大者：HE-AAC/SBR 等编码的样本表
  // timescale 可能与实际帧时长差一倍（真机 45 分钟录音曾被算成一半、
  // 只切 3 片、每片实际约 900 秒），容器时长是服务端与播放器认的真值。
  const sampleSeconds = units / track.timescale;
  const containerSeconds = mp4DurationSeconds(bytes);
  const frameSeconds = track.frameSeconds > 0 ?
    track.frameSeconds * track.sampleSizes.length : 0;
  info.durationSeconds = Math.max(sampleSeconds, containerSeconds, frameSeconds);
  info.sampleRate = track.sampleRate;
  info.channels = track.channels;
  info.sampleCount = track.sampleSizes.length;
  return info;
}

// 时长（秒）；bytes 含 moov 时可算（完整文件或单独 moov box），否则 -1。
export function m4aDurationSeconds(bytes: Uint8Array): number {
  const info = m4aInfo(bytes);
  return info === null ? -1 : info.durationSeconds;
}

export function chunkM4a(bytes: Uint8Array): AudioChunk[] {
  const track = parseM4aTrack(bytes);
  if (track === null) {
    // 短录音原样送出没问题；超限又切不了时明确失败，绝不整段送 API 被拒。
    const containerSeconds = mp4DurationSeconds(bytes);
    if (bytes.byteLength <= CHUNK_TARGET_BYTES &&
      (containerSeconds < 0 || containerSeconds <= CHUNK_TARGET_SECONDS)) {
      const chunk = new AudioChunk();
      chunk.index = 0;
      chunk.bytes = bytes;
      chunk.durationSeconds = containerSeconds;
      chunk.extension = 'm4a';
      return [chunk];
    }
    throw new Error('这段 M4A 不是常见的 AAC 编码，长录音没法在应用内分片。' +
      '可以先转成 MP3、AAC 或 WAV 再导入。');
  }
  let totalUnits = 0;
  for (let index = 0; index < track.sampleDurations.length; index++) {
    totalUnits += track.sampleDurations[index];
  }
  const sampleSeconds = totalUnits / track.timescale;
  // 样本表时长与容器时长不一致时按容器校准每样本秒数再分组，
  // 否则每片实际时长可能远超 500 秒上限被服务端拒（真机 3 片即此因）。
  const containerSeconds = mp4DurationSeconds(bytes);
  const frameSeconds = track.frameSeconds > 0 ?
    track.frameSeconds * track.sampleSizes.length : 0;
  const effectiveSeconds = Math.max(containerSeconds, frameSeconds);
  const durationScale = effectiveSeconds > 0 && sampleSeconds > 0 &&
    (effectiveSeconds / sampleSeconds > 1.05 || effectiveSeconds / sampleSeconds < 0.95) ?
    effectiveSeconds / sampleSeconds : 1;
  const totalSeconds = sampleSeconds * durationScale;
  if (totalSeconds <= CHUNK_TARGET_SECONDS && bytes.byteLength <= CHUNK_TARGET_BYTES) {
    const chunk = new AudioChunk();
    chunk.index = 0;
    chunk.bytes = bytes;
    chunk.durationSeconds = totalSeconds;
    chunk.extension = 'm4a';
    return [chunk];
  }
  // 每个样本在文件中的偏移：按 chunk 顺序累加。
  const sampleOffsets: number[] = [];
  let sampleIndex = 0;
  for (let chunkIndex = 0; chunkIndex < track.chunkOffsets.length; chunkIndex++) {
    let offset = track.chunkOffsets[chunkIndex];
    for (let inChunk = 0; inChunk < track.samplesPerChunk[chunkIndex]; inChunk++) {
      if (sampleIndex >= track.sampleSizes.length) {
        break;
      }
      sampleOffsets.push(offset);
      offset += track.sampleSizes[sampleIndex];
      sampleIndex++;
    }
  }
  if (sampleOffsets.length !== track.sampleSizes.length) {
    throw new Error('这段 M4A 的样本表不完整，没法分片。可以先转成 MP3 或 AAC 再导入。');
  }
  const chunks: AudioChunk[] = [];
  let parts: Uint8Array[] = [];
  let partSizes: number[] = [];
  let partDurations: number[] = [];
  let partBytes = 0;
  let partSeconds = 0;
  const flush = (): void => {
    if (parts.length === 0) {
      return;
    }
    const chunk = new AudioChunk();
    chunk.index = chunks.length;
    chunk.bytes = buildM4aChunk(track, parts, partSizes, partDurations, durationScale);
    chunk.durationSeconds = partSeconds;
    chunk.extension = 'm4a';
    chunks.push(chunk);
    parts = [];
    partSizes = [];
    partDurations = [];
    partBytes = 0;
    partSeconds = 0;
  };
  for (let index = 0; index < track.sampleSizes.length; index++) {
    const size = track.sampleSizes[index];
    const offset = sampleOffsets[index];
    if (size <= 0 || offset < 0 || offset + size > bytes.byteLength) {
      throw new Error('这段 M4A 的音频样本损坏，没法分片。可以先转成 MP3 或 AAC 再导入。');
    }
    const seconds = track.sampleDurations[index] / track.timescale * durationScale;
    // 容器重封装有少量开销（样本表），大小留 1MB 边际。
    if (parts.length > 0 &&
      (partSeconds + seconds > CHUNK_TARGET_SECONDS ||
        partBytes + size > CHUNK_TARGET_BYTES - 1024 * 1024)) {
      flush();
    }
    parts.push(bytes.slice(offset, offset + size));
    partSizes.push(size);
    partDurations.push(track.sampleDurations[index]);
    partBytes += size;
    partSeconds += seconds;
  }
  flush();
  if (chunks.length === 0) {
    throw new Error('这段 M4A 里没有可转写的音频样本。');
  }
  return chunks;
}

// 容器级时长（mvhd），与编码无关；bytes 含 moov 时可算，否则 -1。
export function mp4DurationSeconds(bytes: Uint8Array): number {
  const moov = findBox(childBoxes(bytes, 0, bytes.byteLength), 'moov');
  if (moov === null) {
    return -1;
  }
  const mvhd = findBox(childBoxes(bytes, moov.contentStart, moov.end), 'mvhd');
  if (mvhd === null || mvhd.contentStart + 4 > mvhd.end) {
    return -1;
  }
  const version = bytes[mvhd.contentStart];
  let timescale = 0;
  let duration = 0;
  if (version === 1 && mvhd.contentStart + 32 <= mvhd.end) {
    timescale = readUint32BE(bytes, mvhd.contentStart + 20);
    duration = readUint32BE(bytes, mvhd.contentStart + 24) * 4294967296 +
      readUint32BE(bytes, mvhd.contentStart + 28);
  } else if (version === 0 && mvhd.contentStart + 20 <= mvhd.end) {
    timescale = readUint32BE(bytes, mvhd.contentStart + 12);
    duration = readUint32BE(bytes, mvhd.contentStart + 16);
  }
  return timescale > 0 ? duration / timescale : -1;
}

// ---- M4A 分片重封装 ----
// 把一片 AAC 样本装回最小 MP4 容器：ftyp + moov(样本表) + mdat(样本原样)。
// stsd 条目与 hdlr 沿用原文件，时长/样本表按本片重算，解码端读到的时长是真值。

function u32be(value: number): Uint8Array {
  const out = new Uint8Array(4);
  out[0] = (value >>> 24) & 0xff;
  out[1] = (value >>> 16) & 0xff;
  out[2] = (value >>> 8) & 0xff;
  out[3] = value & 0xff;
  return out;
}

function u16be(value: number): Uint8Array {
  const out = new Uint8Array(2);
  out[0] = (value >>> 8) & 0xff;
  out[1] = value & 0xff;
  return out;
}

function typeBytes(type: string): Uint8Array {
  const out = new Uint8Array(4);
  for (let index = 0; index < 4; index++) {
    out[index] = type.charCodeAt(index) & 0xff;
  }
  return out;
}

function concatParts(parts: Uint8Array[]): Uint8Array {
  let total = 0;
  for (let index = 0; index < parts.length; index++) {
    total += parts[index].byteLength;
  }
  const out = new Uint8Array(total);
  let at = 0;
  for (let index = 0; index < parts.length; index++) {
    out.set(parts[index], at);
    at += parts[index].byteLength;
  }
  return out;
}

function makeBox(type: string, payload: Uint8Array): Uint8Array {
  return concatParts([u32be(8 + payload.byteLength), typeBytes(type), payload]);
}

function fullBox(type: string, versionFlags: number, payload: Uint8Array): Uint8Array {
  return makeBox(type, concatParts([u32be(versionFlags), payload]));
}

function identityMatrix(): Uint8Array {
  return concatParts([
    u32be(0x00010000), u32be(0), u32be(0),
    u32be(0), u32be(0x00010000), u32be(0),
    u32be(0), u32be(0), u32be(0x40000000)
  ]);
}

function buildM4aChunk(track: M4aTrack, samples: Uint8Array[],
  sizes: number[], durations: number[], durationScale: number = 1): Uint8Array {
  let durationUnits = 0;
  for (let index = 0; index < durations.length; index++) {
    durationUnits += durations[index];
  }
  const durationMs = Math.round(durationUnits * 1000 / track.timescale * durationScale);
  const ftyp = track.ftypBox.byteLength > 0 ? track.ftypBox :
    makeBox('ftyp', concatParts([typeBytes('M4A '), u32be(0),
      typeBytes('M4A '), typeBytes('mp42'), typeBytes('isom')]));
  // stts：把连续相同 delta 压成 run。
  const sttsRuns: Uint8Array[] = [];
  let runCount = 0;
  let runDelta = -1;
  let runTotal = 0;
  for (let index = 0; index <= durations.length; index++) {
    const delta = index < durations.length ? durations[index] : -1;
    if (delta === runDelta) {
      runCount++;
    } else {
      if (runDelta >= 0) {
        sttsRuns.push(u32be(runCount));
        sttsRuns.push(u32be(runDelta));
        runTotal++;
      }
      runDelta = delta;
      runCount = 1;
    }
  }
  const stts = fullBox('stts', 0, concatParts([u32be(runTotal)].concat(sttsRuns)));
  const stszParts: Uint8Array[] = [u32be(0), u32be(sizes.length)];
  for (let index = 0; index < sizes.length; index++) {
    stszParts.push(u32be(sizes[index]));
  }
  const stblWithOffset = (mdatOffset: number): Uint8Array => {
    const stsd = fullBox('stsd', 0, concatParts([u32be(1), track.stsdEntry]));
    const stsc = fullBox('stsc', 0, concatParts([u32be(1), u32be(1), u32be(sizes.length), u32be(1)]));
    const stsz = fullBox('stsz', 0, concatParts(stszParts));
    const stco = fullBox('stco', 0, concatParts([u32be(1), u32be(mdatOffset)]));
    return makeBox('stbl', concatParts([stsd, stts, stsc, stsz, stco]));
  };
  const hdlr = track.hdlrBox.byteLength > 0 ? track.hdlrBox :
    fullBox('hdlr', 0, concatParts([u32be(0), typeBytes('soun'),
      u32be(0), u32be(0), u32be(0), new Uint8Array([0])]));
  const dinf = makeBox('dinf', fullBox('dref', 0, concatParts([u32be(1),
    fullBox('url ', 1, new Uint8Array(0))])));
  const smhd = fullBox('smhd', 0, concatParts([u16be(0), u16be(0)]));
  const mdhd = fullBox('mdhd', 0, concatParts([
    u32be(0), u32be(0), u32be(track.timescale), u32be(durationUnits),
    u16be(0x55c4), u16be(0)]));
  const mvhd = fullBox('mvhd', 0, concatParts([
    u32be(0), u32be(0), u32be(1000), u32be(durationMs),
    u32be(0x00010000), u16be(0x0100), u16be(0), u32be(0), u32be(0),
    identityMatrix(), u32be(0), u32be(0), u32be(0), u32be(0), u32be(0), u32be(0),
    u32be(2)]));
  const tkhd = fullBox('tkhd', 7, concatParts([
    u32be(0), u32be(0), u32be(1), u32be(0), u32be(durationMs),
    u32be(0), u32be(0), u16be(0), u16be(0), u16be(0x0100), u16be(0),
    identityMatrix(), u32be(0), u32be(0)]));
  const moovWithOffset = (mdatOffset: number): Uint8Array => {
    const minf = makeBox('minf', concatParts([smhd, dinf, stblWithOffset(mdatOffset)]));
    const mdia = makeBox('mdia', concatParts([mdhd, hdlr, minf]));
    const trak = makeBox('trak', concatParts([tkhd, mdia]));
    return makeBox('moov', concatParts([mvhd, trak]));
  };
  // moov 大小与 stco 取值无关（固定 4 字节），先量一遍再填真偏移。
  const moovSize = moovWithOffset(0).byteLength;
  const mdatOffset = ftyp.byteLength + moovSize + 8;
  const mdat = makeBox('mdat', concatParts(samples));
  return concatParts([ftyp, moovWithOffset(mdatOffset), mdat]);
}
