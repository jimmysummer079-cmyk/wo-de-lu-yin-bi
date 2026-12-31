import {
  TranscriptChapter, TranscriptSegment, activeSegmentIndex, applyHotwordsToSegments,
  buildChapters, distinctSpeakers, editSegmentText, formatTimestamp, parseHotwords,
  renameSpeaker, segmentsToText
} from '../common/Transcript';
import { AudioPlayer } from '../model/AudioPlayer';

// 转写体验：章节速览、点句跳播字音同步、逐段编辑、说话人改名、热词纠错。
// 时间轴为估算时明示；接口带时间戳/说话人时自动用真值（见 Transcript.ets）。
@Component
export struct TranscriptView {
  @Prop segments: TranscriptSegment[] = [];
  @Prop audioPath: string = '';
  @Prop hotwords: string = '';
  onSave: (segments: TranscriptSegment[], text: string) => void = () => undefined;
  @State playing: boolean = false;
  @State positionMs: number = 0;
  @State editingIndex: number = -1;
  @State draft: string = '';
  @State renamingSpeakerId: string = '';
  @State speakerDraft: string = '';
  @State notice: string = '';
  private player = new AudioPlayer();

  aboutToDisappear(): void {
    this.player.release();
  }

  build() {
    Column({ space: 10 }) {
      if (this.segments.length === 0) {
        Text('转写完成后，这里按句显示，点任意一句跳到对应录音位置。')
          .fontSize(14).fontColor('#8A7B6B').width('100%')
      } else {
        this.controls()
        this.chapters()
        if (this.isEstimated()) {
          Text('当前接口未返回时间戳，时间按字数估算，点句跳转为近似位置。')
            .fontSize(12).fontColor('#A89886').width('100%')
        }
        if (this.notice.length > 0) {
          Text(this.notice).fontSize(12).fontColor('#355C4A').width('100%')
        }
        ForEach(this.segments, (segment: TranscriptSegment) => {
          this.segmentRow(segment)
        }, (segment: TranscriptSegment) => `${segment.id}-${segment.text}-${segment.speakerName}`)
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  @Builder
  controls() {
    Row({ space: 10 }) {
      Button(this.playing ? '暂停' : '播放')
        .height(40).backgroundColor('#355C4A').fontColor(Color.White)
        .onClick(() => this.togglePlay())
      Text(`${formatTimestamp(this.positionMs)} / ${formatTimestamp(this.totalMs())}`)
        .fontSize(13).fontColor('#6B6258')
      Text('热词纠错').fontSize(13).fontColor('#355C4A')
        .onClick(() => this.applyHotwordFix())
    }.width('100%').alignItems(VerticalAlign.Center)
  }

  @Builder
  chapters() {
    if (buildChapters(this.segments).length > 1) {
      Text('章节速览').fontSize(13).fontColor('#8A7B6B').width('100%')
      ForEach(buildChapters(this.segments), (chapter: TranscriptChapter) => {
        Row({ space: 10 }) {
          Text(formatTimestamp(chapter.startMs)).fontSize(12).fontColor('#355C4A')
          Text(chapter.title).fontSize(14).fontColor('#241C16').layoutWeight(1).maxLines(1)
        }.width('100%').padding(10).backgroundColor('#FFFFFF').borderRadius(10)
          .onClick(() => this.jumpTo(this.segments[chapter.segmentIndex]))
      }, (chapter: TranscriptChapter) => `${chapter.segmentIndex}-${chapter.startMs}`)
    }
  }

  @Builder
  segmentRow(segment: TranscriptSegment) {
    Column({ space: 6 }) {
      Row({ space: 8 }) {
        Text(formatTimestamp(segment.startMs)).fontSize(12).fontColor('#355C4A')
          .onClick(() => this.jumpTo(segment))
        Text(segment.speakerName).fontSize(12).fontColor('#8A7B6B')
          .onClick(() => {
            this.renamingSpeakerId = segment.speakerId;
            this.speakerDraft = segment.speakerName;
          })
        if (segment.edited) {
          Text('已修正').fontSize(11).fontColor('#A89886')
        }
        Text(this.editingIndex === segment.index ? '取消' : '编辑')
          .fontSize(12).fontColor('#355C4A')
          .onClick(() => {
            this.editingIndex = this.editingIndex === segment.index ? -1 : segment.index;
            this.draft = segment.text;
          })
      }.width('100%')
      if (this.renamingSpeakerId === segment.speakerId) {
        Row({ space: 8 }) {
          TextInput({ text: this.speakerDraft, placeholder: '说话人名字' })
            .layoutWeight(1).onChange((value: string) => this.speakerDraft = value)
          Button('保存名字').height(36).backgroundColor('#355C4A').fontColor(Color.White)
            .onClick(() => this.saveSpeakerName(segment.speakerId))
        }.width('100%')
      }
      if (this.editingIndex === segment.index) {
        TextArea({ text: this.draft }).height(90).width('100%')
          .onChange((value: string) => this.draft = value)
        Button('保存修正').width('100%').height(40)
          .backgroundColor('#355C4A').fontColor(Color.White)
          .onClick(() => this.saveEdit(segment.index))
      } else {
        Text(segment.text).fontSize(15)
          .fontColor(this.isActive(segment) ? '#355C4A' : '#241C16')
          .fontWeight(this.isActive(segment) ? FontWeight.Bold : FontWeight.Normal)
          .width('100%').onClick(() => this.jumpTo(segment))
      }
    }.width('100%').alignItems(HorizontalAlign.Start).padding(12)
      .backgroundColor(this.isActive(segment) ? '#E7F0EA' : '#FFFFFF').borderRadius(12)
  }

  private isEstimated(): boolean {
    return this.segments.length > 0 && this.segments[0].estimated;
  }

  private totalMs(): number {
    return this.segments.length === 0 ? 0 : this.segments[this.segments.length - 1].endMs;
  }

  private isActive(segment: TranscriptSegment): boolean {
    return this.playing && activeSegmentIndex(this.segments, this.positionMs) === segment.index;
  }

  private async togglePlay(): Promise<void> {
    try {
      if (this.playing) {
        await this.player.pause();
        this.playing = false;
      } else {
        await this.startAt(this.positionMs);
      }
    } catch (error) {
      this.notice = '播放失败，录音文件可能已损坏。';
      this.playing = false;
    }
  }

  private async jumpTo(segment: TranscriptSegment): Promise<void> {
    this.positionMs = segment.startMs;
    try {
      await this.startAt(segment.startMs);
    } catch (error) {
      this.notice = '播放失败，录音文件可能已损坏。';
      this.playing = false;
    }
  }

  private async startAt(positionMs: number): Promise<void> {
    if (this.audioPath.length === 0) {
      this.notice = '录音文件还没准备好。';
      return;
    }
    this.player.onPosition = (time: number) => {
      this.positionMs = time;
    };
    this.player.onEnded = () => {
      this.playing = false;
      this.positionMs = 0;
    };
    await this.player.playFrom(this.audioPath, positionMs);
    this.playing = true;
  }

  private saveEdit(index: number): void {
    const next = editSegmentText(this.segments, index, this.draft);
    this.editingIndex = -1;
    this.notice = '修正已保存，提炼观点会用修正后的转写。';
    this.onSave(next, segmentsToText(next));
  }

  private saveSpeakerName(speakerId: string): void {
    const next = renameSpeaker(this.segments, speakerId, this.speakerDraft);
    this.renamingSpeakerId = '';
    this.notice = distinctSpeakers(next).length > 1 ?
      '说话人名字已更新。' : '说话人名字已更新（接口未区分说话人时全篇同一人）。';
    this.onSave(next, segmentsToText(next));
  }

  private applyHotwordFix(): void {
    const entries = parseHotwords(this.hotwords);
    if (entries.length === 0) {
      this.notice = '先在模型配置里填热词，一行一个，纠错写「误写=正词」。';
      return;
    }
    const next = applyHotwordsToSegments(this.segments, entries);
    this.notice = '已按热词表纠错并保存。';
    this.onSave(next, segmentsToText(next));
  }
}
