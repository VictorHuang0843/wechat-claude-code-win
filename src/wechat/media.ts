import type { MessageItem } from './types.js';
import { MessageItemType } from './types.js';
import { downloadAndDecrypt } from './cdn.js';
import { logger } from '../logger.js';
import { WeChatApi } from './api.js';

function detectMimeType(data: Buffer): string {
  if (data[0] === 0x89 && data[1] === 0x50) return 'image/png';
  if (data[0] === 0xFF && data[1] === 0xD8) return 'image/jpeg';
  if (data[0] === 0x47 && data[1] === 0x49) return 'image/gif';
  if (data[0] === 0x52 && data[1] === 0x49) return 'image/webp';
  if (data[0] === 0x42 && data[1] === 0x4D) return 'image/bmp';
  return 'image/jpeg'; // fallback
}

function isImageFileName(name?: string): boolean {
  if (!name) return false;
  const lower = name.toLowerCase();
  return /\.(jpg|jpeg|png|gif|bmp|webp|heic|heif|ico)$/.test(lower) ||
    lower.startsWith('screenshot') ||
    lower.includes('image');
}

/**
 * Download a CDN image, decrypt it, and return a base64 data URI.
 * Handles both image_item and file_item (e.g. screenshots sent as files).
 * Returns null on failure.
 */
export async function downloadImage(
  item: MessageItem,
  api?: WeChatApi,
  msgId?: number,
  clientId?: string,
  fromUserId?: string,
): Promise<string | null> {
  const imageItem = item.image_item;
  const fileItem = item.file_item;

  // Try WeChat Work API download endpoint first (most reliable)
  if (api && msgId && clientId && fromUserId) {
    try {
      logger.info('Attempting WeChat API media download', { msgId, clientId });
      const buffer = await api.downloadMedia(msgId, clientId, fromUserId);
      if (buffer.length > 0) {
        const mimeType = detectMimeType(buffer);
        const base64 = buffer.toString('base64');
        logger.info('Image downloaded via WeChat API', { size: buffer.length, mimeType });
        return `data:${mimeType};base64,${base64}`;
      }
    } catch (err) {
      logger.warn('WeChat API media download failed', { error: err instanceof Error ? err.message : String(err) });
    }
  }

  // Extract encryption params from image_item or file_item
  let encryptQueryParam: string | undefined;
  let aesKey: string | undefined;

  if (imageItem) {
    if (imageItem.cdn_media) {
      encryptQueryParam = imageItem.cdn_media.encrypt_query_param;
      aesKey = imageItem.cdn_media.aes_key;
    } else if (imageItem.media?.encrypt_query_param) {
      encryptQueryParam = imageItem.media.encrypt_query_param;
      aesKey = imageItem.aeskey ?? imageItem.aes_key;
    }
  } else if (fileItem?.cdn_media?.encrypt_query_param) {
    encryptQueryParam = fileItem.cdn_media.encrypt_query_param;
    aesKey = fileItem.cdn_media.aes_key;
  }

  if (!encryptQueryParam || !aesKey) {
    logger.warn('Image/file item missing encrypt_query_param or aes_key', {
      hasImageItem: !!imageItem,
      hasFileItem: !!fileItem,
      imageItemKeys: imageItem ? Object.keys(imageItem) : [],
      fileItemKeys: fileItem ? Object.keys(fileItem) : [],
      fullItem: JSON.stringify(item).slice(0, 500),
    });
    return null;
  }

  try {
    const decrypted = await downloadAndDecrypt(encryptQueryParam, aesKey);
    const mimeType = detectMimeType(decrypted);
    const base64 = decrypted.toString('base64');
    const dataUri = `data:${mimeType};base64,${base64}`;
    logger.info('Image downloaded and decrypted', { size: decrypted.length });
    return dataUri;
  } catch (err) {
    const msg = err instanceof Error ? err.message : String(err);
    logger.warn('CDN download and decrypt failed', { error: msg });
    return null;
  }
}

/**
 * Extract text content from a message item.
 * Returns text_item.text or empty string.
 */
export function extractText(item: MessageItem): string {
  return item.text_item?.text ?? '';
}

/**
 * Find the first IMAGE type item, or a FILE item with an image-like filename.
 */
export function extractFirstImageUrl(items?: MessageItem[]): MessageItem | undefined {
  return items?.find((item) =>
    item.type === MessageItemType.IMAGE ||
    (item.type === MessageItemType.FILE && isImageFileName(item.file_item?.file_name))
  );
}
