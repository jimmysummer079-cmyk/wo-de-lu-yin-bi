// AI 纪要与笔记组织的纯逻辑：模板、去口头禅、标签/文件夹/搜索/待办/每日回顾。
// 不依赖鸿蒙 Kit，可在 Node 下转译实跑，也供 Hypium 测试直接引用。

export class TodoItem {
  id: string = '';
  text: string = '';
  done: boolean = false;
  dueText: string = '';
}

export class NoteSection {
  heading: string = '';
  items: string[] = [];
}

export class NoteFolder {
  id: string = '';
  name: string = '';
  createdAt: string = '';
  sortOrder: number = 0;
}

// RecordingItem 结构上满足此接口；纯逻辑只认这些字段，避免 common 反向依赖 model。
export interface OrganizableNote {
  id: string;
  title: string;
  createdAt: string;
  durationMs: number;
  transcript: string;
  summary: string;
  templateId: string;
  gist: string;
  tags: string[];
  folderId: string;
  todos: TodoItem[];
  cleanedText: string;
  sections: NoteSection[];
  aiMeta: string;
}

export interface NoteTemplate {
  id: string;
  label: string;
  sections: string[];
}

export const NOTE_TEMPLATES: NoteTemplate[] = [
  { id: 'meeting', label: '会议', sections: ['议题', '结论', '分工', '风险'] },
  { id: 'class', label: '课堂', sections: ['知识点', '例子', '易错点', '课后任务'] },
  { id: 'interview', label: '访谈', sections: ['受访者观点', '原话摘录', '追问点'] },
  { id: 'spark', label: '灵感速记', sections: ['想法', '展开', '下一步小实验'] }
];

export function templateById(templateId: string): NoteTemplate {
  for (let index = 0; index < NOTE_TEMPLATES.length; index++) {
    if (NOTE_TEMPLATES[index].id === templateId) {
      return NOTE_TEMPLATES[index];
    }
  }
  return NOTE_TEMPLATES[0];
}

export function isTemplateId(templateId: string): boolean {
  for (let index = 0; index < NOTE_TEMPLATES.length; index++) {
    if (NOTE_TEMPLATES[index].id === templateId) {
      return true;
    }
  }
  return false;
}

// 默认模板按时长猜：短录音多半是灵感速记，长录音按会议处理，用户可改。
export function defaultTemplateId(durationMs: number): string {
  return durationMs > 0 && durationMs < 120000 ? 'spark' : 'meeting';
}

// 强填充词几乎不会是正文实词，全局删；弱填充词只删句首/标点后，避免误删「那个方案」。
const STRONG_FILLERS: string[] = ['就是说', '怎么说呢', '反正就是', '然后然后', '这个这个'];
const FILLERS: string[] = ['那个', '嗯', '啊', '呃'];

// 本地去口头禅兜底：只删句首/标点后的填充词，避免误删正文里的词；
// 连续重复短句合并，空白压缩。原文 transcript 不动，只产出 cleanedText。
export function cleanFillers(text: string): string {
  let cleaned = text;
  for (let index = 0; index < STRONG_FILLERS.length; index++) {
    cleaned = cleaned.split(STRONG_FILLERS[index]).join('');
  }
  for (let index = 0; index < FILLERS.length; index++) {
    const filler = FILLERS[index];
    cleaned = cleaned.replace(new RegExp(`(^|[，。；;、\\n])\\s*${filler}[，、]?\\s*`, 'g'), '$1');
    cleaned = cleaned.replace(new RegExp(`\\s${filler}(?=[，。；;、\\s])`, 'g'), '');
  }
  const sentences: string[] = [];
  let start = 0;
  for (let index = 0; index < cleaned.length; index++) {
    const ch = cleaned.charAt(index);
    if (ch === '。' || ch === '！' || ch === '？' || ch === '\n') {
      sentences.push(cleaned.slice(start, index + 1));
      start = index + 1;
    }
  }
  if (start < cleaned.length) {
    sentences.push(cleaned.slice(start));
  }
  const kept: string[] = [];
  for (let index = 0; index < sentences.length; index++) {
    const sentence = sentences[index].trim();
    if (sentence.length === 0) {
      continue;
    }
    if (kept.length > 0 && kept[kept.length - 1] === sentence) {
      continue;
    }
    kept.push(sentence);
  }
  return kept.join('').replace(/[ \t]+/g, ' ').replace(/，{2,}/g, '，').trim();
}

export function normalizeTags(values: string[] | undefined): string[] {
  const tags: string[] = [];
  if (values === undefined) {
    return tags;
  }
  for (let index = 0; index < values.length && tags.length < 8; index++) {
    const tag = values[index].replace(/^#+/, '').trim().slice(0, 16);
    if (tag.length > 0 && tags.indexOf(tag) < 0) {
      tags.push(tag);
    }
  }
  return tags;
}

export function addTag(tags: string[], rawTag: string): string[] {
  const next = normalizeTags(tags);
  const tag = rawTag.replace(/^#+/, '').trim().slice(0, 16);
  if (tag.length > 0 && next.indexOf(tag) < 0 && next.length < 8) {
    next.push(tag);
  }
  return next;
}

export function removeTag(tags: string[], tag: string): string[] {
  const next: string[] = [];
  for (let index = 0; index < tags.length; index++) {
    if (tags[index] !== tag) {
      next.push(tags[index]);
    }
  }
  return next;
}

export function allTags(notes: OrganizableNote[]): string[] {
  const tags: string[] = [];
  for (let index = 0; index < notes.length; index++) {
    const own = normalizeTags(notes[index].tags);
    for (let inner = 0; inner < own.length; inner++) {
      if (tags.indexOf(own[inner]) < 0) {
        tags.push(own[inner]);
      }
    }
  }
  return tags;
}

export function matchesQuery(note: OrganizableNote, query: string): boolean {
  const keyword = query.trim().toLowerCase();
  if (keyword.length === 0) {
    return true;
  }
  const fields: string[] = [note.title, note.gist, note.cleanedText, note.transcript, note.summary];
  for (let index = 0; index < note.tags.length; index++) {
    fields.push(note.tags[index]);
  }
  for (let index = 0; index < note.sections.length; index++) {
    fields.push(note.sections[index].heading);
    for (let inner = 0; inner < note.sections[index].items.length; inner++) {
      fields.push(note.sections[index].items[inner]);
    }
  }
  for (let index = 0; index < fields.length; index++) {
    if (fields[index].toLowerCase().indexOf(keyword) >= 0) {
      return true;
    }
  }
  return false;
}

// folderFilter: ''=全部，'__none'=未分类，其余为 folderId。tagFilter: ''=不限。
export function filterNotes<T extends OrganizableNote>(notes: T[], query: string, folderFilter: string,
  tagFilter: string): T[] {
  const result: T[] = [];
  for (let index = 0; index < notes.length; index++) {
    const note = notes[index];
    if (folderFilter === '__none' && note.folderId.length > 0) {
      continue;
    }
    if (folderFilter.length > 0 && folderFilter !== '__none' && note.folderId !== folderFilter) {
      continue;
    }
    if (tagFilter.length > 0 && normalizeTags(note.tags).indexOf(tagFilter) < 0) {
      continue;
    }
    if (!matchesQuery(note, query)) {
      continue;
    }
    result.push(note);
  }
  return result;
}

export function openTodoCount(note: OrganizableNote): number {
  let count = 0;
  for (let index = 0; index < note.todos.length; index++) {
    if (!note.todos[index].done) {
      count++;
    }
  }
  return count;
}

export function toggleTodo(todos: TodoItem[], todoId: string): TodoItem[] {
  const next: TodoItem[] = [];
  for (let index = 0; index < todos.length; index++) {
    const copy = new TodoItem();
    copy.id = todos[index].id;
    copy.text = todos[index].text;
    copy.dueText = todos[index].dueText;
    copy.done = todos[index].id === todoId ? !todos[index].done : todos[index].done;
    next.push(copy);
  }
  return next;
}

// 重新生成纪要时保留用户已勾选状态：同文案待办继承 done。
export function mergeTodos(previous: TodoItem[], generated: TodoItem[]): TodoItem[] {
  const next: TodoItem[] = [];
  for (let index = 0; index < generated.length; index++) {
    const item = new TodoItem();
    item.id = generated[index].id;
    item.text = generated[index].text;
    item.dueText = generated[index].dueText;
    item.done = generated[index].done;
    for (let inner = 0; inner < previous.length; inner++) {
      if (previous[inner].text === item.text && previous[inner].done) {
        item.done = true;
      }
    }
    next.push(item);
  }
  return next;
}

// 删文件夹不删笔记：笔记 folderId 置空（未分类）。返回受影响条数。
export function clearFolderFromNotes(notes: OrganizableNote[], folderId: string): number {
  let changed = 0;
  for (let index = 0; index < notes.length; index++) {
    if (notes[index].folderId === folderId) {
      notes[index].folderId = '';
      changed++;
    }
  }
  return changed;
}

export class OpenTodoRef {
  noteId: string = '';
  noteTitle: string = '';
  todoId: string = '';
  text: string = '';
  dueText: string = '';
}

export class DailyReview {
  todayCount: number = 0;
  openTodos: OpenTodoRef[] = [];
  randomOldId: string = '';
}

// todayPrefix 形如 '2026-12-31'（本地日期）；seed 可控以便测试与当日稳定展示。
export function dailyReview(notes: OrganizableNote[], todayPrefix: string, seed: number): DailyReview {
  const review = new DailyReview();
  const oldNotes: OrganizableNote[] = [];
  for (let index = 0; index < notes.length; index++) {
    const note = notes[index];
    if (localDatePrefix(note.createdAt) === todayPrefix) {
      review.todayCount++;
    } else {
      oldNotes.push(note);
    }
    for (let inner = 0; inner < note.todos.length; inner++) {
      if (!note.todos[inner].done) {
        const ref = new OpenTodoRef();
        ref.noteId = note.id;
        ref.noteTitle = note.title;
        ref.todoId = note.todos[inner].id;
        ref.text = note.todos[inner].text;
        ref.dueText = note.todos[inner].dueText;
        review.openTodos.push(ref);
      }
    }
  }
  if (oldNotes.length > 0) {
    const pick = Math.abs(seed) % oldNotes.length;
    review.randomOldId = oldNotes[pick].id;
  }
  return review;
}

export function todayPrefixOf(date: Date): string {
  const month = date.getMonth() + 1;
  const day = date.getDate();
  return `${date.getFullYear()}-${month < 10 ? '0' : ''}${month}-${day < 10 ? '0' : ''}${day}`;
}

function localDatePrefix(createdAt: string): string {
  const parsed = new Date(createdAt);
  return isNaN(parsed.getTime()) ? createdAt.slice(0, 10) : todayPrefixOf(parsed);
}
