import { media } from '@kit.MediaKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { clampSeek } from '../common/Playback';

// 录音播放器：AVPlayer 播放沙箱内录音。
// 支持播放/暂停/跳转/进度回调/倍速；转写点句跳播与详情/列表播放共用。
// 加载走 fdSrc，失败自动换 url 路径再试；prepare 带超时，
// 避免真机上点播放无任何反应（失败原因经 onError/异常报给界面）。
export class AudioPlayer {
  private player: media.AVPlayer | null = null;
  private file: fs.File | null = null;
  private loadedPath: string = '';
  private speed: number = 1;
  onPosition: ((positionMs: number) => void) | null = null;
  onEnded: (() => void) | null = null;
  onError: ((message: string) => void) | null = null;

  async playFrom(path: string, positionMs: number): Promise<void> {
    if (this.player === null || this.loadedPath !== path ||
      this.player.state === 'error' || this.player.state === 'released') {
      await this.load(path);
    }
    const player = this.player!;
    const target = clampSeek(positionMs, player.duration);
    if (target > 0 || player.currentTime > 0) {
      player.seek(target, media.SeekMode.SEEK_PREV_SYNC);
    }
    await withTimeout(player.play(), 15000, '播放启动超时');
  }

  async pause(): Promise<void> {
    if (this.player !== null && this.player.state === 'playing') {
      await this.player.pause();
    }
  }

  // 进度拖动：已加载才跳转，未加载由调用方先 playFrom。
  seek(positionMs: number): void {
    if (this.player !== null) {
      this.player.seek(clampSeek(positionMs, this.player.duration), media.SeekMode.SEEK_PREV_SYNC);
    }
  }

  async setSpeed(speed: number): Promise<void> {
    this.speed = speed;
    if (this.player !== null &&
      (this.player.state === 'prepared' || this.player.state === 'playing' ||
        this.player.state === 'paused' || this.player.state === 'completed')) {
      await this.player.setSpeed(speedMode(speed));
    }
  }

  currentSpeed(): number {
    return this.speed;
  }

  durationMs(): number {
    return this.player !== null ? this.player.duration : 0;
  }

  loadedFilePath(): string {
    return this.loadedPath;
  }

  isPlaying(): boolean {
    return this.player !== null && this.player.state === 'playing';
  }

  async release(): Promise<void> {
    if (this.player !== null) {
      await this.player.release().catch(() => undefined);
      this.player = null;
    }
    if (this.file !== null) {
      await fs.close(this.file.fd).catch(() => undefined);
      this.file = null;
    }
    this.loadedPath = '';
  }

  private async load(path: string): Promise<void> {
    await this.release();
    const stat = await fs.stat(path);
    if (stat.size <= 0) {
      throw new Error('录音文件是空的');
    }
    let lastError: Error | null = null;
    // 先 fdSrc（沙箱文件标准路线），失败换 url 本地路径再试一遍。
    for (let attempt = 0; attempt < 2; attempt++) {
      const player = await media.createAVPlayer();
      try {
        this.attachListeners(player);
        if (attempt === 0) {
          this.file = await fs.open(path, fs.OpenMode.READ_ONLY);
          player.fdSrc = { fd: this.file.fd, offset: 0, length: stat.size };
        } else {
          player.url = path;
        }
        // 设 fdSrc/url 后状态从 idle 异步转 initialized，prepare 只接受
        // stopped/initialized；不等状态就调 prepare 真机直接报错
        // "The current state is idle"。先等 initialized 再 prepare。
        await waitForState(player, ['initialized', 'stopped'], 10000);
        await withTimeout(player.prepare(), 20000, '录音加载超时');
        await waitForState(player, ['prepared', 'playing', 'paused'], 10000);
        this.player = player;
        this.loadedPath = path;
        if (this.speed !== 1) {
          try { await player.setSpeed(speedMode(this.speed)); } catch (e) { }
        }
        return;
      } catch (error) {
        lastError = error instanceof Error ? error : new Error('播放器加载失败');
        await player.release().catch(() => undefined);
        if (this.file !== null) {
          await fs.close(this.file.fd).catch(() => undefined);
          this.file = null;
        }
      }
    }
    throw lastError !== null ? lastError : new Error('播放器加载失败');
  }

  private attachListeners(player: media.AVPlayer): void {
    player.on('timeUpdate', (time: number) => {
      if (this.onPosition !== null) {
        this.onPosition(time);
      }
    });
    player.on('stateChange', (state: string) => {
      if (state === 'completed' && this.onEnded !== null) {
        this.onEnded();
      }
    });
    player.on('error', (err: BusinessError) => {
      if (this.onError !== null) {
        this.onError(`播放出错（${err.code}）：${err.message}`);
      }
    });
  }
}

function waitForState(player: media.AVPlayer, targets: string[], timeoutMs: number): Promise<void> {
  if (targets.includes(player.state)) {
    return Promise.resolve();
  }
  return new Promise<void>((resolve: () => void, reject: (error: Error) => void) => {
    const timer = setTimeout(() => {
      reject(new Error(`播放器状态等待超时（当前 ${player.state}）`));
    }, timeoutMs);
    player.on('stateChange', (state: string) => {
      if (targets.includes(state)) {
        clearTimeout(timer);
        resolve();
      } else if (state === 'error') {
        clearTimeout(timer);
        reject(new Error('播放器加载出错'));
      }
    });
  });
}

function withTimeout(promise: Promise<void>, timeoutMs: number, message: string): Promise<void> {
  return new Promise<void>((resolve: () => void, reject: (error: Error) => void) => {
    const timer = setTimeout(() => reject(new Error(message)), timeoutMs);
    promise.then(() => {
      clearTimeout(timer);
      resolve();
    }).catch((error: Error) => {
      clearTimeout(timer);
      reject(error);
    });
  });
}

function speedMode(speed: number): media.PlaybackSpeed {
  if (speed <= 0.75) {
    return media.PlaybackSpeed.SPEED_FORWARD_0_75_X;
  }
  if (speed <= 1) {
    return media.PlaybackSpeed.SPEED_FORWARD_1_00_X;
  }
  if (speed <= 1.25) {
    return media.PlaybackSpeed.SPEED_FORWARD_1_25_X;
  }
  if (speed <= 1.5) {
    return media.PlaybackSpeed.SPEED_FORWARD_1_50_X;
  }
  return media.PlaybackSpeed.SPEED_FORWARD_2_00_X;
}
