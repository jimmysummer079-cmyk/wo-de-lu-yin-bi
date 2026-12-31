// 数据安全纯逻辑：SHA-256、备份 manifest 构建/校验、损坏隔离命名、隐私文案。
// 备份只含录音数据，API Key 与模型配置永远不进备份。

export const PRIVACY_TEXT: string =
  '隐私说明：录音、转写和笔记只保存在本机。开始转写或提炼时，音频/文字会发送到你配置的模型接口。' +
  'API Key 保存在系统安全存储（AssetStore）中，不以明文保存；备份不包含 API Key 和模型配置。';

export function quarantineName(fileName: string, timestampMs: number): string {
  return `${fileName}.corrupt-${timestampMs}`;
}

// 备份排除规则：密钥、模型配置、临时文件、已隔离的损坏文件不进备份。
export function isExcludedFromBackup(relativePath: string): boolean {
  const lower = relativePath.toLowerCase();
  if (lower.includes('apikey') || lower.includes('api-key') || lower.includes('preferences') ||
    lower.includes('model-config') || lower.includes('asset')) {
    return true;
  }
  if (lower.endsWith('.tmp') || lower.includes('.corrupt-')) {
    return true;
  }
  return false;
}

export class BackupEntry {
  path: string = '';
  size: number = 0;
  sha256: string = '';
}

export class BackupManifest {
  version: number = 1;
  createdAt: string = '';
  entries: BackupEntry[] = [];
}

export function buildManifest(entries: BackupEntry[], createdAtIso: string): BackupManifest {
  const manifest = new BackupManifest();
  manifest.createdAt = createdAtIso;
  for (let index = 0; index < entries.length; index++) {
    if (!isExcludedFromBackup(entries[index].path)) {
      manifest.entries.push(entries[index]);
    }
  }
  manifest.entries.sort((left: BackupEntry, right: BackupEntry) => left.path.localeCompare(right.path));
  return manifest;
}

export class BackupVerifyResult {
  ok: boolean = false;
  problems: string[] = [];
}

// actual 为备份目录里实际读到的条目（path/size/sha256）。
export function verifyManifest(manifest: BackupManifest, actual: BackupEntry[]): BackupVerifyResult {
  const result = new BackupVerifyResult();
  for (let index = 0; index < manifest.entries.length; index++) {
    const expected = manifest.entries[index];
    if (isExcludedFromBackup(expected.path)) {
      result.problems.push(`备份清单里混入了不应备份的文件：${expected.path}`);
      continue;
    }
    let found: BackupEntry | null = null;
    for (let inner = 0; inner < actual.length; inner++) {
      if (actual[inner].path === expected.path) {
        found = actual[inner];
        break;
      }
    }
    if (found === null) {
      result.problems.push(`备份缺失文件：${expected.path}`);
    } else if (found.size !== expected.size) {
      result.problems.push(`备份文件大小对不上：${expected.path}（清单 ${expected.size} 字节，实际 ${found.size} 字节）`);
    } else if (found.sha256 !== expected.sha256) {
      result.problems.push(`备份文件已损坏：${expected.path}（哈希校验不通过）`);
    }
  }
  result.ok = result.problems.length === 0;
  return result;
}

// ---- SHA-256（增量，纯逻辑）----
const SHA256_K: number[] = [
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
  0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
  0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
  0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
  0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
  0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
];

export class Sha256 {
  private state: number[] = [
    0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
  ];
  private buffer: number[] = [];
  private totalLength: number = 0;

  update(bytes: Uint8Array): void {
    this.totalLength += bytes.byteLength;
    for (let index = 0; index < bytes.byteLength; index++) {
      this.buffer.push(bytes[index]);
      if (this.buffer.length === 64) {
        this.compress(this.buffer);
        this.buffer = [];
      }
    }
  }

  digestHex(): string {
    const bitLength = this.totalLength * 8;
    const padding: number[] = [0x80];
    while ((this.buffer.length + padding.length) % 64 !== 56) {
      padding.push(0);
    }
    // 64 位大端长度（文件远小于 2^32 位高位，仍按完整写法处理高位）。
    const high = Math.floor(bitLength / 4294967296);
    const low = bitLength % 4294967296;
    padding.push((high >>> 24) & 0xff, (high >>> 16) & 0xff, (high >>> 8) & 0xff, high & 0xff);
    padding.push((low >>> 24) & 0xff, (low >>> 16) & 0xff, (low >>> 8) & 0xff, low & 0xff);
    const tail = new Uint8Array(padding.length);
    for (let index = 0; index < padding.length; index++) {
      tail[index] = padding[index];
    }
    // 不改 totalLength：直接喂 buffer。
    for (let index = 0; index < tail.byteLength; index++) {
      this.buffer.push(tail[index]);
      if (this.buffer.length === 64) {
        this.compress(this.buffer);
        this.buffer = [];
      }
    }
    let hex = '';
    for (let index = 0; index < this.state.length; index++) {
      hex += hex8(this.state[index]);
    }
    return hex;
  }

  private compress(block: number[]): void {
    const w: number[] = new Array(64).fill(0);
    for (let index = 0; index < 16; index++) {
      w[index] = ((block[index * 4] << 24) | (block[index * 4 + 1] << 16) |
        (block[index * 4 + 2] << 8) | block[index * 4 + 3]) >>> 0;
    }
    for (let index = 16; index < 64; index++) {
      const s0 = (rotr(w[index - 15], 7) ^ rotr(w[index - 15], 18) ^ (w[index - 15] >>> 3)) >>> 0;
      const s1 = (rotr(w[index - 2], 17) ^ rotr(w[index - 2], 19) ^ (w[index - 2] >>> 10)) >>> 0;
      w[index] = (w[index - 16] + s0 + w[index - 7] + s1) >>> 0;
    }
    let a = this.state[0];
    let b = this.state[1];
    let c = this.state[2];
    let d = this.state[3];
    let e = this.state[4];
    let f = this.state[5];
    let g = this.state[6];
    let h = this.state[7];
    for (let index = 0; index < 64; index++) {
      const sum1 = (rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)) >>> 0;
      const choose = ((e & f) ^ (~e & g)) >>> 0;
      const temp1 = (h + sum1 + choose + SHA256_K[index] + w[index]) >>> 0;
      const sum0 = (rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)) >>> 0;
      const majority = ((a & b) ^ (a & c) ^ (b & c)) >>> 0;
      const temp2 = (sum0 + majority) >>> 0;
      h = g;
      g = f;
      f = e;
      e = (d + temp1) >>> 0;
      d = c;
      c = b;
      b = a;
      a = (temp1 + temp2) >>> 0;
    }
    this.state[0] = (this.state[0] + a) >>> 0;
    this.state[1] = (this.state[1] + b) >>> 0;
    this.state[2] = (this.state[2] + c) >>> 0;
    this.state[3] = (this.state[3] + d) >>> 0;
    this.state[4] = (this.state[4] + e) >>> 0;
    this.state[5] = (this.state[5] + f) >>> 0;
    this.state[6] = (this.state[6] + g) >>> 0;
    this.state[7] = (this.state[7] + h) >>> 0;
  }
}

export function sha256Hex(bytes: Uint8Array): string {
  const hash = new Sha256();
  hash.update(bytes);
  return hash.digestHex();
}

function rotr(value: number, bits: number): number {
  return ((value >>> bits) | (value << (32 - bits))) >>> 0;
}

function hex8(value: number): string {
  const digits = '0123456789abcdef';
  let text = '';
  for (let shift = 28; shift >= 0; shift -= 4) {
    text += digits.charAt((value >>> shift) & 0x0f);
  }
  return text;
}
