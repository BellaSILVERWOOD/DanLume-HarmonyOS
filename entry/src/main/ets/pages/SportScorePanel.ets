import webview from '@ohos.web.webview';
import util from '@ohos.util';
import common from '@ohos.app.ability.common';

const PORTAL = 'https://fdtyjw.fudan.edu.cn/sportscore/';
const UIS = 'https://id.fudan.edu.cn/';

function oldIdentitySite(url: string): boolean {
  return /^https?:\/\/(?:uis|tac)\.fudan\.edu\.cn(?::\d+)?(?:[/?#]|$)/i.test(url);
}

@Component
export struct SportScorePanel {
  onClose: () => void = () => {};
  onResult: (count: number) => Promise<void> = async (_count: number): Promise<void> => {};
  onStatus: (status: string) => void = (_status: string): void => {};
  @State private hint: string = '正在查询体育系统中的个人考勤…';
  private controller: webview.WebviewController = new webview.WebviewController();
  private probe: string = '';
  private timer: number = -1;
  private active: boolean = false;
  private busy: boolean = false;
  private epoch: number = 0;
  private displayed: number = -1;
  private visitedUis: boolean = false;
  private manuallyChecking: boolean = false;
  private legacyBlocked: boolean = false;

  aboutToAppear(): void {
    this.active = true;
    void this.prepare();
  }

  aboutToDisappear(): void {
    this.active = false;
    this.epoch++;
    if (this.timer >= 0) clearInterval(this.timer);
  }

  private async prepare(): Promise<void> {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const bytes = await ctx.resourceManager.getRawFileContent('sport-attendance.js');
      if (!this.active) return;
      this.probe = util.TextDecoder.create('utf-8').decodeToString(bytes);
      // 老体育系统的业务表格可在子框架内换页，并不总触发顶层 onPageEnd。
      this.timer = setInterval(() => { void this.readScore(); }, 1500);
      void this.readScore();
    } catch (_) {
      this.hint = '读取组件加载失败，请关闭后重试。';
    }
  }

  private async readScore(): Promise<void> {
    if (!this.active || this.busy || !this.probe.length) return;
    const epoch = this.epoch;
    this.busy = true;
    try {
      const url = this.controller.getUrl();
      if (this.legacyBlocked || oldIdentitySite(url)) {
        this.hint = '体育站链接指向旧认证。请点「新版 UIS」，再从应用大厅打开学校提供的体育入口。';
        this.onStatus('等待新版 UIS 体育入口');
        return;
      }
      if (/^https:\/\/id\.fudan\.edu\.cn(?:[/?#]|$)/i.test(url)) {
        this.hint = '在新版 UIS 完成登录，可从官方应用大厅进入体育服务，或点「回查考勤」检查体育会话。';
        this.onStatus('等待新版 UIS / 体育会话');
        return;
      }
      if (!/^https:\/\/fdtyjw\.fudan\.edu\.cn\/sportscore(?:\/|[?#]|$)/i.test(url)) {
        this.hint = '请从官方应用大厅进入体育服务，或点「回查考勤」。';
        this.onStatus('等待返回体育系统');
        return;
      }
      const raw = await this.controller.runJavaScript(this.probe);
      if (!this.active || this.epoch !== epoch) return;
      // 部分 ArkWeb 版本对 JS 返回字符串再加一层 JSON 引号。
      const value: string = raw.startsWith('"') ? JSON.parse(raw) as string : raw;
      if (/^count:\d{1,5}$/.test(value)) {
        const count = Number(value.slice(6));
        if (this.displayed !== count) {
          await this.onResult(count);
          if (!this.active || this.epoch !== epoch) return;
          this.displayed = count;
        }
        this.hint = `已更新首页：${count} 次`;
        this.onStatus('');
      } else if (value === 'login') {
        if (!this.visitedUis && !this.manuallyChecking) {
          this.openUis();
        } else {
          this.hint = '体育站仍显示游客首页。可在 UIS 应用大厅查找体育服务；体育站公告也提供「复旦智慧体育系统」小程序查询。';
          this.onStatus('体育站尚无个人考勤会话');
        }
      } else if (value === 'opening') {
        this.hint = '正在进入官方课外活动考勤页…';
        this.onStatus('正在读取考勤');
      } else if (value === 'unconfirmed') {
        this.hint = '当前表格未给出可确认的次数，请选择学期或在页面内查询。';
        this.onStatus('官网次数待确认');
      } else {
        this.hint = '请在官网选择「课外活动考勤」，显示个人考勤结果后会自动更新。';
        this.onStatus('等待个人考勤结果');
      }
    } catch (_) {
      if (this.active && this.epoch === epoch) {
        this.hint = '暂时无法更新首页，请检查官网页面后重试。';
        this.onStatus('本次更新失败');
      }
    } finally {
      this.busy = false;
    }
  }

  private openUis(): void {
    this.epoch++;
    this.visitedUis = true;
    this.legacyBlocked = false;
    this.hint = '正在打开复旦新版统一身份认证…';
    try { this.controller.loadUrl(UIS); }
    catch (_) { this.hint = '新版 UIS 暂未打开，请重试。'; }
  }

  private checkAttendance(): void {
    this.epoch++;
    this.manuallyChecking = true;
    this.legacyBlocked = false;
    this.displayed = -1;
    this.hint = '正在回查体育考勤…';
    this.onStatus('正在回查考勤');
    try {
      if (/^https:\/\/fdtyjw\.fudan\.edu\.cn\/sportscore(?:\/|[?#]|$)/i.test(this.controller.getUrl())) {
        this.controller.refresh();
      } else {
        this.controller.loadUrl(PORTAL);
      }
    }
    catch (_) { this.hint = '网页还在加载，请稍后重试。'; }
  }

  build() {
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        Button('返回').height(34).onClick(() => { this.onClose(); })
        Text('体育刷锻').fontSize(18).fontWeight(600).layoutWeight(1)
        Button('新版 UIS').height(34).onClick(() => { this.openUis(); })
        Button('回查考勤').height(34).onClick(() => { this.checkAttendance(); })
      }.width('100%').padding({ left: 12, right: 12, top: 8 })
      Text(this.hint).fontSize(13).fontColor($r('app.color.secondary')).width('100%').padding({ left: 12, right: 12 })
      Web({ src: PORTAL, controller: this.controller })
        .javaScriptAccess(true)
        .domStorageAccess(true)
        .fileAccess(false)
        .multiWindowAccess(false)
        .onOverrideUrlLoading((request: WebResourceRequest): boolean => {
          if (!oldIdentitySite(request.getRequestUrl())) return false;
          if (request.isMainFrame()) {
            this.legacyBlocked = true;
            this.hint = '此链接通往旧认证，请使用「新版 UIS」。';
            this.onStatus('请从新版 UIS 进入体育服务');
          }
          return true;
        })
        .onPageBegin((event?: OnPageBeginEvent) => {
          this.epoch++;
          // 部分系统版本会对服务端重定向直接发出加载事件。
          if (event && oldIdentitySite(event.url)) {
            this.legacyBlocked = true;
            try { this.controller.stop(); } catch (_) { }
          } else {
            this.legacyBlocked = false;
          }
        })
        .onPageEnd(() => { void this.readScore(); })
        .layoutWeight(1).width('100%')
    }.height('100%').width('100%').backgroundColor($r('app.color.surface'))
  }
}
