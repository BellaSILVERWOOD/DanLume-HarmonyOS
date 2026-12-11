import { Db } from './Db';
import { fetchMailList } from './Mail';
import { buffer } from '@kit.ArkTS';
import cryptoFramework from '@ohos.security.cryptoFramework';

export function validSender(sender: string): boolean { return /^[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}$/i.test(sender); }
export function matchesSender(from: string, sender: string): boolean {
  const addr = /<([^<>]+)>\s*$/.exec(from);
  return (addr ? addr[1] : from).trim().toLowerCase() === sender.trim().toLowerCase();
}

export class MailWatch {
  private busy: boolean = false;
  private timer: number = -1;
  private epoch: number = 0;
  start(changed: () => void): void {
    if (this.timer >= 0) return;
    const tick = async (): Promise<void> => {
      try {
        if (await Db.getSetting('mail_watch_enabled','0') !== '1') return;
        const last = Number(await Db.getSetting('mail_watch_last','0'));
        if (Date.now() - last < 15 * 60 * 1000) return;
        await this.check(); changed();
      } catch (_) { /* 手动检查显示详细错误，下一次前台计时重试。 */ }
    };
    this.timer = setInterval(() => { void tick(); }, 15 * 60 * 1000);
    void tick();
  }
  stop(): void {
    this.epoch++;
    if (this.timer >= 0) clearInterval(this.timer);
    this.timer = -1;
  }
  async check(): Promise<number> {
    if (this.busy) throw new Error('正在检查邮箱');
    this.busy = true;
    const epoch = this.epoch;
    try {
      const sender = (await Db.getSetting('mail_watch_sender','')).trim().toLowerCase();
      const account = (await Db.getSetting('mail_address','')).trim().toLowerCase();
      if (!validSender(sender)) throw new Error('请先保存完整的发件人地址');
      if (!account) throw new Error('请先配置自己的邮箱');
      const list = await fetchMailList('INBOX', 30, sender);
      if (epoch !== this.epoch || account !== (await Db.getSetting('mail_address','')).trim().toLowerCase()
        || sender !== (await Db.getSetting('mail_watch_sender','')).trim().toLowerCase()) return 0;
      let matches = 0;
      for (const mail of list) {
        if (!matchesSender(mail.from, sender)) continue;
        if (epoch !== this.epoch) return matches;
        const key = JSON.stringify([account, mail.messageId || JSON.stringify([sender, mail.date, mail.subject])]);
        const hasher = cryptoFramework.createMd('SHA256');
        const encoded = buffer.from(key, 'utf8');
        const bytes = new Uint8Array(encoded.length);
        for (let index = 0; index < encoded.length; index++) bytes[index] = encoded[index];
        await hasher.update({ data: bytes });
        const digest = await hasher.digest();
        await Db.addWatchedMail('mw_' + buffer.from(digest.data).toString('hex'), mail.subject || '无主题', sender);
        matches++;
      }
      await Db.setSetting('mail_watch_last',String(Date.now()));
      return matches;
    } finally { this.busy = false; }
  }
}
