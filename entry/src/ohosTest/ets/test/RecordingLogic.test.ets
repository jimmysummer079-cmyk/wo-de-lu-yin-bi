import { describe, it, expect } from '@ohos/hypium';
import { decodeWav, encodeWav } from '../../../main/ets/common/RecordingFormat';
import { buildSummaryRequest, readSummary } from '../../../main/ets/common/SummaryProtocol';
import { checkImport, detectAudioFormat } from '../../../main/ets/common/AudioImport';
import { chunkAac, chunkMp3, chunkWav, wavDurationSeconds } from '../../../main/ets/common/AudioChunking';
import { classifyTranscribeError, mergeTranscripts, newTask, recoverTask, shouldAutoRetry } from '../../../main/ets/common/TranscriptionTask';

export default function recordingLogicTest() {
  describe('recordingLogic', () => {
    it('roundTripsPcmInsideWav', 0, () => {
      const pcm = new Uint8Array([1, 2, 3, 4]);
      const decoded = decodeWav(encodeWav(pcm, { sampleRate: 16000, channels: 1, bitsPerSample: 16 }));
      expect(Array.from(decoded)).assertDeepEquals([1, 2, 3, 4]);
    });

    it('buildsAndReadsSummary', 0, () => {
      const request = buildSummaryRequest('今天讨论了鸿蒙录音', 'demo-model');
      expect(request.model).assertEqual('demo-model');
      expect(request.messages[1].content).assertEqual('今天讨论了鸿蒙录音');
      expect(readSummary('{"choices":[{"message":{"content":"标题：录音"}}]}')).assertEqual('标题：录音');
    });

    it('detectsImportFormatsByHeader', 0, () => {
      expect(detectAudioFormat(headOf('ID3\x04\x00\x00\x00\x00\x00\x00\x00\x00'))?.extension).assertEqual('mp3');
      expect(detectAudioFormat(new Uint8Array([0xff, 0xf1, 0x50, 0x80, 0x02, 0xdf, 0xfc, 0, 0, 0, 0, 0]))?.extension)
        .assertEqual('aac');
      expect(detectAudioFormat(headOf('FORM\x00\x00\x00\x00AIFF'))?.extension).assertEqual('aiff');
      expect(detectAudioFormat(headOf('#!AMR\n\x00\x00\x00\x00\x00\x00'))).assertNull();
      const rejected = checkImport(2048, headOf('#!AMR\n\x00\x00\x00\x00\x00\x00'), -1);
      expect(rejected.ok).assertFalse();
      expect(rejected.message.includes('MP3')).assertTrue();
    });

    it('chunksLongWavWithinLimits', 0, () => {
      // 16kHz 单声道 16bit：每秒 32000 字节，造 1000 秒。
      const pcm = new Uint8Array(32000 * 1000);
      const wav = encodeWav(pcm, { sampleRate: 16000, channels: 1, bitsPerSample: 16 });
      expect(Math.round(wavDurationSeconds(wav))).assertEqual(1000);
      const chunks = chunkWav(wav);
      expect(chunks.length).assertEqual(3);
      for (let index = 0; index < chunks.length; index++) {
        expect(chunks[index].durationSeconds <= 480).assertTrue();
        expect(chunks[index].bytes.byteLength <= 45 * 1024 * 1024).assertTrue();
      }
    });

    it('chunksMp3AndAacByFrames', 0, () => {
      const mp3 = concatBytes(mp3Frame(), 20000); // 每帧约 26ms，共约 522 秒
      const mp3Chunks = chunkMp3(mp3);
      expect(mp3Chunks.length >= 2).assertTrue();
      expect(mp3Chunks[0].durationSeconds <= 480).assertTrue();
      const aac = concatBytes(aacFrame(), 20000); // 44.1kHz 每帧约 23ms
      const aacChunks = chunkAac(aac);
      expect(aacChunks.length >= 1).assertTrue();
      expect(aacChunks[0].durationSeconds <= 480).assertTrue();
    });

    it('taskQueueRetryAndMerge', 0, () => {
      const task = newTask('rec-1', 2, '2026-12-31T00:00:00.000Z');
      task.status = 'running';
      task.chunks[0].status = 'done';
      task.chunks[0].transcript = '第一段';
      task.chunks[1].status = 'running';
      task.chunks[1].transcript = '第二段';
      recoverTask(task);
      expect(task.status).assertEqual('queued');
      expect(task.chunks[1].status).assertEqual('pending');
      expect(mergeTranscripts(task)).assertEqual('第一段\n第二段');
      expect(shouldAutoRetry(1, true)).assertTrue();
      expect(shouldAutoRetry(4, true)).assertFalse();
      expect(classifyTranscribeError(0, '').retryable).assertTrue();
      expect(classifyTranscribeError(401, '').retryable).assertFalse();
      expect(classifyTranscribeError(413, '').message.includes('50MB')).assertTrue();
    });

    it('wavDurationUsesDeclaredDataSize', 0, () => {
      const wav = encodeWav(new Uint8Array(32000 * 1000),
        { sampleRate: 16000, channels: 1, bitsPerSample: 16 });
      // 只读 1MB 文件头时时长仍应是 1000 秒，不是按截断数据算的约 32 秒。
      expect(Math.round(wavDurationSeconds(wav.slice(0, 1048576)))).assertEqual(1000);
    });

    it('importRejectsNonPcmWavAndNonLayer3Mp3', 0, () => {
      const floatWav = encodeWav(new Uint8Array(4096),
        { sampleRate: 16000, channels: 1, bitsPerSample: 16 });
      floatWav[20] = 3; // fmt audioFormat=3（IEEE float）
      const wavCheck = checkImport(floatWav.byteLength, floatWav, 1);
      expect(wavCheck.ok).assertFalse();
      expect(wavCheck.message.includes('PCM')).assertTrue();
      const layer2 = new Uint8Array(2048);
      layer2[0] = 0xff;
      layer2[1] = 0xfd; // MPEG1 Layer II
      layer2[2] = 0x90;
      const mp3Check = checkImport(layer2.byteLength, layer2, -1);
      expect(mp3Check.ok).assertFalse();
      expect(mp3Check.message.includes('Layer III')).assertTrue();
      const tooBig = checkImport(129 * 1024 * 1024, floatWav, -1);
      expect(tooBig.ok).assertFalse();
      expect(tooBig.message.includes('128')).assertTrue();
    });
  });
}

function headOf(text: string): Uint8Array {
  const bytes = new Uint8Array(Math.max(12, text.length));
  for (let index = 0; index < text.length; index++) {
    bytes[index] = text.charCodeAt(index) & 0xff;
  }
  return bytes;
}

function mp3Frame(): Uint8Array {
  // MPEG1 Layer III 128kbps 44.1kHz：帧长 417 字节。
  const frame = new Uint8Array(417);
  frame[0] = 0xff;
  frame[1] = 0xfb;
  frame[2] = 0x90;
  frame[3] = 0x00;
  return frame;
}

function aacFrame(): Uint8Array {
  // ADTS AAC LC 44.1kHz，帧长 200 字节。
  const frame = new Uint8Array(200);
  frame[0] = 0xff;
  frame[1] = 0xf1;
  frame[2] = 0x50;
  frame[3] = 0x80;
  frame[4] = 0x19;
  frame[5] = 0x1f;
  frame[6] = 0xfc;
  return frame;
}

function concatBytes(frame: Uint8Array, count: number): Uint8Array {
  const out = new Uint8Array(frame.byteLength * count);
  for (let index = 0; index < count; index++) {
    out.set(frame, index * frame.byteLength);
  }
  return out;
}
