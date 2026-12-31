import { detectAudioFormat, supportedFormatLabels } from './AudioImport';

export interface PcmFormat {
  sampleRate: number;
  channels: number;
  bitsPerSample: number;
}

export function encodeWav(pcm: Uint8Array, format: PcmFormat): Uint8Array {
  const header = new ArrayBuffer(44);
  const view = new DataView(header);
  const blockAlign = format.channels * format.bitsPerSample / 8;
  const byteRate = format.sampleRate * blockAlign;
  writeText(view, 0, 'RIFF');
  view.setUint32(4, 36 + pcm.byteLength, true);
  writeText(view, 8, 'WAVE');
  writeText(view, 12, 'fmt ');
  view.setUint32(16, 16, true);
  view.setUint16(20, 1, true);
  view.setUint16(22, format.channels, true);
  view.setUint32(24, format.sampleRate, true);
  view.setUint32(28, byteRate, true);
  view.setUint16(32, blockAlign, true);
  view.setUint16(34, format.bitsPerSample, true);
  writeText(view, 36, 'data');
  view.setUint32(40, pcm.byteLength, true);
  const result = new Uint8Array(44 + pcm.byteLength);
  result.set(new Uint8Array(header), 0);
  result.set(pcm, 44);
  return result;
}

export function audioExtension(bytes: Uint8Array): string {
  const format = detectAudioFormat(bytes);
  if (format === null) {
    throw new Error(`认不出这个文件的格式。目前支持 ${supportedFormatLabels()}。` +
      '如果是 AMR、MP4 视频等格式，请先转成 MP3 或 M4A 再导入。');
  }
  return format.extension;
}

export function decodeWav(bytes: Uint8Array): Uint8Array {
  if (bytes.byteLength < 44 || readText(bytes, 0, 4) !== 'RIFF' || readText(bytes, 8, 4) !== 'WAVE') {
    throw new Error('不是可识别的 WAV 文件');
  }
  let offset = 12;
  while (offset + 8 <= bytes.byteLength) {
    const id = readText(bytes, offset, 4);
    const size = readUint32(bytes, offset + 4);
    if (id === 'data') {
      return bytes.slice(offset + 8, offset + 8 + size);
    }
    offset += 8 + size + (size % 2);
  }
  throw new Error('WAV 中没有音频数据');
}

function writeText(view: DataView, offset: number, value: string): void {
  for (let index = 0; index < value.length; index++) {
    view.setUint8(offset + index, value.charCodeAt(index));
  }
}

function readText(bytes: Uint8Array, offset: number, length: number): string {
  return String.fromCharCode(...Array.from(bytes.slice(offset, offset + length)));
}

function readUint32(bytes: Uint8Array, offset: number): number {
  return bytes[offset] | (bytes[offset + 1] << 8) | (bytes[offset + 2] << 16) | (bytes[offset + 3] << 24);
}
