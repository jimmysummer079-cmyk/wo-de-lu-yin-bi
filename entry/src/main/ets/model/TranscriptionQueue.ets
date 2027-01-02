import { CHUNK_TARGET_BYTES, CHUNK_TARGET_SECONDS, formatByExtension } from '../common/AudioImport';
import { chunkAudio } from '../common/AudioChunking';
import {
  CHUNK_DONE, CHUNK_FAILED, CHUNK_PENDING, CHUNK_RUNNING, TASK_DONE, TASK_FAILED, TASK_QUEUED, TASK_RUNNING,
  TranscriptionTask, isTaskComplete, mergeSegments, mergeTranscripts, newTask, nextPendingChunk, recoverTask,
  retryDelayMs, shouldAutoRetry
} from '../common/TranscriptionTask';
import { RecordingRepository } from './RecordingRepository';
import { TranscriptSegment } from '../common/Transcript';
import { AudioChunk } from '../common/AudioChunking';
import { atomicWriteText, readTextWithRecovery } from './SafeFile';
import { SummaryClient, TranscribeError } from './SummaryClient';

// 转写任务队列：任务落盘在录音目录 task.json，逐个录音顺序处理；
// 分片逐片转写并落盘进度，失败自动退避重试，已完成片断点续跑不重跑。
export class TranscriptionQueue {
  private readonly repository: RecordingRepository;
  private readonly client: SummaryClient;
  private processing: boolean = false;
  private readonly waiting: string[] = [];
  onTaskChanged: ((task: TranscriptionTask) => void) | null = null;

  constructor(repository: RecordingRepository, client: SummaryClient) {
    this.repository = repository;
    this.client = client;
  }

  async loadTask(recordingId: string): Promise<TranscriptionTask | null> {
    const recovered = await readTextWithRecovery(
      `${this.repository.recordingDir(recordingId)}/task.json`, '转写任务记录');
    if (recovered.text === null) {
      return null;
    }
    return recoverTask(JSON.parse(recovered.text) as TranscriptionTask);
  }

  // 入队：没有任务则按分片数建任务；已有任务保留已完成分片（断点续跑）。
  async enqueue(recordingId: string): Promise<TranscriptionTask> {
    let task = await this.loadTask(recordingId);
    if (task === null || task.chunks.length === 0) {
      const extension = await this.repository.audioExtensionOf(recordingId);
      const bytes = await this.repository.readAudioBytes(recordingId);
      const chunks = chunkAudio(extension, bytes);
      task = newTask(recordingId, chunks.length, new Date().toISOString());
      await this.saveTask(task);
    } else if (task.status === TASK_FAILED || task.status === TASK_DONE) {
      // 手动重试：失败片回到待处理，已完成片保留。
      for (let index = 0; index < task.chunks.length; index++) {
        if (task.chunks[index].status === CHUNK_FAILED) {
          task.chunks[index].status = CHUNK_PENDING;
          task.chunks[index].attempts = 0;
          task.chunks[index].error = '';
        }
      }
      task.status = isTaskComplete(task) ? TASK_DONE : TASK_QUEUED;
      task.error = '';
      await this.saveTask(task);
    }
    if (!this.waiting.includes(recordingId)) {
      this.waiting.push(recordingId);
    }
    this.notify(task);
    this.pump();
    return task;
  }

  private pump(): void {
    if (this.processing) {
      return;
    }
    const next = this.waiting.shift();
    if (next === undefined) {
      return;
    }
    this.processing = true;
    this.process(next).then(() => {
      this.processing = false;
      this.pump();
    }).catch(() => {
      this.processing = false;
      this.pump();
    });
  }

  private async process(recordingId: string): Promise<void> {
    try {
      await this.processInner(recordingId);
    } catch (error) {
      // 外层兜底：任何异常都要落失败状态，不能让任务卡在转写中。
      const message = error instanceof Error ? error.message : '转写失败，可以重试。';
      const task = await this.loadTask(recordingId);
      if (task !== null && task.status !== TASK_DONE) {
        task.status = TASK_FAILED;
        task.error = message;
        await this.saveTask(task);
        this.notify(task);
      }
    }
  }

  private async processInner(recordingId: string): Promise<void> {
    const task = await this.loadTask(recordingId);
    if (task === null || isTaskComplete(task)) {
      if (task !== null && task.status !== TASK_DONE) {
        task.status = TASK_DONE;
        await this.saveTask(task);
        this.notify(task);
      }
      return;
    }
    const extension = await this.repository.audioExtensionOf(recordingId);
    const bytes = await this.repository.readAudioBytes(recordingId);
    const chunks = chunkAudio(extension, bytes);
    if (chunks.length !== task.chunks.length) {
      // 文件被替换等异常：按新分片重建任务，避免片数对不上。
      const rebuilt = newTask(recordingId, chunks.length, task.createdAt);
      await this.saveTask(rebuilt);
      this.waiting.unshift(recordingId);
      return;
    }
    task.status = TASK_RUNNING;
    task.error = '';
    await this.saveTask(task);
    this.notify(task);

    let pending = nextPendingChunk(task);
    while (pending !== null) {
      const chunkState = pending;
      const chunk = chunks[chunkState.index];
      chunkState.status = CHUNK_RUNNING;
      chunkState.attempts++;
      await this.saveTask(task);
      this.notify(task);
      try {
        // 分片后格式可能变（M4A 长录音重封装分片），按片自己的扩展名送。
        const chunkExtension = chunk.extension.length > 0 ? chunk.extension : extension;
        const chunkFormat = formatByExtension(chunkExtension);
        // 最后一道闸：超限的片绝不整段送 API（服务端必拒），直接报人话错误。
        if (chunk.bytes.byteLength > CHUNK_TARGET_BYTES ||
          chunk.durationSeconds > CHUNK_TARGET_SECONDS) {
          throw new Error('这段录音没能切到单次转写上限以内（480 秒 / 45MB），' +
            '可以先转成 MP3、AAC 或 WAV 再导入。');
        }
        const fileName = chunks.length > 1 ?
          `recording-part${chunkState.index + 1}.${chunkExtension}` : `recording.${chunkExtension}`;
        const detailed = await this.client.transcribeDetailed(
          fileName, chunkFormat === null ? 'application/octet-stream' : chunkFormat.mime, chunk.bytes);
        chunkState.status = CHUNK_DONE;
        chunkState.transcript = detailed.text;
        chunkState.segments = detailed.segments;
        chunkState.startOffsetMs = chunkOffsetMs(chunks, chunkState.index);
        chunkState.error = '';
        task.error = '';
        await this.saveTask(task);
        this.notify(task);
      } catch (error) {
        const message = error instanceof Error ? error.message : '转写失败，可以重试。';
        const retryable = error instanceof TranscribeError ? error.retryable : true;
        const statusCode = error instanceof TranscribeError ? error.statusCode : 0;
        const retryAfter = error instanceof TranscribeError ? error.retryAfterMs : 0;
        chunkState.error = message;
        if (shouldAutoRetry(chunkState.attempts, retryable, statusCode)) {
          const delayMs = retryDelayMs(chunkState.attempts, statusCode, retryAfter);
          chunkState.status = CHUNK_PENDING;
          // 等待期间把原因和倒计时写进任务状态，界面能看见不是卡死。
          task.error = statusCode === 429 ?
            `请求太频繁，等待 ${Math.round(delayMs / 1000)} 秒后自动重试（第 ${chunkState.attempts} 次）` :
            `暂时失败，${Math.round(delayMs / 1000)} 秒后自动重试（第 ${chunkState.attempts} 次）`;
          await this.saveTask(task);
          this.notify(task);
          await sleep(delayMs);
          task.error = '';
        } else {
          chunkState.status = CHUNK_FAILED;
          task.status = TASK_FAILED;
          task.error = message;
          await this.saveTask(task);
          this.notify(task);
          return;
        }
      }
      pending = nextPendingChunk(task);
    }
    task.status = TASK_DONE;
    task.error = '';
    await this.saveTask(task);
    this.notify(task);
  }

  async mergedSegments(recordingId: string): Promise<TranscriptSegment[]> {
    const task = await this.loadTask(recordingId);
    return task === null ? [] : mergeSegments(task);
  }

  async mergedTranscript(recordingId: string): Promise<string> {
    const task = await this.loadTask(recordingId);
    return task === null ? '' : mergeTranscripts(task);
  }

  private async saveTask(task: TranscriptionTask): Promise<void> {
    task.updatedAt = new Date().toISOString();
    await atomicWriteText(`${this.repository.recordingDir(task.recordingId)}/task.json`, JSON.stringify(task));
  }


  private notify(task: TranscriptionTask): void {
    if (this.onTaskChanged !== null) {
      this.onTaskChanged(task);
    }
  }
}

function sleep(ms: number): Promise<void> {
  return new Promise<void>((resolve: () => void) => {
    setTimeout(resolve, ms);
  });
}
function chunkOffsetMs(chunks: AudioChunk[], index: number): number {
  let offset = 0;
  for (let i = 0; i < index && i < chunks.length; i++) {
    offset += Math.round(chunks[i].durationSeconds * 1000);
  }
  return offset;
}
