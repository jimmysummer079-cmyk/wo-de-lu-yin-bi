import { describe, it, expect } from '@ohos/hypium';
import { decodeWav, encodeWav } from '../../../main/ets/common/RecordingFormat';
import { buildSummaryRequest, readSummary } from '../../../main/ets/common/SummaryProtocol';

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
  });
}
