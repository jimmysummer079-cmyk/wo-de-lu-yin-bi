import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { uniformTypeDescriptor as utd } from '@kit.ArkData';
import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { systemShare } from '@kit.ShareKit';
import { buildMarkdown, buildPlainText, exportFileName, noteTitle } from '../common/NoteExport';
import { RecordingItem } from './RecordingRepository';

// 导出 Markdown：系统保存选择器选位置后写入，用户取消返回 false。
export async function exportMarkdown(context: common.UIAbilityContext, item: RecordingItem): Promise<boolean> {
  const options = new picker.DocumentSaveOptions();
  options.newFileNames = [exportFileName(item, 'md')];
  const uris = await new picker.DocumentViewPicker(context).save(options);
  if (uris.length === 0) {
    return false;
  }
  const file = await fs.open(uris[0], fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
  try {
    const bytes = new util.TextEncoder().encodeInto(buildMarkdown(item));
    await fs.write(file.fd, bytes.buffer);
  } finally {
    await fs.close(file.fd);
  }
  return true;
}

// 系统分享：把笔记纯文本交给系统分享面板（备忘录、微信、文件管理等由用户选）。
export async function shareNote(context: common.UIAbilityContext, item: RecordingItem): Promise<void> {
  const record: systemShare.SharedRecord = {
    utd: utd.UniformDataType.TEXT,
    content: buildPlainText(item),
    title: noteTitle(item),
    description: item.source === 'text' ? '文字速记' : '录音笔记'
  };
  const shareData = new systemShare.SharedData(record);
  const controller = new systemShare.ShareController(shareData);
  const shareOptions: systemShare.ShareControllerOptions = {
    selectionMode: systemShare.SelectionMode.SINGLE,
    previewMode: systemShare.SharePreviewMode.DETAIL
  };
  await controller.show(context, shareOptions);
}
