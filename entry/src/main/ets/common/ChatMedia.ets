import { image } from '@kit.ImageKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { textToSpeech } from '@kit.CoreSpeechKit';
import buffer from '@ohos.buffer';

export async function imageForChat(uri: string): Promise<string> {
  const file = await fs.open(uri, fs.OpenMode.READ_ONLY);
  let source: image.ImageSource | null = null;
  let pixels: image.PixelMap | null = null;
  let packer: image.ImagePacker | null = null;
  try {
    source = image.createImageSource(file.fd);
    const size = (await source.getImageInfo()).size;
    const scale = Math.min(1, 1536 / Math.max(size.width, size.height));
    pixels = await source.createPixelMap({ desiredSize: {
      width: Math.max(1, Math.round(size.width * scale)), height: Math.max(1, Math.round(size.height * scale))
    } });
    packer = image.createImagePacker();
    const data = await packer.packing(pixels, { format: 'image/jpeg', quality: 88 });
    return 'data:image/jpeg;base64,' + buffer.from(data).toString('base64');
  } finally {
    if (packer) await packer.release();
    if (pixels) await pixels.release();
    if (source) await source.release();
    await fs.close(file);
  }
}

export class AnswerReader {
  private engine: textToSpeech.TextToSpeechEngine | null = null;
  private epoch: number = 0;

  stop(): void {
    this.epoch++;
    const engine = this.engine;
    this.engine = null;
    if (engine) {
      try { engine.stop(); } finally { engine.shutdown(); }
    }
  }

  async read(text: string, finished: (error: string) => void): Promise<void> {
    this.stop();
    const epoch = this.epoch;
    try {
      const engine = await textToSpeech.createEngine({ language: 'zh-CN', person: 13, online: 1 });
      if (epoch !== this.epoch) { engine.shutdown(); return; }
      this.engine = engine;
      let offset = 0;
      let requestId = '';
      const end = (error: string): void => {
        if (epoch !== this.epoch) return;
        this.stop();
        finished(error);
      };
      const next = (): void => {
        if (offset >= text.length) { end(''); return; }
        const chunk = text.slice(offset, offset + 4000);
        requestId = `read-${epoch}-${offset}`;
        offset += chunk.length;
        try { engine.speak(chunk, { requestId: requestId }); }
        catch (e) { end('系统朗读失败，请检查语音资源'); }
      };
      engine.setListener({
        onStart: () => {},
        onStop: () => {},
        onComplete: (id: string, response: textToSpeech.CompleteResponse) => {
          if (id === requestId && response.type === 1 && epoch === this.epoch) next();
        },
        onError: () => { end('系统朗读失败，请检查语音资源'); }
      });
      next();
    } catch (e) {
      if (epoch === this.epoch) finished('无法启动系统朗读，请检查中文语音资源');
    }
  }
}
