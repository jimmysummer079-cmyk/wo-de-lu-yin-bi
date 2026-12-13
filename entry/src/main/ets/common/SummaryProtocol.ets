export interface ModelConfig {
  endpoint: string;
  model: string;
  apiKey: string;
}

export interface SummaryRequest {
  model: string;
  messages: SummaryMessage[];
}

export interface SummaryMessage {
  role: string;
  content: string;
}

export function buildSummaryRequest(transcript: string, model: string): SummaryRequest {
  return {
    model,
    messages: [
      { role: 'system', content: '你是语音笔记助手。只根据转写提炼信息，不要复述原文，不要写思考过程。只返回一个 JSON 对象，不要使用 Markdown。字段：title 不超过 16 字；gist 用一句话说明核心结论；points 是 3 到 5 条观点，每条不超过 28 字；todos 是可执行待办，没有就用空数组。' },
      { role: 'user', content: transcript }
    ]
  };
}

export function transcriptionUrl(endpoint: string): string {
  const match = endpoint.match(/^(https?:\/\/[^/]+)/);
  const origin = match ? match[1] : 'https://api.minimaxi.com';
  return `${origin}/v1/speech_to_text`;
}

export const SPEECH_BOUNDARY: string = 'IdeaShellBoundary7MA4YWxkTr9';

export function buildSpeechBody(fileName: string, mime: string, fileBytes: Uint8Array): ArrayBuffer {
  const prefix = `${textField('model', 'asr-1.0')}${textField('response_format', 'json')}` +
    `--${SPEECH_BOUNDARY}\r\n` +
    `Content-Disposition: form-data; name="file"; filename="${fileName}"\r\n` +
    `Content-Type: ${mime}\r\n\r\n`;
  const prefixBytes = encodeAscii(prefix);
  const suffixBytes = encodeAscii(`\r\n--${SPEECH_BOUNDARY}--\r\n`);
  const out = new Uint8Array(prefixBytes.byteLength + fileBytes.byteLength + suffixBytes.byteLength);
  out.set(prefixBytes, 0);
  out.set(fileBytes, prefixBytes.byteLength);
  out.set(suffixBytes, prefixBytes.byteLength + fileBytes.byteLength);
  return out.buffer;
}

function textField(name: string, value: string): string {
  return `--${SPEECH_BOUNDARY}\r\nContent-Disposition: form-data; name="${name}"\r\n\r\n${value}\r\n`;
}

function encodeAscii(value: string): Uint8Array {
  const out = new Uint8Array(value.length);
  for (let index = 0; index < value.length; index++) {
    out[index] = value.charCodeAt(index);
  }
  return out;
}

export function readTranscript(body: string): string {
  const parsed = JSON.parse(body) as TranscriptResponse;
  const text = parsed.text?.trim() ?? '';
  if (text.length === 0) {
    throw new Error('没有识别到录音内容');
  }
  return text;
}

export class NoteSummary {
  title: string = '';
  gist: string = '';
  points: string[] = [];
  todos: string[] = [];
}

export function readSummary(body: string): string {
  const parsed = JSON.parse(body) as SummaryResponse;
  const content = parsed.choices?.[0]?.message?.content;
  if (!content) {
    throw new Error('模型没有返回总结');
  }
  return content;
}

export function parseNoteSummary(raw: string): NoteSummary {
  const note = new NoteSummary();
  const visible = raw.replace(/<think>[\s\S]*?<\/think>/g, '').replace(/```json/gi, '').replace(/```/g, '').trim();
  const start = visible.indexOf('{');
  const end = visible.lastIndexOf('}');
  if (start < 0 || end <= start) {
    note.gist = firstSentence(visible);
    note.points = splitViews(visible);
    return note;
  }
  try {
    const parsed = JSON.parse(visible.slice(start, end + 1)) as NoteJson;
    note.title = cleanLine(parsed.title ?? '', 16);
    note.gist = cleanLine(parsed.gist ?? '', 42);
    note.points = copyLines(parsed.points, 5, 28);
    note.todos = copyLines(parsed.todos, 3, 28);
  } catch (error) {
    note.gist = firstSentence(visible);
    note.points = splitViews(visible);
  }
  if (note.gist.length === 0 && note.points.length > 0) {
    note.gist = note.points[0];
  }
  return note;
}

function copyLines(values: string[] | undefined, limit: number, maxLength: number): string[] {
  const lines: string[] = [];
  if (values === undefined) {
    return lines;
  }
  for (let index = 0; index < values.length && lines.length < limit; index++) {
    const line = cleanLine(values[index], maxLength);
    if (line.length > 0) {
      lines.push(line);
    }
  }
  return lines;
}

function splitViews(value: string): string[] {
  const parts = value.split(/[\n。；;]/);
  return copyLines(parts, 4, 28);
}

function firstSentence(value: string): string {
  const line = value.split(/[\n。]/)[0] ?? '';
  return cleanLine(line, 42);
}

function cleanLine(value: string, maxLength: number): string {
  const line = value.replace(/^[\d.\-·、\s]+/, '').replace(/\s+/g, ' ').trim();
  return line.length > maxLength ? line.slice(0, maxLength) : line;
}

interface NoteJson {
  title?: string;
  gist?: string;
  points?: string[];
  todos?: string[];
}

interface TranscriptResponse {
  text?: string;
}

interface SummaryResponse {
  choices?: SummaryChoice[];
}

interface SummaryChoice {
  message?: SummaryMessage;
}
