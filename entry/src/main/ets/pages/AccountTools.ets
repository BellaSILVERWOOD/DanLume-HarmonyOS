import { Api } from '../common/Api';

interface RegisterRequest {
  username: string;
  email: string;
  password: string;
  code: string;
  invite_code: string;
  device_fingerprint: string;
  device_name: string;
  platform: string;
}

interface DeviceRow {
  id: number;
  name: string;
  platform: string;
  last_seen_at: string;
  is_current: boolean;
}

@Component
export struct AccountTools {
  @Prop signedIn: boolean = false;
  @State mode: string = '';
  @State email: string = '';
  @State username: string = '';
  @State password: string = '';
  @State code: string = '';
  @State invite: string = '';
  @State registerMode: string = '';
  @State needsCode: boolean = true;
  @State busy: boolean = false;
  @State message: string = '';
  @State devices: DeviceRow[] = [];

  async open(mode: string): Promise<void> {
    if (this.busy) return;
    this.mode = this.mode === mode ? '' : mode;
    this.message = '';
    this.password = ''; this.code = ''; this.invite = '';
    if (this.mode === 'devices') { await this.loadDevices(); return; }
    if (this.mode !== 'register') return;
    this.busy = true;
    this.registerMode = '';
    try {
      const policy = await Api.getJson(`${await Api.serverUrl()}/api/v1/register/policy`, false);
      this.registerMode = policy['maintenance'] === true ? 'closed' : String(policy['register_mode'] ?? 'closed');
      this.needsCode = policy['require_email_code'] === true;
      if (this.registerMode === 'closed') this.message = '服务器当前暂停注册。';
    } catch (err) { this.message = `读取注册政策失败：${err.message}`; }
    finally { this.busy = false; }
  }

  async requestCode(): Promise<void> {
    if (!this.email.trim() || this.busy) return;
    this.busy = true;
    try {
      const base = await Api.serverUrl();
      const purpose = this.mode === 'register' ? 'register' : 'password';
      const body: Record<string, string> = { 'email': this.email.trim() };
      await Api.postJson(`${base}/api/v1/${purpose}/request-code`, JSON.stringify(body), '');
      this.message = '请求已提交，请查看邮箱中的验证码。';
    } catch (err) { this.message = `请求失败：${err.message}`; }
    finally { this.busy = false; }
  }

  async submit(): Promise<void> {
    if (this.busy) return;
    this.busy = true;
    try {
      const base = await Api.serverUrl();
      if (this.mode === 'register') {
        const body: RegisterRequest = { username: this.username.trim(), email: this.email.trim(),
          password: this.password, code: this.code.trim(), invite_code: this.invite.trim(),
          device_fingerprint: await Api.fingerprint(), device_name: 'HarmonyOS 手机', platform: 'harmony' };
        await Api.postJson(`${base}/api/v1/register`, JSON.stringify(body), '');
        this.message = '注册成功，可以使用新账号登录。';
      } else {
        const body: Record<string, string> = { 'email': this.email.trim(), 'code': this.code.trim(), 'password': this.password };
        await Api.postJson(`${base}/api/v1/password/reset`, JSON.stringify(body), '');
        this.message = '密码已重置，请使用新密码登录。';
      }
      this.mode = ''; this.password = ''; this.code = ''; this.invite = '';
    } catch (err) { this.message = String(err.message); }
    finally { this.busy = false; }
  }

  async refreshDevices(): Promise<void> {
    const url = `${await Api.serverUrl()}/api/v1/devices?device_fingerprint=${encodeURIComponent(await Api.fingerprint())}`;
    const result = await Api.getJson(url, true);
    this.devices = (result['devices'] as DeviceRow[]) ?? [];
    this.message = `已用设备 ${this.devices.length} / ${result['device_limit'] ?? '—'}`;
  }

  async loadDevices(): Promise<void> {
    this.busy = true;
    try { await this.refreshDevices(); }
    catch (err) { this.message = `读取设备失败：${err.message}`; }
    finally { this.busy = false; }
  }

  async removeDevice(item: DeviceRow): Promise<void> {
    if (item.is_current || this.busy) return;
    this.busy = true;
    try {
      const body: Record<string, number> = { 'device_id': item.id };
      await Api.postJson(`${await Api.serverUrl()}/api/v1/devices/kick`, JSON.stringify(body), await Api.token());
      await this.refreshDevices();
    } catch (err) { this.message = `设备操作失败：${err.message}`; }
    finally { this.busy = false; }
  }

  build() {
    Column({ space: 8 }) {
      if (this.signedIn) {
        Button(this.mode === 'devices' ? '收起设备列表' : '管理登录设备').enabled(!this.busy)
          .onClick(() => { void this.open('devices'); })
        if (this.mode === 'devices') {
          ForEach(this.devices, (item: DeviceRow) => {
            Row({ space: 8 }) {
              Column() {
                Text(`${item.name || item.platform}${item.is_current ? '（本机）' : ''}`).fontSize(14)
                Text(item.last_seen_at).fontSize(12)
              }.alignItems(HorizontalAlign.Start).layoutWeight(1)
              if (!item.is_current) {
                Button('移除').enabled(!this.busy).onClick(() => {
                  AlertDialog.show({ title: '移除登录设备', message: `从账号设备列表移除“${item.name || item.platform}”？`,
                    primaryButton: { value: '取消', action: () => {} },
                    secondaryButton: { value: '移除', action: () => { void this.removeDevice(item); } } });
                })
              }
            }.width('100%')
          }, (item: DeviceRow) => String(item.id))
        }
      } else {
        Row({ space: 8 }) {
          Button('注册账号').enabled(!this.busy).onClick(() => { void this.open('register'); })
          Button('找回密码').enabled(!this.busy).onClick(() => { void this.open('reset'); })
        }
        if (this.mode === 'reset' || (this.mode === 'register' && (this.registerMode === 'invite' || this.registerMode === 'open'))) {
          if (this.mode === 'register') {
            TextInput({ text: this.username, placeholder: '用户名' }).onChange((s: string) => { this.username = s; })
            if (this.registerMode === 'invite') {
              TextInput({ text: this.invite, placeholder: '邀请码' }).onChange((s: string) => { this.invite = s; })
            }
          }
          TextInput({ text: this.email, placeholder: '注册邮箱' }).onChange((s: string) => { this.email = s; })
          if (this.mode === 'reset' || this.needsCode) {
            Row({ space: 8 }) {
              TextInput({ text: this.code, placeholder: '邮箱验证码' }).layoutWeight(1).onChange((s: string) => { this.code = s; })
              Button('获取验证码').enabled(!this.busy && this.email.trim().length > 0).onClick(() => { void this.requestCode(); })
            }
          }
          TextInput({ text: this.password, placeholder: '新密码' }).type(InputType.Password)
            .onChange((s: string) => { this.password = s; })
          Button(this.mode === 'register' ? '确认注册' : '重置密码')
            .enabled(!this.busy && this.email.trim().length > 0 && this.password.length > 0
              && (this.mode !== 'register' || this.username.trim().length > 0)
              && (this.mode === 'register' && !this.needsCode || this.code.trim().length > 0))
            .onClick(() => { void this.submit(); })
        }
      }
      if (this.message) { Text(this.message).fontSize(13) }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}
