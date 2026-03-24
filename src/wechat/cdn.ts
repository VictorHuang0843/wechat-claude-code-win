import { decryptAesEcb } from "./crypto.js";
import { logger } from "../logger.js";
import { CDN_BASE_URL } from "./accounts.js";

export function buildCdnDownloadUrl(encryptQueryParam: string): string {
  // OpenClaw uses: https://novac2c.cdn.weixin.qq.com/c2c/download?encrypted_query_param=<url-encoded>
  return `${CDN_BASE_URL}/download?encrypted_query_param=${encodeURIComponent(encryptQueryParam)}`;
}

export async function downloadAndDecrypt(
  encryptQueryParam: string,
  aesKeyBase64: string,
): Promise<Buffer> {
  const url = buildCdnDownloadUrl(encryptQueryParam);
  logger.info('CDN download URL (first 200 chars)', { url: url.slice(0, 200) });
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 30_000);
  let response: Response;
  try {
    response = await fetch(url, { signal: controller.signal });
  } catch (err) {
    clearTimeout(timer);
    throw new Error(`CDN download failed: ${err instanceof Error ? err.message : String(err)}`);
  }
  clearTimeout(timer);

  if (!response.ok) {
    throw new Error(`CDN download failed: ${response.status} ${response.statusText}`);
  }

  const contentType = response.headers.get('content-type') ?? '';
  const encrypted = Buffer.from(await response.arrayBuffer());
  logger.info('CDN response headers', { contentType, contentLength: encrypted.length, firstBytes: encrypted.slice(0, 8).toString('hex') });

  // aesKeyBase64: base64-encoded 16-byte AES key (from media.aes_key)
  // or hex-encoded string from image_item.aeskey → convert to base64 first
  let aesKey: Buffer;
  const decoded = Buffer.from(aesKeyBase64, "base64");
  if (decoded.length === 16) {
    // Already base64 of 16 raw bytes
    aesKey = decoded;
  } else if (decoded.length === 32 && /^[0-9a-fA-F]{32}$/.test(decoded.toString("ascii"))) {
    // Hex string → raw bytes
    aesKey = Buffer.from(aesKeyBase64, "hex");
  } else {
    throw new Error(`Invalid AES key length: ${decoded.length} bytes (expected 16)`);
  }

  if (aesKey.length !== 16) {
    throw new Error(`Invalid AES key: got ${aesKey.length} bytes, expected 16`);
  }

  try {
    const decrypted = decryptAesEcb(aesKey, encrypted);
    logger.info("CDN download and decrypt succeeded", { size: decrypted.length });
    return decrypted;
  } catch (err) {
    const msg = err instanceof Error ? err.message : String(err);
    logger.warn('AES decryption failed, checking if data is unencrypted', { error: msg });

    // Fallback: maybe the CDN data is not encrypted at all - detect by magic bytes
    if (encrypted[0] === 0x89 && encrypted[1] === 0x50) {
      // PNG
      logger.info('Data appears to be unencrypted PNG');
      return encrypted;
    }
    if (encrypted[0] === 0xFF && encrypted[1] === 0xD8) {
      // JPEG
      logger.info('Data appears to be unencrypted JPEG');
      return encrypted;
    }
    if (encrypted[0] === 0x47 && encrypted[1] === 0x49) {
      // GIF
      logger.info('Data appears to be unencrypted GIF');
      return encrypted;
    }
    if (encrypted[0] === 0x52 && encrypted[1] === 0x49) {
      // WebP
      logger.info('Data appears to be unencrypted WebP');
      return encrypted;
    }
    if (encrypted[0] === 0x42 && encrypted[1] === 0x4D) {
      // BMP
      logger.info('Data appears to be unencrypted BMP');
      return encrypted;
    }

    throw new Error(`CDN data decryption failed and is not a known image format: ${msg}`);
  }
}
