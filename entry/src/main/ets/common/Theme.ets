import common from '@ohos.app.ability.common';
import ConfigurationConstant from '@ohos.app.ability.ConfigurationConstant';

export function applyTheme(context: common.UIAbilityContext, choice: string): void {
  const mode = choice === 'dark' ? ConfigurationConstant.ColorMode.COLOR_MODE_DARK :
    choice === 'light' ? ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT :
      ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET;
  context.getApplicationContext().setColorMode(mode);
}
