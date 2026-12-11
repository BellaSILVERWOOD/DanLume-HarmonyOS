import webSocket from '@ohos.net.webSocket';
import { Api } from './Api';

export class AnnouncementStream {
  private socket: webSocket.WebSocket | null = null;
  private retry: number = -1;
  private poll: number = -1;
  private epoch: number = 0;
  private delay: number = 1000;

  stop(): void {
    this.epoch++;
    clearInterval(this.poll);
    clearTimeout(this.retry);
    const socket = this.socket;
    this.socket = null;
    if (socket) socket.close().catch(() => {});
  }

  start(refresh: () => void): void {
    this.stop();
    this.delay = 1000;
    const epoch = this.epoch;
    refresh();
    this.poll = setInterval(refresh, 300000);
    void this.connect(epoch, refresh);
  }

  private async connect(epoch: number, refresh: () => void): Promise<void> {
    try {
      const token = await Api.token();
      const base = await Api.serverUrl();
      if (epoch !== this.epoch || !token || !base.startsWith('https://')) return;
      const ws = webSocket.createWebSocket();
      this.socket = ws;
      const disconnected = (): void => {
        if (this.socket !== ws || this.epoch !== epoch) return;
        this.socket = null;
        ws.close().catch(() => {});
        this.reconnect(epoch, refresh);
      };
      ws.on('open', () => { if (epoch === this.epoch) this.delay = 1000; });
      ws.on('message', (err, data) => {
        if (err || this.socket !== ws || typeof data !== 'string') return;
        try {
          const frame = JSON.parse(data) as Record<string, Object>;
          if (frame['type'] === 'hello' || frame['type'] === 'announcement') refresh();
        } catch (e) {}
      });
      ws.on('close', disconnected);
      ws.on('error', disconnected);
      await ws.connect(base.replace(/^https:/, 'wss:').replace(/\/$/, '') +
        '/api/v1/stream?token=' + encodeURIComponent(token)).catch(disconnected);
    } catch (e) {
      if (this.epoch === epoch) this.reconnect(epoch, refresh);
    }
  }

  private reconnect(epoch: number, refresh: () => void): void {
    clearTimeout(this.retry);
    this.retry = setTimeout(() => { void this.connect(epoch, refresh); }, this.delay);
    this.delay = Math.min(60000, this.delay * 2);
  }
}
