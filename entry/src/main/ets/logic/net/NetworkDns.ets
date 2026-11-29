import { connection } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BASE_URL_OPTIONS } from '../../core/util/Constants';
import { AppSettings } from '../settings/AppSettings';

/**
 * 内置 DNS 映射（对齐安卓原版 `logic/network/HDns.kt` + `DohConfig.kt`）。
 *
 * 原版有三层解析优先级：
 *  1. 应用内置 Hosts：把站点域名解析到内置 Cloudflare 任意 IP 列表（用户填了自定义 IP 则优先用它）；
 *  2. DoH：用 DNS over HTTPS 解析（预设 AliDNS / DNSPod / Cloudflare，或自定义 URL + 引导 IP）；
 *  3. 系统解析。
 *  并且「内置 Hosts」与「DoH」互斥（原版 `doh_conflict_message`：开启一个自动关闭另一个）。
 *
 * 本移植版怎么落地（平台能力不同，但语义一致）：
 *  - 内置 Hosts → `connection.addCustomDnsRule(host, ip[])`：应用级自定义 DNS 规则（hosts 表），
 *    对本应用全部请求生效（HTTP / 图片 / WebView 都走 netstack），等价于原版 OkHttp 的 Dns 覆盖；
 *  - DoH → HTTP 请求选项 `dnsOverHttps`（API 11+，与系统 netstack 原生集成），
 *    等价于原版 OkHttp 的 DnsOverHttps；
 *  - 两者互斥由设置层保证：开启一个时自动关掉另一个，规则与请求选项也就不会同时生效。
 *
 * 与原版的已知差异（平台限制，无法伪造）：
 *  - 原版 DoH 可以指定「引导解析 IP」（bootstrap IPs，用于解析 DoH 服务器自己的域名）；
 *    HarmonyOS 的 `dnsOverHttps` 由系统解析 DoH 服务器地址，没有对应参数 —— 设置项保留、
 *    但不参与请求，界面文案里已注明；
 *  - 原版 `dohTimeoutSeconds` 控制 DoH 连接/读取超时；本版没有单列 DoH 超时参数，
 *    沿用 HTTP 客户端自身的连接/读取超时。
 */

const DOMAIN: number = 0x0000;
const TAG: string = 'NetworkDns';

/** DoH 预设（URL 与原版 DohConfig.presets 逐字一致） */
export class DohPreset {
  key: string = '';
  title: string = '';
  url: string = '';

  constructor(key: string, title: string, url: string) {
    this.key = key;
    this.title = title;
    this.url = url;
  }
}

export const DOH_PRESET_ALIDNS: string = 'alidns';
export const DOH_PRESET_DNSPOD: string = 'dnspod';
export const DOH_PRESET_CLOUDFLARE: string = 'cloudflare';
export const DOH_PRESET_CUSTOM: string = 'custom';

export const DOH_PRESETS: DohPreset[] = [
  new DohPreset(DOH_PRESET_ALIDNS, 'AliDNS', 'https://dns.alidns.com/dns-query'),
  new DohPreset(DOH_PRESET_DNSPOD, 'DNSPod', 'https://doh.pub/dns-query'),
  new DohPreset(DOH_PRESET_CLOUDFLARE, 'Cloudflare', 'https://cloudflare-dns.com/dns-query')
];

/**
 * 内置 Hosts 使用的 Cloudflare 任意播 IP（原版 HDns.cloudFlareIps 原样搬过来）。
 * 站点挂在 Cloudflare 后面，这些 IP 都能接住站点域名（TLS SNI 仍是原域名，证书校验不受影响）。
 */
export const BUILTIN_CLOUDFLARE_IPS: string[] = [
  '172.64.229.154', '162.159.0.1', '108.162.192.1', '172.64.33.1', '104.19.0.1',
  '2606:4700:3035::ac43:bb8d', '2606:4700:3030::6815:746', '2606:4700:3030::6815:714'
];

/** 站点域名（内置 Hosts 会为这些 host 建规则；换站点后新增的域名自动包含） */
export function siteHosts(): string[] {
  const hosts: string[] = [];
  for (let i: number = 0; i < BASE_URL_OPTIONS.length; i++) {
    const host: string = hostOf(BASE_URL_OPTIONS[i]);
    if (host.length > 0 && hosts.indexOf(host) < 0) {
      hosts.push(host);
    }
  }
  return hosts;
}

/** 从 `https://a.b.c/` 取 host（不引 URL 解析器，站点地址格式固定） */
export function hostOf(baseUrl: string): string {
  let rest: string = baseUrl;
  const scheme: number = rest.indexOf('://');
  if (scheme >= 0) {
    rest = rest.substring(scheme + 3);
  }
  const slash: number = rest.indexOf('/');
  if (slash >= 0) {
    rest = rest.substring(0, slash);
  }
  const colon: number = rest.indexOf(':');
  if (colon >= 0) {
    rest = rest.substring(0, colon);
  }
  return rest.trim();
}

/** 逗号分隔的自定义 IP 列表 → 数组（原版 parseCustomIps 同款：逗号分隔、去空白、丢空项） */
export function parseCustomIps(raw: string): string[] {
  const parts: string[] = raw.split(',');
  const result: string[] = [];
  for (let i: number = 0; i < parts.length; i++) {
    const ip: string = parts[i].trim();
    if (ip.length > 0) {
      result.push(ip);
    }
  }
  return result;
}

/** IPv4 形态校验：四段 0~255 */
export function isValidIpv4(ip: string): boolean {
  const parts: string[] = ip.split('.');
  if (parts.length !== 4) {
    return false;
  }
  for (let i: number = 0; i < parts.length; i++) {
    const part: string = parts[i];
    if (part.length === 0 || part.length > 3) {
      return false;
    }
    for (let j: number = 0; j < part.length; j++) {
      const code: number = part.charCodeAt(j);
      if (code < 48 || code > 57) {
        return false;
      }
    }
    const value: number = Number(part);
    if (isNaN(value) || value < 0 || value > 255) {
      return false;
    }
  }
  return true;
}

/** IPv6 形态校验（粗校验：只允许十六进制与冒号、且至少两个冒号、不含非法字符） */
export function isValidIpv6(ip: string): boolean {
  if (ip.indexOf(':') < 0) {
    return false;
  }
  let colons: number = 0;
  for (let i: number = 0; i < ip.length; i++) {
    const ch: string = ip.charAt(i);
    if (ch === ':') {
      colons++;
      continue;
    }
    const code: number = ip.charCodeAt(i);
    const isDigit: boolean = code >= 48 && code <= 57;
    const isUpperHex: boolean = code >= 65 && code <= 70;
    const isLowerHex: boolean = code >= 97 && code <= 102;
    if (!isDigit && !isUpperHex && !isLowerHex) {
      return false;
    }
  }
  return colons >= 2;
}

/** 单个 IP 是否合法（IPv4 或 IPv6） */
export function isValidIpAddress(ip: string): boolean {
  return isValidIpv4(ip) || isValidIpv6(ip);
}

/**
 * 校验自定义 Hosts 输入，返回错误信息列表（空数组 = 全部合法）。
 * 与原版 `HDns.validateCustomHosts` 一致：空输入视为「未设定」，不算错误。
 */
export function validateCustomHosts(raw: string): string[] {
  const errors: string[] = [];
  if (raw.trim().length === 0) {
    return errors;
  }
  const ips: string[] = parseCustomIps(raw);
  if (ips.length === 0) {
    errors.push('未填写任何 IP 地址');
    return errors;
  }
  for (let i: number = 0; i < ips.length; i++) {
    if (!isValidIpAddress(ips[i])) {
      errors.push('IP 格式不正确："' + ips[i] + '"');
    }
  }
  return errors;
}

/** 当前应使用的自定义 IP 列表：用户填了就用用户的，否则用内置 Cloudflare 列表 */
export function effectiveHostIps(): string[] {
  const settings: AppSettings = AppSettings.getInstance();
  const custom: string[] = parseCustomIps(settings.getCustomHosts());
  if (custom.length > 0) {
    return custom;
  }
  return BUILTIN_CLOUDFLARE_IPS;
}

/**
 * 应用 / 撤销内置 Hosts 规则（幂等，可反复调用）。
 *
 * 先 `clearCustomDnsRules()` 全清再按当前设置重建：这样「关掉开关」「改自定义 IP」「换站点域名」
 * 三种情况都只需要走这一条路径，不会残留旧规则（原版靠每次 lookup 现算，本版规则是持久注册的，
 * 必须显式清理）。
 */
export async function applyDnsRules(): Promise<void> {
  const settings: AppSettings = AppSettings.getInstance();
  try {
    await connection.clearCustomDnsRules();
  } catch (err) {
    const error: BusinessError = err as BusinessError;
    hilog.warn(DOMAIN, TAG, `清除自定义 DNS 规则失败: ${error.message}`);
  }
  if (!settings.getUseBuiltInHosts()) {
    return;
  }
  const ips: string[] = effectiveHostIps();
  if (ips.length === 0) {
    return;
  }
  const hosts: string[] = siteHosts();
  for (let i: number = 0; i < hosts.length; i++) {
    try {
      await connection.addCustomDnsRule(hosts[i], ips);
      hilog.info(DOMAIN, TAG, `内置 Hosts 生效: ${hosts[i]} → ${ips.join(',')}`);
    } catch (err) {
      const error: BusinessError = err as BusinessError;
      hilog.warn(DOMAIN, TAG, `添加 DNS 规则失败 ${hosts[i]}: ${error.message}`);
    }
  }
}

/** 当前应使用的 DoH URL；空串 = 不使用 DoH（原版 DohConfig.resolveUrl 同义） */
export function resolveDohUrl(): string {
  const settings: AppSettings = AppSettings.getInstance();
  if (!settings.getUseDoH()) {
    return '';
  }
  const preset: string = settings.getDohPreset();
  if (preset === DOH_PRESET_CUSTOM) {
    return settings.getDohCustomUrl().trim();
  }
  for (let i: number = 0; i < DOH_PRESETS.length; i++) {
    if (DOH_PRESETS[i].key === preset) {
      return DOH_PRESETS[i].url;
    }
  }
  return DOH_PRESETS[0].url;
}

/** DoH 摘要文案（设置页 NavRow 右侧显示） */
export function dohSummary(): string {
  const settings: AppSettings = AppSettings.getInstance();
  if (!settings.getUseDoH()) {
    return '已关闭';
  }
  const preset: string = settings.getDohPreset();
  if (preset === DOH_PRESET_CUSTOM) {
    const url: string = settings.getDohCustomUrl().trim();
    return url.length > 0 ? '自定义' : '自定义（未填 URL）';
  }
  for (let i: number = 0; i < DOH_PRESETS.length; i++) {
    if (DOH_PRESETS[i].key === preset) {
      return DOH_PRESETS[i].title;
    }
  }
  return '已开启';
}

/** 自定义 Hosts 摘要文案（设置页 NavRow 右侧显示） */
export function customHostsSummary(): string {
  const raw: string = AppSettings.getInstance().getCustomHosts().trim();
  if (raw.length === 0) {
    return '未设定';
  }
  return raw.length > 24 ? raw.substring(0, 24) + '…' : raw;
}

/**
 * 解析一次域名，返回 IP 列表 —— 用于设置页「测试」按钮。
 * 走 `connection.getAddressesByName`（系统解析，受上面已注册的内置 Hosts 规则影响），
 * 因此点一下就能验证内置 Hosts 是否真的生效。
 */
export async function resolveHost(host: string): Promise<string[]> {
  try {
    const list: Array<connection.NetAddress> = await connection.getAddressesByName(host);
    const ips: string[] = [];
    for (let i: number = 0; i < list.length; i++) {
      const address: string = list[i].address;
      if (address.length > 0) {
        ips.push(address);
      }
    }
    return ips;
  } catch (err) {
    const error: BusinessError = err as BusinessError;
    hilog.warn(DOMAIN, TAG, `解析 ${host} 失败: ${error.message}`);
    return [];
  }
}
