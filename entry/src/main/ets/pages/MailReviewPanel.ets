import { Db } from '../common/Db';
import { MailAttachment, fetchMailAttachmentContent } from '../common/Mail';
import { readableAttachment, attachmentText, summarizeMail, MailEventCandidate } from '../common/MailReview';
import common from '@ohos.app.ability.common';

@Component
export struct MailReviewPanel {
  @Prop seq: number = 0;
  @Prop folder: string = 'INBOX';
  @Prop subject: string = '';
  @Prop date: string = '';
  @Prop body: string = '';
  @Prop attachments: MailAttachment[] = [];
  changed: () => void = () => {};
  @State showReview: boolean = false;
  @State busy: boolean = false;
  @State note: string = '';
  @State summary: string = '';
  @State rows: MailEventCandidate[] = [];
  @State parts: string[] = [];
  @State checked: number[] = [];

  async generate(): Promise<void> {
    if (this.busy) return;
    this.busy = true; this.note = ''; this.rows = []; this.checked = []; this.summary = '';
    try {
      let content = `邮件日期：${this.date}\n标题：${this.subject}\n正文：\n${this.body}`;
      const dir = (getContext(this) as common.UIAbilityContext).cacheDir;
      for (const att of this.attachments) {
        if (!this.parts.includes(att.part)) continue;
        if (att.size > 5 * 1024 * 1024) throw new Error(`附件超过 5 MB：${att.name}`);
        const bytes = await fetchMailAttachmentContent(this.seq, this.folder, att.part, att.encoding);
        const extracted = attachmentText(att.name, bytes, dir);
        if (!extracted) throw new Error(`附件没有可提取的文字：${att.name}`);
        content += `\n附件「${att.name}」：\n${extracted.slice(0, 20000)}`;
      }
      const result = await summarizeMail(content);
      this.summary = result.summary; this.rows = result.events;
      this.note = this.rows.length ? '勾选要写入日历的事项' : '没有可确定日期的事项';
    } catch (err) { this.note = String(err); } finally { this.busy = false; }
  }
  async save(): Promise<void> {
    if (this.busy) return;
    this.busy = true;
    let added = 0, skipped = 0;
    try {
      for (const idx of this.checked) {
        const row = this.rows[idx];
        if (await Db.hasEvent(row.title,row.date,row.start)) { skipped++; continue; }
        await Db.addEvent({ title: row.title, date: row.date, start_time: row.start, end_time: row.end, description: '来自邮件：' + this.subject });
        added++;
      }
      this.note = `已添加 ${added} 项，已有 ${skipped} 项`; this.checked = [];
    } catch (err) { this.note = `已添加 ${added} 项；${err}`; }
    finally { this.changed(); this.busy = false; }
  }
  @Builder
  reviewSheet() {
    Scroll() {
      Column({ space: 10 }) {
        Text('邮件摘要与日程').fontSize(20).fontWeight(FontWeight.Bold)
        Text('生成时会将邮件正文和勾选的附件文字发送给当前 AI 配置。PDF、TXT、MD、表格文本和 ICS 每个附件最多读取 2 万字。').fontSize(13)
        ForEach(this.attachments, (att: MailAttachment) => {
          Row() {
            Checkbox().select(this.parts.includes(att.part)).enabled(!this.busy && readableAttachment(att.name) && att.size <= 5 * 1024 * 1024)
              .onChange((on: boolean) => { this.parts = this.parts.filter((v: string) => v !== att.part); if (on) this.parts = this.parts.concat([att.part]); })
            Text(att.name + (!readableAttachment(att.name) ? '（不支持）' : att.size > 5 * 1024 * 1024 ? '（超过 5 MB）' : '')).layoutWeight(1)
          }
        }, (att: MailAttachment) => att.part)
        Button(this.busy ? '处理中…' : '生成摘要与日程').enabled(!this.busy).onClick(() => { void this.generate(); })
        if (this.summary) { Text(this.summary).width('100%') }
        ForEach(this.rows, (row: MailEventCandidate, i: number) => {
          Row() {
            Checkbox().select(this.checked.includes(i)).enabled(!this.busy).onChange((on: boolean) => {
              this.checked = this.checked.filter((v: number) => v !== i); if (on) this.checked = this.checked.concat([i]);
            })
            Text(`${row.date} ${row.start} ${row.title}`).layoutWeight(1)
          }
        }, (row: MailEventCandidate) => row.date + row.start + row.title)
        if (this.rows.length > 0) { Button('将勾选项加入日历').enabled(!this.busy && this.checked.length > 0).onClick(() => { void this.save(); }) }
        if (this.note) { Text(this.note).fontSize(13) }
      }.width('100%').padding(16).alignItems(HorizontalAlign.Start)
    }.width('100%')
  }
  build() {
    Button('AI 摘要与日程').onClick(() => { this.showReview = true; }).bindSheet($$this.showReview, this.reviewSheet())
  }
}
