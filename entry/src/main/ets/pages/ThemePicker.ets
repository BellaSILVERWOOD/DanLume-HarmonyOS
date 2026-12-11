import common from '@ohos.app.ability.common';
import { Db } from '../common/Db';
import { applyTheme } from '../common/Theme';

@Component
export struct ThemePicker {
  @State choice: string = 'system';
  @State error: string = '';

  aboutToAppear(): void {
    Db.getSetting('ui_theme', 'system').then((value: string) => { this.choice = value; });
  }

  private async choose(value: string): Promise<void> {
    try {
      await Db.setSetting('ui_theme', value);
      applyTheme(getContext(this) as common.UIAbilityContext, value);
      this.choice = value;
      this.error = '';
    } catch (_) { this.error = '切换失败，请重试'; }
  }

  build() {
    Column({ space: 4 }) {
      Row({ space: 8 }) {
        Text('外观').fontSize(14).fontColor($r('app.color.content')).layoutWeight(1)
        ForEach(['system', 'light', 'dark'], (value: string) => {
          Button(value === 'dark' ? '深色' : value === 'light' ? '浅色' : '跟随系统')
            .fontSize(12).fontColor(this.choice === value ? Color.White : $r('app.color.content'))
            .backgroundColor(this.choice === value ? '#5551A7' : $r('app.color.panel'))
            .onClick(() => { this.choose(value); })
        }, (value: string) => value)
      }.width('100%')
      if (this.error.length > 0) { Text(this.error).fontSize(12) }
    }.width('100%')
  }
}
