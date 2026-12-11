import { Db } from '../common/Db';
import { validSender } from '../common/MailWatch';

@Component
export struct MailWatchSettings {
  check: () => Promise<number> = async (): Promise<number> => 0;
  refresh: () => void = () => {};
  @State sender: string = '';
  @State watchEnabled: boolean = false;
  @State busy: boolean = true;
  @State note: string = '';
  aboutToAppear(): void { void this.load(); }
  async load(): Promise<void> {
    try {
      this.sender = await Db.getSetting('mail_watch_sender','');
      this.watchEnabled = await Db.getSetting('mail_watch_enabled','0') === '1';
    } catch (err) { this.note = String(err); } finally { this.busy = false; }
  }
  async save(now: boolean): Promise<void> {
    if (this.busy) return;
    const sender = this.sender.trim().toLowerCase();
    if ((sender || this.watchEnabled || now) && !validSender(sender)) { this.note = '请输入完整的发件人邮箱'; return; }
    this.busy = true;
    try {
      if (sender !== await Db.getSetting('mail_watch_sender','')) await Db.setSetting('mail_watch_last','0');
      await Db.setSetting('mail_watch_sender',sender);
      await Db.setSetting('mail_watch_enabled',this.watchEnabled ? '1' : '0');
      if (now) {
        const hits = await this.check();
        this.note = `匹配 ${hits} 封，已写入「今日」，重复邮件自动跳过`; this.refresh();
      } else this.note = '已保存';
    } catch (err) { this.note = String(err); } finally { this.busy = false; }
  }
  build() {
    Column({ space: 6 }) {
      Text('盯邮箱').fontWeight(FontWeight.Bold)
      Text('前台每 15 分钟检查此人最近 30 封来信，邮件标题会出现在「今日」。').fontSize(12)
      TextInput({ text: this.sender, placeholder: '发件人邮箱' }).onChange(v => { this.sender = v; })
      Row({ space: 8 }) {
        Toggle({ type: ToggleType.Switch, isOn: this.watchEnabled }).onChange(v => { this.watchEnabled = v; })
        Text('开启定时检查')
      }
      Row({ space: 6 }) {
        Button('保存').onClick(() => { void this.save(false); })
        Button('立即检查').onClick(() => { void this.save(true); })
      }
      if (this.note) { Text(this.note).fontSize(13) }
    }.enabled(!this.busy).width('100%').alignItems(HorizontalAlign.Start)
  }
}
