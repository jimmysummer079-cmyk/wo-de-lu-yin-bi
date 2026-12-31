import { http } from '@kit.NetworkKit';
import { preferences } from '@kit.ArkData';
import { fileIo as fs } from '@kit.CoreFileKit';
import { ModelConfig, SPEECH_BOUNDARY, buildSpeechBody, buildSummaryRequest, readSummary, readTranscript, transcriptionUrl } from '../common/SummaryProtocol';
import { detectAudioFormat, formatSize, MAX_TRANSCRIBE_BYTES, supportedFormatLabels } from '../common/AudioImport';
import { classifyTranscribeError } from '../common/TranscriptionTask';

export class TranscribeError extends Error {
  statusCode: number = 0;
  retryable: boolean = false;
  constructor(message: string, statusCode: number, retryable: boolean) {
    super(message);
    this.statusCode = statusCode;
    this.retryable = retryable;
  }
}

const STORE = 'ideashell-mvp';

export class SummaryClient {
  private readonly context: Context;
  constructor(context: Context) { this.context = context; }

  async load(): Promise<ModelConfig> {
    const store = await preferences.getPreferences(this.context, STORE);
    return {
      endpoint: String(await store.get('endpoint', 'https://api.minimaxi.com/v1/chat/completions')),
      model: String(await store.get('model', 'Mini' + 'Max-M4')),
      apiKey: String(await store.get('apiKey', ''))
    };
  }

  async save(config: ModelConfig): Promise<void> {
    const store = await preferences.getPreferences(this.context, STORE);
    await store.put('endpoint', config.endpoint);
    await store.put('model', config.model);
    await store.put('apiKey', config.apiKey);
    await store.flush();
  }

  async transcribe(audioPath: string): Promise<string> {
    const bytes = await readFileBytes(audioPath);
    const format = detectAudioFormat(bytes.slice(0, 65536));
    if (format === null) {
      throw new Error(`认不出这个文件的格式。目前支持 ${supportedFormatLabels()}。`);
    }
    return this.transcribeBytes(`recording.${format.extension}`, format.mime, bytes);
  }

  // 单片转写：调用方（任务队列）负责分片，保证单片在 500 秒 / 50MB 内。
  async transcribeBytes(fileName: string, mime: string, bytes: Uint8Array): Promise<string> {
    const config = await this.load();
    if (!config.endpoint || !config.apiKey) {
      throw new TranscribeError('请先在模型配置里填好接口地址和 API Key，再开始转写。', 401, false);
    }
    if (bytes.byteLength > MAX_TRANSCRIBE_BYTES) {
      const classified = classifyTranscribeError(413, '');
      throw new TranscribeError(classified.message, 413, false);
    }
    const body = buildSpeechBody(fileName, mime, bytes);
    const client = http.createHttp();
    try {
      const response = await client.request(transcriptionUrl(config.endpoint), {
        method: http.RequestMethod.POST,
        header: {
          'Content-Type': `multipart/form-data; boundary=${SPEECH_BOUNDARY}`,
          authorization: `Bearer ${config.apiKey}`,
          language: 'zh'
        },
        extraData: body,
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 30000,
        readTimeout: 300000
      });
      if (response.responseCode < 200 || response.responseCode >= 300) {
        const classified = classifyTranscribeError(response.responseCode, apiMessage(String(response.result)));
        throw new TranscribeError(classified.message, response.responseCode, classified.retryable);
      }
      try {
        return readTranscript(String(response.result));
      } catch (emptyError) {
        // 空转写重试也不会有人声，不可重试，避免无限重试。
        throw new TranscribeError('这段没有识别到人声内容，确认录音里有说话声再重试。', response.responseCode, false);
      }
    } catch (error) {
      if (error instanceof TranscribeError) {
        throw error;
      }
      const classified = classifyTranscribeError(0, '');
      throw new TranscribeError(classified.message, 0, true);
    } finally {
      client.destroy();
    }
  }

  async summarize(transcript: string): Promise<string> {
    const config = await this.load();
    if (!config.endpoint || !config.model || !config.apiKey) {
      throw new Error('请先完整配置接口、模型和密钥');
    }
    const client = http.createHttp();
    try {
      const response = await client.request(config.endpoint, {
        method: http.RequestMethod.POST,
        header: { 'content-type': 'application/json', authorization: `Bearer ${config.apiKey}` },
        extraData: JSON.stringify(buildSummaryRequest(transcript, config.model)),
        expectDataType: http.HttpDataType.STRING
      });
      if (response.responseCode < 200 || response.responseCode >= 300) {
        throw new Error(`模型接口返回 ${response.responseCode}`);
      }
      return readSummary(String(response.result));
    } finally {
      client.destroy();
    }
  }
}

function apiMessage(body: string): string {
  try {
    const parsed = JSON.parse(body) as ApiErrorBody;
    const message = parsed.error?.message ?? '';
    if (message.length > 0) {
      return message;
    }
  } catch (error) {
    return body.replace(/\s+/g, ' ').slice(0, 180);
  }
  return body.replace(/\s+/g, ' ').slice(0, 180);
}

interface ApiErrorBody {
  error?: ApiErrorDetail;
}

interface ApiErrorDetail {
  message?: string;
}

async function readFileBytes(path: string): Promise<Uint8Array> {
  const stat = await fs.stat(path);
  const size = stat.size;
  if (size <= 0 || size > 50 * 1024 * 1024) {
    throw new Error(size <= 0 ? '录音文件是空的，换一个文件再试。' :
      `这段录音有 ${formatSize(size)}，超过单次转写上限 ${formatSize(MAX_TRANSCRIBE_BYTES)}。` +
      '长录音请从导入入口重新导入，会自动分片转写。');
  }
  const file = await fs.open(path, fs.OpenMode.READ_ONLY);
  const buffer = new ArrayBuffer(size);
  try {
    const read = await fs.read(file.fd, buffer);
    if (read !== size) {
      throw new Error('录音读取不完整');
    }
  } finally {
    await fs.close(file.fd);
  }
  return new Uint8Array(buffer);
}
