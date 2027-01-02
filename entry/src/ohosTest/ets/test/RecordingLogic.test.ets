import { describe, it, expect } from '@ohos/hypium';
import { decodeWav, encodeWav } from '../../../main/ets/common/RecordingFormat';
import { buildSummaryRequest, normalizeNoteFields, parseNoteSummary, readSummary } from '../../../main/ets/common/SummaryProtocol';
import { NoteSection, OrganizableNote, TodoItem, cleanFillers, clearFolderFromNotes, dailyReview, defaultTemplateId, filterNotes, toggleTodo } from '../../../main/ets/common/NoteOrganization';
import { checkImport, detectAudioFormat } from '../../../main/ets/common/AudioImport';
import { chunkAac, chunkM4a, chunkMp3, chunkWav, m4aDurationSeconds, wavDurationSeconds } from '../../../main/ets/common/AudioChunking';
import { classifyTranscribeError, mergeSegments, mergeTranscripts, newTask, recoverTask, retryDelayMs, shouldAutoRetry } from '../../../main/ets/common/TranscriptionTask';
import { activeSegmentIndex, applyHotwords, buildChapters, editSegmentText, formatTimestamp, parseHotwords, renameSpeaker, segmentsFromText, segmentsToText } from '../../../main/ets/common/Transcript';
import { readTranscriptResult } from '../../../main/ets/common/SummaryProtocol';
import { buildMarkdown, buildPlainText, exportFileName, quickNoteTitle } from '../../../main/ets/common/NoteExport';
import { accumulatedElapsedMs, addMarker, clampSeek, nextSpeed, normalizeMarkers } from '../../../main/ets/common/Playback';
import { BackupEntry, Sha256, buildManifest, isExcludedFromBackup, quarantineName, sha256Hex, verifyManifest } from '../../../main/ets/common/DataSafety';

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

    it('chunksLongM4aBySampleTable', 0, () => {
      // 30000 个 AAC 样本，每样本 1024/44100 秒，共约 696 秒，须切 2 片。
      const m4a = syntheticM4a(30000, 100);
      expect(Math.round(m4aDurationSeconds(m4a))).assertEqual(696);
      const chunks = chunkM4a(m4a);
      expect(chunks.length).assertEqual(2);
      for (let index = 0; index < chunks.length; index++) {
        expect(chunks[index].extension).assertEqual('m4a');
        expect(chunks[index].durationSeconds <= 480).assertTrue();
        expect(chunks[index].bytes.byteLength <= 45 * 1024 * 1024).assertTrue();
        // 分片是完整 MP4 容器（ftyp 开头），且能再被解析出时长。
        expect(Math.round(m4aDurationSeconds(chunks[index].bytes)))
          .assertEqual(Math.round(chunks[index].durationSeconds));
      }
      // 短 M4A 原样单片，不重封装。
      const short = syntheticM4a(100, 100);
      const shortChunks = chunkM4a(short);
      expect(shortChunks.length).assertEqual(1);
      expect(shortChunks[0].bytes.byteLength).assertEqual(short.byteLength);
      // 样本表时长只有容器一半（HE-AAC/SBR 真机形态）：按容器时长分组，
      // 696 秒样本表 / 1392 秒容器须切 3 片，每片实际不超过 480 秒。
      const sbr = syntheticM4a(30000, 100, 2);
      expect(Math.round(m4aDurationSeconds(sbr))).assertEqual(1393);
      const sbrChunks = chunkM4a(sbr);
      expect(sbrChunks.length).assertEqual(3);
      for (let index = 0; index < sbrChunks.length; index++) {
        expect(sbrChunks[index].durationSeconds <= 480).assertTrue();
      }
      // 长 M4A 导入放行并提示分片（此前整段送 API 被 500 秒/50MB 拒）。
      const head = new Uint8Array(64);
      head.set([0, 0, 0, 24], 0);
      head.set([102, 116, 121, 112, 77, 52, 65, 32], 4); // ftyp + 'M4A '
      const check = checkImport(79743389, head, 2693.7);
      expect(check.ok).assertTrue();
      expect(check.needsChunking).assertTrue();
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
      // 429 限流：退避 30 秒起翻倍、尊重 Retry-After、重试次数放宽、带服务端说明。
      expect(retryDelayMs(1, 429)).assertEqual(30000);
      expect(retryDelayMs(2, 429)).assertEqual(60000);
      expect(retryDelayMs(1, 429, 120000)).assertEqual(120000);
      expect(retryDelayMs(1)).assertEqual(2000);
      expect(shouldAutoRetry(8, true, 429)).assertTrue();
      expect(shouldAutoRetry(9, true, 429)).assertFalse();
      expect(classifyTranscribeError(429, 'rate limit').message.includes('rate limit')).assertTrue();
    });

    it('segmentsFromTextEstimatesTimeline', 0, () => {
      const segments = segmentsFromText('今天讨论鸿蒙录音笔。先做转写体验，点句能跳播！最后验收。', 30000);
      expect(segments.length).assertEqual(3);
      expect(segments[0].startMs).assertEqual(0);
      expect(segments[2].endMs).assertEqual(30000);
      expect(segments[0].estimated).assertTrue();
      expect(activeSegmentIndex(segments, segments[1].startMs + 1)).assertEqual(1);
      expect(formatTimestamp(65000)).assertEqual('01:05');
      expect(formatTimestamp(3661000)).assertEqual('1:01:01');
    });

    it('detailedTranscriptUsesRealSegmentsAndSpeakers', 0, () => {
      const result = readTranscriptResult(JSON.stringify({
        text: '你好。我是张三。',
        segments: [
          { text: '你好。', begin_time: 0, end_time: 1200, speaker_id: '1' },
          { text: '我是张三。', begin_time: 1.2, end_time: 3.0, speaker_id: '2' }
        ]
      }));
      expect(result.segments.length).assertEqual(2);
      expect(result.segments[0].estimated).assertFalse();
      expect(result.segments[1].startMs).assertEqual(1200);
      expect(result.segments[1].speakerName).assertEqual('说话人2');
      const renamed = renameSpeaker(result.segments, 'speaker-2', '张三');
      expect(segmentsToText(renamed).includes('张三：我是张三。')).assertTrue();
      const edited = editSegmentText(renamed, 0, '你好，开始吧。');
      expect(edited[0].edited).assertTrue();
    });

    it('hotwordsParseAndCorrect', 0, () => {
      const entries = parseHotwords('鸿蒙录音笔\n闪念贝壳\n听脑AI=听脑AI\n鸿门=鸿蒙');
      expect(entries.length).assertEqual(4);
      const applied = applyHotwords('鸿门录音笔对标闪念贝壳', entries);
      expect(applied.text).assertEqual('鸿蒙录音笔对标闪念贝壳');
      expect(applied.replacements).assertEqual(1);
    });

    it('chaptersAndChunkSegmentMerge', 0, () => {
      const long = segmentsFromText('第一章内容。'.repeat(20), 900000);
      expect(buildChapters(long).length >= 2).assertTrue();
      const task = newTask('rec-2', 2, '2026-12-31T00:00:00.000Z');
      task.chunks[0].segments = segmentsFromText('第一段。', 480000);
      task.chunks[1].segments = segmentsFromText('第二段。', 60000);
      task.chunks[1].startOffsetMs = 480000;
      const merged = mergeSegments(task);
      expect(merged.length).assertEqual(2);
      expect(merged[1].startMs).assertEqual(480000);
      task.chunks[1].segments = [];
      expect(mergeSegments(task).length).assertEqual(0);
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

    it('templatesBuildSectionPrompts', 0, () => {
      expect(buildSummaryRequest('转写', 'm', 'meeting').messages[0].content.includes('议题/结论/分工/风险')).assertTrue();
      expect(buildSummaryRequest('转写', 'm', 'class').messages[0].content.includes('知识点')).assertTrue();
      expect(buildSummaryRequest('转写', 'm', 'interview').messages[0].content.includes('原话摘录')).assertTrue();
      expect(buildSummaryRequest('转写', 'm', 'spark').messages[0].content.includes('下一步小实验')).assertTrue();
      expect(buildSummaryRequest('转写', 'm', 'meeting').messages[0].content.includes('JSON')).assertTrue();
      expect(defaultTemplateId(60000)).assertEqual('spark');
      expect(defaultTemplateId(600000)).assertEqual('meeting');
    });

    it('parsesNewSummaryFormat', 0, () => {
      const raw = '{"title":"周会","gist":"确定上线时间","tags":["上线","上线","排期"],' +
        '"sections":[{"heading":"结论","items":["周五上线"]}],' +
        '"todos":[{"text":"发公告","dueText":"周四"}],"cleanedText":"确定周五上线。"}';
      const note = parseNoteSummary(raw, '嗯那个确定周五上线');
      expect(note.parseFailed).assertFalse();
      expect(note.tags.length).assertEqual(2);
      expect(note.sections[0].heading).assertEqual('结论');
      expect(note.todoItems[0].dueText).assertEqual('周四');
      expect(note.cleanedText).assertEqual('确定周五上线。');
    });

    it('degradesOnInvalidJsonKeepingTranscript', 0, () => {
      const note = parseNoteSummary('这不是 JSON', '嗯，那个明天开会讨论排期。');
      expect(note.parseFailed).assertTrue();
      expect(note.tags.length).assertEqual(0);
      expect(note.cleanedText.includes('明天开会')).assertTrue();
      expect(note.cleanedText.includes('那个')).assertFalse();
    });

    it('normalizesLegacyRecordFields', 0, () => {
      const legacy = JSON.parse('{"id":"old-1","title":"旧笔记","createdAt":"2026-12-01T12:00:00.000Z",' +
        '"durationMs":60000,"transcript":"","summary":"{\\"title\\":\\"旧\\",\\"gist\\":\\"旧结论\\",' +
        '\\"points\\":[\\"观点一\\"],\\"todos\\":[\\"旧待办\\"]}"}') as OrganizableNote;
      normalizeNoteFields(legacy);
      expect(legacy.gist).assertEqual('旧结论');
      expect(legacy.todos.length).assertEqual(1);
      expect(legacy.todos[0].text).assertEqual('旧待办');
      expect(legacy.tags.length).assertEqual(0);
    });

    it('cleanFillersKeepsBodyWords', 0, () => {
      const cleaned = cleanFillers('嗯，那个我们那个方案就是说先上线。先上线。先上线。');
      expect(cleaned.includes('方案')).assertTrue();
      expect(cleaned.startsWith('嗯')).assertFalse();
      expect(cleaned.split('先上线').length).assertEqual(3);
      expect(cleaned.includes('就是说')).assertFalse();
      expect(cleaned.includes('那个方案')).assertTrue();
    });

    it('searchAndFilterNotes', 0, () => {
      const a = makeNote('a', '排期会', '2026-12-31T12:00:00.000Z');
      a.gist = '周五上线';
      a.tags = ['上线'];
      a.folderId = 'f1';
      const b = makeNote('b', '读书笔记', '2026-12-30T12:00:00.000Z');
      b.cleanedText = '讲了排期方法';
      const notes: OrganizableNote[] = [a, b];
      expect(filterNotes(notes, '上线', '', '').length).assertEqual(1);
      expect(filterNotes(notes, '排期', '', '').length).assertEqual(2);
      expect(filterNotes(notes, '', '__none', '').length).assertEqual(1);
      expect(filterNotes(notes, '', 'f1', '上线').length).assertEqual(1);
      expect(filterNotes(notes, '', '', '不存在').length).assertEqual(0);
    });

    it('todoToggleSurvivesSerialization', 0, () => {
      const todo = new TodoItem();
      todo.id = 'todo-0';
      todo.text = '发公告';
      const toggled = toggleTodo([todo], 'todo-0');
      const restored = JSON.parse(JSON.stringify(toggled)) as TodoItem[];
      expect(restored[0].done).assertTrue();
    });

    it('dailyReviewAggregates', 0, () => {
      const today = makeNote('t', '今日', '2026-12-31T12:00:00.000Z');
      const old = makeNote('o', '旧的', '2026-12-01T12:00:00.000Z');
      const todo = new TodoItem();
      todo.id = 'todo-0';
      todo.text = '未完成';
      old.todos = [todo];
      const review = dailyReview([today, old], '2026-12-31', 7);
      expect(review.todayCount).assertEqual(1);
      expect(review.openTodos.length).assertEqual(1);
      expect(review.randomOldId).assertEqual('o');
    });

    it('deletingFolderKeepsNotesUnclassified', 0, () => {
      const note = makeNote('a', '笔记', '2026-12-31T12:00:00.000Z');
      note.folderId = 'f1';
      expect(clearFolderFromNotes([note], 'f1')).assertEqual(1);
      expect(note.folderId).assertEqual('');
    it('exportsMarkdownAndPlainText', 0, () => {
      const note = {
        title: '新录音', createdAt: '2026-12-31T20:30:00.000Z', durationMs: 65000, source: 'audio',
        transcript: '今天定了排期',
        summary: '{"title":"排期会","gist":"下周交付","points":["先做导出"],"todos":["周五验收"]}'
      };
      const markdown = buildMarkdown(note);
      expect(markdown.includes('# 排期会')).assertTrue();
      expect(markdown.includes('## 一句话结论')).assertTrue();
      expect(markdown.includes('- [ ] 周五验收')).assertTrue();
      expect(markdown.includes('## 转写原文')).assertTrue();
      expect(buildPlainText(note).includes('待办：周五验收')).assertTrue();
      expect(exportFileName(note, 'md')).assertEqual('排期会-202612312030.md');
    });

    it('quickNoteTitleAndTextExport', 0, () => {
      expect(quickNoteTitle('# 买牛奶\n明天')).assertEqual('买牛奶');
      expect(quickNoteTitle('   ')).assertEqual('文字速记');
      const note = {
        title: '买牛奶', createdAt: '2026-12-31T20:31:00.000Z', durationMs: 0, source: 'text',
        transcript: '买牛奶', summary: ''
      };
      expect(buildMarkdown(note).includes('## 速记原文')).assertTrue();
      expect(buildMarkdown(note).includes('文字速记')).assertTrue();
    it('sha256KnownVectors', 0, () => {
      expect(sha256Hex(new Uint8Array(0)))
        .assertEqual('e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855');
      const abc = new Uint8Array([97, 98, 99]);
      expect(sha256Hex(abc))
        .assertEqual('ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad');
      const incremental = new Sha256();
      incremental.update(new Uint8Array([97]));
      incremental.update(new Uint8Array([98, 99]));
      expect(incremental.digestHex()).assertEqual(sha256Hex(abc));
    });

    it('backupManifestExcludesKeyAndVerifies', 0, () => {
      expect(isExcludedFromBackup('rec-1/apiKey.txt')).assertTrue();
      expect(isExcludedFromBackup('preferences/model-config.json')).assertTrue();
      expect(isExcludedFromBackup('rec-1/record.json')).assertFalse();
      expect(quarantineName('record.json', 123)).assertEqual('record.json.corrupt-123');
      const audio = backupEntry('rec-1/audio.wav', 100, 'a'.repeat(64));
      const key = backupEntry('apiKey', 10, 'b'.repeat(64));
      const manifest = buildManifest([audio, key], '2026-12-31T00:00:00.000Z');
      expect(manifest.entries.length).assertEqual(1);
      expect(verifyManifest(manifest, [audio]).ok).assertTrue();
      const damaged = backupEntry('rec-1/audio.wav', 100, 'c'.repeat(64));
      const result = verifyManifest(manifest, [damaged]);
      expect(result.ok).assertFalse();
      expect(result.problems[0].includes('损坏')).assertTrue();
      expect(verifyManifest(manifest, []).problems[0].includes('缺失')).assertTrue();
    });
    it('playbackMarkersSpeedAndSeek', 0, () => {
      expect(normalizeMarkers([5000, 1000, 1500, -1, 99999], 10000)).assertDeepEquals([1000, 5000]);
      expect(normalizeMarkers(undefined, 10000)).assertDeepEquals([]);
      expect(addMarker([1000], 3000, 10000)).assertDeepEquals([1000, 3000]);
      expect(nextSpeed(1)).assertEqual(1.25);
      expect(nextSpeed(2)).assertEqual(0.75);
      expect(clampSeek(-5, 10000)).assertEqual(0);
      expect(clampSeek(20000, 10000)).assertEqual(10000);
      expect(accumulatedElapsedMs(5000, 1000, 4000, false)).assertEqual(8000);
      expect(accumulatedElapsedMs(5000, 1000, 4000, true)).assertEqual(5000);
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

function makeNote(id: string, title: string, createdAt: string): OrganizableNote {
  return {
    id, title, createdAt, durationMs: 60000, transcript: '', summary: '',
    templateId: '', gist: '', tags: [], folderId: '', todos: [],
    cleanedText: '', sections: [], aiMeta: ''
  };
}

function backupEntry(path: string, size: number, sha256: string): BackupEntry {
  const entry = new BackupEntry();
  entry.path = path;
  entry.size = size;
  entry.sha256 = sha256;
  return entry;
}

function u32beBytes(value: number): number[] {
  return [(value >>> 24) & 0xff, (value >>> 16) & 0xff, (value >>> 8) & 0xff, value & 0xff];
}

function mp4Box(type: string, payload: number[]): number[] {
  const out: number[] = u32beBytes(8 + payload.length);
  for (let index = 0; index < 4; index++) {
    out.push(type.charCodeAt(index) & 0xff);
  }
  return out.concat(payload);
}

function fullMp4Box(type: string, payload: number[]): number[] {
  return mp4Box(type, [0, 0, 0, 0].concat(payload));
}

// 最小 AAC M4A：ftyp + mdat(样本) + moov(样本表)，样本内容为填充字节。
function syntheticM4a(sampleCount: number, sampleSize: number, mvhdScale: number = 1): Uint8Array {
  const ftyp = mp4Box('ftyp', [77, 52, 65, 32].concat(u32beBytes(0), [77, 52, 65, 32]));
  const mdatPayload: number[] = [];
  for (let index = 0; index < sampleCount * sampleSize; index++) {
    mdatPayload.push(0x11);
  }
  const mdat = mp4Box('mdat', mdatPayload);
  const asc: number[] = [0x12, 0x10]; // AAC LC, 44100Hz, 双声道
  const esds = fullMp4Box('esds', [0x03, 22, 0, 1, 0, 0x04, 15, 0x40, 0x15, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0x05, 2].concat(asc, [0x06, 1, 2]));
  const mp4aPayload: number[] = [];
  for (let index = 0; index < 28; index++) {
    mp4aPayload.push(0);
  }
  mp4aPayload[17] = 2; // 声道数
  mp4aPayload[24] = 0xac; // 采样率 44100（16.16 定点高位）
  mp4aPayload[25] = 0x44;
  const stsd = fullMp4Box('stsd', u32beBytes(1).concat(mp4Box('mp4a', mp4aPayload.concat(esds))));
  const stts = fullMp4Box('stts', u32beBytes(1).concat(u32beBytes(sampleCount), u32beBytes(1024)));
  const stsc = fullMp4Box('stsc', u32beBytes(1).concat(u32beBytes(1), u32beBytes(sampleCount), u32beBytes(1)));
  const stszPayload: number[] = u32beBytes(0).concat(u32beBytes(sampleCount));
  for (let index = 0; index < sampleCount; index++) {
    stszPayload.push.apply(stszPayload, u32beBytes(sampleSize));
  }
  const stsz = fullMp4Box('stsz', stszPayload);
  const stco = fullMp4Box('stco', u32beBytes(1).concat(u32beBytes(ftyp.length + 8)));
  const stbl = mp4Box('stbl', stsd.concat(stts, stsc, stsz, stco));
  const minf = mp4Box('minf', stbl);
  const mdhd = fullMp4Box('mdhd', u32beBytes(0).concat(u32beBytes(0), u32beBytes(44100),
    u32beBytes(sampleCount * 1024), [0x55, 0xc4, 0, 0]));
  const mdia = mp4Box('mdia', mdhd.concat(minf));
  const trak = mp4Box('trak', mdia);
  const mvhd = fullMp4Box('mvhd', u32beBytes(0).concat(u32beBytes(0), u32beBytes(1000),
    u32beBytes(Math.round(sampleCount * 1024 * 1000 / 44100 * mvhdScale))));
  const moov = mp4Box('moov', mvhd.concat(trak));
  return new Uint8Array(ftyp.concat(mdat, moov));
}
