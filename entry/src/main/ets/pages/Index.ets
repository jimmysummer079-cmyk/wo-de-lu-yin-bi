import { abilityAccessCtrl, common, Permissions } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { NoteSummary, normalizeNoteFields, parseNoteSummary } from '../common/SummaryProtocol';
import { DailyReview, NOTE_TEMPLATES, NoteFolder, NoteSection, NoteTemplate, OpenTodoRef, TodoItem, addTag, allTags, dailyReview, defaultTemplateId, filterNotes, mergeTodos, normalizeTags, openTodoCount, removeTag, templateById, todayPrefixOf, toggleTodo } from '../common/NoteOrganization';
import { PhoneRecorder } from '../model/PhoneRecorder';
import { RecordingItem, RecordingRepository } from '../model/RecordingRepository';
import { SummaryClient } from '../model/SummaryClient';
import { TranscriptionQueue } from '../model/TranscriptionQueue';
import { exportMarkdown, shareNote } from '../model/NoteExporter';
import { BackupManager } from '../model/BackupManager';
import { PRIVACY_TEXT } from '../common/DataSafety';
import { TASK_DONE, TASK_FAILED, TASK_QUEUED, TranscriptionTask, taskStatusLabel } from '../common/TranscriptionTask';
import { TranscriptSegment, segmentsFromText } from '../common/Transcript';
import { TranscriptView } from './TranscriptView';
import { AudioPlayer } from '../model/AudioPlayer';
import { formatTimestamp } from '../common/Transcript';
import { nextSpeed, speedLabel } from '../common/Playback';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { wantAgent } from '@kit.AbilityKit';

const PERMISSIONS: Permissions[] = ['ohos.permission.MICROPHONE'];

@Entry
@Component
struct Index {
  @State recording: boolean = false;
  @State recordingPaused: boolean = false;
  @State recordingElapsedMs: number = 0;
  @State recordingMarkers: number = 0;
  @State playingId: string = '';
  @State loadedId: string = '';
  @State playPositionMs: number = 0;
  @State playDurationMs: number = 0;
  @State playSpeed: number = 1;
  @State playLoadingId: string = '';
  @State playStatus: string = '';
  @State confirmDelete: boolean = false;
  @State status: string = '准备录音';
  @State endpoint: string = '';
  @State model: string = '';
  @State apiKey: string = '';
  @State hotwords: string = '';
  @State segments: TranscriptSegment[] = [];
  @State audioPath: string = '';
  @State showSettings: boolean = false;
  @State showQuickNote: boolean = false;
  @State quickText: string = '';
  @State showTranscript: boolean = false;
  @State items: RecordingItem[] = [];
  @State tasks: TranscriptionTask[] = [];
  @State selected: RecordingItem | null = null;
  @State transcript: string = '';
  @State gist: string = '';
  @State points: string[] = [];
  @State todos: string[] = [];
  @State todoItems: TodoItem[] = [];
  @State sections: NoteSection[] = [];
  @State tags: string[] = [];
  @State cleanedText: string = '';
  @State showCleaned: boolean = false;
  @State templateId: string = 'meeting';
  @State folders: NoteFolder[] = [];
  @State searchQuery: string = '';
  @State folderFilter: string = '';
  @State tagFilter: string = '';
  @State newFolderName: string = '';
  @State newTag: string = '';
  @State confirmRegenerate: boolean = false;
  @State selectedFolderId: string = '';
  private recorder = new PhoneRecorder();
  private repository?: RecordingRepository;
  private client?: SummaryClient;
  private queue?: TranscriptionQueue;
  private backup?: BackupManager;
  private player = new AudioPlayer();
  private recordTimer: number = -1;

  aboutToAppear(): void {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    this.repository = new RecordingRepository(context.filesDir + '/recordings');
    this.client = new SummaryClient(context);
    this.queue = new TranscriptionQueue(this.repository, this.client);
    this.backup = new BackupManager(context.filesDir + '/recordings', context.filesDir + '/backups/latest');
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
      // 一键录音大按钮：点一下开录，再点停止保存并自动排队转写。
      Column({ space: 8 }) {
        Button(this.recording ? '■' : '●')
          .width(96).height(96).borderRadius(48).fontSize(34)
          .backgroundColor(this.recording ? '#B3402A' : '#355C4A').fontColor(Color.White)
          .onClick(() => this.toggle())
        Text(this.recording ?
          `${this.recordingPaused ? '已暂停' : '正在录音'} ${formatTimestamp(this.recordingElapsedMs)}` +
            (this.recordingMarkers > 0 ? ` · 标记 ${this.recordingMarkers}` : '') :
          '点按开始录音')
          .fontSize(13).fontColor('#8A7B6B')
        if (this.recording) {
          Row({ space: 12 }) {
            Button(this.recordingPaused ? '继续' : '暂停')
              .layoutWeight(1).height(44).backgroundColor('#FFFFFF').fontColor('#355C4A')
              .onClick(() => this.togglePause())
            Button('标记')
              .layoutWeight(1).height(44).backgroundColor('#FFFFFF').fontColor('#355C4A')
              .onClick(() => this.markRecording())
            Button('停止保存')
              .layoutWeight(1).height(44).backgroundColor('#B3402A').fontColor(Color.White)
              .onClick(() => this.toggle())
          }.width('100%')
        }
      }.width('100%').alignItems(HorizontalAlign.Center).padding(8)
      Row({ space: 12 }) {
        Button('导入录音')
          .layoutWeight(1).height(48).backgroundColor('#FFFFFF').fontColor('#355C4A')
          .onClick(() => this.importPhoneRecording())
        Button(this.showQuickNote ? '收起速记' : '文字速记')
          .layoutWeight(1).height(48).backgroundColor('#FFFFFF').fontColor('#355C4A')
          .onClick(() => this.showQuickNote = !this.showQuickNote)
      }.width('100%')
      if (this.showQuickNote) {
        TextArea({ text: this.quickText, placeholder: '随手记一句，保存后可提炼、导出、分享' })
          .height(110).onChange((value: string) => this.quickText = value)
        Button('保存速记').width('100%').height(44)
          .backgroundColor('#355C4A').fontColor(Color.White).onClick(() => this.saveQuickNote())
      }
      this.modelSettings()
      this.dailyReviewCard()
      TextInput({ text: this.searchQuery, placeholder: '搜索标题、摘要、正文、标签' })
        .onChange((value: string) => this.searchQuery = value)
      Scroll() {
        Row({ space: 8 }) {
          this.chip('全部', this.folderFilter === '', () => this.folderFilter = '')
          this.chip('未分类', this.folderFilter === '__none', () => this.folderFilter = '__none')
          ForEach(this.folders, (folder: NoteFolder) => {
            this.chip(folder.name, this.folderFilter === folder.id, () => this.folderFilter = folder.id)
          }, (folder: NoteFolder) => folder.id)
        }
      }.scrollable(ScrollDirection.Horizontal).width('100%')
      Row({ space: 8 }) {
        TextInput({ text: this.newFolderName, placeholder: '新建文件夹' }).layoutWeight(1)
          .onChange((value: string) => this.newFolderName = value)
        Button('新建').backgroundColor('#FFFFFF').fontColor('#355C4A').onClick(() => this.createFolder())
        if (this.folderFilter.length > 0 && this.folderFilter !== '__none') {
          Button('删除此文件夹').backgroundColor('#FFFFFF').fontColor('#B04A3A').onClick(() => this.deleteFolder())
        }
      }.width('100%')
      if (allTags(this.items).length > 0) {
        Scroll() {
          Row({ space: 8 }) {
            ForEach(allTags(this.items), (tag: string) => {
              this.chip(`#${tag}`, this.tagFilter === tag,
                () => this.tagFilter = this.tagFilter === tag ? '' : tag)
            }, (tag: string) => tag)
          }
        }.scrollable(ScrollDirection.Horizontal).width('100%')
      }
      if (this.items.length === 0) {
        Text('还没有笔记。录一段，或从手机录音里选一条。')
          .fontSize(15).fontColor('#8A7B6B').width('100%').padding(16)
      } else if (this.visibleItems().length === 0) {
        Text('没有符合筛选的笔记，换个关键词或清除筛选试试。')
          .fontSize(15).fontColor('#8A7B6B').width('100%').padding(16)
      }
      ForEach(this.visibleItems(), (item: RecordingItem) => {
        Row({ space: 10 }) {
        Column({ space: 6 }) {
          Text(cardTitle(item)).fontSize(18).fontWeight(FontWeight.Medium).fontColor('#241C16').maxLines(1)
          Text(cardGist(item)).fontSize(14).fontColor('#6B6258').maxLines(2)
          if (item.tags.length > 0) {
            Text(item.tags.map((tag: string) => `#${tag}`).join('  '))
              .fontSize(12).fontColor('#355C4A').maxLines(1)
          }
          Text(noteMeta(item) + this.folderSuffix(item) + this.todoSuffix(item) + this.taskSuffix(item.id))
            .fontSize(12).fontColor('#A89886')
        }.alignItems(HorizontalAlign.Start).layoutWeight(1).padding(16)
          .backgroundColor('#FFFFFF').borderRadius(16).onClick(() => this.open(item))
        if (item.source !== 'text') {
          Button(this.playingId === item.id ? '⏸' : '▶')
            .width(48).height(48).borderRadius(24).fontSize(18)
            .backgroundColor('#355C4A').fontColor(Color.White)
            .onClick(() => this.toggleListPlay(item))
        }
        }.width('100%').alignItems(VerticalAlign.Center)
      }, (item: RecordingItem) => item.id)
    }.width('100%')
  }

  @Builder
  modelSettings() {
    Column({ space: 10 }) {
      Text(this.showSettings ? '收起模型配置' :
        (this.apiKey.length > 0 ? '模型配置（已配置）' : '模型配置（未配置密钥，转写前先填）'))
        .fontSize(14).fontColor('#355C4A').width('100%')
        .onClick(() => this.showSettings = !this.showSettings)
      if (this.showSettings) {
        TextInput({ text: this.endpoint, placeholder: '模型接口地址' }).onChange((value: string) => this.endpoint = value)
        TextInput({ text: this.model, placeholder: '模型名称' }).onChange((value: string) => this.model = value)
        TextInput({ text: this.apiKey, placeholder: '接口密钥（留空不改已保存的）' }).type(InputType.Password).onChange((value: string) => this.apiKey = value)
        Text('热词词表：一行一个专有名词；纠错写「误写=正词」，如 鸿蒙录音笔、闪念贝壳').fontSize(12).fontColor('#8A7B6B').width('100%')
        TextArea({ text: this.hotwords, placeholder: '热词，一行一个' }).height(80)
          .onChange((value: string) => this.hotwords = value)
        Button('保存模型配置').width('100%').backgroundColor('#355C4A').fontColor(Color.White).onClick(() => this.saveConfig())
        Text(PRIVACY_TEXT).fontSize(12).fontColor('#8A7B6B').width('100%')
        Row({ space: 12 }) {
          Button('创建备份').layoutWeight(1).backgroundColor('#FFFFFF').fontColor('#355C4A')
            .onClick(() => this.createBackup())
          Button('校验备份').layoutWeight(1).backgroundColor('#FFFFFF').fontColor('#355C4A')
            .onClick(() => this.verifyBackup())
        }.width('100%')
      }
    }.width('100%')
  }

  @Builder
  detail() {
    Column({ space: 14 }) {
      Text(this.selected!.title).fontSize(24).fontWeight(FontWeight.Bold).fontColor('#241C16').width('100%')
      Text(this.gist.length > 0 ? this.gist : '还没有提炼观点')
        .fontSize(16).fontColor('#355C4A').width('100%').padding(14).backgroundColor('#E7F0EA').borderRadius(14)
      if (this.selected!.source !== 'text') {
        this.playerBar()
      }
      if (this.sections.length > 0) {
        ForEach(this.sections, (section: NoteSection) => {
          Column({ space: 6 }) {
            Text(section.heading).fontSize(13).fontColor('#8A7B6B').width('100%')
            ForEach(section.items, (point: string, index: number) => {
              Row({ space: 10 }) {
                Text(`${index + 1}`).fontSize(13).fontColor('#FFFFFF').textAlign(TextAlign.Center)
                  .width(22).height(22).borderRadius(11).backgroundColor('#355C4A')
                Text(point).fontSize(16).fontColor('#241C16').layoutWeight(1)
              }.width('100%').alignItems(VerticalAlign.Center)
            }, (point: string, index: number) => `${section.heading}-${index}-${point}`)
          }.width('100%').alignItems(HorizontalAlign.Start)
        }, (section: NoteSection) => section.heading)
      } else if (this.points.length > 0) {
        Text('观点').fontSize(13).fontColor('#8A7B6B').width('100%')
        ForEach(this.points, (point: string, index: number) => {
          Row({ space: 10 }) {
            Text(`${index + 1}`).fontSize(13).fontColor('#FFFFFF').textAlign(TextAlign.Center)
              .width(22).height(22).borderRadius(11).backgroundColor('#355C4A')
            Text(point).fontSize(16).fontColor('#241C16').layoutWeight(1)
          }.width('100%').alignItems(VerticalAlign.Center)
        }, (point: string, index: number) => `${index}-${point}`)
      }
      if (this.todoItems.length > 0) {
        Text('待办（点一下勾选）').fontSize(13).fontColor('#8A7B6B').width('100%')
        ForEach(this.todoItems, (todo: TodoItem) => {
          Row({ space: 10 }) {
            Text(todo.done ? '✓' : '○').fontSize(16).fontColor(todo.done ? '#355C4A' : '#A89886')
            Text(todo.dueText.length > 0 ? `${todo.text}（${todo.dueText}）` : todo.text)
              .fontSize(15).fontColor(todo.done ? '#A89886' : '#241C16').layoutWeight(1)
              .decoration({ type: todo.done ? TextDecorationType.LineThrough : TextDecorationType.None })
          }.width('100%').padding(12).backgroundColor('#FFFFFF').borderRadius(12)
            .onClick(() => this.toggleTodoItem(todo.id))
        }, (todo: TodoItem) => todo.id)
      }
      Text('纪要模板').fontSize(13).fontColor('#8A7B6B').width('100%')
      Row({ space: 8 }) {
        ForEach(NOTE_TEMPLATES, (template: NoteTemplate) => {
          this.chip(template.label, this.templateId === template.id, () => this.templateId = template.id)
        }, (template: NoteTemplate) => template.id)
      }.width('100%')
      Text('标签（点标签删除）').fontSize(13).fontColor('#8A7B6B').width('100%')
      if (this.tags.length > 0) {
        Scroll() {
          Row({ space: 8 }) {
            ForEach(this.tags, (tag: string) => {
              this.chip(`#${tag} ×`, false, () => this.removeTagItem(tag))
            }, (tag: string) => tag)
          }
        }.scrollable(ScrollDirection.Horizontal).width('100%')
      }
      Row({ space: 8 }) {
        TextInput({ text: this.newTag, placeholder: '添加标签' }).layoutWeight(1)
          .onChange((value: string) => this.newTag = value)
        Button('添加').backgroundColor('#FFFFFF').fontColor('#355C4A').onClick(() => this.addTagItem())
      }.width('100%')
      Text('文件夹').fontSize(13).fontColor('#8A7B6B').width('100%')
      Scroll() {
        Row({ space: 8 }) {
          this.chip('未分类', this.selectedFolderId === '', () => this.moveToFolder(''))
          ForEach(this.folders, (folder: NoteFolder) => {
            this.chip(folder.name, this.selectedFolderId === folder.id, () => this.moveToFolder(folder.id))
          }, (folder: NoteFolder) => folder.id)
        }
      }.scrollable(ScrollDirection.Horizontal).width('100%')
      if (this.taskOf(this.selected!.id) !== null) {
        Text(taskStatusLabel(this.taskOf(this.selected!.id)) +
          (this.taskOf(this.selected!.id)!.status === TASK_FAILED ? `：${this.taskOf(this.selected!.id)!.error}` : ''))
          .fontSize(13).fontColor('#8A7B6B').width('100%')
      }
      this.modelSettings()
      if (this.selected!.source !== 'text' && this.transcript.trim().length === 0) {
        Button(this.taskOf(this.selected!.id)?.status === TASK_FAILED ? '重试转写' : '开始转写')
          .width('100%').height(44).backgroundColor('#FFFFFF').fontColor('#355C4A')
          .onClick(() => this.enqueueTranscription(this.selected!.id))
      }
      Button(this.confirmRegenerate ? '确认重新生成（覆盖当前纪要）' : (this.gist.length > 0 ? '重新提炼' : '提炼观点'))
        .width('100%').height(48).backgroundColor('#355C4A').fontColor(Color.White).onClick(() => this.summarize())
      if (this.cleanedText.length > 0) {
        Text(this.showCleaned ? '收起去口头禅正文' : '查看去口头禅正文')
          .fontSize(13).fontColor('#6B6258').onClick(() => this.showCleaned = !this.showCleaned)
        if (this.showCleaned) {
          Text(this.cleanedText).fontSize(15).fontColor('#241C16').width('100%').padding(14)
            .backgroundColor('#FFFFFF').borderRadius(14)
        }
      }
      Row({ space: 12 }) {
        Button('导出 Markdown')
          .layoutWeight(1).height(44).backgroundColor('#FFFFFF').fontColor('#355C4A')
          .onClick(() => this.exportCurrent())
        Button('系统分享')
          .layoutWeight(1).height(44).backgroundColor('#FFFFFF').fontColor('#355C4A')
          .onClick(() => this.shareCurrent())
      }.width('100%')
      Button(this.confirmDelete ? '确认删除（录音与纪要一并删除，不可恢复）' : '删除这条笔记')
        .width('100%').height(44).backgroundColor('#FFFFFF').fontColor('#B04A3A')
        .onClick(() => this.deleteSelected())
      Text(this.showTranscript ? '收起转写' : '查看转写（点句跳播、可修正）')
        .fontSize(13).fontColor('#6B6258').onClick(() => this.showTranscript = !this.showTranscript)
      if (this.showTranscript) {
        TranscriptView({
          segments: this.segments,
          audioPath: this.audioPath,
          hotwords: this.hotwords,
          onSave: (segments: TranscriptSegment[], text: string) => this.saveSegments(segments, text)
        })
      }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  private async prepare(context: common.UIAbilityContext): Promise<void> {
    await fs.mkdir(context.filesDir + '/recordings').catch(() => undefined);
    const config = await this.client!.load();
    this.endpoint = config.endpoint;
    this.model = config.model;
    this.apiKey = config.apiKey;
    this.hotwords = await this.client!.loadHotwords();
    this.items = await this.repository!.list();
    this.folders = await this.repository!.listFolders();
    if (this.repository!.warnings.length > 0) {
      this.status = this.repository!.warnings[0];
    }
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
        await this.stopPlayback();
        await this.recorder.start();
        this.recording = true;
        this.recordingPaused = false;
        this.recordingElapsedMs = 0;
        this.recordingMarkers = 0;
        this.startRecordTimer();
        const background = await this.startBackgroundRecording();
        this.status = background ? '正在录音（已申请后台录音，切到后台可继续）' : '正在录音（请保持应用在前台）';
      } else {
        const capture = await this.recorder.stop();
        this.stopRecordTimer();
        await this.stopBackgroundRecording();
        const item = await this.repository!.save(capture.pcm, capture.durationMs, capture.markersMs);
        this.items = await this.repository!.list();
        this.showNote(item);
        await this.enqueueTranscription(item.id);
        this.recording = false;
        this.recordingPaused = false;
        this.status = capture.markersMs.length > 0 ?
          `录音已保存，${capture.markersMs.length} 个标记点` : '录音已保存';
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

  private async saveQuickNote(): Promise<void> {
    try {
      const item = await this.repository!.saveText(this.quickText);
      this.quickText = '';
      this.showQuickNote = false;
      this.items = await this.repository!.list();
      this.showNote(item);
      this.status = '速记已保存，可提炼、导出或分享';
    } catch (error) {
      this.status = errorMessage(error);
    }
  }

  private async exportCurrent(): Promise<void> {
    const current = this.selected;
    if (current === null) {
      return;
    }
    try {
      current.transcript = this.transcript;
      await this.repository!.update(current);
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const saved = await exportMarkdown(context, current);
      this.status = saved ? '已导出 Markdown' : '已取消导出';
    } catch (error) {
      this.status = errorMessage(error);
    }
  }

  private async shareCurrent(): Promise<void> {
    const current = this.selected;
    if (current === null) {
      return;
    }
    try {
      current.transcript = this.transcript;
      await this.repository!.update(current);
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      await shareNote(context, current);
    } catch (error) {
      this.status = errorMessage(error);
    }
  }

  @Builder
  playerBar() {
    Column({ space: 8 }) {
      Row({ space: 12 }) {
        Button(this.playLoadingId === this.selected!.id ? '加载中…' :
            (this.playingId === this.selected!.id ? '⏸ 暂停' : '▶ 播放'))
          .height(44).backgroundColor('#355C4A').fontColor(Color.White)
          .enabled(this.playLoadingId !== this.selected!.id)
          .onClick(() => this.toggleDetailPlay())
        Text(`${formatTimestamp(this.playingId === this.selected!.id || this.playPositionMs > 0 ?
            this.playPositionMs : 0)} / ${formatTimestamp(this.detailDurationMs())}`)
          .fontSize(13).fontColor('#6B6258').layoutWeight(1)
        this.chip(speedLabel(this.playSpeed), false, () => this.cycleSpeed())
      }.width('100%').alignItems(VerticalAlign.Center)
      Slider({
        value: this.detailDurationMs() > 0 ?
          Math.min(this.playPositionMs, this.detailDurationMs()) : 0,
        min: 0,
        max: Math.max(this.detailDurationMs(), 1),
        step: 1000
      }).width('100%').onChange((value: number) => this.seekPlayback(value))
      if (this.playStatus.length > 0) {
        Text(this.playStatus).fontSize(13).fontColor('#B04A3A').width('100%')
      }
      if (this.selected!.markersMs.length > 0) {
        Scroll() {
          Row({ space: 8 }) {
            Text('标记').fontSize(12).fontColor('#8A7B6B')
            ForEach(this.selected!.markersMs, (marker: number) => {
              this.chip(formatTimestamp(marker), false, () => this.seekPlayback(marker, true))
            }, (marker: number) => `${marker}`)
          }
        }.scrollable(ScrollDirection.Horizontal).width('100%')
      }
    }.width('100%').padding(14).backgroundColor('#FFFFFF').borderRadius(14)
  }

  private detailDurationMs(): number {
    if (this.playDurationMs > 0) {
      return this.playDurationMs;
    }
    return this.selected !== null ? this.selected.durationMs : 0;
  }

  private async toggleDetailPlay(): Promise<void> {
    if (this.selected !== null) {
      await this.togglePlayItem(this.selected, true);
    }
  }

  private async toggleListPlay(item: RecordingItem): Promise<void> {
    await this.togglePlayItem(item, false);
  }

  private async togglePlayItem(item: RecordingItem, fromDetail: boolean): Promise<void> {
    if (this.playLoadingId === item.id) {
      return;
    }
    try {
      if (this.playingId === item.id) {
        await this.player.pause();
        this.playingId = '';
        return;
      }
      this.playLoadingId = item.id;
      this.playStatus = '';
      const path = await this.repository!.audioPath(item.id);
      const resumeAt = this.player.loadedFilePath() === path ? this.playPositionMs : 0;
      this.player.onPosition = (time: number) => {
        this.playPositionMs = time;
        const duration = this.player.durationMs();
        if (duration > 0) {
          this.playDurationMs = duration;
        }
      };
      this.player.onEnded = () => {
        this.playingId = '';
        this.playPositionMs = 0;
      };
      this.player.onError = (message: string) => {
        this.playingId = '';
        this.playStatus = message;
        this.status = message;
      };
      await this.player.setSpeed(this.playSpeed).catch(() => undefined);
      await this.player.playFrom(path, resumeAt);
      this.playingId = item.id;
      this.loadedId = item.id;
      const duration = this.player.durationMs();
      if (duration > 0) {
        this.playDurationMs = duration;
        if (item.durationMs <= 0) {
          item.durationMs = duration;
          await this.repository!.update(item).catch(() => undefined);
        }
      }
      if (fromDetail) {
        this.audioPath = path;
      }
    } catch (error) {
      this.playingId = '';
      // 失败原因直接显示在播放条下，不再点了没反应又不知道为什么。
      this.playStatus = `播放失败：${errorMessage(error)}`;
      this.status = this.playStatus;
    } finally {
      this.playLoadingId = '';
    }
  }

  private async stopPlayback(): Promise<void> {
    await this.player.release();
    this.playingId = '';
    this.loadedId = '';
    this.playPositionMs = 0;
    this.playDurationMs = 0;
  }

  private async seekPlayback(positionMs: number, play: boolean = false): Promise<void> {
    this.playPositionMs = positionMs;
    if (this.selected === null) {
      return;
    }
    if (this.loadedId === this.selected.id) {
      this.player.seek(positionMs);
      if (play && this.playingId !== this.selected.id) {
        await this.toggleDetailPlay();
      }
    } else if (play) {
      await this.toggleDetailPlay();
      this.player.seek(positionMs);
    }
  }

  private async cycleSpeed(): Promise<void> {
    this.playSpeed = nextSpeed(this.playSpeed);
    await this.player.setSpeed(this.playSpeed).catch(() => undefined);
  }

  private async togglePause(): Promise<void> {
    try {
      if (this.recordingPaused) {
        await this.recorder.resume();
        this.recordingPaused = false;
        this.status = '继续录音';
      } else {
        await this.recorder.pause();
        this.recordingPaused = true;
        this.status = '录音已暂停';
      }
      this.recordingElapsedMs = this.recorder.elapsedMs();
    } catch (error) {
      this.status = errorMessage(error);
    }
  }

  private markRecording(): void {
    this.recordingMarkers = this.recorder.mark().length;
    this.status = `已标记 ${formatTimestamp(this.recorder.elapsedMs())}`;
  }

  private startRecordTimer(): void {
    this.stopRecordTimer();
    this.recordTimer = setInterval(() => {
      this.recordingElapsedMs = this.recorder.elapsedMs();
    }, 500);
  }

  private stopRecordTimer(): void {
    if (this.recordTimer >= 0) {
      clearInterval(this.recordTimer);
      this.recordTimer = -1;
    }
  }

  // 后台录音：申请长时任务（audioRecording），失败则降级前台录音并明示。
  // 需 module.json5 声明 backgroundModes 与 KEEP_BACKGROUND_RUNNING 权限。
  private async startBackgroundRecording(): Promise<boolean> {
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const agent = await wantAgent.getWantAgent({
        wants: [{
          bundleName: context.abilityInfo.bundleName,
          abilityName: context.abilityInfo.name
        }],
        operationType: wantAgent.OperationType.START_ABILITY,
        requestCode: 0,
        wantAgentFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
      });
      await backgroundTaskManager.startBackgroundRunning(
        context, backgroundTaskManager.BackgroundMode.AUDIO_RECORDING, agent);
      return true;
    } catch (error) {
      return false;
    }
  }

  private async stopBackgroundRecording(): Promise<void> {
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      await backgroundTaskManager.stopBackgroundRunning(context);
    } catch (error) {
      // 未申请成功或已停止时忽略。
    }
  }

  private async deleteSelected(): Promise<void> {
    const current = this.selected;
    if (current === null) {
      return;
    }
    if (!this.confirmDelete) {
      this.confirmDelete = true;
      const task = this.taskOf(current.id);
      this.status = task !== null && task.status !== TASK_DONE && task.status !== TASK_FAILED ?
        '这条还在转写队列中，删除后转写一并取消。再点一次确认删除' :
        '再点一次确认删除，删除后不可恢复';
      return;
    }
    try {
      await this.stopPlayback();
      await this.repository!.delete(current.id);
      this.tasks = this.tasks.filter((task: TranscriptionTask) => task.recordingId !== current.id);
      this.confirmDelete = false;
      this.selected = null;
      await this.refreshLists();
      this.status = '已删除';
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

  private async createBackup(): Promise<void> {
    try {
      const manifest = await this.backup!.createBackup();
      this.status = `备份完成：${manifest.entries.length} 个文件（不含 API Key）`;
    } catch (error) {
      this.status = errorMessage(error);
    }
  }

  private async verifyBackup(): Promise<void> {
    try {
      const result = await this.backup!.verifyBackup();
      this.status = result.ok ? '备份校验通过，文件完整' : result.problems[0];
    } catch (error) {
      this.status = errorMessage(error);
    }
  }

  private async saveConfig(): Promise<void> {
    try {
      await this.client!.save({ endpoint: this.endpoint, model: this.model, apiKey: this.apiKey });
      await this.client!.saveHotwords(this.hotwords);
      this.status = '模型配置已保存';
      this.showSettings = false;
    } catch (error) {
      this.status = errorMessage(error);
    }
  }

  private async open(item: RecordingItem): Promise<void> {
    this.showNote(item);
    this.status = item.summary.length > 0 ? '已打开笔记' : '还没有提炼';
    // 旧版导入时长为 0 的录音，打开时补探真值并落盘，播放条显示总时长。
    if (item.source !== 'text' && this.repository !== undefined) {
      const probed = await this.repository.probeDurationMs(item.id);
      if (probed > 0 && Math.abs(probed - item.durationMs) > 2000) {
        item.durationMs = probed;
        if (this.selected !== null && this.selected.id === item.id) {
          this.playDurationMs = probed;
        }
        await this.repository.update(item).catch(() => undefined);
      }
    }
  }

  private showNote(item: RecordingItem): void {
    normalizeNoteFields(item);
    const note = parseNoteSummary(item.summary, item.transcript);
    this.selected = item;
    this.transcript = item.transcript;
    this.selectedFolderId = item.folderId;
    this.templateId = item.templateId.length > 0 ? item.templateId : defaultTemplateId(item.durationMs);
    this.tags = normalizeTags(item.tags);
    this.todoItems = item.todos;
    this.sections = item.sections;
    this.cleanedText = item.cleanedText;
    this.segments = item.segments && item.segments.length > 0 ?
      item.segments : segmentsFromText(item.transcript, item.durationMs);
    this.audioPath = '';
    this.playStatus = '';
    if (this.loadedId !== item.id) {
      this.playPositionMs = 0;
      this.playDurationMs = item.durationMs > 0 ? item.durationMs : 0;
    }
    this.repository!.audioPath(item.id).then((path: string) => {
      if (this.selected !== null && this.selected.id === item.id) {
        this.audioPath = path;
      }
    }).catch(() => undefined);
    this.apply(note);
    if (item.gist.length > 0) {
      this.gist = item.gist;
    }
    this.showTranscript = false;
    this.confirmDelete = false;
    this.showCleaned = false;
    this.confirmRegenerate = false;
    this.newTag = '';
  }

  private closeNote(): void {
    this.stopPlayback();
    this.confirmDelete = false;
    this.selected = null;
    this.refreshLists();
    this.status = this.items.length > 0 ? '选一条笔记' : '准备录音';
  }

  private apply(note: NoteSummary): void {
    this.gist = note.gist;
    this.points = note.points;
    this.todos = note.todos;
  }

  @Builder
  chip(label: string, active: boolean, onTap: () => void) {
    Text(label).fontSize(13).padding({ left: 12, right: 12, top: 6, bottom: 6 }).borderRadius(14)
      .backgroundColor(active ? '#355C4A' : '#FFFFFF')
      .fontColor(active ? Color.White : '#355C4A')
      .onClick(onTap)
  }

  @Builder
  dailyReviewCard() {
    Column({ space: 6 }) {
      Text('每日回顾').fontSize(16).fontWeight(FontWeight.Medium).fontColor('#241C16').width('100%')
      Text(`今日新增 ${this.review().todayCount} 条 · 未完成待办 ${this.review().openTodos.length} 项`)
        .fontSize(13).fontColor('#6B6258').width('100%')
      ForEach(this.review().openTodos.slice(0, 3), (ref: OpenTodoRef) => {
        Text(`待办：${ref.text}${ref.dueText.length > 0 ? `（${ref.dueText}）` : ''}`)
          .fontSize(13).fontColor('#355C4A').width('100%').maxLines(1)
          .onClick(() => this.openById(ref.noteId))
      }, (ref: OpenTodoRef) => `${ref.noteId}-${ref.todoId}`)
      if (this.review().randomOldId.length > 0) {
        Text(`灵感回顾：${this.titleOf(this.review().randomOldId)}`)
          .fontSize(13).fontColor('#8A7B6B').width('100%').maxLines(1)
          .onClick(() => this.openById(this.review().randomOldId))
      }
    }.alignItems(HorizontalAlign.Start).width('100%').padding(16)
      .backgroundColor('#E7F0EA').borderRadius(16)
  }

  private review(): DailyReview {
    const now = new Date();
    const seed = now.getFullYear() * 372 + (now.getMonth() + 1) * 31 + now.getDate();
    return dailyReview(this.items, todayPrefixOf(now), seed);
  }

  private visibleItems(): RecordingItem[] {
    return filterNotes(this.items, this.searchQuery, this.folderFilter, this.tagFilter);
  }

  private titleOf(id: string): string {
    for (let index = 0; index < this.items.length; index++) {
      if (this.items[index].id === id) {
        return cardTitle(this.items[index]);
      }
    }
    return '';
  }

  private openById(id: string): void {
    for (let index = 0; index < this.items.length; index++) {
      if (this.items[index].id === id) {
        this.open(this.items[index]);
        return;
      }
    }
  }

  private folderSuffix(item: RecordingItem): string {
    for (let index = 0; index < this.folders.length; index++) {
      if (this.folders[index].id === item.folderId) {
        return `  ${this.folders[index].name}`;
      }
    }
    return '';
  }

  private todoSuffix(item: RecordingItem): string {
    const count = openTodoCount(item);
    return count > 0 ? `  待办 ${count}` : '';
  }

  private async refreshLists(): Promise<void> {
    this.items = await this.repository!.list();
    this.folders = await this.repository!.listFolders();
  }

  private async createFolder(): Promise<void> {
    try {
      const folder = await this.repository!.createFolder(this.newFolderName);
      this.newFolderName = '';
      await this.refreshLists();
      this.folderFilter = folder.id;
      this.status = `文件夹「${folder.name}」已建好`;
    } catch (error) {
      this.status = errorMessage(error);
    }
  }

  private async deleteFolder(): Promise<void> {
    try {
      const changed = await this.repository!.deleteFolder(this.folderFilter);
      this.folderFilter = '';
      await this.refreshLists();
      this.status = changed > 0 ? `文件夹已删除，${changed} 条笔记回到未分类` : '文件夹已删除';
    } catch (error) {
      this.status = errorMessage(error);
    }
  }

  private async persistSelected(): Promise<void> {
    if (this.selected === null) {
      return;
    }
    await this.repository!.update(this.selected);
    this.items = await this.repository!.list();
  }

  private async toggleTodoItem(todoId: string): Promise<void> {
    if (this.selected === null) {
      return;
    }
    this.todoItems = toggleTodo(this.todoItems, todoId);
    this.selected.todos = this.todoItems;
    await this.persistSelected();
  }

  private async addTagItem(): Promise<void> {
    if (this.selected === null || this.newTag.trim().length === 0) {
      return;
    }
    this.tags = addTag(this.tags, this.newTag);
    this.newTag = '';
    this.selected.tags = this.tags;
    await this.persistSelected();
  }

  private async removeTagItem(tag: string): Promise<void> {
    if (this.selected === null) {
      return;
    }
    this.tags = removeTag(this.tags, tag);
    if (this.tagFilter === tag) {
      this.tagFilter = '';
    }
    this.selected.tags = this.tags;
    await this.persistSelected();
  }

  private async moveToFolder(folderId: string): Promise<void> {
    if (this.selected === null) {
      return;
    }
    this.selected.folderId = folderId;
    this.selectedFolderId = folderId;
    await this.persistSelected();
    this.status = folderId.length > 0 ? '已移到文件夹' : '已移到未分类';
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
      const config = await this.client!.load();
      if (!config.endpoint || !config.apiKey) {
        this.showSettings = true;
        this.status = '还没配置模型密钥，先在下面填好接口地址和 API Key 保存，再开始转写';
        return;
      }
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
    const mergedSegments = await this.queue!.mergedSegments(id);
    if (transcript.length === 0) {
      return;
    }
    const items = await this.repository!.list();
    for (let index = 0; index < items.length; index++) {
      if (items[index].id === id && items[index].transcript !== transcript) {
        items[index].transcript = transcript;
        items[index].segments = mergedSegments.length > 0 ?
          mergedSegments : segmentsFromText(transcript, items[index].durationMs);
        await this.repository!.update(items[index]);
      }
    }
    this.items = await this.repository!.list();
    if (this.selected !== null && this.selected.id === id) {
      this.transcript = transcript;
      const durationMs = this.selected.durationMs;
      this.segments = mergedSegments.length > 0 ?
        mergedSegments : segmentsFromText(transcript, durationMs);
      this.status = '转写完成，可以提炼观点';
    }
  }

  private async saveSegments(segments: TranscriptSegment[], text: string): Promise<void> {
    const current = this.selected;
    if (current === null) {
      return;
    }
    this.segments = segments;
    this.transcript = text;
    current.segments = segments;
    current.transcript = text;
    this.selected = current;
    await this.repository!.update(current);
    this.items = await this.repository!.list();
    this.status = '转写修正已保存';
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
      // 重新生成会覆盖当前纪要，先二次确认，不自动覆盖已编辑内容。
      if (this.gist.length > 0 && !this.confirmRegenerate) {
        this.confirmRegenerate = true;
        this.status = '重新生成会覆盖当前纪要，再点一次确认';
        return;
      }
      this.confirmRegenerate = false;
      this.status = `正在按「${templateById(this.templateId).label}」模板提炼`;
      const summary = await this.client!.summarize(transcript, this.templateId);
      const note = parseNoteSummary(summary, transcript);
      current.transcript = transcript;
      current.summary = summary;
      current.templateId = this.templateId;
      current.gist = note.gist;
      current.sections = note.sections;
      current.todos = mergeTodos(current.todos, note.todoItems);
      current.cleanedText = note.cleanedText;
      // 自动标签与手动标签合并，不丢用户自己加的。
      current.tags = normalizeTags(this.tags.concat(note.tags));
      current.aiMeta = JSON.stringify({
        model: this.model, templateId: this.templateId,
        generatedAt: new Date().toISOString(), source: note.parseFailed ? 'fallback' : 'ai'
      });
      if (note.title.length > 0 && !note.parseFailed) {
        current.title = note.title;
      }
      this.selected = current;
      this.tags = current.tags;
      this.todoItems = current.todos;
      this.sections = current.sections;
      this.cleanedText = current.cleanedText;
      this.apply(note);
      await this.repository!.update(current);
      this.items = await this.repository!.list();
      this.status = note.parseFailed ? 'AI 生成失败，已保留原文和去口头禅正文，可重试' : '纪要已保存';
    } catch (error) {
      this.status = errorMessage(error);
    }
  }
}

function cardTitle(item: RecordingItem): string {
  const note = parseNoteSummary(item.summary);
  return note.title.length > 0 ? note.title : item.title;
}

function cardGist(item: RecordingItem): string {
  if (item.gist.length > 0) {
    return item.gist;
  }
  if (item.summary.length === 0) {
    return item.source === 'text' ? item.transcript : '等待提炼观点';
  }
  const gist = parseNoteSummary(item.summary).gist;
  return gist.length > 0 ? gist : '等待提炼观点';
}

function noteMeta(item: RecordingItem): string {
  const time = item.createdAt.replace('T', ' ').slice(5, 16);
  if (item.source === 'text') {
    return `${time}  文字速记`;
  }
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
