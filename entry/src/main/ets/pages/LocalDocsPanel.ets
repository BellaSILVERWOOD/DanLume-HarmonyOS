import common from '@ohos.app.ability.common';
import { fileIo as fs, fileUri, picker } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { Db, PaperRow } from '../common/Db';

interface LocalPdf {
  title: string;
  path: string;
  category: string;
}

const CATEGORIES: string[] = ['课程', '文献', '其他'];

@Component
export struct LocalDocsPanel {
  @State items: LocalPdf[] = [];
  @State category: string = '全部';
  @State busy: boolean = false;
  @State message: string = '';

  aboutToAppear(): void { void this.reload(); }

  private root(): string {
    return (this.getUIContext().getHostContext() as common.UIAbilityContext).filesDir + '/local-documents';
  }

  private async reload(): Promise<void> {
    try {
      const rows: LocalPdf[] = [];
      for (const group of CATEGORIES) {
        const dir = this.root() + '/' + group;
        if (!fs.accessSync(dir)) continue;
        const names = await fs.listFile(dir);
        for (const name of names) {
          if (name.toLowerCase().endsWith('.pdf')) {
            rows.push({ title: name.replace(/^[a-f0-9-]{36}_/i, ''), path: dir + '/' + name, category: group });
          }
        }
      }
      const library: PaperRow[] = await Db.paperList();
      library.forEach((paper: PaperRow) => {
        if (paper.filePath && fs.accessSync(paper.filePath) && !rows.some((row: LocalPdf) => row.path === paper.filePath)) {
          rows.push({ title: paper.title, path: paper.filePath, category: '文献' });
        }
      });
      this.items = rows.sort((a: LocalPdf, b: LocalPdf) => a.title.localeCompare(b.title));
    } catch (err) {
      this.message = `读取文档失败：${err.message}`;
    }
  }

  private visible(): LocalPdf[] {
    return this.items.filter((row: LocalPdf) => this.category === '全部' || row.category === this.category);
  }

  private async importPdf(): Promise<void> {
    if (this.busy) return;
    this.busy = true;
    this.message = '';
    const group = this.category === '全部' ? '其他' : this.category;
    let staging = '';
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const opts = new picker.DocumentSelectOptions();
      opts.maxSelectNumber = 1;
      opts.fileSuffixFilters = ['PDF|.pdf'];
      const uris = await new picker.DocumentViewPicker(context).select(opts);
      if (!uris.length) return;
      const title = new fileUri.FileUri(uris[0]).name.replace(/[^\S ]|[\\/:*?"<>|]/g, '_');
      if (!title.toLowerCase().endsWith('.pdf')) throw new Error('请选择 PDF 文件');
      const dir = this.root() + '/' + group;
      if (!fs.accessSync(dir)) fs.mkdirSync(dir, true);
      const id = util.generateRandomUUID();
      staging = dir + '/' + id + '.partial';
      const input = await fs.open(uris[0], fs.OpenMode.READ_ONLY);
      try {
        await fs.copyFile(input.fd, staging);
      } finally {
        await fs.close(input);
      }
      const copy = await fs.open(staging, fs.OpenMode.READ_ONLY);
      try {
        const head = new ArrayBuffer(5);
        const length = await fs.read(copy.fd, head);
        if (length !== 5 || String.fromCharCode(...new Uint8Array(head)) !== '%PDF-') {
          throw new Error('文件没有 PDF 标识');
        }
      } finally {
        await fs.close(copy);
      }
      await fs.rename(staging, dir + '/' + id + '_' + title);
      staging = '';
      this.message = `已加入「${group}」`;
      await this.reload();
    } catch (err) {
      this.message = `导入未完成：${err.message}`;
    } finally {
      if (staging) {
        try { if (fs.accessSync(staging)) await fs.unlink(staging); } catch (_) {}
      }
      this.busy = false;
    }
  }

  private async open(row: LocalPdf): Promise<void> {
    try {
      await (this.getUIContext().getHostContext() as common.UIAbilityContext).startAbility({
        action: 'ohos.want.action.viewData',
        uri: fileUri.getUriFromPath(row.path),
        type: 'application/pdf',
        flags: 1
      });
    } catch (err) {
      this.message = `无法打开系统 PDF 查看器：${err.message}`;
    }
  }

  build() {
    Column({ space: 10 }) {
      Row({ space: 6 }) {
        ForEach(['全部', ...CATEGORIES], (group: string) => {
          Button(group).fontSize(13).layoutWeight(1)
            .backgroundColor(this.category === group ? '#315ca0' : '#e9edf4')
            .fontColor(this.category === group ? Color.White : '#273244')
            .onClick(() => { this.category = group; })
        })
      }.width('100%')
      Button('导入 PDF 到' + (this.category === '全部' ? '其他' : this.category))
        .enabled(!this.busy).onClick(() => { void this.importPdf(); })
      if (this.message) { Text(this.message).width('100%').fontSize(13) }
      if (this.visible().length === 0) {
        Text('该分类还没有本机 PDF').width('100%').fontColor('#6f737b')
      }
      ForEach(this.visible(), (row: LocalPdf) => {
        Column({ space: 4 }) {
          Text(row.title).fontSize(16).width('100%')
          Text(row.category).fontSize(12).fontColor('#6f737b').width('100%')
        }.alignItems(HorizontalAlign.Start).padding(12).width('100%')
        .borderRadius(10).backgroundColor($r('app.color.surface')).onClick(() => { void this.open(row); })
      }, (row: LocalPdf) => row.path)
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}
