import { NoteSection, OrganizableNote, TodoItem, cleanFillers, isTemplateId, normalizeTags, templateById } from './NoteOrganization';
import { RawSegment, TranscriptSegment, normalizeSegments } from './Transcript';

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

export function buildSummaryRequest(transcript: string, model: string, templateId: string = 'meeting', hotwords: string[] = []): SummaryRequest {
  const template = templateById(templateId);
  const sectionNames = template.sections.join('/');
  const keep = hotwords.length > 0 ? `以下专有名词必须原样保留，不要改写：${hotwords.join('、')}。` : '';
  return {
    model,
    messages: [
      { role: 'system', content: `你是语音笔记助手。只根据转写提炼信息，不要编造，不要写思考过程。` +
        `先去口头禅（嗯/啊/那个/就是说/然后然后等填充词）、合并重复句、按语义分段，写入 cleanedText。` +
        keep + `只返回一个 JSON 对象，不要使用 Markdown。字段：title 不超过 16 字；gist 一句话核心结论不超过 42 字；` +
        `tags 是 3 到 5 个标签；sections 按「${template.label}」模板结构 ${sectionNames} 组织，` +
        `每节 {heading, items[]}，没有内容的小节 items 用空数组；` +
        `todos 是可执行待办数组，每条 {text, dueText}，没有就用空数组；cleanedText 是去口头禅排版后的正文。` },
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
  tags: string[] = [];
  sections: NoteSection[] = [];
  todoItems: TodoItem[] = [];
  cleanedText: string = '';
  templateId: string = '';
  parseFailed: boolean = false;
}

export function readSummary(body: string): string {
  const parsed = JSON.parse(body) as SummaryResponse;
  const content = parsed.choices?.[0]?.message?.content;
  if (!content) {
    throw new Error('模型没有返回总结');
  }
  return content;
}

export function parseNoteSummary(raw: string, transcript: string = ''): NoteSummary {
  const note = new NoteSummary();
  const visible = raw.replace(/<think>[\s\S]*?<\/think>/g, '').replace(/```json/gi, '').replace(/```/g, '').trim();
  const start = visible.indexOf('{');
  const end = visible.lastIndexOf('}');
  if (start < 0 || end <= start) {
    degrade(note, visible, transcript);
    return note;
  }
  try {
    const parsed = JSON.parse(visible.slice(start, end + 1)) as NoteJson;
    note.title = cleanLine(parsed.title ?? '', 16);
    note.gist = cleanLine(parsed.gist ?? '', 42);
    note.points = copyLines(parsed.points, 5, 28);
    note.tags = normalizeTags(parsed.tags);
    note.sections = copySections(parsed.sections);
    note.todoItems = copyTodoItems(parsed.todos);
    note.todos = todoTexts(note.todoItems);
    note.cleanedText = (parsed.cleanedText ?? '').trim();
    if (note.cleanedText.length === 0 && transcript.length > 0) {
      note.cleanedText = cleanFillers(transcript);
    }
    if (note.points.length === 0) {
      note.points = sectionItems(note.sections);
    }
  } catch (error) {
    degrade(note, visible, transcript);
    return note;
  }
  if (note.gist.length === 0 && note.points.length > 0) {
    note.gist = note.points[0];
  }
  return note;
}

// 解析失败降级：保留转写原文，标题/摘要取首句，标签为空，界面明示可重试，不丢数据。
function degrade(note: NoteSummary, visible: string, transcript: string): void {
  note.parseFailed = visible.length > 0;
  const source = transcript.length > 0 ? transcript : visible;
  note.gist = firstSentence(source);
  note.title = cleanLine(firstSentence(source), 16);
  note.points = splitViews(source);
  note.tags = [];
  note.sections = [];
  note.todoItems = [];
  note.todos = [];
  note.cleanedText = cleanFillers(source);
}

// 旧 record.json 兼容：缺新字段给默认值，旧 summary 里的 points/todos 映射到 sections/todos。
export function normalizeNoteFields(note: OrganizableNote): void {
  if (!isTemplateId(note.templateId)) {
    note.templateId = '';
  }
  note.tags = normalizeTags(note.tags === undefined || note.tags === null ? [] : note.tags);
  note.folderId = note.folderId || '';
  note.gist = note.gist || '';
  note.cleanedText = note.cleanedText || '';
  note.aiMeta = note.aiMeta || '';
  if (note.todos === undefined || note.todos === null) {
    note.todos = [];
  }
  if (note.sections === undefined || note.sections === null) {
    note.sections = [];
  }
  for (let index = 0; index < note.todos.length; index++) {
    note.todos[index].id = note.todos[index].id || `todo-${index}`;
    note.todos[index].text = note.todos[index].text || '';
    note.todos[index].dueText = note.todos[index].dueText || '';
    note.todos[index].done = note.todos[index].done === true;
  }
  if (note.summary.length > 0 && (note.gist.length === 0 || note.todos.length === 0 || note.sections.length === 0)) {
    const legacy = parseNoteSummary(note.summary, note.transcript);
    if (note.gist.length === 0) {
      note.gist = legacy.gist;
    }
    if (note.tags.length === 0) {
      note.tags = legacy.tags;
    }
    if (note.todos.length === 0) {
      note.todos = legacy.todoItems;
    }
    if (note.sections.length === 0) {
      note.sections = legacy.sections;
    }
    if (note.cleanedText.length === 0 && !legacy.parseFailed) {
      note.cleanedText = legacy.cleanedText;
    }
  }
}

function copySections(values: NoteSectionJson[] | undefined): NoteSection[] {
  const sections: NoteSection[] = [];
  if (values === undefined) {
    return sections;
  }
  for (let index = 0; index < values.length && sections.length < 6; index++) {
    const heading = cleanLine(values[index].heading ?? '', 16);
    const items = copyLines(values[index].items, 8, 80);
    if (heading.length > 0 && items.length > 0) {
      const section = new NoteSection();
      section.heading = heading;
      section.items = items;
      sections.push(section);
    }
  }
  return sections;
}

function copyTodoItems(values: TodoJson[] | string[] | undefined): TodoItem[] {
  const todos: TodoItem[] = [];
  if (values === undefined) {
    return todos;
  }
  for (let index = 0; index < values.length && todos.length < 10; index++) {
    const value = values[index];
    const item = new TodoItem();
    if (typeof value === 'string') {
      item.text = cleanLine(value, 60);
    } else {
      item.text = cleanLine(value.text ?? '', 60);
      item.dueText = cleanLine(value.dueText ?? '', 20);
      item.done = value.done === true;
    }
    if (item.text.length > 0) {
      item.id = `todo-${todos.length}`;
      todos.push(item);
    }
  }
  return todos;
}

function todoTexts(todos: TodoItem[]): string[] {
  const texts: string[] = [];
  for (let index = 0; index < todos.length; index++) {
    texts.push(todos[index].text);
  }
  return texts;
}

function sectionItems(sections: NoteSection[]): string[] {
  const items: string[] = [];
  for (let index = 0; index < sections.length && items.length < 5; index++) {
    for (let inner = 0; inner < sections[index].items.length && items.length < 5; inner++) {
      items.push(sections[index].items[inner]);
    }
  }
  return items;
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
  tags?: string[];
  sections?: NoteSectionJson[];
  todos?: TodoJson[] | string[];
  cleanedText?: string;
}

interface NoteSectionJson {
  heading?: string;
  items?: string[];
}

interface TodoJson {
  text?: string;
  dueText?: string;
  done?: boolean;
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

export class TranscriptResult {
  text: string = '';
  segments: TranscriptSegment[] = [];
}

// 详细转写解析：接口若返回 segments/sentences/utterances（含时间/说话人）用真值分段；
// 只有 text 时 segments 为空，调用方按文本估算时间轴并明示。
export function readTranscriptResult(body: string): TranscriptResult {
  const parsed = JSON.parse(body) as DetailedTranscriptResponse;
  const result = new TranscriptResult();
  result.text = readTranscript(body);
  const raw = parsed.segments ?? parsed.sentences ?? parsed.utterances ?? [];
  result.segments = normalizeSegments(raw);
  if (result.segments.length > 0 && result.text.length === 0) {
    result.text = result.segments.map((segment: TranscriptSegment) => segment.text).join('\n');
  }
  return result;
}

interface DetailedTranscriptResponse {
  text?: string;
  segments?: RawSegment[];
  sentences?: RawSegment[];
  utterances?: RawSegment[];
}
