import { Db, EventRow, ChatSessionRow, MemoryRow, PaperRow, MemoItem, CountdownItem, HomeworkRow, CampusNoticeRow } from '../common/Db';
import { Api, PaperHit, AiProfile, ChatTurn } from '../common/Api';
import { importSystemCalendar, importDlpk, exportDayToSystem, importIcsFile } from '../common/Migrate';
import { PHONE_TOOL_NAMES, TOOL_LABELS, toolKey } from '../common/AiTools';
import { sendMail, fetchInbox, fetchInboxList, fetchMailList, fetchMailListWithPreview, fetchMailBody, fetchMailAttachments, fetchMailAttachmentContent, MailHeader, MailAttachment } from '../common/Mail';
import { syncEvents } from '../common/Sync';
import { SchoolInfo, Entitlement, loadSchools, loadEntitlement } from '../common/Gate';
import { joinClass, leaveClass, syncClassEvents, saveClassEvent } from '../common/ClassCal';
import { ClassEventRow } from '../common/Db';
import { duplicateReport, aiRateReport } from '../common/PaperTools';
import { SportScorePanel } from './SportScorePanel';
import { MemoEditor } from './MemoEditor';
import { StudentContacts } from './StudentContacts';
import { MailWatchSettings } from './MailWatchSettings';
import { MailReviewPanel } from './MailReviewPanel';
import { MailWatch } from '../common/MailWatch';
import { FormulaPanel } from './FormulaPanel';
import { LocalDocsPanel } from './LocalDocsPanel';
import { CampusVerification } from './CampusVerification';
import { AccountTools } from './AccountTools';
import { ThemePicker } from './ThemePicker';
import { isoWeek, mondayOf, shiftDate } from '../common/CalendarDays';
import { ChatCancellation } from '../common/Stream';
import { AnnouncementStream } from '../common/AnnouncementStream';
import { exportDlpk } from '../common/Backup';
import { AnswerReader, imageForChat } from '../common/ChatMedia';
import { parseMarkdown, MdBlock, MdKind, MdSpan } from '../common/Md';
import common from '@ohos.app.ability.common';
import reminderAgentManager from '@ohos.reminderAgentManager';
import notificationManager from '@ohos.notificationManager';
import { speechRecognizer } from '@kit.CoreSpeechKit';
import { picker, fileIo as fsKit, fileUri } from '@kit.CoreFileKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { camera, cameraPicker } from '@kit.CameraKit';
import abilityAccessCtrl, { Permissions } from '@ohos.abilityAccessCtrl';
import pasteboard from '@ohos.pasteboard';
import { promptAction } from '@kit.ArkUI';

interface ChatLine {
  role: 'user' | 'assistant';
  text: string;
  /** 推理模型给的思考过程（可能为空） */
  reasoning?: string;
}

/** 今日列表的一项（ArkTS 不允许对象字面量当类型，ForEach 回调也要写类型） */
interface EventItem {
  seriesComplete: boolean;
  repeat: string;
  color: string;
  id: number;
  title: string;
  start: string;
  done: boolean;
  reminderId: number;
}

/** 服务器公告（/api/v1/announcements 的 items 里用到的字段） */
interface NoticeItem {
  id: number;
  title: string;
  body: string;
  created_at: string;
}

interface FocusSession {
  end: number;
  reminder: number;
}

/** 记忆抽屉里的一行：0 = 文件夹标题，1 = 记忆条目 */
interface MemLine {
  kind: number;
  title: string;
  id: number;
  folder: string;
}

/** 日历月视图的一格（day = 0 表示补位空格） */
interface DayCell {
  day: number;
  date: string;
  count: number;
  inMonth: boolean;
  today: boolean;
}

@Entry
@Component
struct Index {
  private tabsController: TabsController = new TabsController();
  @State today: string = Db.today();
  @State events: EventItem[] = [];
  // 每个标签页各自的输入内容，别共用一个 draft（会在页面之间串）
  @State todayDraft: string = '';
  @State chatDraft: string = '';
  @State photoUri: string = '';
  private lastImage: string = '';
  private lastImageSession: number = 0;
  private reader: AnswerReader = new AnswerReader();
  @State readingText: string = '';
  @State chat: ChatLine[] = [];
  @State asking: boolean = false;
  private generation: ChatCancellation = new ChatCancellation();
  private approvalSession: number = 0;
  private allowedTools: Set<string> = new Set<string>();
  @State accountName: string = '';
  @State sportOpen: boolean = false;
  @State sportCount: number = -1;
  @State sportDate: string = '';
  @State sportStatus: string = '';
  private sportCacheKey: string = '';
  private sportEpoch: number = 0;
  @State loginUser: string = '';
  @State loginPwd: string = '';
  @State message: string = '';
  // AI 接口（OpenAI 兼容）：可以存多组，聊天页顶部切换
  @State aiProfiles: AiProfile[] = [];
  @State aiActive: string = '';
  @State aiName: string = '';
  @State aiEditIndex: number = -1;
  @State aiToolsOn: boolean = false;
  @State toolOn: boolean[] = [];
  // 邮件
  @State mailAddress: string = '';
  @State mailAuth: string = '';
  @State mailSmtpHost: string = 'smtp.qq.com';
  @State mailSmtpPort: string = '465';
  @State mailImapHost: string = 'imap.qq.com';
  @State mailImapPort: string = '993';
  @State inboxText: string = '';
  @State mailBusy: boolean = false;
  @State mailEdit: boolean = false;
  @State mailTo: string = '';
  @State mailSubject: string = '';
  @State mailBody: string = '';
  @State inboxList: MailHeader[] = [];
  @State inboxDetail: string = '';
  // 首页邮箱页
  @State mailOpen: boolean = false;
  @State mailKind: string = 'INBOX';
  @State mailList: MailHeader[] = [];
  @State mailShown: MailHeader[] = [];
  @State mailDetail: string = '';
  @State mailLoading: boolean = false;
  // 邮箱：写信 / 抽屉 / 读信
  @State mailCompose: boolean = false;
  @State mailCc: string = '';
  @State mailSearch: string = '';
  @State mailDrawerOpen: boolean = false;
  @State mailReading: boolean = false;
  @State mailReadingSubject: string = '';
  @State mailReadingFrom: string = '';
  @State mailReadingDate: string = '';
  @State mailReadingBody: string = '';
  @State mailReadingSeq: number = 0;
  @State mailAttachments: MailAttachment[] = [];
  @State mailAttachBusy: boolean = false;
  @State syncing: boolean = false;
  // G13 教务与课程：桌面端同步下发的作业 + 教务通知（手机端只读）
  @State campusHomeworks: HomeworkRow[] = [];
  @State campusNotices: CampusNoticeRow[] = [];
  // 商业化门禁：院校等级 + 账号权益（全部以服务器返回为准）
  @State schools: SchoolInfo[] = [];
  @State schoolId: string = '';
  @State entPlan: string = 'free';
  @State entFeatures: string = 'schedule,papers';
  // 班级共用日程
  @State classInput: string = '';
  @State classId: string = '';
  @State classRole: string = '';
  @State classDayRows: ClassEventRow[] = [];
  @State editingClassEvent: boolean = false;
  @State classEditUid: string = '';
  @State classEditTitle: string = '';
  @State classEditDesc: string = '';
  @State classEditDate: string = '';
  @State classEditStart: string = '';
  @State classEditEnd: string = '';
  // 小工具：备忘 / 倒计时 / 闪卡 / 番茄钟
  @State memos: MemoItem[] = [];
  @State memoDraft: string = '';
  @State countdowns: CountdownItem[] = [];
  @State cdTitle: string = '';
  @State cdDate: string = '';
  @State flashTotal: number = 0;
  @State flashQ: string = '';
  @State flashA: string = '';
  @State flashReveal: boolean = false;
  @State pomoLeft: number = 0;
  @State pomoOn: boolean = false;
  @State focusOpen: boolean = false;
  @State focusBusy: boolean = false;
  @State focusHint: string = '';
  private focusSession: FocusSession = { end: 0, reminder: -1 };
  pomoTimer: number = -1;
  // AI 历史会话 / 记忆
  @State drawer: string = 'none';
  @State settingsPage: string = '';
  @State sessions: ChatSessionRow[] = [];
  @State memories: MemoryRow[] = [];
  @State chatSessionId: number = 0;
  @State renamingId: number = 0;
  @State renameText: string = '';
  @State memId: number = 0;
  @State memTitle: string = '';
  @State memContent: string = '';
  @State memFolder: string = '';
  @State aiBase: string = '';
  @State aiModel: string = '';
  @State aiKey: string = '';
  @State serverUrl: string = '';
  @State notices: NoticeItem[] = [];
  private noticeStream: AnnouncementStream = new AnnouncementStream();
  private noticeEpoch: number = 0;
  private pageVisible: boolean = false;
  private mailWatcher: MailWatch = new MailWatch();
  // 行内编辑：editingId 是正在编辑的日程 id（0 = 没有在编辑）
  @State editingId: number = 0;
  @State editingTitle: string = '';
  // 日历页：month = "YYYY-MM"
  @State month: string = '';
  @State monthRows: EventRow[] = [];
  @State showingWeek: boolean = false;
  private calendarEpoch: number = 0;
  // 日历页：选中的那天 + 那天的事件 + 快速新增 / 编辑状态
  @State selDate: string = '';
  @State dayRows: EventRow[] = [];
  @State calDraft: string = '';
  @State calTime: string = '';
  @State editEventId: number = 0;
  @State editTitle: string = '';
  @State editStart: string = '';
  @State editEnd: string = '';
  @State editDate: string = '';
  @State editDesc: string = '';
  @State editColor: string = '';
  @State editRepeat: string = '';
  @State editUntil: string = '';
  private repeatLabels: Record<string, string> = { '': '不重复', 'daily': '每天', 'weekly': '每周', 'monthly': '每月', 'yearly': '每年' };
  @State editAllDay: boolean = false;
  @State editRemind: number = 10;
  @State customRemind: string = '';
  @State sheetOpen: boolean = false;
  // 文献页（arXiv）
  @State paperQuery: string = '';
  @State papers: PaperHit[] = [];
  @State paperBusy: boolean = false;
  @State paperOffset: number = 0;
  @State paperHasMore: boolean = true;
  @State paperSel: number = -1;
  // 我的文献库
  @State library: PaperRow[] = [];
  @State libraryQuery: string = '';
  @State libraryProject: string = '';
  @State filteredLibrary: PaperRow[] = [];
  @State paperProject: string = '';
  private libraryFilterEpoch: number = 0;
  @State paperEditId: number = 0;
  @State paperNote: string = '';
  @State paperStars: number = 0;
  @State paperColor: string = '';
  // 论文工具（查重 / 美化 / AI 率）：用户粘贴原文，或对选中的检索结果执行
  @State paperToolMode: string = 'text';
  @State paperTitle: string = '';
  @State paperText: string = '';
  @State paperToolBusy: boolean = false;
  @State paperToolResult: string = '';
  @State listening: boolean = false;
  // 语音识别引擎（第一次用时创建，之后复用）
  asrEngine: speechRecognizer.SpeechRecognitionEngine | null = null;
  lastStreamAt: number = 0;

  /** 每晚 18:00 之后第一次打开 App，自动把当天对话整理成记忆（一天只跑一次） */
  async maybeOrganizeMemories(): Promise<void> {
    const now = new Date();
    if (now.getHours() < 18) {
      return;
    }
    const today = Db.today();
    const done = await Db.getSetting('memory_org_day', '');
    if (done === today) {
      return;
    }
    const toolsOn = (await Db.getSetting('ai_tools_enabled', '0')) === '1';
    if (!toolsOn) {
      return;
    }
    await Db.setSetting('memory_org_day', today);
    const result = await Api.organizeToday();
    this.message = `记忆整理：${result}`;
    this.memories = await Db.memoryList();
  }

  aboutToAppear(): void {
    // AI 工具（打开链接 / 读写沙箱文件）要用到应用上下文
    AppStorage.setOrCreate('abilityContext', getContext(this) as common.UIAbilityContext);
    this.reloadToday();
    this.reloadAccount();
    this.reloadAi();
    this.reloadMail();
    this.reloadTools();
    this.reloadLibrary();
    this.reloadGate().catch(() => { });
    this.reloadClass().catch(() => { });
    void this.maybeOrganizeMemories();
    if (this.month.length === 0) {
      this.month = this.today.slice(0, 7);
    }
    if (this.selDate.length === 0) {
      this.selDate = this.today;
    }
    this.reloadMonth();
    this.reloadDay();
  }

  onPageShow(): void {
    this.pageVisible = true;
    this.mailWatcher.start(() => { void this.reloadToday(); });
    void this.restoreFocus();
    this.restartNotices();
  }

  onPageHide(): void {
    this.stopReading();
    this.pageVisible = false;
    this.mailWatcher.stop();
    clearInterval(this.pomoTimer);
    this.noticeStream.stop();
    this.noticeEpoch++;
  }

  restartNotices(): void {
    if (this.pageVisible) this.noticeStream.start(() => { void this.pullAnnouncements(false); });
  }

  // ------------------------------------------------------------ 数据
  async reloadToday(): Promise<void> {
    const rows = await Db.eventsOn(this.today);
    this.events = rows.map((row): EventItem => {
      const item: EventItem = {
        seriesComplete: row.done_dates === '*',
        repeat: row.repeat ?? '',
        color: row.color,
        id: row.id,
        title: row.title,
        start: row.start_time,
        done: row.done,
        reminderId: row.reminder_id,
      };
      return item;
    });
  }

  // ------------------------------------------------------------ 日历
  async reloadMonth(): Promise<void> {
    if (this.month.length === 0) {
      this.month = this.today.slice(0, 7);
    }
    const epoch = ++this.calendarEpoch;
    let rows: EventRow[] = [];
    if (this.showingWeek) {
      const first = mondayOf(this.selDate || this.today);
      const last = shiftDate(first, 6);
      rows = await Db.eventsBetween(first, last);
    } else {
      rows = await Db.eventsInMonth(this.month);
    }
    if (epoch === this.calendarEpoch) this.monthRows = rows;
  }

  /** 日历页下半部分：选中那天的日程 */
  async reloadDay(): Promise<void> {
    if (this.selDate.length === 0) {
      this.dayRows = [];
      return;
    }
    this.dayRows = await Db.eventsOn(this.selDate);
  }

  async selectDay(date: string): Promise<void> {
    if (date.length === 0) {
      return;
    }
    this.selDate = date;
    if (this.showingWeek) {
      this.month = date.slice(0, 7);
      await this.reloadMonth();
    }
    this.editEventId = 0;
    await this.reloadDay();
    await this.reloadClassDay();
  }

  jumpToday(): void {
    this.today = Db.today();
    this.month = this.today.slice(0, 7);
    this.selDate = this.today;
    this.reloadMonth();
    this.reloadDay();
    this.reloadToday();
  }

  dayLabel(): string {
    if (this.selDate.length === 0) {
      return '';
    }
    const y = parseInt(this.selDate.slice(0, 4), 10);
    const m = parseInt(this.selDate.slice(5, 7), 10);
    const d = parseInt(this.selDate.slice(8, 10), 10);
    const names: string[] = ['周日', '周一', '周二', '周三', '周四', '周五', '周六'];
    return `${m} 月 ${d} 日 ${names[new Date(y, m - 1, d).getDay()]}`;
  }

  /** 往选中的那天加一条（时间是可选，格式 HH:MM） */
  async addOnSelected(): Promise<void> {
    const title = this.calDraft.trim();
    if (title.length === 0) {
      this.message = '先写要做什么';
      return;
    }
    if (this.selDate.length === 0) {
      this.selDate = this.today;
    }
    await Db.addEvent({
      title: title,
      date: this.selDate,
      start_time: this.calTime.trim(),
      end_time: '',
    });
    this.calDraft = '';
    this.message = `已加到 ${this.selDate}`;
    await this.reloadDay();
    await this.reloadMonth();
    await this.reloadToday();
  }

  pad2(n: number): string {
    return n < 10 ? `0${n}` : `${n}`;
  }

  /** 打开「新建日程」弹出的表单（跟系统日历一样是从底部升起的整页） */
  openNewSheet(): void {
    this.editRepeat = '';
    this.editUntil = '';
    this.editColor = '';
    this.editEventId = 0;
    this.editTitle = '';
    this.editDesc = '';
    this.editDate = this.selDate.length > 0 ? this.selDate : Db.today();
    this.editStart = '09:00';
    this.editEnd = '10:00';
    this.editAllDay = false;
    this.editRemind = 10;
    this.editingClassEvent = false;
    this.sheetOpen = true;
  }

  openEditSheet(row: EventRow): void {
    this.editRepeat = row.repeat ?? '';
    this.editUntil = row.repeat_until ?? '';
    this.editColor = row.color;
    this.editEventId = row.id;
    this.editTitle = row.title;
    this.editDesc = row.description;
    this.editDate = row.seriesDate || row.date;
    this.editStart = row.start_time.length > 0 ? row.start_time : '09:00';
    this.editEnd = row.end_time.length > 0 ? row.end_time : '10:00';
    this.editAllDay = row.start_time.length === 0;
    this.editRemind = row.remind_minutes;
    this.editingClassEvent = false;
    this.sheetOpen = true;
  }

  cancelClassEdit(): void {
    this.sheetOpen = false;
    this.classEditUid = '';
  }

  /** 班级日程编辑表单（只有管理员会打开） */
  @Builder
  classEventSheet() {
    Column({ space: 12 }) {
      Row({ space: 10 }) {
        Text('✕')
          .fontSize(16)
          .fontColor($r('app.color.content'))
          .width(36)
          .height(36)
          .textAlign(TextAlign.Center)
          .borderRadius(18)
          .backgroundColor('#F1F2F4')
          .onClick(() => { this.cancelClassEdit(); })
        Text(this.classEditUid.length > 0 ? '编辑班级日程' : '发布班级日程')
          .fontSize(17)
          .fontWeight(600)
          .fontColor($r('app.color.content'))
          .layoutWeight(1)
          .textAlign(TextAlign.Center)
        Text('✓')
          .fontSize(18)
          .fontColor('#ffffff')
          .width(36)
          .height(36)
          .textAlign(TextAlign.Center)
          .borderRadius(18)
          .backgroundColor('#c8546a')
          .onClick(() => { void this.saveClassEdit(); })
      }
      .width('100%')

      Column({ space: 0 }) {
        TextInput({ text: this.classEditTitle, placeholder: '标题（如：周五班会）' })
          .height(52)
          .fontSize(15)
          .backgroundColor(Color.Transparent)
          .onChange((v: string) => { this.classEditTitle = v; })
        Divider().color('#EFEFF3').margin({ left: 12, right: 12 })
        TextInput({ text: this.classEditDesc, placeholder: '说明 / 地点' })
          .height(52)
          .fontSize(14)
          .backgroundColor(Color.Transparent)
          .onChange((v: string) => { this.classEditDesc = v; })
      }
      .width('100%')
      .borderRadius(16)
      .backgroundColor($r('app.color.surface'))

      Column({ space: 0 }) {
        Row({ space: 8 }) {
          Text('日期').fontSize(15).fontColor($r('app.color.content')).layoutWeight(1)
          Text(this.classEditDate).fontSize(13).fontColor($r('app.color.secondary'))
        }
        .width('100%')
        .height(52)
        .padding({ left: 12, right: 12 })
        Divider().color('#EFEFF3').margin({ left: 12, right: 12 })
        Row({ space: 6 }) {
          TextInput({ text: this.classEditStart, placeholder: '开始 15:00' })
            .layoutWeight(1)
            .height(44)
            .fontSize(13)
            .onChange((v: string) => { this.classEditStart = v; })
          TextInput({ text: this.classEditEnd, placeholder: '结束 16:00' })
            .layoutWeight(1)
            .height(44)
            .fontSize(13)
            .onChange((v: string) => { this.classEditEnd = v; })
        }
        .width('100%')
        .padding({ left: 12, right: 12, top: 4, bottom: 8 })
      }
      .width('100%')
      .borderRadius(16)
      .backgroundColor($r('app.color.surface'))

      if (this.classEditUid.length > 0) {
        Button('删除这条班级日程')
          .height(46)
          .width('100%')
          .backgroundColor($r('app.color.surface'))
          .fontColor('#c8546a')
          .fontSize(15)
          .onClick(() => { this.deleteClassEdit(); })
      }
      Blank()
    }
    .padding(16)
    .width('100%')
    .height('100%')
    .backgroundColor('#F2F3F5')
  }

  cancelEdit(): void {
    this.sheetOpen = false;
    this.editEventId = 0;
  }

  pickEditDate(until: boolean = false): void {
    const date = until ? this.editUntil || this.editDate : this.editDate;
    const y = parseInt(date.slice(0, 4), 10);
    const m = parseInt(date.slice(5, 7), 10);
    const d = parseInt(date.slice(8, 10), 10);
    const selected = new Date(isNaN(y) ? 2026 : y, isNaN(m) ? 0 : m - 1, isNaN(d) ? 1 : d);
    DatePickerDialog.show({
      start: new Date(2020, 0, 1),
      end: new Date(2035, 11, 31),
      selected: selected,
      onDateAccept: (value: Date) => {
        const selectedDate = `${value.getFullYear()}-${this.pad2(value.getMonth() + 1)}-${this.pad2(value.getDate())}`;
        if (until) this.editUntil = selectedDate;
        else this.editDate = selectedDate;
      },
    });
  }

  /** which: 1 = 开始，2 = 结束 */
  pickTime(which: number): void {
    const base = which === 1 ? this.editStart : this.editEnd;
    const hh = parseInt(base.slice(0, 2), 10);
    const mm = parseInt(base.slice(3, 5), 10);
    TimePickerDialog.show({
      selected: new Date(2026, 0, 1, isNaN(hh) ? 9 : hh, isNaN(mm) ? 0 : mm),
      useMilitaryTime: true,
      onAccept: (value: TimePickerResult) => {
        const t = `${this.pad2(value.hour)}:${this.pad2(value.minute)}`;
        if (which === 1) {
          this.editStart = t;
        } else {
          this.editEnd = t;
        }
      },
    });
  }

  remindTextOf(minutes: number): string {
    if (minutes <= 0) {
      return '不提醒';
    }
    if (minutes % 1440 === 0) {
      return `${minutes / 1440} 天前`;
    }
    if (minutes % 60 === 0) {
      return `${minutes / 60} 小时前`;
    }
    return `${minutes} 分钟前`;
  }

  @Builder
  remindMenu() {
    Column({ space: 2 }) {
      ForEach([0, 5, 10, 15, 30, 60, 1440], (minutes: number) => {
        Row() {
          Text(this.remindTextOf(minutes))
            .fontSize(13)
            .fontColor(minutes === this.editRemind ? '#c8546a' : '#1f2328')
        }
        .width(150)
        .padding({ left: 12, right: 12, top: 9, bottom: 9 })
        .borderRadius(8)
        .onClick(() => { this.editRemind = minutes; })
      }, (minutes: number) => `${minutes}`)
      Divider().color('#EEEEF1')
      Row({ space: 6 }) {
        TextInput({ text: this.customRemind, placeholder: '自定义分钟' })
          .width(86)
          .height(32)
          .fontSize(12)
          .onChange((v: string) => { this.customRemind = v; })
        Text('用这个')
          .fontSize(12)
          .fontColor('#c8546a')
          .onClick(() => {
            const n = parseInt(this.customRemind, 10);
            if (!isNaN(n) && n >= 0) {
              this.editRemind = n;
            }
          })
      }
      .width(150)
      .padding({ left: 12, right: 12, top: 6, bottom: 6 })
    }
    .width(150)
    .padding(6)
    .borderRadius(12)
    .backgroundColor($r('app.color.surface'))
    .shadow({ radius: 16, color: '#1F2A2A40', offsetY: 6 })
  }

  /** 用 reminderAgent 建一条「到点弹通知」；返回 reminder id（0 = 失败） */
  async publishReminder(title: string, date: string, start: string, minutes: number): Promise<number> {
    const context = getContext(this) as common.UIAbilityContext;
    try {
      await notificationManager.requestEnableNotification(context);
    } catch (e) {
      // 拒绝通知权限时 publish 会失败，下面返回 0
    }
    const y = parseInt(date.slice(0, 4), 10);
    const m = parseInt(date.slice(5, 7), 10);
    const d = parseInt(date.slice(8, 10), 10);
    const clock = start.length >= 5 ? start : '09:00';
    const hh = parseInt(clock.slice(0, 2), 10);
    const mm = parseInt(clock.slice(3, 5), 10);
    const when = new Date(isNaN(y) ? 2026 : y, isNaN(m) ? 0 : m - 1, isNaN(d) ? 1 : d,
      isNaN(hh) ? 9 : hh, isNaN(mm) ? 0 : mm, 0);
    when.setMinutes(when.getMinutes() - Math.max(0, minutes));
    const request: reminderAgentManager.ReminderRequestCalendar = {
      reminderType: reminderAgentManager.ReminderType.REMINDER_TYPE_CALENDAR,
      dateTime: {
        year: when.getFullYear(),
        month: when.getMonth() + 1,
        day: when.getDate(),
        hour: when.getHours(),
        minute: when.getMinutes(),
        second: 0,
      },
      title: '日程提醒',
      content: title,
      expiredContent: title,
      snoozeTimes: 0,
      ringDuration: 5,
      wantAgent: { pkgName: 'com.danlume.app.harmony', abilityName: 'EntryAbility' },
    };
    try {
      return await reminderAgentManager.publishReminder(request);
    } catch (err) {
      this.message = `设提醒失败：${err}`;
      return 0;
    }
  }

  async saveSheet(): Promise<void> {
    const title = this.editTitle.trim();
    if (title.length === 0) {
      this.message = '先写标题';
      return;
    }
    const date = this.editDate.length > 0 ? this.editDate : (this.selDate.length > 0 ? this.selDate : Db.today());
    const start = this.editAllDay ? '' : this.editStart;
    const until = this.editRepeat ? this.editUntil : '';
    if (until && until < date) {
      this.message = '重复截止日期不能早于开始日期';
      return;
    }
    const end = this.editAllDay ? '' : this.editEnd;
    let eventId = this.editEventId;
    let oldReminder = 0;
    if (eventId > 0) {
      const old = await Db.eventById(eventId);
      const done = old !== null ? old.done : false;
      oldReminder = old !== null ? old.reminder_id : 0;
      await Db.updateEventFields(eventId, title, date, start, end, done, this.editDesc.trim(), this.editColor,
        this.editRepeat, until);
      this.message = '已保存';
    } else {
      eventId = await Db.addEvent({
        title: title,
        date: date,
        start_time: start,
        end_time: end,
        description: this.editDesc.trim(),
        color: this.editColor,
        repeat: this.editRepeat,
        repeat_until: until,
      });
      this.message = `已加到 ${date}`;
    }
    // 提醒：先撤旧的，再按这次选的提前量建新的
    if (oldReminder > 0) {
      try {
        await reminderAgentManager.cancelReminder(oldReminder);
      } catch (e) {
        // 可能已被系统清理
      }
      await Db.setReminderId(eventId, 0);
    }
    await Db.setRemindMinutes(eventId, this.editRemind);
    if (this.editRemind > 0 && !this.editAllDay) {
      const rid = await this.publishReminder(title, date, start, this.editRemind);
      if (rid > 0) {
        await Db.setReminderId(eventId, rid);
      }
    }
    this.sheetOpen = false;
    this.editEventId = 0;
    this.selDate = date;
    if (this.month !== date.slice(0, 7)) {
      this.month = date.slice(0, 7);
    }
    await this.reloadMonth();
    await this.reloadDay();
    await this.reloadToday();
  }

  /** 删除前先确认 */
  deleteEditEvent(): void {
    if (this.editEventId === 0) {
      return;
    }
    const id = this.editEventId;
    AlertDialog.show({
      title: '删除日程',
      message: this.editRepeat ? '确认删除整个重复系列吗？' : '确认删除这条日程吗？',
      primaryButton: {
        value: '取消',
        action: () => {
          // 什么都不做
        },
      },
      secondaryButton: {
        value: '删除',
        fontColor: '#c8546a',
        action: () => {
          void this.doDeleteEvent(id);
        },
      },
    });
  }

  async doDeleteEvent(id: number): Promise<void> {
    const row = await Db.eventById(id);
    if (row !== null && row.reminder_id > 0) {
      try {
        await reminderAgentManager.cancelReminder(row.reminder_id);
      } catch (e) {
        // 忽略
      }
    }
    await Db.deleteEvent(id);
    this.editEventId = 0;
    this.sheetOpen = false;
    this.message = '已删除';
    await this.reloadDay();
    await this.reloadMonth();
    await this.reloadToday();
  }

  async toggleDayDone(row: EventRow): Promise<void> {
    if (row.done_dates === '*') { this.confirmReopenSeries(row.id, row.date); return; }
    await Db.setDone(row.id, !row.done, row.date);
    await this.reloadDay();
    await this.reloadMonth();
    await this.reloadToday();
  }

  /** 把系统日历里的事件导进 DanLume */
  async importCalendar(): Promise<void> {
    try {
      const context = getContext(this) as common.UIAbilityContext;
      this.message = await importSystemCalendar(context);
    } catch (err) {
      this.message = `导入系统日历失败：${err}`;
    }
    // 导入结果用对话框显示（多行诊断信息，toast 看不全）
    AlertDialog.show({
      title: '导入手机日历',
      message: this.message,
      confirm: {
        value: '知道了',
        action: () => {
          // 什么都不做
        },
      },
    });
    await this.reloadToday();
    await this.reloadMonth();
    await this.reloadDay();
  }

  /** 导入 .ics（系统日历账户读不出来时的兜底） */
  async importIcs(): Promise<void> {
    try {
      const context = getContext(this) as common.UIAbilityContext;
      this.message = await importIcsFile(context);
    } catch (err) {
      this.message = `导入 .ics 失败：${err}`;
    }
    AlertDialog.show({
      title: '导入 .ics',
      message: this.message,
      confirm: {
        value: '知道了',
        action: () => {
          // 什么都不做
        },
      },
    });
    await this.reloadToday();
    await this.reloadMonth();
    await this.reloadDay();
  }

  /** 把选中那天的日程写进系统日历 */
  async exportDayCalendar(): Promise<void> {
    try {
      const context = getContext(this) as common.UIAbilityContext;
      const date = this.selDate.length > 0 ? this.selDate : this.today;
      this.message = await exportDayToSystem(context, date);
    } catch (err) {
      this.message = `写入系统日历失败：${err}`;
    }
    try {
      promptAction.showToast({ message: this.message, duration: 3000 });
    } catch (e) {
      // 忽略
    }
    await this.reloadDay();
    await this.reloadMonth();
  }

  /** 从电脑端导出的 .dlpk 数据包导入日程 */
  async exportBackup(): Promise<void> {
    try {
      this.message = await exportDlpk(getContext(this) as common.UIAbilityContext);
    } catch (err) {
      this.message = `导出失败：${err.message}`;
    }
    AlertDialog.show({ title: '导出数据包', message: this.message, confirm: { value: '关闭', action: () => {} } });
  }

  async importComputer(): Promise<void> {
    try {
      const context = getContext(this) as common.UIAbilityContext;
      this.message = await importDlpk(context);
    } catch (err) {
      this.message = `导入数据包失败：${err}`;
    }
    try {
      promptAction.showToast({ message: this.message, duration: 3500 });
    } catch (e) {
      // 忽略
    }
    await this.reloadToday();
    await this.reloadMonth();
  }

  shiftMonth(delta: number): void {
    if (this.showingWeek) {
      void this.selectDay(shiftDate(this.selDate || this.today, delta * 7));
      return;
    }
    const y = parseInt(this.month.slice(0, 4), 10);
    const m = parseInt(this.month.slice(5, 7), 10) + delta;
    const first = new Date(y, m - 1, 1);
    const yy = first.getFullYear();
    const mm = `${first.getMonth() + 1}`.padStart(2, '0');
    this.month = `${yy}-${mm}`;
    this.reloadMonth();
  }

  monthLabel(): string {
    return `${this.month.slice(0, 4)} 年 ${parseInt(this.month.slice(5, 7), 10)} 月`;
  }

  countOn(date: string): number {
    let count = 0;
    for (const row of this.monthRows) {
      if (row.date === date) {
        count += 1;
      }
    }
    return count;
  }

  /** 同一天里时间重叠 → 卡片右上角标「冲突」 */
  isConflict(row: EventRow): boolean {
    if (row.start_time.length === 0) {
      return false;
    }
    const aEnd = row.end_time.length > 0 ? row.end_time : row.start_time;
    if (aEnd === row.start_time) {
      return false;
    }
    for (const other of this.dayRows) {
      if (other.id === row.id || other.start_time.length === 0) {
        continue;
      }
      const bEnd = other.end_time.length > 0 ? other.end_time : other.start_time;
      if (bEnd === other.start_time) {
        continue;
      }
      if (row.start_time < bEnd && other.start_time < aEnd) {
        return true;
      }
    }
    return false;
  }

  /** 日历格子里最多画 3 个小点表示「这天有几条」 */
  dotsFor(count: number): number[] {
    const dots: number[] = [];
    const n = count > 3 ? 3 : count;
    for (let i = 0; i < n; i += 1) {
      dots.push(i);
    }
    return dots;
  }

  weekCells(): DayCell[] {
    if (this.showingWeek) {
      const first = mondayOf(this.selDate || this.today);
      const days: DayCell[] = [];
      for (let i = 0; i < 7; i++) {
        const date = shiftDate(first, i);
        days.push({ date: date, day: Number(date.slice(8)), count: this.countOn(date),
          inMonth: date.slice(0, 7) === this.month, today: date === Db.today() });
      }
      return days;
    }
    const y = parseInt(this.month.slice(0, 4), 10);
    const m = parseInt(this.month.slice(5, 7), 10);
    const lead = new Date(y, m - 1, 1).getDay();
    const days = new Date(y, m, 0).getDate();
    const cells: DayCell[] = [];
    for (let i = 0; i < lead; i += 1) {
      cells.push({ day: 0, date: '', count: 0, inMonth: false, today: false });
    }
    const now = Db.today();
    for (let d = 1; d <= days; d += 1) {
      const date = `${this.month}-${`${d}`.padStart(2, '0')}`;
      cells.push({
        day: d,
        date: date,
        count: this.countOn(date),
        inMonth: true,
        today: date === now,
      });
    }
    return cells;
  }

  openDay(date: string): void {
    if (date.length === 0) {
      return;
    }
    this.today = date;
    this.tabsController.changeIndex(0);
    this.reloadToday();
  }

  // ------------------------------------------------------------ 班级共用日程
  async reloadClass(): Promise<void> {
    this.classId = await Db.getSetting('class_id', '');
    this.classDayRows = [];
    if (this.classId.length === 0) {
      this.classRole = '';
      return;
    }
    try {
      this.classRole = await syncClassEvents(this.classId);
    } catch (e) {
      console.info(`[class] sync failed: ${e}`);
    }
    await this.reloadClassDay();
  }

  async reloadClassDay(): Promise<void> {
    const date = this.selDate.length > 0 ? this.selDate : this.today;
    this.classDayRows = this.classId.length > 0 ? await Db.classEventsOn(date) : [];
  }

  async joinMyClass(): Promise<void> {
    const result = await joinClass(this.classInput);
    this.message = result.message;
    if (result.ok) {
      this.classInput = '';
      await this.reloadClass();
    }
  }

  leaveMyClass(): void {
    if (this.classId.length === 0) {
      return;
    }
    const id = this.classId;
    AlertDialog.show({
      title: '退出班级',
      message: `确认退出 ${id} 吗？退出后看不到班级日程。`,
      primaryButton: { value: '取消', action: () => { } },
      secondaryButton: {
        value: '退出',
        fontColor: '#c8546a',
        action: () => { void this.doLeaveClass(id); },
      },
    });
  }

  async doLeaveClass(id: string): Promise<void> {
    try {
      this.message = await leaveClass(id);
    } catch (e) {
      this.message = `退出失败：${e instanceof Error ? e.message : e}`;
    }
    await this.reloadClass();
  }

  newClassEvent(): void {
    if (this.classRole !== 'admin') {
      this.message = '只有班级管理员可以发班级日程';
      return;
    }
    this.classEditUid = '';
    this.classEditTitle = '';
    this.classEditDesc = '';
    this.classEditDate = this.selDate.length > 0 ? this.selDate : this.today;
    this.classEditStart = '15:00';
    this.classEditEnd = '16:00';
    this.editingClassEvent = true;
    this.sheetOpen = true;
  }

  editClassEvent(row: ClassEventRow): void {
    this.classEditUid = row.uid;
    this.classEditTitle = row.title;
    this.classEditDesc = row.description;
    this.classEditDate = row.date;
    this.classEditStart = row.startTime;
    this.classEditEnd = row.endTime;
    this.editingClassEvent = true;
    this.sheetOpen = true;
  }

  async saveClassEdit(): Promise<void> {
    const row: ClassEventRow = {
      uid: this.classEditUid,
      classId: this.classId,
      title: this.classEditTitle.trim(),
      description: this.classEditDesc.trim(),
      date: this.classEditDate,
      startTime: this.classEditStart,
      endTime: this.classEditEnd,
      updatedAt: '',
      deleted: false,
    };
    if (row.title.length === 0) {
      this.message = '先写标题';
      return;
    }
    this.message = await saveClassEvent(this.classId, row);
    this.sheetOpen = false;
    await this.reloadClassDay();
  }

  deleteClassEdit(): void {
    if (this.classEditUid.length === 0) {
      return;
    }
    const row: ClassEventRow = {
      uid: this.classEditUid,
      classId: this.classId,
      title: this.classEditTitle,
      description: this.classEditDesc,
      date: this.classEditDate,
      startTime: this.classEditStart,
      endTime: this.classEditEnd,
      updatedAt: '',
      deleted: true,
    };
    AlertDialog.show({
      title: '删除班级日程',
      message: '确认删除这条班级日程吗？所有同学都会看不到。',
      primaryButton: { value: '取消', action: () => { } },
      secondaryButton: {
        value: '删除',
        fontColor: '#c8546a',
        action: () => {
          void this.doDeleteClassEdit(row);
        },
      },
    });
  }

  async doDeleteClassEdit(row: ClassEventRow): Promise<void> {
    this.message = await saveClassEvent(this.classId, row);
    this.sheetOpen = false;
    await this.reloadClassDay();
  }

  /** 加载院校名单与当前账号权益（服务器没部署时会退回安全默认） */
  async reloadGate(): Promise<void> {
    this.schools = await loadSchools();
    this.schoolId = await Db.getSetting('school_id', '');
    const ent: Entitlement = await loadEntitlement();
    this.entPlan = ent.plan;
    this.entFeatures = ent.features.join(',');
  }

  hasFeature(name: string): boolean {
    return this.entFeatures.split(',').indexOf(name) >= 0;
  }

  /** 校内能力：选中的学校已适配 + 账号有 campus 权益 */
  campusAvailable(): boolean {
    let ready = false;
    for (const item of this.schools) {
      if (item.id === this.schoolId && item.ready) {
        ready = true;
      }
    }
    return ready && this.hasFeature('campus');
  }

  schoolLabel(): string {
    for (const item of this.schools) {
      if (item.id === this.schoolId) {
        return item.name;
      }
    }
    return this.schoolId.length > 0 ? this.schoolId : '未选择';
  }

  async pickSchool(id: string): Promise<void> {
    this.schoolId = id;
    await Db.setSetting('school_id', id);
    this.message = this.campusAvailable()
      ? `${this.schoolLabel()}：校内能力可用`
      : `${this.schoolLabel()}：校内能力暂未开放，日程和论文可以正常使用`;
    await this.reloadGate();
  }

  async reloadAccount(): Promise<void> {
    this.accountName = await Db.getSetting('server_username', '');
    await this.reloadSport();
  }

  private async reloadSport(): Promise<void> {
    const epoch = ++this.sportEpoch;
    this.sportOpen = false;
    this.sportCacheKey = '';
    this.sportCount = -1;
    this.sportDate = '';
    this.sportStatus = '';
    const name = this.accountName;
    if (!name.length) return;
    const server = await Db.getSetting('server_url', 'https://43.108.99.38.sslip.io');
    const key = 'sport_attendance_v1:' + encodeURIComponent(server) + ':' + encodeURIComponent(name);
    const cached = await Db.getSetting(key, '');
    if (epoch !== this.sportEpoch || name !== this.accountName) return;
    this.sportCacheKey = key;
    const parts = cached.split('|');
    if (parts.length === 2 && /^\d{1,5}$/.test(parts[0]) && /^\d{4}-\d{2}-\d{2} \d{2}:\d{2}$/.test(parts[1])) {
      this.sportCount = Number(parts[0]);
      this.sportDate = parts[1];
    }
  }

  private async saveSport(count: number): Promise<void> {
    const epoch = this.sportEpoch;
    const key = this.sportCacheKey;
    const now = new Date();
    const date = Db.today() + ' ' + now.getHours().toString().padStart(2, '0') + ':' + now.getMinutes().toString().padStart(2, '0');
    if (key.length) await Db.setSetting(key, count.toString() + '|' + date);
    if (this.sportEpoch !== epoch) return;
    this.sportCount = count;
    this.sportDate = date;
    this.sportStatus = '';
  }

  onBackPress(): boolean {
    if (this.sportOpen) {
      this.sportOpen = false;
      return true;
    }
    return false;
  }

  async reloadAi(): Promise<void> {
    this.serverUrl = await Db.getSetting('server_url', 'https://43.108.99.38.sslip.io');
    this.aiProfiles = await Api.aiProfiles();
    const active = await Api.activeProfile();
    this.aiActive = active !== null ? active.name : '';
    if (active !== null) {
      this.aiName = active.name;
      this.aiBase = active.base;
      this.aiModel = active.model;
      this.aiKey = active.key;
    }
    this.aiToolsOn = (await Db.getSetting('ai_tools_enabled', '0')) === '1';
    const flags: boolean[] = [];
    for (const name of PHONE_TOOL_NAMES) {
      flags.push((await Db.getSetting(toolKey(name), '1')) === '1');
    }
    this.toolOn = flags;
  }

  /** AI 工具总开关 */
  async setToolsOn(on: boolean): Promise<void> {
    this.aiToolsOn = on;
    await Db.setSetting('ai_tools_enabled', on ? '1' : '0');
    this.message = on ? 'AI 现在可以调用工具了' : 'AI 只聊天，不碰本地数据';
  }

  /** 单个工具开关 */
  async setToolOn(index: number, on: boolean): Promise<void> {
    const flags: boolean[] = [];
    for (let i = 0; i < this.toolOn.length; i += 1) {
      flags.push(i === index ? on : this.toolOn[i]);
    }
    this.toolOn = flags;
    if (index >= 0 && index < PHONE_TOOL_NAMES.length) {
      await Db.setSetting(toolKey(PHONE_TOOL_NAMES[index]), on ? '1' : '0');
    }
  }

 // ------------------------------------------------------------ 邮件
  async reloadMail(): Promise<void> {
    this.mailAddress = await Db.getSetting('mail_address', '');
    this.mailAuth = await Db.getSetting('mail_auth', '');
    this.mailSmtpHost = await Db.getSetting('mail_smtp_host', 'smtp.qq.com');
    this.mailSmtpPort = await Db.getSetting('mail_smtp_port', '465');
    this.mailImapHost = await Db.getSetting('mail_imap_host', 'imap.qq.com');
    this.mailImapPort = await Db.getSetting('mail_imap_port', '993');
  }

  /** 按邮箱域名填好 SMTP / IMAP 服务器（QQ、163、复旦、Gmail、Outlook） */
  applyMailPreset(): void {
    const addr = this.mailAddress.trim().toLowerCase();
    const at = addr.indexOf('@');
    const domain = at >= 0 ? addr.substring(at + 1) : '';
    if (domain === 'qq.com' || domain === 'foxmail.com') {
      this.mailSmtpHost = 'smtp.qq.com';
      this.mailSmtpPort = '465';
      this.mailImapHost = 'imap.qq.com';
      this.mailImapPort = '993';
      this.message = '已按 QQ 邮箱填好（授权码在 QQ 邮箱设置 → 账户里生成）';
    } else if (domain === '163.com' || domain === '126.com') {
      this.mailSmtpHost = domain === '126.com' ? 'smtp.126.com' : 'smtp.163.com';
      this.mailSmtpPort = '465';
      this.mailImapHost = domain === '126.com' ? 'imap.126.com' : 'imap.163.com';
      this.mailImapPort = '993';
      this.message = '已按网易邮箱填好（授权码在网页版设置里开启）';
    } else if (domain.endsWith('fudan.edu.cn')) {
      this.mailSmtpHost = 'smtp.fudan.edu.cn';
      this.mailSmtpPort = '465';
      this.mailImapHost = 'imap.fudan.edu.cn';
      this.mailImapPort = '993';
      this.message = '已按复旦邮箱填好（如果连不上，问一下信息办端口）';
    } else if (domain === 'gmail.com') {
      this.mailSmtpHost = 'smtp.gmail.com';
      this.mailSmtpPort = '465';
      this.mailImapHost = 'imap.gmail.com';
      this.mailImapPort = '993';
      this.message = '已按 Gmail 填好（需要应用专用密码）';
    } else if (domain === 'outlook.com' || domain === 'hotmail.com' || domain === 'live.com') {
      this.mailSmtpHost = 'smtp.office365.com';
      this.mailSmtpPort = '587';
      this.mailImapHost = 'outlook.office365.com';
      this.mailImapPort = '993';
      this.message = '已按 Outlook 填好；注意 587 是 STARTTLS，目前这版只支持 465 直连 TLS';
    } else if (domain.length > 0) {
      this.message = `不认识 ${domain} 的邮件服务器，请手动填 SMTP / IMAP`;
    } else {
      this.message = '先填完整邮箱地址';
    }
  }

  async saveMail(): Promise<void> {
    if (this.mailSmtpHost.trim().length === 0 || this.mailImapHost.trim().length === 0) {
      this.applyMailPreset();
    }
    await Db.setSetting('mail_address', this.mailAddress.trim());
    await Db.setSetting('mail_auth', this.mailAuth.trim());
    await Db.setSetting('mail_smtp_host', this.mailSmtpHost.trim());
    await Db.setSetting('mail_smtp_port', this.mailSmtpPort.trim());
    await Db.setSetting('mail_imap_host', this.mailImapHost.trim());
    await Db.setSetting('mail_imap_port', this.mailImapPort.trim());
    this.message = '邮箱设置已保存';
    this.mailEdit = false;
  }

  /** 发一封测试邮件到自己 */
  async testMail(): Promise<void> {
    if (this.mailBusy) {
      return;
    }
    this.mailBusy = true;
    this.message = '正在发测试邮件…';
    try {
      this.message = await sendMail(this.mailAddress.trim(), '', 'DanLume 测试邮件',
        '这是一封来自手机端 DanLume 的测试邮件。');
    } catch (err) {
      this.message = `发送失败：${err}`;
    }
    this.mailBusy = false;
    AlertDialog.show({
      title: '发测试邮件',
      message: this.message,
      confirm: {
        value: '知道了',
        action: () => {
          // 什么都不做
        },
      },
    });
  }

  // ------------------------------------------------------------ 首页邮箱页
  async openMailbox(): Promise<void> {
    this.mailOpen = true;
    await this.loadMailbox('INBOX');
  }

  async loadMailbox(kind: string): Promise<void> {
    this.mailKind = kind;
    this.mailDetail = '';
    this.mailSearch = '';
    this.mailLoading = true;
    try {
      this.mailList = await fetchMailListWithPreview(kind, 12);
      this.mailShown = this.mailList;
      this.message = this.mailList.length > 0
        ? `${this.mailFolderLabel(kind)} ${this.mailList.length} 封`
        : '这个文件夹是空的';
    } catch (err) {
      this.message = `读邮件失败：${err instanceof Error ? err.message : err}`;
    }
    this.mailLoading = false;
  }

  mailFolderLabel(kind: string): string {
    switch (kind) {
      case 'INBOX':
        return '收件箱';
      case 'UNREAD':
        return '未读';
      case 'STARRED':
        return '星标';
      case 'SENT':
      case 'OUTBOX':
        return '发件箱';
      case 'DRAFTS':
        return '草稿';
      case 'TRASH':
        return '已删除';
      case 'JUNK':
        return '垃圾邮件';
      default:
        return kind;
    }
  }

  async openMailBody(item: MailHeader): Promise<void> {
    this.mailLoading = true;
    this.mailReadingSubject = item.subject;
    this.mailReadingFrom = this.mailKind === 'SENT' ? `发给：${item.to}` : item.from;
    this.mailReadingDate = item.date;
    this.mailReadingBody = '正在加载…';
    this.mailReadingSeq = item.index;
    this.mailAttachments = [];
    this.mailReading = true;
    try {
      this.mailReadingBody = await fetchMailBody(item.index, this.mailKind);
    } catch (err) {
      this.mailReadingBody = `读正文失败：${err instanceof Error ? err.message : err}`;
    }
    try {
      this.mailAttachments = await fetchMailAttachments(item.index, this.mailKind);
    } catch (err) {
      this.mailAttachments = [];
    }
    this.mailLoading = false;
  }

  async openMailAttachment(att: MailAttachment): Promise<void> {
    if (this.mailAttachBusy) {
      return;
    }
    this.mailAttachBusy = true;
    this.message = `正在下载 ${att.name}…`;
    try {
      const data = await fetchMailAttachmentContent(this.mailReadingSeq, this.mailKind, att.part, att.encoding);
      const ctx = getContext(this) as common.UIAbilityContext;
      const safe = att.name.replace(/[\\/:*?"<>|]/g, '_');
      const path = `${ctx.filesDir}/${Date.now()}_${safe}`;
      const f = fsKit.openSync(path, fsKit.OpenMode.CREATE | fsKit.OpenMode.READ_WRITE | fsKit.OpenMode.TRUNC);
      fsKit.writeSync(f.fd, data);
      fsKit.closeSync(f);
      this.message = `已保存附件 ${att.name}`;
      try {
        const uri = fileUri.getUriFromPath(path);
        ctx.startAbility({ action: 'ohos.want.action.viewData', uri: uri })
          .catch((err: Error) => {
            this.message = `附件已保存，但打不开：${err.message}`;
          });
      } catch (err) {
        this.message = `附件已保存，但打不开：${err instanceof Error ? err.message : err}`;
      }
    } catch (err) {
      this.message = `下载附件失败：${err instanceof Error ? err.message : err}`;
    } finally {
      this.mailAttachBusy = false;
    }
  }

  mailSize(n: number): string {
    if (n <= 0) {
      return '';
    }
    if (n < 1024) {
      return `${n} B`;
    }
    if (n < 1024 * 1024) {
      return `${Math.round(n / 1024)} KB`;
    }
    return `${(n / 1024 / 1024).toFixed(1)} MB`;
  }

  async previewInbox(): Promise<void> {
    if (this.mailBusy) {
      return;
    }
    this.mailBusy = true;
    this.message = '正在读收件箱…';
    try {
      this.inboxList = await fetchInboxList(6);
      this.inboxDetail = '';
      this.message = this.inboxList.length > 0 ? `收件箱 ${this.inboxList.length} 封` : '收件箱是空的';
    } catch (err) {
      this.message = `读收件箱失败：${err instanceof Error ? err.message : err}`;
    }
    this.mailBusy = false;
  }

  async openMail(seq: number): Promise<void> {
    if (this.mailBusy) {
      return;
    }
    this.mailBusy = true;
    this.message = `正在读第 ${seq} 封…`;
    try {
      this.inboxDetail = await fetchMailBody(seq);
      this.message = '已打开';
    } catch (err) {
      this.message = `读邮件失败：${err instanceof Error ? err.message : err}`;
    }
    this.mailBusy = false;
  }

  async sendCompose(): Promise<void> {
    const to = this.mailTo.trim();
    if (to.length === 0) {
      this.message = '收件人为空';
      return;
    }
    if (this.mailBusy) {
      return;
    }
    this.mailBusy = true;
    this.message = '正在发送…';
    let sent = false;
    try {
      this.message = await sendMail(to, this.mailCc.trim(), this.mailSubject.trim(), this.mailBody);
      sent = this.message.startsWith('已发送');
      this.mailBody = '';
      this.mailSubject = '';
      this.mailTo = '';
      this.mailCc = '';
    } catch (err) {
      this.message = `发送失败：${err instanceof Error ? err.message : err}`;
    }
    this.mailBusy = false;
    if (sent) {
      this.mailCompose = false;
      void this.loadMailbox('SENT');
    }
    AlertDialog.show({
      title: '发送邮件',
      message: this.message,
      confirm: {
        value: '知道了',
        action: () => {
          // 什么都不做
        },
      },
    });
  }

  /** 点列表里的一行：把它填进下面的编辑框 */
  pickAiProfile(index: number): void {
    if (index < 0 || index >= this.aiProfiles.length) {
      return;
    }
    const p = this.aiProfiles[index];
    this.aiEditIndex = index;
    this.aiName = p.name;
    this.aiBase = p.base;
    this.aiModel = p.model;
    this.aiKey = p.key;
  }

  /** 新增：清空编辑框，把编辑索引置为「新」 */
  newAiProfile(): void {
    this.aiEditIndex = -2;
    this.aiName = '';
    this.aiBase = 'https://api.deepseek.com/v1';
    this.aiModel = 'deepseek-chat';
    this.aiKey = '';
    this.message = '填好下面的字段后点「保存这组接口」';
  }

  /** 保存当前编辑框：编辑索引 >= 0 覆盖那一组，否则新增 */
  async saveAi(): Promise<void> {
    const server = this.serverUrl.trim().length > 0
      ? this.serverUrl.trim() : 'https://43.108.99.38.sslip.io';
    const base = this.aiBase.trim().length > 0 ? this.aiBase.trim() : 'https://api.deepseek.com/v1';
    const model = this.aiModel.trim().length > 0 ? this.aiModel.trim() : 'deepseek-chat';
    const name = this.aiName.trim().length > 0 ? this.aiName.trim() : model;
    this.serverUrl = server;
    this.aiBase = base;
    this.aiModel = model;
    this.aiName = name;
    const previousServer = await Db.getSetting('server_url', 'https://43.108.99.38.sslip.io');
    if (previousServer !== server) {
      this.noticeStream.stop();
      await Api.logout();
      this.accountName = '';
      this.notices = [];
      this.noticeEpoch++;
    }
    await Db.setSetting('server_url', server);
    if (previousServer !== server) {
      this.restartNotices();
      await this.reloadSport();
    }

    const list: AiProfile[] = [];
    for (const p of this.aiProfiles) {
      list.push(p);
    }
    const entry = new AiProfile(name, base, model, this.aiKey.trim());
    const isNew = this.aiEditIndex < 0;
    const oldName = (this.aiEditIndex >= 0 && this.aiEditIndex < list.length)
      ? list[this.aiEditIndex].name : '';
    if (this.aiEditIndex >= 0 && this.aiEditIndex < list.length) {
      list[this.aiEditIndex] = entry;
    } else {
      list.push(entry);
    }
    this.aiProfiles = list;
    await Api.saveAiProfiles(list);
    // 新加的一组、或改的正好是当前这组、或本来就没选，就切成它
    if (isNew || this.aiActive.length === 0 || this.aiActive === oldName) {
      await Api.setActiveProfile(name);
      this.aiActive = name;
    }
    this.aiEditIndex = -1;
    this.message = this.aiKey.trim().length > 0
      ? `已保存「${name}」（共 ${this.aiProfiles.length} 组）`
      : `已保存「${name}」，但还没填 API Key`;
    try {
      promptAction.showToast({ message: this.message, duration: 2000 });
    } catch (e) {
      // 忽略
    }
  }

  async deleteAiProfile(index: number): Promise<void> {
    if (index < 0 || index >= this.aiProfiles.length) {
      return;
    }
    const gone = this.aiProfiles[index];
    const list: AiProfile[] = [];
    for (let i = 0; i < this.aiProfiles.length; i += 1) {
      if (i !== index) {
        list.push(this.aiProfiles[i]);
      }
    }
    this.aiProfiles = list;
    await Api.saveAiProfiles(list);
    if (this.aiActive === gone.name) {
      const next = list.length > 0 ? list[0].name : '';
      this.aiActive = next;
      await Api.setActiveProfile(next);
    }
    this.aiEditIndex = -1;
    this.message = `已删除「${gone.name}」`;
  }

  async switchAiProfile(name: string): Promise<void> {
    await Api.setActiveProfile(name);
    this.aiActive = name;
    this.message = `已切换到 ${name}`;
  }

  // ------------------------------------------------------------ 小工具
  async reloadTools(): Promise<void> {
    this.memos = await Db.memoItems(200);
    this.countdowns = await Db.countdownItems(8);
    this.flashTotal = await Db.countFast('SELECT COUNT(*) FROM flashcards');
  }

  async addMemoQuick(): Promise<void> {
    const text = this.memoDraft.trim();
    if (text.length === 0) {
      this.message = '先写点内容';
      return;
    }
    await Db.memoAdd(text);
    this.memoDraft = '';
    this.message = '备忘已记录';
    await this.reloadTools();
  }

  async addCountdownQuick(): Promise<void> {
    const title = this.cdTitle.trim();
    const date = this.cdDate.trim();
    if (title.length === 0 || date.length === 0) {
      this.message = '倒计时要名字和日期（YYYY-MM-DD）';
      return;
    }
    await Db.countdownAdd(title, date);
    this.cdTitle = '';
    this.cdDate = '';
    this.message = '倒计时已加';
    await this.reloadTools();
  }

  deleteMemo(id: number): void {
    AlertDialog.show({
      title: '删除备忘',
      message: '确认删除这条备忘吗？',
      primaryButton: { value: '取消', action: () => { } },
      secondaryButton: {
        value: '删除',
        fontColor: '#c8546a',
        action: () => { void this.doDeleteMemo(id); },
      },
    });
  }

  async doDeleteMemo(id: number): Promise<void> {
    await Db.memoDelete(id);
    await this.reloadTools();
    this.message = '备忘已删除';
  }

  deleteCountdown(id: number): void {
    AlertDialog.show({
      title: '删除倒计时',
      message: '确认删除这个倒计时吗？',
      primaryButton: { value: '取消', action: () => { } },
      secondaryButton: {
        value: '删除',
        fontColor: '#c8546a',
        action: () => { void this.doDeleteCountdown(id); },
      },
    });
  }

  async doDeleteCountdown(id: number): Promise<void> {
    await Db.countdownDelete(id);
    await this.reloadTools();
    this.message = '倒计时已删除';
  }

  async nextFlashcard(): Promise<void> {
    const card = await Db.flashcardRandom();
    if (card.length === 0) {
      this.message = '还没有闪卡，让梅子生成一些';
      return;
    }
    this.flashQ = card[0];
    this.flashA = card[1];
    this.flashReveal = false;
  }

  async restoreFocus(): Promise<void> {
    if (this.focusBusy) return;
    const saved = await Db.getSetting('focus_session', '');
    if (this.focusBusy) return;
    if (saved) {
      try {
        this.focusSession = JSON.parse(saved) as FocusSession;
      } catch (err) { this.focusSession = { end: 0, reminder: -1 }; }
    }
    this.tickFocus();
    this.runFocusClock();
  }

  tickFocus(): void {
    this.pomoLeft = Math.max(0, Math.ceil((this.focusSession.end - Date.now()) / 1000));
    this.pomoOn = this.pomoLeft > 0;
    if (!this.pomoOn) {
      clearInterval(this.pomoTimer);
      if (this.focusSession.end > 0) {
        this.message = '番茄钟结束，休息一下';
        this.focusSession = { end: 0, reminder: -1 };
        this.focusOpen = false;
      }
    }
  }

  runFocusClock(): void {
    clearInterval(this.pomoTimer);
    if (this.pageVisible && this.pomoOn) this.pomoTimer = setInterval(() => { this.tickFocus(); }, 1000);
  }

  async startPomodoro(): Promise<void> {
    if (this.pomoOn || this.focusBusy) return;
    this.focusBusy = true;
    try {
      const end = Date.now() + 25 * 60000;
      this.focusSession = { end: end, reminder: -1 };
      await Db.setSetting('focus_session', JSON.stringify(this.focusSession));
      this.focusOpen = true;
      this.focusHint = '';
      this.tickFocus();
      this.runFocusClock();
      try {
        await notificationManager.requestEnableNotification(getContext(this) as common.UIAbilityContext);
        const reminder: reminderAgentManager.ReminderRequestTimer = {
          reminderType: reminderAgentManager.ReminderType.REMINDER_TYPE_TIMER,
          triggerTimeInSeconds: Math.max(1, Math.ceil((end - Date.now()) / 1000)),
          title: '专注结束', content: '休息一下吧', snoozeTimes: 0, ringDuration: 2
        };
        const id = await reminderAgentManager.publishReminder(reminder);
        this.focusSession = { end: end, reminder: id };
        await Db.setSetting('focus_session', JSON.stringify(this.focusSession));
      } catch (err) { this.focusHint = '系统提醒未开启，返回应用后可查看剩余时间。'; }
    } catch (err) { this.message = '专注计时未能保存，请重试'; }
    finally { this.focusBusy = false; this.runFocusClock(); }
  }

  async stopPomodoro(): Promise<void> {
    if (this.focusBusy) return;
    this.focusBusy = true;
    try {
      if (this.focusSession.reminder >= 0) await reminderAgentManager.cancelReminder(this.focusSession.reminder);
      await Db.setSetting('focus_session', '');
      this.focusSession = { end: 0, reminder: -1 };
      this.focusOpen = false;
      this.tickFocus();
    } catch (err) { this.focusHint = '取消提醒失败，请重试'; }
    finally { this.focusBusy = false; }
  }

  pomoText(): string {
    return `${this.pad2(Math.floor(this.pomoLeft / 60))}:${this.pad2(this.pomoLeft % 60)}`;
  }

  removeEvent(id: number, repeat: string): void {
    AlertDialog.show({
      title: '删除日程',
      message: repeat ? '确认删除整个重复系列吗？' : '确认删除这条日程吗？',
      primaryButton: {
        value: '取消',
        action: () => {
          // 什么都不做
        },
      },
      secondaryButton: {
        value: '删除',
        fontColor: '#c8546a',
        action: () => {
          void this.doRemoveEvent(id);
        },
      },
    });
  }

  async doRemoveEvent(id: number): Promise<void> {
    await Db.deleteEvent(id);
    this.message = '已删除';
    await this.reloadToday();
    await this.reloadMonth();
    await this.reloadDay();
  }

  async saveEdit(id: number): Promise<void> {
    const title = this.editingTitle.trim();
    if (title.length > 0) {
      await Db.renameEvent(id, title);
    }
    this.editingId = 0;
    this.editingTitle = '';
    await this.reloadToday();
  }

  /** 给这一天的日程设/取消系统提醒（reminderAgent，到点弹系统通知） */
  async toggleReminder(item: EventItem): Promise<void> {
    if (item.reminderId > 0) {
      try {
        await reminderAgentManager.cancelReminder(item.reminderId);
      } catch (err) {
        // 提醒可能已经被系统清理；本地标记照样清掉
      }
      await Db.setReminderId(item.id, 0);
      this.message = '已取消提醒';
      await this.reloadToday();
      return;
    }
    const start = item.start.length >= 5 ? item.start : '09:00';
    const y = parseInt(this.today.slice(0, 4), 10);
    const m = parseInt(this.today.slice(5, 7), 10);
    const d = parseInt(this.today.slice(8, 10), 10);
    const hour = parseInt(start.slice(0, 2), 10);
    const minute = parseInt(start.slice(3, 5), 10);
    const context = getContext(this) as common.UIAbilityContext;
    try {
      await notificationManager.requestEnableNotification(context);
    } catch (err) {
      // 用户拒绝通知权限时发布提醒会失败，下面会给出提示
    }
    const request: reminderAgentManager.ReminderRequestCalendar = {
      reminderType: reminderAgentManager.ReminderType.REMINDER_TYPE_CALENDAR,
      dateTime: { year: y, month: m, day: d, hour: hour, minute: minute, second: 0 },
      title: '日程提醒',
      content: item.title,
      expiredContent: item.title,
      snoozeTimes: 0,
      ringDuration: 5,
      wantAgent: { pkgName: 'com.danlume.app.harmony', abilityName: 'EntryAbility' },
    };
    try {
      const reminderId = await reminderAgentManager.publishReminder(request);
      await Db.setReminderId(item.id, reminderId);
      this.message = `已设提醒 ${start}`;
    } catch (err) {
      this.message = `设提醒失败：${err}`;
    }
    await this.reloadToday();
  }

  /** 选一个日期看当天日程（不选就一直看今天） */
  pickDate(): void {
    DatePickerDialog.show({
      start: new Date('2020-01-01'),
      end: new Date('2035-12-31'),
      selected: new Date(this.today),
      onDateAccept: (value: Date) => {
        const y = value.getFullYear();
        const m = `${value.getMonth() + 1}`.padStart(2, '0');
        const d = `${value.getDate()}`.padStart(2, '0');
        this.today = `${y}-${m}-${d}`;
        this.reloadToday();
      },
    });
  }

  async addQuickEvent(): Promise<void> {
    const title = this.todayDraft.trim();
    if (title.length === 0) {
      this.message = '先写个标题';
      return;
    }
    await Db.addEvent({ title: title, date: this.today });
    this.todayDraft = '';
    this.message = '已加进今天';
    await this.reloadToday();
  }

  confirmReopenSeries(id: number, date: string): void {
    AlertDialog.show({
      title: '取消整组完成？', message: '此重复系列已整组完成。继续后，整组会恢复为未完成。',
      primaryButton: { value: '保留', action: () => {} },
      secondaryButton: { value: '恢复整组', action: () => { void this.toggleDone(id, true, date); } }
    });
  }

  async toggleDone(id: number, done: boolean, date: string = this.today): Promise<void> {
    await Db.setDone(id, !done, date);
    await this.reloadToday();
    await this.reloadDay();
    await this.reloadMonth();
  }

  /** 当前对话转成「用户/助手」成对的 turns（只发纯问题会让模型从头答最早那题） */
  chatTurns(): ChatTurn[] {
    const turns: ChatTurn[] = [];
    for (const line of this.chat) {
      turns.push(new ChatTurn(line.role, line.text));
    }
    return turns;
  }

  async askMeizi(): Promise<void> {
    const uri = this.photoUri;
    const text = this.chatDraft.trim() || (uri ? '请描述这张图片。' : '');
    if (text.length === 0 || this.asking) {
      return;
    }
    this.asking = true;
    this.generation = new ChatCancellation();
    this.message = '';
    const turns = this.chatTurns();
    try {
      const photo = uri ? await imageForChat(uri) : '';
      if (this.generation.stopped) return;
      const storedText = photo ? '【附图】' + text : text;
      this.chat.push({ role: 'user', text: storedText });
      this.chatDraft = '';
      this.photoUri = '';
      if (this.chatSessionId === 0) {
        this.chatSessionId = await Db.chatSessionCreate(
          text.length > 20 ? `${text.substring(0, 20)}…` : text);
      }
      this.lastImage = photo;
      this.lastImageSession = this.chatSessionId;
      await Db.chatMessageAdd(this.chatSessionId, 'user', storedText);
      await this.generateReply(text, turns, photo);
    } catch (err) {
      this.message = uri ? '无法读取图片或保存会话，请重新选择后再发。' : '保存会话失败';
    } finally {
      this.asking = false;
    }
  }

  async generateReply(text: string, turns: ChatTurn[], photo: string = ''): Promise<void> {
    const session = this.chatSessionId;
    const signal = this.generation;
    if (this.approvalSession !== session) {
      this.allowedTools.clear();
      this.approvalSession = session;
    }
    signal.approve = async (name: string, detail: string): Promise<boolean> => {
      if (signal.stopped || session !== this.chatSessionId) return false;
      if (this.allowedTools.has(name)) return true;
      const label = TOOL_LABELS[PHONE_TOOL_NAMES.indexOf(name)] || name;
      try {
        const result = await promptAction.showDialog({
          title: `允许梅子${label}？`, message: detail,
          buttons: [{ text: '拒绝', color: '#595966' }, { text: '允许一次', color: '#96445D' },
            { text: '本会话允许', color: '#96445D' }]
        });
        if (signal.stopped || session !== this.chatSessionId) return false;
        if (result.index === 2) this.allowedTools.add(name);
        return result.index === 1 || result.index === 2;
      } catch (err) { return false; }
    };
    let received = '';
    let thought = '';
    this.chat.push({ role: 'assistant', text: '', reasoning: '' });
    const answerIndex = this.chat.length - 1;
    this.lastStreamAt = 0;
    try {
      const answer = await Api.chatStreaming(text, turns, (partial: string, reasoning: string) => {
        if (signal.stopped) return;
        received = partial;
        thought = reasoning;
        if (this.chatSessionId === session) this.updateAssistant(answerIndex, partial, reasoning, false);
      }, signal, photo);
      if (this.chatSessionId === session) this.updateAssistant(answerIndex, answer, thought, true);
      if (session > 0) await Db.chatMessageAdd(session, 'assistant', answer);
    } catch (err) {
      const finalText = signal.stopped ? (received || '已停止生成') :
        (photo ? `图片请求失败，请确认当前模型支持图片。\n${err}` : `出错了：${err}`);
      if (this.chatSessionId === session) this.updateAssistant(answerIndex, finalText, thought, true);
      if (signal.stopped && session > 0) await Db.chatMessageAdd(session, 'assistant', finalText);
    }
  }

  /** 流式更新时重建数组（ArkUI 只有换引用才会刷新），80ms 节流一次 */
  updateAssistant(index: number, text: string, reasoning: string, force: boolean): void {
    const now = Date.now();
    if (!force && now - this.lastStreamAt < 80) {
      return;
    }
    this.lastStreamAt = now;
    const lines: ChatLine[] = [];
    for (let i = 0; i < this.chat.length; i += 1) {
      if (i === index) {
        lines.push({ role: 'assistant', text: text, reasoning: reasoning });
      } else {
        lines.push(this.chat[i]);
      }
    }
    this.chat = lines;
  }

  async doLogin(): Promise<void> {
    const user = this.loginUser.trim();
    const pwd = this.loginPwd;
    if (user.length === 0 || pwd.length === 0) {
      this.message = '用户名和密码都要填';
      return;
    }
    try {
      const result = await Api.login(user, pwd);
      this.accountName = result.username;
      this.restartNotices();
      await this.reloadSport();
      this.message = `已登录 ${result.username}`;
      this.loginPwd = '';
    } catch (err) {
      this.message = `登录失败：${err}`;
    }
  }

  async doLogout(): Promise<void> {
    this.generation.stop();
    this.allowedTools.clear();
    await Api.logout();
    this.accountName = '';
    this.restartNotices();
    await this.reloadSport();
    this.loginUser = '';
    this.message = '已退出登录';
  }

  /** 多端同步：把本地改动推上去，同时拉回别的设备的改动 */
  async doSync(): Promise<void> {
    if (this.syncing) {
      return;
    }
    this.syncing = true;
    this.message = '正在同步…';
    try {
      this.message = await syncEvents();
    } catch (err) {
      this.message = `同步失败：${err}`;
    }
    this.syncing = false;
    await this.reloadToday();
    await this.reloadMonth();
    await this.reloadDay();
  }

  /** G13：把同步下来的作业 / 教务通知读进本页状态 */
  async loadCampus(): Promise<void> {
    this.campusHomeworks = await Db.homeworkList();
    this.campusNotices = await Db.campusNoticeList();
  }

  /** G13：教务与课程页的「同步」——拉一次账号服务器（作业/通知一起下来），再刷本页 */
  async syncCampus(): Promise<void> {
    if (this.syncing) {
      return;
    }
    this.syncing = true;
    this.message = '正在同步…';
    try {
      this.message = await syncEvents();
    } catch (err) {
      this.message = `同步失败：${err}`;
    }
    this.syncing = false;
    await this.loadCampus();
  }

  async pullAnnouncements(manual: boolean = true): Promise<void> {
    const epoch = ++this.noticeEpoch;
    let items: Object[];
    try {
      items = await Api.announcements(0);
    } catch (err) {
      if (manual && epoch === this.noticeEpoch) this.message = '公告刷新失败，请稍后重试';
      return;
    }
    if (epoch !== this.noticeEpoch) return;
    const rows: NoticeItem[] = [];
    for (const item of items) {
      const obj = item as Record<string, Object>;
      const idText = `${obj['id'] ?? ''}`;
      const id = parseInt(idText, 10);
      rows.push({
        id: isNaN(id) ? 0 : id,
        title: `${obj['title'] ?? ''}`,
        body: `${obj['body'] ?? ''}`,
        created_at: `${obj['created_at'] ?? ''}`,
      });
    }
    this.notices = rows;
    if (manual) this.message = rows.length > 0 ? `拉到 ${rows.length} 条公告` : '没有新公告';
  }

  async searchPapers(): Promise<void> {
    const query = this.paperQuery.trim();
    if (query.length === 0) {
      this.message = '先输入检索词（英文效果更好）';
      return;
    }
    this.paperBusy = true;
    this.message = '正在检索 arXiv…';
    try {
      this.papers = await Api.arxivSearch(query, 10, 0);
      this.paperOffset = this.papers.length;
      this.paperHasMore = this.papers.length >= 10;
      this.paperSel = -1;
      this.message = this.papers.length > 0
        ? `找到 ${this.papers.length} 篇`
        : '没找到结果（换英文关键词试试）';
    } catch (err) {
      this.message = `检索失败：${err}`;
    } finally {
      this.paperBusy = false;
    }
  }

  /** 滚到底部加载下一页 */
  async loadMorePapers(): Promise<void> {
    if (this.paperBusy || !this.paperHasMore) {
      return;
    }
    const query = this.paperQuery.trim();
    if (query.length === 0) {
      return;
    }
    this.paperBusy = true;
    try {
      const more = await Api.arxivSearch(query, 10, this.paperOffset);
      if (more.length === 0) {
        this.paperHasMore = false;
      } else {
        const merged: PaperHit[] = [];
        for (const item of this.papers) {
          merged.push(item);
        }
        for (const item of more) {
          merged.push(item);
        }
        this.papers = merged;
        this.paperOffset += more.length;
        this.paperHasMore = more.length >= 10;
      }
      this.message = `已加载 ${this.papers.length} 篇`;
    } catch (err) {
      this.message = `加载更多失败：${err}`;
    } finally {
      this.paperBusy = false;
    }
  }

  selectedPaper(): PaperHit | null {
    if (this.paperSel < 0 || this.paperSel >= this.papers.length) {
      return null;
    }
    return this.papers[this.paperSel];
  }

  async paperSummaryAction(): Promise<void> {
    const paper = this.selectedPaper();
    if (paper === null) {
      return;
    }
    this.message = '正在生成概要…';
    try {
      const text = await Api.paperSummary(paper.title, paper.summary);
      AlertDialog.show({
        title: '概要',
        message: text,
        confirm: { value: '知道了', action: () => { } },
      });
      this.message = '概要已生成';
    } catch (err) {
      this.message = `概要失败：${err instanceof Error ? err.message : err}`;
    }
  }

  async searchAcrossSources(): Promise<void> {
    const query = this.paperQuery.trim();
    if (!query || this.paperBusy) return;
    this.paperBusy = true;
    try {
      const text = await Api.literatureSearch(query, 10);
      this.showPaperResult('综合检索', text || '未取得结果，请检查网络或更换关键词。');
    } catch (err) {
      this.message = '综合检索失败，请稍后重试';
    } finally {
      this.paperBusy = false;
    }
  }

  showCitation(style: string): void {
    const paper = this.selectedPaper();
    if (!paper) return;
    const text = Api.citation(paper.title, paper.authors, paper.year, '', '', style);
    AlertDialog.show({ title: style === 'apa' ? 'APA 引用' : 'GB/T 7714 引用', message: text,
      primaryButton: { value: '关闭', action: () => {} },
      secondaryButton: { value: '复制', action: () => { this.copyText(text); } } });
  }

  async exportReference(): Promise<void> {
    const paper = this.selectedPaper();
    if (!paper) return;
    try {
      const opts = new picker.DocumentSaveOptions();
      opts.newFileNames = ['reference.enw'];
      const uris = await new picker.DocumentViewPicker(getContext(this) as common.UIAbilityContext).save(opts);
      if (!uris.length) return;
      const file = await fsKit.open(uris[0], fsKit.OpenMode.WRITE_ONLY | fsKit.OpenMode.TRUNC);
      try {
        await fsKit.write(file.fd, Api.endnoteText(paper.title, paper.authors, paper.year, '', '', paper.url));
      } finally {
        await fsKit.close(file);
      }
      this.message = '已导出 EndNote 引文';
    } catch (err) {
      this.message = '引文导出失败，请重新选择保存位置';
    }
  }

  async paperFlowAction(): Promise<void> {
    const paper = this.selectedPaper();
    if (paper === null) {
      return;
    }
    this.message = '正在整理流程图…';
    try {
      const text = await Api.paperFlowchart(paper.title, paper.summary);
      AlertDialog.show({
        title: '方法流程',
        message: text,
        confirm: { value: '知道了', action: () => { } },
      });
      this.message = '流程图已生成';
    } catch (err) {
      this.message = `流程图失败：${err instanceof Error ? err.message : err}`;
    }
  }

  async paperDownloadAction(): Promise<void> {
    const paper = this.selectedPaper();
    if (paper === null) {
      return;
    }
    this.message = '正在下载 PDF…';
    const name = `paper_${Date.now()}.pdf`;
    const path = await Api.downloadPaperUrl(paper.url, name);
    this.message = path.length > 0 ? `已下载到 ${path}` : '下载失败（链接可能不是 PDF）';
  }

  async paperAddAction(): Promise<void> {
    const paper = this.selectedPaper();
    if (paper === null) {
      return;
    }
    const id = await Db.paperAdd(paper.title, paper.authors, paper.year, paper.url, paper.summary);
    this.message = `已加入文献库（id=${id}）`;
    await this.reloadLibrary();
  }

  async reloadLibrary(): Promise<void> {
    this.library = await Db.paperList();
    if (!this.libraryProjects().includes(this.libraryProject)) this.libraryProject = '';
    await this.filterLibrary();
  }

  libraryProjects(): string[] {
    const names: string[] = [''];
    for (const item of this.library) {
      if (item.project && !names.includes(item.project)) names.push(item.project);
    }
    return names;
  }

  async filterLibrary(): Promise<void> {
    const epoch = ++this.libraryFilterEpoch;
    const rows = await Db.paperList(this.libraryQuery, this.libraryProject);
    if (epoch === this.libraryFilterEpoch) this.filteredLibrary = rows;
  }

  openPaperEdit(item: PaperRow): void {
    this.paperEditId = item.id;
    this.paperNote = item.note;
    this.paperProject = item.project;
    this.paperStars = item.stars;
    this.paperColor = item.color;
  }

  async savePaperEdit(): Promise<void> {
    if (this.paperEditId === 0) {
      return;
    }
    await Db.paperUpdate(this.paperEditId, this.paperNote, this.paperStars, this.paperColor, this.paperProject.trim());
    this.paperEditId = 0;
    this.message = '文献已保存';
    await this.reloadLibrary();
  }

  askAiAboutPaper(item: PaperRow): void {
    this.chatDraft = `请帮我读一下这篇论文，并回答我的问题：\n标题：${item.title}\n作者：${item.authors}\n链接：${item.url}\n摘要：${item.summary}\n\n（我的问题：）`;
    this.chat = [];
    this.chatSessionId = 0;
    this.tabsController.changeIndex(3);
    this.message = '已放到梅子输入框';
  }

  // ------------------------------------------------------------ 论文工具
  currentPaperText(): string {
    if (this.paperToolMode === 'text') {
      return this.paperText.trim();
    }
    const paper = this.selectedPaper();
    return paper !== null ? `${paper.title}\n\n${paper.summary}` : '';
  }

  currentPaperTitle(): string {
    if (this.paperToolMode === 'text') {
      return this.paperTitle.trim();
    }
    const paper = this.selectedPaper();
    return paper !== null ? paper.title : '';
  }

  showPaperResult(title: string, text: string): void {
    AlertDialog.show({
      title: title,
      message: text,
      confirm: { value: '知道了', action: () => { } },
    });
  }

  /** 查重：整句重复 + 连续 12 字重合的老办法，给一个本地近似值 */
  async runCheck(): Promise<void> {
    const text = this.currentPaperText();
    if (text.length < 40) {
      this.message = '原文太短（至少 40 字），粘贴论文正文再试';
      return;
    }
    if (this.paperToolBusy) {
      return;
    }
    this.paperToolBusy = true;
    this.message = '正在查重…';
    this.showPaperResult('查重结果', duplicateReport(text));
    this.message = '查重完成（本地近似，不联网）';
    this.paperToolBusy = false;
  }

  /** AI 率：本地启发式（句长、连接词、排比），说明它只是参考 */
  async runAiRate(): Promise<void> {
    const text = this.currentPaperText();
    if (text.length < 40) {
      this.message = '原文太短（至少 40 字）';
      return;
    }
    if (this.paperToolBusy) {
      return;
    }
    this.paperToolBusy = true;
    this.message = '正在估算 AI 率…';
    this.showPaperResult('AI 率估算', aiRateReport(text));
    this.message = 'AI 率估算完成（本地启发式，仅供参考）';
    this.paperToolBusy = false;
  }

  /** 美化：调用模型重排格式（标题层级、参考文献、统一标点），不改内容 */
  async runBeautify(): Promise<void> {
    const text = this.currentPaperText();
    if (text.length < 40) {
      this.message = '原文太短（至少 40 字）';
      return;
    }
    if (this.paperToolBusy) {
      return;
    }
    this.paperToolBusy = true;
    this.message = '正在排版…';
    try {
      const result = await Api.beautifyPaper(this.currentPaperTitle(), text);
      this.paperEditId = 0;
      this.paperToolResult = result;
      this.message = '排版已生成（见下方），可长按复制';
    } catch (e) {
      this.message = `排版失败：${e instanceof Error ? e.message : e}`;
    }
    this.paperToolBusy = false;
  }

  paperColors(): string[] {
    return ['', '#c8546a', '#3f9e6a', '#3b82f6', '#f59e0b'];
  }

  async setPaperStars(item: PaperRow, stars: number): Promise<void> {
    await Db.paperUpdate(item.id, item.note, stars, item.color);
    await this.reloadLibrary();
  }

  async downloadLibraryPaper(item: PaperRow): Promise<void> {
    if (item.filePath.length > 0) {
      this.openPdf(item.filePath);
      return;
    }
    this.message = '正在下载 PDF…';
    const path = await Api.downloadPaperUrl(item.url, `paper_${item.id}.pdf`);
    if (path.length > 0) {
      await Db.paperSetFile(item.id, path);
      this.message = `已下载到 ${path}`;
      await this.reloadLibrary();
    } else {
      this.message = '下载失败（链接可能不是 PDF）';
    }
  }

  /** 用系统 PDF 查看器打开沙箱里的文件 */
  openPdf(path: string): void {
    try {
      const context = getContext(this) as common.UIAbilityContext;
      const uri = fileUri.getUriFromPath(path);
      context.startAbility({
        action: 'ohos.want.action.viewData',
        uri: uri,
        type: 'application/pdf',
      }).catch((err: Error) => {
        this.message = `打不开 PDF：${err.message}`;
      });
    } catch (err) {
      this.message = `打不开 PDF：${err}`;
    }
  }

  deletePaper(id: number): void {
    AlertDialog.show({
      title: '删除文献',
      message: '确认从文献库删除这篇吗？',
      primaryButton: { value: '取消', action: () => { } },
      secondaryButton: {
        value: '删除',
        fontColor: '#c8546a',
        action: () => { void this.doDeletePaper(id); },
      },
    });
  }

  async doDeletePaper(id: number): Promise<void> {
    await Db.paperDelete(id);
    await this.reloadLibrary();
    this.message = '已删除';
  }

  /** 用系统浏览器打开 PDF / 原文（不需要额外权限） */
  openLink(url: string): void {
    if (url.length === 0) {
      return;
    }
    const context = getContext(this) as common.UIAbilityContext;
    context.startAbility({
      action: 'ohos.want.action.viewData',
      uri: url,
    }).catch((err: Error) => {
      this.message = `打不开链接：${err.message}`;
    });
  }

  clearChat(): void {
    this.generation.stop();
    this.photoUri = '';
    this.lastImage = '';
    this.stopReading();
    this.chat = [];
    this.chatSessionId = 0;
    this.drawer = 'none';
    this.message = '新对话';
  }

  // ------------------------------------------------------------ 历史会话
  async openHistory(): Promise<void> {
    this.sessions = await Db.chatSessionList(50);
    this.drawer = 'history';
  }

  closeDrawer(): void {
    this.drawer = 'none';
    this.renamingId = 0;
  }

  async loadSession(id: number): Promise<void> {
    this.generation.stop();
    this.photoUri = '';
    this.lastImage = '';
    this.stopReading();
    const rows = await Db.chatMessages(id);
    const lines: ChatLine[] = [];
    for (const row of rows) {
      const line: ChatLine = {
        role: row.role === 'user' ? 'user' : 'assistant',
        text: row.text,
      };
      lines.push(line);
    }
    this.chat = lines;
    this.chatSessionId = id;
    this.drawer = 'none';
  }

  startRename(session: ChatSessionRow): void {
    this.renamingId = session.id;
    this.renameText = session.title;
  }

  async saveRename(): Promise<void> {
    if (this.renamingId === 0) {
      return;
    }
    const title = this.renameText.trim();
    if (title.length === 0) {
      return;
    }
    await Db.chatSessionRename(this.renamingId, title);
    this.renamingId = 0;
    this.sessions = await Db.chatSessionList(50);
  }

  deleteSession(id: number): void {
    AlertDialog.show({
      title: '删除会话',
      message: '确认删除这个历史会话吗？',
      primaryButton: {
        value: '取消',
        action: () => {
          // 什么都不做
        },
      },
      secondaryButton: {
        value: '删除',
        fontColor: '#c8546a',
        action: () => {
          void this.doDeleteSession(id);
        },
      },
    });
  }

  async doDeleteSession(id: number): Promise<void> {
    await Db.chatSessionDelete(id);
    if (this.chatSessionId === id) {
      this.chat = [];
      this.chatSessionId = 0;
    }
    this.renamingId = 0;
    this.sessions = await Db.chatSessionList(50);
    this.message = '会话已删除';
  }

  // ------------------------------------------------------------ 记忆
  async openMemory(): Promise<void> {
    this.memories = await Db.memoryList();
    this.drawer = 'memory';
  }

  folderLabel(folder: string): string {
    return folder.length > 0 ? folder : '未归档';
  }

  /** 记忆按文件夹分层：把 "学业/高数" 拆成两级标题，公共前缀只出现一次 */
  memoryLines(): MemLine[] {
    const out: MemLine[] = [];
    let shown: string[] = [];
    for (const item of this.memories) {
      const folder = this.folderLabel(item.folder);
      const segs: string[] = folder.split('/');
      let common = 0;
      while (common < shown.length && common < segs.length && shown[common] === segs[common]) {
        common += 1;
      }
      shown = shown.slice(0, common);
      for (let i = common; i < segs.length; i += 1) {
        shown.push(segs[i]);
        out.push({ kind: 0, title: segs[i], id: i, folder: segs.slice(0, i + 1).join('/') });
      }
      out.push({ kind: 1, title: item.title, id: item.id, folder: item.folder });
    }
    return out;
  }

  findMemory(id: number): MemoryRow | null {
    for (const item of this.memories) {
      if (item.id === id) {
        return item;
      }
    }
    return null;
  }

  openMemoryEdit(item: MemoryRow): void {
    this.memId = item.id;
    this.memTitle = item.title;
    this.memContent = item.content;
    this.memFolder = item.folder;
    this.drawer = 'memedit';
  }

  async saveMemory(): Promise<void> {
    if (this.memId === 0) {
      return;
    }
    await Db.memoryUpdate(this.memId, this.memTitle.trim(), this.memContent, this.memFolder.trim());
    this.memories = await Db.memoryList();
    this.drawer = 'memory';
    this.message = '记忆已保存';
  }

  deleteMemory(id: number): void {
    AlertDialog.show({
      title: '删除记忆',
      message: '确认删除这条记忆吗？',
      primaryButton: {
        value: '取消',
        action: () => {
          // 什么都不做
        },
      },
      secondaryButton: {
        value: '删除',
        fontColor: '#c8546a',
        action: () => {
          void this.doDeleteMemory(id);
        },
      },
    });
  }

  async doDeleteMemory(id: number): Promise<void> {
    await Db.memoryDelete(id);
    this.memories = await Db.memoryList();
    this.drawer = 'memory';
    this.message = '记忆已删除';
  }

  /** 附件菜单：上传文件 / 选择图片 / 拍照 */
  @Builder
  attachMenu() {
    Column({ space: 2 }) {
      Row() {
        Text('上传文件（读文本）').fontSize(13).fontColor($r('app.color.content'))
      }
      .width(160)
      .padding({ left: 12, right: 12, top: 10, bottom: 10 })
      .borderRadius(8)
      .onClick(() => { void this.pickAttachment(); })
      Row() {
        Text('选择图片').fontSize(13).fontColor($r('app.color.content'))
      }
      .width(160)
      .padding({ left: 12, right: 12, top: 10, bottom: 10 })
      .borderRadius(8)
      .onClick(() => { void this.attachPhoto(); })
      Row() {
        Text('拍照').fontSize(13).fontColor($r('app.color.content'))
      }
      .width(160)
      .padding({ left: 12, right: 12, top: 10, bottom: 10 })
      .borderRadius(8)
      .onClick(() => { void this.takePhoto(); })
    }
    .width(160)
    .padding(6)
    .borderRadius(12)
    .backgroundColor($r('app.color.surface'))
    .shadow({ radius: 16, color: '#1F2A2A40', offsetY: 6 })
  }

  /** 选一张图片（相册） */
  async attachPhoto(): Promise<void> {
    try {
      const opts = new photoAccessHelper.PhotoSelectOptions();
      opts.MIMEType = photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE;
      opts.maxSelectNumber = 1;
      const photoPicker = new photoAccessHelper.PhotoViewPicker();
      const res = await photoPicker.select(opts);
      if (res.photoUris.length === 0) {
        return;
      }
      await this.saveImage(res.photoUris[0]);
    } catch (err) {
      this.message = `选择图片失败：${err}`;
    }
  }

  /** 调系统相机拍一张 */
  async takePhoto(): Promise<void> {
    try {
      const context = getContext(this) as common.UIAbilityContext;
      const res = await cameraPicker.pick(context, [cameraPicker.PickerMediaType.PHOTO], {
        cameraPosition: camera.CameraPosition.CAMERA_POSITION_BACK,
      });
      if (res.resultUri === undefined || res.resultUri.length === 0) {
        return;
      }
      await this.saveImage(res.resultUri);
    } catch (err) {
      this.message = `拍照失败：${err}`;
    }
  }

  /** 系统选择器的 URI 只在本次草稿中使用，按下发送后再解码。 */
  async saveImage(uri: string): Promise<void> {
    this.photoUri = uri;
  }

  stopReading(): void {
    this.readingText = '';
    this.reader.stop();
  }

  toggleReading(text: string): void {
    if (this.readingText === text) { this.stopReading(); return; }
    this.readingText = text;
    void this.reader.read(text, (error: string) => {
      this.readingText = '';
      if (error) this.message = error;
    });
  }

  copyText(text: string): void {
    const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
    pasteboard.getSystemPasteboard().setData(data).then(() => {
      this.message = '已复制';
      try {
        promptAction.showToast({ message: '已复制', duration: 1200 });
      } catch (e) {
        // 弹 toast 失败不影响复制本身
      }
    }).catch((err: Error) => {
      this.message = `复制失败：${err.message}`;
      try {
        promptAction.showToast({ message: `复制失败：${err.message}`, duration: 2000 });
      } catch (e) {
        // 同上
      }
    });
  }

  /** 重新生成上一条回答（保留问题，去掉末尾那条助手回复） */
  async regenerate(): Promise<void> {
    if (this.asking) {
      return;
    }
    let lastUser = '';
    for (let i = this.chat.length - 1; i >= 0; i -= 1) {
      if (this.chat[i].role === 'user') {
        lastUser = this.chat[i].text;
        break;
      }
    }
    if (lastUser.length === 0) {
      return;
    }
    const hasPhoto = lastUser.startsWith('【附图】');
    if (hasPhoto && (!this.lastImage || this.lastImageSession !== this.chatSessionId)) {
      this.message = '重新生成这条回答需要重新选择原图';
      return;
    }
    if (this.chat.length > 0 && this.chat[this.chat.length - 1].role === 'assistant') {
      this.chat.pop();
    }
    try {
      promptAction.showToast({ message: '正在重新生成…', duration: 1200 });
    } catch (e) {
      // 忽略
    }
    const turns = this.chatTurns();
    turns.pop();
    this.asking = true;
    this.generation = new ChatCancellation();
    try {
      await this.generateReply(hasPhoto ? lastUser.slice(4) : lastUser, turns, hasPhoto ? this.lastImage : '');
    } finally {
      this.asking = false;
    }
  }

  /** 附件：选一个本地文本文件，读进输入框（也留一份在应用目录，方便 fs_read） */
  async pickAttachment(): Promise<void> {
    try {
      const context = getContext(this) as common.UIAbilityContext;
      const options = new picker.DocumentSelectOptions();
      options.maxSelectNumber = 1;
      const documentPicker = new picker.DocumentViewPicker(context);
      const uris = await documentPicker.select(options);
      if (uris.length === 0) {
        return;
      }
      const uri = uris[0];
      const parts = uri.split('/');
      const name = parts.length > 0 ? parts[parts.length - 1] : 'attachment.txt';
      const src = fsKit.openSync(uri, fsKit.OpenMode.READ_ONLY);
      const dest = `${context.filesDir}/${name}`;
      fsKit.copyFileSync(src.fd, dest);
      fsKit.closeSync(src);
      const text = fsKit.readTextSync(dest);
      const clipped = text.length > 8000 ? `${text.substring(0, 8000)}…（已截断）` : text;
      this.chatDraft = `【附件 ${name}】\n${clipped}\n\n`;
      this.message = `已读取附件 ${name}`;
    } catch (err) {
      this.message = `读附件失败：${err}`;
    }
  }

  /** 语音输入：华为 Core Speech Kit（离线中文），结果直接填进输入框 */
  async toggleVoice(): Promise<void> {
    if (this.listening) {
      if (this.asrEngine !== null) {
        this.asrEngine.cancel('danlume-asr');
      }
      this.listening = false;
      this.message = '已停止语音输入';
      return;
    }
    try {
      const context = getContext(this) as common.UIAbilityContext;
      const atManager = abilityAccessCtrl.createAtManager();
      const wanted: Permissions[] = ['ohos.permission.MICROPHONE'];
      const result = await atManager.requestPermissionsFromUser(context, wanted);
      if (result.authResults.length === 0 || result.authResults[0] !== 0) {
        this.message = '没有麦克风权限，没法语音输入';
        return;
      }
      if (this.asrEngine === null) {
        const extra: Record<string, Object> = {
          'locate': 'CN',
          'recognizerMode': 'short',
        };
        const params: speechRecognizer.CreateEngineParams = {
          language: 'zh-CN',
          online: 1,
          extraParams: extra,
        };
        this.asrEngine = await speechRecognizer.createEngine(params);
        this.asrEngine.setListener({
          onStart: (sessionId: string, eventMessage: string) => {
            this.listening = true;
            this.message = '正在听…再点麦克风结束';
          },
          onEvent: (sessionId: string, eventCode: number, eventMessage: string) => {
          },
          onResult: (sessionId: string, recognition: speechRecognizer.SpeechRecognitionResult) => {
            if (recognition.result.trim().length > 0) {
              this.chatDraft = recognition.result;
            }
          },
          onComplete: (sessionId: string, eventMessage: string) => {
            this.listening = false;
          },
          onError: (sessionId: string, errorCode: number, errorMessage: string) => {
            this.listening = false;
            this.message = `语音识别失败（${errorCode}）`;
          },
        });
      }
      const audio: speechRecognizer.AudioInfo = {
        audioType: 'pcm',
        sampleRate: 16000,
        soundChannel: 1,
        sampleBit: 16,
      };
      const startExtra: Record<string, Object> = {
        'recognitionMode': 0,
        'vadBegin': 2000,
        'vadEnd': 3000,
        'maxAudioDuration': 30000,
      };
      const startParams: speechRecognizer.StartParams = {
        sessionId: 'danlume-asr',
        audioInfo: audio,
        extraParams: startExtra,
      };
      this.asrEngine.startListening(startParams);
      this.listening = true;
      this.message = '正在听…再点麦克风结束';
    } catch (err) {
      this.listening = false;
      this.message = `语音输入不可用：${err}`;
    }
  }

  // ------------------------------------------------------------ 界面
  @Builder
  todayTab() {
    Column({ space: 12 }) {
      Row({ space: 8 }) {
        Text('✉')
          .fontSize(20)
          .fontColor($r('app.color.content'))
          .width(34)
          .height(34)
          .textAlign(TextAlign.Center)
          .onClick(() => { void this.openMailbox(); })
        Text(this.today).fontSize(13).fontColor($r('app.color.secondary')).layoutWeight(1)
        Button('今天')
          .height(28)
          .fontSize(12)
          .backgroundColor('#eeeeee')
          .fontColor($r('app.color.content'))
          .onClick(() => {
            this.today = Db.today();
            this.reloadToday();
          })
        Button('选日期')
          .height(28)
          .fontSize(12)
          .backgroundColor('#eeeeee')
          .fontColor($r('app.color.content'))
          .onClick(() => { this.pickDate(); })
      }
      .width('100%')
      Row({ space: 8 }) {
        TextInput({ text: this.todayDraft, placeholder: '今天要做的事…' })
          .layoutWeight(1)
          .height(40)
          .borderRadius(10)
          .onChange((value: string) => { this.todayDraft = value; })
        Button('加进日程')
          .height(40)
          .backgroundColor('#c8546a')
          .onClick(() => { void this.addQuickEvent(); })
      }
      .width('100%')

      Row({ space: 8 }) {
        Column({ space: 2 }) {
          Text(this.sportCount >= 0 ? `体育刷锻 · ${this.sportCount} 次` : '体育刷锻')
            .fontSize(15).fontWeight(500)
          Text([this.sportStatus, this.sportDate.length ? '更新于 ' + this.sportDate : '课外活动考勤'].filter((s: string): boolean => s.length > 0).join(' · '))
            .fontSize(12).fontColor($r('app.color.secondary'))
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        Button('查询').height(32).fontSize(14).onClick(() => { this.sportOpen = true; })
      }.width('100%').onClick(() => { this.sportOpen = true; })

      Row({ space: 10 }) {
        Text('番茄钟').fontSize(13).fontColor($r('app.color.secondary'))
        Text(this.pomoOn ? this.pomoText() : '25:00')
          .fontSize(16)
          .fontWeight(600)
          .fontColor(this.pomoOn ? '#c8546a' : '#9a9aa2')
          .layoutWeight(1)
          .textAlign(TextAlign.End)
        Button(this.pomoOn ? '进入专注' : '开始')
          .height(34)
          .fontSize(12)
          .backgroundColor(this.pomoOn ? '#FBE9EC' : '#eeeeee')
          .fontColor(this.pomoOn ? '#c8546a' : '#2b2f36')
          .onClick(() => {
            if (this.pomoOn) {
              this.focusOpen = true;
            } else {
              void this.startPomodoro();
            }
          })
      }
      .width('100%')

      if (this.message.length > 0) {
        Text(this.message).fontSize(12).fontColor('#c8546a').width('100%')
      }

      List({ space: 8 }) {
        ForEach(this.events, (item: EventItem) => {
          ListItem() {
            Row({ space: 10 }) {
              Row().width(4).height(30).borderRadius(2).backgroundColor(item.color || '#c8546a')
              Text(item.done ? '✓' : '○')
                .fontSize(16)
                .fontColor(item.done ? '#3f9e6a' : '#8a8f98')
                .onClick(() => {
                  if (item.seriesComplete) this.confirmReopenSeries(item.id, this.today);
                  else void this.toggleDone(item.id, item.done);
                })
              Column({ space: 2 }) {
                if (this.editingId === item.id) {
                  TextInput({ text: this.editingTitle })
                    .height(32)
                    .width('100%')
                    .borderRadius(8)
                    .onChange((value: string) => { this.editingTitle = value; })
                } else {
                  Text(item.title).fontSize(15).decoration({ type: item.done ? TextDecorationType.LineThrough : TextDecorationType.None })
                }
                if (item.start.length > 0) {
                  Text(item.start).fontSize(12).fontColor($r('app.color.secondary'))
                }
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)
              if (this.editingId === item.id) {
                Text('保存')
                  .fontSize(12)
                  .fontColor('#3f9e6a')
                  .padding({ left: 6, right: 2 })
                  .onClick(() => { void this.saveEdit(item.id); })
                Text('取消')
                  .fontSize(12)
                  .fontColor($r('app.color.secondary'))
                  .padding({ left: 6, right: 2 })
                  .onClick(() => {
                    this.editingId = 0;
                    this.editingTitle = '';
                  })
              } else {
                Text(item.reminderId > 0 ? '取消提醒' : '提醒')
                  .fontSize(12)
                  .fontColor(item.reminderId > 0 ? '#c8546a' : '#3f9e6a')
                  .padding({ left: 6, right: 2 })
                  .onClick(() => { void this.toggleReminder(item); })
                Text('编辑')
                  .fontSize(12)
                  .fontColor($r('app.color.secondary'))
                  .padding({ left: 6, right: 2 })
                  .onClick(() => {
                    this.editingId = item.id;
                    this.editingTitle = item.title;
                  })
                Text('删除')
                  .fontSize(12)
                  .fontColor('#c8546a')
                  .padding({ left: 6, right: 2 })
                  .onClick(() => { this.removeEvent(item.id, item.repeat); })
              }
            }
            .width('100%')
            .padding(12)
            .borderRadius(12)
            .backgroundColor($r('app.color.panel'))
          }
        }, (item: EventItem) => JSON.stringify(item))
      }
      .layoutWeight(1)
      .width('100%')
    }
    .padding(16)
    .width('100%')
    .height('100%')
  }

  /** 行内样式：粗体 / 斜体 / 行内代码（一行文字里的 span 拼起来） */
  @Builder
  richSpans(spans: MdSpan[], size: number, color: string, heading: boolean) {
    Text() {
      ForEach(spans, (s: MdSpan, i: number) => {
        Span(s.text)
          .fontSize(s.code ? size - 1 : size)
          .fontColor(s.code ? '#c8546a' : color)
          .fontWeight(s.bold || heading ? FontWeight.Bold : FontWeight.Normal)
          .fontStyle(s.italic ? FontStyle.Italic : FontStyle.Normal)
          .textBackgroundStyle(s.code
            ? { color: '#F2F2F7', radius: 4 } as TextBackgroundStyle
            : { color: Color.Transparent, radius: 0 } as TextBackgroundStyle)
      }, (s: MdSpan, i: number) => `${i}-${s.text.length}`)
    }
    .lineHeight(size * 1.65)
    .width('100%')
  }

  /** Markdown 渲染：标题 / 段落 / 列表 / 引用 / 分隔线 / 代码块 */
  @Builder
  mdView(src: string) {
    Column({ space: 9 }) {
      ForEach(parseMarkdown(src), (b: MdBlock, idx: number) => {
        if (b.kind === MdKind.Code) {
          Column() {
            Row({ space: 8 }) {
              Text(b.lang.length > 0 ? b.lang : '代码')
                .fontSize(11)
                .fontColor($r('app.color.secondary'))
                .layoutWeight(1)
              Column() {
                Image($r('app.media.md_copy'))
                  .width(15)
                  .height(15)
                  .fillColor('#8a8f98')
              }
              .width(30)
              .height(24)
              .justifyContent(FlexAlign.Center)
              .onClick(() => { this.copyText(b.code); })
            }
            .width('100%')
            .padding({ left: 12, right: 12, top: 8, bottom: 6 })

            Scroll() {
              Text(b.code)
                .fontSize(13)
                .lineHeight(19)
                .fontColor($r('app.color.content'))
                .fontFamily('monospace')
                .padding({ left: 12, right: 12, bottom: 12 })
                .textAlign(TextAlign.Start)
            }
            .scrollable(ScrollDirection.Horizontal)
            .scrollBar(BarState.Off)
            .align(Alignment.TopStart)
            .width('100%')
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .backgroundColor('#F4F4F7')
          .borderRadius(12)
        } else if (b.kind === MdKind.Rule) {
          Divider().color('#E5E7EB')
        } else if (b.kind === MdKind.Bullet || b.kind === MdKind.Ordered) {
          Row({ space: 8 }) {
            Text(b.marker)
              .fontSize(15)
              .lineHeight(15 * 1.65)
              .fontColor($r('app.color.content'))
            Column() {
              this.richSpans(b.spans, 15, '#2b2f36', false)
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)
          }
          .width('100%')
          .alignItems(VerticalAlign.Top)
          .padding({ left: 2 })
        } else if (b.kind === MdKind.Quote) {
          Column() {
            this.richSpans(b.spans, 14, '#5c6270', false)
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .padding({ left: 10, top: 2, bottom: 2 })
          .border({ width: { left: 3 }, color: '#E3E4E8' })
        } else if (b.kind === MdKind.Table) {
          this.mdTable(b)
        } else if (b.kind === MdKind.Heading) {
          Column() {
            this.richSpans(b.spans, b.level <= 2 ? 19 : 16, '#2b2f36', true)
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .margin({ top: idx === 0 ? 0 : 4 })
        } else {
          Column() {
            this.richSpans(b.spans, 15, '#2b2f36', false)
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
        }
      }, (b: MdBlock, idx: number) => `${idx}-${b.kind}-${b.code.length}`)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  /** 顶栏「梅子 ›」点开的下拉：切换用哪组接口 */
  @Builder
  modelMenuBuilder() {
    Column({ space: 2 }) {
      if (this.aiProfiles.length === 0) {
        Row() {
          Text('还没有配置接口').fontSize(13).fontColor($r('app.color.secondary'))
        }
        .width(220)
        .padding(12)
      }
      ForEach(this.aiProfiles, (p: AiProfile, i: number) => {
        Row({ space: 8 }) {
          Column({ space: 1 }) {
            Text(p.name)
              .fontSize(14)
              .fontColor(p.name === this.aiActive ? '#c8546a' : '#1f2328')
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            Text(p.model.length > 0 ? p.model : '未填模型')
              .fontSize(11)
              .fontColor($r('app.color.secondary'))
              .maxLines(1)
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          if (p.name === this.aiActive) {
            Text('✓').fontSize(13).fontColor('#c8546a')
          }
        }
        .width(220)
        .padding({ left: 12, right: 12, top: 9, bottom: 9 })
        .borderRadius(8)
        .onClick(() => { void this.switchAiProfile(p.name); })
      }, (p: AiProfile, i: number) => `${i}-${p.name}`)
      Divider().color('#EEEEF1')
      Row() {
        Text('管理接口…').fontSize(13).fontColor($r('app.color.secondary'))
      }
      .width(220)
      .padding({ left: 12, right: 12, top: 9, bottom: 9 })
      .borderRadius(8)
      .onClick(() => {
        this.tabsController.changeIndex(4);
        this.message = '在「我的」里新增 / 修改接口';
      })
    }
    .width(220)
    .padding(6)
    .borderRadius(14)
    .backgroundColor($r('app.color.surface'))
    .shadow({ radius: 18, color: '#1F2A2A40', offsetY: 6 })
  }

  /** Markdown 表格：等宽单元格 + 横向滚动，表头浅灰底 */
  @Builder
  mdTable(b: MdBlock) {
    Scroll() {
      Column({ space: 0 }) {
        ForEach(b.rows, (row: string[], ri: number) => {
          Row({ space: 0 }) {
            ForEach(row, (cell: string, ci: number) => {
              Text(cell)
                .fontSize(12)
                .fontColor(ri === 0 ? '#1f2328' : '#3a3a40')
                .fontWeight(ri === 0 ? FontWeight.Bold : FontWeight.Normal)
                .width(110)
                .padding({ left: 8, right: 8, top: 6, bottom: 6 })
                .textAlign(TextAlign.Start)
            }, (cell: string, ci: number) => `${ri}-${ci}`)
          }
          .width('100%')
          .backgroundColor(ri === 0 ? '#F0F0F4' : (ri % 2 === 0 ? '#FAFAFC' : Color.White))
          .border({ width: { bottom: 1 }, color: '#ECECF0' })
        }, (row: string[], ri: number) => `${ri}-${row.length}`)
      }
      .borderRadius(10)
      .clip(true)
      .border({ width: 1, color: '#E4E4EA' })
    }
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
    .width('100%')
    .align(Alignment.TopStart)
  }

  // ------------------------------------------------------------ 侧边抽屉
  @Builder
  drawerPanel() {
    Column() {
      if (this.drawer === 'history') {
        this.historyDrawer()
      } else if (this.drawer === 'memory') {
        this.memoryDrawer()
      } else if (this.drawer === 'memedit') {
        this.memoryEditor()
      }
    }
    .width('80%')
    .height('100%')
    .backgroundColor($r('app.color.panel'))
    .shadow({ radius: 16, color: '#332A2A40', offsetX: 4 })
  }

  @Builder
  historyDrawer() {
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        Text('历史会话').fontSize(16).fontWeight(600).fontColor($r('app.color.content')).layoutWeight(1)
        Text('＋')
          .fontSize(20)
          .fontColor('#c8546a')
          .padding(4)
          .onClick(() => { this.clearChat(); })
      }
      .width('100%')

      if (this.sessions.length === 0) {
        Text('还没有历史会话').fontSize(12).fontColor($r('app.color.secondary')).width('100%')
      }
      Scroll() {
        Column({ space: 6 }) {
          ForEach(this.sessions, (session: ChatSessionRow) => {
            Column() {
              if (this.renamingId === session.id) {
                Row({ space: 6 }) {
                  TextInput({ text: this.renameText })
                    .layoutWeight(1)
                    .height(34)
                    .fontSize(13)
                    .onChange((v: string) => { this.renameText = v; })
                  Text('保存')
                    .fontSize(12)
                    .fontColor('#c8546a')
                    .onClick(() => { void this.saveRename(); })
                  Text('删除')
                    .fontSize(12)
                    .fontColor('#c8546a')
                    .onClick(() => { this.deleteSession(session.id); })
                }
                .width('100%')
              } else {
                Row() {
                  Text(session.title.length > 0 ? session.title : '未命名会话')
                    .fontSize(13)
                    .fontColor(this.chatSessionId === session.id ? '#c8546a' : '#1f2328')
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .layoutWeight(1)
                }
                .width('100%')
                .height(36)
                .onClick(() => { void this.loadSession(session.id); })
                .gesture(LongPressGesture().onAction(() => { this.startRename(session); }))
              }
            }
            .width('100%')
            .padding(8)
            .borderRadius(8)
            .backgroundColor($r('app.color.surface'))
          }, (session: ChatSessionRow) => `${session.id}-${session.title}`)
        }
        .width('100%')
      }
      .layoutWeight(1)
      .width('100%')
      .scrollBar(BarState.Off)
      .align(Alignment.TopStart)

      Text('长按会话可以重命名 / 删除').fontSize(10).fontColor('#b9bcc4').width('100%')
    }
    .width('100%')
    .height('100%')
    .padding(16)
  }

  @Builder
  memoryDrawer() {
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        Text('记忆').fontSize(16).fontWeight(600).fontColor($r('app.color.content')).layoutWeight(1)
        Text(`${this.memories.length} 条`).fontSize(11).fontColor($r('app.color.secondary'))
      }
      .width('100%')

      if (this.memories.length === 0) {
        Text('还没有记忆；让梅子「记住…」就会出现在这里').fontSize(12).fontColor($r('app.color.secondary')).width('100%')
      }
      Scroll() {
        Column({ space: 4 }) {
          ForEach(this.memoryLines(), (line: MemLine) => {
            if (line.kind === 0) {
              Text(`📁 ${line.title}`)
                .fontSize(12)
                .fontColor($r('app.color.secondary'))
                .width('100%')
                .padding({ left: 4 + line.id * 14, top: 6, bottom: 2 })
            } else {
              Text(line.title)
                .fontSize(13)
                .fontColor($r('app.color.content'))
                .width('100%')
                .padding(10)
                .borderRadius(8)
                .backgroundColor($r('app.color.surface'))
                .onClick(() => {
                  const item = this.findMemory(line.id);
                  if (item !== null) {
                    this.openMemoryEdit(item);
                  }
                })
                .gesture(LongPressGesture().onAction(() => { this.deleteMemory(line.id); }))
            }
          }, (line: MemLine) => `${line.kind}-${line.folder}-${line.id}-${line.title}`)
        }
        .width('100%')
      }
      .layoutWeight(1)
      .width('100%')
      .scrollBar(BarState.Off)
      .align(Alignment.TopStart)

      Text('点开可编辑 · 长按删除').fontSize(10).fontColor('#b9bcc4').width('100%')
    }
    .width('100%')
    .height('100%')
    .padding(16)
  }

  @Builder
  memoryEditor() {
    Column({ space: 10 }) {
      Row({ space: 8 }) {
        Text('‹')
          .fontSize(22)
          .fontColor($r('app.color.content'))
          .width(32)
          .textAlign(TextAlign.Center)
          .onClick(() => { this.drawer = 'memory'; })
        Text('编辑记忆').fontSize(16).fontWeight(600).fontColor($r('app.color.content')).layoutWeight(1)
        Text('保存')
          .fontSize(13)
          .fontColor('#c8546a')
          .onClick(() => { void this.saveMemory(); })
      }
      .width('100%')

      TextInput({ text: this.memTitle, placeholder: '标题（要概括）' })
        .height(40)
        .width('100%')
        .borderRadius(10)
        .onChange((v: string) => { this.memTitle = v; })
      TextInput({ text: this.memFolder, placeholder: '归档文件夹，如 学业/高数（可空）' })
        .height(40)
        .width('100%')
        .borderRadius(10)
        .onChange((v: string) => { this.memFolder = v; })
      TextArea({ text: this.memContent, placeholder: '记忆内容' })
        .layoutWeight(1)
        .width('100%')
        .borderRadius(10)
        .onChange((v: string) => { this.memContent = v; })
      Text('删除这条记忆')
        .fontSize(12)
        .fontColor('#c8546a')
        .onClick(() => { this.deleteMemory(this.memId); })
    }
    .width('100%')
    .height('100%')
    .padding(16)
  }

  applyMailFilter(): void {
    const q = this.mailSearch.trim().toLowerCase();
    if (q.length === 0) {
      this.mailShown = this.mailList;
      return;
    }
    this.mailShown = this.mailList.filter((h: MailHeader) => {
      return h.subject.toLowerCase().indexOf(q) >= 0
        || h.from.toLowerCase().indexOf(q) >= 0
        || h.preview.toLowerCase().indexOf(q) >= 0;
    });
  }

  shortMailDate(date: string): string {
    if (date.length === 0) {
      return '';
    }
    const m = /(\d{1,2})\s+([A-Za-z]{3})\s+(\d{4})/.exec(date);
    if (m !== null) {
      return `${m[2]} ${m[1]}`;
    }
    return date.length > 11 ? date.substring(0, 11) : date;
  }

  @Builder
  mailFolderRow(label: string, glyph: string, kind: string) {
    Row({ space: 12 }) {
      Text(glyph).fontSize(16).fontColor($r('app.color.secondary')).width(22).textAlign(TextAlign.Center)
      Text(label)
        .fontSize(15)
        .fontColor(this.mailKind === kind ? '#c8546a' : '#1f2328')
        .fontWeight(this.mailKind === kind ? 600 : 400)
        .layoutWeight(1)
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 11, bottom: 11 })
    .borderRadius(10)
    .backgroundColor(this.mailKind === kind ? '#FBEAEE' : Color.Transparent)
    .onClick(() => {
      this.mailDrawerOpen = false;
      void this.loadMailbox(kind);
    })
  }

  @Builder
  mailMenu() {
    Column({ space: 2 }) {
      Row() {
        Text('附件').fontSize(13).fontColor($r('app.color.content'))
      }
      .width(150)
      .padding({ left: 12, right: 12, top: 10, bottom: 10 })
      .borderRadius(8)
      .onClick(() => {
        promptAction.showToast({ message: '附件在邮件里：点开任意邮件，附件列在正文下方', duration: 2000 });
      })
      Row() {
        Text('设置').fontSize(13).fontColor($r('app.color.content'))
      }
      .width(150)
      .padding({ left: 12, right: 12, top: 10, bottom: 10 })
      .borderRadius(8)
      .onClick(() => {
        this.mailOpen = false;
        this.tabsController.changeIndex(4);
        this.settingsPage = 'mail';
      })
    }
    .width(150)
    .padding(6)
    .borderRadius(12)
    .backgroundColor($r('app.color.surface'))
    .shadow({ radius: 16, color: '#1F2A2A40', offsetY: 6 })
  }

  @Builder
  mailFolderDrawer() {
    Column({ space: 0 }) {
      Text('账户').fontSize(12).fontColor($r('app.color.secondary')).width('100%')
        .padding({ left: 16, right: 16, top: 16, bottom: 6 })
      Row({ space: 10 }) {
        Text(this.mailAddress.length > 0 ? this.mailAddress.charAt(0).toUpperCase() : '?')
          .fontSize(18)
          .fontWeight(700)
          .fontColor('#FFFFFF')
          .width(36)
          .height(36)
          .borderRadius(18)
          .backgroundColor('#c8546a')
          .textAlign(TextAlign.Center)
        Column({ space: 1 }) {
          Text(this.mailAddress.length > 0 ? this.mailAddress : '未配置邮箱')
            .fontSize(14)
            .fontColor($r('app.color.content'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text('IMAP / SMTP').fontSize(11).fontColor($r('app.color.secondary'))
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 6, bottom: 12 })
      Divider().color('#ECECF0')

      Column({ space: 2 }) {
        this.mailFolderRow('收件箱', '✉', 'INBOX')
        this.mailFolderRow('未读', '●', 'UNREAD')
        this.mailFolderRow('星标', '★', 'STARRED')
        this.mailFolderRow('发件箱', '↗', 'SENT')
        this.mailFolderRow('草稿', '✎', 'DRAFTS')
        this.mailFolderRow('垃圾邮件', '⚠', 'JUNK')
        this.mailFolderRow('已删除', '✕', 'TRASH')
      }
      .width('100%')
      .padding({ left: 8, right: 8, top: 8, bottom: 8 })

      Divider().color('#ECECF0')
      Row({ space: 10 }) {
        Text('＋').fontSize(16).fontColor('#c8546a').width(22).textAlign(TextAlign.Center)
        Text('添加账户').fontSize(14).fontColor($r('app.color.secondary'))
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 12, bottom: 12 })
      .onClick(() => {
        this.mailDrawerOpen = false;
        this.mailOpen = false;
        this.tabsController.changeIndex(4);
        this.settingsPage = 'mail';
      })
    }
    .width('80%')
    .height('100%')
    .backgroundColor($r('app.color.panel'))
    .shadow({ radius: 16, color: '#332A2A40', offsetX: 4 })
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  inboxPage() {
    Column({ space: 0 }) {
      Row({ space: 4 }) {
        Text('‹')
          .fontSize(24)
          .fontColor($r('app.color.content'))
          .width(34)
          .textAlign(TextAlign.Center)
          .onClick(() => { this.mailOpen = false; })
        Text('☰')
          .fontSize(20)
          .fontColor($r('app.color.content'))
          .width(34)
          .textAlign(TextAlign.Center)
          .onClick(() => { this.mailDrawerOpen = true; })
        Column({ space: 1 }) {
          Text(this.mailFolderLabel(this.mailKind)).fontSize(24).fontWeight(700).fontColor($r('app.color.content'))
          Text(this.mailAddress.length > 0 ? this.mailAddress : '未配置邮箱')
            .fontSize(11)
            .fontColor($r('app.color.secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        Text('＋')
          .fontSize(24)
          .fontColor('#c8546a')
          .width(34)
          .textAlign(TextAlign.Center)
          .onClick(() => { this.mailCompose = true; })
        Text('⋯')
          .fontSize(20)
          .fontColor($r('app.color.content'))
          .width(34)
          .textAlign(TextAlign.Center)
          .bindMenu(this.mailMenu)
      }
      .width('100%')
      .padding({ left: 8, right: 8, top: 8, bottom: 8 })

      TextInput({ text: this.mailSearch, placeholder: '搜索邮件' })
        .height(36)
        .width('100%')
        .borderRadius(18)
        .backgroundColor('#F2F2F4')
        .margin({ left: 12, right: 12, bottom: 6 })
        .onChange((v: string) => {
          this.mailSearch = v;
          this.applyMailFilter();
        })

      if (this.message.length > 0) {
        Text(this.message).fontSize(12).fontColor('#c8546a').width('100%')
          .padding({ left: 16, right: 16, bottom: 4 })
      }

      if (this.mailLoading && this.mailList.length === 0) {
        Text('正在读取…').fontSize(12).fontColor($r('app.color.secondary')).width('100%')
          .textAlign(TextAlign.Center).margin({ top: 40 })
      }

      List({ space: 0 }) {
        ForEach(this.mailShown, (item: MailHeader) => {
          ListItem() {
            Column({ space: 3 }) {
              Row() {
                Text(this.mailKind === 'SENT' || this.mailKind === 'OUTBOX' ? `发给：${item.to}` : item.from)
                  .fontSize(15)
                  .fontWeight(600)
                  .fontColor($r('app.color.content'))
                  .layoutWeight(1)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                Text(this.shortMailDate(item.date)).fontSize(11).fontColor('#b9bcc4')
              }
              .width('100%')
              Text((item.hasAttachment ? '📎 ' : '') + (item.subject.length > 0 ? item.subject : '（无主题）'))
                .fontSize(13)
                .fontColor($r('app.color.content'))
                .width('100%')
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
              if (item.preview.length > 0) {
                Text(item.preview)
                  .fontSize(11)
                  .fontColor($r('app.color.secondary'))
                  .width('100%')
                  .maxLines(2)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
              }
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: 12, bottom: 12 })
            .alignItems(HorizontalAlign.Start)
            .border({ width: { bottom: 0.5 }, color: '#F0F0F3' })
            .onClick(() => { void this.openMailBody(item); })
          }
        }, (item: MailHeader) => `${this.mailKind}-${item.index}`)
      }
      .layoutWeight(1)
      .width('100%')
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  composePage() {
    Column({ space: 0 }) {
      Row({ space: 6 }) {
        Text('‹')
          .fontSize(24)
          .fontColor($r('app.color.content'))
          .width(34)
          .textAlign(TextAlign.Center)
          .onClick(() => { this.mailCompose = false; })
        Text('写邮件').fontSize(18).fontWeight(700).fontColor($r('app.color.content')).layoutWeight(1)
        Text(this.mailBusy ? '发送中…' : '发送')
          .fontSize(15)
          .fontColor('#c8546a')
          .padding({ left: 8, right: 8 })
          .onClick(() => { void this.sendCompose(); })
      }
      .width('100%')
      .padding({ left: 8, right: 12, top: 8, bottom: 8 })
      Divider().color('#ECECF0')

      Row({ space: 8 }) {
        Text('收件人').fontSize(14).fontColor($r('app.color.secondary')).width(58)
        TextInput({ text: this.mailTo, placeholder: '必填' })
          .layoutWeight(1).height(44).backgroundColor(Color.Transparent)
          .onChange((v: string) => { this.mailTo = v; })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 6, bottom: 6 })
      Divider().color('#F0F0F3')

      Row({ space: 8 }) {
        Text('抄送').fontSize(14).fontColor($r('app.color.secondary')).width(58)
        TextInput({ text: this.mailCc, placeholder: 'Cc' })
          .layoutWeight(1).height(44).backgroundColor(Color.Transparent)
          .onChange((v: string) => { this.mailCc = v; })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 6, bottom: 6 })
      Divider().color('#F0F0F3')

      Row({ space: 8 }) {
        Text('主题').fontSize(14).fontColor($r('app.color.secondary')).width(58)
        TextInput({ text: this.mailSubject, placeholder: '主题' })
          .layoutWeight(1).height(44).backgroundColor(Color.Transparent)
          .onChange((v: string) => { this.mailSubject = v; })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 6, bottom: 6 })
      Divider().color('#ECECF0')

      TextArea({ text: this.mailBody, placeholder: '正文' })
        .layoutWeight(1)
        .width('100%')
        .backgroundColor(Color.Transparent)
        .padding({ left: 16, right: 16, top: 12, bottom: 12 })
        .onChange((v: string) => { this.mailBody = v; })
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.surface'))
  }

  @Builder
  mailReadingPage() {
    Column({ space: 0 }) {
      Row({ space: 6 }) {
        Text('‹')
          .fontSize(24)
          .fontColor($r('app.color.content'))
          .width(34)
          .textAlign(TextAlign.Center)
          .onClick(() => { this.mailReading = false; })
        Text(this.mailReadingSubject.length > 0 ? this.mailReadingSubject : '（无主题）')
          .fontSize(16)
          .fontWeight(700)
          .fontColor($r('app.color.content'))
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .width('100%')
      .padding({ left: 8, right: 12, top: 8, bottom: 8 })
      Divider().color('#ECECF0')
      Scroll() {
        Column({ space: 10 }) {
          Text(this.mailReadingFrom).fontSize(14).fontWeight(600).fontColor($r('app.color.content')).width('100%')
          Text(this.mailReadingDate).fontSize(11).fontColor($r('app.color.secondary')).width('100%')
          Divider().color('#F0F0F3')
          Text(this.mailReadingBody).fontSize(14).fontColor($r('app.color.content')).width('100%').lineHeight(22)
          if (!this.mailLoading) {
            MailReviewPanel({ seq: this.mailReadingSeq, folder: this.mailKind, subject: this.mailReadingSubject,
              date: this.mailReadingDate, body: this.mailReadingBody, attachments: this.mailAttachments,
              changed: () => { void this.reloadToday(); void this.reloadMonth(); void this.reloadDay(); } })
          }
          if (this.mailAttachments.length > 0) {
            Divider().color('#F0F0F3')
            Text('附件').fontSize(12).fontColor($r('app.color.secondary')).width('100%')
            ForEach(this.mailAttachments, (att: MailAttachment) => {
              Row({ space: 8 }) {
                Text('📎').fontSize(14)
                Column({ space: 1 }) {
                  Text(att.name)
                    .fontSize(13)
                    .fontColor($r('app.color.content'))
                    .width('100%')
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                  Text(this.mailSize(att.size)).fontSize(10).fontColor($r('app.color.secondary'))
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
                Text(this.mailAttachBusy ? '下载中…' : '下载')
                  .fontSize(12)
                  .fontColor('#c8546a')
                  .padding({ left: 8, right: 8, top: 4, bottom: 4 })
                  .border({ width: 0.5, color: '#e8aeb9' })
                  .borderRadius(12)
              }
              .width('100%')
              .padding({ top: 6, bottom: 6 })
              .onClick(() => { void this.openMailAttachment(att); })
            }, (att: MailAttachment) => `${this.mailReadingSeq}-${att.part}`)
          }
        }
        .width('100%')
        .padding(16)
      }
      .layoutWeight(1)
      .width('100%')
      .align(Alignment.TopStart)
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.surface'))
  }

  @Builder
  mailPage() {
    Stack({ alignContent: Alignment.TopStart }) {
      if (this.mailCompose) {
        this.composePage()
      } else if (this.mailReading) {
        this.mailReadingPage()
      } else {
        this.inboxPage()
      }
      if (this.mailDrawerOpen) {
        Row() {
          this.mailFolderDrawer()
          Column()
            .layoutWeight(1)
            .height('100%')
            .backgroundColor('#66000000')
            .onClick(() => { this.mailDrawerOpen = false; })
        }
        .width('100%')
        .height('100%')
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.surface'))
  }

  @Builder
  chatTab() {
    // 列表在底层、输入框浮在上面：文字从半透明输入框底下滚过去，才不会出现「纯色块盖住文字」
    Stack({ alignContent: Alignment.Bottom }) {
      Column({ space: 10 }) {
        Row({ space: 8 }) {
          Text('☰')
            .fontSize(22)
            .fontColor($r('app.color.content'))
            .width(38)
            .height(38)
            .textAlign(TextAlign.Center)
            .onClick(() => { void this.openHistory(); })
          Text('🧠')
            .fontSize(20)
            .width(38)
            .height(38)
            .textAlign(TextAlign.Center)
            .onClick(() => { void this.openMemory(); })
          Row({ space: 4 }) {
            Text('梅子').fontSize(16).fontWeight(600).fontColor($r('app.color.content'))
            Text('›').fontSize(18).fontColor($r('app.color.secondary'))
          }
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
          .bindMenu(this.modelMenuBuilder)
          Text('✎')
            .fontSize(20)
            .fontColor($r('app.color.content'))
            .width(38)
            .height(38)
            .textAlign(TextAlign.Center)
            .onClick(() => { this.clearChat(); })
        }
        .width('100%')

        if (this.chat.length === 0) {
          Column({ space: 8 }) {
            Text('LUME')
              .fontSize(36)
              .fontWeight(700)
              .letterSpacing(6)
              .fontColor($r('app.color.content'))
            Text('有什么可以帮你？').fontSize(22).fontWeight(600).fontColor($r('app.color.content'))
            Text('问日程、作业、文献，或直接说「帮我写…」').fontSize(13).fontColor($r('app.color.secondary'))
          }
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
          .width('100%')
        } else {
          List({ space: 12 }) {
            ForEach(this.chat, (line: ChatLine, index: number) => {
              ListItem() {
                Column({ space: 4 }) {
                  Row() {
                    if (line.role === 'user') {
                      Text(line.text)
                        .fontSize(15)
                        .lineHeight(22)
                        .fontColor($r('app.color.content'))
                        .padding(12)
                        .borderRadius(20)
                        .backgroundColor('#F1F1F3')
                        .constraintSize({ maxWidth: '84%' })
                    } else {
                      Column({ space: 6 }) {
                        if ((line.reasoning ?? '').length > 0) {
                          Column({ space: 4 }) {
                            Text('思考过程').fontSize(10).fontColor($r('app.color.secondary')).width('100%')
                            Text(line.reasoning)
                              .fontSize(12)
                              .fontColor($r('app.color.secondary'))
                              .maxLines(10)
                              .textOverflow({ overflow: TextOverflow.Ellipsis })
                              .width('100%')
                          }
                          .width('100%')
                          .padding(10)
                          .borderRadius(12)
                          .backgroundColor('#F4F4F7')
                        }
                        this.mdView(line.text)
                      }
                      .width('100%')
                      .alignItems(HorizontalAlign.Start)
                    }
                  }
                  .width('100%')
                  .justifyContent(line.role === 'user' ? FlexAlign.End : FlexAlign.Start)
                  if (line.role === 'assistant') {
                    Row({ space: 6 }) {
                      Column() {
                        Image($r('app.media.md_copy')).width(16).height(16).fillColor('#8a8f98')
                      }
                      .width(32)
                      .height(32)
                      .borderRadius(16)
                      .justifyContent(FlexAlign.Center)
                      .onClick(() => { this.copyText(line.text); })
                      Text(this.readingText === line.text ? '停止朗读' : '朗读').fontSize(12).padding(6)
                        .onClick(() => { this.toggleReading(line.text); })
                      Column() {
                        Image($r('app.media.md_refresh')).width(16).height(16).fillColor('#8a8f98')
                      }
                      .width(32)
                      .height(32)
                      .borderRadius(16)
                      .justifyContent(FlexAlign.Center)
                      .onClick(() => { void this.regenerate(); })
                    }
                    .width('100%')
                    .margin({ top: 2 })
                  }
                }
                .width('100%')
              }
            }, (line: ChatLine, index: number) => `${index}`)
          }
          .layoutWeight(1)
          .width('100%')
          .padding({ bottom: 86 })
        }
      }
      .width('100%')
      .height('100%')
      .padding({ left: 16, right: 16, top: 12 })
      .alignItems(HorizontalAlign.Start)

      Column() {
        Stack() {
          Row() {}
            .width('100%')
            .height(54)
            .borderRadius(27)
            .backgroundColor('#CCFFFFFF')
            .border({ width: 1, color: '#E9E9EE' })
            .shadow({ radius: 12, color: '#102A2A40', offsetY: 2 })
          Row({ space: 4 }) {
            Text('+')
              .fontSize(24)
              .fontColor('#3a3a40')
              .width(38)
              .height(38)
              .textAlign(TextAlign.Center)
              .bindMenu(this.attachMenu)
            if (this.photoUri) {
              Image(this.photoUri).width(34).height(34).borderRadius(6)
              Text('移除').fontSize(11).onClick(() => { this.photoUri = ''; })
            }
            TextInput({ text: this.chatDraft, placeholder: this.photoUri ? '询问这张图片…' : 'Ask 梅子…' })
              .layoutWeight(1)
              .height(44)
              .fontSize(15)
              .backgroundColor(Color.Transparent)
              .onChange((value: string) => { this.chatDraft = value; })
            Text(this.listening ? '停' : '语音')
              .fontSize(this.listening ? 14 : 12)
              .fontColor(this.listening ? '#c8546a' : '#3a3a40')
              .width(38)
              .height(38)
              .textAlign(TextAlign.Center)
              .onClick(() => { void this.toggleVoice(); })
            Stack() {
              Row() {}
                .width(34)
                .height(34)
                .borderRadius(17)
                .backgroundColor(this.asking || this.photoUri || this.chatDraft.trim().length > 0 ? '#c8546a' : '#D9D9DE')
              Text(this.asking ? '■' : '↑').fontSize(17).fontColor('#FFFFFF')
            }
            .width(34)
            .height(34)
            .margin({ right: 4 })
            .onClick(() => {
              if (this.asking) {
                this.generation.stop();
              } else {
                void this.askMeizi();
              }
            })
          }
          .width('100%')
          .padding({ left: 8, right: 8 })
        }
        .width('100%')
      }
      .width('100%')
      .padding({ left: 12, right: 12, bottom: 8 })
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  papersPage() {
    Column({ space: 10 }) {
    if (this.message.length > 0) {
      Text(this.message).fontSize(12).fontColor('#c8546a').width('100%')
    }
    if (this.library.length === 0) {
      Text('还没有文献：去「文献」页选中一篇 → 加入文献库')
        .fontSize(12)
        .fontColor($r('app.color.secondary'))
        .width('100%')
    }
    if (this.library.length > 0) {
      TextInput({ text: this.libraryQuery, placeholder: '搜索标题、作者、年份或笔记' })
        .onChange((value: string) => { this.libraryQuery = value; void this.filterLibrary(); })
      Scroll() {
        Row({ space: 6 }) {
          ForEach(this.libraryProjects(), (project: string) => {
            Button(project || '全部项目').fontSize(12).height(30)
              .fontColor(project === this.libraryProject ? '#FFFFFF' : '#1f2328')
              .backgroundColor(project === this.libraryProject ? '#c8546a' : '#F2F2F4')
              .onClick(() => { this.libraryProject = project; void this.filterLibrary(); })
          }, (project: string) => project)
        }
      }.width('100%').scrollable(ScrollDirection.Horizontal).align(Alignment.Start)
      if (this.filteredLibrary.length === 0) {
        Text('没有符合条件的文献').fontSize(12).width('100%')
      }
    }
    ForEach(this.filteredLibrary, (item: PaperRow) => {
      Column({ space: 6 }) {
        Row({ space: 6 }) {
          Column({ space: 2 }) {
            Text(item.title).fontSize(14).fontColor($r('app.color.content')).maxLines(2).width('100%')
            Text(`${item.year} · ${item.authors}`)
              .fontSize(11)
              .fontColor($r('app.color.secondary'))
              .maxLines(1)
              .width('100%')
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)
          if (item.color.length > 0) {
            Circle().width(10).height(10).fill(item.color)
          }
        }
        .width('100%')
        .onClick(() => { this.openPaperEdit(item); })

        Row({ space: 4 }) {
          ForEach([1, 2, 3, 4, 5], (n: number) => {
            Text(n <= item.stars ? '★' : '☆')
              .fontSize(16)
              .fontColor(n <= item.stars ? '#f59e0b' : '#C7C9CE')
              .onClick(() => { void this.setPaperStars(item, n); })
          }, (n: number) => `${item.id}-${n}`)
          Text(item.filePath.length > 0 ? '查看 PDF' : '下载').fontSize(11).fontColor($r('app.color.secondary')).padding(4)
            .onClick(() => { void this.downloadLibraryPaper(item); })
          Text('问 AI').fontSize(11).fontColor('#c8546a').padding(4)
            .onClick(() => { this.askAiAboutPaper(item); })
          Text('删除').fontSize(11).fontColor('#c8546a').padding(4)
            .onClick(() => { this.deletePaper(item.id); })
        }
        .width('100%')

        if (this.paperEditId === item.id) {
          Column({ space: 6 }) {
            TextInput({ text: this.paperProject, placeholder: '项目名称' }).maxLength(80)
              .onChange((value: string) => { this.paperProject = value; })
            Row({ space: 6 }) {
              ForEach(this.paperColors(), (color: string) => {
                Circle()
                  .width(18)
                  .height(18)
                  .fill(color.length > 0 ? color : '#E5E5EA')
                  .border({ width: this.paperColor === color ? 2 : 0, color: '#1f2328' })
                  .onClick(() => { this.paperColor = color; })
              }, (color: string) => `${item.id}-${color}`)
            }
            .width('100%')
            TextArea({ text: this.paperNote, placeholder: '笔记' })
              .height(80)
              .width('100%')
              .fontSize(12)
              .onChange((v: string) => { this.paperNote = v; })
            Row({ space: 8 }) {
              Button('保存')
                .layoutWeight(1)
                .height(32)
                .fontSize(12)
                .backgroundColor('#c8546a')
                .onClick(() => { void this.savePaperEdit(); })
              Button('取消')
                .layoutWeight(1)
                .height(32)
                .fontSize(12)
                .backgroundColor('#F2F2F4')
                .fontColor($r('app.color.content'))
                .onClick(() => { this.paperEditId = 0; })
            }
            .width('100%')
          }
          .width('100%')
        }
      }
      .width('100%')
      .padding(10)
      .borderRadius(12)
      .backgroundColor($r('app.color.panel'))
    }, (item: PaperRow) =>
      `${item.id}-${item.stars}-${item.color}-${item.filePath}-${this.paperEditId === item.id ? 1 : 0}`)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  settingsRow(title: string, sub: string, key: string) {
    Row({ space: 10 }) {
      Column({ space: 3 }) {
        Text(title)
          .fontSize(15)
          .fontWeight(500)
          .fontColor($r('app.color.content'))
          .width('100%')
        Text(sub)
          .fontSize(11)
          .fontColor($r('app.color.secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      Text('›').fontSize(18).fontColor('#C7C9CE')
    }
    .width('100%')
    .padding(14)
    .borderRadius(14)
    .backgroundColor($r('app.color.surface'))
    .onClick(() => {
      this.settingsPage = key;
      if (key === 'papers') {
        void this.reloadLibrary();
      } else if (key === 'campus') {
        void this.loadCampus();
      }
    })
  }

  @Builder
  settingsHeader(title: string) {
    Row({ space: 8 }) {
      Text('‹')
        .fontSize(22)
        .fontColor($r('app.color.content'))
        .width(32)
        .textAlign(TextAlign.Center)
        .onClick(() => { this.settingsPage = ''; })
      Text(title).fontSize(18).fontWeight(600).fontColor($r('app.color.content')).layoutWeight(1)
    }
    .width('100%')
    .padding({ bottom: 4 })
  }

  @Builder
  meTab() {
    Scroll() {
      Column({ space: 12 }) {
      if (this.message.length > 0) {
        Text(this.message).fontSize(12).fontColor('#c8546a').width('100%').padding(16)
      }
      if (this.settingsPage === '') {
    Text('设置').fontSize(24).fontWeight(700).fontColor($r('app.color.content')).width('100%')
    ThemePicker()
    this.settingsRow('账号', this.accountName.length > 0 ? `已登录：${this.accountName}` : '还没登录账号', 'account')
    this.settingsRow('教务与课程', '教务通知 / 作业 / 课程资源', 'campus')
    this.settingsRow('AI 接口', `${this.aiProfiles.length} 组配置`, 'ai')
    this.settingsRow('AI 工具权限', this.aiToolsOn ? '已开启' : '已关闭', 'tools')
    this.settingsRow('邮件', this.mailAddress.length > 0 ? this.mailAddress : '未配置', 'mail')
    this.settingsRow('小工具', '备忘 / 倒计时 / 闪卡', 'mini')
    this.settingsRow('学生工作', '通讯录 / 定时提醒', 'student-work')
    this.settingsRow('公式', 'LaTeX 预览、矩阵和 AI 转公式', 'formula')
    this.settingsRow('本机文档', '按分类查看和导入 PDF', 'documents')
    this.settingsRow('我的文献库', this.library.length > 0 ? `${this.library.length} 篇` : '还没有收藏', 'papers')
    this.settingsRow('班级', this.classId.length > 0 ? `${this.classId}（${this.classRole === 'admin' ? '管理员' : '成员'}）` : '未加入', 'class')
    this.settingsRow('服务器与同步', this.serverUrl, 'sync')
    this.settingsRow('公告', this.notices.length > 0 ? `${this.notices.length} 条` : '点进去拉取', 'notice')
      } else if (this.settingsPage === 'formula') {
        this.settingsHeader('公式')
        FormulaPanel()
      } else if (this.settingsPage === 'documents') {
        this.settingsHeader('本机文档')
        LocalDocsPanel()
      } else if (this.settingsPage === 'account') {
        this.settingsAccountPage()
      } else if (this.settingsPage === 'campus') {
        this.settingsCampusPage()
      } else if (this.settingsPage === 'sync') {
        this.settingsSyncPage()
      } else if (this.settingsPage === 'ai') {
        this.settingsAiPage()
      } else if (this.settingsPage === 'tools') {
        this.settingsToolsPage()
      } else if (this.settingsPage === 'mail') {
        this.settingsMailPage()
      } else if (this.settingsPage === 'mini') {
        this.settingsMiniPage()
      } else if (this.settingsPage === 'student-work') {
        this.settingsHeader('学生工作')
        StudentContacts({ schedule: (title: string, date: string, time: string): Promise<number> =>
          this.publishReminder(title, date, time, 0) })
      } else if (this.settingsPage === 'notice') {
        this.settingsNoticePage()
      } else if (this.settingsPage === 'class') {
    this.settingsHeader('班级')
    if (this.classId.length === 0) {
      Text('输入班级号加入（例如 fudan-2026-cs2）。第一个加入的人是管理员，可以发班级日程；同学都能看到班级安排，各自的私人日程不会共享。')
        .fontSize(11)
        .fontColor($r('app.color.secondary'))
        .width('100%')
      Row({ space: 8 }) {
        TextInput({ text: this.classInput, placeholder: '班级号' })
          .layoutWeight(1)
          .height(40)
          .borderRadius(10)
          .onChange((v: string) => { this.classInput = v; })
        Button('加入')
          .height(40)
          .fontSize(13)
          .backgroundColor('#c8546a')
          .onClick(() => { void this.joinMyClass(); })
      }
      .width('100%')
    } else {
      Text(`${this.classId}（${this.classRole === 'admin' ? '管理员' : '成员'}）`)
        .fontSize(14)
        .fontWeight(500)
        .fontColor($r('app.color.content'))
        .width('100%')
      Row({ space: 8 }) {
        Button('同步班级日程')
          .layoutWeight(1)
          .height(36)
          .fontSize(12)
          .backgroundColor('#F2F2F4')
          .fontColor($r('app.color.content'))
          .onClick(() => { void this.reloadClass(); })
        if (this.classRole === 'admin') {
          Button('发班级日程')
            .layoutWeight(1)
            .height(36)
            .fontSize(12)
            .backgroundColor('#c8546a')
            .onClick(() => { this.newClassEvent(); })
        }
        Button('退出班级')
          .layoutWeight(1)
          .height(36)
          .fontSize(12)
          .backgroundColor('#FBE9EC')
          .fontColor('#c8546a')
          .onClick(() => { this.leaveMyClass(); })
      }
      .width('100%')
      Text(this.classRole === 'admin'
        ? '你是管理员：在「日历」里点某一天，可以发班会通知和集体活动。'
        : '成员只能看班级日程；班会和活动由管理员发布。')
        .fontSize(11)
        .fontColor($r('app.color.secondary'))
        .width('100%')
    }
      } else if (this.settingsPage === 'papers') {
        this.settingsHeader('我的文献库')
        this.papersPage()
      }
    }
    .width('100%')
    .height('100%')
      }
    .scrollBar(BarState.Off)
    .align(Alignment.TopStart)
    .padding(16)
  }

  @Builder
  settingsAccountPage() {
    Column({ space: 12 }) {
      this.settingsHeader('账号')
    Column({ space: 6 }) {
      Text('学校').fontSize(13).fontWeight(500).fontColor($r('app.color.content')).width('100%')
      Row({ space: 6 }) {
        ForEach(this.schools, (item: SchoolInfo) => {
          Text(item.name)
            .fontSize(12)
            .fontColor(this.schoolId === item.id ? '#FFFFFF' : '#1f2328')
            .padding({ left: 10, right: 10, top: 6, bottom: 6 })
            .borderRadius(14)
            .backgroundColor(this.schoolId === item.id ? '#c8546a' : '#F2F2F4')
            .onClick(() => { void this.pickSchool(item.id); })
        }, (item: SchoolInfo) => item.id)
      }
      .width('100%')
      Text(this.campusAvailable()
        ? '校内能力：可用（可导入 cookie / 课表）'
        : '校内能力：暂未开放；日程与论文可正常使用')
        .fontSize(11)
        .fontColor(this.campusAvailable() ? '#3f9e6a' : '#9a9aa2')
        .width('100%')
    }
    .width('100%')
    .padding(10)
    .borderRadius(12)
    .backgroundColor($r('app.color.panel'))
    .alignItems(HorizontalAlign.Start)

    Column({ space: 4 }) {
      Text(`当前套餐：${this.entPlan === 'pro' ? 'Pro' : '免费'}`)
        .fontSize(13)
        .fontWeight(500)
        .fontColor($r('app.color.content'))
        .width('100%')
      Text(`可用能力：${this.entFeatures}`)
        .fontSize(11)
        .fontColor($r('app.color.secondary'))
        .width('100%')
      Text('现阶段所有功能免费开放；付费能力（论文查重 / 美化 / AI 率）已在服务器预留，上线后按账号权益自动生效。')
        .fontSize(10)
        .fontColor('#b9bcc4')
        .width('100%')
    }
    .width('100%')
    .padding(10)
    .borderRadius(12)
    .backgroundColor($r('app.color.panel'))
    .alignItems(HorizontalAlign.Start)
  if (this.accountName.length > 0) {
    CampusVerification({ school: this.schoolId ? this.schoolLabel() : '' })
    AccountTools({ signedIn: true })
    Text(`已登录：${this.accountName}`)
      .fontSize(14)
      .width('100%')
    Row({ space: 8 }) {
      Button('退出登录')
        .layoutWeight(1)
        .height(40)
        .backgroundColor('#FBE9EC')
        .fontColor('#c8546a')
        .onClick(() => { void this.doLogout(); })
    }
    .width('100%')
  } else {
    Text('还没登录账号')
      .fontSize(14)
      .width('100%')
    Text('使用 DanLume 用户名或邮箱登录')
      .fontSize(12)
      .fontColor($r('app.color.secondary'))
      .width('100%')
    AccountTools({ signedIn: false })
    TextInput({ text: this.loginUser, placeholder: '邮箱 / 用户名' })
      .height(40)
      .width('100%')
      .borderRadius(10)
      .onChange((value: string) => { this.loginUser = value; })
    TextInput({ text: this.loginPwd, placeholder: '密码' })
      .type(InputType.Password)
      .height(40)
      .width('100%')
      .borderRadius(10)
      .onChange((value: string) => { this.loginPwd = value; })
    Row({ space: 8 }) {
      Button('登录')
        .layoutWeight(1)
        .height(40)
        .backgroundColor('#c8546a')
        .onClick(() => { void this.doLogin(); })
    }
    .width('100%')
  }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  settingsCampusPage() {
    Column({ space: 12 }) {
      this.settingsHeader('教务与课程')

      Button(this.syncing ? '同步中…' : '同步作业与通知')
        .height(40)
        .width('100%')
        .backgroundColor('#eeeeee')
        .fontColor($r('app.color.content'))
        .onClick(() => { void this.syncCampus(); })

      // eLearning 作业通知（桌面端同步下发，手机端只读）
      Column({ space: 6 }) {
        Text('eLearning 作业通知').fontSize(14).fontWeight(600).fontColor($r('app.color.content')).width('100%')
        if (this.campusHomeworks.length === 0) {
          Text('还没有作业。先在电脑端登录 eLearning 并同步一次，这里就会出现。')
            .fontSize(12).fontColor($r('app.color.secondary')).width('100%')
        } else {
          ForEach(this.campusHomeworks, (h: HomeworkRow) => {
            Column({ space: 2 }) {
              Text(h.title)
                .fontSize(13).fontColor($r('app.color.content')).width('100%')
                .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
              Row({ space: 6 }) {
                if (h.course.length > 0) {
                  Text(h.course).fontSize(11).fontColor($r('app.color.secondary'))
                }
                if (h.due.length > 0) {
                  Text(h.due).fontSize(11).fontColor('#c8546a')
                }
              }
            }
            .width('100%')
            .padding(10)
            .borderRadius(10)
            .backgroundColor($r('app.color.surface'))
            .alignItems(HorizontalAlign.Start)
          })
        }
      }
      .width('100%')
      .padding(12)
      .borderRadius(12)
      .backgroundColor($r('app.color.panel'))
      .alignItems(HorizontalAlign.Start)

      // 教务通知（桌面端同步下发，手机端只读）
      Column({ space: 6 }) {
        Text('教务通知').fontSize(14).fontWeight(600).fontColor($r('app.color.content')).width('100%')
        if (this.campusNotices.length === 0) {
          Text('还没有教务通知。先在电脑端把教务通知同步到账号，这里就会出现。')
            .fontSize(12).fontColor($r('app.color.secondary')).width('100%')
        } else {
          ForEach(this.campusNotices, (n: CampusNoticeRow) => {
            Row({ space: 8 }) {
              Column({ space: 2 }) {
                Text(n.title)
                  .fontSize(13).fontColor($r('app.color.content')).width('100%')
                  .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
                if (n.publishedAt.length > 0) {
                  Text(n.publishedAt).fontSize(11).fontColor($r('app.color.secondary'))
                }
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start)
            }
            .width('100%')
            .padding(10)
            .borderRadius(10)
            .backgroundColor($r('app.color.surface'))
            .alignItems(VerticalAlign.Top)
          })
        }
      }
      .width('100%')
      .padding(12)
      .borderRadius(12)
      .backgroundColor($r('app.color.panel'))
      .alignItems(HorizontalAlign.Start)

      // iCourse（占位）
      Column({ space: 4 }) {
        Text('iCourse 课程资源').fontSize(14).fontWeight(600).fontColor($r('app.color.content')).width('100%')
        Text('课程视频与课件资源，接入后可从手机端直接查看。')
          .fontSize(12).fontColor($r('app.color.secondary')).width('100%')
        Text('尚未接入，后续通过电脑端同步或服务端代理开放。')
          .fontSize(11).fontColor($r('app.color.secondary')).width('100%')
      }
      .width('100%')
      .padding(12)
      .borderRadius(12)
      .backgroundColor($r('app.color.panel'))
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  settingsSyncPage() {
    Column({ space: 12 }) {
      this.settingsHeader('服务器与同步')
      Text('网络与代理').fontSize(14).fontWeight(600)
      Text('需要代理或校园 VPN 时，请先在系统网络设置中连接。若同步、收件或 AI 请求失败，请分别检查对应服务的地址与网络连接。')
        .fontSize(12).fontColor($r('app.color.secondary')).width('100%')

  Button(this.syncing ? '同步中…' : '同步日程到云端')
    .height(40)
    .width('100%')
    .backgroundColor('#eeeeee')
    .fontColor($r('app.color.content'))
    .onClick(() => { void this.doSync(); })

  Text('服务器地址')
    .fontSize(13)
    .fontWeight(500)
    .width('100%')
  TextInput({ text: this.serverUrl, placeholder: 'https://43.108.99.38.sslip.io' })
    .height(40)
    .width('100%')
    .borderRadius(10)
    .onChange((value: string) => { this.serverUrl = value; })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  settingsAiPage() {
    Column({ space: 12 }) {
      this.settingsHeader('AI 接口')

  Text('AI 接口（OpenAI 兼容，可以存多组，聊天页顶部切换）')
    .fontSize(13)
    .fontWeight(500)
    .width('100%')

  ForEach(this.aiProfiles, (p: AiProfile, i: number) => {
    Row({ space: 8 }) {
      Column({ space: 2 }) {
        Text(p.name).fontSize(14).fontColor($r('app.color.content')).width('100%')
        Text(p.model.length > 0 ? p.model : '未填模型')
          .fontSize(11)
          .fontColor($r('app.color.secondary'))
          .maxLines(1)
          .width('100%')
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      if (p.name === this.aiActive) {
        Text('当前').fontSize(11).fontColor('#c8546a')
      }
      Text('编辑')
        .fontSize(12)
        .fontColor($r('app.color.secondary'))
        .padding(4)
        .onClick(() => { this.pickAiProfile(i); })
      Text('删除')
        .fontSize(12)
        .fontColor('#c8546a')
        .padding(4)
        .onClick(() => { void this.deleteAiProfile(i); })
    }
    .width('100%')
    .padding(10)
    .borderRadius(10)
    .backgroundColor($r('app.color.panel'))
  }, (p: AiProfile, i: number) => `${i}-${p.name}`)

  Button('＋ 新增一组接口')
    .height(36)
    .width('100%')
    .backgroundColor('#F2F2F4')
    .fontColor($r('app.color.content'))
    .onClick(() => { this.newAiProfile(); })

  if (this.aiEditIndex !== -1) {
    Text('正在编辑（改完点下面的保存）')
      .fontSize(11)
      .fontColor($r('app.color.secondary'))
      .width('100%')
    TextInput({ text: this.aiName, placeholder: '名字，如「DeepSeek」' })
      .height(40)
      .width('100%')
      .borderRadius(10)
      .onChange((value: string) => { this.aiName = value; })
    TextInput({ text: this.aiBase, placeholder: '接口地址，如 https://api.deepseek.com/v1' })
      .height(40)
      .width('100%')
      .borderRadius(10)
      .onChange((value: string) => { this.aiBase = value; })
    TextInput({ text: this.aiModel, placeholder: '模型名，如 deepseek-chat' })
      .height(40)
      .width('100%')
      .borderRadius(10)
      .onChange((value: string) => { this.aiModel = value; })
    TextInput({ text: this.aiKey, placeholder: 'API Key' })
      .type(InputType.Password)
      .height(40)
      .width('100%')
      .borderRadius(10)
      .onChange((value: string) => { this.aiKey = value; })
    Button('保存这组接口')
      .height(40)
      .width('100%')
      .backgroundColor('#eeeeee')
      .fontColor($r('app.color.content'))
      .onClick(() => { void this.saveAi(); })
  }

    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  settingsToolsPage() {
    Column({ space: 12 }) {
      this.settingsHeader('AI 工具权限')

  Row({ space: 10 }) {
    Column({ space: 2 }) {
      Text('允许 AI 调用工具').fontSize(13).fontWeight(500).fontColor($r('app.color.content'))
      Text('关掉就只聊天，不动你的日程和设置').fontSize(11).fontColor($r('app.color.secondary'))
    }
    .layoutWeight(1)
    .alignItems(HorizontalAlign.Start)
    Toggle({ type: ToggleType.Switch, isOn: this.aiToolsOn })
      .selectedColor('#c8546a')
      .onChange((on: boolean) => { void this.setToolsOn(on); })
  }
  .width('100%')

  if (this.aiToolsOn) {
    Column({ space: 4 }) {
      ForEach(PHONE_TOOL_NAMES, (name: string, i: number) => {
        Row({ space: 8 }) {
          Text(TOOL_LABELS[i])
            .fontSize(12)
            .fontColor('#3a3a40')
            .layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.toolOn[i] === true })
            .selectedColor('#c8546a')
            .onChange((on: boolean) => { void this.setToolOn(i, on); })
        }
        .width('100%')
        .padding({ top: 2, bottom: 2 })
      }, (name: string) => name)
    }
    .width('100%')
    .padding(10)
    .borderRadius(10)
    .backgroundColor($r('app.color.panel'))
    }
  }
  .width('100%')
  .alignItems(HorizontalAlign.Start)
}

  @Builder
  settingsMailPage() {
    Column({ space: 12 }) {
      this.settingsHeader('邮件')
      MailWatchSettings({ check: (): Promise<number> => this.mailWatcher.check(),
        refresh: () => { void this.reloadToday(); } })

      // 摘要行：已配置 / 未配置，点「配置 / 编辑」才展开表单
      Row({ space: 8 }) {
        Column({ space: 2 }) {
          Text(this.mailAddress.length > 0 ? this.mailAddress : '未配置邮箱')
            .fontSize(14)
            .fontColor($r('app.color.content'))
            .width('100%')
          Text(this.mailAddress.length > 0
            ? `SMTP ${this.mailSmtpHost}:${this.mailSmtpPort} · IMAP ${this.mailImapHost}:${this.mailImapPort}`
            : '填邮箱地址 + 授权码，服务器地址可自动填')
            .fontSize(11)
            .fontColor($r('app.color.secondary'))
            .maxLines(2)
            .width('100%')
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        if (!this.mailEdit) {
          Text(this.mailAddress.length > 0 ? '编辑' : '配置')
            .fontSize(12)
            .fontColor('#c8546a')
            .padding(4)
            .onClick(() => { this.mailEdit = true; })
        }
      }
      .width('100%')
      .padding(10)
      .borderRadius(10)
      .backgroundColor($r('app.color.panel'))

      // 已配置且非编辑态：动作按钮 + 收件箱预览
      if (!this.mailEdit && this.mailAddress.length > 0) {
        Row({ space: 8 }) {
          Button(this.mailBusy ? '处理中…' : '发测试')
            .layoutWeight(1)
            .height(38)
            .fontSize(12)
            .backgroundColor('#eeeeee')
            .fontColor($r('app.color.content'))
            .onClick(() => { void this.testMail(); })
          Button(this.mailBusy ? '处理中…' : '收件箱')
            .layoutWeight(1)
            .height(38)
            .fontSize(12)
            .backgroundColor('#eeeeee')
            .fontColor($r('app.color.content'))
            .onClick(() => { void this.previewInbox(); })
        }
        .width('100%')
        if (this.inboxList.length > 0) {
          ForEach(this.inboxList, (h: MailHeader) => {
            Row({ space: 8 }) {
              Column({ space: 2 }) {
                Text(h.subject.length > 0 ? h.subject : '（无主题）')
                  .fontSize(12)
                  .fontColor($r('app.color.content'))
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .width('100%')
                Text(h.from)
                  .fontSize(11)
                  .fontColor($r('app.color.secondary'))
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .width('100%')
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start)
              Text(h.date.length > 16 ? h.date.substring(0, 16) : h.date)
                .fontSize(10)
                .fontColor('#b9bcc4')
            }
            .width('100%')
            .padding(8)
            .borderRadius(8)
            .backgroundColor($r('app.color.panel'))
            .onClick(() => { void this.openMail(h.index); })
          }, (h: MailHeader) => `${h.index}`)
        }
        if (this.inboxDetail.length > 0) {
          Text(this.inboxDetail)
            .fontSize(12)
            .fontColor('#3a3a40')
            .width('100%')
            .padding(10)
            .borderRadius(10)
            .backgroundColor($r('app.color.panel'))
        }
      }

      // 编辑态：输入表单
      if (this.mailEdit) {
        TextInput({ text: this.mailAddress, placeholder: '邮箱地址，如 xxx@qq.com' })
          .height(40)
          .width('100%')
          .borderRadius(10)
          .onChange((v: string) => { this.mailAddress = v; })
        TextInput({ text: this.mailAuth, placeholder: '授权码（QQ/163 不是登录密码）' })
          .type(InputType.Password)
          .height(40)
          .width('100%')
          .borderRadius(10)
          .onChange((v: string) => { this.mailAuth = v; })
        Row({ space: 8 }) {
          Text('QQ / 163 / 复旦 / Gmail 可一键填服务器')
            .fontSize(11)
            .fontColor($r('app.color.secondary'))
            .layoutWeight(1)
          Button('自动填服务器')
            .height(32)
            .fontSize(12)
            .backgroundColor('#FBE9EC')
            .fontColor('#c8546a')
            .onClick(() => { this.applyMailPreset(); })
        }
        .width('100%')
        Row({ space: 8 }) {
          TextInput({ text: this.mailSmtpHost, placeholder: 'SMTP 服务器' })
            .layoutWeight(1)
            .height(40)
            .borderRadius(10)
            .onChange((v: string) => { this.mailSmtpHost = v; })
          TextInput({ text: this.mailSmtpPort, placeholder: '465' })
            .width(70)
            .height(40)
            .borderRadius(10)
            .onChange((v: string) => { this.mailSmtpPort = v; })
        }
        .width('100%')
        Row({ space: 8 }) {
          TextInput({ text: this.mailImapHost, placeholder: 'IMAP 服务器' })
            .layoutWeight(1)
            .height(40)
            .borderRadius(10)
            .onChange((v: string) => { this.mailImapHost = v; })
          TextInput({ text: this.mailImapPort, placeholder: '993' })
            .width(70)
            .height(40)
            .borderRadius(10)
            .onChange((v: string) => { this.mailImapPort = v; })
        }
        .width('100%')
        Row({ space: 8 }) {
          Button('保存邮箱')
            .layoutWeight(1)
            .height(38)
            .fontSize(12)
            .backgroundColor('#c8546a')
            .fontColor(Color.White)
            .onClick(() => { void this.saveMail(); })
          Button('取消')
            .layoutWeight(1)
            .height(38)
            .fontSize(12)
            .backgroundColor('#eeeeee')
            .fontColor($r('app.color.content'))
            .onClick(() => { this.mailEdit = false; })
        }
        .width('100%')
      }

      Text('写信请到首页左上角 ✉ 打开邮箱页（收件箱 / 发件箱 / 写信都在那里）')
        .fontSize(11)
        .fontColor($r('app.color.secondary'))
        .width('100%')
        .padding(10)
        .borderRadius(10)
        .backgroundColor($r('app.color.panel'))

    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  settingsMiniPage() {
    Column({ space: 12 }) {
      this.settingsHeader('小工具')

  Text('小工具（备忘 / 倒计时 / 闪卡）')
    .fontSize(13)
    .fontWeight(500)
    .width('100%')
  MemoEditor({ rows: this.memos, changed: () => { void this.reloadTools(); },
    remove: (id: number) => { this.deleteMemo(id); } })

  Row({ space: 8 }) {
    TextInput({ text: this.cdTitle, placeholder: '倒计时名称' })
      .layoutWeight(1)
      .height(40)
      .borderRadius(10)
      .onChange((v: string) => { this.cdTitle = v; })
    TextInput({ text: this.cdDate, placeholder: 'YYYY-MM-DD' })
      .width(120)
      .height(40)
      .borderRadius(10)
      .onChange((v: string) => { this.cdDate = v; })
    Button('加')
      .width(48)
      .height(40)
      .fontSize(13)
      .backgroundColor('#eeeeee')
      .fontColor($r('app.color.content'))
      .onClick(() => { void this.addCountdownQuick(); })
  }
  .width('100%')
  ForEach(this.countdowns, (item: CountdownItem, i: number) => {
    Text(`${item.date}  ${item.title}`)
      .fontSize(12)
      .fontColor('#3a3a40')
      .width('100%')
      .padding(8)
      .borderRadius(8)
      .backgroundColor($r('app.color.panel'))
      .onClick(() => { this.deleteCountdown(item.id); })
  }, (item: CountdownItem, i: number) => `${item.id}-${item.date}`)

  Row({ space: 8 }) {
    Text(`共 ${this.flashTotal} 张闪卡`)
      .fontSize(12)
      .fontColor($r('app.color.secondary'))
      .layoutWeight(1)
    Button('抽一张')
      .height(36)
      .fontSize(12)
      .backgroundColor('#eeeeee')
      .fontColor($r('app.color.content'))
      .onClick(() => { void this.nextFlashcard(); })
  }
  .width('100%')
  if (this.flashQ.length > 0) {
    Column({ space: 8 }) {
      Text(this.flashQ).fontSize(13).fontColor($r('app.color.content')).width('100%')
      if (this.flashReveal) {
        Text(this.flashA).fontSize(13).fontColor($r('app.color.secondary')).width('100%')
      } else {
        Button('显示答案')
          .height(34)
          .fontSize(12)
          .backgroundColor('#FBE9EC')
          .fontColor('#c8546a')
          .onClick(() => { this.flashReveal = true; })
      }
    }
    .width('100%')
    .padding(10)
    .borderRadius(10)
    .backgroundColor($r('app.color.panel'))
    .alignItems(HorizontalAlign.Start)
  }

    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  settingsNoticePage() {
    Column({ space: 12 }) {
      this.settingsHeader('公告')
      Button('刷新公告').fontSize(13).onClick(() => { void this.pullAnnouncements(); })
  if (this.notices.length > 0) {
    ForEach(this.notices, (notice: NoticeItem) => {
      Column({ space: 2 }) {
        Text(notice.title).fontSize(14).width('100%')
        Text(notice.body)
          .fontSize(12)
          .fontColor($r('app.color.secondary'))
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }
      .alignItems(HorizontalAlign.Start)
      .width('100%')
      .padding(10)
      .borderRadius(10)
      .backgroundColor($r('app.color.panel'))
    }, (notice: NoticeItem) => JSON.stringify(notice))
    }
  }
  .width('100%')
  .alignItems(HorizontalAlign.Start)
}

  /** 论文工具按钮（不走回调参数：按 feature 直接分派） */
  @Builder
  paperToolButton(label: string, feature: string) {
    Text(this.hasFeature(feature) ? label : label + '·需订阅')
      .fontSize(12)
      .fontColor(this.hasFeature(feature) ? '#1f2328' : '#b9bcc4')
      .layoutWeight(1)
      .height(34)
      .textAlign(TextAlign.Center)
      .borderRadius(10)
      .backgroundColor($r('app.color.surface'))
      .onClick(() => {
        if (!this.hasFeature(feature)) {
          this.message = label + '是订阅功能；现阶段服务器还没开放，上线后会按账号权益自动可用';
          return;
        }
        if (feature === 'paper_check') {
          void this.runCheck();
        } else if (feature === 'paper_beautify') {
          void this.runBeautify();
        } else {
          void this.runAiRate();
        }
      })
  }

  /** 论文工具：查重 / 美化 / AI 率（现阶段免费，但按 entitlement 显示，以后收费不用改客户端） */
  @Builder
  paperToolsRow() {
    Row({ space: 8 }) {
      this.paperToolButton('查重', 'paper_check')
      this.paperToolButton('美化', 'paper_beautify')
      this.paperToolButton('AI 率', 'ai_rate')
    }
    .width('100%')
  }

  @Builder
  literatureTab() {
    Column({ space: 10 }) {
      Row({ space: 8 }) {
        TextInput({ text: this.paperQuery, placeholder: '搜 arXiv，例如 cross-field MRI' })
          .layoutWeight(1)
          .height(40)
          .borderRadius(10)
          .onChange((value: string) => { this.paperQuery = value; })
        Button(this.paperBusy ? '…' : '检索')
          .height(40)
          .backgroundColor('#c8546a')
          .enabled(!this.paperBusy)
          .onClick(() => { void this.searchPapers(); })
        Button('综合检索').height(40).fontSize(12).enabled(!this.paperBusy && this.paperQuery.trim().length > 0)
          .onClick(() => { void this.searchAcrossSources(); })
      }
      .width('100%')

      Row({ space: 8 }) {
        Text('原文')
          .fontSize(13)
          .fontColor(this.paperToolMode === 'text' ? '#FFFFFF' : '#1f2328')
          .layoutWeight(1)
          .height(32)
          .textAlign(TextAlign.Center)
          .borderRadius(10)
          .backgroundColor(this.paperToolMode === 'text' ? '#c8546a' : '#F2F2F4')
          .onClick(() => { this.paperToolMode = 'text'; })
        Text('论文')
          .fontSize(13)
          .fontColor(this.paperToolMode === 'paper' ? '#FFFFFF' : '#1f2328')
          .layoutWeight(1)
          .height(32)
          .textAlign(TextAlign.Center)
          .borderRadius(10)
          .backgroundColor(this.paperToolMode === 'paper' ? '#c8546a' : '#F2F2F4')
          .onClick(() => { this.paperToolMode = 'paper'; })
      }
      .width('100%')

      if (this.paperToolMode === 'text') {
        TextInput({ text: this.paperTitle, placeholder: '标题（可空）' })
          .height(36)
          .fontSize(13)
          .width('100%')
          .borderRadius(10)
          .onChange((v: string) => { this.paperTitle = v; })
        TextArea({ text: this.paperText, placeholder: '粘贴论文正文（越长越准）' })
          .height(140)
          .fontSize(12)
          .width('100%')
          .borderRadius(10)
          .onChange((v: string) => { this.paperText = v; })
        this.paperToolsRow()
        if (this.paperToolResult.length > 0) {
          Text(this.paperToolResult)
            .fontSize(12)
            .fontColor('#3a3a40')
            .width('100%')
            .padding(10)
            .borderRadius(10)
            .backgroundColor($r('app.color.panel'))
            .copyOption(CopyOptions.LocalDevice)
        }
      }

      if (this.message.length > 0) {
        Text(this.message).fontSize(12).fontColor($r('app.color.secondary')).width('100%')
      }

      List({ space: 8 }) {
        ForEach(this.papers, (paper: PaperHit, i: number) => {
          ListItem() {
            Row({ space: 8 }) {
              Text(this.paperSel === i ? '●' : '○')
                .fontSize(18)
                .fontColor(this.paperSel === i ? '#c8546a' : '#C7C9CE')
                .width(30)
                .height(30)
                .textAlign(TextAlign.Center)
                .onClick(() => { this.paperSel = this.paperSel === i ? -1 : i; })
              Column({ space: 2 }) {
                Text(paper.title).fontSize(14).width('100%')
                Text(`${paper.year} · ${paper.authors}`)
                  .fontSize(12)
                  .fontColor($r('app.color.secondary'))
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .width('100%')
                Text(paper.summary)
                  .fontSize(12)
                  .fontColor('#5a5f68')
                  .maxLines(3)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .width('100%')
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start)
              .onClick(() => { this.openLink(paper.url); })
            }
            .width('100%')
            .padding(10)
            .borderRadius(10)
            .backgroundColor($r('app.color.panel'))
          }
        }, (paper: PaperHit, i: number) => `${paper.url}-${i}`)
      }
      .layoutWeight(1)
      .width('100%')
      .onReachEnd(() => { void this.loadMorePapers(); })

      if (this.paperSel >= 0) {
        Row({ space: 8 }) {
          this.paperAction('概要', () => { void this.paperSummaryAction(); })
          this.paperAction('流程图', () => { void this.paperFlowAction(); })
          this.paperAction('下载 PDF', () => { void this.paperDownloadAction(); })
          this.paperAction('加入文献库', () => { void this.paperAddAction(); })
        }
        .width('100%')
        Row({ space: 6 }) {
          this.paperAction('GB/T 引用', () => { this.showCitation('gbt'); })
          this.paperAction('APA 引用', () => { this.showCitation('apa'); })
          this.paperAction('导出 .enw', () => { void this.exportReference(); })
        }.width('100%')
        this.paperToolsRow()
      }
    }
    .padding(16)
    .width('100%')
    .height('100%')
  }

  @Builder
  paperAction(label: string, action: () => void) {
    Text(label)
      .fontSize(12)
      .fontColor($r('app.color.content'))
      .layoutWeight(1)
      .height(38)
      .textAlign(TextAlign.Center)
      .borderRadius(10)
      .backgroundColor($r('app.color.surface'))
      .onClick(action)
  }

  /** 新建 / 编辑日程的表单（底部升起的整页，照系统日历那个样式） */
  @Builder
  eventSheet() {
    Column({ space: 12 }) {
      Row({ space: 10 }) {
        Text('✕')
          .fontSize(16)
          .fontColor($r('app.color.content'))
          .width(36)
          .height(36)
          .textAlign(TextAlign.Center)
          .borderRadius(18)
          .backgroundColor('#F1F2F4')
          .onClick(() => { this.cancelEdit(); })
        Text(this.editEventId > 0 ? (this.editRepeat ? '编辑重复系列' : '编辑日程') : '新建日程')
          .fontSize(17)
          .fontWeight(600)
          .fontColor($r('app.color.content'))
          .layoutWeight(1)
          .textAlign(TextAlign.Center)
        Text('✓')
          .fontSize(18)
          .fontColor('#ffffff')
          .width(36)
          .height(36)
          .textAlign(TextAlign.Center)
          .borderRadius(18)
          .backgroundColor('#c8546a')
          .onClick(() => { void this.saveSheet(); })
      }
      .width('100%')

      Scroll() {
        Column({ space: 12 }) {
          Column() {
            TextInput({ text: this.editTitle, placeholder: '标题' })
              .height(52)
              .fontSize(15)
              .backgroundColor(Color.Transparent)
              .onChange((v: string) => { this.editTitle = v; })
            Divider().color('#EFEFF3').margin({ left: 12, right: 12 })
            TextInput({ text: this.editDesc, placeholder: '描述 / 地点' })
              .height(52)
              .fontSize(14)
              .backgroundColor(Color.Transparent)
              .onChange((v: string) => { this.editDesc = v; })
          }
          .width('100%')
          .borderRadius(16)
          .backgroundColor($r('app.color.surface'))

          Column() {
            Row({ space: 8 }) {
              Text('全天').fontSize(15).fontColor($r('app.color.content')).layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: this.editAllDay })
                .selectedColor('#c8546a')
                .onChange((v: boolean) => { this.editAllDay = v; })
            }
            .width('100%')
            .height(52)
            .padding({ left: 12, right: 12 })

            Divider().color('#EFEFF3').margin({ left: 12, right: 12 })
            Row({ space: 8 }) {
              Text('日期').fontSize(15).fontColor($r('app.color.content')).layoutWeight(1)
              Text(this.editDate).fontSize(13).fontColor($r('app.color.secondary'))
              Text('›').fontSize(16).fontColor('#C7C9CE')
            }
            .width('100%')
            .height(52)
            .padding({ left: 12, right: 12 })
            .onClick(() => { this.pickEditDate(); })

            if (!this.editAllDay) {
              Divider().color('#EFEFF3').margin({ left: 12, right: 12 })
              Row({ space: 8 }) {
                Text('开始').fontSize(15).fontColor($r('app.color.content')).layoutWeight(1)
                Text(this.editStart).fontSize(13).fontColor($r('app.color.secondary'))
                Text('›').fontSize(16).fontColor('#C7C9CE')
              }
              .width('100%')
              .height(52)
              .padding({ left: 12, right: 12 })
              .onClick(() => { this.pickTime(1); })

              Divider().color('#EFEFF3').margin({ left: 12, right: 12 })
              Row({ space: 8 }) {
                Text('结束').fontSize(15).fontColor($r('app.color.content')).layoutWeight(1)
                Text(this.editEnd).fontSize(13).fontColor($r('app.color.secondary'))
                Text('›').fontSize(16).fontColor('#C7C9CE')
              }
              .width('100%')
              .height(52)
              .padding({ left: 12, right: 12 })
              .onClick(() => { this.pickTime(2); })
            }
          }
          .width('100%')
          .borderRadius(16)
          .backgroundColor($r('app.color.surface'))

          Column() {
            Row({ space: 8 }) {
              Text('提醒').fontSize(15).fontColor($r('app.color.content')).layoutWeight(1)
              Text(this.remindTextOf(this.editRemind)).fontSize(13).fontColor($r('app.color.secondary'))
              Text('›').fontSize(16).fontColor('#C7C9CE')
            }
            .width('100%')
            .height(52)
            .padding({ left: 12, right: 12 })
            .bindMenu(this.remindMenu)
            Row({ space: 8 }) {
              Text('颜色').fontSize(15).fontColor($r('app.color.content')).layoutWeight(1)
              ForEach(['', '#3f9e6a', '#3b82f6', '#f59e0b', '#9269b4'], (color: string) => {
                Circle().width(23).height(23).fill(color || '#c8546a')
                  .border({ width: this.editColor === color ? 2 : 0, color: '#1f2328' })
                  .onClick(() => { this.editColor = color; })
              }, (color: string) => color)
            }.width('100%').height(52).padding({ left: 12, right: 12 })
            Divider().color('#EFEFF3').margin({ left: 12, right: 12 })
            Row({ space: 8 }) {
              Text('重复').fontSize(15).fontColor($r('app.color.content')).layoutWeight(1)
              Select([{ value: '不重复' }, { value: '每天' }, { value: '每周' }, { value: '每月' }, { value: '每年' }])
                .value(this.repeatLabels[this.editRepeat] || '不重复')
                .onSelect((index: number) => { this.editRepeat = ['', 'daily', 'weekly', 'monthly', 'yearly'][index]; })
            }
            .width('100%')
            .height(52)
            .padding({ left: 12, right: 12 })
            if (this.editRepeat) {
              Row({ space: 8 }) {
                Text('重复截止').fontSize(15).layoutWeight(1)
                Button(this.editUntil || '不限日期').height(32).fontSize(12).onClick(() => { this.pickEditDate(true); })
                if (this.editUntil) {
                  Button('清除').height(32).fontSize(12).onClick(() => { this.editUntil = ''; })
                }
              }.width('100%').height(52).padding({ left: 12, right: 12 })
            }
          }
          .width('100%')
          .borderRadius(16)
          .backgroundColor($r('app.color.surface'))

          if (this.editEventId > 0) {
            Button('删除日程')
              .height(46)
              .width('100%')
              .backgroundColor($r('app.color.surface'))
              .fontColor('#c8546a')
              .fontSize(15)
              .onClick(() => { void this.deleteEditEvent(); })
          }
        }
        .width('100%')
        .padding({ bottom: 20 })
      }
      .layoutWeight(1)
      .width('100%')
      .scrollBar(BarState.Off)
      .align(Alignment.TopStart)
    }
    .padding(16)
    .width('100%')
    .height('100%')
    .backgroundColor('#F2F3F5')
  }

  /** 日历页 ⋯ 菜单 */
  @Builder
  calMenu() {
    Column({ space: 2 }) {
      Row() {
        Text('回到今天').fontSize(13).fontColor($r('app.color.content'))
      }
      .width(180)
      .padding({ left: 12, right: 12, top: 10, bottom: 10 })
      .borderRadius(8)
      .onClick(() => { this.jumpToday(); })
      Row() {
        Text('导入手机日历').fontSize(13).fontColor($r('app.color.content'))
      }
      .width(180)
      .padding({ left: 12, right: 12, top: 10, bottom: 10 })
      .borderRadius(8)
      .onClick(() => { void this.importCalendar(); })
      Row() {
        Text('导入电脑数据包').fontSize(13).fontColor($r('app.color.content'))
      }
      .width(180)
      .padding({ left: 12, right: 12, top: 10, bottom: 10 })
      .borderRadius(8)
      .onClick(() => { void this.importComputer(); })
      Row() { Text('导出 .dlpk 数据包').fontSize(13).fontColor($r('app.color.content')) }
        .width(180).padding({ left: 12, right: 12, top: 10, bottom: 10 })
        .onClick(() => { void this.exportBackup(); })
      Row() {
        Text('导入 .ics / .vcs 日历').fontSize(13).fontColor($r('app.color.content'))
      }
      .width(180)
      .padding({ left: 12, right: 12, top: 10, bottom: 10 })
      .borderRadius(8)
      .onClick(() => { void this.importIcs(); })
      Row() {
        Text('导出当天到系统日历').fontSize(13).fontColor($r('app.color.content'))
      }
      .width(180)
      .padding({ left: 12, right: 12, top: 10, bottom: 10 })
      .borderRadius(8)
      .onClick(() => { void this.exportDayCalendar(); })
    }
    .width(180)
    .padding(6)
    .borderRadius(14)
    .backgroundColor($r('app.color.surface'))
    .shadow({ radius: 18, color: '#1F2A2A40', offsetY: 6 })
  }

  @Builder
  calendarTab() {
    Column({ space: 10 }) {
      // 顶栏：菜单 / 大月份 / 新增 / 更多
      Row({ space: 10 }) {
        Text('☰')
          .fontSize(18)
          .fontColor($r('app.color.content'))
          .width(38)
          .height(38)
          .textAlign(TextAlign.Center)
          .borderRadius(19)
          .backgroundColor($r('app.color.surface'))
          .onClick(() => { this.jumpToday(); })
        Row({ space: 6 }) {
          Text(`${parseInt(this.month.slice(5, 7), 10)} 月`)
            .fontSize(28)
            .fontWeight(700)
            .fontColor($r('app.color.content'))
          Text(this.month.slice(0, 4))
            .fontSize(12)
            .fontColor($r('app.color.secondary'))
          Text('‹')
            .fontSize(16)
            .fontColor($r('app.color.secondary'))
            .padding({ left: 6, right: 2 })
            .onClick(() => { this.shiftMonth(-1); })
          Text('›')
            .fontSize(16)
            .fontColor($r('app.color.secondary'))
            .padding({ left: 2, right: 2 })
            .onClick(() => { this.shiftMonth(1); })
        }
        .layoutWeight(1)
        .alignItems(VerticalAlign.Bottom)
        Text('＋')
          .fontSize(22)
          .fontColor($r('app.color.content'))
          .width(38)
          .height(38)
          .textAlign(TextAlign.Center)
          .borderRadius(19)
          .backgroundColor($r('app.color.surface'))
          .onClick(() => { this.openNewSheet(); })
        Text('⋯')
          .fontSize(20)
          .fontColor($r('app.color.content'))
          .width(38)
          .height(38)
          .textAlign(TextAlign.Center)
          .borderRadius(19)
          .backgroundColor($r('app.color.surface'))
          .bindMenu(this.calMenu)
      }
      .width('100%')

      Row({ space: 8 }) {
        Button(this.showingWeek ? '切换到月视图' : '切换到周视图').height(32).fontSize(12)
          .onClick(() => {
            this.showingWeek = !this.showingWeek;
            if (this.showingWeek && this.selDate.slice(0, 7) !== this.month) {
              void this.selectDay(this.month + '-01');
            } else {
              void this.reloadMonth();
            }
          })
        if (this.showingWeek) {
          Text(`第 ${isoWeek(this.selDate || this.today)} 自然周`).fontSize(12)
        }
      }.width('100%')
      Row() {
        ForEach(this.showingWeek ? ['一', '二', '三', '四', '五', '六', '日'] : ['日', '一', '二', '三', '四', '五', '六'], (weekday: string) => {
          Text(weekday)
            .fontSize(11)
            .fontColor($r('app.color.secondary'))
            .textAlign(TextAlign.Center)
            .layoutWeight(1)
        }, (weekday: string) => weekday)
      }
      .width('100%')

      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(this.weekCells(), (cell: DayCell) => {
          Column({ space: 2 }) {
            Text(cell.day > 0 ? `${cell.day}` : '')
              .fontSize(16)
              .fontWeight(cell.today || this.selDate === cell.date ? 600 : 400)
              .fontColor(this.selDate === cell.date && cell.day > 0
                ? '#FFFFFF'
                : (cell.today ? '#c8546a' : (cell.inMonth ? '#1f2328' : '#C7C9CE')))
              .width(34)
              .height(34)
              .textAlign(TextAlign.Center)
              .borderRadius(17)
              .backgroundColor(this.selDate === cell.date && cell.day > 0 ? '#c8546a' : Color.Transparent)
            Circle()
              .width(4)
              .height(4)
              .fill(cell.count > 0 ? '#c8546a' : Color.Transparent)
          }
          .width('14.28%')
          .height(52)
          .justifyContent(FlexAlign.Center)
          .alignItems(HorizontalAlign.Center)
          .onClick(() => { this.selectDay(cell.date); })
        }, (cell: DayCell, index: number) => `${index}-${cell.date}-${cell.count}-${this.selDate}`)
      }
      .width('100%')
      .gesture(PanGesture({ direction: PanDirection.Horizontal, distance: 36 })
        .onActionEnd((event: GestureEvent) => {
          if (this.showingWeek) this.shiftMonth(event.offsetX < 0 ? 1 : -1);
        }))

      // 选中这天：大标题 + 日程卡片
      Scroll() {
        Column({ space: 10 }) {
          Row({ space: 8 }) {
            Text(this.selDate === Db.today() ? '今天' : this.dayLabel())
              .fontSize(18)
              .fontWeight(700)
              .fontColor($r('app.color.content'))
            Text(this.dayRows.length > 0 ? `${this.dayRows.length} 条` : '没有日程')
              .fontSize(12)
              .fontColor($r('app.color.secondary'))
          }
          .width('100%')

          if (this.dayRows.length === 0) {
            Column() {
              Text('这天还没有日程').fontSize(13).fontColor($r('app.color.secondary'))
            }
            .width('100%')
            .padding(24)
            .borderRadius(16)
            .backgroundColor($r('app.color.surface'))
          }
          ForEach(this.dayRows, (row: EventRow) => {
            Row({ space: 10 }) {
              Row().width(4).height(32).borderRadius(2).backgroundColor(row.color || '#c8546a')
              Column({ space: 3 }) {
                Text(row.start_time.length > 0 ? row.start_time : '全天')
                  .fontSize(12)
                  .fontColor(row.done ? '#C3C5CB' : '#5c6270')
                if (row.end_time.length > 0) {
                  Text(row.end_time).fontSize(11).fontColor(row.done ? '#D0D2D7' : '#9a9aa2')
                }
              }
              .width(46)
              .alignItems(HorizontalAlign.Start)

              Column({ space: 3 }) {
                Row({ space: 6 }) {
                  Text(row.title)
                    .fontSize(15)
                    .fontWeight(500)
                    .fontColor(row.done ? '#B9BCC4' : '#1f2328')
                    .layoutWeight(1)
                  if (this.isConflict(row)) {
                    Text('冲突')
                      .fontSize(10)
                      .fontColor('#c8546a')
                      .backgroundColor('#FBE9EC')
                      .borderRadius(6)
                      .padding({ left: 5, right: 5, top: 1, bottom: 1 })
                  }
                }
                .width('100%')
                if (row.description.length > 0) {
                  Text(row.description)
                    .fontSize(12)
                    .fontColor(row.done ? '#C9CBD1' : '#9a9aa2')
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .width('100%')
                }
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start)
            }
            .width('100%')
            .padding(14)
            .borderRadius(16)
            .backgroundColor($r('app.color.surface'))
            .shadow({ radius: 10, color: '#0D2A2A40', offsetY: 2 })
            .onClick(() => { this.openEditSheet(row); })
          }, (row: EventRow) => JSON.stringify(row))

          ForEach(this.classDayRows, (row: ClassEventRow) => {
            Row({ space: 10 }) {
              Column({ space: 3 }) {
                Text(row.startTime.length > 0 ? row.startTime : '全天')
                  .fontSize(12)
                  .fontColor($r('app.color.secondary'))
                if (row.endTime.length > 0) {
                  Text(row.endTime).fontSize(11).fontColor($r('app.color.secondary'))
                }
              }
              .width(46)
              .alignItems(HorizontalAlign.Start)
              Column({ space: 3 }) {
                Row({ space: 6 }) {
                  Text(row.title)
                    .fontSize(15)
                    .fontWeight(500)
                    .fontColor($r('app.color.content'))
                    .layoutWeight(1)
                  Text('班级')
                    .fontSize(10)
                    .fontColor('#3b82f6')
                    .backgroundColor('#E8F0FE')
                    .borderRadius(6)
                    .padding({ left: 5, right: 5, top: 1, bottom: 1 })
                }
                .width('100%')
                if (row.description.length > 0) {
                  Text(row.description)
                    .fontSize(12)
                    .fontColor($r('app.color.secondary'))
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .width('100%')
                }
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start)
            }
            .width('100%')
            .padding(14)
            .borderRadius(16)
            .backgroundColor('#F4F7FF')
            .onClick(() => {
              if (this.classRole === 'admin') {
                this.editClassEvent(row);
              }
            })
          }, (row: ClassEventRow) => `c-${row.uid}-${row.title}`)

          Row({ space: 8 }) {
            Text('＋ 新建日程')
              .fontSize(14)
              .fontColor('#c8546a')
          }
          .width('100%')
          .padding(14)
          .borderRadius(16)
          .backgroundColor($r('app.color.surface'))
          .onClick(() => { this.openNewSheet(); })

          if (this.message.length > 0) {
            Text(this.message).fontSize(12).fontColor('#c8546a').width('100%')
          }
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .padding({ bottom: 12 })
      }
      .layoutWeight(1)
      .width('100%')
      .scrollBar(BarState.Off)
      .align(Alignment.TopStart)
    }
    .padding({ left: 16, right: 16, top: 12 })
    .width('100%')
    .height('100%')
    .backgroundColor('#F2F3F5')
  }

  @Builder
  activeEventSheet() {
    if (this.editingClassEvent) {
      this.classEventSheet()
    } else {
      this.eventSheet()
    }
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      Tabs({ controller: this.tabsController }) {
      TabContent() { this.todayTab() }.tabBar('首页')
      TabContent() { this.calendarTab() }.tabBar('日历')
      TabContent() { this.literatureTab() }.tabBar('文献')
      TabContent() { this.chatTab() }.tabBar('梅子')
      TabContent() { this.meTab() }.tabBar('我的')
    }
    .onChange((index: number) => {
      // 提示是三个标签页共用的：切页时清掉，免得「登录失败」跑到「今日」上
      this.message = '';
      if (index === 1) {
        this.reloadMonth();
        this.reloadDay();
      }
    })
    .barPosition(BarPosition.End)
    .backgroundColor($r('app.color.surface'))
    .width('100%')
    .height('100%')

      // 左侧抽屉（历史会话 / 记忆），右边是半透明遮罩，点一下关掉
      if (this.drawer !== 'none') {
        Row() {
          this.drawerPanel()
          Column()
            .layoutWeight(1)
            .height('100%')
            .backgroundColor('#66000000')
            .onClick(() => { this.closeDrawer(); })
        }
        .width('100%')
        .height('100%')
      }

      if (this.mailOpen) {
        this.mailPage()
      }
      if (this.focusOpen) {
        Column({ space: 22 }) {
          Text('专注时间').fontSize(22).fontWeight(500)
          Text(this.pomoText()).fontSize(64).fontWeight(700)
          if (this.focusHint) { Text(this.focusHint).fontSize(13) }
          Button('返回首页').onClick(() => { this.focusOpen = false; })
          Button('结束专注').enabled(!this.focusBusy).onClick(() => { void this.stopPomodoro(); })
        }.width('100%').height('100%').justifyContent(FlexAlign.Center).padding(24).backgroundColor('#FAF7F5')
      }
      if (this.sportOpen) {
        SportScorePanel({
          onClose: () => { this.sportOpen = false; },
          onResult: (count: number): Promise<void> => this.saveSport(count),
          onStatus: (status: string): void => { this.sportStatus = status; }
        })
      }
    }
    .width('100%')
    .height('100%')
    .bindSheet($$this.sheetOpen, this.activeEventSheet, {
      height: this.editingClassEvent ? SheetSize.MEDIUM : SheetSize.LARGE,
      dragBar: false,
      showClose: false,
    })
  }
}
