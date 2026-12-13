import { audio } from '@kit.AudioKit';

export class PhoneRecorder {
  private capturer?: audio.AudioCapturer;
  private chunks: Uint8Array[] = [];
  private startedAt = 0;

  async start(): Promise<void> {
    this.chunks = [];
    this.capturer = await audio.createAudioCapturer({
      streamInfo: {
        samplingRate: audio.AudioSamplingRate.SAMPLE_RATE_16000,
        channels: audio.AudioChannel.CHANNEL_1,
        sampleFormat: audio.AudioSampleFormat.SAMPLE_FORMAT_S16LE,
        encodingType: audio.AudioEncodingType.ENCODING_TYPE_RAW
      },
      capturerInfo: { source: audio.SourceType.SOURCE_TYPE_MIC, capturerFlags: 0 }
    });
    this.capturer.on('readData', (buffer: ArrayBuffer) => this.chunks.push(new Uint8Array(buffer.slice(0))));
    await this.capturer.start();
    this.startedAt = Date.now();
  }

  async stop(): Promise<RecordingCapture> {
    if (!this.capturer) {
      throw new Error('当前没有正在进行的录音');
    }
    await this.capturer.stop();
    await this.capturer.release();
    this.capturer = undefined;
    return { pcm: concat(this.chunks), durationMs: Date.now() - this.startedAt };
  }
}

export interface RecordingCapture {
  pcm: Uint8Array;
  durationMs: number;
}

function concat(chunks: Uint8Array[]): Uint8Array {
  const total = chunks.reduce((sum, chunk) => sum + chunk.byteLength, 0);
  const result = new Uint8Array(total);
  let offset = 0;
  chunks.forEach((chunk) => { result.set(chunk, offset); offset += chunk.byteLength; });
  return result;
}
