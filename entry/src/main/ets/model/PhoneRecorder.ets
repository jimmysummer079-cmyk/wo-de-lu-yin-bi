import { audio } from '@kit.AudioKit';
import { accumulatedElapsedMs, normalizeMarkers } from '../common/Playback';

// 手机录音：16kHz 单声道 PCM，支持暂停/继续与关键点标记。
// 时长按累计段计算，暂停期间不计时，标记点记累计时长位置。
export class PhoneRecorder {
  private capturer?: audio.AudioCapturer;
  private chunks: Uint8Array[] = [];
  private accumulatedMs: number = 0;
  private segmentStartedAt: number = 0;
  private markers: number[] = [];
  paused: boolean = false;

  async start(): Promise<void> {
    this.chunks = [];
    this.accumulatedMs = 0;
    this.markers = [];
    this.paused = false;
    this.capturer = await audio.createAudioCapturer({
      streamInfo: {
        samplingRate: audio.AudioSamplingRate.SAMPLE_RATE_16000,
        channels: audio.AudioChannel.CHANNEL_1,
        sampleFormat: audio.AudioSampleFormat.SAMPLE_FORMAT_S16LE,
        encodingType: audio.AudioEncodingType.ENCODING_TYPE_RAW
      },
      capturerInfo: { source: audio.SourceType.SOURCE_TYPE_MIC, capturerFlags: 0 }
    });
    this.capturer.on('readData', (buffer: ArrayBuffer) => {
      if (!this.paused) {
        this.chunks.push(new Uint8Array(buffer.slice(0)));
      }
    });
    await this.capturer.start();
    this.segmentStartedAt = Date.now();
  }

  async pause(): Promise<void> {
    if (!this.capturer || this.paused) {
      return;
    }
    // AudioCapturer 无 pause：暂停期间丢弃采样（readData 已按 paused 过滤），时长不累计。
    this.accumulatedMs = this.elapsedMs();
    this.paused = true;
  }

  async resume(): Promise<void> {
    if (!this.capturer || !this.paused) {
      return;
    }
    this.segmentStartedAt = Date.now();
    this.paused = false;
  }

  elapsedMs(): number {
    return accumulatedElapsedMs(this.accumulatedMs, this.segmentStartedAt, Date.now(), this.paused);
  }

  // 在当前累计时长处打标记，返回归一化后的标记列表。
  mark(): number[] {
    this.markers = normalizeMarkers(this.markers.concat([this.elapsedMs()]), 0);
    return this.markers;
  }

  markerCount(): number {
    return this.markers.length;
  }

  async stop(): Promise<RecordingCapture> {
    if (!this.capturer) {
      throw new Error('当前没有正在进行的录音');
    }
    const durationMs = this.elapsedMs();
    await this.capturer.stop();
    await this.capturer.release();
    this.capturer = undefined;
    this.paused = false;
    return {
      pcm: concat(this.chunks),
      durationMs: durationMs,
      markersMs: normalizeMarkers(this.markers, durationMs)
    };
  }
}

export interface RecordingCapture {
  pcm: Uint8Array;
  durationMs: number;
  markersMs: number[];
}

function concat(chunks: Uint8Array[]): Uint8Array {
  const total = chunks.reduce((sum, chunk) => sum + chunk.byteLength, 0);
  const result = new Uint8Array(total);
  let offset = 0;
  chunks.forEach((chunk) => { result.set(chunk, offset); offset += chunk.byteLength; });
  return result;
}
