import { Db, StudentContact } from '../common/Db';
import { validMailDate, validMailTime } from '../common/MailReview';

@Component
export struct StudentContacts {
  schedule: (title: string, date: string, time: string) => Promise<number> =
    async (_t: string, _d: string, _c: string): Promise<number> => 0;
  @State rows: StudentContact[] = [];
  @State query: string = '';
  @State editing: boolean = false;
  @State fields: string[] = [];
  @State contactId: number = 0;
  @State note: string = '';
  @State noticeTitle: string = '';
  @State date: string = '';
  @State time: string = '09:00';
  @State busy: boolean = false;
  private names: string[] = ['姓名', '职务', '邮箱', '手机', '微信备注名', 'QQ', '其他联系方式', '备注'];

  aboutToAppear(): void { void this.refresh(); }
  async refresh(): Promise<void> {
    try { this.rows = await Db.contacts(); } catch (err) { this.note = String(err); }
  }
  open(item?: StudentContact): void {
    this.contactId = item?.id ?? 0;
    this.fields = item ? [item.name,item.title,item.email,item.phone,item.wechat,item.qq,item.extra,item.note] : ['', '', '', '', '', '', '', ''];
    this.editing = true;
    this.note = ''; this.noticeTitle = ''; this.date = Db.today();
  }
  async save(): Promise<void> {
    if (this.busy) return;
    const f = this.fields;
    if (!f[0].trim()) { this.note = '请填写姓名'; return; }
    this.busy = true;
    try {
      await Db.saveContact({ id: this.contactId, name: f[0].trim(), title: f[1], email: f[2], phone: f[3],
        wechat: f[4], qq: f[5], extra: f[6], note: f[7] });
      this.editing = false; this.note = '联系人已保存'; await this.refresh();
    } catch (err) { this.note = String(err); } finally { this.busy = false; }
  }
  confirmDelete(): void {
    AlertDialog.show({ title: '删除联系人', message: `确认删除「${this.fields[0]}」吗？`,
      primaryButton: { value: '取消', action: () => {} },
      secondaryButton: { value: '删除', action: () => { void this.drop(); } } });
  }
  async drop(): Promise<void> {
    try { await Db.deleteContact(this.contactId); this.editing = false; this.note = '已删除'; await this.refresh(); }
    catch (err) { this.note = String(err); }
  }
  async remind(): Promise<void> {
    if (this.busy) return;
    const date = this.date.trim(), time = this.time.trim(), title = this.noticeTitle.trim();
    if (!title || !validMailDate(date) || !validMailTime(time) || new Date(date + 'T' + time + ':00').getTime() <= Date.now()) {
      this.note = '请填写通知内容和未来的日期、时间'; return;
    }
    this.busy = true;
    try {
      const label = `${this.fields[0]} · ${title}`;
      if (await Db.hasEvent(label, date, time)) { this.note = '日历中已有相同提醒'; return; }
      const eventId = await Db.addEvent({ title: label, date: date, start_time: time });
      const reminderId = await this.schedule(label, date, time);
      await Db.setRemindMinutes(eventId, 0);
      if (reminderId > 0) await Db.setReminderId(eventId, reminderId);
      this.note = reminderId > 0 ? '已写入日历并预约本机通知' : '已写入日历，系统未能预约通知';
    } catch (err) { this.note = String(err); } finally { this.busy = false; }
  }
  build() {
    Column({ space: 8 }) {
      if (!this.editing) {
        TextInput({ text: this.query, placeholder: '查找姓名、职务、邮箱或电话' }).onChange(v => { this.query = v; })
        Button('新增联系人').onClick(() => this.open())
        ForEach(this.rows.filter((r: StudentContact) => [r.name,r.title,r.email,r.phone].join(' ').toLowerCase().includes(this.query.toLowerCase())),
          (row: StudentContact) => {
            Text(row.name + (row.title ? ' · ' + row.title : '')).width('100%').padding(8).onClick(() => this.open(row))
          }, (row: StudentContact) => String(row.id))
      } else {
        ForEach(this.names, (label: string, i: number) => {
          Text(label).fontSize(12)
          TextInput({ text: this.fields[i], placeholder: label }).onChange((v: string) => { this.fields[i] = v; })
        }, (label: string) => label)
        Row({ space: 8 }) {
          Button('保存').onClick(() => { void this.save(); })
          Button('返回').onClick(() => { this.editing = false; this.note = ''; })
          if (this.contactId > 0) { Button('删除').onClick(() => this.confirmDelete()) }
        }.enabled(!this.busy)
        if (this.contactId > 0) {
          Text('定时提醒自己联系此人').fontWeight(FontWeight.Bold)
          TextInput({ text: this.noticeTitle, placeholder: '提醒内容' }).onChange(v => { this.noticeTitle = v; })
          Row({ space: 6 }) {
            TextInput({ text: this.date, placeholder: 'YYYY-MM-DD' }).layoutWeight(2).onChange(v => { this.date = v; })
            TextInput({ text: this.time, placeholder: 'HH:MM' }).layoutWeight(1).onChange(v => { this.time = v; })
          }
          Button('预约本机通知').enabled(!this.busy).onClick(() => { void this.remind(); })
        }
      }
      if (this.note) { Text(this.note).fontSize(13) }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}
