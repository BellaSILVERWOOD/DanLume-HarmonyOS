import { webview } from '@kit.ArkWeb';
import { Api } from '../common/Api';

@Component
export struct FormulaPanel {
  private controller: webview.WebviewController = new webview.WebviewController();
  private ready: boolean = false;
  @State source: string = '';
  @State prompt: string = '';
  @State busy: boolean = false;
  @State message: string = '';

  private update(source: string): void {
    this.source = source;
    if (this.ready) {
      this.controller.runJavaScript('renderFormula(' + JSON.stringify(source) + ')')
        .catch(() => { this.message = '预览暂时不可用'; });
    }
  }

  private async convert(): Promise<void> {
    if (this.busy || !this.prompt.trim()) return;
    this.busy = true;
    this.message = '';
    const original = this.source;
    try {
      const result = (await Api.chatOnce('将描述转为一条可由 KaTeX 渲染的 LaTeX 数学表达式。仅输出表达式，不加代码围栏或美元符号。', this.prompt))
        .trim().replace(/^```(?:latex|tex)?\s*/i, '').replace(/\s*```$/, '').replace(/^\$\$?([\s\S]*?)\$\$?$/, '$1');
      if (this.source !== original) {
        this.message = '公式已在生成期间改动，请重新转换。';
      } else if (!result || result === '（模型没有返回内容）') {
        this.message = '模型没有返回公式。';
      } else {
        this.update(result);
      }
    } catch (err) {
      this.message = `转换失败：${err.message}`;
    } finally {
      this.busy = false;
    }
  }

  build() {
    Column({ space: 10 }) {
      Text('LaTeX 源码').width('100%').fontWeight(FontWeight.Medium)
      TextArea({ text: this.source, placeholder: '输入公式，例如 x^2 + y^2 = r^2' })
        .height(100).onChange((value: string) => this.update(value))
      Row({ space: 8 }) {
        Button('插入矩阵').onClick(() => this.update(this.source + '\\begin{bmatrix}a & b \\\\ c & d\\end{bmatrix}'))
        Button('插入行列式').onClick(() => this.update(this.source + '\\begin{vmatrix}a & b \\\\ c & d\\end{vmatrix}'))
      }.width('100%')
      Web({ src: $rawfile('formula/index.html'), controller: this.controller })
        .width('100%').height(130).javaScriptAccess(true)
        .onPageEnd(() => { this.ready = true; this.update(this.source); })
      TextInput({ text: this.prompt, placeholder: '用文字描述想写的公式' })
        .onChange((value: string) => { this.prompt = value; })
      Button(this.busy ? '生成中…' : 'AI 转公式').enabled(!this.busy && this.prompt.trim().length > 0)
        .onClick(() => { void this.convert(); })
      if (this.message) { Text(this.message).width('100%').fontSize(13) }
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}
