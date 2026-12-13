import { http } from '@kit.NetworkKit';
import { preferences } from '@kit.ArkData';
import { fileIo as fs } from '@kit.CoreFileKit';
import { ModelConfig, SPEECH_BOUNDARY, buildSpeechBody, buildSummaryRequest, readSummary, readTranscript, transcriptionUrl } from '../common/SummaryProtocol';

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
    const config = await this.load();
    if (!config.endpoint || !config.apiKey) {
      throw new Error('请先完整配置接口和密钥');
    }
    const kind = await audioKind(audioPath);
    const body = buildSpeechBody(kind.name, kind.type, await readFileBytes(audioPath));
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
        expectDataType: http.HttpDataType.STRING
      });
      if (response.responseCode < 200 || response.responseCode >= 300) {
        throw new Error(`录音识别返回 ${response.responseCode}：${apiMessage(String(response.result))}`);
      }
      return readTranscript(String(response.result));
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
    throw new Error(`录音大小需在 1B 到 50MB 之间，当前 ${size} 字节`);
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

async function audioKind(path: string): Promise<AudioKind> {
  const file = await fs.open(path, fs.OpenMode.READ_ONLY);
  const buffer = new ArrayBuffer(12);
  await fs.read(file.fd, buffer);
  await fs.close(file.fd);
  const bytes = new Uint8Array(buffer);
  const head = String.fromCharCode(bytes[0], bytes[1], bytes[2], bytes[3]);
  const brand = String.fromCharCode(bytes[4], bytes[5], bytes[6], bytes[7]);
  if (head === 'RIFF') return audioKindOf('recording.wav', 'audio/wav');
  if (head === 'fLaC') return audioKindOf('recording.flac', 'audio/flac');
  if (head === 'OggS') return audioKindOf('recording.ogg', 'audio/ogg');
  if (head === 'ID3' || bytes[0] === 0xff) return audioKindOf('recording.mp3', 'audio/mpeg');
  if (brand === 'ftyp') return audioKindOf('recording.m4a', 'audio/mp4');
  return audioKindOf('recording.wav', 'audio/wav');
}

function audioKindOf(name: string, type: string): AudioKind {
  const kind = new AudioKind();
  kind.name = name;
  kind.type = type;
  return kind;
}

class AudioKind {
  name: string = '';
  type: string = '';
}
