// 转写分段纯逻辑：字音同步、说话人、热词纠错、章节速览。
// 接口若返回带时间戳/说话人的分段，用真值；只有纯文本时按字数比例估算时间轴，
// estimated=true 明示估算，界面须标注，不能冒充精确对齐。

export class TranscriptSegment {
  id: string = '';
  index: number = 0;
  startMs: number = 0;
  endMs: number = 0;
  speakerId: string = 'speaker-1';
  speakerName: string = '说话人1';
  text: string = '';
  estimated: boolean = true;
  edited: boolean = false;
}

export class TranscriptChapter {
  title: string = '';
  startMs: number = 0;
  segmentIndex: number = 0;
}

export class HotwordEntry {
  term: string = '';       // 正确词（保留词）
  wrong: string = '';      // 常见误识别写法，空表示只保留不纠错
}

// 纯文本切句并按字数比例分配时长；durationMs<=0 时每句估 4 秒。
export function segmentsFromText(text: string, durationMs: number): TranscriptSegment[] {
  const sentences = splitSentences(text);
  const segments: TranscriptSegment[] = [];
  if (sentences.length === 0) {
    return segments;
  }
  let totalChars = 0;
  for (let i = 0; i < sentences.length; i++) {
    totalChars += Math.max(1, sentences[i].length);
  }
  const totalMs = durationMs > 0 ? durationMs : sentences.length * 4000;
  let cursor = 0;
  for (let i = 0; i < sentences.length; i++) {
    const share = Math.max(1, sentences[i].length) / totalChars;
    const span = i === sentences.length - 1 ? totalMs - cursor : Math.round(totalMs * share);
    const segment = new TranscriptSegment();
    segment.id = `seg-${i}`;
    segment.index = i;
    segment.startMs = cursor;
    segment.endMs = cursor + Math.max(200, span);
    segment.text = sentences[i];
    segment.estimated = true;
    segments.push(segment);
    cursor = segment.endMs;
  }
  return segments;
}

export function splitSentences(text: string): string[] {
  const normalized = text.replace(/\r\n/g, '\n');
  const parts: string[] = [];
  let current = '';
  for (let i = 0; i < normalized.length; i++) {
    const ch = normalized.charAt(i);
    current += ch;
    if (ch === '。' || ch === '！' || ch === '？' || ch === '!' || ch === '?' || ch === '\n') {
      pushSentence(parts, current);
      current = '';
    }
  }
  pushSentence(parts, current);
  // 过短的碎片并入上一句，避免一行一个词。
  const merged: string[] = [];
  for (let i = 0; i < parts.length; i++) {
    if (merged.length > 0 && parts[i].length <= 3) {
      merged[merged.length - 1] = merged[merged.length - 1] + parts[i];
    } else {
      merged.push(parts[i]);
    }
  }
  return merged;
}

function pushSentence(parts: string[], raw: string): void {
  const text = raw.trim();
  if (text.length > 0) {
    parts.push(text);
  }
}

// 接口分段归一化：字段名兼容常见写法，时间秒/毫秒自动判别。
export function normalizeSegments(raw: RawSegment[]): TranscriptSegment[] {
  const segments: TranscriptSegment[] = [];
  for (let i = 0; i < raw.length; i++) {
    const item = raw[i];
    const text = (item.text ?? '').trim();
    if (text.length === 0) {
      continue;
    }
    const segment = new TranscriptSegment();
    segment.id = `seg-${segments.length}`;
    segment.index = segments.length;
    segment.startMs = toMs(item.startMs ?? item.begin_time ?? item.start_time ?? item.start ?? 0);
    segment.endMs = toMs(item.endMs ?? item.end_time ?? item.end ?? 0);
    if (segment.endMs <= segment.startMs) {
      segment.endMs = segment.startMs + 1000;
    }
    const speaker = String(item.speakerId ?? item.speaker_id ?? item.speaker ?? '1');
    segment.speakerId = `speaker-${speaker}`;
    segment.speakerName = speakerNameOf(speaker);
    segment.text = text;
    segment.estimated = false;
    segments.push(segment);
  }
  segments.sort((a: TranscriptSegment, b: TranscriptSegment) => a.startMs - b.startMs);
  for (let i = 0; i < segments.length; i++) {
    segments[i].index = i;
    segments[i].id = `seg-${i}`;
  }
  return segments;
}

export interface RawSegment {
  text?: string;
  startMs?: number;
  endMs?: number;
  begin_time?: number;
  end_time?: number;
  start_time?: number;
  start?: number;
  end?: number;
  speakerId?: string;
  speaker_id?: string;
  speaker?: string;
}

function toMs(value: number): number {
  if (value <= 0) {
    return 0;
  }
  // 小于 100000 视为秒（约 27 小时内），否则视为毫秒。
  return value < 100000 ? Math.round(value * 1000) : Math.round(value);
}

export function speakerNameOf(id: string): string {
  const numeric = parseInt(id, 10);
  return isNaN(numeric) ? id : `说话人${numeric}`;
}

export function distinctSpeakers(segments: TranscriptSegment[]): string[] {
  const names: string[] = [];
  for (let i = 0; i < segments.length; i++) {
    if (!names.includes(segments[i].speakerName)) {
      names.push(segments[i].speakerName);
    }
  }
  return names;
}

// 说话人改名：同 speakerId 全部同步。
export function renameSpeaker(segments: TranscriptSegment[], speakerId: string,
  newName: string): TranscriptSegment[] {
  const name = newName.trim();
  if (name.length === 0) {
    return segments;
  }
  return segments.map((segment: TranscriptSegment) => {
    if (segment.speakerId !== speakerId) {
      return segment;
    }
    const copy = cloneSegment(segment);
    copy.speakerName = name;
    return copy;
  });
}

export function editSegmentText(segments: TranscriptSegment[], index: number,
  newText: string): TranscriptSegment[] {
  const text = newText.trim();
  return segments.map((segment: TranscriptSegment) => {
    if (segment.index !== index || text.length === 0) {
      return segment;
    }
    const copy = cloneSegment(segment);
    copy.text = text;
    copy.edited = true;
    return copy;
  });
}

export function cloneSegment(segment: TranscriptSegment): TranscriptSegment {
  const copy = new TranscriptSegment();
  copy.id = segment.id;
  copy.index = segment.index;
  copy.startMs = segment.startMs;
  copy.endMs = segment.endMs;
  copy.speakerId = segment.speakerId;
  copy.speakerName = segment.speakerName;
  copy.text = segment.text;
  copy.estimated = segment.estimated;
  copy.edited = segment.edited;
  return copy;
}

// 分段拼回全文；多说话人时带名字前缀，单人保持纯文本兼容旧纪要链路。
export function segmentsToText(segments: TranscriptSegment[]): string {
  const multi = distinctSpeakers(segments).length > 1;
  const lines: string[] = [];
  for (let i = 0; i < segments.length; i++) {
    lines.push(multi ? `${segments[i].speakerName}：${segments[i].text}` : segments[i].text);
  }
  return lines.join('\n');
}

export function activeSegmentIndex(segments: TranscriptSegment[], positionMs: number): number {
  let active = -1;
  for (let i = 0; i < segments.length; i++) {
    if (positionMs >= segments[i].startMs) {
      active = i;
    }
    if (positionMs < segments[i].endMs) {
      break;
    }
  }
  return active;
}

// 章节速览：每约 5 分钟一章，标题取首句片段；短录音只有一章时不硬拆。
export function buildChapters(segments: TranscriptSegment[], chapterMs: number = 300000): TranscriptChapter[] {
  const chapters: TranscriptChapter[] = [];
  if (segments.length === 0) {
    return chapters;
  }
  let chapterStart = segments[0].startMs;
  for (let i = 0; i < segments.length; i++) {
    if (i === 0 || segments[i].startMs - chapterStart >= chapterMs) {
      const chapter = new TranscriptChapter();
      chapter.startMs = segments[i].startMs;
      chapter.segmentIndex = i;
      chapter.title = chapterTitle(segments[i].text);
      chapters.push(chapter);
      chapterStart = segments[i].startMs;
    }
  }
  return chapters;
}

function chapterTitle(text: string): string {
  const clean = text.replace(/^[，。！？、\s]+/, '').trim();
  return clean.length > 18 ? `${clean.slice(0, 18)}…` : clean;
}

export function formatTimestamp(ms: number): string {
  const totalSeconds = Math.max(0, Math.floor(ms / 1000));
  const hours = Math.floor(totalSeconds / 3600);
  const minutes = Math.floor((totalSeconds % 3600) / 60);
  const seconds = totalSeconds % 60;
  const mm = minutes < 10 ? `0${minutes}` : `${minutes}`;
  const ss = seconds < 10 ? `0${seconds}` : `${seconds}`;
  return hours > 0 ? `${hours}:${mm}:${ss}` : `${mm}:${ss}`;
}

// 热词词表解析：一行一个；「误写=正词」或「误写->正词」为纠错对，单独词为保留词。
export function parseHotwords(raw: string): HotwordEntry[] {
  const entries: HotwordEntry[] = [];
  const lines = raw.split(/[\n,，;；]/);
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i].trim();
    if (line.length === 0) {
      continue;
    }
    const entry = new HotwordEntry();
    const arrow = line.indexOf('->');
    const equal = line.indexOf('=');
    const splitAt = arrow >= 0 ? arrow : equal;
    if (splitAt > 0) {
      entry.wrong = line.slice(0, splitAt).trim();
      entry.term = line.slice(splitAt + (arrow >= 0 ? 2 : 1)).trim();
    } else {
      entry.term = line;
    }
    if (entry.term.length === 0 || entries.some((e: HotwordEntry) => e.term === entry.term && e.wrong === entry.wrong)) {
      continue;
    }
    entries.push(entry);
  }
  return entries;
}

export function hotwordTerms(entries: HotwordEntry[]): string[] {
  return entries.map((entry: HotwordEntry) => entry.term);
}

// 本地纠错：只替换误写，不动保留词；返回替换次数供界面反馈。
export class HotwordResult {
  text: string = '';
  replacements: number = 0;
}

export function applyHotwords(text: string, entries: HotwordEntry[]): HotwordResult {
  const result = new HotwordResult();
  result.text = text;
  for (let i = 0; i < entries.length; i++) {
    const wrong = entries[i].wrong;
    if (wrong.length === 0 || wrong === entries[i].term) {
      continue;
    }
    const parts = result.text.split(wrong);
    if (parts.length > 1) {
      result.replacements += parts.length - 1;
      result.text = parts.join(entries[i].term);
    }
  }
  return result;
}

export function applyHotwordsToSegments(segments: TranscriptSegment[],
  entries: HotwordEntry[]): TranscriptSegment[] {
  return segments.map((segment: TranscriptSegment) => {
    const applied = applyHotwords(segment.text, entries);
    if (applied.replacements === 0) {
      return segment;
    }
    const copy = cloneSegment(segment);
    copy.text = applied.text;
    copy.edited = true;
    return copy;
  });
}
