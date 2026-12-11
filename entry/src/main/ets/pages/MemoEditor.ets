import { LengthMetrics } from '@kit.ArkUI';
import deviceInfo from '@ohos.deviceInfo';
import { Db, MemoItem } from '../common/Db';

export function isMemoHtml(body: string): boolean {
  return /^\s*<(?:!doctype|html|p|div|h[1-6]|ul|ol|span|strong|b)(?:\s|>)/i.test(body);
}

function htmlEscape(text: string): string {
  return text.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/\n/g, '<br>');
}

// API 12–13 还没有 StyledString 的 HTML 转换。保留文字与本页支持的标题、粗体、列表。
function oldSdkHtml(value: MutableStyledString): string {
  const text = value.getString();
  let html = '<p>', pos = 0;
  for (const span of value.getStyles(0, value.length, StyledStringKey.FONT)) {
    if (span.start < pos) continue;
    html += htmlEscape(text.slice(pos, span.start));
    const style = span.styledValue as TextStyle;
    const section = htmlEscape(text.slice(span.start, span.start + span.length));
    if ((style.fontSize ?? 0) >= 22) html += '<span style="font-size:22px;font-weight:bold">' + section + '</span>';
    else if ((style.fontWeight ?? 0) >= 600 || style.fontWeight === FontWeight.Bold) html += '<strong>' + section + '</strong>';
    else html += section;
    pos = span.start + span.length;
  }
  return html + htmlEscape(text.slice(pos)) + '</p>';
}

function oldSdkText(html: string): MutableStyledString {
  const value = new MutableStyledString('');
  let bold = false, heading = false;
  const parts = html.replace(/<style\b[^>]*>[\s\S]*?<\/style>/gi, '').match(/<[^>]+>|[^<]+/g) ?? [];
  for (const part of parts) {
    let text = '';
    if (part.startsWith('<')) {
      if (/^<(?:strong|b)\b/i.test(part) || /font-weight\s*:\s*(?:bold|[6-9]00)/i.test(part)) bold = true;
      if (/^<h[1-6]\b/i.test(part) || /font-size\s*:\s*22/i.test(part)) heading = true;
      if (/^<\/(?:span|strong|b|h[1-6])>/i.test(part)) { bold = false; heading = false; }
      if (/^<br\b/i.test(part) || (/^<(?:p|div|h[1-6]|li)\b/i.test(part) && value.length > 0)) text = '\n';
      if (/^<li\b/i.test(part)) text += '• ';
    } else {
      text = part.replace(/&lt;/gi, '<').replace(/&gt;/gi, '>').replace(/&nbsp;/gi, ' ').replace(/&quot;/gi, '"').replace(/&amp;/gi, '&');
    }
    if (!text.length) continue;
    const start = value.length;
    value.insertString(start, text);
    if (bold || heading) value.setStyle({ start: start, length: text.length, styledKey: StyledStringKey.FONT,
      styledValue: new TextStyle({ fontSize: heading ? LengthMetrics.fp(22) : LengthMetrics.fp(16), fontWeight: FontWeight.Bold }) });
  }
  return value;
}

@Component
export struct MemoEditor {
  @Prop rows: MemoItem[] = [];
  changed: () => void = () => {};
  remove: (id: number) => void = () => {};
  private editor = new RichEditorStyledStringController();
  @State editId: number = 0;
  @State editing: boolean = false;
  @State note: string = '';
  @State busy: boolean = false;
  private initial: string = '';

  open(id: number, body: string): void {
    this.initial = body;
    this.editId = id;
    this.note = '';
    this.editing = true;
  }

  async loadBody(): Promise<void> {
    try {
      this.busy = true;
      const body = isMemoHtml(this.initial)
        ? (deviceInfo.sdkApiVersion >= 14 ? await StyledString.fromHtml(this.initial) : oldSdkText(this.initial))
        : new StyledString(this.initial);
      this.editor.setStyledString(body);
    } catch (_) {
      this.note = '无法打开这条备忘';
      this.editing = false;
    } finally { this.busy = false; }
  }

  format(kind: string): void {
    const value = this.editor.getStyledString();
    const text = value.getString();
    const range = this.editor.getSelection();
    let start = Math.max(0, range.start ?? this.editor.getCaretOffset());
    let end = Math.max(start, range.end ?? start);
    if (end === start || kind === 'list') {
      start = start === 0 ? 0 : text.lastIndexOf('\n', start - 1) + 1;
      const next = text.indexOf('\n', end);
      end = next < 0 ? text.length : next;
    }
    if (kind === 'list') {
      const lines = text.slice(start, end).split('\n');
      let pos = start;
      const starts: number[] = [];
      for (const line of lines) { starts.push(pos); pos += line.length + 1; }
      for (let i = starts.length - 1; i >= 0; i--) value.insertString(starts[i], '• ');
    } else if (end > start) {
      const font = kind === 'heading'
        ? new TextStyle({ fontSize: LengthMetrics.fp(22), fontWeight: FontWeight.Bold })
        : new TextStyle({ fontWeight: FontWeight.Bold });
      value.setStyle({ start: start, length: end - start, styledKey: StyledStringKey.FONT, styledValue: font });
    } else { this.note = '先输入要排版的文字'; return; }
    this.editor.setStyledString(value);
    this.note = '';
  }

  async save(): Promise<void> {
    if (this.busy) return;
    this.busy = true;
    try {
      const value = this.editor.getStyledString();
      if (!value.getString().trim()) { this.note = '先写点内容'; return; }
      const html = deviceInfo.sdkApiVersion >= 14 ? StyledString.toHtml(value) : oldSdkHtml(value);
      if (this.editId > 0) await Db.memoUpdate(this.editId, html);
      else await Db.memoAdd(html);
      this.editing = false;
      this.changed();
    } catch (err) { this.note = `保存失败：${err}`; }
    finally { this.busy = false; }
  }

  build() {
    Column({ space: 8 }) {
      if (this.editing) {
        Row({ space: 6 }) {
          Button('标题').onClick(() => this.format('heading'))
          Button('粗体').onClick(() => this.format('bold'))
          Button('列表').onClick(() => this.format('list'))
        }.enabled(!this.busy)
        RichEditor({ controller: this.editor }).height(150).width('100%')
          .border({ width: 1, color: '#cccccc' }).onReady(() => { void this.loadBody(); })
        Row({ space: 8 }) {
          Button('保存').onClick(() => { void this.save(); })
          Button('取消').onClick(() => { this.editing = false; })
        }.enabled(!this.busy)
      } else {
        Button('新增备忘').onClick(() => this.open(0, ''))
        ForEach(this.rows, (row: MemoItem) => {
          Row({ space: 8 }) {
            Text(isMemoHtml(row.body) ? row.body.replace(/<[^>]*>/g, ' ').replace(/\s+/g, ' ').trim() : row.body)
              .layoutWeight(1).maxLines(2).onClick(() => this.open(row.id, row.body))
            Button('删除').fontSize(12).onClick(() => this.remove(row.id))
          }.width('100%')
        }, (row: MemoItem) => String(row.id) + row.body)
      }
      if (this.note) { Text(this.note).fontSize(12) }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}
