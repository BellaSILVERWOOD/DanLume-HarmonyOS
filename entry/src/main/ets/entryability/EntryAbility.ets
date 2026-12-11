import UIAbility from '@ohos.app.ability.UIAbility';
import AbilityConstant from '@ohos.app.ability.AbilityConstant';
import Want from '@ohos.app.ability.Want';
import window from '@ohos.window';
import { Db } from '../common/Db';
import { applyTheme } from '../common/Theme';

export default class EntryAbility extends UIAbility {
  private dbReady: Promise<void> = Promise.resolve();
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    // 建库建表（relationalStore 要在 UIAbility 的 context 上拿）
    this.dbReady = Db.init(this.context).then(async () => {
      try { applyTheme(this.context, await Db.getSetting('ui_theme', 'system')); }
      catch (_) { console.warn('[DanLume] 无法恢复外观设置'); }
    });
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    this.dbReady.then(() => windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        console.error(`[DanLume] 加载首页失败：${err.message}`);
        return;
      }
      console.info('[DanLume] 首页已加载');
    })).catch((err: Error) => { console.error(`[DanLume] 首页初始化失败：${err.message}`); });
  }

  onDestroy(): void {
    console.info('[DanLume] 退出');
  }
}
