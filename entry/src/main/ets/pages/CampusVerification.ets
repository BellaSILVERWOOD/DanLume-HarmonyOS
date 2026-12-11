import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { Api } from '../common/Api';

const LABELS: Record<string, string> = {
  'fudan': '复旦邮箱，已通过认证',
  'verified': '已通过审核',
  'pending': '已提交，等待管理员审核',
  'rejected': '未通过审核，可以重新提交',
  'none': '未认证'
};

interface VerifyBody {
  school: string;
  image_path: string;
}

export function verificationStatus(data: Record<string, Object>): string {
  const status = String(data['campus_status'] ?? '');
  const submission = data['verification'] as Record<string, Object> | null;
  if (status === 'pending' && submission?.['status'] !== 'pending') return 'none';
  return status;
}

@Component
export struct CampusVerification {
  @Prop school: string;
  @State status: string = '';
  @State busy: boolean = false;
  @State uri: string = '';
  @State message: string = '';
  @State schoolName: string = '';
  private uploaded: string = '';

  aboutToAppear(): void {
    this.schoolName = this.school;
    void this.refresh();
  }

  async refresh(): Promise<void> {
    if (this.busy) return;
    this.busy = true;
    try {
      const res = await Api.getJson(`${await Api.serverUrl()}/api/v1/campus/me`, true);
      this.status = verificationStatus(res);
      this.message = LABELS[this.status] ? '' : '服务器返回了未知认证状态';
    } catch (err) {
      this.status = '';
      this.message = `读取认证状态失败：${err.message}`;
    } finally {
      this.busy = false;
    }
  }

  async pick(): Promise<void> {
    if (this.busy) return;
    this.busy = true;
    try {
      const opts = new photoAccessHelper.PhotoSelectOptions();
      opts.MIMEType = photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE;
      opts.maxSelectNumber = 1;
      const res = await new photoAccessHelper.PhotoViewPicker().select(opts);
      if (res.photoUris.length > 0) {
        this.uri = res.photoUris[0];
        this.uploaded = '';
        this.message = '';
      }
    } catch (err) {
      this.message = '未能选择图片，可重新选择';
    } finally {
      this.busy = false;
    }
  }

  async readPhoto(): Promise<ArrayBuffer> {
    const file = await fs.open(this.uri, fs.OpenMode.READ_ONLY);
    try {
      const size = (await fs.stat(file.fd)).size;
      if (size === 0 || size > 5 * 1024 * 1024) throw new Error('请选择 5 MB 以内的非空图片');
      const bytes = new ArrayBuffer(size);
      if (await fs.read(file.fd, bytes) !== size) throw new Error('图片读取不完整，请重新选择');
      return bytes;
    } finally {
      await fs.close(file);
    }
  }

  async submit(): Promise<void> {
    if (this.busy || !this.uri || (this.status !== 'none' && this.status !== 'rejected')) return;
    this.busy = true;
    try {
      const base = await Api.serverUrl();
      const token = await Api.token();
      if (!token) throw new Error('请先登录');
      // 若上次提交中断，先核对状态；同一页面重试时复用已上传的照片。
      if (this.uploaded) {
        const current = await Api.getJson(`${base}/api/v1/campus/me`, true);
        this.status = verificationStatus(current);
        if (this.status !== 'none' && this.status !== 'rejected') {
          this.message = LABELS[this.status] ?? '请刷新认证状态';
          return;
        }
      } else {
        this.uploaded = await Api.uploadCampusProof(base, token, await this.readPhoto());
      }
      const body: VerifyBody = { school: this.schoolName.trim(), image_path: this.uploaded };
      const res = await Api.postJson(`${base}/api/v1/campus/verify`, JSON.stringify(body), token);
      if (res['ok'] !== true) throw new Error(String(res['message'] ?? '提交失败'));
      this.status = String(res['campus_status'] ?? '');
      this.uri = '';
      this.uploaded = '';
      this.message = String(res['message'] ?? '已提交');
    } catch (err) {
      this.message = `提交失败：${err.message}`;
    } finally {
      this.busy = false;
    }
  }

  build() {
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        Text('学生认证').fontSize(15).fontWeight(500).layoutWeight(1)
        Button('刷新状态').fontSize(12).height(30).enabled(!this.busy)
          .onClick(() => { void this.refresh(); })
      }.width('100%')
      if (LABELS[this.status]) {
        Text(LABELS[this.status]).fontSize(13)
      }
      if (this.status === 'none' || this.status === 'rejected') {
        TextInput({ text: this.schoolName, placeholder: '学校名称' }).maxLength(64).enabled(!this.busy)
          .onChange((value: string) => { this.schoolName = value; })
        Text('请选择校园卡或录取通知书照片。支持 PNG、JPG、WebP，最大 5 MB。').fontSize(12)
        Row({ space: 8 }) {
          Button(this.uri ? '重新选图' : '选择照片').fontSize(13).enabled(!this.busy)
            .onClick(() => { void this.pick(); })
          Button('提交审核').fontSize(13).enabled(this.uri.length > 0 && !this.busy)
            .onClick(() => { void this.submit(); })
        }
      }
      if (this.message) {
        Text(this.message).fontSize(12)
      }
    }.width('100%').alignItems(HorizontalAlign.Start).padding(10).borderRadius(12).backgroundColor($r('app.color.panel'))
  }
}
