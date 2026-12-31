import { media } from '@kit.MediaKit';
import { fileIo as fs } from '@kit.CoreFileKit';

// 字音同步播放器：AVPlayer 按文件描述符播放沙箱内录音，支持点句跳转。
// 仅为转写定位服务（播放/暂停/跳转/进度回调）；倍速、列表播放等归录音播放切片。
export class AudioPlayer {
  private player: media.AVPlayer | null = null;
  private file: fs.File | null = null;
  private loadedPath: string = '';
  onPosition: ((positionMs: number) => void) | null = null;
  onEnded: (() => void) | null = null;

  async playFrom(path: string, positionMs: number): Promise<void> {
    if (this.player === null || this.loadedPath !== path) {
      await this.load(path);
    }
    const player = this.player!;
    if (positionMs > 0) {
      player.seek(positionMs, media.SeekMode.SEEK_PREV_SYNC);
    }
    await player.play();
  }

  async pause(): Promise<void> {
    if (this.player !== null && this.player.state === 'playing') {
      await this.player.pause();
    }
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
  }
}
