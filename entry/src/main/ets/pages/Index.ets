import { abilityAccessCtrl, common, Permissions } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { NoteSummary, parseNoteSummary } from '../common/SummaryProtocol';
import { PhoneRecorder } from '../model/PhoneRecorder';
import { RecordingItem, RecordingRepository } from '../model/RecordingRepository';
import { SummaryClient } from '../model/SummaryClient';
import { TranscriptionQueue } from '../model/TranscriptionQueue';
import { TASK_DONE, TASK_FAILED, TASK_QUEUED, TranscriptionTask, taskStatusLabel } from '../common/TranscriptionTask';

const PERMISSIONS: Permissions[] = ['ohos.permission.MICROPHONE'];

@Entry
@Component
struct Index {
  @State recording: boolean = false;
  @State status: string = '准备录音';
  @State endpoint: string = '';
  @State model: string = '';
  @State apiKey: string = '';
  @State showSettings: boolean = false;
  @State showTranscript: boolean = false;
  @State items: RecordingItem[] = [];
  @State tasks: TranscriptionTask[] = [];
  @State selected: RecordingItem | null = null;
  @State transcript: string = '';
  @State gist: string = '';
  @State points: string[] = [];
  @State todos: string[] = [];
  private recorder = new PhoneRecorder();
  private repository?: RecordingRepository;
  private client?: SummaryClient;
  private queue?: TranscriptionQueue;

  aboutToAppear(): void {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    this.repository = new RecordingRepository(context.filesDir + '/recordings');
    this.client = new SummaryClient(context);
    this.queue = new TranscriptionQueue(this.repository, this.client);
    this.queue.onTaskChanged = (task: TranscriptionTask) => this.onTaskChanged(task);
    this.prepare(context);
  }

  build() {
    Scroll() {
      Column({ space: 14 }) {
        this.header()
        if (this.selected === null) {
          this.home()
        } else {
          this.detail()
        }
      }.width('100%').padding(20)
    }.width('100%').height('100%').backgroundColor('#F6F1E8')
  }

  @Builder
  header() {
    Row() {
      Column({ space: 2 }) {
        Text(this.selected === null ? '闪念' : '笔记').fontSize(28).fontWeight(FontWeight.Bold).fontColor('#241C16')
        Text(this.status).fontSize(13).fontColor('#8A7B6B').maxLines(2)
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      if (this.selected !== null) {
        Text('返回').fontSize(15).fontColor('#355C4A').onClick(() => this.closeNote())
      }
    }.width('100%')
  }

  @Builder
  home() {
    Column({ space: 12 }) {
      Row({ space: 12 }) {
        Button(this.recording ? '停止并保存' : '开始录音')
          .layoutWeight(1).height(48).backgroundColor('#355C4A').fontColor(Color.White)
          .onClick(() => this.toggle())
        Button('导入录音')
          .layoutWeight(1).height(48).backgroundColor('#FFFFFF').fontColor('#355C4A')
          .onClick(() => this.importPhoneRecording())
      }.width('100%')
      Text(this.showSettings ? '收起模型配置' : '模型配置')
        .fontSize(13).fontColor('#6B6258').onClick(() => this.showSettings = !this.showSettings)
      if (this.showSettings) {
        TextInput({ text: this.endpoint, placeholder: '模型接口地址' }).onChange((value: string) => this.endpoint = value)
        TextInput({ text: this.model, placeholder: '模型名称' }).onChange((value: string) => this.model = value)
        TextInput({ text: this.apiKey, placeholder: '接口密钥' }).type(InputType.Password).onChange((value: string) => this.apiKey = value)
        Button('保存模型配置').width('100%').backgroundColor('#355C4A').fontColor(Color.White).onClick(() => this.saveConfig())
      }
      if (this.items.length === 0) {
        Text('还没有笔记。录一段，或从手机录音里选一条。')
          .fontSize(15).fontColor('#8A7B6B').width('100%').padding(16)
      }
      ForEach(this.items, (item: RecordingItem) => {
        Column({ space: 6 }) {
          Text(cardTitle(item)).fontSize(18).fontWeight(FontWeight.Medium).fontColor('#241C16').maxLines(1)
          Text(cardGist(item.summary)).fontSize(14).fontColor('#6B6258').maxLines(2)
          Text(noteMeta(item) + this.taskSuffix(item.id)).fontSize(12).fontColor('#A89886')
        }.alignItems(HorizontalAlign.Start).width('100%').padding(16)
          .backgroundColor('#FFFFFF').borderRadius(16).onClick(() => this.open(item))
      }, (item: RecordingItem) => item.id)
    }.width('100%')
  }

  @Builder
  detail() {
    Column({ space: 14 }) {
      Text(this.selected!.title).fontSize(24).fontWeight(FontWeight.Bold).fontColor('#241C16').width('100%')
      Text(this.gist.length > 0 ? this.gist : '还没有提炼观点')
        .fontSize(16).fontColor('#355C4A').width('100%').padding(14).backgroundColor('#E7F0EA').borderRadius(14)
      if (this.points.length > 0) {
        Text('观点').fontSize(13).fontColor('#8A7B6B').width('100%')
        ForEach(this.points, (point: string, index: number) => {
          Row({ space: 10 }) {
            Text(`${index + 1}`).fontSize(13).fontColor('#FFFFFF').textAlign(TextAlign.Center)
              .width(22).height(22).borderRadius(11).backgroundColor('#355C4A')
            Text(point).fontSize(16).fontColor('#241C16').layoutWeight(1)
          }.width('100%').alignItems(VerticalAlign.Center)
        }, (point: string, index: number) => `${index}-${point}`)
      }
      if (this.todos.length > 0) {
        Text('待办').fontSize(13).fontColor('#8A7B6B').width('100%')
        ForEach(this.todos, (todo: string, index: number) => {
          Text(todo).fontSize(15).fontColor('#241C16').width('100%').padding(12)
            .backgroundColor('#FFFFFF').borderRadius(12)
        }, (todo: string, index: number) => `${index}-${todo}`)
      }
      if (this.taskOf(this.selected!.id) !== null) {
        Text(taskStatusLabel(this.taskOf(this.selected!.id)) +
          (this.taskOf(this.selected!.id)!.status === TASK_FAILED ? `：${this.taskOf(this.selected!.id)!.error}` : ''))
          .fontSize(13).fontColor('#8A7B6B').width('100%')
      }
      if (this.transcript.trim().length === 0) {
        Button(this.taskOf(this.selected!.id)?.status === TASK_FAILED ? '重试转写' : '开始转写')
          .width('100%').height(44).backgroundColor('#FFFFFF').fontColor('#355C4A')
          .onClick(() => this.enqueueTranscription(this.selected!.id))
      }
      Button(this.gist.length > 0 ? '重新提炼' : '提炼观点')
        .width('100%').height(48).backgroundColor('#355C4A').fontColor(Color.White).onClick(() => this.summarize())
      Text(this.showTranscript ? '收起原文' : '查看转写')
        .fontSize(13).fontColor('#6B6258').onClick(() => this.showTranscript = !this.showTranscript)
      if (this.showTranscript) {
        TextArea({ text: this.transcript, placeholder: '转写会出现在这里' }).height(140)
          .onChange((value: string) => this.transcript = value)
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  private async prepare(context: common.UIAbilityContext): Promise<void> {
    await fs.mkdir(context.filesDir + '/recordings').catch(() => undefined);
    const config = await this.client!.load();
    this.endpoint = config.endpoint;
    this.model = config.model;
    this.apiKey = config.apiKey;
    this.items = await this.repository!.list();
    const loaded: TranscriptionTask[] = [];
    for (let index = 0; index < this.items.length; index++) {
      const task = await this.queue!.loadTask(this.items[index].id);
      if (task !== null) {
        loaded.push(task);
      }
    }
    this.tasks = loaded;
    // 重启后自动续跑排队中的任务；已完成任务补回填转写。
    for (let index = 0; index < loaded.length; index++) {
      if (loaded[index].status === TASK_QUEUED) {
        await this.enqueueTranscription(loaded[index].recordingId);
      } else if (loaded[index].status === TASK_DONE) {
        await this.applyFinishedTranscript(loaded[index].recordingId);
      }
    }
  }

  private async toggle(): Promise<void> {
    try {
      if (!this.recording) {
        await this.permit();
        await this.recorder.start();
        this.recording = true;
        this.status = '正在录音';
      } else {
        const capture = await this.recorder.stop();
        const item = await this.repository!.save(capture.pcm, capture.durationMs);
        this.items = await this.repository!.list();
        this.showNote(item);
        await this.enqueueTranscription(item.id);
        this.recording = false;
        this.status = '录音已保存';
      }
    } catch (error) {
      this.status = errorMessage(error);
    }
  }

  private async importPhoneRecording(): Promise<void> {
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const item = await this.repository!.importPhoneRecording(context);
      this.items = await this.repository!.list();
      this.showNote(item);
      this.status = '已导入，正在排队转写';
      await this.enqueueTranscription(item.id);
    } catch (error) {
      this.status = errorMessage(error);
    }
  }

  private async permit(): Promise<void> {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const manager = abilityAccessCtrl.createAtManager();
    const result = await manager.requestPermissionsFromUser(context, PERMISSIONS);
    if (result.authResults.some((code: number) => code !== 0)) {
      throw new Error('需要麦克风权限才能录音');
    }
  }

  private async saveConfig(): Promise<void> {
    try {
      await this.client!.save({ endpoint: this.endpoint, model: this.model, apiKey: this.apiKey });
      this.status = '模型配置已保存';
      this.showSettings = false;
    } catch (error) {
      this.status = errorMessage(error);
    }
  }

  private async open(item: RecordingItem): Promise<void> {
    this.showNote(item);
    this.status = item.summary.length > 0 ? '已打开笔记' : '还没有提炼';
  }

  private showNote(item: RecordingItem): void {
    const note = parseNoteSummary(item.summary);
    this.selected = item;
    this.transcript = item.transcript;
    this.apply(note);
    this.showTranscript = false;
  }

  private closeNote(): void {
    this.selected = null;
    this.status = this.items.length > 0 ? '选一条笔记' : '准备录音';
  }

  private apply(note: NoteSummary): void {
    this.gist = note.gist;
    this.points = note.points;
    this.todos = note.todos;
  }

  private taskOf(id: string): TranscriptionTask | null {
    for (let index = 0; index < this.tasks.length; index++) {
      if (this.tasks[index].recordingId === id) {
        return this.tasks[index];
      }
    }
    return null;
  }

  private taskSuffix(id: string): string {
    const label = taskStatusLabel(this.taskOf(id));
    return label.length > 0 ? `  ${label}` : '';
  }

  private async enqueueTranscription(id: string): Promise<void> {
    try {
      const task = await this.queue!.enqueue(id);
      this.upsertTask(task);
      this.status = taskStatusLabel(task);
    } catch (error) {
      this.status = errorMessage(error);
    }
  }

  private upsertTask(task: TranscriptionTask): void {
    const next: TranscriptionTask[] = [];
    let replaced = false;
    for (let index = 0; index < this.tasks.length; index++) {
      if (this.tasks[index].recordingId === task.recordingId) {
        next.push(task);
        replaced = true;
      } else {
        next.push(this.tasks[index]);
      }
    }
    if (!replaced) {
      next.push(task);
    }
    this.tasks = next;
  }

  private onTaskChanged(task: TranscriptionTask): void {
    this.upsertTask(task);
    if (this.selected !== null && this.selected.id === task.recordingId) {
      this.status = task.status === TASK_FAILED ? task.error : taskStatusLabel(task);
    }
    if (task.status === TASK_DONE) {
      this.applyFinishedTranscript(task.recordingId);
    }
  }

  private async applyFinishedTranscript(id: string): Promise<void> {
    const transcript = await this.queue!.mergedTranscript(id);
    if (transcript.length === 0) {
      return;
    }
    const items = await this.repository!.list();
    for (let index = 0; index < items.length; index++) {
      if (items[index].id === id && items[index].transcript !== transcript) {
        items[index].transcript = transcript;
        await this.repository!.update(items[index]);
      }
    }
    this.items = await this.repository!.list();
    if (this.selected !== null && this.selected.id === id) {
      this.transcript = transcript;
      this.status = '转写完成，可以提炼观点';
    }
  }

  private async summarize(): Promise<void> {
    const current = this.selected;
    if (current === null) {
      return;
    }
    try {
      let transcript = this.transcript.trim();
      if (transcript.length === 0) {
        await this.enqueueTranscription(current.id);
        this.status = '已加入转写队列，转写完成后点提炼观点';
        return;
      }
      this.status = '正在提炼观点';
      const summary = await this.client!.summarize(transcript);
      const note = parseNoteSummary(summary);
      current.transcript = transcript;
      current.summary = summary;
      if (note.title.length > 0) {
        current.title = note.title;
      }
      this.selected = current;
      this.apply(note);
      await this.repository!.update(current);
      this.items = await this.repository!.list();
      this.status = '观点已保存';
    } catch (error) {
      this.status = errorMessage(error);
    }
  }
}

function cardTitle(item: RecordingItem): string {
  const note = parseNoteSummary(item.summary);
  return note.title.length > 0 ? note.title : item.title;
}

function cardGist(summary: string): string {
  if (summary.length === 0) {
    return '等待提炼观点';
  }
  const gist = parseNoteSummary(summary).gist;
  return gist.length > 0 ? gist : '等待提炼观点';
}

function noteMeta(item: RecordingItem): string {
  const time = item.createdAt.replace('T', ' ').slice(5, 16);
  const length = noteLength(item.durationMs);
  return length.length > 0 ? `${time}  ${length}` : time;
}

function noteLength(durationMs: number): string {
  if (durationMs <= 0) {
    return '';
  }
  const seconds = Math.floor(durationMs / 1000);
  const minutes = Math.floor(seconds / 60);
  const remain = seconds % 60;
  return remain < 10 ? `${minutes}:0${remain}` : `${minutes}:${remain}`;
}

function errorMessage(error: Object): string {
  return error instanceof Error ? error.message : '操作失败';
}
