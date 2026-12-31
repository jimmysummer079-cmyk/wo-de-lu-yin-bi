import { NoteSummary, parseNoteSummary } from './SummaryProtocol';

// 纯逻辑：把一条笔记（录音或文字速记）渲染成 Markdown / 纯文本，供导出与系统分享共用。
export interface ExportNote {
  title: string;
  createdAt: string;
  durationMs: number;
  source: string;
  transcript: string;
  summary: string;
}

export function noteTitle(note: ExportNote): string {
  const parsed = parseNoteSummary(note.summary);
  if (parsed.title.length > 0) {
    return parsed.title;
  }
  return note.title.trim().length > 0 ? note.title.trim() : '未命名笔记';
}

export function buildMarkdown(note: ExportNote): string {
  const parsed: NoteSummary = parseNoteSummary(note.summary);
  const lines: string[] = [`# ${noteTitle(note)}`, ''];
  lines.push(`> ${metaLine(note)}`);
  if (parsed.gist.length > 0) {
    lines.push('', '## 一句话结论', '', parsed.gist);
  }
  if (parsed.points.length > 0) {
    lines.push('', '## 观点', '');
    for (let index = 0; index < parsed.points.length; index++) {
      lines.push(`${index + 1}. ${parsed.points[index]}`);
    }
  }
  if (parsed.todos.length > 0) {
    lines.push('', '## 待办', '');
    for (let index = 0; index < parsed.todos.length; index++) {
      lines.push(`- [ ] ${parsed.todos[index]}`);
    }
  }
  const body = note.transcript.trim();
  if (body.length > 0) {
    lines.push('', note.source === 'text' ? '## 速记原文' : '## 转写原文', '', body);
  }
  return lines.join('\n') + '\n';
}

export function buildPlainText(note: ExportNote): string {
  const parsed: NoteSummary = parseNoteSummary(note.summary);
  const lines: string[] = [noteTitle(note), metaLine(note)];
  if (parsed.gist.length > 0) {
    lines.push('', parsed.gist);
  }
  for (let index = 0; index < parsed.points.length; index++) {
    lines.push(`${index + 1}. ${parsed.points[index]}`);
  }
  for (let index = 0; index < parsed.todos.length; index++) {
    lines.push(`待办：${parsed.todos[index]}`);
  }
  const body = note.transcript.trim();
  if (body.length > 0) {
    lines.push('', body);
  }
  return lines.join('\n');
}

export function exportFileName(note: ExportNote, extension: string): string {
  const stamp = note.createdAt.replace(/[^0-9]/g, '').slice(0, 12);
  const safe = noteTitle(note).replace(/[\\/:*?"<>|]/g, ' ').replace(/\s+/g, ' ').trim().slice(0, 40);
  const base = safe.length > 0 ? safe : '笔记';
  return stamp.length > 0 ? `${base}-${stamp}.${extension}` : `${base}.${extension}`;
}

// 文字速记标题：取首行前 16 字，空内容回退默认名。
export function quickNoteTitle(text: string): string {
  const first = text.trim().split('\n')[0].replace(/^#+\s*/, '').trim();
  if (first.length === 0) {
    return '文字速记';
  }
  return first.length > 16 ? first.slice(0, 16) : first;
}

function metaLine(note: ExportNote): string {
  const time = note.createdAt.replace('T', ' ').slice(0, 16);
  const kind = note.source === 'text' ? '文字速记' : '录音笔记';
  if (note.durationMs > 0) {
    const seconds = Math.floor(note.durationMs / 1000);
    const minutes = Math.floor(seconds / 60);
    const remain = seconds % 60;
    const length = remain < 10 ? `${minutes}:0${remain}` : `${minutes}:${remain}`;
    return `${time} · ${kind} · ${length}`;
  }
  return `${time} · ${kind}`;
}
