import { TranscriptSegment, cloneSegment } from './Transcript';

// 转写任务队列逻辑（纯逻辑）：状态机、重试策略、错误分类、结果合并。
// 任务落盘为录音目录下的 task.json，应用重启后可断点续跑已完成分片。

export const TASK_QUEUED: string = 'queued';
export const TASK_RUNNING: string = 'running';
export const TASK_FAILED: string = 'failed';
export const TASK_DONE: string = 'done';

export const CHUNK_PENDING: string = 'pending';
export const CHUNK_RUNNING: string = 'running';
export const CHUNK_FAILED: string = 'failed';
export const CHUNK_DONE: string = 'done';

// 自动重试封顶次数（不含首次）；之后转失败可手动重试。
export const MAX_AUTO_RETRIES: number = 3;
// 429 限流单独放宽：等得久、试得多，真机曾 2/5/15 秒快重试 4 次全撞限流后失败。
export const MAX_RATE_LIMIT_RETRIES: number = 8;

export class ChunkState {
  index: number = 0;
  status: string = CHUNK_PENDING;
  attempts: number = 0;
  transcript: string = '';
  error: string = '';
  // 本片在整段录音中的起始偏移与分段（接口真值或空，空时界面估算）。
  startOffsetMs: number = 0;
  segments: TranscriptSegment[] = [];
}

export class TranscriptionTask {
  recordingId: string = '';
  status: string = TASK_QUEUED;
  chunks: ChunkState[] = [];
  error: string = '';
  createdAt: string = '';
  updatedAt: string = '';
}

export function newTask(recordingId: string, chunkCount: number, nowIso: string): TranscriptionTask {
  const task = new TranscriptionTask();
  task.recordingId = recordingId;
  task.status = TASK_QUEUED;
  task.createdAt = nowIso;
  task.updatedAt = nowIso;
  for (let index = 0; index < chunkCount; index++) {
    const chunk = new ChunkState();
    chunk.index = index;
    task.chunks.push(chunk);
  }
  return task;
}

// 进程被杀时 running 的片视为未完成，恢复为 pending 断点续跑。
export function recoverTask(task: TranscriptionTask): TranscriptionTask {
  if (task.status === TASK_RUNNING) {
    task.status = TASK_QUEUED;
  }
  for (let index = 0; index < task.chunks.length; index++) {
    if (task.chunks[index].status === CHUNK_RUNNING) {
      task.chunks[index].status = CHUNK_PENDING;
    }
  }
  return task;
}

export function nextPendingChunk(task: TranscriptionTask): ChunkState | null {
  for (let index = 0; index < task.chunks.length; index++) {
    const chunk = task.chunks[index];
    if (chunk.status === CHUNK_PENDING || chunk.status === CHUNK_FAILED) {
      return chunk;
    }
  }
  return null;
}

export function doneChunkCount(task: TranscriptionTask): number {
  let count = 0;
  for (let index = 0; index < task.chunks.length; index++) {
    if (task.chunks[index].status === CHUNK_DONE) {
      count++;
    }
  }
  return count;
}

export function isTaskComplete(task: TranscriptionTask): boolean {
  return task.chunks.length > 0 && doneChunkCount(task) === task.chunks.length;
}

// 按分片顺序合并转写，空片跳过。
export function mergeTranscripts(task: TranscriptionTask): string {
  const parts: string[] = [];
  const ordered = task.chunks.slice().sort((left: ChunkState, right: ChunkState) => left.index - right.index);
  for (let index = 0; index < ordered.length; index++) {
    const text = ordered[index].transcript.trim();
    if (text.length > 0) {
      parts.push(text);
    }
  }
  return parts.join('\n');
}

// 退避：普通错误 2s、5s、15s；429 限流 30s 起翻倍封顶 5 分钟，
// 服务端给了 Retry-After 就按它等（取大者），避免越重试越撞限流。
export function retryDelayMs(attempt: number, statusCode: number = 0, retryAfterMs: number = 0): number {
  if (statusCode === 429) {
    let delay = 30000;
    for (let index = 1; index < attempt && delay < 300000; index++) {
      delay = Math.min(300000, delay * 2);
    }
    return Math.max(delay, retryAfterMs);
  }
  if (attempt <= 1) {
    return 2000;
  }
  if (attempt === 2) {
    return 5000;
  }
  return 15000;
}

export function shouldAutoRetry(attempts: number, retryable: boolean, statusCode: number = 0): boolean {
  if (!retryable) {
    return false;
  }
  return attempts <= (statusCode === 429 ? MAX_RATE_LIMIT_RETRIES : MAX_AUTO_RETRIES);
}

export class ClassifiedError {
  message: string = '';
  retryable: boolean = false;
}

// 把服务端/网络错误翻译成人话，并判断值不值得自动重试。
export function classifyTranscribeError(statusCode: number, detail: string): ClassifiedError {
  const result = new ClassifiedError();
  const text = detail.trim();
  if (statusCode === 0) {
    result.message = '网络连接失败，检查网络后重试。已完成的分片不会重跑。';
    result.retryable = true;
  } else if (statusCode === 401 || statusCode === 403) {
    result.message = '接口密钥无效或没有权限，在模型配置里检查 API Key 后重试。';
    result.retryable = false;
  } else if (statusCode === 413) {
    result.message = '这段音频超过服务端大小上限（50MB）。长录音会自动分片，点重试再试；仍失败可以转成 MP3/AAC 再导入。';
    result.retryable = false;
  } else if (statusCode === 400) {
    result.message = '服务端不接受这段音频，可能是时长超过 500 秒或格式不受支持。' +
      '长录音会自动分片转写，点重试再试；仍失败可以转成 MP3、AAC 或 WAV 再导入。' +
      (text.length > 0 ? `（服务端说明：${text}）` : '');
    result.retryable = false;
  } else if (statusCode === 429) {
    result.message = '请求太频繁或额度受限，正在自动等待后重试。' +
      (text.length > 0 ? `（服务端说明：${text}）` : '');
    result.retryable = true;
  } else if (statusCode >= 500) {
    result.message = `转写服务暂时不可用（${statusCode}），稍后会自动重试。`;
    result.retryable = true;
  } else {
    result.message = `转写失败（${statusCode}）${text.length > 0 ? `：${text}` : ''}。可以重试。`;
    result.retryable = true;
  }
  return result;
}

export function taskStatusLabel(task: TranscriptionTask | null): string {
  if (task === null) {
    return '';
  }
  const done = doneChunkCount(task);
  const total = task.chunks.length;
  if (task.status === TASK_QUEUED) {
    return total > 1 ? `排队中（${done}/${total} 段已完成）` : '排队中';
  }
  if (task.status === TASK_RUNNING) {
    const base = total > 1 ? `转写中 ${done}/${total} 段` : '转写中';
    return task.error.length > 0 ? `${base}：${task.error}` : base;
  }
  if (task.status === TASK_FAILED) {
    return total > 1 ? `转写失败（已完成 ${done}/${total} 段，可重试）` : '转写失败，可重试';
  }
  if (task.status === TASK_DONE) {
    return '转写完成';
  }
  return '';
}

// 按分片顺序合并分段并加偏移；任一片无分段则返回空，调用方走文本估算。
export function mergeSegments(task: TranscriptionTask): TranscriptSegment[] {
  const ordered = task.chunks.slice().sort((left: ChunkState, right: ChunkState) => left.index - right.index);
  const merged: TranscriptSegment[] = [];
  for (let i = 0; i < ordered.length; i++) {
    const chunk = ordered[i];
    if (!chunk.segments || chunk.segments.length === 0) {
      return [];
    }
    for (let j = 0; j < chunk.segments.length; j++) {
      const segment = cloneSegment(chunk.segments[j]);
      segment.startMs += chunk.startOffsetMs || 0;
      segment.endMs += chunk.startOffsetMs || 0;
      segment.index = merged.length;
      segment.id = `seg-${merged.length}`;
      merged.push(segment);
    }
  }
  return merged;
}
