import { media } from '@kit.MediaKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { clampSeek } from '../common/Playback';

// 录音播放器：AVPlayer 按文件描述符播放沙箱内录音。
// 支持播放/暂停/跳转/进度回调/倍速；转写点句跳播与详情/列表播放共用。
export class AudioPlayer {
  private player: media.AVPlayer | null = null;
  private file: fs.File | null = null;
  private loadedPath: string = '';
  private speed: number = 1;
  onPosition: ((positionMs: number) => void) | null = null;
  onEnded: (() => void) | null = null;

  async playFrom(path: string, positionMs: number): Promise<void> {
    if (this.player === null || this.loadedPath !== path) {
      await this.load(path);
    }
    const player = this.player!;
    const target = clampSeek(positionMs, player.duration);
    if (target > 0 || player.currentTime > 0) {
      player.seek(target, media.SeekMode.SEEK_PREV_SYNC);
    }
    await player.play();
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
    if (this.player !== null) {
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
    this.file = await fs.open(path, fs.OpenMode.READ_ONLY);
    const player = await media.createAVPlayer();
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
    player.fdSrc = { fd: this.file.fd, offset: 0, length: stat.size };
    await player.prepare();
    this.player = player;
    this.loadedPath = path;
    if (this.speed !== 1) {
      await player.setSpeed(speedMode(this.speed)).catch(() => undefined);
    }
  }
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
