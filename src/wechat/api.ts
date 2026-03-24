import type {
  GetUpdatesResp,
  SendMessageReq,
  GetUploadUrlResp,
} from './types.js';
import { logger } from '../logger.js';

/** Generate a random uint32 and return its base64 representation. */
function generateUin(): string {
  const buf = new Uint8Array(4);
  crypto.getRandomValues(buf);
  const view = new DataView(buf.buffer);
  const uint32 = view.getUint32(0, false); // big-endian
  return Buffer.from(buf).toString('base64');
}

export class WeChatApi {
  private readonly token: string;
  private readonly baseUrl: string;
  private readonly uin: string;

  constructor(token: string, baseUrl: string = 'https://ilinkai.weixin.qq.com') {
    if (baseUrl && (!baseUrl.startsWith('https://') || !/(?:^|\.)(?:weixin\.qq\.com|wechat\.com)(\/|$)/.test(baseUrl.slice('https://'.length)))) {
      logger.warn('Untrusted baseUrl, using default', { baseUrl });
      baseUrl = 'https://ilinkai.weixin.qq.com';
    }
    this.token = token;
    this.baseUrl = baseUrl.replace(/\/+$/, '');
    this.uin = generateUin();
  }

  private headers(): Record<string, string> {
    return {
      'Content-Type': 'application/json',
      'Authorization': `Bearer ${this.token}`,
      'AuthorizationType': 'ilink_bot_token',
      'X-WECHAT-UIN': this.uin,
    };
  }

  private async request<T>(
    path: string,
    body: unknown,
    timeoutMs: number = 15_000,
  ): Promise<T> {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), timeoutMs);

    const url = `${this.baseUrl}/${path}`;

    logger.debug('API request', { url, body });

    try {
      const res = await fetch(url, {
        method: 'POST',
        headers: this.headers(),
        body: JSON.stringify(body),
        signal: controller.signal,
      });

      if (!res.ok) {
        const text = await res.text();
        throw new Error(`HTTP ${res.status}: ${text}`);
      }

      const json = (await res.json()) as T;
      logger.debug('API response', json);
      return json;
    } catch (err) {
      if (err instanceof DOMException && err.name === 'AbortError') {
        throw new Error(`Request to ${url} timed out after ${timeoutMs}ms`);
      }
      throw err;
    } finally {
      clearTimeout(timer);
    }
  }

  /** Long-poll for new messages. Timeout 35s for long-polling. */
  async getUpdates(buf?: string): Promise<GetUpdatesResp> {
    return this.request<GetUpdatesResp>(
      'ilink/bot/getupdates',
      buf ? { get_updates_buf: buf } : {},
      35_000,
    );
  }

  /** Send a message to a user. */
  async sendMessage(req: SendMessageReq): Promise<void> {
    await this.request('ilink/bot/sendmessage', req);
  }

  /** Get a presigned upload URL for media files. */
  async getUploadUrl(
    fileType: string,
    fileSize: number,
    fileName: string,
  ): Promise<GetUploadUrlResp> {
    return this.request<GetUploadUrlResp>(
      'ilink/bot/getuploadurl',
      { file_type: fileType, file_size: fileSize, file_name: fileName },
    );
  }

  /** Download media content using msg_id and client_id. */
  async downloadMedia(
    msgId: number,
    clientId: string,
    fromUserId: string,
  ): Promise<Buffer> {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), 30_000);

    const url = `${this.baseUrl}/ilink/bot/getdownloadurl`;
    const body = {
      msg_id: msgId,
      client_id: clientId,
      from_user_id: fromUserId,
    };

    logger.debug('Download URL API request', { url, body });

    try {
      const response = await fetch(url, {
        method: 'POST',
        headers: this.headers(),
        body: JSON.stringify(body),
        signal: controller.signal,
      });

      clearTimeout(timer);

      if (!response.ok) {
        const text = await response.text();
        throw new Error(`Download URL API failed: ${response.status}: ${text}`);
      }

      const json = await response.json() as { url?: string; data?: string; content?: string };
      logger.debug('Download URL API response', json);

      // If API returns a URL, fetch the actual content
      if (json.url) {
        const fetchController = new AbortController();
        const fetchTimer = setTimeout(() => fetchController.abort(), 30_000);
        const fileResponse = await fetch(json.url, { signal: fetchController.signal });
        clearTimeout(fetchTimer);

        if (!fileResponse.ok) {
          throw new Error(`Failed to fetch media from URL: ${fileResponse.status}`);
        }

        return Buffer.from(await fileResponse.arrayBuffer());
      }

      // If API returns base64 data directly
      if (json.data) {
        return Buffer.from(json.data, 'base64');
      }

      throw new Error('Download URL API returned no usable data');
    } finally {
      clearTimeout(timer);
    }
  }
}
